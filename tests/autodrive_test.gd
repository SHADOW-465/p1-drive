extends Node
## Autodrive & drive-mode gate: verifies Settings.drive_mode persistence, PauseMenu/HUD wiring,
## road-class speed table & autopilot_max_kmh cap, traffic look-ahead overtake vs blocked brake,
## Sport vs Normal power boost, and real in-game driving on RoadGraph (advances, no NaN).
## Prints AUTODRIVE PASS / AUTODRIVE FAIL (n).

const TMP: String = "user://autodrive_test.cfg"

var fails: int = 0
var main: Node3D = null


func _check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1


func _ready() -> void:
	var real_path: String = Settings.config_path
	var snap: Dictionary = Settings.snapshot()
	Settings.config_path = TMP
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP))

	# 1. Settings persistence & default/invalid fallback
	var legacy := ConfigFile.new()
	legacy.set_value("gameplay", "auto_headlights", true)
	legacy.save(TMP)
	Settings.drive_mode = "sport"
	Settings.load_settings()
	_check(Settings.drive_mode == "normal", "missing drive_mode defaults to normal")

	legacy.set_value("gameplay", "drive_mode", "turbo")
	legacy.save(TMP)
	Settings.load_settings()
	_check(Settings.drive_mode == "normal", "invalid drive_mode falls back to normal")

	Settings.drive_mode = "sport"
	Settings.save_settings()
	Settings.drive_mode = "normal"
	Settings.load_settings()
	_check(Settings.drive_mode == "sport", "save/reload keeps drive_mode = sport")
	_check(InputMap.has_action("drive_mode_toggle"), "drive_mode_toggle InputMap action exists")

	# 2. Road-class speed table checks
	var hw_n: float = Autodrive.road_speed_kmh(RoadGraph.HIGHWAY, false)
	var hw_s: float = Autodrive.road_speed_kmh(RoadGraph.HIGHWAY, true)
	var ct_n: float = Autodrive.road_speed_kmh(RoadGraph.COUNTRY, false)
	var ct_s: float = Autodrive.road_speed_kmh(RoadGraph.COUNTRY, true)
	var ci_n: float = Autodrive.road_speed_kmh(RoadGraph.CITY, false)
	var ci_s: float = Autodrive.road_speed_kmh(RoadGraph.CITY, true)
	_check(hw_n >= 130.0 and hw_n <= 170.0 and hw_s >= 160.0 and hw_s <= 220.0 and hw_s > hw_n,
		"highway speed table Normal=%.0f Sport=%.0f km/h" % [hw_n, hw_s])
	_check(ct_n >= 90.0 and ct_n <= 120.0 and ct_s >= 90.0 and ct_s <= 120.0 and ct_s > ct_n,
		"country speed table Normal=%.0f Sport=%.0f km/h" % [ct_n, ct_s])
	_check(ci_n >= 50.0 and ci_n <= 70.0 and ci_s >= 50.0 and ci_s <= 70.0 and ci_s > ci_n,
		"city speed table Normal=%.0f Sport=%.0f km/h" % [ci_n, ci_s])

	# 3. Boot real main.tscn for UI, overtake/brake logic, Sport power, and real driving
	Settings.drive_mode = "normal"
	Settings.traffic_density = "low"
	main = (load("res://main.tscn") as PackedScene).instantiate() as Node3D
	add_child(main)

	var pm: PauseMenu = main.get("pause_menu") as PauseMenu
	var dmopt: OptionButton = pm._ctrls.get("drive_mode", null) as OptionButton if pm != null else null
	_check(dmopt != null and dmopt.item_count == 2, "PauseMenu has Drive Mode option (Normal/Sport)")

	var hud: HUD = main.get("hud") as HUD
	var mode_lbl: Label = hud.get("_mode_lbl") as Label if hud != null else null
	_check(mode_lbl != null and mode_lbl.text == "NORMAL", "HUD shows NORMAL label initially")

	# Toggle via key event -> SPORT, then back -> NORMAL
	var ev := InputEventKey.new()
	ev.physical_keycode = KEY_X
	ev.keycode = KEY_X
	ev.pressed = true
	hud._unhandled_input(ev)
	_check(Settings.drive_mode == "sport" and mode_lbl != null and mode_lbl.text == "SPORT",
		"drive_mode_toggle switches to SPORT and updates HUD")
	hud._unhandled_input(ev)
	_check(Settings.drive_mode == "normal" and mode_lbl != null and mode_lbl.text == "NORMAL",
		"drive_mode_toggle switches back to NORMAL")

	# Wait for world tiles to boot
	var car: Car = main.get("car") as Car
	var boot_ticks: int = 0
	while car.freeze and boot_ticks < 6000:
		await get_tree().physics_frame
		car = main.get("car") as Car
		boot_ticks += 1
	_check(not car.freeze, "world booted (%d physics frames)" % boot_ticks)
	if car.freeze:
		await _finish(real_path, snap)
		return

	# 4. Overtake vs blocked brake logic on current road
	car.player_controlled = false
	var ad := Autodrive.new()
	var start_w: Vector3 = Origin.to_world(car.position)
	ad.sync_to_world(start_w, -car.global_basis.z)
	ad.max_speed = 90.0 / 3.6
	ad.drive(car)
	_check(ad.last_target_kmh <= 90.1, "autopilot respects max_speed hard cap (%.1f <= 90 km/h)" % ad.last_target_kmh)

	# Place a slower car 28 m ahead in the normal lane (overtake lane clear)
	ad.max_speed = 1e3
	var ahead28: Array = ad._ahead(28.0)
	var afwd: Vector3 = RoadGraph.tangent(ahead28[1], ahead28[2]) * float(ahead28[3])
	afwd.y = 0.0
	afwd = afwd.normalized()
	var art: Vector3 = afwd.cross(Vector3.UP)
	var a_base: float = RoadGraph.lane_offset(ahead28[1], ahead28[2], ahead28[3])
	var blocker_pos: Vector3 = (ahead28[0] as Vector3) + art * a_base
	ad.test_traffic = PackedVector3Array([blocker_pos])
	for _k: int in 10:
		ad.drive(car)
	var plan: Dictionary = Autodrive._lane_plan(ad.edge, ad.idx, ad.dir)
	var can_pass: bool = bool(plan["left_ok"]) or bool(plan["right_ok"])
	if can_pass:
		_check(ad.overtake_side != 0 and absf(ad.lane_shift) > 0.2,
			"clear overtake lane -> changes lane (side=%d shift=%.2f m)" % [ad.overtake_side, ad.lane_shift])
	else:
		_check(ad.traffic_braking, "narrow road -> brakes instead of unsafe overtake")

	# Block normal lane AND all available overtake lanes -> must stay in lane and brake
	var blockers := PackedVector3Array([blocker_pos])
	if bool(plan["left_ok"]):
		blockers.append((ahead28[0] as Vector3) + art * float(plan["left_off"]))
	if bool(plan["right_ok"]):
		blockers.append((ahead28[0] as Vector3) + art * float(plan["right_off"]))
	var ad_blk := Autodrive.new()
	ad_blk.sync_to_world(start_w, -car.global_basis.z)
	ad_blk.test_traffic = blockers
	car.speed = 30.0
	car.speed_kmh = 108.0
	for _k: int in 4:
		ad_blk.drive(car)
	_check(ad_blk.overtake_side == 0 and ad_blk.traffic_braking and car.in_brake > 0.1,
		"blocked overtake lane -> stays in lane & brakes (side=%d brake=%.2f)" % [ad_blk.overtake_side, car.in_brake])

	# 5. Sport vs Normal power check (compare traction force at full throttle in same state)
	car.in_throttle = 1.0
	car.in_brake = 0.0
	car.in_steer = 0.0
	car.in_handbrake = false
	Settings.drive_mode = "normal"
	await get_tree().physics_frame
	var f_norm: float = 0.0
	for w: VehicleWheel3D in car._wheels:
		if w.use_as_traction:
			f_norm += absf(w.engine_force)
	Settings.drive_mode = "sport"
	await get_tree().physics_frame
	var f_sport: float = 0.0
	for w: VehicleWheel3D in car._wheels:
		if w.use_as_traction:
			f_sport += absf(w.engine_force)
	_check(f_sport > f_norm * 1.12, "Sport engine force > Normal (sport=%.0f normal=%.0f)" % [f_sport, f_norm])

	# 6. Real driving loop with Autodrive in Sport mode (240 physics ticks = 4 s)
	ad.test_traffic = PackedVector3Array()
	ad.sync_to_world(Origin.to_world(car.position), -car.global_basis.z)
	var p0: Vector3 = Origin.to_world(car.position)
	var any_nan: bool = false
	var max_kmh: float = 0.0
	for _tick: int in 240:
		ad.drive(car)
		await get_tree().physics_frame
		var wp: Vector3 = Origin.to_world(car.position)
		if not wp.is_finite() or not car.linear_velocity.is_finite() or not is_finite(car.in_steer) or not is_finite(car.in_throttle) or not is_finite(car.in_brake):
			any_nan = true
		max_kmh = maxf(max_kmh, car.speed_kmh)
	var dist_moved: float = Origin.to_world(car.position).distance_to(p0)
	_check(not any_nan, "no NaN/Inf during 4 s autodrive")
	_check(dist_moved > 30.0 and max_kmh > 40.0, "car advances cleanly (dist=%.1f m, max=%.1f km/h)" % [dist_moved, max_kmh])

	# 7. Real physics overtake: place a slower virtual car 65 m ahead in the normal lane moving at 15 m/s
	# and verify the player car changes lane, passes it cleanly, and never collides (min dist >= 2.2 m).
	var virt_s: float = 65.0
	var saw_overtake: bool = false
	var passed_virt: bool = false
	var min_virt_dist: float = 1e9
	var dt_phys: float = 1.0 / maxf(float(Engine.physics_ticks_per_second), 1.0)
	for _tick: int in 210:
		var ahead_v: Array = ad._ahead(maxf(virt_s, 0.0))
		var vf: Vector3 = RoadGraph.tangent(ahead_v[1], ahead_v[2]) * float(ahead_v[3])
		vf.y = 0.0
		vf = vf.normalized() if vf.length_squared() > 1e-4 else Vector3.FORWARD
		var v_off: float = RoadGraph.lane_offset(ahead_v[1], ahead_v[2], ahead_v[3])
		var virt_pos: Vector3 = (ahead_v[0] as Vector3) + vf.cross(Vector3.UP) * v_off
		if virt_s < 0.0:
			virt_pos += vf * virt_s
		ad.test_traffic = PackedVector3Array([virt_pos])
		ad.drive(car)
		await get_tree().physics_frame
		if ad.overtake_side != 0:
			saw_overtake = true
		var cw: Vector3 = Origin.to_world(car.position)
		min_virt_dist = minf(min_virt_dist, cw.distance_to(virt_pos))
		virt_s += (15.0 - car.speed) * dt_phys
		if virt_s < -8.0:
			passed_virt = true
			break
	ad.test_traffic = PackedVector3Array()
	_check(saw_overtake and passed_virt and min_virt_dist >= 2.2,
		"real physics overtake passed cleanly (overtake=%s passed=%s min_dist=%.2f m)" % [saw_overtake, passed_virt, min_virt_dist])

	await _finish(real_path, snap)


func _finish(real_path: String, snap: Dictionary) -> void:
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP))
	Settings.config_path = real_path
	Settings.restore(snap)
	print("AUTODRIVE %s" % ("PASS" if fails == 0 else "FAIL (%d)" % fails))
	if main != null:
		main.call("quit_game")
		await get_tree().create_timer(0.3).timeout
	get_tree().quit(1 if fails > 0 else 0)
