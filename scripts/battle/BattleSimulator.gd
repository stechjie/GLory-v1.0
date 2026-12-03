class_name BattleSimulator
extends BattleSimShared

const BattlePresentationEventSchema := preload("res://scripts/battle/BattlePresentationEvent.gd")
const MeleeNavigation := preload("res://scripts/battle/MeleeNavigation.gd")
# 人族 2 开场护盾：最大生命的百分比，需与 final status 表 04_羁绊 文案一致。
const HUMAN_SHIELD_PCT := 0.15

# 教学专用战斗。唯一入口是 BattleScreen 的 `team_mode == false` 分支，而 team_mode
# 只有 Main._select_language() → TutorialMode.start() 这一条路会留成 false，
# 所以这里恒为教学模式（联机 3v3 与离线自测都走 prepare_team_state）。
# 以后若真要做 1v1，请另起一套，不要复用本函数——它假定了教学的前提。
static func prepare_tutorial_state(kind: String) -> Dictionary:
	RngService.rng.randomize()
	var player := build_tutorial_player_fighters(kind)
	var enemy := build_tutorial_enemy_fighters(kind)
	if kind == "final":
		_add_final_formation_allies(player, enemy)
		_apply_final_round_left_right_layout(player, enemy)
	var battle_log: Array[String] = []
	var player_syn := SynergyService.current_player_flags()
	var enemy_syn := _enemy_syn_for_kind(kind)
	if player.is_empty():
		return {"kind": kind, "player": player, "enemy": enemy, "elapsed": 0.0, "next_sudden_death_tick": BattleFrenzy.SUDDEN_DEATH_SEC, "finished": true, "forced_result": {"player_wins": false, "reason": "no_player_units", "log": [TranslationServer.translate("log_no_player_units")]}}
	if enemy.is_empty():
		return {"kind": kind, "player": player, "enemy": enemy, "elapsed": 0.0, "next_sudden_death_tick": BattleFrenzy.SUDDEN_DEATH_SEC, "finished": true, "forced_result": {"player_wins": true, "reason": "no_enemy_units", "log": [TranslationServer.translate("log_enemy_empty")]}}
	battle_log.append(TranslationServer.translate("log_unit_counts") % [player.size(), enemy.size()])
	var state := {"kind": kind, "player": player, "enemy": enemy, "elapsed": 0.0, "next_sudden_death_tick": BattleFrenzy.SUDDEN_DEATH_SEC, "finished": false, "log": battle_log, "player_syn": player_syn, "enemy_deaths": 0, "total_deaths": 0, "field_death_count": 0, "mother_death_counter": 0, "dark_kill_stacks": 0, "race_trait_processed_deaths": {}, "revive_queue": [], "player_kill_gold": 0, "enemy_kill_gold": 0, "kill_gold_by_slot": {}, "player_kills": [], "enemy_kills": [], "bonus_gold": 0, "temporary_deaths": [], "visual_events": [], "unit_stats": {}}
	state["enemy_syn"] = enemy_syn
	_init_unit_stats(state)
	DamageService.set_stat_state(state)
	if TreasureService.has_set("defense"):
		for f in player:
			if not _ignores_treasure(f):
				_apply_defense_set_bonus(f)
		battle_log.append(TranslationServer.translate("log_defense_set"))
	for f in player:
		_apply_money_set_bonus(f)
	if bool(player_syn.get("human_shield", false)):
		for f in player:
			if not _ignores_treasure(f):
				f.shield = maxi(1, int(float(f.max_hp) * HUMAN_SHIELD_PCT))
		battle_log.append(TranslationServer.translate("log_human_shield"))
	if bool(enemy_syn.get("human_shield", false)):
		for f in enemy:
			if not _ignores_treasure(f):
				f.shield = maxi(1, int(float(f.max_hp) * HUMAN_SHIELD_PCT))
	_apply_opening_unit_skills(player, enemy, battle_log, state)
	BattleSimTreasures._apply_opening_treasures(player, battle_log)
	BattleSimTreasures._apply_time_compress_enemy_cooldown(player, enemy)
	_snapshot_base_stats(player + enemy)
	BattleSimTreasures.stamp_mother_counters(state)
	return state

# --- 3v3 team mode (prototype) ---------------------------------------------
static func prepare_team_state(forced_team: int = -1) -> Dictionary:
	# 3v3 keeps the normal round schedule (PvE / Boss / PvP) — BUT enemy content only
	# spawns when the opposing team actually has someone in it (a real player or a
	# host-added dummy). With no opponent, the enemy side is empty (see has_opponent
	# below): no monsters, no boss, no mercenaries, no pieces.
	var kind := RoundService.schedule_kind_for_round(GameState.round_index)
	var is_final_round := kind == "final"
	if is_final_round:
		kind = "pvp"
	var my_slot: int = NetworkService.team_local_slot if NetworkService.team_active else 0
	if my_slot < 0:
		my_slot = 0
	var my_team := GameConstants.team_of_slot(my_slot)
	if forced_team >= 0:
		my_team = forced_team
	# Canonical arrangement so every client watching this battle builds the exact
	# same state (required for deterministic identical playback). PvP: all 6 see
	# team A (slots 0-2) at the bottom vs team B (3-5). PvE/Boss: each team sees
	# their own 3 boards vs monsters.
	var ally_slots: Array
	var rival_slots: Array
	var seed_parts: Array
	# 普通 PvP 两边棋盘都不左右镜像：正上方对正下方，同房间里 A 在 1 正上方（2026-10-06，
	# 见 BattleSimShared.board_cell_pos）。决赛是左右对打，面对面镜像才对，照旧。
	var mirror_enemy := mirror_enemy_for(kind, is_final_round)
	if kind == "pvp":
		ally_slots = [0, 1, 2]
		rival_slots = [3, 4, 5]
		seed_parts = [NetworkService.shared_seed, GameState.round_index, "pvp"]
	else:
		ally_slots = [0, 1, 2] if my_team == 0 else [3, 4, 5]
		rival_slots = [3, 4, 5] if my_team == 0 else [0, 1, 2]
		seed_parts = [NetworkService.shared_seed, GameState.round_index, my_team]
	if NetworkService.team_active or (GameState.tutorial_mode and TutorialMode._roster_plan_active()):
		RngService.seed_from_parts(seed_parts)
	else:
		RngService.rng.randomize()
	var rng := RngService.rng
	# Ally side (bottom): lane = position within your team. Each board carries its
	# owner's treasures/synergies so the host applies them to that owner's units.
	var lane_boards: Array = []
	var ally_ctx: Array = []
	var rival_ctx: Array = []
	for lane in 3:
		lane_boards.append(_team_board_for_slot(ally_slots[lane], rng))
		ally_ctx.append(_team_owner_ctx_for_slot(ally_slots[lane]))
		rival_ctx.append(_team_owner_ctx_for_slot(rival_slots[lane]))
	var player: Array = []
	for lane in 3:
		_append_lane_board_fighters(player, lane_boards[lane], "player", lane, ally_ctx[lane].treasures, ally_ctx[lane].syn, ally_slots[lane], ally_ctx[lane].get("pet", ""), int(ally_ctx[lane].get("gold", 0)))
	# Enemy side only exists if the opposing team has a real opponent: a host-added
	# dummy (假想敌), or — only when online — a remote player. Offline there is just
	# ONE real player (you), so a stray "player" slot marker must NOT count as an
	# opponent; only dummies do. No opponent => empty enemy for EVERY round type.
	var has_opponent := false
	for s in rival_slots:
		if _team_slot_is_opponent(int(s)):
			has_opponent = true
			break
	# Enemy side (top): per-lane by round type. Enemy TYPE picked once per round.
	var monster_template := _round_monster_template()
	var boss_template := _round_boss_template()
	if kind == "boss":
		monster_template = _round_boss_monster_template(boss_template)
	# (5) Monster count is a FIXED per-round number, NOT tied to how many pieces the
	# player fielded. Same table single-player PvE uses.
	var monster_count_by_round: Dictionary = DataRegistry.get_table("pve_monsters").get("enemy_count_by_round", {})
	var lane_monster_count := maxi(1, int(monster_count_by_round.get(str(GameState.round_index), 3)))
	var enemy: Array = []
	if has_opponent:
		for lane in 3:
			# Per-lane gate: an empty rival slot means this lane gets NO enemy
			# content at all (no monsters, no boss, no pieces).
			if not _team_slot_is_opponent(int(rival_slots[lane])):
				continue
			match kind:
				"boss":
					_append_lane_boss(enemy, lane, boss_template)
					_append_lane_monsters(enemy, lane, lane_monster_count, monster_template)
				"pvp":
					_append_lane_board_fighters(enemy, _team_board_for_slot(rival_slots[lane], rng), "enemy", lane, rival_ctx[lane].treasures, rival_ctx[lane].syn, rival_slots[lane], rival_ctx[lane].get("pet", ""), int(rival_ctx[lane].get("gold", 0)), mirror_enemy)
				_:
					_append_lane_monsters(enemy, lane, lane_monster_count, monster_template)
		# Mercenaries (Legion TD 2 "send"): PvP -> own mercs fight WITH you and the
		# rival's with them; PvE/Boss -> your mercs are sent to your rival's lane, so
		# the RIVAL lane partner's mercs appear in YOUR lane as enemies.
		for lane in 3:
			if kind == "pvp":
				_append_lane_mercenaries(player, _team_mercs_for_slot(ally_slots[lane], rng), "player", lane, ally_slots[lane])
				_append_lane_mercenaries(enemy, _team_mercs_for_slot(rival_slots[lane], rng), "enemy", lane, rival_slots[lane], mirror_enemy)
			else:
				_append_lane_mercenaries(enemy, _team_mercs_for_slot(rival_slots[lane], rng), "enemy", lane, rival_slots[lane])
	if is_final_round:
		_add_team_final_formation_allies(player, enemy)
		_apply_final_round_left_right_layout(player, enemy)

	var battle_log: Array[String] = []
	battle_log.append(TranslationServer.translate("log_team_unit_counts") % [kind.to_upper(), player.size(), enemy.size()])
	var state := {"kind": kind, "player": player, "enemy": enemy, "elapsed": 0.0, "next_sudden_death_tick": BattleFrenzy.SUDDEN_DEATH_SEC, "finished": false, "log": battle_log, "player_syn": {}, "enemy_deaths": 0, "total_deaths": 0, "field_death_count": 0, "mother_death_counter": 0, "dark_kill_stacks": 0, "race_trait_processed_deaths": {}, "revive_queue": [], "player_kill_gold": 0, "enemy_kill_gold": 0, "kill_gold_by_slot": {}, "player_kills": [], "enemy_kills": [], "bonus_gold": 0, "temporary_deaths": [], "visual_events": [], "unit_stats": {}}
	# lane -> 座位 的映射：跨路击杀分账要靠它找到「路线主」（见 _add_kill_reward）。
	# 教学的 prepare_tutorial_state 不会有这两个键，那边棋子的 lane 恒为 -1，分账自动跳过。
	state["ally_slots"] = ally_slots.duplicate()
	state["rival_slots"] = rival_slots.duplicate()
	# 11.24 PVP 开场保护（含决赛，决赛在这里也是 kind == "pvp"）：头 2 秒所有人受伤 -50%。
	# 打怪 / Boss 回合不开。结算见 DamageService.pvp_opening_guard_multiplier。
	if kind == "pvp":
		state["pvp_opening_guard"] = true
	# (Formation Heal in 3v3) Total post-battle team HP regen per side, from each
	# owner's treasures. Host-authoritative so every client applies the same amount.
	state.team_heal_ally = _team_formation_heal_total(ally_ctx)
	state.team_heal_rival = _team_formation_heal_total(rival_ctx)
	if player.is_empty():
		state.finished = true
		state.forced_result = {"player_wins": false, "reason": "no_player_units", "log": [TranslationServer.translate("log_no_ally_units")]}
		return state
	if enemy.is_empty():
		state.finished = true
		state.forced_result = {"player_wins": true, "reason": "no_enemy_units", "log": [TranslationServer.translate("log_no_enemy_units")]}
		return state
	# Per-owner synergy bookkeeping (keyed by team+lane = a single player's board).
	var owner_syn_by_key: Dictionary = {}
	for lane in 3:
		owner_syn_by_key["player_%d" % lane] = ally_ctx[lane].syn
		if kind == "pvp":
			owner_syn_by_key["enemy_%d" % lane] = rival_ctx[lane].syn
	state.owner_syn_by_key = owner_syn_by_key
	state.owner_state = {}
	TutorialMode.apply_scripted_fighter_strength(player + enemy)
	_finalize_team_opening(state)
	return state


# 联机服务端与离线自测共用同一份开场规则，避免套装、初始技能和基础属性快照漂移。
static func _finalize_team_opening(state: Dictionary) -> void:
	var player: Array = state.get("player", [])
	var enemy: Array = state.get("enemy", [])
	var battle_log: Array[String] = state.log
	for f in (player + enemy):
		if _ignores_treasure(f):
			continue
		if _f_has_set(f, "defense"):
			_apply_defense_set_bonus(f)
		_apply_money_set_bonus(f)
		if bool(_f_syn(f).get("human_shield", false)):
			f.shield = maxi(int(f.get("shield", 0)), int(float(f.get("max_hp", 1)) * HUMAN_SHIELD_PCT))
	_init_unit_stats(state)
	DamageService.set_stat_state(state)
	_apply_opening_unit_skills(player, enemy, battle_log, state)
	BattleSimTreasures._apply_opening_treasures(player, battle_log)
	BattleSimTreasures._apply_opening_treasures(enemy, battle_log)
	BattleSimTreasures._apply_time_compress_enemy_cooldown(player, enemy)
	BattleSimTreasures._apply_time_compress_enemy_cooldown(enemy, player)
	_snapshot_base_stats(player + enemy)
	BattleSimTreasures.stamp_mother_counters(state)
	constrain_battle_positions(state)

# --- B: host computes the whole battle and records a replay -----------------
# roster: uid -> render info (incl. def for the 3D model). frames: per-tick
# arrays of [uid, x, y, hp, alive, attack_count, skill_ready, shield, skill_stacks, statuses].
# Clients play this back instead of simulating.

static func compute_team_replay(forced_team: int, battle_id: String = "") -> Dictionary:
	var state := prepare_team_state(forced_team)
	state["_presentation_battle_id"] = _presentation_battle_id(state, forced_team, battle_id)
	var roster: Dictionary = {}
	var frames: Array = []
	var frame_events: Array = []
	_replay_capture_roster(state, roster)
	var steps := 0
	while not bool(state.get("finished", false)) and steps < 4000:
		step_state(state)
		steps += 1
		_replay_capture_roster(state, roster)
		_replay_capture_frame(state, frames, frame_events)
	return _team_replay_payload(state, roster, frames, frame_events)

# 分帧版：与上面同一循环，但超出每帧时间预算就 await 到下一帧再继续，
# 避免整场战斗在一帧内算完导致开战冻屏。确定性依据：RngService.rng 只被
# 模拟代码消费（见 RngService.gd），await 期间穿插的帧逻辑不会扰动 RNG 流，
# 因此 pvp 下先后计算的 replay_a / replay_b 仍然一致。
static func compute_team_replay_async(forced_team: int, budget_usec: int = 8000, battle_id: String = "") -> Dictionary:
	var state := prepare_team_state(forced_team)
	state["_presentation_battle_id"] = _presentation_battle_id(state, forced_team, battle_id)
	var roster: Dictionary = {}
	var frames: Array = []
	var frame_events: Array = []
	_replay_capture_roster(state, roster)
	var steps := 0
	var tree := Engine.get_main_loop() as SceneTree
	var slice_start := Time.get_ticks_usec()
	while not bool(state.get("finished", false)) and steps < 4000:
		step_state(state)
		steps += 1
		_replay_capture_roster(state, roster)
		_replay_capture_frame(state, frames, frame_events)
		if tree != null and Time.get_ticks_usec() - slice_start > budget_usec:
			await tree.process_frame
			slice_start = Time.get_ticks_usec()
	return _team_replay_payload(state, roster, frames, frame_events)


static func _presentation_battle_id(state: Dictionary, forced_team: int, requested_id: String) -> String:
	var base_id := requested_id.strip_edges()
	if base_id.is_empty():
		# Local/review paths do not own a server room id. The authoritative battle
		# inputs form a rebuildable identity, while fixed-seed tests intentionally
		# reproduce the same keys on repeated runs.
		base_id = "local:%d:%d:%s" % [
			int(NetworkService.shared_seed),
			int(GameState.round_index),
			str(state.get("kind", "unknown")),
		]
	return "%s:team%d" % [base_id, forced_team]


