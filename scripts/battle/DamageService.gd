class_name DamageService
extends RefCounted

const MIN_HP_DAMAGE := 1
const BattleFrenzy := preload("res://scripts/battle/BattleFrenzyService.gd")

static var _stat_state: Dictionary = {}
static var _stat_source_uid := ""
# 10.09 bug 文档第 4 条（元素伤害没进结算面板）：结算面板的「本回合总造成伤害」是按
# owner_slot 汇总 `unit_stats[uid].damage_dealt` 得来的。可有些伤害根本没有「棋子身份」——
# 自爆灵阵亡后的死亡爆炸（连同它挂上的毒）、寄生灵分身打出的伤害。它们既不是这一击的
# 攻击者、也不在 `unit_stats` 里，谁都认领不到，于是直接从总伤害里消失（实测见
# work/_qa_1009/probe_attr_paths.gd：爆炸 250 + 毒 850 全没被计入）。
#
# `_element_owner_slot >= 0` 时开一条旁路：本次伤害只记进 `state.element_damage_by_slot`，
# 不写任何棋子的 `damage_dealt`。用户明确要求「把这类伤害计入本回合总造成伤害里，
# 但不计入棋子的个人伤害里」，这条旁路就是那个口径的落点。
static var _element_owner_slot := -1
# 「无归属来源」的 fighter 用这个字段声明自己的输出该记在哪个 owner_slot 名下。
# 目前只有寄生灵分身带它（见 BattleSimulator._maybe_spawn_parasite_clone）。
const UNATTRIBUTED_OWNER_KEY := "unattributed_owner_slot"
# 9.24 神7：StatusEffectService._apply_dot_damage 结算中毒 / 流血 / 灼烧期间置 true。
# 带 dot_pass 的无敌（神族每 5 秒那 1 秒）只挡普攻与技能，这类持续伤害照样打进来。
static var _dot_damage_active := false

# Floating hit-number context. Callers tag the current damage so the central
# emit in apply_damage can decide whether it surfaces a number. Only crit basics
# and skill hits are shown; normal basics, DoT ticks and every unclassified path
# stay silent (default kind = "").
static var _hit_kind := ""
static var _hit_is_crit := false
# Attacker race ("god"/"dark"/"undead"/"human"/...), used to color normal-attack
# numbers on the renderer side.
static var _hit_source_race := ""
static var _hit_skill_id := ""
static var _hit_shake_group := ""
# 10.18：宝藏反应伤害（元素四件套 / 自爆灵爆炸 / 亡魂反击）用的表现来源。只进 hit_number
# 事件给特效定位（亡魂从谁身上飞出、毒爆以谁为中心），**不**参与伤害统计归属。
static var _hit_fx_source_uid := ""
# 宝藏反应伤害的 hit kind。跳数字，但它不是普攻也不是技能 —— 赤卫格挡、闪避这些
# 只认 basic / skill 的判定不会碰到它，玩法不变。
const HIT_KIND_TREASURE := "treasure"


static func current_battle_elapsed() -> float:
	return float(_stat_state.get("elapsed", 0.0))

static func set_hit_context(kind: String, is_crit: bool = false, source_race: String = "", skill_id: String = "", shake_group: String = "") -> void:
	_hit_shake_group = shake_group
	_hit_kind = kind
	_hit_is_crit = is_crit
	_hit_source_race = source_race
	_hit_skill_id = skill_id

# 宝藏反应伤害常在别的攻击结算中途触发（亡魂反击在击杀回调里、自爆在致死回调里），
# 所以压入前先存下当前上下文，结算完原样还回去。返回值交给 restore_hit_context()。
# number_tone：伤害数字的配色标记（走 hit_number 的 race 字段，BattleVfx 按它挑颜色），
# 例如 "treasure_fire" / "treasure_blood" / "treasure_toxic"。空串 = 宝藏伤害的默认技能色。
static func push_treasure_hit_context(skill_id: String, fx_source_uid: String = "", number_tone: String = "") -> Dictionary:
	var saved := {"kind": _hit_kind, "crit": _hit_is_crit, "race": _hit_source_race,
		"skill_id": _hit_skill_id, "fx_source": _hit_fx_source_uid, "shake_group": _hit_shake_group}
	_hit_shake_group = ""
	_hit_kind = HIT_KIND_TREASURE
	_hit_is_crit = false
	_hit_source_race = number_tone
	_hit_skill_id = skill_id
	_hit_fx_source_uid = fx_source_uid
	return saved

