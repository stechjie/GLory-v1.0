extends Node

# Regression for live room language switching. Uses the production scene and
# controls with deterministic in-memory session data; no login, RPC or HTTP.
# Run with an isolated user-data-dir and:
# -- --no-account --battle-host=127.0.0.1 --backend-url=http://127.0.0.1:1
# Optional real-rendering evidence: --capture --output-dir=/project/path/evidence
const LobbyScene := preload("res://scenes/menu/Team3v3Lobby.tscn")
const SettingsScript := preload("res://scenes/menu/SettingsScreen.gd")
const ChatPhrases := preload("res://scripts/multiplayer/ChatPhrases.gd")
const ROOM_ID := 573406
const FREE_TEXT := "原文 Hello — 不翻译"
const LOCAL_NAME := "tiny"
const FRIENDS := [
	{"friend_code": "QA000002", "player_name": "liang", "online": true, "in_match": false, "room_id": ROOM_ID},
	{"friend_code": "QA000003", "player_name": "小林", "online": true, "in_match": false, "room_id": 0},
	{"friend_code": "QA000004", "player_name": "GM001", "online": false, "in_match": false, "room_id": 0},
	{"friend_code": "QA000005", "player_name": "KC", "online": true, "in_match": true, "room_id": 0},
]
const PHRASES_ZH := ["你好！", "一起加油！", "谢谢！", "打得好！", "我准备好了", "稍等一下",
	"我这边有点难", "交给我", "可惜", "稳住", "抱歉", "再来一局？"]
const PHRASES_EN := ["Hi!", "Let's go!", "Thanks!", "Nice one!", "I'm ready", "One moment",
	"Struggling here", "I've got this", "So close", "Stay steady", "Sorry", "One more?"]

# Only background asset prefetch/music are suppressed. Every UI constructor,
# locale handler, settings callback, room refresh and chat renderer is production.
class QuietLobby extends "res://scenes/menu/Team3v3Lobby.gd":
	func _setup_asset_loader() -> void:
		pass
	func _start_menu_music() -> void:
		pass

var _lobby: Control
var _failures := 0
var _checks := 0
var _saved_profile: Dictionary
var _saved_locale := ""
var _capture := false
var _output_dir := ""
var _has_chat := false
var _spectator_count := 0
var _instance_id := 0
var _baseline: Dictionary = {}
var _legacy_friends := false


func _ready() -> void:
	run.call_deferred()


