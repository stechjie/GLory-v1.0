"""网页后台的业务（docs/运营后台设计.md，database/018_admin.sql）。

## 只套一层，不另写规则

发钻石 → 009 grant_diamonds；发黄金 → 018 grant_coin；发邮件 / 撤回 → 012 send_mail / send_mail_all /
withdraw_mail；封号 / 解封 → 016 ban_player / unban_player；公告 → 008 那张表。
**钱包、邮件、封号的规则都在那些函数里**，这里只加：谁能做、要不要第二个人批、记一笔操作记录。

## 发钱要第二个人批（2026-09-24 拍板）

发钻石 / 黄金、带附件的邮件：先落成一条 admin_requests（pending），另一个管理员点「批准」时
**在同一个事务里**改状态 + 执行 + 记操作记录。封号、公告、没附件的邮件不用批（随时能撤）。

## 找人只认好友码和完整编号

昵称不唯一（一大半人叫 Player），按昵称只给候选列表，**动手之前页面必须先点开那个人**
（接口都按 player_id 收，不收昵称）。
"""

from __future__ import annotations

import asyncio
import dataclasses
import datetime as dt
import hashlib
import json
import logging
import re
import uuid
from collections.abc import Sequence
from typing import Any

import asyncpg
import httpx

from app import (analytics, announcements, bans, db, iap, iap_google, iap_steam, mail, ranked, realtime,
                 redeem, sanctions, season_pass, service_control, shop, steam, world_chat)
from app.admin_auth import Admin
from app.config import get_settings

log = logging.getLogger("glory.admin")


class AdminRejected(RuntimeError):
    """业务上不行。message 直接显示在后台页面上。status 给路由层用。"""

    def __init__(self, message: str, status: int = 400) -> None:
        super().__init__(message)
        self.message = message
        self.status = status


FRIEND_CODE_RE = re.compile(r"[2-9A-HJKMNP-Z]{8}")

# 单笔上限：防手滑（500 多打两个 0）。与 012 邮件附件的上限一致。
GRANT_LIMITS = {"grant_diamonds": 100_000, "grant_coin": 1_000_000}
GRANT_NAMES = {"grant_diamonds": "钻石", "grant_coin": "黄金"}


def _jsonable(value: Any) -> Any:
    if isinstance(value, dt.datetime):
        return value.astimezone(dt.UTC).isoformat()
    if isinstance(value, uuid.UUID):
        return str(value)
    return value


def _row(record: asyncpg.Record) -> dict:
    out = {k: _jsonable(v) for k, v in dict(record).items()}
    for key in ("payload", "detail", "result", "evidence"):
        if isinstance(out.get(key), str):
            out[key] = json.loads(out[key])
    return out


async def _audit(conn: asyncpg.Connection, admin: Admin, action: str, player_id: uuid.UUID | None,
                 detail: dict, ok: bool = True) -> None:
    await conn.execute(
        "insert into admin_audit (admin_name, action, player_id, detail, ok) values ($1, $2, $3, $4::jsonb, $5)",
        admin.name, action, player_id, json.dumps(detail, ensure_ascii=False, default=str), ok)


async def _live_friend_code(conn: asyncpg.Connection, player_id: uuid.UUID) -> str:
    code = await conn.fetchval(
        "select friend_code from players where player_id = $1 and deleted_at is null", player_id)
    if code is None:
        raise AdminRejected("没有这个玩家，或者他已经注销了", 404)
    return str(code)


def _require_text(value: str, what: str, limit: int) -> str:
    text = (value or "").strip()
    if not text:
        raise AdminRejected("%s不能空" % what)
    if len(text) > limit:
        raise AdminRejected("%s最多 %d 个字，现在是 %d 个" % (what, limit, len(text)))
    return text


# --- 找人 -----------------------------------------------------------------------


_PLAYER_COLUMNS = ("select player_id, friend_code, player_name, created_at, last_seen_at, deleted_at"
                   " from players")


async def search_players(query: str) -> list[dict]:
    q = (query or "").strip()
    if not q:
        return []
    async with db.pool().acquire() as conn:
        if FRIEND_CODE_RE.fullmatch(q.upper()):
            rows = await conn.fetch(_PLAYER_COLUMNS + " where friend_code = $1", q.upper())
        else:
            try:
                pid = uuid.UUID(q)
            except ValueError:
                pid = None
            if pid is not None:
                rows = await conn.fetch(_PLAYER_COLUMNS + " where player_id = $1", pid)
            else:
                # 昵称只给候选。% 和 _ 转义掉，免得「100%」匹配出一大片。
                pattern = "%" + re.sub(r"([\\%_])", r"\\\1", q[:24]) + "%"
                rows = await conn.fetch(
                    _PLAYER_COLUMNS + " where player_name ilike $1 escape '\\'"
                    " order by last_seen_at desc limit 20", pattern)
    return [_row(r) for r in rows]


async def player_detail(player_id: uuid.UUID) -> dict:
    async with db.pool().acquire() as conn:
        base = await conn.fetchrow(_PLAYER_COLUMNS + " where player_id = $1", player_id)
        if base is None:
            raise AdminRejected("没有这个玩家", 404)
        wallet = await shop.read_wallet_in(conn, player_id)
        live = await bans.live_ban(conn, player_id)
        ban_rows = await conn.fetch(
            "select ban_id, created_at, ends_at, reason, note, actor, revoked_at, revoked_by, revoke_note"
            " from player_bans where player_id = $1 order by ban_id desc", player_id)
        ledger = await conn.fetch(
            "select id, created_at, currency, delta, balance_after, source, actor, note, order_id, mail_id"
            " from wallet_ledger where player_id = $1 order by id desc limit 50", player_id)
        orders = await conn.fetch(
            "select order_id, created_at, item_id, currency, price_snapshot, status, source"
            " from shop_orders where player_id = $1 order by created_at desc limit 50", player_id)
        owned = await conn.fetch(
            "select item_id, source, granted_at, revoked_at from player_entitlements"
            " where player_id = $1 order by granted_at", player_id)
        mails = await conn.fetch(
            "select m.mail_id, m.created_at, m.expires_at, m.title_zh, m.diamond, m.coin, m.items, m.actor,"
            "       m.withdrawn_at, m.problem, s.read_at, s.claimed_at, s.deleted_at"
            " from mails m left join mail_states s on s.mail_id = m.mail_id and s.player_id = $1"
            " where m.player_id = $1 order by m.mail_id desc limit 50", player_id)
        ranked_row = await conn.fetchrow(
            "select season, score, games, wins from player_ranked where player_id = $1", player_id)
        credit = await _credit_view(conn, player_id)
        matches = await conn.fetch(
            "select r.match_uid, r.mode, r.ended_at, r.outcome, r.rounds, s.team, s.was_ai, s.online_at_end"
            " from match_seats s join match_records r on r.match_uid = s.match_uid"
            " where s.player_id = $1 order by r.ended_at desc limit 20", player_id)
        audit = await conn.fetch(
            "select audit_id, at, admin_name, action, detail, ok from admin_audit"
            " where player_id = $1 order by audit_id desc limit 50", player_id)
        # 019（世界频道、禁言、举报）没跑时这三样是空的，玩家页其余部分照常。
        mutes = await _optional(conn,
            "select mute_id, scope, created_at, ends_at, reason, note, actor, revoked_at, revoked_by, revoke_note"
            " from player_mutes where player_id = $1 order by mute_id desc", player_id)
        reports_against = await _optional(conn, _REPORT_COLUMNS
            + " where r.target_id = $1 order by r.report_id desc limit 20", player_id)
        world_recent = await _optional(conn,
            "select message_id, body, sender_name, created_at, hidden_at, hidden_by, hidden_reason"
            " from world_messages where sender_id = $1 order by message_id desc limit 30", player_id)
        mute = await world_chat.live_mute(conn, player_id) if mutes else None
        # 025（运营数据）没跑时空着。
        tag = await _optional(conn,
            "select kind, note, tagged_by, tagged_at from analytics_account_tags where player_id = $1", player_id)
        # 040（充值）没跑时空着。付款凭证本身不给页面看（拿它能查这笔付款，算半个凭证），只说有没有。
        iap_orders = await _optional(conn, _IAP_ORDER_COLUMNS
            + " where o.player_id = $1 order by o.created_at desc limit 50", player_id)
        refunds = await _optional(conn,
            "select count(*) as n from iap_orders where player_id = $1 and status = 'refunded'", player_id)
        # 043 / 044 没跑时空着。客服最常被问的是「我邀请了人怎么没钻石」—— 答案在 skipped 里。
        invited_by = await _optional(conn,
            "select p.friend_code, p.player_name, i.bound_at, i.rewarded_at, i.inviter_skipped"
            " from player_invites i join players p on p.player_id = i.inviter where i.invitee = $1", player_id)
        invites_out = await _optional(conn,
            "select count(*) as bound, count(rewarded_at) as rewarded,"
            "       count(inviter_mail) as paid,"
            "       count(*) filter (where inviter_skipped = 'capped') as capped"
            " from player_invites where inviter = $1", player_id)
        redeemed = await _optional(conn,
            "select c.claimed_at, r.code, r.campaign, c.mail_id"
            " from redeem_claims c join redeem_codes r on r.code_id = c.code_id"
            " where c.player_id = $1 order by c.claimed_at desc limit 50", player_id)
        # 049 没跑时空着。客服问「我的 VIP 哪去了 / 怎么没补发」看这里。
        passes = await _optional(conn,
            "select p.season, p.xp, p.tier, p.tier_source, p.tier_ref, p.tier_at, p.overflow_claimed, p.levels_bought,"
            "       (select count(*) from season_pass_claims c"
            "         where c.player_id = p.player_id and c.season = p.season) as claims,"
            "       (select count(*) from season_pass_claims c"
            "         where c.player_id = p.player_id and c.season = p.season and c.auto) as auto_claims"
            " from player_season_pass p where p.player_id = $1 order by p.season desc", player_id)
        # 050 没跑时空着。客服问「我的任务怎么没完成 / 经验没加」看这里（最近 60 条）。
        pass_tasks = await _optional(conn,
            "select season, period, period_key, slot, spec->>'zh' as text, progress, target, xp,"
            "       completed_at, rerolls"
            " from player_season_tasks where player_id = $1"
            " order by season desc, period_key desc, period, slot limit 60", player_id)
    ranked_out = None
    if ranked_row is not None:
        ranked_out = {**_row(ranked_row), "tier": ranked.tier_of(int(ranked_row["score"]))}
    return {
        "player": _row(base),
        # 「在线」是这一刻连着账号服务器的实时连接，不是 last_seen_at。
        "online": realtime.hub().is_online(player_id),
        "ban": None if live is None else {**live.to_client(), "ban_id": live.ban_id},
        "bans": [_row(r) for r in ban_rows],
        "wallet": {"diamond_paid": wallet.diamond_paid, "diamond_free": wallet.diamond_free, "coin": wallet.coin,
                   "diamond_debt": wallet.diamond_debt},
        "ledger": [_row(r) for r in ledger],
        "orders": [_row(r) for r in orders],
        "entitlements": [_row(r) for r in owned],
        "mails": [_row(r) for r in mails],
        "ranked": ranked_out,
        "credit": credit,
        "matches": [_row(r) for r in matches],
        "audit": [_row(r) for r in audit],
        "mute": None if mute is None else mute.to_client(),
        "mutes": [_row(r) for r in mutes],
        "reports_against": [_row(r) for r in reports_against],
        "world_recent": [_row(r) for r in world_recent],
        "tag": _row(tag[0]) if tag else None,
        "iap_orders": [_iap_order(r) for r in iap_orders],
        "iap_refunds": int(refunds[0]["n"]) if refunds else 0,
        "invited_by": _row(invited_by[0]) if invited_by else None,
        "invites": _row(invites_out[0]) if invites_out else None,
        "redeemed": [_row(r) for r in redeemed],
        "season_pass": [_row(r) for r in passes],
        "season_tasks": [_row(r) for r in pass_tasks],
    }


