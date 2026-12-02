class_name RaceManager
extends Node3D
## Street races on Map 1 (data/races.json, world coordinates). A glowing start arch shows within SHOW_M of the nearest
## race; stop (or crawl under STOP_KMH) inside it and press garage_interact to start. 3-2-1, then drive the checkpoint
## rings in order; the finish pays by medal into Wallet. race_cancel (Backspace) aborts. The route to the next ring is
## put on the GPS. Everything is kept in world coordinates and placed with Origin.to_local() every frame, so floating
## origin shifts need no handling.

enum State { IDLE, COUNTDOWN, RACING }

const RACES_PATH: String = "res://data/races.json"
const SHOW_M: float = 300.0  ## start arch becomes visible
const TRIGGER_M: float = 14.0  ## start zone radius around the arch
const STOP_KMH: float = 40.0
const PASS_M: float = 22.0  ## a checkpoint counts when the frame's path comes this close
const JUMP_M: float = 120.0  ## a bigger one-frame move is a respawn/teleport: no path is swept
const COUNT_S: float = 3.0
const TOAST_S: float = 7.0

var car: Car
var races: Array[Dictionary] = []
var state: State = State.IDLE
var race_i: int = -1
var cp_i: int = 0  ## index of the next checkpoint to pass
var elapsed: float = 0.0  ## seconds since GO
var countdown: float = 0.0
var toast: String = ""
var toast_left: float = 0.0
var last_medal: String = ""  ## medal of the last finished race: "gold", "silver", "bronze" or ""
var last_payout: int = 0

var _prev_w: Vector3 = Vector3.ZERO
var _arch: MeshInstance3D
var _ring: MeshInstance3D
var _preview: MeshInstance3D
var _arch_at: Vector3 = Vector3.INF
var _ring_at: Vector3 = Vector3.ZERO
var _preview_at: Vector3 = Vector3.ZERO
var _prompt: Label
var _gps_set: bool = false


## Loads the race file for the current map; false when this map has none (Lofoten) or the file is unusable.
func setup(path: String = RACES_PATH) -> bool:
	if OsmWorld.DIR != OsmWorld.MAP_DIRS["triland"] or RoadGraph.e_pts.is_empty():
		return false
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not (parsed is Dictionary) or not (parsed as Dictionary).has("races"):
		return false
	for r: Dictionary in (parsed as Dictionary)["races"]:
		var cps_w: Array[Vector3] = []
		var tans: Array[Vector3] = []
		for c: Array in r["checkpoints"]:
			# horizontal snap (GpsRoute's own), so a checkpoint on a hillside road still finds its road
			var snap: Dictionary = GpsRoute._snap_xz(Vector2(float(c[0]), float(c[1])), PASS_M)
			if snap.is_empty():
				cps_w.clear()
				break
			cps_w.append(snap["pos"])
			tans.append(RoadGraph.tangent(int(snap["edge"]), int(snap["i"])))
		if cps_w.is_empty():
			push_warning("race %s skipped: checkpoint off the road graph" % r["id"])
			continue
		var sp: Array = r["start"]["pos"]
		r["start_w"] = Vector3(float(sp[0]), float(sp[1]), float(sp[2]))
		r["cps_w"] = cps_w
		r["cps_t"] = tans
		races.append(r)
	if races.is_empty():
		return false
	MapData.ensure_roads()
	for r: Dictionary in races:
		var s: Vector3 = r["start_w"]
		MapData.pois.append({"kind": "event", "pos": Vector2(s.x, s.z)})
	_build_nodes()
	return true


func _mat(col: Color, energy: float, alpha: float = 1.0) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(col, alpha)
	m.emission_enabled = true
	m.emission = col
	m.emission_energy_multiplier = energy
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	if alpha < 1.0:
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	return m


func _add_box(st: SurfaceTool, at: Vector3, size: Vector3) -> void:
	st.append_from(BoxMesh.new(), 0, Transform3D(Basis.from_scale(size), at))


func _mesh_node(mesh: Mesh, mat: Material) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.visible = false
	add_child(mi)
	return mi


func _build_nodes() -> void:
	_arch = _mesh_node(_arch_mesh(8.0), _mat(Color(1.0, 0.55, 0.08), 2.5))
	_ring = _mesh_node(_ring_mesh(true), _mat(Color(0.2, 1.0, 0.55), 3.0))
	_preview = _mesh_node(_ring_mesh(false), _mat(Color(0.2, 0.9, 1.0), 1.5, 0.35))
	var cl := CanvasLayer.new()
	add_child(cl)
	_prompt = Label.new()
	_prompt.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM)
	_prompt.offset_top = -170.0
	_prompt.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_prompt.add_theme_font_size_override("font_size", 26)
	_prompt.add_theme_color_override("font_outline_color", Color.BLACK)
	_prompt.add_theme_constant_override("outline_size", 8)
	_prompt.visible = false
	cl.add_child(_prompt)


