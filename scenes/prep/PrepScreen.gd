extends "res://scenes/prep/PrepBoardController.gd"

signal startup_ready
var startup_staged := false
var _battle_ui_ready := false
var _early_round_start := false
# 观战只读模式（协议 44，2026-10-22）：画面和选手完全一样（GameState 由 SpectatorSeat 装好），
# 但**这一页自己会做的事一件都不做**：不采集萝卜、不摇商店、不写存档、不倒计时自动上阵、
# 不交棋盘、不进战斗流程。点按全部被一层透明遮罩吃掉（商店 / 拖拽 / 出售都在它下面）。
# 由 Main 在 add_child 之前设好。
#
# 皮肤预览（12-02，skin_preview_id 非空，定义在 PrepUI；宿主 scenes/menu/SkinBoardPreview.gd）也走这条只读路径，
# 区别只有三处：棋盘用预览的那张皮肤；遮罩在「商店」按钮和「刷新」按钮上开洞（只有这两样能点）；
# 不换背景音乐。GameState 由宿主摆演示数据、退出时还原。
var spectator_view := false


# 皮肤预览的遮罩：整屏吃点击，只在 holes 里的控件上让开（_has_point 返回 false，点击落到下面的按钮上）。
# 被盖住的控件看得见、点不动；holes 里的控件藏起来时洞也跟着没。
class PreviewInputShield extends Control:
	var holes: Array[Control] = []

	func _has_point(point: Vector2) -> bool:
		var at := get_global_transform() * point
		for hole in holes:
			if is_instance_valid(hole) and hole.is_visible_in_tree() and hole.get_global_rect().has_point(at):
				return false
		return true

const BattleReplayUtil = preload("res://scripts/battle/BattleReplayUtil.gd")
const BattleSim = preload("res://scripts/battle/BattleSimulator.gd")
# 只为拿它的 static 资源缓存（BattleRenderer.gd 没有 class_name）。战斗资源在这里
# 就绪之后，BattleScreen 那边 _scene_for_model_path 直接命中缓存、不再同步读盘。
const BattleRendererScript = preload("res://scenes/battle/BattleRenderer.gd")
const BackgroundCatalog := preload("res://scripts/assets/BattleBackgroundCatalog.gd")
const BackgroundLoader := preload("res://scripts/assets/FrameResourceLoader.gd")
const PrepRenderWarmup = preload("res://scripts/assets/BattleRenderWarmup.gd")
# 9.17 第二批：BGM 走常驻的 MusicService。
const MusicService := preload("res://ui/services/MusicService.gd")
const BattleLoadingOverlayScene := preload("res://ui/components/GloryLoadingOverlay.tscn")
const BattleLoadingOverlayScript := preload("res://ui/components/GloryLoadingOverlay.gd")

# 11.16：普通回合改为 MusicService.PLACEMENT_GROUP（摆放界面 1~3 随机），
# PvP 前改为 MusicService.PLACEMENT_PVP_MUSIC。旧常量名保留给外部引用。
const PREP_MUSIC_PATH := "res://assets/audio/bgm/placement_1.mp3"
const PREP_PVP_MUSIC_PATH := "res://assets/audio/bgm/placement_pvp.mp3"
# Player-facing frame rate only. Build identity remains in the startup log.
# BattleScreen is prefetched during deployment and retained across rounds.
const BATTLE_SCREEN_PATH := "res://scenes/battle/BattleScreen.tscn"
static var _cached_battle_scene: PackedScene
# 临时缓解（B7），不是修复。这是**主路径**的超时：原值 20 秒短于服务器的
# BOARD_SUBMIT_TIMEOUT_SEC(30)，任何需要看门狗兜底的回合，客户端都会先一步取消
# 战斗准备退回备战，而服务器随后才补交/转 AI —— 迟到的结算会跳过单位阵亡与成长，
# 造成客户端与服务器分叉。最终修法是 board ACK/服务端进度驱动，见文档 1B-1。
const TEAM_BATTLE_PREP_TIMEOUT_SEC := 60.0
const BATTLE_ACTION := "start_battle"
const BATTLE_ACTION_TIMEOUT_MSEC := 90000
const BATTLE_LOADING_MODAL_PRIORITY := 80

var _fps_label: Label
var _fps_accum := 0.0

var _battle_transition_running := false
var _battle_scene_handoff := false
var _battle_thread_requested := false
var _battle_thread_path := ""
var _loaded_battle_scene: PackedScene
var _background_loader: BackgroundLoader
var _background_match_key := ""
var _background_round := 0
var _battle_action_request_id := ""
var _battle_loading_overlay: BattleLoadingOverlayScript
var _battle_loading_modal_id := ""
var _battle_failure_code := ""
var _battle_failure_message := ""
var _battle_failure_retryable := true
# Debug-only seams for deterministic failure injection. They are inert in normal
# play and setters reject Release builds; no production branch reads test data.
var _battle_prepare_check_hook := Callable()
var _battle_scene_path_for_check := ""

