class_name TrafficMesh
extends RefCounted
## NPC traffic & police meshes. Civilian traffic mixes baked Kenney CC0 models from
## assets/models/cc0_cars/baked/ (~70%: sedan, taxi, van, truck, SUV, luxury SUV, hatchback,
## sports sedan) with up to 2 real supercars (~30%) built at runtime from data/cars.json when
## assets_nc is present (100% Kenney civilians if assets_nc is absent). Police builds a full-
## exterior real supercar mesh with roof lightbar via build_real_car_mesh(). All traffic meshes
## face -Z, tyres rest at y = 0, origin centred in X/Z. Surface named "paint" can be overridden
## per TrafficManager slot with shared clearcoat metallic paint materials without touching any
## other surface. sedan_mesh() remains as the ~436-tri procedural fallback if all assets are absent.

const CARS_JSON: String = "res://data/cars.json"
const CC0_BAKED_DIR: String = "res://assets/models/cc0_cars/baked"
const CIVILIAN_WEIGHT_SHARE: float = 0.70
const SUPERCAR_WEIGHT_SHARE: float = 0.30

# [baked_id, relative_weight] (sums to 70.0 -> 70% civilian share when supercars load, 100% otherwise)
const CC0_TRAFFIC_SPECS: Array = [
	["sedan", 15.0],
	["taxi", 12.0],
	["van", 11.0],
	["truck", 10.0],
	["suv", 9.0],
	["suv-luxury", 6.0],
	["hatchback-sports", 4.0],
	["sedan-sports", 3.0],
]

# 2 real supercars kept in the traffic mix (~30% combined when assets_nc is present)
const TRAFFIC_SUPERCAR_IDS: PackedStringArray = [
	"mclaren_600lt",
	"bentley_exp10_speed6",
]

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

const REAL_CAR_IDS: PackedStringArray = [
	"mclaren_p1_vecarz",
	"mclaren_600lt",
	"koenigsegg_gemera",
	"bentley_exp10_speed6",
]

static var _sedan_mesh: ArrayMesh = null
static var _shadow_mesh: PlaneMesh = null
static var _car_meshes: Array[ArrayMesh] = []
static var _car_weights: PackedFloat32Array = PackedFloat32Array()
static var _car_names: PackedStringArray = PackedStringArray()
static var _car_is_supercar: PackedByteArray = PackedByteArray()
static var _paint_mats: Array[StandardMaterial3D] = []
static var _car_defs: Dictionary = {}


static func _get_car_def(id: String) -> Dictionary:
	if _car_defs.is_empty() and FileAccess.file_exists(CARS_JSON):
		var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(CARS_JSON))
		if parsed is Dictionary:
			for d: Variant in (parsed as Dictionary).get("cars", []):
				if d is Dictionary and (d as Dictionary).has("id"):
					_car_defs[str((d as Dictionary)["id"])] = d
	return _car_defs.get(id, {}) as Dictionary


