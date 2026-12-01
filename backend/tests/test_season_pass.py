"""赛季通行证（docs/赛季通行证设计.md，app/season_pass.py）。

不连数据库：假连接按语句片段模拟通行证行、领取记录、钱包、归属。最要紧的几条：

  1. **只领一次**：领过的格子、没到的等级、没 VIP 的 VIP 轨都领不到，一样东西都不发。
  2. **通行证出错不拖垮对局结算**：award_match 自己不抛异常。
  3. **挂机不给经验**：被 AI 代打超过一半回合。
  4. **付费轨不放棋子 / 种族**：配置里写了整份拒绝。
  5. **换季的申请不能发到下一季**。

跑：
    backend\\.venv\\Scripts\\python.exe -m pytest backend/tests/test_season_pass.py -q -p no:cacheprovider
"""

from __future__ import annotations

import asyncio
import copy
import dataclasses
import datetime as dt
import json
import pathlib
import uuid

import pytest

from app import db, progression, ranked, schema_check, season_pass, shop

REPO = pathlib.Path(__file__).resolve().parents[2]
PLAYER = uuid.UUID(int=4049)
NOW = dt.datetime(2026, 12, 1, tzinfo=dt.UTC)
REAL = json.loads((REPO / "data" / "season_pass.json").read_text(encoding="utf-8"))
SQL_049 = (REPO / "database" / "049_season_pass.sql").read_text(encoding="utf-8")


def _config(**season_overrides) -> dict:
    """一份小配置：5 级，每级 100 经验，豪华送 2 级。"""
    season = {
        "xp_per_level": 100,
        "overflow_reward": [{"type": "coin", "amount": 50}],
        "levels": [
            {"level": 1, "free": [{"type": "coin", "amount": 10}], "vip": [{"type": "diamond", "amount": 5}]},
            {"level": 2, "free": [{"type": "coin", "amount": 20}]},
            {"level": 3, "vip": [{"type": "item", "item_id": "sticker_002"}]},
            {"level": 5, "free": [{"type": "trial", "target": "dark", "days": 1}],
             "vip": [{"type": "diamond", "amount": 7}]},
        ],
    }
    season.update(season_overrides)
    return {"max_level": 5, "deluxe_bonus_levels": 2, "level_price_diamond": 25, "max_bought_levels": 3,
            "sale_stop_hours": 48, "seasons": {"1": season}}


@pytest.fixture
def small(monkeypatch):
    parsed = season_pass.parse(_config())
    monkeypatch.setattr(season_pass, "_load", lambda: parsed)
    return parsed[1]


# --- 假连接 -------------------------------------------------------------------


class _Ctx:
    def __init__(self, value):
        self.value = value

    async def __aenter__(self):
        return self.value

    async def __aexit__(self, *_exc):
        return False


class FakeConn:
    def __init__(self, *, season: int | None = 1, xp: int | None = None, tier: int = 0,
                 overflow: int = 0, claims=(), owned=()):
        self.season_row = None if season is None else {
            "season": season, "started_at": NOW - dt.timedelta(days=1),
            "ends_at": NOW + dt.timedelta(days=30), "title_zh": "", "title_en": ""}
        self.pass_row = None if xp is None else {"xp": xp, "tier": tier, "overflow_claimed": overflow,
                                                 "levels_bought": 0}
        self.claims: set[tuple[int, str]] = set(claims)
        self.wallet = {"diamond_paid": 0, "diamond_free": 0, "coin": 0, "diamond_debt": 0}
        self.owned = set(owned)
        # 通行证发的外观（退款只收这些）、背包里那种体验卡的张数。
        self.granted: set[str] = set()
        self.trial_cards = 1
        self.writes: list[tuple[str, tuple]] = []

    def transaction(self):
        return _Ctx(self)

    async def fetchrow(self, sql, *args):
        if "from ranked_seasons" in sql:
            return self.season_row
        if "from player_season_pass" in sql:
            return None if self.pass_row is None else dict(self.pass_row)
        if "player_wallets" in sql:
            return dict(self.wallet)
        return None

    async def fetch(self, sql, *args):
        if "from season_pass_claims" in sql:
            return [{"level": lv, "track": tr} for lv, tr in sorted(self.claims)]
        return []

    async def fetchval(self, sql, *args):
        flat = " ".join(sql.split())
        if flat.startswith("update player_entitlements set revoked_at"):
            # 只收通行证发的那份（granted）。
            self.writes.append((flat, args))
            if args[1] in self.granted:
                self.granted.discard(args[1])
                self.owned.discard(args[1])
                return 1
            return None
        if "from player_entitlements" in sql:
            return 1 if args[1] in self.owned else None
        if "player_trial_cards" in sql:
            return self.trial_cards
        return None

    async def execute(self, sql, *args):
        flat = " ".join(sql.split())
        self.writes.append((flat, args))
        if flat.startswith("update player_season_pass set tier = 0,"):
            self.pass_row.update(tier=0, xp=args[2])
        elif flat.startswith("update player_season_pass set tier = $3, xp = $4"):
            self.pass_row.update(tier=args[2], xp=args[3])
        elif flat.startswith("update player_season_pass set overflow_claimed = overflow_claimed - $3"):
            self.pass_row["overflow_claimed"] -= args[2]
        elif flat.startswith("update player_season_pass set xp = xp + $3, levels_bought"):
            self.pass_row.update(xp=self.pass_row["xp"] + args[2],
                                 levels_bought=self.pass_row["levels_bought"] + args[3])
        elif flat.startswith("delete from season_pass_claims"):
            self.claims.discard((args[2], args[3]))
        elif flat.startswith("delete from player_trial_cards") or flat.startswith("update player_trial_cards"):
            self.trial_cards = 0 if flat.startswith("delete") else args[3]
        elif flat.startswith("insert into player_season_pass (player_id, season, xp)"):
            if self.pass_row is None:
                self.pass_row = {"xp": 0, "tier": 0, "overflow_claimed": 0, "levels_bought": 0}
            self.pass_row["xp"] += args[2]
        elif flat.startswith("insert into player_season_pass (player_id, season)"):
            if self.pass_row is None:
                self.pass_row = {"xp": 0, "tier": 0, "overflow_claimed": 0, "levels_bought": 0}
        elif flat.startswith("update player_season_pass set tier"):
            self.pass_row.update(tier=args[2], xp=self.pass_row["xp"] + args[5])
        elif flat.startswith("update player_season_pass set overflow_claimed"):
            self.pass_row["overflow_claimed"] += args[2]
        elif flat.startswith("insert into season_pass_claims"):
            key = (args[2], args[3])
            assert key not in self.claims, "主键冲突：同一格插了两次"
            self.claims.add(key)
        elif flat.startswith("update player_wallets"):
            self.wallet.update(diamond_paid=args[1], diamond_free=args[2], coin=args[3], diamond_debt=args[4])
        elif flat.startswith("insert into player_entitlements"):
            self.owned.add(args[1])
            self.granted.add(args[1])
        return "OK"

    def count(self, fragment: str) -> int:
        return sum(fragment in sql for sql, _ in self.writes)


