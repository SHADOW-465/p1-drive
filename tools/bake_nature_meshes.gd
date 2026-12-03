extends SceneTree
## Bakes centered, grounded, multi-LOD ArrayMesh .res files from CC0 glTF/GLB assets
## into res://assets/models/nature/baked/ for fast MultiMesh instancing.

const OUT_DIR: String = "res://assets/models/nature/baked"
## "Tree 1 and 2.fbx" has one material on Tree.png: leaf cards left of this u, bark strip right of it.
const TREE_ATLAS_BARK_U: float = 0.667
## coniferous_tree.glb (CC-BY-4.0, Swanoff): material -> surface. Material.002 = bark jpg on the trunk cylinder (surface 0),
## Material.001 = alpha needle-branch cards (surface 1). Material.005 (16.8 m ground disc at y 0) and Material.003
## (2 m plane at y -1) are scene dressing: skipped, so the trunk base is the mesh bottom and the width is the crown.
const CONIFER_GLB: String = "res://assets/models/nature/cc_by/coniferous_tree.glb"
const CONIFER_MATS: Dictionary = {"material.002": 0, "material.001": 1, "material.005": -1, "material.003": -1}

## The conifer trunk is 572 tris of cylinder rings; clustering it at this cell keeps the taper and bark texture.
const CC0_DIR: String = "res://assets/models/nature/free_cc0/"
const CONIFER_BARK_CELL: float = 0.14

var _done: bool = false


func _process(_dt: float) -> bool:
	if _done:
		return true
	_done = true
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT_DIR))

	# Quick path: re-bake only the pine (run with: -- pine_only)
	if OS.get_cmdline_user_args().has("pine_only"):
		_bake_glb_tree(CONIFER_GLB, "tree_pine", 14.5, "", 2.0, CONIFER_MATS)  # taller variant of the same conifer
		print("PINE BAKE DONE")
		quit(0)
		return true

	# User-supplied trees (run with: -- user_trees)
	if OS.get_cmdline_user_args().has("user_trees"):
		_bake_glb_tree(CONIFER_GLB, "tree_conifer", 12.0, "", 2.0, CONIFER_MATS)
		_bake_glb_tree(CONIFER_GLB, "tree_pine", 14.5, "", 2.0, CONIFER_MATS)  # taller variant of the same conifer
		_bake_glb_tree("res://assets/models/staging/tree-lowpoly/source/Tree 1 and 2.fbx", "tree_oak", 9.5, "Tree 1", TREE_ATLAS_BARK_U)
		_bake_glb_tree("res://assets/models/staging/sakura/source/Sakura/Sakura/Sakura.fbx", "tree_sakura", 9.0)
		print("USER TREES BAKE DONE")
		quit(0)
		return true

	# Quick path: re-bake only pine (pine_quat_c) and palm (palm_unused_quaternius) (run with: -- pine_palm)
	if OS.get_cmdline_user_args().has("pine_palm"):
		_bake_pine_c()
		_bake_palm()
		print("PINE+PALM BAKE DONE")
		quit(0)
		return true

	_bake_pine_c()  # CC0 textured pine (pine_quat_c): bark + alpha pine cards
	_bake_glb_tree(CONIFER_GLB, "tree_conifer", 12.0, "", 2.0, CONIFER_MATS)
	_bake_palm()  # CC0 Quaternius palm split into trunk + fronds with clean UVs
	_bake_glb_tree("res://assets/models/staging/tree-lowpoly/source/Tree 1 and 2.fbx", "tree_oak", 9.5, "Tree 1", TREE_ATLAS_BARK_U)
	_bake_ph_clump("res://assets/models/nature/shrub_03/shrub_03.gltf", "shrub", [0, 1], 1.35, 0.04, 0.14)
	_bake_ph_clump("res://assets/models/nature/fern_02/fern_02.gltf", "fern", [0], 0.95, 0.03, 0.22)
	_bake_grass_patch()
	_bake_ph_clump("res://assets/models/nature/rock_09/rock_09.gltf", "rock_a", [0], 0.95, 0.14, 0.45)

	print("BAKE DONE")
	quit(0)
	return true


