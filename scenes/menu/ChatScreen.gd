extends Control

# 私聊界面（docs/聊天系统设计.md 批次 C，第六节「方案一」）。
#
# 入口两个：主菜单左侧「聊天」按钮（此前是「敬请期待」），好友列表每一行的「私聊」。
# 顶上两个页签：世界频道（批次 E，2026-09-27，scenes/menu/WorldChatPanel.gd）/ 私聊。
# 私聊页左栏是**全部好友** —— 聊过的按最后一条消息排前面、带未读红点，没聊过的排后面，
# 所以这里兼做选人。右边是消息区。红点只属于私聊（世界频道一直有人说话，挂红点会永远亮着）。
#
# ## 四条纪律
#
# 1. **昵称永远和好友码一起显示**，只走 AccountManager.display_name()（同好友界面）。
# 2. **正确性靠游标，不靠推送。** 推送只是「快」：打开会话时全量拉一次，
#    WebSocket 重连之后按 after=<最后一条> 补拉。推送漏了只会晚到，不会丢。
# 3. **按钮不用 Button.new()**，一律实例化 ui/components/GloryActionButton.tscn ——
#    V3 P1-08 的棘轮盯着业务代码里自绘按钮的数量，只能降不能涨。
# 4. **被顶号时不自动重连。** 显示原因 +「在本设备重新连接」，玩家亲手点才连 ——
#    自动再连会让两台设备无限互踢。

signal back_requested
# 打开公开资料并记录返回时的聊天页签与会话。
signal profile_requested(friend_code: String, tab: String, conversation: String)
# 私人消息里的房间邀请点了「立即参与」。Main 复用已有的加入流程
# （先回主菜单再连，见 Main._join_room_by_id 的注释 —— 那里才有「连接中」与失败提示）。
signal join_room_requested(room_id: int)
# 10.07 第 10 条：私人消息里的**组队邀请**点了「加入」。Main 开队伍大厅并 join 这支队伍。
#
# ★★ 10.11 第 6 条 d：这个信号原来**全仓没有任何接收者**（只有这里的声明与一处 emit），
#   也就是说点「加入」什么都不会发生 —— 正是用户报的「好像未实现，点击无反应」。
#   现在由 Main._show_chat_screen 接到 `_join_party_by_id`。
#
# `mode`（casual / ranked）与 party_id 一起带出去：开大厅要调
# `PartyLobby.configure(mode, invite_id)`，而 mode 只存在这条邀请的 payload 里
# （服务端落消息时写进去的，见 backend/app/routes/party.py）。取不到时是空串，
# 由 Main 兜底成 casual。
signal join_party_requested(party_id: String, mode: String)

const WorldChatPanel := preload("res://scenes/menu/WorldChatPanel.gd")
# 房间邀请（bug提交和修复.docx 第 2 条）：失效判据、文案、限流全在那一份纯逻辑里，
# 界面只负责把 payload 里的房间号读出来 + 把「邀请已过时」丢给全局 toast。
const RoomInvite := preload("res://scripts/multiplayer/RoomInvite.gd")
# 语音消息（2026-10-11）。气泡与「按住说话」三个渠道共用，见 docs/聊天系统设计.md。
const VoiceBubble := preload("res://ui/components/VoiceClipBubble.gd")
const VoiceRecordButton := preload("res://ui/components/VoiceRecordButton.gd")
# 聊天表情（2026-11-30）：选择面板与消息里的大表情，四个渠道共用。
const StickerPicker := preload("res://ui/components/StickerPicker.gd")
const StickerCatalog := preload("res://scripts/multiplayer/StickerCatalog.gd")
const GloryToastScript := preload("res://ui/components/GloryToast.gd")
const TAB_WORLD := "world"
const TAB_DM := "dm"

const Tokens := preload("res://ui/theme/GloryTokens.gd")
const Theming := preload("res://ui/theme/GloryTheme.gd")
const Catalog := preload("res://scripts/account/AvatarCatalog.gd")
const ACTION_BUTTON := preload("res://ui/components/GloryActionButton.tscn")
# 11.11 换成羊皮纸风（ui/theme/ParchmentKit.gd），背景用好友营地那张。
const Kit := preload("res://ui/theme/ParchmentKit.gd")
const UiJuice := preload("res://ui/theme/UiJuice.gd")
const ONLINE_COLOR := Color("2f7d45")
const MUTED_COLOR := Color("8c7a66")
const SECTION_COLOR := Color("8a4b12")
const BAD_COLOR := Color("a3271a")

const LIST_WIDTH := 332.0
const ROW_HEIGHT := 84.0
const AVATAR_SIZE := 46.0
# 标题栏左右两侧等宽：左边是返回按钮，右边垫同样宽的空白，标题才在正中。
const HEADER_SIDE_WIDTH := 120.0
# 气泡最宽占消息区的多少。再宽就看不出「谁说的」—— 左右对齐靠留白才读得出来。
const BUBBLE_MAX_RATIO := 0.62
# 离底部多近算「正看着最新消息」。在这个范围内来了新消息就跟着滚到底；
# 往上翻历史的时候不跟 —— 否则每来一条都会把人拽回底部。
const STICK_TO_BOTTOM_PX := 64.0
const TouchScrollContainer := preload("res://ui/components/TouchScrollContainer.gd")

var _focus_code := ""
var _tab := ""
var _dm_shell: Control
var _world_panel: WorldChatPanel
var _tab_world: Button
var _tab_dm: Button
var _dm_tab_dot: Label
var _chats: Array = []
var _open_code := ""
var _voice_target_code := ""
# 当前会话的消息。已确认的按 message_id 升序；发送中 / 发送失败的排在最后，按本地序号。
var _messages: Array[Dictionary] = []
var _local_seq := 0
var _list_loading := false

var _list_box: VBoxContainer
var _friend_count_label: Label
var _status_label: Label
var _notice_label: Label
var _peer_label: Label
var _peer_code_label: Label
var _peer_avatar: TextureButton
var _kicked_bar: Control
var _msg_scroll: ScrollContainer
var _msg_box: VBoxContainer
var _input: LineEdit
var _send_button: Button
var _voice_button: Control = null
var _sticker_button: Button = null


# 从好友列表进来时带上对方的好友码，打开就定位到那个会话（私聊页签）。
# tab：从资料页返回时指定回到哪个页签；都没给就回到上次停留的（ChatService.last_chat_tab）。
func configure(focus_code: String, tab: String = "") -> void:
	_focus_code = "" if focus_code.is_empty() else AccountManager.normalize_friend_code(focus_code)
	if not _focus_code.is_empty():
		_tab = TAB_DM
	elif tab in [TAB_WORLD, TAB_DM]:
		_tab = tab


func _ready() -> void:
	theme = Kit.theme()
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_build()
	_show_tab(_tab if not _tab.is_empty() else ChatService.last_chat_tab)
	ChatService.dm_received.connect(_on_dm_received)
	ChatService.unread_changed.connect(_on_unread_changed)
	ChatService.kicked_changed.connect(_on_kicked_changed)
	RealtimeService.connection_changed.connect(_on_connection_changed)
	_on_kicked_changed(ChatService.kicked)
	_render_messages()
	await _reload_list()
	if not _focus_code.is_empty() and is_inside_tree():
		await _open(_focus_code)


