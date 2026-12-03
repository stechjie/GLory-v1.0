extends Control

# 赛季通行证（docs/赛季通行证设计.md）。入口：主菜单右上角「通行证」—— 只在这季有通行证时出现。
#
# 上面一条：等级、经验条、赛季剩余时间、当前档位（免费 / VIP / 豪华）、开通 VIP、一键领取。
# 中间横向滚动的奖励轨：每一列是一级，上格免费、下格 VIP。能领的格子有「领取」键。
# 下面一条：满级宝箱（满 100 级后每多一级经验一个）。
#
# 数据全从服务器来（GET /v1/me/season-pass），客户端不算等级、不判能不能领 —— 只照着画。
# 领奖回执里带着领完之后的整份状态，直接重画；回执丢了（断网）就重新拉一次，不猜。
#
# 第 1 步（2026-11-30）VIP 还不能买：「开通 VIP」灰着，点了说「即将开放」。
#
# 第 2 步（2026-12-01）加了「奖励 | 任务」两个页签。任务页分每日 / 每周 / 赛季三块，
# 数据来自 GET /v1/me/season-pass/tasks，第一次切到任务页才拉。做完自动加经验，没有领取键；
# 每日任务有「换一个」（每天一次、只能换没开始做的，服务器说了算：can_reroll）。
#
# 第 3、4 步（2026-12-01）：
#   「开通 VIP」/「升级豪华」打开钻石宝库的通行证模式（DiamondStoreDialog pass_mode），真钱付款那一整套照用。
#   服务器说不卖（vip_for_sale = false）时灰着，原因按 vip_sale 说：soon「即将开放」/ closed「最后两天停售」。
#   「买等级」：用钻石买，弹一个小窗选几级。能买几级、每级多少钻都是服务器给的（level_buy）。
#
# 皮肤（2026-12-03）：每季可以有自己的一套图（ui/theme/PassSkin.gd），第 1 季是海底。
# 框、按钮、页签、标题、进度条、背景都经 _box / _title / _style_button 这几个口子拿；
# 这季没配皮肤、或者图不在（素材包没下全）就是原来的羊皮纸。季不一样了整页重搭（_set_skin）。

signal back_requested

const Tokens := preload("res://ui/theme/GloryTokens.gd")
const Theming := preload("res://ui/theme/GloryTheme.gd")
const SfxService := preload("res://ui/services/SfxService.gd")
# 新按钮一律实例化组件，不写 Button.new()：procedural_ui_ratchet 按文件只许降。
const ACTION_BUTTON := preload("res://ui/components/GloryActionButton.tscn")
const Kit := preload("res://ui/theme/ParchmentKit.gd")
const UiJuice := preload("res://ui/theme/UiJuice.gd")
const Currency := preload("res://scripts/account/Currency.gd")
const TouchScrollContainer := preload("res://ui/components/TouchScrollContainer.gd")
const DisabledReason := preload("res://ui/components/GloryDisabledReason.gd")
const TrialCardKit := preload("res://ui/components/TrialCardKit.gd")
const StickerCatalog := preload("res://scripts/multiplayer/StickerCatalog.gd")
const AvatarCatalog := preload("res://scripts/account/AvatarCatalog.gd")
const PetPreview := preload("res://scripts/pets/PetPreview.gd")
const PrepSkin := preload("res://scenes/prep/PrepSkin.gd")
const PassSkin := preload("res://ui/theme/PassSkin.gd")
const STORE_SCENE_PATH := "res://scenes/menu/DiamondStoreDialog.tscn"

const COLUMN_WIDTH := 152.0
# 格子最高 / 最矮。实际多高按屏幕剩下的高度算（_fit_cell_height）：免费、VIP 两排必须都看得见。
# 12.01：原来写死 218，1600×720（20:9 手机的逻辑尺寸）上奖励轨要 588 高、只剩 396，VIP 那排被挤出屏幕。
# 最矮 136 = 格子内边距 20 + 最小图标 48 + 一行说明 + 「领取」键 40 + 间距，再矮就装不下了。
const CELL_HEIGHT := 218.0
const MIN_CELL_HEIGHT := 136.0
# 表头高度要装得下当前等级那块金色小牌（Kit.gold_badge），否则那一列会比别的列低一截。
const HEAD_HEIGHT := 48.0
const ROW_LABEL_WIDTH := 96.0
const ICON_BOX := Vector2(84, 84)      # 格子最高时的图标
const MIN_ICON_SIDE := 48.0            # 格子最矮时的图标
# 奖励轨面板的内边距（左、上、右、下）。算格子高度要减掉上下两条。
const TRACK_PAD := Vector4(56, 46, 56, 42)
const CLAIM_BUTTON := Vector2(108, 40)
const HEADER_BUTTON_WIDTH := 180.0
const TRACK_SEPARATION := 10
const TIER_FREE := 0
const TIER_VIP := 1
const TIER_DELUXE := 2
const VIP_TINT := Color(1.0, 0.90, 0.66)
# 锁住的格子只压暗一点：太暗了「Lv 14 解锁」那行字就看不清了（2026-11-30 截图看过）。
const LOCKED_TINT := Color(0.82, 0.80, 0.76)
const REACHED_COLOR := Color("8a4b08")
const PENDING_COLOR := Color(0.42, 0.36, 0.28)
const DONE_COLOR := Color(0.24, 0.48, 0.18)
const TAB_REWARDS := "rewards"
const TAB_TASKS := "tasks"
const TASK_BAR_WIDTH := 340.0
const TASK_SIDE_WIDTH := 150.0
# 海洋皮肤下的按钮 / 进度条尺寸（框画到按钮外面的贝壳、珍珠不算在内）。
# 一键领取用长款金键（两头珊瑚贝壳、正中贝壳都不拉伸，至少要 ~240 宽）。
const OCEAN_CLAIM_ALL := Vector2(260, 48)
const OCEAN_CLAIM := Vector2(120, 40)
const OCEAN_XP_BAR := 40.0
const OCEAN_TASK_BAR := 20.0
# 买等级小窗按住 +/- 连跳：按住 HOLD_DELAY 秒后开始，间隔从 HOLD_INTERVAL_START 一路缩到
# HOLD_INTERVAL_MIN；按满 HOLD_FAST_AFTER 秒后每跳 5 级、HOLD_FASTER_AFTER 秒后每跳 10 级。
const HOLD_DELAY := 0.4
const HOLD_INTERVAL_START := 0.18
const HOLD_INTERVAL_MIN := 0.05
const HOLD_FAST_AFTER := 2.0
const HOLD_FASTER_AFTER := 3.5

var _state: Dictionary = {}
var _tasks: Dictionary = {}
var _tab := TAB_REWARDS
# 当前皮肤（PassSkin.OCEAN / 空串 = 羊皮纸）。
var _skin := PassSkin.PARCHMENT
var _busy := false
var _tasks_loading := false
var _tab_buttons: Dictionary = {}
var _tab_row: HBoxContainer
var _task_panel: PanelContainer
var _task_list: VBoxContainer
var _buy_levels_button: Button
# 买等级小窗（_open_buy_levels）。开着时这几个非空。
var _buy_panel: Control = null
var _buy_center: CenterContainer = null
var _buy_count := 1
var _buy_count_edit: LineEdit
# 按住 +/-：先走一格，停 HOLD_DELAY 后开始连跳，越按越快（_tick_buy_hold）。
var _hold_step := 0          # 按住的是哪个键：+1 / -1，0 = 没按
var _hold_elapsed := 0.0     # 已经按了多久
var _hold_next := 0.0        # 下一次跳的时刻
var _hold_repeated := false  # 这次按压在按下时已经加过：松手时那次 pressed 不再多加一格
var _buy_cost_label: Label
var _buy_target_label: Label
var _store: Control = null

