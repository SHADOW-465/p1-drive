class_name Scatter
extends RefCounted
## Deterministic procedural scatter (T20 / R3): 4x4 chunks of 256 m per FULL tile,
## real CC0 tree/shrub/fern/rock/roadside-grass MultiMesh buffers with LOD0/LOD1 & dither fade.

const CHUNKS: int = 4
const CHUNK_SIZE: float = 256.0
const MAX_DENSITY: float = 1.35

enum { CONIFER, PINE, OAK, SHRUB, FERN, ROCK, GRASS, SAKURA, PALM, TYPE_COUNT }  # SAKURA: Tokyo region only; PALM: coasts of the three regions

const CAPS: PackedInt32Array = [192, 120, 44, 48, 56, 18, 0, 10, 160]  # GRASS is road-placed
const HAS_LOD1: PackedByteArray = [1, 1, 1, 0, 0, 1, 0, 1, 1]
## Per-instance shader ranges (distance from the camera to each tree): LOD0 crossfades into LOD1 (or out, without
## LOD1) over the XFADE metres before VIS_LOD0_END; LOD1 fades out over the last FAR_FADE metres of the scatter range.
const VIS_LOD0_END: PackedFloat32Array = [110.0, 110.0, 110.0, 120.0, 90.0, 110.0, 80.0, 100.0, 110.0]
const VIS_MAX_END: PackedFloat32Array = [999.0, 999.0, 999.0, 120.0, 90.0, 999.0, 80.0, 999.0, 999.0]
const XFADE: float = 15.0
const FAR_FADE: float = 15.0
## Visibility range padding of a 256 m chunk (culled by its AABB centre); foliage.gdshader clamps each tree's band
## distance to centre distance +- margin. Within it trees fade one by one; past it a chunk's near or far corner fades as a
## group. LOD_MARGIN: LOD0 <-> LOD1 crossfade (keeps close-up corner trees in LOD0); FAR_MARGIN: last fade (far / no LOD1).
const LOD_MARGIN: float = 155.0
const FAR_MARGIN: float = 80.0
## Extra visibility range padding: covers vertical elevation span between a tree and its chunk AABB centre on steep hills.
const CULL_SLACK: float = 45.0
## Short 15 m engine dither margin at the chunk cull boundary (safety net for extreme vertical cliffs and rock LODs).
const FADE_MARGIN: float = 15.0
# Scale-1 crown half extent and height of each LOD0 mesh (baked .res AABBs) and the clear zone kept between it and a road's
# shoulder: no trunk, crown, shrub or rock stands in a road corridor (RoadMesher.corridor_edge).
const CROWN: PackedFloat32Array = [3.35, 3.8, 2.99, 0.5, 1.2, 2.2, 0.4, 4.2, 4.5]  # half width of baked tree AABBs (CONIFER = coniferous_tree.glb at 12 m, PINE = pine_quat_c at 14.5 m, OAK = Tree 1, PALM = palm_unused_quaternius at 9 m)
const HEIGHT: PackedFloat32Array = [12.0, 14.5, 9.5, 1.6, 1.2, 1.2, 0.55, 9.0, 9.0]
const CLEAR_ZONE: PackedFloat32Array = [2.0, 2.0, 2.0, 0.6, 0.4, 1.0, 0.2, 2.0, 1.5]
## Trees stand on the lowest ground under trunk and crown edges; a slope may bury the trunk up to its bare part
## (the conifer's needles start at 22% of its height), deeper than that the spot is rejected.
const TREE_SINK: float = 0.6
const BARE_TRUNK: float = 0.22
const MAX_TREES_CHUNK: int = 240  # CONIFER + PINE + OAK + SAKURA + PALM per 256 m chunk (~3660 / km2), frame-rate cap

static var _lod0_meshes: Array[ArrayMesh] = []
static var _lod1_meshes: Array[ArrayMesh] = []
static var _lod1_mats: Array[Array] = []  # per type: Array[ShaderMaterial] for live range updates