func _exit_tree() -> void:
	# ChatService / RealtimeService 是 autoload，活得比这个界面久 —— 连接必须显式断开，
	# 否则界面关掉之后，回调还会打到一个已经不在树上的节点。
	ChatService.set_open_conversation("")
	if ChatService.dm_received.is_connected(_on_dm_received):
		ChatService.dm_received.disconnect(_on_dm_received)
	if ChatService.unread_changed.is_connected(_on_unread_changed):
		ChatService.unread_changed.disconnect(_on_unread_changed)
	if ChatService.kicked_changed.is_connected(_on_kicked_changed):
		ChatService.kicked_changed.disconnect(_on_kicked_changed)
	if RealtimeService.connection_changed.is_connected(_on_connection_changed):
		RealtimeService.connection_changed.disconnect(_on_connection_changed)


# --- 骨架 ---------------------------------------------------------------------


func _build() -> void:
	Kit.backdrop(self, "friends_camp")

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

	_notice_label = Label.new()
	_notice_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	# 提示条压在背景上，不在羊皮纸里：浅色字 + 深描边
	Kit.on_backdrop(_notice_label)
	_notice_label.visible = false
	root.add_child(_notice_label)

	# 世界频道页签（WorldChatPanel）。**建的时候先藏着**：它一露出来就会去订阅、拉消息，
	# 要是先露出来再被 _show_tab 藏回去，等于白订一次、白拉一次。
	_world_panel = WorldChatPanel.new()
	_world_panel.visible = false
	_world_panel.profile_requested.connect(func(code: String) -> void: profile_requested.emit(code, TAB_WORLD, ""))
	root.add_child(_world_panel)

	# 好友与对话属于同一个通讯面板。统一外框比两个并排的金边黑框更像游戏内设施，
	# 中间只留一条低对比度分隔线，让注意力落在玩家与消息上。
	var shell := PanelContainer.new()
	shell.size_flags_vertical = Control.SIZE_EXPAND_FILL
	shell.add_theme_stylebox_override("panel", Tokens.panel_box(
		Color(0, 0, 0, 0), Color(0, 0, 0, 0), 0))
	shell.visible = false
	root.add_child(shell)
	_dm_shell = shell

	var body := HBoxContainer.new()
	body.add_theme_constant_override("separation", Tokens.GAP_S)
	shell.add_child(body)
	body.add_child(_list_panel())

	var divider := ColorRect.new()
	divider.custom_minimum_size = Vector2(1, 0)
	divider.color = Color(0, 0, 0, 0)
	divider.mouse_filter = Control.MOUSE_FILTER_IGNORE
	body.add_child(divider)
	body.add_child(_conversation_panel())
	UiJuice.pop_in([header, _world_panel, shell], 0.0, 0.07, 0.92)


func _header() -> Control:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", Tokens.GAP_M)
	var back := Kit.back_button(func() -> void: back_requested.emit())
	row.add_child(back)

	# 标题的位置就是两个卷轴页签（居中）。私聊页签右上角挂未读红点 —— 只跟 ChatService 走。
	var tabs := HBoxContainer.new()
	tabs.alignment = BoxContainer.ALIGNMENT_CENTER
	tabs.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tabs.add_theme_constant_override("separation", Tokens.GAP_M)
	row.add_child(tabs)
	_tab_world = _button(_text("世界频道", "World"), func() -> void: _show_tab(TAB_WORLD))
	Kit.style_tab(_tab_world, 58.0, 22)
	_tab_world.name = "ChatTabWorld"
	tabs.add_child(_tab_world)
	_tab_dm = _button(_text("好友私聊", "Friend Chat"), func() -> void: _show_tab(TAB_DM))
	Kit.style_tab(_tab_dm, 58.0, 22)
	_tab_dm.name = "ChatTabDm"
	tabs.add_child(_tab_dm)
	_dm_tab_dot = Label.new()
	_dm_tab_dot.text = "●"
	_dm_tab_dot.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_dm_tab_dot.add_theme_color_override("font_color", Tokens.UNREAD_DOT)
	_tab_dm.add_child(_dm_tab_dot)
	_dm_tab_dot.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	_dm_tab_dot.position.x -= 34
	_dm_tab_dot.visible = ChatService.any_unread()

	# 右边垫一块与返回按钮等宽的空白 —— 否则页签会随右边有没有东西左右漂。
	var spacer := Control.new()
	spacer.custom_minimum_size = Vector2(back.custom_minimum_size.x, 0)
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(spacer)
	return row


func _list_panel() -> Control:
	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(LIST_WIDTH, 0)
	panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	panel.add_theme_stylebox_override("panel", Kit.box("panel"))

	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", Tokens.GAP_S)
	panel.add_child(col)

	var list_head := HBoxContainer.new()
	list_head.custom_minimum_size = Vector2(0, Tokens.TOUCH_MIN)
	col.add_child(list_head)

	var list_title := Label.new()
	list_title.text = _text("好友", "Friends")
	list_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	list_title.add_theme_font_size_override("font_size", Tokens.FONT_BUTTON)
	list_title.add_theme_color_override("font_color", SECTION_COLOR)
	list_head.add_child(list_title)

	_friend_count_label = Label.new()
	_friend_count_label.add_theme_font_size_override("font_size", Tokens.FONT_CAPTION)
	_friend_count_label.add_theme_color_override("font_color", Kit.INK_SOFT)
	list_head.add_child(_friend_count_label)

	var scroll := TouchScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	col.add_child(scroll)

	_list_box = VBoxContainer.new()
	_list_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list_box.add_theme_constant_override("separation", Tokens.GAP_S)
	scroll.add_child(_list_box)

	# 隐私义务：保留规则必须出现在玩家看得到的地方（设计文档第三节）。
	var retention := Label.new()
	retention.text = _text(
		"ⓘ 最近 %d 条 · 解除好友后最多保留 30 天" % ChatService.HISTORY_LIMIT,
		"ⓘ Latest %d · kept for 30 days" % ChatService.HISTORY_LIMIT)
	retention.tooltip_text = _text(
		"与每位好友只保留最近 %d 条消息；解除好友后，记录最多再保留 30 天。" % ChatService.HISTORY_LIMIT,
		"Only your latest %d messages with each friend are kept; after unfriending, they are kept for at most 30 more days." % ChatService.HISTORY_LIMIT)
	retention.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	retention.add_theme_font_size_override("font_size", Tokens.FONT_CAPTION)
	retention.add_theme_color_override("font_color", MUTED_COLOR)
	col.add_child(retention)
	return panel


