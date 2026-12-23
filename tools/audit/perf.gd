extends Node
## Audit performance probe (changes nothing): holds a cruise speed and logs every slow frame with what happened in it,
## then opens the full map and pans / zooms it. Run (windowed):
## godot --path . res://tools/audit/perf.tscn -- --map=<id> [--kmh=250] [--secs=90] [--police=1] [--traffic=off]

var main: Node3D
var car: Car
var world: TileStreamer
var ad: Autodrive
var booted: bool = false
var phase: String = "settle"
var t: float = 0.0
var kmh: float = float(Settings.arg_value("--kmh", "250"))
var secs: float = float(Settings.arg_value("--secs", "90"))
var ft: Dictionary = {}
var slow: PackedStringArray = []
var last_us: int = 0
var last_shifts: int = 0
var prev_stream: float = 0.0
var ph_ms: float = 0.0
var pr_ms: float = 0.0
var gpu_ms: float = 0.0
var rcpu_ms: float = 0.0
var n_cost: int = 0
var top_kmh: float = 0.0
var start_w: Vector3


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	Engine.max_fps = 0
	get_window().size = Vector2i(1366, 768)
	Settings.apply_preset(Settings.arg_value("--preset", "medium"))
	Settings.police_enabled = Settings.arg_value("--police", "0") == "1"
	if Settings.arg_value("--traffic", "") != "":
		Settings.traffic_density = Settings.arg_value("--traffic", "")
	main = (load("res://main.tscn") as PackedScene).instantiate() as Node3D
	add_child(main)
	car = main.get_node("P1") as Car
	world = main.get_node(^"World") as TileStreamer


func _physics_process(_dt: float) -> void:
	if phase != "drive" or ad == null or get_tree().paused:
		return
	ad.drive(car)
	car.in_throttle = clampf((kmh - car.speed_kmh) / 10.0, 0.0, 1.0)
	car.in_brake = 0.0
	top_kmh = maxf(top_kmh, car.speed_kmh)


func _process(dt: float) -> void:
	var now: int = Time.get_ticks_usec()
	var ms: float = (now - last_us) / 1000.0
	last_us = now
	car = main.get("car") as Car
	if not booted:
		if not car.freeze:
			booted = true
			print("PERF boot: %d ms from engine start to driving" % Time.get_ticks_msec())
			print("PERF mem after boot: static %d MB, video %d MB (textures %d, buffers %d)" % [OS.get_static_memory_usage() / 1048576, int(Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED)) / 1048576, int(Performance.get_monitor(Performance.RENDER_TEXTURE_MEM_USED)) / 1048576, int(Performance.get_monitor(Performance.RENDER_BUFFER_MEM_USED)) / 1048576])
		return
	if DisplayServer.window_get_vsync_mode() != DisplayServer.VSYNC_DISABLED:
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	t += dt
	if not ft.has(phase):
		ft[phase] = []
	if t > 0.3:
		(ft[phase] as Array).append(ms)
	var vp: RID = get_viewport().get_viewport_rid()
	match phase:
		"settle":
			RenderingServer.viewport_set_measure_render_time(vp, true)
			if t > 10.0:
				ad = Autodrive.new()
				ad.sync_to_world(Origin.to_world(car.position), -car.global_basis.z)
				car.player_controlled = false
				car.linear_velocity = -car.global_basis.z * kmh / 3.6
				start_w = Origin.to_world(car.position)
				last_shifts = Origin.shifts
				_go("drive")
		"drive":
			ph_ms += Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0
			pr_ms += Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0
			gpu_ms += RenderingServer.viewport_get_measured_render_time_gpu(vp)
			rcpu_ms += RenderingServer.viewport_get_measured_render_time_cpu(vp) + RenderingServer.get_frame_setup_time_cpu()
			n_cost += 1
			var why: String = ""
			if Origin.shifts != last_shifts:
				why = "WORLD RE-CENTRE"
				last_shifts = Origin.shifts
			elif maxf(prev_stream, world.frame_ms) > ms * 0.4:
				why = "tile streaming %.0f ms" % maxf(prev_stream, world.frame_ms)
			else:
				why = "other"
			if ms > 50.0 and t > 0.3:
				var w: Vector3 = Origin.to_world(car.position)
				slow.append("%.1f s  %.0f ms  %s  (queue %d, at %.0f,%.0f, %.0f km/h)" % [t, ms, why, world.queue_len, w.x, w.z, car.speed_kmh])
			prev_stream = world.frame_ms
			if t > secs:
				var e: Vector3 = Origin.to_world(car.position)
				print("PERF drove %.1f km, top %.0f km/h, end %.0f km/h at %.0f,%.0f, %d re-centres" % [Vector2(e.x - start_w.x, e.z - start_w.z).length() / 1000.0, top_kmh, car.speed_kmh, e.x, e.z, Origin.shifts])
				print("PERF mem after drive: static %d MB (peak %d), video %d MB" % [OS.get_static_memory_usage() / 1048576, OS.get_static_memory_peak_usage() / 1048576, int(Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED)) / 1048576])
				_go("map open, still")
				(main.get("full_map") as FullMap).open_map()
		"map open, still":
			if t > 5.0:
				_go("map panning")
		"map panning":
			var fm := main.get("full_map") as FullMap
			fm._cam_xz += Vector2(sin(t * 1.3), cos(t * 0.9)) * (900.0 / fm._zoom) * dt
			fm._clamp_cam()
			if t > 8.0:
				_go("map zooming")
		"map zooming":
			var fz := main.get("full_map") as FullMap
			fz._zoom_at(fz.size * 0.5, 1.0 + 0.9 * dt * signf(sin(t * 1.5)))
			if t > 8.0:
				_report()


func _go(p: String) -> void:
	phase = p
	t = 0.0


func _report() -> void:
	phase = "done"
	set_process(false)
	for p: String in ft:
		var a := PackedFloat32Array(ft[p] as Array)
		if a.is_empty():
			continue
		a.sort()
		var sum: float = 0.0
		var n33: int = 0
		var n50: int = 0
		var n100: int = 0
		for v: float in a:
			sum += v
			n33 += 1 if v > 33.4 else 0
			n50 += 1 if v > 50.0 else 0
			n100 += 1 if v > 100.0 else 0
		print("PERF [%s] avg %.1f fps | typical frame %.1f ms, 95%% %.1f, 99%% %.1f, worst %.0f ms | frames over 33 ms %d, over 50 ms %d, over 100 ms %d of %d" % [p, 1000.0 * a.size() / sum, a[a.size() / 2], a[int(a.size() * 0.95)], a[int(a.size() * 0.99)], a[a.size() - 1], n33, n50, n100, a.size()])
	if n_cost > 0:
		print("PERF while driving: whole main-thread frame %.1f ms, physics tick %.1f ms, render cpu %.1f ms, gpu %.1f ms" % [pr_ms / n_cost, ph_ms / n_cost, rcpu_ms / n_cost, gpu_ms / n_cost])
	print("PERF slow frames (>50 ms): %d" % slow.size())
	for s: String in slow.slice(0, 40):
		print("   ", s)
	var worst: Array = []
	for c: Node in world.get_children():
		if c is TileNode:
			for k: StringName in (c as TileNode).step_ms:
				worst.append([(c as TileNode).step_ms[k], str(k)])
	worst.sort_custom(func(a: Array, b: Array) -> bool: return a[0] > b[0])
	print("PERF slowest single tile-build steps: ", worst.slice(0, 6))
	main.call("quit_game")
	await get_tree().create_timer(0.5).timeout
	get_tree().quit()
