"""网页后台的接口与页面（docs/运营后台设计.md）。

    GET  /admin/                 页面（backend/admin_web/）
    POST /admin/api/login        邮箱密码 → 要验证码（或先绑验证器）
    POST /admin/api/login/code   验证码 → 登录
    …    /admin/api/*            其余接口都要登录；会改东西的还要 X-Glory-Admin: 1 头

**不收玩家的令牌。** 这里只认后台自己的会话 Cookie（app/admin_auth.py），
玩家的 access token 打过来只会得到 401。
"""

from __future__ import annotations

import datetime as dt
import pathlib
import uuid
from typing import Annotated, Literal

from fastapi import APIRouter, Depends, HTTPException, Query, Request, Response
from fastapi.responses import FileResponse, JSONResponse, RedirectResponse
from pydantic import BaseModel, Field

from app import admin, admin_auth, analytics_report, db
from app.admin_auth import Admin, current_admin, writing_admin
from app.config import get_settings

router = APIRouter(tags=["admin"])

WEB_DIR = pathlib.Path(__file__).resolve().parents[2] / "admin_web"

# 页面的安全头。只许加载本站的脚本和样式；二维码是 data: 图片。
PAGE_HEADERS = {
    "Content-Security-Policy": (
        "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; "
        "connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'"),
    "Cache-Control": "no-store",
    "Referrer-Policy": "no-referrer",
}

# 原图上限，与 announcements.UPLOAD_MAX_BYTES 一致（那边判得更细，这里只防撑爆内存）。
IMAGE_UPLOAD_MAX = 10 * 1024 * 1024

Me = Annotated[Admin, Depends(current_admin)]
Writer = Annotated[Admin, Depends(writing_admin)]


def rejected_response(exc: admin.AdminRejected) -> JSONResponse:
    return JSONResponse(status_code=exc.status, content={"detail": exc.message})


def _require_db() -> None:
    if not db.is_connected():
        raise HTTPException(status_code=503, detail="数据库未配置")


# --- 页面 -----------------------------------------------------------------------


@router.get("/admin", include_in_schema=False)
async def admin_root() -> RedirectResponse:
    return RedirectResponse("/admin/")


@router.get("/admin/", include_in_schema=False)
async def admin_page() -> FileResponse:
    return FileResponse(WEB_DIR / "index.html", headers=PAGE_HEADERS)


_STATIC = {"admin.js": "text/javascript; charset=utf-8", "admin.css": "text/css; charset=utf-8"}


@router.get("/admin/static/{name}", include_in_schema=False)
async def admin_static(name: str) -> FileResponse:
    # 白名单，不拼路径：没有路径穿越的余地。
    if name not in _STATIC:
        raise HTTPException(status_code=404)
    return FileResponse(WEB_DIR / name, media_type=_STATIC[name], headers={"Cache-Control": "no-cache"})


# --- 登录 -----------------------------------------------------------------------


class LoginBody(BaseModel):
    email: str = Field(min_length=3, max_length=254)
    password: str = Field(min_length=1, max_length=256)


class CodeBody(BaseModel):
    code: str = Field(pattern=r"^\d{6}$")


@router.post("/admin/api/login")
async def login(body: LoginBody, request: Request, response: Response) -> dict:
    admin_auth.check_login_rate(request)
    _require_db()
    token, answer = await admin_auth.begin_login(admin_auth.auth_client(), body.email.strip(), body.password)
    response.set_cookie(admin_auth.PENDING_COOKIE, token, max_age=int(admin_auth.PENDING_TTL_SEC),
                        **admin_auth.cookie_kwargs())
    return answer


@router.post("/admin/api/login/code")
async def login_code(body: CodeBody, request: Request, response: Response) -> dict:
    admin_auth.check_login_rate(request)
    _require_db()
    pending = request.cookies.get(admin_auth.PENDING_COOKIE, "")
    token, name = await admin_auth.finish_login(admin_auth.auth_client(), pending, body.code)
    response.set_cookie(admin_auth.SESSION_COOKIE, token, max_age=int(admin_auth.SESSION_TTL_SEC),
                        **admin_auth.cookie_kwargs())
    response.delete_cookie(admin_auth.PENDING_COOKIE, path=admin_auth.COOKIE_PATH)
    return {"name": name}


