class_name Autodrive
extends RefCounted
## Graph-following AI driver for --autodrive and player autopilot (F6): follows RoadGraph edges across
## junctions with road-class & curvature-limited target speed, Normal/Sport profiles, and traffic
## look-ahead overtaking / braking.

const WHEELBASE: float = 2.7  # m, all four cars are 2.6-2.8
# Target cruise speeds (km/h) by RoadGraph.e_type: HIGHWAY, COUNTRY, MOUNTAIN, CITY, RAMP, RURAL
const SPEED_NORMAL_KMH: PackedFloat32Array = [155.0, 100.0, 75.0, 55.0, 80.0, 60.0]
const SPEED_SPORT_KMH: PackedFloat32Array = [210.0, 120.0, 95.0, 70.0, 100.0, 75.0]
const LOOK_AHEAD_MIN: float = 40.0  # m, minimum forward scan for traffic in lane
const LOOK_AHEAD_MAX: float = 95.0  # m, speed-scaled highway look-ahead
const LANE_HALF: float = 2.45  # m, half lateral corridor width for collision check
const PASS_MIN_SEP: float = 2.65  # m, minimum lateral separation between blocker and overtake lane
const LANE_SLEW_MPS: float = 5.2  # m/s lateral target slew rate during lane change
const STOP_GAP: float = 7.5  # m center-to-center bumper clearance
const CORRIDOR_BACK: int = 5  # route samples behind car (~20 m)
const CORRIDOR_AHEAD: int = 34  # route samples ahead of car (~136 m)

var edge: int = 0
var idx: int = 10
var dir: int = 1
var max_speed: float = 1e3  # m/s cap on the target speed; the player autopilot sets it, --autodrive leaves it open

# Exposed state for diagnostics/tests
var lane_shift: float = 0.0  # current smoothed lateral delta from RoadGraph.lane_offset (m)
var overtake_side: int = 0  # -1 left overtake, 0 normal lane, +1 right overtake
var traffic_braking: bool = false
var last_target_kmh: float = 0.0
var test_traffic: PackedVector3Array = PackedVector3Array()  # optional extra obstacle positions for tests

var _overtake_hold: float = 0.0
var _traffic: TrafficManager = null
var _prev_traffic: PackedVector3Array = PackedVector3Array()
var _has_prev_traffic: bool = false


static func road_speed_kmh(e_type_i: int, sport: bool) -> float:
	var tbl: PackedFloat32Array = SPEED_SPORT_KMH if sport else SPEED_NORMAL_KMH
	return tbl[clampi(e_type_i, 0, tbl.size() - 1)]


func sync_to_world(wpos: Vector3, fwd: Vector3 = Vector3.ZERO) -> void:
	var np: Dictionary = RoadGraph.nearest_point(wpos)
	if np.is_empty():
		return
	edge = np["edge"]
	idx = np["i"]
	if fwd.length_squared() > 1e-4:
		dir = 1 if RoadGraph.tangent(edge, idx).dot(fwd) >= 0.0 else -1
	else:
		dir = 1
	lane_shift = 0.0
	overtake_side = 0
	_overtake_hold = 0.0
	_prev_traffic = PackedVector3Array()
	_has_prev_traffic = false