## Bakes a CC0 GLB tree (wood + green materials) at target_height metres.
## LOD0 keeps the full mesh; LOD1 is a light decimation so the trees keep their shape at range.
## bark_u_min < 1: single-material atlas tree, split per triangle by UV (bark = u >= bark_u_min) and no LOD1
## decimation, since vertex clustering tears the alpha leaf cards apart.
## mat_map (lower-case material name -> surface, -1 = skip) overrides the wood/bark/trunk name test.
func _bake_glb_tree(path: String, out_name: String, target_height: float, mesh_name: String = "", bark_u_min: float = 2.0, mat_map: Dictionary = {}) -> void:
	var ps: PackedScene = load(path) as PackedScene
	var root: Node = ps.instantiate()
	var mis: Array[MeshInstance3D] = []
	_collect(root, mis)
	# Surface 0 = bark (Wood), Surface 1 = foliage (Green)
	var surfs: Array[Dictionary] = [_empty_surf(), _empty_surf()]
	for mi: MeshInstance3D in mis:
		if mesh_name != "" and mi.name != mesh_name:
			continue  # one tree per file when mesh_name is given
		var xf: Transform3D = _rel_xf(root, mi)
		for si: int in mi.mesh.get_surface_count():
			var mat: Material = mi.get_active_material(si)
			var nm: String = mat.resource_name.to_lower() if mat != null else ""
			var is_bark: bool = "wood" in nm or "bark" in nm or "trunk" in nm
			if mat_map.has(nm):
				if int(mat_map[nm]) < 0:
					continue
				is_bark = int(mat_map[nm]) == 0
			var arr: Array = mi.mesh.surface_get_arrays(si)
			if bark_u_min < 1.0 and not is_bark:
				var parts: Array = _split_by_u(arr, bark_u_min)
				for k: int in 2:
					if not (parts[k][Mesh.ARRAY_INDEX] as PackedInt32Array).is_empty():
						_append_surface(surfs[k], parts[k], xf, Color.WHITE)
				continue
			_append_surface(surfs[0 if is_bark else 1], arr, xf, Color.WHITE)
	root.free()
	var b: AABB = _aabb(surfs)
	var sc: float = target_height / maxf(b.size.y, 0.001)
	_center_and_ground(surfs, sc)
	var lod0 := _build_mesh([_decimate(surfs[0], CONIFER_BARK_CELL if not mat_map.is_empty() else 0.0), surfs[1]])
	var atlas: bool = bark_u_min < 1.0
	var lod1 := _build_mesh([_decimate(surfs[0], 0.0 if atlas else 0.25), _decimate(surfs[1], 0.0 if atlas else 0.35)])
	ResourceSaver.save(lod0, OUT_DIR.path_join("%s_lod0.res" % out_name))
	ResourceSaver.save(lod1, OUT_DIR.path_join("%s_lod1.res" % out_name))
	print("%s: lod0=%d tris, lod1=%d tris, size=%s, bark/foliage tris %d/%d" % [out_name, _tri_count(lod0), _tri_count(lod1), _aabb(surfs).size, (surfs[0]["i"] as PackedInt32Array).size() / 3, (surfs[1]["i"] as PackedInt32Array).size() / 3])


## Bakes a CC0 GLB with flat colours or a palette atlas: wood materials -> surface 0, the rest -> surface 1, then
## vertex-cluster LOD0 / LOD1 at lod0_cell / lod1_cell metres (after scaling to target_height). Empty surfaces are dropped.
func _bake_solid(path: String, out_name: String, target_height: float, lod0_cell: float, lod1_cell: float) -> void:
	var root: Node = (load(path) as PackedScene).instantiate()
	var mis: Array[MeshInstance3D] = []
	_collect(root, mis)
	var surfs: Array[Dictionary] = [_empty_surf(), _empty_surf()]
	for mi: MeshInstance3D in mis:
		var xf: Transform3D = _rel_xf(root, mi)
		for si: int in mi.mesh.get_surface_count():
			var mat: Material = mi.get_active_material(si)
			var nm: String = mat.resource_name.to_lower() if mat != null else ""
			_append_surface(surfs[0 if ("wood" in nm or "bark" in nm) else 1], mi.mesh.surface_get_arrays(si), xf, Color.WHITE)
	root.free()
	var sc: float = target_height / maxf(_aabb(surfs).size.y, 0.001)
	_center_and_ground(surfs, sc)
	var lod0 := _build_mesh([_decimate(surfs[0], lod0_cell * 0.5), _decimate(surfs[1], lod0_cell)])
	var lod1 := _build_mesh([_decimate(surfs[0], lod1_cell * 0.5), _decimate(surfs[1], lod1_cell)])
	ResourceSaver.save(lod0, OUT_DIR.path_join("%s_lod0.res" % out_name))
	ResourceSaver.save(lod1, OUT_DIR.path_join("%s_lod1.res" % out_name))
	print("%s: lod0=%d tris, lod1=%d tris, size=%s, surfaces %d/%d" % [out_name, _tri_count(lod0), _tri_count(lod1), _aabb(surfs).size, lod0.get_surface_count(), lod1.get_surface_count()])


