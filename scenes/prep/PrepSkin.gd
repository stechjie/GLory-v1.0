extends RefCounted

# 棋盘皮肤：对局里摆放界面（摆棋子那页）的底图、河流、待命区、萝卜、商店按钮与商店背景换成哪一套。
# 只换图，不碰玩法。
# 在主界面「备战」页的「棋盘皮肤」页签里换（PetScreen），设计与加皮肤的步骤见 docs/棋盘皮肤.md。
#
# 一张皮肤 = data/prep_skins.json 里的一段 + assets/skins/prep/<皮肤 id>/ 下的图，
# 文件名就是下面 SLOTS 的键（board.png、river.png …），外加卡片用的 preview.png。
# 缺哪张就沿用默认那张，所以加皮肤只放图、改配置，不改代码。
#
# **谁的棋盘就用谁的皮肤**（11-26）：自己的摆放界面用自己的（active_id）；看队友棋盘、观战某个座位时，
# 整块棋盘换成那个人的（view_id，见下）。别人的皮肤 id 来自出战名片（11-18 起皮肤进名片，
# 战斗服务器放进 seat_profiles[slot].prep_skin 随房间状态下发；AI 是服务器随机的 seat_ai_skins），
# 见 seat_skin()。
#
# 这里只给路径、不 load：战斗服务器包不带导入资源，专服上解析到的脚本
# 一旦 preload 贴图，冷启动就失败。

const DEFAULT_ID := "prep_skin_default"
const SKIN_FILE := "res://assets/skins/prep/%s/%s.png"

# 皮肤能换的图：槽位名（= 皮肤文件夹里的文件名）→ 默认皮肤用的那张。
const SLOTS := {
	# 棋盘底图：3D 地面那层，也是满屏 2D 垫底（PrepUI，盖住 3D 视口没铺到的角）
	"board": "res://assets/board/prep_2_5d/glory_grass_base_2560x1440.png",
	# 下河流。11.12：用户要水一直铺到屏幕最下面、不露草地 —— 原图水面到 925/941 行就收边了，
	# _full 是同一张图把最下面那截用上方的水镜像补满（原图 prep20_river_bottom.png 保留不动）。
	"river": "res://assets/board/prep_2_5d/prep20_river_bottom_full.png",
	"bench": "res://assets/board/prep_2_5d/standby_bg.png",  # 待命区 8 格平台
	"carrot": "res://assets/props/prep/carrot_gathering_v1.png",
	"shop_button": "res://assets/ui/buttons/shop_closed.png",  # 底部商店按钮（图自带框，不叠字）
	"shop_panel": "res://assets/ui/shop/btm_stone_frame_v4.png",  # 商店打开时的卷轴背景（拉伸到 920×280 显示）
}

# 皮肤在 data/prep_skins.json 里可以另写的两项，不写就是默认：
#   firefly_color: [r, g, b]  满场飘的光点颜色
#   river_glow: false         关掉下河面的流动波光（那层是照草地河道画的）
const FIREFLY_DEFAULT := Color(1.0, 0.85, 0.45)  # 金色萤火虫
# 另外两项是「换一种效果」，取值只能是下面列的（门禁按这里查）：
#   ambient: "firefly" 满场光点往上飘（默认） / "petal" 樱花瓣往下飘，这时 firefly_color 不用
#   refresh_fx: "fire" 商店刷新时卷轴烧掉（默认） / "petal" 卷轴化成花瓣吹散
#            "wisp" 不要满场光点，草地上几团慢慢游走的荧光（scenes/prep/PrepNightFx.gd 画的）
#   refresh_fx 另有 "frost" 冻住崩碎、"wisp" 化成荧光、"bubble" 化成泡泡往上浮散（12-03，珊瑚）。
#   加一种 refresh_fx 要四处一起加：PrepShopRefreshBurn（刷新）、PrepRefreshEmblem + tools/gen_refresh_emblems.py
#   （刷新键图案）、VFXLaneClearBurst3D（战斗清路扫光）。漏了战斗那处，清路扫光会退回火。
const AMBIENT_KINDS := ["firefly", "petal", "wisp"]
const REFRESH_FX_KINDS := ["fire", "petal", "frost", "wisp", "bubble"]
#   river_glow_style: "slide"（默认） / "pulse"，见 river_glow_style()
const RIVER_GLOW_STYLES := ["slide", "pulse"]

