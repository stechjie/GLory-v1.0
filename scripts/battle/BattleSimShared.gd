class_name BattleSimShared
extends RefCounted

const BotBudget := preload("res://scripts/economy/BotEconomyBudget.gd")
const BotPlayer := preload("res://scripts/economy/BotPlayer.gd")
const ShopRoll := preload("res://scripts/economy/ShopRoll.gd")
const BattleFrenzy := preload("res://scripts/battle/BattleFrenzyService.gd")
const UnitGrowth := preload("res://scripts/units/UnitGrowth.gd")

const HARD_TIMEOUT_SEC := 180.0
const TICK_SEC := 0.1
const ARENA_W := 1000.0
const ARENA_H := 520.0
const FINAL_ARENA_H := 720.0
# The grass fighting area, shared by wall placement, simulation and rendering.
const PLAYABLE_MIN := Vector2(95.0, 68.0)
const PLAYABLE_MAX := Vector2(905.0, 452.0)
const LANE_WIDTH := (PLAYABLE_MAX.x - PLAYABLE_MIN.x) / 3.0
const CELL_SPACING := 72.0
const ATTACK_RANGE_SCALE := 72.0
# Tolerance so a unit sitting exactly on the edge of its attack range counts as
# "in range" and attacks, instead of jittering sub-pixel forever due to float
# error in distance_to (which would freeze it just outside range).
const ATTACK_RANGE_EPS := 4.0

# --- 9.28「打不到就换目标」----------------------------------------------------
# 9.27 的可达性选敌只在**重选目标那一刻**跑一次（`_select_target` / `_select_attack_target`
# 命中锁定就直接返回）。于是有一个缺口：锁定若发生在「被挡住之前」（开局双方还在走位），
# 之后友军并排压上来挡住去路，它就会一直锁着那个够不到的目标站到队友死 ——
# 用户第二次报的「棋子排队不攻击」就是这个形态。
# 这里补一条**持续无进展**的判据：连续 N tick 出在射程外、且没能比历史最好再近一点，
# 就解除锁定并记下「避开这个目标」，让下一次重选去换一个可达的。
#
# 阈值取舍：TICK_SEC = 0.1，6 tick ≈ 0.6s。取太短会在走位抖动时误判，
# 取太长则玩家能明显看出"它站那不动"。EPS 取 0.5px：满速 16.5px/tick 远超它，
# 而"贴着队友蹭"只有 0~2px/tick，属该判为停滞的量级。
const NO_PROGRESS_TICKS := 6
const NO_PROGRESS_EPS := 0.5
# 一轮（round）内最多换这么多次目标，换满就进冷却 `SWITCH_COOLDOWN_TICKS`。
# 没有上限，两个都够不到的目标会每 6 tick 互踢一次（`locked_target_uid` 来回翻，
# 表现上就是目标标记闪烁）。
#
# ★★★ 9.28 第三轮修正：上限必须是**每轮**的，不能是**整场**的。
#   上一版把它当成了整场预算 —— 换满 3 次就永久「退回旧行为」（站着等队友死）。
#   真实对局实测（work/_qa_928/diag_stuck_battle_928.gd，30 场 / 76 单位）：
#   46 个单位至少卡住 3 秒、22 个卡住 10 秒以上、最长连续 282 tick（28 秒），
#   而其中 **41/46 个的 `_switch_attempts` 正好等于 3** —— 全部死在永久放弃上。
#   现在：换满 → 进冷却 → 冷却结束**清空避让集合重新探索**，永远不会永久停止。
const MAX_SWITCH_ATTEMPTS := 3
# 一轮换满之后的冷静期（tick）。冷却期内**照常走路/推挤**，只是不再重选目标，
# 因此不会让目标标记闪烁。冷却结束就重开一轮，保证「一直在尝试」。
const SWITCH_COOLDOWN_TICKS := 30

# --- 9.25 站位与距离（近战改 B）----------------------------------------------
# 准备阶段 4×4 格子 = 模拟坐标 = 画面位置，三者一致；画面不再额外加偏移
# （BattleRenderer._make_fixed_visual_offset 已归零）。
# 旧版列距 24 / 行距 40 挤成一团，画面再拉开 64px，于是「看到的距离」和
# 「判定打不打得到的距离」不是同一个；近战 72px 的手长又是站位间距的 2~3 倍，
# 看起来就是隔空打人。
const BOARD_COL_SPACING := 56.0   # 列距（≈0.71 世界单位，棋子约 0.4 高）
const BOARD_ROW_SPACING := 44.0   # 行距（后排刚好落在画面可视范围 68~452 内）
const FRONT_ROW_GAP := 110.0      # 开场双方前排之间的距离
const ARENA_MID_Y := 260.0
# 射程：近战 = 两个身体刚好碰到；每多 1 点射程 +72px（与旧版步长相同）。
# range 4 → 248px（旧 288），range 1.5 → 68，range 2 → 104。
const MELEE_RANGE_PX := 32.0
const RANGE_STEP_PX := 72.0
# 身体半径：移动、绕行和推开共用；所有角色碰撞直径缩小一半。
# 体型大（footprint_cells>1）的仍按格数放大，不改变外观和棋盘占格。
const BODY_RADIUS_PX := 7.5
# 小怪密集方阵的间距（略大于身体直径，开打后由推开逻辑散开）。
const MONSTER_SPACING := 34.0


static func range_px_for(range_value: float) -> float:
	return MELEE_RANGE_PX + maxf(0.0, range_value - 1.0) * RANGE_STEP_PX


# 这一场对手的棋盘要不要左右镜像（规则见下面 board_cell_pos 的说明）。正式战斗
# （BattleSimulator.prepare_team_state）和离线自测（officetest/OfficeTestSim.gd）都从这里取 ——
# 10-06 那次只改了正式战斗，自测台还按镜像摆，两边对不上（officetest_online_parity 红）。
static func mirror_enemy_for(kind: String, is_final_round: bool) -> bool:
	return not (kind == "pvp" and not is_final_round)


# 4×4 格子 → 模拟坐标。row 0 = 前排（面向敌人）。
# 敌方左右镜像（云顶之弈式面对面）：对手视角的左边 = 我方屏幕的右边。
#
# 🔴 普通 PvP 不镜像（2026-10-06 用户定，调用方传 mirror_enemy=false）。房间里 A 在 1 正上方，
# 战场上也是「正上方对正下方」：对面摆在他棋盘左边的，在你画面里也在左边 —— PvE 回合「查看另一队」
# 看他打怪时在左边，到 PvP 还在左边，你左边那格正对着它。镜像的话，看到在左边、打的时候却跑到右边，
# 布局就没法照着看到的去针对。蓝队看 PvP 只上下翻、不左右翻（BattleArena._sim_to_world_pos），
# 自己摆的棋子方向也就跟摆放界面一样。
# PvE 的敌方（怪、送来的佣兵）和决赛（左右对打，面对面镜像才对）照旧镜像。
static func board_cell_pos(slot: int, team: String, center_x: float, mirror_enemy: bool = true) -> Vector2:
	var col := slot % GameConstants.BOARD_COLUMNS
	var row := floori(float(slot) / float(GameConstants.BOARD_COLUMNS))
	var dx := (float(col) - (float(GameConstants.BOARD_COLUMNS) - 1.0) * 0.5) * BOARD_COL_SPACING
	var y: float
	if team == "enemy":
		if mirror_enemy:
			dx = -dx
		y = ARENA_MID_Y - FRONT_ROW_GAP * 0.5 - float(row) * BOARD_ROW_SPACING
	else:
		y = ARENA_MID_Y + FRONT_ROW_GAP * 0.5 + float(row) * BOARD_ROW_SPACING
	return Vector2(clampf(center_x + dx, 60.0, ARENA_W - 60.0), clampf(y, 45.0, ARENA_H - 45.0))


# 佣兵填进主人棋盘的空格：后排优先，同一排中间两列优先。
const FILL_COLUMN_ORDER := [1, 2, 0, 3]

static func free_board_cells(occupied: Dictionary) -> Array[int]:
	var out: Array[int] = []
	for row in range(GameConstants.BOARD_ROWS - 1, -1, -1):
		for col in FILL_COLUMN_ORDER:
			var slot := row * GameConstants.BOARD_COLUMNS + int(col)
			if not occupied.has(slot):
				out.append(slot)
	return out


static func body_radius(f: Dictionary) -> float:
	return BODY_RADIUS_PX * float(maxi(1, int(f.get("footprint_cells", 1))))
const TEAM_LANE_CENTERS := [230.0, 500.0, 770.0]
const FINAL_LANE_CENTERS_Y := [120.0, 360.0, 600.0]

static func combat_arena_height() -> float:
	return FINAL_ARENA_H if GameState.round_index == GameState.FINAL_ROUND else ARENA_H

static func combat_y_margin() -> float:
	return 20.0 if GameState.round_index == GameState.FINAL_ROUND else 40.0

# Both sides spawn pushed back from the centre line by this much, so the opening
# reads as two armies closing rather than an instant melee. Front rows end up
# 80 + 2*PUSH apart; minus 72px melee range at ~165px/s that is a 0.75s approach.
#
# Do not raise this without also shrinking the row spacing in _place_in_lane.
# Usable y is [60, 460] and each side is 4 rows deep at 40px, so the back row
# (300 + 3*40 + PUSH) hits the clamp at PUSH = 40 -- past that, rows stack onto
# one y and units spawn inside each other. At 58 only row 3 is nudged (438 vs
# 460); at 120 rows 1/2/3 all collapse onto 460. Widening the arena does not
# help: BattleArena._sim_to_world_pos normalises sim y by SIM_H onto a fixed
# field depth, so a taller arena just scales the same layout back down.
# Trading row spacing for gap is the only lever (24px rows allow PUSH 88 -> a
# 1.12s approach).
const OPENING_DISTANCE_PUSH := 58.0


static func _opening_y(team: String, y: float) -> float:
	return y + OPENING_DISTANCE_PUSH if team == "player" else y - OPENING_DISTANCE_PUSH


static func _count_units(board: Array) -> int:
	var c := 0
	for cell in board:
		if cell != null and typeof(cell) == TYPE_DICTIONARY:
			c += 1
	return c


static func _place_in_lane(f: Dictionary, slot: int, team: String, lane: int, mirror_enemy: bool = true) -> void:
	f.pos = board_cell_pos(slot, team, float(TEAM_LANE_CENTERS[lane]), mirror_enemy)
	f["board_cell"] = slot
	f["lane"] = lane


static func _append_lane_board_fighters(out: Array, board: Array, team: String, lane: int, owner_treasures: Array = [], owner_syn: Dictionary = {}, owner_slot: int = -1, owner_pet: String = "", owner_gold: int = 0, mirror_enemy: bool = true) -> void:
	# 老虎看的是**这块棋盘主人**的出战宠物（联机 = 座位名片上的那只），不是本机的。
	var tiger_rate := PetService.tier1_growth_rate(owner_pet)
	for i in board.size():
		var cell = board[i]
		if cell == null or typeof(cell) != TYPE_DICTIONARY:
			continue
		var f := _fighter_from_cell(cell, i, team, false, tiger_rate)
		_place_in_lane(f, i, team, lane, mirror_enemy)
		f.uid = "%s_L%d_%d" % [team, lane, i]
		f["owner_treasures"] = owner_treasures
		f["owner_syn"] = owner_syn
		f["owner_slot"] = owner_slot
		f["owner_pet"] = owner_pet
		f["owner_gold"] = maxi(0, owner_gold)
		out.append(f)

# Per-fighter owner context (3v3): treasures/synergies come from the unit's
# owner, not the local GameState. Helpers used by the combat code below.

