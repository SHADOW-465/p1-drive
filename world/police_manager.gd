class_name PoliceManager
extends Node3D
## City Racing (2008) style police chase manager:
## - Heat 0..3, cap 2 real-car cruisers on low/medium (3 on high) via shared MultiMeshInstance3D
## - Heat 1 on speeding > 180 km/h for 4 s in CITY zone OR --heat=1
## - Heat 2 after 30 s or ram; Heat 3 max
## - Busted: cruiser < 12 m and player < 12 km/h for 3 s -> fine $500*heat, respawn, heat 0
## - Escaped: all cruisers > 280 m for 12 s -> heat 0, despawn, bonus $500*heat

signal heat_changed(new_heat: int)
signal busted(heat_level: int, fine_amount: int)
signal escaped(heat_level: int, bonus_amount: int)

const MAX_HEAT: int = 3
const MAX_CRUISERS: int = 3
const MEDIUM_MAX_CRUISERS: int = 2
const SPEED_LIMIT_KMH: float = 180.0
const SPEED_TRIGGER_S: float = 4.0
const ESCALATE_S: float = 30.0
const RAM_COOLDOWN_S: float = 4.0
const BUST_DIST: float = 12.0
const BUST_SPEED_KMH: float = 12.0
const BUST_TIME: float = 3.0
const ESCAPE_DIST: float = 280.0
const ESCAPE_TIME: float = 12.0
const SPAWN_MIN: float = 55.0
const SPAWN_MAX: float = 135.0
const MIN_SPAWN_SEP: float = 18.0
const BANNER_TIME: float = 4.5
const GRACE_TIME: float = 2.5
const FINE_PER_HEAT: int = 500

var car: Node3D = null
var respawn_cb: Callable = Callable()

var heat: int = 0
var bust_timer: float = 0.0
var escape_timer: float = 0.0
var speeding_timer: float = 0.0
var chase_timer: float = 0.0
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
	mm.instance_count = MAX_CRUISERS
	mm.visible_instance_count = 0
	mm.mesh = PoliceCar.real_mesh()

	_cruiser_mmi = MultiMeshInstance3D.new()
	_cruiser_mmi.name = "PoliceCruisers"
	_cruiser_mmi.multimesh = mm
	_cruiser_mmi.visible = false
	_cruiser_mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_cruiser_mmi.custom_aabb = AABB(Vector3(-2600.0, -1000.0, -2600.0), Vector3(5200.0, 2000.0, 5200.0))
	add_child(_cruiser_mmi)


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
	return clampf(escape_timer / ESCAPE_TIME, 0.0, 1.0)


func is_city_zone(wpos: Vector3, edge_i: int = -1) -> bool:
	var w: PackedFloat32Array = TerrainFn.biome_weights(wpos.x, wpos.z)
	if w.size() > TerrainFn.CITY and w[TerrainFn.CITY] >= 0.25:
		return true
	if edge_i >= 0 and edge_i < RoadGraph.e_type.size() and RoadGraph.e_type[edge_i] == RoadGraph.CITY:
		return true
	return false


func set_heat(level: int) -> void:
	var clamped: int = clampi(level, 0, MAX_HEAT)
	if clamped == 0:
		clear_chase()
		return
	var changed: bool = clamped != heat
	heat = clamped
	chase_timer = 0.0
	speeding_timer = 0.0
	if changed:
		heat_changed.emit(heat)
	# Trim excess cruisers if heat lowered
	while _cruisers.size() > mini(heat, _max_cruisers()):
		var old: PoliceCar = _cruisers.pop_back()
		if is_instance_valid(old):
			old.queue_free()
	_sync_multimesh()


func clear_chase() -> void:
	var had_heat: bool = heat > 0
	heat = 0
	bust_timer = 0.0
	escape_timer = 0.0
	speeding_timer = 0.0
	chase_timer = 0.0
	_ram_cool = 0.0
	_despawn_all()
	if had_heat:
		heat_changed.emit(0)


func _despawn_all() -> void:
	for pc: PoliceCar in _cruisers:
		if is_instance_valid(pc):
			pc.queue_free()
	_cruisers.clear()
	_sync_multimesh()


