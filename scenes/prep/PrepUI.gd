extends "res://scenes/prep/PrepBoardModels.gd"

# PrepDetails 的宝物说明里也要画种族 logo，所以这个 preload 留在链上；
# 商店面板自己也 preload 了一份 —— 两个文件各自声明依赖，指向同一个脚本，不是重复逻辑。
const PrepShopRaceIcon = preload("res://scenes/prep/PrepShopRaceIcon.gd")

const PrepShopRefreshBurnScript = preload("res://scenes/prep/effects/PrepShopRefreshBurn.gd")
const PrepTeamMercAlertScript = preload("res://scenes/prep/effects/PrepTeamMercAlert.gd")
const TutorialTargetProviderScript := preload("res://scripts/tutorial/TutorialTargetProvider.gd")
const GloryToastScript := preload("res://ui/components/GloryToast.gd")
const GloryTheme := preload("res://ui/theme/GloryTheme.gd")
const GloryTokens := preload("res://ui/theme/GloryTokens.gd")
const AvatarCatalog := preload("res://scripts/account/AvatarCatalog.gd")
# 右上角「设定」打开的就是主界面那一页（2026-10-06，原来是静音键），见 _open_settings。
const SettingsScreenScript := preload("res://scenes/menu/SettingsScreen.gd")
const SETTINGS_SCENE := preload("res://scenes/menu/SettingsScreen.tscn")
const SETTINGS_MODAL_ID := "prep_settings"
# 盖住摆放界面上的各种面板（佣兵选择 40 等），低于重连层 90 和确认框 100。
const SETTINGS_MODAL_PRIORITY := 50
# 只为拿 FillPhase 枚举做**静态**引用（教学第 15 步的子阶段），
# 走 preload 常量而不是从 autoload 实例上取，dynamic_call 棘轮才不会长。
const TutorialModeScript := preload("res://scripts/tutorial/TutorialMode.gd")
const CarrotCampPanelScript := preload("res://scenes/prep/CarrotCampPanelV3.gd")
# 10.11 第 8 条：营地入口按钮在有升级石时散发柔和星爆（纯 _draw()，不进 procedural_ui_ratchet）。
const CampEntryGlowScript := preload("res://ui/components/CampEntryGlow.gd")
const ReadyOrbitGlowScript := preload("res://scenes/prep/effects/ReadyOrbitGlow.gd")
const READY_RUBY_TEXTURE := preload("res://assets/ui/buttons/ready_ruby_lowpoly.png")
const START_PLATE_PATH := "res://assets/ui/prep/start_button_v2.png"
const ROUND_PLATE_PATH := "res://assets/ui/prep/round_plate_v2.png"
var _ready_orbit_glow: ReadyOrbitGlowScript
# 入口角标那枚石头图标（通用款，不分天 / 地 / 人 —— 角标说的是「队伍有石头」）。
const UnitDetailCardScript := preload("res://ui/components/UnitDetailCard.gd")
const UNIT_TEAM_RING_SHADER := preload("res://shaders/unit_team_ring.gdshader")

# Keep the selector API used by preparation-screen regression checks while the
# redesigned code-drawn panel remains the production implementation.
static func _carrot_camp_panel_script() -> Script:
	return CarrotCampPanelScript

const SHOP_SCROLL_BURN_SHADER: Shader = preload("res://assets/shaders/prep_scroll_burn.gdshader")
const SHOP_REFRESH_WIDTH := 112.0
const SHOP_GOLD_WIDTH := 112.0
const SHOP_POPUP_OFFSET := Vector2(0, 7)     # 商店弹窗判定框中心的平移（正 x 右移、正 y 下移）
const HP_FRAME_EMPTY_PATH := "res://assets/ui/buttons/btn_hp_empty.png"   # 血条石框（深色空槽）
const HP_FRAME_RED_PATH := "res://assets/ui/buttons/btn_hp_red.png"       # 血条红条填充贴图
const HP_FRAME_SIZE := Vector2(246, 82)                                   # 高清框 2172x724，比例 3.0
const START_BTN_PATH := "res://assets/ui/buttons/btn_start.png"           # 开始战斗木牌框（高清透明）
const START_BTN_SIZE := Vector2(236, 48)                                  # 11.12 双剑金框（左边留给双剑）

# ── 10.04 bug 文档第 2 条（对局）：「准备 / 未准备」原来只差文字尾巴一个「✓」，太不明显 ──
# 玩家选定「方案 B · 宝石红 / 青」，配色**呼应顶部血条（红）与法条（青）**：
#   未准备 = 宝石红（还要你动手）    已准备 = 青（已完成 —— 与「战斗加载中」的忙碌皮肤同族）
# 只作用于这一个按钮；非联机（教学 / 离线自测）不套色，保持原木牌金。
const READY_TONE_PENDING_EDGE := Color(0.902, 0.216, 0.318)   # 宝石红描边
const READY_TONE_PENDING_FILL := Color(0.263, 0.055, 0.090, 0.95)
const READY_TONE_PENDING_TEXT := Color(1.000, 0.737, 0.741)
const READY_TONE_DONE_EDGE := Color(0.239, 0.859, 0.820)      # 法条青描边
const READY_TONE_DONE_FILL := Color(0.027, 0.180, 0.180, 0.95)
const READY_TONE_DONE_TEXT := Color(0.702, 1.000, 0.973)
const READY_BTN_TEXT_DEFAULT := Color("59381c")             # 深棕字配浅色手绘羊皮纸
const STATS_BTN_PATH := "res://assets/ui/buttons/btn_stats.png"           # 统计/战力石板框（高清透明）
const STATS_BTN_SIZE := Vector2(140, 94)                                  # 比例 1.5
# 11.05 起刷新按钮是空心金框，中间图案按皮肤用代码画（PrepRefreshEmblem）。
const REFRESH_BTN_PATH := "res://assets/ui/buttons/btn_refresh_blank.png"
const REFRESH_RING_PATH := "res://assets/ui/prep_buttons/refresh_ring.png"
const PrepRefreshEmblem := preload("res://scenes/prep/PrepRefreshEmblem.gd")
const PrepSunDappleScript := preload("res://scenes/prep/PrepSunDapple.gd")
const PrepNightFxScript := preload("res://scenes/prep/PrepNightFx.gd")
const PrepSakuraFxScript := preload("res://scenes/prep/PrepSakuraFx.gd")
# 11.12 摆放界面按钮换成羊皮纸那一批（assets/ui/prep_buttons，用户出的图，字由代码写）
const TOP_POWER_BTN_PATH := "res://assets/ui/prep_buttons/top_power.png"
const TOP_STATS_BTN_PATH := "res://assets/ui/prep_buttons/top_last_battle.png"
const TOP_SETTINGS_BTN_PATH := "res://assets/ui/prep_buttons/top_settings.png"
const PREP_BUTTON_INK := Color("4a2608")
const PREP_BUTTON_OUTLINE := Color("f6e2bd")
# 11.12 佣兵选择层 = 用户出的整张招募板（assets/ui/prep/merc_panel.png，1672×941，
# 12 个格子、标题缎带、计数牌、关闭键都画在图上，字和头像由代码按图上的像素位置摆）。
const MERC_PANEL_ART_PATH := "res://assets/ui/prep/merc_panel.png"
const MERC_PANEL_ART_SIZE := Vector2(1672, 941)
const MERC_PANEL_VISIBLE_RECT := Rect2(203, 6, 1265, 922)
const MERC_PANEL_GRID_ORIGIN := Vector2(320, 133)   # 左上第一格的卡片原点（头像框左上 - (37, 12)）
const MERC_PANEL_CARD_SIZE := Vector2(238, 238)
const MERC_PANEL_GRID_GAP := Vector2(26, 12)        # 头像框间距 264 × 250 减去卡宽高
const MERC_RECRUITMENT_INK := Color("4a2608")
const MERC_BTN_PATH := "res://assets/ui/prep_buttons/merc.png"
const TEAM_MERCS_BTN_PATH := "res://assets/ui/prep_buttons/team_mercs.png"
const CARROT_BTN_PATH := "res://assets/ui/prep_buttons/carrot_camp.png"
# 局内聊天入口。**刻意与主界面用同一张图**（MainMenu.TEX_CHAT），
# 让「聊天」这个入口在两个界面里长得一样 —— 换图要两处一起换。
# 11.05：右下角通讯一排换成跟队友 / 所有人同一套金框（用户出的图），不再用主界面那张。
const CHAT_BTN_PATH := "res://assets/ui/buttons/btn_chat_prep.png"
const CARROT_CURRENCY_ICON_PATH := "res://assets/props/carrot_system/ui/icon_carrot_currency.png"
const TEAM_MERCS_STAGE_BACKGROUND_PATH := "res://assets/ui/prep/team_mercs_stage.png"
const MERC_BTN_SIZE := Vector2(132, 132)                                  # 方形
const TEAM_MERC_ALERT_ATLAS_PATH := "res://assets/vfx/prep/team_merc_crossed_swords_atlas.png"
const CRYSTAL_FIRE_PATHS := [                 # 火队（slot 0-2 红蓝绿）红水晶：按血量段 0-10..40-50
	"res://assets/ui/crystals/red_0_10.png",
	"res://assets/ui/crystals/red_10_20.png",
	"res://assets/ui/crystals/red_20_30.png",
	"res://assets/ui/crystals/red_30_40.png",
	"res://assets/ui/crystals/red_40_50.png",
]
const CRYSTAL_WATER_PATHS := [                # 水队（slot 3-5 黄紫橙）蓝水晶
	"res://assets/ui/crystals/blue_0_10.png",
	"res://assets/ui/crystals/blue_10_20.png",
	"res://assets/ui/crystals/blue_20_30.png",
	"res://assets/ui/crystals/blue_30_40.png",
	"res://assets/ui/crystals/blue_40_50.png",
]
const TOP_ROW_BTN_SIZE := Vector2(96, 64)                                 # 右上角横排三键（战力/统计/设定）缩小尺寸
const TouchScrollContainer := preload("res://ui/components/TouchScrollContainer.gd")
# 调试：把所有按钮的点击判定区域用线条画出来。不需要时改成 false。
const SHOW_HIT_AREAS := false
# 调试：把所有布局控件的矩形（空间框）用黑边画出来，方便看排版。不需要时改成 false。
const SHOW_SPACE_FRAMES := false
# 「队伍佣兵」弹窗 3D 检阅台。缩放/相机抄备战河流视口的量级，取景不对就调这几个。
# AREA_HALF / MIN_DIST 是 stage root 本地坐标（stage 再被 STAGE_SCALE 放大）。
const TEAM_MERCS_STAGE_SCALE := 3.2
const TEAM_MERCS_CAMERA_POSITION := Vector3(0.0, 2.4, 1.9)
const TEAM_MERCS_CAMERA_TARGET := Vector3(0.0, 0.05, 0.0)
const TEAM_MERCS_CAMERA_FOV := 40.0
const TEAM_MERCS_AREA_HALF := Vector2(0.42, 0.24)
# 检阅台按队友分三排：队伍首槽（GameConstants.team_first_slot）那一排最靠前、
# 离相机最近，之后的槽位依次往后。排距与可用宽度都从 TEAM_MERCS_AREA_HALF 推，
# 改舞台区域不用动这里。
const TEAM_MERCS_ROW_Z := [0.20, 0.0, -0.20]
# 一排里两个佣兵的理想间距。排不下时按「可用宽度 / 人数」收窄，并把整排模型
# 等比缩小 —— 8 个也不会互相穿模或顶出背景框（迁移前随机撒点就是栽在这）。
const TEAM_MERCS_SPOT_SPACING := 0.16
const TEAM_MERCS_MIN_SHRINK := 0.55
# 每排左侧那枚 2D 小标签（队友名字 + 数量）。
const TEAM_MERCS_LABEL_FONT_SIZE := 13
const TEAM_MERCS_LABEL_MARGIN := 6.0
const TEAM_MERCS_PLATE_RADIUS := 0.055
const TEAM_MERCS_PLATE_HEIGHT := 0.012
const TREASURE_LOGO_DIRECTORY := "res://assets/ui/treasure_logos"
const TREASURE_LINKAGE_LOGOS := {
	"link_phoenix": "凤凰涅槃",
	"link_money_magic": "金钱魔法",
	"link_blood_covenant": "血之契约",
	"link_paralysis_shackles": "瘫痪枷锁",
	"link_oppression_counter": "压迫反击",
	"link_fraud_fate": "诡诈命运",
	"link_iron_maiden": "铁处女",
	"link_toxic_burst": "剧毒爆发",
	"link_rich_path": "富裕之路",
	"link_clearance_sale": "清仓特卖",
	"link_hu_pai_master": "胡牌手",
}
const LinkageFx := preload("res://scenes/prep/fx/LinkageFx.gd")
# 联动 / 套装激活特效的图层：盖在备战界面（画布 0 层）上，
# 但在返回提示（250）、弹窗（1000 起）、公告（1400）和提示条（1500）之下。
const BONUS_FX_LAYER := 200
const PVP_WARNING_FRAME_PATH := "res://assets/ui/pvp_warning_frame.png"
# 稳定 id：同 id 重复 push 会被 ModalStack 拒绝，这就是 2 秒内重复触发的去重机制。
const PVP_WARNING_MODAL_ID := "pvp_warning"
# 优先级阶梯：60 警告 < 80 开始战斗加载（PrepScreen.BATTLE_LOADING_MODAL_PRIORITY）
# < 100 确认框（DialogService.MODAL_PRIORITY）。
# 警告是纯播报、没有任何决策；加载层带阶段/重试/返回，确认框要玩家选边。
# 两者同时在栈上时，能操作的那个必须在上面，所以警告取最低的 60。
const PVP_WARNING_MODAL_PRIORITY := 60
# 组队佣兵检阅台（C-11 的 C4）。priority 40：低于 pvp_warning 60 < 战斗加载 80
# < 确认框 100 —— 检阅台是纯展示，任何带决策的层都该压在它上面。
const TEAM_MERCS_MODAL_ID := "team_mercs_review"
const TEAM_MERCS_MODAL_PRIORITY := 40
# 普通佣兵选择层（C-11 的 C3）。与检阅台同为备战普通面板，取同一档 40 ——
# 两者互斥（开一个必关另一个），永远不会同时在栈上，同优先级不产生歧义。
const MERC_PICKER_MODAL_ID := "mercenary_picker"
const MERC_PICKER_MODAL_PRIORITY := 40
# 左上角准备头像（2026-10-06 用户要求放大 + 点开看名字、不看留言、不听语音）。
# 原来 40 像素、上下两排；放大到 56 之后两排会压到下面的「羁绊 / 宝藏」栏，所以改成一排：
# 左边三个是自己队、右边三个是对面，中间空一段。
const READY_AVATAR_SIZE := 56.0 * 1.30
const READY_AVATAR_GAP := 4
const READY_AVATAR_INSET := roundi(READY_AVATAR_SIZE * 0.175)
const CrispTexture := preload("res://scripts/ui/CrispTexture.gd")
const READY_TEAM_GAP := 18
const SEAT_CARD_MODAL_ID := "prep_seat_card"
const SEAT_CARD_MODAL_PRIORITY := 40
# 左侧「羁绊 / 宝藏」栏顶端为两行准备头像让出的高度（px）。
#
# ★ 10.09 bug 文档第 2 条：10.08 把两行头像加高后这里让出了 132px，但**让多了** ——
#   实测（`work/_qa_1009/probe_layout_1009.gd`，窗口 1266×600 ⇒ 画布 1600×758）：
#     头像底边 y=124、羁绊栏顶端 y=216 ⇒ **中间空了 92px**。
#   这一栏的内容（标题 24 + 4 行羁绊 58×4 + 出售提示 24 + 两个金钱宝藏按钮 32×2，
#   加上 separation 8 共 **400px**）被顶到 y=616，最后两个按钮（y 584~616）直接压在
#   左下角宝藏 logo 面板（`TreasurePanel`，顶边 y=758-171=587）上 —— 就是用户截图里
#   「获得的技能排列在了宝藏区域、无法正常使用」。
#   现在把预留收成「头像底边 124 + 8px 间距」量出的值，整栏上移 84px。
#
# 为什么是 48 而不是按头像高度现算：`left_stack` 的 y=0 是 `left_drop` 的顶边，
# 实测稳定在 84（顶栏是定高，画布高度只随设备比例变、宽度恒 1600）。
#   reserve = (头像底边 124 + 间距 8) − left_drop.y 84 = 48。
# 改成别的头像尺寸 / 顶栏高度时这个数要跟着动 —— 判据是
# `tools/prep_layout_1009_check.gd`：它直接量「金钱宝藏按钮 vs TreasurePanel」有没有重叠。
const SELL_LEFT_PANEL_TOP_RESERVE := 48.0 + 2.0 * (READY_AVATAR_SIZE - 56.0)
const PrepSeatCard := preload("res://scenes/prep/panels/PrepSeatCard.gd")
const PrepTeammateBanner := preload("res://scenes/prep/panels/PrepTeammateBanner.gd")
const ReportDialog := preload("res://ui/components/ReportDialog.gd")
const PVP_WARNING_DWELL_SEC := 2.0
const PVP_WARNING_FADE_SEC := 0.18

var _team_mercs_button: Button
var _team_merc_alert
var _team_merc_counts_snapshot: Dictionary = {}
# 迁进 ModalStack 后 content 不再是 center_host 的子节点，失去了自动跟随布局的能力。
# 记住宿主，开合与尺寸变化时把 content 钉回它的屏幕矩形，视觉才和迁移前一致。
var _team_mercs_host: Control
# 每排左侧的 2D 名字标签。它们挂在 stage_holder 上（不进 3D 舞台），纵向位置由
# 相机 unproject 从那一排的世界坐标换算 —— 相机或排距一改，标签自动跟上。
var _team_mercs_label_layer: Control
var _team_mercs_camera: Camera3D
var _team_mercs_row_labels: Array = []
var _team_mercs_rows: Array = []
var _team_merc_snapshot_round := -1
var _team_merc_snapshot_initialized := false
var _carrot_panel
var _carrot_button: Button
var _localized_prep_captions: Array[Callable] = []
var _chat_phrase_buttons: Dictionary[int, Button] = {}
var _chat_record_texts: Dictionary[Label, Callable] = {}
var _merc_title_label: Label
var _carrot_counter_label: Label
# 萝卜数量那块底板。教学里要指着它（收获萝卜那一步），也要跟入口按钮一起显隐。
var _carrot_counter_panel: PanelContainer
# 10.11 第 8 条：营地入口按钮上那层星爆（有升级石才亮）。
# 10.18：入口提示改成两级 —— 一级（队伍有升级石）柔和同色呼吸光 + 石头角标，
# 二级（有棋子能升 4★）转金、更亮、角标变 4★。等级存一份，才看得出「从不满足
# 变满足」的那一刻该不该弹一下 + 出声。
var _carrot_entry_glow: Control
var _carrot_entry_badge: Control
var _carrot_entry_badge_icon: TextureRect
var _carrot_entry_badge_label: Label
var _carrot_entry_level := -1
var _carrot_dimmer: ColorRect
var _tutorial_target_provider: TutorialTargetProviderScript

const MERCENARY_PORTRAIT_PATHS := {
	"merc_pisces_bubble": "res://assets/ui/mercenary_portraits/merc_pisces_bubble.png",
	"merc_cancer_shell": "res://assets/ui/mercenary_portraits/merc_cancer_shell.png",
	"merc_libra_judge": "res://assets/ui/mercenary_portraits/merc_libra_judge.png",
	"merc_taurus_charge": "res://assets/ui/mercenary_portraits/merc_taurus_charge.png",
	"merc_virgo_heal": "res://assets/ui/mercenary_portraits/merc_virgo_heal.png",
	"merc_gemini_assassin": "res://assets/ui/mercenary_portraits/merc_gemini_assassin.png",
	"merc_leo_sun": "res://assets/ui/mercenary_portraits/merc_leo_sun.png",
	"merc_sagittarius_rain": "res://assets/ui/mercenary_portraits/merc_sagittarius_rain.png",
	"merc_aries_blood": "res://assets/ui/mercenary_portraits/merc_aries_blood.png",
	"merc_capricorn_steel": "res://assets/ui/mercenary_portraits/merc_capricorn_steel.png",
	"merc_aquarius_time": "res://assets/ui/mercenary_portraits/merc_aquarius_time.png",
	"merc_scorpio_death": "res://assets/ui/mercenary_portraits/merc_scorpio_death.png",
}

var _shop_refresh_burn: PrepShopRefreshBurn
# 皮肤预览（12-02，从皮肤祈愿点皮肤图案进来；PrepScreen._ready_spectator）：非空 = 正在预览这张皮肤。
# 这时点刷新只演这张皮肤的刷新特效 + 本机换一批演示商品，不扣钱、不上报、不存档。由宿主在 add_child 之前设。
var skin_preview_id := ""
# 强引用贴图缓存：load() 只在资源仍被引用时命中引擎缓存，
# 这里持有引用保证商店头像/宝物图标等反复刷新的贴图零重复 I/O。
# static：PrepScreen 每回合都被 Main 重建，缓存必须跨实例存活。
# 增量刷新签名：_refresh_all 每次操作都会全量调用各分区刷新，
# 签名没变的分区直接跳过重建。签名必须覆盖该分区渲染的全部数据，漏字段 = UI 不刷新。
var _owned_logos_signature := "unset"
var _merc_overlay_signature := "unset"
# 宝藏栏按钮：宝藏 id / 联动 id / 套装 id → 按钮。联动特效靠它找光线起点和落位格子。
var _tray_buttons: Dictionary = {}
# 一次领宝可能同时成立好几条（例如第 4 件攻击宝藏同时凑齐套装和一条联动），依次播。
var _bonus_fx_queue: Array[String] = []
var _bonus_fx_busy := false
var _bonus_fx_layer: CanvasLayer
# 棋盘 caption 位置（待命的不受影响）：
# DROP=相对格子底往下的【比例】（用格子高度比例、不是固定像素，才能补透视——不同排格子大小不同，
#   固定像素会"越往上越偏"）。负=往上、正=往下；太高调大、太低调小。
# DX =左右【像素】偏移：正=右移、负=左移。
const BOARD_CAPTION_DROP := 0.5
const BOARD_CAPTION_DX := 0


# TutorialMode must not know this screen's private fields. Prep composes the one
# runtime adapter here, where ShopPanel/BoardHud/etc. are statically typed.
func tutorial_target_provider() -> TutorialTargetProviderScript:
	if _tutorial_target_provider != null:
		return _tutorial_target_provider
	var provider: TutorialTargetProviderScript = TutorialTargetProviderScript.new(
		"PrepScreen", self)
	provider.bind_target(TutorialTargetProviderScript.TARGET_BUY_UNIT,
		_tutorial_target_buy_unit)
	provider.bind_target(TutorialTargetProviderScript.TARGET_PLACE_UNIT,
		_tutorial_target_place_unit)
	provider.bind_target(TutorialTargetProviderScript.TARGET_UPGRADE_UNIT,
		_tutorial_target_upgrade_unit)
	provider.bind_target(TutorialTargetProviderScript.TARGET_START_BATTLE,
		_tutorial_target_start_battle)
	provider.bind_target(TutorialTargetProviderScript.TARGET_FORMATION_HP,
		_tutorial_target_formation_hp)
	provider.bind_target(TutorialTargetProviderScript.TARGET_TREASURE_CHOICE,
		_tutorial_target_treasure_choice)
	provider.bind_target(TutorialTargetProviderScript.TARGET_HIRE_MERCENARY,
		_tutorial_target_hire_mercenary)
	provider.bind_target(TutorialTargetProviderScript.TARGET_FILL_SEVEN,
		_tutorial_target_fill_seven)
	provider.bind_target(TutorialTargetProviderScript.TARGET_BOND_ROW,
		_tutorial_target_bond_row)
	provider.bind_target(TutorialTargetProviderScript.TARGET_TREASURE_LOGO,
		_tutorial_target_treasure_logo)
	# 9.25 萝卜 / 四星教学。
	provider.bind_target(TutorialTargetProviderScript.TARGET_CARROT_CAMP,
		_tutorial_target_carrot_camp)
	provider.bind_target(TutorialTargetProviderScript.TARGET_CARROT_COUNTER,
		_tutorial_target_carrot_counter)
	provider.bind_target(TutorialTargetProviderScript.TARGET_CARROT_CLOSE,
		_tutorial_target_carrot_close)
	provider.bind_target(TutorialTargetProviderScript.TARGET_CARROT_CAMP_TAB,
		_tutorial_target_carrot_camp_tab)
	provider.bind_target(TutorialTargetProviderScript.TARGET_CARROT_STONE_TAB,
		_tutorial_target_carrot_stone_tab)
	provider.bind_target(TutorialTargetProviderScript.TARGET_HARVEST_UPGRADE,
		_tutorial_target_harvest_upgrade)
	provider.bind_target(TutorialTargetProviderScript.TARGET_STONE_DRAW,
		_tutorial_target_stone_draw)
	provider.bind_target(TutorialTargetProviderScript.TARGET_FOUR_STAR_ROW,
		_tutorial_target_four_star_row)
	provider.bind_target(TutorialTargetProviderScript.TARGET_KING,
		_tutorial_target_king)
	provider.bind_target(TutorialTargetProviderScript.TARGET_SELL_UNIT,
		_tutorial_target_sell_unit)
	provider.bind_action(TutorialTargetProviderScript.ACTION_CLOSE_MERCENARY,
		_close_merc_picker)
	provider.bind_action(TutorialTargetProviderScript.ACTION_REFRESH_VIEW,
		_tutorial_refresh_view)
	provider.bind_action(TutorialTargetProviderScript.ACTION_PLAY_CARROT_HARVEST,
		_tutorial_play_carrot_harvest)
	provider.bind_feedback(show_message)
	# V2 P1-09：教程气泡不得压住这几块。走 provider 的可选合同，
	# 让 TutorialMode 不必再认识备战页的私有字段（那正是 P1-10 拆掉的耦合）。
	provider.bind_keep_clear(_tutorial_keep_clear_rects)
	_tutorial_target_provider = provider
	return provider


# 开始战斗按钮、商店入口、待命区整排、宝藏刷新按钮 —— 气泡压住任何一块，
# 玩家都会卡在「看得见提示但点不到东西」的状态。
func _tutorial_keep_clear_rects() -> Array[Rect2]:
	var out: Array[Rect2] = []
	for control in [
		_start_battle_button,
		_merc_button,
		_shop.open_button if _shop != null else null,
		_shop.panel if _shop != null else null,
		_shop.buy_button if _shop != null else null,
		_shop.refresh_button if _shop != null else null,
		_treasure._treasure_refresh_btn if _treasure != null else null,
		_treasure._treasure_choice_row if _treasure != null else null,
		_carrot_panel,
		_merc_overlay_grid,
	]:
		_append_visible_rect(control as Control, out)
	if _board_hud != null:
		if GameState.tutorial_mode and TutorialMode.step in [TutorialMode.Step.PLACE_3, TutorialMode.Step.FILL_7]:
			var board := Rect2()
			var has_board := false
			for button in _board_hud.buttons:
				var cell := button as Control
				if cell == null or not is_instance_valid(cell) or not cell.is_visible_in_tree():
					continue
				board = cell.get_global_rect() if not has_board else board.merge(cell.get_global_rect())
				has_board = true
			if has_board:
				out.append(board)
		# 待命区按整排算一个矩形：逐格加进去会让评分被格数放大。
		var bench := Rect2()
		var has_bench := false
		for button in _board_hud.bench_buttons:
			var control := button as Control
			if control == null or not is_instance_valid(control) or not control.is_visible_in_tree():
				continue
			bench = control.get_global_rect() if not has_bench else bench.merge(control.get_global_rect())
			has_bench = true
		if has_bench:
			out.append(bench)
	return out


func _append_visible_rect(control: Control, out: Array[Rect2]) -> void:
	if control == null or not is_instance_valid(control) or not control.is_visible_in_tree():
		return
	var rect := control.get_global_rect()
	if rect.size.x > 0.0 and rect.size.y > 0.0:
		out.append(rect)


func release_tutorial_target_provider() -> void:
	if _tutorial_target_provider == null:
		return
	_tutorial_target_provider.release()
	_tutorial_target_provider = null


func _tutorial_target_buy_unit() -> Control:
	# Once three units are owned, this step asks the player to close the shop.
	if _shop.picker_open and _tutorial_owned_normal_count() >= 3:
		return _tutorial_first_empty_board()
	return _tutorial_shop_purchase_target()


# 人王教学：没买到时走商店购买链（商店第一格就是人王）；买到后指人王本身，
# 在棋盘上就指棋盘格，还在待命区就指待命格（商店开着时待命区被盖住，先指棋盘让玩家关店）。
func _tutorial_target_king() -> Control:
	for i in GameState.board_slots.size():
		if _tutorial_cell_is_king(GameState.board_slots[i]) and i < _board_hud.buttons.size():
			return _board_hud.buttons[i] as Control
	for i in GameState.bench_slots.size():
		if _tutorial_cell_is_king(GameState.bench_slots[i]) and i < _board_hud.bench_buttons.size():
			if _shop.picker_open:
				return _tutorial_first_empty_board()
			return _board_hud.bench_buttons[i] as Control
	if _shop.picker_open and _tutorial_shop_index_available(_shop.selected) \
			and str((GameState.shop_offers[_shop.selected] as Dictionary).get("id", "")) == TutorialModeScript.KING_ID:
		return _shop.buy_button
	for i in _shop.buttons.size():
		if _tutorial_shop_index_available(i) \
				and str((GameState.shop_offers[i] as Dictionary).get("id", "")) == TutorialModeScript.KING_ID:
			return _shop.buttons[i] as Control if _shop.picker_open else _shop.open_button
	return _tutorial_shop_purchase_target()


# 满格腾位置：先指待命区里第一个不在保护名单上的棋子，没有再指棋盘上的。
# 商店开着时待命区被盖住，先指商店入口让玩家关店（follow_arrow_hint 也会这样提示）。
func _tutorial_target_sell_unit() -> Control:
	if _shop.picker_open:
		return _shop.open_button
	var keep: Array = TutorialMode.sell_protected_ids()
	for i in GameState.bench_slots.size():
		var cell: Variant = GameState.bench_slots[i]
		if typeof(cell) == TYPE_DICTIONARY and not str((cell as Dictionary).get("id", "")) in keep \
				and int((cell as Dictionary).get("star", 1)) < GameState.MAX_UNIT_STAR \
				and i < _board_hud.bench_buttons.size():
			return _board_hud.bench_buttons[i] as Control
	for i in GameState.board_slots.size():
		var cell: Variant = GameState.board_slots[i]
		if typeof(cell) == TYPE_DICTIONARY and not str((cell as Dictionary).get("id", "")) in keep \
				and int((cell as Dictionary).get("star", 1)) < GameState.MAX_UNIT_STAR \
				and i < _board_hud.buttons.size():
			return _board_hud.buttons[i] as Control
	return _tutorial_first_occupied_bench()


func _tutorial_cell_is_king(cell: Variant) -> bool:
	return typeof(cell) == TYPE_DICTIONARY \
		and str((cell as Dictionary).get("id", "")) == TutorialModeScript.KING_ID


func _tutorial_target_place_unit() -> Control:
	if _tutorial_placing_from_bench():
		return _tutorial_first_empty_board_middle()
	return _tutorial_first_occupied_bench()


func _tutorial_target_upgrade_unit() -> Control:
	return _tutorial_shop_purchase_target()


func _tutorial_target_start_battle() -> Control:
	return _start_battle_button


func _tutorial_target_formation_hp() -> Control:
	return _enemy_formation_art


func _tutorial_target_treasure_choice() -> Control:
	# 三选一层迁进 ModalStack 后（C-11 的 C2），这一行是每次开合都会被销毁重建的
	# 瞬时节点，所以除了 null 还要判有效性 —— 绝不能把已释放的实例交给教程去高亮。
	var row: Control = _treasure._treasure_choice_row
	if row != null and is_instance_valid(row):
		if row.get_child_count() > 0:
			return row.get_child(0) as Control
		return row
	# 层关着时它根本不在树上。迁移前这里能返回那个常驻的空 HBox，现在没有了，
	# 于是退回同为宝物区、且页面常驻的已持有 logo 栏 —— 教程的取宝步只在这一层
	# 开着时才会问这个目标，所以兜底值不会真的被拿去高亮，但它必须是个有效 Control：
	# tutorial_target_check 要求每个语义目标在实屏上都解析得出来。
	return _treasure._owned_treasure_box


func _tutorial_target_hire_mercenary() -> Control:
	if not _merc_picker_open:
		return _merc_button
	# content 现在每次开合都会被 ModalStack 销毁重建，所以除了 null 还要判有效性 ——
	# 绝不能把一个已释放的实例交给教程去高亮。
	if (_merc_overlay_grid != null and is_instance_valid(_merc_overlay_grid)
			and _merc_overlay_grid.get_child_count() > 0):
		return _merc_overlay_grid.get_child(0) as Control
	return _merc_button


func _tutorial_target_fill_seven() -> Control:
	# 三个子阶段各指各的目标（V2 P1-07）。阶段由 TutorialMode 的显式状态给出，
	# 不再靠「拥有数 > 上阵数」反推 —— 那个反推在「买够了但还没关商店」时会
	# 直接把箭头甩到待命区，而那时候待命格还被商店盖着、点不到。
	match TutorialMode.fill_phase():
		TutorialModeScript.FillPhase.BUY:
			return _tutorial_shop_purchase_target()
		TutorialModeScript.FillPhase.CLOSE_SHOP:
			# The open shop covers its wooden toggle. Point outside it so the
			# normal pointer handler can close the shop at a visible location.
			return _tutorial_first_empty_board()
		_:
			if _tutorial_placing_from_bench():
				return _tutorial_first_empty_board()
			return _tutorial_first_occupied_bench()


