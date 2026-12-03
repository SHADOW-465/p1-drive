class_name PetrolStation
extends RefCounted
## Merged roadside petrol station builder (0 extra nodes, 0 extra draw calls).
## Follows the crisp architectural box language of world/garage.gd: concrete forecourt apron,
## yellow drive-in bay stripes, shop building with lit windows and "PETROL" signboard,
## cantilevered canopy on 4 structural pillars with warm under-canopy lights, 2 raised islands
## with 4 detailed fuel pumps, and a tall illuminated price totem.
## Local frame: +fwd faces the road, +rt = fwd.cross(UP) runs parallel to the road.


static func build_all(
	tx: int, tz: int, origin: Vector3, t_verts: PackedVector3Array,
	used_sites: Array[Vector2],
	verts: PackedVector3Array, norms: PackedVector3Array, uvs: PackedVector2Array, cols: PackedColorArray, idx: PackedInt32Array,
	g_verts: PackedVector3Array, g_norms: PackedVector3Array, g_uvs: PackedVector2Array, g_cols: PackedColorArray, g_idx: PackedInt32Array,
	faces: PackedVector3Array
) -> bool:
	var any: bool = false
	for p: Dictionary in OsmWorld.meta.get("petrol", []):
		var pos: Array = p.get("pos", [])
		if pos.size() < 3:
			continue
		var wx: float = float(pos[0])
		var wz: float = float(pos[2])
		if floori(wx / TileGen.TILE) != tx or floori(wz / TileGen.TILE) != tz:
			continue
		var lx: float = wx - origin.x
		var lz: float = wz - origin.z
		if lx < 14.0 or lx > TileGen.TILE - 14.0 or lz < 14.0 or lz > TileGen.TILE - 14.0:
			continue
		if not PoiBuilder._dry_area(origin, lx, lz, 10.0):
			continue

		var base_y: float = PoiBuilder._terrain_y(t_verts, lx, lz)
		if is_nan(base_y):
			base_y = OsmWorld.height(wx, wz)
		if base_y < -1.0:
			continue

		var np: Dictionary = RoadGraph.nearest_point(Vector3(wx, base_y, wz), 250.0)
		var yaw: float = deg_to_rad(float(p.get("yaw", 0.0)))
		var fwd_yaw := Vector3(sin(yaw), 0.0, cos(yaw))
		var fwd: Vector3 = fwd_yaw
		var near_road_y: float = NAN
		if not np.is_empty():
			var rp: Vector3 = np["pos"]
			var d_road := Vector3(rp.x - wx, 0.0, rp.z - wz)
			if d_road.length_squared() > 1.0:
				fwd = d_road.normalized()
			if d_road.length() < 40.0:
				near_road_y = rp.y

		var placed: Dictionary = _pick_site(origin, t_verts, lx, lz, fwd, fwd_yaw, near_road_y)
		if placed.is_empty():
			continue

		var c: Vector3 = placed["c"]
		var pfwd: Vector3 = placed["fwd"]
		var prt: Vector3 = placed["rt"]
		var foot_y: float = float(placed["foot_y"])

		var v0: int = verts.size()
		var i0: int = idx.size()
		var gv0: int = g_verts.size()
		var gi0: int = g_idx.size()
		var f0: int = faces.size()

		_emit_station(c, foot_y, pfwd, prt, verts, norms, uvs, cols, idx, g_verts, g_norms, g_uvs, g_cols, g_idx, faces)

		RoadMesher._rollback_if_blocked(v0, i0, gv0, gi0, origin, verts, norms, uvs, cols, idx, g_verts, g_norms, g_uvs, g_cols, g_idx)
		if verts.size() == v0:
			faces.resize(f0)
			continue
		RoadMesher._drop_blocking_faces(f0, origin, faces)
		any = true
		used_sites.append(Vector2(c.x, c.z))
	return any


