"""交友系统的行为用例。

这里**不连数据库** —— 判据全是纯函数、静态一致性与路由接线，所以能在任何机器上跑。
需要真库的部分（并发下的好友数上限、交叉请求的主键裁决、每日配额的滑窗）
归真机/线上验证 —— 同 test_profile.py 的分工。

最重要的两组：

  1. **配额与上限的判据必须在数据库层**（friend_request_log / count + 事务），
     不能落回 app/rate_limit.py。那是进程内窗口，重启即清零、多 worker 各算各的。
  2. **「一段关系一行」这个不变量由表结构保证**，不是靠代码自觉。
     破了不会报错，只会表现为「他的列表里有我，我的列表里没他」。

跑（必须从 backend/ 目录，pytest.ini 在那里）：
    cd backend && .venv/Scripts/python -m pytest -q tests/test_friends.py
"""

from __future__ import annotations

import asyncio
import datetime as dt
import inspect
import pathlib
import re
import uuid

import pytest

from app import friends, presence
from app.main import app
from app.routes.friends import _STATUS_BY_CODE, _norm

REPO = pathlib.Path(__file__).resolve().parents[2]
SQL_005 = (REPO / "database" / "005_friends.sql").read_text(encoding="utf-8")
SQL_006 = (REPO / "database" / "006_room_visits.sql").read_text(encoding="utf-8")

NEW_TABLES = (
    "player_friendships",
    "player_blocks",
    "friend_request_log",
    "player_presence",
)


# --- canonical 排序 -----------------------------------------------------------


def test_pair_is_order_independent() -> None:
    """(a, b) 和 (b, a) 必须得到同一个 key。

    这是 005 那张表的全部前提：一段关系一行。如果 _pair 不稳定，
    同一对玩家会插出两行（low/high 互换），而两行不一致正是
    「他有我、我没他」那个静默 bug。
    """
    a, b = uuid.uuid4(), uuid.uuid4()
    assert friends._pair(a, b) == friends._pair(b, a)
    low, high = friends._pair(a, b)
    assert low < high


def test_pair_matches_the_check_constraint() -> None:
    """_pair 的输出必须满足 SQL 里那条 low_id < high_id。

    两边各改各的话，插入会被约束挡下来，但错误信息完全看不出是排序问题。
    """
    assert "check (low_id < high_id)" in SQL_005
    for _ in range(50):
        low, high = friends._pair(uuid.uuid4(), uuid.uuid4())
        assert low < high


# --- 🔴 并发下的配额与上限 ----------------------------------------------------


def test_quota_and_limit_checks_run_under_the_player_lock() -> None:
    """配额与好友上限的「先查后写」必须在按玩家的事务锁**之后**。

    READ COMMITTED 下，同一个号的并发请求各开一个事务、都数到旧值，都能通过检查 ——
    事务本身挡不住。2026-09-11 之前这里只有事务，脚本并发打一波就能突破每日 20 个。
    这条是静态断言（本文件不连库）；锁本身在并发下是否生效，归真库验证。
    """
    send_src = inspect.getsource(friends.send_request)
    lock_at = send_src.index("_lock_players(")
    assert lock_at < send_src.index("_friend_count("), "数好友数之前没上锁"
    assert lock_at < send_src.index("from friend_request_log"), "数每日配额之前没上锁"

    accept_src = inspect.getsource(friends.accept_request)
    assert accept_src.index("_lock_players(") < accept_src.index("_accept_locked("), (
        "通过请求之前没对双方上锁 —— _accept_locked 要数双方的好友数"
    )


def test_lock_players_orders_and_dedupes() -> None:
    """按 uuid 升序、去重后加锁，而且必须是事务级锁。

    两个事务锁同一对玩家时顺序必须一致，否则 A 先锁甲再等乙、B 先锁乙再等甲 = 死锁。
    会话级锁在 Supabase 的 Transaction pooler 下会跟着连接被别的请求捡走，放不掉。
    """
    seen: list[str] = []

    class _Conn:
        async def execute(self, sql: str, *args):
            assert "pg_advisory_xact_lock" in sql
            seen.append(args[0])

    low, high = uuid.UUID(int=1), uuid.UUID(int=2)
    asyncio.run(friends._lock_players(_Conn(), high, low, high))
    assert seen == ["friends:%s" % low, "friends:%s" % high]


# --- 在线判定 -----------------------------------------------------------------


def _ago(seconds: float) -> dt.datetime:
    return dt.datetime.now(dt.timezone.utc) - dt.timedelta(seconds=seconds)


def test_ttl_must_exceed_heartbeat_interval() -> None:
    """TTL 必须大于心跳间隔，否则丢一个包就显示离线。

    这条写成断言而不是注释，是因为两个常量分开改时不会有任何症状 ——
    只会让在线状态开始闪烁，而那看起来像网络问题。
    """
    assert friends.PRESENCE_TTL.total_seconds() > friends.HEARTBEAT_INTERVAL_SEC
    # 至少要能容忍丢一次心跳，否则等于没有余量。
    assert friends.PRESENCE_TTL.total_seconds() >= friends.HEARTBEAT_INTERVAL_SEC * 2


def test_fresh_heartbeat_is_online() -> None:
    assert friends._online(_ago(5), "friends") is True


def test_stale_heartbeat_is_offline() -> None:
    stale = friends.PRESENCE_TTL.total_seconds() + 1
    assert friends._online(_ago(stale), "friends") is False


def test_never_seen_is_offline() -> None:
    """从没上报过心跳的玩家 presence 行不存在，last_seen 是 None。

    好友列表用 left join 就是为了不把这些人整个弄丢 —— 他们只是离线。
    """
    assert friends._online(None, "friends") is False


def test_hidden_presence_is_offline_to_friends() -> None:
    """隐身 = 对好友也显示离线。没有「半隐身」这一档。"""
    assert friends._online(_ago(1), "nobody") is False