static func ensure_resources() -> void:
	if not _lod0_meshes.is_empty():
		return
	var foliage_shader := load("res://shaders/foliage.gdshader") as Shader
	var rock_shader := load("res://shaders/rock.gdshader") as Shader

	var bark_a_diff := load("res://assets/textures/nature/bark_brown_01/bark_brown_01_diff_1k.jpg") as Texture2D
	var bark_a_nor := load("res://assets/textures/nature/bark_brown_01/bark_brown_01_nor_gl_1k.jpg") as Texture2D
	var bark_a_arm := load("res://assets/textures/nature/bark_brown_01/bark_brown_01_arm_1k.jpg") as Texture2D
	var leaf_diff := load("res://assets/textures/ground/leafy_grass/leafy_grass_diffuse_1k.jpg") as Texture2D
	var leaf_nor := load("res://assets/textures/ground/leafy_grass/leafy_grass_nor_gl_1k.jpg") as Texture2D
	var leaf_arm := load("res://assets/textures/ground/leafy_grass/leafy_grass_arm_1k.jpg") as Texture2D
	# Tree 1 (tree-lowpoly pack) carries its own atlas: alpha leaf-branch cards + bark strip, UVs 1:1.
	var tree_atlas := load("res://assets/models/staging/tree-lowpoly/textures/Tree.png") as Texture2D
	# coniferous_tree.glb (CC-BY-4.0) textures, extracted on import: alpha spruce-branch card + bark photo, UVs 1:1.
	var con_needles := load("res://assets/models/nature/cc_by/coniferous_tree_0.png") as Texture2D
	var con_bark := load("res://assets/models/nature/cc_by/coniferous_tree_1.jpg") as Texture2D
	# Flat ARM (ao 1, rough 1, metal 0): an unset tex_arm reads white (metal 0.1), which made wet needles mirror the sky.
	var arm_img := Image.create_empty(1, 1, false, Image.FORMAT_RGB8)
	arm_img.fill(Color(1.0, 1.0, 0.0))
	var flat_arm := ImageTexture.create_from_image(arm_img)

	var white := ImageTexture.create_from_image(_white_img())
	# [name, bark diff, nor, arm, leaf tint, height, wind, own leaf texture (alpha cards) or null, leaf roughness scale]
	var tree_specs: Array[Array] = [
		["tree_conifer", con_bark, null, flat_arm, Color(0.58, 0.70, 0.56), 12.0, 0.05, con_needles, 1.0],
		["tree_pine"],  # built in the loop below
		["tree_oak", tree_atlas, null, null, Color(0.96, 1.12, 0.94), 9.5, 0.07, tree_atlas, 0.68],
	]
	for ti: int in tree_specs.size():
		var sp: Array = tree_specs[ti]
		if ti == PINE:  # pine_quat_c: textured CC0 pine with bark + normal map and alpha-tested pine frond cards
			var pine_bark := load("res://assets/models/nature/free_cc0/pine_quat_c_Bark_NormalTree.png") as Texture2D
			var pine_bark_nor := load("res://assets/models/nature/free_cc0/pine_quat_c_Bark_NormalTree_Normal.png") as Texture2D
			var pine_leaf := load("res://assets/models/nature/free_cc0/pine_quat_c_Leaf_Pine_C.png") as Texture2D
			var pb := _fol_mat(foliage_shader, pine_bark, pine_bark_nor, flat_arm, Color(0.82, 0.76, 0.70), 1.0, 0.0, 0.02, 14.5, 0.92, 0.85, 0.0, 0.0)
			var pf := _fol_mat(foliage_shader, pine_leaf, null, flat_arm, Color(0.86, 0.94, 0.82), 1.0, 0.28, 0.05, 14.5, 0.86, 0.0, 0.25, 0.45)
			pf.set_shader_parameter("wet_gloss", 0.15)
			_add_lod_pair("res://assets/models/nature/baked/tree_pine", [pb, pf], [pb.duplicate(), pf.duplicate()], PINE)
			continue
		var bark0: ShaderMaterial
		var fol0: ShaderMaterial
		if sp[7] != null:
			bark0 = _fol_mat(foliage_shader, sp[1], null, sp[3], Color(1.0, 0.92, 0.88), 1.0, 0.0, 0.02, sp[5], 0.92, 0.0, 0.0, 0.0)
			fol0 = _fol_mat(foliage_shader, sp[7], null, sp[3], sp[4], 1.0, 0.32, sp[6], sp[5], sp[8], 0.0, 0.25, 0.5)
			fol0.set_shader_parameter("wet_gloss", 0.15)  # needle cards
		else:
			bark0 = _fol_mat(foliage_shader, sp[1], sp[2], sp[3], Color(1.0, 0.90, 0.84), 2.5, 0.0, 0.02, sp[5], 0.92, 1.0, 0.0, 0.0)
			fol0 = _fol_mat(foliage_shader, leaf_diff, leaf_nor, leaf_arm, sp[4], 1.6, 0.32, sp[6], sp[5], sp[8], 0.80, 0.25, 0.0)
		var bark1 := bark0.duplicate() as ShaderMaterial
		var fol1 := fol0.duplicate() as ShaderMaterial
		_add_lod_pair("res://assets/models/nature/baked/%s" % sp[0], [bark0, fol0], [bark1, fol1], ti)

	var ph_specs: Array[Array] = [
		["shrub", "res://assets/models/nature/shrub_03/textures/shrub_03", Color(1.04, 1.14, 0.96), 1.35, 0.04, 0.42, SHRUB],
		["fern", "res://assets/models/nature/fern_02/textures/fern_02", Color(1.02, 1.12, 0.92), 0.95, 0.05, 0.42, FERN],
	]
	for ps: Array in ph_specs:
		var pfx: String = ps[1]
		var m0 := _fol_mat(
			foliage_shader,
			load(pfx + "_diff_1k.jpg") as Texture2D,
			load(pfx + "_nor_gl_1k.jpg") as Texture2D,
			load(pfx + "_arm_1k.jpg") as Texture2D,
			ps[2], 1.0, ps[5], ps[4], ps[3], 0.72, 0.55, 0.48, 0.0
		)
		var m1 := m0.duplicate() as ShaderMaterial
		_add_lod_pair("res://assets/models/nature/baked/%s" % ps[0], [m0], [m1], ps[6])

	var r_pfx: String = "res://assets/models/nature/rock_09/textures/rock_09"
	var rm0 := _rock_mat(
		rock_shader,
		load(r_pfx + "_diff_1k.jpg") as Texture2D,
		load(r_pfx + "_nor_gl_1k.jpg") as Texture2D,
		load(r_pfx + "_arm_1k.jpg") as Texture2D
	)
	var rm1 := rm0.duplicate() as ShaderMaterial
	_add_lod_pair("res://assets/models/nature/baked/rock_a", [rm0], [rm1], ROCK)

	var gm0 := _fol_mat(
		foliage_shader,
		load("res://assets/models/nature/grass_bermuda_01/textures/grass_bermuda_01_diff_1k.png") as Texture2D,
		load("res://assets/models/nature/grass_bermuda_01/textures/grass_bermuda_01_nor_gl_1k.jpg") as Texture2D,
		load("res://assets/models/nature/grass_bermuda_01/textures/grass_bermuda_01_arm_1k.jpg") as Texture2D,
		Color(1.06, 1.16, 0.92), 1.0, 0.46, 0.055, 0.42, 0.65, 0.40, 0.60, 0.28
	)
	_add_lod_pair("res://assets/models/nature/baked/grass", [gm0], [], GRASS)
	var sk_bark := _fol_mat(foliage_shader, bark_a_diff, bark_a_nor, bark_a_arm, Color(1.0, 0.90, 0.90), 2.5, 0.0, 0.02, 9.0, 0.92, 1.0, 0.0, 0.0)
	var sk_fol := _fol_mat(foliage_shader, leaf_diff, leaf_nor, leaf_arm, Color(1.0, 0.78, 0.86), 1.6, 0.32, 0.06, 9.0, 0.68, 0.80, 0.25, 0.0)
	_add_lod_pair("res://assets/models/nature/baked/tree_sakura", [sk_bark, sk_fol], [sk_bark.duplicate(), sk_fol.duplicate()], SAKURA)
	# palm_unused_quaternius.glb (CC0, Quaternius): split into trunk (bark PBR) + fronds (natural coastal palm green + vertex gradient).
	var palm_bark := _fol_mat(foliage_shader, bark_a_diff, bark_a_nor, bark_a_arm, Color(1.06, 0.92, 0.78), 1.6, 0.0, 0.02, 9.0, 0.92, 0.95, 0.0, 0.0)
	var palm_frond := _fol_mat(foliage_shader, white, null, flat_arm, Color(0.32, 0.48, 0.20), 1.0, 0.30, 0.09, 9.0, 0.76, 0.0, 0.35, 0.0)
	palm_frond.set_shader_parameter("wet_gloss", 0.25)
	_add_lod_pair("res://assets/models/nature/baked/tree_palm", [palm_bark, palm_frond], [palm_bark.duplicate(), palm_frond.duplicate()], PALM)
	update_shader_ranges()


