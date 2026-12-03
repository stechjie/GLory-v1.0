extends Node
## Run with: godot --headless --path . res://tools/four_star_sync_cache_check.tscn
## Covers presentation state and overlay ownership across model/visibility changes.
const Aura := preload("res://effects/vfx3d/modules/FourStarAuraV3_3D.gd")

var _checks := 0
var _prep_integration := "unavailable in minimal harness"
var _failures: Array[String] = []

func _ready() -> void:
	_run()
	_run_prep_integration()
	# Rebuilds queue old GPU presentation nodes for deletion. Let those queues
	# and their resource releases complete before the test process exits.
	await get_tree().process_frame
	await get_tree().process_frame
	print("FOUR_STAR_SYNC_CACHE_CHECK checks=%d failures=%d prep_integration=%s" % [_checks, _failures.size(), _prep_integration])
	for failure in _failures:
		push_error(failure)
	get_tree().quit(0 if _failures.is_empty() else 1)

func _check(value: bool, description: String) -> void:
	_checks += 1
	if not value:
		_failures.append(description)

func _make_mesh(parent: Node3D, label: String) -> MeshInstance3D:
	var mesh := MeshInstance3D.new()
	mesh.name = label
	mesh.mesh = BoxMesh.new()
	parent.add_child(mesh)
	return mesh

