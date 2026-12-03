"""通行证任务（docs/赛季通行证设计.md 第十节，app/season_tasks.py）。

不连数据库：假连接按语句片段模拟任务行、通行证行、归属、好友。最要紧的几条：

  1. **做完自动加经验，而且只加一次**：做完的任务不再涨、不再给经验。
  2. **任务出错不拖垮对局结算**：record_match 自己不抛异常。
  3. **挂机不算**：被 AI 代打超过一半回合。
  4. **发出去的任务不跟着配置变**：存的是快照。
  5. **每天只能换一次、只能换没开始做的**。
  6. **每日任务不许只算排位**（排位只在晚上开）：配置里写了整份拒绝。

跑：
    backend\\.venv\\Scripts\\python.exe -m pytest backend/tests/test_season_tasks.py -q -p no:cacheprovider
"""

from __future__ import annotations

import copy
import datetime as dt
import json
import pathlib
import random
import uuid

import pytest

from app import db, ranked, schema_check, season_pass, season_tasks

# 异步测试走 anyio 插件（同 test_season_pass.py）。
pytestmark = pytest.mark.anyio

REPO = pathlib.Path(__file__).resolve().parents[2]
PLAYER = uuid.UUID(int=4050)
FRIEND = uuid.UUID(int=4051)
STRANGER = uuid.UUID(int=4052)
RIVAL = uuid.UUID(int=4053)
# 2026-12-01（星期二）10:00，吉隆坡时间 18:00。
NOW = dt.datetime(2026, 12, 1, 10, 0, tzinfo=dt.UTC)
REAL = json.loads((REPO / "data" / "season_tasks.json").read_text(encoding="utf-8"))
SQL_050 = (REPO / "database" / "050_season_tasks.sql").read_text(encoding="utf-8")


def _t(tid, metric, target, xp, **extra) -> dict:
    out = {"id": tid, "metric": metric, "target": target, "xp": xp,
           "zh": extra.pop("zh", "做 {n} 次"), "en": extra.pop("en", "Do {n}")}
    out.update(extra)
    return out


def _config(**overrides) -> dict:
    data = {
        "daily_count": 2, "daily_rerolls": 1, "weekly_count": 1,
        "daily": [
            _t("d_play", "matches", 2, 50),
            _t("d_win", "wins", 1, 60),
            _t("d_race", "race_units", 1, 70, race="*", per_match_min=3,
               zh="{k} 个{race}（{n} 局）", en="{k}+ {race} ({n})"),
        ],
        "weekly": [_t("w_treasure", "treasures", 6, 200)],
        "seasons": {"1": [_t("s_play", "matches", 3, 300), _t("s_friend", "friend_team", 1, 100)]},
    }
    data.update(overrides)
    return data


@pytest.fixture
def small(monkeypatch):
    parsed = season_tasks.parse(_config())
    monkeypatch.setattr(season_tasks, "_load", lambda: parsed)
    monkeypatch.setattr(season_tasks, "_now", lambda: NOW)
    # 通行证本体：第 1 季有配置（真配置就有）。
    return parsed


# --- 假连接 -------------------------------------------------------------------


class _Ctx:
    def __init__(self, value):
        self.value = value

    async def __aenter__(self):
        return self.value

    async def __aexit__(self, *_exc):
        return False


