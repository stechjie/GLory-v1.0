extends RefCounted

# Explicit bindings: player names and chat messages are never translation keys.
static func bind(control: Control, zh: String, en: String) -> Control:
	control.set_meta("room_locale_pair", [zh, en])
	control.set("text", en if TranslationServer.get_locale().begins_with("en") else zh)
	if control.has_meta("room_locale_callback"):
		return control
	var refresh := func(_locale: String) -> void:
		var pair: Array = control.get_meta("room_locale_pair")
		control.set("text", pair[1] if TranslationServer.get_locale().begins_with("en") else pair[0])
	control.set_meta("room_locale_pair", [zh, en])
	refresh.call(TranslationServer.get_locale())
	control.set_meta("room_locale_callback", refresh)
	LocaleManager.locale_changed.connect(refresh)
	control.tree_exiting.connect(func() -> void:
		if LocaleManager.locale_changed.is_connected(refresh):
			LocaleManager.locale_changed.disconnect(refresh), CONNECT_ONE_SHOT)
	return control