func _conversation_panel() -> Control:
	var panel := PanelContainer.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	panel.add_theme_stylebox_override("panel", Kit.box("panel"))

	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", Tokens.GAP_S)
	panel.add_child(col)

	# 顶上一行：在跟谁聊 + 连接状态。状态放这里而不是标题栏 ——
	# 它说的是「这段对话的新消息会不会实时出现」，挨着对话才读得懂。
	var head_panel := PanelContainer.new()
	head_panel.custom_minimum_size = Vector2(0, 64)
	head_panel.add_theme_stylebox_override("panel", Kit.row_box())
	col.add_child(head_panel)

	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", Tokens.GAP_S)
	head_panel.add_child(head)

	_peer_avatar = _profile_avatar_button(func() -> void: _open_peer_profile(_open_code))
	_peer_avatar.custom_minimum_size = Vector2(AVATAR_SIZE, AVATAR_SIZE)
	head.add_child(_peer_avatar)

	var identity := VBoxContainer.new()
	identity.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	identity.add_theme_constant_override("separation", 0)
	head.add_child(identity)

	_peer_label = Label.new()
	_peer_label.clip_text = true
	_peer_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_peer_label.add_theme_font_size_override("font_size", Tokens.FONT_BUTTON)
	_peer_label.add_theme_color_override("font_color", Kit.INK)
	identity.add_child(_peer_label)

	_peer_code_label = Label.new()
	_peer_code_label.clip_text = true
	_peer_code_label.add_theme_font_size_override("font_size", Tokens.FONT_CAPTION)
	_peer_code_label.add_theme_color_override("font_color", MUTED_COLOR)
	identity.add_child(_peer_code_label)

	_status_label = Label.new()
	_status_label.add_theme_font_size_override("font_size", Tokens.FONT_CAPTION)
	_status_label.add_theme_color_override("font_color", Kit.INK_SOFT)
	head.add_child(_status_label)

	_kicked_bar = _build_kicked_bar()
	col.add_child(_kicked_bar)

	var message_well := PanelContainer.new()
	message_well.size_flags_vertical = Control.SIZE_EXPAND_FILL
	message_well.add_theme_stylebox_override("panel", StyleBoxEmpty.new())
	col.add_child(message_well)

	_msg_scroll = TouchScrollContainer.new()
	_msg_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_msg_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	message_well.add_child(_msg_scroll)

	_msg_box = VBoxContainer.new()
	_msg_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_msg_box.add_theme_constant_override("separation", Tokens.GAP_S)
	_msg_scroll.add_child(_msg_box)

	var composer := PanelContainer.new()
	composer.add_theme_stylebox_override("panel", StyleBoxEmpty.new())
	col.add_child(composer)

	var input_row := HBoxContainer.new()
	input_row.add_theme_constant_override("separation", Tokens.GAP_S)
	composer.add_child(input_row)

	_input = LineEdit.new()
	_input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_input.custom_minimum_size = Vector2(0, Tokens.TOUCH_MIN)
	# 与服务端 text_guard.CHAT_MAX 同一个数（tools/chat_check.gd 钉着，不许写死）。
	_input.max_length = ChatService.MAX_BODY_CHARS
	_input.placeholder_text = _text("说点什么…", "Say something…")
	_input.text_submitted.connect(func(_submitted: String) -> void: _on_send_pressed())
	input_row.add_child(_input)

	_voice_button = VoiceRecordButton.create(VoiceClipService.SCOPE_PRIVATE)
	_voice_button.clip_ready.connect(_on_voice_clip_ready)
	_voice_button.text_ready.connect(_on_voice_text_ready)
	_voice_button.recording_started.connect(func() -> void: _voice_target_code = _open_code)
	_voice_button.failed.connect(_on_voice_failed)
	input_row.add_child(_voice_button)

	# 聊天表情（2026-11-30）：点开一块表情面板，挑一个就发。
	_sticker_button = _button(_text("表情", "Stickers"), func() -> void:
		if not _open_code.is_empty() and not ChatService.kicked:
			StickerPicker.present(self, _on_sticker_picked))
	_sticker_button.name = "ChatStickerButton"
	_sticker_button.theme_type_variation = Theming.VARIATION_GHOST
	_sticker_button.custom_minimum_size = Vector2(96, Tokens.TOUCH_MIN)
	input_row.add_child(_sticker_button)

	_send_button = _button(_text("发送", "Send"), _on_send_pressed)
	_send_button.theme_type_variation = Theming.VARIATION_PRIMARY
	_send_button.custom_minimum_size = Vector2(104, Tokens.TOUCH_MIN)
	input_row.add_child(_send_button)
	return panel


func _build_kicked_bar() -> Control:
	var panel := PanelContainer.new()
	panel.visible = false
	panel.add_theme_stylebox_override("panel", Kit.row_box())

	var bar := HBoxContainer.new()
	bar.add_theme_constant_override("separation", Tokens.GAP_S)
	panel.add_child(bar)

	var icon := Label.new()
	icon.text = "!"
	icon.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	icon.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	icon.custom_minimum_size = Vector2(Tokens.TOUCH_MIN, Tokens.TOUCH_MIN)
	icon.add_theme_font_size_override("font_size", Tokens.FONT_TITLE)
	icon.add_theme_color_override("font_color", SECTION_COLOR)
	bar.add_child(icon)

	var reason := Label.new()
	# 说清楚是**什么事**，不是「连接已断开」这种什么都没说的话（设计文档第五节）。
	reason.text = _text(
		"你的账号在另一台设备上登录了，这里的聊天已断开。",
		"Your account signed in on another device, so chat here was disconnected.")
	reason.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	reason.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	reason.add_theme_color_override("font_color", SECTION_COLOR)
	bar.add_child(reason)

	# 这一下会把另一台设备顶下线 —— 所以只能是玩家亲手点。
	var reconnect := _button(_text("在本设备重新连接", "Reconnect here"),
		func() -> void: ChatService.reconnect_here())
	reconnect.theme_type_variation = Theming.VARIATION_PRIMARY
	bar.add_child(reconnect)
	return panel


# --- 数据 ---------------------------------------------------------------------


func _reload_list() -> void:
	if _list_loading:
		return
	_list_loading = true
	var result: Dictionary = await AccountManager.fetch_chats()
	_list_loading = false
	if not is_inside_tree():
		return
	if int(result.get("code", 0)) / 100 != 2:
		_set_notice(str(result.get("error", _text("加载失败", "Failed to load"))), true)
		return
	_chats = (result.get("body", {}) as Dictionary).get("chats", [])
	# 顺手用服务端的列表对一次红点的账（以服务端为准）。
	ChatService.apply_chat_list(_chats)
	_render_list()
	_update_peer_label()


func _open(code: String) -> void:
	if code.is_empty():
		return
	_open_code = code
	ChatService.set_open_conversation(code)
	_messages.clear()
	_set_notice("", false)
	_update_peer_label()
	_render_list()
	_render_messages()
	await _fetch_messages(true)


# full=true：打开会话时全量拉最近 HISTORY_LIMIT 条。
# full=false：WebSocket 重连之后按游标补拉 —— 断线期间的推送全漏了，只能靠它。
func _fetch_messages(full: bool) -> void:
	var code := _open_code
	if code.is_empty():
		return
	var after := 0 if full else _last_confirmed_id()
	var result: Dictionary = await AccountManager.fetch_chat_messages(code, after)
	if not is_inside_tree() or code != _open_code:
		return  # 等的时候切走了，这批结果已经不属于当前界面
	if int(result.get("code", 0)) / 100 != 2:
		_set_notice(str(result.get("error", _text("加载失败", "Failed to load"))), true)
		return
	_merge((result.get("body", {}) as Dictionary).get("messages", []))
	_render_messages(full)
	_mark_latest_read()


