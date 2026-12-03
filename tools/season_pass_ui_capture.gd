extends Node

# 把赛季通行证页、主菜单入口真渲染出来存图（docs/赛季通行证设计.md）。
#
# tools/season_pass_check 验的是「该有领取键的地方有没有」，回答不了「摆得好不好看、
# 100 列滚不滚得动、字有没有被截」。同 announcement_ui_capture 的理由。
#
# ⚠️ **必须不带 --headless 运行**：headless 是 dummy 渲染后端，抓出来是空图。
#   Godot_v4.7-stable_win64_console.exe --path . res://tools/season_pass_ui_capture.tscn
# 输出：reports/season_pass_ui/*.png
# 只拍名字里带某段字的几张：命令行最后加 `-- --only=phone`（逗号隔开多个）。
#
# 不联网：奖励用 data/season_pass.json 第 1 季的真配置拼成接口回的形状。
# 第 1 季是海底皮肤（ui/theme/PassSkin.gd）；parchment_* 几张把季改成 2，看没配皮肤时的羊皮纸。

const SCREEN_SCENE := preload("res://scenes/menu/SeasonPassScreen.tscn")
const MENU_SCENE_PATH := "res://scenes/menu/MainMenu.tscn"
const TrialCardKit := preload("res://ui/components/TrialCardKit.gd")
const SeasonTaskNews := preload("res://scripts/account/SeasonTaskNews.gd")
const GloryToast := preload("res://ui/components/GloryToast.gd")
const PassSkin := preload("res://ui/theme/PassSkin.gd")

const OUT_DIR := "res://reports/season_pass_ui"
const SETTLE_FRAMES := 20
const REFERENCE := Vector2i(1672, 941)
# ⚠️ SHORT 名字叫「矮」，实际视口是 1600×900（canvas_items + expand 按 720 高缩放），不是手机。
const SHORT := Vector2i(1280, 720)
# 20:9 手机的逻辑尺寸就是工程基准 1600×720。12.01 奖励轨 VIP 那排被挤出屏幕，就是因为没拍过这一档。
const PHONE := Vector2i(1600, 720)

var _shots := 0
var _only: PackedStringArray = []


