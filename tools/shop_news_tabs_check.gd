extends Node

# 2026-11-29 商城 / 新闻活动改版的合同（docs/changelog/2026-11.md 同日条目）：
#   1. 宠物页列出全部宠物：金币宠物「购买」，召唤池宠物「去召唤」（发 pet_draw_requested，不走购买）。
#   2. 外观页 = 全部棋盘皮肤 + 祈愿入口：祈愿皮肤「去祈愿」、冰雪「去活动」，默认那张永远「使用」。
#   3. 商城里没有七日登录了。
#   4. 「新闻 / 活动」两个页签；落在活动页签时公告不算看过；七日登录面板在活动页签。
#   5. Main / MainMenu 接线：外观页「去活动」、备战页冰雪「去获取」都去活动页签，主菜单红点挪到新闻活动。
# 全程不联网：商城和七日登录面板都打 ui_capture_fixture，不发请求。
#   Godot_v4.7-stable_win64_console.exe --headless --path . res://tools/shop_news_tabs_check.tscn

const Harness := preload("res://tools/CheckHarness.gd")
const SHOP := preload("res://scenes/menu/ShopScreen.gd")
const NEWS_SCENE := preload("res://scenes/menu/AnnouncementScreen.tscn")
const PrepSkin := preload("res://scenes/prep/PrepSkin.gd")
const PetDraw := preload("res://scenes/menu/PetDrawDialog.gd")

var _h := Harness.new("shop_news_tabs")


func _ready() -> void:
	var previous_locale := LocaleManager.get_locale()
	var previous_skin := PrepSkin.active_id
	LocaleManager.set_locale("zh")
	PrepSkin.active_id = PrepSkin.DEFAULT_ID
	await _case_pets_page()
	await _case_skins_page()
	await _case_no_seven_day_in_shop()
	await _case_news_tabs()
	await _case_seven_day_panel()
	_case_wiring()
	PrepSkin.active_id = previous_skin
	LocaleManager.set_locale(previous_locale)
	_h.finish(get_tree())


func _shop(category: String) -> Control:
	var shop := SHOP.new()
	shop.set_meta("ui_capture_fixture", true)
	shop.set("_loading", false)
	shop.set("_coin", 1250)
	shop.set("_diamond", 300)
	shop.set("_active_category", category)
	shop.set("_items", [
		{"id": "shop_pet_mushroom", "kind": "pet", "grants": "pet_mushroom", "currency": "coin", "price": 500,
			"name": "蘑菇", "name_en": "Mushroom"},
		{"id": "shop_pet_cat", "kind": "pet", "grants": "pet_cat", "currency": "coin", "price": 500,
			"name": "猫", "name_en": "Cat"},
		{"id": "shop_pet_rabbit", "kind": "pet", "grants": "pet_rabbit", "currency": "coin", "price": 500,
			"name": "兔子", "name_en": "Rabbit"},
	])
	return shop


func _settle() -> void:
	for _i in 3:
		await get_tree().process_frame


# 网格里每张卡的「Action」按钮，按 grants 索引。
func _card_actions(shop: Control) -> Dictionary:
	var out := {}
	var grid := shop.find_child("Grid", true, false)
	if grid == null:
		return out
	for card in grid.get_children():
		var item_id := str((card as Node).get_meta("shop_item_id", ""))
		var action := (card as Node).find_child("Action", true, false) as Button
		out[item_id] = action
	return out


func _case_pets_page() -> void:
	var shop := _shop("pet")
	shop.set("_owned", {"pet_mushroom": true, "pet_tiger": true})
	shop.set("_active_pet", "pet_mushroom")
	add_child(shop)
	await _settle()
	var pet_total := (DataRegistry.get_table("pets").get("pets", []) as Array).size()
	var actions := _card_actions(shop)
	_h.expect(actions.size() == pet_total, "pets_not_all_listed",
		"宠物页应列出全部 %d 只宠物，实际 %d 张卡：%s" % [pet_total, actions.size(), str(actions.keys())])
	var expect := {
		"shop_pet_mushroom": ["使用中", true],
		"shop_pet_cat": ["购买", false],
		"acquire:pet_tiger": ["使用", false],
	}
	for pet_id in PetDraw.POOL_PETS:
		if str(pet_id) != "pet_tiger":
			expect["acquire:%s" % pet_id] = ["去召唤", false]
	for item_id in expect:
		var button := actions.get(item_id) as Button
		var want: Array = expect[item_id]
		_h.expect(button != null and button.text == str(want[0]) and button.disabled == bool(want[1]),
			"pet_card_action", "%s 的按钮应为「%s」(disabled=%s)，实际 %s" % [item_id, want[0], want[1],
				("「%s」(disabled=%s)" % [button.text, button.disabled]) if button != null else "没有按钮"])
	var draws := [0]
	shop.connect("pet_draw_requested", func() -> void: draws[0] += 1)
	var squirrel := actions.get("acquire:pet_squirrel") as Button
	if squirrel != null:
		squirrel.pressed.emit()
	_h.expect(draws[0] == 1, "draw_not_requested", "召唤宠物的「去召唤」没有打开召唤弹窗")
	_h.expect(not bool(shop.get("_busy")), "draw_started_purchase", "「去召唤」走进了购买流程")
	var summon := shop.find_child("Skill_pet_monkey", true, false)
	_h.expect(summon != null, "summon_panel_missing_pet", "右边钻石召唤面板没画猴子")
	remove_child(shop)
	shop.free()