func run() -> void:
	var args := OS.get_cmdline_user_args()
	_capture = args.has("--capture")
	for arg in args:
		if arg.begins_with("--output-dir="):
			_output_dir = arg.trim_prefix("--output-dir=")
	if AccountManager.is_logged_in() or NetworkService._peer != null:
		push_error("ROOM_LOCALE_CHECK refuses an authenticated or connected session; use isolated user data.")
		get_tree().quit(2)
		return
	if _capture and (DisplayServer.get_name() == "headless" or _output_dir.is_empty()):
		push_error("--capture requires real rendering and an explicit --output-dir.")
		get_tree().quit(2)
		return

	_saved_locale = LocaleManager.get_locale()
	_saved_profile = AccountManager.profile.duplicate(true)
	NetworkService.set_process(false)
	RealtimeService.set_process(false)
	_configure_player_fixture()
	LocaleManager.set_locale("zh")
	_lobby = LobbyScene.instantiate() as Control
	_lobby.set_script(QuietLobby)
	add_child(_lobby)
	_lobby.set_process(false)
	_stop_timers(_lobby)
	# Keep the legacy canonical branch contract: only online, invitable friends.
	_legacy_friends = not _lobby.has_method("_friend_status_text")
	print("ROOM_LOCALE_CHECK friends_contract=%s" % ("legacy" if _legacy_friends else "all_statuses"))
	_lobby.call("_render_online_friends", FRIENDS.duplicate(true))
	_lobby.set("_invited_pairs", {"573406:QA000003": true})
	_lobby.set("_invite_last_sec", 42)
	_instance_id = _lobby.get_instance_id()
	await _settle()
	_baseline = _snapshot()

	_check_player_room("zh", "initial_zh")
	await _shot("room_zh")
	for locale in ["en", "zh"]:
		await _switch_using_settings(locale)
		_check_player_room(locale, "first_" + locale)
		_check_preserved("first_" + locale)
		await _shot("room_en" if locale == "en" else "room_zh_again")

	# Populated history must retranslate system/phrase strings but preserve prose.
	NetworkService.room_chat_log.add(ROOM_ID, {
		"name": "liang", "mine": false, "enemy": false, "team_only": false,
		"slot": 0, "phrase_id": 1, "text": "", "round": 0,
	})
	NetworkService.room_chat_log.add(ROOM_ID, {
		"name": LOCAL_NAME, "mine": true, "enemy": false, "team_only": false,
		"slot": 1, "phrase_id": 0, "text": FREE_TEXT, "round": 0,
	})
	_has_chat = true
	await _settle()
	_baseline = _snapshot()
	for locale in ["en", "zh", "en", "zh"]:
		await _switch_using_settings(locale)
		_check_player_room(locale, "history_" + locale)
		_check_preserved("history_" + locale)

	# Room state changes are injected only between cases. Language changes never
	# manually invoke _refresh(), emit team_lobby_changed or refresh friends.
	NetworkService.team_ready = [false, true, false, true, false, true]
	_lobby.call("_refresh")
	_baseline = _snapshot()
	for locale in ["en", "zh"]:
		await _switch_using_settings(locale)
		_check_ref("_start_lbl", "Ready ✓" if locale == "en" else "准备 ✓", "ready_button_" + locale)
		_check_preserved("ready_" + locale)

	NetworkService.team_local_slot = 3
	_lobby.call("_refresh")
	_baseline = _snapshot()
	for locale in ["en", "zh"]:
		await _switch_using_settings(locale)
		_check_ref("_start_lbl", "Start Game" if locale == "en" else "开始游戏", "host_button_" + locale)
		_check_spectator(locale, "host_" + locale)
		_check_preserved("host_" + locale)

	_configure_observer_fixture()
	_lobby.call("_refresh")
	_baseline = _snapshot()
	for locale in ["en", "zh"]:
		await _switch_using_settings(locale)
		_check_ref("_start_lbl", "Spectating" if locale == "en" else "观战中", "observer_button_" + locale)
		_check_ref("_host_hint_lbl", "Tap an empty seat to join" if locale == "en" else "点空位可加入对局", "observer_hint_" + locale)
		_check_spectator(locale, "observer_" + locale)
		_check_preserved("observer_" + locale)

	_lobby.queue_free()
	await _settle()
	AccountManager.profile = _saved_profile
	LocaleManager.set_locale(_saved_locale)
	print("CHECK_RESULT suite=custom_room_locale_live status=%s checked=%d failures=%d" % [
		"PASS" if _failures == 0 else "FAIL", _checks, _failures])
	get_tree().quit(0 if _failures == 0 else 1)


func _configure_player_fixture() -> void:
	AccountManager.profile = {"player_name": LOCAL_NAME, "friend_code": "QA000001"}
	NetworkService.team_active = true
	NetworkService.team_room_id = ROOM_ID
	NetworkService.team_local_slot = 1
	NetworkService.team_leader_slot = 3
	NetworkService.team_slot_states = ["player", "player", "empty", "player", "empty", "dummy"]
	NetworkService.team_ready = [false, false, false, true, false, true]
	NetworkService.team_seat_profiles = {
		0: {"player_name": "liang", "friend_code": "QA000002"},
		3: {"player_name": "ming", "friend_code": "QA000006"},
	}
	NetworkService.team_seat_ai_levels = {5: 3}
	NetworkService.team_reconnecting_slots = []
	NetworkService.team_room_spectators = {"spectators": [], "spectate_open": true, "spectate_max": 10}
	NetworkService.spectating = false
	NetworkService.room_chat_log.clear()


func _configure_observer_fixture() -> void:
	NetworkService.spectating = true
	NetworkService.spectate_room_id = ROOM_ID
	NetworkService.spectate_sid = 7
	NetworkService.spectate_state = {
		"slot_states": NetworkService.team_slot_states.duplicate(),
		"ready": NetworkService.team_ready.duplicate(),
		"leader_slot": 3,
		"seat_profiles": NetworkService.team_seat_profiles.duplicate(true),
		"spectate_open": true, "spectate_max": 10,
		"spectators": [{"sid": 7, "guest": true, "identity": {}}],
	}
	_spectator_count = 1