static func _f_treasures(f: Dictionary) -> Array:
	# Team units carry their owner's list; 1v1 player units fall back to GameState.
	if f.has("owner_treasures"):
		return f.get("owner_treasures", [])
	if str(f.get("team", "")) == "player":
		return GameState.owned_treasures
	return []


static func _f_has_treasure(f: Dictionary, tid: String) -> bool:
	return tid in _f_treasures(f)


static func _f_pet(f: Dictionary) -> String:
	# Team units carry their owner's active pet; 1v1 player units fall back to the
	# local account profile. Enemy units in 1v1 have no owner_pet → no bonus.
	if f.has("owner_pet"):
		return str(f.get("owner_pet", ""))
	if str(f.get("team", "")) == "player":
		return PlayerProfile.get_active()
	return ""


static func _f_gold(f: Dictionary) -> int:
	if f.has("owner_gold"):
		return maxi(0, int(f.get("owner_gold", 0)))
	if str(f.get("team", "")) == "player":
		return maxi(0, GameState.gold)
	return 0


static func _f_has_set(f: Dictionary, category: String) -> bool:
	return TreasureService.has_set_in(_f_treasures(f), category)


static func _f_has_linkage(f: Dictionary, link_id: String) -> bool:
	return TreasureService.has_linkage_in(_f_treasures(f), link_id)


static func _resolve_syn(f: Dictionary, state: Dictionary) -> Dictionary:
	if f.has("owner_syn"):
		return f.get("owner_syn", {})
	if str(f.get("team", "")) == "player":
		return state.get("player_syn", {})
	return state.get("enemy_syn", {})


static func _f_syn(f: Dictionary) -> Dictionary:
	return f.get("owner_syn", {})


static func _team_syn(state: Dictionary, team: String) -> Dictionary:
	# 1v1 per-team synergy flags (player_syn / enemy_syn).
	return state.get("player_syn", {}) if team == "player" else state.get("enemy_syn", {})

# Per-owner synergy bookkeeping: each player's board (team+lane) tracks its own
# counters (dark stacks, death counts, mother counter, last-stand flag).

static func _owner_key(f: Dictionary) -> String:
	return "%s_%d" % [str(f.get("team", "")), int(f.get("lane", -1))]


static func _owner_state(state: Dictionary, key: String) -> Dictionary:
	var os: Dictionary = state.get("owner_state", {})
	if not os.has(key):
		os[key] = {"dark_enemy_deaths": 0, "dark_stacks": 0, "undead_deaths": 0, "mother_count": 0, "last_stand_used": false}
		state.owner_state = os
	return os[key]


static func _owner_syn(state: Dictionary, key: String) -> Dictionary:
	return state.get("owner_syn_by_key", {}).get(key, {})


static func _attacker_dark_stacks(attacker: Dictionary, state: Dictionary) -> int:
	if state.has("owner_syn_by_key"):
		return int(_owner_state(state, _owner_key(attacker)).get("dark_stacks", 0))
	if str(attacker.get("team", "")) == "enemy":
		return int(state.get("enemy_dark_kill_stacks", 0))
	return int(state.get("dark_kill_stacks", 0))

# Has the owner cleared the enemies in their own lane? (used by effects 1 & 4)
# 9.27 bug 文档第 5 条：判据改为共用 _lane_has_living_opponent（唯一真源），
# 不再自留一份「本路还有没有活敌」的写法。
static func _owner_lane_enemies_cleared(state: Dictionary, owner_team: String, lane: int) -> bool:
	var enemy_side: Array = state.get("enemy", []) if owner_team == "player" else state.get("player", [])
	return not _lane_has_living_opponent(enemy_side, lane)


static func _team_owner_ctx_for_slot(slot_idx: int) -> Dictionary:
	if NetworkService.team_active:
		if _team_slot_state(slot_idx) == "player":
			var snap = NetworkService.team_boards.get(slot_idx, {})
			if snap is Dictionary and not (snap as Dictionary).is_empty():
				return {"treasures": NetProtocol.extract_treasures(snap), "syn": NetProtocol.extract_syn(snap), "pet": NetProtocol.extract_pet(snap), "gold": maxi(0, int((snap as Dictionary).get("gold", 0)))}
		return _dummy_owner_ctx(slot_idx)
	if slot_idx == 0:
		return {"treasures": GameState.owned_treasures.duplicate(), "syn": SynergyService.current_player_flags(), "pet": PlayerProfile.get_active(), "gold": maxi(0, GameState.gold)}
	return _dummy_owner_ctx(slot_idx)


# 9.25：假想敌的宝藏与种族羁绊。以前这里直接返回空 —— 假想敌棋盘凑齐了
# 4 灵 / 5 暗，战斗里也一点加成都没有。现在读 BotPlayer 推演出来的结果。
static func _dummy_owner_ctx(slot_idx: int) -> Dictionary:
	if _team_slot_state(slot_idx) != "dummy":
		return {"treasures": [], "syn": {}, "pet": "", "gold": 0}
	var bot := BotPlayer.state_for(NetworkService.shared_seed, slot_idx, GameState.round_index)
	return {"treasures": (bot.get("treasures", []) as Array).duplicate(), "syn": (bot.get("syn", {}) as Dictionary).duplicate(true), "pet": "", "gold": maxi(0, int(bot.get("gold", 0)))}


static func _round_pick_index(size: int, salt: String, round_index: int = -1) -> int:
	# Deterministic per-match pick so all lanes/players agree, but new rooms vary.
	# round_index < 0 表示"当前回合"；显式传值是为了让备战期能预摇未来回合的内容
	# （见 round_enemy_model_paths）——这一步只依赖 shared_seed + 回合号，
	# 所以未来回合会出什么怪在开局那一刻就已经确定了。
	if size <= 0:
		return 0
	var rn := round_index if round_index >= 0 else GameState.round_index
	var r := RandomNumberGenerator.new()
	r.seed = hash([NetworkService.shared_seed, rn, salt])
	return r.randi_range(0, size - 1)


static func _round_monster_template(round_index: int = -1) -> Dictionary:
	var monsters: Array = DataRegistry.get_table("pve_monsters").get("monsters", [])
	if monsters.is_empty():
		return {}
	return monsters[_round_pick_index(monsters.size(), "monster", round_index)]


static func _round_boss_monster_template(boss: Dictionary, round_index: int = -1) -> Dictionary:
	if str(boss.get("id", "")) != "boss_holy_priest":
		return _round_monster_template(round_index)
	var ranged: Array = []
	for monster: Dictionary in DataRegistry.get_table("pve_monsters").get("monsters", []):
		if float(monster.get("range", 1.0)) > 1.0:
			ranged.append(monster)
	if ranged.is_empty():
		return {}
	return ranged[_round_pick_index(ranged.size(), "holy_priest_ranged_monster", round_index)]


static func _round_boss_template(round_index: int = -1) -> Dictionary:
	var bosses: Array = DataRegistry.get_table("bosses").get("bosses", [])
	if bosses.is_empty():
		return {}
	return bosses[_round_pick_index(bosses.size(), "boss", round_index)]


# 某个未来回合会出现的敌方模型路径。备战期拿它来提前加载，避免开打那一帧同步读盘。
#
# PVP / final 回合返回空：对手棋盘取决于他买了什么，开局无法预知。
# 这不影响价值 —— 大多数回合是 PVE / Boss。
static func round_enemy_model_paths(round_index: int) -> Array[String]:
	var out: Array[String] = []
	var kind := RoundService.schedule_kind_for_round(round_index)
	if kind == "pvp" or kind == "final":
		return out
	var boss := _round_boss_template(round_index) if kind == "boss" else {}
	var templates: Array[Dictionary] = [_round_boss_monster_template(boss, round_index) if kind == "boss" else _round_monster_template(round_index)]
	if kind == "boss":
		templates.append(boss)
	for t in templates:
		for key in ["model", "model_idle_animation"]:
			var p := str(t.get(key, ""))
			if not p.is_empty() and not out.has(p):
				out.append(p)
		var variants_value = t.get("model_by_element", {})
		if typeof(variants_value) == TYPE_DICTIONARY:
			for value in (variants_value as Dictionary).values():
				var variant_path := str(value)
				if not variant_path.is_empty() and not out.has(variant_path):
					out.append(variant_path)
	return out


static func _append_lane_monsters(out: Array, lane: int, count: int, template: Dictionary) -> void:
	if template.is_empty():
		return
	var growth := PveService.growth_for_completed(GameState.pve_completed)
	for n in count:
		# 已审计（勿降级）：template 来自 DataRegistry 共享表，def 随后被写入。
		var d := template.duplicate(true)
		d.hp = maxi(1, int(round(float(d.get("hp", 1)) * float(growth.hp))))
		d.atk = maxi(1, int(round(float(d.get("atk", 1)) * float(growth.atk))))
		d.def = maxi(0, int(round(float(d.get("def", 0)) * float(growth.def))))
		if d.has("mres"):
			d.mres = maxi(0, int(round(float(d.mres) * float(growth.def))))
		var f := _fighter_from_def(d, 2 + n, "enemy", n, count)
		# 密集方阵：每排 4 只，间距略大于身体直径，开打后由推开逻辑散开。
		var lane_x: float = TEAM_LANE_CENTERS[lane] + (float(n % 4) - 1.5) * MONSTER_SPACING
		var y := ARENA_MID_Y - FRONT_ROW_GAP * 0.5 - float(n / 4) * MONSTER_SPACING
		f.pos = Vector2(clampf(lane_x, 60.0, ARENA_W - 60.0), clampf(y, 45.0, ARENA_H - 45.0))
		f.uid = "enemy_L%d_m%d" % [lane, n]
		f["lane"] = lane
		out.append(f)


# 双生守门人两只在本路中心左右各偏这么多：两只相隔 110 ≈ 两个棋子列距（BOARD_COL_SPACING），
# Boss 缩放 2.0 也不叠；相邻两路中心相距 270，±55 不会跑进隔壁路。开打后还有推开逻辑兜底。
const TWIN_LANE_OFFSET := 55.0


static func _append_lane_boss(out: Array, lane: int, template: Dictionary) -> void:
	if template.is_empty():
		return
	var growth := BossService.growth_for_completed(GameState.boss_completed)
	var boss_mul := BossService.GLOBAL_STAT_MULTIPLIER
	var d := template.duplicate(true)
	d.hp = maxi(1, int(round(float(d.get("hp", 1)) * float(growth.hp) * boss_mul)))
	d.atk = maxi(1, int(round(float(d.get("atk", 1)) * float(growth.atk) * boss_mul)))
	d.def = maxi(0, int(round(float(d.get("def", 0)) * float(growth.def) * boss_mul)))
	if d.has("mres"):
		d.mres = maxi(0, int(round(float(d.mres) * float(growth.get("mres", growth.def)) * boss_mul)))
	if d.has("skill_damage"):
		d.skill_damage = maxi(1, int(round(float(d.get("skill_damage", 0)) * float(growth.skill_damage) * boss_mul)))
	if d.has("splash_damage"):
		# This input is the first Boss round's visible damage, unlike skill_damage's base value.
		d.splash_damage = maxi(1, int(round(float(d.get("splash_damage", 0)) * float(growth.skill_damage))))
	var y := ARENA_MID_Y - FRONT_ROW_GAP * 0.5 - BOARD_ROW_SPACING
	if not bool(d.get("is_twin", false)):
		var f := _fighter_from_def(d, 12, "enemy", 0, 1)
		f.pos = Vector2(TEAM_LANE_CENTERS[lane], y)
		f.uid = "enemy_L%d_boss" % lane
		f["lane"] = lane
		out.append(f)
		return
	# 双生：两只同时登场，第二只换成 twin_second_element（渲染按元素换天空形态模型）。
	# twin_group_id / twin_member_index 是复活（BattleSimTreasures._has_living_twin_partner）
	# 和双生连线特效找同伴的唯一依据。分组带路号：只认同一路的另一只，
	# 否则 1 路那只会因为 3 路的双生还活着而一直复活。
	var group_id := "%s_L%d" % [str(d.get("id", "boss_twin")), lane]
	var second := d.duplicate(true)
	second.element = str(d.get("twin_second_element", d.get("element", "sky")))
	var twins := [d, second]
	for i in twins.size():
		var f := _fighter_from_def(twins[i], 7 if i == 0 else 17, "enemy", i, 2)
		f.pos = Vector2(TEAM_LANE_CENTERS[lane] + (float(i) * 2.0 - 1.0) * TWIN_LANE_OFFSET, y)
		f.uid = "enemy_L%d_boss%d" % [lane, i]
		f["lane"] = lane
		f["twin_group_id"] = group_id
		f["twin_member_index"] = i
		out.append(f)