static func _ensure_car_pool() -> void:
	if not _car_meshes.is_empty():
		return

	var civ_meshes: Array[ArrayMesh] = []
	var civ_raw_w: PackedFloat32Array = PackedFloat32Array()
	var civ_names: PackedStringArray = PackedStringArray()
	var civ_w_sum: float = 0.0
	for spec: Array in CC0_TRAFFIC_SPECS:
		var id: String = str(spec[0])
		var w: float = float(spec[1])
		var path: String = CC0_BAKED_DIR.path_join(id + ".res")
		if not ResourceLoader.exists(path):
			continue
		var m: ArrayMesh = load(path) as ArrayMesh
		if m != null and m.get_surface_count() > 0:
			civ_meshes.append(m)
			civ_raw_w.append(w)
			civ_names.append(id)
			civ_w_sum += w

	var sup_meshes: Array[ArrayMesh] = []
	var sup_names: PackedStringArray = PackedStringArray()
	for id: String in TRAFFIC_SUPERCAR_IDS:
		var m: ArrayMesh = build_real_car_mesh(id)
		if m != null and m.get_surface_count() > 0:
			sup_meshes.append(m)
			sup_names.append(id)

	var has_civ: bool = not civ_meshes.is_empty()
	var has_sup: bool = not sup_meshes.is_empty()
	if has_civ:
		var civ_share: float = CIVILIAN_WEIGHT_SHARE if has_sup else 1.0
		var inv_sum: float = civ_share / maxf(civ_w_sum, 1e-4)
		for i: int in civ_meshes.size():
			_car_meshes.append(civ_meshes[i])
			_car_weights.append(civ_raw_w[i] * inv_sum)
			_car_names.append(civ_names[i])
			_car_is_supercar.append(0)

	if has_sup:
		var sup_share: float = SUPERCAR_WEIGHT_SHARE if has_civ else 1.0
		var each_w: float = sup_share / float(sup_meshes.size())
		for i: int in sup_meshes.size():
			_car_meshes.append(sup_meshes[i])
			_car_weights.append(each_w)
			_car_names.append(sup_names[i])
			_car_is_supercar.append(1)

	if _car_meshes.is_empty():
		push_warning("TrafficMesh: CC0 and real car assets missing, using the procedural sedan")
		_car_meshes.append(sedan_mesh())
		_car_weights.append(1.0)
		_car_names.append("procedural_sedan")
		_car_is_supercar.append(0)


static func car_meshes() -> Array[ArrayMesh]:
	_ensure_car_pool()
	return _car_meshes


static func car_weights() -> PackedFloat32Array:
	_ensure_car_pool()
	return _car_weights


static func car_names() -> PackedStringArray:
	_ensure_car_pool()
	return _car_names


static func car_is_supercar() -> PackedByteArray:
	_ensure_car_pool()
	return _car_is_supercar


static func paint_materials() -> Array[StandardMaterial3D]:
	if not _paint_mats.is_empty():
		return _paint_mats
	for c: Color in COLORS:
		_paint_mats.append(_make_paint_mat(c, false))
	return _paint_mats


static func paint_surface_index(m: ArrayMesh) -> int:
	if m == null:
		return -1
	for si: int in m.get_surface_count():
		if m.surface_get_name(si) == "paint":
			return si
	return -1