static func restore_hit_context(saved: Dictionary) -> void:
	_hit_shake_group = str(saved.get("shake_group", ""))
	_hit_kind = str(saved.get("kind", ""))
	_hit_is_crit = bool(saved.get("crit", false))
	_hit_source_race = str(saved.get("race", ""))
	_hit_skill_id = str(saved.get("skill_id", ""))
	_hit_fx_source_uid = str(saved.get("fx_source", ""))

static func clear_hit_context() -> void:
	_skill_physical = false
	_hit_shake_group = ""
	_hit_fx_source_uid = ""
	_hit_kind = ""
	_hit_is_crit = false
	_hit_source_race = ""
	_hit_skill_id = ""

# Central damage-number emit. Rides the same state.visual_events channel the
# renderer already consumes (and that the replay records per frame), so numbers
# work identically in live play and playback. Only crit basics and skill hits
# surface — everything else is filtered out by the tag set at the call site.
static func _maybe_emit_hit_number(target: Dictionary, hp_damage: int) -> void:
	if hp_damage <= 0 or _stat_state.is_empty():
		return
	# Basic attacks (crit or not) and skill hits surface; DoT ticks, treasure
	# reactions and other unclassified paths stay silent (kind == "").
	var show := _hit_kind == "skill" or _hit_kind == "basic" or _hit_kind == HIT_KIND_TREASURE
	if not show:
		return
	var event := {
		"type": "hit_number",
		"kind": "dmg",
		"shake_group": _hit_shake_group if not _hit_shake_group.is_empty() else str(current_battle_elapsed()),
		"crit": _hit_is_crit,
		# 宝藏伤害按技能伤害的样式显示数字。
		"skill": _hit_kind == "skill" or _hit_kind == HIT_KIND_TREASURE,
		"race": _hit_source_race,
		"source_uid": _stat_source_uid,
		"target_uid": str(target.get("uid", "")),
		"target_uids": [str(target.get("uid", ""))],
		"skill_id": _hit_skill_id,
		"amount": hp_damage,
		"is_crit": _hit_is_crit,
		"is_lethal": not bool(target.get("alive", true)),
	}
	if _hit_kind == HIT_KIND_TREASURE:
		event["treasure"] = true
		if not _hit_fx_source_uid.is_empty():
			event["fx_source_uid"] = _hit_fx_source_uid
	_append_presentation_event(event)

# A successful dodge has no HP damage, so it needs its own presentation cue.
# Keep the existing RNG roll and gameplay result untouched.
static func _emit_dodge_miss(target: Dictionary) -> void:
	if _stat_state.is_empty() or not _hit_kind in ["basic", "skill"]:
		return
	var uid := str(target.get("uid", ""))
	if uid.is_empty():
		return
	_append_presentation_event({
		"type": "hit_number",
		"kind": "miss",
		"source_uid": _stat_source_uid,
		"target_uid": uid,
		"target_uids": [uid],
		"skill_id": _hit_skill_id,
		"skill": _hit_kind == "skill",
		"race": _hit_source_race,
		"amount": 0,
		"is_crit": false,
		"is_lethal": false,
		"visibility_priority": "important",
	})

# 赤卫（block_guard）格挡成功：本次伤害整段归零，没有任何数字可以表现它。
# 补一条纯表现事件给 BattleVfx 画格挡壁；格挡的随机判定在上面已经掷完，
# 这里不读写战斗状态、不消耗 RngService。source = 格挡者，target = 被挡的攻击者。
static func _emit_block(target: Dictionary) -> void:
	if _stat_state.is_empty():
		return
	var uid := str(target.get("uid", ""))
	if uid.is_empty():
		return
	var attacker_uids: Array = [] if _stat_source_uid.is_empty() else [_stat_source_uid]
	_append_presentation_event({
		"type": "unit_skill_proc",
		"skill_id": "block_guard",
		"source_uid": uid,
		"target_uid": _stat_source_uid,
		"target_uids": attacker_uids,
		"amount": 0,
		"is_crit": false,
		"is_lethal": false,
	})

