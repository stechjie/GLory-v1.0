extends Node

# 不开编辑器、直接重拍棋盘皮肤卡片用的 preview.png（11.16 换萝卜 / 卷轴后用）。
# 走的就是皮肤预览场景（scenes/debug/PrepSkinReview）的「生成预览图」那一套：真的摆放界面 + 固定棋子。
# 跑法（要渲染，别加 --headless；分辨率要和预览场景截图的裁剪框对得上）：
#   godot --path . --resolution 1600x720 res://tools/prep_skin_preview_capture.tscn -- prep_skin_sakura prep_skin_nightwisp
# 只截图核对不写 preview：加 --shots <绝对目录>；再加 --refresh 连拍一次商店刷新特效
# （这时 godot 后面加 --fixed-fps 30，时间点才准）。
# 写完要再跑一次 `godot --headless --path . --import`，新图才会被导入。

const REVIEW_SCENE := "res://scenes/debug/PrepSkinReview.tscn"
const SETTLE_SEC := 3.0   # 等棋子、特效、河面都动起来再拍
# 刷新特效连拍的时间点（毫秒，从点刷新算）：消失边起步、扫到一半、快扫完、提交刷新、新卷轴淡入、粒子飞散
const REFRESH_SHOTS_MS := [80, 160, 240, 330, 480, 700]


# 商店开着（上一张 shop_open 拍完时就是开着的），演一次刷新特效，按时间点截整屏。
func _shoot_refresh(review: Control, shots_dir: String, skin_id: String) -> void:
	var prep: Variant = review.get("prep")
	var burn: Variant = prep.get("_shop_refresh_burn") if prep != null else null
	if burn == null:
		push_error("找不到刷新特效（_shop_refresh_burn），没拍 %s 的刷新" % skin_id)
		return
	review.get("_toolbar_layer").visible = false
	# 按游戏时间（每帧 delta 累加）对时间点：特效的补间和计时器走的是游戏时间。
	# 截图一帧要几十毫秒，按墙上时钟会整段错过；跑的时候加 --fixed-fps 30，每帧都画、时间点准。
	var elapsed := 0.0
	burn.play(func() -> void: pass)
	for ms in REFRESH_SHOTS_MS:
		while elapsed * 1000.0 < float(ms):
			await get_tree().process_frame
			elapsed += get_process_delta_time()
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png("%s/%s_refresh_%03d.png" % [shots_dir, skin_id, int(ms)])
	review.get("_toolbar_layer").visible = true
	await get_tree().create_timer(0.6).timeout


func _ready() -> void:
	DataRegistry.ensure_loaded()
	var args := Array(OS.get_cmdline_user_args())
	# --shots <目录>：只截整屏核对（商店关着 / 打开各一张），不写 preview.png
	var shots_dir := ""
	var at := args.find("--shots")
	if at >= 0 and at + 1 < args.size():
		shots_dir = str(args[at + 1])
		args.remove_at(at + 1)
		args.remove_at(at)
	# --refresh（配 --shots）：商店开着时演一次刷新特效，按 REFRESH_SHOTS_MS 连拍（12-03 做珊瑚皮肤的泡泡时加）。
	# 只演特效、不真的刷新商店（commit 传空函数），不动金币和存档。
	var refresh_shots := args.has("--refresh")
	args.erase("--refresh")
	var skins := args
	if skins.is_empty():
		push_error("要给皮肤 id，例如 -- prep_skin_sakura")
		get_tree().quit(1)
		return
	var review: Control = (load(REVIEW_SCENE) as PackedScene).instantiate()
	add_child(review)
	await get_tree().create_timer(1.0).timeout
	var failed := 0
	for skin_id in skins:
		await review.show_skin(str(skin_id))
		await get_tree().create_timer(SETTLE_SEC).timeout
		if not shots_dir.is_empty():
			DirAccess.make_dir_recursive_absolute(shots_dir)
			for open in [false, true]:
				review.shop_open_box.button_pressed = open
				await get_tree().create_timer(1.2).timeout
				review.get("_toolbar_layer").visible = false
				await RenderingServer.frame_post_draw
				get_viewport().get_texture().get_image().save_png("%s/%s_%s.png" % [shots_dir, skin_id, "shop_open" if open else "shop_closed"])
				review.get("_toolbar_layer").visible = true
			if refresh_shots:
				await _shoot_refresh(review, shots_dir, str(skin_id))
			review.shop_open_box.button_pressed = false
			print("PREP_SKIN_SHOTS %s" % skin_id)
			continue
		var path: String = await review.save_preview()
		print("PREP_SKIN_PREVIEW %s -> %s" % [skin_id, path if not path.is_empty() else "FAILED"])
		if path.is_empty():
			failed += 1
	get_tree().quit(1 if failed > 0 else 0)
