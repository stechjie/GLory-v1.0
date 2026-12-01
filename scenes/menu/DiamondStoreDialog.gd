extends Control

# 钻石宝库：充值（docs/充值系统设计.md 第二、五、九节）。界面是 lenoliew 09-30 做的那版，档位改成问服务器。
#
# 数字都不是这里算的：钻石数、首充、余额问账号服务器（GET /v1/iap/catalog）。当地价格安卓问 Google
# （BillingBridge.prices）；Steam 不给游戏查价格，用服务器按玩家钱包币种给的 steam_charge。
# 查不到价格的档不给购买按钮，不自己编一个价格。
#
# 买一档（安卓）：建单 → 弹 Google 付款页 → 把付款凭证交给服务器 → 服务器答复 credited / pending / cancelled。
# 买一档（Steam）：建单时服务器向 Steam 下单 → Steam 在游戏画面上弹确认窗口 → 把玩家点了什么告诉服务器，
# 服务器问 Steam、扣款、入账。确认窗口用不了就改在浏览器里确认，之后隔几秒请服务器问一次 Steam。
# 到没到账只看服务器的 status。🔴 503、断网、超时一律显示「处理中」，不显示失败：
# 钱多半已经扣了，只是这一趟没核实完。安卓下次启动会再交一次（AccountManager.recover_purchases），
# Steam 的单服务器每分钟自己扫（app/iap_sync.py），入了账发邮件。
#
# 通行证模式（2026-12-01，docs/赛季通行证设计.md 第十一节）：通行证页「开通 VIP」打开的也是这个窗口，
# 实例化前 set_meta("pass_mode", true)。档位换成 GET /v1/iap/pass-catalog（VIP / 豪华 / 升级豪华），
# 建单、付款、核实、轮询全是同一套 —— 服务器那边也是同一套（app/iap.py），只是入账时开通通行证。

signal balance_changed(diamond: int)
# 通行证模式：开通成功（或者改成了钻石）。通行证页据此重新拉状态。
signal pass_changed

# 11.11 羊皮纸风（ui/theme/ParchmentKit.gd）
const Kit := preload("res://ui/theme/ParchmentKit.gd")
const UiJuice := preload("res://ui/theme/UiJuice.gd")
const Tokens := preload("res://ui/theme/GloryTokens.gd")
const Theming := preload("res://ui/theme/GloryTheme.gd")
const ACTION_BUTTON := preload("res://ui/components/GloryActionButton.tscn")
const Currency := preload("res://scripts/account/Currency.gd")
const BillingBridge := preload("res://scripts/account/BillingBridge.gd")
const SteamBridge := preload("res://scripts/account/SteamBridge.gd")

# 「处理中」之后每隔几秒问一次服务器这张单入账没有，问几次。
const POLL_ORDER_SEC := 3.0
const POLL_ORDER_TIMES := 10
# Steam 确认窗口等这么久还没结果，就给玩家一个「改用浏览器付款」的按钮（窗口可能弹不出来）。
const STEAM_WEB_OFFER_SEC := 15.0
# 浏览器付款时拿不到确认窗口的回调：隔几秒请服务器问一次 Steam，问满十分钟。
# 之后关了窗口也不要紧，服务器每分钟自己扫，入了账发邮件。
const STEAM_WEB_POLL_SEC := 5.0
const STEAM_WEB_POLL_TIMES := 120

# 截图工具（tools/shop_bag_ui_capture.gd）的假档位：不联网也能画出卡片。只在 ui_capture_fixture 时用。
const FIXTURE_PRODUCTS := [
	{"id": "diamond_pack_1", "diamond": 50, "bonus": 0, "first_bonus": true},
	{"id": "diamond_pack_2", "diamond": 200, "bonus": 20, "first_bonus": true},
	{"id": "diamond_pack_3", "diamond": 500, "bonus": 60, "first_bonus": false},
]
const FIXTURE_PRICES := {"diamond_pack_1": "RM 4.90", "diamond_pack_2": "RM 19.90", "diamond_pack_3": "RM 49.90"}
const FIXTURE_PASS_PRODUCTS := [
	{"id": "season_pass_vip", "pass_kind": "vip", "fallback_diamond": 420},
	{"id": "season_pass_deluxe", "pass_kind": "deluxe", "fallback_diamond": 1050},
]
const FIXTURE_PASS_PRICES := {"season_pass_vip": "RM 41.90", "season_pass_deluxe": "RM 104.90",
	"season_pass_upgrade": "RM 62.90"}
