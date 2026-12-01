extends RefCounted

# 聊天表情清单（2026-11-30，docs/聊天系统设计.md「表情」一节）。
#
# 数据源与账号服务器（backend/app/stickers.py）是**同一个文件** res://data/stickers.json。
# 客户端按 source 画图；战斗服务器只用它判「这个 id 存不存在」；账号服务器按它写兜底文字、判归属。
#
# 🔴 **战斗服务器也加载这个脚本**：这里绝不 preload 图片（服务器包只带脚本与 data/，不带导入资源，
# 见 AGENTS.md「已知平台陷阱」与 UIFontFallback.gd 顶部）。图只在 texture() 里按需 load()，
# 而那个函数只有界面会调。
#
# 不用 class_name：理由同 ChatPhrases.gd（打包服务器时的全局类缓存问题），一律 preload 引用。
#
# 🔴 id 一旦发布就不能重排、不能复用、不能改含义（规矩写在 data/stickers.json 的 _id_rule）。
# 网络上传的是 id：旧客户端发的 2 号在新表里变成另一个表情，收到的人就看到另一个意思，不报错。
#
# 「要不要解锁」不在这里：只有账号服务器知道（看商城目录）。客户端从 /v1/me/stickers 拿「我能用哪些」，
# 战斗服务器从出战名片拿（BattleCard.stickers_of）。

# 与 backend/app/chat.py 的 STICKER_KIND、database/048 的 check 约束一致
# （backend/tests/test_stickers.py 与 tools/chat_check.gd 钉着）。
const KIND := "sticker"
const CATALOG_PATH := "res://data/stickers.json"
# 清单里没写时的兜底。头像上顶替显示多久（秒）。
const DEFAULT_DISPLAY_SECONDS := 3.0

static var _cache: Dictionary = {}
static var _by_id: Dictionary = {}


static func _catalog() -> Dictionary:
	if not _cache.is_empty():
		return _cache
	var text := FileAccess.get_file_as_string(CATALOG_PATH)
	if text.is_empty():
		push_error("[STICKER] 读不到 %s" % CATALOG_PATH)
		return {}
	var parsed: Variant = JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY:
		push_error("[STICKER] %s 解析失败" % CATALOG_PATH)
		return {}
	_cache = parsed as Dictionary
	_by_id.clear()
	for raw in _cache.get("stickers", []):
		if raw is Dictionary:
			var sticker_id := int((raw as Dictionary).get("id", 0))
			if sticker_id > 0:
				_by_id[sticker_id] = raw
	return _cache


# 全部 id，按清单顺序（文件里就是排好的）。
static func ids() -> Array[int]:
	_catalog()
	var out: Array[int] = []
	for raw in _cache.get("stickers", []):
		if raw is Dictionary and int((raw as Dictionary).get("id", 0)) > 0:
			out.append(int((raw as Dictionary).get("id", 0)))
	return out


# 协议层唯一的合法性判据（服务端与客户端都调：来路都是网络）。
static func is_valid_id(sticker_id: int) -> bool:
	_catalog()
	return _by_id.has(sticker_id)


static func display_seconds() -> float:
	return maxf(0.5, float(_catalog().get("display_seconds", DEFAULT_DISPLAY_SECONDS)))


# 表情名（「开心」/ Happy）。id 不合法返回空串（同 ChatPhrases.text 的理由：不给协议错误一个像样的外观）。
static func display_name(sticker_id: int, en: bool) -> String:
	_catalog()
	var raw: Dictionary = _by_id.get(sticker_id, {})
	if raw.is_empty():
		return ""
	return str(raw.get("name_en" if en else "name", raw.get("name", "")))


# 只吃一行字的地方用的文字（会话列表预览、对局聊天记录那一行、举报引用）。
# 中文那一份与账号服务器 stickers.body_text 同一个格式（那边写进 body 给旧客户端看）。
static func label(sticker_id: int, en: bool) -> String:
	var shown := display_name(sticker_id, en)
	if shown.is_empty():
		return "[Sticker]" if en else "[表情]"
	return ("[Sticker: %s]" % shown) if en else ("[表情：%s]" % shown)


# 表情图。**只有界面会调**（战斗服务器不画图）。读不到返回 null，调用方显示 label() 兜底。
static func texture(sticker_id: int) -> Texture2D:
	_catalog()
	var raw: Dictionary = _by_id.get(sticker_id, {})
	var path := str(raw.get("source", ""))
	if path.is_empty() or not ResourceLoader.exists(path):
		return null
	return load(path) as Texture2D


# 内容 id（sticker_002，归属表 / 商城目录 / 通行证奖励里用的那个）→ 网络 id。没有返回 0。
# 2026-11-30 赛季通行证用它给表情奖励配图（scenes/menu/SeasonPassScreen.gd）。
static func id_of_content(content_id: String) -> int:
	_catalog()
	for raw in _cache.get("stickers", []):
		if raw is Dictionary and str((raw as Dictionary).get("content_id", "")) == content_id:
			return int((raw as Dictionary).get("id", 0))
	return 0


# 一条消息（私聊 / 世界频道，账号服务器那边来的字典）是不是表情、是哪个。不是返回 0。
static func id_of_message(message: Dictionary) -> int:
	if str(message.get("kind", "text")) != KIND:
		return 0
	var payload: Variant = message.get("payload")
	if not (payload is Dictionary):
		return 0
	return int((payload as Dictionary).get("sticker_id", 0))
