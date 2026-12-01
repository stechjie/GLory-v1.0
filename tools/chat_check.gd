extends Node

# 聊天系统批次 A 的验收（`docs/聊天系统设计.md`）。
#
# 核心判据，每条都对应一个**不会报错、只会静默说错话或开洞**的失败：
#
#   1. 🔴 `_rpc_team_chat_submit` 的签名里**不许出现 slot** —— 客户端一旦能自报
#      座位号就等于能「以队友的名义说话」，而这种伪造在界面上完全看不出来
#   2. 🔴 短语 id 集合被钉死 —— id 重排会让旧客户端发的 7 号在新表里变成另一句话，
#      不报错、不崩溃，只是说错话，且只在版本混用时出现
#   3. 🔴 `RateLimitService.LIMITS` 里必须有 "chat_phrase" —— 删掉它不会报错，
#      `allow()` 会静默退回默认额度 20，等于把限流悄悄放宽四倍
#   4. `text()` 对非法 id 返回**空串**而不是占位符 —— 占位符会让协议错误
#      在界面上长得像一条正常消息，于是没人会去查
#   5. 🔴 聊天范围（2026-09-14）：选了「仅队友」的消息**敌方永远收不到** —— 收件人由 ③ 算
#      （chat_recipients），不是客户端收到了再藏起来；备战期默认仅队友，大厅只发全部
#   6. 🔴 @rpc 方法的数量或签名（参数个数 / 类型、@rpc 配置）变了，必须顶协议号
#
# 运行：
#   Godot_v4.7-stable_win64_console.exe --headless --path . tools/chat_check.tscn

const CheckHarness := preload("res://tools/CheckHarness.gd")
const ChatPhrases := preload("res://scripts/multiplayer/ChatPhrases.gd")
const ChatText := preload("res://scripts/multiplayer/ChatText.gd")
const RateLimitService := preload("res://scripts/multiplayer/RateLimitService.gd")
const NetworkConfig := preload("res://scripts/multiplayer/NetworkConfig.gd")
const RoomChatLog := preload("res://scripts/multiplayer/RoomChatLog.gd")
const StickerCatalog := preload("res://scripts/multiplayer/StickerCatalog.gd")
const BattleCard := preload("res://scripts/multiplayer/BattleCard.gd")
const RoomService := preload("res://scripts/multiplayer/RoomService.gd")

const CHECK_NAME := "chat"

const NETWORK_SERVICE_PATH := "res://scripts/autoload/NetworkService.gd"

# 🔴 这份快照就是「id 不许重排」那条纪律的机器可读版本。
#
# 改这个数组之前先想清楚你在做哪一种改动：
#   - 在 ChatPhrases 末尾**追加**新句子 → 这里也追加。合法
#   - **删掉**一句 → 这里也删掉，且 ChatPhrases 里后面的 id 绝不往前挪。合法
#   - 改某个 id 的文本（错别字）→ 这里不用动。合法
#   - 把某个 id 指向另一句话 → **不合法**，那正是这条断言在挡的
const EXPECTED_IDS := [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]

# 🔴 NetworkService 上 @rpc 方法的数量，与协议号绑在一起。同 carrot_online_check
# 的 PINNED_CONTRACT / PINNED_PROTOCOL 那一套，理由见 _case_rpc_count_pinned()。
# 2026-09-11 批次 D（自由文字）加了两个：55 -> 57、22 -> 23。
# 2026-09-13 组队语音又加了两个：57 -> 59、24 -> 25（中间 23 -> 24 是批次 D 与四星撞号，见 NetworkConfig v24）。
# 2026-09-14 聊天范围：数量没变，四条聊天 RPC 各加一个 team_only 参数 -> 签名指纹变了、25 -> 26。
# 2026-09-16 萝卜营地：新增 `_rpc_team_submit_active_pet`，方法数 59 -> 60、协议 28 -> 29。
# 2026-09-14 排队：数量和签名都没动，只为挡住没有排队逻辑的旧包顶号 26 -> 27，指纹不动。
# 2026-09-17 出战名片：删 `_rpc_lobby_identity` 与 `_rpc_team_submit_active_pet`，建房 / 加入各加一个
# card 参数，准备 / 开始去掉 races 参数 —— 方法数 60 -> 58、协议 29 -> 30、指纹变了。
# PINNED_RPC_SIGNATURES：全部 @rpc 方法「@rpc 配置 | 方法名(参数类型,…)」排序后的 SHA-256 前 16 位，
# 算法见 _rpc_signature_digest。参数只改名字不算（线上不传名字）。
# 2026-09-19 语音改 LiveKit：删 2 条语音转发、加 2 条发钥匙 → 数量仍是 58，签名指纹变了、30 -> 31。
#
# 🔴 2026-10-11 发现这三个钉子从 31 起就没人更新过，**这条门禁白绿了九个协议号**
# （31 -> 40 期间方法数 58 -> 65）。失效的方式正是 carrot_online_check 顶上警告过的那种：
# 数量一对不上就走 `expect(protocol != PINNED_RPC_PROTOCOL)`，而协议号早就不是 31 了 ——
# 条件恒为真，门禁永远绿，等于没有。这条门禁本来挡的就是用户 2026-09-11 真撞上的那个
# `process_simplify_path: The rpc node checksum failed`。
# **改 @rpc 的人必须把这三行一起改**，不然下一次又是白绿。
# 2026-10-11 语音留言：加 `_rpc_team_chat_voice_submit` / `_rpc_team_chat_voice`
# → 65 -> 67、协议 40 -> 41、指纹变了。
# 2026-10-22 观战席位：加 10 条 `_rpc_spectate_*`（SpectatorService.gd）→ 67 -> 77、协议 -> 44、指纹变了。
# 协议号钉子之前停在 42（43 那次没跟），这次一起跟回来。
# 2026-11-07 队友棋盘：加 `_rpc_team_prep_board_submit` / `_rpc_team_prep_board_request` / `_rpc_team_prep_board`
# → 77 -> 80、协议 -> 46、指纹变了（45 那次签名已变、钉子没跟，这次一起跟回来）。
# 2026-11-18 战斗排名奖励：协议 -> 47，没加 / 改 @rpc，数量和指纹不动。
# 2026-11-30 聊天表情：加 `_rpc_team_chat_sticker_submit` / `_rpc_team_chat_sticker` → 协议 -> 49。
# 🔴 这次又发现钉子没跟：v48 加了 `_rpc_team_set_ai_level`（80 -> 81）却没改这三行，
# 门禁照样白绿（数量对不上 → 只判 protocol != 47 → 48 当然不等于 47）。这次按实测一起改到 83 / 49。
const PINNED_RPC_COUNT := 83
const PINNED_RPC_PROTOCOL := 49
const PINNED_RPC_SIGNATURES := "7437a47a6efa78f2"

var _h: CheckHarness


func _ready() -> void:
	_h = CheckHarness.new(CHECK_NAME)
	_case_submit_rpc_has_no_slot_param()
	_case_ids_frozen()
	_case_table_shape()
	_case_groups_cover_every_id()
	_case_group_order_stable()
	_case_is_valid_id_rejects_junk()
	_case_text_empty_for_bad_id()
	_case_rate_limit_entry_exists()
	_case_rate_limit_is_soft()
	_case_ui_scripts_parse()
	_case_prep_log_ignores_mouse()
	_case_rpc_count_pinned()
	_case_ws_constants_match_backend()
	_case_admission_contract_matches_backend()
	_case_service_control_contract_matches_backend()
	_case_chat_constants_match_backend()
	_case_token_refresh_wired()
	_case_chat_entry_wired()
	_case_text_submit_rpc_has_no_slot_param()
	_case_chat_text_rules()
	_case_longest_message_fits()
	_case_text_client_interval_within_server_limit()
	_case_chat_scope_routing()
	_case_room_chat_log_entries()
	_case_room_chat_log_lifecycle()
	_case_room_chat_log_wired()
	_case_world_cache_reconcile()
	_case_sticker_rpc_and_limits()
	_case_sticker_seat_permission()
	_case_sticker_catalog_and_log()
	_h.finish(get_tree())


# --- 聊天表情（2026-11-30，docs/聊天系统设计.md「表情」一节）--------------------------------
#
# 失败模式全都**不报错**：
#   · 提交 RPC 带了 slot → 能以队友的名义发表情；
#   · 战斗服务器不查名片 → 改过的客户端能发没解锁的表情（白嫖付费内容）；
#   · 换座不搬 seat_stickers → 换完座一个表情都发不了，坐进旧座位的人能用别人解锁的；
#   · 客户端节流比服务端松 → 发出去的表情被服务端静默丢掉；
#   · 前后端类型词不一致 → 私聊 / 世界频道的表情显示成「[表情：开心]」一行字。

func _case_sticker_rpc_and_limits() -> void:
	_h.item()
	var src := FileAccess.get_file_as_string(NETWORK_SERVICE_PATH)
	var expected := "func _rpc_team_chat_sticker_submit(sticker_id: int, team_only: bool) -> void:"
	_h.expect(src.contains(expected), "sticker_submit_signature_changed",
		"`_rpc_team_chat_sticker_submit` 必须**只收 sticker_id 和 team_only**，座位号由服务端从 sender 反查。")
	var start := src.find(expected)
	var stop := src.find("\n@rpc(", start + expected.length())
	var body := src.substr(start, stop - start) if start >= 0 and stop > start else ""
	_h.expect(body.contains("_rate_ok(sender, \"chat_sticker\", false)"), "sticker_rate_limit_not_called",
		"服务端的 `_rpc_team_chat_sticker_submit` 必须调 `_rate_ok(sender, \"chat_sticker\", false)`（软限）。")
	_h.expect(body.contains("seat_may_send_sticker(room, slot, sticker_id)"), "sticker_server_not_checking_card",
		"🔴 服务端转发表情之前必须按座位名片判能不能发（seat_may_send_sticker）—— 不判就是白嫖解锁表情。")
	_h.expect(body.contains("chat_recipients(room, slot, team_only)"), "sticker_scope_not_routed",
		"表情要按 chat_recipients 转（team_only 时敌方收不到），同短语与文字。")
	_h.expect(RateLimitService.LIMITS.has("chat_sticker"), "sticker_rate_limit_missing",
		"RateLimitService.LIMITS 里没有 chat_sticker —— allow() 会静默退回默认额度 20。")
	var interval := float(NetworkService.STICKER_SEND_MIN_INTERVAL_SEC)
	var limit := int(RateLimitService.LIMITS.get("chat_sticker", 0))
	_h.expect(interval * limit >= RateLimitService.WINDOW_SEC, "sticker_interval_looser_than_server",
		"客户端每 %.1f 秒放行一个表情，服务端每 %.0f 秒只收 %d 个 —— 多出来的会被静默丢掉。"
			% [interval, RateLimitService.WINDOW_SEC, limit])


