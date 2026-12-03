extends Node

# 赛季通行证客户端（docs/赛季通行证设计.md）：通行证页、主菜单入口。
#
# 服务端的规则（只领一次、挂机不给经验、付费轨不放棋子）在 backend/tests/test_season_pass.py。
# 这里钉客户端这一侧**不报错的**失败：
#
#   1. 页面照着服务器的状态画：能领的格子才有「领取」，领过的写「已领取」，VIP 轨没 VIP 时锁着
#   2. 「开通 VIP」第 1 步灰着、点了能说清为什么；已经是 VIP 就不显示
#   3. 这季没有通行证时页面说清楚，不画空轨道
#   4. 没登录时拉不到，不会假装有通行证；主菜单入口默认藏着
#   5. 主菜单入口、Main 路由真的接上了；表情奖励能找到图
#   6. 任务页（第 2 步）：照着服务器画进度；「换一个」只在服务器说能换时出现；做完的写「已完成」；
#      拉不到时提示、不假装有任务；回主菜单的完成提示文字对
#   7. 皮肤（ui/theme/PassSkin.gd）：第 1 季海底、没配的季羊皮纸；季变了整页重搭、不留两套；
#      羊皮纸那套在 1600×720 上两排格子也都在屏幕里；OrnateStyleBox 分段算得对
#
# 全程不联网：没登录时 AccountManager 在本机直接判 401。
#
# 运行：
#   Godot_v4.7-stable_win64_console.exe --headless --path . tools/season_pass_check.tscn

const CheckHarness := preload("res://tools/CheckHarness.gd")
const ScreenScript := preload("res://scenes/menu/SeasonPassScreen.gd")
const StickerCatalog := preload("res://scripts/multiplayer/StickerCatalog.gd")
const SeasonTaskNews := preload("res://scripts/account/SeasonTaskNews.gd")
const PassSkin := preload("res://ui/theme/PassSkin.gd")
const Ornate := preload("res://ui/theme/OrnateStyleBox.gd")
const MenuScript := preload("res://scenes/menu/MainMenu.gd")

const CHECK_NAME := "season_pass"

var _h: CheckHarness
var _saved_login := {}


func _ready() -> void:
	_h = CheckHarness.new(CHECK_NAME)
	_force_logged_out()

	await _case_free_player_track()
	await _case_vip_player_track()
	await _case_inactive_season()
	await _case_logged_out_load_shows_error()
	await _case_tasks_tab()
	await _case_tasks_inactive()
	await _case_tasks_logged_out()
	_case_task_texts()
	await _case_vip_for_sale_opens_the_pass_store()
	await _case_sale_closed_reason()
	_case_pass_outcome_texts()
	await _case_buy_levels()
	await _case_buy_levels_typed()
	await _case_buy_levels_hold()
	await _case_buy_levels_full()
	await _case_track_fits_short_screen()
	await _case_skins()
	await _case_menu_entry_skin()
	_case_ornate_lengths()
	_case_captions()
	_case_sticker_lookup()
	_case_real_item_icons()
	_case_wiring_sources()

	_restore_login()
	_h.finish(get_tree())


# --- 小工具 -------------------------------------------------------------------

func _force_logged_out() -> void:
	_saved_login = {
		"token": AccountManager._access_token,
		"expires": AccountManager._token_expires_at,
		"state": AccountManager.state,
	}
	AccountManager._access_token = ""
	AccountManager._token_expires_at = 0.0


func _restore_login() -> void:
	AccountManager._access_token = str(_saved_login.get("token", ""))
	AccountManager._token_expires_at = float(_saved_login.get("expires", 0.0))
	AccountManager.state = int(_saved_login.get("state", AccountManager.State.IDLE))


# 和 GET /v1/me/season-pass 同形状的一份假状态：5 级，第 3 级，免费轨领过第 1 级。
func _state(tier: int, overrides: Dictionary = {}) -> Dictionary:
	var out := {
		"active": true, "season": 1, "title_zh": "", "title_en": "",
		"max_level": 5, "xp_per_level": 100, "deluxe_bonus_levels": 2,
		"xp": 250, "level": 3, "level_progress": 50, "tier": tier,
		"ends_in_sec": 3 * 86400 + 7200, "vip_for_sale": false,
		"levels": [
			{"level": 1, "free": [{"type": "coin", "amount": 10}], "vip": [{"type": "diamond", "amount": 5}]},
			{"level": 2, "free": [{"type": "coin", "amount": 20}], "vip": []},
			{"level": 3, "free": [], "vip": [{"type": "item", "item_id": "sticker_002", "kind": "sticker",
				"name": "赞", "name_en": "Thumbs up"}]},
			{"level": 5, "free": [{"type": "trial", "target": "dark", "days": 1, "kind": "race",
				"name": "暗族", "name_en": "Dark"}], "vip": [{"type": "diamond", "amount": 7}]},
		],
		"claimed": {"free": [1], "vip": []},
		"claimable": 1 if tier == 0 else 3,
		"overflow": {"rewards": [{"type": "coin", "amount": 50}], "earned": 0, "claimed": 0, "available": 0},
	}
	out.merge(overrides, true)
	return out


