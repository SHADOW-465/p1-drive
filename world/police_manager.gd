class_name PoliceManager
extends Node3D
## GTA-style wanted system: heat is the star count 0..5, driven by crime points.
## - Crimes add `wanted` points: speeding > 180 km/h for 4 s in CITY zone, hitting traffic or pedestrians, ramming a cruiser,
##   plus a slow trickle while cruisers are on you. Stars are the thresholds in STAR_AT. --heat=N forces a level.
## - Cruiser count grows with stars (CRUISERS_AT, capped 2 on low/medium, 3 on high) via shared MultiMeshInstance3D
## - Busted: cruiser < 12 m and player < 12 km/h for 3 s -> fine $500*heat, respawn, heat 0
## - Escaped: all cruisers > 280 m for 12 s -> heat 0, despawn, bonus $500*heat

signal heat_changed(new_heat: int)
signal busted(heat_level: int, fine_amount: int)
signal escaped(heat_level: int, bonus_amount: int)

const MAX_HEAT: int = 5
const STAR_AT: PackedFloat32Array = [20.0, 60.0, 120.0, 200.0, 320.0]  ## wanted points that give star 1..5
const CRUISERS_AT: PackedInt32Array = [1, 2, 2, 3, 3]
const CRIME_SPEEDING: float = 25.0
const CRIME_TRAFFIC: float = 22.0
const CRIME_PED: float = 45.0
const CRIME_RAM: float = 35.0
const CHASE_PTS_PER_S: float = 1.2  ## pressure while a cruiser is within CHASE_NEAR
const CHASE_NEAR: float = 140.0
const CRIME_COOL_S: float = 2.0
const CRIME_HIT_DROP: float = 5.0  ## m/s lost in one physics tick that counts as a collision
const CRIME_HIT_R: float = 6.0
const RAM_MAX_DV: float = 9.0  ## m/s cap on the speed a cruiser hit adds to the player
const RAM_SHARE: float = 0.5
const ROADBLOCK_HEAT: int = 4  ## from this many stars, parked cruisers block the road ahead
const ROADBLOCK_EVERY: float = 25.0
const ROADBLOCK_AHEAD: Vector2 = Vector2(250.0, 350.0)  ## metres along the player's carriageway
const ROADBLOCK_CARS: int = 2
const STUCK_DROP_DIST: float = 40.0  ## a stuck cruiser further than this is despawned and respawned behind the player
const MAX_CRUISERS: int = 3
const MEDIUM_MAX_CRUISERS: int = 2
const SPEED_LIMIT_KMH: float = 180.0
const SPEED_TRIGGER_S: float = 4.0
const RAM_COOLDOWN_S: float = 4.0
const BUST_DIST: float = 12.0
const BUST_SPEED_KMH: float = 12.0
const BUST_TIME: float = 3.0
const ESCAPE_DIST: float = 280.0
const ESCAPE_TIME: float = 12.0  ## at 1 star; +3 s per extra star (_escape_needed)
const SPAWN_MIN: float = 55.0
const SPAWN_MAX: float = 135.0
const MIN_SPAWN_SEP: float = 18.0
const BANNER_TIME: float = 4.5
const GRACE_TIME: float = 2.5
const FINE_PER_HEAT: int = 500

var car: Node3D = null
var traffic: TrafficManager = null
var peds: PedestrianCrowd = null
var respawn_cb: Callable = Callable()

var heat: int = 0
var bust_timer: float = 0.0
var escape_timer: float = 0.0
var speeding_timer: float = 0.0
var chase_timer: float = 0.0
var wanted: float = 0.0
var banner_text: String = ""
var banner_kind: String = ""  # "busted" | "escaped" | ""
var banner_left: float = 0.0
var last_fine: int = 0
var last_bonus: int = 0
var busted_count: int = 0
var escaped_count: int = 0

var _cruiser_mmi: MultiMeshInstance3D = null
var _cruisers: Array[PoliceCar] = []
var _rng: RandomNumberGenerator = RandomNumberGenerator.new()
var _prev_car_w: Vector3 = Vector3.ZERO
var _has_prev_car: bool = false
var _arg_heat_applied: bool = false
var _arg_heat_override: int = -1
var _ram_cool: float = 0.0
var _grace_timer: float = 0.0
var _spawn_cool: float = 0.0
var _flash_t: float = 0.0
var _prev_speed: float = 0.0
var _crime_cool: float = 0.0
var _roadblock: Array[PoliceCar] = []  ## parked across the road ahead; no AI, just bodies
var _roadblock_cool: float = 0.0