func _run() -> void:
	var actor := Node3D.new()
	add_child(actor)
	var meshes: Array[MeshInstance3D] = []
	var shadow := _make_mesh(actor, "ContactShadow3D")
	for i in 12:
		meshes.append(_make_mesh(actor, "Body%d" % i))
	var fitted := Transform3D(Basis.from_euler(Vector3(0.1, 0.2, -0.1)).scaled(Vector3(0.35, 0.40, 0.32)),
		Vector3(0.03, -0.002, 0.01))
	var aura: Node3D = Aura.sync(actor, 2, "sky", 1.0, false, fitted, true)
	_check(aura != null, "active state creates an aura")
	_check(aura.transform == fitted, "fitted transform is applied without losing rotation/nonuniform scale")
	aura.attach_rim(actor)
	_check(aura.rim_meshes.size() == 8, "rim is limited to eight meshes")
	_check(_tree_listeners_for(aura) == 1, "active prep aura has one structural listener")
	_check(shadow.material_overlay == null, "shadow is excluded")
	for i in 12:
		_check((meshes[i].material_overlay == aura.rim_material) == (i < 8), "stable traversal selection %d" % i)
	var ring: Node3D = aura.ring
	var column: Node3D = aura.column
	var rim: Material = aura.rim_material
	var first_particles: Array = aura.particles.duplicate()
	for i in 30:
		Aura.sync(actor, 2, "sky", 1.0, false, fitted, false)
		aura.attach_rim(actor)
	_check(aura.transform == fitted and not aura.visible, "held aura retains its fitted transform and stays hidden")
	_check(aura.ring == ring and aura.column == column and aura.rim_material == rim, "stable sync preserves geometry/material identity")
	_check(aura.particles == first_particles, "stable sync preserves particle nodes")
	for particle in aura.particles:
		_check(particle.emitting, "held aura preserves legacy particle emission")
	Aura.sync(actor, 2, "sky", 1.0, false, fitted, true)
	_check(aura.visible, "hold release shows aura")

	actor.move_child(meshes[11], 0)
	aura.attach_rim(actor)
	_check(meshes[11].material_overlay == rim and meshes[7].material_overlay == null, "existing child reorder invalidates cached traversal")
	actor.move_child(meshes[11], actor.get_child_count() - 1)
	aura.attach_rim(actor)
	_check(meshes[11].material_overlay == null and meshes[7].material_overlay == rim, "restored child order recovers selection")

	meshes[0].hide()
	aura.attach_rim(actor)
	_check(meshes[0].material_overlay == null and meshes[8].material_overlay == rim, "hidden action mesh releases its slot")
	meshes[0].show()
	aura.attach_rim(actor)
	_check(meshes[0].material_overlay == rim and meshes[8].material_overlay == null, "visible action mesh recovers traversal priority")
	var foreign := StandardMaterial3D.new()
	meshes[2].material_overlay = foreign
	aura.attach_rim(actor)
	_check(meshes[2].material_overlay == foreign and meshes[8].material_overlay == rim, "foreign overlay is not overwritten")
	meshes[2].material_overlay = null
	aura.attach_rim(actor)
	_check(meshes[2].material_overlay == rim and meshes[8].material_overlay == null, "released foreign slot is recovered")

	var async_mesh := _make_mesh(actor, "AsyncBody")
	actor.move_child(async_mesh, 0)
	aura.attach_rim(actor)
	_check(async_mesh.material_overlay == rim and meshes[7].material_overlay == null, "new async model mesh participates immediately")
	async_mesh.free()
	aura.attach_rim(actor)
	_check(meshes[7].material_overlay == rim and aura.rim_meshes.size() == 8, "freed model mesh is safely replaced")
	var nested := Node3D.new()
	actor.add_child(nested)
	actor.move_child(nested, 0)
	var nested_mesh := _make_mesh(nested, "NestedAsyncBody")
	aura.attach_rim(actor)
	_check(nested_mesh.material_overlay == rim and meshes[7].material_overlay == null, "nested async mesh invalidates discovery")
	nested_mesh.name = "GroundShadow3D"
	aura.attach_rim(actor)
	_check(nested_mesh.material_overlay == null and meshes[7].material_overlay == rim, "renamed excluded mesh releases overlay")
	nested_mesh.name = "NestedAsyncBody"
	aura.attach_rim(actor)
	_check(nested_mesh.material_overlay == rim, "renamed body is eligible again")
	nested.hide()
	aura.attach_rim(actor)
	_check(nested_mesh.material_overlay == null, "ancestor visibility is rechecked without structural changes")
	nested.show()
	aura.attach_rim(actor)
	_check(nested_mesh.material_overlay == rim, "ancestor show recovers overlay")
	var other_actor := Node3D.new()
	add_child(other_actor)
	nested.reparent(other_actor)
	aura.attach_rim(actor)
	_check(nested_mesh.material_overlay == null and meshes[7].material_overlay == rim, "reparented mesh leaves prior ownership")
	aura.attach_rim(other_actor)
	_check(nested_mesh.material_overlay == rim and meshes[0].material_overlay == null, "actor switch rediscovers and releases prior actor")
	aura.attach_rim(actor)
	_check(nested_mesh.material_overlay == null and meshes[0].material_overlay == rim, "actor switch back restores original ownership")
	other_actor.free()
	remove_child(actor)
	aura.attach_rim(actor)
	_check(aura.rim_meshes.size() == 8, "detached actor retains legacy effective-visibility selection")
	var detached_mesh := _make_mesh(actor, "DetachedNewBody")
	actor.move_child(detached_mesh, 0)
	aura.attach_rim(actor)
	_check(detached_mesh.material_overlay == rim, "detached model insertion is rediscovered without tree signals")
	add_child(actor)
	aura.attach_rim(actor)
	_check(detached_mesh.material_overlay == rim and meshes[7].material_overlay == null, "reentered actor rediscovers detached model changes")
	detached_mesh.free()
	aura.attach_rim(actor)
	actor.hide()
	aura.attach_rim(actor)
	_check(aura.rim_meshes.is_empty(), "hidden actor releases all overlays")
	actor.show()
	aura.attach_rim(actor)
	_check(aura.rim_meshes.size() == 8, "shown actor reacquires overlays")

	meshes[0].material_overlay = foreign
	Aura.sync(actor, 0, "sky")
	_check(not aura.visible and aura.rim_meshes.is_empty(), "deactivation hides and releases owned overlays")
	_check(_tree_listeners_for(aura) == 0, "inactive aura does not observe unrelated scene changes")
	_check(meshes[0].material_overlay == foreign, "deactivation preserves another effect's overlay")
	for particle in aura.particles:
		_check(not particle.emitting, "deactivation stops emission")
	Aura.sync(actor, 0, "sky")
	_check(meshes[0].material_overlay == foreign, "repeated deactivation preserves foreign overlay")
	meshes[0].material_overlay = null
	for affinity in ["sky", "land", "ren"]:
		for battle in [false, true]:
			Aura.sync(actor, 2, affinity, 1.0, battle, fitted, true)
			aura.attach_rim(actor)
			_check(aura.element == affinity and aura.in_battle == battle, "element/battle reconfiguration")
			_check(aura.transform == fitted and aura.visible, "reconfiguration keeps final presentation transform")
			_check(aura.rim_meshes.size() == 8 and meshes[0].material_overlay == aura.rim_material, "rebuild reattaches current rim material")
			_check(_tree_listeners_for(aura) == (0 if battle else 1), "battle setup avoids a permanent tree listener")
			_check(aura.rim_material.render_priority == (0 if battle else 10), "battle/prep rim priority")
			for particle in aura.particles:
				_check(particle.emitting, "reconfiguration resumes particles")
	aura.configure("ren", 0.75, true)
	_check(aura.scale == Vector3.ONE * 0.75 and aura.visible, "existing height-only API is retained")
	Aura.sync(actor, 2, "unknown", 1.0, false, fitted)
	_check(not aura.visible and aura.rim_meshes.is_empty(), "invalid affinity deactivates")
	var empty_actor := Node3D.new()
	add_child(empty_actor)
	_check(Aura.sync(empty_actor, 0, "sky") == null, "inactive state does not allocate")
	_check(Aura.sync(empty_actor, 2, "unknown") == null, "invalid affinity does not allocate")
	actor.free()
	empty_actor.free()