static func _white_img() -> Image:
	var im := Image.create_empty(1, 1, false, Image.FORMAT_RGB8)
	im.fill(Color.WHITE)
	return im


static func _add_lod_pair(base_path: String, mats0: Array, mats1: Array, ti: int) -> void:
	var m0 := (load(base_path + "_lod0.res") as ArrayMesh).duplicate() as ArrayMesh
	var e0: float = VIS_LOD0_END[ti]
	for si: int in mini(m0.get_surface_count(), mats0.size()):
		var mat0: ShaderMaterial = mats0[si]
		mat0.set_shader_parameter("fade_in_start", -10.0)
		mat0.set_shader_parameter("fade_in_end", -5.0)
		mat0.set_shader_parameter("fade_out_start", e0 - XFADE)
		mat0.set_shader_parameter("fade_out_end", e0)
		mat0.set_shader_parameter("fade_out_margin", LOD_MARGIN if HAS_LOD1[ti] == 1 else FAR_MARGIN)
		m0.surface_set_material(si, mat0)
	_lod0_meshes.append(m0)

	if HAS_LOD1[ti] == 1:
		var m1: ArrayMesh
		if ti == CONIFER:
			m1 = _build_conifer_lod1(m0)
		elif ti == OAK:
			m1 = _build_oak_lod1(m0)
		elif ti == SAKURA:
			m1 = _build_sakura_lod1(m0)
		else:
			m1 = (load(base_path + "_lod1.res") as ArrayMesh).duplicate() as ArrayMesh
		var l1_list: Array = []
		for si: int in mini(m1.get_surface_count(), mats1.size()):
			var mat1: ShaderMaterial = mats1[si]
			mat1.set_shader_parameter("fade_in_start", e0 - XFADE)
			mat1.set_shader_parameter("fade_in_end", e0)
			mat1.set_shader_parameter("fade_in_margin", LOD_MARGIN)
			mat1.set_shader_parameter("fade_out_margin", FAR_MARGIN)
			m1.surface_set_material(si, mat1)
			l1_list.append(mat1)
		_lod1_meshes.append(m1)
		_lod1_mats.append(l1_list)
	else:
		_lod1_meshes.append(null)
		_lod1_mats.append([])


## Lightweight conifer/pine LOD1 (~66 tris vs 888 LOD0): 5-sided tapered trunk (10 tris) + ~28 flattened 2-tri cards.
static func _build_conifer_lod1(m0: ArrayMesh) -> ArrayMesh:
	var out := ArrayMesh.new()
	var s0: Array = m0.surface_get_arrays(0)
	var v0: PackedVector3Array = s0[Mesh.ARRAY_VERTEX]
	var max_y: float = 11.8
	var r_bot: float = 0.56
	if not v0.is_empty():
		max_y = 0.0
		r_bot = 0.0
		for p: Vector3 in v0:
			max_y = maxf(max_y, p.y)
			if p.y < 1.5:
				r_bot = maxf(r_bot, Vector2(p.x, p.z).length())
		r_bot = maxf(r_bot * 0.90, 0.25)
	out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, _trunk_cone_arrays(max_y, r_bot, r_bot * 0.26, 5, 0.45))

	var s1: Array = m0.surface_get_arrays(1)
	var v1: PackedVector3Array = s1[Mesh.ARRAY_VERTEX]
	var n1: PackedVector3Array = s1[Mesh.ARRAY_NORMAL]
	var u1: PackedVector2Array = s1[Mesh.ARRAY_TEX_UV]
	var i1: PackedInt32Array = s1[Mesh.ARRAY_INDEX]
	var ov := PackedVector3Array()
	var on := PackedVector3Array()
	var ou := PackedVector2Array()
	var oc := PackedColorArray()
	var oi := PackedInt32Array()
	var n_cards: int = i1.size() / 12
	var card_scale: float = 1.18
	for ci: int in n_cards:
		if ci % 2 != 0 and ci != n_cards - 1:
			continue
		var base: int = ci * 6
		if base + 5 >= v1.size():
			break
		var ids: PackedInt32Array = [base + 4, base + 5, base + 3, base + 1]
		var ctr: Vector3 = (v1[ids[0]] + v1[ids[1]] + v1[ids[2]] + v1[ids[3]]) * 0.25
		var o: int = ov.size()
		for k: int in 4:
			var vi: int = ids[k]
			ov.append(ctr + (v1[vi] - ctr) * card_scale)
			on.append(n1[vi] if vi < n1.size() else Vector3.UP)
			ou.append(u1[vi] if vi < u1.size() else Vector2.ZERO)
			oc.append(Color.WHITE)
		oi.append_array([o, o + 1, o + 2, o, o + 2, o + 3])
	out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, _pack_surf(ov, on, ou, oc, oi))
	return out


## Lightweight oak LOD1 (~135 tris vs 816 LOD0): clustered bark + ~45 flattened 2-tri leaf cards.
static func _build_oak_lod1(m0: ArrayMesh) -> ArrayMesh:
	var out := ArrayMesh.new()
	out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, _cluster_surf(m0.surface_get_arrays(0), 0.72))
	var s1: Array = m0.surface_get_arrays(1)
	var v1: PackedVector3Array = s1[Mesh.ARRAY_VERTEX]
	var n1: PackedVector3Array = s1[Mesh.ARRAY_NORMAL]
	var u1: PackedVector2Array = s1[Mesh.ARRAY_TEX_UV]
	var i1: PackedInt32Array = s1[Mesh.ARRAY_INDEX]
	var ov := PackedVector3Array()
	var on := PackedVector3Array()
	var ou := PackedVector2Array()
	var oc := PackedColorArray()
	var oi := PackedInt32Array()
	var n_cards: int = i1.size() / 12
	var card_scale: float = 1.18
	for ci: int in n_cards:
		if ci % 2 != 0:
			continue
		var counts: Dictionary = {}
		for k: int in 12:
			var vi: int = i1[ci * 12 + k]
			counts[vi] = int(counts.get(vi, 0)) + 1
		var center_vi: int = -1
		for vi: int in counts:
			if int(counts[vi]) == 4:
				center_vi = vi
				break
		if center_vi < 0:
			continue
		var next_edge: Dictionary = {}
		var start_vi: int = -1
		for t: int in 4:
			var a: int = i1[ci * 12 + t * 3]
			var b: int = i1[ci * 12 + t * 3 + 1]
			var c: int = i1[ci * 12 + t * 3 + 2]
			var p: int
			var q: int
			if a == center_vi:
				p = b; q = c
			elif b == center_vi:
				p = c; q = a
			else:
				p = a; q = b
			next_edge[p] = q
			if start_vi < 0:
				start_vi = p
		var ring := PackedInt32Array()
		var cur: int = start_vi
		for _s: int in 4:
			ring.append(cur)
			if not next_edge.has(cur):
				break
			cur = int(next_edge[cur])
		if ring.size() != 4:
			continue
		var ctr: Vector3 = (v1[ring[0]] + v1[ring[1]] + v1[ring[2]] + v1[ring[3]]) * 0.25
		var o: int = ov.size()
		for k: int in 4:
			var vi: int = ring[k]
			ov.append(ctr + (v1[vi] - ctr) * card_scale)
			on.append(n1[vi] if vi < n1.size() else Vector3.UP)
			ou.append(u1[vi] if vi < u1.size() else Vector2.ZERO)
			oc.append(Color.WHITE)
		oi.append_array([o, o + 1, o + 2, o, o + 2, o + 3])
	out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, _pack_surf(ov, on, ou, oc, oi))
	return out


