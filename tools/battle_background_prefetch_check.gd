extends SceneTree

# Exercises the same compiled production methods on desktop, where the normal
# _ready platform gate stays closed. No server, device or account is required.
var failures: Array[String] = []
var prep
var arena
var assets
var catalog
var game
var net
var path := ""
var checks := 0

func _initialize() -> void:
	_run.call_deferred()

func _check(ok: bool, name: String) -> void:
	checks += 1
	if not ok:
		failures.append(name)
		printerr("BG_PREFETCH_FAILURE ", name)

func _reset_player() -> void:
	game.round_index = 6
	game.team_mode = true
	game.tutorial_mode = false
	game.run_nonce = "fixed-bg-handoff"
	net.team_room_id = 0
	net.spectate_room_id = 0
	net.team_active = true
	net.team_replay = {"kind":"pvp"}
	prep.spectator_view = false

func _start_and_wait() -> WeakRef:
	_reset_player()
	prep._start_battle_background_prefetch()
	var loader = prep._background_loader
	_check(loader != null,"started")
	if loader == null:
		return null
	prep._start_battle_background_prefetch()
	_check(prep._background_loader == loader,"deduplicated")
	for i in 500:
		if loader.resources.has(path): break
		await process_frame
	_check(loader.resources.keys() == [path],"requested only the current background")
	return weakref(loader.resources[path]) if loader.resources.has(path) else null

func _drained() -> bool:
	for i in 500:
		await process_frame
		if not ResourceLoader.has_cached(path) and ResourceLoader.load_threaded_get_status(path) == ResourceLoader.THREAD_LOAD_INVALID_RESOURCE:
			return true
	return false

func _run() -> void:
	await process_frame
	for n in ["AccountManager","NetworkService","RealtimeService","AnalyticsService","ChatService","AnnouncementService","MailService","VoiceService","VoiceClipService","PerfLog"]:
		root.get_node(n).process_mode = Node.PROCESS_MODE_DISABLED
	root.get_node("DeviceHarness").set("_active",true)
	root.get_node("AnalyticsService").set("_enabled",false)
	game=root.get_node("GameState")
	net=root.get_node("NetworkService")
	net.offline_selftest=true
	root.get_node("DataRegistry").load_all()
	load("res://scripts/qa/FixedBattleFixture.gd").setup_match_state(6,20260807)
	game.claimed_treasure_rounds.append(5)
	game.last_harvest_round=6
	prep=load("res://scenes/prep/PrepScreen.tscn").instantiate()
	_reset_player()
	root.add_child(prep)
	for i in 600:
		await process_frame
		if prep._battle_ui_ready: break
	_check(prep._battle_ui_ready,"real prep ready")
	_check(OS.has_feature("ios") or prep._background_loader == null,"desktop ready gate does not prefetch")
	assets=load("res://scripts/assets/BattleAssetService.gd")
	catalog=load("res://scripts/assets/BattleBackgroundCatalog.gd")
	arena=load("res://scenes/battle/BattleArena.gd").new()
	arena._kind="team"
	path=arena._battlefield_base_path()
	_check(path.ends_with("sanctuary_snow.png"),"same map as real phone fixture")
	for mode in ["room_change_same_texture","round_change","wrong_biome","spectator","disconnected","ready","same_room_reconnect"]:
		var weak := await _start_and_wait()
		if weak == null: break
		match mode:
			"room_change_same_texture":
				for id in range(1,200):
					if catalog.path_for("pvp",6,game.FINAL_ROUND,"room:%d"%id)==path:
						net.team_room_id=id
						break
				_check(net.team_room_id>0,"found same texture in different room")
			"round_change": game.round_index+=1
			"wrong_biome": net.team_replay={"kind":"pve"}
			"spectator": net.spectate_room_id=7
			"disconnected": net.team_active=false
			"same_room_reconnect":
				net.team_active=false
				net.shared_seed+=1
				net.team_active=true
		var id_before:int=weak.get_ref().get_instance_id()
		prep._handoff_battle_background()
		var keep:bool=mode in ["ready","same_room_reconnect"]
		_check(assets._runtime_resources.has(path)==keep,"lease "+mode)
		if keep:
			arena._battlefield_2_5d_root=Node2D.new()
			var sprite:Sprite2D=arena._add_battlefield_sprite("BaseBackground",arena._battlefield_base_path(),0)
			_check(sprite.texture.get_instance_id()==id_before,"arena exact texture "+mode)
			arena._battlefield_2_5d_root.free()
		assets.release_owner(assets.OWNER_BATTLE)
		_check(await _drained() and weak.get_ref()==null,"drop and drain "+mode)
	for mode in ["single","tutorial","watch","offline"]:
		_reset_player()
		match mode:
			"single": game.team_mode=false
			"tutorial":game.tutorial_mode=true
			"watch":prep.spectator_view=true
			"offline":net.team_active=false
		prep._start_battle_background_prefetch()
		_check(prep._background_loader==null,"fallback "+mode)
	_reset_player()
	prep._start_battle_background_prefetch()
	prep._handoff_battle_background()
	_check(not assets._runtime_resources.has(path),"incomplete handoff uses normal load")
	_check(await _drained(),"incomplete request eventually drained")
	_reset_player()
	prep._start_battle_background_prefetch()
	var weak_loader: WeakRef = weakref(prep._background_loader)
	prep.free()
	_check(await _drained() and weak_loader.get_ref()==null,"destroy prep while read in flight")
	arena.free()
	print("BATTLE_BACKGROUND_PREFETCH_CHECK ",JSON.stringify({"checks":checks,"failures":failures}))
	quit(0 if failures.is_empty() else 2)
