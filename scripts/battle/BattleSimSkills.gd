class_name BattleSimSkills
extends BattleSimShared

static func _mark_vfx_target(caster: Dictionary, target: Dictionary) -> void:
	# Visual metadata only. Combat selection and damage remain unchanged.
	caster.vfx_skill_target_uid = str(target.get("uid", ""))


# 多目标版的 `_mark_vfx_target`。同样是**纯表现元数据**，不参与任何战斗判定。
#
# 为什么需要它（9.24 第四轮，用户报「非技能目标也出现了落雷」）：
# 多目标技的演出过去由表现层自己猜目标集合，猜法有两个来源：
#   ① 本帧的伤害事件 —— 那是**帧级**的，混着其它单位打出的伤害；
#   ② 取不到就退回「全部存活敌人」—— 完全无视 `_can_target` 的路数限制。
# 两者都与模拟器实际选中的目标不一致，于是雷落在非技能目标身上。
# 正确做法是在**判定发生的地方**把结果记下来，表现层照抄。
#
# 写在既有的 `vfx_skill_target_uid` 字段里（逗号连接）：该字段是纯表现列，
# 已过回放边界（见 `BattleSimulator._replay_capture_frame` 的第 12 列），
# 所以**不需要新增列** —— 也就不会让 ReplayDigest 的玩法摘要漂移
# （`SIMULATION_TOP_FIELDS` 含 `frames`，加列必然改哈希）。
# uid 由模拟器生成（形如 `player_ember_3` / `enemy_boss_x`），**不含逗号**，
# 所以逗号是安全分隔符。读侧统一走 `BattleVfx._vfx_target_uids()`，
# 单目标（一个 uid）与多目标（逗号连接）两种写法它都吃。
static func _mark_vfx_targets(caster: Dictionary, targets: Array) -> void:
	var uids := PackedStringArray()
	for t in targets:
		var uid := str((t as Dictionary).get("uid", "")) if typeof(t) == TYPE_DICTIONARY else str(t)
		if uid.is_empty() or uids.has(uid):
			continue
		uids.append(uid)
	if uids.is_empty():
		return
	caster.vfx_skill_target_uid = ",".join(uids)

static func _apply_death_servant_aura(servant: Dictionary, team_units: Array, d: Dictionary) -> void:
	var duration := float(d.get("ally_def_duration", 5.0))
	if duration <= 0.0:
		return
	# 4 星把「+3 防」换成「+30% 防」（设计文档 §5.7）。绝对值不随星级缩放，
	# 4 星和 1 星效果完全一样 —— 那正是这一条要改的理由。
	# ally_def_pct 只在 4 星的 star4 覆写里有，1~3 星仍走绝对值那一支。
	var pct := float(d.get("ally_def_pct", 0.0))
	var amount := int(d.get("ally_def_bonus", 3))
	# 11.18 用户定：1~3 星同时给魔抗固定值（ally_mres_bonus）；4 星魔抗和防御一样按百分比。
	var mres_amount := int(d.get("ally_mres_bonus", 0))
	if pct <= 0.0 and amount <= 0 and mres_amount <= 0:
		return
	# 11.18 用户定：光环范围 = 死侍所在棋盘上周围一圈 8 格（前后左右 + 斜角）。
	# 按行列算，不再用「格子编号差 ≤ 1」—— 那样会把上一排最右和下一排最左当成相邻，
	# 3v3 里还会算到队友棋盘上同编号的格子。
	var slot := int(servant.get("slot", -99))
	if slot < 0:
		return
	var cols := GameConstants.BOARD_COLUMNS
	var row := slot / cols
	var col := slot % cols
	for a in team_units:
		if not bool(a.get("alive", false)) or a == servant:
			continue
		var a_slot := int(a.get("slot", -99))
		if a_slot < 0 or int(a.get("owner_slot", -1)) != int(servant.get("owner_slot", -1)) \
				or int(a.get("lane", -1)) != int(servant.get("lane", -1)):
			continue
		# 周围一圈 8 格（含斜角）：行、列都最多差 1。
		if maxi(absi(a_slot / cols - row), absi(a_slot % cols - col)) != 1:
			continue
		if pct > 0.0:
			# ⚠️ 必须读 fighter 的 `defense`，不能读 `def`：fighter 字典里的 `def` 是
			# **单位 def 子字典**而不是数字，写成 float(a.get("def", 0)) 会抛
			# `Invalid call. Nonexistent 'float' constructor.` —— GDScript 会当场
			# 中断整个函数，连第一个友军都还没 add_status 就退出。
			# 这就是 9.14 反馈「3★ 加防 10 秒、4★ 完全没有」的根因：只有 4★ 的
			# 百分比支路会走到这一行，3★ 走下面的绝对值支路，所以从来没人踩到。
			StatusEffectService.add_status(a, "defense_flat_up", duration,
				{"amount": maxi(1, int(round(float(a.get("defense", 0)) * pct)))})
			var base_mres := float(a.get("mres", a.get("defense", 0)))
			StatusEffectService.add_status(a, "mres_flat_up", duration,
				{"amount": maxi(1, int(round(base_mres * pct)))})
		else:
			if amount > 0:
				StatusEffectService.add_status(a, "defense_flat_up", duration, {"amount": amount})
			if mres_amount > 0:
				StatusEffectService.add_status(a, "mres_flat_up", duration, {"amount": mres_amount})

