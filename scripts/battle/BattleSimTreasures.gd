class_name BattleSimTreasures
extends BattleSimShared

static func _process_race_death_traits(state: Dictionary) -> void:
	var fighters: Array = []
	fighters.append_array(state.get("player", []))
	fighters.append_array(state.get("enemy", []))
	for f in fighters:
		if bool(f.get("alive", true)) or int(f.get("hp", 0)) > 0:
			continue
		_process_single_race_death(state, f)


static func _process_single_race_death(state: Dictionary, victim: Dictionary) -> void:
	if victim.is_empty():
		return
	var uid := str(victim.get("uid", ""))
	if uid.is_empty():
		return
	var processed: Dictionary = state.get("race_trait_processed_deaths", {})
	if bool(processed.get(uid, false)):
		return
	processed[uid] = true
	state.race_trait_processed_deaths = processed
	_apply_soul_devour_on_death(state, victim)
	# 人7（9.24 改）放在母灵处决早退之前：被处决也算「己方死了一个」。
	_owner_human_rally(state, victim)
	if bool(victim.get("mother_execute_kill", false)):
		return
	state.field_death_count = int(state.get("field_death_count", 0)) + 1
	# 母灵计数在这里进行：此路径覆盖普攻/技能/AOE 所有致死方式，
	# 且上面的 mother_execute_kill 早退已把处决击杀排除在外。
	_credit_mother_kill(state, victim)
	if state.has("owner_syn_by_key"):
		# 3v3: each effect uses the dead unit's / opponent's OWNER synergy.
		_owner_god_cleanse(state, victim)
		_owner_dark_stack_on_death(state, victim)
		return
	# 1v1: both sides use their own synergy (player_syn / enemy_syn).
	var vteam := str(victim.get("team", ""))
	var opp := "enemy" if vteam == "player" else "player"
	_maybe_god_death_cleanse(state, vteam)
	_apply_dark_death_stack(state, opp)


# 9.30 修复：自爆灵（`death_poison_explosion`）「死亡时对 180px 内敌人爆炸 + 中毒」
# 原本**只**写在 `BattleSimulator._on_unit_killed` 里 —— 那是**普攻致死**入口，
# 于是被技能 / AOE 打死时自爆**不触发**（用户实测报告）。
# 这里补一条与 `_process_race_death_traits` / `_process_pending_kill_rewards`
# 同款的 per-tick 清扫，覆盖普攻/技能/AOE 全部致死方式。
# 普攻那条路**保持原样**（死亡瞬间即时引爆），由 `death_explosion_done` 去重，
# 两个调用点不会各炸一次。
static func _process_death_explosions(state: Dictionary) -> void:
	var fighters: Array = state.get("player", []) + state.get("enemy", [])
	for victim in fighters:
		if bool(victim.get("alive", true)) and int(victim.get("hp", 0)) > 0:
			continue
		if bool(victim.get("death_explosion_done", false)):
			continue
		var vd: Dictionary = victim.get("def", {})
		if str(vd.get("skill_id", "")) != "death_poison_explosion":
			continue
		# 标记必须在任何分支之前落下 —— 否则这具尸体每 tick 都会被重扫一遍。
		victim.death_explosion_done = true
		var enemies: Array = state.get("enemy", []) if str(victim.get("team", "")) == "player" else state.get("player", [])
		apply_death_poison_explosion(victim, vd, enemies)


# 自爆的爆炸本体。两个调用点共用这一份判据（普攻即时引爆 / per-tick 清扫补技能致死），
# 条件与原实现逐条一致：目标存活 + `_can_target` + 距离 ≤ 180。
# 返回是否真的炸到过人（供调用方判断）。
static func apply_death_poison_explosion(victim: Dictionary, vd: Dictionary, enemies: Array) -> bool:
	# 10.09 bug 文档第 4 条：这条爆炸（以及它挂上的毒）以前没有任何 stat source，
	# 于是「本回合总造成伤害」里一分钱都看不到（实测见
	# work/_qa_1009/probe_attr_paths.gd）。自爆灵自己已经阵亡、也不是这一击的攻击者，
	# 不该凭空造一个棋子来认领；改用元素旁路，把这份伤害记到它的 owner_slot 名下，
	# 由结算面板并入席位总伤害、不进任何棋子的个人伤害。
	var previous_slot := DamageService.current_element_owner_slot()
	DamageService.set_element_owner_slot(int(victim.get("owner_slot", -1)))
	# 10.18：爆炸伤害跳数字 + 前端按 fx_source（自爆灵自己）画毒爆冲击环。纯表现标记。
	var saved_hit := DamageService.push_treasure_hit_context("death_poison_explosion", str(victim.get("uid", "")))
	var exploded := false
	for o in enemies:
		if not bool(o.get("alive", false)):
			continue
		if not _can_target(victim, o, enemies):
			continue
		if victim.pos.distance_to(o.pos) > 180.0:
			continue
		var damage_pct := float(vd.get("damage_atk_pct", 2.5))
		if vd.has("poisoned_damage_atk_pct") and StatusEffectService.has_status(o, "poison"):
			damage_pct = float(vd.poisoned_damage_atk_pct)
		# 11.05：毒爆从真伤改成技能伤害，吃目标魔抗（以前与神王、黑龙叠在一起一轮清场）。
		DamageService.apply_damage(o, maxi(1, int(round(float(victim.atk) * damage_pct))), false, false, true)
		StatusEffectService.add_poison(o, 4.0, 0.03, 0.0, true)
		exploded = true
	DamageService.restore_hit_context(saved_hit)
	DamageService.set_element_owner_slot(previous_slot)
	return exploded


# (1) 神族·死亡净化: owner's unit dies -> cleanse one of the owner's units,
# preferring its own; once the owner's lane enemies are cleared, can extend to
# the owner's allies (same team, other lanes).

static func _owner_god_cleanse(state: Dictionary, victim: Dictionary) -> void:
	var key := _owner_key(victim)
	if not bool(_owner_syn(state, key).get("god_death_cleanse", false)):
		return
	var team := str(victim.get("team", ""))
	var lane := int(victim.get("lane", -1))
	var side: Array = state.get("player", []) if team == "player" else state.get("enemy", [])
	var pool: Array = []
	var extend := _owner_lane_enemies_cleared(state, team, lane)
	for f in side:
		if not bool(f.get("alive", false)) or int(f.get("hp", 0)) <= 0:
			continue
		if extend or int(f.get("lane", -1)) == lane:
			pool.append(f)
	if pool.is_empty():
		return
	var target: Dictionary = pool[RngService.rng.randi() % pool.size()]
	if StatusEffectService.clear_negative_statuses(target) > 0:
		state.log.append(TranslationServer.translate("log_god_cleanse") % str(target.get("name", TranslationServer.translate("name_ally"))))

# (2) 暗族·死亡叠伤: count ALL deaths of the opposing team for each dark owner.

static func _owner_dark_stack_on_death(state: Dictionary, victim: Dictionary) -> void:
	var opp_team := "enemy" if str(victim.get("team", "")) == "player" else "player"
	for lane in 3:
		var key := "%s_%d" % [opp_team, lane]
		if not bool(_owner_syn(state, key).get("dark_death_stack_enabled", false)):
			continue
		var os := _owner_state(state, key)
		os.dark_enemy_deaths = int(os.get("dark_enemy_deaths", 0)) + 1
		os.dark_stacks = floori(float(int(os.dark_enemy_deaths)) / 3.0)