func _ready() -> void:
	_rng.seed = 0x504F4C49
	_init_multimesh()
	Origin.shifted.connect(_on_origin_shift)
	Settings.settings_changed.connect(reconfigure)
	reconfigure()
	var arg_h: String = Settings.arg_value("--heat", "")
	if arg_h != "":
		_arg_heat_override = clampi(int(arg_h), 0, MAX_HEAT)


func _exit_tree() -> void:
	if Origin.shifted.is_connected(_on_origin_shift):
		Origin.shifted.disconnect(_on_origin_shift)
	if Settings.settings_changed.is_connected(reconfigure):
		Settings.settings_changed.disconnect(reconfigure)


func _init_multimesh() -> void:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = false
	mm.instance_count = MAX_CRUISERS + ROADBLOCK_CARS
	mm.visible_instance_count = 0
	mm.mesh = PoliceCar.real_mesh()

	_cruiser_mmi = MultiMeshInstance3D.new()
	_cruiser_mmi.name = "PoliceCruisers"
	_cruiser_mmi.multimesh = mm
	_cruiser_mmi.visible = false
	_cruiser_mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_cruiser_mmi.custom_aabb = AABB(Vector3(-2600.0, -1000.0, -2600.0), Vector3(5200.0, 2000.0, 5200.0))
	add_child(_cruiser_mmi)


func _want_cruisers() -> int:
	return mini(CRUISERS_AT[clampi(heat - 1, 0, CRUISERS_AT.size() - 1)], _max_cruisers())


func _escape_needed() -> float:
	return ESCAPE_TIME + 3.0 * float(maxi(heat - 1, 0))


func add_crime(points: float) -> void:
	wanted += points
	var lvl: int = 0
	for t: float in STAR_AT:
		if wanted >= t:
			lvl += 1
	if lvl > heat:
		set_heat(lvl, false)


func _max_cruisers() -> int:
	return MAX_CRUISERS if Settings.is_high() else MEDIUM_MAX_CRUISERS


func reconfigure() -> void:
	if _cruiser_mmi == null:
		return
	_cruiser_mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if Settings.is_high() else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var lim: int = _max_cruisers()
	while _cruisers.size() > lim:
		var old: PoliceCar = _cruisers.pop_back()
		if is_instance_valid(old):
			old.queue_free()
	_sync_multimesh()


func active_count() -> int:
	return _cruisers.size()


func active_world_positions() -> PackedVector3Array:
	var out := PackedVector3Array()
	for pc: PoliceCar in _cruisers:
		if is_instance_valid(pc):
			out.append(pc.world_pos)
	return out


func bust_progress() -> float:
	return clampf(bust_timer / BUST_TIME, 0.0, 1.0)


func escape_progress() -> float:
	return clampf(escape_timer / _escape_needed(), 0.0, 1.0)


func is_city_zone(wpos: Vector3, edge_i: int = -1) -> bool:
	var w: PackedFloat32Array = TerrainFn.biome_weights(wpos.x, wpos.z)
	if w.size() > TerrainFn.CITY and w[TerrainFn.CITY] >= 0.25:
		return true
	if edge_i >= 0 and edge_i < RoadGraph.e_type.size() and RoadGraph.e_type[edge_i] == RoadGraph.CITY:
		return true
	return false


func set_heat(level: int, set_points: bool = true) -> void:
	var clamped: int = clampi(level, 0, MAX_HEAT)
	if clamped == 0:
		clear_chase()
		return
	var changed: bool = clamped != heat
	heat = clamped
	if set_points:
		wanted = maxf(wanted, STAR_AT[clamped - 1])
	chase_timer = 0.0
	speeding_timer = 0.0
	if changed:
		heat_changed.emit(heat)
	# Trim excess cruisers if heat lowered
	while _cruisers.size() > _want_cruisers():
		var old: PoliceCar = _cruisers.pop_back()
		if is_instance_valid(old):
			old.queue_free()
	_sync_multimesh()