func _case_skins_page() -> void:
	var shop := _shop("prep_skin")
	shop.set("_owned", {"prep_skin_sakura": true})
	shop.set("_wish_states", {"prep_skin_nightwisp": {"shards": 3, "draws": 4, "owned": false}})
	add_child(shop)
	await _settle()
	var actions := _card_actions(shop)
	var installed := 0
	for entry in PrepSkin.catalog():
		if PrepSkin.has_skin(str((entry as Dictionary).get("id", ""))):
			installed += 1
	_h.expect(actions.size() == installed, "skins_not_all_listed",
		"外观页应列出包里全部 %d 张棋盘皮肤，实际 %d：%s" % [installed, actions.size(), str(actions.keys())])
	var expect := {
		"acquire:prep_skin_default": ["使用中", true],
		"acquire:prep_skin_sakura": ["使用", false],
		"acquire:prep_skin_nightwisp": ["去祈愿", false],
		"acquire:prep_skin_ice": ["去活动", false],
		"acquire:prep_skin_coral": ["去通行证", false],
	}
	for item_id in expect:
		if not PrepSkin.has_skin(str(item_id).trim_prefix("acquire:")):
			continue
		var button := actions.get(item_id) as Button
		var want: Array = expect[item_id]
		_h.expect(button != null and button.text == str(want[0]) and button.disabled == bool(want[1]),
			"skin_card_action", "%s 的按钮应为「%s」(disabled=%s)，实际 %s" % [item_id, want[0], want[1],
				("「%s」(disabled=%s)" % [button.text, button.disabled]) if button != null else "没有按钮"])
	var wishes: Array = []
	var events := [0]
	shop.connect("wish_requested", func(skin_id: String) -> void: wishes.append(skin_id))
	shop.connect("events_requested", func() -> void: events[0] += 1)
	if actions.get("acquire:prep_skin_nightwisp") != null:
		(actions["acquire:prep_skin_nightwisp"] as Button).pressed.emit()
		_h.expect(wishes == ["prep_skin_nightwisp"], "wish_not_requested", "夜荧光「去祈愿」没有打开那张皮肤的祈愿：%s" % str(wishes))
	if actions.get("acquire:prep_skin_ice") != null:
		(actions["acquire:prep_skin_ice"] as Button).pressed.emit()
		_h.expect(events[0] == 1, "events_not_requested", "冰雪「去活动」没有发 events_requested")
	# 2026-12-01 珊瑚棋盘只能从通行证拿：按钮要通到通行证页，而不是「暂未开放」。
	var passes := [0]
	shop.connect("season_pass_requested", func() -> void: passes[0] += 1)
	if actions.get("acquire:prep_skin_coral") != null:
		(actions["acquire:prep_skin_coral"] as Button).pressed.emit()
		_h.expect(passes[0] == 1, "season_pass_not_requested", "珊瑚「去通行证」没有发 season_pass_requested")
	var side := shop.find_child("WishSide", true, false) as Control
	_h.expect(side != null and side.is_visible_in_tree(), "wish_side_hidden", "外观页右边没有祈愿入口")
	for skin_id in ["prep_skin_sakura", "prep_skin_nightwisp"]:
		if PrepSkin.has_skin(skin_id):
			_h.expect(shop.find_child("Wish_%s" % skin_id, true, false) != null, "wish_entry_missing",
				"外观页右边少了 %s 的祈愿入口" % skin_id)
	remove_child(shop)
	shop.free()


func _case_no_seven_day_in_shop() -> void:
	var shop := _shop("pet")
	add_child(shop)
	await _settle()
	_h.expect(shop.find_child("Tab_seven_day", true, false) == null and not ("_login_state" in shop),
		"seven_day_still_in_shop", "商城里还有七日登录页签 / 状态")
	_h.expect(shop.find_child("Tab_sakura_wish", true, false) != null and shop.find_child("Tab_nightwisp_wish", true, false) != null,
		"wish_tabs_removed", "樱花祈愿 / 夜荧光页签按用户要求先保留，不该被删")
	remove_child(shop)
	shop.free()


func _seven_day_fixture(claimable: bool) -> Dictionary:
	var raw: Variant = JSON.parse_string(FileAccess.get_file_as_string("res://data/seven_day_login.json"))
	return {"current_day": 4, "claimed_days": [1.0, 2.0, 3.0], "claimable_today": claimable,
		"completed": false, "ice_skin_progress": 3,
		"rewards": (raw as Dictionary).get("rewards", []) if raw is Dictionary else []}