class FakeConn:
    def __init__(self, *, season: int | None = 1, owned=("human", "god"), friends=()):
        self.season_row = None if season is None else {
            "season": season, "started_at": NOW - dt.timedelta(days=10),
            "ends_at": NOW + dt.timedelta(days=30), "title_zh": "", "title_en": ""}
        # (player, season, period, key, slot) → 行
        self.tasks: dict[tuple, dict] = {}
        self.pass_xp = 0
        self.owned = set(owned)
        self.friends = set(friends)
        self.writes: list[tuple[str, tuple]] = []
        self.fail_on: str | None = None

    def transaction(self):
        return _Ctx(self)

    def _check(self, sql):
        if self.fail_on and self.fail_on in sql:
            raise RuntimeError("模拟数据库出错")

    def _rows(self, args):
        pid, season, daily, weekly = args
        out = []
        for (p, s, period, key, slot), row in self.tasks.items():
            if p != pid or s != season:
                continue
            if (period == "daily" and key == daily) or (period == "weekly" and key == weekly) \
                    or period == "season":
                out.append({"period": period, "period_key": key, "slot": slot, **row})
        return sorted(out, key=lambda r: (r["period"], r["slot"]))

    async def fetchrow(self, sql, *args):
        self._check(sql)
        if "from ranked_seasons" in sql:
            return self.season_row
        return None

    async def fetch(self, sql, *args):
        self._check(sql)
        if sql.startswith("select period, period_key"):
            return self._rows(args)
        if "from player_entitlements" in sql:
            return [{"item_id": r} for r in sorted(self.owned) if r in args[1]]
        if sql.startswith("update player_season_tasks set seen_at"):
            out = []
            for (p, s, *_rest), row in self.tasks.items():
                if p == args[0] and s == args[1] and row["completed_at"] and row["seen_at"] is None:
                    row["seen_at"] = NOW
                    out.append({"spec": row["spec"], "xp": row["xp"], "completed_at": row["completed_at"]})
            return out
        return []

    async def fetchval(self, sql, *args):
        self._check(sql)
        if "from player_friendships" in sql:
            return len(self.friends & set(args[1]))
        return None

    async def execute(self, sql, *args):
        self._check(sql)
        flat = " ".join(sql.split())
        self.writes.append((flat, args))
        if flat.startswith("insert into player_season_tasks"):
            key = args[:5]
            if key not in self.tasks:
                self.tasks[key] = {"spec": args[5], "target": args[6], "xp": args[7], "progress": 0,
                                   "completed_at": None, "rerolls": 0, "seen_at": None}
        elif flat.startswith("update player_season_tasks set progress"):
            row = self.tasks[args[:5]]
            if row["completed_at"] is None:
                row["progress"] = args[5]
                row["completed_at"] = NOW if args[6] else None
        elif flat.startswith("update player_season_tasks set spec"):
            row = self.tasks[(args[0], args[1], "daily", args[2], args[3])]
            row.update(spec=args[4], target=args[5], xp=args[6], progress=0, completed_at=None,
                       rerolls=row["rerolls"] + 1)
        elif flat.startswith("insert into player_season_pass (player_id, season, xp)"):
            self.pass_xp += args[2]
        elif flat.startswith("delete from player_season_tasks"):
            gone = [k for k in self.tasks if k[2] != "season" and k[3] < args[0]]
            for k in gone:
                del self.tasks[k]
            return "DELETE %d" % len(gone)
        return "OK"

    def task(self, period, slot, key=None) -> dict:
        key = key or {"daily": "2026-12-01", "weekly": "2026-11-30", "season": "season"}[period]
        return self.tasks[(PLAYER, 1, period, key, slot)]

    def spec(self, period, slot) -> dict:
        return json.loads(self.task(period, slot)["spec"])


def _wire(monkeypatch, conn: FakeConn) -> FakeConn:
    class _Pool:
        def acquire(self):
            return _Ctx(conn)

    monkeypatch.setattr(db, "pool", lambda: _Pool())
    monkeypatch.setattr(db, "is_connected", lambda: True)
    return conn


def _report(mode="casual", rounds=21, board=(), treasures=(), mates=(), rivals=(), ai_rounds=0):
    seat = {"slot": 0, "team": 0, "player_id": PLAYER, "online_at_end": True, "ai_rounds": ai_rounds,
            "board": json.dumps(list(board)), "treasures": json.dumps(list(treasures))}
    seats = [seat]
    seats += [{"slot": i + 1, "team": 0, "player_id": pid, "online_at_end": True} for i, pid in enumerate(mates)]
    seats += [{"slot": i + 3, "team": 1, "player_id": pid, "online_at_end": True} for i, pid in enumerate(rivals)]
    return {"match_uid": "c" * 32, "mode": mode, "rounds": rounds, "outcome": "team_a", "seats": seats}, seat


async def _play(conn, result="win", **kw) -> list[str]:
    report, seat = _report(**kw)
    return await season_tasks.record_match(conn, PLAYER, report, seat, result)


# --- 配置 ---------------------------------------------------------------------


