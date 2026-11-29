extends Node
## Keymap gate: rebind / save / reload / conflict swap / reset / menu capture, using a temp cfg so the
## real user://settings.cfg is never written. Prints KEYMAP PASS / KEYMAP FAIL (n).
## Windowed run also saves logs/keymap_controls.png and logs/keymap_controls_2.png (Controls tab).

const TMP: String = "user://keymap_test.cfg"

var fails: int = 0
var pm: PauseMenu


func _check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1


func _has_key(action: String, key: int) -> bool:
	for ev: InputEvent in InputMap.action_get_events(action):
		if ev is InputEventKey and (ev as InputEventKey).physical_keycode == key:
			return true
	return false


func _press(key: int) -> void:
	for down: bool in [true, false]:
		var ev := InputEventKey.new()
		ev.physical_keycode = key as Key
		ev.keycode = key as Key
		ev.pressed = down
		get_viewport().push_input(ev)


func _unique() -> bool:
	var seen: Array = []
	for a: String in Settings.key_binds:
		for k: int in Settings.key_binds[a]:
			if seen.has(k):
				return false
			seen.append(k)
	return true


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	var real_path: String = Settings.config_path
	Settings.config_path = TMP
	var legacy := ConfigFile.new()
	legacy.set_value("controls", "steer_sensitivity", 1.2)
	legacy.set_value("controls", "key_drs", ["junk", -3])
	legacy.save(TMP)
	Settings.load_settings()
	_check(Settings.key_binds["throttle"] == [KEY_W, KEY_UP] and Settings.key_binds["drs"] == [KEY_SHIFT], "old cfg without / with bad key_ entries -> defaults")

	Settings.bind_key("handbrake", 0, KEY_J)
	Settings.save_settings()
	Settings.reset_keys()
	_check(_has_key("handbrake", KEY_SPACE) and not _has_key("handbrake", KEY_J), "reset all -> handbrake back on Space")
	Settings.load_settings()
	_check(_has_key("handbrake", KEY_J) and not _has_key("handbrake", KEY_SPACE), "saved + reloaded: InputMap handbrake = J")
	_check(Settings.key_binds["throttle"] == [KEY_W, KEY_UP], "reload keeps other actions")

	var msg: String = Settings.bind_key("brake", 0, KEY_W)
	_check(Settings.key_binds["brake"] == [KEY_W, KEY_DOWN] and Settings.key_binds["throttle"] == [KEY_S, KEY_UP], "conflict swaps W/S (%s)" % msg)
	_check(_has_key("throttle", KEY_S) and not _has_key("throttle", KEY_W) and _has_key("brake", KEY_W), "swap reflected in InputMap")
	msg = Settings.bind_key("drs", 1, KEY_ESCAPE)
	_check(Settings.key_binds["pause"] == [KEY_ESCAPE] and Settings.key_binds["drs"] == [KEY_SHIFT], "pause key can't be stolen (%s)" % msg)
	_check(not Settings.clear_key("pause", 0), "pause primary can't be cleared")
	Settings.reset_keys("throttle")
	_check(Settings.key_binds["throttle"] == [KEY_W, KEY_UP] and Settings.key_binds["brake"][0] == KEY_S, "row reset swaps W back")
	_check(_unique(), "no key bound twice")

	pm = (load("res://ui/pause_menu.tscn") as PackedScene).instantiate() as PauseMenu
	add_child(pm)
	pm.open_menu()
	pm._start_capture("drs", 1)
	_press(KEY_K)
	_check(Settings.key_binds["drs"] == [KEY_SHIFT, KEY_K] and _has_key("drs", KEY_K), "menu capture binds K as DRS 2nd key")
	_check((pm._bind_btns["drs"][1] as Button).text == "K" and pm._keys_info.text.contains("Shift / K DRS"), "button + key summary updated")
	pm._start_capture("drs", 1)
	_press(KEY_BACKSPACE)
	_check(Settings.key_binds["drs"] == [KEY_SHIFT], "Backspace clears 2nd key")
	pm._start_capture("pause", 0)
	_press(KEY_DELETE)
	_check(Settings.key_binds["pause"] == [KEY_ESCAPE], "Delete can't clear Pause")
	pm._start_capture("drs", 0)
	_press(KEY_ESCAPE)
	_check(pm.visible and Settings.key_binds["drs"] == [KEY_SHIFT], "Esc cancels capture without closing menu")
	_press(KEY_ESCAPE)
	_check(not pm.visible, "Esc closes menu when not capturing")
	pm._start_capture("drs", 0)
	pm._reset_binds("")
	var all_def: bool = true
	for a: String in Settings.BIND_LABELS:
		all_def = all_def and Settings.key_binds[a] == Settings.KEYS[a] and pm._capture.is_empty()
	_check(all_def, "Reset all -> every action at defaults")
	Settings.save_settings()
	var back := ConfigFile.new()
	back.load(TMP)
	_check(back.get_value("controls", "key_throttle") == [KEY_W, KEY_UP] and back.get_value("controls", "steer_sensitivity") == 1.2, "cfg [controls] holds key_* next to sliders")

	Settings.config_path = real_path
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP))
	if DisplayServer.get_name() != "headless":
		await _shots()
	print("KEYMAP %s" % ("PASS" if fails == 0 else "FAIL (%d)" % fails))
	get_tree().quit(1 if fails > 0 else 0)


func _shots() -> void:
	pm.open_menu()
	pm._tabs.current_tab = 3
	for i: int in 10:
		await get_tree().process_frame
	pm._bind_btns["throttle"][0].grab_focus()
	pm._start_capture("drs", 1)
	for i: int in 10:
		await get_tree().process_frame
	get_viewport().get_texture().get_image().save_png("res://logs/keymap_controls.png")
	var sc := pm._tabs.get_current_tab_control() as ScrollContainer
	sc.scroll_vertical = 100000
	for i: int in 10:
		await get_tree().process_frame
	get_viewport().get_texture().get_image().save_png("res://logs/keymap_controls_2.png")
	pm._capture = []
	pm.close_menu()