def _wire(monkeypatch, conn: FakeConn) -> FakeConn:
    class _Pool:
        def acquire(self):
            return _Ctx(conn)

    monkeypatch.setattr(db, "pool", lambda: _Pool())
    monkeypatch.setattr(db, "is_connected", lambda: True)
    return conn


# --- 配置 ---------------------------------------------------------------------


def test_real_config_loads_and_season_one_has_100_levels():
    parsed = season_pass.parse(REAL)
    cfg = parsed[1]
    assert cfg.max_level == 100 and cfg.deluxe_bonus_levels == 30, "2026-12-01 用户定：豪华送 30 级"
    assert {lv for lv, _ in cfg.cells} == set(range(1, 101))


def test_real_config_has_no_unit_or_race_and_vip_diamonds_stay_modest():
    cfg = season_pass.parse(REAL)[1]
    for rewards in cfg.cells.values():
        for r in rewards:
            if r.type == "item":
                assert shop.content_item(r.item_id).kind not in ("unit", "race")
    vip_diamonds = sum(r.amount for (lv, tr), rs in cfg.cells.items() if tr == "vip"
                       for r in rs if r.type == "diamond")
    # VIP 卖约 USD 10（≈ 420 钻）。返还不该超过售价，否则等于白送钻石。
    assert vip_diamonds <= 420


def test_real_config_puts_coral_on_the_free_track_and_it_is_not_free_for_everyone():
    """2026-12-01 用户定：免费轨 Lv30 珊瑚礁头像框、Lv50 珊瑚棋盘、Lv80 五个珊瑚表情。

    这几样必须在 shop.json 里（enabled=false）：不在的话人人免费，通行证发它等于什么都没发。"""
    cfg = season_pass.parse(REAL)[1]
    expected = {
        30: {"preset:avatar_frame_pass_s1_01"},
        50: {"prep_skin_coral"},
        80: {"sticker_003", "sticker_004", "sticker_005", "sticker_006", "sticker_007"},
    }
    kinds = {30: "avatar_frame", 50: "prep_skin", 80: "sticker"}
    for lv, ids in expected.items():
        rewards = cfg.cells[(lv, "free")]
        assert {r.item_id for r in rewards if r.type == "item"} == ids, lv
        for content_id in ids:
            item = shop.content_item(content_id)
            assert item is not None and item.kind == kinds[lv], content_id
            assert shop.requires_entitlement(content_id), content_id
            assert not item.enabled, "%s 是通行证奖励，不在商城卖" % content_id


@pytest.mark.parametrize("bad,fragment", [
    ({"type": "item", "item_id": "unit:human_king"}, "影响胜负"),
    ({"type": "item", "item_id": "human"}, "影响胜负"),
    ({"type": "item", "item_id": "no_such_thing"}, "不在 data/shop.json"),
    ({"type": "gems", "amount": 1}, "不认识的奖励类型"),
    ({"type": "coin", "amount": 0}, "coin"),
    ({"type": "trial", "target": "dark", "days": 2}, "体验卡天数"),
    ({"type": "trial", "target": "sticker_002", "days": 1}, "体验卡目标"),
])
def test_bad_reward_rejects_the_whole_file(bad, fragment):
    data = _config()
    data["seasons"]["1"]["levels"].append({"level": 4, "vip": [bad]})
    with pytest.raises(season_pass.PassUnavailable) as exc:
        season_pass.parse(data)
    assert fragment in str(exc.value)