# 和 GET /v1/me/season-pass/tasks 同形状的一份假任务：每日 3 个（第 0 个能换、第 1 个做完了、
# 第 2 个开始做了不能换）、每周 2 个、赛季 1 个。
func _tasks() -> Dictionary:
	return {
		"active": true, "season": 1, "ends_in_sec": 20 * 86400,
		"daily": {"resets_in_sec": 6 * 3600 + 120, "rerolls_left": 1, "tasks": [
			{"slot": 0, "id": "d_play_2", "metric": "matches", "text_zh": "完成 2 局对局", "text_en": "Play 2 matches",
				"target": 2, "progress": 0, "xp": 70, "done": false, "can_reroll": true},
			{"slot": 1, "id": "d_win_1", "metric": "wins", "text_zh": "赢 1 局", "text_en": "Win 1 match",
				"target": 1, "progress": 1, "xp": 80, "done": true, "can_reroll": false},
			{"slot": 2, "id": "d_treasure_4", "metric": "treasures", "text_zh": "累计获得 4 件宝藏",
				"text_en": "Collect 4 treasures", "target": 4, "progress": 1, "xp": 70, "done": false,
				"can_reroll": false},
		]},
		"weekly": {"resets_in_sec": 5 * 86400, "tasks": [
			{"slot": 0, "id": "w_play_10", "metric": "matches", "text_zh": "完成 10 局对局", "text_en": "Play 10 matches",
				"target": 10, "progress": 4, "xp": 200, "done": false, "can_reroll": false},
			{"slot": 1, "id": "w_win_5", "metric": "wins", "text_zh": "赢 5 局", "text_en": "Win 5 matches",
				"target": 5, "progress": 5, "xp": 250, "done": true, "can_reroll": false},
		]},
		"seasonal": {"tasks": [
			{"slot": 0, "id": "s_play_50", "metric": "matches", "text_zh": "本赛季完成 50 局对局",
				"text_en": "Play 50 matches this season", "target": 50, "progress": 12, "xp": 500, "done": false,
				"can_reroll": false},
		]},
	}


func _open(fixture: Dictionary) -> ScreenScript:
	var packed := load("res://scenes/menu/SeasonPassScreen.tscn") as PackedScene
	if not _h.expect(packed != null, "screen_load_failed", "SeasonPassScreen.tscn 加载不出来"):
		return null
	var screen := packed.instantiate() as ScreenScript
	if not _h.expect(screen != null, "screen_instantiate_failed", "SeasonPassScreen 实例化失败（脚本编译不过？）"):
		return null
	if not fixture.is_empty():
		screen.set_meta("ui_capture_fixture", fixture)
	add_child(screen)
	return screen


func _settle(frames: int = 2) -> void:
	for _i in frames:
		await get_tree().process_frame


func _cell(screen: Node, track: String, level: int) -> Node:
	return screen.find_child("%s_%d" % [track.capitalize(), level], true, false)


func _has_claim_button(cell: Node) -> bool:
	if cell == null:
		return false
	var button := cell.find_child("Claim", true, false) as Button
	return button != null and button.visible and not button.disabled


func _has_label(cell: Node, node_name: String) -> bool:
	return cell != null and cell.find_child(node_name, true, false) != null


# --- 1. 免费玩家 ------------------------------------------------------------------

func _case_free_player_track() -> void:
	var screen := _open(_state(0))
	if screen == null:
		return
	await _settle()
	_h.expect(_has_label(_cell(screen, "free", 1), "Claimed") and not _has_claim_button(_cell(screen, "free", 1)),
		"free_claimed_cell", "免费轨第 1 级领过了，应写「已领取」、没有领取键")
	_h.expect(_has_claim_button(_cell(screen, "free", 2)), "free_claimable_cell",
		"免费轨第 2 级已到、没领，应有领取键")
	_h.expect(_has_label(_cell(screen, "vip", 1), "Locked") and not _has_claim_button(_cell(screen, "vip", 1)),
		"vip_locked_without_vip", "没 VIP 时 VIP 轨应锁着（写「开通 VIP 可领」），不能有领取键")
	_h.expect(_has_label(_cell(screen, "free", 5), "Locked"), "future_level_locked",
		"第 5 级还没到，应写「Lv 5 解锁」")
	var vip_button := screen.find_child("BuyVip", true, false) as Button
	_h.expect(vip_button != null and vip_button.visible and vip_button.disabled
		and not _disabled_reason(vip_button).is_empty(), "vip_button_greyed_with_reason",
		"第 1 步 VIP 不卖：「开通 VIP」要显示、灰着、点了能说出原因")
	var tier_label := screen.find_child("Tier", true, false) as Label
	_h.expect(tier_label != null and not tier_label.visible, "free_tier_not_shown",
		"免费玩家不写「免费版」，右边只写剩余时间（2026-12-01 用户定）")
	var xp_label := screen.find_child("Xp", true, false) as Label
	_h.expect(xp_label != null and xp_label.get_parent() != null and xp_label.get_parent().name == "XpBar"
		and xp_label.text.contains("50 / 100"), "xp_text_inside_bar",
		"经验数字写在经验条正中（不另占一行）：%s" % (xp_label.text if xp_label else "<无>"))
	var claim_all := screen.find_child("ClaimAll", true, false) as Button
	_h.expect(claim_all != null and not claim_all.disabled, "claim_all_enabled",
		"有能领的格子时「一键领取」要能点")
	screen.queue_free()
	await _settle()


