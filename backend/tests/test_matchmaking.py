"""匹配队列（`docs/排位系统设计.md` 第五节）。第 4a 步：账号服务器这一半。

不连数据库、不连 WebSocket：发送口用一个记录消息的假函数，时钟用一个能手推的假时钟。
验的是**状态机**，不是网络。

最重要的几组，失败时都**不报错**：

  1. 解散一桌时，没拒绝的那几个必须回**队首**且不受罚。做成「回队尾」或者
     「一起踢出去」都不会报错 —— 只是拿别人的锅罚他们，而且只有等真玩家
     排到第二次才会有人发现。
  2. 断线宽限内的人还占着位次，但**不许被凑进一桌**。凑进去的结果一定是
     确认超时、整桌解散，白白让另外五个人等 30 秒。
  3. 两个模式的人不能互相匹配。混了的话排位和休闲会打进同一局。
  4. 名片加字段**不许升 CARD_VERSION**。升了等于旧战斗服务器拒掉所有新名片。
  5. 分配有 TTL。没 TTL 的话，一个匹配到了却再也没上线的人，下次登录会被
     塞进一局早就打完的对局。

跑：
    backend\\.venv\\Scripts\\python.exe -m pytest backend/tests/test_matchmaking.py -q -p no:cacheprovider
"""

from __future__ import annotations

import asyncio
import pathlib
import re
import uuid
from dataclasses import dataclass

import pytest
from fastapi.testclient import TestClient

from app import db, loadout, matchmaking, players, stickers
from app import service_control
_REAL_SERVICE_READ = service_control.read
from app.config import get_settings
from app.jwt_verify import Claims, TokenError
from app.main import app
from app.routes import loadout as loadout_routes
from app.routes import matchmaking as match_routes
from app.routes import me as me_routes

REPO = pathlib.Path(__file__).resolve().parents[2]
SQL_013 = (REPO / "database" / "013_match_history.sql").read_text(encoding="utf-8")
CARD_GD = (REPO / "scripts" / "multiplayer" / "BattleCard.gd").read_text(encoding="utf-8")


class _Clock:
    """手推的单调时钟。真 sleep 会让「确认超时」那组跑 30 秒。"""

    def __init__(self) -> None:
        self.t = 1000.0

    def __call__(self) -> float:
        return self.t

    def advance(self, seconds: float) -> None:
        self.t += seconds


class _Recorder:
    def __init__(self) -> None:
        self.sent: list[tuple[uuid.UUID, dict]] = []

    async def __call__(self, player_id: uuid.UUID, payload: dict) -> int:
        self.sent.append((player_id, payload))
        return 1

    def states_for(self, player_id: uuid.UUID) -> list[str]:
        return [str(p.get("state", "")) for pid, p in self.sent if pid == player_id]

    def last_for(self, player_id: uuid.UUID) -> dict:
        for pid, payload in reversed(self.sent):
            if pid == player_id:
                return payload
        return {}

    def clear(self) -> None:
        self.sent.clear()


@pytest.fixture
def anyio_backend():
    return "asyncio"


@pytest.fixture
def mm():
    clock = _Clock()
    recorder = _Recorder()
    maker = matchmaking.Matchmaker(recorder, now=clock)
    return maker, recorder, clock


def _players(count: int) -> list[uuid.UUID]:
    # 固定 uuid，失败信息才读得懂（assign_teams 会按 bytes 排序）。
    return [uuid.UUID(int=i + 1) for i in range(count)]


def _fill(maker, players, mode=matchmaking.CASUAL) -> None:
    for pid in players:
        maker.join(pid, mode)


async def _drain_background() -> None:
    """把 `_spawn` 排出去的推送任务跑完。

    同步路径（接口、断线回调）的推送走 `Matchmaker._push` -> `_spawn`，落在事件
    循环里。**`await asyncio.sleep(0)` 不够** —— 那只让出一次，而 `_send_all` 里面
    还有一层 `asyncio.gather`，断言会在它完成之前就跑，表现是「推送没发」的假阴性。
    次数设上界，免得哪天真卡住了就把测试挂在这儿。
    """
    for _ in range(20):
        pending = list(matchmaking._background)
        if not pending:
            return
        await asyncio.gather(*pending)


# --- 凑人 ---------------------------------------------------------------------


@pytest.mark.anyio
async def test_five_players_do_not_form_a_match(mm) -> None:
    maker, rec, _ = mm
    players = _players(5)
    _fill(maker, players)
    await maker.tick()
    assert all(maker.state_of(p)["state"] == "queued" for p in players)


@pytest.mark.anyio
async def test_six_players_form_a_match(mm) -> None:
    maker, rec, _ = mm
    players = _players(6)
    _fill(maker, players)
    await maker.tick()
    for p in players:
        assert maker.state_of(p)["state"] == "found"
        assert "found" in rec.states_for(p)
    # 队列空了，不该有人还排着
    assert maker.queue_size(matchmaking.CASUAL) == 0


@pytest.mark.anyio
async def test_twelve_players_form_two_matches(mm) -> None:
    maker, _, _ = mm
    players = _players(12)
    _fill(maker, players)
    await maker.tick()
    uids = {maker.state_of(p)["match_uid"] for p in players}
    assert len(uids) == 2, "一轮 tick 应该能凑出两桌"


@pytest.mark.anyio
async def test_modes_do_not_mix(mm) -> None:
    """🔴 两个模式的人混进同一局 = 排位和休闲打到一起。"""
    maker, _, _ = mm
    casual = _players(3)
    ranked = [uuid.UUID(int=100 + i) for i in range(3)]
    _fill(maker, casual, matchmaking.CASUAL)
    _fill(maker, ranked, matchmaking.RANKED)
    await maker.tick()
    assert all(maker.state_of(p)["state"] == "queued" for p in casual + ranked)


