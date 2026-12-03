"""聊天表情（大表情）清单与归属判定（2026-11-30，docs/聊天系统设计.md「表情」一节）。

清单在 data/stickers.json，客户端、战斗服务器、这里读同一份（同 avatar_catalog 读 data/avatars.json）。

## 网络上只传 id

表情消息的 payload 是 {"sticker_id": 2}，**不传图、不传文字** —— 同快捷短语那套
（scripts/multiplayer/ChatPhrases.gd 顶部）：内容审核归零、载荷有上界。
body 由服务端写成「[表情：赞]」：旧版本的包不认识 kind='sticker'，照样把 body 当文字画出来，
看到的是一句能看懂的话而不是一个空气泡（与语音的「[语音 12″]」同一个道理，见 chat.VOICE_KIND）。

## 要不要解锁

不写在清单里，**按商城目录判**（shop.requires_entitlement）：content_id 在 data/shop.json 里 =
要归属，不在 = 人人免费。发放走现成的路（邮件附件、兑换码、商城），一行新代码都不用。

## 三个地方要判归属

  私聊 / 世界频道   这里（require_usable），账号服务器自己查得到归属表
  房间 / 对局内      战斗服务器查不了库 → 出战名片里带一份「这个人能用哪些表情」（loadout.py），
                     战斗服务器只认名片（scripts/multiplayer/BattleCard.gd 的 stickers_of）
"""

from __future__ import annotations

import dataclasses
import json
import os
import pathlib

_REPO_ROOT = pathlib.Path(__file__).resolve().parents[2]
_CATALOG_PATH = pathlib.Path(
    os.environ.get("GLORY_STICKER_CATALOG", _REPO_ROOT / "data" / "stickers.json")
)

# 出战名片里最多带几个表情 id。名片有长度上限（BattleCard.MAX_CARD_CHARS = 3072），
# 2026-10-19 量过的最大名片是 2037；64 个三位数 id 约 260 字节、base64 之后约 350，仍放得下。
# test_loadout 量着带满之后的最大名片。
MAX_CARD_STICKERS = 64

# 消息类型词登记在 chat.STICKER_KIND（私聊类型词的唯一登记处，见 tests/test_chat_kind_migration_stdlib.py）。

_cache: tuple[float, dict] | None = None


class StickerUnavailable(RuntimeError):
    """清单读不到 / 坏了。路由层转 503 —— 这是部署问题（deploy/update.sh 漏复制），不是玩家的错。"""


class StickerRejected(RuntimeError):
    def __init__(self, status: int, code: str, message: str) -> None:
        super().__init__(message)
        self.status = status
        self.code = code
        self.message = message


@dataclasses.dataclass(frozen=True)
class Sticker:
    id: int
    content_id: str
    name: str
    name_en: str


def _load() -> dict[int, Sticker]:
    """读清单，按 mtime 缓存。读不到就抛 StickerUnavailable（不降级成空表：
    空表 = 谁都发不了表情，而运维那边什么错都看不到）。"""
    global _cache
    try:
        mtime = _CATALOG_PATH.stat().st_mtime
    except OSError as exc:
        raise StickerUnavailable(
            "读不到表情清单 %s —— 检查 deploy/update.sh 的「复制后端要读的数据文件」那一段" % _CATALOG_PATH
        ) from exc
    if _cache is not None and _cache[0] == mtime:
        return _cache[1]
    try:
        data = json.loads(_CATALOG_PATH.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise StickerUnavailable("表情清单 %s 解析失败" % _CATALOG_PATH) from exc
    out: dict[int, Sticker] = {}
    for raw in data.get("stickers", []):
        sticker = Sticker(
            id=int(raw["id"]),
            content_id=str(raw["content_id"]),
            name=str(raw.get("name", raw["content_id"])),
            name_en=str(raw.get("name_en", raw.get("name", raw["content_id"]))),
        )
        if sticker.id <= 0:
            raise StickerUnavailable("表情清单里有非正数 id：%d" % sticker.id)
        if sticker.id in out:
            raise StickerUnavailable("表情清单里有重复 id：%d" % sticker.id)
        out[sticker.id] = sticker
    if len(out) > MAX_CARD_STICKERS:
        # 名片带不下全部表情的那天，要先改名片的带法（例如只带要归属的那些），
        # 而不是悄悄截断 —— 截断的症状是「买了的表情在房间里发不出去」，不报错。
        raise StickerUnavailable("表情超过 %d 个，出战名片带不下，先改 loadout 的带法" % MAX_CARD_STICKERS)
    _cache = (mtime, out)
    return out


def all_stickers() -> list[Sticker]:
    return sorted(_load().values(), key=lambda s: s.id)


def get(sticker_id: int) -> Sticker | None:
    return _load().get(int(sticker_id))


def usable_ids(owned: set[str]) -> list[int]:
    """这个人能用的表情 id（升序）。owned 是归属表里的内容 id（含体验，trial.read_usable 给的）。"""
    from app import shop

    return [s.id for s in all_stickers()
            if not shop.requires_entitlement(s.content_id) or s.content_id in owned]


def body_text(sticker: Sticker) -> str:
    """写进 body 的兜底文字，给旧客户端与会话列表的预览看。

    中文定死（同语音的「[语音 12″]」）：新客户端按 payload 里的 id 本地化，不读这句。
    长度要放得进 world_messages 的 sticker 分支（database/048，1–32 字）。
    """
    return "[表情：%s]" % sticker.name


def parse_payload(payload: dict | None) -> int:
    """从客户端传的 payload 里取出 sticker_id。形状不对抛 StickerRejected(400)。

    bool 是 int 的子类，要单独挡：{"sticker_id": true} 不该被当成 1 号。
    """
    raw = (payload or {}).get("sticker_id")
    if not isinstance(raw, int) or isinstance(raw, bool) or raw <= 0:
        raise StickerRejected(400, "sticker_bad_payload", "表情消息缺少有效的表情编号")
    return raw


async def require_usable(player_id, sticker_id: int) -> Sticker:
    """这个人能不能发这个表情。能就返回它，不能抛 StickerRejected。

    🔴 必须查归属：客户端只是把没解锁的灰掉，改过的客户端照样能发任意 id。
    """
    from app import shop, trial

    try:
        sticker = get(sticker_id)
    except StickerUnavailable as exc:
        raise StickerRejected(503, "sticker_unavailable", "表情暂时不可用，请稍后再试") from exc
    if sticker is None:
        raise StickerRejected(400, "sticker_unknown", "没有这个表情（可能需要更新游戏）")
    if shop.requires_entitlement(sticker.content_id):
        if sticker.content_id not in await trial.read_usable(player_id):
            raise StickerRejected(403, "sticker_locked", "这个表情还没有解锁")
    return sticker


def validated_payload(sticker: Sticker) -> dict:
    """落库 / 推送用的 payload：只有 id。名字与图都由收的那头按清单查，换语言、换图都不用动库。"""
    return {"sticker_id": sticker.id}
