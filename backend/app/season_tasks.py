"""通行证任务（docs/赛季通行证设计.md 第十节，database/050_season_tasks.sql）。

## 三种任务

- 每日：每人 daily_count 个，从任务池按权重随机抽；游戏时区零点刷新（同七日签到）。
  每天能免费换 daily_rerolls 次，只能换还没开始做的。
- 每周：每人 weekly_count 个，同样随机抽；星期一零点刷新。
- 赛季：配置里写死的一组，整季一份，人人一样。

每日、每周没做完就作废（2026-12-01 用户定：周任务也不保留）。
任务只在有通行证的赛季里有（同 season_pass._active）。

## 做完自动加经验

进度只在对局结算里涨（`ranked.settle` 调 `record_match`），做完当场把经验加到通行证上，
不用点领取 —— 每日任务零点就作废，要手动领的话没领就过零点的人会丢经验。
战报按 match_uid 只结算一次，所以进度不会重复涨。挂机、跑路、作废局、自定房间都不算（同通行证经验）。

🔴 **任务出错不能拖垮对局结算。** `record_match` 整段在保存点里，出错只回滚自己、记日志。

## 懒发 + 快照

任务不是零点统一发，而是这个人那天第一次打开任务页、或者第一局结算时才发。
抽签用「玩家 + 赛季 + 哪一天」做种子，两个请求同时来抽到的一样，主键 + on conflict 挡重复。
发的时候把条件、目标、经验、文字整份存进 spec：之后改配置，已经发出去的任务不变。

## 加锁顺序

对局结算：钱包 → 通行证行（对局经验）→ 任务行 → 通行证行（任务经验，已经锁着）。
换任务：只锁任务行。查看：不锁。三者不会互相死锁。
"""

from __future__ import annotations

import dataclasses
import datetime as dt
import json
import logging
import os
import pathlib
import random
import re
import uuid
from typing import Any
from zoneinfo import ZoneInfo

import asyncpg

from app import db, season_pass, seven_day_login, shop

log = logging.getLogger("glory.season_tasks")

_REPO_ROOT = pathlib.Path(__file__).resolve().parents[2]
_CONFIG_PATH = pathlib.Path(
    os.environ.get("GLORY_SEASON_TASKS_CONFIG", _REPO_ROOT / "data" / "season_tasks.json"))

PERIODS = ("daily", "weekly", "season")
METRICS = ("matches", "wins", "race_units", "three_star", "treasures", "friend_team")
# 「一局里有几个」的条件，可以写 per_match_min（一局达到这个数算 1）。
COUNT_METRICS = ("race_units", "three_star", "treasures")
MODES = ("ranked", "casual")
ANY_RACE = "*"
THREE_STAR = 3
SEASON_KEY = "season"
MAX_TARGET = 1_000_000
MAX_XP = 10_000
MAX_WEIGHT = 100
# 050 的 slot 是 0-49。
MAX_TASKS_PER_LIST = 50
MAX_TEXT = 80
# 过期的每日 / 每周任务留多少天给客服查。
KEEP_DAYS = 35
_ID_RE = re.compile(r"^[a-z0-9_]{1,40}$")


class TasksUnavailable(RuntimeError):
    """任务配置读不到 / 坏了。路由层转 503。"""


class TaskRejected(RuntimeError):
    """业务拒绝。code 进 X-Glory-Reason，message 可以直接给玩家看。"""

    def __init__(self, code: str, message: str) -> None:
        super().__init__(message)
        self.code = code
        self.message = message


INACTIVE = ("task_inactive", "本赛季没有通行证任务")


# --- 配置 ---------------------------------------------------------------------


@dataclasses.dataclass(frozen=True)
class Template:
    id: str
    metric: str
    target: int
    xp: int
    zh: str
    en: str
    weight: int = 1
    mode: str | None = None
    race: str | None = None
    per_match_min: int | None = None


@dataclasses.dataclass(frozen=True)
class TaskConfig:
    daily_count: int
    daily_rerolls: int
    weekly_count: int
    daily: tuple[Template, ...]
    weekly: tuple[Template, ...]
    seasons: dict[int, tuple[Template, ...]]

    def pool(self, period: str) -> tuple[Template, ...]:
        return self.daily if period == "daily" else self.weekly


_cache: tuple[float, TaskConfig] | None = None