func clear_chase() -> void:
	var had_heat: bool = heat > 0
	heat = 0
	wanted = 0.0
	bust_timer = 0.0
	escape_timer = 0.0
	speeding_timer = 0.0
	chase_timer = 0.0
	_ram_cool = 0.0
	_despawn_all()
	if had_heat:
		heat_changed.emit(0)


func _despawn_all() -> void:
	for pc: PoliceCar in _cruisers + _roadblock:
		if is_instance_valid(pc):
			pc.queue_free()
	_cruisers.clear()
	_roadblock.clear()
	_roadblock_cool = 0.0
	_sync_multimesh()


func _on_origin_shift(d: Vector3) -> void:
	for pc: PoliceCar in _cruisers + _roadblock:
		if is_instance_valid(pc):
			pc.apply_origin_shift(d)
	_sync_multimesh()


func _process(dt: float) -> void:
	if banner_left > 0.0:
		banner_left = maxf(banner_left - dt, 0.0)
	if not _cruisers.is_empty():
		_flash_t += dt
		PoliceCar.update_lightbar_flash(_flash_t)


func _physics_process(dt: float) -> void:
	if car == null or not is_instance_valid(car) or RoadGraph.e_pts.is_empty():
		return
	if not Settings.police_enabled:
		if heat > 0 or not _cruisers.is_empty():
			clear_chase()
		return
	if car is RigidBody3D and (car as RigidBody3D).freeze:
		return

	var player_w: Vector3 = Origin.to_world(car.global_position)
	var player_fwd: Vector3 = -car.global_basis.z
	player_fwd.y = 0.0
	if player_fwd.length_squared() < 1e-4:
		player_fwd = Vector3.FORWARD
	else:
		player_fwd = player_fwd.normalized()

	var player_speed: float = 0.0
	var player_kmh: float = 0.0
	if car is Car:
		var pc_car: Car = car as Car
		player_speed = absf(pc_car.speed)
		player_kmh = pc_car.speed_kmh
	elif car is RigidBody3D:
		player_speed = (car as RigidBody3D).linear_velocity.length()
		player_kmh = player_speed * 3.6
	elif _has_prev_car and dt > 1e-4:
		var dp: Vector3 = player_w - _prev_car_w
		if dp.length() < 80.0:
			player_speed = dp.length() / dt
			player_kmh = player_speed * 3.6
	_prev_car_w = player_w
	_has_prev_car = true

	# Snap player onto RoadGraph once per tick
	var p_edge: int = -1
	var p_idx: int = 0
	var p_snap: Dictionary = RoadGraph.nearest_point(player_w, 80.0)
	if p_snap.is_empty():
		p_snap = GpsRoute._snap_xz(Vector2(player_w.x, player_w.z), 300.0)
	if not p_snap.is_empty():
		p_edge = int(p_snap["edge"])
		p_idx = int(p_snap["i"])

	# Apply CLI --heat=<N> once after car unfreezes
	if not _arg_heat_applied and _arg_heat_override > 0:
		_arg_heat_applied = true
		set_heat(_arg_heat_override)

	if _grace_timer > 0.0:
		_grace_timer = maxf(_grace_timer - dt, 0.0)
	if _ram_cool > 0.0:
		_ram_cool = maxf(_ram_cool - dt, 0.0)
	_crime_cool = maxf(_crime_cool - dt, 0.0)
	_detect_collision_crime(player_w, player_speed)

	# Heat 0: check speeding > 180 km/h for 4 s in CITY zone
	if heat == 0:
		if _grace_timer <= 0.0 and player_kmh > SPEED_LIMIT_KMH and is_city_zone(player_w, p_edge):
			speeding_timer += dt
			if speeding_timer >= SPEED_TRIGGER_S:
				speeding_timer = 0.0
				add_crime(CRIME_SPEEDING)
		else:
			speeding_timer = maxf(speeding_timer - dt * 1.5, 0.0)
		return

	# Ensure target cruiser count (1..2 on low/medium, 1..3 on high) unless currently escaping
	var want_cruisers: int = _want_cruisers()
	if _cruisers.size() < want_cruisers and escape_timer <= 0.0:
		_spawn_cool -= dt
		if _spawn_cool <= 0.0:
			var spawned: bool = _spawn_cruiser(player_w, player_fwd, player_speed, p_edge, p_idx)
			_spawn_cool = 0.25 if spawned else 0.75

	# Compute min distance to active cruisers before stepping (determines evade/search mode)
	var min_dist: float = 1e9
	for pc: PoliceCar in _cruisers:
		if is_instance_valid(pc):
			min_dist = minf(min_dist, pc.world_pos.distance_to(player_w))
	var evading: bool = not _cruisers.is_empty() and min_dist > ESCAPE_DIST

	# Step each cruiser
	var ram_hit: bool = false
	min_dist = 1e9
	for pc: PoliceCar in _cruisers:
		if not is_instance_valid(pc):
			continue
		if pc.step(dt, player_w, player_fwd, player_speed, p_edge, p_idx, heat, evading, _cruisers):
			ram_hit = true
		if pc.hit_dv > 0.0 and car is RigidBody3D:
			# Real contact: the cruiser transfers part of its closing speed to the player (capped: a shove, not a launch)
			var body := car as RigidBody3D
			body.apply_central_impulse(pc.hit_dir * body.mass * minf(pc.hit_dv, RAM_MAX_DV) * RAM_SHARE)
		min_dist = minf(min_dist, pc.world_pos.distance_to(player_w))

	_update_roadblock(dt, player_w, player_fwd, p_edge, p_idx, evading)

	# Stuck cruisers are replaced out of sight instead of teleporting back onto the road in view.
	for k: int in range(_cruisers.size() - 1, -1, -1):
		var sc: PoliceCar = _cruisers[k]
		if is_instance_valid(sc) and sc.wants_respawn and sc.world_pos.distance_to(player_w) > STUCK_DROP_DIST:
			_cruisers.remove_at(k)
			sc.queue_free()
	_sync_multimesh()

	# Wanted points: ramming a cruiser is a crime, and being chased slowly raises the pressure.
	if not evading:
		if min_dist < CHASE_NEAR:
			add_crime(CHASE_PTS_PER_S * dt)
		if ram_hit and _ram_cool <= 0.0:
			_ram_cool = RAM_COOLDOWN_S
			add_crime(CRIME_RAM)

	# Busted check: any cruiser < 12 m and player < 12 km/h for 3 s
	if not _cruisers.is_empty() and min_dist < BUST_DIST and player_kmh < BUST_SPEED_KMH:
		bust_timer += dt
		if bust_timer >= BUST_TIME:
			_trigger_busted()
			return
	else:
		bust_timer = maxf(bust_timer - dt * 2.0, 0.0)

	# Escaped check: all cruisers > 280 m for 12 s
	if not _cruisers.is_empty() and min_dist > ESCAPE_DIST:
		escape_timer += dt
		if escape_timer >= _escape_needed():
			_trigger_escaped()
			return
	else:
		escape_timer = maxf(escape_timer - dt * 2.0, 0.0)