static func _skill_lowest_ally_heal(caster: Dictionary, allies: Array, d: Dictionary) -> void:
	var target := _lowest_hp_ratio(allies)
	if target.is_empty(): return
	_mark_vfx_target(caster, target)
	var heal := maxi(1, int(float(target.max_hp) * float(d.get("heal_pct", 0.06))))
	_heal_unit(target, heal)
	if RngService.rng.randf() < float(d.get("cleanse_chance", 0.25)):
		StatusEffectService.clear_negative_statuses(target)


static func _skill_nearest_ally_bless(caster: Dictionary, allies: Array, d: Dictionary) -> void:
	var target := _nearest(caster, allies.filter(func(a): return a != caster and bool(a.get("alive", false))))
	if target.is_empty(): return
	_mark_vfx_target(caster, target)
	_apply_bless_stack(target, "nearest_ally_bless", float(d.get("atk_bonus", 0.12)), float(d.get("aspd_bonus", 0.15)))
	StatusEffectService.clear_negative_statuses(target)


static func _skill_nearby_ally_heal_buff(caster: Dictionary, allies: Array, d: Dictionary) -> void:
	for a in allies:
		if not bool(a.get("alive", false)) or caster.pos.distance_to(a.pos) > 180.0: continue
		_heal_unit(a, maxi(1, int(float(a.max_hp) * float(d.get("heal_pct", 0.08)))))
		_apply_bless_stack(a, "nearby_ally_heal_buff", float(d.get("atk_bonus", 0.10)), float(d.get("aspd_bonus", 0.15)))
		StatusEffectService.clear_negative_statuses(a)


# 11.01：祝福 / 光环治疗的永久加成。以前每次施法都在「当前攻击」上 ×(1+x) 复利、
# 攻速 +0.15 次/秒绝对值，打得越久越强。现在按开战基础值相加、攻速按百分比，
# 同一目标同一技能最多 3 层；满层后治疗与净化照常。
const BLESS_MAX_STACKS := 3

static func _apply_bless_stack(target: Dictionary, skill: String, atk_pct: float, aspd_pct: float) -> void:
	var key := "bless_stacks_" + skill
	if int(target.get(key, 0)) >= BLESS_MAX_STACKS:
		return
	target[key] = int(target.get(key, 0)) + 1
	_ensure_base_stats(target)
	target.atk = maxi(1, int(target.atk) + int(round(float(target.base_atk) * atk_pct)))
	target.aspd_bonus_pct = float(target.get("aspd_bonus_pct", 0.0)) + aspd_pct


static func _skill_random_attribute_bolt(caster: Dictionary, opponents: Array, d: Dictionary) -> void:
	var alive := opponents.filter(func(o): return bool(o.get("alive", false)) and _can_target(caster, o, opponents))
	if alive.is_empty():
		return
	var target: Dictionary = alive[RngService.rng.randi() % alive.size()]
	_mark_vfx_target(caster, target)
	DamageService.apply_damage(target, maxi(1, int(round(float(caster.atk) * float(d.get("damage_atk_pct", 3.0))))), false)
	_apply_attribute_effect(["fire", "ice", "thunder", "poison"][RngService.rng.randi() % 4], caster, target)
	# 4 星：有概率再触发一次随机属性效果。
	# ⚠️ 这里多摇一次随机数会改变确定性流的位置，所以**必须**先判字段再摇 ——
	# double_element_chance 只在 4 星的 star4 覆写里有，1~3 星一次 randf 都不多摇，
	# 回放哈希才不会漂。
	var double_chance := float(d.get("double_element_chance", 0.0))
	if double_chance > 0.0 and RngService.rng.randf() < double_chance:
		_apply_attribute_effect(["fire", "ice", "thunder", "poison"][RngService.rng.randi() % 4], caster, target)


static func _skill_judgement(caster: Dictionary, opponents: Array, d: Dictionary) -> void:
	var target := _nearest(caster, opponents)
	if target.is_empty(): return
	_mark_vfx_target(caster, target)
	DamageService.apply_damage(target, maxi(1, int(float(caster.atk) * float(d.get("damage_atk_pct", 2.2)))), false)
	# 层数与防御必须一起封顶：原来只把 skill_stacks 用 mini 封到 max_stacks(5)，
	# 防御乘算却无条件执行，于是层数停在 5 之后每次施法仍在 ×(1+def_stack_pct)，
	# 实测无限叠加（9.13 测试反馈）。只有层数真的涨了才加防。
	var stacks_before := int(caster.get("skill_stacks", 0))
	caster.skill_stacks = mini(int(d.get("max_stacks", 5)), stacks_before + 1)
	if int(caster.skill_stacks) > stacks_before:
		# 11.01：按开战防御相加，不再在当前防御上复利（4 星 5 层从 ×2.49 变成 +100%）。
		_ensure_base_stats(caster)
		caster.defense = int(caster.defense) + int(round(float(caster.base_defense) * float(d.get("def_stack_pct", 0.06))))