func _merge(incoming: Array) -> void:
	var known := {}
	for msg in _messages:
		var known_id := int(msg.get("message_id", 0))
		if known_id > 0:
			known[known_id] = true
	for raw in incoming:
		if not (raw is Dictionary):
			continue
		var incoming_id := int((raw as Dictionary).get("message_id", 0))
		# 推送与补拉可能送来同一条，按 message_id 去重。
		if incoming_id <= 0 or known.has(incoming_id):
			continue
		known[incoming_id] = true
		var msg := (raw as Dictionary).duplicate()
		msg["state"] = "sent"
		_messages.append(msg)
	_messages.sort_custom(_before)
	# 与服务端一样只留 HISTORY_LIMIT 条已确认的（发送中 / 失败的另算，排在末尾）。
	var confirmed := 0
	for msg in _messages:
		if int(msg.get("message_id", 0)) > 0:
			confirmed += 1
	while confirmed > ChatService.HISTORY_LIMIT:
		_messages.remove_at(0)
		confirmed -= 1


# 已确认的按 message_id 升序在前；发送中 / 失败的按本地序号排在最后。
func _before(a: Dictionary, b: Dictionary) -> bool:
	var ia := int(a.get("message_id", 0))
	var ib := int(b.get("message_id", 0))
	if (ia > 0) != (ib > 0):
		return ia > 0
	if ia > 0:
		return ia < ib
	return int(a.get("seq", 0)) < int(b.get("seq", 0))


func _last_confirmed_id() -> int:
	var best := 0
	for msg in _messages:
		best = maxi(best, int(msg.get("message_id", 0)))
	return best


func _mark_latest_read() -> void:
	var last := _last_confirmed_id()
	if last > 0 and not _open_code.is_empty():
		ChatService.mark_read(_open_code, last)


# 左栏那一行的「最后一条」跟着更新并挪到最前面 —— 不必为此再拉一次列表。
func _note_last_message(code: String, msg: Dictionary) -> void:
	for i in _chats.size():
		var entry: Variant = _chats[i]
		if entry is Dictionary and str((entry as Dictionary).get("friend_code", "")) == code:
			var updated := (entry as Dictionary).duplicate()
			updated["last_message"] = {
				"message_id": int(msg.get("message_id", 0)),
				"from_me": bool(msg.get("from_me", false)),
				"body": str(msg.get("body", "")),
				"created_at": str(msg.get("created_at", "")),
				# 表情（2026-11-30）要靠 kind / payload 才能按当前语言显示「[Sticker: Happy]」。
				"kind": str(msg.get("kind", "text")),
				"payload": msg.get("payload"),
			}
			_chats.remove_at(i)
			_chats.push_front(updated)
			_render_list()
			return
	# 列表里没有这个人（比如打开界面之后才成为好友的）：整体重拉。
	_reload_list()


# --- 发送 ---------------------------------------------------------------------


func _on_send_pressed() -> void:
	if _open_code.is_empty() or ChatService.kicked or _input == null:
		return
	var text := _input.text.strip_edges()
	if text.is_empty():
		return
	_input.text = ""
	_local_seq += 1
	var msg := {
		"message_id": 0,
		"from_me": true,
		"body": text,
		"created_at": "",
		"state": "pending",
		"seq": _local_seq,
		# 重发时**原样复用** —— 服务端靠它认出重发，对方不会收到两条。
		"client_msg_id": ChatService.new_client_msg_id(),
	}
	_messages.append(msg)
	_render_messages(true)
	await _deliver(msg)


# 表情面板里挑了一个（2026-11-30）。同文字：先放一条「发送中」，再发；失败了气泡旁边有「重发」。
func _on_sticker_picked(sticker_id: int) -> void:
	if _open_code.is_empty() or ChatService.kicked:
		return
	_local_seq += 1
	var msg := {
		"message_id": 0,
		"from_me": true,
		"body": "",
		"kind": ChatService.STICKER_KIND,
		"payload": {"sticker_id": sticker_id},
		"created_at": "",
		"state": "pending",
		"seq": _local_seq,
		"client_msg_id": ChatService.new_client_msg_id(),
	}
	_messages.append(msg)
	_render_messages(true)
	await _deliver(msg)


func _deliver(msg: Dictionary) -> void:
	# 被顶号时这台设备不再发。输入框已经禁用、「重发」也藏了，这里是兜底 ——
	# 第一版漏了它，出图时看到被顶号状态下「重发」照样能点。
	if ChatService.kicked:
		return
	var code := _open_code
	msg["state"] = "pending"
	_render_messages()
	# 表情（2026-11-30）也走这里，「重发」才和文字一样能用：kind / payload 原样带上，body 留空（服务端写）。
	var sticker_id := ChatService.sticker_of(msg)
	var result: Dictionary = await AccountManager.send_chat_message(
		code, str(msg.get("body", "")), str(msg.get("client_msg_id", "")),
		ChatService.STICKER_KIND if sticker_id > 0 else "",
		{"sticker_id": sticker_id} if sticker_id > 0 else {})
	if not is_inside_tree():
		return
	if int(result.get("code", 0)) / 100 == 2:
		var server: Dictionary = (result.get("body", {}) as Dictionary).get("message", {})
		msg["message_id"] = int(server.get("message_id", 0))
		# 显示**存下来的**版本（服务端会把换行压成空格等），不是自己发的原文。
		msg["body"] = str(server.get("body", msg.get("body", "")))
		msg["created_at"] = str(server.get("created_at", ""))
		msg["state"] = "sent"
		_note_last_message(code, msg)
	else:
		msg["state"] = "failed"
		msg["error"] = str(result.get("error", _text("网络错误", "Network error")))
	if code == _open_code:
		_messages.sort_custom(_before)
		_render_messages()


# --- 推送与连接 ---------------------------------------------------------------


func _on_dm_received(code: String, message: Dictionary) -> void:
	_note_last_message(code, message)
	if code != _open_code:
		return
	_merge([message])
	_render_messages()
	_mark_latest_read()


func _on_unread_changed(any_unread: bool) -> void:
	if _dm_tab_dot != null:
		_dm_tab_dot.visible = any_unread
	_render_list()


# 切页签。世界频道的订阅 / 退订跟着 WorldChatPanel 的显隐走（见那边的 _on_visibility_changed）。
func _show_tab(tab: String) -> void:
	_tab = tab if tab in [TAB_WORLD, TAB_DM] else TAB_WORLD
	ChatService.last_chat_tab = _tab
	var world := _tab == TAB_WORLD
	_dm_shell.visible = not world
	_world_panel.visible = world
	_tab_world.set_pressed_no_signal(world)
	_tab_dm.set_pressed_no_signal(not world)
	# 私聊页的提示（加载失败之类）不带到世界频道那边去。
	_set_notice("", false)


func _on_connection_changed(_state: int) -> void:
	_refresh_status()
	if not RealtimeService.is_online():
		return
	# 重连成功：断线期间的推送全漏了，按游标补拉（正确性靠游标，不靠推送）。
	if not _open_code.is_empty():
		await _fetch_messages(false)
	if is_inside_tree():
		await _reload_list()