# 当前用哪张。游戏里只有 PlayerProfile 写它（账号服务器上存的那张）；皮肤预览场景会临时改。
static var active_id := DEFAULT_ID

# 摆放界面此刻显示的是**别人**的棋盘时，显示他的皮肤（11-26 用户要的：看队友棋盘、观战）。
# 空串 = 显示自己的（active_id）。只有摆放界面写它（PrepUI.show_view_skin / PrepScreen._ready_spectator），
# 离开那个画面必须清回空串（PrepScreen._exit_tree；PrepScreen._ready 开头再兜底清一次）。
#
# 摆放界面取图和各项参数一律按「显示中的那张」（shown_id）。不跟着它走的只有 refresh_fx() ——
# 那是自己商店刷新、战斗里自己那一路清场扫光的「动作」，永远是自己的皮肤。
static var view_id := ""

# 服务器上的皮肤本进程内**成功拉回来过至少一次**。冷启动时 Bootstrap 是异步拉的，
# 而排位/组队对局可能在它回来之前就建好了摆放界面（那时 active_id 还是默认）。
# PrepScreen._ready 用它判断「要不要进对局时再拉一次」（见 10.12 反馈第 7 条）。
static var loaded := false


# 摆放界面此刻显示的是哪张：在看别人的棋盘就是他的，否则是自己的。
static func shown_id() -> String:
	return view_id if not view_id.is_empty() else active_id


# 某个座位的棋盘皮肤 id（看队友棋盘、观战用）。profiles / ai_skins 传 NetworkService.team_seat_profiles /
# team_seat_ai_skins：真人用出战名片带来的（seat_profiles[slot].prep_skin，默认皮肤不带这个字段；
# 掉线被 AI 接手的真人也还是这张），真 AI 用服务器随机、整局不变的那张。都没有（默认皮肤、
# 还没上 11-18 那版的战斗服务器）= 默认。和 BattleVfx._seat_refresh_fx 同一个口径。
# 键可能是整数也可能是字符串（服务器进程重启后从 JSON 恢复的房间是字符串），两种都认。
static func seat_skin(profiles: Dictionary, ai_skins: Dictionary, slot: int) -> String:
	var profile: Variant = profiles.get(slot, profiles.get(str(slot), {}))
	var skin := str((profile as Dictionary).get("prep_skin", "")) if profile is Dictionary else ""
	if skin.is_empty():
		skin = str(ai_skins.get(slot, ai_skins.get(str(slot), "")))
	return skin if not skin.is_empty() else DEFAULT_ID


# 摆放界面此刻显示的那张皮肤，这个槽位该用哪张图。
static func path(slot: String) -> String:
	return path_for(shown_id(), slot)


# 某张皮肤这个槽位该用哪张图。皮肤没给这张、或者这个包里根本没有这张皮肤，就用默认那张。
static func path_for(skin_id: String, slot: String) -> String:
	var fallback := str(SLOTS.get(slot, ""))
	if skin_id == DEFAULT_ID or not has_skin(skin_id):
		return fallback
	var own := SKIN_FILE % [skin_id, slot]
	return own if ResourceLoader.exists(own) else fallback


# 当前显示的那张皮肤的全部图（进摆放界面前预热用）。
static func active_paths() -> Array:
	return paths_for(shown_id())


# 某张皮肤的全部图（看别人的棋盘前在后台先读好，PrepUI.show_view_skin）。
static func paths_for(skin_id: String) -> Array:
	var out: Array = []
	for slot in SLOTS:
		out.append(path_for(skin_id, slot))
	return out


# 卡片上的预览图：皮肤文件夹里的 preview.png（皮肤预览场景「生成预览图」拍的实机画面）；
# 没有就拿这张皮肤的棋盘底图顶上。
static func preview_path(skin_id: String) -> String:
	var own := SKIN_FILE % [skin_id, "preview"]
	return own if ResourceLoader.exists(own) else path_for(skin_id, "board")


static func firefly_color() -> Color:
	var raw: Variant = entry(shown_id()).get("firefly_color", null)
	if raw is Array and (raw as Array).size() == 3:
		return Color(float(raw[0]), float(raw[1]), float(raw[2]))
	return FIREFLY_DEFAULT


