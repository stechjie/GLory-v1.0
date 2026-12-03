extends Node
const Harness := preload("res://tools/CheckHarness.gd")
const Hud := preload("res://effects/runtime/presentation/BattleCombatFeedback.gd")
const Sim := preload("res://scripts/battle/BattleSimulator.gd")
const Burst := preload("res://effects/vfx3d/modules/VFXCoinBurst3D.gd")
const LaneBurst := preload("res://effects/vfx3d/modules/VFXLaneClearBurst3D.gd")
const Ronin := preload("res://effects/vfx3d/frameronin/FrameRoninImpactMeshes.gd")
const Quality := preload("res://effects/vfx3d/core/VFXQualityBudget.gd")
var h: RefCounted

func _ready() -> void:
	call_deferred("run")

func run() -> void:
	h = Harness.new("coin_damage")
	var hud := Hud.new()
	add_child(hud)
	hud.size = Vector2(1600,720)
	for index in range(6):
		var value := int(Hud.DAMAGE_TIERS[index])
		h.expect(Hud.damage_tier(value - 1) == index, "below_%d" % index, "Below threshold must retain prior tier")
		h.expect(Hud.damage_tier(value) == index + 1, "at_%d" % index, "Exact threshold must advance")
		hud.show_damage(value, false)
		h.expect(hud._damage_total == value and hud._damage_title.text.to_upper() == "DAMAGE", "label_%d" % index, "Shows authoritative total")
	for round_number in [1, 10, 11]:
		var thresholds: Array = Hud.EARLY_DAMAGE_TIERS if round_number <= 10 else Hud.DAMAGE_TIERS
		for index in range(thresholds.size()):
			var threshold := int(thresholds[index])
			h.expect(Hud.damage_tier(threshold-1,round_number)==index and Hud.damage_tier(threshold,round_number)==index+1,"round_%d_tier_%d" % [round_number,index],"Round-specific thresholds have exact boundaries")
	hud.show_damage(10000,false,10)
	h.expect(hud._current_tier == 4,"round10_top","Round 10 uses early cap")
	hud.show_damage(10000,false,11)
	h.expect(hud._current_tier == 1,"round11_switch","Same total is restyled at round 11")
	hud.show_damage(640001, false)
	h.expect(Hud.damage_tier(640001) == 6 and hud._damage_total == 640001, "visual_cap", "Only artwork is capped")
	hud.show_damage(32000000,false)
	var number_font := hud._damage_label.get_theme_font("font")
	var rendered_width := number_font.get_string_size(hud._damage_label.text,HORIZONTAL_ALIGNMENT_LEFT,-1,hud._damage_label.get_theme_font_size("font_size")).x
	h.expect(hud._damage_total == 32000000 and rendered_width <= hud._damage_label.size.x,"large_total_fits","Full totals beyond the last tier fit the reserved width")
	hud.show_damage(10000,true)
	hud.show_damage(0,false)
	var silent := true
	for ink in hud._ink_materials:
		silent = silent and is_zero_approx(float(ink.get_shader_parameter("promotion")))
	h.expect(silent,"silent_letter_reflection","Silent replay seek stops letter-face reflection as well as the outer flare")
	h.expect(hud._damage_label.mouse_filter == Control.MOUSE_FILTER_IGNORE, "input_transparent", "HUD cannot block input")
	hud.show_damage(30, false)
	h.expect(not hud._fire.visible and hud._damage_total == 30, "seek_absolute", "Seek replaces total and removes higher fire")
	# 11.16 常驻特效层：强度跟档位走（前 10 回合 4 档映射到满档 6），静默 seek 不留升档冲击，掉回 0 档整层收起。
	h.expect(not hud._aura.visible and hud._damage_label.scale == Vector2.ONE, "aura_off_below_first_tier", "Below the first tier the persistent aura is hidden and digits rest at 1.0")
	var aura_levels: Array = []
	for value in Hud.DAMAGE_TIERS:
		hud.show_damage(int(value), false, 11)
		aura_levels.append(float(hud._aura_material.get_shader_parameter("level")))
	h.expect(aura_levels == [1.0, 2.0, 3.0, 4.0, 5.0, 6.0] and hud._aura.visible, "aura_level_per_tier", "Every tier raises the persistent aura level by one")
	h.expect(hud._damage_label.scale == Vector2.ONE * Hud.MAX_REST_SCALE and hud._damage_depth.scale == hud._damage_label.scale, "aura_top_rest_scale", "Top tier keeps both digit layers enlarged at rest")
	hud.show_damage(10000, false, 10)
	h.expect(is_equal_approx(float(hud._aura_material.get_shader_parameter("level")), Hud.MAX_LEVEL), "aura_early_cap", "Round 1-10 top tier maps to the full aura")
	hud.show_damage(0, false, 11)
	hud.show_damage(320000, true, 11)
	var punch_live := float(hud._aura_material.get_shader_parameter("punch")) < 1.0 or not Hud.Presentation.flash_allowed()
	var plate_rest: Vector2 = hud._shake_base[0]
	hud.show_damage(320000 + 1, false, 11)
	h.expect(punch_live and is_equal_approx(float(hud._aura_material.get_shader_parameter("punch")), 1.0) and hud._plate.position == plate_rest,
		"aura_silent_seek", "Promotion starts a punch; a silent seek ends the punch and returns the plaque to rest")
	h.expect(hud._aura.mouse_filter == Control.MOUSE_FILTER_IGNORE and hud._aura.get_index() < hud._plate.get_index(), "aura_behind_plate", "Aura sits behind the plaque and cannot block input")
	hud.show_damage(30, false)
	h.expect(not hud._aura.visible, "aura_seek_absolute", "Seek back below the first tier removes the aura")
	var state := {"kind":"pve", "elapsed":1.0, "player":[], "enemy":[], "visual_events":[], "unit_stats":{
		"a":{"owner_slot":0,"team":"player","group":"player","damage_dealt":100},
		"dead":{"owner_slot":0,"team":"player","group":"player","damage_dealt":200},
		"ally":{"owner_slot":1,"team":"player","group":"player","damage_dealt":900},
		"boss":{"owner_slot":0,"team":"enemy","group":"boss","damage_dealt":999}}, "element_damage_by_slot":{0:50}}
	var frames: Array = []
	Sim._replay_capture_frame(state, frames, [])
	h.expect(state._replay_slot_damage == [[350,900,0,0,0,0]], "owner_snapshot", "Snapshot includes dead units/elements, excludes boss and separates teammates")
	h.expect(frames.size() == 1 and frames[0].is_empty(), "frames_unchanged", "Presentation snapshot does not add unit frame columns")
	var fx := Burst.new()
	add_child(fx)
	fx.play_burst(Vector3.ZERO,0.0,Vector3.RIGHT,Color.RED,"normal",true)
	h.expect(fx.get_node_or_null("GoldCoins") is MultiMeshInstance3D, "coin_mesh", "Real flat coin batch exists")
	h.expect(fx.find_children("BurstShards*","MultiMeshInstance3D",true,false).size()==3, "layered_shards", "Three thin fragment batches")
	h.expect(fx.get_node_or_null("GoldShortTrails") is MultiMeshInstance3D,"gold_trails","Short impact trails are batched")
	for preset in [81,85]:
		var poses: Array[ArrayMesh] = Ronin.frames(preset)
		h.expect(poses[0] == Ronin.frames(preset)[0],"ronin_cache_%d" % preset,"Repeated deaths reuse imported geometry")
		h.expect(poses[-1].get_aabb().size.x > poses[0].get_aabb().size.x,"ronin_growth_%d" % preset,"Fatal-hit outline grows rather than staying a static badge")
	var saved_quality := Quality.tier
	Quality.tier = Quality.Tier.LOW
	var low := Burst.new()
	add_child(low)
	low.play_burst(Vector3.ZERO,0.0,Vector3.ZERO,Color.RED,"normal",true)
	h.expect(low.get_node_or_null("GoldImpactCore") == null and low.get_node_or_null("GoldCoins") != null,"low_flash_gate","Low tier retains coins without the bright imported accent")
	Quality.tier = saved_quality
	var wave := LaneBurst.new()
	add_child(wave)
	var bounds := Rect2(-1.5,-3.0,3.0,6.0)
	wave.play_clear(Vector3(1.0,0.0,2.5),bounds)
	var plane := wave.get_node("LaneClippedWave") as MeshInstance3D
	h.expect(plane.mesh.size == bounds.size and plane.position.x == 0.0 and plane.position.z == 0.0,"lane_bounds","Wave geometry remains inside the supplied lane")
	var origin: Vector2 = plane.material_override.get_shader_parameter("origin_uv")
	h.expect(origin.is_equal_approx(Vector2(2.5/3.0,5.5/6.0)),"wave_origin","Wave originates at final enemy rather than lane center")
	# 11.14：第 21 回合横路 + 皮肤扫光。光幕沿 x 推、转 90°；每种皮肤都能起扫光，块照样 1.05 秒内释放。
	# 12-03 加 bubble（珊瑚）。
	var sweeps: Array = []
	for kind in ["fire", "petal", "frost", "wisp", "bubble"]:
		var swept := LaneBurst.new()
		add_child(swept)
		swept.play_clear(Vector3(1.0,0.0,0.0),Rect2(-3.0,-1.0,6.0,2.0),[],{"from":Vector3(-3.0,0.0,0.0),"to":Vector3(3.0,0.0,0.0),"kind":kind})
		var front := swept.get_node_or_null("SkinSweepFront")
		h.expect(front != null and front.get_child_count() >= 3,"skin_sweep_%s" % kind,"Skin sweep front carries a curtain and particles")
		sweeps.append(swept)
	var horizontal := sweeps[0].get_node_or_null("LaneClearCurtain0") as Node3D
	h.expect(horizontal != null and is_equal_approx(horizontal.rotation.y, PI * 0.5),"final_curtain_turned","Horizontal lane curtains are turned to span the lane")
	await get_tree().create_timer(1.05).timeout
	await get_tree().process_frame
	h.expect(not is_instance_valid(fx), "burst_released", "Transient coin burst releases itself")
	h.expect(not is_instance_valid(wave),"wave_released","Lane clear has no lingering nodes")
	for swept in sweeps:
		h.expect(not is_instance_valid(swept),"sweep_released","Skin sweep lane clear has no lingering nodes")
	var source := FileAccess.get_file_as_string("res://scenes/battle/BattleVfx.gd")
	h.expect(not source.contains("_record_personal_kill") and not source.contains("show_kills"), "removed_kills", "Old personal Kills counter is removed")
	h.expect(not FileAccess.get_file_as_string("res://ui/services/SfxService.gd").contains("CUE_KILL_STREAK"), "removed_streak_audio", "Old streak cue is unregistered")
	hud.queue_free()
	h.finish(get_tree())