func _tutorial_target_bond_row() -> Control:
	var target: Control = _synergy.tutorial_bond_target
	return target if is_instance_valid(target) and target.is_visible_in_tree() else null


func _tutorial_target_treasure_logo() -> Control:
	var box: Control = _treasure._owned_treasure_box
	if box != null and box.get_child_count() > 0 and box.get_child(0) is Control:
		return box.get_child(0) as Control
	return box


func _tutorial_shop_purchase_target() -> Control:
	if not _shop.picker_open:
		return _shop.open_button
	if _tutorial_shop_index_available(_shop.selected):
		return _shop.buy_button
	return _tutorial_first_available_shop()


func _tutorial_first_available_shop() -> Control:
	for i in _shop.buttons.size():
		if _tutorial_shop_index_available(i):
			var button := _shop.buttons[i] as Control
			if button != null and button.visible:
				return button
	return null


func _tutorial_shop_index_available(index: int) -> bool:
	if index < 0 or index >= GameState.shop_offers.size() \
			or index >= GameState.shop_sold.size():
		return false
	if bool(GameState.shop_sold[index]):
		return false
	var offer: Variant = GameState.shop_offers[index]
	return typeof(offer) == TYPE_DICTIONARY and not (offer as Dictionary).is_empty()


func _tutorial_first_occupied_bench() -> Control:
	for i in _board_hud.bench_buttons.size():
		if i < GameState.bench_slots.size() and GameState.bench_slots[i] != null:
			var button := _board_hud.bench_buttons[i] as Control
			if button != null and button.visible:
				return button
	return null


func _tutorial_first_empty_board() -> Control:
	for i in _board_hud.buttons.size():
		if i < GameState.board_slots.size() and GameState.board_slots[i] == null:
			var button := _board_hud.buttons[i] as Control
			if button != null and button.visible:
				return button
	return null


func _tutorial_first_empty_board_middle() -> Control:
	for preferred_row in [2, 1]:
		for column in GameConstants.BOARD_COLUMNS:
			var index: int = int(preferred_row) * GameConstants.BOARD_COLUMNS + column
			if index >= _board_hud.buttons.size() or index >= GameState.board_slots.size():
				continue
			if GameState.board_slots[index] == null:
				var button := _board_hud.buttons[index] as Control
				if button != null and button.visible:
					return button
	return _tutorial_first_empty_board()


func _tutorial_placing_from_bench() -> bool:
	if _board_hud._selected_bench >= 0:
		return true
	return str(_active_drag_payload.get("kind", "")) == "bench"


func _tutorial_owned_normal_count() -> int:
	var count := 0
	for cell in GameState.board_slots + GameState.bench_slots:
		if typeof(cell) == TYPE_DICTIONARY:
			count += 1
	return count


func _tutorial_refresh_view() -> void:
	_refresh_all.call_deferred()


# --- 萝卜 / 四星教学的目标（9.25）----------------------------------------------
# 面板控件由 CarrotCampPanelV3 自己暴露（tutorial_* 取值函数），这里只做转交；
# 营地关着时这些控件仍然有效（只是不可见），所以语义目标在实屏上总能解析出来。

func _tutorial_carrot_panel() -> CarrotCampPanelScript:
	if _carrot_panel == null or not is_instance_valid(_carrot_panel):
		return null
	return _carrot_panel as CarrotCampPanelScript


func _tutorial_target_carrot_camp() -> Control:
	return _carrot_button


func _tutorial_target_carrot_counter() -> Control:
	if _carrot_counter_panel != null and is_instance_valid(_carrot_counter_panel):
		return _carrot_counter_panel
	return _carrot_button


func _tutorial_target_carrot_close() -> Control:
	var panel := _tutorial_carrot_panel()
	return panel.tutorial_close_button() if panel != null else _carrot_button


func _tutorial_target_carrot_camp_tab() -> Control:
	var panel := _tutorial_carrot_panel()
	return panel.tutorial_camp_tab() if panel != null else _carrot_button


func _tutorial_target_carrot_stone_tab() -> Control:
	var panel := _tutorial_carrot_panel()
	return panel.tutorial_stone_tab() if panel != null else _carrot_button


func _tutorial_target_harvest_upgrade() -> Control:
	var panel := _tutorial_carrot_panel()
	return panel.tutorial_harvest_button() if panel != null else _carrot_button


func _tutorial_target_stone_draw() -> Control:
	var panel := _tutorial_carrot_panel()
	return panel.tutorial_draw_button() if panel != null else _carrot_button


func _tutorial_target_four_star_row() -> Control:
	var panel := _tutorial_carrot_panel()
	return panel.tutorial_four_star_target() if panel != null else _carrot_button


# 教学那一次收获的表现：与正式局进备战时同一段（宠物挖萝卜 + 「+N」）。
# 单机只有 4 号位一只宠物（见 _carrot_pet_entries）。
func _tutorial_play_carrot_harvest() -> void:
	var gain := TutorialMode.last_harvest_gain()
	_refresh_carrot_counter()
	play_carrot_harvest_feedback.call_deferred({4: gain})


# 萝卜入口在教学里从萝卜那一步才出现（TutorialMode.carrot_ui_unlocked）。
func _carrot_ui_visible() -> bool:
	return not GameState.tutorial_mode or TutorialMode.carrot_ui_unlocked()


func _report_carrot_camp_state() -> void:
	if not GameState.tutorial_mode:
		return
	var panel := _tutorial_carrot_panel()
	if panel == null:
		return
	TutorialMode.record_carrot_camp_state(panel.visible, panel.current_page())


# 棋盘正中的「已上阵 / 上阵上限」图案（10.05 反馈第 2 条）。
# 平时显示它、隐藏 16 个圆圈；拖动棋子上阵时反过来。见 _sync_prep_board_readability_state。
#
# 10.05 第 2 条**返工**：图案本体与那块贴地面片都搬到了 PrepBoardModels
# （`_add_prep_deploy_counter_layer`）—— 它必须是 3D 场景里的物体才可能在棋子脚下。
# 这里只负责按拖拽状态调显隐与数值。


# 满屏 2D 垫底背景（随棋盘皮肤换）。存成成员，供皮肤晚到时重贴。
var _sky_background: TextureRect

# 10.12 反馈第 7 条：棋盘皮肤「晚到」时要能追上。
#
# 摆放界面的皮肤图是在 _build 那一刻按 PrepSkin.path() 定死的（2D 垫底 + 3D 各贴图层 +
# 萝卜 + 萤火虫色 + 河面波光），而皮肤是登录后**异步**从账号服务器拉的
# （Bootstrap._fetch_loadout）。冷启动后立刻排/进一场排位或组队对局时，摆放界面可能
# 在皮肤回来之前就建好了 —— 那一整局都会是默认青草地（就是测试员报的这条）。
# PrepScreen 会监听 PlayerProfile.prep_skin_changed，皮肤一到就把这些图换过来。
# 11-26 起看队友棋盘 / 换回自己的也走这里（show_view_skin）：一律按 PrepSkin 此刻**显示**的那张
# （PrepSkin.shown_id）贴 —— 看着队友时自己的皮肤晚到，画面照样是队友的。
func reapply_prep_skin() -> void:
	if is_instance_valid(_sky_background):
		_sky_background.texture = PrepWidgets.skin_texture(PrepSkin.path("board"))
		_sky_background.self_modulate = PrepSkin.tint()
		PrepSunDappleScript.apply(_sky_background, PrepSkin.shown_id() == PrepSkin.DEFAULT_ID)
		var lawn_fx := _sky_background.get_node_or_null("PrepLawnFx") as CanvasItem
		if lawn_fx != null:
			lawn_fx.visible = PrepSkin.shown_id() == PrepSkin.DEFAULT_ID
		var night_fx := _sky_background.get_node_or_null("PrepNightFx") as CanvasItem
		if night_fx != null:
			night_fx.visible = PrepSkin.shown_id() == PrepNightFxScript.SKIN_ID
		PrepSakuraFxScript.apply_shade(_sky_background, PrepSkin.shown_id() == PrepSakuraFxScript.SKIN_ID)
		var sakura_fx := _sky_background.get_node_or_null("PrepSakuraFx") as CanvasItem
		if sakura_fx != null:
			sakura_fx.visible = PrepSkin.shown_id() == PrepSakuraFxScript.SKIN_ID
	_swap_prep_skin_plane("PrepBaseLayer", "board")
	_swap_prep_skin_plane("PrepRiverBottomLayer", "river")
	# 河面画得比默认高的皮肤要整体往下游挪（PrepSkin.river_drop）。只换图不挪位置的话，
	# 晚到的皮肤水面会漫过待命区台子。底图和波光两层用同一个偏移，不然会错开。
	_move_river_layer("PrepRiverBottomLayer")
	_move_river_layer("PrepRiverFlowBottom")
	_move_river_layer("PrepRiverWaterMotion")
	refresh_prep_river_water()
	refresh_prep_sparkle_tint()
	_swap_prep_skin_plane("PrepStandbyBgLayer", "bench")
	var carrot := find_child("CarrotGeneratedSprite", true, false)
	if carrot is Sprite3D:
		var carrot_tex := ResourceLoader.load(PrepSkin.path("carrot")) as Texture2D
		if carrot_tex != null:
			(carrot as Sprite3D).texture = carrot_tex
	# 河面流动波光：皮肤可以整个关掉它（冰雪就关）。没关的，波光图也要跟着换 ——
	# 自带河面图的皮肤用它自己那张当波光源（见 _apply_river_glow_material），
	# 只换显隐不换图的话，晚到的皮肤会顶着默认草地那条青蓝流光。
	var flow := find_child("PrepRiverFlowBottom", true, false)
	if is_instance_valid(flow):
		flow.visible = PrepSkin.river_glow()
		var flow_mat := (flow as MeshInstance3D).material_override
		if flow_mat is ShaderMaterial:
			_apply_river_glow_material(flow_mat as ShaderMaterial)
	# 萤火虫是 CPUParticles3D，颜色走 color_ramp（三档：淡入/亮/淡出）。
	var fireflies := find_child("PrepFireflies", true, false)
	if fireflies is CPUParticles3D:
		var ramp := (fireflies as CPUParticles3D).color_ramp
		if ramp != null:
			var tint := PrepSkin.firefly_color()
			ramp.colors = PackedColorArray([
				Color(tint.r, tint.g, tint.b, 0.0),
				Color(tint.r, tint.g, tint.b, 0.85),
				Color(tint.r, tint.g, tint.b, 0.0)])
			(fireflies as CPUParticles3D).color_ramp = ramp
	if _shop != null:
		_shop.reapply_skin()
	# 萤火虫还是樱花瓣（PrepSkin.ambient）。刷新特效不用这里管：每次点刷新时现问皮肤。
	_apply_prep_ambient_kind(fireflies, find_child("PrepPetalFall", true, false))

func _move_river_layer(node_name: String) -> void:
	var node := find_child(node_name, true, false)
	if node is Node3D:
		var at := (node as Node3D).position
		(node as Node3D).position = Vector3(at.x, at.y, PREP_BOARD_GROUND_CENTER.z + river_z_offset())


func _swap_prep_skin_plane(node_name: String, slot: String) -> void:
	var node := find_child(node_name, true, false)
	if not (node is MeshInstance3D):
		return
	var mat := (node as MeshInstance3D).material_override
	if not (mat is StandardMaterial3D):
		return
	var tex := ResourceLoader.load(PrepSkin.path(slot)) as Texture2D
	if tex != null:
		(mat as StandardMaterial3D).albedo_texture = tex
	(mat as StandardMaterial3D).albedo_color = PrepSkin.tint()

func _build(staged: bool = false) -> void:
	if not LocaleManager.locale_changed.is_connected(_on_locale_changed):
		LocaleManager.locale_changed.connect(_on_locale_changed)
	# 面板的依赖与信号必须在**构建之前**接好：build_* 里会用到 overlay 与 host，
	# 也会把按钮的 pressed 连到面板自己的方法上。放到末尾接的话，
	# 构建期 overlay 还是 null —— 表现是长按详情静默失效，不报错。
	_shop.setup(self, _overlay, _on_portrait_card_hover)
	_synergy.setup(_overlay)
	_stats.setup(_overlay)
	_treasure.setup(self, _overlay, _on_portrait_card_hover)
	_board_hud.setup(_prep_display_unit_def, _board_cell_quad, cell_size, board_cell_rest_line)
	if not _board_hud.state_changed.is_connected(_refresh_all):
		_board_hud.state_changed.connect(_refresh_all)
		_board_hud.visuals_dirty.connect(_on_board_visuals_dirty)
	if not _treasure.pick_requested.is_connected(_pick_treasure):
		_treasure.pick_requested.connect(_pick_treasure)
		_treasure.claim_requested.connect(_claim_pending_treasure_round)
		_treasure.state_changed.connect(_refresh_all)
	if not _synergy.altar_requested.is_connected(_on_golden_altar):
		_synergy.altar_requested.connect(_on_golden_altar)
		_synergy.gamble_requested.connect(_on_generous_fate_gamble)
		_synergy.treasure_detail_requested.connect(_treasure.show_detail)
	if not _shop.card_selected.is_connected(_on_shop_card_selected):
		_shop.card_selected.connect(_on_shop_card_selected)
		_shop.buy_requested.connect(_on_shop_buy_requested)
		_shop.detail_requested.connect(_show_shop_detail)
		_shop.picker_toggled.connect(_on_shop_picker_toggled)
		_shop.refresh_requested.connect(_on_refresh_shop)
		_shop.message_requested.connect(show_message)
		_shop.state_changed.connect(_refresh_all)
		# 11.11：从商店拖卡 = 要买了，属性卡立刻收起（顺便取消选中，拖回去也不再冒出来）
		_shop.drag_started.connect(func(payload: Dictionary) -> void:
			if str(payload.get("kind", "")) == "shop":
				_shop.selected = -1
				_sync_shop_detail_card())
	if not NetworkService.economy_receipt.is_connected(_on_carrot_economy_receipt):
		NetworkService.economy_receipt.connect(_on_carrot_economy_receipt)

	var bg := ColorRect.new()
	bg.color = Color(0.38, 0.70, 0.88)
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(bg)
	bg.z_index = -21

	# 满屏 2D 背景垫底：用同一张棋盘 base 图，KEEP_ASPECT_COVERED 铺满任何屏幕；
	# 3D 视口已设透明，棋盘没盖到的角落就露出这张图的草地，不再有黑角。
	# （存成成员：皮肤晚到时要能把它换掉，见 reapply_prep_skin。）
	_sky_background = TextureRect.new()
	_sky_background.name = "PrepFullscreenBackground"
	_sky_background.texture = PrepWidgets.skin_texture(PrepSkin.path("board"))
	_sky_background.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_sky_background.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	_sky_background.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_sky_background.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_sky_background.z_index = -20
	# 皮肤的 brightness。只染这张图自己（self_modulate），挂在它下面的特效不跟着暗。
	# 挂了自写 shader 的底图不吃这个染色，要 shader 自己乘（樱花的树影 shader 有 brightness 参数）。
	_sky_background.self_modulate = PrepSkin.tint()
	add_child(_sky_background)
	# 11.12：草地上的光斑跟着风一明一暗（默认青草地皮肤才开）
	PrepSunDappleScript.apply(_sky_background, PrepSkin.shown_id() == PrepSkin.DEFAULT_ID)
	# 符文石的光 + 树旁的光蝴蝶（只在默认青草地）
	var lawn_fx := preload("res://scenes/prep/PrepLawnFx.gd").new()
	_sky_background.add_child(lawn_fx)
	lawn_fx.visible = PrepSkin.shown_id() == PrepSkin.DEFAULT_ID
	# 11.16：夜荧光皮肤自己的一套（星星灯 / 石灯笼 / 荧光蛾 / 蘑菇孢子 / 游走的荧光团）
	var night_fx := PrepNightFxScript.new()
	_sky_background.add_child(night_fx)
	night_fx.visible = PrepSkin.shown_id() == PrepNightFxScript.SKIN_ID
	# 11.16：樱花皮肤的一套（树影摇晃 / 石灯笼 / 蝴蝶 / 花吹雪）
	PrepSakuraFxScript.apply_shade(_sky_background, PrepSkin.shown_id() == PrepSakuraFxScript.SKIN_ID)
	var sakura_fx := PrepSakuraFxScript.new()
	_sky_background.add_child(sakura_fx)
	sakura_fx.visible = PrepSkin.shown_id() == PrepSakuraFxScript.SKIN_ID
	if staged:
		StartupTrace.mark("tutorial_background_built")
		await get_tree().process_frame
	_setup_prep_river_background()
	if staged:
		StartupTrace.mark("tutorial_board_built")
		await get_tree().process_frame

	var root := VBoxContainer.new()
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.offset_left = 12
	root.offset_top = 10
	root.offset_right = -12
	root.offset_bottom = -10
	root.add_theme_constant_override("separation", 6)
	add_child(root)
	# 左边的种族羁绊栏、上面一排、商店：整块让开灵动岛 / 圆角 / 手势条（ui/services/SafeArea.gd）。
	# 棋盘不受影响：3D 石台是全屏固定的，格子圆圈每帧按投影重新对齐（_tick_prep_board_layout_guard）。
	SafeArea.track(root)

	_build_top_bar(root)
	if staged:
		await get_tree().process_frame
	_build_rest(root)
	if staged:
		StartupTrace.mark("tutorial_controls_built")
		await get_tree().process_frame

	# 调试空间框：满屏覆盖层，扫描整棵界面树，把每个可见控件的矩形用黑边画出来。
	if SHOW_SPACE_FRAMES:
		var space_overlay := SpaceFrameDebugOverlay.new()
		space_overlay.name = "SpaceFrameDebugOverlay"
		space_overlay.scan_root = self
		add_child(space_overlay)

	# 调试判定线条：满屏覆盖层，扫描整棵界面树，画出每个按钮的点击判定区域。
	if SHOW_HIT_AREAS:
		var hit_overlay := HitAreaDebugOverlay.new()
		hit_overlay.name = "HitAreaDebugOverlay"
		hit_overlay.scan_root = self
		add_child(hit_overlay)

	# 面板节点**最后**才进树：加在前面会把所有兄弟节点的次序整体后移，
	# 而 PrepUI 的注释明确记着树顺序影响输入拾取。加在末尾则原有次序一字不动。
	# 零尺寸 + IGNORE：它只是逻辑宿主，不参与布局也不吃输入 ——
	# 商店的可见控件仍在原位（顶层 ShopSideControls 与主布局里的弹窗）。
	if _shop.get_parent() == null:
		_shop.name = "ShopPanel"
		_shop.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_shop.custom_minimum_size = Vector2.ZERO
		add_child(_shop)
	if _synergy.get_parent() == null:
		_synergy.name = "SynergyPanel"
		_synergy.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_synergy.custom_minimum_size = Vector2.ZERO
		add_child(_synergy)
	if _stats.get_parent() == null:
		_stats.name = "BattleStatsPanel"
		_stats.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_stats.custom_minimum_size = Vector2.ZERO
		add_child(_stats)
	if _treasure.get_parent() == null:
		_treasure.name = "TreasureChoicePanel"
		_treasure.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_treasure.custom_minimum_size = Vector2.ZERO
		add_child(_treasure)
	if _board_hud.get_parent() == null:
		_board_hud.name = "BoardHud"
		_board_hud.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_board_hud.custom_minimum_size = Vector2.ZERO
		add_child(_board_hud)


func _on_locale_changed(_locale: String) -> void:
	for update_caption in _localized_prep_captions:
		update_caption.call()
	_refresh_start_button_label()
	_refresh_round_info_label()
	_board_hud.refresh_board()
	_board_hud.refresh_bench()
	_shop.refresh()
	_sync_shop_detail_card()
	if is_instance_valid(_synergy._left_panel):
		_synergy.refresh()
	_refresh_owned_treasure_logos()
	if _merc_picker_open:
		_refresh_mercenary_overlay()
	if _team_mercs_open and is_instance_valid(_team_mercs_empty_label):
		_team_mercs_empty_label.text = tr("ui_team_mercs_empty")
		_update_team_mercs_row_labels()
	_refresh_carrot_counter()
	_refresh_chat_scope_button()
	for phrase_id in _chat_phrase_buttons:
		_chat_phrase_buttons[phrase_id].text = ChatPhrases.text(phrase_id)
	for label in _chat_record_texts:
		label.text = _chat_record_texts[label].call()
	if is_instance_valid(_stats._stats_popup) and _stats._stats_popup.visible:
		_stats._refresh_popup()

# 横长条九宫格：先把整张图缩到显示高度（切边按贴图像素算），只切左右两端
# These plates use fixed art across rounds. StyleBox margins remain per control.
static var _scaled_plate_textures: Dictionary = {}


func _scaled_slice(path: String, k: float, left: int, right: int) -> StyleBoxTexture:
	var tex: ImageTexture
	var cached = _scaled_plate_textures.get(path)
	if cached != null and cached.scale == k:
		tex = cached.texture
	if tex == null:
		var src := PrepWidgets.cached_texture(path)
		var image := src.get_image()
		if image.is_compressed():
			image.decompress()
		image.generate_mipmaps()
		tex = ImageTexture.create_from_image(image)
		tex.set_size_override(Vector2i(roundi(image.get_width() * k), roundi(image.get_height() * k)))
		_scaled_plate_textures[path] = {"scale": k, "texture": tex}
	var sb := StyleBoxTexture.new()
	sb.texture = tex
	sb.texture_margin_left = left * k
	sb.texture_margin_right = right * k
	return sb


func _build_top_bar(root: VBoxContainer) -> void:
	var top := SellDropPanel.new()
	top.screen = self
	top.custom_minimum_size = Vector2(0, 68)
	PrepWidgets.apply_transparent_panel_style(top)
	root.add_child(top)
	var top_content := Control.new()
	top_content.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	top.add_child(top_content)

	var formation_row := HBoxContainer.new()
	formation_row.anchor_left = 0.5
	formation_row.anchor_top = 0.5
	formation_row.anchor_right = 0.5
	formation_row.anchor_bottom = 0.5
	formation_row.offset_left = -470
	formation_row.offset_top = -34
	formation_row.offset_right = 470
	formation_row.offset_bottom = 40
	formation_row.alignment = BoxContainer.ALIGNMENT_CENTER
	formation_row.add_theme_constant_override("separation", 8)
	top_content.add_child(formation_row)

	var player_bar_stack := PrepWidgets.create_formation_health_bar(false)
	formation_row.add_child(player_bar_stack)
	_player_formation_bar = null   # 血条红条已删，只留数字
	_player_formation_hp_label = player_bar_stack.get_child(0) as Label

	_player_formation_art = _create_formation_crystal(false)
	formation_row.add_child(_player_formation_art)

	var battle := GloryBusyButtonScript.new()
	_start_battle_button = battle
	battle.custom_minimum_size = START_BTN_SIZE
	battle.focus_mode = Control.FOCUS_NONE
	battle.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	# The original Button retains all input and async behavior; the sprite is visual only.
	for state in ["normal", "hover", "pressed", "focus", "disabled"]:
		battle.add_theme_stylebox_override(state, StyleBoxEmpty.new())
	battle.button_down.connect(_on_start_battle_input_down)
	battle.pressed.connect(_on_start_battle)
	_ready_orbit_glow = ReadyOrbitGlowScript.new()
	battle.add_child(_ready_orbit_glow)
	_ready_orbit_glow.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	# 11.12 用户的新图：左端双剑 + 叶子、右端叶子的金框长条（assets/ui/prep/start_button_v2.png，
	# 1420×200）。九宫格只拉中间，两端花纹不变形；字写在双剑右边的空白里。
	var ready_art := Panel.new()
	ready_art.add_theme_stylebox_override("panel", _scaled_slice(START_PLATE_PATH, float(START_BTN_SIZE.y) / 200.0, 290, 120))
	ready_art.mouse_filter = Control.MOUSE_FILTER_IGNORE
	battle.add_child(ready_art)
	ready_art.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var battle_label := Label.new()          # 单独 Label：_refresh_start_button_label 会改它的文字
	battle_label.text = tr("ui_start_battle_btn")
	battle_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	battle_label.z_index = 2
	battle_label.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	battle_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	battle_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	battle_label.offset_left = 66
	battle_label.offset_right = -14
	# 11.12：跟萝卜营地同一套字（思源黑体粗，UnitDetailCard.font）
	battle_label.add_theme_font_override("font", preload("res://ui/components/UnitDetailCard.gd").font(false, 900))
	battle_label.add_theme_font_size_override("font_size", 17)
	battle_label.add_theme_color_override("font_color", READY_BTN_TEXT_DEFAULT)
	battle_label.add_theme_color_override("font_outline_color", Color(1.0, 0.95, 0.79, 0.65))
	battle_label.add_theme_constant_override("outline_size", 1)
	battle.add_child(battle_label)
	battle.bind_content_label(battle_label)
	# 11.15 用户反馈「开始按钮很不显眼」：加一套提示光（背后暖金柔光呼吸 + 每 2.4 秒一道扫光 + 几颗小星星），
	# 和底部卷轴 / 钱袋的提示光是同一个组件，比它们更亮更勤。只画不吃点击，不改按钮本身的位置和缩放。
	var start_glint := PrepGlintFx.new()
	start_glint.halo_alpha = Vector2(0.55, 0.95)
	start_glint.halo_grow = Vector2(1.28, 2.3)
	start_glint.sweep_every = 2.4
	start_glint.sparkle_count = 7
	start_glint.setup(battle, PrepWidgets.cached_texture(START_PLATE_PATH))
	battle.set_idle_text(tr("ui_start_battle_btn"))
	_start_battle_label = battle_label
	# (3) Round number + next battle type (PVE / PVP / BOSS), stacked under the button.
	var battle_col := VBoxContainer.new()
	battle_col.alignment = BoxContainer.ALIGNMENT_BEGIN
	battle_col.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	battle_col.add_theme_constant_override("separation", 2)
	battle_col.add_child(battle)
	var round_lbl := Label.new()
	round_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	round_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	round_lbl.add_theme_font_override("font", preload("res://ui/components/UnitDetailCard.gd").font(false, 800))
	round_lbl.add_theme_font_size_override("font_size", 16)
	round_lbl.add_theme_color_override("font_color", Color("59381c"))
	round_lbl.add_theme_color_override("font_outline_color", Color(1.0, 0.97, 0.84, 0.45))
	round_lbl.add_theme_constant_override("outline_size", 1)
	_round_info_label = round_lbl
	var round_panel := PanelContainer.new()
	round_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	round_panel.custom_minimum_size = Vector2(184, 28)
	round_panel.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	# Crop only the transparent top/bottom padding in the generated plate.
	# The original PNG remains intact and text stays independently localized.
	# 11.12 用户的新图：两头卷起的羊皮纸长条（assets/ui/prep/round_plate_v2.png，1613×200），
	# 只拉中间，两头的卷轴不变形
	var round_style := _scaled_slice(ROUND_PLATE_PATH, 28.0 / 200.0, 150, 150)
	round_style.content_margin_left = 22.0
	round_style.content_margin_right = 22.0
	round_style.content_margin_top = 0.0
	round_style.content_margin_bottom = 0.0
	round_panel.add_theme_stylebox_override("panel", round_style)
	round_panel.add_child(round_lbl)
	battle_col.add_child(round_panel)
	formation_row.add_child(battle_col)

	# Top-right: per-player ready indicator (6 colored dots, ✓ when ready).
	_build_ready_indicator()

	_enemy_formation_art = _create_formation_crystal(true)
	formation_row.add_child(_enemy_formation_art)

	var enemy_bar_stack := PrepWidgets.create_formation_health_bar(true)
	formation_row.add_child(enemy_bar_stack)
	_enemy_formation_bar = null   # 血条红条已删，只留数字
	_enemy_formation_hp_label = enemy_bar_stack.get_child(0) as Label

func _build_rest(root: VBoxContainer) -> void:
	_build_top_actions()

	var body := HBoxContainer.new()
	body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", 8)
	root.add_child(body)

	var left_drop := SellDropPanel.new()
	left_drop.screen = self
	left_drop.custom_minimum_size = Vector2(260, 0)
	PrepWidgets.apply_transparent_panel_style(left_drop)
	body.add_child(left_drop)
	# 种族羁绊面板：不滚动，直接把 VBox 放进面板（内容确定放得下）。
	#
	# ★ 10.08 反馈第 4 条：准备头像改回上下两行后，左上角那两个头像会压到这一栏
	#   顶上（实测头像 y ∈ [8,124]，而这一栏原来从 y=84 就开始 ⇒ 重叠 40px）。
	#   用户在反馈里点名「把羁绊/宝藏等文本及图标向下挪动，给上下两行腾位置」。
	#   这里在最前面插一个定高占位，把整栏内容推到两行头像底下。
	# ★ 10.09 反馈第 2 条：那次让出 132px 是**让多了**（实测头像底边与羁绊栏之间还空 92px），
	#   腾出来的位置本来要给左下角宝藏 logo 留路，结果两个金钱宝藏按钮反被顶进宝藏区。
	#   占位高度见 `SELL_LEFT_PANEL_TOP_RESERVE`（现在只留 8px 间距）。
	var left_stack := VBoxContainer.new()
	left_stack.add_theme_constant_override("separation", 0)
	left_drop.add_child(left_stack)
	var ready_avatar_reserve := Control.new()
	ready_avatar_reserve.custom_minimum_size = Vector2(0, SELL_LEFT_PANEL_TOP_RESERVE)
	ready_avatar_reserve.mouse_filter = Control.MOUSE_FILTER_IGNORE
	left_stack.add_child(ready_avatar_reserve)
	_synergy._left_panel = VBoxContainer.new()
	_synergy._left_panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_synergy._left_panel.add_theme_constant_override("separation", 8)
	left_stack.add_child(_synergy._left_panel)

	var center_host := Control.new()
	center_host.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	center_host.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body.add_child(center_host)

	# 待命区背景已改为 3D 地面 quad（见 PrepBoardModels._add_prep_standby_bg_plane），不再用 2D 贴图。

	var center := VBoxContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	center.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	center.size_flags_vertical = Control.SIZE_EXPAND_FILL
	center.add_theme_constant_override("separation", 6)
	center_host.add_child(center)

	_treasure.build_overlay()

	_treasure.build_logos_panel()

	var board_and_bench := HBoxContainer.new()
	board_and_bench.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	board_and_bench.size_flags_vertical = Control.SIZE_EXPAND_FILL
	board_and_bench.alignment = BoxContainer.ALIGNMENT_BEGIN
	board_and_bench.add_theme_constant_override("separation", 8)
	center.add_child(board_and_bench)

	# 待命区容器：只当 8 个待命格子的父节点 + 投影原点用。它的位置在投影里会被减掉，
	# 摆哪都不影响格子出现的位置（格子由 STANDBY_SPOTS 的 3D 投影定位），所以保持最简。
	var left_bench := Control.new()
	left_bench.name = "StandbyFrame"
	_board_hud.bench_row = left_bench
	_board_hud.standby_frame = left_bench
	left_bench.mouse_filter = Control.MOUSE_FILTER_IGNORE
	center_host.add_child(left_bench)
	for i in mini(GameState.BENCH_SLOTS, STANDBY_SLOT_COUNT):
		var standby_slot := _create_bench_portrait_card(i)
		# 位置/大小/多边形由 _realign_prep_standby_cells 每帧按 STANDBY_SPOTS 投影设定。
		left_bench.add_child(standby_slot)

	var board_frame := Control.new()
	var board_size := _board_hud.grid_size()
	board_frame.custom_minimum_size = board_size
	board_frame.size = board_size
	board_frame.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN   # 棋盘框靠左（C 需求）
	board_frame.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	board_frame.mouse_filter = Control.MOUSE_FILTER_IGNORE   # 同上：布局框不吃点击
	board_and_bench.add_child(board_frame)

	_setup_prep_board_model_view(board_frame)

	_board_hud.grid = Control.new()
	_board_hud.grid.custom_minimum_size = board_size
	_board_hud.grid.size = board_size
	_board_hud.grid.position = board_grid_offset
	_board_hud.grid.mouse_filter = Control.MOUSE_FILTER_IGNORE   # 同上：格子自己接输入
	board_frame.add_child(_board_hud.grid)
	_board_hud.readability_layer = BoardReadabilityLayerScene.instantiate() as BoardReadabilityLayer
	_board_hud.readability_layer.name = "PrepBoardReadabilityLayer"
	_board_hud.readability_layer.configure_prep()
	_board_hud.readability_layer.set_guides_enabled(PlayerProfile.board_readability_enabled)
	_board_hud.readability_layer.set_low_quality(VFXManager.get_quality_tier() == VFXQualityBudget.Tier.LOW)
	_board_hud.readability_layer.set_direction_texts(tr("board_frontline"), tr("board_backline"))
	_board_hud.grid.add_child(_board_hud.readability_layer)
	# 棋盘正中的计数图案**不在这一层**：它是 3D 贴地面片（PrepBoardModels 建），
	# 位置由棋盘 UV 中点决定，不再需要每帧按 16 格投影质心对齐。见
	# `_add_prep_deploy_counter_layer()` 与 `_sync_prep_board_readability_state()`。
	for i in GameConstants.CELL_COUNT:
		var cell := BoardCellButton.new()
		cell.board_index = i
		cell.screen = self
		cell.hud = _board_hud
		cell.drag_owner = self
		cell.drag_allowed = can_edit_formation
		var quad := _board_cell_quad(i, board_size)
		var bounds := Rect2(quad[0], Vector2.ZERO)
		for point in quad:
			bounds = bounds.expand(point)
		var hit_bounds := bounds.grow(18.0)
		cell.position = hit_bounds.position
		cell.size = hit_bounds.size
		cell.custom_minimum_size = hit_bounds.size
		var local_circle := PackedVector2Array()
		var circle_center := bounds.get_center() - hit_bounds.position
		var radius := minf(bounds.size.x, bounds.size.y) * 0.32
		for segment in BOARD_CELL_SEGMENTS:
			var angle := TAU * float(segment) / float(BOARD_CELL_SEGMENTS)
			local_circle.append(circle_center + Vector2(cos(angle), sin(angle)) * radius)
		cell.configure_polygon(local_circle)
		cell.add_theme_font_size_override("font_size", 11)
		cell.add_theme_color_override("font_outline_color", Color(0.01, 0.01, 0.01, 0.96))
		cell.add_theme_constant_override("outline_size", 2)
		cell.add_theme_stylebox_override("normal", _board_hud.empty_style)
		cell.add_theme_stylebox_override("hover", _board_hud.hover_style)
		cell.add_theme_stylebox_override("pressed", _board_hud.hover_style)
		cell.add_theme_stylebox_override("focus", _board_hud.hover_style)
		cell.pressed.connect(_on_board_activated.bind(i, cell))
		_overlay.attach_long_press(cell, func(): _inspect_board_cell(i))
		_board_hud.grid.add_child(cell)
		_board_hud.buttons.append(cell)
		var relation_overlay := RelationProgressOverlay.new()
		relation_overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		relation_overlay.z_index = 8
		cell.add_child(relation_overlay)
		_board_hud.relation_overlays.append(relation_overlay)
		var caption := PrepWidgets.make_cell_caption()
		# 棋盘：跟「圆圈真正的中心」定位（在 _fit_cell_to_screen_polygon 里按椭圆质心摆），补透视。
		caption.set_meta("caption_centroid", true)
		caption.set_meta("caption_dx", BOARD_CAPTION_DX)      # 左右像素微调
		caption.set_meta("caption_drop", BOARD_CAPTION_DROP)  # 相对格子高度往下的比例（负=往上，绕圆心）
		cell.add_child(caption)
		_board_hud.cell_captions.append(caption)
	_sync_prep_board_readability_geometry()
	_sync_prep_board_readability_state()

	var right_board_spacer := Control.new()
	right_board_spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	# 主犯：手机宽屏(aspect=expand)下棋盘投影右移，右列格子滑进这个占位控件底下，
	# 它默认 STOP 且树顺序在 board_frame 之后（拾取优先），把右列点击全吃了。
	right_board_spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	board_and_bench.add_child(right_board_spacer)

	# 以下按原顺序逐段构建。**顺序不能动**：树顺序决定输入拾取优先级，
	# 换先后会让右列棋格被后面的控件吃掉点击（见段内注释）。
	# 拆分前后用 tools/prep_tree_snapshot.tscn 比对过完整节点树（303 个节点），
	# 路径、类名、次序、z_index、visible、mouse_filter 全部逐字节一致。
	_shop.build_button_and_purse(body, center_host, center)
	_shop.build_popup(body, center_host)
	_shop.build_hand_cards(body, center_host)
	_build_sell_zone_and_refresh(body, center_host)
	_build_merc_panels(body, center_host)
