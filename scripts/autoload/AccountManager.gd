extends Node
# 账号门面。**Godot 侧唯一与账号后端说话的地方。**
#
# 这条规矩来自 docs/账号系统RFC.md 第三节：UI、玩法、商城都只认这个门面，
# 谁都不许自己拼 HTTP 请求。换后端时要改的是这一个文件，不是几十个 .gd。
# 与 NetworkService（战斗链路）平级 —— 那条走 ENet，这条走 HTTPS，互不相干。
#
# 启动流程：
#
#   本地有 refresh token？
#      有 ──> POST /v1/auth/refresh
#              成功 ──> 登录完成
#              401  ──> 凭证已失效，清掉，往下走
#      没有 ─> 这台设备能用 Google / Apple 登录？
#                能 ──> 停下来，等玩家在启动页选（awaiting_choice）：
#                        游客 → login_as_guest() → POST /v1/auth/anonymous
#                        Google → login_with_provider() → POST /v1/auth/provider
#                不能 → POST /v1/auth/anonymous（带上本机 player_id）
#
# ⚠️ **绝不能反过来先试匿名注册。** /v1/auth/anonymous 天然不幂等，
# 每调一次就在 Supabase 多一个用户、在 players 多一行 —— 玩家每次启动都会
# 变成新玩家，进度看起来就没了。有凭证时必须走 refresh。
#
# Google / Apple 的设计见 docs/三方登录设计.md。

const AccountConfig := preload("res://scripts/account/AccountConfig.gd")
const SignInBridge := preload("res://scripts/account/SignInBridge.gd")
const SteamBridge := preload("res://scripts/account/SteamBridge.gd")
const NetDiag := preload("res://scripts/account/NetDiag.gd")
const BillingBridge := preload("res://scripts/account/BillingBridge.gd")

signal login_started()
signal login_succeeded(player_id: String, player_name: String)
signal login_failed(reason: String)
# 登出（含注销账号）。WebSocket 与私聊的客户端状态靠它收尾。
signal logged_out()
# 新装、本机没凭证、又能用 Google / Apple：login() 停在这里，等启动页让玩家选。
signal login_choice_needed()
# 换成了另一个账号（资料页「切换账号」、绑定冲突时「切换到那个账号」）。
# Main 收到后回启动页，按新账号把进门那一套重新走一遍。
signal account_switched()
signal account_deleted(apple_revocation_required: bool)
# 绑上了 Google / Apple。资料页的「账号与登录」与主菜单名牌的红点据此刷新。
signal identities_changed()
# 账号被封（登录时、游戏中都可能）。info = {"reason", "ends_at"}，ends_at 为 null 是永久。
signal account_banned(info: Dictionary)

# 被封时后端 403 响应体里的 code（backend/app/bans.py 的 ERROR_CODE，test_bans 钉着）。
# 🔴 **被封是 403，不是 401**：401 在这里的意思是「凭证失效、清掉重新注册」——
# 被封的人要是走了那条路，就等于自动换了个新号。本机凭证必须留着，解封后还是这个号。
const BANNED_CODE := "account_banned"

enum State { IDLE, WORKING, LOGGED_IN, FAILED }

# 失败分类。**给日志与 bug 报告用的稳定标识，不是给玩家看的文案。**
#
# 为什么不直接用 last_error 那句话：它可能带上后端地址或上游返回的原文，
# 而 IssueReport 顶部的隐私规则明写着「绝不带服务器地址」——报告是要被粘进
# 聊天窗口的。分类是枚举名，粘到哪都安全，而且不会因为改了一句提示文案就让
# 日志里的历史记录对不上。
enum Failure {
	NONE,
	OFFLINE,        # 请求没发出去 / 没收到响应：断网、后端没起、DNS、超时
	RATE_LIMITED,   # 429，注册太频繁
	SERVER_ERROR,   # 5xx，后端或它上游出错
	AUTH_REJECTED,  # 401，凭证不再有效（正常流程会自动改走注册，走到这说明注册也失败了）
	CONFLICT,       # 409 且重签后仍冲突
	BAD_RESPONSE,   # HTTP 200 但响应里缺东西
	UNKNOWN,
	BANNED,         # 403 account_banned，账号被封（ban_info 里有原因与解封时间）
}

var state: int = State.IDLE
var player_id := ""
var player_name := ""
# 给人看的一句话，可能含地址等细节。**不要**把它写进结构化日志或 IssueReport。
var last_error := ""
# 给机器看的分类，可以安全地进日志与报告。
var last_failure: int = Failure.NONE
# 被封时后端给的 {"reason", "ends_at"}。只在 last_failure == BANNED 时有意义。
var ban_info: Dictionary = {}

# access token **只在内存里**，永不落盘。
#
# 它一小时就过期，存它没有任何收益，却多一处会泄漏的地方（日志、崩溃报告、
# 玩家发来的截图）。落盘的只有 refresh token，在 SaveManager.ACCOUNT_PATH。
var _access_token := ""
var _login_session_id := ""
var _session_generation := 0

func login_session_id() -> String:
	return _login_session_id

func invalidate_login_session() -> void:
	_session_generation += 1
	_access_token = ""
	_login_session_id = ""
	_token_expires_at = 0.0
	_refresh_dead = true
	state = State.IDLE

# access token 的到期时刻（本机墙钟，unix 秒）。0 = 不知道 / 没登录。
#
# 🔴 **必须用墙钟，不能用 Timer。** 手机切到后台时引擎不跑帧，Timer 也跟着停；
# 回到前台时它还以为离过期很远，而令牌早就过期了。
var _token_expires_at := 0.0
# 续期的单飞标志：同一时刻只允许一次续期在飞。
# 🔴 Supabase 的 refresh token 会轮换：两次并发续期拿同一张旧票去换，后到的那次
# 会被当成重放，严重时整条会话被吊销 —— 玩家直接掉号。
var _refreshing := false
signal _refresh_finished(ok: bool)
# 续期被 401 拒过 = 凭证已经失效。**不在会话中途改走匿名注册**（那等于游戏开着开着
# 换了一个号），等下次启动由 login() 按原流程处理。
var _refresh_dead := false
var _last_refresh_failed_at := 0.0

# 登录流程的互斥标志。**只保护登录**，不保护资料等其它请求 ——
# 那些是可以并发的，见 _request 顶部关于「每次自建 HTTPRequest」的说明。
var _busy := false
# 主动切换期间保留旧凭据，暂停旧会话请求与实时连接；不屏蔽真正的被顶号/封禁。
var _switching_account := false


func is_switching_account() -> bool:
	return _switching_account

# 在等玩家选登录方式（见文件头的启动流程）。Bootstrap 据此显示三个按钮、不自动重试。
var awaiting_choice := false
# 玩家在启动页点了「开始游戏（游客）」。之后的 login() 不再停下来问。
var _guest_chosen := false
# 上一次 Google / Apple 登录失败的原因，启动页那几个按钮下面显示。
var choice_error := ""


func is_logged_in() -> bool:
	return state == State.LOGGED_IN and not player_id.is_empty()


func is_banned() -> bool:
	return last_failure == Failure.BANNED


# 游戏中得知被封（任何接口回 403 account_banned，或 RealtimeService 收到 banned）。
#
# 丢掉内存里的 access token：之后的请求在本地就被挡住，不再一次次去撞服务器。
# 🔴 **本机的 refresh token 不动** —— 解封后重试登录，还是原来这个号。
func note_banned(info: Dictionary) -> void:
	if not info.is_empty():
		ban_info = info
	var already := is_banned()
	_access_token = ""
	_token_expires_at = 0.0
	state = State.FAILED
	last_failure = Failure.BANNED
	last_error = "账号已被封禁"
	if already:
		return
	push_warning("[ACCOUNT] 账号已被封禁")
	_emit_status()
	account_banned.emit(ban_info)


# 内存里的 access token。给以后需要带令牌的接口用；**不要写进任何文件或日志**。
func access_token() -> String:
	return _access_token


# --- 登录 ---------------------------------------------------------------------

# 启动时调一次。重复调用在进行中会被忽略，避免连点两次开出两个账号。
func login() -> void:
	if _busy:
		return
	_busy = true
	state = State.WORKING
	last_error = ""
	last_failure = Failure.NONE
	login_started.emit()

	var saved: Dictionary = SaveManager.load_account_credentials()
	var refresh_token := str(saved.get("refresh_token", ""))
	# 电脑版、共用电脑：本机这张凭证是别的 Steam 用户的，就不用它（不然 B 会进到 A 的号里）。
	# 清掉没有损失 —— A 的号绑着他自己的 Steam，下次他用 Steam 一登就回来了。
	if not refresh_token.is_empty() and SteamBridge.available() \
			and SteamBridge.remembered_owner() != SteamBridge.steam_id():
		print("[ACCOUNT] 本机凭证属于另一个 Steam 用户，改用现在这个 Steam 登录")
		SaveManager.clear_account_credentials()
		SteamBridge.forget_owner()
		refresh_token = ""
	if not refresh_token.is_empty():
		var refreshed := await _post("/v1/auth/refresh", {"refresh_token": refresh_token})
		if int(refreshed.get("code", 0)) == 200:
			_finish_success(refreshed.get("body", {}))
			return
		if int(refreshed.get("code", 0)) == 401:
			# 凭证过期 / 已被轮换掉 / 被吊销。清干净再走注册，
			# 留着只会让下次启动再失败一次。
			print("[ACCOUNT] refresh 凭证已失效，改走匿名注册")
			SaveManager.clear_account_credentials()
		elif bool(refreshed.get("banned", false)):
			# 被封。🔴 凭证**不清**、也**不注册新号**（见 BANNED_CODE 的注释）。
			ban_info = refreshed.get("ban", {})
			_finish_failure(str(refreshed.get("error", "账号已被封禁")), Failure.BANNED)
			account_banned.emit(ban_info)
			return
		else:
			# 网络不通、后端没起、5xx —— 这些**不是**凭证问题。
			# 这时候绝不能去注册新账号：那会把一个临时故障变成永久丢号。
			_finish_failure(str(refreshed.get("error", "刷新失败")),
				classify(int(refreshed.get("code", 0))))
			return

	# 新装（或凭证失效）：能用 Google / Apple 就先停下来问。换手机的老玩家要在这里找回旧号 ——
	# 直接开游客号的话，他得先过完新手教学才找得到「切换账号」（docs/三方登录设计.md 第一节）。
	# 电脑版（Steam）同理：问「用 Steam 进入 / 我在手机上玩过」，不开游客号。
	if not _guest_chosen and (SignInBridge.any_available() or SteamBridge.available()):
		awaiting_choice = true
		state = State.IDLE
		_busy = false
		_emit_status()
		login_choice_needed.emit()
		return

	var created := await _post("/v1/auth/anonymous", {"player_id": PlayerProfile.player_id})
	if int(created.get("code", 0)) == 200:
		_finish_success(created.get("body", {}))
		return
	if int(created.get("code", 0)) == 409:
		# 本机签发的 player_id 撞号了（概率约等于零）。服务器不许我们接管别人的
		# 账号，只能重签一个再试一次。见 backend/app/routes/auth.py 里同一处说明。
		push_warning("[ACCOUNT] player_id 已被占用，重新签发后重试")
		PlayerProfile.reissue_player_id()
		var retried := await _post("/v1/auth/anonymous", {"player_id": PlayerProfile.player_id})
		if int(retried.get("code", 0)) == 200:
			_finish_success(retried.get("body", {}))
			return
		_finish_failure(str(retried.get("error", "注册失败")),
			classify(int(retried.get("code", 0))))
		return
	_finish_failure(str(created.get("error", "注册失败")),
		classify(int(created.get("code", 0))))


