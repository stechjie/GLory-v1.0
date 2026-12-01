extends Node

# 棋盘皮肤的门禁（docs/棋盘皮肤.md）：加一张新皮肤之后跑它。
#
# 护的是几种「不报错、只是悄悄显示成草地」的失误：
#   - 皮肤文件夹没拷到出包那台电脑（美术不进 git）→ 玩家买到的是一张青草地
#   - 忘了生成预览图 → 备战页和商城卡片上是一整张没裁的底图
#   - data/prep_skins.json 里的键写错（river_glwo）→ 设置静默不生效
#   - data/shop.json 卖了一张目录里没有的皮肤 → 新包把它藏掉，卖不出去也没人发现
#
# 跑：Godot --headless --path . res://tools/prep_skin_check.tscn

const CheckHarness := preload("res://tools/CheckHarness.gd")
const PrepSkin := preload("res://scenes/prep/PrepSkin.gd")
const CHECK_NAME := "prep_skin"
const SHOP_PATH := "res://data/shop.json"
const ALLOWED_KEYS := ["id", "name", "name_en", "firefly_color", "river_glow", "ambient", "refresh_fx",
	"river_drop", "river_glow_style", "sparkle_color", "brightness"]

var _h: RefCounted


func _ready() -> void:
	call_deferred("_run")


func _run() -> void:
	_h = CheckHarness.new(CHECK_NAME)
	DataRegistry.load_all()
	var skins := PrepSkin.catalog()
	_h.expect(not skins.is_empty(), "catalog_empty", "data/prep_skins.json 没有任何皮肤")
	if not skins.is_empty():
		_h.expect(str((skins[0] as Dictionary).get("id", "")) == PrepSkin.DEFAULT_ID,
			"default_not_first", "第一张必须是默认皮肤 %s" % PrepSkin.DEFAULT_ID)
	var id_format := RegEx.create_from_string("^prep_skin_[a-z0-9_]{1,54}$")
	var seen := {}
	for raw in skins:
		var entry := raw as Dictionary
		var skin_id := str(entry.get("id", ""))
		_h.expect(id_format.search(skin_id) != null, "bad_id",
			"皮肤 id「%s」不符合 prep_skin_小写字母数字下划线（账号服务器存不进去）" % skin_id)
		_h.expect(not seen.has(skin_id), "duplicate_id", "皮肤 id 重复：%s" % skin_id)
		seen[skin_id] = true
		_check_entry(skin_id, entry)
	_check_shop(seen)
	await _check_skin_page_fits()
	_h.finish(get_tree())


# 12.01：加了第 5 张（珊瑚）以后，备战页「棋盘皮肤」在 1600×720（20:9 手机）上排成 4+1 两行，
# 第二行掉出屏幕。现在所有卡排一行：放得下就缩到正好一屏，放不下就横着滑。
# 这里钉「卡片底边都在屏幕里、同一行」，以后再加皮肤也跑得到（门禁 headless 视口就是 1600×720）。
func _check_skin_page_fits() -> void:
	var saved_starter: bool = PlayerProfile.needs_starter_pick
	PlayerProfile.needs_starter_pick = false
	var packed := load("res://scenes/menu/PetScreen.tscn") as PackedScene
	var screen := packed.instantiate() as Control if packed != null else null
	if not _h.expect(screen != null, "pet_screen_load_failed", "PetScreen 实例化失败（脚本编译不过？）"):
		PlayerProfile.needs_starter_pick = saved_starter
		return
	add_child(screen)
	screen.call("show_skins")
	for _i in 8:
		await get_tree().process_frame
	var view := screen.get_viewport_rect().size
	var row := screen.find_child("SkinCards", true, false) as Control
	_h.expect(row != null and row.get_child_count() == PrepSkin.catalog().size(), "skin_cards_row",
		"每张皮肤一张卡、都在同一行（SkinCards）")
	if row != null:
		var top := -1.0
		for card in row.get_children():
			var rect := (card as Control).get_global_rect()
			_h.expect(rect.end.y <= view.y, "skin_card_off_screen",
				"视口 %s 里皮肤卡底边 %.0f 超出屏幕" % [view, rect.end.y])
			if top < 0.0:
				top = rect.position.y
			_h.expect(is_equal_approx(rect.position.y, top), "skin_cards_wrapped", "皮肤卡换行了")
		var scroll := screen.find_child("SkinScroll", true, false) as Control
		var needed := row.get_combined_minimum_size().x
		# 卡缩到最窄（SKIN_CARD_MIN_WIDTH）能一屏放下时就必须一屏放下、不用滑；更多张才允许横着滑。
		var consts: Dictionary = (screen.get_script() as Script).get_script_constant_map()
		var count := row.get_child_count()
		var min_total := count * float(consts.get("SKIN_CARD_MIN_WIDTH", 260.0)) \
			+ (count - 1) * float(consts.get("SKIN_CARD_GAP", 20)) + 48.0
		if scroll != null and min_total <= scroll.size.x:
			_h.expect(needed <= scroll.size.x + 0.5, "skin_cards_fit_width",
				"%d 张皮肤卡在 %.0f 宽里应该一屏放下，实际要 %.0f" % [count, scroll.size.x, needed])
	screen.queue_free()
	await get_tree().process_frame
	PlayerProfile.needs_starter_pick = saved_starter