## Lightweight sakura LOD1 (~280 tris vs 7007 LOD0 / 3102 old LOD1): clustered bark + thinned, enlarged blossom quads.
static func _build_sakura_lod1(m0: ArrayMesh) -> ArrayMesh:
	var out := ArrayMesh.new()
	out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, _cluster_surf(m0.surface_get_arrays(0), 0.78))
	var s1: Array = m0.surface_get_arrays(1)
	var v1: PackedVector3Array = s1[Mesh.ARRAY_VERTEX]
	var n1: PackedVector3Array = s1[Mesh.ARRAY_NORMAL]
	var u1: PackedVector2Array = s1[Mesh.ARRAY_TEX_UV]
	var i1: PackedInt32Array = s1[Mesh.ARRAY_INDEX]
	var ov := PackedVector3Array()
	var on := PackedVector3Array()
	var ou := PackedVector2Array()
	var oc := PackedColorArray()
	var oi := PackedInt32Array()
	var n_quads: int = i1.size() / 6
	var card_scale: float = 2.0
	for qi: int in n_quads:
		if qi % 12 != 0:
			continue
		var q_ids: PackedInt32Array = [i1[qi * 6], i1[qi * 6 + 1], i1[qi * 6 + 2], i1[qi * 6 + 4]]
		var ctr: Vector3 = (v1[q_ids[0]] + v1[q_ids[1]] + v1[q_ids[2]] + v1[q_ids[3]]) * 0.25
		var o: int = ov.size()
		for k: int in 4:
			var vi: int = q_ids[k]
			ov.append(ctr + (v1[vi] - ctr) * card_scale)
			on.append(n1[vi] if vi < n1.size() else Vector3.UP)
			ou.append(u1[vi] if vi < u1.size() else Vector2.ZERO)
			oc.append(Color.WHITE)
		oi.append_array([o, o + 1, o + 2, o + 2, o + 3, o])
	out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, _pack_surf(ov, on, ou, oc, oi))
	return out


static func _trunk_cone_arrays(h: float, r_bot: float, r_top: float, sides: int, u_max: float) -> Array:
	var ov := PackedVector3Array()
	var on := PackedVector3Array()
	var ou := PackedVector2Array()
	var oc := PackedColorArray()
	var oi := PackedInt32Array()
	for s: int in sides + 1:
		var ang: float = TAU * float(s) / float(sides)
		var cs: float = cos(ang)
		var sn: float = sin(ang)
		var u: float = u_max * float(s) / float(sides)
		var nrm := Vector3(cs, 0.05, sn).normalized()
		ov.append(Vector3(cs * r_bot, 0.0, sn * r_bot))
		on.append(nrm)
		ou.append(Vector2(u, 1.0))
		oc.append(Color.WHITE)
		ov.append(Vector3(cs * r_top, h, sn * r_top))
		on.append(nrm)
		ou.append(Vector2(u, 0.0))
		oc.append(Color.WHITE)
	for s: int in sides:
		var b0: int = s * 2
		var t0: int = b0 + 1
		var b1: int = b0 + 2
		var t1: int = b0 + 3
		oi.append_array([b0, t0, t1, b0, t1, b1])
	return _pack_surf(ov, on, ou, oc, oi)


static func _cluster_surf(arr: Array, cell: float) -> Array:
	var v: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
	var n: PackedVector3Array = arr[Mesh.ARRAY_NORMAL]
	var u: PackedVector2Array = arr[Mesh.ARRAY_TEX_UV]
	var idx: PackedInt32Array = arr[Mesh.ARRAY_INDEX]
	var cells: Dictionary = {}
	var v_map := PackedInt32Array()
	v_map.resize(v.size())
	var next_id: int = 0
	for k: int in v.size():
		var p: Vector3 = v[k]
		var key := Vector3i(floori(p.x / cell), floori(p.y / cell), floori(p.z / cell))
		if not cells.has(key):
			cells[key] = [p, n[k] if k < n.size() else Vector3.UP, u[k] if k < u.size() else Vector2.ZERO, 1, next_id]
			v_map[k] = next_id
			next_id += 1
		else:
			var acc: Array = cells[key]
			acc[0] = (acc[0] as Vector3) + p
			acc[1] = (acc[1] as Vector3) + (n[k] if k < n.size() else Vector3.UP)
			acc[3] = int(acc[3]) + 1
			v_map[k] = int(acc[4])
	var ov := PackedVector3Array()
	var on := PackedVector3Array()
	var ou := PackedVector2Array()
	var oc := PackedColorArray()
	ov.resize(next_id)
	on.resize(next_id)
	ou.resize(next_id)
	oc.resize(next_id)
	for key: Vector3i in cells:
		var acc: Array = cells[key]
		var cnt: float = float(acc[3])
		var id: int = int(acc[4])
		ov[id] = (acc[0] as Vector3) / cnt
		var nn: Vector3 = acc[1] as Vector3
		on[id] = nn.normalized() if nn.length_squared() > 1e-6 else Vector3.UP
		ou[id] = acc[2] as Vector2
		oc[id] = Color.WHITE
	var oi := PackedInt32Array()
	for t: int in range(0, idx.size(), 3):
		var a: int = v_map[idx[t]]
		var b: int = v_map[idx[t + 1]]
		var c: int = v_map[idx[t + 2]]
		if a != b and b != c and a != c:
			oi.append_array([a, b, c])
	if oi.is_empty():
		return arr
	return _pack_surf(ov, on, ou, oc, oi)