# 出售区与商店刷新按钮。由 _build_rest 拆出（D2）。
# 原函数 638 行，全函数只有 2 处完全干净的切点 —— body 与 center_host
# 两个局部量跨越几乎整段。所以切点取在「除它们之外没有其它局部量跨越」处，
# 这些容器以参数传入（段内只读，不重新赋值）。
func _build_sell_zone_and_refresh(body: HBoxContainer, center_host: Control) -> void:
	# 出售区域覆盖层本身做成 SellDropPanel：放下去直接卖，不靠穿透传递
	var sell_overlay := SellDropPanel.new()
	sell_overlay.screen = self
	sell_overlay.is_sell_zone = true  # 唯一的有效出售区：拖动棋盘/待命单位时点亮的红色区域
	_shop.sell_overlay = sell_overlay
	_shop.sell_overlay.visible = false
	_shop.sell_overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	# 常驻底部中央（与商店弹窗同一位置），独立于商店弹窗：仅拖拽 board/bench 单位时显示。
	# z_index 高于弹窗(40)：弹窗开着时红区盖在弹窗上，丢上来直接卖，不会误触购买。
	_shop.sell_overlay.z_index = 50
	# ★ 10.08 反馈第 9 条（**保留原尺寸**）。
	#
	#   现象：拖棋子到「商店卡片」或「金图标」上松手，卖不掉。
	#   根因：那些位置既没有红区接收，也没有兜底 —— 未落在实际拖放目标上的松手
	#   会走到 PrepBoardController._on_drag_ended()，被 _snap_drop_to_nearest()
	#   **吸附回最近的棋盘/待命格**，于是变成「什么都没发生」。
	#
	#   修法：**不动这里的几何**。红色可见区保持原大小（高 150 的底部中央一条），
	#   命中范围由 PrepBoardController._point_in_sell_coverage() 单独判定
	#   （红区 ∪ 商店弹窗 ∪ 侧栏钱袋/金图标/刷新键），在 _on_drag_ended 里抢先按出售处理。
	#
	# ★ 为什么不能把红区放大去覆盖（10.08c 真机回归，血的教训）：
	#   把红区撑大后它会压住商店刷新按钮（用户报「商店打开后没有刷新按钮」），
	#   并且盖住待命区导致棋子拖不回去（用户报「售卖区被异常放大，棋子无法回到待命区」）。
	#   ⇒ **视觉区与命中区必须解耦**：看得见的红区维持原样，看不见的命中范围才放宽。
	_shop.sell_overlay.anchor_left = 0.5
	_shop.sell_overlay.anchor_right = 0.5
	_shop.sell_overlay.anchor_top = 1.025
	_shop.sell_overlay.anchor_bottom = 1.025
	_shop.sell_overlay.offset_left = -_shop.SHOP_POPUP_SIZE.x * 0.5
	_shop.sell_overlay.offset_right = _shop.SHOP_POPUP_SIZE.x * 0.5
	_shop.sell_overlay.offset_top = -_shop.SHOP_POPUP_SIZE.y + 80
	_shop.sell_overlay.offset_bottom = 0
	var sell_style := StyleBoxFlat.new()
	sell_style.bg_color = Color(0.34, 0.07, 0.07, 0.94)
	sell_style.border_color = Color(0.94, 0.35, 0.25, 0.92)
	sell_style.set_border_width_all(2)
	sell_style.set_corner_radius_all(4)
	_shop.sell_overlay.add_theme_stylebox_override("panel", sell_style)
	center_host.add_child(_shop.sell_overlay)
	var sell_label := Label.new()
	sell_label.text = "ui_sell_zone"
	sell_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	sell_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	sell_label.add_theme_font_size_override("font_size", 24)
	sell_label.add_theme_color_override("font_color", Color(1.0, 0.86, 0.72))
	_shop.sell_overlay.add_child(sell_label)

	# 只包住刷新按钮的小框（132×132）。锚在面板右侧中间，别再撑成巨框吃卡片点击。
	# 要移动刷新：改下面 4 个 offset（框小才不会误吃点击）；锚点保持 left≤right、都在 0~1。
	#
	# ★ 10.06 反馈第 3 条：原来右边缘是 +25（**探出屏幕外、被裁掉一截**），看着「过于边缘」。
	#   现在把它**摆回右侧竖列（佣兵 / 队伍佣兵 / 萝卜营地 / 萝卜计数）的正下方、水平居中**：
	#   该列水平范围是 [W-148, W-8]（side_col，STATS_BTN_SIZE.x=140），列中心 = W-78；
	#   刷新框宽 130 ⇒ offset_left = -78-65 = -143、offset_right = -78+65 = -13。
	#   竖直方向本来就对得上：列底 = 2+64+6+132*3+50 = 518，刷新框顶 = 屏高-200 ≈ 520。
	var refresh_shop := Button.new()
	_shop.refresh_button = refresh_shop
	refresh_shop.text = ""
	refresh_shop.tooltip_text = "ui_refresh_shop_tooltip"
	refresh_shop.flat = true                  # 去默认样式，只显示循环箭头框
	# 直接挂外挂层 =【屏幕坐标】，锚右下角。只剩这一套 offset，改它就能挪按钮。
	refresh_shop.anchor_left = 1.0           
	refresh_shop.anchor_top = 1.0
	refresh_shop.anchor_right = 1.0
	refresh_shop.anchor_bottom = 1.0
	refresh_shop.offset_left = -143
	refresh_shop.offset_top = -200
	refresh_shop.offset_right = -13
	refresh_shop.offset_bottom = -70
	refresh_shop.focus_mode = Control.FOCUS_NONE
	# 11.12：换成新的金色圆框（摆放界面那批按钮里的圆框），框里先垫一层代码画的羊皮纸底
	var refresh_disc := preload("res://scenes/prep/PrepRefreshDisc.gd").new()
	refresh_disc.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	refresh_shop.add_child(refresh_disc)
	var refresh_frame := TextureRect.new()
	refresh_frame.texture = PrepWidgets.cached_texture(REFRESH_RING_PATH)
	refresh_frame.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	refresh_frame.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	refresh_frame.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	refresh_frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
	refresh_shop.add_child(refresh_frame)
	# 框中间的图案：青草地火焰 / 冰雪雪花 / 樱花 / 夜荧光月牙，跟着皮肤换。
	var refresh_emblem := PrepRefreshEmblem.new()
	refresh_emblem.name = "PrepRefreshEmblem"
	refresh_emblem.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	refresh_shop.add_child(refresh_emblem)
	_shop.refresh_emblem = refresh_emblem
	refresh_shop.pressed.connect(_on_refresh_shop_control_pressed)
	_shop.side_controls.add_child(refresh_shop)
	# 外挂层铺满屏幕，刷新按钮需独立避开刘海、圆角与手势条。
	SafeArea.track(refresh_shop)

	var refresh_icon := Label.new()
	_shop.refresh_icon = refresh_icon
	refresh_icon.text = "↻"
	refresh_icon.visible = false              # 框已自带循环箭头，隐藏文字图标（旋转动画无害）
	refresh_icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	refresh_icon.anchor_left = 0.5
	refresh_icon.anchor_top = 0.5
	refresh_icon.anchor_right = 0.5
	refresh_icon.anchor_bottom = 0.5
	refresh_icon.offset_left = -14
	refresh_icon.offset_top = -22
	refresh_icon.offset_right = 14
	refresh_icon.offset_bottom = 2
	refresh_icon.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	refresh_icon.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	refresh_icon.add_theme_font_size_override("font_size", 19)
	refresh_icon.pivot_offset = Vector2(14, 12)
	refresh_shop.add_child(refresh_icon)

	var refresh_cost_label := Label.new()
	_shop.refresh_cost_label = refresh_cost_label
	refresh_cost_label.text = tr("ui_free")
	refresh_cost_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	# 11.05 用户要求：「免费 / 价格」写在按钮外面 —— 放在框底下、「刷新」两字的下一行。
	# 框里只留按皮肤画的图案（PrepRefreshEmblem）。
	refresh_cost_label.anchor_left = 0.5
	refresh_cost_label.anchor_top = 1.0
	refresh_cost_label.anchor_right = 0.5
	refresh_cost_label.anchor_bottom = 1.0
	refresh_cost_label.offset_left = -40
	refresh_cost_label.offset_top = 22
	refresh_cost_label.offset_right = 40
	refresh_cost_label.offset_bottom = 48
	refresh_cost_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	refresh_cost_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	refresh_cost_label.pivot_offset = Vector2(40, 13)
	refresh_cost_label.rotation_degrees = -4.0
	refresh_cost_label.add_theme_font_size_override("font_size", 18)
	refresh_cost_label.add_theme_color_override("font_color", Color(1.0, 0.86, 0.30))
	refresh_cost_label.add_theme_color_override("font_outline_color", Color(0.20, 0.04, 0.01, 0.98))
	refresh_cost_label.add_theme_constant_override("outline_size", 3)
	refresh_shop.add_child(refresh_cost_label)
	var refresh_action_label := Label.new()
	refresh_action_label.text = "ui_refresh"
	refresh_action_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	refresh_action_label.anchor_left = 0.0
	refresh_action_label.anchor_top = 1.0
	refresh_action_label.anchor_right = 1.0
	refresh_action_label.anchor_bottom = 1.0
	refresh_action_label.offset_top = -4
	refresh_action_label.offset_bottom = 24
	refresh_action_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	refresh_action_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	refresh_action_label.add_theme_font_size_override("font_size", 19)
	refresh_action_label.add_theme_color_override("font_color", Color(1.0, 0.94, 0.72))
	refresh_action_label.add_theme_color_override("font_outline_color", Color(0.12, 0.04, 0.01, 0.98))
	refresh_action_label.add_theme_constant_override("outline_size", 4)
	refresh_shop.add_child(refresh_action_label)


# 佣兵面板与雇佣浮层。由 _build_rest 拆出（D2）。
# 原函数 638 行，全函数只有 2 处完全干净的切点 —— body 与 center_host
# 两个局部量跨越几乎整段。所以切点取在「除它们之外没有其它局部量跨越」处，
# 这些容器以参数传入（段内只读，不重新赋值）。
func _build_merc_panels(body: HBoxContainer, center_host: Control) -> void:
	_shop_refresh_burn = PrepShopRefreshBurnScript.new()
	add_child(_shop_refresh_burn)
	_shop_refresh_burn.setup(
		_shop._shop_background,
		_shop.refresh_button,
		SHOP_SCROLL_BURN_SHADER
	)

	var right_drop := PanelContainer.new()
	right_drop.custom_minimum_size = Vector2(110, 0)
	right_drop.mouse_filter = Control.MOUSE_FILTER_IGNORE
	PrepWidgets.apply_transparent_panel_style(right_drop)
	body.add_child(right_drop)
	_merc_scroll = TouchScrollContainer.new()
	_merc_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_merc_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_merc_scroll.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_merc_scroll.add_theme_stylebox_override("panel", StyleBoxEmpty.new())
	right_drop.add_child(_merc_scroll)
	_merc_panel = VBoxContainer.new()
	_merc_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_merc_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_merc_panel.add_theme_constant_override("separation", 8)
	_merc_scroll.add_child(_merc_panel)

	# 佣兵选择层已迁进 ModalStack（C-11 的 C3）：这里不再建常驻 content。
	# push() 接管 content、pop() 会销毁它，常驻一份再靠 visible 开关的老做法
	# 会在 close_all / owner 释放之后留下死指针。content 每次打开现建、关闭即弃，
	# 宿主矩形与 modal_closed 的接线由 _build_team_mercs_overlay() 统一装配
	# （两层共用同一个 center_host 与同一条 modal_closed 连接）。
	_build_team_mercs_overlay(center_host)

	_build_detail_popups()
# 摆放界面羊皮纸按钮上的字：思源黑体粗、深棕；压在图上的加一圈浅色细描边
func _style_prep_button_label(label: Label, font_size: int, outline := true) -> void:
	label.add_theme_font_override("font", preload("res://ui/components/UnitDetailCard.gd").font(false, 800))
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", PREP_BUTTON_INK)
	label.add_theme_color_override("font_outline_color", PREP_BUTTON_OUTLINE)
	label.add_theme_constant_override("outline_size", 3 if outline else 0)


func _bind_prep_caption(label: Label, key: String, button_size: Vector2, font_size: int) -> void:
	var available := button_size * Vector2(label.anchor_right - label.anchor_left,
		label.anchor_bottom - label.anchor_top) - Vector2(6, 2)
	var update := func():
		label.text = tr(key)
		var button := label.get_parent() as Button
		button.accessibility_name = label.text
		_fit_prep_caption(label, font_size, available)
	label.clip_text = true
	_localized_prep_captions.append(update)
	update.call()


func _build_top_actions() -> void:
	# 右上角横排：战力推荐 | 统计 | 设定（缩小，A 需求）。加到 self 顶层（z 高，不被 body 拦点击）。
	var top_row := HBoxContainer.new()
	top_row.anchor_left = 1.0
	top_row.anchor_right = 1.0
	top_row.anchor_top = 0.0
	top_row.anchor_bottom = 0.0
	var row_w := TOP_ROW_BTN_SIZE.x * 3.0 + 6.0 * 2.0
	top_row.offset_left = -row_w - 8
	top_row.offset_right = -8
	top_row.offset_top = 2
	top_row.offset_bottom = 2 + TOP_ROW_BTN_SIZE.y
	top_row.alignment = BoxContainer.ALIGNMENT_END
	top_row.add_theme_constant_override("separation", 6)
	top_row.z_index = 20
	add_child(top_row)
	SafeArea.track(top_row)
	# 11.05 换成用户出的整张图（金框 + 图标），字压在框里下沿。
	for item in [
		["ui_power", TOP_POWER_BTN_PATH, _stats.show_power_recommendation],
		["ui_stats", TOP_STATS_BTN_PATH, _stats.show_last_battle],
		["ui_settings", TOP_SETTINGS_BTN_PATH, _open_settings],
	]:
		var button := PrepWidgets.make_art_caption_button("", item[1], TOP_ROW_BTN_SIZE, 12, item[2])
		if item[0] == "ui_settings":
			button.name = "SettingsButton"
		top_row.add_child(button)
		var caption := button.get_node("Caption") as Label
		caption.anchor_left = 0.08
		caption.anchor_right = 0.92
		caption.anchor_top = 0.66
		caption.anchor_bottom = 0.90
		_style_prep_button_label(caption, 12)
		_bind_prep_caption(caption, item[0], TOP_ROW_BTN_SIZE, 12)

	# 佣兵盾牌 / 队伍佣兵：不改，仍竖排，挪到横排下面（A1-a）。宽度保持 140，尺寸不变。
	var side_col := VBoxContainer.new()
	side_col.anchor_left = 1.0
	side_col.anchor_right = 1.0
	side_col.anchor_top = 0.0
	side_col.anchor_bottom = 0.0
	side_col.offset_left = -STATS_BTN_SIZE.x - 8
	side_col.offset_right = -8
	side_col.offset_top = 2 + TOP_ROW_BTN_SIZE.y + 6
	side_col.offset_bottom = 2 + TOP_ROW_BTN_SIZE.y + 6 + MERC_BTN_SIZE.y * 3.0 + 50
	side_col.alignment = BoxContainer.ALIGNMENT_BEGIN
	side_col.add_theme_constant_override("separation", 6)
	side_col.z_index = 20
	add_child(side_col)
	SafeArea.track(side_col)
	# 佣兵按钮：盾牌框 + 下方写「佣兵」（保留原贴图框，不改）
	var merc_btn := PrepWidgets.make_framed_text_button("", MERC_BTN_PATH, MERC_BTN_SIZE, 16, _toggle_merc_picker)
	_merc_button = merc_btn
	var merc_lbl := Label.new()
	merc_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	merc_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	merc_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	# 写在盾牌下面那条空白缎带上
	merc_lbl.anchor_left = 0.2
	merc_lbl.anchor_right = 0.8
	merc_lbl.anchor_top = 0.66
	merc_lbl.anchor_bottom = 0.84
	_style_prep_button_label(merc_lbl, 16, false)
	merc_btn.add_child(merc_lbl)
	_bind_prep_caption(merc_lbl, "ui_mercenary", MERC_BTN_SIZE, 16)
	side_col.add_child(merc_btn)
	# 队伍佣兵检阅台：教学模式没有队友，直接藏
	var team_mercs_btn := PrepWidgets.make_framed_text_button("", TEAM_MERCS_BTN_PATH, MERC_BTN_SIZE, 16, _toggle_team_mercs_picker)
	_team_mercs_button = team_mercs_btn
	var team_mercs_lbl := Label.new()
	team_mercs_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	team_mercs_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	team_mercs_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	team_mercs_lbl.anchor_left = 0.18
	team_mercs_lbl.anchor_right = 0.82
	team_mercs_lbl.anchor_top = 0.66
	team_mercs_lbl.anchor_bottom = 0.84
	_style_prep_button_label(team_mercs_lbl, 15, false)
	team_mercs_btn.add_child(team_mercs_lbl)
	_bind_prep_caption(team_mercs_lbl, "ui_team_mercs", MERC_BTN_SIZE, 15)
	_team_merc_alert = PrepTeamMercAlertScript.new()
	team_mercs_btn.add_child(_team_merc_alert)
	_team_merc_alert.setup(team_mercs_btn, load(TEAM_MERC_ALERT_ATLAS_PATH))
	team_mercs_btn.visible = not GameState.tutorial_mode
	side_col.add_child(team_mercs_btn)

	# 独立的萝卜入口放在两枚既有佣兵按钮下方。
	var carrot_btn := PrepWidgets.make_framed_text_button("", CARROT_BTN_PATH,
		MERC_BTN_SIZE, 16, _toggle_carrot_camp)
	_carrot_button = carrot_btn
	# 10.18：入口提示换成「背后一圈呼吸光 + 右上角小角标」。
	# 换掉的是 10.11 那颗冰蓝白星爆 —— 10 根星芒压在橙色徽章**上面**，Leno 的评价是
	# 「像贴纸 / 镜头光斑，冷暖冲突」。光环放到徽章背后就不压图了，颜色也跟着提示
	# 等级走（一级暖同色、二级转金），不再跟徽章抢色相。
	var carrot_glow: Control = CampEntryGlowScript.new()
	carrot_glow.name = "CarrotCampGlow"
	carrot_glow.visible = false
	carrot_btn.add_child(carrot_glow)
	# ★ 必须排到 0 号位：子节点按树序绘制，而徽章贴图是 make_framed_text_button 先挂的
	#   frame。排在它后面 = 光压在徽章上（正是这次要改掉的毛病）；排到它前面才是「背后」。
	carrot_btn.move_child(carrot_glow, 0)
	# ★ 必须显式铺满：**Button 不是 Container**，新挂上去的子 Control 尺寸不会自己跟上来，
	#   `size` 会停在 (0,0) ⇒ _draw() 里 `peak <= 1.0` 直接 return，**一个像素都画不出来**
	#   （而 `visible` 却是 true —— 门禁只看 visible 就会漏掉这一层）。10.11 实测踩过。
	carrot_glow.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_carrot_entry_glow = carrot_glow
	# 右上角小角标：一级显示石头图标 + 总数，二级换成「4★」。
	# 刻意**不加底板** —— PanelContainer + StyleBoxFlat 会把 procedural_ui_ratchet 顶红，
	# 文字描边在亮草坪上已经够读了（同 carrot_lbl 的写法）。
	var carrot_badge := Control.new()
	carrot_badge.name = "CarrotCampBadge"
	carrot_badge.mouse_filter = Control.MOUSE_FILTER_IGNORE
	carrot_badge.visible = false
	carrot_badge.anchor_left = 0.52
	carrot_badge.anchor_right = 1.0
	carrot_badge.anchor_top = 0.0
	carrot_badge.anchor_bottom = 0.26
	carrot_btn.add_child(carrot_badge)
	_carrot_entry_badge = carrot_badge
	var badge_icon := TextureRect.new()
	badge_icon.texture = UnitDetailCardScript.stone_texture("")
	badge_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	badge_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	badge_icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	badge_icon.anchor_left = 0.0
	badge_icon.anchor_right = 0.46
	badge_icon.anchor_top = 0.0
	badge_icon.anchor_bottom = 1.0
	carrot_badge.add_child(badge_icon)
	_carrot_entry_badge_icon = badge_icon
	var badge_lbl := Label.new()
	badge_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	badge_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	badge_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	badge_lbl.anchor_left = 0.42
	badge_lbl.anchor_right = 1.0
	badge_lbl.anchor_top = 0.0
	badge_lbl.anchor_bottom = 1.0
	badge_lbl.add_theme_font_size_override("font_size", 15)
	badge_lbl.add_theme_color_override("font_outline_color", Color(0.0, 0.0, 0.0, 0.95))
	badge_lbl.add_theme_constant_override("outline_size", 4)
	carrot_badge.add_child(badge_lbl)
	_carrot_entry_badge_label = badge_lbl
	var carrot_lbl := Label.new()
	carrot_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	carrot_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	carrot_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	carrot_lbl.anchor_left = 0.18
	carrot_lbl.anchor_right = 0.82
	carrot_lbl.anchor_top = 0.66
	carrot_lbl.anchor_bottom = 0.84
	_style_prep_button_label(carrot_lbl, 15, false)
	carrot_btn.add_child(carrot_lbl)
	_bind_prep_caption(carrot_lbl, "ui_carrot_camp", MERC_BTN_SIZE, 15)
	carrot_btn.visible = _carrot_ui_visible()
	side_col.add_child(carrot_btn)

	# 萝卜持有量常驻在入口下方，玩家无需打开营地即可查看。
	var carrot_counter := PanelContainer.new()
	carrot_counter.name = "CarrotResourceCounter"
	carrot_counter.custom_minimum_size = Vector2(MERC_BTN_SIZE.x, 32)
	carrot_counter.mouse_filter = Control.MOUSE_FILTER_IGNORE
	carrot_counter.visible = _carrot_ui_visible()
	_carrot_counter_panel = carrot_counter
	var counter_style := StyleBoxFlat.new()
	counter_style.bg_color = Color(0.075, 0.095, 0.055, 0.94)
	counter_style.border_color = Color(0.78, 0.57, 0.20, 0.92)
	counter_style.set_border_width_all(2)
	counter_style.set_corner_radius_all(10)
	counter_style.content_margin_left = 10
	counter_style.content_margin_right = 10
	counter_style.content_margin_top = 3
	counter_style.content_margin_bottom = 3
	carrot_counter.add_theme_stylebox_override("panel", counter_style)
	var counter_row := HBoxContainer.new()
	counter_row.alignment = BoxContainer.ALIGNMENT_CENTER
	counter_row.add_theme_constant_override("separation", 5)
	counter_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	carrot_counter.add_child(counter_row)
	var counter_icon := TextureRect.new()
	counter_icon.custom_minimum_size = Vector2(22, 22)
	counter_icon.texture = load(CARROT_CURRENCY_ICON_PATH)
	counter_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	counter_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	counter_icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	counter_row.add_child(counter_icon)
	_carrot_counter_label = Label.new()
	_carrot_counter_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_carrot_counter_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_carrot_counter_label.add_theme_font_size_override("font_size", 16)
	_carrot_counter_label.add_theme_color_override("font_color", Color(1.0, 0.94, 0.70))
	_carrot_counter_label.add_theme_color_override("font_outline_color", Color(0.02, 0.025, 0.01, 0.95))
	_carrot_counter_label.add_theme_constant_override("outline_size", 2)
	_carrot_counter_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	counter_row.add_child(_carrot_counter_label)
	side_col.add_child(carrot_counter)
	_refresh_carrot_counter()

	# Canvas layers control GUI hit order as well as drawing order. The scrim
	# must sit above the entire board HUD, including controls added after the camp.
	var camp_layer := CanvasLayer.new()
	camp_layer.name = "CarrotCampLayer"
	camp_layer.layer = 1
	add_child(camp_layer)
	var camp_host := Control.new()
	camp_host.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	camp_host.mouse_filter = Control.MOUSE_FILTER_IGNORE
	camp_layer.add_child(camp_host)
	_carrot_dimmer = ColorRect.new()
	_carrot_dimmer.name = "CarrotCampDimmer"
	_carrot_dimmer.color = Color(0.02, 0.035, 0.025, 0.68)
	_carrot_dimmer.mouse_filter = Control.MOUSE_FILTER_STOP
	_carrot_dimmer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_carrot_dimmer.visible = false
	_carrot_dimmer.gui_input.connect(_on_carrot_dimmer_input)
	camp_host.add_child(_carrot_dimmer)

	_carrot_panel = _carrot_camp_panel_script().new()
	_carrot_panel.name = "CarrotCampPanel"
	_carrot_panel.anchor_left = 0.5
	_carrot_panel.anchor_right = 0.5
	_carrot_panel.anchor_top = 0.5
	_carrot_panel.anchor_bottom = 0.5
	_carrot_panel.offset_left = -470
	_carrot_panel.offset_right = 470
	_carrot_panel.offset_top = -345
	_carrot_panel.offset_bottom = 345
	_carrot_panel.visible = false
	# The concrete economy handlers live farther down the PrepScreen inheritance
	# chain. String callables keep this reusable UI layer independently parsable.
	_carrot_panel.setup(Callable(self, "request_carrot_harvest_upgrade"),
		Callable(self, "request_upgrade_stone_draw"),
		Callable(self, "request_four_star_upgrade"))
	_carrot_panel.closed.connect(_close_carrot_camp)
	_carrot_panel.page_changed.connect(func(_page: int): _report_carrot_camp_state())
	camp_host.add_child(_carrot_panel)
	_carrot_panel.attach_stone_rail(camp_host)

	_build_chat_entry()

# ── 局内快捷短语（docs/聊天系统设计.md 批次 A）─────────────────────────────
#
# 走 ③ 的 ENet，网络上只有 {seat, phrase_id} 两个整数和一个范围开关 team_only。协议与理由见
# NetworkService.team_send_phrase 与 scripts/multiplayer/ChatPhrases.gd。
#
# 🔴 **备战阶段不能挡棋盘。** 这是玩家操作最密集的阶段（拖棋子、买卖），所以：
#   - 入口是折叠的：平时只有一颗按钮，短语面板点开才有
#   - **不上遮罩** —— 萝卜营地那种全屏 dimmer 在这里是错的，
#     玩家要能一边看着棋盘一边发短语
#   - 消息条的 mouse_filter 一律 IGNORE，绝不能吃掉落在它下面的棋盘点击
#
# 收到的消息**常驻显示在按钮上方并自动淡出**，不点开面板也看得见，
# 所以这里不需要未读红点。局内的聊天是「瞥一眼」，不是「读列表」。

const ChatPhrases := preload("res://scripts/multiplayer/ChatPhrases.gd")

# 11.05 右下角通讯一整排：麦克风 | 扬声器 | 队友/所有人 | 聊天，四个一样大的方键、等间距，
# 底下不再垫深色底板（用户：「后面那个黑色 UI 就不要了」）。
const COMMS_BTN_SIZE := Vector2(68, 68)
const COMMS_BTN_GAP := 8.0
const CHAT_BTN_SIZE := COMMS_BTN_SIZE

# 语音聊天底板与右上角快捷按钮右边缘对齐，收在安全区底部。
# 720 高的布局仍须让开顶部向下排列的萝卜计数器。
const CHAT_RIGHT := 18.0
const COMMS_DOCK_WIDTH := 308.0
const COMMS_DOCK_HEIGHT := 88.0
const COMMS_DOCK_BOTTOM := -8.0
const CHAT_BTN_BOTTOM := COMMS_DOCK_BOTTOM - 4.0
const CHAT_LOG_RIGHT := 148.0  # 消息记录仍让开佣兵/萝卜侧栏。
const CHAT_LOG_WIDTH := 288.0
const CHAT_PANEL_WIDTH := 360.0
const CHAT_PANEL_HEIGHT := 410.0
const CHAT_FLOAT_GAP := 10.0

const CHAT_LOG_HEIGHT := 184.0
# 自由文字（批次 D）：输入条贴在屏幕顶部，理由见 ChatInputBar.gd 顶部（手机键盘）。
const ChatInputBar := preload("res://ui/components/ChatInputBar.gd")
const VoiceClipRow := preload("res://ui/components/VoiceClipRow.gd")
# 消息从哪来：NetworkService.room_chat_log（整个房间一份，界面重建也不丢）。
# 名字、范围标记都在记录那一刻定下来，这里只管显示。
const RoomChatLog := preload("res://scripts/multiplayer/RoomChatLog.gd")
# 固定聊天窗口的字号。
const CHAT_RECORD_FONT_SIZE := 16

var _chat_button: Button = null
var _chat_panel: PanelContainer = null
var _comms_dock: PanelContainer = null

# 🔴 聊天范围（2026-09-14 定，协议 26）：**备战期默认只发给队友**，点「发给：…」切到全部。
# 局内说的基本是战术（存钱、升星、谁顶前排），默认全部的话忘了切就被对面看到。
# 开关跟着这个界面走：PrepScreen 每回合重建（Main._show_prep），所以每回合备战期开始时回到「队友」——
# 上回合为了跟对面说一句切到了「全部」，这回合不会带着它把战术发出去。
# 谁收得到由 ③ 决定（NetworkService.chat_recipients），这里只是选。
var _chat_team_only := true
var _chat_scope_button: Button = null
# 「发给：全部」时范围按钮的字色（提醒这条对面也看得到）。
const CHAT_ALL_COLOR := Color(1.0, 0.76, 0.42)
const CHAT_MENU_FONT_COLOR := Color(1.0, 0.90, 0.60)   # make_menu_button 的默认字色

# 固定聊天窗口始终显示当前房间的记录。
var _chat_record_page: Control = null
var _chat_record_input: Button
var _chat_record_scroll: ScrollContainer = null
var _chat_record_list: VBoxContainer = null
var _chat_record_round := -1        # 记录列表里最后一条的回合（追加时判断要不要插分隔线）