static func _skill_archangel(caster: Dictionary, allies: Array, d: Dictionary) -> void:
	var alive := _alive(allies)
	if alive.is_empty(): return
	var target: Dictionary = alive[RngService.rng.randi() % alive.size()]
	_mark_vfx_target(caster, target)
	StatusEffectService.add_status(target, "damage_reduction", float(d.get("duration", 6.0)), {"pct": float(d.get("damage_reduction", 0.5))})
	# 11.21 用户定：庇护的同时为该友军回复最大生命的 heal_pct（1~3 星 15%，4 星 25%）。
	var heal_pct := float(d.get("heal_pct", 0.0))
	if heal_pct > 0.0:
		_heal_unit(target, maxi(1, int(round(float(target.get("max_hp", 1)) * heal_pct))))


static func _split_damage(total: int, count: int) -> Array:
	var chunks: Array = []
	var safe_count := maxi(1, count)
	var base := int(total / safe_count)
	for _i in safe_count:
		chunks.append(base)
	chunks[safe_count - 1] = int(chunks[safe_count - 1]) + total % safe_count
	return chunks


static func _queue_god_king_damage(state: Dictionary, caster: Dictionary, target: Dictionary, total_damage: int, d: Dictionary) -> void:
	# Compatibility for direct probes that predate the battle-state argument.
	# Production always supplies state and therefore always uses timed pulses.
	if state.is_empty():
		DamageService.apply_damage(target, total_damage, false)
		return
	# Preserve the old one-roll dodge semantics. Once the judgement lands, later
	# pulses do not reroll dodge, but they still respect live shields, defense and
	# invulnerability when each pulse is due.
	if not DamageService.skill_hit_lands(target):
		return
	var count := maxi(1, int(d.get("damage_tick_count", 5)))
	var interval := maxf(TICK_SEC, float(d.get("damage_tick_interval", 0.5)))
	var chunks := _split_damage(maxi(1, total_damage), count)
	var revived_before := bool(target.get("sacrifice_revive_used", false))
	DamageService.apply_damage(target, int(chunks[0]), false, true)
	if chunks.size() <= 1 or not bool(target.get("alive", false)):
		return
	if not revived_before and bool(target.get("sacrifice_revive_used", false)):
		return
	var interval_ticks := maxi(1, roundi(interval / TICK_SEC))
	var pending: Array = state.get("pending_skill_damage", [])
	pending.append({
		"source_uid": str(caster.get("uid", "")),
		"source_race": str(d.get("race", "god")),
		"target_uid": str(target.get("uid", "")),
		"skill_id": "global_divine_blast",
		"shake_group": str(state.get("elapsed", 0.0)),
		"chunks": chunks.slice(1),
		"interval_ticks": interval_ticks,
		"ticks_until_next": interval_ticks,
	})
	state["pending_skill_damage"] = pending


static func tick_pending_skill_damage(state: Dictionary) -> void:
	var pending: Array = state.get("pending_skill_damage", [])
	if pending.is_empty():
		return
	var fighters: Array = state.get("player", []) + state.get("enemy", [])
	var by_uid := {}
	for fighter in fighters:
		if typeof(fighter) == TYPE_DICTIONARY:
			by_uid[str((fighter as Dictionary).get("uid", ""))] = fighter
	var keep: Array = []
	for value in pending:
		if typeof(value) != TYPE_DICTIONARY:
			continue
		var entry: Dictionary = value
		var target_uid := str(entry.get("target_uid", ""))
		if not by_uid.has(target_uid):
			continue
		var target: Dictionary = by_uid[target_uid]
		if not bool(target.get("alive", false)):
			continue
		var ticks_left := int(entry.get("ticks_until_next", 1)) - 1
		if ticks_left > 0:
			entry["ticks_until_next"] = ticks_left
			keep.append(entry)
			continue
		var chunks: Array = entry.get("chunks", [])
		if chunks.is_empty():
			continue
		DamageService.begin_stat_source_uid(state, str(entry.get("source_uid", "")))
		DamageService.set_hit_context("skill", false, str(entry.get("source_race", "god")), str(entry.get("skill_id", "global_divine_blast")), str(entry.get("shake_group", "")))
		var revived_before := bool(target.get("sacrifice_revive_used", false))
		DamageService.apply_damage(target, int(chunks[0]), false, true)
		DamageService.clear_stat_context()
		chunks.remove_at(0)
		if chunks.is_empty() or not bool(target.get("alive", false)):
			continue
		if not revived_before and bool(target.get("sacrifice_revive_used", false)):
			continue
		entry["chunks"] = chunks
		entry["ticks_until_next"] = maxi(1, int(entry.get("interval_ticks", 1)))
		keep.append(entry)
	state["pending_skill_damage"] = keep


