extends Node

# 11.05 魔抗（参考 LoL / TFT 的物理 / 魔法 / 真伤三分）行为门禁。期望值全部按规则手算：
#   ① 每个棋子 / 佣兵 / Boss / 野怪都填了魔抗（非负整数）
#   ② 魔抗与防御同一套星级倍率；Boss 魔抗每打过一只 ×1.15，野怪跟防御成长
#   ③ 普攻走防御、技能（施法派发里的 "skill" 标记，或显式 magic）走魔抗、真伤两样都不吃
#   ④ 没填魔抗的单位按自身防御兜底
#   ⑤ 圣愈祭司由 boss_balance_check 覆盖，这里不重复

const Harness := preload("res://tools/CheckHarness.gd")
var h: RefCounted


func _ready() -> void:
	call_deferred("_run")


func _run() -> void:
	h = Harness.new("magic_resist")
	DataRegistry.ensure_loaded()
	_check_data()
	_check_scaling()
	_check_damage_types()
	h.finish(get_tree())


func _check_data() -> void:
	for spec in [["race_units", "units"], ["mercenaries", "mercenaries"], ["bosses", "bosses"], ["pve_monsters", "monsters"]]:
		var rows: Array = DataRegistry.get_table(str(spec[0])).get(str(spec[1]), [])
		h.expect(not rows.is_empty(), "table_%s" % spec[0], "%s 表是空的" % spec[0])
		var missing: Array[String] = []
		for row in rows:
			var v = (row as Dictionary).get("mres", null)
			if typeof(v) not in [TYPE_INT, TYPE_FLOAT] or float(v) < 0.0 or float(v) != floor(float(v)):
				missing.append(str(row.get("id", "?")))
		h.expect(missing.is_empty(), "mres_filled_%s" % spec[0], "%s 缺魔抗或不是非负整数：%s" % [spec[0], ", ".join(missing)])


func _unit(id: String) -> Dictionary:
	for row in DataRegistry.get_table("race_units").get("units", []):
		if str(row.get("id", "")) == id:
			return row
	return {}


func _check_scaling() -> void:
	var guard := _unit("god_guard")
	var base := int(guard.get("mres", -1))
	var four := UnitFactory.apply_star_stats(guard, 4)
	var three := UnitFactory.apply_star_stats(guard, 3)
	h.expect(int(three.mres) == int(round(float(base) * 3.0)) and int(four.mres) == int(round(float(base) * 3.0 * 1.15)),
		"star_scaling", "光之卫士魔抗升星应与防御同倍率：1★%d → 3★%d / 4★%d，实为 %d / %d" % [base, int(round(base * 3.0)), int(round(base * 3.45)), int(three.mres), int(four.mres)])
	var f: Dictionary = BattleSimShared._fighter_from_def(four, 0, "player", 0, 1)
	h.expect(int(f.get("mres", -1)) == int(four.mres), "fighter_field", "战斗单位应带上 mres 字段")

	var growth := BossService.growth_for_completed(2)
	h.expect(is_equal_approx(float(growth.get("mres", 0.0)), 1.15 * 1.15), "boss_growth_rate", "Boss 魔抗每只 ×1.15")
	var boss_def: Dictionary = {}
	for row in DataRegistry.get_table("bosses").get("bosses", []):
		if str(row.get("id", "")) == "boss_holy_priest":
			boss_def = row
	var saved := GameState.boss_completed
	GameState.boss_completed = 2
	var out: Array = []
	BattleSimShared._append_lane_boss(out, 0, boss_def)
	GameState.boss_completed = saved
	var want := int(round(float(boss_def.get("mres", 0)) * 1.15 * 1.15 * BossService.GLOBAL_STAT_MULTIPLIER))
	h.expect(not out.is_empty() and int(out[0].get("mres", -1)) == want, "boss_spawn_mres",
		"第 3 只圣愈祭司魔抗应为 %d，实为 %s" % [want, str(out[0].get("mres", "缺") if not out.is_empty() else "没生成")])


func _target(defense: int, mres = null) -> Dictionary:
	var t := {"uid": "t", "team": "enemy", "alive": true, "hp": 100000, "max_hp": 100000, "def": {}, "statuses": {}, "defense": defense, "dodge": 0.0, "shield": 0}
	if mres != null:
		t["mres"] = int(mres)
	return t


func _hit(t: Dictionary, kind: String, ignore_defense := false, magic := false) -> int:
	DamageService.set_hit_context(kind)
	var dealt := DamageService.apply_damage(t, 1000, ignore_defense, false, magic)
	DamageService.clear_hit_context()
	return dealt