func _ready() -> void:
	if DisplayServer.get_name() == "headless":
		push_error("season_pass_ui_capture 需要真实渲染后端，请去掉 --headless")
		get_tree().quit(2)
		return
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT_DIR))
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--only="):
			_only = arg.trim_prefix("--only=").split(",", false)
	DisplayServer.window_set_size(REFERENCE)
	await _capture_menu()
	await _capture("free_lv12", _fixture(12, 0, 8, 0, 120))
	await _capture("vip_lv37", _fixture(37, 1, 30, 20, 40))
	await _capture("deluxe_max_with_chests", _fixture(100, 2, 100, 100, 210, 3))
	await _capture("inactive", {"active": false})
	await _capture("tasks", _fixture(12, 0, 8, 0, 120), _tasks(1))
	await _capture_overlay("pass_store", _for_sale(_fixture(12, 0, 8, 0, 120)), "open_pass_store")
	await _capture_overlay("pass_store_upgrade", _for_sale(_fixture(37, 1, 30, 20, 40)), "open_pass_store",
		[{"id": "season_pass_upgrade", "pass_kind": "upgrade", "fallback_diamond": 630}])
	await _capture_overlay("buy_levels", _for_sale(_fixture(12, 0, 8, 0, 120)), "open_buy_levels")
	await _capture("tasks_rerolled", _fixture(12, 0, 8, 0, 120), _tasks(0))
	# 2026-12-01 免费轨的珊瑚奖励：Lv30 头像框（能领）、Lv50 棋盘（领过）、Lv80 五个表情（能领，格子写「+4」）。
	await _capture("coral_lv30", _fixture(31, 0, 29, 0, 60))
	await _capture("coral_lv50", _fixture(52, 0, 50, 0, 60))
	await _capture("coral_lv80", _fixture(81, 0, 79, 0, 60))
	await _capture("parchment_vip_lv37", _season(_fixture(37, 1, 30, 20, 40), 2))
	DisplayServer.window_set_size(SHORT)
	await _capture("free_lv12_short", _fixture(12, 0, 8, 0, 120))
	await _capture("tasks_short", _fixture(12, 0, 8, 0, 120), _tasks(1))
	DisplayServer.window_set_size(PHONE)
	await _capture("free_lv12_phone", _fixture(12, 0, 8, 0, 120))
	await _capture("deluxe_max_with_chests_phone", _fixture(100, 2, 100, 100, 210, 3))
	await _capture_overlay("buy_levels_phone", _for_sale(_fixture(12, 0, 8, 0, 120)), "open_buy_levels")
	await _capture("tasks_phone", _fixture(12, 0, 8, 0, 120), _tasks(1))
	await _capture("vip_lv37_phone", _fixture(37, 1, 30, 20, 40))
	await _capture_menu(false, "_phone")
	await _capture("parchment_free_lv12_phone", _season(_fixture(12, 0, 8, 0, 120), 2))
	var locale := LocaleManager.get_locale()
	LocaleManager.set_locale("en")
	await _capture("vip_lv37_en", _fixture(37, 1, 30, 20, 40))
	await _capture("tasks_en", _fixture(37, 1, 30, 20, 40), _tasks(1))
	await _capture_overlay("pass_store_en", _for_sale(_fixture(12, 0, 8, 0, 120)), "open_pass_store")
	await _capture_overlay("buy_levels_en", _for_sale(_fixture(12, 0, 8, 0, 120)), "open_buy_levels")
	LocaleManager.set_locale(locale)
	DisplayServer.window_set_size(REFERENCE)
	await _capture_menu(true)
	print("SEASON_PASS_UI_CAPTURE shots=%d dir=%s" % [_shots, OUT_DIR])
	get_tree().quit(0)


# 接口 GET /v1/me/season-pass 的形状。claimed_free / claimed_vip = 两条轨各自领到第几级。
func _fixture(level: int, tier: int, claimed_free: int, claimed_vip: int, progress: int,
		chests: int = 0) -> Dictionary:
	var raw: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://data/season_pass.json"))
	var season: Dictionary = (raw.get("seasons", {}) as Dictionary).get("1", {})
	var levels: Array = []
	var free_done: Array = []
	var vip_done: Array = []
	var claimable := 0
	for entry in season.get("levels", []):
		var lv := int(entry.get("level", 0))
		var free := _named(entry.get("free", []))
		var vip := _named(entry.get("vip", []))
		levels.append({"level": lv, "free": free, "vip": vip})
		if not free.is_empty() and lv <= claimed_free:
			free_done.append(lv)
		elif not free.is_empty() and lv <= level:
			claimable += 1
		if not vip.is_empty() and lv <= claimed_vip:
			vip_done.append(lv)
		elif not vip.is_empty() and lv <= level and tier >= 1:
			claimable += 1
	var per := int(season.get("xp_per_level", 300))
	return {
		"active": true, "season": 1, "title_zh": "", "title_en": "",
		"max_level": int(raw.get("max_level", 100)), "xp_per_level": per,
		"deluxe_bonus_levels": int(raw.get("deluxe_bonus_levels", 25)),
		"xp": (level - 1) * per + progress, "level": level, "level_progress": progress,
		"tier": tier, "ends_in_sec": 23 * 86400 + 5 * 3600, "vip_for_sale": false,
		"levels": levels, "claimed": {"free": free_done, "vip": vip_done}, "claimable": claimable,
		"overflow": {"rewards": _named(season.get("overflow_reward", [])), "earned": chests,
			"claimed": 0, "available": chests},
	}


