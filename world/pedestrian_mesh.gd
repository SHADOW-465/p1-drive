class_name PedestrianMesh
extends RefCounted
## Sidewalk pedestrian meshes: Quaternius CC0 low-poly humans baked to <= 1,900 tris by
## tools/bake_people_meshes.gd (relaxed idle pose, facing -Z, feet at y = 0, ~1.66-1.75 m tall).
## Surface 0 ("outfit") uses vertex_color_use_as_albedo so MultiMesh.use_colors varies the shirt/dress;
## surface 1 ("body") keeps skin, hair, eyes, pants and shoes via a palette texture.
## Falls back to a procedural low-poly mesh only if the baked .res files are missing.

const SHIRTS: PackedColorArray = [
	Color(0.92, 0.92, 0.90),  # white
	Color(0.14, 0.15, 0.18),  # black
	Color(0.20, 0.30, 0.55),  # navy
	Color(0.62, 0.12, 0.14),  # red
	Color(0.85, 0.66, 0.22),  # mustard
	Color(0.30, 0.48, 0.32),  # olive
	Color(0.55, 0.56, 0.60),  # grey
	Color(0.80, 0.52, 0.58),  # pink
	Color(0.42, 0.62, 0.78),  # sky
	Color(0.48, 0.34, 0.24),  # tan
]

## Baked from assets/models/cc0_people/*.glb (re-run tools/bake_people_meshes.gd after changing a model)
const PEOPLE_MESHES: PackedStringArray = [
	"res://assets/models/cc0_people/baked/man.res",
	"res://assets/models/cc0_people/baked/woman_a.res",
	"res://assets/models/cc0_people/baked/woman_b.res",
]

static var _mesh: ArrayMesh = null
static var _meshes: Array[ArrayMesh] = []


static func meshes() -> Array[ArrayMesh]:
	if not _meshes.is_empty():
		return _meshes
	for p: String in PEOPLE_MESHES:
		if ResourceLoader.exists(p):
			var m: ArrayMesh = load(p) as ArrayMesh
			if m != null:
				_meshes.append(m)
	if _meshes.is_empty():
		push_warning("PedestrianMesh: baked people meshes missing, using procedural fallback")
		_meshes.append(_procedural_mesh())
	return _meshes


static func mesh() -> ArrayMesh:
	return meshes()[0]


static func _procedural_mesh() -> ArrayMesh:
	if _mesh != null:
		return _mesh
	var shirt := MeshBuilder.new()
	var skin := MeshBuilder.new()
	var dark := MeshBuilder.new()
	var w := Color.WHITE
	for sx: float in [-1.0, 1.0]:
		dark.box(Transform3D(Basis.IDENTITY, Vector3(0.095 * sx, 0.44, 0.0)), Vector3(0.15, 0.88, 0.17), w)
		shirt.box(Transform3D(Basis(Vector3.BACK, 0.06 * sx), Vector3(0.255 * sx, 1.18, 0.0)), Vector3(0.10, 0.50, 0.12), w)
	_frustum(shirt, [Vector4(0.86, 0.19, 0.12, 0.0), Vector4(1.25, 0.21, 0.13, 0.0), Vector4(1.45, 0.20, 0.11, 0.0)], 8, true)
	_frustum(skin, [Vector4(1.44, 0.06, 0.06, 0.0), Vector4(1.53, 0.09, 0.10, -0.01), Vector4(1.67, 0.10, 0.11, 0.0)], 6, false)
	_frustum(dark, [Vector4(1.66, 0.106, 0.118, 0.01), Vector4(1.78, 0.08, 0.09, 0.015)], 6, true)

	var m := ArrayMesh.new()
	_add(m, shirt, Color.WHITE, true)
	_add(m, skin, Color(0.78, 0.58, 0.45), false)
	_add(m, dark, Color(0.10, 0.11, 0.14), false)
	_mesh = m
	return _mesh


## Stacked elliptical rings (x = y, y = rx, z = rz, w = z shift), n sides, open bottom, optional top cap.
static func _frustum(mb: MeshBuilder, rings: Array, n: int, cap_top: bool) -> void:
	var pts: Array[PackedVector3Array] = []
	for r: Vector4 in rings:
		var ring := PackedVector3Array()
		for k: int in n:
			var a: float = TAU * (float(k) + 0.5) / float(n)
			ring.append(Vector3(cos(a) * r.y, r.x, sin(a) * r.z + r.w))
		pts.append(ring)
	for j: int in pts.size() - 1:
		var c := Vector3(0.0, (rings[j].x + rings[j + 1].x) * 0.5, 0.0)
		for k: int in n:
			var k1: int = (k + 1) % n
			var a: Vector3 = pts[j][k]
			var b: Vector3 = pts[j][k1]
			var hint: Vector3 = (a + b) * 0.5 - c
			hint.y = 0.0
			mb.flat(a, b, pts[j + 1][k1], pts[j + 1][k], hint, Color.WHITE)
	if cap_top:
		var top: PackedVector3Array = pts[pts.size() - 1]
		for k: int in range(1, n - 1):
			mb.tri(top[0], top[k], top[k + 1], Vector3.UP, Vector3.UP, Vector3.UP, Color.WHITE)


static func _add(m: ArrayMesh, mb: MeshBuilder, albedo: Color, tinted: bool) -> void:
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = mb.v
	arrays[Mesh.ARRAY_NORMAL] = mb.n
	arrays[Mesh.ARRAY_COLOR] = mb.c
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var mat := StandardMaterial3D.new()
	mat.albedo_color = albedo
	mat.vertex_color_use_as_albedo = tinted
	mat.roughness = 0.85
	m.surface_set_material(m.get_surface_count() - 1, mat)