func _build_chat_entry() -> void:
	# 只在联机 3v3 里建。单机与教学没有队友，一个永远不会有人说话的入口是纯噪音 ——
	# 同 carrot_btn / team_mercs_btn 那两句 `visible = not GameState.tutorial_mode`。
	if GameState.tutorial_mode or not NetworkService.team_active:
		return

	_build_comms_dock()
	_chat_button = PrepWidgets.make_framed_text_button("", CHAT_BTN_PATH, CHAT_BTN_SIZE, 16,
		_toggle_chat_panel)
	_chat_button.name = "PrepChatButton"
	_chat_button.anchor_left = 1.0
	_chat_button.anchor_right = 1.0
	_chat_button.anchor_top = 1.0
	_chat_button.anchor_bottom = 1.0
	# 按钮在底板内保留 10px 右内边距，底板与顶部快捷按钮右对齐。
	_chat_button.offset_right = -CHAT_RIGHT
	_chat_button.offset_left = -CHAT_RIGHT - CHAT_BTN_SIZE.x
	_chat_button.offset_bottom = CHAT_BTN_BOTTOM
	_chat_button.offset_top = CHAT_BTN_BOTTOM - CHAT_BTN_SIZE.y
	# z_index 刻意低于商店弹窗(40)与卖出区(50)：**商店开着的时候聊天就该点不到**。
	# 那时玩家在买卖，一个压在商店上的聊天按钮只会造成误触。
	_chat_button.z_index = 20
	add_child(_chat_button)
	SafeArea.track(_chat_button)
	_build_voice_button()
	_build_chat_record_window()
	_build_chat_panel()
	if not NetworkService.room_chat_log.entry_added.is_connected(_on_prep_chat_logged):
		NetworkService.room_chat_log.entry_added.connect(_on_prep_chat_logged)
	# 点头像「不看留言 / 恢复看留言」之后，那个人之前说的也要马上藏起来 / 放回来。
	if not NetworkService.room_chat_log.mutes_changed.is_connected(_render_chat_record):
		NetworkService.room_chat_log.mutes_changed.connect(_render_chat_record)
	# 聊天表情顶替左上角头像（2026-11-30）：有人发了就马上画，到点由 _refresh_ready_speaking 换回来。
	if not NetworkService.seat_stickers_shown.changed.is_connected(_refresh_ready_stickers):
		NetworkService.seat_stickers_shown.changed.connect(_refresh_ready_stickers)
	# The room log survives scene rebuilds; show the same conversation here on every round.
	_render_chat_record()
	NetworkService.room_chat_log.mark_all_seen()

func _build_chat_record_window() -> void:
	var window := preload("res://scenes/prep/PrepChatHistory.gd").new()
	window.formation_cells = _board_hud.buttons + _board_hud.bench_buttons
	window.clip_contents = true
	window.name = "PrepChatHistory"
	window.anchor_left = 1.0
	window.anchor_right = 1.0
	window.anchor_top = 1.0
	window.anchor_bottom = 1.0
	window.offset_right = -CHAT_LOG_RIGHT
	window.offset_left = -CHAT_LOG_RIGHT - CHAT_LOG_WIDTH
	window.offset_bottom = COMMS_DOCK_BOTTOM - COMMS_DOCK_HEIGHT - CHAT_FLOAT_GAP
	window.offset_top = window.offset_bottom - CHAT_LOG_HEIGHT
	window.z_index = 20
	# ★★ 10.07b 第 4 条（用户真机反馈「商店最右边那张卡，靠聊天框那一端点不中，
	#    必须有一点拖动才能选中」）：
	#
	# 右侧聊天区域与商店末张卡片的右缘重叠。商店打开时整块隐藏。
	window.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var style := StyleBoxEmpty.new()
	style.set_content_margin_all(9)
	window.add_theme_stylebox_override("panel", style)
	add_child(window)
	SafeArea.track(window)
	_chat_record_page = window
	var column := VBoxContainer.new()
	column.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_theme_constant_override("separation", 4)
	window.add_child(column)
	_chat_record_input = PrepWidgets.make_menu_button("", Vector2(228, 32), 15, _open_text_input)
	_chat_record_input.name = "PrepChatHistoryType"
	_chat_record_input.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	for state in ["normal", "hover", "pressed"]:
		_chat_record_input.add_theme_stylebox_override(state, StyleBoxEmpty.new())
	_chat_record_input.add_theme_color_override("font_hover_color", GloryTokens.GOLD_HOVER)
	_chat_record_input.add_theme_color_override("font_pressed_color", GloryTokens.GOLD_HOVER)
	_chat_record_input.add_theme_color_override("font_outline_color", GloryTokens.INK_PANEL)
	_chat_record_input.add_theme_constant_override("outline_size", 3)
	column.add_child(_chat_record_input)

	_chat_record_scroll = preload("res://ui/components/FloatingChatScroll.gd").new()
	_chat_record_scroll.name = "PrepChatHistoryScroll"
	_chat_record_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_chat_record_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_SHOW_NEVER
	# 可见时由滚动容器处理滚轮与触摸。开店时随聊天框一起隐藏。
	_chat_record_scroll.mouse_filter = Control.MOUSE_FILTER_PASS
	_chat_record_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	column.add_child(_chat_record_scroll)
	_chat_record_list = VBoxContainer.new()
	_chat_record_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_chat_record_list.add_theme_constant_override("separation", 4)
	var padding := MarginContainer.new()
	padding.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	padding.add_theme_constant_override("margin_right", 16)
	_chat_record_scroll.add_child(padding)
	padding.add_child(_chat_record_list)

# 语音、范围、成员和聊天按钮都满足触控尺寸；三档状态由 VoiceControls 维护。
const VoiceControls := preload("res://ui/components/VoiceControls.gd")
const VOICE_BTN_SIZE := COMMS_BTN_SIZE
const VOICE_AUDIENCE_SIZE := VOICE_BTN_SIZE
const VOICE_MEMBERS_SIZE := VOICE_BTN_SIZE
const VOICE_BTN_GAP := COMMS_BTN_GAP
const VOICE_INNER_GAP := COMMS_BTN_GAP
const VOICE_BTN_BOTTOM := CHAT_BTN_BOTTOM      # 跟聊天键同一条底线
const VOICE_BTN_FONT := 13
var _voice_controls: VoiceControls = null

func _build_comms_dock() -> void:
	_comms_dock = PanelContainer.new()
	_comms_dock.name = "PrepCommsDock"
	_comms_dock.anchor_left = 1.0
	_comms_dock.anchor_right = 1.0
	_comms_dock.anchor_top = 1.0
	_comms_dock.anchor_bottom = 1.0
	# 11.05 起是**透明**的：只当这一排四个键的外框（商店开时整簇一起收、布局门禁量它），
	# 不画任何底色。大小正好包住一排，四周各留 4px。
	var row_w := COMMS_BTN_SIZE.x * 4.0 + COMMS_BTN_GAP * 3.0
	_comms_dock.offset_right = -CHAT_RIGHT + 4.0
	_comms_dock.offset_left = -CHAT_RIGHT - row_w - 4.0
	_comms_dock.offset_bottom = CHAT_BTN_BOTTOM + 4.0
	_comms_dock.offset_top = CHAT_BTN_BOTTOM - COMMS_BTN_SIZE.y - 4.0
	_comms_dock.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_comms_dock.z_index = 19
	_comms_dock.add_theme_stylebox_override("panel", StyleBoxEmpty.new())
	add_child(_comms_dock)
	SafeArea.track(_comms_dock)

func _build_voice_button() -> void:
	_voice_controls = VoiceControls.new()
	_voice_controls.build(self, VOICE_BTN_SIZE, VOICE_MEMBERS_SIZE, VOICE_BTN_FONT,
		{"panel_context": "prep", "scope_art": true})
	var right := -CHAT_RIGHT - CHAT_BTN_SIZE.x - VOICE_BTN_GAP
	_place_voice_button(_voice_controls.members_button, right, VOICE_MEMBERS_SIZE)
	right -= VOICE_MEMBERS_SIZE.x + VOICE_INNER_GAP
	_place_voice_button(_voice_controls.audience_button, right, VOICE_AUDIENCE_SIZE)
	right -= VOICE_AUDIENCE_SIZE.x + VOICE_INNER_GAP
	_place_voice_button(_voice_controls.voice_button, right, VOICE_BTN_SIZE)


func _place_voice_button(button: Button, right: float, size: Vector2) -> void:
	button.anchor_left = 1.0
	button.anchor_right = 1.0
	button.anchor_top = 1.0
	button.anchor_bottom = 1.0
	button.offset_right = right
	button.offset_left = right - size.x
	button.offset_bottom = VOICE_BTN_BOTTOM
	button.offset_top = VOICE_BTN_BOTTOM - size.y
	# 同聊天按钮：低于商店弹窗（40）与卖出区（50），商店开着时点不到。
	button.z_index = 20
	add_child(button)
	SafeArea.track(button)

func _build_chat_panel() -> void:
	_chat_panel = PanelContainer.new()
	_chat_panel.name = "PrepChatPanel"
	_chat_panel.anchor_left = 1.0
	_chat_panel.anchor_right = 1.0
	_chat_panel.anchor_top = 1.0
	_chat_panel.anchor_bottom = 1.0
	# **往上弹**，与消息条同一列（右边界对齐、同宽）。
	# 不往左弹：那会横穿到棋盘中央去；往上只压掉自己那几条消息，代价最小。
	_chat_panel.offset_right = -CHAT_LOG_RIGHT - CHAT_LOG_WIDTH - 8.0
	_chat_panel.offset_left = _chat_panel.offset_right - CHAT_PANEL_WIDTH
	_chat_panel.offset_bottom = COMMS_DOCK_BOTTOM - COMMS_DOCK_HEIGHT - CHAT_FLOAT_GAP
	_chat_panel.offset_top = _chat_panel.offset_bottom - CHAT_PANEL_HEIGHT
	_chat_panel.z_index = 30
	_chat_panel.visible = false
	var style := GloryTokens.flat_box(GloryTokens.INK_PANEL, GloryTokens.INK_EDGE, 2, 12)
	style.set_content_margin_all(12)
	_chat_panel.add_theme_stylebox_override("panel", style)
	add_child(_chat_panel)
	SafeArea.track(_chat_panel)

	# 两列。一列放不下 12 条（会比棋盘还高），三列会让「我这边有点难」这种
	# 六字短语被截断。
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 8)
	_chat_panel.add_child(col)
	# The persistent history is visible above the controls. This popup is for composing.
	var header := HBoxContainer.new()
	header.add_theme_constant_override("separation", 6)
	col.add_child(header)
	var title := Label.new()
	title.text = "ui_prep_chat_quick_phrases"
	title.add_theme_font_size_override("font_size", 18)
	title.add_theme_color_override("font_color", GloryTokens.TEXT_SECONDARY)
	header.add_child(title)
	var header_gap := Control.new()
	header_gap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header_gap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	header.add_child(header_gap)
	# 聊天表情（2026-11-30）：标题栏上一颗「表情」，点开直接是表情格子、不弹键盘。
	# 放在标题栏而不是往面板里加一排：面板高度固定（往上弹、压着右下那一列），再加一排就顶出去了。
	var sticker_button := PrepWidgets.make_menu_button("ui_prep_chat_stickers", Vector2(84, 38), 15,
		_open_sticker_input)
	sticker_button.name = "PrepChatStickers"
	header.add_child(sticker_button)
	var close_button := PrepWidgets.make_menu_button("×", Vector2(42, 38), 19, _toggle_chat_panel)
	close_button.name = "PrepChatClose"
	header.add_child(close_button)
	# 自由输入是一个会弹出键盘的输入入口，不是第 13 条快捷短语。它保持在面板最上面，
	# 用浅羊皮纸底与左对齐的 placeholder 语言明确表达「点这里输入」；右边范围按钮仍是
	# 次要操作。合起来等于下面两列短语的宽度（206 + 间距 6 + 114 = 160 × 2 + 6）。
	# 用 make_menu_button 而不是 Button.new()：不涨 V3 P1-08 棘轮的计数，再单独覆盖外观。
	var top_row := HBoxContainer.new()
	top_row.add_theme_constant_override("separation", 6)
	col.add_child(top_row)
	var type_button := PrepWidgets.make_menu_button(
		"ui_prep_chat_type",
		Vector2(206, 48), 17, _open_text_input)
	type_button.name = "PrepChatType"
	_apply_chat_type_button_style(type_button)
	top_row.add_child(type_button)
	_chat_scope_button = PrepWidgets.make_menu_button(_chat_scope_text(), Vector2(114, 48), 15,
		_toggle_chat_scope)
	_chat_scope_button.name = "PrepChatScope"
	top_row.add_child(_chat_scope_button)
	_refresh_chat_scope_button()

	var phrase_page := VBoxContainer.new()
	phrase_page.add_theme_constant_override("separation", 8)
	col.add_child(phrase_page)
	var phrases_label := Label.new()
	phrases_label.text = "ui_prep_chat_phrases_heading"
	phrases_label.add_theme_font_size_override("font_size", 13)
	phrases_label.add_theme_color_override("font_color", GloryTokens.TEXT_SECONDARY)
	phrase_page.add_child(phrases_label)

	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 6)
	grid.add_theme_constant_override("v_separation", 6)
	phrase_page.add_child(grid)
	for group in ChatPhrases.GROUP_ORDER:
		for phrase_id in ChatPhrases.ids_in_group(group):
			var button := PrepWidgets.make_menu_button(ChatPhrases.text(phrase_id), Vector2(160, 38), 15,
				_send_chat_phrase.bind(int(phrase_id)))
			_chat_phrase_buttons[phrase_id] = button
			grid.add_child(button)



func _apply_chat_type_button_style(button: Button) -> void:
	# 做成「可点击的输入框」，而不是另一颗快捷短语按钮。颜色全部取 GloryTokens，
	# 避免这块以后与主菜单的羊皮纸/暖金方向分叉。
	var normal := GloryTokens.flat_box(
		GloryTokens.PARCHMENT_BUTTON, GloryTokens.GOLD_EDGE, 2, 10)
	var hover := GloryTokens.flat_box(
		GloryTokens.PARCHMENT, GloryTokens.GOLD_HOVER, 2, 10)
	var pressed := GloryTokens.flat_box(
		GloryTokens.PARCHMENT_SOFT, GloryTokens.GOLD_PRESSED, 2, 10)
	for style in [normal, hover, pressed]:
		style.content_margin_left = 14
		style.content_margin_right = 12
	button.add_theme_stylebox_override("normal", normal)
	button.add_theme_stylebox_override("hover", hover)
	button.add_theme_stylebox_override("pressed", pressed)
	button.add_theme_color_override("font_color", GloryTokens.TEXT_ON_GOLD)
	button.add_theme_color_override("font_hover_color", GloryTokens.TEXT_ON_GOLD)
	button.add_theme_color_override("font_pressed_color", GloryTokens.TEXT_ON_GOLD)
	button.add_theme_font_size_override("font_size", 17)
	button.alignment = HORIZONTAL_ALIGNMENT_LEFT

func _toggle_chat_panel() -> void:
	if _chat_panel == null or not is_instance_valid(_chat_panel):
		return
	_chat_panel.visible = not _chat_panel.visible

func _send_chat_phrase(phrase_id: int) -> void:
	NetworkService.team_send_phrase(phrase_id, _chat_team_only)
	# 发完就收起：备战期每一次多余的点击都是从摆棋时间里扣的。
	# **不在这里回显** —— 等服务器广播回来，理由见 NetworkService.team_send_phrase。
	if _chat_panel != null and is_instance_valid(_chat_panel):
		_chat_panel.visible = false

# Append to the fixed window without moving its frame or interrupting history browsing.
func _on_prep_chat_logged(entry: Dictionary) -> void:
	_chat_record_input.text = "ui_prep_chat_type"
	var stick := _chat_record_near_bottom()
	_append_chat_record_row(entry)
	if stick:
		_scroll_chat_record_to_bottom()
	NetworkService.room_chat_log.mark_entry_seen(entry)


func _render_chat_record() -> void:
	_chat_record_texts.clear()
	for child in _chat_record_list.get_children():
		_chat_record_list.remove_child(child)
		child.queue_free()
	_chat_record_round = -1
	var entries := NetworkService.room_chat_log.entries_for(NetworkService.team_room_id)
	_chat_record_input.text = "ui_prep_chat_empty" if entries.is_empty() else "ui_prep_chat_type"
	for entry in entries:
		_append_chat_record_row(entry)
	_scroll_chat_record_to_bottom()


func _append_chat_record_row(entry: Dictionary) -> void:
	var entry_round := int(entry.get("round", 0))
	if entry_round != _chat_record_round:
		var round_text := func() -> String:
			return "—— %s ——" % RoomChatLog.round_label(entry_round, PrepWidgets.is_en())
		var heading := _chat_record_label(round_text.call(), GloryTokens.TEXT_SECONDARY, HORIZONTAL_ALIGNMENT_CENTER)
		_chat_record_texts[heading] = round_text
		_chat_record_list.add_child(heading)
		_chat_record_round = entry_round
	var line_text := func() -> String: return RoomChatLog.line_text(entry, PrepWidgets.is_en())
	var line := _chat_record_label(line_text.call(), Color(0.97, 0.93, 0.81), HORIZONTAL_ALIGNMENT_LEFT)
	_chat_record_texts[line] = line_text
	if RoomChatLog.is_voice_entry(entry):
		# 语音：那行字前面多一颗播放键（点了才响 —— 对局里不自动响，见 VoiceClipRow 顶部）。
		_chat_record_list.add_child(VoiceClipRow.wrap(entry, line))
	else:
		_chat_record_list.add_child(line)


func _chat_record_label(text: String, color: Color, align: HorizontalAlignment) -> Label:
	var lbl := Label.new()
	lbl.text = text
	lbl.horizontal_alignment = align
	lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	lbl.add_theme_font_size_override("font_size",
		CHAT_RECORD_FONT_SIZE if align == HORIZONTAL_ALIGNMENT_LEFT else CHAT_RECORD_FONT_SIZE - 3)
	# 10.01 反馈第 7 条：对局内的对话框文字要加粗。这里是最窄的落点 ——
	# 消息行与回合分隔行都走本函数，一处生效两处都对。
	# 用合成加粗（工程没有 Bold 字体资源），见 UIFontFallback.bold_font 顶部。
	lbl.add_theme_font_override("font", UIFontFallback.bold_font())
	lbl.add_theme_color_override("font_color", color)
	lbl.add_theme_color_override("font_outline_color", Color(0.0, 0.0, 0.0, 0.9))
	lbl.add_theme_constant_override("outline_size", 3)
	return lbl


# 在最底下（或差一点）才跟着新消息滚；往上翻着看的时候不把人拽回底部（同私聊界面）。
func _chat_record_near_bottom() -> bool:
	if _chat_record_scroll == null:
		return true
	var bar := _chat_record_scroll.get_v_scroll_bar()
	return _chat_record_scroll.scroll_vertical >= int(bar.max_value - bar.page) - 2


func _scroll_chat_record_to_bottom() -> void:
	# 新行要等排完版才知道高度，现在滚只会滚到旧的底部（同 ChatScreen._scroll_to_bottom_later）。
	await get_tree().process_frame
	await get_tree().process_frame
	if not is_inside_tree() or _chat_record_scroll == null or not is_instance_valid(_chat_record_scroll):
		return
	_chat_record_scroll.scroll_vertical = int(_chat_record_scroll.get_v_scroll_bar().max_value)


# 打字入口（批次 D）。先收起短语面板：输入条弹在顶部，短语面板留着只会挡棋盘。
# 输入条上也放同一个范围按钮：打到一半发现范围不对，点一下就改，不用关掉重打。
func _open_text_input() -> void:
	if _chat_panel != null and is_instance_valid(_chat_panel):
		_chat_panel.visible = false
	_present_chat_input(false)


# 聊天面板标题栏上的「表情」（2026-11-30）：同一个输入条，只是一打开就是表情格子、不弹键盘。
func _open_sticker_input() -> void:
	if _chat_panel != null and is_instance_valid(_chat_panel):
		_chat_panel.visible = false
	_present_chat_input(true)


func _present_chat_input(sticker_first: bool) -> void:
	var send := func(text: String) -> String:
		return NetworkService.team_send_text(text, _chat_team_only)
	# 表情按当前范围发（备战期默认只给队友，同短语与文字）。
	var send_sticker := func(sticker_id: int) -> String:
		return NetworkService.team_send_sticker(sticker_id, _chat_team_only)
	ChatInputBar.new().present(self, send,
		{"scope_text": _chat_scope_text, "on_scope_pressed": _toggle_chat_scope,
		"on_phrase": _send_chat_phrase, "transparent_frame": true,
		"on_sticker": send_sticker, "sticker_first": sticker_first})


func _toggle_chat_scope() -> void:
	_chat_team_only = not _chat_team_only
	_refresh_chat_scope_button()


func _chat_scope_text() -> String:
	if LocaleManager.get_locale() == "en":
		return "To: Team" if _chat_team_only else "To: All"
	return "发给：队友" if _chat_team_only else "发给：全部"


func _refresh_chat_scope_button() -> void:
	if _chat_scope_button == null or not is_instance_valid(_chat_scope_button):
		return
	_chat_scope_button.text = _chat_scope_text()
	# 发给全部时按钮字变橙：一眼看出「这条对面也看得到」。
	_chat_scope_button.add_theme_color_override("font_color",
		CHAT_MENU_FONT_COLOR if _chat_team_only else CHAT_ALL_COLOR)


func _teardown_chat_entry() -> void:
	# NetworkService 是 autoload（活得比本场景久），连接必须显式断开。
	# 由 PrepScreen._exit_tree 调用 —— 生命周期钩子只在那一层有。
	if NetworkService.room_chat_log.entry_added.is_connected(_on_prep_chat_logged):
		NetworkService.room_chat_log.entry_added.disconnect(_on_prep_chat_logged)
	if NetworkService.room_chat_log.mutes_changed.is_connected(_render_chat_record):
		NetworkService.room_chat_log.mutes_changed.disconnect(_render_chat_record)
	if NetworkService.seat_stickers_shown.changed.is_connected(_refresh_ready_stickers):
		NetworkService.seat_stickers_shown.changed.disconnect(_refresh_ready_stickers)
	if _voice_controls != null:
		_voice_controls.teardown()

# 右上角「设定」（2026-10-06 用户要求：原来的静音键改成跟主界面一样的设定页）。
#
# 主界面那个是整页切换（Main._show_settings 会 _clear() 掉当前界面），对局里不能这样 ——
# 摆放界面一拆，对局就断了。所以同一个 SettingsScreen 用弹层盖上来，摆放界面在底下照常走
# （倒计时不停）。回合结束切到战斗时摆放界面被释放，弹层跟着 owner 一起关。
#
# 「重新体验教学」在对局里换成「退出对局」。**教学没有这一行**；
# 联网对局与**离线自测对局**都有（10.11 第 7 条把离线自测加了回来）——
# 区别只在行为：联网对局先弹判负 / 扣分的确认框，离线自测直接退出、直接结束对局。
# 点了都走 leave_match_requested → Main.request_exit_match（由它按判据分叉）。
#
# 原来静音键管的事，设定页里都有：「背景音乐」「界面音效」两个开关
# （9.17 反馈第 5 条要的「对局里能把音乐重新打开」照样做得到）。
func _open_settings() -> void:
	if ModalStack.has(SETTINGS_MODAL_ID):
		return
	var settings: SettingsScreenScript = SETTINGS_SCENE.instantiate()
	settings.in_match = true
	# 10.11 第 7 条：**离线自测的对局**也要有「退出对局」这一行。
	# 用户口径：「离线自测里进行测试对局，在设定里也应加入一个『退出对局』，
	# 该退出对局是直接退出，直接结束对局」。
	# 这里只负责**让按钮出现**；「要不要先弹判负 / 扣分确认框」由 Main.request_exit_match
	# 用同一个判据（NetworkService.is_offline_team_match()）分叉 —— 判据只有一处。
	settings.can_leave_match = (NetworkService.team_active or NetworkService.is_offline_team_match()) \
		and not GameState.tutorial_mode
	settings.back_requested.connect(_close_settings)
	settings.leave_match_requested.connect(_on_settings_leave_match)
	ModalStack.push(settings, {
		"id": SETTINGS_MODAL_ID,
		"owner": self,
		"priority": SETTINGS_MODAL_PRIORITY,
		"dismiss_on_backdrop": false,
	})


func _close_settings() -> void:
	ModalStack.pop(SETTINGS_MODAL_ID)


# 设定页先留着：确认框里点「取消」回到的还是设定页；确认了 Main 换界面，弹层跟着摆放界面一起关。
func _on_settings_leave_match() -> void:
	leave_match_requested.emit()

func _toggle_carrot_camp() -> void:
	if _carrot_panel == null or not is_instance_valid(_carrot_panel):
		return
	_carrot_panel.toggle()
	if _carrot_dimmer != null:
		_carrot_dimmer.visible = _carrot_panel.visible
	if _carrot_panel.visible:
		var focus_owner := get_viewport().gui_get_focus_owner()
		if focus_owner != null:
			focus_owner.release_focus()
		_close_team_mercs_picker()
		_close_merc_picker()
	_report_carrot_camp_state()

func _close_carrot_camp() -> void:
	if _carrot_panel != null and is_instance_valid(_carrot_panel):
		_carrot_panel.visible = false
	if _carrot_dimmer != null and is_instance_valid(_carrot_dimmer):
		_carrot_dimmer.visible = false
	_report_carrot_camp_state()

func _on_carrot_dimmer_input(event: InputEvent) -> void:
	if SafeArea.uses_ios_layout() and event is InputEventMouseButton and event.canceled:
		return  # UIKit 布局中断不是关闭营地的点击。
	var mouse_release: bool = event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and not event.pressed
	var touch_release: bool = event is InputEventScreenTouch and event.index == 0 and not event.pressed \
		and not event.canceled and not bool(ProjectSettings.get_setting("input_devices/pointing/emulate_mouse_from_touch", true))
	if mouse_release or touch_release:
		_carrot_dimmer.accept_event()
		_close_carrot_camp()

# 10.04（萝卜交易失败：merc_slot_occupied）：经济动作被拒时的**唯一**文案出口。
#
# 为什么必须有一层映射（10.04 实测记录）：
#   原来这里是 `show_message("萝卜交易失败：%s" % receipt["error"])`，
#   **把服务端返回的内部错误码原样拼进 UI**。玩家看到的是 `merc_slot_occupied`
#   这种 snake_case 标识符 —— 既不知道发生了什么、也不知道该怎么做，观感极差。
#   加上四个动作共用一句话，玩家还分辨不出是**哪一步**被拒的
#   （现象：抽升级石时看到的是上一笔雇佣留下的码）。
#
# 两条硬规则：
#   ① **绝不把内部错误码漏给玩家**。表里查不到的一律走通用文案。
#      新增服务端错误码时如果忘了登记，代价只是文案不够精确，**不会是泄漏**。
#   ② 文案按**动作 + 错误码**两个维度查，而不是只看错误码 ——
#      同一个 `capacity_too_low` 在不同动作下的白话不一样。
static func carrot_action_error_text(action: String, error: String) -> String:
	# 超时 = 结果**未知**，不是失败（判据与理由见 NetworkService.is_unknown_outcome）。
	# 这一条要排在最前面：下面那串 match 走到底会落进「XX失败：原因」的模板，
	# 而服务端很可能已经扣了萝卜 / 发了佣兵。
	if NetworkService.is_unknown_outcome(error):
		return NetworkService.unknown_outcome_text()
	var en := LocaleManager.get_locale().begins_with("en")
	var generic := ""
	match error:
		"not_enough_carrots":
			generic = "Not enough carrots" if en else "萝卜不足"
		"not_enough_gold":
			generic = "Not enough gold" if en else "金额不足"
		"merc_slot_occupied":
			generic = "That mercenary slot is already taken, please retry" if en else "佣兵栏该位置已被占用，请重试"
		"merc_slots_full":
			generic = "Mercenary slots are full (8/8)" if en else "佣兵栏已满（8/8）"
		"bad_merc_slot":
			generic = "Invalid mercenary slot, please pick again" if en else "佣兵栏位置异常，请重新选择"
		"bad_mercenary":
			generic = "Unknown mercenary" if en else "没有这个佣兵"
		"missing_carrot_cost":
			generic = "This mercenary cannot be hired with carrots" if en else "这个佣兵不能用萝卜召唤"
		"harvest_locked_first_round":
			generic = "Unlocks from round 2" if en else "第 2 回合才解锁"
		"max_level":
			generic = "Already at max level" if en else "已是最高等级"
		"already_used":
			generic = "Already used this round" if en else "本回合已使用过"
		"capacity_too_low":
			generic = "Camp capacity too low" if en else "营地容量不足"
		"team_stones_unavailable":
			generic = "No upgrade stones available for the team" if en else "队伍暂无升级石"
		"no_roll":
			generic = "Draw failed, please retry" if en else "抽取失败，请重试"
		"bad_phase":
			generic = "Can't do that right now" if en else "当前阶段不能这么操作"
		"gold_desync":
			generic = "Gold is still syncing, please retry" if en else "金币正在同步，请稍后重试"
		"unknown_action":
			generic = "Unsupported action" if en else "不支持的操作"
		"bad_request":
			generic = "Malformed request" if en else "请求有误"
		"unknown_uid":
			generic = "That piece no longer exists" if en else "该棋子已不存在"
		"last_unit":
			generic = "Can't sell your last piece" if en else "不能出售最后一个棋子"
		"stale_offer":
			generic = "Shop has changed, please retry" if en else "商店已刷新，请重试"
		"timeout":
			generic = "Network is slow, operation timed out" if en else "网络较慢，操作超时"
		_:
			# ★ 兜底：**未登记的错误码一律不给玩家看原文**，只说「操作失败，请重试」。
			#   真实错误码仍然留在客户端日志里（下面 _net_log 一行），
			#   所以「漏登记」不会丢信息，只是文案不够精确。
			generic = "Operation failed, please retry" if en else "操作失败，请重试"
	if not en:
		_log_unmapped_error_code(action, error)
	return generic


## 未登记错误码的唯一去处：日志。玩家看不到，开发查得到。
## ★ 必须是 `static`：调用方 `carrot_action_error_text` 本身是 static，
##   static 函数调不到实例方法（10.04 实测踩过：Parse Error + 「Nonexistent function」两连）。
static func _log_unmapped_error_code(action: String, error: String) -> void:
	print("[carrot_economy] 未登记的错误码 action=%s error=%s" % [action, error])


func _on_carrot_economy_receipt(receipt: Dictionary) -> void:
	var action := str(receipt.get("action", ""))
	if action == "shop_refresh":
		if bool(receipt.get("ok", false)):
			call("_adopt_server_shop")
			_shop.selected = -1
			# 9.17：客机玩家主动刷新成功的确切时刻。单机/房主那条在
			# PrepBoardController._on_refresh_shop 里，两边都要接 ——
			# 只接一边就是「联机时刷新没声音」。
			SfxService.play(SfxService.CUE_SHOP_REFRESH)
			_refresh_all()
		else:
			show_message(NetworkService.shop_refresh_error_text(str(receipt.get("error", "denied"))))
		return
	# 只处理这四个**玩家发起、等服务端裁决**的动作。
	# buy / merge / sell / shop_refresh 也会发意图，但那是影子记账（L2）：
	# 本地那一笔早就生效了，服务端只是跟着记账。它们被拒（比如卖一枚开关上线前
	# 买的棋子会 unknown_uid）是影子期的正常噪音，弹给玩家只会制造困惑 ——
	# 差异由 _shadow_audit_economy 记进服务端日志，那才是翻 authoritative 的依据。
	if action not in ["upgrade_harvest_tech", "hire_merc_carrot", "draw_upgrade_stone", "use_upgrade_stone"]:
		return
	if not bool(receipt.get("ok", false)):
		if action == "use_upgrade_stone" and str(receipt.get("error", "")) == "no_stone":
			_overlay.hide_detail()
			show_message("The spirit stone has been used by a teammate. Upgrade failed." if LocaleManager.get_locale() == "en" else "灵石已被队友使用，升星失败")
			SfxService.play(SfxService.CUE_UI_REJECT)
			return
		var error := str(receipt.get("error", ""))
		show_message(carrot_action_error_text(action, error))
		# 9.17：服务端拒绝 = 按钮被拒绝，与单机时「钱不够」同一个反馈。
		# 10-09：但**结果未知时不播拒绝音** —— 服务端很可能已经成功了，
		# 一声「被拒」的音效会把「不知道」坐实成「没成」，比文案更难纠正。
		if not NetworkService.is_unknown_outcome(error):
			SfxService.play(SfxService.CUE_UI_REJECT)
		return
	# 9.17：按 action 分流音效。**必须按分支**，不能在这条公共路径上无条件播 ——
	# 四个动作共用这个函数，无条件播会让抽石头响成佣兵音。
	match action:
		"upgrade_harvest_tech":
			SfxService.play(SfxService.CUE_HARVEST_TECH_UPGRADE)
		"hire_merc_carrot":
			SfxService.play(SfxService.CUE_MERC_SUMMON)
		"draw_upgrade_stone":
			SfxService.play(SfxService.CUE_UPGRADE_STONE_DRAW)
	if action == "use_upgrade_stone":
		# 星级已由 NetworkService._apply_carrot_receipt 按 uid 落到棋子上；
		# 棋盘变了要重新提交，否则服务端还按三星那份快照结算。
		call("_mark_online_board_changed")
	if action == "hire_merc_carrot":
		call("_mark_online_board_changed")
		NetworkService.team_send_prep_mercs()
	if _carrot_panel != null and is_instance_valid(_carrot_panel):
		_carrot_panel.refresh()
	refresh_carrot_gathering()
	_refresh_all()
	if action == "use_upgrade_stone":
		_overlay.hide_detail()
		var upgraded_uid := str((receipt.get("result", {}) as Dictionary).get("uid", ""))
		# 9.17：回执里只有 uid，没有 def。按 uid 反查棋子拿 def.id 来分流音效 ——
		# 星级此刻已由 NetworkService._apply_carrot_receipt 落到棋子上，
		# 所以格子一定已经在了。查不到就退回通用那条（star4_cue_for 的默认分支）。
		SfxService.play(SfxService.star4_cue_for(_unit_id_for_uid(upgraded_uid)))
		call_deferred("play_four_star_upgrade", upgraded_uid)


