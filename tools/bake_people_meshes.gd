extends SceneTree
## Bakes the downloaded Quaternius CC0 people GLBs (assets/models/cc0_people/) into static ArrayMeshes
## for MultiMesh sidewalk pedestrians: natural idle pose (not T-pose), facing -Z, feet at y = 0,
## height ~1.7 m, capped at <= 2000 tris (hard cap 2500).
## Run: Godot --headless --path . --import ; then Godot --headless --path . -s res://tools/bake_people_meshes.gd
##
## Each baked .res has 2 surfaces:
##   0 "outfit": shirt / top / dress with vertex_color_use_as_albedo = true (tinted by MultiMesh instance color)
##   1 "body":   skin, hair, eyes, pants, shoes via a small nearest-filtered palette texture (untinted)

const SRC_DIR: String = "res://assets/models/cc0_people"
const OUT_DIR: String = "res://assets/models/cc0_people/baked"
const TARGET_TRIS: int = 2000
const HARD_MAX_TRIS: int = 2500

# [id, file, pose_anim, target_height_m, tinted_material_names, eye_mat, hair_mat]
const MODELS: Array = [
	["man", "man.glb", "HumanArmature|Man_Idle", 1.75, ["Shirt"], "Eyes", "Hair"],
	["woman_a", "woman_a.glb", "CharacterArmature|Idle_Neutral", 1.66, ["White"], "Brown", "Hair_Blond"],
	["woman_b", "woman_b.glb", "CharacterArmature|Idle_Neutral", 1.68, ["LimeGreen"], "Brown", "Red"],
]

var _done: bool = false


func _process(_dt: float) -> bool:
	if _done:
		return true
	_done = true
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT_DIR))
	for entry: Array in MODELS:
		_bake(entry[0], entry[1], entry[2], float(entry[3]), entry[4], entry[5], entry[6])
	# Check adventurer.glb raw tris to report why it is skipped
	var adv_tris: int = _raw_tris(SRC_DIR.path_join("adventurer.glb"))
	if adv_tris > 0:
		print("adventurer: SKIPPED (%d raw tris > %d cap, fantasy backpack gear)" % [adv_tris, HARD_MAX_TRIS])
	print("PEOPLE BAKE DONE")
	quit(0)
	return true