static func _pack_surf(ov: PackedVector3Array, on: PackedVector3Array, ou: PackedVector2Array, oc: PackedColorArray, oi: PackedInt32Array) -> Array:
	var arr: Array = []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = ov
	arr[Mesh.ARRAY_NORMAL] = on
	arr[Mesh.ARRAY_TEX_UV] = ou
	arr[Mesh.ARRAY_COLOR] = oc
	arr[Mesh.ARRAY_INDEX] = oi
	return arr


static func _fol_mat(sh: Shader, diff: Texture2D, nor: Texture2D, arm: Texture2D, tint: Color, uv_sc: float, bl: float, wind: float, wind_h: float, rough_sc: float, n_str: float, n_up: float = 0.0, a_cut: float = 0.0) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = sh
	m.set_shader_parameter("tex_diff", diff)
	m.set_shader_parameter("tex_nor", nor)
	m.set_shader_parameter("tex_arm", arm)
	m.set_shader_parameter("albedo_tint", tint)
	m.set_shader_parameter("uv_scale", uv_sc)
	m.set_shader_parameter("alpha_scissor", a_cut)
	m.set_shader_parameter("backlight_strength", bl)
	m.set_shader_parameter("wind_amp", wind)
	m.set_shader_parameter("wind_height_scale", wind_h)
	m.set_shader_parameter("roughness_scale", rough_sc)
	m.set_shader_parameter("normal_strength", n_str)
	m.set_shader_parameter("normal_up_bias", n_up)
	return m


static func _rock_mat(sh: Shader, diff: Texture2D, nor: Texture2D, arm: Texture2D) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = sh
	m.set_shader_parameter("tex_diff", diff)
	m.set_shader_parameter("tex_nor", nor)
	m.set_shader_parameter("tex_arm", arm)
	return m


static func update_shader_ranges() -> void:
	if _lod1_mats.is_empty():
		return
	for ti: int in TYPE_COUNT:
		var end_r: float = minf(Settings.scatter_range, VIS_MAX_END[ti])
		var fade_s: float = maxf(VIS_LOD0_END[ti], end_r - FAR_FADE)
		for mat: ShaderMaterial in _lod1_mats[ti]:
			mat.set_shader_parameter("fade_out_start", fade_s)
			mat.set_shader_parameter("fade_out_end", end_r)


static func get_lod0_mesh(ti: int) -> ArrayMesh:
	return _lod0_meshes[ti]


static func get_lod1_mesh(ti: int) -> ArrayMesh:
	return _lod1_meshes[ti]