static func _maybe_god_death_cleanse(state: Dictionary, team: String) -> void:
	# A unit of `team` died -> that team's god synergy cleanses one of its units.
	var syn: Dictionary = _team_syn(state, team)
	if not bool(syn.get("god_death_cleanse", false)):
		return
	var side: Array = state.get("player", []) if team == "player" else state.get("enemy", [])
	var candidates: Array = []
	for f in side:
		if bool(f.get("alive", false)) and int(f.get("hp", 0)) > 0:
			candidates.append(f)
	if candidates.is_empty():
		return
	var target: Dictionary = candidates[RngService.rng.randi() % candidates.size()]
	var removed := StatusEffectService.clear_negative_statuses(target)
	if removed > 0:
		state.log.append(TranslationServer.translate("log_god_cleanse") % str(target.get("name", TranslationServer.translate("name_ally"))))


static func _apply_dark_death_stack(state: Dictionary, team: String) -> void:
	# `team` is the dark-benefiting side; it counts the opposing side's deaths.
	var syn: Dictionary = _team_syn(state, team)
	if not bool(syn.get("dark_death_stack_enabled", false)):
		return
	var deaths_key := "enemy_deaths" if team == "player" else "player_deaths"
	var stacks_key := "dark_kill_stacks" if team == "player" else "enemy_dark_kill_stacks"
	state[deaths_key] = int(state.get(deaths_key, 0)) + 1
	var new_stacks := floori(float(int(state[deaths_key])) / 3.0)
	if new_stacks > int(state.get(stacks_key, 0)):
		state[stacks_key] = new_stacks
		state.log.append(TranslationServer.translate("log_dark_stack") % [int(state[deaths_key]), new_stacks * 6])


static func _apply_attack_treasure_effects(attacker: Dictionary, target: Dictionary, state: Dictionary) -> void:
	if _ignores_treasure(attacker):
		return
	if _f_has_treasure(attacker, "atk_frenzy_assault"):
		_apply_frenzy_assault(attacker, target)
	if _f_has_treasure(attacker, "elem_flame_shatter") and RngService.rng.randf() < 0.25:
		# 10.18：火焰真伤跳数字 + 前端在目标身上窜火；有血之契约（100% ATK）换成血火 + 血线。
		# 纯表现标记，伤害与 RNG 消耗不变。_apply_attribute_effect 也被法师技能调用，所以标记只打在这里。
		var blood := _f_has_linkage(attacker, "link_blood_covenant")
		var saved_fire := DamageService.push_treasure_hit_context(
			"treasure_blood_covenant" if blood else "treasure_flame_shatter",
			str(attacker.get("uid", "")), "treasure_blood" if blood else "treasure_fire")
		_apply_attribute_effect("fire", attacker, target)
		DamageService.restore_hit_context(saved_fire)
	if _f_has_treasure(attacker, "elem_frost_blade") and RngService.rng.randf() < 0.25:
		StatusEffectService.add_status(target, "slow", 2.0, {"move_pct": 0.35, "attack_speed_pct": 0.50})
		StatusEffectService.add_status(target, "ice_affected", 2.0, {})
	if _f_has_treasure(attacker, "elem_thunder_haste") and RngService.rng.randf() < 0.25:
		StatusEffectService.add_status(attacker, "speed_bonus", 3.0, {"pct": 0.60})
	if _f_has_treasure(attacker, "elem_toxic_spread") and RngService.rng.randf() < 0.25:
		_apply_attribute_effect("poison", attacker, target)
	if _f_has_set(attacker, "element") and _treasure_ready(attacker, "set_element", float(state.elapsed)) and RngService.rng.randf() < 0.20:
		_apply_element_set_burst(attacker, target, state)
		_set_treasure_cd(attacker, "set_element", float(state.elapsed), 2.0)
	# 11.29 用户定：震荡余波开战 2 秒后才开始生效，前 2 秒的普攻不触发、也不占它的冷却。
	# （当天先把腐蚀毒针 / 打断锁链 / 时空压缩也一起延后，用户改定这三件前 2 秒照常触发。）
	var shock_live := float(state.elapsed) >= SHOCKWAVE_START_SEC - 0.0001
	if shock_live and _f_has_treasure(attacker, "ctrl_shockwave") and _treasure_ready(attacker, "ctrl_shockwave", float(state.elapsed)):
		var shock_duration := 2.0 if _f_has_linkage(attacker, "link_hu_pai_master") else 1.0
		StatusEffectService.add_status(target, "stun", shock_duration, {})
		_set_treasure_cd(attacker, "ctrl_shockwave", float(state.elapsed), 5.0)
	if _f_has_treasure(attacker, "ctrl_corrosive_needle") and int(attacker.get("attack_count", 0)) % 4 == 0 and _treasure_ready(attacker, "ctrl_corrosive_needle", float(state.elapsed)):
		StatusEffectService.add_bleed(target, 3.0, 0.06)
		_set_treasure_cd(attacker, "ctrl_corrosive_needle", float(state.elapsed), 5.0)
	if _f_has_treasure(attacker, "ctrl_interrupt_chain") and _treasure_ready(attacker, "ctrl_interrupt_chain", float(state.elapsed)):
		if RngService.rng.randf() < 0.25:
			# 11.26 用户定：缴械 1.5 → 2 秒。
			StatusEffectService.interrupt(target, 2.0)
			if _f_has_linkage(attacker, "link_paralysis_shackles"):
				_apply_attribute_effect("ice", attacker, target)
				StatusEffectService.add_status(target, "ice_vulnerable", 4.0, {"pct": 0.25})
				StatusEffectService.add_status(target, "heal_reduction", 4.0, {"pct": 0.75})
		_set_treasure_cd(attacker, "ctrl_interrupt_chain", float(state.elapsed), 3.0)
	if _f_has_treasure(attacker, "ctrl_binding_weight") and _treasure_ready(attacker, "ctrl_binding_weight", float(state.elapsed)):
		StatusEffectService.add_status(target, "slow", 2.0, {"move_pct": 0.25, "attack_speed_pct": 0.20})
		StatusEffectService.add_status(target, "damage_down", 2.0, {"pct": 0.20})
		_set_treasure_cd(attacker, "ctrl_binding_weight", float(state.elapsed), 5.0)




static func _apply_opening_treasures(player: Array, event_log: Array[String]) -> void:
	for f in player:
		if _ignores_treasure(f):
			continue
		if _f_has_treasure(f, "def_iron_wall"):
			# 11.26 用户定：防御 +10 → 防御 +15、魔抗 +20。
			# 没填魔抗的单位平时按防御当魔抗算（DamageService.effective_magic_resist），
			# 所以先按加成前的防御取底，再各加各的。
			var wall_mres_base := int(f.get("mres", 0)) if f.has("mres") else int(f.get("defense", 0))
			f.defense = int(f.get("defense", 0)) + 15
			f.mres = wall_mres_base + 20
		# 11.01：生命丰碑、血契、宠物与防御套 / 金钱套同进开场加法池（_add_open_pct），
		# 闪避按 1-(1-a)(1-b) 叠加。
		if _f_has_treasure(f, "def_life_monument"):
			_add_open_pct(f, "max_hp", 0.40 if _f_has_linkage(f, "link_hu_pai_master") else 0.20)
		if _f_has_treasure(f, "def_phantom_step"):
			f.dodge = DamageService.stack_dodge(float(f.get("dodge", 0.0)), 0.20)
		if _f_has_treasure(f, "ctrl_time_compress"):
			f.skill_cd_multiplier = TIME_COMPRESS_OWN_CD_MULT
			f.skill_ready = float(f.get("skill_ready", 0.0)) * TIME_COMPRESS_OWN_CD_MULT
		if _f_has_treasure(f, "atk_blood_pact"):
			_add_open_pct(f, "atk", 0.50 if _f_has_linkage(f, "link_hu_pai_master") else 0.25)
			# Blood Pact pays HP for power but is not allowed to kill its holder.
			# Offensive bleed keeps the default lethal behaviour.
			StatusEffectService.add_bleed(f, 999.0, 0.06, true)
		if _f_has_treasure(f, "atk_burst_core"):
			f.crit_bonus = float(f.get("crit_bonus", 0.0)) + 0.25
		# 宠物开局加成（按该棋子所属者的出战宠物）：蘑菇 +生命 / 鸭子 +攻击。
		var pet_id := _f_pet(f)
		if not pet_id.is_empty():
			var hp_mult := PetService.opening_hp_mult(pet_id)
			if hp_mult != 1.0:
				_add_open_pct(f, "max_hp", hp_mult - 1.0)
			var atk_mult := PetService.opening_atk_mult(pet_id)
			if atk_mult != 1.0:
				_add_open_pct(f, "atk", atk_mult - 1.0)
			# 老虎不在这里：它的加成是每枚棋子自己的层数，建 fighter 时就乘上了
			# （BattleSimShared._fighter_from_cell → UnitGrowth.stat_multiplier）。
	if GameState.owned_treasures.has("ctrl_time_compress"):
		event_log.append(TranslationServer.translate("log_time_compress"))


