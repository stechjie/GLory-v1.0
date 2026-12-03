"""出战名片：账号服务器盖章、战斗服务器认章。

配套 `database/011_loadout.sql`、`scripts/multiplayer/BattleCard.gd`（战斗服务器验章），
设计见 `docs/商城系统设计.md` 第五节。

## 为什么需要它

战斗服务器不认识玩家。它不知道你是谁、买过什么，以前只能信手机报上来的 ——
手机被改了就能用没买的，手机重开忘了就用不上买了的。更糟的是同一件事有三种做法：
宠物跟着棋盘每回合报一次、种族准备时报一次、名字头像则是把**登录令牌**交给战斗服务器
让它回头去问账号服务器（那个令牌从商城上线起能花钻石）。

出战名片把这三条收成一条：

    账号服务器把它记着的「你这局带进去的东西」签个名发给你
    → 你连战斗服务器时把名片交上去
    → 战斗服务器用公钥验签，整张名片记在座位上，**整局都以它为准**

重连回到同一个座位，名片还在，宠物 / 种族 / 头像全都一样。以后加对局里别人看得见的皮肤、
加要解锁的种族，就是往名片里加一个字段，**不再发明第四种做法**。
（棋盘皮肤只有自己看得见，不进名片，见下面「棋盘皮肤」一节。）

## 分工

- 账号服务器（这里）：「你有没有资格用」—— 每一样都过 `shop.requires_entitlement`，
  没资格的直接不写进名片（或换成默认值）。
- 战斗服务器（BattleCard.gd / RacePick.gd）：「这个组合合不合规则」—— 例如种族必须正好 4 个。
  那边有棋子表，这边没有；两边各写一个「4」迟早会分叉。

## 线格式

    <base64(名片 JSON 的原始字节)>.<base64(RSA 签名)>

**签的是 JSON 的原始字节，验的也是同一串字节** —— 战斗服务器先验签、再解析，
从不重新序列化。这样就没有「两边 JSON 排版不一样导致验签失败」这一类问题。

签名算法：RSA-2048 / PKCS#1 v1.5 / SHA-256。**不能换成 PSS** —— Godot 底下的 mbedtls
对 RSA 默认走 PKCS#1 v1.5，2026-09-16 实测过（见设计文档第五节）。
"""

from __future__ import annotations

import base64
import dataclasses
import json
import logging
import os
import pathlib
import re
import secrets
import time
import uuid

from app import avatar_catalog, db, ranked, shop, stickers, trial

log = logging.getLogger("glory.loadout")

# 名片格式版本。战斗服务器只认它认识的版本（BattleCard.VERSION）。
# 往名片里**加**字段不用升它（战斗服务器按名取、缺了用默认）；
# **改**某个字段的含义才要升。
CARD_VERSION = 1

# 名片有效期。玩家是在「马上要连战斗服务器」那一刻才拿的，连上只要几秒。
#
# 刻意很短：名片在网络上跑（虽然有 DTLS），被截走的话能冒充的时间就是这么长。
# 重连**不需要**新名片 —— 名片在第一次入座时就记在座位上了，见 BattleCard.gd。
CARD_TTL_SEC = 60

# 种族 id 的格式。与 database/011_loadout.sql 的约束一致 —— 这里先挡，
# 那边是最后一道（报 500），这里能给出 400 和一句人话。
_RACE_ID = re.compile(r"^[a-z0-9_]{1,32}$")
MAX_RACES = 16


class LoadoutRejected(RuntimeError):
    def __init__(self, code: str, message: str) -> None:
        super().__init__(message)
        self.code = code
        self.message = message


class CardKeyMissing(RuntimeError):
    """没配私钥。路由层转 503 —— 这是服务器配置问题，不是玩家的错。"""


# --- 出战种族 -----------------------------------------------------------------


def clean_races(value: object) -> list[str]:
    """格式校验。**不校验「必须几个」**，那是战斗服务器的规则（见模块开头）。

    去重但保序 —— 玩家点选的顺序对他有意义，战斗服务器会自己按棋子表排。
    """
    if not isinstance(value, list):
        raise LoadoutRejected("bad_races", "种族选择的格式不对")
    if not value or len(value) > MAX_RACES:
        raise LoadoutRejected("bad_races", "种族数量不对")
    out: list[str] = []
    for raw in value:
        if not isinstance(raw, str) or not _RACE_ID.match(raw):
            raise LoadoutRejected("bad_races", "种族 id 格式不对")
        if raw in out:
            raise LoadoutRejected("bad_races", "种族重复了")
        out.append(raw)
    return out


