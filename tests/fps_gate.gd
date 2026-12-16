extends Node
## Gate (fps, M1; windowed, not in run_gates.bat): autopilot drive from a fixed spawn through one region.
## Args: -- --spawn=x,z --autodrive --region=<name> [--preset=low|medium] [--warmup=s --seconds=s --cockpit --png=path --png_at=s --brake_at=s]. Reports avg / 1% low FPS, draw calls
## and triangles against the Medium budget (PLAN 6.3). Warns only; M2/M3 fix the perf, then this will fail.

const MAX_DRAWS: Dictionary = {"low": 110, "medium": 165}
const MAX_TRIS: Dictionary = {"low": 110000, "medium": 200000}
const MIN_AVG: Dictionary = {"low": 48.0, "medium": 40.0}
const MIN_LOW: Dictionary = {"low": 30.0, "medium": 25.0}

var main: Node3D
var car: Car
var t: float = 0.0
var ft: PackedFloat32Array = []
var draws: float = 0.0
var max_draws: float = 0.0
var tris: float = 0.0
var max_tris: float = 0.0
var preset: String = Settings.arg_value("--preset", "medium")
var WARMUP: float = float(Settings.arg_value("--warmup", "8"))
var SECONDS: float = float(Settings.arg_value("--seconds", "14"))
var worst_dt: float = 0.0
var worst_t: float = 0.0
var shot: String = Settings.arg_value("--png", "")
var _cockpit_on: bool = false
var _shot_done: bool = false
var region: String = Settings.arg_value("--region", "?")
var _gpu_ms: float = 0.0
var _rcpu_ms: float = 0.0
var _eye: Camera3D


func _ready() -> void:
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	Engine.max_fps = 0
	process_mode = Node.PROCESS_MODE_ALWAYS  # --map pauses the game behind the full map; the timer and --png still run
	get_window().size = Vector2i(1366, 768)
	Settings.apply_preset(preset)
	if Settings.arg_value("--weather", "") != "":
		Settings.weather_mode = Settings.arg_value("--weather", "clear")  # Dev: --weather=clear|overcast|rain
	main = (load("res://main.tscn") as PackedScene).instantiate() as Node3D
	add_child(main)
	car = main.get_node("P1") as Car
	_cockpit_on = false


