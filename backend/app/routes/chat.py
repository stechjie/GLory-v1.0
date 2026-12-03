"""私聊接口（docs/聊天系统设计.md 批次 C）。

    GET  /v1/me/chats                       会话列表：全部好友 + 各自的最后一条与未读
    GET  /v1/me/chats/{code}/messages       拉历史（?after=<message_id> 是增量）
    POST /v1/me/chats/{code}/messages       发一条
    POST /v1/me/chats/{code}/read           推进已读游标

一律用好友码定位，不用 player_id —— 同 routes/friends.py 顶部那条。

## 为什么发送走 HTTP、不走 WebSocket

发送需要一个**绑在这次请求上**的明确答复：发成功了（带 message_id）/ 你们已不是好友 /
发太快了 / 文字不合规。HTTP 本来就是一问一答，走的是和加好友同一条已经验过的路
（令牌校验、错误表、限流）。改用 WebSocket 发的话，就得自己再造一套
「请求编号 + 确认收到 + 超时重发」。

WebSocket 只负责一件事：把新消息**推**给对方。它断线重连期间照样能发，
漏掉的推送在重连后按游标补拉 —— 推送只是「快」，正确性全押在游标上。

## 推送不看隐身

对方在线就经 ② 的 WebSocket 推一条 {"t": "dm", ...}，**绝不查 presence_visibility**。
已定：隐身的人照样收私聊（设计文档第八节第 6 条）。隐身管的是「别人能不能看到我在线」，
与「消息能不能送到我这里」是两回事，混在一起会造出「我隐身了所以朋友的消息收不到」。
对方不在线就什么都不做：消息已经在库里，他下次打开时按游标拉。
"""

from __future__ import annotations

import logging
import uuid
from typing import Annotated

from fastapi import APIRouter, Depends, HTTPException, Path, Query
from pydantic import BaseModel, Field

from app import chat, db, players, realtime, stickers, text_guard, trial, voice_clips
from app.jwt_verify import Claims
from app.rate_limit import RateLimited, SlidingWindowLimiter
from app.routes.friends import _norm
from app.routes.me import current_claims

log = logging.getLogger("glory.chat")

router = APIRouter(prefix="/v1", tags=["chat"])

# 推给客户端的消息类型。与客户端 ChatService.DM_TYPE 一致（tools/chat_check.gd 钉着）——
# 对不上的话推送全部落进 RealtimeService 的「未知类型」分支，不报错，就是收不到。
DM_TYPE = "dm"

# 房间邀请（bug提交和修复.docx 第 2 条）。邀请仍然走 dm 推送 ——
# **不新开推送类型**：收件人侧的红点、音效、断线补拉全在 dm 那条链上，
# 新类型只会多一套要单独维护的红点与音效通路。区别只在消息自带的 kind。
ROOM_INVITE_KIND = chat.ROOM_INVITE_KIND
# 10.07 第 10 条：排位/休闲的组队邀请也做成一条私聊（见 chat.PARTY_INVITE_KIND）。
PARTY_INVITE_KIND = chat.PARTY_INVITE_KIND
# 语音消息（2026-10-11）。见 chat.VOICE_KIND 与 app/voice_clips.py。
VOICE_KIND = chat.VOICE_KIND
# 聊天表情（2026-11-30）。见 chat.STICKER_KIND 与 app/stickers.py。
STICKER_KIND = chat.STICKER_KIND
_ALLOWED_KINDS = ("text", ROOM_INVITE_KIND, PARTY_INVITE_KIND, VOICE_KIND, STICKER_KIND)

# 每人每分钟最多发多少条。**只防刷屏**，不负责总量 ——
# 总量由「每对好友只存最近 200 条」在结构上封顶（见 database/007_chat.sql）。
#
# 按 player_id 计，**不按 IP**：运营商 NAT 下同一出口 IP 是成片的正常玩家
# （同交友文档第四节第 2 条）。进程内计数、重启清零 —— 对「防刷屏」无所谓。
SEND_PER_MINUTE = 30
_send_limiter = SlidingWindowLimiter(SEND_PER_MINUTE, 60.0)