func logout() -> void:
	if not _access_token.is_empty() and not _login_session_id.is_empty():
		_request(HTTPClient.METHOD_POST, "/v1/auth/logout", {}, true, false)
	_login_session_id = ""
	_session_generation += 1
	SaveManager.clear_account_credentials()
	_access_token = ""
	_token_expires_at = 0.0
	_refresh_dead = false
	player_id = ""
	player_name = ""
	state = State.IDLE
	# 下一次 login() 重新问一遍登录方式（注销之后、切换账号之后都该回到那三个按钮）。
	_guest_chosen = false
	awaiting_choice = false
	choice_error = ""
	# 资料缓存必须一起清。留着的话，下一个人在这台设备上登录后，
	# 主菜单名牌会先画出上一个账号的昵称与好友码，直到第一次拉取回来。
	profile = {}
	profile_changed.emit(profile)
	logged_out.emit()


# --- Google / Apple（docs/三方登录设计.md）------------------------------------------

# 后端回绑定冲突时的原因码（backend/app/routes/auth.py 的 IDENTITY_TAKEN，test_third_party_login 钉着）。
const IDENTITY_TAKEN := "identity_taken"


# 启动页「开始游戏（游客）」。
func login_as_guest() -> void:
	_guest_chosen = true
	awaiting_choice = false
	choice_error = ""
	login()


# 启动页「用 Google 登录」。绑过号的回到那个号；没见过的 Google 用它开一个新号。
#
# 失败时回到「等玩家选」，原因放进 choice_error，**不进 FAILED**：FAILED 那条路会自动退避重试，
# 重试的是 login()，而 login() 又会停下来问 —— 界面会在两种状态之间来回跳。
func login_with_provider(provider: String, id_token: String, nonce: String) -> Dictionary:
	if _busy:
		return {"code": 0, "error": localized_error("正在登录，请稍候")}
	_busy = true
	awaiting_choice = false
	choice_error = ""
	state = State.WORKING
	last_error = ""
	last_failure = Failure.NONE
	login_started.emit()
	var result := await _provider_post(provider, id_token, nonce, PlayerProfile.player_id)
	if int(result.get("code", 0)) == 409:
		# 同 login()：本机签的 player_id 撞号（只在这个 Google 第一次建号时用得上）。
		PlayerProfile.reissue_player_id()
		result = await _provider_post(provider, id_token, nonce, PlayerProfile.player_id)
	if int(result.get("code", 0)) == 200:
		_finish_success(result.get("body", {}))
		return result
	if bool(result.get("banned", false)):
		ban_info = result.get("ban", {})
		_finish_failure(str(result.get("error", "账号已被封禁")), Failure.BANNED)
		account_banned.emit(ban_info)
		return result
	_busy = false
	state = State.IDLE
	awaiting_choice = true
	choice_error = str(result.get("error", "登录失败，请重试"))
	_emit_status()
	login_choice_needed.emit()
	return result


# 资料页「切换账号」、绑定冲突时「切换到那个账号」。
#
# **先拿到新账号的登录，成功了才动本地** —— 反过来的话，新账号登不上时
# 旧账号的凭证已经扔了，游客号就此丢失。成功后发 account_switched，Main 回启动页重新进门。
func switch_with_provider(provider: String, id_token: String, nonce: String) -> Dictionary:
	if _busy:
		return {"code": 0, "error": localized_error("正在登录，请稍候")}
	_busy = true
	_switching_account = true
	var previous_generation := _session_generation
	var previous_player := player_id
	var previous_session := _login_session_id
	var resume_realtime := RealtimeService.pause_for_account_switch()
	# 已在飞的续期可能已轮换 refresh token，先保存它，再隔离旧会话响应。
	# 新的旧会话请求/续期已被 _switching_account 挡住。
	if _refreshing:
		await _refresh_finished
	if previous_generation != _session_generation or previous_player != player_id \
			or previous_session != _login_session_id or RealtimeService.is_kicked() or is_banned():
		_switching_account = false
		_busy = false
		return {"code": 0, "error": localized_error("当前登录状态已改变，请重新登录")}
	# 服务端 /provider 会先撤销旧 sid。已在飞的 presence/profile 等响应必须失效，
	# 否则它们的旧 sid 409 可能先把这次主动登录误判为被另一台设备顶号。
	_session_generation += 1
	var switch_generation := _session_generation
	# 不带本机 player_id：它正被当前这个号用着，带上去只会撞号。
	var result := await _provider_post(provider, id_token, nonce, "")
	_switching_account = false
	_busy = false
	if int(result.get("code", 0)) != 200:
		if switch_generation == _session_generation and previous_session == _login_session_id \
				and previous_player == player_id and is_logged_in() and not is_banned():
			# 只尝试恢复原 sid；不重新登录、不清 kicked、不自动取得另一台设备的会话。
			RealtimeService.resume_after_account_switch(resume_realtime)
		return result
	var same_player := str((result.get("body", {}) as Dictionary).get("player_id", "")) == player_id
	logout()
	if not same_player:
		PlayerProfile.reset_account_state()
	_finish_success(result.get("body", {}))
	account_switched.emit()
	return result


# 资料页「绑定 Google」。成功后编号、宠物、钻石、段位都不变，只是多了一种登录方式。
# 冲突（这个 Google 已经属于别的号）时 result.reason == IDENTITY_TAKEN。
func link_provider(provider: String, id_token: String, nonce: String) -> Dictionary:
	var result := await _request(HTTPClient.METHOD_POST, "/v1/auth/link",
		{"provider": provider, "id_token": id_token, "nonce": nonce}, true)
	if int(result.get("code", 0)) != 200:
		return result
	# 后端回的是一套新凭证（Supabase 绑完就换），换法和续期一模一样。
	if not _apply_refreshed_session(result.get("body", {})):
		return {"code": 0, "error": localized_error("已经绑上了，但这台设备没能更新登录状态，请重启游戏")}
	identities_changed.emit()
	return result


# {"is_anonymous": bool, "identities": [{"provider", "email"(打过码)}]}，在 result.body 里。
func list_identities() -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/auth/identities", null, true)


# 当前登录的是不是游客号（没绑任何登录方式）。**只用来画红点和资料页那句话** ——
# 从 access token 里读 is_anonymous、不验签：这里不做任何权限判断，服务端每次都自己验。
func is_guest() -> bool:
	return bool(token_claims(_access_token).get("is_anonymous", false))


static func token_claims(token: String) -> Dictionary:
	var parts := token.split(".")
	if parts.size() < 2 or parts[1].is_empty():
		return {}
	var payload := parts[1].replace("-", "+").replace("_", "/")
	# 先验字符：Marshalls 遇到坏输入会往引擎日志里打红字，查错的人会被它带偏。
	var allowed := RegEx.create_from_string("^[A-Za-z0-9+/]+$")
	if allowed.search(payload) == null:
		return {}
	while payload.length() % 4 != 0:
		payload += "="
	var raw := Marshalls.base64_to_raw(payload)
	if raw.is_empty():
		return {}
	var json := JSON.new()
	if json.parse(raw.get_string_from_utf8()) != OK or not (json.data is Dictionary):
		return {}
	return json.data


# --- Steam（电脑版，docs/三方登录设计.md 第八节）--------------------------------------------

# 是不是 Steam 电脑版（插件在、Steam 开着并已登录）。启动页据此决定出哪两个按钮。
func is_steam_build() -> bool:
	return SteamBridge.available()


# 启动页「用 Steam 进入游戏」：这个 Steam 绑过号（自己开的、从手机关联过来的）就回那个号，没有就开新号。
# 失败处理同 login_with_provider：回到「等玩家选」，原因放进 choice_error。
func login_with_steam() -> Dictionary:
	if _busy:
		return {"code": 0, "error": "正在登录，请稍候"}
	_busy = true
	awaiting_choice = false
	choice_error = ""
	state = State.WORKING
	last_error = ""
	last_failure = Failure.NONE
	login_started.emit()
	var result := await _steam_post("/v1/auth/steam", PlayerProfile.player_id)
	if int(result.get("code", 0)) == 409 and str(result.get("reason", "")) != IDENTITY_TAKEN:
		PlayerProfile.reissue_player_id()
		result = await _steam_post("/v1/auth/steam", PlayerProfile.player_id)
	if int(result.get("code", 0)) == 200:
		SteamBridge.remember_owner(SteamBridge.steam_id())
		_finish_success(result.get("body", {}))
		return result
	if bool(result.get("banned", false)):
		ban_info = result.get("ban", {})
		_finish_failure(str(result.get("error", "账号已被封禁")), Failure.BANNED)
		account_banned.emit(ban_info)
		return result
	_busy = false
	state = State.IDLE
	awaiting_choice = true
	choice_error = str(result.get("error", "登录失败，请重试"))
	_emit_status()
	login_choice_needed.emit()
	return result


# 电脑：「我在手机上玩过」。成功时 body = {code, poll_token, expires_in, name}。
func steam_link_begin() -> Dictionary:
	return await _steam_post("/v1/auth/steam/link-code", "")


# 电脑轮询关联结果：pending / linked / taken / expired（backend/app/steam_link.py）。连不上时回 ""。
func steam_link_status(poll_token: String) -> String:
	var result := await _request(HTTPClient.METHOD_POST, "/v1/auth/steam/link-code/status",
		{"poll_token": poll_token}, false)
	if int(result.get("code", 0)) != 200:
		return ""
	return str((result.get("body", {}) as Dictionary).get("state", ""))


# 手机：输完码先看是谁的 Steam。成功时 body = {name, expires_in}；码不对 404。
func steam_link_preview(code: String) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/auth/steam/link-code/preview", {"code": code}, true)


# 手机：确认关联。后端回的是一套新凭证（同 link_provider），换法和续期一样。
# 这个 Steam 已经属于别的号时 result.reason == IDENTITY_TAKEN。
func steam_link_confirm(code: String) -> Dictionary:
	var result := await _request(HTTPClient.METHOD_POST, "/v1/auth/steam/link-code/confirm", {"code": code}, true)
	if int(result.get("code", 0)) != 200:
		return result
	if not _apply_refreshed_session(result.get("body", {})):
		return {"code": 0, "error": "已经关联上了，但这台设备没能更新登录状态，请重启游戏"}
	identities_changed.emit()
	return result


