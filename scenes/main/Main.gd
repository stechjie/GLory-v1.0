extends Control
const PlaybackRecovery := preload("res://scripts/battle/BattlePlaybackRecovery.gd")
const ClientFrameBudget := preload("res://scripts/autoload/ClientFrameBudget.gd")
const CarrotEconomy := preload("res://scripts/economy/CarrotEconomy.gd")
# AI 托管 -> 玩家收回座位的账本落地（10.17 bug 文档第 1 条）。同样不做 class_name：
# headless 跑检查场景时新全局类还没进 global_script_class_cache。
const AiHandover := preload("res://scripts/economy/AiHandover.gd")
const UnitGrowth := preload("res://scripts/units/UnitGrowth.gd")
const RacePick := preload("res://scripts/units/RacePick.gd")
# 体验到期提醒：开局前查一次（ui/services/TrialExpiryGate.gd，2026-11-20）。
const TrialExpiryGate := preload("res://ui/services/TrialExpiryGate.gd")

signal public_token_request_check_requested(request_id: String)
signal room_list_request_check_requested(request_id: String)
signal create_room_request_check_requested(request_id: String)
signal create_room_navigation_check_requested(request_id: String)
signal join_room_request_check_requested(request_id: String, room_id: int, target_port: int)
signal join_room_navigation_check_requested(request_id: String)
signal short_code_resume_request_check_requested(request_id: String, token_id: String)
signal short_code_resume_result_check_requested(request_id: String, succeeded: bool)
signal reconnect_cancel_navigation_check_requested()

const VFX_WARMUP := preload("res://effects/vfx3d/VFXWarmup.gd")
# 等待挡板上的两颗按钮。用和匹配面板同一个组件，免得这条路径上冒出一套自绘按钮
# （procedural_ui_ratchet 盯着 Button.new()，也不该有第二套观感）。
const MATCHED_ENTERING_BUTTON := preload("res://ui/components/GloryActionButton.tscn")
const StartupResourceLoader := preload("res://scripts/assets/FrameResourceLoader.gd")
const PrepStartupAssets := preload("res://scripts/assets/PrepStartupAssets.gd")
const NicknameSetupScreen := preload("res://scenes/menu/NicknameSetupScreen.gd")
const StartupLoadingOverlay := preload("res://ui/components/GloryLoadingOverlay.gd")
const PREP_STARTUP_PATH := "res://scenes/prep/PrepScreen.tscn"
const STARTUP_LOADING_MODAL_ID := "startup_preparation"
const TutorialEntryGuide := preload("res://scripts/tutorial/TutorialEntryGuide.gd")
const TUTORIAL_REWARD_MODAL_ID := "tutorial_level_two_reward"
var _tutorial_completion_busy := false
var _tutorial_reward_claim_busy := false
var _tutorial_followup_guide: Control
var _tutorial_result_screen: Control
var _startup_transition_running := false
var _startup_transition_committing := false
var _startup_transition_serial := 0
var _startup_loader: StartupResourceLoader
var _startup_loading_overlay: StartupLoadingOverlay

# 用 preload 而不是全局类名 UiFeedback：headless 跑检查场景时不走导入，
# .godot/global_script_class_cache.cfg 里没有新登记的 class_name，
# 直接写全局名会「Identifier not declared」——实测踩过。
const UiFeedbackService := preload("res://ui/services/UiFeedback.gd")
# 同一条理由（9.17 音效接入）：SfxService 也刻意不声明 class_name。
const SfxService := preload("res://ui/services/SfxService.gd")
# 9.17 第二批：BGM 也收进一个常驻服务（同样不做 autoload）。
# 播放器挂 root，所以它不随任何一页被 Main._clear() 释放 —— 这正是
# 「打开图鉴/聊天/朋友/设置时菜单 BGM 不暂停」的实现方式。
const MusicService := preload("res://ui/services/MusicService.gd")

const AccountConfig := preload("res://scripts/account/AccountConfig.gd")
const BOOTSTRAP_SCENE := "res://scenes/bootstrap/Bootstrap.tscn"
# 10.07 第 6 / 10 条：主界面邀请气泡。**刻意不做 autoload、也不声明 class_name**，
# 理由同上面的 UiFeedbackService / SfxService —— headless 跑门禁时不走导入，
# 全局类名会「Identifier not declared」。
const PartyInviteBubble := preload("res://ui/components/PartyInviteBubble.gd")
# 自定义房间邀请的 kind / payload 判据只有一份，在 RoomInvite 里（tools/room_invite_check.gd 钉着）。
const RoomInviteScript := preload("res://scripts/multiplayer/RoomInvite.gd")

# --- 连不上账号服务器 = 回启动页 ---------------------------------------------
#
# 规则只有一条：**连不上账号服务器就进不了游戏。** 启动页在放行前检查一次
# （Bootstrap.entry_view），但玩家进来以后服务器掉线，此前没有任何东西管 ——
# 玩家会停在一个「显示已登录、其实已经断了」的主菜单里，商城、好友、开局都是坏的。
#
# 这里补上后半段：不在对局里的时候，实时连接断开超过 AccountConfig.CONNECT_PATIENCE_SEC，
# 就送回启动页，由那边重走登录 / 连接 / 排队 / 维护提示（全部现成）。
#
# 三种情况**不送回**，各有各的去处：
#   · 对局中（含离线自测、教学对局） —— 战斗服务器有自己的断线重连，踢出去等于毁掉一局
#   · 教学中 —— 本地流程，不依赖账号服务器
#   · 被顶号 —— RealtimeService 明确禁止自动重连（两台设备会无限互踢），走现有提示
#
# 🔴 **被封号不在上面三条之内**（2026-09-28 用户定：封号要强制下线，原来是「在打的那一局照常打完」）：
# 不论在哪个界面、打没打着对局，一律先退出对局（战斗服务器把座位交给 AI，其他五个人照常打完），
# 再回启动页显示封号原因。见 _watch_account_link。
var _in_match_flow := false
# ★★ 10.11 第 6 条 j：**人在房间大厅**（自定义房间 / 排位房间 / 休闲房间）。
#
# 用户真机反馈：「好友在另一房间，邀请时会有邀请消息且弹窗会展示在房间里
# （**排位房间已实现，但自定义房间里未能实现在房间内弹出弹窗**）」。
#
# 根因：`_in_match_flow` 挡的是「真正在对局里」（备战/战斗/结算 —— 那时玩家根本看不到
# 主界面，弹卡片只会挡操作），但它也被 3v3 大厅用着（`_show_team3v3_lobby` 会调
# `_enter_match_flow`），而排位房 `_show_party_lobby` 没调 —— 于是同一条邀请
# 在排位房里弹、在自定义房里被 `_on_dm_received` / `_on_party_realtime` 静默吞掉。
#
# 所以另开一个「在房间大厅」的标记：它**只放宽邀请气泡这一类提示**，
# 不动 `_in_match_flow` 现有的两个用途（掉线回启动页保护 / 对局中静音新消息）。
var _in_room_lobby := false
# 10.07 第 6 / 10 条：邀请气泡层。常驻一个实例，懒建 —— 没人邀请就不占节点。
var _invite_bubble: CanvasLayer
var _account_offline_sec := 0.0
var _returning_to_login := false

const PUBLIC_TOKEN_ACTION := "team_public_token"
const PUBLIC_TOKEN_CONTROL_ID := "main_menu/public_token_generate"
const PUBLIC_TOKEN_TIMEOUT_MSEC := 15000
const ROOM_LIST_ACTION := "team_room_list"
const ROOM_LIST_CONTROL_ID := "main_menu/team_room_list"
const ROOM_LIST_TIMEOUT_MSEC := 15000
const CREATE_ROOM_ACTION := "team_create_room"
const CREATE_ROOM_CONTROL_ID := "main_menu/team_room_create"
const CREATE_ROOM_TIMEOUT_MSEC := 15000
const JOIN_ROOM_ACTION := "team_join_room"
const JOIN_ROOM_CONTROL_ID := "main_menu/team_room_join"
const JOIN_ROOM_TIMEOUT_MSEC := 15000
const SHORT_CODE_RESUME_ACTION := "team_short_code_resume"
const SHORT_CODE_RESUME_CONTROL_ID := "main_menu/public_token_resume"
const SHORT_CODE_RESUME_TIMEOUT_MSEC := 15000
# 第六个受控动作（V3 P0-05）。手动重连此前是 Main 里唯一没受控的联网动作：
# 没有 busy 态、连点会重复发起、凭证不全时静默返回。
const MANUAL_RECONNECT_ACTION := "team_manual_reconnect"
const MANUAL_RECONNECT_CONTROL_ID := "main_menu/team_reconnect"
const MANUAL_RECONNECT_TIMEOUT_MSEC := 15000

# V2 P1-08：返回键二次确认的窗口。PrepScreen 走 preload 常量做静态类型判断，
# 不用 has_method 动态派发 —— 那会给 dynamic_call 棘轮添丁。
const BACK_EXIT_CONFIRM_WINDOW_SEC := 2.0
# 提示自带的 CanvasLayer 层号。要压过备战页的所有 UI（商店按钮曾经把它盖住），
# 同时不去和 ModalStack 抢 —— 那套用的是自己的 priority，不是 CanvasLayer.layer。
const BACK_EXIT_HINT_LAYER := 250
const BACK_EXIT_HINT_BOTTOM_MARGIN := 46.0
const PrepScreenScript := preload("res://scenes/prep/PrepScreen.gd")

# 断线重连提示层的 ModalStack 合同（C-11 的 B1）。
# 90：高于战斗加载 80、低于确认框 100 —— 重连中弹出的确认框必须盖在它上面，
# 而它必须盖住战斗加载。
const RECONNECT_MODAL_ID := "reconnect_status"
const RECONNECT_MODAL_PRIORITY := 90
# 「退出对局」确认框（2026-10-06）。DialogService 的 100 盖在重连层 90 和摆放界面的设定 50 上面。
const EXIT_MATCH_DIALOG_ID := "exit_match"
const MatchExitPenalty := preload("res://scripts/multiplayer/MatchExitPenalty.gd")
const ConfirmDialog := preload("res://ui/components/GloryConfirmDialog.gd")
const GloryTheme := preload("res://ui/theme/GloryTheme.gd")
# 迁移前这 0.72 的黑是浮层自己那块 ColorRect；现在由 ModalStack 的 backdrop 承担，
# 数值逐字保持。
const RECONNECT_BACKDROP_COLOR := Color(0.0, 0.0, 0.0, 0.72)

var _menu: Control
var _prep: Control
var _battle: Control
# 匹配成功后那张等待挡板上的三个节点。**只在那条路径上活着** ——
# 任何一次 _clear() 都会把挡板连同它们一起释放，所以用之前一律 is_instance_valid()。
var _matched_entering_column: VBoxContainer
var _matched_entering_title: Label
var _matched_entering_hint: Label
var _resume_replay_pending: Dictionary = {}
var _resume_replay_generation := 0
var _battle_settlement_generation := 0
# 迁移后这三个都是**瞬时**节点：ModalStack 每次开层现建、关层销毁。
# 根不再是自建的 CanvasLayer（layer=100），而是一块透明的全屏 Control；
# 层级与 0.72 变暗都交给 ModalStack。
var _reconnect_overlay: Control
var _reconnect_label: Label
var _reconnect_cancel_button: Button
# 「退出对局」确认框是从重连遮罩上点开的：重连成功（或凭证失效）时要把它收掉，
# 免得人已经回到对局里，手一滑又点了「确认退出」。从设定里点开的不收。
var _exit_dialog_from_reconnect := false
# 排队时选的模式（casual / ranked），匹配成功入座时交给 NetworkService 记下。
var _match_queue_mode := ""
var _matched_connect_active := false
var _matched_connect_attempts := 0
var _matched_connect_generation := 0
var _reconnect_cancel_navigation_check_hook := Callable()
var _public_token_request_id := ""
var _public_token_waiting_for_session := false
var _public_token_request_check_hook := Callable()
var _room_list_request_id := ""
var _room_list_waiting_for_session := false
var _room_list_request_check_hook := Callable()
var _create_room_request_id := ""
var _create_room_waiting_for_session := false
var _create_room_request_dispatched := false
var _create_room_request_check_hook := Callable()
var _create_room_navigation_check_hook := Callable()
var _join_room_request_id := ""
var _join_room_id := 0
var _join_room_target_port := NetworkService.DEFAULT_PORT
var _join_room_waiting_for_session := false
var _join_room_request_dispatched := false
var _join_room_request_check_hook := Callable()
var _join_room_navigation_check_hook := Callable()
var _short_code_resume_request_id := ""
var _short_code_resume_token := ""
var _short_code_resume_waiting_for_session := false
var _short_code_resume_request_dispatched := false
var _short_code_resume_ignore_late_result := false
var _short_code_resume_request_check_hook := Callable()
var _short_code_resume_result_check_hook := Callable()
var _manual_reconnect_request_id := ""
var _manual_reconnect_request_check_hook := Callable()
# 会话是否真的进过重连流程。begin_resume_from_disk() 里的 reset() 会先发一次
# state=OFFLINE 的 session_changed，晚于它才置 RECONNECTING —— 不区分的话，
# 动作会在派发的同一帧被这声噪声结算掉。
var _manual_reconnect_saw_flight := false
# 离线自测·单位测试模式(officetest):进入前的 team_mode 快照,退出时还原。
var _selftest_prev_team_mode := false
var _back_exit_armed_until := 0.0
# 当前页面按返回键该去哪。每个有返回出口的 _show_* 在连 back_requested 的
# 同一处设它，_clear() 清掉。空 = 这一页没有页内出口（主菜单、战斗中、
# 初始宠物强制三选一），返回键继续往下走到二次确认退出。
var _page_back_route := Callable()
# 钻石宝库（docs/充值系统设计.md 第九节）盖在当前页面上。它自己管遮罩、不进 ModalStack，
# 所以返回键要单独先关它（_on_back_requested）。
var _diamond_store: Control = null

func _ready() -> void:
	# Idempotent on purpose: the DataRegistry autoload has already loaded by now, and
	# this used to be a second full synchronous re-read of all eight JSON files on
	# the way to the first frame. Kept as a call rather than deleted so the ordering
	# dependency stays visible if autoload order ever changes.
	DataRegistry.ensure_loaded()
	if not NetworkService.match_state_received.is_connected(_on_network_match_state_received):
		NetworkService.match_state_received.connect(_on_network_match_state_received)
	if not NetworkService.session_changed.is_connected(_on_global_session_changed):
		NetworkService.session_changed.connect(_on_global_session_changed)
	if not NetworkService.resume_completed.is_connected(_on_resume_completed):
		NetworkService.resume_completed.connect(_on_resume_completed)
	if not NetworkService.team_replay_failed.is_connected(_on_team_replay_failed):
		# room_state finishes committing READY before a receive error starts recovery.
		NetworkService.team_replay_failed.connect(_on_team_replay_failed, CONNECT_DEFERRED)
	if not NetworkService.resume_failed.is_connected(_on_resume_failed):
		NetworkService.resume_failed.connect(_on_resume_failed)
	if not NetworkService.team_room_list_received.is_connected(_on_team_room_list_received):
		NetworkService.team_room_list_received.connect(_on_team_room_list_received)
	if not NetworkService.spectate_room_list_received.is_connected(_on_spectate_room_list_received):
		NetworkService.spectate_room_list_received.connect(_on_spectate_room_list_received)
	if not NetworkService.spectate_state_received.is_connected(_on_spectate_state_received):
		NetworkService.spectate_state_received.connect(_on_spectate_state_received)
	if not NetworkService.team_room_action_failed.is_connected(_on_team_room_action_failed):
		NetworkService.team_room_action_failed.connect(_on_team_room_action_failed)
	if not NetworkService.public_token_changed.is_connected(_on_public_token_changed):
		NetworkService.public_token_changed.connect(_on_public_token_changed)
	if not AsyncActionController.action_state_changed.is_connected(_on_async_action_state_changed):
		AsyncActionController.action_state_changed.connect(_on_async_action_state_changed)
	if not TutorialMode.skip_requested.is_connected(_on_tutorial_skip):
		TutorialMode.skip_requested.connect(_on_tutorial_skip)
	# 宠物归属到手 / 变化时补判三选一，见 _on_pets_changed。
	if not PlayerProfile.pets_changed.is_connected(_on_pets_changed):
		PlayerProfile.pets_changed.connect(_on_pets_changed)
	# V3 P1-04：接上确认音/触觉。挂在 action_resolved 上，不挂按钮、
	# 更不挂 _input —— 那个信号每个 request_id 只发一次，且不是输入驱动的，
	# 所以连点和 mouse+touch 双路都不会让它多发。
	UiFeedbackService.install()
	# 9.17：全局音效服务。同样不做 autoload（autoload 全在冷启动关键路径上），
	# 播放器与代币收支监视器都挂在 root 下按需创建。
	SfxService.install()
	# 9.17 第二批：BGM 服务。install() 里做的两件事——建常驻播放器、
	# 接上 PlayerProfile.presentation_settings_changed（设置页音乐开关即时生效）。
	MusicService.install()
	_install_presence_reporting()
	_install_realtime()
	_route_startup()
	# Full catalog shader warmup is diagnostic-only. Production loads the
	# current battle through PrepScreen's existing replay resource stage.
	if OS.is_debug_build() and OS.get_cmdline_user_args().has("--warmup-effects"):
		_start_vfx_warmup()
	StartupTrace.mark(StartupTrace.T2_MAIN_READY)

# Opt-in VFX diagnostics; catalog-wide compilation must not compete with the
# language page or the player's first tutorial actions.
func _start_vfx_warmup() -> void:
	if NetworkService.state != NetworkService.SessionState.OFFLINE:
		return
	var warm := VFX_WARMUP.new()
	warm.name = "VFXWarmup"
	# 挂在 root 而不是 Main：Main._clear() 每次切界面都会把自己的子节点全部
	# queue_free，而 _show_language_select() 第一行就是 _clear()。预热要跨越
	# 「语言选择 → 教程 → 宠物 → 主菜单」这几屏才跑得完，挂在 Main 下会立刻被杀。
	# 同 _show_reconnect_overlay 的做法。
	get_tree().root.add_child.call_deferred(warm)
	warm.finished.connect(func(_report: Dictionary): warm.queue_free())
	# 延后到入树之后再启动：start() 里要 add_child 建离屏视口。
	warm.start.call_deferred()

# --- 断线重连 UI 与恢复落地 --------------------------------------------------

func _on_global_session_changed() -> void:
	if NetworkService.state == NetworkService.SessionState.RECONNECTING:
		_battle_settlement_generation += 1
		_show_reconnect_overlay()
	else:
		_hide_reconnect_overlay()
		# 重连遮罩上点开的「退出对局」还开着：连回去了（或凭证失效回不去了）就收掉。
		if _exit_dialog_from_reconnect:
			_exit_dialog_from_reconnect = false
			DialogService.close(EXIT_MATCH_DIALOG_ID)

func _show_reconnect_overlay() -> void:
	# 迁移前这里自己建 CanvasLayer(layer=100) 挂到 root（C-11 的 B1 之前）。
	# 现在交给 ModalStack：去重由 has() 负责，层级由 CanvasLayer priority 负责。
	# 仍然不挂在 Main 下面 —— _clear() 每次切界面都会把 Main 的子节点全部 queue_free，
	# 而 ModalStack 的宿主层挂在 root，结构上就不会被误删。
	if ModalStack.has(RECONNECT_MODAL_ID):
		return
	if not ModalStack.modal_closed.is_connected(_on_reconnect_modal_closed):
		ModalStack.modal_closed.connect(_on_reconnect_modal_closed)
	var content := _create_reconnect_content()
	var modal_id := ModalStack.push(content, {
		"id": RECONNECT_MODAL_ID,
		"owner": self,
		"priority": RECONNECT_MODAL_PRIORITY,
		# 重连中点外面不能关：唯一的出口是那个「取消并返回主菜单」按钮。
		"dismiss_on_backdrop": false,
		"backdrop_color": RECONNECT_BACKDROP_COLOR,
	})
	if modal_id.is_empty():
		# 上面已用 has() 挡过重复；走到这里说明 push 真的失败了。
		# content 已被 push 收走，不能再 free，只清引用。
		_teardown_reconnect_refs()
		return
	_reconnect_overlay = content


# 每次开层现建一份 content。文案、字号、颜色、260×48、间距 18 与迁移前逐字一致。
# 两处差别：不再自带 0.72 的 dim（交给 backdrop，避免叠成两层黑），
# 不再依赖 layer=100。全链 IGNORE 到取消按钮为止 ——
# 全屏 STOP 只能有 backdrop 一块，而按钮之外的点击落到 backdrop 上被吃掉
# （dismiss_on_backdrop=false），既不穿透到底层界面、也不关层。
func _create_reconnect_content() -> Control:
	var root := Control.new()
	root.name = "ReconnectStatusOverlay"
	# 弹层不在游戏主题底下：不挂的话按钮是 Godot 默认的深灰底，在 0.72 的黑底上几乎看不见
	# （2026-10-06 实拍发现；这个键现在是「退出对局」，断线时唯一的出口）。
	root.theme = GloryTheme.get_theme()
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var center := CenterContainer.new()
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.add_child(center)
	var box := VBoxContainer.new()
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_theme_constant_override("separation", 18)
	center.add_child(box)
	_reconnect_label = Label.new()
	_reconnect_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_reconnect_label.text = "连接中断，正在重连…" if not LocaleManager.get_locale().begins_with("en") else "Connection lost, reconnecting..."
	_reconnect_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_reconnect_label.add_theme_font_size_override("font_size", 30)
	_reconnect_label.add_theme_color_override("font_color", Color(0.95, 0.92, 0.80))
	box.add_child(_reconnect_label)
	_reconnect_cancel_button = Button.new()
	# 对局已经开打：这个键就是「退出对局」（2026-10-06），点了先弹判负 / 扣分的确认框。
	# 还在房间里没开打：照旧「取消并返回主菜单」，不罚、不弹框（座位直接放掉）。
	var en := LocaleManager.get_locale().begins_with("en")
	if _reconnect_match_started():
		_reconnect_cancel_button.text = "Leave the match" if en else "退出对局"
	else:
		_reconnect_cancel_button.text = "Cancel and return to menu" if en else "取消并返回主菜单"
	_reconnect_cancel_button.custom_minimum_size = Vector2(260, 48)
	_reconnect_cancel_button.pressed.connect(_on_reconnect_cancel)
	box.add_child(_reconnect_cancel_button)
	return root


func _hide_reconnect_overlay() -> void:
	if ModalStack.has(RECONNECT_MODAL_ID):
		# 所有权在 push 时就交给 ModalStack 了，绝不能自己 queue_free content。
		ModalStack.pop(RECONNECT_MODAL_ID, ModalStack.REASON_PROGRAMMATIC)
	else:
		_teardown_reconnect_refs()


# 任何一条关闭路径（程序化 pop、close_all、Back、owner 释放）都会走到这里。
#
# ⚠️ 这里**绝不碰会话状态**：不调 cancel_reconnect()、不清凭证、不改 team_mode、
# 不导航。外部关掉这一层不等于玩家按了取消 —— 那样等于把玩家的重连凭证无声销毁。
func _on_reconnect_modal_closed(id: String, _reason: String) -> void:
	if id != RECONNECT_MODAL_ID:
		return
	_teardown_reconnect_refs()
	# ⚠️ 必须 deferred。ModalStack.close_all() 是 `while not _entries.is_empty()`，
	# 而 pop() 同步 emit modal_closed —— 在这里直接重新 push，_entries 永远不空，
	# 整个进程原地转死。deferred 回调在 close_all() 返回之后才跑。
	_restore_reconnect_if_still_needed.call_deferred()


# 强制层的自愈：只要还在重连，层就得回来。
# 不需要判断关闭原因 —— 取消 / 恢复成功 / 恢复失败时 state 都已经离开
# RECONNECTING，这里读到就什么都不做，不会把已经该消失的层又拉回来。
func _restore_reconnect_if_still_needed() -> void:
	if not is_instance_valid(self) or not is_inside_tree():
		return
	if NetworkService.state != NetworkService.SessionState.RECONNECTING:
		return
	if ModalStack.has(RECONNECT_MODAL_ID):
		return
	_show_reconnect_overlay()


# content 已由 ModalStack 销毁（或即将销毁），这里只清本页面持有的引用。
# 不 free 任何节点；取消按钮的 pressed 连接随按钮一起消失，不会累积。
func _teardown_reconnect_refs() -> void:
	_reconnect_overlay = null
	_reconnect_label = null
	_reconnect_cancel_button = null


func _on_reconnect_cancel() -> void:
	# 取消是一次性的。迁移前这里没有任何守卫：连点 N 次就调 N 次
	# cancel_reconnect()（每次都删一遍凭证、reset 一遍会话）并导航 N 次。
	# 守卫绑在「面板确实还在屏幕上」这个玩家可见事实上，而不是再加一份要同步的 bool。
	if not ModalStack.has(RECONNECT_MODAL_ID):
		return
	if _reconnect_match_started():
		# 开打了的局：这个键是「退出对局」，确认之前什么都不动 —— 后台照样在重连。
		_exit_dialog_from_reconnect = true
		request_exit_match("Keep reconnecting" if LocaleManager.get_locale().begins_with("en") else "继续重连")
		return
	NetworkService.cancel_reconnect()
	GameState.team_mode = false
	_hide_reconnect_overlay()
	if OS.is_debug_build() and _reconnect_cancel_navigation_check_hook.is_valid():
		reconnect_cancel_navigation_check_requested.emit()
		return
	_show_menu()


func _reconnect_match_started() -> bool:
	return bool(SaveManager.load_reconnect().get("match_started", false))


# 「退出对局」（2026-10-06 用户要求：断线了除了重连可以直接退出，退出要显示惩罚、让玩家确认）。
# 断线遮罩和摆放界面的设定都走这里；开新局被上一局拦住的那个在 NetworkService.allow_new_match。
# 先弹确认框说判负、会不会扣分（MatchExitPenalty），确认了才退；退本身只在本机做，见
# NetworkService.abandon_started_match 的注释。
func request_exit_match(cancel_text: String = "") -> void:
	# ★★ 10.11 第 7 条（用户口径）：「离线自测里进行测试对局，在设定里也应加入一个
	# 『退出对局』，该退出对局是**直接退出，直接结束对局**」。
	#
	# 所以本地自测走到这里就**不进确认框**，也不做任何网络收尾（本来就没有会话）：
	# 判负 / 扣分那张框是说给联网对局听的（有对手、有分数），对自测没有意义。
	#
	# 判据是 NetworkService.is_offline_team_match()（= offline_selftest 且非 team_active），
	# **不是**「team_active 为假」—— 联网对局掉线时 team_active 也为假，
	# 而那条路径必须照旧弹确认框（见 NetworkService.offline_selftest 的注释）。
	if NetworkService.is_offline_team_match():
		_exit_offline_team_match()
		return
	var en := LocaleManager.get_locale().begins_with("en")
	var mode := str(SaveManager.load_reconnect().get("mode", NetworkService.match_mode))
	DialogService.confirm({
		"request_id": EXIT_MATCH_DIALOG_ID,
		"title": MatchExitPenalty.title(en),
		"body": MatchExitPenalty.body(mode, en),
		"intent": ConfirmDialog.Intent.DANGER,
		"confirm_text": MatchExitPenalty.confirm_text(en),
		"cancel_text": cancel_text if not cancel_text.is_empty() else ("Cancel" if en else "取消"),
		"owner": self,
		"on_result": _on_exit_match_result,
	})


func _on_exit_match_result(result: String, _request_id: String) -> void:
	_exit_dialog_from_reconnect = false
	if result != ConfirmDialog.RESULT_CONFIRMED:
		return
	await NetworkService.abandon_started_match()
	GameState.team_mode = false
	_hide_reconnect_overlay()
	# 同「取消并返回主菜单」那条：门禁在 debug 构建里把回主菜单这一步换成计数。
	if OS.is_debug_build() and _reconnect_cancel_navigation_check_hook.is_valid():
		reconnect_cancel_navigation_check_requested.emit()
		return
	_show_menu()


# 本地自测的「退出对局」（10.11 第 7 条）：直接退出、直接结束对局。
#
# 与 _on_exit_match_result 的区别是**不做任何网络收尾**：没有战斗服务器可通知、
# 没有座位要交给 AI、没有别的玩家会受影响。只清本机状态再回主菜单。
func _exit_offline_team_match() -> void:
	NetworkService.offline_selftest = false
	GameState.team_mode = false
	_hide_reconnect_overlay()
	if OS.is_debug_build() and _reconnect_cancel_navigation_check_hook.is_valid():
		reconnect_cancel_navigation_check_requested.emit()
		return
	_show_menu()


func set_reconnect_cancel_navigation_check_hook(hook: Callable) -> bool:
	if not OS.is_debug_build():
		return false
	if _reconnect_cancel_navigation_check_hook.is_valid() \
			and reconnect_cancel_navigation_check_requested.is_connected(_reconnect_cancel_navigation_check_hook):
		reconnect_cancel_navigation_check_requested.disconnect(_reconnect_cancel_navigation_check_hook)
	_reconnect_cancel_navigation_check_hook = hook
	if _reconnect_cancel_navigation_check_hook.is_valid():
		reconnect_cancel_navigation_check_requested.connect(_reconnect_cancel_navigation_check_hook)
	return true

# AI 托管 -> 玩家收回座位的一次性落地。判据是服务端账本里的 ai_handover_seq：
# 它只在「AI 顶着的座位被人接回」时 +1，玩家做出第一笔经济操作后归零，所以
# 同一次交接读多少遍都只落地一次。落地内容与 economy 段同源：
# roster（棋子 + 佣兵 + 站位）、gold —— 商店由 NetworkService._apply_server_shop 采纳。
var _ai_handover_applied := ""


func _apply_ai_handover(eco: Dictionary) -> void:
	if eco.is_empty():
		return
	var seq := int(eco.get("ai_handover_seq", 0))
	if seq <= 0:
		return
	var key := "%d/%d/%d" % [NetworkService.team_room_id, int(eco.get("ai_handover_round", -1)), seq]
	if key == _ai_handover_applied:
		return
	_ai_handover_applied = key
	if not AiHandover.apply(eco):
		return
	SaveManager.save_run()