func drive(car: Car) -> void:
	if RoadGraph.e_pts.is_empty():
		return
	var wpos: Vector3 = Origin.to_world(car.position)
	var pts: PackedVector3Array = RoadGraph.e_pts[edge]
	# Advance along the current edge while behind the car.
	for _step: int in 24:
		var t: Vector3 = RoadGraph.tangent(edge, idx) * dir
		if (wpos - pts[idx]).dot(t) <= 0.0:
			break
		var nxt: int = idx + dir
		if nxt < 0 or nxt >= pts.size():
			_pick_next_edge(t)
			pts = RoadGraph.e_pts[edge]
			break
		idx = nxt

	var sport: bool = Settings.drive_mode == "sport"
	var dt: float = 1.0 / maxf(float(Engine.physics_ticks_per_second), 1.0)
	var v_target: float = _target_speed(car.speed, sport)
	if max_speed < 1e3:
		v_target = minf(v_target, junction_cap())

	# Traffic look-ahead: change lane to overtake if clear, otherwise brake safely.
	var traffic_v_cap: float = _update_traffic(car, wpos, dt)
	traffic_braking = traffic_v_cap < v_target - 0.5
	v_target = minf(v_target, traffic_v_cap)
	v_target = minf(v_target, max_speed)
	last_target_kmh = v_target * 3.6

	# Pure pursuit on the active lane line (normal lane + overtake lane_shift, clamped to safe road bounds).
	var ld: float = clampf(4.0 + 0.3 * car.speed, 8.0, 30.0)
	if overtake_side != 0 or absf(lane_shift) > 0.3:
		ld = clampf(4.0 + 0.22 * car.speed, 8.0, 22.0)
	var tgt: Array = _ahead(ld)
	var look_w: Vector3 = tgt[0]
	var tgt_e: int = tgt[1]
	var tgt_i: int = tgt[2]
	var tgt_d: int = tgt[3]
	var lane_fwd: Vector3 = RoadGraph.tangent(tgt_e, tgt_i) * float(tgt_d)
	lane_fwd.y = 0.0
	if lane_fwd.length_squared() > 1e-4:
		var base_off: float = RoadGraph.lane_offset(tgt_e, tgt_i, tgt_d)
		var bounds: Vector2 = _lane_bounds(tgt_e, tgt_i, tgt_d)
		var final_off: float = clampf(base_off + lane_shift, bounds.x, bounds.y)
		look_w += lane_fwd.normalized().cross(Vector3.UP) * final_off
	var rel: Vector3 = car.global_transform.inverse() * Origin.to_local(look_w)
	var dist: float = maxf(Vector2(rel.x, rel.z).length(), 1.0)
	var alpha: float = atan2(rel.x, maxf(-rel.z, 0.5))
	var wheel: float = atan(2.0 * WHEELBASE * sin(alpha) / dist)
	var max_deg: float = maxf(car._max_steer_deg(car.speed_kmh), 1.0)
	car.in_steer = clampf(wheel / deg_to_rad(max_deg), -1.0, 1.0)

	var err: float = v_target - car.speed
	var hold_stop: bool = v_target < 0.6 and car.speed < 0.6
	if hold_stop:
		car.in_throttle = 0.0
		car.in_brake = 0.0
		car.in_handbrake = true
	elif err > 1.0:
		var k_th: float = 0.22 if sport else 0.13
		var th_min: float = 0.25 if sport else 0.15
		var th_max: float = 1.0 if sport else 0.85
		car.in_throttle = clampf(err * k_th, th_min, th_max)
		car.in_brake = 0.0
		car.in_handbrake = false
	elif err < -1.5 or (traffic_braking and err < -0.4):
		car.in_throttle = 0.0
		var k_br: float = 0.20 if traffic_braking else 0.12
		var br_max: float = 1.0 if traffic_braking else 0.85
		car.in_brake = clampf(-err * k_br, 0.08, br_max) if car.speed >= 0.6 else 0.0
		car.in_handbrake = car.speed < 0.6
	else:
		car.in_throttle = (0.30 if sport else 0.22) if err > 0.0 and v_target > 1.0 else 0.0
		car.in_brake = 0.0
		car.in_handbrake = false
	car.in_drs = sport and not traffic_braking and car.in_throttle > 0.85 and absf(car.in_steer) < 0.12 and car.speed_kmh > 130.0


func _find_traffic(car: Car) -> TrafficManager:
	if _traffic != null and is_instance_valid(_traffic):
		return _traffic
	var p: Node = car.get_parent()
	if p != null:
		var tm: Node = p.get_node_or_null("TrafficManager")
		if tm is TrafficManager:
			_traffic = tm as TrafficManager
			return _traffic
	return null


func _get_traffic_positions(car: Car) -> PackedVector3Array:
	var tm: TrafficManager = _find_traffic(car)
	var tm_pos: PackedVector3Array = tm.active_world_positions() if tm != null else PackedVector3Array()
	if test_traffic.is_empty():
		return tm_pos
	if tm_pos.is_empty():
		return test_traffic
	var combined := PackedVector3Array(tm_pos)
	combined.append_array(test_traffic)
	return combined