func _ready() -> void:
	if spectator_view:
		await _ready_spectator()
		return
	# 11-26：自己的摆放界面一律从自己的皮肤开始建。上一页看队友棋盘时设的 view_id 正常在
	# _exit_tree 里就清了，这里再兜底一次 —— 漏清的话这一整回合自己的棋盘都会顶着队友的皮肤。
	PrepSkin.view_id = ""
	# 回合采集是备战入口的幂等结算点。动画和面板重建不会再次发放。
	#
	# 「谁负责发放」必须与本作其余萝卜动作用**同一条判据**：只有「联机且不是房主」
	# 交给服务端，其余（单人、房主）一律本地结算。对照
	# PrepBoardController.request_carrot_harvest_upgrade / request_upgrade_stone_draw，
	# 两者都是 `if team_active and not is_host: 走服务端`；买佣兵扣萝卜更是直接改
	# GameState，压根没有联网分支。房主在萝卜上本来就是本地权威。
	#
	# 此前这里写的是 `not NetworkService.team_active`，判据比其余动作**多挡了房主**：
	# 一进 3v3 大厅 team_active 就为 true（team_host/team_join 都会置位，本机开房也算），
	# 于是房主既不本地采集，也收不到自己广播的 room_state —— _apply_carrot_state 只在
	# 「客户端收包」和「重连恢复」两条路径上被调用，房主两条都不走，萝卜恒为 0。
	#
	# 不能改成「房主从 room.prep 回灌」：房主买佣兵只扣 GameState.carrots、不动账本，
	# 回灌会把花掉的萝卜还回来。
	var carrot_harvest_gain := 0
	var carrot_harvest_gains: Dictionary = {}
	var carrot_server_authoritative := NetworkService.team_active and not NetworkService.is_host
	# 教学：Boss 后那一次脚本收获讲完以后，每回合也照常收获（10.19 教程反馈第 4 条）。
	var local_harvest := not GameState.tutorial_mode or TutorialMode.round_harvest_enabled()
	if local_harvest and not carrot_server_authoritative:
		var harvest := GameState.harvest_carrots_for_round(GameState.round_index)
		if bool(harvest.get("ok", false)):
			carrot_harvest_gain = int(harvest.get("gain", 0))
			var local_slot := clampi(NetworkService.team_local_slot, 0, 5) if NetworkService.team_active else 4
			carrot_harvest_gains[local_slot] = carrot_harvest_gain
			SaveManager.save_run()
	elif carrot_server_authoritative and GameState.last_harvest_round == GameState.round_index:
		carrot_harvest_gain = NetworkService.last_carrot_harvest_gain
		if NetworkService.team_carrot_harvest_round == GameState.round_index:
			carrot_harvest_gains = NetworkService.team_carrot_harvest_gains.duplicate(true)
		if carrot_harvest_gains.is_empty():
			carrot_harvest_gains[clampi(NetworkService.team_local_slot, 0, 5)] = carrot_harvest_gain
	# 这套系统的失败模式全是**静默**的：不采集、被覆盖、被幂等挡掉，界面上一模一样，
	# 都只表现为"萝卜不涨"。留一行 Debug 日志，出问题时一眼能分辨是哪一种，
	# 不必再靠猜。Release 不打。
	if OS.is_debug_build():
		print("[CARROT] round=%d 本地采集=%s（team_active=%s is_host=%s tutorial=%s）本回合到账=%d 余额=%d/%d last_harvest_round=%d" % [
			GameState.round_index, str(not carrot_server_authoritative and not GameState.tutorial_mode),
			str(NetworkService.team_active), str(NetworkService.is_host), str(GameState.tutorial_mode),
			carrot_harvest_gain, GameState.carrots, GameState.carrot_capacity(),
			GameState.last_harvest_round])
	_board_hud.setup_cell_styles()
	if not NetworkService.session_changed.is_connected(_on_network_session_changed):
		NetworkService.session_changed.connect(_on_network_session_changed)
	if not NetworkService.team_lobby_changed.is_connected(_on_network_session_changed):
		NetworkService.team_lobby_changed.connect(_on_network_session_changed)
	if not NetworkService.team_lobby_changed.is_connected(_queue_server_preparation_assets):
		NetworkService.team_lobby_changed.connect(_queue_server_preparation_assets)
	if not NetworkService.team_round_start.is_connected(_on_team_round_start):
		NetworkService.team_round_start.connect(_on_team_round_start)
	if not AsyncActionController.action_state_changed.is_connected(_on_async_action_state_changed):
		AsyncActionController.action_state_changed.connect(_on_async_action_state_changed)
	if GameState.shop_offers.is_empty() or GameState.shop_offers[0].is_empty():
		_roll_shop()
	await _build(startup_staged)
	# 10.12 反馈第 7 条（棋盘皮肤在排位/组队里没生效）：摆放界面的皮肤图是 _build 那一刻
	# 定死的，而皮肤是登录后异步从账号服务器拉的。冷启动后立刻进一场对局时，界面可能
	# 在皮肤回来之前就建好了 —— 那一整局都是默认青草地。两道保险：
	#   ① 本会话还没成功拉到过 → 进对局补拉一次（拿不到就还是默认，不会更差）；
	#   ② 拉到 / 换皮肤 → reapply_prep_skin 把已经建好的棋盘图换过来。
	if not PlayerProfile.prep_skin_changed.is_connected(reapply_prep_skin):
		PlayerProfile.prep_skin_changed.connect(reapply_prep_skin)
	if AccountManager.is_logged_in() and not PrepSkin.loaded:
		PlayerProfile.refresh_prep_skin()
	if not NetworkService.team_treasure_effects_changed.is_connected(_on_team_treasure_effects_changed):
		NetworkService.team_treasure_effects_changed.connect(_on_team_treasure_effects_changed)
	# 10.18：开场就接上祭坛结果 —— 队友献祭的同步（uses < 0）要让没有祭坛的人也看到爆金币；
	# 原来只在自己点祭坛时才连这条信号。
	if not NetworkService.altar_result.is_connected(_on_altar_result):
		NetworkService.altar_result.connect(_on_altar_result)
	if not carrot_harvest_gains.is_empty():
		# 记账：客机那条路径（_maybe_play_pending_carrot_harvest）也会在权威采集
		# 到达时补播，两边共用这个标记保证一回合只播一次。
		_carrot_feedback_round = GameState.round_index
		call_deferred("play_carrot_harvest_feedback", carrot_harvest_gains)
	# 这条连接必须放在最派生的类里：_connect_treasure_signals 定义在 PrepFlowController，
	# 而面板的接线在 PrepUI._build() 里 —— 父类看不见子类的方法。
	if not _treasure.net_signals_needed.is_connected(_connect_treasure_signals):
		_treasure.net_signals_needed.connect(_connect_treasure_signals)
	# 商店卡片起拖/松手也要通知宿主（10.05 第 2 条返工）：商店卡的 drag_owner 是
	# 商店面板自己，宿主以前收不到这条路，于是「在商店里拖棋子上阵」时棋盘正中的
	# 计数图案不让位、16 个圆圈也不出现。同样必须在这里接线 ——
	# _on_drag_started / _finish_drag_state 定义在 PrepBoardController，
	# 而 _shop 的接线在 PrepUI._build() 里，父类看不见子类的方法。
	if not _shop.drag_started.is_connected(_on_drag_started):
		_shop.drag_started.connect(_on_drag_started)
	if not _shop.drag_ended.is_connected(_finish_drag_state):
		_shop.drag_ended.connect(_finish_drag_state)
	# 备战期只做**增量**：把后几轮的怪排进后台队列。
	# 大批量加载在大厅完成（Team3v3Lobby._setup_asset_loader）—— 备战期玩家在拖
	# 棋子、看羁绊，3D 棋盘和 UI 都在跑，往这里塞几百 MB 会直接卡到操作。
	if not GameState.tutorial_mode:
		BattleRendererScript.prefetch_upcoming_rounds(GameState.round_index)
	_start_prep_music()
	_setup_fps_overlay()
	_maybe_start_pending_treasure()
	_refresh_all()
	if GameState.tutorial_mode:
		TutorialMode.attach(tutorial_target_provider())
	_maybe_show_pvp_warning.call_deferred(PrepRules.next_round_kind())
	startup_ready.emit()
	if not GameState.tutorial_mode:
		NetworkService.prepare_local_bots()
	# ★ 10.12 第 6 条（用户 10.12 追加口径）：「准备倒计时」**不进离线自测**。
	#   离线自测 = 主菜单 debug 入口那一局本地测试（NetworkService.offline_selftest，
	#   断开会话后进大厅走本地槽位、team_active 恒为假）。用户口径是「离线自测还是
	#   保持原来的无倒计时」—— 调试时不想每回合被 45/60 秒的自动上阵打断。
	#   判据用 is_offline_team_match()，与设定里「退出对局」同源（只有离线自测为真；
	#   联网对局即使掉线也不为真）—— 所以「掉线 → AI 托管」那条联网路径不受影响。
	#   ★ prepare_local_bots() 留在上面那个 if 里：它属第 5 条（AI 真实经济），
	#     离线自测里的 AI 对手照样要备好，别跟着倒计时一起让开。
	if not GameState.tutorial_mode and not NetworkService.is_offline_team_match():
		var countdown := preload("res://scenes/prep/PrepCountdown.gd").new()
		countdown.name = "PrepCountdown"
		add_child(countdown)
	# Start disk/script loading while the player deploys pieces, not on Ready.
	_prefetch_battle_scene.call_deferred()
	if OS.has_feature("ios"): # platform-ok: validated iOS texture upload and handoff.
		_start_battle_background_prefetch.call_deferred()
	_warm_deployed_effects.call_deferred()
	_battle_ui_ready = true
	_recover_early_team_round_start.call_deferred()

