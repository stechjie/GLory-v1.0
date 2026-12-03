extends "res://scenes/prep/PrepFlowController.gd"

# 商店档位曲线与服务端共用一份，见 scripts/economy/ShopRoll.gd。
# 用 preload 而非 class_name：新增的全局类要等编辑器重扫才进类缓存，
# 而服务端包是直接打包仓库里的缓存文件的（make_server_zip.ps1）。
const ShopRoll := preload("res://scripts/economy/ShopRoll.gd")
const RacePick := preload("res://scripts/units/RacePick.gd")
const CarrotEconomy := preload("res://scripts/economy/CarrotEconomy.gd")
const UnitGrowth := preload("res://scripts/units/UnitGrowth.gd")
func _drop_on_board(board_index: int, data: Variant) -> void:
	if not can_edit_formation():
		return
	_drop_consumed = true
	_set_shop_sell_mode(false)
	if typeof(data) != TYPE_DICTIONARY:
		return
	var d: Dictionary = data
	# 10.06 反馈第 7 条：商店棋子若落回商店里，不触发购买（见 _shop_drop_inside_store）。
	if _shop_drop_inside_store(d):
		return
	match str(d.get("kind", "")):
		"shop":
			if GameState.tutorial_mode:
				return
			_buy_or_merge_shop_to_board(int(d.get("index", -1)), board_index)
		"board":
			_move_or_merge_board(int(d.get("index", -1)), board_index)
		"bench":
			if GameState.tutorial_mode and TutorialMode.step == TutorialMode.Step.BUY_3:
				return
			_move_or_merge_bench_to_board(int(d.get("index", -1)), board_index)
func _drop_on_bench(bench_index: int, data: Variant) -> void:
	if not can_edit_formation():
		return
	_drop_consumed = true
	_set_shop_sell_mode(false)
	if typeof(data) != TYPE_DICTIONARY:
		return
	var d: Dictionary = data
	# 10.06 反馈第 7 条：同上 —— 落点在商店里就不买。
	if _shop_drop_inside_store(d):
		return
	match str(d.get("kind", "")):
		"shop":
			_buy_or_merge_shop_to_bench(int(d.get("index", -1)), bench_index)
		"board":
			_move_or_merge_board_to_bench(int(d.get("index", -1)), bench_index)
		"bench":
			_move_or_merge_bench(int(d.get("index", -1)), bench_index)


# 10.06 反馈第 7 条：拖动商店棋子时，松手点还在**商店里**（弹窗 / 外挂层上的钱袋、刷新键）
# 就不算一次「买它」。
#
# 根因：商店弹窗是**非模态**的透明 Container（mouse_filter=PASS）、背景层一律 IGNORE，
# 所以悬在它下面的棋盘格/待命格仍会接到这次放置 —— 弹窗又正好压在棋盘下缘，
# 「在商店里随手一拖松手」就被当成上阵买入（误购）。
# 这里只在 **kind=="shop"** 且商店确实开着、鼠标落在商店矩形内时拦下；
# 拖到棋盘/待命格空位照旧买入（那是正常路径）。
# `at` 只是给门禁留的落点入口：省略时就是真实鼠标位置（生产路径原样）。
# 之所以要能指定：headless 里 `get_global_mouse_position()` 拿不到真光标，
# 而这条判据的核心恰恰是「落点在哪」，不给入口就只能写一条自证式断言。
func _shop_drop_inside_store(data: Dictionary, at: Vector2 = Vector2.INF) -> bool:
	if str(data.get("kind", "")) != "shop":
		return false
	if _shop == null or not _shop.picker_open:
		return false
	var point := get_global_mouse_position() if at == Vector2.INF else at
	var panel := _shop.panel
	if panel != null and is_instance_valid(panel) and panel.visible and panel.get_global_rect().has_point(point):
		return true
	var side := _shop.side_controls
	if side != null and is_instance_valid(side) and side.visible:
		for child in side.get_children():
			if child is Control and (child as Control).visible and (child as Control).get_global_rect().has_point(point):
				return true
	return false

func _can_drop_to_sell(data: Variant) -> bool:
	return typeof(data) == TYPE_DICTIONARY and str((data as Dictionary).get("kind", "")) in ["board", "bench"]

func _drop_to_sell(data: Variant) -> void:
	if not can_edit_formation():
		return
	_drop_consumed = true
	_set_shop_sell_mode(false)
	if not _can_drop_to_sell(data):
		return
	# 最后一只棋子不允许出售（9.10 测试报告）：拖到出售区应当被挡下并说明原因，
	# 而不是"看起来能卖、松手才发现卖光了"。
	if not PrepRules.can_sell_unit():
		show_message(tr("toast_last_unit_no_sell"))
		return
	var d := data as Dictionary
	match str(d.get("kind", "")):
		"bench":
			_sell_bench_index(int(d.get("index", -1)))
		_:
			_sell_board_index(int(d.get("index", -1)))

func _on_drag_started(payload: Dictionary) -> void:
	if not can_edit_formation():
		return
	_active_drag_payload = payload.duplicate(true)
	_drop_consumed = false
	_set_shop_sell_mode(str(payload.get("kind", "")) in ["board", "bench"])
	_board_hud.drop_highlight_active = str(payload.get("kind", "")) in ["shop", "board", "bench"]
	_board_hud.drop_hover_index = -1
	_board_hud.range_hover_index = -1
	_board_hud.standby_drop_highlight_active = str(payload.get("kind", "")) in ["shop", "board", "bench"]
	_board_hud.standby_drop_hover_index = -1
	_board_hud.refresh_board()
	_board_hud.refresh_bench()
	if GameState.tutorial_mode:
		TutorialMode.update_overlay()

func _on_drag_ended() -> void:
	if not can_edit_formation():
		_finish_drag_state()
		return
	# Released without landing on a cell -> snap into the nearest valid cell.
	if not _drop_consumed and not _active_drag_payload.is_empty():
		var released_at := get_global_mouse_position()
		# ★ 10.08 反馈第 9 条：拖棋盘/待命单位松手在「商店卡片 / 金图标」上时，
		#   那里不是任何实际拖放目标，以前会掉到这里被 **吸附回待命区** ⇒ 表现为
		#   「丢上去没反应，卖不掉」。这里抢在吸附之前按出售处理。
		#   命中范围比看得见的红色区域大（见 _point_in_sell_coverage）。
		if _can_drop_to_sell(_active_drag_payload) and _point_in_sell_coverage(released_at):
			_drop_to_sell(_active_drag_payload)
		else:
			_snap_drop_to_nearest(released_at, _active_drag_payload)
	_finish_drag_state()


# ★ 出售的**命中范围**：可见红区 ∪ 商店弹窗 ∪ 侧栏（钱袋 / 金图标 / 刷新键）。
#
# 为什么和「看得见的红区」不是同一个矩形（10.08c 真机回归的教训）：
#   把红区实际放大去覆盖商店，会①压掉商店刷新按钮（用户报「商店打开后没有刷新按钮」）
#   ②盖住待命区让棋子拖不回去（用户报「售卖区被异常放大，棋子无法回到待命区」）。
#   ⇒ 视觉归视觉（PrepUI 里红区保持原尺寸），命中范围在这里单独放宽，玩家看不见。
#
# `at` 可由门禁指定落点（headless 拿不到真光标），省略时取真实鼠标位置。
# 商店没开时只有红区本身有效 —— 那种情况下按钮本来就不在屏幕上。
func _point_in_sell_coverage(at: Vector2 = Vector2.INF) -> bool:
	if _shop == null:
		return false
	var point := get_global_mouse_position() if at == Vector2.INF else at
	var overlay := _shop.sell_overlay
	if overlay != null and is_instance_valid(overlay) and overlay.visible \
			and overlay.get_global_rect().has_point(point):
		return true
	if not _shop.picker_open:
		return false
	return _point_in_shop_chrome(point)


# 商店自己的可视部件：弹窗本体 + 侧挂控件（钱袋 A / 刷新键等）。
# 与 _shop_drop_inside_store 用的是同一套判定（那边管「别误购」，这边管「要能卖」）。
func _point_in_shop_chrome(point: Vector2) -> bool:
	var panel := _shop.panel
	if panel != null and is_instance_valid(panel) and panel.visible \
			and panel.get_global_rect().has_point(point):
		return true
	var side := _shop.side_controls
	if side != null and is_instance_valid(side) and side.visible:
		for child in side.get_children():
			if child is Control and (child as Control).visible \
					and (child as Control).get_global_rect().has_point(point):
				return true
	return false

# 拖拽收尾：清掉拖拽态，把棋盘/待命区恢复成「没在拖」的样式。
#
# 从 `_on_drag_ended` 拆出来是给**商店卡片**那条路用的（10.05 第 2 条返工）：
# 商店卡的 drag_owner 是商店面板，它把起拖/松手转发成信号，由 PrepScreen 接到
# `_on_drag_started` / 这里。刻意**只共用收尾**、不让商店走 `_on_drag_ended` ——
# 那样会多做一次 `_snap_drop_to_nearest`，把「商店卡随手一放」变成自动买入，
# 与现状不同，属于这次返工不该顺手改掉的行为。
func _finish_drag_state() -> void:
	_active_drag_payload = {}
	_drop_consumed = false
	_set_shop_sell_mode(false)
	_board_hud.drop_highlight_active = false
	_board_hud.drop_hover_index = -1
	_board_hud.range_hover_index = -1
	_board_hud.standby_drop_highlight_active = false
	_board_hud.standby_drop_hover_index = -1
	_board_hud.refresh_board()
	_board_hud.refresh_bench()
	if GameState.tutorial_mode:
		TutorialMode.update_overlay()