## Safe lateral bounds (m, + = right of travel) keeping all four wheels on the slab and clear of highway medians.
static func _lane_bounds(e: int, i: int, d: int) -> Vector2:
	var hw: float = RoadGraph.e_width[e] * 0.5
	var l_hw: float = hw
	var r_hw: float = hw
	if OsmWorld.enabled and e >= 0 and e < RoadGraph.e_cap.size() and not RoadGraph.e_cap[e].is_empty():
		l_hw = RoadGraph.side_hw(e, i, -float(d), hw)
		r_hw = RoadGraph.side_hw(e, i, float(d), hw)
	var lo: float = -(l_hw - 1.65)
	var hi: float = r_hw - 1.65
	if RoadGraph.e_type[e] == RoadGraph.HIGHWAY and not RoadGraph.divided(e):
		lo = maxf(lo, 2.15)  # undivided highway has a concrete median barrier along centerline (x = 0)
	if lo > hi:
		var mid: float = (lo + hi) * 0.5
		return Vector2(mid, mid)
	return Vector2(lo, hi)


## Compute normal lane offset and candidate left/right overtake offsets on (e, i, d).
static func _lane_plan(e: int, i: int, d: int) -> Dictionary:
	var base_off: float = RoadGraph.lane_offset(e, i, d)
	var bounds: Vector2 = _lane_bounds(e, i, d)
	var lo: float = bounds.x
	var hi: float = bounds.y

	var want_left: float
	if RoadGraph.e_type[e] == RoadGraph.HIGHWAY and not RoadGraph.divided(e):
		want_left = base_off - 3.6  # inner fast lane on our side of the Jersey median
	else:
		var opp_off: float = -RoadGraph.lane_offset(e, i, -d)
		if opp_off < base_off - 2.6 and opp_off >= lo:
			want_left = opp_off
		else:
			want_left = base_off - 3.6
	var left_off: float = clampf(want_left, lo, hi)
	var left_ok: bool = (base_off - left_off) >= PASS_MIN_SEP

	var right_off: float = clampf(base_off + 3.4, lo, hi)
	var right_ok: bool = (right_off - base_off) >= PASS_MIN_SEP
	return {
		"base": base_off, "lo": lo, "hi": hi,
		"left_off": left_off, "left_ok": left_ok,
		"right_off": right_off, "right_ok": right_ok,
	}


## Build local route corridor from ~20 m behind to ~136 m ahead of the car for traffic projection.
func _build_corridor(wpos: Vector3) -> Dictionary:
	var c_pts := PackedVector3Array()
	var pts0: PackedVector3Array = RoadGraph.e_pts[edge]
	# Collect samples behind current idx (oldest -> idx - dir)
	var back_pts := PackedVector3Array()
	var bi: int = idx - dir
	for _b: int in CORRIDOR_BACK:
		if bi >= 0 and bi < pts0.size():
			back_pts.append(pts0[bi])
			bi -= dir
		else:
			break
	if back_pts.size() < CORRIDOR_BACK:
		var anchor: Vector3 = back_pts[back_pts.size() - 1] if not back_pts.is_empty() else pts0[idx]
		var b_fwd: Vector3 = RoadGraph.tangent(edge, clampi(idx, 0, pts0.size() - 1)) * float(dir)
		b_fwd.y = 0.0
		if b_fwd.length_squared() > 1e-4:
			b_fwd = b_fwd.normalized()
			var need: int = CORRIDOR_BACK - back_pts.size()
			for k: int in range(1, need + 1):
				back_pts.append(anchor - b_fwd * (4.0 * float(k)))
	for k: int in range(back_pts.size() - 1, -1, -1):
		c_pts.append(back_pts[k])

	# Collect forward samples from idx across junctions
	var fwd_pts: PackedVector3Array = route_points(CORRIDOR_AHEAD)
	for p: Vector3 in fwd_pts:
		c_pts.append(p)

	var n: int = c_pts.size()
	var c_s := PackedFloat32Array()
	var c_fwd := PackedVector3Array()
	var c_rt := PackedVector3Array()
	c_s.resize(n)
	c_fwd.resize(n)
	c_rt.resize(n)
	if n < 2:
		return {"pts": c_pts, "s": c_s, "fwd": c_fwd, "rt": c_rt, "my_lat": 0.0}

	c_s[0] = 0.0
	for k: int in range(1, n):
		c_s[k] = c_s[k - 1] + Vector2(c_pts[k].x - c_pts[k - 1].x, c_pts[k].z - c_pts[k - 1].z).length()
	for k: int in n:
		var p_a: Vector3 = c_pts[maxi(k - 1, 0)]
		var p_b: Vector3 = c_pts[mini(k + 1, n - 1)]
		var f := Vector3(p_b.x - p_a.x, 0.0, p_b.z - p_a.z)
		if f.length_squared() > 1e-6:
			f = f.normalized()
		else:
			f = Vector3.FORWARD
		c_fwd[k] = f
		c_rt[k] = f.cross(Vector3.UP)

	# Project car onto corridor to zero s=0 at car's longitudinal position and measure current lateral offset.
	var my_proj: Vector3 = _project_onto_corridor(wpos, c_pts, c_s, c_rt)
	var s_car: float = my_proj.x
	var my_lat: float = my_proj.y
	for k: int in n:
		c_s[k] -= s_car
	return {"pts": c_pts, "s": c_s, "fwd": c_fwd, "rt": c_rt, "my_lat": my_lat}


