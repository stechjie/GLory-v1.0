extends RefCounted

# 出战名片 —— 战斗服务器一侧：验章、清洗。
#
# 签发在账号服务器（backend/app/loadout.py），设计见 docs/商城系统设计.md 第五节。
#
# ## 为什么需要它
#
# 战斗服务器不认识玩家，以前只能信手机报上来的：宠物跟着棋盘每回合报一次、
# 种族准备时报一次、名字头像则是把**登录令牌**交过来让这边回头去问账号服务器。
# 三样东西三种做法 —— 手机改了能用没买的，手机重开忘了就用不上买了的。
#
# 现在一条规则：**对局里用到的账号级东西，一律以账号服务器盖过章的名片为准。**
#
#   1. 玩家要**入座**（建房 / 加入房间）时，先向账号服务器领一张名片，
#      随请求一起交上来（不走握手包 —— 名片 700～1700 字节，握手包只有 512）
#   2. 这里用公钥验章，通过了整张记在**座位**上（NetworkService._room_seat_card）
#   3. 之后宠物、种族、名字头像一律从座位上的名片取，**手机再报什么都不当真**
#   4. 断线重连回到同一个座位，名片还在 —— 宠物、种族、头像都一样，效果都在。
#      所以重连**不需要**新名片，账号服务器一时连不上也照样能回来
#
# 以后加皮肤、加要解锁的种族：往名片里加一个字段，不再发明新做法。
#
# ## 分工
#
# 账号服务器管「你有没有资格用」—— 没资格的根本不会写进名片。
# 这里管「这个组合合不合规则」—— 例如种族必须正好 4 个（RacePick.sanitize），
# 以及名片本身合不合法（签名、过期、格式）。
#
# ## 线格式
#
#     <base64(名片 JSON 的原始字节)>.<base64(RSA 签名)>
#
# **先验签、再解析，绝不重新序列化** —— 签的是那串字节，验的也是那串字节。
# 签名是 RSA-2048 / PKCS#1 v1.5 / SHA-256。
# ⚠️ Crypto.verify() 收的是**摘要**，不是原文：传原文进去会一直返回 false 且不报错
# （2026-09-16 实测踩过，见设计文档第五节）。
#
# 全静态、不持状态。「这张名片用过没有」是有状态的，在 NetworkService 里。

# RacePick 没有全局类名，照 NetworkService 的写法 preload。
const RacePick := preload("res://scripts/units/RacePick.gd")

# --- 公钥放在哪 ---------------------------------------------------------------
#
# **公钥是战斗服务器上的一个文件，不打进包里。** 手机从不验章（只是把名片原样递过来），
# 所以 APK 里根本不需要它；放文件的好处是换钥匙**不用重发 APK**：
# 账号服务器换私钥 → 把新公钥放到这里 → 重启战斗服务器。
#
# 拿不到公钥 = 专服**拒绝启动**（NetworkService.team_host），和 DTLS 私钥一个脾气：
# 起来了但谁都入不了座，比起不来难查得多。
#
# 生成工具在账号服务器那边：deploy/make_battle_card_key.py，它会把公钥打印出来。
# 部署步骤见 deploy/BATTLE_SERVER_KEY.md 的「出战名片公钥」一节。
#
# ⚠️ 不要把任何名片私钥放进 tools/ —— make_server_zip.ps1 会把整个 tools/
# 打进战斗服务器包。测试用的钥匙一律在测试运行时现场生成。
const DEFAULT_KEY_PATH := "user://battle_card_public.pem"
const KEY_ARG := "--battle-card-key="

# 名片格式版本，与 backend/app/loadout.py 的 CARD_VERSION 一致。
const VERSION := 1

# 允许两台机器的钟差这么多。两边都走 NTP，正常差不到一秒；
# 留 30 秒是为了一台机器 NTP 短暂失灵时不至于所有名片都过期。
const CLOCK_LEEWAY_SEC := 30

