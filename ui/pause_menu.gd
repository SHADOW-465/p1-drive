class_name PauseMenu
extends Control
## Pause + Settings over the live, blurred game: a left-aligned console-style menu (Home) and settings pages switched
## from a top tab strip (Q / E, LB / RB). The focused setting is explained in the side panel. Presets apply live,
## Apply & Save persists them.

signal respawn_requested
signal quit_requested
signal car_selected(id: String)
signal time_set_requested(hour: float)

const GAME_NAME: String = "REDLINE ATLAS"
const ACCENT: Color = Color(1.0, 0.42, 0.10)
const INK: Color = Color(0.035, 0.04, 0.05)  # text on a white highlight
const TEXT: Color = Color(0.95, 0.96, 0.98)
const TEXT_DIM: Color = Color(0.66, 0.69, 0.74)
const CASH_COL: Color = Color(0.45, 0.92, 0.55)
const F_HEAD: Font = preload("res://assets/fonts/BarlowSemiCondensed-Bold.ttf")
const F_SEMI: Font = preload("res://assets/fonts/BarlowSemiCondensed-SemiBold.ttf")
const F_BODY: Font = preload("res://assets/fonts/Barlow-SemiBold.ttf")
const TAB_NAMES: PackedStringArray = ["MAP", "GRAPHICS", "DISPLAY", "AUDIO", "CONTROLS", "GAMEPLAY"]

var _snap: Dictionary = {}
var _syncing: bool = false
var _tabs: TabContainer
var _tab_btns: Array[Button] = []
var _status_lbl: Label
var _resume_btn: Button
var _preset_opt: OptionButton
var _car_ids: PackedStringArray
var _ctrls: Dictionary = {}
var _respawn_btn: Button
var _bind_btns: Dictionary = {}  # action -> [primary Button, secondary Button]
var _capture: Array = []  # [action, slot] while waiting for a key
var _keys_info: Label
var _rows: Array[PanelContainer] = []
var _row_sb: StyleBoxFlat
var _row_sb_on: StyleBoxFlat
var _info_panel: PanelContainer
var _info_title: Label
var _info_body: Label
var _session: Dictionary = {}  # field -> value Label on the Home card
var _apply_btns: Array[Button] = []
var map: FullMap  ## the Map tab's live world map (main sets its car)


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	visible = false
	get_window().title = GAME_NAME.capitalize()
	_build_ui()


## Key capture for rebinding runs before GUI focus navigation and the pause/ui_cancel handling below.
func _input(event: InputEvent) -> void:
	if _capture.is_empty() or not visible:
		return
	if event is InputEventKey:
		get_viewport().set_input_as_handled()
		var ke := event as InputEventKey
		if not ke.pressed or ke.echo:
			return
		var key: int = ke.physical_keycode if ke.physical_keycode != KEY_NONE else ke.keycode
		var action: String = _capture[0]
		var slot: int = _capture[1]
		_capture = []
		if key == KEY_ESCAPE:
			_refresh_binds("Rebind cancelled")
		elif key == KEY_BACKSPACE or key == KEY_DELETE:
			_refresh_binds("Cleared (unsaved)" if Settings.clear_key(action, slot) else "Primary key can't be cleared")
		else:
			var msg: String = Settings.bind_key(action, slot, key)
			_refresh_binds("%s: %s  %s(unsaved)" % [Settings.BIND_LABELS[action], Settings.key_hint(action), msg + "  " if msg != "" else ""])
	elif (event is InputEventMouseButton or event is InputEventJoypadButton) and event.is_pressed():
		get_viewport().set_input_as_handled()
		_capture = []
		_refresh_binds("Rebind cancelled")


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("pause"):
		var fm := get_parent().get_node_or_null("FullMap") as FullMap
		if fm != null and fm.visible and not visible:
			return
		if visible and _tabs.current_tab != 0:
			_tabs.current_tab = 0
		elif visible:
			close_menu()
		else:
			open_menu()
		get_viewport().set_input_as_handled()
	elif visible and event.is_action_pressed("ui_cancel"):
		if _tabs.current_tab != 0:
			_tabs.current_tab = 0
		else:
			close_menu()
		get_viewport().set_input_as_handled()
	elif visible and event is InputEventJoypadButton and event.pressed:
		var jb := event as InputEventJoypadButton
		if jb.button_index == JOY_BUTTON_LEFT_SHOULDER:
			_cycle_tab(-1)
			get_viewport().set_input_as_handled()
		elif jb.button_index == JOY_BUTTON_RIGHT_SHOULDER:
			_cycle_tab(1)
			get_viewport().set_input_as_handled()
	elif visible and event is InputEventKey and event.pressed and not event.is_echo():
		var kc: int = (event as InputEventKey).physical_keycode
		if kc == KEY_Q or kc == KEY_E:
			_cycle_tab(-1 if kc == KEY_Q else 1)
			get_viewport().set_input_as_handled()


func _cycle_tab(dir: int) -> void:
	if _tabs == null or _tabs.get_tab_count() == 0:
		return
	var n: int = _tabs.get_tab_count()
	_tabs.current_tab = (_tabs.current_tab + dir + n) % n


func open_menu() -> void:
	_snap = Settings.snapshot()
	_sync_from_settings()
	_status_lbl.text = "Live preview"
	_refresh_session()
	visible = true
	get_tree().paused = true
	_tabs.current_tab = 0
	_on_tab_changed(0)
	map.open_embedded()


func close_menu() -> void:
	visible = false
	get_tree().paused = false


func _apply_and_save() -> void:
	Settings.save_settings()
	_snap = Settings.snapshot()
	_status_lbl.text = "Saved"


