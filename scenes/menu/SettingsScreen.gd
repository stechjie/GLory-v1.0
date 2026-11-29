extends Control

# 触控下限从令牌来，不再写字面量：这一页原本有三个控件是 46 / 46 / 40，
# 都低于 TOUCH_MIN=48 —— 而 P1-04 第 1 条要的正是移动端最小触控尺寸。
# 11.11 羊皮纸风：主菜单森林背景 + 羊皮纸大面板（ui/theme/ParchmentKit.gd）
const Kit := preload("res://ui/theme/ParchmentKit.gd")
const Theming := preload("res://ui/theme/GloryTheme.gd")
const Tokens := preload("res://ui/theme/GloryTokens.gd")
const ActionButtonScene := preload("res://ui/components/GloryActionButton.tscn")
const SfxService := preload("res://ui/services/SfxService.gd")
const TouchScrollContainer := preload("res://ui/components/TouchScrollContainer.gd")
const GameHelp := preload("res://scripts/account/GameHelp.gd")
const ConfirmDialog := preload("res://ui/components/GloryConfirmDialog.gd")

signal back_requested
signal replay_tutorial_requested
# 对局里点了「退出对局」（2026-10-06）。摆放界面转给 Main，先弹判负 / 扣分的确认框。
signal leave_match_requested

# 从摆放界面右上角「设定」打开的（2026-10-06，原来那里是静音键）：和主界面同一页，
# 只是「重新体验教学」不显示 —— 对局里点它等于把这局扔掉，教学要从主界面进。
var in_match := false
# 对局里能不能退：联网对局与**离线自测对局**都有「退出对局」这一行（10.11 第 7 条）；
# 教学没有（教学要从主界面重进）。两种对局的区别不在这一页，在 Main.request_exit_match
# （联网先弹判负 / 扣分确认框，离线自测直接退出）。
var can_leave_match := false
# 10.11 第 2 条：从**房间**（自定义房间 / 排位房间）右上角「设定」打开的。
#
# 用户口径：「内容上要比对局里的设定少个『退出对局』按钮」。对局里的设定 = `in_match`
# 为真（没有「重新体验教学」、有「退出对局」）；房间这一档两者都没有 —— 房间还没开打，
# 谈不上退出对局；也不该从这里重进教学。
var lobby_mode := false

var _btn_zh: Button
var _btn_en: Button
var _quality_btns: Array[Button] = []
var _board_guides_btn: CheckButton
# 11.29「在线显示」开关。和这一页其他开关不同，它存在**服务器**上
# （backend/app/presence.py 的 presence_visibility），不在 PlayerProfile 里。
var _online_btn: CheckButton
# 服务器上那两个可见性开关（presence_visibility / room_visibility）。没读到之前是空的。
# 换语言整页重建时**不清**它 —— 值没变，不用再拉一次。
var _online_state: Dictionary = {}
# 正在读 / 正在存：开关灰掉，防连点。
var _online_busy := false
# 正在存的目标值（1 开 / 0 关 / -1 没在存）。存的时候先按玩家点的显示，不让滑块跳回去再跳过来。
var _online_saving_to := -1
# 出错时开关后面那句说明的翻译键（读不到 / 存失败）。空 = 没出错。
var _online_error := ""
var _presentation_btns: Dictionary = {}
# 每个开关的原始标题。刷新时要在它后面拼「开 / 关」，不能拿已经拼过的文本再拼一次。
var _presentation_labels: Dictionary = {}
# 10.10 反馈第 4 条：语音音量滑块与它的标签。
var _voice_label: Label
var _voice_slider: HSlider
var _music_label: Label
var _music_slider: HSlider

func _ready() -> void:
	_build()
	LocaleManager.locale_changed.connect(_on_locale_changed)