static func _pick_site(origin: Vector3, t_verts: PackedVector3Array, lx: float, lz: float, fwd_road: Vector3, fwd_yaw: Vector3, near_road_y: float) -> Dictionary:
	var dirs: Array[Vector3] = [fwd_road]
	if fwd_road.dot(fwd_yaw) < 0.99:
		dirs.append(fwd_yaw)
	for dir: Vector3 in dirs:
		var rt: Vector3 = dir.cross(Vector3.UP).normalized()
		for back_off: float in [0.0, -4.0, -8.0]:
			var cx: float = lx + dir.x * back_off
			var cz: float = lz + dir.z * back_off
			if cx < 14.0 or cx > TileGen.TILE - 14.0 or cz < 14.0 or cz > TileGen.TILE - 14.0:
				continue
			if not PoiBuilder._dry_area(origin, cx, cz, 10.0):
				continue
			var span: Vector3 = PoiBuilder._ground_span(t_verts, origin, cx, cz, dir, rt, 12.2, 8.6)
			var floor_y: float
			var foot_y: float
			if is_nan(span.x):
				var ty: float = OsmWorld.height(cx + origin.x, cz + origin.z)
				floor_y = ty + 0.08
				foot_y = ty - 2.4
			else:
				var slope: float = span.z - span.y
				if slope <= 1.2:
					floor_y = lerpf(span.x, span.z, 0.35) + 0.04
				elif slope <= 3.5:
					floor_y = span.z + 0.06
				else:
					floor_y = lerpf(span.x, span.z, 0.65)
				if not is_nan(near_road_y) and absf(near_road_y - floor_y) < 1.2:
					floor_y = lerpf(floor_y, near_road_y + 0.02, 0.5)
				foot_y = span.y - 2.4
			var c := Vector3(cx, floor_y, cz)
			if PoiBuilder._site_clear(c, dir, rt, origin):
				return {"c": c, "fwd": dir, "rt": rt, "foot_y": foot_y}
	return {}