## Returns Vector3(along_s, lat, horiz_dist) of point `p` projected onto the corridor, or Vector3(0, 0, 1e9) if empty.
static func _project_onto_corridor(p: Vector3, c_pts: PackedVector3Array, c_s: PackedFloat32Array, c_rt: PackedVector3Array) -> Vector3:
	var n: int = c_pts.size()
	if n < 2:
		return Vector3(0.0, 0.0, 1e9)
	var best_d2: float = 1e18
	var best_k: int = 0
	var best_u: float = 0.0
	var best_proj: Vector3 = c_pts[0]
	for k: int in n - 1:
		var a: Vector3 = c_pts[k]
		var b: Vector3 = c_pts[k + 1]
		var abx: float = b.x - a.x
		var abz: float = b.z - a.z
		var len2: float = abx * abx + abz * abz
		var u: float = clampf(((p.x - a.x) * abx + (p.z - a.z) * abz) / maxf(len2, 1e-6), 0.0, 1.0)
		var qx: float = a.x + abx * u
		var qz: float = a.z + abz * u
		var dx: float = p.x - qx
		var dz: float = p.z - qz
		var d2: float = dx * dx + dz * dz
		if d2 < best_d2:
			best_d2 = d2
			best_k = k
			best_u = u
			best_proj = Vector3(qx, lerpf(a.y, b.y, u), qz)
	if absf(p.y - best_proj.y) > 4.5:
		return Vector3(0.0, 0.0, 1e9)
	var rt: Vector3 = c_rt[best_k]
	var along: float = lerpf(c_s[best_k], c_s[best_k + 1], best_u)
	var lat: float = (p.x - best_proj.x) * rt.x + (p.z - best_proj.z) * rt.z
	return Vector3(along, lat, sqrt(best_d2))


