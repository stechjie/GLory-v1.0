"""聊天表情（2026-11-30，app/stickers.py，docs/聊天系统设计.md「表情」一节）。

不连数据库（同 test_chat / test_world 的分工）：清单、归属判定、私聊与世界频道的接线、出战名片、迁移文本。

最要紧的几条，失败模式都**不会报错**：
  1. 🔴 没解锁的表情必须在**服务端**被拒：客户端只是把它灰掉，改过的客户端照样能发任意 id。
  2. body 由服务端写成「[表情：xx]」，不采用客户端传的那段 —— 旧客户端靠它看懂，
     也不给「表情 + 任意文字」留口子。
  3. 出战名片带上能用的表情 id；房间里发表情只认它（战斗服务器查不了归属表）。
  4. 048 迁移放行 sticker：漏了的症状是发表情 HTTP 500。

跑（从 backend/ 目录）：
    python -m pytest -q tests/test_stickers.py
"""

from __future__ import annotations

import datetime as dt
import json
import pathlib
import re
import uuid
from dataclasses import dataclass

import pytest
from fastapi.testclient import TestClient

from app import chat, db, loadout, players, realtime, shop, stickers, trial, world_chat
from app.config import get_settings
from app.jwt_verify import Claims, TokenError
from app.main import app
from app.routes import chat as chat_routes
from app.routes import me as me_routes
from app.routes import world as world_routes
from app.routes import ws as ws_routes

REPO = pathlib.Path(__file__).resolve().parents[2]
SQL_048 = (REPO / "database" / "048_chat_sticker.sql").read_text(encoding="utf-8")
CATALOG = json.loads((REPO / "data" / "stickers.json").read_text(encoding="utf-8"))
STICKER_GD = (REPO / "scripts" / "multiplayer" / "StickerCatalog.gd").read_text(encoding="utf-8")
CARD_GD = (REPO / "scripts" / "multiplayer" / "BattleCard.gd").read_text(encoding="utf-8")

PLAYER_A = uuid.UUID("11111111-1111-1111-1111-111111111111")
PLAYER_B = uuid.UUID("22222222-2222-2222-2222-222222222222")
CODE_A = "AAAA2222"
CODE_B = "BBBB3333"
_WHEN = dt.datetime(2026, 11, 30, 12, 0, tzinfo=dt.UTC)

FREE_ID = 1      # sticker_001 不在 data/shop.json 里 = 人人免费
LOCKED_ID = 2    # sticker_002 在 data/shop.json 里（enabled=false）= 要归属


def _sql_code(sql: str) -> str:
    return "\n".join(line.split("--", 1)[0] for line in sql.splitlines())


@dataclass
class _FakePlayer:
    player_id: uuid.UUID
    player_name: str
    friend_code: str


_KNOWN = {
    "auth-a": _FakePlayer(PLAYER_A, "阿甲", CODE_A),
    "auth-b": _FakePlayer(PLAYER_B, "阿乙", CODE_B),
}


class _FakeVerifier:
    accept = {"token-a": "auth-a", "token-b": "auth-b"}

    async def verify(self, token: str) -> Claims:
        uid = self.accept.get(token)
        if uid is None:
            raise TokenError("令牌校验失败")
        return Claims(auth_uid=uid, is_anonymous=True, expires_at=0)


@pytest.fixture
def wired(monkeypatch: pytest.MonkeyPatch):
    # 单设备登录的会话检查（app/login_sessions.py）要查库，这里一律放行 —— 同 test_loadout 的 wired。
    from app import login_sessions

    async def _valid_session(*_args):
        return None

    monkeypatch.setattr(login_sessions, "require", _valid_session)
    monkeypatch.setenv("GLORY_DISABLE_INSTANCE_LOCK", "true")
    monkeypatch.setenv("GLORY_SUPABASE_URL", "https://example.supabase.co")
    monkeypatch.setenv("GLORY_DATABASE_URL", "")
    get_settings.cache_clear()
    monkeypatch.setattr(db, "is_connected", lambda: True)
    monkeypatch.setattr(me_routes, "get_verifier", _FakeVerifier)
    monkeypatch.setattr(ws_routes, "get_verifier", _FakeVerifier)

    async def _lookup(auth_uid: str):
        return _KNOWN.get(auth_uid)

    monkeypatch.setattr(players, "get_by_auth_uid", _lookup)
    owned: set[str] = set()

    async def _usable(player_id):
        return set(owned)

    monkeypatch.setattr(trial, "read_usable", _usable)
    realtime.reset_hub()
    world_chat.reset_channel()
    chat_routes._send_limiter.reset()
    world_routes._cooldown.reset()
    world_routes._global.reset()
    yield owned
    realtime.reset_hub()
    world_chat.reset_channel()
    chat_routes._send_limiter.reset()
    world_routes._cooldown.reset()
    world_routes._global.reset()
    get_settings.cache_clear()


