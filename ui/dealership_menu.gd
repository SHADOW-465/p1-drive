class_name DealershipMenu
extends GarageMenu
## Dealership: every available car with price, stats and a live preview on the orbit camera; Buy / Drive.
## Reuses GarageMenu's orbit camera, pause and Esc handling; the player car is hidden while a preview car stands in.

var drive_cb: Callable  # (id: String) -> void, set by main: swaps the player car
var _sel: String = ""
var _list: VBoxContainer
var _stats: Label
var _cash: Label
var _buy: Button
var _drive: Button
var _preview: Car
var _hidden_car: Car


func _title() -> String:
	return "DEALERSHIP"


func _build_ui() -> void:
	var panel := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.08, 0.095, 0.125, 0.92)
	sb.set_corner_radius_all(10)
	sb.set_content_margin_all(16)
	panel.add_theme_stylebox_override("panel", sb)
	panel.set_anchors_and_offsets_preset(PRESET_RIGHT_WIDE)
	panel.offset_left = -380.0
	panel.offset_right = -20.0
	panel.offset_top = 20.0
	panel.offset_bottom = -20.0
	add_child(panel)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 10)
	panel.add_child(vb)
	var title := Label.new()
	title.text = _title()
	title.add_theme_font_size_override("font_size", 20)
	title.add_theme_color_override("font_color", Color(0.25, 0.7, 1.0))
	vb.add_child(title)
	_cash = Label.new()
	_cash.add_theme_font_size_override("font_size", 18)
	vb.add_child(_cash)
	_build_body(vb)
	var sp := Control.new()
	sp.size_flags_vertical = Control.SIZE_EXPAND_FILL
	vb.add_child(sp)
	var close := Button.new()
	close.text = "Close (Esc)"
	close.pressed.connect(_cancel)
	vb.add_child(close)


func _build_body(vb: VBoxContainer) -> void:
	_list = VBoxContainer.new()
	_list.add_theme_constant_override("separation", 6)
	vb.add_child(_list)
	_stats = Label.new()
	_stats.autowrap_mode = TextServer.AUTOWRAP_WORD
	vb.add_child(_stats)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	vb.add_child(row)
	_buy = Button.new()
	_buy.text = "Buy"
	_buy.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_buy.pressed.connect(_on_buy)
	row.add_child(_buy)
	_drive = Button.new()
	_drive.text = "Drive"
	_drive.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_drive.pressed.connect(_on_drive)
	row.add_child(_drive)


## Camera + pause (shared with TuneMenu); the camera orbits _preview, else the player car.
func _begin(car: Car) -> void:
	_car = car
	_prev_mouse = Input.mouse_mode
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	_prev_cam = get_viewport().get_camera_3d()
	if _cam == null:
		_cam = Camera3D.new()
		_cam.fov = 45.0
		car.get_tree().current_scene.add_child(_cam)
		_cam.process_mode = Node.PROCESS_MODE_ALWAYS
	_orbit = deg_to_rad(215.0)
	_place_cam()
	_cam.make_current()
	visible = true
	get_tree().paused = true


func open(car: Car) -> void:
	_hidden_car = car
	car.visible = false
	_begin(car)
	var cur: String = str(car.get_meta("car_id", ""))
	var ids: PackedStringArray = CarRegistry.available_ids()
	_sel = ""
	_select(cur if ids.has(cur) else ids[0])


func _refresh_list() -> void:
	_cash.text = "Cash  " + Wallet.money(Wallet.cash)
	for c: Node in _list.get_children():
		_list.remove_child(c)
		c.queue_free()
	for id: String in CarRegistry.available_ids():
		var b := Button.new()
		var owned: bool = Wallet.owns(id)
		b.text = "%s    %s" % [CarRegistry.get_def(id)["name"], "OWNED" if owned else Wallet.money(Wallet.price(id))]
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.toggle_mode = true
		b.button_pressed = id == _sel
		if not owned and Wallet.price(id) > Wallet.cash:
			b.modulate = Color(1, 1, 1, 0.45)  # greyed: cannot afford, still previewable
		b.pressed.connect(_select.bind(id))
		_list.add_child(b)


func _select(id: String) -> void:
	if id != _sel:
		_sel = id
		_show_preview()
	_refresh_list()
	var d: Dictionary = CarRegistry.get_def(id)
	_stats.text = "%s\nPower  %d PS\nTop speed  %d km/h\nDrivetrain  %s" % [d["name"], int(d["power_ps"]), int(d["top_speed_kmh"]), d.get("drivetrain", "RWD")]
	var owned: bool = Wallet.owns(id)
	_buy.text = "Owned" if owned else "Buy  " + Wallet.money(Wallet.price(id))
	_buy.disabled = owned or Wallet.price(id) > Wallet.cash
	_drive.disabled = not owned


func _free_preview() -> void:
	if _preview != null:
		_preview.get_parent().remove_child(_preview)
		_preview.free()
		_preview = null


func _show_preview() -> void:
	_free_preview()
	_preview = CarRegistry.instantiate(_sel)
	_preview.player_controlled = false
	_preview.freeze = true
	_preview.transform = _hidden_car.global_transform
	_hidden_car.get_parent().add_child(_preview)
	CarPaint.apply_saved(_preview)


func _on_buy() -> void:
	if Wallet.buy_car(_sel):
		_select(_sel)


func _on_drive() -> void:
	if not Wallet.owns(_sel):
		return
	var id: String = _sel
	_close()
	if drive_cb.is_valid():
		drive_cb.call(id)


func _place_cam() -> void:
	var tgt: Node3D = _preview if _preview != null else _car
	var c: Vector3 = tgt.global_position + Vector3(0.0, 0.6, 0.0)
	_cam.global_position = c + Vector3(sin(_orbit) * 6.2, 1.6, cos(_orbit) * 6.2)
	_cam.look_at(c)


func _cancel() -> void:
	_close()


func _close() -> void:
	_free_preview()
	if is_instance_valid(_hidden_car):
		_hidden_car.visible = true
	_hidden_car = null
	super._close()