func _build() -> void:
	# V3 P1-04 验收原文：「无业务按钮使用 Godot 默认主题」。
	# 这一页此前既没有 theme=，也没有任何 add_theme_stylebox_override，
	# 而 project.godot 也没有 gui/theme/custom —— 所以按钮走的是引擎
	# 默认灰色样式，和游戏其它地方长得完全不是一套。
	theme = Kit.theme()
	_presentation_btns.clear()
	_presentation_labels.clear()
	# 先 remove_child 再 queue_free：本函数现在会被 `_on_locale_changed()` 再调一次，
	# 只 queue_free 的话旧节点要到帧末才真离树，同一帧里 `_build()` 的新旧两套内容会并存。
	# 与 `CarrotCampPanelV3._on_locale_changed()` 同一写法。
	for child in get_children():
		remove_child(child)
		child.queue_free()

	Kit.backdrop(self, "", 0.45)

	# 内容比画布高时必须滚得动。
	#
	# 这一页的开关是一路加上来的（语言 / 画质 / 棋盘辅助 / 屏震 / 闪光 /
	# hit-stop / 降低动态 / 界面音效 / 触感），到 P1-04 这两行为止，
	# 20:9（2400×1080）下面板底部已经溢出 110px —— 返回键直接点不到。
	# responsive_layout 的门禁注释里早就记着「20:9 下边距只剩 7px」，
	# 那是这次溢出的预告。
	#
	# 靠压缩行高/间距只能把下一次溢出往后推一行；真正的修法是让它能滚。
	# 横向禁用滚动：这一页从来不需要横向滚，开着只会让手指划错方向。
	var scroll := TouchScrollContainer.new()
	scroll.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	add_child(scroll)

	var center := CenterContainer.new()
	center.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	center.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.add_child(center)

	var layout := VBoxContainer.new()
	layout.custom_minimum_size = Vector2(1020, 0)
	layout.add_theme_constant_override("separation", 10)
	center.add_child(layout)
	# 羊皮纸底板直接画在 layout 身后、往外扩一圈 —— 不能再包一层 PanelContainer：
	# responsive_layout 门禁按「CenterContainer 的第一个子节点的最后一个子节点 = 返回键」量可达性。
	var parchment := Kit.box("panel")
	layout.draw.connect(func() -> void:
		layout.draw_style_box(parchment, Rect2(Vector2(-60, -40), layout.size + Vector2(120, 70))))
	var columns := HBoxContainer.new()
	columns.alignment = BoxContainer.ALIGNMENT_CENTER
	columns.add_theme_constant_override("separation", 40)
	layout.add_child(columns)
	var panel := VBoxContainer.new()
	panel.custom_minimum_size = Vector2(440, 0)
	panel.add_theme_constant_override("separation", 16)
	columns.add_child(panel)
	var right_column := VBoxContainer.new()
	right_column.custom_minimum_size = Vector2(440, 0)
	right_column.add_theme_constant_override("separation", 6)
	columns.add_child(right_column)

	var title := Label.new()
	title.text = tr("settings_title")
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 24)
	title.add_theme_color_override("font_color", Color("8a4b12"))
	layout.add_child(title)

	var sep := Kit.separator(22.0)
	layout.add_child(sep)
	layout.move_child(columns, 2)

	var lang_label := Label.new()
	lang_label.text = tr("settings_language")
	lang_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lang_label.add_theme_color_override("font_color", Color("8a4b12"))
	panel.add_child(lang_label)

	var lang_row := HBoxContainer.new()
	lang_row.alignment = BoxContainer.ALIGNMENT_CENTER
	lang_row.add_theme_constant_override("separation", 12)
	panel.add_child(lang_row)

	_btn_zh = Button.new()
	_btn_zh.text = "中文"
	_btn_zh.custom_minimum_size = Vector2(140, 48)
	# 9.20 bug 文档第 3 条：语言切换也要有反馈音。
	# 此前只有无障碍开关（屏震/闪光/hit-stop）和棋盘辅助线挂了 CUE_SETTINGS_SWITCH，
	# 语言这一排没挂 —— 玩家点「中文 / English」是静音的，切完界面整体重建、更容易
	# 让人怀疑是不是点空了。与那两个开关用同一条 cue，听感一致。
	_btn_zh.pressed.connect(func():
		SfxService.play(SfxService.CUE_SETTINGS_SWITCH)
		PlayerProfile.select_language("zh"))
	lang_row.add_child(_btn_zh)

	_btn_en = Button.new()
	_btn_en.text = "English"
	_btn_en.custom_minimum_size = Vector2(140, 48)
	_btn_en.pressed.connect(func():
		SfxService.play(SfxService.CUE_SETTINGS_SWITCH)
		PlayerProfile.select_language("en"))
	lang_row.add_child(_btn_en)

	_refresh_lang_buttons()

	var sep_q := HSeparator.new()
	panel.add_child(sep_q)

	# 画质档。自动判定按总内存分（<4GB -> 流畅），但玩家选了就永远优先，
	# 自动判定不再覆盖 —— 低端机上默认保守，愿意的人可以自己往上调。
	var quality_label := Label.new()
	quality_label.text = tr("settings_quality")
	quality_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	quality_label.add_theme_color_override("font_color", Color("8a4b12"))
	panel.add_child(quality_label)

	var quality_row := HBoxContainer.new()
	quality_row.alignment = BoxContainer.ALIGNMENT_CENTER
	quality_row.add_theme_constant_override("separation", 10)
	panel.add_child(quality_row)

	_quality_btns.clear()
	var options := [
		[VFXQualityBudget.Tier.LOW, "settings_quality_low"],
		[VFXQualityBudget.Tier.MEDIUM, "settings_quality_medium"],
		[VFXQualityBudget.Tier.HIGH, "settings_quality_high"],
	]
	for opt in options:
		var tier_value: int = opt[0]
		var btn := Button.new()
		btn.text = tr(str(opt[1]))
		btn.custom_minimum_size = Vector2(96, 48)
		btn.pressed.connect(func():
			# 9.20 bug 文档第 3 条：画质切换也要有反馈音（同上，语言那一排的理由）。
			SfxService.play(SfxService.CUE_SETTINGS_SWITCH)
			VFXManager.set_quality_pref(tier_value)
			_refresh_quality_buttons())
		quality_row.add_child(btn)
		_quality_btns.append(btn)
	_refresh_quality_buttons()

	var sep_guides := HSeparator.new()
	panel.add_child(sep_guides)

	# 11.29：「在线显示」，排在「战场辅助标记」上面（用户口径），默认开。
	# 关掉 = 好友看到你离线，也不能邀请你组队、不能申请加入你；你自己申请加入别人不受影响
	# （服务端 presence.appears_online）。它存在服务器上，换设备也跟着走 ——
	# 所以先读，读到之前 / 读失败时灰着；点了要等服务器回，失败就弹回原位。
	_online_btn = CheckButton.new()
	_online_btn.name = "OnlineStatus"
	_online_btn.custom_minimum_size = Vector2(280, Tokens.TOUCH_MIN)
	_online_btn.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	_online_btn.toggled.connect(_on_online_toggled)
	panel.add_child(_online_btn)
	var online_hint := Label.new()
	online_hint.name = "OnlineStatusHint"
	online_hint.text = tr("settings_online_status_hint")
	online_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	online_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	online_hint.custom_minimum_size = Vector2(400, 0)
	online_hint.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	online_hint.add_theme_font_size_override("font_size", 16)
	online_hint.add_theme_color_override("font_color", Kit.INK_SOFT)
	panel.add_child(online_hint)
	_refresh_online_button()
	_load_online_state()

	_board_guides_btn = CheckButton.new()
	_board_guides_btn.text = tr("settings_board_guides")
	_board_guides_btn.custom_minimum_size = Vector2(280, Tokens.TOUCH_MIN)
	_board_guides_btn.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	_board_guides_btn.button_pressed = PlayerProfile.board_readability_enabled
	_board_guides_btn.toggled.connect(func(enabled: bool):
		PlayerProfile.set_board_readability_enabled(enabled)
		_refresh_board_guides_button()
		# 9.18：设置项切换反馈音。
		SfxService.play(SfxService.CUE_SETTINGS_SWITCH))
	panel.add_child(_board_guides_btn)
	_refresh_board_guides_button()

	# Presentation controls occupy the right column.
	panel = right_column
	# V2 P1-05 第 4 条：屏震 / 闪光 / hit-stop 三个无障碍开关。
	# 三项默认开启 —— 它们是演出效果，默认关掉等于让绝大多数玩家看到更差的版本。
	var sep_access := HSeparator.new()
	panel.add_child(sep_access)
	for spec in [
		{"key": "screen_shake", "label": "settings_screen_shake"},
		{"key": "flash_effects", "label": "settings_flash_effects"},
		{"key": "hit_stop", "label": "settings_hit_stop"},
		# V3 P1-09：降低动态效果。压掉过场与呼吸动画，默认关闭。
		{"key": "reduced_motion", "label": "settings_reduced_motion"},
		# 9.17 反馈第 5 条：背景音乐开关。**排在「界面音效」上面** ——
		# 反馈原文就是「放置在界面音效开关功能的上面」。它走同一条
		# PlayerProfile.get/set_presentation_toggle 通道，只是键是
		# "music"，落盘字段 music_enabled，裁决在 PresentationSettings.music_allowed()，
		# 由 MusicService 那个常驻播放器执行（关 = stream_paused，可续播）。
		{"key": "music", "label": "settings_music"},
		# V3 P1-04：界面音效与触感反馈，默认开启。
		{"key": "ui_sound", "label": "settings_ui_sound"},
		{"key": "haptics", "label": "settings_haptics"},
	]:
		var spec_dict: Dictionary = spec
		var key := str(spec_dict["key"])
		var btn := CheckButton.new()
		btn.text = tr(str(spec_dict["label"]))
		btn.custom_minimum_size = Vector2(280, Tokens.TOUCH_MIN)
		btn.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		btn.button_pressed = PlayerProfile.get_presentation_toggle(key)
		btn.toggled.connect(func(enabled: bool):
			PlayerProfile.set_presentation_toggle(key, enabled)
			_refresh_presentation_button(key)
			# 9.18：设置项切换反馈音（含音乐 / 界面音效 / 无障碍开关）。
			SfxService.play(SfxService.CUE_SETTINGS_SWITCH))
		panel.add_child(btn)
		_presentation_btns[key] = btn
		_presentation_labels[key] = tr(str(spec_dict["label"]))
		_refresh_presentation_button(key)

	# 10.10 反馈第 4 条：语音音量滑块。
	#
	# 为什么不是「跟随系统通话音量」：安卓侧语音已经走通话声道（原生
	# GloryVoicePlugin.kt 的音频模式），BGM 走媒体声道，两条系统音量天然分开；
	# 但 **iOS 全 App 只有一个 AVAudioSession、只有一条系统音量**，系统层面分不开 ——
	# 所以在游戏内再给语音一条独立音量。三条平台都生效（乘在每个远端队员的轨道音量上）。
	#
	# 两条滑块共用一行，把帮助和返回留在首屏。
	var audio_rows := HBoxContainer.new()
	audio_rows.alignment = BoxContainer.ALIGNMENT_CENTER
	audio_rows.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	audio_rows.add_theme_constant_override("separation", 22)
	layout.add_child(audio_rows)

	_voice_label = Label.new()
	_voice_label.custom_minimum_size = Vector2(160, Tokens.TOUCH_MIN)
	_voice_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	audio_rows.add_child(_voice_label)

	_voice_slider = HSlider.new()
	_voice_slider.min_value = 0.0
	_voice_slider.max_value = 1.0
	# 0.05 一档：拖一次最多落盘 20 次（set_voice_volume 值没变会早退），足够跟手又不会写爆磁盘。
	_voice_slider.step = 0.05
	# **先设 value 再连信号**：Godot 里给 value 赋值本身就会发一次 value_changed。
	_voice_slider.value = PlayerProfile.voice_volume
	_voice_slider.custom_minimum_size = Vector2(180, Tokens.TOUCH_MIN)
	_voice_slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_voice_slider.value_changed.connect(func(value: float):
		PlayerProfile.set_voice_volume(value)
		_refresh_voice_label())
	audio_rows.add_child(_voice_slider)
	_refresh_voice_label()

	_music_label = Label.new()
	_music_label.custom_minimum_size = Vector2(160, Tokens.TOUCH_MIN)
	_music_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	audio_rows.add_child(_music_label)
	_music_slider = HSlider.new()
	_music_slider.min_value = 0.0
	_music_slider.max_value = 1.0
	_music_slider.step = 0.05
	_music_slider.value = PlayerProfile.music_volume
	_music_slider.custom_minimum_size = Vector2(180, Tokens.TOUCH_MIN)
	_music_slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_music_slider.value_changed.connect(func(value: float):
		PlayerProfile.set_music_volume(value)
		_refresh_music_label())
	audio_rows.add_child(_music_slider)
	audio_rows.move_child(_music_label, 0)
	audio_rows.move_child(_music_slider, 1)
	_refresh_music_label()

	var help_row := HBoxContainer.new()
	help_row.alignment = BoxContainer.ALIGNMENT_CENTER
	help_row.add_theme_constant_override("separation", Tokens.GAP_M)
	layout.add_child(help_row)
	var english := LocaleManager.get_locale() == "en"
	for entry in [
		["Game help and support" if english else "游戏帮助与支持", GameHelp.show_help],
		["Privacy policy" if english else "隐私政策", GameHelp.show_privacy],
		["Account deletion" if english else "账号删除说明", GameHelp.show_deletion],
	]:
		var button := ActionButtonScene.instantiate() as Button
		button.text = str(entry[0])
		button.custom_minimum_size = Vector2(280, Tokens.TOUCH_MIN)
		button.pressed.connect((entry[1] as Callable).bind(self))
		help_row.add_child(button)

	var sep2 := HSeparator.new()
	layout.add_child(sep2)
	var footer := HBoxContainer.new()
	footer.alignment = BoxContainer.ALIGNMENT_CENTER
	footer.add_theme_constant_override("separation", 24)
	layout.add_child(footer)

	if not in_match and not lobby_mode:
		var replay_btn := ActionButtonScene.instantiate() as Button
		replay_btn.text = tr("settings_replay_tutorial")
		replay_btn.custom_minimum_size = Vector2(280, Tokens.TOUCH_MIN)
		replay_btn.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		replay_btn.pressed.connect(func(): replay_tutorial_requested.emit())
		footer.add_child(replay_btn)
	# ★ `and not lobby_mode` 不是多余的：房间档（lobby_mode）也满足 `not in_match`，
	#   所以第一个分支会被 `not lobby_mode` 挡下去、直接落到这里 —— 不写这一半的话，
	#   只要建房的人哪天顺手把 can_leave_match 填成 true，房间里就会冒出一颗点不到的
	#   「退出对局」。用户口径是「**没有**退出对局这一行」，这里做结构上的兜底，
	#   不靠调用方记得传 false。10.11 第 2 条。
	elif can_leave_match and not lobby_mode:
		var leave_btn := ActionButtonScene.instantiate() as Button
		leave_btn.name = "LeaveMatch"
		leave_btn.text = tr("settings_leave_match")
		leave_btn.theme_type_variation = Theming.VARIATION_DANGER
		leave_btn.custom_minimum_size = Vector2(280, Tokens.TOUCH_MIN)
		leave_btn.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		leave_btn.pressed.connect(func(): leave_match_requested.emit())
		footer.add_child(leave_btn)

	# 11.21：电脑版（Steam）以前只能关窗口 / Alt+F4 才能退。只在电脑上加：
	# iOS 审核不允许 App 自己退出，安卓用系统返回 / 多任务，手机包保持原样。
	# 只放主界面的设定：对局里退出走「退出对局」（先判负 / 扣分确认），房间里先回主界面。
	if OS.has_feature("pc") and not in_match and not lobby_mode:
		var quit_btn := ActionButtonScene.instantiate() as Button
		quit_btn.name = "QuitGame"
		quit_btn.text = tr("settings_quit_game")
		quit_btn.theme_type_variation = Theming.VARIATION_DANGER
		quit_btn.custom_minimum_size = Vector2(200, Tokens.TOUCH_MIN)
		quit_btn.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		quit_btn.pressed.connect(_confirm_quit_game)
		footer.add_child(quit_btn)

	var back_btn := Button.new()
	back_btn.text = tr("settings_back")
	back_btn.custom_minimum_size = Vector2(160, Tokens.TOUCH_MIN)
	back_btn.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	back_btn.pressed.connect(func(): back_requested.emit())
	footer.add_child(back_btn)

	# 11.22：底部「返回」保留，左上角再放一颗圆形返回键（同其它整页界面的位置和样子）。
	# 挂在页面本身、不进滚动内容：滚到哪都点得到。也不进 layout ——
	# responsive_layout 门禁按「layout 的最后一个子节点 = 底部返回键」量可达性，那条不动。
	# 最后添加 = 画在滚动层上面，输入先到它。
	var top_back := Kit.back_button(func(): back_requested.emit())
	top_back.name = "TopBack"
	top_back.set_anchors_and_offsets_preset(Control.PRESET_TOP_LEFT)
	top_back.position = Vector2(Tokens.PAD, Tokens.PAD)
	top_back.size = top_back.custom_minimum_size
	add_child(top_back)
	SafeArea.track(top_back)