# 服务端会按商品目录补上 kind / name（season_pass.Reward.to_dict）；这里照着补。
func _named(rewards: Array) -> Array:
	var out: Array = []
	for raw in rewards:
		var r: Dictionary = (raw as Dictionary).duplicate()
		match str(r.get("type", "")):
			"trial":
				var target := str(r.get("target", ""))
				var kind := "pet" if target.begins_with("pet_") else ("prep_skin" if target.begins_with("prep_skin") else "race")
				r["kind"] = kind
				r["name"] = TrialCardKit.target_name(kind, target)
				r["name_en"] = r["name"]
			"item":
				# 同 shop.content_item：按 grants 找商品，取它的种类和名字。
				var item := _shop_item(str(r.get("item_id", "")))
				r["kind"] = str(item.get("kind", ""))
				r["name"] = str(item.get("name", r.get("item_id", "")))
				r["name_en"] = str(item.get("name_en", r["name"]))
		out.append(r)
	return out


var _shop_by_grants: Dictionary = {}


func _shop_item(content_id: String) -> Dictionary:
	if _shop_by_grants.is_empty():
		var raw: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://data/shop.json"))
		for item in raw.get("items", []):
			if item is Dictionary and not _shop_by_grants.has(str(item.get("grants", ""))):
				_shop_by_grants[str(item.get("grants", ""))] = item
	return _shop_by_grants.get(content_id, {})


# 接口 GET /v1/me/season-pass/tasks 的形状，文字用 data/season_tasks.json 的真配置拼
# （每日前 3 个、每周前 5 个、第 1 季的赛季任务），进度各不相同：没做、做了一半、做完。
func _tasks(rerolls_left: int) -> Dictionary:
	var raw: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://data/season_tasks.json"))
	var progress := [0, 1, -1, 3, 0]  # -1 = 做完
	return {
		"active": true, "season": 1, "ends_in_sec": 23 * 86400,
		"daily": {"resets_in_sec": 5 * 3600 + 40 * 60, "rerolls_left": rerolls_left,
			"tasks": _task_rows(raw.get("daily", []), 3, progress, rerolls_left > 0)},
		"weekly": {"resets_in_sec": 4 * 86400 + 5 * 3600,
			"tasks": _task_rows(raw.get("weekly", []), 5, progress, false)},
		"seasonal": {"tasks": _task_rows((raw.get("seasons", {}) as Dictionary).get("1", []), 6,
			[12, 30, 4, -1, 41, 0], false)},
	}


func _task_rows(templates: Array, count: int, progress: Array, can_reroll: bool) -> Array:
	var out: Array = []
	for i in mini(count, templates.size()):
		var t: Dictionary = templates[i]
		var target := int(t.get("target", 1))
		var raw_progress := int(progress[i % progress.size()])
		var have := target if raw_progress < 0 else mini(raw_progress, target)
		var done := have >= target
		var texts := []
		for lang in ["zh", "en"]:
			# JSON 读出来的数字是浮点：不转 int 会写成「3.0 个」。
			var text := str(t.get(lang, "")).replace("{n}", str(target)).replace("{k}", str(int(t.get("per_match_min", 0))))
			texts.append(text.replace("{race}", "神族" if lang == "zh" else "God"))
		out.append({"slot": i, "id": t.get("id", ""), "metric": t.get("metric", ""), "text_zh": texts[0],
			"text_en": texts[1], "target": target, "progress": have, "xp": int(t.get("xp", 0)), "done": done,
			"can_reroll": can_reroll and not done and have == 0})
	return out


# 换成别的季（没配皮肤 = 羊皮纸）。
func _season(fixture: Dictionary, season: int) -> Dictionary:
	var out := fixture.duplicate(true)
	out["season"] = season
	return out


func _want(shot_name: String) -> bool:
	if _only.is_empty():
		return true
	for part in _only:
		if shot_name.contains(part):
			return true
	return false