# 业务拒绝 -> HTTP 状态码。理由同 routes/friends.py 的同名表：
# 这些 code 会出现在客户端的错误处理里，散在各处迟早会出现同一个 code 两种状态。
_STATUS_BY_CODE = {
    "player_not_found": 404,
    "not_friends": 403,
    "you_blocked_them": 403,
    "cannot_message_self": 400,
    "send_conflict": 409,
    # 房间邀请（要求 4）。去重是 409（已经有同一条邀请了），5 秒间隔是 429（稍后再试）。
    # ★ 10.11 第 6 条 c 附带修复：组队邀请的去重码是 party_invite_duplicate
    #   （chat._check_party_invite_rules，10.07 第 10 条），与房间邀请的
    #   invite_duplicate 是两个不同的 code，都得登记 —— 漏登记会退化成 .get 的 400，
    #   与「去重 = 409」这条约定不一致（tests/test_chat.py 的
    #   test_every_rejection_code_has_a_status 就是钉这件事的，之前一直红）。
    "invite_duplicate": 409,
    "party_invite_duplicate": 409,
    "invite_rate_limited": 429,
}


class MessageItem(BaseModel):
    message_id: int
    # 相对**这次请求的人**说的。服务端不把 player_id 发给客户端 —— 那是内部身份。
    from_me: bool
    body: str
    created_at: str
    # text / room_invite。老客户端不认识 room_invite，会把它当普通文本显示
    # （body 就是那句邀请文案，不会崩）—— 这是刻意的降级，不是漏字段。
    kind: str = "text"
    # room_invite 时是 {"room_id": <int>}；text 时为 None。
    payload: dict | None = None


class ChatItem(BaseModel):
    friend_code: str
    player_name: str
    avatar: str
    avatar_frame: str
    online: bool
    unread: bool
    # null = 还没聊过。
    last_message: MessageItem | None = None


class ChatsResponse(BaseModel):
    """列表包一层对象，不返回顶层数组 —— 客户端 _request 只接受 Dictionary，
    顶层数组会静默变成空（有测试钉着，见 test_friends）。"""

    chats: list[ChatItem]


class MessagesResponse(BaseModel):
    messages: list[MessageItem]


class SendBody(BaseModel):
    # 这里只是请求体的粗上界。真正的 200 字判在 text_guard —— 规范化**之后**才数得准。
    #
    # 🔴 下界必须是 0，与世界频道 WorldSendBody 一致（2026-10-14 修）：
    #    语音消息不带文字，客户端传的是 body=""。原来写成 min_length=1 时，请求
    #    **在进 send_message 之前就被 pydantic 422 挡掉** —— 消息不落库、不推送，
    #    但发送方那条乐观回显的气泡照样画出来（而且语音气泡不显示状态），
    #    看着像发出去了。症状：A 发语音、B 收不到、A 关掉对话框再打开就没了。
    #    kind='text' 时 text_guard 仍然会拒空串（_structural_check「消息不能为空」），
    #    所以放宽下界不会让空文本消息钻过去。
    body: str = Field(default="", max_length=2000)
    # 客户端给每条消息生成的 uuid。重发同一条时靠它去重，见 chat.send()。
    client_msg_id: uuid.UUID
    # text / room_invite。老客户端不传 → 默认 "text"，既有行为一个字都不变。
    kind: str = "text"
    # 只有 room_invite 用（{"room_id": int}）。其余 kind 一律忽略 —— 见 send_message。
    payload: dict | None = None


class SendResponse(BaseModel):
    message: MessageItem


class ReadBody(BaseModel):
    last_read_id: int = Field(ge=0)


# --- 组装 ---------------------------------------------------------------------


async def _me(claims: Claims) -> players.Player:
    if not db.is_connected():
        raise HTTPException(
            status_code=503,
            detail="数据库未配置：backend/.env 里的 GLORY_DATABASE_URL 是空的",
        )
    player = await players.get_by_auth_uid(claims.auth_uid)
    if player is None:
        raise HTTPException(status_code=404, detail="该身份没有对应的玩家，请重新登录")
    return player


def _reject(exc: chat.ChatRejected) -> HTTPException:
    return HTTPException(
        status_code=_STATUS_BY_CODE.get(exc.code, 400),
        detail=exc.message,
        headers={"X-Glory-Reason": exc.code},
    )


def _item(message: chat.Message, viewer_id: uuid.UUID) -> MessageItem:
    return MessageItem(
        message_id=message.message_id,
        from_me=message.sender_id == viewer_id,
        body=message.body,
        created_at=message.created_at.isoformat(),
        kind=message.kind,
        payload=message.payload,
    )


def _validated_invite_payload(body: SendBody) -> dict:
    """把邀请的 payload 收敛成 {"room_id": int>0}。

    payload 是客户端传的，所以**必须校验**：一个 room_id=0 或负数的邀请，
    收件人点「立即参与」会去加入一个不存在的房间，而客户端的失效判据
    （room_id <= 0 → 已解散）会把它显示成「邀请已过时」—— 看起来像 bug 其实是我们放进去的脏数据。
    """
    payload = body.payload or {}
    room_value = payload.get("room_id")
    if not isinstance(room_value, int) or isinstance(room_value, bool) or room_value <= 0:
        raise HTTPException(
            status_code=400, detail="邀请缺少有效的房间号",
            headers={"X-Glory-Reason": "invite_bad_payload"},
        )
    return {"room_id": room_value}