func _snap_drop_to_nearest(global_pos: Vector2, payload: Dictionary) -> void:
	if not can_edit_formation():
		return
	# Search board + bench cells for the nearest one that accepts this payload.
	var best_dist := INF
	var best_is_board := false
	var best_index := -1
	for i in _board_hud.buttons.size():
		var btn: Control = _board_hud.buttons[i]
		if not is_instance_valid(btn) or not btn.is_visible_in_tree():
			continue
		if not PrepRules.can_drop_on_board(i, payload):
			continue
		var dist := global_pos.distance_to(btn.get_global_rect().get_center())
		if dist < best_dist:
			best_dist = dist
			best_is_board = true
			best_index = i
	for i in _board_hud.bench_buttons.size():
		var btn: Control = _board_hud.bench_buttons[i]
		if not is_instance_valid(btn) or not btn.is_visible_in_tree():
			continue
		if not PrepRules.can_drop_on_bench(i, payload):
			continue
		var dist := global_pos.distance_to(btn.get_global_rect().get_center())
		if dist < best_dist:
			best_dist = dist
			best_is_board = false
			best_index = i
	if best_index < 0:
		return
	# Only snap from a reasonable distance so far-away releases are ignored.
	if best_dist > 180.0:
		return
	if best_is_board:
		_drop_on_board(best_index, payload)
	else:
		_drop_on_bench(best_index, payload)
func _set_shop_sell_mode(enabled: bool) -> void:
	_shop.drag_sell_mode = enabled
	if _shop.sell_overlay != null:
		# 红区维持原尺寸（PrepUI 里定的几何），这里只管显隐。
		# 商店 / 金图标位置的出售由 _point_in_sell_coverage() 在 _on_drag_ended 里兜，
		# 不靠把红区撑大 —— 撑大会挡住刷新按钮与待命区（10.08c 真机回归）。
		_shop.sell_overlay.visible = enabled

func _on_hire_mercenary(index: int) -> void:
	if not can_edit_formation():
		return
	if not PrepRules.can_hire_mercenary(index):
		return
	var empty := PrepRules.first_empty_mercenary_slot()
	if empty < 0:
		return
	_hire_mercenary_to_slot(index, empty)
	if GameState.tutorial_mode:
		TutorialMode.sync()
func _hire_mercenary_to_slot(index: int, mercenary_index: int) -> void:
	if not can_edit_formation():
		return
	var mercs: Array = DataRegistry.get_table("mercenaries").get("mercenaries", [])
	if index < 0 or index >= mercs.size():
		return
	if mercenary_index < 0 or mercenary_index >= GameState.mercenary_slots.size():
		return
	if GameState.mercenary_slots[mercenary_index] != null:
		return
	if not PrepRules.can_hire_mercenary(index):
		return
	var m: Dictionary = mercs[index]
	# 10.04（萝卜交易失败：merc_slot_occupied）：**客机路径也必须在发请求之前判萝卜。**
	# 原来这道门只写在下面的单机分支里，客机在上一段发完 request_economy 就 return 了
	# ⇒ 萝卜已经花完时点卡照样发请求，服务端回了什么就弹什么，
	# 于是玩家在「抽升级石」界面上也会看到上一笔雇佣留下的佣兵错误码。
	# 房主/单机本来就有这道门（`show_message("萝卜不足")` 在下面），
	# 客机补上之后三条路径口径一致：买不了就当场说清楚，不发无谓的请求。
	var gate_cost := PrepRules.mercenary_hire_cost(m)  # 11.28：同种第 4 只起加价
	if gate_cost < 0 or GameState.carrots < gate_cost:
		show_message("萝卜不足")
		SfxService.play(SfxService.CUE_UI_REJECT)
		return
	if not GameState.tutorial_mode and NetworkService.team_active and not NetworkService.is_host:
		if not NetworkService.carrot_economy_enabled():
			show_message("联机萝卜系统尚未开启")
			return
		NetworkService.request_economy("hire_merc_carrot", {
			"merc_id": str(m.get("id", "")),
			"merc_slot": mercenary_index,
		})
		return
	var carrot_cost := PrepRules.mercenary_hire_cost(m)
	# 9.25：教学与正式局一样用萝卜雇佣兵（原先教学扣金币，教的是一套正式局用不上的规则）。
	# 花掉的萝卜照常计入营地成长，教学里就能看到营地升级。
	if carrot_cost < 0 or GameState.carrots < carrot_cost:
		show_message("萝卜不足")
		return
	GameState.carrots -= carrot_cost
	GameState.record_merc_carrot_spend(carrot_cost)
	var def := m.duplicate(true)
	def["is_mercenary"] = true
	GameState.mercenary_slots[mercenary_index] = {"id": def.id, "uid": GameState.mint_piece_uid(), "star": 1, "def": def, "is_mercenary": true}
	# 9.17：召唤佣兵音。**播在这一行之后**，因为到这里才算「业务已确认成功」——
	# 上面每一道 return（栏位满 / 萝卜不够 / 不满足雇佣规则）都是没成交，不该出声。
	#
	# 这条只覆盖房主 / 单机 / 教程：客机在 L150 就 return 了（走服务端 `request_economy`
	# 裁决），那一路的声音在回执落地处播（PrepUI._on_carrot_economy_receipt 的
	# hire_merc_carrot 分支）。两条路径互斥，所以不会叠。
	#
	# 队友那边由 NetworkService.team_prep_mercs_changed → PrepUI._check_team_merc_alert
	# 按座位增量补播（那一段**故意跳过自己那格**，否则房主在这里响一次、同步回来又响一次）。
	SfxService.play(SfxService.CUE_MERC_SUMMON)
	_mark_online_board_changed()
	NetworkService.team_send_prep_mercs()
	SaveManager.save_run()
	_refresh_all()
	# A carrot-paid hire can cross a farm threshold. Refresh the world prop in
	# the same transaction so its decoration and level-up VFX change immediately.
	refresh_carrot_gathering()

func request_carrot_harvest_upgrade() -> void:
	# 9.25：教学里在「升级采集」那一步放行（不受第 2 回合才解锁的限制），其余步骤不放行。
	if GameState.tutorial_mode:
		if not TutorialMode.allows_carrot_action("harvest_upgrade"):
			show_message(TutorialMode.follow_arrow_hint())
			SfxService.play(SfxService.CUE_UI_REJECT)
			return
	elif GameState.round_index < 2:
		show_message("下一回合解锁升级")
		return
	if NetworkService.team_active and not NetworkService.is_host:
		if not NetworkService.carrot_economy_enabled():
			show_message("联机萝卜系统尚未开启")
			return
		# 非权威金币模式上报买卖后的当前余额；权威模式由服务端账本结算。
		NetworkService.request_economy("upgrade_harvest_tech", {"gold": GameState.gold})
		return
	var result := GameState.upgrade_harvest_tech()
	if not bool(result.get("ok", false)):
		# 10.04：这一处原先把内部错误码原样拼进 UI（`采集科技无法升级：harvest_locked_first_round`），
		# 与「萝卜交易失败」是**同一种毛病**。统一走映射表，未登记的码也不会泄漏。
		show_message(carrot_action_error_text("upgrade_harvest_tech", str(result.get("error", ""))))
		SfxService.play(SfxService.CUE_UI_REJECT)
		return
	# 9.17：只在这一条 ok 分支上响。
	SfxService.play(SfxService.CUE_HARVEST_TECH_UPGRADE)
	SaveManager.save_run()
	_refresh_all()

func request_upgrade_stone_draw() -> void:
	# 9.25：教学里在「抽升级石」那一步放行。
	if GameState.tutorial_mode and not TutorialMode.allows_carrot_action("draw_stone"):
		show_message(TutorialMode.follow_arrow_hint())
		SfxService.play(SfxService.CUE_UI_REJECT)
		return
	var en := LocaleManager.get_locale() == "en"
	if not GameState.can_draw_upgrade_stone(GameState.round_index):
		show_message("Stone already drawn this round" if en else "本回合已经抽取过升级石")
		return
	var stone_cost := GameState.upgrade_stone_draw_cost()
	if GameState.carrots < stone_cost:
		show_message(("Not enough carrots: need %d" if en else "萝卜不足：需要%d萝卜") % stone_cost)
		return
	# 教学抽石头那一步送的萝卜可以超过容量（教学文案里讲了），只有那一步不卡容量门槛；
	# 讲完以后照正式局算。
	var scripted_draw := GameState.tutorial_mode and TutorialMode.scripted_stone_draw()
	if GameState.carrot_capacity() < stone_cost and not scripted_draw:
		show_message(("Carrot field too small: must store %d carrots" if en else "萝卜田容量不足：需要能储存%d萝卜") % stone_cost)
		return
	if NetworkService.team_active and not NetworkService.is_host:
		# 与 request_carrot_harvest_upgrade / _hire_mercenary_to_slot 同一道判据。
		# 少了它，开关关掉时服务端会在 _rpc_economy_intent 直接 return（不发回执），
		# 玩家点了没有任何反应也没有任何提示 —— 面板的 online_blocked 置灰读的是
		# **客户端本机**的 flags 文件，两端不一致时按钮是亮的。
		if not NetworkService.carrot_economy_enabled():
			show_message("联机萝卜系统尚未开启")
			return
		NetworkService.request_economy("draw_upgrade_stone", {})
		return
	GameState.carrots -= stone_cost
	GameState.stone_draw_used_round = GameState.round_index
	if stone_cost == 0 and GameState.FINAL_ROUND == 13:
		GameState.free_stone_claimed = true
	else:
		GameState.stone_draw_count += 1
	# 教学固定抽到与 3 星棋子同属性的石头，下一步升四星才一定接得上。
	var stone_type := TutorialMode.forced_stone_type() if scripted_draw \
		else CarrotEconomy.draw_type_from_roll(randf())
	GameState.apply_team_stone(stone_type)
	SaveManager.save_run()
	if en:
		show_message("Received %s Stone" % {"sky": "Sky", "land": "Land", "ren": "Ren"}.get(stone_type, stone_type))
	else:
		show_message("获得%s石" % {"sky": "天", "land": "地", "ren": "人"}.get(stone_type, stone_type))
	_refresh_all()