func _news_fixture() -> Array:
	return [{"id": 951, "revision": 1, "kind": "news", "title_zh": "改版测试公告", "title_en": "",
		"body_zh": "正文", "body_en": "", "image": null, "popup": false, "starts_at": 1789000000,
		"ends_at": null, "preview": false, "problem": ""}]


func _case_news_tabs() -> void:
	AnnouncementService.seen_file = ""
	AnnouncementService.apply_list(_news_fixture())
	var item := AnnouncementService.find_item(951)
	var screen = NEWS_SCENE.instantiate()
	screen.set_meta("ui_capture_fixture_seven_day", _seven_day_fixture(true))
	screen.configure(0, "events")
	add_child(screen)
	await _settle()
	var news_body := screen.find_child("NewsBody", true, false) as Control
	var events_body := screen.find_child("EventsBody", true, false) as Control
	_h.expect(screen.current_tab() == "events" and events_body != null and events_body.visible
		and news_body != null and not news_body.visible, "events_tab_not_shown", "configure(0, \"events\") 没有落在活动页签")
	_h.expect(AnnouncementService.is_unread(item), "hidden_news_marked_seen",
		"落在活动页签时，藏着的那条公告被标成了已读")
	var events_dot := (screen.find_child("Tab_events", true, false) as Node).find_child("TabDot", true, false) as Label
	_h.expect(events_dot != null and events_dot.visible, "events_dot_off", "七日登录今天能领，活动页签却没亮红点")
	_h.expect(screen.find_child("SevenDayLogin", true, false) != null, "seven_day_missing", "活动页签里没有七日登录")
	screen.select_tab("news")
	await _settle()
	_h.expect(news_body.visible and not events_body.visible, "news_tab_not_shown", "切到新闻页签没反应")
	_h.expect(not AnnouncementService.is_unread(item), "news_not_marked_seen", "切回新闻页签看到了公告，却还亮红点")
	remove_child(screen)
	screen.free()

	# 指定了某条公告（登录弹窗「查看详情」）一定是新闻页签
	var focused = NEWS_SCENE.instantiate()
	focused.set_meta("ui_capture_fixture_seven_day", _seven_day_fixture(false))
	focused.configure(951, "events")
	add_child(focused)
	await _settle()
	_h.expect(focused.current_tab() == "news", "focus_not_news", "带公告 id 打开时应落在新闻页签")
	remove_child(focused)
	focused.free()
	AnnouncementService.reset()


func _case_seven_day_panel() -> void:
	var screen = NEWS_SCENE.instantiate()
	screen.set_meta("ui_capture_fixture_seven_day", _seven_day_fixture(true))
	screen.configure(0, "events")
	add_child(screen)
	await _settle()
	var panel := screen.find_child("SevenDayLogin", true, false)
	var expect := {1: ["已领取 ✓", true], 3: ["已领取 ✓", true], 4: ["领取", false], 5: ["未解锁", true]}
	for day in expect:
		var card := panel.find_child("Day_%d" % day, true, false) if panel != null else null
		var button: Button = null
		if card != null:
			for node in card.find_children("*", "Button", true, false):
				button = node as Button
		var want: Array = expect[day]
		_h.expect(button != null and button.text == str(want[0]) and button.disabled == bool(want[1]),
			"seven_day_card", "第 %d 天应为「%s」(disabled=%s)，实际 %s" % [day, want[0], want[1],
				("「%s」(disabled=%s)" % [button.text, button.disabled]) if button != null else "没有按钮"])
	remove_child(screen)
	screen.free()


func _case_wiring() -> void:
	var main := FileAccess.get_file_as_string("res://scenes/main/Main.gd")
	_h.expect(main.contains("screen.events_requested.connect("), "shop_events_unwired",
		"商城外观页「去活动」的信号没人接：点了没反应")
	_h.expect(main.contains("_show_announcements_screen(0, \"events\", _show_pet_screen_skins)"),
		"prep_ice_not_events", "备战页冰雪「去获取」应去活动页签、返回回备战页")
	_h.expect(main.contains("_show_announcements_screen(0, \"events\", _show_shop_appearance)"),
		"shop_ice_back_route", "商城外观页去活动后，返回应回商城外观页")
	var menu := FileAccess.get_file_as_string("res://scenes/menu/MainMenu.gd")
	_h.expect(not menu.contains("_shop_dot") and menu.contains("AnnouncementService.any_unread() or _login_claimable"),
		"menu_dot_not_moved", "主菜单的七日登录红点应从商店图标挪到新闻 / 活动")
	var shop_src := FileAccess.get_file_as_string("res://scenes/menu/ShopScreen.gd")
	_h.expect(not shop_src.contains("claim_seven_day_login") and not shop_src.contains("fetch_seven_day_login"),
		"shop_still_claims", "商城里还在拉 / 领七日登录（只许 SevenDayLoginPanel 一份）")