func _process(dt: float) -> void:
	if DisplayServer.window_get_vsync_mode() != DisplayServer.VSYNC_DISABLED:
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)  # Settings.apply_all re-enables the user's vsync; FPS is measured uncapped
	car = main.car  # --car / the real-P1 swap replace the scene's P1 node, so follow the live car
	if car.freeze:
		return
	t += dt
	var place: PackedStringArray = Settings.arg_value("--place", "").split(",", false)
	if place.size() == 3 and t - dt < 1.0 and t >= 1.0:
		# Dev: --place=x,z,yaw_deg drops the car off-road (a player screenshot spot); yaw 0 faces north (-Z).
		var top: Vector3 = Origin.to_local(Vector3(float(place[0]), 1500.0, float(place[1])))
		var hit: Dictionary = car.get_world_3d().direct_space_state.intersect_ray(PhysicsRayQueryParameters3D.create(top, top + Vector3(0.0, -1700.0, 0.0), 1))
		if not hit.is_empty():
			car.teleport(Transform3D(Basis(Vector3.UP, deg_to_rad(-float(place[2]))), hit["position"] + Vector3(0.0, 0.6, 0.0)))
			main.rig.snap()
	var eye: PackedStringArray = Settings.arg_value("--eye", "").split(",", false)
	if eye.size() == 3 and t > 1.5:
		# Dev: --eye=dx,dy,dz watches the car from that world offset (side views of road edges and embankments).
		if _eye == null:
			_eye = Camera3D.new()
			main.add_child(_eye)
			_eye.current = true
		_eye.global_position = car.global_position + Vector3(float(eye[0]), float(eye[1]), float(eye[2]))
		_eye.look_at(car.global_position)
	if Settings.arg_value("--hour", "") != "" and t - dt < 0.5 and t >= 0.5:
		main.sky.set_time(float(Settings.arg_value("--hour", "17")))  # Dev: --hour=18.2 matches a player screenshot's clock
	if Settings.arg_value("--pause", "") != "" and t - dt < 3.0 and t >= 3.0:
		main.pause_menu.open_menu()  # Dev: --pause=<tab> screenshots the pause menu on that tab
		main.pause_menu._tabs.current_tab = int(Settings.arg_value("--pause", "0"))
	if (Settings.has_arg("--shift") or Settings.arg_value("--shift", "") != "") and int(t) != int(t - dt) and (int(t) == 2 or int(t) == 3):
		# Dev: --shift re-centres out and back; --shift=away moves on (+X, then +Z) the way a long drive ends up elsewhere.
		var away: bool = Settings.arg_value("--shift", "") == "away"
		Origin.shift_by(Vector3(4096.0, 0.0, 0.0) if int(t) == 2 else (Vector3(0.0, 0.0, 4096.0) if away else Vector3(-4096.0, 0.0, 0.0)))
	if Settings.has_arg("--cockpit") and not _cockpit_on and t > 2.0:
		_cockpit_on = true
		main.rig.set_mode(CameraRig.Mode.COCKPIT)
		main.car.set_cockpit_active(true)
	if t >= float(Settings.arg_value("--brake_at", "1e9")):  # hold full brake (autodrive off) to check the brake lamps
		main.set("_autodrive", null)
		car.player_controlled = false
		car.in_throttle = 0.0
		car.in_brake = 1.0 if car.speed_kmh > 2.0 else 0.0  # released at a stop: a held brake at standstill swaps to reverse
		if int(t * 4.0) != int((t - dt) * 4.0):
			print("BRAKE t=%.2f speed %.1f km/h brake_now %.2f" % [t, car.speed_kmh, car.brake_now])
	var every: float = float(Settings.arg_value("--png_every", "0"))
	if shot != "" and every > 0.0 and t >= WARMUP and int((t - WARMUP) / every) != int((t - dt - WARMUP) / every):
		# Dev: --png_every=s saves <png>_NN.png along an --autodrive run, a region tour as the player sees it.
		get_viewport().get_texture().get_image().save_png(shot.get_basename() + "_%02d.png" % int((t - WARMUP) / every))
	if shot != "" and every <= 0.0 and not _shot_done and t >= float(Settings.arg_value("--png_at", str(WARMUP + SECONDS * 0.5))):
		_shot_done = true
		get_viewport().get_texture().get_image().save_png(shot)
		var cg: Camera3D = get_viewport().get_camera_3d()
		print("SHOT %.0f km/h car_pitch %.2f deg cam_pitch %.2f deg fov %.1f" % [car.speed_kmh, rad_to_deg(asin(-car.global_basis.z.y)), rad_to_deg(asin(-cg.global_basis.z.y)), cg.fov])
	if t < WARMUP:
		if t > WARMUP - 1.0 and Settings.arg_value("--hide", "") != "":
			# Dev: --hide=Scatter,Props hides nodes by name prefix, to see what a group costs in draws / ms.
			for pre: String in Settings.arg_value("--hide", "").split(","):
				for n: Node in main.find_children(pre + "*", "", true, false):
					if n is Node3D:
						(n as Node3D).visible = false
		if t > WARMUP - 1.0 and Settings.arg_value("--off", "") != "":
			# Dev: --off=Traffic,Police stops a system's processing (and hides it), to see what its scripts cost.
			for pre: String in Settings.arg_value("--off", "").split(","):
				for n: Node in main.find_children("*", "", true, false):
					var sc: Script = n.get_script() as Script
					if not (n.get_parent() == main and n.name.begins_with(pre)) and not (sc != null and sc.get_global_name() == pre):
						continue
					n.process_mode = Node.PROCESS_MODE_DISABLED
					if n is Node3D:
						(n as Node3D).visible = false
					elif n is CanvasItem:
						(n as CanvasItem).visible = false
		return
	ft.append(dt)
	if dt > worst_dt:
		worst_dt = dt
		worst_t = t
	var d: float = Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)
	var p: float = Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME)
	draws += d
	if Settings.has_arg("--breakdown"):
		var vp: RID = get_viewport().get_viewport_rid()
		RenderingServer.viewport_set_measure_render_time(vp, true)
		_gpu_ms += RenderingServer.viewport_get_measured_render_time_gpu(vp)
		_rcpu_ms += RenderingServer.viewport_get_measured_render_time_cpu(vp) + RenderingServer.get_frame_setup_time_cpu()
	tris += p
	max_draws = maxf(max_draws, d)
	max_tris = maxf(max_tris, p)
	if t >= WARMUP + SECONDS:
		_finish()