static func _replay_capture_frame(state: Dictionary, frames: Array, frame_events: Array = []) -> void:
	# 本帧内新产生的视觉事件（母灵处决 / 屏震 / 技能演出等）也要记进回放，
	# 否则 team/回放模式下这些只在 live sim 里出现的事件全部丢失（母灵的书就是这么没的）。
	var ve: Array = state.get("visual_events", [])
	var cursor := int(state.get("_replay_ve_cursor", 0))
	var new_events: Array = []
	var tick := frames.size()
	var battle_id := str(state.get("_presentation_battle_id", ""))
	var ordinal := 0
	for i in range(cursor, ve.size()):
		if ve[i] is Dictionary:
			new_events.append(BattlePresentationEventSchema.normalize(ve[i] as Dictionary, battle_id, tick, ordinal))
		else:
			# Preserve malformed legacy values so the schema/Director can reject them
			# explicitly instead of hiding corruption during capture.
			new_events.append(ve[i])
		ordinal += 1
	state["_replay_ve_cursor"] = ve.size()
	frame_events.append(new_events)
	var frame_stats: Dictionary = state.get("unit_stats", {})
	var slot_damage: Array = [0, 0, 0, 0, 0, 0]
	for entry: Dictionary in frame_stats.values():
		var slot := int(entry.get("owner_slot", -1))
		if slot < 0 and str(entry.get("team", "")) == "player":
			slot = 0
		if slot >= 0 and slot < 6 and str(entry.get("group", "")) != "boss":
			slot_damage[slot] += maxi(0, int(entry.get("damage_dealt", 0)))
	var elemental: Dictionary = state.get("element_damage_by_slot", {})
	for slot in range(6):
		slot_damage[slot] += maxi(0, int(elemental.get(slot, elemental.get(str(slot), 0))))
	var damage_frames: Array = state.get("_replay_slot_damage", [])
	damage_frames.append(slot_damage)
	state["_replay_slot_damage"] = damage_frames
	_replay_track_lane_clears(state, tick)
	_replay_track_kill_gold(state, tick)
	var frame: Array = []
	# Keep War Drum HUD data beside the frozen 13-column simulation frames.
	# Only count changes are recorded, so timed expiry is visible in replays too.
	var drum_events: Array = state.get("_replay_drum_stack_events", [])
	var drum_last: Dictionary = state.get("_replay_drum_stack_last", {})
	var resonance_events: Array = state.get("_replay_resonance_stack_events", [])
	var resonance_last: Dictionary = state.get("_replay_resonance_stack_last", {})
	var red_tide_events: Array = state.get("_replay_red_tide_stack_events", [])
	var red_tide_last: Dictionary = state.get("_replay_red_tide_stack_last", {})
	var rune_events: Array = state.get("_replay_rune_stack_events", [])
	var rune_last: Dictionary = state.get("_replay_rune_stack_last", {})
	# 10.10：母灵魂火计数（count / threshold）。只记变化；首帧一定记一条，客户端开场就有阈值。
	var mother_events: Array = state.get("_replay_mother_count_events", [])
	var mother_last: Dictionary = state.get("_replay_mother_count_last", {})
	for f: Dictionary in (state.get("player", []) + state.get("enemy", [])):
		var uid := str(f.get("uid", ""))
		var atk_layers: Array = f.get("crimson_drum_atk", [])
		var speed_layers: Array = f.get("crimson_drum_speed", [])
		var drum_count := mini(atk_layers.size(), speed_layers.size())
		if drum_count != int(drum_last.get(uid, 0)):
			drum_events.append([tick, uid, drum_count])
			drum_last[uid] = drum_count
		var resonance_count := clampi(int(f.get("crimson_resonance_stacks", 0)), 0, 10)
		if resonance_count != int(resonance_last.get(uid, 0)):
			resonance_events.append([tick, uid, resonance_count])
			resonance_last[uid] = resonance_count
		var red_tide_count := clampi(int(f.get("crimson_pulse_stacks", 0)), 0, 5)
		if red_tide_count != int(red_tide_last.get(uid, 0)):
			red_tide_events.append([tick, uid, red_tide_count])
			red_tide_last[uid] = red_tide_count
		var rune_count := clampi(int(f.get("crimson_rune_stacks", 0)), 0, 9)
		if rune_count != int(rune_last.get(uid, 0)):
			rune_events.append([tick, uid, rune_count])
			rune_last[uid] = rune_count
		if f.has("vfx_mother_threshold"):
			var mother_key := "%d/%d" % [int(f.get("vfx_mother_count", 0)), int(f.get("vfx_mother_threshold", 0))]
			if mother_key != str(mother_last.get(uid, "")):
				mother_events.append([tick, uid, int(f.get("vfx_mother_count", 0)), int(f.get("vfx_mother_threshold", 0))])
				mother_last[uid] = mother_key
		var position: Vector2 = f.pos
		frame.append([
			uid,
			float(position.x),
			float(position.y),
			int(f.get("hp", 0)),
			bool(f.get("alive", false)),
			int(f.get("attack_count", 0)),
			float(f.get("skill_ready", 0.0)),
			int(f.get("shield", 0)),
			int(f.get("skill_stacks", 0)),
			_replay_statuses(f),
			int((frame_stats.get(uid, {}) as Dictionary).get("damage_dealt", 0)),
			str(f.get("vfx_attack_target_uid", "")),
			str(f.get("vfx_skill_target_uid", "")),
		])
	frames.append(frame)
	state["_replay_drum_stack_events"] = drum_events
	state["_replay_drum_stack_last"] = drum_last
	state["_replay_resonance_stack_events"] = resonance_events
	state["_replay_resonance_stack_last"] = resonance_last
	state["_replay_red_tide_stack_events"] = red_tide_events
	state["_replay_red_tide_stack_last"] = red_tide_last
	state["_replay_rune_stack_events"] = rune_events
	state["_replay_rune_stack_last"] = rune_last
	state["_replay_mother_count_events"] = mother_events
	state["_replay_mother_count_last"] = mother_last

# 清路排名（11-18，scripts/economy/BattleRankRewards.gd）：打怪 / Boss 局每条路「最后一次清完」的帧号。
# 打怪局 = 这条路上的敌人（怪 + 对面送来的佣兵）全死；Boss 局 = 这条路的 Boss 死了（双生要两只都死）。
# 只记开场就有目标、且自己这边有棋子的路：空座位那条路没人打，不能白拿名次。
# 「最后一次」：Boss 复活 / 后续再出现活敌人就作废重记，最终留下的才是真正清完的那一刻。
static func _replay_track_lane_clears(state: Dictionary, tick: int) -> void:
	var kind := str(state.get("kind", ""))
	if kind != "pve" and kind != "boss":
		return
	var slots: Array = state.get("ally_slots", [])
	if slots.size() < 3:
		return
	var ticks: Array = state.get("_replay_lane_clear_ticks", [-1, -1, -1, -1, -1, -1])
	for lane in 3:
		var slot := int(slots[lane])
		if slot < 0 or slot >= 6:
			continue
		var has_own := false
		for f: Dictionary in state.get("player", []):
			if int(f.get("lane", -1)) == lane:
				has_own = true
				break
		var has_target := false
		var living := false
		for f: Dictionary in state.get("enemy", []):
			if int(f.get("lane", -1)) != lane:
				continue
			if kind == "boss" and _stat_group(f) != "boss":
				continue
			has_target = true
			if bool(f.get("alive", false)):
				living = true
				break
		if not has_own or not has_target or living:
			ticks[slot] = -1
		elif int(ticks[slot]) < 0:
			ticks[slot] = tick
	state["_replay_lane_clear_ticks"] = ticks


# 钱袋（11-18，effects/runtime/presentation/BattlePurse.gd）：每个座位击杀金的累计值，只记变化
# [[帧号, 座位, 累计]]。和结算用的 kill_gold_by_slot 是同一个账本，客户端照着播，不用自己重算公式。
static func _replay_track_kill_gold(state: Dictionary, tick: int) -> void:
	var by_slot: Dictionary = state.get("kill_gold_by_slot", {})
	var last: Dictionary = state.get("_replay_kill_gold_last", {})
	var events: Array = state.get("_replay_kill_gold_events", [])
	for key in by_slot:
		var slot := int(key)
		var total := int(by_slot[key])
		if total != int(last.get(slot, 0)):
			events.append([tick, slot, total])
			last[slot] = total
	state["_replay_kill_gold_last"] = last
	state["_replay_kill_gold_events"] = events


static func _team_replay_payload(state: Dictionary, roster: Dictionary, frames: Array, frame_events: Array = []) -> Dictionary:
	if frames.is_empty() and bool(state.get("finished", false)):
		# An empty side is an immediate result, not a failed replay transfer.
		_replay_capture_frame(state, frames, frame_events)
	var replay_result := result_from_state(state)
	replay_result["team_heal_ally"] = int(state.get("team_heal_ally", 0))
	replay_result["team_heal_rival"] = int(state.get("team_heal_rival", 0))
	var payload := {"kind": str(state.get("kind", "pve")), "roster": roster, "frames": frames, "frame_events": frame_events, "result": replay_result}
	payload["frame_slot_damage"] = state.get("_replay_slot_damage", [])
	payload["lane_clear_ticks"] = state.get("_replay_lane_clear_ticks", [-1, -1, -1, -1, -1, -1])
	payload["slot_kill_gold_events"] = state.get("_replay_kill_gold_events", [])
	var drum_events: Array = state.get("_replay_drum_stack_events", [])
	if not drum_events.is_empty():
		payload["crimson_drum_stack_events"] = drum_events
	var resonance_events: Array = state.get("_replay_resonance_stack_events", [])
	if not resonance_events.is_empty():
		payload["crimson_resonance_stack_events"] = resonance_events
	var red_tide_events: Array = state.get("_replay_red_tide_stack_events", [])
	if not red_tide_events.is_empty():
		payload["crimson_red_tide_stack_events"] = red_tide_events
	var rune_events: Array = state.get("_replay_rune_stack_events", [])
	if not rune_events.is_empty():
		payload["crimson_rune_stack_events"] = rune_events
	var mother_events: Array = state.get("_replay_mother_count_events", [])
	if not mother_events.is_empty():
		payload["undead_mother_count_events"] = mother_events
	return payload

# (1/2) Compute how much HP each team loses this round and stamp it into BOTH
# replays' results, so every client can drive team_hp and enemy_team_hp
# deterministically from the replay it plays. Team A = "player" side of replay_a.
static func stamp_team_round_damages(replay_a: Dictionary, replay_b: Dictionary) -> void:
	var kind := str(replay_a.get("kind", "pve"))
	var ra: Dictionary = replay_a.get("result", {})
	var dmg_a := 0
	var dmg_b := 0
	if kind == "pvp":
		# Single battle (team A bottom vs team B top). The loser takes damage equal
		# to the winner's surviving units.
		if bool(ra.get("player_wins", false)):
			dmg_b = maxi(1, int(ra.get("player_alive", 1)))
		else:
			dmg_a = maxi(1, int(ra.get("enemy_alive", 1)))
	else:
		# PvE / Boss: two independent battles vs monsters.
		dmg_a = _team_replay_self_damage(replay_a)
		dmg_b = _team_replay_self_damage(replay_b)
	# Formation Heal: replay_a carries BOTH teams' heal (ally = team A, rival = team B),
	# so orient self/rival per replay just like the damage.
	var heal_a := int((replay_a.get("result", {}) as Dictionary).get("team_heal_ally", 0))
	var heal_b := int((replay_a.get("result", {}) as Dictionary).get("team_heal_rival", 0))
	var a_draw := bool(ra.get("is_draw", false))
	var rb: Dictionary = replay_b.get("result", {})
	var b_draw := a_draw if kind == "pvp" else bool(rb.get("is_draw", false))
	var a_wins := bool(ra.get("player_wins", false))
	var b_wins := (not a_wins) if kind == "pvp" else bool(rb.get("player_wins", false))
	# 11.26 用户定：法阵回春每位持有人 胜 / 平 +2、败 +3（原 +1 / +2）。
	# team_heal_ally / team_heal_rival 记的是持有人数，这里换算成回血量。
	heal_a *= FORMATION_HEAL_LOSS if (not a_wins and not a_draw) else FORMATION_HEAL_WIN
	heal_b *= FORMATION_HEAL_LOSS if (not b_wins and not b_draw) else FORMATION_HEAL_WIN
	var res_a: Dictionary = replay_a.get("result", {})
	res_a["team_damage_self"] = dmg_a
	res_a["team_damage_rival"] = dmg_b
	res_a["team_heal_self"] = heal_a
	res_a["team_heal_rival"] = heal_b
	replay_a["result"] = res_a
	var res_b: Dictionary = replay_b.get("result", {})
	res_b["team_damage_self"] = dmg_b
	res_b["team_damage_rival"] = dmg_a
	res_b["team_heal_self"] = heal_b
	res_b["team_heal_rival"] = heal_a
	replay_b["result"] = res_b

static func _team_replay_self_damage(replay: Dictionary) -> int:
	var r: Dictionary = replay.get("result", {})
	if bool(r.get("player_wins", false)):
		return 0
	return maxi(1, int(r.get("enemy_alive", 1)))

const FORMATION_HEAL_WIN := 2
const FORMATION_HEAL_LOSS := 3

# 返回持有法阵回春的人数；回血量在 stamp_team_round_damages 里按胜负换算。
static func _team_formation_heal_total(ctx_list: Array) -> int:
	var total := 0
	for ctx in ctx_list:
		var treasures: Array = (ctx as Dictionary).get("treasures", [])
		if treasures.has("def_formation_heal"):
			total += 1
	return total

static func _replay_statuses(f: Dictionary) -> Dictionary:
	var statuses = f.get("statuses", {})
	if typeof(statuses) != TYPE_DICTIONARY:
		return {}
	var out := (statuses as Dictionary).duplicate(true)
	# 同名状态的实例表只给模拟用，回放里只要合并后的生效值，省掉每帧的嵌套数组。
	for kind in out.keys():
		if typeof(out[kind]) == TYPE_DICTIONARY:
			(out[kind] as Dictionary).erase("instances")
	return out


static func _replay_capture_roster(state: Dictionary, roster: Dictionary) -> void:
	for f in (state.get("player", []) + state.get("enemy", [])):
		var uid := str(f.get("uid", ""))
		if uid.is_empty() or roster.has(uid):
			continue
		roster[uid] = {
			"uid": uid,
			"id": str(f.get("id", "")),
			"name": str(f.get("name", "")),
			"name_en": str(f.get("name_en", "")),
			"team": str(f.get("team", "")),
			"lane": int(f.get("lane", 0)),
			"max_hp": int(f.get("max_hp", 1)),
			"is_mercenary": bool(f.get("is_mercenary", false)),
			"is_formation_ally": bool(f.get("is_formation_ally", false)),
			"star": int(f.get("star", 1)),
			"footprint_cells": int(f.get("footprint_cells", 1)),
			"owner_slot": int(f.get("owner_slot", -1)),
			"def": f.get("def", {}),
		}
		# 客户端播放时的双生连线 / 复活表现靠它找同伴。只给双生带，别的单位回放大小不变。
		if f.has("twin_group_id"):
			roster[uid]["twin_group_id"] = str(f.get("twin_group_id", ""))
			roster[uid]["twin_member_index"] = int(f.get("twin_member_index", -1))
		# 10.10 #157：凤凰涅槃的复活体标记。模拟层**只在复活体上**写这个键
		# （BattleSimTreasures._queue_phoenix_revive 写给 revived，原体身上没有），
		# 所以照双生的做法只在有键时带过去 —— 没触发凤凰的对局 roster 字节完全不变。
		#
		# 为什么走 roster 而不是 frames：frames 是 13 列**冻结**结构，属于
		# ReplayDigest.SIMULATION_TOP_FIELDS，加列会把玩法身份哈希改掉；roster 只有
		# SIMULATION_ROSTER_FIELDS 白名单里的字段进 simulation_sha256，加这个键
		# 不影响玩法身份。表现层（BattleRenderer）靠它给复活体罩「死灵气息」。
		if f.has("phoenix_used"):
			roster[uid]["phoenix_used"] = bool(f.get("phoenix_used", false))
		# 11.28：镜像刺客分身的「血条满格值」（见 BattleSimSkills._skill_twin_strike）。只在分身上有，
		# 同样不在 SIMULATION_ROSTER_FIELDS 白名单里，不改玩法身份；老服务器不带这个键时血条照旧。
		if f.has("hp_bar_max"):
			roster[uid]["hp_bar_max"] = int(f.get("hp_bar_max", 0))
		# 10.31：攻击 / 防卫 4 件套的持有标记，给前端做斩杀线、开局护罩、闪避残光。
		# 同凤凰的做法只在有套装时带键；roster 只有白名单字段进 simulation_sha256，不改玩法身份。
		var sets: Array = []
		if not _ignores_treasure(f):
			for category in ["attack", "defense"]:
				if _f_has_set(f, category):
					sets.append(category)
		if not sets.is_empty():
			roster[uid]["treasure_sets"] = sets