@router.post("/admin/api/logout")
async def logout(request: Request, response: Response) -> dict:
    admin_auth.logout(request.cookies.get(admin_auth.SESSION_COOKIE, ""))
    response.delete_cookie(admin_auth.SESSION_COOKIE, path=admin_auth.COOKIE_PATH)
    return {"ok": True}


@router.get("/admin/api/me")
async def me(who: Me) -> dict:
    # environment 让页面顶上一直标着「正式服 / 测试」—— 在正式服上手滑的代价不一样。
    return {"name": who.name, "environment": get_settings().environment}


# --- 玩家 -----------------------------------------------------------------------


@router.get("/admin/api/players")
async def search(q: str, _who: Me) -> dict:
    return {"players": await admin.search_players(q)}


@router.get("/admin/api/players/{player_id}")
async def player(player_id: uuid.UUID, _who: Me) -> dict:
    return await admin.player_detail(player_id)


class BanBody(BaseModel):
    days: int | None = None      # 不填 = 永久
    reason: str = Field(max_length=200)
    note: str = Field(default="", max_length=500)


class NoteBody(BaseModel):
    note: str = Field(default="", max_length=500)


@router.post("/admin/api/players/{player_id}/ban")
async def ban(player_id: uuid.UUID, body: BanBody, who: Writer) -> dict:
    return await admin.ban(who, player_id, body.days, body.reason, body.note)


@router.post("/admin/api/players/{player_id}/unban")
async def unban(player_id: uuid.UUID, body: NoteBody, who: Writer) -> dict:
    return await admin.unban(who, player_id, body.note)


class ScopedNoteBody(BaseModel):
    note: str = Field(default="", max_length=500)
    # 解除哪一个范围。不填 = world —— 老的后台页面只会解世界频道禁言，行为不变。
    scope: str = "world"


class MuteBody(BaseModel):
    hours: int | None = None     # 不填 = 永久
    reason: str = Field(max_length=200)
    note: str = Field(default="", max_length=500)
    # world / voice / ranked（database/036）。不填 = world，老的后台页面照常能用。
    scope: str = "world"


@router.post("/admin/api/players/{player_id}/mute")
async def mute(player_id: uuid.UUID, body: MuteBody, who: Writer) -> dict:
    return await admin.mute(who, player_id, body.hours, body.reason, body.note, body.scope)


@router.post("/admin/api/players/{player_id}/unmute")
async def unmute(player_id: uuid.UUID, body: ScopedNoteBody, who: Writer) -> dict:
    return await admin.unmute(who, player_id, body.note, body.scope)


class CreditBody(BaseModel):
    # 二选一：delta 加减分，restore 直接拉回满分。不收「设成某个值」——
    # 两个管理员同时设会互相覆盖，加减则是可叠加的。
    delta: int | None = None
    restore: bool = False
    reason: str = Field(max_length=200)


class CreditRevokeBody(BaseModel):
    event_id: int
    note: str = Field(default="", max_length=500)
    # 顺便解除自动禁赛。banned_until 只是个时间戳，看不出是哪一笔造成的，
    # 所以由页面明确问一句，服务端不猜。
    unban: bool = False


class CreditClearBody(BaseModel):
    kind: Literal["abandon", "no_accept"]
    note: str = Field(default="", max_length=500)
    unban: bool = False


class CreditStrikeBody(BaseModel):
    kind: Literal["abandon", "no_accept"]
    reason: str = Field(max_length=200)


@router.post("/admin/api/players/{player_id}/credit")
async def credit_adjust(player_id: uuid.UUID, body: CreditBody, who: Writer) -> dict:
    return await admin.adjust_credit(who, player_id, body.delta, body.restore, body.reason)


@router.post("/admin/api/players/{player_id}/credit/revoke")
async def credit_revoke(player_id: uuid.UUID, body: CreditRevokeBody, who: Writer) -> dict:
    return await admin.revoke_credit_event(who, player_id, body.event_id, body.note, body.unban)


@router.post("/admin/api/players/{player_id}/credit/clear")
async def credit_clear(player_id: uuid.UUID, body: CreditClearBody, who: Writer) -> dict:
    return await admin.clear_credit_window(who, player_id, body.kind, body.note, body.unban)


@router.post("/admin/api/players/{player_id}/credit/strike")
async def credit_strike(player_id: uuid.UUID, body: CreditStrikeBody, who: Writer) -> dict:
    return await admin.add_credit_strike(who, player_id, body.kind, body.reason)


