extends RefCounted

# 通行证页的皮肤（docs/赛季通行证设计.md「页面皮肤」）。
# 每季可以有自己的一套图（SEASON_SKINS）；这季没配、或者图不在（素材包没下全）就用羊皮纸。
#   ""       羊皮纸：ParchmentKit，和别的子页面一样
#   "ocean"  海底：assets/ui/season_pass/ocean/，由 tools/pass_skin_ocean_prep.py 从美术原图生成
#
# 页面（SeasonPassScreen）按皮肤名问这里要框、按钮、页签、标题、进度条、背景；羊皮纸的那一路
# 页面自己直接调 ParchmentKit（原来怎么画还怎么画）。
# 海洋这套框上下沿有贝壳、珊瑚伸到框外，横着拉会变形，切法见 OrnateStyleBox。
# 放在 ui/theme/：procedural_ui_ratchet 不数这个目录。

const Kit := preload("res://ui/theme/ParchmentKit.gd")
const Ornate := preload("res://ui/theme/OrnateStyleBox.gd")
const UiJuice := preload("res://ui/theme/UiJuice.gd")

const PARCHMENT := ""
const OCEAN := "ocean"
# 第几季 -> 皮肤。第 1 季是海底（2026-12-03 美术交图）。
const SEASON_SKINS := {1: OCEAN}
const OCEAN_DIR := "res://assets/ui/season_pass/ocean/"

# 每张图的量法（原图像素，python 逐行逐列量的；换图要重量）：
#   source 原图宽高
#   body   框本体 [x0, y0, x1, y1]：金边外沿，不含伸出去的贝壳、珊瑚和透明边
#   face   框里能放字那块离 body 四边多远 [左, 上, 右, 下]
#   xs/ys  分段点，定、拉、定、拉、定…（OrnateStyleBox）。贝壳、珍珠、珊瑚都落在定段里。
const PIECES := {
	# 中间贝壳 prep 时抹掉了（正上方就是标题牌），所以只切九宫格。
	"info_bar": {"source": Vector2(2152, 307), "body": [34, 123, 2118, 277], "face": [46, 28, 41, 23],
		"xs": [0, 380, 1772, 2152], "ys": [0, 180, 200, 307]},
	# 上沿正中贝壳 + 浪花 x 800..2260；下沿正中贝壳 + 飘带 x 900..2160；四角花边到 x 620 / y 560、底下从 y 1420 起。
	"panel": {"source": Vector2(3060, 1750), "body": [80, 175, 2980, 1665], "face": [45, 60, 45, 40],
		"xs": [0, 620, 800, 2260, 2440, 3060], "ys": [0, 560, 1420, 1750]},
	"task_row": {"source": Vector2(2164, 277), "body": [55, 114, 2111, 256], "face": [38, 20, 37, 23],
		"xs": [0, 330, 730, 1435, 1835, 2164], "ys": [0, 165, 180, 277]},
	"card_free": {"source": Vector2(300, 440), "body": [20, 22, 282, 422], "face": [12, 28, 12, 22],
		"xs": [0, 100, 200, 300], "ys": [0, 100, 360, 440]},
	# VIP 卡两侧各有两段青色花纹（y 100..145、290..345），放进定段，不然格子一矮就压扁。
	"card_vip": {"source": Vector2(300, 440), "body": [22, 36, 278, 424], "face": [16, 32, 16, 36],
		"xs": [0, 100, 200, 300], "ys": [0, 150, 285, 440]},
	# 槽的 face 就是填充能画的窗口（上沿金边带青色，比下沿厚）。
	"xp_slot": {"source": Vector2(1200, 128), "body": [15, 21, 1185, 108], "face": [68, 37, 58, 14],
		"xs": [0, 100, 1100, 1200], "ys": [0, 52, 96, 128]},
	"xp_fill": {"source": Vector2(848, 124), "body": [15, 15, 833, 107], "face": [0, 0, 0, 0],
		"xs": [0, 64, 784, 848], "ys": [0, 50, 74, 124]},
	"btn_gold_long": {"source": Vector2(1385, 335), "body": [40, 110, 1345, 300], "face": [150, 53, 150, 29],
		"xs": [0, 225, 420, 965, 1135, 1385], "ys": [0, 150, 250, 335]},
	"btn_gold": {"source": Vector2(682, 263), "body": [18, 76, 666, 230], "face": [33, 32, 35, 14],
		"xs": [0, 110, 210, 475, 575, 682], "ys": [0, 112, 200, 263]},
	# 同一张的无贝壳款（prep 抹掉了上沿正中的花）：底边正中那颗珍珠还在，切法不变。
	"btn_gold_plain": {"source": Vector2(682, 263), "body": [18, 76, 666, 230], "face": [33, 32, 35, 14],
		"xs": [0, 110, 210, 475, 575, 682], "ys": [0, 112, 200, 263]},
	"btn_gold_small": {"source": Vector2(349, 207), "body": [15, 48, 333, 182], "face": [18, 34, 18, 29],
		"xs": [0, 80, 110, 240, 270, 349], "ys": [0, 85, 150, 207]},
	"btn_plain": {"source": Vector2(650, 185), "body": [20, 27, 630, 153], "face": [53, 12, 53, 20],
		"xs": [0, 110, 270, 380, 540, 650], "ys": [0, 50, 120, 185]},
	"btn_gray": {"source": Vector2(645, 185), "body": [20, 27, 625, 153], "face": [53, 13, 53, 20],
		"xs": [0, 110, 270, 375, 535, 645], "ys": [0, 50, 120, 185]},
	# 圆键整张等比缩（没有拉段）：body 取圆环（含左右卷边）。
	"btn_round": {"source": Vector2(297, 270), "body": [50, 70, 246, 254], "face": [37, 19, 36, 48],
		"xs": [0, 297], "ys": [0, 270]},
	"tab_on": {"source": Vector2(960, 266), "body": [40, 91, 920, 246], "face": [63, 38, 61, 18],
		"xs": [0, 185, 275, 690, 775, 960], "ys": [0, 130, 225, 266]},
	"tab_off": {"source": Vector2(960, 266), "body": [40, 89, 920, 246], "face": [63, 36, 61, 16],
		"xs": [0, 185, 275, 690, 775, 960], "ys": [0, 128, 225, 266]},
}