# 第 3、4 步：在卖、还能买等级的状态（本季买过 8 级）。
func _for_sale(fixture: Dictionary) -> Dictionary:
	var out := fixture.duplicate(true)
	out["vip_for_sale"] = true
	out["vip_sale"] = "open"
	out["levels_bought"] = 8
	out["level_buy"] = {"price": 25, "cap": 50, "left": 42}
	return out


# 打开通行证页、再按一个按钮弹出小窗（购买窗口 / 买等级）后拍。
func _capture_overlay(shot_name: String, fixture: Dictionary, opener: String, pass_products: Array = []) -> void:
	if not _want(shot_name):
		return
	var screen := SCREEN_SCENE.instantiate()
	screen.set_meta("ui_capture_fixture", fixture)
	screen.set_meta("ui_capture_pass_products", pass_products)
	add_child(screen)
	await _settle()
	screen.call(opener)
	if opener == "open_buy_levels":
		screen.call("set_buy_count", 3)
	await _settle()
	await _shot(shot_name)
	remove_child(screen)
	screen.queue_free()
	await get_tree().process_frame


func _capture(shot_name: String, fixture: Dictionary, tasks: Dictionary = {}) -> void:
	if not _want(shot_name):
		return
	var screen := SCREEN_SCENE.instantiate()
	screen.set_meta("ui_capture_fixture", fixture)
	if not tasks.is_empty():
		screen.set_meta("ui_capture_tasks_fixture", tasks)
		screen.set_meta("ui_capture_tab", "tasks")
	add_child(screen)
	await _settle()
	# 页面打开时会把当前等级滚到左边三分之一处（拉到数据之后才滚，夹具这条路要手动触发）。
	screen.call("_scroll_to_current")
	await _settle()
	await _shot(shot_name)
	remove_child(screen)
	screen.queue_free()
	await get_tree().process_frame


func _capture_menu(with_toast := false, suffix := "") -> void:
	if not _want("menu_entry" + suffix):
		return
	var scene := load(MENU_SCENE_PATH) as PackedScene
	var menu := scene.instantiate() as Control
	menu.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(menu)
	await _settle()
	# 没登录拉不到通行证，入口默认藏着；这里手动亮出来看位置。
	menu.call("_set_season_pass_visible", true)
	var dot: Label = menu.get("_season_pass_dot")
	if dot != null:
		dot.visible = true
	# 两套入口都拍：宝箱（没配皮肤的季）和第 1 季的贝壳框 + 书。
	menu.call("_apply_season_pass_skin", PassSkin.PARCHMENT)
	await _settle()
	await _shot("menu_entry_chest" + suffix)
	menu.call("_apply_season_pass_skin", PassSkin.OCEAN)
	await _settle()
	await _shot("menu_entry" + suffix)
	if with_toast:
		# 打完对局回来弹的任务完成提示（MainMenu._show_task_news）。放在最后拍：toast 会停留几秒，
		# 先拍的话会盖到下一张截图上。
		GloryToast.show_text(SeasonTaskNews.text([
			{"text_zh": "赢 1 局", "text_en": "Win 1 match", "xp": 80},
			{"text_zh": "完成 2 局对局", "text_en": "Play 2 matches", "xp": 70}], 150, false))
		await _settle()
		await _shot("menu_task_toast")
	remove_child(menu)
	menu.queue_free()
	await get_tree().process_frame


func _settle() -> void:
	for _i in SETTLE_FRAMES:
		await get_tree().process_frame


func _shot(shot_name: String) -> void:
	for _i in 3:
		await get_tree().process_frame
	await RenderingServer.frame_post_draw
	var image := get_viewport().get_texture().get_image()
	var path := "%s/%s.png" % [OUT_DIR, shot_name]
	var err := image.save_png(path)
	if err == OK:
		_shots += 1
		print("  saved %s (%dx%d)" % [path, image.get_width(), image.get_height()])
	else:
		push_error("保存失败 %s: %d" % [path, err])