## Bakes pine_quat_c.glb (CC0): decimated bark trunk/branches (surface 0) + intact alpha-tested pine cards (surface 1).
## LOD1 thins foliage by connected card component (never clusters alpha-card vertices) so cards stay crisp at range.
func _bake_pine_c() -> void:
	var root: Node = (load(CC0_DIR + "pine_quat_c.glb") as PackedScene).instantiate()
	var mis: Array[MeshInstance3D] = []
	_collect(root, mis)
	var surfs: Array[Dictionary] = [_empty_surf(), _empty_surf()]
	for mi: MeshInstance3D in mis:
		var xf: Transform3D = _rel_xf(root, mi)
		for si: int in mi.mesh.get_surface_count():
			var mat: Material = mi.get_active_material(si)
			var nm: String = mat.resource_name.to_lower() if mat != null else ""
			_append_surface(surfs[0 if ("bark" in nm or "wood" in nm or "trunk" in nm) else 1], mi.mesh.surface_get_arrays(si), xf, Color.WHITE)
	root.free()
	var sc: float = 14.5 / maxf(_aabb(surfs).size.y, 0.001)
	_center_and_ground(surfs, sc)
	var lod0 := _build_mesh([_decimate(surfs[0], 0.30), surfs[1]])
	var lod1 := _build_mesh([_decimate(surfs[0], 0.68), _thin_components(surfs[1], 2, 1.24)])
	ResourceSaver.save(lod0, OUT_DIR.path_join("tree_pine_lod0.res"))
	ResourceSaver.save(lod1, OUT_DIR.path_join("tree_pine_lod1.res"))
	print("tree_pine (pine_quat_c): lod0=%d tris, lod1=%d tris, size=%s, surfaces %d/%d" % [_tri_count(lod0), _tri_count(lod1), _aabb(surfs).size, lod0.get_surface_count(), lod1.get_surface_count()])