def test_overflow_cannot_hold_cosmetics():
    data = _config(overflow_reward=[{"type": "item", "item_id": "sticker_002"}])
    with pytest.raises(season_pass.PassUnavailable, match="满级宝箱"):
        season_pass.parse(data)


@pytest.mark.parametrize("levels,fragment", [
    ([{"level": 1, "free": [{"type": "coin", "amount": 1}]}] * 2, "写了两次"),
    ([{"level": 6, "free": [{"type": "coin", "amount": 1}]}], "level"),
    ([{"level": 1, "premium": [{"type": "coin", "amount": 1}]}], "不认识的键"),
    # 2026-12-01 一格上限 4 → 5（第 1 季 Lv80 放一整套 5 个珊瑚表情）。
    ([{"level": 1, "free": [{"type": "coin", "amount": 1}] * 6}], "1 到 5 样"),
    ([{"level": 1, "free": []}], "1 到 5 样"),
])
def test_bad_level_entries_are_rejected(levels, fragment):
    with pytest.raises(season_pass.PassUnavailable, match=fragment):
        season_pass.parse(_config(levels=levels))


def test_missing_config_file_is_unavailable_not_empty(monkeypatch, tmp_path):
    monkeypatch.setattr(season_pass, "_CONFIG_PATH", tmp_path / "nope.json")
    monkeypatch.setattr(season_pass, "_cache", None)
    with pytest.raises(season_pass.PassUnavailable, match="update.sh"):
        season_pass.season_config(1)


# --- 纯函数 -------------------------------------------------------------------


def test_level_math(small):
    assert [season_pass.level_for(x, small) for x in (0, 99, 100, 399, 400, 10_000)] == [1, 1, 2, 4, 5, 5]
    assert small.xp_to_max == 400
    assert [season_pass.overflow_earned(x, small) for x in (399, 400, 499, 500, 750)] == [0, 0, 0, 1, 3]


@pytest.mark.parametrize("rounds,ai,afk", [(20, 10, False), (20, 11, True), (13, 0, False), (1, 1, True)])
def test_afk_line_is_more_than_half(rounds, ai, afk):
    assert season_pass.is_afk(rounds, ai) is afk


def test_claimable_cells_respect_level_tier_and_claimed(small):
    assert season_pass.claimable_cells(small, 3, 0, set()) == [(1, "free"), (2, "free")]
    assert season_pass.claimable_cells(small, 3, 1, set()) == [(1, "free"), (1, "vip"), (2, "free"), (3, "vip")]
    assert season_pass.claimable_cells(small, 3, 1, {(1, "vip"), (2, "free")}) == [(1, "free"), (3, "vip")]


# --- 对局经验 -------------------------------------------------------------------


@pytest.fixture
def anyio_backend():
    return "asyncio"


@pytest.mark.anyio
async def test_match_adds_the_same_xp_as_the_account(small):
    conn = FakeConn()
    gained = await season_pass.award_match(conn, PLAYER, "ranked", 20, "win", 0)
    assert gained == progression.xp_for_match("ranked", 20, "win") == 170
    assert conn.pass_row["xp"] == 170


@pytest.mark.anyio
@pytest.mark.parametrize("mode,ai", [("custom", 0), ("ranked", 11)])
async def test_custom_rooms_and_afk_seats_get_nothing(small, mode, ai):
    conn = FakeConn()
    assert await season_pass.award_match(conn, PLAYER, mode, 20, "win", ai) == 0
    assert conn.writes == []


@pytest.mark.anyio
async def test_no_current_season_or_no_config_gets_nothing(small):
    assert await season_pass.award_match(FakeConn(season=None), PLAYER, "ranked", 20, "win", 0) == 0
    assert await season_pass.award_match(FakeConn(season=2), PLAYER, "ranked", 20, "win", 0) == 0


@pytest.mark.anyio
async def test_a_failure_never_escapes_into_the_battle_report(monkeypatch, small):
    conn = FakeConn()

    async def boom(*_args):
        raise RuntimeError("表不在")

    monkeypatch.setattr(conn, "execute", boom)
    assert await season_pass.award_match(conn, PLAYER, "casual", 20, "win", 0) == 0


@pytest.mark.anyio
async def test_ranked_settle_passes_ai_rounds_through(monkeypatch):
    seen = []

    async def fake_award(conn, player_id, mode, rounds, result, ai_rounds):
        seen.append((mode, rounds, result, ai_rounds))
        return 0

    async def nothing(*_args, **_kwargs):
        return None

    monkeypatch.setattr(ranked.season_pass, "award_match", fake_award)
    monkeypatch.setattr(ranked.progression, "award_match", nothing)
    monkeypatch.setattr(ranked, "_known_players", lambda conn, ids: _async(set(ids)))
    monkeypatch.setattr(ranked, "_settle_casual", nothing)
    monkeypatch.setattr(ranked, "_settle_credit", nothing)
    report = {"match_uid": "b" * 32, "mode": "casual", "outcome": "team_a", "rounds": 18, "end_reason": "",
              "seats": [{"slot": 0, "team": 0, "player_id": PLAYER, "online_at_end": True,
                         "was_ai": True, "ai_rounds": 7}]}
    await ranked.settle(FakeConn(), report)
    assert seen == [("casual", 18, "win", 7)]


