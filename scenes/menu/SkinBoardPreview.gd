extends Control

# 棋盘皮肤预览：进到**真的摆放界面**看这张皮肤（2026-12-02 用户要的：「让玩家进入棋盘预览，
# 只有这些皮肤效果的按钮有功能，能看看效果」）。入口：皮肤祈愿弹窗里点皮肤图案。
#
# 摆的是真的 PrepScreen（做法同开发用的 scenes/debug/PrepSkinReview.gd），走观战那条只读路径
# （spectator_view）：不采集萝卜、不摇商店、不存档、不倒计时、不进战斗、不发网络请求。再加 skin_preview_id：
#   - 整块棋盘用这张皮肤（PrepSkin.view_id）：底图、河道、待命区、萝卜、商店按钮、商店卷轴、满场飘的、刷新键图案；
#   - 只有底部「商店」按钮和「刷新」能点（PrepScreen.PreviewInputShield）：开商店看卷轴背景，
#     点刷新看这张皮肤的刷新特效，演完本机换一批演示商品（PrepBoardController._preview_reroll_shop，不扣钱）。
#
# 🔴 GameState 是全局的。进来前整份拍快照、换成一块空棋盘的演示数据（12-02 用户：「不要摆棋子在上面」）；
#    退出（含整页被清掉）时原样放回去 —— 玩家正在打的那一局（断线重连、单机读档）不会被预览改掉。预览本身不写存档。
#
# 🔴 不能挂在祈愿弹窗 / 商城页**里面**：摆放界面的 3D 棋盘和满屏底图画在所有普通 2D 下面
#    （对局里摆放界面是唯一一页，所以没事）。挂在弹窗里，商城页和弹窗的 2D 会整片盖在 3D 上，
#    只剩摆放界面的按钮和字浮在祈愿弹窗上（12-02 用户实机截图就是这样）。所以：
#    挂到「底下那一页」（hidden_page）的旁边，预览期间把那一页藏起来，退出时再显示回去。
#
# 用法：new() → 设 skin_id、hidden_page → 加到 hidden_page 的父节点下（不是 hidden_page 里面）。
# 右上「退出预览」/ ESC 发 close_requested，宿主负责收（祈愿弹窗走 _dismiss_overlay）。
# 底下那一页被整个清掉（Main._clear 换页、真机返回键）时，预览跟着一起退出并还原 GameState。

signal close_requested

const PREP_SCENE_PATH := "res://scenes/prep/PrepScreen.tscn"
const Tokens := preload("res://ui/theme/GloryTokens.gd")
const Theming := preload("res://ui/theme/GloryTheme.gd")
const Kit := preload("res://ui/theme/ParchmentKit.gd")
const PrepSkin := preload("res://scenes/prep/PrepSkin.gd")
const SfxService := preload("res://ui/services/SfxService.gd")
const ACTION_BUTTON := preload("res://ui/components/GloryActionButton.tscn")

# 盖在摆放界面上面的那层（提示条、退出按钮、载入遮罩）。PrepScreen 里有 z_index 4000 的遮罩，
# 用 CanvasLayer 才压得住，也先拿到点击。
const BAR_LAYER := 20

var skin_id := ""
# 预览期间藏起来的那一页（祈愿弹窗所在的商城页；见文件头为什么要藏）。空 = 不藏。
var hidden_page: CanvasItem

var _prep: Control
var _snapshot: Dictionary = {}
var _restored := true
var _loading := false
var _layer: CanvasLayer
var _cover: Control
var _page_was_visible := true


func _ready() -> void:
	theme = Theming.get_theme()
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	if is_instance_valid(hidden_page):
		_page_was_visible = hidden_page.visible
		hidden_page.visible = false
		# 那一页被整个清掉（换页 / 返回键）：预览也退，_exit_tree 里还原 GameState
		hidden_page.tree_exiting.connect(_on_hidden_page_gone, CONNECT_ONE_SHOT)
	_snapshot = snapshot_game_state()
	_restored = false
	stage_demo_state()
	_build_layer()
	# 先让「正在进入棋盘预览」画出来一帧，再在主线程读摆放界面（场景大，读要一会儿）。
	# 不用 load_threaded_request：摆放界面的脚本 preload 了一大串特效图 / shader，放到后台线程编译会
	# 「Could not preload resource file」整页编不过（12-02 实测）。Main 打开摆放界面也是主线程读。
	_loading = true
	_load_after_first_frame.call_deferred()


func _load_after_first_frame() -> void:
	# 等两帧（不用 frame_post_draw：无界面跑门禁时它不发）
	await get_tree().process_frame
	await get_tree().process_frame
	if not is_inside_tree() or not _loading:
		return
	_loading = false
	var packed := load(PREP_SCENE_PATH) as PackedScene
	if packed == null:
		_close()
		return
	_spawn(packed)


func _spawn(packed: PackedScene) -> void:
	_prep = packed.instantiate() as Control
	_prep.set("spectator_view", true)
	_prep.set("skin_preview_id", skin_id)
	# 不分帧构建时 startup_ready 在 add_child 里就发完了，所以先接信号再进树（同 PrepSkinReview）。
	_prep.connect("startup_ready", _on_prep_ready, CONNECT_ONE_SHOT)
	add_child(_prep)
	move_child(_prep, 0)


func _on_prep_ready() -> void:
	if _cover == null or not is_instance_valid(_cover):
		return
	var tw := _cover.create_tween()
	tw.tween_property(_cover, "modulate:a", 0.0, Tokens.motion(0.25))
	tw.tween_callback(_cover.hide)


