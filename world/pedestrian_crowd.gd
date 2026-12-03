class_name PedestrianCrowd
extends Node3D
## Pooled kinematic pedestrians on city sidewalks: one MultiMeshInstance3D per baked human variant,
## no physics, no skeleton.
## Each walker sits on the sidewalk of a CITY RoadGraph edge (half paved width + kerb + ~1.1 m) where the
## OsmWorld CITY weight is high, strolls along the road tangent or stands, turns back at edge ends and
## junction corridors, and is recycled > RECYCLE_DIST m from the player onto a sidewalk 20-90 m away.

const MAX_POOL: int = 24
const RECYCLE_DIST: float = 120.0
const SPAWN_MIN: float = 20.0
const SPAWN_MAX: float = 90.0
const MIN_SEP: float = 4.0
const CITY_MIN: float = 0.3  # OsmWorld CITY weight needed at the spawn point
const RESPAWN_COOLDOWN: float = 0.5

var car: Node3D = null

var _mmi: MultiMeshInstance3D
var _mmis: Array[MultiMeshInstance3D] = []
var _active: PackedByteArray = PackedByteArray()
var _edge: PackedInt32Array = PackedInt32Array()
var _dir: PackedInt32Array = PackedInt32Array()  # walking direction along the edge
var _side: PackedFloat32Array = PackedFloat32Array()  # +1 right of the edge tangent, -1 left
var _off: PackedFloat32Array = PackedFloat32Array()  # lateral distance from the centreline
var _dist: PackedFloat32Array = PackedFloat32Array()
var _speed: PackedFloat32Array = PackedFloat32Array()  # m/s while walking
var _timer: PackedFloat32Array = PackedFloat32Array()  # until the next walk/stand decision
var _walking: PackedByteArray = PackedByteArray()
var _phase: PackedFloat32Array = PackedFloat32Array()
var _scale: PackedFloat32Array = PackedFloat32Array()
var _color: PackedInt32Array = PackedInt32Array()
var _model: PackedInt32Array = PackedInt32Array()
var _world_pos: PackedVector3Array = PackedVector3Array()
var _vis: PackedInt32Array = PackedInt32Array()
var _cap: int = 12
var _rng := RandomNumberGenerator.new()
var _spawn_timer: float = 0.0


func _ready() -> void:
	_rng.seed = 0x50454453
	_active.resize(MAX_POOL)
	_edge.resize(MAX_POOL)
	_dir.resize(MAX_POOL)
	_side.resize(MAX_POOL)
	_off.resize(MAX_POOL)
	_dist.resize(MAX_POOL)
	_speed.resize(MAX_POOL)
	_timer.resize(MAX_POOL)
	_walking.resize(MAX_POOL)
	_phase.resize(MAX_POOL)
	_scale.resize(MAX_POOL)
	_color.resize(MAX_POOL)
	_model.resize(MAX_POOL)
	_world_pos.resize(MAX_POOL)
	for m: ArrayMesh in PedestrianMesh.meshes():
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_colors = true
		mm.instance_count = MAX_POOL
		mm.visible_instance_count = 0
		mm.mesh = m
		var mmi := MultiMeshInstance3D.new()
		mmi.name = "Pedestrians%d" % _mmis.size()
		mmi.multimesh = mm
		mmi.custom_aabb = AABB(Vector3(-2600.0, -1000.0, -2600.0), Vector3(5200.0, 2000.0, 5200.0))
		add_child(mmi)
		_mmis.append(mmi)
	_mmi = _mmis[0] if not _mmis.is_empty() else null
	_vis.resize(_mmis.size())
	Origin.shifted.connect(_on_origin_shift)
	Settings.settings_changed.connect(reconfigure)
	reconfigure()


func _exit_tree() -> void:
	if Origin.shifted.is_connected(_on_origin_shift):
		Origin.shifted.disconnect(_on_origin_shift)
	if Settings.settings_changed.is_connected(reconfigure):
		Settings.settings_changed.disconnect(reconfigure)


func cap() -> int:
	return _cap


func active_count() -> int:
	return _active.count(1)


