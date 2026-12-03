extends Node

# 棋盘皮肤预览（scenes/menu/SkinBoardPreview.gd，2026-12-02）的合同：
#   1. 进来时玩家的 GameState 整份拍快照、换成演示阵容；关掉后原样放回（金币、回合、棋盘、view_id 都回来）。
#   2. 摆放界面整块用预览的那张皮肤（PrepSkin.view_id），玩家自己的皮肤（active_id）不动。
#   3. 只有「商店」和「刷新」能点：真点商店按钮能开商店；真点商店里的卡买不了；真点刷新演的是**这张皮肤**的
#      刷新特效，不扣钱、不加刷新次数、不排存档。
#   4. 对局里不传 mode 的刷新特效照旧按自己的皮肤（共享路径不变）。
#   5. 祈愿弹窗：真点皮肤图案能进棋盘预览；载入途中关掉也会把 GameState 放回去。
#   6. 棋盘上不摆棋子（12-02 用户：「不要摆棋子在上面」）。
#   7. 预览**不在**商城页 / 祈愿弹窗里面，而是挂在那一页旁边、预览期间把那一页藏起来（12-02 实机：挂在弹窗里，
#      3D 棋盘被商城页和弹窗的 2D 整片盖住，只剩按钮和字浮在弹窗上）。关掉后那一页显示回来；
#      那一页被整个清掉（换页 / 返回键）时预览跟着退、GameState 也放回去。
# 不联网：没登录，预览本身也不发请求。
#   Godot_v4.7-stable_win64_console.exe --headless --path . res://tools/skin_board_preview_check.tscn

const Harness := preload("res://tools/CheckHarness.gd")
const BoardPreview := preload("res://scenes/menu/SkinBoardPreview.gd")
const RefreshBurn := preload("res://scenes/prep/effects/PrepShopRefreshBurn.gd")
const PrepSkin := preload("res://scenes/prep/PrepSkin.gd")
const WISH := preload("res://scenes/menu/SkinWishDialog.gd")
const ACTION_BUTTON := preload("res://ui/components/GloryActionButton.tscn")
const BURN_SHADER: Shader = preload("res://assets/shaders/prep_scroll_burn.gdshader")
const SKIN := "prep_skin_sakura"

var _h := Harness.new("skin_board_preview")


func _ready() -> void:
	var previous_skin := PrepSkin.active_id
	PrepSkin.active_id = PrepSkin.DEFAULT_ID
	PrepSkin.view_id = ""
	if PrepSkin.has_skin(SKIN):
		await _case_board_preview()
		await _case_wish_dialog_opens_preview()
		await _case_page_cleared_while_previewing()
	else:
		_h.fail("skin_missing", "包里没有 %s，测不了" % SKIN)
	await _case_default_refresh_unchanged()
	PrepSkin.active_id = previous_skin
	_h.finish(get_tree())


func _frames(n: int) -> void:
	for _i in n:
		await get_tree().process_frame


# 玩家「真正的」那一局：几个一眼认得出的值，预览关掉后必须一模一样。
func _stage_player_run() -> void:
	GameState.reset_run()
	GameState.round_index = 9
	GameState.gold = 777
	GameState.carrots = 5
	GameState.board_slots[0] = {"uid": "player_own_piece", "id": "human_archer", "star": 2, "def": {}}


func _click(at: Vector2) -> void:
	for pressed in [true, false]:
		var click := InputEventMouseButton.new()
		click.button_index = MOUSE_BUTTON_LEFT
		click.pressed = pressed
		click.position = at
		click.global_position = at
		get_viewport().push_input(click, true)
		await _frames(1)


func _wait_ready(preview: Node) -> bool:
	for _i in 900:
		var cover := preview.find_child("LoadingCover", true, false) as Control
		if cover != null and not cover.visible:
			return true
		await get_tree().process_frame
	return false


