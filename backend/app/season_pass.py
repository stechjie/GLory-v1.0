"""赛季通行证（docs/赛季通行证设计.md，database/049_season_pass.sql）。

## 赛季

和排位共用 `ranked_seasons`（015）：当前赛季 = `started_at <= now() < ends_at` 的那一行。
每季的奖励在 `data/season_pass.json`，只有这里读；**没配的赛季 = 那一季没有通行证**。

## 经验

只在对局结算里加（`ranked.settle` 调 `award_match`），和账号经验同一个公式、同一个事务。
战报按 match_uid 只结算一次，所以经验天然不会重复加。
被 AI 代打超过一半回合的座位不给（挂机刷经验）。

🔴 **通行证出错不能拖垮对局结算。** `award_match` 整段在保存点里，出错只回滚自己、记日志，
战报照常入库（同 `invites.maybe_reward`）。

## 领取只算一次

每格（玩家 + 赛季 + 等级 + 轨）一行领取记录，主键挡重复。领取事务的加锁顺序是
**钱包 → 通行证行**，和对局结算（升级奖励先锁钱包、再加通行证经验）同一个顺序，不会互相死锁。
两台手机同时点，第二个在锁上等到第一个提交，然后看见「已领过」。

## 赛季结束

没领的东西由 `settle_ended`（seasons.loop 每 5 分钟调）直接发到账，再发一封无附件的通知邮件。
一个人一个事务；中途崩了下次接着来，已发的有领取记录，不会重发。
"""

from __future__ import annotations

import dataclasses
import datetime as dt
import json
import logging
import os
import pathlib
import uuid
from typing import Any

import asyncpg

from app import db, progression, shop, trial

log = logging.getLogger("glory.season_pass")

_REPO_ROOT = pathlib.Path(__file__).resolve().parents[2]
_CONFIG_PATH = pathlib.Path(
    os.environ.get("GLORY_SEASON_PASS_CONFIG", _REPO_ROOT / "data" / "season_pass.json"))

TRACKS = ("free", "vip")
REWARD_TYPES = ("coin", "diamond", "item", "trial")
# 付费变强的东西一律不进通行证（设计第一节）。
FORBIDDEN_ITEM_KINDS = ("unit", "race")
MAX_REWARDS_PER_CELL = 5  # 2026-12-01 从 4 改：第 1 季 Lv80 放一整套 5 个珊瑚表情
# 单样奖励的上限。只防手滑（多打两个 0），不是策划限制。
MAX_AMOUNT = {"coin": 100_000, "diamond": 10_000}
# 流水、归属的来源名。登记在 shop.SOURCES。
SOURCE = "season_pass"
# 体验卡流水的 kind（047 的 check 只放行这几种，发放记 grant）。
TRIAL_KIND = "grant"
# 0 = 免费，1 = VIP，2 = 豪华。
TIER_FREE, TIER_VIP, TIER_DELUXE = 0, 1, 2
# 赛季结束通知邮件的发件人（mails.actor 不许空）。
AUTO_ACTOR = "auto"


class PassUnavailable(RuntimeError):
    """配置读不到 / 坏了。路由层转 503 —— 这是部署或配置问题，不是玩家的错。"""


class PassRejected(RuntimeError):
    """业务拒绝。code 进 X-Glory-Reason，message 可以直接给玩家看。"""

    def __init__(self, code: str, message: str) -> None:
        super().__init__(message)
        self.code = code
        self.message = message


INACTIVE = ("pass_inactive", "本赛季没有通行证")
NOTHING = ("pass_nothing", "没有可以领取的奖励")


# --- 配置 ---------------------------------------------------------------------


@dataclasses.dataclass(frozen=True)
class Reward:
    type: str
    amount: int = 0
    item_id: str = ""
    target: str = ""
    days: int = 0

    def to_dict(self) -> dict:
        out: dict[str, Any] = {"type": self.type}
        if self.type in ("coin", "diamond"):
            out["amount"] = self.amount
        elif self.type == "item":
            item = shop.content_item(self.item_id)
            out.update({"item_id": self.item_id, "kind": item.kind if item else "",
                        "name": item.name if item else self.item_id,
                        "name_en": item.name_en if item else self.item_id})
        else:
            item = shop.content_item(self.target)
            out.update({"target": self.target, "days": self.days,
                        "kind": item.kind if item else "",
                        "name": item.name if item else self.target,
                        "name_en": item.name_en if item else self.target})
        return out


@dataclasses.dataclass(frozen=True)
class SeasonConfig:
    season: int
    max_level: int
    xp_per_level: int
    deluxe_bonus_levels: int
    overflow: tuple[Reward, ...]
    # (等级, 轨) → 奖励。没有的格子不在里面。
    cells: dict[tuple[int, str], tuple[Reward, ...]]
    # 钻石买等级（第十二节）：每级多少钻、每季最多买几级。
    level_price: int = 25
    max_bought: int = 55
    # 赛季结束前多少小时停卖 VIP / 豪华 / 升级（真钱）。
    sale_stop_hours: int = 48

    @property
    def xp_to_max(self) -> int:
        """到满级要的总经验。"""
        return (self.max_level - 1) * self.xp_per_level

    @property
    def deluxe_bonus_xp(self) -> int:
        return self.deluxe_bonus_levels * self.xp_per_level

    def rewards(self, level: int, track: str) -> tuple[Reward, ...]:
        return self.cells.get((level, track), ())


_cache: tuple[float, dict[int, SeasonConfig]] | None = None


