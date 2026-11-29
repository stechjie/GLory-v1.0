extends Node

# 11.29 时空压缩（用户定）：我方普通棋子技能冷却 -25%（原有），再加「敌方全体技能冷却 +15%」。
# 佣兵也算；Boss、没有冷却的技能（偷袭者、被动）不受影响；第一次放技能不延后、之后的冷却才 +15%；多人持有不叠加。
# 同一天：震荡余波开战 2 秒后才生效（腐蚀毒针 / 打断锁链 / 时空压缩仍然开场就生效）。

const Harness := preload("res://tools/CheckHarness.gd")

var _h


func _ready() -> void:
	_h = Harness.new("time_compress_enemy_cd")
	DataRegistry.load_all()
	_h.expect(is_equal_approx(BattleSimTreasures.TIME_COMPRESS_ENEMY_CD_MULT, 1.15), "value", "敌方冷却倍率应为 1.15")

	var holder := _unit("dark_mage", "player", ["ctrl_time_compress"])
	var holder2 := _unit("dark_mage", "player", ["ctrl_time_compress"])
	var mage := _unit("dark_mage", "enemy", [])            # 冷却 6 秒
	var scythe := _unit("dark_scythe", "enemy", [])        # 无冷却
	scythe.skill_ready = 2.0                                # 它的开场 2 秒延迟不是冷却，不该被拉长
	var queen := _unit("dark_queen", "enemy", [])          # 被动
	var merc := _merc("merc_sagittarius_rain", "enemy")    # 佣兵，有冷却
	var boss := _unit("dark_mage", "enemy", [])
	boss.def["is_boss"] = true
	var enemy_holder := _unit("dark_mage", "enemy", ["ctrl_time_compress"])
	var before := {}
	for f in [mage, scythe, queen, merc, boss, enemy_holder, holder]:
		before[f.uid] = float(f.get("skill_ready", 0.0))

	var log: Array[String] = []
	BattleSimTreasures._apply_opening_treasures([holder, holder2], log)
	BattleSimTreasures._apply_opening_treasures([mage, scythe, queen, merc, boss, enemy_holder], log)
	# 时空压缩开场就生效（11.29 试过延后 2 秒，用户改回）：持有方开场 ×0.75，6 秒冷却第 4.5 秒首发。
	_h.expect(is_equal_approx(float(holder.skill_cd_multiplier), 0.75) and is_equal_approx(float(holder.skill_ready), 4.5),
		"own_side_at_opening", "持有方开场倍率 0.75、首发第 4.5 秒，实际 %.3f / %.2f" % [float(holder.skill_cd_multiplier), float(holder.skill_ready)])
	var mid_enemy_holder_ready := float(enemy_holder.skill_ready)
	BattleSimTreasures._apply_time_compress_enemy_cooldown([holder, holder2], [mage, scythe, queen, merc, boss, enemy_holder])
	# 只有震荡余波开战 2 秒后才生效；腐蚀毒针 / 打断锁链前 2 秒照常触发。
	var shock_holder := _unit("dark_mage", "player", ["ctrl_shockwave"])
	var shock_target := _unit("dark_mage", "enemy", [])
	var shock_state := {"elapsed": 1.9, "player": [shock_holder], "enemy": [shock_target]}
	BattleSimTreasures._apply_attack_treasure_effects(shock_holder, shock_target, shock_state)
	_h.expect(not StatusEffectService.has_status(shock_target, "stun"), "shockwave_not_before_2s", "第 1.9 秒震荡余波不该触发")
	shock_state.elapsed = 2.0
	BattleSimTreasures._apply_attack_treasure_effects(shock_holder, shock_target, shock_state)
	_h.expect(StatusEffectService.has_status(shock_target, "stun"), "shockwave_from_2s", "第 2 秒起震荡余波应触发，且前 2 秒没占掉它的冷却")
	# 腐蚀毒针：开场第 4 次普攻就触发失血。
	var needle_holder := _unit("dark_mage", "player", ["ctrl_corrosive_needle"])
	var needle_target := _unit("dark_mage", "enemy", [])
	needle_holder["attack_count"] = 4
	BattleSimTreasures._apply_attack_treasure_effects(needle_holder, needle_target, {"elapsed": 0.5, "player": [needle_holder], "enemy": [needle_target]})
	_h.expect(StatusEffectService.has_status(needle_target, "bleed"), "needle_before_2s", "腐蚀毒针前 2 秒照常触发")
	var mid_enemy_holder := mid_enemy_holder_ready
	# 首发时间不延后（用户定），只有倍率变成 1.15。
	_h.expect(is_equal_approx(float(mage.get("skill_cd_multiplier", 1.0)), 1.15)
		and is_equal_approx(float(mage.skill_ready), float(before[mage.uid])) and float(before[mage.uid]) > 0.0,
		"enemy_unit", "敌方普通棋子：倍率 1.15、首发不变 %.2f → %.2f" % [float(before[mage.uid]), float(mage.skill_ready)])
	_h.expect(is_equal_approx(float(merc.get("skill_cd_multiplier", 1.0)), 1.15)
		and is_equal_approx(float(merc.skill_ready), float(before[merc.uid])) and float(before[merc.uid]) > 0.0,
		"enemy_merc", "敌方佣兵也算：倍率 1.15、首发不变 %.2f → %.2f" % [float(before[merc.uid]), float(merc.skill_ready)])
	_h.expect(not scythe.has("skill_cd_multiplier") and is_equal_approx(float(scythe.get("skill_ready", 0.0)), float(before[scythe.uid])),
		"no_cooldown_skill", "无冷却的偷袭者不受影响")
	_h.expect(not queen.has("skill_cd_multiplier"), "passive_skill", "被动技能（痛苦女王）不受影响")
	_h.expect(not boss.has("skill_cd_multiplier") and is_equal_approx(float(boss.get("skill_ready", 0.0)), float(before[boss.uid])),
		"boss_excluded", "Boss 不受影响")
	_h.expect(is_equal_approx(float(enemy_holder.skill_cd_multiplier), 0.75 * 1.15)
		and is_equal_approx(float(enemy_holder.skill_ready), mid_enemy_holder),
		"both_sides_multiply", "对方自己也有时空压缩：0.75 × 1.15 = %.4f" % float(enemy_holder.skill_cd_multiplier))
	# 两位持有人不叠加：上面 holders 里有两枚持有的，敌方仍只是 ×1.15（已由 enemy_unit 验证）。
	# 没人持有：不动。
	var plain := _unit("dark_mage", "enemy", [])
	var plain_ready := float(plain.get("skill_ready", 0.0))
	BattleSimTreasures._apply_time_compress_enemy_cooldown([_unit("dark_mage", "player", [])], [plain])
	_h.expect(not plain.has("skill_cd_multiplier") and is_equal_approx(float(plain.get("skill_ready", 0.0)), plain_ready), "needs_treasure", "没人持有时空压缩时不变")
	# 持有的是佣兵（不吃宝藏）：不生效。
	var merc_holder := _merc("merc_sagittarius_rain", "player")
	merc_holder["owner_treasures"] = ["ctrl_time_compress"]
	var plain2 := _unit("dark_mage", "enemy", [])
	BattleSimTreasures._apply_time_compress_enemy_cooldown([merc_holder], [plain2])
	_h.expect(not plain2.has("skill_cd_multiplier"), "merc_cannot_hold", "只有佣兵带着宝藏时不生效")

	# 后续冷却：放完一次技能后，下一次冷却 = 6 × 1.15 = 6.9 秒。
	var st := {"kind": "pvp", "player": [mage], "enemy": [holder], "elapsed": 20.0, "log": [], "visual_events": [],
		"player_syn": {}, "enemy_syn": {}, "unit_stats": {}, "owner_syn_by_key": {}, "owner_state": {}}
	mage.team = "player"
	holder.team = "enemy"
	mage.pos = Vector2(0, 0)
	holder.pos = Vector2(60, 0)
	holder.hp = 1000000
	holder.max_hp = 1000000
	BattleSimShared._init_unit_stats(st)
	mage.skill_ready = 20.0
	BattleSimulator._tick_skills([mage], [holder], st)
	_h.expect(is_equal_approx(float(mage.skill_ready), 20.0 + 6.0 * 1.15), "later_cooldown",
		"放完技能后下一次应在 %.2f 秒，实际 %.2f" % [20.0 + 6.9, float(mage.skill_ready)])
	_h.finish(get_tree())


func _def(id: String, table: String) -> Dictionary:
	for row: Dictionary in DataRegistry.get_table(table).get("units" if table == "race_units" else "mercenaries", []):
		if str(row.get("id", "")) == id:
			return row.duplicate(true)
	return {}


func _unit(id: String, team: String, treasures: Array) -> Dictionary:
	var f: Dictionary = BattleSimShared._fighter_from_def(_def(id, "race_units"), 0, team, 0, 1, 1, false, false)
	f.uid = "%s_%s_%d" % [team, id, randi()]
	f["owner_treasures"] = treasures
	f["owner_syn"] = {}
	# 真实开战流程里 _apply_opening_unit_skills 先把首发冷却写进 skill_ready，再发宝藏。
	f.skill_ready = BattleSimShared.opening_skill_cooldown(f)
	return f


func _merc(id: String, team: String) -> Dictionary:
	var f: Dictionary = BattleSimShared._fighter_from_def(_def(id, "mercenaries"), 0, team, 0, 1, 1, true, false)
	f.uid = "%s_%s_%d" % [team, id, randi()]
	f["owner_treasures"] = []
	f["owner_syn"] = {}
	f.skill_ready = BattleSimShared.opening_skill_cooldown(f)
	return f