# 11.29 用户定：时空压缩再加一条——敌方全体技能冷却 +15%。
#   · 第一次放技能的时间不延后（用户定），只拉长放过之后的每一次冷却。
#   · 只要持有方有一枚吃宝藏的棋子带着它就生效；同一方多人持有不叠加。
#   · 对象：敌方的普通棋子、佣兵、法阵友军里「有冷却的主动技能」（BattleSimShared.has_active_cooldown_skill）。
#     Boss、偷袭者这类无冷却技能、被动技能都不受影响。
#   · 与对方自己的时空压缩相乘：0.75 × 1.15。
# 两边的开场宝藏都发完之后再调（对方自己的 0.75 已经写好）。开战后才出现的单位（分身照抄本体，会带上；
# 新召唤出来的不带）不补。
const TIME_COMPRESS_ENEMY_CD_MULT := 1.15
const TIME_COMPRESS_OWN_CD_MULT := 0.75
# 11.29 用户定：震荡余波开战这么多秒后才开始生效。
const SHOCKWAVE_START_SEC := 2.0

static func _apply_time_compress_enemy_cooldown(holders: Array, opponents: Array) -> void:
	var active := false
	for f in holders:
		if not _ignores_treasure(f) and _f_has_treasure(f, "ctrl_time_compress"):
			active = true
			break
	if not active:
		return
	for o in opponents:
		if not BattleSimShared.has_active_cooldown_skill(o):
			continue
		o["skill_cd_multiplier"] = float(o.get("skill_cd_multiplier", 1.0)) * TIME_COMPRESS_ENEMY_CD_MULT


static func _apply_post_damage_treasures(attacker: Dictionary, target: Dictionary, state: Dictionary, dealt: int) -> void:
	if _ignores_treasure(attacker) or dealt <= 0:
		return
	if _f_has_treasure(attacker, "def_lifesteal_emblem"):
		_heal_unit(attacker, maxi(1, int(round(float(dealt) * 0.20))))
	if _f_has_linkage(attacker, "link_toxic_burst"):
		_try_toxic_burst(target)
	if _f_has_linkage(attacker, "link_rich_path"):
		if RngService.rng.randf() < 0.25:
			state.bonus_gold = int(state.get("bonus_gold", 0)) + 10
			# 10.18：富裕之路 +10 金 —— 前端在被打的对手头上蹦一把金币。纯表现事件，走
			# visual_events（与母灵处决同一通道，回放的 frame_events 会记下来）。
			if not state.has("visual_events") or typeof(state.visual_events) != TYPE_ARRAY:
				state.visual_events = []
			state.visual_events.append({"type": "treasure_gold", "source_uid": str(attacker.get("uid", "")),
				"target_uid": str(target.get("uid", "")), "amount": 10, "time": float(state.get("elapsed", 0.0))})


static func _apply_defender_treasure_reaction(defender: Dictionary, attacker: Dictionary, state: Dictionary, _dealt: int) -> void:
	if _ignores_treasure(defender) or not bool(attacker.get("alive", true)):
		return
	var prev_source := DamageService.current_stat_source_uid()
	DamageService.begin_stat_context(state, defender)
	if _f_has_linkage(defender, "link_oppression_counter"):
		_apply_frenzy_assault(attacker, defender)
		StatusEffectService.add_status(attacker, "attack_down", 2.0, {"pct": 0.25})
	if _f_has_linkage(defender, "link_iron_maiden") and _treasure_ready(defender, "link_iron_maiden", float(state.elapsed)):
		StatusEffectService.add_bleed(attacker, 5.0, 0.06)
		StatusEffectService.add_status(attacker, "defense_down", 5.0, {"pct": 0.50})
		_set_treasure_cd(defender, "link_iron_maiden", float(state.elapsed), 8.0)
	DamageService.set_stat_source_uid(prev_source)


static func _apply_kill_treasures(killer: Dictionary, victim: Dictionary, enemies: Array) -> void:
	if _ignores_treasure(killer):
		return
	if _f_has_treasure(killer, "atk_wail_resonance"):
		for o in enemies:
			if bool(o.get("alive", false)) and _can_target(killer, o, enemies) and victim.pos.distance_to(o.pos) <= 180.0:
				DamageService.apply_damage(o, maxi(1, int(round(float(o.max_hp) * 0.15))), true)




static func _try_toxic_burst(target: Dictionary) -> void:
	StatusEffectService.ensure_status(target)
	if not bool(target.get("alive", false)) or not target.statuses.has("poison") or RngService.rng.randf() >= 0.50:
		return
	var poison: Dictionary = target.statuses.get("poison", {})
	var burst_damage := 0
	for raw_stack in poison.get("stacks", [poison]):
		var stack: Dictionary = raw_stack
		var remaining := maxf(0.0, float(stack.get("remaining", 0.0)))
		var ticks := int(ceil(remaining / StatusEffectService.POISON_TICK_SEC))
		if ticks > 0:
			var tick_damage := maxi(1, int(floor(float(target.max_hp) * float(stack.get("pct_max_hp", 0.03)))))
			burst_damage += tick_damage * ticks
	if burst_damage <= 0:
		return
	# 10.18：剧毒爆发一口气结算剩余毒伤 —— 跳数字 + 前端在目标身上炸紫绿毒爆。纯表现标记。
	var saved_hit := DamageService.push_treasure_hit_context("treasure_toxic_burst", str(target.get("uid", "")), "treasure_toxic")
	DamageService.apply_damage(target, burst_damage, true)
	DamageService.restore_hit_context(saved_hit)
	target.statuses.erase("poison")

static func _apply_soul_counter_treasure(killer: Dictionary, victim: Dictionary) -> void:
	if _ignores_treasure(victim):
		return
	if not _f_has_treasure(victim, "def_soul_counter"):
		return
	if not bool(killer.get("alive", false)):
		return
	# 10.18：亡魂从倒下的持有者身上飞向凶手 —— fx_source 填持有者。纯表现标记。
	var saved_hit := DamageService.push_treasure_hit_context("treasure_soul_counter", str(victim.get("uid", "")))
	DamageService.apply_damage(killer, maxi(1, int(round(float(killer.get("max_hp", 1)) * 0.35))), true)
	DamageService.restore_hit_context(saved_hit)