static func _skill_god_king(caster: Dictionary, opponents: Array, d: Dictionary, state: Dictionary = {}) -> void:
	var struck := []
	for o in opponents:
		if not bool(o.get("alive", false)) or not _can_target(caster, o, opponents): continue
		var dmg := int(float(caster.atk) * float(d.get("damage_atk_pct", 1.6))) + int(float(o.max_hp) * float(d.get("max_hp_bonus_pct", 0.08)))
		_queue_god_king_damage(state, caster, o, maxi(1, dmg), d)
		struck.append(o)
	# 9.24 第四轮：把**这一发真正选中的目标**交给表现层逐目标落雷。
	# 记的是 `_can_target` 判定通过的目标，**不是**"打掉血的" —— 被闪避 / 被护盾
	# 全吸收的目标同样是技能目标，雷照样要落在它头上（用户口径：
	# 「在所有技能目标身上均触发落雷特效」）。
	_mark_vfx_targets(caster, struck)


static func _skill_silence_bolt(caster: Dictionary, opponents: Array, d: Dictionary, state: Dictionary) -> void:
	var target := _nearest(caster, opponents)
	if target.is_empty(): return
	_mark_vfx_target(caster, target)
	var dur := _dark_duration(float(d.get("silence_sec", 1.2)), caster, state)
	StatusEffectService.add_status(target, "silence", dur, {})
	DamageService.apply_damage(target, maxi(1, int(float(caster.atk) * float(d.get("damage_atk_pct", 1.7)))), false)


static func _skill_fear(caster: Dictionary, opponents: Array, d: Dictionary, state: Dictionary) -> void:
	var target := _nearest(caster, opponents)
	if target.is_empty(): return
	_mark_vfx_target(caster, target)
	var dur := _dark_duration(float(d.get("fear_sec", 2.0)), caster, state)
	var away: Vector2 = (target.pos - caster.pos).normalized()
	if away.length_squared() < 0.001:
		away = Vector2.DOWN if str(target.get("team", "")) == "player" else Vector2.UP
	StatusEffectService.add_status(target, "fear", dur, {"away_x": away.x, "away_y": away.y})


static func _skill_stun(caster: Dictionary, opponents: Array, d: Dictionary, state: Dictionary) -> void:
	var target := _nearest(caster, opponents)
	if target.is_empty(): return
	_mark_vfx_target(caster, target)
	StatusEffectService.add_status(target, "stun", _dark_duration(float(d.get("stun_sec", 1.0)), caster, state), {})
	var damage_pct := float(d.get("damage_atk_pct", 0.0))
	if damage_pct > 0.0:
		DamageService.apply_damage(target, maxi(1, int(round(float(caster.atk) * damage_pct))), false)


static func _skill_black_hole(caster: Dictionary, opponents: Array, d: Dictionary, state: Dictionary) -> void:
	var dur := _dark_duration(float(d.get("pull_sec", 2.0)), caster, state)
	# 10.10：表现列记下「这一发真正被拉的人」（纯表现，不参与任何结算）。先清空，
	# 一个都没拉到时表现层就只画漩涡，不会拿上一发的旧记录去画拖拽。
	var pulled := []
	# 9.27（C 层）：候选池先按"可达 lane"过滤 —— 隔断还没释放就不许把别路的人拉过来。
	for o in _opponents_in_reachable_lanes(caster, opponents, state):
		if not bool(o.get("alive", false)) or not _can_target(caster, o, opponents) or caster.pos.distance_to(o.pos) > 220.0: continue
		StatusEffectService.add_status(o, "stun", dur, {})
		o.pos = o.pos.lerp(caster.pos, 0.45)
		pulled.append(o)
		DamageService.apply_damage(o, maxi(1, int(float(caster.atk) * float(d.get("damage_atk_pct", 2.2)))), false)
	caster.vfx_skill_target_uid = ""
	_mark_vfx_targets(caster, pulled)


static func _skill_blink_low_def_backline(caster: Dictionary, allies: Array, opponents: Array, d: Dictionary, state: Dictionary) -> bool:
	# 9.27（C 层）：候选池先按"可达 lane"过滤 —— 隔断还没释放就不许瞬移过去
	# （现象 P4：偷袭者 refresh_on_kill=true，清空自己路后可无限跳到别路后排）。
	var target := BattleSimulator._lowest_def_backline(caster, _opponents_in_reachable_lanes(caster, opponents, state))
	if target.is_empty():
		return false
	_mark_vfx_target(caster, target)
	caster.blink_target_uid = str(target.get("uid", ""))
	var side := -1.0 if str(caster.get("team", "")) == "player" else 1.0
	caster.pos = target.pos + Vector2(28.0 * side, 0.0)
	var was_alive := bool(target.get("alive", false))
	# 4 星：突进同时给目标挂减防。原稿写的是「降低 5 点防御」的绝对值，
	# 绝对值不随星级缩放，改成百分比（设计文档 §5.7）。
	# def_down_pct 只在 4 星的 star4 覆写里有，1~3 星不挂这个状态。
	var shred := float(d.get("def_down_pct", 0.0))
	if shred > 0.0:
		StatusEffectService.add_status(target, "defense_down",
			float(d.get("duration", 5.0)), {"pct": shred})
	DamageService.apply_damage(target, maxi(1, int(round(float(caster.atk) * float(d.get("damage_atk_pct", 2.0))))), false)
	BattleSimulator._handle_attack_kill(caster, target, state, allies, opponents, was_alive)
	return was_alive and not bool(target.get("alive", false))