# 观战：只建画面。和 _ready 的正常路径相比，留下的只有 _build / _refresh_all / 音乐 ——
# 那几样是纯显示；其余每一行都会改 GameState、写盘或者发网络请求。
func _ready_spectator() -> void:
	_board_hud.setup_cell_styles()
	# 11-26：棋盘用被观战那个人的皮肤（AI 是它这一局的随机皮肤），不是观战者自己的。
	# 观战换座位会整页重建（Main._spectate_show_prep），所以建之前设一次就够；离开时 _exit_tree 清掉。
	# 观战时 team_seat_profiles / team_seat_ai_skins 由观战状态喂（NetworkService 收观战入场那段）。
	if skin_preview_id.is_empty():
		PrepSkin.view_id = PrepSkin.seat_skin(NetworkService.team_seat_profiles, NetworkService.team_seat_ai_skins,
			NetworkService.spectate_view_slot)
	else:
		# 皮肤预览：棋盘用预览的那张；商店要有货才看得出刷新（观战是故意清空的），本机摇一份演示的
		PrepSkin.view_id = skin_preview_id
		if GameState.shop_offers.is_empty() or (GameState.shop_offers[0] as Dictionary).is_empty():
			_roll_local_shop()
	await _build(startup_staged)
	if not is_inside_tree():
		return
	# 皮肤预览不换背景音乐：盖在祈愿弹窗上，关掉回去还是祈愿那首
	if skin_preview_id.is_empty():
		_start_prep_music()
	_refresh_all()
	var shield: Control
	if skin_preview_id.is_empty():
		shield = Control.new()
		shield.name = "SpectatorInputShield"
	else:
		var preview_shield := PreviewInputShield.new()
		preview_shield.name = "SkinPreviewInputShield"
		# 只有换皮肤的那两样能点：底部商店按钮（开商店看卷轴背景）、刷新（看刷新特效）。
		# 商店开着时点商店外面会收起（_input 里那段，在 GUI 之前，遮罩挡不住也不用挡）。
		preview_shield.holes = [_shop.open_button, _shop.refresh_button]
		shield = preview_shield
	shield.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	shield.mouse_filter = Control.MOUSE_FILTER_STOP
	shield.z_index = 4000
	add_child(shield)
	startup_ready.emit()

func _start_prep_music() -> void:
	# 下一回合是 PVP（含最终 PVP）时放专属音乐，否则放普通摆放音乐。
	var next_kind := PrepRules.next_round_kind()
	# 11.18：本局第一次进摆放界面 = 开局（后面的回合 begin_match 不再生效）。
	MusicService.begin_match()
	if next_kind == "pvp" or next_kind == "final":
		MusicService.play(MusicService.PLACEMENT_PVP_MUSIC)
	else:
		# 11.18：摆放界面 1~3 开局随机一首，整局都是它；每回合回到这里从头放。
		MusicService.play_match_group(MusicService.PLACEMENT_GROUP)
	# 9.17 第二批：改走常驻 MusicService（播放器挂 root，不随页面释放）。
	# 原来这里自建 AudioStreamPlayer 并 add_child 到备战页上；Main._clear() 切页面
	# 时会把整页释放掉。BGM 由服务统一持有后，「打开子界面音乐断掉」那类问题
	# 不会再从这一页冒出来。
	#
	# 「同一首不重启」由服务内部判等负责：每回合重建备战页时会再调一次这里，
	# prep_music 不会从 0 秒重头播。load() 的注意事项（Android 导出包只含导入
	# 产物）也已收进 MusicService._stream_for()。

func _setup_fps_overlay() -> void:
	_fps_label = Label.new()
	_fps_label.name = "FpsOverlay"
	_fps_label.text = "FPS --"
	# B8: moved off the very top-left corner so the readout is clearly visible on
	# mobile (was Vector2(8, 2), jammed into the edge per bug report 9.9bug提交及修复08 #8).
	_fps_label.position = Vector2(16, 8)
	_fps_label.add_theme_font_size_override("font_size", 14)
	_fps_label.add_theme_color_override("font_color", Color(0.6, 1.0, 0.6))
	_fps_label.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
	_fps_label.add_theme_constant_override("outline_size", 3)
	_fps_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_fps_label.z_index = 300
	add_child(_fps_label)
	SafeArea.track(_fps_label)

func _exit_tree() -> void:
	_cancel_battle_background_prefetch()
	if PlayerProfile.prep_skin_changed.is_connected(reapply_prep_skin):
		PlayerProfile.prep_skin_changed.disconnect(reapply_prep_skin)
	if NetworkService.session_changed.is_connected(_on_network_session_changed):
		NetworkService.session_changed.disconnect(_on_network_session_changed)
	if NetworkService.team_lobby_changed.is_connected(_on_network_session_changed):
		NetworkService.team_lobby_changed.disconnect(_on_network_session_changed)
	if NetworkService.team_lobby_changed.is_connected(_queue_server_preparation_assets):
		NetworkService.team_lobby_changed.disconnect(_queue_server_preparation_assets)
	if NetworkService.team_treasure_effects_changed.is_connected(_on_team_treasure_effects_changed):
		NetworkService.team_treasure_effects_changed.disconnect(_on_team_treasure_effects_changed)
	if NetworkService.team_round_start.is_connected(_on_team_round_start):
		NetworkService.team_round_start.disconnect(_on_team_round_start)
	if AsyncActionController.action_state_changed.is_connected(_on_async_action_state_changed):
		AsyncActionController.action_state_changed.disconnect(_on_async_action_state_changed)
	AsyncActionController.clear_for_owner(self, "prep_scene_exit")
	if NetworkService.team_prep_boards_changed.is_connected(_on_teammate_board_changed):
		NetworkService.team_prep_boards_changed.disconnect(_on_teammate_board_changed)
	# 11-26：看队友棋盘 / 观战时设的「显示别人的皮肤」清回自己的，后台还没读完的皮肤图取回来（PrepUI.drop_view_skin）。
	drop_view_skin()
	# 聊天入口建在 PrepUI 层，但生命周期钩子只有这一层有。
	_teardown_chat_entry()
	_close_battle_loading_overlay()
	release_tutorial_target_provider()

func _on_team_round_start() -> void:
	if spectator_view or _battle_launch_emitted or _battle_transition_running:
		return
	if not _battle_ui_ready:
		_early_round_start = true
		return
	_early_round_start = false
	# 正在看队友棋盘也要先回来：开打前的自动上阵、存档都按自己的棋盘做。
	exit_teammate_view()
	# All players readied -> launch this round's battle.
	_auto_deploy_at_deadline()
	RaceRelationService.finalize_for_battle(GameState.board_slots, GameState.bench_slots)
	SaveManager.save_run()
	_emit_battle_request_once()

# A result may arrive during the opening cue or asynchronous UI construction.
func _current_team_round_has_result() -> bool:
	var state: Dictionary = NetworkService.latest_match_state
	return NetworkService.team_active and not NetworkService.is_host \
		and int(state.get("completed_round", -1)) == GameState.round_index \
		and not str(state.get("battle_id", "")).is_empty() \
		and str(state.get("battle_id", "")) == NetworkService.current_battle_id

func _recover_early_team_round_start() -> void:
	if not _battle_ui_ready or spectator_view or not NetworkService.team_active:
		return
	var battle_locked := NetworkService.server_phase == "battle" \
		and NetworkService.server_round_index == GameState.round_index
	if _early_round_start or battle_locked or _current_team_round_has_result():
		_on_team_round_start()

