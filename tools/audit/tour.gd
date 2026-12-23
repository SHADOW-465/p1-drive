extends Node
## Audit tour (changes nothing): boots the real game once, visits each listed place, optionally lets the autopilot drive
## from there, and saves a screenshot plus one telemetry line per place.
## Run (windowed): godot --path . res://tools/audit/tour.tscn -- --map=<id> --list=<json> --out=<folder> [--preset=medium]
## List entries: {"name", "pos": [x, y, z], "dir": 1|-1, "drive": seconds, "eye": [dx, dy, dz] (optional), "hour": h}

var main: Node3D
var car: Car
var shots: Array = []
var idx: int = -1
var phase: int = 0
var t: float = 0.0
var out: String = ""
var eye: Camera3D
var ad: Autodrive
var wait_ms: int = 0
var start_w: Vector3
var booted: bool = false
var max_kmh: float = 0.0
var min_kmh: float = 1e9
var trail: PackedStringArray = []
var hits: Dictionary = {}
var air: int = 0
var max_air: int = 0
var max_gap: float = 0.0
var worst_jolt: float = 0.0
var prev_vy: float = 0.0


func _ready() -> void:
	out = Settings.arg_value("--out", "")
	shots = JSON.parse_string(FileAccess.get_file_as_string(Settings.arg_value("--list", ""))) as Array
	get_window().size = Vector2i(1366, 768)
	Settings.apply_preset(Settings.arg_value("--preset", "medium"))
	Settings.traffic_density = "off"
	main = (load("res://main.tscn") as PackedScene).instantiate() as Node3D
	add_child(main)
	car = main.get_node("P1") as Car
	var pm: Node = main.get_node_or_null(^"PoliceManager")
	if pm != null:
		pm.process_mode = Node.PROCESS_MODE_DISABLED


func _physics_process(dt: float) -> void:
	car = main.get("car") as Car
	if not booted:
		booted = not car.freeze
		if booted:
			print("TOUR booted after %d ms" % Time.get_ticks_msec())
			_next()
		return
	if idx >= shots.size():
		return
	var s: Dictionary = shots[idx]
	if phase == 0:
		var world := main.get_node(^"World") as TileStreamer
		var key := Vector2i(floori(start_w.x / TileGen.TILE), floori(start_w.z / TileGen.TILE))
		if (world.centre == key and world.is_ready()) or Time.get_ticks_msec() - wait_ms > 45000:
			phase = 1
			t = 0.0
			car.freeze = false
		return
	t += dt
	if phase == 1 and t > 1.5:
		if float(s.get("drive", 0.0)) > 0.0:
			phase = 2
			t = 0.0
			ad = Autodrive.new()
			ad.sync_to_world(Origin.to_world(car.position), -car.global_basis.z)
			car.contact_monitor = true
			car.max_contacts_reported = 4
			if s.has("kmh"):
				car.linear_velocity = -car.global_basis.z * float(s["kmh"]) / 3.6
			prev_vy = car.linear_velocity.y
		else:
			phase = 3
			_shoot(s)
	elif phase == 2:
		ad.drive(car)
		if s.has("kmh"):
			car.in_throttle = clampf((float(s["kmh"]) - car.speed_kmh) / 10.0, 0.0, 1.0)
			car.in_brake = 0.0
		air = air + 1 if car.wheels_in_contact() == 0 else 0
		max_air = maxi(max_air, air)
		if t > 0.5:
			worst_jolt = maxf(worst_jolt, absf(car.linear_velocity.y - prev_vy))
		prev_vy = car.linear_velocity.y
		if car.wheels_in_contact() == 0:
			var cw: Vector3 = Origin.to_world(car.position)
			var np_a: Dictionary = RoadGraph.nearest_point(cw, 40.0)
			if not np_a.is_empty():
				max_gap = maxf(max_gap, cw.y - (np_a["pos"] as Vector3).y)
		max_kmh = maxf(max_kmh, car.speed_kmh)
		if t > 4.0:
			min_kmh = minf(min_kmh, car.speed_kmh)
		for b: Node3D in car.get_colliding_bodies():
			hits["%s/%s" % [b.get_parent().name, b.name]] = true
		if int(t * 2.0) != int((t - dt) * 2.0):
			var w: Vector3 = Origin.to_world(car.position)
			trail.append("%.0f,%.0f,%.0f@%.0f" % [w.x, w.y, w.z, car.speed_kmh])
		if t >= float(s["drive"]):
			phase = 3
			_shoot(s)


