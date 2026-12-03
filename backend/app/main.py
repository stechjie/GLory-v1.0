"""Glory Game Backend —— 四层架构里的 ②。

    ① Godot ── HTTPS ──> ② 这里 ──> ④ Supabase (Auth + PostgreSQL)
    ① Godot ── ENet  ──> ③ 战斗服务器（另一条链路，见 docs/账号系统RFC.md 第六节）

职责边界（RFC 第三节）：
  - Godot **永远不直连** Supabase，只认 AccountManager 这一个门面打到这里。
  - 金币 / 钻石 / 抽卡 / 商城 / Rank / 奖励只能由这一层修改。
  - RLS 是第二道保险，不是游戏规则。

跑起来：
    backend/.venv/Scripts/python -m uvicorn app.main:app --reload --app-dir backend
"""

import asyncio
import logging
import sys
from pathlib import Path
from collections.abc import AsyncIterator
from contextlib import asynccontextmanager, suppress

from fastapi import FastAPI, Request
from fastapi.responses import JSONResponse
from fastapi.staticfiles import StaticFiles

from app import (admin, admission, analytics, announcements, bans, db, iap_sync, mail, maintenance, matchmaking,
                 party, realtime, schema_check, seasons, single_instance, voice_clips, world_chat)
from app.config import get_settings
from app import patch_service, patch_gate
from app.routes import patches as patch_routes
from app.routes import admin as admin_routes
from app.routes import announcements as announcement_routes
from app.routes import auth as auth_routes
from app.routes import battle_report as battle_report_routes
from app.routes import chat as chat_routes
from app.routes import debug as debug_routes
from app.routes import events as event_routes
from app.routes import friends as friends_routes
from app.routes import iap as iap_routes
from app.routes import loadout as loadout_routes
from app.routes import mail as mail_routes
from app.routes import matchmaking as matchmaking_routes
from app.routes import party as party_routes
from app.routes import me as me_routes
from app.routes import presence as presence_routes
from app.routes import profile as profile_routes
from app.routes import progression as progression_routes
from app.routes import reports as report_routes
from app.routes import shop as shop_routes
from app.routes import trial as trial_routes
from app.routes import steam_oidc as steam_oidc_routes
from app.routes import seven_day_login as seven_day_login_routes
from app.routes import season_pass as season_pass_routes
from app.routes import invites as invite_routes
from app.routes import join_requests as join_request_routes
from app.routes import redeem as redeem_routes
from app.routes import voice_clips as voice_clip_routes
from app.routes import world as world_routes
from app.routes import service_status as service_status_routes
from app.routes import ws as ws_routes

# Windows 控制台默认是 cp1252，中文日志会被转义成 以... 甚至直接抛
# UnicodeEncodeError。这里是应用入口，把两个流拧成 UTF-8 是合适的做法。
# （也可以用环境变量 PYTHONIOENCODING=utf-8，但那要求每个人都记得设。）
for _stream in (sys.stdout, sys.stderr):
    if hasattr(_stream, "reconfigure"):
        _stream.reconfigure(encoding="utf-8", errors="backslashreplace")

def _configure_logging() -> None:
    """给 glory.* 这组 logger 装上 handler。

    uvicorn 只配置它自己的 logger，不碰别人的。不做这一步，应用自己的
    `log.info()` 会被完全吞掉 —— 只有 WARNING 以上才会经 logging 的
    lastResort 漏到 stderr。

    这个坑很安静：代码里写满了 log.info，跑起来一条都看不到，而你以为记了。
    实测踩过一次 —— 登录成功那条日志始终不出现，一度以为是没执行到。
    """
    handler = logging.StreamHandler(sys.stdout)
    handler.setFormatter(logging.Formatter("%(levelname)s:     [%(name)s] %(message)s"))
    glory_log = logging.getLogger("glory")
    glory_log.handlers.clear()
    glory_log.addHandler(handler)
    glory_log.setLevel(logging.INFO)
    # 不往上冒泡，免得 uvicorn 的 root handler 再打一遍。
    glory_log.propagate = False


_configure_logging()

log = logging.getLogger("glory.backend")

settings = get_settings()