def _bad(where: str, why: str) -> TasksUnavailable:
    return TasksUnavailable("任务配置 %s 不对：%s：%s" % (_CONFIG_PATH.name, where, why))


def _int(value: Any, where: str, what: str, low: int, high: int) -> int:
    if isinstance(value, bool) or not isinstance(value, int) or not low <= value <= high:
        raise _bad(where, "%s 要是 %d 到 %d 的整数，现在是 %r" % (what, low, high, value))
    return value


def race_names() -> dict[str, tuple[str, str]]:
    """种族内容 id → (中文名, 英文名)。来自商品目录（data/shop.json，服务器上本来就有）。"""
    out = {}
    for item in shop._catalog()["by_item"].values():
        if item.kind == "race":
            out.setdefault(item.grants, (item.name, item.name_en))
    return out


def race_of(unit_id: str) -> str | None:
    """棋子 → 种族。商品目录里每个种族那一行的 requires 列着它的 8 个棋子，和
    data/units/race_units.json 一一对应（2026-12-01 核过）—— 所以不用多部署一份棋子表。"""
    for item in shop._catalog()["sets_by_part"].get(shop.UNIT_PREFIX + unit_id, ()):
        if item.kind == "race":
            return item.grants
    return None


def render(t: Template, race: str | None) -> tuple[str, str]:
    """把 {n} {k} {race} 换掉，返回 (中文, 英文)。"""
    names = race_names().get(race or "", ("", ""))
    out = []
    for text, name in ((t.zh, names[0]), (t.en, names[1])):
        text = text.replace("{n}", str(t.target))
        if t.per_match_min is not None:
            text = text.replace("{k}", str(t.per_match_min))
        if race:
            text = text.replace("{race}", name)
        out.append(text)
    return out[0], out[1]


def _template(raw: Any, where: str, period: str) -> Template:
    if not isinstance(raw, dict):
        raise _bad(where, "每个任务要是一个对象")
    known = {"id", "metric", "target", "xp", "weight", "mode", "race", "per_match_min", "zh", "en"}
    unknown = set(raw) - known
    if unknown:
        raise _bad(where, "多了不认识的键 %s" % ", ".join(sorted(unknown)))
    tid = raw.get("id")
    if not isinstance(tid, str) or not _ID_RE.match(tid):
        raise _bad(where, "id 要是 1-40 个小写字母 / 数字 / 下划线，现在是 %r" % (tid,))
    where = "%s %s" % (where, tid)
    metric = raw.get("metric")
    if metric not in METRICS:
        raise _bad(where, "不认识的条件 %r（只能是 %s）" % (metric, " / ".join(METRICS)))
    target = _int(raw.get("target"), where, "target", 1, MAX_TARGET)
    xp = _int(raw.get("xp"), where, "xp", 1, MAX_XP)
    weight = _int(raw.get("weight", 1), where, "weight", 1, MAX_WEIGHT)
    mode = raw.get("mode")
    if mode is not None and mode not in MODES:
        raise _bad(where, "mode 只能是 %s 或不写，现在是 %r" % (" / ".join(MODES), mode))
    if period == "daily" and mode == "ranked":
        raise _bad(where, "每日任务不能只算排位：排位只在 19:00–23:00 开，白天玩的人做不了")
    race = raw.get("race")
    if metric == "race_units":
        if race != ANY_RACE and race not in race_names():
            raise _bad(where, "race 要是 * 或者 data/shop.json 里的种族，现在是 %r" % (race,))
    elif race is not None:
        raise _bad(where, "只有 race_units 能写 race")
    per_match_min = raw.get("per_match_min")
    if metric in COUNT_METRICS:
        if per_match_min is not None:
            per_match_min = _int(per_match_min, where, "per_match_min", 1, 99)
        elif metric == "race_units":
            raise _bad(where, "race_units 要写 per_match_min（一局结束时场上至少几个这个种族的棋子）")
    elif per_match_min is not None:
        raise _bad(where, "%s 不能写 per_match_min" % metric)
    texts = []
    for lang in ("zh", "en"):
        text = raw.get(lang)
        if not isinstance(text, str) or not text.strip():
            raise _bad(where, "%s 文字不能空" % lang)
        texts.append(text.strip())
    if metric == "race_units" and not all("{race}" in text for text in texts):
        raise _bad(where, "race_units 的文字里要有 {race}，不然玩家不知道是哪个种族")
    t = Template(tid, metric, target, xp, texts[0], texts[1], weight, mode, race, per_match_min)
    # 拿最长的种族名试着渲染一遍：剩下没换掉的 {…}、太长放不下的，现在就拒，不等玩家看到。
    names = race_names()
    longest = max(names, key=lambda r: len(names[r][1]), default=None)
    sample = (longest if race == ANY_RACE else race) if race else None
    for text in render(t, sample):
        if "{" in text or "}" in text:
            raise _bad(where, "文字里有换不掉的占位符：%s（只能用 {n}、{k}、{race}）" % text)
        if len(text) > MAX_TEXT:
            raise _bad(where, "文字太长（%d 字，最多 %d）：%s" % (len(text), MAX_TEXT, text))
    return t