static func _dummy_merc_slots(_rng: RandomNumberGenerator) -> Array:
	# Stand-in rival's "sent" mercenaries. The AI only summons mercs it can afford
	# from the gold it has earned by this round (no random spawning); it spends a
	# small share of its economy on the strongest mercs that fit the budget.
	var mercs: Array = DataRegistry.get_table("mercenaries").get("mercenaries", [])
	if mercs.is_empty():
		return []
	var sorted_mercs := mercs.duplicate()
	# C23a：同价佣兵的次级键用 id。否则谁被优先召唤取决于数据表里的行序 ——
	# 调整一次 mercenaries.json 的排列就会静默改变 AI 的召唤结果。
	sorted_mercs.sort_custom(func(a, b):
		var ca: int = int(a.get("cost", 1))
		var cb: int = int(b.get("cost", 1))
		if ca != cb:
			return ca < cb
		return str(a.get("id", "")) < str(b.get("id", ""))
	)
	var budget := int(floor(float(_dummy_total_gold(GameState.round_index)) * DUMMY_MERC_BUDGET_SHARE))
	if budget < int(sorted_mercs[0].get("cost", 1)):
		return []  # not enough gold to summon any mercenary yet
	var out: Array = []
	while out.size() < DUMMY_MAX_MERCS:
		# Send the strongest (most expensive) mercenary still affordable.
		var pick: Dictionary = {}
		for m in sorted_mercs:
			if int(m.get("cost", 1)) <= budget:
				pick = m
		if pick.is_empty():
			break
		budget -= int(pick.get("cost", 1))
		out.append({"id": str(pick.get("id", "")), "star": 1, "def": (pick as Dictionary).duplicate(true), "is_mercenary": true})
	return out


# mirror_enemy 必须和同一路棋盘那次调用一致：空格是按格子号算的，两边镜像不一致会把佣兵塞到棋子身上。
static func _append_lane_mercenaries(out: Array, merc_slots: Array, team: String, lane: int, owner_slot: int = -1, mirror_enemy: bool = true) -> void:
	# 佣兵填进这一路这一方棋盘的空格（后排优先）。空格用完（极少见：同一路
	# 棋子 + 佣兵超过 16）就叠在最后一排中间，由推开逻辑分开。
	var occupied := {}
	for existing in out:
		if str(existing.get("team", "")) == team and int(existing.get("lane", -1)) == lane and existing.has("board_cell"):
			occupied[int(existing.board_cell)] = true
	var free := free_board_cells(occupied)
	var idx := 0
	for i in merc_slots.size():
		var cell = merc_slots[i]
		if cell == null or typeof(cell) != TYPE_DICTIONARY:
			continue
		var f := _fighter_from_cell(cell, GameConstants.CELL_COUNT + i, team)
		var board_slot: int = free[idx] if idx < free.size() else (GameConstants.CELL_COUNT - 3)
		f.pos = board_cell_pos(board_slot, team, float(TEAM_LANE_CENTERS[lane]), mirror_enemy)
		f["board_cell"] = board_slot
		f.uid = "%s_L%d_merc%d" % [team, lane, i]
		f["lane"] = lane
		f["owner_treasures"] = []
		f["owner_syn"] = {}
		f["owner_slot"] = owner_slot
		out.append(f)
		idx += 1


static func _team_slot_state(slot_idx: int) -> String:
	var states: Array = NetworkService.team_slot_states if NetworkService.team_active else GameState.team_slot_states
	return str(states[slot_idx]) if slot_idx < states.size() else "empty"


static func _team_slot_is_opponent(slot_idx: int) -> bool:
	# A rival slot counts as an opponent if it holds a host-added dummy (假想敌),
	# or — only when online — a real remote player. Empty slots spawn NOTHING in
	# their lane (no monsters, boss, mercenaries, or pieces).
	var st := _team_slot_state(slot_idx)
	return st == "dummy" or (st == "player" and NetworkService.team_active)


static func _team_board_for_slot(slot_idx: int, rng: RandomNumberGenerator) -> Array:
	# Online: every client builds every board from the SAME broadcast snapshot
	# (including the local player's own) so the state is identical for everyone.
	if NetworkService.team_active:
		var st := _team_slot_state(slot_idx)
		if st == "player":
			var snap = NetworkService.team_boards.get(slot_idx, {})
			if snap is Dictionary and not (snap as Dictionary).is_empty():
				return NetProtocol.extract_board(snap)
			return []
		if st == "dummy":
			return _dummy_board_for_slot(slot_idx)
		return []
	# Offline: slot 0 = my board; only explicitly checked dummy slots spawn AI boards.
	if slot_idx == 0:
		return GameState.board_slots
	var st2 := _team_slot_state(slot_idx)
	return _dummy_board_for_slot(slot_idx) if st2 == "dummy" else []


static func _team_mercs_for_slot(slot_idx: int, rng: RandomNumberGenerator) -> Array:
	if NetworkService.team_active:
		var st := _team_slot_state(slot_idx)
		if st == "player":
			var snap = NetworkService.team_boards.get(slot_idx, {})
			if snap is Dictionary and not (snap as Dictionary).is_empty():
				return NetProtocol.extract_mercenaries(snap)
			return []
		if st == "dummy":
			return _dummy_mercs_for_slot(slot_idx)
		return []
	# Offline: slot 0 = my mercs; only explicitly checked dummy slots send AI mercs.
	if slot_idx == 0:
		return GameState.mercenary_slots
	var st2 := _team_slot_state(slot_idx)
	return _dummy_mercs_for_slot(slot_idx) if st2 == "dummy" else []


# --- AI ("假想敌") ------------------------------------------------------------
# 9.25：假想敌改由 BotPlayer 按真人规则从第 1 回合推演到当前回合（经济、商店、
# 合成、宝藏、升级石与 4 星、种族羁绊、按射程站位）。推演只依赖
# shared_seed + 座位号 + 回合号，所有客户端算出同一个结果，也不消耗
# RngService.rng（战斗随机流不受影响）。下面旧的 legacy 预算模型保留给审计工具。

static func _dummy_board_for_slot(slot_idx: int) -> Array:
	var bot := BotPlayer.state_for(NetworkService.shared_seed, slot_idx, GameState.round_index)
	var board := (bot.get("board", []) as Array).duplicate(true)
	# 10.19 教程反馈第 2 条：教程 PVP 按脚本调双方 AI 阵容。
	# 计划为空（普通对局 / 门禁直调）时原样返回。
	if GameState.tutorial_mode:
		board = TutorialMode.apply_ai_roster_board(board, slot_idx)
	return board


static func _dummy_mercs_for_slot(slot_idx: int) -> Array:
	var bot := BotPlayer.state_for(NetworkService.shared_seed, slot_idx, GameState.round_index)
	var mercs := (bot.get("mercs", []) as Array).duplicate(true)
	if GameState.tutorial_mode:
		mercs = TutorialMode.apply_ai_roster_mercs(mercs, slot_idx)
	return mercs


# --- 旧版假想敌经济（legacy_estimate_v1，已不驱动阵容）------------------------
# The dummy opponent no longer spawns random units. It follows the normal
# economy: it starts with the same gold, earns income every round (win gold +
# interest + base), then spends that budget buying units it can afford and
# leveling them up (3 copies -> a star), exactly like a real player.

const DUMMY_BOARD_BUDGET_SHARE := 0.85   # fraction of earned gold spent on the board
const DUMMY_MERC_BUDGET_SHARE := 0.15    # fraction spent on sent mercenaries
const DUMMY_MAX_MERCS := 3

static func _dummy_total_gold(round_n: int) -> int:
	return BotBudget.cumulative_earned(round_n)

static func _dummy_tier_for_round(round_n: int, rng: RandomNumberGenerator) -> int:
	# 客户端、服务端和假想敌共用同一条档位曲线。
	return ShopRoll.tier_for_roll(round_n, rng.randf(), GameState.FINAL_ROUND)


static func _dummy_star_buckets(copy_count: int) -> Dictionary:
	# 与真人/服务端账本共用 GameConstants 的 1★→2★、2★→3★份数。
	# 旧实现硬编码 3/9，实际规则已经是 2 个一星合二星、3 个二星合三星。
	var copies := maxi(0, copy_count)
	var copies_per_two := GameConstants.copies_to_upgrade(1)
	var copies_per_three := copies_per_two * GameConstants.copies_to_upgrade(2)
	var threes := copies / copies_per_three
	var remainder := copies % copies_per_three
	var twos := remainder / copies_per_two
	var ones := remainder % copies_per_two
	return {1: ones, 2: twos, 3: threes}

static func build_dummy_board(rng: RandomNumberGenerator) -> Array:
	var board: Array = []
	board.resize(GameConstants.CELL_COUNT)
	board.fill(null)
	var units: Array = DataRegistry.get_table("race_units").get("units", [])
	if units.is_empty():
		return board
	var round_n := GameState.round_index
	var budget := int(floor(float(_dummy_total_gold(round_n)) * DUMMY_BOARD_BUDGET_SHARE))
	# The AI commits to a focused comp (a handful of units it stacks and levels),
	# tier-weighted for this round, instead of buying one of everything.
	var comp_size := clampi(2 + round_n / 2, 3, GameConstants.NORMAL_UNIT_CAP)
	var favored: Array = []
	var by_id: Dictionary = {}
	var guard := 0
	while favored.size() < comp_size and guard < 200:
		guard += 1
		var tier := _dummy_tier_for_round(round_n, rng)
		var pool: Array = units.filter(func(u): return int(u.get("tier", 1)) == tier)
		if pool.is_empty():
			pool = units
		var u: Dictionary = pool[rng.randi_range(0, pool.size() - 1)]
		var id := str(u.get("id", ""))
		if by_id.has(id):
			continue
		by_id[id] = u
		favored.append(u)
	if favored.is_empty():
		return board
	var cheapest := 9999
	for u in favored:
		cheapest = mini(cheapest, int(u.get("cost", 1)))
	# Spend the budget buying copies of favored units.
	var counts: Dictionary = {}
	guard = 0
	while budget >= cheapest and guard < 600:
		guard += 1
		var u: Dictionary = favored[rng.randi_range(0, favored.size() - 1)]
		var cost := int(u.get("cost", 1))
		if cost > budget:
			continue
		budget -= cost
		var id := str(u.get("id", ""))
		counts[id] = int(counts.get(id, 0)) + 1
	# Convert copies with the canonical merge requirements.
	var placed: Array = []
	for id in counts:
		var c := int(counts[id])
		var u: Dictionary = by_id[id]
		var buckets := _dummy_star_buckets(c)
		for _i in int(buckets[3]):
			placed.append({"u": u, "star": 3})
		for _i in int(buckets[2]):
			placed.append({"u": u, "star": 2})
		for _i in int(buckets[1]):
			placed.append({"u": u, "star": 1})
	# 超过上限时保留最强的。C23a：同星级的次级键用单位 id ——
	# 这个排序决定"超员时谁被丢掉"，平手时顺序不定就是阵容不定。
	placed.sort_custom(func(a, b):
		var sa: int = int(a.star)
		var sb: int = int(b.star)
		if sa != sb:
			return sa > sb
		var ua: Dictionary = a.u
		var ub: Dictionary = b.u
		return str(ua.get("id", "")) < str(ub.get("id", ""))
	)
	# Place onto random board cells, capped at the normal unit limit.
	var slots: Array = []
	for i in GameConstants.CELL_COUNT:
		slots.append(i)
	for i in range(slots.size() - 1, 0, -1):
		var j := rng.randi_range(0, i)
		var tmp = slots[i]
		slots[i] = slots[j]
		slots[j] = tmp
	var place_count := mini(GameConstants.NORMAL_UNIT_CAP, placed.size())
	for k in place_count:
		var slot := int(slots[k])
		var p: Dictionary = placed[k]
		var u: Dictionary = p.u
		board[slot] = {"def": u.duplicate(true), "star": int(p.star), "is_mercenary": false, "id": str(u.get("id", ""))}
	return board