static func _emit_station(
	c: Vector3, foot_y: float, fwd: Vector3, rt: Vector3,
	verts: PackedVector3Array, norms: PackedVector3Array, uvs: PackedVector2Array, cols: PackedColorArray, idx: PackedInt32Array,
	g_verts: PackedVector3Array, g_norms: PackedVector3Array, g_uvs: PackedVector2Array, g_cols: PackedColorArray, g_idx: PackedInt32Array,
	faces: PackedVector3Array
) -> void:
	# Matte / concrete palette (COLOR.a = 0.45 in props.gdshader)
	var conc_apron := Color(0.46, 0.46, 0.44).srgb_to_linear(); conc_apron.a = 0.45
	var conc_light := Color(0.76, 0.75, 0.72).srgb_to_linear(); conc_light.a = 0.45
	var wall := Color(0.84, 0.81, 0.75).srgb_to_linear(); wall.a = 0.45
	var dark := Color(0.11, 0.12, 0.14).srgb_to_linear(); dark.a = 0.45
	var brand_red := Color(0.86, 0.13, 0.10).srgb_to_linear(); brand_red.a = 0.45
	var yellow := Color(1.0, 0.80, 0.04).srgb_to_linear(); yellow.a = 0.45

	# Metallic / glass palette (COLOR.a = 0.25 in props.gdshader)
	var metal_dark := Color(0.24, 0.26, 0.30).srgb_to_linear(); metal_dark.a = 0.25
	var metal_silver := Color(0.68, 0.71, 0.75).srgb_to_linear(); metal_silver.a = 0.25
	var glass := Color(0.14, 0.26, 0.34).srgb_to_linear(); glass.a = 0.25

	# Always-lit emissive accents (COLOR.a = 0.95 -> cls > 0.89 in props.gdshader)
	var glow_amber := Color(1.0, 0.62, 0.08, 0.95)
	var glow_warm := Color(1.0, 0.88, 0.62, 0.95)
	var glow_red := Color(1.0, 0.18, 0.10, 0.95)
	var glow_green := Color(0.18, 0.90, 0.40, 0.95)
	var glow_white := Color(0.95, 0.97, 1.0, 0.95)

	# 1. Concrete forecourt apron + solid foundation plinth down to foot_y (never floats)
	var plinth_h: float = maxf(c.y - foot_y, 1.4)
	var apron_c := Vector3(c.x, c.y - plinth_h * 0.5, c.z)
	RoadMesher._add_box(apron_c, fwd, rt, Vector3(25.6, plinth_h, 17.6), conc_apron, verts, norms, uvs, cols, idx)
	RoadMesher._add_box_faces(apron_c, fwd, rt, Vector3(25.6, plinth_h, 17.6), faces)

	# Lighter concrete forecourt bay slab under canopy
	var cx_main: float = -1.4
	_box(c, fwd, rt, cx_main, 0.015, 2.7, Vector3(17.4, 0.03, 10.6), conc_light, verts, norms, uvs, cols, idx)

	# Perimeter curbs along rear and side edges (front stays fully open for drive-in access)
	_box(c, fwd, rt, 0.0, 0.18, -8.6, Vector3(25.6, 0.36, 0.38), conc_light, verts, norms, uvs, cols, idx)
	_box(c, fwd, rt, -12.6, 0.18, -2.2, Vector3(0.38, 0.36, 12.8), conc_light, verts, norms, uvs, cols, idx)
	_box(c, fwd, rt, 12.6, 0.18, -2.2, Vector3(0.38, 0.36, 12.8), conc_light, verts, norms, uvs, cols, idx)

	# 2. Yellow drive-in bay markings (outer & inner refueling lanes under the canopy)
	for lane_z: Array in [[4.05, 7.15], [-1.35, 1.35]]:
		var z0: float = float(lane_z[0])
		var z1: float = float(lane_z[1])
		var zm: float = (z0 + z1) * 0.5
		var lw: float = z1 - z0
		_box(c, fwd, rt, cx_main, 0.04, z0, Vector3(15.2, 0.03, 0.28), yellow, verts, norms, uvs, cols, idx)
		_box(c, fwd, rt, cx_main, 0.04, z1, Vector3(15.2, 0.03, 0.28), yellow, verts, norms, uvs, cols, idx)
		for bx: float in [-8.9, -1.4, 6.1]:
			_box(c, fwd, rt, bx, 0.04, zm, Vector3(0.28, 0.03, lw), yellow, verts, norms, uvs, cols, idx)

	# 3. Petrol shop / kiosk building at rear of forecourt (z = -8.2..-3.4)
	_emit_shop(c, fwd, rt, cx_main, conc_light, wall, dark, brand_red, yellow, metal_silver, glass, glow_amber, glow_warm, glow_white, verts, norms, uvs, cols, idx, faces)

	# 4. Fuel canopy on 4 clad structural pillars + under-canopy warm LED panels + "PETROL" fascia sign
	_emit_canopy(c, fwd, rt, cx_main, conc_light, dark, brand_red, yellow, metal_dark, glow_amber, glow_warm, verts, norms, uvs, cols, idx, g_verts, g_norms, g_uvs, g_cols, g_idx, faces)

	# 5. Two raised concrete pump islands + 4 detailed fuel pumps + yellow safety bollards
	_emit_islands_and_pumps(c, fwd, rt, conc_light, wall, dark, brand_red, yellow, metal_dark, glow_white, glow_green, verts, norms, uvs, cols, idx, faces)

	# 6. Tall illuminated roadside price totem (corner x = +11.0, z = +6.6)
	_emit_totem(c, fwd, rt, 11.0, 6.6, conc_light, dark, brand_red, glow_amber, glow_red, glow_green, verts, norms, uvs, cols, idx, g_verts, g_norms, g_uvs, g_cols, g_idx, faces)