const TEX_PASS := preload("res://assets/ui/parchment_kit/chest_closed.png")

var _balance := -1
var _pass_mode := false
# 通行证模式：豪华 / 升级立即送几级（服务器给的，写在卡片上）。
var _bonus_levels := 30
var _balance_label: Label
var _row: HBoxContainer
var _foot: Label
var _platform := ""
var _products: Array = []
var _prices: Dictionary = {}
# 这个号绑的 Steam 钱包币种（服务器查的）；空串 = 没查到，价格按马币显示。
var _steam_wallet := ""
var _busy := false
# 正在等 Steam 确认窗口；玩家点了「改用浏览器付款」就不再等。
var _waiting_overlay := false
var _switch_to_web := false
var _overlay_round := 0
var _web_button: Button
# 游客提醒只问一次：点过「继续」这次打开窗口期间就不再拦。
var _guest_ok := false
var _guest_panel: Control = null


func _ready() -> void:
	theme = Kit.theme()
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_pass_mode = bool(get_meta("pass_mode", false))
	_build()
	if has_meta("ui_capture_fixture"):
		if _pass_mode:
			var fixture = get_meta("ui_capture_fixture")
			_products = (fixture as Array).duplicate(true) if fixture is Array and not (fixture as Array).is_empty() \
				else FIXTURE_PASS_PRODUCTS.duplicate(true)
			_prices = FIXTURE_PASS_PRICES.duplicate()
		else:
			_products = FIXTURE_PRODUCTS.duplicate(true)
			_prices = FIXTURE_PRICES.duplicate()
		_render()
		return
	_load()


func is_pass_mode() -> bool:
	return _pass_mode


func _load() -> void:
	_platform = BillingBridge.platform()
	if _platform.is_empty():
		if OS.has_feature("windows"):
			# 电脑版只能用 Steam 付：Steam 没开、没登录，或者不是从 Steam 启动的。
			_set_foot(_t("请先打开并登录 Steam，从 Steam 启动游戏后再充值。",
				"Open Steam, sign in, and launch the game from Steam to buy diamonds."))
		else:
			_set_foot(_t("这台设备暂时还不能充值。", "Top-ups are not available on this device yet."))
		_load_balance_only()
		return
	if _platform == "google" and not BillingBridge.installed_from_play():
		# 直发的 APK 用不了 Play 结算（docs/充值系统设计.md 第十节）。
		_set_foot(_t("请从 Google Play 下载正式版后再充值。", "Install the game from Google Play to buy diamonds."))
		_load_balance_only()
		return
	if _platform == "apple" and not BillingBridge.can_make_payments():
		_set_foot(_t("此设备已限制 App Store 内购买。", "In-App Purchases are restricted on this device."))
		_load_balance_only()
		return
	if not await _load_catalog():
		return
	if _platform == "steam":
		_prices = steam_prices(_products)
		_render()
		_set_foot(steam_price_note(_steam_wallet, _products, LocaleManager.get_locale().begins_with("en"), _pass_mode))
		return
	var ids: Array = []
	for product in _products:
		ids.append(str((product as Dictionary).get("id", "")))
	_prices = await BillingBridge.prices(get_tree(), ids)
	if not is_inside_tree():
		return
	_render()
	if _prices.is_empty():
		_set_foot(_t("读不到商店价格，请稍后再试。", "Could not load store prices. Try again later."))


# 拉档位与余额。失败时把原因写在页脚，返回 false。
func _load_catalog() -> bool:
	if _pass_mode:
		return await _load_pass_catalog()
	_set_foot(_t("正在读取档位…", "Loading bundles…"))
	var result: Dictionary = await AccountManager.fetch_iap_catalog(_platform)
	if not is_inside_tree():
		return false
	if int(result.get("code", 0)) / 100 != 2:
		_set_foot(_t("读取档位失败，请稍后再试。", "Could not load bundles. Try again later."))
		return false
	var body: Dictionary = result.get("body", {})
	_set_balance(int(body.get("diamond", 0)))
	if not bool(body.get("open", false)):
		_set_foot(_t("充值暂未开放。", "Top-ups are not open yet."))
		return false
	_products = body.get("products", [])
	_steam_wallet = str(body.get("steam_wallet_currency", ""))
	_set_foot(_t("钻石由服务器确认后到账。", "Diamonds are added once the server confirms the payment."))
	return true