# 带上一张新的 Steam 票去请求。票几分钟就过期、而且用过就该作废，所以每个请求现要一张。
func _steam_post(path: String, proposed_player_id: String) -> Dictionary:
	var ticket: Dictionary = await SteamBridge.ticket(get_tree())
	if not bool(ticket.get("ok", false)):
		return {"code": 0, "error": str(ticket.get("error", "没有连上 Steam"))}
	var payload := {"ticket": str(ticket.get("ticket", ""))}
	if not proposed_player_id.is_empty():
		payload["player_id"] = proposed_player_id
	var result := await _post(path, payload)
	# 服务器已经验完（或这一趟没送到，票也不会再用）：交回 Steam 作废。下次重试会要一张新票。
	SteamBridge.cancel_ticket(int(ticket.get("handle", 0)))
	return result


func _provider_post(provider: String, id_token: String, nonce: String, proposed_player_id: String) -> Dictionary:
	var payload := {"provider": provider, "id_token": id_token}
	if not nonce.is_empty():
		payload["nonce"] = nonce
	if not proposed_player_id.is_empty():
		payload["player_id"] = proposed_player_id
	return await _post("/v1/auth/provider", payload)


func _finish_success(body: Dictionary) -> void:
	_login_session_id = str(body.get("session_id", ""))
	player_id = str(body.get("player_id", ""))
	player_name = str(body.get("player_name", ""))
	if bool(body.get("created", false)) and not player_id.is_empty():
		PlayerProfile.pending_nickname_setup_account = player_id
		PlayerProfile.language_selected = false
		PlayerProfile.save_profile()
	_access_token = str(body.get("access_token", ""))
	_note_token_lifetime(body)
	_refresh_dead = false
	ban_info = {}
	var refresh_token := str(body.get("refresh_token", ""))

	# ⚠️ 必须存**返回的**那个 refresh token。Supabase 默认轮换，
	# 存回旧的等于下次刷新必失败。
	if not refresh_token.is_empty() and not player_id.is_empty():
		SaveManager.save_account_credentials(refresh_token, player_id)
	# 登回的是一个玩过的老号（backend/app/routes/auth.py 的 onboarded）：不再从头教学。
	# 放在 login_succeeded 之前 —— 启动页一放行，Main 就按本机的教学状态决定进教学还是主菜单。
	if bool(body.get("onboarded", false)):
		PlayerProfile.adopt_account_onboarded()

	state = State.LOGGED_IN
	last_failure = Failure.NONE
	_busy = false
	# 只打 player_id，**不打任何 token**。
	print("[ACCOUNT] 登录成功 player_id=%s" % player_id)
	_emit_status()
	login_succeeded.emit(player_id, player_name)


func _finish_failure(reason: String, failure: int = Failure.UNKNOWN) -> void:
	state = State.FAILED
	last_error = reason
	last_failure = failure
	_busy = false
	# push_warning 只在编辑器/调试里显眼，真机上没人看得到；结构化那行才是
	# 能在 logcat 里被 tools/android_logcat_errors.py 扫到的。两条都留。
	push_warning("[ACCOUNT] 登录失败：%s" % reason)
	_emit_status()
	login_failed.emit(reason)


# --- 令牌续期（docs/聊天系统设计.md 第二节「token 过期后重连」）----------------
#
# access token 一小时就过期（backend/app/jwt_verify.py：exp = iat + 3600）。
# 在这之前，登录之后**从来没有续过期** —— 开着游戏满一小时，好友列表、在线心跳
# 全部开始 401，而界面只会显示「请求失败」。私聊是第一个让这件事显形的功能：
# 聊天界面常开，WebSocket 断线重连时拿着过期令牌会永远握手失败。
#
# 做法是**按需续期**，不是定时器（理由见 _token_expires_at 的注释）：
#   1. 每次带令牌的请求之前，看墙钟离到期是否不足 TOKEN_REFRESH_MARGIN_SEC，是就先续
#   2. 请求仍然收到 401（令牌被提前吊销、本机时钟不准），续一次、重试一次
#   3. RealtimeService 建连之前同样先 ensure_fresh_token()

const TOKEN_REFRESH_MARGIN_SEC := 120.0
# 续期失败（断网、5xx）之后多久内不再试。在线心跳 10 秒一次，
# 断网时每一次都去续期只会把续期接口的限流额度打光。
const REFRESH_RETRY_COOLDOWN_SEC := 15.0


func _note_token_lifetime(body: Dictionary) -> void:
	var expires_in := int(body.get("expires_in", 0))
	# 后端没给就按 Supabase 默认的一小时算。宁可早续，不要晚续。
	if expires_in <= 0:
		expires_in = 3600
	_token_expires_at = Time.get_unix_time_from_system() + float(expires_in)


func _token_needs_refresh() -> bool:
	return _token_expires_at > 0.0 \
		and Time.get_unix_time_from_system() >= _token_expires_at - TOKEN_REFRESH_MARGIN_SEC


# 令牌够新就直接返回 true；快过期了就先续。给 RealtimeService 建连前用。
func ensure_fresh_token() -> bool:
	if _switching_account:
		return false
	if not is_logged_in():
		return false
	if _token_needs_refresh():
		return await refresh_session()
	return true


# 用落盘的 refresh token 换一张新的 access token。返回是否成功。
#
# **单飞**：并发调用只发出一次请求，其余的等同一个结果（见 _refreshing 的注释）。
# **不改走匿名注册**：被 401 拒了只标记失效，见 _refresh_dead 的注释。
func refresh_session() -> bool:
	if _refreshing:
		return await _refresh_finished
	if _switching_account:
		return false
	if not is_logged_in() or _refresh_dead:
		return false
	var now := Time.get_unix_time_from_system()
	if now - _last_refresh_failed_at < REFRESH_RETRY_COOLDOWN_SEC:
		return false
	var refresh_token := str(SaveManager.load_account_credentials().get("refresh_token", ""))
	if refresh_token.is_empty():
		return false

	_refreshing = true
	var result := await _post("/v1/auth/refresh", {"refresh_token": refresh_token, "session_id": _login_session_id})
	var code := int(result.get("code", 0))
	var ok := false
	if code == 200:
		ok = _apply_refreshed_session(result.get("body", {}))
	elif code == 401:
		_refresh_dead = true
		push_warning("[ACCOUNT] 续期被拒：凭证已失效，下次启动会重新走登录流程")
	elif bool(result.get("banned", false)):
		_refreshing = false
		_refresh_finished.emit(false)
		note_banned(result.get("ban", {}))
		return false
	else:
		_last_refresh_failed_at = now
	_refreshing = false
	_refresh_finished.emit(ok)
	return ok


# 只换令牌，**不发 login_succeeded**：那个信号的订阅者（资料同步、在线状态补报、
# 聊天连线）都是「刚登录」时才该做的事，续期时再跑一遍只会平白多几轮请求。
func _apply_refreshed_session(body: Dictionary) -> bool:
	if RealtimeService.is_kicked():
		return false
	_login_session_id = str(body.get("session_id", ""))
	# 续期换回来的必须还是同一个玩家。对不上说明凭证串了（比如存档被换过），
	# 这时绝不能在游戏开着的情况下悄悄换号。
	if str(body.get("player_id", "")) != player_id:
		push_warning("[ACCOUNT] 续期返回的 player_id 与当前不一致，放弃这次续期")
		return false
	var token := str(body.get("access_token", ""))
	if token.is_empty():
		return false
	_access_token = token
	_note_token_lifetime(body)
	# ⚠️ 同 _finish_success：必须存**返回的**那个 refresh token（Supabase 默认轮换）。
	var rotated := str(body.get("refresh_token", ""))
	if not rotated.is_empty():
		SaveManager.save_account_credentials(rotated, player_id)
	return true


# 把 HTTP 结果映射成稳定分类。
static func classify(code: int) -> int:
	if code == 0:
		return Failure.OFFLINE
	if code == 429:
		return Failure.RATE_LIMITED
	if code == 401 or code == 403:
		return Failure.AUTH_REJECTED
	if code == 409:
		return Failure.CONFLICT
	if code >= 500:
		return Failure.SERVER_ERROR
	return Failure.UNKNOWN


# 结构化状态行的载荷。**单独一个函数是为了能被门禁断言。**
#
# 硬规则：**不含任何凭证，也不含后端地址与 last_error。**
# 日志会进 logcat、会被贴进 issue、会被截图。player_id 是打的 ——
# 它不是凭证，而且没有它就没法把一份报告和库里的账号对上，那正是它的用途。
#
# tools/account_check.tscn 断言这里的键集合恰好是这四个，并用哨兵值验证
# 内存里的 access token 不会出现在输出里。加字段前先想清楚它会不会泄漏。
func status_payload() -> Dictionary:
	return {
		"state": State.keys()[state],
		"failure": Failure.keys()[last_failure],
		"player_id": player_id,
		"has_saved_credential": not str(
			SaveManager.load_account_credentials().get("refresh_token", "")).is_empty(),
	}


# 体例同 GLORY_STARTUP / GLORY_BUILD / GLORY_ISSUE，真机上 logcat 扫得到。
func _emit_status() -> void:
	print("GLORY_ACCOUNT %s" % JSON.stringify(status_payload()))


# --- 玩家资料 -----------------------------------------------------------------
#
# 设计与取舍见 docs/玩家资料系统设计.md。这四个方法是 UI 与资料后端之间的
# **全部**通道 —— ProfileScreen、MainMenu 名牌、以后的好友列表都只认它们。
#
# 全部返回 _request 的原始形状 {"code": int, "body": Dictionary, "error": String}：
# 不再包一层，是因为调用方真正要分支的就是 code（400 要显示后端那句话、
# 409 是改名冷却、0 是断网），包装只会把这些信息压扁。

# 资料的本地缓存。主菜单名牌要在**不发请求**的情况下画出真实昵称与好友码 ——
# 每次回主菜单都拉一次接口既慢又费流量，而这些字段只有玩家自己能改。
# 任何一次成功的拉取或修改都会刷新它并发信号。
var profile: Dictionary = {}

signal profile_changed(profile: Dictionary)