def test_real_config_loads_and_every_text_renders():
    cfg = season_tasks.parse(REAL)
    assert cfg.daily_count == 3 and cfg.daily_rerolls == 1 and cfg.weekly_count == 5
    for t in cfg.daily + cfg.weekly + cfg.seasons[1]:
        for text in season_tasks.render(t, "crimson" if t.race else None):
            assert "{" not in text and text.strip()


def test_real_daily_pool_never_needs_ranked():
    # 排位只在 19:00–23:00 开，白天玩的人做不了只算排位的每日任务。
    assert all(t.mode != "ranked" for t in season_tasks.parse(REAL).daily)


def test_real_numbers_reach_max_level_around_week_seven():
    """数值草案：每天 2 局 + 每日每周全做，约第 7 周满级（设计第十节）。改了数值这条会提醒你。"""
    cfg = season_tasks.parse(REAL)
    per_level = season_pass.parse(json.loads((REPO / "data" / "season_pass.json").read_text(encoding="utf-8")))[1]
    daily = sum(t.xp * t.weight for t in cfg.daily) / sum(t.weight for t in cfg.daily) * cfg.daily_count
    weekly = sum(t.xp * t.weight for t in cfg.weekly) / sum(t.weight for t in cfg.weekly) * cfg.weekly_count
    matches = 2 * 120  # 一局 21 回合输赢平均约 120
    per_week = (daily + matches) * 7 + weekly
    weeks = per_level.xp_to_max / per_week
    assert 6 <= weeks <= 8, weeks


@pytest.mark.parametrize("change,fragment", [
    (lambda d: d["daily"].append(_t("d_rank", "matches", 1, 10, mode="ranked")), "排位"),
    (lambda d: d["daily"].append(_t("d_x", "kills", 1, 10)), "不认识的条件"),
    (lambda d: d["daily"].append(_t("d_x", "race_units", 1, 10, race="*", zh="{race}", en="{race}")),
     "per_match_min"),
    (lambda d: d["daily"].append(_t("d_x", "wins", 1, 10, race="god")), "只有 race_units"),
    (lambda d: d["daily"].append(_t("d_x", "wins", 1, 10, per_match_min=2)), "不能写 per_match_min"),
    (lambda d: d["daily"].append(_t("d_x", "wins", 1, 10, zh="赢 {m} 局")), "占位符"),
    (lambda d: d["daily"].append(_t("d_x", "race_units", 1, 10, race="elf", per_match_min=2,
                                     zh="{race}", en="{race}")), "race"),
    (lambda d: d["daily"].append(_t("d_x", "race_units", 1, 10, race="*", per_match_min=2)), "{race}"),
    (lambda d: d["daily"].append(_t("d_play", "wins", 1, 10)), "重复"),
    (lambda d: d["daily"].append(_t("d_x", "wins", 1, 10, bonus=1)), "不认识的键"),
    (lambda d: d["daily"].append(_t("d_x", "wins", 0, 10)), "target"),
    (lambda d: d["daily"].append(_t("D-X", "wins", 1, 10)), "id"),
    (lambda d: d["daily"].append(_t("d_x", "wins", 1, 10, zh="字" * 81)), "太长"),
    (lambda d: d.update(daily=d["daily"][:2]), "至少要 3 个"),
    (lambda d: d.update(weekly_count=2), "任务池只有 1 个"),
])
def test_bad_config_rejects_the_whole_file(change, fragment):
    data = copy.deepcopy(_config())
    change(data)
    with pytest.raises(season_tasks.TasksUnavailable) as exc:
        season_tasks.parse(data)
    assert fragment in str(exc.value)


def test_parse_does_not_touch_the_input():
    before = copy.deepcopy(REAL)
    season_tasks.parse(REAL)
    assert REAL == before


# --- 时间 ---------------------------------------------------------------------


def test_day_and_week_follow_the_game_timezone():
    tz = season_tasks._tz()
    # 11-30（星期一）UTC 23:30 = 吉隆坡 12-01 07:30：已经是新的一天，还是同一周。
    keys = season_tasks.period_keys(dt.datetime(2026, 11, 30, 23, 30, tzinfo=dt.UTC), tz)
    assert keys == {"daily": "2026-12-01", "weekly": "2026-11-30", "season": "season"}
    # 11-30 UTC 15:59 = 吉隆坡 23:59，还是 11-30。
    assert season_tasks.period_keys(dt.datetime(2026, 11, 30, 15, 59, tzinfo=dt.UTC), tz)["daily"] == "2026-11-30"
    # 星期日晚上还是上一周；星期一零点换周。
    assert season_tasks.period_keys(dt.datetime(2026, 12, 6, 15, 59, tzinfo=dt.UTC), tz)["weekly"] == "2026-11-30"
    assert season_tasks.period_keys(dt.datetime(2026, 12, 6, 16, 0, tzinfo=dt.UTC), tz)["weekly"] == "2026-12-07"