# Same order as the race cards in data/units/race_units.json.
_PREP_RACE_ORDER = ("god", "dark", "undead", "human", "crimson")


def effective_prep_races(saved: list[str] | None, owned: set[str]) -> list[str]:
    available = [race for race in _PREP_RACE_ORDER if race in owned]
    picked = [race for race in available if race in (saved or [])]
    count = min(4, len(available))
    return picked if len(picked) == count else available[:count]


async def read_races(player_id: uuid.UUID) -> list[str] | None:
    async with db.pool().acquire() as conn:
        value = await conn.fetchval(
            "select selected_races from players where player_id = $1", player_id)
    owned = await trial.read_usable(player_id)
    return effective_prep_races(value, owned) or None


async def save_races(player_id: uuid.UUID, races: list[str]) -> list[str]:
    """存出战种族。**每一族都要有资格用** —— 今天所有族都免费，
    以后某一族放进商城卖，没买的人就存不进去。"""
    clean = clean_races(races)
    owned = await trial.read_usable(player_id)
    for race in clean:
        if shop.requires_entitlement(race) and race not in owned:
            raise LoadoutRejected("race_not_owned", "你还没有解锁这个种族")
    available = [r for r in _PREP_RACE_ORDER if r in owned]
    if len(clean) != min(4, len(available)):
        raise LoadoutRejected("bad_races", "请选满当前已解锁的种族，最多 4 个")
    async with db.pool().acquire() as conn:
        await conn.execute(
            "update players set selected_races = $2 where player_id = $1",
            player_id, clean)
    return clean


# --- 棋盘皮肤 -----------------------------------------------------------------
#
# 在「备战」页换，显示在对局里的摆放界面（docs/棋盘皮肤.md，database/021_prep_skin.sql）。
#
# 11-18 起**进名片**（字段 `skin`，只在不是默认时带）：对局里别人清路时，按那一路主人的皮肤
# 演扫光（火 / 樱花 / 冰雪 / 夜荧光）。资格在 build_loadout 里和头像宠物一样再过一遍。
#
# 皮肤 id 不查目录：卖的皮肤一定在商城目录里（shop.requires_entitlement 管），不在目录里的
# 一律当免费。手机上没有这张图就显示默认，所以存了一个手机不认识的 id 也不会出事。

PREP_SKIN_DEFAULT = "prep_skin_default"
# 与 database/021_prep_skin.sql 的约束一致 —— 这里先挡，给出 400 和一句人话。
_PREP_SKIN_ID = re.compile(r"^prep_skin_[a-z0-9_]{1,54}$")


def clean_prep_skin(value: object) -> str | None:
    """格式校验。选回默认一律返回 None（库里存 null，同一个意思只有一种写法）。"""
    if value is None or value == "" or value == PREP_SKIN_DEFAULT:
        return None
    if not isinstance(value, str) or not _PREP_SKIN_ID.match(value):
        raise LoadoutRejected("bad_prep_skin", "皮肤 id 格式不对")
    return value


async def _prep_skin_usable(player_id: uuid.UUID, skin: str) -> bool:
    if not shop.requires_entitlement(skin):
        return True
    return skin in await trial.read_usable(player_id)


async def read_prep_skin(player_id: uuid.UUID) -> str | None:
    """None = 默认。退款收回之后库里可能还指着那张 —— 读的时候再过一遍资格，没资格就当默认。"""
    async with db.pool().acquire() as conn:
        skin = await conn.fetchval("select prep_skin from players where player_id = $1", player_id)
    if skin and not await _prep_skin_usable(player_id, skin):
        return None
    return skin or None


async def save_prep_skin(player_id: uuid.UUID, value: object) -> str | None:
    """存棋盘皮肤。卖的皮肤要先买了才能选。"""
    skin = clean_prep_skin(value)
    if skin is not None and not await _prep_skin_usable(player_id, skin):
        raise LoadoutRejected("prep_skin_not_owned", "你还没有这个皮肤")
    async with db.pool().acquire() as conn:
        await conn.execute(
            "update players set prep_skin = $2 where player_id = $1", player_id, skin)
    return skin


# --- 名片内容 -----------------------------------------------------------------