# 昵称永远和好友码一起显示的**唯一实现**。
#
# 刻意**不是 static**：调用方拿到的都是 autoload 实例，在实例上调静态函数
# 会被引擎警告「应当直接从类型调用」，而把警告留在控制台里久了就没人看了。
#
# ⚠️ players.player_name 不唯一（database/001 的设计）。你叫 Leno，
# 别人改名成 Leno 就能冒充你 —— 只要 UI 里存在任何一处只显示昵称的地方，
# 冒充就成立。所以显示名只能从这里出，不许有第二个拼法。
# ★ 10.04 bug 文档第 5 条：**大厅头像资料卡 / 房间座位 / 结算面板三处**要求
#   隐藏 #好友码、只显示昵称 —— 这三处传 `with_code = false`。
#   （10.04 二次反馈：结算面板有**两个入口** —— 打完那一刻走
#   scripts/multiplayer/FinalSettlementData.gd，历史对局走
#   scenes/menu/MatchHistoryPanel.gd 的 seat_name()。两个入口都要 false，
#   漏掉历史那个入口，就是「结算面板隐藏 #ID 未实现」。）
#
#   其余入口（好友 / 聊天 / 世界频道 / 资料页）**一律保持带码**：
#   上面那段「只显示昵称就能冒充」的推理仍然成立，去掉码是**玩家明确要求的
#   展示口径**，不是对这条推理的推翻 —— 所以它必须是**显式传入**的参数，
#   而不是默认行为。资料页尤其不能去码：那里是玩家唯一能看到自己好友码的地方
#   （删号还要手打确认），去了码等于把功能删掉。
func display_name(player_name: String, friend_code: String, with_code: bool = true) -> String:
	if not with_code or friend_code.is_empty():
		return player_name
	return "%s #%s" % [player_name, friend_code]


func cached_display_name() -> String:
	return display_name(
		str(profile.get("player_name", "")),
		str(profile.get("friend_code", "")),
	)


func _remember_profile(result: Dictionary) -> Dictionary:
	if int(result.get("code", 0)) == 200:
		profile = result.get("body", {})
		player_name = str(profile.get("player_name", player_name))
		profile_changed.emit(profile)
	return result


# 自己的完整资料，含隐藏字段与可见性开关。**一次请求拿全** ——
# 后端刻意没有拆成 /me + /me/bio，见设计文档第六节。
func fetch_my_profile() -> Dictionary:
	await sync_active_pet()
	return _remember_profile(await _request(HTTPClient.METHOD_GET, "/v1/me/profile", null, true))

var _pet_sync_busy := false

func sync_active_pet() -> void:
	if _pet_sync_busy or not is_logged_in():
		return
	_pet_sync_busy = true
	while is_logged_in():
		var pet := PlayerProfile.get_active()
		var current: Variant = profile.get("showcase_pet", "")
		if pet == ("" if current == null else str(current)):
			break
		var result := await update_profile({"showcase_pet": pet})
		if int(result.get("code", 0)) != 200:
			break
		if PlayerProfile.get_active() == pet:
			break
	_pet_sync_busy = false


# 昵称 / 头像 / 头像框 / 展示宠物。只传要改的键。
# showcase_pet 传空字符串表示清空（与「不传」区分开）。
func update_profile(fields: Dictionary) -> Dictionary:
	return _remember_profile(
		await _request(HTTPClient.METHOD_PATCH, "/v1/me/profile", fields, true)
	)


# 性别 / 生日 / 地区 / 签名 + 三个可见性开关。**整份覆盖**，不是打补丁。
# 生日只能设一次：已经设过时后端会保留原值，这里不用特判。
func update_bio(fields: Dictionary) -> Dictionary:
	return _remember_profile(await _request(HTTPClient.METHOD_PUT, "/v1/me/bio", fields, true))


# 别人的资料。**不带令牌** —— 它只返回对方选择公开的内容，不需要身份。
# 隐藏的字段在响应里连键都没有，所以客户端不用（也不能）自己判可见性。
func fetch_public_profile(friend_code: String) -> Dictionary:
	var code := friend_code.strip_edges().to_upper()
	if code.length() != 8:
		# 本地就能判的失败，不必往返。用 404 让调用方的处理路径和「查无此人」一致。
		return {"code": 404, "error": localized_error("好友码是 8 位")}
	# **登录了就带上令牌**，好换回 relation 字段（「加好友 / 已是好友 / 待通过」）。
	# 没登录就照旧匿名请求 —— 这个接口本来就不要求登录，
	# 而 _request 在 authed=true 且没有令牌时会直接返回 401、根本不发请求。
	return await _request(HTTPClient.METHOD_GET, "/v1/players/by-code/%s" % code,
		null, is_logged_in())


# 注销账号。**不可撤销。**
#
# 成功之后本地必须做三件事，缺一件这个「删除」就是假的：
#   1. 清掉 refresh token（logout）—— 否则下次启动还拿着一张指向不存在玩家的凭证
#   2. 清掉资料缓存（logout）—— 否则主菜单名牌还画着刚删掉的那个人
#   3. **重签 player_id**（PlayerProfile.reset_account_state）——
#      不重签的话下次匿名注册会把同一个 id 报上去，服务端看它空着就收下，
#      同一个身份原地复活
#
# 顺序不能反：先删服务器、成功了再动本地。反过来的话，服务器删失败时
# 本地已经把凭证扔了，玩家会丢失一个**还存在**的账号。
func delete_account(confirm_friend_code: String, apple_authorization_code: String = "", apple_linked: bool = false) -> Dictionary:
	var body := {"friend_code": confirm_friend_code}
	if not apple_authorization_code.is_empty():
		body["apple_authorization_code"] = apple_authorization_code
	var result := await _request(
		HTTPClient.METHOD_POST, "/v1/me/delete",
		body, true)
	if int(result.get("code", 0)) != 200:
		return result
	logout()
	PlayerProfile.reset_account_state()
	account_deleted.emit(apple_revocation_needed(result.get("body", {}), apple_linked))
	return result


# 新后端的明确状态优先；旧后端缺字段时，用删号前查到的 Apple 绑定提示手动撤销。
# apple_linked 只在本地传递，不发送、不落盘，也不推断未知账号的提供方。
static func apple_revocation_needed(body: Dictionary, apple_linked: bool) -> bool:
	if body.get("apple_revocation_required") is bool:
		return bool(body["apple_revocation_required"])
	return apple_linked


# --- 交友（docs/交友系统设计.md）------------------------------------------------
#
# 全部走同一个 _request 出口。**列表接口的响应体是对象不是数组** ——
# _request 只接受 Dictionary，后端因此把列表包了一层（有测试钉着）。

# 心跳间隔。必须与后端 friends.HEARTBEAT_INTERVAL_SEC 一致：
# 后端按 PRESENCE_TTL(30s) 判在线，发得比它慢就会显示成离线。
const PRESENCE_HEARTBEAT_SEC := 10.0

var _presence_timer: Timer
# 房间号从哪来。**刻意用注入的 Callable，不直接引用 NetworkService** ——
# 账号门面（HTTPS）与战斗门面（ENet）是两条链路，不该互相认识
# （docs/账号系统RFC.md 第三节）。接线在 Main.gd 一处可见。
var _room_provider: Callable = Callable()
# 「我在不在对局中」从哪来（10.11 bug 第 3/9 条）。同上，注入而不是直接引用。
var _match_provider: Callable = Callable()
# 上一次心跳还没回来时不叠加：弱网下会堆出一串在途请求，
# 而它们携带的房间号已经过期了。
var _presence_busy := false


func _ready() -> void:
	PlayerProfile.pets_changed.connect(sync_active_pet)
	login_succeeded.connect(func(_id: String, _name: String): sync_active_pet())
	_presence_timer = Timer.new()
	_presence_timer.wait_time = PRESENCE_HEARTBEAT_SEC
	_presence_timer.autostart = false
	_presence_timer.timeout.connect(_on_presence_tick)
	add_child(_presence_timer)
	# StoreKit updates can arrive while the game stays in the foreground (Ask to
	# Buy approval, restored connectivity). Keep recovery alive outside shop UI.
	if BillingBridge.platform() == "apple":
		var billing_timer := Timer.new()
		billing_timer.wait_time = 15.0
		billing_timer.autostart = true
		billing_timer.timeout.connect(recover_purchases)
		add_child(billing_timer)


# 好友码归一：去空白 + 转大写。**唯一实现** —— 库里一律存大写（database/004），
# 玩家会照着截图手抄，不该因为按了大写锁或多打一个空格失败。
static func normalize_friend_code(code: String) -> String:
	return code.strip_edges().to_upper()


# 本地就能判掉的失败，不必往返。返回空串表示合法，否则是给玩家看的原因。
static func friend_code_problem(code: String) -> String:
	var norm := normalize_friend_code(code)
	if norm.length() != 8:
		return "好友码是 8 位"
	# 与 database/004 的 check 约束同一个字母表（排掉 0 O 1 I L）。
	var re := RegEx.create_from_string("^[2-9A-HJKMNP-Z]{8}$")
	if re.search(norm) == null:
		return "好友码里有无效字符"
	return ""


func fetch_friends() -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/me/friends", null, true)

# 已读只作用于当前账号和当前请求；同一玩家重新发送的新请求仍会提醒。
var friend_request_seen: Dictionary = {}

func friend_request_key(entry: Dictionary) -> String:
	return player_id + ":" + str(entry.get("friend_code", "")) + ":" + str(entry.get("created_at", ""))

func has_unread_friend_requests(incoming: Array) -> bool:
	for entry in incoming:
		if entry is Dictionary and not friend_request_seen.has(friend_request_key(entry)):
			return true
	return false

func mark_friend_requests_seen(incoming: Array) -> void:
	for entry in incoming:
		if entry is Dictionary:
			friend_request_seen[friend_request_key(entry)] = true

func normalize_list_response(path: String, value: Variant) -> Dictionary:
	if value is Dictionary:
		return value
	# 兼容旧账号服务的顶层数组响应，避免成功响应静默变为空列表。
	var keys := {"/v1/me/friends": "friends", "/v1/me/blocks": "blocks", "/v1/me/recent-players": "players"}
	if value is Array and keys.has(path):
		return {keys[path]: value}
	return {}


# 收到的 + 发出的**一次拿全**。后端刻意没拆成两个接口 ——
# 拆开会出「收到的到了、发出的没到」的中间态。
func fetch_friend_requests() -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/me/friends/requests", null, true)


# 返回体的 result 是 'pending' 或 'accepted'。
# 'accepted' 是交叉请求：对方已经先加过我，这一下直接成为好友 ——
# 界面要据此提示「已成为好友」而不是「已发送」。
func send_friend_request(code: String) -> Dictionary:
	var problem := friend_code_problem(code)
	if not problem.is_empty():
		return {"code": 400, "error": problem}
	return await _request(HTTPClient.METHOD_POST, "/v1/me/friends/requests",
		{"friend_code": normalize_friend_code(code)}, true)


func accept_friend_request(code: String) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST,
		"/v1/me/friends/requests/%s/accept" % normalize_friend_code(code), null, true)


# 拒绝收到的 / 取消发出的 —— **两者都是删掉那一行**，没有「已拒绝」状态。
func drop_friend_request(code: String) -> Dictionary:
	return await _request(HTTPClient.METHOD_DELETE,
		"/v1/me/friends/requests/%s" % normalize_friend_code(code), null, true)


# 删好友。**双向消失** —— 界面必须提示「对方也会从他的列表里消失」。
# 不通知对方（通知等于制造对抗，而且对方也做不了什么）。
func remove_friend(code: String) -> Dictionary:
	return await _request(HTTPClient.METHOD_DELETE,
		"/v1/me/friends/%s" % normalize_friend_code(code), null, true)


