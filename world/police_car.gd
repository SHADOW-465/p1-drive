class_name PoliceCar
extends Node3D
## Kinematic police cruiser: real supercar mesh (Bentley EXP 10 Speed 6 or McLaren 600LT) built at
## runtime by TrafficMesh.build_real_car_mesh() in dark interceptor paint + small flashing roof lightbar
## (real_mesh(); cruiser_mesh() is the ~524-tri procedural fallback if assets_nc is absent),
## RoadGraph A* pursuit via GpsRoute._solve(), lane-staying intercept, aggressive rubber-banding (<= 4 m lateral),
## and CharacterBody3D move_and_slide() wall/barrier collision + thin-wall ray/rotation guards.

const REPATH_INTERVAL: float = 1.5
const BLEND_DIST: float = 45.0
const STUCK_TIME: float = 3.0
const STUCK_MOVE_M: float = 4.0
const PLAYER_ENV_LONG: float = 4.8
const PLAYER_ENV_LAT: float = 2.45
const PEER_SEP_M: float = 6.0
const RUBBER_BAND_MIN: float = 1.15
const RUBBER_BAND_MAX: float = 1.48
const CAR_HALF_W: float = 1.1  # real Bentley/600LT is ~2.1-2.2 m wide
const MEDIAN_HALF_W: float = 0.35  # clears 0.30 m half-width New Jersey concrete barrier base
const MAX_LATERAL_M: float = 4.0  # never leave the road spline by more than ~4 m laterally

# Heat 1..3 pursuit cruise floor and top speed cap (m/s)
const HEAT_BASE_SPEED: PackedFloat32Array = [32.0, 38.0, 44.0]
const HEAT_MAX_SPEED: PackedFloat32Array = [72.0, 82.0, 92.0]

const POLICE_CAR_IDS: PackedStringArray = ["bentley_exp10_speed6", "mclaren_600lt"]
const POLICE_PAINT: Color = Color(0.04, 0.055, 0.085)

static var _cruiser_mesh: ArrayMesh = null
static var _real_mesh: ArrayMesh = null
static var _lightbar_mat: StandardMaterial3D = null

var slot: int = 0
var world_pos: Vector3 = Vector3.ZERO
var world_fwd: Vector3 = Vector3.FORWARD
var local_xf: Transform3D = Transform3D.IDENTITY
var speed: float = 0.0
var edge: int = -1
var edge_idx: int = 0
var repath_timer: float = 0.0
var stuck_timer: float = 0.0
var snap_back_count: int = 0
var wall_hits: int = 0
var last_lateral_m: float = 0.0

var _stuck_anchor: Vector3 = Vector3.ZERO
var _route_pts: PackedVector2Array = PackedVector2Array()
var _route_idx: int = 0
var _last_seen_w: Vector3 = Vector3.ZERO
var _collider: CharacterBody3D = null
var _col_shape: CollisionShape3D = null
var _box_shape: BoxShape3D = null
var _collider_on: bool = false
var _ignored_rids: Array[RID] = []
var _median_edge: int = -1
var _median_side: float = 0.0


static func cruiser_mesh() -> ArrayMesh:
	if _cruiser_mesh != null:
		return _cruiser_mesh
	var body_mb := MeshBuilder.new()
	var light_mb := MeshBuilder.new()
	_build_cruiser_body(body_mb)
	_build_cruiser_lights(light_mb)

	var body_mat := StandardMaterial3D.new()
	body_mat.albedo_color = Color.WHITE
	body_mat.vertex_color_use_as_albedo = true
	body_mat.metallic = 0.26
	body_mat.roughness = 0.28

	_lightbar_mat = StandardMaterial3D.new()
	_lightbar_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_lightbar_mat.vertex_color_use_as_albedo = true
	_lightbar_mat.disable_receive_shadows = true
	_lightbar_mat.albedo_color = Color(2.6, 0.30, 0.24)

	var m := ArrayMesh.new()
	_add_surface(m, body_mb, body_mat)
	_add_surface(m, light_mb, _lightbar_mat)
	_cruiser_mesh = m
	return _cruiser_mesh


## Real police interceptor (Bentley EXP 10 Speed 6 or McLaren 600LT) in dark metallic paint +
## sleek roof lightbar using the shared flashing material. Falls back to cruiser_mesh().
static func real_mesh() -> ArrayMesh:
	if _real_mesh != null:
		return _real_mesh
	if _lightbar_mat == null:
		cruiser_mesh()  # creates the shared flashing lightbar material
	for id: String in POLICE_CAR_IDS:
		var m: ArrayMesh = TrafficMesh.build_real_car_mesh(id, POLICE_PAINT, true, _lightbar_mat, true)
		if m != null and m.get_surface_count() > 0:
			_real_mesh = m
			return _real_mesh
	push_warning("PoliceCar: real car assets missing, using the procedural cruiser")
	_real_mesh = cruiser_mesh()
	return _real_mesh


static func update_lightbar_flash(t: float) -> void:
	if _lightbar_mat == null:
		return
	var red_phase: bool = fmod(t * 4.5, 1.0) < 0.5
	_lightbar_mat.albedo_color = Color(2.6, 0.32, 0.48) if red_phase else Color(0.48, 0.58, 2.8)


