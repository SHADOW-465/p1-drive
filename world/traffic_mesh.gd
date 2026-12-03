class_name TrafficMesh
extends RefCounted
## NPC traffic meshes: Kenney Car Kit (CC0) cars baked to ~2k tris by tools/bake_traffic_meshes.gd
## (wheels baked in, faces -Z, tyres at y = 0). Surface "paint" (vertex_color_use_as_albedo) is tinted by the
## MultiMesh instance colour; "trim" keeps the Kenney colormap texture (taxi is all trim). car_meshes() falls back to the
## low-poly procedural sedan ArrayMesh (~436 tris, 2 materials, wheels baked in) and
## contact-shadow quad for pooled MultiMesh NPC traffic. Faces -Z, tires rest at y = 0.
## Surface 0 uses vertex_color_use_as_albedo so MultiMesh.use_colors tints body paint only;
## Surface 1 (tinted glass, wheels, grilles) keeps its own dark charcoal material.

const COLORS: PackedColorArray = [
	Color(0.86, 0.87, 0.89),  # Alpine White
	Color(0.55, 0.58, 0.63),  # Silver Metallic
	Color(0.18, 0.20, 0.24),  # Graphite Grey
	Color(0.74, 0.08, 0.09),  # Crimson Red
	Color(0.08, 0.26, 0.70),  # Cobalt Blue
	Color(0.08, 0.32, 0.16),  # Forest Green
	Color(0.78, 0.60, 0.14),  # Warm Gold
	Color(0.82, 0.32, 0.05),  # Burnt Orange
]

## Baked from assets/models/cc0_cars/*.glb (re-run tools/bake_traffic_meshes.gd after changing a model)
const CAR_MESHES: PackedStringArray = [
	"res://assets/models/cc0_cars/baked/sedan.res",
	"res://assets/models/cc0_cars/baked/taxi.res",
	"res://assets/models/cc0_cars/baked/suv.res",
	"res://assets/models/cc0_cars/baked/hatchback-sports.res",
	"res://assets/models/cc0_cars/baked/van.res",
	"res://assets/models/cc0_cars/baked/sedan-sports.res",
]

static var _sedan_mesh: ArrayMesh = null
static var _shadow_mesh: PlaneMesh = null
static var _car_meshes: Array[ArrayMesh] = []


static func car_meshes() -> Array[ArrayMesh]:
	if not _car_meshes.is_empty():
		return _car_meshes
	for p: String in CAR_MESHES:
		if ResourceLoader.exists(p):
			_car_meshes.append(load(p) as ArrayMesh)
	if _car_meshes.is_empty():
		push_warning("TrafficMesh: baked car meshes missing, using the procedural sedan")
		_car_meshes.append(sedan_mesh())
	return _car_meshes


static func sedan_mesh() -> ArrayMesh:
	if _sedan_mesh != null:
		return _sedan_mesh
	var body_mb := MeshBuilder.new()
	var trim_mb := MeshBuilder.new()
	_build_body(body_mb)
	_build_trim_and_wheels(trim_mb)

	var body_mat := StandardMaterial3D.new()
	body_mat.albedo_color = Color.WHITE
	body_mat.vertex_color_use_as_albedo = true
	body_mat.metallic = 0.25
	body_mat.roughness = 0.30

	var trim_mat := StandardMaterial3D.new()
	trim_mat.albedo_color = Color(0.08, 0.09, 0.11)
	trim_mat.vertex_color_use_as_albedo = false
	trim_mat.metallic = 0.18
	trim_mat.roughness = 0.24

	var m := ArrayMesh.new()
	_add_surface(m, body_mb, body_mat)
	_add_surface(m, trim_mb, trim_mat)
	_sedan_mesh = m
	return _sedan_mesh


static func contact_shadow_mesh() -> PlaneMesh:
	if _shadow_mesh != null:
		return _shadow_mesh
	var g := Gradient.new()
	g.colors = PackedColorArray([Color(0.0, 0.0, 0.0, 0.78), Color(0.0, 0.0, 0.0, 0.0)])
	g.offsets = PackedFloat32Array([0.52, 1.0])
	var tex := GradientTexture2D.new()
	tex.gradient = g
	tex.fill = GradientTexture2D.FILL_RADIAL
	tex.fill_from = Vector2(0.5, 0.5)
	tex.fill_to = Vector2(0.5, 0.0)
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.albedo_texture = tex
	mat.disable_receive_shadows = true
	var pm := PlaneMesh.new()
	pm.size = Vector2(2.45, 5.15)
	pm.material = mat
	_shadow_mesh = pm
	return _shadow_mesh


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