func _bake(id: String, fname: String, pose_anim: String, target_h: float, tint_mats: Array, eye_mat: String, hair_mat: String) -> void:
	var ps: PackedScene = load(SRC_DIR.path_join(fname)) as PackedScene
	if ps == null:
		push_error("bake_people_meshes: failed to load %s" % fname)
		return
	var root: Node3D = ps.instantiate() as Node3D
	get_root().add_child(root)

	# Pose the skeleton in frame 0 of a natural relaxed idle animation (avoids T-pose)
	var aps: Array[Node] = root.find_children("*", "AnimationPlayer", true, false)
	var skels: Array[Node] = root.find_children("*", "Skeleton3D", true, false)
	var skel: Skeleton3D = skels[0] as Skeleton3D if not skels.is_empty() else null
	if not aps.is_empty():
		var ap := aps[0] as AnimationPlayer
		if ap.has_animation(pose_anim):
			ap.play(pose_anim)
			ap.seek(0.0, true)
			ap.advance(0.0)
	if skel != null:
		skel.force_update_all_bone_transforms()

	# Extract skinned geometry per material part
	var parts: Array[Dictionary] = []  # {v, n, ix, color, tinted, mat_name, mesh_name}
	var raw_tris: int = 0
	var eye_z_sum: float = 0.0
	var eye_cnt: int = 0
	var hair_z_sum: float = 0.0
	var hair_cnt: int = 0
	var skel_xf: Transform3D = _rel_xf(root, skel) if skel != null else Transform3D.IDENTITY

	for mn: Node in root.find_children("*", "MeshInstance3D", true, false):
		var mi := mn as MeshInstance3D
		if mi.mesh == null:
			continue
		var mats: Array[Transform3D] = _skin_mats(skel, mi.skin) if (skel != null and mi.skin != null) else []
		var node_xf: Transform3D = skel_xf if not mats.is_empty() else _rel_xf(root, mi)
		for si: int in mi.mesh.get_surface_count():
			var mat: Material = mi.get_active_material(si)
			var mname: String = mat.resource_name if mat != null else ""
			var col: Color = (mat as BaseMaterial3D).albedo_color if mat is BaseMaterial3D else Color.WHITE
			var arr: Array = mi.mesh.surface_get_arrays(si)
			var v: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
			var n: PackedVector3Array = arr[Mesh.ARRAY_NORMAL] if arr[Mesh.ARRAY_NORMAL] != null else PackedVector3Array()
			var ix: PackedInt32Array = arr[Mesh.ARRAY_INDEX] if arr[Mesh.ARRAY_INDEX] != null else PackedInt32Array(range(v.size()))
			var bones: PackedInt32Array = arr[Mesh.ARRAY_BONES] if arr[Mesh.ARRAY_BONES] != null else PackedInt32Array()
			var weights: PackedFloat32Array = arr[Mesh.ARRAY_WEIGHTS] if arr[Mesh.ARRAY_WEIGHTS] != null else PackedFloat32Array()
			var stride: int = bones.size() / maxi(v.size(), 1) if not mats.is_empty() and not bones.is_empty() else 0

			var tv := PackedVector3Array()
			var tn := PackedVector3Array()
			tv.resize(v.size())
			tn.resize(v.size())
			var n_basis: Basis = node_xf.basis.inverse().transposed()
			for k: int in v.size():
				var sp: Vector3 = v[k]
				var sn: Vector3 = n[k] if k < n.size() else Vector3.UP
				if stride > 0:
					var bp := Vector3.ZERO
					var bn := Vector3.ZERO
					var wsum: float = 0.0
					for j: int in stride:
						var w: float = weights[k * stride + j]
						if w <= 0.0:
							continue
						var bm: Transform3D = mats[bones[k * stride + j]]
						bp += (bm * sp) * w
						bn += (bm.basis * sn) * w
						wsum += w
					if wsum > 0.0:
						sp = bp / wsum
						sn = bn
				var p: Vector3 = node_xf * sp
				tv[k] = p
				var wn: Vector3 = (node_xf.basis * sn) if stride > 0 else (n_basis * sn)
				tn[k] = wn.normalized() if wn.length_squared() > 1e-8 else Vector3.UP
				if mname == eye_mat:
					eye_z_sum += p.z
					eye_cnt += 1
				elif mname == hair_mat and ("Head" in String(mi.name) or "BaseHuman" in String(mi.name)):
					hair_z_sum += p.z
					hair_cnt += 1

			raw_tris += ix.size() / 3
			parts.append({
				"v": tv,
				"n": tn,
				"ix": ix,
				"color": col,
				"tinted": tint_mats.has(mname),
				"mat_name": mname,
				"mesh_name": String(mi.name),
			})
	root.queue_free()

	# Detect facing (+Z vs -Z) from eyes vs hair centroid; rotate PI around Y so character faces -Z
	var eye_z: float = eye_z_sum / maxf(float(eye_cnt), 1.0)
	var hair_z: float = hair_z_sum / maxf(float(hair_cnt), 1.0)
	var flip_y: bool = eye_z >= hair_z
	if flip_y:
		for part: Dictionary in parts:
			var pv: PackedVector3Array = part["v"]
			var pn: PackedVector3Array = part["n"]
			for k: int in pv.size():
				pv[k] = Vector3(-pv[k].x, pv[k].y, -pv[k].z)
				pn[k] = Vector3(-pn[k].x, pn[k].y, -pn[k].z)

	# Normalize scale to target_h, center X/Z, place feet on y = 0
	var bb := AABB()
	var first: bool = true
	for part: Dictionary in parts:
		for p: Vector3 in (part["v"] as PackedVector3Array):
			if first:
				bb = AABB(p, Vector3.ZERO)
				first = false
			else:
				bb = bb.expand(p)
	var sc: float = target_h / maxf(bb.size.y, 1e-4)
	var cx: float = bb.get_center().x
	var cz: float = bb.get_center().z
	var y0: float = bb.position.y
	for part: Dictionary in parts:
		var pv: PackedVector3Array = part["v"]
		for k: int in pv.size():
			pv[k] = Vector3((pv[k].x - cx) * sc, (pv[k].y - y0) * sc, (pv[k].z - cz) * sc)

	# If raw mesh exceeds TARGET_TRIS, simplify cleanly using Godot's built-in ImporterMesh LOD generator
	if raw_tris > TARGET_TRIS:
		_simplify_parts(parts, TARGET_TRIS)

	# Build final 2-surface ArrayMesh: surface 0 = tinted outfit, surface 1 = palette-textured body
	var palette: PackedColorArray = []
	var pal_map: Dictionary = {}
	for part: Dictionary in parts:
		if not bool(part["tinted"]):
			var key: String = (part["color"] as Color).to_html(false)
			if not pal_map.has(key):
				pal_map[key] = palette.size()
				palette.append(part["color"] as Color)

	var pal_w: int = maxi(palette.size(), 1)
	var pal_img := Image.create(pal_w, 1, false, Image.FORMAT_RGBA8)
	for pi: int in palette.size():
		pal_img.set_pixel(pi, 0, palette[pi])
	var pal_tex := ImageTexture.create_from_image(pal_img)

	var st_outfit := SurfaceTool.new()
	st_outfit.begin(Mesh.PRIMITIVE_TRIANGLES)
	var st_body := SurfaceTool.new()
	st_body.begin(Mesh.PRIMITIVE_TRIANGLES)
	var outfit_tris: int = 0
	var body_tris: int = 0

	for part: Dictionary in parts:
		var pv: PackedVector3Array = part["v"]
		var pn: PackedVector3Array = part["n"]
		var pix: PackedInt32Array = part["ix"]
		var tinted: bool = bool(part["tinted"])
		if tinted:
			for k: int in pix.size():
				var vi: int = pix[k]
				st_outfit.set_normal(pn[vi])
				st_outfit.set_color(Color.WHITE)
				st_outfit.add_vertex(pv[vi])
			outfit_tris += pix.size() / 3
		else:
			var pi: int = int(pal_map[(part["color"] as Color).to_html(false)])
			var uv := Vector2((float(pi) + 0.5) / float(pal_w), 0.5)
			for k: int in pix.size():
				var vi: int = pix[k]
				st_body.set_normal(pn[vi])
				st_body.set_uv(uv)
				st_body.add_vertex(pv[vi])
			body_tris += pix.size() / 3

	var mesh := ArrayMesh.new()
	if outfit_tris > 0:
		st_outfit.index()
		st_outfit.commit(mesh)
		var om := StandardMaterial3D.new()
		om.albedo_color = Color.WHITE
		om.vertex_color_use_as_albedo = true
		om.roughness = 0.85
		om.metallic = 0.0
		mesh.surface_set_material(mesh.get_surface_count() - 1, om)
		mesh.surface_set_name(mesh.get_surface_count() - 1, "outfit")

	if body_tris > 0:
		st_body.index()
		st_body.commit(mesh)
		var bm := StandardMaterial3D.new()
		bm.albedo_texture = pal_tex
		bm.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
		bm.roughness = 0.85
		bm.metallic = 0.0
		mesh.surface_set_material(mesh.get_surface_count() - 1, bm)
		mesh.surface_set_name(mesh.get_surface_count() - 1, "body")

	var final_tris: int = outfit_tris + body_tris
	if final_tris > HARD_MAX_TRIS:
		push_error("bake_people_meshes: %s exceeds cap (%d > %d), not saving" % [id, final_tris, HARD_MAX_TRIS])
		return
	var out_path: String = OUT_DIR.path_join(id + ".res")
	ResourceSaver.save(mesh, out_path, ResourceSaver.FLAG_COMPRESS)
	var ma: AABB = mesh.get_aabb()
	print("%s: %d -> %d tris (%d outfit, %d body, %d surfaces, flip_y=%s, eye_z=%.3f hair_z=%.3f), AABB pos=%s size=%s" % [
		id, raw_tris, final_tris, outfit_tris, body_tris, mesh.get_surface_count(),
		str(flip_y), eye_z, hair_z, ma.position, ma.size
	])