# 用一颗同属性升级石把三星升为四星。
# where 是 "board" / "bench"，index 是该数组下标 —— 面板列出来的就是这两个来源。
#
# 判定全部委托 GameState.four_star_check()：面板置灰用它、这里执行也用它，
# 同一份条件不会分家。四星**不能**靠合成获得（合成封顶在 MAX_MERGE_STAR），
# 所以这是唯一的入口。
func request_four_star_upgrade(where: String, index: int) -> void:
	var slots: Array = GameState.board_slots if where == "board" else GameState.bench_slots
	if index >= 0 and index < slots.size() and slots[index] is Dictionary:
		_close_carrot_camp()
		_overlay.show_unit(slots[index], _commit_four_star_uid)

func _commit_four_star_uid(uid: String) -> void:
	if not NetworkService.four_star_request_id.is_empty():
		return
	for where in ["board", "bench"]:
		var slots: Array = GameState.board_slots if where == "board" else GameState.bench_slots
		for index in slots.size():
			if slots[index] is Dictionary and str(slots[index].get("uid", "")) == uid:
				_execute_four_star_upgrade(where, index)
				return

func _execute_four_star_upgrade(where: String, index: int) -> void:
	# 9.25：教学里在「升到四星」那一步放行（本地结算，与单机同一条路径）。
	if GameState.tutorial_mode and not TutorialMode.allows_carrot_action("four_star"):
		show_message(TutorialMode.follow_arrow_hint())
		return
	var slots: Array = GameState.board_slots if where == "board" else GameState.bench_slots
	if index < 0 or index >= slots.size():
		return
	var cell = slots[index]
	# 联机客机：石头在**服务端的队伍仓库**里，本地扣只会被下一份 room_state 还回来
	# （_apply_carrot_state 整块覆盖 team_upgrade_stones）—— 那正是「点了没东西、
	# 而且一颗石头能反复用」的成因。只发意图，等回执落星级。
	if NetworkService.team_active and not NetworkService.is_host:
		if not NetworkService.four_star_upgrade_available():
			show_message("Server upgrade rules need updating" if LocaleManager.get_locale() == "en" else "服务器尚未更新四星费用规则")
			return
		# 本地这份判据**只**用于即时提示与按钮置灰，裁决权在服务端
		# （EconomyLedger._use_upgrade_stone）。两份判据读的是同一批条件，
		# 但服务端那份是唯一算数的。
		var check := GameState.four_star_check(cell)
		if not bool(check.get("ok", false)):
			# 10.04：同族泄漏的**第三处**（探针 s5e 抓出来的 —— 前两处修完它还活着）。
			show_message(carrot_action_error_text("use_upgrade_stone", str(check.get("error", ""))))
			return
		var c: Dictionary = cell
		var rid := NetworkService.request_economy("use_upgrade_stone", {
			"uid": str(c.get("uid", "")),
			"unit_id": str(c.get("id", "")),
			"star": int(c.get("star", 1)),
			"gold": GameState.gold,
		})
		NetworkService.four_star_request_id = rid
		NetworkService.four_star_request_uid = str(c.get("uid", "")) if not rid.is_empty() else ""
		if rid.is_empty():
			show_message("Connection unavailable" if LocaleManager.get_locale() == "en" else "连接不可用，请重连后重试")
		return
	var result := GameState.upgrade_cell_to_four_star(cell)
	if not bool(result.get("ok", false)):
		# 10.04：同族泄漏（原先是 `无法升四星：%s`），统一走映射表。
		show_message(carrot_action_error_text("use_upgrade_stone", str(result.get("error", ""))))
		return
	GameState.record_tiger_starup()
	var d: Dictionary = (cell as Dictionary).get("def", {})
	# 10.18：这条提示**等全屏特效播完再弹**。它在画面中央，而棋子正好也在中段 ——
	# 第一次真棋盘截图里它整条盖在棋子上，羽毛 / 碎晶 / 闪电落下去的那个点被它挡住了。
	var upgraded_text := ("%s upgraded to four stars" if LocaleManager.get_locale() == "en" else "%s 升为四星") 		% DataRegistry.unit_display_name(d, LocaleManager.get_locale() == "en")
	get_tree().create_timer(FOUR_STAR_SCREEN_FX.DURATION).timeout.connect(func() -> void:
		if is_inside_tree():
			show_message(upgraded_text))
	# 9.17：按棋子分流。用 def.id 而不是 def.name —— 客机路径的名字会被
	# DataRegistry.canonicalize_unit_display_names() 按本地化覆写，id 永远稳定。
	# 放在成功判定之后（上面已经 return 掉了所有失败分支），所以只响真的升级。
	SfxService.play(SfxService.star4_cue_for(str(d.get("id", ""))))
	_overlay.hide_detail()
	play_four_star_upgrade.call_deferred(str((cell as Dictionary).get("uid", "")))
	if where == "board":
		_mark_online_board_changed()
	SaveManager.save_run()
	_refresh_all()
func _on_board_pressed(index: int) -> void:
	if not can_edit_formation():
		return
	# 10.12 bug 文档第 4 条：轻点棋子**不再**选中，也**不再**触发挪动。
	#
	# 旧实现是「点 A 选中 → 点 B 把 A 挪过去」。而长按看属性跟业务 pressed 挂在
	# **同一个按钮**上（PrepUI 的 cell.pressed / attach_long_press），于是一次长按
	# 既弹了详情、又把 A 设成了选中态；关掉详情框后 A 仍是选中的，下一次点别的
	# 格子就把它挪走 —— 用户报的「误挪动」正是这一段。
	#
	# 现在挪动只剩一条路：**按住棋子拖到落点**。拖拽由 PrepDragButton.force_drag
	# 发起，落点走 _can_drop_data/_drop_data（PrepBoardCellButton）→ 直接调
	# _move_or_merge_*，完全不经过这里。
	#
	# 「查看属性」改由长按触发，见 PrepUI._inspect_board_cell —— 它只点亮射程
	# 预览，不制造可挪动态。
	#
	# 商店那条轻点链（点商店卡选中 → 点棋盘格买入）**保留**：它针对的是商店卡片，
	# 不是棋盘上的棋子，文档第 4 条没有要求改它。
	if _shop.selected >= 0:
		_buy_or_merge_shop_to_board(_shop.selected, index)

func _on_bench_pressed(index: int) -> void:
	if not can_edit_formation():
		return
	# 同 _on_board_pressed：待命格轻点不再选中/挪动，只保留
	# 「商店卡已选中 → 点待命格买入」这条针对商店卡片的链。
	if _shop.selected >= 0:
		_buy_or_merge_shop_to_bench(_shop.selected, index)

func _buy_or_merge_shop_to_board(shop_index: int, board_index: int) -> void:
	if not can_edit_formation():
		return
	# 9.13 #3：教学是纯本地流程，不存在「等别人」这回事。上一场对局的残留会话
	# （team_active 还在、阶段停在 battle/result）不应把教学卡成等待状态。
	if not GameState.tutorial_mode and NetworkService.team_active and not NetworkService.is_host and not NetworkService.server_prep_confirmed(GameState.round_index):
		show_message(tr("battle_waiting_others"))
		return
	if NetworkService.shop_refresh_in_flight():
		show_message("商店刷新中，请稍候")
		return
	if shop_index < 0 or shop_index >= GameState.shop_offers.size() or bool(GameState.shop_sold[shop_index]):
		return
	if board_index < 0 or board_index >= GameState.board_slots.size():
		return
	var offer: Dictionary = GameState.shop_offers[shop_index]
	var cost := _shop_unit_cost(offer)
	var target = GameState.board_slots[board_index]
	var incoming := {"id": offer.id, "uid": GameState.mint_piece_uid(), "star": 1, "def": offer.duplicate(true)}
	# 教学不允许从商店直接放上棋盘（先买进待命区、再单独一步上阵），但「待命区满了、
	# 买下来正好和棋盘上的同名棋子合星」要放行（10.19 反馈：能升星却提示待命区已满）。
	if GameState.tutorial_mode and not (target is Dictionary and PrepRules.can_merge_cells(target, incoming)):
		_shop.selected = -1
		_refresh_all()
		return
	if target == null:
		# 10.09 bug 文档第 1 条：**棋盘上已有同名唯一棋子**时，不能再一句拒绝。
		#
		# 现场（用户口径）：「当棋盘上人王时，从商店里拖动人王到棋盘上（即便此时棋盘上
		# 是一个一星人王，也不会自动升星），会显示『传奇棋子只能上场一个』，不会进行购买
		# 操作」。改之前这里只有一句 `show_message(toast_unique_limit)` + `return` ——
		# 玩家拖过来的这一枚既没升星、也没进备战区，直接被吞掉。
		#
		# 用户给的三条意图**与下面「上阵已满」的分流顺序完全同构**，所以共用同一份：
		#   （1）棋盘上已上阵的同一唯一棋子**能满足升星条件** → 就地升星；
		#   （2）不满足升星条件 → 新拖动的这一枚进入备战区（先试待命区升星，再找空位）；
		#   （3）同（2）但备战区也满 → 这时才显示「传奇棋子只能上场一个」。
		# 提示口径的差别只在最后一步：棋盘人口满用 `ui_pieces_full`，唯一上限用
		# `toast_unique_limit`。
		if bool(offer.get("unique_on_board", false)) and PrepRules.has_unique_board_unit(str(offer.get("id", "")), PrepRules.board_limit_for_def(offer)):
			if _auto_dispatch_shop_card(shop_index, offer):
				return
			show_message(tr("toast_unique_limit"))
			return
		if GameState.normal_unit_count() >= GameState.normal_unit_cap():
			# 10.05 第 3 条**返工追加的第 4 种情况**（用户原话）：「棋盘满 待命区未满，
			# 拖动商店的棋子到棋盘会自动落到待命区，如果可升星，会自动升星」。
			#
			# 改之前这里只弹一句「棋盘人口已满（N）」就 return —— 玩家拖了半天棋子，
			# 得到的是一句拒绝，而待命区其实还有空位能收下它（截图反馈的那一句提示）。
			# 现在按下面的顺序自动分流：
			#   ① 棋盘上有同名同星能升星的 → 就地升星（最优先：不占新格，还直接变强）；
			#   ② 待命区里有能升星的 → 在待命区升星（同理，省下一个格子）；
			#   ③ 待命区还有空位 → 落到待命区（本条的正文）；
			#   ④ 都不行 → 「棋子已满，无法购买」（第 3 条之（3）的既有口径）。
			if _auto_dispatch_shop_card(shop_index, offer):
				return
			show_message(tr("ui_pieces_full"))
			return
		if GameState.gold < cost:
			show_message(tr("ui_not_enough_gold"))
			# 9.17：买不起 = 按钮被拒绝。
			SfxService.play(SfxService.CUE_UI_REJECT)
			return
		GameState.spend_gold(cost)
		GameState.board_slots[board_index] = incoming
		GameState.shop_sold[shop_index] = true
		var copy_plan := _plan_pet_first_buy_copy(offer)
		_shadow_report_buy(shop_index, incoming, copy_plan)
		_apply_pet_first_buy_copy(copy_plan)
	elif PrepRules.can_merge_cells(target, incoming):
		if GameState.gold < cost:
			show_message(tr("ui_not_enough_gold"))
			# 9.17：买不起 = 按钮被拒绝。
			SfxService.play(SfxService.CUE_UI_REJECT)
			return
		if not _merge_copies_into_cell(target, incoming, [board_index], []):
			return
		GameState.spend_gold(cost)
		GameState.shop_sold[shop_index] = true
		var copy_plan := _plan_pet_first_buy_copy(offer)
		_shadow_report_buy(shop_index, incoming, copy_plan)
		_shadow_report_merge()
		_apply_pet_first_buy_copy(copy_plan)
	else:
		return
	# 9.17：到这里才确定买成了 —— 金币已扣、格子已写、`_shadow_report_buy` 已报。
	# 放在这个汇合点，而不是两个分支里各放一次：两个分支都会落到这里，
	# 分开放就是同一声在两条路径上各写一遍（也就各漏一次的机会）。
	SfxService.play(SfxService.CUE_SHOP_BUY)
	_shop.selected = -1
	if GameState.tutorial_mode:
		TutorialMode.record_shop_purchase()
	_mark_online_board_changed()
	SaveManager.save_run()
	_refresh_all()