# 通行证模式的档位：这个人现在能买的（没 VIP：VIP / 豪华；VIP：升级豪华）。不卖时页脚写服务器给的原因。
func _load_pass_catalog() -> bool:
	_set_foot(_t("正在读取…", "Loading…"))
	var result: Dictionary = await AccountManager.fetch_pass_catalog(_platform)
	if not is_inside_tree():
		return false
	if int(result.get("code", 0)) / 100 != 2:
		_set_foot(str(result.get("error", "")) if not str(result.get("error", "")).is_empty()
			else _t("读取失败，请稍后再试。", "Could not load. Try again later."))
		return false
	var body: Dictionary = result.get("body", {})
	_load_balance_only()
	_bonus_levels = int(body.get("bonus_levels", _bonus_levels))
	_products = body.get("products", [])
	_steam_wallet = str(body.get("steam_wallet_currency", ""))
	if not bool(body.get("open", false)):
		_products = []
		_render()
		_set_foot(_t("购买暂未开放。", "Purchases are not open yet."))
		return false
	if _products.is_empty():
		_render()
		var reason := str(body.get("reason", ""))
		_set_foot(reason if not reason.is_empty() else _t("现在没有可以购买的通行证。", "Nothing to buy right now."))
		return false
	_set_foot(pass_foot_text(LocaleManager.get_locale().begins_with("en")))
	return true


static func pass_foot_text(english: bool) -> String:
	return "Unlocked for this season once the server confirms the payment." if english \
		else "付款经服务器确认后，本赛季立即生效。"


func _load_balance_only() -> void:
	var result: Dictionary = await AccountManager.fetch_wallet()
	if is_inside_tree() and int(result.get("code", 0)) / 100 == 2:
		_set_balance(int((result.get("body", {}) as Dictionary).get("diamond", 0)))


func _set_balance(value: int) -> void:
	_balance = value
	if _balance_label == null:
		return
	_balance_label.text = Currency.comma(value) if value >= 0 else "-" + Currency.comma(-value)
	# 欠账时是负数（docs/充值系统设计.md 第七节），标红。
	_balance_label.add_theme_color_override("font_color", Color("8a4b12") if value >= 0 else Color("a3271a"))


func _set_foot(text: String) -> void:
	if _foot != null:
		_foot.text = text


func _build() -> void:
	var dim := ColorRect.new()
	dim.color = Tokens.SHOP_MODAL_DIM
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(dim)
	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(center)
	# 遮罩铺满全屏，弹窗本身在安全区里居中（ui/services/SafeArea.gd）。
	SafeArea.track(center)
	var shell := PanelContainer.new()
	shell.custom_minimum_size = Vector2(1130, 445)
	shell.add_theme_stylebox_override("panel", Kit.box("panel", Vector4(66, 46, 66, 34)))
	center.add_child(shell)
	var content := VBoxContainer.new()
	content.add_theme_constant_override("separation", Tokens.GAP_M)
	shell.add_child(content)
	var header := HBoxContainer.new()
	content.add_child(header)
	var title_slot := HBoxContainer.new()
	title_slot.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_slot.add_child(Kit.title_banner(_t("开通通行证", "Season Pass") if _pass_mode
		else _t("钻石宝库", "Diamond vault"), 64.0, 26))
	header.add_child(title_slot)
	var wallet_icon := TextureRect.new()
	wallet_icon.texture = Currency.icon("diamond")
	wallet_icon.custom_minimum_size = Vector2(30, 30)
	wallet_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	wallet_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	header.add_child(wallet_icon)
	_balance_label = Label.new()
	_balance_label.custom_minimum_size.x = 88
	_balance_label.add_theme_font_size_override("font_size", Tokens.FONT_BUTTON)
	header.add_child(_balance_label)
	if _balance >= 0:
		_set_balance(_balance)
	else:
		_balance_label.text = "—"
		_balance_label.add_theme_color_override("font_color", Color("8a4b12"))
	var close := Kit.close_button(queue_free, 50.0)
	header.add_child(close)
	UiJuice.pop_in([shell], 0.0, 0.0, 0.88)
	var subtitle := Label.new()
	subtitle.text = _t("只对本赛季有效 · VIP 解锁 VIP 奖励轨，不卖任何影响胜负的东西",
		"This season only · VIP unlocks the VIP reward track; nothing that affects winning") if _pass_mode \
		else _t("选择钻石档位 · 每档第一次购买双倍", "Choose a bundle · first purchase of each bundle is doubled")
	subtitle.add_theme_font_size_override("font_size", Tokens.FONT_BODY)
	subtitle.add_theme_color_override("font_color", Kit.INK_SOFT)
	content.add_child(subtitle)
	_row = HBoxContainer.new()
	_row.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_row.add_theme_constant_override("separation", Tokens.GAP_S)
	content.add_child(_row)
	_foot = Label.new()
	_foot.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_foot.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_foot.add_theme_font_size_override("font_size", Tokens.FONT_CAPTION)
	_foot.add_theme_color_override("font_color", Kit.INK_SOFT)
	content.add_child(_foot)
	# 只在等 Steam 确认窗口等久了才出现（STEAM_WEB_OFFER_SEC）。
	_web_button = ACTION_BUTTON.instantiate()
	_web_button.text = _t("确认窗口没出现？改用浏览器付款", "No Steam window? Pay in the browser")
	_web_button.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	_web_button.custom_minimum_size = Vector2(0, Tokens.TOUCH_MIN)
	_web_button.visible = false
	_web_button.pressed.connect(func() -> void: _switch_to_web = true)
	content.add_child(_web_button)