def test_resets_in_counts_to_local_midnight():
    tz = season_tasks._tz()
    daily, weekly = season_tasks.resets_in(NOW, tz)  # 吉隆坡 12-01（二）18:00
    assert daily == 6 * 3600
    assert weekly == 6 * 3600 + 5 * 86400


# --- 抽签 ---------------------------------------------------------------------


def test_pick_is_deterministic_without_repeats(small):
    rng = lambda: season_tasks._rng(PLAYER, 1, "daily", "2026-12-01")  # noqa: E731
    first = season_tasks.pick(small.daily, 3, rng(), owned_races=["god", "human"])
    again = season_tasks.pick(small.daily, 3, rng(), owned_races=["god", "human"])
    assert first == again
    assert len({t.id for t, _ in first}) == 3


def test_pick_any_race_uses_owned_races_only(small):
    for seed in range(30):
        for t, race in season_tasks.pick(small.daily, 3, random.Random(seed), owned_races=["undead"]):
            if t.id == "d_race":
                assert race == "undead"
    # 一个种族都没有：不抽种族任务。
    for seed in range(30):
        assert all(t.id != "d_race" for t, _ in season_tasks.pick(small.daily, 3, random.Random(seed)))


def test_pick_respects_exclude_and_weights():
    pool = season_tasks.parse(_config(daily=[
        _t("a", "matches", 1, 1, weight=100), _t("b", "wins", 1, 1, weight=1), _t("c", "wins", 2, 1)])).daily
    counts = {"a": 0, "b": 0}
    for seed in range(300):
        (t, _), = season_tasks.pick(pool, 1, random.Random(seed), exclude={"c"})
        counts[t.id] += 1
    assert counts["a"] > counts["b"] * 10


# --- 一局算多少 ---------------------------------------------------------------


def _facts(**kw):
    base = dict(mode="casual", won=False, race_units={}, three_star=0, treasures=0, friend_team=False)
    base.update(kw)
    return season_tasks.MatchFacts(**base)


@pytest.mark.parametrize("spec,facts,expected", [
    ({"metric": "matches"}, _facts(), 1),
    ({"metric": "matches", "mode": "ranked"}, _facts(mode="casual"), 0),
    ({"metric": "matches", "mode": "ranked"}, _facts(mode="ranked"), 1),
    ({"metric": "wins"}, _facts(won=False), 0),
    ({"metric": "wins"}, _facts(won=True), 1),
    ({"metric": "race_units", "race": "god", "per_match_min": 3}, _facts(race_units={"god": 2}), 0),
    ({"metric": "race_units", "race": "god", "per_match_min": 3}, _facts(race_units={"god": 4}), 1),
    ({"metric": "race_units", "race": "god", "per_match_min": 3}, _facts(race_units={"dark": 6}), 0),
    ({"metric": "three_star", "per_match_min": 2}, _facts(three_star=2), 1),
    ({"metric": "three_star"}, _facts(three_star=2), 2),
    ({"metric": "treasures"}, _facts(treasures=5), 5),
    ({"metric": "friend_team"}, _facts(friend_team=True), 1),
    ({"metric": "something_new"}, _facts(), 0),
])
def test_amount(spec, facts, expected):
    assert season_tasks.amount(spec, facts) == expected


def test_board_facts_reads_races_from_the_shop_catalog_and_skips_mercenaries():
    board = [
        {"id": "god_priest", "star": 3}, {"id": "god_guard", "star": 1},
        {"id": "dancer", "star": 4},          # 深红的棋子名字不带种族前缀
        {"id": "god_angel", "star": 3, "merc": True},
        {"id": "no_such_unit", "star": 2}, "garbage",
    ]
    races, three = season_tasks.board_facts(board)
    assert races == {"god": 2, "crimson": 1}
    assert three == 2