def _auth(token: str) -> dict[str, str]:
    return {"Authorization": "Bearer %s" % token}


def _fake_send(calls: list):
    async def _send(sender_id, target_code, body, client_msg_id, kind="text", payload=None):
        calls.append((body, kind, payload))
        return chat.SendResult(
            message=chat.Message(41, sender_id, body, _WHEN, kind, payload), deliver_to=None)

    return _send


def _post_dm(client: TestClient, payload, body: str = "") -> object:
    return client.post("/v1/me/chats/%s/messages" % CODE_B, headers=_auth("token-a"), json={
        "body": body, "client_msg_id": str(uuid.uuid4()), "kind": "sticker", "payload": payload})


# --- 清单 ---------------------------------------------------------------------


def test_catalog_ids_are_positive_unique_and_named() -> None:
    ids = [int(s["id"]) for s in CATALOG["stickers"]]
    assert ids and all(i > 0 for i in ids)
    assert len(ids) == len(set(ids))
    content_ids = [s["content_id"] for s in CATALOG["stickers"]]
    assert len(content_ids) == len(set(content_ids))
    for raw in CATALOG["stickers"]:
        assert raw["name"].strip() and raw["name_en"].strip()
        assert str(raw["source"]).startswith("res://assets/ui/stickers/")
        assert (REPO / str(raw["source"]).removeprefix("res://")).is_file(), raw["source"]


def test_body_text_fits_the_world_constraint() -> None:
    """body 要放得进 048 给 sticker 的那条 1–32 字约束，否则世界频道发这个表情 500。"""
    upper = int(re.search(r"kind = 'sticker' and char_length\(body\) between 1 and (\d+)", SQL_048).group(1))
    for sticker in stickers.all_stickers():
        text = stickers.body_text(sticker)
        assert 1 <= len(text) <= upper, text


def test_catalog_fits_in_the_battle_card() -> None:
    assert len(stickers.all_stickers()) <= stickers.MAX_CARD_STICKERS


def test_free_and_locked_follow_the_shop_catalog() -> None:
    """要不要解锁只看商城目录：sticker_002 在 data/shop.json 里，sticker_001 不在。"""
    assert not shop.requires_entitlement(stickers.get(FREE_ID).content_id)
    assert shop.requires_entitlement(stickers.get(LOCKED_ID).content_id)
    assert shop.content_item(stickers.get(LOCKED_ID).content_id).kind == "sticker"
    assert stickers.usable_ids(set()) == [FREE_ID]
    assert stickers.usable_ids({"sticker_002"}) == [FREE_ID, LOCKED_ID]


@pytest.mark.parametrize("payload", [None, {}, {"sticker_id": 0}, {"sticker_id": -1},
                                     {"sticker_id": "1"}, {"sticker_id": True}, {"sticker_id": 1.0}])
def test_parse_payload_rejects_junk(payload) -> None:
    with pytest.raises(stickers.StickerRejected) as exc:
        stickers.parse_payload(payload)
    assert exc.value.status == 400


def test_client_catalog_reads_the_same_file_and_kind() -> None:
    """客户端 / 战斗服务器读同一份清单、认同一个类型词。分开改不会报错，只会收不到。"""
    assert 'const CATALOG_PATH := "res://data/stickers.json"' in STICKER_GD
    assert 'const KIND := "%s"' % chat.STICKER_KIND in STICKER_GD


# --- 私聊 ---------------------------------------------------------------------


def test_dm_sticker_body_is_written_by_the_server(wired, monkeypatch: pytest.MonkeyPatch) -> None:
    calls: list = []
    monkeypatch.setattr(chat, "send", _fake_send(calls))
    with TestClient(app) as client:
        r = _post_dm(client, {"sticker_id": FREE_ID, "extra": "x" * 50}, body="夹带的一段话")
    assert r.status_code == 200, r.text
    body, kind, payload = calls[0]
    assert kind == "sticker"
    assert payload == {"sticker_id": FREE_ID}, "payload 只留 id，别的字段一律丢掉"
    assert body == "[表情：%s]" % stickers.get(FREE_ID).name, "body 是服务端写的，不是客户端那段"
    assert r.json()["message"]["kind"] == "sticker"


def test_dm_locked_sticker_is_refused_until_owned(wired, monkeypatch: pytest.MonkeyPatch) -> None:
    """🔴 客户端灰掉不算数，服务端必须拒。"""
    calls: list = []
    monkeypatch.setattr(chat, "send", _fake_send(calls))
    with TestClient(app) as client:
        locked = _post_dm(client, {"sticker_id": LOCKED_ID})
        assert locked.status_code == 403
        assert locked.headers["X-Glory-Reason"] == "sticker_locked"
        assert not calls
        wired.add("sticker_002")
        assert _post_dm(client, {"sticker_id": LOCKED_ID}).status_code == 200
    assert calls[0][2] == {"sticker_id": LOCKED_ID}