func _on_resume_completed(payload: Dictionary) -> void:
	# Signed-account seat recovery can originate from Join or Spectate.
	_spectate_pending_room = 0
	_spectate_active = false
	_spectate_replays = {}
	if _short_code_resume_ignore_late_result:
		_short_code_resume_ignore_late_result = false
		return
	if not _short_code_resume_request_id.is_empty() \
			and AsyncActionController.is_current(_short_code_resume_request_id):
		var request_id := _short_code_resume_request_id
		if not AsyncActionController.succeed(request_id):
			return
		if OS.is_debug_build() and _short_code_resume_result_check_hook.is_valid():
			short_code_resume_result_check_requested.emit(request_id, true)
			return
	_hide_reconnect_overlay()
	GameState.team_mode = true
	var completed: Dictionary = payload.get("completed_settlement", {})
	# 重连落地要用到 economy 段（AI 托管交接）。在这里取一次 —— 下面还有一条
	# 「仍在看回放」的早退分支也要用它，而那一条在 load_run() 之前就 return 了。
	var _eco_state: Dictionary = payload.get("economy", {}) as Dictionary
	if bool(payload.get("run_over", false)) and not completed.is_empty():
		NetworkService.latest_match_state = completed
		_apply_team_match_state_payload(completed)
		_show_game_over()
		return
	var phase := str(payload.get("phase", ""))
	var needs_replay := PlaybackRecovery.needs_replay(payload)
	if str(payload.get("replay_error", "")).is_empty() and needs_replay:
		var resolved := PlaybackRecovery.resolve_resume(payload, NetworkService.latest_match_state)
		if resolved.is_empty():
			_begin_resume_identity_wait(payload)
			return
		payload = resolved
	# A live recovery retains the already decoded timeline and its cursor.
	# Applying the settlement snapshot here would advance HP/round before playback.
	if is_instance_valid(_battle) and _battle.is_inside_tree() \
			and bool(_battle.call("can_resume_playback", payload)):
		# 人还活着、还在看那一场的回放：棋盘同样要落地，否则看完回放进备战
		# 时看到的是掉线前那张（AI 托管那段等于白打）。
		_apply_ai_handover(_eco_state)
		if bool(_battle.call("has_reported_battle_result")):
			_on_team_battle_finished(_battle.call("completed_replay_result"))
		return
	var replay_error := str(payload.get("replay_error", ""))
	if not replay_error.is_empty():
		_fail_resume_replay(replay_error)
		return
	# 只有内存里没有对局数据（app 重开导致 GameState 全新）才从磁盘恢复棋盘/备战席；
	# 活着的重连（网络抖动）内存就是最新状态，不能用可能过期的磁盘存档覆盖它。
	if _team_run_state_is_fresh():
		SaveManager.load_run()
	# The server seat locks the match lineup. Reapply it after loading an older
	# local save, before any cold-start shop roll on the recovered prep screen.
	if NetworkService.team_active and not NetworkService.is_host:
		GameState.run_races = RacePick.resolve(payload.get("my_races", []))
	# 服务器权威数值覆盖本地
	# 键名跟着状态信封走（E2）：round_index -> round_id、enemy_team_hp -> rival_team_hp。
	# 快照现在还多带了连败与 PVE/Boss 计数（C5 缺的那几项）。
	var resumed_round := int(payload.get("round_id", GameState.round_index))
	if needs_replay:
		resumed_round = int(payload.get("battle_round", resumed_round))
	# PREP/BATTLE carry the last completed balance. RESULT also carries it once
	# published without a replay (e.g. after a server restart). While replay or
	# simulation is pending, the current result is applied by the playback path.
	var balance_ready := phase in [NetworkService.ROOM_PREP, NetworkService.ROOM_BATTLE] \
		or (phase == NetworkService.ROOM_RESULT and not needs_replay)
	if balance_ready and resumed_round > GameState.round_index and payload.has("gold"):
		GameState.gold = maxi(0, int(payload.gold))
		GameState.gold_spent_this_round = false
	GameState.round_index = resumed_round
	GameState.team_hp = int(payload.get("team_hp", GameState.team_hp))
	GameState.enemy_team_hp = int(payload.get("rival_team_hp", GameState.enemy_team_hp))
	GameState.team_clearance_sale_active = bool(payload.get("team_clearance_sale", false))
	# 金币同步：默认（经济账本未开启权威）配置下金币由客户端权威维护——备战阶段每一笔
	# 购买/出售都只改本地 GameState.gold，服务端 slot_gold 仅在战斗结算时更新一次，
	# 等于"购买前"的金币。重连若用这份陈旧快照覆盖本地正确金币，金币会回退到购买前
	# （BUG：商店购买阶段掉线重连后金币被重置）。因此未开启权威时保留本地金币不覆盖；
	# 完全权威时以账本为准；非权威时仅上面的跨回合恢复采用战后余额。
	if not _eco_state.is_empty() and bool(_eco_state.get("authoritative", false)):
		GameState.gold = int(_eco_state.get("gold", GameState.gold))
		GameState.gold_spent_this_round = bool(_eco_state.get("gold_spent_this_round", GameState.gold_spent_this_round))
	if not _eco_state.is_empty() and bool(_eco_state.get("carrot_authoritative", false)):
		NetworkService._apply_carrot_state(_eco_state)
	# else: 保留本地金币（GameState.gold 已是本回合真实值）
	# AI 托管交接：这个座位掉线期间是 AI 顶着的，服务端已把 AI 此刻的棋子/佣兵/
	# 金币/商店原样写回账本（NetworkService._resume_seat）。这里**一次性**落地 ——
	# 不做这一步，玩家回来看到的是掉线前那张空棋盘 + 开局的起始金（10.17 第 1 条）。
	_apply_ai_handover(_eco_state)
	GameState.loss_streak = int(payload.get("loss_streak", GameState.loss_streak))
	GameState.pve_completed = int(payload.get("pve_completed", GameState.pve_completed))
	GameState.boss_completed = int(payload.get("boss_completed", GameState.boss_completed))
	GameState.golden_altar_uses = int(payload.get("altar_uses", GameState.golden_altar_uses))
	# 宝物以服务端记录为准。磁盘存档可能落后一轮（app 被杀重开），而服务端的
	# owned_treasures 是 intent 授权出来的唯一真相；未领取的候选也一并接回来，
	# 否则重连玩家会永远丢掉这一轮的三选一。
	if payload.has("owned_treasures"):
		# 走同步 helper 而不是直接赋值：直接赋值会绕过图鉴 mark_seen 与联动解锁。
		TreasureService.sync_owned_from_server(payload.get("owned_treasures", []) as Array)
	var resumed_offer: Dictionary = payload.get("treasure_offer", {}) as Dictionary
	if resumed_offer.is_empty():
		# 服务端说没有待领取的候选 —— 必须**主动清掉**本地旧的三选一界面。
		# 只在有 offer 时才写，会让掉线前那次未领取的 UI 一直留在屏幕上：玩家点下去
		# 服务端已经 erase 过 offer，只会拿到 no_offer，表现为「点了没反应」。
		GameState.pending_treasure = {"active": false, "round": 0, "candidates": [], "refresh_index": 0}
	else:
		GameState.pending_treasure = {
			"active": true,
			"round": int(resumed_offer.get("round", 0)),
			"candidates": (resumed_offer.get("candidates", []) as Array).duplicate(),
			"refresh_index": int(resumed_offer.get("refresh_index", 0)),
		}
	# 商店：活着重连（内存里的对局数据还在）时，**保留**掉线前的商店，不要刷新 ——
	# 否则购买棋子阶段掉线重连后，商店会被重新摇一遍（BUG：商店购买阶段掉线重连后商店刷新）。
	# 本地 GameState.shop_offers 本就是商店的权威来源（摇店由客户端 _roll_shop() 完成，
	# 服务端快照不携带商店字段），重连时它仍保存着玩家掉线前正在看的棋子，直接保留即可。
	# 只有在确实没有任何商店数据时才清空，交给 PrepScreen._ready 自动 _roll_shop() 出一批新的
	# （冷启动 / 跨回合全新对局 / 大厅等场景）。
	if GameState.shop_offers.is_empty() or GameState.shop_offers[0].is_empty():
		GameState.clear_shop()
	# else：保留 GameState.shop_offers，PrepScreen._ready 检测到非空就不会再摇店。
	if phase == NetworkService.ROOM_LOBBY:
		_show_team3v3_lobby()
		return
	if needs_replay:
		_begin_resume_replay(payload)
		return
	_show_prep()

# Keep a live battle (and its cursor) while an older server's room_state is
# waiting for the separately delivered authoritative battle identity.
func _begin_resume_identity_wait(payload: Dictionary) -> void:
	_resume_replay_generation += 1
	_resume_replay_pending = {"identity_payload": payload.duplicate(true)}
	_wait_for_resume_identity(_resume_replay_generation)


func _wait_for_resume_identity(generation: int) -> void:
	var deadline := Time.get_ticks_msec() + int(NetworkService.REPLAY_TIMEOUT_SEC * 1000.0)
	while generation == _resume_replay_generation and _resume_replay_pending.has("identity_payload"):
		if not NetworkService.team_active or NetworkService.state == NetworkService.SessionState.RECONNECTING:
			return
		var resolved := PlaybackRecovery.resolve_resume(_resume_replay_pending.identity_payload,
			NetworkService.latest_match_state)
		if not resolved.is_empty():
			_resume_replay_pending.clear()
			_on_resume_completed(resolved)
			return
		if Time.get_ticks_msec() >= deadline:
			_fail_resume_replay("replay_timeout")
			return
		if not is_inside_tree() or is_queued_for_deletion():
			return
		await get_tree().create_timer(0.1).timeout
		if not is_inside_tree() or is_queued_for_deletion():
			return
		if not is_inside_tree():
			return


# Cold recovery waits for a complete replay paired with its authoritative result.
# Establish this guard synchronously before the next match_state RPC can arrive.
func _begin_resume_replay(payload: Dictionary) -> void:
	_clear()
	_enter_match_flow()
	# 重连补看回放：仍在「对局中」→ 静音（9.28 反馈第 4 条）。
	_set_chat_sound_suppressed(true)
	_resume_replay_pending = {
		"battle_id": str(payload.get("battle_id", "")),
		"round": int(payload.get("battle_round", payload.get("round_id", GameState.round_index))),
	}
	var waiting := Label.new()
	waiting.text = tr("battle_preparing")
	waiting.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	waiting.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	waiting.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(waiting)
	_wait_for_resume_replay(_resume_replay_generation)


# A transfer failure cannot be presented as a successfully completed battle.
# Ignore a resend failure only when the live scene already owns that exact replay.
func _on_team_replay_failed(battle_id: String, reason: String) -> void:
	if not NetworkService.team_active or battle_id != NetworkService.current_battle_id:
		return
	if is_instance_valid(_battle) and _battle.is_inside_tree() and bool(_battle.call(
			"can_resume_playback", {"battle_id": battle_id, "battle_round": GameState.round_index})):
		return
	var awaiting_replay := not _resume_replay_pending.is_empty()
	awaiting_replay = awaiting_replay or (is_instance_valid(_battle) and _battle.is_inside_tree())
	awaiting_replay = awaiting_replay or (is_instance_valid(_prep) and _prep.has_method("is_committing_to_battle")
		and bool(_prep.call("is_committing_to_battle")))
	if awaiting_replay:
		_fail_resume_replay(reason)


func _fail_resume_replay(reason: String) -> void:
	_resume_replay_generation += 1
	_resume_replay_pending.clear()
	NetworkService.enter_recoverable_failure(reason)


func _wait_for_resume_replay(generation: int) -> void:
	var deadline := Time.get_ticks_msec() + int(NetworkService.REPLAY_TIMEOUT_SEC * 1000.0)
	while generation == _resume_replay_generation and not _resume_replay_pending.is_empty():
		if not NetworkService.team_active or NetworkService.state == NetworkService.SessionState.RECONNECTING:
			return
		var received_id_value: Variant = NetworkService.get("team_replay_battle_id")
		var received_id := str(received_id_value) if received_id_value is String else ""
		var round_id := int(_resume_replay_pending.get("round", -1))
		if _has_team_match_state(round_id) and PlaybackRecovery.ready(
				str(_resume_replay_pending.get("battle_id", "")), round_id, received_id,
				NetworkService.team_replay, NetworkService.latest_match_state):
			GameState.set_pending_battle_package({
				"mode": "team_replay", "round_index": round_id,
				"replay": NetworkService.team_replay,
			})
			GameState.round_index = round_id
			_resume_replay_pending.clear()
			_show_battle()
			return
		if Time.get_ticks_msec() >= deadline:
			_fail_resume_replay("replay_timeout")
			return
		if not is_inside_tree() or is_queued_for_deletion():
			return
		await get_tree().create_timer(0.1).timeout
		if not is_inside_tree() or is_queued_for_deletion():
			return
		if not is_inside_tree():
			return


func _team_run_state_is_fresh() -> bool:
	for cell in GameState.board_slots:
		if cell != null:
			return false
	for cell in GameState.bench_slots:
		if cell != null:
			return false
	return true

func _on_resume_failed(reason: String) -> void:
	if _short_code_resume_ignore_late_result:
		_short_code_resume_ignore_late_result = false
		return
	if not _short_code_resume_request_id.is_empty() \
			and AsyncActionController.is_current(_short_code_resume_request_id):
		var request_id := _short_code_resume_request_id
		AsyncActionController.fail(request_id, "SHORT_CODE_RESUME_FAILED", true)
		if OS.is_debug_build() and _short_code_resume_result_check_hook.is_valid():
			short_code_resume_result_check_requested.emit(request_id, false)
			return
	_hide_reconnect_overlay()
	GameState.team_mode = false
	_show_menu()
	if is_instance_valid(_menu) and _menu.has_method("show_room_error"):
		_menu.show_room_error(reason)
	if is_instance_valid(_menu) and _menu.has_method("show_connection_error"):
		_menu.show_connection_error(reason)

func _on_tutorial_skip() -> void:
	# 跳过整段教学：结束教学态，回到主菜单让玩家自己选普通/组队。
	if not TutorialMode.active:
		return
	# 先落账户状态、再删断点。写盘失败时保留断点，下次启动仍有恢复点，
	# 绝不出现「状态没存到、断点却先删了」的双重丢失。
	var persisted := PlayerProfile.set_onboarding_status(PlayerProfile.ONBOARDING_SKIPPED)
	TutorialMode.finish(persisted)
	_show_menu()

# 界面场景一律运行时 load，不用 preload。
#
# 原因是实测出来的：GDScript 的 preload() **不管写在哪里都在脚本加载时解析**，包括永远
# 不会执行的函数体内。所以这几行原本写成 preload 时，加载 Main.gd 会连带把 MainMenu /
# Settings / Pet / Codex / Team3v3Lobby / PrepScreen / BattleScreen 的整张依赖图全拉进来 ——
# 而首屏语言选择页一个都不需要。更要命的是这发生在**第一个 autoload ready 之前**，
# 任何 GDScript 侧的优化都够不着它。
#
# 实测（--headless，同参数只改这一处，各跑多次）：t0_trace_ready
#   改前 3159 / 3177 / 3206 ms   改后 1651 / 1653 / 1658 / 1659 ms
# 约省 1.5 秒，引擎启动降 48%。作为对照，一个不引用这些界面的小场景是 974/980 ms ——
# 也就是说改完之后 Main 自身的预加载成本从 ~2.2 秒降到 ~0.7 秒。
#
# 代价是成本转移而非消失：每个界面**第一次**打开会变慢。这是刻意的取舍 —— 那些都发生在
# 玩家操作之后、可以配加载态，而 preload 是无条件压在启动路径上。
#
# 换成 load() 会丢掉 preload 的编译期路径校验，所以这里把 null 变成一条指名道姓的错误，
# 而不是让调用方在 null 上 .instantiate() 崩掉。全仓的 res:// 引用另有
# tools/asset_manifest_check 守着。
func _load_screen(path: String) -> PackedScene:
	var scene := load(path) as PackedScene
	if scene == null:
		push_error("界面场景加载失败：%s" % path)
	return scene


func _instantiate_screen(path: String) -> Control:
	var scene := _load_screen(path)
	if scene == null:
		return null
	var instance := scene.instantiate()
	# A scene can load despite a failed root script. Reject an empty Control so
	# the caller can return to its existing fallback instead of showing a blank page.
	var script: Script = instance.get_script() if instance != null else null
	if not instance is Control or script == null or not script.can_instantiate():
		if instance != null:
			instance.free()
		push_error("界面脚本加载失败：%s" % path)
		return null
	return instance as Control


# 对局类界面（备战、战斗、结算、3v3 大厅、自测）在 _clear() 之后调一次。
# 标上之后「掉线回启动页」不会碰它 —— 对局有战斗服务器自己的断线重连。
func _enter_match_flow() -> void:
	_in_match_flow = true


# 「新消息提示音是否该静音」（9.28 反馈第 4 条）。用户口径：
# **大厅、房间收到信息会即时响；对局（备战→战斗→结算）不响。**
# 所以这里**不含** 3v3 大厅 —— 它是「房间」，里面收到新消息照响。
# 清在 _clear() 里，任何菜单界面都会自动恢复响铃。
func _set_chat_sound_suppressed(suppressed: bool) -> void:
	ChatService.in_match = suppressed


func _process(delta: float) -> void:
	_watch_account_link(delta)


# 连不上账号服务器超过耐心值就回启动页。规则与例外见文件顶部那段。
func _watch_account_link(delta: float) -> void:
	# 被封：不等耐心值、也不管在不在对局里，直接下线回启动页显示原因（backend/app/bans.py，
	# 文件顶部那段）。放在 _should_watch_account_link 前面 —— 那道会放过对局中、教学中的人。
	# 教学例外：它是本地流程、不连任何服务器，教学状态也没有「中途被拉走」的收尾 —— 教完回主菜单时再回。
	if AccountManager.is_banned() and AccountConfig.auto_login_enabled() and not _returning_to_login \
			and not TutorialMode.active:
		if NetworkService.team_active:
			# 走玩家主动离开那条路：已开打的局保留座位、由战斗服务器交给 AI，不毁掉其他人的对局。
			NetworkService.request_user_leave()
		_return_to_login("账号被封")
		return
	if not _should_watch_account_link():
		_account_offline_sec = 0.0
		return
	if RealtimeService.is_online():
		_account_offline_sec = 0.0
		return
	_account_offline_sec += delta
	if _account_offline_sec >= AccountConfig.CONNECT_PATIENCE_SEC:
		_return_to_login()


func _should_watch_account_link() -> bool:
	# 开发时用 --no-account 跑：实时连接根本不会起，盯着它只会把人无限送回启动页。
	# 与 Bootstrap._entry_gate_required 同一个判据。
	if not AccountConfig.auto_login_enabled():
		return false
	# Provider login intentionally pauses the old socket; its HTTP timeout exceeds this watchdog.
	if AccountManager.is_switching_account():
		return false
	if _returning_to_login or _in_match_flow:
		return false
	if NetworkService.team_active or TutorialMode.active:
		return false
	# 被顶号不归这里管，见文件顶部。
	if RealtimeService.is_kicked():
		return false
	return true


func _return_to_login(reason := "") -> void:
	if _returning_to_login:
		return
	_returning_to_login = true
	if reason.is_empty():
		reason = "账号服务器连不上已超过 %.0f 秒" % AccountConfig.CONNECT_PATIENCE_SEC
	push_warning("[MAIN] %s，回启动页" % reason)
	# 启动页会重新 start()（它在连着时是空操作），并按现有流程显示
	# 「连接中 / 连不上 / 维护中」。这里不 stop()：留着自动重连，
	# 服务器一回来启动页就能直接放行，玩家不用多等一轮。
	_clear()
	get_tree().change_scene_to_file(BOOTSTRAP_SCENE)


func _clear() -> void:
	if _matched_connect_active:
		_matched_connect_active = false
		_matched_connect_generation += 1
		_disconnect_matched_handlers()
	ClientFrameBudget.apply(false)
	_resume_replay_generation += 1
	_resume_replay_pending.clear()
	_battle_settlement_generation += 1
	# 先清路由：下一页要么自己设一个，要么就该没有。留着上一页的会让返回键
	# 把玩家送回一个已经不在树上的界面。
	_page_back_route = Callable()
	# 同理：下一页是不是对局，由它自己说（_enter_match_flow）。默认不是 ——
	# 这样新加的菜单界面不用记得做任何事，就自动受「掉线回启动页」保护。
	_in_match_flow = false
	# 同理：下一页是不是房间大厅，也由它自己说（第 6 条 j）。默认不是 ——
	# 漏了这一步的后果是「房间里再也弹不出邀请气泡」，而不报错。
	_in_room_lobby = false
	# 回到非对局界面 → 新消息提示音恢复（9.28 反馈第 4 条）。见 _set_chat_sound_suppressed。
	ChatService.in_match = false
	# Menu-owned async work must stop before its controls leave the tree. This also
	# makes a later public-token response stale instead of painting the next screen.
	if _menu != null and is_instance_valid(_menu):
		AsyncActionController.clear_for_owner(_menu, "menu_replaced")
	for child in get_children():
		remove_child(child)
		child.queue_free()

func _show_language_select() -> void:
	_clear()
	var bg := ColorRect.new()
	bg.color = Color(0.05, 0.06, 0.075)
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(bg)
	bg.z_index = -10

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(center)

	var panel := VBoxContainer.new()
	panel.custom_minimum_size = Vector2(420, 0)
	panel.add_theme_constant_override("separation", 18)
	center.add_child(panel)

	var title := Label.new()
	title.text = "Select Language / 选择语言"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 28)
	title.add_theme_color_override("font_color", Color(0.96, 0.94, 0.82))
	panel.add_child(title)

	var row := HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_theme_constant_override("separation", 16)
	panel.add_child(row)

	var zh_btn := Button.new()
	zh_btn.text = "中文"
	zh_btn.custom_minimum_size = Vector2(150, 54)
	zh_btn.pressed.connect(_select_language.bind("zh"))
	row.add_child(zh_btn)

	var en_btn := Button.new()
	en_btn.text = "English"
	en_btn.custom_minimum_size = Vector2(150, 54)
	en_btn.pressed.connect(_select_language.bind("en"))
	row.add_child(en_btn)

	# Deferred by one frame on purpose: the buttons exist now, but T3 is meant to be
	# "the player could have pressed one", which is only true once this frame has
	# been laid out and drawn.
	StartupTrace.mark_input_ready.call_deferred("language_select")


func _nickname_setup_pending() -> bool:
	return AccountManager.is_logged_in() and PlayerProfile.pending_nickname_setup_account == AccountManager.player_id


func _show_nickname_setup() -> void:
	_clear()
	var screen := NicknameSetupScreen.new()
	screen.nickname_saved.connect(_finish_nickname_setup)
	add_child(screen)
	StartupTrace.mark_input_ready.call_deferred("nickname_setup")


func _finish_nickname_setup() -> void:
	PlayerProfile.pending_nickname_setup_account = ""
	PlayerProfile.save_profile()
	_show_menu()


func _route_startup() -> void:
	if _nickname_setup_pending():
		if not PlayerProfile.language_selected:
			_show_language_select()
			return
		if AccountManager.player_name.is_empty() or AccountManager.player_name == NicknameSetupScreen.DEFAULT_NICKNAME:
			_show_nickname_setup()
			return
		_finish_nickname_setup()
		return
	match PlayerProfile.startup_route():
		PlayerProfile.STARTUP_MENU:
			if TutorialMode.checkpoint_is_done():
				TutorialMode.clear_checkpoint()
			_show_menu()
		PlayerProfile.STARTUP_TUTORIAL:
			if TutorialMode.has_checkpoint():
				if TutorialMode.checkpoint_is_done() and TutorialMode.restore_checkpoint():
					NetworkService.latest_match_state = {}
					_show_game_over()
					_complete_tutorial_reward()
				else:
					_enter_tutorial_from_startup()
			else:
				_show_menu()
		_:
			_show_language_select()


func _enter_tutorial_from_startup() -> void:
	if _startup_transition_running:
		return
	_startup_transition_running = true
	_startup_transition_committing = false
	_startup_transition_serial += 1
	var serial := _startup_transition_serial
	_startup_loading_overlay = StartupLoadingOverlay.new()
	_startup_loading_overlay.configure({
		"request_id": STARTUP_LOADING_MODAL_ID,
		"title": _startup_text("准备新手教程", "Preparing tutorial"),
		"stage_key": "resources",
		"stage_text": _startup_text("载入棋盘与当前棋子", "Loading board and current pieces"),
		"cancellable": true,
		"cancel_text": _startup_text("返回语言选择", "Back to language selection"),
	})
	_startup_loading_overlay.retry_requested.connect(_retry_startup_preparation)
	_startup_loading_overlay.cancel_requested.connect(_cancel_startup_preparation)
	ModalStack.push(_startup_loading_overlay, {
		"id": STARTUP_LOADING_MODAL_ID, "owner": self, "priority": 80,
		"dismiss_on_backdrop": false,
	})
	# Acknowledge the tap before profile/checkpoint I/O or any resource work.
	await _await_startup_frame()
	if serial != _startup_transition_serial:
		return
	StartupTrace.mark("tutorial_loading_visible")
	# Tutorials remain local even when an unfinished team session survives.
	if NetworkService.team_active:
		NetworkService.disconnect_session()
		if NetworkService.team_active:
			NetworkService.reset()
	# 10.16 bug 第 1 条（Bug ②，第 4 层兜底）：联机残留**无条件**清。
	#
	# 上面那个 reset() 是有条件的（只在 team_active 仍为真时才补），而 latest_match_state
	# 恰恰只在 reset() 里被清 —— 于是下面这几条退房路都会把它留下：
	#   * _rpc_team_room_closed()（NetworkService.gd:7624）只把 team_active 置假；
	#   * _on_server_disconnected() 无 token（:7559）同样只置假；
	#   * request_user_leave() 的 match_started 分支要 _manual_exit_notice_available()
	#     为真才 reset（状态不在 [JOINING, READY] 或 peer 已关 ⇒ 永不 reset）。
	# 残留的 latest_match_state 会被教程收口当成结算包读：_show_game_over() 取它的
	# final_settlement，can_show_details 又因 kind 非空放行 ⇒ 教程通关弹出详情面板，
	# 里面装的是**上一场联机**的数据（截图里的 "Result: Draw" + 两个 Main Menu）。
	# 这条路径就是「重新体验教学」：主菜单 → 设置 → 重新体验教学，而玩家刚打完联机
	# 回来时 team_active 往往已经是假的了，上面的条件分支正好不执行。
	#
	# 只清这三个字段、不无条件调 reset()：它们正是 _show_game_over() 会读的全部联机态
	# （final_settlement 来源、match_state 判据、_battle 失效时的 replay 兜底），
	# 而 reset() 还会顺手丢掉 session_token 与会话状态 —— 那属于会话生命周期，
	# 不该由「进教程」这个动作代劳。
	NetworkService.latest_match_state = {}
	NetworkService.team_replay = {}
	NetworkService.team_replay_rival = {}
	if not TutorialMode.active:
		PlayerProfile.begin_tutorial()
		if not (TutorialMode.has_checkpoint() and TutorialMode.restore_checkpoint()):
			TutorialMode.start()
	var loader := StartupResourceLoader.new()
	_startup_loader = loader
	var paths: Array = [PREP_STARTUP_PATH]
	paths.append_array(PrepStartupAssets.paths())
	var loaded := await loader.load_paths(get_tree(), paths,
		_on_startup_resource_progress.bind(serial))
	if not is_inside_tree() or serial != _startup_transition_serial:
		return
	if not loaded:
		push_error("Tutorial resource loading failed: %s" % str(loader.failed_paths))
		_startup_loading_overlay.set_failed("PREP-RESOURCE-LOAD",
			_startup_text("部分资源未能载入，请重试。", "Some resources could not be loaded. Please retry."), true,
			_startup_text("载入失败", "Loading failed"),
			_startup_text("返回语言选择", "Back to language selection"))
		_startup_transition_running = false
		return
	var scene := loader.resources.get(PREP_STARTUP_PATH) as PackedScene
	if scene == null:
		_startup_loading_overlay.set_failed("PREP-SCENE-TYPE",
			_startup_text("棋盘资源无法打开，请重试。", "The board could not be opened. Please retry."), true,
			_startup_text("载入失败", "Loading failed"),
			_startup_text("返回语言选择", "Back to language selection"))
		_startup_transition_running = false
		return
	_startup_loader = null
	# Keep only current models and their actions/materials beyond this loader's
	# lifetime. The shop presents portraits; its 3D models are needed on purchase.
	for path in loader.resources:
		if str(path).begins_with("res://assets/models/"):
			BattleAssetService.retain_ready_resource(str(path), loader.resources[path],
				BattleAssetService.OWNER_PLAYER)
	StartupTrace.mark("tutorial_resources_ready", {"resources": loader.resources.size()})
	# Construction touches the scene tree; cancellation is only offered during
	# background I/O, then disabled for this short, frame-sliced commit.
	_startup_transition_committing = true
	_startup_loading_overlay.set_cancel_policy(false,
		_startup_text("正在完成棋盘布置", "Finishing the board"))
	_startup_loading_overlay.set_stage("build", _startup_text("布置棋盘", "Setting up the board"), "")
	await get_tree().process_frame
	_clear()
	_prep = scene.instantiate() as Control
	_prep.startup_staged = true
	_prep.battle_requested.connect(_on_battle_requested)
	_prep.leave_match_requested.connect(request_exit_match.bind(""))
	add_child(_prep)
	await _prep.startup_ready
	await _await_startup_frame()
	StartupTrace.mark("tutorial_first_frame_ready")
	ModalStack.pop(STARTUP_LOADING_MODAL_ID, ModalStack.REASON_PROGRAMMATIC)
	_startup_loading_overlay = null
	_startup_transition_running = false
	_startup_transition_committing = false
	SaveManager.save_run()


func _await_startup_frame() -> void:
	if DisplayServer.get_name() == "headless":
		await get_tree().process_frame
	else:
		await RenderingServer.frame_post_draw


func _on_startup_resource_progress(done: int, total: int, serial: int) -> void:
	if serial == _startup_transition_serial and is_instance_valid(_startup_loading_overlay):
		# The wrapper's action list is discovered as it loads, so use truthful
		# counts without a percentage that could go backwards as the total grows.
		_startup_loading_overlay.set_progress(-1.0, "%d / %d" % [done, total])


func _cancel_startup_preparation(_request_id: String) -> void:
	if _startup_transition_committing:
		return
	_startup_transition_serial += 1
	if _startup_loader != null:
		_startup_loader.cancel()
		_startup_loader = null
	_startup_transition_running = false
	ModalStack.pop(STARTUP_LOADING_MODAL_ID, ModalStack.REASON_PROGRAMMATIC)
	_startup_loading_overlay = null
	TutorialMode.finish(false)
	_show_tutorial_lobby() if PlayerProfile.startup_route() == PlayerProfile.STARTUP_TUTORIAL else _show_language_select()


func _retry_startup_preparation(_request_id: String) -> void:
	if _startup_transition_running:
		return
	ModalStack.pop(STARTUP_LOADING_MODAL_ID, ModalStack.REASON_PROGRAMMATIC)
	_startup_loading_overlay = null
	_enter_tutorial_from_startup()


func _startup_text(zh: String, en: String) -> String:
	return en if LocaleManager.get_locale().begins_with("en") else zh


func _select_language(locale: String) -> void:
	if _startup_transition_running:
		return
	var nickname_pending := _nickname_setup_pending()
	if not PlayerProfile.select_language(locale) and nickname_pending:
		PlayerProfile.language_selected = false
		DialogService.info({"owner": self,
			"body": _startup_text("无法保存语言设置，请重试。", "Could not save your language. Try again.")})
		return
	StartupTrace.mark_first_action("select_language", locale)
	if nickname_pending:
		_route_startup()
	else:
		_show_menu()


# --- V2 P1-08 / V3 P0-09：返回键与 ui_cancel ---------------------------------
#
# 优先级：最上层 modal → 当前页面自己的面板 → 二次确认退出。**不直接退桌面。**
#
# V3 P0-09：桌面 Esc（ui_cancel）与 Android Back 走**同一个**处理函数。
# 分成两套实现是这类需求最常见的坏法：两边会各自漂移，而 QA 通常只在一个
# 平台上点得到。所以这里只接输入、不复制逻辑。
#
# 全局 ScreenRouter 与 pending 动作询问那一套仍归后续批次。
#
# 优先级：最上层 modal → 当前页面自己的面板 → 二次确认退出。**不直接退桌面。**
# 全局 ScreenRouter 与 pending 动作询问那一套属于 V3 P0-09，本批不做。
func _notification(what: int) -> void:
	match what:
		NOTIFICATION_WM_GO_BACK_REQUEST:
			_on_back_requested()
		NOTIFICATION_APPLICATION_PAUSED:
			# 切后台：教程断点必须落盘。主存档由 SaveManager 自己的 _notification 负责。
			if TutorialMode.active:
				TutorialMode.save_checkpoint(true)
		NOTIFICATION_APPLICATION_RESUMED:
			# 回到前台（包括 Google 付款页关掉之后）：付了钱还没处理完的付款交给服务器。
			AccountManager.recover_purchases()


# 用 _unhandled_input 而不是 _input：LineEdit 这类控件要先有机会吃掉自己的
# Esc（取消编辑、关下拉），只有没人认领的才升级成「返回」。
func _unhandled_input(event: InputEvent) -> void:
	if not event.is_action_pressed("ui_cancel"):
		return
	get_viewport().set_input_as_handled()
	_on_back_requested()