# Heal numbers always surface (they are far rarer than attacks). Called from
# _heal_unit with the real post-clamp amount.
static func emit_heal_number(target: Dictionary, amount: int) -> void:
	if amount <= 0 or _stat_state.is_empty():
		return
	_append_presentation_event({
		"type": "hit_number",
		"kind": "heal",
		"source_uid": _stat_source_uid if not _stat_source_uid.is_empty() else str(target.get("uid", "")),
		"target_uid": str(target.get("uid", "")),
		"target_uids": [str(target.get("uid", ""))],
		"skill_id": _hit_skill_id if not _hit_skill_id.is_empty() else "heal",
		"amount": amount,
		"is_crit": false,
		"is_lethal": false,
	})

# --- D4: four-beat basic attack chain -----------------------------------------
# Emission order per attack is attack_start -> [projectile_spawn] -> impact ->
# hit_number -> death, which is also the order the Director plays them back on
# the attacker's action track. These are pure-data appends on the same
# state.visual_events channel hit_number already rides, so replay capture records
# them unchanged. None of them read or write combat state or consume RngService.

static func emit_attack_start(attacker: Dictionary, target: Dictionary, skill_id: String, ranged: bool) -> void:
	var attacker_uid := str(attacker.get("uid", ""))
	if attacker_uid.is_empty():
		return
	var target_uid := str(target.get("uid", ""))
	var target_uids: Array = [target_uid] if not target_uid.is_empty() else []
	_append_presentation_event({
		"type": "attack_start",
		"source_uid": attacker_uid,
		"target_uid": target_uid,
		"target_uids": target_uids,
		"skill_id": skill_id,
		"amount": 0,
		"is_crit": false,
		"is_lethal": false,
	})
	if not ranged:
		return
	_append_presentation_event({
		"type": "projectile_spawn",
		"source_uid": attacker_uid,
		"target_uid": target_uid,
		"target_uids": target_uids,
		"skill_id": skill_id,
		"amount": 0,
		"is_crit": false,
		"is_lethal": false,
	})


# Contact beat. The damage number is a separate event, so this one deliberately
# carries no amount: it only has to say "this body was struck, and how hard".
static func emit_impact(attacker: Dictionary, target: Dictionary, skill_id: String, is_crit: bool) -> void:
	var attacker_uid := str(attacker.get("uid", ""))
	var target_uid := str(target.get("uid", ""))
	if attacker_uid.is_empty() or target_uid.is_empty():
		return
	_append_presentation_event({
		"type": "impact",
		"source_uid": attacker_uid,
		"target_uid": target_uid,
		"target_uids": [target_uid],
		"skill_id": skill_id,
		"amount": 0,
		"is_crit": is_crit,
		"is_lethal": false,
	})


# source_uid is the unit that dies, not the killer: the Director cancels the
# remaining actions on that uid's own track when it sees this event.
static func emit_death(victim: Dictionary) -> void:
	var uid := str(victim.get("uid", ""))
	if uid.is_empty():
		return
	_append_presentation_event({
		"type": "death",
		"source_uid": uid,
		"target_uids": [],
		"skill_id": "death",
		"amount": 0,
		"is_crit": false,
		"is_lethal": true,
		"killer_uid": str(victim.get("killer_uid", "")),
	})


static func _append_presentation_event(event: Dictionary) -> void:
	# Opening-phase (elapsed == 0) effects fire before the renderer seeds; skip them
	# so battle start doesn't flash a burst of numbers.
	if float(_stat_state.get("elapsed", 0.0)) <= 0.0:
		return
	if not _stat_state.has("visual_events") or typeof(_stat_state.visual_events) != TYPE_ARRAY:
		_stat_state.visual_events = []
	event["time"] = float(_stat_state.get("elapsed", 0.0))
	_stat_state.visual_events.append(event)

static func begin_stat_context(state: Dictionary, source: Dictionary) -> void:
	_stat_state = state
	_stat_source_uid = str(source.get("uid", ""))
	# 10.09 第 4 条：无归属来源（寄生灵分身等）在 fighter 上带 UNATTRIBUTED_OWNER_KEY，
	# 它的输出照常按 owner_slot 入账，只是不进任何棋子的 damage_dealt。
	_element_owner_slot = int(source.get(UNATTRIBUTED_OWNER_KEY, -1))

static func begin_stat_source_uid(state: Dictionary, source_uid: String) -> void:
	_stat_state = state
	_stat_source_uid = source_uid
	_element_owner_slot = -1