# --- 发任务 / 查看 --------------------------------------------------------------


async def test_state_issues_daily_weekly_and_season_tasks_once(monkeypatch, small):
    conn = _wire(monkeypatch, FakeConn())
    body = await season_tasks.state(PLAYER)
    assert body["active"] is True and body["season"] == 1
    assert len(body["daily"]["tasks"]) == 2 and len(body["weekly"]["tasks"]) == 1
    assert [t["id"] for t in body["seasonal"]["tasks"]] == ["s_play", "s_friend"]
    assert body["daily"]["rerolls_left"] == 1
    assert body["daily"]["resets_in_sec"] == 6 * 3600
    assert all(t["can_reroll"] for t in body["daily"]["tasks"])
    inserted = len(conn.tasks)
    again = await season_tasks.state(PLAYER)
    assert len(conn.tasks) == inserted
    assert again["daily"] == body["daily"]


async def test_state_inactive_season_issues_nothing(monkeypatch, small):
    conn = _wire(monkeypatch, FakeConn(season=None))
    assert await season_tasks.state(PLAYER) == {"active": False}
    assert conn.tasks == {}


async def test_tasks_are_a_snapshot_config_changes_do_not_touch_them(monkeypatch, small):
    conn = _wire(monkeypatch, FakeConn())
    await season_tasks.state(PLAYER)
    before = {k: dict(v) for k, v in conn.tasks.items()}
    changed = season_tasks.parse(_config(daily=[
        _t("d_play", "matches", 9, 999), _t("d_win", "wins", 9, 999), _t("d_new", "wins", 9, 999)]))
    monkeypatch.setattr(season_tasks, "_load", lambda: changed)
    body = await season_tasks.state(PLAYER)
    assert conn.tasks == before
    assert all(t["target"] != 9 for t in body["daily"]["tasks"])


async def test_resets_in_is_capped_by_season_end(monkeypatch, small):
    conn = FakeConn()
    conn.season_row["ends_at"] = NOW + dt.timedelta(hours=2)
    _wire(monkeypatch, conn)
    body = await season_tasks.state(PLAYER)
    assert body["daily"]["resets_in_sec"] == 7200 and body["weekly"]["resets_in_sec"] == 7200


# --- 对局涨进度 -----------------------------------------------------------------


async def test_match_progress_completes_and_adds_xp_once(monkeypatch, small):
    conn = _wire(monkeypatch, FakeConn())
    await season_tasks.state(PLAYER)
    ids = {conn.spec("daily", s)["id"] for s in (0, 1)}
    done = await _play(conn, "win", treasures=["t1", "t2", "t3"])
    # 赛季任务 s_play 要 3 局；周任务宝藏 3/6。
    assert conn.task("season", 0)["progress"] == 1
    assert conn.task("weekly", 0)["progress"] == 3
    if "d_win" in ids:
        assert "d_win" in done
    xp_after_first = conn.pass_xp
    assert xp_after_first == sum(conn.task(p, s)["xp"] for p, s in conn_keys(conn)
                                 if conn.task(p, s)["completed_at"])
    await _play(conn, "win", treasures=["t4", "t5", "t6", "t7"])
    await _play(conn, "win")
    assert conn.task("weekly", 0)["progress"] == 6  # 封顶，不超过目标
    assert conn.task("season", 0)["completed_at"] is not None
    total = conn.pass_xp
    # 全做完以后再打：一点经验都不再加。
    await _play(conn, "win", treasures=["t8"])
    finished = [conn.task(p, s) for p, s in conn_keys(conn) if conn.task(p, s)["completed_at"]]
    assert conn.pass_xp == total == sum(row["xp"] for row in finished)


def conn_keys(conn):
    return [(k[2], k[4]) for k in conn.tasks]


async def test_afk_match_counts_for_nothing(monkeypatch, small):
    conn = _wire(monkeypatch, FakeConn())
    assert await _play(conn, "win", rounds=21, ai_rounds=11) == []
    assert conn.tasks == {} and conn.pass_xp == 0