static func step_state(state: Dictionary) -> void:
	if bool(state.get("finished", false)):
		return
	var player: Array = state.player
	var enemy: Array = state.enemy
	BattleSimTreasures._process_revives(state)
	BattleSimTreasures._process_temporary_deaths(state)
	constrain_battle_positions(state)
	# 9.30：自爆灵的爆炸必须**先于胜负判定**结算。原来的位置只在 tick 尾部，
	# 而下面第 411 行一旦 `p_alive.is_empty()`（自爆灵是最后一个阵亡的单位 ——
	# 真实战斗里很常见）就直接 return，爆炸永远轮不到。这里先扫一遍兜住这条路径；
	# tick 尾部再扫一遍处理「本 tick 战斗中刚死的」自爆灵。两边用
	# `death_explosion_done` 去重，不会重复炸。
	BattleSimTreasures._process_death_explosions(state)
	var p_alive := _alive(player)
	var e_alive := _alive(enemy)
	if p_alive.is_empty() or (e_alive.is_empty() and state.get("revive_queue", []).is_empty()) or float(state.elapsed) >= HARD_TIMEOUT_SEC:
		state.finished = true
		return
	if not e_alive.is_empty() and not _teams_have_valid_target_pair(p_alive, e_alive):
		state.log.append(TranslationServer.translate("log_stalemate_power"))
		state.finished = true
		return
	_tick_statuses(p_alive + e_alive, state)
	CrimsonCombat.pulse(state)
	# 神7：放在状态结算之后挂，挂上的 1 秒无敌正好覆盖本 tick 起的 10 个 tick。
	BattleSimTreasures._apply_god_divine_pulse(state, p_alive + e_alive)
	# 神王裁决的后续段数属于技能伤害：在当帧无敌挂好之后结算，确保每段都读取
	# 当时真实的护盾、无敌和防御；队列只保存施法时已经选中的目标，不重新选人。
	BattleSimSkills.tick_pending_skill_damage(state)
	_tick_ready_lanterns(state)
	_tick_skills(p_alive, e_alive, state)
	_tick_skills(e_alive, p_alive, state)
	_process_boss_charges(state)
	BattleSimTreasures._process_boss_health_triggers(state)
	constrain_battle_positions(state)
	_process_frenzy(state, p_alive, e_alive)
	_step_team(player, e_alive, float(state.elapsed), state)
	BattleSimTreasures._process_boss_health_triggers(state)
	_step_team(enemy, p_alive, float(state.elapsed), state)
	# Solve crowd contacts once with a bounded iterative constraint pass.
	_separate_units(player, enemy)
	constrain_battle_positions(state)
	_process_shared_links(state)
	# 9.30：自爆灵的爆炸也必须在收尾这一层补一次 —— 上面那条只覆盖**普攻致死**，
	# 被技能/AOE 打死的自爆灵原来一声不响（用户实测报告）。放在击杀金与死亡特性
	# 之前，这样「被炸死的单位」能在本 tick 一并结清，不用等下一 tick。
	BattleSimTreasures._process_death_explosions(state)
	# 本 tick 所有伤害都结算完了，再补发非普攻致死的击杀金（必须在 _step_team 之后）。
	_process_pending_kill_effects(state)
	_process_death_servant_fall(state)
	_process_pending_kill_rewards(state)
	BattleSimTreasures._process_race_death_traits(state)
	constrain_battle_positions(state)
	state.elapsed = float(state.elapsed) + TICK_SEC


static func _process_frenzy(state: Dictionary, p_alive: Array, e_alive: Array) -> void:
	var elapsed := float(state.get("elapsed", 0.0))
	var stage := BattleFrenzy.stage_for_elapsed(elapsed)
	var previous_stage := int(state.get("frenzy_stage", 0))
	if stage > previous_stage:
		state.frenzy_stage = stage
		state.log.append(TranslationServer.translate("log_frenzy_stage_%d" % stage))
	if stage < 4:
		return
	var next_tick := float(state.get("next_sudden_death_tick", BattleFrenzy.SUDDEN_DEATH_SEC))
	while elapsed + 0.0001 >= next_tick:
		# Apply to both sides from the same alive snapshot before normal actions.
		# This keeps the tick simultaneous and preserves double-KO resolution.
		for fighter in p_alive + e_alive:
			if not bool(fighter.get("alive", false)):
				continue
			var amount := maxi(1, int(ceil(float(fighter.get("max_hp", 1)) * BattleFrenzy.SUDDEN_DEATH_MAX_HP_PCT)))
			DamageService.apply_sudden_death_damage(fighter, amount)
		next_tick += BattleFrenzy.SUDDEN_DEATH_INTERVAL_SEC
	state.next_sudden_death_tick = next_tick


static func result_from_state(state: Dictionary) -> Dictionary:
	for fighter in state.get("player", []) + state.get("enemy", []):
		var uid := str(fighter.get("uid", ""))
		if state.get("unit_stats", {}).has(uid):
			state.unit_stats[uid]["skill_stacks"] = int(fighter.get("skill_stacks", 0))
			# 10.08c 第 1 条：人王的持久层数接力到统计表（格子 → fighter → unit_stats）。
			# 结算面板的「（N层）」只读这一个字段，不再用 skill_stacks 顶替。
			if fighter.has(UnitGrowth.KING_STACKS):
				state.unit_stats[uid][UnitGrowth.KING_STACKS] = int(fighter.get(UnitGrowth.KING_STACKS, 0))
	if state.has("forced_result"):
		var forced: Dictionary = state.forced_result
		var forced_player: Array = state.get("player", [])
		var forced_enemy: Array = state.get("enemy", [])
		var forced_player_alive := _alive(forced_player)
		var forced_enemy_alive := _alive(forced_enemy)
		return {
			"kind": state.get("kind", "pve"),
			"player_wins": bool(forced.get("player_wins", false)),
			"reason": str(forced.get("reason", "forced")),
			"elapsed": float(state.get("elapsed", 0.0)),
			"player_alive": forced_player_alive.size(),
			"enemy_alive": forced_enemy_alive.size(),
			"player_power": timeout_power(forced_player_alive),
			"enemy_power": timeout_power(forced_enemy_alive),
			"player_hp_current": _team_current_hp(forced_player),
			"player_hp_max": _team_max_hp(forced_player),
			"enemy_hp_current": _team_current_hp(forced_enemy),
			"enemy_hp_max": _team_max_hp(forced_enemy),
			"log": forced.get("log", []),
			"kill_gold_by_slot": state.get("kill_gold_by_slot", {}),
			"merchant_attack_gold_by_slot": state.get("merchant_attack_gold_by_slot", {}),
			"unit_stats": state.get("unit_stats", {}),
			# 10.09 第 4 条：无归属来源（自爆灵爆炸/寄生灵分身）的元素伤害账本，
			# 结算面板按 owner_slot 并入「本回合总造成伤害」。
			"element_damage_by_slot": state.get("element_damage_by_slot", {}),
		}
	var player: Array = state.player
	var enemy: Array = state.enemy
	var p_end := _alive(player)
	var e_end := _alive(enemy)
	var player_wins := false
	var reason := "wipeout"
	# is_draw：这一场**真正打平**了（双方全灭，或超时且战力完全相等）。
	# player_wins 保留原有回退值不动 —— 经济结算、伤害盖戳、UI 字幕都在读它，
	# 改它会牵动整条链。真正需要区分平局的地方（第 21 回合 PVP 的整局归属）
	# 单独读 is_draw，见 TeamOutcome.run_outcome。
	# 注意这两处回退都偏向 "player" 侧，而 PVP 的规范化棋局里 "player" 恒为 A 队 ——
	# 也就是说不看 is_draw 就等于默认判 A 队胜。
	var is_draw := false
	if p_end.is_empty() and e_end.is_empty():
		player_wins = true
		is_draw = true
		reason = "double_ko"
	elif e_end.is_empty():
		player_wins = true
	elif p_end.is_empty():
		player_wins = false
	else:
		reason = "hard_timeout_power"
		var p_power := timeout_power(p_end)
		var e_power := timeout_power(e_end)
		if is_equal_approx(p_power, e_power):
			is_draw = true
			player_wins = GameState.player_formation_hp >= GameState.enemy_formation_hp
		else:
			player_wins = p_power > e_power
		state.log.append(TranslationServer.translate("log_timeout_power") % [p_power, e_power])
	return {
		"kind": state.get("kind", "pve"),
		"player_wins": player_wins,
		"is_draw": is_draw,
		"reason": reason,
		"elapsed": float(state.get("elapsed", 0.0)),
		"player_alive": p_end.size(),
		"enemy_alive": e_end.size(),
		"player_power": timeout_power(p_end),
		"enemy_power": timeout_power(e_end),
		"player_hp_current": _team_current_hp(player),
		"player_hp_max": _team_max_hp(player),
		"enemy_hp_current": _team_current_hp(enemy),
		"enemy_hp_max": _team_max_hp(enemy),
		"king_outcomes": _king_outcomes(player + enemy),
		"log": state.get("log", []),
		"player_kill_gold": int(state.get("player_kill_gold", 0)),
		"enemy_kill_gold": int(state.get("enemy_kill_gold", 0)),
		"kill_gold_by_slot": state.get("kill_gold_by_slot", {}),
		"merchant_attack_gold_by_slot": state.get("merchant_attack_gold_by_slot", {}),
		"player_kills": state.get("player_kills", []),
		"enemy_kills": state.get("enemy_kills", []),
		"bonus_gold": int(state.get("bonus_gold", 0)),
		"unit_stats": state.get("unit_stats", {}),
		# 10.09 第 4 条：无归属来源的元素伤害账本（见上方 forced_result 分支同一字段）。
		"element_damage_by_slot": state.get("element_damage_by_slot", {}),
	}


static func build_tutorial_player_fighters(kind: String) -> Array:
	var out: Array = []
	var unique_ids := {}
	var tiger_rate := PetService.tier1_growth_rate(PlayerProfile.get_active())
	for i in GameState.board_slots.size():
		var cell = GameState.board_slots[i]
		if cell == null or _is_duplicate_unique_cell(cell, unique_ids):
			continue
		out.append(_fighter_from_cell(cell, i, "player", false, tiger_rate))
	if kind == "pvp" or kind == "final":
		_add_mercenary_fighters(out, GameState.mercenary_slots, "player", false)
	return out


static func build_tutorial_enemy_fighters(kind: String) -> Array:
	match kind:
		"boss": return _build_tutorial_boss_fighters()
		"pvp": return _build_pvp_fighters()
		_: return _build_tutorial_pve_fighters()


static func _enemy_syn_for_kind(kind: String) -> Dictionary:
	# PvP/final: the opponent's race synergies come from their board snapshot.
	# PvE/Boss enemies are monsters with no synergies.
	if kind == "pvp" or kind == "final":
		return NetProtocol.extract_syn(_pvp_opponent_snapshot())
	return {}

# 教学 PVP 的对手棋盘由 TutorialMode.begin_battle() 自己伪造。
# 这里原先读 NetworkService.opponent_board_snapshot，但 1v1 P2P 联机整体删除后
# receive_opponent_snapshot() 已没有任何调用方，那个字典恒为 {} —— 敌方数组为空，
# prepare_tutorial_state 就走 no_enemy_units 提前返回，最后一场 PVP 演示看不到敌人。
static func _pvp_opponent_snapshot() -> Dictionary:
	if not TutorialMode.opponent_snapshot.is_empty():
		return TutorialMode.opponent_snapshot
	return NetworkService.opponent_board_snapshot


static func living_units(state: Dictionary) -> Array:
	return _alive(state.get("player", [])) + _alive(state.get("enemy", []))


static func _build_pvp_fighters() -> Array:
	var snapshot := _pvp_opponent_snapshot()
	var board := NetProtocol.extract_board(snapshot)
	var out: Array = []
	var unique_ids := {}
	for i in board.size():
		var cell = board[i]
		if cell == null or typeof(cell) != TYPE_DICTIONARY or _is_duplicate_unique_cell(cell, unique_ids):
			continue
		out.append(_fighter_from_cell(cell, i, "enemy", true))
	_add_mercenary_fighters(out, NetProtocol.extract_mercenaries(snapshot), "enemy", true)
	return out

static func _build_tutorial_pve_fighters() -> Array:
	var monsters: Array = DataRegistry.get_table("pve_monsters").get("monsters", [])
	if monsters.is_empty():
		return []
	var count := TutorialMode.pve_enemy_count()
	var out: Array = []
	for n in count:
		var d := _tutorial_enemy_def(monsters[n % monsters.size()], 80, 6, 0)
		out.append(_fighter_from_def(d, 2 + n, "enemy", n, count))
	return out

static func _build_tutorial_boss_fighters() -> Array:
	var bosses: Array = DataRegistry.get_table("bosses").get("bosses", [])
	if bosses.is_empty():
		return []
	var d := _tutorial_enemy_def(bosses[0], 650, 18, 0)
	var boss := _fighter_from_def(d, 12, "enemy", 0, 1)
	boss.pos = Vector2(500.0, 116.0)
	return [boss]

static func _tutorial_enemy_def(source: Dictionary, hp: int, atk: int, defense: int) -> Dictionary:
	var d := source.duplicate(true)
	d.hp = hp
	d.atk = atk
	d.def = defense
	# 教学敌人的强度按脚本定，魔抗跟着指定的防御走，不沿用原单位的魔抗。
	d.mres = defense
	d.erase("skill_id")
	d.erase("skill_damage")
	return d

static func _add_mercenary_fighters(out: Array, mercenary_slots: Array, team: String, mirror_enemy_slot: bool) -> void:
	for i in mercenary_slots.size():
		var cell = mercenary_slots[i]
		if cell == null or typeof(cell) != TYPE_DICTIONARY:
			continue
		var visual_slot := GameConstants.CELL_COUNT + i
		var fighter := _fighter_from_cell(cell, visual_slot, team, mirror_enemy_slot)
		fighter.pos = _mercenary_slot_to_pos(i, team, mirror_enemy_slot)
		out.append(fighter)


