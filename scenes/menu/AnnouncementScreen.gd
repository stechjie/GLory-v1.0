extends Control

# 公告界面（docs/公告系统设计.md）。入口：主菜单右侧「公告 / 活动」、登录弹窗的「查看详情」。
#
# 2026-11-29：顶上两个页签「新闻 | 活动」。
#   - 新闻 = 公告（左边列表、右边详情）。显示到哪条就标记哪条看过（红点灭）——
#     只在新闻页签亮着时才算看过：直接落在活动页签时，底下藏着的那条公告不能被偷偷标成已读。
#   - 活动 = 能领奖 / 能操作的活动（左边活动列表、右边活动内容）。现在只有七日登录（SevenDayLoginPanel，
#     从商城搬过来的）。【活动】类的文字公告仍在新闻页签。
# 公告数据只从 AnnouncementService 拿；打开时强制刷新一次，到了就重画。
#
# 正文当 BBCode 显示，但先过 AnnouncementText.sanitize_bbcode 的白名单。
# 链接只许 [url=glory://prep] 这种游戏内页面，点了发 navigate_requested，由 Main 跳。

signal back_requested
signal navigate_requested(route: String)

const Tokens := preload("res://ui/theme/GloryTokens.gd")
const Theming := preload("res://ui/theme/GloryTheme.gd")
const Text := preload("res://scripts/account/AnnouncementText.gd")
# 新按钮一律实例化组件，不写 Button.new()：V3 P1-08 的棘轮盯着自绘按钮数，只能降。
const ACTION_BUTTON := preload("res://ui/components/GloryActionButton.tscn")
# 11.11 换成羊皮纸风（跟主菜单 main_menu_v2 同一套部件，见 ui/theme/ParchmentKit.gd）。
const Kit := preload("res://ui/theme/ParchmentKit.gd")
const UiJuice := preload("res://ui/theme/UiJuice.gd")

# 公告图一律 2:1（与登录弹窗共用同一张）。框先按比例占好位置，图下下来时版面不跳。
const IMAGE_ASPECT := 2.0
const LIST_WIDTH := 420.0
const ROW_HEIGHT := 66.0
const TouchScrollContainer := preload("res://ui/components/TouchScrollContainer.gd")
const SevenDayPanel := preload("res://scenes/menu/SevenDayLoginPanel.gd")

const TAB_NEWS := "news"
const TAB_EVENTS := "events"
# 活动列表比公告列表窄：右边的七日登录要一排放下七张奖励卡（SevenDayLoginPanel.REWARD_CARD_SIZE）。
# 手机 20:9 是 1600 逻辑宽：右栏 1600 - 48 - 360 - 16 - 136 = 1040，七张卡要 944。
const EVENT_LIST_WIDTH := 360.0
const EVENT_SEVEN_DAY := "seven_day"

var _selected_id := 0
var _tab := TAB_NEWS
var _tab_buttons: Dictionary = {}   # 页签 id -> Button
var _tab_dots: Dictionary = {}      # 页签 id -> 红点 Label
var _news_body: Control
var _events_body: Control
var _event_rows: Dictionary = {}    # 活动 id -> {"button": Button, "dot": Label}
var _seven_day: SevenDayPanel
var _shown_sha := ""
var _image_serial := 0

var _list_box: VBoxContainer
var _detail_box: VBoxContainer
var _empty_label: Label
var _image_frame: Panel
var _image_rect: TextureRect
var _title_label: Label
var _time_label: Label
var _problem_label: Label
var _body_label: RichTextLabel
var _separator: Control
var _rows_animated := false   # 列表行只在第一次出现时依次弹入，点选重画时不再弹


# 在 add_child 之前调：打开时定位到哪一条（0 = 第一条）、落在哪个页签。
# 指定了某条公告（登录弹窗「查看详情」）就一定是新闻页签。
func configure(focus_id: int, tab := TAB_NEWS) -> void:
	_selected_id = focus_id
	_tab = TAB_EVENTS if tab == TAB_EVENTS and focus_id == 0 else TAB_NEWS


func current_tab() -> String:
	return _tab