var _root: VBoxContainer
var _cell_height := CELL_HEIGHT
var _row_label_panels: Array[Control] = []
var _title_slot: CenterContainer
var _claim_all_button: Button
var _info_panel: PanelContainer
var _level_label: Label
var _progress: ProgressBar
var _xp_label: Label
var _time_label: Label
var _tier_label: Label
var _vip_button: Button
var _notice_label: Label
var _track_panel: PanelContainer
var _scroll: ScrollContainer
var _track: HBoxContainer
var _overflow_row: HBoxContainer
var _overflow_label: Label
var _overflow_button: Button
var _empty_label: Label


func _ready() -> void:
	theme = Kit.theme()
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	# 先按上次看到的赛季换皮（主菜单拉通行证状态时记下的），数据回来前不会先闪一下羊皮纸。
	var season := PassSkin.last_season
	if has_meta("ui_capture_fixture"):
		season = int((get_meta("ui_capture_fixture") as Dictionary).get("season", 0))
	_skin = PassSkin.for_season(season)
	_build()
	resized.connect(_refit_track)
	# 只在按住买等级的 +/- 时开（_start_buy_hold）。
	set_process(false)
	# 截图 / 门禁用：塞一份假数据就不连网（同 SevenDayLoginPanel 的 ui_capture_fixture）。
	if has_meta("ui_capture_fixture"):
		if has_meta("ui_capture_tasks_fixture"):
			_tasks = get_meta("ui_capture_tasks_fixture") as Dictionary
		if has_meta("ui_capture_tab"):
			_tab = str(get_meta("ui_capture_tab"))
		apply_state(get_meta("ui_capture_fixture") as Dictionary)
		return
	_render()
	_load()


func state() -> Dictionary:
	return _state


func apply_state(body: Dictionary) -> void:
	_state = body
	if bool(body.get("active", false)):
		var season := int(body.get("season", 0))
		PassSkin.remember(season)
		_set_skin(PassSkin.for_season(season))
	_render()


func skin() -> String:
	return _skin


# 换皮：框和按钮都是 _build 时定的，整页重搭一遍。买等级小窗、钻石宝库开着时不换（等下次拉状态）。
func _set_skin(next: String) -> void:
	if next == _skin or _buy_panel != null or pass_store() != null:
		return
	_skin = next
	if _root == null:
		return
	for child in get_children():
		remove_child(child)
		child.queue_free()
	_tab_buttons.clear()
	_row_label_panels.clear()
	_build()


func tasks_state() -> Dictionary:
	return _tasks


func apply_tasks(body: Dictionary) -> void:
	_tasks = body
	_render()


func current_tab() -> String:
	return _tab


func select_tab(tab_id: String) -> void:
	if tab_id != TAB_REWARDS and tab_id != TAB_TASKS:
		return
	_tab = tab_id
	_set_notice("", false)
	_render()
	# 任务第一次切过来才拉；截图 / 门禁塞了假数据的不连网。
	if _tab == TAB_TASKS and _tasks.is_empty() and not has_meta("ui_capture_fixture"):
		_load_tasks()


# --- 骨架 ---------------------------------------------------------------------

func _build() -> void:
	if _ocean():
		PassSkin.backdrop(self)
	else:
		Kit.backdrop(self, "news_square")

	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, Tokens.PAD)
	add_child(margin)
	# 灵动岛 / 圆角那几条让出来；背景照样铺满（ui/services/SafeArea.gd）。
	SafeArea.track(margin)

	var root := VBoxContainer.new()
	root.add_theme_constant_override("separation", Tokens.GAP_M)
	margin.add_child(root)
	_root = root
	var header := _header()
	root.add_child(header)

	_info_panel = PanelContainer.new()
	_info_panel.name = "Info"
	# 上下多留一点：卡片上下沿有花边，内容贴太近会压上去。
	_info_panel.add_theme_stylebox_override("panel", _box("info", "card", Vector4(44, 30, 44, 28)))
	root.add_child(_info_panel)
	_info_panel.add_child(_info_row())

	_notice_label = Label.new()
	_notice_label.name = "Notice"
	_notice_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_notice_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_notice_label.add_theme_font_size_override("font_size", Tokens.FONT_BODY)
	Kit.on_backdrop(_notice_label)
	_notice_label.visible = false
	root.add_child(_notice_label)

	_track_panel = PanelContainer.new()
	_track_panel.name = "TrackPanel"
	_track_panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_track_panel.add_theme_stylebox_override("panel", _box("track", "panel", TRACK_PAD))
	root.add_child(_track_panel)
	var track_row := HBoxContainer.new()
	track_row.add_theme_constant_override("separation", TRACK_SEPARATION)
	# 面板比两行格子高时，格子在面板里上下居中，不要全挤在上面、底下空一大块。
	track_row.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_track_panel.add_child(track_row)
	track_row.add_child(_row_labels())
	_scroll = TouchScrollContainer.new()
	_scroll.name = "TrackScroll"
	_scroll.drag_horizontal = true
	_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	track_row.add_child(_scroll)
	_track = HBoxContainer.new()
	_track.name = "Track"
	_track.add_theme_constant_override("separation", TRACK_SEPARATION)
	_scroll.add_child(_track)

	# 任务页：竖着滚的一列（每日 / 每周 / 赛季三块）。和奖励轨同一个位置，按页签二选一。
	_task_panel = PanelContainer.new()
	_task_panel.name = "TaskPanel"
	_task_panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	# 上下左右留够：面板四角有花边，标题贴太近会压在花边上（2026-12-01 截图看过）。
	_task_panel.add_theme_stylebox_override("panel", _box("tasks", "panel", Vector4(64, 54, 60, 44)))
	_task_panel.visible = false
	root.add_child(_task_panel)
	var task_scroll := TouchScrollContainer.new()
	task_scroll.name = "TaskScroll"
	task_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	task_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_task_panel.add_child(task_scroll)
	# 右边让出滚动条的宽度，不然最右那列（已完成 / 换一个）被滚动条压住。
	var task_margin := MarginContainer.new()
	task_margin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	task_margin.add_theme_constant_override("margin_right", 18)
	task_scroll.add_child(task_margin)
	_task_list = VBoxContainer.new()
	_task_list.name = "TaskList"
	_task_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_task_list.add_theme_constant_override("separation", Tokens.GAP_S)
	task_margin.add_child(_task_list)

	_empty_label = _label("Empty", Tokens.FONT_BODY, PENDING_COLOR)
	_empty_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_empty_label.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_empty_label.visible = false
	if _ocean():
		# 海底背景是亮蓝色，灰棕字看不清：改成压在背景上的浅色描边字。
		Kit.on_backdrop(_empty_label)
	root.add_child(_empty_label)

	_overflow_row = HBoxContainer.new()
	_overflow_row.name = "Overflow"
	_overflow_row.alignment = BoxContainer.ALIGNMENT_CENTER
	_overflow_row.add_theme_constant_override("separation", Tokens.GAP_M)
	root.add_child(_overflow_row)
	_overflow_label = _label("OverflowText", Tokens.FONT_BODY, Kit.INK)
	Kit.on_backdrop(_overflow_label)
	_overflow_row.add_child(_overflow_label)
	_overflow_button = _button("OverflowClaim", _t("领取满级宝箱", "Claim chests"), Theming.VARIATION_PRIMARY)
	_style_button(_overflow_button, "primary", Vector2(200, Tokens.TOUCH_MIN))
	_overflow_button.pressed.connect(func() -> void: _claim({"overflow": true}))
	_overflow_row.add_child(_overflow_button)
	_overflow_row.visible = false

	UiJuice.pop_in([header, _info_panel, _track_panel], 0.0, 0.07, 0.9)