static func _step_team(team_units: Array, opponents: Array, elapsed: float, state: Dictionary) -> void:
	var target_index := _attack_target_index(opponents)
	var bodies := team_units + opponents
	for f: Dictionary in team_units:
		if not bool(f.get("alive", false)):
			continue
		if StatusEffectService.has_status(f, "fear"):
			var fear: Dictionary = f.statuses.fear
			var away := Vector2(float(fear.get("away_x", 0.0)), float(fear.get("away_y", 0.0)))
			var retreat := away * float(f.move_speed_px) * StatusEffectService.move_speed_multiplier(f) * TICK_SEC
			# Fear obeys the same grass bounds and currently closed walls as walking.
			_move_without_pushing(f, retreat, bodies, -1, state)
			continue
		if StatusEffectService.is_stunned(f):
			continue
		# 11.21 技能吟唱中（偷袭者突袭前的 0.5 秒）：原地不动、不普攻。
		if StatusEffectService.has_status(f, "skill_chant"):
			continue
		# 9.28「打不到就换目标」：连续 N tick 出在射程外且没推进 → 解除锁定，并把
		# 「这个 uid 够不到」记进**避让集合**，让下面的重选去换一个可达的目标。
		# ★ 必须放在 `_select_attack_target` **之前** —— 它命中锁定就直接返回，
		#   放在后面等于永远轮不到（9.24 死亡猎手判定就栽过同一个位置错误）。
		# ★★ 换目标上限是**每轮**的预算，不是整场的：换满 MAX_SWITCH_ATTEMPTS 次就进
		#   SWITCH_COOLDOWN_TICKS 的冷却（冷却期内不重选，但走路/推挤照常），冷却结束
		#   清空避让集合重开一轮。**绝不停下来** —— 上一版把它当整场预算，换满 3 次就
		#   永久退回旧行为；真实对局 30 场 / 76 单位实测：46 个单位卡住 ≥3 秒、
		#   最长 282 tick（28 秒），其中 41/46 个的 `_switch_attempts` 正好等于 3。
		if int(f.get("_switch_cooldown", 0)) > 0:
			f._switch_cooldown = int(f.get("_switch_cooldown", 0)) - 1
		if int(f.get("_no_progress_ticks", 0)) >= NO_PROGRESS_TICKS \
				and int(f.get("_switch_cooldown", 0)) <= 0 and not MeleeNavigation.applies(f):
			if int(f.get("_switch_attempts", 0)) >= MAX_SWITCH_ATTEMPTS:
				f._switch_attempts = 0
				f._switch_cooldown = SWITCH_COOLDOWN_TICKS
				f.erase("avoid_target_uids")
			else:
				# ★ 记的是「这一 tick 实际没打到的那个目标」（`_progress_uid`），不是
				#   `locked_target_uid` —— 嘲讽 / 技能改写选敌时锁定可能是空的、也可能
				#   指的是另一个单位，拿它去避让等于没避让（避让集合变成空转）。
				var failed := str(f.get("_progress_uid", ""))
				if failed.is_empty():
					failed = str(f.get("locked_target_uid", ""))
				if not failed.is_empty():
					var avoided: Array = f.get("avoid_target_uids", [])
					if not avoided.has(failed):
						avoided.append(failed)
						f.avoid_target_uids = avoided
					f._switch_attempts = int(f.get("_switch_attempts", 0)) + 1
			f.erase("locked_target_uid")
			f._no_progress_ticks = 0
			f.erase("_progress_uid")
		var target := _select_attack_target(f, opponents, target_index, bodies)
		var navigation := MeleeNavigation.choose(f, target, opponents, bodies, elapsed, state)
		target = navigation.target
		BattleSimTreasures._frenzy_select_target(f, str(target.get("uid", "")))
		if target.is_empty():
			continue
		var delta: Vector2 = target.pos - f.pos
		var dist: float = delta.length()
		var attack_distance := _effective_attack_distance(f, target)
		var in_range := dist <= attack_distance + ATTACK_RANGE_EPS
		if in_range:
			# 已经打到 —— 这次「打不到」的事件结束，推进计数与换目标配额一起复位。
			f._no_progress_ticks = 0
			f._switch_attempts = 0
			f.erase("_progress_uid")
		else:
			var progress := no_progress_step(str(f.get("_progress_uid", "")),
				str(target.get("uid", "")), float(f.get("_progress_best", INF)), dist,
				int(f.get("_no_progress_ticks", 0)))
			f._progress_uid = str(progress["uid"])
			f._progress_best = float(progress["best"])
			f._no_progress_ticks = int(progress["ticks"])
		# 避让集合修剪：被避让的目标已死、或去路已通（挡路的友军死了 / 让开了）
		# → 从集合里放回去。★ 避让**不能是永久的**，否则一个重新可达的目标会被一直忽略。
		var avoided_now: Array = f.get("avoid_target_uids", [])
		if not avoided_now.is_empty():
			var alive_uids: Array = []
			var blocked_uids: Array = []
			for o: Dictionary in opponents:
				var o_uid := str(o.get("uid", ""))
				if not avoided_now.has(o_uid):
					continue
				if bool(o.get("alive", false)) and int(o.get("hp", 0)) > 0:
					alive_uids.append(o_uid)
					if _ally_blocks(f, o, bodies):
						blocked_uids.append(o_uid)
			var pruned := avoid_prune(avoided_now, alive_uids, blocked_uids)
			if pruned.size() != avoided_now.size():
				f.avoid_target_uids = pruned
		if not in_range:
			var move_delta: Vector2 = Vector2(navigation.waypoint) - Vector2(f.pos)
			var remaining := move_delta.length() if f.has("_melee_route") else maxf(0.0, dist - attack_distance)
			var step := minf(float(f.move_speed_px) * StatusEffectService.move_speed_multiplier(f) * TICK_SEC, remaining)
			if move_delta.length() > 0.001:
				_move_without_pushing(f, move_delta.normalized() * step, bodies, -1, state)
		elif elapsed >= float(f.next_attack):
			# 无普攻的单位（法师，9.14 反馈：文案写「无普攻」但实测会普攻）。
			# 只跳过攻击分支 —— 上面的移动分支照常执行，所以法师仍然会走到射程
			# 边缘站定、被集火、被技能选中，只是不再有普攻动作与伤害；
			# 它的输出全部由 _tick_skills 驱动的 random_attribute_bolt 提供。
			if bool(f.get("def", {}).get("no_basic_attack", false)):
				continue
			while elapsed + 0.000001 >= float(f.next_attack):
				var due := maxf(float(f.next_attack), elapsed - TICK_SEC)
				# Render-only telemetry: preserve the simulator's exact chosen target so
				# projectiles and hit VFX never have to guess from nearby damaged units.
				f.vfx_attack_target_uid = str(target.get("uid", ""))
				CrimsonRuneService.begin_action(f, state)
				DamageService.begin_stat_context(state, f)
				var was_alive := bool(target.get("alive", false))
				var primary_shield_before := int(target.get("shield", 0))
				var dealt := _perform_attack(f, target, state)
				_handle_attack_kill(f, target, state, team_units, opponents, was_alive)
				if (dealt > 0 or int(target.get("shield", 0)) < primary_shield_before) and str(f.get("def", {}).get("skill_id", "")) == "twin_revive":
					_apply_twin_cleave(f, target, state, team_units, opponents)
				if str(f.get("def", {}).get("skill_id", "")) == "line_pierce":
					var pierce_index := 1
					for pierced: Dictionary in CrimsonCombat.pierce_targets(f, target, opponents):
						var pierced_alive := bool(pierced.get("alive", false))
						var coeff := maxf(0.0, 1.0 - float(f.get("def", {}).get("pierce_falloff", 0.20)) * float(pierce_index))
						var pierce_base := float(f.get("atk", 1)) * StatusEffectService.attack_multiplier(f) * coeff
						pierce_base *= _element_multiplier(str(f.get("def", {}).get("element", "")), str(pierced.get("def", {}).get("element", "")))
						if bool(f.get("crimson_last_crit", false)):
							pierce_base *= float(f.get("def", {}).get("crit_dmg", 1.75)) + float(f.get("crit_dmg_bonus", 0.0)) + CrimsonRuneService.crit_damage_bonus(f)
						DamageService.set_hit_context("basic", bool(f.get("crimson_last_crit", false)), "crimson", "line_pierce")
						DamageService.emit_impact(f, pierced, "line_pierce", bool(f.get("crimson_last_crit", false)))
						DamageService.apply_damage(pierced, maxi(1, int(round(pierce_base))), false)
						DamageService.clear_hit_context()
						_handle_attack_kill(f, pierced, state, team_units, opponents, pierced_alive)
						pierce_index += 1
				if bool(target.get("alive", false)) and str(f.get("def", {}).get("skill_id", "")) == "every_fourth_combo" and int(f.get("attack_count", 0)) % int(f.get("def", {}).get("every", 4)) == 0:
					var combo_alive := bool(target.get("alive", false))
					DamageService.apply_damage(target, maxi(1, int(round(float(f.atk) * float(f.get("def", {}).get("combo_atk_pct", 0.70))))), false)
					_handle_attack_kill(f, target, state, team_units, opponents, combo_alive)
				# 4 控制套装（9.24 改）：普攻（含连击）打出最后一下 → 技能冷却立刻清零。
				if was_alive and not bool(target.get("alive", false)):
					BattleSimTreasures._control_set_refresh_on_kill(f, state)
				if str(f.get("def", {}).get("skill_id", "")) == "every_fifth_group_heal" and int(f.get("attack_count", 0)) % int(f.get("def", {}).get("every", 5)) == 0:
					_group_heal(f, team_units, float(f.get("def", {}).get("heal_pct", 0.05)))
				var aspd := StatusEffectService.effective_attack_speed(f, _dynamic_attack_speed_multiplier(f) - 1.0)
				f.next_attack = (due if StatusEffectService.frenzy_multiplier(f) > 1.0 else elapsed) + (1.0 / aspd)
				DamageService.clear_stat_context()
				CrimsonRuneService.end_action(f)
				if StatusEffectService.frenzy_multiplier(f) <= 1.0 or not bool(f.get("alive", false)) or not bool(target.get("alive", false)):
					break
				if StatusEffectService.is_stunned(f) or StatusEffectService.has_status(f, "fear") or StatusEffectService.has_status(f, "interrupt"):
					break


# Ordinary walking consumes only the walker's displacement. A following unit
# must never inject momentum into a stationary ally/enemy through the overlap
# solver. Sweep circles to the first contact, then slide the remaining movement
# along that contact; skills still write their explicit displacement separately.
#
# 9.27：内层扫掠已抽到 BattleSimShared._first_contact（同一份几何），供"选敌避让"
# 复用，避免两处各写一套扫掠而漂移。
#
# Production movement supplies state so grass bounds and closed walls constrain
# walking, sliding and fear alike. Released walls permit connected-lane travel.
# clamp_lane remains available to older isolated callers without a battle state.
static func _move_without_pushing(f: Dictionary, displacement: Vector2, bodies: Array, clamp_lane: int = -1, state: Dictionary = {}) -> void:
	var position: Vector2 = f.pos
	var remaining := displacement
	var radius := body_radius(f)
	for iteration in 3:
		var length := remaining.length()
		if length < 0.001:
			break
		var direction := remaining / length
		var hit := _first_contact(position, radius, direction, length, f, bodies)
		var travel := float(hit.get("contact", length))
		var normal: Vector2 = hit.get("normal", Vector2.ZERO)
		var hit_uid := str(hit.get("uid", ""))
		position += direction * travel
		if normal == Vector2.ZERO:
			break
		remaining = direction * (length - travel)
		remaining -= normal * minf(0.0, remaining.dot(normal))
		# Head-on blockers have no natural tangent. Walk around with a stable
		# UID tie-break instead of repeatedly pushing the blocker each tick.
		# ★★★ 9.28 第三轮「卡在后面不动」：旧口径要求 |remaining|² < 1e-6 才侧移
		#   —— 而"顶着同队友军站住"这个形态的切向残量通常落在 1e-4~1e-2 之间：
		#   既不触发绕行、又几乎走不动，位移恒为 0。真实对局取样（30 场）里
		#   「2~3 只同队友军互相停在接触距离上（d=30/31/32）」的整簇就是这个状态：
		#   `moved=0.000`、`step` 明明有 4~17px、`blocked_dirs` 只有 8~16/16。
		#   现在：残量小于本次位移的 20% 就按「正对挡路者」处理，**两侧都试**，
		#   取走得远的一侧；两侧一样远时按 uid 字典序定侧（保持确定性）。
		#   A/B 实测（同 fixture 30 场 / ≈1.9 万单位-tick）：停滞占比 45.0%→42.0%、
		#   爬行占比 51.9%→44.3%、卡住单位 39→35。
		if remaining.length() < length * 0.2 and length - travel > 0.001:
			var tangent := Vector2(-normal.y, normal.x)
			var budget := length - travel
			var plus := _first_contact(position, radius, tangent, budget, f, bodies)
			var minus := _first_contact(position, radius, -tangent, budget, f, bodies)
			var travel_plus := float(plus.get("contact", budget))
			var travel_minus := float(minus.get("contact", budget))
			var side := 1.0 if str(f.get("uid", "")) < hit_uid else -1.0
			if travel_plus > travel_minus + 0.001:
				side = 1.0
			elif travel_minus > travel_plus + 0.001:
				side = -1.0
			remaining = tangent * budget * side
	f.pos = Vector2(
		clamp_x_to_lane(clampf(position.x, 45.0, ARENA_W - 45.0), clamp_lane),
		clampf(position.y, combat_y_margin(), combat_arena_height() - combat_y_margin()))
	if not state.is_empty():
		f.pos = constrain_fighter_position(f, state, f.pos)


# Residual spawn/skill overlaps only; walking above cannot create penetration.
# Deterministic body constraints, solved against the updated positions rather
# than summing opposing pushes from an obsolete snapshot. Dense crowds need
# several bounded passes; a large footprint is heavier, not infinitely pinned.
const SEPARATION_MAX_STEP := 10.0
const SEPARATION_PASSES := 8
const SEPARATION_EPS := 0.05
const SEPARATION_MAX_TRAVEL := 20.0 # Entire tick, matching the old two 10px passes.

static func _separate_units(player: Array, enemy: Array) -> void:
	var live: Array = []
	for f in player + enemy:
		if bool(f.get("alive", false)) and int(f.get("hp", 0)) > 0:
			live.append(f)
	if live.size() < 2:
		return
	live.sort_custom(func(a, b): return str(a.get("uid", "")) < str(b.get("uid", "")))
	var positions := PackedVector2Array()
	var radii := PackedFloat32Array()
	var inverse_mass := PackedFloat32Array()
	var remaining := PackedFloat32Array()
	for f in live:
		positions.append(f.pos)
		radii.append(body_radius(f))
		remaining.append(SEPARATION_MAX_TRAVEL)
		var cells := maxi(1, int(f.get("footprint_cells", 1)))
		inverse_mass.append(1.0 / float(cells * cells))
	# Conservative broad phase: each body can travel at most 20px this tick.
	# Pairs farther apart than both travel budgets cannot come into contact.
	# Keep UID traversal order unchanged so pruning cannot alter the solution.
	var neighbors: Array = []
	var predecessors: Array = []
	for i in live.size():
		neighbors.append(PackedInt32Array())
		predecessors.append(PackedInt32Array())
	for i in live.size():
		for j in range(i + 1, live.size()):
			var margin := radii[i] + radii[j] + 2.0 * SEPARATION_MAX_TRAVEL
			var delta: Vector2 = positions[j] - positions[i]
			if absf(delta.x) > margin or absf(delta.y) > margin:
				continue
			neighbors[i].append(j)
			predecessors[j].append(i)
	for _pass in SEPARATION_PASSES:
		var worst := 0.0
		var moved := false
		# Alternate traversal to avoid a persistent UID-order shove through a crowd.
		for first in live.size():
			var i := first if _pass % 2 == 0 else live.size() - 1 - first
			var adjacent: PackedInt32Array = neighbors[i] if _pass % 2 == 0 else predecessors[i]
			for second in adjacent.size():
				var j := adjacent[second] if _pass % 2 == 0 else adjacent[adjacent.size() - 1 - second]
				var minimum := radii[i] + radii[j]
				var d: Vector2 = positions[j] - positions[i]
				if absf(d.x) >= minimum or absf(d.y) >= minimum:
					continue
				var distance := d.length()
				var overlap := minimum - distance
				if overlap <= SEPARATION_EPS:
					continue
				worst = maxf(worst, overlap)
				var direction := d / distance if distance > 0.001 else Vector2.RIGHT.rotated(float(i * 7 + j) * 0.9)
				var share := inverse_mass[i] / (inverse_mass[i] + inverse_mass[j])
				var correction := minf(overlap, SEPARATION_MAX_STEP)
				var old_a: Vector2 = positions[i]
				var old_b: Vector2 = positions[j]
				var ap: Vector2 = old_a - direction * minf(correction * share, remaining[i])
				var bp: Vector2 = old_b + direction * minf(correction * (1.0 - share), remaining[j])
				positions[i] = Vector2(clampf(ap.x, 45.0, ARENA_W - 45.0), clampf(ap.y, combat_y_margin(), combat_arena_height() - combat_y_margin()))
				positions[j] = Vector2(clampf(bp.x, 45.0, ARENA_W - 45.0), clampf(bp.y, combat_y_margin(), combat_arena_height() - combat_y_margin()))
				var a_travel := old_a.distance_to(positions[i])
				var b_travel := old_b.distance_to(positions[j])
				remaining[i] = maxf(0.0, remaining[i] - a_travel)
				remaining[j] = maxf(0.0, remaining[j] - b_travel)
				moved = moved or a_travel > 0.0001 or b_travel > 0.0001
		if worst <= SEPARATION_EPS or not moved:
			break

	# Publish once after the deterministic solve; inner loops avoid Dictionary
	# property access for every contact in every pass. Vector2 remains float32.
	for i in live.size():
		live[i].pos = positions[i]