func select_tab(tab: String) -> void:
	if tab != TAB_NEWS and tab != TAB_EVENTS:
		return
	if tab == _tab:
		_apply_tab()
		return
	_tab = tab
	_apply_tab()
	UiJuice.pop_in(_body_panels(), 0.0, 0.05, 0.94)
	# 切回新闻：重画一次，让当前那条公告这时才算看过（红点灭）。
	if tab == TAB_NEWS:
		_render.call_deferred()


func _ready() -> void:
	theme = Theming.get_theme()
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_build()
	# deferred：mark_seen 会发 changed，而它常常发生在列表按钮自己的 pressed 回调里 ——
	# 同步重画会在回调中途把那个按钮释放掉。
	AnnouncementService.changed.connect(_render, CONNECT_DEFERRED)
	_render()
	AnnouncementService.refresh(true)


func _exit_tree() -> void:
	# AnnouncementService 是 autoload，活得比这个界面久 —— 连接必须显式断开。
	if AnnouncementService.changed.is_connected(_render):
		AnnouncementService.changed.disconnect(_render)


func selected_id() -> int:
	return _selected_id


# 点列表里的一条。
func select(id: int) -> void:
	_selected_id = id
	_render.call_deferred()


# --- 骨架 ---------------------------------------------------------------------

func _build() -> void:
	Kit.backdrop(self, "news_square")

	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, Tokens.PAD)
	add_child(margin)
	# 灵动岛 / 圆角那几条让出来；背景（bg、dim）照样铺满（ui/services/SafeArea.gd）。
	SafeArea.track(margin)

	var root := VBoxContainer.new()
	root.add_theme_constant_override("separation", Tokens.GAP_M)
	margin.add_child(root)
	var header := _header()
	root.add_child(header)
	var tabs := _tab_bar()
	root.add_child(tabs)

	var body := HBoxContainer.new()
	body.name = "NewsBody"
	body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", Tokens.GAP_M)
	root.add_child(body)
	_news_body = body

	var list_panel := PanelContainer.new()
	list_panel.custom_minimum_size = Vector2(LIST_WIDTH, 0)
	list_panel.add_theme_stylebox_override("panel", Kit.box("panel", Vector4(62, 58, 62, 56)))
	body.add_child(list_panel)
	var list_scroll := TouchScrollContainer.new()
	list_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	list_panel.add_child(list_scroll)
	_list_box = VBoxContainer.new()
	_list_box.name = "List"
	_list_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list_box.add_theme_constant_override("separation", Tokens.GAP_S)
	list_scroll.add_child(_list_box)

	var detail_panel := PanelContainer.new()
	detail_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	detail_panel.add_theme_stylebox_override("panel", Kit.box("panel", Vector4(68, 56, 68, 56)))
	body.add_child(detail_panel)
	var detail_scroll := TouchScrollContainer.new()
	detail_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	detail_panel.add_child(detail_scroll)
	_detail_box = VBoxContainer.new()
	_detail_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_detail_box.add_theme_constant_override("separation", Tokens.GAP_M)
	detail_scroll.add_child(_detail_box)

	_empty_label = Label.new()
	_empty_label.name = "Empty"
	_empty_label.text = _t("暂时没有公告", "No announcements right now")
	_empty_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	Kit.ink(_empty_label, Tokens.FONT_BODY, false, Kit.INK_SOFT)
	_detail_box.add_child(_empty_label)

	# 图片框：宽度跟着详情栏，高度按 2:1 算（_fit_image_frame）。
	# 不用 AspectRatioContainer：它不会按宽度给自己报最小高度，放进 VBox 里会塌成 0 高。
	_image_frame = Panel.new()
	_image_frame.name = "ImageFrame"
	_image_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_image_frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_image_frame.add_theme_stylebox_override("panel", Kit.box("slot", Vector4.ZERO))
	_image_frame.resized.connect(_fit_image_frame)
	_detail_box.add_child(_image_frame)
	_image_rect = TextureRect.new()
	_image_rect.name = "Image"
	# 往里缩一圈，别盖住金框
	_image_rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT, Control.PRESET_MODE_MINSIZE, 12)
	_image_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	# 比例不对的图居中留边，不拉伸、不裁掉。
	_image_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_image_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_image_frame.add_child(_image_rect)

	_title_label = _label("Title", Tokens.FONT_TITLE, Kit.INK)
	_time_label = _label("Time", Tokens.FONT_CAPTION, Kit.INK_SOFT)
	# 只有预览账号会收到非空的 problem（服务器写回的图片问题等）。
	_problem_label = _label("Problem", Tokens.FONT_CAPTION, Tokens.DANGER)

	_body_label = RichTextLabel.new()
	_body_label.name = "Body"
	_body_label.bbcode_enabled = true
	_body_label.fit_content = true
	_body_label.scroll_active = false
	_body_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_body_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	# PASS：点链接照样能点，手指按在正文上拖也能滚动外面的 ScrollContainer。
	_body_label.mouse_filter = Control.MOUSE_FILTER_PASS
	_body_label.add_theme_font_size_override("normal_font_size", Tokens.FONT_BODY)
	_body_label.add_theme_color_override("default_color", Kit.INK)
	_body_label.meta_clicked.connect(_on_meta_clicked)
	# 标题 / 时间 与正文之间一条带叶子的金线
	_separator = Kit.separator()
	_detail_box.add_child(_separator)
	_detail_box.add_child(_body_label)

	_events_body = _build_events_body()
	root.add_child(_events_body)
	_apply_tab()

	# 打开时：标题先落下，页签和当前页签的两块面板依次弹出。藏着的那一页不排进来 ——
	# 排在后面会多等两格延迟，切过去时面板还是透明的；切页签时由 select_tab 再弹一次。
	UiJuice.pop_in([header, tabs] + _body_panels(), 0.0, 0.07, 0.9)