func _revert() -> void:
	Settings.restore(_snap)
	Settings.apply_all()
	_sync_from_settings()
	_status_lbl.text = "Changes reverted"


func _on_preset_selected(idx: int) -> void:
	if _syncing:
		return
	Settings.apply_preset(Settings.PRESET_NAMES[idx])
	Settings.apply_all()
	_sync_from_settings()
	_status_lbl.text = "Preset: %s (unsaved)" % Settings.preset.capitalize()


func _set_setting(key: String, val: Variant) -> void:
	if _syncing:
		return
	Settings.set(key, val)
	Settings.apply_all()
	_status_lbl.text = "Modified (unsaved)"


## Cars the Car dropdown offers: all of them in Free Play, else only the owned ones.
func _fill_cars(opt: OptionButton) -> void:
	_car_ids = PackedStringArray()
	opt.clear()
	for cid: String in CarRegistry.available_ids():
		if Settings.free_play or Wallet.owns(cid):
			_car_ids.append(cid)
			opt.add_item(str(CarRegistry.get_def(cid)["name"]))


func _sync_from_settings() -> void:
	_syncing = true
	if _ctrls.has("car_id"):
		_fill_cars(_ctrls["car_id"] as OptionButton)
	var pidx: int = Settings.PRESET_NAMES.find(Settings.preset)
	if _preset_opt != null and pidx >= 0:
		_preset_opt.selected = pidx
	for k: String in _ctrls:
		var ctrl: Control = _ctrls[k]
		var v: Variant = Settings.get(k)
		if ctrl is HSlider:
			(ctrl as HSlider).value = float(v)
			var val_lbl: Label = ctrl.get_meta("val_lbl", null) as Label
			if val_lbl != null:
				val_lbl.text = str(ctrl.get_meta("fmt", "%.2f")) % (float(v) * float(ctrl.get_meta("shown", 1.0)))
		elif ctrl is OptionButton:
			if k == "car_id":
				(ctrl as OptionButton).selected = maxi(_car_ids.find(str(v)), 0)
			elif k == "map_id":
				(ctrl as OptionButton).selected = maxi(MAP_IDS.find(str(v)), 0)
			elif k == "autopilot_max_kmh":
				(ctrl as OptionButton).selected = clampi(roundi((float(v) - 30.0) / 10.0), 0, 37)
			elif k == "weather_mode":
				(ctrl as OptionButton).selected = maxi(WEATHER_IDS.find(str(v)), 0)
			elif k == "drive_mode":
				var di: int = DRIVE_MODE_IDS.find(str(v))
				(ctrl as OptionButton).selected = di if di >= 0 else 0
			elif k == "traffic_density" or k == "pedestrian_density":
				var ti: int = TRAFFIC_IDS.find(str(v))
				(ctrl as OptionButton).selected = ti if ti >= 0 else 1
			else:
				(ctrl as OptionButton).selected = int(v)
		elif ctrl is Button and (ctrl as Button).toggle_mode:
			(ctrl as Button).button_pressed = bool(v)
			(ctrl as Button).text = "ON" if bool(v) else "OFF"
	_syncing = false
	_capture = []
	_refresh_binds()


# ---------------------------------------------------------------- layout

