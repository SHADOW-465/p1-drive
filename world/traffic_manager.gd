class_name TrafficManager
extends Node3D
## Pooled mixed NPC traffic on RoadGraph (~70% Kenney CC0 civilian cars: sedan, taxi, van,
## truck, SUV, hatchback; ~30% real supercars when assets_nc is present). Allocates MAX_POOL slots,
## pooled MeshInstance3D copies sharing the cached ArrayMeshes from TrafficMesh.car_meshes(),
## contact-shadow MultiMesh quads, and AnimatableBody3D colliders once; moves cars kinematically
## along RoadGraph.sample() + lane_offset(), continues across junctions via Autodrive._next_edge_from(),
## slows for vehicles < 24 m ahead on the same edge/dir, recycles > 450 m cars onto edges 140-360 m
## away, and enables colliders only within 100 m of the player.

const MAX_POOL: int = 14
const MEDIUM_CAP: int = 6
const FOLLOW_DIST: float = 24.0
const STOP_DIST: float = 7.0
const RECYCLE_DIST: float = 450.0
const SPAWN_MIN: float = 140.0
const SPAWN_MAX: float = 360.0
const COLLIDER_DIST: float = 100.0
const MIN_SPAWN_SEP: float = 34.0
const RESPAWN_COOLDOWN: float = 0.45
const SHADOW_Y_OFFSET: float = 0.035

# Cruise speeds (m/s) by RoadGraph type: HIGHWAY, COUNTRY, MOUNTAIN, CITY, RAMP, RURAL
const TYPE_SPEEDS: PackedFloat32Array = [26.0, 19.0, 14.0, 13.0, 16.0, 15.0]

var car: Node3D = null

var _car_meshes: Array[ArrayMesh] = []  ## cached mixed civilian + supercar ArrayMeshes from TrafficMesh.car_meshes()
var _car_weights: PackedFloat32Array = PackedFloat32Array()  ## normalized spawn weights (~70% civilian, ~30% supercar)
var _car_is_supercar: PackedByteArray = PackedByteArray()  ## 1 for real supercar slots, 0 for civilian Kenney slots
var _paint_surfs: PackedInt32Array = PackedInt32Array()  ## "paint" surface index per model (-1 if none)
var _paint_mats: Array[StandardMaterial3D] = []  ## shared clearcoat paint materials per TrafficMesh.COLORS
var _car_nodes: Array[MeshInstance3D] = []  ## pooled per-slot visuals (native frustum culling)
var _shadow_mmi: MultiMeshInstance3D
var _colliders: Array[AnimatableBody3D] = []
var _col_shapes: Array[CollisionShape3D] = []

# Pooled slot state (size MAX_POOL, allocated once)
var _active: PackedByteArray = PackedByteArray()
var _edge: PackedInt32Array = PackedInt32Array()
var _dir: PackedInt32Array = PackedInt32Array()
var _dist: PackedFloat32Array = PackedFloat32Array()
var _speed: PackedFloat32Array = PackedFloat32Array()
var _speed_mul: PackedFloat32Array = PackedFloat32Array()
var _lane_off: PackedFloat32Array = PackedFloat32Array()
var _color_idx: PackedInt32Array = PackedInt32Array()
var _model_idx: PackedInt32Array = PackedInt32Array()  ## index into _car_meshes, rotated on every spawn
var _world_pos: PackedVector3Array = PackedVector3Array()
var _world_fwd: PackedVector3Array = PackedVector3Array()
var _local_xf: Array[Transform3D] = []
var _collider_on: PackedByteArray = PackedByteArray()
var _vis_slots: PackedInt32Array = PackedInt32Array()

var _cap: int = 6
var _rng: RandomNumberGenerator = RandomNumberGenerator.new()
var _prev_car_w: Vector3 = Vector3.ZERO
var _has_prev_car: bool = false
var _spawn_timer: float = 0.0
var _spawn_seq: int = 0
var _last_model_idx: int = -1
var _initialized: bool = false


func _ready() -> void:
	_rng.seed = 0x54524146
	_init_pool()
	Origin.shifted.connect(_on_origin_shift)
	Settings.settings_changed.connect(reconfigure)
	reconfigure()