async def _optional(conn: asyncpg.Connection, sql: str, *args) -> list[asyncpg.Record]:
    """019 的表还不存在时回空（部署时先上账号服务器、后跑 019 的那段时间，玩家页不能整页打不开）。

    列也一样：迁移只加了列的那几次（比如 046），旧库上查新列会报 UndefinedColumn，
    症状同样是**整个玩家页打不开**。那一页是客服唯一的入口，不能被一栏拖垮。
    """
    try:
        return await conn.fetch(sql, *args)
    except (asyncpg.UndefinedTableError, asyncpg.UndefinedColumnError):
        return []


# --- 充值（docs/充值系统设计.md 第七、十一节）----------------------------------------
#
# 只看、加一个「重新核实」。**不提供「手工标成已付款」**：玩家拿截图来也一样要平台说了算，
# 入账永远只走 iap.credit()。要补偿就照旧用发钱（进赠送列、双人批），不碰付费列。

_IAP_ORDER_COLUMNS = (
    "select o.order_id, o.order_no, o.created_at, o.platform, o.product_id, o.status, o.environment,"
    "       o.diamond_paid, o.diamond_free, o.first_bonus, o.price_amount, o.price_currency, o.note,"
    "       o.credited_at, o.consumed_at, o.refunded_at,"
    "       o.purchase_token is not null as has_token,"
    "       case when o.platform = 'steam' then o.external_id end as steam_transid"
    " from iap_orders o")

_IAP_STATUS = {"pending": "待付款", "credited": "已入账", "cancelled": "已取消", "refunded": "已退款"}


def _recheck_blocker(platform: str, status: str, consumed_at: Any, has_token: bool, has_txn: bool) -> str:
    """这张单为什么不能「重新核实」。空串 = 能。

    能核实的：还在待付款的；Google 已入账但还没消耗的（3 天内不消耗 Google 会自动退款，定时任务也在补）。
    """
    if platform == "apple":
        return "Apple 的单服务器没法主动去问（手里没有能重新核实的凭证）：让玩家在 iPhone 上重开游戏，或等 Apple 的通知。"
    if not (status == "pending" or (platform == "google" and status == "credited" and consumed_at is None)):
        return "这张单已经是「%s」，不用再核实。" % _IAP_STATUS.get(status, status)
    if platform == "google" and not has_token:
        return ("服务器没收到过这张单的 Google 付款凭证：玩家可能没付款，或者付了但游戏还没交上来。"
                "让玩家重开游戏（启动时会自动重交），再来查。")
    if platform == "steam" and not has_txn:
        return "这张单没在 Steam 下单成功（没有 Steam 交易号），玩家不可能为它付过钱。"
    return ""


def _iap_order(record: asyncpg.Record) -> dict:
    out = _row(record)
    out["recheck_blocker"] = _recheck_blocker(out["platform"], out["status"], out["consumed_at"],
                                              bool(out["has_token"]), out["steam_transid"] is not None)
    return out


async def _audit_alone(admin: Admin, action: str, player_id: uuid.UUID | None, detail: dict, ok: bool = True) -> None:
    async with db.pool().acquire() as conn:
        await _audit(conn, admin, action, player_id, detail, ok)


async def recheck_iap(admin: Admin, player_id: uuid.UUID, order_id: uuid.UUID) -> dict:
    """「重新核实」：拿单上记着的凭证 / 交易号再问一次平台，真付了钱才入账（和玩家自己交是同一条路）。

    🔴 向平台核实时不握数据库连接（好友在线推送把服务器拖卡过一次）：操作记录在问完之后另开连接写。
    """
    order = await iap.order_by_id(order_id)
    if order is None or order.player_id != player_id:
        raise AdminRejected("这个玩家没有这张充值单", 404)
    blocker = _recheck_blocker(order.platform, order.status, order.consumed_at,
                               order.purchase_token is not None, order.external_id is not None)
    if blocker:
        raise AdminRejected(blocker)
    detail: dict[str, Any] = {"order_id": str(order_id), "order_no": order.order_no,
                              "platform": order.platform, "before": order.status}
    try:
        if order.platform == "google":
            outcome = await iap_google.confirm(order, order.purchase_token or "")
        else:
            outcome = await iap_steam.settle(order)
    except (iap.IapRejected, iap_google.GoogleRejected, steam.SteamRejected, iap_steam.SteamTxnFailed) as exc:
        message = exc.message if isinstance(exc, iap.IapRejected) else str(exc)
        await _audit_alone(admin, "iap.recheck", player_id, {**detail, "error": message}, ok=False)
        raise AdminRejected("平台不认这张单：%s" % message) from None
    except (iap_google.GoogleUnavailable, steam.SteamUnavailable) as exc:
        await _audit_alone(admin, "iap.recheck", player_id, {**detail, "error": str(exc)}, ok=False)
        raise AdminRejected("这次没问到平台，稍后再试：%s" % exc, 503) from None
    newly = outcome.order.status == "credited" and not outcome.replayed
    if newly:
        await iap.mail_notice(outcome)
    after = await iap.order_by_id(order_id) or outcome.order
    detail.update(after=after.status, credited=after.diamond_paid + after.diamond_free if newly else 0)
    await _audit_alone(admin, "iap.recheck", player_id, detail)
    return {"before": order.status, "after": after.status, "message": _recheck_message(order, after, newly)}


def _recheck_message(before: iap.Order, after: iap.Order, newly: bool) -> str:
    if newly:
        return "平台确认付了款，已入账 %d 钻（付费 %d + 赠送 %d），已给玩家发到账邮件。" % (
            after.diamond_paid + after.diamond_free, after.diamond_paid, after.diamond_free)
    if before.status == "credited":
        if after.consumed_at is not None:
            return "这张单原来就入过账，这次补上了 Google 的消耗（不会被自动退款了）。"
        return "这张单原来就入过账；Google 的消耗这次还是没成功，定时任务会继续补。"
    if after.status == "cancelled":
        return "平台说这笔没有付款，单已取消。"
    if after.status == "pending":
        if before.platform == "steam":
            return "玩家还没在 Steam 确认付款。建单超过一小时还没确认会自动取消。"
        return "Google 说还在待付款（比如便利店付现金还没付），付完会自动入账。"
    return "核实完：%s → %s。" % (_IAP_STATUS.get(before.status, before.status), _IAP_STATUS.get(after.status, after.status))


async def iap_overview(min_refunds: int) -> dict:
    """充值页：要盯的号（有欠账 / 退款不少于 min_refunds 次，要不要封由人决定，不自动封）、卡住的单。"""
    async with db.pool().acquire() as conn:
        watch = await _optional(conn,
            "select p.player_id, p.friend_code, p.player_name, p.deleted_at, w.diamond_debt,"
            "       coalesce(r.refunds, 0) as refunds, r.last_refund_at"
            " from players p"
            " left join player_wallets w on w.player_id = p.player_id"
            " left join (select player_id, count(*) as refunds, max(refunded_at) as last_refund_at"
            "            from iap_orders where status = 'refunded' group by player_id) r on r.player_id = p.player_id"
            " where coalesce(w.diamond_debt, 0) > 0 or coalesce(r.refunds, 0) >= $1"
            " order by coalesce(w.diamond_debt, 0) desc, coalesce(r.refunds, 0) desc limit 200", min_refunds)
        # 十分钟还停在待付款的，和 Google 入了账却没消耗的（定时任务三天内都会补，超过一天还没补上要人看一眼）。
        stuck = await _optional(conn,
            "select o.order_id, o.order_no, o.created_at, o.platform, o.product_id, o.status, o.environment, o.note,"
            "       o.consumed_at, o.purchase_token is not null as has_token,"
            "       case when o.platform = 'steam' then o.external_id end as steam_transid,"
            "       p.player_id, p.friend_code, p.player_name"
            " from iap_orders o join players p on p.player_id = o.player_id"
            " where (o.status = 'pending' and o.created_at < now() - interval '10 minutes')"
            "    or (o.platform = 'google' and o.status = 'credited' and o.consumed_at is null"
            "        and o.created_at < now() - interval '1 day')"
            " order by o.created_at desc limit 100")
    return {"watchlist": [_row(r) for r in watch], "stuck": [_iap_order(r) for r in stuck]}


# --- 封号（不用批）-----------------------------------------------------------------


async def ban(admin: Admin, player_id: uuid.UUID, days: int | None, reason: str, note: str) -> dict:
    reason = _require_text(reason, "给玩家看的原因", 200)
    note = (note or "").strip()[:500] or None
    if days is not None and not 1 <= days <= 3650:
        raise AdminRejected("封号天数要在 1 到 3650 之间；永久封号不填天数")
    async with db.pool().acquire() as conn:
        async with conn.transaction():
            code = await _live_friend_code(conn, player_id)
            ban_id = await conn.fetchval(
                "select ban_player($1, $2::interval, $3, $4, $5)",
                code, None if days is None else dt.timedelta(days=days), reason, admin.name, note)
            await _audit(conn, admin, "ban", player_id,
                         {"ban_id": ban_id, "days": days, "reason": reason, "note": note})
    # 在线的当场踢，不等巡检那 10 秒。
    kicked = await bans.kick_now(player_id)
    return {"ban_id": ban_id, "kicked": kicked}