# 名片字符串本身的上限，**在解码之前**就挡。这是不可信输入，不设限等于让对方决定
# 这边要为一次 base64 解码 + RSA 验签花多少内存和 CPU。
# 实测普通名片 705 字节，按数据库允许的上限造的最大名片 1673 字节
# （backend/tests/test_loadout.py 每次都量一遍，超过这个数会红）。
# 2026-10-19 AI 补位：名片多了五个 AI 座位（ai 字段），最大名片量出来 2037 —— 离 2048
# 只差 11 个字符，于是放到 3072。仍是几 KB 的量级，挡不可信输入的作用不变。
# backend/tests/test_matchmaking.py 的 test_card_with_five_ai_seats_still_fits 量着。
const MAX_CARD_CHARS := 3072

# RSA-2048 的签名固定 256 字节。
const SIGNATURE_BYTES := 256

# 各字段清洗后的长度上限。与账号服务器那边的数据库约束对齐或更宽 ——
# 这里是防御性截断，不是业务校验（业务校验在签发时已经做过）。
const MAX_TEXT := {
	"pid": 64, "code": 16, "name": 64, "avatar": 128, "frame": 128, "pet": 64, "jti": 64,
	# 匹配出来的对局才有（协议 32）。自己建房 / 输房间号进来的名片没有这个字段，
	# 清洗后是空串 —— 空 = 走原来的自定义房间那条路。
	#
	# ⚠️ **故意比 32 大。** 截断到 32 的话，一个 34 位的错值会被悄悄切成一个
	# **合法的** 32 位会合键，然后六个人各自切出同一个值、进了一间谁也没打算去的房间。
	# 留到 40：超长的值保持超长，match_of 的正则就会拒掉它。
	"match": 40,
	"mode": 8,
}
const MAX_RACES := 16
const MAX_RACE_ID := 32
const MAX_SKIN_ID := 64

static var _key_pem_cache := ""
static var _key_cache: CryptoKey = null


static func server_key_path() -> String:
	# **两个来源都要查。** `--` 之后的参数只出现在 get_cmdline_user_args()，
	# 不在 get_cmdline_args() 里 —— NetTLS.server_key_path 踩过同一个坑。
	for source in [OS.get_cmdline_args(), OS.get_cmdline_user_args()]:
		for arg in source:
			if str(arg).begins_with(KEY_ARG):
				var v := str(arg).substr(KEY_ARG.length()).strip_edges()
				if not v.is_empty():
					return v
	return DEFAULT_KEY_PATH


# 读公钥。返回 {"pem": String, "error": String}；读不到或不是合法公钥时 pem 为空。
# path 为空 = 按命令行 / 默认路径（专服就是这么调的）；门禁传自己的测试文件。
#
# 放进来的是**私钥**也算不合法：战斗服务器只该持有公钥，私钥在这台机器上
# 等于谁拿到这台机器谁就能给自己签名片。
static func load_server_key(path: String = "") -> Dictionary:
	if path.is_empty():
		path = server_key_path()
	if not FileAccess.file_exists(path):
		return {"pem": "", "error": "缺出战名片公钥 %s —— 见 deploy/BATTLE_SERVER_KEY.md「出战名片公钥」，或用 %s 指定" % [path, KEY_ARG]}
	var pem := FileAccess.get_file_as_string(path)
	if _load_key(pem) == null:
		return {"pem": "", "error": "%s 不是合法的公钥 PEM" % path}
	return {"pem": pem, "error": ""}