func _case_sticker_seat_permission() -> void:
	var free_id := 1
	var locked_id := 2
	var room := {"seat_stickers": {0: [free_id], 3: [free_id, locked_id]}}
	_h.item()
	_h.expect(NetworkService.seat_may_send_sticker(room, 0, free_id), "sticker_owned_refused",
		"座位名片上有的表情应该能发")
	_h.expect(not NetworkService.seat_may_send_sticker(room, 0, locked_id), "sticker_unowned_allowed",
		"🔴 座位名片上没有的表情（没解锁）不该能发")
	_h.expect(NetworkService.seat_may_send_sticker(room, 3, locked_id), "sticker_owned_refused",
		"解锁了的人应该能发")
	_h.expect(not NetworkService.seat_may_send_sticker(room, 1, free_id), "sticker_no_card_allowed",
		"没有名片表情列表的座位（旧名片）一个都不该能发")
	_h.expect(not NetworkService.seat_may_send_sticker(room, 3, 9999), "sticker_unknown_allowed",
		"清单里没有的 id 不该能发")
	_h.item()
	_h.expect(RoomService.SEAT_SLOT_MAPS.has("seat_stickers"), "sticker_seat_map_missing",
		"seat_stickers 不在 RoomService.SEAT_SLOT_MAPS 里：换座不跟人走、离座不清。")
	var card := BattleCard._clean({"stickers": [1, 2.0, 2, 2.5, "3", true, -4, 0]})
	_h.expect(BattleCard.stickers_of(card) == [1, 2], "sticker_card_not_sanitized",
		"名片上的表情列表要清洗成去重的正整数，实际 %s" % str(BattleCard.stickers_of(card)))


func _case_sticker_catalog_and_log() -> void:
	_h.item()
	var chat_py := FileAccess.get_file_as_string("res://backend/app/chat.py")
	_h.expect(chat_py.contains("STICKER_KIND = \"%s\"" % StickerCatalog.KIND), "sticker_kind_drift",
		"消息类型词两边不一致了（backend/app/chat.py 的 STICKER_KIND vs StickerCatalog.KIND）。")
	var ids := StickerCatalog.ids()
	_h.expect(not ids.is_empty() and StickerCatalog.is_valid_id(ids[0]), "sticker_catalog_empty",
		"data/stickers.json 读不到或是空的")
	for sticker_id in ids:
		_h.expect(not StickerCatalog.display_name(sticker_id, false).is_empty()
				and not StickerCatalog.display_name(sticker_id, true).is_empty(),
			"sticker_name_missing", "表情 %d 缺中文或英文名" % sticker_id)
		_h.expect(StickerCatalog.texture(sticker_id) != null, "sticker_texture_missing",
			"表情 %d 的图读不到（source 写错，或者没导入）" % sticker_id)
	_h.expect(StickerCatalog.label(9999, false) == "[表情]", "sticker_bad_id_label",
		"不认识的表情 id 要显示成「[表情]」，不能是空串")
	_h.item()
	var entry := RoomChatLog.make_entry(2, 0, "", false, 0, {}, {"player_name": "我"}, 1, false, {}, ids[0])
	_h.expect(RoomChatLog.is_sticker_entry(entry), "sticker_entry_not_logged",
		"房间里收到的表情要在聊天记录里留一条（用户 2026-11-30 定）")
	_h.expect(RoomChatLog.line_text(entry, false).ends_with(StickerCatalog.label(ids[0], false)),
		"sticker_line_text_wrong", "记录里那一行应该是「名字：[表情：xx]」，实际 %s"
			% RoomChatLog.line_text(entry, false))
	_h.expect(RoomChatLog.make_entry(2, 0, "", false, 0, {}, {}, 1, false, {}, 9999).is_empty(),
		"sticker_bad_id_logged", "清单里没有的表情 id 不该记进聊天记录")


# --- 7. 🔴 客户端与后端的跨语言常量 ---------------------------------------------

func _case_ws_constants_match_backend() -> void:
	# 与 friends_check 钉「心跳间隔 vs 后端 TTL」完全同一类问题：
	# **同一个约定写在两种语言里，分开改不会有任何症状。**
	#
	# 这几条对不上的表现分别是：
	#   关闭码   —— 被顶号会被当成普通掉线，于是客户端一直重连，两台设备无限互踢
	#   设备正则 —— 握手被服务端 1008 拒绝，而客户端只看到「连不上」，
	#               排查的人会先去怀疑令牌
	# 两种都不报错。
	var py := FileAccess.get_file_as_string("res://backend/app/realtime.py")
	var gd := FileAccess.get_file_as_string("res://scripts/autoload/RealtimeService.gd")
	_h.item()
	if py.is_empty() or gd.is_empty():
		_h.fail("ws_source_unreadable", "读不到 realtime.py 或 RealtimeService.gd")
		return
	_h.expect(true, "", "")

	for pair in [["CLOSE_KICKED", 4001], ["CLOSE_IDLE", 4002]]:
		var name := str(pair[0])
		var value := int(pair[1])
		_h.item()
		_h.expect(py.contains("%s = %d" % [name, value]), "ws_close_code_drift_py",
			"backend/app/realtime.py 里的 %s 不是 %d 了。" % [name, value]
			+ "客户端 RealtimeService.gd 还按旧值判 —— 被顶号会被当成普通掉线，"
			+ "然后两台设备开始无限互踢。")
		_h.item()
		_h.expect(gd.contains("const %s := %d" % [name, value]), "ws_close_code_drift_gd",
			"RealtimeService.gd 里的 %s 不是 %d 了（后端仍是）。" % [name, value])

	# 设备标识的形状。后端是正则，客户端是逐字符判，写法不同但约定必须一样。
	_h.item()
	_h.expect(FileAccess.get_file_as_string("res://backend/app/routes/ws.py")
			.contains("[A-Za-z0-9_-]{8,64}"),
		"ws_device_regex_drift",
		"backend/app/routes/ws.py 的 _DEVICE_RE 变了。"
		+ "RealtimeService._is_valid_device_id 是照它逐字符实现的，两边必须一起改 —— "
		+ "对不上的症状是握手被 1008 拒绝，而客户端只显示「连不上」。")
	_h.item()
	_h.expect(gd.contains("value.length() < 8 or value.length() > 64"),
		"ws_device_length_drift",
		"RealtimeService._is_valid_device_id 的长度范围与后端 {8,64} 对不上了。")

	# 心跳间隔必须由服务端下发，客户端只留兜底值。
	# 写死两份的话，改了服务端而客户端还按旧值发，会被判成超时掉线。
	_h.item()
	_h.expect(gd.contains("payload.get(\"heartbeat_sec\""), "ws_heartbeat_hardcoded",
		"客户端必须用服务端 ready 里下发的 heartbeat_sec，不能只用本地常量。")


# --- 7b. 🔴 排队的跨语言约定（backend/app/admission.py）---------------------------

func _case_admission_contract_matches_backend() -> void:
	# 同上一条：同一个约定写在两种语言里，分开改没有任何症状。
	#   握手头 / 来意  —— 对不上的话服务器把新客户端当成旧版：从不排队，上限形同虚设
	#   消息类型 / 状态 —— 对不上的话客户端永远收不到放行，全体玩家卡在启动画面
	var py := FileAccess.get_file_as_string("res://backend/app/admission.py")
	var gd := FileAccess.get_file_as_string("res://scripts/autoload/RealtimeService.gd")
	_h.item()
	if py.is_empty() or gd.is_empty():
		_h.fail("admission_source_unreadable", "读不到 admission.py 或 RealtimeService.gd")
		return
	_h.expect(true, "", "")

	# HTTP 头名不分大小写：后端按小写查，客户端按惯例写成首字母大写。
	_h.item()
	_h.expect(py.contains("HEADER = \"x-glory-admission\"")
			and gd.to_lower().contains("const admission_header := \"x-glory-admission\""),
		"admission_header_drift",
		"admission.HEADER 与 RealtimeService.ADMISSION_HEADER 不是同一个头了 —— "
		+ "服务器会把新客户端当成旧版，从不排队。")
	for pair in [["MESSAGE_TYPE", "ADMISSION_TYPE", "admission"],
			["ENTER", "ADMISSION_ENTER", "enter"],
			["RESUME", "ADMISSION_RESUME", "resume"]]:
		_h.item()
		_h.expect(py.contains("%s = \"%s\"" % [pair[0], pair[2]])
				and gd.contains("const %s := \"%s\"" % [pair[1], pair[2]]),
			"admission_constant_drift",
			"admission.%s 与 RealtimeService.%s 不再都是 \"%s\" 了。" % [pair[0], pair[1], pair[2]])
	_h.item()
	_h.expect(py.contains("\"state\": \"admitted\"") and py.contains("\"state\": \"queued\"")
			and gd.contains("\"admitted\":") and gd.contains("\"queued\":"),
		"admission_state_drift",
		"名额消息的 state 取值（admitted / queued）两边对不上了 —— 客户端会永远收不到放行。")
	# 握手必须真的带上来意。漏了就是旧版客户端待遇：直接放行、从不排队。
	_h.item()
	_h.expect(gd.contains("\"%s: %s\" % [ADMISSION_HEADER, _admission_intent()]"),
		"admission_header_not_sent",
		"RealtimeService._open 的握手头里没有带 ADMISSION_HEADER。")
	# 🔴 放行过就不许清掉：清了的话，对局中的一次断线重连会被当成「新来的」去排队。
	# 唯一的例外是被封号（_mark_banned）：服务器那边已经收回了名额（admission.evict），留着这个标记
	# 反而会让启动页把人直接放进主界面 —— 2026-09-28 复现的封号死循环。其余地方一处都不许清。
	_h.item()
	var outside_ban := gd.replace(_chat_fn_body(gd, "func _mark_banned(info: Dictionary) -> void:"), "")
	_h.expect(not outside_ban.contains("_admitted = false")
			and _chat_fn_body(gd, "func _mark_banned(info: Dictionary) -> void:").contains("_admitted = false"),
		"admission_flag_reset",
		"_admitted = false 只许出现在 _mark_banned 里：别处清了，已经在游戏里的人重连时会被踢回队列；"
		+ "被封时不清，启动页会拿旧的「放行过」把人放进主界面。")