## Build a full-exterior ArrayMesh at runtime from a real car GLB/FBX in data/cars.json.
## Faces -Z, tyres flush on y = 0, centred in X/Z, all exterior PBR materials preserved.
static func build_real_car_mesh(car_id: String, paint_override: Variant = null, add_lightbar: bool = false, lightbar_mat: Material = null, add_contact_shadow: bool = false) -> ArrayMesh:
	var def: Dictionary = _get_car_def(car_id)
	if def.is_empty() or not def.has("glb"):
		return null
	var glb_path: String = str(def["glb"])
	if not ResourceLoader.exists(glb_path):
		return null
	var packed: PackedScene = load(glb_path) as PackedScene
	if packed == null:
		return null
	var model: Node3D = packed.instantiate() as Node3D
	if model == null:
		return null
	model.rotation.y = deg_to_rad(float(def.get("model_yaw_deg", 0.0)))

	var hide_keys: Array = def.get("hide_match", [])
	var meshes: Array[MeshInstance3D] = []
	for n: Node in model.find_children("*", "MeshInstance3D", true, false):
		var mi := n as MeshInstance3D
		if mi.mesh != null and not _group_matches(mi, model, hide_keys):
			meshes.append(mi)
	if meshes.is_empty():
		model.free()
		return null

	# Exact vertex AABB in rotated model space so wheels touch y = 0 and length matches data/cars.json
	var vbb := AABB()
	var has_v: bool = false
	for mi: MeshInstance3D in meshes:
		var mxf: Transform3D = _rel_to_model(model, mi)
		for si: int in mi.mesh.get_surface_count():
			var arr: Array = mi.mesh.surface_get_arrays(si)
			var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
			for p: Vector3 in verts:
				var wp: Vector3 = mxf * p
				if not has_v:
					vbb = AABB(wp, Vector3.ZERO)
					has_v = true
				else:
					vbb = vbb.expand(wp)
	if not has_v or vbb.size.z < 1e-4:
		model.free()
		return null

	var target_len: float = float(def.get("length", 4.6))
	var s: float = target_len / vbb.size.z
	var off := Vector3(-vbb.get_center().x, -vbb.position.y, -vbb.get_center().z)
	var car_xf := Transform3D(Basis.IDENTITY.scaled(Vector3.ONE * s), off * s)
	var car_w: float = vbb.size.x * s
	var car_l: float = vbb.size.z * s

	var head_mat: StandardMaterial3D = _make_glow(Color(0.96, 0.98, 1.0), 1.35)
	var tail_mat: StandardMaterial3D = _make_glow(Color(1.0, 0.05, 0.02), 0.90)
	var stop_mat: StandardMaterial3D = _make_glow(Color(0.35, 0.02, 0.01), 0.15)
	var rev_mat: StandardMaterial3D = _make_glow(Color(0.75, 0.78, 0.82), 0.0)
	var window_mat: StandardMaterial3D = _make_npc_window()
	var clear_glass_mat: StandardMaterial3D = _make_clear_glass()
	var black_paint_mat: StandardMaterial3D = _make_paint_mat(Color(0.05, 0.055, 0.065), false)
	var default_paint_col: Color = Color(0.75, 0.77, 0.80)
	if def.has("paint_color"):
		var pc: Array = def["paint_color"]
		default_paint_col = Color(float(pc[0]), float(pc[1]), float(pc[2]))
	var paint_col: Color = paint_override as Color if paint_override is Color else default_paint_col
	var paint_mat: StandardMaterial3D = _make_paint_mat(paint_col, paint_override is Color)

	var head_keys: Array = def.get("head_match", [])
	var tail_keys: Array = def.get("tail_match", [])
	var rev_keys: Array = def.get("reverse_match", [])
	var stop_keys: Array = def.get("brake_match", [])
	var light_mats: Array = def.get("light_mats", ["Light_Max", "LightGlass_Red"])
	var glass_mats: Array = def.get("glass_mats", ["Glass_Window"])
	var paint_keys: Array = def.get("paint_match", [])

	var mat_cache: Dictionary = {}
	var groups: Dictionary = {}  # Material -> SurfaceTool
	var paint_st := SurfaceTool.new()
	paint_st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var has_paint: bool = false

	# Roof probe for optional police lightbar placement
	var roof_max_y: float = -1e9
	var roof_z_sum: float = 0.0
	var roof_z_cnt: int = 0
	if add_lightbar:
		for mi: MeshInstance3D in meshes:
			var full_xf: Transform3D = car_xf * _rel_to_model(model, mi)
			for si: int in mi.mesh.get_surface_count():
				var verts: PackedVector3Array = mi.mesh.surface_get_arrays(si)[Mesh.ARRAY_VERTEX]
				for p: Vector3 in verts:
					var wp: Vector3 = full_xf * p
					if absf(wp.x) < 0.35 and wp.y > roof_max_y:
						roof_max_y = wp.y
		for mi: MeshInstance3D in meshes:
			var full_xf: Transform3D = car_xf * _rel_to_model(model, mi)
			for si: int in mi.mesh.get_surface_count():
				var verts: PackedVector3Array = mi.mesh.surface_get_arrays(si)[Mesh.ARRAY_VERTEX]
				for p: Vector3 in verts:
					var wp: Vector3 = full_xf * p
					if absf(wp.x) < 0.35 and wp.y > roof_max_y - 0.03:
						roof_z_sum += wp.z
						roof_z_cnt += 1

	for mi: MeshInstance3D in meshes:
		var full_xf: Transform3D = car_xf * _rel_to_model(model, mi)
		var is_head: bool = _group_matches(mi, model, head_keys)
		var is_tail: bool = _group_matches(mi, model, tail_keys)
		var is_rev: bool = _group_matches(mi, model, rev_keys)
		var is_stop: bool = _group_matches(mi, model, stop_keys)

		for si: int in mi.mesh.get_surface_count():
			var src: Material = mi.get_surface_override_material(si)
			if src == null:
				src = mi.mesh.surface_get_material(si)
			var src_base := src as BaseMaterial3D
			var nm: String = src_base.resource_name if src_base != null else ""

			if _is_interior_mat(nm, def):
				continue

			var is_paint: bool = src_base != null and _name_in(nm, paint_keys) and not nm.contains("Black")
			if is_paint:
				if not (paint_override is Color) and not def.has("paint_color") and src_base.albedo_texture == null:
					paint_mat.albedo_color = src_base.albedo_color
				_append_paint_surface(paint_st, mi.mesh, si, full_xf)
				has_paint = true
				continue

			var mat: Material = src
			if (is_head or is_tail or is_rev or is_stop) and _name_in(nm, light_mats):
				mat = head_mat if is_head else (tail_mat if is_tail else (rev_mat if is_rev else stop_mat))
			elif src_base != null and _name_in(nm, glass_mats) and not nm.contains("Surround"):
				mat = clear_glass_mat if nm.contains("Clear_Glass") else window_mat
			elif src_base != null and _name_in(nm, paint_keys) and nm.contains("Black"):
				mat = black_paint_mat
			elif src_base != null:
				if not mat_cache.has(nm):
					var fixed: StandardMaterial3D = _fix_mat(src_base, nm, def)
					mat_cache[nm] = fixed if fixed != null else src_base
				mat = mat_cache[nm] as Material

			if not groups.has(mat):
				var st := SurfaceTool.new()
				st.begin(Mesh.PRIMITIVE_TRIANGLES)
				groups[mat] = st
			(groups[mat] as SurfaceTool).append_from(mi.mesh, si, full_xf)

	model.free()

	var out := ArrayMesh.new()
	if has_paint:
		paint_st.index()
		paint_st.commit(out)
		var pi: int = out.get_surface_count() - 1
		out.surface_set_material(pi, paint_mat)
		out.surface_set_name(pi, "paint")

	for mat: Variant in groups:
		var st: SurfaceTool = groups[mat] as SurfaceTool
		st.commit(out)
		var si: int = out.get_surface_count() - 1
		if mat is Material:
			out.surface_set_material(si, mat as Material)

	if add_lightbar and roof_max_y > 0.5:
		var rz: float = (roof_z_sum / maxf(float(roof_z_cnt), 1.0)) if roof_z_cnt > 0 else 0.25
		_append_police_lightbar(out, roof_max_y, rz, lightbar_mat)

	if add_contact_shadow:
		_append_contact_shadow(out, car_w, car_l)

	return out