## Scan traffic ahead, manage overtake lane_shift, and return safe speed cap (m/s).
func _update_traffic(car: Car, wpos: Vector3, dt: float) -> float:
	var all_pos: PackedVector3Array = _get_traffic_positions(car)
	var near_pos := PackedVector3Array()
	var near_sq: float = 145.0 * 145.0
	for tp: Vector3 in all_pos:
		if absf(tp.y - wpos.y) <= 5.0 and tp.distance_squared_to(wpos) <= near_sq:
			near_pos.append(tp)

	if near_pos.is_empty():
		_prev_traffic = all_pos
		_has_prev_traffic = true
		_overtake_hold = maxf(_overtake_hold - dt, 0.0)
		if _overtake_hold <= 0.0:
			overtake_side = 0
		lane_shift = move_toward(lane_shift, 0.0, LANE_SLEW_MPS * dt)
		return 1e3

	var cor: Dictionary = _build_corridor(wpos)
	var c_pts: PackedVector3Array = cor["pts"]
	var c_s: PackedFloat32Array = cor["s"]
	var c_fwd: PackedVector3Array = cor["fwd"]
	var c_rt: PackedVector3Array = cor["rt"]
	var my_lat: float = cor["my_lat"]
	var look_ahead: float = clampf(maxf(LOOK_AHEAD_MIN, car.speed * 1.65), LOOK_AHEAD_MIN, LOOK_AHEAD_MAX)

	# Project nearby traffic cars into route coordinates: {along, lat, vel, oncoming}
	var obs_list: Array[Dictionary] = []
	for tp: Vector3 in near_pos:
		var pr: Vector3 = _project_onto_corridor(tp, c_pts, c_s, c_rt)
		if pr.z > 16.0 or pr.x < -18.0 or pr.x > 135.0:
			continue
		var vel_along: float = 0.0
		var has_vel: bool = false
		if _has_prev_traffic:
			var best_q_d2: float = 2.5 * 2.5
			var best_q: Vector3 = Vector3.ZERO
			for q: Vector3 in _prev_traffic:
				var qd2: float = tp.distance_squared_to(q)
				if qd2 < best_q_d2:
					best_q_d2 = qd2
					best_q = q
					has_vel = true
			if has_vel:
				# Find tangent nearest this obstacle's along_s
				var fwd_at: Vector3 = c_fwd[0]
				for k: int in c_s.size():
					if c_s[k] >= pr.x:
						fwd_at = c_fwd[k]
						break
				var vel_w: Vector3 = (tp - best_q) / dt
				vel_along = vel_w.x * fwd_at.x + vel_w.z * fwd_at.z
		obs_list.append({
			"along": pr.x,
			"lat": pr.y,
			"vel": vel_along,
			"oncoming": has_vel and vel_along < -2.0,
		})

	_prev_traffic = all_pos
	_has_prev_traffic = true

	var plan: Dictionary = _lane_plan(edge, idx, dir)
	var base_off: float = plan["base"]
	var left_off: float = plan["left_off"]
	var left_ok: bool = plan["left_ok"]
	var right_off: float = plan["right_off"]
	var right_ok: bool = plan["right_ok"]

	# Find closest blocker ahead in our normal lane (or directly in our current path)
	var norm_blocker: Dictionary = {}
	var best_norm_s: float = 1e9
	for obs: Dictionary in obs_list:
		var s: float = obs["along"]
		var lat: float = obs["lat"]
		if s > -1.0 and s < look_ahead and absf(lat - base_off) < LANE_HALF:
			if s < best_norm_s:
				best_norm_s = s
				norm_blocker = obs

	var path_blocker: Dictionary = {}
	var best_path_s: float = 1e9
	for obs: Dictionary in obs_list:
		var s: float = obs["along"]
		var lat: float = obs["lat"]
		if s > 0.0 and s < look_ahead and absf(lat - my_lat) < LANE_HALF:
			if s < best_path_s:
				best_path_s = s
				path_blocker = obs

	var overtake_ahead: float = maxf(look_ahead + 25.0, 75.0)
	var left_clear: bool = left_ok and _is_lane_clear(obs_list, left_off, -12.0, overtake_ahead, 130.0)
	var right_clear: bool = right_ok and _is_lane_clear(obs_list, right_off, -12.0, overtake_ahead, 130.0)
	var normal_return_clear: bool = _is_lane_clear(obs_list, base_off, -13.0, maxf(30.0, car.speed * 1.1), 90.0)
	var sharp_ahead: bool = junction_cap() < 16.0

	_overtake_hold = maxf(_overtake_hold - dt, 0.0)
	if overtake_side == 0:
		var blk: Dictionary = norm_blocker if not norm_blocker.is_empty() else path_blocker
		if not blk.is_empty() and not sharp_ahead:
			var blk_lat: float = blk["lat"]
			if left_clear and absf(left_off - blk_lat) >= PASS_MIN_SEP:
				overtake_side = -1
				_overtake_hold = 1.1
			elif right_clear and absf(right_off - blk_lat) >= PASS_MIN_SEP:
				overtake_side = 1
				_overtake_hold = 1.1
	else:
		var pass_ok: bool = left_ok if overtake_side < 0 else right_ok
		var pass_off: float = left_off if overtake_side < 0 else right_off
		var pass_blocked_ahead: bool = not _is_lane_clear(obs_list, pass_off, 0.0, maxf(look_ahead, 55.0), 125.0)
		var normal_side_clear: bool = _is_lane_clear(obs_list, base_off, -10.0, 18.0, 60.0)
		if (not pass_ok or pass_blocked_ahead) and normal_side_clear:
			overtake_side = 0
			_overtake_hold = 0.0
		elif _overtake_hold <= 0.0 and norm_blocker.is_empty() and normal_return_clear:
			overtake_side = 0

	var want_shift: float = 0.0
	if overtake_side < 0:
		want_shift = left_off - base_off
	elif overtake_side > 0:
		want_shift = right_off - base_off
	lane_shift = move_toward(lane_shift, want_shift, LANE_SLEW_MPS * dt)
	var target_lat: float = clampf(base_off + lane_shift, plan["lo"], plan["hi"])

	# Braking safety net: never plow into any vehicle in our target lane or immediate swept body path.
	var v_cap: float = 1e3
	for obs: Dictionary in obs_list:
		var s: float = obs["along"]
		if s <= 0.0 or s > look_ahead + 15.0:
			continue
		var lat: float = obs["lat"]
		var in_target: bool = absf(lat - target_lat) < LANE_HALF + 0.1
		var in_body: bool = absf(lat - my_lat) < LANE_HALF - 0.05
		if not in_target and not in_body:
			continue
		# While actively swinging out into a clear pass lane, allow carrying speed past 26 m,
		# but brake hard if we haven't cleared laterally inside 26 m.
		if not in_target and overtake_side != 0 and s > 26.0:
			continue
		var gap: float = maxf(s - STOP_GAP, 0.0)
		var lead_v: float = 0.0 if obs["oncoming"] else maxf(float(obs["vel"]), 0.0)
		var safe_v: float = sqrt(lead_v * lead_v + 2.0 * 8.0 * gap)
		if gap < 5.0:
			safe_v = minf(safe_v, lead_v * clampf(gap / 5.0, 0.0, 1.0))
		if gap <= 1.0:
			safe_v = 0.0
		v_cap = minf(v_cap, safe_v)
	return v_cap


