extends PanelContainer

# 房间 / 局内自由文字的输入条（`docs/聊天系统设计.md` 批次 D）。
#
# **贴在屏幕顶部，不贴在聊天框旁边。** 手机上输入框一拿到焦点，系统键盘就从底部弹出、
# 盖住下半个屏幕 —— 而大厅聊天框在左下角、备战期的聊天入口在右下角，
# 输入框放在它们旁边就正好被键盘盖住，玩家看不见自己在打什么。
# Godot 不会替你把界面顶上去，所以只能一开始就放在键盘够不着的地方。
#
# 走 ModalStack：点外面就收起、返回键能关、页面切走（owner 被释放）自动关 ——
# 不会留下一块吃点击的玻璃板（ModalStack 顶部那段说的事故）。
#
# 按钮实例化 GloryActionButton.tscn，不写 Button.new()（V3 P1-08 棘轮）。
#
# 用法：
#   ChatInputBar.new().present(self, func(text: String) -> String:
#       return NetworkService.team_send_text(text))
# 回调返回空串 = 已发出（输入条收起）；否则是给玩家看的原因（输入条留着、文字不清空，
# 改一改还能再发）。
#
# 可选的第三个参数（备战期用，2026-09-14 聊天范围）：
#   {"scope_text": Callable -> String, "on_scope_pressed": Callable}
# 给了就在输入框左边多一个范围按钮（「发给：队友 / 全部」）：点它调 on_scope_pressed，
# 再用 scope_text 刷新按钮上的字。打到一半发现范围不对，点一下就改，不用关掉重打。
# 大厅不给（大厅只发全部），版面与以前一样。
#
# 备战期传入 on_phrase(phrase_id) 时，录音位置显示快捷短语按钮。选中即按当前聊天范围发送。
#
# 可选的语音（2026-10-11）：
#   {"on_voice": Callable(clip: Dictionary) -> String, "voice_scope": String}
# 给了就在「发送」左边多一颗「按住说话」。回调的返回值与 on_submit 同一个约定：
# 空串 = 已发出（输入条收起），否则是给玩家看的原因（输入条留着）。
# 不给就完全和以前一样 —— 没有语音的界面（例如将来只读的那种）不用改。
#
# 可选的聊天表情（2026-11-30，房间大厅与摆放界面）：
#   {"on_sticker": Callable(sticker_id: int) -> String, "sticker_first": bool}
# 给了就在「发送」左边多一颗「表情」，点开在输入框下面铺一排表情（同快捷短语那块的做法：
# 展开时收起键盘）。点一个就发：回调返回空串 = 已发出（输入条收起），否则是原因（输入条留着）。
# sticker_first = 一打开就展开表情、不弹键盘（摆放界面聊天面板上那颗「表情」用）。

const Tokens := preload("res://ui/theme/GloryTokens.gd")
const Theming := preload("res://ui/theme/GloryTheme.gd")
# 11.11 羊皮纸风：输入框 / 按钮走 Kit.theme()，外框是羊皮纸面板
const Kit := preload("res://ui/theme/ParchmentKit.gd")
const ChatText := preload("res://scripts/multiplayer/ChatText.gd")
const ChatPhrases := preload("res://scripts/multiplayer/ChatPhrases.gd")
const ACTION_BUTTON := preload("res://ui/components/GloryActionButton.tscn")
const VoiceRecordButton := preload("res://ui/components/VoiceRecordButton.gd")
const StickerPicker := preload("res://ui/components/StickerPicker.gd")

# 固定 id：连点「打字」只会有一个输入条（ModalStack 拒绝重复 id，并收掉多出来的那个）。
const MODAL_ID := "chat_text_input"
# 高于页面级面板（40），低于 DialogService（100）—— 输入中弹出的确认框要盖在它上面。
const MODAL_PRIORITY := 50
const BAR_WIDTH := 880.0
const TOP_MARGIN := 24.0
# 范围按钮比「发送」「取消」宽：上面是「发给：队友」五个字。
const SCOPE_BUTTON_WIDTH := 160.0