# --- 8. 🔴 私聊（批次 C）的跨语言常量 --------------------------------------------

# 全局维护 / 关闭匹配（backend/app/service_control.py，OPS-05）。
#
# 同 admission 那条的理由：一个约定写在两种语言里，分开改没有任何症状。
#   关闭码 4004 —— 对不上的话客户端把「服务器在维护」当成普通掉线，一直重连
#   消息类型 service —— 对不上的话开关变了客户端收不到，维护遮罩永远不弹
func _case_service_control_contract_matches_backend() -> void:
	var py := FileAccess.get_file_as_string("res://backend/app/service_control.py")
	var gd := FileAccess.get_file_as_string("res://scripts/autoload/RealtimeService.gd")
	_h.item()
	if py.is_empty() or gd.is_empty():
		_h.fail("service_control_source_unreadable", "读不到 service_control.py 或 RealtimeService.gd")
		return
	_h.expect(true, "", "")

	_h.item()
	_h.expect(py.contains("CLOSE_MAINTENANCE = 4004") and gd.contains("const CLOSE_MAINTENANCE := 4004"),
		"service_close_code_drift",
		"service_control.CLOSE_MAINTENANCE 与 RealtimeService.CLOSE_MAINTENANCE 不再都是 4004 —— "
		+ "客户端会把维护当成普通掉线，一直重连，玩家只看到「连接断开」。")

	_h.item()
	_h.expect(py.contains("MESSAGE_TYPE = \"service\"") and gd.contains("const SERVICE_PUSH_TYPE := \"service\""),
		"service_message_type_drift",
		"service_control.MESSAGE_TYPE 与 RealtimeService.SERVICE_PUSH_TYPE 不再都是 \"service\" —— "
		+ "开关变了客户端收不到，维护遮罩永远不弹。")

	# 🔴 关闭码兜底不许删：Godot 收到关闭帧之后就不再给读剩下的包
	# （见 RealtimeService 里 CLOSE_BANNED 那段注释），所以「先发消息再关」的那条消息
	# 多半读不到，关闭码是唯一可靠的信号。
	_h.item()
	_h.expect(gd.contains("if code == CLOSE_MAINTENANCE:"),
		"service_close_code_not_handled",
		"RealtimeService 没有按关闭码兜底处理维护 —— 握手被挡下时那条说明消息读不到，"
		+ "玩家会停在一个什么都不说的「连接断开」上。")

	# 遮罩必须是不可穿透的：点外面不关、返回键也不关（任务书 OPS-05 原始要求 A）。
	var main := FileAccess.get_file_as_string("res://scenes/main/Main.gd")
	_h.item()
	_h.expect(main.contains("\"request_id\": \"service_maintenance\"")
			and main.contains("\"dismiss_on_backdrop\": false")
			and main.contains("\"persistent\": true"),
		"maintenance_modal_not_blocking",
		"维护遮罩不是不可穿透的：少了 dismiss_on_backdrop=false 或 persistent=true，"
		+ "玩家点外面 / 按返回键就能绕过去继续玩。")

	# 「关闭匹配」的提示文案由服务端给（backend/app/routes/matchmaking.py 的 _GATE_TEXT），
	# 客户端只负责把它显示出来。这条盯着那根线没被掐断 ——
	# 掐断了玩家会看到一句什么也没说的「进不了队列」，而闸本身照常工作，没有任何报错。
	var panel := FileAccess.get_file_as_string("res://scenes/menu/MatchQueuePanel.gd")
	_h.item()
	_h.expect(panel.contains("_fail(str(result.get(\"error\""),
		"queue_reason_not_surfaced",
		"MatchQueuePanel 不再显示服务器给的失败原因了 —— 「排位功能暂时关闭」"
		+ "这类提示会变成一句笼统的错误。")

	# 对局名册（OPS-05 第三轮）：战斗服务器写、账号服务器读，同机文件。
	# 协议号和新鲜度口径两边各写一份，分开改没有任何症状 ——
	# 症状要到「维护时踢错人」那一刻才显形，而那时已经踢了。
	var dss := FileAccess.get_file_as_string("res://scripts/multiplayer/DedicatedServerService.gd")
	var sc := FileAccess.get_file_as_string("res://backend/app/service_control.py")
	_h.item()
	_h.expect(dss.contains("const MATCH_ROSTER_PROTOCOL := 1")
			and sc.contains("int(data.get(\"protocol\", 0)) != 1"),
		"match_roster_protocol_drift",
		"对局名册的协议号两边对不上了 —— 账号服务器会把每一份名册都判成不认识，"
		+ "悄悄退回 45 分钟的粗判，维护时该踢的不踢。")
	# 🔴 战斗服务器写得比账号服务器的过期线勤，否则名册会周期性「过期」。
	_h.item()
	var interval := dss.contains("const MATCH_ROSTER_INTERVAL_SEC := 5.0")
	var max_age := sc.contains("ROSTER_MAX_AGE_SEC = 30.0")
	_h.expect(interval and max_age,
		"match_roster_cadence_drift",
		"名册的写入间隔（战斗服务器 5 秒）或过期线（账号服务器 30 秒）变了。"
		+ "写得比过期线慢的话，名册会周期性被判成陈旧，这套东西就白做了 —— "
		+ "改之前先确认过期线仍留着好几次写入的余量。")

	# ModalStack 真的要认 persistent，否则上面那个参数只是摆设。
	var stack := FileAccess.get_file_as_string("res://ui/services/ModalStack.gd")
	_h.item()
	_h.expect(stack.contains("\"persistent\": bool(opts.get(\"persistent\", false))")
			and _chat_fn_body(stack, "func handle_back_request() -> bool:").contains("persistent"),
		"modal_persistent_not_honoured",
		"ModalStack 没有真正实现 persistent（返回键照样关得掉），维护遮罩形同虚设。")


func _case_chat_constants_match_backend() -> void:
	# 同上一条：同一个约定写在三种地方（Python / SQL / GDScript），分开改不会有任何症状。
	#   "dm"   —— 对不上的话推送全部掉进 RealtimeService 的「未知类型」分支：
	#             不报错，就是收不到，玩家只会觉得「对方的消息要重新打开才看得见」
	#   200 字 —— 客户端放行、服务端 400；或者反过来，客户端先截断了合法的长消息
	#   200 条 —— 客户端缓存与服务端存的对不上，重连补拉时会多出或少掉几条
	var svc := FileAccess.get_file_as_string("res://scripts/autoload/ChatService.gd")
	var routes := FileAccess.get_file_as_string("res://backend/app/routes/chat.py")
	var guard := FileAccess.get_file_as_string("res://backend/app/text_guard.py")
	var chat_py := FileAccess.get_file_as_string("res://backend/app/chat.py")
	var sql := FileAccess.get_file_as_string("res://database/007_chat.sql")
	var screen := FileAccess.get_file_as_string("res://scenes/menu/ChatScreen.gd")
	_h.item()
	for src in [svc, routes, guard, chat_py, sql, screen]:
		if str(src).is_empty():
			_h.fail("chat_source_unreadable",
				"读不到私聊相关的源文件（ChatService.gd / ChatScreen.gd / routes/chat.py / "
				+ "text_guard.py / chat.py / 007_chat.sql）")
			return

	_h.expect(routes.contains("DM_TYPE = \"dm\"") and svc.contains("const DM_TYPE := \"dm\""),
		"chat_dm_type_drift",
		"推送的消息类型两边不是同一个串了（routes/chat.py 的 DM_TYPE vs ChatService.DM_TYPE）。"
		+ "对不上的症状是推送收不到，而且不报错。")
	_h.expect(guard.contains("CHAT_MAX = 200") and svc.contains("const MAX_BODY_CHARS := 200")
			and sql.contains("char_length(body) between 1 and 200"),
		"chat_max_chars_drift",
		"私聊单条上限在 text_guard.CHAT_MAX / ChatService.MAX_BODY_CHARS / "
		+ "007 的 chat_body_length 三处不一致了。")
	_h.expect(chat_py.contains("KEEP_PER_CONVERSATION = 200")
			and svc.contains("const HISTORY_LIMIT := 200"),
		"chat_history_limit_drift",
		"每对保留条数 chat.KEEP_PER_CONVERSATION 与客户端 ChatService.HISTORY_LIMIT 对不上了。")
	# 输入框上限必须引用常量，不许写死一个数 —— 写死的那个数就是下一次漂移的起点。
	_h.expect(screen.contains("max_length = ChatService.MAX_BODY_CHARS"),
		"chat_input_limit_hardcoded",
		"ChatScreen 的输入框上限必须用 ChatService.MAX_BODY_CHARS，不能写死。")
	_case_world_constants_match_backend(svc, guard)