func _header() -> Control:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", Tokens.GAP_M)
	# 左：返回 +「奖励 | 任务」页签；中：缎带标题；右：一键领取。
	# 12.01：页签原来单独占一行（50 高 + 间距 16），1600×720 的手机上和别的几块加起来
	# 把奖励轨的 VIP 那排挤出屏幕，挪到标题这一行。左右两组一样宽，标题落在正中。
	var left := HBoxContainer.new()
	left.name = "HeaderLeft"
	left.add_theme_constant_override("separation", Tokens.GAP_M)
	row.add_child(left)
	var back := Kit.back_button(func() -> void: back_requested.emit())
	left.add_child(back)
	_tab_row = _tab_bar()
	_tab_row.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	left.add_child(_tab_row)
	_title_slot = CenterContainer.new()
	_title_slot.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title_slot.add_child(_title(_t("赛季通行证", "Season Pass"), 72.0, 28))
	row.add_child(_title_slot)
	var right := HBoxContainer.new()
	right.name = "HeaderRight"
	right.alignment = BoxContainer.ALIGNMENT_END
	row.add_child(right)
	_claim_all_button = _button("ClaimAll", _t("一键领取", "Claim all"), Theming.VARIATION_PRIMARY)
	_claim_all_button.custom_minimum_size = Vector2(HEADER_BUTTON_WIDTH, Tokens.TOUCH_MIN)
	_style_button(_claim_all_button, "primary_long", OCEAN_CLAIM_ALL)
	_claim_all_button.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_claim_all_button.pressed.connect(func() -> void: _claim({}))
	right.add_child(_claim_all_button)
	# 进了场景树、主题字体生效以后再量两边多宽（不在树里时按钮按默认字体量，会量错）。
	var balance := func() -> void:
		var side := maxf(left.get_combined_minimum_size().x, right.get_combined_minimum_size().x)
		left.custom_minimum_size.x = side
		right.custom_minimum_size.x = side
	row.ready.connect(balance.call_deferred)
	return row


func _info_row() -> Control:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", Tokens.GAP_M * 2)
	_level_label = _label("Level", Tokens.FONT_TITLE, Kit.INK)
	_level_label.custom_minimum_size = Vector2(180, 0)
	row.add_child(_level_label)

	# 经验数字写在经验条正中，不另占一行：两行叠起来会把条顶到卡片花边上（2026-12-01 用户截图指出）。
	_progress = ProgressBar.new()
	_progress.name = "XpBar"
	_progress.custom_minimum_size = Vector2(0, 32)
	_progress.show_percentage = false
	if _ocean():
		PassSkin.style_progress(_progress, OCEAN_XP_BAR)
	_progress.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_progress.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(_progress)
	_xp_label = _label("Xp", Tokens.FONT_CAPTION, Kit.INK)
	_xp_label.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_xp_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_xp_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_xp_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	# 一半压在橙色进度上、一半压在空槽上：描一圈浅色边，两边都看得清。
	_xp_label.add_theme_color_override("font_outline_color", Color(1.0, 0.96, 0.86, 0.9))
	_xp_label.add_theme_constant_override("outline_size", 4)
	_progress.add_child(_xp_label)

	# 右边只写剩余时间（用户 2026-12-01 定：不写「免费版」）。VIP / 豪华在时间前面加档位，同一行。
	# Tier 这个节点留着（不显示）：门禁和截图工具按名字找它。
	var side := VBoxContainer.new()
	side.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_child(side)
	_tier_label = _label("Tier", Tokens.FONT_BODY, REACHED_COLOR)
	_tier_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	side.add_child(_tier_label)
	_time_label = _label("Time", Tokens.FONT_BODY, PENDING_COLOR)
	_time_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	side.add_child(_time_label)

	# 两个键左右并排：上下叠的话信息卡被撑高，键压在卡片花边上（2026-12-01 截图看过）。
	var buttons := HBoxContainer.new()
	buttons.alignment = BoxContainer.ALIGNMENT_CENTER
	buttons.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	buttons.add_theme_constant_override("separation", Tokens.GAP_S)
	row.add_child(buttons)
	_vip_button = _button("BuyVip", _t("开通 VIP", "Get VIP"), Theming.VARIATION_PRIMARY)
	_vip_button.custom_minimum_size = Vector2(HEADER_BUTTON_WIDTH, Tokens.TOUCH_MIN)
	_style_button(_vip_button, "primary_fancy", Vector2(HEADER_BUTTON_WIDTH, Tokens.TOUCH_MIN))
	_vip_button.pressed.connect(open_pass_store)
	buttons.add_child(_vip_button)
	_buy_levels_button = _button("BuyLevels", _t("买等级", "Buy levels"), "")
	_buy_levels_button.custom_minimum_size = Vector2(150, Tokens.TOUCH_MIN)
	_style_button(_buy_levels_button, "plain", Vector2(150, Tokens.TOUCH_MIN))
	_buy_levels_button.pressed.connect(open_buy_levels)
	buttons.add_child(_buy_levels_button)
	return row


func _tab_bar() -> HBoxContainer:
	var row := HBoxContainer.new()
	row.name = "PassTabs"
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_theme_constant_override("separation", Tokens.GAP_M)
	for spec in [[TAB_REWARDS, _t("奖励", "Rewards")], [TAB_TASKS, _t("任务", "Tasks")]]:
		var tab_id := str(spec[0])
		var button: Button = ACTION_BUTTON.instantiate()
		button.name = "Tab_%s" % tab_id
		button.text = str(spec[1])
		if _ocean():
			PassSkin.style_tab(button, 50.0, 20)
		else:
			Kit.style_tab(button, 50.0, 20)
		button.pressed.connect(func() -> void: select_tab(tab_id))
		row.add_child(button)
		_tab_buttons[tab_id] = button
	return row


# 奖励轨左边固定的两格：「免费」「VIP」。高度和轨道里每一列对齐（同样的表头高 + 同样的格高）。
func _row_labels() -> Control:
	var col := VBoxContainer.new()
	col.name = "RowLabels"
	col.custom_minimum_size = Vector2(ROW_LABEL_WIDTH, 0)
	col.add_theme_constant_override("separation", Tokens.GAP_S)
	var head := Control.new()
	head.custom_minimum_size = Vector2(0, HEAD_HEIGHT)
	col.add_child(head)
	for spec in [["free", _t("免费", "Free"), Color.WHITE], ["vip", "VIP", VIP_TINT]]:
		var panel := PanelContainer.new()
		panel.custom_minimum_size = Vector2(ROW_LABEL_WIDTH, _cell_height)
		_row_label_panels.append(panel)
		panel.add_theme_stylebox_override("panel", _box("label_" + str(spec[0]), "slot", Vector4(8, 8, 8, 8), spec[2]))
		var text := _label("Row_" + str(spec[0]), Tokens.FONT_BODY, Kit.INK)
		text.text = str(spec[1])
		text.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		text.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		panel.add_child(text)
		col.add_child(panel)
	return col


# --- 数据 ---------------------------------------------------------------------

func _load() -> void:
	var result: Dictionary = await AccountManager.fetch_season_pass()
	if not is_inside_tree():
		return
	var code := int(result.get("code", 0))
	if code / 100 != 2:
		var message := str(result.get("error", "")) if code != 0 else ""
		_set_notice(message if not message.is_empty() else _t("通行证加载失败，请稍后再试", "Could not load the pass, try again later"), true)
		return
	_set_notice("", false)
	apply_state(result.get("body", {}) as Dictionary)
	_scroll_to_current.call_deferred()


func _claim(payload: Dictionary) -> void:
	if _busy:
		return
	_busy = true
	_render()
	var result: Dictionary = await AccountManager.claim_season_pass(payload)
	_busy = false
	if not is_inside_tree():
		return
	var code := int(result.get("code", 0))
	if code / 100 != 2:
		# 回执可能丢了但服务器已经记账：先重拉状态，别让玩家对着旧画面再点一次。
		var message := str(result.get("error", "")) if code != 0 else _t("网络不好，领取结果以刷新后为准", "Network problem; refreshing")
		await _load()
		_set_notice(message if not message.is_empty() else _t("领取失败", "Claim failed"), true)
		return
	var body: Dictionary = result.get("body", {})
	SfxService.play(SfxService.CUE_UI_CURRENCY_GAIN)
	var granted: Array = body.get("granted", [])
	var parts: Array[String] = []
	for reward in granted:
		if reward is Dictionary:
			parts.append(reward_caption(reward as Dictionary))
			# 到手的宠物要进出战宠物的缓存（同 MailService._after_claim），不然备战页看不到。
			if str((reward as Dictionary).get("kind", "")) == "pet":
				PlayerProfile.refresh_pets()
	_set_notice(_t("已领取：", "Claimed: ") + _t("、", ", ").join(parts), false)
	apply_state(body.get("state", {}) as Dictionary)