func active_world_positions() -> PackedVector3Array:
	var out := PackedVector3Array()
	for i: int in MAX_POOL:
		if _active[i] != 0:
			out.append(_world_pos[i])
	return out


func reconfigure() -> void:
	_cap = clampi(Settings.pedestrian_cap(), 0, MAX_POOL)
	for i: int in range(_cap, MAX_POOL):
		_active[i] = 0
	_sync()


func _on_origin_shift(_d: Vector3) -> void:
	_sync()  # transforms are rebuilt from world positions


func _physics_process(dt: float) -> void:
	if car == null or not is_instance_valid(car) or RoadGraph.e_pts.is_empty() or _cap <= 0:
		return
	var player_w: Vector3 = Origin.to_world(car.global_position)
	var need: Array[int] = []
	for i: int in _cap:
		if _active[i] != 0 and _world_pos[i].distance_squared_to(player_w) > RECYCLE_DIST * RECYCLE_DIST:
			_active[i] = 0
		if _active[i] == 0:
			need.append(i)
		else:
			_step(i, dt)
	_spawn_timer -= dt
	if not need.is_empty() and _spawn_timer <= 0.0:
		_spawn_timer = 0.0 if _populate(need, player_w) else RESPAWN_COOLDOWN
	_sync()


func _step(i: int, dt: float) -> void:
	_timer[i] -= dt
	if _timer[i] <= 0.0:
		_walking[i] = 1 if _rng.randf() < 0.65 else 0
		_timer[i] = _rng.randf_range(4.0, 12.0) if _walking[i] != 0 else _rng.randf_range(2.0, 6.0)
		if _rng.randf() < 0.25:
			_dir[i] = -_dir[i]
	if _walking[i] == 0:
		return
	var e: int = _edge[i]
	var s: float = _dist[i] + _speed[i] * dt * float(_dir[i])
	var elen: float = RoadGraph.edge_length(e)
	var p: Vector3 = _sidewalk_pos(e, clampf(s, 0.0, elen), _side[i], _off[i])
	# Turn back at the edge ends and before stepping into another road's corridor (junctions)
	if s <= 2.0 or s >= elen - 2.0 or RoadMesher.corridor_edge(p.x, p.z, p.y - 1.0, p.y + 1.5, 0.2, false, e) >= 0:
		_dir[i] = -_dir[i]
		return
	_dist[i] = s
	_world_pos[i] = p
	_phase[i] += _speed[i] * dt * 5.4


func _sidewalk_pos(e: int, s: float, side: float, off: float) -> Vector3:
	var idx: int = clampi(roundi(s / maxf(RoadGraph.e_step[e], 0.1)), 0, RoadGraph.e_pts[e].size() - 1)
	return RoadGraph.sample(e, s) + RoadGraph.right(e, idx) * side * off + Vector3(0.0, RoadMesher.KERB, 0.0)