func _confirm_quit_game() -> void:
	DialogService.confirm({
		"request_id": "settings_quit_game",
		"title": tr("settings_quit_game"),
		"body": tr("settings_quit_game_body"),
		"intent": ConfirmDialog.Intent.DANGER,
		"confirm_text": tr("settings_quit_game"),
		"owner": self,
		"on_result": _on_quit_game_result,
	})


# DialogService 回调固定两个参数（少一个回调体根本不跑）。
func _on_quit_game_result(result: String, _request_id: String) -> void:
	if result != ConfirmDialog.RESULT_CONFIRMED:
		return
	var tree := get_tree()
	# 和点窗口右上角 × 走同一条路：存档（SaveManager）、运营数据（AnalyticsService）
	# 都在 WM_CLOSE_REQUEST 里落盘，直接 quit() 收不到这个通知。
	tree.root.propagate_notification(NOTIFICATION_WM_CLOSE_REQUEST)
	tree.quit()

# V3 P1-09：状态不能只靠颜色。
#
# 迁移前语言、画质、三个无障碍开关的「当前选中」全部只用 modulate 表示。
# 色觉障碍、强光下的手机屏幕、以及任何截图转灰度的场合，这些界面都读不出
# 自己选的是哪一项 —— 而这几项恰好都是「选错了要重新找回来」的设置。
#
# 加一个文字标记，颜色照常保留：两条通道并存，不是用一条换另一条。
const SELECTED_MARK := "✓ "