func _buy_or_merge_shop_to_bench(shop_index: int, bench_index: int) -> void:
	if not can_edit_formation():
		return
	# 9.13 #3：教学是纯本地流程，不存在「等别人」这回事。上一场对局的残留会话
	# （team_active 还在、阶段停在 battle/result）不应把教学卡成等待状态。
	if not GameState.tutorial_mode and NetworkService.team_active and not NetworkService.is_host and not NetworkService.server_prep_confirmed(GameState.round_index):
		show_message(tr("battle_waiting_others"))
		return
	if NetworkService.shop_refresh_in_flight():
		show_message("商店刷新中，请稍候")
		return
	if shop_index < 0 or shop_index >= GameState.shop_offers.size() or bool(GameState.shop_sold[shop_index]):
		return
	if bench_index < 0 or bench_index >= GameState.bench_slots.size():
		return
	var offer: Dictionary = GameState.shop_offers[shop_index]
	var cost := _shop_unit_cost(offer)
	var target = GameState.bench_slots[bench_index]
	var incoming := {"id": offer.id, "uid": GameState.mint_piece_uid(), "star": 1, "def": offer.duplicate(true)}
	if target == null:
		if GameState.gold < cost:
			show_message(tr("ui_not_enough_gold"))
			# 9.17：买不起 = 按钮被拒绝。
			SfxService.play(SfxService.CUE_UI_REJECT)
			return
		GameState.spend_gold(cost)
		GameState.bench_slots[bench_index] = incoming
		GameState.shop_sold[shop_index] = true
		var copy_plan := _plan_pet_first_buy_copy(offer)
		_shadow_report_buy(shop_index, incoming, copy_plan)
		_apply_pet_first_buy_copy(copy_plan)
	elif PrepRules.can_merge_cells(target, incoming):
		if GameState.gold < cost:
			show_message(tr("ui_not_enough_gold"))
			# 9.17：买不起 = 按钮被拒绝。
			SfxService.play(SfxService.CUE_UI_REJECT)
			return
		if not _merge_copies_into_cell(target, incoming, [], [bench_index]):
			return
		GameState.spend_gold(cost)
		GameState.shop_sold[shop_index] = true
		var copy_plan := _plan_pet_first_buy_copy(offer)
		_shadow_report_buy(shop_index, incoming, copy_plan)
		_shadow_report_merge()
		_apply_pet_first_buy_copy(copy_plan)
	else:
		return
	# 9.17：买成的那一声，与 `_buy_or_merge_shop_to_board` 同一口径（备战席这条路）。
	SfxService.play(SfxService.CUE_SHOP_BUY)
	_shop.selected = -1
	if GameState.tutorial_mode:
		TutorialMode.record_shop_purchase()
	SaveManager.save_run()
	_refresh_all()

# 把这张商店卡自动分流到唯一还收得下它的地方。
#
# **两个调用点**（都在 `_buy_or_merge_shop_to_board` 里，都是「棋盘这条路被规则挡住、
# 但玩家手里确实还有别处能收下它」的情形）：
#   * 「上阵已满」（10.05 第 3 条返工追加）—— 场地人口满了，先看看能不能升星/落待命区；
#   * 「同名唯一已达上限」（10.09 bug 文档第 1 条）—— 棋盘上已有同名唯一棋子，
#     玩家把商店里的第二枚拖了过来，得先试试升星/落待命区，不能一句拒绝吞掉。
# 两处的分流顺序**完全同构**（① 棋盘升星 → ② 待命区升星 → ③ 待命区空位），
# 差别只在最后那句提示由各自的调用方负责（`ui_pieces_full` / `toast_unique_limit`）。
#
# 返回 true = 已经把它路由出去了（买没买成、提示什么，都由被调的那两个买入函数自己负责）；
# 返回 false = 棋盘与待命区都收不下它，由调用方给提示。
#
# 为什么单独抽一个函数而不是在分支里就地写：它必须**复用** `_buy_or_merge_shop_to_board` /
# `_buy_or_merge_shop_to_bench` 那一整套买入流程（扣钱、`shop_sold`、影子账
# `_shadow_report_buy`、音效、存档）。照抄一遍就等于把「哪一步会漏」的机会复制一份。
#
# ★ 第 ① 步在**唯一棋子**这条路上是活代码，不是死代码：`_auto_combine_all()` 每次改动后都会
# 把棋盘+待命区的同名同星自动融合，所以稳态下棋盘上不会挂着可合成的成对棋子 —— 唯一能凑出
# 一对的时刻，恰好就是「玩家正把商店这一枚放下」的当下。也就是说，棋盘上有一枚 1 星人王时，
# 把商店的人王拖过来，第 ① 步就会把它合到那枚上去（= 用户意图(1) 就地升星）。
# 而在「上阵已满」那条路上第 ① 步确实无事可做（同上理由，棋盘已无成对），走 ②③ 落待命区。
func _auto_dispatch_shop_card(shop_index: int, offer: Dictionary) -> bool:
	# ① 棋盘上先升星。走 `_buy_or_merge_shop_to_board` 自己 —— 那条路上 target 非空，
	#    不会再回到「上阵上限」这个分支，递归一层就收。
	var board_merge := PrepRules.first_merge_target(GameState.board_slots, offer)
	if board_merge >= 0:
		_buy_or_merge_shop_to_board(shop_index, board_merge)
		return true
	# ② 待命区升星优先于「找个空位塞进去」：升星省一个格子，而待命区的格子是稀缺的。
	var bench_target := PrepRules.first_merge_target(GameState.bench_slots, offer)
	if bench_target < 0:
		# ③ 待命区空位（本轮返工要的新情况）。
		bench_target = PrepRules.first_empty_bench_slot()
	if bench_target < 0:
		return false
	_buy_or_merge_shop_to_bench(shop_index, bench_target)
	return true

func _would_exceed_board_limit(cell: Dictionary, ignore_index: int = -1) -> bool:
	var d: Dictionary = cell.get("def", {})
	return bool(d.get("unique_on_board", false)) and PrepRules.has_unique_board_unit(str(cell.get("id", "")), PrepRules.board_limit_for_def(d), ignore_index)

func _move_or_merge_board(from_index: int, to_index: int) -> void:
	if not can_edit_formation():
		return
	if from_index < 0 or from_index >= GameState.board_slots.size() or to_index < 0 or to_index >= GameState.board_slots.size():
		_board_hud._selected_board = -1
		return
	var from_cell = GameState.board_slots[from_index]
	var to_cell = GameState.board_slots[to_index]
	if from_cell == null:
		_board_hud._selected_board = -1
		return
	if to_cell == null:
		GameState.board_slots[to_index] = from_cell
		GameState.board_slots[from_index] = null
	# 9.22 bug 修复（用户提交）：「两个同星级人王交换无效」。
	#
	# 现场（用户口径）：两只**同星**人王**都在备战区**，把它们的位置互换 —— 换不动；
	# 而**不同星**的两只人王能换。关键变量是**星级**，不是「在不在场上」。
	#
	# 根因：`can_merge_cells` 为真 与 「这一下合得成」是两件事。升星要几份见
	# `GameConstants.STAR_UPGRADE_COPIES = {1: 2, 2: 3}` —— 1 星靠待合成的那两份就够，
	# **2 星还要再凑第 3 份同名同星**（`_merge_copies_into_cell` 里的 extra），
	# 凑不出来时它返回 false。旧写法在这条路上直接 `return`，
	# 于是整个操作**什么都不发生** —— 玩家看到的就是「交换无效」。
	#
	# 星级边界（`MAX_MERGE_STAR = 3`）正好对上「不同星级的却可以」：
	#   1 星 → 2 份够用 → 旧写法是**合成**（升 2 星），不叫「无效」，看不出这个洞；
	#   2 星 → 缺第 3 份 → 静默 return → **交换无效**（用户报的就是这段）；
	#   3 星 → `star < MAX_MERGE_STAR` 不成立 → `can_merge_cells` 为假 → 走 else 交换，
	#          旧写法本来就是好的。
	#
	# 为什么偏偏是人王暴露出来：人王 `unique_on_board` 限的是**场上**（上限 1），
	# **备战区仍可放多只**，两只同星人王同时在备战区是常态；而每只的成长层数
	# （`king_growth_stacks`）各自独立，所以「换位置」是玩家真会做、且一眼能看出没生效的操作。
	# 普通棋子同样中招，只是两只同星凑不出第三份时等价、换不换看不出来，故一直没被报。
	#
	# 修法：把「能合」与「合得成」并成一个条件，**合不成就落到下面的交换分支**。
	# 安全性：`_merge_copies_into_cell` 在失败路径上不改任何状态 ——
	# extra 找不到就直接返回空字典（`_take_extra_merge_piece` 只在真的取到时才清格子），
	# 所以把它并进 `and` 里是安全的，不存在「合了一半又去交换」。
	#
	# 变异证据见 `tools/prep_swap_check.gd` 文件头与 `work/_qa_922/mutate_swap_fix.py`。
	elif PrepRules.can_merge_cells(to_cell, from_cell) \
			and _merge_copies_into_cell(to_cell, from_cell, [from_index, to_index], []):
		_shadow_report_merge()
		GameState.board_slots[from_index] = null
	else:
		GameState.board_slots[to_index] = from_cell
		GameState.board_slots[from_index] = to_cell
	_board_hud._selected_board = -1
	_mark_online_board_changed()
	SaveManager.save_run()
	_refresh_all()