func _disabled_reason(button: Button) -> String:
	return preload("res://ui/components/GloryDisabledReason.gd").reason_for(button)


# --- 2. VIP 玩家 ------------------------------------------------------------------

func _case_vip_player_track() -> void:
	var screen := _open(_state(1))
	if screen == null:
		return
	await _settle()
	_h.expect(_has_claim_button(_cell(screen, "vip", 1)) and _has_claim_button(_cell(screen, "vip", 3)),
		"vip_cells_claimable", "VIP 玩家已到等级的 VIP 格（含晚买之前的）都要能领")
	_h.expect(_has_label(_cell(screen, "vip", 2), "None"), "empty_cell_dash",
		"那一级没有 VIP 奖励时画「—」，不要画领取键")
	var vip_button := screen.find_child("BuyVip", true, false) as Button
	_h.expect(vip_button != null and vip_button.visible and vip_button.text in ["升级豪华", "Upgrade"],
		"vip_button_becomes_upgrade", "已经是 VIP：按钮改成「升级豪华」（第 3 步）")
	var time := screen.find_child("Time", true, false) as Label
	_h.expect(time != null and time.text.begins_with("VIP · "), "tier_label",
		"VIP 玩家在剩余时间前面写档位、同一行：%s" % (time.text if time else "<无>"))
	screen.queue_free()
	await _settle()
	var deluxe := _open(_state(2))
	await _settle()
	var deluxe_button := deluxe.find_child("BuyVip", true, false) as Button
	_h.expect(deluxe_button != null and not deluxe_button.visible, "vip_button_hidden_for_deluxe",
		"已经是豪华就不显示购买按钮")
	deluxe.queue_free()
	await _settle()


# --- 7. 真钱开通（第 3 步）------------------------------------------------------------

func _case_vip_for_sale_opens_the_pass_store() -> void:
	var screen := _open(_state(0, {"vip_for_sale": true, "vip_sale": "open"}))
	screen.set_meta("ui_capture_pass_products", [])
	await _settle()
	var vip_button := screen.find_child("BuyVip", true, false) as Button
	_h.expect(vip_button != null and vip_button.visible and not vip_button.disabled, "vip_button_enabled_when_for_sale",
		"服务器说在卖（vip_for_sale）时「开通 VIP」要能点")
	vip_button.pressed.emit()
	await _settle(3)
	var store := screen.pass_store()
	_h.expect(store != null and bool(store.call("is_pass_mode")), "pass_store_opened",
		"点「开通 VIP」要打开钻石宝库的通行证模式")
	if store != null:
		_h.expect(store.find_child("Pass_vip", true, false) != null and store.find_child("Pass_deluxe", true, false) != null,
			"pass_store_cards", "购买窗口要列出 VIP、豪华两张卡")
		store.queue_free()
	screen.queue_free()
	await _settle()


func _case_sale_closed_reason() -> void:
	var screen := _open(_state(0, {"vip_for_sale": false, "vip_sale": "closed"}))
	await _settle()
	var vip_button := screen.find_child("BuyVip", true, false) as Button
	var reason := _disabled_reason(vip_button) if vip_button != null else ""
	_h.expect(vip_button != null and vip_button.disabled and (reason.contains("两天") or reason.contains("two days")),
		"sale_closed_reason", "赛季最后两天停卖时要说清楚，不能说「即将开放」：%s" % reason)
	screen.queue_free()
	await _settle()


func _case_pass_outcome_texts() -> void:
	var DiamondStore := preload("res://scenes/menu/DiamondStoreDialog.gd")
	var vip: Dictionary = DiamondStore.outcome_of(200, {"status": "credited", "pass_order": true, "pass_tier": 1}, "", false)
	_h.expect(vip["kind"] == "credited" and str(vip["text"]).contains("VIP"), "pass_outcome_unlocked",
		"开通成功要说开了什么：%s" % vip["text"])
	var deluxe: Dictionary = DiamondStore.outcome_of(200, {"status": "credited", "pass_order": true, "pass_tier": 2},
		"", false)
	_h.expect(str(deluxe["text"]).contains("豪华"), "pass_outcome_deluxe", "豪华：%s" % deluxe["text"])
	var converted: Dictionary = DiamondStore.outcome_of(200, {"status": "credited", "pass_order": true, "pass_tier": 0,
		"credited": 420}, "", false)
	_h.expect(str(converted["text"]).contains("420"), "pass_outcome_converted",
		"没开成改给钻石时要说给了多少：%s" % converted["text"])
	var waiting: Dictionary = DiamondStore.outcome_of(0, {}, "", false, true)
	_h.expect(waiting["kind"] == "processing" and str(waiting["text"]).contains("通行证"), "pass_outcome_processing",
		"通行证的「处理中」不能说钻石会到账：%s" % waiting["text"])


# --- 8. 钻石买等级（第 4 步）----------------------------------------------------------