static func tri_count(m: Mesh) -> int:
	if m == null:
		return 0
	var total: int = 0
	for si: int in m.get_surface_count():
		var arr: Array = m.surface_get_arrays(si)
		var ix: PackedInt32Array = arr[Mesh.ARRAY_INDEX] if arr[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
		if not ix.is_empty():
			total += ix.size() / 3
		else:
			total += (arr[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() / 3
	return total


static func _add_surface(m: ArrayMesh, mb: MeshBuilder, mat: Material) -> void:
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = mb.v
	arrays[Mesh.ARRAY_NORMAL] = mb.n
	arrays[Mesh.ARRAY_COLOR] = mb.c
	arrays[Mesh.ARRAY_TEX_UV] = mb.uv
	var surf_idx: int = m.get_surface_count()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	m.surface_set_material(surf_idx, mat)


static func _build_cruiser_body(mb: MeshBuilder) -> void:
	# Longitudinal stations: [z, y_bot, y_mid, y_top, hw_bot, hw_mid, hw_top]
	var st: Array[PackedFloat32Array] = [
		PackedFloat32Array([-2.23, 0.24, 0.48, 0.65, 0.68, 0.84, 0.78]),
		PackedFloat32Array([-2.00, 0.20, 0.56, 0.74, 0.80, 0.91, 0.86]),
		PackedFloat32Array([-1.36, 0.19, 0.58, 0.84, 0.84, 0.92, 0.88]),
		PackedFloat32Array([-0.82, 0.19, 0.60, 0.89, 0.85, 0.92, 0.88]),
		PackedFloat32Array([0.10, 0.19, 0.60, 0.91, 0.85, 0.92, 0.88]),
		PackedFloat32Array([1.18, 0.20, 0.62, 0.93, 0.84, 0.92, 0.87]),
		PackedFloat32Array([1.98, 0.24, 0.66, 0.91, 0.80, 0.90, 0.83]),
		PackedFloat32Array([2.23, 0.28, 0.62, 0.84, 0.68, 0.83, 0.76]),
	]
	var rings: Array[PackedVector3Array] = []
	for s: PackedFloat32Array in st:
		var z: float = s[0]
		var yb: float = s[1]
		var ym: float = s[2]
		var yt: float = s[3]
		var hwb: float = s[4]
		var hwm: float = s[5]
		var hwt: float = s[6]
		rings.append(PackedVector3Array([
			Vector3(-hwb, yb, z),
			Vector3(-hwm, ym, z),
			Vector3(-hwt, yt, z),
			Vector3(-hwt * 0.55, yt + 0.03, z),
			Vector3(hwt * 0.55, yt + 0.03, z),
			Vector3(hwt, yt, z),
			Vector3(hwm, ym, z),
			Vector3(hwb, yb, z),
		]))

	# Classic black-and-white panda cruiser livery: black hood/trunk, crisp white doors & roof
	var col_black := Color(0.07, 0.08, 0.10)
	var col_black_low := Color(0.05, 0.06, 0.08)
	var col_white := Color(0.96, 0.97, 0.99)
	var col_white_low := Color(0.80, 0.82, 0.86)
	var col_dark := Color(0.05, 0.06, 0.08)
	var col_glass := Color(0.06, 0.09, 0.13)

	for i: int in rings.size() - 1:
		var r0: PackedVector3Array = rings[i]
		var r1: PackedVector3Array = rings[i + 1]
		var c_mid := Vector3(0.0, 0.55, (st[i][0] + st[i + 1][0]) * 0.5)
		var door_band: bool = (i == 3 or i == 4)
		for k: int in 8:
			var k1: int = (k + 1) % 8
			var a: Vector3 = r0[k]
			var b: Vector3 = r0[k1]
			var d: Vector3 = r1[k1]
			var e: Vector3 = r1[k]
			var hint: Vector3 = (a + b + d + e) * 0.25 - c_mid
			var is_side_door: bool = door_band and (k == 0 or k == 1 or k == 5 or k == 6)
			var is_low: bool = (k == 7 or k == 0 or k == 6)
			var col: Color
			if is_side_door:
				col = col_white_low if is_low else col_white
			else:
				col = col_black_low if is_low else col_black
			mb.flat(a, b, d, e, hint, col)

	# Front and rear end caps (black)
	_cap_ring(mb, rings[0], Vector3.FORWARD, col_black)
	_cap_ring(mb, rings[rings.size() - 1], Vector3.BACK, col_black)

	# Crisp white roof panel
	var roof_bot := PackedVector3Array([
		Vector3(-0.67, 1.35, -0.30),
		Vector3(0.67, 1.35, -0.30),
		Vector3(0.65, 1.35, 0.80),
		Vector3(-0.65, 1.35, 0.80),
	])
	var roof_top := PackedVector3Array([
		Vector3(-0.61, 1.42, -0.24),
		Vector3(0.61, 1.42, -0.24),
		Vector3(0.59, 1.42, 0.74),
		Vector3(-0.59, 1.42, 0.74),
	])
	_frustum(mb, roof_bot, roof_top, col_white)

	# Black A/C pillars and side mirrors
	for side: float in [-1.0, 1.0]:
		_pillar_box(mb, Vector3(side * 0.80, 0.88, -0.78), Vector3(side * 0.63, 1.37, -0.27), 0.085, col_black)
		_pillar_box(mb, Vector3(side * 0.79, 0.91, 1.22), Vector3(side * 0.61, 1.37, 0.77), 0.11, col_black)
		mb.box(Transform3D(Basis.IDENTITY, Vector3(side * 0.97, 0.94, -0.60)), Vector3(0.16, 0.09, 0.18), col_black)

	# Tinted cabin glass frustum
	var glass_bot := PackedVector3Array([
		Vector3(-0.81, 0.87, -0.80),
		Vector3(0.81, 0.87, -0.80),
		Vector3(0.79, 0.90, 1.22),
		Vector3(-0.79, 0.90, 1.22),
	])
	var glass_top := PackedVector3Array([
		Vector3(-0.65, 1.36, -0.28),
		Vector3(0.65, 1.36, -0.28),
		Vector3(0.63, 1.36, 0.78),
		Vector3(-0.63, 1.36, 0.78),
	])
	_frustum(mb, glass_bot, glass_top, col_glass)

	# Grille, bumper lip, rear diffuser, front police push-bar, roof lightbar mount
	mb.box(Transform3D(Basis.IDENTITY, Vector3(0.0, 0.44, -2.23)), Vector3(1.12, 0.22, 0.08), col_dark)
	mb.box(Transform3D(Basis.IDENTITY, Vector3(0.0, 0.23, -2.18)), Vector3(1.50, 0.09, 0.14), col_dark)
	mb.box(Transform3D(Basis.IDENTITY, Vector3(0.0, 0.30, 2.21)), Vector3(1.42, 0.13, 0.10), col_dark)
	# Front bullbar (2 uprights + crossbar)
	mb.box(Transform3D(Basis.IDENTITY, Vector3(-0.42, 0.48, -2.30)), Vector3(0.08, 0.44, 0.10), col_dark)
	mb.box(Transform3D(Basis.IDENTITY, Vector3(0.42, 0.48, -2.30)), Vector3(0.08, 0.44, 0.10), col_dark)
	mb.box(Transform3D(Basis.IDENTITY, Vector3(0.0, 0.56, -2.31)), Vector3(0.92, 0.08, 0.08), col_dark)
	# Lightbar base bracket
	mb.box(Transform3D(Basis.IDENTITY, Vector3(0.0, 1.445, 0.16)), Vector3(1.08, 0.05, 0.22), col_dark)

	# 4 baked wheels (10-sided cylinders resting at y = 0)
	for wp: Vector3 in [
		Vector3(-0.80, 0.33, -1.36),
		Vector3(0.80, 0.33, -1.36),
		Vector3(-0.80, 0.33, 1.34),
		Vector3(0.80, 0.33, 1.34),
	]:
		_wheel(mb, wp, 0.33, 0.24, 10, col_dark)


static func _build_cruiser_lights(mb: MeshBuilder) -> void:
	var red := Color(1.0, 0.06, 0.06)
	var white := Color(0.96, 0.98, 1.0)
	var blue := Color(0.06, 0.32, 1.0)
	# Roof lightbar (left red, center white strobe, right blue)
	mb.box(Transform3D(Basis.IDENTITY, Vector3(-0.34, 1.52, 0.16)), Vector3(0.46, 0.12, 0.26), red)
	mb.box(Transform3D(Basis.IDENTITY, Vector3(0.0, 1.52, 0.16)), Vector3(0.20, 0.10, 0.24), white)
	mb.box(Transform3D(Basis.IDENTITY, Vector3(0.34, 1.52, 0.16)), Vector3(0.46, 0.12, 0.26), blue)
	# Front push-bar red/blue strobes
	mb.box(Transform3D(Basis.IDENTITY, Vector3(-0.24, 0.62, -2.32)), Vector3(0.22, 0.08, 0.08), red)
	mb.box(Transform3D(Basis.IDENTITY, Vector3(0.24, 0.62, -2.32)), Vector3(0.22, 0.08, 0.08), blue)


static func _cap_ring(mb: MeshBuilder, ring: PackedVector3Array, hint: Vector3, col: Color) -> void:
	var n_pts: int = ring.size()
	for i: int in range(1, n_pts - 1):
		var a: Vector3 = ring[0]
		var b: Vector3 = ring[i]
		var d: Vector3 = ring[i + 1]
		var fn: Vector3 = (b - a).cross(d - a).normalized()
		if fn.dot(hint) < 0.0:
			fn = -fn
		mb.tri(a, b, d, fn, fn, fn, col)


static func _frustum(mb: MeshBuilder, bot: PackedVector3Array, top: PackedVector3Array, col: Color) -> void:
	var ctr: Vector3 = (bot[0] + bot[2] + top[0] + top[2]) * 0.25
	for i: int in 4:
		var j: int = (i + 1) % 4
		var hint: Vector3 = (bot[i] + bot[j] + top[j] + top[i]) * 0.25 - ctr
		mb.flat(bot[i], bot[j], top[j], top[i], hint, col)
	mb.flat(top[0], top[1], top[2], top[3], Vector3.UP, col)
	mb.flat(bot[0], bot[3], bot[2], bot[1], Vector3.DOWN, col)


static func _pillar_box(mb: MeshBuilder, p0: Vector3, p1: Vector3, thick: float, col: Color) -> void:
	var mid: Vector3 = (p0 + p1) * 0.5
	var dir: Vector3 = p1 - p0
	var length: float = dir.length()
	if length < 1e-4:
		return
	var y_ax: Vector3 = dir / length
	var x_ax: Vector3 = y_ax.cross(Vector3.FORWARD)
	if x_ax.length_squared() < 1e-4:
		x_ax = y_ax.cross(Vector3.RIGHT)
	x_ax = x_ax.normalized()
	var z_ax: Vector3 = x_ax.cross(y_ax).normalized()
	mb.box(Transform3D(Basis(x_ax, y_ax, z_ax), mid), Vector3(thick, length, thick), col)


static func _wheel(mb: MeshBuilder, center: Vector3, radius: float, width: float, segs: int, col: Color) -> void:
	var hw: float = width * 0.5
	var cx_l: Vector3 = center + Vector3(-hw, 0.0, 0.0)
	var cx_r: Vector3 = center + Vector3(hw, 0.0, 0.0)
	for k: int in segs:
		var a0: float = TAU * float(k) / float(segs)
		var a1: float = TAU * float(k + 1) / float(segs)
		var r0 := Vector3(0.0, cos(a0), sin(a0))
		var r1 := Vector3(0.0, cos(a1), sin(a1))
		var p0l: Vector3 = cx_l + r0 * radius
		var p1l: Vector3 = cx_l + r1 * radius
		var p0r: Vector3 = cx_r + r0 * radius
		var p1r: Vector3 = cx_r + r1 * radius
		mb.quad(p0l, p0r, p1r, p1l, r0, r0, r1, r1, col)
		mb.tri(cx_l, p0l, p1l, Vector3.LEFT, Vector3.LEFT, Vector3.LEFT, col)
		mb.tri(cx_r, p1r, p0r, Vector3.RIGHT, Vector3.RIGHT, Vector3.RIGHT, col)


func setup(p_slot: int, spawn_w: Vector3, spawn_fwd: Vector3, init_speed: float, p_edge: int, p_idx: int) -> void:
	slot = p_slot
	name = "PoliceCar_%d" % p_slot
	world_pos = spawn_w
	var fwd := Vector3(spawn_fwd.x, 0.0, spawn_fwd.z)
	world_fwd = fwd.normalized() if fwd.length_squared() > 1e-4 else Vector3.FORWARD
	speed = maxf(init_speed, 0.0)
	edge = p_edge
	edge_idx = p_idx
	repath_timer = float(p_slot) * 0.35
	stuck_timer = 0.0
	_stuck_anchor = spawn_w
	_last_seen_w = spawn_w

	_box_shape = BoxShape3D.new()
	_box_shape.size = Vector3(2.0, 1.2, 4.6)
	_collider = CharacterBody3D.new()
	_collider.name = "PoliceCol_%d" % p_slot
	_collider.top_level = true
	_collider.collision_layer = 1
	_collider.collision_mask = 1
	_collider.motion_mode = CharacterBody3D.MOTION_MODE_FLOATING
	_collider.max_slides = 4
	_collider.safe_margin = 0.02
	_collider.slide_on_ceiling = true
	_col_shape = CollisionShape3D.new()
	_col_shape.shape = _box_shape
	_col_shape.position = Vector3(0.0, 0.95, 0.0)  # bottom 0.35 m: clears the road deck, spans rails, medians, and walls
	_col_shape.disabled = false
	_collider.add_child(_col_shape)
	add_child(_collider)
	_collider_on = true

	var init_snap: Dictionary = _snap_road(world_pos, 45.0)
	if not init_snap.is_empty():
		var se: int = int(init_snap["edge"])
		var si: int = int(init_snap["i"])
		var sampled: Vector3 = _road_center(se, si)
		world_pos = _clamp_to_road(world_pos, se, si, sampled)
	_sync_pose_immediate(0.0)


func apply_origin_shift(d: Vector3) -> void:
	local_xf.origin -= d
	global_transform = local_xf
	if _collider != null:
		_collider.global_transform = local_xf
		_collider.reset_physics_interpolation()


## Player or peer body: excluded from wall sweep (player vs police stays the PLAYER_ENV_M distance push).
func ignore_body(b: PhysicsBody3D) -> void:
	if _collider != null and b != null:
		_collider.add_collision_exception_with(b)
		var r: RID = b.get_rid()
		if r.is_valid() and not _ignored_rids.has(r):
			_ignored_rids.append(r)


func get_collider_body() -> PhysicsBody3D:
	return _collider


func step(dt: float, player_w: Vector3, player_fwd: Vector3, player_speed: float, p_edge: int, p_idx: int, heat: int, evading: bool, peers: Array[PoliceCar]) -> bool:
	var rammed: bool = false
	var prev_w: Vector3 = world_pos
	var prev_fwd: Vector3 = world_fwd
	var prev_xf: Transform3D = local_xf
	var pos_xz := Vector2(world_pos.x, world_pos.z)
	var player_xz := Vector2(player_w.x, player_w.z)
	var dist_p: float = pos_xz.distance_to(player_xz)

	for peer: PoliceCar in peers:
		if peer == self or not is_instance_valid(peer):
			continue
		var pb: PhysicsBody3D = peer.get_collider_body()
		if pb != null:
			ignore_body(pb)

	if not evading:
		_last_seen_w = player_w
		repath_timer -= dt
		if repath_timer <= 0.0 or _route_pts.size() < 2:
			repath_timer = REPATH_INTERVAL
			_repath_to(p_edge, p_idx)

	# Advance along A* route polyline
	while _route_idx + 1 < _route_pts.size() and pos_xz.distance_to(_route_pts[_route_idx]) < 12.0:
		_route_idx += 1

	var pf_xz := Vector2(player_fwd.x, player_fwd.z)
	pf_xz = pf_xz.normalized() if pf_xz.length_squared() > 1e-4 else Vector2(0.0, -1.0)
	var pr_xz := Vector2(-pf_xz.y, pf_xz.x)
	var ahead_of_player: float = (pos_xz - player_xz).dot(pf_xz)
	var rolling_ahead: bool = not evading and player_speed > 8.0 and ahead_of_player > 12.0 and dist_p < 140.0 and dist_p >= BLEND_DIST

	# Lane-staying lookahead target: always follows the road spline within safe lateral bounds
	var look_m: float = clampf(14.0 + speed * 0.45, 14.0, 30.0)
	var target_xz: Vector2 = _lane_target(pos_xz, look_m, player_w, pf_xz, player_speed, p_edge, p_idx, dist_p, evading, rolling_ahead)

	# Steering yaw toward target_xz
	var to_tgt: Vector2 = target_xz - pos_xz
	var fwd_xz := Vector2(world_fwd.x, world_fwd.z)
	fwd_xz = fwd_xz.normalized() if fwd_xz.length_squared() > 1e-4 else Vector2(0.0, -1.0)
	var heading_err: float = 0.0
	if to_tgt.length_squared() > 0.25:
		var want_dir: Vector2 = to_tgt.normalized()
		heading_err = fwd_xz.angle_to(want_dir)
		var max_yaw: float = lerpf(2.8, 1.55, clampf(speed / 55.0, 0.0, 1.0))
		var turn_step: float = clampf(heading_err, -max_yaw * dt, max_yaw * dt)
		fwd_xz = fwd_xz.rotated(turn_step).normalized()
		world_fwd = Vector3(fwd_xz.x, 0.0, fwd_xz.y)

	# Target speed: curvature limit + aggressive City Racing rubber-banding while staying in lane
	var h_i: int = clampi(heat - 1, 0, HEAT_BASE_SPEED.size() - 1)
	var base_v: float = HEAT_BASE_SPEED[h_i]
	var max_v: float = HEAT_MAX_SPEED[h_i]
	var target_v: float = base_v

	if evading:
		var dist_last: float = pos_xz.distance_to(Vector2(_last_seen_w.x, _last_seen_w.z))
		target_v = 8.0 if dist_last > 18.0 else 0.0
	elif rolling_ahead:
		target_v = clampf(player_speed * 0.72, 14.0, max_v * 0.75)
	else:
		var corner_v: float = _route_corner_speed(max_v)
		var is_straight: bool = absf(heading_err) < 0.26 and corner_v >= max_v * 0.80
		if player_speed < 5.0 and dist_p < 36.0:
			# Smooth braking curve to stop at ~6 m inside the < 12 m bust radius
			target_v = minf(base_v, sqrt(maxf(2.0 * 12.0 * maxf(dist_p - 6.0, 0.0), 0.0)))
		elif dist_p > 16.0:
			if ahead_of_player > 16.0 and player_speed > 8.0:
				target_v = clampf(player_speed * 0.86, 14.0, max_v)
			else:
				var rb_mul: float = lerpf(RUBBER_BAND_MIN, RUBBER_BAND_MAX, clampf((dist_p - 20.0) / 140.0, 0.0, 1.0))
				var chase_v: float = maxf(base_v, player_speed * (rb_mul if is_straight else lerpf(1.05, rb_mul, 0.55)))
				target_v = minf(minf(chase_v, corner_v), max_v)
		else:
			# Close aggressive pacing: pull ahead / alongside in adjacent lane on the road
			var slot_lead: float = 12.0 if (slot % 3) == 0 else (4.0 if (slot % 3) == 1 else -6.0)
			var along_err: float = slot_lead - ahead_of_player
			var rb_cap: float = minf(max_v, maxf(base_v, player_speed * 1.28))
			target_v = clampf(player_speed + along_err * 0.85, 8.0, rb_cap)

		if absf(heading_err) > 0.75:
			target_v = minf(target_v, 14.0)

	var accel: float = 20.0 if target_v >= speed else 22.0
	speed = move_toward(speed, target_v, accel * dt)
	var desired_w := Vector3(world_pos.x + fwd_xz.x * speed * dt, world_pos.y, world_pos.z + fwd_xz.y * speed * dt)

	# Gentle separation from peer cruisers
	for peer: PoliceCar in peers:
		if peer == self or not is_instance_valid(peer):
			continue
		var sep := Vector2(desired_w.x - peer.world_pos.x, desired_w.z - peer.world_pos.z)
		var sd: float = sep.length()
		if sd < PEER_SEP_M and sd > 0.01:
			var push: float = (PEER_SEP_M - sd) * 0.35
			var sdir: Vector2 = sep / sd
			desired_w.x += sdir.x * push
			desired_w.z += sdir.y * push

	# Keep outside player's oriented chassis envelope (allows clean side-by-side lane passing) and detect rams
	var rel_p := Vector2(desired_w.x - player_w.x, desired_w.z - player_w.z)
	var along_p: float = rel_p.dot(pf_xz)
	var across_p: float = rel_p.dot(pr_xz)
	var ex: float = across_p / PLAYER_ENV_LAT
	var ez: float = along_p / PLAYER_ENV_LONG
	var er2: float = ex * ex + ez * ez
	if er2 < 1.0 and er2 > 1e-6:
		var inv_er: float = 1.0 / sqrt(er2)
		var push_xz: Vector2 = pf_xz * (along_p * inv_er) + pr_xz * (across_p * inv_er)
		desired_w.x = player_w.x + push_xz.x
		desired_w.z = player_w.z + push_xz.y
		if player_speed >= 10.0 and (absf(speed - player_speed) >= 6.0 or player_speed >= 15.0):
			rammed = true

	# Road height + lateral clamp BEFORE physics wall collision (never push through a wall after colliding)
	var road_info: Dictionary = _evaluate_road(desired_w, dt)
	desired_w = road_info["pos"] as Vector3
	var target_y: float = float(road_info["target_y"])
	var next_y: float = target_y
	if dt > 0.0 and absf(target_y - prev_w.y) < 4.0:
		next_y = lerpf(prev_w.y, target_y, clampf(dt * 18.0, 0.0, 1.0))
	desired_w.y = next_y

	# Real 3D physics wall/barrier sweep via CharacterBody3D move_and_slide() + thin-sheet ray guard
	_collide_and_move(prev_w, prev_fwd, prev_xf, desired_w, next_y, road_info)

	# Stuck detection (> 3 s without 4 m progress while actively chasing outside close range)
	if not evading and dist_p > 14.0:
		if world_pos.distance_to(_stuck_anchor) > STUCK_MOVE_M:
			_stuck_anchor = world_pos
			stuck_timer = 0.0
		else:
			stuck_timer += dt
			if stuck_timer > STUCK_TIME:
				_snap_back_to_road(p_edge, p_idx)
				stuck_timer = 0.0
				_stuck_anchor = world_pos
				snap_back_count += 1
	else:
		stuck_timer = 0.0
		_stuck_anchor = world_pos

	return rammed


## Construct a lane-staying steering target along the road spline (never cuts across medians, rails, or > 4 m laterally).
func _lane_target(pos_xz: Vector2, look_m: float, player_w: Vector3, pf_xz: Vector2, player_speed: float, p_edge: int, p_idx: int, dist_p: float, evading: bool, rolling_ahead: bool) -> Vector2:
	var road_tgt: Vector2
	var close_moving: bool = not evading and player_speed > 5.0 and dist_p < BLEND_DIST
	if close_moving and p_edge >= 0 and p_edge < RoadGraph.e_pts.size():
		# Continue looking down the player's road spline past the player so cruisers can pull alongside/ahead smoothly
		var p_tan: Vector3 = RoadGraph.tangent(p_edge, clampi(p_idx, 0, RoadGraph.e_pts[p_edge].size() - 1))
		var p_dir: float = 1.0 if (p_tan.x * pf_xz.x + p_tan.z * pf_xz.y) >= 0.0 else -1.0
		var step_m: float = maxf(RoadGraph.e_step[p_edge], 0.1)
		var base_s: float = float(edge_idx if edge == p_edge else p_idx) * step_m
		var ahead_s: float = clampf(base_s + p_dir * look_m, 0.0, RoadGraph.edge_length(p_edge))
		var sp_ahead: Vector3 = RoadGraph.sample(p_edge, ahead_s)
		if Vector2(sp_ahead.x, sp_ahead.z).distance_to(pos_xz) >= 6.0:
			road_tgt = Vector2(sp_ahead.x, sp_ahead.z)
		else:
			road_tgt = pos_xz + pf_xz * look_m
	elif rolling_ahead and edge >= 0 and edge < RoadGraph.e_pts.size():
		var road_dir: Vector3 = RoadGraph.tangent(edge, clampi(edge_idx, 0, RoadGraph.e_pts[edge].size() - 1))
		var rd_xz := Vector2(road_dir.x, road_dir.z)
		rd_xz = rd_xz.normalized() if rd_xz.length_squared() > 1e-4 else pf_xz
		if rd_xz.dot(pf_xz) < 0.0:
			rd_xz = -rd_xz
		road_tgt = pos_xz + rd_xz * look_m
	else:
		road_tgt = _route_lookahead(pos_xz, look_m)

	if RoadGraph.e_pts.is_empty():
		return road_tgt

	var tgt_w := Vector3(road_tgt.x, world_pos.y, road_tgt.y)
	var snap: Dictionary = _snap_road(tgt_w, 45.0)
	if snap.is_empty():
		return road_tgt

	var se: int = int(snap["edge"])
	var si: int = int(snap["i"])
	var center: Vector3 = _road_center(se, si)
	var tan_v: Vector3 = RoadGraph.tangent(se, si)
	tan_v.y = 0.0
	var rt_v: Vector3 = RoadGraph.right(se, si)
	rt_v.y = 0.0
	if tan_v.length_squared() < 1e-4 or rt_v.length_squared() < 1e-4:
		return road_tgt
	tan_v = tan_v.normalized()
	rt_v = rt_v.normalized()
	var rt_xz := Vector2(rt_v.x, rt_v.z)
	var center_xz := Vector2(center.x, center.z)

	var travel_xz: Vector2 = road_tgt - pos_xz
	if travel_xz.length_squared() < 0.25:
		travel_xz = Vector2(world_fwd.x, world_fwd.z)
	var dir_sign: int = 1 if (travel_xz.x * tan_v.x + travel_xz.y * tan_v.z) >= 0.0 else -1
	var bounds: Vector2 = _lateral_bounds(se, si, float(dir_sign))
	var lat_min: float = bounds.x
	var lat_max: float = bounds.y

	var default_lat: float = clampf(float(dir_sign) * RoadGraph.lane_offset(se, si, dir_sign), lat_min, lat_max)
	var want_lat: float = default_lat

	if not evading and dist_p < BLEND_DIST:
		var blend: float = clampf(1.0 - dist_p / BLEND_DIST, 0.0, 1.0)
		var p_lat: float = (player_w.x - center.x) * rt_v.x + (player_w.z - center.z) * rt_v.z
		if player_speed > 5.0:
			var intercept_lat: float = p_lat
			var side_off: float = 3.2
			match slot % 3:
				0:
					if p_lat - side_off >= lat_min:
						intercept_lat = p_lat - side_off
					else:
						intercept_lat = p_lat + side_off
				1:
					if p_lat + side_off <= lat_max:
						intercept_lat = p_lat + side_off
					else:
						intercept_lat = p_lat - side_off
				_:
					intercept_lat = p_lat
			intercept_lat = clampf(intercept_lat, lat_min, lat_max)
			want_lat = clampf(lerpf(default_lat, intercept_lat, blend), lat_min, lat_max)
		else:
			# Stationary player: approach cleanly along the road spline inside the bust radius
			want_lat = clampf(lerpf(default_lat, clampf(p_lat, lat_min, lat_max), blend), lat_min, lat_max)
			if dist_p < 22.0:
				var p_clamped: Vector3 = _clamp_to_road(player_w, se, si, center)
				return Vector2(p_clamped.x, p_clamped.z)

	return center_xz + rt_xz * want_lat


## Returns [lat_min, lat_max] along RoadGraph.right(e, i) keeping the cruiser on pavement,
## clear of undivided highway medians, and within MAX_LATERAL_M (~4 m) of the road spline.
func _lateral_bounds(e: int, i: int, fallback_side: float) -> Vector2:
	var hw: float = RoadGraph.e_width[e] * 0.5
	var is_undivided_hw: bool = RoadGraph.e_type[e] == RoadGraph.HIGHWAY and not RoadGraph.divided(e)
	if is_undivided_hw:
		var side: float = _median_side if (_median_edge == e and _median_side != 0.0) else (1.0 if fallback_side >= 0.0 else -1.0)
		var lo: float = MEDIAN_HALF_W + CAR_HALF_W
		var slab_hi: float = RoadGraph.side_hw(e, i, side, hw) - CAR_HALF_W
		var hi: float = maxf(minf(slab_hi, MAX_LATERAL_M), lo)
		return Vector2(lo, hi) if side > 0.0 else Vector2(-hi, -lo)
	var l_hi: float = maxf(minf(RoadGraph.side_hw(e, i, -1.0, hw) - CAR_HALF_W, MAX_LATERAL_M), 0.0)
	var r_hi: float = maxf(minf(RoadGraph.side_hw(e, i, 1.0, hw) - CAR_HALF_W, MAX_LATERAL_M), 0.0)
	return Vector2(-l_hi, r_hi)


## Move the CharacterBody3D via move_and_slide(), verify against thin-sheet tunneling with a mid-height ray,
## and guard yaw rotation so box corners cannot swing through a barrier.
func _collide_and_move(prev_w: Vector3, prev_fwd: Vector3, prev_xf: Transform3D, desired_w: Vector3, next_y: float, road_info: Dictionary) -> void:
	if _collider == null or not _collider_on or not is_inside_tree():
		world_pos = desired_w
		_apply_pose(road_info, prev_xf, prev_fwd, false)
		return

	var motion := Vector3(desired_w.x - prev_w.x, desired_w.y - prev_w.y, desired_w.z - prev_w.z)
	_collider.global_transform = prev_xf
	var hit_wall: bool = false
	var wall_n := Vector3.ZERO
	var resolved_local: Vector3 = prev_xf.origin

	if motion.length_squared() > 1e-8:
		var phys_dt: float = maxf(get_physics_process_delta_time(), 1e-4)
		_collider.velocity = motion / phys_dt
		_collider.move_and_slide()
		resolved_local = _collider.global_position

		var n_cols: int = _collider.get_slide_collision_count()
		for ci: int in n_cols:
			var col: KinematicCollision3D = _collider.get_slide_collision(ci)
			var cn: Vector3 = col.get_normal()
			if cn.y <= 0.7:
				var hn := Vector3(cn.x, 0.0, cn.z)
				if hn.length_squared() > 1e-4:
					wall_n += hn.normalized()
					hit_wall = true

		# Backstop ray at barrier mid-height (0.65 m): guarantees center never crosses a 0-thickness barrier sheet
		var space: PhysicsDirectSpaceState3D = _collider.get_world_3d().direct_space_state
		if space != null and prev_xf.origin.distance_squared_to(resolved_local) > 1e-6:
			var excl: Array[RID] = _build_exclude_rids()
			var ray_from: Vector3 = prev_xf.origin + Vector3(0.0, 0.65, 0.0)
			var ray_to: Vector3 = resolved_local + Vector3(0.0, 0.65, 0.0)
			var rq: PhysicsRayQueryParameters3D = PhysicsRayQueryParameters3D.create(ray_from, ray_to, 1, excl)
			rq.hit_back_faces = true
			rq.hit_from_inside = false
			var rh: Dictionary = space.intersect_ray(rq)
			if not rh.is_empty():
				var rhn: Vector3 = rh["normal"] as Vector3
				if rhn.y <= 0.7:
					var rhp: Vector3 = rh["position"] as Vector3
					var h_rhn := Vector3(rhn.x, 0.0, rhn.z)
					if h_rhn.length_squared() > 1e-4:
						h_rhn = h_rhn.normalized()
						wall_n += h_rhn
					var step_vec := Vector3(resolved_local.x - prev_xf.origin.x, 0.0, resolved_local.z - prev_xf.origin.z)
					var step_len: float = step_vec.length()
					if step_len > 1e-4:
						var hit_dist: float = Vector3(rhp.x - prev_xf.origin.x, 0.0, rhp.z - prev_xf.origin.z).length()
						var safe_dist: float = maxf(hit_dist - CAR_HALF_W, 0.0)
						var clamped_ratio: float = clampf(safe_dist / step_len, 0.0, 1.0)
						resolved_local.x = lerpf(prev_xf.origin.x, resolved_local.x, clamped_ratio)
						resolved_local.z = lerpf(prev_xf.origin.z, resolved_local.z, clamped_ratio)
					else:
						resolved_local.x = prev_xf.origin.x
						resolved_local.z = prev_xf.origin.z
					hit_wall = true

	world_pos = Origin.to_world(resolved_local)
	world_pos.y = next_y

	if hit_wall and wall_n.length_squared() > 1e-4:
		wall_n = wall_n.normalized()
		var impact: float = absf(world_fwd.dot(wall_n))
		var slid_fwd: Vector3 = world_fwd.slide(wall_n)
		slid_fwd.y = 0.0
		if slid_fwd.length_squared() > 1e-4:
			world_fwd = slid_fwd.normalized()
		speed *= clampf(1.0 - impact * 0.7, 0.25, 0.92)
		wall_hits += 1

	# Update lateral telemetry after collision resolution
	if not RoadGraph.e_pts.is_empty():
		var se: int = int(road_info.get("edge", -1))
		var si: int = int(road_info.get("i", 0))
		if se >= 0:
			var c: Vector3 = _road_center(se, si)
			var rt: Vector3 = RoadGraph.right(se, si)
			rt.y = 0.0
			if rt.length_squared() > 1e-4:
				last_lateral_m = absf(Vector3(world_pos.x - c.x, 0.0, world_pos.z - c.z).dot(rt.normalized()))

	_apply_pose(road_info, prev_xf, prev_fwd, true)


func _build_exclude_rids() -> Array[RID]:
	var excl: Array[RID] = _ignored_rids.duplicate()
	if _collider != null:
		var self_rid: RID = _collider.get_rid()
		if self_rid.is_valid():
			excl.append(self_rid)
	return excl


func _apply_pose(road_info: Dictionary, prev_xf: Transform3D, prev_fwd: Vector3, guard_rotation: bool) -> void:
	var up_n: Vector3 = road_info.get("up_n", Vector3.UP) as Vector3
	var t_road: Vector3 = road_info.get("t_road", world_fwd) as Vector3
	var cand_basis: Basis = _pose_basis(world_fwd, up_n, t_road)
	var local_origin: Vector3 = Origin.to_local(world_pos)
	var final_basis: Basis = cand_basis

	if guard_rotation and _collider != null and _box_shape != null and is_inside_tree():
		var space: PhysicsDirectSpaceState3D = _collider.get_world_3d().direct_space_state
		if space != null:
			var q := PhysicsShapeQueryParameters3D.new()
			q.shape = _box_shape
			q.transform = Transform3D(cand_basis, local_origin) * Transform3D(Basis.IDENTITY, _col_shape.position)
			q.collision_mask = 1
			q.exclude = _build_exclude_rids()
			var rest: Dictionary = space.get_rest_info(q)
			if not rest.is_empty():
				var rn: Vector3 = rest["normal"] as Vector3
				if rn.y <= 0.7:
					final_basis = prev_xf.basis
					world_fwd = prev_fwd

	local_xf = Transform3D(final_basis, local_origin)
	global_transform = local_xf
	if _collider != null:
		_collider.global_transform = local_xf


func _pose_basis(fwd_in: Vector3, up_in: Vector3, t_road: Vector3) -> Basis:
	var fwd_3d: Vector3 = fwd_in
	var horiz_fwd := Vector3(fwd_in.x, 0.0, fwd_in.z)
	if horiz_fwd.length_squared() > 1e-4:
		horiz_fwd = horiz_fwd.normalized()
		var slope_y: float = t_road.y if t_road.dot(horiz_fwd) >= 0.0 else -t_road.y
		fwd_3d = Vector3(horiz_fwd.x, clampf(slope_y, -0.25, 0.25), horiz_fwd.z).normalized()
	var up_n: Vector3 = up_in
	var right_n: Vector3 = fwd_3d.cross(up_n)
	if right_n.length_squared() < 1e-4:
		right_n = Vector3.RIGHT
	else:
		right_n = right_n.normalized()
	up_n = right_n.cross(fwd_3d).normalized()
	if up_n.y < 0.0:
		up_n = -up_n
		right_n = -right_n
	return Basis(right_n, up_n, -fwd_3d)


func _repath_to(p_edge: int, p_idx: int) -> void:
	if RoadGraph.e_pts.is_empty() or p_edge < 0:
		return
	var snap: Dictionary = RoadGraph.nearest_point(world_pos, 80.0)
	if snap.is_empty():
		snap = GpsRoute._snap_xz(Vector2(world_pos.x, world_pos.z), 250.0)
	if snap.is_empty():
		return
	edge = int(snap["edge"])
	edge_idx = int(snap["i"])
	var solved: Dictionary = GpsRoute._solve(edge, edge_idx, p_edge, p_idx)
	if bool(solved.get("ok", false)):
		_route_pts = solved["pts"] as PackedVector2Array
		_route_idx = 0
		# Skip past points already behind us
		var pos_xz := Vector2(world_pos.x, world_pos.z)
		while _route_idx + 1 < _route_pts.size() and pos_xz.distance_to(_route_pts[_route_idx]) < 10.0:
			_route_idx += 1
	else:
		_route_pts = PackedVector2Array()
		_route_idx = 0


func _route_lookahead(pos_xz: Vector2, look_m: float) -> Vector2:
	if _route_pts.size() < 2 or _route_idx >= _route_pts.size():
		return pos_xz + Vector2(world_fwd.x, world_fwd.z) * look_m
	var acc: float = pos_xz.distance_to(_route_pts[_route_idx])
	if acc >= look_m or _route_idx >= _route_pts.size() - 1:
		return _route_pts[_route_idx]
	for k: int in range(_route_idx, _route_pts.size() - 1):
		var a: Vector2 = _route_pts[k]
		var b: Vector2 = _route_pts[k + 1]
		var seg: float = a.distance_to(b)
		if acc + seg >= look_m and seg > 1e-4:
			var t: float = clampf((look_m - acc) / seg, 0.0, 1.0)
			return a.lerp(b, t)
		acc += seg
	return _route_pts[_route_pts.size() - 1]


func _route_corner_speed(max_v: float) -> float:
	if _route_pts.size() < 3 or _route_idx >= _route_pts.size() - 2:
		return max_v
	var v_cap: float = max_v
	var s: float = 0.0
	var lim: int = mini(_route_idx + 10, _route_pts.size() - 2)
	for k: int in range(_route_idx, lim):
		var a: Vector2 = _route_pts[k + 1] - _route_pts[k]
		var b: Vector2 = _route_pts[k + 2] - _route_pts[k + 1]
		var la: float = a.length()
		var lb: float = b.length()
		s += la
		if la < 1.0 or lb < 1.0:
			continue
		var ang: float = absf(a.angle_to(b))
		if ang < 0.06:
			continue
		var rad: float = maxf((la + lb) * 0.5 / ang, 10.0)
		var v_turn: float = sqrt(0.95 * 9.81 * rad + 2.0 * 9.0 * maxf(s - 6.0, 0.0))
		v_cap = minf(v_cap, maxf(v_turn, 13.0))
	return v_cap


func _snap_back_to_road(p_edge: int, p_idx: int) -> void:
	if RoadGraph.e_pts.is_empty():
		return
	var snap: Dictionary = RoadGraph.nearest_point(world_pos, 200.0)
	if snap.is_empty():
		snap = GpsRoute._snap_xz(Vector2(world_pos.x, world_pos.z), 600.0)
	if snap.is_empty():
		return
	edge = int(snap["edge"])
	edge_idx = int(snap["i"])
	var center: Vector3 = snap["pos"] as Vector3
	var tan_v: Vector3 = RoadGraph.tangent(edge, edge_idx)
	tan_v.y = 0.0
	if tan_v.length_squared() > 1e-4:
		var tn: Vector3 = tan_v.normalized()
		if tn.dot(world_fwd) < 0.0:
			tn = -tn
		world_fwd = tn
	var dir_sign: int = 1 if world_fwd.dot(RoadGraph.tangent(edge, edge_idx)) >= 0.0 else -1
	var rt: Vector3 = RoadGraph.right(edge, edge_idx)
	rt.y = 0.0
	if rt.length_squared() > 1e-4:
		rt = rt.normalized()
		var bounds: Vector2 = _lateral_bounds(edge, edge_idx, float(dir_sign))
		var lat: float = clampf(float(dir_sign) * RoadGraph.lane_offset(edge, edge_idx, dir_sign), bounds.x, bounds.y)
		world_pos = center + rt * lat
	else:
		world_pos = center
	speed = maxf(speed, 12.0)
	_repath_to(p_edge, p_idx)
	repath_timer = REPATH_INTERVAL
	_sync_pose_immediate(0.0)


func _snap_road(wpos: Vector3, max_d: float) -> Dictionary:
	if RoadGraph.e_pts.is_empty():
		return {}
	var snap: Dictionary = RoadGraph.nearest_point(wpos, max_d)
	if snap.is_empty():
		snap = GpsRoute._snap_xz(Vector2(wpos.x, wpos.z), max_d * 1.8)
	return snap


func _road_center(se: int, si: int) -> Vector3:
	var step_m: float = maxf(RoadGraph.e_step[se], 0.1)
	var s: float = float(si) * step_m
	var sampled: Vector3 = RoadGraph.sample(se, s)
	if sampled.y == sampled.y:
		return sampled
	return RoadGraph.e_pts[se][clampi(si, 0, RoadGraph.e_pts[se].size() - 1)]


func _evaluate_road(cand_w: Vector3, dt: float) -> Dictionary:
	var out_pos: Vector3 = cand_w
	var target_y: float = cand_w.y
	var up_n: Vector3 = Vector3.UP
	var t_road: Vector3 = world_fwd
	var se: int = -1
	var si: int = 0
	if not RoadGraph.e_pts.is_empty():
		var snap: Dictionary = RoadGraph.nearest_point(cand_w, 45.0)
		if snap.is_empty() and dt > 0.0:
			_snap_back_to_road(-1, 0)  # > 45 m off the graph: back onto the nearest road
			snap_back_count += 1
			out_pos = world_pos
			snap = RoadGraph.nearest_point(out_pos, 45.0)
		if snap.is_empty():
			snap = GpsRoute._snap_xz(Vector2(out_pos.x, out_pos.z), 80.0)
		if not snap.is_empty():
			se = int(snap["edge"])
			si = int(snap["i"])
			edge = se
			edge_idx = si
			var pts: PackedVector3Array = RoadGraph.e_pts[se]
			target_y = _sample_segment_y(pts, si, out_pos)
			var sampled: Vector3 = _road_center(se, si)
			if sampled.y == sampled.y:  # not NaN
				target_y = sampled.y
				out_pos = _clamp_to_road(out_pos, se, si, sampled)
			t_road = RoadGraph.tangent(se, si)
			if t_road.dot(world_fwd) < 0.0:
				t_road = -t_road
			var rt_r: Vector3 = RoadGraph.right(se, si)
			var u_cand: Vector3 = rt_r.cross(t_road)
			if u_cand.length_squared() > 1e-4 and u_cand.y > 0.55:
				up_n = u_cand.normalized()
	return {"pos": out_pos, "target_y": target_y, "up_n": up_n, "t_road": t_road, "edge": se, "i": si}


func _sync_pose_immediate(dt: float) -> void:
	var info: Dictionary = _evaluate_road(world_pos, dt)
	world_pos = info["pos"] as Vector3
	world_pos.y = float(info["target_y"])
	var b: Basis = _pose_basis(world_fwd, info["up_n"] as Vector3, info["t_road"] as Vector3)
	local_xf = Transform3D(b, Origin.to_local(world_pos))
	global_transform = local_xf
	if _collider != null:
		_collider.global_transform = local_xf
		_collider.reset_physics_interpolation()


## Keep the cruiser on the paved slab, never across an undivided highway median, and within MAX_LATERAL_M (~4 m) of the spline.
func _clamp_to_road(pos: Vector3, e: int, i: int, center: Vector3) -> Vector3:
	var rt: Vector3 = RoadGraph.right(e, i)
	rt.y = 0.0
	if rt.length_squared() < 1e-4:
		return pos
	rt = rt.normalized()
	var lat: float = Vector3(pos.x - center.x, 0.0, pos.z - center.z).dot(rt)
	var is_undivided_hw: bool = RoadGraph.e_type[e] == RoadGraph.HIGHWAY and not RoadGraph.divided(e)
	var side: float = 1.0 if lat >= 0.0 else -1.0
	if is_undivided_hw:
		if _median_edge == e and _median_side != 0.0:
			side = _median_side
		else:
			_median_edge = e
			_median_side = side
	else:
		_median_edge = -1
		_median_side = 0.0
	var bounds: Vector2 = _lateral_bounds(e, i, side)
	var clamped_lat: float = clampf(lat, bounds.x, bounds.y)
	last_lateral_m = absf(clamped_lat)
	var shift: float = clamped_lat - lat
	return Vector3(pos.x + rt.x * shift, pos.y, pos.z + rt.z * shift)


static func _sample_segment_y(pts: PackedVector3Array, idx: int, wpos: Vector3) -> float:
	var n_pts: int = pts.size()
	if n_pts < 2:
		return pts[0].y if n_pts == 1 else wpos.y
	var p: Vector3 = pts[idx]
	var best_y: float = p.y
	var best_d2: float = 1e12
	var w2 := Vector2(wpos.x, wpos.z)
	for nb: int in [idx - 1, idx + 1]:
		if nb < 0 or nb >= n_pts:
			continue
		var q: Vector3 = pts[nb]
		var a2 := Vector2(p.x, p.z)
		var b2 := Vector2(q.x, q.z)
		var ab: Vector2 = b2 - a2
		var l2: float = ab.length_squared()
		if l2 < 1e-4:
			continue
		var t: float = clampf((w2 - a2).dot(ab) / l2, 0.0, 1.0)
		var proj: Vector2 = a2 + ab * t
		var d2: float = w2.distance_squared_to(proj)
		if d2 < best_d2:
			best_d2 = d2
			best_y = lerpf(p.y, q.y, t)
	return best_y