@dataclasses.dataclass(frozen=True)
class Loadout:
    player_id: str
    friend_code: str
    player_name: str
    avatar: str
    avatar_frame: str
    pet: str
    races: list[str]
    # 段位（0..7）。**-1 = 没打过排位**，不是 0 —— 0 是第一段（黑铁），
    # 默认成 0 会让所有新玩家在房间里顶着一个没打过的段位。
    tier: int = -1
    # 棋盘皮肤 id；空串 = 默认（名片上不带这个字段）。
    prep_skin: str = ""
    # 能用的聊天表情 id（2026-11-30，app/stickers.py）。战斗服务器查不了归属表，
    # 房间 / 对局里发表情只认名片上的这一份（BattleCard.stickers_of）。空 = 名片上不带这个字段。
    stickers: tuple[int, ...] = ()


async def build_loadout(player_id: uuid.UUID) -> Loadout:
    """从账号服务器记着的状态组出名片内容。

    🔴 **每一样都在这里再过一遍资格。** 写入时（换头像、换宠物、存种族）已经校验过，
    但那之后可能发生退款收回 —— 名片是战斗服务器唯一认的东西，这里是最后一道。
    没资格的一律**换成默认 / 去掉**，不报错：玩家该能继续玩，只是用不上那一样。
    """
    async with db.pool().acquire() as conn:
        row = await conn.fetchrow(
            "select friend_code, player_name, avatar, avatar_frame, showcase_pet, selected_races,"
            " prep_skin from players where player_id = $1",
            player_id,
        )
        # 段位（第 6 步）。**打过至少一局排位才带** —— 一局没打就顶着「黑铁」
        # 在房间里被人看见，是把「还没开始」显示成「打得很差」。
        rank_row = await conn.fetchrow(
            "select score, games from player_ranked where player_id = $1", player_id)
    if row is None:
        raise LoadoutRejected("player_not_found", "该身份没有对应的玩家，请重新登录")
    owned = await trial.read_usable(player_id)

    def entitled(content_id: str) -> bool:
        return bool(content_id) and (
            not shop.requires_entitlement(content_id) or content_id in owned)

    avatar = str(row["avatar"] or "")
    if not entitled(avatar):
        avatar = avatar_catalog.default_avatar()
    frame = str(row["avatar_frame"] or "")
    if not entitled(frame):
        frame = avatar_catalog.default_frame()

    pet = str(row["showcase_pet"] or "")
    # 宠物全部在商品目录里（新手三选一也是经归属表发的），所以这里一定会查归属。
    # 体验到期 / 退款收回：退回 read_pets 给客户端看的那一只（第一只永久拥有的），两边对得上。
    if pet and not (shop.is_pet(pet) and entitled(pet)):
        pet = (await shop.read_pets(player_id)).active

    # The displayed default and the signed battle card must use the same lineup.
    races = effective_prep_races(row["selected_races"], owned)

    # 棋盘皮肤：格式不对或没资格（退款收回）就当默认，不进名片。
    skin = str(row.get("prep_skin") or "")
    if skin and (skin == PREP_SKIN_DEFAULT or not _PREP_SKIN_ID.match(skin) or not entitled(skin)):
        skin = ""

    # 聊天表情：清单读不到（部署漏复制 data/stickers.json）就不带 —— 房间里发不了表情，
    # 但入座、开局一样都不能被它拖垮。日志里喊出来。
    try:
        usable_stickers = tuple(stickers.usable_ids(owned)[:stickers.MAX_CARD_STICKERS])
    except stickers.StickerUnavailable:
        log.exception("出战名片不带表情：表情清单读不到")
        usable_stickers = ()

    return Loadout(
        player_id=str(player_id),
        friend_code=str(row["friend_code"] or ""),
        player_name=str(row["player_name"] or ""),
        avatar=avatar,
        avatar_frame=frame,
        pet=pet,
        races=races,
        # 换算口径只有一处：ranked.tier_of。客户端和这里都不许再除一遍。
        tier=ranked.tier_of(int(rank_row["score"]))
            if rank_row is not None and int(rank_row["games"]) > 0 else -1,
        prep_skin=skin,
        stickers=usable_stickers,
    )