func _on_back_requested() -> void:
	# Back/Esc must follow the loading screen's cancel policy. Popping this
	# modal generically frees the UI while its resource coroutine still uses it.
	if ModalStack.top_id() == STARTUP_LOADING_MODAL_ID:
		if not _startup_transition_committing:
			_cancel_startup_preparation(STARTUP_LOADING_MODAL_ID)
		return
	# 1. 最上层 modal（重连提示、宝藏三选一、佣兵层、确认框都在这里）
	if ModalStack.handle_back_request():
		return
	# 1.5 钻石宝库（不在 ModalStack 里，见 _diamond_store 的注释）
	if _diamond_store != null and is_instance_valid(_diamond_store):
		_diamond_store.queue_free()
		_diamond_store = null
		return
	# 2. 当前页面自己的面板（备战页的商店 / 佣兵 / 组队检阅台）
	if _prep != null and is_instance_valid(_prep) and _prep is PrepScreenScript:
		if (_prep as PrepScreenScript).handle_back_request():
			return
	# 3. 当前页面的返回出口（设置 / 宠物 / 图鉴 / 组队大厅 / 自测 → 上一层）
	#    走的是页面返回按钮同一个回调，不另写一套导航。
	if _page_back_route.is_valid():
		var route := _page_back_route
		# 先清再调：路由函数自己会 _clear()，但先清掉能保证即使某个路由
		# 将来不走 _clear() 也不会连按两次退两层。
		_page_back_route = Callable()
		route.call()
		return
	# 4. 退出前先把教程断点钉住，玩家回来还在同一步
	if TutorialMode.active:
		TutorialMode.save_checkpoint(true)
	var now := Time.get_ticks_msec() / 1000.0
	if now < _back_exit_armed_until:
		_back_exit_armed_until = 0.0
		get_tree().quit()
		return
	_back_exit_armed_until = now + BACK_EXIT_CONFIRM_WINDOW_SEC
	_show_back_exit_hint()


func _show_back_exit_hint() -> void:
	var existing := get_node_or_null("BackExitHint")
	if existing != null:
		existing.queue_free()
	# 必须自带 CanvasLayer。第一版把 Label 直接挂在 Main 上，真机实测被备战页的
	# 商店按钮压住，只露出「再按一次」半截字 —— 提示本身没被看见，等于没提示。
	var layer := CanvasLayer.new()
	layer.name = "BackExitHint"
	layer.layer = BACK_EXIT_HINT_LAYER
	var panel := PanelContainer.new()
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.04, 0.04, 0.06, 0.88)
	style.set_corner_radius_all(10)
	style.set_content_margin_all(14)
	style.content_margin_left = 26.0
	style.content_margin_right = 26.0
	panel.add_theme_stylebox_override("panel", style)
	# 底板贴着底边居中。水面和地形都可能在下面，所以靠底板保对比度，
	# 不靠描边 —— 描边在浅色水面上一样糊。
	panel.anchor_left = 0.5
	panel.anchor_right = 0.5
	panel.anchor_top = 1.0
	panel.anchor_bottom = 1.0
	panel.grow_horizontal = Control.GROW_DIRECTION_BOTH
	panel.grow_vertical = Control.GROW_DIRECTION_BEGIN
	panel.offset_bottom = -BACK_EXIT_HINT_BOTTOM_MARGIN
	var hint := Label.new()
	hint.text = "再按一次返回键退出" if not LocaleManager.get_locale().begins_with("en") else "Press back again to exit"
	hint.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hint.add_theme_font_size_override("font_size", 22)
	hint.add_theme_color_override("font_color", Color(0.98, 0.96, 0.86))
	panel.add_child(hint)
	layer.add_child(panel)
	add_child(layer)
	# 计时器挂在提示自己身上：页面切换把提示删掉时计时器一起消失，
	# 回调不会落到已释放的节点上。
	var timer := Timer.new()
	timer.one_shot = true
	timer.wait_time = BACK_EXIT_CONFIRM_WINDOW_SEC
	layer.add_child(timer)
	timer.timeout.connect(layer.queue_free)
	timer.start()

func _show_menu() -> void:
	# 首次启动：进主菜单前强制选择初始宠物（三选一，选完才放行）。
	#
	# 🔴 **必须先 pets_loaded。** 归属上云之后，没拉到服务端答复时 owned_pets 是空的 ——
	# 只看 needs_starter_pick 的话，弱网下老玩家会被要求重选一遍三选一。
	# 拉到之后如果确实要选，由 _on_pets_changed 补一次。
	if PlayerProfile.startup_route() == PlayerProfile.STARTUP_MENU \
			and PlayerProfile.pets_loaded and PlayerProfile.needs_starter_pick \
			and PlayerProfile.tutorial_followup_step.is_empty():
		_show_starter_pet_gate()
		return
	_clear()
	# 重连改为手动：主菜单的"游戏重连"按钮（有本地凭证才显示）才连回上一场，
	# 不再一进菜单就偷偷自动连（那会把玩家拽进夹生半状态、按不动开始）。
	_menu = _instantiate_screen("res://scenes/menu/MainMenu.tscn")
	_menu.pending_match_reconnect_requested.connect(_on_pending_match_reconnect)
	_menu.team_host_requested.connect(_on_team_host_requested)
	_menu.team_join_requested.connect(_on_team_join_requested)
	# 开局入口先过体验到期提醒（_gate_trials）：到期后第一次开局前弹一次。
	_menu.team_room_create_requested.connect(func() -> void: _gate_trials(_on_team_room_create_requested))
	_menu.team_room_join_requested.connect(func(room_id: int) -> void:
		_gate_trials(_on_team_room_join_requested.bind(room_id)))
	_menu.team_room_spectate_requested.connect(_on_team_room_spectate_requested)
	_menu.team_room_list_requested.connect(_on_team_room_list_requested)
	_menu.public_token_generate_requested.connect(_on_public_token_generate_requested)
	_menu.public_token_resume_requested.connect(_on_public_token_resume_requested)
	if not _menu.team_offline_requested.is_connected(_on_team_offline_requested):
		_menu.team_offline_requested.connect(_on_team_offline_requested)
	if not _menu.team_reconnect_requested.is_connected(_on_team_reconnect_requested):
		_menu.team_reconnect_requested.connect(_on_team_reconnect_requested)
	_menu.settings_requested.connect(_show_settings)
	_menu.casual_requested.connect(func() -> void: _gate_trials(_show_casual_queue))
	_menu.ranked_requested.connect(func() -> void: _gate_trials(_show_ranked_queue))
	_menu.prep_requested.connect(_show_pet_screen)
	_menu.codex_requested.connect(_show_codex_screen)
	_menu.profile_requested.connect(_show_profile_screen)
	_menu.friends_requested.connect(_show_friends_screen)
	_menu.chat_requested.connect(_show_chat_screen)
	_menu.announcements_requested.connect(_show_announcements_from_menu)
	_menu.shop_requested.connect(_show_shop_screen)
	_menu.bag_requested.connect(_show_bag_screen)
	_menu.mail_requested.connect(_show_mail_screen)
	_menu.season_pass_requested.connect(_show_season_pass_screen)
	_menu.diamond_shop_requested.connect(_show_diamond_store)
	# 付了钱还没处理完的付款交给服务器（docs/充值系统设计.md 第六节）。每次进主菜单都看一眼：
	# 只查本机的 Google 付款记录，没有就什么都不发。不做进门条件。
	AccountManager.recover_purchases()
	add_child(_menu)
	_show_kicked_notice_if_pending()
	if PlayerProfile.tutorial_reward_pending:
		_retry_pending_tutorial_reward()
	if PlayerProfile.startup_route() == PlayerProfile.STARTUP_TUTORIAL \
			and not TutorialMode.has_checkpoint():
		var guide := TutorialEntryGuide.new() as Control
		guide.call("configure", _menu.call("tutorial_casual_target"), "menu")
		guide.z_index = 1000
		_menu.add_child(guide)
		return
	match PlayerProfile.tutorial_followup_step:
		"avatar":
			_attach_tutorial_followup_guide(_menu,
				_menu.call("tutorial_profile_target"), "reward_avatar")
			return
		"reward":
			_show_profile_screen.call_deferred()
			return
		"prep", "pet", "race":
			_attach_tutorial_followup_guide(_menu,
				_menu.call("tutorial_prep_target"), "reward_prep")
			return
		"casual":
			# 10.19 教程反馈第 5 条：种族页看完点返回就结束教学引导。
			# 这里只在「看过种族页后被杀进程」这类残留里走到 —— 清掉进度，
			# 回普通大厅，不再弹「点休闲」的提示与休闲按钮高亮。
			PlayerProfile.set_tutorial_followup_step("")
	# 对局中被顶号时挂着的提示，回到主菜单这一刻才弹（设计文档第五节）。
	# 公告：回主菜单时顺手刷新（有节流），有该弹的登录弹窗就弹（docs/公告系统设计.md）。
	AnnouncementService.refresh()
	_queue_announcement_popup()
	# 邮箱：回主菜单时顺手刷新（有节流），红点靠它（docs/邮件系统设计.md）。
	MailService.refresh()

# 手动重连：读本地凭证连回上一场，弹重连遮罩，成功落回备战/结果，失败清凭证回菜单。
#
# V3 P0-05 之前这里是 Main 里唯一没走 AsyncActionController 的联网动作。三个后果：
#   1. 按下到 NetworkService 报 RECONNECTING 之间没有任何反馈
#   2. 连点会重复调 begin_resume_from_disk()，每次都重置传输
#   3. 凭证不全时直接 return —— 而按钮的显隐判据是 `load_reconnect().is_empty()`，
#      一条只剩 port 字段的记录会让按钮可见但点了没反应
#
# 第 3 条现在按「先受理再失败」处理，而不是静默返回：玩家看得到原因，
# breadcrumb 里也留得下 action_failed，而不是一片空白。
func _on_team_reconnect_requested() -> void:
	AsyncActionController.record_input_received(
		MANUAL_RECONNECT_ACTION, MANUAL_RECONNECT_CONTROL_ID)
	var owner: Object = _menu if _menu != null and is_instance_valid(_menu) else self
	var request_id := AsyncActionController.begin(MANUAL_RECONNECT_ACTION, {
		"owner": owner,
		"control_id": MANUAL_RECONNECT_CONTROL_ID,
		"timeout_msec": MANUAL_RECONNECT_TIMEOUT_MSEC,
		"cancellable": true,
		"stage": "connect",
	})
	if request_id.is_empty():
		return
	# 连点：begin() 已经记了 action_rejected(duplicate_pending) 并把原 id 还回来。
	if request_id == _manual_reconnect_request_id and AsyncActionController.is_current(request_id):
		return
	_manual_reconnect_request_id = request_id
	_manual_reconnect_saw_flight = false
	# 新的手动恢复明确取代任何旧的组队请求；begin_resume_from_disk() 会重置传输，
	# 因此旧请求的迟到保护也不能误吞这次手动恢复的结果。
	_supersede_other_team_action(MANUAL_RECONNECT_ACTION)
	_short_code_resume_request_id = ""
	_short_code_resume_ignore_late_result = false

	var rc := SaveManager.load_resumable_reconnect()
	var rc_token := str(rc.get("token", ""))
	var rc_address := str(rc.get("address", ""))
	if rc_token.is_empty() or rc_address.is_empty():
		# 不可重试：再点一次读到的还是同一条残缺记录。
		AsyncActionController.fail(request_id, "RECONNECT_NO_CREDENTIAL", false)
		_manual_reconnect_request_id = ""
		if is_instance_valid(_menu):
			_menu.show_connection_error(_menu_reconnect_missing_text())
		return

	AsyncActionController.mark_pending(request_id)
	if is_instance_valid(_menu):
		_menu.show_connecting()
	if not NetworkService.session_changed.is_connected(_on_manual_reconnect_session_changed):
		NetworkService.session_changed.connect(_on_manual_reconnect_session_changed)
	if _manual_reconnect_request_check_hook.is_valid():
		_manual_reconnect_request_check_hook.call(request_id)
	GameState.team_mode = true
	# 端口必须用存下来的那个：座位 token 是进程内的，多进程下连错端口 = 凭证失效。
	# 老存档没有 port 字段，退化为默认端口（等价于单进程时的旧行为）。
	NetworkService.begin_resume_from_disk(rc_token, rc_address, int(rc.get("port", NetworkService.DEFAULT_PORT)))


func _menu_reconnect_missing_text() -> String:
	if LocaleManager.get_locale().begins_with("en"):
		return "Reconnect record is incomplete — start a new game instead."
	return "重连凭证不完整，请重新开始一局"


# 结算沿用 NetworkService 的会话状态，不另设超时判断 —— AsyncActionController
# 自己的 deadline 会兜底，两套超时会互相打架。
func _on_manual_reconnect_session_changed() -> void:
	var request_id := _manual_reconnect_request_id
	if request_id.is_empty() or not AsyncActionController.is_current(request_id):
		_disconnect_manual_reconnect_session_handler()
		return
	match NetworkService.state:
		NetworkService.SessionState.RECONNECTING, NetworkService.SessionState.JOINING:
			_manual_reconnect_saw_flight = true
		NetworkService.SessionState.READY:
			_disconnect_manual_reconnect_session_handler()
			AsyncActionController.succeed(request_id)
			_manual_reconnect_request_id = ""
		NetworkService.SessionState.FAILED:
			_disconnect_manual_reconnect_session_handler()
			AsyncActionController.fail(request_id, "RECONNECT_SESSION_FAILED", true)
			_manual_reconnect_request_id = ""
		NetworkService.SessionState.OFFLINE:
			# 只有在途过才算掉线。派发之前的 OFFLINE 是 reset() 的噪声，不是结论。
			if not _manual_reconnect_saw_flight:
				return
			_disconnect_manual_reconnect_session_handler()
			AsyncActionController.fail(request_id, "RECONNECT_SESSION_FAILED", true)
			_manual_reconnect_request_id = ""


func _disconnect_manual_reconnect_session_handler() -> void:
	if NetworkService.session_changed.is_connected(_on_manual_reconnect_session_changed):
		NetworkService.session_changed.disconnect(_on_manual_reconnect_session_changed)


func manual_reconnect_request_id_for_check() -> String:
	return _manual_reconnect_request_id if OS.is_debug_build() else ""


# 与其余五个受控动作同形的 debug 接缝：release 构建拒绝安装。
func set_manual_reconnect_request_check_hook(hook: Callable) -> bool:
	if not OS.is_debug_build():
		return false
	_manual_reconnect_request_check_hook = hook
	return true

func _on_team_offline_requested() -> void:
	# 纯离线自测：断开任何联机会话，team_active 保持 false，进大厅走本地槽位。
	# 开始后 BattleScreen 的 `not team_active` 分支会本地算回放，无需服务器。
	NetworkService.disconnect_session()
	# ★★ 10.11 第 7 条：记下「这是本地自测」——只有它允许设定里的「退出对局」
	# **直接退出、直接结束对局**（联网对局要先弹判负/扣分确认框）。
	# 必须放在 disconnect_session() **之后**：那一次收尾会走 reset()，先置会被它清掉。
	NetworkService.offline_selftest = true
	_show_team3v3_lobby()

func _show_settings() -> void:
	_clear()
	var settings := _instantiate_screen("res://scenes/menu/SettingsScreen.tscn")
	settings.back_requested.connect(_show_menu)
	settings.replay_tutorial_requested.connect(_on_replay_tutorial_requested)
	_page_back_route = _show_menu
	add_child(settings)


func _on_replay_tutorial_requested() -> void:
	if not PlayerProfile.begin_tutorial():
		DialogService.info({"title": _startup_text("新手教学", "Tutorial"), "body": _startup_text("暂时无法保存教学进度，请重试。", "Could not save your tutorial progress. Please try again.")})
		return
	TutorialMode.clear_checkpoint()
	_show_menu()

# 备战界面（暂时只有宠物系统）。从主菜单「备战」按钮进入，返回回主菜单。
func _show_pet_screen() -> void:
	_clear()
	var pet_screen := _instantiate_screen("res://scenes/menu/PetScreen.tscn")
	pet_screen.back_requested.connect(_on_pet_back)
	# 未解锁的棋盘皮肤直接打开对应活动。
	pet_screen.skin_acquisition_requested.connect(_show_skin_acquisition)
	# 种族页点了没解锁的种族 -> 商城棋子页那一族。
	pet_screen.unit_shop_requested.connect(_show_shop_units)
	# 真机返回键也要走同一套收口：否则系统返回会把 "casual" 的引导又弹回来。
	_page_back_route = _on_pet_back
	add_child(pet_screen)
	if PlayerProfile.tutorial_followup_step in ["prep", "pet", "race"]:
		_show_tutorial_prep_guide(pet_screen)


# 10.19 教程反馈第 5 条：种族页点「返回」= 教学引导到此结束。
# 原来回 _show_menu 时 followup 还是 "casual"，于是又弹「点休闲」的提示 + 休闲按钮高亮；
# 现在清掉引导进度，回大厅就是普通大厅（返回键与系统返回都走这里）。
func _on_pet_back() -> void:
	if PlayerProfile.tutorial_followup_step in ["pet", "race", "casual"]:
		PlayerProfile.set_tutorial_followup_step("")
		_tutorial_followup_guide = null
	_show_menu()


func _show_tutorial_prep_guide(pet_screen: Control) -> void:
	if not PlayerProfile.pets_loaded:
		await PlayerProfile.pets_changed
	if not is_instance_valid(pet_screen) or not pet_screen.is_inside_tree():
		return
	if PlayerProfile.needs_starter_pick:
		PlayerProfile.set_tutorial_followup_step("pet")
		_attach_tutorial_followup_guide(pet_screen,
			pet_screen.call("tutorial_pet_target"), "starter_pet")
		pet_screen.connect("starter_picked", _on_tutorial_starter_picked.bind(pet_screen),
			CONNECT_ONE_SHOT)
	else:
		_on_tutorial_starter_picked(pet_screen)


func _on_tutorial_starter_picked(pet_screen: Control) -> void:
	if not is_instance_valid(pet_screen) or not pet_screen.is_inside_tree():
		return
	PlayerProfile.set_tutorial_followup_step("race")
	var race_tab := pet_screen.call("tutorial_race_tab_target") as Button
	_attach_tutorial_followup_guide(pet_screen, race_tab, "race_tab")
	if race_tab != null:
		race_tab.pressed.connect(_on_tutorial_races_opened.bind(pet_screen), CONNECT_ONE_SHOT)


func _on_tutorial_races_opened(pet_screen: Control) -> void:
	if not is_instance_valid(pet_screen) or not pet_screen.is_inside_tree():
		return
	if not bool(pet_screen.call("tutorial_unit_ownership_ready")):
		await pet_screen.unit_ownership_loaded
	if not is_instance_valid(pet_screen) or not pet_screen.is_inside_tree():
		return
	# 10.19 教程反馈第 5 条：
	#   ① 种族页在教学模式下只留「返回」可点（PetScreen.tutorial_lock_page_input，
	#      只在教程里生效）；返回键本身成为引导目标 = 高亮；
	#   ② 点返回即结束教学引导（见 _on_pet_back），不再弹「点休闲」的提示和高亮。
	PlayerProfile.set_tutorial_followup_step("casual")
	pet_screen.call("tutorial_lock_page_input", true)
	var back_btn: Control = null
	if pet_screen.has_method("tutorial_back_target"):
		back_btn = pet_screen.call("tutorial_back_target") as Control
	_attach_tutorial_followup_guide(pet_screen, back_btn, "god_progress")
	# 神族 1/8 的进度还在，让「返回」和那张卡一起露出来，玩家看得到要看的数。
	var god := pet_screen.call("tutorial_god_target") as Control
	if god != null and is_instance_valid(_tutorial_followup_guide):
		# 11.22 返回键挪到了左上角：跟神族卡合并成一个洞会从左上角一路亮到卡片，
		# 改成单独第二个洞（同成长之路「返回 + 已获得的奖励」）。
		_tutorial_followup_guide.call("set_second_focus", god)


# 商城棋子页集齐一族后点「去备战」：打开备战页的种族页签、看那一族。
func _show_pet_screen_races(race: String) -> void:
	_show_pet_screen()
	var screen := _newest_screen_with("show_races")
	if screen != null:
		screen.show_races(race)


# 备战页点「去获取」：直接打开皮肤活动。冰雪 = 七日登录（「新闻 / 活动」的活动页签），
# 其余 = 商城对应的祈愿页。返回都回备战页的棋盘皮肤页签（从哪来回哪去，2026-11-29 用户定）。
func _show_skin_acquisition(skin_id: String) -> void:
	if skin_id == "prep_skin_ice":
		_show_announcements_screen(0, "events", _show_pet_screen_skins)
		return
	# 通行证奖励的皮肤（ShopScreen.PASS_SKINS）：直接打开赛季通行证页。
	if skin_id == "prep_skin_coral":
		_show_season_pass_screen()
		return
	_show_shop_screen()
	var screen := _newest_screen_with("open_skin_acquisition")
	if screen != null:
		screen.open_skin_acquisition(skin_id)


func _show_pet_screen_skins() -> void:
	_show_pet_screen()
	var screen := _newest_screen_with("show_skins")
	if screen != null:
		screen.show_skins()


# 商城外观页「去活动」回来：落回外观页签。
func _show_shop_appearance() -> void:
	_show_shop_screen()
	var screen := _newest_screen_with("open_category")
	if screen != null:
		screen.open_category("prep_skin")


# 未解锁的种族从备战页直接打开对应棋子页。
func _show_shop_units(race: String) -> void:
	_show_shop_screen()
	var screen := _newest_screen_with("open_units")
	if screen != null:
		screen.open_units(race)


# 刚 add_child 的那一页。_clear() 只是 queue_free 旧页，它们这一帧还挂在树上 ——
# 跳过排队删除的，从后往前找，拿到的一定是新的那一页。
func _newest_screen_with(method: String) -> Control:
	var children := get_children()
	for i in range(children.size() - 1, -1, -1):
		var child := children[i]
		if child is Control and not child.is_queued_for_deletion() and child.has_method(method):
			return child as Control
	return null

# 图鉴界面。从主菜单「图鉴」按钮进入，返回回主菜单。
func _show_codex_screen() -> void:
	_clear()
	var codex := _instantiate_screen("res://scenes/menu/CodexScreen.tscn")
	codex.back_requested.connect(_show_menu)
	_page_back_route = _show_menu
	add_child(codex)

# 玩家资料页。入口是主菜单左上角那个名牌（此前是「敬请期待」）。
#
# 用 configure_self() 而不是 configure(Mode.SELF)：传枚举就得 preload
# ProfileScreen.gd，那会把它的整张依赖图拉进 Main 的加载路径 —— 正是
# _load_screen 上面那段注释量过的 1.5 秒。看别人的资料走 configure_public(code)，
# 但今天还没有任何入口能拿到别人的好友码（好友/聊天都还没做）。
# 好友界面。入口是主菜单左侧那个「朋友」按钮（此前是「敬请期待」）。
#
# 用 configure() 而不是传枚举：传枚举就得 preload FriendsScreen.gd，
# 那会把它的整张依赖图拉进 Main 的加载路径 —— 同 _show_profile_screen 的理由。
# 商城（docs/商城系统设计.md）。返回主菜单时那边会重拉一次钱包 ——
# 玩家多半是刚买完东西回来的。
func _show_shop_screen() -> void:
	_clear()
	var screen := _instantiate_screen("res://scenes/menu/ShopScreen.tscn")
	if screen == null:
		_show_menu()
		return
	screen.back_requested.connect(_show_menu)
	screen.prep_races_requested.connect(_show_pet_screen_races)
	screen.diamond_store_requested.connect(func() -> void: _show_diamond_store(screen._reload))
	screen.pet_draw_requested.connect(func() -> void:
		var dialog: Control = (load("res://scenes/menu/PetDrawDialog.gd") as GDScript).new()
		dialog.draw_finished.connect(screen._reload)
		screen.add_child(dialog))
	screen.wish_requested.connect(func(skin_id: String) -> void:
		var wish: Control = (load("res://scenes/menu/SkinWishDialog.gd") as GDScript).new()
		wish.set("skin_id", skin_id)
		wish.draw_finished.connect(screen._reload)
		screen.add_child(wish))
	# 外观页冰雪棋盘「去活动」：七日登录在「新闻 / 活动」的活动页签，返回回商城外观页。
	screen.events_requested.connect(func() -> void:
		_show_announcements_screen(0, "events", _show_shop_appearance))
	screen.season_pass_requested.connect(_show_season_pass_screen)
	_page_back_route = _show_menu
	add_child(screen)


# 钻石宝库：盖在当前页面上。买到了就刷新底下那一页的余额（主菜单的钱包条 / 商城页）。
func _show_diamond_store(after_purchase: Callable = Callable()) -> void:
	if _diamond_store != null and is_instance_valid(_diamond_store):
		return
	_diamond_store = (load("res://scenes/menu/DiamondStoreDialog.tscn") as PackedScene).instantiate()
	_diamond_store.balance_changed.connect(func(_diamond: int) -> void:
		if after_purchase.is_valid():
			after_purchase.call()
		if _menu != null and is_instance_valid(_menu) and _menu.is_inside_tree():
			_menu.call("_refresh_wallet"))
	add_child(_diamond_store)


# 体验到期提醒（2026-11-20 用户定）：体验到期后，第一次开始任何游戏前弹一次。
#   继续开局 / 去备战页种族页签改出战种族 / 什么都不做（玩家关掉了弹窗，下次开局前还会弹）。
# 拉不到提醒一律放行（TrialExpiryGate 文件头）。教学局不受影响：新号没有体验，查一次就放行。
func _gate_trials(next: Callable) -> void:
	var verdict: String = await TrialExpiryGate.check(self)
	if not is_inside_tree():
		return
	match verdict:
		TrialExpiryGate.PROCEED:
			next.call()
		TrialExpiryGate.EDIT:
			_show_pet_screen_races("")


func _show_bag_screen() -> void:
	_clear()
	var screen := _instantiate_screen("res://scenes/menu/BagScreen.tscn")
	if screen == null:
		_show_menu()
		return
	screen.back_requested.connect(_show_menu)
	# 11-20 起背包只放物品（体验卡等），头像 / 宠物分别在资料页、备战页换（BagScreen 文件头）。
	_page_back_route = _show_menu
	add_child(screen)


# 系统邮件（docs/邮件系统设计.md）。返回主菜单时那边会重拉一次钱包 —— 玩家多半刚领完附件。
func _show_mail_screen() -> void:
	_clear()
	var screen := _instantiate_screen("res://scenes/menu/MailScreen.tscn")
	if screen == null:
		_show_menu()
		return
	screen.back_requested.connect(_show_menu)
	_page_back_route = _show_menu
	add_child(screen)


# 赛季通行证（docs/赛季通行证设计.md）。同邮件：返回主菜单时那边会重拉钱包和入口红点。
func _show_season_pass_screen() -> void:
	_clear()
	var screen := _instantiate_screen("res://scenes/menu/SeasonPassScreen.tscn")
	if screen == null:
		_show_menu()
		return
	screen.back_requested.connect(_show_menu)
	_page_back_route = _show_menu
	add_child(screen)


func _show_friends_screen() -> void:
	_clear()
	var screen := _instantiate_screen("res://scenes/menu/FriendsScreen.tscn")
	if screen == null:
		_show_menu()
		return
	screen.back_requested.connect(_show_menu)
	# 点好友头像看资料 —— 这补上了 _show_profile_screen 上面那条注释说的
	# 「今天还没有任何入口能拿到别人的好友码」。
	screen.profile_requested.connect(_show_public_profile)
	# 一键加入好友所在的房间。走已有的加入流程，不新造路径。
	screen.join_room_requested.connect(_join_room_by_id)
	# 11-26：好友那一行的「加入」现在发的是申请，好友同意了才走上面那条加入流程。
	screen.join_request_requested.connect(_request_join_friend_room)
	# 好友在对局里：观战（协议 44）。同「加入」先回主菜单，连接中 / 失败提示挂在主菜单上。
	screen.spectate_room_requested.connect(func(room_id: int) -> void:
		_show_menu()
		_start_spectate(room_id))
	# 私聊。从好友列表进来的，返回回好友列表。
	screen.chat_requested.connect(func(code: String) -> void: _show_chat_screen(code, true))
	_page_back_route = _show_menu
	add_child(screen)


# 一键加入好友所在的房间。
#
# **先回主菜单再发起**，不是留在好友界面里连。理由是反馈：
# _start_join_room_action 的「连接中」遮罩与失败提示都挂在 _menu 上
# （show_connecting / show_connection_error），而切到好友界面时 _menu 已经被
# _clear() 释放了。留在原地的话，加入失败会**一点反馈都没有** ——
# 而房间满了 / 已开打 / 房间号已回收都是很常见的失败，
# 正是 docs/交友系统设计.md 第六节第 5 条点名要避免的。
#
# 代价是画面会跳回主菜单一下。第一版接受这个代价：复用一条验过的路径，
# 比为了不跳屏而复制一套连接中/错误 UI 划算。
func _join_room_by_id(room_id: int) -> void:
	if room_id <= 0:
		return
	if NetworkService.team_active and NetworkService.is_online() and (NetworkService.team_local_slot >= 0 or NetworkService.spectating):
		await _join_invited_room_preserving_current(room_id)
		return
	var released: Dictionary = await AccountManager.prepare_custom_room()
	if int(released.get("code", 0)) != 200:
		DialogService.info({"request_id": "leave_party_before_custom", "owner": self,
			"title": "Notice" if LocaleManager.get_locale().begins_with("en") else "提示",
			"body": str(released.get("error", AccountManager.localized_error("无法退出原队伍，请重试")))})
		return
	_show_menu()
	_start_join_room_action(room_id)


var _invited_room_joining := false

func _join_invited_room_preserving_current(room_id: int) -> void:
	if _invited_room_joining or room_id == NetworkService.team_room_id:
		return
	var english := LocaleManager.get_locale().begins_with("en")
	# Only configured shards are valid. In the current single-shard deployment this
	# also rejects stale/corrupt endpoints without disconnecting the original room.
	if NetworkConfig.shard_of_room(room_id) >= NetworkConfig.SHARD_COUNT or NetworkConfig.port_of_room(room_id) != NetworkService.remote_port:
		preload("res://ui/components/GloryToast.gd").show_text(NetworkService.custom_room_error_text("room_not_found", english))
		return
	if not NetworkService.spectating and NetworkService.server_phase != "lobby":
		preload("res://ui/components/GloryToast.gd").show_text(NetworkService.custom_room_error_text("room_started", english))
		return
	_invited_room_joining = true
	var failure := {"reason": ""}
	var on_failure := func(reason: String): failure.reason = reason
	NetworkService.team_room_action_failed.connect(on_failure)
	await NetworkService.team_request_join_room(room_id)
	var deadline := Time.get_ticks_msec() + JOIN_ROOM_TIMEOUT_MSEC
	while is_inside_tree() and str(failure.reason).is_empty() and Time.get_ticks_msec() < deadline:
		if NetworkService.team_room_id == room_id and NetworkService.server_phase == "lobby":
			break
		if not NetworkService.is_online():
			failure.reason = "connection_failed"
			break
		await get_tree().create_timer(0.05).timeout
	if NetworkService.team_room_action_failed.is_connected(on_failure):
		NetworkService.team_room_action_failed.disconnect(on_failure)
	_invited_room_joining = false
	if not is_inside_tree():
		return
	if not str(failure.reason).is_empty() or NetworkService.team_room_id != room_id:
		preload("res://ui/components/GloryToast.gd").show_text(NetworkService.custom_room_error_text(str(failure.reason), english))
		return
	if not NetworkService.spectating and _spectate_active:
		_spectate_cleanup()
	if NetworkService.spectating:
		_spectate_screen = "lobby"
	_show_team3v3_lobby()


# 聊天卡片里点组队邀请的「加入」（10.11 第 6 条 d）。
#
# Keep the current screen until the account server accepts the invitation.
var _joining_party_invite := false

func _join_party_by_id(party_id: String, mode: String) -> void:
	if party_id.is_empty() or _joining_party_invite:
		return
	_joining_party_invite = true
	var result: Dictionary = await AccountManager.join_party(party_id)
	_joining_party_invite = false
	if not is_inside_tree():
		return
	var code := int(result.get("code", 0))
	if code != 200:
		var error := str(result.get("error", ""))
		if str(result.get("reason", "")) == "invite_expired" or error in ["组队邀请已失效", "Invitation expired"]:
			error = RoomInviteScript.expired_text()
		if error.is_empty():
			error = _startup_text("暂时无法加入队伍，请重试", "Unable to join the party. Try again.")
		preload("res://ui/components/GloryToast.gd").show_text(error)
		return
	var state: Dictionary = (result.get("body", {}) as Dictionary).get("state", {})
	_show_party_lobby(str(state.get("mode", mode if not mode.is_empty() else "casual")), "", true)