func _tree_listeners_for(node: Node) -> int:
	var count := 0
	for connection in get_tree().tree_changed.get_connections():
		var callback: Callable = connection.callable
		if callback.get_object() == node:
			count += 1
	return count

func _run_prep_integration() -> void:
	# The standalone presentation harness intentionally has no account/game
	# autoloads. In the real client this exercises the actual prep call site,
	# including ordinary and asynchronously centered actors without fit metadata.
	if get_node_or_null("/root/GameState") == null:
		return
	var board_script: Script = load("res://scenes/prep/PrepBoardModels.gd")
	var board: Node = board_script.new()
	# PrepShared constructs these panels before the screen builds its UI. This
	# focused fixture never builds that UI, so explicitly give the detached
	# board ownership; board.free() must release its preconstructed panels too.
	for panel in [board._shop, board._synergy, board._stats, board._treasure, board._board_hud]:
		if panel.get_parent() == null:
			board.add_child(panel)
	var actor := Node3D.new()
	add_child(actor)
	_make_mesh(actor, "Body")
	var cell := {"uid":"four-star-sync-boundary", "star":1, "def":{"element":"sky"}, "is_mercenary":true}
	board._sync_four_star_actor(actor, cell)
	_check(actor.get_node_or_null(Aura.NODE_NAME) == null and not actor.has_meta("four_star_aura_v2_transform"), "ordinary actor without metadata does not allocate an aura")
	cell.star = 4
	cell.is_mercenary = false
	board._sync_four_star_actor(actor, cell)
	var aura := actor.get_node_or_null(Aura.NODE_NAME) as Node3D
	_check(aura != null and not actor.has_meta("four_star_aura_v2_transform"), "four-star actor can wait for asynchronous centering without fit metadata")
	actor.set_meta("prep_model_centered", true)
	board._sync_four_star_actor(actor, cell)
	_check(actor.has_meta("four_star_aura_v2_transform"), "first centered sync records fitted transform")
	var fitted: Transform3D = aura.transform
	board._sync_four_star_actor(actor, cell)
	_check(aura.transform == fitted and aura.visible, "cached real prep sync preserves fitted presentation")
	board._four_star_hold_uids[cell.uid] = true
	board._sync_four_star_actor(actor, cell)
	_check(aura.transform == fitted and not aura.visible, "real prep upgrade hold applies final visibility")
	board._four_star_hold_uids.erase(cell.uid)
	board._sync_four_star_actor(actor, cell)
	_check(aura.visible and aura.transform == fitted, "real prep hold release restores visibility")
	actor.free()
	board.free()
	_prep_integration = "passed"