func _on_origin_shift(d: Vector3) -> void:
	for pc: PoliceCar in _cruisers:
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

	# Heat 0: check speeding > 180 km/h for 4 s in CITY zone
	if heat == 0:
		if _grace_timer <= 0.0 and player_kmh > SPEED_LIMIT_KMH and is_city_zone(player_w, p_edge):
			speeding_timer += dt
			if speeding_timer >= SPEED_TRIGGER_S:
				set_heat(1)
		else:
			speeding_timer = maxf(speeding_timer - dt * 1.5, 0.0)
		return

	# Ensure target cruiser count (1..2 on low/medium, 1..3 on high) unless currently escaping
	var want_cruisers: int = mini(heat, _max_cruisers())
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
		min_dist = minf(min_dist, pc.world_pos.distance_to(player_w))

	_sync_multimesh()

	# Heat escalation: 30 s per level or ram (capped at MAX_HEAT = 3)
	if not evading and heat < MAX_HEAT:
		chase_timer += dt
		if chase_timer >= ESCALATE_S:
			set_heat(heat + 1)
		elif ram_hit and _ram_cool <= 0.0:
			_ram_cool = RAM_COOLDOWN_S
			set_heat(heat + 1)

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
		if escape_timer >= ESCAPE_TIME:
			_trigger_escaped()
			return
	else:
		escape_timer = maxf(escape_timer - dt * 2.0, 0.0)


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
	var tx0: int = floori((player_w.x - SPAWN_MAX) / RoadGraph.TILE)
	var tx1: int = floori((player_w.x + SPAWN_MAX) / RoadGraph.TILE)
	var tz0: int = floori((player_w.z - SPAWN_MAX) / RoadGraph.TILE)
	var tz1: int = floori((player_w.z + SPAWN_MAX) / RoadGraph.TILE)

	var ahead_cands: Array[Vector2i] = []
	var other_cands: Array[Vector2i] = []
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
								if rlen > 1.0 and (rx * player_fwd.x + rz * player_fwd.z) / rlen > 0.40:
									ahead_cands.append(Vector2i(e, k))
								else:
									other_cands.append(Vector2i(e, k))
					k += 3

	var pool: Array[Vector2i] = ahead_cands if not ahead_cands.is_empty() else other_cands
	if pool.is_empty():
		return false

	var sep_sq: float = MIN_SPAWN_SEP * MIN_SPAWN_SEP
	var chosen := Vector2i(-1, -1)
	for _try: int in 16:
		var cand: Vector2i = pool[_rng.randi_range(0, pool.size() - 1)]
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
		chosen = pool[0]

	var spawn_e: int = chosen.x
	var spawn_i: int = chosen.y
	var sp_w: Vector3 = RoadGraph.e_pts[spawn_e][spawn_i]
	var tan_v: Vector3 = RoadGraph.tangent(spawn_e, spawn_i)
	tan_v.y = 0.0
	var sp_fwd: Vector3 = tan_v.normalized() if tan_v.length_squared() > 1e-4 else player_fwd
	# When player is driving (or on throttle), orient ahead spawns along player travel direction so they
	# chase in lane instead of blasting past head-on; when player is stationary, face toward the player.
	var to_player := Vector3(player_w.x - sp_w.x, 0.0, player_w.z - sp_w.z)
	var player_driving: bool = player_speed > 4.0 or (car is Car and (car as Car).in_throttle > 0.25)
	var init_v: float = 18.0
	if player_driving and (sp_w - player_w).dot(player_fwd) > 0.0:
		if sp_fwd.dot(player_fwd) < 0.0:
			sp_fwd = -sp_fwd
		init_v = maxf(player_speed * 0.80, 20.0)
	else:
		if to_player.length_squared() > 1.0 and sp_fwd.dot(to_player) < 0.0:
			sp_fwd = -sp_fwd
		init_v = maxf(player_speed * 0.90, 22.0)

	var dir_sign: int = 1 if sp_fwd.dot(RoadGraph.tangent(spawn_e, spawn_i)) >= 0.0 else -1
	var rt_v: Vector3 = RoadGraph.right(spawn_e, spawn_i)
	rt_v.y = 0.0
	if rt_v.length_squared() > 1e-4:
		rt_v = rt_v.normalized()
		var raw_off: float = float(dir_sign) * RoadGraph.lane_offset(spawn_e, spawn_i, dir_sign)
		var is_undivided_hw: bool = RoadGraph.e_type[spawn_e] == RoadGraph.HIGHWAY and not RoadGraph.divided(spawn_e)
		var lo: float = (PoliceCar.MEDIAN_HALF_W + PoliceCar.CAR_HALF_W) if is_undivided_hw else 0.0
		var side: float = 1.0 if raw_off >= 0.0 else -1.0
		var slab_hi: float = RoadGraph.side_hw(spawn_e, spawn_i, side, RoadGraph.e_width[spawn_e] * 0.5) - PoliceCar.CAR_HALF_W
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
	if p_edge >= 0:
		pc._repath_to(p_edge, p_idx)
	_cruisers.append(pc)
	_sync_multimesh()
	return true


func _sync_multimesh() -> void:
	if _cruiser_mmi == null:
		return
	var mm: MultiMesh = _cruiser_mmi.multimesh
	var vis: int = 0
	var bounds := AABB()
	for pc: PoliceCar in _cruisers:
		if not is_instance_valid(pc) or vis >= MAX_CRUISERS:
			continue
		mm.set_instance_transform(vis, pc.local_xf)
		var b := AABB(pc.local_xf.origin - Vector3(4.0, 2.0, 4.0), Vector3(8.0, 5.0, 8.0))
		bounds = b if vis == 0 else bounds.merge(b)
		vis += 1
	mm.visible_instance_count = vis
	_cruiser_mmi.visible = vis > 0
	if vis > 0:
		_cruiser_mmi.custom_aabb = bounds