static func _handle_attack_kill(killer: Dictionary, target: Dictionary, state: Dictionary, killer_team: Array, victim_team: Array, was_alive: bool) -> void:
	if not was_alive or bool(target.get("alive", false)):
		return
	_on_unit_killed(killer, target, state, killer_team, victim_team)


static func _apply_twin_cleave(attacker: Dictionary, primary: Dictionary, state: Dictionary, allies: Array, opponents: Array) -> void:
	var d: Dictionary = attacker.get("def", {})
	var direction: Vector2 = Vector2(primary.pos) - Vector2(attacker.pos)
	if direction.length_squared() < 0.001:
		return
	direction = direction.normalized()
	var distance := float(d.get("cleave_distance", 180.0))
	var start_width := float(d.get("cleave_start_half_width", 45.0))
	var end_width := float(d.get("cleave_end_half_width", 90.0))
	var damage := maxi(1, int(round(float(attacker.atk) * StatusEffectService.attack_multiplier(attacker) * float(d.get("cleave_atk_pct", 0.50)))))
	for other: Dictionary in opponents:
		if is_same(other, primary) or not bool(other.get("alive", false)) or not _can_target(attacker, other, opponents):
			continue
		var offset: Vector2 = Vector2(other.pos) - Vector2(primary.pos)
		var along := offset.dot(direction)
		if along <= 0.0 or along > distance:
			continue
		var half_width := lerpf(start_width, end_width, along / distance)
		if absf(offset.cross(direction)) > half_width:
			continue
		var was_alive := bool(other.get("alive", false))
		DamageService.set_hit_context("basic", false, str(d.get("race", "")), "twin_cleave")
		DamageService.emit_impact(attacker, other, "twin_cleave", false)
		DamageService.apply_damage(other, damage, false)
		DamageService.clear_hit_context()
		_handle_attack_kill(attacker, other, state, allies, opponents, was_alive)


static func _tick_statuses(fighters: Array, state: Dictionary) -> void:
	DamageService.set_stat_state(state)
	for f in fighters:
		DamageService.clear_stat_context()
		StatusEffectService.tick(f, TICK_SEC)
		CrimsonCombat.tick_fighter(f, float(state.get("elapsed", 0.0)))
	DamageService.clear_stat_context()


static func _perform_attack(attacker: Dictionary, target: Dictionary, state: Dictionary) -> int:
	if StatusEffectService.has_status(attacker, "interrupt"):
		return 0
	var d: Dictionary = attacker.get("def", {})
	var base := float(attacker.get("atk", 1)) * StatusEffectService.attack_multiplier(attacker)
	if str(d.get("skill_id", "")) == "current_hp_strike":
		attacker.crimson_target_hp_before = int(target.get("hp", 0))
	base *= _element_multiplier(str(d.get("element", "")), str(target.get("def", {}).get("element", "")))
	var syn: Dictionary = _resolve_syn(attacker, state)
	if str(d.get("race", "")) == "dark":
		base *= 1.0 + SynergyService.safe_factor(syn, "dark_damage_bonus") + float(_attacker_dark_stacks(attacker, state)) * 0.06
	if str(d.get("skill_id", "")) == "balance_judge" and int(target.hp) > int(attacker.hp):
		base *= 1.0 + float(d.get("bonus_vs_higher_hp", 0.40))
		# 9.22：审判剑士（佣兵 `merc_libra_judge`）的「技能增伤」触发音。
		# 触发条件就是上面那一行 —— 这次普攻真的吃到了增伤，才响。
		# 挂在 `_perform_attack` 而不是 `_apply_attack_statuses`：`balance_judge`
		# 不改状态（没有 poison/burn 之类可挂的边沿），它改的是这一击的伤害。
		_emit_sfx_proc(state, "balance_judge", attacker, target)
	# 12.02 用户定：黄金重骑的 bonus_vs_higher_hp 普攻也加（冲锋那一下见 BattleSimSkills.gold_charge_damage）。
	if str(d.get("skill_id", "")) == "gold_charge" and int(target.hp) > int(attacker.hp):
		base *= 1.0 + float(d.get("bonus_vs_higher_hp", 0.0))
	if str(d.get("skill_id", "")) == "blood_rampage":
		base *= _blood_rampage_damage_multiplier(attacker, d)
	if str(d.get("skill_id", "")) == "same_target_damage_stack" and str(attacker.get("linked_target_uid", "")) == str(target.get("uid", "")):
		base *= 1.0 + float(attacker.get("skill_stacks", 0)) * float(d.get("stack_damage", 0.06))
	# 腐蚀毒针：只在这一下普攻开始前已经流血的目标上增伤。本次普攻新挂的流血
	# 在下方 _apply_attack_treasure_effects 才施加，因此从下一击起生效。
	if not _ignores_treasure(attacker) and _f_has_treasure(attacker, "ctrl_corrosive_needle") \
			and (StatusEffectService.has_status(target, "bleed") or StatusEffectService.has_status(target, "bleed_nonlethal")):
		base *= 1.0 + TreasureService.corrosive_needle_bleed_bonus()
	var is_crit := false
	attacker.attack_count = int(attacker.get("attack_count", 0)) + 1
	if str(d.get("skill_id", "")) == "post_battle_gold_by_star" and d.has("attack_gold_chance"):
		var owner_slot := int(attacker.get("owner_slot", -1))
		if owner_slot >= 0 or str(attacker.get("team", "")) == "player":
			if RngService.rng.randf() < float(d.get("attack_gold_chance", 0.0)):
				var ledger: Dictionary = state.get("merchant_attack_gold_by_slot", {})
				owner_slot = maxi(0, owner_slot)
				ledger[owner_slot] = int(ledger.get(owner_slot, 0)) + int(d.get("attack_gold_amount", 0))
				state.merchant_attack_gold_by_slot = ledger
	if str(d.get("race", "")) == "human" and int(attacker.attack_count) % 3 == 0:
		is_crit = true
	elif RngService.rng.randf() < float(d.get("crit", 0.05)) + float(attacker.get("crit_bonus", 0.0)) + StatusEffectService.status_crit_bonus(attacker) + 0.10 * float(attacker.get("crimson_pulse_stacks", 0)) + CrimsonRuneService.crit_bonus(attacker):
		is_crit = true
	if is_crit:
		base *= float(d.get("crit_dmg", 1.5)) + float(attacker.get("crit_dmg_bonus", 0.0)) + CrimsonRuneService.crit_damage_bonus(attacker)
	if str(d.get("skill_id", "")) == "line_pierce":
		attacker.crimson_last_crit = is_crit
	# 9.24 羁绊：判定用「这一下打之前」目标身上的状态（本次普攻新挂的不算）。
	StatusEffectService.ensure_status(target)
	var target_was_poisoned := StatusEffectService.has_status(target, "poison")
	# Only the crit base hit surfaces a floating number; the true-damage rider,
	# combo strikes and treasure reactions below stay silent.
	var basic_skill_id := "basic_ranged" if float(d.get("range", 1.0)) > 1.0 else "basic_melee"
	# D4: windup and contact beats are emitted before the damage call so the tick
	# reads attack_start -> [projectile_spawn] -> impact -> hit_number -> death.
	# Nothing here touches RNG, so the crit roll above keeps its exact position in
	# the deterministic stream.
	DamageService.emit_attack_start(attacker, target, basic_skill_id, basic_skill_id == "basic_ranged")
	DamageService.emit_impact(attacker, target, basic_skill_id, is_crit)
	DamageService.set_hit_context("basic", is_crit, str(d.get("race", "")), basic_skill_id)
	var dealt := DamageService.apply_damage(target, maxi(1, int(round(base))), false)
	if dealt > 0:
		dealt += CrimsonCombat.passive_attack(attacker, target, state)
	DamageService.clear_hit_context()
	if str(d.get("skill_id", "")) == "true_damage_attack":
		var true_pct := float(d.get("true_damage_pct", 0.18))
		# 4 星：每第 3 次攻击真伤翻倍。attack_count 在上面已经自增过，与
		# every_fourth_combo / every_fifth_group_heal 用的是同一个计数与同一种取模写法。
		# 字段只在 4 星的 star4 覆写里出现，所以 1~3 星走的还是原来那一行。
		if bool(d.get("third_hit_double", false)) and int(attacker.get("attack_count", 0)) % 3 == 0:
			true_pct *= 2.0
		dealt += DamageService.apply_damage(target, maxi(1, int(round(float(attacker.atk) * true_pct))), true)
	# 4 攻击套装（9.24 改）：这一下打完目标血量 ≤10% → 斩杀（Boss 不吃，无敌挡不住）。
	dealt += BattleSimTreasures._try_attack_set_execute(attacker, target, state)
	# 灵7 / 暗7（9.24 改）。
	BattleSimTreasures._apply_undead_poison_heal(attacker, state, target_was_poisoned)
	BattleSimTreasures._apply_dark_sap(attacker, target, state)
	_apply_attack_statuses(attacker, target, state)
	BattleSimTreasures._apply_attack_treasure_effects(attacker, target, state)
	BattleSimTreasures._apply_defender_reaction(attacker, target, dealt, state)
	# 9.22：四星巨甲灵「反弹使攻击者中毒」的触发音。判据与上面那一步内部
	# （`poison_reflect_armor_stack` + dealt > 0 + 自己还活着，见
	# BattleSimTreasures.gd:448）**逐条一致**。
	#
	# ★ 不能改用「护甲层数涨了」当判据：层数有 max_stacks(10) 封顶，封顶之后
	#   反弹照旧生效，按层数判就是「第 11 次起没声音」。
	# ★ `source` 传 **target**（巨甲灵自己）：反弹是它的技能，不是攻击者的。
	if dealt > 0 and bool(target.get("alive", false)):
		var titan_def: Dictionary = target.get("def", {})
		if str(titan_def.get("skill_id", "")) == "poison_reflect_armor_stack":
			_emit_sfx_proc(state, "poison_reflect_armor_stack", target, attacker)
	BattleSimTreasures._apply_defender_treasure_reaction(target, attacker, state, dealt)
	BattleSimTreasures._apply_boss_attacker_passives(attacker, state)
	BattleSimTreasures._apply_post_damage_treasures(attacker, target, state, dealt)
	BattleSimTreasures._apply_blood_rampage_lifesteal(attacker, d, dealt)
	BattleSimTreasures._apply_boss_attack_lifesteal(attacker, d, dealt)
	if str(d.get("skill_id", "")) == "same_target_damage_stack":
		if str(attacker.get("linked_target_uid", "")) == str(target.get("uid", "")):
			attacker.skill_stacks = mini(int(d.get("max_stacks", 5)), int(attacker.get("skill_stacks", 0)) + 1)
		else:
			attacker.linked_target_uid = str(target.get("uid", ""))
			attacker.skill_stacks = 1
		# 11.28 用户定：痛苦凝视叠到 aspd_down_at_stacks 层（4 层）起，每次普攻给目标挂减攻速。
		# 用现成的 slow 状态（不减移速），每一击刷新；换目标后层数归 1，旧目标身上的自然到期。
		var gaze_aspd_down := float(d.get("aspd_down_pct", 0.0))
		if gaze_aspd_down > 0.0 and int(attacker.skill_stacks) >= int(d.get("aspd_down_at_stacks", 4)) and bool(target.get("alive", false)):
			StatusEffectService.add_status(target, "slow", float(d.get("aspd_down_sec", 2.0)), {"attack_speed_pct": gaze_aspd_down, "move_pct": 0.0})
	# 9.30 修复：羁绊文案是「**神族单位**造成伤害时回复实际伤害 20% 生命」
	# （SynergyPanel.gd:154 神3·吸血），但这里原来只取了队伍羁绊 `syn` 就直接
	# 给**任何攻击者**回血 ⇒ 队伍凑够 3 神后，非神族棋子（含佣兵）普攻也吸血
	# 20%（用户实测报告：「描述对神族生效、实际对自身非佣兵棋子生效」）。
	# 判据与同函数里暗族的写法对齐（见上方 `race == "dark"` 那处）。
	var lifesteal := SynergyService.safe_factor(syn, "god_lifesteal")
	if lifesteal > 0.0 and str(d.get("race", "")) == "god":
		_heal_unit(attacker, maxi(1, int(round(float(dealt) * lifesteal))))
	return dealt


static func _apply_attack_statuses(attacker: Dictionary, target: Dictionary, state: Dictionary) -> void:
	var d: Dictionary = attacker.get("def", {})
	var sid := str(d.get("skill_id", ""))
	var syn: Dictionary = _resolve_syn(attacker, state)
	var duration_bonus := 1.0 + SynergyService.safe_factor(syn, "dark_debuff_duration")
	if sid == "curse_attack":
		StatusEffectService.add_status(target, "attack_down", float(d.get("duration", 4.0)) * duration_bonus, {"pct": float(d.get("attack_down", 0.08))})
		StatusEffectService.add_status(target, "slow", float(d.get("duration", 4.0)) * duration_bonus, {"attack_speed_pct": float(d.get("aspd_down", 0.08)), "move_pct": 0.0})
		_emit_sfx_proc(state, sid, attacker, target)
	elif sid == "burn_claw":
		StatusEffectService.add_poison(target, float(d.get("burn_duration", 3.0)), 0.0, 0.0)
		StatusEffectService.add_status(target, "burn", float(d.get("burn_duration", 3.0)), {"dps": float(d.get("burn_dps", 36.0)), "tick_left": 0.0})
	elif sid == "devour_bite":
		_heal_unit(attacker, maxi(1, int(round(float(attacker.atk) * float(d.get("lifesteal", 0.18))))))
	elif sid == "poison_attack":
		# Poison strength and duration come from the unit def. They used to be
		# hardcoded 0.03 / 4.0 here, which meant the 4-star tier could not touch
		# them -- and poison damage is a share of the TARGET's max HP, so the
		# +15% attack a 4-star grants does nothing for a poison unit's main
		# output (it is 82-93% of what undead_poison actually deals).
		# Defaults match the old constants exactly, so 1-3 star behaviour is
		# unchanged. undead_poison and undead_fly can now be tuned separately.
		StatusEffectService.add_poison(target,
			float(d.get("poison_duration", 4.0)) * duration_bonus,
			float(d.get("poison_pct_max_hp", 0.03)),
			SynergyService.safe_factor(syn, "undead_poison_bonus"))
		# 9.22：四星毒灵 / 四星飞灵共用这一条（两只棋子的 skill_id 都是 `poison_attack`）。
		_emit_sfx_proc(state, sid, attacker, target)
	elif sid == "defense_down_attack":
		StatusEffectService.add_status(target, "defense_down", float(d.get("duration", 5.0)) * duration_bonus, {"pct": float(d.get("def_down_pct", 0.10))})
		# 9.22：四星刺灵。
		_emit_sfx_proc(state, sid, attacker, target)
	elif sid == "death_hunt":
		StatusEffectService.add_status(target, "defense_flat_down", float(d.get("duration", 4.0)), {"amount": int(d.get("armor_break", 8))})
		StatusEffectService.add_status(target, "heal_reduction", float(d.get("duration", 4.0)), {"pct": float(d.get("heal_reduction", 0.50))})
		state.visual_events.append({"type": "unit_skill_proc", "skill_id": "death_hunt", "source_uid": str(attacker.get("uid", "")), "target_uid": str(target.get("uid", ""))})
	elif sid == "attack_interrupt" and RngService.rng.randf() < float(d.get("interrupt_chance", 0.12)):
		# 4 星把「打断」换成「眩晕」（设计文档 §5.4）：interrupt 只锁普攻、时长硬编码
		# 1 秒；stun 是完整定身、连技能一起锁。stun_sec 只在 4 星的 star4 覆写里有，
		# 所以 1~3 星仍然走 interrupt，行为不变。
		var militia_stun := float(d.get("stun_sec", 0.0))
		if militia_stun > 0.0:
			StatusEffectService.add_status(target, "stun", militia_stun, {})
		else:
			StatusEffectService.interrupt(target)
		var visual_events: Array = state.get("visual_events", [])
		visual_events.append({
			"type": "unit_skill_proc",
			"skill_id": sid,
			"source_uid": str(attacker.get("uid", "")),
			"target_uid": str(target.get("uid", "")),
			"time": float(state.get("elapsed", 0.0)),
		})
		state["visual_events"] = visual_events
	elif sid == "random_attribute_attack":
		_apply_attribute_effect(["fire", "ice", "thunder", "poison"][RngService.rng.randi() % 4], attacker, target)