def test_switching_mode_leaves_the_other_queue(mm) -> None:
    maker, _, _ = mm
    p = _players(1)[0]
    maker.join(p, matchmaking.CASUAL)
    maker.join(p, matchmaking.RANKED)
    assert maker.queue_size(matchmaking.CASUAL) == 0
    assert maker.queue_size(matchmaking.RANKED) == 1


def test_rejoining_does_not_move_position(mm) -> None:
    """断线重连会重发一次 join。重排到队尾等于惩罚掉线。"""
    maker, _, _ = mm
    players = _players(3)
    _fill(maker, players)
    before = maker.position_of(players[0], matchmaking.CASUAL)
    maker.join(players[0], matchmaking.CASUAL)
    assert maker.position_of(players[0], matchmaking.CASUAL) == before == 1


# --- 确认 ---------------------------------------------------------------------


@pytest.mark.anyio
async def test_all_six_must_accept(mm) -> None:
    maker, _, _ = mm
    players = _players(6)
    _fill(maker, players)
    await maker.tick()
    for p in players[:5]:
        assert maker.accept(p)["state"] == "found"
    assert maker.accept(players[5])["state"] == "ready"
    for p in players:
        assert maker.state_of(p)["state"] == "ready"


@pytest.mark.anyio
async def test_ready_is_pushed_to_all_six(mm) -> None:
    """🔴 全员确认必须**推**给六个人，不能只当成第 6 个人那次 accept 的返回值。

    这条以前不存在，代价不是「另外五个慢 3 秒」，而是**玩家被踢回主界面**：
    `PartyLobby._match_ready` 这个闩只在收到 match/ready 推送时置位，而它管着那个
    7 秒轮询。推送不存在 -> 闩永不落 -> _finalise 刚把队伍房间删掉，轮询就问出
    「我不在房里了」-> back_requested -> 主界面。连战斗服务器那一腿要过 DTLS、
    入座、再等另外五人到齐（上限 90 秒），7 秒轮询几乎总是先到。
    """
    maker, rec, _ = mm
    players = _players(6)
    _fill(maker, players)
    await maker.tick()
    for p in players:
        maker.accept(p)
    await _drain_background()
    for p in players:
        assert "ready" in rec.states_for(p), "没有给 %s 推 ready" % p
    ready = [p for p in (rec.last_for(pid) for pid in players) if p.get("state") == "ready"]
    assert len(ready) == 6
    # 每个人的 team 要是自己的那一份，不是抄同一个值。
    teams = sorted(int(p["team"]) for p in ready)
    assert teams == [0, 0, 0, 1, 1, 1]


@pytest.mark.anyio
async def test_accept_response_says_i_already_accepted(mm) -> None:
    """「按了确定没反应」的根因：found 消息在「还没按」和「按了等别人」时一模一样。

    客户端 _apply() 会用 found 分支整个重画界面（按钮重新可按、文案被盖掉、
    弹窗音效再响一遍），而 3 秒一次的轮询会不停重画 —— 所以不是一闪而过。
    最坏的后果是玩家以为没按到而去点「拒绝」，那会把另外五个人那一桌一起拆掉。
    """
    maker, _, _ = mm
    players = _players(6)
    _fill(maker, players)
    await maker.tick()
    before = maker.state_of(players[0])
    assert before["state"] == "found"
    assert before["accepted"] is False and before["accepted_count"] == 0

    after = maker.accept(players[0])
    assert after["state"] == "found"
    assert after["accepted"] is True, "按了确认，回包却说没按 —— 界面没法和「没按」区分开"
    assert after["accepted_count"] == 1
    assert after["total"] == 6

    # 轮询拿到的必须和 accept 的回包一致：两条路口径不同的话，按完之后下一次
    # 轮询又会把界面打回「没按」的样子。
    polled = maker.state_of(players[0])
    assert polled["accepted"] is True and polled["accepted_count"] == 1

    # 别人确认了，我这边的计数要跟着涨；而「我按了没」仍然只说我自己。
    maker.accept(players[1])
    mine = maker.state_of(players[0])
    assert mine["accepted"] is True and mine["accepted_count"] == 2
    other = maker.state_of(players[2])
    assert other["accepted"] is False and other["accepted_count"] == 2


@pytest.mark.anyio
async def test_accepting_twice_is_not_an_error(mm) -> None:
    """弱网下客户端会重发，玩家也会点两下。"""
    maker, _, _ = mm
    players = _players(6)
    _fill(maker, players)
    await maker.tick()
    assert maker.accept(players[0])["state"] == "found"
    assert maker.accept(players[0])["state"] == "found"
    for p in players[1:]:
        maker.accept(p)
    # 全员确认之后再点一次，要回 ready 而不是 idle
    assert maker.accept(players[0])["state"] == "ready"


@pytest.mark.anyio
async def test_pending_player_cannot_requeue(mm) -> None:
    """已经在一桌里的人重排 = 把自己从那桌摘掉，另外五个陪着超时。"""
    maker, _, _ = mm
    players = _players(6)
    _fill(maker, players)
    await maker.tick()
    assert maker.join(players[0], matchmaking.CASUAL)["state"] == "found"
    assert maker.queue_size(matchmaking.CASUAL) == 0


# --- 解散：这组是最重要的 ---------------------------------------------------------