func _render() -> void:
	for child in _row.get_children():
		child.queue_free()
	for raw in _products:
		_row.add_child(_product_card(raw as Dictionary))


func _product_card(product: Dictionary) -> Control:
	if _pass_mode:
		return _pass_card(product)
	var card := PanelContainer.new()
	card.custom_minimum_size = Vector2(195, 225)
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override("panel", Kit.box("card", Vector4(16, 22, 16, 16),
		Color(1.0, 0.92, 0.72) if bool(product.get("first_bonus", false)) else Color.WHITE))
	var col := VBoxContainer.new()
	col.alignment = BoxContainer.ALIGNMENT_CENTER
	col.add_theme_constant_override("separation", Tokens.GAP_S)
	card.add_child(col)
	var icon := TextureRect.new()
	icon.texture = Currency.icon("diamond")
	icon.custom_minimum_size.y = 60
	icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	col.add_child(icon)
	var amount := Label.new()
	amount.text = Currency.comma(int(product.get("diamond", 0)))
	amount.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	amount.add_theme_font_size_override("font_size", Tokens.FONT_TITLE)
	amount.add_theme_color_override("font_color", Color("8a4b12"))
	col.add_child(amount)
	var extra := Label.new()
	extra.text = bonus_text(product, LocaleManager.get_locale().begins_with("en"))
	extra.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	extra.add_theme_font_size_override("font_size", Tokens.FONT_CAPTION)
	extra.add_theme_color_override("font_color",
		Color("8a4b12") if bool(product.get("first_bonus", false)) else Kit.INK_SOFT)
	col.add_child(extra)
	var button: Button = ACTION_BUTTON.instantiate()
	var id := str(product.get("id", ""))
	var price := str(_prices.get(id, ""))
	button.text = price if not price.is_empty() else _t("暂不可买", "Unavailable")
	button.disabled = price.is_empty() or _busy
	button.set_meta("product_id", id)
	# 宽度跟卡片走（卡片 195）。GloryActionButton 自带 280 的最小宽：只改高度的话卡片
	# 会被撑宽，比设计的 1130 宽出一截，手机横屏两头钻进灵动岛 / 圆角。
	button.custom_minimum_size = Vector2(0, Tokens.TOUCH_MIN)
	button.pressed.connect(func() -> void: _on_buy(product))
	Kit.style_plate(button, true)
	col.add_child(button)
	return card


# 通行证模式的卡片：名字、说明、价格键。豪华那张底色金一点。
func _pass_card(product: Dictionary) -> Control:
	var kind := str(product.get("pass_kind", ""))
	var english := LocaleManager.get_locale().begins_with("en")
	var card := PanelContainer.new()
	card.name = "Pass_%s" % kind
	card.custom_minimum_size = Vector2(300, 260)
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override("panel", Kit.box("card", Vector4(20, 22, 20, 16),
		Color(1.0, 0.92, 0.72) if kind != "vip" else Color.WHITE))
	var col := VBoxContainer.new()
	col.alignment = BoxContainer.ALIGNMENT_CENTER
	col.add_theme_constant_override("separation", Tokens.GAP_S)
	card.add_child(col)
	var icon := TextureRect.new()
	icon.texture = TEX_PASS
	icon.custom_minimum_size.y = 64
	icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	col.add_child(icon)
	var title := Label.new()
	title.name = "Title"
	title.text = pass_title(kind, english)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", Tokens.FONT_TITLE)
	title.add_theme_color_override("font_color", Color("8a4b12"))
	col.add_child(title)
	var detail := Label.new()
	detail.name = "Detail"
	detail.text = pass_detail(kind, _bonus_levels, english)
	detail.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	detail.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	detail.custom_minimum_size.x = 250
	detail.add_theme_font_size_override("font_size", Tokens.FONT_CAPTION)
	detail.add_theme_color_override("font_color", Kit.INK_SOFT)
	col.add_child(detail)
	var button: Button = ACTION_BUTTON.instantiate()
	var id := str(product.get("id", ""))
	var price := str(_prices.get(id, ""))
	button.name = "Buy"
	button.text = price if not price.is_empty() else _t("暂不可买", "Unavailable")
	button.disabled = price.is_empty() or _busy
	button.set_meta("product_id", id)
	button.custom_minimum_size = Vector2(0, Tokens.TOUCH_MIN)
	button.pressed.connect(func() -> void: _on_buy(product))
	Kit.style_plate(button, true)
	col.add_child(button)
	return card