static func _queue_phoenix_revive(victim: Dictionary, state: Dictionary) -> void:
	if _ignores_treasure(victim):
		return
	if not _f_has_linkage(victim, "link_phoenix"):
		return
	if bool(victim.get("phoenix_used", false)):
		return
	var revived := victim.duplicate(true)
	revived.uid = "%s_phoenix_%d" % [str(victim.uid), int(state.get("total_deaths", 0))]
	revived.alive = true
	revived.phoenix_used = true
	revived.hp = maxi(1, int(round(float(victim.max_hp) * 0.40)))
	revived.statuses = {}
	# duplicate() 会把原体的死亡标记一起带过来：清掉，让复活体作为全新单位重新计死。
	revived.erase("kill_reward_paid")
	revived.erase("killer_uid")
	revived.erase("kill_effects_done")
	var queue: Array = state.get("revive_queue", [])
	queue.append({"due": float(state.elapsed) + 0.1, "fighter": revived})
	state.revive_queue = queue
	var temp: Array = state.get("temporary_deaths", [])
	temp.append({"due": float(state.elapsed) + 3.1, "uid": str(revived.uid)})
	state.temporary_deaths = temp


static func _process_temporary_deaths(state: Dictionary) -> void:
	var queue: Array = state.get("temporary_deaths", [])
	if queue.is_empty():
		return
	var keep: Array = []
	for item in queue:
		if float(state.elapsed) >= float(item.get("due", 0.0)):
			var uid := str(item.get("uid", ""))
			for f in state.get("player", []) + state.get("enemy", []):
				if str(f.get("uid", "")) == uid and bool(f.get("alive", false)):
					DamageService.set_stat_state(state)
					DamageService.record_forced_hp_loss(f, -1, false)
					f.hp = 0
					f.alive = false
					DamageService.emit_death(f)
		else:
			keep.append(item)
	state.temporary_deaths = keep

static func _apply_element_set_burst(attacker: Dictionary, target: Dictionary, state: Dictionary) -> void:
	var opponents: Array = state.enemy if str(attacker.team) == "player" else state.player
	# 10.18：四元素爆发跳数字 + 前端以被打中的那个目标（fx_source）为中心画元素环。纯表现标记。
	var saved_hit := DamageService.push_treasure_hit_context("treasure_element_burst", str(target.get("uid", "")))
	for o in opponents:
		if bool(o.get("alive", false)) and _can_target(attacker, o, opponents) and target.pos.distance_to(o.pos) <= 180.0:
			DamageService.apply_damage(o, maxi(1, int(round(float(o.max_hp) * 0.10))), true)
	DamageService.restore_hit_context(saved_hit)


# 11.16：恢复「换目标清零」。11-06 改成整场保留后，狂暴进攻几秒就稳定 ×2.5，
# 平均攻速是雷霆加速的 3~4 倍；清零让它只在盯单个目标（Boss、坦克）时强。
# 空目标（这一 tick 没找到人）不算换目标，不清层。
static func _frenzy_select_target(attacker: Dictionary, target_uid: String) -> void:
	if target_uid.is_empty():
		return
	if str(attacker.get("frenzy_target_uid", "")) != target_uid:
		attacker.frenzy_stacks = 0
		attacker.frenzy_speed_multiplier = 1.0
	attacker.frenzy_target_uid = target_uid

static func _apply_frenzy_assault(attacker: Dictionary, target: Dictionary) -> void:
	# 直接调用（没经过 _frenzy_select_target 的路径）也按同一规则换目标清零。
	_frenzy_select_target(attacker, str(target.get("uid", "")))
	var stacks := mini(clampi(int(attacker.get("frenzy_stacks", 0)), 0, 10) + 1, 10)
	attacker.frenzy_stacks = stacks
	attacker.frenzy_speed_multiplier = minf(1.0 + 0.15 * stacks, 2.5)

static func _apply_defender_reaction(attacker: Dictionary, target: Dictionary, dealt: int, state: Dictionary = {}) -> void:
	var d: Dictionary = target.get("def", {})
	var prev_source := DamageService.current_stat_source_uid()
	DamageService.set_stat_source_uid(str(target.get("uid", "")))
	if str(d.get("skill_id", "")) == "overload_counter" and dealt > 0 and bool(target.get("alive", false)):
		target.skill_stacks = int(target.get("skill_stacks", 0)) + 1
		if int(target.skill_stacks) >= int(d.get("hit_threshold", 8)):
			target.skill_stacks = 0
			DamageService.set_hit_context("skill", false, str(d.get("race", "")), "overload_counter")
			DamageService.apply_damage(attacker, maxi(1, int(d.get("skill_damage", 300))), true)
			var opponents: Array = state.get("enemy", []) if str(target.get("team", "")) == "player" else state.get("player", [])
			for other: Dictionary in opponents:
				if is_same(other, attacker) or not bool(other.get("alive", false)) or not _can_target(target, other, opponents):
					continue
				if Vector2(attacker.pos).distance_to(Vector2(other.pos)) <= float(d.get("splash_radius", 180.0)):
					DamageService.apply_damage(other, maxi(1, int(d.get("splash_damage", 200))), true)
			DamageService.clear_hit_context()
			if RngService.rng.randf() < float(d.get("interrupt_chance", 0.25)):
				StatusEffectService.interrupt(attacker)
	if str(d.get("skill_id", "")) == "poison_reflect_armor_stack" and dealt > 0 and bool(target.get("alive", false)):
		DamageService.apply_damage(attacker, maxi(1, int(round(float(dealt) * float(d.get("reflect_taken_damage_pct", 0.12))))), true)
		StatusEffectService.add_poison(attacker)
		# 层数与防御必须一起封顶（9.14 反馈：文案写「最多10层」，实测防御加成无封顶）。
		# 原来只有 skill_stacks 被 mini 封到 max_stacks(10)，target.defense 却每次受击
		# 都无条件加 —— 第 11 次起防御继续涨，与文案承诺的「最多10层」不符。
		# 与 9.13 #8 裁决者 _skill_judgement 是同一个毛病：计数器封顶不等于效果封顶。
		var armor_stacks_before := int(target.get("skill_stacks", 0))
		target.skill_stacks = mini(int(d.get("max_stacks", 10)), armor_stacks_before + 1)
		if int(target.skill_stacks) > armor_stacks_before:
			# Armor gained per hit is a share of this unit's own (star-scaled) base
			# defense, not a flat number. A flat +3 is worth x2.4 of base defense at
			# 1 star but only x1.8 at 4 star: the absolute value does not scale, which
			# is exactly what docs/四星技能与数值设计规格.md §2 rules out
			# ("绝对值一律改成百分比").
			#
			# The share is taken from the def entry, never from target.defense, so the
			# stacks stay linear instead of compounding into each other.
			var titan_base_def := float((d as Dictionary).get("def", 0))
			var per_hit := int(round(titan_base_def * float(d.get("armor_per_hit_pct", 0.14))))
			target.defense = int(target.get("defense", 0)) + maxi(1, per_hit)
	DamageService.set_stat_source_uid(prev_source)


