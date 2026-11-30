extends Control
const Popover := preload("res://ui/components/LobbyPopover.gd")
const Spectators := preload("res://ui/components/SpectatorListPanel.gd")
var count := 0
var failures := 0
func _ready() -> void:
	call_deferred("_run")
func check_text(control: Control, text: String) -> void:
	count += 1
	var font := control.get_theme_font("font")
	var fs := control.get_theme_font_size("font_size")
	var width := control.size.x
	if control is Button:
		var style := control.get_theme_stylebox("disabled" if control.disabled else "normal")
		width -= style.get_content_margin(SIDE_LEFT) + style.get_content_margin(SIDE_RIGHT)
	var needed := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
	if needed > width + 0.5:
		failures += 1
		print("CLIPPED ", control.name, " ", text, " required=", needed, " available=", width)
func _run() -> void:
	var saved_locale := TranslationServer.get_locale()
	for language in ["zh_CN", "en"]:
		TranslationServer.set_locale(language)
		for k in [0.4, 0.55, 0.75, 1.0, 1.25]:
			var labels := ["查看资料", "邀请", "私聊", "已邀请", "发送中…", "对局中", "离线"] if language == "zh_CN" else ["Profile", "Invite", "Chat", "Invited", "Sending…", "In match", "Offline"]
			for text in labels:
				var b := Popover._card_button(text, Vector2(roundf(112*k), maxf(44,58*k)), maxi(13,roundi(18*k)), false)
				add_child(b)
				b.size = b.get_combined_minimum_size()
				await get_tree().process_frame
				check_text(b, text)
				Popover.set_card_invite(b, "已发送邀请" if language == "zh_CN" else "Invitation sent", false)
				await get_tree().process_frame
				check_text(b, b.text)
				b.queue_free()
			var panel := Spectators.new()
			add_child(panel)
			panel.size = Vector2(330,480)*k
			panel.update([], true, 10, true)
			await get_tree().process_frame
			for node in [panel.get("_title"),panel.get("_toggle"),panel.get("_empty")]:
				check_text(node, node.text)
			panel.update([], false, 10, true)
			await get_tree().process_frame
			for node in [panel.get("_title"),panel.get("_toggle"),panel.get("_empty")]:
				check_text(node, node.text)
			panel.queue_free()
	for language in ["zh_CN", "en"]:
		TranslationServer.set_locale(language)
		for k in [0.4,0.55,0.75,1.0,1.25]:
			var invite := Popover.open_friend_card(self,"text_fit_popup",Rect2(1200,200,250,54),k,
				{"friend_code":"ABCDEFGH","player_name":"Friend"},"离线" if language == "zh_CN" else "Offline",Color.WHITE,
				{"text":"邀请" if language == "zh_CN" else "Invite","enabled":true},{})
			await get_tree().process_frame
			await get_tree().process_frame
			var row := invite.get_parent() as HBoxContainer
			for child in row.get_children():
				if child is Button:
					check_text(child,child.text)
			Popover.set_card_invite(invite,"已发送邀请" if language == "zh_CN" else "Invitation sent",false)
			await get_tree().process_frame
			await get_tree().process_frame
			check_text(invite,invite.text)
			var card := row.get_parent() as Control
			count += 1
			var rect := card.get_global_rect()
			var view := get_viewport_rect()
			if rect.position.x < 0 or rect.end.x > view.end.x + 0.5:
				failures += 1
				print("CARD_OUTSIDE ", language," ",k," ",rect)
			count += 1
			for i in range(1,row.get_child_count()):
				var previous := row.get_child(i-1) as Control
				var current := row.get_child(i) as Control
				if previous.get_global_rect().end.x > current.get_global_rect().position.x + 0.5:
					failures += 1
					print("OVERLAP ", language," ",k)
			ModalStack.pop("text_fit_popup")
			await get_tree().process_frame
	TranslationServer.set_locale(saved_locale)
	print("CHECK_RESULT name=lobby_text_fit status=%s checked=%d failures=%d allowed=0 stale=0" % ["PASS" if failures == 0 else "FAIL", count, failures])
	get_tree().quit(0 if failures == 0 else 1)