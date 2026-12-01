extends RefCounted

# 通行证任务的完成提示（docs/赛季通行证设计.md 第十节）。
#
# 打完对局回到主菜单时，MainMenu 调 POST /v1/me/season-pass/tasks/news，拿到上次以后新做完的任务，
# 弹一条 toast。服务器取一次就标成看过，所以同一个任务只弹一次（换手机也一样）。
#
# 单独一个小文件：主菜单不用为了一句话去 preload 整个通行证页（它连着宠物、棋盘皮肤一大串）。


# 一个任务说名字，几个一起完成说个数。done = [{"text_zh", "text_en", "xp"}]。
static func text(done: Array, xp: int, english: bool) -> String:
	var texts: Array[String] = []
	for raw in done:
		if raw is Dictionary:
			texts.append(str((raw as Dictionary).get("text_en" if english else "text_zh", "")))
	if texts.is_empty():
		return ""
	if texts.size() == 1:
		return ("Task done: %s · Pass +%d XP" if english else "任务完成：%s · 通行证 +%d 经验") % [texts[0], xp]
	return ("%d tasks done · Pass +%d XP" if english else "完成 %d 个任务 · 通行证 +%d 经验") % [texts.size(), xp]