## Bakes palm_unused_quaternius.glb (CC0) split by palette UV (u < 0.03125 = trunk, else = fronds) with clean cylindrical/
## radial UVs and subtle crown shading so LOD0/LOD1 have zero atlas mipmap bleed or trunk/frond UV corruption.
func _bake_palm() -> void:
	var root: Node = (load(CC0_DIR + "palm_unused_quaternius.glb") as PackedScene).instantiate()
	var mis: Array[MeshInstance3D] = []
	_collect(root, mis)
	var surfs: Array[Dictionary] = [_empty_surf(), _empty_surf()]
	for mi: MeshInstance3D in mis:
		var xf: Transform3D = _rel_xf(root, mi)
		for si: int in mi.mesh.get_surface_count():
			var parts: Array = _split_by_u(mi.mesh.surface_get_arrays(si), 0.03125)
			# _split_by_u returns [u >= thresh, u < thresh]: fronds are u >= 0.03125, trunk is u < 0.03125
			if not (parts[1][Mesh.ARRAY_INDEX] as PackedInt32Array).is_empty():
				_append_surface(surfs[0], parts[1], xf, Color.WHITE)
			if not (parts[0][Mesh.ARRAY_INDEX] as PackedInt32Array).is_empty():
				_append_surface(surfs[1], parts[0], xf, Color.WHITE)
	root.free()
	var sc: float = 9.0 / maxf(_aabb(surfs).size.y, 0.001)
	_center_and_ground(surfs, sc)
	# Trunk: cylindrical bark UVs + gentle base/crown AO
	var tv: PackedVector3Array = surfs[0]["v"]
	var tu: PackedVector2Array = surfs[0]["u"]
	var tc: PackedColorArray = surfs[0]["c"]
	var t_max_y: float = 0.1
	for p: Vector3 in tv:
		t_max_y = maxf(t_max_y, p.y)
	for k: int in tv.size():
		var p: Vector3 = tv[k]
		tu[k] = Vector2(atan2(p.x, p.z) / TAU + 0.5, p.y / 3.0)
		var h_f: float = clampf(p.y / t_max_y, 0.0, 1.0)
		var ao: float = lerpf(0.86, 1.0, smoothstep(0.0, 0.35, h_f)) * lerpf(1.0, 0.80, smoothstep(0.75, 1.0, h_f))
		tc[k] = Color(ao, ao, ao, 1.0)
	# Fronds: radial UVs + darker crown heart -> sunlit warm-green arching tips
	var fv: PackedVector3Array = surfs[1]["v"]
	var fu: PackedVector2Array = surfs[1]["u"]
	var fc: PackedColorArray = surfs[1]["c"]
	var f_ctr := Vector3.ZERO
	if not fv.is_empty():
		for p: Vector3 in fv:
			f_ctr += p
		f_ctr /= float(fv.size())
	var f_max_r: float = 0.1
	for p: Vector3 in fv:
		f_max_r = maxf(f_max_r, Vector2(p.x - f_ctr.x, p.z - f_ctr.z).length())
	for k: int in fv.size():
		var p: Vector3 = fv[k]
		var r: float = Vector2(p.x - f_ctr.x, p.z - f_ctr.z).length() / f_max_r
		fu[k] = Vector2(r, atan2(p.x - f_ctr.x, p.z - f_ctr.z) / TAU * 4.0)
		var s: float = lerpf(0.76, 1.12, smoothstep(0.08, 0.92, r))
		fc[k] = Color(s * lerpf(0.94, 1.06, r), s, s * lerpf(0.96, 0.88, r), 1.0)
	var lod0 := _build_mesh([_decimate(surfs[0], 0.14), surfs[1]])
	var lod1 := _build_mesh([_decimate(surfs[0], 0.50), _decimate(surfs[1], 0.58)])
	ResourceSaver.save(lod0, OUT_DIR.path_join("tree_palm_lod0.res"))
	ResourceSaver.save(lod1, OUT_DIR.path_join("tree_palm_lod1.res"))
	print("tree_palm: lod0=%d tris, lod1=%d tris, size=%s, surfaces %d/%d" % [_tri_count(lod0), _tri_count(lod1), _aabb(surfs).size, lod0.get_surface_count(), lod1.get_surface_count()])


## Keeps every stride-th connected triangle component of an alpha-card surface and scales each kept card around its centre.
func _thin_components(s: Dictionary, stride: int, card_scale: float) -> Dictionary:
	var v: PackedVector3Array = s["v"]
	var n: PackedVector3Array = s["n"]
	var u: PackedVector2Array = s["u"]
	var c: PackedColorArray = s["c"]
	var idx: PackedInt32Array = s["i"]
	if v.is_empty() or idx.is_empty():
		return s
	var parent := PackedInt32Array()
	parent.resize(v.size())
	for k: int in v.size():
		parent[k] = k
	for t: int in range(0, idx.size(), 3):
		var ra: int = _uf_find(parent, idx[t])
		var rb: int = _uf_find(parent, idx[t + 1])
		var rc: int = _uf_find(parent, idx[t + 2])
		parent[rb] = ra
		parent[rc] = ra
	var comps: Dictionary = {}  # root -> Array of triangle start indices
	for t: int in range(0, idx.size(), 3):
		var r: int = _uf_find(parent, idx[t])
		if not comps.has(r):
			comps[r] = []
		(comps[r] as Array).append(t)
	var ov := PackedVector3Array()
	var on := PackedVector3Array()
	var ou := PackedVector2Array()
	var oc := PackedColorArray()
	var oi := PackedInt32Array()
	var ci: int = 0
	for r: int in comps:
		var tris: Array = comps[r]
		var keep: bool = (ci % stride == 0)
		ci += 1
		if not keep:
			continue
		var v_used: Dictionary = {}
		var ctr := Vector3.ZERO
		for t: int in tris:
			for k: int in 3:
				var vi: int = idx[t + k]
				if not v_used.has(vi):
					v_used[vi] = true
					ctr += v[vi]
		ctr /= maxf(float(v_used.size()), 1.0)
		var v_map: Dictionary = {}
		for vi: int in v_used:
			v_map[vi] = ov.size()
			ov.append(ctr + (v[vi] - ctr) * card_scale)
			on.append(n[vi])
			ou.append(u[vi])
			oc.append(c[vi])
		for t: int in tris:
			oi.append_array([int(v_map[idx[t]]), int(v_map[idx[t + 1]]), int(v_map[idx[t + 2]])])
	return {"v": ov, "n": on, "u": ou, "c": oc, "i": oi}