@pytest.mark.anyio
async def test_decline_sends_the_innocent_back_to_the_front(mm) -> None:
    """🔴 没拒绝的五个人回**队首**，而且不受任何惩罚。

    回队尾 / 一起踢出去都不会报错 —— 只是拿别人的锅罚他们。
    """
    maker, rec, _ = mm
    waiting = _players(3)          # 先在队里排着的三个人
    matched = [uuid.UUID(int=50 + i) for i in range(6)]
    _fill(maker, matched)
    await maker.tick()
    _fill(maker, waiting)          # 这三个是后来的

    rec.clear()
    maker.leave(matched[0])        # 一个人拒绝

    assert maker.state_of(matched[0])["state"] == "idle"
    for p in matched[1:]:
        assert maker.state_of(p)["state"] == "queued"
    # 🔴 回的是队首：五个无辜的人排在后来那三个前面
    positions = [maker.position_of(p, matchmaking.CASUAL) for p in matched[1:]]
    assert sorted(positions) == [1, 2, 3, 4, 5], "没拒绝的人没回到队首：%s" % positions
    assert all(maker.position_of(p, matchmaking.CASUAL) > 5 for p in waiting)


@pytest.mark.anyio
async def test_accept_timeout_dissolves_and_only_blames_the_silent(mm) -> None:
    maker, rec, clock = mm
    players = _players(6)
    _fill(maker, players)
    await maker.tick()
    for p in players[:5]:
        maker.accept(p)

    clock.advance(matchmaking.ACCEPT_TIMEOUT_SEC + 1)
    rec.clear()
    await maker.tick()

    assert maker.state_of(players[5])["state"] == "idle", "没确认的那个应该被移出队列"
    for p in players[:5]:
        assert maker.state_of(p)["state"] == "queued", "确认了的人不该受罚"


@pytest.mark.anyio
async def test_disconnect_while_pending_dissolves_immediately(mm) -> None:
    """待确认阶段断线：当场解散，别让另外五个陪着干等 30 秒。"""
    maker, _, _ = mm
    players = _players(6)
    _fill(maker, players)
    await maker.tick()
    maker.on_disconnect(players[2])
    assert maker.state_of(players[2])["state"] == "idle"
    for p in players[:2] + players[3:]:
        assert maker.state_of(p)["state"] == "queued"


# --- 掉线宽限 -----------------------------------------------------------------


@pytest.mark.anyio
async def test_disconnected_waiter_keeps_position_but_is_not_matched(mm) -> None:
    """🔴 宽限内的人占着位次，但不许被凑进一桌。

    凑进去的结果一定是确认超时、整桌解散 —— 白白让另外五个人等 30 秒。
    """
    maker, _, clock = mm
    players = _players(6)
    _fill(maker, players)
    maker.on_disconnect(players[0])
    await maker.tick()
    # 只剩五个「活着的」，凑不成
    assert maker.state_of(players[1])["state"] == "queued"
    # 位次还在
    assert maker.position_of(players[0], matchmaking.CASUAL) == 1


@pytest.mark.anyio
async def test_disconnected_waiter_is_dropped_after_grace(mm) -> None:
    maker, _, clock = mm
    players = _players(3)
    _fill(maker, players)
    maker.on_disconnect(players[0])
    clock.advance(matchmaking.QUEUE_GRACE_SEC + 1)
    await maker.tick()
    assert maker.position_of(players[0], matchmaking.CASUAL) == 0
    assert maker.queue_size(matchmaking.CASUAL) == 2


@pytest.mark.anyio
async def test_seventh_player_fills_in_for_the_disconnected_one(mm) -> None:
    maker, _, _ = mm
    players = _players(6)
    _fill(maker, players)
    maker.on_disconnect(players[0])
    extra = uuid.UUID(int=77)
    maker.join(extra, matchmaking.CASUAL)
    await maker.tick()
    assert maker.state_of(extra)["state"] == "found"
    assert maker.state_of(players[0])["state"] == "queued", "掉线的人还排着，只是没被选中"


# --- 分配 ---------------------------------------------------------------------


@pytest.mark.anyio
async def test_assignment_expires(mm) -> None:
    """没 TTL 的话，一个匹配到了却再没上线的人，下次登录会被塞进一局早打完的对局。"""
    maker, _, clock = mm
    players = _players(6)
    _fill(maker, players)
    await maker.tick()
    for p in players:
        maker.accept(p)
    assert maker.assignment_for(players[0]) is not None
    clock.advance(matchmaking.ASSIGNMENT_TTL_SEC + 1)
    assert maker.assignment_for(players[0]) is None
    assert maker.state_of(players[0])["state"] == "idle"


@pytest.mark.anyio
async def test_player_with_assignment_cannot_requeue(mm) -> None:
    """拿到分配还没去连的人重排 = 同时出现在两局里。"""
    maker, _, _ = mm
    players = _players(6)
    _fill(maker, players)
    await maker.tick()
    for p in players:
        maker.accept(p)
    assert maker.join(players[0], matchmaking.CASUAL)["state"] == "ready"
    assert maker.queue_size(matchmaking.CASUAL) == 0


@pytest.mark.anyio
async def test_assignment_carries_the_same_match_uid_for_everyone(mm) -> None:
    maker, _, _ = mm
    players = _players(6)
    _fill(maker, players)
    await maker.tick()
    for p in players:
        maker.accept(p)
    uids = {maker.assignment_for(p).match_uid for p in players}
    assert len(uids) == 1, "六个人的会合键必须是同一个，否则会建出多个房间"


# --- 分队 ---------------------------------------------------------------------


def test_teams_are_three_and_three() -> None:
    players = _players(6)
    teams = matchmaking.assign_teams(players, {})
    assert teams.count(0) == 3 and teams.count(1) == 3


def test_snake_draft_splits_strong_and_weak() -> None:
    """🔴 3v3 里一个人的影响是 1/3。「前三对后三」会让强的全在一边。"""
    players = _players(6)
    ratings = {p: (600 - i * 100) for i, p in enumerate(players)}   # 600..100
    teams = matchmaking.assign_teams(players, ratings)
    by_team = [[], []]
    for p, team in zip(players, teams, strict=True):
        by_team[team].append(ratings[p])
    gap = abs(sum(by_team[0]) - sum(by_team[1]))
    assert gap <= 100, "两队分差 %d，蛇形分队没起作用：%s" % (gap, by_team)