def _bad(where: str, why: str) -> PassUnavailable:
    return PassUnavailable("通行证配置 %s 不对：%s：%s" % (_CONFIG_PATH.name, where, why))


def _int(value: Any, where: str, what: str, low: int, high: int) -> int:
    if isinstance(value, bool) or not isinstance(value, int) or not low <= value <= high:
        raise _bad(where, "%s 要是 %d 到 %d 的整数，现在是 %r" % (what, low, high, value))
    return value


def _reward(raw: Any, where: str, *, allow_item: bool) -> Reward:
    if not isinstance(raw, dict):
        raise _bad(where, "每样奖励要是一个对象")
    kind = raw.get("type")
    if kind not in REWARD_TYPES:
        raise _bad(where, "不认识的奖励类型 %r（只能是 %s）" % (kind, " / ".join(REWARD_TYPES)))
    if kind in ("coin", "diamond"):
        return Reward(kind, amount=_int(raw.get("amount"), where, kind, 1, MAX_AMOUNT[kind]))
    if kind == "item":
        if not allow_item:
            raise _bad(where, "满级宝箱只能放金币、钻石、体验卡（外观只能拥有一份，不能循环发）")
        item_id = str(raw.get("item_id", ""))
        item = shop.content_item(item_id)
        if item is None:
            raise _bad(where, "外观 %r 不在 data/shop.json 里（不在里面的要么拼错了，要么本来就人人免费）"
                       % item_id)
        if item.kind in FORBIDDEN_ITEM_KINDS:
            raise _bad(where, "%r 是%s，通行证不发会影响胜负的东西" % (item_id, item.kind))
        return Reward(kind, item_id=item_id)
    target = str(raw.get("target", ""))
    if not trial.kind_of(target):
        raise _bad(where, "体验卡目标 %r 不对（要是 shop.json 里的种族 / 宠物 / 棋盘皮肤）" % target)
    days = raw.get("days")
    if days not in trial.DAYS:
        raise _bad(where, "体验卡天数只能是 %s，现在是 %r" % ("/".join(map(str, trial.DAYS)), days))
    # 种族体验卡可以放：只是限时体验，不是拥有（047 的「体验不是拥有」）。
    return Reward(kind, target=target, days=int(days))


def _rewards(raw: Any, where: str, *, allow_item: bool = True) -> tuple[Reward, ...]:
    if not isinstance(raw, list):
        raise _bad(where, "奖励要是一个列表")
    if not 1 <= len(raw) <= MAX_REWARDS_PER_CELL:
        raise _bad(where, "一格要有 1 到 %d 样奖励，现在是 %d 样" % (MAX_REWARDS_PER_CELL, len(raw)))
    out = tuple(_reward(r, where, allow_item=allow_item) for r in raw)
    items = [r.item_id for r in out if r.type == "item"]
    if len(items) != len(set(items)):
        raise _bad(where, "同一格里外观重复")
    return out


def parse(data: Any) -> dict[int, SeasonConfig]:
    """校验整份配置。任何一处不对整份拒绝（PassUnavailable）—— 不跳过坏格子：
    跳过的话玩家看到的奖励和实际发的不一样，而且没人发现。"""
    if not isinstance(data, dict):
        raise _bad("顶层", "要是一个对象")
    max_level = _int(data.get("max_level"), "顶层", "max_level", 2, 500)
    bonus = _int(data.get("deluxe_bonus_levels"), "顶层", "deluxe_bonus_levels", 0, max_level - 1)
    level_price = _int(data.get("level_price_diamond"), "顶层", "level_price_diamond", 1, 10_000)
    max_bought = _int(data.get("max_bought_levels"), "顶层", "max_bought_levels", 0, max_level - 1)
    sale_stop = _int(data.get("sale_stop_hours"), "顶层", "sale_stop_hours", 0, 24 * 30)
    seasons = data.get("seasons")
    if not isinstance(seasons, dict):
        raise _bad("顶层", "seasons 要是一个对象（键是赛季号）")
    out: dict[int, SeasonConfig] = {}
    for key, raw in seasons.items():
        where = "seasons.%s" % key
        if not str(key).isdigit() or int(key) < 1:
            raise _bad(where, "赛季号要是正整数")
        if not isinstance(raw, dict):
            raise _bad(where, "要是一个对象")
        xp_per_level = _int(raw.get("xp_per_level"), where, "xp_per_level", 1, 1_000_000)
        overflow = _rewards(raw.get("overflow_reward"), where + ".overflow_reward", allow_item=False)
        levels = raw.get("levels")
        if not isinstance(levels, list):
            raise _bad(where, "levels 要是一个列表")
        cells: dict[tuple[int, str], tuple[Reward, ...]] = {}
        seen: set[int] = set()
        for entry in levels:
            if not isinstance(entry, dict):
                raise _bad(where + ".levels", "每一级要是一个对象")
            level = _int(entry.get("level"), where + ".levels", "level", 1, max_level)
            if level in seen:
                raise _bad(where + ".levels", "第 %d 级写了两次" % level)
            seen.add(level)
            unknown = set(entry) - {"level", *TRACKS}
            if unknown:
                raise _bad("%s 第 %d 级" % (where, level), "多了不认识的键 %s" % ", ".join(sorted(unknown)))
            for track in TRACKS:
                if track in entry:
                    cells[(level, track)] = _rewards(entry[track], "%s 第 %d 级 %s" % (where, level, track))
        out[int(key)] = SeasonConfig(int(key), max_level, xp_per_level, bonus, overflow, cells,
                                     level_price, max_bought, sale_stop)
    return out