var _on_submit: Callable = Callable()
var _scope_text: Callable = Callable()
var _on_scope_pressed: Callable = Callable()
var _on_voice: Callable = Callable()
var _on_phrase: Callable = Callable()
var _on_sticker: Callable = Callable()
var _sticker_first := false
var _sticker_box: Control = null
var _voice_scope := ""
var _transparent_frame := false
var _input: LineEdit
var _error: Label
var _scope_button: Button = null
var _voice_button: Control = null
var _phrase_grid: GridContainer
var _ios_scroll: ScrollContainer
var _ios_content: VBoxContainer
var _ios_layout_pending := false


func present(owner: Object, on_submit: Callable, options: Dictionary = {}) -> void:
	_on_submit = on_submit
	_scope_text = options.get("scope_text", Callable())
	_on_scope_pressed = options.get("on_scope_pressed", Callable())
	_on_voice = options.get("on_voice", Callable())
	_on_phrase = options.get("on_phrase", Callable())
	_on_sticker = options.get("on_sticker", Callable())
	_sticker_first = bool(options.get("sticker_first", false)) and _on_sticker.is_valid()
	_voice_scope = str(options.get("voice_scope", VoiceClipService.SCOPE_MATCH))
	_transparent_frame = bool(options.get("transparent_frame", false))
	ModalStack.push(self, {
		"id": MODAL_ID,
		"owner": owner,
		"priority": MODAL_PRIORITY,
		# 点外面 = 不打了。这不是危险操作，不需要玩家明确选一边。
		"dismiss_on_backdrop": true,
		"backdrop_color": Color.TRANSPARENT if _transparent_frame else Tokens.BACKDROP,
	})


func _ready() -> void:
	theme = Kit.theme()
	if _transparent_frame:
		var frame := Tokens.flat_box(Color.TRANSPARENT, Color(Tokens.INK_EDGE, 0.78), 2, 10)
		frame.content_margin_left = 26
		frame.content_margin_right = 26
		frame.content_margin_top = 18
		frame.content_margin_bottom = 18
		add_theme_stylebox_override("panel", frame)
	else:
		add_theme_stylebox_override("panel", Kit.box("slot", Vector4(26, 18, 26, 18)))
	# 顶部居中。宽度按屏幕收：比屏幕还宽的输入条两头会被切掉。
	var width := minf(BAR_WIDTH, get_viewport_rect().size.x - Tokens.PAD * 2.0)
	anchor_left = 0.5
	anchor_right = 0.5
	anchor_top = 0.0
	anchor_bottom = 0.0
	offset_left = -width * 0.5
	offset_right = width * 0.5
	offset_top = TOP_MARGIN
	offset_bottom = TOP_MARGIN
	mouse_filter = Control.MOUSE_FILTER_STOP

	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", Tokens.GAP_S)
	if SafeArea.uses_ios_layout():
		_ios_content = col
		_ios_scroll = ScrollContainer.new()
		_ios_scroll.follow_focus = true
		_ios_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
		add_child(_ios_scroll)
		_ios_scroll.add_child(col)
		col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		col.minimum_size_changed.connect(_queue_ios_layout)
		SafeArea.editing_changed.connect(_queue_ios_layout)
		set_anchors_and_offsets_preset(Control.PRESET_TOP_LEFT)
	else:
		add_child(col)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", Tokens.GAP_S)
	col.add_child(row)

	if _scope_text.is_valid():
		_scope_button = _button(str(_scope_text.call()), _on_scope_button_pressed)
		_scope_button.theme_type_variation = Theming.VARIATION_GHOST
		_scope_button.custom_minimum_size.x = SCOPE_BUTTON_WIDTH
		row.add_child(_scope_button)

	_input = LineEdit.new()
	_input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_input.custom_minimum_size = Vector2(0, Tokens.TOUCH_MIN)
	# 与 ③ 那道校验同一个上限（tools/chat_check.gd 钉着，不许写死）。
	_input.max_length = ChatText.MAX_CHARS
	_input.placeholder_text = _text(
		"（最多%d字）" % ChatText.MAX_CHARS,
		"(Max %d characters)" % ChatText.MAX_CHARS)
	_input.text_submitted.connect(func(_submitted: String) -> void: _submit())
	row.add_child(_input)

	if _on_phrase.is_valid():
		var phrases := _button("ui_prep_chat_quick_phrases", _toggle_quick_phrases)
		phrases.name = "ChatQuickPhrases"
		phrases.custom_minimum_size.x = 156
		phrases.add_theme_font_size_override("font_size", 16)
		row.add_child(phrases)
	elif _on_voice.is_valid():
		_voice_button = VoiceRecordButton.create(_voice_scope)
		_voice_button.clip_ready.connect(_on_voice_clip_ready)
		_voice_button.failed.connect(_show_error)
		row.add_child(_voice_button)

	if _on_sticker.is_valid():
		var sticker_button := _button(_text("表情", "Stickers"), _toggle_stickers)
		sticker_button.name = "ChatStickers"
		sticker_button.theme_type_variation = Theming.VARIATION_GHOST
		row.add_child(sticker_button)

	var send := _button(_text("发送", "Send"), _submit)
	send.theme_type_variation = Theming.VARIATION_PRIMARY
	row.add_child(send)

	var cancel := _button(_text("取消", "Cancel"), _close)
	cancel.theme_type_variation = Theming.VARIATION_GHOST
	row.add_child(cancel)

	_error = Label.new()
	_error.visible = false
	_error.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_error.add_theme_font_size_override("font_size", Tokens.FONT_CAPTION)
	_error.add_theme_color_override("font_color", Color("fff1d5") if _transparent_frame else Color("a3271a"))
	if _transparent_frame:
		_error.add_theme_color_override("font_outline_color", Tokens.INK_PANEL)
		_error.add_theme_constant_override("outline_size", 4)
	col.add_child(_error)
	if _on_phrase.is_valid():
		_build_quick_phrases(col)
	if _on_sticker.is_valid():
		_build_stickers(col)

	if _ios_scroll != null:
		_input.focus_entered.connect(_queue_ios_layout)
		_input.focus_exited.connect(_queue_ios_layout)
		_queue_ios_layout()
	if _sticker_first:
		# 直接挑表情：不弹键盘（键盘一弹就把下半屏盖住，表情格子正好在那）。
		_sticker_box.show()
		return
	# 拿到焦点才会弹出系统键盘。延一帧：ModalStack 可能把挂树推迟到了本帧末。
	_input.grab_focus.call_deferred()