# 世界频道（批次 E，2026-09-27）：同一批约定又写在了 Python / SQL / GDScript 三种地方。
#   推送类型 / 订阅主题 —— 对不上：推送落进「未知类型」或者服务器根本不认这个主题，不报错，就是收不到
#   100 字 / 8 秒 —— 客户端放行、服务器拒；或者客户端的倒数和服务器的 CD 对不上，点了才被回「太快了」
#   举报的场合 / 原因 —— 对不上：客户端发出去的服务器不认，举报一直 400
func _case_world_constants_match_backend(svc: String, guard: String) -> void:
	var world := FileAccess.get_file_as_string("res://backend/app/world_chat.py")
	var realtime := FileAccess.get_file_as_string("res://backend/app/realtime.py")
	var reports := FileAccess.get_file_as_string("res://backend/app/reports.py")
	var sql := FileAccess.get_file_as_string("res://database/019_world_chat.sql")
	var account := FileAccess.get_file_as_string("res://scripts/autoload/AccountManager.gd")
	var panel := FileAccess.get_file_as_string("res://scenes/menu/WorldChatPanel.gd")
	_h.item()
	for src in [world, realtime, reports, sql, account, panel]:
		if str(src).is_empty():
			_h.fail("world_source_unreadable",
				"读不到世界频道相关的源文件（world_chat.py / realtime.py / reports.py / 019_world_chat.sql / "
				+ "AccountManager.gd / WorldChatPanel.gd）")
			return
	_h.expect(world.contains("TOPIC = \"world\"") and world.contains("PUSH_TYPE = \"world\"")
			and world.contains("HIDE_TYPE = \"world_hide\"") and realtime.contains("TOPICS = frozenset({\"world\"})")
			and svc.contains("const WORLD_TOPIC := \"world\"") and svc.contains("const WORLD_TYPE := \"world\"")
			and svc.contains("const WORLD_HIDE_TYPE := \"world_hide\""),
		"world_push_type_drift",
		"世界频道的订阅主题 / 推送类型两边不是同一个串了（world_chat.py、realtime.TOPICS vs ChatService.WORLD_*）。")
	_h.expect(guard.contains("WORLD_MAX = 100") and svc.contains("const WORLD_MAX_CHARS := 100")
			and sql.contains("char_length(body) between 1 and 100"),
		"world_max_chars_drift",
		"世界频道单条上限在 text_guard.WORLD_MAX / ChatService.WORLD_MAX_CHARS / 019 的 world_body_length 三处不一致了。")
	_h.expect(world.contains("COOLDOWN_SEC = 8.0") and svc.contains("const WORLD_COOLDOWN_SEC := 8.0"),
		"world_cooldown_drift",
		"世界频道 CD 在 world_chat.COOLDOWN_SEC 与 ChatService.WORLD_COOLDOWN_SEC 对不上了 —— "
		+ "按钮倒数完了点下去仍被服务器回「发得太快了」，或者白等。")
	_h.expect(panel.contains("max_length = ChatService.WORLD_MAX_CHARS"), "world_input_limit_hardcoded",
		"WorldChatPanel 的输入框上限必须用 ChatService.WORLD_MAX_CHARS，不能写死。")
	var ctx := RegEx.create_from_string("CONTEXTS = \\(([^)]*)\\)").search(reports)
	var why := RegEx.create_from_string("REASONS = \\(([^)]*)\\)").search(reports)
	_h.expect(ctx != null and why != null
			and ctx.get_string(1).replace(" ", "") == "\"world\",\"profile\",\"dm\",\"match\""
			and why.get_string(1).replace(" ", "") == "\"abuse\",\"ads\",\"cheat\",\"name\",\"other\""
			and account.contains("const REPORT_CONTEXTS := [\"world\", \"profile\", \"dm\", \"match\"]")
			and account.contains("const REPORT_REASONS := [\"abuse\", \"ads\", \"cheat\", \"name\", \"other\"]"),
		"report_codes_drift",
		"举报的场合 / 原因在 reports.py（CONTEXTS / REASONS）与 AccountManager.REPORT_* 对不上了。")
	# 世界频道只在页签开着时订阅：关页签、离开聊天界面都要退订（否则对局里也一直收推送）。
	_h.expect(panel.contains("ChatService.close_world()") and panel.contains("await ChatService.open_world()"),
		"world_subscription_not_scoped",
		"WorldChatPanel 必须在露出来时 open_world()、藏起来 / 离开时 close_world()。")


# --- 9. 🔴 令牌续期接上了 --------------------------------------------------------

func _case_token_refresh_wired() -> void:
	# access token 一小时过期。续期断掉的症状是「开着游戏满一小时，聊天、好友、在线状态
	# 一起开始失败」，而且只在长时间游玩时出现 —— 本机调试几乎撞不到。
	var am := FileAccess.get_file_as_string("res://scripts/autoload/AccountManager.gd")
	var rt := FileAccess.get_file_as_string("res://scripts/autoload/RealtimeService.gd")
	_h.item()
	if am.is_empty() or rt.is_empty():
		_h.fail("refresh_source_unreadable", "读不到 AccountManager.gd 或 RealtimeService.gd")
		return
	# 401 之后只重试一次：重试那一趟必须带 allow_refresh=false，否则续期失败时会无限递归。
	_h.expect(am.contains("return await _request(method, path, payload, authed, false)"),
		"refresh_retry_unbounded",
		"AccountManager._request 收到 401 后的重试必须传 allow_refresh=false（只重试一次）。")
	# 到期判断必须用墙钟：手机切后台时引擎不跑帧，Timer 跟着停，回来时令牌早过期了。
	_h.expect(am.contains("Time.get_unix_time_from_system() >= _token_expires_at"),
		"refresh_not_wall_clock",
		"令牌到期判断必须用墙钟（Time.get_unix_time_from_system），不能用 Timer。")
	# WebSocket 建连前先保证令牌够新 —— 否则断线重连会拿着过期令牌永远握手失败。
	_h.expect(rt.contains("await AccountManager.ensure_fresh_token()"),
		"realtime_stale_token",
		"RealtimeService._open 建连前必须先 AccountManager.ensure_fresh_token()。")


# --- 10. 私聊入口接上了 -----------------------------------------------------------

func _case_chat_entry_wired() -> void:
	# 同 friends_check 里「朋友」按钮那一条：按钮还连着「敬请期待」的话，
	# 整个私聊根本进不去 —— 而这不会报错。
	var menu_src := FileAccess.get_file_as_string("res://scenes/menu/MainMenu.gd")
	var main_src := FileAccess.get_file_as_string("res://scenes/main/Main.gd")
	_h.item()
	if menu_src.is_empty() or main_src.is_empty():
		_h.fail("entry_source_unreadable", "读不到 MainMenu.gd 或 Main.gd")
		return
	_h.expect(menu_src.contains("Vector2(24, 440), Vector2(145, 130), _emit_chat"),
		"chat_menu_button_not_wired",
		"主菜单「聊天」按钮没接到 _emit_chat（还连着 _show_coming_soon？）")
	_h.expect(main_src.contains("_menu.chat_requested.connect(_show_chat_screen)"),
		"chat_route_missing", "Main._show_menu 没把 chat_requested 接到 _show_chat_screen")
	_h.expect(main_src.contains("\t_install_realtime()"), "realtime_not_installed",
		"Main._ready 没调 _install_realtime() —— WebSocket 永远不会连，私聊收不到推送。")


# --- 11. 🔴 自由文字（批次 D）：不许自报座位号，③ 必须自己再校验一遍 ----------------

func _case_text_submit_rpc_has_no_slot_param() -> void:
	_h.item()
	var src := FileAccess.get_file_as_string(NETWORK_SERVICE_PATH)
	if src.is_empty():
		_h.fail("network_service_unreadable", "读不到 %s" % NETWORK_SERVICE_PATH)
		return
	# 同第 1 条：座位号一律由服务端从 sender 反查。带 slot = 开放「以队友的名义说话」。
	var expected := "func _rpc_team_chat_text_submit(text: String, team_only: bool) -> void:"
	_h.expect(src.contains(expected), "chat_text_submit_signature_changed",
		"`_rpc_team_chat_text_submit` 的签名变了。它必须**只收 text 和 team_only**，座位号由服务端从 "
		+ "sender 反查。期望：%s" % expected)
	# 限流必须调到，且必须是软限（不计 strike），同 chat_phrase。
	_h.expect(src.contains("_rate_ok(sender, \"chat_text\", false)"),
		"chat_text_rate_limit_not_called",
		"服务端的 `_rpc_team_chat_text_submit` 必须调 `_rate_ok(sender, \"chat_text\", false)`。")
	_h.expect(RateLimitService.LIMITS.has("chat_text"), "chat_text_rate_limit_missing",
		"RateLimitService.LIMITS 里没有 chat_text —— allow() 会静默退回默认额度 20。")
	# 权威校验在 ③：客户端发之前那一道，改包的客户端可以不过。
	# 只看这个函数体（到下一个 @rpc 为止），不看整个文件 —— 整个文件里别处也调了
	# ChatText.clean，整文件 contains 会被那些调用满足，这条断言就成了摆设。
	var start := src.find(expected)
	var stop := src.find("\n@rpc(", start + expected.length())
	var body := src.substr(start, stop - start) if start >= 0 and stop > start else ""
	_h.expect(body.contains("ChatText.clean("), "chat_text_server_not_cleaning",
		"`_rpc_team_chat_text_submit` 转发之前必须自己调 ChatText.clean() —— "
		+ "只靠客户端校验等于没有校验。")