func _build_ui() -> void:
	theme = _make_theme()
	var blur := ColorRect.new()
	blur.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	var mat := ShaderMaterial.new()
	mat.shader = preload("res://shaders/blur_overlay.gdshader")
	mat.set_shader_parameter("tint", Color(0.02, 0.025, 0.035, 0.50))
	blur.material = mat
	add_child(blur)
	# Dark sweep from the left: the menu reads over any scene, the right keeps the game visible.
	var sweep := TextureRect.new()
	sweep.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	sweep.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	sweep.stretch_mode = TextureRect.STRETCH_SCALE
	sweep.mouse_filter = MOUSE_FILTER_IGNORE
	var g := Gradient.new()
	g.set_color(0, Color(0.0, 0.0, 0.0, 0.78))
	g.set_color(1, Color(0.0, 0.0, 0.0, 0.10))
	var gt := GradientTexture2D.new()
	gt.gradient = g
	gt.width = 512
	gt.height = 4
	sweep.texture = gt
	add_child(sweep)

	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	for side: String in ["left", "right"]:
		margin.add_theme_constant_override("margin_" + side, 64)
	margin.add_theme_constant_override("margin_top", 34)
	margin.add_theme_constant_override("margin_bottom", 26)
	add_child(margin)
	var root := VBoxContainer.new()
	root.add_theme_constant_override("separation", 0)
	margin.add_child(root)

	# Header: wordmark, then cash.
	var hdr := HBoxContainer.new()
	hdr.add_theme_constant_override("separation", 0)
	root.add_child(hdr)
	var words: PackedStringArray = GAME_NAME.split(" ")
	hdr.add_child(_label(words[0], F_HEAD, 40, ACCENT, 3))
	hdr.add_child(_spacer(12))
	hdr.add_child(_label(" ".join(words.slice(1)), F_SEMI, 40, TEXT, 3))
	var hs := Control.new()
	hs.size_flags_horizontal = SIZE_EXPAND_FILL
	hdr.add_child(hs)
	var cash := _label("", F_HEAD, 28, CASH_COL, 1)
	cash.size_flags_vertical = SIZE_SHRINK_CENTER
	hdr.add_child(cash)
	_session["cash_hdr"] = cash

	root.add_child(_vgap(16))
	# Tab strip: Q  HOME  GRAPHICS ...  E
	var strip := HBoxContainer.new()
	strip.add_theme_constant_override("separation", 6)
	root.add_child(strip)
	strip.add_child(_chip("Q"))
	strip.add_child(_spacer(8))
	for i: int in TAB_NAMES.size():
		var tb := Button.new()
		tb.text = TAB_NAMES[i]
		tb.focus_mode = FOCUS_NONE
		tb.add_theme_font_override("font", _spaced(F_HEAD, 2))
		tb.add_theme_font_size_override("font_size", 18)
		tb.custom_minimum_size = Vector2(118.0, 38.0)
		tb.pressed.connect(func() -> void: _tabs.current_tab = i)
		strip.add_child(tb)
		_tab_btns.append(tb)
	strip.add_child(_spacer(8))
	strip.add_child(_chip("E"))
	root.add_child(_vgap(10))
	root.add_child(_rule())
	root.add_child(_vgap(18))

	# Content: pages + the side panel that explains the focused setting.
	var body := HBoxContainer.new()
	body.size_flags_vertical = SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", 28)
	root.add_child(body)
	_tabs = TabContainer.new()
	_tabs.tabs_visible = false
	_tabs.size_flags_horizontal = SIZE_EXPAND_FILL
	_tabs.size_flags_stretch_ratio = 2.2
	body.add_child(_tabs)
	_info_panel = PanelContainer.new()
	_info_panel.size_flags_horizontal = SIZE_EXPAND_FILL
	_info_panel.add_theme_stylebox_override("panel", _card_style())
	body.add_child(_info_panel)
	var iv := VBoxContainer.new()
	iv.add_theme_constant_override("separation", 10)
	_info_panel.add_child(iv)
	_info_title = _label("", F_HEAD, 26, TEXT, 1)
	_info_title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	iv.add_child(_info_title)
	var accent_bar := ColorRect.new()
	accent_bar.color = ACCENT
	accent_bar.custom_minimum_size = Vector2(48.0, 3.0)
	accent_bar.size_flags_horizontal = SIZE_SHRINK_BEGIN
	iv.add_child(accent_bar)
	_info_body = _label("", F_BODY, 15, TEXT_DIM, 0)
	_info_body.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	iv.add_child(_info_body)

	_build_home_tab()
	_build_graphics_tab()
	_build_display_tab()
	_build_audio_tab()
	_build_controls_tab()
	_build_gameplay_tab()
	_wire_rows()
	_tabs.tab_changed.connect(_on_tab_changed)

	# Footer: button prompts, status, Revert / Apply.
	root.add_child(_vgap(14))
	root.add_child(_rule())
	root.add_child(_vgap(12))
	var ftr := HBoxContainer.new()
	ftr.add_theme_constant_override("separation", 8)
	root.add_child(ftr)
	for p: Array in [["ESC", "Back"], ["ENTER", "Select"], ["Q / E", "Change tab"]]:
		ftr.add_child(_chip(p[0]))
		ftr.add_child(_label(p[1], F_SEMI, 15, TEXT_DIM, 1))
		ftr.add_child(_spacer(14))
	var fs := Control.new()
	fs.size_flags_horizontal = SIZE_EXPAND_FILL
	ftr.add_child(fs)
	_status_lbl = _label("", F_SEMI, 15, TEXT_DIM, 1)
	_status_lbl.size_flags_vertical = SIZE_SHRINK_CENTER
	ftr.add_child(_status_lbl)
	ftr.add_child(_spacer(14))
	var rv: Button = _btn("REVERT", _revert)
	var ap: Button = _btn("APPLY & SAVE", _apply_and_save)
	ap.add_theme_color_override("font_color", ACCENT)
	for b: Button in [rv, ap]:
		b.custom_minimum_size = Vector2(132.0, 34.0)
		ftr.add_child(b)
		_apply_btns.append(b)
	_on_tab_changed(0)


func _on_tab_changed(i: int) -> void:
	for k: int in _tab_btns.size():
		var on: bool = k == i
		var tb: Button = _tab_btns[k]
		for st: String in ["normal", "hover", "pressed", "focus"]:
			tb.add_theme_stylebox_override(st, _tab_style(on, st == "hover"))
		for fc: String in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color"]:
			tb.add_theme_color_override(fc, INK if on else (TEXT if fc == "font_hover_color" else TEXT_DIM))
	var home: bool = i == 0
	_info_panel.visible = not home
	for b: Button in _apply_btns:
		b.visible = not home
	if not visible:
		return
	if home:
		_resume_btn.grab_focus()
	else:
		var first: Control = _first_focusable(_tabs.get_child(i))
		if first != null:
			first.grab_focus()


func _first_focusable(n: Node) -> Control:
	for c: Node in n.get_children():
		if c is Control and (c as Control).focus_mode == FOCUS_ALL and (c as Control).is_visible_in_tree():
			return c as Control
		var f: Control = _first_focusable(c)
		if f != null:
			return f
	return null


func _page(tab_name: String) -> VBoxContainer:
	var sc := ScrollContainer.new()
	sc.name = tab_name
	sc.follow_focus = true
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_tabs.add_child(sc)
	var pad := MarginContainer.new()
	pad.size_flags_horizontal = SIZE_EXPAND_FILL
	pad.add_theme_constant_override("margin_right", 14)
	sc.add_child(pad)
	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", 4)
	pad.add_child(vb)
	return vb


## Small caps heading between groups of rows.
func _section(parent: Control, text: String) -> void:
	if parent.get_child_count() > 0:
		parent.add_child(_vgap(14))
	parent.add_child(_label(text, F_HEAD, 14, ACCENT, 3))
	parent.add_child(_vgap(2))