static func _is_lane_clear(obs_list: Array[Dictionary], lane_lat: float, min_s: float, max_s: float, oncoming_s: float) -> bool:
	for obs: Dictionary in obs_list:
		var lat: float = obs["lat"]
		if absf(lat - lane_lat) >= LANE_HALF + 0.25:
			continue
		var s: float = obs["along"]
		var hi_s: float = oncoming_s if obs["oncoming"] else max_s
		if s > min_s and s < hi_s:
			return false
	return true


func _pick_next_edge(cur_fwd: Vector3) -> void:
	var nx: Vector3i = _next_edge(cur_fwd)
	edge = nx.x
	dir = nx.y
	idx = nx.z


## The edge the car takes at the node ahead: the best-aligned one. Vector3i(edge, dir, first idx).
func _next_edge(cur_fwd: Vector3) -> Vector3i:
	return _next_edge_from(edge, dir, cur_fwd)


static func _next_edge_from(from_e: int, from_d: int, cur_fwd: Vector3) -> Vector3i:
	var node: int = RoadGraph.e_b[from_e] if from_d > 0 else RoadGraph.e_a[from_e]
	var candidates: PackedInt32Array = RoadGraph.node_edges[node]
	var best_e: int = from_e
	var best_d: int = -from_d
	var best_dot: float = -2.0
	for ce: int in candidates:
		if ce == from_e and candidates.size() > 1:
			continue
		var c_dir: int = 1 if RoadGraph.e_a[ce] == node else -1
		var d: float = cur_fwd.dot(_start_fwd(ce, c_dir))
		var far: int = RoadGraph.e_b[ce] if c_dir > 0 else RoadGraph.e_a[ce]
		if RoadGraph.node_edges[far].size() < 2:
			d -= 3.0  # a dead end (OSM cut at the map edge) only when nothing else leaves the node
		if d > best_dot:
			best_dot = d
			best_e = ce
			best_d = c_dir
	return Vector3i(best_e, best_d, 1 if best_d > 0 else RoadGraph.e_pts[best_e].size() - 2)


## The next `count` route samples from the car's index on, carried across nodes the way the car will drive them.
func route_points(count: int) -> PackedVector3Array:
	var out := PackedVector3Array()
	var e: int = edge
	var d: int = dir
	var i: int = idx
	for _hop: int in 8:
		var pts: PackedVector3Array = RoadGraph.e_pts[e]
		while i >= 0 and i < pts.size() and out.size() < count:
			out.append(pts[i])
			i += d
		if out.size() >= count:
			break
		var end_i: int = pts.size() - 1 if d > 0 else 0
		var nx: Vector3i = _next_edge_from(e, d, RoadGraph.tangent(e, end_i) * d)
		e = nx.x
		d = nx.y
		i = nx.z
	return out


static func _start_fwd(e: int, d: int) -> Vector3:
	var c_i: int = 1 if d > 0 else RoadGraph.e_pts[e].size() - 2
	return RoadGraph.tangent(e, clampi(c_i, 0, RoadGraph.e_pts[e].size() - 1)) * d


## Point dist_m ahead along the route, carried across the node onto the edge the car will take.
func _ahead_pos(dist_m: float) -> Vector3:
	return _ahead(dist_m)[0]