static func set_stat_state(state: Dictionary) -> void:
	_stat_state = state

static func set_stat_source_uid(source_uid: String) -> void:
	_stat_source_uid = source_uid

static func clear_stat_context() -> void:
	_hit_shake_group = ""
	_stat_source_uid = ""
	_element_owner_slot = -1
	# Reset the hit tag too: this is called at every attack/skill/status boundary,
	# so it doubles as a safety net that keeps a "basic"/"skill" tag from leaking
	# into later damage (treasure reactions, DoT ticks, etc.).
	_hit_kind = ""
	_hit_is_crit = false
	_hit_source_race = ""
	_hit_skill_id = ""
	_hit_fx_source_uid = ""

static func current_stat_source_uid() -> String:
	return _stat_source_uid

# 当前是否处在「元素伤害旁路」里；>= 0 表示这份伤害进 state.element_damage_by_slot。
static func current_element_owner_slot() -> int:
	return _element_owner_slot

static func set_element_owner_slot(slot: int) -> void:
	_element_owner_slot = slot

static func record_heal(target: Dictionary, amount: int) -> void:
	if amount <= 0 or _stat_state.is_empty():
		return
	var source_uid := _stat_source_uid
	if source_uid.is_empty():
		source_uid = str(target.get("uid", ""))
	_add_stat_value(source_uid, "healing_done", amount)

static func record_forced_hp_loss(target: Dictionary, amount: int = -1, count_source: bool = true) -> void:
	if _stat_state.is_empty():
		return
	var loss := amount
	if loss < 0:
		loss = int(target.get("hp", 0))
	if loss <= 0:
		return
	var previous_source := _stat_source_uid
	if not count_source:
		_stat_source_uid = ""
	_record_damage(target, loss)
	_stat_source_uid = previous_source

static func record_status_applied(kind: String, duration: float, is_negative: bool) -> void:
	if duration <= 0.0 or _stat_state.is_empty() or _stat_source_uid.is_empty():
		return
	var bucket_key := "debuffs" if is_negative else "buffs"
	if not _stat_state.has("unit_stats") or typeof(_stat_state.unit_stats) != TYPE_DICTIONARY:
		return
	if not _stat_state.unit_stats.has(_stat_source_uid):
		return
	var entry: Dictionary = _stat_state.unit_stats[_stat_source_uid]
	if not entry.has(bucket_key) or typeof(entry[bucket_key]) != TYPE_DICTIONARY:
		entry[bucket_key] = {}
	var bucket: Dictionary = entry[bucket_key]
	bucket[kind] = float(bucket.get(kind, 0.0)) + duration
	entry[bucket_key] = bucket
	_stat_state.unit_stats[_stat_source_uid] = entry

static func damage_reduction(defense: int) -> float:
	var d := maxi(0, defense)
	return float(d) / float(100 + d)

# 11.01：受到伤害的修正同类相加（减伤为负、易伤为正），最多减到 30%。
# 防御、来源减伤、狂暴系数是别的类，仍各自相乘。
const INCOMING_DAMAGE_MIN_MUL := 0.30
# 闪避上限。各来源按 1-(1-a)(1-b) 叠加，再夹到这个值。
const DODGE_CAP := 0.50

static func status_damage_taken_multiplier(target: Dictionary) -> float:
	StatusEffectService.ensure_status(target)
	var pct := 0.0
	if target.statuses.has("damage_reduction"):
		pct -= float(target.statuses.damage_reduction.get("pct", 0.0))
	if target.statuses.has("ice_vulnerable"):
		pct += float(target.statuses.ice_vulnerable.get("pct", 0.15))
	return maxf(INCOMING_DAMAGE_MIN_MUL, 1.0 + pct)


static func stack_dodge(current: float, added: float) -> float:
	return 1.0 - (1.0 - clampf(current, 0.0, 1.0)) * (1.0 - clampf(added, 0.0, 1.0))


static func dodge_chance(target: Dictionary) -> float:
	StatusEffectService.ensure_status(target)
	var chance := float(target.get("dodge", 0.0))
	if target.statuses.has("dodge_bonus"):
		chance = stack_dodge(chance, float(target.statuses.dodge_bonus.get("pct", 0.0)))
	return minf(DODGE_CAP, chance)