static func _skill_front_cone_stun(caster: Dictionary, opponents: Array, d: Dictionary, state: Dictionary) -> void:
	var target := _nearest(caster, opponents)
	if target.is_empty():
		return
	_mark_vfx_target(caster, target)
	DamageService.apply_damage(target, maxi(1, int(round(float(caster.atk) * float(d.get("damage_atk_pct", 1.5))))), false)
	StatusEffectService.add_status(target, "stun", _dark_duration(float(d.get("stun_sec", 1.0)), caster, state), {})

static func _skill_element_meteor(caster: Dictionary, opponents: Array, d: Dictionary) -> void:
	var target := _nearest(caster, opponents)
	if target.is_empty():
		return
	_mark_vfx_target(caster, target)
	for o in opponents:
		if bool(o.get("alive", false)) and _can_target(caster, o, opponents) and target.pos.distance_to(o.pos) <= float(d.get("aoe_radius", 250.0)):
			DamageService.apply_damage(o, maxi(1, int(d.get("skill_damage", 240))), true)
			_apply_attribute_effect(str(d.get("element", "fire")), caster, o)


# 11.05 圣愈祭司减强（用户：「完全打不进」）：
#   * 以前每 5 秒对**全队所有单位（含自己）**清状态 + 回 20% + 加 15% 护盾，护盾还没有上限，
#     打 30 秒自己就叠到 90% 最大生命的盾，外加每次回 20% 血。
#   * 现在只作用于自己和身边 HOLY_PURIFY_RADIUS 内的友军；自己只拿护盾、不回血；
#     护盾刷新到 shield_pct 封顶，不再累加。
const HOLY_PURIFY_RADIUS := 250.0

static func _skill_holy_purify(caster: Dictionary, allies: Array, d: Dictionary) -> void:
	var radius := float(d.get("heal_radius", HOLY_PURIFY_RADIUS))
	for a in allies:
		if not bool(a.get("alive", false)):
			continue
		var is_self := is_same(a, caster)
		if not is_self and Vector2(caster.pos).distance_to(Vector2(a.pos)) > radius:
			continue
		a.statuses = {}
		if not is_self:
			_heal_unit(a, maxi(1, int(round(float(a.max_hp) * float(d.get("heal_pct", 0.20))))))
		var shield_cap := maxi(1, int(round(float(a.max_hp) * float(d.get("shield_pct", 0.15)))))
		_grant_shield(a, shield_cap, shield_cap)


# 9.23 第五批：返回值改成 bool = 「这一下真的开始蓄力了」。
#
# 调用方（BattleSimulator._tick_skills）据此补 `apocalypse_charge` 事件 —— 用户口径
# 「技能开始蓄力的音效**仅播放一次**」。用返回值而不是让本函数自己发事件：
# 本函数与 `BattleSimulator` 是兄弟模块，反向引用会形成类级循环依赖。
static func _skill_apocalypse_charge(caster: Dictionary, state: Dictionary, d: Dictionary) -> bool:
	if caster.has("apocalypse_due"):
		return false
	var shield := maxi(1, int(round(float(caster.max_hp) * float(d.get("charge_shield_pct", 0.10)))))
	_grant_shield(caster, shield)
	caster.apocalypse_due = float(state.elapsed) + float(d.get("charge_sec", 2.0))
	caster.apocalypse_damage_atk_pct = float(d.get("damage_atk_pct", 2.5))
	caster.apocalypse_ignore_def = bool(d.get("ignore_def", true))
	state.log.append(TranslationServer.translate("log_arbiter_charging"))
	return true