# --- 在线状态推送（「推上线、轮询兜下线」）-------------------------------------
#
# 覆盖的缺陷：组队房的好友列表只在 _ready() 里拉一次，谁上线都不会变 ——
# 而那个界面的「邀请」按钮是 `disabled = not online`，所以一个其实已经上线、
# 却被显示成离线的好友**根本邀请不了**。


def _prev(seconds_ago: float | None, room_id: int | None = None,
          in_match: bool = False) -> dict:
    """心跳之前那一行的快照。seconds_ago 为 None = 这人第一次心跳（没有这一行）。"""
    return {
        "last_seen_at": None if seconds_ago is None else _ago(seconds_ago),
        "room_id": room_id,
        "in_match": in_match,
        "friend_code": "ABCD1234",
        "presence_visibility": "friends",
        "room_visibility": "friends",
    }


def test_repeat_heartbeat_does_not_notify() -> None:
    """🔴 这条是整个推送方案的底线。

    心跳 10 秒一拍。无条件推等于把一个事件系统变成一个**更贵的**轮询，
    而且被好友数扇出放大了一遍。还在线、房间也没换的那一拍必须不推。
    """
    assert presence.should_notify(_prev(1, room_id=777), 777) is False


def test_first_heartbeat_notifies() -> None:
    """第一次心跳：presence 行还不存在，正是最该推的时刻。"""
    assert presence.should_notify(_prev(None), None) is True
    assert presence.should_notify(None, None) is True


def test_coming_back_after_ttl_notifies() -> None:
    """上一拍已经算离线了（杀进程、网断过）-> 这一拍是「又上线了」。"""
    stale = friends.PRESENCE_TTL.total_seconds() + 1
    assert presence.should_notify(_prev(stale), None) is True


def test_room_change_notifies_while_online() -> None:
    """换房间也要推：好友列表上显示的「他在哪个房间」要跟得上。"""
    assert presence.should_notify(_prev(1, room_id=None), 777) is True
    assert presence.should_notify(_prev(1, room_id=777), None) is True
    assert presence.should_notify(_prev(1, room_id=777), 888) is True


# --- 对局中（10.11 bug 第 3/9 条）----------------------------------------------
#
# 好友列表要显示「他正在对局中」，邀请按钮变灰、列表按「可邀请 → 对局中 → 离线」分档。
# 「在大厅等」和「已经开打」在 room_id 上完全一样，所以只能由玩家自己的客户端上报
# 一个 in_match 标记（database/032），走心跳这条路。


def test_in_match_flip_notifies() -> None:
    """进 / 出对局也要推 —— 好友列表上的「对局中」得跟得上。

    一局里它只翻两次（开打、打完），不是高频事件，所以加进 should_notify 不会把
    事件系统变成轮询 —— 那正是 should_notify 存在的意义。
    """
    assert presence.should_notify(_prev(1, room_id=777, in_match=False), 777, True) is True
    assert presence.should_notify(_prev(1, room_id=777, in_match=True), 777, False) is True
    # 没变就不推。
    assert presence.should_notify(_prev(1, room_id=777, in_match=True), 777, True) is False


def test_in_match_visible_rules() -> None:
    """好友列表的「对局中」判据（friends._in_match_visible）。

    三条各自都能独立把「对局中」判掉，任何一条写漏都会让好友看到一个错的状态。
    """
    assert friends._in_match_visible(True, "friends", True) is True
    assert friends._in_match_visible(True, "friends", False) is False
    # 不在线：in_match 停在掉线那一刻的值（他是在对局里掉线的），不能照显。
    assert friends._in_match_visible(False, "friends", True) is False
    # 对方关掉房间可见性：in_match 与 room_id 同一个开关。
    assert friends._in_match_visible(True, "nobody", True) is False
    # 没有 presence 行 = 这一列读回来是 None -> 不算。
    assert friends._in_match_visible(True, "friends", None) is False
    # 缺 switch 值时按默认 'friends' 处理（与 _online 同一个口径）。
    assert friends._in_match_visible(True, None, True) is True


def test_heartbeat_persists_in_match() -> None:
    """心跳必须真的把 in_match 写进库。

    只在路由层收下、忘了写 SQL，是「定义 ≠ 已接线」的典型：接口 204、测试全绿、
    好友那边永远显示不在对局中。所以这里直接钉住写库那两处。
    """
    # 语句 2026-10-11 从函数体提成了模块常量 `_HEARTBEAT`，好让启动自检能拿去
    # prepare（app/schema_check.py）。断言跟着指到常量上 —— 判据没变，还是「写没写库」。
    src = presence._HEARTBEAT
    assert "insert into player_presence (player_id, last_seen_at, room_id, in_match)" in src
    assert "in_match = excluded.in_match" in src
    # 顺带钉住「heartbeat 用的就是这一条」—— 否则有人另写一条 SQL 塞回函数体里，
    # 上面两句照样绿，而自检 prepare 的是一条**没人用的**语句（假绿）。
    import inspect

    assert "_HEARTBEAT" in inspect.getsource(presence.heartbeat)


def test_friend_item_and_summary_expose_in_match() -> None:
    """接口模型与列表项都要有 in_match —— 少一处，客户端就永远收不到。"""
    from app.routes.friends import FriendItem

    base = dict(friend_code="ABCD1234", player_name="n", avatar="a", avatar_frame="",
                online=True, room_id=7)
    assert FriendItem(**base).in_match is False
    assert FriendItem(**base, in_match=True).in_match is True
    assert friends.FriendSummary(**base).in_match is False

    # 默认值是为了**旧客户端**：后端多回一个字段它直接忽略，不会因为多了字段崩。
    from app.routes.presence import HeartbeatBody

    assert HeartbeatBody.model_validate({"room_id": 1}).in_match is False
    assert HeartbeatBody.model_validate({"room_id": 1, "in_match": True}).in_match is True