# 按棋子唯一 uid 反查它的数据表 id。四星音效要用它分流，而服务端回执只带 uid。
#
# 棋盘和待命区都要查：四星升级的入口两条都通（PrepBoardController 的
# request_four_star_upgrade 接受 where="board"/"bench"）。用 def.id 而不是
# def.name —— 客机路径的名字会被按本地化覆写。
func _unit_id_for_uid(uid: String) -> String:
	if uid.is_empty():
		return ""
	for slots in [GameState.board_slots, GameState.bench_slots]:
		for cell in (slots as Array):
			if cell is Dictionary and str((cell as Dictionary).get("uid", "")) == uid:
				return str(((cell as Dictionary).get("def", {}) as Dictionary).get("id", ""))
	return ""

func _refresh_carrot_counter() -> void:
	# 教学推进到萝卜那一步时入口才出现 —— 显隐要跟着每次刷新走，不只在建页面时定一次。
	var carrot_visible := _carrot_ui_visible()
	if _carrot_button != null and is_instance_valid(_carrot_button):
		_carrot_button.visible = carrot_visible
	_refresh_carrot_entry_hint(carrot_visible)
	if _carrot_counter_panel != null and is_instance_valid(_carrot_counter_panel):
		_carrot_counter_panel.visible = carrot_visible
	if _carrot_counter_label == null or not is_instance_valid(_carrot_counter_label):
		return
	var amount := int(GameState.carrots)
	var capacity := int(GameState.carrot_capacity())
	_carrot_counter_label.text = "%d / %d" % [amount, capacity]
	_carrot_counter_label.tooltip_text = ("Current carrots" if LocaleManager.get_locale() == "en" else "现有萝卜")
	_carrot_counter_label.add_theme_color_override("font_color",
		Color(0.72, 1.0, 0.58) if amount >= capacity else Color(1.0, 0.94, 0.70))


# 10.18：萝卜营地入口的**两级**提示。
#
# Leno 的口径：只要队伍里有升级石就要提示（提醒队友石头到账了）；有棋子能升 4★ 时
# 要更强。所以：
#   · 一级 = 队伍有任意一颗升级石，或本局还能免费抽一次（13 回合营地模式）。
#     柔和的暖同色呼吸光 + 右上角「石头图标 + 数量」。
#   · 二级 = 棋盘 / 待命区里**真有**一枚三星棋子现在就能升 4★。光转金、更亮，
#     角标换成「4★」；**从不满足变满足的那一刻**弹一下 + 一声提示音，之后安静呼吸。
#
# 等级存在 _carrot_entry_level 里：只有「上一次不是二级、这一次是」才弹 —— 每次
# refresh 都弹会变成持续闪烁，那不是提示是干扰。首次建页面（level == -1）也不弹。
func _refresh_carrot_entry_hint(carrot_visible: bool) -> void:
	var stone_total := 0
	for value in GameState.team_upgrade_stones.values():
		stone_total += int(value)
	var free_draw_ready := GameState.FINAL_ROUND == 13 and GameState.round_index >= 6 		and not GameState.free_stone_claimed
	var level := 0
	if stone_total > 0 or free_draw_ready:
		level = 1
	if _any_four_star_ready():
		level = 2
	if not carrot_visible:
		level = 0
	var was := _carrot_entry_level
	_carrot_entry_level = level

	if _carrot_entry_glow != null and is_instance_valid(_carrot_entry_glow):
		_carrot_entry_glow.visible = level > 0
		if level == 2:
			# 金、更亮、略微再探出一点 —— 二级必须一眼比一级强。
			_carrot_entry_glow.setup(Color(1.0, 0.86, 0.40), 0.82, 1.12)
		elif level == 1:
			# 暖同色系：徽章本身是暖橙，光跟着它走就不会像上一版那样冷暖打架。
			_carrot_entry_glow.setup(Color(1.0, 0.72, 0.34), 0.44, 1.06)
		# 「从不满足变满足」那一刻弹一下 + 出声。was < 0 是首次建页面，不弹。
		if level == 2 and was >= 0 and was < 2:
			_carrot_entry_glow.call("pulse")
			SfxService.play("ui_popup")

	if _carrot_entry_badge != null and is_instance_valid(_carrot_entry_badge):
		_carrot_entry_badge.visible = level > 0
	if _carrot_entry_badge_icon != null and is_instance_valid(_carrot_entry_badge_icon):
		# 二级的角标就是「4★」两个字，石头图标让位给它。
		_carrot_entry_badge_icon.visible = level == 1
	if _carrot_entry_badge_label != null and is_instance_valid(_carrot_entry_badge_label):
		var en := LocaleManager.get_locale() == "en"
		if level == 2:
			_carrot_entry_badge_label.text = "4★"
			_carrot_entry_badge_label.add_theme_color_override("font_color", Color(1.0, 0.90, 0.52))
		elif stone_total > 0:
			_carrot_entry_badge_label.text = str(stone_total)
			_carrot_entry_badge_label.add_theme_color_override("font_color", Color(1.0, 0.94, 0.78))
		else:
			# 一级但手上还没有石头 = 免费抽那一次还没领。
			_carrot_entry_badge_label.text = "Free" if en else "免费"
			_carrot_entry_badge_label.add_theme_color_override("font_color", Color(0.80, 1.0, 0.72))


# 现在有没有哪一枚棋子真的能升 4★。判据与 PrepBoardModels._sync_four_star_actor 的
# state == 1（棋盘上那圈金色「可升」光环）**逐条一致** —— 两处不同口径的话，棋盘亮了
# 而入口不亮（或反过来）才是最糟的提示。
func _any_four_star_ready() -> bool:
	if GameState.tutorial_mode and not TutorialMode.allows_carrot_action("four_star"):
		return false
	if not NetworkService.four_star_upgrade_available():
		return false
	if not NetworkService.four_star_request_id.is_empty():
		return false
	for slots in [GameState.board_slots, GameState.bench_slots]:
		for cell in (slots as Array):
			if cell is Dictionary and bool(GameState.four_star_check(cell).get("ok", false)):
				return true
	return false


# 11.12 羊皮纸风的弹窗底板（战力推荐 / 宝藏、羁绊说明 / 金币利息 / 上一局统计共用）：
# 暖米色纸底 + 金棕描边 + 深色投影。保持 StyleBoxFlat 高不透明（prep_text_coverage 查这一点：
# 明亮草地不能透过来）。
func _parchment_popup_style() -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color("f4dfb6")
	sb.border_color = Color("b07a32")
	sb.set_border_width_all(3)
	sb.set_corner_radius_all(16)
	sb.shadow_color = Color(0.18, 0.1, 0.03, 0.45)
	sb.shadow_size = 10
	sb.shadow_offset = Vector2(0, 4)
	sb.set_content_margin_all(6)
	sb.anti_aliasing = true
	return sb


func _build_detail_popups() -> void:
	_detail = PopupPanel.new()
	_detail.theme = GloryTheme.get_theme()
	_detail.add_theme_stylebox_override("panel", _parchment_popup_style())
	add_child(_detail)
	var detail_margin := MarginContainer.new()
	detail_margin.add_theme_constant_override("margin_left", GloryTokens.GAP_M)
	detail_margin.add_theme_constant_override("margin_top", GloryTokens.GAP_M)
	detail_margin.add_theme_constant_override("margin_right", GloryTokens.GAP_M)
	detail_margin.add_theme_constant_override("margin_bottom", GloryTokens.GAP_M)
	_detail.add_child(detail_margin)
	var detail_content := VBoxContainer.new()
	detail_margin.add_child(detail_content)
	_detail_text = RichTextLabel.new()
	_detail_text.bbcode_enabled = true
	_detail_text.fit_content = false
	_detail_text.scroll_active = true
	_detail_text.custom_minimum_size = Vector2(500, 340)
	_detail_text.add_theme_font_size_override("normal_font_size", GloryTokens.FONT_BODY)
	_detail_text.add_theme_font_size_override("bold_font_size", GloryTokens.FONT_BODY)
	# 羊皮纸底上用深棕字（原来是给深色面板配的浅色字）
	_detail_text.add_theme_color_override("default_color", Color("4a2c14"))
	_detail_text.add_theme_font_override("bold_font", preload("res://ui/components/UnitDetailCard.gd").font(false, 900))
	detail_content.add_child(_detail_text)
	_detail_text.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var upgrade_panel := preload("res://scenes/prep/FourStarUpgradePanel.gd").new()
	detail_content.add_child(upgrade_panel)
	upgrade_panel.hide()
	_overlay.upgrade_panel = upgrade_panel
	upgrade_panel.shared_stone_unavailable.connect(func():
		_overlay.hide_detail()
		show_message("The spirit stone has been used by a teammate." if LocaleManager.get_locale() == "en" else "灵石已被队友使用"))
	# 11.11：棋子详情现在是羊皮纸卡，「查看四星」= 整张卡按四星重画
	upgrade_panel.preview_requested.connect(func(enabled: bool, cell: Dictionary):
		_overlay.preview_unit_star(cell, 4 if enabled else int(cell.get("star", 1))))
	# 节点造好了，交给详情浮层组件接管（它持有关闭时序等状态）。
	_overlay.bind(_detail, _detail_text)

	_stats._stats_popup = PopupPanel.new()
	_stats._stats_popup.add_theme_stylebox_override("panel", _parchment_popup_style())
	add_child(_stats._stats_popup)
	var stats_margin := MarginContainer.new()
	stats_margin.add_theme_constant_override("margin_left", 18)
	stats_margin.add_theme_constant_override("margin_top", 14)
	stats_margin.add_theme_constant_override("margin_right", 18)
	stats_margin.add_theme_constant_override("margin_bottom", 14)
	_stats._stats_popup.add_child(stats_margin)
	var stats_box := VBoxContainer.new()
	stats_box.add_theme_constant_override("separation", 8)
	stats_margin.add_child(stats_box)
	var stats_tabs := HBoxContainer.new()
	stats_tabs.add_theme_constant_override("separation", 8)
	stats_box.add_child(stats_tabs)
	# 页签：羊皮纸页签（选中的是金色那张），同一组互斥
	var tab_group := ButtonGroup.new()
	for item in [["player", "ui_stats_player"], ["boss", "Boss"]]:
		var tab := Button.new()
		tab.text = str(item[1])
		preload("res://ui/theme/ParchmentKit.gd").style_tab(tab, 40.0, 18)
		tab.button_group = tab_group
		tab.button_pressed = str(item[0]) == "player"
		tab.pressed.connect(_set_stats_group.bind(str(item[0])))
		stats_tabs.add_child(tab)
	_stats._stats_text = RichTextLabel.new()
	_stats._stats_text.bbcode_enabled = true
	_stats._stats_text.scroll_active = true
	_stats._stats_text.add_theme_color_override("default_color", Color("4a2c14"))
	_stats._stats_text.add_theme_font_size_override("normal_font_size", 17)
	_stats._stats_text.add_theme_font_size_override("bold_font_size", 18)
	_stats._stats_text.add_theme_font_override("bold_font", preload("res://ui/components/UnitDetailCard.gd").font(false, 900))
	# 表格：隔行浅褐色底，单元格留点空
	_stats._stats_text.add_theme_color_override("table_odd_row_bg", Color(0.55, 0.36, 0.16, 0.10))
	_stats._stats_text.add_theme_color_override("table_even_row_bg", Color(0, 0, 0, 0))
	_stats._stats_text.add_theme_constant_override("table_h_separation", 10)
	_stats._stats_text.add_theme_constant_override("table_v_separation", 6)
	_stats._stats_text.custom_minimum_size = Vector2(920, 420)
	stats_box.add_child(_stats._stats_text)

func _create_formation_crystal(_is_enemy: bool) -> FormationCrystal:
	# 图片式水晶：贴图（火队红/水队蓝，按血量段）在 _refresh_formation_status 里按队伍指定。
	var crystal := FormationCrystal.new()
	crystal.custom_minimum_size = Vector2(56, 56)
	return crystal

func _crystal_textures_for_element(is_fire: bool) -> Array:
	# 火队 → 红水晶 5 段图；水队 → 蓝水晶 5 段图。缓存复用，顺序 0-10..40-50。
	var paths: Array = CRYSTAL_FIRE_PATHS if is_fire else CRYSTAL_WATER_PATHS
	var texs: Array = []
	for p in paths:
		texs.append(PrepWidgets.cached_texture(str(p)))
	return texs
func _refresh_formation_status() -> void:
	# (1) 3v3 uses the shared team HP, not the 1v1 formation HP fields.
	var display_max_hp := TutorialMode.TUTORIAL_HP if GameState.tutorial_mode else GameState.START_FORMATION_HP
	var player_hp: int
	var enemy_hp: int
	if GameState.team_mode:
		player_hp = clampi(GameState.team_hp, 0, display_max_hp)
		enemy_hp = clampi(GameState.enemy_team_hp, 0, display_max_hp)
	else:
		player_hp = clampi(GameState.player_formation_hp, 0, display_max_hp)
		enemy_hp = clampi(GameState.enemy_formation_hp, 0, display_max_hp)
	if _player_formation_bar != null:
		_player_formation_bar.value = player_hp
	if _enemy_formation_bar != null:
		_enemy_formation_bar.value = enemy_hp
	if _player_formation_hp_label != null:
		_player_formation_hp_label.text = "%d/%d" % [player_hp, display_max_hp]
	if _enemy_formation_hp_label != null:
		_enemy_formation_hp_label.text = "%d/%d" % [enemy_hp, display_max_hp]
	var max_hp := maxi(1, display_max_hp)
	# 队伍元素：组队时本人 slot<3=火队(红)、slot>=3=水队(蓝)，敌方取反；非组队默认本方火/敌方水。
	var local_fire := true
	if NetworkService.team_active and NetworkService.team_local_slot >= 0:
		local_fire = NetworkService.team_local_slot < 3
	if _player_formation_art != null:
		_player_formation_art.set_bracket_textures(_crystal_textures_for_element(local_fire))
		_player_formation_art.set_hp_ratio(float(player_hp) / float(max_hp))
	if _enemy_formation_art != null:
		_enemy_formation_art.set_bracket_textures(_crystal_textures_for_element(not local_fire))
		_enemy_formation_art.set_hp_ratio(float(enemy_hp) / float(max_hp))
	_refresh_start_button_label()
	_refresh_round_info_label()
	_refresh_ready_indicator()

func _refresh_round_info_label() -> void:
	if _round_info_label == null:
		return
	var kind: String
	if GameState.team_mode:
		kind = RoundService.schedule_kind_for_round(GameState.round_index)
	else:
		# 教学：和 BattleScreen 用同一个来源，标签才不会和实战对不上。
		kind = TutorialMode.battle_kind()
	var is_en := LocaleManager.get_locale() == "en"
	var type_txt := ("FINAL" if is_en else "最终回合") if kind == "final" else kind.to_upper()
	if is_en:
		_round_info_label.text = "Round %d · %s" % [GameState.round_index, type_txt]
	else:
		_round_info_label.text = "第 %d 回合 · %s" % [GameState.round_index, type_txt]
	var kind_color := Color(0.13, 0.34, 0.27)
	match kind:
		"pvp": kind_color = Color(0.56, 0.15, 0.12)
		"boss": kind_color = Color(0.43, 0.26, 0.05)
		"final": kind_color = Color(0.52, 0.22, 0.06)
	_round_info_label.add_theme_color_override("font_color", kind_color)

func _refresh_start_button_label() -> void:
	if _start_battle_label == null:
		return
	if NetworkService.team_active:
		var my := NetworkService.team_local_slot
		var ready := my >= 0 and my < NetworkService.team_ready.size() and bool(NetworkService.team_ready[my])
		var seconds := int(get_meta("prep_countdown_seconds", -1))
		var suffix := " (%d s)" % seconds if seconds >= 0 else ""
		var ready_text := ("Ready ✓" if LocaleManager.get_locale().begins_with("en") else "已准备") if ready else tr("lobby_ready")
		_start_battle_button.set_idle_text(ready_text + suffix)
		_apply_ready_button_tone(ready)
		_set_ready_orbit(2 if _ready_button_is_busy() else (1 if ready else 0))
	else:
		var seconds := int(get_meta("prep_countdown_seconds", -1))
		_start_battle_button.set_idle_text(tr("ui_start_battle_btn") + (" (%d s)" % seconds if seconds >= 0 else ""))
		_clear_ready_button_tone()
		_set_ready_orbit(2 if _ready_button_is_busy() else 0)


func _set_ready_orbit(mode: int) -> void:
	if is_instance_valid(_ready_orbit_glow):
		_ready_orbit_glow.set_mode(mode)


# 「方案 B · 宝石红 / 青」。见文件上方 READY_TONE_* 常量的注释。
func _apply_ready_button_tone(_ready: bool) -> void:
	# Keep the artwork consistent across states; the moving orbit indicates ready.
	if _start_battle_label != null:
		_start_battle_label.add_theme_color_override("font_color", READY_BTN_TEXT_DEFAULT)


func _clear_ready_button_tone() -> void:
	if _start_battle_label != null:
		_start_battle_label.add_theme_color_override("font_color", READY_BTN_TEXT_DEFAULT)


func _set_ready_button_style(edge: Color, fill: Color) -> void:
	var style := PrepWidgets.menu_button_style()
	style.bg_color = fill
	style.border_color = edge
	for state in ["normal", "hover", "pressed"]:
		_start_battle_button.add_theme_stylebox_override(state, style)


func _ready_button_is_busy() -> bool:
	if _start_battle_button == null:
		return false
	return str(_start_battle_button.action_snapshot().get("state", "")) == "pending"

func show_message(text: String) -> void:
	# V3 P1-04：转发给全局 GloryToast。
	#
	# 函数名保留：9 个调用点、_shop.message_requested 的连接、以及
	# provider.bind_feedback(show_message) 都不用动。
	#
	# 观感上有一处**可见**变化：旧实现是 5px 描边的裸 Label，而备战页背景是
	# 浅蓝水面（ColorRect 0.38/0.70/0.88）——Main._show_back_exit_hint 的注释
	# 早就记着「描边在浅色水面上一样糊」。新的底板是实心面板，可读性更好。
	# 位置和时长照旧（anchor 0.34 / 1.3s + 0.6s）。
	GloryToastScript.show_text(text)


func _build_ready_indicator() -> void:
	# 3v3 准备状态：**上下两行**头像 —— 上面一行 = 自己队 3 个，下面一行 = 对面 3 个。
	# _ready_dots 按「位置」存头像徽章：0-2=自己队、3-5=对面；刷新时再映射到对应 slot。
	# 点头像弹 PrepSeatCard：名字 + 不看留言 + 不听语音。
	#
	# ★ 10.08 反馈第 4 条：改回「两队上下两行」（以前版本就是这样）。
	#   2026-10-06 曾因为「56px 放大后两排压到下面的羁绊/宝藏栏」而改成一排 ——
	#   两行放大时，左栏占位同步增长，给下方羁绊留出空间。
	_ready_indicator = VBoxContainer.new()
	# (7) Ready checks live in the empty TOP-LEFT corner, not the right side.
	_ready_indicator.anchor_left = 0.0
	_ready_indicator.anchor_right = 0.0
	_ready_indicator.anchor_top = 0.0
	_ready_indicator.anchor_bottom = 0.0
	_ready_indicator.offset_left = 16
	_ready_indicator.offset_right = 16 + READY_AVATAR_SIZE * 3 + READY_AVATAR_GAP * 2
	_ready_indicator.offset_top = 8
	_ready_indicator.offset_bottom = 8 + READY_AVATAR_SIZE * 2 + READY_AVATAR_GAP
	_ready_indicator.add_theme_constant_override("separation", READY_AVATAR_GAP)
	_ready_indicator.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_ready_indicator.z_index = 25
	add_child(_ready_indicator)
	SafeArea.track(_ready_indicator)
	_ready_dots = []
	# 两行：0 = 自己队（3 个），1 = 对面（3 个）。
	var rows: Array[HBoxContainer] = []
	for r in 2:
		var row := HBoxContainer.new()
		row.mouse_filter = Control.MOUSE_FILTER_IGNORE
		row.add_theme_constant_override("separation", READY_AVATAR_GAP)
		_ready_indicator.add_child(row)
		rows.append(row)
	for pos in 6:
		var badge := _create_ready_avatar_badge()
		badge.gui_input.connect(_on_ready_badge_input.bind(badge))
		rows[pos / 3].add_child(badge)
		_ready_dots.append(badge)
		VoiceControls.attach_speaking_mic(badge)
	_refresh_ready_indicator()
	get_viewport().size_changed.connect(_refresh_ready_indicator, CONNECT_DEFERRED)
	# 头像上的「正在说话」小麦克风（10-08）：说话状态每 0.25 秒才变一次，这里 0.2 秒看一眼就够。
	var speaking_timer := Timer.new()
	speaking_timer.wait_time = 0.2
	speaking_timer.autostart = true
	speaking_timer.timeout.connect(_refresh_ready_speaking)
	add_child(speaking_timer)


func _refresh_ready_speaking() -> void:
	for badge in _ready_dots:
		if is_instance_valid(badge) and badge.has_meta("slot"):
			VoiceControls.show_speaking_mic(badge, badge.visible and VoiceService.slot_speaking(int(badge.get_meta("slot"))))
	# 表情到点了换回头像：搭这个 0.2 秒的计时器，不另开一个。
	_refresh_ready_stickers()


# 聊天表情顶替头像（2026-11-30，状态在 NetworkService.seat_stickers_shown）。
#
# 头像徽章里的 Frame / Portrait 只动 self_modulate：_refresh_ready_indicator 每次只换它们的贴图，
# 不碰 modulate，两边各管各的、不会互相冲掉；也不影响徽章上的准备勾和「正在说话」小麦克风。
const StickerCatalog := preload("res://scripts/multiplayer/StickerCatalog.gd")

func _refresh_ready_stickers() -> void:
	if GameState.tutorial_mode or not NetworkService.team_active:
		return
	for badge in _ready_dots:
		if not is_instance_valid(badge) or not badge.has_meta("slot"):
			continue
		var slot := int(badge.get_meta("slot"))
		var sticker := badge.get_node_or_null("Sticker") as TextureRect
		if sticker == null:
			continue
		var sticker_id := NetworkService.seat_stickers_shown.active(slot)
		if sticker_id > 0 and NetworkService.room_chat_log.is_muted(slot, NetworkService.team_seat_profiles):
			sticker_id = 0   # 被「屏蔽留言」的人：记录里藏了，头像上也不顶
		var texture: Texture2D = StickerCatalog.texture(sticker_id) if sticker_id > 0 else null
		var on: bool = texture != null and badge.visible
		if on and sticker.texture != texture:
			sticker.texture = texture
			_pop_in_sticker(sticker)
		sticker.visible = on
		if not on:
			sticker.texture = null
		var hidden_alpha := 0.0 if on else 1.0
		for path in ["Frame", "PortraitMask/Portrait"]:
			var layer := badge.get_node_or_null(path) as CanvasItem
			if layer != null and layer.self_modulate.a != hidden_alpha:
				layer.self_modulate.a = hidden_alpha


# 表情冒出来时弹一下（缩放 0.6 → 1.08 → 1），一眼看得出「他刚发了个表情」。
func _pop_in_sticker(node: Control) -> void:
	node.pivot_offset = node.size * 0.5
	node.scale = Vector2(0.6, 0.6)
	var tween := create_tween()
	tween.tween_property(node, "scale", Vector2(1.08, 1.08), 0.12).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	tween.tween_property(node, "scale", Vector2.ONE, 0.08)