def test_match_uid_matches_the_sql_constraint() -> None:
    """会合键最后会成为 match_records.match_uid（第 4b 步）。格式对不上 = 入库那一刻 500。"""
    pattern = re.search(r"match_uid_format check \(match_uid ~ '([^']+)'\)", SQL_013).group(1)
    for _ in range(20):
        assert re.match(pattern, matchmaking.new_match_uid())


# --- 名片带分配 ---------------------------------------------------------------


def _loadout(**over) -> loadout.Loadout:
    base = dict(
        player_id=str(uuid.UUID(int=1)), friend_code="AAAA2222", player_name="阿甲",
        avatar="a", avatar_frame="f", pet="", races=["god", "dark", "undead", "human"],
    )
    base.update(over)
    return loadout.Loadout(**base)


def test_card_without_assignment_has_no_match_fields() -> None:
    """自己建房 / 输房间号那条路不带这两个字段 —— 战斗服务器按名取，缺了走老路。"""
    payload = loadout.card_payload(_loadout())
    assert "match" not in payload and "team" not in payload


def test_card_with_assignment_carries_match_and_team() -> None:
    payload = loadout.card_payload(_loadout(), match_uid="a" * 32, team=1)
    assert payload["match"] == "a" * 32
    assert payload["team"] == 1


def test_adding_fields_does_not_bump_card_version() -> None:
    """🔴 升版本 = 旧战斗服务器拒掉**所有**新名片。

    加字段是向后兼容的（战斗服务器按名取、缺了用默认），只有**改字段含义**
    才该升版本。两边的常量必须一致。
    """
    gd = int(re.search(r"const VERSION\s*:=\s*(\d+)", CARD_GD).group(1))
    assert gd == loadout.CARD_VERSION == 1


def test_card_stays_within_what_the_battle_server_accepts() -> None:
    """多了两个字段之后仍要在 BattleCard.MAX_CARD_CHARS 以内。
    超了的表现是**匹配出来的对局所有人都进不去**，而自定义房间一切正常。"""
    limit = int(re.search(r"MAX_CARD_CHARS\s*:=\s*(\d+)", CARD_GD).group(1))
    fat = _loadout(
        player_name="字" * 24, avatar="upload:" + "a" * 64, avatar_frame="upload:" + "b" * 64,
        pet="p" * 32, races=[("r%02d" % i) + "x" * 29 for i in range(loadout.MAX_RACES)],
    )
    payload = loadout.card_payload(fat, match_uid="f" * 32, team=1)
    import json as _json

    body = _json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    # 线格式 = base64(body) + '.' + base64(256 字节签名)
    wire = len(body) * 4 // 3 + 1 + 344
    assert wire < limit, "带分配的最大名片 %d 字符，超过战斗服务器的 %d" % (wire, limit)


# --- 模式开关 -----------------------------------------------------------------


def test_both_modes_are_open_now() -> None:
    """第 5 步做完之后排位也开了。

    ⚠️ 「在 OPEN_MODES 里」只是「这个模式存在」，不是「随时能排」——
    排位还要过时间窗口和信誉分闸（backend/tests/test_ranked.py 那一组）。
    """
    assert matchmaking.OPEN_MODES == matchmaking.KNOWN_MODES == {
        matchmaking.CASUAL, matchmaking.CASUAL_NORMAL, matchmaking.RANKED, matchmaking.RANKED_NORMAL}


def test_match_size_matches_the_battle_server() -> None:
    """六个座位是 NetworkService.TEAM_SLOTS。对不上的话会凑出一桌坐不下的人。"""
    net = (REPO / "scripts" / "autoload" / "NetworkService.gd").read_text(encoding="utf-8")
    slots = int(re.search(r"const TEAM_SLOTS\s*:=\s*(\d+)", net).group(1))
    assert slots == matchmaking.MATCH_SIZE == 6


# --- 接口（名片那条接线）-------------------------------------------------------


@dataclass
class _FakePlayer:
    player_id: uuid.UUID
    player_name: str
    friend_code: str


class _FakeVerifier:
    async def verify(self, token: str) -> Claims:
        if token != "token-a":
            raise TokenError("令牌校验失败")
        return Claims(auth_uid="auth-a", is_anonymous=True, expires_at=0)


PLAYER_A = uuid.UUID(int=1)


class _GateConn:
    """排队接口现在要查信誉分（第 5b 步的闸）。这里扮演一个「满分、没被禁」的行。"""

    async def fetchrow(self, sql, *args):
        return {"score": 100, "banned_until": None}

    async def fetchval(self, sql, *args):
        return 4 if "player_entitlements" in sql else 0


class _GatePool:
    # 排队 / 确认现在还要过全局开关这道闸（app/service_control.py）。
    # 它**直接在池上** fetchrow，不走 acquire，所以替身要单独答这一问。
    # 这里扮演「数据库在、035 跑过、两个开关都是出厂值（不维护、匹配开着）」。
    #
    # 🔴 不答这一问的话 service_control 会判成「状态读不出来」而拒绝新开局
    # —— 那是它设计好的 fail-closed 行为，不是 bug（见 service_control 模块头）。
    async def fetchrow(self, _sql, *_args):
        return {"version": 1, "maintenance_enabled": False, "matchmaking_enabled": True,
                "maintenance_notice_zh": "", "maintenance_notice_en": "",
                "matchmaking_notice_zh": "", "matchmaking_notice_en": "",
                "expected_back_at": None, "change_reason": "", "actor": "", "changed_at": None}

    # 领名片那条路会查入场名册。空 = 没人在对局中。
    async def fetch(self, _sql, *_args):
        return []

    async def execute(self, _sql, *_args):
        return "INSERT 0 1"

    def acquire(self):
        class _A:
            async def __aenter__(self):
                return _GateConn()

            async def __aexit__(self, *e):
                return False

        return _A()