func _uf_find(parent: PackedInt32Array, x: int) -> int:
	while parent[x] != x:
		parent[x] = parent[parent[x]]
		x = parent[x]
	return x


func _bake_scots_pine() -> void:
	var ps: PackedScene = load("res://assets/models/nature/scots_pine.glb") as PackedScene
	var root: Node = ps.instantiate()
	var mis: Array[MeshInstance3D] = []
	_collect(root, mis)

	# Surface 0 = bark, Surface 1 = foliage
	var surfs: Array[Dictionary] = [_empty_surf(), _empty_surf()]
	for mi: MeshInstance3D in mis:
		var xf: Transform3D = _rel_xf(root, mi)
		for si: int in mi.mesh.get_surface_count():
			var mat: Material = mi.get_active_material(si)
			var is_fol: bool = mat != null and "foliage" in mat.resource_name.to_lower()
			var dst_i: int = 1 if is_fol else 0
			_append_surface(surfs[dst_i], mi.mesh.surface_get_arrays(si), xf, Color.WHITE)
	root.free()

	# Scale from 18m to ~12.5m natural average height
	var sc: float = 12.5 / 18.0
	_center_and_ground(surfs, sc)
	var lod0 := _build_mesh([
		_decimate(surfs[0], 0.55),
		_decimate(surfs[1], 0.72),
	])
	var lod1 := _build_mesh([
		_decimate(surfs[0], 1.75),
		_decimate(surfs[1], 2.25),
	])
	ResourceSaver.save(lod0, OUT_DIR.path_join("tree_pine_lod0.res"))
	ResourceSaver.save(lod1, OUT_DIR.path_join("tree_pine_lod1.res"))
	print("tree_pine: lod0=%d tris, lod1=%d tris" % [_tri_count(lod0), _tri_count(lod1)])


func _bake_conifer() -> void:
	var ps: PackedScene = load("res://assets/models/nature/conifer_tree.glb") as PackedScene
	var root: Node = ps.instantiate()
	var mis: Array[MeshInstance3D] = []
	_collect(root, mis)
	var surfs: Array[Dictionary] = [_empty_surf(), _empty_surf()]
	for mi: MeshInstance3D in mis:
		var xf: Transform3D = _rel_xf(root, mi)
		for si: int in mi.mesh.get_surface_count():
			var mat: Material = mi.get_active_material(si)
			var is_bark: bool = mat != null and "bark" in mat.resource_name.to_lower()
			_append_surface(surfs[0 if is_bark else 1], mi.mesh.surface_get_arrays(si), xf, Color.WHITE)
	root.free()
	_center_and_ground(surfs, 1.25)  # 8m -> 10m
	var lod0 := _build_mesh([
		_decimate(surfs[0], 0.45),
		_decimate(surfs[1], 0.75),
	])
	var lod1 := _build_mesh([
		_decimate(surfs[0], 1.65),
		_decimate(surfs[1], 2.20),
	])
	ResourceSaver.save(lod0, OUT_DIR.path_join("tree_conifer_lod0.res"))
	ResourceSaver.save(lod1, OUT_DIR.path_join("tree_conifer_lod1.res"))
	print("tree_conifer: lod0=%d tris, lod1=%d tris" % [_tri_count(lod0), _tri_count(lod1)])