static func _emit_shop(
	c: Vector3, fwd: Vector3, rt: Vector3, cx: float,
	conc_light: Color, wall: Color, dark: Color, brand_red: Color, yellow: Color,
	metal_silver: Color, glass: Color, glow_amber: Color, glow_warm: Color, glow_white: Color,
	verts: PackedVector3Array, norms: PackedVector3Array, uvs: PackedVector2Array, cols: PackedColorArray, idx: PackedInt32Array,
	faces: PackedVector3Array
) -> void:
	# Raised concrete sidewalk along shopfront + yellow safety curb edge
	_box(c, fwd, rt, cx, 0.09, -2.65, Vector3(17.2, 0.18, 1.55), conc_light, verts, norms, uvs, cols, idx)
	_box(c, fwd, rt, cx, 0.17, -1.90, Vector3(17.2, 0.05, 0.14), yellow, verts, norms, uvs, cols, idx)

	# Main shop building shell (garage.gd cream walls + charcoal roof + red brand fascia)
	_box_solid(c, fwd, rt, cx, 2.15, -5.8, Vector3(16.4, 4.3, 4.8), wall, verts, norms, uvs, cols, idx, faces)
	_box(c, fwd, rt, cx, 0.26, -5.8, Vector3(16.56, 0.52, 4.96), dark, verts, norms, uvs, cols, idx)
	_box(c, fwd, rt, cx, 4.05, -5.65, Vector3(16.9, 0.46, 5.2), brand_red, verts, norms, uvs, cols, idx)
	_box(c, fwd, rt, cx, 4.46, -5.60, Vector3(17.4, 0.38, 5.6), dark, verts, norms, uvs, cols, idx)
	# Warm glowing light bar under shopfront eave
	_box(c, fwd, rt, cx, 3.72, -3.12, Vector3(16.2, 0.10, 0.14), glow_warm, verts, norms, uvs, cols, idx)

	# Central sliding glass entrance doorway + small entrance awning
	_box(c, fwd, rt, cx, 1.48, -3.38, Vector3(2.8, 2.65, 0.14), dark, verts, norms, uvs, cols, idx)
	_box(c, fwd, rt, cx, 1.40, -3.35, Vector3(2.35, 2.40, 0.16), glass, verts, norms, uvs, cols, idx)
	_box(c, fwd, rt, cx, 1.40, -3.32, Vector3(0.10, 2.40, 0.18), metal_silver, verts, norms, uvs, cols, idx)
	_box(c, fwd, rt, cx, 2.38, -3.31, Vector3(2.15, 0.18, 0.16), glow_warm, verts, norms, uvs, cols, idx)
	_box(c, fwd, rt, cx, 2.94, -2.90, Vector3(3.6, 0.16, 1.05), dark, verts, norms, uvs, cols, idx)
	_box(c, fwd, rt, cx, 2.94, -2.36, Vector3(3.64, 0.10, 0.08), brand_red, verts, norms, uvs, cols, idx)

	# Flanking tinted storefront windows with silver mullions & warm interior light strips
	for side: float in [-1.0, 1.0]:
		var wx: float = cx + side * 4.75
		_box(c, fwd, rt, wx, 1.92, -3.38, Vector3(5.3, 2.25, 0.14), dark, verts, norms, uvs, cols, idx)
		_box(c, fwd, rt, wx, 1.92, -3.35, Vector3(4.95, 1.96, 0.16), glass, verts, norms, uvs, cols, idx)
		_box(c, fwd, rt, wx, 2.68, -3.31, Vector3(4.75, 0.18, 0.16), glow_warm, verts, norms, uvs, cols, idx)
		for mx: float in [-1.65, 0.0, 1.65]:
			_box(c, fwd, rt, wx + mx, 1.92, -3.32, Vector3(0.08, 1.98, 0.18), metal_silver, verts, norms, uvs, cols, idx)

	# Shop front "PETROL" signboard mounted cleanly below the canopy ceiling above the entrance awning
	_box(c, fwd, rt, cx, 3.44, -3.28, Vector3(5.2, 0.72, 0.16), dark, verts, norms, uvs, cols, idx)
	_emit_petrol_word(c + rt * cx + fwd * -3.18 + Vector3(0.0, 3.44, 0.0), fwd, -rt, 0.44, 0.36, 0.09, 0.16, 0.06, glow_amber, verts, norms, uvs, cols, idx)

	# Air/water service unit & service bin on shop walkway
	_box(c, fwd, rt, cx + 7.4, 0.90, -2.75, Vector3(0.75, 1.45, 0.55), metal_silver, verts, norms, uvs, cols, idx)
	_box(c, fwd, rt, cx + 7.4, 1.70, -2.75, Vector3(0.80, 0.20, 0.60), brand_red, verts, norms, uvs, cols, idx)
	_box(c, fwd, rt, cx + 7.4, 1.28, -2.46, Vector3(0.42, 0.32, 0.06), glow_white, verts, norms, uvs, cols, idx)
	_box(c, fwd, rt, cx - 7.5, 0.62, -2.75, Vector3(0.65, 0.90, 0.65), dark, verts, norms, uvs, cols, idx)
	_box(c, fwd, rt, cx - 7.5, 1.12, -2.75, Vector3(0.70, 0.14, 0.70), brand_red, verts, norms, uvs, cols, idx)