# 9.23 第五批：返回值改成 int = 「这一下真的召唤出了几个分身」。
#
# 用户口径：「镜像魔君的技能是在**召唤分身时**播放音效，而不是一直播放」。
# 该技能 `skill_ready = elapsed + 1.0`（调用方设的），也就是每秒都会被调用一次，
# 但绝大多数调用都被下面这个 `should_have <= have` 提前返回 —— 真正「召唤」的只有
# 分身数量变化的那一次。返回值就是那次判定的结果，调用方据此补 `mirror_clone` 事件。
static func _skill_mirror_clone(caster: Dictionary, state: Dictionary, d: Dictionary) -> int:
	var missing := 1.0 - (float(caster.hp) / float(maxi(1, int(caster.max_hp))))
	var should_have := int(floor(missing / float(d.get("clone_per_missing_hp_pct", 0.25))))
	var have := int(caster.get("mirror_clones_spawned", 0))
	if should_have <= have:
		return 0
	for idx in range(have + 1, should_have + 1):
		var clone := caster.duplicate(true)
		var inherited_money_multiplier := maxf(1.0, float(caster.get("money_set_multiplier", 1.0)))
		var inherited_money_hp_multiplier := maxf(1.0, float(caster.get("money_set_hp_multiplier", inherited_money_multiplier)))
		# Every lane has its own boss. Keep the summon prefix for treasure rules,
		# but include the caster identity so one lane's death cannot own another.
		clone.uid = "%s_mirror_%s_%d" % [str(caster.team), str(caster.uid), idx]
		clone.hp = maxi(1, int(round(float(caster.max_hp) / inherited_money_hp_multiplier * float(d.get("clone_hp_pct", 0.30)))))
		clone.max_hp = clone.hp
		clone.atk = maxi(1, int(round(float(caster.atk) / inherited_money_multiplier * float(d.get("clone_atk_pct", 1.00)))))
		clone.defense = int(d.get("clone_def", 0))
		clone.mres = int(d.get("clone_def", 0))
		clone.alive = true
		clone.statuses = {}
		clone.erase("money_set_multiplier")
		clone.erase("money_set_hp_multiplier")
		clone.skill_ready = 9999.0
		if str(caster.team) == "enemy":
			state.enemy.append(clone)
		else:
			state.player.append(clone)
	caster.mirror_clones_spawned = should_have
	return should_have - have


static func _skill_bubble_dream(caster: Dictionary, allies: Array, opponents: Array, d: Dictionary, state: Dictionary = {}) -> void:
	var ally := _lowest_hp_ratio(allies)
	if not ally.is_empty():
		# The heal target is chosen before healing changes the HP ordering.
		if state.has("visual_events"):
			state.visual_events.append({"type": "buff_apply", "skill_id": "bubble_dream_heal", "source_uid": str(caster.get("uid", "")), "target_uid": str(ally.get("uid", ""))})
		_heal_unit(ally, int(d.get("heal", 160)))
	var target := _nearest(caster, opponents)
	caster.vfx_skill_target_uid = ""
	if not target.is_empty():
		_mark_vfx_target(caster, target)
		StatusEffectService.add_status(target, "slow", 3.0, {"move_pct": float(d.get("slow_pct", 0.30)), "attack_speed_pct": float(d.get("slow_pct", 0.30))})
		DamageService.apply_damage(target, int(d.get("burst_damage", 140)), true)


static func _skill_holy_song(caster: Dictionary, allies: Array, d: Dictionary, state: Dictionary = {}) -> void:
	var cleanse_keys := ["slow", "attack_down", "silence", "stun", "interrupt", "defense_down", "defense_flat_down", "heal_reduction"]
	var candidates: Array = []
	var healed: Array = []
	for a in allies:
		if not bool(a.get("alive", false)):
			continue
		healed.append(a)
		_heal_unit(a, maxi(1, int(round(float(a.max_hp) * float(d.get("heal_pct", 0.15))))))
		if not bool(d.get("cleanse_control", true)) or typeof(a.get("statuses", null)) != TYPE_DICTIONARY:
			continue
		for key in cleanse_keys:
			if a.statuses.has(key):
				candidates.append(a)
				break
	caster.vfx_skill_target_uid = ""
	_mark_vfx_targets(caster, healed)
	if candidates.is_empty():
		return
	var chosen: Dictionary = candidates[RngService.rng.randi_range(0, candidates.size() - 1)]
	if state.has("visual_events"):
		state.visual_events.append({"type": "buff_apply", "skill_id": "holy_song_cleanse", "source_uid": str(caster.get("uid", "")), "target_uid": str(chosen.get("uid", ""))})
	for key in cleanse_keys:
		chosen.statuses.erase(key)


static func _skill_twin_strike(caster: Dictionary, state: Dictionary, d: Dictionary) -> void:
	# A second cooldown can elapse without any deaths. A per-caster sequence is
	# unique in that case; total_deaths alone reused a still-living twin's UID.
	var summon_index := int(caster.get("twin_clones_spawned", 0)) + 1
	caster.twin_clones_spawned = summon_index
	var clone := caster.duplicate(true)
	var inherited_money_multiplier := maxf(1.0, float(caster.get("money_set_multiplier", 1.0)))
	var inherited_money_hp_multiplier := maxf(1.0, float(caster.get("money_set_hp_multiplier", inherited_money_multiplier)))
	clone.uid = "%s_twin_%d" % [str(caster.uid), summon_index]
	# 11.28 用户定：分身生命 = 放技能那一刻本体**当前**生命的 clone_hp_pct（本体只剩 800 就是 240），
	# 不再按本体最大生命算。金钱套那一份照旧剥掉。
	clone.hp = maxi(1, int(round(float(caster.hp) / inherited_money_hp_multiplier * float(d.get("clone_hp_pct", 0.30)))))
	clone.max_hp = clone.hp
	clone.atk = maxi(1, int(round(float(caster.atk) / inherited_money_multiplier * float(d.get("clone_atk_pct", 0.40)))))
	# 11.28 用户定：分身的血条不要一出来就是满格。只给表现层用的「血条满格值」= 本体最大生命
	# （同样剥掉金钱套），血条长度 = 分身生命 ÷ 本体最大生命。模拟一律不读这个键。
	clone["hp_bar_max"] = maxi(int(clone.max_hp), int(round(float(caster.max_hp) / inherited_money_hp_multiplier)))
	clone.statuses = {}
	clone.erase("money_set_multiplier")
	clone.erase("money_set_hp_multiplier")
	clone.skill_ready = 9999.0
	if str(caster.team) == "player": state.player.append(clone)
	else: state.enemy.append(clone)