async def unban(admin: Admin, player_id: uuid.UUID, note: str) -> dict:
    note = (note or "").strip()[:500] or None
    async with db.pool().acquire() as conn:
        async with conn.transaction():
            code = await _live_friend_code(conn, player_id)
            try:
                count = await conn.fetchval("select unban_player($1, $2, $3)", code, admin.name, note)
            except asyncpg.RaiseError:
                raise AdminRejected("这个玩家现在没有被封") from None
            await _audit(conn, admin, "unban", player_id, {"revoked": count, "note": note})
    return {"revoked": count}


# --- 禁言（世界频道，不用批；database/019）--------------------------------------------------


_SCOPE_LABEL = {sanctions.SCOPE_WORLD: "世界频道禁言",
                sanctions.SCOPE_VOICE: "禁语音",
                sanctions.SCOPE_RANKED: "禁排位"}


async def mute(admin: Admin, player_id: uuid.UUID, hours: int | None, reason: str, note: str,
               scope: str = sanctions.SCOPE_WORLD) -> dict:
    """下处罚（database/036 的三个范围之一）。

      world  —— 照常能玩、能私聊，只是不能在世界频道说话（app/world_chat.py）
      voice  —— 组队 / 局内不能说话，**仍然听得到**（2026-10-12 用户拍板）
      ranked —— 人工禁止排位准入，休闲不受影响（app/ranked.py 的 queue_gate）

    🔴 三者独立：撤销一个不解除另外两个（靠 036 的 unmute_player 带 scope）。
    """
    try:
        scope = sanctions.clean_scope(scope)
    except ValueError as exc:
        raise AdminRejected(str(exc)) from None
    reason = _require_text(reason, "给玩家看的原因", 200)
    note = (note or "").strip()[:500] or None
    if hours is not None and not 1 <= hours <= 24 * 3650:
        raise AdminRejected("处罚时长要在 1 小时到 10 年之间；永久不填时长")
    async with db.pool().acquire() as conn:
        async with conn.transaction():
            code = await _live_friend_code(conn, player_id)
            try:
                mute_id = await conn.fetchval(
                    "select mute_player($1, $2::interval, $3, $4, $5, $6)",
                    code, None if hours is None else dt.timedelta(hours=hours),
                    reason, admin.name, note, scope)
            except asyncpg.UndefinedFunctionError:
                raise AdminRejected(
                    "数据库还没跑 database/036_sanction_scopes.sql，按范围下处罚用不了", 503) from None
            await _audit(conn, admin, "mute", player_id,
                         {"mute_id": mute_id, "scope": scope, "hours": hours,
                          "reason": reason, "note": note})
    return {"mute_id": mute_id, "scope": scope}


async def unmute(admin: Admin, player_id: uuid.UUID, note: str,
                 scope: str = sanctions.SCOPE_WORLD) -> dict:
    """解除某一个范围的处罚。**只解这一个**，不碰其它范围（任务书 §四.3）。"""
    try:
        scope = sanctions.clean_scope(scope)
    except ValueError as exc:
        raise AdminRejected(str(exc)) from None
    note = (note or "").strip()[:500] or None
    async with db.pool().acquire() as conn:
        async with conn.transaction():
            code = await _live_friend_code(conn, player_id)
            try:
                count = await conn.fetchval(
                    "select unmute_player($1, $2, $3, $4)", code, admin.name, note, scope)
            except asyncpg.RaiseError:
                raise AdminRejected(
                    "这个玩家现在没有生效中的「%s」" % _SCOPE_LABEL.get(scope, scope)) from None
            except asyncpg.UndefinedFunctionError:
                raise AdminRejected(
                    "数据库还没跑 database/036_sanction_scopes.sql，按范围解除用不了", 503) from None
            await _audit(conn, admin, "unmute", player_id,
                         {"revoked": count, "scope": scope, "note": note})
    return {"revoked": count, "scope": scope}


# --- 信誉分与惩罚累加（database/046，app/ranked.py）--------------------------------------
#
# 014 的惩罚全自动：跑路、没按准备各按最近 7 天的次数升档。算错的时候后台今天
# 一点办法都没有 —— 这一节就是那个人工入口。
#
# 三件事分开，因为后果不一样：
#
#   改分      立刻影响他能不能排（<70 排不了排位、<60 连休闲都排不了）
#   撤销/补记  影响**下一次**罚多重（最近 7 天第 N 次）
#   解除禁赛   只影响眼下这一会儿
#
# 都不用第二个人批：这不是发钱，撤错了改回来就是，而且每一步都进操作记录。


_CREDIT_KINDS = {"abandon": "跑路", "no_accept": "没按准备"}

# 流水里能撤销的只有这三种。daily / match 是系统记账（每天 +5、打完一局 +2）——
# 撤它们不影响任何累加，只是把加过的分悄悄扣回去。
_REVOCABLE = frozenset({"abandon", "no_accept", "admin"})

_EVENT_LABEL = {**_CREDIT_KINDS, "match": "打完一局", "daily": "每天恢复", "admin": "管理员改分"}

_NEED_046 = "数据库还没跑 database/046_credit_admin.sql，人工干预信誉分用不了"


def _credit_kind(value: str) -> str:
    kind = (value or "").strip()
    if kind not in _CREDIT_KINDS:
        raise AdminRejected("不认识的惩罚类型：%s（只能是 abandon / no_accept）" % value)
    return kind


def _next_cost(kind: str, nth: int) -> dict:
    """窗口里第 nth 次会被罚多重。页面把它显示在次数旁边，免得管理员自己翻设计文档。"""
    if kind == "abandon":
        return {"penalty": ranked.abandon_penalty(nth), "ban_minutes": ranked.ban_minutes(nth)}
    return {"penalty": ranked.no_accept_penalty(nth),
            "ban_minutes": ranked.no_accept_ban_minutes(nth)}


async def _credit_view(conn: asyncpg.Connection, player_id: uuid.UUID) -> dict:
    """玩家页那一块：分数、自动禁赛、两种累加的次数与下一次的代价、最近的流水。"""
    row = await conn.fetchrow(
        "select score, banned_until from player_credit where player_id = $1", player_id)
    # 没有行 = 从没打过排位，那他就是满分（ranked.queue_gate 也是这么认的）。
    out: dict = {"score": ranked.CREDIT_START, "banned_until": None, "fresh": True}
    if row is not None:
        out = {**_row(row), "fresh": False}
    out["window_days"] = ranked.PENALTY_WINDOW_DAYS
    # 门槛从这里下发，页面不另抄一份 —— 抄了改阈值时会漂（同 schema_check 的做法）。
    out["limits"] = {"max": ranked.CREDIT_MAX, "warn": ranked.CREDIT_WARN,
                     "ranked": ranked.CREDIT_RANKED_MIN, "casual": ranked.CREDIT_CASUAL_MIN}
    try:
        window = {}
        for kind in _CREDIT_KINDS:
            n = await ranked.window_count(conn, player_id, kind)
            window[kind] = {"count": n, "next": _next_cost(kind, n + 1)}
        out["window"] = window
        out["events"] = [_row(r) for r in await conn.fetch(
            "select id, created_at, kind, delta, match_uid, actor, reason,"
            "       revoked_at, revoked_by, revoke_note"
            " from credit_events where player_id = $1 order by id desc limit 50", player_id)]
    except asyncpg.UndefinedColumnError:
        # 046 还没跑。分数照常显示，累加那一栏页面写「要先跑 046」。
        out["window"] = None
        out["events"] = []
    except asyncpg.UndefinedTableError:
        # 014 还没跑（新库部署到一半）。整页不能因此打不开。
        out["window"] = None
        out["events"] = []
    return out


async def _ensure_credit(conn: asyncpg.Connection, player_id: uuid.UUID) -> int:
    """取信誉行，没有就按满分建一行。返回当前分数。

    ⚠️ 这里**不补发「每天 +5」**（那是 ranked._credit_row 的事）。后台只改分，
    顺手补发会让「我改了 -10，怎么变成 -5」这种看不懂的结果。
    """
    await conn.execute(
        "insert into player_credit (player_id, last_daily_grant) values ($1, current_date)"
        " on conflict do nothing", player_id)
    return int(await conn.fetchval(
        "select score from player_credit where player_id = $1", player_id))


async def _move_credit(conn: asyncpg.Connection, player_id: uuid.UUID,
                       delta: int) -> tuple[int, int]:
    """加减分并夹进 0–100。返回 (改之前, 改之后) —— 夹过的话两者之差不等于 delta。"""
    before = await _ensure_credit(conn, player_id)
    after = ranked.apply_credit(before, delta)
    if after != before:
        await conn.execute(
            "update player_credit set score = $2, updated_at = now() where player_id = $1",
            player_id, after)
    return before, after


async def _clear_ban(conn: asyncpg.Connection, player_id: uuid.UUID) -> dt.datetime | None:
    """解除自动禁赛。返回原来禁到什么时候（没禁就是 None）。

    🔴 `ranked._write_credit` 的禁赛**只延长不缩短**，所以这里必须直接写 null ——
    走那条路是解不开的。
    """
    return await conn.fetchval(
        "update player_credit set banned_until = null, updated_at = now()"
        " where player_id = $1 and banned_until is not null returning banned_until", player_id)


async def adjust_credit(admin: Admin, player_id: uuid.UUID, delta: int | None,
                        restore: bool, reason: str) -> dict:
    """人工加减信誉分。restore = 直接拉回满分（最常用的那一种，省得先算差多少）。

    不提供「随便设成某个值」：两个管理员同时改会互相覆盖，而加减是可叠加的。
    """
    reason = _require_text(reason, "原因", 200)
    if restore and delta is not None:
        raise AdminRejected("「恢复满分」和「加减分」只能选一个")
    if not restore:
        if not delta:
            raise AdminRejected("加减不能是 0")
        if abs(int(delta)) > ranked.CREDIT_MAX:
            raise AdminRejected("一次最多加减 %d 分" % ranked.CREDIT_MAX)
    async with db.pool().acquire() as conn:
        async with conn.transaction():
            await _live_friend_code(conn, player_id)
            if restore:
                before = await _ensure_credit(conn, player_id)
                delta = ranked.CREDIT_MAX - before
                if delta == 0:
                    raise AdminRejected("他已经是满分了")
            before, after = await _move_credit(conn, player_id, int(delta))
            try:
                await conn.execute(
                    "insert into credit_events (player_id, kind, delta, actor, reason)"
                    " values ($1, 'admin', $2, $3, $4)",
                    player_id, after - before, admin.name, reason)
            except (asyncpg.UndefinedColumnError, asyncpg.CheckViolationError):
                raise AdminRejected(_NEED_046, 503) from None
            await _audit(conn, admin, "credit_adjust", player_id,
                         {"asked": int(delta), "before": before, "after": after,
                          "restore": restore, "reason": reason})
    return {"before": before, "after": after}