func _on_kicked_changed(kicked: bool) -> void:
	if _kicked_bar != null:
		_kicked_bar.visible = kicked
	_refresh_status()
	_refresh_input()
	# 失败消息旁边的「重发」也要跟着藏起来 / 露出来（见 _bubble）。
	_render_messages()


func _refresh_status() -> void:
	if _status_label == null:
		return
	if ChatService.kicked:
		# 被顶号的原因由消息区上方那一条说，这里不重复。
		_status_label.text = ""
	elif RealtimeService.is_online():
		if _open_code.is_empty():
			_status_label.text = ""
			return
		var peer_online := false
		for entry in _chats:
			if entry is Dictionary and str((entry as Dictionary).get("friend_code", "")) == _open_code:
				peer_online = bool((entry as Dictionary).get("online", false))
				break
		_status_label.text = _text("● 在线", "● Online") if peer_online else _text("● 离线", "● Offline")
		_status_label.add_theme_color_override("font_color",
			ONLINE_COLOR if peer_online else MUTED_COLOR)
	else:
		# 发送不受影响（走 HTTPS），受影响的只是「新消息实时出现」。
		_status_label.text = _text("连接中…", "Connecting…")
		_status_label.tooltip_text = _text(
			"正在连接，新消息可能晚一点到", "Connecting; new messages may be delayed")
		_status_label.add_theme_color_override("font_color", SECTION_COLOR)


func _refresh_input() -> void:
	if _input == null or _send_button == null:
		return
	var usable := not _open_code.is_empty() and not ChatService.kicked
	_input.editable = usable
	_send_button.disabled = not usable
	if _sticker_button != null:
		_sticker_button.disabled = not usable
	if _voice_button != null and is_instance_valid(_voice_button):
		_voice_button.set_disabled(not usable)


# --- 渲染 ---------------------------------------------------------------------


func _render_list() -> void:
	if _list_box == null:
		return
	if _friend_count_label != null:
		_friend_count_label.text = _text("%d 位" % _chats.size(), "%d total" % _chats.size())
	for child in _list_box.get_children():
		child.queue_free()
	if _chats.is_empty():
		_list_box.add_child(_hint(_text(
			"还没有好友。先到「朋友」里用好友码加人，才能私聊。",
			"No friends yet. Add someone by friend code in Friends first.")))
		return
	for entry in _chats:
		if entry is Dictionary:
			_list_box.add_child(_chat_row(entry as Dictionary))


func _chat_row(entry: Dictionary) -> Control:
	var code := str(entry.get("friend_code", ""))
	var row := _button("", func() -> void: _open(code))
	row.custom_minimum_size = Vector2(0, ROW_HEIGHT)
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.toggle_mode = true
	row.button_pressed = code == _open_code
	var selected := code == _open_code
	# 纸条行；正在聊的那个人用金色那条
	Kit.style_list_row(row)
	if selected:
		row.add_theme_stylebox_override("normal", Kit.box("list_row_gold", Vector4(26, 6, 30, 8)))

	# 头像有独立入口，其他内容将点击交给整行按钮。
	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
	# 左右让开纸条两端的卷边
	margin.add_theme_constant_override("margin_left", 26)
	margin.add_theme_constant_override("margin_right", 28)
	margin.add_theme_constant_override("margin_top", 10)
	margin.add_theme_constant_override("margin_bottom", 12)
	row.add_child(margin)

	var line := HBoxContainer.new()
	line.mouse_filter = Control.MOUSE_FILTER_IGNORE
	line.add_theme_constant_override("separation", Tokens.GAP_S)
	margin.add_child(line)

	var avatar_panel := PanelContainer.new()
	avatar_panel.custom_minimum_size = Vector2(AVATAR_SIZE, AVATAR_SIZE)
	avatar_panel.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	avatar_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	avatar_panel.add_theme_stylebox_override("panel", Tokens.panel_box(
		Color("f3e2c0"), Color("b07a2a"), 2))
	line.add_child(avatar_panel)

	var avatar := _profile_avatar_button(_open_peer_profile.bind(code))
	Catalog.set_avatar_texture(avatar, Catalog.texture_for(str(entry.get("avatar", "")), true))
	if not _can_open_peer_profile(code):
		avatar.mouse_filter = Control.MOUSE_FILTER_IGNORE
		avatar.focus_mode = Control.FOCUS_NONE
	avatar_panel.add_child(avatar)

	var texts := VBoxContainer.new()
	texts.mouse_filter = Control.MOUSE_FILTER_IGNORE
	texts.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	texts.add_theme_constant_override("separation", 0)
	texts.alignment = BoxContainer.ALIGNMENT_CENTER
	line.add_child(texts)

	var name_line := HBoxContainer.new()
	name_line.mouse_filter = Control.MOUSE_FILTER_IGNORE
	name_line.add_theme_constant_override("separation", Tokens.GAP_S)
	texts.add_child(name_line)

	var online_dot := Label.new()
	online_dot.text = "●"
	online_dot.mouse_filter = Control.MOUSE_FILTER_IGNORE
	online_dot.add_theme_font_size_override("font_size", Tokens.FONT_CAPTION)
	online_dot.add_theme_color_override("font_color",
		ONLINE_COLOR if bool(entry.get("online", false)) else MUTED_COLOR)
	name_line.add_child(online_dot)

	var name_label := Label.new()
	name_label.text = AccountManager.display_name(str(entry.get("player_name", "")), code, false)
	name_label.clip_text = true
	name_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	name_label.add_theme_font_size_override("font_size", 16)
	name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	name_label.add_theme_color_override("font_color", SECTION_COLOR if selected else Kit.INK)
	name_line.add_child(name_label)

	var preview_line := HBoxContainer.new()
	preview_line.mouse_filter = Control.MOUSE_FILTER_IGNORE
	preview_line.add_theme_constant_override("separation", 3)
	texts.add_child(preview_line)

	var last: Variant = entry.get("last_message")
	if last is Dictionary:
		var sender := Label.new()
		sender.text = _text("我：", "Me:") if bool(last.get("from_me", false)) else _text("他：", "Them:")
		sender.add_theme_font_size_override("font_size", 12)
		sender.add_theme_color_override("font_color", Kit.INK_SOFT)
		sender.mouse_filter = Control.MOUSE_FILTER_IGNORE
		preview_line.add_child(sender)
	var preview := Label.new()
	preview.text = _preview_text(entry)
	preview.clip_text = true
	preview.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	preview.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	preview.mouse_filter = Control.MOUSE_FILTER_IGNORE
	preview.add_theme_font_size_override("font_size", 12)
	preview.add_theme_color_override("font_color", Kit.INK_SOFT)
	preview_line.add_child(preview)

	var timestamp := _friend_time(entry)
	if not timestamp.is_empty():
		var stamp := Label.new()
		stamp.text = timestamp
		stamp.mouse_filter = Control.MOUSE_FILTER_IGNORE
		stamp.add_theme_font_size_override("font_size", 12)
		stamp.add_theme_color_override("font_color", MUTED_COLOR)
		texts.add_child(stamp)

	var dot := Label.new()
	dot.text = "●"
	dot.mouse_filter = Control.MOUSE_FILTER_IGNORE
	dot.add_theme_color_override("font_color", Tokens.UNREAD_DOT)
	dot.add_theme_font_size_override("font_size", Tokens.FONT_BODY)
	# 红点只看 ChatService —— 状态只有一份，主菜单和好友列表看的也是它。
	dot.visible = ChatService.has_unread(code)
	line.add_child(dot)
	return row