async def _async(value):
    return value


# --- 领取 ---------------------------------------------------------------------


def test_claim_all_free_track_grants_coins_and_records_each_cell(monkeypatch, small):
    conn = _wire(monkeypatch, FakeConn(xp=150))  # 第 2 级，没 VIP
    result = asyncio.run(season_pass.claim(PLAYER))
    assert result["cells"] == [{"level": 1, "track": "free"}, {"level": 2, "track": "free"}]
    assert result["coin"] == 30 and result["diamond"] == 0
    assert conn.claims == {(1, "free"), (2, "free")}
    # 金币合成一笔流水（一次 update + 一条 ledger），不是一格一笔。
    assert conn.count("update player_wallets") == 1
    assert conn.count("insert into wallet_ledger") == 1
    ledger = [a for s, a in conn.writes if s.startswith("insert into wallet_ledger")][0]
    assert ledger[4] == "season_pass"


def test_second_claim_all_finds_nothing_and_grants_nothing(monkeypatch, small):
    conn = _wire(monkeypatch, FakeConn(xp=150, claims={(1, "free"), (2, "free")}))
    with pytest.raises(season_pass.PassRejected) as exc:
        asyncio.run(season_pass.claim(PLAYER))
    assert exc.value.code == "pass_nothing"
    assert conn.count("update player_wallets") == 0 and conn.count("insert into season_pass_claims") == 0


def test_late_vip_can_claim_every_vip_cell_already_reached(monkeypatch, small):
    conn = _wire(monkeypatch, FakeConn(xp=250, tier=1, claims={(1, "free"), (2, "free")}))
    result = asyncio.run(season_pass.claim(PLAYER))
    assert result["cells"] == [{"level": 1, "track": "vip"}, {"level": 3, "track": "vip"}]
    assert result["diamond"] == 5
    assert "sticker_002" in conn.owned
    # 钻石进赠送列，不进付费列。
    assert conn.wallet["diamond_free"] == 5 and conn.wallet["diamond_paid"] == 0


@pytest.mark.parametrize("kwargs,code", [
    ({"level": 3, "track": "vip"}, "pass_locked"),      # 没 VIP
    ({"level": 5, "track": "free"}, "pass_locked"),     # 等级没到
    ({"level": 1, "track": "free"}, "pass_claimed"),    # 领过了
    ({"level": 4, "track": "free"}, "pass_nothing"),    # 那一格没东西
])
def test_single_cell_refusals_grant_nothing(monkeypatch, small, kwargs, code):
    conn = _wire(monkeypatch, FakeConn(xp=250, claims={(1, "free")}))
    with pytest.raises(season_pass.PassRejected) as exc:
        asyncio.run(season_pass.claim(PLAYER, **kwargs))
    assert exc.value.code == code
    assert conn.count("update player_wallets") == 0 and conn.count("insert into season_pass_claims") == 0


def test_bad_track_is_rejected_before_touching_the_database(monkeypatch, small):
    conn = _wire(monkeypatch, FakeConn(xp=250))
    with pytest.raises(season_pass.PassRejected) as exc:
        asyncio.run(season_pass.claim(PLAYER, level=1, track="gold"))
    assert exc.value.code == "pass_bad_track" and conn.writes == []


def test_owned_cosmetic_is_not_regranted(monkeypatch, small):
    conn = _wire(monkeypatch, FakeConn(xp=250, tier=1, owned={"sticker_002"}))
    asyncio.run(season_pass.claim(PLAYER, level=3, track="vip"))
    # 不重发：重发会把原来那一行的来源 / 订单号改成通行证。
    assert conn.count("insert into player_entitlements") == 0
    assert (3, "vip") in conn.claims


def test_trial_reward_goes_into_the_bag(monkeypatch, small):
    conn = _wire(monkeypatch, FakeConn(xp=400, claims={(1, "free"), (2, "free")}))
    asyncio.run(season_pass.claim(PLAYER, level=5, track="free"))
    ops = [a for s, a in conn.writes if s.startswith("insert into trial_card_ops")]
    assert len(ops) == 1 and ops[0][3:6] == (season_pass.TRIAL_KIND, "dark", 1)


def test_overflow_boxes_are_counted_and_not_paid_twice(monkeypatch, small):
    conn = _wire(monkeypatch, FakeConn(xp=730, overflow=1, claims={
        (1, "free"), (2, "free"), (5, "free")}))
    result = asyncio.run(season_pass.claim(PLAYER, overflow=True))
    # 400 到满级，多出 330 = 3 个宝箱，已领 1 个，这次 2 个。
    assert result["overflow_boxes"] == 2 and result["coin"] == 100
    assert conn.pass_row["overflow_claimed"] == 3
    with pytest.raises(season_pass.PassRejected):
        asyncio.run(season_pass.claim(PLAYER, overflow=True))