func _bake_oak() -> void:
	var ps: PackedScene = load("res://assets/models/nature/oak_tree.glb") as PackedScene
	var root: Node = ps.instantiate()
	var mis: Array[MeshInstance3D] = []
	_collect(root, mis)
	var surfs: Array[Dictionary] = [_empty_surf(), _empty_surf()]
	for mi: MeshInstance3D in mis:
		var xf: Transform3D = _rel_xf(root, mi)
		for si: int in mi.mesh.get_surface_count():
			var mat: Material = mi.get_active_material(si)
			var is_bark: bool = mat != null and "bark" in mat.resource_name.to_lower()
			_append_surface(surfs[0 if is_bark else 1], mi.mesh.surface_get_arrays(si), xf, Color.WHITE)
	root.free()
	_center_and_ground(surfs, 1.08)  # ~9.5m
	var lod0 := _build_mesh([
		_decimate(surfs[0], 0.55),
		_decimate(surfs[1], 0.85),
	])
	var lod1 := _build_mesh([
		_decimate(surfs[0], 1.75),
		_decimate(surfs[1], 2.35),
	])
	ResourceSaver.save(lod0, OUT_DIR.path_join("tree_oak_lod0.res"))
	ResourceSaver.save(lod1, OUT_DIR.path_join("tree_oak_lod1.res"))
	print("tree_oak: lod0=%d tris, lod1=%d tris" % [_tri_count(lod0), _tri_count(lod1)])


func _bake_ph_clump(path: String, out_name: String, pick_indices: Array[int], target_height: float, lod0_cell: float, lod1_cell: float) -> void:
	var ps: PackedScene = load(path) as PackedScene
	var root: Node = ps.instantiate()
	var mis: Array[MeshInstance3D] = []
	_collect(root, mis)
	var s := _empty_surf()
	for pi: int in pick_indices.size():
		var idx_mi: int = clampi(pick_indices[pi], 0, mis.size() - 1)
		var mi: MeshInstance3D = mis[idx_mi]
		var cs := _empty_surf()
		for si: int in mi.mesh.get_surface_count():
			_append_surface(cs, mi.mesh.surface_get_arrays(si), Transform3D.IDENTITY, Color.WHITE)
		_center_and_ground([cs], 1.0)
		var rot := Transform3D(Basis(Vector3.UP, pi * 1.9), Vector3(pi * 0.08, 0.0, pi * -0.06))
		_append_surface(s, _surf_to_arrays(cs), rot, Color.WHITE)
	root.free()

	var b: AABB = _aabb([s])
	var sc: float = target_height / maxf(b.size.y, 0.001)
	_center_and_ground([s], sc)
	var s0: Dictionary = _decimate(s, lod0_cell) if lod0_cell > 0.0 else s
	var s1: Dictionary = _decimate(s, lod1_cell)
	var lod0 := _build_mesh([s0])
	var lod1 := _build_mesh([s1])
	ResourceSaver.save(lod0, OUT_DIR.path_join("%s_lod0.res" % out_name))
	ResourceSaver.save(lod1, OUT_DIR.path_join("%s_lod1.res" % out_name))
	print("%s: lod0=%d tris, lod1=%d tris, size=%s" % [out_name, _tri_count(lod0), _tri_count(lod1), _aabb([s0]).size])