# ---------------------------------------------------------------- pages

## Map tab (console style): the menu and the session card down the left, the live world map filling the rest.
func _build_home_tab() -> void:
	var page := HBoxContainer.new()
	page.name = "Map"
	page.add_theme_constant_override("separation", 28)
	_tabs.add_child(page)
	var side := VBoxContainer.new()
	side.custom_minimum_size.x = 340.0
	side.add_theme_constant_override("separation", 6)
	page.add_child(side)
	side.add_child(_label("PAUSED", F_SEMI, 16, TEXT_DIM, 4))
	side.add_child(_vgap(4))
	_resume_btn = _menu_btn("RESUME", close_menu)
	side.add_child(_resume_btn)
	_respawn_btn = _menu_btn("RESPAWN", func() -> void:
		close_menu()
		respawn_requested.emit()
	)
	side.add_child(_respawn_btn)
	side.add_child(_menu_btn("SETTINGS", func() -> void: _tabs.current_tab = 1))
	side.add_child(_menu_btn("QUIT TO DESKTOP", func() -> void: quit_requested.emit()))
	var ps := Control.new()
	ps.size_flags_vertical = SIZE_EXPAND_FILL
	side.add_child(ps)

	var card := PanelContainer.new()
	card.add_theme_stylebox_override("panel", _card_style())
	side.add_child(card)
	var cv := VBoxContainer.new()
	cv.add_theme_constant_override("separation", 5)
	card.add_child(cv)
	cv.add_child(_label("CURRENT CAR", F_SEMI, 13, TEXT_DIM, 3))
	var car_lbl := _label("", F_HEAD, 26, TEXT, 0)
	car_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	cv.add_child(car_lbl)
	_session["car"] = car_lbl
	cv.add_child(_vgap(4))
	for f: Array in [["cash", "CASH"], ["map", "WORLD"], ["mode", "DRIVE MODE"], ["weather", "WEATHER"]]:
		var r := HBoxContainer.new()
		r.add_child(_label(f[1], F_SEMI, 14, TEXT_DIM, 2))
		var s := Control.new()
		s.size_flags_horizontal = SIZE_EXPAND_FILL
		r.add_child(s)
		var v := _label("", F_HEAD, 17, CASH_COL if f[0] == "cash" else TEXT, 1)
		r.add_child(v)
		_session[f[0]] = v
		cv.add_child(r)
		var line := ColorRect.new()
		line.color = Color(1.0, 1.0, 1.0, 0.08)
		line.custom_minimum_size.y = 1.0
		cv.add_child(line)

	# The map, framed: a thin accent line along its top edge.
	var frame := PanelContainer.new()
	frame.size_flags_horizontal = SIZE_EXPAND_FILL
	var fsb := StyleBoxFlat.new()
	fsb.bg_color = Color(0.05, 0.06, 0.08, 0.92)
	fsb.border_color = ACCENT
	fsb.border_width_top = 3
	frame.add_theme_stylebox_override("panel", fsb)
	page.add_child(frame)
	map = FullMap.new()
	map.name = "PauseMap"
	map.embedded = true
	map.clip_contents = true
	frame.add_child(map)


func _refresh_session() -> void:
	var def: Dictionary = CarRegistry.get_def(Settings.car_id)
	(_session["car"] as Label).text = str(def.get("name", Settings.car_id)).to_upper()
	var cash_txt: String = "$" + _thousands(Wallet.cash)
	(_session["cash"] as Label).text = cash_txt
	(_session["cash_hdr"] as Label).text = cash_txt
	var mi: int = MAP_IDS.find(Settings.map_id)
	(_session["map"] as Label).text = (MAP_LABELS[mi] if mi >= 0 else str(Settings.map_id)).to_upper()
	(_session["mode"] as Label).text = str(Settings.drive_mode).to_upper()
	(_session["weather"] as Label).text = str(Settings.weather_mode).to_upper()


static func _thousands(n: int) -> String:
	var s: String = str(absi(n))
	var out: String = ""
	while s.length() > 3:
		out = "," + s.right(3) + out
		s = s.left(s.length() - 3)
	return ("-" if n < 0 else "") + s + out


func _build_graphics_tab() -> void:
	var vb: VBoxContainer = _page("Graphics")
	_section(vb, "QUALITY")
	var row := _row(vb, "Quality Preset", "Low aims for a lean 60 FPS. Medium is the balanced default. High turns on the realism extras.")
	_preset_opt = OptionButton.new()
	for p: String in ["Low", "Medium", "High"]:
		_preset_opt.add_item(p)
	_preset_opt.custom_minimum_size.x = 240.0
	_preset_opt.item_selected.connect(_on_preset_selected)
	row.add_child(_preset_opt)
	_add_slider(vb, "Resolution Scale", "resolution_scale", 0.65, 1.0, 0.05, "%.2fx", "Renders the 3D view below screen resolution and scales it up. Lower is faster and softer.")
	_section(vb, "LIGHTING")
	_add_option(vb, "Shadows", "shadow_quality", ["Off", "Low", "Medium", "High"], "Low: 1024 px to 40 m. Medium: 2048 px to 70 m. High: 4096 px to 120 m.")
	_add_option(vb, "Reflections", "reflections", ["Off", "Sky Ambient", "Full"], "How much of the sky and scene shows in paint, glass and wet roads.")
	_add_check(vb, "Glow / Bloom", "glow", "Soft glow around lamps, the sun and bright highlights.")
	_add_check(vb, "Ambient Occlusion", "ssao", "Contact shadows in corners and under cars. High preset / Forward+ only.")
	_add_check(vb, "Screen-Space Reflections", "ssr", "Sharp reflections on wet roads and water. High preset / Forward+ only.")
	_section(vb, "WORLD")
	_add_slider(vb, "Draw Distance", "draw_distance", 1600.0, 4500.0, 100.0, "%.0f m", "How far roads, buildings and terrain are drawn.")
	_add_slider(vb, "Scatter Density", "scatter_density", 0.3, 1.5, 0.1, "%.1fx", "How many trees, rocks and plants line the roads.")
	_add_slider(vb, "Scatter Range", "scatter_range", 200.0, 650.0, 25.0, "%.0f m", "How far out trees and plants are drawn.")
	_section(vb, "IMAGE")
	_add_option(vb, "Anti-Aliasing", "aa_mode", ["Off", "MSAA 2x", "MSAA 4x", "FXAA"], "Smooths jagged edges. MSAA is sharper, FXAA is cheaper.")
	_add_check(vb, "Motion Blur", "motion_blur", "Blurs the scene with camera speed.")