static func _skill_arrow_rain(caster: Dictionary, opponents: Array, d: Dictionary) -> void:
	var targets := _nearest_n(caster, opponents, int(d.get("targets", 5)))
	caster.vfx_skill_target_uid = ""
	_mark_vfx_targets(caster, targets)
	# 12.02 用户定：箭雨改物理伤害（吃防御，不吃魔抗）。
	DamageService.set_skill_physical(true)
	for o in targets:
		# 11.16 用户定 70%（以前写死 0.85），改读数据。
		DamageService.apply_damage(o, maxi(1, int(round(float(caster.atk) * float(d.get("damage_atk_pct", 0.70))))), false)
	DamageService.set_skill_physical(false)


static func _skill_steel_order(caster: Dictionary, allies: Array, d: Dictionary) -> void:
	var targets := _nearest_n(caster, allies, int(d.get("buff_targets", 3)))
	caster.vfx_skill_target_uid = ""
	_mark_vfx_targets(caster, targets)
	for a in targets:
		if not bool(a.get("alive", false)):
			continue
		StatusEffectService.add_status(a, "damage_reduction", float(d.get("duration", 8.0)), {"pct": float(d.get("damage_reduction", 0.20))})
		StatusEffectService.add_status(a, "speed_bonus", float(d.get("duration", 8.0)), {"pct": float(d.get("aspd_bonus", 0.20))})
		StatusEffectService.add_status(a, "control_time_reduction", float(d.get("duration", 8.0)), {"pct": float(d.get("control_time_reduction", 0.30))})


static func _skill_time_slow(caster: Dictionary, opponents: Array, d: Dictionary) -> void:
	StatusEffectService.add_status(caster, "dodge_bonus", 1.2, {"pct": 0.50})
	var affected: Array = []
	for o in opponents:
		if bool(o.get("alive", false)) and _can_target(caster, o, opponents):
			affected.append(o)
			StatusEffectService.add_status(o, "slow", float(d.get("duration", 5.0)), {"move_pct": float(d.get("slow_pct", 0.35)), "attack_speed_pct": float(d.get("slow_pct", 0.35))})
	caster.vfx_skill_target_uid = ""
	_mark_vfx_targets(caster, affected)


static func _skill_gold_charge(caster: Dictionary, opponents: Array, d: Dictionary, state: Dictionary) -> void:
	# 9.27（C 层）：黄金重骑是"唯一一条没被 _skill_target_in_range 挡住的非全局技能"，
	# 以前会隔着半张地图（甚至跨过还立着的隔断）直接冲锋到 _nearest 身上。
	# 这里把目标池收窄到"可达 lane"：隔断未释放时选不中别路目标 → 本路也没敌人就不放。
	var target := _nearest(caster, _opponents_in_reachable_lanes(caster, opponents, state))
	if target.is_empty(): return
	_mark_vfx_target(caster, target)
	caster.pos = target.pos + Vector2(-24, 0) if str(caster.team) == "player" else target.pos + Vector2(24, 0)
	DamageService.apply_damage(target, gold_charge_damage(caster, target, d), true)
	StatusEffectService.add_status(target, "stun", float(d.get("stun_sec", 1.2)), {})


# 12.02 用户定：数据里的 bonus_vs_higher_hp 以前没有任何代码读，现在生效 ——
# 冲锋命中时，目标**当前**生命高于自己当前生命，这一下真实伤害 ×(1 + bonus)。
# 判定口径与审判剑士的 balance_judge 相同（BattleSimulator._perform_attack）。
static func gold_charge_damage(caster: Dictionary, target: Dictionary, d: Dictionary) -> int:
	var damage := int(d.get("skill_damage", 240))
	var bonus := float(d.get("bonus_vs_higher_hp", 0.0))
	if bonus > 0.0 and int(target.get("hp", 0)) > int(caster.get("hp", 0)):
		damage = int(round(float(damage) * (1.0 + bonus)))
	return damage