async def test_failure_is_swallowed_so_settlement_goes_on(monkeypatch, small):
    conn = _wire(monkeypatch, FakeConn())
    conn.fail_on = "update player_season_tasks set progress"
    assert await _play(conn, "win") == []
    assert conn.pass_xp == 0


async def test_broken_config_is_swallowed_too(monkeypatch, small):
    conn = _wire(monkeypatch, FakeConn())

    def broken():
        raise season_tasks.TasksUnavailable("坏了")

    monkeypatch.setattr(season_tasks, "_load", broken)
    assert await _play(conn, "win") == []


async def test_no_season_no_progress(monkeypatch, small):
    conn = _wire(monkeypatch, FakeConn(season=None))
    assert await _play(conn, "win") == []
    assert conn.tasks == {}


async def test_yesterdays_daily_tasks_do_not_move(monkeypatch, small):
    conn = _wire(monkeypatch, FakeConn())
    await season_tasks.state(PLAYER)
    yesterday = {k: dict(v) for k, v in conn.tasks.items() if k[2] == "daily"}
    monkeypatch.setattr(season_tasks, "_now", lambda: NOW + dt.timedelta(days=1))
    await _play(conn, "win", treasures=["a"])
    for key, row in yesterday.items():
        assert conn.tasks[key]["progress"] == row["progress"] == 0
    assert any(k[2] == "daily" and k[3] == "2026-12-02" for k in conn.tasks)


async def test_friend_team_counts_teammates_not_opponents(monkeypatch, small):
    conn = _wire(monkeypatch, FakeConn(friends={FRIEND}))
    await _play(conn, "lose", rivals=[FRIEND], mates=[STRANGER])
    assert conn.task("season", 1)["progress"] == 0
    await _play(conn, "lose", mates=[STRANGER, FRIEND], rivals=[RIVAL])
    assert conn.task("season", 1)["completed_at"] is not None


async def test_race_task_counts_the_race_it_was_issued_with(monkeypatch):
    parsed = season_tasks.parse(_config(
        daily_count=1, daily_rerolls=0,
        daily=[_t("d_race", "race_units", 1, 70, race="*", per_match_min=3, zh="{race}", en="{race}")],
        weekly_count=0, seasons={}))
    monkeypatch.setattr(season_tasks, "_load", lambda: parsed)
    monkeypatch.setattr(season_tasks, "_now", lambda: NOW)
    conn = _wire(monkeypatch, FakeConn(owned=("dark",)))
    await season_tasks.state(PLAYER)
    assert conn.spec("daily", 0)["race"] == "dark" and conn.spec("daily", 0)["zh"] == "暗族"
    gods = [{"id": "god_priest", "star": 1}] * 4
    await _play(conn, "lose", board=gods)
    assert conn.task("daily", 0)["progress"] == 0
    darks = [{"id": "dark_" + n, "star": 1} for n in ("imp", "mage", "fear")]
    races, _ = season_tasks.board_facts(darks)
    assert races == {"dark": 3}, "测试用的暗族棋子 id 要和 shop.json 对得上"
    await _play(conn, "lose", board=darks)
    assert conn.task("daily", 0)["completed_at"] is not None and conn.pass_xp == 70


async def test_ranked_settle_calls_record_match_with_the_seat(monkeypatch):
    seen = []

    async def fake_record(conn, player_id, report, seat, result):
        seen.append((player_id, seat["slot"], result))
        return []

    async def nothing(*_args, **_kwargs):
        return 0

    monkeypatch.setattr(ranked.season_tasks, "record_match", fake_record)
    monkeypatch.setattr(ranked.season_pass, "award_match", nothing)
    monkeypatch.setattr(ranked.progression, "award_match", nothing)
    monkeypatch.setattr(ranked, "_known_players", lambda conn, ids: _async(set(ids)))
    monkeypatch.setattr(ranked, "_settle_casual", nothing)
    monkeypatch.setattr(ranked, "_settle_credit", nothing)
    report, _seat = _report()
    report["end_reason"] = ""
    await ranked.settle(FakeConn(), report)
    assert seen == [(PLAYER, 0, "win")]
    # 自定房间不算。
    seen.clear()
    report["mode"] = "custom"
    await ranked.settle(FakeConn(), report)
    assert seen == []


async def _async(value):
    return value


# --- 换任务 -------------------------------------------------------------------


