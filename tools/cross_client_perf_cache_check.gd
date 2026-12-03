extends Node

# Cross-platform presentation checks. Values must follow current simulation and
# scene transforms; caches may only avoid redundant work between identical inputs.
const Harness := preload("res://tools/CheckHarness.gd")
const Renderer := preload("res://scenes/battle/BattleRenderer.gd")
const Vfx := preload("res://scenes/battle/BattleVfx.gd")
const PrepUI := preload("res://scenes/prep/PrepUI.gd")
const BarrierScene := preload("res://effects/battlefield/energy_barrier/EnergyBarrierSegment.tscn")

var _h: Harness

func _ready() -> void:
	_h = Harness.new("cross_client_perf_cache")
	_check_facing_invalidation()
	_check_snapshot_projection()
	_check_barrier_precision()
	_check_plate_ownership()
	_h.finish(get_tree())

func _fighter(id: String, team: String, pos: Vector2) -> Dictionary:
	return {"uid": id, "id": id, "team": team, "pos": pos,
		"hp": 100, "max_hp": 100, "alive": true, "def": {}}

func _expected_direction(renderer: Node, fighter: Dictionary, living: Array, here: Vector2) -> Vector2:
	var nearest: Dictionary = {}
	var best := INF
	for other in living:
		if str(other.uid) == str(fighter.uid) or str(other.team) == str(fighter.team):
			continue
		var distance: float = (fighter.pos as Vector2).distance_squared_to(other.pos)
		if distance < best:
			best = distance
			nearest = other
	if nearest.is_empty():
		return Vector2.ZERO
	var world: Vector3 = renderer._sim_to_world_pos(renderer._visual_sim_pos_for_fighter(nearest))
	var direction := Vector2(world.x, world.z) - here
	return direction.normalized() if direction.length() > 0.001 else Vector2.ZERO

func _check_facing_frame(renderer: Node, living: Array, label: String) -> void:
	renderer._begin_visual_frame(living)
	for fighter in living:
		for here in [Vector2.ZERO, Vector2(1.25, -0.5)]:
			var expected := _expected_direction(renderer, fighter, living, here)
			for repeated in 3:
				var actual: Vector2 = renderer._dir_to_nearest_enemy(here, fighter)
				_h.expect(actual == expected, "facing_" + label,
					"Facing changed for %s, repeat %d" % [fighter.uid, repeated])
	# An out-of-frame copy with the same id may have different raw position/team.
	# It must not reuse the live fighter's selected target.
	if not living.is_empty():
		var copy: Dictionary = living[0].duplicate(true)
		copy.pos = Vector2(720.0, 300.0)
		copy.team = "enemy"
		var expected := _expected_direction(renderer, copy, living, Vector2.ZERO)
		_h.expect(renderer._dir_to_nearest_enemy(Vector2.ZERO, copy) == expected,
			"foreign_dictionary_" + label, "A copied fighter reused stale facing")

func _check_facing_invalidation() -> void:
	var old_team_mode: bool = GameState.team_mode
	GameState.team_mode = false
	var renderer := Renderer.new()
	var player := _fighter("p", "player", Vector2(500, 260))
	var left := _fighter("left", "enemy", Vector2(480, 260))
	var right := _fighter("right", "enemy", Vector2(520, 260))
	var living: Array = [player, left, right]
	renderer._state = {"player": [player], "enemy": [left, right]}
	_check_facing_frame(renderer, living, "initial")
	_check_facing_frame(renderer, living, "unchanged")
	living = [player, right, left]
	_check_facing_frame(renderer, living, "equal_distance_reorder")
	right.pos = Vector2(600, 270)
	_check_facing_frame(renderer, living, "move")
	left.team = "player"
	_check_facing_frame(renderer, living, "team_conversion")
	left.team = "enemy"
	renderer._interp_prev_pos_by_id = {"left": Vector2(470, 240), "right": Vector2(590, 255)}
	for alpha in [0.0, 0.25, 0.5, 0.75, 1.0]:
		renderer._interp_alpha = alpha
		_check_facing_frame(renderer, living, "interpolation_%s" % alpha)
	living.erase(left)
	_check_facing_frame(renderer, living, "despawn")
	living.append(_fighter("summon", "enemy", Vector2(501, 261)))
	_check_facing_frame(renderer, living, "spawn")
	living = [player]
	_check_facing_frame(renderer, living, "no_enemy")
	renderer.reset_visual_position_state()
	_check_facing_frame(renderer, living, "reset")
	_h.expect(renderer._visual_world_pos_cache.is_empty(), "cache_scope",
		"A helper call retained world projections beyond a synchronous render pass")
	renderer.free()
	GameState.team_mode = old_team_mode

