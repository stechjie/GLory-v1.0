extends RefCounted

# 「谁的头像现在正顶着哪个表情」（2026-11-30，docs/聊天系统设计.md「表情」一节）。
#
# 用户口径：发表情 = **直接顶替自己的头像框那块地方**，短暂显示表情，几秒后换回头像。
#
# 🔴 为什么状态单独放这里，而不是界面收到时把头像节点藏起来、开个计时器再放回来：
# 大厅每次同步房间状态都会重画席位（Team3v3Lobby._refresh → _apply_slot_frame 重新摆框），
# 摆放界面每回合整页重建。藏节点的做法会被重画冲掉（表情刚出来就没了），
# 或者计时器到点后放回一个旧头像（这期间那人换了框）。
# 现在界面只管「每次重画时照这份状态画」，状态自己按时间过期 —— 重画多少次都对。
#
# 键是座位号：表情只显示 3 秒，这期间换座位的概率可以忽略；真换了，最坏是表情在旧座位上多停一会儿。
# 只存内存，挂在 NetworkService 上（活得比界面久），离开房间时清空。

signal changed

# slot -> {"id": int, "until_msec": int}
var _shown: Dictionary = {}


func show_sticker(slot: int, sticker_id: int, seconds: float) -> void:
	if slot < 0 or sticker_id <= 0:
		return
	# 同一个人连发：换成新的、重新计时（不排队 —— 排队等于把刷屏延长成幻灯片）。
	_shown[slot] = {"id": sticker_id, "until_msec": Time.get_ticks_msec() + int(seconds * 1000.0)}
	changed.emit()


# 这个座位此刻顶着的表情 id；没有 / 已过期返回 0。过期的顺手清掉。
func active(slot: int) -> int:
	var entry: Dictionary = _shown.get(slot, {})
	if entry.is_empty():
		return 0
	if Time.get_ticks_msec() >= int(entry.get("until_msec", 0)):
		_shown.erase(slot)
		return 0
	return int(entry.get("id", 0))


func clear() -> void:
	if _shown.is_empty():
		return
	_shown.clear()
	changed.emit()