static func _is_duplicate_unique_cell(cell: Dictionary, unique_ids: Dictionary) -> bool:
	var d: Dictionary = cell.get("def", {})
	if not bool(d.get("unique_on_board", false)):
		return false
	var id := str(cell.get("id", d.get("id", "")))
	if id.is_empty():
		return false
	var limit := maxi(1, int(d.get("board_limit", 1)))
	var used := int(unique_ids.get(id, 0))
	if used >= limit:
		return true
	unique_ids[id] = used + 1
	return false

static func _init_unit_stats(state: Dictionary) -> void:
	state.unit_stats = {}
	for side in ["player", "enemy"]:
		var units: Array = state.get(side, [])
		for f in units:
			if typeof(f) == TYPE_DICTIONARY:
				_register_unit_stat(state, f)


static func _register_unit_stat(state: Dictionary, f: Dictionary) -> void:
	var uid := str(f.get("uid", ""))
	if uid.is_empty():
		return
	var d: Dictionary = f.get("def", {})
	state.unit_stats[uid] = {
		"id": str(f.get("id", d.get("id", ""))),
		"star": int(f.get("star", 1)),
		"name": str(f.get("name", d.get("name", f.get("id", "?")))),
		"name_en": str(f.get("name_en", _english_name_from_def(d))),
		"position": _stat_position_label(f),
		"group": _stat_group(f),
		"team": str(f.get("team", "")),
		"owner_slot": int(f.get("owner_slot", -1)),
		"lane": int(f.get("lane", -1)),
		"slot": int(f.get("slot", -1)),
		"is_mercenary": bool(f.get("is_mercenary", false)),
		"damage_dealt": 0,
		"damage_taken": 0,
		"healing_done": 0,
		"debuffs": {},
		"buffs": {},
	}


static func _stat_group(f: Dictionary) -> String:
	var d: Dictionary = f.get("def", {})
	if bool(d.get("is_boss", false)) or str(f.get("id", "")).begins_with("boss_") or d.has("series"):
		return "boss"
	return "player" if str(f.get("team", "")) == "player" else "enemy"


static func _stat_position_label(f: Dictionary) -> String:
	var slot := int(f.get("slot", -1))
	var team_prefix := TranslationServer.translate("name_side_ally") if str(f.get("team", "")) == "player" else TranslationServer.translate("name_side_enemy")
	if bool(f.get("is_mercenary", false)):
		return TranslationServer.translate("name_merc") % [team_prefix, maxi(1, slot - 24)]
	if _stat_group(f) == "boss":
		return "Boss%d" % maxi(1, slot + 1)
	if slot >= 0 and slot < GameConstants.CELL_COUNT:
		return TranslationServer.translate("name_board_slot") % (slot + 1)
	return TranslationServer.translate("name_side_unit") % [team_prefix, maxi(1, slot + 1)]


# tiger_rate：这枚棋子主人的老虎成长率（见 UnitGrowth；不是老虎就是 0）。
static func _fighter_from_cell(cell: Dictionary, slot: int, team: String, mirror_enemy_slot: bool = false, tiger_rate: float = 0.0) -> Dictionary:
	# 已审计（勿降级）：cell 来自 GameState.board_slots，def 随后被写入
	# （hp/atk/def 等），浅拷会把改动泄漏回玩家棋盘数据。开战时才跑，代价可接受。
	var d: Dictionary = cell.def.duplicate(true)
	if not bool(cell.get("is_mercenary", false)):
		# 种族关系 × 棋子自己的成长（人王活过的场数、老虎层数）。成长和摆放界面详情读的是
		# 同一个函数（UnitGrowth.stat_multiplier），看到的数就是这里乘上去的数。
		var multiplier := RaceRelationService.stat_multiplier_for_cell(cell) * UnitGrowth.stat_multiplier(cell, tiger_rate)
		# **整份换过去**，不是只抄 hp/atk/def 三个字段。
		# apply_star_stats 的返回值里除了缩放后的属性，还摊平了四星的 `star4` 技能
		# 覆写（heal_pct / stun_sec / ally_def_pct / double_element_chance ...）。
		# 战斗代码一律读 fighter.def，所以只抄三个字段就等于：四星的属性生效、
		# 技能数值全部停留在三星，而且原始的 `star4` 子对象还挂在 def 上 ——
		# 那正是 apply_star_stats 特意 erase 掉的第二份数值真相。
		d = UnitFactory.apply_star_stats(d, int(cell.get("star", 1)))
		d.hp = maxi(1, int(round(float(d.hp) * multiplier)))
		d.atk = maxi(1, int(round(float(d.atk) * multiplier)))
		d.def = maxi(0, int(round(float(d.def) * multiplier)))
		if d.has("mres"):
			d.mres = maxi(0, int(round(float(d.mres) * multiplier)))
		UnitGrowth.apply_king_attack_speed_to_def(d, cell)
	var f := _fighter_from_def(d, slot, team, slot, GameConstants.CELL_COUNT, int(cell.get("star", 1)), bool(cell.get("is_mercenary", false)), false, mirror_enemy_slot)
	# 战后要按「哪一枚棋子」认人王死活（_king_outcomes）。fighter.uid 是战斗内编号，会被改写，
	# 所以另记一份棋子 uid 和它出场时的阵营。
	f["piece_uid"] = str(cell.get("uid", ""))
	f["piece_team"] = team
	# 10.08c 第 1 条：把人王的**持久成长层数**（UnitGrowth.KING_STACKS）带上战场。
	# 这个数记在摆放格子上（「活过几场」），战斗里的 fighter 本来没有它 ——
	# 结算面板以前只能读 `skill_stacks`，那是战斗内的技能计数（赤舞者、破甲者
	# 都会涨），于是「（N层）」会错贴到非人王身上、真正的人王反而读不到。
	# 非人王取下取整落脚为 0（UnitGrowth.king_stacks 自带 is_king 判定），无害。
	f[UnitGrowth.KING_STACKS] = UnitGrowth.king_stacks(cell)
	return f


# 11.16 用户定：棋子、佣兵、法阵友军进战斗时，主动技能先走满一次冷却才放第一发
# （冷却 12 秒就是第 12 秒才开），不再开场即放；opening_cd 也不再生效。
# 这张表就是「主动技能」名单：血条下的黄色冷却条也只给表里的技能画。
# 值是缺省冷却，必须与 BattleSimulator._tick_skills 各分支的
# `d.get("skill_cd", X)` 里的 X **逐字一致**（shell_guard 固定 6 秒、不读 skill_cd）。
# 不在表里的：被动技能、每秒轮询的伪被动（末日守卫 shared_hp_link、炎阳王者
# king_aura）、Boss 技能 —— 它们照旧开场即可生效。
const ACTIVE_SKILL_DEFAULT_CD := {
	"random_ally_buff": 5.0,
	"frost_status": 6.0,
	"aoe_silence": 10.0,
	"lowest_ally_heal": 4.0,
	"nearest_ally_bless": 6.0,
	"nearby_ally_heal_buff": 7.0,
	"random_attribute_bolt": 2.5,
	"judgement_strike": 2.0,
	"random_ally_damage_reduction": 6.0,
	"global_divine_blast": 8.0,
	"silence_bolt": 4.0,
	"fear": 6.0,
	"stun": 5.0,
	"black_hole": 8.0,
	"blink_low_def_backline": 5.0,
	"front_cone_stun": 5.0,
	"shell_guard": 6.0,
	"bubble_dream": 6.0,
	"holy_song": 10.0,
	"twin_strike": 10.0,
	"arrow_rain": 6.0,
	"steel_order": 8.0,
	"time_slow": 8.0,
	"gold_charge": 7.0,
	"burn_claw": 5.0,
	"soul_chain": 9.0,
	"devour_bite": 12.0,
	"hell_burst": 9.0,
	"eternal_night": 12.0,
}


static func has_active_cooldown_skill(fighter: Dictionary) -> bool:
	var d: Dictionary = fighter.get("def", {})
	var id := str(fighter.get("id", d.get("id", "")))
	if bool(d.get("is_boss", false)) or id.begins_with("boss_"):
		return false
	# 11.18 用户定：偷袭者（recast_on_target_death）没有冷却，开场直接突袭，
	# 不走「先走满一次冷却」，也不画冷却条。
	if bool(d.get("recast_on_target_death", false)):
		return false
	return ACTIVE_SKILL_DEFAULT_CD.has(str(d.get("skill_id", "")))


# 开场第一发要等的秒数（未计宝藏「时间压缩」，那个在 _apply_opening_treasures 里再 ×0.75）。
static func opening_skill_cooldown(fighter: Dictionary) -> float:
	if not has_active_cooldown_skill(fighter):
		return 0.0
	var d: Dictionary = fighter.get("def", {})
	var sid := str(d.get("skill_id", ""))
	# 11.24 用户定：数据里写了 first_cast_sec 的，开场等这么久就放第一发，之后才按 skill_cd 走
	# （目前是几只佣兵：冷却 8~10 秒但第 3~6 秒就要出手）。没写的照旧等满一次冷却。
	if d.has("first_cast_sec"):
		return maxf(0.0, float(d.get("first_cast_sec", 0.0)))
	var default_cd := float(ACTIVE_SKILL_DEFAULT_CD[sid])
	if sid == "shell_guard":
		return default_cd
	return float(d.get("skill_cd", default_cd))