# 点（鼠标或手指）头像：弹出这个座位的卡片。再点同一个或点别处就关。
func _on_ready_badge_input(event: InputEvent, badge: Control) -> void:
	var pressed := (event is InputEventMouseButton and (event as InputEventMouseButton).pressed
			and (event as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT) \
		or (event is InputEventScreenTouch and (event as InputEventScreenTouch).pressed)
	if not pressed or not badge.has_meta("slot"):
		return
	# 教学里的座位都是 AI，没有名片、留言和语音可看。
	if GameState.tutorial_mode:
		return
	badge.accept_event()
	open_seat_card(int(badge.get_meta("slot")), badge)


func open_seat_card(slot: int, badge: Control) -> void:
	if ModalStack.has(SEAT_CARD_MODAL_ID):
		ModalStack.pop(SEAT_CARD_MODAL_ID, ModalStack.REASON_PROGRAMMATIC)
	var card := PrepSeatCard.new()
	card.setup(slot)
	card.report_requested.connect(_on_seat_report_requested)
	card.view_board_requested.connect(enter_teammate_view)
	# 贴在头像下面；靠右的头像也不能让卡片伸出屏幕。
	var rect := badge.get_global_rect()
	var view_w := get_viewport_rect().size.x
	card.position = Vector2(clampf(rect.position.x, 8.0, maxf(8.0, view_w - PrepSeatCard.CARD_WIDTH - 8.0)),
		rect.end.y + 8.0)
	ModalStack.push(card, {
		"id": SEAT_CARD_MODAL_ID,
		"owner": self,
		"priority": SEAT_CARD_MODAL_PRIORITY,
		"dismiss_on_backdrop": true,
		# 同佣兵选择那张：小卡片，不把整个画面压暗。
		"backdrop_color": Color.TRANSPARENT,
	})


# --- 看队友棋盘（2026-11-07）------------------------------------------------------
#
# 头像卡片上点「查看棋盘」→ 3D 棋盘和备战席换成队友的（只读），顶上一条写着在看谁、
# 带「回到我的棋盘」。自己的 GameState 从头到尾不动：模型层和棋盘格改读 shown_board / shown_bench
# （PrepShared），交易代码照旧读 GameState，而且整块画面压着一层挡板，什么都点不了。
# 商店 / 羁绊 / 宝藏栏是自己的数据，看的时候先收起来，回来再放出来。
# 数据：NetworkService.team_prep_boards（服务器只转同队的；AI 队友由服务器直接发）。

var _teammate_banner: PrepTeammateBanner = null
var _teammate_shield: Control = null
var _teammate_hidden: Array[CanvasItem] = []
var _teammate_view_count := 0
var _teammate_view_cap := GameConstants.NORMAL_UNIT_CAP


func enter_teammate_view(slot: int) -> void:
	if ModalStack.has(SEAT_CARD_MODAL_ID):
		ModalStack.pop(SEAT_CARD_MODAL_ID, ModalStack.REASON_PROGRAMMATIC)
	var local := int(NetworkService.team_local_slot)
	var teammate := local >= 0 and slot != local and GameConstants.team_of_slot(slot) == GameConstants.team_of_slot(local)
	if GameState.tutorial_mode or not NetworkService.team_active or not teammate:
		return
	if viewing_teammate():
		exit_teammate_view(false)   # 直接从一个队友切到另一个：不先换回自己的皮肤再换走
	teammate_view_slot = slot
	# 11-26：棋盘换成这位队友的皮肤（AI 队友是它这一局的随机皮肤），见 show_view_skin。
	show_view_skin(PrepSkin.seat_skin(NetworkService.team_seat_profiles, NetworkService.team_seat_ai_skins, slot))
	_board_hud.board_source = shown_board
	_board_hud.bench_source = shown_bench
	if not NetworkService.team_prep_boards_changed.is_connected(_on_teammate_board_changed):
		NetworkService.team_prep_boards_changed.connect(_on_teammate_board_changed)
	NetworkService.team_request_prep_board(slot)
	# 挡板：盖住整块画面（棋盘、商店、按钮），只有顶上那一条在它上面。
	_teammate_shield = Control.new()
	_teammate_shield.name = "TeammateViewShield"
	_teammate_shield.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_teammate_shield.mouse_filter = Control.MOUSE_FILTER_STOP
	_teammate_shield.z_index = 3900
	add_child(_teammate_shield)
	_teammate_banner = PrepTeammateBanner.new()
	_teammate_banner.name = "TeammateViewBanner"
	_teammate_banner.anchor_left = 0.5
	_teammate_banner.anchor_right = 0.5
	_teammate_banner.offset_left = -300
	_teammate_banner.offset_right = 300
	_teammate_banner.offset_top = 12
	_teammate_banner.z_index = 3901
	_teammate_banner.back_requested.connect(exit_teammate_view)
	add_child(_teammate_banner)
	SafeArea.track(_teammate_banner)
	_teammate_hidden.clear()
	for panel in [_shop, _synergy, _treasure]:
		var item := panel as CanvasItem
		if item != null and is_instance_valid(item) and item.visible:
			item.visible = false
			_teammate_hidden.append(item)
	_apply_teammate_board()


# restore_skin = false 只给 enter_teammate_view 用：马上要切到另一个队友，皮肤由它接着换。
func exit_teammate_view(restore_skin: bool = true) -> void:
	if not viewing_teammate():
		return
	teammate_view_slot = -1
	teammate_view_board = []
	teammate_view_bench = []
	if restore_skin:
		show_view_skin("")
	if NetworkService.team_prep_boards_changed.is_connected(_on_teammate_board_changed):
		NetworkService.team_prep_boards_changed.disconnect(_on_teammate_board_changed)
	for node in [_teammate_banner, _teammate_shield]:
		if node != null and is_instance_valid(node):
			node.queue_free()
	_teammate_banner = null
	_teammate_shield = null
	for item in _teammate_hidden:
		if is_instance_valid(item):
			item.visible = true
	_teammate_hidden.clear()
	_synergy.show_teammate_board(null)
	_refresh_all()


func _on_teammate_board_changed() -> void:
	if viewing_teammate():
		_apply_teammate_board()


func _apply_teammate_board() -> void:
	var entry := NetworkService.team_prep_board(teammate_view_slot)
	var synced := not entry.is_empty()
	teammate_view_board = (entry.get("board", []) as Array).duplicate()
	teammate_view_board.resize(GameConstants.CELL_COUNT)
	teammate_view_bench = (entry.get("bench", []) as Array).duplicate()
	teammate_view_bench.resize(GameState.BENCH_SLOTS)
	_teammate_view_count = 0
	for cell in teammate_view_board:
		if cell is Dictionary and not bool((cell as Dictionary).get("is_mercenary", false)):
			_teammate_view_count += 1
	_teammate_view_cap = preload("res://scripts/economy/AiHandover.gd").board_cap(entry.get("treasures", []))
	if _teammate_banner != null and is_instance_valid(_teammate_banner):
		_teammate_banner.show_state(str(PrepSeatCard.describe(teammate_view_slot).title), teammate_view_board,
			entry.get("treasures", []), synced)
	_board_hud.refresh_board()
	_board_hud.refresh_bench()
	_synergy.show_teammate_board(teammate_view_board)


# --- 看别人的棋盘时用他的棋盘皮肤（2026-11-26）---------------------------------------
#
# 用户 11-26：看队友棋盘、观战时，棋盘显示**那个人**的皮肤（AI 队友是它这一局的随机皮肤），
# 直接换、不做过渡；被看的人那边什么都不提示。皮肤 id 从座位资料来（PrepSkin.seat_skin），
# 换皮肤 = 设好 PrepSkin.view_id 再走一遍皮肤晚到用的 reapply_prep_skin。
# 观战是建界面之前就设好（PrepScreen._ready_spectator），不走这里。
#
# 一套皮肤的图有 40~50MB（底图 2560×1440、无损导入），在主线程同步读的话，低端安卓点「查看棋盘」
# 会顿一下。所以先在后台线程把那套图读好，全部到齐再一次换上：读的这一小会儿棋子已经是队友的，
# 地面还是原来那张。换回自己的也走同一条路（自己那套 3D 层的图可能已经被放掉了）。
# 别人皮肤的图不进 PrepWidgets 的进程级缓存（PrepWidgets.skin_texture），换回来就释放。
# 离开摆放界面时 PrepScreen._exit_tree 调 drop_view_skin 收尾。

var _view_skin_serial := 0                    # 每要一次 +1：读完时已经不是最新那次要的，就不换
var _view_skin_want := ""                     # 正在等后台读取的那一次要换成谁（"" = 自己的）
var _view_skin_want_serial := -1
var _view_skin_pending: Array[String] = []    # 已经发出、还没取回的后台读取
var _view_skin_loaded: Array[Resource] = []   # 取回来的图先拿在手里，换上之前别被释放


# skin_id = 要显示谁的皮肤；空串 = 换回自己的。
func show_view_skin(skin_id: String) -> void:
	_view_skin_serial += 1   # 之前还在读的那次（如果有）作废
	var look := skin_id if not skin_id.is_empty() else PrepSkin.active_id
	if look == PrepSkin.shown_id():
		# 画面上已经是这张（比如队友和自己用同一张）：只记下现在显示的是谁的，不用重贴。
		PrepSkin.view_id = skin_id
		return
	if not is_inside_tree():
		_apply_view_skin(skin_id)
		return
	var wait := false
	for path in _view_skin_paths(look):
		if path in _view_skin_pending:
			wait = true
		elif not ResourceLoader.has_cached(path) and ResourceLoader.exists(path):
			if ResourceLoader.load_threaded_request(path) == OK:
				_view_skin_pending.append(path)
				wait = true
	if not wait:
		_apply_view_skin(skin_id)   # 图都在内存里：当场换
		return
	_view_skin_want = skin_id
	_view_skin_want_serial = _view_skin_serial
	if not get_tree().process_frame.is_connected(_poll_view_skin):
		get_tree().process_frame.connect(_poll_view_skin)


# 离开摆放界面（PrepScreen._exit_tree）：还在后台读的要取回来 —— 不取的话那几张图会一直挂在
# ResourceLoader 里；再把 PrepSkin.view_id 清回空串，下一个画面用的是自己的皮肤。
# 取回还没读完的会等它读完：只有「刚点查看棋盘 / 刚点回来，回合就开打了」才会碰上。
func drop_view_skin() -> void:
	_view_skin_serial += 1
	_stop_view_skin_poll()
	for path in _view_skin_pending:
		var _discard: Resource = ResourceLoader.load_threaded_get(path)
	_view_skin_pending.clear()
	_view_skin_loaded.clear()
	_view_skin_want_serial = -1
	PrepSkin.view_id = ""


func _apply_view_skin(skin_id: String) -> void:
	PrepSkin.view_id = skin_id
	reapply_prep_skin()


# 换一张皮肤要读的东西：六张图（PrepSkin.SLOTS），用 pulse 波光的皮肤再加那个 shader。
func _view_skin_paths(skin_id: String) -> Array[String]:
	var out: Array[String] = []
	for path in PrepSkin.paths_for(skin_id):
		out.append(str(path))
	if PrepSkin.river_glow_style_for(skin_id) == "pulse":
		out.append(PREP_RIVER_NET_PULSE_SHADER)
	return out


func _poll_view_skin() -> void:
	for path in _view_skin_pending.duplicate():
		var status := ResourceLoader.load_threaded_get_status(path)
		if status == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
			continue
		_view_skin_pending.erase(path)
		# 读失败的也要取一次（拿到 null），把这条读取从 ResourceLoader 里清掉；
		# 换上时 reapply_prep_skin 拿不到图就保持原来那张，和皮肤晚到那条路一样。
		if status == ResourceLoader.THREAD_LOAD_LOADED or status == ResourceLoader.THREAD_LOAD_FAILED:
			var res: Resource = ResourceLoader.load_threaded_get(path)
			if res != null:
				_view_skin_loaded.append(res)
	if not _view_skin_pending.is_empty():
		return
	_stop_view_skin_poll()
	if _view_skin_want_serial == _view_skin_serial:
		_apply_view_skin(_view_skin_want)
	_view_skin_want_serial = -1
	_view_skin_loaded.clear()


func _stop_view_skin_poll() -> void:
	var tree := Engine.get_main_loop() as SceneTree
	if tree != null and tree.process_frame.is_connected(_poll_view_skin):
		tree.process_frame.disconnect(_poll_view_skin)


# 卡片上的「举报」。卡片先收起（举报面板是另一层，叠着看不清下面写了什么），
# owner 填 self —— 离开摆放界面时举报面板跟着关掉，不会留一块吃点击的玻璃板。
func _on_seat_report_requested(code: String, who: String, clip_id: String) -> void:
	if ModalStack.has(SEAT_CARD_MODAL_ID):
		ModalStack.pop(SEAT_CARD_MODAL_ID, ModalStack.REASON_PROGRAMMATIC)
	ReportDialog.new().present(self, code, who, "match", 0, clip_id)


func _create_ready_avatar_badge() -> Control:
	var badge := Control.new()
	badge.custom_minimum_size = Vector2(READY_AVATAR_SIZE, READY_AVATAR_SIZE)
	badge.mouse_filter = Control.MOUSE_FILTER_STOP
	badge.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND

	# 头像裁圆，框盖在头像上面（11.16 起默认框也是空心框）。
	# 头像缩进在金环内，不会盖住框；未来换框只需更新 avatars.json。
	var frame := TextureRect.new()
	frame.name = "Frame"
	AvatarCatalog.set_frame_texture(frame, AvatarCatalog.frame_texture_for(""))
	frame.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	frame.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	frame.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
	badge.add_child(frame)

	# 头像缩进与圆角按尺寸算（原来写死 40 像素时的 7 / 26），放大之后比例不变。
	var inset := READY_AVATAR_INSET
	var mask := Panel.new()
	mask.name = "PortraitMask"
	mask.clip_children = CanvasItem.CLIP_CHILDREN_ONLY
	mask.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mask.offset_left = inset
	mask.offset_top = inset
	mask.offset_right = -inset
	mask.offset_bottom = -inset
	mask.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var circle := StyleBoxFlat.new()
	circle.bg_color = Color.WHITE
	circle.set_corner_radius_all(roundi(READY_AVATAR_SIZE))
	mask.add_theme_stylebox_override("panel", circle)
	badge.add_child(mask)
	# ★ 11.16 用户要求框在头像**上面**（内圈压住头像边缘）：把框挪到头像之后。
	badge.move_child(frame, mask.get_index())

	var portrait := TextureRect.new()
	portrait.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
	portrait.name = "Portrait"
	portrait.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	portrait.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	portrait.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	portrait.mouse_filter = Control.MOUSE_FILTER_IGNORE
	mask.add_child(portrait)

	# 聊天表情（2026-11-30）：有人发表情时整块顶替头像 + 框，几秒后换回（_refresh_ready_stickers）。
	# 加在准备勾之前：勾画在表情上面，「谁准备好了」照样看得见。
	var sticker := TextureRect.new()
	sticker.name = "Sticker"
	sticker.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	sticker.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	sticker.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	sticker.mouse_filter = Control.MOUSE_FILTER_IGNORE
	sticker.visible = false
	badge.add_child(sticker)

	var check := Label.new()
	check.name = "ReadyCheck"
	check.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	check.offset_left = -26
	check.offset_top = -28
	check.offset_right = 2
	check.offset_bottom = 0
	check.text = "✓"
	check.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	check.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	check.add_theme_font_size_override("font_size", 24)
	check.add_theme_color_override("font_color", Color(0.34, 1.0, 0.28))
	check.add_theme_color_override("font_outline_color", Color(0.02, 0.08, 0.01, 1.0))
	check.add_theme_constant_override("outline_size", 4)
	check.mouse_filter = Control.MOUSE_FILTER_IGNORE
	check.visible = false
	badge.add_child(check)
	return badge


func _ready_slot_identity(slot: int) -> Dictionary:
	if GameState.tutorial_mode:
		# 教学：slot 0 是玩家本人（红队），其余 5 个是随机头像的 AI。
		return AccountManager.profile if slot == 0 else {"avatar": TutorialMode.ai_avatar(slot)}
	if slot == int(NetworkService.team_local_slot):
		return AccountManager.profile
	var profiles: Dictionary = NetworkService.team_seat_profiles
	return profiles.get(slot, profiles.get(str(slot), {})) as Dictionary


func _refresh_ready_indicator() -> void:
	if _ready_indicator == null or _ready_dots.size() < 6:
		return
	# 教学没有联机会话，但也要显示 6 个头像（10.19 教程反馈第 3 条）：
	# 座位表取 TutorialMode.start() 写的 GameState.team_slot_states，玩家固定 slot 0（红队）。
	var tutorial := GameState.tutorial_mode
	_ready_indicator.visible = NetworkService.team_active or tutorial
	if not _ready_indicator.visible:
		return
	var states: Array = GameState.team_slot_states if tutorial else NetworkService.team_slot_states
	var ready_arr: Array = [] if tutorial else NetworkService.team_ready
	# 自己队永远在左边：team_local_slot<3=火队(0,1,2)、≥3=水队(3,4,5)；-1(没入队)默认火队在左。
	var local_fire := tutorial or NetworkService.team_local_slot < 3
	var own_slots: Array = [0, 1, 2] if local_fire else [3, 4, 5]
	var enemy_slots: Array = [3, 4, 5] if local_fire else [0, 1, 2]
	var pos_to_slot: Array = own_slots + enemy_slots   # 位置 0-2=自己队、3-5=对面
	for pos in 6:
		var badge: Control = _ready_dots[pos]
		var slot: int = int(pos_to_slot[pos])
		badge.set_meta("slot", slot)
		var st := str(states[slot]) if slot < states.size() else "empty"
		badge.visible = st != "empty"
		if st == "empty":
			continue
		var identity := _ready_slot_identity(slot)
		var portrait := badge.get_node("PortraitMask/Portrait") as TextureRect
		var frame := badge.get_node("Frame") as TextureRect
		var source := AvatarCatalog.texture_for(str(identity.get("avatar", "")))
		# Keep the source alive so repeated ready-state updates reuse its cached resize.
		portrait.set_meta("source_portrait", source)
		var portrait_size := badge.custom_minimum_size.ceil() - Vector2.ONE * (2.0 * READY_AVATAR_INSET)
		portrait.texture = CrispTexture.fit(source, portrait_size, portrait, true)
		AvatarCatalog.set_frame_texture(frame, AvatarCatalog.frame_texture_for(str(identity.get("avatar_frame", ""))))
		var is_ready := st == "dummy" or (slot < ready_arr.size() and bool(ready_arr[slot]))
		var check := badge.get_node("ReadyCheck") as Label
		check.visible = is_ready
	# 上面换了头像与框的贴图：正在顶着表情的那几个要接着顶着。
	_refresh_ready_stickers()

func _create_bench_portrait_card(index: int) -> BenchCellButton:
	var card := BenchCellButton.new()
	card.hud = _board_hud
	card.bench_index = index
	card.screen = self
	card.drag_owner = self
	card.drag_allowed = can_edit_formation
	card.custom_minimum_size = Vector2(80, 72)   # 仅投影生效前的占位；真正大小由 _realign_prep_standby_cells 设定
	card.clip_contents = false   # 关裁剪：格子下方的名字/星级标签才不会被裁掉
	card.text = ""
	card.tooltip_text = tr("ui_bench_slot")
	card.pressed.connect(_on_bench_activated.bind(index, card))
	_overlay.attach_long_press(card, func(): _show_bench_detail(index))
	PrepWidgets.configure_unframed_portrait_card(card, _on_portrait_card_hover)
	_board_hud.bench_buttons.append(card)

	var name_label := PrepWidgets.make_cell_caption()   # 待命格子下方的「名字 ★星级」，和棋盘一致
	card.add_child(name_label)
	_board_hud.bench_card_labels.append(name_label)
	return card
func _mercenary_purchase_reason(index: int) -> String:
	var mercenaries: Array = DataRegistry.get_table("mercenaries").get("mercenaries", [])
	if index < 0 or index >= mercenaries.size():
		return tr("ui_cannot_buy")
	if PrepRules.first_empty_mercenary_slot() < 0:
		return tr("ui_merc_full")
	var mercenary: Dictionary = mercenaries[index]
	# 9.25：教学也用萝卜雇佣兵（与正式局一致），并且从「召唤佣兵」那一步起才开放。
	if GameState.tutorial_mode and not TutorialMode.allows_carrot_action("hire_merc"):
		return TutorialMode.follow_arrow_hint()
	if GameState.carrots < PrepRules.mercenary_hire_cost(mercenary):
		return "Not enough carrots" if LocaleManager.get_locale().begins_with("en") else "萝卜不足"
	return ""

func _on_portrait_card_hover(card: Control, hovered: bool) -> void:
	if card.has_meta("portrait_hover_tween"):
		var previous: Variant = card.get_meta("portrait_hover_tween")
		if previous is Tween:
			(previous as Tween).kill()
	card.pivot_offset = card.size * 0.5
	card.z_index = 20 if hovered else 0
	var tween: Tween = create_tween()
	card.set_meta("portrait_hover_tween", tween)
	var target_scale := Vector2(1.07, 1.07) if hovered else Vector2.ONE
	tween.tween_property(card, "scale", target_scale, 0.12).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)

func _on_refresh_shop_control_pressed() -> void:
	if _shop_refresh_burn == null or _shop_refresh_burn.is_playing():
		return
	# 皮肤预览：特效按**预览的那张**皮肤演（对局里按自己的皮肤），演完本机换一批演示商品
	# （PrepBoardController._preview_reroll_shop）—— 不走下面的扣钱 / 上报 / 存档。
	if not skin_preview_id.is_empty():
		if _shop.refresh_emblem != null and is_instance_valid(_shop.refresh_emblem):
			_shop.refresh_emblem.kick()
		_shop_refresh_burn.play(Callable(self, "_preview_reroll_shop"), PrepSkin.refresh_fx_for(skin_preview_id))
		return
	# 本函数是刷新按钮的**前置**判定（决定放不放燃烧动画）。教程里
	# shop_refresh_all_free() 恒真 ⇒ cost 恒 0；漏抄后 cost 会按
	# shop_refresh_uses_this_round 递增
	# （EconomyService.shop_refresh_cost 在 all_free=false 且 uses>0 时走递增价），
	# 刷几次就超过金币，这里静默 return —— 表现正是「按钮写着免费（ShopPanel 那边
	# 用的是正确判定）、点下去毫无反应」。判定只能接 TutorialMode.shop_refresh_all_free()
	# 这一处，与 PrepBoardController._on_refresh_shop / ShopPanel.refresh 同源。
	var all_free := TutorialMode.shop_refresh_all_free()
	var refresh_cost := EconomyService.shop_refresh_cost(GameState.shop_refresh_uses_this_round, all_free)
	if GameState.gold < refresh_cost:
		return
	if _shop.refresh_emblem != null and is_instance_valid(_shop.refresh_emblem):
		_shop.refresh_emblem.kick()
	_shop_refresh_burn.play(Callable(self, "_on_refresh_shop"))
func _create_mercenary_purchase_card(mercenary: Dictionary, index: int) -> DragButton:
	var card := DragButton.new()
	card.drag_owner = self
	card.drag_allowed = can_edit_formation
	card.custom_minimum_size = MERC_PANEL_CARD_SIZE
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	card.clip_contents = false
	card.text = ""
	card.drag_enabled = false
	# 9.25：教学与正式局一样按萝卜标价。
	# 11.28：卡面价格是「现在雇这只要多少」——同种第 4 只起加价（PrepRules.mercenary_hire_cost）。
	var hire_cost := PrepRules.mercenary_hire_cost(mercenary)
	var hire_surcharge_pct := PrepRules.mercenary_hire_surcharge_pct(mercenary)
	var price_text := ("Carrots %d" if LocaleManager.get_locale().begins_with("en") else "萝卜 %d") % hire_cost
	# 10.16 bug 文档第 2 条：拖拽预览与卡面 name_label（下面 2620 行）必须同一口径 ——
	# 卡面走 PrepWidgets.unit_name，这里原来直读 mercenary.name，英文界面下冒中文。
	card.set_meta("drag_preview_text", "%s\n%s" % [PrepWidgets.unit_name(mercenary), price_text])
	var purchase_reason := _mercenary_purchase_reason(index)
	var can_purchase := purchase_reason.is_empty()
	card.set_meta("can_purchase", can_purchase)
	card.drag_payload = {}
	card.pressed.connect(_on_mercenary_purchase_card_pressed.bind(card, index))
	# 11.11：佣兵长按 = 横版羊皮纸小卡（不带技能图标）
	_overlay.attach_long_press(card, func(): _overlay.show_compact({"def": mercenary, "star": 1, "is_mercenary": true}))
	PrepWidgets.configure_unframed_portrait_card(card, _on_portrait_card_hover)
	card.modulate = Color.WHITE
	# 卡面（格子、缎带、价格牌）都画在招募板上，这里只摆头像和字；坐标是招募板图上的像素。
	var portrait := TextureRect.new()
	portrait.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	portrait.mouse_filter = Control.MOUSE_FILTER_IGNORE
	portrait.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	portrait.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	portrait.position = Vector2(39, 14)
	portrait.size = Vector2(162, 134)
	var portrait_path := str(MERCENARY_PORTRAIT_PATHS.get(str(mercenary.get("id", "")), ""))
	portrait.texture = PrepWidgets.cached_texture(portrait_path)
	card.add_child(portrait)
	# 名字写在头像下面那条缎带上
	var name_label := Label.new()
	name_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	name_label.position = Vector2(35, 155)
	name_label.size = Vector2(170, 30)
	name_label.text = PrepWidgets.unit_name(mercenary)
	name_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	name_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	name_label.clip_text = true
	_style_merc_text(name_label, true, 900, 26, name_label.size)
	card.add_child(name_label)
	# 价格（萝卜）写在最下面的小金牌上
	var price_row := HBoxContainer.new()
	price_row.name = "MercenaryCarrotPrice"
	price_row.alignment = BoxContainer.ALIGNMENT_CENTER
	price_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	price_row.add_theme_constant_override("separation", 6)
	price_row.position = Vector2(68, 201)
	price_row.size = Vector2(108, 28)
	card.add_child(price_row)
	var price_icon := TextureRect.new()
	price_icon.texture = load("res://assets/ui/carrot_camp/icon_carrot.png")
	price_icon.custom_minimum_size = Vector2(23, 24)
	price_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	price_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	price_icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	price_row.add_child(price_icon)
	var price_number := Label.new()
	price_number.text = str(hire_cost)
	price_number.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_style_merc_text(price_number, false, 800, 25, Vector2(52, 28))
	price_row.add_child(price_number)
	# 11.28：加价中的卡在头像右上角挂一块「+50%」小牌，让玩家知道价格为什么变了。
	if hire_surcharge_pct > 0:
		var surcharge_plate := PanelContainer.new()
		surcharge_plate.name = "MercenarySurcharge"
		surcharge_plate.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var surcharge_style := StyleBoxFlat.new()
		surcharge_style.bg_color = Color(0.72, 0.2, 0.1, 0.94)
		surcharge_style.border_color = Color("f5d08a")
		surcharge_style.set_border_width_all(2)
		surcharge_style.set_corner_radius_all(10)
		surcharge_plate.add_theme_stylebox_override("panel", surcharge_style)
		surcharge_plate.position = Vector2(128, 16)
		surcharge_plate.size = Vector2(72, 28)
		card.add_child(surcharge_plate)
		var surcharge_label := Label.new()
		surcharge_label.text = "+%d%%" % hire_surcharge_pct
		surcharge_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		surcharge_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		surcharge_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_style_merc_text(surcharge_label, false, 800, 18, Vector2(64, 22))
		surcharge_label.add_theme_color_override("font_color", Color("fff3d6"))
		surcharge_plate.add_child(surcharge_label)
	# 买不了（萝卜不足 / 佣兵已满 / 教学未到）：头像压暗，头像下沿一条半透明牌子写原因，价格变红
	if not can_purchase:
		portrait.modulate = Color(0.42, 0.42, 0.46)
		price_number.add_theme_color_override("font_color", Color("b5401f"))
		var reason_plate := PanelContainer.new()
		reason_plate.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var plate_style := StyleBoxFlat.new()
		plate_style.bg_color = Color(0.97, 0.86, 0.66, 0.94)
		plate_style.border_color = Color("c7924c")
		plate_style.set_border_width_all(2)
		plate_style.set_corner_radius_all(14)
		reason_plate.add_theme_stylebox_override("panel", plate_style)
		reason_plate.position = Vector2(40, 96)
		reason_plate.size = Vector2(158, 40)
		card.add_child(reason_plate)
		var reason_label := Label.new()
		reason_label.text = purchase_reason
		reason_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		reason_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		reason_label.clip_text = true
		reason_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_style_merc_text(reason_label, false, 800, 20, Vector2(142, 30))
		reason_label.add_theme_color_override("font_color", Color("8a2a12"))
		reason_plate.add_child(reason_label)
	return card

func _on_mercenary_purchase_card_pressed(card: BaseButton, index: int) -> void:
	if bool(card.get_meta("long_press_triggered", false)):
		return
	if not bool(card.get_meta("can_purchase", false)):
		return
	_on_hire_mercenary(index)

# --- 9.17 羁绊激活音 ---------------------------------------------------------
#
# SynergyService 全是无状态纯函数：每次调用全量重算，没有信号、没有 prev 快照。
# 所以「某个羁绊刚跨过某档」只能靠前后对比，没有现成的钩子可挂。
#
# 采样点选在 _refresh_all() 的末尾，而不是 SynergyPanel.refresh() 里：
# 后者有签名早退（_left_panel_signature 不变就直接 return），
# 拿它当采样点会把整档变化整个漏掉。
#
# ---------------------------------------------------------------------------
# 2026-09-17 追加修复：口径从「人数前后比」改成「已解锁档位集合」
#
# 反馈：凑齐「同族 7 人」羁绊时没有声音（面板已经写着「已解锁」）。
#
# 原实现拿人数前后比（was < 档位 <= now），并且「回合号变了就只记基线、不比较」。
# 那条守卫的本意是「下一回合的棋盘可能被服务端整块覆盖，那不是玩家刚做的操作」，
# 可它是拿**回合号**当「棋盘是外面送来的」的代理判断，于是一个真实场景被整帧吃掉：
# ③ 的服务端 state payload 把 round_id 与棋盘**一起**下发（Main.gd:337 / :2491），
# 于是「玩家把第 7 个神放上棋盘」和「回合号 +1」落在同一次 _refresh_all() 里 ——
# 面板显示神7 已解锁，声音一声不响，而快照已经被写成 7，整局不会再补。
# 线上实测（探针 tools/_probe_synergy_roundguard）：同回合 6->7 响 1 次，
# 换回合同帧 6->7 响 0 次。
#
# 现在比的是**集合**：
#   * 「已解锁」= 人数 >= 档位，于是 6->8->6->8 这类人数波动不再是事件，
#     只有档位真的从「未解锁」变「已解锁」才算一次跨档；
#   * 卖掉一个再买回来（掉档后又跨回来）会重新响 —— 那是玩家真的又做了一次
#     这个操作，本来就该有反馈；
#   * 换回合不再重置：那条守卫会把跨档吃掉，而集合口径下每次解锁最多一声，
#     不会因为「服务端整块覆盖」刷屏。
# 「刚进备战页」那一帧仍然只认账不发声：那一刻的棋盘是既有战果
# （上一回合留下的 / 读档 / 服务端下发），进场就为它响是把旧成果当新闻。
# ---------------------------------------------------------------------------
var _synergy_unlocked_before: Dictionary = {}
var _synergy_sampled := false


# 档位键："god@7"。用它而不是人数，是因为人数在档位之间怎么走都不该算事件。
func _synergy_tier_key(race: String, threshold: int) -> String:
	return "%s@%d" % [race, threshold]


# 当前已解锁的档位集合。人数取自 SynergyService（唯一权威），
# 档位取自 RACE_THRESHOLDS —— 与 SynergyPanel 显示的那几档同源，
# tools/audio_sfx_check 会拿这两张表对一遍。
func _synergy_unlocked_tiers() -> Dictionary:
	var counts := SynergyService.count_races_from_board()
	var unlocked: Dictionary = {}
	for race in SynergyService.RACE_THRESHOLDS.keys():
		var race_name := str(race)
		var have := int(counts.get(race_name, 0))
		for threshold in SynergyService.RACE_THRESHOLDS[race]:
			if have >= int(threshold):
				unlocked[_synergy_tier_key(race_name, int(threshold))] = true
	return unlocked


# 由 _refresh_all() 调用。
#
# 一次采样最多响一声：一次操作可能同时跨两档（比如一次性从 6 只补到 8 只，
# god 的 7 档与 human 的 7 档都可能过），那种时候连续两声反而像卡带。
# 快照在**判断之后无条件更新**，所以同一状态被反复采样不会重复响。
#
# 9.17 反馈第 1 条：「目前是激活羁绊就会生效，现在改为只在激活**终极羁绊**时
# 才会生效，例如羁绊『神7·无敌』、『人7·狂战士』。」
#
# 也就是说 2 档 / 4 档的激活不再出声，只有每族的**最高档**（7 档：人7 / 神7 /
# 暗7 / 灵7）才响。判据取自 RACE_THRESHOLDS 的最后一档，不写死 7 ——
# 以后把某一族调成 8 档，这里会跟着走。
#
# **掉档再跨回来仍然算事件**：判据是「这个档位键从无到有」，快照在判断后无条件
# 更新，所以 7→6→7 会响第二声（玩家确实重新激活了终极羁绊）。
func _check_synergy_activation() -> void:
	var unlocked := _synergy_unlocked_tiers()
	if not _synergy_sampled:
		# 刚进备战页的第一帧：只认账，不发声。
		_synergy_sampled = true
		_synergy_unlocked_before = unlocked
		return
	var crossed := false
	# 10.31：画面反馈要**所有**新解锁档位（声音仍只认终极档），所以这里不再 break。
	var new_tiers: Array = []
	for key in unlocked.keys():
		if _synergy_unlocked_before.has(key):
			continue
		new_tiers.append(str(key))
		if _is_ultimate_synergy_tier(str(key)):
			crossed = true
	var dropped_tiers: Array = []
	for key in _synergy_unlocked_before.keys():
		if not unlocked.has(key):
			dropped_tiers.append(str(key))
	_synergy_unlocked_before = unlocked
	if crossed:
		SfxService.play(SfxService.CUE_SYNERGY_ACTIVATE)
	_queue_synergy_visuals(new_tiers, dropped_tiers)


# --- 10.31 羁绊激活画面反馈 ----------------------------------------------------
#
# 分三档（按事件重要程度，见 PrepSynergyActivateBurst 顶部说明）：
#   · minor：该族第 1 档「特性」—— 第一枚该族棋子上场就会触发，太频繁，只弹面板图标；
#   · major：中间档（神3 / 暗2 / 灵4 …）—— 面板弹 + 计数闪种族色 + 棋盘该族全体脚下光环；
#   · ultimate：最高档 —— major 全部 + 光柱 + 屏幕四周种族色暗角 + 档位名弹字。
# 一次操作跨多档时，每族只按它**最高**的新档播一次。
# 掉档（卖掉一枚跌出某档）只让面板图标褪一下色，不做棋盘特效。
#
# 不在这里直接播：_refresh_all() 后面还会重建棋子模型（摆上棋盘那一刻模型会被换新），
# 当场挂上的特效立刻跟着节点没了 —— 与升星同一个坑，所以同样 call_deferred。
func _queue_synergy_visuals(new_tiers: Array, dropped_tiers: Array) -> void:
	var best: Dictionary = {}  # race -> 新解锁的最高档位
	for key in new_tiers:
		var parts := str(key).split("@")
		if parts.size() != 2:
			continue
		best[parts[0]] = maxi(int(best.get(parts[0], 0)), int(parts[1]))
	var dropped_races: Dictionary = {}
	for key in dropped_tiers:
		var parts := str(key).split("@")
		if parts.size() == 2 and not best.has(parts[0]):
			dropped_races[parts[0]] = true
	for race in best.keys():
		var threshold := int(best[race])
		var kind := _synergy_activation_kind(str(race), threshold)
		play_synergy_activation.call_deferred(str(race), threshold, kind)
	for race in dropped_races.keys():
		_synergy.pulse_race.call_deferred(str(race), "drop")


# "minor" / "major" / "ultimate"。判据都取 RACE_THRESHOLDS，不写死数字。
func _synergy_activation_kind(race: String, threshold: int) -> String:
	if _is_ultimate_synergy_tier(_synergy_tier_key(race, threshold)):
		return "ultimate"
	var thresholds: Array = SynergyService.RACE_THRESHOLDS.get(race, [])
	if not thresholds.is_empty() and threshold <= int(thresholds[0]):
		return "minor"
	return "major"


func play_synergy_activation(race: String, threshold: int, kind: String) -> void:
	_synergy.pulse_race(race, kind)
	if kind == "minor":
		return
	play_synergy_board_burst(race, kind == "ultimate")
	if kind == "ultimate":
		play_synergy_ultimate_screen(race, threshold)


# 这个档位键是不是「终极羁绊」。键的格式见 _synergy_tier_key()："god@7"。
#
# 判据 = 该族 RACE_THRESHOLDS 里的**最后一档**。取数组末项而不是判 `== 7`：
# 阈值表是唯一权威（SynergyPanel 与门禁都对它），写死数字会在表变了之后
# 静默失效 —— 而这一条失效的症状是「终极羁绊激活时没声音」，很难联想到这里。
func _is_ultimate_synergy_tier(key: String) -> bool:
	var parts := key.split("@")
	if parts.size() != 2:
		return false
	var thresholds: Array = SynergyService.RACE_THRESHOLDS.get(parts[0], [])
	if thresholds.is_empty():
		return false
	return int(parts[1]) == int(thresholds[thresholds.size() - 1])


func _refresh_all() -> void:
	# 教学局也走自动合成：正式局就是这个规则，教学不能教一套正式局用不上的操作。
	_auto_combine_all()
	if GameState.tutorial_mode:
		TutorialMode.sync()
	RaceRelationService.reconcile_board(GameState.board_slots, GameState.bench_slots, false, true)
	_refresh_formation_status()
	_board_hud.refresh_board()
	_board_hud.refresh_bench()
	_shop.refresh()
	_synergy.refresh()
	_refresh_merc_panel()
	_treasure.refresh()
	_refresh_owned_treasure_logos()
	if _carrot_panel != null and is_instance_valid(_carrot_panel):
		_carrot_panel.refresh()
	_refresh_carrot_counter()
	refresh_tiger_stack_badge()
	if GameState.tutorial_mode:
		TutorialMode.update_overlay()
	_check_team_merc_alert()
	# 9.17：羁绊激活音。放最后 —— 前面的 _auto_combine_all() 可能刚把棋子合成掉、
	# 改变棋盘构成，先采样再判会拿到中间态。
	_check_synergy_activation()
	# 11.04：套装脚下纹 / 联动光点立刻换到重建后的模型上（见 PrepBoardModels.sync_prep_treasure_visuals）。
	sync_prep_treasure_visuals.call_deferred()
	_sync_shop_detail_card()
	# 升星表现放在**模型重建之后**：合成那一刻保留的那枚棋子的模型马上要被换掉
	# （星级变了 ⇒ signature 变了 ⇒ 整个节点 queue_free），当场挂特效立刻就没了。
	flush_star_upgrades()
	_maybe_send_prep_board()


# 自己的棋盘变了就交一份给服务器转给队友（「查看棋盘」用，2026-11-07）。
# _refresh_all 一回合要跑很多次，只在棋盘 / 备战席 / 佣兵 / 宝藏真的变了才发；
# NetworkService 那边再限频（每 0.8 秒最多一份）。
var _prep_board_sent_signature := ""


func _maybe_send_prep_board() -> void:
	if GameState.tutorial_mode or not NetworkService.team_active or bool(get("spectator_view")):
		return
	var parts: PackedStringArray = [str(GameState.round_index)]
	for source in [GameState.board_slots, GameState.bench_slots, GameState.mercenary_slots]:
		for cell in source:
			parts.append("%s:%d" % [(cell as Dictionary).get("id", ""), int((cell as Dictionary).get("star", 1))] if cell is Dictionary else "-")
	parts.append(",".join(PackedStringArray(GameState.owned_treasures)))
	var signature := "|".join(parts)
	if signature == _prep_board_sent_signature:
		return
	_prep_board_sent_signature = signature
	NetworkService.team_send_prep_board()
func _sync_prep_board_readability_geometry() -> void:
	if _board_hud.readability_layer == null or not is_instance_valid(_board_hud.readability_layer):
		return
	var polygons: Array[PackedVector2Array] = []
	for button in _board_hud.buttons:
		var polygon := PackedVector2Array()
		for point in button.cell_polygon:
			polygon.append(button.position + point)
		polygons.append(polygon)
	_board_hud.readability_layer.set_prep_cells(polygons)


func _sync_prep_board_readability_state() -> void:
	# 10.05 反馈第 2 条（含返工）：**平时**棋盘正中显示「上阵数 / 上限」贴地图案、
	# 16 张站位圆圈藏起来；一开始拖棋子上阵就反过来 —— 圆圈接管棋盘当落点引导。
	#
	# `dragging` 必须两条都看：`drop_highlight_active` 是棋盘/待命区拖拽路径写的，
	# 而 `standby_drop_highlight_active` 在待命区那一侧同样表示「正在拖」。商店卡片
	# 起拖时会同时置起这两个（PrepBoardController._on_drag_started）。
	#
	# 这一段**刻意放在可读性层判空之前**：图案与圆圈是核心引导，不该因为玩家在设置里
	# 关掉可读性层、或该层尚未建好，就跟着一起消失（旧版放在判空之后，正中图案在
	# 那种情况下会永远不出现）。
	var dragging := _board_hud.drop_highlight_active or _board_hud.standby_drop_highlight_active
	set_prep_cell_marks_visible(dragging)
	set_prep_deploy_counter_visible(not dragging)
	# 看队友棋盘时正中的「上阵数 / 上限」也是队友的。
	if viewing_teammate():
		set_prep_deploy_counter_values(_teammate_view_count, _teammate_view_cap)
	else:
		set_prep_deploy_counter_values(GameState.normal_unit_count(), GameState.normal_unit_cap())
	_sync_prep_range_ring()
	if _board_hud.readability_layer == null or not is_instance_valid(_board_hud.readability_layer):
		return
	_board_hud.readability_layer.set_guides_enabled(PlayerProfile.board_readability_enabled)
	_board_hud.readability_layer.set_low_quality(VFXManager.get_quality_tier() == VFXQualityBudget.Tier.LOW)
	_board_hud.readability_layer.set_direction_texts(tr("board_frontline"), tr("board_backline"))
	_board_hud.readability_layer.set_prep_state(
		_board_hud._selected_board,
		_board_hud.drop_highlight_active,
		_board_hud.drop_hover_index,
		_board_hud.player_color()
	)


# 射程圈（11-08 用户要求：拖动棋子时显示攻击距离）。两个来源：
#   * 拖动中：圆心 = 手指悬着的那一格（range_hover_index，能不能放下都算），
#     射程取**被拖的那只**（棋盘 / 待命 / 商店卡）；手指不在棋盘格上就不画。
#   * 长按查看属性：圆心 = 检视格（_selected_board），射程取那格上的棋子。
# 拖动优先（拖动开始会停掉长按，两者本来就互斥，这里只是写明先后）。
# 跟「战场辅助标记」开关走 —— 它和战斗里点选单位的射程圈是同一类标记，关了就都不画。
func _sync_prep_range_ring() -> void:
	var center := -1
	var definition := {}
	if PlayerProfile.board_readability_enabled:
		if _board_hud.drop_highlight_active:
			center = _board_hud.range_hover_index
			definition = _prep_drag_payload_unit_def(_active_drag_payload)
		elif _board_hud._selected_board >= 0 and _board_hud._selected_board < GameState.board_slots.size():
			center = _board_hud._selected_board
			var cell_value = GameState.board_slots[center]
			if typeof(cell_value) == TYPE_DICTIONARY:
				definition = _prep_display_unit_def(cell_value as Dictionary)
	if center < 0 or definition.is_empty():
		set_prep_range_ring(-1, 0.0)
		return
	set_prep_range_ring(center, prep_range_px_for_def(definition))