def test_inactive_season_refuses(monkeypatch, small):
    _wire(monkeypatch, FakeConn(season=None))
    with pytest.raises(season_pass.PassRejected) as exc:
        asyncio.run(season_pass.claim(PLAYER))
    assert exc.value.code == "pass_inactive"


def test_claim_locks_wallet_before_the_pass_row(monkeypatch, small):
    """加锁顺序钱包 → 通行证行，和对局结算同一个顺序（不死锁）。"""
    conn = _wire(monkeypatch, FakeConn(xp=150))
    order = []
    real_fetchrow = conn.fetchrow

    async def spy(sql, *args):
        if "for update" in sql:
            order.append("wallet" if "player_wallets" in sql else "pass")
        return await real_fetchrow(sql, *args)

    monkeypatch.setattr(conn, "fetchrow", spy)
    asyncio.run(season_pass.claim(PLAYER))
    assert order[:2] == ["wallet", "pass"]


def test_state_lists_rewards_with_names_and_claimed(monkeypatch, small):
    _wire(monkeypatch, FakeConn(xp=250, tier=1, claims={(1, "free")}))
    state = asyncio.run(season_pass.state(PLAYER))
    assert state["active"] and state["level"] == 3 and state["level_progress"] == 50
    assert state["vip_for_sale"] is False
    assert isinstance(state["ends_in_sec"], int) and state["ends_in_sec"] >= 0
    assert state["claimed"] == {"free": [1], "vip": []}
    assert state["claimable"] == 3  # 1 vip, 2 free, 3 vip
    lv3 = [lv for lv in state["levels"] if lv["level"] == 3][0]
    assert lv3["vip"][0]["kind"] == "sticker" and lv3["free"] == []


def test_state_without_a_pass_this_season_is_inactive(monkeypatch, small):
    _wire(monkeypatch, FakeConn(season=7))
    assert asyncio.run(season_pass.state(PLAYER)) == {"active": False}


# --- VIP / 豪华 ---------------------------------------------------------------


@pytest.mark.anyio
async def test_deluxe_adds_bonus_levels_once(small):
    conn = FakeConn(xp=30)
    result = await season_pass.set_tier(conn, PLAYER, 2, "gm", "admin#1", season=1)
    assert result == {"season": 1, "tier": 2, "bonus_xp": 200}
    assert conn.pass_row["xp"] == 230
    with pytest.raises(season_pass.PassRejected) as exc:
        await season_pass.set_tier(conn, PLAYER, 2, "gm", "admin#2")
    assert exc.value.code == "pass_tier_owned"


@pytest.mark.anyio
async def test_vip_then_deluxe_upgrade_gets_the_bonus(small):
    conn = FakeConn(xp=0)
    assert (await season_pass.set_tier(conn, PLAYER, 1, "gm", "a"))["bonus_xp"] == 0
    assert (await season_pass.set_tier(conn, PLAYER, 2, "gm", "b"))["bonus_xp"] == 200
    with pytest.raises(season_pass.PassRejected):
        await season_pass.set_tier(conn, PLAYER, 1, "gm", "c")  # 只升不降


@pytest.mark.anyio
async def test_request_from_last_season_is_not_applied_to_this_one(small):
    conn = FakeConn(xp=0)
    with pytest.raises(season_pass.PassRejected) as exc:
        await season_pass.set_tier(conn, PLAYER, 1, "gm", "admin#9", season=0)
    assert exc.value.code == "pass_season_changed"
    assert conn.count("update player_season_pass set tier") == 0


# --- 赛季结束补发 ---------------------------------------------------------------


class SweepConn(FakeConn):
    def __init__(self, **kwargs):
        super().__init__(**kwargs)
        self.settled: dict[int, dict] = {}

    async def fetch(self, sql, *args):
        if "left join season_pass_settlements" in sql:
            return [{"season": 1, "title_zh": "", "title_en": ""}] if not self.settled.get(1, {}).get("done") else []
        if "select player_id from player_season_pass" in sql:
            return [{"player_id": PLAYER}]
        return await super().fetch(sql, *args)

    async def execute(self, sql, *args):
        flat = " ".join(sql.split())
        if flat.startswith("update season_pass_settlements"):
            self.settled[1] = {"done": not args[2], "players": args[1]}
        return await super().execute(sql, *args)


def test_season_end_delivers_unclaimed_and_mails_once(monkeypatch, small):
    conn = _wire(monkeypatch, SweepConn(xp=250, tier=1, claims={(1, "free")}))
    assert asyncio.run(season_pass.settle_ended()) == 1
    assert conn.claims == {(1, "free"), (1, "vip"), (2, "free"), (3, "vip")}
    autos = [a for s, a in conn.writes if s.startswith("insert into season_pass_claims")]
    assert all(a[4] is True for a in autos)
    assert conn.count("insert into mails") == 1
    assert conn.settled[1] == {"done": True, "players": 1}
    # 再跑一轮：已标完成，什么都不发。
    assert asyncio.run(season_pass.settle_ended()) == 0
    assert conn.count("insert into mails") == 1