## A sharp speed drop with traffic or a pedestrian right at the car counts as hitting them.
func _detect_collision_crime(player_w: Vector3, player_speed: float) -> void:
	var dropped: bool = _prev_speed - player_speed > CRIME_HIT_DROP
	_prev_speed = player_speed
	if not dropped or _crime_cool > 0.0 or _grace_timer > 0.0:
		return
	var r2: float = CRIME_HIT_R * CRIME_HIT_R
	if peds != null:
		for p: Vector3 in peds.active_world_positions():
			if p.distance_squared_to(player_w) < r2:
				_crime_cool = CRIME_COOL_S
				add_crime(CRIME_PED)
				return
	if traffic != null:
		for p: Vector3 in traffic.active_world_positions():
			if p.distance_squared_to(player_w) < r2:
				_crime_cool = CRIME_COOL_S
				add_crime(CRIME_TRAFFIC)
				return


func _trigger_busted() -> void:
	var prev_heat: int = heat
	var fine: int = FINE_PER_HEAT * prev_heat
	var paid: int = mini(fine, Wallet.cash)
	if paid > 0:
		Wallet.spend(paid)
	last_fine = paid
	busted_count += 1
	banner_text = "BUSTED\n-%s" % Wallet.money(paid) if paid > 0 else "BUSTED"
	banner_kind = "busted"
	banner_left = BANNER_TIME
	_grace_timer = GRACE_TIME
	clear_chase()
	busted.emit(prev_heat, paid)
	if respawn_cb.is_valid():
		respawn_cb.call()