def test_push_ttl_comes_from_friends_not_a_second_copy() -> None:
    """推送判「上一拍算不算离线」用的必须是 friends 那一份 TTL。

    自己再定义一个的话，症状是「推说上线了、拉回来还是离线」—— 两条路各按
    各的 TTL 算，而玩家看到的是列表闪一下又变回去。
    """
    just_inside = friends.PRESENCE_TTL.total_seconds() - 1
    just_outside = friends.PRESENCE_TTL.total_seconds() + 1
    assert presence._stale(_ago(just_inside)) is False
    assert presence._stale(_ago(just_outside)) is True
    assert presence._stale(None) is True


class _FakeHub:
    def __init__(self) -> None:
        self.sent: list[tuple[uuid.UUID, dict]] = []

    async def send_to_player(self, player_id: uuid.UUID, payload: dict) -> int:
        self.sent.append((player_id, payload))
        return 1


def _wire_push(monkeypatch, hub, watchers: list[uuid.UUID]) -> None:
    monkeypatch.setattr(presence, "_hub", lambda: hub)

    async def _watchers(_conn, _player_id):
        return watchers

    monkeypatch.setattr(presence.friends, "presence_watchers", _watchers)


async def _drain_push() -> None:
    """把推送的后台任务跑完。

    发送是 fire-and-forget（2026-10-08 线上事故之后改的：心跳绝不等推送），
    所以 `_notify_watchers` 返回时推送还没发出去。不排空就会断言在它之前跑，
    表现是「推送没发」的**假阴性**。次数设上界，免得真卡住时把测试挂在这儿。
    """
    for _ in range(20):
        pending = list(presence._background)
        if not pending:
            return
        await asyncio.gather(*pending)


def _notify(monkeypatch, row: dict, room_id: int | None, watchers: list[uuid.UUID],
            in_match: bool = False) -> _FakeHub:
    hub = _FakeHub()
    _wire_push(monkeypatch, hub, watchers)

    async def _run() -> None:
        await presence._notify_watchers(None, uuid.UUID(int=1), room_id, row, in_match)
        await _drain_push()

    asyncio.run(_run())
    return hub


def test_push_reaches_every_friend(monkeypatch) -> None:
    watchers = [uuid.UUID(int=2), uuid.UUID(int=3)]
    hub = _notify(monkeypatch, _prev(1), 777, watchers)
    assert [pid for pid, _ in hub.sent] == watchers
    payload = hub.sent[0][1]
    assert payload["t"] == presence.PRESENCE_EVENT
    # 客户端的列表是按好友码建的，推送认不出人就没法打补丁。
    assert payload["friend_code"] == "ABCD1234"
    assert payload["online"] is True
    assert payload["room_id"] == 777


def test_hidden_presence_is_not_pushed(monkeypatch) -> None:
    """🔴 隐身的人一个字都不推。

    拉那条路守得很仔细（friends.list_friends 的两行），推这条新路很容易变成
    一个绕过开关的后门 —— 那等于把玩家设的「隐身」悄悄作废。
    """
    row = _prev(1)
    row["presence_visibility"] = "nobody"
    hub = _notify(monkeypatch, row, 777, [uuid.UUID(int=2)])
    assert hub.sent == []


def test_room_hidden_still_pushes_online_without_the_room(monkeypatch) -> None:
    """两个开关是分开的：「在不在线」和「在哪个房间」泄漏的不是一回事。"""
    row = _prev(1)
    row["room_visibility"] = "nobody"
    hub = _notify(monkeypatch, row, 777, [uuid.UUID(int=2)])
    assert len(hub.sent) == 1
    assert hub.sent[0][1]["online"] is True
    assert hub.sent[0][1]["room_id"] is None


def test_push_carries_in_match(monkeypatch) -> None:
    """推送要带上 in_match，否则只有慢轮询那一拍才会更新「对局中」。"""
    hub = _notify(monkeypatch, _prev(1), 777, [uuid.UUID(int=2)], in_match=True)
    assert hub.sent[0][1]["in_match"] is True


def test_hidden_room_also_hides_in_match(monkeypatch) -> None:
    """in_match 与 room_id 同一个隐私开关：对方关掉房间可见性 -> 连「在不在打」都不给。

    拉那条路（friends._in_match_visible）同口径；两边不一致的话，关掉开关的人
    会从推送里被看见 —— 那等于把开关悄悄作废。
    """
    row = _prev(1)
    row["room_visibility"] = "nobody"
    hub = _notify(monkeypatch, row, 777, [uuid.UUID(int=2)], in_match=True)
    assert hub.sent[0][1]["online"] is True
    assert hub.sent[0][1]["in_match"] is False


def test_push_failure_never_breaks_the_heartbeat(monkeypatch) -> None:
    """推送是旁路，客户端那边还有慢轮询兜底。

    为了一条推没发出去让心跳接口返回 500，是拿主路径给旁路赔命 ——
    而心跳挂了的症状是**所有人**一起显示离线。
    """

    class _Broken:
        async def send_to_player(self, *_a):
            raise RuntimeError("socket gone")

    _wire_push(monkeypatch, _Broken(), [uuid.UUID(int=2)])

    async def _run() -> None:
        # 不抛就算过。
        await presence._notify_watchers(None, uuid.UUID(int=1), 777, _prev(1))
        await _drain_push()

    asyncio.run(_run())