static func _emit_canopy(
	c: Vector3, fwd: Vector3, rt: Vector3, cx: float,
	conc_light: Color, dark: Color, brand_red: Color, yellow: Color, metal_dark: Color,
	glow_amber: Color, glow_warm: Color,
	verts: PackedVector3Array, norms: PackedVector3Array, uvs: PackedVector2Array, cols: PackedColorArray, idx: PackedInt32Array,
	g_verts: PackedVector3Array, g_norms: PackedVector3Array, g_uvs: PackedVector2Array, g_cols: PackedColorArray, g_idx: PackedInt32Array,
	faces: PackedVector3Array
) -> void:
	var cz: float = 2.8
	# Bright soffit ceiling deck (bottom clearance at y = 4.85 m)
	_box(c, fwd, rt, cx, 5.00, cz, Vector3(17.0, 0.30, 9.0), conc_light, verts, norms, uvs, cols, idx)
	# Bold red brand fascia skirt wrapping all 4 edges
	_box(c, fwd, rt, cx, 5.45, cz, Vector3(17.4, 0.64, 9.4), brand_red, verts, norms, uvs, cols, idx)
	# Continuous illuminated amber fascia accent ribbon
	_box(c, fwd, rt, cx, 5.18, cz, Vector3(17.50, 0.11, 9.50), glow_amber, verts, norms, uvs, cols, idx)
	# Dark charcoal roof cap
	_box(c, fwd, rt, cx, 5.86, cz, Vector3(17.5, 0.20, 9.5), dark, verts, norms, uvs, cols, idx)

	# Structural longitudinal steel girder beams underneath the canopy connecting the pillar lines
	for px: float in [-8.4, 5.6]:
		_box(c, fwd, rt, px, 4.72, cz, Vector3(0.46, 0.28, 8.6), metal_dark, verts, norms, uvs, cols, idx)

	# Front canopy "PETROL" signboard facing the road (+fwd)
	_box(c, fwd, rt, cx, 5.52, 7.56, Vector3(7.6, 0.96, 0.16), dark, verts, norms, uvs, cols, idx)
	_emit_petrol_word(c + rt * cx + fwd * 7.66 + Vector3(0.0, 5.52, 0.0), fwd, -rt, 0.66, 0.56, 0.13, 0.25, 0.07, glow_amber, verts, norms, uvs, cols, idx)

	# 4 clad structural pillars: 2 on the shop curb (z = -1.55) and 2 on the outer ends of the pump islands (z = +2.70)
	# Keeps BOTH outer and inner drive-in lanes 100% open end-to-end.
	for px: float in [-8.4, 5.6]:
		for pz: float in [-1.55, 2.70]:
			_box(c, fwd, rt, px, 0.24, pz, Vector3(0.88, 0.48, 0.88), conc_light, verts, norms, uvs, cols, idx)
			_box(c, fwd, rt, px, 0.68, pz, Vector3(0.80, 0.40, 0.80), yellow, verts, norms, uvs, cols, idx)
			_box_solid(c, fwd, rt, px, 2.66, pz, Vector3(0.64, 3.60, 0.64), conc_light, verts, norms, uvs, cols, idx, faces)
			_box(c, fwd, rt, px, 4.65, pz, Vector3(0.72, 0.42, 0.72), brand_red, verts, norms, uvs, cols, idx)

	# 6 recessed warm-white LED soffit light panels under the canopy ceiling (garage.gd light-strip language)
	for lx: float in [-6.0, -1.4, 3.2]:
		for lz: float in [0.4, 5.2]:
			_box(c, fwd, rt, lx, 4.82, lz, Vector3(2.8, 0.07, 0.72), glow_warm, verts, norms, uvs, cols, idx)

	# 2 additive ground glow pools illuminating the concrete forecourt at dusk/night
	var pool_col := Color(1.0, 0.85, 0.56, 1.0)
	RoadMesher._add_glow_quad(c + rt * -4.6 + fwd * 2.8 + Vector3(0.0, 0.07, 0.0), fwd, rt, 7.6, pool_col, g_verts, g_norms, g_uvs, g_cols, g_idx)
	RoadMesher._add_glow_quad(c + rt * 1.8 + fwd * 2.8 + Vector3(0.0, 0.07, 0.0), fwd, rt, 7.6, pool_col, g_verts, g_norms, g_uvs, g_cols, g_idx)