static func _mark_selected(text: String, selected: bool) -> String:
	var bare := text.trim_prefix(SELECTED_MARK)
	return SELECTED_MARK + bare if selected else bare


func _refresh_quality_buttons() -> void:
	var current := VFXManager.get_quality_tier()
	for i in _quality_btns.size():
		var btn := _quality_btns[i]
		if is_instance_valid(btn):
			var on := i == current
			btn.modulate = Color(1.0, 0.92, 0.7) if on else Color(0.82, 0.78, 0.72)
			btn.text = _mark_selected(btn.text, on)

# 10.10 反馈第 4 条：语音音量滑块旁边那行「语音音量 80%」。
# 只显示百分比、不显示 0 / 1 —— 玩家要的是「多大」，不是浮点数。
func _refresh_music_label() -> void:
	if not is_instance_valid(_music_label):
		return
	_music_label.text = "%s %d%%" % [tr("settings_music_volume"), roundi(PlayerProfile.music_volume * 100.0)]


func _refresh_voice_label() -> void:
	if _voice_label == null or not is_instance_valid(_voice_label):
		return
	var percent := roundi(clampf(float(PlayerProfile.voice_volume), 0.0, 1.0) * 100.0)
	_voice_label.text = "%s %d%%" % [tr("settings_voice_volume"), percent]