# 私聊界面（docs/聊天系统设计.md 批次 C）。两个入口：主菜单「聊天」、好友列表每一行的「私聊」。
# 从好友列表进来的，返回回好友列表 —— 玩家是从那里进来的（同 _show_public_profile）。
func _show_chat_screen(focus_code: String = "", back_to_friends: bool = false, tab: String = "") -> void:
	_clear()
	var screen := _instantiate_screen("res://scenes/menu/ChatScreen.tscn")
	if screen == null:
		_show_menu()
		return
	screen.call("configure", focus_code, tab)
	var back: Callable = _show_friends_screen if back_to_friends else _show_menu
	screen.back_requested.connect(back)
	# 房间邀请框里的「立即参与」。复用好友列表那条已经验过的加入路径：
	# 先回主菜单再连（那里才有「连接中」与失败提示），理由见 _join_room_by_id。
	screen.join_room_requested.connect(_join_room_by_id)
	# ★★ 10.11 第 6 条 d：组队邀请的「加入」。这条线原来是**断的** ——
	# ChatScreen 声明并 emit 了 join_party_requested，全仓却没有任何 connect，
	# 于是点「加入」什么都不会发生（用户报的「好像未实现，点击无反应」）。
	screen.join_party_requested.connect(_join_party_by_id)
	screen.profile_requested.connect(func(code: String, chat_tab: String, conversation: String) -> void:
		var own_code := str(AccountManager.profile.get("friend_code", ""))
		var target := AccountManager.normalize_friend_code(code)
		if target.is_empty() or target == AccountManager.normalize_friend_code(own_code):
			return
		var report_context := "world" if chat_tab == "world" else "profile"
		_show_public_profile(target, func() -> void: _show_chat_screen(conversation, back_to_friends, chat_tab),
			report_context))
	_page_back_route = back
	add_child(screen)


# --- 私聊的长连接（docs/聊天系统设计.md 批次 B 的接线）-------------------------
#
# **接线在这里**，理由同下面在线状态上报那一段：Main 是唯一同时知道账号、界面与
# 对局状态的地方。RealtimeService 只管连接，ChatService 只管状态；
# 谁弹框、什么时候弹由这里定。

# 被顶号的提示还没弹（对局中被顶号时先挂着，回到主菜单再弹）。
var _kicked_notice_pending := false


func _install_realtime() -> void:
	if AccountManager.is_logged_in():
		RealtimeService.start()
	if not AccountManager.login_succeeded.is_connected(_on_realtime_login):
		AccountManager.login_succeeded.connect(_on_realtime_login)
	if not AccountManager.logged_out.is_connected(_on_realtime_logout):
		AccountManager.logged_out.connect(_on_realtime_logout)
	# 换成了另一个账号（资料页「切换账号」）：回启动页，按新账号把进门那一套重新走一遍 ——
	# 宠物、出战种族、棋盘皮肤、名额都要按新账号重拉，主菜单上的旧缓存一样都不能留。
	if not AccountManager.account_switched.is_connected(_on_account_switched):
		AccountManager.account_switched.connect(_on_account_switched)
	if not AccountManager.account_deleted.is_connected(_on_account_deleted):
		AccountManager.account_deleted.connect(_on_account_deleted)
	if not RealtimeService.kicked_by_other_device.is_connected(_on_realtime_kicked):
		RealtimeService.kicked_by_other_device.connect(_on_realtime_kicked)
	if not RealtimeService.service_state_changed.is_connected(_on_service_state):
		RealtimeService.service_state_changed.connect(_on_service_state)
	# 可能在这个场景就绪之前就收到过推送（握手当场被维护挡下就是这样），补看一眼。
	if not RealtimeService.service_state.is_empty():
		_on_service_state(RealtimeService.service_state)
	if not RealtimeService.message_received.is_connected(_on_party_realtime):
		RealtimeService.message_received.connect(_on_party_realtime)
	# 11-26：好友界面「加入」的申请 / 回复 / 撤回。单独接一条，不塞进 _on_party_realtime ——
	# 那个函数开头有「对局中一律不弹」的早退，而这里对局中收到申请要**回一声拒绝**，不能装没看见。
	if not RealtimeService.message_received.is_connected(_on_join_request_realtime):
		RealtimeService.message_received.connect(_on_join_request_realtime)
	# 10.07 第 6 条：自定义房间邀请是**一条带 kind 的私聊**（见 RoomInvite 文件头），
	# 所以它从 dm_received 进来，不是 RealtimeService 的原始推送。
	if not ChatService.dm_received.is_connected(_on_dm_received):
		ChatService.dm_received.connect(_on_dm_received)


# 邀请气泡要不要静默（第 6 条 j）。**只对真正在对局里的阶段静默** ——
# 那时玩家在看备战/战斗/结算，弹一张卡片只会挡操作；而「房间大厅」是玩家能操作的
# 界面，邀请必须照常弹（用户真机反馈：自定义房里弹不出来）。
#
# 🔴 判据**只有这一处**：`_on_dm_received`（私聊链）与 `_on_party_realtime`（实时推送）
# 两个入口都走它。写成两处 `if _in_match_flow and not _in_room_lobby:` 的话，
# 以后改一处必漏一处，而症状是「某个来源的邀请悄悄不弹了」。
#
# `_show_invite_bubble` 里的**同房间抑制**（targets_room）是另一条判据，各管各的：
# 那一条说的是「这个房间我自己就在里面」，这一条说的是「我现在在什么界面」。
func _invite_popup_suppressed() -> bool:
	return _in_match_flow and not _in_room_lobby


# 收到一条私聊。只有 room_invite 这一种要弹气泡 —— 其余（普通文本、世界消息）
# 继续走聊天界面那条老路，这里不插手。
func _on_dm_received(code: String, message: Dictionary) -> void:
	if _invite_popup_suppressed():
		return
	if not RoomInviteScript.is_invite(message):
		return
	# 私聊推送里只带发送人的 friend_code，**不带昵称** —— 需求要「朋友XX」这句
	# 话术，所以名字得现查一趟好友列表。查不到就退回 friend_code，
	# 至少玩家知道是谁发的（比空字符串强）。
	var host_name := await _friend_name_of(code)
	_show_invite_bubble({
		"party_id": str(RoomInviteScript.room_id_of(message)),
		"room_id": RoomInviteScript.room_id_of(message),
		"host_name": host_name,
		"mode": "casual",
		# ★ 10.07 第 6 条返工：把发件人好友码带下去 —— 气泡被处理（加入/稍后/超时）时
		#   用它清掉那个好友的本地红点（用户要求「点击稍后 = 已读，红点消失」）。
		"host_code": code,
	}, PartyInviteBubble.KIND_PARTY)


func _friend_name_of(code: String) -> String:
	if code.is_empty():
		return ""
	var result: Dictionary = await AccountManager.fetch_friends()
	if not is_inside_tree():
		return code
	for entry in (result.get("body", {}) as Dictionary).get("friends", []):
		if entry is Dictionary and str((entry as Dictionary).get("friend_code", "")) == code:
			return str((entry as Dictionary).get("player_name", code))
	return code


# ── 好友界面「加入」要好友同意（11-26）────────────────────────────────────────
#
# 用户定的范围：
#   · 只管好友界面那颗「加入」。被邀请的人点邀请上的「加入」照旧直接进；
#     房间列表 / 输房间号加入也不变。
#   · 同意的人是**被点的那位好友**（不一定是房主）。
# 流程（账号服务器只负责转推送，backend/app/routes/join_requests.py）：
#   申请人点「加入」 → 好友那边弹问询框（同意 / 拒绝，30 秒不理自动作废）
#   → 同意：申请人走 _join_room_by_id（原来那条加入流程）；拒绝 / 超时：一句提示。
# 这只是界面上的问询，不是进房闸门 —— 进房走战斗服务器，那边不认这张申请。
const JOIN_REQUEST_DIALOG_ID := "room_join_request"
const JOIN_REQUEST_TTL_SEC := 30.0
# 我发出去、还在等回复的那张：{"id", "code", "name", "room_id"}。空 = 没有。
var _join_request_out: Dictionary = {}
# 别人发给我、问询框还开着的那张（同上四个键）。空 = 没有。
var _join_request_in: Dictionary = {}


func _join_request_text(zh: String, en: String) -> String:
	return en if LocaleManager.get_locale().begins_with("en") else zh


func _join_request_toast(text: String) -> void:
	preload("res://ui/components/GloryToast.gd").show_text(text)


# 账号服务器回的状态码该怎么办。纯静态（入参即全部依赖）⇒ 门禁可以直接喂数据。
#   "sent"    申请发出去了，等对方回
#   "direct"  服务器还是旧版、没有这个接口（404 / 405）：照旧直接加入，功能不能因为没部署就断掉
#   "failed"  别的都算没发出去（好友不在线、点太快、断网…）
static func join_request_outcome(status: int) -> String:
	if status == 200:
		return "sent"
	if status == 404 or status == 405:
		return "direct"
	return "failed"


# 好友界面点了「加入」。on_failed：申请没发出去时调它，让那颗键恢复成能点。
func _request_join_friend_room(code: String, friend_name: String, room_id: int,
		on_failed: Callable = Callable()) -> void:
	if room_id <= 0:
		return
	var result: Dictionary = await AccountManager.request_room_join(code, room_id)
	if not is_inside_tree():
		return
	var shown_name := AccountManager.display_name(friend_name, code, false)
	match join_request_outcome(int(result.get("code", 0))):
		"direct":
			if on_failed.is_valid():
				on_failed.call()
			_join_room_by_id(room_id)
		"sent":
			var body: Dictionary = {}
			if result.get("body") is Dictionary:
				body = result.get("body")
			var request_id := str(body.get("request_id", ""))
			_join_request_out = {"id": request_id, "code": code, "name": shown_name, "room_id": room_id}
			_join_request_toast(_join_request_text(
				"已向 %s 发出申请，等对方同意" % shown_name,
				"Asked %s — waiting for a reply" % shown_name))
			# 多等 2 秒再判超时：让服务器那边先过期，对方卡着点同意的那一下不会被这边抢先判掉。
			var ttl := float(body.get("expires_sec", JOIN_REQUEST_TTL_SEC))
			get_tree().create_timer(ttl + 2.0).timeout.connect(_on_join_request_timeout.bind(request_id))
		_:
			if on_failed.is_valid():
				on_failed.call()
			_join_request_toast(str(result.get("error",
				_join_request_text("申请没发出去，请稍后再试", "Couldn't send the request — try again"))))


func _on_join_request_timeout(request_id: String) -> void:
	if str(_join_request_out.get("id", "")) != request_id:
		return   # 已经回过了（或者又发了一张新的）
	var shown_name := str(_join_request_out.get("name", ""))
	_join_request_out = {}
	_join_request_toast(_join_request_text("%s 没有回应" % shown_name, "%s didn't reply" % shown_name))


func _on_join_request_realtime(payload: Dictionary) -> void:
	match str(payload.get("t", "")):
		"room_join_request":
			_on_join_request_received(payload)
		"room_join_reply":
			_on_join_request_replied(payload)
		"room_join_cancel":
			# 对方撤回了 / 改去申请别人了：问询框收掉。先清账再关框 ——
			# 关框会触发 on_result（当成「关掉了」），账还在的话会多回一条拒绝。
			var cancelled := str(payload.get("request_id", ""))
			if not _join_request_in.is_empty() and str(_join_request_in.get("id", "")) == cancelled:
				_join_request_in = {}
				DialogService.close(JOIN_REQUEST_DIALOG_ID)


# 我现在能不能回应「想进我房间」的申请：得还在那个房间的大厅里。
# 对局已经开打、或者我已经离开那个房间 ⇒ 不弹框，直接替玩家回拒绝（对方马上知道，不用干等 30 秒）。
func _can_answer_join_request(room_id: int) -> bool:
	if _invite_popup_suppressed():
		return false
	return NetworkService.team_active and int(NetworkService.team_room_id) == room_id


# 有好友想进我的房间：弹问询框。
func _on_join_request_received(payload: Dictionary) -> void:
	var request_id := str(payload.get("request_id", ""))
	if request_id.is_empty():
		return
	var room_id := int(payload.get("room_id", 0))
	if not _can_answer_join_request(room_id):
		AccountManager.reply_room_join(request_id, false)
		return
	if not _join_request_in.is_empty():
		# 上一位的问询框还开着：这一张先不理（对方 30 秒后收到「没有回应」，可以再点一次）。
		# 不替玩家回拒绝 —— 他并没有拒绝这个人。
		return
	var code := str(payload.get("from_code", ""))
	var shown_name := AccountManager.display_name(str(payload.get("from_name", "")), code, false)
	_join_request_in = {"id": request_id, "code": code, "name": shown_name, "room_id": room_id}
	SfxService.play(SfxService.CUE_CHAT_ALERT)
	DialogService.confirm({
		"request_id": JOIN_REQUEST_DIALOG_ID,
		"title": _join_request_text("加入申请", "Join request"),
		"body": _join_request_text("%s 想加入你的房间" % shown_name, "%s wants to join your room" % shown_name),
		"confirm_text": _join_request_text("同意", "Accept"),
		"cancel_text": _join_request_text("拒绝", "Decline"),
		"owner": self,
		"on_result": _on_join_request_answered,
	})
	# 到点没人理：框自己收掉（服务器那边同时作废，这时再点同意也没用）。
	var ttl := float(payload.get("expires_sec", JOIN_REQUEST_TTL_SEC))
	get_tree().create_timer(ttl).timeout.connect(_on_join_request_prompt_expired.bind(request_id))


func _on_join_request_prompt_expired(request_id: String) -> void:
	if str(_join_request_in.get("id", "")) != request_id:
		return
	_join_request_in = {}
	DialogService.close(JOIN_REQUEST_DIALOG_ID)


# 问询框有结果了：同意 = 点了「同意」；其余（拒绝、被关掉）都算拒绝。
func _on_join_request_answered(result: String, _request_id: String) -> void:
	if _join_request_in.is_empty():
		return   # 超时 / 对方撤回时框是我们自己关的，账已经清了，不用回
	var request_id := str(_join_request_in.get("id", ""))
	_join_request_in = {}
	var accept := result == ConfirmDialog.RESULT_CONFIRMED
	var reply: Dictionary = await AccountManager.reply_room_join(request_id, accept)
	if accept and is_inside_tree() and int(reply.get("code", 0)) / 100 != 2:
		_join_request_toast(str(reply.get("error",
			_join_request_text("这条申请已经过期", "That request has expired"))))


# 好友回了我的申请。
func _on_join_request_replied(payload: Dictionary) -> void:
	if _join_request_out.is_empty():
		return
	if str(_join_request_out.get("id", "")) != str(payload.get("request_id", "")):
		return   # 不是我现在等的那张（超时过了 / 又发了新的）
	var shown_name := str(_join_request_out.get("name", ""))
	# 房间号用我自己记下的那个，不用推送里带回来的。
	var room_id := int(_join_request_out.get("room_id", 0))
	_join_request_out = {}
	if not bool(payload.get("accept", false)):
		_join_request_toast(_join_request_text(
			"%s 没有同意你加入" % shown_name, "%s declined your request" % shown_name))
		return
	if _invite_popup_suppressed():
		return   # 等回复这会儿我自己已经进了对局：不把人从对局里拽出来
	_join_request_toast(_join_request_text(
		"%s 同意了，正在加入…" % shown_name, "%s accepted — joining…" % shown_name))
	_join_room_by_id(room_id)


func _on_party_realtime(payload: Dictionary) -> void:
	if _invite_popup_suppressed():
		return
	var kind := str(payload.get("t", ""))
	if kind == "party_invite":
		# 10.07 第 10 条：排位/休闲的组队邀请 —— 同样走气泡，只是措辞是「组队邀请」。
		# 「消息提醒」这一半：与私聊同一条提示音（自定义房间邀请是走私聊链的，
		# 提示音由 ChatService 放；组队邀请走的是本推送，所以在这里补一声）。
		SfxService.play(SfxService.CUE_CHAT_ALERT)
		_show_invite_bubble(payload, PartyInviteBubble.KIND_TEAM)
	elif kind == "room_invite":
		# 10.07 第 6 条：自定义房间的朋友邀请 —— 气泡文案「朋友XX邀请你进入房间」。
		_show_invite_bubble(payload, PartyInviteBubble.KIND_PARTY)


# 主界面邀请气泡的统一入口。**不用 DialogService**：需求明确写「不处理不影响
# 主界面操作」，而确认框走 ModalStack，栈顶 backdrop 是 MOUSE_FILTER_STOP，
# 不点就什么都干不了 —— 正好相反。气泡层整层 IGNORE，只有两个按钮吃点击。
#
# 三条硬性要求都落在 PartyInviteBubble 里（覆盖 / 30 秒独立计时 / 处理完最新的
# 显示上一个），这里只负责把 payload 翻译成它要的形状、并接上「加入」的动作。
func _show_invite_bubble(payload: Dictionary, kind: String) -> void:
	# ★★ 10.11 第 6 条：**同房间的邀请不再弹气泡**。
	#
	# 用户口径（两个房间同一套）：
	#   · 排位房间：「不再收到同房间的邀请提示（但保留朋友里的邀请消息）」
	#   · 自定义房间：「改为和排位一样，可以收到除本房间外的邀请提示，同房间的邀请提示
	#     不再提示（但保留朋友里的邀请消息）」
	#
	# 只掐**气泡**。邀请消息照旧进「朋友」：组队邀请是服务端落的一条 kind=party_invite
	# 私聊，自定义房间邀请是 kind=room_invite 私聊 —— 两条都由 ChatService 收下、
	# 亮红点、放提示音（`_on_dm_push` 里那条 CUE_CHAT_ALERT，10 秒节流），
	# 和气泡是两条独立通路。所以这里 return 之后「朋友里的邀请消息」一个字都没少。
	#
	# 放这个**统一入口**而不是两个调用点：三种来源（排位组队推送 party_invite、
	# 自定义房间推送 room_invite、私聊链的 room_invite）最后都汇到这里 ——
	# 漏一处就会出现「某个入口还在弹」，而且完全静默。
	var invite_id := str(payload.get("party_id", payload.get("room_id", "")))
	if RoomInviteScript.targets_room(invite_id, NetworkService.team_room_id):
		return
	var bubble := _invite_bubble_instance()
	if bubble == null:
		return
	# ★★ 10.07h 第 6 / 10 条返工（用户真机反馈「房间邀请提示位置要设计在『聊天』
	#   UI 旁边，以信息气泡框的形式引出」）：把主菜单「聊天」按钮的当前位置喂给气泡，
	#   由它把气泡摆到按钮右边、尖角朝左指回来。
	#
	# `chat_invite_anchor()` 拿不到就返回 `Vector2.INF` → `set_anchor()` 收到后
	# 走自己的兜底位置。**这里不判空跳过** —— 玩家在别的页面（`_menu` 已 free）
	# 收到邀请时，气泡照样得出现，只是锚点用兜底值。
	bubble.set_anchor(_chat_invite_anchor())
	# ★★ 10.07 第 6/10 条返工（用户真机反馈）：
	#   「点击稍后后，红点仍然存在，要改成点击稍后表示已读该信息，红点消失」
	#   气泡一被处理（加入 / 稍后 / 超时）就清掉发件人的**本地**红点。
	#   发送人好友码来自 payload 的 `host_code`（自定义房间邀请）或 `from_code`（组队邀请）。
	#   两个来源不同但语义相同，这里统一取 —— 缺了也不报错，只是不猜着清别人的红点。
	var sender_code := str(payload.get("host_code", payload.get("from_code", "")))
	bubble.offer({
		"party_id": invite_id,
		"host_name": str(payload.get("host_name", "")),
		"mode": str(payload.get("mode", "casual")),
		"kind": kind,
		"on_handled": func(_pid: String) -> void:
			if not sender_code.is_empty():
				ChatService.mark_seen_locally(sender_code),
		"on_accept": func(id: String) -> void:
			if kind == PartyInviteBubble.KIND_TEAM:
				_join_party_by_id(id, str(payload.get("mode", "casual")))
			else:
				_accept_room_invite(int(payload.get("room_id", 0))),
	})


func _invite_bubble_instance() -> CanvasLayer:
	if _invite_bubble != null and is_instance_valid(_invite_bubble):
		return _invite_bubble
	_invite_bubble = PartyInviteBubble.new() as CanvasLayer
	# 挂在 self（Main）下：Main._clear() 只清自己 add_child 的页面节点，
	# 而气泡层是从这里 add 的、又活着跨页面（玩家可能在别的界面收到邀请），
	# 所以**挂在 Main 自己**、不随 _clear() 走。
	add_child(_invite_bubble)
	return _invite_bubble


# ★★ 10.07h 第 6 / 10 条返工：邀请气泡要「从聊天 UI 引出」，所以得问主菜单
# 要「聊天」按钮的实时位置。主菜单不在（已被 `_clear()` 清掉 / 还没建好 /
# 它自己还没布局完）时返回 `Vector2.INF` —— **「不知道」是一个合法答案**，
# 由气泡走兜底。这里不替它编一个坐标：编出来的坐标在真机上就是错的。
func _chat_invite_anchor() -> Vector2:
	if _menu == null or not is_instance_valid(_menu):
		return Vector2.INF
	if not _menu.has_method("chat_invite_anchor"):
		return Vector2.INF
	var anchor: Variant = _menu.call("chat_invite_anchor")
	if anchor is Vector2:
		return anchor as Vector2
	return Vector2.INF


# 气泡上点了「立即参与」—— 自定义房间邀请。复用聊天界面那条验过的加入路径
# （_join_room_by_id 会先回主菜单再连，那里才有「连接中」与失败提示）。
# 失效判据（离房/解散/20 分钟）在真正加入时由战斗服务器裁决并把原因显示出来，
# 气泡这条路径不重复判一遍 —— 判据只有一份，避免两处漂移。
func _accept_room_invite(room_id: int) -> void:
	if room_id <= 0:
		return
	_join_room_by_id(room_id)


# ⚠️ RealtimeService.start() 只挂在「登录成功」上（那只发生在启动时）。
# **不要**把它挂到回主菜单、切前台这类会反复发生的事件上：被顶号之后它会被
# 自动拉起来，两台设备开始无限互踢。被顶号后再连只能是玩家亲手点
# （ChatService.reconnect_here）。
func _on_realtime_login(_player_id: String, _player_name: String) -> void:
	RealtimeService.start()


func _on_realtime_logout() -> void:
	RealtimeService.stop()
	ChatService.reset()
	AnnouncementService.reset()
	MailService.reset()
	_kicked_notice_pending = false


func _on_account_switched() -> void:
	_return_to_login("切换了账号")


func _on_account_deleted(apple_revocation_required: bool) -> void:
	if apple_revocation_required:
		# 资料页可能在 HTTP 返回前被关闭；由常驻 Main 在页面返回完成后提示。
		_show_apple_revocation_notice.call_deferred()


func _show_apple_revocation_notice() -> void:
	var english := LocaleManager.get_locale().begins_with("en")
	DialogService.info({
		"request_id": "apple_revocation_after_deletion",
		"title": "Account deleted" if english else "账号已删除",
		"body": ("To finish revoking access, open your Apple account settings, choose Sign in with Apple, select GLory, and stop using Sign in with Apple."
			if english else "请在 Apple 账号设置的「通过 Apple 登录」中找到 GLory，选择「停止使用 Apple 账号」，完成授权撤销。"),
		"owner": self,
	})


# 顶号立即终止游戏流程；启动页保留原因，只有玩家主动确认才能重新登录。
# --- 全局维护（backend/app/service_control.py，OPS-05）---------------------------
#
# 服务端的开关一变就推过来。这里只管**维护**这一种：它要一个不可穿透的遮罩，
# 按「确定」之后退出客户端（任务书 OPS-05 原始要求 A）。
#
# 「关闭匹配」不在这里弹 —— 那不该打断正在玩的人，玩家点匹配时服务端
# 会回 409 带 X-Glory-Reason，由那条路就地提示。
#
# 🔴 **只在整局之外弹。** 对局里的人服务端本来就不会挡（他们不在新准入那一档），
# 真弹出来反而会在结算前把人赶走 —— 那正是任务书里的 P0 禁止的事。
var _maintenance_notified := false


func _on_service_state(payload: Dictionary) -> void:
	if not bool(payload.get("maintenance", false)):
		# 维护解除了。不自动做任何事：这一局怎么继续由玩家决定。
		_maintenance_notified = false
		return
	if _maintenance_notified:
		return   # 同一轮维护只弹一份（任务书验收 M07：重复通知只显示一份）
	_maintenance_notified = true
	_show_maintenance_block.call_deferred(payload)


func _show_maintenance_block(payload: Dictionary) -> void:
	var en := LocaleManager.get_locale().begins_with("en")
	var body := str(payload.get("notice_zh", "")).strip_edges()
	if en:
		body = str(payload.get("notice_en", "")).strip_edges()
	if body.is_empty():
		body = ("The server is under maintenance. The game will close."
				if en else "服务器正在维护，游戏即将关闭。")
	var back := str(payload.get("expected_back_at", ""))
	if not back.is_empty():
		body += "
" + ("Expected back: " if en else "预计恢复：") + back
	DialogService.info({
		"request_id": "service_maintenance",
		"title": "Maintenance" if en else "游戏正在维护",
		"body": body,
		"confirm_text": "OK" if en else "确定",
		# 这两条就是「不可穿透」：点外面不关、按返回键也不关。
		# 不设的话 INFO 默认点外面就能关掉，遮罩等于没有。
		"dismiss_on_backdrop": false,
		"persistent": true,
		"on_result": func(_result: String, _request_id: String) -> void:
			# 原始要求就是「确认关闭客户端」。
			# ⚠️ iOS 上主动退出是 Apple 不鼓励的做法，要实机验收；
			# 真不行就改成退回启动页，但那要产品点头（任务书 §七.3.10）。
			get_tree().quit(),
	})


func _on_realtime_kicked() -> void:
	_return_to_login.call_deferred("你的账号在其他设备登录")


func _show_kicked_notice_if_pending() -> void:
	if not _kicked_notice_pending:
		return
	_kicked_notice_pending = false
	var en := LocaleManager.get_locale() == "en"
	# 必须手动点确认，不倒计时、不自动跳转；文案要说清楚是**什么事**，
	# 而不是「连接已断开」「登录已失效」这类什么都没说的话。
	# 今天没有登录界面可回（匿名账号），所以确认之后停在原地：聊天保持断开，
	# 在聊天界面里点「在本设备重新连接」才会再连。
	var body := "你的账号在其他设备登录。请回到启动页重新登录。"
	if en:
		body = "Your account signed in on another device. Sign in again from the entry screen."
	DialogService.info({
		"request_id": "realtime_kicked",
		"owner": self,
		"title": "Signed in elsewhere" if en else "账号在另一台设备登录",
		"body": body,
		"confirm_text": "Got it" if en else "知道了",
	})


# --- 公告（docs/公告系统设计.md）------------------------------------------------
#
# 状态在 AnnouncementService；**弹窗什么时候弹由这里定**（同上面被顶号那一段的理由）：
# 只在主菜单上、没有别的弹窗、新手教学走完之后。

const ANNOUNCEMENT_POPUP_MODAL_ID := "announcement_popup"
# 最低一档：被顶号提示（DialogService 100）、重连（90）、房间面板（40）都比它要紧。
const ANNOUNCEMENT_POPUP_PRIORITY := 20
# 运行时 load，不 preload：理由见 _load_screen 上面那段。
const ANNOUNCEMENT_POPUP_SCRIPT := "res://scenes/menu/AnnouncementPopup.gd"


# tab：落在「新闻」还是「活动」页签（AnnouncementScreen.TAB_*；指定了某条公告一定是新闻）。
# back：返回去哪（商城 / 备战页跳过来的回原页；默认回主菜单）。
func _show_announcements_screen(focus_id: int = 0, tab: String = "news", back: Callable = Callable()) -> void:
	var route := back if back.is_valid() else _show_menu
	_clear()
	var screen = _instantiate_screen("res://scenes/menu/AnnouncementScreen.tscn")
	if screen == null:
		route.call()
		return
	screen.configure(focus_id, tab)
	screen.back_requested.connect(route)
	screen.navigate_requested.connect(_on_announcement_navigate)
	_page_back_route = route
	add_child(screen)


# 主菜单「新闻 / 活动」：今天七日登录还有奖励没领，就直接落在活动页签（红点也是它点亮的）。
func _show_announcements_from_menu() -> void:
	var claimable := _menu != null and is_instance_valid(_menu) and bool(_menu.call("events_claimable"))
	_show_announcements_screen(0, "events" if claimable else "news")


# 正文里 [url=glory://…] 的跳转。与 AnnouncementText.ROUTES 一一对应（tools/announcement_check 钉着）。
func _on_announcement_navigate(route: String) -> void:
	match route:
		"prep":
			_show_pet_screen()
		"codex":
			_show_codex_screen()
		"friends":
			_show_friends_screen()
		"profile":
			_show_profile_screen()


func _queue_announcement_popup() -> void:
	if not AnnouncementService.changed.is_connected(_on_announcements_changed):
		AnnouncementService.changed.connect(_on_announcements_changed)
	if not ModalStack.modal_closed.is_connected(_on_modal_closed_for_announcements):
		ModalStack.modal_closed.connect(_on_modal_closed_for_announcements)
	_try_show_announcement_popup.call_deferred()


func _on_announcements_changed() -> void:
	_try_show_announcement_popup.call_deferred()


# ⚠️ 必须 deferred：ModalStack.close_all() 边关边同步发 modal_closed，
# 在这里直接 push 会让它原地转死（同 _on_reconnect_modal_closed 那条）。
# 也正是这条让多条弹窗排队：关掉一条，下一条接着出来（一次启动最多 3 条）。
func _on_modal_closed_for_announcements(_id: String, _reason: String) -> void:
	_try_show_announcement_popup.call_deferred()


func _try_show_announcement_popup() -> void:
	if not _can_show_announcement_popup():
		return
	var item := AnnouncementService.next_popup()
	if item.is_empty():
		return
	var popup_script := load(ANNOUNCEMENT_POPUP_SCRIPT) as GDScript
	if popup_script == null:
		push_error("公告弹窗脚本加载失败：%s" % ANNOUNCEMENT_POPUP_SCRIPT)
		return
	var popup = popup_script.new()
	var modal_id := ModalStack.push(popup, {
		"id": ANNOUNCEMENT_POPUP_MODAL_ID,
		"owner": _menu,
		"priority": ANNOUNCEMENT_POPUP_PRIORITY,
		# 纯提示，点外面就收起。
		"dismiss_on_backdrop": true,
	})
	if modal_id.is_empty():
		return
	# 弹出来那一刻就记下：图片还没下完玩家就切走了，也不该下次再弹同一条。
	AnnouncementService.mark_popped(item)
	popup.configure(item)
	popup.details_requested.connect(_on_announcement_popup_details)
	popup.dismissed.connect(_close_announcement_popup)


func _can_show_announcement_popup() -> bool:
	if _menu == null or not is_instance_valid(_menu) or not _menu.is_inside_tree():
		return false
	# 有别的弹窗（被顶号提示、房间面板……）就等它关掉：modal_closed 会再叫一次。
	if ModalStack.depth() > 0:
		return false
	# 新手教学没走完不弹：第一次进游戏就被公告糊一脸。
	if TutorialMode.active:
		return false
	return not (PlayerProfile.onboarding_status in
		[PlayerProfile.ONBOARDING_NOT_STARTED, PlayerProfile.ONBOARDING_IN_PROGRESS])


func _on_announcement_popup_details(id: int) -> void:
	ModalStack.pop(ANNOUNCEMENT_POPUP_MODAL_ID)
	_show_announcements_screen(id)


func _close_announcement_popup() -> void:
	ModalStack.pop(ANNOUNCEMENT_POPUP_MODAL_ID)