## One merged mesh = one draw call: two posts, a beam, a start line on the tarmac and a tall beacon (visible from far
## away); half = distance of the posts from the road centre. Local -Z is the driving direction; no collision.
func _arch_mesh(half: float) -> Mesh:
	var st := SurfaceTool.new()
	for sx: float in [-1.0, 1.0]:
		_add_box(st, Vector3(sx * half, 3.5, 0.0), Vector3(0.7, 7.0, 0.7))
	_add_box(st, Vector3(0.0, 7.0, 0.0), Vector3(2.0 * half + 0.7, 1.0, 0.7))
	_add_box(st, Vector3(0.0, 40.0, 0.0), Vector3(0.5, 66.0, 0.5))
	_add_box(st, Vector3(0.0, 0.05, 0.0), Vector3(2.0 * half, 0.06, 0.8))
	return st.commit()


func _ring_mesh(beacon: bool) -> Mesh:
	var tm := TorusMesh.new()
	tm.inner_radius = 6.0
	tm.outer_radius = 7.2
	tm.rings = 24
	tm.ring_segments = 8
	var st := SurfaceTool.new()
	# torus axis is +Y; stand it up so the axis lies along the local Z (driving direction)
	st.append_from(tm, 0, Transform3D(Basis(Vector3.RIGHT, PI * 0.5), Vector3(0.0, 4.5, 0.0)))
	if beacon:
		_add_box(st, Vector3(0.0, 40.0, 0.0), Vector3(0.5, 66.0, 0.5))
	return st.commit()


## Near enough to the race's arch, on the same level, and slow enough.
func can_start(i: int, kmh: float) -> bool:
	if car == null or not is_instance_valid(car) or i < 0 or kmh >= STOP_KMH:
		return false
	var s: Vector3 = races[i]["start_w"]
	var w: Vector3 = Origin.to_world(car.global_position)
	return Vector2(w.x - s.x, w.z - s.z).length() < TRIGGER_M and absf(w.y - s.y) < 6.0


func start_race(i: int) -> void:
	race_i = i
	cp_i = 0
	elapsed = 0.0
	countdown = COUNT_S
	state = State.COUNTDOWN
	toast_left = 0.0
	last_medal = ""
	last_payout = 0
	_prev_w = Origin.to_world(car.global_position)
	_place_checkpoints()


func cancel_race(msg: String = "Race cancelled") -> void:
	if state == State.IDLE:
		return
	state = State.IDLE
	_end_visuals()
	_say(msg)


func cp_count() -> int:
	return (races[race_i]["cps_w"] as Array).size() if race_i >= 0 else 0


func race_name() -> String:
	return str(races[race_i]["name"]) if race_i >= 0 else ""


func medal_time(medal: String) -> float:
	return float(races[race_i]["times"][medal]) if race_i >= 0 else 0.0


## Medal for a finishing time: "gold", "silver", "bronze" or "" when slower than bronze.
func medal_for(i: int, t: float) -> String:
	var times: Dictionary = races[i]["times"]
	for m: String in ["gold", "silver", "bronze"]:
		if t <= float(times[m]):
			return m
	return ""


static func fmt_time(t: float) -> String:
	return "%d:%04.1f" % [int(t) / 60, fmod(t, 60.0)]


func _say(msg: String) -> void:
	toast = msg
	toast_left = TOAST_S


func _end_visuals() -> void:
	_ring.visible = false
	_preview.visible = false
	if _gps_set:
		GpsRoute.clear()
		_gps_set = false


func _place_checkpoints() -> void:
	var r: Dictionary = races[race_i]
	var cps: Array = r["cps_w"]
	var tans: Array = r["cps_t"]
	var last: bool = cp_i == cps.size() - 1
	var col: Color = Color(1.0, 0.8, 0.15) if last else Color(0.2, 1.0, 0.55)
	var rm: StandardMaterial3D = _ring.material_override as StandardMaterial3D
	rm.albedo_color = col
	rm.emission = col
	_ring.visible = true
	_ring_at = cps[cp_i]
	_ring.basis = _facing(tans[cp_i])
	_preview.visible = not last
	if not last:
		_preview_at = cps[cp_i + 1]
		_preview.basis = _facing(tans[cp_i + 1])
	var w: Vector3 = Origin.to_world(car.global_position)
	_gps_set = GpsRoute.place(Vector2(w.x, w.z), Vector2(_ring_at.x, _ring_at.z), 100.0)