static func pass_title(kind: String, english: bool) -> String:
	match kind:
		"deluxe":
			return "Deluxe" if english else "豪华版"
		"upgrade":
			return "Upgrade to Deluxe" if english else "升级豪华"
	return "VIP"


static func pass_detail(kind: String, bonus_levels: int, english: bool) -> String:
	match kind:
		"deluxe":
			return ("VIP + %d levels right away" if english else "VIP + 立即升 %d 级") % bonus_levels
		"upgrade":
			return ("Already VIP · +%d levels right away" if english else "已是 VIP · 立即升 %d 级") % bonus_levels
	return "Unlock the VIP reward track. Rewards for levels you already reached can be claimed at once." if english \
		else "解锁 VIP 奖励轨，已经到的等级马上能补领。"


# 卡片上基础量下面那一行。首充 = 再给一份基础量，代替平时加送（docs/充值系统设计.md 第二节）。
static func bonus_text(product: Dictionary, english: bool) -> String:
	var base := int(product.get("diamond", 0))
	var bonus := int(product.get("bonus", 0))
	if bool(product.get("first_bonus", false)):
		return ("First purchase ×2 · +%s" if english else "首充双倍 · 再送 %s") % Currency.comma(base)
	if bonus > 0:
		return ("+%s bonus" if english else "加送 %s") % Currency.comma(bonus)
	return ""


# Steam 不给游戏查价格：显示服务器给的 steam_charge，就是下单时会报给 Steam 的那个价。没有的档不在里面。
static func steam_prices(products: Array) -> Dictionary:
	var out := {}
	for raw in products:
		var product: Dictionary = raw
		var charge: Dictionary = product.get("steam_charge", {})
		var text := money_text(str(charge.get("currency", "")), int(charge.get("amount", 0)))
		if not text.is_empty():
			out[str(product.get("id", ""))] = text
	return out


# 最小货币单位 → 「RM 5.00」「US$1.19」。目录里只有这两种（data/iap_products.json），别的照币种代码写。
static func money_text(currency: String, amount: int) -> String:
	if currency.is_empty() or amount <= 0:
		return ""
	var value := "%d.%02d" % [amount / 100, amount % 100]
	match currency:
		"MYR":
			return "RM " + value
		"USD":
			return "US$" + value
	return "%s %s" % [currency, value]


# Steam 价格下面那句话：查不到钱包币种时按马币显示，要说明以 Steam 为准；钱包不是这个币种时 Steam 会换算。
static func steam_price_note(wallet_currency: String, products: Array, english: bool, pass_mode := false) -> String:
	if wallet_currency.is_empty():
		return "Prices shown in RM. The Steam window shows the exact amount before you pay." if english \
			else "价格按马币显示，实际金额以 Steam 确认窗口为准。"
	var charged := ""
	if not products.is_empty():
		charged = str(((products[0] as Dictionary).get("steam_charge", {}) as Dictionary).get("currency", ""))
	if not charged.is_empty() and charged != wallet_currency:
		return "Steam converts this into your wallet currency when you pay." if english \
			else "Steam 付款时会按汇率换算成你钱包的币种。"
	if pass_mode:
		return pass_foot_text(english)
	return "Diamonds are added once the server confirms the payment." if english else "钻石由服务器确认后到账。"


# 浏览器付款只打开 Steam 自己的页面。网址是服务器转来的 Steam 原话，这里再挡一道：不是 steampowered.com 的不开。
static func is_steam_checkout_url(url: String) -> bool:
	if not url.begins_with("https://"):
		return false
	var host := url.trim_prefix("https://").get_slice("/", 0).to_lower()
	return host == "steampowered.com" or host.ends_with(".steampowered.com")