def test_season_end_with_nothing_left_sends_no_mail(monkeypatch, small):
    conn = _wire(monkeypatch, SweepConn(xp=50, claims={(1, "free")}))
    assert asyncio.run(season_pass.settle_ended()) == 0
    assert conn.count("insert into mails") == 0 and conn.settled[1]["done"] is True


def test_season_end_failure_keeps_the_season_open_for_retry(monkeypatch, small):
    conn = _wire(monkeypatch, SweepConn(xp=250))

    async def boom(*_args):
        raise RuntimeError("钱包表锁超时")

    monkeypatch.setattr(season_pass, "_sweep_player", boom)
    asyncio.run(season_pass.settle_ended())
    assert conn.settled[1]["done"] is False


# --- 部署与结构 -----------------------------------------------------------------


def test_wiring_that_fails_silently_if_forgotten():
    assert "season_pass" in shop.SOURCES
    update_sh = (REPO / "deploy" / "update.sh").read_text(encoding="utf-8")
    assert "season_pass.json" in update_sh
    labels = [label for label, *_ in schema_check._PROBES]
    assert any("season_pass" in label for label in labels)
    prepared = [label for label, _ in schema_check._PREPARED]
    assert "season_pass._ADD_XP" in prepared


def test_migration_keys_and_constraints():
    assert "primary key (player_id, season, level, track)" in SQL_049
    assert "primary key (player_id, season)" in SQL_049
    assert "'season_pass'" in SQL_049 and "'redeem_code'" in SQL_049  # 放宽约束不能丢掉旧值
    assert "tier between 0 and 2" in SQL_049


def test_seasons_loop_also_runs_the_pass_sweep():
    src = (REPO / "backend" / "app" / "seasons.py").read_text(encoding="utf-8")
    assert "season_pass.settle_ended()" in src


def test_config_copy_is_untouched_by_parse():
    before = copy.deepcopy(REAL)
    season_pass.parse(REAL)
    assert REAL == before


# --- 真钱买 VIP / 豪华 / 升级（第十一节）----------------------------------------------
#
# 小配置：5 级、每级 100 经验、豪华送 2 级（200 经验）、赛季还有 30 天、最后 48 小时停卖。


@pytest.fixture
def at_now(monkeypatch):
    monkeypatch.setattr(season_pass, "_now", lambda: NOW)


@pytest.mark.parametrize("tier,kind,code", [
    (0, "vip", None), (0, "deluxe", None), (0, "upgrade", "pass_need_vip"),
    (1, "vip", "pass_tier_owned"), (1, "deluxe", "pass_use_upgrade"), (1, "upgrade", None),
    (2, "vip", "pass_tier_owned"), (2, "deluxe", "pass_tier_owned"), (2, "upgrade", "pass_tier_owned"),
])
def test_who_can_order_what(small, at_now, tier, kind, code):
    """建单时严：已经是 VIP 的人只能买「升级」，不让多花钱买整份豪华。"""
    conn = FakeConn(xp=0, tier=tier)
    if code is None:
        assert asyncio.run(season_pass.check_purchase(conn, PLAYER, kind)) == 1
    else:
        with pytest.raises(season_pass.PassRejected) as exc:
            asyncio.run(season_pass.check_purchase(conn, PLAYER, kind))
        assert exc.value.code == code


def test_no_sales_in_the_last_two_days_or_without_a_season(small, monkeypatch):
    conn = FakeConn(xp=0)
    monkeypatch.setattr(season_pass, "_now", lambda: conn.season_row["ends_at"] - dt.timedelta(hours=47))
    with pytest.raises(season_pass.PassRejected) as exc:
        asyncio.run(season_pass.check_purchase(conn, PLAYER, "vip"))
    assert exc.value.code == "pass_sale_closed"
    offers = asyncio.run(season_pass.offers(conn, PLAYER))
    assert offers["on_sale"] is False and offers["kinds"] == [] and "48" in offers["reason"]
    with pytest.raises(season_pass.PassRejected) as exc:
        asyncio.run(season_pass.check_purchase(FakeConn(season=None), PLAYER, "vip"))
    assert exc.value.code == "pass_inactive"


def test_offers_list_what_this_player_can_buy(small, at_now):
    assert asyncio.run(season_pass.offers(FakeConn(xp=0), PLAYER))["kinds"] == ["vip", "deluxe"]
    assert asyncio.run(season_pass.offers(FakeConn(xp=0, tier=1), PLAYER))["kinds"] == ["upgrade"]
    deluxe = asyncio.run(season_pass.offers(FakeConn(xp=0, tier=2), PLAYER))
    assert deluxe["kinds"] == [] and deluxe["reason"]