func _case_board_preview() -> void:
	_stage_player_run()
	var preview := BoardPreview.new()
	preview.skin_id = SKIN
	add_child(preview)
	var loaded_ok: bool = await _wait_ready(preview)
	_h.expect(loaded_ok, "never_ready", "棋盘预览一直没载完（载入遮罩没收起）")
	var prep: Control = preview.get("_prep")
	_h.expect(prep != null and bool(prep.get("spectator_view")) and str(prep.get("skin_preview_id")) == SKIN,
		"not_readonly_prep", "预览里的摆放界面没走只读路径 / 没带上预览皮肤")
	_h.expect(PrepSkin.view_id == SKIN and PrepSkin.active_id == PrepSkin.DEFAULT_ID, "wrong_skin",
		"预览中棋盘应显示 %s（view_id），玩家自己的皮肤不动；实际 view=%s active=%s" % [SKIN, PrepSkin.view_id, PrepSkin.active_id])
	_h.expect(GameState.gold == 48 and GameState.round_index == 3,
		"demo_not_staged", "预览里应是演示数据（48 金、第 3 回合），实际 %d 金、第 %d 回合" % [GameState.gold, GameState.round_index])
	var pieces := 0
	for cell in GameState.board_slots + GameState.bench_slots:
		if cell != null:
			pieces += 1
	_h.expect(pieces == 0, "pieces_on_board", "预览的棋盘 / 待命区上不该摆棋子，实际 %d 个" % pieces)

	var shop: Variant = prep.get("_shop") if prep != null else null
	var shield := preview.find_child("SkinPreviewInputShield", true, false) as Control
	_h.expect(shop != null and shield != null, "no_shield", "预览没有那层只开两个洞的遮罩")
	if shop == null or shield == null:
		preview.free()
		return
	var open_button: Control = shop.open_button
	var open_at := open_button.get_global_rect().get_center()
	_h.expect(not shield._has_point(shield.get_global_transform().affine_inverse() * open_at), "shop_button_blocked",
		"遮罩没在商店按钮上开洞")
	var board_at := get_viewport().get_visible_rect().size * Vector2(0.45, 0.4)
	_h.expect(shield._has_point(shield.get_global_transform().affine_inverse() * board_at), "board_not_blocked",
		"遮罩在棋盘上漏了：棋子能被拖动")

	await _click(open_at)
	await _frames(2)
	_h.expect(bool(shop.picker_open), "shop_not_opened", "真点商店按钮没打开商店")
	if bool(shop.picker_open) and not (shop.buttons as Array).is_empty():
		var card := shop.buttons[0] as Control
		await _click(card.get_global_rect().get_center())
		await _frames(2)
		_h.expect(GameState.gold == 48 and int(shop.selected) == -1, "card_clickable",
			"预览里商店的卡还能点（选中 %d、金币 %d）" % [int(shop.selected), GameState.gold])
	var offers_before: Array = GameState.shop_offers.duplicate(true)
	var refresh: Control = shop.refresh_button
	_h.expect(refresh != null and refresh.is_visible_in_tree(), "no_refresh", "商店开着时看不到刷新按钮")
	if refresh != null:
		await _click(refresh.get_global_rect().get_center())
		await _frames(1)
		var burn: RefreshBurn = prep.get("_shop_refresh_burn")
		var want := PrepSkin.refresh_fx_for(SKIN)
		_h.expect(burn != null and burn.is_playing() and str(burn.get("_mode")) == want, "wrong_refresh_fx",
			"真点刷新应演 %s 的刷新特效（%s），实际 %s" % [SKIN, want, str(burn.get("_mode")) if burn != null else "没演"])
		await get_tree().create_timer(0.8).timeout
		_h.expect(GameState.gold == 48 and GameState.shop_refresh_uses_this_round == 0, "refresh_charged",
			"预览里刷新扣了钱 / 记了次数（金币 %d、次数 %d）" % [GameState.gold, GameState.shop_refresh_uses_this_round])
		_h.expect(not bool(SaveManager.get("_save_pending")), "refresh_saved", "预览里刷新排了一次存档 —— 会把演示阵容写进玩家存档")
		_h.expect(GameState.shop_offers != offers_before, "no_reroll", "刷新特效演完商店没换一批货")

	var closed := [0]
	preview.close_requested.connect(func() -> void: closed[0] += 1)
	var exit := preview.find_child("ExitPreview", true, false) as Button
	_h.expect(exit != null, "no_exit", "预览没有「退出预览」")
	if exit != null:
		await _click(exit.get_global_rect().get_center())
	_h.expect(closed[0] == 1, "exit_not_clickable", "真点「退出预览」没发 close_requested（被摆放界面的遮罩挡住了？）")
	remove_child(preview)
	preview.free()
	await _frames(1)
	_h.expect(GameState.gold == 777 and GameState.round_index == 9 and GameState.carrots == 5
		and GameState.board_slots[0] is Dictionary and str((GameState.board_slots[0] as Dictionary).get("uid", "")) == "player_own_piece",
		"run_not_restored", "关掉预览后玩家那一局没原样回来（金币 %d、第 %d 回合）" % [GameState.gold, GameState.round_index])
	_h.expect(PrepSkin.view_id == "", "view_id_left", "关掉预览后 PrepSkin.view_id 没清（下一局摆放界面会顶着预览的皮肤）")