async def _refund_revoked(conn: asyncpg.Connection, player_id: uuid.UUID,
                          rows: Sequence[asyncpg.Record]) -> tuple[int, int]:
    """把刚撤销的那几笔当时扣的分退回去。返回 (改之前, 改之后)。

    delta 扣分时是负数，退回的就是相反数。加分的行（正常打完 +2）被撤销时同理要扣
    回去 —— 直接取相反数，不特判。
    """
    if not rows:
        return 0, 0
    return await _move_credit(conn, player_id, -sum(int(r["delta"]) for r in rows))


async def revoke_credit_event(admin: Admin, player_id: uuid.UUID, event_id: int,
                              note: str, unban: bool) -> dict:
    """撤销一笔：**不再计入「最近 7 天第 N 次」，当时扣的分也退回去**。

    两件事必须一起发生（database/046 文件头算过账）：只退分的话那次跑路还压在窗口里，
    他下次跑路仍按更高一档罚，而退了分的管理员会以为事情已经办完了。
    """
    note = (note or "").strip()[:500] or None
    async with db.pool().acquire() as conn:
        async with conn.transaction():
            await _live_friend_code(conn, player_id)
            try:
                row = await conn.fetchrow(
                    "select kind, delta, revoked_at from credit_events"
                    " where id = $2 and player_id = $1 for update", player_id, event_id)
            except asyncpg.UndefinedColumnError:
                raise AdminRejected(_NEED_046, 503) from None
            if row is None:
                raise AdminRejected("没有这一笔", 404)
            if row["revoked_at"] is not None:
                raise AdminRejected("这一笔已经撤销过了（再撤一次会把分退两遍）")
            if row["kind"] not in _REVOCABLE:
                # 撤销「每天恢复」「打完一局」= 悄悄把加过的分扣回去，没有任何正当用途，
                # 却很容易误点。能撤的只有惩罚和管理员自己改的那几笔。
                raise AdminRejected(
                    "「%s」不能撤销：它是系统记账，撤了只会白扣分"
                    % _EVENT_LABEL.get(row["kind"], row["kind"]))
            rows = await conn.fetch(
                "update credit_events set revoked_at = now(), revoked_by = $3, revoke_note = $4"
                " where id = $2 and player_id = $1 and revoked_at is null"
                " returning id, kind, delta", player_id, event_id, admin.name, note)
            before, after = await _refund_revoked(conn, player_id, rows)
            was_banned = await _clear_ban(conn, player_id) if unban else None
            await _audit(conn, admin, "credit_revoke", player_id,
                         {"event_id": event_id, "kind": rows[0]["kind"], "delta": rows[0]["delta"],
                          "before": before, "after": after,
                          "unbanned_from": was_banned, "note": note})
    return {"revoked": 1, "before": before, "after": after,
            "unbanned": was_banned is not None}


async def clear_credit_window(admin: Admin, player_id: uuid.UUID, kind: str,
                              note: str, unban: bool) -> dict:
    """清空这一类的累加：把窗口里还算数的那几笔全部撤销（并退分）。

    服务器自己出事、一批人被误判成跑路时走这条。只动窗口内的 —— 窗口外的本来就不计数，
    退它的分等于白送。
    """
    kind = _credit_kind(kind)
    note = (note or "").strip()[:500] or None
    async with db.pool().acquire() as conn:
        async with conn.transaction():
            await _live_friend_code(conn, player_id)
            try:
                rows = await conn.fetch(
                    "update credit_events set revoked_at = now(), revoked_by = $3, revoke_note = $4"
                    " where player_id = $1 and kind = $2 and revoked_at is null"
                    "   and created_at > now() - ($5 || ' days')::interval"
                    " returning id, delta",
                    player_id, kind, admin.name, note, str(ranked.PENALTY_WINDOW_DAYS))
            except asyncpg.UndefinedColumnError:
                raise AdminRejected(_NEED_046, 503) from None
            if not rows:
                raise AdminRejected(
                    "他最近 %d 天没有还算数的「%s」记录"
                    % (ranked.PENALTY_WINDOW_DAYS, _CREDIT_KINDS[kind]))
            before, after = await _refund_revoked(conn, player_id, rows)
            was_banned = await _clear_ban(conn, player_id) if unban else None
            await _audit(conn, admin, "credit_clear", player_id,
                         {"kind": kind, "revoked": len(rows), "before": before, "after": after,
                          "unbanned_from": was_banned, "note": note})
    return {"revoked": len(rows), "before": before, "after": after,
            "unbanned": was_banned is not None}


async def add_credit_strike(admin: Admin, player_id: uuid.UUID, kind: str, reason: str) -> dict:
    """补记一次，让他下一次罚得更重。**只记次数，不扣分**。

    kind 照旧写 abandon / no_accept —— 计数查询只数这两个，另开新 kind 等于没记
    （database/046 文件头）。靠 actor 不为空能看出这行是人工补的。

    要同时扣分就另外用加减分，两件事分开更好解释给玩家听。
    """
    kind = _credit_kind(kind)
    reason = _require_text(reason, "原因", 200)
    async with db.pool().acquire() as conn:
        async with conn.transaction():
            await _live_friend_code(conn, player_id)
            try:
                event_id = await conn.fetchval(
                    "insert into credit_events (player_id, kind, delta, actor, reason)"
                    " values ($1, $2, 0, $3, $4) returning id",
                    player_id, kind, admin.name, reason)
                count = await ranked.window_count(conn, player_id, kind)
            except asyncpg.UndefinedColumnError:
                raise AdminRejected(_NEED_046, 503) from None
            await _audit(conn, admin, "credit_strike", player_id,
                         {"event_id": event_id, "kind": kind, "count": count, "reason": reason})
    return {"event_id": event_id, "count": count, "next": _next_cost(kind, count + 1)}


async def clear_credit_ban(admin: Admin, player_id: uuid.UUID, note: str) -> dict:
    """只解除自动禁赛，不动分数、不动累加。

    ⚠️ 和「人工禁排位」（036 的 ranked 范围）是两回事：那个走 unmute。
    """
    note = (note or "").strip()[:500] or None
    async with db.pool().acquire() as conn:
        async with conn.transaction():
            await _live_friend_code(conn, player_id)
            was = await _clear_ban(conn, player_id)
            if was is None:
                raise AdminRejected("他现在没有被系统禁赛")
            await _audit(conn, admin, "credit_unban", player_id,
                         {"was_banned_until": was, "note": note})
    return {"was_banned_until": _jsonable(was)}


# --- 内部账号（运营数据排除；database/025，app/analytics.py）-----------------------------------
#
# 不用批：只影响报表里算不算他，随时能改回来。都记操作记录 —— 报表排除了谁、谁排的，要查得到。

TAG_KINDS = {"staff": "员工", "qa": "测试", "loadtest": "压测"}


async def tag_player(admin: Admin, player_id: uuid.UUID, kind: str, note: str) -> dict:
    if kind not in TAG_KINDS:
        raise AdminRejected("标签只能是 %s" % " / ".join(TAG_KINDS))
    note = (note or "").strip()[:200] or None
    async with db.pool().acquire() as conn:
        async with conn.transaction():
            await _live_friend_code(conn, player_id)
            try:
                previous = await conn.fetchval(
                    "select kind from analytics_account_tags where player_id = $1 for update", player_id)
                await conn.execute(
                    "insert into analytics_account_tags (player_id, kind, note, tagged_by) values ($1, $2, $3, $4)"
                    " on conflict (player_id) do update"
                    " set kind = excluded.kind, note = excluded.note, tagged_by = excluded.tagged_by, tagged_at = now()",
                    player_id, kind, note, admin.name)
            except asyncpg.UndefinedTableError:
                raise AdminRejected("数据库还没跑 025_analytics.sql，打不了标签", 503) from None
            await _audit(conn, admin, "analytics.tag", player_id, {"kind": kind, "note": note, "previous": previous})
    # 在线人数的采样当场按新标签算，不等下一分钟重读。
    analytics.current().set_internal(player_id, True)
    return {"kind": kind}


async def untag_player(admin: Admin, player_id: uuid.UUID) -> dict:
    async with db.pool().acquire() as conn:
        async with conn.transaction():
            try:
                kind = await conn.fetchval(
                    "delete from analytics_account_tags where player_id = $1 returning kind", player_id)
            except asyncpg.UndefinedTableError:
                raise AdminRejected("数据库还没跑 025_analytics.sql", 503) from None
            if kind is None:
                raise AdminRejected("他本来就不是内部账号", 409)
            await _audit(conn, admin, "analytics.untag", player_id, {"previous": kind})
    analytics.current().set_internal(player_id, False)
    return {"removed": kind}


# --- 举报（database/019，app/reports.py）------------------------------------------------
#
# 处理 = 看证据 → 需要的话在玩家页封号 / 禁言、在这里删消息 → 把举报标成「已处理」或「不成立」。
# 标记本身不自动处罚任何人：处罚走各自的入口（都记操作记录），这里只记结论。

# r.detail 改名：_row 会把叫 detail 的列当 JSON 解（那是 admin_audit.detail），举报的补充说明是普通文字。
_REPORT_FIELDS = (
    "select r.report_id, r.created_at, r.context, r.reason, r.detail as note_from_reporter, r.message_id,"
    "       r.status, r.handled_by, r.handled_at, r.handled_note, r.target_id, r.reporter_id,"
    "       t.friend_code as target_code, t.player_name as target_name,"
    "       rp.friend_code as reporter_code, rp.player_name as reporter_name")
_REPORT_FROM = (
    "  from player_reports r"
    "  join players t on t.player_id = r.target_id"
    "  join players rp on rp.player_id = r.reporter_id")
_REPORT_COLUMNS = _REPORT_FIELDS + _REPORT_FROM