func _case_buy_levels() -> void:
	var screen := _open(_state(0, {"levels_bought": 2, "level_buy": {"price": 25, "cap": 50, "left": 3}}))
	await _settle()
	var button := screen.find_child("BuyLevels", true, false) as Button
	_h.expect(button != null and not button.disabled, "buy_levels_enabled", "还能买时「买等级」要能点")
	button.pressed.emit()
	await _settle()
	var panel := screen.buy_panel()
	_h.expect(panel != null, "buy_levels_panel", "点「买等级」要弹出选几级的小窗")
	if panel == null:
		screen.queue_free()
		await _settle()
		return
	var cost := panel.find_child("Cost", true, false) as Label
	_h.expect(screen.buy_count() == 1 and cost != null and cost.text.contains("25"), "buy_levels_default",
		"默认买 1 级、写明花多少钻：%s" % (cost.text if cost else "<无>"))
	for _i in 5:
		(panel.find_child("Plus", true, false) as Button).pressed.emit()
	var plus := panel.find_child("Plus", true, false) as Button
	_h.expect(screen.buy_count() == 3 and plus.disabled and cost.text.contains("75"), "buy_levels_clamped",
		"最多只能选到服务器给的 left（3 级），「+」要灰掉：选了 %d 级，%s" % [screen.buy_count(), cost.text])
	var target := panel.find_child("Target", true, false) as Label
	_h.expect(target != null and target.text.contains("Lv 6"), "buy_levels_target", "要写买完到几级：%s" % target.text)
	# 没登录：本机判 401 → 小窗关掉、提示失败，不假装买到了。
	(panel.find_child("Confirm", true, false) as Button).pressed.emit()
	await _settle(4)
	var notice := screen.find_child("Notice", true, false) as Label
	_h.expect(screen.buy_panel() == null and notice != null and notice.visible, "buy_levels_failure_notice",
		"买失败要提示")
	screen.queue_free()
	await _settle()


# 12.01：数量能直接打字。只留数字、超过上限改成上限、删空了确认时还原、按「购买」以框里的为准。
func _case_buy_levels_typed() -> void:
	var screen := _open(_state(0, {"levels_bought": 2, "level_buy": {"price": 25, "cap": 50, "left": 30}}))
	await _settle()
	screen.open_buy_levels()
	await _settle()
	var panel := screen.buy_panel()
	var edit := panel.find_child("Count", true, false) as LineEdit if panel != null else null
	_h.expect(edit != null and edit.text == "1", "buy_levels_count_editable",
		"数量要是能打字的输入框、默认写 1：%s" % (edit.text if edit else "<无>"))
	if edit == null:
		screen.queue_free()
		await _settle()
		return
	var cost := panel.find_child("Cost", true, false) as Label
	edit.text = "12"
	edit.text_changed.emit("12")
	_h.expect(screen.buy_count() == 12 and cost.text.contains("300"), "buy_levels_typed_count",
		"打 12 就是 12 级、300 钻：%d 级，%s" % [screen.buy_count(), cost.text])
	edit.text = "1a5"
	edit.text_changed.emit("1a5")
	_h.expect(edit.text == "15" and screen.buy_count() == 15, "buy_levels_digits_only",
		"只留数字：框里 %s，%d 级" % [edit.text, screen.buy_count()])
	edit.text = "999"
	edit.text_changed.emit("999")
	_h.expect(edit.text == "30" and screen.buy_count() == 30, "buy_levels_typed_clamped",
		"超过还能买的（30 级）马上改成 30：框里 %s，%d 级" % [edit.text, screen.buy_count()])
	edit.text = ""
	edit.text_changed.emit("")
	edit.text_submitted.emit("")
	_h.expect(edit.text == "30" and screen.buy_count() == 30, "buy_levels_empty_restores",
		"删空了按回车：还原成刚才的数，不变成 1 也不卡住：框里 %s" % edit.text)
	edit.text = "0"
	edit.text_changed.emit("0")
	edit.text_submitted.emit("0")
	_h.expect(edit.text == "1" and screen.buy_count() == 1, "buy_levels_zero_is_one",
		"打 0 确认后是 1 级：框里 %s" % edit.text)
	screen.close_buy_levels()
	screen.queue_free()
	await _settle()