def test_a_wedged_socket_cannot_block_the_heartbeat(monkeypatch) -> None:
    """🔴 2026-10-08 线上事故的回归用例。**这条比上面那条重要。**

    原实现在 `async with db.pool().acquire()` 里**串行 await** `hub.send_to_player()`，
    而 `realtime.Hub.send()` **没有超时**（只有 broadcast / publish 才包
    `_send_bounded`，那两处注释写明「一条卡住的连接（手机进了隧道、TCP 还没断）
    不能让排在后面的几百个人收不到」）。于是只要一个好友的 TCP 发送缓冲塞住：

      · 那个人的心跳请求**挂住不返回**
      · 而且**一直占着一条数据库连接**

    心跳 10 秒一次、每个在线玩家都在发 —— 连接池很快占满，**整个账号服务器
    停止响应**（登录 / 好友 / 组队 / 匹配一起卡）。

    `try/except` 挡不住这种情况：**卡住不是异常**，所以上面那条用例是绿的，
    事故照样发生了。要钉的是「心跳不等推送」这件事本身。
    """
    started = asyncio.Event()

    class _Wedged:
        async def send_to_player(self, *_a):
            started.set()
            await asyncio.sleep(3600)   # 永远不返回，模拟塞住的 socket
            return 1

    _wire_push(monkeypatch, _Wedged(), [uuid.UUID(int=2)])

    async def _run() -> None:
        # 卡住的发送在后台，_notify_watchers 必须立刻返回。
        # 超时就是失败 —— 那正是线上那次的形状。
        await asyncio.wait_for(
            presence._notify_watchers(None, uuid.UUID(int=1), 777, _prev(1)), 1.0)
        # 确认推送确实已经排出去了（不是因为压根没发才"没卡"）。
        await asyncio.wait_for(started.wait(), 1.0)
        # 别把挂着的任务留给事件循环关闭时报 "Task was destroyed but it is pending"。
        for task in list(presence._background):
            task.cancel()
        await asyncio.gather(*presence._background, return_exceptions=True)

    asyncio.run(_run())


def test_a_wedged_send_is_eventually_abandoned(monkeypatch) -> None:
    """卡住的那条发送必须**自己超时收摊**，不能永远挂在后台。

    后台化之后心跳已经不会被它拖住了（上一条用例钉的是这个），但没有超时的话
    每一次卡住都会留下一个永不结束的任务和它那份 payload —— 上线一久就是只涨
    不降的泄漏。所以 _fan_out 里每条都包 asyncio.wait_for。

    超时常量取自 realtime 模块（而且是在函数体里读的，所以这里 monkeypatch 得到）。
    """
    class _Wedged:
        async def send_to_player(self, *_a):
            await asyncio.sleep(3600)
            return 1

    _wire_push(monkeypatch, _Wedged(), [uuid.UUID(int=2)])
    monkeypatch.setattr(presence.realtime, "BROADCAST_SEND_TIMEOUT_SEC", 0.05)

    async def _run() -> None:
        await presence._notify_watchers(None, uuid.UUID(int=1), 777, _prev(1))
        tasks = list(presence._background)
        assert tasks, "推送压根没排出去，这条用例就测不到超时"
        # 没有超时的话这里会等满 1 秒然后 TimeoutError。
        await asyncio.wait_for(asyncio.gather(*tasks), 1.0)

    asyncio.run(_run())


def test_presence_visibility_values_match_the_database() -> None:
    """Python 的白名单与 SQL 的 check 约束必须一致。

    两边漂了不会报错：Python 放行的值会被数据库拒收，
    表现是「设置保存失败」而日志里只有一条约束违反。
    """
    for column in ("presence_visibility", "room_visibility"):
        pattern = r"check \(%s\s+in \(([^)]+)\)\)" % column
        match = re.search(pattern, SQL_005)
        assert match, "SQL 里找不到 %s 的 check 约束" % column
        allowed = set(re.findall(r"'([a-z]+)'", match.group(1)))
        assert allowed == presence.VISIBILITIES, "%s 的取值两边不一致" % column


def test_presence_has_no_public_tier() -> None:
    """已确认：在线状态**只对好友可见**，没有 'public' 档。

    留着文本枚举是为了以后加档位时不用写迁移（同 004），
    但现在不许有 public —— 加了就等于默认把行为轨迹公开。
    """
    assert "public" not in presence.VISIBILITIES


# --- 设置页「在线显示」开关（2026-11-29）----------------------------------------
#
# 用户定：开关在设置页、默认开；关掉后好友看到你离线，**不能邀请你组队、不能申请加入你**；
# 你自己照样能申请加入别人。服务端原有的隐身（presence_visibility='nobody'）这次第一次有了
# 界面，补的是三处缺口：切换时推给好友、组队邀请与申请加入把隐身当离线。


def _vis_row(before: str | None, after: str, *, room_before: str | None = "friends",
             room_after: str = "friends", seen_ago: float | None = 1,
             room_id: int | None = 777, in_match: bool = False,
             friend_code: str | None = "ABCD1234") -> dict:
    """_SET_VISIBILITY 返回的那一行。before 为 None = 这人还没有 presence 行。"""
    return {
        "friend_code": friend_code,
        "prev_presence_visibility": before,
        "prev_room_visibility": None if before is None else room_before,
        "presence_visibility": after,
        "room_visibility": room_after,
        "last_seen_at": None if seen_ago is None else _ago(seen_ago),
        "room_id": room_id,
        "in_match": in_match,
    }


def test_toggle_unchanged_does_not_push() -> None:
    """重复保存同一个值不该扇出（同 should_notify 的底线：不能把事件变成轮询）。"""
    assert presence.visibility_change_payload(_vis_row("friends", "friends")) is None
    assert presence.visibility_change_payload(_vis_row("nobody", "nobody")) is None
    # 没有 presence 行时默认就是 friends —— 存一次默认值不算变化。
    assert presence.visibility_change_payload(_vis_row(None, "friends")) is None