# 页面上每一块：[图, 缩放（逻辑像素 / 原图像素）, 字离 face 的额外留白 L T R B, 控件上沿算到原图第几行]
# 最后一项 0 = 控件上沿就是金边；填一个更小的行号 = 上沿伸出去的贝壳占自己的位置（内容边距跟着加），
# 不压到上面那一块。格子宽 152 = 卡片本体宽 × 缩放。
const ROLES := {
	"info": ["info_bar", 0.45, Vector4(4, 2, 4, 2), 60.0],
	"track": ["panel", 0.3, Vector4(14, 4, 14, 8), 24.0],
	"tasks": ["panel", 0.3, Vector4(24, 6, 20, 10), 24.0],
	# 买等级小窗：上沿留够，小窗自己的标题牌（也有贝壳）落在框上那颗贝壳下面，不叠在一起。
	"popup": ["panel", 0.2, Vector4(28, 22, 28, 12), 24.0],
	# 任务行：上沿贝壳伸出控件 ~12px（压在上一行的透明边上），不全占位置，手机上一屏能看到三行多。
	"task_row": ["task_row", 0.38, Vector4(8, 3, 8, 5), 50.0],
	"cell_free": ["card_free", 0.58, Vector4(2, 0, 2, 0), 0.0],
	"cell_vip": ["card_vip", 0.594, Vector4(2, 0, 2, 0), 0.0],
	"label_free": ["card_free", 0.3664, Vector4.ZERO, 0.0],
	"label_vip": ["card_vip", 0.375, Vector4.ZERO, 0.0],
}

