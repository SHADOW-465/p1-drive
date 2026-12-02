extends Node
## Garage paint gate: colour per car id survives save/reload, a missing entry falls back to the default, the car's
## materials take the colour (and Cancel reverts), garage_interact is a rebindable action. Uses a temp cfg, never the
## real user://settings.cfg. Prints GARAGE PASS / GARAGE FAIL (n). Windowed run also saves logs/garage_menu.png.

const TMP: String = "user://garage_test.cfg"

var fails: int = 0


func _check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1


func _ready() -> void:
	var real_path: String = Settings.config_path
	var saved_paint: Dictionary = Settings.paint.duplicate(true)
	Settings.config_path = TMP
	Settings.paint.clear()
	var red := Color(0.75, 0.03, 0.04)
	Settings.set_paint("mclaren_600lt", red, false)
	Settings.set_paint("mclaren_p1_vecarz", Color(0.3, 0.3, 0.33), true)
	Settings.save_settings()
	Settings.paint.clear()
	_check(Settings.get_paint("mclaren_600lt").is_empty(), "cleared in memory before reload")
	Settings.load_settings()
	var p: Dictionary = Settings.get_paint("mclaren_600lt")
	_check(p.get("color", Color.BLACK).is_equal_approx(red) and p.get("matte", true) == false, "colour reloaded for mclaren_600lt")
	_check(bool(Settings.get_paint("mclaren_p1_vecarz").get("matte", false)), "matte flag reloaded for the other car")
	_check(Settings.get_paint("koenigsegg_gemera").is_empty(), "car with no [paint] entry -> default (empty)")
	Settings.set_paint("mclaren_600lt", null)
	Settings.save_settings()
	Settings.load_settings()
	_check(Settings.get_paint("mclaren_600lt").is_empty() and not Settings.get_paint("mclaren_p1_vecarz").is_empty(), "entry removed on reset, other kept")
	var bad := ConfigFile.new()
	bad.set_value("paint", "mclaren_600lt", "not a colour")
	bad.set_value("paint", "mclaren_p1_vecarz", [Color.RED])
	bad.save(TMP)
	Settings.load_settings()
	_check(Settings.paint.is_empty(), "malformed [paint] entries ignored")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP))
	Settings.load_settings()  # no file at all
	_check(Settings.paint.is_empty(), "no cfg file -> no paint")

	_check(Settings.BIND_LABELS.has("garage_interact") and InputMap.has_action("garage_interact") and Settings.key_binds["garage_interact"] == [KEY_F], "garage_interact is a rebindable action (default F)")

	for id: String in ["mclaren_p1_vecarz", "mclaren_600lt", "p1"]:
		if not CarRegistry.is_available(id):
			print("skip car %s (asset missing)" % id)
			continue
		var car: Car = CarRegistry.instantiate(id)
		add_child(car)
		var before: Color = _paint_color(car)
		CarPaint.apply(car, red, false)
		var tinted: Color = _paint_color(car)
		_check(tinted.is_equal_approx(red) or id == "p1", "%s body paint takes the colour" % id)
		CarPaint.apply(car, Color.BLACK, true)
		CarPaint.apply(car, null, false)
		_check(_paint_color(car).is_equal_approx(before), "%s reset restores the default colour" % id)
		car.queue_free()

	Settings.config_path = real_path
	Settings.paint = saved_paint
	if DisplayServer.get_name() != "headless":
		await _shot()
	print("GARAGE %s" % ("PASS" if fails == 0 else "FAIL (%d)" % fails))
	get_tree().quit(1 if fails > 0 else 0)


## First body-paint colour of a GLB car (Color.WHITE for the shader P1: not comparable here).
func _paint_color(car: Car) -> Color:
	var b := car.get_node_or_null("Body") as GlbBody
	if b == null or b._paints.is_empty():
		return Color.WHITE
	return (b._paints[0]["m"] as StandardMaterial3D).albedo_color


func _shot() -> void:
	add_child((load("res://world/day_night.gd") as GDScript).new())
	var gm := StandardMaterial3D.new()
	gm.albedo_color = Color(0.25, 0.25, 0.27)
	var ground := MeshInstance3D.new()
	var pm := PlaneMesh.new()
	pm.size = Vector2(60.0, 60.0)
	pm.material = gm
	ground.mesh = pm
	add_child(ground)
	var car: Car = CarRegistry.instantiate("mclaren_600lt")
	car.player_controlled = false
	car.freeze = true
	car.position.y = 0.01
	add_child(car)
	var menu := GarageMenu.new()
	var cl := CanvasLayer.new()
	add_child(cl)
	cl.add_child(menu)
	await get_tree().process_frame
	menu.open(car)
	menu._color = Color(0.04, 0.16, 0.72)
	menu._sync_widgets()
	menu._push()
	for i: int in 30:
		await get_tree().process_frame
	get_viewport().get_texture().get_image().save_png("res://logs/garage_menu.png")
	menu._cancel()
	get_tree().paused = false