async def list_reports(status: str) -> list[dict]:
    if status not in ("open", "resolved", "dismissed", "all"):
        raise AdminRejected("状态只能是 open / resolved / dismissed / all")
    async with db.pool().acquire() as conn:
        try:
            if status == "open":
                # 待处理的按先来后到（最早的先处理）；其余看最近的。
                rows = await conn.fetch(_REPORT_COLUMNS + " where r.status = 'open' order by r.report_id limit 200")
            elif status == "all":
                rows = await conn.fetch(_REPORT_COLUMNS + " order by r.report_id desc limit 200")
            else:
                rows = await conn.fetch(
                    _REPORT_COLUMNS + " where r.status = $1 order by r.report_id desc limit 200", status)
        except asyncpg.UndefinedTableError:
            raise AdminRejected("数据库还没跑 019_world_chat.sql，还没有举报", 503) from None
    return [_row(r) for r in rows]


async def report_detail(report_id: int) -> dict:
    async with db.pool().acquire() as conn:
        try:
            row = await conn.fetchrow(
                _REPORT_FIELDS + ", r.evidence" + _REPORT_FROM + " where r.report_id = $1", report_id)
        except asyncpg.UndefinedTableError:
            raise AdminRejected("数据库还没跑 019_world_chat.sql", 503) from None
        if row is None:
            raise AdminRejected("没有这条举报", 404)
        # 这个人一共被举报过几次（不同举报人），处理的人判断「是不是惯犯」要看。
        against = await conn.fetchval(
            "select count(distinct reporter_id) from player_reports where target_id = $1", row["target_id"])
    return {**_row(row), "reporters_against_target": int(against)}


async def resolve_report(admin: Admin, report_id: int, status: str, note: str) -> dict:
    if status not in ("resolved", "dismissed"):
        raise AdminRejected("处理结果只能是 resolved（已处理）或 dismissed（不成立）")
    note = (note or "").strip()[:500] or None
    async with db.pool().acquire() as conn:
        async with conn.transaction():
            row = await conn.fetchrow(
                "update player_reports set status = $2, handled_by = $3, handled_at = now(), handled_note = $4"
                " where report_id = $1 and status = 'open' returning target_id",
                report_id, status, admin.name, note)
            if row is None:
                raise AdminRejected("这条举报已经处理过了（或者不存在），刷新一下", 409)
            await _audit(conn, admin, "report." + status, row["target_id"], {"report_id": report_id, "note": note})
    return {"report_id": report_id, "status": status}


# --- 世界频道（database/019，app/world_chat.py）--------------------------------------------


async def recent_world(player_id: uuid.UUID | None) -> list[dict]:
    """最近 200 条（含已删的，删了的带着谁删的、为什么）。给了 player_id 就只看这个人的。"""
    sql = ("select w.message_id, w.created_at, w.body, w.sender_name, w.sender_id, p.friend_code,"
           "       w.hidden_at, w.hidden_by, w.hidden_reason"
           "  from world_messages w join players p on p.player_id = w.sender_id")
    async with db.pool().acquire() as conn:
        try:
            if player_id is None:
                rows = await conn.fetch(sql + " order by w.message_id desc limit 200")
            else:
                rows = await conn.fetch(sql + " where w.sender_id = $1 order by w.message_id desc limit 200", player_id)
        except asyncpg.UndefinedTableError:
            raise AdminRejected("数据库还没跑 019_world_chat.sql，世界频道没开", 503) from None
    return [_row(r) for r in rows]


async def hide_world_message(admin: Admin, message_id: int, reason: str) -> dict:
    """删一条世界频道消息：打标记不删行（举报要看上下文），正开着页签的人那边当场消失。"""
    reason = (reason or "").strip()[:200] or None
    async with db.pool().acquire() as conn:
        async with conn.transaction():
            try:
                sender = await world_chat.hide(conn, message_id, admin.name, reason)
            except asyncpg.UndefinedTableError:
                raise AdminRejected("数据库还没跑 019_world_chat.sql", 503) from None
            if sender is None:
                raise AdminRejected("没有这条消息，或者它已经被删过了", 409)
            await _audit(conn, admin, "world.hide", sender, {"message_id": message_id, "reason": reason})
    # 事务提交之后才让玩家那边消失：先推的话，事务万一回滚，界面上就少了一条库里还在的消息。
    await world_chat.announce_hidden(message_id)
    return {"message_id": message_id}


# --- 发钱的审批 ---------------------------------------------------------------------


async def _insert_request(conn: asyncpg.Connection, admin: Admin, kind: str, player_id: uuid.UUID | None,
                          payload: dict, summary: str, reason: str, request_key: uuid.UUID) -> dict:
    row = await conn.fetchrow(
        "insert into admin_requests (kind, player_id, payload, summary, reason, request_key, requested_by)"
        " values ($1, $2, $3::jsonb, $4, $5, $6, $7)"
        " on conflict (requested_by, request_key) do nothing returning *",
        kind, player_id, json.dumps(payload, ensure_ascii=False), summary, reason, request_key, admin.name)
    if row is None:
        # 同一次提交（连点、网络重试）：回同一条，不再建一条。
        row = await conn.fetchrow(
            "select * from admin_requests where requested_by = $1 and request_key = $2", admin.name, request_key)
        return {**_row(row), "replayed": True}
    await _audit(conn, admin, "request.create", player_id,
                 {"request_id": row["request_id"], "kind": kind, "summary": summary, "reason": reason})
    return {**_row(row), "replayed": False}


async def request_grant(admin: Admin, kind: str, player_id: uuid.UUID, amount: int,
                        reason: str, request_key: uuid.UUID) -> dict:
    if kind not in GRANT_LIMITS:
        raise AdminRejected("不认识的发放类型：%s" % kind)
    if not 1 <= amount <= GRANT_LIMITS[kind]:
        raise AdminRejected("%s数量要在 1 到 %d 之间（再多就分几次，每次都有人再看一眼）"
                            % (GRANT_NAMES[kind], GRANT_LIMITS[kind]))
    reason = _require_text(reason, "原因", 200)
    async with db.pool().acquire() as conn:
        async with conn.transaction():
            code = await _live_friend_code(conn, player_id)
            summary = "给 %s 发 %d %s" % (code, amount, GRANT_NAMES[kind])
            return await _insert_request(conn, admin, kind, player_id, {"amount": amount},
                                         summary, reason, request_key)


SEASON_PASS_TIERS = {1: "VIP", 2: "豪华"}


async def request_season_pass(admin: Admin, player_id: uuid.UUID, tier: int, reason: str,
                              request_key: uuid.UUID) -> dict:
    """申请给这个人开通**当前赛季**的通行证 VIP / 豪华（docs/赛季通行证设计.md 第七节）。

    赛季号在申请时就记下：批准时如果已经换季，这条执行失败，不会把上一季的申请发成这一季的 VIP。
    """
    if tier not in SEASON_PASS_TIERS:
        raise AdminRejected("只能开通 VIP（1）或豪华（2）")
    reason = _require_text(reason, "原因", 200)
    async with db.pool().acquire() as conn:
        async with conn.transaction():
            code = await _live_friend_code(conn, player_id)
            try:
                season = await season_pass.current_season(conn)
                cfg = season_pass.season_config(int(season["season"])) if season else None
            except season_pass.PassUnavailable as exc:
                raise AdminRejected("通行证配置有问题：%s" % exc) from None
            if season is None or cfg is None:
                raise AdminRejected("现在没有开放中的通行证赛季（ranked_seasons 没有当前赛季，"
                                    "或 data/season_pass.json 没配这一季）")
            number = int(season["season"])
            summary = "给 %s 开通第 %d 赛季通行证%s" % (code, number, SEASON_PASS_TIERS[tier])
            return await _insert_request(conn, admin, "season_pass", player_id,
                                         {"season": number, "tier": tier}, summary, reason, request_key)


async def list_requests(pending_only: bool) -> list[dict]:
    async with db.pool().acquire() as conn:
        if pending_only:
            rows = await conn.fetch("select * from admin_requests where status = 'pending' order by request_id")
        else:
            rows = await conn.fetch("select * from admin_requests order by request_id desc limit 100")
    return [_row(r) for r in rows]


async def _execute(conn: asyncpg.Connection, row: asyncpg.Record, actor: str) -> dict:
    payload = json.loads(row["payload"]) if isinstance(row["payload"], str) else dict(row["payload"])
    note = ("后台#%d %s" % (row["request_id"], row["reason"]))[:200]
    kind = row["kind"]
    if kind in ("grant_diamonds", "grant_coin"):
        balance = await conn.fetchval("select %s($1, $2, $3, $4)" % kind,
                                      row["player_id"], int(payload["amount"]), note, actor)
        return {"balance_after": int(balance)}
    if kind == "mail":
        return {"mail_id": await _send_mail_now(conn, row["player_id"], payload, actor, note)}
    if kind == "redeem_code":
        return await _create_redeem_now(conn, payload, actor, note)
    if kind == "season_pass":
        try:
            return await season_pass.set_tier(conn, row["player_id"], int(payload["tier"]), "gm",
                                              "admin#%d" % row["request_id"], season=int(payload["season"]))
        except season_pass.PassRejected as exc:
            raise AdminRejected(exc.message) from None
        except season_pass.PassUnavailable as exc:
            raise AdminRejected("通行证配置有问题：%s" % exc) from None
    raise AdminRejected("不认识的申请类型：%s" % kind)


async def decide(admin: Admin, request_id: int, approve: bool, note: str) -> dict:
    """批准（当场执行）或拒绝。**自己不能批自己**，数据库约束也挡着。"""
    note = (note or "").strip()[:200] or None
    status = "done" if approve else "rejected"
    async with db.pool().acquire() as conn:
        try:
            async with conn.transaction():
                row = await conn.fetchrow(
                    "update admin_requests set status = $3, decided_by = $2, decided_at = now(), decision_note = $4"
                    " where request_id = $1 and status = 'pending' and requested_by <> $2 returning *",
                    request_id, admin.name, status, note)
                if row is None:
                    await _explain_undecidable(conn, admin, request_id)
                result: dict = {}
                if approve:
                    try:
                        result = await _execute(conn, row, "%s/%s" % (row["requested_by"], admin.name))
                    except (asyncpg.RaiseError, asyncpg.CheckViolationError) as exc:
                        raise _ExecutionFailed(str(exc).split("\n")[0]) from None
                    except AdminRejected as exc:
                        raise _ExecutionFailed(exc.message) from None
                    await conn.execute("update admin_requests set result = $2::jsonb where request_id = $1",
                                       request_id, json.dumps(result))
                await _audit(conn, admin, "request.approve" if approve else "request.reject", row["player_id"],
                             {"request_id": request_id, "summary": row["summary"], "result": result, "note": note})
        except _ExecutionFailed as exc:
            # 执行失败（例如玩家刚注销、附件不合格）：上面的事务已回滚，单独记成 failed，别让它一直挂着。
            message = str(exc)
            await conn.execute(
                "update admin_requests set status = 'failed', decided_by = $2, decided_at = now(),"
                " result = $3::jsonb where request_id = $1 and status = 'pending' and requested_by <> $2",
                request_id, admin.name, json.dumps({"error": message}, ensure_ascii=False))
            await _audit(conn, admin, "request.approve", None,
                         {"request_id": request_id, "error": message}, ok=False)
            raise AdminRejected("执行失败：%s" % message) from None
    log.info("审批 #%d %s by %s", request_id, status, admin.name)
    return {"request_id": request_id, "status": status, "result": result}