# 亡灵·母体处决的计数（理解 B）。每次己方棋子杀死一个敌人就给母灵 +1——
# 普攻/技能/AOE 都算，唯独母灵的处决技能杀死的不算（调用点已用 mother_execute_kill 拦掉）。
# 归属规则：按"击杀者"归属。组队模式只算母灵自己那位玩家（同 owner_key）的棋子击杀，
# 队友先不算；1v1 只有一个玩家，己方所有棋子的击杀都算。数满阈值就处决一个目标。
# 中毒/失血/衰减这类无来源死亡（killer_uid 为空）无法归属，不计数。
# 10.10：开场给每只母灵写好魂火计数的展示字段（0 / 阈值），否则第一次击杀之前
# 头顶不知道该画几盏。阈值的算法与 _credit_mother_kill 逐字相同（只读，不建 owner_state）。
# 纯表现：这两个字段不参与任何结算，也不进回放的 13 列帧。
static func stamp_mother_counters(state: Dictionary) -> void:
	var team_mode := state.has("owner_syn_by_key")
	for side in ["player", "enemy"]:
		for mother in state.get(side, []):
			if typeof(mother) != TYPE_DICTIONARY or str((mother as Dictionary).get("def", {}).get("skill_id", "")) != "unique_death_execute":
				continue
			var owner_syn: Dictionary
			if team_mode:
				owner_syn = _owner_syn(state, _owner_key(mother))
			else:
				owner_syn = state.get("player_syn", {}) if side == "player" else state.get("enemy_syn", {})
			var base_threshold := float((mother.get("def", {}) as Dictionary).get("death_threshold", 5))
			mother["vfx_mother_threshold"] = maxi(1, int(ceil(base_threshold * SynergyService.safe_factor(owner_syn, "undead_threshold_mul", 1.0, 1.0))))
			var counters: Dictionary = (state.get("owner_state", {}) as Dictionary).get("mother_%s" % str(mother.get("uid", "")), {})
			mother["vfx_mother_count"] = int(counters.get("mother_count", 0))


static func _credit_mother_kill(state: Dictionary, victim: Dictionary) -> void:
	var killer_uid := str(victim.get("killer_uid", ""))
	if killer_uid.is_empty():
		return
	var killer := _find_fighter_by_uid(state, killer_uid)
	if killer.is_empty():
		return
	# 只算跨队击杀：击杀者和死者不同队，才是"己方杀了敌人"。自相残杀不喂母灵。
	if str(killer.get("team", "")) == str(victim.get("team", "")):
		return
	var team_mode := state.has("owner_syn_by_key")
	var killer_is_player := str(killer.get("team", "")) == "player"
	var killer_owner := _owner_key(killer)
	var side: Array = state.get("player", []) if killer_is_player else state.get("enemy", [])
	for mother in side:
		if not bool(mother.get("alive", false)) or str(mother.get("def", {}).get("skill_id", "")) != "unique_death_execute":
			continue
		# 组队：只有击杀者所属玩家（同 owner_key）的母灵计数，队友不算。
		# 1v1：本方只有一个玩家，所有母灵都算。
		if team_mode and _owner_key(mother) != killer_owner:
			continue
		var owner_syn: Dictionary
		if team_mode:
			owner_syn = _owner_syn(state, _owner_key(mother))
		else:
			owner_syn = state.get("player_syn", {}) if killer_is_player else state.get("enemy_syn", {})
		# 触发阈值读 def（§5.6：硬编码值一律改读数据表）。4 星在 star4 里给 4，
		# 1~3 星没有这个字段，默认值 5 与原来硬编码的完全一致。
		var base_threshold := float((mother.get("def", {}) as Dictionary).get("death_threshold", 5))
		var threshold := maxi(1, int(ceil(base_threshold * SynergyService.safe_factor(owner_syn, "undead_threshold_mul", 1.0, 1.0))))
		var os := _owner_state(state, "mother_%s" % str(mother.get("uid", "")))
		os.mother_count = int(os.get("mother_count", 0)) + 1
		# 10.10：母灵头顶魂火计数（纯表现字段，回放里走 undead_mother_count_events）。
		mother["vfx_mother_threshold"] = threshold
		if int(os.mother_count) < threshold:
			mother["vfx_mother_count"] = int(os.mother_count)
			continue
		os.mother_count = 0
		mother["vfx_mother_count"] = 0
		if killer_is_player:
			# 玩家母灵：优先处决自己路上的敌人，没有再退到全场敌人。
			_mother_execute_target(state, int(mother.get("lane", -1)), mother)
		else:
			# 敌方母灵（1v1 镜像）：处决玩家单位。
			_mother_execute_on(state, _alive(state.get("player", [])), mother)


static func _find_fighter_by_uid(state: Dictionary, uid: String) -> Dictionary:
	for f in state.get("player", []):
		if str(f.get("uid", "")) == uid:
			return f
	for f in state.get("enemy", []):
		if str(f.get("uid", "")) == uid:
			return f
	return {}


static func _mother_execute_target(state: Dictionary, lane: int, mother: Dictionary) -> void:
	var own_lane: Array = []
	var all_alive: Array = []
	for o in state.get("enemy", []):
		if bool(o.get("alive", false)):
			all_alive.append(o)
			if int(o.get("lane", -1)) == lane:
				own_lane.append(o)
	_mother_execute_on(state, own_lane if not own_lane.is_empty() else all_alive, mother)


static func _mother_execute_on(state: Dictionary, candidates: Array, mother: Dictionary) -> void:
	# 处决按星级掷骰：50% 拿一个 t1、35% 拿一个 t2、10% 拿一个 t3，抽中的星级没人
	# 就退到相邻星级。触发次数（=规则）由调用方的计数决定，这里不改。
	#
	# 书本 VFX 只跟"处决触发了"绑定，跟"有没有活目标"解耦：只要达到触发次数，
	# 母灵头上就一定放书。哪怕这一刻敌人已经被队友清光、或选中的目标先死了，
	# 事件照发（target_uid 留空），前端就把书放在母灵头上。
	if not state.has("visual_events") or typeof(state.visual_events) != TYPE_ARRAY:
		state.visual_events = []
	var target: Dictionary = {}
	if not candidates.is_empty():
		var roll := RngService.rng.randf()
		# 三档概率各自读 def，**不再把史诗档当余数**（9.14 反馈）。
		# 旧写法 `1 if roll<t1 else (2 if roll<t1+t2 else 3)` 里史诗档 = 1-t1-t2，
		# 于是数据表的 `tier3_chance: 0.10` 是从未被读取的死字段，1~3★ 实测史诗率
		# 恒为 15%，与文案承诺的 10% 不符。
		# 现在三档显式判界，落在 t1+t2+t3 之外的那一段就是设计文档 §3 写的「空档」：
		#   1~3★ = 0.50 + 0.35 + 0.10 = 95%，剩 5% 触发了但不处决；
		#   4★   = 0.55 + 0.35 + 0.10 = 100%，没有空档。
		var mother_def: Dictionary = mother.get("def", {})
		var tier1_p := float(mother_def.get("tier1_or_merc_chance", 0.50))
		var tier2_p := float(mother_def.get("tier2_chance", 0.35))
		var tier3_p := float(mother_def.get("tier3_chance", 0.10))
		var wanted_tier := 0
		if roll < tier1_p:
			wanted_tier = 1
		elif roll < tier1_p + tier2_p:
			wanted_tier = 2
		elif roll < tier1_p + tier2_p + tier3_p:
			wanted_tier = 3
		if wanted_tier > 0:
			target = _pick_execute_target(candidates, wanted_tier)
	# 事件永远发。三条路互不重叠：普通处决（目标已死）走 death_events；Boss 扣血
	# （目标存活）与无目标（target_uid 空）走前端的 mother_execute 分支。
	state.visual_events.append({"type":"mother_execute","source_uid":str(mother.get("uid","")),"target_uid":str(target.get("uid","")),"time":float(state.get("elapsed",0.0))})
	if target.is_empty():
		return
	var target_def: Dictionary = target.get("def", {})
	var target_id := str(target.get("id", target_def.get("id", "")))
	var guardian := bool(target.get("is_formation_ally", false)) or target_id.begins_with("ally_")
	if bool(target_def.get("is_boss", false)) or target_id.begins_with("boss_") or guardian:
		if guardian:
			state.visual_events.back()["formation_guardian_hit"] = true
		var dealt := DamageService.apply_damage(target, maxi(1, int(round(float(target.max_hp) * float((mother.get("def", {}) as Dictionary).get("boss_max_hp_damage", 0.20))))), true)
		DamageService.emit_confirmed_skill_damage(state, mother, target, dealt, "unique_death_execute")
		return
	target.mother_execute_kill = true
	# Preserve the real Mother Wisp as the lethal damage source so the VFX
	# dispatcher can resolve the caster after the victim is removed.
	var previous_source_uid := DamageService.current_stat_source_uid()
	DamageService.set_stat_source_uid(str(mother.get("uid", "")))
	var dealt := DamageService.apply_damage(target, int(target.hp), true)
	DamageService.emit_confirmed_skill_damage(state, mother, target, dealt, "unique_death_execute")
	DamageService.set_stat_source_uid(previous_source_uid)

