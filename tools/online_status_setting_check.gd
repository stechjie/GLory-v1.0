extends Node

# 门禁：设置页「在线显示」开关（2026-11-29）。
#
# 用户定：放在「战场辅助标记」上面，默认开；关掉后好友看到你离线，不能邀请你组队、
# 不能申请加入你（服务端那一半在 backend/tests/test_friends.py、test_join_requests.py、
# test_party_invite_behavior.py）。
#
# 这个开关和设置页其他开关不一样：值存在**服务器**上，要先读、再存，所以要钉的是
#   1. 位置：在「战场辅助标记」正上方，同一栏；
#   2. 读到之前 / 读不到（没登录、断网）时**灰着并说明**，不猜一个值给玩家看；
#   3. 存失败时**弹回原位**并说明 —— 不能显示「关」而服务器上其实还是「开」；
#   4. 发给服务器时把**房间开关原样带回去**（接口整份覆盖，发默认值会悄悄改掉玩家的设置）；
#   5. 换语言整页重建后，已读到的值还在、文字是新语言。
#
# 门禁里没登录，所以「存」走的是 AccountManager 本地判定的 401 —— 正好是失败那条路，
# 不需要网络，也不会动到任何账号。

const CheckHarness := preload("res://tools/CheckHarness.gd")
const SettingsScene := preload("res://scenes/menu/SettingsScreen.tscn")
const SettingsScript := preload("res://scenes/menu/SettingsScreen.gd")

var _h := CheckHarness.new("online_status_setting")
var _saved_locale := "zh"


func _ready() -> void:
	_saved_locale = LocaleManager.get_locale()
	LocaleManager.set_locale("zh")
	await _settle()

	_check_helpers()
	await _check_screen()

	LocaleManager.set_locale(_saved_locale)
	await _settle()
	_h.finish(get_tree())


func _check_helpers() -> void:
	# 缺字段按默认「显示」（同服务端 get_visibility 没有行时的默认值）。
	var empty: Dictionary = SettingsScript.visibility_from(null)
	_h.expect(empty == {"presence_visibility": "friends", "room_visibility": "friends"},
		"visibility_default", "服务器没给字段时应按默认 friends/friends：%s" % str(empty))
	_h.expect(SettingsScript.online_shown({"presence_visibility": "friends"}),
		"shown_when_friends", "presence_visibility=friends 应显示为开")
	_h.expect(not SettingsScript.online_shown({"presence_visibility": "nobody"}),
		"hidden_when_nobody", "presence_visibility=nobody 应显示为关")

	# 🔴 房间开关原样带回：玩家以前关过房间可见性，这一页点一下不能把它改回来。
	var kept: Dictionary = SettingsScript.visibility_request(
		{"presence_visibility": "friends", "room_visibility": "nobody"}, false)
	_h.expect(kept == {"presence_visibility": "nobody", "room_visibility": "nobody"},
		"request_keeps_room_switch", "关在线显示时房间开关被改了：%s" % str(kept))
	var on: Dictionary = SettingsScript.visibility_request(
		{"presence_visibility": "nobody", "room_visibility": "nobody"}, true)
	_h.expect(on == {"presence_visibility": "friends", "room_visibility": "nobody"},
		"request_turns_on", "开在线显示的请求不对：%s" % str(on))


func _check_screen() -> void:
	var screen := SettingsScene.instantiate()
	add_child(screen)
	await _settle()

	var btn := _online_btn(screen)
	if not _h.expect(btn != null, "toggle_exists", "设置页上找不到「在线显示」开关（OnlineStatus）"):
		screen.queue_free()
		return

	# 1. 位置：和「战场辅助标记」同一栏，排在它上面；两者之间只隔说明文字。
	var guides: CheckButton = screen._board_guides_btn
	_h.expect(guides != null and btn.get_parent() == guides.get_parent(),
		"same_column_as_board_guides", "「在线显示」应和「战场辅助标记」在同一栏")
	if guides != null and btn.get_parent() == guides.get_parent():
		var gap := guides.get_index() - btn.get_index()
		_h.expect(gap > 0 and gap <= 2, "above_board_guides",
			"「在线显示」应在「战场辅助标记」正上方（中间只有说明文字），实际相隔 %d" % gap)
	var hint := screen.find_child("OnlineStatusHint", true, false) as Label
	_h.expect(hint != null and hint.text.contains("邀请"), "hint_explains_effect",
		"开关下面要有一行说明关掉的后果（不能被邀请）")

	# 2. 门禁里没登录：读不了，灰着并说明；不猜一个值。
	_h.expect(btn.disabled, "disabled_until_known", "没读到服务器的值时开关应是灰的")
	_h.expect(btn.text.contains("暂时无法读取"), "explains_unavailable",
		"读不到时要写明原因，实际文字：%s" % btn.text)

	# 读到之前点它（理论上灰着点不到）：必须弹回、不发请求、状态不变。
	btn.button_pressed = false
	await _settle()
	_h.expect(btn.button_pressed and screen._online_state.is_empty(), "unknown_click_bounces_back",
		"没读到值时点开关应弹回原位")

	# 读到了（直接注入，相当于 GET 回了 200）：可以点，显示对应的开 / 关。
	screen._online_state = {"presence_visibility": "nobody", "room_visibility": "friends"}
	screen._online_error = ""
	screen._refresh_online_button()
	btn = _online_btn(screen)
	_h.expect(not btn.disabled and not btn.button_pressed, "shows_loaded_off",
		"读到「关」后应可点、显示为关")
	_h.expect(btn.text == "在线显示  关", "label_off", "关时的文字不对：%s" % btn.text)

	# 3. 存失败（门禁没登录 → AccountManager 本地回 401）：弹回原位并说明。
	btn.button_pressed = true
	for i in 30:
		await get_tree().process_frame
		if not screen._online_busy:
			break
	btn = _online_btn(screen)
	_h.expect(not screen._online_busy, "save_settles", "存的请求没有结束")
	_h.expect(str(screen._online_state.get("presence_visibility", "")) == "nobody",
		"failed_save_keeps_server_value", "存失败后本地状态不该变成新值：%s" % str(screen._online_state))
	_h.expect(not btn.button_pressed, "failed_save_bounces_back", "存失败后开关应弹回「关」")
	_h.expect(btn.text.contains("保存失败"), "failed_save_explains", "存失败要写明，实际文字：%s" % btn.text)
	_h.expect(not btn.disabled, "failed_save_can_retry", "存失败后应能再点一次")

	# 5. 换语言整页重建：已读到的值还在，文字是英文。
	screen._online_error = ""
	screen._online_state = {"presence_visibility": "friends", "room_visibility": "nobody"}
	LocaleManager.set_locale("en")
	await _settle()
	btn = _online_btn(screen)
	_h.expect(btn != null and btn.button_pressed and not btn.disabled, "state_survives_rebuild",
		"换语言重建后应保留已读到的值")
	if btn != null:
		_h.expect(btn.text == "Show Online Status  On", "label_en", "英文文字不对：%s" % btn.text)
	LocaleManager.set_locale("zh")
	await _settle()

	screen.queue_free()
	await _settle()


# 每次都现取：换语言会整页重建，旧引用会变成离树节点（同 ui_component_check 的教训）。
func _online_btn(screen: Node) -> CheckButton:
	var node = screen.get("_online_btn")
	if node is CheckButton and is_instance_valid(node):
		return node
	return null


func _settle() -> void:
	for i in 4:
		await get_tree().process_frame
