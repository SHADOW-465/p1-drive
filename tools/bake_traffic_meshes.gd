extends SceneTree
## Bakes missing Kenney CC0 civilian car GLBs (assets/models/cc0_cars/*.glb) into self-contained
## static ArrayMeshes under assets/models/cc0_cars/baked/*.res (facing -Z, wheels on y = 0,
## width <= MAX_WIDTH = 2.1 m, surface "paint" + "trim"), and verifies the mixed traffic pool
## (Kenney civilians + real supercars from data/cars.json) and police mesh.
## Run: Godot --headless --path . -s res://tools/bake_traffic_meshes.gd [-- --force]

const CC0_SRC_DIR: String = "res://assets/models/cc0_cars"
const CC0_OUT_DIR: String = "res://assets/models/cc0_cars/baked"
const MAX_WIDTH: float = 2.1
const Y_SCALE: float = 0.8

# [id, target_length_m, split_paint_surface]
const CC0_SPECS: Array = [
	["sedan", 4.6, true],
	["sedan-sports", 4.5, true],
	["hatchback-sports", 4.2, true],
	["suv", 4.7, true],
	["suv-luxury", 4.8, true],
	["taxi", 4.6, false],
	["van", 4.8, true],
	["truck", 5.2, true],
]

var _done: bool = false


func _process(_dt: float) -> bool:
	if _done:
		return true
	_done = true

	var force: bool = OS.get_cmdline_user_args().has("--force") or OS.get_cmdline_args().has("--force")
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(CC0_OUT_DIR))

	for spec: Array in CC0_SPECS:
		var id: String = str(spec[0])
		var target_len: float = float(spec[1])
		var split_paint: bool = bool(spec[2])
		var out_path: String = CC0_OUT_DIR.path_join(id + ".res")
		if force or not FileAccess.file_exists(out_path):
			var ok: bool = _bake_cc0(id, target_len, split_paint, out_path)
			if not ok:
				push_error("bake_traffic_meshes: failed to bake %s" % id)
				quit(1)
				return true

	var tm_script: GDScript = load("res://world/traffic_mesh.gd") as GDScript
	if tm_script == null:
		push_error("bake_traffic_meshes: failed to load res://world/traffic_mesh.gd")
		quit(1)
		return true

	for spec: Array in CC0_SPECS:
		var id: String = str(spec[0])
		var out_path: String = CC0_OUT_DIR.path_join(id + ".res")
		var cm: ArrayMesh = load(out_path) as ArrayMesh
		if cm == null:
			print("MISSING CC0 %s" % id)
			continue
		var ctris: int = int(tm_script.call("tri_count", cm))
		var cpsi: int = int(tm_script.call("paint_surface_index", cm))
		var cbb: AABB = cm.get_aabb()
		print("CC0 %s: %d tris, %d surfaces, paint_surf=%d, AABB pos=%s size=%s" % [id, ctris, cm.get_surface_count(), cpsi, cbb.position, cbb.size])

	var ids: PackedStringArray = tm_script.get("REAL_CAR_IDS")
	for id: String in ids:
		var m: ArrayMesh = tm_script.call("build_real_car_mesh", id) as ArrayMesh
		if m == null:
			print("MISSING %s (assets_nc not present)" % id)
			continue
		var tris: int = int(tm_script.call("tri_count", m))
		var psi: int = int(tm_script.call("paint_surface_index", m))
		var bb: AABB = m.get_aabb()
		print("TRAFFIC %s: %d tris, %d surfaces, paint_surf=%d, AABB pos=%s size=%s" % [id, tris, m.get_surface_count(), psi, bb.position, bb.size])

	var pol: ArrayMesh = tm_script.call("build_real_car_mesh", "bentley_exp10_speed6", Color(0.04, 0.055, 0.085), true, null, true) as ArrayMesh
	if pol != null:
		var ptris: int = int(tm_script.call("tri_count", pol))
		var pbb: AABB = pol.get_aabb()
		print("POLICE bentley_exp10_speed6: %d tris, %d surfaces, AABB pos=%s size=%s" % [ptris, pol.get_surface_count(), pbb.position, pbb.size])

	print("TRAFFIC MESH BAKE & CHECK DONE")
	quit(0)
	return true