func _body_panels() -> Array:
	var body := _events_body if _tab == TAB_EVENTS else _news_body
	return body.get_children() if body != null else []


# 「新闻 | 活动」两个卷轴页签，各带一个红点（新闻：有没看过的公告；活动：今天有奖励能领）。
func _tab_bar() -> Control:
	var row := HBoxContainer.new()
	row.name = "Tabs"
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_theme_constant_override("separation", Tokens.GAP_S)
	for entry in [
		{"id": TAB_NEWS, "zh": "新闻", "en": "News"},
		{"id": TAB_EVENTS, "zh": "活动", "en": "Events"},
	]:
		var tab_id := str(entry.id)
		var button: Button = ACTION_BUTTON.instantiate()
		button.name = "Tab_%s" % tab_id
		button.text = _t(str(entry.zh), str(entry.en))
		Kit.style_tab(button, 48.0, 20)
		button.pressed.connect(func() -> void: select_tab(tab_id))
		row.add_child(button)
		_tab_buttons[tab_id] = button
		var dot := Label.new()
		dot.name = "TabDot"
		dot.text = "●"
		dot.add_theme_color_override("font_color", Tokens.UNREAD_DOT)
		dot.add_theme_font_size_override("font_size", Tokens.FONT_BODY)
		dot.set_anchors_preset(Control.PRESET_TOP_RIGHT)
		dot.position = Vector2(-34, 2)
		dot.mouse_filter = Control.MOUSE_FILTER_IGNORE
		dot.visible = false
		button.add_child(dot)
		_tab_dots[tab_id] = dot
	return row