@asynccontextmanager
async def lifespan(_app: FastAPI) -> AsyncIterator[None]:
    # ⚠️ **这里重新取一次 settings，不用模块级那个。**
    #
    # 模块级 `settings` 是**导入时**求值的，而 lifespan 是运行时才跑。
    # 两者的差别在测试里会咬人：`monkeypatch.setenv` + `get_settings.cache_clear()`
    # 对模块级那份完全无效 —— 于是测试会真的去抢 48099 端口、真的连生产库，
    # 而且**看起来是通过的**（第一次总能抢到），直到 CI 并行或者
    # 本机正开着服务时才莫名其妙红一片。实测踩过（2026-09-10）。
    cfg = get_settings()

    missing = cfg.missing_keys()
    if missing:
        # 刻意**不**直接退出：骨架要能在还没建 Supabase 项目时跑起来，
        # 否则第 1 步就没法单独验证。真正需要密钥的接口会各自 fail closed。
        log.warning("以下配置项还没填，需要它们的接口会拒绝服务：%s", ", ".join(missing))

    # 🔴 单实例令牌要**第一个**抢，在连数据库、起后台任务之前。
    # 抢不到就该立刻退出，没必要先把池子建起来再失败。
    # 这一条与上面那条「配置没填也让它起来」不同：配置缺失只影响部分接口，
    # 而多开一个进程会让**一部分玩家收不到消息且毫无报错**，不能放行。
    lock = None
    if not cfg.disable_instance_lock:
        lock = single_instance.claim(cfg.instance_lock_port)

    try:
        if cfg.patch_firebase_site:
            patch_service.install(patch_service.PatchService(
                Path(cfg.patch_directory), cfg.patch_firebase_site,
                patch_service.deployment_identity(Path(__file__).resolve().parents[2], cfg.patch_deployment_id),
                godot_binary=cfg.patch_godot_binary))
            patch_service.current().configure_battle(cfg.patch_battle_desired, cfg.patch_battle_status,
                cfg.patch_battle_instance, cfg.patch_gameplay_channel)
        else:
            patch_service.install(None)
    except BaseException:
        single_instance.release(lock)
        raise

    # 连接串为空时 connect() 不建池也不抛异常 —— 同样是为了让骨架能单独起来。
    await db.connect(cfg.database_url)
    # 世界频道：从库里补回最近 100 条（app/world_chat.py）。不补的话每次部署完频道都是空的。
    # 019 没跑、库没配都只记日志 —— 第一次有人打开页签时会再补一次。
    if db.is_connected():
        # 结构自检（app/schema_check.py）。放在这里 —— 池子刚建好、还没开始服务，
        # 所以日志里它紧挨着启动行，部署完一眼就能看见。
        # 只报警不拦启动，理由同上面那条「配置没填也让它起来」。
        await schema_check.verify_and_log()
        await world_chat.warm_at_startup()

    # 巡检死连接。TCP 不会告诉你对端已经没了（手机进隧道、被系统冻结、
    # NAT 表项过期），没有它连接表只增不减。
    sweeper = asyncio.create_task(realtime.sweep_loop(realtime.hub()))
    # 定时清理过期私聊会话与好友请求日志（app/maintenance.py）。
    # 单实例保证了它只有一份在跑。
    cleaner = asyncio.create_task(maintenance.loop())
    # 同时在线上限与排队（app/admission.py）。必须在 yield 之前装好：第一条 WS 连进来
    # 就要用到它，而且重启预热期从这一刻算起。
    gate = admission.install(admission.Admission(
        admission.hub_send, limit=cfg.online_limit, config_path=cfg.admission_file))
    admitter = asyncio.create_task(admission.loop(gate))
    # 公告（app/announcements.py）：每 30 秒读一次表、取回并检查图片、推紧急公告。
    fetcher = announcements.StorageFetcher(cfg.supabase_url, cfg.announcement_bucket)
    board = announcements.install(announcements.Board.for_production(fetcher, media_dir=cfg.media_dir))
    notices = asyncio.create_task(announcements.loop(board))
    # 系统邮件（app/mail.py）：每 30 秒看一次新邮件，推给在线的收件人。
    postman = asyncio.create_task(mail.loop(mail.Postman.for_production()))
    # 匹配队列（app/matchmaking.py）。与 admission 同一个前提：进程内状态、单实例。
    # 重启 = 队列清空、待确认的对局作废 —— 高峰期别部署。
    party.install(party.Parties())
    matcher = asyncio.create_task(matchmaking.loop(matchmaking.install(
        matchmaking.Matchmaker(matchmaking.hub_send,
                               ai_fill_after_sec=matchmaking.ai_fill_after_from_settings()))))
    # 赛季结算（app/seasons.py）：每 5 分钟看一眼有没有到点的赛季。
    # 幂等不靠这个循环 —— 在 database/015 的 settle_season() 里认领 settled_at。
    seasonal = asyncio.create_task(seasons.loop())
    # 封号（app/bans.py）：每 10 秒看一眼在线的人里有没有刚被封的，有就踢下线。
    banhammer = asyncio.create_task(bans.loop())
    # 运营数据（app/analytics.py）：每 15 秒记在线人数，每分钟记谁在线、在线多久。
    # 进程内状态，同上；重启那一段在线曲线是空的（不是 0）。
    recorder = analytics.install(analytics.Recorder())
    counter = asyncio.create_task(analytics.loop(recorder))
    battle_patches = asyncio.create_task(patch_service.battle_loop(patch_service.current())) if patch_service.current() else None
    # 语音消息的文件清理（app/voice_clips.py）：每小时清过期登记行，再删没人引用的文件。
    # 公告图片是永久留着的，语音不能 —— 没有这个循环，媒体目录只增不减。
    voice_sweeper = asyncio.create_task(voice_clips.sweep_loop(cfg.media_dir))
    # 充值对账（app/iap_sync.py）：每分钟推一遍 Steam 待付款的单，每 10 分钟查退款、补 Google 消耗。
    # 没配好的平台整段跳过。游标在内存里，重启后从 30 天前重查（退款幂等）。
    reconciler = asyncio.create_task(iap_sync.loop())
    try:
        if patch_service.current() is not None:
            patch_service.current().restore_runtime()
        yield
    finally:
        if patch_service.current() is not None:
            try:
                patch_service.current().runtime.clear()
            except Exception:
                log.exception("Hotfix cleanup failed during server shutdown")
        # battle_patches 可能是 None（没有可用补丁时不建任务），所以下面留着 None 守卫；
        # voice_sweeper 一定不是 None，放同一个元组里是安全的。
        for task in (sweeper, cleaner, admitter, notices, postman, matcher, seasonal, banhammer,
                     counter, battle_patches, voice_sweeper, reconciler):
            if task is None:
                continue
            task.cancel()
            with suppress(asyncio.CancelledError):
                await task
        # 最后不到一分钟的在线时长。要在断开数据库之前。
        await analytics.flush_on_shutdown(recorder)
        await fetcher.aclose()
        await db.disconnect()
        single_instance.release(lock)