@router.post("/admin/api/players/{player_id}/credit/unban")
async def credit_unban(player_id: uuid.UUID, body: NoteBody, who: Writer) -> dict:
    return await admin.clear_credit_ban(who, player_id, body.note)


class GrantBody(BaseModel):
    kind: Literal["grant_diamonds", "grant_coin"]
    amount: int
    reason: str = Field(max_length=200)
    request_key: uuid.UUID


@router.post("/admin/api/players/{player_id}/grant")
async def grant(player_id: uuid.UUID, body: GrantBody, who: Writer) -> dict:
    return await admin.request_grant(who, body.kind, player_id, body.amount, body.reason, body.request_key)


class SeasonPassBody(BaseModel):
    # 1 = VIP，2 = 豪华（docs/赛季通行证设计.md 第七节）。
    tier: Literal[1, 2]
    reason: str = Field(max_length=200)
    request_key: uuid.UUID


@router.post("/admin/api/players/{player_id}/season-pass")
async def season_pass_grant(player_id: uuid.UUID, body: SeasonPassBody, who: Writer) -> dict:
    return await admin.request_season_pass(who, player_id, body.tier, body.reason, body.request_key)


class TagBody(BaseModel):
    kind: Literal["staff", "qa", "loadtest"]
    note: str = Field(default="", max_length=200)


@router.post("/admin/api/players/{player_id}/tag")
async def tag(player_id: uuid.UUID, body: TagBody, who: Writer) -> dict:
    return await admin.tag_player(who, player_id, body.kind, body.note)


@router.post("/admin/api/players/{player_id}/untag")
async def untag(player_id: uuid.UUID, who: Writer) -> dict:
    return await admin.untag_player(who, player_id)


# --- 充值（docs/充值系统设计.md 第十一节）-------------------------------------------------


@router.post("/admin/api/players/{player_id}/iap/{order_id}/recheck")
async def recheck_iap(player_id: uuid.UUID, order_id: uuid.UUID, who: Writer) -> dict:
    # 不用第二个人批：只有平台确认付了款才会入账，和玩家自己交凭证是同一条路。
    return await admin.recheck_iap(who, player_id, order_id)


@router.get("/admin/api/iap")
async def iap_overview(_who: Me, min_refunds: Annotated[int, Query(ge=1, le=100)] = 2) -> dict:
    return await admin.iap_overview(min_refunds)


# --- 运营数据（只读；docs/运营数据.md）---------------------------------------------------

Days = Annotated[int, Query(ge=1, le=analytics_report.MAX_DAYS)]


@router.get("/admin/api/analytics/overview")
async def analytics_overview(_who: Me, days: Days = 30) -> dict:
    _require_db()
    return await analytics_report.overview(days)


@router.get("/admin/api/analytics/online")
async def analytics_online(day: dt.date, _who: Me) -> dict:
    _require_db()
    return await analytics_report.online_curve(day)


@router.get("/admin/api/analytics/retention")
async def analytics_retention(_who: Me, days: Days = 30) -> dict:
    _require_db()
    return await analytics_report.retention(days)


@router.get("/admin/api/analytics/matches")
async def analytics_matches(_who: Me, days: Days = 30) -> dict:
    _require_db()
    return await analytics_report.matches(days)


@router.get("/admin/api/analytics/client")
async def analytics_client(_who: Me, days: Days = 30, mode: str = "all") -> dict:
    _require_db()
    return await analytics_report.client_report(days, mode)


@router.get("/admin/api/analytics/tags")
async def analytics_tags(_who: Me) -> dict:
    _require_db()
    return {"tags": await analytics_report.tags()}


# --- 审批 -----------------------------------------------------------------------


@router.get("/admin/api/requests")
async def requests(_who: Me, all: bool = False) -> dict:  # noqa: A002 - 查询参数名
    return {"requests": await admin.list_requests(pending_only=not all)}


class DecisionBody(BaseModel):
    note: str = Field(default="", max_length=200)


@router.post("/admin/api/requests/{request_id}/approve")
async def approve(request_id: int, body: DecisionBody, who: Writer) -> dict:
    return await admin.decide(who, request_id, True, body.note)


@router.post("/admin/api/requests/{request_id}/reject")
async def reject(request_id: int, body: DecisionBody, who: Writer) -> dict:
    return await admin.decide(who, request_id, False, body.note)


