extends Control
const Team := preload("res://scenes/menu/Team3v3Lobby.gd")
const Party := preload("res://scenes/menu/PartyLobby.gd")
var checks := 0
var failures := 0
func expect(value: bool, label: String) -> void:
	checks += 1
	if not value:
		failures += 1
		print("LOCALE_FAIL ",label)
func labels_under(node: Node) -> Array:
	var result: Array = []
	if node is Label or node is Button:
		result.append(node)
	for child in node.get_children():
		result.append_array(labels_under(child))
	return result
func _ready() -> void:
	call_deferred("_run")
func _run() -> void:
	LocaleManager.set_locale("zh")
	NetworkService.offline_selftest = true
	var lobby := Team.new()
	get_tree().root.add_child(lobby)
	lobby._toggle_dummy(1)
	lobby._render_online_friends([{"friend_code":"ABCDEFGH","player_name":"Name stays","online":false}])
	var party := Party.new()
	party.configure_preview("host")
	get_tree().root.add_child(party)
	await get_tree().process_frame
	var states: Array = lobby.get("_slot_states").duplicate()
	var snapshot: Dictionary = party.get("_room").duplicate(true)
	var queue_events := [0]
	party.queue_started.connect(func(_mode: String,_host: bool): queue_events[0] += 1)
	for language in ["en","zh","en","zh"]:
		LocaleManager.set_locale(language)
		var english: bool = language=="en"
		# Immediate checks, without awaiting network events or another round.
		expect(lobby._slot_status_lbls[1].text==("AI" if english else "假想敌"),"AI state "+language)
		expect(lobby._slot_status_lbls[2].text==("Empty" if english else "空位"),"empty state "+language)
		expect(lobby._slot_level_btns[1].text==("Normal" if english else "普通"),"AI level "+language)
		expect(lobby._slot_status_lbls[0].text==("Host" if english else "房主"),"host "+language)
		expect(lobby._start_lbl.text==("Start Game" if english else "开始游戏"),"start "+language)
		expect(lobby._friends_box.get_child(0).get_child_count()>0,"friends rendered")
		for screen in [lobby,party]:
			for control in labels_under(screen):
				if control.has_meta("room_locale_pair"):
					var pair: Array=control.get_meta("room_locale_pair")
					expect(control.text==pair[1 if english else 0],"bound "+control.name+" "+language)
		var friend_labels := labels_under(lobby._friends_box)
		var texts: Array=[]
		for label in friend_labels: texts.append(label.text)
		expect(("Offline" if english else "离线") in texts,"friend status "+language)
		expect("Name stays" in texts,"nickname retained")
		var spec= lobby.get("_spectator_panel")
		expect(spec.get("_title").text.begins_with("Spectators" if english else "观战席"),"spectators "+language)
		expect(lobby.get("_slot_states")==states,"seats retained")
		expect(party.get("_room")==snapshot,"party room retained")
		expect(queue_events[0]==0,"no queue emitted")
		await get_tree().process_frame
	NetworkService.team_active = true
	NetworkService.team_room_id = 577240
	NetworkService.team_local_slot = 0
	NetworkService.team_leader_slot = 0
	NetworkService.team_slot_states = ["player","dummy","empty","empty","empty","empty"]
	for language in ["en","zh"]:
		LocaleManager.set_locale(language)
		expect(lobby._room_id_lbl.text == (("Room ID: %d" if language=="en" else "房间 ID：%d") % 577240), "room ID online "+language)
		expect(NetworkService.team_room_id==577240,"room ID preserved")
	NetworkService.team_active = false
	expect(lobby.FRIENDS_PANEL_SIZE==Vector2(345,400),"current mobile panel")
	expect(party.FRIENDS_PANEL_SIZE==lobby.FRIENDS_PANEL_SIZE,"room sizes same")
	await get_tree().create_timer(2).timeout
	lobby.queue_free()
	party.queue_free()
	await get_tree().process_frame
	print("CHECK_RESULT name=room_locale_live status=%s checked=%d failures=%d allowed=0 stale=0" % ["PASS" if failures==0 else "FAIL", checks, failures])
	get_tree().quit(0 if failures==0 else 1)