async def seedling_races(player_id: uuid.UUID, chosen: list[str] | None) -> list[str]:
    """Check a temporary lineup against every unlocked race, including a fifth race.

    Prep keeps four permanent races; Seedling may choose any three unlocked races
    without changing that permanent selection.
    """
    owned = await trial.read_usable(player_id)
    available = [race for race in ("human", "god", "dark", "undead", "crimson")
                 if race in owned]
    return validate_seedling_races(available, chosen)


async def require_ranked_races(player_id: uuid.UUID, normal: bool = False) -> None:
    validate_ranked_races((await build_loadout(player_id)).races, normal)


def validate_ranked_races(races: list[str], normal: bool = False) -> None:
    if len(races) < 4:
        raise LoadoutRejected("ranked_need_four_races", "排位模式需在备战区携带至少4个已解锁种族。")


async def require_normal_races(player_id: uuid.UUID) -> None:
    """A 21-round casual match needs four currently usable prep races."""
    validate_normal_races((await build_loadout(player_id)).races)


def validate_normal_races(races: list[str]) -> None:
    if len(races) < 4:
        raise LoadoutRejected("normal_need_four_races",
                              "普通模式需在备战区携带至少 4 个已解锁种族")


def validate_seedling_races(available: list[str], chosen: list[str] | None) -> list[str]:
    if not available:
        raise LoadoutRejected("no_races", "请先在备战区选择种族")
    if chosen is None:
        if len(available) > 3:
            raise LoadoutRejected("seedling_races_required", "青苗每局最多选择 3 个种族，请先选好出战种族")
        return list(available)
    if not 1 <= len(chosen) <= 3 or len(set(chosen)) != len(chosen) or any(
        race not in available for race in chosen
    ):
        raise LoadoutRejected("bad_seedling_races", "青苗只能选择已解锁的 1 至 3 个种族")
    return list(chosen)


def card_payload(
    loadout: Loadout,
    now: float | None = None,
    match_uid: str = "",
    team: int = -1,
    mode: str = "casual",
    seat: int = -1,
    patch_version: dict | None = None,
    ai_seats: list[dict] | None = None,
) -> dict:
    """名片的 JSON 结构。字段名与 BattleCard.gd 一一对应（test_loadout 钉着）。

    `match_uid` / `team` 是**匹配出来的对局**才有的（app/matchmaking.py）。
    自己建房、加房间号进去的那条路不带它们，字段根本不出现 ——
    战斗服务器按名取、缺了就走原来的自定义房间那条路。

    🔴 **加字段不升 CARD_VERSION。** 见上面那条常量的注释：战斗服务器按名取、
    缺了用默认，所以加字段是向后兼容的。升版本会让**旧战斗服务器拒掉所有新名片**
    —— 那才是真正的破坏性变更，留给「改某个字段的含义」时用。
    """
    issued = int(time.time() if now is None else now)
    payload = {
        "v": CARD_VERSION,
        "pid": loadout.player_id,
        "code": loadout.friend_code,
        "name": loadout.player_name,
        "avatar": loadout.avatar,
        "frame": loadout.avatar_frame,
        "pet": loadout.pet,
        "races": list(loadout.races),
        "iat": issued,
        "exp": issued + CARD_TTL_SEC,
        # 一次性编号。战斗服务器在有效期内记着用过的，同一张名片交第二次就拒 ——
        # 被截走的名片不能拿去再占一个座位。
        "jti": secrets.token_hex(12),
    }
    # 段位：房间里给别人看的（协议 32 起，第 6 步）。没打过排位就不带这个字段，
    # 战斗服务器按名取、缺了不显示徽章。
    if loadout.tier >= 0:
        payload["tier"] = int(loadout.tier)
    # 棋盘皮肤（11-18）：别人清路时按它演扫光。默认皮肤不带，省名片长度。
    if loadout.prep_skin:
        payload["skin"] = loadout.prep_skin
    # 聊天表情（2026-11-30）：房间 / 对局里能发哪些。旧战斗服务器不认识这个字段 ——
    # 加字段向后兼容（见 CARD_VERSION）。新战斗服务器拿到没有这个字段的旧名片：一个都不让发。
    if loadout.stickers:
        payload["stickers"] = [int(s) for s in loadout.stickers]
    if match_uid and team >= 0:
        # 会合键：六个人拿着同一个 match 各自连上去，谁先到谁建房，后到的进同一间。
        # 账号服务器说不出「去几号房」—— 房间是客户端连上去才建的（第 4a 步的发现）。
        payload["match"] = match_uid
        payload["team"] = int(team)
        if mode in ("casual", "casual_normal", "ranked", "ranked_normal"):
            payload["mode"] = "ranked" if mode.startswith("ranked") else "casual"
            payload["ruleset"] = "seedling" if mode == "casual" else "normal"
        # 本队里坐几号位（0~2，10-08）：组队房里选的位置带进对局。旧战斗服务器不认识这个字段，
        # 照旧按到达顺序坐第一个空位 —— 加字段向后兼容（见上面 CARD_VERSION 那条）。
        if 0 <= seat <= 2:
            payload["seat"] = int(seat)
        # AI 补位的座位（app/matchmaking.py）：战斗服务器照这份放 AI、立刻开局。
        # 旧战斗服务器不认识这个字段，照旧等 90 秒再补 AI（排位则关房）—— 加字段向后兼容。
        #
        # 🔴 写成 [座位, 昵称, 头像 id] 的**数组**而不是对象：名片有 MAX_CARD_CHARS 上限
        # （BattleCard.gd，2048），最大名片已经 1673。五个带键名的对象会顶破它，
        # 表现是 AI 补位的对局谁都进不去。test_card_with_five_ai_seats_still_fits 量着。
        if ai_seats:
            payload["ai"] = [[int(ai["slot"]), str(ai["name"])[:16], str(ai.get("avatar", ""))[:16], str(ai.get("avatar_frame", ""))[:64]]
                             for ai in ai_seats if 0 <= int(ai.get("slot", -1)) < 6]
            # 这桌 AI 的难度段位（11-07，五档难度）：一桌一个数，不进每个座位（名片有长度上限）。
            # 旧战斗服务器不认识这个字段，AI 照旧用默认档 —— 加字段向后兼容。
            if "tier" in ai_seats[0]:
                payload["ai_tier"] = max(0, min(4, int(ai_seats[0]["tier"])))
    if patch_version is not None:
        payload["patch"] = dict(patch_version)
    return payload