@pytest.fixture
def wired(monkeypatch: pytest.MonkeyPatch):
    from app import login_sessions
    async def valid_session(*args):
        return None
    monkeypatch.setattr(login_sessions, "require", valid_session)
    monkeypatch.setenv("GLORY_DISABLE_INSTANCE_LOCK", "true")
    monkeypatch.setenv("GLORY_SUPABASE_URL", "https://example.supabase.co")
    monkeypatch.setenv("GLORY_DATABASE_URL", "")
    get_settings.cache_clear()
    monkeypatch.setattr(db, "is_connected", lambda: True)
    monkeypatch.setattr(me_routes, "get_verifier", _FakeVerifier)
    from http_fixture_support import isolate_http_services
    isolate_http_services(monkeypatch, app)

    async def _lookup(auth_uid: str):
        return _FakePlayer(PLAYER_A, "阿甲", "AAAA2222") if auth_uid == "auth-a" else None

    monkeypatch.setattr(players, "get_by_auth_uid", _lookup)
    monkeypatch.setattr(db, "pool", _GatePool)
    # service_control 有 3 秒缓存：不清的话上一个用例读到的状态会漏到下一个用例。
    service_control.reset()
    from unittest.mock import AsyncMock
    monkeypatch.setattr(loadout, "seedling_races", AsyncMock(return_value=["human", "god", "dark"]))
    # 每个用例一个干净的匹配器，别让上一个用例的队列漏过来。
    matchmaking.install(matchmaking.Matchmaker(_Recorder()))
    loadout_routes._card_limiter.reset()
    match_routes._queue_limiter.reset()
    match_routes._state_limiter.reset()
    yield
    matchmaking.install(matchmaking.Matchmaker(_Recorder()))
    loadout_routes._card_limiter.reset()
    match_routes._queue_limiter.reset()
    match_routes._state_limiter.reset()
    service_control.reset()
    get_settings.cache_clear()


def test_queue_requires_login(wired) -> None:
    assert TestClient(app).post("/v1/match/queue", json={"mode": "casual"}).status_code == 401


@pytest.mark.parametrize("opened", [False, True])
def test_ranked_queue_outside_the_window_says_why(wired, monkeypatch, opened) -> None:
    """🔴 排在一条永远凑不齐的队里，是最让人摸不着头脑的一种失败。

    窗口外要明说「19:00 - 23:00 开放」，不能默默排着。
    （线上默认全天开放；这条验的是关掉全天开放之后的窗口规则。）
    """
    import datetime as _dt

    from app import ranked as _ranked

    from unittest.mock import AsyncMock
    monkeypatch.setattr(_ranked, "accepting_now", lambda *args: opened)
    monkeypatch.setattr(loadout, "require_ranked_races", AsyncMock(return_value=None))
    inside = opened
    with TestClient(app) as client:
        r = client.post("/v1/match/queue", json={"mode": "ranked"},
                        headers={"Authorization": "Bearer token-a"})
    if inside:
        assert r.status_code == 200
    else:
        assert r.status_code == 409
        assert r.headers.get("X-Glory-Reason") == _ranked.GATE_WINDOW_CLOSED
    assert isinstance(_dt.timedelta(hours=8), _dt.timedelta)


def test_unknown_mode_is_400(wired) -> None:
    with TestClient(app) as client:
        r = client.post("/v1/match/queue", json={"mode": "battle_royale"},
                        headers={"Authorization": "Bearer token-a"})
    assert r.status_code == 400
    assert r.headers.get("X-Glory-Reason") == "unknown_mode"


def test_queue_then_state_then_leave(wired) -> None:
    with TestClient(app) as client:
        headers = {"Authorization": "Bearer token-a"}
        # 用 casual：休闲不受时间窗口限制，这条用例验的是「进出队列」本身，
        # 不该因为跑测试的时间不在 19:00-23:00 就红。
        joined = client.post("/v1/match/queue", json={"mode": "casual"}, headers=headers)
        assert joined.status_code == 200
        assert joined.json()["state"]["state"] == "queued"
        assert client.get("/v1/match/state", headers=headers).json()["state"]["state"] == "queued"
        assert client.delete("/v1/match/queue", headers=headers).json()["state"]["state"] == "idle"
        assert client.get("/v1/match/state", headers=headers).json()["state"]["state"] == "idle"


def test_ws_state_shape_matches_the_http_one(wired) -> None:
    """🔴 推送与轮询必须是同一个形状，否则客户端要写两套解析 —— 那是会分叉的两处。"""
    with TestClient(app) as client:
        # ⚠️ 要在 with 里面铺状态：TestClient 的 with 会跑 lifespan，
        # 而 lifespan 里的 matchmaking.install() 会把外面装的实例换掉。
        matchmaking.current().join(PLAYER_A, matchmaking.CASUAL)
        http = client.get("/v1/match/state",
                          headers={"Authorization": "Bearer token-a"}).json()["state"]
    assert set(http) == set(matchmaking.queued_message(1, matchmaking.CASUAL))