static func _append_paint_surface(st: SurfaceTool, src_mesh: Mesh, si: int, xf: Transform3D) -> void:
	var a: Array = src_mesh.surface_get_arrays(si)
	var verts: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
	if verts.is_empty():
		return
	var norms: PackedVector3Array = a[Mesh.ARRAY_NORMAL] if a[Mesh.ARRAY_NORMAL] != null else PackedVector3Array()
	var ix: PackedInt32Array = a[Mesh.ARRAY_INDEX] if a[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
	var n_basis: Basis = xf.basis.inverse().transposed()
	var flip: bool = xf.basis.determinant() < 0.0
	var count: int = ix.size() if not ix.is_empty() else verts.size()
	for k: int in range(0, count - 2, 3):
		var i0: int = ix[k] if not ix.is_empty() else k
		var i1: int = ix[k + (2 if flip else 1)] if not ix.is_empty() else k + (2 if flip else 1)
		var i2: int = ix[k + (1 if flip else 2)] if not ix.is_empty() else k + (1 if flip else 2)
		var p0: Vector3 = xf * verts[i0]
		var p1: Vector3 = xf * verts[i1]
		var p2: Vector3 = xf * verts[i2]
		if not norms.is_empty():
			st.set_normal((n_basis * norms[i0]).normalized())
			st.add_vertex(p0)
			st.set_normal((n_basis * norms[i1]).normalized())
			st.add_vertex(p1)
			st.set_normal((n_basis * norms[i2]).normalized())
			st.add_vertex(p2)
		else:
			var fn: Vector3 = (p2 - p0).cross(p1 - p0).normalized()
			st.set_normal(fn)
			st.add_vertex(p0)
			st.set_normal(fn)
			st.add_vertex(p1)
			st.set_normal(fn)
			st.add_vertex(p2)


static func _append_police_lightbar(out: ArrayMesh, roof_y: float, roof_z: float, lightbar_mat: Material) -> void:
	# Sleek low-profile interceptor roof lightbar: dark housing + flush roof feet + red/white/blue LED pods
	var bracket_mb := MeshBuilder.new()
	var dark := Color(0.06, 0.07, 0.08)
	var bar_z: float = roof_z - 0.06
	# Mounting feet seated slightly into the roof curvature so there is never a floating gap
	bracket_mb.box(Transform3D(Basis.IDENTITY, Vector3(-0.35, roof_y - 0.005, bar_z)), Vector3(0.09, 0.045, 0.14), dark)
	bracket_mb.box(Transform3D(Basis.IDENTITY, Vector3(0.35, roof_y - 0.005, bar_z)), Vector3(0.09, 0.045, 0.14), dark)
	# Slim main housing base
	bracket_mb.box(Transform3D(Basis.IDENTITY, Vector3(0.0, roof_y + 0.015, bar_z)), Vector3(0.86, 0.026, 0.16), dark)
	var bracket_mat := StandardMaterial3D.new()
	bracket_mat.albedo_color = dark
	bracket_mat.metallic = 0.25
	bracket_mat.roughness = 0.45
	_add_surface(out, bracket_mb, bracket_mat)
	out.surface_set_name(out.get_surface_count() - 1, "lightbar_mount")

	var light_mb := MeshBuilder.new()
	var pod_y: float = roof_y + 0.050
	light_mb.box(Transform3D(Basis.IDENTITY, Vector3(-0.24, pod_y, bar_z)), Vector3(0.34, 0.048, 0.145), Color(1.0, 0.06, 0.06))
	light_mb.box(Transform3D(Basis.IDENTITY, Vector3(0.0, pod_y, bar_z)), Vector3(0.13, 0.044, 0.135), Color(0.96, 0.98, 1.0))
	light_mb.box(Transform3D(Basis.IDENTITY, Vector3(0.24, pod_y, bar_z)), Vector3(0.34, 0.048, 0.145), Color(0.06, 0.32, 1.0))
	var lmat: Material = lightbar_mat
	if lmat == null:
		var m := StandardMaterial3D.new()
		m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		m.vertex_color_use_as_albedo = true
		m.disable_receive_shadows = true
		m.albedo_color = Color(2.6, 0.32, 0.48)
		lmat = m
	_add_surface(out, light_mb, lmat)
	out.surface_set_name(out.get_surface_count() - 1, "lightbar")


static func _append_contact_shadow(out: ArrayMesh, car_w: float, car_l: float) -> void:
	var sm: PlaneMesh = contact_shadow_mesh()
	var hw: float = clampf(car_w * 0.56, 1.05, 1.35)
	var hl: float = clampf(car_l * 0.54, 2.35, 2.85)
	var y: float = 0.035
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = PackedVector3Array([
		Vector3(-hw, y, -hl),
		Vector3(hw, y, -hl),
		Vector3(hw, y, hl),
		Vector3(-hw, y, hl),
	])
	arrays[Mesh.ARRAY_NORMAL] = PackedVector3Array([Vector3.UP, Vector3.UP, Vector3.UP, Vector3.UP])
	arrays[Mesh.ARRAY_TEX_UV] = PackedVector2Array([Vector2(0.0, 0.0), Vector2(1.0, 0.0), Vector2(1.0, 1.0), Vector2(0.0, 1.0)])
	arrays[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2, 0, 2, 3])
	var si: int = out.get_surface_count()
	out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	out.surface_set_material(si, sm.material)
	out.surface_set_name(si, "contact_shadow")