func _preview_text(entry: Dictionary) -> String:
	var last: Variant = entry.get("last_message")
	if not (last is Dictionary):
		return _text("还没有消息", "No messages yet")
	var msg := last as Dictionary
	var body := str(msg.get("body", ""))
	# 表情（2026-11-30）：按当前语言显示「[表情：开心]」/「[Sticker: Happy]」，不用服务端那句中文。
	var sticker_id := ChatService.sticker_of(msg)
	if sticker_id > 0:
		return StickerCatalog.label(sticker_id, TranslationServer.get_locale().begins_with("en"))
	# ★★ 10.10 bug 第 1 条：邀请预览也要跟随语言切换 —— 服务端 body 是中文定死那句
	# （组队邀请见 routes/party.py 的 _party_invite_text），直接显示 ⇒ 英文界面漏中文。
	if RoomInvite.is_party_invite(msg):
		body = RoomInvite.party_display_text(msg)
	elif RoomInvite.is_invite(msg):
		body = RoomInvite.display_text(msg)
	# ★★ 10.07h 第 9(2) 条：邀请消息即使 body 为空，列表预览也不能是空白 ——
	# 空白预览看起来就是「聊天里没有邀请消息」（用户真机反馈的原话）。
	# 上面已按语言取好文案；这一段只剩「连本地化文案都拿不到」的极端兜底。
	if body.strip_edges().is_empty():
		if RoomInvite.is_party_invite(msg):
			body = _text("[组队邀请]", "[Team invite]")
		elif RoomInvite.is_invite(msg):
			body = _text("[房间邀请]", "[Room invite]")
	return body


func _friend_time(entry: Dictionary) -> String:
	var last: Variant = entry.get("last_message")
	if not (last is Dictionary):
		return ""
	return ChatService.format_time(str((last as Dictionary).get("created_at", "")))


func _profile_avatar_button(on_press: Callable) -> TextureButton:
	var button := TextureButton.new()
	button.ignore_texture_size = true
	button.stretch_mode = TextureButton.STRETCH_KEEP_ASPECT_CENTERED
	button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	button.accessibility_name = _text("查看玩家资料", "View player profile")
	button.pressed.connect(on_press)
	return button


func _can_open_peer_profile(code: String) -> bool:
	var target := AccountManager.normalize_friend_code(code)
	var mine := AccountManager.normalize_friend_code(str(AccountManager.profile.get("friend_code", "")))
	return not target.is_empty() and target != mine


func _open_peer_profile(code: String) -> void:
	if _can_open_peer_profile(code):
		profile_requested.emit(code, TAB_DM, _open_code)


func _update_peer_label() -> void:
	if _peer_label == null:
		return
	if _open_code.is_empty():
		_peer_label.text = _text("选择一位好友", "Choose a friend")
		_peer_code_label.text = _text("从左侧列表开始私聊", "Select someone from the list")
		Catalog.set_avatar_texture(_peer_avatar, null)
		_peer_avatar.disabled = true
		return
	var peer_name := ""
	var peer_avatar := ""
	var peer_online := false
	for entry in _chats:
		if entry is Dictionary and str((entry as Dictionary).get("friend_code", "")) == _open_code:
			peer_name = str((entry as Dictionary).get("player_name", ""))
			peer_avatar = str((entry as Dictionary).get("avatar", ""))
			peer_online = bool((entry as Dictionary).get("online", false))
			break
	var identity_text := AccountManager.display_name(peer_name, _open_code)
	var code_suffix := " #" + _open_code
	_peer_label.text = identity_text.trim_suffix(code_suffix)
	_peer_code_label.text = identity_text.trim_prefix(_peer_label.text).strip_edges()
	Catalog.set_avatar_texture(_peer_avatar, Catalog.texture_for(peer_avatar, true))
	_peer_avatar.disabled = not _can_open_peer_profile(_open_code)
	_peer_label.tooltip_text = identity_text
	if RealtimeService.is_online() and not ChatService.kicked:
		_status_label.text = _text("● 在线", "● Online") if peer_online else _text("● 离线", "● Offline")
		_status_label.add_theme_color_override("font_color",
			ONLINE_COLOR if peer_online else MUTED_COLOR)


func _render_messages(force_bottom: bool = false) -> void:
	if _msg_box == null:
		return
	var stick := force_bottom or _near_bottom()
	for child in _msg_box.get_children():
		child.queue_free()
	if _open_code.is_empty():
		_msg_box.add_child(_hint(_text(
			"从左边选一个好友开始聊天。", "Pick a friend on the left to start chatting.")))
	elif _messages.is_empty():
		_msg_box.add_child(_hint(_text("还没有消息，打个招呼吧。", "No messages yet. Say hi!")))
	else:
		var max_width := _bubble_max_width()
		# 渲染前把「同一房间的重复邀请」收敛成一条（要求 4：被邀请方只会收到一次）。
		# 判据在 RoomInvite 那份纯逻辑里，这里只负责调用 —— 不在界面里另写一套。
		for msg in RoomInvite.dedupe_for_display(_messages):
			_msg_box.add_child(_bubble(msg, max_width))
	_refresh_input()
	if stick:
		_scroll_to_bottom_later()