static func source_damage_multiplier() -> float:
	if _stat_source_uid.is_empty():
		return 1.0
	for side in ["player", "enemy"]:
		for source in _stat_state.get(side, []):
			if str(source.get("uid", "")) != _stat_source_uid:
				continue
			StatusEffectService.ensure_status(source)
			if source.statuses.has("damage_down"):
				return maxf(0.0, 1.0 - float(source.statuses.damage_down.get("pct", 0.0)))
			return 1.0
	return 1.0

static func effective_defense(target: Dictionary) -> int:
	var base := float(target.get("defense", target.get("def", 0)))
	StatusEffectService.ensure_status(target)
	if target.statuses.has("defense_flat_up"):
		base += float(target.statuses.defense_flat_up.get("amount", 0))
	if target.statuses.has("defense_flat_down"):
		base -= float(target.statuses.defense_flat_down.get("amount", 0))
	base -= float(target.get("crimson_def_break", 0))
	return maxi(0, int(round(base * StatusEffectService.defense_multiplier(target))))

# 11.05 魔抗（参考 LoL / TFT 的物理 / 魔法 / 真伤三分）：技能伤害走魔抗，普攻走防御，
# 真伤（ignore_defense）两样都不吃。减伤公式与防御相同：魔抗 ÷ (100 + 魔抗)。
# 没填魔抗的单位（教学敌人、部分召唤物等）按自身防御算，不会变成技能纸片。
static func effective_magic_resist(target: Dictionary) -> int:
	var base := int(target.get("mres", 0)) if target.has("mres") else int(target.get("defense", 0))
	# 11.18 死侍光环：临时加魔抗（mres_flat_up），与 defense_flat_up 对称。
	StatusEffectService.ensure_status(target)
	if target.statuses.has("mres_flat_up"):
		base += int(round(float(target.statuses.mres_flat_up.get("amount", 0))))
	return maxi(0, base)


# 这一击是否按技能（魔法）伤害结算：施法派发里统一打的 "skill" 标记，或调用方显式指定。
static func is_magic_hit(force_magic: bool = false) -> bool:
	if force_magic:
		return true
	return _hit_kind == "skill" and not _skill_physical


# 12.02 用户定：个别主动技能（目前只有星轨猎人的箭雨）按物理伤害结算 —— 吃防御、不吃魔抗。
# 只改「用哪个抗性」，hit kind 仍是 "skill"：伤害数字、闪避、赤卫格挡的判定都不变。
# 调用方在自己的伤害循环前后成对开关；clear_hit_context() 也会顺手复位。
static var _skill_physical := false

static func set_skill_physical(enabled: bool) -> void:
	_skill_physical = enabled


static func skill_hit_lands(target: Dictionary) -> bool:
	if not bool(target.get("alive", true)):
		return false
	StatusEffectService.ensure_status(target)
	if target.statuses.has("invulnerable"):
		return false
	var landed := RngService.rng.randf() >= dodge_chance(target)
	if not landed:
		_emit_dodge_miss(target)
	return landed


# 11.24 用户定：PVP 开场保护。对战（含决赛）开打后的头 PVP_OPENING_GUARD_SEC 秒，
# 所有棋子 / 佣兵 / 法阵友军受到的伤害（普攻、技能、真伤、持续伤害）降低 PVP_OPENING_GUARD_PCT，
# 避免一开场就被秒。打怪和 Boss 回合没有这层保护；小怪、Boss 本身也永远不受保护。
# 与其他减伤相乘，在护盾之前结算。
const PVP_OPENING_GUARD_SEC := 2.0
const PVP_OPENING_GUARD_PCT := 0.5

static func pvp_opening_guard_multiplier(target: Dictionary) -> float:
	# 开关由真实对战的开场流程打开（BattleSimulator.prepare_team_state，kind == "pvp" 时写
	# state.pvp_opening_guard）。不直接看 kind：教学的脚本对局和各检查脚本手搭的
	# {"kind": "pvp"} 状态不走那条流程，不应被这层保护改掉伤害。
	if not bool(_stat_state.get("pvp_opening_guard", false)):
		return 1.0
	if current_battle_elapsed() >= PVP_OPENING_GUARD_SEC - 0.001:
		return 1.0
	var d: Dictionary = target.get("def", {})
	if bool(d.get("is_boss", false)) or str(target.get("id", "")).begins_with("boss_") or d.has("series"):
		return 1.0
	return 1.0 - PVP_OPENING_GUARD_PCT