## [world point, edge, index, dir] dist_m along the route from the car's index (across up to 8 nodes).
func _ahead(dist_m: float) -> Array:
	var e: int = edge
	var d: int = dir
	var i: int = idx
	var left: float = dist_m
	for _hop: int in 8:
		var pts: PackedVector3Array = RoadGraph.e_pts[e]
		var step_m: float = maxf(RoadGraph.e_step[e], 1.0)
		var room: float = float(pts.size() - 1 - i if d > 0 else i) * step_m
		if left <= room:
			var j: int = clampi(i + d * roundi(left / step_m), 0, pts.size() - 1)
			return [pts[j], e, j, d]
		left -= room
		var end_i: int = pts.size() - 1 if d > 0 else 0
		var nx: Vector3i = _next_edge_from(e, d, RoadGraph.tangent(e, end_i) * d)
		e = nx.x
		d = nx.y
		i = nx.z
	return [RoadGraph.e_pts[e][i], e, i, d]


## Highest speed (m/s) from which the car can still brake (6 m/s^2) into the turn at the node ahead, taken as an arc
## of ~20 m. A straight continuation (or a node far away) does not limit.
func junction_cap() -> float:
	var pts: PackedVector3Array = RoadGraph.e_pts[edge]
	var end_i: int = pts.size() - 1 if dir > 0 else 0
	var dist: float = absf(end_i - idx) * RoadGraph.e_step[edge]
	if dist > 260.0:
		return 1e3
	var fwd: Vector3 = RoadGraph.tangent(edge, end_i) * dir
	var nx: Vector3i = _next_edge(fwd)
	fwd.y = 0.0
	var nf: Vector3 = _start_fwd(nx.x, nx.y)
	nf.y = 0.0
	if fwd.length_squared() < 1e-6 or nf.length_squared() < 1e-6:
		return 1e3
	var turn: float = acos(clampf(fwd.normalized().dot(nf.normalized()), -1.0, 1.0))
	if turn < 0.08:
		return 1e3
	var v_turn: float = sqrt(1.05 * 9.81 * 20.0 / turn)
	return sqrt(v_turn * v_turn + 2.0 * 6.0 * dist)


## Highest speed (m/s) from road class along the next ~320 m (braking early for slower classes)
## and every bend along the route: v(r) = sqrt(lat_g * g * r) at the bend, reached at 6 m/s^2 braking.
func _target_speed(_cur_speed: float, sport: bool = false) -> float:
	var pts := PackedVector3Array()
	var pt_types := PackedInt32Array()
	var e: int = edge
	var d: int = dir
	var i: int = idx
	for _hop: int in 8:
		var epts: PackedVector3Array = RoadGraph.e_pts[e]
		var et: int = RoadGraph.e_type[e]
		while i >= 0 and i < epts.size() and pts.size() < 80:
			pts.append(epts[i])
			pt_types.append(et)
			i += d
		if pts.size() >= 80:
			break
		var end_i: int = epts.size() - 1 if d > 0 else 0
		var nx: Vector3i = _next_edge_from(e, d, RoadGraph.tangent(e, end_i) * d)
		e = nx.x
		d = nx.y
		i = nx.z

	var v_max: float = road_speed_kmh(RoadGraph.e_type[edge], sport) / 3.6
	var lat_g: float = 0.98 if sport else 0.85
	var s: float = 0.0
	for k: int in range(1, pts.size()):
		s += Vector2(pts[k].x - pts[k - 1].x, pts[k].z - pts[k - 1].z).length()
		var v_class: float = road_speed_kmh(pt_types[k], sport) / 3.6
		if v_class < v_max:
			v_max = minf(v_max, sqrt(v_class * v_class + 2.0 * 6.0 * maxf(s - 8.0, 0.0)))
		if k < 5 or k + 5 >= pts.size():
			continue
		var a := Vector2(pts[k].x - pts[k - 5].x, pts[k].z - pts[k - 5].z)
		var b := Vector2(pts[k + 5].x - pts[k].x, pts[k + 5].z - pts[k].z)
		var ang: float = absf(a.angle_to(b))
		if ang < 0.02:
			continue
		var r: float = (a.length() + b.length()) * 0.5 / ang
		v_max = minf(v_max, sqrt(lat_g * 9.81 * r + 2.0 * 6.0 * maxf(s - 10.0, 0.0)))
	return minf(maxf(v_max, 36.0 / 3.6), max_speed)