static func _is_interior_mat(nm: String, def: Dictionary) -> bool:
	if nm == "":
		return false
	if _name_in(nm, def.get("no_shadow_mats", [])):
		return true
	return nm.contains("Interior") or nm.contains("mM_Engine")


static func _fix_mat(src: BaseMaterial3D, nm: String, def: Dictionary) -> StandardMaterial3D:
	var o: Dictionary = def.get("mats", {}).get(nm, def.get("mats_default", {}))
	if o.is_empty() or o.get("skip", false):
		return null
	var m := src.duplicate() as StandardMaterial3D
	m.emission_enabled = bool(o.get("emit", false))
	if o.get("opaque", false):
		m.transparency = BaseMaterial3D.TRANSPARENCY_DISABLED
	m.roughness = float(o.get("rough", 0.6))
	m.metallic = float(o.get("metal", 0.0))
	m.albedo_color = Color(1.0, 1.0, 1.0) * float(o.get("tint", 1.0))
	m.albedo_color.a = 1.0
	if o.has("weave_m"):
		m.uv1_triplanar = true
		m.uv1_scale = Vector3.ONE / float(o["weave_m"])
	var tex_dir: String = str(def.get("tex_dir", ""))
	if o.has("nm") and tex_dir != "" and ResourceLoader.exists(tex_dir + str(o["nm"]) + ".png"):
		m.normal_enabled = true
		m.normal_texture = load(tex_dir + str(o["nm"]) + ".png") as Texture2D
	if o.has("occ") and tex_dir != "" and ResourceLoader.exists(tex_dir + str(o["occ"]) + ".png"):
		m.ao_enabled = true
		m.ao_texture = load(tex_dir + str(o["occ"]) + ".png") as Texture2D
		m.ao_texture_channel = BaseMaterial3D.TEXTURE_CHANNEL_RED
	return m