static func _skill_king_aura(caster: Dictionary, allies: Array, d: Dictionary) -> void:
	var radius := float(d.get("aura_radius", 2)) * ATTACK_RANGE_SCALE
	var affected: Array = []
	for a in allies:
		if bool(a.get("alive", false)) and caster.pos.distance_to(a.pos) <= radius:
			affected.append(a)
			# 暴击挂在这次加速状态上，光环断了就没了（以前写进 crit_bonus，永久保留）。
			StatusEffectService.add_status(a, "speed_bonus", 2.2, {"pct": float(d.get("ally_aspd_bonus", 0.25)), "crit_pct": float(d.get("ally_crit_bonus", 0.15))})
	caster.vfx_skill_target_uid = ""
	_mark_vfx_targets(caster, affected)


static func _skill_shell_guard(caster: Dictionary, d: Dictionary) -> void:
	StatusEffectService.add_status(caster, "damage_reduction", float(d.get("duration", 5.0)), {"pct": float(d.get("reduction", 0.50))})


# --- 法阵友军（终局守护者）---------------------------------------------------
# 五档按玩家自己的法阵血量发放（FormationAllyService.ally_id_for_hp），每边一只。
# 除焰爪外全是全场技，靠 skill_global 跳过 _skill_target_in_range 的射程判定 ——
# 近战体型也能从后排放全场大招。11.16 起首发和棋子一样先走满一次 skill_cd
# （opening_cd 已不再读取）。友军没有存活时限，活多久全看战况。

# 全场技的目标集合。空数组 = 场上没有可打的敌人，调用方据此不消耗冷却。
static func _living_targets(caster: Dictionary, opponents: Array) -> Array:
	var out := []
	for o in opponents:
		if bool(o.get("alive", false)) and _can_target(caster, o, opponents):
			out.append(o)
	return out


# 焰爪魔灵（1-10 血）：唯一的自保型守护者，只回自己。护盾不会自然衰减、只被伤害
# 吃掉，所以必须封顶，否则打满一场能叠出十几层。
static func _skill_ally_self_sustain(caster: Dictionary, d: Dictionary) -> void:
	_heal_unit(caster, maxi(0, int(d.get("self_heal", 200))))
	var cap := maxi(0, int(d.get("shield_cap", 300)))
	var gain := maxi(0, int(d.get("self_shield", 100)))
	_grant_shield(caster, gain, cap)


# 暗狱锁魂者（11-20 血）：全体眩晕 + 减攻速。只降攻速不降移速——移速降了会让敌人
# 卡在半路上，视觉上像卡顿而不像被控。
static func _skill_ally_mass_stun(caster: Dictionary, opponents: Array, d: Dictionary) -> bool:
	var targets := _living_targets(caster, opponents)
	if targets.is_empty():
		return false
	for o in targets:
		StatusEffectService.add_status(o, "stun", float(d.get("stun_sec", 1.5)), {})
		StatusEffectService.add_status(o, "slow", float(d.get("aspd_down_duration", 3.0)), {
			"attack_speed_pct": float(d.get("aspd_down_pct", 0.50)), "move_pct": 0.0,
		})
	return true


# 深渊噬兽（21-30 血）：全体沉默。silence 在 _tick_skills 开头直接 continue，是全游戏
# 最硬的 debuff——对面所有奶妈和核弹在这几秒里一个都放不出来。Boss 时长减半。
static func _skill_ally_mass_silence(caster: Dictionary, opponents: Array, d: Dictionary) -> bool:
	var targets := _living_targets(caster, opponents)
	if targets.is_empty():
		return false
	for o in targets:
		StatusEffectService.add_status(o, "silence", float(d.get("silence_sec", 3.5)), {})
	return true


# 炼狱焚界者（31-40 血）：全场灼烧 + 减攻。价值在减攻，伤害是附赠。
# burn 是每秒结算的固定 dps（不同于按最大生命百分比的中毒），所以血量基准一变
# 就必须跟着调——见 data/formation/formation_allies.json 的 burn_dps。
static func _skill_ally_inferno(caster: Dictionary, opponents: Array, d: Dictionary) -> bool:
	var targets := _living_targets(caster, opponents)
	if targets.is_empty():
		return false
	var dur := float(d.get("burn_duration", 5.0))
	for o in targets:
		StatusEffectService.add_status(o, "burn", dur, {"dps": float(d.get("burn_dps", 100.0)), "tick_left": 0.0})
		StatusEffectService.add_status(o, "attack_down", float(d.get("attack_down_duration", 5.0)), {
			"pct": float(d.get("attack_down_pct", 0.25)),
		})
	return true


# 深渊魔君·厄夜（41-50 血）：全场流星雨，无视防御。11.16 起首发也要先等满 skill_cd。
static func _skill_ally_meteor(caster: Dictionary, opponents: Array, d: Dictionary) -> bool:
	var targets := _living_targets(caster, opponents)
	if targets.is_empty():
		return false
	var dmg := maxi(1, int(d.get("meteor_damage", 800)))
	for o in targets:
		DamageService.apply_damage(o, dmg, true)
	return true