func _case_chat_text_rules() -> void:
	# ChatText 是客户端与 ③ 共用的那一道。每条都对应一种「不报错、只是显示坏」的失败。
	var cases := [
		["第一行\n第二行", "第一行 第二行", "换行没有压成空格"],
		["  两头  空白  ", "两头 空白", "首尾与连续空白没有规范化"],
		[char(0x1F468) + char(0x200D) + char(0x1F469), char(0x1F468) + char(0x1F469), "ZWJ 没有去掉"],
		["a" + char(0x200B) + "b", "", "零宽空格没有被拒"],
		["abc" + char(0x202E) + "def", "", "双向覆写没有被拒"],
		["a" + char(0x0301) + char(0x0301) + char(0x0301), "", "Zalgo（连续组合符）没有被拒"],
		["a" + char(0x0007), "", "控制字符没有被拒"],
		["   ", "", "全空白没有被拒"],
		["字".repeat(ChatText.MAX_CHARS), "字".repeat(ChatText.MAX_CHARS), "正好上限的长度被误拒"],
		["字".repeat(ChatText.MAX_CHARS + 1), "", "超长没有被拒"],
		["加我微信 abc123", "加我微信 abc123", "联系方式被拦了（房间聊天与私聊一样，不拦引流）"],
	]
	for c in cases:
		var got := ChatText.clean(str(c[0]))
		_h.expect(got == str(c[1]), "chat_text_rule_broken", "%s：输入 %s，得到 %s，期望 %s"
			% [str(c[2]), JSON.stringify(str(c[0])), JSON.stringify(got), JSON.stringify(str(c[1]))])
	# 原始长度上界：一个巨长的串必须在逐字符扫描之前就被拒（常数级步数）。
	_h.expect(not ChatText.problem("x".repeat(ChatText.MAX_RAW_CHARS + 1)).is_empty(),
		"chat_text_raw_cap_missing", "超过 MAX_RAW_CHARS 的原始串没有被直接拒绝。")
	# 输入框上限必须引用常量（同私聊那一条）。
	var bar := FileAccess.get_file_as_string("res://ui/components/ChatInputBar.gd")
	_h.expect(bar.contains("max_length = ChatText.MAX_CHARS"), "chat_text_input_limit_hardcoded",
		"ChatInputBar 的输入框上限必须用 ChatText.MAX_CHARS，不能写死。")


# --- 0. 🔴 加 @rpc 方法必须顶协议号 --------------------------------------------

func _case_rpc_count_pinned() -> void:
	# **2026-09-10 实测踩过**：本系统加了两个 @rpc 方法却没顶
	# NETWORK_PROTOCOL_VERSION，客户端连线上服务器时直接刷
	#     process_simplify_path: The rpc node checksum failed.
	#     Make sure to have the same methods on both nodes. Node path: NetworkService
	# 这条错误本身还不是最要命的 —— 它背后的事实是两端方法表已经不一致，
	# 而那意味着**方法编号错位、RPC 可能被派发到别的方法上**（v17 注释）。
	# 方法表不一致时联机行为是未定义的，不要靠观察症状判断"是不是还能用"。
	#
	# NetworkConfig 的 v17 注释早就写过同一条（"加 @rpc 方法会平移整套 RPC 的
	# wire ID"），v18 那格更是"补顶的"。踩过三次的东西该由断言挡着，不该靠记性。
	#
	# 这条只要求「数量变了就必须顶号」。顶号之后**还要重新打包部署战斗服务器**，
	# 那一步机器验不了 —— 服务器启动日志里的 `server started protocol=N` 才是证据。
	_h.item()
	var src := FileAccess.get_file_as_string(NETWORK_SERVICE_PATH)
	if src.is_empty():
		_h.fail("network_service_unreadable", "读不到 %s" % NETWORK_SERVICE_PATH)
		return
	var count := 0
	for line in src.split("\n"):
		if line.begins_with("@rpc("):
			count += 1
	var protocol := int(NetworkConfig.NETWORK_PROTOCOL_VERSION)
	if count != PINNED_RPC_COUNT:
		_h.expect(protocol != PINNED_RPC_PROTOCOL,
			"rpc_added_without_protocol_bump",
			"NetworkService 的 @rpc 方法数变了（%d -> %d），但 NETWORK_PROTOCOL_VERSION "
				% [PINNED_RPC_COUNT, count]
			+ "还是 %d。旧服务器与新客户端的 scene cache 校验会失败，" % protocol
			+ "方法编号会错位，两端的方法表不一致时行为未定义。请顶协议号、把 PINNED_RPC_COUNT / "
			+ "PINNED_RPC_PROTOCOL / PINNED_RPC_SIGNATURES 一起改成新值，**并重新打包部署战斗服务器**。")
		return
	# 数量没变、签名变了（2026-09-14 聊天加 team_only 就是这种）：方法编号不会错位，
	# 但两端版本不一致时参数个数对不上，收方直接丢掉这条 RPC —— 一样是静默失效。
	_h.item()
	var digest := _rpc_signature_digest(src)
	if not _h.expect(not digest.is_empty(), "rpc_signature_unparseable",
			"有 @rpc 的下一行不是「func 方法名(参数…)」—— 读不出签名，指纹这条就挡不住改参数。"
			+ "把 @rpc 单独放一行、紧跟 func，或者改 _rpc_signature_digest。"):
		return
	if digest == PINNED_RPC_SIGNATURES:
		return
	_h.expect(protocol != PINNED_RPC_PROTOCOL,
		"rpc_signature_changed_without_protocol_bump",
		("NetworkService 的 @rpc 签名变了（指纹 %s -> %s），但 NETWORK_PROTOCOL_VERSION 还是 %d。"
			+ "两端版本不一致时参数对不上，RPC 会被直接丢掉。请顶协议号、把 PINNED_RPC_PROTOCOL / "
			+ "PINNED_RPC_SIGNATURES 改成新值，**并重新打包部署战斗服务器**。")
			% [PINNED_RPC_SIGNATURES, digest, protocol])


# 每个 @rpc 方法归一成「@rpc 配置 | 方法名(参数类型,…)」，排序后取 SHA-256 前 16 位。
# 参数只改名字不算（线上不传名字）；加减参数、改类型、改 @rpc 配置都算。
# 排序：只关心有哪些方法，不关心它们在文件里的先后。
func _rpc_signature_digest(src: String) -> String:
	var lines := src.split("\n")
	var head := RegEx.create_from_string("^func\\s+(\\w+)\\s*\\(([^)]*)\\)")
	var sigs := PackedStringArray()
	for i in lines.size():
		if not lines[i].begins_with("@rpc("):
			continue
		# 签名可能折成几行（_rpc_team_replay_chunk 就是）：接着往下拼，直到参数表的右括号出现。
		var text := ""
		var j := i + 1
		while j < lines.size() and j <= i + 6:
			text += " " + lines[j].strip_edges()
			if text.contains(")"):
				break
			j += 1
		var m: RegExMatch = head.search(text.strip_edges())
		if m == null:
			# 读不出签名就不给指纹：否则这一条永远算成同一个值，它的参数怎么改指纹都不变。
			return ""
		var types := PackedStringArray()
		for param in m.get_string(2).split(",", false):
			var decl := param.split("=")[0]
			types.append(decl.get_slice(":", 1).strip_edges() if decl.contains(":") else "Variant")
		sigs.append("%s|%s(%s)" % [lines[i].strip_edges(), m.get_string(1), ",".join(types)])
	sigs.sort()
	return "\n".join(sigs).sha256_text().left(16)


# --- 1. 🔴 客户端不许自报座位号 ------------------------------------------------

func _case_submit_rpc_has_no_slot_param() -> void:
	_h.item()
	var src := FileAccess.get_file_as_string(NETWORK_SERVICE_PATH)
	if src.is_empty():
		_h.fail("network_service_unreadable", "读不到 %s" % NETWORK_SERVICE_PATH)
		return
	# 源码断言而不是反射：反射拿不到参数名，而这条要挡的正是「多了一个叫 slot
	# 的参数」。同 backend 那条钉着 optional_claims 里不许出现 raise 的 AST 断言。
	var expected := "func _rpc_team_chat_submit(phrase_id: int, team_only: bool) -> void:"
	_h.expect(src.contains(expected), "chat_submit_signature_changed",
		"`_rpc_team_chat_submit` 的签名变了。它必须**只收 phrase_id 和 team_only**：座位号一律由"
		+ "服务端从 sender 反查（peer_slot[sender]）。让客户端带 slot 就是开放"
		+ "「以队友的名义说话」，收到的人没有任何东西能让他起疑。期望：%s" % expected)

	_h.item()
	# 服务端那一跳必须限流，且必须是软限（不计 strike）。漏掉限流的历史踩法见
	# NetworkService 里 prep_mercs 那条注释：「配置表里明明有这一项，只是从来没人调过」。
	_h.expect(src.contains("_rate_ok(sender, \"chat_phrase\", false)"),
		"chat_rate_limit_not_called",
		"服务端的 `_rpc_team_chat_submit` 必须调 `_rate_ok(sender, \"chat_phrase\", false)`。"
		+ "配置表里有额度但没人调它 = 限流根本没生效，且这件事不会有任何症状。")


# --- 2. 🔴 短语 id 集合被钉死 --------------------------------------------------

func _case_ids_frozen() -> void:
	_h.item()
	var actual: Array = ChatPhrases.PHRASES.keys()
	actual.sort()
	_h.expect(actual == EXPECTED_IDS, "phrase_ids_changed",
		"短语 id 集合变了。期望 %s，实际 %s。如果这是有意的追加/删除，"
		% [EXPECTED_IDS, actual]
		+ "同步改 tools/chat_check.gd 的 EXPECTED_IDS；如果是把某个 id 指向了另一句话，"
		+ "**那是不允许的** —— 旧客户端发的同一个 id 会在新表里变成另一句话。")


# --- 3. 表结构 ----------------------------------------------------------------

func _case_table_shape() -> void:
	for phrase_id in ChatPhrases.PHRASES.keys():
		_h.item()
		var ok := typeof(phrase_id) == TYPE_INT and int(phrase_id) > 0
		if not ok:
			_h.fail("phrase_id_not_positive_int", "短语 id 必须是正整数，实际 %s" % [phrase_id])
			continue
		var entry: Variant = ChatPhrases.PHRASES[phrase_id]
		if typeof(entry) != TYPE_DICTIONARY:
			_h.fail("phrase_entry_not_dict", "短语 %d 的条目不是字典" % int(phrase_id))
			continue
		var d: Dictionary = entry
		var missing: Array[String] = []
		for key in ["zh", "en", "group"]:
			if not d.has(key) or str(d[key]).strip_edges().is_empty():
				missing.append(key)
		_h.expect(missing.is_empty(), "phrase_entry_incomplete",
			"短语 %d 缺字段 %s。缺 en 的后果是英文环境下显示空白，"
			% [int(phrase_id), str(missing)]
			+ "而空白在界面上看着像「这条消息没内容」，不像一个配置错误。")