# 拖动数据 {"kind", "index"} → 被拖那只棋子的显示用定义（取射程用）。取不到返回空表。
func _prep_drag_payload_unit_def(payload: Dictionary) -> Dictionary:
	var index := int(payload.get("index", -1))
	var cell_value: Variant = null
	match str(payload.get("kind", "")):
		"board":
			if index >= 0 and index < GameState.board_slots.size():
				cell_value = GameState.board_slots[index]
		"bench":
			if index >= 0 and index < GameState.bench_slots.size():
				cell_value = GameState.bench_slots[index]
		"shop":
			# 商店报价本身就是单位定义；买下来是 1 星（与 _buy_or_merge_shop_to_board 同口径）。
			if index >= 0 and index < GameState.shop_offers.size() and typeof(GameState.shop_offers[index]) == TYPE_DICTIONARY:
				var offer: Dictionary = GameState.shop_offers[index]
				cell_value = {"id": str(offer.get("id", "")), "star": 1, "def": offer}
	if typeof(cell_value) != TYPE_DICTIONARY:
		return {}
	return _prep_display_unit_def(cell_value as Dictionary)
# --- 10.12 bug 文档第 4 条：棋子 轻点 / 长按 / 拖拽 三态分流 ---------------------
#
# 需求（用户原话）：
#   「只是点击棋子的时候，不会变成选中棋子；长按棋子不动为查看属性，查看属性不会
#     使棋子变成挪动状态；按住棋子（未出现属性弹窗时）进行拖动到相应落点才会进行挪动。」
#
# 三个手势都落在**同一个按钮**上，靠 PrepDetailOverlay 在按钮 meta 上留下的
# 手势判据来分流（它自己就是这么设计的：long_press_triggered / long_press_cancelled
# 由 attach_long_press 写，pressed 回调负责「消费」掉长按那一次）。
#
#   * 拖拽（按住移动 > PrepDragButton.DRAG_START_DISTANCE）：PrepDragButton 自己
#     force_drag 起拖，引擎不再发 pressed ⇒ 天然不会走下面这两个 wrapper。
#   * 长按（按住不动 0.7s）：meta long_press_consumed=true ⇒ consume_long_press 返真
#     ⇒ 直接 return，**不**把 pressed 交给业务。这就是旧版「弹完属性又顺手选中」的洞。
#   * 轻点：meta 全为假 ⇒ consume 返假 ⇒ 交给 _on_board_pressed / _on_bench_pressed。
#     那两个函数在第 4 条之后对棋子本身**什么都不做**（轻点不选中），只保留
#     「商店卡已选中 → 点格子买入」这条针对商店卡片的链。
func _on_board_activated(index: int, cell: BaseButton) -> void:
	if _overlay.consume_long_press(cell):
		return
	_on_board_pressed(index)

func _on_bench_activated(index: int, card: BaseButton) -> void:
	if _overlay.consume_long_press(card):
		return
	_on_bench_pressed(index)

# 长按查看属性：详情框 + 该格的射程预览。
#
# 射程预览（BoardReadabilityLayer 的「选中格 + range 格」）此前由**轻点选中**驱动；
# 第 4 条把轻点选中去掉之后，把它挂到「查看属性」这个手势上 —— 它本来就是玩家判断
# 范围的凭据（README 2026-10-05 第 2 条那处口径判断）。
# 只写 _board_hud._selected_board 这一个「检视格」标记；挪动链路已不读它（见
# _on_board_pressed 的注释），所以长按**不会**让棋子变成可挪动态。
func _inspect_board_cell(index: int) -> void:
	if index < 0 or index >= GameState.board_slots.size():
		return
	if GameState.board_slots[index] == null:
		# 空格不弹详情、也不点亮（_show_board_detail 对空格本来就静默 return）。
		return
	_board_hud._selected_board = index
	_board_hud._selected_bench = -1
	_refresh_all()
	_show_board_detail(index)

# 详情框一关，检视高亮就该消失 —— 否则会留下一个「看起来还选中着」的格子，
# 那正是第 4 条要消掉的现象。每帧比一次「上帧开着 / 这帧关了」，只在翻转那一下清。
var _overlay_was_showing := false

func _sync_board_inspect_after_overlay() -> void:
	var showing := _overlay.is_showing()
	if _overlay_was_showing and not showing \
			and _board_hud != null and is_instance_valid(_board_hud) \
			and _board_hud._selected_board >= 0:
		_board_hud._selected_board = -1
		_board_hud._selected_bench = -1
		_sync_prep_board_readability_state()
	_overlay_was_showing = showing

func _load_board_art_texture() -> Texture2D:
	return null
func _show_gold_interest_detail() -> void:
	_overlay.show_gold_interest(_shop.format_gold_interest_detail())
func _refresh_merc_panel() -> void:
	if _merc_scroll != null:
		_merc_scroll.visible = true
	for child in _merc_panel.get_children():
		child.queue_free()
	# 佣兵「佣兵」开启按钮已移到右上角统计/战力列下面（盾牌框）。
	# 已购佣兵不在备战界面出模型，只在佣兵弹窗右上角显示「已雇 N/8」。
	_refresh_mercenary_overlay()

func _hired_mercenary_count() -> int:
	var n := 0
	for cell in GameState.mercenary_slots:
		if cell != null:
			n += 1
	return n

func _refresh_mercenary_overlay() -> void:
	if not _merc_picker_open:
		# 关：交给 ModalStack。content 连同 12 张卡一起被销毁 ——
		# 迁移前是「留在树里、手动清空网格」，现在整棵子树都不在了。
		# 业务状态由 modal_closed 统一收口（见 _on_merc_picker_modal_closed）。
		if ModalStack.has(MERC_PICKER_MODAL_ID):
			ModalStack.pop(MERC_PICKER_MODAL_ID, ModalStack.REASON_PROGRAMMATIC)
		else:
			_merc_picker_teardown_state()
		return

	if not ModalStack.has(MERC_PICKER_MODAL_ID):
		var content := _create_merc_picker_content()
		var modal_id := ModalStack.push(content, {
			"id": MERC_PICKER_MODAL_ID,
			"owner": self,
			"priority": MERC_PICKER_MODAL_PRIORITY,
			# 取代迁移前 PrepScreen._unhandled_input() 里那段手写的矩形外点击判定。
			"dismiss_on_backdrop": true,
			# 迁移前面板外没有任何变暗，backdrop 再上色就是改视觉。
			"backdrop_color": Color.TRANSPARENT,
		})
		if modal_id.is_empty():
			# 上面已用 has() 挡过重复；走到这里说明 push 真的失败了。
			# content 已由 push 收走，不能再 free，只清引用。
			_merc_picker_open = false
			_merc_picker_teardown_state()
			return
		_merc_overlay = content
		_sync_merc_picker_content_rect()

	if _merc_overlay_grid == null or not is_instance_valid(_merc_overlay_grid):
		return
	# 计数放在下面的签名短路之前，否则签名没变时会漏更新。
	if _merc_count_label != null:
		var hired_text := tr("ui_merc_hired_count") % [_hired_mercenary_count(), GameState.MERCENARY_SLOTS]
		if _merc_count_label.text != hired_text:
			_merc_count_label.text = hired_text
			_style_merc_text(_merc_count_label, true, 800, 26, _merc_count_label.size)
	var title_text := tr("ui_choose_mercenary")
	if _merc_title_label.text != title_text:
		_merc_title_label.text = title_text
		_style_merc_text(_merc_title_label, true, 900, 52, _merc_title_label.size)
	# 打开状态下只有影响卡片内容的数据变了才重建 12 张卡。
	# 卡片价格与可买判据在非教学局读的是**萝卜**（_mercenary_purchase_reason），
	# 签名却只有金币 —— 萝卜变了卡片不重建：涨了还挂着「萝卜不足」点不动，
	# 跌了（比如抽了一次 50 萝卜的升级石）还显示可买，点下去在
	# PrepBoardController._on_hire_mercenary 静默 return，没有任何提示。
	# 签名必须覆盖该分区渲染的全部数据（见本文件 :138 的约定）。
	var sig := JSON.stringify([
		GameState.gold,
		GameState.carrots,
		GameState.mercenary_slots,
		GameState.tutorial_mode,
		# 教学里佣兵是否开放随步骤变化（allows_carrot_action("hire_merc")），也要进签名。
		GameState.tutorial_mode and TutorialMode.allows_carrot_action("hire_merc"),
		LocaleManager.get_locale(),
	])
	if sig == _merc_overlay_signature:
		return
	_merc_overlay_signature = sig
	for child in _merc_overlay_grid.get_children():
		_merc_overlay_grid.remove_child(child)
		child.queue_free()
	var mercs: Array = DataRegistry.get_table("mercenaries").get("mercenaries", [])
	for i in mercs.size():
		var m: Dictionary = mercs[i]
		_merc_overlay_grid.add_child(_create_mercenary_purchase_card(m, i))

func _toggle_merc_picker() -> void:
	_merc_picker_open = not _merc_picker_open
	if _merc_picker_open:
		_close_carrot_camp()
		_close_team_mercs_picker()
		_shop.close_picker()
	_refresh_merc_panel()

func _close_merc_picker() -> void:
	if not _merc_picker_open:
		return
	_merc_picker_open = false
	_refresh_merc_panel()
# 每次打开现建佣兵选择层：整张招募板图 + 按图上位置摆的标题、计数、关闭键、4 列网格。
# 板子按 1672×941 的图像素坐标排版，再整体缩放塞进宿主矩形（见 _layout_merc_board）。
# 只让可见板面挡住 backdrop，贴图留白仍可点击关闭。
func _create_merc_picker_content() -> PanelContainer:
	var overlay := PanelContainer.new()
	overlay.name = "MercPickerOverlay"
	overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	overlay.add_theme_stylebox_override("panel", StyleBoxEmpty.new())
	var holder := Control.new()
	holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
	overlay.add_child(holder)
	var board := Control.new()
	board.name = "MercBoard"
	board.size = MERC_PANEL_ART_SIZE
	board.mouse_filter = Control.MOUSE_FILTER_IGNORE
	holder.add_child(board)
	var art := TextureRect.new()
	art.texture = PrepWidgets.cached_texture(MERC_PANEL_ART_PATH)
	art.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	art.stretch_mode = TextureRect.STRETCH_SCALE
	art.position = Vector2.ZERO
	art.size = MERC_PANEL_ART_SIZE
	art.mouse_filter = Control.MOUSE_FILTER_IGNORE
	board.add_child(art)
	# Transparent padding in the texture must pass clicks to the modal backdrop.
	var hit_area := Control.new()
	hit_area.name = "BoardHitArea"
	hit_area.position = MERC_PANEL_VISIBLE_RECT.position
	hit_area.size = MERC_PANEL_VISIBLE_RECT.size
	hit_area.mouse_filter = Control.MOUSE_FILTER_STOP
	board.add_child(hit_area)
	# 标题写在顶上那条缎带上
	_merc_title_label = Label.new()
	_merc_title_label.name = "MercPickerTitle"
	_merc_title_label.position = Vector2(666, 22)
	_merc_title_label.size = Vector2(338, 62)
	_merc_title_label.clip_text = true
	_merc_title_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_merc_title_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_merc_title_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	board.add_child(_merc_title_label)
	# 右上角计数牌「已雇 N/8」：备战界面没有其它已购佣兵的提示，这里是唯一的计数反馈。
	_merc_count_label = Label.new()
	_merc_count_label.position = Vector2(1183, 77)
	_merc_count_label.size = Vector2(124, 32)
	_merc_count_label.clip_text = true
	_merc_count_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_merc_count_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_merc_count_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	board.add_child(_merc_count_label)
	# 关闭键：图上画好了，这里只放一块透明的点按区
	var close := Button.new()
	close.name = "MercPickerClose"
	close.flat = true
	close.focus_mode = Control.FOCUS_NONE
	close.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	for state in ["normal", "hover", "pressed", "focus"]:
		close.add_theme_stylebox_override(state, StyleBoxEmpty.new())
	close.position = Vector2(1330, 46)
	close.size = Vector2(88, 88)
	close.accessibility_name = tr("ui_close")
	close.pressed.connect(_close_merc_picker)
	board.add_child(close)
	_merc_overlay_grid = GridContainer.new()
	_merc_overlay_grid.columns = 4
	_merc_overlay_grid.position = MERC_PANEL_GRID_ORIGIN
	_merc_overlay_grid.add_theme_constant_override("h_separation", int(MERC_PANEL_GRID_GAP.x))
	_merc_overlay_grid.add_theme_constant_override("v_separation", int(MERC_PANEL_GRID_GAP.y))
	board.add_child(_merc_overlay_grid)
	overlay.resized.connect(_layout_merc_board.bind(overlay, board))
	_layout_merc_board.call_deferred(overlay, board)
	return overlay


# 招募板等比缩放、居中塞进宿主矩形（留一点边，别顶到屏幕边）
func _layout_merc_board(overlay: Control, board: Control) -> void:
	if not is_instance_valid(overlay) or not is_instance_valid(board):
		return
	var avail := overlay.size
	if avail.x <= 0.0 or avail.y <= 0.0:
		return
	var k := minf(avail.x / MERC_PANEL_ART_SIZE.x, avail.y / MERC_PANEL_ART_SIZE.y)
	board.scale = Vector2(k, k)
	board.position = (avail - MERC_PANEL_ART_SIZE * k) * 0.5


func _fit_prep_caption(label: Label, font_size: int, available: Vector2) -> void:
	var font := label.get_theme_font("font")
	while font_size > 1 and (font.get_height(font_size) > available.y \
			or font.get_string_size(label.text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x > available.x):
		font_size -= 1
	label.add_theme_font_size_override("font_size", font_size)


func _style_merc_text(label: Label, serif: bool, weight: int, font_size: int, available: Vector2) -> void:
	label.add_theme_font_override("font", UnitDetailCardScript.font(serif, weight))
	_fit_prep_caption(label, font_size, available)
	label.add_theme_color_override("font_color", MERC_RECRUITMENT_INK)
	label.add_theme_color_override("font_outline_color", Color.TRANSPARENT)
	label.add_theme_constant_override("outline_size", 0)


# 招募板按设计图几乎占满屏幕高度：居中、上下各留 10px，宽度按图的比例，
# 但不超过「屏宽 - 两侧按钮列」—— 内容矩形仍然小于全屏（modal_lifecycle 的判据）。
func _sync_merc_picker_content_rect() -> void:
	if _merc_overlay == null or not is_instance_valid(_merc_overlay) or not _merc_overlay.is_inside_tree():
		return
	var vp := get_viewport_rect().size
	var h := vp.y - 20.0
	var w := minf(h * MERC_PANEL_ART_SIZE.x / MERC_PANEL_ART_SIZE.y, vp.x - 320.0)
	h = w * MERC_PANEL_ART_SIZE.y / MERC_PANEL_ART_SIZE.x
	_merc_overlay.set_anchors_preset(Control.PRESET_TOP_LEFT, true)
	_merc_overlay.global_position = (vp - Vector2(w, h)) * 0.5
	_merc_overlay.size = Vector2(w, h)


# 模态被任何一条路关掉时（点外面、close_all、owner 释放、程序化 pop）都会走到这里。
func _on_merc_picker_modal_closed(id: String, _reason: String) -> void:
	if id != MERC_PICKER_MODAL_ID:
		return
	_merc_picker_open = false
	_merc_picker_teardown_state()


# content 已由 ModalStack 销毁（或即将销毁），这里只清本页面持有的引用。
# 不 free 任何节点 —— 所有权在 push 时就交出去了。
# 卡片的 pressed / 长按连接随卡片一起消失，不会累积。
func _merc_picker_teardown_state() -> void:
	_merc_overlay_signature = "unset"
	_merc_overlay = null
	_merc_overlay_grid = null
	_merc_title_label = null
	_merc_count_label = null


# ─── team mercs review stage ──────────────────────────────────────────────────

func _build_team_mercs_overlay(center_host: Control) -> void:
	# 迁进 ModalStack 之后这里**不再建 content**。ModalStack.push() 接管 content、
	# pop() 会销毁它，所以常驻一份再靠 visible 开关的老做法在这里行不通：
	# 任何一次 close_all / owner 释放都会让常驻引用变成死指针。
	#
	# 这里只保留三样必须跨开合存活的东西：宿主引用、30Hz 渲染节流计时器、
	# 以及网络刷新的信号连接。content 每次打开现建、关闭即弃（见 §3.3 的第一条）。
	# 代价比看上去小：舞台模型**本来就是每次打开重建**的（关闭时清空、
	# 打开时 _rebuild_team_mercs_stage()），新增的只有 SubViewport + 环境 + 两盏灯 + 相机。
	_team_mercs_host = center_host
	if not center_host.item_rect_changed.is_connected(_sync_team_mercs_content_rect):
		center_host.item_rect_changed.connect(_sync_team_mercs_content_rect)
	if not center_host.item_rect_changed.is_connected(_sync_merc_picker_content_rect):
		center_host.item_rect_changed.connect(_sync_merc_picker_content_rect)
	# 30Hz 渲染节流：和河流视口同一采样率，动画推进不受影响。
	# 挂在 self 上而不是 content 里 —— 它要跨开合存活，且 pop() 不该带走它。
	_team_mercs_render_timer = Timer.new()
	_team_mercs_render_timer.wait_time = 1.0 / PREP_RIVER_RENDER_HZ
	_team_mercs_render_timer.timeout.connect(_on_team_mercs_render_tick)
	add_child(_team_mercs_render_timer)
	if not NetworkService.team_prep_mercs_changed.is_connected(_on_team_prep_mercs_changed):
		NetworkService.team_prep_mercs_changed.connect(_on_team_prep_mercs_changed)
	# backdrop / close_all / owner 释放都能绕过本页面直接关掉模态，
	# 统一在这里把业务状态同步回来，避免 _team_mercs_open 与栈不一致。
	if not ModalStack.modal_closed.is_connected(_on_team_mercs_modal_closed):
		ModalStack.modal_closed.connect(_on_team_mercs_modal_closed)
	if not ModalStack.modal_closed.is_connected(_on_merc_picker_modal_closed):
		ModalStack.modal_closed.connect(_on_merc_picker_modal_closed)


# 检阅台只展示，内外点击都交给 ModalStack 的 backdrop 拦截并关闭。
func _create_team_mercs_content() -> Control:
	var overlay := PanelContainer.new()
	overlay.name = "TeamMercsReviewOverlay"
	overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	overlay.add_theme_stylebox_override("panel", StyleBoxEmpty.new())
	var stage_holder := Control.new()
	stage_holder.clip_contents = true
	stage_holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
	stage_holder.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	overlay.add_child(stage_holder)
	var stage_background := TextureRect.new()
	stage_background.texture = PrepWidgets.cached_texture(TEAM_MERCS_STAGE_BACKGROUND_PATH)
	stage_background.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	stage_background.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	stage_background.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	stage_background.mouse_filter = Control.MOUSE_FILTER_IGNORE
	stage_holder.add_child(stage_background)
	var viewport_container := SubViewportContainer.new()
	viewport_container.stretch = true
	viewport_container.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	viewport_container.mouse_filter = Control.MOUSE_FILTER_IGNORE
	stage_holder.add_child(viewport_container)
	_team_mercs_viewport = SubViewport.new()
	_team_mercs_viewport.own_world_3d = true
	_team_mercs_viewport.transparent_bg = true
	_team_mercs_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	viewport_container.add_child(_team_mercs_viewport)
	# 灯光/环境照抄备战河流视口，让模型观感一致；背景色同弹窗底色，视觉上无缝
	var env_node := WorldEnvironment.new()
	var stage_env := Environment.new()
	stage_env.background_mode = Environment.BG_COLOR
	stage_env.background_color = Color(0.0, 0.0, 0.0, 0.0)
	stage_env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	stage_env.ambient_light_color = Color(0.58, 0.68, 0.61)
	stage_env.ambient_light_energy = 0.40
	stage_env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	env_node.environment = stage_env
	_team_mercs_viewport.add_child(env_node)
	var key_light := DirectionalLight3D.new()
	key_light.light_color = Color(1.0, 0.92, 0.76)
	key_light.light_energy = 0.64
	key_light.rotation_degrees = Vector3(-52.0, -28.0, 0.0)
	key_light.shadow_enabled = false
	_team_mercs_viewport.add_child(key_light)
	var fill_light := DirectionalLight3D.new()
	fill_light.light_color = Color(0.48, 0.68, 0.82)
	fill_light.light_energy = 0.18
	fill_light.rotation_degrees = Vector3(-38.0, 142.0, 0.0)
	fill_light.shadow_enabled = false
	_team_mercs_viewport.add_child(fill_light)
	var camera := Camera3D.new()
	camera.fov = TEAM_MERCS_CAMERA_FOV
	camera.look_at_from_position(TEAM_MERCS_CAMERA_POSITION, TEAM_MERCS_CAMERA_TARGET, Vector3.UP)
	camera.current = true
	_team_mercs_camera = camera
	_team_mercs_viewport.add_child(camera)
	_team_mercs_stage_root = Node3D.new()
	_team_mercs_stage_root.name = "TeamMercsStageRoot"
	_team_mercs_stage_root.scale = Vector3.ONE * TEAM_MERCS_STAGE_SCALE
	_team_mercs_viewport.add_child(_team_mercs_stage_root)
	_team_mercs_empty_label = Label.new()
	_team_mercs_empty_label.text = tr("ui_team_mercs_empty")
	_team_mercs_empty_label.visible = false
	_team_mercs_empty_label.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_team_mercs_empty_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_team_mercs_empty_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_team_mercs_empty_label.add_theme_font_size_override("font_size", 18)
	_team_mercs_empty_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	stage_holder.add_child(_team_mercs_empty_label)
	_team_mercs_label_layer = Control.new()
	_team_mercs_label_layer.name = "TeamMercsRowLabels"
	_team_mercs_label_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_team_mercs_label_layer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	stage_holder.add_child(_team_mercs_label_layer)
	_team_mercs_row_labels.clear()
	return overlay


# content 挂在 ModalStack 的全屏 root 下，不再自动跟随 center_host 的布局，
# 所以开合与尺寸变化时都要把它钉回宿主的屏幕矩形 —— 否则舞台会铺满整屏，
# 那就是改视觉了。
func _sync_team_mercs_content_rect() -> void:
	_sync_modal_content_to_host(_team_mercs_overlay)
	_update_team_mercs_row_labels()


# 备战页两个模态共用：content 挂在 ModalStack 的全屏 root 下，不再自动跟随
# center_host 的布局，所以开合与尺寸变化时都要把它钉回宿主的屏幕矩形 ——
# 否则面板会铺满整屏，那就是改视觉了。
func _sync_modal_content_to_host(content: Control) -> void:
	if content == null or not is_instance_valid(content):
		return
	if _team_mercs_host == null or not is_instance_valid(_team_mercs_host):
		return
	if not _team_mercs_host.is_inside_tree():
		return
	var host_rect := _team_mercs_host.get_global_rect()
	content.set_anchors_preset(Control.PRESET_TOP_LEFT, true)
	content.global_position = host_rect.position
	content.size = host_rect.size


# 模态被任何一条路关掉时（点外面、close_all、owner 释放、程序化 pop）都会走到这里。
# 业务状态、计时器、SubViewport、舞台引用统一在这里收口，避免出现
# 「栈里没了但 _team_mercs_open 还是 true」这种两边不一致。
func _on_team_mercs_modal_closed(id: String, _reason: String) -> void:
	if id != TEAM_MERCS_MODAL_ID:
		return
	_team_mercs_open = false
	_team_mercs_teardown_state()


# content 已由 ModalStack 销毁（或即将销毁），这里只负责把本页面持有的引用清干净。
# 不 free 任何节点 —— 所有权在 push 时就交出去了。
func _team_mercs_teardown_state() -> void:
	_team_mercs_stage_signature = "unset"
	if _team_mercs_render_timer != null and is_instance_valid(_team_mercs_render_timer):
		_team_mercs_render_timer.stop()
	if _team_mercs_viewport != null and is_instance_valid(_team_mercs_viewport):
		_team_mercs_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	_team_mercs_overlay = null
	_team_mercs_viewport = null
	_team_mercs_stage_root = null
	_team_mercs_empty_label = null
	_team_mercs_label_layer = null
	_team_mercs_camera = null
	_team_mercs_row_labels.clear()
	_team_mercs_rows.clear()


func _on_team_mercs_render_tick() -> void:
	# content 现在每次开合都会被 ModalStack 销毁重建，所以除了 null 还要判有效性。
	if not _team_mercs_open or not is_visible_in_tree():
		return
	if _team_mercs_viewport != null and is_instance_valid(_team_mercs_viewport):
		_team_mercs_viewport.render_target_update_mode = SubViewport.UPDATE_ONCE

func _on_team_prep_mercs_changed() -> void:
	_check_team_merc_alert()
	if _team_mercs_open:
		_refresh_team_mercs_overlay()

func _toggle_team_mercs_picker() -> void:
	_team_mercs_open = not _team_mercs_open
	if _team_mercs_open:
		_close_carrot_camp()
		_close_merc_picker()
		if _team_merc_alert != null:
			_team_merc_alert.mark_seen()
		# Opening the stage acknowledges everything already received.
		_team_merc_counts_snapshot = _team_merc_counts()
		_team_merc_snapshot_round = GameState.round_index
		_team_merc_snapshot_initialized = true
	_refresh_team_mercs_overlay()

func _team_merc_counts() -> Dictionary:
	var counts: Dictionary = {}
	var my_slot := NetworkService.team_local_slot if NetworkService.team_active else 0
	if my_slot < 0:
		my_slot = 0
	if not NetworkService.team_active:
		var local_count := 0
		for cell in GameState.mercenary_slots:
			if typeof(cell) == TYPE_DICTIONARY:
				local_count += 1
		counts[my_slot] = local_count
		return counts

	var first := GameConstants.team_first_slot(GameConstants.team_of_slot(my_slot))
	for slot in range(first, first + GameConstants.TEAM_SIDE_SIZE):
		if slot == my_slot:
			var local_count := 0
			for cell in GameState.mercenary_slots:
				if typeof(cell) == TYPE_DICTIONARY:
					local_count += 1
			counts[slot] = local_count
		else:
			counts[slot] = NetworkService.team_prep_merc_ids(slot, GameState.round_index).size()
	return counts

func _check_team_merc_alert() -> void:
	# 9.17：`_team_merc_alert == null` 的早退**从函数开头挪到了控件交互那两行**。
	# 原先它和 tutorial 一起挡在最前面，于是「数变化」这段也跟着控件走了 ——
	# 而队伍召唤音应当由「队友多了一个佣兵」这个事实决定，不该由某个控件建没建出来决定。
	# 拆开之后：数照常采样，控件相关的分支各自判空。
	if GameState.tutorial_mode:
		return
	var current := _team_merc_counts()
	if not _team_merc_snapshot_initialized or _team_merc_snapshot_round != GameState.round_index:
		_team_merc_counts_snapshot = current
		_team_merc_snapshot_round = GameState.round_index
		_team_merc_snapshot_initialized = true
		return

	var increased := false
	var teammate_increased := false
	# 自己那一格的口径必须和 `_team_merc_counts()` 里**完全一致**（同一个三元 + 同一个
	# `< 0` 归一），否则下面「这是不是我自己的座位」判错，房主那条会双响或干脆不响。
	var my_slot := NetworkService.team_local_slot if NetworkService.team_active else 0
	if my_slot < 0:
		my_slot = 0
	for slot_value in current:
		var slot := int(slot_value)
		if int(current.get(slot, 0)) > int(_team_merc_counts_snapshot.get(slot, 0)):
			increased = true
			if slot != my_slot:
				teammate_increased = true
	_team_merc_counts_snapshot = current

	# 9.17：队伍召唤音 —— **队友**多雇了一个佣兵，全队都该听到这条召唤音。
	#
	# 只补队友那一半：自己那一次由「确认自己成功了」的本地路径播 ——
	#   客机：服务端回执落地处 `_on_carrot_economy_receipt`（action == hire_merc_carrot）
	#   房主 / 单机 / 教程：成交那行 `PrepBoardController._hire_mercenary_to_slot`
	# 这里若连自己那格也播就会双响：`_team_merc_counts()` 把自己的座位也算进 current，
	# 而 `_refresh_all()` 结尾就会调到本函数。
	#
	# 不按增量条数分次播：雇佣是一次一个（每回只填一个空槽），增量恒为 1；
	# 真出现 +N 只可能是中途重连后的整表重发，那种也该只响一声。
	# 「首次观察」与「换回合」两种误响来源已经在上面 return 掉，迟到同步不会凭空响。
	if teammate_increased:
		SfxService.play(SfxService.CUE_MERC_SUMMON)

	if not increased or _team_merc_alert == null:
		return
	if _team_mercs_open:
		_team_merc_alert.mark_seen()
		_refresh_team_mercs_overlay()
	else:
		_team_merc_alert.notify_summon()

func _close_team_mercs_picker() -> void:
	if not _team_mercs_open:
		return
	_team_mercs_open = false
	_refresh_team_mercs_overlay()

func _refresh_team_mercs_overlay() -> void:
	if not _team_mercs_open:
		# 关：交给 ModalStack。content 连同 SubViewport、舞台模型和它们的
		# AnimationPlayer 一起被销毁 —— 迁移前是「留在树里但不渲染」，
		# 靠手动清空子节点防止空转；现在整棵子树都不在了，那个隐患从根上消失。
		# 业务状态由 modal_closed 统一收口（见 _on_team_mercs_modal_closed）。
		if ModalStack.has(TEAM_MERCS_MODAL_ID):
			ModalStack.pop(TEAM_MERCS_MODAL_ID, ModalStack.REASON_PROGRAMMATIC)
		else:
			_team_mercs_teardown_state()
		return

	if not ModalStack.has(TEAM_MERCS_MODAL_ID):
		var content := _create_team_mercs_content()
		var modal_id := ModalStack.push(content, {
			"id": TEAM_MERCS_MODAL_ID,
			"owner": self,
			"priority": TEAM_MERCS_MODAL_PRIORITY,
			# 全屏点击都由 backdrop 消费，关闭检阅台。
			"dismiss_on_backdrop": true,
			# 迁移前 overlay 之外没有任何变暗，backdrop 再上色就是改视觉。
			"backdrop_color": Color.TRANSPARENT,
		})
		if modal_id.is_empty():
			# 上面已用 has() 挡过重复，走到这里说明 push 真的失败了。
			# content 已由 push 收走，不能再 free；把刚写进成员的引用清掉。
			_team_mercs_open = false
			_team_mercs_teardown_state()
			return
		_team_mercs_overlay = content
		_sync_team_mercs_content_rect()

	_rebuild_team_mercs_stage()
	if _team_mercs_render_timer != null and _team_mercs_render_timer.is_stopped():
		_team_mercs_render_timer.start()

func _team_mercs_entries() -> Array:
	# 自己的佣兵直接读本地状态（永远最新）；队友的走备战期同步。
	# AI/占位座位不会有同步数据，自然空着。
	var my_slot := NetworkService.team_local_slot if NetworkService.team_active else 0
	if my_slot < 0:
		my_slot = 0
	var first := GameConstants.team_first_slot(GameConstants.team_of_slot(my_slot))
	var out: Array = []
	for slot in range(first, first + GameConstants.TEAM_SIDE_SIZE):
		var ids: Array = []
		if slot == my_slot:
			for cell in GameState.mercenary_slots:
				if typeof(cell) == TYPE_DICTIONARY:
					ids.append(str((cell as Dictionary).get("id", "")))
		else:
			ids = NetworkService.team_prep_merc_ids(slot, GameState.round_index)
		for i in ids.size():
			out.append({"slot": slot, "index": i, "id": str(ids[i])})
	return out

func _rebuild_team_mercs_stage() -> void:
	if _team_mercs_stage_root == null:
		return
	var entries := _team_mercs_entries()
	var sig := JSON.stringify([GameState.round_index, entries])
	if sig == _team_mercs_stage_signature:
		return
	_team_mercs_stage_signature = sig
	for child in _team_mercs_stage_root.get_children():
		child.queue_free()
	if _team_mercs_empty_label != null:
		_team_mercs_empty_label.visible = entries.is_empty()
	var defs := {}
	for row in (DataRegistry.get_table("mercenaries").get("mercenaries", []) as Array):
		defs[str((row as Dictionary).get("id", ""))] = row
	# 一个队友一排。entries 已经是从 team_first_slot 起的连续槽位顺序，所以它们
	# 出现的先后就是排序：首槽在第一排（最靠前、离相机最近），依次往后。
	var rows: Array = []
	var row_of_slot := {}
	for entry_value in entries:
		var entry: Dictionary = entry_value
		var slot := int(entry.get("slot", 0))
		if not row_of_slot.has(slot):
			row_of_slot[slot] = rows.size()
			rows.append({"slot": slot, "entries": []})
		(rows[int(row_of_slot[slot])]["entries"] as Array).append(entry)

	_team_mercs_rows.clear()
	var usable_width := TEAM_MERCS_AREA_HALF.x * 2.0
	for row_index in rows.size():
		var row: Dictionary = rows[row_index]
		var row_entries: Array = row["entries"]
		var count := row_entries.size()
		if count <= 0:
			continue
		var row_slot := int(row["slot"])
		# 人少按理想间距，人多就把整排压进可用宽度里，并等比缩小模型。
		var spacing := TEAM_MERCS_SPOT_SPACING
		if count > 1:
			spacing = minf(spacing, usable_width / float(count))
		var shrink := clampf(spacing / TEAM_MERCS_SPOT_SPACING, TEAM_MERCS_MIN_SHRINK, 1.0)
		var row_z := float(TEAM_MERCS_ROW_Z[mini(row_index, TEAM_MERCS_ROW_Z.size() - 1)])
		var first_x := -spacing * float(count - 1) * 0.5
		for i in count:
			var entry: Dictionary = row_entries[i]
			var def_value = defs.get(str(entry.get("id", "")))
			if typeof(def_value) != TYPE_DICTIONARY:
				continue
			var def: Dictionary = def_value
			# 站位只由「这一排的第几个」决定：后买的追加在排尾，先前佣兵的
			# 前后次序不变（整排会跟着重新居中，否则排头永远贴着左边框）。
			var pos := Vector3(first_x + spacing * float(i), 0.0, row_z)
			var cell := {"id": str(entry.get("id", "")), "star": 1, "def": def, "is_mercenary": true}
			var pivot := _make_prep_board_model(cell, def)
			if pivot == null:
				continue
			# 模型已不带 3D 名字/星级浮标，队伍佣兵检阅台本就不需要显示，无需再隐藏。
			pivot.position = pos
			# 全排统一朝向镜头：站位既然排齐了，再随机转角只会看着更乱。
			pivot.rotation_degrees = Vector3(0.0, float(def.get("model_base_yaw", 180.0)), 0.0)
			pivot.scale *= shrink
			_team_mercs_stage_root.add_child(pivot)
			_team_mercs_stage_root.add_child(_make_team_mercs_plate(row_slot, pos, shrink))
		_team_mercs_rows.append({
			"slot": row_slot,
			"count": count,
			# 标签只借这个点的纵向位置，横向固定贴在舞台左边。
			"anchor": Vector3(-usable_width * 0.5, 0.0, row_z),
		})
	_update_team_mercs_row_labels()


# 每排左边那枚「队友名字 + 数量」。重建舞台和宿主矩形变化时都要重算 ——
# 标签是 2D 的，视口一改尺寸，unproject 出来的落点就不一样了。
func _update_team_mercs_row_labels() -> void:
	if _team_mercs_label_layer == null or not is_instance_valid(_team_mercs_label_layer):
		return
	for label_value in _team_mercs_row_labels:
		if label_value != null and is_instance_valid(label_value):
			(label_value as Label).queue_free()
	_team_mercs_row_labels.clear()
	if _team_mercs_camera == null or not is_instance_valid(_team_mercs_camera):
		return
	if _team_mercs_stage_root == null or not is_instance_valid(_team_mercs_stage_root):
		return
	if _team_mercs_viewport == null or not is_instance_valid(_team_mercs_viewport):
		return
	# 视口还没有尺寸时 unproject 全是 0；等下一次 rect 同步再画。
	if _team_mercs_viewport.size.x <= 0 or _team_mercs_viewport.size.y <= 0:
		return
	for row_value in _team_mercs_rows:
		var row: Dictionary = row_value
		var row_slot := int(row.get("slot", 0))
		var anchor: Vector3 = row.get("anchor", Vector3.ZERO)
		var screen := _team_mercs_camera.unproject_position(_team_mercs_stage_root.global_transform * anchor)
		var label := Label.new()
		label.text = "%s %d/%d" % [_team_mercs_row_name(row_slot), int(row.get("count", 0)), GameState.MERCENARY_SLOTS]
		label.add_theme_font_size_override("font_size", TEAM_MERCS_LABEL_FONT_SIZE)
		label.add_theme_color_override("font_color", GameConstants.team_slot_color(row_slot))
		label.add_theme_color_override("font_outline_color", Color(0.0, 0.0, 0.0, 0.75))
		label.add_theme_constant_override("outline_size", 4)
		label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_team_mercs_label_layer.add_child(label)
		var label_size := label.get_combined_minimum_size()
		label.position = Vector2(TEAM_MERCS_LABEL_MARGIN, screen.y - label_size.y * 0.5)
		_team_mercs_row_labels.append(label)


# 这一排是谁。照 PrepSeatCard.describe 的口径：自己读本地名片，队友读座位名片，
# 名片还没到的座位退回「玩家」。
func _team_mercs_row_name(slot: int) -> String:
	var en := LocaleManager.get_locale() == "en"
	var identity := _ready_slot_identity(slot)
	var who := str(identity.get("player_name", "")).strip_edges()
	var code := str(identity.get("friend_code", "")).strip_edges()
	var title := AccountManager.display_name(who, code, false) if not who.is_empty() 		else ("Player" if en else "玩家")
	if slot == int(NetworkService.team_local_slot):
		title += " (me)" if en else "（我）"
	return title


func _make_team_mercs_plate(slot: int, pos: Vector3, shrink: float = 1.0) -> MeshInstance3D:
	var plate := MeshInstance3D.new()
	plate.name = "TeamMercOwnerRing"
	var plate_mesh := PlaneMesh.new()
	plate_mesh.size = Vector2.ONE * TEAM_MERCS_PLATE_RADIUS * 2.0 * shrink
	plate.mesh = plate_mesh
	var plate_material := ShaderMaterial.new()
	plate_material.shader = UNIT_TEAM_RING_SHADER
	var slot_color := GameConstants.team_slot_color(slot)
	plate_material.set_shader_parameter("team_color", Color(slot_color.r, slot_color.g, slot_color.b, 0.55))
	plate.material_override = plate_material
	plate.position = Vector3(pos.x, 0.004, pos.z)
	plate.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return plate
func _refresh_owned_treasure_logos() -> void:
	if _treasure._owned_treasure_box == null:
		return
	# 图标取决于已拥有宝物，悬停说明随语言更新。
	var sig := JSON.stringify([GameState.owned_treasures, LocaleManager.get_locale()])
	if sig == _owned_logos_signature:
		return
	_owned_logos_signature = sig
	for child in _treasure._owned_treasure_box.get_children():
		_treasure._owned_treasure_box.remove_child(child)
		child.queue_free()
	_tray_buttons.clear()
	# Owned treasures.
	for tid in GameState.owned_treasures:
		var tid_str := str(tid)
		var t := TreasureService.treasure_by_id(tid)
		# 第二个参数是**贴图名**（treasure_logos/ 下就是中文文件名），
		# 不能换成显示名；显示名只能喂第四个参数 tooltip。
		_add_owned_treasure_logo(tid_str, str(t.get("name", tid_str)),
			_treasure.show_detail.bind(tid_str), _localized_row_name(t, tid_str))
	# Active linkages (their required treasures are all owned) get their own logo too.
	var links: Array = DataRegistry.get_table("treasures").get("linkages", [])
	for link in links:
		var lid := str(link.get("id", ""))
		if TREASURE_LINKAGE_LOGOS.has(lid) and TreasureService.has_linkage(lid):
			_add_owned_treasure_logo(lid, str(TREASURE_LINKAGE_LOGOS[lid]),
				_show_linkage_detail.bind(lid),
				_localized_row_name(CodexService.link_text(lid), str(TREASURE_LINKAGE_LOGOS[lid])))
	# 凑齐 4 件的套装排在联动后面（与图鉴「联动」分类同序）。
	# 5 件持有上限下，套装最多再伴随 1 条联动，栏位最多 7 格，放得下两行 4 格。
	for category in TreasureService.SET_CATEGORIES:
		if TreasureService.has_set(category):
			var art := str(CodexService.SET_ART_NAME.get(category, ""))
			_add_owned_treasure_logo(TreasureService.set_id(category), art,
				_show_set_detail.bind(category), _localized_row_name(CodexService.set_text(category), art))

# 10.16 bug 文档第 2 条：宝物 / 联动 / 套装行的显示名。
#
# 这三类数据表都带 name_en，但原来三处各自直读 `name`（套装那处还多读一层
# CodexService.set_text），英文界面下冒中文。它们和棋子名是同一种错：
# DataRegistry.canonicalize_unit_display_names() 只同步「改名」，不做本地化；
# 按 locale 取 name_en 的只有 unit_display_name()（= PrepWidgets.localized_name）。
#
# 注意这三张表都不在 DataRegistry 的棋子索引里（canonical_unit_def 查不到），
# 所以 helper 会直接拿传入的 definition 取 name_en —— 正好是我们要的行为。
# 取不到名时回落调用方给的标识，而不是显示一个 "?"。
#
# ★ 这个返回值**只能喂 tooltip / 文本**，绝不能喂 _add_owned_treasure_logo 的
#   第二个参数 —— 那个参数同时当贴图路径用（treasure_logos/ 下是中文文件名），
#   换成英文名会让贴图找不到、只剩缺图兜底的文字（表现就是「图标消失」）。
func _localized_row_name(row: Dictionary, fallback: String) -> String:
	if row.is_empty():
		return fallback
	var name := PrepWidgets.localized_name(row)
	return fallback if (name.is_empty() or name == "?") else name

func _add_owned_treasure_logo(key: String, logo_name: String, detail: Callable, tooltip: String = "") -> void:
	var b := Button.new()
	b.text = ""
	b.tooltip_text = tooltip if not tooltip.is_empty() else logo_name
	b.custom_minimum_size = Vector2(66, 66)
	b.focus_mode = Control.FOCUS_NONE
	PrepWidgets.apply_empty_button_styles(b)
	var logo := TextureRect.new()
	logo.mouse_filter = Control.MOUSE_FILTER_IGNORE
	logo.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	logo.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	logo.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	logo.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var logo_path := "%s/%s.png" % [TREASURE_LOGO_DIRECTORY, logo_name]
	var logo_tex := PrepWidgets.cached_texture(logo_path)
	logo.texture = logo_tex
	b.add_child(logo)
	# 同 TreasureChoicePanel 三选一卡片的规矩：贴图缺失时绝不能让按钮看起来是空的
	# （玩家分不清"没这个联动"和"图丢了"）。之前这里没有兜底，缺图会完全静默——
	# 不报错、不留痕迹，排查只能靠肉眼比对文件名。现在缺图时既留日志、也留文字。
	if logo_tex == null:
		push_warning("PrepUI: treasure/linkage logo texture missing at %s" % logo_path)
		var fallback := Label.new()
		fallback.text = b.tooltip_text
		fallback.mouse_filter = Control.MOUSE_FILTER_IGNORE
		fallback.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		fallback.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		fallback.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		fallback.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		fallback.add_theme_font_size_override("font_size", 14)
		fallback.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.95))
		fallback.add_theme_constant_override("outline_size", 3)
		b.add_child(fallback)
	if detail.is_valid():
		b.pressed.connect(detail)
	_treasure._owned_treasure_box.add_child(b)
	_tray_buttons[key] = b