func _auto_deploy_at_deadline() -> void:
	if spectator_view:
		return
	if GameState.tutorial_mode:
		return
	# ★ 10.12 第 6 条（用户追加口径）：离线自测没有倒计时，也就没有「到点自动上阵」。
	#   这条守卫在离线自测里本来就走不到（能调它的两条路 —— PrepCountdown 的到期回调、
	#   team_round_start —— 离线自测都不经过，后者只在房主的联机房间流程里 emit），
	#   加它是把「碰巧到不了」变成「结构上到不了」，也让门禁可以直接调它验证。
	if NetworkService.is_offline_team_match():
		return
	var rng := RandomNumberGenerator.new()
	rng.seed = hash([NetworkService.shared_seed, GameState.round_index, NetworkService.team_local_slot, "timeout_cell"])
	var result := preload("res://scripts/rounds/PrepDeadline.gd").deploy(
		GameState.board_slots, GameState.bench_slots, GameState.shop_offers, GameState.shop_sold,
		GameState.gold, GameState.owned_treasures, rng.randi_range(0, GameConstants.CELL_COUNT - 1), GameState.team_clearance_sale_active)
	if not bool(result.get("changed", false)):
		return
	if result.has("shop_index"):
		GameState.spend_gold(int(result.cost))
		var cell: Dictionary = GameState.board_slots[int(result.cell_index)]
		cell["uid"] = GameState.mint_piece_uid()
		# 猴子：到点替玩家买的这一枚也算本回合第一笔（用户 11-25 定）。复制品随这笔 buy 一起报，
		# 它和棋盘上这一枚同名一星，会当场合成二星（服务器放行这笔 merge，见 NetworkService._valid_timeout_merge）。
		var copy_plan := _plan_pet_first_buy_copy(GameState.shop_offers[int(result.shop_index)])
		var payload := {"shop_index": int(result.shop_index), "offer_id": GameState.shop_offer_id,
			"uid": str(cell.uid), "timeout_deploy": true}
		_add_pet_copy_to_buy(payload, copy_plan)
		_shadow_report("buy", payload)
		_apply_pet_first_buy_copy(copy_plan)
	RaceRelationService.reconcile_board(GameState.board_slots, GameState.bench_slots, false, true)
	SaveManager.save_run()
	_refresh_all()

func _process(delta: float) -> void:
	refresh_four_star_visuals(delta)
	_overlay.update_release_state()
	# 10.12 bug 文档第 4 条：详情框关掉后要撤掉棋盘上的「检视高亮 + 射程预览」
	# （长按查看属性时点亮的）。放这里是因为关闭详情有好多条路（点框外、Escape、
	# 再点一下），PrepDetailOverlay.hide_detail 没有信号；用「上帧开 / 这帧关」
	# 这个翻转点来清最省事，也只在翻转那一下才动可读性层。
	_sync_board_inspect_after_overlay()
	if GameState.tutorial_mode:
		# A detail popup is a deliberate reading task. Pause the unrelated tutorial
		# chrome while it is topmost, then restore from the same semantic target.
		TutorialMode.set_overlay_suppressed(_overlay.is_showing())
		TutorialMode.update_overlay()
	if _fps_label != null:
		_fps_accum += delta
		if _fps_accum >= 0.25:
			_fps_accum = 0.0
			_fps_label.text = "FPS %d" % int(Engine.get_frames_per_second())

func _input(event: InputEvent) -> void:
	# Keep the selected UID and its gold stable until the server settles this
	# transaction. The detail panel shows the pending state; no early VFX/charge.
	if not NetworkService.four_star_request_id.is_empty():
		get_viewport().set_input_as_handled()
		return
	# Let modal controls and their backdrops own the complete click.
	if (is_instance_valid(_carrot_panel) and _carrot_panel.visible) or not ModalStack.top_id().is_empty():
		return
	if _detail != null and _detail.visible:
		# PopupPanel owns outside-click/Escape dismissal. Its input positions
		# are popup-local, so the main viewport must not reinterpret them.
		return
	if _shop.picker_open and _shop.panel != null and _shop.panel.visible:
		var shop_pointer := Vector2.ZERO
		var shop_should_check := false
		if event is InputEventMouseButton:
			var shop_mouse := event as InputEventMouseButton
			if shop_mouse.pressed and shop_mouse.button_index == MOUSE_BUTTON_LEFT:
				shop_pointer = shop_mouse.position
				shop_should_check = true
		elif event is InputEventScreenTouch:
			var shop_touch := event as InputEventScreenTouch
			if shop_touch.pressed:
				shop_pointer = shop_touch.position
				shop_should_check = true
		# Use this event's viewport position. Touch and the first mouse press
		# may arrive before Godot updates the hovered control.
		var click_on_shop := _shop_control_contains(_shop.panel, shop_pointer)
		var click_on_shop_btn := _shop_control_contains(_shop.open_button, shop_pointer)
		var click_on_shop_side := false
		if is_instance_valid(_shop.side_controls) and _shop.side_controls.visible:
			for child in _shop.side_controls.get_children():
				if _shop_control_contains(child as Control, shop_pointer):
					click_on_shop_side = true
					break
		# 点在商店属性卡上不算「点商店外面」
		var click_on_detail_card := _shop_control_contains(_shop_detail_card, shop_pointer)
		if shop_should_check and not click_on_shop and not click_on_shop_btn and not click_on_shop_side \
				and not click_on_detail_card:
			_shop.close_picker()
	# 佣兵选择层原本在这里手写「点面板矩形之外就关」。它已迁进 ModalStack
	# （C-11 的 C3），关闭改由 backdrop 的 dismiss_on_backdrop 承担 ——
	# backdrop 在 _unhandled_input 之前就消费掉那一下点击，这段永远不会再触发。
	# 而且 _merc_overlay 现在是每次开合重建的瞬时节点，留着这段就是一处读死指针的
	# 死代码，所以删掉而不是留着。商店那段仍是自建面板，保持原样。

func _shop_control_contains(control: Control, pointer: Vector2) -> bool:
	return is_instance_valid(control) and control.is_visible_in_tree() \
		and Rect2(Vector2.ZERO, control.size).has_point(control.get_global_transform_with_canvas().affine_inverse() * pointer)


func take_loaded_battle_scene() -> PackedScene:
	var scene := _loaded_battle_scene
	_loaded_battle_scene = null
	return scene


func set_battle_prepare_check_hook(hook: Callable) -> bool:
	if not OS.is_debug_build():
		return false
	_battle_prepare_check_hook = hook
	return true


func set_battle_scene_path_for_check(path: String) -> bool:
	if not OS.is_debug_build():
		return false
	_battle_scene_path_for_check = path
	return true


func battle_action_request_id_for_check() -> String:
	return _battle_action_request_id if OS.is_debug_build() else ""


func battle_loading_snapshot_for_check() -> Dictionary:
	if not OS.is_debug_build() or _battle_loading_overlay == null \
			or not is_instance_valid(_battle_loading_overlay):
		return {}
	return _battle_loading_overlay.snapshot()


func _battle_scene_path() -> String:
	if OS.is_debug_build() and not _battle_scene_path_for_check.is_empty():
		return _battle_scene_path_for_check
	return BATTLE_SCREEN_PATH


func _on_start_battle_input_down() -> void:
	var action := "team_ready_toggle" if NetworkService.team_active else BATTLE_ACTION
	AsyncActionController.record_input_received(action, "prep/start_battle")


