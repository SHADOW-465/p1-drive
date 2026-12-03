extends SceneTree
## Bakes the Kenney Car Kit GLBs (assets/models/cc0_cars, CC0) into small static ArrayMeshes for
## MultiMesh NPC traffic and police: wheels included, faces -Z, tyres on y = 0, origin mid-length.
## Run: Godot --headless --path . --import ; then Godot --headless --path . -s res://tools/bake_traffic_meshes.gd
##
## <id>.res surfaces: [paint (grey shading vertex colour, tinted per MultiMesh instance colour) if tinted,
## trim (the Kenney colormap texture, untouched by the instance colour), lightbar (police only, red/blue roof faces)].

const SRC_DIR: String = "res://assets/models/cc0_cars"
const OUT_DIR: String = "res://assets/models/cc0_cars/baked"
# id: [target length m, tint body paint per instance]
const CARS: Dictionary = {
	"sedan": [4.6, true],
	"sedan-sports": [4.5, true],
	"hatchback-sports": [4.2, true],
	"suv": [4.7, true],
	"van": [4.8, true],
	"taxi": [4.6, false],
	"police": [4.7, false],
}
const MAX_WIDTH: float = 2.1  # Kenney cars are toy-wide: squeeze x to a road-car width
const Y_SQUASH: float = 0.8  # and a little lower than uniform scale
enum { PAINT, TRIM, LIGHT }

var _done: bool = false


func _process(_dt: float) -> bool:
	if _done:
		return true
	_done = true
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT_DIR))
	for id: String in CARS:
		_bake(id, float(CARS[id][0]), bool(CARS[id][1]))
	print("TRAFFIC BAKE DONE")
	quit(0)
	return true