func _move_or_merge_board_to_bench(from_index: int, bench_index: int) -> void:
	if not can_edit_formation():
		return
	if from_index < 0 or from_index >= GameState.board_slots.size() or bench_index < 0 or bench_index >= GameState.bench_slots.size():
		_board_hud._selected_board = -1
		return
	var from_cell = GameState.board_slots[from_index]
	var to_cell = GameState.bench_slots[bench_index]
	if from_cell == null:
		_board_hud._selected_board = -1
		return
	if to_cell == null:
		GameState.bench_slots[bench_index] = from_cell
		GameState.board_slots[from_index] = null
	# 9.22：合不成就退回交换，理由与根因见 `_move_or_merge_board` 上方的长注释
	# （「两个同星级人王交换无效」的修复）。四个 handler 是同一个改法。
	elif PrepRules.can_merge_cells(to_cell, from_cell) \
			and _merge_copies_into_cell(to_cell, from_cell, [from_index], [bench_index]):
		_shadow_report_merge()
		GameState.board_slots[from_index] = null
	else:
		if _would_exceed_board_limit(to_cell, from_index):
			show_message(tr("toast_unique_limit"))
			_board_hud._selected_board = -1
			_refresh_all()
			return
		GameState.bench_slots[bench_index] = from_cell
		GameState.board_slots[from_index] = to_cell
	_board_hud._selected_board = -1
	_mark_online_board_changed()
	SaveManager.save_run()
	_refresh_all()

func _move_or_merge_bench_to_board(from_index: int, board_index: int) -> void:
	if not can_edit_formation():
		return
	if GameState.tutorial_mode and TutorialMode.step == TutorialMode.Step.BUY_3:
		_board_hud._selected_bench = -1
		return
	if from_index < 0 or from_index >= GameState.bench_slots.size() or board_index < 0 or board_index >= GameState.board_slots.size():
		_board_hud._selected_bench = -1
		return
	var from_cell = GameState.bench_slots[from_index]
	var to_cell = GameState.board_slots[board_index]
	if from_cell == null:
		_board_hud._selected_bench = -1
		return
	if to_cell == null:
		var from_def: Dictionary = from_cell.get("def", {})
		if bool(from_def.get("unique_on_board", false)) and PrepRules.has_unique_board_unit(str(from_cell.get("id", "")), PrepRules.board_limit_for_def(from_def)):
			show_message(tr("toast_unique_limit"))
			_board_hud._selected_bench = -1
			_refresh_all()
			return
		if GameState.normal_unit_count() >= GameState.normal_unit_cap():
			show_message(tr("toast_board_full") % GameState.normal_unit_cap())
			_board_hud._selected_bench = -1
			_refresh_all()
			return
		GameState.board_slots[board_index] = from_cell
		GameState.bench_slots[from_index] = null
	elif PrepRules.can_merge_cells(to_cell, from_cell) \
			and _merge_copies_into_cell(to_cell, from_cell, [board_index], [from_index]):
		_shadow_report_merge()
		GameState.bench_slots[from_index] = null
	else:
		# Occupied by a different unit -> swap the two (bench piece goes on the
		# board, the board piece returns to that bench slot).
		#
		# 9.22：这条路也踩同一个洞（它天然是一个在场、一个在待命区）：两只同星人王
		# 时 `can_merge_cells` 为真、而第三份凑不出来，旧写法在这里静默 return。
		# 现在落到这个分支正常交换。
		var from_def: Dictionary = from_cell.get("def", {})
		if bool(from_def.get("unique_on_board", false)) and PrepRules.has_unique_board_unit(str(from_cell.get("id", "")), PrepRules.board_limit_for_def(from_def), board_index):
			show_message(tr("toast_unique_limit"))
			_board_hud._selected_bench = -1
			_refresh_all()
			return
		GameState.board_slots[board_index] = from_cell
		GameState.bench_slots[from_index] = to_cell
	_board_hud._selected_bench = -1
	_mark_online_board_changed()
	SaveManager.save_run()
	_refresh_all()

func _move_or_merge_bench(from_index: int, to_index: int) -> void:
	if not can_edit_formation():
		return
	if from_index < 0 or from_index >= GameState.bench_slots.size() or to_index < 0 or to_index >= GameState.bench_slots.size():
		_board_hud._selected_bench = -1
		return
	var from_cell = GameState.bench_slots[from_index]
	var to_cell = GameState.bench_slots[to_index]
	if from_cell == null:
		_board_hud._selected_bench = -1
		return
	if to_cell == null:
		GameState.bench_slots[to_index] = from_cell
		GameState.bench_slots[from_index] = null
	# 9.22：**用户报的现场就在这条路上** —— 两只同星（2 星）人王都在备战区，
	# 互换位置。旧写法在这里静默 return（根因与星级边界见 `_move_or_merge_board`
	# 上方的长注释），现在合不成就落到 else 正常交换。
	elif PrepRules.can_merge_cells(to_cell, from_cell) \
			and _merge_copies_into_cell(to_cell, from_cell, [], [from_index, to_index]):
		_shadow_report_merge()
		GameState.bench_slots[from_index] = null
	else:
		GameState.bench_slots[to_index] = from_cell
		GameState.bench_slots[from_index] = to_cell
	_board_hud._selected_bench = -1
	SaveManager.save_run()
	_refresh_all()

func _on_sell_selected() -> void:
	# 最后一只棋子不允许出售：与其让玩家卖光后陷入"没钱买、也没棋子上场"的死局，
	# 不如在这里直接挡住（判据集中在 PrepRules.can_sell_unit）。
	if not PrepRules.can_sell_unit():
		show_message(tr("toast_last_unit_no_sell"))
		return
	if _board_hud._selected_bench >= 0:
		_sell_bench_index(_board_hud._selected_bench)
		return
	if _board_hud._selected_board < 0:
		return
	_sell_board_index(_board_hud._selected_board)

func _sell_board_index(index: int, confirmed: bool = false) -> void:
	if not can_edit_formation():
		return
	if index < 0 or index >= GameState.board_slots.size() or GameState.board_slots[index] == null:
		return
	# 兜底门：无论是点击、拖拽还是四星二次确认回调，最后一只棋子都卖不掉。
	# 放在这里而不是只在入口判一次，是因为确认对话框是异步的 —— 弹窗期间
	# 棋盘可能已经变了（合成 / 服务端覆盖），入口那次判断早已过期。
	if not PrepRules.can_sell_unit():
		if not confirmed:
			show_message(tr("toast_last_unit_no_sell"))
		return
	var cell: Dictionary = GameState.board_slots[index]
	if not confirmed and _needs_four_star_sell_confirm(cell):
		_ask_four_star_sell("board", index, cell)
		return
	var refund := _sell_refund_for_cell(cell)
	var sold_uid := str(cell.get("uid", ""))
	GameState.gold += refund
	GameState.prep_income_total += maxi(0, refund)
	GameState.board_slots[index] = null
	_shadow_report("sell", {"uid": sold_uid})
	_board_hud._selected_board = -1
	_mark_online_board_changed()
	SaveManager.save_run()
	_refresh_all()

func _sell_bench_index(index: int, confirmed: bool = false) -> void:
	if not can_edit_formation():
		return
	if index < 0 or index >= GameState.bench_slots.size() or GameState.bench_slots[index] == null:
		return
	# 同上：最后一只棋子不允许出售（兜底门，覆盖异步确认回调等所有调用路径）。
	if not PrepRules.can_sell_unit():
		if not confirmed:
			show_message(tr("toast_last_unit_no_sell"))
		return
	var cell: Dictionary = GameState.bench_slots[index]
	if not confirmed and _needs_four_star_sell_confirm(cell):
		_ask_four_star_sell("bench", index, cell)
		return
	var refund := _sell_refund_for_cell(cell)
	var sold_uid := str(cell.get("uid", ""))
	GameState.gold += refund
	GameState.prep_income_total += maxi(0, refund)
	GameState.bench_slots[index] = null
	# 9.17：同 _sell_board_index。
	SfxService.play(SfxService.CUE_UNIT_SELL)
	_shadow_report("sell", {"uid": sold_uid})
	_board_hud._selected_bench = -1
	SaveManager.save_run()
	_refresh_all()

# 四星出售前的二次确认（设计文档《萝卜采集与升级石系统设计实施方案》:117）。
#
# 一个四星 = 6 份同名棋子 + 50 萝卜抽到的一颗**队伍共享**升级石。出售不返还石头
# （EconomyLedger.STAR_REFUND_MULTIPLIER 只给金币），而拖拽卖棋是一步到位的：
# 一次误拖就把队友一起攒的石头也扔了。三星及以下不弹，避免打断正常的卖棋节奏。
const FOUR_STAR_SELL_DIALOG := "prep_four_star_sell"
# 读枚举而不是写 1：Intent 的成员顺序一改，硬写的数字会静默指向别的意图。
const ConfirmDialog := preload("res://ui/components/GloryConfirmDialog.gd")