static func _emit_islands_and_pumps(
	c: Vector3, fwd: Vector3, rt: Vector3,
	conc_light: Color, wall: Color, dark: Color, brand_red: Color, yellow: Color,
	metal_dark: Color, glow_white: Color, glow_green: Color,
	verts: PackedVector3Array, norms: PackedVector3Array, uvs: PackedVector2Array, cols: PackedColorArray, idx: PackedInt32Array,
	faces: PackedVector3Array
) -> void:
	var iz: float = 2.70
	# Two raised concrete pump islands with a 2.0 m central pedestrian crosswalk gap at x = -1.4
	for isl_x: float in [-5.7, 2.9]:
		_box(c, fwd, rt, isl_x, 0.12, iz, Vector3(6.6, 0.24, 1.56), conc_light, verts, norms, uvs, cols, idx)
		# Yellow painted safety curb edge band
		_box(c, fwd, rt, isl_x, 0.10, iz, Vector3(6.68, 0.12, 1.64), yellow, verts, norms, uvs, cols, idx)
		# Collider covering the island & pumps
		RoadMesher._add_box_faces(c + rt * isl_x + fwd * iz + Vector3(0.0, 1.05, 0.0), fwd, rt, Vector3(6.6, 2.1, 1.56), faces)

	# 4 yellow safety bollards guarding the central pedestrian crossing ends of both islands
	for bx: float in [-2.55, -0.25]:
		for bz: float in [iz - 0.45, iz + 0.45]:
			_box(c, fwd, rt, bx, 0.62, bz, Vector3(0.18, 0.80, 0.18), yellow, verts, norms, uvs, cols, idx)
			_box(c, fwd, rt, bx, 1.04, bz, Vector3(0.20, 0.08, 0.20), dark, verts, norms, uvs, cols, idx)

	# 4 detailed fuel pumps (2 per island)
	for px: float in [-6.3, -3.7, 0.9, 3.5]:
		# Dark steel base pedestal
		_box(c, fwd, rt, px, 0.56, iz, Vector3(0.98, 0.64, 0.62), metal_dark, verts, norms, uvs, cols, idx)
		# Crisp white/cream upper dispenser body
		_box(c, fwd, rt, px, 1.38, iz, Vector3(0.92, 1.00, 0.56), wall, verts, norms, uvs, cols, idx)
		# Red top grade header cap
		_box(c, fwd, rt, px, 2.02, iz, Vector3(1.04, 0.28, 0.66), brand_red, verts, norms, uvs, cols, idx)
		# Digital price/volume display bezels & glowing screens on BOTH front (+fwd) and back (-fwd) faces
		for sz: float in [-1.0, 1.0]:
			_box(c, fwd, rt, px, 1.48, iz + sz * 0.29, Vector3(0.68, 0.46, 0.05), dark, verts, norms, uvs, cols, idx)
			_box(c, fwd, rt, px, 1.55, iz + sz * 0.31, Vector3(0.54, 0.22, 0.04), glow_white, verts, norms, uvs, cols, idx)
			_box(c, fwd, rt, px, 1.33, iz + sz * 0.31, Vector3(0.46, 0.09, 0.04), glow_green, verts, norms, uvs, cols, idx)
		# Side fuel hoses & colored nozzle holsters (green unleaded / red premium)
		for sx: float in [-1.0, 1.0]:
			_box(c, fwd, rt, px + sx * 0.52, 1.18, iz, Vector3(0.12, 0.72, 0.14), metal_dark, verts, norms, uvs, cols, idx)
			var noz_col: Color = yellow if sx < 0.0 else brand_red
			_box(c, fwd, rt, px + sx * 0.52, 1.50, iz, Vector3(0.14, 0.18, 0.18), noz_col, verts, norms, uvs, cols, idx)