func _open_battle_loading_overlay(request_id: String, cancellable: bool) -> bool:
	_close_battle_loading_overlay()
	_battle_loading_overlay = BattleLoadingOverlayScene.instantiate() as BattleLoadingOverlayScript
	if _battle_loading_overlay == null:
		_set_battle_failure("LOAD_UI_CREATE", tr("battle_load_error_scene"), true)
		return false
	_battle_loading_overlay.cancel_requested.connect(_on_battle_loading_cancel_requested)
	_battle_loading_overlay.retry_requested.connect(_on_battle_loading_retry_requested)
	_battle_loading_modal_id = ModalStack.push(_battle_loading_overlay, {
		"id": "battle_loading_%s" % request_id,
		"owner": self,
		"priority": BATTLE_LOADING_MODAL_PRIORITY,
		"dismiss_on_backdrop": false,
	})
	if _battle_loading_modal_id.is_empty():
		_battle_loading_overlay = null
		_set_battle_failure("LOAD_UI_MODAL", tr("battle_load_error_scene"), true)
		return false
	_battle_loading_overlay.configure({
		"request_id": request_id,
		"title": tr("battle_load_title"),
		"stage_key": "submit_roster",
		"stage_text": tr("battle_load_submit"),
		"detail": tr("battle_load_submit_detail"),
		"cancellable": cancellable,
		"cancel_text": tr("battle_load_cancel"),
		"cancel_reason": "" if cancellable else tr("battle_load_cannot_cancel"),
	})
	return true


func _close_battle_loading_overlay() -> void:
	if not _battle_loading_modal_id.is_empty():
		ModalStack.pop(_battle_loading_modal_id, "battle_loading_closed")
	_battle_loading_modal_id = ""
	_battle_loading_overlay = null


func _set_battle_stage(
	stage_key: String,
	stage_text: String,
	detail: String = "",
	ratio: float = -1.0,
	counts: String = ""
) -> void:
	if not _battle_action_request_id.is_empty():
		AsyncActionController.update_context(_battle_action_request_id, {
			"stage": stage_key,
			"progress": ratio,
		})
	if _battle_loading_overlay != null and is_instance_valid(_battle_loading_overlay):
		_battle_loading_overlay.set_stage(stage_key, stage_text, detail, ratio, counts)


func _set_battle_failure(code: String, message: String, retryable: bool) -> void:
	_battle_failure_code = code
	_battle_failure_message = message
	_battle_failure_retryable = retryable


func _emit_battle_request_once() -> void:
	var cancellable := not NetworkService.team_active
	var request_id := AsyncActionController.begin(BATTLE_ACTION, {
		"owner": self,
		"control_id": "prep/start_battle",
		"timeout_msec": BATTLE_ACTION_TIMEOUT_MSEC,
		"cancellable": cancellable,
		"cancel_reason": "" if cancellable else "team_resolution_committed",
		"stage": "submit_roster",
	})
	if request_id.is_empty():
		return
	if _battle_launch_emitted or _battle_transition_running:
		return
	_battle_action_request_id = request_id
	_battle_failure_code = ""
	_battle_failure_message = ""
	_battle_failure_retryable = true
	RaceRelationService.finalize_for_battle(GameState.board_slots, GameState.bench_slots)
	_battle_launch_emitted = true
	_battle_transition_running = true
	# A drag may already be in flight when everyone readies or the timer expires.
	if get_viewport().gui_is_dragging():
		get_viewport().gui_cancel_drag()
	_finish_drag_state()
	GameState.clear_pending_battle_package()
	_loaded_battle_scene = _cached_battle_scene if _battle_scene_path() == BATTLE_SCREEN_PATH else null
	if _start_battle_button != null:
		# 「准备 / 未准备」的宝石红·青是**实例级 stylebox 覆盖**，会盖掉忙碌皮肤
		# （GloryBusy 变体）⇒ 进忙碌前先撤掉，让「正在加载」看着还是加载。
		_clear_ready_button_tone()
		_start_battle_button.show_pending(request_id, "Loading" if LocaleManager.get_locale().begins_with("en") else "加载中")
		_set_ready_orbit(2)
	# 10.18 晚二：备战（team_mode）不再弹「战斗准备」窗口 —— 棋盘在准备时就交了，
	# 无掉线时服务端毫秒级 finalize，弹窗只会闪一下；有掉线时按用户口径也同样不弹。
	# 提交后的反馈由开始按钮 busy 态（「正在准备战斗」）承担，随后直接切 BattleScreen，
	# 用它自带的蓝色读条（BattlePrepareBar）完成剩余准备。单人路径保留原窗口
	# （可取消、失败可重试的契约不变）；备战失败的兜底面板见 _recover_battle_prepare。
	if not GameState.team_mode and not _open_battle_loading_overlay(request_id, cancellable):
		AsyncActionController.fail(request_id, _battle_failure_code, true)
		return
	AsyncActionController.mark_pending(request_id)
	_start_battle_thread_load()
	var battle_ready := await _prepare_battle_package_before_scene(request_id)
	if not _battle_request_is_active(request_id):
		return
	if not battle_ready:
		_fail_current_battle_action()
		return
	if not await _finish_battle_thread_load(request_id):
		if _battle_request_is_active(request_id):
			_fail_current_battle_action()
		return
	if not _battle_request_is_active(request_id):
		return
	# The battle page shows only the unfinished part of background preparation.
	_preload_battle_assets(request_id)
	if not _battle_request_is_active(request_id):
		return
	_set_battle_stage("enter_battle", tr("battle_load_enter"), "", 1.0)
	if _battle_loading_overlay != null and is_instance_valid(_battle_loading_overlay):
		_battle_loading_overlay.set_entering(tr("battle_load_enter"))
	_handoff_battle_background()
	_battle_scene_handoff = true
	AsyncActionController.succeed(request_id)
	_close_battle_loading_overlay()
	_battle_transition_running = false
	battle_requested.emit()

# Queue the authoritative list without holding the prep modal after the server
# finishes. BattleScreen owns the remaining wait and reuses these exact caches.
func _preload_battle_assets(_request_id: String) -> void:
	for replay in [NetworkService.team_replay, NetworkService.team_replay_rival]:
		_queue_preparation_assets(replay)
		# 这一场马上要打：插队到最前（后台预载一次只跑一个，见 BattleAssetService.MAX_IN_FLIGHT）。
		BattleAssetService.prioritize(BattleAssetManifest.replay_paths(replay))
	BattleAssetService.promote_future_to_battle(GameState.round_index)
	BattleAssetService.harvest()
	_set_battle_stage("load_battle_assets", tr("battle_load_assets"))

func _queue_server_preparation_assets() -> void:
	var manifest: Dictionary = NetworkService.team_asset_prefetch
	if _can_background_prepare() and NetworkService.team_active \
			and int(manifest.get("round", -1)) == GameState.round_index \
			and str(manifest.get("battle_id", "")) == NetworkService.current_battle_id:
		_queue_preparation_assets(manifest)

func _queue_preparation_assets(replay: Dictionary) -> void:
	BattleAssetService.acquire_many(BattleAssetManifest.replay_paths(replay),
		BattleAssetService.owner_future(GameState.round_index))
	VFXManager.preload_textures(BattleAssetManifest.replay_texture_paths(replay))

# True from the moment this round commits to launching its battle until the
# battle scene is actually created — i.e. the async replay-packaging window.
# Main uses this to hold off applying a server match_state that arrives early
# (see Main._on_network_match_state_received).
func is_committing_to_battle() -> bool:
	return _battle_launch_emitted or _battle_transition_running

func _battle_background_match_key() -> String:
	return BackgroundCatalog.match_key_for(NetworkService.team_room_id, NetworkService.spectate_room_id, GameState.run_nonce)

func _start_battle_background_prefetch() -> void:
	if not _can_background_prepare() or _battle_transition_running or _background_loader != null:
		return
	if (not GameState.team_mode or GameState.tutorial_mode or spectator_view
			or not NetworkService.team_active or NetworkService.spectate_room_id > 0):
		return
	_background_round = GameState.round_index
	_background_match_key = _battle_background_match_key()
	var kind := RoundService.schedule_kind_for_round(_background_round)
	var path := BackgroundCatalog.path_for(kind, _background_round, GameState.FINAL_ROUND, _background_match_key)
	_background_loader = BackgroundLoader.new()
	_load_battle_background(_background_loader, get_tree(), path)