func _exit_tree() -> void:
	if Origin.shifted.is_connected(_on_origin_shift):
		Origin.shifted.disconnect(_on_origin_shift)
	if Settings.settings_changed.is_connected(reconfigure):
		Settings.settings_changed.disconnect(reconfigure)


func _init_pool() -> void:
	if _initialized:
		return
	_initialized = true
	_active.resize(MAX_POOL)
	_edge.resize(MAX_POOL)
	_dir.resize(MAX_POOL)
	_dist.resize(MAX_POOL)
	_speed.resize(MAX_POOL)
	_speed_mul.resize(MAX_POOL)
	_lane_off.resize(MAX_POOL)
	_color_idx.resize(MAX_POOL)
	_model_idx.resize(MAX_POOL)
	_world_pos.resize(MAX_POOL)
	_world_fwd.resize(MAX_POOL)
	_collider_on.resize(MAX_POOL)
	_local_xf.resize(MAX_POOL)

	_car_meshes = TrafficMesh.car_meshes()
	_car_weights = TrafficMesh.car_weights()
	_car_is_supercar = TrafficMesh.car_is_supercar()
	_paint_mats = TrafficMesh.paint_materials()
	_paint_surfs.resize(_car_meshes.size())
	for mi: int in _car_meshes.size():
		_paint_surfs[mi] = TrafficMesh.paint_surface_index(_car_meshes[mi])

	var shadow_mm := MultiMesh.new()
	shadow_mm.transform_format = MultiMesh.TRANSFORM_3D
	shadow_mm.use_colors = false
	shadow_mm.instance_count = MAX_POOL
	shadow_mm.visible_instance_count = 0
	shadow_mm.mesh = TrafficMesh.contact_shadow_mesh()

	_shadow_mmi = MultiMeshInstance3D.new()
	_shadow_mmi.name = "TrafficShadows"
	_shadow_mmi.multimesh = shadow_mm
	_shadow_mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_shadow_mmi.layers = 2
	_shadow_mmi.custom_aabb = AABB(Vector3(-2600.0, -1000.0, -2600.0), Vector3(5200.0, 2000.0, 5200.0))
	add_child(_shadow_mmi)

	var box_shape := BoxShape3D.new()
	box_shape.size = Vector3(2.05, 1.5, 4.7)  # mixed civilians & supercars: ~1.9-2.2 wide, 4.2-5.2 long

	for i: int in MAX_POOL:
		_active[i] = 0
		_edge[i] = -1
		_dir[i] = 1
		_dist[i] = 0.0
		_speed[i] = 0.0
		_speed_mul[i] = 0.88 + 0.24 * (float(i % 7) / 6.0)
		_lane_off[i] = 0.0
		_color_idx[i] = i % TrafficMesh.COLORS.size()
		_model_idx[i] = _pick_model_idx(i)
		_world_pos[i] = Vector3.ZERO
		_world_fwd[i] = Vector3.FORWARD
		_local_xf[i] = Transform3D.IDENTITY
		_collider_on[i] = 0

		var car_mi := MeshInstance3D.new()
		car_mi.name = "TrafficCar_%d" % i
		car_mi.visible = false
		car_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		car_mi.visibility_range_end = 380.0
		add_child(car_mi)
		_car_nodes.append(car_mi)
		_apply_slot_visual(i)

		var ab := AnimatableBody3D.new()
		ab.name = "TrafficCol_%d" % i
		ab.sync_to_physics = false
		ab.collision_layer = 0
		ab.collision_mask = 0
		var cs := CollisionShape3D.new()
		cs.shape = box_shape
		cs.position = Vector3(0.0, 0.75, 0.0)
		cs.disabled = true
		ab.add_child(cs)
		add_child(ab)
		_colliders.append(ab)
		_col_shapes.append(cs)


func cap() -> int:
	return _cap


func active_count() -> int:
	var n: int = 0
	for i: int in MAX_POOL:
		if _active[i] != 0:
			n += 1
	return n


func active_collider_count() -> int:
	var n: int = 0
	for i: int in MAX_POOL:
		if _collider_on[i] != 0:
			n += 1
	return n