func _refresh_presentation_button(key: String) -> void:
	var btn_value = _presentation_btns.get(key)
	if not (btn_value is CheckButton) or not is_instance_valid(btn_value):
		return
	var btn := btn_value as CheckButton
	var on: bool = PlayerProfile.get_presentation_toggle(key)
	btn.button_pressed = on
	btn.modulate = Color(1.0, 0.95, 0.82) if on else Color(0.78, 0.74, 0.68)
	# CheckButton 自带的滑块本身就是第二条通道，但它在低对比度屏上不明显；
	# 再补一句开/关文字，读屏和灰度截图都拿得到。
	btn.text = _toggle_label(str(_presentation_labels.get(key, "")), on)


func _toggle_label(base: String, on: bool) -> String:
	if base.is_empty():
		return ""
	var suffix := tr("settings_toggle_on") if on else tr("settings_toggle_off")
	return "%s  %s" % [base, suffix]


func _refresh_board_guides_button() -> void:
	if not is_instance_valid(_board_guides_btn):
		return
	var on := PlayerProfile.board_readability_enabled
	_board_guides_btn.button_pressed = on
	_board_guides_btn.modulate = Color(1.0, 0.95, 0.82) if on else Color(0.78, 0.74, 0.68)
	_board_guides_btn.text = _toggle_label(tr("settings_board_guides"), on)