func _exit_tree() -> void:
	# 子节点（摆放界面）先退：它的 _exit_tree 会把 PrepSkin.view_id 清回空。然后放回 GameState。
	restore_game_state()
	if is_instance_valid(hidden_page) and not hidden_page.is_queued_for_deletion():
		hidden_page.visible = _page_was_visible
		if hidden_page.tree_exiting.is_connected(_on_hidden_page_gone):
			hidden_page.tree_exiting.disconnect(_on_hidden_page_gone)


func _on_hidden_page_gone() -> void:
	hidden_page = null
	if not is_queued_for_deletion():
		queue_free()


# --- 上层：提示条 / 退出 / 载入遮罩 ------------------------------------------------

func _build_layer() -> void:
	_layer = CanvasLayer.new()
	_layer.layer = BAR_LAYER
	add_child(_layer)

	_cover = ColorRect.new()
	_cover.name = "LoadingCover"
	(_cover as ColorRect).color = Color(0.03, 0.03, 0.05, 1.0)
	_cover.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_cover.mouse_filter = Control.MOUSE_FILTER_STOP
	_layer.add_child(_cover)
	var loading := Label.new()
	loading.text = _t("正在进入棋盘预览…", "Entering board preview…")
	loading.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	loading.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	loading.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	loading.add_theme_font_size_override("font_size", Tokens.FONT_TITLE)
	loading.mouse_filter = Control.MOUSE_FILTER_IGNORE
	Kit.on_backdrop(loading)
	_cover.add_child(loading)

	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 12)
	_layer.add_child(margin)
	SafeArea.track(margin)
	var top := HBoxContainer.new()
	top.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	top.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top.add_theme_constant_override("separation", Tokens.GAP_M)
	margin.add_child(top)
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top.add_child(spacer)
	# 提示条盖在顶部正中「开始战斗」那块上（那颗按钮在预览里本来就点不动）
	var hint := PanelContainer.new()
	hint.name = "PreviewHint"
	hint.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hint.add_theme_stylebox_override("panel", Kit.box("slot", Vector4(22, 10, 22, 12)))
	top.add_child(hint)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 2)
	col.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hint.add_child(col)
	var title := Label.new()
	title.text = _t("棋盘预览 · %s棋盘", "Board preview · %s") % PrepSkin.display_name(skin_id)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", Tokens.FONT_BUTTON)
	title.add_theme_color_override("font_color", Kit.INK)
	col.add_child(title)
	var sub := Label.new()
	sub.text = _t("点底部「商店」看商店卷轴，开商店后点「刷新」看刷新特效",
		"Tap Shop to see the shop scroll, then Refresh to see the refresh effect")
	sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	sub.add_theme_font_size_override("font_size", Tokens.FONT_CAPTION)
	sub.add_theme_color_override("font_color", Kit.INK_SOFT)
	col.add_child(sub)
	var right := Control.new()
	right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top.add_child(right)
	var exit: Button = ACTION_BUTTON.instantiate()
	exit.name = "ExitPreview"
	exit.text = _t("退出预览", "Exit preview")
	# 金色实底牌子：盖在摆放界面右上角那排按钮（战力推荐 / 上一局统计 / 设定，预览里都点不动）上面，要一眼看得出
	Kit.style_plate(exit, true)
	exit.custom_minimum_size = Vector2(180, 56)
	exit.add_theme_font_size_override("font_size", 22)
	exit.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	exit.pressed.connect(_close)
	right.add_child(exit)
	exit.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	exit.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	# 载入遮罩要盖住提示条：遮罩后加，排在上面
	_layer.move_child(_cover, _layer.get_child_count() - 1)


# --- GameState 快照 / 演示数据 -----------------------------------------------------

# GameState 的全部脚本变量，数组 / 字典深拷贝。用属性表而不是手抄字段名：GameState 以后加字段也跟着拍。
static func snapshot_game_state() -> Dictionary:
	var out := {}
	for prop in GameState.get_property_list():
		if int(prop.get("usage", 0)) & PROPERTY_USAGE_SCRIPT_VARIABLE == 0:
			continue
		var key := str(prop.get("name", ""))
		var value: Variant = GameState.get(key)
		if value is Array or value is Dictionary:
			value = value.duplicate(true)
		out[key] = value
	return out


func restore_game_state() -> void:
	if _restored:
		return
	_restored = true
	for key in _snapshot:
		GameState.set(key, _snapshot[key])
	# 金币从演示的 48 跳回原数：对齐代币音的基线，别响一声「扣除 / 获得」（同 GameState.reset_run 最后那行）
	SfxService.resync_currency_baseline()


# 一块空棋盘：第 3 回合（下一轮打怪，不弹 PVP 预警），金币 48、萝卜 12，棋盘和待命区都不摆棋子
# （12-02 用户：「不要摆棋子在上面」—— 看的是皮肤，棋子挡视线）。商店的货由摆放界面进来时本机摇。
static func stage_demo_state() -> void:
	GameState.reset_run()
	GameState.round_index = 3
	GameState.last_harvest_round = 3
	GameState.gold = 48
	GameState.carrots = 12


# --- 关闭 / 小工具 ----------------------------------------------------------------

func _close() -> void:
	close_requested.emit()


func _unhandled_key_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
		_close()
		get_viewport().set_input_as_handled()


func _t(zh: String, en: String) -> String:
	return en if LocaleManager.get_locale().begins_with("en") else zh