class _ExecutionFailed(RuntimeError):
    """批准了、执行时失败。和「这条批不了」（_explain_undecidable）分开：只有这种要记成 failed。"""


async def _explain_undecidable(conn: asyncpg.Connection, admin: Admin, request_id: int) -> None:
    current = await conn.fetchrow(
        "select status, requested_by, decided_by from admin_requests where request_id = $1", request_id)
    if current is None:
        raise AdminRejected("没有这条申请", 404)
    if current["status"] != "pending":
        raise AdminRejected("这条申请已经被 %s 处理过了（%s）" % (current["decided_by"] or "?", current["status"]), 409)
    if current["requested_by"] == admin.name:
        raise AdminRejected("自己不能批自己的申请，要另一个管理员来批", 403)
    raise AdminRejected("这条申请现在处理不了", 409)


async def cancel(admin: Admin, request_id: int) -> dict:
    async with db.pool().acquire() as conn:
        async with conn.transaction():
            row = await conn.fetchrow(
                "update admin_requests set status = 'cancelled', decided_by = $2, decided_at = now()"
                " where request_id = $1 and status = 'pending' and requested_by = $2 returning *",
                request_id, admin.name)
            if row is None:
                raise AdminRejected("只能撤回自己提交、还没被处理的申请", 409)
            await _audit(conn, admin, "request.cancel", row["player_id"],
                         {"request_id": request_id, "summary": row["summary"]})
    return {"request_id": request_id, "status": "cancelled"}


# --- 邮件 ---------------------------------------------------------------------------


@dataclasses.dataclass(frozen=True)
class MailDraft:
    to: str                  # "all" 或 player_id
    title_zh: str
    body_zh: str
    title_en: str
    body_en: str
    diamond: int
    coin: int
    items: tuple[str, ...]
    days: int
    include_new_players: bool
    note: str

    @property
    def has_attachments(self) -> bool:
        return self.diamond > 0 or self.coin > 0 or bool(self.items)


def _check_mail(draft: MailDraft) -> None:
    # 与 012 的约束同一套数（那边是最后一道；这里先挡，报错说人话）。
    _require_text(draft.title_zh, "中文标题", 60)
    if len(draft.body_zh) > 2000 or len(draft.body_en) > 2000:
        raise AdminRejected("正文最多 2000 字")
    if len(draft.title_en) > 60:
        raise AdminRejected("英文标题最多 60 字")
    if not 0 <= draft.diamond <= 100_000 or not 0 <= draft.coin <= 1_000_000:
        raise AdminRejected("单封最多 100000 钻石、1000000 黄金（再多就分几封）")
    if not 1 <= draft.days <= 365:
        raise AdminRejected("有效天数要在 1 到 365 之间")
    problem = mail.item_problem(list(draft.items))
    if problem:
        raise AdminRejected(problem)
    if draft.to != "all" and draft.include_new_players:
        raise AdminRejected("「之后注册的新玩家也能收到」只对全服邮件有意义")
    # 带奖励的全服邮件给「以后注册的人」= 总量没有上限（设计文档第五节）。先不开放。
    if draft.to == "all" and draft.include_new_players and draft.has_attachments:
        raise AdminRejected("带奖励的全服邮件暂时不能发给以后注册的新玩家（总量没有上限）")


async def _send_mail_now(conn: asyncpg.Connection, player_id: uuid.UUID | None, payload: dict,
                         actor: str, note: str | None) -> int:
    args = (payload["title_zh"], payload["body_zh"], actor, int(payload["diamond"]), int(payload["coin"]),
            list(payload["items"]), int(payload["days"]), note, payload["title_en"] or None,
            payload["body_en"] or None)
    if player_id is None:
        return int(await conn.fetchval(
            "select send_mail_all(p_title_zh => $1, p_body_zh => $2, p_actor => $3, p_diamond => $4,"
            " p_coin => $5, p_items => $6, p_days => $7, p_note => $8, p_title_en => $9, p_body_en => $10,"
            " p_include_new_players => $11)", *args, bool(payload["include_new_players"])))
    code = await _live_friend_code(conn, player_id)
    return int(await conn.fetchval(
        "select send_mail(p_friend_code => $11, p_title_zh => $1, p_body_zh => $2, p_actor => $3,"
        " p_diamond => $4, p_coin => $5, p_items => $6, p_days => $7, p_note => $8, p_title_en => $9,"
        " p_body_en => $10)", *args, code))


async def submit_mail(admin: Admin, draft: MailDraft, request_key: uuid.UUID) -> dict:
    """没附件：当场发。有附件：落一条申请，等另一个人批。"""
    _check_mail(draft)
    player_id = None if draft.to == "all" else uuid.UUID(draft.to)
    payload = {
        "title_zh": draft.title_zh.strip(), "body_zh": draft.body_zh, "title_en": draft.title_en.strip(),
        "body_en": draft.body_en, "diamond": draft.diamond, "coin": draft.coin, "items": list(draft.items),
        "days": draft.days, "include_new_players": draft.include_new_players,
    }
    async with db.pool().acquire() as conn:
        async with conn.transaction():
            target = "全服" if player_id is None else await _live_friend_code(conn, player_id)
            if draft.has_attachments:
                parts = [("%d 钻石" % draft.diamond) if draft.diamond else "",
                         ("%d 黄金" % draft.coin) if draft.coin else "",
                         item_names(draft.items)]
                summary = "给%s发邮件《%s》，附件：%s" % (
                    target if player_id is None else " " + target, payload["title_zh"],
                    "，".join(p for p in parts if p))
                reason = _require_text(draft.note, "原因（内部备注）", 200)
                return {"queued": True, **await _insert_request(
                    conn, admin, "mail", player_id, payload, summary[:300], reason, request_key)}
            mail_id = await _send_mail_now(conn, player_id, payload, admin.name, draft.note.strip()[:200] or None)
            await _audit(conn, admin, "mail.send", player_id,
                         {"mail_id": mail_id, "to": target, "title_zh": payload["title_zh"]})
    return {"queued": False, "mail_id": mail_id}


async def recent_mails() -> list[dict]:
    async with db.pool().acquire() as conn:
        rows = await conn.fetch(
            "select m.mail_id, m.player_id, p.friend_code, m.include_new_players, m.title_zh, m.diamond, m.coin,"
            "       m.items, m.actor, m.note, m.created_at, m.expires_at, m.withdrawn_at, m.problem,"
            "       (select count(*) from mail_states s where s.mail_id = m.mail_id and s.claimed_at is not null)"
            "         as claimed"
            " from mails m left join players p on p.player_id = m.player_id"
            " order by m.mail_id desc limit 100")
    return [_row(r) for r in rows]


async def withdraw_mail(admin: Admin, mail_id: int) -> dict:
    async with db.pool().acquire() as conn:
        async with conn.transaction():
            try:
                await conn.execute("select withdraw_mail($1)", mail_id)
            except asyncpg.RaiseError:
                raise AdminRejected("没有这封邮件，或者它已经撤回过了", 409) from None
            claimed = await conn.fetchval(
                "select count(*) from mail_states where mail_id = $1 and claimed_at is not null", mail_id)
            await _audit(conn, admin, "mail.withdraw", None, {"mail_id": mail_id, "already_claimed": claimed})
    return {"mail_id": mail_id, "already_claimed": int(claimed)}


def attachable_items() -> list[dict]:
    """邮件 / 兑换码能发的东西，后台按 kind 分组（admin.js 的 itemPicker）。

    商品目录里登记的**全部**，上不上架都列（2026-11-04）：棋盘皮肤三张都不直接卖（两张靠祈愿抽碎片）、
    人族开局送、神族 2–10 级送、松鼠老虎靠抽、七日头像框是登录奖励 —— 补偿和活动都要能发。
    不在目录里的不列：那些本来就人人免费（见 mail.item_problem）。

    种族那一行能「整族」发：领的时候补齐缺的棋子、种族跟着解锁（shop.grant_content），一整族只占一件附件。
    所以种族带上它的棋子（parts），棋子带上它属于哪一族（race）。
    """
    contents = shop.contents()
    race_of = {part: i.grants for i in contents for part in i.requires}
    return [{"content_id": i.grants, "name": i.name, "name_en": i.name_en, "kind": i.kind,
             "parts": list(i.requires), "race": race_of.get(i.grants, "")}
            for i in contents]


def item_names(items: Sequence[str]) -> str:
    """附件给批的人看的名字。批的人要看得懂批的是什么，`unit:human_king` 看不懂。"""
    names = []
    for content_id in items:
        item = shop.content_item(content_id)
        if item is None:
            names.append(content_id)
        else:
            names.append("%s（整族 %d 个棋子）" % (item.name, len(item.requires)) if item.requires else item.name)
    return "、".join(names)


# --- 兑换码（database/044_redeem_codes.sql）---------------------------------------
#
# 建码 = 批量发钱，所以**一律走审批**（018 的规矩：发钱要第二个人批准）。
# 一个 1000 钻 × 10 万次的码就是 1 亿钻 —— 比单人发钱大几个数量级，没有理由反而一个人就能做。
# 撤回、导出不用批：撤回是止血，必须一个人立刻能做。

REDEEM_MAX_USES = 1_000_000
REDEEM_MAX_BATCH = 5000


@dataclasses.dataclass(frozen=True)
class RedeemDraft:
    mode: str                # "code" 一个码（通用码） / "batch" 批量单次码
    code: str                # mode = code
    max_uses: int | None     # mode = code；None = 不限人数（045，2026-11-04 用户定）
    count: int               # mode = batch
    campaign: str            # 空 = 不分组（batch 时由数据库用批次号）
    diamond: int
    coin: int
    items: tuple[str, ...]
    days: int
    starts_at: str           # ISO 时间，空 = 批准那一刻开始
    note: str                # 原因，必填


