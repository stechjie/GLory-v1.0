extends VBoxContainer

# 七日登录 · 冰雪（服务端 backend/app/seven_day_login.py，奖励表 data/seven_day_login.json）。
#
# 2026-11-29 从商城（ShopScreen）整块搬到「新闻 / 活动」页的「活动」页签：签到这类
# 「每天来领」的东西放活动中心，商城只管买东西。这里是唯一一份实现 —— 商城那边已经删掉，
# 别再抄一份回去（两处各画一套，迟早一处显示能领、一处显示已领）。
#
# 自己拉状态、自己领奖。外面只听 state_changed（页签 / 列表的红点靠它）。
# 开发截图：进树前打 ui_capture_fixture 元数据，值就是 GET /v1/me/seven-day-login 的 body，不发网络请求。

signal state_changed(state: Dictionary)

const Tokens := preload("res://ui/theme/GloryTokens.gd")
const Theming := preload("res://ui/theme/GloryTheme.gd")
const Kit := preload("res://ui/theme/ParchmentKit.gd")
const Currency := preload("res://scripts/account/Currency.gd")
const SfxService := preload("res://ui/services/SfxService.gd")
const ConfirmDialog := preload("res://ui/components/GloryConfirmDialog.gd")
const PrepSkin := preload("res://scenes/prep/PrepSkin.gd")
# 新按钮一律实例化组件，不写 Button.new()：procedural_ui_ratchet 按文件只许降。
const ACTION_BUTTON := preload("res://ui/components/GloryActionButton.tscn")
const ICE_FRAME_TEX := preload("res://assets/ui/shop/frame_7day_ice.png")
const ICE_BOARD_TEX := preload("res://assets/skins/prep/prep_skin_ice/board.png")
const ICE_REVEAL_SHADER := preload("res://assets/ui/shop/ice_reveal.gdshader")
const ICE_SKIN := "prep_skin_ice"
const SECTION_COLOR := Color("8a4b12")
const BAD_COLOR := Color("a3271a")
const GOOD_COLOR := Color("2f7d45")
# 活动页右栏在 1600 宽下约 1080：七张卡一排放得下（7 × 128 + 6 × 8 = 944）。
const REWARD_CARD_SIZE := Vector2(128, 148)

var _state: Dictionary = {}
var _loading := true
var _ice_owned := false
var _busy := false
var _notice := ""
var _notice_bad := false


func _ready() -> void:
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_theme_constant_override("separation", Tokens.GAP_M)
	if has_meta("ui_capture_fixture"):
		var fixture: Variant = get_meta("ui_capture_fixture")
		_state = fixture as Dictionary if fixture is Dictionary else {}
		_loading = false
		_ice_owned = bool(_state.get("completed", false))
		_render()
		state_changed.emit(_state)
		return
	_render()
	reload()


func claimable() -> bool:
	return bool(_state.get("claimable_today", false))


func completed() -> bool:
	return bool(_state.get("completed", false))


func reload() -> void:
	_loading = true
	var login: Dictionary = await AccountManager.fetch_seven_day_login()
	# 冰雪皮肤只从第 7 天来，completed 就等于拥有；再看一眼归属表，是给运营补发过的号兜底。
	var owned: Dictionary = await AccountManager.fetch_entitlements()
	if not is_inside_tree():
		return
	_loading = false
	if int(login.get("code", 0)) / 100 == 2:
		_state = login.get("body", {}) as Dictionary
	if int(owned.get("code", 0)) / 100 == 2:
		_ice_owned = ICE_SKIN in ((owned.get("body", {}) as Dictionary).get("items", []) as Array)
	_ice_owned = _ice_owned or completed()
	_render()
	state_changed.emit(_state)


# --- 渲染 ---------------------------------------------------------------------