# --- 画 -----------------------------------------------------------------------

func _render() -> void:
	var active := bool(_state.get("active", false))
	var on_tasks := _tab == TAB_TASKS
	_info_panel.visible = active
	_tab_row.visible = active
	for tab_id in _tab_buttons:
		(_tab_buttons[tab_id] as Button).set_pressed_no_signal(str(tab_id) == _tab)
	_track_panel.visible = active and not on_tasks
	_task_panel.visible = active and on_tasks
	_claim_all_button.visible = active
	_empty_label.visible = not active
	_overflow_row.visible = false
	if not active:
		# 还没拉到（_state 为空）时显示「加载中」；拉到了但这季没通行证时说清楚。
		_empty_label.text = _t("加载中…", "Loading…") if _state.is_empty() \
			else _t("本赛季没有通行证", "No season pass this season")
		return

	var season := int(_state.get("season", 0))
	var title := str(_state.get("title_en" if _english() else "title_zh", ""))
	if title.is_empty():
		title = _t("第 %d 赛季" % season, "Season %d" % season)
	for child in _title_slot.get_children():
		child.queue_free()
	_title_slot.add_child(_title(_t("%s 通行证" % title, "%s Pass" % title), 72.0, 28))

	var level := int(_state.get("level", 1))
	var max_level := int(_state.get("max_level", 100))
	var per := maxi(1, int(_state.get("xp_per_level", 1)))
	var progress := int(_state.get("level_progress", 0))
	_level_label.text = "Lv %d / %d" % [level, max_level]
	_progress.max_value = per
	_progress.value = clampi(progress, 0, per)
	if level >= max_level:
		_xp_label.text = _t("已满级 · 下一个满级宝箱 %d / %d 经验", "Max level · next chest %d / %d XP") % [progress, per]
	else:
		_xp_label.text = _t("%d / %d 经验", "%d / %d XP") % [progress, per]
	var tier := int(_state.get("tier", TIER_FREE))
	# 只占一行：免费只写剩余时间；VIP / 豪华写「VIP · 剩余 …」。两行的话会顶到卡片花边上。
	var left := time_left_text(int(_state.get("ends_in_sec", 0)))
	_time_label.text = left if tier == TIER_FREE else "%s · %s" % [tier_name(tier), left]
	_tier_label.text = tier_name(tier)
	_tier_label.visible = false

	# 没 VIP：「开通 VIP」；VIP：「升级豪华」；豪华：不显示。不卖时灰着、点了说原因（GloryDisabledReason）。
	_vip_button.visible = tier < TIER_DELUXE
	_vip_button.text = _t("升级豪华", "Upgrade") if tier == TIER_VIP else _t("开通 VIP", "Get VIP")
	var for_sale := bool(_state.get("vip_for_sale", false))
	_vip_button.disabled = _busy or not for_sale
	if for_sale:
		DisabledReason.clear(_vip_button)
	else:
		DisabledReason.attach(_vip_button, sale_reason(str(_state.get("vip_sale", "soon"))))

	var buy: Dictionary = _state.get("level_buy", {})
	var room := int(buy.get("left", 0))
	_buy_levels_button.disabled = _busy or room <= 0
	if room > 0:
		DisabledReason.clear(_buy_levels_button)
	else:
		DisabledReason.attach(_buy_levels_button, _t("已经满级了", "Already at max level") if level >= max_level
			else _t("本赛季最多买 %d 级，已经买满了", "You bought the most levels allowed this season (%d)")
				% int(buy.get("cap", 0)))

	var overflow: Dictionary = _state.get("overflow", {})
	var boxes := int(overflow.get("available", 0))
	var claimable := int(_state.get("claimable", 0))
	_claim_all_button.disabled = _busy or (claimable <= 0 and boxes <= 0)
	if _claim_all_button.disabled and not _busy:
		DisabledReason.attach(_claim_all_button, _t("没有可以领取的奖励", "Nothing to claim"))
	else:
		DisabledReason.clear(_claim_all_button)

	_overflow_row.visible = not on_tasks and (level >= max_level or int(overflow.get("earned", 0)) > 0)
	var chest_parts: Array[String] = []
	for reward in overflow.get("rewards", []):
		if reward is Dictionary:
			chest_parts.append(reward_caption(reward as Dictionary))
	_overflow_label.text = _t("满级宝箱（%s）：可领 %d 个", "Max-level chest (%s): %d ready") % [
		_t("、", ", ").join(chest_parts), boxes]
	_overflow_button.disabled = _busy or boxes <= 0

	_render_track(level, tier)
	_render_tasks()


func _render_track(level: int, tier: int) -> void:
	_cell_height = _fit_cell_height()
	for panel in _row_label_panels:
		panel.custom_minimum_size.y = _cell_height
	for child in _track.get_children():
		child.queue_free()
	var claimed: Dictionary = _state.get("claimed", {})
	var claimed_free := _int_set(claimed.get("free", []))
	var claimed_vip := _int_set(claimed.get("vip", []))
	for raw in _state.get("levels", []):
		if not raw is Dictionary:
			continue
		var entry := raw as Dictionary
		var lv := int(entry.get("level", 0))
		var col := VBoxContainer.new()
		col.name = "Level_%d" % lv
		col.custom_minimum_size = Vector2(COLUMN_WIDTH, 0)
		col.add_theme_constant_override("separation", Tokens.GAP_S)
		if lv == level:
			# 当前等级那一列：表头换成金色小牌，一眼找得到自己在哪。
			var current := CenterContainer.new()
			current.name = "Head"
			current.custom_minimum_size = Vector2(0, HEAD_HEIGHT)
			current.add_child(PassSkin.badge("Lv %d" % lv, Tokens.FONT_BODY) if _ocean()
				else Kit.gold_badge("Lv %d" % lv, Tokens.FONT_BODY))
			col.add_child(current)
		else:
			var head := _label("Head", Tokens.FONT_BODY, REACHED_COLOR if lv <= level else PENDING_COLOR)
			head.text = "Lv %d" % lv
			head.custom_minimum_size = Vector2(0, HEAD_HEIGHT)
			head.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			head.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
			col.add_child(head)
		col.add_child(_cell(lv, "free", entry.get("free", []), level, tier, claimed_free.has(lv)))
		col.add_child(_cell(lv, "vip", entry.get("vip", []), level, tier, claimed_vip.has(lv)))
		_track.add_child(col)