# 12.01：按住 +/- 连跳、越按越快；按下就走一格，松手那次 pressed 不能再多加一格。
func _case_buy_levels_hold() -> void:
	var screen := _open(_state(0, {"levels_bought": 0, "level_buy": {"price": 25, "cap": 50, "left": 40}}))
	await _settle()
	screen.open_buy_levels()
	await _settle()
	var panel := screen.buy_panel()
	var plus := panel.find_child("Plus", true, false) as Button if panel != null else null
	var minus := panel.find_child("Minus", true, false) as Button if panel != null else null
	if plus == null or minus == null:
		_h.expect(false, "buy_levels_hold_buttons", "小窗里要有 +/-")
		screen.queue_free()
		await _settle()
		return
	plus.button_down.emit()
	_h.expect(screen.buy_count() == 2, "buy_levels_down_steps", "按下 + 就走一格：%d" % screen.buy_count())
	plus.button_up.emit()
	plus.pressed.emit()
	_h.expect(screen.buy_count() == 2, "buy_levels_tap_counts_once",
		"轻点一下只加一格（按下加过了，松手不再加）：%d" % screen.buy_count())
	# 按住：用固定步长手动推 _process（门禁里不靠真实时间）。
	plus.button_down.emit()
	var marks := {}
	var t := 0.0
	while t < 4.5:
		screen._process(0.05)
		t += 0.05
		for mark in [1.0, 2.0, 3.0]:
			if not marks.has(mark) and t >= mark - 0.001:
				marks[mark] = screen.buy_count()
	plus.button_up.emit()
	var gain_early := int(marks.get(2.0, 0)) - int(marks.get(1.0, 0))
	var gain_late := int(marks.get(3.0, 0)) - int(marks.get(2.0, 0))
	_h.expect(int(marks.get(1.0, 0)) > 3 and gain_late > gain_early, "buy_levels_hold_accelerates",
		"按住会连跳、越来越快：1 秒 %s、2 秒 %s、3 秒 %s" % [marks.get(1.0), marks.get(2.0), marks.get(3.0)])
	_h.expect(screen.buy_count() == 40 and plus.disabled and not screen.is_processing(), "buy_levels_hold_stops_at_cap",
		"按到上限（40 级）停住、+ 灰掉、不再空转：%d 级" % screen.buy_count())
	plus.pressed.emit()
	_h.expect(screen.buy_count() == 40, "buy_levels_hold_release_no_extra", "按住松手不多加：%d" % screen.buy_count())
	minus.button_down.emit()
	for _i in 200:
		screen._process(0.05)
	minus.button_up.emit()
	_h.expect(screen.buy_count() == 1 and minus.disabled, "buy_levels_hold_minus_floor",
		"按住 − 一路减到 1 级停住：%d" % screen.buy_count())
	screen.close_buy_levels()
	screen.queue_free()
	await _settle()


# 12.01：1600×720（20:9 手机的逻辑尺寸）上奖励轨的 VIP 那排被挤出屏幕。两排格子都要在屏幕里。
# 门禁跑 headless，视口就是工程的 1600×720。
func _case_track_fits_short_screen() -> void:
	var screen := _open(_state(0))
	await _settle(6)
	var view := screen.get_viewport_rect().size
	var vip := screen.find_child("Vip_1", true, false) as Control
	var track := screen.find_child("TrackPanel", true, false) as Control
	_h.expect(vip != null and track != null, "track_cells_exist", "奖励轨要画出 Lv1 两格")
	if vip != null and track != null:
		_h.expect(vip.get_global_rect().end.y <= view.y and track.get_global_rect().end.y <= view.y + 0.5,
			"track_fits_view", "视口 %s：VIP 格底边 %.0f、奖励轨底边 %.0f，都不能超出屏幕" % [
				view, vip.get_global_rect().end.y, track.get_global_rect().end.y])
		var tabs := screen.find_child("PassTabs", true, false) as Control
		_h.expect(tabs != null and tabs.get_global_rect().end.y <= 110.0, "tabs_in_header",
			"页签挪到标题那一行（不单独占一行）")
	screen.queue_free()
	await _settle()


# --- 7. 皮肤 -------------------------------------------------------------------------

# 第 1 季海底（素材包在的话）、别的季羊皮纸。季变了整页重搭：旧的那套删干净，奖励轨照样画出来。
# 素材包没下（别的电脑）时第 1 季也是羊皮纸，这里跟着 available() 走，不会误红。
func _case_skins() -> void:
	var ocean_ready := PassSkin.available(PassSkin.OCEAN)
	_h.expect(PassSkin.for_season(2) == PassSkin.PARCHMENT, "skin_unknown_season",
		"没配皮肤的季（第 2 季）要用羊皮纸")
	_h.expect(PassSkin.for_season(1) == (PassSkin.OCEAN if ocean_ready else PassSkin.PARCHMENT),
		"skin_season_1", "第 1 季：图在就是海底，不在就退回羊皮纸")
	var screen := _open(_state(0))
	await _settle(4)
	_h.expect(screen.skin() == PassSkin.for_season(1), "skin_applied", "页面按状态里的季换皮")
	var track := screen.find_child("TrackPanel", true, false) as Control
	if ocean_ready and track != null:
		_h.expect(track.get_theme_stylebox("panel").get_script() == Ornate, "skin_track_is_ocean",
			"海底皮肤下奖励轨用 OrnateStyleBox 画")
	screen.apply_state(_state(0, {"season": 2}))
	await _settle(6)
	_h.expect(screen.skin() == PassSkin.PARCHMENT, "skin_switched", "季换成第 2 季后换回羊皮纸")
	_h.expect(screen.find_children("ClaimAll", "", true, false).size() == 1, "skin_rebuild_single",
		"重搭后「一键领取」只有一个（旧的那套要删干净）")
	_h.expect(_has_claim_button(_cell(screen, "free", 2)), "skin_rebuild_track", "重搭后奖励轨照样能领")
	var view := screen.get_viewport_rect().size
	var vip := screen.find_child("Vip_1", true, false) as Control
	_h.expect(vip != null and vip.get_global_rect().end.y <= view.y, "skin_parchment_fits_view",
		"羊皮纸皮肤在 %s 上 VIP 那排也要在屏幕里" % view)
	screen.queue_free()
	await _settle()