func _set_buttons_enabled(enabled: bool) -> void:
	for card in _row.get_children():
		for node in card.find_children("*", "Button", true, false):
			var id := str(node.get_meta("product_id", ""))
			(node as Button).disabled = not enabled or str(_prices.get(id, "")).is_empty()


func _on_buy(product: Dictionary) -> void:
	if _busy:
		return
	if AccountManager.is_guest() and not _guest_ok:
		_ask_guest(product)
		return
	await _buy(product)


# 游客号付款前提醒一次（docs/充值系统设计.md 第一节「游客能充」）。
func _ask_guest(product: Dictionary) -> void:
	if _guest_panel != null:
		return
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override("panel", Kit.box("panel", Vector4(60, 44, 60, 32)))
	panel.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	panel.custom_minimum_size = Vector2(620, 0)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", Tokens.GAP_M)
	panel.add_child(col)
	var text := Label.new()
	text.text = guest_warning_text(LocaleManager.get_locale().begins_with("en"))
	text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	text.custom_minimum_size.x = 580
	col.add_child(text)
	var buttons := HBoxContainer.new()
	buttons.alignment = BoxContainer.ALIGNMENT_CENTER
	buttons.add_theme_constant_override("separation", Tokens.GAP_M)
	col.add_child(buttons)
	var go: Button = ACTION_BUTTON.instantiate()
	go.text = _t("继续购买", "Continue")
	go.pressed.connect(func() -> void:
		_guest_ok = true
		_close_guest_panel()
		_buy(product))
	buttons.add_child(go)
	var back: Button = ACTION_BUTTON.instantiate()
	back.text = _t("先不买", "Not now")
	back.pressed.connect(_close_guest_panel)
	buttons.add_child(back)
	_guest_panel = panel
	add_child(panel)


static func guest_warning_text(english: bool) -> String:
	if BillingBridge.platform() == "apple":
		return "You are playing as a guest. Link your account on the profile page before purchasing to keep access if you reinstall or change devices." if english else "你现在是游客号。建议购买前在资料页绑定账号，以免卸载游戏或换设备后无法找回账号和钻石。"
	if english:
		return "You are playing as a guest. If you uninstall the game or change phones, this account and its diamonds cannot be recovered. Link Google on the profile page first to keep them."
	return "你现在是游客号。卸载游戏或换手机后，这个号和里面的钻石都找不回来。建议先在资料页绑定 Google。"


func _close_guest_panel() -> void:
	if _guest_panel != null:
		_guest_panel.queue_free()
		_guest_panel = null


func _buy(product: Dictionary) -> void:
	if _platform == "steam":
		await _buy_steam(product, not SteamBridge.overlay_ready())
		return
	var id := str(product.get("id", ""))
	_busy = true
	_set_buttons_enabled(false)
	_set_foot(_t("正在下单…", "Placing order…"))
	var created: Dictionary = await AccountManager.create_iap_order(
		AccountManager.new_client_order_id(), _platform, id)
	if not is_inside_tree():
		return
	if int(created.get("code", 0)) / 100 != 2:
		_done(str(created.get("error", _t("下单失败，请稍后再试", "Could not place the order. Try again later."))))
		return
	var order: Dictionary = created.get("body", {})
	var order_id := str(order.get("order_id", ""))
	_set_foot(_t("请在 App Store 付款页完成付款", "Complete the payment on the App Store sheet")
		if _platform == "apple" else _t("请在 Google 付款页完成付款", "Complete the payment on the Google Play sheet"))
	var paid: Dictionary = await BillingBridge.purchase(
		get_tree(), id, str(order.get("obfuscated_account_id", "")), order_id)
	if not is_inside_tree():
		return
	match str(paid.get("state", "")):
		"purchased":
			_set_foot(_t("付款成功，正在确认…", "Payment done, confirming…"))
			var confirmed: Dictionary = await AccountManager.confirm_store_purchase(order_id, str(paid["token"]))
			await BillingBridge.finish_if_confirmed(Engine.get_main_loop() as SceneTree,
				str(paid.get("transaction_id", "")), order_id, confirmed)
			if not is_inside_tree():
				return
			await _show_outcome(confirmed, order_id)
		"pending":
			_done(_t("付款处理中，完成后通行证会自动开通。", "Payment pending. The pass unlocks once it completes.") if _pass_mode
				else _t("付款处理中，完成后钻石会自动到账。", "Payment pending. Diamonds will be added once it completes."))
		"cancelled":
			_done(_t("已取消。", "Cancelled."))
		"already_owned":
			# 这一档有一笔付了还没处理完的：先把它交了，再让玩家看余额。
			await AccountManager.recover_purchases()
			if is_inside_tree():
				_done(_t("上一笔付款已重新提交，稍后自动生效。", "Your previous payment was resubmitted and will apply shortly.") if _pass_mode
					else _t("上一笔付款已重新提交，钻石会自动到账。", "Your previous payment was resubmitted. Diamonds will be added shortly."))
				_load_balance_only()
		"busy":
			_done(_t("已经有一个付款页开着。", "A payment is already in progress."))
		"timeout":
			_done(processing_text(LocaleManager.get_locale().begins_with("en"), _pass_mode))
		_:
			_done(_t("付款没有完成，请稍后再试。", "The payment did not go through. Try again later."))