func _queue_ios_layout() -> void:
	if _ios_layout_pending or not is_inside_tree():
		return
	_ios_layout_pending = true
	_layout_ios.call_deferred()


func _layout_ios() -> void:
	_ios_layout_pending = false
	if _ios_scroll == null or not is_inside_tree():
		return
	var available := SafeArea.editing_rect(self)
	var pad := minf(Tokens.PAD, available.size.x * 0.05)
	var width := minf(BAR_WIDTH, maxf(0.0, available.size.x - pad * 2.0))
	var top := minf(TOP_MARGIN, available.size.y * 0.05)
	var frame_size := get_theme_stylebox("panel").get_minimum_size()
	var natural_height := _ios_content.get_combined_minimum_size().y + frame_size.y
	var height := minf(natural_height, maxf(0.0, available.size.y - top * 2.0))
	position = Vector2(available.position.x + (available.size.x - width) * 0.5, available.position.y + top)
	size = Vector2(width, height)
	SafeArea.reveal_ios_focus.call_deferred(_ios_scroll)


func _build_quick_phrases(parent: Control) -> void:
	_phrase_grid = GridContainer.new()
	_phrase_grid.name = "ChatQuickPhraseGrid"
	_phrase_grid.columns = 4
	_phrase_grid.add_theme_constant_override("h_separation", Tokens.GAP_S)
	_phrase_grid.add_theme_constant_override("v_separation", Tokens.GAP_S)
	_phrase_grid.hide()
	parent.add_child(_phrase_grid)
	for group in ChatPhrases.GROUP_ORDER:
		for phrase_id in ChatPhrases.ids_in_group(group):
			var phrase := _button(ChatPhrases.text(phrase_id), _send_quick_phrase.bind(phrase_id))
			phrase.name = "ChatPhrase%d" % phrase_id
			phrase.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			phrase.add_theme_font_size_override("font_size", 16)
			_phrase_grid.add_child(phrase)