@pytest.mark.parametrize("tier,kind,expected", [
    (0, "vip", (0, 1, 0)),
    (0, "deluxe", (0, 2, 200)),
    (1, "upgrade", (1, 2, 200)),
    (1, "deluxe", (1, 2, 200)),     # 入账时宽：钱已经付了，豪华照开
    (0, "upgrade", None),           # 没 VIP 的「升级」不能变成便宜的豪华
    (1, "vip", None),
    (2, "deluxe", None),
])
def test_apply_purchase(small, tier, kind, expected):
    conn = FakeConn(xp=50, tier=tier)
    granted = asyncio.run(season_pass.apply_purchase(conn, PLAYER, kind, 1, "iap#7"))
    if expected is None:
        assert granted is None
        assert conn.pass_row["tier"] == tier and conn.pass_row["xp"] == 50, "开不成时什么都不改"
    else:
        assert (granted.before, granted.after, granted.bonus_xp) == expected
        assert conn.pass_row["tier"] == expected[1] and conn.pass_row["xp"] == 50 + expected[2]
        tier_write = [a for sql, a in conn.writes if sql.startswith("update player_season_pass set tier")]
        assert tier_write[-1][3:5] == ("iap", "iap#7")


def test_apply_purchase_for_last_season_gives_nothing(small):
    conn = FakeConn(xp=0)
    assert asyncio.run(season_pass.apply_purchase(conn, PLAYER, "vip", 0, "iap#1")) is None
    assert asyncio.run(season_pass.apply_purchase(FakeConn(season=None), PLAYER, "vip", 1, "iap#1")) is None


def test_refunding_vip_takes_back_vip_track_rewards(small):
    """VIP 退款：档位回 0；VIP 轨领过的钻石、外观收回，领取记录删掉；免费轨不动。"""
    conn = FakeConn(xp=250, tier=1, claims=[(1, "free"), (1, "vip"), (2, "free"), (3, "vip")])
    conn.owned.add("sticker_002")
    conn.granted.add("sticker_002")
    conn.wallet.update(coin=100, diamond_free=3, diamond_paid=10)
    out = asyncio.run(season_pass.revoke_purchase(conn, PLAYER, 1, 0, 0, "refund test"))
    assert conn.pass_row["tier"] == 0 and conn.pass_row["xp"] == 250
    assert conn.claims == {(1, "free"), (2, "free")}
    assert conn.wallet == {"diamond_paid": 8, "diamond_free": 0, "coin": 100, "diamond_debt": 0}, \
        "钻石先扣赠送再扣付费；金币是免费轨的，不动"
    assert "sticker_002" not in conn.owned and out["items"] == 1 and out["cells"] == 2


def test_refunding_deluxe_removes_bonus_levels_and_what_they_unlocked(small):
    """豪华退款：送的 2 级经验减回去；退回后够不着的格子（含免费轨）一起收回；钻石不够记欠账。"""
    conn = FakeConn(xp=450, tier=2, claims=[(1, "free"), (1, "vip"), (2, "free"), (5, "free"), (5, "vip")])
    conn.wallet.update(coin=15, diamond_free=4)
    out = asyncio.run(season_pass.revoke_purchase(conn, PLAYER, 1, 0, 200, "refund test"))
    assert conn.pass_row["tier"] == 0 and conn.pass_row["xp"] == 250  # 第 3 级
    assert conn.claims == {(1, "free"), (2, "free")}
    # 收回：第 1 级 VIP 5 钻 + 第 5 级 VIP 7 钻 = 12 钻（只有 4 → 欠 8）；第 5 级免费轨的体验卡。
    assert conn.wallet == {"diamond_paid": 0, "diamond_free": 0, "coin": 15, "diamond_debt": 8}
    assert out["trials"] == 1 and out["debt"] == 8


def test_refunding_an_upgrade_goes_back_to_vip(small):
    conn = FakeConn(xp=450, tier=2, claims=[(1, "vip"), (5, "vip")])
    conn.wallet.update(diamond_free=100)
    asyncio.run(season_pass.revoke_purchase(conn, PLAYER, 1, 1, 200, "refund test"))
    assert conn.pass_row["tier"] == 1 and conn.pass_row["xp"] == 250
    assert conn.claims == {(1, "vip")}, "还是 VIP：第 1 级的 VIP 格留着，第 5 级够不着了收回"
    assert conn.wallet["diamond_free"] == 93


def test_refund_takes_back_extra_max_level_chests_coin_down_to_zero(small):
    # 满级后多了 3 个宝箱的经验、领了 3 个；退掉豪华的 200 经验后只该有 1 个。
    conn = FakeConn(xp=400 + 300, tier=2, overflow=3)
    conn.wallet.update(coin=60)
    out = asyncio.run(season_pass.revoke_purchase(conn, PLAYER, 1, 0, 200, "refund test"))
    assert conn.pass_row["overflow_claimed"] == 1 and out["boxes"] == 2
    assert conn.wallet["coin"] == 0, "金币扣到 0 为止，不记欠账"


def test_refund_never_takes_a_cosmetic_the_player_owned_before(small):
    conn = FakeConn(xp=250, tier=1, claims=[(3, "vip")], owned=["sticker_002"])  # 本来就有，没重发
    asyncio.run(season_pass.revoke_purchase(conn, PLAYER, 1, 0, 0, "refund test"))
    assert "sticker_002" in conn.owned


# --- 钻石买等级（第十二节）--------------------------------------------------------


def _buy(conn, levels, expect):
    return asyncio.run(season_pass.buy_levels(PLAYER, levels, expect))