@pytest.mark.parametrize("mode", [matchmaking.CASUAL, matchmaking.RANKED])
def test_card_carries_the_assignment_after_everyone_accepts(wired, monkeypatch, mode) -> None:
    """🔴 这一整套的接缝：匹配好之后领的名片必须带会合键。

    漏了的话六个人会各自建一个房间，症状是「匹配成功但大家都在空房里」。
    """
    captured: dict = {}

    async def _card(pid, match_uid="", team=-1, mode="", seat=-1, **_kwargs):
        captured["match_uid"] = match_uid
        captured["team"] = team
        captured["mode"] = mode
        captured["seat"] = seat
        return "Ym9keQ==.c2ln"

    monkeypatch.setattr(loadout, "issue_card", _card)

    with TestClient(app) as client:
        # 同上：lifespan 会换掉匹配器实例，状态要在 with 里面铺。
        maker = matchmaking.current()
        maker._assignments[PLAYER_A] = matchmaking.Assignment(
            match_uid="b" * 32, mode=mode, team=1,
            expires_at=maker._now() + 100, seat=2)
        r = client.post("/v1/battle/card", headers={"Authorization": "Bearer token-a"})
    assert r.status_code == 200
    # seat：组队房里选的位置（10-08），名片要带过去，战斗服务器按它入座。
    assert captured == {"match_uid": "b" * 32, "team": 1, "mode": mode, "seat": 2}


def test_card_without_assignment_asks_for_no_match(wired, monkeypatch) -> None:
    captured: dict = {}

    async def _card(pid, match_uid="", team=-1, mode="", seat=-1, **_kwargs):
        captured["match_uid"] = match_uid
        captured["team"] = team
        captured["mode"] = mode
        captured["seat"] = seat
        return "Ym9keQ==.c2ln"

    monkeypatch.setattr(loadout, "issue_card", _card)
    with TestClient(app) as client:
        client.post("/v1/battle/card", headers={"Authorization": "Bearer token-a"})
    assert captured == {"match_uid": "", "team": -1, "mode": "", "seat": -1}


# --- 全局开关（OPS-05，app/service_control.py）----------------------------------
#
# 这几条盯的是**判错方向代价最大**的地方，尤其是那条 P0：
# 维护不能打断已经在打的人 —— 他们断线重连要重新领名片（名片只活 60 秒），
# 把他们一起挡住就等于把人踢出对局。


def _switch(monkeypatch, *, maintenance=False, matchmaking_on=True, in_match=()):
    """把替身池换成「开关是这样、名册上有这些人」。"""
    async def _fetchrow(_self, _sql, *_a):
        return {"version": 3, "maintenance_enabled": maintenance,
                "matchmaking_enabled": matchmaking_on,
                "maintenance_notice_zh": "服务器维护中", "maintenance_notice_en": "Maintenance",
                "matchmaking_notice_zh": "", "matchmaking_notice_en": "",
                "expected_back_at": None, "change_reason": "", "actor": "", "changed_at": None}

    async def _fetch(_self, _sql, *_a):
        return [{"player_id": pid} for pid in in_match]

    monkeypatch.setattr(_GatePool, "fetchrow", _fetchrow, raising=False)
    monkeypatch.setattr(_GatePool, "fetch", _fetch, raising=False)
    monkeypatch.setattr(service_control, "read", _REAL_SERVICE_READ)
    service_control.reset()


def test_matchmaking_switch_off_blocks_the_queue(wired, monkeypatch) -> None:
    _switch(monkeypatch, matchmaking_on=False)
    with TestClient(app) as client:
        r = client.post("/v1/match/queue", json={"mode": "casual"},
                        headers={"Authorization": "Bearer token-a"})
    assert r.status_code == 409
    # 原因码要能让客户端说对话。关匹配 ≠ 维护。
    assert r.headers["X-Glory-Reason"] == "matchmaking_disabled"


def test_block_detail_is_the_text_the_player_sees(wired, monkeypatch) -> None:
    """🔴 detail 不是给日志看的，**它就是玩家看到的那句话**。

    scenes/menu/MatchQueuePanel.gd 的 _fail() 直接把 result.error 显示出来，
    而 AccountManager._request 把 body["detail"] 原样放进 error。
    所以改这里的文案 = 改玩家看到的提示；写成「HTTP 409」之类的话，
    玩家会看到一句什么也没说的错误。
    """
    _switch(monkeypatch, matchmaking_on=False)
    with TestClient(app) as client:
        r = client.post("/v1/match/queue", json={"mode": "casual"},
                        headers={"Authorization": "Bearer token-a"})
    assert r.json()["detail"] == "排位功能暂时关闭"

    _switch(monkeypatch, maintenance=True)
    with TestClient(app) as client:
        r = client.post("/v1/match/queue", json={"mode": "casual"},
                        headers={"Authorization": "Bearer token-a"})
    assert r.json()["detail"] == "服务器正在维护，暂时不能开始新对局"


def test_matchmaking_switch_off_also_blocks_casual(wired, monkeypatch) -> None:
    """排位与休闲**一起**关（2026-10-12 用户拍板）。上面那条用的就是 casual，
    这里再明写一遍意图：别有人以为这个开关只管 ranked。"""
    _switch(monkeypatch, matchmaking_on=False)
    with TestClient(app) as client:
        r = client.post("/v1/match/queue", json={"mode": "casual"},
                        headers={"Authorization": "Bearer token-a"})
    assert r.status_code == 409 and r.headers["X-Glory-Reason"] == "matchmaking_disabled"


def test_maintenance_blocks_the_queue_with_its_own_reason(wired, monkeypatch) -> None:
    """维护优先级高于关匹配：matchmaking 还开着，但维护把它压下去了，
    而且原因码要报 service_maintenance 而不是 matchmaking_disabled。"""
    _switch(monkeypatch, maintenance=True, matchmaking_on=True)
    with TestClient(app) as client:
        r = client.post("/v1/match/queue", json={"mode": "casual"},
                        headers={"Authorization": "Bearer token-a"})
    assert r.status_code == 409
    assert r.headers["X-Glory-Reason"] == "service_maintenance"