## Worker-side scatter build: returns array of chunk dicts {pos, aabb, bufs:[buf0..buf7]}.
static func build(tx: int, tz: int, n: int, h: PackedFloat32Array, bw: PackedFloat32Array) -> Array:
	var hero_cfg: Dictionary = TerrainFn.def.get("hero_tiles", {})
	var h_key: String = "%d,%d" % [tx, tz]
	if hero_cfg.has(h_key) and bool((hero_cfg[h_key] as Dictionary).get("no_scatter", false)):
		return []
	var m: int = n + 2
	var cell: float = TileGen.TILE / (n - 1)
	var ox: float = tx * TileGen.TILE
	var oz: float = tz * TileGen.TILE
	var rng := RandomNumberGenerator.new()

	var junc_excl: Array[Vector3] = []  # [x, z, r^2]
	var tile_cx: float = ox + TileGen.TILE * 0.5
	var tile_cz: float = oz + TileGen.TILE * 0.5
	for ni: int in RoadGraph.nodes.size():
		var nk: int = RoadGraph.node_kind[ni]
		if nk == RoadGraph.NODE_ROUNDABOUT or nk == RoadGraph.NODE_MERGE:
			var np: Vector3 = RoadGraph.nodes[ni]
			if absf(np.x - tile_cx) < 650.0 and absf(np.z - tile_cz) < 650.0:
				var clr: float = (RoadGraph.node_radius[ni] + 10.0) if nk == RoadGraph.NODE_ROUNDABOUT else 54.0
				junc_excl.append(Vector3(np.x, np.z, clr * clr))

	# Pre-collect roadside grass into 4x4 chunk buckets
	var grass_chunks: Array[Array] = []
	grass_chunks.resize(CHUNKS * CHUNKS)
	for gi: int in CHUNKS * CHUNKS:
		grass_chunks[gi] = []
	var runs: Array = RoadGraph.runs_in_tile(tx, tz)
	if not runs.is_empty():
		var other_grid: Dictionary[Vector2i, Array] = {}
		if runs.size() > 1:
			for r: Vector3i in runs:
				var oe: int = r.x
				var opts: PackedVector3Array = RoadGraph.e_pts[oe]
				var clr: float = RoadGraph.e_width[oe] * 0.5 + 2.2
				var clr2: float = clr * clr
				var oi: int = r.y
				while oi <= r.z:
					var op: Vector3 = opts[oi]
					var item: Array = [oe, op.x, op.z, clr2]
					for gz_i: int in range(floori((op.z - clr) / 32.0), floori((op.z + clr) / 32.0) + 1):
						for gx_i: int in range(floori((op.x - clr) / 32.0), floori((op.x + clr) / 32.0) + 1):
							var kc := Vector2i(gx_i, gz_i)
							if not other_grid.has(kc):
								other_grid[kc] = []
							other_grid[kc].append(item)
					oi += 4
		_build_road_grass(tx, tz, n, m, cell, ox, oz, h, runs, junc_excl, grass_chunks, other_grid)

	var chunks: Array = []
	for cz: int in CHUNKS:
		for cx: int in CHUNKS:
			var ci: int = cz * CHUNKS + cx
			rng.seed = hash(Vector4i(TerrainFn.world_seed, tx * 16 + cx, tz * 16 + cz, 71))
			var items: Array[Array] = []
			items.resize(TYPE_COUNT)
			for ti: int in TYPE_COUNT:
				items[ti] = []
			items[GRASS] = grass_chunks[ci]

			var n_trees: int = 0
			var c_min_y: float = 1e9
			var c_max_y: float = -1e9
			var x_base: float = cx * CHUNK_SIZE
			var z_base: float = cz * CHUNK_SIZE
			var y_sum: float = 0.0
			var y_cnt: int = 0

			for it_g: Array in (items[GRASS] as Array):
				var gy: float = (it_g[0] as Vector3).y
				c_min_y = minf(c_min_y, gy - 0.5)
				c_max_y = maxf(c_max_y, gy + 1.5)
				y_sum += gy
				y_cnt += 1

			for type_i: int in TYPE_COUNT:
				var is_tree: bool = type_i <= OAK or type_i == SAKURA or type_i == PALM
				for _k: int in CAPS[type_i]:
					if is_tree and n_trees >= MAX_TREES_CHUNK:
						break
					var lx: float = x_base + rng.randf() * CHUNK_SIZE
					var lz: float = z_base + rng.randf() * CHUNK_SIZE
					var gx: float = lx / cell + 1.0
					var gz: float = lz / cell + 1.0
					var ix: int = clampi(int(gx), 1, n - 1)
					var iz: int = clampi(int(gz), 1, n - 1)
					var fx: float = gx - ix
					var fz: float = gz - iz
					var q: int = iz * m + ix
					var bench: float = maxf(maxf(bw[q], bw[q + 1]), maxf(bw[q + m], bw[q + m + 1])) if not bw.is_empty() else 0.0
					var bench_cut: float = 0.45 if is_tree else (0.82 if type_i <= FERN else 0.65)
					if bench > bench_cut:
						continue
					var y: float = lerpf(lerpf(h[q], h[q + 1], fx), lerpf(h[q + m], h[q + m + 1], fx), fz)
					var wl: float = TerrainFn.water_level_at(ox + lx, oz + lz)
					if y < 1.2 or (wl > TerrainFn.WATER_NONE + 1.0 and y < wl + 0.8):
						continue
					var ny: float = (2.0 * cell) / sqrt(pow(h[q - 1] - h[q + 1], 2.0) + pow(2.0 * cell, 2.0) + pow(h[q - m] - h[q + m], 2.0))
					# Trees up to ~20 deg (ny 0.94); conifers inside FOREST up to ~35 deg (ny 0.82). Both pass the footprint check below.
					var slope_cut: float = (0.82 if type_i == CONIFER else 0.94) if is_tree else (0.84 if type_i <= FERN else 0.72)
					if ny < slope_cut:
						continue
					var w: PackedFloat32Array = TerrainFn.biome_weights(ox + lx, oz + lz)
					# Palms also line built-up beachfronts (Jumeirah-like: some CITY, strong COAST).
					# Open Cruise (UAE): palms also line town streets.
					if w[TerrainFn.CITY] > (0.65 if type_i == PALM and (w[TerrainFn.COAST] > 0.2 or _cruise()) else 0.25):
						continue
					if (type_i == OAK or type_i == CONIFER or type_i == PINE) and _triland() and oz + lz > 2200.0 and not _in_tokyo(ox + lx, oz + lz) and w[TerrainFn.FOREST] < 0.35:
						continue
					if type_i == CONIFER and ny < 0.94 and w[TerrainFn.FOREST] < 0.5:
						continue
					if type_i == SAKURA and not _in_tokyo(ox + lx, oz + lz):
						continue
					if _near_junction(ox + lx, oz + lz, junc_excl):
						continue
					var prob: float = _palm_prob(w, ox + lx, oz + lz) if type_i == PALM else _biome_prob(type_i, w, y)
					if rng.randf() > prob:
						continue
					var yaw: float = rng.randf() * TAU
					var sc: float
					if type_i <= PINE:
						var f_boost: float = lerpf(1.0, rng.randf_range(1.38, 2.25), clampf(w[TerrainFn.FOREST] * 1.4, 0.0, 1.0))
						sc = rng.randf_range(0.82, 1.38) * f_boost
					elif type_i == OAK:
						sc = rng.randf_range(0.76, 1.32)
					elif type_i == SAKURA:
						sc = rng.randf_range(0.85, 1.15)
					elif type_i == PALM:
						sc = rng.randf_range(0.85, 1.45)
					elif type_i <= FERN:
						sc = rng.randf_range(0.80, 1.45)
					else:
						sc = rng.randf_range(0.60, 1.45)
					var tint: float = rng.randf_range(0.86, 1.14)
					var y0: float = y - 0.14  # small clumps: base buried a little so it meets the slope
					if is_tree:
						# Footprint: lowest ground under the trunk and the four crown edges, so no side of the trunk floats.
						var r: float = CROWN[type_i] * sc
						var lo: float = minf(minf(_h_at(h, n, cell, lx + r, lz), _h_at(h, n, cell, lx - r, lz)), minf(_h_at(h, n, cell, lx, lz + r), _h_at(h, n, cell, lx, lz - r)))
						lo = minf(lo, y)
						if y - lo > BARE_TRUNK * HEIGHT[type_i] * sc:
							continue
						y0 = lo - TREE_SINK
					if OsmWorld.enabled and RoadMesher.corridor_edge(ox + lx, oz + lz, y0 - 1.0, y0 + HEIGHT[type_i] * sc, CROWN[type_i] * sc + CLEAR_ZONE[type_i]) >= 0:
						continue
					var col := Color(tint * rng.randf_range(0.95, 1.04), tint * rng.randf_range(0.96, 1.06), tint * rng.randf_range(0.94, 1.02), 1.0)
					items[type_i].append([Vector3(lx, y0, lz), yaw, sc, col])
					if is_tree:
						n_trees += 1
					c_min_y = minf(c_min_y, y0 - 1.0)
					c_max_y = maxf(c_max_y, (y0 + HEIGHT[type_i] * sc + 1.0) if is_tree else y + 3.0)
					y_sum += y
					y_cnt += 1

			if y_cnt == 0:
				continue
			var c_center := Vector3(x_base + CHUNK_SIZE * 0.5, y_sum / y_cnt, z_base + CHUNK_SIZE * 0.5)
			var bufs: Array[PackedFloat32Array] = []
			bufs.resize(TYPE_COUNT)
			for type_i: int in TYPE_COUNT:
				var arr: Array = items[type_i]
				if arr.is_empty():
					bufs[type_i] = PackedFloat32Array()
					continue
				var buf := PackedFloat32Array()
				buf.resize(arr.size() * 16)
				for idx_i: int in arr.size():
					var it: Array = arr[idx_i]
					var p: Vector3 = (it[0] as Vector3) - c_center
					var yaw: float = it[1]
					var sc: float = it[2]
					var col: Color = it[3]
					var cs: float = cos(yaw) * sc
					var sn: float = sin(yaw) * sc
					var o: int = idx_i * 16
					buf[o] = cs
					buf[o + 1] = 0.0
					buf[o + 2] = sn
					buf[o + 3] = p.x
					buf[o + 4] = 0.0
					buf[o + 5] = sc
					buf[o + 6] = 0.0
					buf[o + 7] = p.y
					buf[o + 8] = -sn
					buf[o + 9] = 0.0
					buf[o + 10] = cs
					buf[o + 11] = p.z
					buf[o + 12] = col.r
					buf[o + 13] = col.g
					buf[o + 14] = col.b
					buf[o + 15] = 1.0
				bufs[type_i] = buf
			chunks.append({
				"pos": c_center,
				"aabb": AABB(Vector3(-CHUNK_SIZE * 0.54, c_min_y - c_center.y, -CHUNK_SIZE * 0.54), Vector3(CHUNK_SIZE * 1.08, maxf(c_max_y - c_min_y, 8.0), CHUNK_SIZE * 1.08)),
				"bufs": bufs,
			})
	return chunks