@router.post("/admin/api/requests/{request_id}/cancel")
async def cancel(request_id: int, who: Writer) -> dict:
    return await admin.cancel(who, request_id)


# --- 邮件 -----------------------------------------------------------------------


class MailBody(BaseModel):
    to: str = Field(pattern=r"^(all|[0-9a-fA-F-]{36})$")
    title_zh: str = Field(max_length=60)
    body_zh: str = Field(default="", max_length=2000)
    title_en: str = Field(default="", max_length=60)
    body_en: str = Field(default="", max_length=2000)
    diamond: int = 0
    coin: int = 0
    items: list[str] = Field(default_factory=list, max_length=10)
    days: int = 30
    include_new_players: bool = False
    note: str = Field(default="", max_length=200)
    request_key: uuid.UUID


@router.post("/admin/api/mails")
async def send_mail(body: MailBody, who: Writer) -> dict:
    draft = admin.MailDraft(
        to=body.to.lower(), title_zh=body.title_zh, body_zh=body.body_zh, title_en=body.title_en,
        body_en=body.body_en, diamond=body.diamond, coin=body.coin, items=tuple(body.items),
        days=body.days, include_new_players=body.include_new_players, note=body.note)
    return await admin.submit_mail(who, draft, body.request_key)


@router.get("/admin/api/mails")
async def mails(_who: Me) -> dict:
    return {"mails": await admin.recent_mails(), "catalog": admin.attachable_items()}


@router.post("/admin/api/mails/{mail_id}/withdraw")
async def withdraw(mail_id: int, who: Writer) -> dict:
    return await admin.withdraw_mail(who, mail_id)


# --- 兑换码 ---------------------------------------------------------------------


class RedeemBody(BaseModel):
    mode: Literal["code", "batch"]
    code: str = Field(default="", max_length=64)
    max_uses: int | None = None   # 空 = 不限人数（045）
    count: int = 0
    campaign: str = Field(default="", max_length=64)
    diamond: int = 0
    coin: int = 0
    items: list[str] = Field(default_factory=list, max_length=10)
    days: int = 30
    starts_at: str = Field(default="", max_length=40)
    note: str = Field(default="", max_length=200)
    request_key: uuid.UUID


class RedeemWithdrawBody(BaseModel):
    code: str = Field(default="", max_length=64)
    campaign: str = Field(default="", max_length=64)


@router.post("/admin/api/redeem")
async def request_redeem(body: RedeemBody, who: Writer) -> dict:
    """建码一律进审批（要另一个管理员批准）。"""
    draft = admin.RedeemDraft(
        mode=body.mode, code=body.code, max_uses=body.max_uses, count=body.count, campaign=body.campaign,
        diamond=body.diamond, coin=body.coin, items=tuple(body.items), days=body.days,
        starts_at=body.starts_at, note=body.note)
    return await admin.request_redeem(who, draft, body.request_key)


@router.get("/admin/api/redeem")
async def redeem_codes(_who: Me) -> dict:
    return {"groups": await admin.recent_redeem(), "catalog": admin.attachable_items()}


@router.get("/admin/api/redeem/export")
async def export_redeem(campaign: Annotated[str, Query(max_length=64)], who: Writer) -> dict:
    """一个活动下全部的码（码是秘密，只给能改东西的管理员，记操作记录）。"""
    return {"campaign": campaign, "codes": await admin.export_redeem(who, campaign)}


@router.post("/admin/api/redeem/withdraw")
async def withdraw_redeem(body: RedeemWithdrawBody, who: Writer) -> dict:
    """撤回一个码或一整个活动。**不用批**：止血必须一个人立刻能做。"""
    if bool(body.code.strip()) == bool(body.campaign.strip()):
        raise HTTPException(status_code=400, detail="码和活动二选一")
    return await admin.withdraw_redeem(who, body.code.strip() or None, body.campaign.strip() or None)


# --- 公告 -----------------------------------------------------------------------


class AnnouncementBody(BaseModel):
    kind: str = "news"
    status: str = "draft"
    title_zh: str = Field(max_length=60)
    body_zh: str = Field(default="", max_length=4000)
    title_en: str = Field(default="", max_length=80)
    body_en: str = Field(default="", max_length=8000)
    image: str = Field(default="", max_length=200)
    popup: bool = False
    sort_order: int = 0
    starts_at: str
    ends_at: str | None = None
    preview_codes: str = Field(default="", max_length=200)
    version: str | None = None
    bump_revision: bool = False