func _render() -> void:
	for child in get_children():
		remove_child(child)
		child.queue_free()

	add_child(_label(_t("七日登录 · 冰雪觉醒", "Seven days · Frost awakening"), Tokens.FONT_TITLE, Kit.INK))
	add_child(_label(_t("每天主动领取一次，点亮一片冰雪；累计七天（不必连续）即可永久解锁冰雪棋盘。",
		"Claim once per game day to reveal the frost board. Seven claims (not necessarily in a row) unlock it for good."),
		Tokens.FONT_CAPTION, Kit.INK_SOFT))
	if not _notice.is_empty():
		add_child(_label(_notice, Tokens.FONT_BODY, BAD_COLOR if _notice_bad else GOOD_COLOR))

	var status_text := ""
	if _loading:
		status_text = _t("正在载入…", "Loading…")
	elif _state.is_empty():
		status_text = _t("活动状态暂时无法加载", "Event status unavailable")
	elif completed():
		status_text = _t("全部奖励已领取", "All rewards claimed")
	elif claimable():
		status_text = _t("今日可领取", "Ready to claim")
	else:
		status_text = _t("明日继续点亮", "Return next game day")
	add_child(_label(status_text, Tokens.FONT_BUTTON, SECTION_COLOR))

	var rewards: Array = _state.get("rewards", [])
	if rewards.is_empty():
		# 拉不到状态时照样把七天的奖励摆出来（全显示「未解锁」），玩家知道这活动给什么。
		var fallback: Variant = JSON.parse_string(FileAccess.get_file_as_string("res://data/seven_day_login.json"))
		if fallback is Dictionary:
			rewards = (fallback as Dictionary).get("rewards", [])
	var strip := HBoxContainer.new()
	strip.add_theme_constant_override("separation", Tokens.GAP_S)
	strip.custom_minimum_size.y = REWARD_CARD_SIZE.y
	add_child(strip)
	for raw in rewards:
		strip.add_child(_reward_card(raw as Dictionary))

	var progress := int(_state.get("ice_skin_progress", 0))
	var top := HBoxContainer.new()
	top.custom_minimum_size.y = 185
	top.add_theme_constant_override("separation", Tokens.GAP_M)
	add_child(top)
	var stage := Control.new()
	stage.custom_minimum_size = Vector2(0, 185)
	stage.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	stage.clip_contents = true
	top.add_child(stage)
	var image := TextureRect.new()
	image.texture = ICE_BOARD_TEX
	image.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	image.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	image.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	image.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var reveal := ShaderMaterial.new()
	reveal.shader = ICE_REVEAL_SHADER
	reveal.set_shader_parameter("progress", float(7 if _ice_owned else progress))
	image.material = reveal
	stage.add_child(image)
	var badge := Kit.gold_badge(_t("冰雪点亮  %d / 7" % progress, "FROST REVEALED  %d / 7" % progress), 16)
	badge.position = Vector2(16, 12)
	stage.add_child(badge)

	var side_panel := PanelContainer.new()
	side_panel.custom_minimum_size.x = 300
	side_panel.add_theme_stylebox_override("panel", Kit.box("card"))
	top.add_child(side_panel)
	var side := VBoxContainer.new()
	side.add_theme_constant_override("separation", Tokens.GAP_S)
	side_panel.add_child(side)
	var frame := TextureRect.new()
	frame.texture = ICE_FRAME_TEX
	frame.custom_minimum_size = Vector2(86, 86)
	frame.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	frame.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	side.add_child(frame)
	var note := _label(_t("第 6 天获得限定头像框；第 7 天自动解锁冰雪棋盘。",
		"Day six grants the exclusive frame. Day seven unlocks the frost board."), Tokens.FONT_CAPTION, Kit.INK_SOFT)
	side.add_child(note)
	if _ice_owned:
		var in_use := PrepSkin.active_id == ICE_SKIN
		var equip: Button = ACTION_BUTTON.instantiate()
		equip.text = _t("使用中", "In use") if in_use else _t("立即使用冰雪棋盘", "Equip frost board")
		equip.disabled = in_use or _busy
		equip.custom_minimum_size.y = Tokens.TOUCH_MIN
		equip.theme_type_variation = Theming.VARIATION_PRIMARY
		equip.pressed.connect(_equip_ice)
		side.add_child(equip)


func _reward_card(reward: Dictionary) -> Control:
	var day := int(reward.get("day", 0))
	# 10.01 反馈（第 2 条 2）：签到领取后仍显示「未解锁」。服务端 claimed_days 是 JSON 数字数组，
	# Godot 把 JSON 数字一律解析成 float，而 Godot 4 的 `int in Array` 是类型严格比较
	# （`2 in [1.0, 2.0]` == false）。所以逐项取整后再比。
	var done := false
	for raw_day in _state.get("claimed_days", []):
		if int(raw_day) == day:
			done = true
			break
	var ready := day == int(_state.get("current_day", 0)) and claimable()
	var reward_type := str(reward.get("reward_type", ""))
	var amount := int(reward.get("amount", 0))

	var card := PanelContainer.new()
	card.name = "Day_%d" % day
	card.custom_minimum_size = REWARD_CARD_SIZE
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	# 已领取：压暗；今天能领：金色底；其余：羊皮纸
	card.add_theme_stylebox_override("panel", Kit.box("slot", Vector4(10, 17, 10, 14),
		Color(0.78, 0.74, 0.68) if done else (Color(1.0, 0.86, 0.58) if ready else Color.WHITE)))
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 3)
	card.add_child(col)
	var title := _label(_t("第 %d 天", "DAY %d") % day, Tokens.FONT_CAPTION, SECTION_COLOR)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	col.add_child(title)
	var icon := TextureRect.new()
	icon.texture = ICE_FRAME_TEX if reward_type == "avatar_frame" else Currency.icon(
		"coin" if reward_type == "coin" else "diamond")
	icon.custom_minimum_size = Vector2(48, 48)
	icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	col.add_child(icon)
	var money := "%d %s" % [amount, _t("金币", "coins") if reward_type == "coin" else _t("钻石", "gems")]
	var caption_text := money
	if reward_type == "avatar_frame":
		caption_text = _t("限定头像框", "Exclusive frame")
	elif not str(reward.get("extra_unlock", "")).is_empty():
		caption_text = _t("%s + 棋盘", "%s + board") % money
	var caption := _label(caption_text, Tokens.FONT_CAPTION, Kit.INK)
	caption.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	col.add_child(caption)
	var button: Button = ACTION_BUTTON.instantiate()
	button.custom_minimum_size = Vector2(0, 44)
	button.add_theme_font_size_override("font_size", 16)
	button.text = _t("已领取 ✓", "Claimed ✓") if done else (
		_t("领取", "Claim") if ready else _t("未解锁", "Locked"))
	button.disabled = not ready or _busy
	if ready:
		button.theme_type_variation = Theming.VARIATION_PRIMARY
		button.pressed.connect(_claim)
	col.add_child(button)
	return card