# --- 匹配队列（docs/排位系统设计.md 第五节，backend/app/routes/matchmaking.py）----

func fetch_party() -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/party", null, true)

func create_party(mode: String) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/party", {"mode": mode}, true)

func leave_party() -> Dictionary:
	return await _request(HTTPClient.METHOD_DELETE, "/v1/party", null, true)

func invite_to_party(code: String) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/party/invite",
		{"friend_code": normalize_friend_code(code)}, true)

# 好友界面「加入」要好友同意（11-26，backend/app/routes/join_requests.py）。
# 回 404 / 405 = 账号服务器还是旧版、没有这个接口，调用方（Main）退回老的直接加入。
func request_room_join(code: String, room_id: int) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/me/join-requests",
		{"friend_code": normalize_friend_code(code), "room_id": room_id}, true)

func reply_room_join(request_id: String, accept: bool) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST,
		"/v1/me/join-requests/%s/reply" % request_id.uri_encode(), {"accept": accept}, true)

func cancel_room_join() -> Dictionary:
	return await _request(HTTPClient.METHOD_DELETE, "/v1/me/join-requests", null, true)

func join_party(party_id: String) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/party/join", {"party_id": party_id}, true)

func set_party_mode(mode: String) -> Dictionary:
	return await _request(HTTPClient.METHOD_PUT, "/v1/party/mode", {"mode": mode}, true)

func set_party_pets(pets: Array) -> Dictionary:
	return await _request(HTTPClient.METHOD_PUT, "/v1/party/pets", {"pets": pets}, true)

func set_party_ready(ready: bool, races: Array = []) -> Dictionary:
	var body := {"ready": ready}
	if ready and not races.is_empty():
		body["races"] = races
	return await _request(HTTPClient.METHOD_PUT, "/v1/party/ready", body, true)

func start_party_match(races: Array = []) -> Dictionary:
	var body := {}
	if not races.is_empty():
		body["races"] = races
	return await _request(HTTPClient.METHOD_POST, "/v1/party/start", body, true)

func cancel_party_match() -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/party/cancel", {}, true)

# 组队房里换到一个空位（10-08）。选的位置会带进对局。
func move_party_seat(seat: int) -> Dictionary:
	return await _request(HTTPClient.METHOD_PUT, "/v1/party/seat", {"seat": seat}, true)

# 房主把队员移出队伍（10-08）。
func kick_party_member(code: String) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/party/kick", {"friend_code": code}, true)

func send_party_chat(message: String) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/party/chat", {"text": message}, true)

func fetch_party_voice_token() -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/party/voice-token", null, true)

#
# 四个接口的返回都是同一个形状：`{"state": {...}}`，而里面那份与 WebSocket 推的
# `t: "match"` 消息**一模一样**。推送是主路径，这几个是 WS 正好断着时的兜底 ——
# 两边形状一致，客户端才只需要写一套解析。

func join_match_queue(mode: String = "casual", races: Array = []) -> Dictionary:
	# 运营数据：接下来匹配进的那一局按这个模式记。
	AnalyticsService.note_mode("ranked" if mode.begins_with("ranked") else "casual")
	var body := {"mode": mode}
	if mode == "casual" and not races.is_empty():
		body["races"] = races
	return await _request(HTTPClient.METHOD_POST, "/v1/match/queue", body, true)


func leave_match_queue() -> Dictionary:
	return await _request(HTTPClient.METHOD_DELETE, "/v1/match/queue", null, true)


func fetch_match_state() -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/match/state", null, true)


# 确认。**重复确认不是错误** —— 弱网下客户端会重发，玩家也会点两下。
func release_match_assignment(match_uid: String) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/match/release",
		{"match_uid": match_uid}, true)


# Allocation is not a battle credential. Reconcile only after the battle layer
# confirms a terminal result or that the saved seat no longer exists.
func reconcile_finished_assignment() -> Dictionary:
	var result: Dictionary = await fetch_match_state()
	if int(result.get("code", 0)) != 200:
		return result
	var snapshot: Dictionary = (result.get("body", {}) as Dictionary).get("state", {})
	if str(snapshot.get("state", "")) != "ready":
		return result
	var terminal := bool(NetworkService.latest_match_state.get("run_over", false))
	if not terminal:
		var status := await NetworkService.check_saved_match()
		if status != "clear":
			return {"code": 409, "error": localized_error("上一局还没结束，请先游戏重连或退出对局。" if status == "active" or status == "lobby" else "暂时无法确认对局状态，请检查网络后重试")}
	return await release_match_assignment(str(snapshot.get("match_uid", "")))


func prepare_custom_room() -> Dictionary:
	if not is_logged_in():
		return {"code": 200}
	var checked := await reconcile_finished_assignment()
	if int(checked.get("code", 0)) != 200:
		return checked
	# DELETE party also cancels its queued/pending group before leaving.
	return await leave_party()


func accept_match() -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/match/accept", null, true)


# 运营数据：交一批事件（AnalyticsService，docs/运营数据.md 第六节）。
# 回的是每条的去向（accepted / duplicate / rejected），客户端据此从队列里删。
func post_events(payload: Dictionary) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/events", payload, true)


# 交一份战斗服务器签过章的战报（docs/排位系统设计.md 第七节）。
#
# 客户端**不解析、不改** —— 它只是个搬运工，报文是不透明字符串。
# 一份战报里有全场六个座位的结果，所以六个人里只要有一个交上来就够；
# 账号服务器按 match_uid 去重，第二份起回 `recorded=false`，**那是成功不是失败**。
func submit_battle_report(report: String) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/battle/report", {"report": report}, true)


# 我的排位分、段位与信誉分。资料页「战绩」块用（docs/排位系统设计.md 第三、四节）。
#
# 段位是服务器按分数算好发下来的（tier / tier_progress），**客户端别自己再除一遍**
# —— 那就是第二个真相，改段位宽窄时两边会分叉。
func fetch_ranked() -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/me/ranked", null, true)


# 排位时间窗口。**不要登录** —— 按钮上要显示「还有多久开」。
func fetch_ranked_window() -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/match/window", null, false)


# 我打过的局（新的在前）。战绩页用。
func fetch_matches(limit: int = 20) -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/me/matches?limit=%d" % limit, null, true)


func fetch_ranked_reward(match_uid: String) -> Dictionary:
	return await _request(HTTPClient.METHOD_GET,
		"/v1/me/matches/%s/reward" % match_uid, null, true)


# 最近一起玩过、但还不是好友的人。**不是战绩** ——
# 它是靠「同一时间报了同一个房间号」关联出来的，只用于加人。
func fetch_recent_players() -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/me/recent-players", null, true)


func fetch_blocks() -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/me/blocks", null, true)


# 拉黑。服务端会在同一事务里删掉已有好友关系与待处理请求。
# **与举报是两件事**：举报是给我们看的、异步的；拉黑即时生效。
func block_player(code: String) -> Dictionary:
	var problem := friend_code_problem(code)
	if not problem.is_empty():
		return {"code": 400, "error": problem}
	return await _request(HTTPClient.METHOD_POST, "/v1/me/blocks",
		{"friend_code": normalize_friend_code(code)}, true)


# 解除拉黑**不恢复好友关系** —— 那在拉黑时已经删掉了，要重新走请求流程。
func unblock_player(code: String) -> Dictionary:
	return await _request(HTTPClient.METHOD_DELETE,
		"/v1/me/blocks/%s" % normalize_friend_code(code), null, true)


func fetch_presence_visibility() -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/me/presence/visibility", null, true)


# 两个开关**整份覆盖**。取值只有 'friends' / 'nobody'（在线状态只对好友可见）。
func update_presence_visibility(presence_visibility: String, room_visibility: String) -> Dictionary:
	return await _request(HTTPClient.METHOD_PUT, "/v1/me/presence/visibility", {
		"presence_visibility": presence_visibility,
		"room_visibility": room_visibility,
	}, true)


# --- 私聊（docs/聊天系统设计.md 批次 C）---------------------------------------
#
# 发送走这里（HTTPS），**接收走 RealtimeService 的推送**，红点等状态在 ChatService。
# 为什么发送不走 WebSocket，见 backend/app/routes/chat.py 顶部。

# 会话列表：**全部好友**，各自带最后一条与未读。聊天界面兼做选人。
func fetch_chats() -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/me/chats", null, true)


# 某个好友的消息，按 message_id 升序。after_id > 0 是增量：只要比它新的 ——
# 断线重连、推送漏掉之后靠它补齐。推送只是「快」，正确性全押在这个游标上。
func fetch_chat_messages(code: String, after_id: int = 0) -> Dictionary:
	return await _request(HTTPClient.METHOD_GET,
		"/v1/me/chats/%s/messages?after=%d" % [normalize_friend_code(code), maxi(0, after_id)],
		null, true)


# client_msg_id 由调用方生成，重试同一条时**原样复用** —— 服务端靠它认出重发，
# 弱网下「我发了一次、对方收到两条」就是它在挡。
#
# kind / payload（2026-09-27，房间邀请）：普通文本不传，走默认空值 ——
# 服务端把空 kind 当 "text"。房间邀请传 kind="room_invite" + payload={"room_id": N}
# 见 scripts/multiplayer/RoomInvite.gd。**不要**把房间号塞进 body：
# body 要过 text_guard（压换行、限 200 字），本地化之后从里面抠号会静默失效。
func send_chat_message(code: String, body: String, client_msg_id: String,
		kind: String = "", payload: Dictionary = {}) -> Dictionary:
	var request := {"body": body, "client_msg_id": client_msg_id}
	if not kind.is_empty():
		request["kind"] = kind
	if not payload.is_empty():
		request["payload"] = payload
	return await _request(HTTPClient.METHOD_POST,
		"/v1/me/chats/%s/messages" % normalize_friend_code(code), request, true)


func mark_chat_read(code: String, last_read_id: int) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST,
		"/v1/me/chats/%s/read" % normalize_friend_code(code),
		{"last_read_id": maxi(0, last_read_id)}, true)


# --- 世界频道（docs/聊天系统设计.md 批次 E，backend/app/routes/world.py）------------------
#
# 同私聊：发送走这里（HTTPS，要明确的答复：发出去了 / 太快了 / 被禁言 / 不合规），
# 收新消息走 RealtimeService 的订阅推送，状态在 ChatService。

# before_id = 0：打开页签，最近 100 条；> 0：往上翻，比这条更早的一页。旧到新。
func fetch_world_messages(before_id: int = 0) -> Dictionary:
	var query := "" if before_id <= 0 else "?before=%d" % before_id
	return await _request(HTTPClient.METHOD_GET, "/v1/world/messages" + query, null, true)