func _bake_cc0(id: String, target_len: float, split_paint: bool, out_path: String) -> bool:
	var src_path: String = CC0_SRC_DIR.path_join(id + ".glb")
	if not ResourceLoader.exists(src_path):
		push_warning("bake_traffic_meshes: missing %s" % src_path)
		return false
	var ps: PackedScene = load(src_path) as PackedScene
	if ps == null:
		return false
	var root: Node3D = ps.instantiate() as Node3D
	if root == null:
		return false

	var meshes: Array[MeshInstance3D] = []
	var src_img: Image = null
	for n: Node in root.find_children("*", "MeshInstance3D", true, false):
		var mi := n as MeshInstance3D
		if mi.mesh == null:
			continue
		meshes.append(mi)
		if src_img == null:
			for si: int in mi.mesh.get_surface_count():
				var mat := mi.get_active_material(si) as BaseMaterial3D
				if mat != null and mat.albedo_texture != null:
					src_img = mat.albedo_texture.get_image()
					if src_img != null and src_img.is_compressed():
						src_img.decompress()
					break

	if meshes.is_empty():
		root.free()
		return false

	var vbb := AABB()
	var has_v: bool = false
	for mi: MeshInstance3D in meshes:
		var xf: Transform3D = _rel_xf(root, mi)
		for si: int in mi.mesh.get_surface_count():
			var verts: PackedVector3Array = mi.mesh.surface_get_arrays(si)[Mesh.ARRAY_VERTEX]
			for p: Vector3 in verts:
				var wp: Vector3 = xf * p
				if not has_v:
					vbb = AABB(wp, Vector3.ZERO)
					has_v = true
				else:
					vbb = vbb.expand(wp)

	if not has_v or vbb.size.z < 1e-4 or vbb.size.x < 1e-4:
		root.free()
		return false

	var sz: float = target_len / vbb.size.z
	var sx: float = minf(sz, MAX_WIDTH / vbb.size.x)
	var sy: float = sz * Y_SCALE
	var cx: float = vbb.get_center().x
	var cz: float = vbb.get_center().z
	var y0: float = vbb.position.y

	# Find maximum paint swatch value so baked shading vertex colors sit cleanly in ~0.85..1.0
	var max_paint_v: float = 0.01
	if split_paint and src_img != null:
		var iw: int = src_img.get_width()
		var ih: int = src_img.get_height()
		for mi: MeshInstance3D in meshes:
			if String(mi.name) != "body":
				continue
			for si: int in mi.mesh.get_surface_count():
				var arr: Array = mi.mesh.surface_get_arrays(si)
				var uvs: PackedVector2Array = arr[Mesh.ARRAY_TEX_UV] if arr[Mesh.ARRAY_TEX_UV] != null else PackedVector2Array()
				var ix: PackedInt32Array = arr[Mesh.ARRAY_INDEX] if arr[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
				var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
				var cnt: int = ix.size() if not ix.is_empty() else verts.size()
				for k: int in range(0, cnt - 2, 3):
					var i0: int = ix[k] if not ix.is_empty() else k
					var i1: int = ix[k + 1] if not ix.is_empty() else k + 1
					var i2: int = ix[k + 2] if not ix.is_empty() else k + 2
					if i0 < uvs.size() and i1 < uvs.size() and i2 < uvs.size():
						var uvm: Vector2 = (uvs[i0] + uvs[i1] + uvs[i2]) / 3.0
						if uvm.y >= 0.25 and uvm.y < 0.50:
							var px: int = clampi(int(uvm.x * iw), 0, iw - 1)
							var py: int = clampi(int(uvm.y * ih), 0, ih - 1)
							max_paint_v = maxf(max_paint_v, src_img.get_pixel(px, py).v)

	var paint_st := SurfaceTool.new()
	paint_st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var trim_st := SurfaceTool.new()
	trim_st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var paint_tris: int = 0
	var trim_tris: int = 0

	for mi: MeshInstance3D in meshes:
		var xf: Transform3D = _rel_xf(root, mi)
		var n_basis: Basis = xf.basis.inverse().transposed()
		var flip: bool = xf.basis.determinant() < 0.0
		var is_body: bool = String(mi.name) == "body"
		for si: int in mi.mesh.get_surface_count():
			var arr: Array = mi.mesh.surface_get_arrays(si)
			var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
			var norms: PackedVector3Array = arr[Mesh.ARRAY_NORMAL] if arr[Mesh.ARRAY_NORMAL] != null else PackedVector3Array()
			var uvs: PackedVector2Array = arr[Mesh.ARRAY_TEX_UV] if arr[Mesh.ARRAY_TEX_UV] != null else PackedVector2Array()
			var ix: PackedInt32Array = arr[Mesh.ARRAY_INDEX] if arr[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
			var cnt: int = ix.size() if not ix.is_empty() else verts.size()
			for k: int in range(0, cnt - 2, 3):
				var i0: int = ix[k] if not ix.is_empty() else k
				var i1: int = ix[k + (2 if flip else 1)] if not ix.is_empty() else k + (2 if flip else 1)
				var i2: int = ix[k + (1 if flip else 2)] if not ix.is_empty() else k + (1 if flip else 2)
				var has_uv: bool = i0 < uvs.size() and i1 < uvs.size() and i2 < uvs.size()
				var u0: Vector2 = uvs[i0] if has_uv else Vector2.ZERO
				var u1: Vector2 = uvs[i1] if has_uv else Vector2.ZERO
				var u2: Vector2 = uvs[i2] if has_uv else Vector2.ZERO
				var uvm: Vector2 = (u0 + u1 + u2) / 3.0
				var is_paint: bool = split_paint and is_body and has_uv and uvm.y >= 0.25 and uvm.y < 0.50

				var tri_idx: PackedInt32Array = PackedInt32Array([i0, i1, i2])
				var tri_uv: PackedVector2Array = PackedVector2Array([u0, u1, u2])
				if is_paint:
					var shade: float = 1.0
					if src_img != null:
						var px: int = clampi(int(uvm.x * src_img.get_width()), 0, src_img.get_width() - 1)
						var py: int = clampi(int(uvm.y * src_img.get_height()), 0, src_img.get_height() - 1)
						shade = clampf(src_img.get_pixel(px, py).v / max_paint_v, 0.75, 1.0)
					var vc := Color(shade, shade, shade, 1.0)
					for vi_k: int in 3:
						var vi: int = tri_idx[vi_k]
						var wp: Vector3 = xf * verts[vi]
						var op := Vector3(-(wp.x - cx) * sx, (wp.y - y0) * sy, -(wp.z - cz) * sz)
						var wn: Vector3 = (n_basis * norms[vi]).normalized() if vi < norms.size() else Vector3.UP
						var on := Vector3(-wn.x / sx, wn.y / sy, -wn.z / sz).normalized()
						paint_st.set_normal(on)
						paint_st.set_uv(tri_uv[vi_k])
						paint_st.set_color(vc)
						paint_st.add_vertex(op)
					paint_tris += 1
				else:
					for vi_k: int in 3:
						var vi: int = tri_idx[vi_k]
						var wp: Vector3 = xf * verts[vi]
						var op := Vector3(-(wp.x - cx) * sx, (wp.y - y0) * sy, -(wp.z - cz) * sz)
						var wn: Vector3 = (n_basis * norms[vi]).normalized() if vi < norms.size() else Vector3.UP
						var on := Vector3(-wn.x / sx, wn.y / sy, -wn.z / sz).normalized()
						trim_st.set_normal(on)
						trim_st.set_uv(tri_uv[vi_k])
						trim_st.add_vertex(op)
					trim_tris += 1

	root.free()

	var out := ArrayMesh.new()
	if paint_tris > 0:
		paint_st.index()
		paint_st.commit(out)
		var pmat := StandardMaterial3D.new()
		pmat.albedo_color = Color.WHITE
		pmat.vertex_color_use_as_albedo = true
		pmat.metallic = 0.30
		pmat.roughness = 0.35
		pmat.clearcoat_enabled = true
		pmat.clearcoat = 1.0
		pmat.clearcoat_roughness = 0.50
		var pi: int = out.get_surface_count() - 1
		out.surface_set_material(pi, pmat)
		out.surface_set_name(pi, "paint")

	if trim_tris > 0:
		trim_st.index()
		trim_st.commit(out)
		var tmat := StandardMaterial3D.new()
		tmat.albedo_color = Color.WHITE
		if src_img != null:
			tmat.albedo_texture = ImageTexture.create_from_image(src_img)
		tmat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
		tmat.metallic = 0.10
		tmat.roughness = 0.50
		tmat.clearcoat_enabled = true
		tmat.clearcoat = 1.0
		tmat.clearcoat_roughness = 0.50
		var ti: int = out.get_surface_count() - 1
		out.surface_set_material(ti, tmat)
		out.surface_set_name(ti, "trim")

	var err: Error = ResourceSaver.save(out, out_path, ResourceSaver.FLAG_COMPRESS)
	if err != OK:
		push_error("bake_traffic_meshes: ResourceSaver.save failed (%d) for %s" % [err, out_path])
		return false
	print("BAKED %s -> %s (%d paint tris, %d trim tris, AABB=%s)" % [id, out_path, paint_tris, trim_tris, out.get_aabb()])
	return true


func _rel_xf(root: Node, n: Node3D) -> Transform3D:
	var xf := Transform3D.IDENTITY
	var cur: Node = n
	while cur != null and cur != root:
		if cur is Node3D:
			xf = (cur as Node3D).transform * xf
		cur = cur.get_parent()
	return xf