def doc_urls(is_dev: bool) -> dict[str, str | None]:
    """交互文档与 OpenAPI schema 的暴露策略。

    生产环境下**三个都必须是 None**。

    实测踩过：只关了 docs_url / redoc_url，漏了 openapi_url，于是线上
    /openapi.json 仍然返回 200 —— 那份 JSON 是完整的接口清单（每个端点、
    每个字段、每种参数），等于把攻击面图纸白送出去。/docs 关掉了看着像没事，
    实际最有价值的那份还开着。

    三个写在一起、由一个开关决定，就不会再漏其中一个。有测试钉着。
    """
    if not is_dev:
        return {"docs_url": None, "redoc_url": None, "openapi_url": None}
    return {"docs_url": "/docs", "redoc_url": None, "openapi_url": "/openapi.json"}


app = FastAPI(
    title="Glory Backend",
    version="0.1.0",
    lifespan=lifespan,
    **doc_urls(settings.is_dev),
)


@app.middleware("http")
async def check_patch_version(request: Request, call_next):
    # Server-signed battle reports have independent authentication. The launch
    # manifest must stay reachable before a client has updated. The battle
    # server's own delivery carries no client patch headers at all.
    if request.url.path.startswith("/v1/") and request.url.path not in (
            "/v1/patches/check", "/v1/battle/report", "/v1/internal/battle/report"):
        problem = patch_gate.problem(request.headers)
        if problem:
            return JSONResponse(status_code=problem["status"], content={
                "code": problem["code"], "detail": problem["detail"]}, headers={"Cache-Control": "no-store"})
    return await call_next(request)