# --- 11.29「在线显示」 ---------------------------------------------------------

# 服务器回来的 body -> 只留两个开关。缺字段按默认 'friends'（= 显示），同服务端 get_visibility。
static func visibility_from(body: Variant) -> Dictionary:
	var src: Dictionary = body if body is Dictionary else {}
	return {
		"presence_visibility": str(src.get("presence_visibility", "friends")),
		"room_visibility": str(src.get("room_visibility", "friends")),
	}


# 开关该不该是「开」。'friends' 以外一律算关（服务端只认 friends / nobody 两档）。
static func online_shown(state: Dictionary) -> bool:
	return str(state.get("presence_visibility", "friends")) == "friends"


# 关 / 开 -> 要发给服务器的整份两个开关。**房间开关原样带回去**：接口是整份覆盖，
# 这一页没有房间开关，发默认值会把玩家以前设过的悄悄改掉。
static func visibility_request(state: Dictionary, show_online: bool) -> Dictionary:
	return {
		"presence_visibility": "friends" if show_online else "nobody",
		"room_visibility": str(state.get("room_visibility", "friends")),
	}


func _load_online_state() -> void:
	if not _online_state.is_empty() or _online_busy:
		return
	# 没登录（离线自测、登录还没完成）：读不了也存不了，灰着并说明。
	if not AccountManager.is_logged_in():
		_online_error = "settings_online_status_unavailable"
		_refresh_online_button()
		return
	_online_busy = true
	_online_error = ""
	_refresh_online_button()
	var result: Dictionary = await AccountManager.fetch_presence_visibility()
	_online_busy = false
	if not is_inside_tree():
		return
	if int(result.get("code", 0)) == 200:
		_online_state = visibility_from(result.get("body", {}))
	else:
		# 读失败**不猜**：猜「开」的话玩家以为自己在线显示，其实可能是关的。重开设置页会再读一次。
		_online_error = "settings_online_status_unavailable"
	_refresh_online_button()