# --- 领奖 / 使用 ------------------------------------------------------------------

func _claim() -> void:
	if _busy:
		return
	_busy = true
	var previous_progress := int(_state.get("ice_skin_progress", 0))
	var result: Dictionary = await AccountManager.claim_seven_day_login()
	_busy = false
	if not is_inside_tree():
		return
	if int(result.get("code", 0)) / 100 != 2:
		# 回执可能丢在路上而服务端其实已经记了账。先读一次服务端状态再决定报不报错，
		# 免得卡片还亮着「领取」引玩家再点一次。
		var refreshed: Dictionary = await AccountManager.fetch_seven_day_login()
		if not is_inside_tree():
			return
		if int(refreshed.get("code", 0)) / 100 == 2:
			_state = refreshed.get("body", {}) as Dictionary
		if int(_state.get("ice_skin_progress", 0)) > previous_progress:
			_set_notice(_t("今天的奖励已到账", "Today's reward is in your account"), false)
		else:
			_set_notice(str(result.get("error", _t("领取失败", "Claim failed"))), true)
		_render()
		state_changed.emit(_state)
		return
	var body: Dictionary = result.get("body", {})
	var reward: Dictionary = body.get("reward", {})
	if str(reward.get("reward_type", "")) in ["diamond", "coin"]:
		SfxService.play(SfxService.CUE_UI_CURRENCY_GAIN)
	if bool(body.get("skin_unlocked", false)):
		_ice_owned = true
	var fresh: Dictionary = await AccountManager.fetch_seven_day_login()
	if not is_inside_tree():
		return
	if int(fresh.get("code", 0)) / 100 == 2:
		_state = fresh.get("body", {}) as Dictionary
	_ice_owned = _ice_owned or completed()
	_set_notice("", false)
	_render()
	state_changed.emit(_state)
	if bool(body.get("skin_unlocked", false)):
		DialogService.confirm({"owner": self, "title": _t("冰雪之境已解锁！", "Frost realm unlocked!"),
			"body": _t("七日点亮完成。冰雪棋盘已永久进入你的账号。", "The frost board is now permanently yours."),
			"confirm_text": _t("立即使用", "Equip now"), "cancel_text": _t("稍后", "Later"),
			"on_result": func(answer: String, _id: String) -> void:
				if answer == ConfirmDialog.RESULT_CONFIRMED:
					_equip_ice()})
	else:
		DialogService.info({"owner": self, "title": _t("奖励已领取", "Reward claimed"),
			"body": _t("冰雪之境已点亮第 %d 片。" % int(body.get("day", 0)),
				"Frost reveal: %d of 7." % int(body.get("day", 0)))})


# 与商城外观页、备战页同一条路（PlayerProfile.set_prep_skin）：存服务端、改 PrepSkin.active_id、发 prep_skin_changed。
func _equip_ice() -> void:
	if _busy:
		return
	_busy = true
	var code: int = await PlayerProfile.set_prep_skin(ICE_SKIN)
	_busy = false
	if not is_inside_tree():
		return
	if code / 100 == 2:
		_set_notice(_t("冰雪棋盘已使用", "Frost board equipped"), false)
	else:
		_set_notice(_t("使用失败", "Could not equip"), true)
	_render()


# --- 小工具 -------------------------------------------------------------------

func _label(text: String, font_size: int, color: Color) -> Label:
	var label := Label.new()
	label.text = text
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	return label


func _set_notice(text: String, bad: bool) -> void:
	_notice = text
	_notice_bad = bad


func _english() -> bool:
	return LocaleManager.get_locale().begins_with("en")


func _t(zh: String, en: String) -> String:
	return en if _english() else zh