func _build_display_tab() -> void:
	var vb: VBoxContainer = _page("Display")
	_section(vb, "SCREEN")
	_add_check(vb, "Fullscreen", "fullscreen", "Borderless fullscreen at desktop resolution.")
	_add_check(vb, "VSync", "vsync", "Locks the frame rate to the monitor's refresh to stop tearing.")
	_add_slider(vb, "Field of View", "fov_offset", -10.0, 15.0, 1.0, "%+.0f°", "Widens or narrows every camera view.")
	_section(vb, "HUD")
	_add_check(vb, "FPS Counter", "fps_visible", "Frame rate in the top-right corner.")
	_add_check(vb, "Minimap", "minimap_visible", "The round map in the bottom-left corner.")


func _build_audio_tab() -> void:
	var vb: VBoxContainer = _page("Audio")
	_section(vb, "VOLUME")
	_add_slider(vb, "Master", "master_vol", 0.0, 1.0, 0.05, "%.0f%%", "Everything at once.", 100.0)
	_add_slider(vb, "Effects", "sfx_vol", 0.0, 1.0, 0.05, "%.0f%%", "Engine, tyres, wind, sirens and impacts.", 100.0)
	_add_slider(vb, "Radio", "music_vol", 0.0, 1.0, 0.05, "%.0f%%", "In-car radio and music.", 100.0)


func _build_controls_tab() -> void:
	var vb: VBoxContainer = _page("Controls")
	_section(vb, "HANDLING")
	_add_slider(vb, "Steering Sensitivity", "steer_sensitivity", 0.5, 1.5, 0.05, "%.2fx", "How quickly the wheels turn for a key press or stick movement.")
	_add_slider(vb, "Countersteer Assist", "countersteer_assist", 0.0, 1.0, 0.05, "%.0f%%", "Helps catch a slide by steering into it for you.", 100.0)
	_section(vb, "KEYBOARD")
	var hdr := _row(vb, "Key Bindings", "Select a key, then press the new one. Esc cancels, Backspace or Delete clears the second key. A key already in use is swapped. Gamepad buttons use the defaults and are not rebindable.")
	hdr.add_child(_btn("RESET ALL", _reset_binds.bind("")))
	for action: String in Settings.BIND_LABELS:
		var row := _row(vb, Settings.BIND_LABELS[action], "Primary and secondary key for %s." % str(Settings.BIND_LABELS[action]).to_lower())
		var pair: Array[Button] = []
		for slot: int in 2:
			var b: Button = _btn("", _start_capture.bind(action, slot))
			b.custom_minimum_size.x = 130.0
			row.add_child(b)
			pair.append(b)
		_bind_btns[action] = pair
		row.add_child(_btn("RESET", _reset_binds.bind(action)))
	_keys_info = _label("", F_BODY, 13, TEXT_DIM, 0)
	_keys_info.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	vb.add_child(_vgap(10))
	vb.add_child(_keys_info)
	var fixed := _label("World map: WASD / arrows pan  •  Q / E zoom  •  Space / C centre  •  F waypoint  •  M / Esc close", F_BODY, 13, TEXT_DIM, 0)
	fixed.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	vb.add_child(fixed)
	_refresh_binds()


func _start_capture(action: String, slot: int) -> void:
	_capture = [action, slot]
	_refresh_binds("Press a key for %s (Esc cancels)" % Settings.BIND_LABELS[action])


func _reset_binds(action: String) -> void:
	_capture = []
	Settings.reset_keys(action)
	_refresh_binds("%s reset to defaults (unsaved)" % Settings.BIND_LABELS.get(action, "All keys"))


## Button captions, the key summary and the Respawn hint all come from the current bindings.
func _refresh_binds(status: String = "") -> void:
	var parts: PackedStringArray = []
	for action: String in _bind_btns:
		var ks: Array = Settings.key_binds[action]
		for slot: int in 2:
			var b: Button = _bind_btns[action][slot]
			if _capture == [action, slot]:
				b.text = "PRESS A KEY"
			else:
				b.text = Settings.key_name(ks[slot]) if slot < ks.size() else "—"
		parts.append("%s %s" % [Settings.key_hint(action), Settings.BIND_LABELS[action]])
	if _keys_info != null:
		_keys_info.text = "  •  ".join(parts)
	if _respawn_btn != null:
		_respawn_btn.text = "RESPAWN   [%s]" % Settings.key_hint("respawn")
	if status != "" and _status_lbl != null:
		_status_lbl.text = status