def _validated_party_payload(body: SendBody) -> dict:
    """把组队邀请的 payload 收敛成 {"party_id": str, "mode": str}（10.07 第 10 条）。

    同 _validated_invite_payload 的道理：payload 是客户端传的就要校验。
    party_id 空 ⇒ 收件人点「加入」会去 join 一个不存在/无效的队伍；
    mode 只允许 casual / ranked（与 party.Room.mode 一致），坏值一律退回 casual
    —— 界面靠它选「加入休闲还是排位」，坏值的症状是加错模式，不报错。
    """
    payload = body.payload or {}
    party_value = payload.get("party_id")
    if not isinstance(party_value, str) or not party_value.strip():
        raise HTTPException(
            status_code=400, detail="组队邀请缺少有效的队伍号",
            headers={"X-Glory-Reason": "party_invite_bad_payload"},
        )
    mode = payload.get("mode")
    if mode not in ("casual", "ranked"):
        mode = "casual"
    return {"party_id": party_value.strip(), "mode": str(mode)}


async def _validated_voice_payload(player_id: uuid.UUID, body: SendBody) -> dict:
    """把语音消息的 payload 收敛成 {"clip_id": str, "seconds": float}（2026-10-11）。

    🔴 秒数以**服务端登记的为准**，不采用客户端报的那个：它决定界面上语音条的长度，
    客户端随便报一个 1 秒，收的人就会看到一条「1 秒」但实际响 30 秒的语音。

    clip 的归属也在这里核：不核的话，拿到别人的 clip_id 就能用自己的名义发出去
    （见 voice_clips.require_own_clip）。
    """
    payload = body.payload or {}
    raw = payload.get("clip_id")
    try:
        clip_id = uuid.UUID(str(raw))
    except (ValueError, AttributeError, TypeError):
        raise HTTPException(
            status_code=400, detail="语音消息缺少有效的语音编号",
            headers={"X-Glory-Reason": "voice_bad_payload"},
        ) from None
    try:
        clip = await voice_clips.require_own_clip(player_id, clip_id, "private")
    except voice_clips.ClipRejected as exc:
        raise HTTPException(status_code=exc.status, detail=exc.message,
                            headers={"X-Glory-Reason": exc.code}) from None
    return {"clip_id": str(clip.clip_id), "media": clip.media_name, "seconds": clip.seconds}


async def validated_sticker(player_id: uuid.UUID, payload: dict | None) -> stickers.Sticker:
    """表情消息：payload 收敛成一个合法、**这个人能用**的表情（2026-11-30）。

    私聊和世界频道共用这一个（routes/world.py 也调它）：两边判据不一致的话，
    同一个没解锁的表情会在一个渠道发得出去、另一个发不出去。
    """
    try:
        return await stickers.require_usable(player_id, stickers.parse_payload(payload))
    except stickers.StickerRejected as exc:
        raise HTTPException(status_code=exc.status, detail=exc.message,
                            headers={"X-Glory-Reason": exc.code}) from None


class StickersResponse(BaseModel):
    """这个人能用的表情 id（升序）。不在里面的就是没解锁 —— 客户端据此把它灰掉。

    「哪些要解锁」只有服务端知道（看商城目录），所以客户端不能自己判：
    清单里有、这里没有 = 锁着；清单里没有（旧包不认识）= 客户端根本不画。
    """

    usable: list[int]


# --- 接口 ---------------------------------------------------------------------


@router.get("/me/stickers", response_model=StickersResponse)
async def my_stickers(
    claims: Annotated[Claims, Depends(current_claims)],
) -> StickersResponse:
    me = await _me(claims)
    try:
        usable = stickers.usable_ids(await trial.read_usable(me.player_id))
    except stickers.StickerUnavailable:
        raise HTTPException(status_code=503, detail="表情暂时不可用，请稍后再试",
                            headers={"X-Glory-Reason": "sticker_unavailable"}) from None
    return StickersResponse(usable=usable)


@router.get("/me/chats", response_model=ChatsResponse)
async def my_chats(
    claims: Annotated[Claims, Depends(current_claims)],
) -> ChatsResponse:
    me = await _me(claims)
    rows = await chat.list_chats(me.player_id)
    return ChatsResponse(chats=[
        ChatItem(
            friend_code=r.friend_code,
            player_name=r.player_name,
            avatar=r.avatar,
            avatar_frame=r.avatar_frame,
            online=r.online,
            unread=r.unread,
            last_message=_item(r.last_message, me.player_id) if r.last_message else None,
        )
        for r in rows
    ])