# 验一张名片。返回 {"ok": bool, "code": String, "card": Dictionary}。
#
# code 会原样回给客户端（建房 / 加入失败的原因），所以不许带任何内部细节。
# now 由调用方传（Time.get_unix_time_from_system()）—— 门禁要能造「过期」的场景。
# public_pem 由调用方传：专服传启动时读到的那把，门禁传自己现场生成的。
static func verify(card_text: String, now: int, public_pem: String) -> Dictionary:
	var key := _load_key(public_pem)
	if key == null:
		return _fail("card_key_missing")
	if card_text.is_empty():
		return _fail("card_required")
	if card_text.length() > MAX_CARD_CHARS:
		return _fail("card_malformed")
	var parts := card_text.split(".")
	if parts.size() != 2 or parts[0].is_empty() or parts[1].is_empty():
		return _fail("card_malformed")
	var body := Marshalls.base64_to_raw(parts[0])
	var signature := Marshalls.base64_to_raw(parts[1])
	if body.is_empty() or signature.size() != SIGNATURE_BYTES:
		return _fail("card_malformed")

	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(body)
	if not Crypto.new().verify(HashingContext.HASH_SHA256, ctx.finish(), signature, key):
		return _fail("card_bad_signature")

	# 签名对了才解析。顺序反过来等于让没签过名的数据先进 JSON 解析器。
	var parsed: Variant = JSON.parse_string(body.get_string_from_utf8())
	if typeof(parsed) != TYPE_DICTIONARY:
		return _fail("card_malformed")
	var raw: Dictionary = parsed
	if int(raw.get("v", 0)) != VERSION:
		return _fail("card_version")
	var issued := int(raw.get("iat", 0))
	var expires := int(raw.get("exp", 0))
	if expires <= 0 or now > expires + CLOCK_LEEWAY_SEC:
		return _fail("card_expired")
	# 签发时间在很远的将来 = 两台机器的钟严重不齐。收下它的话，
	# 这张名片的实际有效期会比 60 秒长得多。
	if issued > now + CLOCK_LEEWAY_SEC:
		return _fail("card_expired")

	var card := _clean(raw)
	if str(card.get("pid", "")).is_empty() or str(card.get("jti", "")).is_empty():
		return _fail("card_malformed")
	return {"ok": true, "code": "", "card": card}


# 名片上的出战种族，按战斗服务器的规则清洗。不合规则（例如不是正好 4 个、
# 有这边不认识的族）就整份换成默认 —— 与 RacePick.resolve 的口径一致。
static func races_of(card: Dictionary) -> Array[String]:
	return RacePick.resolve(card.get("races", []))


# 名片上的出战宠物。宠物表里没有的（版本不一致）当作没带。
static func pet_of(card: Dictionary) -> String:
	var pet := str(card.get("pet", ""))
	if pet.is_empty() or PetService.model_path(pet).is_empty():
		return ""
	return pet


# 名片上的段位。-1 = 没打过排位（不显示徽章）。
static func tier_of(card: Dictionary) -> int:
	var tier := int(card.get("tier", -1))
	return tier if tier >= 0 and tier <= 7 else -1


# 房间里给别人看的名片（名字、好友码、头像、头像框、段位）。
#
# ⚠️ 加公开展示字段**不用顶协议号**：seat_profiles 随 room_state 下发，那是个
# Dictionary，老客户端看不懂这个 key 就忽略。同名片加字段不升 CARD_VERSION 那条。
#
# 🔴 **这里只加公开展示数据。** seat_profiles 是广播给同房间所有人的 —— player_id
# 之类的东西绝不能进来（那条写在 NetworkService._room_store_seat_card）。
static func profile_of(card: Dictionary) -> Dictionary:
	var out := {
		"friend_code": str(card.get("code", "")),
		"player_name": str(card.get("name", "")),
		"avatar": str(card.get("avatar", "")),
		"avatar_frame": str(card.get("frame", "")),
	}
	var tier := tier_of(card)
	if tier >= 0:
		out["tier"] = tier
	# 棋盘皮肤（11-18）：别人清路时按它演扫光。默认皮肤不带。
	var skin := skin_of(card)
	if not skin.is_empty():
		out["prep_skin"] = skin
	return out


# 名片上的棋盘皮肤 id；空串 = 默认。只认 prep_skin_ 开头的小写 id（与账号服务器 _PREP_SKIN_ID 同一个口径），
# 这个包里没有的皮肤照样传下去 —— 收到的手机自己查不到就演默认的火。
static func skin_of(card: Dictionary) -> String:
	return clean_skin_id(card.get("skin", ""))


static func clean_skin_id(value: Variant) -> String:
	if typeof(value) != TYPE_STRING:
		return ""
	var skin := str(value)
	if skin.length() > MAX_SKIN_ID or not skin.begins_with("prep_skin_") or skin == "prep_skin_default":
		return ""
	for i in skin.length():
		var c := skin.unicode_at(i)
		if not ((c >= 97 and c <= 122) or (c >= 48 and c <= 57) or c == 95):
			return ""
	return skin