# A screen may exit while the one threaded read is in progress. This coroutine
# owns the loader independently until it drains the request, including after cancel().
static func _load_battle_background(loader: BackgroundLoader, tree: SceneTree, path: String) -> void:
	await loader.load_paths(tree, [path])

func _cancel_battle_background_prefetch() -> void:
	if _background_loader != null:
		_background_loader.cancel()
		_background_loader = null

func _handoff_battle_background() -> void:
	if _background_loader == null:
		return
	if (NetworkService.team_active and NetworkService.spectate_room_id <= 0
			and GameState.round_index == _background_round and _battle_background_match_key() == _background_match_key):
		var kind := str(NetworkService.team_replay.get("kind", "team"))
		if kind == "team" or kind.is_empty():
			kind = RoundService.schedule_kind_for_round(_background_round)
		var path := BackgroundCatalog.path_for(kind, _background_round, GameState.FINAL_ROUND, _background_match_key)
		var texture := _background_loader.resources.get(path) as Texture2D
		if texture != null:
			BattleAssetService.retain_ready_resource(path, texture, BattleAssetService.OWNER_BATTLE)
	_cancel_battle_background_prefetch()

func _prefetch_battle_scene() -> void:
	_start_battle_thread_load()
	while is_inside_tree() and not _battle_transition_running:
		if _harvest_battle_scene():
			return
		if ResourceLoader.load_threaded_get_status(_battle_thread_path) != ResourceLoader.THREAD_LOAD_IN_PROGRESS:
			return
		await get_tree().process_frame

# Prepare visible pieces first, then the server's locked visual manifest while
# it computes replay frames. The final replay remains authoritative; newly
# summoned units are prepared by BattleScreen's remaining-work path.
func _warm_deployed_effects() -> void:
	var warmup := PrepRenderWarmup.new()
	add_child(warmup)
	while _can_background_prepare():
		var replay := _effect_prefetch_replay()
		_queue_preparation_assets(replay)
		BattleAssetService.harvest()
		# A slow texture for one unit must not block every other unit's warmup.
		# Completed jobs stay cached across scene handoff; an interrupted job is
		# deliberately left unfinished for BattleScreen to resume safely.
		if DisplayServer.get_name() != "headless" and _prep_river_viewport != null:
			for key in replay.roster:
				if not _can_background_prepare():
					break
				var unit_replay := {"roster": {key: replay.roster[key]}}
				var paths := BattleAssetManifest.replay_texture_paths(unit_replay)
				if VFXManager.ready_texture_count(paths) != paths.size():
					continue
				if PrepRenderWarmup.pending_job_count([unit_replay], _prep_river_viewport) == 0:
					continue
				await warmup.prepare_replays([unit_replay], _prep_river_viewport,
					Callable(), _can_background_prepare)
		if not _can_background_prepare():
			break
		# Poll during server computation too. Resource requests are deduplicated.
		await get_tree().create_timer(0.1 if _battle_transition_running else 1.0).timeout
	if is_instance_valid(warmup):
		warmup.queue_free()

# Ready can spend seconds waiting for teammates/server. Keep using that time
# for incremental preparation; stop only when handing the scene to BattleScreen.
func _can_background_prepare() -> bool:
	return is_inside_tree() and not _battle_scene_handoff

func _effect_prefetch_replay() -> Dictionary:
	var roster := {}
	for cell in GameState.board_slots + GameState.mercenary_slots:
		if cell is Dictionary:
			var definition: Dictionary = cell.get("def", {})
			var unit_id := str(cell.get("id", definition.get("id", "")))
			if not unit_id.is_empty():
				roster[unit_id] = {"id":unit_id, "def":definition}
	# Local-host board broadcasts may arrive while simulation is running. Never
	# reuse a previous round's boards or guess a remote player's current lineup.
	for snapshot in NetworkService.team_boards.values():
		if not snapshot is Dictionary or int(snapshot.get("round", -1)) != GameState.round_index:
			continue
		for cell in NetProtocol.extract_board(snapshot) + NetProtocol.extract_mercenaries(snapshot):
			if cell is Dictionary:
				var definition: Dictionary = cell.get("def", {})
				var unit_id := str(cell.get("id", definition.get("id", "")))
				if not unit_id.is_empty():
					roster[unit_id] = {"id": unit_id, "def": definition}
	# In prep, round_index already names the battle about to start.
	var pending_round := GameState.round_index
	var kind := RoundService.schedule_kind_for_round(pending_round)
	if BattleAssetManifest.has_seed() and kind not in ["pvp", "final"]:
		var boss_definition := BattleSimShared._round_boss_template(pending_round) if kind == "boss" else {}
		var definitions := [BattleSimShared._round_boss_monster_template(boss_definition, pending_round) if kind == "boss" else BattleSimShared._round_monster_template(pending_round)]
		if kind == "boss":
			definitions.append(boss_definition)
		for definition: Dictionary in definitions:
			var unit_id := str(definition.get("id", ""))
			if not unit_id.is_empty():
				roster[unit_id] = {"id":unit_id, "def":definition}
	# Dedicated servers publish a compact visual manifest before computing frames.
	# It overrides speculative PvE definitions and includes teammates and AI.
	var manifest: Dictionary = NetworkService.team_asset_prefetch
	if NetworkService.team_active and int(manifest.get("round", -1)) == GameState.round_index \
			and str(manifest.get("battle_id", "")) == NetworkService.current_battle_id:
		roster.merge(manifest.get("roster", {}), true)
	return {"roster":roster}

var _battle_thread_type_invalid := false

func _harvest_battle_scene() -> bool:
	if _battle_scene_path() == BATTLE_SCREEN_PATH and _cached_battle_scene != null:
		_loaded_battle_scene = _cached_battle_scene
		return true
	if not _battle_thread_requested or ResourceLoader.load_threaded_get_status(_battle_thread_path) != ResourceLoader.THREAD_LOAD_LOADED:
		return false
	_loaded_battle_scene = ResourceLoader.load_threaded_get(_battle_thread_path) as PackedScene
	_battle_thread_type_invalid = _loaded_battle_scene == null
	if _battle_thread_path == BATTLE_SCREEN_PATH:
		_cached_battle_scene = _loaded_battle_scene
	return _loaded_battle_scene != null

func _start_battle_thread_load() -> void:
	if _battle_thread_requested and _battle_thread_path == _battle_scene_path():
		return
	_battle_thread_requested = true
	_battle_thread_type_invalid = false
	_battle_thread_path = _battle_scene_path()
	if _battle_thread_path == BATTLE_SCREEN_PATH and _cached_battle_scene != null:
		_loaded_battle_scene = _cached_battle_scene
		return
	var err := ResourceLoader.load_threaded_request(_battle_thread_path)
	if err != OK and err != ERR_BUSY:
		push_warning("BattleScreen async load request failed: %s (%s)" % [err, _battle_thread_path])