# `_emit_sfx_proc()`（「只出声」的技能触发事件）9.23 第五批起定义在 `BattleSimShared`，
# 见那里的说明 —— boss 技能的触发点分散在三个兄弟模块里，放基类才不必互相反向引用。
# 本文件里那 5 处调用点不变（静态继承，仍按老写法 `_emit_sfx_proc(...)` 调）。


static func _apply_opening_unit_skills(player: Array, enemy: Array, event_log: Array[String], state: Dictionary) -> void:
	var all_teams := [player, enemy]
	for team_units in all_teams:
		for f: Dictionary in team_units:
			DamageService.begin_stat_context(state, f)
			var d: Dictionary = f.get("def", {})
			var sid := str(d.get("skill_id", ""))
			# 11.16：主动技能开场先走满一次冷却（见 BattleSimShared.ACTIVE_SKILL_DEFAULT_CD）。
			# 数据里残留的 opening_cd 不再读取。
			var open_cd := opening_skill_cooldown(f)
			if open_cd > 0.0:
				f.skill_ready = maxf(float(f.get("skill_ready", 0.0)), open_cd)
			# 11.21 偷袭者：没有冷却，但开战 opening_delay 秒后才能第一次用技能。
			var open_delay := float(d.get("opening_delay", 0.0))
			if open_delay > 0.0:
				f.skill_ready = maxf(float(f.get("skill_ready", 0.0)), open_delay)
			# 4 星天使：开场若干秒控制免疫（与冷却无关的另一件事）。
			var immune_sec := float(d.get("control_immune_sec", 0.0))
			if immune_sec > 0.0:
				StatusEffectService.add_status(f, "control_immune", immune_sec, {})
			if sid == "guardian_shield_taunt":
				_grant_shield(f, maxi(1, int(round(float(f.max_hp) * float(d.get("start_shield_pct", 0.20))))))
				f.taunt_active = true
				f.taunt_radius = float(d.get("taunt_radius", 180.0))
				# 10.21 审查批次：光之卫士的四星技能音。
				#
				# 派发点为什么在这里：`guardian_shield_taunt` **不在** `_tick_skills`
				# 里（它是一次性开场被动，没有 `skill_ready` 上升沿），
				# 也没有 proc / 真事件通道。这里补一条 `sfx_proc`，
				# 由 BattleVfx._maybe_play_sfx_proc 消费 ——
				# 门控（自身+友军+四星）在那里，与其它四星技能音同口径。
				#
				# ⚠️ 与 `left_neighbor_sacrifice` 的 elif 分支保持分开：那条是死侍的，
				#    不要顺手把这条音也给它。
				_emit_sfx_proc(state, "guardian_shield_taunt", f, f)
			elif sid == "left_neighbor_sacrifice":
				BattleSimSkills._apply_death_servant_aura(f, team_units, d)
				# 11.18 用户定：所有星级都只绑**自己正后方**的棋子（同一列、往后一排；
				# 棋盘 row 0 是前排，所以后方 = slot + 列数）。死侍站最后一排就没有可绑的。
				# 死侍只能牺牲一次 —— DamageService._try_sacrifice_revive 会判 guard.alive。
				# 4 星另有「死侍自己先阵亡 → 全员回血」，见 _process_death_servant_fall。
				var servant_slot := int(f.get("slot", -1))
				var behind_slot := servant_slot + GameConstants.BOARD_COLUMNS
				var target := _owned_unit_at_slot(team_units, behind_slot, f) if servant_slot >= 0 and behind_slot < GameConstants.CELL_COUNT else {}
				if not target.is_empty():
					target.sacrifice_guardian = f
					f.guard_target_uid = str(target.get("uid", ""))
					f.vfx_skill_target_uid = str(target.get("uid", ""))
			DamageService.clear_stat_context()
	if _team_has_skill(player, "guardian_shield_taunt"):
		event_log.append(TranslationServer.translate("log_light_guard"))
	if _team_has_skill(player, "left_neighbor_sacrifice"):
		event_log.append(TranslationServer.translate("log_deadpool_bind"))


# 赤灯使双方同 tick 就绪时，先各自选好路和目标再一起结算，谁也不会被对方先沉默掉。
# 11.16 起不再第 0 秒开场施放：和其它主动技能一样先走满冷却（开场 skill_ready = skill_cd），
# 冷却一好就在这里结算；_tick_skills 看到 skill_ready 已后移，不会重复施放。
# 若不这样做，_tick_skills 先跑我方再跑敌方，同冷却的两盏灯永远是我方先手、敌方被沉默。
static func _tick_ready_lanterns(state: Dictionary) -> void:
	var elapsed := float(state.get("elapsed", 0.0))
	var opening: Array = []
	for team_units in [state.get("player", []), state.get("enemy", [])]:
		for caster: Dictionary in team_units:
			if not bool(caster.get("alive", false)) or str(caster.get("def", {}).get("skill_id", "")) != "aoe_silence":
				continue
			if elapsed < float(caster.get("skill_ready", 0.0)):
				continue
			if StatusEffectService.has_status(caster, "silence") or StatusEffectService.is_stunned(caster) or StatusEffectService.has_status(caster, "fear"):
				continue
			var opponents: Array = state.get("enemy", []) if str(caster.get("team", "")) == "player" else state.get("player", [])
			var targets := CrimsonCombat.lantern_targets(caster, opponents)
			if not targets.is_empty():
				opening.append({"caster": caster, "targets": targets})
	for cast: Dictionary in opening:
		var caster: Dictionary = cast.caster
		var d: Dictionary = caster.get("def", {})
		CrimsonRuneService.begin_action(caster, state)
		DamageService.begin_stat_context(state, caster)
		DamageService.set_hit_context("skill", false, str(d.get("race", "")), "aoe_silence")
		CrimsonCombat.skill_lantern(caster, cast.targets, d, state)
		var cd := float(d.get("skill_cd", 10.0)) * float(caster.get("skill_cd_multiplier", 1.0))
		caster.skill_ready = float(state.elapsed) + cd
		DamageService.clear_stat_context()
		CrimsonRuneService.end_action(caster)


# 施法前的距离判定：和普攻用同一套目标选择 + 有效射程。射程内有合法敌人才允许施法。
# 辅助技（治疗/增益）也走这条：nearest 敌人进入自己射程 = 本路已交战，才开始起作用。
#
# ★ 9.27：`bodies` 必须传进来。这条判定调用 `_select_target`，而 `_select_target`
# 会**写 `caster.locked_target_uid`** —— 它跑在 `_step_team` **之前**，所以谁先选谁
# 定锁。修前这里不传 bodies（旧口径 = 直线最近），于是"被友军挡住的那个目标"会被
# 先写进锁，随后 `_step_team` 的可达性避让因为"锁还有效"而根本不生效。
static func _skill_target_in_range(caster: Dictionary, opponents: Array, bodies: Array = []) -> bool:
	var target := _select_target(caster, opponents, bodies)
	if target.is_empty():
		return false
	var caster_pos: Vector2 = caster.get("pos", Vector2.ZERO)
	var target_pos: Vector2 = target.get("pos", Vector2.ZERO)
	return caster_pos.distance_to(target_pos) <= _effective_attack_distance(caster, target) + ATTACK_RANGE_EPS

static func _tick_skills(casters: Array, opponents: Array, state: Dictionary) -> void:
	# 9.27：与 `_step_team` 用同一份 bodies（双方全体）。技能的射程判定也会写
	# `locked_target_uid`，必须和普攻看到同一个"谁挡在谁前面"的世界，否则
	# 毒灵的可达性避让会被先跑的技能判定用旧口径覆盖掉。
	var bodies: Array = []
	bodies.append_array(state.get("player", []))
	bodies.append_array(state.get("enemy", []))
	for caster: Dictionary in casters:
		if not bool(caster.get("alive", false)):
			continue
		var d: Dictionary = caster.get("def", {})
		var sid := str(d.get("skill_id", ""))
		if sid.is_empty() or sid == "none":
			continue
		if StatusEffectService.has_status(caster, "silence") or StatusEffectService.is_stunned(caster) or StatusEffectService.has_status(caster, "fear"):
			continue
		if float(state.elapsed) < float(caster.get("skill_ready", 0.0)):
			continue
		# 技能距离判定（方案 A）：自己射程内没有敌人就不放，冷却不消耗，
		# 等敌人进入射程再放。复用普攻同一套 _select_target + _effective_attack_distance，
		# 实现"用单位自己的射程"，堵住"开场冷却一到就隔着半张地图乱开"。
		# 治疗/增益等辅助技也一并按此判定：等自己这一路真正交战了才开始起作用。
		#
		# 例外 skill_global：全场技不吃射程判定。法阵友军里的近战体型（噬兽、厄夜）
		# 否则要贴到脸上才能放"全场"大招，多半没走到就死了。这批的开场时机改由
		# 开场先走满冷却把关（11.16），不会一到 0 秒就隔着半张地图开。
		if not bool(d.get("skill_global", false)) and not _skill_target_in_range(caster, opponents, bodies):
			continue
		# 11.18 偷袭者（recast_on_target_death）：没有计时冷却，开场直接突袭；
		# 上一次突袭的目标还活着就不再放，目标一死（不论被谁打死）立刻突袭下一个。
		if sid == "blink_low_def_backline" and bool(d.get("recast_on_target_death", false)) and _blink_target_still_alive(caster, opponents):
			continue
		# 11.21 偷袭者吟唱（chant_sec）：每次突袭前先原地吟唱，吟唱期间不移动、不普攻
		# （_step_team 看 skill_chant 状态），吟唱完才位移。吟唱开始时场上必须有可突袭的目标；
		# 吟唱中被沉默 / 眩晕 / 恐惧不会取消，只是等控制结束后再出手。
		if sid == "blink_low_def_backline" and float(d.get("chant_sec", 0.0)) > 0.0:
			if not caster.has("blink_chant_until"):
				if _lowest_def_backline(caster, opponents).is_empty():
					continue
				var chant_sec := float(d.get("chant_sec", 0.0))
				caster["blink_chant_until"] = float(state.elapsed) + chant_sec
				StatusEffectService.add_status(caster, "skill_chant", chant_sec, {})
				continue
			if float(state.elapsed) < float(caster.get("blink_chant_until", 0.0)) - 0.001:
				continue
			caster.erase("blink_chant_until")
		var old_ready := float(caster.get("skill_ready", 0.0))
		CrimsonRuneService.begin_action(caster, state)
		DamageService.begin_stat_context(state, caster)
		# Every apply_damage inside this dispatch is skill damage. clear_stat_context()
		# at the end of this iteration resets the tag (see DamageService).
		DamageService.set_hit_context("skill", false, str(d.get("race", "")), sid)
		match sid:
			"random_ally_buff":
				CrimsonCombat.skill_dancer(caster, casters, d, state)
				caster.skill_ready = float(state.elapsed) + float(d.get("skill_cd", 5.0))
			"frost_status":
				CrimsonCombat.skill_icey(caster, opponents, d, state)
				caster.skill_ready = float(state.elapsed) + float(d.get("skill_cd", 6.0))
			"aoe_silence":
				var lantern_targets := CrimsonCombat.lantern_targets(caster, opponents)
				if not lantern_targets.is_empty():
					CrimsonCombat.skill_lantern(caster, lantern_targets, d, state)
					caster.skill_ready = float(state.elapsed) + float(d.get("skill_cd", 10.0))
			"lowest_ally_heal":
				BattleSimSkills._skill_lowest_ally_heal(caster, casters, d)
				caster.skill_ready = float(state.elapsed) + float(d.get("skill_cd", 4.0))
			"nearest_ally_bless":
				BattleSimSkills._skill_nearest_ally_bless(caster, casters, d)
				caster.skill_ready = float(state.elapsed) + float(d.get("skill_cd", 6.0))
			"nearby_ally_heal_buff":
				BattleSimSkills._skill_nearby_ally_heal_buff(caster, casters, d)
				caster.skill_ready = float(state.elapsed) + float(d.get("skill_cd", 7.0))
			"random_attribute_bolt":
				BattleSimSkills._skill_random_attribute_bolt(caster, opponents, d)
				caster.attack_count = int(caster.get("attack_count", 0)) + 1
				caster.skill_ready = float(state.elapsed) + float(d.get("skill_cd", 2.5))
			"judgement_strike":
				BattleSimSkills._skill_judgement(caster, opponents, d)
				caster.skill_ready = float(state.elapsed) + float(d.get("skill_cd", 2.0))
			"random_ally_damage_reduction":
				BattleSimSkills._skill_archangel(caster, casters, d)
				caster.skill_ready = float(state.elapsed) + float(d.get("skill_cd", 6.0))
			"global_divine_blast":
				BattleSimSkills._skill_god_king(caster, opponents, d, state)
				caster.skill_ready = float(state.elapsed) + float(d.get("skill_cd", 8.0))
			"silence_bolt":
				BattleSimSkills._skill_silence_bolt(caster, opponents, d, state)
				caster.skill_ready = float(state.elapsed) + float(d.get("skill_cd", 4.0))
			"fear":
				BattleSimSkills._skill_fear(caster, opponents, d, state)
				caster.skill_ready = float(state.elapsed) + float(d.get("skill_cd", 6.0))
			"stun":
				BattleSimSkills._skill_stun(caster, opponents, d, state)
				caster.skill_ready = float(state.elapsed) + float(d.get("skill_cd", 5.0))
			"black_hole":
				BattleSimSkills._skill_black_hole(caster, opponents, d, state)
				caster.skill_ready = float(state.elapsed) + float(d.get("skill_cd", 8.0))
			"blink_low_def_backline":
				if bool(d.get("recast_on_target_death", false)):
					# 无冷却：能否再放只看 blink_target_uid 指向的目标是否还活着（见上面的判定）。
					# 真的突袭到人时把 skill_ready 抬一个 tick，给表现层一个施法上升沿；
					# 场上没有可突袭的目标时不动，下一 tick 再找。
					caster.erase("blink_target_uid")
					BattleSimSkills._skill_blink_low_def_backline(caster, casters, opponents, d, state)
					if caster.has("blink_target_uid"):
						caster.skill_ready = float(state.elapsed) + 0.1
				else:
					var killed := BattleSimSkills._skill_blink_low_def_backline(caster, casters, opponents, d, state)
					caster.skill_ready = float(state.elapsed) if killed and bool(d.get("refresh_on_kill", false)) else float(state.elapsed) + float(d.get("skill_cd", 5.0))
			"shared_hp_link":
				_skill_shared_hp_link(caster, opponents, d, state)
				caster.skill_ready = float(state.elapsed) + 1.0
			"front_cone_stun":
				BattleSimSkills._skill_front_cone_stun(caster, opponents, d, state)
				caster.skill_ready = float(state.elapsed) + float(d.get("skill_cd", 5.0))
			"element_meteor":
				BattleSimSkills._skill_element_meteor(caster, opponents, d)
				caster.skill_ready = float(state.elapsed) + float(d.get("skill_cd", 6.0))
			"holy_purify":
				BattleSimSkills._skill_holy_purify(caster, casters, d)
				caster.skill_ready = float(state.elapsed) + float(d.get("skill_cd", 8.0))
			"apocalypse_charge":
				# 9.23 第五批：蓄力**真的开始**的那一次补事件（用户口径「开始蓄力的音效
				# 仅播放一次」）。返回值就是「这次真的开始了」—— `_skill_apocalypse_charge`
				# 在「已经在蓄力」时会提前 return false，那一次不该再响。
				if BattleSimSkills._skill_apocalypse_charge(caster, state, d):
					_emit_sfx_proc(state, "apocalypse_charge", caster, caster)
				caster.skill_ready = float(state.elapsed) + float(d.get("skill_cd", 8.0))
			"mirror_clone":
				# 9.23 第五批：**真的召唤出分身**的那一次补事件。该技能每秒都会被
				# `_tick_skills` 调到一次（`skill_ready = elapsed + 1.0`），
				# 但只有分身数量变化的那一次才该响 —— 原来挂在施法边沿上，
				# 于是每秒重响一次，用户原话是「一直播放」。
				if BattleSimSkills._skill_mirror_clone(caster, state, d) > 0:
					_emit_sfx_proc(state, "mirror_clone", caster, caster)
				caster.skill_ready = float(state.elapsed) + 1.0
			"shell_guard":
				BattleSimSkills._skill_shell_guard(caster, d)
				caster.skill_ready = float(state.elapsed) + 6.0
			"bubble_dream":
				BattleSimSkills._skill_bubble_dream(caster, casters, opponents, d, state)
				caster.skill_ready = float(state.elapsed) + float(d.get("skill_cd", 6.0))
			"holy_song":
				BattleSimSkills._skill_holy_song(caster, casters, d, state)
				caster.skill_ready = float(state.elapsed) + float(d.get("skill_cd", 10.0))
			"twin_strike":
				BattleSimSkills._skill_twin_strike(caster, state, d)
				caster.skill_ready = float(state.elapsed) + float(d.get("skill_cd", 10.0))
			"arrow_rain":
				BattleSimSkills._skill_arrow_rain(caster, opponents, d)
				caster.skill_ready = float(state.elapsed) + float(d.get("skill_cd", 6.0))
			"steel_order":
				BattleSimSkills._skill_steel_order(caster, casters, d)
				caster.skill_ready = float(state.elapsed) + float(d.get("skill_cd", 8.0))
			"time_slow":
				BattleSimSkills._skill_time_slow(caster, opponents, d)
				caster.skill_ready = float(state.elapsed) + float(d.get("skill_cd", 8.0))
			"gold_charge":
				BattleSimSkills._skill_gold_charge(caster, opponents, d, state)
				# 11.16 用户定统一 7 秒：mercenaries.json 同步改成 skill_cd 7.0，这里改读数据。
				caster.skill_ready = float(state.elapsed) + float(d.get("skill_cd", 7.0))
			"king_aura":
				BattleSimSkills._skill_king_aura(caster, casters, d)
				caster.skill_ready = float(state.elapsed) + 2.0
			# 法阵友军。全场技在场上没有可打目标时返回 false，此时不进冷却，留到真正
			# 有敌人时再放，空放掉一发冷却就白走了。
			"burn_claw":
				BattleSimSkills._skill_ally_self_sustain(caster, d)
				caster.skill_ready = float(state.elapsed) + float(d.get("skill_cd", 5.0))
			"soul_chain":
				if BattleSimSkills._skill_ally_mass_stun(caster, opponents, d):
					caster.skill_ready = float(state.elapsed) + float(d.get("skill_cd", 9.0))
			"devour_bite":
				if BattleSimSkills._skill_ally_mass_silence(caster, opponents, d):
					caster.skill_ready = float(state.elapsed) + float(d.get("skill_cd", 12.0))
			"hell_burst":
				if BattleSimSkills._skill_ally_inferno(caster, opponents, d):
					caster.skill_ready = float(state.elapsed) + float(d.get("skill_cd", 9.0))
			"eternal_night":
				if BattleSimSkills._skill_ally_meteor(caster, opponents, d):
					caster.skill_ready = float(state.elapsed) + float(d.get("skill_cd", 12.0))
		var new_ready := float(caster.get("skill_ready", old_ready))
		# 倍率 < 1 是自己的时空压缩；> 1 是对面的时空压缩给加长的（11.29）。
		if new_ready > float(state.elapsed) and not is_equal_approx(float(caster.get("skill_cd_multiplier", 1.0)), 1.0):
			caster.skill_ready = float(state.elapsed) + (new_ready - float(state.elapsed)) * float(caster.skill_cd_multiplier)
		if float(caster.get("skill_ready", old_ready)) != old_ready and _skill_cast_should_shake(caster):
			_add_visual_event(state, "skill_shake", caster, 9.0 if bool(d.get("is_boss", false)) or d.has("series") else 6.5, 0.22)
		DamageService.clear_stat_context()
		CrimsonRuneService.end_action(caster)
		constrain_battle_positions(state)