func _on_online_toggled(enabled: bool) -> void:
	if _online_busy or _online_state.is_empty():
		# 读到之前 / 正在存的时候开关是灰的，按理点不到；万一点到了就弹回原位。
		_refresh_online_button()
		return
	SfxService.play(SfxService.CUE_SETTINGS_SWITCH)
	var previous: Dictionary = _online_state.duplicate()
	var body := visibility_request(previous, enabled)
	_online_busy = true
	_online_saving_to = 1 if enabled else 0
	_online_error = ""
	_refresh_online_button()
	var result: Dictionary = await AccountManager.update_presence_visibility(
		str(body["presence_visibility"]), str(body["room_visibility"]))
	_online_busy = false
	_online_saving_to = -1
	if not is_inside_tree():
		return
	if int(result.get("code", 0)) == 200:
		_online_state = visibility_from(result.get("body", {}))
	else:
		_online_state = previous
		_online_error = "settings_online_status_save_failed"
	_refresh_online_button()


func _refresh_online_button() -> void:
	if _online_btn == null or not is_instance_valid(_online_btn):
		return
	var known := not _online_state.is_empty()
	var on := online_shown(_online_state) if known else true
	if _online_saving_to >= 0:
		on = _online_saving_to == 1
	# 不发 toggled：发了就会再存一次。
	_online_btn.set_pressed_no_signal(on)
	_online_btn.disabled = _online_busy or not known
	_online_btn.modulate = Color(1.0, 0.95, 0.82) if on else Color(0.78, 0.74, 0.68)
	var base := tr("settings_online_status")
	if not known:
		var reason := _online_error if not _online_error.is_empty() else "settings_online_status_loading"
		_online_btn.text = "%s  %s" % [base, tr(reason)]
	elif not _online_error.is_empty():
		_online_btn.text = "%s · %s" % [_toggle_label(base, on), tr(_online_error)]
	else:
		_online_btn.text = _toggle_label(base, on)