func _needs_four_star_sell_confirm(cell: Variant) -> bool:
	if typeof(cell) != TYPE_DICTIONARY:
		return false
	return int((cell as Dictionary).get("star", 1)) >= GameState.MAX_UNIT_STAR

func _ask_four_star_sell(where: String, index: int, cell: Dictionary) -> void:
	var d: Dictionary = cell.get("def", {})
	# 10.16 bug 文档第 2 条：棋子名与标题 / 正文 / 按钮同一套本地化口径。
	# 直读 d.name 在英文界面下永远是中文（canonicalize 只同步改名、不做本地化）；
	# 这里弹的正是「卖掉一颗四星」，而四星只能由三星 + 升级石得来，属于同一条链路。
	var english := LocaleManager.get_locale() == "en"
	var unit_name := PrepWidgets.unit_name(d) if not d.is_empty() else ("Unit" if english else "棋子")
	# 对话框解析时棋盘可能已经变了（拖拽、合成、服务端覆盖）。记下 id，回来再核对，
	# 否则确认键会卖掉**换到这一格上的另一枚棋子**。
	var unit_id := str(cell.get("id", ""))
	var refund := _sell_refund_for_cell(cell)
	DialogService.confirm({
		"request_id": FOUR_STAR_SELL_DIALOG,
		"owner": self,
		"intent": ConfirmDialog.Intent.DANGER,   # 不可逆，焦点默认留在取消
		"title": "出售四星棋子" if not english else "Sell a Four-Star Unit",
		"body": ("卖掉「%s」只退 %d 金，**升级石不返还**。这颗石头是队伍共享的。" % [unit_name, refund]
			if not english else
			"Selling \"%s\" refunds only %d gold. The upgrade stone is NOT returned, and it came from the shared team stock." % [unit_name, refund]),
		"confirm_text": "确认出售" if not english else "Sell",
		"cancel_text": "留着" if not english else "Keep",
		"on_result": func(result: String, _rid: String) -> void:
			if result != ConfirmDialog.RESULT_CONFIRMED:
				return
			var slots: Array = GameState.board_slots if where == "board" else GameState.bench_slots
			if index < 0 or index >= slots.size():
				return
			var current: Variant = slots[index]
			if typeof(current) != TYPE_DICTIONARY:
				return
			if str((current as Dictionary).get("id", "")) != unit_id 					or int((current as Dictionary).get("star", 1)) < GameState.MAX_UNIT_STAR:
				return   # 这一格已经不是当初那枚四星了
			if where == "board":
				_sell_board_index(index, true)
			else:
				_sell_bench_index(index, true),
	})

func _first_empty_board_slot() -> int:
	for i in GameState.board_slots.size():
		if GameState.board_slots[i] == null:
			return i
	return -1


# --- 猴子：每回合买的第一个棋子有几率免费多一张 --------------------------------------
# 用户 11-25 定的规则（11-26 改成概率）：
#   * 只看本回合第一笔从商店买棋子（含倒计时到点系统替玩家买的那一笔，PrepScreen._auto_deploy_at_deadline）；
#     第一笔没触发就不补。
#   * 11-26：不是必中。成功率 25% 起，每打完一个 PvP 回合 +25%，最高 100%
#     （PetService.first_buy_copy_rate）。一回合只判一次：没中这回合就没有了，也不提示；
#     中了才提示「猴子复制成功」。中没中见 _pet_copy_roll_ok（联机由服务器掷，本机不掷）。
#   * 复制品 = 一次不扣钱的正常购买：1 星、参与合成、触发购买时的一切效果。
#   * 去向：① 棋盘上能合成 → ② 待命区能合成 → ③ 待命区空位 → ④ 按出售规则直接卖掉
#     （原价 × 0.5，_sell_refund_for_cell）。复制品不会自动上场：待命区满了就卖，哪怕棋盘还有人口空位。
#   * 教学不触发：新玩家打教学时还没有宠物；老玩家从设置里「重新体验教学」时出战宠物还在，屏蔽掉免得打乱教学步骤。
# 服务器账本在同一笔 buy 里做同样的事（EconomyLedger._pet_first_buy_copy）；AI 托管见 BotPlayer._pet_first_buy_copy。
#
# 分两步、中间夹着上报：先 _plan 定去向（只改 first_buy_round，不动棋盘）→ 随 buy 报给服务器 →
# 报这笔购买自己的合成 → 再 _apply 落地。分开是因为 _last_merge_uids 只有一份：
# 购买本身的合成要先报掉，复制品的合成才能写进去；而复制品的合成又必须排在 buy 之后
# （服务器先在那一笔里收下复制品，才认得它的 uid）。
func _plan_pet_first_buy_copy(offer: Dictionary) -> Dictionary:
	if GameState.tutorial_mode or offer.is_empty():
		return {}
	var first := GameState.first_buy_round != GameState.round_index
	GameState.first_buy_round = GameState.round_index
	if not first or not _pet_copy_roll_ok():
		return {}
	var copy := {"id": offer.id, "uid": GameState.mint_piece_uid(), "star": 1, "def": offer.duplicate(true)}
	var board_target := PrepRules.first_merge_target(GameState.board_slots, copy)
	if board_target >= 0:
		return {"cell": copy, "where": "board_merge", "index": board_target}
	var bench_target := PrepRules.first_merge_target(GameState.bench_slots, copy)
	if bench_target >= 0:
		return {"cell": copy, "where": "bench_merge", "index": bench_target}
	var bench_slot := PrepRules.first_empty_bench_slot()
	if bench_slot >= 0:
		return {"cell": copy, "where": "bench", "index": bench_slot}
	return {"cell": copy, "where": "sell", "index": -1, "refund": _sell_refund_for_cell(copy)}


# 这一回合猴子中没中。一回合只有一个结果，问几次都一样；出战宠物不是猴子时恒为 false。
#   * 联机（连着战斗服务器）：服务器按出战名片上的宠物和这一回合的成功率掷好，随 room_state 发下来
#     （GameState.pet_copy_ok_round），本机不掷、也不看本机缓存的出战宠物（刚重开重连时缓存可能还是空的）。
#     能走到「买」说明这一回合的 room_state 已经到了（server_prep_confirmed），结果一定在手上。
#     本机也掷的话，两边各有各的结果，服务器账本和本机棋盘会对不上。
#   * 单机 / 本机当房主：本机掷一次，结果记进 GameState（存档带着），读档不会重掷。
func _pet_copy_roll_ok() -> bool:
	if NetworkService.team_active and not NetworkService.is_host:
		return GameState.pet_copy_ok_round == GameState.round_index
	var pet := PlayerProfile.get_active()
	if not PetService.copies_first_buy(pet):
		return false
	if GameState.pet_copy_roll_round != GameState.round_index:
		GameState.pet_copy_roll_round = GameState.round_index
		if randf() < PetService.first_buy_copy_rate(pet, GameState.round_index, GameState.FINAL_ROUND):
			GameState.pet_copy_ok_round = GameState.round_index
	return GameState.pet_copy_ok_round == GameState.round_index


func _apply_pet_first_buy_copy(plan: Dictionary) -> void:
	if plan.is_empty():
		return
	var copy: Dictionary = plan.cell
	var index := int(plan.get("index", -1))
	var where := str(plan.get("where", ""))
	var unit_name := DataRegistry.unit_display_name(copy.get("def", {}), LocaleManager.get_locale() == "en")
	if where == "board_merge" or where == "bench_merge":
		var slots: Array = GameState.board_slots if where == "board_merge" else GameState.bench_slots
		var target: Variant = slots[index] if index >= 0 and index < slots.size() else null
		var merged := false
		if typeof(target) == TYPE_DICTIONARY:
			merged = _merge_copies_into_cell(target, copy,
				[index] if where == "board_merge" else [], [index] if where == "bench_merge" else [])
		if merged:
			_shadow_report_merge()
			show_message(tr("pet_monkey_copy_toast"))
			return
		# 走不到：去向是同一帧里刚算的。真走到了就退回待命区空位，别让复制品凭空消失
		# （服务器那边已经按「留下」记了这一枚）。
		where = "bench"
		index = PrepRules.first_empty_bench_slot()
	if where == "bench" and index >= 0 and GameState.bench_slots[index] == null:
		GameState.bench_slots[index] = copy
		show_message(tr("pet_monkey_copy_toast"))
		return
	var refund := int(plan.get("refund", _sell_refund_for_cell(copy)))
	GameState.gold += refund
	GameState.prep_income_total += maxi(0, refund)
	show_message(tr("pet_monkey_copy_sold_toast") % [unit_name, refund])


# 上一次成功合成参与的 uid，供影子记账把同一笔合成也报给服务端账本
# （EconomyLedger._merge 按 uid 收，keeper 留 target 那一枚）。
var _last_merge_uids: Array = []
var _last_merge_keeper_uid := ""

func _merge_copies_into_cell(target: Dictionary, incoming: Dictionary, excluded_board: Array = [], excluded_bench: Array = []) -> bool:
	if not PrepRules.can_merge_cells(target, incoming):
		return false
	# 升星表现要「被吃掉的那几枚化成光点飞向保留的那枚」，而那几枚马上就会被从 slots
	# 里抹掉（_take_extra_merge_piece 当场置 null）—— 所以起点坐标必须**现在**就记下。
	var positions := prep_slot_positions_by_uid()
	var id := str(target.get("id", ""))
	var star := int(target.get("star", 1))
	# target + incoming already provide 2 copies. 1-star fuses from those 2 alone;
	# 2-star needs one more copy pulled from the board or bench.
	var extra := {}
	if GameState.copies_to_upgrade(star) > 2:
		extra = _take_extra_merge_piece(id, star, excluded_board, excluded_bench)
		if extra.is_empty():
			return false
	# 成长先继承（老虎取最高层数、人王取成长最多的那份），再升星、再记这一次的老虎 +1。
	UnitGrowth.inherit_on_merge(target, [incoming, extra])
	target.star = star + 1
	GameState.record_tiger_starup()
	_last_merge_keeper_uid = str(target.get("uid", ""))
	_last_merge_uids = [_last_merge_keeper_uid, str(incoming.get("uid", ""))]
	if not extra.is_empty():
		_last_merge_uids.append(str(extra.get("uid", "")))
	_queue_star_upgrade_from_merge(positions, star + 1)
	return true