func _check_entry(skin_id: String, entry: Dictionary) -> void:
	for key in entry:
		_h.expect(str(key) in ALLOWED_KEYS, "unknown_key",
			"%s 里有不认识的键「%s」（写错了的设置会静默不生效）" % [skin_id, str(key)])
	_h.expect(not str(entry.get("name", "")).is_empty() and not str(entry.get("name_en", "")).is_empty(),
		"missing_name", "%s 缺中文或英文名字" % skin_id)
	if entry.has("firefly_color"):
		var color: Variant = entry["firefly_color"]
		var ok := color is Array and (color as Array).size() == 3
		if ok:
			for part in color:
				ok = ok and (part is float or part is int) and float(part) >= 0.0 and float(part) <= 1.0
		_h.expect(ok, "bad_firefly_color", "%s 的 firefly_color 要是 3 个 0~1 的数" % skin_id)
	if entry.has("river_drop"):
		var drop: Variant = entry["river_drop"]
		# 上限 0.25：再多河面就整条滑出棋盘了。PrepSkin.river_drop 也会夹一次，这里是为了当场报错
		_h.expect((drop is float or drop is int) and float(drop) >= 0.0 and float(drop) <= 0.25,
			"bad_river_drop", "%s 的 river_drop 要是 0~0.25 的数" % skin_id)
	if entry.has("brightness"):
		var bright: Variant = entry["brightness"]
		# 下限 0.5：再暗就不是「压一压」而是换了张图。PrepSkin.brightness 也会夹一次，这里是为了当场报错
		_h.expect((bright is float or bright is int) and float(bright) >= 0.5 and float(bright) <= 1.0,
			"bad_brightness", "%s 的 brightness 要是 0.5~1 的数" % skin_id)
	if entry.has("river_glow"):
		_h.expect(entry["river_glow"] is bool, "bad_river_glow", "%s 的 river_glow 要是 true / false" % skin_id)
	if entry.has("sparkle_color"):
		var sparkle: Variant = entry["sparkle_color"]
		_h.expect(sparkle is Array and (sparkle as Array).size() == 3, "bad_sparkle_color",
			"%s 的 sparkle_color 要是 [r, g, b] 三个数" % skin_id)
	if entry.has("river_glow_style"):
		_h.expect(str(entry["river_glow_style"]) in PrepSkin.RIVER_GLOW_STYLES, "bad_river_glow_style",
			"%s 的 river_glow_style 只能是 %s" % [skin_id, str(PrepSkin.RIVER_GLOW_STYLES)])
	if entry.has("ambient"):
		_h.expect(str(entry["ambient"]) in PrepSkin.AMBIENT_KINDS, "bad_ambient",
			"%s 的 ambient 只能是 %s" % [skin_id, str(PrepSkin.AMBIENT_KINDS)])
	if entry.has("refresh_fx"):
		_h.expect(str(entry["refresh_fx"]) in PrepSkin.REFRESH_FX_KINDS, "bad_refresh_fx",
			"%s 的 refresh_fx 只能是 %s" % [skin_id, str(PrepSkin.REFRESH_FX_KINDS)])
	if skin_id != PrepSkin.DEFAULT_ID:
		var board := PrepSkin.SKIN_FILE % [skin_id, "board"]
		_h.expect(ResourceLoader.exists(board), "skin_images_missing",
			"%s 没有自己的 board.png —— 皮肤文件夹没拷过来，或者还没 --import（%s）" % [skin_id, board])
	var preview := PrepSkin.SKIN_FILE % [skin_id, "preview"]
	_h.expect(ResourceLoader.exists(preview), "preview_missing",
		"%s 没有 preview.png —— 在皮肤预览场景里点「生成预览图」（%s）" % [skin_id, preview])
	for slot in PrepSkin.SLOTS:
		var path := PrepSkin.path_for(skin_id, str(slot))
		_h.expect(ResourceLoader.exists(path), "slot_unresolved", "%s 的 %s 找不到图：%s" % [skin_id, slot, path])


func _check_shop(catalog_ids: Dictionary) -> void:
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(SHOP_PATH))
	_h.expect(parsed is Dictionary, "shop_unreadable", "读不了 %s" % SHOP_PATH)
	if not (parsed is Dictionary):
		return
	for raw in (parsed as Dictionary).get("items", []):
		var item := raw as Dictionary
		if str(item.get("kind", "")) != "prep_skin":
			continue
		var grants := str(item.get("grants", ""))
		_h.expect(catalog_ids.has(grants), "sold_skin_not_in_catalog",
			"shop.json 的 %s 卖的 %s 不在 data/prep_skins.json 里（新包会把它藏掉）" % [str(item.get("id", "")), grants])
		_h.expect(grants != PrepSkin.DEFAULT_ID, "default_skin_sold", "默认皮肤不许卖（所有人会一夜失去它）")