# client_msg_id 同私聊：网络失败后重发同一句时**原样复用**，服务端认出来就不会发两条。
func send_world_message(body: String, client_msg_id: String,
		kind: String = "", payload: Dictionary = {}) -> Dictionary:
	# kind/payload 只有语音消息用（2026-10-11）。同私聊：不传就是普通文本，
	# 传了必须**一起**传 —— 只传 kind 的话服务端会拿不到 clip_id 而 400。
	var request := {"body": body, "client_msg_id": client_msg_id}
	if not kind.is_empty():
		request["kind"] = kind
		request["payload"] = payload
	return await _request(HTTPClient.METHOD_POST, "/v1/world/messages", request, true)


# 聊天表情（2026-11-30，backend/app/routes/chat.py 的 /v1/me/stickers）：我能用哪些表情 id。
# {"usable": [1, 2]}。清单里有、这里没有 = 锁着（客户端灰掉）；「要不要解锁」只有服务端知道。
func fetch_stickers() -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/me/stickers", null, true)


# --- 举报（backend/app/reports.py）---------------------------------------------------
#
# 证据由服务器在举报那一刻复制（世界频道的发言、私聊记录、资料），客户端只报「谁、在哪、为什么」。
# 与 backend/app/reports.py 的 CONTEXTS / REASONS 一致（tools/chat_check.gd 钉着）。
const REPORT_CONTEXTS := ["world", "profile", "dm", "match"]
const REPORT_REASONS := ["abuse", "ads", "cheat", "name", "other"]

# clip_id：举报某一段语音时带上（2026-10-11）。房间 / 对局里的语音不落库，
# 证据全靠这个编号从账号服务器的 voice_clips 里查 —— 不带就只剩一句「有人发了语音」。
func report_player(code: String, context: String, reason: String, message_id: int = 0,
		detail: String = "", clip_id: String = "") -> Dictionary:
	var payload := {"target_code": normalize_friend_code(code), "context": context, "reason": reason}
	if message_id > 0:
		payload["message_id"] = message_id
	if not clip_id.strip_edges().is_empty():
		payload["clip_id"] = clip_id.strip_edges()
	if not detail.strip_edges().is_empty():
		payload["detail"] = detail.strip_edges()
	return await _request(HTTPClient.METHOD_POST, "/v1/reports", payload, true)


# --- 公告（docs/公告系统设计.md）------------------------------------------------
#
# 只有拉列表。看过哪些、弹过哪些在 AnnouncementService（存本机），图片在 AnnouncementImages。

func fetch_announcements() -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/announcements", null, true)


# 每个请求都带上客户端版本（docs/公告系统设计.md「报版本号」）。已经发出去的包补不上这个头，
# 只能从加它的那一版开始带。
#
# kinds = 这个客户端认识的**新**商品种类。账号服务器只把声明过的新种类发给它（backend/app/routes/shop.py
# 的 visible_to）—— 旧包没声明，就看不到它不认识、会错当成头像显示的东西。
# 加一种新的商品种类时，两边各加一个名字：这里的 CLIENT_KINDS 与服务端的 DECLARED_KINDS。
# 🔴 **不按 build 判断**：本机 Godot 导出写 version_code，tools/workspace 的安卓 / iOS 流水线一个不写、
# 一个写成 build_number，编辑器是 0 —— 2026-09-28 查出来，同事出的包全都报 build=0。
#
# build 取 build_info.json 的 version_code，**只在导出的包里**；编辑器里跑一律记 0。
# 编辑器里不能读那个文件：它是出包前现生成、出完就留在项目根目录的（被 git 忽略），
# 读了等于编辑器冒充上一次出的那个包。
const CLIENT_HEADER := "X-Glory-Client"
# unit = 商城「棋子」页（集齐一族解锁种族，scripts/account/UnitCollection.gd）。
const CLIENT_KINDS := ["prep_skin", "unit"]
var _client_header_line := ""


func client_header_line() -> String:
	if _client_header_line.is_empty():
		var build := 0
		if OS.has_feature("template"):
			build = int(StartupTrace.build_info().get("version_code", 0))
		_client_header_line = "%s: protocol=%d; build=%d; kinds=%s" % [
			CLIENT_HEADER, NetworkConfig.NETWORK_PROTOCOL_VERSION, build, ",".join(CLIENT_KINDS)]
	return _client_header_line


# --- 商城（docs/商城系统设计.md）------------------------------------------------
#
# 客户端**只发意图**：买什么。价格从服务端目录取、余额从服务端钱包取，
# 请求体里一个数字都不带（同 docs/P1经济账本RFC.md 第六节）。
#
# ⚠️ 这里的钱和局内金币无关。局内金币是 GameState.gold，一局一清，走战斗服务器。


# 目录**不带令牌**：它对所有人一样、不含任何玩家数据。带上反而让没登录时看不了商城。
# 「我买过没有」由调用方拿 fetch_entitlements() 自己比对。
func fetch_shop() -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/shop", null, false)


# {"diamond": int, "coin": int}。付费与赠送的分账**不下发** —— 那是退款与对账的口径。
func fetch_wallet() -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/me/wallet", null, true)


func fetch_progression() -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/me/progression", null, true)


func complete_first_tutorial() -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/me/progression/tutorial-complete", {}, true)


func mark_progression_seen(levels: Array) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/me/progression/seen", {"levels": levels}, true)


func fetch_seven_day_login() -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/me/seven-day-login", null, true)


func claim_seven_day_login() -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/me/seven-day-login/claim", {}, true)


# 赛季通行证（docs/赛季通行证设计.md 第九节）。body.active = false 表示这季没有通行证。
func fetch_season_pass() -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/me/season-pass", null, true)


# payload 为空 = 一键领取（含满级宝箱）；{"level": 5, "track": "vip"} = 单格；{"overflow": true} = 满级宝箱。
func claim_season_pass(payload: Dictionary = {}) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/me/season-pass/claim", payload, true)


# 用钻石买通行证等级（设计第十二节）。expect_level = 现在看到的等级：服务器对不上就拒，弱网重试不会买两次。
# 回执 {levels, cost, diamond, coin, state}，state 是买完之后的整份通行证状态。
func buy_season_levels(levels: int, expect_level: int) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/me/season-pass/buy-levels",
		{"levels": levels, "expect_level": expect_level}, true)


# 通行证购买窗口（设计第十一节）：这个人现在能买哪几个（VIP / 豪华 / 升级），同 fetch_iap_catalog。
func fetch_pass_catalog(platform: String) -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/iap/pass-catalog?platform=" + platform.uri_encode(), null, true)


# 通行证任务（设计第十节）。body = {"active", "daily": {"tasks", "resets_in_sec", "rerolls_left"},
# "weekly": {"tasks", "resets_in_sec"}, "seasonal": {"tasks"}}。做完自动加经验，没有领取。
func fetch_season_tasks() -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/me/season-pass/tasks", null, true)


# 换掉今天第 slot 个每日任务（每天免费一次、只能换没开始做的）。回执是换完之后的整份任务状态。
func reroll_season_task(slot: int) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/me/season-pass/tasks/reroll", {"slot": slot}, true)


# 回主菜单时调：上次以后新做完的任务，取一次服务器就标成看过。
# body = {"completed": [{"text_zh", "text_en", "xp"}], "xp"}。
func season_task_news() -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/me/season-pass/tasks/news", {}, true)


# --- 邀请码 / 兑换码（backend/app/invites.py、redeem.py）---------------------------
#
# 自己的邀请码就是好友码（profile 里本来就有），不再单独要。
# 邀请了几个人、到账几个**服务器不下发**（2026-11-03 用户定：玩家那边不显示）。
#
# {"can_bind", "bound", "rewarded", "reward_level", "invitee_diamond", "inviter_diamond"}
func fetch_invite() -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/me/invite", null, true)


# 码原样发过去：全角、空格、大小写由服务器统一规范化，两边不各写一份。
func bind_invite(code: String) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/me/invite/bind", {"code": code.strip_edges()}, true)


# 奖励发到邮箱，不直接进钱包：{"mail_id", "diamond", "coin", "items"}。
func redeem_code(code: String) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/me/redeem", {"code": code.strip_edges()}, true)


# 拥有的**内容 id**（pet_cat / preset:avatar_005），不是商品 id。
#
# 🔴 **不在这个列表里 ≠ 没有。** 不在服务端目录里的内容一律免费 ——
# 现有那 20 张头像和默认头像框都不会出现在这里。拿它当「有没有资格用」的唯一判据，
# 会让每个玩家的头像一夜之间全部失效。要判资格得先问「它卖不卖」。
func fetch_entitlements() -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/me/entitlements", null, true)


# client_order_id 由调用方生成，**重试同一笔时原样复用** —— 服务端靠它认出重发，
# 重放原回执而不是再扣一次钱。换一个新的就是新订单，会再扣一次。
#
# 回执里的 replayed 说明这次是重放还是真的执行了：重放时别再放一次发货动画，
# 玩家早就看过了。
func place_shop_order(client_order_id: String, item_id: String) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/shop/orders",
		{"client_order_id": client_order_id, "item_id": item_id}, true)


# {"owned": [...], "active": "...", "needs_starter_pick": bool}
func fetch_pets() -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/me/pets", null, true)


func fetch_pet_draw_state() -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/me/pets/draw", null, true)


func draw_pet(client_draw_id: String) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/me/pets/draw",
		{"client_draw_id": client_draw_id}, true)


# 樱花祈愿：钻石抽棋盘皮肤碎片（backend/app/skin_draw.py）。结果由服务端决定，
# 客户端只带一个防重复扣费的 client_draw_id（断网重发用同一个，服务端原样回上次结果）。
func fetch_skin_draw_state(skin_id: String) -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/me/skins/%s/draw" % skin_id.uri_encode(), null, true)


func draw_skin_shard(skin_id: String, client_draw_id: String) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/me/skins/%s/draw" % skin_id.uri_encode(),
		{"client_draw_id": client_draw_id}, true)


# --- 体验卡（backend/app/trial.py、routes/trial.py）---------------------------------
#
# 卡在背包里，玩家点「使用」才开始计时；同一目标再用一张，时长往后叠。
# 购买 / 使用 / 出售都带 client_op_id（new_client_order_id 生成）：断网重发用**同一个**，
# 服务器原样回上次的结果，不会扣两次钱、用两张卡。

# {"cards": [{target, kind, days, count, sell_price, owned}], "trials": [{target, kind, expires_at}], "server_now"}
func fetch_bag() -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/me/bag", null, true)


# 回 {target, days, count(剩几张), expires_at, coin_delta, diamond, coin, replayed}
func use_trial_card(client_op_id: String, target: String, days: int) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/me/bag/use",
		{"client_op_id": client_op_id, "target": target, "days": days}, true)


func sell_trial_card(client_op_id: String, target: String, days: int, count: int) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/me/bag/sell",
		{"client_op_id": client_op_id, "target": target, "days": days, "count": count}, true)


# {"race", "prices": {"1": 100, "3": 200, "7": 300}, "bought": [天数], "owned", "resets_at", "trial_expires_at"}
func fetch_race_trial(race: String) -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/shop/race-trial/%s" % race.uri_encode(), null, true)


