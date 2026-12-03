extends Control
const Pets := preload("res://scripts/pets/PetService.gd")
class PetProbe:
	extends "res://scenes/menu/PetScreen.gd"
	func _ready() -> void:
		_build_pet_tip()
class TeamProbe:
	extends "res://scenes/menu/Team3v3Lobby.gd"
	var host_allowed := true
	func _is_host_seat() -> bool:
		return host_allowed and super._is_host_seat()
var checked := 0
var failures := 0
func expect(ok: bool, name: String) -> void:
	checked += 1
	if not ok:
		failures += 1
		print("PET_AI_FAIL ",name)
func _ready() -> void:
	call_deferred("_run")
func _run() -> void:
	for language in ["zh","en"]:
		LocaleManager.set_locale(language)
		var screen := PetProbe.new()
		get_tree().root.add_child(screen)
		for entry in Pets.all_pets():
			var id := str(entry.id)
			screen._show_pet_tip(id,null)
			await get_tree().process_frame
			await get_tree().process_frame
			var tip: Panel = screen.get("_pet_tip")
			var style := tip.get_theme_stylebox("panel")
			for row in screen.get("_pet_tip_rows"):
				if not row.visible:
					continue
				expect(row.size.y + 0.1 >= row.get_minimum_size().y, language+id+" shaped height")
				expect(row.position.x >= style.get_content_margin(SIDE_LEFT) - 0.1,language+id+" left")
				expect(row.position.y >= style.get_content_margin(SIDE_TOP) - 0.1,language+id+" top")
				expect(row.get_rect().end.x <= tip.size.x - style.get_content_margin(SIDE_RIGHT) + 0.1,language+id+" right")
				expect(row.get_rect().end.y <= tip.size.y - style.get_content_margin(SIDE_BOTTOM) + 0.1,language+id+" bottom")
			expect(tip.get_global_rect().end.y <= get_viewport_rect().end.y - 11.0,language+id+" screen")
			print("PET_TIP_SIZE ",language," ",id," ",tip.size)
		screen.queue_free()
		await get_tree().process_frame
	NetworkService.offline_selftest = true
	NetworkService.team_active = false
	var lobby := TeamProbe.new()
	get_tree().root.add_child(lobby)
	await get_tree().process_frame
	for index in [1,3]:
		lobby._on_slot_ai(index)
		expect(lobby._slot_states[index]=="dummy","add AI")
		expect(not lobby._slot_ai_btns[index].visible,"remove minus AI")
		expect(lobby._slot_x_btns[index].visible,"X available")
		var hit: Button=lobby._slot_hit_btns[index]
		var center := Vector2(197.0/400.0,159.0/376.0)*hit.size
		var radius := Vector2(147.0/400.0,147.0/376.0)*hit.size
		for direction in [Vector2.ZERO,Vector2.UP,Vector2.DOWN,Vector2.LEFT,Vector2.RIGHT]:
			expect(hit._has_point(center+direction*radius*0.95),"circle edge clickable")
		expect(not hit._has_point(Vector2.ZERO),"outside circle ignored")
		lobby._on_slot_ai(index)
		expect(lobby._slot_states[index]=="dummy","hidden plus cannot remove AI")
		var click_at := hit.get_global_transform() * (center + Vector2.DOWN * radius * 0.95)
		for pressed in [true,false]:
			var event := InputEventMouseButton.new()
			event.position = click_at
			event.global_position = click_at
			event.button_index = MOUSE_BUTTON_LEFT
			event.pressed = pressed
			get_viewport().push_input(event, true)
		await get_tree().process_frame
		expect(ModalStack.has(lobby.AI_LEVEL_MODAL_ID),"whole seat opens level picker")
		var master := get_tree().root.find_child("Choice_5",true,false) as Button
		expect(master!=null,"level choice exists")
		if master!=null: master.pressed.emit()
		expect(lobby._ai_level_of(index)==5,"level selection applied")
		lobby.host_allowed=false
		click_at = hit.get_global_transform() * (center + Vector2.DOWN * radius * 0.95)
		for pressed in [true,false]:
			var event := InputEventMouseButton.new()
			event.position = click_at
			event.global_position = click_at
			event.button_index = MOUSE_BUTTON_LEFT
			event.pressed = pressed
			get_viewport().push_input(event, true)
		await get_tree().process_frame
		expect(not ModalStack.has(lobby.AI_LEVEL_MODAL_ID),"non-host cannot edit")
		lobby.host_allowed=true
		lobby._slot_x_btns[index].pressed.emit()
		expect(lobby._slot_states[index]=="empty","X removes AI")
		expect(lobby._slot_ai_btns[index].visible,"empty seat plus restored")
	await get_tree().create_timer(3).timeout
	lobby.queue_free()
	await get_tree().process_frame
	print("CHECK_RESULT name=pet_ai_ui status=%s checked=%d failures=%d allowed=0 stale=0" % ["PASS" if failures==0 else "FAIL",checked,failures])
	get_tree().quit(0 if failures==0 else 1)