# 照真机的层级搭：一页（代替商城页）里面开着祈愿弹窗（Main 就是 screen.add_child(wish)）。
func _page_with_dialog() -> Array:
	var page := Control.new()
	page.name = "FakeShopPage"
	page.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(page)
	var dialog := WISH.new()
	dialog.set("skin_id", SKIN)
	page.add_child(dialog)
	await _frames(2)
	return [page, dialog]


func _open_via_dialog(dialog: Node) -> Node:
	var art := dialog.find_child("PreviewArt", true, false) as Button
	if art != null:
		# 真点一下（不是直接发 pressed）：证明弹窗里没有别的控件盖在图上
		await _click(art.get_global_rect().get_center())
	await _frames(1)
	for child in get_children():
		if child.get_script() == BoardPreview:
			return child
	return null


func _case_wish_dialog_opens_preview() -> void:
	_stage_player_run()
	var built: Array = await _page_with_dialog()
	var page: Control = built[0]
	var dialog: Node = built[1]
	_h.expect(dialog.find_child("PreviewArt", true, false) is Button and dialog.find_child("PreviewHint", true, false) != null,
		"no_preview_button", "祈愿弹窗左边的皮肤图案不是按钮 / 没有「进入棋盘预览」提示")
	var opened := await _open_via_dialog(dialog)
	_h.expect(opened != null and str(opened.get("skin_id")) == SKIN, "preview_not_opened",
		"点祈愿弹窗的皮肤图案没有进 %s 的棋盘预览（应挂在商城页旁边，不在页里面）" % SKIN)
	_h.expect(opened == null or not page.is_ancestor_of(opened), "preview_inside_page",
		"预览挂在商城页 / 弹窗里面了：3D 棋盘会被它们的 2D 整片盖住")
	_h.expect(not page.visible, "page_not_hidden", "预览期间商城页（连同祈愿弹窗）没藏起来，会盖在 3D 棋盘上")
	if opened != null:
		# 还在载入就关：GameState 也得放回去
		opened.call("_close")
		await _frames(3)
		_h.expect(dialog.get("_overlay") == null, "preview_not_closed", "预览关掉后祈愿弹窗还以为有浮层（ESC 会失灵）")
		_h.expect(page.visible, "page_not_restored", "关掉预览后商城页没显示回来")
		_h.expect(GameState.gold == 777 and GameState.round_index == 9, "run_not_restored_early_close",
			"载入途中关掉预览，玩家那一局没回来（金币 %d）" % GameState.gold)
	remove_child(page)
	page.free()
	await _frames(2)


# 预览开着时整页被清掉（Main._clear 换页 / 真机返回键）：预览跟着退，GameState 放回去，不会留在下一页上。
func _case_page_cleared_while_previewing() -> void:
	_stage_player_run()
	var built: Array = await _page_with_dialog()
	var page: Control = built[0]
	var opened := await _open_via_dialog(built[1])
	if opened != null:
		await _wait_ready(opened)
	remove_child(page)
	page.queue_free()
	await _frames(3)
	_h.expect(opened == null or not is_instance_valid(opened) or not opened.is_inside_tree(), "preview_left_behind",
		"商城页被清掉后预览还留着（会盖在下一页上）")
	_h.expect(GameState.gold == 777 and GameState.round_index == 9, "run_not_restored_on_clear",
		"预览开着时整页被清掉，玩家那一局没回来（金币 %d）" % GameState.gold)
	_h.expect(PrepSkin.view_id == "", "view_id_left_on_clear", "预览开着时整页被清掉，PrepSkin.view_id 没清")


# 对局里的调用不传 mode：必须照旧按自己的皮肤演。
func _case_default_refresh_unchanged() -> void:
	var host := Control.new()
	host.size = Vector2(1000, 400)
	add_child(host)
	var scroll := TextureRect.new()
	scroll.size = Vector2(920, 280)
	host.add_child(scroll)
	var button: Button = ACTION_BUTTON.instantiate()
	host.add_child(button)
	var burn := RefreshBurn.new()
	host.add_child(burn)
	burn.setup(scroll, button, BURN_SHADER)
	burn.play(func() -> void: pass)
	await _frames(1)
	_h.expect(str(burn.get("_mode")) == PrepSkin.refresh_fx(), "default_path_changed",
		"不传 mode 时应按自己的皮肤（%s），实际 %s" % [PrepSkin.refresh_fx(), str(burn.get("_mode"))])
	await get_tree().create_timer(0.7).timeout
	remove_child(host)
	host.free()