# 按钮：[常态的图, 灰掉时的图, 字色]
# primary 是无贝壳款（上面常紧挨着字）；primary_fancy 带贝壳，用在上面有空的地方（信息条里的「开通 VIP」）。
const BUTTONS := {
	"primary": ["btn_gold_plain", "btn_gray", Kit.INK_ON_GOLD],
	"primary_fancy": ["btn_gold", "btn_gray", Kit.INK_ON_GOLD],
	"primary_long": ["btn_gold_long", "btn_gray", Kit.INK_ON_GOLD],
	"plain": ["btn_plain", "btn_gray", Kit.INK],
	"round": ["btn_round", "btn_round", Kit.INK],
}
const TAB_WIDTH := 230.0
const HOVER_TINT := Color(1.07, 1.06, 1.0)
const PRESSED_TINT := Color(0.9, 0.86, 0.8)
const DISABLED_TEXT := Color(0.40, 0.40, 0.42, 0.85)

# 标题牌：原图 1976×708，写字的浅色窗口占宽 0.10..0.90、高 0.40..0.80（字再往里收一点）。
# 牌子比标题行高（贝壳伸到行外），窗口中心对齐标题行中心。
const TITLE_SOURCE := Vector2(1976, 708)
const TITLE_TEXT := [0.13, 0.41, 0.87, 0.79]
const TITLE_OVERSIZE := 1.34

# 上次看到的赛季（主菜单拉通行证状态时记下）：进页面先按它换皮，数据回来前不会先闪一下羊皮纸。
static var last_season := 0
static var _textures: Dictionary = {}
static var _available: Dictionary = {}


static func remember(season: int) -> void:
	if season > 0:
		last_season = season


# 这季用哪套皮。图不全就退回羊皮纸（别的电脑没下素材包时页面照样能用）。
static func for_season(season: int) -> String:
	var skin := str(SEASON_SKINS.get(season, PARCHMENT))
	return skin if skin != PARCHMENT and available(skin) else PARCHMENT


static func available(skin: String) -> bool:
	if skin != OCEAN:
		return skin == PARCHMENT
	if not _available.has(skin):
		var ok := true
		for name in PIECES.keys() + ["bg", "title"]:
			if not ResourceLoader.exists(OCEAN_DIR + str(name) + ".png"):
				ok = false
				break
		_available[skin] = ok
	return bool(_available[skin])


# 主菜单入口的两张图（tools/pass_skin_ocean_prep.py --entry）：贝壳框 + 书。缺一张就返回空，
# 主菜单照旧用宝箱。和页面的图分开查：入口图是后交的，页面图在、入口图不在时页面照样换皮。
static func entry_art(skin: String) -> Dictionary:
	if skin != OCEAN or not available(skin):
		return {}
	for name in ["entry_frame", "entry_icon"]:
		if not ResourceLoader.exists(OCEAN_DIR + name + ".png"):
			return {}
	return {"frame": texture("entry_frame"), "icon": texture("entry_icon")}


static func texture(name: String) -> Texture2D:
	if not _textures.has(name):
		_textures[name] = load(OCEAN_DIR + name + ".png") as Texture2D
	return _textures[name]


static func body(piece: String) -> Rect2:
	var b: Array = PIECES[piece]["body"]
	return Rect2(b[0], b[1], b[2] - b[0], b[3] - b[1])


# 一块框。scale = 逻辑像素 / 原图像素；pad = 字离 face 的额外留白；top_row > 0 时控件上沿算到原图那一行。
static func box(piece: String, scale: float, pad := Vector4.ZERO, top_row := 0.0, tint := Color.WHITE) -> Ornate:
	var spec: Dictionary = PIECES[piece]
	var frame := body(piece)
	if top_row > 0.0 and top_row < frame.position.y:
		frame = Rect2(frame.position.x, top_row, frame.size.x, frame.end.y - top_row)
	var face: Array = spec["face"]
	var sb := Ornate.new()
	sb.texture = texture(piece)
	sb.source = spec["source"]
	sb.frame = frame
	sb.xs = PackedFloat32Array(spec["xs"])
	sb.ys = PackedFloat32Array(spec["ys"])
	sb.pixel_scale = scale
	sb.modulate = tint
	var top_extra := body(piece).position.y - frame.position.y
	sb.content_margin_left = face[0] * scale + pad.x
	sb.content_margin_top = (top_extra + face[1]) * scale + pad.y
	sb.content_margin_right = face[2] * scale + pad.z
	sb.content_margin_bottom = face[3] * scale + pad.w
	return sb


static func role_box(role: String, tint := Color.WHITE) -> Ornate:
	var spec: Array = ROLES[role]
	return box(spec[0], spec[1], spec[2], spec[3], tint)