# skip_dodge is reserved for a multi-pulse hit that already rolled its one dodge
# check when the cast landed. Invulnerability, defense, shields and damage-taken
# modifiers are still evaluated independently for every pulse.
static func apply_damage(target: Dictionary, amount: int, ignore_defense: bool = false, skip_dodge: bool = false, magic: bool = false) -> int:
	if amount <= 0 or not bool(target.get("alive", true)):
		return 0

	StatusEffectService.ensure_status(target)
	if target.statuses.has("invulnerable"):
		if not (_dot_damage_active and bool(target.statuses.invulnerable.get("dot_pass", false))):
			return 0
	if not _dot_damage_active and _hit_kind in ["basic", "skill"] and str(target.get("def", {}).get("skill_id", "")) == "block_guard":
		if RngService.rng.randf() < float(target.get("def", {}).get("block_chance", 0.10)):
			_emit_block(target)
			return 0
	if not skip_dodge:
		if RngService.rng.randf() < dodge_chance(target):
			_emit_dodge_miss(target)
			return 0
	var remaining := amount
	if not _stat_source_uid.is_empty() and _stat_source_uid != str(target.get("uid", "")):
		remaining = maxi(MIN_HP_DAMAGE, int(ceil(float(remaining) * source_damage_multiplier())))
	# Frenzy amplifies damage caused by a unit. Environmental sudden-death
	# damage has no source uid and uses apply_sudden_death_damage().
	if not _stat_source_uid.is_empty():
		remaining = maxi(MIN_HP_DAMAGE, int(round(float(remaining) * BattleFrenzy.damage_multiplier(current_battle_elapsed()))))
	if not ignore_defense:
		var resist := effective_magic_resist(target) if is_magic_hit(magic) else effective_defense(target)
		remaining = int(ceil(float(remaining) * (1.0 - damage_reduction(resist))))
	remaining = maxi(MIN_HP_DAMAGE, int(ceil(float(remaining) * status_damage_taken_multiplier(target))))
	var opening_guard := pvp_opening_guard_multiplier(target)
	if opening_guard < 1.0:
		remaining = maxi(MIN_HP_DAMAGE, int(ceil(float(remaining) * opening_guard)))
	if int(target.get("shield", 0)) > 0:
		var absorbed := mini(int(target.shield), remaining)
		target.shield = int(target.shield) - absorbed
		remaining -= absorbed
	if remaining <= 0:
		return 0
	var hp_before := int(target.hp)
	var lethal := hp_before - remaining <= 0
	if lethal and _try_sacrifice_revive(target):
		_record_damage(target, hp_before)
		return hp_before
	target.hp = maxi(0, hp_before - remaining)
	var died_now := false
	if int(target.hp) <= 0:
		target.alive = false
		died_now = true
		# 记下致死来源，供 BattleSimulator._process_pending_kill_rewards 补结算击杀金：
		# 普攻走 _handle_attack_kill 即时结算，技能/AOE 等路径不走那条线。
		# 中毒/失血/衰减没有来源上下文（_tick_statuses 会 clear_stat_context），
		# 这里会是空串——那类死亡不结算击杀金。
		target["killer_uid"] = _stat_source_uid
	_record_damage(target, mini(hp_before, remaining))
	_maybe_emit_hit_number(target, mini(hp_before, remaining))
	if died_now:
		emit_death(target)
	return remaining


# 65s sudden death: unavoidable field true damage. It ignores defense, dodge,
# damage reduction and invulnerability, while shields still absorb it first.
# With no attacker it cannot grant kill gold, lifesteal, reflect, or dealt-damage
# credit. Sacrifice/revive mechanics remain valid.
static func apply_sudden_death_damage(target: Dictionary, amount: int) -> int:
	if amount <= 0 or not bool(target.get("alive", true)):
		return 0
	StatusEffectService.ensure_status(target)
	var remaining := amount
	if int(target.get("shield", 0)) > 0:
		var absorbed := mini(int(target.shield), remaining)
		target.shield = int(target.shield) - absorbed
		remaining -= absorbed
	if remaining <= 0:
		return 0
	var hp_before := int(target.hp)
	var previous_source_uid := _stat_source_uid
	var previous_element_slot := _element_owner_slot
	_stat_source_uid = ""
	# 环境伤害（65 秒衰减）没有主人，绝不能因为外面恰好开着元素旁路就被记到某个席位上。
	_element_owner_slot = -1
	if hp_before - remaining <= 0 and _try_sacrifice_revive(target):
		_record_damage(target, hp_before)
		_stat_source_uid = previous_source_uid
		_element_owner_slot = previous_element_slot
		return hp_before
	target.hp = maxi(0, hp_before - remaining)
	var hp_damage := mini(hp_before, remaining)
	if int(target.hp) <= 0:
		target.alive = false
		target.erase("killer_uid")
	_record_damage(target, hp_damage)
	if not bool(target.get("alive", true)):
		emit_death(target)
	_stat_source_uid = previous_source_uid
	_element_owner_slot = previous_element_slot
	return hp_damage