const MAP_LABELS: PackedStringArray = ["Horizon Triland", "Lofoten, Norway", "Open Cruise"]
const MAP_IDS: PackedStringArray = ["triland", "lofoten", "cruise"]
const TRAFFIC_LABELS: PackedStringArray = ["Off", "Low", "Normal"]
const TRAFFIC_IDS: PackedStringArray = ["off", "low", "normal"]
const DRIVE_MODE_LABELS: PackedStringArray = ["Normal", "Sport"]
const DRIVE_MODE_IDS: PackedStringArray = ["normal", "sport"]
const WEATHER_IDS: PackedStringArray = ["clear", "overcast", "rain"]


func _build_gameplay_tab() -> void:
	var vb: VBoxContainer = _page("Gameplay")
	_section(vb, "CAR")
	var crow := _row(vb, "Car", "Swaps your car right away and respawns you on the road. Remembered next time.")
	var copt := OptionButton.new()
	copt.custom_minimum_size.x = 240.0
	copt.item_selected.connect(func(idx: int) -> void:
		if _syncing:
			return
		Settings.car_id = _car_ids[idx]
		Settings.save_settings()
		car_selected.emit(_car_ids[idx])
		_refresh_session()
	)
	crow.add_child(copt)
	_ctrls["car_id"] = copt
	var fp: Button = _toggle(func(on: bool) -> void:
		_set_setting("free_play", on)
		_sync_from_settings()
	)
	_row(vb, "Free Play", "On: every car is in the Car list. Off: only the cars you bought at the dealership.").add_child(fp)
	_ctrls["free_play"] = fp
	_add_drop(vb, "Drive Mode", "drive_mode", DRIVE_MODE_LABELS, func(idx: int) -> void: _set_setting("drive_mode", DRIVE_MODE_IDS[idx]), "Normal: calmer power and cruise. Sport: +20%% power and a faster autopilot. %s toggles it while driving." % Settings.key_hint("drive_mode_toggle"))
	var kmh: Array[String] = []
	for k: int in range(30, 401, 10):
		kmh.append("%d km/h" % k)
	_add_drop(vb, "Autopilot Top Speed", "autopilot_max_kmh", kmh, func(idx: int) -> void: _set_setting("autopilot_max_kmh", 30.0 + 10.0 * idx), "Top speed the autopilot drives at. Steering or the pedals take back control.")
	_add_check(vb, "Auto Headlights", "auto_headlights", "Headlights switch on by themselves at dusk.")

	_section(vb, "WORLD")
	var pick_weather := func(idx: int) -> void:
		_set_setting("weather_mode", WEATHER_IDS[idx])
		_refresh_session()
	_add_drop(vb, "Weather", "weather_mode", ["Clear", "Overcast", "Rain"], pick_weather, "Rain wets the roads: less grip, longer braking.")
	var trow := _row(vb, "Time of Day", "Jumps the sky straight to that time.")
	for pair: Array in [["MORNING", 8.0], ["AFTERNOON", 17.0], ["DUSK", 19.2], ["NIGHT", 23.0]]:
		var tb: Button = _btn(pair[0], _on_time_btn.bind(float(pair[1])))
		tb.custom_minimum_size.x = 92.0
		trow.add_child(tb)
	_add_drop(vb, "Map", "map_id", MAP_LABELS, func(idx: int) -> void: _set_setting("map_id", MAP_IDS[idx]), "Loads on the next start: restart the game to change worlds.")
	_add_drop(vb, "Traffic", "traffic_density", TRAFFIC_LABELS, func(idx: int) -> void: _set_setting("traffic_density", TRAFFIC_IDS[idx]), "How many other cars share the roads.")
	_add_drop(vb, "Pedestrians", "pedestrian_density", TRAFFIC_LABELS, func(idx: int) -> void: _set_setting("pedestrian_density", TRAFFIC_IDS[idx]), "How many people walk the city sidewalks.")
	_add_check(vb, "Police Chases", "police_enabled", "Speeding and crashes earn wanted stars and police pursuit.")
	_add_check(vb, "Companion", "companion_visible", "Shows the companion character (P).")


func _on_time_btn(hour: float) -> void:
	time_set_requested.emit(hour)


# ---------------------------------------------------------------- rows and controls

## A setting row: name on the left, controls on the right. Its description shows in the side panel while it has focus.
func _row(parent: Control, label_text: String, sub_text: String = "") -> HBoxContainer:
	var card := PanelContainer.new()
	card.custom_minimum_size.y = 48.0
	card.add_theme_stylebox_override("panel", _row_sb)
	card.set_meta("title", label_text)
	card.set_meta("sub", sub_text)
	parent.add_child(card)
	_rows.append(card)
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 10)
	card.add_child(hb)
	var l := _label(label_text, F_SEMI, 18, TEXT, 1)
	l.size_flags_horizontal = SIZE_EXPAND_FILL
	l.size_flags_vertical = SIZE_SHRINK_CENTER
	hb.add_child(l)
	return hb


func _wire_rows() -> void:
	for card: PanelContainer in _rows:
		var focusables: Array[Control] = []
		_collect_focusable(card, focusables)
		for c: Control in focusables:
			c.focus_entered.connect(_row_focus.bind(card, true))
			c.focus_exited.connect(_row_focus.bind(card, false))
			c.mouse_entered.connect(func() -> void: _show_info(card))
		card.mouse_entered.connect(func() -> void: _show_info(card))


func _collect_focusable(n: Node, out: Array[Control]) -> void:
	for c: Node in n.get_children():
		if c is Control and (c as Control).focus_mode != FOCUS_NONE:
			out.append(c as Control)
		_collect_focusable(c, out)