# 买到的卡进背包，不自动使用。同一种族同一天数每周一次（409，X-Glory-Reason: weekly_limit）。
func buy_race_trial(client_op_id: String, race: String, days: int) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/shop/race-trial",
		{"client_op_id": client_op_id, "race": race, "days": days}, true)


# 到期了、还没提醒过的体验：{"items": [{target, kind, expires_at}]}
func fetch_expired_trials() -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/me/trials/expired", null, true)


func ack_expired_trials(targets: Array) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/me/trials/expired/ack", {"targets": targets}, true)


# 出战宠物。服务端会校验归属 —— 没有的宠物设不上去，回 403。
func set_active_pet(pet_id: String) -> Dictionary:
	return await _request(HTTPClient.METHOD_PUT, "/v1/me/pets/active", {"pet_id": pet_id}, true)


# 新手三选一。走和购买同一条发货路径（同一张订单表、同一个幂等键），价格是 0。
func pick_starter_pet(client_order_id: String, pet_id: String) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/me/pets/starter",
		{"client_order_id": client_order_id, "pet_id": pet_id}, true)


# --- 充值（docs/充值系统设计.md）------------------------------------------------
#
# 客户端只发意图：买哪一档。钻石数从服务器目录取，价格从平台取，到没到账只认服务器答复的 status
# （credited / pending / cancelled）。
#
# 🔴 503、断网、超时 = 「处理中」，**不是失败**：钱多半已经扣了，只是这一趟没核实完
# （商店刷新超时那次的教训）。下次启动 recover_purchases 会再交一次。


# {"open", "products": [{id, diamond, bonus, first_bonus}], "diamond", "coin", "debt"}。
func fetch_iap_catalog(platform: String) -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/iap/catalog?platform=" + platform.uri_encode(), null, true)


# 同 place_shop_order：重试同一笔时 client_order_id 原样复用，服务器回同一张单。
# 回的 order_id 付款时塞进 obfuscatedProfileId，obfuscated_account_id 塞进 obfuscatedAccountId。
func create_iap_order(client_order_id: String, platform: String, product_id: String) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/iap/orders",
		{"client_order_id": client_order_id, "platform": platform, "product_id": product_id}, true)


func confirm_google_purchase(order_id: String, purchase_token: String) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/iap/google/confirm",
		{"order_id": order_id, "purchase_token": purchase_token}, true)


func confirm_apple_purchase(order_id: String, signed_transaction: String) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/iap/apple/confirm",
		{"order_id": order_id, "signed_transaction": signed_transaction}, true)


func confirm_store_purchase(order_id: String, proof: String) -> Dictionary:
	if BillingBridge.platform() == "apple":
		return await confirm_apple_purchase(order_id, proof)
	return await confirm_google_purchase(order_id, proof)


# Steam 下单：带一张新的 Steam 票，服务器验票、核对这个 Steam 绑在当前号上，再向 Steam 下单。
# 回的 steam_order_no 用来认确认窗口的回调（SteamBridge.wait_microtxn）。
# web = true：游戏里的 Steam 确认窗口用不了，改在浏览器里确认 —— 回的 steam_url 由钻石宝库打开。
func create_steam_iap_order(client_order_id: String, product_id: String, web: bool) -> Dictionary:
	var ticket: Dictionary = await SteamBridge.ticket(get_tree())
	if not bool(ticket.get("ok", false)):
		return {"code": 0, "error": localized_error(str(ticket.get("error", "")))}
	var result := await _request(HTTPClient.METHOD_POST, "/v1/iap/orders", {
		"client_order_id": client_order_id, "platform": "steam", "product_id": product_id,
		"steam_ticket": str(ticket["ticket"]), "steam_web": web,
		"language": "en" if LocaleManager.get_locale().begins_with("en") else "zh"}, true)
	SteamBridge.cancel_ticket(int(ticket.get("handle", 0)))
	return result


# 让服务器去问 Steam 这张单现在怎样了（扣款、入账都在服务器那边）。
# authorized = false 只在玩家点了取消时传；浏览器付款拿不到回调，轮询时一律 true（只查不取消）。
func confirm_steam_purchase(order_id: String, authorized: bool) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/iap/steam/confirm",
		{"order_id": order_id, "authorized": authorized}, true)


# 只读数据库，不连平台。「处理中」时每隔几秒问一次。
func fetch_iap_order(order_id: String) -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/iap/orders/" + order_id.uri_encode(), null, true)


# 启动、回到前台时调（Main）：把付了钱、还没处理完的付款交给服务器（BillingBridge.recover）。
func recover_purchases() -> void:
	if not is_logged_in() or BillingBridge.platform().is_empty():
		return
	await BillingBridge.recover(get_tree(), confirm_store_purchase)


# --- 出战配置与出战名片（docs/商城系统设计.md 第五节）----------------------------


# {"races": [...] | null}。null = 从没选过，用默认（默认值由 RacePick 按棋子表算，
# 账号服务器刻意不替客户端填）。
func fetch_races() -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/me/races", null, true)


# 存出战种族。账号服务器只查「每一族你有没有资格用」；「必须正好 4 个」由
# 备战界面与战斗服务器按 RacePick 管。
func save_races(races: Array) -> Dictionary:
	return await _request(HTTPClient.METHOD_PUT, "/v1/me/races", {"races": races}, true)


# 棋盘皮肤（docs/棋盘皮肤.md）。{"skin": "prep_skin_xxx" | null}，null = 默认。
# 和出战种族在同一页选，但**不进名片** —— 只有自己看得见。
func fetch_prep_skin() -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/me/prep-skin", null, true)


# 存棋盘皮肤。卖的皮肤没买会被拒（403，X-Glory-Reason: prep_skin_not_owned）。
func save_prep_skin(skin_id: String) -> Dictionary:
	return await _request(HTTPClient.METHOD_PUT, "/v1/me/prep-skin", {"skin": skin_id}, true)


# 领一张出战名片，入座（建房 / 加入房间）之前用。返回名片字符串，领不到返回空串。
#
# **不透明，原样交给战斗服务器，不解析、不改。** 验章在战斗服务器上。
# 有效期很短（60 秒），所以每次入座现领，不缓存。
func fetch_battle_card() -> String:
	var result: Dictionary = await _request(HTTPClient.METHOD_POST, "/v1/battle/card", {}, true)
	if int(result.get("code", 0)) / 100 != 2:
		print("[MATCH_ENTRY] battle card failed HTTP=%d" % int(result.get("code", 0)))
		return ""
	return str((result.get("body", {}) as Dictionary).get("card", ""))


# 一笔购买的幂等键（uuid v4 形状）。**生成一次，整笔重试期间都用同一个。**
#
# 用 Crypto 而不是 randi()：同 ChatService.new_client_msg_id 的理由 ——
# RngService 是给回放确定性用的，同一个种子在两台设备上会签出同一个 id，
# 那意味着两个玩家的订单幂等键会撞。
#
# ⚠️ 这是仓库里第三份逐字一样的 uuid v4 生成器
# （另两份：SaveSchema.new_player_id、ChatService.new_client_msg_id）。该合并了，
# 但那要动存档与聊天两条已经在线上跑的路径，不该顺手塞进商城这一批。
static func new_client_order_id() -> String:
	var bytes := Crypto.new().generate_random_bytes(16)
	bytes[6] = (bytes[6] & 0x0f) | 0x40
	bytes[8] = (bytes[8] & 0x3f) | 0x80
	var hex := bytes.hex_encode()
	return "%s-%s-%s-%s-%s" % [
		hex.substr(0, 8), hex.substr(8, 4), hex.substr(12, 4),
		hex.substr(16, 4), hex.substr(20, 12)]


# --- 系统邮件（docs/邮件系统设计.md）--------------------------------------------
#
# 界面不直接调这些 —— 走 MailService，那里管邮箱快照和红点。
# 这边没有「发」：发邮件只在 Supabase 里（database/012_mail.sql 的 send_mail）。

func fetch_mail() -> Dictionary:
	return await _request(HTTPClient.METHOD_GET, "/v1/me/mail", null, true)


func read_mail(mail_id: int) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/me/mail/%d/read" % mail_id, {}, true)


# 领取天然幂等：服务端先锁状态行，领过的再点只回当前余额（replayed = true），不用幂等键。
func claim_mail(mail_id: int) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/me/mail/%d/claim" % mail_id, {}, true)


func claim_all_mail() -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/me/mail/claim-all", {}, true)


func delete_mail(mail_id: int) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/me/mail/%d/delete" % mail_id, {}, true)


func delete_read_mail() -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, "/v1/me/mail/delete-read", {}, true)


# --- 在线状态心跳 -------------------------------------------------------------
#
# **事件驱动 + 慢心跳**，不是纯轮询：进出房间时立刻补一次（report_presence_now），
# 平时 10 秒一次保活。状态变化那一刻才有价值，中间的重复上报没有。


# 接线入口。room_provider 返回当前房间号，0 或负数表示不在房间。
# match_provider 返回「在不在对局中」（10.11 第 3/9 条）—— 可选，不传就当不在对局中。
func configure_presence(room_provider: Callable, match_provider: Callable = Callable()) -> void:
	_room_provider = room_provider
	_match_provider = match_provider


func start_presence() -> void:
	if _presence_timer != null and _presence_timer.is_stopped():
		_presence_timer.start()
	report_presence_now()


func stop_presence() -> void:
	if _presence_timer != null:
		_presence_timer.stop()


# 进出房间、回主菜单时调它。**不等定时器** —— 好友看到的房间号要跟得上，
# 慢一个轮询周期的话「点进去发现人已经走了」会很常见。
func report_presence_now() -> void:
	await _send_presence()


func _on_presence_tick() -> void:
	await _send_presence()


func _send_presence() -> void:
	if _presence_busy or not is_logged_in():
		return
	var room := 0
	if _room_provider.is_valid():
		room = int(_room_provider.call())
	var in_match := false
	if _match_provider.is_valid():
		in_match = bool(_match_provider.call())
	_presence_busy = true
	# room_id 传 null 表示「在线但不在房间」。0 / 负数都归到这一档 ——
	# 后端有 check (room_id is null or room_id > 0)，传 0 会被拒。
	# in_match（10.11 第 3/9 条）与 room_id **一起整份覆盖**：好友列表靠它显示「对局中」、
	# 决定邀请按钮灰不灰。少发这个字段 = 好友永远显示「不在对局中」。
	var payload := {"room_id": room if room > 0 else null, "in_match": in_match}
	await _request(HTTPClient.METHOD_PUT, "/v1/me/presence", payload, true)
	_presence_busy = false


# --- HTTP --------------------------------------------------------------------