# 整页背景：海底场景，几乎不压暗（框都是不透明的，字不压在背景上）。
static func backdrop(page: Control) -> void:
	var bg := TextureRect.new()
	bg.name = "Backdrop"
	bg.texture = texture("bg")
	bg.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	bg.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	page.add_child(bg)
	var shade := ColorRect.new()
	shade.name = "BackdropShade"
	shade.color = Color(0.02, 0.07, 0.14, 0.12)
	shade.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	shade.mouse_filter = Control.MOUSE_FILTER_IGNORE
	page.add_child(shade)


# 标题牌 + 居中的字。height 是占标题行的高度；牌子画得比它高 TITLE_OVERSIZE 倍，上面的贝壳伸到行外。
static func title_banner(text: String, height: float, font_size: int) -> Control:
	var full_h := height * TITLE_OVERSIZE
	var full_w := full_h * TITLE_SOURCE.x / TITLE_SOURCE.y
	var holder := Control.new()
	holder.name = "TitleBanner"
	holder.custom_minimum_size = Vector2(full_w, height)
	holder.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var plaque := TextureRect.new()
	plaque.name = "Plaque"
	plaque.texture = texture("title")
	plaque.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	plaque.stretch_mode = TextureRect.STRETCH_SCALE
	plaque.mouse_filter = Control.MOUSE_FILTER_IGNORE
	# 写字窗口的中心（牌子高度的 (0.41 + 0.79) / 2）对齐 holder 的中心。
	var window_center := (float(TITLE_TEXT[1]) + float(TITLE_TEXT[3])) * 0.5
	plaque.anchor_left = 0.0
	plaque.anchor_right = 1.0
	plaque.anchor_top = 0.5
	plaque.anchor_bottom = 0.5
	plaque.offset_top = -full_h * window_center
	plaque.offset_bottom = full_h * (1.0 - window_center)
	holder.add_child(plaque)
	var label := Label.new()
	label.name = "TitleText"
	label.text = text
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.anchor_left = TITLE_TEXT[0]
	label.anchor_top = TITLE_TEXT[1]
	label.anchor_right = TITLE_TEXT[2]
	label.anchor_bottom = TITLE_TEXT[3]
	label.clip_text = true
	label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	Kit.ink(label, font_size, true)
	plaque.add_child(label)
	label.resized.connect(func() -> void: Kit._fit_banner_text(label, font_size, true))
	return holder


# 页签：选中金边、未选中浅色。宽度固定 TAB_WIDTH（两头珊瑚、正中贝壳不拉伸，见 PIECES 的分段）。
static func style_tab(b: Button, height: float, font_size: int) -> void:
	b.toggle_mode = true
	b.focus_mode = Control.FOCUS_NONE
	b.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	b.alignment = HORIZONTAL_ALIGNMENT_CENTER
	b.custom_minimum_size = Vector2(TAB_WIDTH, height)
	var s_off := height / body("tab_off").size.y
	var s_on := height / body("tab_on").size.y
	var on := box("tab_on", s_on)
	b.add_theme_stylebox_override("normal", box("tab_off", s_off))
	b.add_theme_stylebox_override("hover", box("tab_off", s_off, Vector4.ZERO, 0.0, HOVER_TINT))
	b.add_theme_stylebox_override("pressed", on)
	b.add_theme_stylebox_override("hover_pressed", on)
	b.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
	b.add_theme_color_override("font_color", Kit.INK_SOFT)
	b.add_theme_color_override("font_hover_color", Kit.INK)
	b.add_theme_color_override("font_pressed_color", Kit.INK_ON_GOLD)
	b.add_theme_color_override("font_hover_pressed_color", Kit.INK_ON_GOLD)
	b.add_theme_color_override("font_outline_color", Kit.INK_OUTLINE)
	b.add_theme_constant_override("outline_size", 3)
	b.add_theme_font_size_override("font_size", font_size)
	UiJuice.attach(b, 1.04, 0.95)