func _trigger_escaped() -> void:
	var prev_heat: int = heat
	var bonus: int = FINE_PER_HEAT * prev_heat
	Wallet.add_cash(bonus)
	last_bonus = bonus
	escaped_count += 1
	banner_text = "ESCAPED\n+%s" % Wallet.money(bonus)
	banner_kind = "escaped"
	banner_left = BANNER_TIME
	_grace_timer = GRACE_TIME
	clear_chase()
	escaped.emit(prev_heat, bonus)


func _spawn_cruiser(player_w: Vector3, player_fwd: Vector3, player_speed: float, p_edge: int, p_idx: int) -> bool:
	if _cruisers.size() >= _max_cruisers():
		return false
	var min_sq: float = SPAWN_MIN * SPAWN_MIN
	var max_sq: float = SPAWN_MAX * SPAWN_MAX
	var player_driving: bool = player_speed > 4.0 or (car is Car and (car as Car).in_throttle > 0.25)

	# Priority-tiered spawn candidates: Vector3i(edge, idx, dir_sign)
	# Tier 1: Behind on the SAME carriageway (chasing from behind in player's travel direction)
	# Tier 2: Ahead on the SAME carriageway, rolling in the SAME direction (not oncoming!)
	# Tier 3: Behind or alongside on a nearby aligned road
	# Tier 4: Fallback (ahead/oncoming on another road) ONLY if nothing else exists
	var same_behind_cands: Array[Vector3i] = []
	var same_ahead_cands: Array[Vector3i] = []
	var other_behind_cands: Array[Vector3i] = []
	var fallback_cands: Array[Vector3i] = []

	if p_edge >= 0 and p_edge < RoadGraph.e_pts.size() and RoadGraph.e_pts[p_edge].size() >= 4:
		var pi: int = clampi(p_idx, 0, RoadGraph.e_pts[p_edge].size() - 1)
		var p_tan: Vector3 = RoadGraph.tangent(p_edge, pi)
		p_tan.y = 0.0
		var p_dir: int = 1 if (p_tan.x * player_fwd.x + p_tan.z * player_fwd.z) >= 0.0 else -1
		same_behind_cands = _walk_carriageway_cands(p_edge, pi, -p_dir, SPAWN_MIN, SPAWN_MAX, player_w, min_sq, true)
		same_ahead_cands = _walk_carriageway_cands(p_edge, pi, p_dir, SPAWN_MIN, SPAWN_MAX, player_w, min_sq, not player_driving)

	if same_behind_cands.is_empty() and same_ahead_cands.is_empty():
		var tx0: int = floori((player_w.x - SPAWN_MAX) / RoadGraph.TILE)
		var tx1: int = floori((player_w.x + SPAWN_MAX) / RoadGraph.TILE)
		var tz0: int = floori((player_w.z - SPAWN_MAX) / RoadGraph.TILE)
		var tz1: int = floori((player_w.z + SPAWN_MAX) / RoadGraph.TILE)
		var seen: Dictionary[int, bool] = {}

		for tz: int in range(tz0, tz1 + 1):
			for tx: int in range(tx0, tx1 + 1):
				for run: Vector3i in RoadGraph.runs_in_tile(tx, tz):
					var e: int = run.x
					var pts: PackedVector3Array = RoadGraph.e_pts[e]
					if pts.size() < 4:
						continue
					var lo: int = maxi(run.y, 1)
					var hi: int = mini(run.z, pts.size() - 2)
					var k: int = lo
					while k <= hi:
						var code: int = (e << 16) | k
						if not seen.has(code):
							seen[code] = true
							var p: Vector3 = pts[k]
							if absf(p.y - player_w.y) <= 18.0:
								var dsq: float = p.distance_squared_to(player_w)
								if dsq >= min_sq and dsq <= max_sq:
									var rx: float = p.x - player_w.x
									var rz: float = p.z - player_w.z
									var rlen: float = sqrt(rx * rx + rz * rz)
									var tan_c: Vector3 = RoadGraph.tangent(e, k)
									tan_c.y = 0.0
									var tn_c: Vector3 = tan_c.normalized() if tan_c.length_squared() > 1e-4 else player_fwd
									var along_cos: float = (rx * player_fwd.x + rz * player_fwd.z) / maxf(rlen, 1.0)
									if along_cos <= 0.35:
										# Behind or alongside: orient toward player / along player travel
										var d_sign: int = 1 if (tn_c.x * (-rx) + tn_c.z * (-rz)) >= 0.0 else -1
										other_behind_cands.append(Vector3i(e, k, d_sign))
									else:
										# Ahead fallback: orient along player travel when driving, else toward player
										var d_sign: int
										if player_driving:
											d_sign = 1 if (tn_c.x * player_fwd.x + tn_c.z * player_fwd.z) >= 0.0 else -1
										else:
											d_sign = 1 if (tn_c.x * (-rx) + tn_c.z * (-rz)) >= 0.0 else -1
										fallback_cands.append(Vector3i(e, k, d_sign))
						k += 3

	var pool: Array[Vector3i]
	var spawned_ahead: bool = false
	if not same_behind_cands.is_empty():
		pool = same_behind_cands
	elif not same_ahead_cands.is_empty():
		pool = same_ahead_cands
		spawned_ahead = true
	elif not other_behind_cands.is_empty():
		pool = other_behind_cands
	else:
		pool = fallback_cands
		spawned_ahead = true

	if pool.is_empty():
		return false

	# Prefer closer half of behind-carriageway candidates so cruisers enter the chase promptly
	var pick_pool: Array[Vector3i] = pool
	if not spawned_ahead and pool.size() > 6:
		var near_sub: Array[Vector3i] = []
		var near_sq: float = 95.0 * 95.0
		for c: Vector3i in pool:
			if RoadGraph.e_pts[c.x][c.y].distance_squared_to(player_w) <= near_sq:
				near_sub.append(c)
		if near_sub.size() >= 2:
			pick_pool = near_sub

	var sep_sq: float = MIN_SPAWN_SEP * MIN_SPAWN_SEP
	var chosen := Vector3i(-1, -1, 1)
	for _try: int in 20:
		var cand: Vector3i = pick_pool[_rng.randi_range(0, pick_pool.size() - 1)]
		var cp: Vector3 = RoadGraph.e_pts[cand.x][cand.y]
		var too_close: bool = false
		for other: PoliceCar in _cruisers:
			if is_instance_valid(other) and other.world_pos.distance_squared_to(cp) < sep_sq:
				too_close = true
				break
		if not too_close:
			chosen = cand
			break
	if chosen.x < 0:
		# Try the full pool for better separation before giving up
		for cand: Vector3i in pool:
			var cp: Vector3 = RoadGraph.e_pts[cand.x][cand.y]
			var too_close: bool = false
			for other: PoliceCar in _cruisers:
				if is_instance_valid(other) and other.world_pos.distance_squared_to(cp) < sep_sq:
					too_close = true
					break
			if not too_close:
				chosen = cand
				break
	if chosen.x < 0:
		chosen = pool[pool.size() - 1]

	var spawn_e: int = chosen.x
	var spawn_i: int = chosen.y
	var dir_sign: int = chosen.z
	var sp_w: Vector3 = RoadGraph.e_pts[spawn_e][spawn_i]
	var tan_v: Vector3 = RoadGraph.tangent(spawn_e, spawn_i) * float(dir_sign)
	tan_v.y = 0.0
	var sp_fwd: Vector3 = tan_v.normalized() if tan_v.length_squared() > 1e-4 else player_fwd

	var h_i: int = clampi(heat - 1, 0, PoliceCar.HEAT_MAX_SPEED.size() - 1)
	var init_v: float
	if spawned_ahead and player_driving:
		init_v = clampf(maxf(player_speed * 0.80, 20.0), 18.0, PoliceCar.HEAT_MAX_SPEED[h_i] * 0.75)
	elif player_driving:
		# Behind on same carriageway: start with chase momentum so cruiser closes in smoothly
		init_v = clampf(maxf(player_speed * 1.15, 28.0), 24.0, PoliceCar.HEAT_MAX_SPEED[h_i] * 0.85)
	else:
		init_v = 24.0

	var rt_v: Vector3 = RoadGraph.right(spawn_e, spawn_i)
	rt_v.y = 0.0
	if rt_v.length_squared() > 1e-4:
		rt_v = rt_v.normalized()
		var raw_off: float = float(dir_sign) * RoadGraph.lane_offset(spawn_e, spawn_i, dir_sign)
		var is_undivided_hw: bool = RoadGraph.e_type[spawn_e] == RoadGraph.HIGHWAY and not RoadGraph.divided(spawn_e)
		var lo: float = (PoliceCar.MEDIAN_HALF_W + PoliceCar.CAR_HALF_W) if is_undivided_hw else 0.0
		var side: float = 1.0 if raw_off >= 0.0 else -1.0
		var hw: float = RoadGraph.e_width[spawn_e] * 0.5
		var slab_hi: float = RoadGraph.side_hw(spawn_e, spawn_i, side, hw) - PoliceCar.CAR_HALF_W
		var hi: float = maxf(minf(slab_hi, PoliceCar.MAX_LATERAL_M), lo)
		var lane_off: float = side * clampf(absf(raw_off), lo, hi)
		sp_w += rt_v * lane_off

	var pc := PoliceCar.new()
	add_child(pc)
	pc.setup(_cruisers.size(), sp_w, sp_fwd, init_v, spawn_e, spawn_i)
	if car is PhysicsBody3D:
		pc.ignore_body(car as PhysicsBody3D)
	for other: PoliceCar in _cruisers:
		if is_instance_valid(other):
			var ob: PhysicsBody3D = other.get_collider_body()
			var pb: PhysicsBody3D = pc.get_collider_body()
			if ob != null:
				pc.ignore_body(ob)
			if pb != null:
				other.ignore_body(pb)
	if p_edge >= 0 and spawn_e != p_edge:
		pc._repath_to(p_edge, p_idx)
	_cruisers.append(pc)
	_sync_multimesh()
	return true