def _list(raw: Any, where: str, period: str) -> tuple[Template, ...]:
    if not isinstance(raw, list):
        raise _bad(where, "要是一个列表")
    if len(raw) > MAX_TASKS_PER_LIST:
        raise _bad(where, "最多 %d 个任务" % MAX_TASKS_PER_LIST)
    out = tuple(_template(item, where, period) for item in raw)
    ids = [t.id for t in out]
    if len(ids) != len(set(ids)):
        raise _bad(where, "任务 id 重复")
    return out


def parse(data: Any) -> TaskConfig:
    """校验整份配置。任何一处不对整份拒绝（同 season_pass.parse 的理由）。"""
    if not isinstance(data, dict):
        raise _bad("顶层", "要是一个对象")
    daily_count = _int(data.get("daily_count"), "顶层", "daily_count", 1, 10)
    daily_rerolls = _int(data.get("daily_rerolls"), "顶层", "daily_rerolls", 0, 5)
    weekly_count = _int(data.get("weekly_count"), "顶层", "weekly_count", 0, 20)
    daily = _list(data.get("daily"), "daily", "daily")
    weekly = _list(data.get("weekly"), "weekly", "weekly")
    # 能换就得有别的可换：池子至少比每天发的多一个。
    need = daily_count + (1 if daily_rerolls else 0)
    if len(daily) < need:
        raise _bad("daily", "每天发 %d 个%s，任务池至少要 %d 个，现在 %d 个"
                   % (daily_count, "、还能换" if daily_rerolls else "", need, len(daily)))
    if len(weekly) < weekly_count:
        raise _bad("weekly", "每周发 %d 个，任务池只有 %d 个" % (weekly_count, len(weekly)))
    seasons_raw = data.get("seasons", {})
    if not isinstance(seasons_raw, dict):
        raise _bad("seasons", "要是一个对象（键是赛季号）")
    seasons: dict[int, tuple[Template, ...]] = {}
    for key, raw in seasons_raw.items():
        if not str(key).isdigit() or int(key) < 1:
            raise _bad("seasons.%s" % key, "赛季号要是正整数")
        seasons[int(key)] = _list(raw, "seasons.%s" % key, "season")
    return TaskConfig(daily_count, daily_rerolls, weekly_count, daily, weekly, seasons)