# Steam：服务器下单时就向 Steam 下了单（docs/充值系统设计.md 第五节）。web = 在浏览器里确认。
func _buy_steam(product: Dictionary, web: bool) -> void:
	_busy = true
	_set_buttons_enabled(false)
	_set_foot(_t("正在向 Steam 下单…", "Placing the order with Steam…"))
	var created: Dictionary = await AccountManager.create_steam_iap_order(
		AccountManager.new_client_order_id(), str(product.get("id", "")), web)
	if not is_inside_tree():
		return
	if int(created.get("code", 0)) / 100 != 2:
		_done(str(created.get("error", _t("下单失败，请稍后再试", "Could not place the order. Try again later."))))
		return
	var order: Dictionary = created.get("body", {})
	var order_id := str(order.get("order_id", ""))
	if web:
		await _steam_in_browser(order_id, str(order.get("steam_url", "")))
		return
	_set_foot(_t("请在 Steam 弹出的窗口里确认付款。", "Confirm the payment in the Steam window."))
	_overlay_round += 1
	_waiting_overlay = true
	_switch_to_web = false
	get_tree().create_timer(STEAM_WEB_OFFER_SEC).timeout.connect(_offer_web_payment.bind(_overlay_round))
	var answer: Dictionary = await SteamBridge.wait_microtxn(get_tree(), int(order.get("steam_order_no", 0)),
		SteamBridge.MICROTXN_TIMEOUT_SEC, _still_waiting_for_overlay)
	_waiting_overlay = false
	if not is_inside_tree():
		return
	_web_button.visible = false
	match str(answer.get("state", "")):
		"authorized", "declined":
			_set_foot(_t("正在确认…", "Confirming…"))
			var confirmed: Dictionary = await AccountManager.confirm_steam_purchase(
				order_id, str(answer["state"]) == "authorized")
			if is_inside_tree():
				await _show_outcome(confirmed, order_id)
		"abandoned":
			# 窗口没出来，玩家选了浏览器：另下一张浏览器确认的单。这一张没人确认，服务器一小时后自己取消。
			await _buy_steam(product, true)
		_:
			_done(processing_text(LocaleManager.get_locale().begins_with("en"), _pass_mode))


func _still_waiting_for_overlay() -> bool:
	return is_inside_tree() and not _switch_to_web


# 等了 STEAM_WEB_OFFER_SEC 还在等的话，给「改用浏览器付款」按钮。round 防止上一次购买留下的计时器
# 在这一次一开始就把按钮亮出来。
func _offer_web_payment(round_no: int) -> void:
	if _waiting_overlay and round_no == _overlay_round:
		_web_button.visible = true


# 浏览器付款：打开 Steam 的确认页，之后隔几秒请服务器问一次 Steam（这种付款没有确认窗口的回调）。
# 重试拿回原单时没有网址（Steam 只在下单那一次给），那就只等。
func _steam_in_browser(order_id: String, url: String) -> void:
	if is_steam_checkout_url(url):
		OS.shell_open(url)
	_set_foot(_t("已在浏览器打开 Steam 付款页。登录 Steam 确认付款后回到游戏，钻石会自动到账。",
		"The Steam payment page is open in your browser. Confirm it there, then come back — diamonds are added automatically."))
	for _i in STEAM_WEB_POLL_TIMES:
		await get_tree().create_timer(STEAM_WEB_POLL_SEC).timeout
		if not is_inside_tree():
			return
		var result: Dictionary = await AccountManager.confirm_steam_purchase(order_id, true)
		if not is_inside_tree():
			return
		var body: Dictionary = result.get("body", {}) if result.get("body") is Dictionary else {}
		if int(result.get("code", 0)) / 100 == 2 and str(body.get("status", "")) != "pending":
			await _show_outcome(result, order_id)
			return
	_done(processing_text(LocaleManager.get_locale().begins_with("en"), _pass_mode))