func _cell(lv: int, track: String, rewards: Array, level: int, tier: int, is_claimed: bool) -> Control:
	var vip := track == "vip"
	var reached := lv <= level
	var unlocked := reached and (not vip or tier >= TIER_VIP)
	var panel := PanelContainer.new()
	panel.name = "%s_%d" % [track.capitalize(), lv]
	panel.custom_minimum_size = Vector2(COLUMN_WIDTH, _cell_height)
	var tint := VIP_TINT if vip else Color.WHITE
	panel.add_theme_stylebox_override("panel", _box("cell_" + track, "slot", Vector4(10, 10, 10, 10), tint))
	var box := VBoxContainer.new()
	box.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_theme_constant_override("separation", 4)
	panel.add_child(box)
	if rewards.is_empty():
		var none := _label("None", Tokens.FONT_CAPTION, PENDING_COLOR)
		none.text = "—"
		none.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		box.add_child(none)
		return panel

	var icons := HBoxContainer.new()
	icons.alignment = BoxContainer.ALIGNMENT_CENTER
	icons.add_theme_constant_override("separation", 4)
	box.add_child(icons)
	var shown := mini(rewards.size(), 2)
	var icon_box := _icon_box() if shown == 1 else _icon_box() * 0.72
	for i in shown:
		if rewards[i] is Dictionary:
			icons.add_child(_reward_icon(rewards[i] as Dictionary, icon_box))
	var caption := _label("Caption", Tokens.FONT_CAPTION, Kit.INK)
	caption.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	caption.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	caption.custom_minimum_size = Vector2(COLUMN_WIDTH - 24, 0)
	var first := reward_caption(rewards[0] as Dictionary) if rewards[0] is Dictionary else ""
	caption.text = first if rewards.size() == 1 else "%s +%d" % [first, rewards.size() - 1]
	box.add_child(caption)

	if is_claimed:
		var done := _label("Claimed", Tokens.FONT_CAPTION, PENDING_COLOR)
		done.text = _t("✓ 已领取", "✓ Claimed")
		done.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		box.add_child(done)
		icons.modulate = Color(1, 1, 1, 0.45)
	elif unlocked:
		var claim := _button("Claim", _t("领取", "Claim"), Theming.VARIATION_PRIMARY)
		claim.custom_minimum_size = CLAIM_BUTTON
		_style_button(claim, "primary", OCEAN_CLAIM)
		claim.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		claim.disabled = _busy
		claim.pressed.connect(func() -> void: _claim({"level": lv, "track": track}))
		box.add_child(claim)
	else:
		var lock := _label("Locked", Tokens.FONT_CAPTION, PENDING_COLOR)
		lock.text = _t("Lv %d 解锁", "Unlocks at Lv %d") % lv if not reached else _t("开通 VIP 可领", "VIP only")
		lock.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		box.add_child(lock)
		panel.self_modulate = LOCKED_TINT
		icons.modulate = Color(1, 1, 1, 0.7)
	return panel


# 图标跟着格子高度缩：格子最高时 84，最矮时 MIN_ICON_SIDE，中间按比例。
func _icon_box() -> Vector2:
	var t := clampf((_cell_height - MIN_CELL_HEIGHT) / (CELL_HEIGHT - MIN_CELL_HEIGHT), 0.0, 1.0)
	var side := roundf(lerpf(MIN_ICON_SIDE, ICON_BOX.x, t))
	return Vector2(side, side)


# 奖励轨每格多高：屏幕安全区的高度，减掉上面那几块（标题行、信息卡、提示、满级宝箱那条）和间距，
# 剩下的给奖励轨，两排格子平分。不在树里（门禁直接 new 出来）时用最高值。
#
# 不用 _track_panel.size 反推：面板的最小高度就是格子撑出来的，格子一高面板就跟着高，量出来永远「够」。
func _fit_cell_height() -> float:
	if not is_inside_tree() or _root == null:
		return CELL_HEIGHT
	var avail := SafeArea.rect().size.y - Tokens.PAD * 2
	if avail <= 0.0:
		avail = get_viewport_rect().size.y - Tokens.PAD * 2
	for child in _root.get_children():
		var block := child as Control
		if block == null or not block.visible or block == _track_panel:
			continue
		avail -= _block_height(block) + Tokens.GAP_M
	# 奖励轨面板上下的内边距按当前皮肤的框算（海洋那块上沿贝壳占了自己的位置，比羊皮纸厚）。
	var pad := _track_panel.get_theme_stylebox("panel").get_minimum_size().y if _track_panel != null \
		else TRACK_PAD.y + TRACK_PAD.w
	var cell := floorf((avail - pad - HEAD_HEIGHT - Tokens.GAP_S * 2) / 2.0)
	return clampf(cell, MIN_CELL_HEIGHT, CELL_HEIGHT)


func _block_height(block: Control) -> float:
	var height := block.get_combined_minimum_size().y
	var label := block as Label
	if label != null and label.autowrap_mode != TextServer.AUTOWRAP_OFF:
		# 自动换行的 Label 还没排版（宽度 0）时会量出一字一行的高度：按一到两行算。
		height = clampf(height, label.get_line_height(), label.get_line_height() * 2.0 + 4.0)
	return height


# 屏幕尺寸变了、上面多了 / 少了一行提示：格子高度变了才重画奖励轨（100 列，别白画）。
func _refit_track() -> void:
	if _track == null or not bool(_state.get("active", false)) or _tab != TAB_REWARDS:
		return
	if is_equal_approx(_fit_cell_height(), _cell_height):
		return
	_render_track(int(_state.get("level", 1)), int(_state.get("tier", TIER_FREE)))


# --- 任务页 -------------------------------------------------------------------

func _load_tasks() -> void:
	if _tasks_loading:
		return
	_tasks_loading = true
	var result: Dictionary = await AccountManager.fetch_season_tasks()
	_tasks_loading = false
	if not is_inside_tree():
		return
	var code := int(result.get("code", 0))
	if code / 100 != 2:
		# _tasks 留空：再点一次「任务」页签会重拉。
		var message := str(result.get("error", "")) if code != 0 else ""
		_set_notice(message if not message.is_empty() else _t("任务加载失败，请稍后再试", "Could not load tasks, try again later"), true)
		return
	apply_tasks(result.get("body", {}) as Dictionary)


func _reroll(slot: int) -> void:
	if _busy:
		return
	_busy = true
	_render()
	var result: Dictionary = await AccountManager.reroll_season_task(slot)
	_busy = false
	if not is_inside_tree():
		return
	var code := int(result.get("code", 0))
	if code / 100 != 2:
		# 回执可能丢了但服务器已经换了：重拉一次，以服务器为准。
		var message := str(result.get("error", "")) if code != 0 else _t("网络不好，以刷新后为准", "Network problem; refreshing")
		_tasks = {}
		await _load_tasks()
		_set_notice(message if not message.is_empty() else _t("更换失败", "Swap failed"), true)
		return
	_set_notice(_t("已换成新任务", "Task swapped"), false)
	apply_tasks(result.get("body", {}) as Dictionary)


func _render_tasks() -> void:
	for child in _task_list.get_children():
		child.queue_free()
	if _tasks.is_empty():
		_task_list.add_child(_task_hint("Loading", _t("加载中…", "Loading…")))
		return
	if not bool(_tasks.get("active", false)):
		_task_list.add_child(_task_hint("Inactive", _t("本赛季没有通行证任务", "No pass tasks this season")))
		return
	var daily: Dictionary = _tasks.get("daily", {})
	var weekly: Dictionary = _tasks.get("weekly", {})
	var seasonal: Dictionary = _tasks.get("seasonal", {})
	var rerolls := int(daily.get("rerolls_left", 0))
	var daily_info := reset_text(int(daily.get("resets_in_sec", 0)))
	if rerolls > 0:
		daily_info += _t(" · 今天还能换 %d 次", " · %d swap left today") % rerolls
	else:
		daily_info += _t(" · 今天的更换次数用完了", " · No swaps left today")
	_task_section("Daily", _t("每日任务", "Daily"), daily_info, daily.get("tasks", []), true)
	_task_section("Weekly", _t("每周任务", "Weekly"), reset_text(int(weekly.get("resets_in_sec", 0))),
		weekly.get("tasks", []), false)
	var long_tasks: Array = seasonal.get("tasks", [])
	if not long_tasks.is_empty():
		_task_section("Seasonal", _t("赛季任务", "Season"), _t("整个赛季有效", "Lasts all season"), long_tasks, false)
	_task_list.add_child(_task_hint("Rules", _t(
		"做完自动加通行证经验，不用领取。只算休闲和排位，自定房间、挂机的局不算。",
		"XP is added automatically. Only casual and ranked games count; custom rooms and AFK games don't.")))