func _populate(slots: Array[int], player_w: Vector3) -> bool:
	var cands: Array[Vector2i] = []
	var seen: Dictionary[int, bool] = {}
	for tz: int in range(floori((player_w.z - SPAWN_MAX) / RoadGraph.TILE), floori((player_w.z + SPAWN_MAX) / RoadGraph.TILE) + 1):
		for tx: int in range(floori((player_w.x - SPAWN_MAX) / RoadGraph.TILE), floori((player_w.x + SPAWN_MAX) / RoadGraph.TILE) + 1):
			for run: Vector3i in RoadGraph.runs_in_tile(tx, tz):
				var e: int = run.x
				if RoadGraph.e_type[e] != RoadGraph.CITY or RoadGraph.e_kind[e] != RoadGraph.KIND_ROAD:
					continue
				var pts: PackedVector3Array = RoadGraph.e_pts[e]
				for k: int in range(maxi(run.y, 1), mini(run.z, pts.size() - 2) + 1, 2):
					var code: int = (e << 16) | k
					if seen.has(code):
						continue
					seen[code] = true
					var dsq: float = pts[k].distance_squared_to(player_w)
					if dsq >= SPAWN_MIN * SPAWN_MIN and dsq <= SPAWN_MAX * SPAWN_MAX:
						cands.append(Vector2i(e, k))
	if cands.is_empty():
		return false
	var spawned: bool = false
	for slot: int in slots:
		for _try: int in 10:
			var c: Vector2i = cands[_rng.randi_range(0, cands.size() - 1)]
			var e: int = c.x
			if _city_weight(RoadGraph.e_pts[e][c.y]) < CITY_MIN:
				continue
			var side: float = 1.0 if _rng.randf() < 0.5 else -1.0
			var hw: float = RoadGraph.e_width[e] * 0.5
			if RoadGraph.side_hw(e, c.y, side, hw) < hw:
				continue  # that side faces a twin carriageway: no sidewalk
			var off: float = hw + RoadMesher.KERB_W + 1.1 + _rng.randf_range(-0.45, 0.45)
			var s: float = float(c.y) * RoadGraph.e_step[e]
			var p: Vector3 = _sidewalk_pos(e, s, side, off)
			if RoadMesher.corridor_edge(p.x, p.z, p.y - 1.0, p.y + 1.5, 0.2, false, e) >= 0 or _crowded(p):
				continue
			_active[slot] = 1
			_edge[slot] = e
			_dir[slot] = 1 if _rng.randf() < 0.5 else -1
			_side[slot] = side
			_off[slot] = off
			_dist[slot] = s
			_speed[slot] = _rng.randf_range(1.0, 1.5)
			_walking[slot] = 1 if _rng.randf() < 0.65 else 0
			_timer[slot] = _rng.randf_range(2.0, 10.0)
			_phase[slot] = _rng.randf() * TAU
			_scale[slot] = _rng.randf_range(0.93, 1.07)
			_color[slot] = _rng.randi_range(0, PedestrianMesh.SHIRTS.size() - 1)
			_model[slot] = 0 if (_mmis.size() <= 1 or _rng.randf() < 0.5) else _rng.randi_range(1, _mmis.size() - 1)
			_world_pos[slot] = p
			spawned = true
			break
	return spawned


func _crowded(p: Vector3) -> bool:
	for j: int in _cap:
		if _active[j] != 0 and _world_pos[j].distance_squared_to(p) < MIN_SEP * MIN_SEP:
			return true
	return false


static func _city_weight(p: Vector3) -> float:
	if OsmWorld.weights.is_empty():
		return 1.0  # no biome planes (old world): the CITY road type alone decides
	return OsmWorld.lattice_weights(roundi(p.x / OsmWorld.lattice), roundi(p.z / OsmWorld.lattice))[4]


func _sync() -> void:
	if _mmis.is_empty():
		return
	_vis.fill(0)
	for i: int in _cap:
		if _active[i] == 0:
			continue
		var mi: int = clampi(_model[i], 0, _mmis.size() - 1)
		var mm: MultiMesh = _mmis[mi].multimesh
		var v: int = _vis[mi]
		var e: int = _edge[i]
		var idx: int = clampi(roundi(_dist[i] / maxf(RoadGraph.e_step[e], 0.1)), 0, RoadGraph.e_pts[e].size() - 1)
		var fwd: Vector3 = RoadGraph.tangent(e, idx) * float(_dir[i])
		fwd.y = 0.0
		fwd = fwd.normalized() if fwd.length_squared() > 1e-6 else Vector3.FORWARD
		var walk: float = 1.0 if _walking[i] != 0 else 0.0
		var bob: float = absf(sin(_phase[i])) * 0.045 * walk
		var basis := Basis.looking_at(fwd, Vector3.UP).rotated(fwd, sin(_phase[i]) * 0.04 * walk).scaled(Vector3.ONE * _scale[i])
		mm.set_instance_transform(v, Transform3D(basis, Origin.to_local(_world_pos[i]) + Vector3(0.0, bob, 0.0)))
		mm.set_instance_color(v, PedestrianMesh.SHIRTS[_color[i]].srgb_to_linear())
		_vis[mi] = v + 1
	for mi: int in _mmis.size():
		_mmis[mi].multimesh.visible_instance_count = _vis[mi]