func _bubble(msg: Dictionary, max_width: float) -> Control:
	# 邀请（房间 or 组队）不是普通气泡：显示成「框框 + 右下角按钮」（要求 3）。
	# 10.07 第 10 条：组队邀请走同一套渲染，只是标题/文案/按钮动作不同。
	if RoomInvite.is_any_invite(msg):
		return _invite_bubble(msg, max_width)
	# 语音：画成「▶ 12″」而不是把服务端写的那句「[语音 12″]」当文本显示。
	if ChatService.is_voice(msg):
		return _voice_row(msg)
	var mine := bool(msg.get("from_me", false))
	var row := HBoxContainer.new()
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.alignment = BoxContainer.ALIGNMENT_END if mine else BoxContainer.ALIGNMENT_BEGIN

	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 2)
	row.add_child(col)

	var sticker_id := ChatService.sticker_of(msg)
	if sticker_id > 0:
		# 表情（2026-11-30）：不套气泡，直接一张大图（同微信 / 原神的大表情）。下面的时间、发送中、重发照旧。
		var sticker := StickerPicker.bubble(sticker_id)
		sticker.size_flags_horizontal = Control.SIZE_SHRINK_END if mine else Control.SIZE_SHRINK_BEGIN
		col.add_child(sticker)
	else:
		var panel := PanelContainer.new()
		# 自己的：尾巴在右下的暖色气泡；对方的：尾巴在左下的羊皮纸气泡
		panel.add_theme_stylebox_override("panel", Kit.box("bubble_self", Vector4(26, 20, 34, 24), Color(1.0, 0.86, 0.58))
			if mine else Kit.box("bubble_other", Vector4(28, 12, 20, 26)))
		# 气泡九宫格的边角装饰有固定大小：太短的消息（「冲」）要撑到最小宽度，字才不压边
		panel.custom_minimum_size = Vector2(96, 0)
		col.add_child(panel)

		var label := Label.new()
		label.text = str(msg.get("body", ""))
		label.add_theme_color_override("font_color", Kit.INK)
		# 短消息按自然宽度，长消息在 max_width 处折行。自动折行的 Label 放在收缩容器里
		# 会退化成「一个字一行」—— 必须给它一个明确的宽度。
		var natural := label.get_theme_font("font").get_string_size(
			label.text, HORIZONTAL_ALIGNMENT_LEFT, -1, Tokens.FONT_BODY).x
		if natural > max_width:
			label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			label.custom_minimum_size = Vector2(max_width, 0)
		panel.add_child(label)

	var meta := HBoxContainer.new()
	meta.alignment = BoxContainer.ALIGNMENT_END if mine else BoxContainer.ALIGNMENT_BEGIN
	meta.add_theme_constant_override("separation", Tokens.GAP_S)
	col.add_child(meta)

	var caption := Label.new()
	caption.add_theme_font_size_override("font_size", Tokens.FONT_CAPTION)
	caption.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT if mine else HORIZONTAL_ALIGNMENT_LEFT
	var state := str(msg.get("state", "sent"))
	match state:
		"pending":
			caption.text = _text("••• 发送中", "••• Sending")
			caption.add_theme_color_override("font_color", MUTED_COLOR)
		"failed":
			caption.text = _text("未发送", "Not sent")
			caption.tooltip_text = str(msg.get("error", ""))
			caption.add_theme_color_override("font_color", BAD_COLOR)
		_:
			caption.text = ChatService.format_time(str(msg.get("created_at", "")))
			caption.add_theme_color_override("font_color", MUTED_COLOR)
	meta.add_child(caption)

	if state == "failed" and not ChatService.kicked:
		var retry := _button(_text("重发", "Retry"), func() -> void: _deliver(msg))
		retry.theme_type_variation = Theming.VARIATION_GHOST
		retry.custom_minimum_size = Vector2(76, Tokens.TOUCH_MIN)
		retry.size_flags_horizontal = Control.SIZE_SHRINK_END
		meta.add_child(retry)
	return row


# 房间邀请的框（要求 3）：上面是定死的那句文案，右下角一个「立即参与」。
#
# 与普通气泡分开渲染，是因为用户把它描述成「一个框框 + 右下角按钮」——
# 气泡的左右对齐讲的是「谁说的」，而邀请要讲的是「可不可以点进去」。
# 邀请方是对方（from_me == false）：自己发出去的邀请不显示「立即参与」
# （自己已经在房间里了，按钮没有意义，点下去只会加入自己的房）。
func _voice_row(msg: Dictionary) -> Control:
	"""一条语音：左右对齐与普通气泡一致，中间换成语音条。"""
	var mine := bool(msg.get("from_me", false))
	var row := HBoxContainer.new()
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.alignment = BoxContainer.ALIGNMENT_END if mine else BoxContainer.ALIGNMENT_BEGIN
	row.add_child(VoiceBubble.build(msg, mine))
	return row


func _on_voice_text_ready(text: String) -> void:
	if not _input.editable or _open_code != _voice_target_code:
		return
	_input.text = (_input.text + text).left(_input.max_length)
	_input.caret_column = _input.text.length()
	_input.grab_focus()


func _on_voice_clip_ready(clip: Dictionary) -> void:
	"""录完并传好了：发一条 kind=voice 的私聊。

	body 由服务端写（「[语音 12″]」），这里传空串 —— 两边各写一份的话，
	旧客户端看到的文案与新客户端的语音条长度会对不上。
	"""
	if _open_code.is_empty() or ChatService.kicked:
		return
	_local_seq += 1
	var msg := {
		"message_id": 0,
		"from_me": true,
		"body": "",
		"kind": ChatService.VOICE_KIND,
		"payload": {
			"clip_id": str(clip.get("clip_id", "")),
			"media": str(clip.get("media", "")),
			"seconds": float(clip.get("seconds", 0.0)),
		},
		"created_at": "",
		"state": "pending",
		"seq": _local_seq,
		"client_msg_id": ChatService.new_client_msg_id(),
	}
	_messages.append(msg)
	_render_messages(true)
	var code := _open_code
	var result: Dictionary = await AccountManager.send_chat_message(
		code, "", str(msg.get("client_msg_id", "")), ChatService.VOICE_KIND,
		{"clip_id": str(clip.get("clip_id", ""))})
	if not is_inside_tree():
		return
	if int(result.get("code", 0)) / 100 == 2:
		var server: Dictionary = (result.get("body", {}) as Dictionary).get("message", {})
		msg["message_id"] = int(server.get("message_id", 0))
		msg["body"] = str(server.get("body", ""))
		msg["created_at"] = str(server.get("created_at", ""))
		# 服务端回的 payload 才是准的（秒数以它登记的为准，见 routes/chat.py）。
		var server_payload: Variant = server.get("payload")
		if server_payload is Dictionary:
			msg["payload"] = server_payload
		msg["state"] = "sent"
		_note_last_message(code, msg)
	else:
		msg["state"] = "failed"
		msg["error"] = str(result.get("error", _text("网络错误", "Network error")))
	if code == _open_code:
		_messages.sort_custom(_before)
		_render_messages()


func _on_voice_failed(message: String) -> void:
	DialogService.info({"owner": self, "body": message})


func _invite_bubble(msg: Dictionary, max_width: float) -> Control:
	var mine := bool(msg.get("from_me", false))
	var row := HBoxContainer.new()
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.alignment = BoxContainer.ALIGNMENT_END if mine else BoxContainer.ALIGNMENT_BEGIN

	# 金边方框：邀请要讲的是「可不可以点进去」，不是「谁说的」，所以它和普通气泡
	# 长得明显不一样 —— 一眼就是个「卡片」，而不是一段聊天文字（要求：做成方框）。
	var box := PanelContainer.new()
	box.custom_minimum_size = Vector2(minf(max_width, 460.0), 0)
	box.add_theme_stylebox_override("panel", Kit.box("slot", Vector4(18, 14, 18, 14)))
	row.add_child(box)

	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", Tokens.GAP_S)
	box.add_child(col)

	# 顶部小标题：和普通聊天气泡拉开距离。
	# 10.07 第 10 条：组队邀请用「组队邀请」这个标题，与房间邀请区分开。
	var party := RoomInvite.is_party_invite(msg)
	var title := Label.new()
	title.text = RoomInvite.party_title_text() if party else RoomInvite.title_text()
	title.add_theme_font_size_override("font_size", Tokens.FONT_CAPTION)
	title.add_theme_color_override("font_color", SECTION_COLOR)
	col.add_child(title)

	var text := Label.new()
	text.text = RoomInvite.party_display_text(msg) if party else RoomInvite.display_text(msg)
	text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	text.add_theme_color_override("font_color", Kit.INK)
	col.add_child(text)

	# 右下角：时间在左、按钮在右，按钮贴着框的右下（要求 3 的「右下角有按钮」）。
	var foot := HBoxContainer.new()
	foot.alignment = BoxContainer.ALIGNMENT_END
	foot.add_theme_constant_override("separation", Tokens.GAP_S)
	col.add_child(foot)

	var stamp := Label.new()
	stamp.text = ChatService.format_time(str(msg.get("created_at", "")))
	stamp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	stamp.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	stamp.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	stamp.add_theme_font_size_override("font_size", Tokens.FONT_CAPTION)
	stamp.add_theme_color_override("font_color", MUTED_COLOR)
	foot.add_child(stamp)

	if not mine:
		# 10.07 第 10 条：组队邀请的按钮是「加入」，动作是进队伍而不是进房间。
		var join := _button(_text("加入", "Join") if party else _text("立即参与", "Join now"),
			func() -> void: _on_party_invite_join(msg) if party else _on_invite_join(msg))
		join.theme_type_variation = Theming.VARIATION_PRIMARY
		join.custom_minimum_size = Vector2(128, Tokens.TOUCH_MIN)
		foot.add_child(join)
	return row