def test_turning_off_pushes_offline_without_room() -> None:
    """关掉：好友马上看到你离线，房间号、对局中一个都不带。"""
    payload = presence.visibility_change_payload(_vis_row("friends", "nobody", in_match=True))
    assert payload == {"t": presence.PRESENCE_EVENT, "friend_code": "ABCD1234",
                       "online": False, "room_id": None, "in_match": False}
    # 从没心跳过的人第一次就设成隐身，同样推一条离线（好友那边要是有缓存也会刷掉）。
    first = presence.visibility_change_payload(_vis_row(None, "nobody"))
    assert first is not None and first["online"] is False


def test_turning_back_on_pushes_online_with_the_room() -> None:
    """再打开：你一直在发心跳、不算「刚上线」，心跳那条路不会推 —— 必须这里推。"""
    payload = presence.visibility_change_payload(_vis_row("nobody", "friends", in_match=True))
    assert payload == {"t": presence.PRESENCE_EVENT, "friend_code": "ABCD1234",
                       "online": True, "room_id": 777, "in_match": True}


def test_turning_back_on_respects_room_visibility_and_ttl() -> None:
    """推送和拉取同口径：房间开关关着就不带房间 / 对局中；心跳过期就算离线。"""
    hidden_room = presence.visibility_change_payload(
        _vis_row("nobody", "friends", room_before="nobody", room_after="nobody", in_match=True))
    assert hidden_room["online"] is True
    assert hidden_room["room_id"] is None and hidden_room["in_match"] is False
    stale = friends.PRESENCE_TTL.total_seconds() + 1
    gone = presence.visibility_change_payload(_vis_row("nobody", "friends", seen_ago=stale))
    assert gone["online"] is False and gone["room_id"] is None


def test_hidden_player_changing_only_the_room_switch_does_not_push() -> None:
    """一直隐身、只改了房间开关：对好友来说你一直是离线，没有可通知的。"""
    row = _vis_row("nobody", "nobody", room_before="friends", room_after="nobody")
    assert presence.visibility_change_payload(row) is None


def test_toggle_without_friend_code_does_not_push() -> None:
    """好友码拿不到（并发注销）只是不推，客户端按好友码认人，没码推了也没用。"""
    assert presence.visibility_change_payload(_vis_row("friends", "nobody", friend_code=None)) is None


def test_set_visibility_pushes_to_friends(monkeypatch) -> None:
    """接线：开关真写进去之后，推送要真的发到好友手上，而且接口返回的是新值。"""
    row = _vis_row("friends", "nobody")

    class _Conn:
        def __init__(self) -> None:
            self.calls: list[tuple] = []

        async def fetchrow(self, sql, *args):
            self.calls.append((sql, args))
            return row

    conn = _Conn()

    class _Pool:
        def acquire(self):
            class _Ctx:
                async def __aenter__(self):
                    return conn

                async def __aexit__(self, *_exc):
                    return False

            return _Ctx()

    monkeypatch.setattr(presence.db, "pool", lambda: _Pool())
    hub = _FakeHub()
    watchers = [uuid.UUID(int=2), uuid.UUID(int=3)]
    _wire_push(monkeypatch, hub, watchers)

    async def _run() -> dict:
        result = await presence.set_visibility(uuid.UUID(int=1), "nobody", "friends")
        await _drain_push()
        return result

    result = asyncio.run(_run())
    assert result == {"presence_visibility": "nobody", "room_visibility": "friends"}
    assert conn.calls[0][0] is presence._SET_VISIBILITY
    assert [pid for pid, _ in hub.sent] == watchers
    assert all(p["online"] is False for _, p in hub.sent)


def test_set_visibility_only_overwrites_the_two_switches() -> None:
    """开关那条 upsert 不许碰心跳的列（反过来那条 _HEARTBEAT 也不碰开关）。

    碰了 last_seen_at 的话，一个已经掉线的人在设置页点一下就会「复活」30 秒。
    """
    update = presence._SET_VISIBILITY.split("do update", 1)[1].split("returning", 1)[0]
    assert "presence_visibility = excluded.presence_visibility" in update
    assert "room_visibility     = excluded.room_visibility" in update
    for column in ("last_seen_at", "room_id", "in_match"):
        assert column not in update, "开关的 upsert 改了心跳的列：%s" % column


class _ConnectedHub:
    def __init__(self, online: set[uuid.UUID]) -> None:
        self.online = online

    def is_online(self, player_id: uuid.UUID) -> bool:
        return player_id in self.online


def test_appears_online_needs_connection_and_visibility(monkeypatch) -> None:
    """组队邀请 / 申请加入用的判据：连着 **且** 没关在线显示。"""
    visible, hidden, gone = uuid.UUID(int=1), uuid.UUID(int=2), uuid.UUID(int=3)
    monkeypatch.setattr(presence, "_hub", lambda: _ConnectedHub({visible, hidden}))
    looked_up: list[uuid.UUID] = []

    async def _visibility(player_id):
        looked_up.append(player_id)
        return {"presence_visibility": "nobody" if player_id == hidden else "friends",
                "room_visibility": "friends"}

    monkeypatch.setattr(presence, "get_visibility", _visibility)
    assert asyncio.run(presence.appears_online(visible)) is True
    assert asyncio.run(presence.appears_online(hidden)) is False
    assert asyncio.run(presence.appears_online(gone)) is False
    assert gone not in looked_up, "真离线的人不用再查库"


def test_invite_paths_use_appears_online() -> None:
    """组队邀请、申请加入两条路都必须走 appears_online，不能退回只看连接。

    退回 `realtime.hub().is_online(...)` 不会报错，只是隐身的人又能被邀请了 ——
    而且「隐身 = 成功、离线 = 不在线」这个差别就是一个探测器。
    """
    from app.routes import join_requests as join_routes
    from app.routes import party as party_routes

    for fn in (party_routes.invite, join_routes.request_join):
        src = inspect.getsource(fn)
        assert "presence.appears_online(target.player_id)" in src, fn.__qualname__
        assert "hub().is_online(target" not in src, fn.__qualname__