# --- 签名 ---------------------------------------------------------------------

_key_cache: tuple[str, float, object] | None = None


def _key_path() -> str:
    from app.config import get_settings

    return get_settings().battle_card_key_file.strip()


def _private_key():
    """读私钥，按 (路径, mtime) 缓存。轮换密钥时换文件即可，不用重启。"""
    global _key_cache
    path = _key_path()
    if not path:
        raise CardKeyMissing("没有配置 GLORY_BATTLE_CARD_KEY_FILE")
    try:
        mtime = os.stat(path).st_mtime
    except OSError as exc:
        raise CardKeyMissing("读不到名片私钥 %s" % path) from exc
    if _key_cache is not None and _key_cache[0] == path and _key_cache[1] == mtime:
        return _key_cache[2]

    from cryptography.hazmat.primitives import serialization

    key = serialization.load_pem_private_key(pathlib.Path(path).read_bytes(), password=None)
    _key_cache = (path, mtime, key)
    return key


def sign(payload: dict) -> str:
    """把名片序列化并签名，返回线格式。"""
    from cryptography.hazmat.primitives import hashes
    from cryptography.hazmat.primitives.asymmetric import padding

    # 紧凑、不转义中文 —— 名字里的中文按 UTF-8 原样进去，名片更短。
    # 顺序无所谓：战斗服务器验的是这串字节本身，不会重新序列化。
    body = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    signature = _private_key().sign(body, padding.PKCS1v15(), hashes.SHA256())
    return "%s.%s" % (
        base64.b64encode(body).decode("ascii"),
        base64.b64encode(signature).decode("ascii"),
    )


async def issue_card(player_id: uuid.UUID, match_uid: str = "", team: int = -1,
                     mode: str = "casual", seat: int = -1, patch_version: dict | None = None,
                     seedling_lineup: list[str] | None = None,
                     ai_seats: list[dict] | None = None) -> str:
    profile = await build_loadout(player_id)
    if mode == "casual" and match_uid:
        profile = dataclasses.replace(
            profile, races=await seedling_races(player_id, seedling_lineup))
    elif mode == "casual_normal" and match_uid:
        validate_normal_races(profile.races)
    if mode.startswith("ranked") and match_uid:
        validate_ranked_races(profile.races, mode == "ranked_normal")
    return sign(card_payload(profile, match_uid=match_uid,
                             team=team, mode=mode, seat=seat, patch_version=patch_version,
                             ai_seats=ai_seats))