static func _clean(raw: Dictionary) -> Dictionary:
	var out := {}
	for field in MAX_TEXT:
		var value: Variant = raw.get(field, "")
		out[field] = (str(value) if typeof(value) == TYPE_STRING else "").left(int(MAX_TEXT[field]))
	var races: Array[String] = []
	var raw_races: Variant = raw.get("races", [])
	if typeof(raw_races) == TYPE_ARRAY:
		for value in raw_races:
			if typeof(value) != TYPE_STRING or races.size() >= MAX_RACES:
				continue
			races.append(str(value).left(MAX_RACE_ID))
	out["races"] = races
	out["ruleset"] = "seedling" if str(raw.get("ruleset", "")) == "seedling" else "normal"
	out["exp"] = int(raw.get("exp", 0))
	var patch: Variant = raw.get("patch", {})
	if patch is Dictionary and not patch.is_empty():
		out["patch"] = {"channel": str(patch.get("channel", "")).left(96),
			"platform": str(patch.get("platform", "")).left(16),
			"base_id": str(patch.get("base_id", "")).left(96), "seq": int(patch.get("seq", -1))}
	# 队伍号。**-1 = 没有分配**，不是 0 —— 0 是 A 队，写错这个默认值会让所有
	# 没分配的名片都被当成「A 队的匹配对局」。
	out["team"] = int(raw.get("team", -1))
	# 本队里的位置 0~2（10-08：组队房选的位置带进对局）。同理 **-1 = 没指定**。
	out["seat"] = int(raw.get("seat", -1))
	# 段位（第 6 步）。同理 **-1 = 没打过排位**，不是 0 —— 0 是第一段。
	# 默认成 0 会让每个新玩家在房间里顶着一个没打过的段位。
	out["tier"] = int(raw.get("tier", -1))
	# 棋盘皮肤（11-18）。可选字段，不在 MAX_TEXT 里：旧账号服务器的名片没有它。
	out["skin"] = clean_skin_id(raw.get("skin", ""))
	out["ai"] = _clean_ai_seats(raw.get("ai", []))
	# 聊天表情（2026-11-30）。可选字段：旧账号服务器的名片没有它 → 空数组 → 房间里一个都发不了。
	out["stickers"] = _clean_stickers(raw.get("stickers", []))
	return out


# --- 聊天表情（2026-11-30，backend/app/stickers.py）-----------------------------------
#
# 名片上带的是**这个人能用的表情 id**（免费的 + 解锁了的）。战斗服务器查不了归属表，
# 房间 / 对局里发表情只认这一份（NetworkService._rpc_team_chat_sticker_submit）。
# 与账号服务器的 stickers.MAX_CARD_STICKERS 一致（backend/tests/test_stickers.py 钉着）。
const MAX_CARD_STICKERS := 64

static func _clean_stickers(raw: Variant) -> Array[int]:
	var out: Array[int] = []
	if typeof(raw) != TYPE_ARRAY:
		return out
	for value in raw:
		# JSON 里的数字解析出来是 float；整数值才收，1.5 / "2" / true 一律丢。
		if typeof(value) not in [TYPE_INT, TYPE_FLOAT] or float(value) != floorf(float(value)):
			continue
		var sticker_id := int(value)
		if sticker_id <= 0 or out.has(sticker_id):
			continue
		out.append(sticker_id)
		if out.size() >= MAX_CARD_STICKERS:
			break
	return out


# 这张名片的主人能发哪些表情。空 = 一个都不能（旧名片 / 清单读不到）。
static func stickers_of(card: Dictionary) -> Array[int]:
	var out: Array[int] = []
	var value: Variant = card.get("stickers", [])
	if typeof(value) == TYPE_ARRAY:
		for sticker_id in value:
			out.append(int(sticker_id))
	return out


# AI 补位的座位（2026-10-19，backend/app/matchmaking.py「人少时 AI 补位」）。
# 线格式是 [座位 0~5, 昵称, 头像 id] 的数组（省字节，见 loadout.card_payload 的注释）。
# 清洗成 {slot, name, avatar}；座位越界、重复、类型不对的条目直接丢掉。
const MAX_AI_NAME := 16
const MAX_AI_AVATAR := 16