static func _fighter_from_def(d: Dictionary, slot: int, team: String, order: int, total: int, star: int = 1, is_mercenary: bool = false, is_formation_ally: bool = false, mirror_enemy_slot: bool = false) -> Dictionary:
	var pos := _slot_to_pos(slot, team, order, total, mirror_enemy_slot)
	var hp := int(d.get("hp", 1))
	return {"uid": "%s_%s_%d" % [team, str(d.get("id", "unit")), order], "id": str(d.get("id", "unit")), "name": str(d.get("name", d.get("id", "unit"))), "name_en": str(d.get("name_en", _english_name_from_def(d))), "team": team, "slot": slot, "def": d, "star": star, "is_mercenary": is_mercenary or bool(d.get("is_mercenary", false)), "is_formation_ally": is_formation_ally, "footprint_cells": maxi(1, int(d.get("footprint_cells", 1))), "hp": hp, "max_hp": hp, "atk": int(d.get("atk", 1)), "defense": int(d.get("def", d.get("defense", 0))), "mres": int(d.get("mres", d.get("def", d.get("defense", 0)))), "attack_speed": float(d.get("attack_speed", 1.0)), "range_px": range_px_for(float(d.get("range", 1))), "move_speed_px": float(d.get("move_speed", 3.0)) * 55.0, "pos": pos, "next_attack": 0.0, "alive": true, "shield": 0, "attack_count": 0, "skill_ready": 0.0, "skill_stacks": 0, "linked_target_uid": "", "statuses": {}, "dodge": float(d.get("dodge", 0.0)), "revives_left": int(d.get("revives_per_twin", 0)), "treasure_cd": {}}


static func _english_name_from_def(d: Dictionary) -> String:
	var id := str(d.get("id", ""))
	for prefix in ["pve_", "boss_", "merc_"]:
		if id.begins_with(prefix):
			id = id.substr(prefix.length())
	for element in ["land_", "sky_", "water_", "fire_", "ren_"]:
		if id.begins_with(element):
			id = id.substr(element.length())
	var words := id.split("_", false)
	for i in words.size():
		var w := str(words[i])
		words[i] = w.substr(0, 1).to_upper() + w.substr(1)
	return " ".join(words) if not words.is_empty() else str(d.get("name", d.get("id", "Unit")))


static func _slot_to_pos(slot: int, team: String, order: int, total: int, mirror_enemy_slot: bool = false) -> Vector2:
	# 1v1 / 教学：与 3v3 同一套 4×4 几何，居中摆放。
	# 敌方有真实棋盘（mirror_enemy_slot）→ 按它的格子镜像摆；
	# 没有棋盘的敌人（怪、教学假人）→ 按出场顺序排成方阵。
	if team == "enemy" and not mirror_enemy_slot:
		var cells := maxi(1, total)
		return board_cell_pos(order % cells, team, ARENA_W * 0.5)
	return board_cell_pos(slot, team, ARENA_W * 0.5)


static func _mercenary_slot_to_pos(index: int, team: String, mirror_enemy_slot: bool = false) -> Vector2:
	# 1v1：佣兵从后排往前按空格顺序摆（与 3v3 同一几何）；和棋子重叠时由推开逻辑分开。
	var fill := free_board_cells({})
	return board_cell_pos(fill[index % fill.size()], team, ARENA_W * 0.5, mirror_enemy_slot or team == "enemy")



static func _effective_attack_distance(attacker: Dictionary, target: Dictionary) -> float:
	var attacker_extra := float(maxi(0, int(attacker.get("footprint_cells", 1)) - 1)) * CELL_SPACING * 0.5
	var target_extra := float(maxi(0, int(target.get("footprint_cells", 1)) - 1)) * CELL_SPACING * 0.5
	return float(attacker.get("range_px", ATTACK_RANGE_SCALE)) + attacker_extra + target_extra

static func _select_target(f: Dictionary, opponents: Array, bodies: Array = []) -> Dictionary:
	# 嘲讽永远优先，但不覆盖锁定：嘲讽结束后回去打原来的目标（若还有效）。
	var taunter := _nearest_taunter(f, opponents)
	if not taunter.is_empty():
		return taunter
	# 9.24 目标锁定：原先每 0.1 秒都重新选「最近的敌人」，大家一移动最近的就换人，
	# 距离相近时还会来回抖（玩家反馈「打着打着突然换目标」）。现在锁定当前目标，
	# 只有它死了 / 按分路规则打不到了 / 被转到我方（不在 opponents 里）才重选。
	var locked := _locked_target(f, opponents)
	if not locked.is_empty():
		return locked
	var picked := _pick_new_target(f, opponents, bodies)
	f.locked_target_uid = str(picked.get("uid", ""))
	return picked


# Built for one attack pass only, never shared between rooms or simulation
# slices. References stay live: deaths, HP changes and taunt movement must be
# checked at selection time. Skills (which can convert/summon) use the uncached
# selector; each later attack pass rebuilds from its current opponent array.
static func _attack_target_index(opponents: Array) -> Dictionary:
	var by_uid := {}
	var taunters: Array = []
	for opponent: Dictionary in opponents:
		var uid := str(opponent.get("uid", ""))
		if not by_uid.has(uid):
			by_uid[uid] = opponent
		if bool(opponent.get("taunt_active", false)):
			taunters.append(opponent)
	return {"by_uid": by_uid, "taunters": taunters}


static func _select_attack_target(f: Dictionary, opponents: Array, index: Dictionary, bodies: Array = []) -> Dictionary:
	var taunter := _nearest_taunter_in(f, index.taunters, opponents)
	if not taunter.is_empty():
		return taunter
	var uid := str(f.get("locked_target_uid", ""))
	var locked: Dictionary = index.by_uid.get(uid, {}) if not uid.is_empty() else {}
	if not locked.is_empty() and bool(locked.get("alive", false)) and int(locked.get("hp", 0)) > 0 and _can_target(f, locked, opponents) and not _is_phoenix_revived(locked):
		return locked
	var picked := _pick_new_target(f, opponents, bodies, true)
	f.locked_target_uid = str(picked.get("uid", ""))
	return picked


# 10.18（用户定）：凤凰涅槃的复活体 3 秒无敌、到点强制真死 —— 普攻不再去打它，改找下一个目标。
# 只作用于**普攻**选目标（_select_attack_target）；技能选目标（_select_target）不变。
# 一路上只剩复活体时普攻就没有目标（站着等它真死），不会因此越过分路规则去打别路。
static func _is_phoenix_revived(o: Dictionary) -> bool:
	return bool(o.get("phoenix_used", false)) and bool(o.get("alive", false))


static func _locked_target(f: Dictionary, opponents: Array) -> Dictionary:
	var uid := str(f.get("locked_target_uid", ""))
	if uid.is_empty():
		return {}
	for o in opponents:
		if str(o.get("uid", "")) != uid:
			continue
		if bool(o.get("alive", false)) and int(o.get("hp", 0)) > 0 and _can_target(f, o, opponents):
			return o
		break
	return {}


static func _pick_new_target(f: Dictionary, opponents: Array, bodies: Array = [], skip_phoenix := false) -> Dictionary:
	# 冥界执行者（death_hunt）重选时优先打血量比例最低的敌人。
	# （9.24：4 攻击套装已改为斩杀，不再改选敌。）
	# 必须在组队分支之前判定：线上 3v3 与离线自测全走组队分支，判定写在它后面就永远轮不到。
	var prefer_low_hp := str(f.get("def", {}).get("skill_id", "")) == "death_hunt"
	if GameState.team_mode:
		return _team_select_target(f, opponents, prefer_low_hp, bodies, skip_phoenix)
	var pool := opponents
	if skip_phoenix:
		pool = []
		for o in opponents:
			if not _is_phoenix_revived(o):
				pool.append(o)
	if prefer_low_hp:
		var low := _lowest_targetable_hp_ratio(f, pool)
		if not low.is_empty():
			return low
	return _nearest(f, pool)


static func _team_select_target(f: Dictionary, opponents: Array, prefer_low_hp: bool = false, bodies: Array = [], skip_phoenix := false) -> Dictionary:
	# Fight your own lane first; when it is clear, help the LEFT lane (lower
	# index) before the RIGHT lane. Within a lane: nearest, or lowest HP ratio.
	var my_lane := int(f.get("lane", 0))
	var lane_order: Array = [my_lane]
	for l in range(my_lane - 1, -1, -1):
		lane_order.append(l)
	for l in range(my_lane + 1, 3):
		lane_order.append(l)
	# 有凤凰复活体被跳过、导致某一路的候选被清空时，不退到最后那个「全场最近」——
	# 复活体还活着，按分路规则本来就不该越路，只能站着等它真死。
	var phoenix_blocked := false
	for lane in lane_order:
		var pool: Array = []
		for o in opponents:
			if not bool(o.get("alive", false)) or int(o.get("lane", -1)) != lane or not _can_target(f, o, opponents):
				continue
			if skip_phoenix and _is_phoenix_revived(o):
				phoenix_blocked = true
				continue
			pool.append(o)
		if pool.is_empty():
			continue
		# 9.28「打不到就换」：上一次被判为够不到的目标先从候选里剔掉，否则重选会
		# 立刻把它选回来、换目标等于没换。★ 剔完一个不剩就**保持原样** ——
		# 不能让避让把本路的候选池清空（那会退化成 `_nearest`，绕开分路规则）。
		# ★ 是一个**集合**不是单个 uid：只有一个槽位时，第二个够不到的目标会把
		#   第一个覆盖掉，于是两个之间来回踢（真实对局实测过，见常量注释）。
		var avoided: Array = f.get("avoid_target_uids", [])
		if not avoided.is_empty() and pool.size() > 1:
			var without_avoided: Array = []
			for o in pool:
				if not avoided.has(str(o.get("uid", ""))):
					without_avoided.append(o)
			if not without_avoided.is_empty():
				pool = without_avoided
		var chosen := _score_target(f, pool, prefer_low_hp)
		if chosen.is_empty():
			continue
		# 9.27 毒灵（bug 文档第 4 条）：**只对「会被友军挡住去路」的单位**启用可达性避让。
		# 旧口径给出的目标没被挡住 → 原样返回，这类单位的选敌行为与改动前逐字节一致
		# （集火效率不受影响，也不覆盖 death_hunt 的 prefer_low_hp 特化）。
		if bodies.is_empty() or not _ally_blocks(f, chosen, bodies):
			return chosen
		# 被挡住了：把「沿 f→候选 方向被友军挡住」的候选先剔掉，再在**剩余可达候选**里
		# 按原打分（距离 / 低血比例）重挑。全被挡住时退回旧目标，交给移动层绕行 —— 与
		# 「不写第二套几何、不改位移钳制」的既有约定一致。
		var clear_pool: Array = []
		for o in pool:
			if not _ally_blocks(f, o, bodies):
				clear_pool.append(o)
		if clear_pool.is_empty():
			return chosen
		var rerouted := _score_target(f, clear_pool, prefer_low_hp)
		return rerouted if not rerouted.is_empty() else chosen
	if phoenix_blocked:
		return {}
	return _nearest(f, opponents)


# 在给定候选池里按既有口径打分：死亡猎手打血量比例最低，其余打最近。
# 抽出来只为让「可达性预筛前后」共用同一份打分，不改变打分本身。
static func _score_target(f: Dictionary, pool: Array, prefer_low_hp: bool) -> Dictionary:
	var best: Dictionary = {}
	var best_score := INF
	for o in pool:
		var score: float
		if prefer_low_hp:
			score = float(o.hp) / float(maxi(1, int(o.max_hp)))
		else:
			score = float(f.pos.distance_squared_to(o.pos))
		if score < best_score:
			best_score = score
			best = o
	return best