def test_dm_unknown_sticker_is_400(wired, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(chat, "send", _fake_send([]))
    with TestClient(app) as client:
        r = _post_dm(client, {"sticker_id": 9999})
    assert r.status_code == 400
    assert r.headers["X-Glory-Reason"] == "sticker_unknown"


def test_my_stickers_lists_only_usable(wired) -> None:
    with TestClient(app) as client:
        assert client.get("/v1/me/stickers", headers=_auth("token-a")).json() == {"usable": [FREE_ID]}
        wired.add("sticker_002")
        assert client.get("/v1/me/stickers", headers=_auth("token-a")).json() == {
            "usable": [FREE_ID, LOCKED_ID]}


# --- 世界频道 -----------------------------------------------------------------


def test_world_sticker_shares_the_cooldown(wired, monkeypatch: pytest.MonkeyPatch) -> None:
    """表情和文字是同一张嘴：发完表情紧接着发文字要吃同一条 8 秒 CD。"""
    calls: list = []

    async def _post(player, body, client_msg_id, kind="text", payload=None):
        calls.append((body, kind, payload))
        return world_chat.WorldMessage(len(calls), player.player_id, player.friend_code, player.player_name,
                                       "", "", body, _WHEN, kind, payload), True

    monkeypatch.setattr(world_chat, "post", _post)
    with TestClient(app) as client:
        first = client.post("/v1/world/messages", headers=_auth("token-a"), json={
            "body": "", "client_msg_id": str(uuid.uuid4()), "kind": "sticker",
            "payload": {"sticker_id": FREE_ID}})
        assert first.status_code == 200, first.text
        assert calls[0] == ("[表情：%s]" % stickers.get(FREE_ID).name, "sticker", {"sticker_id": FREE_ID})
        second = client.post("/v1/world/messages", headers=_auth("token-a"), json={
            "body": "紧接着一句", "client_msg_id": str(uuid.uuid4())})
        assert second.status_code == 429


def test_world_locked_sticker_is_refused(wired, monkeypatch: pytest.MonkeyPatch) -> None:
    async def _post(*_args, **_kw):  # pragma: no cover - 走到这里就是放过了没解锁的表情
        raise AssertionError("没解锁的表情不该写进世界频道")

    monkeypatch.setattr(world_chat, "post", _post)
    with TestClient(app) as client:
        r = client.post("/v1/world/messages", headers=_auth("token-a"), json={
            "body": "", "client_msg_id": str(uuid.uuid4()), "kind": "sticker",
            "payload": {"sticker_id": LOCKED_ID}})
    assert r.status_code == 403
    assert r.headers["X-Glory-Reason"] == "sticker_locked"


# --- 迁移 ---------------------------------------------------------------------


def test_048_allows_sticker_on_both_tables() -> None:
    code = _sql_code(SQL_048)
    assert re.search(r"chat_message_kind_allowed\s+check\s*\(kind in \([^)]*'sticker'", code)
    assert re.search(r"world_kind_allowed check \(kind in \([^)]*'sticker'", code)
    # 033 的两种类型不能在重写约束时被丢掉。
    for kind in ("'text'", "'room_invite'", "'party_invite'", "'voice'"):
        assert kind in code.split("world_messages", 1)[0], kind
    assert "kind = 'voice' and char_length(body) between 1 and 32" in code


# --- 出战名片 -----------------------------------------------------------------


def _loadout(**over) -> loadout.Loadout:
    base = dict(player_id=str(PLAYER_A), friend_code=CODE_A, player_name="阿甲",
                avatar="preset:avatar_001", avatar_frame="", pet="", races=["god", "dark", "undead", "human"])
    base.update(over)
    return loadout.Loadout(**base)


def test_card_carries_usable_stickers_only_when_there_are_some() -> None:
    assert "stickers" not in loadout.card_payload(_loadout())
    assert loadout.card_payload(_loadout(stickers=(1, 2)))["stickers"] == [1, 2]


def test_battle_server_reads_the_same_card_field() -> None:
    """字段名两边一致：这边叫 stickers、那边取别的名字的话，房间里谁都发不了表情，不报错。"""
    assert 'card.get("stickers"' in CARD_GD
    max_gd = int(re.search(r"const MAX_CARD_STICKERS\s*:=\s*(\d+)", CARD_GD).group(1))
    assert max_gd == stickers.MAX_CARD_STICKERS