# 按钮。kind 见 BUTTONS；size 是按钮本体（金边外沿）的逻辑尺寸，贝壳、珍珠伸到外面。
# 键盘 / 手柄的焦点框沿用主题的（不覆盖 focus）。
static func style_button(b: Button, kind: String, size: Vector2) -> void:
	var spec: Array = BUTTONS[kind]
	var piece := str(spec[0])
	var gray := str(spec[1])
	var s := size.y / body(piece).size.y
	var s_gray := size.y / body(gray).size.y
	# 浅色款两头的珍珠往里伸一点：字再让 6px（英文「Buy levels」会贴到珍珠上）。
	var pad := Vector4(6, 0, 6, 0) if piece == "btn_plain" else Vector4.ZERO
	b.custom_minimum_size = size
	b.add_theme_stylebox_override("normal", box(piece, s, pad))
	b.add_theme_stylebox_override("hover", box(piece, s, pad, 0.0, HOVER_TINT))
	b.add_theme_stylebox_override("pressed", box(piece, s, pad, 0.0, PRESSED_TINT))
	b.add_theme_stylebox_override("hover_pressed", box(piece, s, pad, 0.0, PRESSED_TINT))
	b.add_theme_stylebox_override("disabled", box(gray, s_gray, pad, 0.0,
		Color(0.8, 0.8, 0.8, 0.85) if gray == piece else Color.WHITE))
	var ink: Color = spec[2]
	for c in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color", "font_hover_pressed_color"]:
		b.add_theme_color_override(c, ink)
	b.add_theme_color_override("font_disabled_color", DISABLED_TEXT)
	b.add_theme_color_override("font_outline_color", Kit.INK_OUTLINE)
	b.add_theme_constant_override("outline_size", 2)
	UiJuice.attach(b)


# 输入框（买等级的数量框）：同次按钮那张浅色底板，聚焦时亮一点。
static func style_line_edit(edit: LineEdit, size: Vector2) -> void:
	var s := size.y / body("btn_plain").size.y
	edit.custom_minimum_size = size
	edit.add_theme_stylebox_override("normal", box("btn_plain", s))
	edit.add_theme_stylebox_override("focus", box("btn_plain", s, Vector4.ZERO, 0.0, HOVER_TINT))
	edit.add_theme_stylebox_override("read_only", box("btn_gray", size.y / body("btn_gray").size.y))


# 当前等级那一列表头的小金牌。
static func badge(text: String, font_size: int, height := 40.0) -> PanelContainer:
	var s := height / body("btn_gold_small").size.y
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override("panel", box("btn_gold_small", s, Vector4(8, 0, 8, 0)))
	panel.custom_minimum_size = Vector2(body("btn_gold_small").size.x * s, 0)
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var caption := Label.new()
	caption.text = text
	caption.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	caption.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	caption.add_theme_font_size_override("font_size", font_size)
	caption.add_theme_color_override("font_color", Kit.INK_ON_GOLD)
	caption.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.add_child(caption)
	return panel


# 进度条：珍珠两头的槽 + 金色填充（画在槽的窗口里）。height = 槽本体高。
static func style_progress(bar: ProgressBar, height: float) -> void:
	var slot := body("xp_slot")
	var s := height / slot.size.y
	var bg := box("xp_slot", s)
	bg.content_margin_left = 0.0
	bg.content_margin_top = 0.0
	bg.content_margin_right = 0.0
	bg.content_margin_bottom = 0.0
	var window: Array = PIECES["xp_slot"]["face"]
	var inset := Vector4(window[0], window[1], window[2], window[3]) * s
	var fill_h := height - inset.y - inset.w
	var fill := box("xp_fill", fill_h / body("xp_fill").size.y)
	fill.inset = inset
	# ProgressBar 画填充：宽 = 进度 × (总宽 - 填充最小宽) + 填充最小宽，从 x = 0 起。
	# 最小宽 = 左右内容边距 = 左右 inset，所以真正画出来的正好从窗口左沿起、满了到窗口右沿。
	fill.content_margin_left = inset.x
	fill.content_margin_right = inset.z
	fill.content_margin_top = 0.0
	fill.content_margin_bottom = 0.0
	bar.add_theme_stylebox_override("background", bg)
	bar.add_theme_stylebox_override("fill", fill)
	bar.custom_minimum_size.y = height