static func _emit_totem(
	c: Vector3, fwd: Vector3, rt: Vector3, tx_l: float, tz_l: float,
	conc_light: Color, dark: Color, brand_red: Color,
	glow_amber: Color, glow_red: Color, glow_green: Color,
	verts: PackedVector3Array, norms: PackedVector3Array, uvs: PackedVector2Array, cols: PackedColorArray, idx: PackedInt32Array,
	g_verts: PackedVector3Array, g_norms: PackedVector3Array, g_uvs: PackedVector2Array, g_cols: PackedColorArray, g_idx: PackedInt32Array,
	faces: PackedVector3Array
) -> void:
	# Concrete foundation plinth
	_box(c, fwd, rt, tx_l, 0.22, tz_l, Vector3(2.3, 0.44, 1.2), conc_light, verts, norms, uvs, cols, idx)
	# Dark charcoal structural pylon monolith
	_box_solid(c, fwd, rt, tx_l, 4.45, tz_l, Vector3(1.85, 8.05, 0.58), dark, verts, norms, uvs, cols, idx, faces)
	# Twin red vertical brand fins framing the pylon
	for sx: float in [-1.0, 1.0]:
		_box(c, fwd, rt, tx_l + sx * 0.98, 4.55, tz_l, Vector3(0.16, 8.25, 0.66), brand_red, verts, norms, uvs, cols, idx)
	# Top illuminated brand crown box
	_box(c, fwd, rt, tx_l, 7.90, tz_l, Vector3(2.14, 1.40, 0.70), brand_red, verts, norms, uvs, cols, idx)
	_box(c, fwd, rt, tx_l, 7.90, tz_l, Vector3(1.64, 0.42, 0.76), glow_amber, verts, norms, uvs, cols, idx)
	# 3 lit fuel-grade price rows (visible from both road directions)
	var rows: Array = [[5.95, glow_green], [4.95, glow_amber], [3.95, glow_red]]
	for row: Array in rows:
		var ry: float = float(row[0])
		var rcol: Color = row[1] as Color
		_box(c, fwd, rt, tx_l, ry, tz_l, Vector3(1.66, 0.66, 0.64), dark, verts, norms, uvs, cols, idx)
		_box(c, fwd, rt, tx_l, ry, tz_l, Vector3(1.36, 0.28, 0.70), rcol, verts, norms, uvs, cols, idx)
	# Warm ground glow pool around totem base
	RoadMesher._add_glow_quad(c + rt * tx_l + fwd * tz_l + Vector3(0.0, 0.07, 0.0), fwd, rt, 4.5, Color(1.0, 0.80, 0.48, 1.0), g_verts, g_norms, g_uvs, g_cols, g_idx)


## Emits crisp 3D merged block letters spelling "PETROL" centered at `center`, reading left-to-right along `read_rt`,
## facing outward along `face_fwd`. Uses 22 tiny boxes (0 extra nodes, 0 extra draw calls).
static func _emit_petrol_word(
	center: Vector3, face_fwd: Vector3, read_rt: Vector3,
	lh: float, lw: float, st: float, gap: float, depth: float, col: Color,
	verts: PackedVector3Array, norms: PackedVector3Array, uvs: PackedVector2Array, cols: PackedColorArray, idx: PackedInt32Array
) -> void:
	var total_w: float = 6.0 * lw + 5.0 * gap
	var start_x: float = -total_w * 0.5
	var bot_y: float = -lh * 0.5
	var mid_y: float = lh * 0.52
	var letters: PackedStringArray = ["P", "E", "T", "R", "O", "L"]
	for li: int in letters.size():
		var ox: float = start_x + float(li) * (lw + gap)
		match letters[li]:
			"P":
				_letter_bar(center, face_fwd, read_rt, ox, bot_y, 0.0, st, 0.0, lh, depth, col, verts, norms, uvs, cols, idx)
				_letter_bar(center, face_fwd, read_rt, ox, bot_y, 0.0, lw, lh - st, lh, depth, col, verts, norms, uvs, cols, idx)
				_letter_bar(center, face_fwd, read_rt, ox, bot_y, 0.0, lw, mid_y - st * 0.5, mid_y + st * 0.5, depth, col, verts, norms, uvs, cols, idx)
				_letter_bar(center, face_fwd, read_rt, ox, bot_y, lw - st, lw, mid_y, lh, depth, col, verts, norms, uvs, cols, idx)
			"E":
				_letter_bar(center, face_fwd, read_rt, ox, bot_y, 0.0, st, 0.0, lh, depth, col, verts, norms, uvs, cols, idx)
				_letter_bar(center, face_fwd, read_rt, ox, bot_y, 0.0, lw, lh - st, lh, depth, col, verts, norms, uvs, cols, idx)
				_letter_bar(center, face_fwd, read_rt, ox, bot_y, 0.0, lw * 0.86, mid_y - st * 0.5, mid_y + st * 0.5, depth, col, verts, norms, uvs, cols, idx)
				_letter_bar(center, face_fwd, read_rt, ox, bot_y, 0.0, lw, 0.0, st, depth, col, verts, norms, uvs, cols, idx)
			"T":
				_letter_bar(center, face_fwd, read_rt, ox, bot_y, 0.0, lw, lh - st, lh, depth, col, verts, norms, uvs, cols, idx)
				_letter_bar(center, face_fwd, read_rt, ox, bot_y, lw * 0.5 - st * 0.5, lw * 0.5 + st * 0.5, 0.0, lh, depth, col, verts, norms, uvs, cols, idx)
			"R":
				_letter_bar(center, face_fwd, read_rt, ox, bot_y, 0.0, st, 0.0, lh, depth, col, verts, norms, uvs, cols, idx)
				_letter_bar(center, face_fwd, read_rt, ox, bot_y, 0.0, lw, lh - st, lh, depth, col, verts, norms, uvs, cols, idx)
				_letter_bar(center, face_fwd, read_rt, ox, bot_y, 0.0, lw, mid_y - st * 0.5, mid_y + st * 0.5, depth, col, verts, norms, uvs, cols, idx)
				_letter_bar(center, face_fwd, read_rt, ox, bot_y, lw - st, lw, mid_y, lh, depth, col, verts, norms, uvs, cols, idx)
				_letter_bar(center, face_fwd, read_rt, ox, bot_y, lw * 0.50, lw * 0.78, mid_y * 0.45, mid_y, depth, col, verts, norms, uvs, cols, idx)
				_letter_bar(center, face_fwd, read_rt, ox, bot_y, lw * 0.70, lw, 0.0, mid_y * 0.55, depth, col, verts, norms, uvs, cols, idx)
			"O":
				_letter_bar(center, face_fwd, read_rt, ox, bot_y, 0.0, st, 0.0, lh, depth, col, verts, norms, uvs, cols, idx)
				_letter_bar(center, face_fwd, read_rt, ox, bot_y, lw - st, lw, 0.0, lh, depth, col, verts, norms, uvs, cols, idx)
				_letter_bar(center, face_fwd, read_rt, ox, bot_y, 0.0, lw, lh - st, lh, depth, col, verts, norms, uvs, cols, idx)
				_letter_bar(center, face_fwd, read_rt, ox, bot_y, 0.0, lw, 0.0, st, depth, col, verts, norms, uvs, cols, idx)
			"L":
				_letter_bar(center, face_fwd, read_rt, ox, bot_y, 0.0, st, 0.0, lh, depth, col, verts, norms, uvs, cols, idx)
				_letter_bar(center, face_fwd, read_rt, ox, bot_y, 0.0, lw, 0.0, st, depth, col, verts, norms, uvs, cols, idx)