# --- 在线状态上报（docs/交友系统设计.md 第二节）--------------------------------
#
# **接线在这里，不在 AccountManager 里。** 账号门面（HTTPS）与战斗门面（ENet）
# 是两条链路，不该互相认识（docs/账号系统RFC.md 第三节），所以房间号是通过一个
# Callable 注入进去的，而这一处是唯一同时知道两边的地方。
#
# 上报的只有「我在线」「我在哪个房间」「我在不在对局中」。房间号是**客户端自报**的 ——
# 谎报只能让好友进错房间，而房间号本来就是任何人知道号就能进。
# ⚠️ 这条边界只对「说谎没收益」的数据成立，别拿它承载战绩/奖励。
#
# ★ 2026-10-11 第 3/9 条**推翻了 2026-09-29 的决定**：那时「房间开没开局」不报，
#   理由是「加入时由战斗服务器判，不抄一份进账号服务器的数据库」。
#   那条拦截**至今仍在战斗服务器上**（ACTIVE_MATCH_HINT，没搬走）；这次另加的是
#   `in_match` 这个**纯展示用**的自报字段：好友列表要显示「对局中」、邀请按钮变灰、
#   按「可邀请 → 对局中 → 离线」分档，而这个信息只有玩家自己的客户端知道
#   （房间没开打时好友也在同一个 room_id 上，光看房间号分不出来）。
#   落库见 database/032_presence_in_match.sql，隐私口径同 room_id（对方关掉房间
#   可见性就一并隐藏）。
var _presence_last_room := -1
var _presence_last_in_match := false


func _install_presence_reporting() -> void:
	# room_provider 给房间号；match_provider 给「在不在对局中」（10.11 第 3/9 条）。
	AccountManager.configure_presence(
		func() -> int: return NetworkService.team_room_id, NetworkService.is_in_match)
	AccountManager.start_presence()
	# 登录成功后补一次：_ready 跑在登录之前，第一次心跳会因为还没登录被跳过，
	# 不补的话好友要等满一个心跳周期才看见我上线。
	if not AccountManager.login_succeeded.is_connected(_on_presence_login):
		AccountManager.login_succeeded.connect(_on_presence_login)
	# 进出房间时立刻补一次。慢 60 秒的话「点进去发现人已经走了」会很常见。
	if not NetworkService.team_lobby_changed.is_connected(_on_presence_room_changed):
		NetworkService.team_lobby_changed.connect(_on_presence_room_changed)
	if not NetworkService.session_changed.is_connected(_on_presence_room_changed):
		NetworkService.session_changed.connect(_on_presence_room_changed)


func _on_presence_login(_player_id: String, _player_name: String) -> void:
	# 登录这一拍一定会发，先把去重用的基准同步上来，免得紧接着的一次
	# team_lobby_changed 立刻又发一遍（第一次心跳本来就够用）。
	_presence_last_room = NetworkService.team_room_id
	_presence_last_in_match = NetworkService.is_in_match()
	AccountManager.report_presence_now()


# 只在**房间号或对局状态真的变了**时上报。这两个信号在一局里会发很多次，
# 无条件上报等于把「慢心跳」变成高频轮询。
func _on_presence_room_changed() -> void:
	var room := NetworkService.team_room_id
	# 10.11 第 3/9 条：开打 / 打完（in_match 翻转）也要立刻补一次，
	# 否则好友列表上的「对局中」最长要等一个慢心跳周期（10 秒）才更新。
	var in_match := NetworkService.is_in_match()
	if room == _presence_last_room and in_match == _presence_last_in_match:
		return
	_presence_last_room = room
	_presence_last_in_match = in_match
	AccountManager.report_presence_now()


# 看别人的资料页。好友列表点头像、世界频道点名字进来。
# back：看完回哪里（默认好友列表 —— 玩家是从那里进来的）；report_context：举报时的场合
# （backend/app/reports.py，决定服务器复制哪一种证据）。
func _show_public_profile(friend_code: String, back: Callable = Callable(), report_context: String = "profile") -> void:
	var back_route: Callable = back if back.is_valid() else _show_friends_screen
	_clear()
	var profile := _instantiate_screen("res://scenes/menu/ProfileScreen.tscn")
	if profile == null:
		back_route.call()
		return
	profile.call("configure_public", friend_code, report_context)
	profile.back_requested.connect(back_route)
	_page_back_route = back_route
	add_child(profile)


func _show_profile_screen() -> void:
	_clear()
	var profile := _instantiate_screen("res://scenes/menu/ProfileScreen.tscn")
	if profile == null:
		_show_menu()
		return
	profile.call("configure_self")
	profile.back_requested.connect(_on_profile_back)
	_page_back_route = _show_menu
	add_child(profile)
	if PlayerProfile.tutorial_followup_step in ["avatar", "reward"]:
		PlayerProfile.set_tutorial_followup_step("reward")
		_show_tutorial_level_reward(profile)


# 教学引导里从头像页直接返回：跳过「看奖励」直接进备战引导。
# 不这么接会死循环 —— _show_menu 看到 step=="reward" 又会把人送回这一页。
func _on_profile_back() -> void:
	if PlayerProfile.tutorial_followup_step in ["avatar", "reward"]:
		PlayerProfile.set_tutorial_followup_step("prep")
	_show_menu()


func _attach_tutorial_followup_guide(owner: Control, target: Control,
		phase: String) -> void:
	if target == null or not is_instance_valid(target):
		return
	if is_instance_valid(_tutorial_followup_guide):
		_tutorial_followup_guide.queue_free()
	var guide := TutorialEntryGuide.new() as Control
	guide.call("configure", target, phase)
	guide.z_index = 1000
	owner.add_child(guide)
	_tutorial_followup_guide = guide


# 10.19 教程反馈第 4 条：13 回合后点头像，原来直接跳到「点击备战」，
# 中间少了「点开头像查看等级奖励」这一步。根因不是流程缺代码，而是判据对回归账号是死的：
# 后端 award_tutorial() 对已 Lv2 账号提前 return，不产生 level_up_events，
# unseen_levels 里永远没有 2 —— 测试机账号正是 Lv2，所以必然一路跳到备战。
# 现在改走游戏里真实存在的 UI 链，不再依赖 unseen：
#   点头像 → 玩家主页（「等级奖励」页签高亮）→ 成长之路（「返回」高亮）
#   → 点返回 → 回大厅落到「点击备战」引导。
func _show_tutorial_level_reward(profile: Control) -> void:
	if not is_instance_valid(profile) or not profile.has_method("tutorial_level_tab_target"):
		return
	var level_tab: Control = null
	level_tab = profile.call("tutorial_level_tab_target") as Control
	_attach_tutorial_followup_guide(profile, level_tab, "reward_tab")
	if profile.has_signal("tutorial_progression_opened"):
		profile.connect("tutorial_progression_opened", _on_tutorial_progression_opened,
			CONNECT_ONE_SHOT)


func _on_tutorial_progression_opened(panel: Control) -> void:
	if not is_instance_valid(panel):
		return
	if is_instance_valid(_tutorial_followup_guide):
		_tutorial_followup_guide.queue_free()
		_tutorial_followup_guide = null
	var back_btn: Control = null
	if panel.has_method("tutorial_back_target"):
		back_btn = panel.call("tutorial_back_target") as Control
	_attach_tutorial_followup_guide(panel, back_btn, "progression_back")
	# 10.20 教程反馈第 4 条补：已获得的奖励（人族全套棋子 / 神侍）也要打亮。
	# 用第二个洞，不跟「返回」合并 —— 合并出来的大矩形会把中间整片都点亮。
	if is_instance_valid(_tutorial_followup_guide) and panel.has_method("tutorial_reward_target"):
		var rewards := panel.call("tutorial_reward_target") as Control
		if rewards != null:
			_tutorial_followup_guide.call("set_second_focus", rewards)
	panel.connect("dismissed", _on_tutorial_progression_dismissed, CONNECT_ONE_SHOT)


func _on_tutorial_progression_dismissed() -> void:
	# 「返回」= 奖励看完了：直接回大厅落到「点击备战」引导。
	if not PlayerProfile.set_tutorial_followup_step("prep"):
		return
	_show_menu()


func _on_tutorial_reward_claimed(_go_prep: bool) -> void:
	if _tutorial_reward_claim_busy:
		return
	_tutorial_reward_claim_busy = true
	var response: Dictionary = await AccountManager.mark_progression_seen([2])
	_tutorial_reward_claim_busy = false
	if int(response.get("code", 0)) / 100 != 2:
		DialogService.info({"title": _startup_text("等级奖励", "Level reward"), "body": _startup_text("领取状态暂时无法同步，请再试一次。", "Could not sync the claim status. Please try again.")})
		return
	if not PlayerProfile.set_tutorial_followup_step("prep"):
		return
	ModalStack.pop(TUTORIAL_REWARD_MODAL_ID)
	_show_menu()

# 宠物归属到手之后补判一次三选一。
#
# 两条路会走到这里：① 冷启动时玩家已经进了主菜单，拉取才回来；
# ② 注销账号之后（reset_account_state 把 pets_loaded 清了，新身份没有任何宠物）。
# 不补这一下，这两种情况玩家会停在一个没有宠物的主菜单里，而且没有任何提示。
func _on_pets_changed() -> void:
	if not PlayerProfile.pets_loaded or not PlayerProfile.needs_starter_pick:
		return
	if not PlayerProfile.tutorial_followup_step.is_empty():
		return
	# 只在主菜单上拦。对局中、或已经在三选一页上时都不许打断。
	if _menu == null or not is_instance_valid(_menu) or not _menu.is_inside_tree():
		return
	_show_starter_pet_gate()


# 首次启动的初始宠物三选一关卡：无返回按钮，选完后再进主菜单。
func _show_starter_pet_gate() -> void:
	_clear()
	var pet_screen := _instantiate_screen("res://scenes/menu/PetScreen.tscn")
	pet_screen.starter_picked.connect(_show_menu)
	add_child(pet_screen)

# --- 匹配队列（协议 32，docs/排位系统设计.md 第五、九节）---------------------------
#
# 排队、确认框、状态机全在 MatchQueuePanel 身上；这里只管两件事：
# 把它推上 ModalStack，以及拿到 ready 之后去连战斗服务器。
#
# 连接流程照 _start_create_room_action 那条，但**不走 AsyncActionController** ——
# 面板自己在显示进度，而且它是模态的，玩家点不到第二次。
const MATCH_QUEUE_MODAL_ID := "main_menu_match_queue"
const MatchQueuePanel := preload("res://scenes/menu/MatchQueuePanel.gd")


func _show_casual_queue() -> void:
	if PlayerProfile.startup_route() == PlayerProfile.STARTUP_TUTORIAL:
		_show_tutorial_lobby()
		return
	_show_party_lobby("casual")


func _show_tutorial_lobby() -> void:
	VoiceService.set_mode(VoiceService.Mode.OFF)
	_clear()
	var lobby := _instantiate_screen("res://scenes/menu/PartyLobby.tscn")
	if lobby == null:
		_show_menu()
		return
	lobby.call("configure_tutorial_intro")
	lobby.connect("back_requested", _show_menu)
	lobby.connect("tutorial_requested", _show_tutorial_ai_queue)
	_page_back_route = func() -> void: lobby.call("_leave")
	add_child(lobby)
	var guide := TutorialEntryGuide.new() as Control
	guide.call("configure", lobby.call("tutorial_mode_target"), "lobby_mode")
	guide.z_index = 1000
	lobby.add_child(guide)
	lobby.connect("tutorial_mode_selected", func() -> void:
		if is_instance_valid(guide) and is_instance_valid(lobby):
			guide.call("configure", lobby.call("tutorial_start_target"), "lobby_start"))

func _show_tutorial_ai_queue() -> void:
	if ModalStack.has(MATCH_QUEUE_MODAL_ID):
		return
	var panel := MatchQueuePanel.new() as Control
	panel.call("configure_tutorial_ai")
	panel.match_ready.connect(func() -> void:
		ModalStack.pop(MATCH_QUEUE_MODAL_ID)
		_enter_tutorial_from_startup())
	panel.dismissed.connect(func() -> void: ModalStack.pop(MATCH_QUEUE_MODAL_ID))
	panel.tutorial_found.connect(func() -> void:
		var guide := TutorialEntryGuide.new() as Control
		guide.call("configure", panel.call("tutorial_accept_target"), "queue_confirm")
		guide.call("set_extra_focus", panel.call("tutorial_roster_target"))
		guide.z_index = 1000
		panel.add_child(guide))
	ModalStack.push(panel, {"id": MATCH_QUEUE_MODAL_ID, "owner": self,
		"priority": 40, "dismiss_on_backdrop": false})


# 排位。窗口 / 信誉分 / 禁赛的闸全在服务器（`ranked.queue_gate`）——
# 客户端改系统时区就能绕过本地判断，而排位是发分的。
# 这里照常开面板，面板把服务器给的原因显示出来。
func _show_ranked_queue() -> void:
	_show_party_lobby("ranked")


func _show_party_lobby(mode: String, invite_id: String = "", restore_existing: bool = false) -> void:
	VoiceService.set_mode(VoiceService.Mode.OFF)
	_clear()
	ClientFrameBudget.apply(true)
	# ★ 10.11 第 6 条 j：房间大厅里要能弹邀请气泡（`_clear()` 刚把它清成 false）。
	# 排位/休闲房本来就能弹（它不进 _match_flow），这一行是为了与自定义房同口径 ——
	# 判据只有一处（_invite_popup_suppressed），别让两个房间各自记一套。
	_in_room_lobby = true
	var lobby := _instantiate_screen("res://scenes/menu/PartyLobby.tscn")
	if lobby == null:
		_show_menu()
		return
	lobby.call("configure", mode, invite_id, restore_existing)
	lobby.connect("back_requested", _show_menu)
	lobby.connect("queue_started", _show_party_queue)
	# ★★ 10.07h 第 9(6) 条：队里**任意成员**取消排队 → 立刻关掉「匹配中」弹窗。
	#    原实现只有「自己取消」和「匹配成功」两条关面板的路径，别人取消时房主
	#    那边面板照旧挂着（用户真机：房主依然显示匹配中）。
	#    提示语由 PartyLobby 自己显示（房间界面上的 _notice），这里只管收面板。
	lobby.connect("queue_canceled", _on_party_queue_canceled)
	_page_back_route = func() -> void: lobby.call("_leave")
	add_child(lobby)
	if PlayerProfile.tutorial_followup_step == "casual":
		# 引导的最后一步：休闲默认就是青苗，只指「开始匹配」。一开始排队引导就结束，
		# 之后是正常的真人匹配，对局里不再有教学。
		_attach_tutorial_followup_guide(lobby, lobby.call("tutorial_start_target"), "followup_lobby_start")
		lobby.connect("queue_started", func(_mode: String, _host: bool) -> void:
			PlayerProfile.set_tutorial_followup_step("")
			if is_instance_valid(_tutorial_followup_guide):
				_tutorial_followup_guide.queue_free(), CONNECT_ONE_SHOT)


# 队友取消了排队。**无条件 pop**：这个信号只在「本来在排队」时才发，
# 面板在就该关、不在也只是空操作（ModalStack.pop 对不存在的 id 是安全的）。
func _on_party_queue_canceled(_canceller: String) -> void:
	ModalStack.pop(MATCH_QUEUE_MODAL_ID)


# ★★ 10.07i 第 9(6) 条：**自己**按了「取消排队」。
#
# 服务器 `/cancel` 会给全队（含自己）推一条 `match idle`，而给自己的那条
# **不带 by_name**（见 routes/party.py：发起人收裸 idle）。房间侧的
# `_party_queue_active` 闩此时仍是「排队中」，于是会把自己这一下读成
# 「队友取消了排队」并弹出一条**主语错了**的提示。
#
# 所以在面板关掉的那一刻（dismissed）就告诉房间「是我取消的，落闩」——
# 房间收到后那条 idle 就只是普通的收尾，不再提示。
func _on_match_queue_dismissed() -> void:
	ModalStack.pop(MATCH_QUEUE_MODAL_ID)
	for child in get_children():
		if child.has_method("note_self_canceled_queue"):
			child.call("note_self_canceled_queue")


func _show_party_queue(mode: String, host: bool) -> void:
	_show_match_queue(mode, true, host)


func _show_match_queue(mode: String, party_queue: bool = false, party_host: bool = false) -> void:
	if ModalStack.has(MATCH_QUEUE_MODAL_ID):
		return
	_match_queue_mode = mode
	var panel := MatchQueuePanel.new() as Control
	panel.call("configure", mode, party_queue, party_host)
	panel.connect("match_ready", _on_match_ready, CONNECT_DEFERRED)
	panel.connect("dismissed", _on_match_queue_dismissed)
	ModalStack.push(panel, {
		"id": MATCH_QUEUE_MODAL_ID,
		"owner": self,
		"priority": 40,
		# 🔴 **不许点背景关掉。** 确认框那 30 秒里误触一下背景就等于拒绝，
		# 而拒绝会把自己移出队列、还拆掉另外五个人那一桌。
		"dismiss_on_backdrop": false,
		# Escape/Back must not remove the match listener without a server cancel.
		"persistent": true,
	})


func _on_match_ready() -> void:
	if _matched_connect_active:
		return
	_show_matched_entering()
	if is_instance_valid(_matched_entering_hint):
		_matched_entering_hint.text = "正在连接对战服务器…" if LocaleManager.get_locale() != "en" else "Connecting to the battle server…"
	_matched_connect_active = true
	_matched_connect_attempts = 0
	_attempt_matched_connect()


func _attempt_matched_connect() -> void:
	_matched_connect_attempts += 1
	_matched_connect_generation += 1
	var generation := _matched_connect_generation
	print("[MATCH_ENTRY] connect attempt=%d mode=%s" % [_matched_connect_attempts, _match_queue_mode])
	ModalStack.pop(MATCH_QUEUE_MODAL_ID)
	for child in get_children():
		if child.has_method("stop_party_voice"):
			child.call("stop_party_voice")
	var target_port := NetworkService.DEFAULT_PORT
	_disconnect_matched_handlers()
	get_tree().create_timer(30.0).timeout.connect(func() -> void:
		if _matched_connect_active and generation == _matched_connect_generation:
			_fail_matched_connect("match_entry_timeout"))
	if NetworkService.team_active and NetworkService.remote_port != target_port:
		NetworkService.disconnect_session()
	elif NetworkService.team_active 			and NetworkService.state == NetworkService.SessionState.READY 			and NetworkService.team_local_slot < 0:
		_watch_matched_lobby()
		_request_matched_seat()
		return
	if NetworkService.team_active and NetworkService.team_local_slot >= 0:
		NetworkService.disconnect_session()
	NetworkService.session_changed.connect(_on_matched_session_changed)
	if not _connect_matched_transport():
		_fail_matched_connect(NetworkService.last_error)
		return


func _request_matched_seat() -> void:
	NetworkService.team_request_join_matched("ranked" if _match_queue_mode.begins_with("ranked") else "casual")


func _connect_matched_transport() -> bool:
	return NetworkService.team_join(NetworkService.DEFAULT_HOST, NetworkService.DEFAULT_PORT)


func _on_pending_match_reconnect(mode: String, match_uid: String) -> void:
	if _matched_connect_active:
		return
	var player := AccountManager.player_id
	var menu := _menu
	var result: Dictionary = await AccountManager.fetch_match_state()
	if not is_inside_tree() or player != AccountManager.player_id or not is_instance_valid(menu) or _menu != menu:
		return
	var state: Dictionary = (result.get("body", {}) as Dictionary).get("state", {})
	if int(result.get("code", 0)) == 200 and str(state.get("state", "")) == "ready" \
			and str(state.get("match_uid", "")) == match_uid and str(state.get("mode", "")) == mode:
		_match_queue_mode = mode
		_on_match_ready()
	elif is_instance_valid(_menu):
		_menu.show_connection_error("暂时无法恢复原匹配，请稍后重试。" if LocaleManager.get_locale() != "en" else "Cannot restore that match right now. Please retry shortly.")


# 匹配成功之后连不上战斗服务器。
#
# 🔴 **必须自己导航到一个能用的界面。** 原来这两处是
# `if is_instance_valid(_menu): _menu.show_connection_error(...)` ——
# 而从组队房进来时 `_menu` 早被 _clear() 释放了，于是**两条失败路径都是静默的**。
#
# 以前这个洞不太显形：PartyLobby 的 7 秒轮询会把玩家顺手弹回主界面（那正是
# 「匹配成功跳主界面」那个 bug）。2026-10-08 补上 ready 推送之后，它的 `_match_ready`
# 闩会正确落下、轮询停掉 —— 连接失败就变成**卡在一个队伍房间已经不存在的界面上**。
# 所以这一处是那个修复的配套，不是顺手改的。
func _fail_matched_connect(message: String) -> void:
	print("[MATCH_ENTRY] failed attempt=%d reason=%s" % [_matched_connect_attempts, message])
	_disconnect_matched_handlers()
	_matched_connect_generation += 1
	var generation := _matched_connect_generation
	if _matched_connect_active and _matched_connect_attempts < 3:
		get_tree().create_timer(1.0).timeout.connect(func() -> void:
			if _matched_connect_active and generation == _matched_connect_generation:
				_attempt_matched_connect())
		return
	_matched_connect_active = false
	if message == "match_entry_timeout":
		message = "连接对局超时，请点击重新连接重试。" if LocaleManager.get_locale() != "en" else "Match connection timed out. Please use Reconnect to retry."
	if not is_instance_valid(_menu):
		_show_menu()
	if is_instance_valid(_menu) and _menu.has_method("show_connection_error"):
		_menu.show_connection_error(message if message != "" else tr("net_err_connect_generic"))


func _on_matched_session_changed() -> void:
	match NetworkService.state:
		NetworkService.SessionState.READY:
			_disconnect_matched_handlers()
			_watch_matched_lobby()
			print("[MATCH_ENTRY] connected; requesting matched seat")
			_request_matched_seat()
		NetworkService.SessionState.FAILED, NetworkService.SessionState.OFFLINE:
			_disconnect_matched_handlers()
			_fail_matched_connect(NetworkService.last_error)


func _watch_matched_lobby() -> void:
	if not NetworkService.team_lobby_changed.is_connected(_on_matched_lobby_changed):
		NetworkService.team_lobby_changed.connect(_on_matched_lobby_changed)


func _on_matched_lobby_changed() -> void:
	if NetworkService.team_local_slot < 0:
		return
	_matched_connect_active = false
	_matched_connect_generation += 1
	print("[MATCH_ENTRY] seated slot=%d" % NetworkService.team_local_slot)
	_disconnect_matched_handlers()
	# 10.10 bug 第 7 条：匹配成功**不再进自定义房间**（3v3 大厅）。
	# 原先这里显示 Team3v3Lobby（与自定义房间同款界面，座位一个个填满），
	# 用户要求「匹配成功后不进入自定义房间直接开始对局」。
	# 六个人到齐服务器自己会开打（NetworkService._matched_try_start），
	# 所以这里只挂一张等待界面，收到 team_start_requested 直接开局。
	_watch_matched_start()


# 六人座位等满的上限是 90 秒（服务器侧 MATCHED_FILL_TIMEOUT_SEC）。
#
# 🔴 **这个超时的含义和直觉相反，先读懂再改。**
#
# 服务器从建房算 90 秒，客户端从入座起等待更久，给服务端维护 tick 和开局包留余量。
# 不能假定服务器一定先到：同帧建房/入座时，旧客户端会恰好在服务端补 AI 的边界断线。
# 2026-10-30 的线上记录因此出现全房暂时离线、开局后立即被无人在线规则作废。
# 服务端同时保护旧客户端：没有在线真人时保留大厅，等持有效凭证的人回来再补位开局。
#
# 真正会走到这里的只剩一种：**六个人都坐齐、对局已经开打，但开局那条推送没到我**。
# `_rpc_team_start` 是一次性广播，room_state 里的 phase 不会替它补发 —— 唯一能
# 重新问出「我现在该在哪」的是 resume（它按 phase 路由，见 _on_resume_completed）。
#
# 所以到点**不能**把玩家扔回房间界面：那一刻对局正在进行、而他在局里，退出 =
# 跑路（排位要扣信誉分）。先替他重连回对局，连不回去再把选择交给他。
const MATCHED_ENTERING_TIMEOUT_SEC := NetworkService.MATCHED_FILL_TIMEOUT_SEC + 15.0
# 重连进对局的等待上限。超过它还没进去就认为真的回不去了，让玩家自己选。
const MATCHED_REJOIN_TIMEOUT_SEC := 20.0


func _watch_matched_start() -> void:
	_show_matched_entering()
	if not NetworkService.team_start_requested.is_connected(_on_matched_start_requested):
		NetworkService.team_start_requested.connect(_on_matched_start_requested)
	var fallback := Timer.new()
	fallback.one_shot = true
	fallback.wait_time = MATCHED_ENTERING_TIMEOUT_SEC
	fallback.timeout.connect(_on_matched_entering_timeout)
	add_child(fallback)
	fallback.start()


func _on_matched_entering_timeout() -> void:
	if not NetworkService.team_start_requested.is_connected(_on_matched_start_requested):
		return
	NetworkService.team_start_requested.disconnect(_on_matched_start_requested)
	_retry_matched_entering()


# 第一步：替玩家重连回对局。
#
# 这条路**不是**新写的 —— 它就是 app 重开后恢复对局那条（begin_resume_from_disk），
# 结尾落在已经接好的 _on_resume_completed 上，那里按 payload.phase 路由（prep /
# 回放 / 大厅）。所以我这里什么都不用判「该去哪」，问服务器就有答案。
#
# 代价是先断再连：此刻连接其实是好的，只是少了一条开局广播。但座位宽限有 120 秒
# （MATCH_DISCONNECT_GRACE_SEC），两秒的重连窗口远在里面，不会被 AI 顶掉。
func _retry_matched_entering() -> void:
	var rc := SaveManager.load_resumable_reconnect()
	if rc.is_empty():
		# 连凭证都没有（入座时那份 room_state 没落地）——重连无从谈起，直接让他选。
		_show_matched_entering_failed()
		return
	_set_matched_entering_text(tr("match_entering_retry_title"), tr("match_entering_retry_hint"))
	NetworkService.begin_resume_from_disk(str(rc.get("token", "")), str(rc.get("address", "")),
		int(rc.get("port", NetworkService.DEFAULT_PORT)))
	var giveup := Timer.new()
	giveup.one_shot = true
	giveup.wait_time = MATCHED_REJOIN_TIMEOUT_SEC
	giveup.timeout.connect(_on_matched_rejoin_timeout)
	add_child(giveup)
	giveup.start()


# 重连也没把我带进对局。**不自动跳任何地方** —— 退出对局是要扣分的，
# 这个决定必须是玩家按的，不能由一个超时替他按。
func _on_matched_rejoin_timeout() -> void:
	if not is_instance_valid(_matched_entering_column):
		return   # 已经进对局了（_clear() 把挡板连同这个引用一起清了）
	_show_matched_entering_failed()


func _on_matched_start_requested() -> void:
	if NetworkService.team_start_requested.is_connected(_on_matched_start_requested):
		NetworkService.team_start_requested.disconnect(_on_matched_start_requested)
	_on_team3v3_start()


# 10.10 bug 第 7 条：匹配成功后等待六人到齐时的界面。
# 不建场景文件 —— 就一块全屏挡板 + 两行字，避免多一个只在一条路径上用到的 .gd/.tscn。
func _show_matched_entering() -> void:
	_clear()
	_enter_match_flow()
	_set_chat_sound_suppressed(true)
	var cover := Control.new()
	cover.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	# STOP：下面的界面已经 _clear() 掉了，这里再挡一层输入，避免误触。
	cover.mouse_filter = Control.MOUSE_FILTER_STOP
	var veil := ColorRect.new()
	veil.color = Color(0.008, 0.016, 0.031, 0.92)
	veil.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	veil.mouse_filter = Control.MOUSE_FILTER_IGNORE
	cover.add_child(veil)
	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	cover.add_child(center)
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 14)
	center.add_child(column)
	_matched_entering_title = _matched_entering_label(column, tr("match_entering_title"), 34, Color("e8c46a"))
	_matched_entering_hint = _matched_entering_label(column, tr("match_entering_hint"), 18, Color("b8becc"))
	# 两颗按钮只在「进不去了」那一步才出现（_show_matched_entering_failed）。
	# 正常等待期间不给出口：那几十秒里退出就是跑路，不该有一颗随手能按的键。
	_matched_entering_column = column
	add_child(cover)


func _matched_entering_label(column: VBoxContainer, text: String, size: int, color: Color) -> Label:
	var label := Label.new()
	label.text = text
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.add_theme_font_size_override("font_size", size)
	label.add_theme_color_override("font_color", color)
	column.add_child(label)
	return label


func _set_matched_entering_text(title: String, hint: String) -> void:
	if is_instance_valid(_matched_entering_title):
		_matched_entering_title.text = title
	if is_instance_valid(_matched_entering_hint):
		_matched_entering_hint.text = hint


# 进不去了：说实话 + 把选择交给玩家。**这一步不自动导航到任何地方。**
func _show_matched_entering_failed() -> void:
	if not is_instance_valid(_matched_entering_column):
		return
	_set_matched_entering_text(tr("match_entering_failed_title"), tr("match_entering_failed_hint"))
	var row := HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_theme_constant_override("separation", 16)
	_matched_entering_column.add_child(row)

	var retry: Button = MATCHED_ENTERING_BUTTON.instantiate()
	retry.text = tr("match_entering_retry_action")
	retry.pressed.connect(func() -> void:
		row.queue_free()
		_retry_matched_entering())
	row.add_child(retry)

	# 「退出对局」**走已有的确认框**（request_exit_match）：它会按 mode 说清楚
	# 扣不扣信誉分。这一刻对局很可能正在进行，不能给一颗没有代价说明的「返回」。
	var leave: Button = MATCHED_ENTERING_BUTTON.instantiate()
	leave.text = tr("match_entering_leave_action")
	leave.pressed.connect(func() -> void: request_exit_match())
	row.add_child(leave)


func _disconnect_matched_handlers() -> void:
	if NetworkService.session_changed.is_connected(_on_matched_session_changed):
		NetworkService.session_changed.disconnect(_on_matched_session_changed)
	if NetworkService.team_lobby_changed.is_connected(_on_matched_lobby_changed):
		NetworkService.team_lobby_changed.disconnect(_on_matched_lobby_changed)


func _show_team3v3_lobby() -> void:
	_clear()
	ClientFrameBudget.apply(true)
	_enter_match_flow()
	# ★★ 10.11 第 6 条 j：**自定义房间里也要能弹邀请气泡**。
	# 上面 _enter_match_flow() 会让 _invite_popup_suppressed() 判真（那是给备战/战斗/结算
	# 用的），这里补上「人在房间大厅」这一半把它打开 —— 用户真机反馈的
	# 「排位房间已实现，但自定义房间里未能实现在房间内弹出弹窗」就是缺了这一行。
	_in_room_lobby = true
	var lobby := _instantiate_screen("res://scenes/menu/Team3v3Lobby.tscn")
	lobby.start_requested.connect(_on_team3v3_start)
	lobby.back_requested.connect(_on_lobby_back)
	_page_back_route = _on_lobby_back
	lobby.selftest_requested.connect(_show_selftest)
	add_child(lobby)

# 离线自测·单位测试模式(officetest):独立场景,不走备战/回合/存档,
# 返回时还原 team_mode,不在 GameState 留任何痕迹。
func _show_selftest() -> void:
	if not ResourceLoader.exists("res://officetest/OfficeTestScreen.tscn", "PackedScene"):
		push_warning("officetest scene unavailable; keeping current lobby")
		return
	_clear()
	_enter_match_flow()
	_set_chat_sound_suppressed(true)
	_selftest_prev_team_mode = GameState.team_mode
	GameState.team_mode = true
	# load() (not preload) so this optional officetest scene never becomes a
	# parse-time dependency of Main on a cold boot before its .import exists.
	#
	# V3 P1-07：officetest/ 不进 Release 包（见 export_presets.cfg 的
	# exclude_filter）。这条路唯一的生产入口（Team3v3Lobby 的自测按钮）已经
	# 按 OS.is_debug_build() 关掉了，这里再判一次空是防御性的 —— 万一以后
	# 多出第二个入口，不会重演对 null 调 instantiate() 崩溃。
	var packed := load("res://officetest/OfficeTestScreen.tscn") as PackedScene
	if packed == null:
		push_warning("officetest scene unavailable; returning to lobby")
		GameState.team_mode = _selftest_prev_team_mode
		_show_team3v3_lobby()
		return
	var screen: Node = packed.instantiate()
	screen.back_requested.connect(_on_selftest_back)
	_page_back_route = _on_selftest_back
	add_child(screen)

func _on_selftest_back() -> void:
	GameState.team_mode = _selftest_prev_team_mode
	_show_team3v3_lobby()