func _switch_using_settings(locale: String) -> void:
	var button := _lobby.get("_settings_button") as Button
	_expect(button != null, "settings_button_exists", "production settings entry")
	if button == null:
		return
	button.pressed.emit()
	await _settle()
	var screen := _find_settings(get_tree().root)
	_expect(screen != null, "settings_opened", "production modal exists")
	if screen == null:
		return
	var language := screen.get("_btn_en" if locale == "en" else "_btn_zh") as Button
	_expect(language != null, "language_button_exists_" + locale, "production language button")
	if language != null:
		language.pressed.emit()
	await _settle()
	_expect(LocaleManager.get_locale().begins_with(locale), "active_locale_" + locale, LocaleManager.get_locale())
	# Real settings return callback, rather than removing the modal ourselves.
	if is_instance_valid(screen):
		screen.emit_signal("back_requested")
	await _settle()
	_expect(not ModalStack.has("lobby_settings"), "settings_closed_" + locale, "room visible")


func _check_player_room(locale: String, stage: String) -> void:
	var en := locale == "en"
	var texts := _texts(_lobby)
	_expect(texts.has("Friends" if en else "朋友列表"), stage + "_friends_title", str(texts))
	_expect(texts.has("CUSTOM GAME" if en else "自定义房间"), stage + "_room_title", "room heading")
	_check_ref("_room_id_lbl", ("Room ID: %d" if en else "房间 ID：%d") % ROOM_ID, stage + "_room_id")
	_check_ref("_start_status_lbl", "Some players are not ready" if en else "有玩家未准备", stage + "_status")
	_check_ref("_start_lbl", "Ready" if en else "准备", stage + "_ready_button")
	_check_ref("_settings_button", "Settings" if en else "设定", stage + "_settings")
	_check_ref("_phrase_btn_label", "＋ Quick chat" if en else "＋ 快捷短语", stage + "_quick")
	_check_ref("_type_btn_label", "＋ Type" if en else "＋ 打字", stage + "_type")

	var statuses: Array = _lobby.get("_slot_status_lbls")
	var names: Array = _lobby.get("_slot_name_lbls")
	_expect(str(statuses[0].text) == ("Not ready" if en else "未准备"), stage + "_seat_not_ready", str(statuses[0].text))
	_expect(str(statuses[2].text) == ("Empty" if en else "空位"), stage + "_empty_seat", str(statuses[2].text))
	_expect(str(statuses[3].text) == ("Host" if en else "房主"), stage + "_host_seat", str(statuses[3].text))
	_expect(str(statuses[5].text) == ("AI" if en else "假想敌"), stage + "_ai", str(statuses[5].text))
	_expect(str(names[0].text) == "liang", stage + "_name", str(names[0].text))
	_expect(str(names[1].text) == LOCAL_NAME + (" (Me)" if en else "（我）"), stage + "_self_name", str(names[1].text))

	var friend_texts := _texts(_lobby.get("_friends_box") as Node)
	if _legacy_friends:
		# The old room intentionally lists online, out-of-match, other-room friends
		# without presence captions. A localization fix must not add new behavior.
		_expect(friend_texts.has("小林"), stage + "_legacy_invitable_name", str(friend_texts))
		for hidden_name in ["liang", "GM001", "KC"]:
			_expect(not friend_texts.has(hidden_name), stage + "_legacy_hidden_" + hidden_name, str(friend_texts))
		for caption in ["In this room", "Online", "Offline", "In match", "在本房间", "在线", "离线", "对局中"]:
			_expect(not friend_texts.has(caption), stage + "_legacy_no_status_" + caption, str(friend_texts))
	else:
		for expected in (["In this room", "Online", "Offline", "In match"] if en else ["在本房间", "在线", "离线", "对局中"]):
			_expect(friend_texts.has(expected), stage + "_friend_" + expected, str(friend_texts))
		for name_text in ["liang", "小林", "GM001", "KC"]:
			_expect(friend_texts.has(name_text), stage + "_friend_name_" + name_text, "name retained")

	var phrase_buttons: Array = _lobby.get("_phrase_buttons")
	var expected_phrases: Array = PHRASES_EN if en else PHRASES_ZH
	_expect(phrase_buttons.size() == expected_phrases.size(), stage + "_phrase_count", str(phrase_buttons.size()))
	for i in mini(phrase_buttons.size(), expected_phrases.size()):
		_expect(str(phrase_buttons[i].text) == expected_phrases[i], stage + "_phrase_%d" % (i + 1), str(phrase_buttons[i].text))
	_check_spectator(locale, stage)
	var chat := _texts(_lobby.get("_record_list") as Node)
	if _has_chat:
		_expect(chat.has("—— Room ——" if en else "—— 房间 ——"), stage + "_chat_heading", str(chat))
		_expect(chat.has("liang：" + ("Hi!" if en else "你好！")), stage + "_history_phrase", str(chat))
		_expect(chat.has(LOCAL_NAME + "：" + FREE_TEXT), stage + "_free_text", str(chat))
	else:
		_expect(chat.has("No messages yet" if en else "还没有人说话"), stage + "_chat_empty", str(chat))