func _row_focus(card: PanelContainer, on: bool) -> void:
	card.add_theme_stylebox_override("panel", _row_sb_on if on else _row_sb)
	if on:
		_show_info(card)


func _show_info(card: PanelContainer) -> void:
	_info_title.text = str(card.get_meta("title", "")).to_upper()
	_info_body.text = str(card.get_meta("sub", ""))


func _toggle(cb: Callable) -> Button:
	var b := Button.new()
	b.toggle_mode = true
	b.text = "OFF"
	b.custom_minimum_size = Vector2(240.0, 34.0)
	b.toggled.connect(func(on: bool) -> void:
		b.text = "ON" if on else "OFF"
		if not _syncing:
			cb.call(on)
	)
	return b


func _add_check(parent: Control, label_text: String, key: String, sub: String = "") -> void:
	var b: Button = _toggle(func(on: bool) -> void: _set_setting(key, on))
	_row(parent, label_text, sub).add_child(b)
	_ctrls[key] = b


func _add_option(parent: Control, label_text: String, key: String, items: Array[String], sub: String = "") -> void:
	_add_drop(parent, label_text, key, items, func(idx: int) -> void: _set_setting(key, idx), sub)


func _add_drop(parent: Control, label_text: String, key: String, items: Variant, on_pick: Callable, sub: String = "") -> void:
	var opt := OptionButton.new()
	opt.custom_minimum_size.x = 240.0
	for it: Variant in items:
		opt.add_item(str(it))
	opt.item_selected.connect(on_pick)
	_row(parent, label_text, sub).add_child(opt)
	_ctrls[key] = opt


## fmt is applied to value * shown (percent sliders pass 100).
func _add_slider(parent: Control, label_text: String, key: String, lo: float, hi: float, stp: float, fmt: String, sub: String = "", shown: float = 1.0) -> void:
	var hb: HBoxContainer = _row(parent, label_text, sub)
	var val_lbl := _label("", F_HEAD, 17, TEXT, 0)
	val_lbl.custom_minimum_size.x = 64.0
	val_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	val_lbl.size_flags_vertical = SIZE_SHRINK_CENTER
	var sl := HSlider.new()
	sl.min_value = lo
	sl.max_value = hi
	sl.step = stp
	sl.custom_minimum_size = Vector2(170.0, 28.0)
	sl.size_flags_vertical = SIZE_SHRINK_CENTER
	sl.set_meta("val_lbl", val_lbl)
	var show_fmt: String = fmt
	sl.set_meta("fmt", show_fmt)
	sl.set_meta("shown", shown)
	sl.value_changed.connect(func(v: float) -> void:
		val_lbl.text = show_fmt % (v * shown)
		_set_setting(key, v)
	)
	hb.add_child(sl)
	hb.add_child(val_lbl)
	_ctrls[key] = sl


func _btn(text: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(96.0, 34.0)
	b.pressed.connect(cb)
	return b


## Big Home entry: transparent until focused, then a slanted white plate with dark text.
func _menu_btn(text: String, cb: Callable) -> Button:
	var b: Button = _btn(text, cb)
	b.alignment = HORIZONTAL_ALIGNMENT_LEFT
	b.custom_minimum_size = Vector2(420.0, 58.0)
	b.add_theme_font_override("font", _spaced(F_HEAD, 2))
	b.add_theme_font_size_override("font_size", 32)
	var off := StyleBoxFlat.new()
	off.bg_color = Color(0.0, 0.0, 0.0, 0.0)
	off.content_margin_left = 22.0
	var on := StyleBoxFlat.new()
	on.bg_color = Color(0.97, 0.97, 0.98)
	on.skew = Vector2(0.18, 0.0)
	on.border_color = ACCENT
	on.border_width_left = 8
	on.content_margin_left = 22.0
	b.add_theme_stylebox_override("normal", off)
	b.add_theme_stylebox_override("hover", on)
	b.add_theme_stylebox_override("pressed", on)
	b.add_theme_stylebox_override("focus", on)
	b.add_theme_color_override("font_color", TEXT)
	b.add_theme_color_override("font_hover_color", INK)
	b.add_theme_color_override("font_focus_color", INK)
	b.add_theme_color_override("font_pressed_color", INK)
	b.mouse_entered.connect(b.grab_focus)
	return b


func _label(text: String, font: Font, size: int, col: Color, spacing: int) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_override("font", _spaced(font, spacing) if spacing > 0 else font)
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", col)
	return l


## Key prompt: the key in a light outlined box.
func _chip(key: String) -> PanelContainer:
	var p := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(1.0, 1.0, 1.0, 0.92)
	sb.set_corner_radius_all(3)
	sb.content_margin_left = 7.0
	sb.content_margin_right = 7.0
	sb.content_margin_top = 1.0
	sb.content_margin_bottom = 1.0
	p.add_theme_stylebox_override("panel", sb)
	p.size_flags_vertical = SIZE_SHRINK_CENTER
	p.add_child(_label(key, F_HEAD, 16, INK, 1))
	return p


func _spaced(font: Font, px: int) -> FontVariation:
	var fv := FontVariation.new()
	fv.base_font = font
	fv.spacing_glyph = px
	return fv


func _spacer(w: float) -> Control:
	var c := Control.new()
	c.custom_minimum_size.x = w
	return c


func _vgap(h: float) -> Control:
	var c := Control.new()
	c.custom_minimum_size.y = h
	return c


func _rule() -> ColorRect:
	var r := ColorRect.new()
	r.color = Color(1.0, 1.0, 1.0, 0.14)
	r.custom_minimum_size.y = 1.0
	return r


func _card_style() -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.0, 0.0, 0.0, 0.48)
	sb.border_color = ACCENT
	sb.border_width_top = 3
	sb.set_content_margin_all(22.0)
	return sb