func _case_groups_cover_every_id() -> void:
	# 每个 id 都必须落在 GROUP_ORDER 的某个组里，否则它在表里存在、能被发送，
	# 但**永远不会出现在选择面板上** —— 一条谁也点不到的短语，没有任何症状。
	var covered: Array = []
	for group in ChatPhrases.GROUP_ORDER:
		for phrase_id in ChatPhrases.ids_in_group(group):
			covered.append(int(phrase_id))
	covered.sort()
	var all_ids: Array = ChatPhrases.PHRASES.keys()
	all_ids.sort()
	_h.item()
	_h.expect(covered == all_ids, "phrase_group_orphan",
		"有短语不属于 GROUP_ORDER 里的任何一组（面板上点不到，但仍然能被发送）。"
		+ "分组覆盖 %s，全表 %s" % [covered, all_ids])

	for group in ChatPhrases.GROUP_ORDER:
		_h.item()
		_h.expect(not ChatPhrases.ids_in_group(group).is_empty(), "phrase_group_empty",
			"分组 %s 是空的 —— 面板上会出现一个没有内容的分隔标题。" % group)
		_h.item()
		_h.expect(not ChatPhrases.group_title(group).is_empty(), "phrase_group_untitled",
			"分组 %s 在 GROUP_TITLES 里没有标题。" % group)


func _case_group_order_stable() -> void:
	# 升序是刻意的：顺序不稳定会让面板每次打开时按钮跳位，
	# 而玩家是靠肌肉记忆点这些按钮的。
	for group in ChatPhrases.GROUP_ORDER:
		_h.item()
		var ids: Array = ChatPhrases.ids_in_group(group)
		var sorted_ids: Array = ids.duplicate()
		sorted_ids.sort()
		_h.expect(ids == sorted_ids, "phrase_group_unsorted",
			"ids_in_group(%s) 不是升序：%s" % [group, ids])


# --- 4. 协议层的门 -------------------------------------------------------------

func _case_is_valid_id_rejects_junk() -> void:
	# 来路是网络。这些值必须被拒，且必须在常数级步数内被拒
	# （同 NetProtocol.gd 顶部那条）。
	for bad in [0, -1, -99999, 999999, 13, 2147483647]:
		_h.item()
		_h.expect(not ChatPhrases.is_valid_id(bad), "is_valid_id_accepted_junk",
			"is_valid_id(%d) 应该返回 false" % bad)
	for good in ChatPhrases.PHRASES.keys():
		_h.item()
		_h.expect(ChatPhrases.is_valid_id(int(good)), "is_valid_id_rejected_real",
			"is_valid_id(%d) 应该返回 true" % int(good))


func _case_text_empty_for_bad_id() -> void:
	for bad in [0, -1, 13, 999999]:
		_h.item()
		_h.expect(ChatPhrases.text(bad).is_empty(), "text_returned_placeholder",
			"text(%d) 必须返回**空串**，不能返回「未知短语」这类占位符 —— " % bad
			+ "占位符会让一个协议错误在界面上长得像一条正常消息，于是没人会去查。")
	for good in ChatPhrases.PHRASES.keys():
		_h.item()
		_h.expect(not ChatPhrases.text(int(good)).is_empty(), "text_empty_for_real_id",
			"text(%d) 不该是空串" % int(good))


# --- 5. 🔴 限流配置 ------------------------------------------------------------

func _case_rate_limit_entry_exists() -> void:
	_h.item()
	_h.expect(RateLimitService.LIMITS.has("chat_phrase"), "chat_rate_limit_missing",
		"RateLimitService.LIMITS 里必须有 \"chat_phrase\"。删掉它不会报错 —— "
		+ "`allow()` 对未知 action 用默认额度 20，等于把 5 悄悄放宽成 20。")
	if not RateLimitService.LIMITS.has("chat_phrase"):
		return
	_h.item()
	var limit := int(RateLimitService.LIMITS["chat_phrase"])
	# 上下界都要有：太小会把正常连点限掉，太大等于没限。
	_h.expect(limit >= 3 and limit <= 12, "chat_rate_limit_out_of_range",
		"chat_phrase 额度 %d 落在 [3,12] 之外（窗口 %.0f 秒）。"
		% [limit, RateLimitService.WINDOW_SEC]
		+ "太小会把正常连点限掉，太大等于没限。")


func _case_rate_limit_is_soft() -> void:
	# 行为用例：连续超限**不能**触发踢人。
	# 这条比源码断言硬 —— 它验的是 RateLimitService 真的把 count_strike=false 当回事。
	_h.item()
	var kicked: Array[int] = []
	var service := RateLimitService.new()
	service.configure(
		func() -> float: return 100.0,
		func(_m: String) -> void: pass,
		func(peer: int) -> void: kicked.append(peer))
	var limit := int(RateLimitService.LIMITS.get("chat_phrase", 5))
	# 打到额度的十倍，远超 STRIKES_BEFORE_KICK
	for i in (limit * 10):
		service.allow(7, "chat_phrase", false)
	_h.expect(kicked.is_empty(), "chat_rate_limit_kicks",
		"聊天限流把 peer 踢下线了（kicked=%s）。刷屏是烦人，不是攻击 —— " % [kicked]
		+ "对局中被踢的代价是整局崩掉。超限的正确后果只是这一条不转发。")


# --- 6. 两个 UI 入口 -----------------------------------------------------------

func _case_ui_scripts_parse() -> void:
	# 看着平淡，但这是本门禁里唯一能抓到「UI 层写出语法错误」的断言。
	# GDScript 解析错误在 headless 下只打一行 SCRIPT ERROR：既不是 PASS 也不是 FAIL，
	# 是**没有结果**（docs/CHECKS.md 记过这个踩法 —— Godot 会直接挂住）。
	# 这两个文件都不会被 autoload 拉起来，不显式 load 一次就没有任何东西验过它们。
	for path in [
		"res://scenes/menu/Team3v3Lobby.gd",
		"res://scenes/prep/PrepUI.gd",
		"res://scenes/prep/PrepScreen.gd",
		"res://scripts/autoload/RealtimeService.gd",
		"res://scripts/autoload/ChatService.gd",
		"res://scenes/menu/ChatScreen.gd",
		"res://scenes/menu/FriendsScreen.gd",
		"res://scenes/menu/MainMenu.gd",
		"res://scripts/multiplayer/ChatText.gd",
		"res://scripts/multiplayer/RoomChatLog.gd",
		"res://ui/components/ChatInputBar.gd",
		"res://scenes/menu/WorldChatPanel.gd",
		"res://ui/components/ReportDialog.gd",
		"res://scenes/menu/ProfileScreen.gd",
	]:
		_h.item()
		# 🔴 判据是 `can_instantiate()`，**不是 `load() != null`**。
		# 实测（2026-09-10）：脚本有解析错误时 load() 照样返回一个非 null 的
		# GDScript 对象，于是 `!= null` 那版断言在引擎已经打了
		# "Parse Error" 的同一次运行里报了 PASS —— 正是 CHECKS.md 要消灭的
		# 「红日志、绿结果」。解析失败的脚本无法实例化，这个判据才咬得住。
		var script := load(path) as Script
		_h.expect(script != null and script.can_instantiate(), "ui_script_load_failed",
			"解析或加载失败：%s（看同一次运行的 stderr 里那行 Parse Error）" % path)


func _case_prep_log_ignores_mouse() -> void:
	_h.item()
	var src := FileAccess.get_file_as_string("res://scenes/prep/PrepUI.gd")
	if src.is_empty():
		_h.fail("prep_ui_unreadable", "读不到 PrepUI.gd")
		return
	# 9.30：用户要求固定聊天区可上翻，记录区应接收拖动；文字自身不截获输入。
	_h.expect(_chat_fn_body(src, "func _chat_record_label(text: String, color: Color, align: HorizontalAlignment) -> Label:")
		.contains("MOUSE_FILTER_IGNORE") and src.contains("FloatingChatScroll.gd"),
		"prep_chat_scroll_input", "文字不挡滚动，由聊天滚动容器处理输入")

	_h.item()
	# 连接必须显式断开：NetworkService 是 autoload，活得比场景久。
	_h.expect(FileAccess.get_file_as_string("res://scenes/prep/PrepScreen.gd")
			.contains("_teardown_chat_entry()"),
		"prep_chat_not_disconnected",
		"PrepScreen._exit_tree 必须调 _teardown_chat_entry()。")


# --- 12. 最长的一条消息在两个聊天框里都放得下、不被截断（批次 D）--------------------
#
# 备战期第一版给消息 Label 设了 max_lines_visible = 2：24 字昵称 + 40 字在 352 宽里要
# 4 行，后半截被悄悄吞掉 —— 读的人只看到半句话，还不知道少了。现在按折行后的合计行数
# 整条移走旧消息（PrepUI._push_chat_line）。这里钉住：
#   ① 不许再用 max_lines_visible 截断；
#   ② 最坏的一条（昵称上限 + 自由文字上限）单独放得进两个框：备战期的行数预算、大厅的 4 行。
#      放不进的话，备战期那个 while 永远留着最新一条、照样超高；大厅会把开头的说话人挤出去。
# 改昵称上限、自由文字上限、字号或框宽的人，会在这里第一时间知道版面装不下了。

func _case_longest_message_fits() -> void:
	# 固定历史区允许消息超出一屏，通过滚动阅读；不能再要求删掉旧行来塞进一屏。
	var prep = load("res://scenes/prep/PrepUI.gd").new()
	var lobby = load("res://scenes/menu/Team3v3Lobby.gd").new()
	var longest := "字".repeat(24) + "：" + "字".repeat(ChatText.MAX_CHARS)
	for label: Label in [prep._chat_record_label(longest, Color.WHITE, HORIZONTAL_ALIGNMENT_LEFT),
			lobby._record_label(longest, Color.BLACK, HORIZONTAL_ALIGNMENT_LEFT)]:
		_h.item()
		_h.expect(label.text == longest and label.max_lines_visible == -1
			and label.autowrap_mode == TextServer.AUTOWRAP_WORD_SMART,
			"history_complete_message", "长昵称和完整消息自动换行，不裁掉行数")
		label.free()
	prep.free()
	lobby.free()