static func _record_damage(target: Dictionary, amount: int) -> void:
	if amount <= 0 or _stat_state.is_empty():
		return
	var target_uid := str(target.get("uid", ""))
	_add_stat_value(target_uid, "damage_taken", amount)
	# 10.09 第 4 条：处在元素旁路里时，这份伤害只进 `element_damage_by_slot`，
	# 不进任何棋子的 damage_dealt（用户口径：算进总伤害、不算进个人伤害）。
	if _element_owner_slot >= 0:
		_add_element_damage(_element_owner_slot, amount)
		return
	if not _stat_source_uid.is_empty() and _stat_source_uid != target_uid:
		_add_stat_value(_stat_source_uid, "damage_dealt", amount)


# 元素伤害旁路账本：按 owner_slot 累加。结算面板（FinalSettlementData.build）
# 会把它并进每个席位的「本回合总造成伤害」。
static func _add_element_damage(owner_slot: int, amount: int) -> void:
	if owner_slot < 0 or amount <= 0 or _stat_state.is_empty():
		return
	var bucket: Variant = _stat_state.get("element_damage_by_slot", {})
	if typeof(bucket) != TYPE_DICTIONARY:
		bucket = {}
	(bucket as Dictionary)[owner_slot] = int((bucket as Dictionary).get(owner_slot, 0)) + amount
	_stat_state["element_damage_by_slot"] = bucket

static func _add_stat_value(uid: String, key: String, amount: int) -> void:
	if uid.is_empty() or amount <= 0:
		return
	if not _stat_state.has("unit_stats") or typeof(_stat_state.unit_stats) != TYPE_DICTIONARY:
		return
	if not _stat_state.unit_stats.has(uid):
		return
	var entry: Dictionary = _stat_state.unit_stats[uid]
	entry[key] = int(entry.get(key, 0)) + amount
	_stat_state.unit_stats[uid] = entry

static func _try_sacrifice_revive(target: Dictionary) -> bool:
	if bool(target.get("sacrifice_revive_used", false)) or not target.has("sacrifice_guardian"):
		return false
	var guard_value = target.get("sacrifice_guardian", {})
	if typeof(guard_value) != TYPE_DICTIONARY:
		return false
	var guard: Dictionary = guard_value
	if not bool(guard.get("alive", false)):
		return false
	target.sacrifice_revive_used = true
	target.erase("sacrifice_guardian")
	target.hp = maxi(1, int(target.get("max_hp", target.get("hp", 1))))
	target.alive = true
	record_forced_hp_loss(guard)
	# 替死而亡，不算「死侍自己先阵亡」（4 星的全员回血不触发）。
	guard["sacrificed"] = true
	guard.hp = 0
	guard.alive = false
	emit_death(guard)
	guard.erase("guard_target_uid")
	return true



# For delayed/execute paths whose combat hit context must remain unchanged.
# Presentation metadata must never change dodge, block, RNG or damage resolution.
static func emit_confirmed_skill_damage(state: Dictionary, source: Dictionary, target: Dictionary, amount: int, skill_id: String) -> void:
	if amount <= 0 or float(state.get("elapsed", 0.0)) <= 0.0:
		return
	if not state.has("visual_events"):
		state.visual_events = []
	state.visual_events.append({
		"type": "skill_damage", "source_uid": str(source.get("uid", "")),
		"target_uid": str(target.get("uid", "")), "target_uids": [str(target.get("uid", ""))],
		"skill_id": skill_id, "amount": amount, "time": float(state.get("elapsed", 0.0)),
	})
