class_name GarageMenu
extends Control
## Paint shop: preset swatches + free colour picker + matte toggle, applied live to the car; Apply saves, Cancel / Esc reverts.
## Pauses the game and orbits a camera around the car while open.

signal closed

var _car: Car
var _id: String = ""
var _color: Variant = null  # Color or null (the car's own colour)
var _matte: bool = false
var _picker: ColorPicker
var _matte_chk: CheckButton
var _name_lbl: Label
var _cam: Camera3D
var _prev_cam: Camera3D
var _prev_mouse: Input.MouseMode = Input.MOUSE_MODE_VISIBLE
var _orbit: float = 0.0
var _syncing: bool = false


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	visible = false
	_build_ui()


func _build_ui() -> void:
	var panel := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.08, 0.095, 0.125, 0.92)
	sb.set_corner_radius_all(10)
	sb.set_content_margin_all(16)
	panel.add_theme_stylebox_override("panel", sb)
	panel.set_anchors_and_offsets_preset(PRESET_RIGHT_WIDE)
	panel.offset_left = -330.0
	panel.offset_right = -20.0
	panel.offset_top = 20.0
	panel.offset_bottom = -20.0
	add_child(panel)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 10)
	panel.add_child(vb)
	var title := Label.new()
	title.text = "GARAGE  -  PAINT"
	title.add_theme_font_size_override("font_size", 20)
	title.add_theme_color_override("font_color", Color(1.0, 0.502, 0.0))
	vb.add_child(title)
	_name_lbl = Label.new()
	vb.add_child(_name_lbl)
	var grid := GridContainer.new()
	grid.columns = 4
	grid.add_theme_constant_override("h_separation", 8)
	grid.add_theme_constant_override("v_separation", 8)
	vb.add_child(grid)
	for e: Array in CarPaint.PALETTE:
		grid.add_child(_swatch(e))
	_matte_chk = CheckButton.new()
	_matte_chk.text = "Matte finish"
	_matte_chk.toggled.connect(func(on: bool) -> void:
		_matte = on
		_push())
	vb.add_child(_matte_chk)
	_picker = ColorPicker.new()
	_picker.edit_alpha = false
	_picker.presets_visible = false
	_picker.sampler_visible = false
	_picker.color_modes_visible = false
	_picker.sliders_visible = false
	_picker.picker_shape = ColorPicker.SHAPE_VHS_CIRCLE
	_picker.color_changed.connect(func(c: Color) -> void:
		if not _syncing:
			_color = c
			_push())
	vb.add_child(_picker)
	var sp := Control.new()
	sp.size_flags_vertical = Control.SIZE_EXPAND_FILL
	vb.add_child(sp)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	vb.add_child(row)
	var ok := Button.new()
	ok.text = "Apply"
	ok.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ok.pressed.connect(_apply)
	row.add_child(ok)
	var cancel := Button.new()
	cancel.text = "Cancel"
	cancel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	cancel.pressed.connect(_cancel)
	row.add_child(cancel)
	var hint := Label.new()
	hint.text = "Esc cancels"
	hint.modulate = Color(1, 1, 1, 0.55)
	vb.add_child(hint)


func _swatch(e: Array) -> Button:
	var b := Button.new()
	b.custom_minimum_size = Vector2(62.0, 40.0)
	b.tooltip_text = str(e[0])
	var col: Color = e[1] if e[1] is Color else Color(0.2, 0.2, 0.24)
	for st: String in ["normal", "hover", "pressed"]:
		var s := StyleBoxFlat.new()
		s.bg_color = col.lightened(0.12) if st == "hover" else col
		s.set_corner_radius_all(6)
		s.set_border_width_all(2)
		s.border_color = Color(1.0, 0.502, 0.0) if st == "pressed" else Color(1, 1, 1, 0.25)
		b.add_theme_stylebox_override(st, s)
	if e[1] == null:
		b.text = "Stock"
	b.pressed.connect(func() -> void:
		_color = e[1]
		_matte = bool(e[2])
		_sync_widgets()
		_push())
	return b


func is_open() -> bool:
	return visible


func open(car: Car) -> void:
	_car = car
	_id = str(car.get_meta("car_id", ""))
	var p: Dictionary = Settings.get_paint(_id)
	_color = p.get("color", null)
	_matte = bool(p.get("matte", false))
	_sync_widgets()
	_name_lbl.text = str(CarRegistry.get_def(_id).get("name", _id))
	_prev_mouse = Input.mouse_mode
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	_prev_cam = get_viewport().get_camera_3d()
	if _cam == null:
		_cam = Camera3D.new()
		_cam.fov = 45.0
		_car.get_tree().current_scene.add_child(_cam)
		_cam.process_mode = Node.PROCESS_MODE_ALWAYS
	_orbit = deg_to_rad(215.0)
	_place_cam()
	_cam.make_current()
	visible = true
	get_tree().paused = true


func _process(dt: float) -> void:
	if visible and is_instance_valid(_car):
		_orbit += dt * 0.35
		_place_cam()


func _place_cam() -> void:
	var c: Vector3 = _car.global_position + Vector3(0.0, 0.6, 0.0)
	_cam.global_position = c + Vector3(sin(_orbit) * 6.2, 1.6, cos(_orbit) * 6.2)
	_cam.look_at(c)


func _sync_widgets() -> void:
	_syncing = true
	_matte_chk.set_pressed_no_signal(_matte)
	if _color is Color:
		_picker.color = _color
	_syncing = false


func _push() -> void:
	if is_instance_valid(_car):
		CarPaint.apply(_car, _color, _matte)


func _apply() -> void:
	Settings.set_paint(_id, _color, _matte)
	Settings.save_settings()
	_close()


func _cancel() -> void:
	CarPaint.apply_saved(_car)
	_close()


func _close() -> void:
	visible = false
	Input.mouse_mode = _prev_mouse
	if is_instance_valid(_prev_cam):
		_prev_cam.make_current()
	get_tree().paused = false
	closed.emit()


## Runs before the pause menu's _unhandled_input, so Esc cancels here instead of opening Pause.
func _input(event: InputEvent) -> void:
	if visible and (event.is_action_pressed("pause") or event.is_action_pressed("ui_cancel")):
		get_viewport().set_input_as_handled()
		_cancel()