# 把这一笔合成交给升星表现。_last_merge_uids 的第一个是 keeper，其余是被吃掉的那几枚
# （两个合成函数都按这个约定填），所以光点起点就是「除 keeper 之外」那些 uid 的坐标。
func _queue_star_upgrade_from_merge(positions: Dictionary, new_star: int) -> void:
	var from: Array = []
	for uid in _last_merge_uids:
		if str(uid) == _last_merge_keeper_uid:
			continue
		if positions.has(str(uid)):
			from.append(positions[str(uid)])
	queue_star_upgrade(_last_merge_keeper_uid, new_star, from)

func _take_extra_merge_piece(id: String, star: int, excluded_board: Array, excluded_bench: Array) -> Dictionary:
	for i in GameState.board_slots.size():
		if i in excluded_board:
			continue
		var cell = GameState.board_slots[i]
		if PrepRules.is_merge_piece(cell, id, star):
			var taken: Dictionary = cell
			GameState.board_slots[i] = null
			return taken
	for i in GameState.bench_slots.size():
		if i in excluded_bench:
			continue
		var cell = GameState.bench_slots[i]
		if PrepRules.is_merge_piece(cell, id, star):
			var taken: Dictionary = cell
			GameState.bench_slots[i] = null
			return taken
	return {}

# TFT-style auto combine: any 3 copies of the same id+star across the board AND
# the bench fuse into one of the next star, cascading (9 copies -> a 3★). Runs
# after every board/bench change so the standby area levels up too.
func _auto_combine_all() -> void:
	var guard := 0
	while guard < 60 and _auto_combine_pass():
		guard += 1

func _auto_combine_pass() -> bool:
	# 上界是**合成**上限，不是星级上限。写成 MAX_UNIT_STAR 时这个循环会包含 star=3，
	# 而 copies_to_upgrade(3) 落到 STAR_UPGRADE_COPIES.get(star, 3) 的默认值 3 ——
	# 于是三个三星在这里自动融成四星，不看 element、不看队伍仓库、也不走
	# GameState.four_star_check()，整个升级石经济被绕过。而本函数是 _refresh_all()
	# 的第一步，玩家连点都不用点。四星只能靠升级石（GameConstants.gd 顶部有说明）。
	#
	# 这是客户端的**第三份**合成实现（另外两份：PrepRules.can_merge_cells 手动合成、
	# EconomyLedger._merge 服务端）。三份都读同一个常量，但各自遍历、各自写 star，
	# 所以改上限时三处都要看。守它的是 tools/merge_rule_parity_check.gd 的
	# _case_auto_combine_caps_at_merge_star / _case_auto_combine_still_cascades。
	for star in range(1, GameState.MAX_MERGE_STAR):
		var groups: Dictionary = {}   # id -> Array of [location, index]
		_gather_star_pieces(GameState.board_slots, "board", star, groups)
		_gather_star_pieces(GameState.bench_slots, "bench", star, groups)
		for id in groups:
			if (groups[id] as Array).size() >= GameState.copies_to_upgrade(star):
				_combine_copies_auto(star, groups[id])
				return true
	return false

func _gather_star_pieces(slots: Array, location: String, star: int, groups: Dictionary) -> void:
	for i in slots.size():
		var c = slots[i]
		if typeof(c) != TYPE_DICTIONARY:
			continue
		if int(c.get("star", 1)) != star:
			continue
		var id := str(c.get("id", ""))
		if id.is_empty():
			continue
		if not groups.has(id):
			groups[id] = []
		groups[id].append([location, i])

func _combine_copies_auto(star: int, locs: Array) -> void:
	# 同 _merge_copies_into_cell：被吃掉那几枚的坐标必须在抹掉之前记下来。
	var positions := prep_slot_positions_by_uid()
	# Consume exactly the copies this star needs to fuse (2 for 1-star, 3 for 2-star).
	var fuse: Array = locs.slice(0, GameState.copies_to_upgrade(star))
	# Keeper: prefer a board cell so the upgraded unit stays on the board.
	var keeper_loc: Array = fuse[0]
	for loc in fuse:
		if str(loc[0]) == "board":
			keeper_loc = loc
			break
	var cells: Array = []
	for loc in fuse:
		var arr: Array = GameState.board_slots if str(loc[0]) == "board" else GameState.bench_slots
		cells.append(arr[int(loc[1])])
	var keeper_arr: Array = GameState.board_slots if str(keeper_loc[0]) == "board" else GameState.bench_slots
	var keeper: Dictionary = keeper_arr[int(keeper_loc[1])]
	UnitGrowth.inherit_on_merge(keeper, cells)
	keeper.star = star + 1
	GameState.record_tiger_starup()
	# 自动合成也是一次合成，和手动合成一样报给服务器账本（_shadow_report_merge）。
	# 10-07 之前这条路不报：最常见的「买进空格 → 自动合成」服务器一次都没看见 ——
	# 账本里那几枚一星永远合不上，服务器数的升星次数也不涨，而战斗里每枚棋子的老虎层数
	# 是按这个次数截的（NetworkService._room_clamp_growth），老虎在实战里就一直是 0。
	_last_merge_keeper_uid = str(keeper.get("uid", ""))
	_last_merge_uids = []
	for c in cells:
		if typeof(c) == TYPE_DICTIONARY:
			_last_merge_uids.append(str((c as Dictionary).get("uid", "")))
	_queue_star_upgrade_from_merge(positions, star + 1)
	for loc in fuse:
		if str(loc[0]) == str(keeper_loc[0]) and int(loc[1]) == int(keeper_loc[1]):
			continue
		var arr: Array = GameState.board_slots if str(loc[0]) == "board" else GameState.bench_slots
		arr[int(loc[1])] = null
	_shadow_report_merge()

# 出售退款 = 棋子自身售价 x 星级 x 0.5。
#
# 这里原本读的是 `cell.def.cost` —— **打折前的定价表原值**，不是玩家看到的售价。
# 小灵的 cost 是 10、shop_cost_multiplier 是 0.5，商店卖 5；
# 而退款算 floor(10 x 1 x 0.5) = 5 —— 那个 x0.5 正好把乘数抵消掉，变成全额退款。
# 带上折扣宝物买入（x0.8 / x0.6）就直接变成净赚，合成 2 星后翻倍。
# 全表只有小灵带这个字段，所以改这一行只有小灵的退款会变（1星 5->2、2星 10->5、
# 3星 15->7），其余 31 个棋子的三个星级一个数字都不动。
#
# 用 EconomyLedger.base_unit_cost() 而不是在这里再抄一遍乘数逻辑 ——
# 「同一套算钱逻辑存两份」正是这个洞的成因。
#
# 注意：这里**不含**玩家身上的折扣宝物，所以退款率会高于名义的 50%
# （最高一组 83%：clearance 下花 12 退 10）。那仍然是亏本卖出、刷不出钱。
# 要让退款严格等于「实付的一半」需要给棋子记 cost_basis，
# 属于 docs/P1经济账本RFC.md 第 4.1 节那个待拍板的数值改动，与本次堵洞分开。
func _sell_refund_for_cell(cell: Dictionary) -> int:
	var def: Dictionary = cell.get("def", {})
	var price := EconomyLedger.base_unit_cost(def)
	# 倍率表也放在 EconomyLedger —— 1~3 星与旧公式 `售价 × 星级 × 0.5` 逐字等价，
	# 4 星不能照那个公式外推（见那边的说明）。
	return EconomyLedger.star_sell_refund(price, int(cell.get("star", 1)))

# --- 影子记账（P1 账本 L2）------------------------------------------------------
# 备战期的金币仍由客户端自己算（authoritative 还没翻），但每一笔都同时报给服务端
# 账本，让它把账记起来。服务端 _shadow_audit_economy 会在棋盘提交时把两边的余额
# 对一遍 —— **影子期零差异是翻 authoritative 开关的唯一依据**
# （见 NetworkService 里那条注释与 docs/P1经济账本RFC.md）。
#
# 拒绝在这里是**正常**的：账本刚上线时 roster 是空的，卖掉一枚开关之前买的棋子
# 必然 unknown_uid。这些都进影子日志，不影响玩家 —— 本地那一笔已经生效了。
func _shadow_report(action: String, payload: Dictionary) -> void:
	if GameState.tutorial_mode:
		return
	if not (NetworkService.team_active and not NetworkService.is_host):
		return
	NetworkService.request_economy(action, payload)


func _shadow_report_buy(shop_index: int, cell: Dictionary, copy_plan: Dictionary = {}) -> void:
	var payload := {
		"shop_index": shop_index,
		"offer_id": GameState.shop_offer_id,
		"uid": str(cell.get("uid", "")),
	}
	_add_pet_copy_to_buy(payload, copy_plan)
	_shadow_report("buy", payload)


# 猴子的复制品随这一笔 buy 一起报（EconomyLedger._pet_first_buy_copy 在同一笔里处理）。
# 只报 uid 和「留下 / 卖掉」，资格和金额服务器自己算。倒计时自动上阵那一笔（PrepScreen）也走这里。
func _add_pet_copy_to_buy(payload: Dictionary, copy_plan: Dictionary) -> void:
	if copy_plan.is_empty():
		return
	payload["pet_copy"] = {
		"uid": str((copy_plan.get("cell", {}) as Dictionary).get("uid", "")),
		"sold": str(copy_plan.get("where", "")) == "sell",
	}


func _shadow_report_merge() -> void:
	if _last_merge_uids.is_empty():
		return
	_shadow_report("merge", {
		"uids": _last_merge_uids.duplicate(),
		"keeper_uid": _last_merge_keeper_uid,
	})
	_last_merge_uids = []
	_last_merge_keeper_uid = ""