# 从候选里挑一个处决目标：先取抽中的星级，没有就往相邻星级退，
# 保证只要场上还有存活单位就一定能挑到一个。Boss 也可被挑中（交给调用方按
# is_boss 决定是处决还是扣血）。
static func _pick_execute_target(candidates: Array, wanted_tier: int) -> Dictionary:
	# 按到目标星级的距离排序：先同星级，再相邻，最后最远。同距离时保持随机。
	var order: Array = [wanted_tier]
	for distance in range(1, 3):
		order.append(wanted_tier + distance)
		order.append(wanted_tier - distance)
	for tier in order:
		if tier < 1 or tier > 3:
			continue
		var pool: Array = []
		for candidate in candidates:
			if int(candidate.get("def", {}).get("tier", 1)) == tier:
				pool.append(candidate)
		if not pool.is_empty():
			return pool[RngService.rng.randi() % pool.size()]
	# 星级数据缺失等异常情况的兜底：从全部候选里随便挑一个，仍然保证有人死。
	return candidates[RngService.rng.randi() % candidates.size()]


# 9.23 第五批：多了个 `state` 入参，只为在血怒魔王**进入暴走的那一次**补音效事件。
#
# 为什么入参要挪进签名，而不是回到调用方（BattleSimulator）那边补事件：
# 「进入暴走」的判据（HP 比例 ≤ trigger_hp_pct 且 `blood_rage_active` 还是假）
# 就在下面这一行里，回到调用方补就得把那套判据抄一遍 —— 而判据一抄就会走样
# （本仓在「按层数判反弹」那条上踩过同一个坑）。
static func _apply_boss_attacker_passives(attacker: Dictionary, state: Dictionary) -> void:
	var d: Dictionary = attacker.get("def", {})
	if str(d.get("skill_id", "")) == "rage_stack":
		var old_stacks := int(attacker.get("skill_stacks", 0))
		var new_stacks := mini(int(d.get("max_stacks", 50)), old_stacks + 1)
		if new_stacks > old_stacks:
			attacker.skill_stacks = new_stacks
			# 11.01：按开战攻击相加（以前 1.05^50 ≈ ×11.5 复利），攻速进百分比池。
			_ensure_base_stats(attacker)
			attacker.atk = maxi(1, int(attacker.atk) + int(round(float(attacker.base_atk) * float(d.get("atk_per_hit", 0.05)))))
			attacker.aspd_bonus_pct = float(attacker.get("aspd_bonus_pct", 0.0)) + float(d.get("aspd_per_hit", 0.03))
	elif str(d.get("skill_id", "")) == "blood_rage":
		_activate_blood_rage(attacker, state)


static func _process_boss_health_triggers(state: Dictionary) -> void:
	for fighter: Dictionary in state.get("player", []) + state.get("enemy", []):
		_activate_blood_rage(fighter, state)


static func _activate_blood_rage(attacker: Dictionary, state: Dictionary) -> void:
	var d: Dictionary = attacker.get("def", {})
	if not bool(attacker.get("alive", false)) or str(d.get("skill_id", "")) != "blood_rage" or bool(attacker.get("blood_rage_active", false)):
		return
	if float(attacker.get("hp", 0)) / float(maxi(1, int(attacker.get("max_hp", 1)))) > float(d.get("trigger_hp_pct", 0.50)):
		return
	attacker.blood_rage_active = true
	_ensure_base_stats(attacker)
	attacker.atk = maxi(1, int(attacker.atk) + int(round(float(attacker.base_atk) * float(d.get("atk_bonus", 1.00)))))
	attacker.aspd_bonus_pct = float(attacker.get("aspd_bonus_pct", 0.0)) + float(d.get("aspd_bonus", 0.50))
	_emit_sfx_proc(state, "blood_rage", attacker, attacker)


static func _apply_boss_attack_lifesteal(attacker: Dictionary, d: Dictionary, dealt: int) -> void:
	if dealt <= 0 or str(d.get("skill_id", "")) != "blood_rage" or not bool(attacker.get("blood_rage_active", false)):
		return
	_heal_unit(attacker, maxi(1, int(round(float(dealt) * float(d.get("lifesteal", 0.20))))))


static func _apply_soul_devour_on_death(state: Dictionary, victim: Dictionary) -> void:
	var victim_uid := str(victim.get("uid", ""))
	if victim_uid.is_empty():
		return
	var processed: Dictionary = state.get("soul_devour_processed_deaths", {})
	if bool(processed.get(victim_uid, false)):
		return
	processed[victim_uid] = true
	state.soul_devour_processed_deaths = processed
	var victim_def: Dictionary = victim.get("def", {})
	var is_monster := str(victim.get("id", "")).begins_with("pve_")
	var is_piece := victim_def.has("race") and not bool(victim.get("is_mercenary", false)) and not bool(victim.get("is_formation_ally", false))
	var summoned_uid := victim_uid.contains("_mirror_") or victim_uid.contains("_parasite_") or victim_uid.contains("_revive_")
	for boss: Dictionary in state.get("player", []) + state.get("enemy", []):
		if not bool(boss.get("alive", false)) or str(boss.get("def", {}).get("skill_id", "")) != "soul_devour":
			continue
		if int(boss.get("lane", -1)) != int(victim.get("lane", -1)):
			continue
		var friendly_monster := str(boss.get("team", "")) == str(victim.get("team", "")) and is_monster
		var hostile_piece := str(boss.get("team", "")) != str(victim.get("team", "")) and is_piece and not summoned_uid
		if not friendly_monster and not hostile_piece:
			continue
		var d: Dictionary = boss.get("def", {})
		# 11.05：层数封顶（默认 10 层 = 入场攻击 ×3）。以前没有上限，死 18 个就是 ×4.6。
		# 满层后每次死亡照样回血，只是不再加攻击和攻速。
		_heal_unit(boss, maxi(1, int(round(float(boss.max_hp) * float(d.get("kill_heal_pct", 0.20))))))
		if int(boss.get("soul_devour_stacks", 0)) < int(d.get("max_stacks", 10)):
			boss.soul_devour_stacks = int(boss.get("soul_devour_stacks", 0)) + 1
			boss.atk = maxi(1, int(round(float(d.get("atk", boss.atk)) * (1.0 + float(boss.soul_devour_stacks) * float(d.get("atk_stack", 0.20))))))
			# 11.01：每层 +20% 攻速进百分比池（以前是 +0.20 次/秒绝对值）。
			boss.aspd_bonus_pct = float(boss.get("aspd_bonus_pct", 0.0)) + float(d.get("aspd_stack", 0.20))
		_emit_sfx_proc(state, "soul_devour", boss, victim)