async def test_reroll_replaces_once_per_day(monkeypatch, small):
    conn = _wire(monkeypatch, FakeConn())
    await season_tasks.state(PLAYER)
    before = {conn.spec("daily", s)["id"] for s in (0, 1)}
    body = await season_tasks.reroll(PLAYER, 0)
    after = conn.spec("daily", 0)["id"]
    assert after not in before
    assert conn.task("daily", 0)["rerolls"] == 1
    assert body["daily"]["rerolls_left"] == 0
    assert not any(t["can_reroll"] for t in body["daily"]["tasks"])
    with pytest.raises(season_tasks.TaskRejected) as exc:
        await season_tasks.reroll(PLAYER, 1)
    assert exc.value.code == "task_reroll_used"


async def test_reroll_refuses_started_done_and_missing(monkeypatch, small):
    conn = _wire(monkeypatch, FakeConn())
    await season_tasks.state(PLAYER)
    conn.task("daily", 0)["progress"] = 1
    with pytest.raises(season_tasks.TaskRejected) as exc:
        await season_tasks.reroll(PLAYER, 0)
    assert exc.value.code == "task_started"
    conn.task("daily", 1).update(progress=conn.task("daily", 1)["target"], completed_at=NOW)
    with pytest.raises(season_tasks.TaskRejected) as exc:
        await season_tasks.reroll(PLAYER, 1)
    assert exc.value.code == "task_done"
    with pytest.raises(season_tasks.TaskRejected) as exc:
        await season_tasks.reroll(PLAYER, 7)
    assert exc.value.code == "task_not_found"
    assert all(row["rerolls"] == 0 for row in conn.tasks.values())


async def test_reroll_inactive_season(monkeypatch, small):
    _wire(monkeypatch, FakeConn(season=None))
    with pytest.raises(season_tasks.TaskRejected) as exc:
        await season_tasks.reroll(PLAYER, 0)
    assert exc.value.code == "task_inactive"


# --- 完成提示 -----------------------------------------------------------------


async def test_news_reports_each_completion_once(monkeypatch, small):
    conn = _wire(monkeypatch, FakeConn())
    await season_tasks.state(PLAYER)
    assert (await season_tasks.news(PLAYER)) == {"completed": [], "xp": 0}
    for _ in range(3):
        await _play(conn, "win")
    news = await season_tasks.news(PLAYER)
    assert news["xp"] == conn.pass_xp > 0
    assert any(item["text_zh"] == "做 3 次" for item in news["completed"])
    assert (await season_tasks.news(PLAYER))["completed"] == []


# --- 清旧任务 / 接线 -------------------------------------------------------------


async def test_prune_drops_old_daily_and_weekly_but_keeps_season_tasks(monkeypatch, small):
    conn = _wire(monkeypatch, FakeConn())
    await season_tasks.state(PLAYER)
    monkeypatch.setattr(season_tasks, "_now", lambda: NOW + dt.timedelta(days=season_tasks.KEEP_DAYS + 7))
    assert await season_tasks.prune() == 3
    assert {k[2] for k in conn.tasks} == {"season"}


def test_wiring_that_fails_silently_if_forgotten():
    update_sh = (REPO / "deploy" / "update.sh").read_text(encoding="utf-8")
    assert "season_tasks.json" in update_sh
    prepared = [label for label, _ in schema_check._PREPARED]
    for name in ("_LOCK_TASKS", "_PROGRESS", "_INSERT_TASK", "_NEWS", "_REROLL"):
        assert "season_tasks." + name in prepared
    assert "season_tasks.prune()" in (REPO / "backend" / "app" / "seasons.py").read_text(encoding="utf-8")


def test_routes_are_registered():
    from app.routes import season_pass as routes
    paths = {route.path for route in routes.router.routes}
    assert {"/v1/me/season-pass/tasks", "/v1/me/season-pass/tasks/reroll",
            "/v1/me/season-pass/tasks/news"} <= paths


def test_migration_keys_and_constraints():
    assert "primary key (player_id, season, period, period_key, slot)" in SQL_050
    assert "progress between 0 and target" in SQL_050
    assert "(completed_at is not null) = (progress >= target)" in SQL_050
    assert "slot between 0 and 49" in SQL_050
    assert "﻿" not in SQL_050