func _simplify_parts(parts: Array[Dictionary], target_tris: int) -> void:
	var im := ImporterMesh.new()
	for part: Dictionary in parts:
		var welded: Array = _weld(part["v"], part["n"], part["ix"], 0.0005)
		part["v"] = welded[Mesh.ARRAY_VERTEX]
		part["n"] = welded[Mesh.ARRAY_NORMAL]
		part["ix"] = welded[Mesh.ARRAY_INDEX]
		im.add_surface(Mesh.PRIMITIVE_TRIANGLES, welded)
	im.generate_lods(deg_to_rad(180.0), deg_to_rad(180.0), [])

	# Current LOD index per part (-1 = base welded mesh, 0..lc-1 = ImporterMesh LODs)
	var lod_idx: PackedInt32Array = PackedInt32Array()
	lod_idx.resize(parts.size())
	lod_idx.fill(-1)
	var cur_tris: PackedInt32Array = PackedInt32Array()
	cur_tris.resize(parts.size())
	var total: int = 0
	for si: int in parts.size():
		cur_tris[si] = (parts[si]["ix"] as PackedInt32Array).size() / 3
		total += cur_tris[si]

	# Greedily step down the heaviest surface (keeping tiny detail parts < 80 tris intact)
	while total > target_tris:
		var best_si: int = -1
		var best_tris: int = 80
		for si: int in parts.size():
			var next_lod: int = lod_idx[si] + 1
			if next_lod < im.get_surface_lod_count(si) and cur_tris[si] > best_tris:
				var next_t: int = im.get_surface_lod_indices(si, next_lod).size() / 3
				if next_t < cur_tris[si] and next_t >= 24:
					best_tris = cur_tris[si]
					best_si = si
		if best_si < 0:
			break
		lod_idx[best_si] += 1
		var new_ix: PackedInt32Array = im.get_surface_lod_indices(best_si, lod_idx[best_si])
		var new_t: int = new_ix.size() / 3
		total -= (cur_tris[best_si] - new_t)
		cur_tris[best_si] = new_t
		parts[best_si]["ix"] = new_ix

	# Recompute smooth vertex normals for any simplified surface so shading stays clean
	for si: int in parts.size():
		if lod_idx[si] >= 0:
			parts[si]["n"] = _recompute_normals(parts[si]["v"], parts[si]["ix"])


