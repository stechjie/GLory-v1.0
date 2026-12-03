extends Control
const Pets := preload("res://scripts/pets/PetService.gd")
class ShopProbe:
	extends "res://scenes/menu/ShopScreen.gd"
	func _ready() -> void:
		pass
class PrepProbe:
	extends "res://scenes/menu/PetScreen.gd"
	func _ready() -> void:
		pass
var checked := 0
var failures := 0
func expect(ok: bool, description: String) -> void:
	checked += 1
	if not ok:
		failures += 1
		print("SHOP_PET_FAIL ", description)
func labels(node: Node) -> Array:
	var found: Array = []
	if node is Label: found.append(node)
	for child in node.get_children(): found.append_array(labels(child))
	return found
func _ready() -> void:
	call_deferred("_run")
func _run() -> void:
	var shop := ShopProbe.new()
	add_child(shop)
	var prep := PrepProbe.new()
	add_child(prep)
	for language in ["zh", "en"]:
		LocaleManager.set_locale(language)
		for pet in Pets.all_pets():
			var id := str(pet.id)
			var item := {"id":id,"kind":"pet","grants":id,"_acquire":"draw"}
			var card: Control = shop._card(item)
			shop.add_child(card)
			card.position = Vector2(100,100)
			card.size = Vector2(320,340)
			var prep_card: Control = prep._build_card(id, false)
			prep_card.position = Vector2(600,100)
			prep.add_child(prep_card)
			for frame in range(3): await get_tree().process_frame
			var summary := card.find_child("PetSummary",true,false) as Label
			expect(summary != null, "shop summary "+id)
			expect(not summary.clip_text and summary.max_lines_visible == -1, "summary not clipped "+id)
			expect(summary.text_overrun_behavior == TextServer.OVERRUN_NO_TRIMMING, "no ellipsis "+id)
			expect(summary.tooltip_text.is_empty(), "no hover detail "+language+id)
			expect(summary.size.y >= summary.get_minimum_size().y, "wrapped height "+language+id)
			var same := false
			for label in labels(prep_card):
				if label.text == summary.text:
					same = true
					expect(label.size.y >= label.get_minimum_size().y, "preparation wrapped height "+language+id)
					expect(label.get_global_rect().end.y <= prep_card.get_global_rect().end.y, "preparation text inside card "+language+id)
			expect(same, "same preparation summary "+id)
			if id == "pet_monkey":
				expect(summary.text == ("每回合首次买棋子：几率免费复制 1 枚" if language == "zh" else "First buy each round: chance of a free copy"), "short monkey text")
			var image := card.find_child("PetSkillPreview",true,false) as Control
			for target in [image,summary]:
				var point: Vector2 = target.get_global_rect().get_center()
				for pressed in [true,false]:
					if target == image:
						var event := InputEventMouseButton.new()
						event.position = point
						event.global_position = point
						event.button_index = MOUSE_BUTTON_LEFT
						event.pressed = pressed
						get_viewport().push_input(event, true)
					else:
						var event := InputEventScreenTouch.new()
						event.position = point
						event.pressed = pressed
						get_viewport().push_input(event, true)
				await get_tree().process_frame
				expect(DialogService.open_count()==1, "one detail dialog "+language+id)
				var body := get_tree().root.find_child("DialogBody",true,false) as Label
				var detail := Pets.skill_detail_text(id)
				if detail.is_empty(): detail = Pets.effect_text(id)
				expect(body != null and body.text.contains(detail), "full detail text "+id)
				for request in DialogService.get("_pending").keys(): DialogService.close(str(request))
				await get_tree().process_frame
			card.queue_free()
			prep_card.queue_free()
			await get_tree().process_frame
	shop.queue_free()
	prep.queue_free()
	await get_tree().process_frame
	print("CHECK_RESULT name=shop_pet_summary status=%s checked=%d failures=%d allowed=0 stale=0" % ["PASS" if failures==0 else "FAIL", checked, failures])
	get_tree().quit(0 if failures==0 else 1)