func _task_section(section: String, title: String, info: String, tasks: Array, daily: bool) -> void:
	var head := HBoxContainer.new()
	head.name = section + "Head"
	head.add_theme_constant_override("separation", Tokens.GAP_M)
	head.custom_minimum_size = Vector2(0, 40)
	var title_label := _label("Title", Tokens.FONT_BODY, Kit.INK)
	title_label.text = title
	head.add_child(title_label)
	var info_label := _label("Info", Tokens.FONT_CAPTION, PENDING_COLOR)
	info_label.text = info
	info_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	info_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	info_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	head.add_child(info_label)
	_task_list.add_child(head)
	for raw in tasks:
		if raw is Dictionary:
			_task_list.add_child(_task_row(section, raw as Dictionary, daily))


func _task_row(section: String, task: Dictionary, daily: bool) -> Control:
	var done := bool(task.get("done", false))
	var target := maxi(1, int(task.get("target", 1)))
	var progress := clampi(int(task.get("progress", 0)), 0, target)
	var panel := PanelContainer.new()
	panel.name = "%s_%d" % [section, int(task.get("slot", 0))]
	# 格子框四角也有花边：内边距小了字会压在角上。
	panel.add_theme_stylebox_override("panel", _box("task_row", "slot", Vector4(30, 16, 26, 14)))
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", Tokens.GAP_M)
	panel.add_child(row)

	var body := VBoxContainer.new()
	body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body.alignment = BoxContainer.ALIGNMENT_CENTER
	body.add_theme_constant_override("separation", 4)
	row.add_child(body)
	var text := _label("Text", Tokens.FONT_BODY, Kit.INK)
	text.text = task_text(task)
	text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	body.add_child(text)
	var bar_row := HBoxContainer.new()
	bar_row.add_theme_constant_override("separation", Tokens.GAP_S)
	body.add_child(bar_row)
	var bar := ProgressBar.new()
	bar.name = "Bar"
	bar.show_percentage = false
	bar.custom_minimum_size = Vector2(TASK_BAR_WIDTH, 16)
	bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	if _ocean():
		PassSkin.style_progress(bar, OCEAN_TASK_BAR)
	bar.max_value = target
	bar.value = progress
	bar_row.add_child(bar)
	var count := _label("Count", Tokens.FONT_CAPTION, PENDING_COLOR)
	count.text = "%d / %d" % [progress, target]
	bar_row.add_child(count)

	var xp := _label("Xp", Tokens.FONT_BODY, REACHED_COLOR)
	xp.text = _t("+%d 经验", "+%d XP") % int(task.get("xp", 0))
	xp.custom_minimum_size = Vector2(110, 0)
	xp.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	xp.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	row.add_child(xp)

	var side := CenterContainer.new()
	side.custom_minimum_size = Vector2(TASK_SIDE_WIDTH, 0)
	row.add_child(side)
	if done:
		var check := _label("Done", Tokens.FONT_BODY, DONE_COLOR)
		check.text = _t("✓ 已完成", "✓ Done")
		side.add_child(check)
		body.modulate = Color(1, 1, 1, 0.6)
	elif daily and bool(task.get("can_reroll", false)):
		var swap := _button("Reroll", _t("换一个", "Swap"), "")
		swap.custom_minimum_size = Vector2(TASK_SIDE_WIDTH - 20, 44)
		_style_button(swap, "plain", Vector2(TASK_SIDE_WIDTH - 20, 44))
		swap.disabled = _busy
		var slot := int(task.get("slot", 0))
		swap.pressed.connect(func() -> void: _reroll(slot))
		side.add_child(swap)
	return panel


func _task_hint(node_name: String, text: String) -> Label:
	var hint := _label(node_name, Tokens.FONT_CAPTION, PENDING_COLOR)
	hint.text = text
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	return hint


func task_text(task: Dictionary) -> String:
	return str(task.get("text_en" if _english() else "text_zh", ""))


func reset_text(seconds: int) -> String:
	if seconds <= 0:
		return _t("即将刷新", "Resetting soon")
	var days := seconds / 86400
	var hours := (seconds % 86400) / 3600
	var minutes := (seconds % 3600) / 60
	if days > 0:
		return _t("%d 天 %d 小时后刷新", "Resets in %dd %dh") % [days, hours]
	if hours > 0:
		return _t("%d 小时 %d 分后刷新", "Resets in %dh %dm") % [hours, minutes]
	return _t("%d 分钟后刷新", "Resets in %dm") % maxi(1, minutes)



# --- 开通 VIP / 升级豪华（第十一节）------------------------------------------------

func sale_reason(vip_sale: String) -> String:
	if vip_sale == "closed":
		return _t("赛季最后两天停止购买", "Sales stop in the last two days of the season")
	return _t("VIP 即将开放购买", "VIP purchase is coming soon")


# 钻石宝库的通行证模式盖在这一页上。开通了（或改成了钻石）就重新拉通行证状态。
func open_pass_store() -> void:
	if _store != null and is_instance_valid(_store):
		return
	var packed := load(STORE_SCENE_PATH) as PackedScene
	_store = packed.instantiate() as Control
	_store.set_meta("pass_mode", true)
	if has_meta("ui_capture_fixture"):
		_store.set_meta("ui_capture_fixture", get_meta("ui_capture_pass_products", []))
	_store.connect("pass_changed", func() -> void:
		if not has_meta("ui_capture_fixture"):
			_load())
	# 关窗口时也拉一次：「处理中」的单可能在窗口开着时到了账（后台通知），只是这一页还不知道。
	_store.tree_exited.connect(func() -> void:
		_store = null
		if is_inside_tree() and not has_meta("ui_capture_fixture"):
			_load())
	add_child(_store)


func pass_store() -> Control:
	return _store if _store != null and is_instance_valid(_store) else null


# --- 买等级（第十二节）-------------------------------------------------------------