func _facing(t: Vector3) -> Basis:
	t.y = 0.0
	return Basis.looking_at(t.normalized() if t.length_squared() > 1e-4 else Vector3.FORWARD, Vector3.UP)


func _place_arch(r: Dictionary) -> void:
	var s: Vector3 = r["start_w"]
	_arch_at = s
	var np: Dictionary = RoadGraph.nearest_point(s, 30.0)
	var half: float = 8.0 if np.is_empty() else RoadGraph.e_width[int(np["edge"])] * 0.5 + 1.5
	_arch.mesh = _arch_mesh(half)
	# yaw 0 faces -Z (Basis.looking_at convention, as written by tools/gen_races.gd)
	_arch.basis = Basis(Vector3.UP, deg_to_rad(float(r["start"]["yaw_deg"])))


func _physics_process(dt: float) -> void:
	if car == null or not is_instance_valid(car) or races.is_empty():
		return
	var w: Vector3 = Origin.to_world(car.global_position)
	if toast_left > 0.0:
		toast_left -= dt
	if state != State.IDLE:
		_prompt.visible = false
	match state:
		State.IDLE:
			_idle_step(w)
		State.COUNTDOWN:
			if Input.is_action_just_pressed("race_cancel"):
				cancel_race()
				return
			countdown -= dt
			if countdown <= 0.0:
				state = State.RACING
				elapsed = -countdown  # leftover of the last frame
		State.RACING:
			if Input.is_action_just_pressed("race_cancel"):
				cancel_race()
				return
			elapsed += dt
			_race_step(w)
	_prev_w = w


func _process(_dt: float) -> void:
	if _arch == null:
		return
	_arch.position = Origin.to_local(_arch_at) if _arch_at.is_finite() else Vector3.ZERO
	_ring.position = Origin.to_local(_ring_at)
	_preview.position = Origin.to_local(_preview_at)


func _idle_step(w: Vector3) -> void:
	var best: float = 1e18
	var bi: int = -1
	for i: int in races.size():
		var s: Vector3 = races[i]["start_w"]
		var d: float = Vector2(w.x - s.x, w.z - s.z).length()
		if d < best:
			best = d
			bi = i
	_arch.visible = best < SHOW_M
	if _arch.visible and _arch_at != (races[bi]["start_w"] as Vector3):
		_place_arch(races[bi])
	var ready_to_go: bool = not get_tree().paused and can_start(bi, absf(car.speed_kmh))
	_prompt.visible = ready_to_go
	if ready_to_go:
		_prompt.text = "Press %s to race: %s" % [Settings.key_hint("garage_interact"), races[bi]["name"]]
		if Input.is_action_just_pressed("garage_interact"):
			_prompt.visible = false
			start_race(bi)


func _race_step(w: Vector3) -> void:
	var cps: Array = races[race_i]["cps_w"]
	var cp: Vector3 = cps[cp_i]
	var a := Vector2(_prev_w.x, _prev_w.z)
	var b := Vector2(w.x, w.z)
	if a.distance_to(b) > JUMP_M:
		a = b  # teleport: only the arrival point counts
	var c := Vector2(cp.x, cp.z)
	# the whole path of this frame, not just its end point: at 250 km/h a frame is over a metre
	if Geometry2D.get_closest_point_to_segment(c, a, b).distance_to(c) > PASS_M or absf(w.y - cp.y) > 15.0:
		return
	cp_i += 1
	if cp_i >= cps.size():
		_finish()
	else:
		_place_checkpoints()


func _finish() -> void:
	state = State.IDLE
	_end_visuals()
	var r: Dictionary = races[race_i]
	last_medal = medal_for(race_i, elapsed)
	last_payout = int((r["payout"] as Dictionary)[last_medal]) if last_medal != "" else 0
	if last_payout > 0:
		Wallet.add_cash(last_payout)
	var new_best: bool = Wallet.record_time(str(r["id"]), elapsed)
	var head: String = last_medal.to_upper() if last_medal != "" else "TOO SLOW"
	var pay: String = "   +" + Wallet.money(last_payout) if last_payout > 0 else "   no payout"
	_say("%s  %s%s%s" % [head, fmt_time(elapsed), pay, "   NEW BEST" if new_best else ""])