# 服务器对 confirm 的答复 → 给玩家看的话。拿出来做纯函数，门禁（tools/iap_check）直接测。
#   kind = credited / processing / cancelled / failed
static func outcome_of(code: int, body: Dictionary, error: String, english: bool, pass_mode := false) -> Dictionary:
	if code / 100 == 2:
		match str(body.get("status", "")):
			"credited":
				if bool(body.get("pass_order", false)):
					# 通行证单：开成了说开了什么；没开成（赛季换了 / 已经是这一档）说改给了多少钻。
					var tier := int(body.get("pass_tier", 0))
					if tier > 0:
						return {"kind": "credited", "text": ("Season Pass %s unlocked!" if english else "已开通：%s！")
							% pass_title("deluxe" if tier >= 2 else "vip", english)}
					return {"kind": "credited", "text": ("The pass could not be unlocked, so %s diamonds were added instead."
						if english else "这次没能开通通行证，已改给等值 %s 钻石。") % Currency.comma(int(body.get("credited", 0)))}
				return {"kind": "credited", "text": ("+%s diamonds added." if english else "已到账：+%s 钻石。")
					% Currency.comma(int(body.get("credited", 0)))}
			"cancelled", "refunded":
				if str(body.get("note", "")) == "test_daily_limit":
					return {"kind": "cancelled", "text": "Test purchase limit reached for today; this one was not added."
						if english else "测试单已到今日上限，这一笔没有到账。"}
				return {"kind": "cancelled", "text": "This payment was cancelled." if english else "这笔付款已取消。"}
			_:
				return {"kind": "processing", "text": processing_text(english, pass_mode)}
	# 🔴 0（断网、超时）和 5xx（平台连不上、服务器没配好）都是「处理中」：钱可能已经扣了。
	if code == 0 or code >= 500:
		return {"kind": "processing", "text": processing_text(english, pass_mode)}
	return {"kind": "failed", "text": error if not error.is_empty() else ("Something went wrong." if english else "出错了，请稍后再试。")}


static func processing_text(english: bool, pass_mode := false) -> String:
	if pass_mode:
		return "Processing. The pass unlocks automatically." if english else "处理中，通行证会自动开通。"
	return "Processing. Diamonds will be added automatically." if english else "处理中，钻石会自动到账。"


func _show_outcome(result: Dictionary, order_id: String) -> void:
	var body: Dictionary = result.get("body", {}) if result.get("body") is Dictionary else {}
	var outcome := outcome_of(int(result.get("code", 0)), body, str(result.get("error", "")),
		LocaleManager.get_locale().begins_with("en"), _pass_mode)
	if body.has("diamond"):
		_set_balance(int(body["diamond"]))
		balance_changed.emit(_balance)
	_done(str(outcome["text"]))
	match str(outcome["kind"]):
		"credited":
			if _pass_mode:
				pass_changed.emit()
			# 首充标记要跟着变：重新拉一次档位（价格不用再问 Google）。通行证模式：开了 VIP 之后只剩「升级」。
			await _load_catalog()
			if is_inside_tree():
				_render()
				_set_foot(str(outcome["text"]))
		"processing":
			await _poll_order(order_id)


# 「处理中」时隔几秒问一次服务器：后台（Google 实时通知）入了账就把余额刷新。
func _poll_order(order_id: String) -> void:
	for _i in POLL_ORDER_TIMES:
		await get_tree().create_timer(POLL_ORDER_SEC).timeout
		if not is_inside_tree():
			return
		var result: Dictionary = await AccountManager.fetch_iap_order(order_id)
		if not is_inside_tree():
			return
		var body: Dictionary = result.get("body", {}) if result.get("body") is Dictionary else {}
		if int(result.get("code", 0)) / 100 == 2 and str(body.get("status", "")) != "pending":
			await _show_outcome(result, order_id)
			return


func _done(text: String) -> void:
	_busy = false
	_set_buttons_enabled(true)
	_set_foot(text)


func _unhandled_key_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
		queue_free()
		get_viewport().set_input_as_handled()


func _t(zh: String, en: String) -> String:
	return en if LocaleManager.get_locale().begins_with("en") else zh