func _on_refresh_shop() -> void:
	# 9.13 #3：教学是纯本地流程，不存在「等别人」这回事。上一场对局的残留会话
	# （team_active 还在、阶段停在 battle/result）不应把教学卡成等待状态。
	if not GameState.tutorial_mode and NetworkService.team_active and not NetworkService.is_host and not NetworkService.server_prep_confirmed(GameState.round_index):
		show_message(tr("battle_waiting_others"))
		return
	if not GameState.tutorial_mode and NetworkService.team_active and not NetworkService.is_host and not NetworkService.server_shop.is_empty():
		NetworkService.request_shop_refresh()
		return
	# 9.25 教程优化第 3 条：教学里刷新无限次 + 永久免费。口径只能取一处
	# （TutorialMode.shop_refresh_all_free），别在这里再抄一遍 TutorialMode/
	# TreasureService 的组合条件 —— ShopPanel.refresh 是同一个判定的另一半。
	var all_free := TutorialMode.shop_refresh_all_free()
	var cost := EconomyService.shop_refresh_cost(GameState.shop_refresh_uses_this_round, all_free)
	if GameState.gold < cost:
		show_message(tr("ui_not_enough_gold"))
		return
	# 9.13 #1：影子上报必须带上 gold，而且要在**扣费之前**报。
	# 服务端账本自己会按 cost 扣一次（EconomyLedger._shop_refresh），报扣费后的余额
	# 会少扣一笔；不带 gold 则会被 _room_apply_economy 判 gold_desync。
	# 口径与 NetworkService.request_shop_refresh() 完全一致（那里发的也是扣费前的
	# GameState.gold，扣费由回执处理）。
	_shadow_report("shop_refresh", {"gold": GameState.gold})
	GameState.spend_gold(cost)
	GameState.shop_refresh_uses_this_round += 1
	# 服务端摇好的新一轮商店随回执/下一份 room_state 回来，
	# _roll_shop() 里的 _adopt_server_shop() 负责采用它。
	_roll_shop()
	# 9.17：扣了钱、摇了牌才算刷新成功。上面两条早退（等队友 / 客机发意图）
	# 都不该响。**落点不能放进 _roll_shop()** —— 进备战页自动摇
	# （PrepScreen）、掉线重连补摇（Main）、客机采纳服务端商店（_adopt_server_shop）
	# 三条都会走它。客机那条玩家主动刷新在
	# PrepUI._on_carrot_economy_receipt 的 shop_refresh 分支里。
	SfxService.play(SfxService.CUE_SHOP_REFRESH)
	_shop.selected = -1
	SaveManager.save_run()
	_refresh_all()

func _roll_shop() -> void:
	if GameState.tutorial_mode:
		TutorialMode.call("_apply_shop", TutorialMode.tutorial_shop_ids())
		return
	# 联机客机：商店由服务端摇（每回合随 room_state 下发）。
	# 以前这里无条件本机另摇一份，两边的 offer_id 对不上，买入意图必然被
	# EconomyLedger._buy 判 stale_offer —— 账本因此永远记不成账。
	if _adopt_server_shop():
		return
	_roll_local_shop()


# 本机摇一份商店（单机 / 房主那条路，也是皮肤预览用的）。
func _roll_local_shop() -> void:
	# 只从这一局定下的出战种族里摇。必须先过滤再交给 pick_offer（RacePick.shop_pool 的注释）。
	var units: Array = RacePick.shop_pool(
		DataRegistry.get_table("race_units").get("units", []), GameState.run_races)
	if units.is_empty():
		return
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	for i in GameState.SHOP_UNIT_SLOTS:
		GameState.shop_offers[i] = ShopRoll.pick_offer(
			units, GameState.round_index, rng.randf(), rng.randf(), GameState.FINAL_ROUND)
		GameState.shop_sold[i] = false


# 皮肤预览（skin_preview_id，见 PrepScreen._ready_spectator）里点刷新：刷新特效演完那一刻换一批演示商品。
# 🔴 只在本机摇：不扣钱、不看 / 不发服务端、不写存档 —— 这时 GameState 装的是预览宿主摆的演示数据。
func _preview_reroll_shop() -> void:
	_roll_local_shop()
	SfxService.play(SfxService.CUE_SHOP_REFRESH)
	_shop.selected = -1
	_refresh_all()

# 采用服务端下发的这一轮商店。成功返回 true。
# 只对「联机且不是房主」生效：单机与本机房主没有服务端账本，仍走本机摇。
func _adopt_server_shop() -> bool:
	if not (NetworkService.team_active and not NetworkService.is_host):
		return false
	var shop: Dictionary = NetworkService.server_shop
	var offers: Variant = shop.get("offers", [])
	var offer_id := str(shop.get("offer_id", ""))
	if offer_id.is_empty() or typeof(offers) != TYPE_ARRAY or (offers as Array).is_empty():
		return false
	var sold: Variant = shop.get("sold", [])
	for i in GameState.SHOP_UNIT_SLOTS:
		var offer: Dictionary = ((offers as Array)[i] as Dictionary).duplicate(true) \
			if i < (offers as Array).size() and typeof((offers as Array)[i]) == TYPE_DICTIONARY else {}
		# The dedicated server can briefly be one content revision behind the client.
		# Its unit id/cost/stats remain authoritative, but names are local presentation
		# data. Overlay only those two fields so an old "Shadow Mage" can never enter
		# the shop, purchased piece or save while preserving skill/star4 exactly.
		DataRegistry.canonicalize_unit_display_names(offer)
		GameState.shop_offers[i] = offer
		GameState.shop_sold[i] = bool((sold as Array)[i]) 			if typeof(sold) == TYPE_ARRAY and i < (sold as Array).size() else false
	GameState.shop_offer_id = offer_id
	return true


# 档位曲线本体已移到 ShopRoll —— 服务端的 _server_roll_shop_offers() 要用同一份。
# 之前服务端是全表均匀随机，第一回合就能刷出三档单位（设计上应为 0%），
# 而影子比对只对金币，抓不到这个差异。详见 ShopRoll.gd 顶部说明。
func _roll_shop_tier(rng: RandomNumberGenerator) -> int:
	return ShopRoll.tier_for_roll(GameState.round_index, rng.randf(), GameState.FINAL_ROUND)

# 定价改为委托服务端的权威实现 EconomyLedger.unit_cost()。
#
# 抽这一步的起因：这里原本有一份与 EconomyLedger.unit_cost() **逐行相同**的公式
# （基础价 → shop_cost_multiplier → link_clearance_sale ×0.4 / money_discount ×0.7，
#  两者互斥、不叠加，每步都 maxi(1, ceil(...))）。同一套算钱逻辑存两份，
# 改一处忘另一处 = 客户端显示一个价、服务端扣另一个价，而且不会有任何报错。
# 服务端那份是权威裁决方，所以以它为准。
func _shop_unit_cost(unit_def: Dictionary) -> int:
	return EconomyLedger.unit_cost(unit_def, GameState.owned_treasures, GameState.team_clearance_sale_active)


# ─── 详情弹窗（原 PrepDetails.gd，D2 步骤 6′ 并入本层）──────────────────────
#
# PrepDetails 曾经是 769 行的一整层，五个面板抽走之后只剩下这 6 个函数：
# 三个「点某个格子/卡片 -> 弹详情」和三个文案格式化。
# 其余全是转发给 UnitDetailFormat / PrepPowerFormat / PrepPowerEstimate 的薄包装，
# 面板抽走后**没有任何调用点**（连同 PrepShared 里配对的抽象桩共 28 个），已删除。
#
# 一层只剩 6 个函数就不该继续占一层继承 —— 继承链 7 层减到 6 层。

func _set_stats_group(group: String) -> void:
	_stats._stats_group = group
	_stats._refresh_popup()
# ─── unit detail popup ────────────────────────────────────────────────────────

# 11.11：长按商店卡也是显示那张属性卡（= 选中它），不再弹旧的文字框。
func _show_shop_detail(index: int) -> void:
	if index < 0 or index >= GameState.shop_offers.size():
		return
	if _shop.selected != index:
		_shop._on_card_selected(index)
	else:
		_sync_shop_detail_card()

func _show_board_detail(index: int) -> void:
	var cell = GameState.board_slots[index]
	if cell != null:
		_overlay.show_unit(cell, _commit_four_star_uid)

func _show_bench_detail(index: int) -> void:
	if index < 0 or index >= GameState.bench_slots.size():
		return
	var cell = GameState.bench_slots[index]
	if cell != null:
		_overlay.show_unit(cell, _commit_four_star_uid)
func _show_linkage_detail(link_id: String) -> void:
	var links: Array = DataRegistry.get_table("treasures").get("linkages", [])
	var link: Dictionary = {}
	for l in links:
		if str((l as Dictionary).get("id", "")) == link_id:
			link = l
			break
	if link.is_empty():
		return
	var names: Array[String] = []
	for req in link.get("requires", []):
		names.append(PrepWidgets.localized_name(TreasureService.treasure_by_id(str(req))))
	# 标题走与 _show_set_detail / _bonus_title 同一口径：英文取 name_en、中文取 name。
	# 原来直接用 TREASURE_LINKAGE_LOGOS —— 那是**贴图名**（恒为中文），
	# 英文界面下标题就会冒中文（玩家截图：面板标题「凤凰涅槃」而正文已是英文）。
	var entry := CodexService.link_text(link_id)
	var title := str(entry.get("name_en", "")) if PrepWidgets.is_en() else str(entry.get("name", ""))
	if title.is_empty():
		title = str(TREASURE_LINKAGE_LOGOS.get(link_id, link_id))
	var lines: Array[String] = [title]
	if PrepWidgets.is_en():
		lines.append("Treasures: %s" % " + ".join(names))
		lines.append("Effect: %s" % _treasure.link_effect_text(link_id))
	else:
		lines.append("宝藏：%s" % " + ".join(names))
		lines.append("联动效果：%s" % _treasure.link_effect_text(link_id))
	_overlay.show_text("\n".join(lines))