func _bake_grass_patch() -> void:
	var ps: PackedScene = load("res://assets/models/nature/grass_bermuda_01/grass_bermuda_01.gltf") as PackedScene
	var root: Node = ps.instantiate()
	var mis: Array[MeshInstance3D] = []
	_collect(root, mis)
	var s := _empty_surf()
	var rng := RandomNumberGenerator.new()
	rng.seed = 42
	# Cluster 9 grass tufts tightly in a ~0.9m patch (~400 tris total)
	for k: int in 9:
		var mi: MeshInstance3D = mis[(k * 2) % mis.size()]
		var cs := _empty_surf()
		for si: int in mi.mesh.get_surface_count():
			_append_surface(cs, mi.mesh.surface_get_arrays(si), Transform3D.IDENTITY, Color.WHITE)
		_center_and_ground([cs], 1.0)
		var ang: float = rng.randf() * TAU
		var rad: float = sqrt(rng.randf()) * 0.11 if k > 0 else 0.0
		var sc: float = rng.randf_range(0.85, 1.25)
		var xf := Transform3D(Basis(Vector3.UP, rng.randf() * TAU).scaled(Vector3.ONE * sc), Vector3(cos(ang) * rad, 0.0, sin(ang) * rad))
		_append_surface(s, _surf_to_arrays(cs), xf, Color.WHITE)
	root.free()
	var b: AABB = _aabb([s])
	var scale_h: float = 0.42 / maxf(b.size.y, 0.001)
	_center_and_ground([s], scale_h)
	var lod0 := _build_mesh([s])
	var lod1 := _build_mesh([_decimate(s, 0.045)])
	ResourceSaver.save(lod0, OUT_DIR.path_join("grass_lod0.res"))
	ResourceSaver.save(lod1, OUT_DIR.path_join("grass_lod1.res"))
	print("grass: lod0=%d tris, lod1=%d tris, size=%s" % [_tri_count(lod0), _tri_count(lod1), _aabb([s]).size])


func _empty_surf() -> Dictionary:
	return {
		"v": PackedVector3Array(),
		"n": PackedVector3Array(),
		"u": PackedVector2Array(),
		"c": PackedColorArray(),
		"i": PackedInt32Array(),
	}