static func _letter_bar(
	center: Vector3, face_fwd: Vector3, read_rt: Vector3, ox: float, bot_y: float,
	x0: float, x1: float, y0: float, y1: float, depth: float, col: Color,
	verts: PackedVector3Array, norms: PackedVector3Array, uvs: PackedVector2Array, cols: PackedColorArray, idx: PackedInt32Array
) -> void:
	var w: float = x1 - x0
	var h: float = y1 - y0
	var p: Vector3 = center + read_rt * (ox + (x0 + x1) * 0.5) + Vector3(0.0, bot_y + (y0 + y1) * 0.5, 0.0)
	var box_rt: Vector3 = face_fwd.cross(Vector3.UP).normalized()
	RoadMesher._add_box(p, face_fwd, box_rt, Vector3(w, h, depth), col, verts, norms, uvs, cols, idx)


static func _box(
	c: Vector3, fwd: Vector3, rt: Vector3, lx: float, ly: float, lz: float, sz: Vector3, col: Color,
	verts: PackedVector3Array, norms: PackedVector3Array, uvs: PackedVector2Array, cols: PackedColorArray, idx: PackedInt32Array
) -> void:
	RoadMesher._add_box(c + rt * lx + fwd * lz + Vector3(0.0, ly, 0.0), fwd, rt, sz, col, verts, norms, uvs, cols, idx)


static func _box_solid(
	c: Vector3, fwd: Vector3, rt: Vector3, lx: float, ly: float, lz: float, sz: Vector3, col: Color,
	verts: PackedVector3Array, norms: PackedVector3Array, uvs: PackedVector2Array, cols: PackedColorArray, idx: PackedInt32Array,
	faces: PackedVector3Array
) -> void:
	var p: Vector3 = c + rt * lx + fwd * lz + Vector3(0.0, ly, 0.0)
	RoadMesher._add_box(p, fwd, rt, sz, col, verts, norms, uvs, cols, idx)
	RoadMesher._add_box_faces(p, fwd, rt, sz, faces)