# --- 产品决策被钉在结构上 -----------------------------------------------------


def test_no_rejected_status_exists() -> None:
    """已确认：拒绝 = 删记录，不留 'rejected'。

    留 rejected 的话误拒的人永远加不回来。这条决定要么写进 check 约束、
    要么迟早有人顺手加回来。
    """
    match = re.search(r"check \(status in \(([^)]+)\)\)", SQL_005)
    assert match, "找不到 status 的 check 约束"
    assert set(re.findall(r"'(\w+)'", match.group(1))) == {"pending", "accepted"}


def test_quota_has_its_own_log_table() -> None:
    """「拒绝就删记录」的直接代价：配额没有可数的东西了，必须单开日志表。

    漏掉它的症状是配额永远数出 0 —— 代码看起来是写了的，
    但任何人都能无限重发请求，而且不报错。
    """
    assert "create table friend_request_log" in SQL_005
    assert "friend_request_log" in (REPO / "backend" / "app" / "friends.py").read_text(
        encoding="utf-8"
    )


def test_quota_is_not_delegated_to_the_in_process_limiter() -> None:
    """配额判据不能落回 app/rate_limit.py（进程内、重启清零、多 worker 各算各的）。

    friends.py 里出现 rate_limit 就说明有人把业务配额挪回去了。
    心跳那种「防刷接口」的限流在 routes/presence.py，不在这里。
    """
    import ast

    tree = ast.parse((REPO / "backend" / "app" / "friends.py").read_text(encoding="utf-8"))
    # 用 AST 而不是字符串匹配：friends.py 的注释里**故意**提到 rate_limit
    # （就是那条"不要用它"的说明）。按字符串判会把注释当成违规，
    # 于是这条门禁的第一反应是被人删掉 —— 假红和假绿一样有害。
    imported: set[str] = set()
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            imported.update(a.name.split(".")[0] for a in node.names)
        elif isinstance(node, ast.ImportFrom):
            imported.update(a.name for a in node.names)
            if node.module:
                imported.add(node.module.split(".")[0])
    assert "rate_limit" not in imported, "friends.py 不该 import rate_limit"


def test_friend_limit_is_one_hundred() -> None:
    assert friends.MAX_FRIENDS == 100


# --- 数据库硬规则 -------------------------------------------------------------


@pytest.mark.parametrize("table", NEW_TABLES)
def test_every_new_table_enables_rls(table: str) -> None:
    """database/README.md 的硬规则：所有表一律开 RLS 且默认零 policy。

    漏一张就是通过 Data API 谁都能读 —— 而 Supabase 建项目时
    `Automatically expose new tables` 的默认值恰好是开着的。
    """
    assert "alter table %s enable row level security" % table in SQL_005
    assert "create policy" not in SQL_005


@pytest.mark.parametrize("table", NEW_TABLES)
def test_new_tables_are_registered_for_schema_inspection(table: str) -> None:
    """db.EXPECTED_TABLES 必须包含新表。

    它是 /v1/debug/schema 的判据 —— 漏登记就等于那张表的 RLS 状态没人检查，
    而这正是 db.py 里那句注释警告的事。**这条差点被漏掉过。**
    """
    from app import db

    assert table in db.EXPECTED_TABLES


def test_migration_only_adds_tables() -> None:
    """005 不许改动 001–004 建的东西。编号只增不改（database/README.md）。

    alter table 出现在这个文件里就是危险信号：本批次只加新表。
    """
    assert "alter table" in SQL_005  # enable row level security 用的
    for line in SQL_005.splitlines():
        stripped = line.strip()
        if stripped.startswith("alter table"):
            assert "enable row level security" in stripped, (
                "005 只应通过 alter table 开 RLS，不应修改既有表：%s" % stripped
            )


# --- 最近一起玩过（批次 3）---------------------------------------------------


def test_room_visits_table_is_registered_and_locked_down() -> None:
    from app import db

    assert "player_room_visits" in db.EXPECTED_TABLES
    assert "alter table player_room_visits enable row level security" in SQL_006
    assert "create policy" not in SQL_006


def test_room_visits_migration_only_adds_a_table() -> None:
    """006 不许改动 001–005 建的东西。编号只增不改。"""
    for line in SQL_006.splitlines():
        stripped = line.strip()
        if stripped.startswith("alter table"):
            assert "enable row level security" in stripped, stripped


def test_recent_players_requires_both_sides() -> None:
    """🔴 「最近同玩」的关联必须是**双向**的。

    这条是整个批次 3 唯一的防伪造机制：只有两边都留下访问记录、
    且时间窗重叠才算。改成单边匹配的话，谎报房间号就能把自己塞进
    陌生人的列表 = 定向骚扰入口 —— 而且不会报错。

    所以判据钉在 SQL 上：必须 join 到 my_visits、必须比时间区间、
    必须排掉自己。
    """
    sql = friends._RECENT_PLAYERS
    assert "join my_visits m" in sql, "关联必须 join 到我自己的访问记录（双向要求）"
    assert "tstzrange" in sql and "&&" in sql, "必须比较时间区间是否重叠"
    assert "v.player_id <> $1" in sql, "必须排掉自己"


@pytest.mark.parametrize(
    "must_exclude, why",
    [
        ("player_friendships", "已经是好友或有待处理请求的人不该再出现在加人列表里"),
        ("player_blocks", "互相拉黑的人绝不能出现"),
        ("presence_visibility", "设了隐身的人不该还能从这里被翻出来"),
    ],
)
def test_recent_players_excludes(must_exclude: str, why: str) -> None:
    assert must_exclude in friends._RECENT_PLAYERS, why


def test_recent_players_has_bounds() -> None:
    """响应体必须有上界，时间窗必须有限 —— 否则「最近」会翻到开服第一天。"""
    assert "limit $3" in friends._RECENT_PLAYERS
    assert friends.RECENT_LIMIT <= 50
    assert 1 <= friends.RECENT_WINDOW_DAYS <= 30