@router.get("/me/chats/{code}/messages", response_model=MessagesResponse)
async def chat_messages(
    code: Annotated[str, Path(min_length=8, max_length=8)],
    claims: Annotated[Claims, Depends(current_claims)],
    after: Annotated[int, Query(ge=0)] = 0,
) -> MessagesResponse:
    me = await _me(claims)
    try:
        rows = await chat.history(me.player_id, _norm(code), after)
    except chat.ChatRejected as exc:
        raise _reject(exc) from None
    return MessagesResponse(messages=[_item(m, me.player_id) for m in rows])


@router.post("/me/chats/{code}/messages", response_model=SendResponse)
async def send_message(
    code: Annotated[str, Path(min_length=8, max_length=8)],
    body: SendBody,
    claims: Annotated[Claims, Depends(current_claims)],
) -> SendResponse:
    me = await _me(claims)
    # 消息类型先收敛：不认识的 kind 直接 400，**别写进库、也别推送** ——
    # 否则一个新 kind 会静默落库，收件人拿到一条自己渲染不了的记录。
    kind = body.kind or "text"
    if kind not in _ALLOWED_KINDS:
        raise HTTPException(
            status_code=400, detail="不支持的消息类型",
            headers={"X-Glory-Reason": "chat_kind_invalid"},
        )
    # 邀请的机器可读部分（房间号 / 队伍号）在这一层校验、**不塞进 body**：
    # body 要过 text_guard（压换行、限 200 字），本地化之后从里面抠号会静默失效。
    # 非邀请 kind 一律不带 payload —— 不让普通文本夹带任意字典进库。
    if kind == ROOM_INVITE_KIND:
        payload = _validated_invite_payload(body)
    elif kind == PARTY_INVITE_KIND:
        payload = _validated_party_payload(body)
    elif kind == VOICE_KIND:
        payload = await _validated_voice_payload(me.player_id, body)
    elif kind == STICKER_KIND:
        sticker = await validated_sticker(me.player_id, body.payload)
        payload = stickers.validated_payload(sticker)
    else:
        payload = None
    try:
        _send_limiter.check(str(me.player_id))
    except RateLimited as exc:
        raise HTTPException(
            status_code=429,
            detail="发得太快了，%d 秒后再试" % exc.retry_after,
            headers={"Retry-After": str(exc.retry_after)},
        ) from None
    if kind == VOICE_KIND:
        # 语音的 body 由服务端写，不采用客户端传的那段（见 chat.VOICE_KIND）。
        text = voice_clips.body_text(float(payload["seconds"]))
    elif kind == STICKER_KIND:
        # 表情同理：body 是服务端写的「[表情：赞]」，客户端传什么都不要（见 chat.STICKER_KIND）。
        text = stickers.body_text(sticker)
    else:
        try:
            text = text_guard.clean_chat_message(body.body)
        except text_guard.TextRejected as exc:
            raise HTTPException(
                status_code=400, detail=exc.message, headers={"X-Glory-Reason": exc.code},
            ) from None
    try:
        # 🔴 kind/payload 必须**转发**给 chat.send：不传的话它默认 kind="text"，
        # 邀请就变成一条普通文本落库 + 推送，收件人的邀请框永远不出现，且不报错。
        result = await chat.send(
            me.player_id, _norm(code), text, body.client_msg_id, kind, payload,
        )
    except chat.ChatRejected as exc:
        raise _reject(exc) from None

    if result.deliver_to is not None:
        # 事务已经提交了才推（chat.send 返回时）。反过来的话，对方可能先收到推送、
        # 再按游标去拉却拉不到这一条。
        delivered = await realtime.hub().send_to_player(result.deliver_to, {
            "t": DM_TYPE,
            "from": me.friend_code,
            "message": _item(result.message, result.deliver_to).model_dump(),
        })
        if delivered == 0:
            # 不在线不是错误：消息已经在库里，他下次打开时按游标拉。
            log.debug("私聊对方不在线，等他下次拉取 message_id=%d", result.message.message_id)

    return SendResponse(message=_item(result.message, me.player_id))


@router.post("/me/chats/{code}/read", status_code=204)
async def mark_read(
    code: Annotated[str, Path(min_length=8, max_length=8)],
    body: ReadBody,
    claims: Annotated[Claims, Depends(current_claims)],
) -> None:
    me = await _me(claims)
    try:
        await chat.mark_read(me.player_id, _norm(code), body.last_read_id)
    except chat.ChatRejected as exc:
        raise _reject(exc) from None