def test_buy_levels_charges_free_diamonds_first_and_adds_whole_levels(monkeypatch, small):
    conn = _wire(monkeypatch, FakeConn(xp=30))
    conn.wallet.update(diamond_free=20, diamond_paid=100)
    result = _buy(conn, 2, 1)
    assert result["cost"] == 50 and result["diamond"] == 70
    assert conn.wallet["diamond_free"] == 0 and conn.wallet["diamond_paid"] == 70
    assert conn.pass_row["xp"] == 230 and conn.pass_row["levels_bought"] == 2, "这一级攒的 30 经验保留"
    assert result["state"]["level"] == 3 and result["state"]["level_buy"]["left"] == 1


def test_buy_levels_refuses_a_stale_level_so_retries_do_not_double_buy(monkeypatch, small):
    conn = _wire(monkeypatch, FakeConn(xp=130))
    conn.wallet.update(diamond_paid=500)
    with pytest.raises(season_pass.PassRejected) as exc:
        _buy(conn, 1, 1)
    assert exc.value.code == "pass_level_changed"
    assert conn.wallet["diamond_paid"] == 500 and conn.pass_row["xp"] == 130


@pytest.mark.parametrize("xp,bought,levels,code", [
    (0, 3, 1, "pass_buy_limit"),     # 每季上限（小配置 3 级）买满了
    (0, 1, 3, "pass_buy_limit"),     # 只剩 2 级额度
    (300, 0, 2, "pass_buy_limit"),   # 第 4 级：离满级只差 1 级
    (400, 0, 1, "pass_buy_limit"),   # 已经满级
    (0, 0, 2, "pass_no_diamond"),    # 要 50，只有 40
])
def test_buy_levels_limits(monkeypatch, small, xp, bought, levels, code):
    conn = _wire(monkeypatch, FakeConn(xp=xp))
    conn.pass_row["levels_bought"] = bought
    conn.wallet.update(diamond_free=40)
    with pytest.raises(season_pass.PassRejected) as exc:
        _buy(conn, levels, season_pass.level_for(xp, small))
    assert exc.value.code == code
    assert conn.wallet["diamond_free"] == 40, "拒了就一钻不扣"


def test_buy_levels_in_debt_is_refused(monkeypatch, small):
    conn = _wire(monkeypatch, FakeConn(xp=0))
    conn.wallet.update(diamond_debt=10)
    with pytest.raises(season_pass.PassRejected) as exc:
        _buy(conn, 1, 1)
    assert exc.value.code == "pass_no_diamond"


def test_buy_room():
    cfg = season_pass.parse(REAL)[1]
    assert season_pass.buy_room(cfg, 1, 0) == 50
    assert season_pass.buy_room(cfg, 80, 0) == 20, "离满级只差 20 级"
    assert season_pass.buy_room(cfg, 10, 45) == 5
    assert season_pass.buy_room(cfg, 100, 0) == 0


def test_real_prices_line_up_and_buying_levels_never_pays_back_more_than_it_costs():
    """第十二节：买等级不能比豪华送的等级便宜（不然有人先买 VIP 再买等级，比买豪华省钱）；
    买一级平均拿回的钻石远少于花的。"""
    from app import iap
    cfg = season_pass.parse(REAL)[1]
    items = {p.pass_kind: p for p in iap.catalog().values() if p.pass_kind}
    assert set(items) == {"vip", "deluxe", "upgrade"}
    assert items["vip"].diamond + items["upgrade"].diamond == items["deluxe"].diamond
    per_level = (items["deluxe"].diamond - items["vip"].diamond) / cfg.deluxe_bonus_levels
    assert cfg.level_price >= per_level, "买等级每级 %d 钻，比豪华送的每级 %.1f 钻还便宜" % (cfg.level_price, per_level)
    assert cfg.max_bought == 50, "2026-12-01 用户定：每季最多买 50 级"
    diamonds = sum(r.amount for rs in cfg.cells.values() for r in rs if r.type == "diamond")
    assert diamonds / (cfg.max_level - 1) < cfg.level_price / 4


def test_state_tells_the_client_about_sales_and_level_buying(monkeypatch, small, at_now):
    from app import iap
    product = iap.Product("season_pass_vip", 101, 420, 0, True, {"MYR": 4200}, "vip")
    monkeypatch.setattr(iap, "catalog", lambda: {product.id: product})
    _wire(monkeypatch, FakeConn(xp=130))
    state = asyncio.run(season_pass.state(PLAYER))
    assert state["vip_for_sale"] is True
    assert state["level_buy"] == {"price": 25, "cap": 3, "left": 3}
    monkeypatch.setattr(iap, "catalog", lambda: {product.id: dataclasses.replace(product, enabled=False)})
    assert asyncio.run(season_pass.state(PLAYER))["vip_for_sale"] is False, "商品没上架就还是「即将开放」"


def test_purchase_wiring():
    assert "season_pass_level" in shop.SOURCES
    prepared = [label for label, _ in schema_check._PREPARED]
    assert "season_pass._BUY_LEVELS" in prepared and "iap.LOCK_ORDER" in prepared
    sql = (REPO / "database" / "051_season_pass_purchase.sql").read_text(encoding="utf-8")
    assert "add column if not exists pass_season" in sql and "levels_bought" in sql
    assert "﻿" not in sql