# 所有账号请求的唯一出口。返回 {"code": int, "body": Dictionary, "error": String}。
# code 为 0 表示请求根本没发出去或没收到响应（断网、后端没起、超时）。
#
# ⚠️ **每次调用自建一个 HTTPRequest，用完就 queue_free，绝不共用一个节点。**
#
# 这里原本是全类共用一个 `_http`。那样只要有两个请求同时在飞，
# `await _http.request_completed` 就会**收到串台的信号** —— A 请求拿到 B 的响应。
# 它不报错、不崩溃，表现是「偶尔头像和名字对不上」这类查不出来的怪事。
# 登录期间只有一个请求，所以一直没暴露；资料页会同时拉 /v1/me 与 /v1/me/bio，
# 第一天就会踩到。
#
# authed=true 时带上内存里的 access token。**token 只出现在请求头里**，
# 不进日志、不进错误信息 —— 错误串会被 IssueReport 收走并贴进聊天窗口。
func patch_header_lines() -> PackedStringArray:
	var snapshot: Dictionary = ProjectSettings.get_meta("glory_patch_snapshot", {})
	if snapshot.is_empty():
		return PackedStringArray()
	return PackedStringArray([
		"X-Glory-Patch-Channel: %s" % str(snapshot.get("channel", "")),
		"X-Glory-Patch-Platform: %s" % str(snapshot.get("platform", "")),
		"X-Glory-Patch-Base: %s" % str(snapshot.get("base_id", "")),
		"X-Glory-Patch-Seq: %d" % int(snapshot.get("required_patch_seq", 0)),
	])


# 🔴 每个打账号服务器的请求都必须带的头，**只有这一份清单**。
#
# 2026-10-12 的事故就是漏了其中一条：语音上传发的是裸字节（不是 JSON），
# 所以它不走 _request()，自己拼了一份头 —— 少了 X-Glory-Session。
# 单端登录那边 `uuid.UUID(session_id or "")` 对空串直接抛 ValueError，
# 于是**一发语音就回 409 session_replaced**，玩家以为自己被顶号了。
#
# 漏一个头不会报错，只会在某一条路上坏掉（而且是别人加功能时才暴露），
# 所以不许再有第二份清单：要发不是 JSON 的请求，从这里取头、再自己补 Authorization。
func auth_header_lines(content_type: String = "application/json") -> PackedStringArray:
	var headers := PackedStringArray(["Content-Type: " + content_type, client_header_line()])
	if not _login_session_id.is_empty():
		headers.append("X-Glory-Session: %s" % _login_session_id)
	headers.append_array(patch_header_lines())
	return headers


# 网络环境（账号服务器域名、系统代理）只在第一次请求时打一行。
var _net_env_logged := false

func _request(
	method: int,
	path: String,
	payload: Variant = null,
	authed: bool = false,
	allow_refresh: bool = true,
) -> Dictionary:
	if authed and _switching_account:
		return {"code": 0, "error": ""}
	# 头只从 auth_header_lines() 取，**不在这里再拼一份** ——
	# 2026-10-12 的事故就是某条路自己拼、漏了 X-Glory-Session（见那个函数的注释）。
	var headers := auth_header_lines()
	# ⚠️ 代次快照**不能**取在这里：下面 authed 分支里可能 await refresh_session()
	# （一次真实 HTTP），那段时间代次若变化（登出 / 顶号），本请求会被误判成
	# 「上一代的残留」而作废 —— 用户看到的就是聊天里一条 session_replaced 红字。
	# 真正该判定的是「发出去之后、拿到响应之前有没有换代」，所以快照挪到
	# 下面真正 request() 之前再取。
	if authed:
		# 令牌快过期就先续，免得这一趟白跑一次 401（见「令牌续期」那一节）。
		if allow_refresh and _token_needs_refresh():
			await refresh_session()
		# 续期等待期间也可能开始了主动切换，不再发送旧 sid 的业务请求。
		if _switching_account:
			return {"code": 0, "error": ""}
		if _access_token.is_empty():
			# 本地就能判定的失败，不必往返一次。用 401 是为了让调用方的
			# 处理路径与「服务端说令牌无效」完全一致。
			return {"code": 401, "error": localized_error("尚未登录")}
		headers.append("Authorization: Bearer %s" % _access_token)

	var http := HTTPRequest.new()
	http.timeout = AccountConfig.REQUEST_TIMEOUT_SEC
	add_child(http)

	var url := _account_endpoint(path)
	# 系统代理（scripts/account/NetDiag.gd 顶部）：没设代理的电脑照旧直连。
	if not _net_env_logged:
		_net_env_logged = true
		print(NetDiag.describe_environment(url))
	var used_proxy := NetDiag.apply_proxy(http, url)
	var body_text := "" if payload == null else JSON.stringify(payload)
	# 快照取在**真正发出去**的这一刻（见上面 headers 那段注释）：
	# 代次在此之前变化（例如续期期间被顶号）不该作废这次请求。
	var request_generation := _session_generation
	var err := http.request(url, headers, method, body_text)
	if err != OK:
		http.queue_free()
		return {"code": 0, "error": localized_error("请求发不出去（%s）" % error_string(err))}

	var result: Array = await http.request_completed
	if request_generation != _session_generation:
		# 登录会话已换代（登出 / 顶号）：这次响应按约定作废。
		# 🔴 **绝不把 "session_replaced" 这个内部标记交给调用方当玩家文案** ——
		# 调用方（ChatScreen / WorldChatPanel / ChatService）会把它原样画成红字
		# （「语音/聊天弹 session_replaced」那个 bug 就是这里泄漏出去的）。
		# 恒返回 code=0（=「这次请求没有结论」）：调用方对 code=0 的既有处理是
		# 保留输入、静默重试，而不是弹错误。真正的「被顶号」由 RealtimeService
		# 的 kicked 通道负责（会走启动页，见 _mark_kicked）。
		http.queue_free()
		return {"code": 0, "error": ""}
	http.queue_free()
	var outcome := int(result[0])
	var code := int(result[1])
	var raw := (result[3] as PackedByteArray).get_string_from_utf8()

	if outcome != HTTPRequest.RESULT_SUCCESS:
		# 连不上后端最常见：本机没起服务、真机上填了 127.0.0.1、明文被 Android 拦。
		# 打进 godot.log：以前只显示在界面上，审核员贴回来的日志看不出卡在哪。
		print(NetDiag.describe_failure(url, outcome, path, used_proxy))
		return {"code": 0, "error": localized_error("连不上账号服务器（result=%d）" % outcome)}

	# ⚠️ **不是所有响应体都是 JSON。**
	#
	# 后端 500 时 Starlette 回的是纯文本 "Internal Server Error"；
	# Caddy 的 502 回的是一段 HTML。直接丢给 JSON.parse_string 的话，
	# 引擎会在控制台刷一条红色 Parse JSON failed —— 而真正的信息
	# （HTTP 500）反倒被那条红字盖住，查错的人会往 JSON 的方向走很远。
	#
	# 用 JSON.new().parse() 而不是 parse_string()：前者把失败作为返回值给我们，
	# 后者会直接往引擎日志里打。
	var body: Dictionary = {}
	if not raw.is_empty():
		var json := JSON.new()
		if json.parse(raw) == OK:
			body = normalize_list_response(path, json.data)

	# **2xx 都算成功，不只是 200。**
	#
	# 原本只认 200。交友接口里有一批 204（删好友、拒绝请求、拉黑…），
	# 它们会掉进下面的错误分支 —— 表现是「操作其实成功了，界面却报失败」，
	# 而重试一次又会得到 404（因为第一次真的删掉了）。
	#
	# ⚠️ body 仍然只接受 Dictionary。**返回顶层数组的接口会静默变成空**，
	# 所以后端那边一律把列表包进对象（有测试钉着）。
	if code >= 200 and code < 300:
		return {"code": code, "body": body}

	if code == 409 and str(body.get("detail", "")) == "session_replaced":
		RealtimeService._mark_kicked()
		return {"code": 409, "error": localized_error("你的账号在其他设备登录")}
	# 401 且这一趟还没重试过：令牌被提前吊销、或者本机时钟不准。续一次、重试一次。
	# 服务端的 401 出在令牌校验那一步，业务逻辑还没跑 —— 所以连 POST 重试也是安全的。
	if code == 401 and authed and allow_refresh:
		var refreshed: bool = await refresh_session()
		if refreshed:
			return await _request(method, path, payload, authed, false)

	# 被封（backend/app/bans.py）。登录那两个调用自己看 banned 字段；
	# 游戏中别的接口撞上，就地记下来 —— Main 据此回启动页显示原因。
	if code == 403 and str(body.get("code", "")) == BANNED_CODE:
		var ban: Dictionary = body.get("ban", {}) if body.get("ban") is Dictionary else {}
		if authed:
			note_banned(ban)
		return {"code": code, "error": localized_error(str(body.get("detail", "账号已被封禁"))), "banned": true, "ban": ban}

	# 后端的 detail 已经脱敏（backend 那边有测试钉着不含 token），可以直接显示。
	# 拿不到 detail（响应体不是 JSON）时**不要把原文回显给玩家** ——
	# 那可能是一整页 HTML 或一段服务器内部信息。只报状态码。
	if body.has("detail"):
		var failure := {"code": code, "error": localized_error(str(body["detail"]))}
		# 机器读的原因码（比如绑定冲突的 identity_taken）。detail 是给人看的，别拿它做判断。
		if body.get("code") is String:
			failure["reason"] = body["code"]
		if code == 409:
			var queue_reason := ""
			var retry_after := -1
			for line: String in result[2]:
				var header := line.get_slice(":", 0).to_lower()
				var value := line.get_slice(":", 1).strip_edges()
				if header == "x-glory-reason":
					queue_reason = value
				elif header == "retry-after" and value.is_valid_int():
					retry_after = value.to_int()
			if not queue_reason.is_empty() and not failure.has("reason"):
				failure["reason"] = queue_reason
			if queue_reason == "credit_banned" and retry_after >= 0:
				failure["queue_ban_deadline"] = Time.get_ticks_msec() + retry_after * 1000
		return failure
	if code >= 500:
		return {"code": code, "error": localized_error("服务器出错了（HTTP %d），稍后再试" % code)}
	return {"code": code, "error": localized_error("请求失败（HTTP %d）" % code)}


# 登录那两个调用的薄封装。保留它是为了让登录路径一个字都不用改 ——
# 那段有 refresh/anonymous 的顺序纪律，不该在重构 HTTP 层时被顺手动到。
func _account_endpoint(path: String) -> String:
	return AccountConfig.endpoint(path)


func _post(path: String, payload: Dictionary) -> Dictionary:
	return await _request(HTTPClient.METHOD_POST, path, payload, false)


func queue_ban_text(deadline: int) -> String:
	var seconds := maxi(0, ceili((deadline - Time.get_ticks_msec()) / 1000.0))
	var en := TranslationServer.get_locale().begins_with("en")
	if seconds == 0:
		return "You can try queuing again." if en else "可以重新尝试匹配了。"
	return ("Queue restricted. Try again in %d s." if en else "你被暂时禁止排队，请等待%d秒后再试。") % seconds


func localized_error(message: String) -> String:
	return preload("res://scripts/account/AccountErrorText.gd").localize(message, LocaleManager.get_locale())