func _refresh_lang_buttons() -> void:
	if not is_instance_valid(_btn_zh) or not is_instance_valid(_btn_en):
		return
	var locale := LocaleManager.get_locale()
	var zh_on := locale == "zh"
	_btn_zh.modulate = Color(1.0, 0.92, 0.7) if zh_on else Color(0.82, 0.78, 0.72)
	_btn_en.modulate = Color(1.0, 0.92, 0.7) if not zh_on else Color(0.82, 0.78, 0.72)
	_btn_zh.text = _mark_selected("中文", zh_on)
	_btn_en.text = _mark_selected("English", not zh_on)

# 9.20 bug 文档第 1 条：在设置页里改成英文必须**当场**变英文。
#
# ★ 根因不是「没人听信号」，而是**翻译键丢了**：`_build()` 里每一处都是
#   `text = tr("settings_xxx")`，取到的是**已翻译好的字符串**；Godot 的自动翻译
#   只会拿节点上现存文本去查表，键名丢了就再也查不回去 —— 于是切到 en 之后
#   这些 Label 原样停在中文，只有重开设置页（`Main._show_settings()` 会重新
#   instantiate）才会走一遍新 locale 下的 `_build()`。
#   本函数此前也只刷了语言按钮的选中态，没管其余文案。
#
# 修法沿用本仓既有约定（`CarrotCampPanelV3._on_locale_changed()`）：整个重建。
# 页面本来就没有需要保留的瞬时状态（开关值都存在 PlayerProfile 里），重建是安全的。
func _on_locale_changed(_locale: String) -> void:
	_build()