func _finish_battle_thread_load(request_id: String) -> bool:
	_start_battle_thread_load()
	var scene_path := _battle_thread_path
	if scene_path.is_empty():
		scene_path = _battle_scene_path()
	_set_battle_stage("load_battle_scene", tr("battle_load_scene"), "", 0.55)
	var progress := []
	while true:
		if not _battle_request_is_active(request_id):
			return false
		if _harvest_battle_scene():
			_set_battle_stage("load_battle_scene", tr("battle_load_scene"), "", 0.70)
			return true
		if _battle_thread_type_invalid:
			_set_battle_failure("BATTLE_SCENE_EMPTY", tr("battle_load_error_scene"), true)
			return false
		var status := ResourceLoader.load_threaded_get_status(scene_path, progress)
		if not progress.is_empty():
			_set_battle_stage("load_battle_scene", tr("battle_load_scene"), "",
				0.55 + clampf(float(progress[0]), 0.0, 1.0) * 0.15)
		if status == ResourceLoader.THREAD_LOAD_LOADED:
			_set_battle_stage("load_battle_scene", tr("battle_load_scene"), "", 0.70)
			_loaded_battle_scene = ResourceLoader.load_threaded_get(scene_path) as PackedScene
			if _loaded_battle_scene == null:
				_set_battle_failure("BATTLE_SCENE_EMPTY", tr("battle_load_error_scene"), true)
				return false
			return true
		if status == ResourceLoader.THREAD_LOAD_FAILED or status == ResourceLoader.THREAD_LOAD_INVALID_RESOURCE:
			_loaded_battle_scene = load(scene_path) as PackedScene
			if _loaded_battle_scene == null:
				_set_battle_failure("BATTLE_SCENE_LOAD", tr("battle_load_error_scene"), true)
				return false
			_set_battle_stage("load_battle_scene", tr("battle_load_scene"), "", 0.70)
			return true
		await get_tree().process_frame
	return false

func _prepare_battle_package_before_scene(request_id: String) -> bool:
	if OS.is_debug_build() and _battle_prepare_check_hook.is_valid():
		var injected: Variant = await _battle_prepare_check_hook.call(request_id)
		if not _battle_request_is_active(request_id):
			return false
		if injected is Dictionary:
			var result: Dictionary = injected
			match str(result.get("result", "continue")):
				"succeeded":
					return true
				"failed":
					_set_battle_failure(
						str(result.get("error_code", "INJECTED_FAILURE")),
						str(result.get("message", tr("battle_load_error_sync"))),
						bool(result.get("retryable", true)))
					return false
	if GameState.team_mode:
		return await _prepare_team_battle_package(request_id)
	_set_battle_stage("submit_roster", tr("battle_load_submit"), tr("battle_load_submit_detail"), 0.08)
	return true

func _prepare_team_battle_package(request_id: String) -> bool:
	_set_battle_stage("submit_roster", tr("battle_load_submit"), tr("battle_load_submit_detail"), 0.08)
	if not NetworkService.team_active:
		_set_battle_stage("generate_replay", tr("battle_load_generate_replay"), "", -1.0)
		var local_a: Dictionary = await _prepare_tutorial_scripted_replay(request_id)
		if not _battle_request_is_active(request_id):
			TutorialMode.clear_ai_roster_plan()
			return false
		if local_a.is_empty():
			_set_battle_failure("TUTORIAL_ROSTER_BALANCE", tr("battle_load_error_sync"), true)
			return false
		var local_b: Dictionary = await BattleSim.compute_team_replay_async(1)
		# 阵容计划只服务这一场：两场都算完立刻清掉，别让下一次备战捡到旧计划。
		TutorialMode.clear_ai_roster_plan()
		if not _battle_request_is_active(request_id):
			return false
		BattleSim.stamp_team_round_damages(local_a, local_b)
		NetworkService.team_replay_rival = local_b
		return _store_team_battle_package(local_a, request_id)

	AsyncActionController.set_cancellable(_battle_action_request_id, false, "team_resolution_committed")
	if _battle_loading_overlay != null and is_instance_valid(_battle_loading_overlay):
		_battle_loading_overlay.set_cancel_policy(false, tr("battle_load_cannot_cancel"))
	# Do not discard an already acknowledged replay or resubmit it as round N+1.
	if _current_team_round_has_result():
		return await _wait_for_team_replay(request_id)
	NetworkService.team_replay = {}
	NetworkService.team_replay_rival = {}
	NetworkService.team_submit_board(NetProtocol.team_board_submission(GameState.board_slots, GameState.mercenary_slots))
	# 10.18 晚二：备战不开「战斗准备」窗口了（见 _emit_battle_request_once 的 team_mode
	# 守卫），这里的阶段只喂 AsyncActionController 遥测；视觉由开始按钮 busy 态
	# 直接交接给 BattleScreen 的读条。
	if NetworkService.is_host and not bool(NetworkService.get("_dedicated_server")):
		_set_battle_stage("generate_replay", tr("battle_load_generate_replay"), "", -1.0)
	else:
		_set_battle_stage("receive_replay", tr("battle_load_receive_replay"), "", -1.0)
	var my_team := GameConstants.team_of_slot(NetworkService.team_local_slot)
	if NetworkService.is_host and not bool(NetworkService.get("_dedicated_server")):
		if not await _wait_for_team_boards(request_id):
			return false
		_set_battle_stage("generate_replay", tr("battle_load_generate_replay"), "", -1.0)
		var replay_a: Dictionary = await BattleSim.compute_team_replay_async(0)
		if not _battle_request_is_active(request_id):
			return false
		var replay_b: Dictionary = await BattleSim.compute_team_replay_async(1)
		if not _battle_request_is_active(request_id):
			return false
		BattleSim.stamp_team_round_damages(replay_a, replay_b)
		NetworkService.team_broadcast_replays(replay_a, replay_b)
		NetworkService.team_replay_rival = replay_b if my_team == 0 else replay_a
		return _store_team_battle_package(replay_a if my_team == 0 else replay_b, request_id)
	_set_battle_stage("receive_replay", tr("battle_load_receive_replay"), "", -1.0)
	return await _wait_for_team_replay(request_id)

# Tutorial PvP: select a real battle satisfying the scripted outcome and HP budget.
# Try roster/star plans, then tune AI strength; never publish a mismatching replay.
func _prepare_tutorial_scripted_replay(request_id: String) -> Dictionary:
	if not TutorialMode.scripted_pvp_round():
		TutorialMode.clear_ai_roster_plan()
		return await BattleSim.compute_team_replay_async(0)
	return await preload("res://scripts/tutorial/TutorialBattleDirector.gd").prepare(
		func() -> bool: return _battle_request_is_active(request_id))


func _wait_for_team_boards(request_id: String) -> bool:
	var wait_elapsed := 0.0
	while not NetworkService.team_boards_available():
		if NetworkService.state == NetworkService.SessionState.FAILED or NetworkService.state == NetworkService.SessionState.RECONNECTING:
			# 掉线：中止本次打包，重连遮罩/恢复流程接管
			_set_battle_failure("NETWORK_INTERRUPTED", tr("battle_load_error_network"), true)
			return false
		if not _battle_request_is_active(request_id):
			return false
		await get_tree().create_timer(0.1).timeout
		wait_elapsed += 0.1
		if wait_elapsed >= TEAM_BATTLE_PREP_TIMEOUT_SEC:
			_set_battle_failure("TEAM_BOARD_TIMEOUT", tr("battle_load_error_sync"), true)
			return false
	return true