def test_left_at_null_is_treated_as_still_inside() -> None:
    """未闭合的访问记录（客户端崩溃/被杀）必须当成「还在里面」。

    查询里少一处 coalesce，那些记录就会被整个漏掉 ——
    表现是「明明一起打了一局，列表里没有他」，而且不报错。
    """
    assert friends._RECENT_PLAYERS.count("coalesce(") >= 3


# --- 路由接线 -----------------------------------------------------------------


EXPECTED_ROUTES = {
    "/v1/me/friends": {"get"},
    "/v1/me/friends/requests": {"get", "post"},
    "/v1/me/friends/requests/{code}": {"delete"},
    "/v1/me/friends/requests/{code}/accept": {"post"},
    "/v1/me/friends/{code}": {"delete"},
    "/v1/me/recent-players": {"get"},
    "/v1/me/blocks": {"get", "post"},
    "/v1/me/blocks/{code}": {"delete"},
    "/v1/me/presence": {"put"},
    "/v1/me/presence/visibility": {"get", "put"},
}


def test_all_routes_are_registered() -> None:
    paths = app.openapi()["paths"]
    for path, methods in EXPECTED_ROUTES.items():
        assert path in paths, "路由没注册：%s" % path
        assert set(paths[path]) >= methods, "%s 缺方法：%s" % (path, methods - set(paths[path]))


def test_heartbeat_accepts_room_started_from_older_clients() -> None:
    """9.28 到 9.29 之间出的包，心跳会多带一个 room_started（2026-09-29 已撤掉）。

    必须照收、直接丢掉，**不能回 422**：那些包还在人手里，心跳被拒 = 他们在好友那边
    一直显示离线。HeartbeatBody 要是哪天改成 extra="forbid"，这条会先红。
    """
    from app.routes.presence import HeartbeatBody

    body = HeartbeatBody.model_validate({"room_id": 123, "room_started": True})
    assert body.room_id == 123
    assert "room_started" not in body.model_dump()


def test_no_endpoint_returns_a_top_level_array() -> None:
    """任何接口都不许返回顶层 JSON 数组。

    **这不是风格问题，是一个静默失效**：客户端的 AccountManager._request
    解析响应体时只接受 Dictionary（`typeof(json.data) == TYPE_DICTIONARY`），
    顶层数组会被丢成 `{}` —— 好友列表变成空，不报错、不崩溃。

    顺带也保住了扩展性：顶层数组以后要加分页/总数就得破坏性改接口。
    """
    paths = app.openapi()["paths"]
    offenders = []
    for path, methods in paths.items():
        for method, spec in methods.items():
            for status, resp in (spec.get("responses") or {}).items():
                schema = ((resp.get("content") or {}).get("application/json") or {}).get(
                    "schema"
                ) or {}
                if schema.get("type") == "array":
                    offenders.append("%s %s -> %s" % (method.upper(), path, status))
    assert not offenders, "这些接口返回顶层数组，客户端会静默收到空：%s" % offenders


def test_every_rejection_code_has_a_status() -> None:
    """friends.py 里 raise 的每一个 code 都必须在 _STATUS_BY_CODE 里登记。

    漏登记的会静默落到 400。对「配额超了」这种应当是 429 的情况，
    客户端就没法区分「我填错了」和「我发太多了」—— 而这不会报错。
    """
    source = (REPO / "backend" / "app" / "friends.py").read_text(encoding="utf-8")
    raised = set(re.findall(r'FriendsRejected\(\s*"(\w+)"', source))
    assert raised, "没扫到任何 FriendsRejected，正则可能过期了"
    missing = raised - set(_STATUS_BY_CODE)
    assert not missing, "这些拒绝码没登记状态码：%s" % sorted(missing)


def test_status_map_has_no_dead_entries() -> None:
    """反过来：登记了但没人 raise 的条目要删掉，否则这张表会烂掉。"""
    source = (REPO / "backend" / "app" / "friends.py").read_text(encoding="utf-8")
    raised = set(re.findall(r'FriendsRejected\(\s*"(\w+)"', source))
    # bad_friend_code 由路由层的长度校验产生，不经过 FriendsRejected。
    dead = set(_STATUS_BY_CODE) - raised - {"bad_friend_code"}
    assert not dead, "这些条目已经没人用了：%s" % sorted(dead)


# --- 公开视图上的关系字段 -----------------------------------------------------


def test_optional_claims_returns_none_without_header() -> None:
    """没有 Authorization 头 = 匿名，不是错误。

    这个接口是**公开视图**，身份只是增强。
    """
    import asyncio

    from app.routes.me import optional_claims

    assert asyncio.run(optional_claims(None)) is None
    assert asyncio.run(optional_claims("")) is None


@pytest.mark.parametrize(
    "header", ["Basic abc", "Bearer", "Bearer ", "garbage", "bearer"]
)
def test_optional_claims_returns_none_for_malformed_header(header: str) -> None:
    """畸形的头一律当匿名。**不抛异常、不 401。**"""
    import asyncio

    from app.routes.me import optional_claims

    assert asyncio.run(optional_claims(header)) is None


def test_optional_claims_never_raises() -> None:
    """静态断言：optional_claims 里不许有 raise。

    它的全部价值就是「永不抛异常」—— 一旦有人往里加一个 raise，
    带着过期令牌的玩家点开别人资料页会看到整页失败，
    而那看起来完全不像是这个函数造成的。

    用 AST 而不是读文档：注释会过期，这条不会。
    """
    import ast

    tree = ast.parse((REPO / "backend" / "app" / "routes" / "me.py").read_text(
        encoding="utf-8"))
    target = None
    for node in ast.walk(tree):
        if isinstance(node, ast.AsyncFunctionDef) and node.name == "optional_claims":
            target = node
    assert target is not None, "找不到 optional_claims —— 测试的锚点过期了"
    raises = [n for n in ast.walk(target) if isinstance(n, ast.Raise)]
    assert not raises, "optional_claims 里出现了 raise，它必须永不抛异常"