# 9.24：4 控制套装旧效果「普攻成功挂状态后再随机追加一个负面」已删除，
# 改为「普攻最后一下击杀 → 技能冷却清零」（_control_set_refresh_on_kill）。
# 保留空函数只为兼容可能仍在调用它的外部工具脚本。
static func _maybe_control_set_extra_debuff(_attacker: Dictionary, _target: Dictionary, _state: Dictionary, _before_count: int) -> void:
	pass


static func _control_set_refresh_on_kill(killer: Dictionary, state: Dictionary) -> void:
	if _ignores_treasure(killer) or not _f_has_set(killer, "control"):
		return
	# 克隆体 / 寄生体等「不放技能」的单位 skill_ready 被设成 9999，不能被刷新出技能。
	if float(killer.get("skill_ready", 0.0)) >= 9000.0:
		return
	if float(killer.get("skill_ready", 0.0)) > float(state.elapsed):
		killer.skill_ready = float(state.elapsed)


static func _process_revives(state: Dictionary) -> void:
	var queue: Array = state.get("revive_queue", [])
	if queue.is_empty():
		return
	var keep: Array = []
	for item in queue:
		if float(state.elapsed) >= float(item.get("due", 0.0)):
			var f: Dictionary = item.get("fighter", {})
			if str(f.get("def", {}).get("skill_id", "")) == "twin_revive" and not _has_living_twin_partner(f, state):
				state.log.append(TranslationServer.translate("log_twin_revive_fail"))
				continue
			f.alive = true
			f.statuses = {}
			f.hp = maxi(1, int(round(float(f.max_hp) * float(f.get("def", {}).get("revive_hp_pct", 0.60)))))
			f.shield = 0
			f.next_attack = float(state.elapsed) + 0.5
			# 凤凰涅槃：以 40% 最大生命复活并获得 3 秒无敌，撑到 temporary_deaths 的强制真死（+3.1s）。
			if bool(f.get("phoenix_used", false)):
				f.hp = maxi(1, int(round(float(f.max_hp) * 0.40)))
				StatusEffectService.add_status(f, "invulnerable", 3.0, {})
			# 复活即清死亡标记：之后再被打死要能重新结算击杀金，也避免用到陈旧的致死来源。
			f.erase("kill_reward_paid")
			f.erase("killer_uid")
			f.erase("kill_effects_done")
			if str(f.team) == "enemy":
				state.enemy.append(f)
			else:
				state.player.append(f)
			state.log.append(TranslationServer.translate("log_twin_revive_ok"))
		else:
			keep.append(item)
	state.revive_queue = keep


static func _has_living_twin_partner(fighter: Dictionary, state: Dictionary) -> bool:
	var group_id := str(fighter.get("twin_group_id", ""))
	var member_index := int(fighter.get("twin_member_index", -1))
	if group_id.is_empty() or member_index < 0:
		return false
	var team_units: Array = state.get("enemy", []) if str(fighter.get("team", "")) == "enemy" else state.get("player", [])
	for candidate in team_units:
		if not bool(candidate.get("alive", false)) or int(candidate.get("hp", 0)) <= 0:
			continue
		if str(candidate.get("twin_group_id", "")) == group_id and int(candidate.get("twin_member_index", -1)) != member_index:
			return true
	return false


static func _queue_twin_revive(victim: Dictionary, state: Dictionary) -> void:
	var d: Dictionary = victim.get("def", {})
	if str(d.get("skill_id", "")) != "twin_revive" or int(victim.get("revives_left", 0)) <= 0:
		return
	var revived := victim.duplicate(true)
	revived.revives_left = int(victim.get("revives_left", 0)) - 1
	revived.uid = "%s_revive_%d" % [str(victim.uid), int(state.get("total_deaths", 0))]
	var queue: Array = state.get("revive_queue", [])
	queue.append({"due": float(state.elapsed) + float(d.get("revive_delay", 5.0)), "fighter": revived})
	state.revive_queue = queue
	if not _has_living_twin_partner(victim, state):
		_cancel_twin_group_revives(state, str(victim.get("twin_group_id", "")))
		state.log.append(TranslationServer.translate("log_twin_all_dead"))
		return
	state.log.append(TranslationServer.translate("log_twin_revive_delay") % float(d.get("revive_delay", 5.0)))


static func _cancel_twin_group_revives(state: Dictionary, group_id: String) -> void:
	if group_id.is_empty():
		return
	var keep: Array = []
	for item in state.get("revive_queue", []):
		var queued: Dictionary = item.get("fighter", {})
		if str(queued.get("twin_group_id", "")) != group_id:
			keep.append(item)
	state.revive_queue = keep


# ---------------------------------------------------------------------------
# 人族 7（9.24 改）：己方棋盘每死 1 个普通棋子，同一棋盘上活着的普通棋子全部 +1 档。
# 每档（都按开战基础值，不复利）：最大生命 +20% 并回复 20% 基础生命、攻击 / 防御 /
# 攻速 各 +20%、暴击率 +20%、暴伤 +10%。死满 5 个 = 旧版「背水一战」的完整数值，
# 7~9 人上场时最后的人可以超过旧版。
# 计数口径：死侍献祭、被处决都算；凤凰涅槃的第一次倒下（马上会复活）不算，复活体
# 3 秒后的强制真死算；佣兵 / 法阵友军 / 亡灵羁绊克隆体既不计数也不吃加成。
const HUMAN_RALLY_STEP := 0.20

# 旧入口保留为空函数，兼容外部工具脚本。
static func _apply_human_last_stand(_state: Dictionary, _p_alive: Array) -> void:
	pass


static func _is_board_piece(f: Dictionary) -> bool:
	if _ignores_treasure(f):
		return false
	# 技能召唤出来的分身（寄生 / 镜像 / 双生）不是棋盘上的棋子。
	# uid 格式见 _maybe_spawn_parasite_clone / _skill_mirror_clone（"<team>_parasite_N" /
	# "<team>_mirror_<本体uid>_N"）与 _skill_twin_strike（"<本体uid>_twin_N"）。注意不能只查
	# contains("_parasite_")：棋子「寄生灵」本身的 uid 就是 "player_undead_parasite_3"。
	var uid := str(f.get("uid", ""))
	var team := str(f.get("team", ""))
	return not (uid.begins_with(team + "_parasite_") or uid.begins_with(team + "_mirror_") or uid.contains("_twin_"))


static func _phoenix_revive_pending(state: Dictionary, victim: Dictionary) -> bool:
	var prefix := "%s_phoenix_" % str(victim.get("uid", ""))
	for item in state.get("revive_queue", []):
		var queued: Dictionary = item.get("fighter", {})
		if str(queued.get("uid", "")).begins_with(prefix):
			return true
	return false


static func _owner_human_rally(state: Dictionary, victim: Dictionary) -> void:
	if not _is_board_piece(victim):
		return
	if not bool(_resolve_syn(victim, state).get("human_death_rally", false)):
		return
	if _phoenix_revive_pending(state, victim):
		return
	var side: Array = state.get("player", []) if str(victim.get("team", "")) == "player" else state.get("enemy", [])
	var buffed := 0
	for f in side:
		if not bool(f.get("alive", false)) or int(f.get("hp", 0)) <= 0:
			continue
		if not _is_board_piece(f) or not _same_owner(f, victim, state):
			continue
		_apply_human_rally_step(state, f)
		buffed += 1
	if buffed > 0:
		state.log.append(TranslationServer.translate("log_human_rally") % buffed)