func _show_set_detail(category: String) -> void:
	var status := _treasure.set_status(category)
	if status.is_empty():
		return
	var entry := CodexService.set_text(category)
	var title := str(entry.get("name_en", "")) if PrepWidgets.is_en() else str(entry.get("name", ""))
	_overlay.show_text("%s\n%s" % [title, status])


# --- 联动 / 套装激活特效 --------------------------------------------------------
#
# 领宝的两条路（单机 _pick_treasure、联机 _on_treasure_granted）在入袋前取一次
# _active_bonus_ids()，_refresh_all() 之后把它交给 _queue_bonus_fx() 求差集。
# 断线重连的补同步不走这两条路，所以重连时不会补播。

func _active_bonus_ids() -> Array[String]:
	var out := TreasureService.active_linkage_ids()
	out.append_array(TreasureService.active_set_ids())
	return out


func _queue_bonus_fx(before: Array[String]) -> void:
	for id in _active_bonus_ids():
		if before.has(id) or _bonus_fx_queue.has(id):
			continue
		_bonus_fx_queue.append(id)
		# 新格子这一帧就会画出来，先藏住，等特效里的图标飞到再显示。
		var slot: Control = _tray_buttons.get(id, null)
		if slot != null:
			slot.modulate.a = 0.0
	if not _bonus_fx_busy:
		_play_next_bonus_fx()


func _play_next_bonus_fx() -> void:
	if _bonus_fx_queue.is_empty() or not is_inside_tree():
		_bonus_fx_busy = false
		return
	_bonus_fx_busy = true
	var id: String = _bonus_fx_queue.pop_front()
	# 旧按钮是 queue_free 的，要等它们真正释放、栅格重新排版，新按钮的位置才是真的。
	await get_tree().process_frame
	await get_tree().process_frame
	if not is_inside_tree():
		return
	var sources: Array = []
	for tid in TreasureService.bonus_sources(id, GameState.owned_treasures):
		var icon: Control = _tray_buttons.get(tid, null)
		if icon != null and is_instance_valid(icon):
			sources.append({
				"rect": _screen_rect(icon),
				"category": str(TreasureService.treasure_by_id(tid).get("category", "")),
			})
	var slot: Control = _tray_buttons.get(id, null)
	var target := Rect2()
	if slot != null and is_instance_valid(slot):
		target = _screen_rect(slot)
	var fx: LinkageFx = LinkageFx.new()
	_bonus_fx_host().add_child(fx)
	fx.landed.connect(func() -> void:
		if is_instance_valid(slot):
			slot.modulate.a = 1.0)
	fx.finished.connect(_play_next_bonus_fx)
	fx.play(sources, _bonus_logo(id), _bonus_title(id), target)


func _bonus_fx_host() -> CanvasLayer:
	if _bonus_fx_layer == null or not is_instance_valid(_bonus_fx_layer):
		_bonus_fx_layer = CanvasLayer.new()
		_bonus_fx_layer.name = "BonusFxLayer"
		_bonus_fx_layer.layer = BONUS_FX_LAYER
		add_child(_bonus_fx_layer)
	return _bonus_fx_layer


# 宝藏栏在画布 0 层、特效在自己的图层：用带画布变换的矩形换到同一个屏幕坐标里。
func _screen_rect(c: Control) -> Rect2:
	var xf := c.get_global_transform_with_canvas()
	return Rect2(xf.origin, c.size * xf.get_scale())


func _bonus_logo(id: String) -> Texture2D:
	var category := TreasureService.set_category_of(id)
	var art := str(TREASURE_LINKAGE_LOGOS.get(id, ""))
	if not category.is_empty():
		art = str(CodexService.SET_ART_NAME.get(category, ""))
	return PrepWidgets.cached_texture("%s/%s.png" % [TREASURE_LOGO_DIRECTORY, art])


func _bonus_title(id: String) -> String:
	var category := TreasureService.set_category_of(id)
	var entry := CodexService.set_text(category) if not category.is_empty() else CodexService.link_text(id)
	var bonus_name := str(entry.get("name_en", "")) if PrepWidgets.is_en() else str(entry.get("name", ""))
	if bonus_name.is_empty():
		bonus_name = str(TREASURE_LINKAGE_LOGOS.get(id, id))
	return tr("ui_set_fx_banner" if not category.is_empty() else "ui_linkage_fx_banner") % bonus_name

func _maybe_show_pvp_warning(kind: String) -> void:
	if kind != "pvp" and kind != "final":
		return
	_show_pvp_warning_overlay()

# PvP / 最终战的开战播报。**没有任何决策**：不确认、不取消、不可点掉，
# 停 2 秒自己淡出。
#
# 输入拦截由 ModalStack 的 backdrop 独占（V3 P0-07 / P1-03，C-11 的 C5）。
# 迁移前这里自己铺了一层全屏 MOUSE_FILTER_STOP，代价是两个真实缺陷：
#   * 2 秒内二次触发会叠出第二层 STOP —— 函数没有任何防叠守卫；
#   * 函数里有 await，宿主在这 2 秒内被释放时，恢复后会在已释放节点上
#     建 tween 并 queue_free。
# 现在两条都由 ModalStack 兜住：同 id 去重挡住前者，owner + 内容自持的
# 计时器挡住后者（计时器随模态摘树而停，协程永远不会在死对象上恢复）。
func _show_pvp_warning_overlay() -> void:
	var tex := PrepWidgets.cached_texture(PVP_WARNING_FRAME_PATH)
	if tex == null:
		return
	var overlay := Control.new()
	overlay.name = "PvPWarningOverlay"
	# content 不再拦输入：全屏 STOP 只能有一块，且必须是 ModalStack 管理的那块，
	# 否则 _reindex() 管不到它，就会变成清点里说的「看不见却仍然 STOP」。
	overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var dim := ColorRect.new()
	dim.color = Color(0.0, 0.0, 0.0, 0.0)
	# ColorRect 的默认 mouse_filter 就是 STOP，必须显式关掉。
	dim.mouse_filter = Control.MOUSE_FILTER_IGNORE
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	overlay.add_child(dim)

	var center := Control.new()
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	center.anchor_left = 0.5
	center.anchor_top = 0.5
	center.anchor_right = 0.5
	center.anchor_bottom = 0.5
	center.offset_left = -600
	center.offset_top = -310
	center.offset_right = 600
	center.offset_bottom = 310
	center.pivot_offset = Vector2(600, 310)
	center.modulate.a = 0.0
	center.scale = Vector2(0.90, 0.90)
	overlay.add_child(center)

	var glow := TextureRect.new()
	glow.mouse_filter = Control.MOUSE_FILTER_IGNORE
	glow.texture = tex
	glow.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	glow.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	glow.modulate = Color(1.0, 1.0, 1.0, 0.18)
	glow.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var glow_mat := CanvasItemMaterial.new()
	glow_mat.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD
	glow.material = glow_mat
	center.add_child(glow)

	var frame := TextureRect.new()
	frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
	frame.texture = tex
	frame.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	frame.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	frame.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	center.add_child(frame)

	var title := Label.new()
	title.mouse_filter = Control.MOUSE_FILTER_IGNORE
	title.text = "let's fight" if LocaleManager.get_locale() == "en" else "开战啦"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	title.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	title.offset_top = 90
	title.offset_bottom = -70
	title.add_theme_font_size_override("font_size", 72)
	var title_base_font: Font = null
	if LocaleManager.get_locale() != "en":
		title_base_font = UIFontFallback.chinese_font()
	title.add_theme_font_override("font", UIFontFallback.bold_font(title_base_font, 1.2))
	title.add_theme_color_override("font_color", Color(0.29, 0.13, 0.06))
	title.add_theme_color_override("font_outline_color", Color(1.0, 0.84, 0.56, 0.95))
	title.add_theme_constant_override("outline_size", 5)
	center.add_child(title)

	# 停留计时器挂在 content 上，**不是** get_tree().create_timer()。
	# 这是「协程绝不会在死对象上恢复」的关键：模态因任何原因被 pop（owner 释放、
	# close_all、程序化关闭）时，ModalStack._teardown() 会同帧 remove_child，
	# content 连同这个 Timer 一起离树、停止计时，timeout 永远不发，
	# 下面的 await 就永远不恢复 —— 而不是恢复之后再去判「我还活着吗」。
	var dwell := Timer.new()
	dwell.name = "PvPWarningDwell"
	dwell.one_shot = true
	dwell.wait_time = PVP_WARNING_DWELL_SEC
	overlay.add_child(dwell)

	# 入栈。同 id 已在栈上（2 秒内重复触发）时返回空串，且 push 已经把 overlay
	# 收掉了 —— 这里绝不能再 queue_free 一次。
	var modal_id := ModalStack.push(overlay, {
		"id": PVP_WARNING_MODAL_ID,
		"owner": self,
		"priority": PVP_WARNING_MODAL_PRIORITY,
		"dismiss_on_backdrop": false,
		# 变暗由下面的 dim 用 tween 做（0 → 0.48），backdrop 只负责挡输入，
		# 不能再叠一层颜色，否则画面比迁移前更暗。
		"backdrop_color": Color.TRANSPARENT,
	})
	if modal_id.is_empty():
		return

	dwell.start()

	# tween 绑到 content：模态被提前 pop 时随之作废，不会在已释放节点上继续跑。
	var tween := create_tween().bind_node(overlay)
	tween.set_parallel(true)
	tween.tween_property(dim, "color:a", 0.48, 0.12)
	tween.tween_property(center, "modulate:a", 1.0, 0.12)
	tween.tween_property(center, "scale", Vector2(1.04, 1.04), 0.12)
	tween.set_parallel(false)
	tween.tween_property(center, "scale", Vector2.ONE, 0.13)

	var glow_tween := create_tween().bind_node(overlay).set_loops()
	glow_tween.tween_property(glow, "modulate:a", 0.58, 0.35)
	glow_tween.tween_property(glow, "modulate:a", 0.22, 0.35)

	await dwell.timeout

	# 走到这里说明计时器真的响了，也就说明 content 还在树上。仍然再判一次：
	# 同一帧内仍可能有别的路径先把它 pop 掉。
	if not is_instance_valid(overlay) or not ModalStack.has(PVP_WARNING_MODAL_ID):
		return
	if glow_tween != null and glow_tween.is_valid():
		glow_tween.kill()

	var out := create_tween().bind_node(overlay)
	out.set_parallel(true)
	out.tween_property(dim, "color:a", 0.0, PVP_WARNING_FADE_SEC)
	out.tween_property(center, "modulate:a", 0.0, PVP_WARNING_FADE_SEC)
	out.tween_property(center, "scale", Vector2(0.96, 0.96), PVP_WARNING_FADE_SEC)
	await out.finished

	# 收尾走 ModalStack.pop，不是 overlay.queue_free() —— content 的所有权在
	# push 时就交给 ModalStack 了，自己 free 会让栈里留一条指向死节点的记录。
	if ModalStack.has(PVP_WARNING_MODAL_ID):
		ModalStack.pop(PVP_WARNING_MODAL_ID, ModalStack.REASON_PROGRAMMATIC)


# --- 商店面板信号的宿主侧处理（D2 步骤 3′b）---------------------------------

# 商店选中了一张卡：棋盘与待命的选中态归宿主管，清掉它们再整屏刷新。
func _on_shop_card_selected(_index: int) -> void:
	_board_hud._selected_board = -1
	_board_hud._selected_bench = -1
	_refresh_all()


# 11.11 商店属性卡：点一下商店卡 = 选中并在商店卷轴上方显示这张属性卡（横版，见 UnitDetailCard）。
# 卡一直留着，直到：买下（双击 / 钱袋 / 拖到棋盘）、取消选中、关店、刷新后那格空了。
# 它只跟着 _shop.selected 走 —— 商店 refresh() 会悄悄把卖掉的选中清成 -1（不发信号），
# 所以每次 _refresh_all 末尾都同步一次。
var _shop_detail_card: PanelContainer
var _shop_detail_key := ""


func _sync_shop_detail_card() -> void:
	var index: int = _shop.selected
	var visible_now: bool = _shop.picker_open and index >= 0 and index < GameState.shop_offers.size() \
		and not (GameState.shop_offers[index] as Dictionary).is_empty() and not bool(GameState.shop_sold[index])
	if not visible_now:
		if _shop_detail_card != null and is_instance_valid(_shop_detail_card):
			_shop_detail_card.hide()
		_shop_detail_key = ""
		return
	var offer: Dictionary = GameState.shop_offers[index]
	var key := "%d/%s/%s" % [index, str(offer.get("id", "")), LocaleManager.get_locale()]
	if _shop_detail_card == null or not is_instance_valid(_shop_detail_card):
		_shop_detail_card = preload("res://ui/components/UnitDetailCard.gd").new()
		_shop_detail_card.name = "ShopUnitDetailCard"
		_shop_detail_card.z_index = 45
		_shop_detail_card.hide()
		add_child(_shop_detail_card)
	if key != _shop_detail_key:
		_shop_detail_key = key
		_shop_detail_card.setup({"def": offer, "star": 1}, true)
	_shop_detail_card.show()
	_place_shop_detail_card.call_deferred()


# 摆在商店卷轴正上方、水平居中对齐商店；卷轴背景比命中框高一圈，再留 34px。
func _place_shop_detail_card() -> void:
	if _shop_detail_card == null or not is_instance_valid(_shop_detail_card) or not _shop_detail_card.visible:
		return
	_shop_detail_card.reset_size()
	var card_size := _shop_detail_card.get_combined_minimum_size()
	_shop_detail_card.size = card_size
	var view := get_viewport_rect().size
	var bottom := view.y - 250.0
	var center_x := view.x * 0.5
	if _shop.panel != null and is_instance_valid(_shop.panel):
		var shop_rect: Rect2 = _shop.panel.get_global_rect()
		bottom = shop_rect.position.y - 34.0
		center_x = shop_rect.get_center().x
	_shop_detail_card.global_position = Vector2(
		clampf(center_x - card_size.x * 0.5, 8.0, maxf(8.0, view.x - card_size.x - 8.0)),
		maxf(4.0, bottom - card_size.y))


# 商店请求买入：找空位、扣钱、合成都在宿主这边（它们要动棋盘与联机同步）。
#
# 10.05 反馈（原话）：「待命区满时商店棋子显示黑屏 + 待命区已满，但其实还有能升级的
# 棋子，得先腾位子甚至卖掉自己要留的棋子」。改成：待命区满时不再一票否决，按下面的
# 顺序自动分流 ——
#   ① 棋盘上有能合成的同名同星棋子 → 直接升星（最优先，别让玩家为了腾位子卖棋子）；
#   ② 棋盘还有空位（且没到上阵上限）→ 随机放一格；
#   ③ 待命区内部有能合成的 → 就地升星（合成本身会腾出空位）；
#   ④ 都不行 → 「棋子已满，无法购买」。
# 从商店**拖**到棋盘的路径（_drop_on_board → _buy_or_merge_shop_to_board）本来就走得通，
# 这一处只管「点购买」。
func _on_shop_buy_requested(index: int) -> void:
	var empty_bench := PrepRules.first_empty_bench_slot()
	if empty_bench >= 0:
		_buy_or_merge_shop_to_bench(index, empty_bench)
		return
	if index < 0 or index >= GameState.shop_offers.size():
		return
	var offer: Dictionary = GameState.shop_offers[index]
	if offer.is_empty() or bool(GameState.shop_sold[index]):
		return
	# ① 棋盘升星。
	var board_merge := PrepRules.first_merge_target(GameState.board_slots, offer)
	if board_merge >= 0:
		_buy_or_merge_shop_to_board(index, board_merge)
		return
	# ② 棋盘空位。上阵上限与「同名唯一」两条都要先判掉，否则 _buy_or_merge_shop_to_board
	#    会在里面弹别的提示后直接 return —— 这里挑的就是「真能放」的格子。
	#    教学跳过这一条：教学是脚本化流程（先「买齐」再单独一步「上阵」），自动往棋盘上放
	#    会替玩家跳过那一步。但①③的升星照常（10.19 反馈：能升星却提示待命区已满）。
	var unique_blocked := bool(offer.get("unique_on_board", false)) \
		and PrepRules.has_unique_board_unit(str(offer.get("id", "")), PrepRules.board_limit_for_def(offer))
	if not GameState.tutorial_mode and GameState.normal_unit_count() < GameState.normal_unit_cap() and not unique_blocked:
		var placeable := PrepRules.empty_slot_indices(GameState.board_slots)
		if placeable.size() > 0:
			_buy_or_merge_shop_to_board(index, placeable[_board_pick_rng().randi_range(0, placeable.size() - 1)])
			return
	# ③ 待命区内部升星（待命区满时棋盘也可能满，但同名同星的凑齐了就还能合）。
	var bench_merge := PrepRules.first_merge_target(GameState.bench_slots, offer)
	if bench_merge >= 0:
		_buy_or_merge_shop_to_bench(index, bench_merge)
		return
	# ④ 真放不下。
	show_message(tr("ui_bench_full") if GameState.tutorial_mode else tr("ui_pieces_full"))


# 「随机放到棋盘可放置处」用的 RNG。**刻意不复用 RngService** ——
# 那是战斗回放确定性用的流，备战界面挑一个空格子不该去搅它。
var _board_pick_rng_holder: RandomNumberGenerator


func _board_pick_rng() -> RandomNumberGenerator:
	if _board_pick_rng_holder == null:
		_board_pick_rng_holder = RandomNumberGenerator.new()
		_board_pick_rng_holder.randomize()
	return _board_pick_rng_holder


# 商店开合：关掉别的弹窗，并调整待命格的输入 ——
# 商店开着时待命格被商店盖住，不禁用的话它们会抢走商店区域的点击。
func _on_shop_picker_toggled(is_open: bool) -> void:
	# 教学第 15 步的「关闭商店」子阶段靠这个真实开合事件推进（V2 P1-07），
	# 不靠延时、不靠轮询面板可见性。与 record_shop_purchase() 同一种接线方式。
	if GameState.tutorial_mode:
		TutorialMode.record_shop_toggled(is_open)
	if is_open:
		_close_merc_picker()
		_close_team_mercs_picker()
	if is_instance_valid(_chat_record_page):
		_chat_record_page.visible = not is_open
	var bench_filter := Control.MOUSE_FILTER_IGNORE if is_open else Control.MOUSE_FILTER_STOP
	for btn in _board_hud.bench_buttons:
		if btn != null:
			btn.mouse_filter = bench_filter
	if GameState.tutorial_mode and not is_open:
		# 关店事件会把 BUY_3 推进到 PLACE_3。card_selected 的刷新发生在
		# 此事件之前，当时待命棋子的 drag_payload 仍因 BUY_3 被清空。
		# 按推进后的步骤重建拖拽数据，否则提示已经让玩家上阵却仍无法起拖。
		_board_hud.refresh_bench()
	# 9.13 #6：语音按钮（宽 150、右对齐到 -292）的左半截正好压在商店弹窗
	# （底部中央 896×230）的右下角里。商店面板本身是 Container（PASS）且背景层
	# 一律 IGNORE，挡不住下层控件 —— 于是玩家在商店右端操作会穿透到语音按钮上，
	# 弹出「这个版本没有语音功能」。和待命格同一套处理：商店开着就整块不吃输入。
	# 语音 v1.1（2026-09-14）起这一块是「语音」「队友」两个按钮（VoiceControls，合起来仍是 150 宽），两个一起挡。
	# 这一行原本写的是 v1 的 _voice_button：与 v1.1 合并时 git 没报冲突，但那个变量已经没有了，PrepUI 会解析失败。
	#
	# 10.06 反馈第 3 条：刷新键已挪到右侧竖列正下方，右下角一下只剩通讯簇与它挤在一起。
	# 于是商店开时**整簇收起**（原来只是禁输入、仍占着位置看着拥挤），关店再放回来。
	_set_comms_ui_hidden(is_open)
	_set_overlay_blocked(_chat_button, is_open)


# 商店打开时禁用被它盖住的按钮；关闭时**下一帧**再恢复。
#
# 为什么要延迟：如果是「点商店外面关店」的那一下点击，PrepScreen._input 会在
# 这里就把商店关掉；若当场恢复 STOP，同一次点击紧接着的 GUI 命中测试就又能打到
# 语音按钮上 —— 正是要修的那个现象。set_deferred 让它错过这一次事件，同时不影响
# 棋盘那侧「一点即选中」的穿透（棋盘不是被禁用的控件）。
func _set_overlay_blocked(btn: Control, blocked: bool) -> void:
	if btn == null or not is_instance_valid(btn):
		return
	btn.visible = not blocked
	if blocked:
		btn.mouse_filter = Control.MOUSE_FILTER_IGNORE
	else:
		btn.set_deferred("mouse_filter", Control.MOUSE_FILTER_STOP)


# 商店开时整块隐藏**通讯簇**（10.06 反馈第 3 条）。
#
# ⚠ 10.06 真机复测反馈「开商店而语音 UI 没消失」的根因就在这里：
# 第一版只藏了语音三键，可是这四个键（语音 / 队友 / 所有人 / 聊天）**外面还有一层
# `_comms_dock`** —— 308×88 的深色圆角底板（z=19），它比最左的语音键还宽一圈，一直垫在
# 整簇后面。只藏三键的话，那块板子连同聊天按钮原样留在右下角，玩家看到的就是
# 「右下角那一堆根本没动」。所以要连底板与聊天按钮一起收。
#
# 隐藏的控件本就收不到输入，所以不必再单独禁 mouse_filter；恢复放在**下一帧**
# （与 _set_overlay_blocked 同源的理由）——「点商店外面关店」的那一次点击不会当场打回这些键上，
# 而且要恢复到**进来时各自的可见性**，不是硬写 true（底板/聊天键在某些模式下本来就不显示）。
var _comms_hidden_visible: Dictionary = {}


func _set_comms_ui_hidden(hidden: bool) -> void:
	var members: Array = [_comms_dock, _chat_button]
	if _voice_controls != null:
		members.append(_voice_controls.voice_button)
		members.append(_voice_controls.audience_button)
		members.append(_voice_controls.members_button)
	if hidden:
		_comms_hidden_visible.clear()
		for node in members:
			if node == null or not is_instance_valid(node):
				continue
			_comms_hidden_visible[node] = (node as Control).visible
			(node as Control).visible = false
		return
	for node in members:
		if node == null or not is_instance_valid(node):
			continue
		var was := bool(_comms_hidden_visible.get(node, true))
		(node as Control).set_deferred("visible", was)
	_comms_hidden_visible.clear()



# 棋盘面板要求刷新 3D 层 / 可读性层。这三样都在 PrepBoardModels 那一层，
# 面板不该直接伸手 —— 它只说「哪块脏了」。
func _on_board_visuals_dirty(what: String) -> void:
	match what:
		"board":       _refresh_prep_board_models()
		"standby":     _refresh_prep_standby_models()
		"readability": _sync_prep_board_readability_state()