func _on_lobby_back() -> void:
	if _spectate_active:
		_spectate_cleanup()
	if _lobby_exit_requires_cancel():
		DialogService.info({"owner": self, "body": "Please cancel ready first" if LocaleManager.get_locale() == "en" else "请先取消准备"})
		return
	NetworkService.disconnect_session()
	# 10.11 第 7 条：走出房间就不再是「本地自测」了，别把这个身份带去主菜单。
	NetworkService.offline_selftest = false
	_show_menu()

func _lobby_exit_requires_cancel() -> bool:
	# 观战者：本机的 team_local_slot 借的是被看的那位选手的座位（显示用），他的「已准备」不是观战者的。
	if NetworkService.spectating:
		return false
	if not NetworkService.team_active or NetworkService.can_control_room():
		return false
	var slot := NetworkService.team_local_slot
	var confirmed := slot >= 0 and slot < NetworkService.team_ready.size() and bool(NetworkService.team_ready[slot])
	# 准备请求尚在途也不能退出；取消准备须等待服务器确认后再离开。
	return confirmed or NetworkService.local_ready_intent()

func _show_prep() -> void:
	# 保底：对局已结束（最终局打完）就不再进备战，直接游戏结束界面。
	# 堵住任何"结束后又被导航回备战"的残留路径（配合服务器封顶/不再开回合）。
	if GameState.team_mode and GameState.final_round_played:
		_show_game_over()
		return
	_clear()
	_enter_match_flow()
	_set_chat_sound_suppressed(true)
	_prep = _instantiate_screen("res://scenes/prep/PrepScreen.tscn")
	_prep.battle_requested.connect(_on_battle_requested)
	_prep.leave_match_requested.connect(request_exit_match.bind(""))
	add_child(_prep)
	SaveManager.save_run()

func _show_battle(battle_scene: PackedScene = null) -> void:
	_clear()
	_enter_match_flow()
	_set_chat_sound_suppressed(true)
	var scene := battle_scene if battle_scene != null else _load_screen("res://scenes/battle/BattleScreen.tscn")
	_battle = scene.instantiate()
	_battle.battle_finished.connect(_on_battle_finished)
	add_child(_battle)

var _final_settlement_data: Dictionary = {}

func _show_game_over(local_settlement: Dictionary = {}) -> void:
	_final_settlement_data = (local_settlement if not local_settlement.is_empty() else NetworkService.latest_match_state.get("final_settlement", {})).duplicate(true)
	# Freeze the viewing side while the completed room still owns the local seat.
	_final_settlement_data["local_team"] = int(local_settlement.get("local_team", GameConstants.team_of_slot(NetworkService.team_local_slot)))
	# A terminal match_state carries both the completed round and the next prep cursor.
	var round_source := local_settlement
	if round_source.is_empty() and bool(NetworkService.latest_match_state.get("run_over", false)):
		round_source = NetworkService.latest_match_state
	var completed_round := int(round_source.get("completed_round", 0))
	_final_settlement_data["completed_round"] = completed_round if completed_round > 0 else GameState.round_index
	var completed_replay: Dictionary = _battle._replay_own if is_instance_valid(_battle) else NetworkService.team_replay
	_final_settlement_data["show_details"] = preload("res://scripts/multiplayer/FinalSettlementData.gd").can_show_details(
		_final_settlement_data, NetworkService.latest_match_state if local_settlement.is_empty() else {}, completed_replay)
	# 10.10 bug 第 9 条（用户口径：**保留原队伍房间**，休闲与排位一视同仁）：对局结束，
	# 结算面板要给「返回队伍」，点了回**排队之前那个队伍房间**。房间由后端在「六人确认」
	# 时保留（party.finish_for_match 的 casual / ranked 分支都不关房），所以这里只按 mode
	# 落标记 —— 休闲与排位只差「是否结算积分」，这一条同样适用。
	# 判据只有一处：FinalSettlementData.room_survives_match（与后端同口径）。
	# 不依赖结算包是谁产出的（本地 host / 服务器 latest_match_state 都覆盖）。
	_final_settlement_data["can_return_party"] = preload("res://scripts/multiplayer/FinalSettlementData.gd").room_survives_match(
		str(_final_settlement_data.get("mode", "")))
	# 对局结束：重连凭证作废，避免下次启动误恢复到已结束的房间
	SaveManager.clear_reconnect()
	_clear()
	ClientFrameBudget.apply(true)
	_enter_match_flow()
	# 结算界面仍算「对局中」→ 静音（用户口径：出来大厅才恢复）。
	_set_chat_sound_suppressed(true)
	if str(_final_settlement_data.get("mode", "")) == "ranked" \
		and not str(_final_settlement_data.get("match_uid", "")).is_empty():
		var reward_screen := preload("res://scenes/menu/RankedRewardScreen.gd").new()
		reward_screen.data = _final_settlement_data.duplicate(true)
		reward_screen.confirmed.connect(_on_return_menu_requested)
		reward_screen.details_requested.connect(_show_final_settlement)
		add_child(reward_screen)
		return
	if str(_final_settlement_data.get("mode", "")) in ["casual", "casual_normal"] \
		and not str(_final_settlement_data.get("match_uid", "")).is_empty() and not NetworkService.spectating:
		var reward_screen := preload("res://scenes/menu/RankedRewardScreen.gd").new()
		reward_screen.data = _final_settlement_data.duplicate(true)
		reward_screen.confirmed.connect(_show_game_over_summary)
		add_child(reward_screen)
		return
	_show_game_over_summary()

func _show_game_over_summary() -> void:
	_clear()
	_enter_match_flow()
	_set_chat_sound_suppressed(true)
	var result_screen := preload("res://scenes/menu/GameOverScreen.gd").new()
	result_screen.result_kind = _game_over_kind()
	result_screen.title_text = _game_over_title()
	result_screen.body_text = _game_over_body()
	result_screen.show_details = bool(_final_settlement_data.get("show_details", false))
	result_screen.tutorial_result = GameState.tutorial_mode and TutorialMode.step == TutorialMode.Step.DONE
	result_screen.can_return_room = bool(_final_settlement_data.get("can_return_room", false))
	result_screen.can_return_party = bool(_final_settlement_data.get("can_return_party", false))
	result_screen.details_requested.connect(_show_final_settlement)
	result_screen.return_room_requested.connect(_return_from_settlement)
	result_screen.return_party_requested.connect(_return_to_party_room)
	result_screen.return_menu_requested.connect(_on_return_menu_requested)
	add_child(result_screen)
	if GameState.tutorial_mode and TutorialMode.step == TutorialMode.Step.DONE:
		_tutorial_result_screen = result_screen

func _show_final_settlement() -> void:
	_clear()
	_enter_match_flow()
	_set_chat_sound_suppressed(true)
	var panel := preload("res://scenes/menu/FinalSettlementPanel.gd").new()
	panel.data = _final_settlement_data.duplicate(true)
	panel.return_menu_requested.connect(_on_return_menu_requested)
	panel.return_room_requested.connect(_return_from_settlement)
	# 10.10 bug 第 9 条：排位结算面板的「返回队伍」。
	panel.return_party_requested.connect(_return_to_party_room)
	add_child(panel)
	# 11.16：整局最终结算的详情页按输赢放结算音乐（只在这里放；对局历史里回看详情
	# 走的是 MatchHistoryPanel 自己的弹窗，不经过这里，所以不会响）。
	# 输赢口径与「胜利 / 失败」大字页同一处：_game_over_kind()。平局按失败那首。
	var result_music := MusicService.RESULT_VICTORY_MUSIC if _game_over_kind() == "win" else MusicService.RESULT_DEFEAT_MUSIC
	MusicService.play(result_music)


# 10.10 bug 第 9 条：排位对局结束 → 结算面板「返回队伍」→ 回到排位之前的队伍房间。
#
# 这里的房间是**账号服务器上的 HTTP 房间**（PartyLobby），不是自定义对局那种宿主
# ENet 房间 —— 所以不走 _return_from_settlement / request_settlement_return（那条
# 是宿主 RPC 的「结算返回」）。后端在六人确认时就**保留**了排位房间
# （party.finish_for_match 的 ranked 分支：不关房、只落下排队闸），
# 所以「返回队伍」就是重新打开 PartyLobby：state_of() 会把房间快照整个拉回来，
# 成员、座位、展示宠物都还在。
# _show_party_lobby → _clear() 会顺手把对局的静音闩（ChatService.in_match）落下。
func _return_to_party_room() -> void:
	var mode := str(_final_settlement_data.get("mode", "ranked"))
	# This finished battle no longer owns transport or a reconnect seat.
	SaveManager.clear_reconnect()
	NetworkService.reset()
	GameState.team_mode = false
	_show_party_lobby(mode if not mode.is_empty() else "ranked", "", true)

func _return_from_settlement() -> void:
	if str(_final_settlement_data.get("mode", "")) in ["ranked", "casual"]:
		_return_to_party_room()
		return
	if not NetworkService.settlement_returned.is_connected(_on_settlement_returned):
		NetworkService.settlement_returned.connect(_on_settlement_returned)
	NetworkService.request_settlement_return()

func _on_settlement_returned(ok: bool) -> void:
	if NetworkService.settlement_returned.is_connected(_on_settlement_returned):
		NetworkService.settlement_returned.disconnect(_on_settlement_returned)
	if not ok:
		var reason := NetworkService.settlement_return_error
		if _spectate_active:
			_spectate_cleanup()
		_on_return_menu_requested()
		if not reason.is_empty():
			preload("res://ui/components/GloryToast.gd").show_text(NetworkService.custom_room_error_text(reason, LocaleManager.get_locale().begins_with("en")))
		return
	SaveManager.clear_reconnect()
	GameState.reset_run()
	if NetworkService.spectating:
		_spectate_screen = "lobby"
		_spectate_replays = {}
	_set_chat_sound_suppressed(false)
	_show_team3v3_lobby()

func _on_team_host_requested() -> void:
	# Debug-only local host. Production Android clients connect to the VPS.
	if NetworkService.team_host(NetworkService.DEFAULT_PORT):
		_show_team3v3_lobby()
	elif is_instance_valid(_menu) and _menu.has_method("show_connection_error"):
		_menu.show_connection_error(NetworkService.last_error)

func _on_team_join_requested(address: String = NetworkService.DEFAULT_HOST) -> void:
	if not await NetworkService.allow_new_match():
		return
	# Client-side production path: connect to the dedicated ENet server.
	# 开始新游戏 = 放弃上一场：清本地重连凭证，并让服务器把旧座位交给 AI
	# （若旧房间还有其他玩家；没人就靠超时自清）。之后从此连不回旧局。
	var rc := SaveManager.load_reconnect()
	var abandon_token := str(rc.get("token", ""))
	SaveManager.clear_reconnect()
	if not NetworkService.team_join(address, NetworkService.DEFAULT_PORT):
		if is_instance_valid(_menu) and _menu.has_method("show_connection_error"):
			_menu.show_connection_error(NetworkService.last_error)
		return
	if is_instance_valid(_menu) and _menu.has_method("show_connecting"):
		_menu.show_connecting()
	# 记下要放弃的旧座位 token，连上后由 NetworkService 发 abandon
	NetworkService.pending_abandon_token = abandon_token
	if not NetworkService.session_changed.is_connected(_on_pending_join_session_changed):
		NetworkService.session_changed.connect(_on_pending_join_session_changed)

func _on_pending_join_session_changed() -> void:
	match NetworkService.state:
		NetworkService.SessionState.READY:
			NetworkService.session_changed.disconnect(_on_pending_join_session_changed)
			_show_team3v3_lobby()
		NetworkService.SessionState.FAILED, NetworkService.SessionState.OFFLINE:
			NetworkService.session_changed.disconnect(_on_pending_join_session_changed)
			if is_instance_valid(_menu) and _menu.has_method("show_connection_error"):
				_menu.show_connection_error(NetworkService.last_error if NetworkService.last_error != "" else "连接失败")

func _on_team_room_list_requested() -> void:
	AsyncActionController.record_input_received(ROOM_LIST_ACTION, ROOM_LIST_CONTROL_ID)
	_start_room_list_action()

func _on_team_room_create_requested() -> void:
	AsyncActionController.record_input_received(CREATE_ROOM_ACTION, CREATE_ROOM_CONTROL_ID)
	_start_create_room_action()

func _on_team_room_join_requested(room_id: int) -> void:
	AsyncActionController.record_input_received(JOIN_ROOM_ACTION, JOIN_ROOM_CONTROL_ID)
	_start_join_room_action(room_id)

func _on_public_token_generate_requested() -> void:
	AsyncActionController.record_input_received(PUBLIC_TOKEN_ACTION, PUBLIC_TOKEN_CONTROL_ID)
	_start_public_token_action()

func _on_public_token_resume_requested(token_id: String) -> void:
	AsyncActionController.record_input_received(
		SHORT_CODE_RESUME_ACTION, SHORT_CODE_RESUME_CONTROL_ID)
	_start_short_code_resume_action(token_id)


# First C-10 migration: public-token generation owns a request identity instead
# of sharing the legacy string-valued pending slot with four unrelated actions.
# The wire protocol is unchanged; only client-side lifecycle/late-result handling
# moves under AsyncActionController.
func _start_public_token_action() -> void:
	_supersede_other_team_action(PUBLIC_TOKEN_ACTION)
	var owner: Object = _menu if _menu != null and is_instance_valid(_menu) else self
	var request_id := AsyncActionController.begin(PUBLIC_TOKEN_ACTION, {
		"owner": owner,
		"control_id": PUBLIC_TOKEN_CONTROL_ID,
		"timeout_msec": PUBLIC_TOKEN_TIMEOUT_MSEC,
		"cancellable": true,
		"stage": "connect",
	})
	if request_id.is_empty():
		return
	# begin() deliberately returns the current id for duplicate presses. Do not
	# turn that accepted action into another network request.
	if request_id == _public_token_request_id \
			and AsyncActionController.is_current(request_id):
		return
	_public_token_request_id = request_id
	_public_token_waiting_for_session = false
	_disconnect_public_token_session_handler()
	AsyncActionController.mark_pending(request_id)
	if is_instance_valid(_menu):
		_menu.show_connecting()

	var target_port := NetworkService.DEFAULT_PORT
	NetworkService._net_log("public token action request=%s port=%d active=%s state=%d slot=%d" % [
		request_id, target_port, str(NetworkService.team_active),
		int(NetworkService.state), int(NetworkService.team_local_slot)])
	if NetworkService.team_active and NetworkService.remote_port != target_port:
		NetworkService.disconnect_session()
	elif NetworkService.team_active \
			and NetworkService.state == NetworkService.SessionState.READY \
			and NetworkService.team_local_slot < 0:
		_dispatch_public_token_request(request_id)
		return
	if NetworkService.team_active and NetworkService.team_local_slot >= 0:
		NetworkService.disconnect_session()
	if not NetworkService.team_join(NetworkService.DEFAULT_HOST, target_port):
		AsyncActionController.fail(request_id, "TOKEN_CONNECT_START_FAILED", true)
		if is_instance_valid(_menu):
			_menu.show_connection_error(NetworkService.last_error)
		return
	_public_token_waiting_for_session = true
	if not NetworkService.session_changed.is_connected(_on_public_token_session_changed):
		NetworkService.session_changed.connect(_on_public_token_session_changed)


func _on_public_token_session_changed() -> void:
	var request_id := _public_token_request_id
	if request_id.is_empty() or not AsyncActionController.is_current(request_id):
		_disconnect_public_token_session_handler()
		return
	match NetworkService.state:
		NetworkService.SessionState.READY:
			_dispatch_public_token_request(request_id)
		NetworkService.SessionState.FAILED, NetworkService.SessionState.OFFLINE:
			_disconnect_public_token_session_handler()
			AsyncActionController.fail(request_id, "TOKEN_CONNECT_FAILED", true)
			if is_instance_valid(_menu):
				var message := NetworkService.last_error if NetworkService.last_error != "" else tr("net_err_connect_generic")
				_menu.show_connection_error(message)


func _dispatch_public_token_request(request_id: String) -> void:
	if request_id != _public_token_request_id \
			or not AsyncActionController.is_current(request_id):
		return
	_disconnect_public_token_session_handler()
	AsyncActionController.update_context(request_id, {"stage": "request_token"})
	if OS.is_debug_build() and _public_token_request_check_hook.is_valid():
		public_token_request_check_requested.emit(request_id)
		return
	NetworkService.team_request_public_token()


func _disconnect_public_token_session_handler() -> void:
	_public_token_waiting_for_session = false
	if NetworkService.session_changed.is_connected(_on_public_token_session_changed):
		NetworkService.session_changed.disconnect(_on_public_token_session_changed)


func _on_async_action_state_changed(
	action: String,
	request_id: String,
	state: String,
	_snapshot: Dictionary
) -> void:
	if action == SHORT_CODE_RESUME_ACTION:
		_on_short_code_resume_action_state_changed(request_id, state)
		return
	if action == JOIN_ROOM_ACTION:
		_on_join_room_action_state_changed(request_id, state)
		return
	if action == CREATE_ROOM_ACTION:
		_on_create_room_action_state_changed(request_id, state)
		return
	if action == ROOM_LIST_ACTION:
		_on_room_list_action_state_changed(request_id, state)
		return
	if action != PUBLIC_TOKEN_ACTION or request_id != _public_token_request_id:
		return
	match state:
		AsyncActionController.STATE_SUCCEEDED, AsyncActionController.STATE_FAILED:
			_disconnect_public_token_session_handler()
		AsyncActionController.STATE_TIMED_OUT:
			var was_connecting := _public_token_waiting_for_session
			_disconnect_public_token_session_handler()
			if was_connecting:
				NetworkService.disconnect_session()
			if is_instance_valid(_menu):
				_menu.show_connection_error(tr("net_err_timeout") % [
					NetworkService.DEFAULT_HOST, NetworkService.DEFAULT_PORT])
		AsyncActionController.STATE_CANCELLED:
			var was_connecting := _public_token_waiting_for_session
			_disconnect_public_token_session_handler()
			if was_connecting:
				NetworkService.disconnect_session()


# Debug-only seams let the production wiring gate drive all terminal paths
# without opening a socket or exposing a fake endpoint in release builds.
func set_public_token_request_check_hook(hook: Callable) -> bool:
	if not OS.is_debug_build():
		return false
	if _public_token_request_check_hook.is_valid() \
			and public_token_request_check_requested.is_connected(_public_token_request_check_hook):
		public_token_request_check_requested.disconnect(_public_token_request_check_hook)
	_public_token_request_check_hook = hook
	if _public_token_request_check_hook.is_valid():
		public_token_request_check_requested.connect(_public_token_request_check_hook)
	return true


func set_public_token_menu_for_check(menu: Control) -> bool:
	if not OS.is_debug_build():
		return false
	_menu = menu
	return true


func public_token_request_id_for_check() -> String:
	return _public_token_request_id if OS.is_debug_build() else ""


# Second C-10 migration. Room-list refresh has its own request identity so a
# closed/replaced menu cannot be updated by a late server list.
func _start_room_list_action() -> void:
	_supersede_other_team_action(ROOM_LIST_ACTION)
	var owner: Object = _menu if _menu != null and is_instance_valid(_menu) else self
	var request_id := AsyncActionController.begin(ROOM_LIST_ACTION, {
		"owner": owner,
		"control_id": ROOM_LIST_CONTROL_ID,
		"timeout_msec": ROOM_LIST_TIMEOUT_MSEC,
		"cancellable": true,
		"stage": "connect",
	})
	if request_id.is_empty():
		return
	if request_id == _room_list_request_id \
			and AsyncActionController.is_current(request_id):
		return
	_room_list_request_id = request_id
	_room_list_waiting_for_session = false
	_disconnect_room_list_session_handler()
	AsyncActionController.mark_pending(request_id)
	if is_instance_valid(_menu):
		_menu.show_connecting()

	var target_port := NetworkService.DEFAULT_PORT
	NetworkService._net_log("room list action request=%s port=%d active=%s state=%d slot=%d" % [
		request_id, target_port, str(NetworkService.team_active),
		int(NetworkService.state), int(NetworkService.team_local_slot)])
	if NetworkService.team_active and NetworkService.remote_port != target_port:
		NetworkService.disconnect_session()
	elif NetworkService.team_active \
			and NetworkService.state == NetworkService.SessionState.READY \
			and NetworkService.team_local_slot < 0:
		_dispatch_room_list_request(request_id)
		return
	if NetworkService.team_active and NetworkService.team_local_slot >= 0:
		NetworkService.disconnect_session()
	if not NetworkService.team_join(NetworkService.DEFAULT_HOST, target_port):
		AsyncActionController.fail(request_id, "ROOM_LIST_CONNECT_START_FAILED", true)
		if is_instance_valid(_menu):
			_menu.show_connection_error(NetworkService.last_error)
		return
	_room_list_waiting_for_session = true
	if not NetworkService.session_changed.is_connected(_on_room_list_session_changed):
		NetworkService.session_changed.connect(_on_room_list_session_changed)


func _on_room_list_session_changed() -> void:
	var request_id := _room_list_request_id
	if request_id.is_empty() or not AsyncActionController.is_current(request_id):
		_disconnect_room_list_session_handler()
		return
	match NetworkService.state:
		NetworkService.SessionState.READY:
			_dispatch_room_list_request(request_id)
		NetworkService.SessionState.FAILED, NetworkService.SessionState.OFFLINE:
			_disconnect_room_list_session_handler()
			AsyncActionController.fail(request_id, "ROOM_LIST_CONNECT_FAILED", true)
			if is_instance_valid(_menu):
				var message := NetworkService.last_error if NetworkService.last_error != "" else tr("net_err_connect_generic")
				_menu.show_connection_error(message)


func _dispatch_room_list_request(request_id: String) -> void:
	if request_id != _room_list_request_id \
			or not AsyncActionController.is_current(request_id):
		return
	_disconnect_room_list_session_handler()
	AsyncActionController.update_context(request_id, {"stage": "request_room_list"})
	if OS.is_debug_build() and _room_list_request_check_hook.is_valid():
		room_list_request_check_requested.emit(request_id)
		return
	NetworkService.team_request_room_list()


func _disconnect_room_list_session_handler() -> void:
	_room_list_waiting_for_session = false
	if NetworkService.session_changed.is_connected(_on_room_list_session_changed):
		NetworkService.session_changed.disconnect(_on_room_list_session_changed)


func _on_room_list_action_state_changed(request_id: String, state: String) -> void:
	if request_id != _room_list_request_id:
		return
	match state:
		AsyncActionController.STATE_SUCCEEDED, AsyncActionController.STATE_FAILED:
			_disconnect_room_list_session_handler()
		AsyncActionController.STATE_TIMED_OUT:
			var was_connecting := _room_list_waiting_for_session
			_disconnect_room_list_session_handler()
			if was_connecting:
				NetworkService.disconnect_session()
			if is_instance_valid(_menu):
				_menu.show_connection_error(tr("net_err_timeout") % [
					NetworkService.DEFAULT_HOST, NetworkService.DEFAULT_PORT])
		AsyncActionController.STATE_CANCELLED:
			var was_connecting := _room_list_waiting_for_session
			_disconnect_room_list_session_handler()
			if was_connecting:
				NetworkService.disconnect_session()


func set_room_list_request_check_hook(hook: Callable) -> bool:
	if not OS.is_debug_build():
		return false
	if _room_list_request_check_hook.is_valid() \
			and room_list_request_check_requested.is_connected(_room_list_request_check_hook):
		room_list_request_check_requested.disconnect(_room_list_request_check_hook)
	_room_list_request_check_hook = hook
	if _room_list_request_check_hook.is_valid():
		room_list_request_check_requested.connect(_room_list_request_check_hook)
	return true


func set_team_menu_for_check(menu: Control) -> bool:
	if not OS.is_debug_build():
		return false
	_menu = menu
	return true


func room_list_request_id_for_check() -> String:
	return _room_list_request_id if OS.is_debug_build() else ""


# Third C-10 migration. Creating a room is state-changing, so cancellation or a
# deadline also tears down the transport after dispatch; that prevents a late
# slot assignment from leaving the player inside a room after the UI abandoned
# the request. The server protocol and create-room RPC remain unchanged.
func _start_create_room_action() -> void:
	if not await NetworkService.allow_new_match():
		return
	_supersede_other_team_action(CREATE_ROOM_ACTION)
	var owner: Object = _menu if _menu != null and is_instance_valid(_menu) else self
	var request_id := AsyncActionController.begin(CREATE_ROOM_ACTION, {
		"owner": owner,
		"control_id": CREATE_ROOM_CONTROL_ID,
		"timeout_msec": CREATE_ROOM_TIMEOUT_MSEC,
		"cancellable": true,
		"stage": "connect",
	})
	if request_id.is_empty():
		return
	if request_id == _create_room_request_id \
			and AsyncActionController.is_current(request_id):
		return
	_create_room_request_id = request_id
	_create_room_waiting_for_session = false
	_create_room_request_dispatched = false
	_disconnect_create_room_handlers()
	AsyncActionController.mark_pending(request_id)
	if is_instance_valid(_menu):
		_menu.show_connecting()

	var target_port := NetworkService.DEFAULT_PORT
	NetworkService._net_log("create room action request=%s port=%d active=%s state=%d slot=%d" % [
		request_id, target_port, str(NetworkService.team_active),
		int(NetworkService.state), int(NetworkService.team_local_slot)])
	if NetworkService.team_active and NetworkService.remote_port != target_port:
		NetworkService.disconnect_session()
	elif NetworkService.team_active \
			and NetworkService.state == NetworkService.SessionState.READY \
			and NetworkService.team_local_slot < 0:
		_dispatch_create_room_request(request_id)
		return
	if NetworkService.team_active and NetworkService.team_local_slot >= 0:
		NetworkService.disconnect_session()
	if not NetworkService.team_join(NetworkService.DEFAULT_HOST, target_port):
		AsyncActionController.fail(request_id, "CREATE_ROOM_CONNECT_START_FAILED", true)
		if is_instance_valid(_menu):
			_menu.show_connection_error(NetworkService.last_error)
		return
	_create_room_waiting_for_session = true
	if not NetworkService.session_changed.is_connected(_on_create_room_session_changed):
		NetworkService.session_changed.connect(_on_create_room_session_changed)


func _on_create_room_session_changed() -> void:
	var request_id := _create_room_request_id
	if request_id.is_empty() or not AsyncActionController.is_current(request_id):
		_disconnect_create_room_handlers()
		return
	match NetworkService.state:
		NetworkService.SessionState.READY:
			_dispatch_create_room_request(request_id)
		NetworkService.SessionState.FAILED, NetworkService.SessionState.OFFLINE:
			_disconnect_create_room_handlers()
			AsyncActionController.fail(request_id, "CREATE_ROOM_CONNECT_FAILED", true)
			if is_instance_valid(_menu):
				var message := NetworkService.last_error if NetworkService.last_error != "" else tr("net_err_connect_generic")
				_menu.show_connection_error(message)


func _dispatch_create_room_request(request_id: String) -> void:
	if request_id != _create_room_request_id \
			or not AsyncActionController.is_current(request_id):
		return
	_disconnect_create_room_session_handler()
	_create_room_request_dispatched = true
	AsyncActionController.update_context(request_id, {"stage": "request_create_room"})
	if not NetworkService.team_lobby_changed.is_connected(_on_create_room_lobby_changed):
		NetworkService.team_lobby_changed.connect(_on_create_room_lobby_changed)
	if OS.is_debug_build() and _create_room_request_check_hook.is_valid():
		create_room_request_check_requested.emit(request_id)
		return
	NetworkService.team_request_create_room()


func _on_create_room_lobby_changed() -> void:
	if NetworkService.team_local_slot < 0:
		return
	var request_id := _create_room_request_id
	if request_id.is_empty() or not AsyncActionController.is_current(request_id):
		_disconnect_create_room_handlers()
		return
	if not AsyncActionController.succeed(request_id):
		return
	if OS.is_debug_build() and _create_room_navigation_check_hook.is_valid():
		create_room_navigation_check_requested.emit(request_id)
		return
	_show_team3v3_lobby()


func _disconnect_create_room_session_handler() -> void:
	_create_room_waiting_for_session = false
	if NetworkService.session_changed.is_connected(_on_create_room_session_changed):
		NetworkService.session_changed.disconnect(_on_create_room_session_changed)


func _disconnect_create_room_handlers() -> void:
	_disconnect_create_room_session_handler()
	if NetworkService.team_lobby_changed.is_connected(_on_create_room_lobby_changed):
		NetworkService.team_lobby_changed.disconnect(_on_create_room_lobby_changed)


func _on_create_room_action_state_changed(request_id: String, state: String) -> void:
	if request_id != _create_room_request_id:
		return
	match state:
		AsyncActionController.STATE_SUCCEEDED, AsyncActionController.STATE_FAILED:
			_disconnect_create_room_handlers()
			_create_room_request_dispatched = false
		AsyncActionController.STATE_TIMED_OUT:
			var must_disconnect := _create_room_waiting_for_session \
				or _create_room_request_dispatched
			_disconnect_create_room_handlers()
			_create_room_request_dispatched = false
			if must_disconnect:
				NetworkService.disconnect_session()
			if is_instance_valid(_menu):
				_menu.show_connection_error(tr("net_err_timeout") % [
					NetworkService.DEFAULT_HOST, NetworkService.DEFAULT_PORT])
		AsyncActionController.STATE_CANCELLED:
			var must_disconnect := _create_room_waiting_for_session \
				or _create_room_request_dispatched
			_disconnect_create_room_handlers()
			_create_room_request_dispatched = false
			if must_disconnect:
				NetworkService.disconnect_session()


func set_create_room_request_check_hook(hook: Callable) -> bool:
	if not OS.is_debug_build():
		return false
	if _create_room_request_check_hook.is_valid() \
			and create_room_request_check_requested.is_connected(_create_room_request_check_hook):
		create_room_request_check_requested.disconnect(_create_room_request_check_hook)
	_create_room_request_check_hook = hook
	if _create_room_request_check_hook.is_valid():
		create_room_request_check_requested.connect(_create_room_request_check_hook)
	return true


func set_create_room_navigation_check_hook(hook: Callable) -> bool:
	if not OS.is_debug_build():
		return false
	if _create_room_navigation_check_hook.is_valid() \
			and create_room_navigation_check_requested.is_connected(_create_room_navigation_check_hook):
		create_room_navigation_check_requested.disconnect(_create_room_navigation_check_hook)
	_create_room_navigation_check_hook = hook
	if _create_room_navigation_check_hook.is_valid():
		create_room_navigation_check_requested.connect(_create_room_navigation_check_hook)
	return true


func create_room_request_id_for_check() -> String:
	return _create_room_request_id if OS.is_debug_build() else ""


# Fourth C-10 migration. The room id determines the dedicated-server shard, so
# both id and port are snapshotted for the request instead of reading a mutable
# shared pending slot after an asynchronous connect.
func _start_join_room_action(room_id: int) -> void:
	if not await NetworkService.allow_new_match():
		return
	if room_id <= 0:
		return
	_supersede_other_team_action(JOIN_ROOM_ACTION)
	var owner: Object = _menu if _menu != null and is_instance_valid(_menu) else self
	var request_id := AsyncActionController.begin(JOIN_ROOM_ACTION, {
		"owner": owner,
		"control_id": JOIN_ROOM_CONTROL_ID,
		"timeout_msec": JOIN_ROOM_TIMEOUT_MSEC,
		"cancellable": true,
		"stage": "connect",
		"room_id": room_id,
		"target_port": NetworkConfig.port_of_room(room_id),
	})
	if request_id.is_empty():
		return
	if request_id == _join_room_request_id \
			and AsyncActionController.is_current(request_id):
		return
	_join_room_request_id = request_id
	_join_room_id = room_id
	_join_room_target_port = NetworkConfig.port_of_room(room_id)
	_join_room_waiting_for_session = false
	_join_room_request_dispatched = false
	_disconnect_join_room_handlers()
	AsyncActionController.mark_pending(request_id)
	if is_instance_valid(_menu):
		_menu.show_connecting()

	NetworkService._net_log("join room action request=%s room=%d port=%d active=%s state=%d slot=%d" % [
		request_id, _join_room_id, _join_room_target_port,
		str(NetworkService.team_active), int(NetworkService.state),
		int(NetworkService.team_local_slot)])
	if NetworkService.team_active and NetworkService.remote_port != _join_room_target_port:
		NetworkService.disconnect_session()
	elif NetworkService.team_active \
			and NetworkService.state == NetworkService.SessionState.READY \
			and NetworkService.team_local_slot < 0:
		_dispatch_join_room_request(request_id)
		return
	if NetworkService.team_active and NetworkService.team_local_slot >= 0:
		NetworkService.disconnect_session()
	if not NetworkService.team_join(NetworkService.DEFAULT_HOST, _join_room_target_port):
		AsyncActionController.fail(request_id, "JOIN_ROOM_CONNECT_START_FAILED", true)
		if is_instance_valid(_menu):
			_menu.show_connection_error(NetworkService.last_error)
		return
	_join_room_waiting_for_session = true
	if not NetworkService.session_changed.is_connected(_on_join_room_session_changed):
		NetworkService.session_changed.connect(_on_join_room_session_changed)