# 「沿 f→target 这条直线，f 与 target 之间有没有**友军**挡着」。
# 复用 _first_contact（与 _move_without_pushing 同一套圆-射线扫掠几何），
# 因此最远扫描距离取到 target 之前一点为止 —— 站在 target 背后的友军不算挡住。
static func _ally_blocks(f: Dictionary, target: Dictionary, bodies: Array) -> bool:
	var team := str(f.get("team", ""))
	var target_uid := str(target.get("uid", ""))
	var allies: Array = []
	for b: Dictionary in bodies:
		if is_same(b, f) or str(b.get("uid", "")) == target_uid:
			continue
		if str(b.get("team", "")) != team:
			continue
		if not bool(b.get("alive", false)) or int(b.get("hp", 0)) <= 0:
			continue
		allies.append(b)
	if allies.is_empty():
		return false
	var delta: Vector2 = Vector2(target.pos) - Vector2(f.pos)
	var reach := delta.length()
	if reach <= body_radius(f) + body_radius(target):
		return false
	var hit := _first_contact(Vector2(f.pos), body_radius(f), delta / reach, reach, f, allies)
	var uid := str(hit.get("uid", ""))
	# contact >= reach ⇒ 那个友军整只在 target 身后，不构成阻挡。
	return not uid.is_empty() and float(hit.get("contact", INF)) < reach


# --- 9.28「打不到就换目标」的两个纯判据 ---------------------------------------
#
# 两个都抽成 static 纯函数，让探针能**直接驱动判定本身** ——
# 不必在探针里复刻一份（复刻的那份会随生产漂移；本仓已栽过：探针写的几何
# 和生产的几何不是同一个，于是判据全绿而功能没通）。
# 参见 work/_qa_928/probe_stuck_target_928.gd 与 docs/9.28打不到就换目标修复记录.md。


# 朝当前目标「有没有在推进」。返回 {"uid","best","ticks"}，调用方写回单位字段。
#   目标变了        → 重新起步（best = 本 tick 距离，ticks = 0）
#   明显更近了      → 归零
#   其余（没动 / 只挪了一点点）→ ticks + 1
#
# 用「历史最好距离」当基准，而不是「上一 tick 距离」：贴着队友侧滑时会一 tick 近、
# 一 tick 远地抖，拿上一 tick 比会把停滞误判成推进 —— 缺口就永远触发不了。
static func no_progress_step(prev_uid: String, cur_uid: String, best_dist: float,
		cur_dist: float, prev_ticks: int, eps: float = NO_PROGRESS_EPS) -> Dictionary:
	if cur_uid != prev_uid:
		return {"uid": cur_uid, "best": cur_dist, "ticks": 0}
	if cur_dist < best_dist - eps:
		return {"uid": cur_uid, "best": cur_dist, "ticks": 0}
	return {"uid": cur_uid, "best": minf(best_dist, cur_dist), "ticks": prev_ticks + 1}


# 「避让集合的存续过滤」。避让**不能是永久的** —— 否则被避开的那个目标即使重新
# 可达（挡路的友军死了 / 让开了）也会被一直忽略。
# 逐个元素判，**留**在集合里的条件：目标还活着 **且** 现在仍然挡路。
#   目标已死          → 放回（下次重选就该能再考虑它）
#   去路已通          → 放回
# `alive_uids` / `blocked_uids` 由调用方按同一套 `_ally_blocks` 几何算好传进来，
# 这样本函数保持纯函数、探针能直调，而几何仍然只有一份实现。
static func avoid_prune(avoided: Array, alive_uids: Array, blocked_uids: Array) -> Array:
	var out: Array = []
	for entry in avoided:
		var uid := str(entry)
		if uid.is_empty():
			continue
		if not alive_uids.has(uid):
			continue
		if not blocked_uids.has(uid):
			continue
		out.append(uid)
	return out


# 圆-射线扫掠：从 position 沿 direction 走 length，返回**最先**挡路的 body。
# 与 BattleSimulator._move_without_pushing 共用同一份几何（该函数的内层扫掠已改为
# 调用本函数），这样「选敌避让」与「移动避让」永远看同一个判据，不会漂移。
# 返回 {"uid": String, "contact": float, "normal": Vector2}；没撞到则 uid 为空、
# contact = length、normal = ZERO。self_ref 用于排除施动者自己。
static func _first_contact(position: Vector2, radius: float, direction: Vector2, length: float, self_ref: Dictionary, bodies: Array) -> Dictionary:
	var travel := length
	var normal := Vector2.ZERO
	var hit_uid := ""
	for other: Dictionary in bodies:
		if is_same(other, self_ref) or not bool(other.get("alive", false)) or int(other.get("hp", 0)) <= 0:
			continue
		var offset: Vector2 = position - Vector2(other.pos)
		var minimum := radius + body_radius(other) + 0.01
		if absf(offset.x) > minimum + length or absf(offset.y) > minimum + length:
			continue
		var towards := offset.dot(direction)
		# An existing spawn/skill overlap can move out, never deeper in.
		if towards >= 0.0:
			continue
		var discriminant := towards * towards - (offset.length_squared() - minimum * minimum)
		if discriminant < 0.0:
			continue
		var contact := maxf(0.0, -towards - sqrt(discriminant))
		var uid := str(other.get("uid", ""))
		if contact > travel or (is_equal_approx(contact, travel) and not hit_uid.is_empty() and uid >= hit_uid):
			continue
		travel = contact
		normal = (offset + direction * contact).normalized()
		hit_uid = uid
	return {"uid": hit_uid, "contact": travel, "normal": normal}


static func _nearest(f: Dictionary, opponents: Array) -> Dictionary:
	var best: Dictionary = {}
	var best_dist := INF
	for o in opponents:
		if not bool(o.get("alive", false)) or not _can_target(f, o, opponents):
			continue
		var dist: float = float(f.pos.distance_squared_to(o.pos))
		if dist < best_dist:
			best_dist = dist
			best = o
	return best


static func _can_target(attacker: Dictionary, target: Dictionary, opponents: Array = []) -> bool:
	if not GameState.team_mode or str(attacker.get("team", "")) == str(target.get("team", "")):
		return true
	# 法阵友军不吃分路限制：它是第 21 回合按法阵血量召唤的守护者，不属于任何一路的
	# 棋子，技能文案写的也是「全场」。此前它被塞在 lane 1，_living_targets 走同一套
	# 判定，于是「全场」大招实测只打到 1 路的 6-8 只（全场存活 21-23），覆盖率约 1/3。
	# 只放开进攻侧：友军选谁打不受限，但敌方仍按自己那一路找目标，不会三路一起扑过来。
	if bool(attacker.get("is_formation_ally", false)):
		return true
	var lane := int(attacker.get("lane", -1))
	if lane < 0 or int(target.get("lane", -1)) == lane:
		return true
	# 9.27 bug 文档第 5 条（战场隔断越界）：这里以前是第三套「本路还有没有活敌」
	# 的写法，与 BattleArena._lane_cleared_by / _owner_lane_enemies_cleared 各写一份，
	# 于是出现「玩法门禁已放开、晶柱还立着」的窗口（现象 P1）。现在三处共用
	# _lane_has_living_opponent，对手条件在源码层就是同一个函数。
	return not _lane_has_living_opponent(opponents, lane)


# 「opponent_side 在这条 lane 上是否还有活人」—— **唯一真源**。
# 玩法门禁（本文件 _can_target）、晶柱释放（BattleArena._lane_cleared_by）、
# 宝物效果 1/4（本文件 _owner_lane_enemies_cleared）必须共用这一条，不许各写一份。
static func _lane_has_living_opponent(opponent_side: Array, lane: int) -> bool:
	for o in opponent_side:
		if bool(o.get("alive", false)) and int(o.get("lane", -1)) == lane:
			return true
	return false


# 「这条 lane 上曾经有单位（死活都算）」—— 用来把「开场还没进场」与
# 「打完了双方都空」区分开，是 B 层（现象 P2）的判据。
# 死亡单位不会被从 state.player / state.enemy 里移除（全仓没有删除点，只有血链
# 策反会 erase + append 到另一队），所以「存在 lane 匹配的条目」就等价于
# 「这条路过过单位」，既不需要新增记忆位、也不需要往回放 frames 里加列。
static func _lane_ever_occupied(side_a: Array, side_b: Array, lane: int) -> bool:
	for f in side_a:
		if int(f.get("lane", -1)) == lane:
			return true
	for f in side_b:
		if int(f.get("lane", -1)) == lane:
			return true
	return false


# 「team 这一方在这条 lane 上是否已无事可做」= 对手在这路已经没有活人，且这条路
# 曾经接过战（不是"开场还没进场"）。晶柱释放与「能否跨路」都读这一条。
static func _lane_cleared_by_side(state: Dictionary, team: String, lane: int) -> bool:
	var own_side: Array = state.get(team, [])
	var opposing_side: Array = state.get("enemy" if team == "player" else "player", [])
	if _lane_has_living_opponent(opposing_side, lane):
		return false
	return _lane_ever_occupied(own_side, opposing_side, lane)


# 第 boundary_index 道隔断（lane b 与 lane b+1 之间）是否已释放。
# ★ 这是**唯一**的隔断释放判据：晶柱表现（BattleArena._should_release_3v3_boundary）
# 反向调用本函数，术式技能也调用它 —— 于是「玩法能不能跨路」与「屏幕上柱子还在不在」
# 永远是同一个函数说了算，不会再出现 P1 那种「门禁开了、柱子还立着」。
static func _boundary_released(state: Dictionary, boundary_index: int) -> bool:
	if boundary_index < 0 or boundary_index > 1:
		return true
	var left := boundary_index
	var right := boundary_index + 1
	for team in ["player", "enemy"]:
		if _lane_cleared_by_side(state, team, left) or _lane_cleared_by_side(state, team, right):
			return true
	return false


# C 层：caster 实际能走到的 lane 集合 —— 自己的 lane，加上**沿途每一道隔断都已释放**
# 的邻路。瞬移 / 冲锋类技能的选目标必须落在这个集合内，否则就是"跨过一道还立着的
# 隔断"（现象 P4）。允许"清空自己路后去支援别路"（D1）仍然成立：隔断一旦释放
# （= 中间那条路已清空），外扩就是允许的。
# 非 3v3 / 无 lane 信息时返回空数组 —— 调用方据此跳过过滤，1v1 与教学不受影响。
static func _reachable_lanes_for(caster: Dictionary, state: Dictionary) -> Array:
	var my_lane := int(caster.get("lane", -1))
	if not GameState.team_mode or my_lane < 0:
		return []
	var out: Array = [my_lane]
	var l := my_lane
	while l - 1 >= 0 and _boundary_released(state, l - 1):
		out.append(l - 1)
		l -= 1
	var r := my_lane
	while r + 1 <= 2 and _boundary_released(state, r):
		out.append(r + 1)
		r += 1
	return out


# Equal lanes within the playable grass, not within the whole backdrop.
static func lane_band_x(lane: int) -> Vector2:
	if lane < 0 or lane > 2:
		return Vector2.ZERO
	return Vector2(PLAYABLE_MIN.x + lane * LANE_WIDTH, PLAYABLE_MIN.x + (lane + 1) * LANE_WIDTH)


# Keep body/visual footprint inside grass and all still-closed walls. Open walls
# expand the allowed connected region, preserving normal cross-lane assistance.
static func constrain_fighter_position(f: Dictionary, state: Dictionary, candidate: Vector2, released: Array = []) -> Vector2:
	var lane := int(f.get("lane", -1))
	if not GameState.team_mode or lane < 0 or lane > 2 or GameState.round_index == GameState.FINAL_ROUND or bool(f.get("is_formation_ally", false)):
		return candidate
	if released.is_empty():
		released = [_boundary_released(state, 0), _boundary_released(state, 1)]
	var left := lane
	var right := lane
	while left > 0 and bool(released[left - 1]):
		left -= 1
	while right < 2 and bool(released[right]):
		right += 1
	var margin := maxf(body_radius(f), BOARD_COL_SPACING * 0.5) + 3.0
	var low := Vector2(lane_band_x(left).x + margin, PLAYABLE_MIN.y + margin)
	var high := Vector2(lane_band_x(right).y - margin, PLAYABLE_MAX.y - margin)
	return candidate.clamp(low, high)