# 主菜单入口跟着皮肤换：没配皮肤的季是宝箱、没有图案层；第 1 季（入口图在）是贝壳框 + 书，
# 摆法换成框下写字。热区要盖住框和字，右边不能伸进背包（x 1342 起）。
func _case_menu_entry_skin() -> void:
	var lay: Dictionary = MenuScript.PASS_ENTRY_ART
	var hit_rect: Rect2 = lay.hit
	_h.expect(hit_rect.encloses(lay.frame) and hit_rect.encloses(lay.text), "menu_entry_hit_covers",
		"海底入口的热区 %s 要盖住框 %s 和字 %s" % [hit_rect, lay.frame, lay.text])
	_h.expect(hit_rect.end.x <= 1342.0, "menu_entry_clear_of_bag", "海底入口右边 %s 伸进了背包" % hit_rect.end.x)
	var menu := (load("res://scenes/menu/MainMenu.tscn") as PackedScene).instantiate()
	add_child(menu)
	await _settle(4)
	var frame: TextureRect = menu.get("_season_pass_frame")
	var icon: TextureRect = menu.get("_season_pass_icon")
	if _h.expect(frame != null and icon != null, "menu_entry_layers", "主菜单通行证入口要有框和图案两层"):
		menu.call("_apply_season_pass_skin", PassSkin.PARCHMENT)
		_h.expect(frame.texture == MenuScript.TEX_SEASON_PASS and icon.texture == null, "menu_entry_chest",
			"没配皮肤的季入口用宝箱、图案层空着")
		var art := PassSkin.entry_art(PassSkin.OCEAN)
		if not art.is_empty():
			menu.call("_apply_season_pass_skin", PassSkin.OCEAN)
			var scale: float = menu.get("_layout_scale")
			_h.expect(frame.texture == art.frame and icon.texture == art.icon, "menu_entry_ocean",
				"第 1 季入口换成贝壳框 + 书")
			_h.expect(frame.size.is_equal_approx(lay.frame.size * scale), "menu_entry_relayout",
				"换皮后框按海底摆法的大小摆（%s，应为 %s）" % [frame.size, lay.frame.size * scale])
	menu.queue_free()
	await _settle()


# 分段长度：够长时定段按原长 × 缩放、拉段分剩下的；太短时定段一起等比缩、拉段为 0（不画出界）。
func _case_ornate_lengths() -> void:
	var sb := Ornate.new()
	sb.pixel_scale = 0.5
	var stops := PackedFloat32Array([0, 100, 200, 300, 400, 500])
	var roomy := sb._lengths(stops, 400.0)
	_h.expect(is_equal_approx(roomy[0], 50.0) and is_equal_approx(roomy[2], 50.0) and is_equal_approx(roomy[4], 50.0)
		and is_equal_approx(roomy[1], 125.0) and is_equal_approx(roomy[3], 125.0), "ornate_lengths_roomy",
		"定段 50 / 50 / 50、拉段平分 250，实际 %s" % roomy)
	var tight := sb._lengths(stops, 75.0)
	_h.expect(is_equal_approx(tight[0] + tight[2] + tight[4], 75.0) and tight[1] == 0.0 and tight[3] == 0.0,
		"ornate_lengths_tight", "只有 75 长时三个定段等比缩成 25、拉段 0，实际 %s" % tight)


func _case_buy_levels_full() -> void:
	var screen := _open(_state(0, {"levels_bought": 50, "level_buy": {"price": 25, "cap": 50, "left": 0}}))
	await _settle()
	var button := screen.find_child("BuyLevels", true, false) as Button
	_h.expect(button != null and button.disabled and _disabled_reason(button).contains("50"), "buy_levels_capped",
		"买满 50 级之后「买等级」灰着、说清楚：%s" % (_disabled_reason(button) if button else ""))
	screen.queue_free()
	await _settle()


# --- 3. 这季没有通行证 -------------------------------------------------------------

func _case_inactive_season() -> void:
	var screen := _open({"active": false})
	if screen == null:
		return
	await _settle()
	var track := screen.find_child("TrackPanel", true, false) as Control
	var empty := screen.find_child("Empty", true, false) as Label
	_h.expect(track != null and not track.visible, "inactive_hides_track", "这季没有通行证时不画奖励轨")
	_h.expect(empty != null and empty.visible and not empty.text.is_empty(), "inactive_says_so",
		"这季没有通行证时要写明")
	screen.queue_free()
	await _settle()


# --- 4. 没登录 -----------------------------------------------------------------

func _case_logged_out_load_shows_error() -> void:
	var screen := _open({})
	if screen == null:
		return
	# 本机判 401 也要走一帧 await。
	await _settle(4)
	var track := screen.find_child("TrackPanel", true, false) as Control
	var notice := screen.find_child("Notice", true, false) as Label
	_h.expect(track != null and not track.visible, "logged_out_no_track", "拉不到状态时不能假装有通行证")
	_h.expect(notice != null and notice.visible, "logged_out_notice", "拉不到状态时要提示")
	screen.queue_free()
	await _settle()


# --- 6. 任务页 -------------------------------------------------------------------

func _open_tasks(tasks: Dictionary) -> ScreenScript:
	var packed := load("res://scenes/menu/SeasonPassScreen.tscn") as PackedScene
	var screen := packed.instantiate() as ScreenScript
	screen.set_meta("ui_capture_fixture", _state(0))
	screen.set_meta("ui_capture_tasks_fixture", tasks)
	screen.set_meta("ui_capture_tab", "tasks")
	add_child(screen)
	return screen