def test_accept_is_gated_too(wired, monkeypatch) -> None:
    """开关可能在「匹配成功」和「玩家点确认」之间被拨下来。
    只在开始排队时检查会留下竞态（任务书 §七.3.4）。"""
    _switch(monkeypatch, matchmaking_on=False)
    with TestClient(app) as client:
        r = client.post("/v1/match/accept", headers={"Authorization": "Bearer token-a"})
    assert r.status_code == 409 and r.headers["X-Glory-Reason"] == "matchmaking_disabled"


def test_maintenance_refuses_a_card_to_someone_not_in_a_match(wired, monkeypatch) -> None:
    _switch(monkeypatch, maintenance=True, in_match=())
    with TestClient(app) as client:
        r = client.post("/v1/battle/card", headers={"Authorization": "Bearer token-a"})
    # 503 而不是 403：服务器暂时不可用，不是这个玩家没资格。
    assert r.status_code == 503
    assert r.headers["X-Glory-Reason"] == "service_maintenance"


def test_maintenance_still_gives_a_card_to_someone_already_in_a_match(wired, monkeypatch) -> None:
    """🔴 这条是 P0。断线重连要重新领名片；挡住他 = 把他踢出正在打的那一局。"""
    async def _card(pid, match_uid="", team=-1, mode="", seat=-1, **kw):
        return "Ym9keQ==.c2ln"

    monkeypatch.setattr(loadout, "issue_card", _card)
    _switch(monkeypatch, maintenance=True, in_match=(PLAYER_A,))
    with TestClient(app) as client:
        r = client.post("/v1/battle/card", headers={"Authorization": "Bearer token-a"})
    assert r.status_code == 200, "维护把正在对局的人挡在外面了"


def test_unreadable_roster_does_not_lock_players_out(wired, monkeypatch) -> None:
    """名册读不出来时宁可放行 —— 判错成「他在大厅」会把正在打的人踢掉，
    判错成「他在打」只是维护慢一点生效。两种代价不对称。"""
    async def _card(pid, match_uid="", team=-1, mode="", seat=-1, **kw):
        return "Ym9keQ==.c2ln"

    async def _boom(_self, _sql, *_a):
        raise RuntimeError("roster unavailable")

    monkeypatch.setattr(loadout, "issue_card", _card)
    _switch(monkeypatch, maintenance=True)
    monkeypatch.setattr(_GatePool, "fetch", _boom, raising=False)
    with TestClient(app) as client:
        r = client.post("/v1/battle/card", headers={"Authorization": "Bearer token-a"})
    assert r.status_code == 200


def test_issuing_a_card_records_the_entry(wired, monkeypatch) -> None:
    """名册是靠发名片攒出来的。不记的话维护时所有人都会被当成在大厅。"""
    seen: list = []

    async def _card(pid, match_uid="", team=-1, mode="", seat=-1, **kw):
        return "Ym9keQ==.c2ln"

    async def _record(pid, match_uid=""):
        seen.append((pid, match_uid))

    monkeypatch.setattr(loadout, "issue_card", _card)
    monkeypatch.setattr(service_control, "record_entry", _record)
    _switch(monkeypatch)
    with TestClient(app) as client:
        client.post("/v1/battle/card", headers={"Authorization": "Bearer token-a"})
    assert seen == [(PLAYER_A, "")]


def test_switches_open_change_nothing(wired, monkeypatch) -> None:
    """两个开关都正常时，这几道闸必须完全不挡路 —— 否则上面那些断言
    可能只是因为路由本来就不通才绿的。"""
    _switch(monkeypatch)
    with TestClient(app) as client:
        r = client.post("/v1/match/queue", json={"mode": "casual"},
                        headers={"Authorization": "Bearer token-a"})
    assert r.status_code == 200


# --- 人少时 AI 补位（2026-10-19）------------------------------------------------


def _ai_mm(after: float = 10.0):
    import random as _random

    clock = _Clock()
    recorder = _Recorder()
    maker = matchmaking.Matchmaker(recorder, now=clock, ai_fill_after_sec=after,
                                   rng=_random.Random(7))
    return maker, recorder, clock


@pytest.mark.anyio
async def test_ai_fill_is_off_unless_configured(mm) -> None:
    """不传 ai_fill_after_sec = 原来的行为：凑不满 6 个人就一直排着。"""
    maker, _, clock = mm
    maker.join(_players(1)[0], matchmaking.CASUAL)
    clock.advance(600)
    await maker.tick()
    assert maker.state_of(_players(1)[0])["state"] == "queued"


@pytest.mark.anyio
async def test_lonely_ranked_player_gets_an_ai_match_at_thirty_seconds_with_confirmation() -> None:
    maker, rec, clock = _ai_mm()
    me = _players(1)[0]
    maker.join(me, matchmaking.RANKED)
    clock.advance(29)
    await maker.tick()
    assert maker.state_of(me)["state"] == "queued", "排位不到30秒不补AI"
    clock.advance(1)
    await maker.tick()
    await _drain_background()
    # Current AI-fill flow confirms both human and staggered AI seats.
    assert maker.state_of(me)["state"] == "found"
    maker.accept(me)
    clock.advance(5)
    await maker.tick()
    await _drain_background()
    assert maker.state_of(me)["state"] == "ready"
    assert "found" in rec.states_for(me)
    assert rec.last_for(me)["state"] == "ready"
    assignment = maker.assignment_for(me)
    assert assignment is not None and assignment.mode == matchmaking.RANKED
    slots = {ai["slot"] for ai in assignment.ai_seats}
    mine = assignment.team * 3 + assignment.seat
    assert len(slots) == 5 and mine not in slots and slots | {mine} == set(range(6))
    names = [ai["name"] for ai in assignment.ai_seats]
    assert len(set(names)) == 5 and all(n in matchmaking.AI_NAMES for n in names)