func _finish() -> void:
	set_process(false)
	var n: int = ft.size()
	if Settings.has_arg("--breakdown"):
		_breakdown()
		print("BREAKDOWN ms/frame: render cpu %.2f gpu %.2f" % [_rcpu_ms / n, _gpu_ms / n])
	var sorted: PackedFloat32Array = ft.duplicate()
	sorted.sort()
	var avg_fps: float = n / maxf(t - WARMUP, 0.001)
	var low_fps: float = 1.0 / maxf(sorted[mini(int(n * 0.99), n - 1)], 0.0001)
	var min_fps: float = 1.0 / maxf(sorted[n - 1], 0.0001)
	var avg_draws: float = draws / n
	var avg_tris: float = tris / n
	var warns: PackedStringArray = []
	if avg_fps < MIN_AVG[preset]: warns.append("avg fps")
	if low_fps < MIN_LOW[preset]: warns.append("1% low")
	if max_draws > MAX_DRAWS[preset]: warns.append("draw calls")
	if max_tris > MAX_TRIS[preset]: warns.append("triangles")
	var wp: Vector3 = Origin.to_world(car.position)
	print("FPS %s [%s] at %d,%d: avg %.1f, 1%% low %.1f, min %.1f | draws avg %.0f max %.0f | tris avg %.0fk max %.0fk | worst %.0f ms at t=%.1f | %s" % [region, preset, wp.x, wp.z, avg_fps, low_fps, min_fps, avg_draws, max_draws, avg_tris / 1000.0, max_tris / 1000.0, worst_dt * 1000.0, worst_t, "within budget" if warns.is_empty() else "WARN over budget: " + ", ".join(warns)])
	main.call("quit_game")
	await get_tree().create_timer(0.3).timeout
	get_tree().quit(0)  # reports only for now


## Dev (--breakdown): triangles and instances in visibility range of the camera, by node-name prefix (no frustum cull).
func _breakdown() -> void:
	var cam: Camera3D = get_viewport().get_camera_3d()
	var by_tris: Dictionary = {}
	var cnt: Dictionary = {}
	var stack: Array[Node] = [main]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		stack.append_array(n.get_children())
		var gi := n as GeometryInstance3D
		if gi == null or not gi.is_visible_in_tree():
			continue
		var d: float = cam.global_position.distance_to(gi.global_position)
		if gi.visibility_range_end > 0.0 and (d > gi.visibility_range_end + 400.0 or d < gi.visibility_range_begin - 400.0):
			continue
		var nt: int = 0
		var inst: int = 1
		var mesh: Mesh = null
		if gi is MeshInstance3D:
			mesh = (gi as MeshInstance3D).mesh
		elif gi is MultiMeshInstance3D and (gi as MultiMeshInstance3D).multimesh != null:
			var mm: MultiMesh = (gi as MultiMeshInstance3D).multimesh
			mesh = mm.mesh
			inst = mm.visible_instance_count if mm.visible_instance_count >= 0 else mm.instance_count
		if mesh == null:
			continue
		for si: int in mesh.get_surface_count():
			var arr: Array = mesh.surface_get_arrays(si)
			var ix: PackedInt32Array = arr[Mesh.ARRAY_INDEX] if arr[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
			nt += (ix.size() if not ix.is_empty() else (arr[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()) / 3
		var key: String = n.name.rstrip("0123456789_").left(18)
		by_tris[key] = int(by_tris.get(key, 0)) + nt * inst
		cnt[key] = int(cnt.get(key, 0)) + 1
	var keys: Array = by_tris.keys()
	keys.sort_custom(func(a: String, b: String) -> bool: return int(by_tris[a]) > int(by_tris[b]))
	for k: String in keys.slice(0, 14):
		print("BREAKDOWN %-18s tris %7dk nodes %d" % [k, int(by_tris[k]) / 1000, int(cnt[k])])