static func _make_paint_mat(col: Color, dark_gloss: bool) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = col
	m.metallic = 0.62 if dark_gloss else 0.55
	m.metallic_specular = 0.75 if dark_gloss else 0.70
	m.roughness = 0.22 if dark_gloss else 0.28
	m.clearcoat_enabled = true
	m.clearcoat = 1.0
	m.clearcoat_roughness = 0.03 if dark_gloss else 0.04
	return m


static func _make_npc_window() -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(0.025, 0.035, 0.05)
	m.metallic = 0.25
	m.metallic_specular = 1.0
	m.roughness = 0.05
	m.clearcoat_enabled = true
	m.clearcoat = 1.0
	m.clearcoat_roughness = 0.03
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	return m


static func _make_clear_glass() -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.albedo_color = Color(0.03, 0.045, 0.06, 0.28)
	m.metallic_specular = 1.0
	m.roughness = 0.03
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	return m


static func _make_glow(col: Color, energy: float) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = col * 0.5
	m.roughness = 0.3
	m.emission_enabled = energy > 0.0
	m.emission = col
	m.emission_energy_multiplier = energy
	return m


static func _rel_to_model(root: Node3D, n: Node3D) -> Transform3D:
	var xf: Transform3D = n.transform
	var p: Node = n.get_parent()
	while p is Node3D and p != root:
		xf = (p as Node3D).transform * xf
		p = p.get_parent()
	return root.transform * xf


static func _group_matches(m: Node, root: Node, keys: Array) -> bool:
	if keys.is_empty():
		return false
	var n: Node = m
	while n != null and n != root:
		for k: Variant in keys:
			if String(n.name).contains(str(k)):
				return true
		n = n.get_parent()
	return false


static func _name_in(nm: String, keys: Array) -> bool:
	if nm == "" or keys.is_empty():
		return false
	for k: Variant in keys:
		if nm.contains(str(k)):
			return true
	return false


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