def _check_redeem(draft: RedeemDraft) -> dict:
    """与 044 的约束同一套数（那边是最后一道；这里先挡，报错说人话）。返回要批的 payload。"""
    if draft.mode not in ("code", "batch"):
        raise AdminRejected("不认识的建码方式：%s" % draft.mode)
    if not 0 <= draft.diamond <= 100_000 or not 0 <= draft.coin <= 1_000_000:
        raise AdminRejected("每次最多 100000 钻石、1000000 黄金")
    problem = mail.item_problem(list(draft.items))
    if problem:
        raise AdminRejected(problem)
    if draft.diamond <= 0 and draft.coin <= 0 and not draft.items:
        raise AdminRejected("兑换码总得发点东西：钻石、黄金、物品至少填一样")
    if not 1 <= draft.days <= 365:
        raise AdminRejected("有效天数要在 1 到 365 之间")
    campaign = draft.campaign.strip()
    if len(campaign) > 32:
        raise AdminRejected("活动名最多 32 个字")
    starts_at = draft.starts_at.strip()
    if starts_at:
        try:
            when = dt.datetime.fromisoformat(starts_at)
        except ValueError:
            raise AdminRejected("开始时间格式不对") from None
        if when.tzinfo is None:
            raise AdminRejected("开始时间要带时区")
    payload: dict[str, Any] = {
        "mode": draft.mode, "campaign": campaign, "diamond": draft.diamond, "coin": draft.coin,
        "items": list(draft.items), "days": draft.days, "starts_at": starts_at,
    }
    if draft.mode == "code":
        code = redeem.normalize(draft.code)
        if not redeem.CODE_RE.fullmatch(code):
            raise AdminRejected("兑换码只能是 4 到 24 位字母和数字（空格、连字符会自动去掉）")
        if draft.max_uses is not None and not 1 <= draft.max_uses <= REDEEM_MAX_USES:
            raise AdminRejected("「最多几人能领」要么留空（不限人数），要么在 1 到 %d 之间" % REDEEM_MAX_USES)
        payload.update(code=code, max_uses=draft.max_uses)
    else:
        if not 1 <= draft.count <= REDEEM_MAX_BATCH:
            raise AdminRejected("一批要在 1 到 %d 个之间（再多就分几批，每批都有人再看一眼）" % REDEEM_MAX_BATCH)
        payload.update(count=draft.count)
    return payload


def _redeem_summary(payload: dict) -> str:
    """给批的人看的一句话。🔴 一定写出「最多一共发出多少」—— 批的就是这个数。

    不限人数的码没有这个数，就写明「没有总量上限」：批的人批的是每人多少 × 多少天。
    """
    if payload["mode"] == "code":
        uses = None if payload["max_uses"] is None else int(payload["max_uses"])
        what = "建兑换码 %s，%s" % (payload["code"], "不限人数" if uses is None else "最多 %s 人" % num_text(uses))
    else:
        uses = int(payload["count"])
        what = "生成 %s 个单次兑换码" % num_text(uses)
    if payload["campaign"]:
        what += "（活动 %s）" % payload["campaign"]
    each = [("%s 钻石" % num_text(payload["diamond"])) if payload["diamond"] else "",
            ("%s 黄金" % num_text(payload["coin"])) if payload["coin"] else "",
            item_names(payload["items"])]
    text = "%s：每人 %s，有效 %d 天" % (what, "，".join(x for x in each if x), payload["days"])
    if uses is None:
        return text + "；🔴 不限人数：有效期内来领的账号（包括小号）越多发得越多，没有总量上限"
    total = [("%s 钻石" % num_text(payload["diamond"] * uses)) if payload["diamond"] else "",
             ("%s 黄金" % num_text(payload["coin"] * uses)) if payload["coin"] else ""]
    if any(total):
        text += "；🔴 最多一共发出 %s" % "，".join(x for x in total if x)
    return text


def num_text(n: int) -> str:
    return "{:,}".format(int(n))


async def request_redeem(admin: Admin, draft: RedeemDraft, request_key: uuid.UUID) -> dict:
    payload = _check_redeem(draft)
    reason = _require_text(draft.note, "原因（内部备注）", 200)
    async with db.pool().acquire() as conn:
        async with conn.transaction():
            if payload["mode"] == "code" and await conn.fetchval(
                    "select 1 from redeem_codes where code = $1", payload["code"]):
                raise AdminRejected("这个兑换码已经有了（撤回过的也不能重用，换一个名字）", 409)
            return {"queued": True, **await _insert_request(
                conn, admin, "redeem_code", None, payload, _redeem_summary(payload)[:300], reason, request_key)}


async def _create_redeem_now(conn: asyncpg.Connection, payload: dict, actor: str, note: str) -> dict:
    starts = dt.datetime.fromisoformat(payload["starts_at"]) if payload.get("starts_at") else None
    common = (int(payload["diamond"]), int(payload["coin"]), list(payload["items"]), int(payload["days"]),
              payload["campaign"] or None, starts, note)
    if payload["mode"] == "code":
        code_id = await conn.fetchval(
            "select create_redeem_code(p_code => $1, p_max_uses => $2, p_actor => $3, p_diamond => $4,"
            " p_coin => $5, p_items => $6, p_days => $7, p_campaign => $8, p_starts_at => $9, p_note => $10)",
            payload["code"], None if payload["max_uses"] is None else int(payload["max_uses"]), actor, *common)
        return {"code": payload["code"], "code_id": int(code_id)}
    codes = await conn.fetchval(
        "select create_redeem_batch(p_count => $1, p_actor => $2, p_diamond => $3, p_coin => $4,"
        " p_items => $5, p_days => $6, p_campaign => $7, p_starts_at => $8, p_note => $9)",
        int(payload["count"]), actor, *common)
    campaign = await conn.fetchval("select campaign from redeem_codes where code = $1", codes[0])
    # 码本身不进审批结果（结果会出现在审批列表里，一批几千个太大，而且码是秘密）。导出走 export_redeem。
    return {"campaign": campaign, "count": len(codes)}


async def recent_redeem() -> list[dict]:
    """按活动归组：一批单次码是一行，没活动的码各自一行。"""
    async with db.pool().acquire() as conn:
        rows = await _optional(conn,
            "select campaign, count(*) as codes, min(code) as code,"
            "       sum(used_count)::bigint as used,"
            # 有一个不限人数（null）整组就不限；sum 会悄悄跳过 null，算出一个偏小的「总数」。
            "       case when bool_or(max_uses is null) then null else sum(max_uses) end::bigint as max_uses,"
            "       min(diamond) as diamond_min, max(diamond) as diamond_max,"
            "       min(coin) as coin_min, max(coin) as coin_max,"
            "       string_agg(distinct nullif(array_to_string(items, '、'), ''), ' / ') as items,"
            "       min(starts_at) as starts_at, max(expires_at) as expires_at,"
            "       count(withdrawn_at) as withdrawn, min(actor) as actor, max(code_id) as latest"
            " from redeem_codes group by coalesce(campaign, code), campaign"
            " order by latest desc limit 100")
    return [_row(r) for r in rows]


async def export_redeem(admin: Admin, campaign: str) -> list[dict]:
    """一个活动下全部的码。码是秘密：只给能改东西的管理员，而且记操作记录。"""
    campaign = _require_text(campaign, "活动", 32)
    async with db.pool().acquire() as conn:
        async with conn.transaction():
            rows = await conn.fetch(
                "select code, used_count, max_uses, withdrawn_at, expires_at from redeem_codes"
                " where campaign = $1 order by code_id", campaign)
            if not rows:
                raise AdminRejected("这个活动下没有兑换码", 404)
            await _audit(conn, admin, "redeem.export", None, {"campaign": campaign, "codes": len(rows)})
    return [_row(r) for r in rows]


async def withdraw_redeem(admin: Admin, code: str | None, campaign: str | None) -> dict:
    """撤回一个码，或者一整个活动。**不用批**：止血必须一个人立刻能做。"""
    async with db.pool().acquire() as conn:
        async with conn.transaction():
            try:
                if campaign:
                    count = int(await conn.fetchval("select withdraw_redeem_campaign($1)", campaign))
                else:
                    await conn.execute("select withdraw_redeem_code($1)", code or "")
                    count = 1
            except asyncpg.RaiseError as exc:
                raise AdminRejected(str(exc).split("\n")[0], 409) from None
            await _audit(conn, admin, "redeem.withdraw", None,
                         {"code": code, "campaign": campaign, "withdrawn": count})
    return {"withdrawn": count}


# --- 公告（不用批）------------------------------------------------------------------

ANNOUNCEMENT_FIELDS = ("kind", "status", "title_zh", "body_zh", "title_en", "body_en", "image", "popup",
                       "sort_order", "starts_at", "ends_at", "preview_codes")


def _parse_time(value: Any, what: str, required: bool) -> dt.datetime | None:
    if value in (None, ""):
        if required:
            raise AdminRejected("%s不能空" % what)
        return None
    try:
        parsed = dt.datetime.fromisoformat(str(value))
    except ValueError:
        raise AdminRejected("%s格式不对：%s" % (what, value)) from None
    if parsed.tzinfo is None:
        # 不带时区按哪个钟都是猜 —— 008 文件头那条。页面会带上 +08:00。
        raise AdminRejected("%s没带时区" % what)
    return parsed


def _announcement_values(fields: dict) -> list:
    kind = str(fields.get("kind", "news"))
    status = str(fields.get("status", "draft"))
    if kind not in announcements.KINDS:
        raise AdminRejected("页签只能是 %s" % "、".join(announcements.KINDS))
    if status not in ("draft", "published", "withdrawn"):
        raise AdminRejected("状态只能是 draft / published / withdrawn")
    image = str(fields.get("image", "")).strip()
    if image and not announcements.is_valid_image_path(image):
        raise AdminRejected("图片文件名只能用英文字母、数字、. _ - 和 /")
    starts = _parse_time(fields.get("starts_at"), "开始时间", True)
    ends = _parse_time(fields.get("ends_at"), "结束时间", False)
    if ends is not None and starts is not None and ends <= starts:
        raise AdminRejected("结束时间要晚于开始时间")
    return [kind, status, _require_text(str(fields.get("title_zh", "")), "中文标题", 60),
            str(fields.get("body_zh", "")), str(fields.get("title_en", "")).strip(),
            str(fields.get("body_en", "")), image, bool(fields.get("popup", False)),
            int(fields.get("sort_order", 0) or 0), starts, ends, str(fields.get("preview_codes", "")).strip()]