static func _apply_human_rally_step(state: Dictionary, f: Dictionary) -> void:
	_ensure_base_stats(f)
	f.human_rally_stacks = int(f.get("human_rally_stacks", 0)) + 1
	var hp_gain := maxi(1, int(round(float(f.base_max_hp) * HUMAN_RALLY_STEP)))
	f.max_hp = int(f.max_hp) + hp_gain
	DamageService.begin_stat_context(state, f)
	_heal_unit(f, hp_gain)
	DamageService.clear_stat_context()
	_add_base_pct_stats(f, HUMAN_RALLY_STEP)
	f.crit_bonus = float(f.get("crit_bonus", 0.0)) + HUMAN_RALLY_STEP
	f.crit_dmg_bonus = float(f.get("crit_dmg_bonus", 0.0)) + 0.10


# ---------------------------------------------------------------------------
# 神族 7（9.24 改，11.26 调）：第 3 秒起每 5 秒，全队（不含佣兵 / 法阵友军）无敌 1.25 秒。
# 只免普攻与技能伤害；中毒 / 流血 / 灼烧照吃（invulnerable 带 dot_pass，见 DamageService）。
# 11.26 用户定：首次 1.0 → 3.0 秒，无敌 1.0 → 1.25 秒。
const GOD_PULSE_FIRST_TICK := 30    # 3.0 秒
const GOD_PULSE_PERIOD_TICKS := 50  # 5.0 秒
const GOD_PULSE_DURATION := 1.25

static func _apply_god_divine_pulse(state: Dictionary, alive: Array) -> void:
	var tick := int(round(float(state.elapsed) / TICK_SEC))
	if tick < GOD_PULSE_FIRST_TICK or (tick - GOD_PULSE_FIRST_TICK) % GOD_PULSE_PERIOD_TICKS != 0:
		return
	var any := false
	for f in alive:
		if _ignores_treasure(f) or not bool(_resolve_syn(f, state).get("god_divine_pulse", false)):
			continue
		StatusEffectService.ensure_status(f)
		var existing: Dictionary = f.statuses.get("invulnerable", {})
		# 已经有更强的完全无敌（凤凰复活的 3 秒）且还剩 ≥1 秒：不降级它。
		if not existing.is_empty() and not bool(existing.get("dot_pass", false)) and float(existing.get("remaining", 0.0)) >= GOD_PULSE_DURATION:
			continue
		f.statuses.erase("invulnerable")
		DamageService.begin_stat_context(state, f)
		StatusEffectService.add_status(f, "invulnerable", GOD_PULSE_DURATION, {"dot_pass": true})
		DamageService.clear_stat_context()
		any = true
	if any:
		state.log.append(TranslationServer.translate("log_god_pulse") % float(state.elapsed))


# ---------------------------------------------------------------------------
# 灵族 7（9.24 改）：灵族棋子普攻时，目标在这一下之前已中毒 → 回复自身最大生命 15%。
static func _apply_undead_poison_heal(attacker: Dictionary, state: Dictionary, target_was_poisoned: bool) -> void:
	if not target_was_poisoned or not bool(attacker.get("alive", false)):
		return
	if str(attacker.get("def", {}).get("race", "")) != "undead":
		return
	var pct := SynergyService.safe_factor(_resolve_syn(attacker, state), "undead_poison_heal", 1.0)
	if pct <= 0.0:
		return
	_heal_unit(attacker, maxi(1, int(round(float(attacker.max_hp) * pct))))


# ---------------------------------------------------------------------------
# 暗族 7：暗族棋子每次普攻，目标攻/防/攻速各 -3%，自己各 +3%。
# 均按开战基础值计算，各自最多 10 层（2026-11-21 用户定：3% / 15 层 → 3.3% / 10 层；
# 2026-11-27 用户定：3.3% → 3%，仍 10 层）。
const DARK_SAP_TARGET_PCT := 0.03
const DARK_SAP_SELF_PCT := 0.03
const DARK_SAP_MAX_STACKS := 10

static func _apply_dark_sap(attacker: Dictionary, target: Dictionary, state: Dictionary) -> void:
	if str(attacker.get("def", {}).get("race", "")) != "dark":
		return
	if not bool(_resolve_syn(attacker, state).get("dark_sap", false)):
		return
	if int(target.get("dark_sap_taken", 0)) < DARK_SAP_MAX_STACKS:
		target.dark_sap_taken = int(target.get("dark_sap_taken", 0)) + 1
		_add_base_pct_stats(target, -DARK_SAP_TARGET_PCT)
	if bool(attacker.get("alive", false)) and int(attacker.get("dark_sap_gained", 0)) < DARK_SAP_MAX_STACKS:
		attacker.dark_sap_gained = int(attacker.get("dark_sap_gained", 0)) + 1
		_add_base_pct_stats(attacker, DARK_SAP_SELF_PCT)


# ---------------------------------------------------------------------------
# 4 攻击套装（9.24 改）：持有者的棋子普攻打完，目标血量 ≤10% 最大生命 → 直接斩杀。
# Boss 不吃；无敌挡不住（绕过 apply_damage）；死侍的「替死」仍然生效。
# 返回斩杀扣掉的血量（计入本次普攻的 dealt）。
const ATTACK_SET_EXECUTE_PCT := 0.10

static func _try_attack_set_execute(attacker: Dictionary, target: Dictionary, state: Dictionary) -> int:
	if _ignores_treasure(attacker) or not _f_has_set(attacker, "attack"):
		return 0
	if not bool(target.get("alive", false)) or int(target.get("hp", 0)) <= 0:
		return 0
	if StatusEffectService._is_boss(target):
		return 0
	if float(target.hp) > float(target.max_hp) * ATTACK_SET_EXECUTE_PCT:
		return 0
	var hp_before := int(target.hp)
	if DamageService._try_sacrifice_revive(target):
		DamageService.record_forced_hp_loss(target, hp_before)
		return hp_before
	DamageService.record_forced_hp_loss(target, hp_before)
	target.hp = 0
	target.alive = false
	StatusEffectService.add_status(attacker, "attack_set_speed_bonus", 5.0, {"pct": 0.25})
	target["killer_uid"] = str(attacker.get("uid", ""))
	# 10.31：斩杀专属演出（刀光 + 「斩」字 + 攻击者 5 秒加速光环）。纯表现事件，走 visual_events
	# （与富裕之路金币同一通道；frame_events 不进 simulation_sha256，不改玩法身份）。
	# 放在 emit_death 之前：前端先认出「这一下是斩杀」，再接死亡演出。
	if not state.has("visual_events") or typeof(state.visual_events) != TYPE_ARRAY:
		state.visual_events = []
	state.visual_events.append({"type": "set_execute", "source_uid": str(attacker.get("uid", "")),
		"target_uid": str(target.get("uid", "")), "time": float(state.get("elapsed", 0.0))})
	DamageService.emit_death(target)
	state.log.append(TranslationServer.translate("log_attack_execute") % [str(attacker.get("name", "?")), str(target.get("name", "?"))])
	return hp_before


static func _apply_blood_rampage_lifesteal(attacker: Dictionary, d: Dictionary, dealt: int) -> void:
	if dealt <= 0 or str(d.get("skill_id", "")) != "blood_rampage":
		return
	var missing := 1.0 - float(attacker.hp) / float(maxi(1, int(attacker.max_hp)))
	var steps := int(floor(missing / float(d.get("hp_step", 0.10))))
	var pct := float(steps) * float(d.get("lifesteal_per_step", 0.05))
	if pct > 0.0:
		_heal_unit(attacker, maxi(1, int(round(float(dealt) * pct))))