@router.get("/admin/api/announcements")
async def announcements(_who: Me) -> dict:
    return {"announcements": await admin.list_announcements()}


@router.post("/admin/api/announcements")
async def create_announcement(body: AnnouncementBody, who: Writer) -> dict:
    return await admin.save_announcement(who, None, body.model_dump(), None, False)


@router.put("/admin/api/announcements/{announcement_id}")
async def update_announcement(announcement_id: int, body: AnnouncementBody, who: Writer) -> dict:
    return await admin.save_announcement(who, announcement_id, body.model_dump(), body.version, body.bump_revision)


@router.post("/admin/api/announcements/image")
async def upload_image(request: Request, who: Writer) -> dict:
    # 原始字节，不走 multipart（那要多装一个依赖）。边收边数，超了就停。
    chunks: list[bytes] = []
    total = 0
    async for chunk in request.stream():
        total += len(chunk)
        if total > IMAGE_UPLOAD_MAX:
            raise HTTPException(status_code=413, detail="原图最大 10 MB")
        chunks.append(chunk)
    if not chunks:
        raise HTTPException(status_code=400, detail="没有收到图片")
    return await admin.upload_announcement_image(who, b"".join(chunks))


# --- 举报 -----------------------------------------------------------------------


@router.get("/admin/api/reports")
async def reports(_who: Me, status: str = "open") -> dict:
    return {"reports": await admin.list_reports(status)}


@router.get("/admin/api/reports/{report_id}")
async def report(report_id: int, _who: Me) -> dict:
    return await admin.report_detail(report_id)


class ResolveBody(BaseModel):
    status: Literal["resolved", "dismissed"]
    note: str = Field(default="", max_length=500)


@router.post("/admin/api/reports/{report_id}/resolve")
async def resolve_report(report_id: int, body: ResolveBody, who: Writer) -> dict:
    return await admin.resolve_report(who, report_id, body.status, body.note)


# --- 世界频道 ---------------------------------------------------------------------


@router.get("/admin/api/world")
async def world(_who: Me, player_id: uuid.UUID | None = None) -> dict:
    return {"messages": await admin.recent_world(player_id)}


class HideBody(BaseModel):
    reason: str = Field(default="", max_length=200)


@router.post("/admin/api/world/{message_id}/hide")
async def hide_world_message(message_id: int, body: HideBody, who: Writer) -> dict:
    return await admin.hide_world_message(who, message_id, body.reason)


# --- 操作记录 -------------------------------------------------------------------


@router.get("/admin/api/audit")
async def audit(_who: Me) -> dict:
    return {"audit": await admin.recent_audit()}


# --- 服务控制：维护 / 关闭排位与休闲匹配（OPS-05）--------------------------------


class ServiceControlBody(BaseModel):
    # 后台读到的那一版。对不上回 409 让它刷新 —— 不靠前端禁用按钮防并发（任务书 §二.4）。
    version: int
    maintenance: bool
    # 排位与休闲**共用**这一个（2026-10-12 用户拍板）。后台按钮文案要写明范围，
    # 别让人以为只关 ranked。
    matchmaking: bool
    maintenance_notice_zh: str = Field("", max_length=500)
    maintenance_notice_en: str = Field("", max_length=500)
    matchmaking_notice_zh: str = Field("", max_length=500)
    matchmaking_notice_en: str = Field("", max_length=500)
    # 仅供展示，到点不自动开服。必须带时区。
    expected_back_at: dt.datetime | None = None
    reason: str = Field(..., min_length=1, max_length=500)


@router.get("/admin/api/service-control")
async def service_control_get(_who: Me) -> dict:
    return await admin.service_control_state()


@router.put("/admin/api/service-control")
async def service_control_put(body: ServiceControlBody, who: Writer) -> dict:
    return await admin.set_service_control(
        who, version=body.version, maintenance=body.maintenance, matchmaking=body.matchmaking,
        maintenance_notice_zh=body.maintenance_notice_zh,
        maintenance_notice_en=body.maintenance_notice_en,
        matchmaking_notice_zh=body.matchmaking_notice_zh,
        matchmaking_notice_en=body.matchmaking_notice_en,
        expected_back_at=body.expected_back_at, reason=body.reason)