# 旧消息不能借用同一队伍后来发出的新邀请；未过期的仍由服务端确认。
func _on_party_invite_join(msg: Dictionary) -> void:
	var party_id := RoomInvite.party_id_of(msg)
	var timestamp := str(msg.get("created_at", ""))
	var created := Time.get_unix_time_from_datetime_string(timestamp.substr(0, 19)) if timestamp.length() >= 19 else 0
	# A fresh invitation for the same room must not make an old message valid again.
	if party_id.is_empty() or (created > 0 and Time.get_unix_time_from_system() - created >= 120):
		GloryToastScript.show_text(RoomInvite.expired_text())
		return
	# ★ 10.11 第 6 条 g：点「加入」= 已经处理了这条邀请 → 红点当场消失
	#   （与气泡那条路径同口径：只清**本地**红点，不动服务端已读游标）。
	#   放在 emit 之前：emit 会切到队伍大厅，切走之后就没人记得清这一步了。
	ChatService.mark_seen_locally(_open_code)
	join_party_requested.emit(party_id, RoomInvite.party_mode_of(msg))


# 点「立即参与」。失效则在中上方提示「邀请已过时」（要求 5），否则走已有的加入流程。
#
# **点了才判，不在渲染时判**（2026-09-29 用户定：不需要「点之前就变灰」）。
# 失效判据**只有一份**（RoomInvite.is_expired）：离房 / 解散 / 20 分钟。
# 界面在这里补上「邀请人此刻在哪个房间」—— 那要问一趟好友列表
# （fetch_chats 的 ChatItem 不带 room_id，friends 的带），所以这一步是异步的。
#
# 「房间已开局 / 已关闭 / 已满」不在这里判：那是战斗服务器的事，加入时由它拒绝，
# 原因由 Main._on_team_room_action_failed → MainMenu.show_join_rejected 显示。
func _on_invite_join(msg: Dictionary) -> void:
	var room_id := RoomInvite.room_id_of(msg)
	var created := int(Time.get_unix_time_from_datetime_string(
		str(msg.get("created_at", "")).substr(0, 19)))
	var now := int(Time.get_unix_time_from_system())
	var inviter_room := await _inviter_room_id_now(_open_code)
	if RoomInvite.is_expired(room_id, created, now, inviter_room):
		GloryToastScript.show_text(RoomInvite.expired_text())
		return
	# ★ 10.11 第 6 条 g：点「立即参与」= 已经处理了这条邀请 → 红点当场消失。
	ChatService.mark_seen_locally(_open_code)
	join_room_requested.emit(room_id)


# 邀请人此刻所在的房间号。
#   ≥ 0                    —— 确定（0 = 确定不在任何房间）
#   RoomInvite.UNKNOWN_ROOM —— 查不到（请求失败 / 列表里没这个人）
#
# 🔴 这两种必须分开：0 要判「已离房 → 失效」，UNKNOWN_ROOM 要放过。
# 混成一个 0，要么误杀正常邀请、要么漏掉「已离房」——两种都不报错。
# **以服务端为准**，不从本地猜：本地没有任何关于别人房间的状态。
func _inviter_room_id_now(code: String) -> int:
	if code.is_empty():
		return RoomInvite.UNKNOWN_ROOM
	var result: Dictionary = await AccountManager.fetch_friends()
	if int(result.get("code", 0)) / 100 != 2:
		return RoomInvite.UNKNOWN_ROOM
	for entry in (result.get("body", {}) as Dictionary).get("friends", []):
		if entry is Dictionary and str((entry as Dictionary).get("friend_code", "")) == code:
			var room_value: Variant = (entry as Dictionary).get("room_id")
			if room_value == null:
				return 0  # 在好友列表里、但不在任何房间 → 确定已离开
			return int(room_value)
	return RoomInvite.UNKNOWN_ROOM


func _bubble_max_width() -> float:
	var avail := _msg_scroll.size.x if _msg_scroll != null else 0.0
	if avail <= 0.0:
		# 第一次渲染时可能还没排过版。按屏幕宽度估一个，下一次渲染就准了。
		avail = get_viewport_rect().size.x - LIST_WIDTH - Tokens.PAD * 4
	return maxf(160.0, avail * BUBBLE_MAX_RATIO)


func _near_bottom() -> bool:
	if _msg_scroll == null:
		return true
	var bar := _msg_scroll.get_v_scroll_bar()
	return bar.value >= bar.max_value - bar.page - STICK_TO_BOTTOM_PX


func _scroll_to_bottom_later() -> void:
	# 新节点要等排完版才知道高度（旧节点也要到帧末才真正移除）；
	# 现在滚只会滚到旧的底部。
	await get_tree().process_frame
	await get_tree().process_frame
	if not is_inside_tree() or _msg_scroll == null:
		return
	_msg_scroll.scroll_vertical = int(_msg_scroll.get_v_scroll_bar().max_value)


# --- 小工具 -------------------------------------------------------------------


func _set_notice(message: String, bad: bool) -> void:
	if _notice_label == null:
		return
	_notice_label.text = message
	_notice_label.visible = not message.is_empty()
	_notice_label.add_theme_color_override("font_color", Color("ffb3a3") if bad else Color("ffe08a"))


func _hint(message: String) -> Control:
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override("panel", StyleBoxEmpty.new())
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL

	var label := Label.new()
	label.text = message
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.add_theme_color_override("font_color", Kit.INK_SOFT)
	panel.add_child(label)
	return panel


# 所有按钮都从这里出：实例化组件，不写 Button.new()（见文件头第 3 条）。
func _button(label_text: String, on_press: Callable) -> Button:
	var button := ACTION_BUTTON.instantiate() as Button
	button.text = label_text
	button.custom_minimum_size = Vector2(0, Tokens.TOUCH_MIN)
	button.size_flags_horizontal = Control.SIZE_FILL
	if on_press.is_valid():
		button.pressed.connect(on_press)
	return button


func _text(zh: String, en: String) -> String:
	return en if TranslationServer.get_locale().begins_with("en") else zh