static func _build_body(mb: MeshBuilder) -> void:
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
		var ring := PackedVector3Array([
			Vector3(-hwb, yb, z),
			Vector3(-hwm, ym, z),
			Vector3(-hwt, yt, z),
			Vector3(-hwt * 0.55, yt + 0.03, z),
			Vector3(hwt * 0.55, yt + 0.03, z),
			Vector3(hwt, yt, z),
			Vector3(hwm, ym, z),
			Vector3(hwb, yb, z),
		])
		rings.append(ring)

	var col_main := Color(1.0, 1.0, 1.0)
	var col_low := Color(0.84, 0.84, 0.86)
	for i: int in rings.size() - 1:
		var r0: PackedVector3Array = rings[i]
		var r1: PackedVector3Array = rings[i + 1]
		var c_mid: Vector3 = Vector3(0.0, 0.55, (st[i][0] + st[i + 1][0]) * 0.5)
		for k: int in 8:
			var k1: int = (k + 1) % 8
			var a: Vector3 = r0[k]
			var b: Vector3 = r0[k1]
			var d: Vector3 = r1[k1]
			var e: Vector3 = r1[k]
			var hint: Vector3 = (a + b + d + e) * 0.25 - c_mid
			var col: Color = col_low if (k == 7 or k == 0 or k == 6) else col_main
			mb.flat(a, b, d, e, hint, col)

	# Front and rear end caps
	_cap_ring(mb, rings[0], Vector3.FORWARD, col_main)
	_cap_ring(mb, rings[rings.size() - 1], Vector3.BACK, col_main)

	# Painted roof panel (tapered slab sitting on top of the cabin greenhouse)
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
	_frustum(mb, roof_bot, roof_top, col_main)

	# A-pillars and C-pillars (painted bodywork framing the glass)
	for side: float in [-1.0, 1.0]:
		_pillar_box(mb, Vector3(side * 0.80, 0.88, -0.78), Vector3(side * 0.63, 1.37, -0.27), 0.085, col_main)
		_pillar_box(mb, Vector3(side * 0.79, 0.91, 1.22), Vector3(side * 0.61, 1.37, 0.77), 0.11, col_main)
		# Side mirrors
		mb.box(Transform3D(Basis.IDENTITY, Vector3(side * 0.97, 0.94, -0.60)), Vector3(0.16, 0.09, 0.18), col_main)


static func _build_trim_and_wheels(mb: MeshBuilder) -> void:
	var dark := Color(0.08, 0.09, 0.11)
	# Cabin tinted glass frustum (windshield, rear glass, side windows)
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
	_frustum(mb, glass_bot, glass_top, dark)

	# Front grille, lower front bumper lip, rear diffuser trim
	mb.box(Transform3D(Basis.IDENTITY, Vector3(0.0, 0.44, -2.23)), Vector3(1.12, 0.22, 0.08), dark)
	mb.box(Transform3D(Basis.IDENTITY, Vector3(0.0, 0.23, -2.18)), Vector3(1.50, 0.09, 0.14), dark)
	mb.box(Transform3D(Basis.IDENTITY, Vector3(0.0, 0.30, 2.21)), Vector3(1.42, 0.13, 0.10), dark)

	# 4 baked wheels (10-sided cylinders resting at y = 0, radius 0.33, width 0.24)
	for wp: Vector3 in [
		Vector3(-0.80, 0.33, -1.36),
		Vector3(0.80, 0.33, -1.36),
		Vector3(-0.80, 0.33, 1.34),
		Vector3(0.80, 0.33, 1.34),
	]:
		_wheel(mb, wp, 0.33, 0.24, 10, dark)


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
	var basis := Basis(x_ax, y_ax, z_ax)
	mb.box(Transform3D(basis, mid), Vector3(thick, length, thick), col)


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