func _weld(v: PackedVector3Array, n: PackedVector3Array, ix: PackedInt32Array, eps: float) -> Array:
	var map: Dictionary = {}
	var vmap := PackedInt32Array()
	vmap.resize(v.size())
	var ov := PackedVector3Array()
	var on := PackedVector3Array()
	var cnt := PackedInt32Array()
	for k: int in v.size():
		var p: Vector3 = v[k]
		var key := Vector3i(roundi(p.x / eps), roundi(p.y / eps), roundi(p.z / eps))
		if map.has(key):
			var id: int = int(map[key])
			vmap[k] = id
			ov[id] += p
			on[id] += n[k]
			cnt[id] += 1
		else:
			var id: int = ov.size()
			map[key] = id
			vmap[k] = id
			ov.append(p)
			on.append(n[k])
			cnt.append(1)
	for id: int in ov.size():
		ov[id] /= float(cnt[id])
		on[id] = on[id].normalized() if on[id].length_squared() > 1e-6 else Vector3.UP
	var oix := PackedInt32Array()
	for t: int in range(0, ix.size(), 3):
		var a: int = vmap[ix[t]]
		var b: int = vmap[ix[t + 1]]
		var c: int = vmap[ix[t + 2]]
		if a != b and b != c and a != c:
			oix.append_array([a, b, c])
	var arr: Array = []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = ov
	arr[Mesh.ARRAY_NORMAL] = on
	arr[Mesh.ARRAY_INDEX] = oix
	return arr


func _recompute_normals(v: PackedVector3Array, ix: PackedInt32Array) -> PackedVector3Array:
	var acc := PackedVector3Array()
	acc.resize(v.size())
	acc.fill(Vector3.ZERO)
	for t: int in range(0, ix.size(), 3):
		var a: int = ix[t]
		var b: int = ix[t + 1]
		var c: int = ix[t + 2]
		# Godot front-face winding is clockwise; (c - a) x (b - a) points outward
		var fn: Vector3 = (v[c] - v[a]).cross(v[b] - v[a])
		acc[a] += fn
		acc[b] += fn
		acc[c] += fn
	for k: int in acc.size():
		acc[k] = acc[k].normalized() if acc[k].length_squared() > 1e-8 else Vector3.UP
	return acc


func _skin_mats(skel: Skeleton3D, skin: Skin) -> Array[Transform3D]:
	var mats: Array[Transform3D] = []
	var cnt: int = skin.get_bind_count()
	mats.resize(cnt)
	for b: int in cnt:
		var bn: StringName = skin.get_bind_name(b)
		var bi: int = skel.find_bone(bn) if bn != &"" else skin.get_bind_bone(b)
		mats[b] = skel.get_bone_global_pose(bi) * skin.get_bind_pose(b)
	return mats


func _rel_xf(root: Node, n: Node3D) -> Transform3D:
	var xf := Transform3D.IDENTITY
	var cur: Node = n
	while cur != null and cur != root:
		if cur is Node3D:
			xf = (cur as Node3D).transform * xf
		cur = cur.get_parent()
	return xf


func _raw_tris(path: String) -> int:
	var ps: PackedScene = load(path) as PackedScene
	if ps == null:
		return 0
	var root: Node = ps.instantiate()
	var total: int = 0
	for mn: Node in root.find_children("*", "MeshInstance3D", true, false):
		var mi := mn as MeshInstance3D
		if mi.mesh == null:
			continue
		for si: int in mi.mesh.get_surface_count():
			var arr: Array = mi.mesh.surface_get_arrays(si)
			var ix: PackedInt32Array = arr[Mesh.ARRAY_INDEX] if arr[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
			total += ix.size() / 3 if not ix.is_empty() else (arr[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() / 3
	root.free()
	return total
