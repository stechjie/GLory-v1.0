extends RefCounted

# 聊天表情的选择格子与气泡（2026-11-30，docs/聊天系统设计.md「表情」一节）。
#
# 四个渠道共用这一份：私聊、世界频道（弹出一块面板）、房间大厅与摆放界面（嵌在 ChatInputBar 里）。
# 渠道不同、长得必须一样 —— 同 VoiceClipBubble 的理由。
#
# 🔴 按钮一律实例化 GloryActionButton.tscn，不写 Button.new() / TextureButton.new()
# （V3 P1-08 棘轮按子串数，「TextureButton.new()」也会被算进去，见 tools/procedural_ui_ratchet_check.gd）。
#
# 「哪些能用」由调用方给（ChatService.usable_stickers，从 /v1/me/stickers 拉的）：
# 清单里有、能用列表里没有 = 锁着，画成半透明、点了只提示「还没有解锁」，不发出去。
# 服务端一样会拒（backend/app/stickers.py 的 require_usable），这里只是让人别白点一下。

const StickerCatalog := preload("res://scripts/multiplayer/StickerCatalog.gd")
const Tokens := preload("res://ui/theme/GloryTokens.gd")
const Kit := preload("res://ui/theme/ParchmentKit.gd")
const Theming := preload("res://ui/theme/GloryTheme.gd")
const ACTION_BUTTON := preload("res://ui/components/GloryActionButton.tscn")

const POPUP_MODAL_ID := "chat_sticker_picker"
# 高于页面级面板（40），低于 DialogService（100）—— 同 ChatInputBar。
const POPUP_PRIORITY := 50
# 格子里一个表情多大。手指要点得中：不小于 Tokens.TOUCH_MIN。
const CELL := 72.0
# 消息里的大表情多大（私聊 / 世界频道）。
const BUBBLE_SIZE := 96.0


# 一格一格的表情按钮。on_pick(sticker_id) 只在**能用**的那几个上触发；
# on_locked(sticker_id) 在点了锁着的那个时触发（调用方决定怎么提示）。
static func build_grid(usable: Array[int], on_pick: Callable, on_locked: Callable = Callable(),
		columns: int = 6, cell: float = CELL) -> GridContainer:
	var grid := GridContainer.new()
	grid.name = "StickerGrid"
	grid.columns = maxi(1, columns)
	grid.add_theme_constant_override("h_separation", Tokens.GAP_S)
	grid.add_theme_constant_override("v_separation", Tokens.GAP_S)
	for sticker_id in StickerCatalog.ids():
		grid.add_child(_cell(sticker_id, usable.has(sticker_id), on_pick, on_locked, cell))
	return grid


static func _cell(sticker_id: int, unlocked: bool, on_pick: Callable, on_locked: Callable,
		cell: float) -> Button:
	var en := _is_en()
	var button := ACTION_BUTTON.instantiate() as Button
	button.name = "Sticker%d" % sticker_id
	button.text = ""
	button.custom_minimum_size = Vector2(cell, cell)
	button.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	button.theme_type_variation = Theming.VARIATION_GHOST
	button.icon = StickerCatalog.texture(sticker_id)
	button.expand_icon = true
	button.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
	button.vertical_icon_alignment = VERTICAL_ALIGNMENT_CENTER
	if button.icon == null:
		# 图读不到（包里少了这张）：至少写着名字，别留一个空按钮。
		button.text = StickerCatalog.display_name(sticker_id, en)
	var shown_name := StickerCatalog.display_name(sticker_id, en)
	button.tooltip_text = shown_name if unlocked else (
		("%s (locked)" % shown_name) if en else ("%s（未解锁）" % shown_name))
	button.accessibility_name = button.tooltip_text
	button.set_meta("sticker_id", sticker_id)
	button.set_meta("unlocked", unlocked)
	if not unlocked:
		button.modulate = Color(1, 1, 1, 0.35)
	button.pressed.connect(func() -> void:
		if unlocked:
			if on_pick.is_valid():
				on_pick.call(sticker_id)
		elif on_locked.is_valid():
			on_locked.call(sticker_id))
	return button