@app.exception_handler(bans.AccountBanned)
async def account_banned(_request: Request, exc: bans.AccountBanned) -> JSONResponse:
    """被封的玩家调任何接口都走到这里（app/bans.py）。

    🔴 **403，不是 401** —— 旧版客户端收到 401 会清凭证、自动注册新号。
    detail 是一句完整的话：旧版客户端只会原样显示 detail。新版看 code 与 ban 自己排版。
    """
    return JSONResponse(status_code=403, content={
        "detail": exc.ban.message(),
        "code": bans.ERROR_CODE,
        "ban": exc.ban.to_client(),
    })


@app.exception_handler(admin.AdminRejected)
async def admin_rejected(_request: Request, exc: admin.AdminRejected) -> JSONResponse:
    """网页后台的业务拒绝（app/admin.py）。message 直接显示在后台页面上。"""
    return admin_routes.rejected_response(exc)


app.include_router(auth_routes.router)
app.include_router(steam_oidc_routes.router)
app.include_router(me_routes.router)
app.include_router(profile_routes.router)
app.include_router(progression_routes.router)
app.include_router(friends_routes.router)
app.include_router(join_request_routes.router)
app.include_router(presence_routes.router)
app.include_router(chat_routes.router)
app.include_router(voice_clip_routes.router)
app.include_router(world_routes.router)
app.include_router(report_routes.router)
app.include_router(announcement_routes.router)
app.include_router(shop_routes.router)
app.include_router(trial_routes.router)
# 充值（docs/充值系统设计.md）。每个平台的开关默认关，关着时建单回 503。
app.include_router(iap_routes.router)
app.include_router(iap_routes.notify_router)
app.include_router(seven_day_login_routes.router)
app.include_router(season_pass_routes.router)
app.include_router(invite_routes.router)
app.include_router(redeem_routes.router)
app.include_router(loadout_routes.router)
app.include_router(mail_routes.router)
app.include_router(battle_report_routes.router)
# 运营数据：游戏上报的事件（docs/运营数据.md 第六节）。
app.include_router(event_routes.router)
app.include_router(matchmaking_routes.router)
app.include_router(party_routes.router)
app.include_router(matchmaking_routes.me_router)
# 不要登录：维护中的玩家本来就登不进来，要让他问得到「为什么」。
app.include_router(service_status_routes.router)
app.include_router(ws_routes.router)
# 网页运营后台（docs/运营后台设计.md）。只认后台自己的会话，不收玩家令牌。
app.include_router(admin_routes.router)
app.include_router(patch_routes.router)

# 自检接口只在开发环境挂载。生产上它会把表结构和 RLS 状态说得太清楚，
# 而且没有任何生产用途 —— 少一个入口就少一个面。
if settings.is_dev:
    app.include_router(debug_routes.router)

# 语音消息的音频文件（app/voice_clips.py 写进 media_dir 的 <sha256>.ogg）。
#
# 生产上这一步是 Caddy 干的（deploy/Caddyfile 的 `handle_path /media/*` → root
# /var/lib/glory-media），后端前面有反代，所以后端自己不发文件。
# 本地测试服没有 Caddy，客户端又要 GET /media/<media> 才能放语音 ——
# 少了这一段，症状是：语音能录、能上传（如果 ffmpeg 在），但对方点播放没声音
# （_download 拿到 404 → 返回空字节 → 气泡静默不播）。
#
# 🔴 只在 media_dir 非空时挂载：线上 media_dir 由 systemd StateDirectory 给，
# 值不是空；任何 media_dir 为空的部署（含老配置）行为完全不变，不受影响。
if settings.media_dir:
    _media_root = Path(settings.media_dir)
    _media_root.mkdir(parents=True, exist_ok=True)
    app.mount("/media", StaticFiles(directory=str(_media_root)), name="media")


@app.get("/health")
def health() -> dict:
    """存活探针。

    只报「配没配」，**绝不报值本身** —— health 端点通常对外可达。
    """
    missing = settings.missing_keys()
    return {
        "status": "ok",
        "environment": settings.environment,
        "configured": not missing,
        "missing_config": missing,
    }