async def list_announcements() -> list[dict]:
    async with db.pool().acquire() as conn:
        # xmin 当版本号：两个人同时改同一条，后保存的那个会被告知「别人刚改过」，而不是悄悄覆盖。
        rows = await conn.fetch(
            "select *, xmin::text as version from announcements order by announcement_id desc limit 100")
    return [_row(r) for r in rows]


async def save_announcement(admin: Admin, announcement_id: int | None, fields: dict,
                            version: str | None, bump_revision: bool) -> dict:
    values = _announcement_values(fields)
    columns = ", ".join(ANNOUNCEMENT_FIELDS)
    async with db.pool().acquire() as conn:
        async with conn.transaction():
            try:
                if announcement_id is None:
                    placeholders = ", ".join("$%d" % (i + 1) for i in range(len(values)))
                    row = await conn.fetchrow(
                        "insert into announcements (%s) values (%s) returning announcement_id, revision"
                        % (columns, placeholders), *values)
                else:
                    sets = ", ".join("%s = $%d" % (name, i + 3) for i, name in enumerate(ANNOUNCEMENT_FIELDS))
                    row = await conn.fetchrow(
                        "update announcements set %s, revision = revision + $%d"
                        " where announcement_id = $1 and xmin::text = $2 returning announcement_id, revision"
                        % (sets, len(values) + 3),
                        announcement_id, version or "", *values, 1 if bump_revision else 0)
                    if row is None:
                        raise AdminRejected("这条公告刚被别人改过（或者不存在），刷新之后再改", 409)
            except asyncpg.CheckViolationError as exc:
                raise AdminRejected("数据库拒绝了：%s" % exc.constraint_name) from None
            await _audit(conn, admin, "announcement.save", None, {
                "announcement_id": row["announcement_id"], "status": values[1], "title_zh": values[2],
                "revision": row["revision"], "created": announcement_id is None})
    return {"announcement_id": row["announcement_id"], "revision": row["revision"]}


def _image_ext(data: bytes) -> str:
    if data.startswith(b"\x89PNG"):
        return "png"
    if data.startswith(b"\xff\xd8"):
        return "jpg"
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "webp"
    raise AdminRejected("只接受 PNG、JPG、WebP")


_CONTENT_TYPES = {"png": "image/png", "jpg": "image/jpeg", "webp": "image/webp"}


async def upload_announcement_image(admin: Admin, data: bytes,
                                    transport: httpx.AsyncBaseTransport | None = None) -> dict:
    """原图先在这里按玩家那边同一套规则检查一遍（通不过当场报错），再原样存进 Storage 公开桶。

    存的是原图不是转好的 WebP：账号服务器取图时会自己转（announcements.Board），
    这样换机器、清图片目录都不丢图。文件名是内容哈希 —— 同一张图传两次是同一个路径，
    换图一定是新路径（008 那条「换图就传新文件名」自动满足）。
    """
    ext = _image_ext(data)
    try:
        await asyncio.to_thread(announcements.prepare_image, data)
    except announcements.ImageRejected as exc:
        raise AdminRejected(str(exc)) from None
    s = get_settings()
    if not (s.supabase_url and s.supabase_secret_key):
        raise AdminRejected("服务器没配 GLORY_SUPABASE_SECRET_KEY，不能从这里传图。"
                            "请在 Supabase 后台传到 %s 桶，再把文件名填进来" % s.announcement_bucket, 503)
    path = "admin/%s/%s.%s" % (dt.datetime.now(dt.UTC).strftime("%Y-%m"),
                               hashlib.sha256(data).hexdigest()[:24], ext)
    url = "%s/storage/v1/object/%s/%s" % (s.supabase_url.rstrip("/"), s.announcement_bucket, path)
    key = s.supabase_secret_key.strip()
    headers = {"apikey": key, "Content-Type": _CONTENT_TYPES[ext], "x-upsert": "false"}
    if not key.startswith("sb_"):
        # 旧式的 service_role 密钥本身就是 JWT，要同时放进 Authorization。
        # 新式的 sb_secret_… 不是 JWT，只放 apikey（放进 Authorization 会被当成坏令牌）。
        headers["Authorization"] = "Bearer %s" % key
    try:
        async with httpx.AsyncClient(timeout=30.0, transport=transport) as client:
            resp = await client.post(url, headers=headers, content=data)
    except httpx.HTTPError as exc:
        raise AdminRejected("连不上 Storage（%s），稍后再试" % type(exc).__name__, 502) from None
    duplicate = resp.status_code in (400, 409) and "exist" in resp.text.lower()
    if resp.status_code >= 400 and not duplicate:
        # 不回显响应体全文：里面可能有桶的内部信息。
        raise AdminRejected("传到 Storage 失败（HTTP %d）" % resp.status_code, 502)
    async with db.pool().acquire() as conn:
        await _audit(conn, admin, "announcement.image", None, {"path": path, "bytes": len(data)})
    return {"path": path}


# --- 操作记录 -------------------------------------------------------------------------


async def recent_audit() -> list[dict]:
    async with db.pool().acquire() as conn:
        rows = await conn.fetch(
            "select a.audit_id, a.at, a.admin_name, a.action, a.player_id, p.friend_code, a.detail, a.ok"
            " from admin_audit a left join players p on p.player_id = a.player_id"
            " order by a.audit_id desc limit 200")
    return [_row(r) for r in rows]


# --- 服务控制：维护 / 关闭排位与休闲匹配（OPS-05）--------------------------------
#
# 两个开关**分别存**（database/035_service_control.sql）。
# 解除维护绝不能顺带把之前单独关掉的匹配打开 —— 这条在 035 和
# service_control.allows_matchmaking 里各写了一遍，测试也盯着。

_SERVICE_NOTICE_MAX = 500


async def service_control_state() -> dict:
    """后台读当前状态。**带内部字段**（谁改的、为什么）—— 这是后台页面，不是客户端接口。"""
    state = await service_control.read()
    return {
        "maintenance_enabled": state.maintenance,
        "matchmaking_enabled": state.matchmaking,
        "maintenance_notice_zh": state.maintenance_notice_zh,
        "maintenance_notice_en": state.maintenance_notice_en,
        "matchmaking_notice_zh": state.matchmaking_notice_zh,
        "matchmaking_notice_en": state.matchmaking_notice_en,
        "expected_back_at": state.expected_back_at,
        "change_reason": state.change_reason,
        "actor": state.actor,
        "changed_at": state.changed_at,
        "version": state.version,
        # 让后台能分辨「035 还没跑」和「数据库读不出来」—— 两者的现场完全不同。
        "source": state.source,
        # 现在有多少人在对局里（维护时这些人不会被踢）。None = 名册读不出来。
        "in_match_count": len(await service_control.players_in_match() or ()),
        "online_count": realtime.hub().player_count(),
    }


async def set_service_control(admin: Admin, *, version: int, maintenance: bool, matchmaking: bool,
                              maintenance_notice_zh: str = "", maintenance_notice_en: str = "",
                              matchmaking_notice_zh: str = "", matchmaking_notice_en: str = "",
                              expected_back_at: dt.datetime | None = None,
                              reason: str = "") -> dict:
    """改开关。`version` 是后台读到的那一版，对不上回 409 让它刷新再改。

    乐观并发而不是「禁用按钮」：任务书 §二.4 明确不接受用前端禁用代替服务端并发控制。
    两个管理员同时改时，后到的那个必须看到前一个的改动再决定。
    """
    reason = _require_text(reason, "变更原因", 500)
    notices = {
        "maintenance_notice_zh": (maintenance_notice_zh or "").strip()[:_SERVICE_NOTICE_MAX],
        "maintenance_notice_en": (maintenance_notice_en or "").strip()[:_SERVICE_NOTICE_MAX],
        "matchmaking_notice_zh": (matchmaking_notice_zh or "").strip()[:_SERVICE_NOTICE_MAX],
        "matchmaking_notice_en": (matchmaking_notice_en or "").strip()[:_SERVICE_NOTICE_MAX],
    }
    if expected_back_at is not None and expected_back_at.tzinfo is None:
        # 不猜时区。后台一律发带时区的时间（任务书 §二.6）。
        raise AdminRejected("预计恢复时间要带时区")

    async with db.pool().acquire() as conn:
        async with conn.transaction():
            row = await conn.fetchrow(
                "select version, maintenance_enabled from service_control where only_row for update")
            if row is None:
                raise AdminRejected("服务控制还没初始化，请先跑 database/035_service_control.sql", 503)
            if int(row["version"]) != int(version):
                raise AdminRejected(
                    "这份配置已经被另一个管理员改过（当前第 %d 版，你看到的是第 %d 版），"
                    "请刷新后再改" % (int(row["version"]), int(version)), 409)
            was_maintenance = bool(row["maintenance_enabled"])
            new_version = int(row["version"]) + 1
            await conn.execute(
                "update service_control set version = $1,"
                " maintenance_enabled = $2, matchmaking_enabled = $3,"
                " maintenance_notice_zh = $4, maintenance_notice_en = $5,"
                " matchmaking_notice_zh = $6, matchmaking_notice_en = $7,"
                " expected_back_at = $8, change_reason = $9, actor = $10, changed_at = now()"
                " where only_row",
                new_version, maintenance, matchmaking,
                notices["maintenance_notice_zh"], notices["maintenance_notice_en"],
                notices["matchmaking_notice_zh"], notices["matchmaking_notice_en"],
                expected_back_at, reason, admin.name)
            # 开、关、失败都记审计（任务书 §七.2 末尾）。
            await _audit(conn, admin, "service_control", None, {
                "version": new_version, "maintenance": maintenance, "matchmaking": matchmaking,
                "reason": reason, "expected_back_at": expected_back_at, **notices})

    # 🔴 写完立刻作废本进程缓存。单进程单实例（app/single_instance.py）保证了
    # 这一下就是全局生效 —— 新准入「即时」按权威状态拒绝靠的是这条路，不是等 TTL。
    service_control.invalidate()

    # 主动推给所有在线玩家，让他们立刻知道（任务书 §七.3.5「健康在线时 5 秒内通知」）。
    # 在 acquire 块**外面**发：绝不握着数据库连接 await 发送。
    # broadcast 内部是 gather + 每条超时，一个卡死的 socket 拖不住其余的。
    pushed = await realtime.hub().broadcast(service_control.push_message(await service_control.read()))

    kick = {"kicked": 0, "skipped": 0, "aborted": False}
    if maintenance and not was_maintenance:
        # 维护**刚打开**才踢。重复保存同一个开着的状态不该把人再踢一遍。
        kick = await service_control.kick_lobby_players()
    return {"version": new_version, "pushed": pushed, **kick}