func _check_snapshot_projection() -> void:
	var vfx := Vfx.new()
	var scene := Node3D.new()
	add_child(scene)
	var stage := Node3D.new()
	scene.add_child(stage)
	var actor := Node3D.new()
	scene.add_child(actor)
	var names := ["FootAnchor", "CastAnchor", "HitAnchor", "HeadAnchor"]
	var keys := ["world_foot", "world_cast", "world_hit", "world_head"]
	var heights := [0.08, 0.82, 0.72, 1.45]
	for i in 4:
		var anchor := Node3D.new()
		anchor.name = names[i]
		anchor.position = Vector3(i * 0.13, heights[i], i * -0.17)
		actor.add_child(anchor)
	vfx._battle_3d_vfx_root = stage
	for step in 12:
		stage.transform = Transform3D(Basis.from_euler(Vector3(0.05, step * 0.1, -0.08)).scaled(
			Vector3(1.2, 0.9, 0.8)), Vector3(step * 0.1, -0.4, 0.3))
		actor.transform = Transform3D(Basis.from_euler(Vector3(0.0, step * 0.07, 0.0)),
			Vector3(1.3, 0.6, step * -0.15))
		var snapshot := {}
		vfx._write_snapshot_world_anchors(snapshot, actor, Vector2(500, 250), stage.global_transform.affine_inverse())
		for i in 4:
			var expected: Vector3 = vfx._unit_vfx_position_from_actor(actor, names[i], Vector2(500, 250), heights[i])
			_h.expect((snapshot[keys[i]] as Vector3).is_equal_approx(expected), "projection_%d_%d" % [step, i],
				"Snapshot anchor does not follow the current stage/actor transform")
	actor.get_node("CastAnchor").free()
	var snapshot := {}
	vfx._write_snapshot_world_anchors(snapshot, actor, Vector2(500, 250), stage.global_transform.affine_inverse())
	_h.expect((snapshot.world_cast as Vector3).is_equal_approx(
		vfx._unit_vfx_position_from_actor(actor, "CastAnchor", Vector2(500, 250), 0.82)),
		"missing_anchor", "Missing-anchor fallback changed")
	vfx._battle_3d_vfx_root = null
	vfx._write_snapshot_world_anchors(snapshot, actor, Vector2(500, 250), Transform3D.IDENTITY)
	for i in 4:
		_h.expect((snapshot[keys[i]] as Vector3).is_equal_approx(
			vfx._unit_vfx_position_from_actor(actor, names[i], Vector2(500, 250), heights[i])),
			"missing_root_%d" % i, "Missing-stage fallback changed")
	vfx._write_snapshot_world_anchors(snapshot, null, Vector2(500, 250), Transform3D.IDENTITY)
	for i in 4:
		_h.expect(snapshot[keys[i]] == vfx._unit_vfx_position_from_actor(null, names[i], Vector2(500, 250), heights[i]),
			"missing_actor_%d" % i, "Missing-actor fallback changed")
	scene.free()
	vfx.free()

func _check_barrier_precision() -> void:
	var barrier := BarrierScene.instantiate()
	var reference := Node3D.new()
	add_child(barrier)
	add_child(reference)
	barrier.set_process(false)
	for sample in [
		[Vector3.ZERO, Vector3(0.0, 0.0, 4.0)],
		[Vector3.ZERO, Vector3(0.0000001, 0.0, 4.0)],
		[Vector3.ZERO, Vector3(0.0000002, 0.0, 4.0)],
		[Vector3(1, 2, 3), Vector3(-1.5, 2.8, 4.5)],
		[Vector3(1, 2, 3), Vector3(1, 2, 3)],
		[Vector3.ZERO, Vector3(0.0, 0.0, -4.0)]
	]:
		var a: Vector3 = sample[0]
		var b: Vector3 = sample[1]
		reference.position = (a + b) * 0.5
		var span := b - a
		span.y = 0.0
		if span.length_squared() > 0.0001:
			reference.rotation.y = atan2(span.x, span.z)
		barrier.fit_between(a, b)
		_h.expect(barrier.transform == reference.transform, "barrier_precision",
			"Barrier skipped a small movement or changed its original transform")
		var before: Transform3D = barrier.transform
		barrier.fit_between(a, b)
		_h.expect(barrier.transform == before, "barrier_repeat", "Repeated fit changed barrier")
	barrier.free()
	reference.free()

func _check_plate_ownership() -> void:
	var ui := PrepUI.new()
	# Normal UI construction owns these eager panels; this focused fixture
	# keeps the screen detached, so give them a parent for deterministic cleanup.
	for property_name in ["_shop", "_synergy", "_stats", "_treasure", "_board_hud"]:
		var panel := ui.get(property_name) as Node
		if panel != null and panel.get_parent() == null:
			ui.add_child(panel)
	for path in [PrepUI.START_PLATE_PATH, PrepUI.ROUND_PLATE_PATH]:
		var first: StyleBoxTexture = ui._scaled_slice(path, 0.14, 150, 120)
		var second: StyleBoxTexture = ui._scaled_slice(path, 0.14, 90, 80)
		_h.expect(first != second and first.texture == second.texture,
			"plate_reuse", "Fixed texture should be shared while styles stay independent")
		_h.expect(is_equal_approx(first.texture_margin_left, 150 * 0.14) and is_equal_approx(second.texture_margin_left, 90 * 0.14),
			"plate_margins", "One control changed another control's slice margins")
		var original_image := first.texture.get_image().get_data()
		var resized: StyleBoxTexture = ui._scaled_slice(path, 0.2, 150, 120)
		_h.expect(resized.texture != first.texture and first.texture.get_image().get_data() == original_image,
			"plate_scale_ownership", "Changing the requested size mutated an earlier texture")
		var repeat: StyleBoxTexture = ui._scaled_slice(path, 0.2, 150, 120)
		_h.expect(resized.texture == repeat.texture, "plate_resized_reuse", "A stable resized texture was rebuilt")
	ui.free()