## Bilinear height of the (n + 2)^2 margin grid at tile-local (lx, lz), clamped to the margin ring.
static func _h_at(h: PackedFloat32Array, n: int, cell: float, lx: float, lz: float) -> float:
	var m: int = n + 2
	var gx: float = clampf(lx / cell + 1.0, 0.0, m - 1.001)
	var gz: float = clampf(lz / cell + 1.0, 0.0, m - 1.001)
	var ix: int = int(gx)
	var iz: int = int(gz)
	var q: int = iz * m + ix
	return lerpf(lerpf(h[q], h[q + 1], gx - ix), lerpf(h[q + m], h[q + m + 1], gx - ix), gz - iz)


## Sakura only inside the Tokyo region bounds (data/world/regions/tokyo_hakone.json bounds_m, metres); Triland map only.
static func _in_tokyo(wx: float, wz: float) -> bool:
	return _triland() and wx >= 1024.0 and wx <= 15600.0 and wz >= -14200.0 and wz <= 2600.0


## Region boxes below are Triland coordinates; Lofoten (same metre range) gets neither sakura nor palms.
static func _triland() -> bool:
	return OsmWorld.DIR == OsmWorld.MAP_DIRS["triland"]


static func _cruise() -> bool:
	return OsmWorld.DIR == OsmWorld.MAP_DIRS["cruise"]


## Palms (CC0 Quaternius) on the COAST biome of Triland: Dubai (also the city beachfront and a few in the desert),
## Monaco, Shonan (Tokyo region, sparser). Also covers the gaps between region boxes: the Dubai shore near z 2400 sits there.
static func _palm_prob(w: PackedFloat32Array, wx: float, wz: float) -> float:
	if _cruise():  # UAE interior (no coast): date palms scattered over the gravel plain, denser in towns
		return minf(w[TerrainFn.DESERT] * 0.045 + w[TerrainFn.CITY] * 0.55, 1.0)
	if not _triland():
		return 0.0
	if _in_tokyo(wx, wz):
		return w[TerrainFn.COAST] * 0.22
	if wz > 2200.0:  # Dubai side: coastal palm groves + Jumeirah beachfront + sparse desert oases
		return minf(w[TerrainFn.COAST] * 1.15 + w[TerrainFn.DESERT] * 0.014 + w[TerrainFn.CITY] * w[TerrainFn.COAST] * 1.6, 1.0)
	return w[TerrainFn.COAST] * 0.65


static func _biome_prob(type_i: int, w: PackedFloat32Array, y: float) -> float:
	if _cruise() and type_i != ROCK:  # UAE: no pines/oaks/ferns; arid scrub on plain and wadi slopes (palms: _palm_prob)
		return (w[TerrainFn.DESERT] * 0.30 + w[TerrainFn.MOUNTAIN] * 0.22 + w[TerrainFn.CITY] * 0.10) if type_i == SHRUB else 0.0
	match type_i:
		SAKURA:
			return w[TerrainFn.COUNTRY] * 0.22 + w[TerrainFn.HILLS] * 0.10 + w[TerrainFn.COAST] * 0.18
		CONIFER:
			return w[TerrainFn.COUNTRY] * 0.075 + w[TerrainFn.HILLS] * 0.21 + w[TerrainFn.FOREST] * 1.4 + w[TerrainFn.MOUNTAIN] * (0.18 if y < 235.0 else 0.015) + w[TerrainFn.COAST] * 0.02
		PINE:
			return w[TerrainFn.COUNTRY] * 0.085 + w[TerrainFn.HILLS] * 0.24 + w[TerrainFn.FOREST] * 0.95 + w[TerrainFn.MOUNTAIN] * (0.22 if y < 225.0 else 0.015)
		OAK:
			return w[TerrainFn.COUNTRY] * 0.60 + w[TerrainFn.HILLS] * 0.36 + w[TerrainFn.FOREST] * 0.22 + w[TerrainFn.COAST] * 0.24 + w[TerrainFn.MOUNTAIN] * 0.03
		SHRUB:
			return w[TerrainFn.COUNTRY] * 0.32 + w[TerrainFn.HILLS] * 0.42 + w[TerrainFn.FOREST] * 0.85 + w[TerrainFn.DESERT] * 0.14 + w[TerrainFn.COAST] * 0.30 + w[TerrainFn.MOUNTAIN] * (0.18 if y < 245.0 else 0.02)
		FERN:
			return w[TerrainFn.COUNTRY] * 0.14 + w[TerrainFn.HILLS] * 0.35 + w[TerrainFn.FOREST] * 0.92 + w[TerrainFn.MOUNTAIN] * (0.10 if y < 200.0 else 0.0)
		ROCK:
			return w[TerrainFn.COUNTRY] * 0.16 + w[TerrainFn.HILLS] * 0.36 + w[TerrainFn.FOREST] * 0.24 + w[TerrainFn.DESERT] * 0.52 + w[TerrainFn.MOUNTAIN] * 0.85 + w[TerrainFn.COAST] * 0.45
	return 0.0