func _on_join_room_session_changed() -> void:
	var request_id := _join_room_request_id
	if request_id.is_empty() or not AsyncActionController.is_current(request_id):
		_disconnect_join_room_handlers()
		return
	match NetworkService.state:
		NetworkService.SessionState.READY:
			_dispatch_join_room_request(request_id)
		NetworkService.SessionState.FAILED, NetworkService.SessionState.OFFLINE:
			_disconnect_join_room_handlers()
			AsyncActionController.fail(request_id, "JOIN_ROOM_CONNECT_FAILED", true)
			if is_instance_valid(_menu):
				var message := NetworkService.last_error if NetworkService.last_error != "" else tr("net_err_connect_generic")
				_menu.show_connection_error(message)


func _dispatch_join_room_request(request_id: String) -> void:
	if request_id != _join_room_request_id \
			or not AsyncActionController.is_current(request_id):
		return
	_disconnect_join_room_session_handler()
	_join_room_request_dispatched = true
	AsyncActionController.update_context(request_id, {
		"stage": "request_join_room",
		"room_id": _join_room_id,
		"target_port": _join_room_target_port,
	})
	if not NetworkService.team_lobby_changed.is_connected(_on_join_room_lobby_changed):
		NetworkService.team_lobby_changed.connect(_on_join_room_lobby_changed)
	if OS.is_debug_build() and _join_room_request_check_hook.is_valid():
		join_room_request_check_requested.emit(
			request_id, _join_room_id, _join_room_target_port)
		return
	NetworkService.team_request_join_room(_join_room_id)


func _on_join_room_lobby_changed() -> void:
	if NetworkService.team_local_slot < 0:
		return
	var request_id := _join_room_request_id
	if request_id.is_empty() or not AsyncActionController.is_current(request_id):
		_disconnect_join_room_handlers()
		return
	if not AsyncActionController.succeed(request_id):
		return
	if OS.is_debug_build() and _join_room_navigation_check_hook.is_valid():
		join_room_navigation_check_requested.emit(request_id)
		return
	_show_team3v3_lobby()


func _disconnect_join_room_session_handler() -> void:
	_join_room_waiting_for_session = false
	if NetworkService.session_changed.is_connected(_on_join_room_session_changed):
		NetworkService.session_changed.disconnect(_on_join_room_session_changed)


func _disconnect_join_room_handlers() -> void:
	_disconnect_join_room_session_handler()
	if NetworkService.team_lobby_changed.is_connected(_on_join_room_lobby_changed):
		NetworkService.team_lobby_changed.disconnect(_on_join_room_lobby_changed)


func _on_join_room_action_state_changed(request_id: String, state: String) -> void:
	if request_id != _join_room_request_id:
		return
	match state:
		AsyncActionController.STATE_SUCCEEDED, AsyncActionController.STATE_FAILED:
			_disconnect_join_room_handlers()
			_join_room_request_dispatched = false
		AsyncActionController.STATE_TIMED_OUT:
			var must_disconnect := _join_room_waiting_for_session \
				or _join_room_request_dispatched
			_disconnect_join_room_handlers()
			_join_room_request_dispatched = false
			if must_disconnect:
				NetworkService.disconnect_session()
			if is_instance_valid(_menu):
				_menu.show_connection_error(tr("net_err_timeout") % [
					NetworkService.DEFAULT_HOST, _join_room_target_port])
		AsyncActionController.STATE_CANCELLED:
			var must_disconnect := _join_room_waiting_for_session \
				or _join_room_request_dispatched
			_disconnect_join_room_handlers()
			_join_room_request_dispatched = false
			if must_disconnect:
				NetworkService.disconnect_session()


func set_join_room_request_check_hook(hook: Callable) -> bool:
	if not OS.is_debug_build():
		return false
	if _join_room_request_check_hook.is_valid() \
			and join_room_request_check_requested.is_connected(_join_room_request_check_hook):
		join_room_request_check_requested.disconnect(_join_room_request_check_hook)
	_join_room_request_check_hook = hook
	if _join_room_request_check_hook.is_valid():
		join_room_request_check_requested.connect(_join_room_request_check_hook)
	return true


func set_join_room_navigation_check_hook(hook: Callable) -> bool:
	if not OS.is_debug_build():
		return false
	if _join_room_navigation_check_hook.is_valid() \
			and join_room_navigation_check_requested.is_connected(_join_room_navigation_check_hook):
		join_room_navigation_check_requested.disconnect(_join_room_navigation_check_hook)
	_join_room_navigation_check_hook = hook
	if _join_room_navigation_check_hook.is_valid():
		join_room_navigation_check_requested.connect(_join_room_navigation_check_hook)
	return true


func join_room_request_id_for_check() -> String:
	return _join_room_request_id if OS.is_debug_build() else ""


# Fifth C-10 migration. The player-visible short code is normalized once and
# kept only in this private request path; it is never placed in AsyncAction's
# public snapshot or diagnostic breadcrumbs.
func _start_short_code_resume_action(raw_token_id: String) -> void:
	var token_id := raw_token_id.strip_edges().to_upper()
	if token_id.is_empty():
		return
	_supersede_other_team_action(SHORT_CODE_RESUME_ACTION)
	var owner: Object = _menu if _menu != null and is_instance_valid(_menu) else self
	var request_id := AsyncActionController.begin(SHORT_CODE_RESUME_ACTION, {
		"owner": owner,
		"control_id": SHORT_CODE_RESUME_CONTROL_ID,
		"timeout_msec": SHORT_CODE_RESUME_TIMEOUT_MSEC,
		"cancellable": true,
		"stage": "connect",
	})
	if request_id.is_empty():
		return
	if request_id == _short_code_resume_request_id \
			and AsyncActionController.is_current(request_id):
		return
	_short_code_resume_request_id = request_id
	_short_code_resume_token = token_id
	_short_code_resume_waiting_for_session = false
	_short_code_resume_request_dispatched = false
	_short_code_resume_ignore_late_result = false
	_disconnect_short_code_resume_session_handler()
	AsyncActionController.mark_pending(request_id)
	if is_instance_valid(_menu):
		_menu.show_connecting()

	var target_port := NetworkService.DEFAULT_PORT
	NetworkService._net_log("short code resume action request=%s port=%d active=%s state=%d slot=%d" % [
		request_id, target_port, str(NetworkService.team_active),
		int(NetworkService.state), int(NetworkService.team_local_slot)])
	if NetworkService.team_active and NetworkService.remote_port != target_port:
		NetworkService.disconnect_session()
	elif NetworkService.team_active \
			and NetworkService.state == NetworkService.SessionState.READY \
			and NetworkService.team_local_slot < 0:
		_dispatch_short_code_resume_request(request_id)
		return
	if NetworkService.team_active and NetworkService.team_local_slot >= 0:
		NetworkService.disconnect_session()
	if not NetworkService.team_join(NetworkService.DEFAULT_HOST, target_port):
		AsyncActionController.fail(request_id, "SHORT_CODE_CONNECT_START_FAILED", true)
		if is_instance_valid(_menu):
			_menu.show_connection_error(NetworkService.last_error)
		return
	_short_code_resume_waiting_for_session = true
	if not NetworkService.session_changed.is_connected(_on_short_code_resume_session_changed):
		NetworkService.session_changed.connect(_on_short_code_resume_session_changed)


func _on_short_code_resume_session_changed() -> void:
	var request_id := _short_code_resume_request_id
	if request_id.is_empty() or not AsyncActionController.is_current(request_id):
		_disconnect_short_code_resume_session_handler()
		return
	match NetworkService.state:
		NetworkService.SessionState.READY:
			_dispatch_short_code_resume_request(request_id)
		NetworkService.SessionState.FAILED, NetworkService.SessionState.OFFLINE:
			_disconnect_short_code_resume_session_handler()
			AsyncActionController.fail(request_id, "SHORT_CODE_CONNECT_FAILED", true)
			if is_instance_valid(_menu):
				var message := NetworkService.last_error if NetworkService.last_error != "" else tr("net_err_connect_generic")
				_menu.show_connection_error(message)


func _dispatch_short_code_resume_request(request_id: String) -> void:
	if request_id != _short_code_resume_request_id \
			or not AsyncActionController.is_current(request_id):
		return
	_disconnect_short_code_resume_session_handler()
	_short_code_resume_request_dispatched = true
	AsyncActionController.update_context(request_id, {"stage": "request_short_code_resume"})
	if OS.is_debug_build() and _short_code_resume_request_check_hook.is_valid():
		short_code_resume_request_check_requested.emit(request_id, _short_code_resume_token)
		return
	NetworkService.team_request_public_resume(_short_code_resume_token)


func _disconnect_short_code_resume_session_handler() -> void:
	_short_code_resume_waiting_for_session = false
	if NetworkService.session_changed.is_connected(_on_short_code_resume_session_changed):
		NetworkService.session_changed.disconnect(_on_short_code_resume_session_changed)


func _on_short_code_resume_action_state_changed(request_id: String, state: String) -> void:
	if request_id != _short_code_resume_request_id:
		return
	match state:
		AsyncActionController.STATE_SUCCEEDED, AsyncActionController.STATE_FAILED:
			_disconnect_short_code_resume_session_handler()
			_short_code_resume_request_dispatched = false
			# The transport result has no request id. Ignore one duplicate/late copy
			# after settlement so it cannot fall through into the manual reconnect path.
			_short_code_resume_ignore_late_result = true
		AsyncActionController.STATE_TIMED_OUT:
			var must_disconnect := _short_code_resume_waiting_for_session \
				or _short_code_resume_request_dispatched
			_disconnect_short_code_resume_session_handler()
			_short_code_resume_request_dispatched = false
			_short_code_resume_ignore_late_result = true
			if must_disconnect:
				NetworkService.disconnect_session()
			if is_instance_valid(_menu):
				_menu.show_connection_error(tr("net_err_timeout") % [
					NetworkService.DEFAULT_HOST, NetworkService.DEFAULT_PORT])
		AsyncActionController.STATE_CANCELLED:
			var must_disconnect := _short_code_resume_waiting_for_session \
				or _short_code_resume_request_dispatched
			_disconnect_short_code_resume_session_handler()
			_short_code_resume_request_dispatched = false
			_short_code_resume_ignore_late_result = true
			if must_disconnect:
				NetworkService.disconnect_session()


func set_short_code_resume_request_check_hook(hook: Callable) -> bool:
	if not OS.is_debug_build():
		return false
	if _short_code_resume_request_check_hook.is_valid() \
			and short_code_resume_request_check_requested.is_connected(_short_code_resume_request_check_hook):
		short_code_resume_request_check_requested.disconnect(_short_code_resume_request_check_hook)
	_short_code_resume_request_check_hook = hook
	if _short_code_resume_request_check_hook.is_valid():
		short_code_resume_request_check_requested.connect(_short_code_resume_request_check_hook)
	return true


func set_short_code_resume_result_check_hook(hook: Callable) -> bool:
	if not OS.is_debug_build():
		return false
	if _short_code_resume_result_check_hook.is_valid() \
			and short_code_resume_result_check_requested.is_connected(_short_code_resume_result_check_hook):
		short_code_resume_result_check_requested.disconnect(_short_code_resume_result_check_hook)
	_short_code_resume_result_check_hook = hook
	if _short_code_resume_result_check_hook.is_valid():
		short_code_resume_result_check_requested.connect(_short_code_resume_result_check_hook)
	return true


func short_code_resume_request_id_for_check() -> String:
	return _short_code_resume_request_id if OS.is_debug_build() else ""


# The server's room-action failure signal has no request id. Keeping migrated
# actions active together would let one failure settle several requests, so all
# five Main-menu actions explicitly preserve latest-intent-wins behavior.
func _supersede_other_team_action(next_action: String) -> void:
	if next_action != PUBLIC_TOKEN_ACTION \
			and not _public_token_request_id.is_empty() \
			and AsyncActionController.is_current(_public_token_request_id):
		AsyncActionController.cancel(_public_token_request_id,
			"superseded_by_%s" % next_action)
	if next_action != ROOM_LIST_ACTION \
			and not _room_list_request_id.is_empty() \
			and AsyncActionController.is_current(_room_list_request_id):
		AsyncActionController.cancel(_room_list_request_id,
			"superseded_by_%s" % next_action)
	if next_action != CREATE_ROOM_ACTION \
			and not _create_room_request_id.is_empty() \
			and AsyncActionController.is_current(_create_room_request_id):
		AsyncActionController.cancel(_create_room_request_id,
			"superseded_by_%s" % next_action)
	if next_action != JOIN_ROOM_ACTION \
			and not _join_room_request_id.is_empty() \
			and AsyncActionController.is_current(_join_room_request_id):
		AsyncActionController.cancel(_join_room_request_id,
			"superseded_by_%s" % next_action)
	if next_action != SHORT_CODE_RESUME_ACTION \
			and not _short_code_resume_request_id.is_empty() \
			and AsyncActionController.is_current(_short_code_resume_request_id):
		AsyncActionController.cancel(_short_code_resume_request_id,
			"superseded_by_%s" % next_action)
	if next_action != MANUAL_RECONNECT_ACTION \
			and not _manual_reconnect_request_id.is_empty() \
			and AsyncActionController.is_current(_manual_reconnect_request_id):
		AsyncActionController.cancel(_manual_reconnect_request_id,
			"superseded_by_%s" % next_action)
		_disconnect_manual_reconnect_session_handler()
		_manual_reconnect_request_id = ""
func _on_team_room_list_received(rooms: Array) -> void:
	if not _room_list_request_id.is_empty() \
			and AsyncActionController.succeed(_room_list_request_id):
		if is_instance_valid(_menu):
			_menu.show_room_list(rooms)

func _on_team_room_action_failed(reason: String) -> void:
	if reason == "no_empty_seat" and NetworkService.spectating:
		var english := LocaleManager.get_locale().begins_with("en")
		preload("res://ui/components/GloryToast.gd").show_text(NetworkService.custom_room_error_text(reason, english))
		return
	if reason == "spectate_full" and _in_room_lobby:
		preload("res://ui/components/GloryToast.gd").show_text("The number of spectators is full" if LocaleManager.get_locale() == "en" else "观战人数已满")
		return
	if not _public_token_request_id.is_empty() \
			and AsyncActionController.is_current(_public_token_request_id):
		AsyncActionController.fail(_public_token_request_id, "TOKEN_REQUEST_FAILED", true)
	if not _room_list_request_id.is_empty() \
			and AsyncActionController.is_current(_room_list_request_id):
		AsyncActionController.fail(_room_list_request_id, "ROOM_LIST_REQUEST_FAILED", true)
	if not _create_room_request_id.is_empty() \
			and AsyncActionController.is_current(_create_room_request_id):
		AsyncActionController.fail(_create_room_request_id, "CREATE_ROOM_REQUEST_FAILED", true)
	var joining := not _join_room_request_id.is_empty() \
			and AsyncActionController.is_current(_join_room_request_id)
	if joining:
		AsyncActionController.fail(_join_room_request_id, "JOIN_ROOM_REQUEST_FAILED", true)
	if not is_instance_valid(_menu):
		return
	# 加入被拒（房间已开局 / 已关闭 / 已满…）另走一条：从邀请、好友列表进来时面板没开，
	# 只走 show_room_error 的话原因会丢、「连接中…」一直挂着。见 MainMenu.show_join_rejected。
	if joining:
		_menu.show_join_rejected(reason)
	elif _menu.has_method("show_room_error"):
		_menu.show_room_error(reason)

func _on_public_token_changed(token_id: String) -> void:
	# succeed() is the stale-result gate: a timeout/cancelled generation request
	# cannot update the UI. Short-code resume settles through resume_completed.
	if not _public_token_request_id.is_empty():
		if AsyncActionController.succeed(_public_token_request_id):
			_show_public_token_in_menu(token_id)


func _show_public_token_in_menu(token_id: String) -> void:
	if is_instance_valid(_menu) and _menu.has_method("show_public_token"):
		_menu.show_public_token(token_id)

var _team_entry_pending := false

func _on_team3v3_start() -> void:
	_team_entry_pending = true
	SaveManager.new_run()
	# 匹配局以服务端座位名片为准；青苗的临时 1–3 族不等于备战区常驻的 4 族。
	# 本地房主/离线自测仍使用备战区选择。new_run() 已清空 run_races。
	GameState.run_races = RacePick.resolve(NetworkService.team_run_races) \
		if NetworkService.team_active and not NetworkService.is_host \
		else PlayerProfile.get_selected_races()
	SaveManager.save_run()
	GameState.team_mode = true
	GameState.team_hp = GameState.START_FORMATION_HP
	GameState.enemy_team_hp = GameState.START_FORMATION_HP
	if NetworkService.shared_seed == 0:
		NetworkService.shared_seed = randi()
	NetworkService.team_begin_round()
	# 9.21「开始游戏成功」音效：**所有人**都要听到，且**播完才进备战**。
	#
	# 为什么挂在这里而不是 Team3v3Lobby._on_start()：
	#   * 本函数是所有客户端进新局**唯一的汇合点** —— 房主走
	#     `Team3v3Lobby.start_requested` → 这里；客机走服务端 `_rpc_team_start`
	#     → `NetworkService.team_start_requested` → `_on_team_start_requested`
	#     → `start_requested` → 这里。挂在按按钮那一侧只有房主会响。
	#   * 「播完再进游戏」= 把 `_show_prep()` 推迟 cue_length 秒。用 cue_length()
	#     而不是写死常数：换素材时那个常数就对不上了，而且没人会发现
	#     （见 SfxService.cue_length 的注释，胜负 BGM 用的是同一套）。
	await _play_start_game_success_then_prep()
	_team_entry_pending = false

func _play_start_game_success_then_prep() -> void:
	var started := SfxService.play(SfxService.CUE_START_GAME_SUCCESS)
	var wait := SfxService.cue_length(SfxService.CUE_START_GAME_SUCCESS) if started else 0.0
	# 音效被静音 / 读不到时长 → wait 为 0，直接进场，不卡住开局。
	# `+ 0.05` 是留给播放器真正把缓冲吐完的一点余量：cue_length 给的是素材时长，
	# 恰好在末尾切场景会切掉最后几个采样。
	if wait > 0.0 and is_inside_tree():
		if not is_inside_tree() or is_queued_for_deletion():
			return
		await get_tree().create_timer(wait + 0.05).timeout
		if not is_inside_tree() or is_queued_for_deletion():
			return
	_show_prep()

func _on_team_battle_finished(result: Dictionary) -> void:
	if _resume_replay_pending.has("identity_payload"):
		return
	if NetworkService.team_active and not NetworkService.is_host:
		await _finish_server_authoritative_team_battle(result)
		return
	if is_instance_valid(_battle):
		NetworkService.settle_local_bots(_battle._replay_own, _battle._replay_rival)
	var completed_round := GameState.round_index
	var kind := str(result.get("kind", "pve"))
	# PvP 是规范化棋局（A 队 = "player"）。本地在 B 队时结果要镜像。
	# 视角反转走 TeamOutcome（C16），与服务端结算、BattleUI 字幕共用同一实现。
	var local_team := TeamOutcome.TEAM_A
	if NetworkService.team_active and GameConstants.team_of_slot(NetworkService.team_local_slot) == GameConstants.TEAM_BLUE:
		local_team = TeamOutcome.TEAM_B
	var player_wins := TeamOutcome.viewer_wins_battle(result, kind, local_team)
	var surviving_enemies := int(result.get("enemy_alive", result.get("enemy_count", 1)))
	# 伤到本队的存活者在 B 队视角下是 A 队（"player" 侧）那批。
	if kind == "pvp" and local_team == TeamOutcome.TEAM_B:
		surviving_enemies = int(result.get("player_alive", 0))
	# Host stamps BOTH teams' damage this round into the replay result so every
	# client can drive its own team HP and the rival team HP deterministically.
	var self_dmg := int(result.get("team_damage_self", -1))
	var rival_dmg := int(result.get("team_damage_rival", -1))
	if self_dmg >= 0:
		GameState.team_hp = maxi(0, GameState.team_hp - self_dmg)
		GameState.enemy_team_hp = maxi(0, GameState.enemy_team_hp - maxi(0, rival_dmg))
		# Formation Heal (法阵回春): host-authoritative regen, after damage, only if
		# still alive, capped at the starting HP.
		var heal_self := int(result.get("team_heal_self", 0))
		var heal_rival := int(result.get("team_heal_rival", 0))
		if not NetworkService.team_active and GameState.owned_treasures.has("money_golden_altar") and GameState.golden_altar_uses == 0:
			heal_self += 1
		if GameState.team_hp > 0 and heal_self > 0:
			GameState.team_hp = mini(GameState.START_FORMATION_HP, GameState.team_hp + heal_self)
		if GameState.enemy_team_hp > 0 and heal_rival > 0:
			GameState.enemy_team_hp = mini(GameState.START_FORMATION_HP, GameState.enemy_team_hp + heal_rival)
	elif not player_wins:
		# Legacy fallback: only my team's HP, damage = surviving enemy count.
		GameState.team_hp = maxi(0, GameState.team_hp - maxi(1, surviving_enemies))
	# Economy: 全套战后结算走 EconomyService.settle_post_battle_gold —— 与专用服务器
	# 的 NetworkService._server_gold_after_battle 共用同一份实现，两处不能再各写各的。
	# 连败计数在这里维护（此前全代码从未 +1 过，安慰金因此恒为 +2）：胜利清零、
	# 失败 +1，安慰金按结算后的连败数计算。
	if player_wins:
		GameState.loss_streak = 0
	else:
		GameState.loss_streak += 1
	GameState.gold = EconomyService.settle_post_battle_gold({
		"gold_before": GameState.gold,
		"gold_spent_this_round": GameState.gold_spent_this_round,
		"kill_gold": _team_local_kill_gold(result),
		"bonus_gold": int(result.get("bonus_gold", 0)) + EconomyService.merchant_attack_gold_for_slot(result, NetworkService.team_local_slot if NetworkService.team_active else 0),
		"kind": kind,
		"player_wins": player_wins,
		"round_index": completed_round,
		"loss_streak_after": GameState.loss_streak,
		"boss_hp_current": int(result.get("enemy_hp_current", 0)),
		"boss_hp_max": maxi(1, int(result.get("enemy_hp_max", 1))),
		"merchant_gold": EconomyService.merchant_gold_from_board(GameState.board_slots),
		"treasures": GameState.owned_treasures,
		"pet_id": PlayerProfile.get_active(),
		"camp_income": GameState.carrot_camp_income(),
		# 战斗排名奖励（11-18，利息之后）：和战斗服务器同一套规则，见 BattleRankRewards。
		"rank_reward": _team_local_rank_reward(),
	})
	_apply_post_battle_unit_outcomes(result)
	GameState.battle_history.append(result)
	# 结算面板**只在整局结束（输或赢）时**出（2026-10-07 用户定）。10.07 bug 文档第 8 条原话
	# 「任何回合结束游戏都会有结算面板」说的是**不管在哪个回合结束游戏**（包括在 PVE 回合输掉）
	# 都要有面板、并算上佣兵 —— 不是每个回合都弹；当天一度改成每回合弹，用户否了。
	#
	# ★ 时序：必须在下面 GameState.clear_mercenaries() **之前**建。本地路径下
	#   build_local → sim._team_mercs_for_slot(0) 读的就是 GameState.mercenary_slots /
	#   board_slots（见 BattleSimShared）；清空之后再建，佣兵列会全空。
	var local_settlement: Dictionary = {}
	if GameState.team_hp <= 0 or GameState.enemy_team_hp <= 0 or completed_round >= GameState.FINAL_ROUND:
		var own_replay: Dictionary = _battle._replay_own if is_instance_valid(_battle) else NetworkService.team_replay
		var rival_replay: Dictionary = _battle._replay_rival if is_instance_valid(_battle) else NetworkService.team_replay_rival
		var replays: Array = [own_replay, rival_replay] if local_team == TeamOutcome.TEAM_A else [rival_replay, own_replay]
		local_settlement = preload("res://scripts/multiplayer/FinalSettlementData.gd").build_local(replays)
		local_settlement["completed_round"] = completed_round
	if kind == "pve":
		GameState.pve_completed += 1
	elif kind == "boss":
		GameState.boss_completed += 1
	GameState.round_index = mini(GameState.round_index + 1, GameState.FINAL_ROUND)
	GameState.reset_shop_refreshes()
	GameState.clear_shop()
	GameState.clear_mercenaries()
	# (2) End the run the moment either team's formation HP reaches 0 (or round 21).
	var run_over := GameState.team_hp <= 0 or GameState.enemy_team_hp <= 0 or completed_round >= GameState.FINAL_ROUND
	if run_over:
		if completed_round >= GameState.FINAL_ROUND:
			GameState.final_round_played = true
		# 整局归属走 TeamOutcome（C16）。此前这里落进 else 分支按剩余水晶生命判，
		# 而服务端第 21 回合按最终战结果判 —— 两条规则会给出不同答案。
		# TeamOutcome 的入参是 A/B 绝对视角，所以本地的 team_hp/player_wins
		# 要先换算回 A 队视角再传进去。
		var hp_a := GameState.team_hp if local_team == TeamOutcome.TEAM_A else GameState.enemy_team_hp
		var hp_b := GameState.enemy_team_hp if local_team == TeamOutcome.TEAM_A else GameState.team_hp
		var a_wins := player_wins if local_team == TeamOutcome.TEAM_A else not player_wins
		GameState.team_run_outcome = TeamOutcome.run_outcome({
			"completed_round": completed_round,
			"final_round": GameState.FINAL_ROUND,
			"hp_a": hp_a,
			"hp_b": hp_b,
			"kind": kind,
			"battle_a_wins": a_wins,
			"battle_is_draw": bool(result.get("is_draw", false)),
		})
		GameState.team_run_won = TeamOutcome.team_won_run(GameState.team_run_outcome, local_team)
		SaveManager.save_run()
		local_settlement["outcome"] = GameState.team_run_outcome
		_show_game_over(local_settlement)
		return
	# 整局没结束：不出结算面板，直接进下一回合的摆放界面（2026-10-07 用户定）。
	NetworkService.team_begin_round()
	_start_treasure_for_completed_round(completed_round)
	_show_prep()

func _finish_server_authoritative_team_battle(result: Dictionary) -> void:
	_battle_settlement_generation += 1
	var generation := _battle_settlement_generation
	# Rendering/loading failure cannot discard a valid server settlement.
	# Never manufacture a local win/loss when the replay is unavailable.
	if result.has("error") and _has_team_match_state(GameState.round_index):
		result = {}
	if result.has("error"):
		# **技术失败，不是玩家退出**（B8/E3）：replay 没等到、解包失败之类。
		# 此前这里调 disconnect_session()，等于清掉重连凭证 —— 而服务器那边
		# 座位还好好留着。现在进可恢复状态，让重连流程去接。
		var reason := str(result.get("error", "replay_timeout"))
		print("[NET] team battle failed reason=%s class=%s" % [reason, NetError.class_name_of(reason)])
		NetworkService.enter_recoverable_failure(reason)
		if NetworkService.state != NetworkService.SessionState.RECONNECTING:
			_show_menu()
		return
	var completed_round := GameState.round_index
	var waited := 0.0
	while not _has_team_match_state(completed_round) and waited < NetworkService.REPLAY_TIMEOUT_SEC:
		if not is_inside_tree() or is_queued_for_deletion():
			return
		await get_tree().create_timer(0.1).timeout
		if not is_inside_tree() or is_queued_for_deletion():
			return
		if generation != _battle_settlement_generation:
			return
		waited += 0.1
	if not _has_team_match_state(completed_round):
		# 正在重连：不要拆会话回菜单，恢复流程会接管导航（resume 后落回备战）
		if NetworkService.state == NetworkService.SessionState.RECONNECTING:
			return
		# 同上：结算没等到是传输问题，不是"玩家要退出"。
		print("[NET] match_state timeout round=%d" % completed_round)
		NetworkService.enter_recoverable_failure("match_state_timeout")
		if NetworkService.state != NetworkService.SessionState.RECONNECTING:
			_show_menu()
		return
	var state_payload := NetworkService.latest_match_state.duplicate(true)
	# 本人看完/跳过仅确认回放结束；等全部在线玩家确认后才发放收益并进入备战。
	var settlement_ack_id := str(state_payload.get("battle_id", ""))
	NetworkService.send_result_ack(settlement_ack_id)
	if not bool(state_payload.get("run_over", false)):
		if is_instance_valid(_battle):
			_battle.call("show_settlement_waiting")
		# 10.01 反馈第 8 条：等待期间**周期性重发**结算确认。
		#
		# 服务端只等「在线的真人座位全部 ACK」才推进下一轮，而上面那次 ACK 是
		# **一次性**的：客户端有 4 个静默 return（battle_id 空 / is_host / 不在房间 /
		# 没有 multiplayer peer），服务端有 6 个静默丢弃（非专服 / 限流 / id 过长 /
		# 找不到房间 / 座位号非法 / battle_id 过期）。任一条命中，房间就多出一个
		# 「在线但永不确认」的座位，全房只能等到 result_ack_deadline 才被兜底推进
		# —— 那个窗口按「对方还在播回放」算，最短 78s、带回放 206~480s。
		# 实测现象正是「所有人都卡在等待界面，几分钟不进备战」。
		#
		# 重发是幂等的（服务端 _rpc_result_ack 对同一 battle_id 的重复 ACK 直接
		# return），所以这里只是把「一次丢包 = 全房等 3~8 分钟」压回「3 秒内自愈」。
		var resend_waited := 0.0
		var settlement_deadline := Time.get_ticks_msec() + int((NetworkService.RESULT_ACK_HARD_LIMIT_SEC + 10.0) * 1000.0)
		while not NetworkService.server_prep_confirmed(completed_round + 1):
			if Time.get_ticks_msec() >= settlement_deadline:
				NetworkService.enter_recoverable_failure("settlement_phase_timeout")
				return
			if not NetworkService.team_active or NetworkService.state == NetworkService.SessionState.RECONNECTING:
				return
			if not is_inside_tree() or is_queued_for_deletion():
				return
			await get_tree().create_timer(0.1).timeout
			if not is_inside_tree() or is_queued_for_deletion():
				return
			if generation != _battle_settlement_generation:
				return
			resend_waited += 0.1
			if resend_waited >= NetworkService.RESULT_ACK_RESEND_SEC:
				resend_waited = 0.0
				NetworkService.send_result_ack(settlement_ack_id)
	_apply_team_match_state_payload(state_payload, result)
	print("[NET] client applied match_state round=%d next=%d gold=%d hp=%d" % [completed_round, GameState.round_index, GameState.gold, GameState.team_hp])
	if bool(state_payload.get("run_over", false)):
		SaveManager.save_run()
		_show_game_over()
		return
	# 整局没结束：不出结算面板，直接进下一回合（2026-10-07 用户定，同本地路径）。
	NetworkService.team_begin_round()
	_show_prep()

func _has_team_match_state(completed_round: int) -> bool:
	return not NetworkService.latest_match_state.is_empty() and int(NetworkService.latest_match_state.get("completed_round", -1)) == completed_round and int(NetworkService.latest_match_state.get("protocol", -1)) == NetworkConfig.NETWORK_PROTOCOL_VERSION