func _reroll_button(row: Node) -> Button:
	return row.find_child("Reroll", true, false) as Button if row != null else null


func _case_tasks_tab() -> void:
	var screen := _open_tasks(_tasks())
	await _settle()
	var task_panel := screen.find_child("TaskPanel", true, false) as Control
	var track := screen.find_child("TrackPanel", true, false) as Control
	var overflow := screen.find_child("Overflow", true, false) as Control
	_h.expect(task_panel != null and task_panel.visible and track != null and not track.visible
		and overflow != null and not overflow.visible, "tasks_tab_swaps_panels",
		"任务页签：只显示任务面板，奖励轨和满级宝箱那条藏起来")
	var tab := screen.find_child("Tab_tasks", true, false) as Button
	_h.expect(tab != null and tab.button_pressed, "tasks_tab_pressed", "当前页签要显示成选中")

	var first := screen.find_child("Daily_0", true, false)
	var done := screen.find_child("Daily_1", true, false)
	var started := screen.find_child("Daily_2", true, false)
	var swap := _reroll_button(first)
	_h.expect(swap != null and swap.visible and not swap.disabled, "reroll_when_allowed",
		"服务器说能换（can_reroll）的每日任务要有「换一个」")
	_h.expect(done != null and done.find_child("Done", true, false) != null and _reroll_button(done) == null,
		"done_task_marked", "做完的任务写「已完成」，不能有「换一个」")
	_h.expect(started != null and _reroll_button(started) == null, "started_task_no_reroll",
		"开始做了的任务（can_reroll = false）不能有「换一个」")
	var count := started.find_child("Count", true, false) as Label if started != null else null
	_h.expect(count != null and count.text == "1 / 4", "task_progress_text",
		"进度照服务器写：应为 1 / 4，实际 %s" % (count.text if count else "<无>"))
	var weekly := screen.find_child("Weekly_0", true, false)
	_h.expect(weekly != null and _reroll_button(weekly) == null, "weekly_no_reroll", "每周任务不能换")
	_h.expect(screen.find_child("Seasonal_0", true, false) != null, "seasonal_section", "赛季任务要画出来")
	var head := screen.find_child("DailyHead", true, false)
	var info := head.find_child("Info", true, false) as Label if head != null else null
	_h.expect(info != null and info.text.contains("6"), "daily_reset_text",
		"每日任务头上要写多久刷新：%s" % (info.text if info else "<无>"))

	screen.select_tab("rewards")
	await _settle()
	_h.expect(track.visible and not task_panel.visible, "back_to_rewards", "切回奖励页签：奖励轨回来、任务面板藏起来")
	screen.queue_free()
	await _settle()


func _case_tasks_inactive() -> void:
	var screen := _open_tasks({"active": false})
	await _settle()
	var hint := screen.find_child("Inactive", true, false) as Label
	_h.expect(hint != null and not hint.text.is_empty() and screen.find_child("Daily_0", true, false) == null,
		"tasks_inactive_says_so", "这季没有任务时要写明，不画空的任务行")
	screen.queue_free()
	await _settle()


func _case_tasks_logged_out() -> void:
	var screen := _open_tasks({})
	await _settle()
	_h.expect(screen.find_child("Loading", true, false) != null, "tasks_loading_hint", "还没拉到任务时写「加载中」")
	await screen._load_tasks()
	var notice := screen.find_child("Notice", true, false) as Label
	_h.expect(notice != null and notice.visible and screen.tasks_state().is_empty(), "tasks_load_failure",
		"拉不到任务时要提示，而且不能假装有任务")
	screen.queue_free()
	await _settle()


func _case_task_texts() -> void:
	var one := [{"text_zh": "赢 1 局", "text_en": "Win 1 match", "xp": 80}]
	var two := one + [{"text_zh": "完成 2 局对局", "text_en": "Play 2 matches", "xp": 70}]
	_h.expect(SeasonTaskNews.text(one, 80, false) == "任务完成：赢 1 局 · 通行证 +80 经验", "news_one_zh",
		"一个任务要说名字：%s" % SeasonTaskNews.text(one, 80, false))
	_h.expect(SeasonTaskNews.text(two, 150, true) == "2 tasks done · Pass +150 XP", "news_many_en",
		"几个任务一起要说个数：%s" % SeasonTaskNews.text(two, 150, true))
	_h.expect(SeasonTaskNews.text([], 0, false).is_empty(), "news_empty", "没有新完成的任务不弹")
	var screen := ScreenScript.new()
	_h.expect(screen.reset_text(0) != screen.reset_text(3600) and screen.reset_text(2 * 86400 + 3600) != screen.reset_text(3600),
		"reset_text_ranges", "刷新倒计时：分钟 / 小时 / 天要分开说")
	screen.free()


# --- 5. 文字与接线 ---------------------------------------------------------------

func _case_captions() -> void:
	var screen := ScreenScript.new()
	var en := LocaleManager.get_locale().begins_with("en")
	_h.expect(screen.reward_caption({"type": "coin", "amount": 1500}).contains("1,500"), "caption_coin_comma",
		"金币要带千分位：%s" % screen.reward_caption({"type": "coin", "amount": 1500}))
	var sticker := screen.reward_caption({"type": "item", "kind": "sticker", "name": "赞", "name_en": "Thumbs up"})
	_h.expect(sticker.contains("Thumbs up" if en else "赞"), "caption_sticker", "表情奖励要写名字：%s" % sticker)
	_h.expect(screen.time_left_text(0) != screen.time_left_text(90000), "time_left_ended", "赛季结束要单独说")
	screen.free()