@pytest.mark.anyio
async def test_two_solo_humans_split_one_per_team_and_must_confirm() -> None:
    maker, rec, clock = _ai_mm()
    a, b = _players(2)
    maker.join(a, matchmaking.CASUAL)
    maker.join(b, matchmaking.CASUAL)
    clock.advance(10)
    await maker.tick()
    found = rec.last_for(a)
    assert found["state"] == "found"
    seats = found["seats"]
    assert len(seats) == 6
    humans = [s for s in seats if not s.get("ai")]
    ais = [s for s in seats if s.get("ai")]
    assert len(humans) == 2 and len(ais) == 4
    # 11-07：真人平均分到两边，两边 AI 数最多差 1（2 个单排 = 1+2AI 对 1+2AI）。
    assert sorted(s["team"] for s in humans) == [0, 1]
    assert all(s["name"] for s in ais)
    clock.advance(5)
    await maker.tick()
    await _drain_background()
    assert all(s["accepted"] for s in rec.last_for(a)["seats"] if s.get("ai"))
    maker.accept(a)
    assert maker.state_of(b)["state"] == "found"
    maker.accept(b)
    assert maker.state_of(a)["state"] == "ready"
    assert len(maker.assignment_for(a).ai_seats) == 4
    assert maker.assignment_for(a).ai_seats == maker.assignment_for(b).ai_seats


@pytest.mark.anyio
async def test_four_solo_humans_split_two_and_two() -> None:
    maker, rec, clock = _ai_mm()
    four = _players(4)
    _fill(maker, four)
    clock.advance(10)
    await maker.tick()
    seats = rec.last_for(four[0])["seats"]
    humans = [s for s in seats if not s.get("ai")]
    assert sorted(s["team"] for s in humans) == [0, 0, 1, 1]
    assert len([s for s in seats if s.get("ai")]) == 2


@pytest.mark.anyio
async def test_ten_seconds_count_from_the_longest_waiter() -> None:
    maker, rec, clock = _ai_mm()
    first, second = _players(2)
    maker.join(first, matchmaking.CASUAL)
    clock.advance(8)
    maker.join(second, matchmaking.CASUAL)
    clock.advance(2)
    await maker.tick()
    # 第二个人只等了 2 秒，也跟着这一桌走：时限看的是等得最久的那个人。
    assert maker.state_of(first)["state"] == "found"
    assert maker.state_of(second)["state"] == "found"


@pytest.mark.anyio
async def test_six_humans_still_make_a_normal_match_without_ai() -> None:
    maker, rec, clock = _ai_mm()
    six = _players(6)
    _fill(maker, six)
    clock.advance(30)
    await maker.tick()
    roster = maker.state_of(six[0])["seats"]
    assert len(roster) == 6 and not any(s.get("ai") for s in roster)


@pytest.mark.anyio
async def test_ai_fill_keeps_modes_apart() -> None:
    maker, rec, clock = _ai_mm()
    casual, ranked_player = _players(2)
    maker.join(casual, matchmaking.CASUAL)
    maker.join(ranked_player, matchmaking.RANKED)
    clock.advance(10)
    await maker.tick()
    await _drain_background()
    assert maker.state_of(casual)["state"] == "found"
    assert maker.state_of(ranked_player)["state"] == "queued"
    maker.accept(casual)
    clock.advance(5)
    await maker.tick()
    assert maker.assignment_for(casual) is not None
    clock.advance(15)
    await maker.tick()
    assert maker.state_of(ranked_player)["state"] == "found"
    maker.accept(ranked_player)
    clock.advance(5)
    await maker.tick()
    await _drain_background()
    assert maker.assignment_for(casual).match_uid != maker.assignment_for(ranked_player).match_uid


def test_card_carries_ai_seats_as_compact_arrays() -> None:
    ai = [{"slot": 1, "team": 0, "seat": 1, "name": "小麦田", "avatar": "avatar_005"}]
    payload = loadout.card_payload(_loadout(), match_uid="a" * 32, team=0, ai_seats=ai)
    assert payload["ai"] == [[1, "小麦田", "avatar_005", ""]]
    assert "ai" not in loadout.card_payload(_loadout(), match_uid="a" * 32, team=0)


def test_card_with_five_ai_seats_still_fits() -> None:
    """🔴 最大名片 + 五个 AI 座位也要在 BattleCard.MAX_CARD_CHARS 以内，
    否则 AI 补位的对局所有人都进不去。"""
    limit = int(re.search(r"MAX_CARD_CHARS\s*:=\s*(\d+)", CARD_GD).group(1))
    fat = _loadout(
        player_name="字" * 24, avatar="upload:" + "a" * 64, avatar_frame="upload:" + "b" * 64,
        pet="p" * 32, races=[("r%02d" % i) + "x" * 29 for i in range(loadout.MAX_RACES)],
        # 2026-11-30 聊天表情：带满、按三位数 id 量（app/stickers.py 的 MAX_CARD_STICKERS）。
        stickers=tuple(range(1000 - stickers.MAX_CARD_STICKERS, 1000)),
    )
    longest = max(matchmaking.AI_NAMES, key=lambda n: len(n.encode("utf-8")))
    ai = [{"slot": i, "name": longest, "avatar": "avatar_052", "tier": 4} for i in range(1, 6)]
    payload = loadout.card_payload(fat, match_uid="f" * 32, team=0, seat=0, ai_seats=ai)
    assert payload["ai_tier"] == 4, "11-07 起名片带这桌 AI 的段位，量长度时要算上"
    import json as _json

    body = _json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    wire = len(body) * 4 // 3 + 1 + 344
    assert wire < limit, "带五个 AI 的最大名片 %d 字符，超过战斗服务器的 %d" % (wire, limit)


def test_ai_names_match_the_battle_server_limits() -> None:
    assert len(matchmaking.AI_NAMES) == len(set(matchmaking.AI_NAMES)) >= 5
    assert all(0 < len(n) <= 16 for n in matchmaking.AI_NAMES)