static func _clean_ai_seats(raw: Variant) -> Array:
	var out: Array = []
	if typeof(raw) != TYPE_ARRAY:
		return out
	var seen := {}
	for entry in raw:
		if typeof(entry) != TYPE_ARRAY or (entry as Array).size() < 3:
			continue
		var row: Array = entry
		if typeof(row[0]) not in [TYPE_INT, TYPE_FLOAT] or typeof(row[1]) != TYPE_STRING \
				or typeof(row[2]) != TYPE_STRING:
			continue
		var slot := int(row[0])
		if slot < 0 or slot > 5 or seen.has(slot):
			continue
		seen[slot] = true
		var frame := str(row[3]).left(64) if row.size() >= 4 and typeof(row[3]) == TYPE_STRING else ""
		out.append({"slot": slot, "name": str(row[1]).strip_edges().left(MAX_AI_NAME),
			"avatar": str(row[2]).left(MAX_AI_AVATAR), "avatar_frame": frame})
		if out.size() >= 5:
			break
	return out


# 这张名片带的 AI 座位。空数组 = 满员真人的普通对局。
static func ai_seats_of(card: Dictionary) -> Array:
	var value: Variant = card.get("ai", [])
	return (value as Array).duplicate(true) if typeof(value) == TYPE_ARRAY else []


# 这桌 AI 的难度段位（0 初誓 … 4 荣耀之冠，11-07 五档难度）。账号服务器按这桌真人的平均分定，
# 一桌一个数；-1 = 名片里没有（旧账号服务器），AI 用默认档。换成档位见 BotProfile.level_for_tier。
static func ai_tier_of(card: Dictionary) -> int:
	var tier := int(card.get("ai_tier", -1))
	return tier if tier >= 0 and tier <= 4 else -1


# --- 匹配出来的对局（协议 32）---------------------------------------------------
#
# 账号服务器匹配好六个人之后，给每人签的名片上多两个字段：
#
#   match  会合键（32 位十六进制）。六个人拿到的是同一个
#   team   0 = A 队（座位 0~2）/ 1 = B 队（座位 3~5）
#
# 战斗服务器**说不出「去几号房」** —— 房间是客户端连上来才建的。所以靠这个键认亲：
# 谁先到谁建房，后到的按同一个键进同一间（NetworkService._rpc_team_join_matched）。
#
# 为什么不是新开一种票：见 backend/app/matchmaking.py 顶部那一节。

# 会合键的格式。与 backend/app/matchmaking.new_match_uid() 和
# database/013_match_history.sql 的 match_uid_format 约束一致。
const MATCH_UID_RE := "^[0-9a-f]{32}$"


# 这张名片带的会合键。空串 = 不是匹配出来的对局（自定义房间那条路）。
#
# **格式不对一律当作没有**，不当作错误：名片是账号服务器签的，格式不对说明它那边
# 有 bug —— 那时候让玩家进自定义房间的流程，比把他挡在门外强。
static func match_of(card: Dictionary) -> String:
	var value := str(card.get("match", ""))
	var re := RegEx.new()
	re.compile(MATCH_UID_RE)
	return value if re.search(value) != null else ""


# 这张名片指定的队伍。-1 = 没有分配。
static func team_of(card: Dictionary) -> int:
	var team := int(card.get("team", -1))
	return team if team == 0 or team == 1 else -1


# 这张名片指定的本队位置 0~2（组队房里选的，见 backend/app/matchmaking.allocate_seats）。-1 = 没指定。
static func seat_of(card: Dictionary) -> int:
	var seat := int(card.get("seat", -1))
	return seat if seat >= 0 and seat <= 2 else -1


static func ruleset_of(card: Dictionary) -> String:
	return "seedling" if str(card.get("ruleset", "")) == "seedling" else "normal"


static func mode_of(card: Dictionary) -> String:
	var mode := str(card.get("mode", ""))
	return mode if mode == "casual" or mode == "ranked" else ""


# 公钥解析一次就缓存。每个入座请求都要验，没必要每次都解析 PEM。
static func _load_key(public_pem: String) -> CryptoKey:
	var pem := public_pem.strip_edges()
	if pem.is_empty():
		return null
	if _key_cache != null and _key_pem_cache == pem:
		return _key_cache
	var key := CryptoKey.new()
	# 第二个参数 public_only = true：这边永远只该持有公钥。
	if key.load_from_string(pem, true) != OK:
		return null
	_key_cache = key
	_key_pem_cache = pem
	return key


static func _fail(code: String) -> Dictionary:
	return {"ok": false, "code": code, "card": {}}