func _case_sticker_lookup() -> void:
	_h.expect(StickerCatalog.id_of_content("sticker_002") == 2, "sticker_content_lookup",
		"sticker_002 应查到 2 号表情")
	_h.expect(StickerCatalog.id_of_content("no_such") == 0, "sticker_content_missing", "查不到要回 0")


# 2026-12-01 第 1 季免费轨放了珊瑚头像框 / 棋盘 / 表情：真配置里每样外观奖励都要画得出图
# （图没拷、id 写错、头像框忘了进 data/avatars.json 都只会画一个空框，不报错）。
# kind / 名字照服务端 season_pass.Reward.to_dict 的做法按 shop.json 的 grants 补。
func _case_real_item_icons() -> void:
	var shop: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://data/shop.json"))
	var by_grants := {}
	for item in shop.get("items", []):
		if item is Dictionary and not by_grants.has(str(item.get("grants", ""))):
			by_grants[str(item.get("grants", ""))] = item
	var raw: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://data/season_pass.json"))
	var season: Dictionary = (raw.get("seasons", {}) as Dictionary).get("1", {})
	var screen := ScreenScript.new()
	var seen := 0
	for entry in season.get("levels", []):
		for track in ["free", "vip"]:
			for reward in (entry as Dictionary).get(track, []):
				if str((reward as Dictionary).get("type", "")) != "item":
					continue
				var item_id := str(reward.get("item_id", ""))
				var item: Dictionary = by_grants.get(item_id, {})
				var full := {"type": "item", "item_id": item_id, "kind": str(item.get("kind", ""))}
				var icon := screen._reward_icon(full, Vector2(64, 64))
				var ok := icon is TextureRect and (icon as TextureRect).texture != null
				_h.expect(ok, "real_item_icon_%s" % item_id.replace(":", "_"),
					"Lv%d %s 的 %s（%s）画不出图" % [int(entry.get("level", 0)), track, item_id, full["kind"]])
				icon.free()
				seen += 1
	_h.expect(seen >= 8, "real_item_icons_present", "第 1 季应至少有 8 样外观奖励（珊瑚 7 样 + 赞），现在 %d" % seen)
	screen.free()


func _case_wiring_sources() -> void:
	var menu := FileAccess.get_file_as_string("res://scenes/menu/MainMenu.gd")
	var main := FileAccess.get_file_as_string("res://scenes/main/Main.gd")
	var account := FileAccess.get_file_as_string("res://scripts/autoload/AccountManager.gd")
	_h.expect(menu.contains("_add_hit(chest.hit.position, chest.hit.size, _emit_season_pass"), "menu_entry",
		"主菜单要有通行证入口热区")
	_h.expect(menu.contains("_apply_season_pass_skin(PassSkin.for_season(int(body.get(\"season\", 0))))"),
		"menu_entry_follows_season", "拉到通行证状态后入口要按这季的皮肤换图")
	_h.expect(menu.contains("_refresh_season_pass()") and menu.contains("_set_season_pass_visible(false)"),
		"menu_entry_hidden_until_active", "入口要默认藏着，拉到「这季有通行证」才显示")
	_h.expect(main.contains("_menu.season_pass_requested.connect(_show_season_pass_screen)"), "main_route",
		"Main 要把入口接到通行证页")
	_h.expect(account.contains("\"/v1/me/season-pass\"") and account.contains("\"/v1/me/season-pass/claim\""),
		"account_endpoints", "AccountManager 的通行证接口路径要和服务端一致")
	var backend := FileAccess.get_file_as_string("res://backend/app/routes/season_pass.py")
	_h.expect(backend.contains("prefix=\"/v1/me/season-pass\""), "backend_prefix",
		"服务端路由前缀变了，客户端要跟着改")
	for path in ["/tasks", "/tasks/reroll", "/tasks/news", "/buy-levels"]:
		_h.expect(account.contains("\"/v1/me/season-pass%s\"" % path) and backend.contains("\"%s\"" % path),
			"task_endpoint_" + path.get_file(), "接口 %s 客户端和服务端要对得上" % path)
	var iap_routes := FileAccess.get_file_as_string("res://backend/app/routes/iap.py")
	_h.expect(account.contains("\"/v1/iap/pass-catalog?platform=\"") and iap_routes.contains("\"/pass-catalog\""),
		"pass_catalog_endpoint", "通行证购买窗口的接口客户端和服务端要对得上")
	for field in ["pass_order", "pass_tier", "pass_kind", "bonus_levels", "reason"]:
		var client := FileAccess.get_file_as_string("res://scenes/menu/DiamondStoreDialog.gd")
		_h.expect(iap_routes.contains(field + ":") and client.contains("\"%s\"" % field), "pass_field_" + field,
			"字段 %s 在服务器（routes/iap.py）和购买窗口两边要一致" % field)
	_h.expect(menu.contains("_show_task_news()") and menu.contains("SeasonTaskNews.text("), "menu_task_news",
		"回主菜单要弹任务完成提示")