func _next() -> void:
	idx += 1
	if idx >= shots.size():
		print("TOUR DONE %d places" % shots.size())
		main.call("quit_game")
		await get_tree().create_timer(0.5).timeout
		get_tree().quit()
		return
	var s: Dictionary = shots[idx]
	var p: Array = s["pos"]
	var want := Vector3(float(p[0]), float(p[1]), float(p[2]))
	var np: Dictionary = RoadGraph.nearest_point(want, 400.0)
	if np.is_empty():
		print("TOUR %s: no road within 400 m" % s["name"])
		_next()
		return
	var e: int = np["edge"]
	var i: int = np["i"]
	var fwd: Vector3 = RoadGraph.tangent(e, i) * float(s.get("dir", 1))
	fwd.y = 0.0
	fwd = fwd.normalized()
	start_w = RoadGraph.e_pts[e][i] + (main.call("_lane_shift", e, fwd, i) as Vector3)
	car.player_controlled = false
	car.in_throttle = 0.0
	car.in_brake = 0.0
	car.in_steer = 0.0
	car.freeze = true
	car.teleport(Transform3D(Basis.looking_at(fwd, Vector3.UP), Origin.to_local(start_w) + Vector3(0.0, 0.45, 0.0)))
	(main.get("rig") as CameraRig).snap()
	(main.get("sky") as DayNight).set_time(float(s.get("hour", 12.0)))
	main.set("fall_count", 0)
	wait_ms = Time.get_ticks_msec()
	phase = 0
	max_kmh = 0.0
	min_kmh = 1e9
	trail.clear()
	hits.clear()
	air = 0
	max_air = 0
	max_gap = 0.0
	worst_jolt = 0.0
	car.linear_velocity = Vector3.ZERO
	car.angular_velocity = Vector3.ZERO
	if eye != null:
		eye.clear_current(true)
		eye.queue_free()
		eye = null


func _shoot(s: Dictionary) -> void:
	if s.has("eye"):
		var o: Array = s["eye"]
		eye = Camera3D.new()
		eye.far = 6000.0
		main.add_child(eye)
		eye.global_position = car.global_position + Vector3(float(o[0]), float(o[1]), float(o[2]))
		eye.look_at(car.global_position)
		eye.current = true
		for _k: int in 40:
			await get_tree().process_frame
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png("%s/%s.png" % [out, s["name"]])
	var w: Vector3 = Origin.to_world(car.position)
	var ground: float = OsmWorld.height(w.x, w.z)
	var line: String = "TOUR %s at (%.0f, %.1f, %.0f) ground %.1f (car %.1f m over it)" % [s["name"], w.x, w.y, w.z, ground, w.y - ground]
	if float(s.get("drive", 0.0)) > 0.0:
		line += " | drove %.0f m, max %.0f km/h, end %.0f km/h, slowest after 4 s %.0f, falls %d, body hits %s" % [Vector2(w.x - start_w.x, w.z - start_w.z).length(), max_kmh, car.speed_kmh, min_kmh, int(main.get("fall_count")), str(hits.keys())]
		line += " | longest flight %.2f s, peak %.1f m over the road, hardest hit %.1f m/s in one tick, on its wheels %s" % [max_air / 60.0, max_gap, worst_jolt, car.global_basis.y.y > 0.5]
		line += "\n   trail " + " ".join(trail)
	print(line)
	_next()