func active_world_positions() -> PackedVector3Array:
	var out := PackedVector3Array()
	for i: int in MAX_POOL:
		if _active[i] != 0:
			out.append(_world_pos[i])
	return out


func reconfigure() -> void:
	var preset_cap: int = MAX_POOL if Settings.is_high() else MEDIUM_CAP
	_cap = clampi(Settings.traffic_cap(), 0, preset_cap)
	var shadow_mode: GeometryInstance3D.ShadowCastingSetting = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if Settings.is_high() else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	for car_mi: MeshInstance3D in _car_nodes:
		car_mi.cast_shadow = shadow_mode
	for i: int in range(_cap, MAX_POOL):
		if _active[i] != 0:
			_deactivate_slot(i)
	_sync_visuals()


func _deactivate_slot(i: int) -> void:
	_active[i] = 0
	_edge[i] = -1
	if i < _car_nodes.size():
		_car_nodes[i].visible = false
	_set_collider(i, false, Transform3D.IDENTITY)


func _pick_model_idx(slot: int) -> int:
	var n: int = _car_meshes.size()
	if n <= 1:
		return 0
	var has_civ: bool = false
	for mi: int in n:
		if mi < _car_is_supercar.size() and _car_is_supercar[mi] == 0:
			has_civ = true
			break
	var active_sup: int = 0
	for j: int in MAX_POOL:
		if j != slot and _active[j] != 0:
			var mj: int = _model_idx[j]
			if mj >= 0 and mj < _car_is_supercar.size() and _car_is_supercar[mj] != 0:
				active_sup += 1
	var max_sup: int = maxi(1, int(floor(float(maxi(_cap, 1)) * 0.34)))
	var allow_sup: bool = (not has_civ) or (active_sup < max_sup)

	var total_w: float = 0.0
	for mi: int in n:
		if not allow_sup and mi < _car_is_supercar.size() and _car_is_supercar[mi] != 0:
			continue
		total_w += _car_weights[mi] if mi < _car_weights.size() else 1.0
	if total_w <= 1e-6:
		return 0

	var chosen: int = 0
	for _attempt: int in 2:
		var r: float = _rng.randf() * total_w
		var acc: float = 0.0
		chosen = 0
		for mi: int in n:
			if not allow_sup and mi < _car_is_supercar.size() and _car_is_supercar[mi] != 0:
				continue
			acc += _car_weights[mi] if mi < _car_weights.size() else 1.0
			chosen = mi
			if r <= acc:
				break
		if chosen != _last_model_idx:
			break
	_last_model_idx = chosen
	return chosen


func _apply_slot_visual(slot: int) -> void:
	if slot >= _car_nodes.size() or _car_meshes.is_empty():
		return
	var mi: int = clampi(_model_idx[slot], 0, _car_meshes.size() - 1)
	var node: MeshInstance3D = _car_nodes[slot]
	node.mesh = _car_meshes[mi]
	for si: int in node.get_surface_override_material_count():
		node.set_surface_override_material(si, null)
	var psi: int = _paint_surfs[mi]
	if psi >= 0 and not _paint_mats.is_empty():
		node.set_surface_override_material(psi, _paint_mats[_color_idx[slot] % _paint_mats.size()])


func _set_collider(i: int, enabled: bool, xf: Transform3D) -> void:
	var was_on: bool = _collider_on[i] != 0
	if enabled:
		_colliders[i].global_transform = xf
		if not was_on:
			_colliders[i].reset_physics_interpolation()
			_colliders[i].collision_layer = 1
			_colliders[i].collision_mask = 1
			_col_shapes[i].disabled = false
			_collider_on[i] = 1
	elif was_on:
		_col_shapes[i].disabled = true
		_colliders[i].collision_layer = 0
		_colliders[i].collision_mask = 0
		_collider_on[i] = 0


func _on_origin_shift(d: Vector3) -> void:
	if _car_nodes.is_empty():
		return
	for slot: int in _vis_slots:
		var xf: Transform3D = _local_xf[slot]
		xf.origin -= d
		_local_xf[slot] = xf
		if _collider_on[slot] != 0:
			_colliders[slot].global_position -= d
	_sync_visuals()