static func _on_unit_killed(killer: Dictionary, victim: Dictionary, state: Dictionary, killer_team: Array, victim_team: Array) -> void:
	# 11.16：击杀类效果已在这里结算，_process_pending_kill_effects 的补扫据此跳过。
	victim["kill_effects_done"] = true
	state.total_deaths = int(state.get("total_deaths", 0)) + 1
	if str(killer.get("def", {}).get("skill_id", "")) == "death_hunt":
		_heal_unit(killer, maxi(1, int(round(float(killer.max_hp) * float(killer.get("def", {}).get("kill_heal_pct", 0.15))))))
		state.visual_events.append({"type": "unit_skill_proc", "skill_id": "death_hunt_kill", "source_uid": str(killer.get("uid", "")), "target_uid": str(victim.get("uid", ""))})
	BattleSimTreasures._apply_soul_devour_on_death(state, victim)
	BattleSimTreasures._queue_twin_revive(victim, state)
	BattleSimTreasures._queue_phoenix_revive(victim, state)
	BattleSimTreasures._apply_soul_counter_treasure(killer, victim)
	if str(victim.get("team", "")) == "enemy":
		_add_kill_reward(state, killer, victim, true)
	else:
		_add_kill_reward(state, killer, victim, false)
	BattleSimTreasures._apply_kill_treasures(killer, victim, victim_team)
	var vd: Dictionary = victim.get("def", {})
	if str(vd.get("skill_id", "")) == "death_poison_explosion":
		# 9.30：爆炸本体抽到 BattleSimTreasures.apply_death_poison_explosion，
		# 与 per-tick 清扫（_process_death_explosions，专补技能/AOE 致死）共用同一份判据。
		# 这里保留**即时**引爆（普攻路径行为不变），并落标记让清扫不再重复炸。
		victim.death_explosion_done = true
		BattleSimTreasures.apply_death_poison_explosion(victim, vd, killer_team)
	_maybe_spawn_parasite_clone(killer, victim, state)
	# 母灵计数已移到每 tick 的死亡清扫 _process_single_race_death 里，
	# 那条路能捕获普攻/技能/AOE 所有致死方式（本入口只覆盖普攻），且天然排除处决。


static func _maybe_spawn_parasite_clone(killer: Dictionary, victim: Dictionary, state: Dictionary) -> bool:
	# Parasite is a true last-hit effect: only Leech's own basic-attack kill may
	# create the clone. Do not retain a permanent mark on targets, because that
	# lets an ally's later hit claim the parasite. Boss fighters are immune.
	if str(killer.get("def", {}).get("skill_id", "")) != "parasite_on_kill" or _is_boss_fighter(victim):
		return false
	var clone := victim.duplicate(true)
	var inherited_money_multiplier := maxf(1.0, float(victim.get("money_set_multiplier", 1.0)))
	var inherited_money_hp_multiplier := maxf(1.0, float(victim.get("money_set_hp_multiplier", inherited_money_multiplier)))
	clone.uid = "%s_parasite_%d" % [str(killer.team), int(state.get("total_deaths", 0))]
	clone.team = str(killer.team)
	clone.hp = maxi(1, int(round(float(victim.max_hp) / inherited_money_hp_multiplier * float(killer.get("def", {}).get("clone_hp_pct", 0.10)))))
	clone.max_hp = clone.hp
	clone.atk = maxi(1, int(round(float(victim.atk) / inherited_money_multiplier * float(killer.get("def", {}).get("clone_atk_def_pct", 0.50)))))
	clone.defense = maxi(0, int(round(float(victim.defense) * float(killer.get("def", {}).get("clone_atk_def_pct", 0.50)))))
	clone.mres = maxi(0, int(round(float(victim.get("mres", victim.defense)) * float(killer.get("def", {}).get("clone_atk_def_pct", 0.50)))))
	clone.alive = true
	clone.statuses = {}
	clone.erase("money_set_multiplier")
	clone.erase("money_set_hp_multiplier")
	clone.erase("kill_effects_done")
	# 10.09 bug 文档第 4 条：分身不在 `unit_stats` 里（每个 uid 只在开场登记一次），
	# 所以它打出的伤害、它挂的毒一直无人认领（实测见 probe_attr_paths.gd 的 _case_clone_dot）。
	# 给它打上「无归属来源」标记：归属按击杀者（也就是寄生灵自己）的席位走，进元素旁路。
	# 注意不改 clone.owner_slot —— 那是 duplicate 自受害者来的，动它会牵动羁绊解析。
	clone[DamageService.UNATTRIBUTED_OWNER_KEY] = int(killer.get("owner_slot", -1))
	((state.player) if str(killer.team) == "player" else (state.enemy)).append(clone)
	return true


static func _skill_shared_hp_link(caster: Dictionary, opponents: Array, _d: Dictionary, state: Dictionary) -> void:
	if bool(caster.get("shared_link_spent", false)):
		return
	var current := _fighter_by_uid(state.get("player", []) + state.get("enemy", []), str(caster.get("shared_link_uid", "")))
	if not current.is_empty() and bool(current.get("alive", false)):
		if _is_boss_fighter(current) or _is_formation_ally_fighter(current):
			current.erase("shared_link_uid")
			current.erase("shared_link_last_hp")
			caster.erase("shared_link_uid")
			caster.erase("shared_link_last_hp")
		else:
			return
	var target := _nearest_non_boss(caster, _link_targets_without_doom(caster, opponents))
	if target.is_empty():
		return
	_convert_link_target_to_caster_team(caster, target, opponents, state)
	caster.shared_link_uid = str(target.uid)
	target.shared_link_uid = str(caster.uid)
	caster.vfx_skill_target_uid = str(target.uid)
	caster.shared_link_last_hp = int(caster.hp)
	target.shared_link_last_hp = int(target.hp)
	caster.shared_link_spent = true
	state.log.append(TranslationServer.translate("log_convert") % [str(caster.get("name", "?")), str(target.get("name", "?"))])


static func _nearest_non_boss(f: Dictionary, opponents: Array) -> Dictionary:
	var best: Dictionary = {}
	var best_dist := INF
	for o in opponents:
		if not bool(o.get("alive", false)) or _is_boss_fighter(o) or _is_formation_ally_fighter(o) or not _can_target(f, o, opponents):
			continue
		var dist: float = float(f.pos.distance_squared_to(o.pos))
		if dist < best_dist:
			best_dist = dist
			best = o
	return best


# 血链的候选池：末日守卫与**唯一棋子**都不在其中。
#
# 9.14 反馈（末日守卫）：两只末日守卫互相连接会把对面整只策反过来，而
# shared_hp_link 的「双方共享生命损失」判定依赖 caster/target 分属两队 ——
# 互连之后一边白拿一个满编单位，连接本身也失去意义。
#
# 9.20 bug 文档第 1 条（隐藏限制）：**唯一棋子**（unique_on_board，即神王 /
# 末日守卫 / 大天使 / 黑龙 / 人王 / 母灵）不能被血链策反。它们每队只能上场
# 一只、而且都是阵容核心，被一发血链白拿走等于直接判负 —— 这条限制不上文案，
# 属于隐藏机制。末日守卫本身也是唯一棋子，两条规则在它身上重合，保留本函数的
# `_is_doom_guard_fighter` 判定是为了在 def 缺失 unique_on_board 时仍能拦住。
# Boss（boss_*）与法阵守护者（ally_*）也在这里排除。9.25 之前只排 ally 没排 boss，
# 理由是「boss 由 _nearest_non_boss 拦」—— 行为上确实拦住了（本函数只有一个调用点，
# 结果直接喂给 _nearest_non_boss），但函数名承诺的是「可连目标池」，
# 留一只 boss 在里面，第二个调用方一出现就会踩坑。9.25 探针
# （work/_qa_922/probe_blood_link_boss_immune_925.gd Part 2）就是因为这条断言红了。
# 现在两边都判，与 _is_formation_ally_fighter 的防御性重复同一形状。
#
# 9.27 bug 文档第 1 条：候选池再加一条**星级不高于自身**（target.star <= caster.star）。
# 末日守卫 1~3 星时把对面一只 4 星核心直接策反过来，等于白拿对方整只主力；
# 这条与「非Boss / 非唯一棋子」同层，属**候选池**约束，改判定只动这一处。
# star 由 BattleSimShared._fighter_from_def 写入（第 6 个参数），缺字段按 1 星。
static func _link_targets_without_doom(caster: Dictionary, opponents: Array) -> Array:
	var caster_star := maxi(1, int(caster.get("star", 1)))
	var out: Array = []
	for o in opponents:
		if o == caster or _is_doom_guard_fighter(o) or _is_unique_fighter(o) or _is_boss_fighter(o) or _is_formation_ally_fighter(o):
			continue
		if maxi(1, int(o.get("star", 1))) > caster_star:
			continue
		out.append(o)
	return out


# 唯一棋子：def 上带 unique_on_board（与备战阶段的上场限制同一个字段，
# 见 PrepBoardController._would_exceed_board_limit）。缺字段按 false。
static func _is_unique_fighter(fighter: Dictionary) -> bool:
	var d: Dictionary = fighter.get("def", {})
	return bool(d.get("unique_on_board", false))


static func _is_doom_guard_fighter(fighter: Dictionary) -> bool:
	var d: Dictionary = fighter.get("def", {})
	if str(d.get("skill_id", "")) == "shared_hp_link":
		return true
	return str(fighter.get("id", d.get("id", ""))) == "dark_doom"


static func _is_boss_fighter(fighter: Dictionary) -> bool:
	var d: Dictionary = fighter.get("def", {})
	var id := str(fighter.get("id", d.get("id", "")))
	return bool(d.get("is_boss", false)) or id.begins_with("boss_")


# 法阵守护者（第 21 回合按法阵血量召唤的友军，ally_*）。9.25 反馈第 1 条：
# 末日守卫的血链能把这些法阵 boss 策反过来。它们既不是 `boss_*`（_is_boss_fighter
# 抓不到），也不是玩家棋子，被血链一转换就白拿一只高血守护者、连接本身也失去意义，
# 与「Boss 免疫」的既有口径同类，因此血链候选池必须显式排除。
# 与 _ignores_treasure 同一个 `is_formation_ally` 字段（BattleSimShared._fighter_from_def
# 写入），并补一条 ally_ 前缀兜底，防止 def 缺失时漏网。
static func _is_formation_ally_fighter(fighter: Dictionary) -> bool:
	var d: Dictionary = fighter.get("def", {})
	var id := str(fighter.get("id", d.get("id", "")))
	return bool(fighter.get("is_formation_ally", false)) or id.begins_with("ally_")


static func _convert_link_target_to_caster_team(caster: Dictionary, target: Dictionary, opponents: Array, state: Dictionary) -> void:
	var caster_team := str(caster.get("team", ""))
	var old_team := str(target.get("team", ""))
	if caster_team.is_empty() or old_team == caster_team:
		return
	var from_team: Array = state.get("player", []) if old_team == "player" else state.get("enemy", [])
	var to_team: Array = state.get("player", []) if caster_team == "player" else state.get("enemy", [])
	from_team.erase(target)
	opponents.erase(target)
	target.team = caster_team
	to_team.append(target)


static func _blink_target_still_alive(caster: Dictionary, opponents: Array) -> bool:
	var uid := str(caster.get("blink_target_uid", ""))
	if uid.is_empty():
		return false
	for o: Dictionary in opponents:
		if str(o.get("uid", "")) == uid:
			# 目标变成打不到的状态（被转化、不可选中）也算"没了"，否则偷袭者会永远卡住。
			return bool(o.get("alive", false)) and _can_target(caster, o, opponents)
	return false


static func _lowest_def_backline(caster: Dictionary, opponents: Array) -> Dictionary:
	var pool := []
	for o in opponents:
		if bool(o.get("alive", false)) and _can_target(caster, o, opponents):
			pool.append(o)
	if pool.is_empty():
		return {}
	pool.sort_custom(func(a, b):
		var ad := int(a.get("defense", 0))
		var bd := int(b.get("defense", 0))
		if ad != bd:
			return ad < bd
		var aback := float(a.pos.y) if str(caster.get("team", "")) == "player" else ARENA_H - float(a.pos.y)
		var bback := float(b.pos.y) if str(caster.get("team", "")) == "player" else ARENA_H - float(b.pos.y)
		# C23a：防御和纵深都相同时的稳定次级键。同样是选目标的排序，
		# 平手时顺序不定 = 战斗结果不定。
		if not is_equal_approx(aback, bback):
			return aback < bback
		return str(a.get("uid", "")) < str(b.get("uid", ""))
	)
	return pool[0]