func open_buy_levels() -> void:
	if _buy_panel != null or _busy:
		return
	var buy: Dictionary = _state.get("level_buy", {})
	if int(buy.get("left", 0)) <= 0:
		return
	_buy_count = 1
	var dim := ColorRect.new()
	dim.name = "BuyLevels"
	dim.color = Tokens.SHOP_MODAL_DIM
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	dim.add_child(center)
	_buy_center = center
	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(620, 0)
	panel.add_theme_stylebox_override("panel", _box("popup", "panel", Vector4(64, 48, 64, 36)))
	center.add_child(panel)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", Tokens.GAP_M)
	panel.add_child(col)
	var title := CenterContainer.new()
	title.add_child(_title(_t("购买等级", "Buy levels"), 60.0, 24))
	col.add_child(title)
	_buy_target_label = _label("Target", Tokens.FONT_BODY, Kit.INK)
	_buy_target_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	col.add_child(_buy_target_label)

	var counter := HBoxContainer.new()
	counter.alignment = BoxContainer.ALIGNMENT_CENTER
	counter.add_theme_constant_override("separation", Tokens.GAP_M)
	col.add_child(counter)
	for spec in [["Minus", "−", -1], ["Count", "", 0], ["Plus", "+", 1]]:
		if int(spec[2]) == 0:
			# 12.01：数量能直接打字（原来只能一下一下点 +）。手机上弹数字键盘。
			_buy_count_edit = LineEdit.new()
			_buy_count_edit.name = "Count"
			_buy_count_edit.custom_minimum_size = Vector2(120, Tokens.TOUCH_MIN)
			_buy_count_edit.alignment = HORIZONTAL_ALIGNMENT_CENTER
			_buy_count_edit.max_length = 4
			_buy_count_edit.virtual_keyboard_type = LineEdit.KEYBOARD_TYPE_NUMBER
			_buy_count_edit.select_all_on_focus = true
			_buy_count_edit.add_theme_font_size_override("font_size", Tokens.FONT_TITLE)
			_buy_count_edit.add_theme_color_override("font_color", REACHED_COLOR)
			if _ocean():
				PassSkin.style_line_edit(_buy_count_edit, Vector2(120, Tokens.TOUCH_MIN))
			_buy_count_edit.text_changed.connect(_on_buy_count_typed)
			_buy_count_edit.text_submitted.connect(func(_text: String) -> void:
				_commit_buy_count()
				_buy_count_edit.release_focus())
			_buy_count_edit.focus_entered.connect(_layout_buy_panel)
			_buy_count_edit.focus_exited.connect(func() -> void:
				_commit_buy_count()
				_layout_buy_panel())
			counter.add_child(_buy_count_edit)
			continue
		var step := int(spec[2])
		var b := _button(str(spec[0]), str(spec[1]), "")
		b.custom_minimum_size = Vector2(Tokens.TOUCH_MIN, Tokens.TOUCH_MIN)
		_style_button(b, "round", Vector2(Tokens.TOUCH_MIN, Tokens.TOUCH_MIN))
		# 按下就走一格（手感比松手才动快）；按住不放连跳、越来越快（_process）。
		# 松手那次 pressed 不再加：按下时已经加过了。门禁 / 键盘只发 pressed、不发 button_down，照常走一格。
		b.button_down.connect(func() -> void: _start_buy_hold(step))
		b.button_up.connect(_stop_buy_hold)
		b.pressed.connect(func() -> void:
			if _hold_repeated:
				_hold_repeated = false
				return
			set_buy_count(_buy_count + step))
		counter.add_child(b)

	_buy_cost_label = _label("Cost", Tokens.FONT_BODY, Kit.INK)
	_buy_cost_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	col.add_child(_buy_cost_label)
	var note := _label("Note", Tokens.FONT_CAPTION, PENDING_COLOR)
	note.text = _t("本赛季已买 %d / %d 级 · 买到的等级奖励照常在奖励页领取",
		"Bought %d / %d levels this season · claim the rewards on the Rewards tab") % [
		int(_state.get("levels_bought", 0)), int(buy.get("cap", 0))]
	note.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	col.add_child(note)

	var actions := HBoxContainer.new()
	actions.alignment = BoxContainer.ALIGNMENT_CENTER
	actions.add_theme_constant_override("separation", Tokens.GAP_M)
	col.add_child(actions)
	var confirm := _button("Confirm", _t("购买", "Buy"), Theming.VARIATION_PRIMARY)
	_style_button(confirm, "primary", Vector2(170, Tokens.TOUCH_MIN))
	confirm.pressed.connect(_buy_levels)
	actions.add_child(confirm)
	var cancel := _button("Cancel", _t("取消", "Cancel"), "")
	_style_button(cancel, "plain", Vector2(170, Tokens.TOUCH_MIN))
	cancel.pressed.connect(close_buy_levels)
	actions.add_child(cancel)
	_buy_panel = dim
	add_child(dim)
	set_buy_count(1)


func close_buy_levels() -> void:
	_stop_buy_hold()
	_hold_repeated = false
	if _buy_panel != null and is_instance_valid(_buy_panel):
		_buy_panel.queue_free()
	_buy_panel = null
	_buy_center = null
	_buy_count_edit = null


func buy_panel() -> Control:
	return _buy_panel


func buy_count() -> int:
	return _buy_count


# 选几级：夹在 1 和「现在最多还能买几级」之间。数量框里的字一起改成夹过以后的数。
func set_buy_count(value: int) -> void:
	_apply_buy_count(value, true)


func _buy_left() -> int:
	var buy: Dictionary = _state.get("level_buy", {})
	return maxi(1, int(buy.get("left", 1)))


func _apply_buy_count(value: int, rewrite_text: bool) -> void:
	var buy: Dictionary = _state.get("level_buy", {})
	_buy_count = clampi(value, 1, _buy_left())
	if _buy_panel == null:
		return
	var level := int(_state.get("level", 1))
	var price := int(buy.get("price", 0))
	if rewrite_text and _buy_count_edit != null:
		_buy_count_edit.text = str(_buy_count)
		_buy_count_edit.caret_column = _buy_count_edit.text.length()
	_buy_target_label.text = _t("Lv %d → Lv %d", "Lv %d → Lv %d") % [level, level + _buy_count]
	_buy_cost_label.text = buy_cost_text(_buy_count, price)
	for child_name in ["Minus", "Plus"]:
		var b := _buy_panel.find_child(child_name, true, false) as Button
		if b != null:
			b.disabled = (child_name == "Minus" and _buy_count <= 1) \
				or (child_name == "Plus" and _buy_count >= _buy_left())


# 边打边算：只留数字；超过能买的上限马上改成上限（玩家立刻看到最多几级）；
# 删空了先不动（不然删一位就跳回 1），确认 / 离开输入框时再还原（_commit_buy_count）。
func _on_buy_count_typed(text: String) -> void:
	var digits := ""
	for ch in text:
		if ch >= "0" and ch <= "9":
			digits += ch
	if digits != text:
		var caret := _buy_count_edit.caret_column
		_buy_count_edit.text = digits
		_buy_count_edit.caret_column = mini(caret, digits.length())
	if digits.is_empty():
		return
	var value := int(digits)
	if value > _buy_left():
		set_buy_count(_buy_left())
		return
	# 打的是 0：先按 1 算钱，框里的 0 留着，离开时再改成 1。
	_apply_buy_count(value, false)


func _commit_buy_count() -> void:
	if _buy_count_edit == null or not is_instance_valid(_buy_count_edit):
		return
	var text := _buy_count_edit.text.strip_edges()
	set_buy_count(int(text) if text.is_valid_int() else _buy_count)


# 手机打字时系统键盘从下面盖上来（横屏能盖掉一半）：输入期间把小窗贴到安全区顶上，
# 数量框落在屏幕上三分之一、键盘上面；输完收起键盘再回到正中。
# 只看「这台设备有没有屏幕键盘」（DisplayServer 能力位，安卓 / iOS 有，桌面没有），不分平台名。
func _layout_buy_panel() -> void:
	if _buy_center == null or not is_instance_valid(_buy_center) or _buy_count_edit == null:
		return
	var typing := _buy_count_edit.has_focus() \
		and DisplayServer.has_feature(DisplayServer.FEATURE_VIRTUAL_KEYBOARD)
	if not typing:
		_buy_center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		return
	var panel_height := 0.0
	for child in _buy_center.get_children():
		panel_height = maxf(panel_height, (child as Control).get_combined_minimum_size().y)
	var top := SafeArea.rect().position.y + Tokens.GAP_M
	_buy_center.set_anchors_and_offsets_preset(Control.PRESET_TOP_WIDE)
	_buy_center.offset_top = top
	_buy_center.offset_bottom = top + panel_height


# --- 按住 +/- 连跳 ---

func _start_buy_hold(step: int) -> void:
	_hold_step = step
	_hold_elapsed = 0.0
	_hold_next = HOLD_DELAY
	# 按下这一格算在这次按压里：松手时的 pressed 就不再加了。
	_hold_repeated = true
	set_buy_count(_buy_count + step)
	set_process(true)


func _stop_buy_hold() -> void:
	_hold_step = 0
	set_process(false)


func _process(delta: float) -> void:
	if _hold_step == 0 or _buy_panel == null:
		_stop_buy_hold()
		return
	_hold_elapsed += delta
	if _hold_elapsed < _hold_next:
		return
	var jump := 10 if _hold_elapsed >= HOLD_FASTER_AFTER else (5 if _hold_elapsed >= HOLD_FAST_AFTER else 1)
	var before := _buy_count
	set_buy_count(_buy_count + _hold_step * jump)
	if _buy_count == before:
		# 到头了（1 级或上限）。按钮这时已经灰掉，灰按钮收不到松手，不能等 button_up 来停。
		_stop_buy_hold()
		return
	var speed_up := clampf((_hold_elapsed - HOLD_DELAY) / (HOLD_FAST_AFTER - HOLD_DELAY), 0.0, 1.0)
	_hold_next = _hold_elapsed + lerpf(HOLD_INTERVAL_START, HOLD_INTERVAL_MIN, speed_up)


func buy_cost_text(count: int, price: int) -> String:
	return _t("花费 %s 钻石（每级 %d 钻）", "Costs %s diamonds (%d per level)") % [Currency.comma(count * price), price]