static func constrain_battle_positions(state: Dictionary) -> void:
	var released := [_boundary_released(state, 0), _boundary_released(state, 1)]
	for f: Dictionary in state.get("player", []) + state.get("enemy", []):
		if bool(f.get("alive", false)) and f.has("pos"):
			f.pos = constrain_fighter_position(f, state, f.pos, released)


# 把 x 收进指定 lane 的带。非 team_mode / lane<0 ⇒ 原样返回（不过滤）。
static func clamp_x_to_lane(x: float, lane: int) -> float:
	if not GameState.team_mode or lane < 0 or lane > 2:
		return x
	var band := lane_band_x(lane)
	return clampf(x, band.x, band.y)


# 把候选池按"可达 lane"过滤（C 层）。无 lane 信息时原样返回。
static func _opponents_in_reachable_lanes(caster: Dictionary, opponents: Array, state: Dictionary) -> Array:
	var lanes := _reachable_lanes_for(caster, state)
	if lanes.is_empty():
		return opponents
	var out: Array = []
	for o in opponents:
		if lanes.has(int(o.get("lane", -1))):
			out.append(o)
	return out


static func _teams_have_valid_target_pair(player_units: Array, enemy_units: Array) -> bool:
	for player_unit in player_units:
		for enemy_unit in enemy_units:
			if _can_target(player_unit, enemy_unit, enemy_units) or _can_target(enemy_unit, player_unit, player_units):
				return true
	return false


static func _nearest_taunter(f: Dictionary, opponents: Array) -> Dictionary:
	return _nearest_taunter_in(f, opponents, opponents)


static func _nearest_taunter_in(f: Dictionary, candidates: Array, opponents: Array) -> Dictionary:
	var best: Dictionary = {}
	var best_dist := INF
	for o: Dictionary in candidates:
		if not bool(o.get("taunt_active", false)) or not bool(o.get("alive", false)) or not _can_target(f, o, opponents):
			continue
		var dist: float = float(f.pos.distance_squared_to(o.pos))
		var radius := float(o.get("taunt_radius", 180.0))
		if radius > 0.0 and dist > radius * radius:
			continue
		if dist < best_dist:
			best_dist = dist
			best = o
	return best


static func _alive(fighters: Array) -> Array:
	var out: Array = []
	for f in fighters:
		if bool(f.get("alive", false)) and int(f.get("hp", 0)) > 0:
			out.append(f)
	return out


# 人王这一场的结局，按「主人座位 + 棋子 uid」给：Main 据此让活下来的长一层、阵亡的移出棋盘。
#
# 以前给的是存活者的格子号（player_survivor_slots）：三路同一个格子号分不清是谁的，而且只有
# "player" 一侧，蓝队要靠换边。座位号和 uid 都是绝对的，两队拿同一份就行。
# 同一枚棋子可能有好几个 fighter：凤凰复活体（同阵营，算它活下来了）、被寄生复制到对面的那份
# （阵营变了，不算）。所以只认出场阵营里的，任何一个活着就算活。
static func _king_outcomes(fighters: Array) -> Array:
	var alive_by_key := {}
	var keys: Array = []
	for raw in fighters:
		if typeof(raw) != TYPE_DICTIONARY:
			continue
		var f: Dictionary = raw
		if bool(f.get("is_mercenary", false)) or str((f.get("def", {}) as Dictionary).get("skill_id", "")) != UnitGrowth.KING_SKILL:
			continue
		var uid := str(f.get("piece_uid", ""))
		if uid.is_empty() or str(f.get("team", "")) != str(f.get("piece_team", "")):
			continue
		var key := "%d|%s" % [int(f.get("owner_slot", -1)), uid]
		if not alive_by_key.has(key):
			keys.append(key)
			alive_by_key[key] = false
		if bool(f.get("alive", false)) and int(f.get("hp", 0)) > 0:
			alive_by_key[key] = true
	var out: Array = []
	for key in keys:
		var parts := str(key).split("|", true, 1)
		out.append({"owner_slot": int(parts[0]), "uid": parts[1], "alive": bool(alive_by_key[key])})
	return out


static func _team_current_hp(fighters: Array) -> int:
	var total := 0
	for f in fighters:
		if bool(f.get("alive", false)):
			total += maxi(0, int(f.get("hp", 0)))
	return total


static func _team_max_hp(fighters: Array) -> int:
	var total := 0
	for f in fighters:
		total += maxi(0, int(f.get("max_hp", f.get("hp", 0))))
	return total


static func _grant_shield(unit: Dictionary, amount: int, cap: int = -1) -> int:
	if amount <= 0 or not bool(unit.get("alive", false)):
		return 0
	var scaled := maxi(0, int(round(float(amount) * BattleFrenzy.shield_multiplier(DamageService.current_battle_elapsed()))))
	if scaled <= 0:
		return 0
	var before := int(unit.get("shield", 0))
	var after := before + scaled
	if cap >= 0:
		after = mini(cap, after)
	unit.shield = after
	return maxi(0, after - before)


static func _apply_money_set_bonus(fighter: Dictionary) -> void:
	if _ignores_treasure(fighter) or not _f_has_set(fighter, "money"):
		return
	var bonus := TreasureService.money_set_bonus_for_gold(_f_gold(fighter))
	if bonus <= 0.0:
		return
	fighter["open_money_pct"] = bonus
	_add_open_pct(fighter, "max_hp", bonus)
	_add_open_pct(fighter, "atk", bonus)


# 11.01：开场的百分比加成（防御套、金钱套、生命丰碑、血契、宠物）同类相加，
# 都按「开场前」的数值算，不再一层乘一层。按差值写回，铁壁 +10 这类固定值不会被冲掉。
static func _add_open_pct(f: Dictionary, key: String, pct: float) -> void:
	var base_key := "open_base_" + key
	var sum_key := "open_pct_" + key
	if not f.has(base_key):
		f[base_key] = float(f.get(key, 0))
	var base := float(f[base_key])
	var old_sum := float(f.get(sum_key, 0.0))
	var new_sum := old_sum + pct
	f[sum_key] = new_sum
	var delta := int(round(base * (1.0 + new_sum))) - int(round(base * (1.0 + old_sum)))
	var floor_value := 0 if key == "defense" else 1
	f[key] = maxi(floor_value, int(f.get(key, 0)) + delta)
	if key == "max_hp":
		f.hp = int(f.max_hp)
	# 分身（镜像 / 寄生）要剥掉金钱套那一份：除数 = 含金钱的总倍率 ÷ 不含金钱的总倍率。
	if f.has("open_money_pct"):
		var money := float(f.open_money_pct)
		var atk_sum := float(f.get("open_pct_atk", 0.0))
		var hp_sum := float(f.get("open_pct_max_hp", 0.0))
		f["money_set_multiplier"] = (1.0 + atk_sum) / maxf(0.01, 1.0 + atk_sum - money)
		f["money_set_hp_multiplier"] = (1.0 + hp_sum) / maxf(0.01, 1.0 + hp_sum - money)


const DEFENSE_SET_FLAT_DEF := 30


static func _apply_defense_set_bonus(f: Dictionary) -> void:
	_add_open_pct(f, "max_hp", 0.30)
	# 11.29 用户定：防御 +30% → 固定 +30。棋子防御普遍低，乘 30% 几乎加不出东西。
	f.defense = int(f.get("defense", 0)) + DEFENSE_SET_FLAT_DEF
	f.dodge = DamageService.stack_dodge(float(f.get("dodge", 0.0)), 0.15)


static func timeout_power(fighters: Array) -> float:
	var total := 0.0
	for f in fighters:
		if bool(f.get("alive", true)):
			total += float(f.get("hp", 0)) + float(f.get("atk", 0)) * 2.0 + float(f.get("defense", f.get("def", 0))) * 5.0
	return total





static func _fire_bonus_multiplier(attacker: Dictionary) -> float:
	if _f_has_linkage(attacker, "link_blood_covenant"):
		return 1.00
	return 0.40


static func _treasure_ready(attacker: Dictionary, key: String, elapsed: float) -> bool:
	if not attacker.has("treasure_cd") or typeof(attacker.treasure_cd) != TYPE_DICTIONARY:
		attacker.treasure_cd = {}
	return elapsed >= float(attacker.treasure_cd.get(key, 0.0))


static func _set_treasure_cd(attacker: Dictionary, key: String, elapsed: float, cd: float) -> void:
	if not attacker.has("treasure_cd") or typeof(attacker.treasure_cd) != TYPE_DICTIONARY:
		attacker.treasure_cd = {}
	attacker.treasure_cd[key] = elapsed + cd


static func _apply_attribute_effect(kind: String, attacker: Dictionary, target: Dictionary) -> void:
	match kind:
		"fire":
			DamageService.apply_damage(target, maxi(1, int(round(float(attacker.atk) * _fire_bonus_multiplier(attacker)))), true)
		"ice":
			StatusEffectService.add_status(target, "slow", 1.5, {"move_pct": 0.35, "attack_speed_pct": 0.35})
			StatusEffectService.add_status(target, "ice_affected", 1.5, {})
		"thunder":
			if RngService.rng.randf() < 0.25:
				StatusEffectService.interrupt(target)
		"poison":
			StatusEffectService.add_poison(target)


static func _element_multiplier(a: String, b: String) -> float:
	if a == "sky" and b == "land": return 1.25
	if a == "land" and b == "ren": return 1.25
	if a == "ren" and b == "sky": return 1.25
	if a == "land" and b == "sky": return 0.85
	if a == "ren" and b == "land": return 0.85
	if a == "sky" and b == "ren": return 0.85
	return 1.0

static func _skill_cast_should_shake(caster: Dictionary) -> bool:
	var d: Dictionary = caster.get("def", {})
	return bool(d.get("is_boss", false)) or d.has("series") or int(d.get("tier", 1)) >= 3


static func _add_visual_event(state: Dictionary, event_type: String, caster: Dictionary, strength: float, duration: float) -> void:
	if not state.has("visual_events") or typeof(state.visual_events) != TYPE_ARRAY:
		state.visual_events = []
	var source_uid := str(caster.get("uid", ""))
	state.visual_events.append({
		"type": event_type,
		"source_uid": source_uid,
		"target_uids": [],
		"skill_id": str(caster.get("def", {}).get("skill_id", event_type)),
		# Legacy alias kept until D6 removes the old BattleVfx branch.
		"uid": source_uid,
		"pos": caster.get("pos", Vector2.ZERO),
		"strength": strength,
		"duration": duration,
		"time": float(state.get("elapsed", 0.0)),
	})


# 9.22 第四批：补一条「只出声」的技能触发事件（消费端 BattleVfx._maybe_play_sfx_proc
# 与 9.23 第五批的 BattleVfx._maybe_play_boss_skill_proc）。
#
# 用 `sfx_proc` 而不是复用 `unit_skill_proc`：后者在 BattleVfx 里派发完音效之后还会
# 顺带调 `_play_unit_procedural(skill_id, ...)` 放程序化特效，而 poison_attack /
# defense_down_attack / curse_attack / balance_judge / poison_reflect_armor_stack
# 这几个 skill_id 原本**没有**对应演出 —— 复用等于把「加音效」做成了「加特效」。
#
# `type` 必须登记在 BattlePresentationEvent.KNOWN_TYPES 里，否则回放采集时
# 每条都会被记成 unknown（每只棋子每次普攻一条）。见那张表的注释。
#
# `time` 与既有的 `unit_skill_proc` 同口径，便于排障时对齐时间轴。
#
# ★ 9.23 第五批：本函数从 BattleSimulator 挪到 BattleSimShared。
#   boss 技能的触发点落在三个兄弟模块里（BattleSimulator 的击杀/蓄力、
#   BattleSimSkills 的分身、BattleSimTreasures 的暴走），而这三个都继承本类。
#   留在 BattleSimulator 就得让那两个模块反向引用 BattleSimulator —— 那是一条
#   不必要的类级循环依赖，GDScript 在互相引用时容易变成「解析期整族加载失败」。
static func _emit_sfx_proc(state: Dictionary, skill_id: String, source: Dictionary, target: Dictionary) -> void:
	var source_uid := str(source.get("uid", ""))
	if skill_id.is_empty() or source_uid.is_empty():
		return
	var events: Array = state.get("visual_events", [])
	events.append({
		"type": "sfx_proc",
		"skill_id": skill_id,
		"source_uid": source_uid,
		"target_uid": str(target.get("uid", "")),
		"time": float(state.get("elapsed", 0.0)),
	})
	state["visual_events"] = events