## Walk along the player's carriageway (and up to 2 aligned continuation edges) in `step_dir`
## (+1 or -1 along `start_e`) collecting spawn points in [min_d, max_d].
## When `face_back_to_start` is true, candidate travel dir points back toward `(start_e, start_i)`
## (behind-player chase or stationary-player intercept); otherwise it points along `step_dir` (rolling ahead).
func _walk_carriageway_cands(start_e: int, start_i: int, step_dir: int, min_d: float, max_d: float, player_w: Vector3, min_sq: float, face_back_to_start: bool) -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	var cur_e: int = start_e
	var cur_i: int = start_i
	var cur_step: int = step_dir
	var acc: float = 0.0
	var visited: Dictionary[int, bool] = {cur_e: true}

	for _hop: int in 3:
		var pts: PackedVector3Array = RoadGraph.e_pts[cur_e]
		var n_pts: int = pts.size()
		if n_pts < 4:
			break
		var step_m: float = maxf(RoadGraph.e_step[cur_e], 0.1)
		var travel_dir: int = -cur_step if face_back_to_start else cur_step
		var k: int = cur_i + cur_step
		while k >= 1 and k <= n_pts - 2:
			acc += step_m
			if acc > max_d:
				return out
			if acc >= min_d and (k % 2 == 0):
				var p: Vector3 = pts[k]
				if absf(p.y - player_w.y) <= 18.0 and p.distance_squared_to(player_w) >= min_sq:
					out.append(Vector3i(cur_e, k, travel_dir))
			k += cur_step

		# Continue onto best-aligned upstream/downstream continuation edge at end node
		var node: int = RoadGraph.e_b[cur_e] if cur_step > 0 else RoadGraph.e_a[cur_e]
		if node < 0 or node >= RoadGraph.node_edges.size():
			break
		var end_i: int = (n_pts - 1) if cur_step > 0 else 0
		var walk_tan: Vector3 = RoadGraph.tangent(cur_e, end_i) * float(cur_step)
		walk_tan.y = 0.0
		if walk_tan.length_squared() < 1e-4:
			break
		walk_tan = walk_tan.normalized()

		var best_e: int = -1
		var best_step: int = 1
		var best_score: float = 0.65
		for ne: int in RoadGraph.node_edges[node]:
			if visited.has(ne) or RoadGraph.e_pts[ne].size() < 4:
				continue
			var n_step: int = 1 if RoadGraph.e_a[ne] == node else -1
			var n_start_i: int = 0 if n_step > 0 else (RoadGraph.e_pts[ne].size() - 1)
			var n_tan: Vector3 = RoadGraph.tangent(ne, n_start_i) * float(n_step)
			n_tan.y = 0.0
			if n_tan.length_squared() < 1e-4:
				continue
			var dot_v: float = walk_tan.dot(n_tan.normalized())
			var sc: float = dot_v + (0.20 if RoadGraph.e_type[ne] == RoadGraph.e_type[cur_e] else 0.0)
			if dot_v > 0.65 and sc > best_score:
				best_score = sc
				best_e = ne
				best_step = n_step
		if best_e < 0:
			break
		visited[best_e] = true
		cur_e = best_e
		cur_step = best_step
		cur_i = 0 if cur_step > 0 else (RoadGraph.e_pts[cur_e].size() - 1)
	return out