func _tab_style(on: bool, hover: bool) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = ACCENT if on else Color(1.0, 1.0, 1.0, 0.10 if hover else 0.0)
	sb.skew = Vector2(0.2, 0.0)
	sb.content_margin_left = 14.0
	sb.content_margin_right = 14.0
	return sb


func _make_theme() -> Theme:
	var t := Theme.new()
	t.default_font = F_SEMI
	t.default_font_size = 17
	t.set_color("font_color", "Label", TEXT)

	_row_sb = StyleBoxFlat.new()
	_row_sb.bg_color = Color(0.0, 0.0, 0.0, 0.34)
	_row_sb.content_margin_left = 18.0
	_row_sb.content_margin_right = 10.0
	_row_sb.content_margin_top = 6.0
	_row_sb.content_margin_bottom = 6.0
	_row_sb_on = _row_sb.duplicate() as StyleBoxFlat
	_row_sb_on.bg_color = Color(1.0, 1.0, 1.0, 0.10)
	_row_sb_on.border_color = ACCENT
	_row_sb_on.border_width_left = 4
	_row_sb_on.content_margin_left = 14.0

	# Value controls: flat dark plates that turn white with dark text on focus / hover.
	var n := StyleBoxFlat.new()
	n.bg_color = Color(1.0, 1.0, 1.0, 0.07)
	n.border_color = Color(1.0, 1.0, 1.0, 0.16)
	n.set_border_width_all(1)
	n.content_margin_left = 12.0
	n.content_margin_right = 12.0
	n.content_margin_top = 4.0
	n.content_margin_bottom = 4.0
	var h := n.duplicate() as StyleBoxFlat
	h.bg_color = Color(0.97, 0.97, 0.98)
	h.border_color = Color(0.97, 0.97, 0.98)
	var on := n.duplicate() as StyleBoxFlat
	on.bg_color = Color(ACCENT, 0.22)
	on.border_color = ACCENT
	for cls: String in ["Button", "OptionButton"]:
		t.set_stylebox("normal", cls, n)
		t.set_stylebox("hover", cls, h)
		t.set_stylebox("pressed", cls, on if cls == "Button" else h)
		t.set_stylebox("hover_pressed", cls, h)
		t.set_stylebox("focus", cls, h)
		t.set_color("font_color", cls, TEXT)
		t.set_color("font_hover_color", cls, INK)
		t.set_color("font_focus_color", cls, INK)
		t.set_color("font_pressed_color", cls, ACCENT if cls == "Button" else INK)
		t.set_color("font_hover_pressed_color", cls, INK)
		t.set_font("font", cls, F_HEAD)
		t.set_font_size("font_size", cls, 16)

	var pm := StyleBoxFlat.new()
	pm.bg_color = Color(0.06, 0.065, 0.08, 0.98)
	pm.border_color = Color(1.0, 1.0, 1.0, 0.16)
	pm.set_border_width_all(1)
	pm.set_content_margin_all(4.0)
	var pmh := StyleBoxFlat.new()
	pmh.bg_color = Color(0.97, 0.97, 0.98)
	t.set_stylebox("panel", "PopupMenu", pm)
	t.set_stylebox("hover", "PopupMenu", pmh)
	t.set_color("font_color", "PopupMenu", TEXT)
	t.set_color("font_hover_color", "PopupMenu", INK)
	t.set_font("font", "PopupMenu", F_SEMI)
	t.set_font_size("font_size", "PopupMenu", 16)

	var sl_bg := StyleBoxFlat.new()
	sl_bg.bg_color = Color(1.0, 1.0, 1.0, 0.16)
	sl_bg.content_margin_top = 2.0
	sl_bg.content_margin_bottom = 2.0
	var sl_fill := StyleBoxFlat.new()
	sl_fill.bg_color = ACCENT
	t.set_stylebox("slider", "HSlider", sl_bg)
	t.set_stylebox("grabber_area", "HSlider", sl_fill)
	t.set_stylebox("grabber_area_highlight", "HSlider", sl_fill)
	var grab := ImageTexture.create_from_image(_bar_image(6, 20, TEXT))
	t.set_icon("grabber", "HSlider", grab)
	t.set_icon("grabber_highlight", "HSlider", grab)
	var sl_focus := StyleBoxFlat.new()
	sl_focus.draw_center = false
	t.set_stylebox("focus", "HSlider", sl_focus)

	var sc_bg := StyleBoxFlat.new()
	sc_bg.bg_color = Color(1.0, 1.0, 1.0, 0.05)
	sc_bg.content_margin_left = 3.0
	sc_bg.content_margin_right = 3.0
	var sc_g := StyleBoxFlat.new()
	sc_g.bg_color = Color(1.0, 1.0, 1.0, 0.35)
	t.set_stylebox("scroll", "VScrollBar", sc_bg)
	t.set_stylebox("grabber", "VScrollBar", sc_g)
	t.set_stylebox("grabber_highlight", "VScrollBar", sc_g)
	t.set_stylebox("grabber_pressed", "VScrollBar", sc_g)

	var empty := StyleBoxEmpty.new()
	t.set_stylebox("panel", "TabContainer", empty)
	t.set_stylebox("panel", "PanelContainer", empty)
	return t


static func _bar_image(w: int, h: int, col: Color) -> Image:
	var img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	img.fill(col)
	return img