func _physics_process(dt: float) -> void:
	if car == null or not is_instance_valid(car) or RoadGraph.e_pts.is_empty():
		return
	if _cap <= 0:
		if not _vis_slots.is_empty():
			_sync_visuals()
		return

	var player_w: Vector3 = Origin.to_world(car.global_position)
	var player_fwd: Vector3 = -car.global_basis.z
	player_fwd.y = 0.0
	if player_fwd.length_squared() < 1e-4:
		player_fwd = Vector3.FORWARD
	else:
		player_fwd = player_fwd.normalized()

	var player_vel: Vector3 = Vector3.ZERO
	if car is RigidBody3D:
		player_vel = (car as RigidBody3D).linear_velocity
	elif _has_prev_car and dt > 1e-4:
		player_vel = (player_w - _prev_car_w) / dt
	_prev_car_w = player_w
	_has_prev_car = true

	# Snap player onto RoadGraph once per tick for same-edge spacing check
	var p_edge: int = -1
	var p_dist: float = 0.0
	var p_snap: Dictionary = RoadGraph.nearest_point(player_w, 30.0)
	if not p_snap.is_empty():
		p_edge = int(p_snap["edge"])
		p_dist = float(int(p_snap["i"])) * RoadGraph.e_step[p_edge]

	# Step active slots and mark out-of-range slots for recycling
	var need_spawn: Array[int] = []
	var recycle_sq: float = RECYCLE_DIST * RECYCLE_DIST
	for i: int in _cap:
		if _active[i] == 0:
			need_spawn.append(i)
			continue
		if _world_pos[i].distance_squared_to(player_w) > recycle_sq:
			_deactivate_slot(i)
			need_spawn.append(i)
			continue
		_step_slot(i, dt, player_w, player_vel, p_edge, p_dist)

	# Spawn / recycle needed slots onto edges 140-360 m away
	if not need_spawn.is_empty():
		_spawn_timer -= dt
		if _spawn_timer <= 0.0:
			var spawned_any: bool = _populate_slots(need_spawn, player_w, player_fwd)
			_spawn_timer = 0.0 if spawned_any else RESPAWN_COOLDOWN

	# Update colliders (<= 100 m only) and push transforms into pooled visuals & shadows
	var col_sq: float = COLLIDER_DIST * COLLIDER_DIST
	for i: int in _cap:
		if _active[i] == 0:
			continue
		var near_player: bool = _world_pos[i].distance_squared_to(player_w) <= col_sq
		_set_collider(i, near_player, _local_xf[i])

	_sync_visuals()