static func _lowest_targetable_hp_ratio(attacker: Dictionary, units: Array) -> Dictionary:
	var best: Dictionary = {}
	var best_ratio := INF
	for u in units:
		if not bool(u.get("alive", false)) or not _can_target(attacker, u, units): continue
		var ratio := float(u.hp) / float(maxi(1, u.max_hp))
		if ratio < best_ratio:
			best_ratio = ratio
			best = u
	return best


static func _lowest_hp_ratio(units: Array) -> Dictionary:
	var best: Dictionary = {}
	var best_ratio := INF
	for u in units:
		if not bool(u.get("alive", false)): continue
		var ratio := float(u.hp) / float(maxi(1, u.max_hp))
		if ratio < best_ratio:
			best_ratio = ratio
			best = u
	return best


static func _dark_duration(base: float, caster: Dictionary, state: Dictionary) -> float:
	if str(caster.get("def", {}).get("race", "")) == "dark":
		var syn: Dictionary = _resolve_syn(caster, state)
		return base * (1.0 + SynergyService.safe_factor(syn, "dark_debuff_duration"))
	return base


static func _group_heal(caster: Dictionary, allies: Array, heal_pct: float) -> void:
	for a in allies:
		if bool(a.get("alive", false)) and caster.pos.distance_to(a.pos) <= 180.0:
			_heal_unit(a, maxi(1, int(round(float(a.max_hp) * heal_pct))))


static func _owned_unit_at_slot(units: Array, slot: int, owner: Dictionary) -> Dictionary:
	if slot < 0:
		return {}
	var owner_slot := int(owner.get("owner_slot", -1))
	var lane := int(owner.get("lane", -1))
	for u in units:
		if bool(u.get("alive", false)) and int(u.get("slot", -1)) == slot \
				and int(u.get("owner_slot", -1)) == owner_slot and int(u.get("lane", -1)) == lane \
				and not bool(u.get("is_mercenary", false)) and not bool(u.get("is_formation_ally", false)):
			return u
	return {}


static func _team_has_skill(units: Array, skill_id: String) -> bool:
	for u in units:
		if str(u.get("def", {}).get("skill_id", "")) == skill_id:
			return true
	return false


static func _status_count(fighter: Dictionary) -> int:
	if not fighter.has("statuses") or typeof(fighter.statuses) != TYPE_DICTIONARY:
		return 0
	return fighter.statuses.size()


static func _ignores_treasure(fighter: Dictionary) -> bool:
	return bool(fighter.get("is_mercenary", false)) or bool(fighter.get("is_formation_ally", false))


static func _formation_ally_def_for_hp(hp: int) -> Dictionary:
	var ally_id := FormationAllyService.ally_id_for_hp(hp)
	var allies: Array = DataRegistry.get_table("formation_allies").get("allies", [])
	for a in allies:
		if str(a.get("id", "")) == ally_id:
			var d: Dictionary = a.duplicate(true)
			d.tier = 4
			d.cost = 0
			return d
	return {}


# 判定顺序有意义：法阵友军 0 → 佣兵按费用 → PVE 小怪固定单价 → 其余按 tier/星级。
# PVE 小怪没有 tier 字段，走 pvp_normal_kill_reward 会一律吃 tier 默认值 1，
# 所以这里按局型直接给固定单价；佣兵不算「怪兽」，仍走费用公式。
static func _kill_reward_for_victim(victim: Dictionary, state: Dictionary) -> int:
	if bool(victim.get("is_formation_ally", false)):
		return 0
	var d: Dictionary = victim.get("def", {})
	if bool(victim.get("is_mercenary", false)):
		return EconomyService.pvp_mercenary_kill_reward(int(d.get("cost", 1)))
	if str(state.get("kind", "")) == "pve":
		return EconomyService.PVE_MONSTER_KILL_GOLD
	return EconomyService.pvp_normal_kill_reward(int(d.get("tier", 1)), int(victim.get("star", 1)))


static func _dynamic_attack_speed_multiplier(fighter: Dictionary) -> float:
	var d: Dictionary = fighter.get("def", {})
	if str(d.get("skill_id", "")) == "blood_rampage":
		var missing := 1.0 - float(fighter.hp) / float(maxi(1, int(fighter.max_hp)))
		var steps := int(floor(missing / float(d.get("hp_step", 0.10))))
		return 1.0 + float(steps) * float(d.get("aspd_per_step", 0.10))
	return 1.0


static func _blood_rampage_damage_multiplier(attacker: Dictionary, d: Dictionary) -> float:
	var missing := 1.0 - float(attacker.hp) / float(maxi(1, int(attacker.max_hp)))
	var steps := int(floor(missing / float(d.get("hp_step", 0.10))))
	return 1.0 + float(steps) * 0.03


static func _nearest_n(f: Dictionary, units: Array, count: int) -> Array:
	var pool := []
	for u in units:
		if bool(u.get("alive", false)) and _can_target(f, u, units):
			pool.append(u)
	# C23a：距离相同时必须有稳定次级键。`sort_custom` 是**不稳定排序**，
	# 平手元素的相对顺序由初始排列决定 —— 而这里选出来的是**攻击目标**，
	# 顺序一变整场战斗就变。对称站位下距离完全相等是常见情况，不是边角。
	pool.sort_custom(func(a, b):
		# 显式标类型：f.pos 是 Variant，`:=` 推不出 distance_squared_to 的返回类型
		var da: float = f.pos.distance_squared_to(a.pos)
		var db: float = f.pos.distance_squared_to(b.pos)
		if not is_equal_approx(da, db):
			return da < db
		return str(a.get("uid", "")) < str(b.get("uid", ""))
	)
	return pool.slice(0, mini(maxi(0, count), pool.size()))

static func _heal_unit(unit: Dictionary, amount: int) -> void:
	if amount <= 0 or not bool(unit.get("alive", false)):
		return
	StatusEffectService.ensure_status(unit)
	var final_amount := maxi(0, int(round(float(amount) * BattleFrenzy.healing_multiplier(DamageService.current_battle_elapsed()))))
	if unit.statuses.has("heal_reduction"):
		final_amount = maxi(0, int(round(float(final_amount) * maxf(0.0, 1.0 - float(unit.statuses.heal_reduction.get("pct", 0.0))))))
	# 11.26 控制 4 件套：被套装持有者控制住的单位，控制期间受到的治疗 -30%。
	var control_antiheal := StatusEffectService.control_set_antiheal(unit)
	if control_antiheal > 0.0:
		final_amount = maxi(0, int(round(float(final_amount) * (1.0 - control_antiheal))))
	if StatusEffectService.has_status(unit, "poison"):
		var poison_antiheal := float(unit.statuses.poison.get("antiheal_pct", 0.0))
		var opposite := "enemy" if str(unit.get("team", "")) == "player" else "player"
		var battle_state: Dictionary = DamageService._stat_state
		var by_owner: Dictionary = battle_state.get("owner_syn_by_key", {})
		if not by_owner.is_empty():
			for owner_key in by_owner.keys():
				if str(owner_key).begins_with(opposite + "_"):
					poison_antiheal = maxf(poison_antiheal, SynergyService.safe_factor(by_owner[owner_key], "undead_poison_antiheal"))
		else:
			poison_antiheal = maxf(poison_antiheal, SynergyService.safe_factor(battle_state.get(opposite + "_syn", {}), "undead_poison_antiheal"))
		final_amount = maxi(0, int(round(float(final_amount) * maxf(0.0, 1.0 - poison_antiheal))))
	var before := int(unit.hp)
	unit.hp = mini(int(unit.max_hp), int(unit.hp) + final_amount)
	var healed := maxi(0, int(unit.hp) - before)
	DamageService.record_heal(unit, healed)
	DamageService.emit_heal_number(unit, healed)



# ---------------------------------------------------------------------------
# 9.24 羁绊改版共用：开战基础属性快照。
# 人7（每死一个 +20%）与暗7（每下 ±3%/3%）都按「开战时」的数值算增量，不复利、
# 也不会被战斗中其它加减益污染。快照在 prepare_*_state 末尾（开场宝藏之后）拍；
# 战斗中途才出现的单位（复活体 / 克隆 / 寄生体）在第一次用到时补拍。
static func _snapshot_base_stats(fighters: Array) -> void:
	for f in fighters:
		_ensure_base_stats(f)


static func _ensure_base_stats(f: Dictionary) -> void:
	# duplicate() 出来的单位（镜像 / 双生 / 寄生 / 凤凰复活体）会带着本体的快照，
	# 所以按 uid 校验：uid 不同就按它自己当前的数值重拍。
	if f.has("base_atk") and str(f.get("base_uid", "")) == str(f.get("uid", "")):
		return
	f.base_uid = str(f.get("uid", ""))
	f.base_atk = int(f.get("atk", 1))
	f.base_defense = int(f.get("defense", f.get("def", 0)))
	f.base_mres = int(f.get("mres", f.base_defense))
	f.base_attack_speed = float(f.get("attack_speed", 1.0))
	f.base_max_hp = int(f.get("max_hp", 1))


# 目标身上有没有任意一个负面状态（暗7 的触发条件）。
static func _has_negative_status(f: Dictionary) -> bool:
	StatusEffectService.ensure_status(f)
	for kind in f.statuses.keys():
		if StatusEffectService._is_negative_status(str(kind)) and float(f.statuses[kind].get("remaining", 0.0)) > 0.0:
			return true
	return false


# 同一「棋盘主人」：3v3 = 同队同路；1v1 = 同队。
static func _same_owner(a: Dictionary, b: Dictionary, state: Dictionary) -> bool:
	if str(a.get("team", "")) != str(b.get("team", "")):
		return false
	if state.has("owner_syn_by_key"):
		return int(a.get("lane", -1)) == int(b.get("lane", -1))
	return true


# 按开战基础值给单位加/减攻击、防御、攻速（pct 可为负）。
static func _add_base_pct_stats(f: Dictionary, pct: float) -> void:
	_ensure_base_stats(f)
	f.atk = maxi(1, int(f.atk) + int(round(float(f.base_atk) * pct)))
	f.defense = maxi(0, int(f.get("defense", 0)) + int(round(float(f.base_defense) * pct)))
	# 11.05：魔抗跟防御同进同退（人 7「全属性」、暗 7「攻 / 防 / 攻速」的「防」两样都算）。
	f.mres = maxi(0, int(f.get("mres", f.base_mres)) + int(round(float(f.base_mres) * pct)))
	# 攻速进百分比池（StatusEffectService.attack_speed_multiplier 统一相加、统一上下限）。
	f.aspd_bonus_pct = float(f.get("aspd_bonus_pct", 0.0)) + pct