# 活动页签：左边活动列表，右边活动内容。以后加活动：列表加一行、右边按 id 换内容。
func _build_events_body() -> Control:
	var body := HBoxContainer.new()
	body.name = "EventsBody"
	body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", Tokens.GAP_M)

	var list_panel := PanelContainer.new()
	list_panel.custom_minimum_size = Vector2(EVENT_LIST_WIDTH, 0)
	list_panel.add_theme_stylebox_override("panel", Kit.box("panel", Vector4(56, 58, 56, 56)))
	body.add_child(list_panel)
	var list_scroll := TouchScrollContainer.new()
	list_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	list_panel.add_child(list_scroll)
	var list := VBoxContainer.new()
	list.name = "EventList"
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	list.add_theme_constant_override("separation", Tokens.GAP_S)
	list_scroll.add_child(list)
	list.add_child(_event_row(EVENT_SEVEN_DAY, _t("七日登录 · 冰雪", "Seven days · Frost")))

	var detail_panel := PanelContainer.new()
	detail_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	detail_panel.add_theme_stylebox_override("panel", Kit.box("panel", Vector4(68, 56, 68, 56)))
	body.add_child(detail_panel)
	var detail_scroll := TouchScrollContainer.new()
	detail_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	detail_panel.add_child(detail_scroll)
	# 七日登录面板自己拉状态。建页时就挂上（哪怕停在新闻页签）：活动页签的红点要靠它。
	_seven_day = SevenDayPanel.new()
	_seven_day.name = "SevenDayLogin"
	if has_meta("ui_capture_fixture_seven_day"):
		_seven_day.set_meta("ui_capture_fixture", get_meta("ui_capture_fixture_seven_day"))
	_seven_day.state_changed.connect(func(_state: Dictionary) -> void: _refresh_dots())
	detail_scroll.add_child(_seven_day)
	return body


func _event_row(event_id: String, text: String) -> Control:
	var button: Button = ACTION_BUTTON.instantiate()
	button.name = "Event_%s" % event_id
	button.toggle_mode = true
	# 现在只有一个活动，永远是选中的那一行
	button.button_pressed = true
	button.custom_minimum_size = Vector2(0, ROW_HEIGHT)
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	button.alignment = HORIZONTAL_ALIGNMENT_LEFT
	button.clip_text = true
	button.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	button.mouse_filter = Control.MOUSE_FILTER_PASS
	button.text = text
	Kit.style_list_row(button, Tokens.FONT_BODY)
	button.pressed.connect(func() -> void: button.set_pressed_no_signal(true))
	var dot := Label.new()
	dot.name = "UnreadDot"
	dot.text = "●"
	dot.mouse_filter = Control.MOUSE_FILTER_IGNORE
	dot.add_theme_color_override("font_color", Tokens.UNREAD_DOT)
	dot.add_theme_font_size_override("font_size", 16)
	dot.visible = false
	button.add_child(dot)
	dot.set_anchors_and_offsets_preset(Control.PRESET_CENTER_RIGHT)
	dot.position.x -= 34.0
	_event_rows[event_id] = {"button": button, "dot": dot}
	return button


func _apply_tab() -> void:
	if _news_body == null or _events_body == null:
		return
	_news_body.visible = _tab == TAB_NEWS
	_events_body.visible = _tab == TAB_EVENTS
	for tab_id in _tab_buttons:
		(_tab_buttons[tab_id] as Button).set_pressed_no_signal(str(tab_id) == _tab)
	_refresh_dots()


func _refresh_dots() -> void:
	if _tab_dots.is_empty():
		return
	var claimable := _seven_day != null and _seven_day.claimable()
	(_tab_dots[TAB_NEWS] as Label).visible = AnnouncementService.any_unread()
	(_tab_dots[TAB_EVENTS] as Label).visible = claimable
	if _event_rows.has(EVENT_SEVEN_DAY):
		((_event_rows[EVENT_SEVEN_DAY] as Dictionary).dot as Label).visible = claimable


func _header() -> Control:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", Tokens.GAP_M)

	# 2026-11-29：去掉顶上的「新闻 / 活动」标题缎带，只留返回按钮（下面的页签已经说明了是哪一页）。
	var back := Kit.back_button(func() -> void: back_requested.emit())
	row.add_child(back)
	return row


func _label(node_name: String, font_size: int, color: Color) -> Label:
	var label := Label.new()
	label.name = node_name
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	Kit.ink(label, font_size, font_size >= Tokens.FONT_TITLE, color)
	_detail_box.add_child(label)
	return label


func _fit_image_frame() -> void:
	var want := floorf(_image_frame.size.x / IMAGE_ASPECT)
	if absf(_image_frame.custom_minimum_size.y - want) >= 1.0:
		_image_frame.custom_minimum_size = Vector2(0, want)


# --- 渲染 ---------------------------------------------------------------------