def test_anonymous_public_view_has_no_relation_key() -> None:
    """匿名调用者拿不到 relation 键 —— 不是「有键但为 null」。

    与 docs/玩家资料系统设计.md 第六节第 1 条同一条纪律：
    裁剪在服务端做，隐藏的字段连键都不出现。
    """
    from app.routes.profile import PublicProfileResponse

    body = PublicProfileResponse(
        friend_code="7K2M9Q4B", player_name="Leno", avatar="preset:avatar_001",
        avatar_frame="preset:frame_default", days_since_created=1,
    ).model_dump(exclude_none=True)
    assert "relation" not in body


def test_relation_values_match_between_backend_and_response_model() -> None:
    """friends.relation_to 返回的取值必须与响应模型注释里列的那一组一致。

    两边漂了不报错：客户端按注释写 if/else，遇到没列出的值就走到 else，
    于是按钮显示成「加好友」——而对方其实已经是好友了。
    """
    import ast

    source = (REPO / "backend" / "app" / "friends.py").read_text(encoding="utf-8")
    tree = ast.parse(source)
    target = None
    for node in ast.walk(tree):
        if isinstance(node, ast.AsyncFunctionDef) and node.name == "relation_to":
            target = node
    assert target is not None
    # 只走「返回值分支」，不进条件表达式。
    #
    # 两个坑都踩过：直接看 Return.value 会漏掉三元表达式返回的
    # pending_out / pending_in；而无脑 ast.walk(Return) 又会把条件里的
    # row["requested_by"] 那个字典键也收进来。所以要显式递归 IfExp 的
    # body / orelse，跳过 test。
    def value_strings(node: ast.AST) -> set[str]:
        if isinstance(node, ast.Constant) and isinstance(node.value, str):
            return {node.value}
        if isinstance(node, ast.IfExp):
            return value_strings(node.body) | value_strings(node.orelse)
        return set()

    returned: set[str] = set()
    for node in ast.walk(target):
        if isinstance(node, ast.Return) and node.value is not None:
            returned |= value_strings(node.value)
    documented = {"none", "pending_out", "pending_in", "friends", "blocked", "self"}
    assert returned == documented, "relation_to 的取值与文档不一致：%s" % sorted(returned)


# --- 好友码归一 ---------------------------------------------------------------


@pytest.mark.parametrize("raw", ["7k2m9q4b", " 7K2M9Q4B ", "7K2m9Q4b"])
def test_friend_code_is_case_and_space_insensitive(raw: str) -> None:
    """玩家会照着截图手抄，不该因为按了大写锁或多打一个空格失败。库里一律大写（004）。"""
    assert _norm(raw) == "7K2M9Q4B"


# --- 启动自检（app/schema_check.py）-------------------------------------------
#
# 它存在的理由：漏跑迁移在这个项目里已经发生三次（10-07 的 030、10-11 的 032，
# 031 可能也没跑），每次都是「玩家先踩到 HTTP 500，再回头查」。
# 自检把代价挪到部署那一刻。但自检本身也得有人验 —— 否则它只是另一处假绿。


def test_schema_check_prepares_the_statements_actually_in_use() -> None:
    """🔴 自检必须 prepare「模块真正在用的那条 SQL」，不能自己抄一份。

    抄一份的话，业务 SQL 加了新列而自检那份没跟着改 —— 自检照样绿，
    而线上照样 500。这正是它要防的那类事故，不能在它自己身上重演。
    """
    from app import schema_check

    registry = dict(schema_check._PREPARED)
    assert registry["friends._LIST_FRIENDS"] is friends._LIST_FRIENDS
    assert registry["presence._HEARTBEAT"] is presence._HEARTBEAT
    assert registry["presence._SET_VISIBILITY"] is presence._SET_VISIBILITY


def test_schema_check_covers_the_column_that_broke_production() -> None:
    """10-11 那次 500 的那一列必须在自检覆盖范围内。"""
    from app import schema_check

    covered = " ".join(sql for _, sql in schema_check._PREPARED)
    assert "in_match" in covered, "032 加的那一列没被任何一条自检语句引用"


def test_schema_check_probes_what_prepare_cannot_see() -> None:
    """prepare 只校验名字解析，看不见 check 约束有没有放宽（030 就是这种）。

    所以第二类探针必须覆盖 030 —— 它是 10-07 那次 500 的根因，
    症状和 10-11 这次**完全一样**，但 prepare 抓不到。
    """
    from app import schema_check

    labels = " ".join(label for label, _, _ in schema_check._PROBES)
    assert "030" in labels


def test_schema_check_never_blocks_startup(monkeypatch) -> None:
    """自检自己出错不许把服务拖垮 —— 它在启动路径上。

    结构不对时拒绝启动没有收益：受影响的接口照样不可用，却把登录 / 聊天 / 匹配
    一起拖下水（同 main.py 那条「配置没填也让它起来」）。
    """
    from app import db as _db
    from app import schema_check

    monkeypatch.setattr(_db, "is_connected", lambda: True)

    def _boom():
        raise RuntimeError("pool exploded")

    monkeypatch.setattr(_db, "pool", _boom)
    # 不抛就算过；返回空表示「没能核对」，不是「一切正常」。
    assert asyncio.run(schema_check.verify()) == []


def test_schema_check_is_quiet_without_a_database() -> None:
    """没连库（骨架模式）时不该报一堆缺失 —— 那不是结构问题。"""
    from app import schema_check

    assert asyncio.run(schema_check.verify()) == []