# --- 13. 客户端节流必须比服务端限流更严（批次 D）--------------------------------
#
# 服务端 chat_text 是固定窗口 10 秒 3 条、超了静默丢弃。客户端最小间隔 × 3 必须 ≥ 10，
# 否则客户端放行的第 4 条会落在同一个窗口里被丢掉，发送者只看到那句话凭空消失。
# 第一版就是 3 秒（0 / 3 / 6 / 9 秒四条）。

func _case_text_client_interval_within_server_limit() -> void:
	_h.item()
	var interval := float(NetworkService.TEXT_SEND_MIN_INTERVAL_SEC)
	var limit := int(RateLimitService.LIMITS.get("chat_text", 0))
	_h.expect(interval * limit >= RateLimitService.WINDOW_SEC, "text_interval_looser_than_server",
		"客户端每 %.1f 秒放行一条，而服务端每 %.0f 秒只收 %d 条 —— 客户端放行的消息会被服务端静默丢弃。"
			% [interval, RateLimitService.WINDOW_SEC, limit])


# --- 14. 🔴 聊天范围（2026-09-14）：「仅队友」的消息敌方永远收不到 ----------------------
#
# 收件人由 ③ 算（NetworkService.chat_recipients），不是「都发过去、客户端不显示」——
# 那样改过的客户端就能看到对面的队内聊天。这里钉住：
#   ① 收件人函数本身：同队 / 全房 / 包括发送者 / 没座位的人谁都发不到
#   ② ③ 的两条提交 RPC 真的按它转；本地房主模式也不再整房广播
#   ③ 界面：备战期默认仅队友、发送时带上开关；大厅只发全部

func _case_chat_scope_routing() -> void:
	var peer_slot := {11: 0, 12: 1, 13: 2, 21: 3, 22: 4, 23: 5}
	var room := {"peer_slot": peer_slot}
	_h.item()
	var red_team := NetworkService.chat_recipients(room, 0, true)
	_h.expect(_same_peer_set(red_team, [11, 12, 13]), "chat_team_recipients_wrong",
		"红方 0 号位发「仅队友」应只转给 11、12、13（含自己），实际 %s" % str(red_team))
	var blue_team := NetworkService.chat_recipients(room, 4, true)
	_h.expect(_same_peer_set(blue_team, [21, 22, 23]), "chat_team_recipients_wrong",
		"蓝方 4 号位发「仅队友」应只转给 21、22、23（含自己），实际 %s" % str(blue_team))
	var everyone := NetworkService.chat_recipients(room, 3, false)
	_h.expect(_same_peer_set(everyone, [11, 12, 13, 21, 22, 23]), "chat_all_recipients_wrong",
		"发「全部」应转给房间里所有人（含自己），实际 %s" % str(everyone))

	_h.item()
	var leaked: Array[String] = []
	for sender_slot in NetworkService.TEAM_SLOTS:
		for peer in NetworkService.chat_recipients(room, sender_slot, true):
			var receiver_slot := int(peer_slot[peer])
			if GameConstants.team_of_slot(receiver_slot) != GameConstants.team_of_slot(sender_slot):
				leaked.append("%d->%d" % [sender_slot, receiver_slot])
	_h.expect(leaked.is_empty(), "chat_team_only_leaks_to_enemy",
		"「仅队友」的消息转到了敌方座位：%s" % str(leaked))
	_h.expect(NetworkService.chat_recipients(room, -1, false).is_empty()
			and NetworkService.chat_recipients({}, 0, false).is_empty(),
		"chat_unseated_sender_relayed", "没有座位的 peer 发的、或房间里没有 peer_slot 时，谁都不该收到")

	_h.item()
	var src := FileAccess.get_file_as_string(NETWORK_SERVICE_PATH)
	for header in ["func _rpc_team_chat_submit(phrase_id: int, team_only: bool) -> void:",
			"func _rpc_team_chat_text_submit(text: String, team_only: bool) -> void:"]:
		var body := _chat_fn_body(src, header)
		_h.expect(body.contains("chat_recipients(room, slot, team_only)"), "chat_submit_not_scoped",
			"%s 必须按 chat_recipients(room, slot, team_only) 转发" % header)
		_h.expect(not body.contains("\"peer_slot\", {}) as Dictionary).keys()"), "chat_submit_broadcasts_room",
			"%s 里又出现了整房遍历 —— 范围会被绕过" % header)
	_h.expect(src.contains("func _rpc_team_chat(slot: int, phrase_id: int, team_only: bool) -> void:")
			and src.contains("func _rpc_team_chat_text(slot: int, text: String, team_only: bool) -> void:"),
		"chat_relay_signature_changed", "下行两条聊天 RPC 必须带 team_only（收到的人要知道这条是不是只发给了队友）")
	_h.expect(not src.contains("_rpc_team_chat.rpc(") and not src.contains("_rpc_team_chat_text.rpc("),
		"chat_host_broadcasts_room",
		"本地房主模式不能再用 .rpc() 整房广播聊天，要走 _host_chat_peers（同一条范围规则）")

	_h.item()
	var prep := FileAccess.get_file_as_string("res://scenes/prep/PrepUI.gd")
	_h.expect(prep.contains("var _chat_team_only := true"), "prep_chat_default_not_team",
		"备战期聊天必须默认「仅队友」（2026-09-14 定）")
	_h.expect(_chat_fn_body(prep, "func _send_chat_phrase(phrase_id: int) -> void:")
			.contains("team_send_phrase(phrase_id, _chat_team_only)"),
		"prep_phrase_scope_not_sent", "备战期发短语时没有带上范围开关")
	# 2026-11-30 聊天表情：打字与表情共用一个输入条，发送挪进了 _present_chat_input（「打字」与
	# 「表情」两个入口都走它）。两条都要带范围开关 —— 表情漏带的话，备战期发的表情默认全房间、对面也看得到。
	_h.expect(_chat_fn_body(prep, "func _open_text_input() -> void:").contains("_present_chat_input(")
			and _chat_fn_body(prep, "func _present_chat_input(sticker_first: bool) -> void:")
			.contains("team_send_text(text, _chat_team_only)"),
		"prep_text_scope_not_sent", "备战期打字发送时没有带上范围开关")
	_h.expect(_chat_fn_body(prep, "func _present_chat_input(sticker_first: bool) -> void:")
			.contains("team_send_sticker(sticker_id, _chat_team_only)"),
		"prep_sticker_scope_not_sent", "备战期发表情时没有带上范围开关")
	var lobby := FileAccess.get_file_as_string("res://scenes/menu/Team3v3Lobby.gd")
	_h.expect(lobby.contains("NetworkService.team_send_phrase(phrase_id)")
			and lobby.contains("NetworkService.team_send_text(text)"),
		"lobby_chat_scope_changed", "大厅只发全部（2026-09-14 定）：大厅的发送调用不该带范围参数")


# --- 15. 房间 / 对局聊天记录（2026-09-27）------------------------------------------------
#
# 以前大厅的框只留 4 行、摆放界面的消息飘 6 秒、每回合重建就全没了，看战斗那段收到的直接丢。
# 现在一份记录挂在 NetworkService 上（RoomChatLog）。这里钉住几件不会报错、只会悄悄说错话的事：
#   ① 名字、是不是对方按**收到那一刻**记 —— 按座位现查会把旧消息算到新坐进来的人头上
#   ② 换房间 / 离开房间（reset）清掉；上限之外从最老的丢；「看过」按条记
#   ③ 界面只听记录（entry_added），不再各自听原始信号、各自现查名字

func _case_room_chat_log_entries() -> void:
	var profiles := {1: {"player_name": "小林"}, "4": {"player_name": "对面阿强"}}
	var me := {"player_name": "阿泰"}
	var mine := RoomChatLog.make_entry(0, 0, "我先存钱", true, 0, profiles, me, 2, false)
	var mate := RoomChatLog.make_entry(1, 5, "", true, 0, profiles, me, 2, false)
	var enemy := RoomChatLog.make_entry(4, 0, "你们稳了", false, 0, profiles, me, 2, false)
	var unnamed := RoomChatLog.make_entry(2, 0, "在吗", false, 0, profiles, me, 0, false)
	_h.item()
	_h.expect(str(mine.name) == "阿泰" and bool(mine.mine) and not bool(mine.enemy),
		"chat_log_self_name", "自己发的要用自己的资料名（team_seat_profiles 里没有自己），实际 %s" % str(mine))
	_h.expect(str(mate.name) == "小林" and not bool(mate.enemy) and int(mate.phrase_id) == 5
			and str(mate.text).is_empty(), "chat_log_mate_entry", "队友的短语记错了：%s" % str(mate))
	_h.expect(str(enemy.name) == "对面阿强" and bool(enemy.enemy), "chat_log_enemy_entry",
		"对面座位（字符串键的资料也要认）要记成对方：%s" % str(enemy))
	_h.expect(str(unnamed.name) == "席位C", "chat_log_seat_fallback",
		"没有名字的座位要用座位号顶着，实际「%s」" % str(unnamed.name))
	_h.item()
	_h.expect(RoomChatLog.make_entry(1, 9999, "", true, 0, profiles, me, 1, false).is_empty()
			and RoomChatLog.make_entry(1, 0, "", true, 0, profiles, me, 1, false).is_empty(),
		"chat_log_records_junk", "非法短语 id、空文字都不该进记录（text() 对非法 id 返回空串，同一条纪律）")
	_h.item()
	# 显示：大厅（round 0）不标范围；对局里只标例外。
	_h.expect(RoomChatLog.line_text(unnamed, false) == "席位C：在吗", "chat_log_lobby_tagged",
		"大厅阶段的记录不该带范围标记，实际「%s」" % RoomChatLog.line_text(unnamed, false))
	var mine_all := RoomChatLog.make_entry(0, 0, "看这边", false, 0, profiles, me, 3, false)
	_h.expect(RoomChatLog.line_text(enemy, false) == RoomChatLog.TAG_ENEMY + "对面阿强：你们稳了"
			and RoomChatLog.line_text(mine, false) == "阿泰：我先存钱"
			and RoomChatLog.line_text(mine_all, false) == RoomChatLog.TAG_ALL + "阿泰：看这边",
		"chat_log_line_tags", "对局里：队友频道不标，自己人发全部标【全部】，对面的人标【对方】")
	_h.expect(RoomChatLog.line_text(mate, false).ends_with("：" + ChatPhrases.text(5)),
		"chat_log_phrase_text", "短语要在显示时查表")
	_h.item()
	# 名字按收到那一刻记：之后座位换了人，记录不跟着变。
	var before := RoomChatLog.make_entry(1, 0, "我顶前排", true, 0, profiles, me, 1, false)
	profiles[1] = {"player_name": "新来的"}
	_h.expect(RoomChatLog.line_text(before, false) == "小林：我顶前排", "chat_log_name_not_snapshot",
		"座位换了人之后，旧消息还得算原来那个人说的")