static func _process_shared_links(state: Dictionary) -> void:
	var fighters: Array = state.get("player", []) + state.get("enemy", [])
	var processed := {}
	for f in fighters:
		if not bool(f.get("alive", false)):
			_clear_shared_link_for_dead_unit(f, fighters)
			continue
		var uid := str(f.get("uid", ""))
		if processed.has(uid):
			continue
		var peer_uid := str(f.get("shared_link_uid", ""))
		if peer_uid.is_empty():
			continue
		var peer := _fighter_by_uid(fighters, peer_uid)
		if peer.is_empty() or not bool(peer.get("alive", false)):
			f.erase("shared_link_uid")
			f.erase("shared_link_last_hp")
			continue
		processed[uid] = true
		processed[str(peer.get("uid", ""))] = true
		var f_loss := maxi(0, int(f.get("shared_link_last_hp", f.hp)) - int(f.hp))
		var peer_loss := maxi(0, int(peer.get("shared_link_last_hp", peer.hp)) - int(peer.hp))
		if f_loss > 0:
			DamageService.apply_damage(peer, f_loss, true)
		if peer_loss > 0:
			DamageService.apply_damage(f, peer_loss, true)
		f.shared_link_last_hp = int(f.hp)
		peer.shared_link_last_hp = int(peer.hp)
		# 4 星末日守卫：链接期间每秒回自己一定比例的最大生命。
		# 原稿写的是「每秒回 30 血」的绝对值 —— 全表唯一，4 星完全没变强，
		# 所以改成百分比（设计文档 §5.7）。link_regen_pct 只在 4 星的 star4
		# 覆写里有，1~3 星这里一行都不执行。
		_apply_shared_link_regen(f, peer)


# 链接双方里，谁是末日守卫谁回血（另一方是被链接的敌人，不回）。
# 按 tick 折算：TICK_SEC 是 0.1 秒，所以每 tick 回「每秒量」的十分之一。
static func _apply_shared_link_regen(a: Dictionary, b: Dictionary) -> void:
	for unit in [a, b]:
		var pct := float((unit.get("def", {}) as Dictionary).get("link_regen_pct", 0.0))
		if pct <= 0.0:
			continue
		var per_tick := int(round(float(unit.get("max_hp", 0)) * pct * TICK_SEC))
		if per_tick > 0:
			_heal_unit(unit, per_tick)


static func _clear_shared_link_for_dead_unit(unit: Dictionary, fighters: Array) -> void:
	var peer_uid := str(unit.get("shared_link_uid", ""))
	if peer_uid.is_empty():
		return
	var peer := _fighter_by_uid(fighters, peer_uid)
	unit.erase("shared_link_uid")
	unit.erase("shared_link_last_hp")
	if not peer.is_empty():
		peer.erase("shared_link_uid")
		peer.erase("shared_link_last_hp")

static func _fighter_by_uid(fighters: Array, uid: String) -> Dictionary:
	if uid.is_empty():
		return {}
	for f in fighters:
		if str(f.get("uid", "")) == uid:
			return f
	return {}


static func _process_boss_charges(state: Dictionary) -> void:
	for caster in state.get("player", []) + state.get("enemy", []):
		if not bool(caster.get("alive", false)) or not caster.has("apocalypse_due"):
			continue
		if int(caster.get("shield", 0)) <= 0:
			caster.erase("apocalypse_due")
			state.log.append(TranslationServer.translate("log_arbiter_interrupted"))
			# 9.23 第五批：蓄力被打断 —— 只收口蓄力音，不补音
			# （用户口径：「蓄力时的音效暂停播放」）。
			_emit_sfx_proc(state, "apocalypse_stop", caster, caster)
			continue
		if float(state.elapsed) < float(caster.apocalypse_due):
			continue
		var opponents: Array = state.player if str(caster.team) == "enemy" else state.enemy
		DamageService.begin_stat_context(state, caster)
		var hit_any := false
		for o in opponents:
			if bool(o.get("alive", false)) and _can_target(caster, o, opponents):
				var charged := DamageService.apply_damage(o, maxi(1, int(round(float(caster.atk) * float(caster.get("apocalypse_damage_atk_pct", 2.5))))), bool(caster.get("apocalypse_ignore_def", true)))
				if charged > 0:
					DamageService.emit_confirmed_skill_damage(state, caster, o, charged, "apocalypse_charge")
					hit_any = true
		DamageService.clear_stat_context()
		state.log.append(TranslationServer.translate("log_arbiter_charged"))
		caster.erase("apocalypse_due")
		caster.erase("apocalypse_damage_atk_pct")
		caster.erase("apocalypse_ignore_def")
		# 9.23 第五批：蓄力窗口结束。分两档，与用户在 BattleVfx 那边的旧口径一致：
		#   * 真的打出了全场伤害 → 先收口蓄力音，再放「蓄力完成」音；
		#   * 蓄力完成了但这一下**没打到任何人**（那条线上的目标已经死光 / 打不动）
		#     → 只收口，不补完成音。
		# 两档都收口是有意的：蓄力音是 2 秒的一次性音，漏收口就会在「已经打完了」
		# 之后再响一小段，与画面错位（9.22 的 stop_cue 排在两个分支之前就是这个原因）。
		_emit_sfx_proc(state, "apocalypse_impact" if hit_any else "apocalypse_stop", caster, caster)


static func _add_team_final_formation_allies(player: Array, enemy: Array) -> void:
	var pd := _formation_ally_def_for_hp(GameState.team_hp)
	if not pd.is_empty():
		var p := _fighter_from_def(pd, 22, "player", player.size(), 26, 1, false, true)
		p.pos = Vector2(TEAM_LANE_CENTERS[1], _opening_y("player", 180.0))
		p["lane"] = 1
		p.uid = "player_team_final_ally"
		player.append(p)
	var ed := _formation_ally_def_for_hp(GameState.enemy_team_hp)
	if not ed.is_empty():
		var e := _fighter_from_def(ed, 2, "enemy", enemy.size(), 26, 1, false, true)
		e.pos = Vector2(TEAM_LANE_CENTERS[1], _opening_y("enemy", 180.0))
		e["lane"] = 1
		e.uid = "enemy_team_final_ally"
		enemy.append(e)

static func _add_final_formation_allies(player: Array, enemy: Array) -> void:
	var pd := _formation_ally_def_for_hp(GameState.player_formation_hp)
	if not pd.is_empty():
		player.append(_fighter_from_def(pd, 22, "player", player.size(), 26, 1, false, true))
	var ed := _formation_ally_def_for_hp(GameState.enemy_formation_hp)
	if not ed.is_empty():
		enemy.append(_fighter_from_def(ed, 2, "enemy", enemy.size(), 26, 1, false, true))


# Final Round alone changes the real combat axis. Keep each 4x4 board's
# 56px column pitch in simulation space so combat range matches the formation.
# Three boards occupy a taller final-only field; ordinary rounds stay at 520px.
static func _apply_final_round_left_right_layout(player: Array, enemy: Array) -> void:
	for fighter in player + enemy:
		var old_pos := Vector2(fighter.get("pos", Vector2(ARENA_W * 0.5, ARENA_H * 0.5)))
		var lane := int(fighter.get("lane", -1))
		var lane_center_x := ARENA_W * 0.5
		var lane_center_y := FINAL_ARENA_H * 0.5
		if lane >= 0 and lane < FINAL_LANE_CENTERS_Y.size():
			lane_center_x = float(TEAM_LANE_CENTERS[lane])
			lane_center_y = float(FINAL_LANE_CENTERS_Y[lane])
		var rotated := Vector2(
			ARENA_W * 0.5 + (ARENA_MID_Y - old_pos.y) * 1.25,
			lane_center_y + old_pos.x - lane_center_x
		)
		fighter.pos = Vector2(
			clampf(rotated.x, 80.0, ARENA_W - 80.0),
			clampf(rotated.y, combat_y_margin(), FINAL_ARENA_H - combat_y_margin())
		)
	# A formation ally can occupy four cells (60px body radius). Keep its
	# spawn clear of the board rows and preserve the left/right symmetry.
	for fighter in player:
		if bool(fighter.get("is_formation_ally", false)):
			fighter.pos = Vector2(195.0, 240.0)
			fighter["lane"] = 1
	for fighter in enemy:
		if bool(fighter.get("is_formation_ally", false)):
			fighter.pos = Vector2(805.0, 240.0)
			fighter["lane"] = 1


# 11.16 击杀类效果补结算（用户定：技能打死也要触发）。
# 凤凰涅槃、双生守门人复活、亡魂反击、哀鸣共鸣原本只挂在 _on_unit_killed 上，
# 那是**普攻致死**入口；被技能 / AOE / 持续伤害 / 反伤打死时一个都不触发
# （3v3 模拟：带凤凰的一方 37 次死亡里 9 次没复活，全是被 Boss 技能打死）。
# 这里与 _process_pending_kill_rewards 同款，每 tick 收尾扫一遍新死亡补上。
# - 凤凰、双生复活只看死者，任何致死方式都触发（含持续伤害、强制死亡）。
# - 亡魂反击、哀鸣共鸣需要凶手：按 DamageService 记下的 killer_uid 找回；
#   无来源的死亡（中毒 / 失血 / 狂暴期衰减 / 凤凰复活体到时强制死亡）不触发这两项。
# - 普攻致死已在 _on_unit_killed 里即时结算并落 kill_effects_done，这里跳过，不会重复。
# - 控制套「击杀刷新冷却」、寄生分身、冥界执行者击杀回血仍只认普攻最后一击，不在这里补。
static func _process_pending_kill_effects(state: Dictionary) -> void:
	var fighters: Array = state.get("player", []) + state.get("enemy", [])
	var by_uid := {}
	for f in fighters:
		by_uid[str(f.get("uid", ""))] = f
	for victim in fighters:
		if bool(victim.get("alive", true)) and int(victim.get("hp", 0)) > 0:
			continue
		if bool(victim.get("kill_effects_done", false)):
			continue
		victim["kill_effects_done"] = true
		var victim_team: Array = state.get("enemy", []) if str(victim.get("team", "")) == "enemy" else state.get("player", [])
		BattleSimTreasures._queue_twin_revive(victim, state)
		BattleSimTreasures._queue_phoenix_revive(victim, state)
		var killer_uid := str(victim.get("killer_uid", ""))
		if killer_uid.is_empty() or killer_uid == str(victim.get("uid", "")) or not by_uid.has(killer_uid):
			continue
		var killer: Dictionary = by_uid[killer_uid]
		var prev_source := DamageService.current_stat_source_uid()
		DamageService.begin_stat_context(state, victim)
		BattleSimTreasures._apply_soul_counter_treasure(killer, victim)
		DamageService.begin_stat_context(state, killer)
		BattleSimTreasures._apply_kill_treasures(killer, victim, victim_team)
		DamageService.set_stat_source_uid(prev_source)


# 11.18 四星死侍（death_heal_pct）：死侍不是替死、而是自己先阵亡时，己方全体存活单位
# 回复各自最大生命的 death_heal_pct。每只死侍每场只触发一次（凤凰复活后再死不重复）。
# 每 tick 收尾扫一遍，任何致死方式都算；替死走 DamageService._try_sacrifice_revive，
# 会打上 sacrificed 标记，这里跳过。
static func _process_death_servant_fall(state: Dictionary) -> void:
	for side in ["player", "enemy"]:
		var team_units: Array = state.get(side, [])
		for f in team_units:
			if bool(f.get("alive", true)) and int(f.get("hp", 0)) > 0:
				continue
			if bool(f.get("death_heal_done", false)):
				continue
			var d: Dictionary = f.get("def", {})
			if str(d.get("skill_id", "")) != "left_neighbor_sacrifice":
				continue
			f["death_heal_done"] = true
			var heal_pct := float(d.get("death_heal_pct", 0.0))
			if heal_pct <= 0.0 or bool(f.get("sacrificed", false)):
				continue
			DamageService.begin_stat_context(state, f)
			for a in team_units:
				if a != f and bool(a.get("alive", false)):
					_heal_unit(a, maxi(1, int(round(float(a.get("max_hp", 1)) * heal_pct))))
			DamageService.clear_stat_context()


# 击杀金补结算：普通攻击打死目标时 _handle_attack_kill 会即时结算，但技能 / AOE /
# 反伤等其他致死路径不走那条线，过去这些击杀一分钱都不产生（阵容里 AOE 越多收入越低）。
# 这里在每个 tick 收尾扫一遍新死亡、按 DamageService 记下的 killer_uid 找回击杀者补上。
# 与 _process_race_death_traits 同款清扫模式。
# 无来源的死亡（中毒/失血/衰减：_tick_statuses 会清空来源上下文）仍不结算——
# 找不到归属者，见 docs/金币系统.md 的「既存限制」。
static func _process_pending_kill_rewards(state: Dictionary) -> void:
	var fighters: Array = state.get("player", []) + state.get("enemy", [])
	var by_uid := {}
	for f in fighters:
		by_uid[str(f.get("uid", ""))] = f
	for f in fighters:
		if bool(f.get("alive", true)) and int(f.get("hp", 0)) > 0:
			continue
		if bool(f.get("kill_reward_paid", false)):
			continue
		var killer_uid := str(f.get("killer_uid", ""))
		if killer_uid.is_empty() or not by_uid.has(killer_uid):
			continue
		var killer: Dictionary = by_uid[killer_uid]
		if str(killer.get("uid", "")) == str(f.get("uid", "")):
			continue
		_add_kill_reward(state, killer, f, str(f.get("team", "")) == "enemy")


static func _credit_slot(state: Dictionary, slot: int, amount: int) -> void:
	if slot < 0 or amount <= 0:
		return
	var by_slot: Dictionary = state.get("kill_gold_by_slot", {})
	by_slot[slot] = int(by_slot.get(slot, 0)) + amount
	state.kill_gold_by_slot = by_slot


# 跨路击杀时被入侵那条路的主人（清空自己路的棋子可以去支援别路，见 _can_target）。
# 没有跨路、或拿不到映射时返回 -1。lane 是出生时定死的归属路，棋子跑位不会影响判定。
static func _lane_owner_slot_for_kill(state: Dictionary, killer: Dictionary, victim: Dictionary, player_killed_enemy: bool) -> int:
	var killer_lane := int(killer.get("lane", -1))
	var victim_lane := int(victim.get("lane", -1))
	if killer_lane < 0 or victim_lane < 0 or killer_lane == victim_lane:
		return -1
	var lane_map: Array = state.get("ally_slots", []) if player_killed_enemy else state.get("rival_slots", [])
	if victim_lane >= lane_map.size():
		return -1
	return int(lane_map[victim_lane])


static func _add_kill_reward(state: Dictionary, killer: Dictionary, victim: Dictionary, player_killed_enemy: bool) -> void:
	# 标记本次死亡已结算，_process_pending_kill_rewards 的补结算清扫据此跳过。
	# 复活时会被清掉，所以复活后再被打死仍会再次结算（与既有行为一致）。
	victim["kill_reward_paid"] = true
	var reward := _kill_reward_for_victim(victim, state)
	var rec := {"killer": str(killer.get("id", "")), "victim": str(victim.get("id", "")), "reward": reward}
	var owner_slot := int(killer.get("owner_slot", -1))
	# 跨路击杀：赏金对半分，一半给击杀者、一半给路线主（奇数时余数归击杀者）。
	# 回合奖励/胜利金按队伍发放，不在这里参与分配。
	var lane_owner_slot := _lane_owner_slot_for_kill(state, killer, victim, player_killed_enemy)
	if owner_slot >= 0 and lane_owner_slot >= 0 and lane_owner_slot != owner_slot:
		var lane_share := reward / 2
		_credit_slot(state, owner_slot, reward - lane_share)
		_credit_slot(state, lane_owner_slot, lane_share)
	else:
		_credit_slot(state, owner_slot, reward)
	state.log.append(TranslationServer.translate("log_kill") % [str(killer.get("name", killer.get("id", "?"))), str(victim.get("name", victim.get("id", "?"))), reward])
	if player_killed_enemy:
		state.player_kill_gold = int(state.get("player_kill_gold", 0)) + reward
		var arr: Array = state.get("player_kills", [])
		arr.append(rec)
		state.player_kills = arr
	else:
		state.enemy_kill_gold = int(state.get("enemy_kill_gold", 0)) + reward
		var arr2: Array = state.get("enemy_kills", [])
		arr2.append(rec)
		state.enemy_kills = arr2