func _append_surface(dst: Dictionary, arr: Array, xf: Transform3D, tint: Color) -> void:
	var v: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
	var n: PackedVector3Array = arr[Mesh.ARRAY_NORMAL] if arr[Mesh.ARRAY_NORMAL] != null else PackedVector3Array()
	var u: PackedVector2Array = arr[Mesh.ARRAY_TEX_UV] if arr[Mesh.ARRAY_TEX_UV] != null else PackedVector2Array()
	var idx: PackedInt32Array = arr[Mesh.ARRAY_INDEX] if arr[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
	var dv: PackedVector3Array = dst["v"]
	var dn: PackedVector3Array = dst["n"]
	var du: PackedVector2Array = dst["u"]
	var dc: PackedColorArray = dst["c"]
	var di: PackedInt32Array = dst["i"]
	var base: int = dv.size()
	var n_basis: Basis = xf.basis.inverse().transposed()
	for k: int in v.size():
		dv.append(xf * v[k])
		var nrm: Vector3 = (n_basis * n[k]).normalized() if k < n.size() else Vector3.UP
		dn.append(nrm)
		du.append(u[k] if k < u.size() else Vector2.ZERO)
		dc.append(tint)
	if not idx.is_empty():
		for id: int in idx:
			di.append(base + id)
	else:
		for k: int in v.size():
			di.append(base + k)


## Two copies of a surface's arrays: [bark triangles (mean u >= u_min), the rest]. Unused vertices are left in;
## _build_mesh keeps them but they cost nothing visible on an ~800-tri tree.
func _split_by_u(arr: Array, u_min: float) -> Array:
	var u: PackedVector2Array = arr[Mesh.ARRAY_TEX_UV]
	var idx: PackedInt32Array = arr[Mesh.ARRAY_INDEX]
	var bark := PackedInt32Array()
	var leaf := PackedInt32Array()
	for t: int in range(0, idx.size(), 3):
		var tri: PackedInt32Array = idx.slice(t, t + 3)
		if (u[tri[0]].x + u[tri[1]].x + u[tri[2]].x) / 3.0 >= u_min:
			bark.append_array(tri)
		else:
			leaf.append_array(tri)
	var a_bark: Array = arr.duplicate()
	var a_leaf: Array = arr.duplicate()
	a_bark[Mesh.ARRAY_INDEX] = bark
	a_leaf[Mesh.ARRAY_INDEX] = leaf
	return [a_bark, a_leaf]


func _surf_to_arrays(s: Dictionary) -> Array:
	var arr: Array = []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = s["v"]
	arr[Mesh.ARRAY_NORMAL] = s["n"]
	arr[Mesh.ARRAY_TEX_UV] = s["u"]
	arr[Mesh.ARRAY_COLOR] = s["c"]
	arr[Mesh.ARRAY_INDEX] = s["i"]
	return arr


func _aabb(surfs: Array) -> AABB:
	var a := AABB()
	var first: bool = true
	for s: Dictionary in surfs:
		for p: Vector3 in (s["v"] as PackedVector3Array):
			if first:
				a = AABB(p, Vector3.ZERO)
				first = false
			else:
				a = a.expand(p)
	return a


func _center_and_ground(surfs: Array, sc: float) -> void:
	var a: AABB = _aabb(surfs)
	var cx: float = a.position.x + a.size.x * 0.5
	var cz: float = a.position.z + a.size.z * 0.5
	var y0: float = a.position.y
	for s: Dictionary in surfs:
		var v: PackedVector3Array = s["v"]
		for k: int in v.size():
			v[k] = Vector3((v[k].x - cx) * sc, (v[k].y - y0) * sc, (v[k].z - cz) * sc)


func _decimate(s: Dictionary, cell: float) -> Dictionary:
	var v: PackedVector3Array = s["v"]
	var n: PackedVector3Array = s["n"]
	var u: PackedVector2Array = s["u"]
	var c: PackedColorArray = s["c"]
	var idx: PackedInt32Array = s["i"]
	if cell <= 0.0 or v.is_empty():
		return s
	var cells: Dictionary = {}  # Vector3i -> [sum_v, sum_n, sum_c, first_u, count, new_id]
	var v_map := PackedInt32Array()
	v_map.resize(v.size())
	var out_v := PackedVector3Array()
	var out_n := PackedVector3Array()
	var out_u := PackedVector2Array()
	var out_c := PackedColorArray()
	var next_id: int = 0
	for k: int in v.size():
		var p: Vector3 = v[k]
		var key := Vector3i(floori(p.x / cell), floori(p.y / cell), floori(p.z / cell))
		if not cells.has(key):
			cells[key] = [p, n[k], c[k], u[k], 1, next_id]
			v_map[k] = next_id
			next_id += 1
		else:
			var acc: Array = cells[key]
			acc[0] = (acc[0] as Vector3) + p
			acc[1] = (acc[1] as Vector3) + n[k]
			acc[2] = (acc[2] as Color) + c[k]
			acc[4] = int(acc[4]) + 1
			v_map[k] = int(acc[5])
	out_v.resize(next_id)
	out_n.resize(next_id)
	out_u.resize(next_id)
	out_c.resize(next_id)
	for key: Vector3i in cells:
		var acc: Array = cells[key]
		var cnt: float = float(acc[4])
		var id: int = int(acc[5])
		out_v[id] = (acc[0] as Vector3) / cnt
		var nn: Vector3 = acc[1] as Vector3
		out_n[id] = nn.normalized() if nn.length_squared() > 1e-6 else Vector3.UP
		out_u[id] = acc[3] as Vector2
		out_c[id] = (acc[2] as Color) / cnt
	var out_i := PackedInt32Array()
	for t: int in range(0, idx.size(), 3):
		var a: int = v_map[idx[t]]
		var b: int = v_map[idx[t + 1]]
		var d: int = v_map[idx[t + 2]]
		if a != b and b != d and a != d:
			out_i.append_array([a, b, d])
	return {"v": out_v, "n": out_n, "u": out_u, "c": out_c, "i": out_i}


func _build_mesh(surfs: Array) -> ArrayMesh:
	var m := ArrayMesh.new()
	for s: Dictionary in surfs:
		if (s["i"] as PackedInt32Array).is_empty():
			continue
		m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, _surf_to_arrays(s))
	return m


func _tri_count(m: ArrayMesh) -> int:
	var t: int = 0
	for si: int in m.get_surface_count():
		var arr: Array = m.surface_get_arrays(si)
		t += (arr[Mesh.ARRAY_INDEX] as PackedInt32Array).size() / 3
	return t


func _collect(n: Node, out: Array[MeshInstance3D]) -> void:
	if n is MeshInstance3D:
		out.append(n as MeshInstance3D)
	for c: Node in n.get_children():
		_collect(c, out)


func _rel_xf(root: Node, n: Node3D) -> Transform3D:
	var xf := Transform3D.IDENTITY
	var cur: Node = n
	while cur != null and cur != root:
		if cur is Node3D:
			xf = (cur as Node3D).transform * xf
		cur = cur.get_parent()
	return xf