func _wait_for_team_replay(request_id: String) -> bool:
	var wait_elapsed := 0.0
	while not BattleReplayUtil.valid_team_replay(NetworkService.team_replay):
		if NetworkService.state == NetworkService.SessionState.FAILED or NetworkService.state == NetworkService.SessionState.RECONNECTING:
			_set_battle_failure("NETWORK_INTERRUPTED", tr("battle_load_error_network"), true)
			return false
		if not NetworkService.team_replay.is_empty():
			_set_battle_failure("TEAM_REPLAY_INVALID", tr("battle_load_error_replay"), true)
			return false
		if not _battle_request_is_active(request_id):
			return false
		await get_tree().create_timer(0.1).timeout
		wait_elapsed += 0.1
		if wait_elapsed >= TEAM_BATTLE_PREP_TIMEOUT_SEC:
			_set_battle_failure("TEAM_REPLAY_TIMEOUT", tr("battle_load_error_sync"), true)
			return false
	if NetworkService.team_active and not NetworkService.is_host:
		if not await _wait_for_team_match_state(GameState.round_index, request_id):
			return false
	return _store_team_battle_package(NetworkService.team_replay, request_id)

func _wait_for_team_match_state(completed_round: int, request_id: String) -> bool:
	var wait_elapsed := 0.0
	while not _has_team_match_state(completed_round):
		if NetworkService.state == NetworkService.SessionState.FAILED or NetworkService.state == NetworkService.SessionState.RECONNECTING:
			_set_battle_failure("NETWORK_INTERRUPTED", tr("battle_load_error_network"), true)
			return false
		if not _battle_request_is_active(request_id):
			return false
		await get_tree().create_timer(0.1).timeout
		wait_elapsed += 0.1
		if wait_elapsed >= TEAM_BATTLE_PREP_TIMEOUT_SEC:
			_set_battle_failure("TEAM_RESULT_TIMEOUT", tr("battle_load_error_sync"), true)
			return false
	return true

func _has_team_match_state(completed_round: int) -> bool:
	return not NetworkService.latest_match_state.is_empty() and int(NetworkService.latest_match_state.get("completed_round", -1)) == completed_round and int(NetworkService.latest_match_state.get("protocol", -1)) == NetworkConfig.NETWORK_PROTOCOL_VERSION

func _store_team_battle_package(replay: Dictionary, request_id: String) -> bool:
	if not _battle_request_is_active(request_id):
		return false
	if not BattleReplayUtil.valid_team_replay(replay):
		_set_battle_failure("TEAM_REPLAY_INVALID", tr("battle_load_error_replay"), true)
		return false
	NetworkService.team_replay = replay
	GameState.set_pending_battle_package({
		"mode": "team_replay",
		"round_index": GameState.round_index,
		"replay": replay,
	})
	return true


func _battle_request_is_active(request_id: String) -> bool:
	return is_inside_tree() and not request_id.is_empty() \
		and request_id == _battle_action_request_id \
		and AsyncActionController.is_current(request_id)


func _fail_current_battle_action() -> void:
	if _battle_failure_code.is_empty():
		_set_battle_failure("BATTLE_PREP_FAILED", tr("battle_load_error_sync"), true)
	AsyncActionController.fail(_battle_action_request_id, _battle_failure_code, _battle_failure_retryable)


func _on_async_action_state_changed(
	action: String,
	request_id: String,
	state: String,
	snapshot: Dictionary
) -> void:
	if action != BATTLE_ACTION or request_id != _battle_action_request_id:
		return
	match state:
		AsyncActionController.STATE_SUCCEEDED:
			if _start_battle_button != null:
				_start_battle_button.show_terminal(request_id, state, tr("battle_load_enter"))
		AsyncActionController.STATE_FAILED:
			_recover_battle_prepare(true, state, snapshot)
		AsyncActionController.STATE_TIMED_OUT:
			if _battle_failure_code.is_empty():
				_set_battle_failure("ACTION_TIMEOUT", tr("battle_load_error_sync"), true)
			_recover_battle_prepare(true, state, snapshot)
		AsyncActionController.STATE_CANCELLED:
			_recover_battle_prepare(false, state, snapshot)
	# 终态之后按钮回到非 pending，把「准备 / 未准备」的宝石红·青重新贴回去
	# （show_pending 前撤掉过，见上面那条注释）。
	_refresh_start_button_label()


func _recover_battle_prepare(show_failure: bool, state: String, snapshot: Dictionary) -> void:
	_cancel_battle_background_prefetch()
	GameState.clear_pending_battle_package()
	BattleAssetService.release_owner(BattleAssetService.OWNER_BATTLE)
	_loaded_battle_scene = null
	_battle_thread_requested = false
	_battle_thread_path = ""
	_battle_transition_running = false
	_battle_scene_handoff = false
	_battle_launch_emitted = false
	if _start_battle_button != null:
		_start_battle_button.show_terminal(_battle_action_request_id, state,
			tr("battle_load_failed") if show_failure else tr("ui_start_battle_btn"))
	if show_failure:
		var code := _battle_failure_code
		if code.is_empty():
			code = str(snapshot.get("error_code", "BATTLE_PREP_FAILED"))
		if _battle_loading_overlay != null and is_instance_valid(_battle_loading_overlay):
			_battle_loading_overlay.set_failed(code, _battle_failure_message, _battle_failure_retryable)
		elif GameState.team_mode:
			# 10.18 晚二：备战路径平时不开准备窗口，但失败不能没有出口 —— 这时才打开
			# 面板，且直接以失败态呈现（稳定错误码 + 重试/返回），不经过准备阶段。
			if _open_battle_loading_overlay(_battle_action_request_id, false):
				_battle_loading_overlay.set_failed(code, _battle_failure_message, _battle_failure_retryable)
	else:
		_close_battle_loading_overlay()
		if _start_battle_button != null:
			_start_battle_button.reset_idle(_battle_action_request_id)


func _on_battle_loading_cancel_requested(request_id: String) -> void:
	if request_id != _battle_action_request_id:
		return
	var overlay_state := _battle_loading_overlay.snapshot() if _battle_loading_overlay != null else {}
	if str(overlay_state.get("mode", "")) == BattleLoadingOverlayScript.MODE_FAILED:
		_close_battle_loading_overlay()
		AsyncActionController.reset(BATTLE_ACTION, request_id)
		if _start_battle_button != null:
			_start_battle_button.reset_idle(request_id)
		_battle_action_request_id = ""
		return
	if not AsyncActionController.cancel(request_id, "user_cancelled"):
		if _battle_loading_overlay != null and is_instance_valid(_battle_loading_overlay):
			_battle_loading_overlay.set_cancel_policy(false, tr("battle_load_cannot_cancel"))


func _on_battle_loading_retry_requested(request_id: String) -> void:
	if request_id != _battle_action_request_id:
		return
	_close_battle_loading_overlay()
	AsyncActionController.reset(BATTLE_ACTION, request_id)
	if _start_battle_button != null:
		_start_battle_button.reset_idle(request_id)
	_battle_action_request_id = ""
	_emit_battle_request_once.call_deferred()


# V2 P1-08：返回键落到备战页时，先关掉页面自己的面板再谈退出。
# 顺序与玩家的心智一致：最后打开的最先关。ModalStack 管的那几层（宝藏、佣兵、
# 重连提示）已经在 Main 里更早一步处理掉了，这里只管备战页自建的面板。
#
# 返回 true 表示「这一下被消费了」，Main 就不再往下走二次确认退出。
func handle_back_request() -> bool:
	# 10.18 晚二：备战提交后到进战斗前不再弹准备窗口，ModalStack 的输入遮罩随之消失。
	# 这段「已提交、不可反悔」的窗口期仍要挡住返回键，否则中途退出会让对局状态对不上。
	if _battle_transition_running and GameState.team_mode:
		return true
	if _shop != null and _shop.picker_open:
		_shop.close_picker()
		return true
	if _merc_picker_open:
		_close_merc_picker()
		return true
	if _team_mercs_open:
		_close_team_mercs_picker()
		return true
	return false