func _step_slot(i: int, dt: float, player_w: Vector3, player_vel: Vector3, p_edge: int, p_dist: float) -> void:
	var e: int = _edge[i]
	var d: int = _dir[i]
	var s: float = _dist[i]
	var target_v: float = _cruise_speed(e, i)

	# Spacing against other NPCs ahead on the same edge and direction (< 24 m)
	for j: int in _cap:
		if j == i or _active[j] == 0:
			continue
		if _edge[j] == e and _dir[j] == d:
			var ahead: float = (_dist[j] - s) * float(d)
			if ahead > 0.0 and ahead < FOLLOW_DIST:
				target_v = minf(target_v, _follow_speed(ahead, _speed[j]))

	# Spacing against player ahead on same edge/dir (or directly in front in our lane)
	if p_edge == e:
		var p_ahead: float = (p_dist - s) * float(d)
		if p_ahead > 0.0 and p_ahead < FOLLOW_DIST:
			var lat_rel: Vector3 = player_w - _world_pos[i]
			var lat_d: float = absf(lat_rel.dot(_local_xf[i].basis.x))
			if lat_d < 4.0:
				var pv_fwd: float = maxf(player_vel.dot(_world_fwd[i]), 0.0)
				target_v = minf(target_v, _follow_speed(p_ahead, pv_fwd))
	elif _world_pos[i].distance_squared_to(player_w) < (FOLLOW_DIST + 2.0) * (FOLLOW_DIST + 2.0):
		var rel: Vector3 = player_w - _world_pos[i]
		var fwd_d: float = rel.dot(_world_fwd[i])
		var lat_d: float = absf(rel.dot(_local_xf[i].basis.x))
		if fwd_d > 0.0 and fwd_d < FOLLOW_DIST and lat_d < 3.4:
			var pv_fwd: float = maxf(player_vel.dot(_world_fwd[i]), 0.0)
			target_v = minf(target_v, _follow_speed(fwd_d, pv_fwd))

	var cur_v: float = _speed[i]
	var rate: float = 4.5 if target_v >= cur_v else 11.0
	cur_v = move_toward(cur_v, target_v, rate * dt)
	_speed[i] = cur_v

	# Advance along current edge and cross junctions via Autodrive._next_edge_from()
	s += cur_v * dt * float(d)
	for _hop: int in 4:
		var elen: float = RoadGraph.edge_length(e)
		if d > 0 and s >= elen:
			var overflow: float = s - elen
			var end_i: int = RoadGraph.e_pts[e].size() - 1
			var cur_fwd: Vector3 = RoadGraph.tangent(e, end_i)
			var nx: Vector3i = Autodrive._next_edge_from(e, d, cur_fwd)
			e = nx.x
			d = nx.y
			var new_len: float = RoadGraph.edge_length(e)
			s = clampf(overflow, 0.0, new_len) if d > 0 else clampf(new_len - overflow, 0.0, new_len)
		elif d < 0 and s <= 0.0:
			var overflow: float = -s
			var cur_fwd: Vector3 = -RoadGraph.tangent(e, 0)
			var nx: Vector3i = Autodrive._next_edge_from(e, d, cur_fwd)
			e = nx.x
			d = nx.y
			var new_len: float = RoadGraph.edge_length(e)
			s = clampf(overflow, 0.0, new_len) if d > 0 else clampf(new_len - overflow, 0.0, new_len)
		else:
			break

	_edge[i] = e
	_dir[i] = d
	_dist[i] = clampf(s, 0.0, RoadGraph.edge_length(e))
	_update_pose(i, dt, false)


func _follow_speed(ahead_m: float, lead_v: float) -> float:
	if ahead_m <= STOP_DIST:
		return 0.0
	var t: float = clampf((ahead_m - STOP_DIST) / (FOLLOW_DIST - STOP_DIST), 0.0, 1.0)
	return maxf(lead_v, 0.0) * t


func _cruise_speed(e: int, slot: int) -> float:
	var t_i: int = clampi(RoadGraph.e_type[e], 0, TYPE_SPEEDS.size() - 1)
	return TYPE_SPEEDS[t_i] * _speed_mul[slot]


func _update_pose(i: int, dt: float, snap_lane: bool) -> void:
	var e: int = _edge[i]
	var d: int = _dir[i]
	var s: float = _dist[i]
	var pts: PackedVector3Array = RoadGraph.e_pts[e]
	var step_m: float = maxf(RoadGraph.e_step[e], 0.1)
	var idx: int = clampi(roundi(s / step_m), 0, pts.size() - 1)
	var elen: float = RoadGraph.edge_length(e)

	var center_w: Vector3 = RoadGraph.sample(e, s)
	var p0: Vector3 = RoadGraph.sample(e, clampf(s - 1.5 * float(d), 0.0, elen))
	var p1: Vector3 = RoadGraph.sample(e, clampf(s + 1.5 * float(d), 0.0, elen))
	var fwd: Vector3 = p1 - p0
	if fwd.length_squared() < 1e-4:
		fwd = RoadGraph.tangent(e, idx) * float(d)
	if fwd.length_squared() < 1e-4:
		fwd = Vector3.FORWARD
	else:
		fwd = fwd.normalized()

	var rt_travel: Vector3 = RoadGraph.right(e, idx) * float(d)
	if rt_travel.length_squared() < 1e-4:
		rt_travel = fwd.cross(Vector3.UP)
		rt_travel = rt_travel.normalized() if rt_travel.length_squared() > 1e-4 else Vector3.RIGHT
	else:
		rt_travel = rt_travel.normalized()

	var target_off: float = RoadGraph.lane_offset(e, idx, d)
	if snap_lane:
		_lane_off[i] = target_off
	else:
		_lane_off[i] = move_toward(_lane_off[i], target_off, 6.0 * dt)

	var wpos: Vector3 = center_w + rt_travel * _lane_off[i]
	var up: Vector3 = rt_travel.cross(fwd)
	if up.length_squared() < 1e-4 or up.y < 0.1:
		up = Vector3.UP
	else:
		up = up.normalized()
	var right_n: Vector3 = fwd.cross(up)
	if right_n.length_squared() < 1e-4:
		right_n = Vector3.RIGHT
	else:
		right_n = right_n.normalized()
	up = right_n.cross(fwd).normalized()

	var basis := Basis(right_n, up, -fwd)
	var local_pos: Vector3 = Origin.to_local(wpos)
	_world_pos[i] = wpos
	_world_fwd[i] = fwd
	_local_xf[i] = Transform3D(basis, local_pos)


