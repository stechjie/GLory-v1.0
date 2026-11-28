extends Node

# Cache invalidation gate: stationary reuse must not lose tiny movement,
# camera/parent changes, new model meshes, strength changes or the fade lifecycle.
const CheckHarness := preload("res://tools/CheckHarness.gd")
const SetBody := preload("res://scenes/prep/effects/PrepSetBody3D.gd")
var _h: CheckHarness

func _ready() -> void:
	_h = CheckHarness.new("prep_set_body_cache")
	for category in ["attack", "control", "element", "money"]:
		_check_category(category)
	_h.finish(get_tree())

func _mesh(parent: Node3D, node_name: String) -> MeshInstance3D:
	var mesh := MeshInstance3D.new()
	mesh.name = node_name
	mesh.mesh = BoxMesh.new()
	parent.add_child(mesh)
	return mesh

func _check_category(category: String) -> void:
	var viewport := SubViewport.new()
	viewport.own_world_3d = true
	viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	add_child(viewport)
	var parent := Node3D.new()
	viewport.add_child(parent)
	var camera := Camera3D.new()
	viewport.add_child(camera)
	camera.make_current()
	var actor := Node3D.new()
	parent.add_child(actor)
	var body := _mesh(actor, "Body")
	var foreign := _mesh(actor, "Foreign")
	var foreign_material := StandardMaterial3D.new()
	foreign.material_overlay = foreign_material
	var aura := Node3D.new()
	aura.name = "FourStarAura"
	actor.add_child(aura)
	var aura_mesh := _mesh(aura, "Effect")
	var effect := SetBody.new()
	effect.category = category
	parent.add_child(effect)
	effect.setup(actor, 1.0, 1.0)
	effect.set_process(false)
	effect.set_start(0.0, true)
	effect._process(0.0)
	var has_overlay := category in ["attack", "control"]
	_h.expect((body.material_overlay == effect._overlay) == has_overlay, category + "_overlay", "Only the two body-overlay styles may attach a material.")
	_h.expect(foreign.material_overlay == foreign_material and aura_mesh.material_overlay == null, category + "_ownership", "Foreign and aura materials must remain untouched.")
	if effect._emblem != null:
		var initial := Vector3(0.0, 0.62, -0.70) if category == "attack" else Vector3(0.0, 0.80, -0.45)
		_h.expect(effect._emblem.position == initial, category + "_initial_offset", "The initial camera-facing offset changed.")
		var old_position := effect._emblem.position
		camera.rotate_y(PI * 0.5)
		effect._process(0.0)
		_h.expect(effect._emblem.position != old_position, category + "_camera_changed", "The cached emblem must follow a changed camera direction.")
		old_position = effect._emblem.position
		parent.rotate_y(PI * 0.5)
		effect._process(0.0)
		_h.expect(effect._emblem.position != old_position, category + "_basis_changed", "The cached emblem must follow a changed parent basis.")
		camera.free()
		effect._process(0.0)
		_h.expect(effect._emblem.position == Vector3(0.0, initial.y, 0.0), category + "_camera_removed", "Removing the camera must clear the backward offset.")

	actor.position = Vector3(0.0000001, 0.0, 0.0)
	parent.scale = Vector3(1.0, 1.5, 1.0)
	effect.set_strength(0.4)
	effect._process(0.0)
	_h.expect(effect.position == actor.position, category + "_tiny_motion", "Sub-epsilon actor movement must not be discarded.")
	if has_overlay:
		_h.expect(effect._overlay.get_shader_parameter("center_world") == actor.global_position, category + "_center", "World-center cache did not invalidate.")
		_h.expect(effect._overlay.get_shader_parameter("height_world") == 1.5, category + "_height", "World-height cache did not invalidate.")
		_h.expect(effect._overlay.get_shader_parameter("strength") == 0.4, category + "_strength", "Strength cache did not invalidate.")
	if effect._emblem_mat != null:
		_h.expect(effect._emblem_mat.get_shader_parameter("fade") == 0.4, category + "_emblem_strength", "Emblem opacity must incorporate changed strength.")

	var async_mesh := _mesh(actor, "AsyncModel")
	effect._process(0.51)
	_h.expect((async_mesh.material_overlay == effect._overlay) == has_overlay, category + "_async_model", "The existing discovery cadence must attach asynchronously added meshes.")
	var replacement := Node3D.new()
	parent.add_child(replacement)
	var new_body := _mesh(replacement, "NewBody")
	replacement.position = Vector3(0.1, 0.2, 0.3)
	var original_age := effect._age
	effect.retarget(replacement)
	effect._process(0.0)
	_h.expect(effect._age == original_age and effect.position == replacement.position, category + "_retarget", "Retargeting must preserve effect age and follow the replacement.")
	_h.expect(body.material_overlay == null and foreign.material_overlay == foreign_material, category + "_detach", "Retargeting must clear only this effect's old overlay.")
	_h.expect((new_body.material_overlay == effect._overlay) == has_overlay, category + "_new_overlay", "The replacement actor lost its overlay.")

	effect.set_start(0.2, false)
	effect._process(0.0)
	_check_fade(effect, has_overlay, 0.0, category + "_delay")
	effect._process(0.375)
	_check_fade(effect, has_overlay, 0.5, category + "_fade_in")
	effect.set_start(0.0, true)
	effect._process(0.0)
	effect.stop()
	effect._process(0.125)
	_check_fade(effect, has_overlay, 0.5, category + "_fade_out")
	effect._process(0.125)
	_h.expect(effect.is_queued_for_deletion(), category + "_stop", "The original fade-out duration must still end the effect.")
	viewport.free()

func _check_fade(effect: Node3D, has_overlay: bool, expected: float, code: String) -> void:
	var material: ShaderMaterial = effect._overlay if has_overlay else (effect._vortex_mat if effect._vortex_mat != null else effect._coin_mat)
	_h.expect(is_equal_approx(float(material.get_shader_parameter("fade")), expected), code, "Visible material opacity changed.")
	if effect._emblem_mat != null:
		_h.expect(is_equal_approx(float(effect._emblem_mat.get_shader_parameter("fade")), expected * 0.4), code + "_emblem", "Emblem fade must preserve the same strength.")