func _apply_team_match_state_payload(state_payload: Dictionary, result: Dictionary = {}) -> void:
	if state_payload.is_empty():
		return
	GameState.team_hp = int(state_payload.get("team_hp", GameState.team_hp))
	GameState.enemy_team_hp = int(state_payload.get("enemy_team_hp", GameState.enemy_team_hp))
	GameState.gold = int(state_payload.get("gold", GameState.gold))
	# 萝卜字段走 NetworkService._apply_carrot_state 这**唯一一份**实现（room_state、
	# 重连恢复、战后 match_state 三条路径共用），它自带 carrot_authoritative 判据。
	# 以前这里是逐字段抄的第二份，判据也不一样（只判 has("carrots")）—— 加字段时
	# 漏掉一处不会报错，只会让那个字段在某一条路径上永远不更新。
	# match_state 不带 last_harvest_gain 是对的：它在回合推进**之前**生成，
	# 带的会是上一回合已经播过的采集量。本回合的采集由随后的 room_state 送达。
	NetworkService._apply_carrot_state(state_payload)
	GameState.pve_completed = int(state_payload.get("pve_completed", GameState.pve_completed))
	GameState.boss_completed = int(state_payload.get("boss_completed", GameState.boss_completed))
	GameState.loss_streak = int(state_payload.get("loss_streak", GameState.loss_streak))
	GameState.final_round_played = bool(state_payload.get("final_round_played", GameState.final_round_played))
	# run_outcome 是权威的绝对归属（TEAM_A/TEAM_B/DRAW）；team_run_won 只是本座位
	# 视角的派生布尔，单看它分不出"输了"和"平局"。
	GameState.team_run_outcome = int(state_payload.get("run_outcome", GameState.team_run_outcome))
	GameState.team_run_won = bool(state_payload.get("team_run_won", GameState.team_run_won))
	if not result.is_empty():
		_apply_post_battle_unit_outcomes(result)
		GameState.battle_history.append(result)
	GameState.round_index = int(state_payload.get("round_index", GameState.round_index))
	GameState.pending_treasure = (state_payload.get("pending_treasure", {"active": false, "round": 0, "candidates": [], "refresh_index": 0}) as Dictionary).duplicate(true)
	# ★ 10.01 第 10 条：服务端替「错过选宝」的玩家补发了一件随机未拥有的宝藏。
	# 这里只做**只增**的入袋（add_owned 自己会去重、也会卡 MAX_OWNED）。
	# 不走 sync_owned_from_server：那个会**删掉**服务端列表里没有的条目，
	# 而「以服务端为准」的删除同步只在重连 resume 那条路上做
	# （Main._on_resume_completed），在这里做等于拿一份只用于本轮的字段
	# 去裁决玩家的全部持有，一次口径不一致就会把诚实玩家的宝物吞掉。
	var compensated := str(GameState.pending_treasure.get("compensated", ""))
	if not compensated.is_empty():
		TreasureService.add_owned(compensated)
	for tid in state_payload.get("treasure_compensations", []):
		TreasureService.add_owned(str(tid))
	# 结算已经落到本地状态上了，现在才回执（E3）。服务器要等所有在线真人都确认
	# 才推进下一轮 —— 此前任意一个人按准备就能把还在看回放的人一起拽走（C7）。
	NetworkService.send_result_ack(str(state_payload.get("battle_id", "")))
	GameState.reset_shop_refreshes()
	GameState.clear_shop()
	GameState.clear_mercenaries()
	SaveManager.save_run()

func _team_local_rank_reward() -> int:
	if not is_instance_valid(_battle):
		return 0
	var slot := NetworkService.team_local_slot if NetworkService.team_active else 0
	return int(NetworkService.local_rank_rewards(_battle._replay_own, _battle._replay_rival).get(maxi(0, slot), 0))

func _team_local_kill_gold(result: Dictionary) -> int:
	var slot := NetworkService.team_local_slot if NetworkService.team_active else 0
	return EconomyService.kill_gold_for_slot(result, maxi(0, slot))

func _on_battle_requested() -> void:
	var loaded_battle_scene: PackedScene = null
	if _prep != null and _prep.has_method("take_loaded_battle_scene"):
		loaded_battle_scene = _prep.call("take_loaded_battle_scene") as PackedScene
	if GameState.tutorial_mode:
		if TutorialMode.begin_battle():
			_show_battle(loaded_battle_scene)
		return
	# 3v3 gates on its own per-round ready sync (team_round_start); board
	# collection still happens in the battle screen.
	_show_battle(loaded_battle_scene)

func _on_return_menu_requested() -> void:
	if GameState.tutorial_mode and TutorialMode.step == TutorialMode.Step.DONE:
		if _tutorial_completion_busy:
			return
		await _complete_tutorial_reward()
		if GameState.tutorial_mode:
			return
	SaveManager.save_run()
	NetworkService.disconnect_session()
	_show_menu()

func _complete_tutorial_reward() -> void:
	if _tutorial_completion_busy:
		return
	_tutorial_completion_busy = true
	var gained_xp := 0
	if PlayerProfile.tutorial_reward_eligible:
		var response: Dictionary = await AccountManager.complete_first_tutorial()
		var body: Dictionary = response.get("body", {})
		if int(response.get("code", 0)) / 100 != 2 or int(body.get("level", 1)) < 2:
			# 10.19：同步失败不再把玩家关在结算页（没网时会永远出不去）。教程算完成、
			# 奖励记成待补发，回主页时 _retry_pending_tutorial_reward() 自动补。
			if PlayerProfile.defer_tutorial_reward():
				TutorialMode.finish(true)
				_tutorial_completion_busy = false
				DialogService.info({"title": _startup_text("教学奖励", "Tutorial Reward"), "body":
					_startup_text("网络暂时连不上，奖励（升到 Lv2 + 神族棋子）会在联网后自动补发。可以先回主页。",
						"Can't reach the server right now. Your reward (Lv2 + a Divine piece) will be delivered automatically once you're online. You can go to the lobby now.")})
				return
			_tutorial_completion_busy = false
			DialogService.info({"title": _startup_text("教学奖励", "Tutorial Reward"), "body":
				_startup_text("奖励同步暂时失败。教学进度已保存，点击「返回主菜单」重试。",
					"Could not sync the reward. Your tutorial progress is saved. Select Return to Main Menu to try again.")})
			return
		gained_xp = int(body.get("gained_xp", 0))
		if not PlayerProfile.complete_tutorial_with_followup():
			_tutorial_completion_busy = false
			DialogService.info({"title": _startup_text("教学奖励", "Tutorial Reward"), "body":
				_startup_text("本地引导进度暂时无法保存。教学进度已保留，请重试。",
					"Could not save the next tutorial step. Your existing progress is saved. Please try again.")})
			return
	else:
		if not PlayerProfile.set_onboarding_status(PlayerProfile.ONBOARDING_COMPLETED):
			_tutorial_completion_busy = false
			return
	TutorialMode.finish(true)
	_tutorial_completion_busy = false
	if is_instance_valid(_tutorial_result_screen) and PlayerProfile.tutorial_followup_step == "avatar":
		_tutorial_result_screen.call("show_tutorial_level_up", gained_xp)
		_attach_tutorial_followup_guide(_tutorial_result_screen,
			_tutorial_result_screen.call("tutorial_menu_target"), "result_menu")


# 教程奖励补发（10.19）：结算页同步失败时玩家已先回主页，这里在每次回主页时重试，
# 失败就 30 秒后再试（只要还在主页）。服务器对已到 Lv2 的账号返回 0，重复调用不会多给。
var _tutorial_reward_retry_busy := false

func _retry_pending_tutorial_reward() -> void:
	if _tutorial_reward_retry_busy or not PlayerProfile.tutorial_reward_pending:
		return
	_tutorial_reward_retry_busy = true
	var response: Dictionary = await AccountManager.complete_first_tutorial()
	_tutorial_reward_retry_busy = false
	if not PlayerProfile.tutorial_reward_pending:
		return
	var body: Dictionary = response.get("body", {})
	var ok := int(response.get("code", 0)) / 100 == 2 and int(body.get("level", 1)) >= 2
	var on_menu := _menu != null and is_instance_valid(_menu) and _menu.is_inside_tree()
	if not ok:
		if on_menu:
			get_tree().create_timer(30.0).timeout.connect(func() -> void:
				if _menu != null and is_instance_valid(_menu) and _menu.is_inside_tree():
					_retry_pending_tutorial_reward())
		return
	if not PlayerProfile.finish_deferred_tutorial_reward():
		return
	DialogService.info({"title": _startup_text("教学奖励", "Tutorial Reward"), "body":
		_startup_text("教学奖励已到账：升到 Lv2，获得神族棋子！点头像看看。",
			"Tutorial reward delivered: you reached Lv2 and got a Divine piece! Tap your portrait to see it.")})
	if on_menu:
		_attach_tutorial_followup_guide(_menu, _menu.call("tutorial_profile_target"), "reward_avatar")


func _on_battle_finished(result: Dictionary = {}) -> void:
	if GameState.tutorial_mode:
		if result.has("error"):
			# A preparation/playback failure is not a completed tutorial round.
			_show_prep()
			DialogService.info({"owner": self, "body": _startup_text(
				"本回合战斗准备未完成，请重试。", "This battle could not be prepared. Please retry.")})
			return
		# 人王战后成长 / 阵亡移除与正式局同一处实现，教学里讲的规则才是真的。
		_apply_post_battle_unit_outcomes(result)
		GameState.battle_history.append(result)
		TutorialMode.after_battle(result)
		if TutorialMode.step == TutorialMode.Step.DONE:
			# 教学也出完整对战数据（10.19 教程反馈第 6 条）：与离线局同一个 build_local，
			# 必须在 _show_game_over() 的 _clear() 释放战斗场景之前取回放。
			var own_replay: Dictionary = _battle._replay_own if is_instance_valid(_battle) else NetworkService.team_replay
			var rival_replay: Dictionary = _battle._replay_rival if is_instance_valid(_battle) else NetworkService.team_replay_rival
			var settlement: Dictionary = preload("res://scripts/multiplayer/FinalSettlementData.gd").build_local([own_replay, rival_replay])
			settlement["completed_round"] = GameState.FINAL_ROUND
			settlement["outcome"] = TeamOutcome.TEAM_A
			for seat in settlement.get("seats", []):
				var seat_slot := int((seat as Dictionary).get("slot", 0))
				if seat_slot > 0:
					seat["name"] = TutorialMode.ai_name(seat_slot)
			_show_game_over(settlement)
			_complete_tutorial_reward()
			return
		_show_prep()
		return
	if GameState.team_mode:
		_on_team_battle_finished(result)
		return

func _game_over_kind() -> String:
	if GameState.tutorial_mode:
		return "win"
	if GameState.team_mode:
		if TeamOutcome.is_draw(GameState.team_run_outcome):
			return "draw"
		return "win" if GameState.team_run_won else "lose"
	if GameState.player_formation_hp <= 0:
		return "lose"
	if GameState.enemy_formation_hp <= 0:
		return "win"
	if GameState.final_round_played and bool(_last_battle_result().get("player_wins", false)):
		return "win"
	return "lose"


func _game_over_title() -> String:
	if GameState.tutorial_mode:
		return tr("gameover_final_win")
	if GameState.team_mode:
		if TeamOutcome.is_draw(GameState.team_run_outcome):
			return tr("gameover_final_draw")
		return tr("gameover_final_win") if GameState.team_run_won else tr("gameover_final_lost")
	if GameState.player_formation_hp <= 0:
		return tr("gameover_lost")
	if GameState.enemy_formation_hp <= 0:
		return tr("gameover_win")
	if GameState.final_round_played:
		var last := _last_battle_result()
		if bool(last.get("player_wins", false)):
			return tr("gameover_final_win")
		return tr("gameover_final_lost")
	return tr("gameover_lost")

func _game_over_body() -> String:
	if GameState.tutorial_mode:
		return tr("gameover_body") % [GameState.round_index,
			tr("gameover_result_win"), GameState.player_formation_hp,
			GameState.enemy_formation_hp]
	if GameState.team_mode:
		var team_result := tr("gameover_result_win") if GameState.team_run_won else tr("gameover_result_lose")
		if TeamOutcome.is_draw(GameState.team_run_outcome):
			team_result = tr("gameover_result_draw")
		return tr("gameover_team_body") % [_final_settlement_data.get("completed_round", GameState.round_index), team_result, GameState.team_hp]
	var last := _last_battle_result()
	var result_text := tr("gameover_result_win") if bool(last.get("player_wins", false)) else tr("gameover_result_lose")
	return tr("gameover_body") % [
		GameState.round_index,
		result_text,
		GameState.player_formation_hp,
		GameState.enemy_formation_hp,
	]

func _last_battle_result() -> Dictionary:
	if GameState.battle_history.is_empty():
		return {}
	var last = GameState.battle_history.back()
	if typeof(last) == TYPE_DICTIONARY:
		return last
	return {}

var _shown_abandonment_battle := ""

func _on_network_match_state_received(state_payload: Dictionary) -> void:
	# Server termination supersedes preparation/loading/replay waits.
	if GameState.team_mode and bool(state_payload.get("run_over", false)) and str(state_payload.get("end_reason", "")) == "last_human_online":
		var terminal_id := str(state_payload.get("battle_id", ""))
		if terminal_id.is_empty() or terminal_id == _shown_abandonment_battle:
			return
		_shown_abandonment_battle = terminal_id
		_apply_team_match_state_payload(state_payload)
		_show_game_over()
		return
	# A server may resend the last result after the seat has entered a later
	# round. ACK its retry without overwriting purchases or rolling the round back.
	var completed_round := int(state_payload.get("completed_round", -1))
	if GameState.team_mode and completed_round > 0 and completed_round < GameState.round_index \
			and not bool(state_payload.get("run_over", false)):
		var battle_id := str(state_payload.get("battle_id", ""))
		if NetworkService.server_phase == NetworkService.ROOM_RESULT and battle_id == NetworkService.current_battle_id:
			NetworkService.send_result_ack(battle_id)
		return
	if not _resume_replay_pending.is_empty():
		return
	if _battle != null and is_instance_valid(_battle):
		return
	# Receiving a result does not mean its replay was viewed. Protect the opening
	# cue and a prep screen that has not yet committed or finished building.
	if GameState.team_mode and int(state_payload.get("completed_round", -1)) >= GameState.round_index:
		if _team_entry_pending:
			return
		if is_instance_valid(_prep):
			if _prep.has_method("_recover_early_team_round_start"):
				_prep.call_deferred("_recover_early_team_round_start")
			return
	# 内嵌服务器会在本回合刚就绪时立刻把战后 match_state 发回，此刻玩家可能还在
	# 备战界面异步打包战斗（战斗场景尚未创建）。这时绝不能提前应用——否则
	# round_index 会在进战斗前就 +1，既跳了回合，又让备战的
	# _wait_for_team_match_state 等待条件永远错配、卡住进不去战斗。payload 已存在
	# NetworkService.latest_match_state 里，战斗播完后 _finish_server_authoritative_team_battle
	# 会统一应用。
	if _prep != null and is_instance_valid(_prep) and _prep.has_method("is_committing_to_battle") and bool(_prep.call("is_committing_to_battle")):
		return
	if GameState.team_mode:
		_apply_team_match_state_payload(state_payload)
		if _prep != null and is_instance_valid(_prep):
			# 结算会清空商店（_apply_team_match_state_payload 内部 clear_shop），但本路径不像
			# _on_team_battle_finished 那样走 _show_prep() 重建备战界面，若不再摇一次商店，
			# 重连玩家看到的商店会是空的（BUG：战斗场景掉线重连后商店无商品）。与正常战斗
			# 结束路径保持一致，这里补一次摇店。
			if _prep.has_method("_roll_shop") and (GameState.shop_offers.is_empty() or GameState.shop_offers[0].is_empty()):
				_prep.call_deferred("_roll_shop")
			if _prep.has_method("_refresh_all"):
				_prep.call_deferred("_refresh_all")

# 人王（unique_king_growth）的战后结局：活过这一场的长一层（UnitGrowth.grow_king：层数 +1、
# 倍率 ×(1+当前星级成长率)，到顶不长），阵亡的移出棋盘（remove_on_death）。PvE / Boss / PvP 都算。
#
# 按「主人座位 + 棋子 uid」认自己的人王（BattleSimShared._king_outcomes）。以前按存活者的格子号
# 认：三路同一个格子号分不清是谁的 —— 别人那路同一格的棋子活着，我的人王死了也照长。
# 成长记在格子上、开战时才乘（不再直接改 def）：联机时服务器只认它数据表里的 def，以前改 def
# 的成长在线上一层都没生效过。
func _apply_post_battle_unit_outcomes(result: Dictionary) -> void:
	if not result.has("king_outcomes"):
		return
	var my_slot := NetworkService.team_local_slot if NetworkService.team_active else 0
	var alive_by_uid := {}
	for entry in result.get("king_outcomes", []):
		if typeof(entry) != TYPE_DICTIONARY or int((entry as Dictionary).get("owner_slot", -1)) != my_slot:
			continue
		alive_by_uid[str((entry as Dictionary).get("uid", ""))] = bool((entry as Dictionary).get("alive", false))
	for i in GameState.board_slots.size():
		var cell = GameState.board_slots[i]
		if typeof(cell) != TYPE_DICTIONARY or not UnitGrowth.is_king(cell):
			continue
		var uid := str((cell as Dictionary).get("uid", ""))
		if uid.is_empty() or not alive_by_uid.has(uid):
			continue
		if bool(alive_by_uid[uid]):
			UnitGrowth.grow_king(cell)
		else:
			GameState.board_slots[i] = null

func _start_treasure_for_completed_round(completed_round: int) -> void:
	if bool(GameState.pending_treasure.get("active", false)):
		return
	if completed_round in GameState.claimed_treasure_rounds:
		return
	if not RoundService.is_treasure_round(completed_round) or not TreasureService.can_draw():
		return
	var candidates := TreasureService.roll_candidates(3)
	if candidates.is_empty():
		return
	GameState.pending_treasure = {
		"active": true,
		"round": completed_round,
		"candidates": candidates,
		"refresh_index": 0,
		"remaining": RoundService.treasure_pick_count(completed_round),
	}


# ── 观战（协议 44，2026-10-22）────────────────────────────────────────
#
# 比「加入房间」那条轻：不占座、不拿重连凭证、不进 AsyncActionController 的那套请求身份 ——
# 观战没有「重复点两次加入两次」的后果（服务器对同一连接重复进同一间直接返回原编号）。
#   1. 连到房间所在的那台战斗服务器（房间号编着分片，同 _start_join_room_action）；
#   2. 连上之后发观战请求；
#   3. 收到第一份观战状态才切界面 —— 进不去（满了 / 关了）时失败原因走 _on_team_room_action_failed。
# 大厅阶段进的是房间大厅（Team3v3Lobby 的观战模式）；开局之后的观战画面在第三步做。

var _spectate_pending_room := 0


func _on_team_room_spectate_requested(room_id: int) -> void:
	_start_spectate(room_id)


func _start_spectate(room_id: int) -> void:
	if room_id <= 0:
		return
	_spectate_pending_room = room_id
	if is_instance_valid(_menu):
		_menu.show_connecting()
	if not NetworkService.team_room_action_failed.is_connected(_on_spectate_refused):
		NetworkService.team_room_action_failed.connect(_on_spectate_refused)
	var port := NetworkConfig.port_of_room(room_id)
	# 已经坐在某个房间里（team_local_slot >= 0）的连接不能直接观战（服务器会拒 spectate_seated），
	# 先断开；连的是别的分片也要换连接。
	if NetworkService.team_active and (NetworkService.remote_port != port or NetworkService.team_local_slot >= 0):
		NetworkService.disconnect_session()
	if NetworkService.team_active and NetworkService.state == NetworkService.SessionState.READY:
		NetworkService.spectate_request_join(room_id)
		return
	if not NetworkService.team_join(NetworkService.DEFAULT_HOST, port):
		_spectate_pending_room = 0
		if is_instance_valid(_menu):
			_menu.show_connection_error(NetworkService.last_error)
		return
	if not NetworkService.session_changed.is_connected(_on_spectate_session_changed):
		NetworkService.session_changed.connect(_on_spectate_session_changed)


func _on_spectate_session_changed() -> void:
	if _spectate_pending_room <= 0:
		NetworkService.session_changed.disconnect(_on_spectate_session_changed)
		return
	match NetworkService.state:
		NetworkService.SessionState.READY:
			NetworkService.session_changed.disconnect(_on_spectate_session_changed)
			NetworkService.spectate_request_join(_spectate_pending_room)
		NetworkService.SessionState.FAILED, NetworkService.SessionState.OFFLINE:
			NetworkService.session_changed.disconnect(_on_spectate_session_changed)
			_spectate_pending_room = 0
			if is_instance_valid(_menu):
				var message := NetworkService.last_error if NetworkService.last_error != "" else tr("net_err_connect_generic")
				_menu.show_connection_error(message)


# 观战状态负责路由：大厅 → 队伍选择 → 当回合战斗回放 → 最终结算。
# 选手进入下一轮备战时强制回到队伍选择，不等待观战者的播放进度。
func _on_spectate_state_received(state: Dictionary) -> void:
	if NetworkService.spectating and not _spectate_active:
		if not _join_room_request_id.is_empty():
			AsyncActionController.succeed(_join_room_request_id)
		_spectate_pending_room = 0
		_spectate_active = true
		_spectate_returned_to_room = false
		_spectate_screen = ""
		if not NetworkService.spectate_match_states_received.is_connected(_on_spectate_matches_ready):
			NetworkService.spectate_match_states_received.connect(_on_spectate_matches_ready)
		if not NetworkService.team_replay_received.is_connected(_on_spectate_replay_ready):
			NetworkService.team_replay_received.connect(_on_spectate_replay_ready)
		if not NetworkService.spectate_ended.is_connected(_on_spectate_ended_in_match):
			NetworkService.spectate_ended.connect(_on_spectate_ended_in_match)
		if not NetworkService.spectate_view_received.is_connected(_on_spectate_view_ready):
			NetworkService.spectate_view_received.connect(_on_spectate_view_ready)
	if not _spectate_active or not NetworkService.spectating:
		return
	_spectate_route(state)


func _on_spectate_room_list_received(rooms: Array) -> void:
	if is_instance_valid(_menu) and _menu.has_method("show_spectate_rooms"):
		_menu.show_spectate_rooms(rooms)


# 观战被拒（满了 / 房主关了 / 房间没了 / 自己还坐着）。从好友列表点进来时房间面板没开，
# 原来那条 show_room_error 写不到任何地方，所以这里走 show_join_rejected（面板没开就弹提示）。
func _on_spectate_refused(reason: String) -> void:
	if _spectate_pending_room <= 0:
		return
	_spectate_pending_room = 0
	if is_instance_valid(_menu) and _menu.has_method("show_join_rejected"):
		_menu.show_join_rejected(reason)


# ── 观战：对局内（第三步）─────────────────────────────────────────────
const SpectatorSeat := preload("res://scripts/multiplayer/SpectatorSeat.gd")
const SpectatorHudScript := preload("res://ui/components/SpectatorHud.gd")

var _spectate_active := false
var _spectate_screen := ""          # 现在显示的观战页：lobby / loading / prep:<回合>:<座位> / battle:<id>:<座位> / over
var _spectate_returned_to_room := false
var _spectate_last_battle := ""
var _spectate_completed_battle := ""
var _spectate_replays := {}         # 本场两队回放：{"battle_id", "red", "blue"}
var _spectator_hud: CanvasLayer = null


func _spectate_route(state: Dictionary) -> void:
	var phase := str(state.get("phase", ""))
	if phase == "lobby":
		_spectate_returned_to_room = false
		if _spectate_screen != "lobby":
			_spectate_screen = "lobby"
			_show_team3v3_lobby()
		return
	if _spectate_returned_to_room:
		return
	if _spectate_screen == "over":
		return
	if bool(state.get("run_over", false)) and _spectate_try_game_over():
		return
	# Player progression is authoritative: a slow spectator must never hold the next preparation.
	if phase == "prep":
		var parts := str(_spectate_replays.get("battle_id", "")).split(":")
		if parts.size() == 3 and int(parts[1]) < int(state.get("round_id", 1)):
			_spectate_replays = {}
		_spectate_show_loading()
		return
	if _spectate_screen.begins_with("battle") and is_instance_valid(_battle):
		return
	if not _spectate_replays.is_empty():
		_spectate_show_battle()
	else:
		_spectate_show_loading()


func _spectate_show_loading() -> void:
	if _spectate_screen == "loading":
		return
	_spectate_screen = "loading"
	_clear()
	_enter_match_flow()
	add_child(preload("res://scenes/spectate/SpectatorLoading.gd").new())
	_attach_spectator_hud()


func _spectate_show_prep(force: bool = false) -> void:
	var view := NetworkService.spectate_view
	var slot := NetworkService.spectate_view_slot
	var key := "prep:%d:%d" % [int(view.get("round", 0)), slot]
	if _spectate_screen == key and not force:
		return
	_spectate_screen = key
	_clear()
	_enter_match_flow()
	_set_chat_sound_suppressed(true)
	SpectatorSeat.apply(view, NetworkService.spectate_state, slot)
	_prep = _instantiate_screen("res://scenes/prep/PrepScreen.tscn")
	_prep.spectator_view = true
	add_child(_prep)
	_attach_spectator_hud()


func _on_spectate_view_ready(_view: Dictionary) -> void:
	# 新一回合的阵容到了（战斗结果发布时）。正在放回放就别打断，播完会按最新状态切。
	if _spectate_active and _spectate_screen.begins_with("prep") and str(NetworkService.spectate_state.get("phase", "")) == "prep":
		_spectate_show_prep()


# 回放到了：NetworkService 收下的是「红队视角 own、蓝队视角 rival」（服务器给观战者的约定）。
func _on_spectate_replay_ready() -> void:
	if not _spectate_active or not NetworkService.spectating or _spectate_returned_to_room or _spectate_screen == "over":
		return
	if NetworkService.team_replay_battle_id == _spectate_last_battle:
		return
	_spectate_last_battle = NetworkService.team_replay_battle_id
	_spectate_replays = {"battle_id": NetworkService.team_replay_battle_id,
		"red": NetworkService.team_replay.duplicate(true), "blue": NetworkService.team_replay_rival.duplicate(true)}
	if str(NetworkService.spectate_state.get("phase", "")) != "prep":
		_spectate_show_battle()


func _spectate_show_battle() -> void:
	if _spectate_replays.is_empty():
		return
	var slot := NetworkService.spectate_view_slot
	_spectate_screen = "battle:%s:%d" % [str(_spectate_replays.get("battle_id", "")), slot]
	_clear()
	_enter_match_flow()
	_set_chat_sound_suppressed(true)
	var red: Dictionary = _spectate_replays.get("red", {})
	var blue: Dictionary = _spectate_replays.get("blue", {})
	var blue_side := GameConstants.team_of_slot(slot) == GameConstants.TEAM_BLUE
	# 战斗界面读 team_replay（我方视角）/ team_replay_rival（对方视角），「我方」= 正在看的那位选手。
	NetworkService.team_replay = blue if blue_side else red
	NetworkService.team_replay_rival = red if blue_side else blue
	if not NetworkService.spectate_view.is_empty():
		SpectatorSeat.apply(NetworkService.spectate_view, NetworkService.spectate_state, slot)
	GameState.round_index = int(NetworkService.spectate_state.get("battle_round", GameState.round_index))
	GameState.set_pending_battle_package({"mode": "team_replay", "replay": NetworkService.team_replay})
	_battle = _load_screen("res://scenes/battle/BattleScreen.tscn").instantiate()
	_battle.battle_finished.connect(_on_spectate_battle_finished)
	add_child(_battle)
	_attach_spectator_hud()


# 回放播完：按最新的观战状态走（下一回合备战 / 最终结算）。观战者不结算、不确认、不扣分。
func _on_spectate_battle_finished(_result: Dictionary = {}) -> void:
	if not _spectate_active:
		return
	_spectate_completed_battle = str(_spectate_replays.get("battle_id", ""))
	_spectate_replays = {}
	# Keep the final battle frame until players advance; spectators never ACK results.
	if str(NetworkService.spectate_state.get("phase", "")) == "result" and is_instance_valid(_battle):
		if _battle.has_method("show_settlement_waiting"):
			_battle.show_settlement_waiting()
		if bool(NetworkService.spectate_state.get("run_over", false)):
			_spectate_try_game_over()
		return
	_spectate_screen = ""
	_spectate_route(NetworkService.spectate_state)


func _on_spectate_matches_ready(_id: String, _states: Dictionary) -> void:
	if _spectate_active and not _spectate_returned_to_room and bool(NetworkService.spectate_state.get("run_over", false)):
		_spectate_try_game_over()

func _spectate_try_game_over() -> bool:
	var match_state := NetworkService.spectate_match_state_for_view()
	var settlement: Dictionary = match_state.get("final_settlement", {})
	if settlement.is_empty() or _spectate_screen == "over":
		return false
	# Result metadata can arrive before bulk replay chunks. Play the final battle first.
	if bool(NetworkService.spectate_state.get("replay_available", false)) and _spectate_completed_battle != str(NetworkService.spectate_state.get("battle_id", "")):
		return false
	# 回放还没放完就别抢 —— 播完 _on_spectate_battle_finished 会再走到这里。
	if _spectate_screen.begins_with("battle") and is_instance_valid(_battle) and _spectate_completed_battle != str(NetworkService.spectate_state.get("battle_id", "")):
		return true
	_spectate_screen = "over"
	var local := settlement.duplicate(true)
	local["can_return_room"] = true
	local["completed_round"] = int(match_state.get("completed_round", GameState.round_index))
	local["local_team"] = GameConstants.team_of_slot(NetworkService.spectate_view_slot)
	_show_game_over(local)
	_attach_spectator_hud()
	return true


func _attach_spectator_hud() -> void:
	# Settlement owns the full viewport; observer portraits must not cover its actions.
	if _spectate_screen == "over":
		return
	if is_instance_valid(_spectator_hud) and _spectator_hud.get_parent() == self:
		_spectator_hud.refresh()
		return
	_spectator_hud = SpectatorHudScript.new()
	_spectator_hud.waiting = _spectate_screen == "loading"
	_spectator_hud.seat_selected.connect(_on_spectate_seat_selected)
	_spectator_hud.leave_requested.connect(_spectate_leave)
	add_child(_spectator_hud)


func _on_spectate_seat_selected(slot: int) -> void:
	if str(NetworkService.spectate_state.get("phase", "")) != "prep" or bool(NetworkService.spectate_state.get("replay_pending", false)):
		return
	if slot == NetworkService.spectate_view_slot:
		return
	NetworkService.spectate_select_slot(slot)
	if _spectate_screen == "loading":
		_spectator_hud.refresh()
	elif _spectate_screen.begins_with("prep"):
		_spectate_show_loading()
	elif _spectate_screen.begins_with("battle"):
		# 换队就换视角；同一队的三个人看的是同一场，换人只换「我」的高亮。从头放这一场。
		_spectate_show_battle()
	elif _spectate_screen == "over":
		_spectate_screen = ""
		_spectate_try_game_over()
	elif is_instance_valid(_spectator_hud):
		_spectator_hud.refresh()


func _spectate_leave() -> void:
	NetworkService.spectate_request_leave()
	_spectate_cleanup()
	NetworkService.disconnect_session()
	_show_menu()


func _on_spectate_ended_in_match(reason: String) -> void:
	if not _spectate_active or _spectate_screen == "lobby":
		return   # 大厅那页自己提示、自己回主界面（Team3v3Lobby._on_spectate_ended）
	var en := LocaleManager.get_locale() == "en"
	var text := "The room was closed" if en else "房间已关闭"
	match reason:
		"spectate_kicked":
			text = "The host removed you from spectating" if en else "你已被房主请出观战席"
		"spectate_closed":
			text = "The host closed spectating" if en else "房主关闭了观战"
	preload("res://ui/components/GloryToast.gd").show_text(text)
	_spectate_cleanup()
	NetworkService.disconnect_session()
	_show_menu()


# 离开观战：GameState 里装的是别人的阵容（显示用，没写盘），从存档读回自己的。
func _spectate_cleanup() -> void:
	_spectate_active = false
	_spectate_last_battle = ""
	_spectate_completed_battle = ""
	_spectate_screen = ""
	_spectate_replays = {}
	if is_instance_valid(_spectator_hud):
		_spectator_hud.queue_free()
	_spectator_hud = null
	GameState.clear_pending_battle_package()
	if not SaveManager.load_run():
		GameState.team_mode = false
