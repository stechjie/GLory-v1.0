extends Node

# 设置页「在线显示」开关出图（2026-11-29）。门禁 tools/online_status_setting_check 验的是
# 行为；放得下、挤不挤、说明文字会不会折得难看，只有出图才看得见。
#
# ⚠️ 必须不带 --headless（headless 抓出来是空图）：
#   Godot_v4.7-stable_win64_console.exe --path . res://tools/online_status_ui_capture.tscn
# 输出：reports/online_status/<名字>.png
#
# 不登录、不联网：开关的值直接注入（相当于服务器回了 200），只看画面。

const OUT_DIR := "res://reports/online_status"
const SettingsScene := preload("res://scenes/menu/SettingsScreen.tscn")
const SETTLE_FRAMES := 30

# [文件名, 窗口, 语言, 注入的开关状态（空 = 不注入，即没登录时的样子）, 出错键]
const SHOTS: Array = [
	["zh_1600x720_on", Vector2i(1600, 720), "zh", {"presence_visibility": "friends", "room_visibility": "friends"}, ""],
	["zh_1600x720_off", Vector2i(1600, 720), "zh", {"presence_visibility": "nobody", "room_visibility": "friends"}, ""],
	["zh_1600x720_save_failed", Vector2i(1600, 720), "zh", {"presence_visibility": "nobody", "room_visibility": "friends"}, "settings_online_status_save_failed"],
	["zh_1280x720_signed_out", Vector2i(1280, 720), "zh", {}, ""],
	["en_1280x720_on", Vector2i(1280, 720), "en", {"presence_visibility": "friends", "room_visibility": "friends"}, ""],
]


func _ready() -> void:
	if DisplayServer.get_name() == "headless":
		push_error("online_status_ui_capture 需要真实渲染后端，请去掉 --headless")
		get_tree().quit(2)
		return
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT_DIR))
	var saved_locale := LocaleManager.get_locale()
	for shot in SHOTS:
		await _capture(shot as Array)
	LocaleManager.set_locale(saved_locale)
	get_tree().quit(0)


func _capture(shot: Array) -> void:
	get_window().size = shot[1] as Vector2i
	LocaleManager.set_locale(str(shot[2]))
	var page := SettingsScene.instantiate() as Control
	add_child(page)
	page.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	for i in 4:
		await get_tree().process_frame
	var state: Dictionary = shot[3]
	if not state.is_empty():
		page.set("_online_state", state.duplicate())
		page.set("_online_error", str(shot[4]))
		page.call("_refresh_online_button")
	for i in SETTLE_FRAMES:
		await get_tree().process_frame
	await RenderingServer.frame_post_draw
	var file := "%s/%s.png" % [OUT_DIR, str(shot[0])]
	get_viewport().get_texture().get_image().save_png(file)
	print("ONLINE_STATUS_CAPTURE %s" % ProjectSettings.globalize_path(file))
	page.queue_free()
	for i in 3:
		await get_tree().process_frame