# 弹出一块表情面板（私聊、世界频道用）。点外面收起；挑了一个就收起并调 on_pick。
# 打开时顺手拉一次「我能用哪些」：刚领了邮件附件的人不用重开游戏。
static func present(owner: Node, on_pick: Callable) -> void:
	if ModalStack.has(POPUP_MODAL_ID):
		return
	var en := _is_en()
	var sheet := PanelContainer.new()
	sheet.name = "StickerPickerSheet"
	sheet.theme = Kit.theme()
	sheet.add_theme_stylebox_override("panel", Kit.box("panel"))
	var view := owner.get_viewport().get_visible_rect().size if owner.is_inside_tree() else Vector2(1280, 720)
	var width := minf(560.0, view.x - Tokens.PAD * 2.0)
	sheet.anchor_left = 0.5
	sheet.anchor_right = 0.5
	sheet.anchor_top = 0.5
	sheet.anchor_bottom = 0.5
	sheet.offset_left = -width * 0.5
	sheet.offset_right = width * 0.5
	sheet.grow_vertical = Control.GROW_DIRECTION_BOTH
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", Tokens.GAP_S)
	sheet.add_child(col)
	var title := Label.new()
	title.text = "Stickers" if en else "表情"
	title.add_theme_font_size_override("font_size", Tokens.FONT_BUTTON)
	title.add_theme_color_override("font_color", Kit.INK)
	col.add_child(title)
	var hint := Label.new()
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.add_theme_font_size_override("font_size", Tokens.FONT_CAPTION)
	hint.add_theme_color_override("font_color", Kit.INK_SOFT)
	hint.visible = false
	var holder := CenterContainer.new()
	col.add_child(holder)
	col.add_child(hint)
	var columns := maxi(1, int((width - 64.0) / (CELL + Tokens.GAP_S)))
	var pick := func(sticker_id: int) -> void:
		ModalStack.pop(POPUP_MODAL_ID)
		on_pick.call(sticker_id)
	var locked := func(_sticker_id: int) -> void:
		hint.text = "Locked — unlock it from events or the mailbox." if en \
			else "还没有解锁这个表情（活动、邮件里能拿到）。"
		hint.visible = true
	var rebuild := func() -> void:
		for child in holder.get_children():
			holder.remove_child(child)
			child.queue_free()
		holder.add_child(build_grid(ChatService.usable_stickers, pick, locked, columns))
	rebuild.call()
	var cancel := ACTION_BUTTON.instantiate() as Button
	cancel.text = "Cancel" if en else "取消"
	cancel.theme_type_variation = Theming.VARIATION_GHOST
	cancel.custom_minimum_size = Vector2(0, Tokens.TOUCH_MIN)
	cancel.size_flags_horizontal = Control.SIZE_FILL
	cancel.pressed.connect(func() -> void: ModalStack.pop(POPUP_MODAL_ID))
	col.add_child(cancel)
	# 能用列表到了（第一次打开、或者刚解锁）就重画格子。面板关掉时断开 —— ChatService 活得比它久。
	var on_changed := func() -> void:
		if is_instance_valid(holder):
			rebuild.call()
	ChatService.stickers_changed.connect(on_changed)
	sheet.tree_exiting.connect(func() -> void:
		if ChatService.stickers_changed.is_connected(on_changed):
			ChatService.stickers_changed.disconnect(on_changed))
	ModalStack.push(sheet, {"id": POPUP_MODAL_ID, "owner": owner, "priority": POPUP_PRIORITY,
		"dismiss_on_backdrop": true})
	ChatService.refresh_stickers(true)


# 消息里的那一个大表情（私聊、世界频道）。图读不到就退回一行字「[表情：开心]」。
static func bubble(sticker_id: int, size: float = BUBBLE_SIZE) -> Control:
	var texture := StickerCatalog.texture(sticker_id)
	if texture == null:
		var label := Label.new()
		label.text = StickerCatalog.label(sticker_id, _is_en())
		label.add_theme_color_override("font_color", Kit.INK)
		return label
	var rect := TextureRect.new()
	rect.name = "StickerImage"
	rect.texture = texture
	rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	rect.custom_minimum_size = Vector2(size, size)
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rect.tooltip_text = StickerCatalog.display_name(sticker_id, _is_en())
	return rect


static func _is_en() -> bool:
	return TranslationServer.get_locale().begins_with("en")