func _check_damage_types() -> void:
	DamageService.clear_stat_context()
	# 魔抗 100、防御 0：技能减半，普攻不减
	h.expect(_hit(_target(0, 100), "skill") == 500, "skill_uses_mres", "技能伤害应按魔抗 100 减半")
	h.expect(_hit(_target(0, 100), "basic") == 1000, "basic_ignores_mres", "普攻不应吃魔抗")
	# 防御 100、魔抗 0：普攻减半，技能不减
	h.expect(_hit(_target(100, 0), "basic") == 500, "basic_uses_def", "普攻应按防御 100 减半")
	h.expect(_hit(_target(100, 0), "skill") == 1000, "skill_ignores_def", "技能不应再吃防御")
	# 真伤两样都不吃
	h.expect(_hit(_target(100, 100), "skill", true) == 1000, "true_damage", "真伤不吃防御也不吃魔抗")
	# 显式 magic（自爆灵毒爆走宝藏上下文）按魔抗
	h.expect(_hit(_target(0, 100), "treasure", false, true) == 500, "forced_magic", "显式 magic 的伤害应按魔抗算")
	# 没填魔抗：按防御兜底
	h.expect(_hit(_target(100), "skill") == 500, "fallback_defense", "没填魔抗的单位，技能伤害按防御算")
	_check_1202()


# 12.02 用户定：星轨猎人箭雨改物理；黄金重骑的 bonus_vs_higher_hp 生效。
func _check_1202() -> void:
	# 箭雨：防御 100、魔抗 0 的目标应减半；防御 0、魔抗 100 的目标不减。攻击 1000 × 70% = 700。
	var caster := {"uid": "c", "team": "player", "alive": true, "hp": 1000, "max_hp": 1000, "atk": 1000, "pos": Vector2.ZERO, "def": {}, "statuses": {}}
	var armored := _target(100, 0)
	var warded := _target(0, 100)
	warded.uid = "t2"
	armored["pos"] = Vector2(40, 0)
	warded["pos"] = Vector2(60, 0)
	DamageService.set_hit_context("skill")
	BattleSimSkills._skill_arrow_rain(caster, [armored, warded], {"targets": 5, "damage_atk_pct": 0.70})
	h.expect(100000 - int(armored.hp) == 350, "arrow_rain_uses_def", "箭雨应吃防御：700 打防御 100 应掉 350，实掉 %d" % (100000 - int(armored.hp)))
	h.expect(100000 - int(warded.hp) == 700, "arrow_rain_ignores_mres", "箭雨不应吃魔抗：应掉 700，实掉 %d" % (100000 - int(warded.hp)))
	# 箭雨放完后，同一施法上下文里别的技能伤害仍走魔抗
	h.expect(DamageService.apply_damage(_target(0, 100), 1000, false) == 500, "skill_physical_reset", "箭雨结束后技能伤害应恢复按魔抗算")
	DamageService.clear_hit_context()

	var d := {"skill_damage": 340, "bonus_vs_higher_hp": 1.0}
	h.expect(BattleSimSkills.gold_charge_damage({"hp": 1000}, {"hp": 1001}, d) == 680, "gold_charge_bonus", "目标当前生命更高：340 应翻成 680")
	h.expect(BattleSimSkills.gold_charge_damage({"hp": 1000}, {"hp": 1000}, d) == 340, "gold_charge_equal", "生命相同不加伤")
	h.expect(BattleSimSkills.gold_charge_damage({"hp": 1000}, {"hp": 5000}, {"skill_damage": 340}) == 340, "gold_charge_no_field", "没填加伤字段不加伤")
	var merc: Dictionary = {}
	for row in DataRegistry.get_table("mercenaries").get("mercenaries", []):
		if str(row.get("id", "")) == "merc_taurus_charge":
			merc = row
	h.expect(float(merc.get("bonus_vs_higher_hp", 0.0)) > 0.0, "gold_charge_data", "黄金重骑数据应带 bonus_vs_higher_hp")
	# 普攻也加：同一只黄金重骑打同样的靶子，自己生命低于目标时伤害翻倍。
	var no_crit := merc.duplicate(true)
	no_crit["crit"] = 0.0
	var state := {"player": [], "enemy": [], "elapsed": 10.0, "visual_events": []}
	var low: Dictionary = BattleSimShared._fighter_from_def(no_crit, 0, "player", 0, 1)
	var high: Dictionary = low.duplicate(true)
	high.hp = 200000
	var dummy_a := _target(0, 0)
	var dummy_b := _target(0, 0)
	BattleSimulator._perform_attack(low, dummy_a, state)
	BattleSimulator._perform_attack(high, dummy_b, state)
	DamageService.clear_hit_context()
	DamageService.clear_stat_context()
	var boosted := 100000 - int(dummy_a.hp)
	var plain := 100000 - int(dummy_b.hp)
	h.expect(plain > 0 and boosted == plain * 2, "gold_charge_basic_bonus", "黄金重骑普攻打生命更高的目标应翻倍：平常 %d，加伤后 %d" % [plain, boosted])