## 4+ stars: every ROADBLOCK_EVERY s, park ROADBLOCK_CARS cruisers across the player's lanes ROADBLOCK_AHEAD up the
## carriageway (GTA). Dropped once the player is past it or far away.
func _update_roadblock(dt: float, player_w: Vector3, player_fwd: Vector3, p_edge: int, p_idx: int, evading: bool) -> void:
	for k: int in range(_roadblock.size() - 1, -1, -1):
		var rb: PoliceCar = _roadblock[k]
		var rel: Vector3 = rb.world_pos - player_w
		if rel.length() > 450.0 or (rel.length() > 60.0 and rel.dot(player_fwd) < 0.0):
			_roadblock.remove_at(k)
			rb.queue_free()
	if heat < ROADBLOCK_HEAT or evading or not _roadblock.is_empty() or p_edge < 0:
		return
	_roadblock_cool -= dt
	if _roadblock_cool > 0.0:
		return
	_roadblock_cool = ROADBLOCK_EVERY
	var pi: int = clampi(p_idx, 0, RoadGraph.e_pts[p_edge].size() - 1)
	var p_tan: Vector3 = RoadGraph.tangent(p_edge, pi)
	var p_dir: int = 1 if (p_tan.x * player_fwd.x + p_tan.z * player_fwd.z) >= 0.0 else -1
	var cands: Array[Vector3i] = _walk_carriageway_cands(p_edge, pi, p_dir, ROADBLOCK_AHEAD.x, ROADBLOCK_AHEAD.y, player_w, ROADBLOCK_AHEAD.x * ROADBLOCK_AHEAD.x, false)
	if cands.is_empty():
		return
	var c: Vector3i = cands[0]
	var centre: Vector3 = RoadGraph.e_pts[c.x][c.y]
	var rt: Vector3 = RoadGraph.right(c.x, c.y)
	rt.y = 0.0
	rt = rt.normalized()
	var tan_v: Vector3 = RoadGraph.tangent(c.x, c.y) * float(c.z)
	tan_v.y = 0.0
	var lane: float = float(c.z) * RoadGraph.lane_offset(c.x, c.y, c.z)
	for n: int in ROADBLOCK_CARS:
		var side: float = -1.0 if n == 0 else 1.0
		var pos: Vector3 = centre + rt * (lane + side * 1.7)
		var pc := PoliceCar.new()
		add_child(pc)
		pc.setup(MAX_CRUISERS + n, pos, (rt * side + tan_v.normalized() * 0.35).normalized(), 0.0, c.x, c.y)
		_roadblock.append(pc)


func _sync_multimesh() -> void:
	if _cruiser_mmi == null:
		return
	var mm: MultiMesh = _cruiser_mmi.multimesh
	var vis: int = 0
	var bounds := AABB()
	for pc: PoliceCar in _cruisers + _roadblock:
		if not is_instance_valid(pc) or vis >= MAX_CRUISERS + ROADBLOCK_CARS:
			continue
		mm.set_instance_transform(vis, pc.local_xf)
		var b := AABB(pc.local_xf.origin - Vector3(4.0, 2.0, 4.0), Vector3(8.0, 5.0, 8.0))
		bounds = b if vis == 0 else bounds.merge(b)
		vis += 1
	mm.visible_instance_count = vis
	_cruiser_mmi.visible = vis > 0
	if vis > 0:
		_cruiser_mmi.custom_aabb = bounds