func _populate_slots(slots: Array[int], player_w: Vector3, player_fwd: Vector3) -> bool:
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
						var dsq: float = p.distance_squared_to(player_w)
						if dsq >= min_sq and dsq <= max_sq:
							var rx: float = p.x - player_w.x
							var rz: float = p.z - player_w.z
							var rlen: float = sqrt(rx * rx + rz * rz)
							if rlen > 1.0 and (rx * player_fwd.x + rz * player_fwd.z) / rlen > 0.65:
								ahead_cands.append(Vector2i(e, k))
							else:
								other_cands.append(Vector2i(e, k))
					k += 5

	if ahead_cands.is_empty() and other_cands.is_empty():
		return false

	var sep_sq: float = MIN_SPAWN_SEP * MIN_SPAWN_SEP
	var spawned_any: bool = false
	for slot: int in slots:
		var chosen := Vector2i(-1, -1)
		for _try: int in 14:
			var use_ahead: bool = not ahead_cands.is_empty() and (other_cands.is_empty() or _rng.randf() < 0.75)
			var pool: Array[Vector2i] = ahead_cands if use_ahead else other_cands
			var cand: Vector2i = pool[_rng.randi_range(0, pool.size() - 1)]
			var p: Vector3 = RoadGraph.e_pts[cand.x][cand.y]
			var too_close: bool = false
			for other: int in _cap:
				if _active[other] != 0 and _world_pos[other].distance_squared_to(p) < sep_sq:
					too_close = true
					break
			if not too_close:
				chosen = cand
				break
		if chosen.x < 0:
			continue
		_active[slot] = 1
		_edge[slot] = chosen.x
		_dir[slot] = 1 if _rng.randf() < 0.5 else -1
		_dist[slot] = float(chosen.y) * RoadGraph.e_step[chosen.x]
		_speed[slot] = _cruise_speed(chosen.x, slot) * _rng.randf_range(0.85, 1.0)
		_color_idx[slot] = (_spawn_seq + slot) % TrafficMesh.COLORS.size()
		_model_idx[slot] = _pick_model_idx(slot)
		_spawn_seq += 1
		_apply_slot_visual(slot)
		_update_pose(slot, 0.0, true)
		spawned_any = true
	return spawned_any


func _sync_visuals() -> void:
	if _car_nodes.is_empty():
		return
	var smm: MultiMesh = _shadow_mmi.multimesh
	_vis_slots.clear()
	var vis: int = 0
	for i: int in MAX_POOL:
		if i >= _cap or _active[i] == 0:
			_car_nodes[i].visible = false
			continue
		var xf: Transform3D = _local_xf[i]
		_car_nodes[i].transform = xf
		_car_nodes[i].visible = true
		smm.set_instance_transform(vis, _shadow_xf(xf))
		_vis_slots.append(i)
		vis += 1
	smm.visible_instance_count = vis
	_shadow_mmi.visible = vis > 0


static func _shadow_xf(car_xf: Transform3D) -> Transform3D:
	return Transform3D(car_xf.basis, car_xf.origin + car_xf.basis.y * SHADOW_Y_OFFSET)