func _check_spectator(locale: String, stage: String) -> void:
	var panel := _lobby.get("_spectator_panel") as Control
	var title := panel.get("_title") as Label
	var empty := panel.get("_empty") as Label
	var toggle := panel.get("_toggle") as Button
	var en := locale == "en"
	_expect(title.text == (("Spectators %d/10" if en else "观战席 %d/10") % _spectator_count),
		stage + "_spectators", title.text)
	_expect(empty.text == ("No spectators" if en else "暂无观战者"), stage + "_spectator_empty", empty.text)
	_expect(toggle.text == ("Close" if en else "关闭观战"), stage + "_spectator_toggle", toggle.text)
	_expect(toggle.accessibility_name == ("Close spectating" if en else "关闭观战"), stage + "_spectator_toggle_accessibility", toggle.accessibility_name)
	if _spectator_count > 0:
		_expect(_texts(panel).has("Guest (Me)" if en else "游客（我）"), stage + "_spectator_self", str(_texts(panel)))


func _check_ref(property: String, expected: String, label: String) -> void:
	var control := _lobby.get(property) as Control
	var got := str(control.get("text")) if control != null else "<missing>"
	_expect(got == expected, label, "got=%s expected=%s" % [got, expected])


func _snapshot() -> Dictionary:
	return {
		"room": NetworkService.team_room_id, "slot": NetworkService.team_local_slot,
		"leader": NetworkService.team_leader_slot, "active": NetworkService.team_active,
		"states": NetworkService.team_slot_states.duplicate(true),
		"ready": NetworkService.team_ready.duplicate(true),
		"profiles": NetworkService.team_seat_profiles.duplicate(true),
		"profile": AccountManager.profile.duplicate(true),
		"invited": (_lobby.get("_invited_pairs") as Dictionary).duplicate(true),
		"inflight": {} if _legacy_friends else (_lobby.get("_invite_inflight") as Dictionary).duplicate(true),
		"cooldown": _lobby.get("_invite_last_sec"),
		"friends": (_lobby.get("_friends") as Array).duplicate(true),
		"chat": NetworkService.room_chat_log.entries_for(ROOM_ID).duplicate(true),
		"spectating": NetworkService.spectating,
		"spectate_room": NetworkService.spectate_room_id,
		"spectate_sid": NetworkService.spectate_sid,
		"spectate_state": NetworkService.spectate_state.duplicate(true),
	}


func _check_preserved(stage: String) -> void:
	_expect(_lobby.get_instance_id() == _instance_id, stage + "_same_instance", "same room scene")
	_expect(_snapshot() == _baseline, stage + "_room_state_unchanged", "room, seats, ready, invitations, names and history unchanged")


func _texts(node: Node) -> Array[String]:
	var values: Array[String] = []
	if node is Label or node is Button:
		values.append(str(node.get("text")))
	for child in node.get_children():
		values.append_array(_texts(child))
	return values


func _find_settings(node: Node) -> Control:
	if node.get_script() == SettingsScript:
		return node as Control
	for child in node.get_children():
		var found := _find_settings(child)
		if found != null:
			return found
	return null


func _stop_timers(node: Node) -> void:
	if node is Timer:
		(node as Timer).stop()
	for child in node.get_children():
		_stop_timers(child)


func _settle() -> void:
	for i in 4:
		await get_tree().process_frame


func _shot(name_text: String) -> void:
	if not _capture:
		return
	await RenderingServer.frame_post_draw
	var result := DirAccess.make_dir_recursive_absolute(_output_dir)
	_expect(result == OK, "capture_dir", _output_dir)
	if result != OK:
		return
	var path := _output_dir.path_join(name_text + ".png")
	result = get_viewport().get_texture().get_image().save_png(path)
	_expect(result == OK, "capture_" + name_text, path)
	print("ROOM_LOCALE_CAPTURE " + path)


func _expect(ok: bool, label: String, details: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		print("FAIL %s %s" % [label, details])