static func _build_road_grass(tx: int, tz: int, n: int, m: int, cell: float, ox: float, oz: float, h: PackedFloat32Array, runs: Array, junc_excl: Array[Vector3], grass_chunks: Array[Array], other_grid: Dictionary[Vector2i, Array] = {}) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(Vector3i(TerrainFn.world_seed, tx, tz)) ^ 0x5A17
	for r: Vector3i in runs:
		var e: int = r.x
		var type: int = RoadGraph.e_type[e]
		if type == RoadGraph.CITY or RoadGraph.e_elev[e] == 1:
			continue
		var pts: PackedVector3Array = RoadGraph.e_pts[e]
		var rng_e: Vector2i = RoadMesher.edge_range(e)
		var hw: float = RoadGraph.e_width[e] * 0.5
		var sw: float = RoadMesher.SHOULDER_W[type]
		var min_lat: float = hw + sw + (2.6 if type == RoadGraph.HIGHWAY else 1.8)
		var max_lat: float = hw + sw + 10.0
		var k: int = maxi(r.y, rng_e.x)
		var end_k: int = mini(r.z, rng_e.y)
		var check_other: bool = runs.size() > 1
		while k <= end_k and k < pts.size():
			var p: Vector3 = pts[k]
			var lx0: float = p.x - ox
			var lz0: float = p.z - oz
			if lx0 >= -12.0 and lx0 <= TileGen.TILE + 12.0 and lz0 >= -12.0 and lz0 <= TileGen.TILE + 12.0:
				var fwd: Vector3 = RoadGraph.tangent(e, k)
				var rt: Vector3 = fwd.cross(Vector3.UP).normalized()
				for side: float in [-1.0, 1.0]:
					for _sub: int in 3:
						var lat: float = side * rng.randf_range(min_lat, max_lat)
						var fwd_jit: float = rng.randf_range(-3.6, 3.6)
						var wx: float = p.x + rt.x * lat + fwd.x * fwd_jit
						var wz: float = p.z + rt.z * lat + fwd.z * fwd_jit
						var lx: float = wx - ox
						var lz: float = wz - oz
						if lx < 0.5 or lx >= TileGen.TILE - 0.5 or lz < 0.5 or lz >= TileGen.TILE - 0.5:
							continue
						var gx: float = lx / cell + 1.0
						var gz: float = lz / cell + 1.0
						var ix: int = clampi(int(gx), 1, n - 1)
						var iz: int = clampi(int(gz), 1, n - 1)
						var fx: float = gx - ix
						var fz: float = gz - iz
						var q: int = iz * m + ix
						var y: float = lerpf(lerpf(h[q], h[q + 1], fx), lerpf(h[q + m], h[q + m + 1], fx), fz)
						var wl: float = TerrainFn.water_level_at(wx, wz)
						if y < 1.8 or (wl > TerrainFn.WATER_NONE + 1.0 and y < wl + 0.8):
							continue
						var ny: float = (2.0 * cell) / sqrt(pow(h[q - 1] - h[q + 1], 2.0) + pow(2.0 * cell, 2.0) + pow(h[q - m] - h[q + m], 2.0))
						if ny < 0.82:
							continue
						var w: PackedFloat32Array = TerrainFn.biome_weights(wx, wz)
						if w[TerrainFn.CITY] > 0.30 or w[TerrainFn.DESERT] > 0.55:
							continue
						if check_other and _near_other_road(wx, wz, e, other_grid):
							continue
						if _near_junction(wx, wz, junc_excl):
							continue
						var cx: int = clampi(int(lx / CHUNK_SIZE), 0, CHUNKS - 1)
						var cz: int = clampi(int(lz / CHUNK_SIZE), 0, CHUNKS - 1)
						var yaw: float = rng.randf() * TAU
						var sc: float = rng.randf_range(1.45, 2.35)
						if OsmWorld.enabled and RoadMesher.corridor_edge(wx, wz, y - 1.0, y + HEIGHT[GRASS] * sc, CROWN[GRASS] * sc + CLEAR_ZONE[GRASS]) >= 0:
							continue
						var tint: float = rng.randf_range(0.82, 1.15)
						var col := Color(tint * rng.randf_range(0.94, 1.05), tint * rng.randf_range(0.97, 1.06), tint * rng.randf_range(0.88, 1.0), 1.0)
						grass_chunks[cz * CHUNKS + cx].append([Vector3(lx, y - 0.05, lz), yaw, sc, col])
			k += 2


static func _near_junction(wx: float, wz: float, junc_excl: Array[Vector3]) -> bool:
	for j: Vector3 in junc_excl:
		var dx: float = wx - j.x
		var dz: float = wz - j.y
		if dx * dx + dz * dz < j.z:
			return true
	return false


static func _near_other_road(wx: float, wz: float, own_edge: int, other_grid: Dictionary[Vector2i, Array]) -> bool:
	var cell_items: Variant = other_grid.get(Vector2i(floori(wx / 32.0), floori(wz / 32.0)))
	if cell_items == null:
		return false
	for it: Array in cell_items as Array:
		if int(it[0]) == own_edge:
			continue
		var dx: float = wx - float(it[1])
		var dz: float = wz - float(it[2])
		if dx * dx + dz * dz < float(it[3]):
			return true
	return false


## Applies settings (density / range / shadows / preset) to an existing MultiMeshInstance3D.
## Visibility ranges only cull whole chunks (padded by LOD_MARGIN / FAR_MARGIN); the per-tree fades are in foliage.gdshader.
static func apply_settings_to_mmi(mmi: MultiMeshInstance3D) -> void:
	var ti: int = int(mmi.get_meta("scatter_type", 0))
	var lod_i: int = int(mmi.get_meta("scatter_lod", 0))
	if ti == GRASS:
		mmi.visible = (Settings.preset != "low")
	else:
		mmi.visible = true
	if lod_i == 0:
		mmi.visibility_range_begin = 0.0
		mmi.visibility_range_begin_margin = 0.0
		mmi.visibility_range_end = minf(VIS_LOD0_END[ti], Settings.scatter_range) + (LOD_MARGIN if HAS_LOD1[ti] == 1 else FAR_MARGIN) + CULL_SLACK
		mmi.visibility_range_end_margin = FADE_MARGIN
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if (Settings.shadow_quality >= 3 and ti != GRASS and ti != FERN and ti != SHRUB) else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	else:
		var b1: float = maxf(VIS_LOD0_END[ti] - XFADE - LOD_MARGIN - CULL_SLACK, 0.0)
		mmi.visibility_range_begin = b1
		mmi.visibility_range_begin_margin = FADE_MARGIN if b1 > FADE_MARGIN else 0.0
		mmi.visibility_range_end = minf(Settings.scatter_range, VIS_MAX_END[ti]) + FAR_MARGIN + CULL_SLACK
		mmi.visibility_range_end_margin = FADE_MARGIN
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mmi.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_SELF
	var mm: MultiMesh = mmi.multimesh
	if mm != null:
		mm.visible_instance_count = clampi(roundi(mm.instance_count * (Settings.scatter_density / MAX_DENSITY)), 0, mm.instance_count)