func _bake(id: String, length: float, tint: bool) -> void:
	var root: Node3D = (load(SRC_DIR.path_join(id + ".glb")) as PackedScene).instantiate() as Node3D
	root.rotation.y = PI  # Kenney cars face +Z
	# Flatten every triangle: world position, uv, sampled colormap colour, from-body flag
	var pos := PackedVector3Array()
	var uv := PackedVector2Array()
	var col := PackedColorArray()
	var body_tri := PackedByteArray()
	var tex: Texture2D = null
	var img: Image = null
	for n: Node in root.find_children("*", "MeshInstance3D", true, false):
		var mi := n as MeshInstance3D
		var xf: Transform3D = root.transform * _rel(root, mi)
		for si: int in mi.mesh.get_surface_count():
			var mat := mi.get_active_material(si) as BaseMaterial3D
			if img == null and mat != null and mat.albedo_texture != null:
				tex = mat.albedo_texture
				img = tex.get_image()
				if img.is_compressed():
					img.decompress()
			var a: Array = mi.mesh.surface_get_arrays(si)
			var v: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
			var t: PackedVector2Array = a[Mesh.ARRAY_TEX_UV]
			var ix: PackedInt32Array = a[Mesh.ARRAY_INDEX] if a[Mesh.ARRAY_INDEX] != null else PackedInt32Array(range(v.size()))
			for k: int in range(0, ix.size(), 3):
				var c_uv: Vector2 = (t[ix[k]] + t[ix[k + 1]] + t[ix[k + 2]]) / 3.0
				var c: Color = img.get_pixelv(Vector2i(int(fposmod(c_uv.x, 1.0) * img.get_width()), int(fposmod(c_uv.y, 1.0) * img.get_height()))) if img != null else Color.WHITE
				for o: int in 3:
					pos.append(xf * v[ix[k + o]])
					uv.append(t[ix[k + o]])
				col.append(c)
				body_tri.append(1 if String(mi.name) == "body" else 0)
	root.free()

	# Scale: length to target, x squeezed to MAX_WIDTH, y squashed; tyres on y = 0, centred on x/z
	var bb := AABB(pos[0], Vector3.ZERO)
	for p: Vector3 in pos:
		bb = bb.expand(p)
	var s: float = length / bb.size.z
	var sc := Vector3(minf(s, MAX_WIDTH / bb.size.x), s * Y_SQUASH, s)
	var off := Vector3(-bb.get_center().x, -bb.position.y, -bb.get_center().z)
	for k: int in pos.size():
		pos[k] = (pos[k] + off) * sc
	var height: float = bb.size.y * sc.y

	# Paint = the body's largest-area colormap strip (Kenney colormap: 16 x 4 vertical gradient strips),
	# ignoring unsaturated trim (chassis grey, tyres, glass)
	var strip := PackedInt32Array()
	var area: Dictionary = {}
	var lum_sum: Dictionary = {}
	for f: int in col.size():
		var c_uv: Vector2 = (uv[f * 3] + uv[f * 3 + 1] + uv[f * 3 + 2]) / 3.0
		var key: int = int(fposmod(c_uv.x, 1.0) * 16.0) + 16 * int(fposmod(c_uv.y, 1.0) * 4.0)
		strip.append(key)
		var lum: float = col[f].get_luminance()
		if body_tri[f] == 1 and lum > 0.25 and col[f].s > 0.35:  # saturated: not chassis grey, tyres or pale glass
			var ar: float = (pos[f * 3 + 1] - pos[f * 3]).cross(pos[f * 3 + 2] - pos[f * 3]).length()
			area[key] = float(area.get(key, 0.0)) + ar
			lum_sum[key] = float(lum_sum.get(key, 0.0)) + lum * ar
	var paint_key: int = -1
	for key: int in area:
		if paint_key < 0 or float(area[key]) > float(area[paint_key]):
			paint_key = key
	var paint_lum: float = float(lum_sum.get(paint_key, 1.0)) / maxf(float(area.get(paint_key, 1.0)), 1e-4)

	var sts: Array[SurfaceTool] = []
	var used: Array[bool] = [false, false, false]
	for b: int in 3:
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		sts.append(st)
	for f: int in col.size():
		var c: Color = col[f]
		var top: bool = minf(pos[f * 3].y, minf(pos[f * 3 + 1].y, pos[f * 3 + 2].y)) > height * 0.8
		var b: int = TRIM
		if id == "police" and top and (absf(c.r - c.b) > 0.3) and c.g < 0.5:
			b = LIGHT  # roof lightbar: red / blue faces, flashed by PoliceCar's lightbar material
		elif tint and body_tri[f] == 1 and strip[f] == paint_key:
			b = PAINT
			var g: float = clampf(c.get_luminance() / paint_lum, 0.6, 1.15)  # keep the strip's shading gradient
			c = Color(g, g, g)
		used[b] = true
		var n: Vector3 = (pos[f * 3 + 2] - pos[f * 3]).cross(pos[f * 3 + 1] - pos[f * 3]).normalized()
		for o: int in 3:
			sts[b].set_normal(n)
			sts[b].set_uv(uv[f * 3 + o])
			sts[b].set_color(c)
			sts[b].add_vertex(pos[f * 3 + o])

	var mesh := ArrayMesh.new()
	var itex := ImageTexture.create_from_image(img)
	for b: int in 3:
		if not used[b]:
			continue
		sts[b].index()
		sts[b].commit(mesh)
		mesh.surface_set_material(mesh.get_surface_count() - 1, _material(b, itex))
		mesh.surface_set_name(mesh.get_surface_count() - 1, ["paint", "trim", "lightbar"][b])
	ResourceSaver.save(mesh, OUT_DIR.path_join(id + ".res"), ResourceSaver.FLAG_COMPRESS)
	print("%s: %d tris, %d surfaces, paint %s, scale %s, AABB pos %s size %s" % [id, col.size(), mesh.get_surface_count(), col[strip.find(paint_key)].to_html(false) if tint and paint_key >= 0 else "-", sc, mesh.get_aabb().position, mesh.get_aabb().size])


static func _material(b: int, tex: Texture2D) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.metallic = 0.3 if b == PAINT else 0.1
	m.roughness = 0.35 if b == PAINT else 0.5
	if b == PAINT:
		m.vertex_color_use_as_albedo = true  # MultiMesh instance colour = paint
	elif b == TRIM:
		m.albedo_texture = tex
		m.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST_WITH_MIPMAPS
	else:
		m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		m.vertex_color_use_as_albedo = true
	return m


static func _rel(root: Node, n: Node3D) -> Transform3D:
	var xf: Transform3D = n.transform
	var p: Node = n.get_parent()
	while p != root and p != null:
		xf = (p as Node3D).transform * xf
		p = p.get_parent()
	return xf