# 河面整体往下游挪多少（占棋盘纵深的比例）。
#
# 默认草地那张图的水线在图高 84.6%，而樱花 / 夜荧光画到了 79.5% —— 直接贴上去水会漫过
# 待命区台子，看着像台子泡在水里（10.31 玩家反馈「河流跑出上面的位置」）。
# 这里把整块河面连同岸边石头一起往下游平移，水线就和草地对齐了；河面下沿顺势挂到棋盘外，
# 底边照样铺满。实测 0.067（= 0.30 世界单位）两张皮肤都正好。
# 河面星光和石台四周光点的颜色。默认是青蓝（各自的默认色由调用方给），
# 粉色的樱花皮肤上青蓝很突兀，在目录里写 sparkle_color = [r, g, b] 换掉。
static func sparkle_color(fallback: Color) -> Color:
	var raw: Variant = entry(shown_id()).get("sparkle_color", null)
	if raw is Array and (raw as Array).size() == 3:
		return Color(float(raw[0]), float(raw[1]), float(raw[2]))
	return fallback


# 底图 / 河面 / 待命区石台整体压暗到几成（目录里的 brightness，0.5~1，默认 1 = 不动）。
# 11-18 实渲量过：冰雪、樱花一半以上的画面接近白，棋子名字和白字压在上面看不清，各压到 0.85。
# 只压这三张垫底的图；棋子、萝卜、按钮、特效不动。
static func brightness() -> float:
	return clampf(float(entry(shown_id()).get("brightness", 1.0)), 0.5, 1.0)


# 上面那个倍数做成的染色（贴图材质的 albedo_color / 2D 底图的 self_modulate 直接用）。
static func tint() -> Color:
	var value := brightness()
	return Color(value, value, value)


static func river_drop() -> float:
	return clampf(float(entry(shown_id()).get("river_drop", 0.0)), 0.0, 0.25)


static func river_glow() -> bool:
	return bool(entry(shown_id()).get("river_glow", true))


# 流动波光怎么动："slide" 把高光图横着滑（默认）/ "pulse" 图不动、明暗波顺着水面的网纹走。
# 河面上自己画了发光网纹、岸边装饰又很亮的皮肤（夜荧光）用 pulse，不然装饰物会拖着重影漂。
static func river_glow_style() -> String:
	return river_glow_style_for(shown_id())


static func river_glow_style_for(skin_id: String) -> String:
	var kind := str(entry(skin_id).get("river_glow_style", RIVER_GLOW_STYLES[0]))
	return kind if kind in RIVER_GLOW_STYLES else RIVER_GLOW_STYLES[0]


static func ambient() -> String:
	var kind := str(entry(shown_id()).get("ambient", AMBIENT_KINDS[0]))
	return kind if kind in AMBIENT_KINDS else AMBIENT_KINDS[0]


# 自己商店刷新、战斗里自己那一路清场用的特效：永远是**自己的**皮肤，不跟 view_id 走（看别人棋盘时商店是收起的）。
# 只是「显示」的地方（刷新键中间那个图案）用 refresh_fx_for(shown_id())。
static func refresh_fx() -> String:
	return refresh_fx_for(active_id)


# 别人的皮肤（对局里别人清路时用，id 来自出战名片）。这个包里没有这张皮肤就是默认。
static func refresh_fx_for(skin_id: String) -> String:
	var kind := str(entry(skin_id).get("refresh_fx", REFRESH_FX_KINDS[0]))
	return kind if kind in REFRESH_FX_KINDS else REFRESH_FX_KINDS[0]


# 这个包里有的皮肤，按 data/prep_skins.json 里的顺序。
static func catalog() -> Array:
	var table: Variant = DataRegistry.get_table("prep_skins")
	if not (table is Dictionary):
		return []
	var skins: Variant = (table as Dictionary).get("skins", [])
	return skins if skins is Array else []


# 目录里这张皮肤的那一段；包里没有就是空字典。
static func entry(skin_id: String) -> Dictionary:
	for item in catalog():
		if item is Dictionary and str(item.get("id", "")) == skin_id:
			return item
	return {}


static func has_skin(skin_id: String) -> bool:
	return not entry(skin_id).is_empty()


static func display_name(skin_id: String) -> String:
	var item := entry(skin_id)
	if item.is_empty():
		return skin_id
	if LocaleManager.get_locale().begins_with("en"):
		return str(item.get("name_en", item.get("name", skin_id)))
	return str(item.get("name", skin_id))