def _load() -> TaskConfig:
    """读配置，按 mtime 缓存。读不到 / 不对就抛 TasksUnavailable。"""
    global _cache
    try:
        mtime = _CONFIG_PATH.stat().st_mtime
    except OSError as exc:
        raise TasksUnavailable(
            "读不到任务配置 %s —— 检查 deploy/update.sh 的「复制后端要读的数据文件」那一段" % _CONFIG_PATH
        ) from exc
    if _cache is not None and _cache[0] == mtime:
        return _cache[1]
    try:
        data = json.loads(_CONFIG_PATH.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise TasksUnavailable("任务配置 %s 读不了：%s" % (_CONFIG_PATH, exc)) from exc
    parsed = parse(data)
    _cache = (mtime, parsed)
    return parsed


# --- 时间 ---------------------------------------------------------------------


def _now() -> dt.datetime:
    return dt.datetime.now(dt.UTC)


def _tz() -> ZoneInfo:
    # 和七日签到同一个时区（data/seven_day_login.json 的 game_timezone，现在是 UTC+8）。
    try:
        return ZoneInfo(seven_day_login.config()["game_timezone"])
    except Exception as exc:  # noqa: BLE001 - 读不到 / 写错都是部署问题，转 503 不转 500
        raise TasksUnavailable("读不到游戏时区（data/seven_day_login.json 的 game_timezone）：%s" % exc) from exc


def period_keys(now: dt.datetime, tz: ZoneInfo) -> dict[str, str]:
    day = now.astimezone(tz).date()
    monday = day - dt.timedelta(days=day.weekday())
    return {"daily": day.isoformat(), "weekly": monday.isoformat(), "season": SEASON_KEY}


def resets_in(now: dt.datetime, tz: ZoneInfo) -> tuple[int, int]:
    """(到每日刷新的秒数, 到每周刷新的秒数)。"""
    day = now.astimezone(tz).date()
    next_day = dt.datetime.combine(day + dt.timedelta(days=1), dt.time(0), tzinfo=tz)
    next_week = dt.datetime.combine(day + dt.timedelta(days=7 - day.weekday()), dt.time(0), tzinfo=tz)
    return (max(0, int((next_day - now).total_seconds())),
            max(0, int((next_week - now).total_seconds())))


# --- 抽签 ---------------------------------------------------------------------


def _rng(player_id: uuid.UUID, season: int, period: str, key: str, salt: str = "") -> random.Random:
    # 字符串种子在 CPython 里按 sha512 算，不受 PYTHONHASHSEED 影响 —— 两台服务器抽到的一样。
    return random.Random("%s|%d|%s|%s|%s" % (player_id, season, period, key, salt))


def pick(pool: tuple[Template, ...], count: int, rng: random.Random, *,
         exclude: set[str] | frozenset[str] = frozenset(),
         owned_races: list[str] | tuple[str, ...] = ()) -> list[tuple[Template, str | None]]:
    """按权重不放回地抽 count 个。race = * 的抽中时从 owned_races 里挑一个；
    一个种族都没有（不该发生：新号送人族）的人不抽这种。"""
    races = sorted(owned_races)
    candidates = [t for t in pool if t.id not in exclude and (t.race != ANY_RACE or races)]
    out: list[tuple[Template, str | None]] = []
    while candidates and len(out) < count:
        roll = rng.random() * sum(t.weight for t in candidates)
        index = len(candidates) - 1
        acc = 0
        for i, t in enumerate(candidates):
            acc += t.weight
            if roll < acc:
                index = i
                break
        t = candidates.pop(index)
        out.append((t, rng.choice(races) if t.race == ANY_RACE else t.race))
    return out


def spec_of(t: Template, race: str | None) -> dict:
    zh, en = render(t, race)
    out: dict[str, Any] = {"id": t.id, "metric": t.metric, "zh": zh, "en": en}
    if t.mode:
        out["mode"] = t.mode
    if race:
        out["race"] = race
    if t.per_match_min is not None:
        out["per_match_min"] = t.per_match_min
    return out


# --- 一局算多少 ---------------------------------------------------------------


@dataclasses.dataclass(frozen=True)
class MatchFacts:
    mode: str
    won: bool
    race_units: dict[str, int]
    three_star: int
    treasures: int
    friend_team: bool


def _json_list(value: Any) -> list:
    # 战报的 board / treasures 进结算时还是 JSON 字符串（battle_report._json_list）。
    if isinstance(value, str):
        try:
            value = json.loads(value)
        except ValueError:
            return []
    return value if isinstance(value, list) else []


def board_facts(board: list) -> tuple[dict[str, int], int]:
    """结束时的棋盘 → ({种族: 棋子数}, 3 星及以上的棋子数)。佣兵不算。"""
    races: dict[str, int] = {}
    three = 0
    for unit in board:
        if not isinstance(unit, dict) or unit.get("merc"):
            continue
        race = race_of(str(unit.get("id", "")))
        if race:
            races[race] = races.get(race, 0) + 1
        try:
            star = int(unit.get("star", 1))
        except (TypeError, ValueError):
            star = 1
        if star >= THREE_STAR:
            three += 1
    return races, three


def amount(spec: dict, facts: MatchFacts) -> int:
    """这一局给这个任务涨多少。"""
    mode = spec.get("mode")
    if mode and mode != facts.mode:
        return 0
    metric = spec.get("metric")
    if metric == "matches":
        n = 1
    elif metric == "wins":
        n = 1 if facts.won else 0
    elif metric == "race_units":
        n = facts.race_units.get(str(spec.get("race", "")), 0)
    elif metric == "three_star":
        n = facts.three_star
    elif metric == "treasures":
        n = facts.treasures
    elif metric == "friend_team":
        n = 1 if facts.friend_team else 0
    else:
        return 0  # 以后加的条件、旧服务器不认识：不涨，不报错
    k = spec.get("per_match_min")
    if k:
        return 1 if n >= int(k) else 0
    return n


# --- 数据库 -------------------------------------------------------------------

# 拿出来做常量，是为了让启动自检（app/schema_check.py）原样 prepare 它们。
_READ_TASKS = (
    "select period, period_key, slot, spec, target, progress, xp, completed_at, rerolls"
    " from player_season_tasks where player_id = $1 and season = $2"
    " and ((period = 'daily' and period_key = $3) or (period = 'weekly' and period_key = $4)"
    " or period = 'season') order by period, slot")
_LOCK_TASKS = _READ_TASKS + " for update"
_INSERT_TASK = (
    "insert into player_season_tasks (player_id, season, period, period_key, slot, spec, target, xp)"
    " values ($1, $2, $3, $4, $5, $6::jsonb, $7, $8) on conflict do nothing")
_PROGRESS = (
    "update player_season_tasks set progress = $6,"
    " completed_at = case when $7 then now() else null end, updated_at = now()"
    " where player_id = $1 and season = $2 and period = $3 and period_key = $4 and slot = $5"
    " and completed_at is null")
_REROLL = (
    "update player_season_tasks set spec = $5::jsonb, target = $6, xp = $7, progress = 0,"
    " completed_at = null, rerolls = rerolls + 1, updated_at = now()"
    " where player_id = $1 and season = $2 and period = 'daily' and period_key = $3 and slot = $4")
_NEWS = (
    "update player_season_tasks set seen_at = now()"
    " where player_id = $1 and season = $2 and completed_at is not null and seen_at is null"
    " returning spec, xp, completed_at")
_OWNED_RACES = (
    "select item_id from player_entitlements"
    " where player_id = $1 and revoked_at is null and item_id = any($2::text[])")
_FRIENDS = (
    "select count(*) from player_friendships where status = 'accepted'"
    " and ((low_id = $1 and high_id = any($2::uuid[])) or (high_id = $1 and low_id = any($2::uuid[])))")
_PRUNE = "delete from player_season_tasks where period <> 'season' and period_key < $1"


def _spec(row: Any) -> dict:
    # 项目没给 asyncpg 设 json 编解码器：jsonb 读出来是字符串。
    value = row["spec"]
    if isinstance(value, str):
        value = json.loads(value)
    return value if isinstance(value, dict) else {}


async def _owned_races(conn: asyncpg.Connection, player_id: uuid.UUID) -> list[str]:
    rows = await conn.fetch(_OWNED_RACES, player_id, sorted(race_names()))
    return sorted(str(r["item_id"]) for r in rows)


async def _ensure(conn: asyncpg.Connection, player_id: uuid.UUID, season: int, cfg: TaskConfig,
                  keys: dict[str, str], lock: bool) -> list:
    """把今天 / 这周 / 这季该有的任务补齐，返回这三组的行。**要在事务里。**"""
    rows = list(await conn.fetch(_READ_TASKS, player_id, season, keys["daily"], keys["weekly"]))
    periods = {r["period"] for r in rows}
    season_slots = {int(r["slot"]) for r in rows if r["period"] == "season"}
    plan: list[tuple[str, int, Template, str | None]] = []
    owned: list[str] | None = None

    async def races() -> list[str]:
        nonlocal owned
        if owned is None:
            owned = await _owned_races(conn, player_id)
        return owned

    for period, count in (("daily", cfg.daily_count), ("weekly", cfg.weekly_count)):
        if period in periods or count <= 0:
            continue
        pool = cfg.pool(period)
        owned_now = await races() if any(t.race == ANY_RACE for t in pool) else []
        rng = _rng(player_id, season, period, keys[period])
        for slot, (t, race) in enumerate(pick(pool, count, rng, owned_races=owned_now)):
            plan.append((period, slot, t, race))
    # 赛季任务按配置顺序一格一格对：配置往后加了任务，下次进来就补上那一格。
    # ⚠️ 所以赛季中途只能往后加，不要删、不要调顺序（已发的格子按 slot 对不上新内容）。
    for slot, t in enumerate(cfg.seasons.get(season, ())):
        if slot in season_slots:
            continue
        race = t.race
        if race == ANY_RACE:
            owned_now = await races()
            if not owned_now:
                continue
            race = _rng(player_id, season, "season", SEASON_KEY, str(slot)).choice(owned_now)
        plan.append(("season", slot, t, race))

    for period, slot, t, race in plan:
        await conn.execute(_INSERT_TASK, player_id, season, period, keys[period], slot,
                           json.dumps(spec_of(t, race), ensure_ascii=False), t.target, t.xp)
    if plan or lock:
        rows = list(await conn.fetch(_LOCK_TASKS if lock else _READ_TASKS,
                                     player_id, season, keys["daily"], keys["weekly"]))
    return rows


async def _facts(conn: asyncpg.Connection, player_id: uuid.UUID, report: dict, seat: dict,
                 result: str, need_friends: bool) -> MatchFacts:
    races, three = board_facts(_json_list(seat.get("board")))
    friend = False
    if need_friends:
        mates = [s["player_id"] for s in report.get("seats", ())
                 if s.get("team") == seat.get("team") and s.get("player_id") is not None
                 and s["player_id"] != player_id]
        if mates:
            friend = bool(await conn.fetchval(_FRIENDS, player_id, mates))
    return MatchFacts(mode=str(report.get("mode", "")), won=result == "win", race_units=races,
                      three_star=three, treasures=len(_json_list(seat.get("treasures"))),
                      friend_team=friend)


async def record_match(conn: asyncpg.Connection, player_id: uuid.UUID, report: dict, seat: dict,
                       result: str) -> list[str]:
    """对局结算时涨任务进度、给做完的任务加通行证经验。**自己不抛异常。**

    调用方（ranked.settle）已经挡掉了自定房间、跑路、作废局；这里再挡挂机。
    返回这局做完的任务 id（测试和日志用）。
    """
    if season_pass.is_afk(int(report.get("rounds") or 0), int(seat.get("ai_rounds") or 0)):
        return []
    try:
        async with conn.transaction():
            return await _record_in(conn, player_id, report, seat, result)
    except Exception:  # noqa: BLE001 - 见模块说明「任务出错不能拖垮对局结算」
        log.exception("通行证任务进度没记上（已回滚这一笔，结算照常） player=%s", player_id)
        return []


async def _record_in(conn: asyncpg.Connection, player_id: uuid.UUID, report: dict, seat: dict,
                     result: str) -> list[str]:
    active = await season_pass._active(conn)
    if active is None:
        return []
    season_row, _pass = active
    number = int(season_row["season"])
    cfg = _load()
    keys = period_keys(_now(), _tz())
    rows = [r for r in await _ensure(conn, player_id, number, cfg, keys, lock=True)
            if r["completed_at"] is None]
    if not rows:
        return []
    specs = [_spec(r) for r in rows]
    facts = await _facts(conn, player_id, report, seat, result,
                         need_friends=any(s.get("metric") == "friend_team" for s in specs))
    done: list[str] = []
    gained = 0
    for row, spec in zip(rows, specs):
        n = amount(spec, facts)
        if n <= 0:
            continue
        target = int(row["target"])
        after = min(target, int(row["progress"]) + n)
        finished = after >= target
        await conn.execute(_PROGRESS, player_id, number, row["period"], row["period_key"],
                           int(row["slot"]), after, finished)
        if finished:
            done.append(str(spec.get("id", "")))
            gained += int(row["xp"])
    if gained:
        await conn.execute(season_pass._ADD_XP, player_id, number, gained)
        log.info("通行证任务完成 player=%s season=%d tasks=%s xp=%d", player_id, number, done, gained)
    return done


def _task_out(row: Any, can_reroll: bool) -> dict:
    spec = _spec(row)
    done = row["completed_at"] is not None
    return {
        "slot": int(row["slot"]),
        "id": str(spec.get("id", "")),
        "metric": str(spec.get("metric", "")),
        "text_zh": str(spec.get("zh", "")),
        "text_en": str(spec.get("en", "")),
        "target": int(row["target"]),
        "progress": int(row["progress"]),
        "xp": int(row["xp"]),
        "done": done,
        "can_reroll": can_reroll and not done and int(row["progress"]) == 0,
    }


async def _state_in(conn: asyncpg.Connection, player_id: uuid.UUID) -> dict:
    active = await season_pass._active(conn)
    if active is None:
        return {"active": False}
    season_row, _pass = active
    number = int(season_row["season"])
    cfg = _load()
    now = _now()
    tz = _tz()
    keys = period_keys(now, tz)
    async with conn.transaction():
        rows = await _ensure(conn, player_id, number, cfg, keys, lock=False)
    ends_in = max(0, int((season_row["ends_at"] - now).total_seconds()))
    daily_in, weekly_in = resets_in(now, tz)
    daily = [r for r in rows if r["period"] == "daily"]
    used = sum(int(r["rerolls"]) for r in daily)
    left = max(0, cfg.daily_rerolls - used)
    return {
        "active": True,
        "season": number,
        "server_now": now.isoformat(),
        "ends_in_sec": ends_in,
        "daily": {"tasks": [_task_out(r, left > 0) for r in daily],
                  # 赛季比下一次刷新先结束的话，按赛季结束算。
                  "resets_in_sec": min(daily_in, ends_in), "rerolls_left": left},
        "weekly": {"tasks": [_task_out(r, False) for r in rows if r["period"] == "weekly"],
                   "resets_in_sec": min(weekly_in, ends_in)},
        # 不叫 season：那个键是赛季号。
        "seasonal": {"tasks": [_task_out(r, False) for r in rows if r["period"] == "season"]},
    }


async def state(player_id: uuid.UUID) -> dict:
    async with db.pool().acquire() as conn:
        return await _state_in(conn, player_id)


async def reroll(player_id: uuid.UUID, slot: int) -> dict:
    """换掉今天第 slot 个每日任务。返回换完之后的整份任务状态。"""
    async with db.pool().acquire() as conn, conn.transaction():
        active = await season_pass._active(conn)
        if active is None:
            raise TaskRejected(*INACTIVE)
        number = int(active[0]["season"])
        cfg = _load()
        keys = period_keys(_now(), _tz())
        daily = [r for r in await _ensure(conn, player_id, number, cfg, keys, lock=True)
                 if r["period"] == "daily"]
        used = sum(int(r["rerolls"]) for r in daily)
        if used >= cfg.daily_rerolls:
            raise TaskRejected("task_reroll_used", "今天的免费更换次数用完了")
        row = next((r for r in daily if int(r["slot"]) == slot), None)
        if row is None:
            raise TaskRejected("task_not_found", "没有这个任务")
        if row["completed_at"] is not None:
            raise TaskRejected("task_done", "已经完成的任务不能换")
        if int(row["progress"]) > 0:
            raise TaskRejected("task_started", "已经开始做的任务不能换")
        # 不换成今天已经有的（包括被换掉的这个）。
        exclude = {str(_spec(r).get("id", "")) for r in daily}
        owned = await _owned_races(conn, player_id)
        picked = pick(cfg.daily, 1, _rng(player_id, number, "daily", keys["daily"], "reroll%d" % used),
                      exclude=exclude, owned_races=owned)
        if not picked:
            raise TaskRejected("task_no_other", "没有别的任务可以换了")
        t, race = picked[0]
        await conn.execute(_REROLL, player_id, number, keys["daily"], slot,
                           json.dumps(spec_of(t, race), ensure_ascii=False), t.target, t.xp)
        return await _state_in(conn, player_id)


async def news(player_id: uuid.UUID) -> dict:
    """上次回主菜单以后新做完的任务，取一次就标成看过（主菜单弹「任务完成 +N 经验」用）。"""
    async with db.pool().acquire() as conn:
        active = await season_pass._active(conn)
        if active is None:
            return {"completed": [], "xp": 0}
        rows = await conn.fetch(_NEWS, player_id, int(active[0]["season"]))
    rows = sorted(rows, key=lambda r: r["completed_at"])
    out = []
    for r in rows:
        spec = _spec(r)
        out.append({"text_zh": str(spec.get("zh", "")), "text_en": str(spec.get("en", "")),
                    "xp": int(r["xp"])})
    return {"completed": out, "xp": sum(item["xp"] for item in out)}


async def prune() -> int:
    """删掉 KEEP_DAYS 天以前的每日 / 每周任务（seasons.loop 每 5 分钟调）。赛季任务不删。"""
    if not db.is_connected():
        return 0
    cutoff = (_now().astimezone(_tz()).date() - dt.timedelta(days=KEEP_DAYS)).isoformat()
    async with db.pool().acquire() as conn:
        status = await conn.execute(_PRUNE, cutoff)
    try:
        return int(str(status).split()[-1])
    except (ValueError, IndexError):
        return 0