func _render() -> void:
	if _list_box == null or not is_inside_tree():
		return
	var list := AnnouncementService.items()
	if list.is_empty():
		_selected_id = 0
	elif AnnouncementService.find_item(_selected_id).is_empty():
		_selected_id = int((list[0] as Dictionary).get("id", 0))
	for child in _list_box.get_children():
		_list_box.remove_child(child)
		child.queue_free()
	var rows: Array = []
	for entry in list:
		var row := _list_row(entry as Dictionary)
		_list_box.add_child(row)
		rows.append(row)
	if not _rows_animated and not rows.is_empty():
		_rows_animated = true
		UiJuice.pop_in(rows, 0.18, 0.05, 0.92)
	_render_detail()
	_refresh_dots()


func _list_row(item: Dictionary) -> Control:
	var id := int(item.get("id", 0))
	var button: Button = ACTION_BUTTON.instantiate()
	button.name = "Item_%d" % id
	button.toggle_mode = true
	button.button_pressed = id == _selected_id
	button.custom_minimum_size = Vector2(0, ROW_HEIGHT)
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	button.alignment = HORIZONTAL_ALIGNMENT_LEFT
	button.clip_text = true
	button.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	# PASS：手指按在按钮上拖也能滚动列表。
	button.mouse_filter = Control.MOUSE_FILTER_PASS
	button.text = Text.row_text(item, _english())
	Kit.style_list_row(button, Tokens.FONT_BODY)
	button.pressed.connect(func() -> void: select(id))

	var dot := Label.new()
	dot.name = "UnreadDot"
	dot.text = "●"
	dot.mouse_filter = Control.MOUSE_FILTER_IGNORE
	dot.add_theme_color_override("font_color", Tokens.UNREAD_DOT)
	dot.add_theme_font_size_override("font_size", 16)
	dot.visible = AnnouncementService.is_unread(item)
	button.add_child(dot)
	dot.set_anchors_and_offsets_preset(Control.PRESET_CENTER_RIGHT)
	# 让开右端卷边
	dot.position.x -= 34.0
	return button


func _render_detail() -> void:
	var item := AnnouncementService.find_item(_selected_id)
	var has_item := not item.is_empty()
	_empty_label.visible = not has_item
	_title_label.visible = has_item
	_time_label.visible = has_item
	_body_label.visible = has_item
	_separator.visible = has_item
	if not has_item:
		_problem_label.visible = false
		_image_frame.visible = false
		return
	var english := _english()
	_title_label.text = Text.pick_text(item, "title", english)
	_time_label.text = Text.time_text(int(item.get("starts_at", 0)), item.get("ends_at", null),
		int(Time.get_time_zone_from_system().get("bias", 0)), english)
	var problem := str(item.get("problem", ""))
	_problem_label.text = problem
	_problem_label.visible = not problem.is_empty()
	_body_label.text = Text.sanitize_bbcode(Text.pick_text(item, "body", english))
	_show_image(item.get("image", null))
	# 显示出来就算看过。mark_seen 没变化时不发 changed，所以不会来回重画。
	# 停在活动页签时这条公告是藏着的，不算看过（切回新闻页签时 select_tab 会再重画一次）。
	if _tab == TAB_NEWS:
		AnnouncementService.mark_seen(item)


func _show_image(image: Variant) -> void:
	var sha := str((image as Dictionary).get("sha256", "")) if image is Dictionary else ""
	if sha == _shown_sha and _image_rect.texture != null:
		_image_frame.visible = true
		return
	_image_serial += 1
	var serial := _image_serial
	_shown_sha = sha
	_image_rect.texture = null
	_image_frame.visible = not sha.is_empty()
	if sha.is_empty():
		return
	var texture: Texture2D = await AnnouncementService.images.texture_for(image)
	# 等下载的时候切到了别的公告、或者界面已经关了。
	if not is_inside_tree() or serial != _image_serial:
		return
	_image_rect.texture = texture
	# 加载失败只显示文字，不弹错误。
	_image_frame.visible = texture != null


func _on_meta_clicked(meta: Variant) -> void:
	var route := Text.link_route(str(meta))
	if not route.is_empty():
		navigate_requested.emit(route)


func _english() -> bool:
	return LocaleManager.get_locale().begins_with("en")


func _t(zh: String, en: String) -> String:
	return en if _english() else zh