def _load() -> dict[int, SeasonConfig]:
    """读配置，按 mtime 缓存。读不到 / 不对就抛 PassUnavailable（不降级成「没有通行证」：
    那样运维那边什么错都看不到，玩家只是发现通行证没了）。"""
    global _cache
    try:
        mtime = _CONFIG_PATH.stat().st_mtime
    except OSError as exc:
        raise PassUnavailable(
            "读不到通行证配置 %s —— 检查 deploy/update.sh 的「复制后端要读的数据文件」那一段" % _CONFIG_PATH
        ) from exc
    if _cache is not None and _cache[0] == mtime:
        return _cache[1]
    try:
        data = json.loads(_CONFIG_PATH.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise PassUnavailable("通行证配置 %s 读不了：%s" % (_CONFIG_PATH, exc)) from exc
    parsed = parse(data)
    _cache = (mtime, parsed)
    return parsed


def season_config(season: int) -> SeasonConfig | None:
    return _load().get(int(season))


# --- 纯函数 -------------------------------------------------------------------


def level_for(xp: int, cfg: SeasonConfig) -> int:
    return min(cfg.max_level, 1 + max(0, int(xp)) // cfg.xp_per_level)


def overflow_earned(xp: int, cfg: SeasonConfig) -> int:
    """满级后一共挣了几个满级宝箱（含已领的）。"""
    extra = int(xp) - cfg.xp_to_max
    return extra // cfg.xp_per_level if extra > 0 else 0


def is_afk(rounds: int, ai_rounds: int) -> bool:
    """被 AI 代打超过一半回合 = 挂机，不给通行证经验。"""
    return int(ai_rounds) * 2 > int(rounds)


def claimable_cells(cfg: SeasonConfig, level: int, tier: int,
                    claimed: set[tuple[int, str]]) -> list[tuple[int, str]]:
    """现在能领的格子（等级从小到大，同一级先免费后 VIP）。"""
    out = []
    for lv in range(1, min(level, cfg.max_level) + 1):
        for track in TRACKS:
            if track == "vip" and tier < TIER_VIP:
                continue
            if (lv, track) in claimed or not cfg.rewards(lv, track):
                continue
            out.append((lv, track))
    return out


def merge(rewards: list[Reward]) -> list[Reward]:
    """把一次领到的东西并起来：金币、钻石各加成一样；外观、体验卡逐样保留。"""
    coin = sum(r.amount for r in rewards if r.type == "coin")
    diamond = sum(r.amount for r in rewards if r.type == "diamond")
    out: list[Reward] = []
    if coin:
        out.append(Reward("coin", amount=coin))
    if diamond:
        out.append(Reward("diamond", amount=diamond))
    out.extend(r for r in rewards if r.type in ("item", "trial"))
    return out


# --- 数据库 -------------------------------------------------------------------

# 拿出来做常量，是为了让启动自检（app/schema_check.py）原样 prepare 它们。
_CURRENT_SEASON = (
    "select season, started_at, ends_at, title_zh, title_en from ranked_seasons"
    " where started_at <= now() and ends_at > now() order by season desc limit 1")
_READ_PASS = ("select xp, tier, overflow_claimed, levels_bought from player_season_pass"
              " where player_id = $1 and season = $2")
_LOCK_PASS = _READ_PASS + " for update"
_ENSURE_PASS = ("insert into player_season_pass (player_id, season) values ($1, $2)"
                " on conflict (player_id, season) do nothing")
_CLAIMS = "select level, track from season_pass_claims where player_id = $1 and season = $2"
_ADD_XP = (
    "insert into player_season_pass (player_id, season, xp) values ($1, $2, $3)"
    " on conflict (player_id, season) do update"
    " set xp = player_season_pass.xp + excluded.xp, updated_at = now()")


async def current_season(conn: asyncpg.Connection) -> dict | None:
    row = await conn.fetchrow(_CURRENT_SEASON)
    return dict(row) if row else None


async def _active(conn: asyncpg.Connection) -> tuple[dict, SeasonConfig] | None:
    season = await current_season(conn)
    if season is None:
        return None
    cfg = season_config(int(season["season"]))
    if cfg is None:
        return None
    return season, cfg


async def award_match(conn: asyncpg.Connection, player_id: uuid.UUID, mode: str,
                      rounds: int, result: str, ai_rounds: int) -> int:
    """对局结算时加通行证经验。**自己不抛异常**：出错回滚自己那一段，战报照常入库。

    调用方（ranked.settle）已经挡掉了自定房间、跑路、作废局；这里再挡挂机。
    返回加了多少（测试和日志用）。
    """
    gained = progression.xp_for_match(mode, rounds, result)
    if gained <= 0 or is_afk(rounds, ai_rounds):
        return 0
    try:
        async with conn.transaction():
            active = await _active(conn)
            if active is None:
                return 0
            season, _cfg = active
            await conn.execute(_ADD_XP, player_id, int(season["season"]), gained)
            return gained
    except Exception:  # noqa: BLE001 - 见模块说明「通行证出错不能拖垮对局结算」
        log.exception("通行证经验没加上（已回滚这一笔，结算照常） player=%s", player_id)
        return 0


async def _grant(conn: asyncpg.Connection, player_id: uuid.UUID, rewards: list[Reward],
                 note: str) -> shop.Wallet:
    """发一组奖励。**必须在事务里、钱包已经锁着**（调用方先锁钱包再锁通行证行）。"""
    wallet = await shop._lock_wallet(conn, player_id)
    changes: dict[str, int] = {}
    for r in merge(rewards):
        if r.type == "coin":
            changes["coin"] = r.amount
        elif r.type == "diamond":
            # 进赠送列：不是玩家付的钱（同邮件、升级奖励）。
            changes["diamond_free"] = r.amount
        elif r.type == "item":
            # 已经拥有的不重发：重发会把原来那一行的来源 / 订单号改成通行证（同 progression._grant_level）。
            if not await shop._owns(conn, player_id, r.item_id):
                await shop.grant_content(conn, player_id, r.item_id, SOURCE, None)
        else:
            await trial.add_cards(conn, player_id, r.target, r.days, 1, TRIAL_KIND)
    if changes:
        wallet = await shop._apply(conn, player_id, wallet, changes, SOURCE, None, note=note)
    return wallet


async def _read(conn: asyncpg.Connection, player_id: uuid.UUID, season: int,
                lock: bool) -> tuple[int, int, int]:
    row = await _read_row(conn, player_id, season, lock)
    return row.xp, row.tier, row.overflow


@dataclasses.dataclass(frozen=True)
class PassRow:
    xp: int
    tier: int
    overflow: int
    bought: int
    exists: bool


async def _read_row(conn: asyncpg.Connection, player_id: uuid.UUID, season: int, lock: bool) -> PassRow:
    row = await conn.fetchrow(_LOCK_PASS if lock else _READ_PASS, player_id, season)
    if row is None:
        return PassRow(0, TIER_FREE, 0, 0, False)
    return PassRow(int(row["xp"]), int(row["tier"]), int(row["overflow_claimed"]),
                   int(row["levels_bought"]), True)


async def _claimed(conn: asyncpg.Connection, player_id: uuid.UUID, season: int) -> set[tuple[int, str]]:
    return {(int(r["level"]), str(r["track"])) for r in await conn.fetch(_CLAIMS, player_id, season)}


def _iso(value: dt.datetime | None) -> str | None:
    return value.astimezone(dt.UTC).isoformat() if value else None


async def _state_in(conn: asyncpg.Connection, player_id: uuid.UUID) -> dict:
    active = await _active(conn)
    if active is None:
        return {"active": False}
    season, cfg = active
    number = int(season["season"])
    row = await _read_row(conn, player_id, number, lock=False)
    xp, tier, overflow_claimed = row.xp, row.tier, row.overflow
    claimed = await _claimed(conn, player_id, number)
    level = level_for(xp, cfg)
    earned = overflow_earned(xp, cfg)
    if level < cfg.max_level:
        progress = xp - (level - 1) * cfg.xp_per_level
    else:
        progress = (xp - cfg.xp_to_max) % cfg.xp_per_level if xp > cfg.xp_to_max else 0
    levels = []
    for lv in range(1, cfg.max_level + 1):
        free, vip = cfg.rewards(lv, "free"), cfg.rewards(lv, "vip")
        if free or vip:
            levels.append({"level": lv, "free": [r.to_dict() for r in free],
                           "vip": [r.to_dict() for r in vip]})
    return {
        "active": True,
        "season": number,
        "title_zh": season.get("title_zh") or "",
        "title_en": season.get("title_en") or "",
        "started_at": _iso(season["started_at"]),
        "ends_at": _iso(season["ends_at"]),
        "server_now": _iso(dt.datetime.now(dt.UTC)),
        # 倒计时直接给秒数：客户端不用解析带时区的时间串，也不受手机时钟不准影响。
        "ends_in_sec": max(0, int((season["ends_at"] - dt.datetime.now(dt.UTC)).total_seconds())),
        "max_level": cfg.max_level,
        "xp_per_level": cfg.xp_per_level,
        "deluxe_bonus_levels": cfg.deluxe_bonus_levels,
        "xp": xp,
        "level": level,
        "level_progress": progress,
        "tier": tier,
        # 真钱买 VIP / 豪华 / 升级（第十一节）：有上架的通行证商品、而且没到赛季最后 sale_stop_hours 小时。
        # false 时客户端「开通 VIP」灰着、说「即将开放」。平台的充值开关由购买窗口自己问（各平台不一样）。
        "vip_for_sale": (listed := _pass_products_listed()) and on_sale(season, cfg),
        # 不卖的原因：soon = 商品还没上架（「即将开放」）；closed = 赛季最后 sale_stop_hours 小时停卖。
        "vip_sale": "open" if listed and on_sale(season, cfg) else ("soon" if not listed else "closed"),
        # 钻石买等级（第十二节）。left = 现在最多还能买几级（受每季上限和满级两头限制）。
        "levels_bought": row.bought,
        "level_buy": {"price": cfg.level_price, "cap": cfg.max_bought,
                      "left": buy_room(cfg, level, row.bought)},
        "levels": levels,
        "claimed": {t: sorted(lv for lv, tr in claimed if tr == t) for t in TRACKS},
        "claimable": len(claimable_cells(cfg, level, tier, claimed)),
        "overflow": {"rewards": [r.to_dict() for r in cfg.overflow],
                     "earned": earned, "claimed": overflow_claimed,
                     "available": max(0, earned - overflow_claimed)},
    }


async def state(player_id: uuid.UUID) -> dict:
    async with db.pool().acquire() as conn:
        return await _state_in(conn, player_id)


async def claim(player_id: uuid.UUID, level: int | None = None, track: str | None = None,
                overflow: bool = False) -> dict:
    """领奖。level 为空 = 一键领取（含满级宝箱）；overflow = 只领满级宝箱。"""
    if level is not None and track not in TRACKS:
        raise PassRejected("pass_bad_track", "奖励轨只能是 free 或 vip")
    async with db.pool().acquire() as conn, conn.transaction():
        active = await _active(conn)
        if active is None:
            raise PassRejected(*INACTIVE)
        season, cfg = active
        number = int(season["season"])
        # 加锁顺序：钱包 → 通行证行（模块说明「领取只算一次」）。
        await shop._lock_wallet(conn, player_id)
        await conn.execute(_ENSURE_PASS, player_id, number)
        xp, tier, overflow_claimed = await _read(conn, player_id, number, lock=True)
        claimed = await _claimed(conn, player_id, number)
        current = level_for(xp, cfg)

        cells: list[tuple[int, str]] = []
        boxes = 0
        if level is not None:
            if not cfg.rewards(level, track):
                raise PassRejected(*NOTHING)
            if (level, track) in claimed:
                raise PassRejected("pass_claimed", "这一格已经领过了")
            if level > current:
                raise PassRejected("pass_locked", "还没到第 %d 级" % level)
            if track == "vip" and tier < TIER_VIP:
                raise PassRejected("pass_locked", "VIP 奖励要先开通 VIP")
            cells = [(level, track)]
        else:
            boxes = max(0, overflow_earned(xp, cfg) - overflow_claimed)
            if not overflow:
                cells = claimable_cells(cfg, current, tier, claimed)
        if not cells and boxes <= 0:
            raise PassRejected(*NOTHING)

        rewards = [r for cell in cells for r in cfg.rewards(*cell)] + list(cfg.overflow) * boxes
        wallet = await _grant(conn, player_id, rewards, "season %d claim" % number)
        await _record(conn, player_id, number, cells, auto=False)
        if boxes:
            await conn.execute(
                "update player_season_pass set overflow_claimed = overflow_claimed + $3, updated_at = now()"
                " where player_id = $1 and season = $2", player_id, number, boxes)
        after = await _state_in(conn, player_id)
    return {
        "granted": [r.to_dict() for r in merge(rewards)],
        "cells":[{"level": lv, "track": tr} for lv, tr in cells],
        "overflow_boxes": boxes,
        "diamond": wallet.diamond,
        "coin": wallet.coin,
        "state": after,
    }


async def _record(conn: asyncpg.Connection, player_id: uuid.UUID, season: int,
                  cells: list[tuple[int, str]], auto: bool) -> None:
    for lv, tr in cells:
        await conn.execute(
            "insert into season_pass_claims (player_id, season, level, track, auto)"
            " values ($1, $2, $3, $4, $5)", player_id, season, lv, tr, auto)


# --- VIP / 豪华 ---------------------------------------------------------------


async def set_tier(conn: asyncpg.Connection, player_id: uuid.UUID, tier: int,
                   source: str, ref: str, season: int | None = None) -> dict:
    """把这个人当前赛季的通行证升到 tier。**必须在事务里。**

    只升不降。升到豪华时立即加 deluxe_bonus_levels 级的经验（从免费直接到豪华、
    从 VIP 升豪华都一样，只加一次）。返回 {season, tier, bonus_xp}。

    season = 下单 / 申请时的赛季号。和现在的赛季对不上（中间换季了）就拒，
    不把上一季的单发成这一季的 VIP。
    """
    if tier not in (TIER_VIP, TIER_DELUXE):
        raise PassRejected("pass_bad_tier", "只能开通 VIP（1）或豪华（2）")
    active = await _active(conn)
    if active is None:
        raise PassRejected(*INACTIVE)
    current, cfg = active
    number = int(current["season"])
    if season is not None and int(season) != number:
        raise PassRejected("pass_season_changed",
                           "申请时是第 %d 赛季，现在是第 %d 赛季，请重新申请" % (int(season), number))
    await shop._lock_wallet(conn, player_id)
    await conn.execute(_ENSURE_PASS, player_id, number)
    _xp, before, _boxes = await _read(conn, player_id, number, lock=True)
    if before >= tier:
        raise PassRejected("pass_tier_owned", "这个人本赛季已经是%s了" % ("豪华" if before == 2 else "VIP"))
    bonus = cfg.deluxe_bonus_xp if tier == TIER_DELUXE else 0
    await conn.execute(_SET_TIER, player_id, number, tier, source, ref[:64], bonus)
    return {"season": number, "tier": tier, "bonus_xp": bonus}


_SET_TIER = (
    "update player_season_pass set tier = $3, tier_source = $4, tier_ref = $5, tier_at = now(),"
    " xp = xp + $6, updated_at = now() where player_id = $1 and season = $2")


# --- 真钱买 VIP / 豪华 / 升级（第十一节，iap.py 调）----------------------------------
#
# 商品在 data/iap_products.json（pass = vip / deluxe / upgrade），下单、核实、入账、退款全走充值那一套
# （app/iap.py）；这里只管「这个人能不能买」「开通」「退款收回」三件事。
#
# 能不能买分两处判，故意不一样：
#   建单时（ORDER_FROM）严：已经是 VIP 的人不让买整份豪华（只让买「升级」，免得多花钱）。
#   入账时（CREDIT_FROM）宽：钱已经付了，豪华照开（两台设备一台买 VIP 一台买豪华的情况）。
#   入账时开不成（赛季已经换了、已经是这一档、升级时已经不是 VIP）→ 回 None，iap 改给等值钻石。

PASS_KINDS = ("vip", "deluxe", "upgrade")
PURCHASE_TIER = {"vip": TIER_VIP, "deluxe": TIER_DELUXE, "upgrade": TIER_DELUXE}
ORDER_FROM = {"vip": (TIER_FREE,), "deluxe": (TIER_FREE,), "upgrade": (TIER_VIP,)}
CREDIT_FROM = {"vip": (TIER_FREE,), "deluxe": (TIER_FREE, TIER_VIP), "upgrade": (TIER_VIP,)}


def _now() -> dt.datetime:
    return dt.datetime.now(dt.UTC)


def on_sale(season_row: dict, cfg: SeasonConfig, now: dt.datetime | None = None) -> bool:
    """离赛季结束还有 sale_stop_hours 小时以上才卖（最后两天买了没几天能用，退款纠纷多）。"""
    now = now or _now()
    return season_row["ends_at"] - now > dt.timedelta(hours=cfg.sale_stop_hours)


def _pass_products_listed() -> bool:
    # 迟导入：app.iap 也导入本模块（入账时要开通 VIP）。
    from app import iap
    try:
        return any(p.enabled and p.pass_kind for p in iap.catalog().values())
    except Exception:  # noqa: BLE001 - 充值目录读不到只影响「开通 VIP」按钮亮不亮，不能拖垮通行证页
        log.exception("读不到充值目录，「开通 VIP」先灰着")
        return False


def _cannot_buy(kind: str, tier: int) -> PassRejected:
    if kind == "upgrade":
        if tier >= TIER_DELUXE:
            return PassRejected("pass_tier_owned", "本赛季已经是豪华版了")
        return PassRejected("pass_need_vip", "要先开通 VIP 才能升级豪华")
    if tier >= TIER_DELUXE:
        return PassRejected("pass_tier_owned", "本赛季已经是豪华版了")
    if kind == "deluxe":
        return PassRejected("pass_use_upgrade", "你已经是 VIP 了，请选「升级豪华」")
    return PassRejected("pass_tier_owned", "本赛季已经是 VIP 了")


async def offers(conn: asyncpg.Connection, player_id: uuid.UUID) -> dict:
    """购买窗口要的：这季能不能买、为什么不能、这个人现在能买哪几种。"""
    active = await _active(conn)
    if active is None:
        return {"active": False, "season": 0, "tier": TIER_FREE, "on_sale": False,
                "reason": INACTIVE[1], "kinds": []}
    season, cfg = active
    number = int(season["season"])
    tier = (await _read_row(conn, player_id, number, lock=False)).tier
    selling = on_sale(season, cfg)
    kinds = [k for k in PASS_KINDS if tier in ORDER_FROM[k]] if selling else []
    reason = "" if selling else "赛季最后 %d 小时停止购买" % cfg.sale_stop_hours
    if selling and not kinds:
        reason = "本赛季已经是豪华版了"
    return {"active": True, "season": number, "tier": tier, "on_sale": selling, "reason": reason,
            "kinds": kinds, "bonus_levels": cfg.deluxe_bonus_levels}


async def check_purchase(conn: asyncpg.Connection, player_id: uuid.UUID, kind: str) -> int:
    """建单前：这个人现在能不能买这个通行证商品。能 → 返回赛季号（记在订单上）；不能 → PassRejected。"""
    if kind not in PASS_KINDS:
        raise PassRejected("pass_bad_kind", "不认识这个通行证商品")
    active = await _active(conn)
    if active is None:
        raise PassRejected(*INACTIVE)
    season, cfg = active
    if not on_sale(season, cfg):
        raise PassRejected("pass_sale_closed", "赛季最后 %d 小时停止购买" % cfg.sale_stop_hours)
    number = int(season["season"])
    tier = (await _read_row(conn, player_id, number, lock=False)).tier
    if tier not in ORDER_FROM[kind]:
        raise _cannot_buy(kind, tier)
    return number


@dataclasses.dataclass(frozen=True)
class Granted:
    before: int
    after: int
    bonus_xp: int


class _NoGrant(Exception):
    """开不成：回滚保存点用。"""


async def apply_purchase(conn: asyncpg.Connection, player_id: uuid.UUID, kind: str, season: int,
                         ref: str) -> Granted | None:
    """真钱入账时开通。**在 iap.credit 的事务里调**（订单、钱包已经锁着）。

    开不成（赛季换了 / 已经是这一档 / 升级时不是 VIP）回 None，调用方改给等值钻石。
    自己开一个保存点：开不成时连补建的那一行也回滚，不留痕迹。
    """
    if kind not in PASS_KINDS:
        return None
    active = await _active(conn)
    if active is None or int(active[0]["season"]) != int(season):
        return None
    _season, cfg = active
    target = PURCHASE_TIER[kind]
    try:
        async with conn.transaction():
            await conn.execute(_ENSURE_PASS, player_id, int(season))
            row = await _read_row(conn, player_id, int(season), lock=True)
            if row.tier not in CREDIT_FROM[kind]:
                raise _NoGrant
            bonus = cfg.deluxe_bonus_xp if target == TIER_DELUXE else 0
            await conn.execute(_SET_TIER, player_id, int(season), target, "iap", ref[:64], bonus)
    except _NoGrant:
        return None
    return Granted(row.tier, target, bonus)


async def revoke_purchase(conn: asyncpg.Connection, player_id: uuid.UUID, season: int, tier_before: int,
                          bonus_xp: int, note: str) -> dict:
    """退款收回（第十一节）。**在 iap.refund 的事务里调**（订单已经锁着）。

    1. 档位退回买之前（已经更低就不动）；豪华 / 升级送的经验减回去。
    2. 按退回后的等级、档位重新算：已经领了、但现在不该有的格子（VIP 轨、等级不够的格子）和多领的满级宝箱
       **全部收回**，领取记录删掉（以后重新买了还能再领）：
         金币扣到 0 为止；钻石先扣赠送、再扣付费，不够的记欠账；外观收回（只收通行证发的那份）；
         体验卡还在背包里的收回，已经用掉的不追（限时的，最多 7 天）。
    返回收回了什么（日志、邮件用）。
    """
    out = {"tier": tier_before, "xp": 0, "cells": 0, "boxes": 0,
           "coin": 0, "diamond": 0, "debt": 0, "items": 0, "trials": 0}
    wallet = await shop._lock_wallet(conn, player_id)
    row = await _read_row(conn, player_id, int(season), lock=True)
    if not row.exists:
        return out
    new_tier = min(row.tier, int(tier_before))
    new_xp = max(0, row.xp - int(bonus_xp))
    if new_tier == TIER_FREE:
        await conn.execute(
            "update player_season_pass set tier = 0, tier_source = null, tier_ref = null, tier_at = null,"
            " xp = $3, updated_at = now() where player_id = $1 and season = $2", player_id, int(season), new_xp)
    else:
        await conn.execute(
            "update player_season_pass set tier = $3, xp = $4, updated_at = now()"
            " where player_id = $1 and season = $2", player_id, int(season), new_tier, new_xp)
    out.update(tier=new_tier, xp=row.xp - new_xp)
    cfg = season_config(int(season))
    if cfg is None:
        return out  # 那一季的配置删了：只退档位，没法知道当初发了什么
    level = level_for(new_xp, cfg)
    lost = [(lv, tr) for lv, tr in sorted(await _claimed(conn, player_id, int(season)))
            if lv > level or (tr == "vip" and new_tier < TIER_VIP)]
    boxes = max(0, row.overflow - overflow_earned(new_xp, cfg))
    rewards = [r for cell in lost for r in cfg.rewards(*cell)] + list(cfg.overflow) * boxes
    out.update(await _take_back(conn, player_id, wallet, rewards, note))
    for lv, tr in lost:
        await conn.execute(
            "delete from season_pass_claims where player_id = $1 and season = $2 and level = $3 and track = $4",
            player_id, int(season), lv, tr)
    if boxes:
        await conn.execute(
            "update player_season_pass set overflow_claimed = overflow_claimed - $3, updated_at = now()"
            " where player_id = $1 and season = $2", player_id, int(season), boxes)
    out.update(cells=len(lost), boxes=boxes)
    return out


async def _take_back(conn: asyncpg.Connection, player_id: uuid.UUID, wallet: shop.Wallet,
                     rewards: list[Reward], note: str) -> dict:
    coin = sum(r.amount for r in rewards if r.type == "coin")
    diamond = sum(r.amount for r in rewards if r.type == "diamond")
    coin_taken = min(max(0, wallet.coin), coin)
    from_free = min(max(0, wallet.diamond_free), diamond)
    from_paid = min(max(0, wallet.diamond_paid), diamond - from_free)
    debt = diamond - from_free - from_paid
    changes = {"coin": -coin_taken, "diamond_free": -from_free, "diamond_paid": -from_paid, "diamond_debt": debt}
    changes = {col: n for col, n in changes.items() if n}
    if changes:
        await shop._apply(conn, player_id, wallet, changes, "refund", None, note=note[:200])
    items = 0
    for r in rewards:
        if r.type == "item":
            # 只收通行证发的那份：玩家要是本来就有（别处买的），当初没重发，现在也不能收。
            revoked = await conn.fetchval(
                "update player_entitlements set revoked_at = now() where player_id = $1 and item_id = $2"
                " and source = $3 and revoked_at is null returning 1", player_id, r.item_id, SOURCE)
            items += 1 if revoked else 0
    trials = 0
    for r in rewards:
        if r.type == "trial":
            trials += await trial.take_back(conn, player_id, r.target, r.days, 1, TRIAL_KIND)
    return {"coin": coin_taken, "diamond": from_free + from_paid, "debt": debt, "items": items, "trials": trials}


# --- 钻石买等级（第十二节）--------------------------------------------------------

LEVEL_SOURCE = "season_pass_level"
_BUY_LEVELS = (
    "update player_season_pass set xp = xp + $3, levels_bought = levels_bought + $4, updated_at = now()"
    " where player_id = $1 and season = $2")


def buy_room(cfg: SeasonConfig, level: int, bought: int) -> int:
    """现在最多还能买几级：每季上限剩下的，和离满级还差的，取小的。"""
    return max(0, min(cfg.max_bought - bought, cfg.max_level - level))


async def buy_levels(player_id: uuid.UUID, levels: int, expect_level: int) -> dict:
    """用钻石买 levels 级。expect_level = 客户端看到的当前等级：对不上就拒（防弱网重试买两次）。

    买到的 = 加 levels × xp_per_level 经验（这一级里已经攒的进度保留）。奖励照常手动领。
    """
    async with db.pool().acquire() as conn, conn.transaction():
        active = await _active(conn)
        if active is None:
            raise PassRejected(*INACTIVE)
        season, cfg = active
        number = int(season["season"])
        # 加锁顺序：钱包 → 通行证行（同领取）。
        wallet = await shop._lock_wallet(conn, player_id)
        await conn.execute(_ENSURE_PASS, player_id, number)
        row = await _read_row(conn, player_id, number, lock=True)
        level = level_for(row.xp, cfg)
        if level != int(expect_level):
            raise PassRejected("pass_level_changed", "等级已经变了（现在是 %d 级），请看一下再买" % level)
        room = buy_room(cfg, level, row.bought)
        if room <= 0:
            if level >= cfg.max_level:
                raise PassRejected("pass_buy_limit", "已经满级了")
            raise PassRejected("pass_buy_limit", "本赛季最多买 %d 级，已经买满了" % cfg.max_bought)
        if not 1 <= int(levels) <= room:
            raise PassRejected("pass_buy_limit", "现在最多还能买 %d 级" % room)
        cost = int(levels) * cfg.level_price
        if wallet.diamond < cost:
            raise PassRejected("pass_no_diamond", "钻石不够：要 %d，现在有 %d" % (cost, max(0, wallet.diamond)))
        charge = shop.split_charge(wallet, "diamond", cost)
        after = await shop._apply(conn, player_id, wallet, {col: -n for col, n in charge.items()},
                                  LEVEL_SOURCE, None, note="season %d buy %d levels" % (number, int(levels)))
        await conn.execute(_BUY_LEVELS, player_id, number, int(levels) * cfg.xp_per_level, int(levels))
        state_after = await _state_in(conn, player_id)
    log.info("通行证买等级 player=%s season=%d levels=%d cost=%d", player_id, number, int(levels), cost)
    return {"levels": int(levels), "cost": cost, "diamond": after.diamond, "coin": after.coin,
            "state": state_after}


# --- 赛季结束补发 ---------------------------------------------------------------

_ENDED = (
    "select r.season, coalesce(r.title_zh, '') as title_zh, coalesce(r.title_en, '') as title_en"
    " from ranked_seasons r left join season_pass_settlements s on s.season = r.season"
    " where r.ends_at <= now() and s.finished_at is null order by r.season")


async def settle_ended() -> int:
    """把已结束赛季里没领的东西发掉。返回这一轮补发了几个人。重复跑是安全的。"""
    if not db.is_connected():
        return 0
    total = 0
    async with db.pool().acquire() as conn:
        seasons = await conn.fetch(_ENDED)
    for row in seasons:
        number = int(row["season"])
        cfg = season_config(number)
        if cfg is None:
            continue  # 那一季没有通行证
        async with db.pool().acquire() as conn:
            await conn.execute(
                "insert into season_pass_settlements (season) values ($1) on conflict do nothing", number)
            players = [r["player_id"] for r in await conn.fetch(
                "select player_id from player_season_pass where season = $1 order by player_id", number)]
        count = 0
        failed = False
        for player_id in players:
            try:
                count += await _sweep_player(player_id, number, cfg, row["title_zh"], row["title_en"])
            except Exception:  # noqa: BLE001 - 一个人出错不该挡住其他人
                failed = True
                log.exception("通行证赛季 %d 补发失败 player=%s，下一轮再试", number, player_id)
        async with db.pool().acquire() as conn:
            # 有人失败就不标完成：下一轮整季再扫一遍（已发的有领取记录，不会重发）。
            await conn.execute(
                "update season_pass_settlements set players = players + $2,"
                " finished_at = case when $3 then null else now() end"
                " where season = $1 and finished_at is null", number, count, failed)
        log.info("通行证赛季 %d 补发%s：这一轮 %d 个人", number, "未完（有失败）" if failed else "完成", count)
        total += count
    return total


async def _sweep_player(player_id: uuid.UUID, season: int, cfg: SeasonConfig,
                        title_zh: str, title_en: str) -> int:
    async with db.pool().acquire() as conn, conn.transaction():
        await shop._lock_wallet(conn, player_id)
        xp, tier, overflow_claimed = await _read(conn, player_id, season, lock=True)
        claimed = await _claimed(conn, player_id, season)
        cells = claimable_cells(cfg, level_for(xp, cfg), tier, claimed)
        boxes = max(0, overflow_earned(xp, cfg) - overflow_claimed)
        if not cells and boxes <= 0:
            return 0
        rewards = [r for cell in cells for r in cfg.rewards(*cell)] + list(cfg.overflow) * boxes
        await _grant(conn, player_id, rewards, "season %d auto" % season)
        await _record(conn, player_id, season, cells, auto=True)
        if boxes:
            await conn.execute(
                "update player_season_pass set overflow_claimed = overflow_claimed + $3, updated_at = now()"
                " where player_id = $1 and season = $2", player_id, season, boxes)
        name_zh = title_zh or "第 %d 赛季" % season
        name_en = title_en or "Season %d" % season
        await conn.execute(
            "insert into mails (player_id, title_zh, body_zh, title_en, body_en, actor, note)"
            " values ($1, $2, $3, $4, $5, $6, $7)",
            player_id, "%s 通行证奖励已发放" % name_zh,
            "%s已结束。你还没领取的通行证奖励（%d 格%s）已经自动发到你的账号里。"
            % (name_zh, len(cells), "，另有 %d 个满级宝箱" % boxes if boxes else ""),
            "%s Pass rewards delivered" % name_en,
            "%s has ended. The pass rewards you had not claimed (%d%s) were added to your account."
            % (name_en, len(cells), ", plus %d max-level chests" % boxes if boxes else ""),
            AUTO_ACTOR, "season_pass=%d" % season)
        return 1