func _case_room_chat_log_lifecycle() -> void:
	var chat_log := RoomChatLog.new()
	var emitted: Array = []
	chat_log.entry_added.connect(func(entry: Dictionary) -> void: emitted.append(int(entry.seq)))
	var me := {"player_name": "阿泰"}
	_h.item()
	for i in 3:
		chat_log.add(501, RoomChatLog.make_entry(1, 0, "第%d句" % i, true, 0, {}, me, 1, false))
	chat_log.add(501, {})
	_h.expect(chat_log.entries_for(501).size() == 3 and emitted.size() == 3 and chat_log.entries_for(777).is_empty(),
		"chat_log_add_wrong", "同一间房记 3 条（空的不记）；别的房间号看不到这间的")
	_h.item()
	_h.expect(chat_log.unseen_count(501) == 3, "chat_log_unseen_wrong", "新记的都算没看过")
	chat_log.mark_entry_seen(chat_log.entries_for(501)[2])
	_h.expect(chat_log.unseen_count(501) == 2, "chat_log_seen_cursor",
		"「看过」按条记：飘出来的新消息不能把之前没看过的（看战斗时收到的）也算成看过")
	chat_log.mark_all_seen()
	_h.expect(chat_log.unseen_count(501) == 0, "chat_log_mark_all", "翻开记录之后全部算看过")
	_h.item()
	chat_log.add(502, RoomChatLog.make_entry(1, 0, "新房间", true, 0, {}, me, 0, false))
	_h.expect(chat_log.entries_for(502).size() == 1 and chat_log.entries_for(501).is_empty(),
		"chat_log_room_switch", "进了另一间房要先清掉上一间的记录")
	_h.item()
	for i in RoomChatLog.MAX_ENTRIES + 5:
		chat_log.add(502, RoomChatLog.make_entry(1, 0, "刷%d" % i, true, 0, {}, me, 1, false))
	var kept := chat_log.entries_for(502)
	_h.expect(kept.size() == RoomChatLog.MAX_ENTRIES
			and str(kept[kept.size() - 1].text) == "刷%d" % (RoomChatLog.MAX_ENTRIES + 4),
		"chat_log_cap", "超过 %d 条从最老的丢，最新的一条要在" % RoomChatLog.MAX_ENTRIES)
	chat_log.clear()
	_h.expect(chat_log.entries_for(502).is_empty(), "chat_log_clear", "clear() 之后没有记录")


func _case_room_chat_log_wired() -> void:
	# 真走 NetworkService：两个收消息的信号都要进记录，看战斗那段收到的也要记、算没看过。
	var saved_room := NetworkService.team_room_id
	var saved_slot := NetworkService.team_local_slot
	var saved_profiles := NetworkService.team_seat_profiles.duplicate(true)
	var saved_phase := NetworkService.server_phase
	NetworkService.room_chat_log.clear()
	NetworkService.team_room_id = 90001
	NetworkService.team_local_slot = 0
	NetworkService.team_seat_profiles = {4: {"player_name": "对面阿强"}}
	NetworkService.server_phase = NetworkService.ROOM_BATTLE
	_h.item()
	NetworkService.team_chat_received.emit(4, 3, false)
	NetworkService.team_chat_text_received.emit(4, "看战斗时说的", false)
	var entries := NetworkService.room_chat_log.entries_for(90001)
	_h.expect(entries.size() == 2 and bool(entries[1].enemy) and int(entries[1].round) >= 1
			and str(entries[1].name) == "对面阿强" and NetworkService.room_chat_log.unseen_count(90001) == 2,
		"chat_log_not_fed", "NetworkService 收到的短语和文字都要进记录（对局中、算没看过），实际 %s" % str(entries))
	NetworkService.room_chat_log.clear()
	NetworkService.team_room_id = saved_room
	NetworkService.team_local_slot = saved_slot
	NetworkService.team_seat_profiles = saved_profiles
	NetworkService.server_phase = saved_phase

	_h.item()
	var src := FileAccess.get_file_as_string(NETWORK_SERVICE_PATH)
	_h.expect(_chat_fn_body(src, "func reset() -> void:").contains("room_chat_log.clear()"),
		"chat_log_not_cleared_on_leave", "NetworkService.reset()（离开房间 / 对局结束）必须清掉聊天记录")

	_h.item()
	var prep := FileAccess.get_file_as_string("res://scenes/prep/PrepUI.gd")
	var lobby := FileAccess.get_file_as_string("res://scenes/menu/Team3v3Lobby.gd")
	_h.expect(prep.contains("room_chat_log.entry_added.connect(_on_prep_chat_logged)")
			and _chat_fn_body(prep, "func _teardown_chat_entry() -> void:")
				.contains("room_chat_log.entry_added.disconnect(_on_prep_chat_logged)"),
		"prep_chat_log_not_wired", "摆放界面要听 room_chat_log.entry_added，并在 _teardown_chat_entry 里断开")
	_h.expect(lobby.contains("room_chat_log.entry_added.connect(_on_chat_logged)")
			and _chat_fn_body(lobby, "func _exit_tree() -> void:")
				.contains("room_chat_log.entry_added.disconnect(_on_chat_logged)"),
		"lobby_chat_log_not_wired", "大厅要听 room_chat_log.entry_added，并在 _exit_tree 里断开")
	for pair in [["PrepUI", prep], ["Team3v3Lobby", lobby]]:
		var body := str(pair[1])
		_h.expect(not body.contains("team_chat_received.connect") and not body.contains("team_chat_text_received.connect"),
			"chat_ui_bypasses_log",
			"%s 又直接听原始聊天信号了：名字会在显示时按座位现查，和记录里的对不上" % str(pair[0]))

	_h.item()
	# 透明备战区使用带描边的浅字；大厅羊皮纸上保留黑字。
	_h.expect(_chat_fn_body(prep, "func _chat_record_label(text: String, color: Color, align: HorizontalAlignment) -> Label:")
		.contains("font_outline_color") and _chat_fn_body(lobby, "func _append_record_row(entry: Dictionary) -> void:")
		.contains("Tokens.CHAT_INK"), "chat_text_readability", "透明背景文字描边，大厅使用黑字")



# --- 16. 世界频道：关着页签 / 断线时被删的消息（2026-09-28）------------------------------
#
# 用户报「网页后台删掉的世界发言，玩家那边要重上游戏才消失」。本机端到端复现：开着页签时删，
# 推送当场生效；**关着页签（或手机锁屏断线）时删**，那条删除推送收不到，重新打开页签 / 重连之后
# 客户端接着用旧缓存、只合并不删除，删掉的那条一直在。

func _case_world_cache_reconcile() -> void:
	var cached: Array[Dictionary] = []
	for message_id in [3, 4, 5, 6, 7, 8]:
		cached.append({"message_id": message_id, "body": str(message_id)})
	_h.item()
	# 重连拿到的这一页覆盖 5 ~ 9，服务器那边 6 已经被删：6 不留；3、4 是往上翻出来的（这页之前的），照留。
	var kept := ChatService.reconcile_world(cached,
		[{"message_id": 5}, {"message_id": 7}, {"message_id": 8}, {"message_id": 9}])
	var kept_ids: Array = []
	for message in kept:
		kept_ids.append(int(message.message_id))
	_h.expect(kept_ids == [3, 4, 5, 7, 8], "world_deleted_message_survives_refresh",
		"断线期间被删的那条（6）重连之后还留在缓存里，或者误删了往上翻出来的旧消息：%s" % str(kept_ids))
	_h.expect(ChatService.reconcile_world(cached, [{"message_id": 20}]).is_empty()
			and ChatService.reconcile_world(cached, []).is_empty(),
		"world_gap_not_replaced", "接不上（中间漏的比一页还多）或者服务器这页是空的时，旧缓存要整份不留")
	_h.item()
	var svc := FileAccess.get_file_as_string("res://scripts/autoload/ChatService.gd")
	_h.expect(_chat_fn_body(svc, "func open_world() -> void:").contains("world_messages.clear()"),
		"world_reopen_uses_stale_cache", "重新打开世界页签时接着用了旧缓存 —— 关着页签时被删的消息会一直显示")


func _same_peer_set(actual: Array, expected: Array) -> bool:
	if actual.size() != expected.size():
		return false
	var sorted_actual := actual.duplicate()
	sorted_actual.sort()
	var sorted_expected := expected.duplicate()
	sorted_expected.sort()
	for i in sorted_expected.size():
		if int(sorted_actual[i]) != int(sorted_expected[i]):
			return false
	return true


# 从函数头到下一个顶层声明为止（同 tools/voice_check 的 _function_body）。只看这一段 ——
# 整个文件里别处也有同样的调用，整文件 contains 会被那些满足，断言就成了摆设。
func _chat_fn_body(src: String, header: String) -> String:
	var start := src.find(header)
	if start < 0:
		return ""
	var stop := src.length()
	for marker in ["\n@rpc(", "\nfunc ", "\nstatic func "]:
		var at := src.find(marker, start + header.length())
		if at >= 0 and at < stop:
			stop = at
	return src.substr(start, stop - start)