func _toggle_quick_phrases() -> void:
	_phrase_grid.visible = not _phrase_grid.visible
	if _phrase_grid.visible:
		_input.release_focus()
		if _sticker_box != null:
			_sticker_box.hide()
	else:
		_input.grab_focus()


func _send_quick_phrase(phrase_id: int) -> void:
	_on_phrase.call(phrase_id)
	_close()


# 表情格子（2026-11-30）。同快捷短语那块：默认收着，点「表情」才铺开，铺开时收起键盘。
# 「能用哪些」打开时拉一次（ChatService.refresh_stickers），到了就重画格子。
func _build_stickers(parent: Control) -> void:
	var box := CenterContainer.new()
	box.name = "ChatStickerBox"
	box.hide()
	parent.add_child(box)
	_sticker_box = box
	_rebuild_stickers()
	ChatService.stickers_changed.connect(_rebuild_stickers)
	ChatService.refresh_stickers(true)


func _rebuild_stickers() -> void:
	if _sticker_box == null or not is_instance_valid(_sticker_box):
		return
	for child in _sticker_box.get_children():
		_sticker_box.remove_child(child)
		child.queue_free()
	var columns := maxi(1, int((minf(BAR_WIDTH, get_viewport_rect().size.x) - 80.0)
		/ (StickerPicker.CELL + Tokens.GAP_S)))
	_sticker_box.add_child(StickerPicker.build_grid(ChatService.usable_stickers, _send_sticker,
		func(_sticker_id: int) -> void:
			_show_error(_text("还没有解锁这个表情（活动、邮件里能拿到）。",
				"Locked — unlock it from events or the mailbox.")),
		columns))


func _toggle_stickers() -> void:
	if _sticker_box == null:
		return
	_sticker_box.visible = not _sticker_box.visible
	if _sticker_box.visible:
		_input.release_focus()
		if _phrase_grid != null:
			_phrase_grid.hide()
	else:
		_input.grab_focus()
	_queue_ios_layout()


func _send_sticker(sticker_id: int) -> void:
	if not _on_sticker.is_valid():
		return
	var reason := str(_on_sticker.call(sticker_id))
	if reason.is_empty():
		_close()
		return
	_show_error(reason)


func _exit_tree() -> void:
	if ChatService.stickers_changed.is_connected(_rebuild_stickers):
		ChatService.stickers_changed.disconnect(_rebuild_stickers)


func _submit() -> void:
	if not _on_submit.is_valid():
		_close()
		return
	var reason := str(_on_submit.call(_input.text))
	if reason.is_empty():
		_close()
		return
	_show_error(reason)


# 录音上传完了（文件已经在账号服务器上），把编号交给调用方去发。
# 发出去就收起输入条：录完语音还留着一个空输入框在屏幕顶上，玩家不知道它为什么还在。
func _on_voice_clip_ready(clip: Dictionary) -> void:
	if not _on_voice.is_valid():
		return
	var reason := str(_on_voice.call(clip))
	if reason.is_empty():
		_close()
		return
	_show_error(reason)


func _show_error(message: String) -> void:
	_error.text = message
	_error.visible = not message.is_empty()


func _on_scope_button_pressed() -> void:
	if _on_scope_pressed.is_valid():
		_on_scope_pressed.call()
	if _scope_button != null and _scope_text.is_valid():
		_scope_button.text = str(_scope_text.call())
	# 展开短语时保持软键盘收起，方便点选短语。
	if _phrase_grid == null or not _phrase_grid.visible:
		_input.grab_focus()


func _close() -> void:
	ModalStack.pop(MODAL_ID)


func _button(label_text: String, on_press: Callable) -> Button:
	var button := ACTION_BUTTON.instantiate() as Button
	button.text = label_text
	button.custom_minimum_size = Vector2(120, Tokens.TOUCH_MIN)
	button.size_flags_horizontal = Control.SIZE_FILL
	button.pressed.connect(on_press)
	return button


func _text(zh: String, en: String) -> String:
	return en if TranslationServer.get_locale().begins_with("en") else zh