func _buy_levels() -> void:
	if _busy:
		return
	# 框里刚打的数还没「确认」（没按回车、焦点也没离开）：以框里的为准。
	_commit_buy_count()
	_busy = true
	var count := _buy_count
	var level := int(_state.get("level", 1))
	close_buy_levels()
	_render()
	var result: Dictionary = await AccountManager.buy_season_levels(count, level)
	_busy = false
	if not is_inside_tree():
		return
	var code := int(result.get("code", 0))
	if code / 100 != 2:
		# 回执可能丢了但服务器已经扣了钻：重拉状态，以服务器为准（重试会因为等级变了被拒，不会买两次）。
		var message := str(result.get("error", "")) if code != 0 else _t("网络不好，以刷新后为准", "Network problem; refreshing")
		await _load()
		_set_notice(message if not message.is_empty() else _t("购买失败", "Purchase failed"), true)
		return
	var body: Dictionary = result.get("body", {})
	SfxService.play(SfxService.CUE_UI_CURRENCY_GAIN)
	_set_notice(_t("已升 %d 级，花费 %s 钻石", "Bought %d levels for %s diamonds") % [
		int(body.get("levels", count)), Currency.comma(int(body.get("cost", 0)))], false)
	apply_state(body.get("state", {}) as Dictionary)
	_scroll_to_current.call_deferred()


# 把当前等级那一列滚到左边三分之一处。
func _scroll_to_current() -> void:
	if not is_inside_tree() or _scroll == null:
		return
	await get_tree().process_frame
	if not is_inside_tree():
		return
	var level := int(_state.get("level", 1))
	var index := 0
	for raw in _state.get("levels", []):
		if raw is Dictionary and int((raw as Dictionary).get("level", 0)) >= level:
			break
		index += 1
	var x := index * (COLUMN_WIDTH + TRACK_SEPARATION) - _scroll.size.x / 3.0
	_scroll.scroll_horizontal = int(maxf(0.0, x))


# --- 奖励的图和字 ---------------------------------------------------------------

func _reward_icon(reward: Dictionary, box: Vector2) -> Control:
	var kind := str(reward.get("kind", ""))
	match str(reward.get("type", "")):
		"coin", "diamond":
			return _texture_rect(Currency.icon(str(reward.get("type", ""))), box)
		"trial":
			var art := TrialCardKit.icon(kind, str(reward.get("target", "")), box)
			art.custom_minimum_size = box
			return art
		"item":
			var item_id := str(reward.get("item_id", ""))
			match kind:
				"pet":
					var pet := PetPreview.build_illustration(item_id, box, false)
					pet.mouse_filter = Control.MOUSE_FILTER_IGNORE
					return pet
				"sticker":
					return _texture_rect(StickerCatalog.texture(StickerCatalog.id_of_content(item_id)), box)
				"avatar_frame":
					return _texture_rect(AvatarCatalog.frame_texture_for(item_id, false), box)
				"avatar":
					return _texture_rect(AvatarCatalog.texture_for(item_id, true), box)
				"prep_skin":
					# 用卡片预览图（实机棋盘画面，备战页 / 商城同一张）：商店按钮那张缩到格子里只剩一条小卷轴，认不出是棋盘。
					var path := PrepSkin.preview_path(item_id)
					var tex: Texture2D = load(path) as Texture2D if not path.is_empty() and ResourceLoader.exists(path) else null
					return _texture_rect(tex, box)
	return _texture_rect(null, box)


func _texture_rect(texture: Texture2D, box: Vector2) -> TextureRect:
	var rect := TextureRect.new()
	rect.custom_minimum_size = box
	rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rect.texture = texture
	return rect


# 一样奖励的一行字：「金币 ×300」「表情：赞」「暗族 1天体验」。名字是服务器按商品目录给的。
func reward_caption(reward: Dictionary) -> String:
	var amount := int(reward.get("amount", 0))
	var name_text := str(reward.get("name_en" if _english() else "name", ""))
	match str(reward.get("type", "")):
		"coin":
			return _t("金币 ×%s", "Coins ×%s") % Currency.comma(amount)
		"diamond":
			return _t("钻石 ×%s", "Diamonds ×%s") % Currency.comma(amount)
		"trial":
			return _t("%s %d天体验", "%s %d-day trial") % [name_text, int(reward.get("days", 0))]
		"item":
			var label := ""
			match str(reward.get("kind", "")):
				"pet":
					label = _t("宠物", "Pet")
				"avatar":
					label = _t("头像", "Avatar")
				"avatar_frame":
					label = _t("头像框", "Frame")
				"prep_skin":
					label = _t("棋盘皮肤", "Board skin")
				"sticker":
					label = _t("表情", "Sticker")
			if label.is_empty():
				return name_text
			return "%s: %s" % [label, name_text] if _english() else "%s：%s" % [label, name_text]
	return name_text


func tier_name(tier: int) -> String:
	match tier:
		TIER_VIP:
			return "VIP"
		TIER_DELUXE:
			return _t("豪华版", "Deluxe")
	return _t("免费版", "Free")


func time_left_text(seconds: int) -> String:
	if seconds <= 0:
		return _t("赛季已结束", "Season ended")
	var days := seconds / 86400
	var hours := (seconds % 86400) / 3600
	if days > 0:
		return _t("剩余 %d 天 %d 小时", "%dd %dh left") % [days, hours]
	if hours > 0:
		return _t("剩余 %d 小时", "%dh left") % hours
	return _t("剩余不到 1 小时", "Less than 1h left")


# --- 小工具 ---------------------------------------------------------------------

func _set_notice(text: String, bad: bool) -> void:
	_notice_label.text = text
	_notice_label.visible = not text.is_empty()
	_notice_label.add_theme_color_override("font_color", Color(0.85, 0.25, 0.20) if bad else Color(0.97, 0.92, 0.78))
	# 提示占一行高度：矮屏上奖励轨要跟着让一让，不然 VIP 那排又掉出去。
	_refit_track.call_deferred()


func _ocean() -> bool:
	return _skin == PassSkin.OCEAN


# 一块框：海洋皮肤按 role 拿（PassSkin.ROLES），羊皮纸照原样用 ParchmentKit 的 piece / 留白 / 色调。
func _box(role: String, piece: String, content: Vector4, tint := Color.WHITE) -> StyleBox:
	return PassSkin.role_box(role) if _ocean() else Kit.box(piece, content, tint)


func _title(text: String, height: float, font_size: int) -> Control:
	return PassSkin.title_banner(text, height, font_size) if _ocean() else Kit.title_banner(text, height, font_size)


# 按钮外观。kind：primary / primary_fancy / primary_long（金色主操作）、plain（次操作）、round（买等级的 −/+）。
# 海洋皮肤按 ocean_size 画；羊皮纸下主操作靠主题变体（_button 设好了），其余换成羊皮纸小底板，
# 尺寸用调用处原来设的。
func _style_button(b: Button, kind: String, ocean_size: Vector2) -> void:
	if _ocean():
		PassSkin.style_button(b, kind, ocean_size)
	elif kind == "plain" or kind == "round":
		Kit.style_plate(b, false)


func _button(node_name: String, text: String, variation: String) -> Button:
	var button: Button = ACTION_BUTTON.instantiate()
	button.name = node_name
	button.text = text
	button.theme_type_variation = variation
	button.custom_minimum_size = Vector2(Tokens.BUTTON_MIN_WIDTH, Tokens.TOUCH_MIN)
	return button


func _label(node_name: String, font_size: int, color: Color) -> Label:
	var label := Label.new()
	label.name = node_name
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	return label


func _int_set(values: Variant) -> Dictionary:
	var out := {}
	if values is Array:
		for v in values:
			out[int(v)] = true
	return out


func _english() -> bool:
	return LocaleManager.get_locale().begins_with("en")


func _t(zh: String, en: String) -> String:
	return en if _english() else zh
