class_name PoiBuilder
extends RefCounted
## Worker-side OSM petrol stations, 3D landmark markers (meta["landmarks"]), and rural small-town roadside clusters.
## Everything merges into the tile's existing Props + Glow arrays (0 extra nodes, 0 extra draw calls).

const MAX_LANDMARK_TRIS: int = 380
const MAX_RURAL_TRIS: int = 1800  # strict < 2000 extra tris per rural tile
const MAX_CLUSTERS_TILE: int = 2
const RURAL_MAX_BLDGS: int = 40  # excludes downtown Tokyo/Ginza, Monaco Harbour, downtown Dubai


static func build(d: Dictionary, tx: int, tz: int) -> void:
	var ox: float = tx * TileGen.TILE
	var oz: float = tz * TileGen.TILE
	var origin := Vector3(ox, 0.0, oz)
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var uvs := PackedVector2Array()
	var cols := PackedColorArray()
	var idx := PackedInt32Array()
	var g_verts := PackedVector3Array()
	var g_norms := PackedVector3Array()
	var g_uvs := PackedVector2Array()
	var g_cols := PackedColorArray()
	var g_idx := PackedInt32Array()

	var t_verts: PackedVector3Array = d.get("verts", PackedVector3Array())
	var used_sites: Array[Vector2] = []

	var any: bool = _build_petrol(tx, tz, origin, used_sites, verts, norms, uvs, cols, idx, g_verts, g_norms, g_uvs, g_cols, g_idx)
	if _build_landmarks(tx, tz, origin, t_verts, used_sites, verts, norms, uvs, cols, idx, g_verts, g_norms, g_uvs, g_cols, g_idx):
		any = true
	if _build_rural_clusters(tx, tz, origin, t_verts, used_sites, verts, norms, uvs, cols, idx, g_verts, g_norms, g_uvs, g_cols, g_idx):
		any = true

	if not any or verts.is_empty():
		return
	var pd: Dictionary = d.get("props", {"verts": PackedVector3Array(), "norms": PackedVector3Array(), "uvs": PackedVector2Array(), "cols": PackedColorArray(), "idx": PackedInt32Array()})
	_append(pd, verts, norms, uvs, cols, idx)
	if not g_verts.is_empty():
		var gd: Dictionary = pd.get("glow", {"verts": PackedVector3Array(), "norms": PackedVector3Array(), "uvs": PackedVector2Array(), "cols": PackedColorArray(), "idx": PackedInt32Array()})
		_append(gd, g_verts, g_norms, g_uvs, g_cols, g_idx)
		pd["glow"] = gd
	d["props"] = pd


static func _build_petrol(tx: int, tz: int, origin: Vector3, used_sites: Array[Vector2], verts: PackedVector3Array, norms: PackedVector3Array, uvs: PackedVector2Array, cols: PackedColorArray, idx: PackedInt32Array, g_verts: PackedVector3Array, g_norms: PackedVector3Array, g_uvs: PackedVector2Array, g_cols: PackedColorArray, g_idx: PackedInt32Array) -> bool:
	var conc := Color(0.75, 0.74, 0.71).srgb_to_linear()
	conc.a = 0.45
	var post := Color(0.36, 0.38, 0.41).srgb_to_linear()
	post.a = 0.25
	var lamp := Color(1.0, 0.86, 0.62, 0.84)
	var red := Color(0.85, 0.12, 0.10).srgb_to_linear()
	red.a = 0.45
	var any: bool = false
	for p: Dictionary in OsmWorld.meta.get("petrol", []):
		var pos: Array = p["pos"]
		if floori(float(pos[0]) / TileGen.TILE) != tx or floori(float(pos[2]) / TileGen.TILE) != tz:
			continue
		var yaw: float = deg_to_rad(float(p.get("yaw", 0.0)))
		var fwd := Vector3(sin(yaw), 0.0, cos(yaw))
		var rt: Vector3 = fwd.cross(Vector3.UP).normalized()
		var c := Vector3(float(pos[0]) - origin.x, float(pos[1]), float(pos[2]) - origin.z)
		if not _site_clear(c, fwd, rt, origin):
			continue
		any = true
		used_sites.append(Vector2(c.x, c.z))
		RoadMesher._add_box(c + Vector3(0.0, -0.1, 0.0), fwd, rt, Vector3(26.0, 0.5, 18.0), conc, verts, norms, uvs, cols, idx)
		RoadMesher._add_box(c + Vector3(0.0, 5.6, 0.0), fwd, rt, Vector3(18.0, 0.5, 11.0), conc, verts, norms, uvs, cols, idx)
		RoadMesher._add_box(c + Vector3(0.0, 5.95, 0.0), fwd, rt, Vector3(18.2, 0.25, 11.2), red, verts, norms, uvs, cols, idx)
		for sx: float in [-1.0, 1.0]:
			for sz: float in [-1.0, 1.0]:
				RoadMesher._add_box(c + rt * (sx * 7.5) + fwd * (sz * 4.0) + Vector3(0.0, 2.8, 0.0), fwd, rt, Vector3(0.5, 5.6, 0.5), post, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(c + rt * (sx * 3.0) + Vector3(0.0, 0.8, 0.0), fwd, rt, Vector3(1.0, 1.5, 6.0), post, verts, norms, uvs, cols, idx)
		RoadMesher._add_box(c + rt * 12.5 + fwd * 7.0 + Vector3(0.0, 4.0, 0.0), fwd, rt, Vector3(0.6, 8.0, 0.6), post, verts, norms, uvs, cols, idx)
		RoadMesher._add_box(c + rt * 12.5 + fwd * 7.0 + Vector3(0.0, 8.6, 0.0), fwd, rt, Vector3(2.6, 1.6, 0.5), lamp, verts, norms, uvs, cols, idx)
		RoadMesher._add_glow_quad(c + Vector3(0.0, 5.3, 0.0), fwd, rt, 8.0, Color(1.0, 0.84, 0.56, 1.0), g_verts, g_norms, g_uvs, g_cols, g_idx)
	return any


static func _build_landmarks(tx: int, tz: int, origin: Vector3, t_verts: PackedVector3Array, used_sites: Array[Vector2], verts: PackedVector3Array, norms: PackedVector3Array, uvs: PackedVector2Array, cols: PackedColorArray, idx: PackedInt32Array, g_verts: PackedVector3Array, g_norms: PackedVector3Array, g_uvs: PackedVector2Array, g_cols: PackedColorArray, g_idx: PackedInt32Array) -> bool:
	var any: bool = false
	for lm: Dictionary in OsmWorld.meta.get("landmarks", []):
		var pos: Array = lm.get("pos", [])
		if pos.size() < 3:
			continue
		var wx: float = float(pos[0])
		var wy: float = float(pos[1])
		var wz: float = float(pos[2])
		if floori(wx / TileGen.TILE) != tx or floori(wz / TileGen.TILE) != tz:
			continue
		var reg: String = str(lm.get("region", _tile_region(tx, tz)))
		var cat: String = str(lm.get("cat", "yes"))
		var has_name: bool = str(lm.get("name", "")) != ""
		var pal: Dictionary = _palette(reg)

		var lx: float = wx - origin.x
		var lz: float = wz - origin.z
		var fwd: Vector3 = _face_road_dir(wx, wy, wz)
		var rt: Vector3 = fwd.cross(Vector3.UP).normalized()

		# Try exact site first, then small offsets away from road if exact pos touches a road corridor.
		var placed_c := Vector3.ZERO
		var foot_y: float = wy - 2.4
		var found: bool = false
		for off: float in [0.0, -8.0, 8.0, -14.0, 14.0]:
			var cx: float = lx + fwd.x * off
			var cz: float = lz + fwd.z * off
			if cx < 12.0 or cx > TileGen.TILE - 12.0 or cz < 12.0 or cz > TileGen.TILE - 12.0:
				continue
			var ground: Vector2 = _landmark_ground(t_verts, origin, cx, cz, fwd, rt)
			if is_nan(ground.x):
				continue
			var cand := Vector3(cx, ground.x, cz)
			if _rect_clear(cand, fwd, rt, 6.8, 6.8, ground.y, ground.x + 13.0, origin):
				placed_c = cand
				foot_y = ground.y
				found = true
				break
		if not found:
			continue

		var v0: int = verts.size()
		var i0: int = idx.size()
		var gv0: int = g_verts.size()
		var gi0: int = g_idx.size()

		_emit_landmark_marker(placed_c, foot_y, fwd, rt, cat, has_name, pal, verts, norms, uvs, cols, idx, g_verts, g_norms, g_uvs, g_cols, g_idx)

		# Enforce triangle cap (< 400 tris) and ironclad road-corridor clearance.
		if (idx.size() - i0) / 3 > MAX_LANDMARK_TRIS:
			verts.resize(v0); norms.resize(v0); uvs.resize(v0); cols.resize(v0); idx.resize(i0)
			g_verts.resize(gv0); g_norms.resize(gv0); g_uvs.resize(gv0); g_cols.resize(gv0); g_idx.resize(gi0)
			continue
		RoadMesher._rollback_if_blocked(v0, i0, gv0, gi0, origin, verts, norms, uvs, cols, idx, g_verts, g_norms, g_uvs, g_cols, g_idx)
		if verts.size() > v0:
			any = true
			used_sites.append(Vector2(placed_c.x, placed_c.z))
	return any


static func _emit_landmark_marker(c: Vector3, foot_y: float, fwd: Vector3, rt: Vector3, cat: String, has_name: bool, pal: Dictionary, verts: PackedVector3Array, norms: PackedVector3Array, uvs: PackedVector2Array, cols: PackedColorArray, idx: PackedInt32Array, g_verts: PackedVector3Array, g_norms: PackedVector3Array, g_uvs: PackedVector2Array, g_cols: PackedColorArray, g_idx: PackedInt32Array) -> void:
	var stone: Color = pal["stone"]
	var wall: Color = pal["wall"]
	var wood: Color = pal["wood"]
	var roof: Color = pal["roof"]
	var accent: Color = pal["accent"]
	var metal: Color = pal["metal"]
	var glow: Color = pal["glow"]
	var glow_q: Color = pal["glow_q"]

	var plinth_h: float = maxf(c.y + 0.45 - foot_y, 1.0)
	var plinth_cy: float = foot_y + plinth_h * 0.5
	var top_y: float = foot_y + plinth_h  # c.y + 0.45

	match cat:
		"wayside_shrine":
			# Stepped stone terrace + Torii gate + dark-wood shrine pavilion + twin stone lanterns (~192 tris)
			RoadMesher._add_box(Vector3(c.x, plinth_cy, c.z), fwd, rt, Vector3(10.5, plinth_h, 10.5), stone, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(c + Vector3(0.0, 0.7, 0.0), fwd, rt, Vector3(8.6, 0.5, 8.6), stone, verts, norms, uvs, cols, idx)
			var g_pos: Vector3 = Vector3(c.x, top_y, c.z) + fwd * 3.2
			for sx: float in [-1.0, 1.0]:
				RoadMesher._add_box(g_pos + rt * (sx * 2.2) + Vector3(0.0, 2.9, 0.0), fwd, rt, Vector3(0.55, 5.8, 0.55), accent, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(g_pos + Vector3(0.0, 5.95, 0.0), fwd, rt, Vector3(6.6, 0.55, 0.75), accent, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(g_pos + Vector3(0.0, 6.32, 0.0), fwd, rt, Vector3(7.0, 0.25, 0.85), roof, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(g_pos + Vector3(0.0, 4.85, 0.0), fwd, rt, Vector3(5.6, 0.36, 0.45), accent, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(g_pos + Vector3(0.0, 5.4, 0.0), fwd, rt, Vector3(0.45, 0.75, 0.45), wood, verts, norms, uvs, cols, idx)
			# Small shrine pavilion behind torii
			var sh: Vector3 = Vector3(c.x, top_y + 0.5, c.z) - fwd * 1.4
			RoadMesher._add_box(sh + Vector3(0.0, 1.4, 0.0), fwd, rt, Vector3(4.2, 2.8, 3.4), wood, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(sh + Vector3(0.0, 3.05, 0.0), fwd, rt, Vector3(5.6, 0.55, 4.6), roof, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(sh + Vector3(0.0, 3.55, 0.0), fwd, rt, Vector3(3.6, 0.5, 2.6), roof, verts, norms, uvs, cols, idx)
			# Twin stone lanterns
			for sx: float in [-1.0, 1.0]:
				var lp: Vector3 = Vector3(c.x, top_y, c.z) + rt * (sx * 3.4) + fwd * 1.2
				RoadMesher._add_box(lp + Vector3(0.0, 0.9, 0.0), fwd, rt, Vector3(0.5, 1.8, 0.5), stone, verts, norms, uvs, cols, idx)
				RoadMesher._add_box(lp + Vector3(0.0, 2.05, 0.0), fwd, rt, Vector3(0.65, 0.55, 0.65), glow, verts, norms, uvs, cols, idx)
		"memorial":
			# Stepped plinth + tapered monument obelisk + flanking walls + accent crown (~132 tris)
			RoadMesher._add_box(Vector3(c.x, plinth_cy, c.z), fwd, rt, Vector3(10.0, plinth_h, 10.0), stone, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(Vector3(c.x, top_y + 0.35, c.z), fwd, rt, Vector3(7.2, 0.7, 7.2), wall, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(Vector3(c.x, top_y + 2.4, c.z), fwd, rt, Vector3(2.6, 3.6, 2.6), wall, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(Vector3(c.x, top_y + 5.7, c.z), fwd, rt, Vector3(1.8, 3.2, 1.8), wood, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(Vector3(c.x, top_y + 8.3, c.z), fwd, rt, Vector3(1.1, 2.2, 1.1), accent, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(Vector3(c.x, top_y + 9.75, c.z), fwd, rt, Vector3(0.55, 0.7, 0.55), glow, verts, norms, uvs, cols, idx)
			for sx: float in [-1.0, 1.0]:
				RoadMesher._add_box(Vector3(c.x, top_y + 1.5, c.z) + rt * (sx * 3.8) - fwd * 1.0, fwd, rt, Vector3(0.85, 2.6, 3.4), stone, verts, norms, uvs, cols, idx)
		"museum", "attraction":
			# Colonnaded landmark pavilion with regional accent frieze + tiered roof + central feature (~204 tris)
			RoadMesher._add_box(Vector3(c.x, plinth_cy, c.z), fwd, rt, Vector3(11.6, plinth_h, 10.4), stone, verts, norms, uvs, cols, idx)
			for sx: float in [-1.0, 1.0]:
				for sz: float in [-1.0, 1.0]:
					RoadMesher._add_box(Vector3(c.x, top_y + 2.8, c.z) + rt * (sx * 4.2) + fwd * (sz * 3.4), fwd, rt, Vector3(0.7, 5.6, 0.7), wall, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(Vector3(c.x, top_y + 5.9, c.z), fwd, rt, Vector3(10.6, 0.75, 8.8), accent, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(Vector3(c.x, top_y + 6.6, c.z), fwd, rt, Vector3(11.4, 0.65, 9.6), roof, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(Vector3(c.x, top_y + 7.45, c.z), fwd, rt, Vector3(7.4, 1.05, 6.2), roof, verts, norms, uvs, cols, idx)
			# Central sculptural core & lighting
			RoadMesher._add_box(Vector3(c.x, top_y + 2.2, c.z), fwd, rt, Vector3(3.4, 4.4, 2.8), wood, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(Vector3(c.x, top_y + 2.6, c.z) + fwd * 1.45, fwd, rt, Vector3(1.8, 2.4, 0.2), glow, verts, norms, uvs, cols, idx)
			for sx: float in [-1.0, 1.0]:
				RoadMesher._add_box(Vector3(c.x, top_y + 5.3, c.z) + rt * (sx * 2.5) + fwd * 3.6, fwd, rt, Vector3(0.9, 0.35, 0.35), glow, verts, norms, uvs, cols, idx)
		"hotel":
			# Grand entrance gateway canopy + tall landmark beacon pylon (~168 tris)
			RoadMesher._add_box(Vector3(c.x, plinth_cy, c.z), fwd, rt, Vector3(12.0, plinth_h, 9.6), stone, verts, norms, uvs, cols, idx)
			for sx: float in [-1.0, 1.0]:
				for sz: float in [-1.0, 1.0]:
					RoadMesher._add_box(Vector3(c.x, top_y + 2.5, c.z) + rt * (sx * 3.8 - 1.2) + fwd * (sz * 2.8), fwd, rt, Vector3(0.65, 5.0, 0.65), wall, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(Vector3(c.x, top_y + 5.3, c.z) - rt * 1.2, fwd, rt, Vector3(9.4, 0.7, 7.6), roof, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(Vector3(c.x, top_y + 5.75, c.z) - rt * 1.2, fwd, rt, Vector3(9.6, 0.35, 7.8), accent, verts, norms, uvs, cols, idx)
			# Signature landmark tower pylon on the right
			var py: Vector3 = Vector3(c.x, top_y, c.z) + rt * 4.4
			RoadMesher._add_box(py + Vector3(0.0, 4.5, 0.0), fwd, rt, Vector3(2.0, 9.0, 2.0), wall, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(py + Vector3(0.0, 9.3, 0.0), fwd, rt, Vector3(2.3, 0.8, 2.3), accent, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(py + Vector3(0.0, 10.2, 0.0), fwd, rt, Vector3(1.5, 1.0, 1.5), glow, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(py + Vector3(0.0, 10.95, 0.0), fwd, rt, Vector3(1.9, 0.45, 1.9), roof, verts, norms, uvs, cols, idx)
		"pier":
			# Quay deck + twin waterfront beacon pylons + shaded pergola (~180 tris)
			RoadMesher._add_box(Vector3(c.x, plinth_cy, c.z), fwd, rt, Vector3(12.2, plinth_h, 10.0), stone, verts, norms, uvs, cols, idx)
			for sx: float in [-1.0, 1.0]:
				var bp: Vector3 = Vector3(c.x, top_y, c.z) + rt * (sx * 4.4) + fwd * 2.8
				RoadMesher._add_box(bp + Vector3(0.0, 3.6, 0.0), fwd, rt, Vector3(1.4, 7.2, 1.4), wall, verts, norms, uvs, cols, idx)
				RoadMesher._add_box(bp + Vector3(0.0, 6.6, 0.0), fwd, rt, Vector3(1.6, 0.7, 1.6), accent, verts, norms, uvs, cols, idx)
				RoadMesher._add_box(bp + Vector3(0.0, 7.65, 0.0), fwd, rt, Vector3(1.0, 0.9, 1.0), glow, verts, norms, uvs, cols, idx)
			# Shaded pergola behind
			var pg: Vector3 = Vector3(c.x, top_y, c.z) - fwd * 1.6
			for sx: float in [-1.0, 1.0]:
				for sz: float in [-1.0, 1.0]:
					RoadMesher._add_box(pg + rt * (sx * 3.0) + fwd * (sz * 1.8) + Vector3(0.0, 2.0, 0.0), fwd, rt, Vector3(0.4, 4.0, 0.4), wood, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(pg + Vector3(0.0, 4.2, 0.0), fwd, rt, Vector3(7.4, 0.45, 4.8), accent, verts, norms, uvs, cols, idx)
		_:
			# Bridge / fountain ("yes") / general landmark: viewing plaza + ornamental arch + central monument (~132 tris)
			RoadMesher._add_box(Vector3(c.x, plinth_cy, c.z), fwd, rt, Vector3(10.6, plinth_h, 9.6), stone, verts, norms, uvs, cols, idx)
			for sx: float in [-1.0, 1.0]:
				RoadMesher._add_box(Vector3(c.x, top_y + 3.0, c.z) + rt * (sx * 3.2), fwd, rt, Vector3(1.1, 6.0, 1.2), wall, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(Vector3(c.x, top_y + 6.3, c.z), fwd, rt, Vector3(8.2, 0.85, 1.6), roof, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(Vector3(c.x, top_y + 5.7, c.z), fwd, rt, Vector3(6.2, 0.45, 1.3), accent, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(Vector3(c.x, top_y + 1.0, c.z), fwd, rt, Vector3(3.0, 2.0, 3.0), wall, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(Vector3(c.x, top_y + 2.5, c.z), fwd, rt, Vector3(1.2, 1.0, 1.2), accent, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(Vector3(c.x, top_y + 3.4, c.z), fwd, rt, Vector3(0.75, 0.8, 0.75), glow, verts, norms, uvs, cols, idx)

	# Small merged signboard plaque when landmark has a name (no Label3D / 0 extra draw calls)
	if has_name:
		var sp: Vector3 = Vector3(c.x, top_y, c.z) + fwd * 4.4 + rt * 2.2
		RoadMesher._add_box(sp + Vector3(0.0, 1.1, 0.0), fwd, rt, Vector3(0.24, 2.2, 0.24), metal, verts, norms, uvs, cols, idx)
		RoadMesher._add_box(sp + Vector3(0.0, 2.2, 0.0), fwd, rt, Vector3(2.4, 1.1, 0.26), accent, verts, norms, uvs, cols, idx)
		RoadMesher._add_box(sp + Vector3(0.0, 2.2, 0.0) + fwd * 0.14, fwd, rt, Vector3(2.1, 0.82, 0.06), wall, verts, norms, uvs, cols, idx)

	RoadMesher._add_glow_quad(Vector3(c.x, top_y + 0.15, c.z) + fwd * 2.0, fwd, rt, 6.5, glow_q, g_verts, g_norms, g_uvs, g_cols, g_idx)


static func _build_rural_clusters(tx: int, tz: int, origin: Vector3, t_verts: PackedVector3Array, used_sites: Array[Vector2], verts: PackedVector3Array, norms: PackedVector3Array, uvs: PackedVector2Array, cols: PackedColorArray, idx: PackedInt32Array, g_verts: PackedVector3Array, g_norms: PackedVector3Array, g_uvs: PackedVector2Array, g_cols: PackedColorArray, g_idx: PackedInt32Array) -> bool:
	var reg: String = _tile_region(tx, tz)
	if reg != "tokyo_hakone" and reg != "monaco_alps" and reg != "dubai_jais":
		return false

	# Exclude dense urban tiles (Ginza/Tokyo downtown, Monaco Harbour, Dubai downtown).
	var osm_bldgs: Array = OsmWorld.buildings_in_tile(tx, tz)
	if osm_bldgs.size() >= RURAL_MAX_BLDGS:
		return false
	for sy: int in 2:
		for sx: int in 2:
			var wt: PackedFloat32Array = TerrainFn.biome_weights(origin.x + 256.0 + 512.0 * sx, origin.z + 256.0 + 512.0 * sy)
			if wt[TerrainFn.CITY] >= 0.25:
				return false

	var runs: Array = RoadGraph.runs_in_tile(tx, tz)
	if runs.is_empty():
		return false

	# Gather surface road candidates inside the tile.
	var cands: Array[Vector2i] = []
	for r: Vector3i in runs:
		var e: int = r.x
		if RoadGraph.e_kind[e] != RoadGraph.KIND_ROAD:
			continue
		var pts: PackedVector3Array = RoadGraph.e_pts[e]
		var step_i: int = maxi(r.y, 2)
		var end_i: int = mini(r.z, pts.size() - 3)
		var i: int = step_i
		while i <= end_i:
			var p: Vector3 = pts[i]
			var lx: float = p.x - origin.x
			var lz: float = p.z - origin.z
			if lx >= 56.0 and lx <= TileGen.TILE - 56.0 and lz >= 56.0 and lz <= TileGen.TILE - 56.0:
				cands.append(Vector2i(e, i))
			i += 6
	if cands.is_empty():
		return false

	var rng := RandomNumberGenerator.new()
	rng.seed = int((tx * 73856093) ^ (tz * 19349663) ^ 0x5A17)
	# Deterministic Fisher-Yates shuffle.
	for k: int in range(cands.size() - 1, 0, -1):
		var j: int = rng.randi_range(0, k)
		var tmp: Vector2i = cands[k]
		cands[k] = cands[j]
		cands[j] = tmp

	# Precompute tile-local OSM building centroids for fast overlap rejection.
	var bldg_pts := PackedVector2Array()
	for b: Array in osm_bldgs:
		var f: Array = b[2]
		var np: int = f.size() / 2
		if np < 3:
			continue
		var bx: float = 0.0
		var bz: float = 0.0
		for k: int in np:
			bx += float(f[k * 2])
			bz += float(f[k * 2 + 1])
		bldg_pts.append(Vector2(bx / np - origin.x, bz / np - origin.z))

	var pal: Dictionary = _palette(reg)
	var target: int = MAX_CLUSTERS_TILE if cands.size() >= 10 else 1
	var clusters_built: int = 0
	var rural_tris: int = 0
	var cluster_centers: Array[Vector2] = []
	var any: bool = false

	var max_tries: int = mini(cands.size(), 28)
	for ci: int in max_tries:
		if clusters_built >= target or rural_tris >= MAX_RURAL_TRIS - 220:
			break
		var cand: Vector2i = cands[ci]
		var e: int = cand.x
		var si: int = cand.y
		var p_w: Vector3 = RoadGraph.e_pts[e][si]
		var p_l: Vector3 = p_w - origin
		var fwd: Vector3 = RoadGraph.tangent(e, si)
		fwd.y = 0.0
		if fwd.length_squared() < 1e-4:
			continue
		fwd = fwd.normalized()
		var rt: Vector3 = fwd.cross(Vector3.UP).normalized()
		var base_off: float = RoadMesher.clear_hw(e)

		var first_side: float = 1.0 if rng.randf() < 0.5 else -1.0
		var sides: PackedFloat32Array = PackedFloat32Array([first_side, -first_side])
		var placed_here: bool = false

		for side: float in sides:
			if placed_here:
				break
			for extra_d: float in [15.0, 22.0, 30.0]:
				var dist: float = base_off + extra_d
				var cc := Vector3(p_l.x + rt.x * (side * dist), p_l.y, p_l.z + rt.z * (side * dist))
				if cc.x < 44.0 or cc.x > TileGen.TILE - 44.0 or cc.z < 44.0 or cc.z > TileGen.TILE - 44.0:
					continue
				if not _far_enough(Vector2(cc.x, cc.z), cluster_centers, 200.0):
					continue
				if not _far_enough(Vector2(cc.x, cc.z), used_sites, 42.0):
					continue
				var w: PackedFloat32Array = TerrainFn.biome_weights(cc.x + origin.x, cc.z + origin.z)
				if w[TerrainFn.CITY] >= 0.15:
					continue
				if reg == "dubai_jais" and w[TerrainFn.DESERT] <= 0.20 and w[TerrainFn.MOUNTAIN] <= 0.15 and w[TerrainFn.COUNTRY] <= 0.20:
					continue
				if not _dry_area(origin, cc.x, cc.z, 14.0):
					continue
				var gy: float = _terrain_y(t_verts, cc.x, cc.z)
				if is_nan(gy) or absf(gy - p_l.y) > 14.0:
					continue

				# Buildings face the road: b_fwd points toward the road, b_rt runs along the road.
				var b_fwd: Vector3 = (-rt * side).normalized()
				var b_rt: Vector3 = b_fwd.cross(Vector3.UP).normalized()
				var n_want: int = 3 if rng.randf() < 0.55 else 2
				var offsets: Array[Vector2] = [Vector2(0.0, 0.0), Vector2(-13.5, 2.5), Vector2(13.5, 3.5)]
				var built_in_cluster: int = 0
				var c_v0: int = verts.size()
				var c_i0: int = idx.size()
				var c_gv0: int = g_verts.size()
				var c_gi0: int = g_idx.size()

				for bi: int in n_want:
					if rural_tris + (idx.size() - c_i0) / 3 > MAX_RURAL_TRIS - 190:
						break
					var of2: Vector2 = offsets[bi]
					var jit_a: float = rng.randf_range(-2.0, 2.0)
					var jit_b: float = rng.randf_range(-1.2, 2.2)
					var bc_x: float = cc.x + b_rt.x * (of2.x + jit_a) - b_fwd.x * (of2.y + jit_b)
					var bc_z: float = cc.z + b_rt.z * (of2.x + jit_a) - b_fwd.z * (of2.y + jit_b)
					if bc_x < 18.0 or bc_x > TileGen.TILE - 18.0 or bc_z < 18.0 or bc_z > TileGen.TILE - 18.0:
						continue
					if not _far_from_packed(Vector2(bc_x, bc_z), bldg_pts, 22.0):
						continue
					var yaw_j: float = deg_to_rad(rng.randf_range(-7.0, 7.0))
					var bf: Vector3 = b_fwd.rotated(Vector3.UP, yaw_j).normalized()
					var br: Vector3 = bf.cross(Vector3.UP).normalized()
					var bw: float = rng.randf_range(7.8, 10.6) if bi == 0 else rng.randf_range(6.4, 9.2)
					var bd: float = rng.randf_range(6.2, 8.2) if bi == 0 else rng.randf_range(5.4, 7.2)
					var bh: float = rng.randf_range(4.2, 5.8) if bi == 0 else rng.randf_range(3.4, 4.8)

					var span: Vector3 = _ground_span(t_verts, origin, bc_x, bc_z, bf, br, bw * 0.5, bd * 0.5)
					if is_nan(span.x) or (span.z - span.y) > 5.5:
						continue
					if not _dry_area(origin, bc_x, bc_z, maxf(bw, bd) * 0.55):
						continue
					var bc := Vector3(bc_x, span.x, bc_z)
					if not _rect_clear(bc, bf, br, bw * 0.5 + 2.2, bd * 0.5 + 2.2, span.y - 2.6, span.z + bh + 3.2, origin):
						continue

					var bv0: int = verts.size()
					var bi0: int = idx.size()
					var bgv0: int = g_verts.size()
					var bgi0: int = g_idx.size()

					_emit_rural_building(reg, bi, bc, span.y, bf, br, bw, bd, bh, pal, rng, verts, norms, uvs, cols, idx)
					RoadMesher._rollback_if_blocked(bv0, bi0, bgv0, bgi0, origin, verts, norms, uvs, cols, idx, g_verts, g_norms, g_uvs, g_cols, g_idx)
					if verts.size() > bv0:
						built_in_cluster += 1

				if built_in_cluster >= 1:
					# Add 1 small regional roadside accent prop if room remains in budget.
					if rural_tris + (idx.size() - c_i0) / 3 <= MAX_RURAL_TRIS - 72:
						var px: float = cc.x + b_rt.x * 6.8 + b_fwd.x * 5.2
						var pz: float = cc.z + b_rt.z * 6.8 + b_fwd.z * 5.2
						if px >= 16.0 and px <= TileGen.TILE - 16.0 and pz >= 16.0 and pz <= TileGen.TILE - 16.0 and _dry_area(origin, px, pz, 4.0):
							var py: float = _terrain_y(t_verts, px, pz)
							if not is_nan(py) and _rect_clear(Vector3(px, py, pz), b_fwd, b_rt, 3.6, 3.6, py - 1.5, py + 5.5, origin):
								var pv0: int = verts.size()
								var pi0: int = idx.size()
								var pgv0: int = g_verts.size()
								var pgi0: int = g_idx.size()
								_emit_village_prop(reg, Vector3(px, py, pz), b_fwd, b_rt, pal, verts, norms, uvs, cols, idx)
								RoadMesher._rollback_if_blocked(pv0, pi0, pgv0, pgi0, origin, verts, norms, uvs, cols, idx, g_verts, g_norms, g_uvs, g_cols, g_idx)

					# Warm evening glow quad in the hamlet yard.
					var glow_y: float = _terrain_y(t_verts, cc.x, cc.z)
					if not is_nan(glow_y):
						RoadMesher._add_glow_quad(Vector3(cc.x, glow_y + 0.35, cc.z) + b_fwd * 4.0, b_fwd, b_rt, 6.0, pal["glow_q"], g_verts, g_norms, g_uvs, g_cols, g_idx)

					rural_tris += (idx.size() - c_i0) / 3
					cluster_centers.append(Vector2(cc.x, cc.z))
					clusters_built += 1
					any = true
					placed_here = true
					break
				else:
					verts.resize(c_v0); norms.resize(c_v0); uvs.resize(c_v0); cols.resize(c_v0); idx.resize(c_i0)
					g_verts.resize(c_gv0); g_norms.resize(c_gv0); g_uvs.resize(c_gv0); g_cols.resize(c_gv0); g_idx.resize(c_gi0)

	return any


static func _emit_rural_building(reg: String, bi: int, c: Vector3, min_y: float, fwd: Vector3, rt: Vector3, w: float, d: float, h: float, pal: Dictionary, rng: RandomNumberGenerator, verts: PackedVector3Array, norms: PackedVector3Array, uvs: PackedVector2Array, cols: PackedColorArray, idx: PackedInt32Array) -> void:
	var stone: Color = pal["stone"]
	var wall: Color = pal["wall"] if (bi % 2 == 0 or not pal.has("wall2")) else pal["wall2"]
	var wood: Color = pal["wood"]
	var roof: Color = pal["roof"]
	var accent: Color = pal["accent"]
	var glow: Color = pal["glow"]

	var foot_y: float = min_y - 2.6
	var floor_y: float = c.y + 0.35
	var base_h: float = maxf(floor_y - foot_y, 0.8)

	match reg:
		"monaco_alps":
			# Alpine chalet: stone basement plinth + cream/ochre stucco + timber balcony + dark pitched roof + chimney (~132 tris)
			RoadMesher._add_box(Vector3(c.x, foot_y + base_h * 0.5, c.z), fwd, rt, Vector3(w + 0.4, base_h, d + 0.4), stone, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(Vector3(c.x, floor_y + h * 0.5, c.z), fwd, rt, Vector3(w, h, d), wall, verts, norms, uvs, cols, idx)
			# Timber upper trim & front balcony ledge
			RoadMesher._add_box(Vector3(c.x, floor_y + h * 0.62, c.z) + fwd * (d * 0.5 + 0.25), fwd, rt, Vector3(w * 0.72, 0.75, 0.75), wood, verts, norms, uvs, cols, idx)
			# Pitched overhanging dark slate gable roof (24 tris)
			var ridge_h: float = rng.randf_range(2.0, 2.9)
			_add_pitched_roof(Vector3(c.x, floor_y + h, c.z), fwd, rt, w, d, ridge_h, 0.9, 0.8, roof, wall, wood, verts, norms, uvs, cols, idx)
			# Stone chimney
			RoadMesher._add_box(Vector3(c.x, floor_y + h + ridge_h * 0.65, c.z) + rt * (w * 0.24) - fwd * (d * 0.16), fwd, rt, Vector3(0.85, ridge_h + 1.1, 0.85), stone, verts, norms, uvs, cols, idx)
			# Front door + warm chalet windows
			RoadMesher._add_box(Vector3(c.x, floor_y + 1.1, c.z) + fwd * (d * 0.5 + 0.05), fwd, rt, Vector3(1.15, 2.2, 0.14), wood, verts, norms, uvs, cols, idx)
			for sx: float in [-1.0, 1.0]:
				RoadMesher._add_box(Vector3(c.x, floor_y + h * 0.52, c.z) + rt * (sx * w * 0.28) + fwd * (d * 0.5 + 0.05), fwd, rt, Vector3(1.2, 1.15, 0.12), glow, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(Vector3(c.x, floor_y + h * 0.52, c.z) + rt * (w * 0.5 + 0.05), fwd, rt, Vector3(0.12, 1.1, 1.3), glow, verts, norms, uvs, cols, idx)

		"tokyo_hakone":
			# Traditional low wooden house / Hakone teahouse: stone base + dark cedar wainscot + plaster + red accent + dark tile roof (~144 tris)
			RoadMesher._add_box(Vector3(c.x, foot_y + base_h * 0.5, c.z), fwd, rt, Vector3(w + 0.4, base_h, d + 0.4), stone, verts, norms, uvs, cols, idx)
			var low_h: float = h * 0.46
			var hi_h: float = h - low_h
			RoadMesher._add_box(Vector3(c.x, floor_y + low_h * 0.5, c.z), fwd, rt, Vector3(w, low_h, d), wood, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(Vector3(c.x, floor_y + low_h + hi_h * 0.5, c.z), fwd, rt, Vector3(w - 0.12, hi_h, d - 0.12), wall, verts, norms, uvs, cols, idx)
			# Front engawa eave & red accent noren/beam
			RoadMesher._add_box(Vector3(c.x, floor_y + low_h + 0.35, c.z) + fwd * (d * 0.5 + 0.55), fwd, rt, Vector3(w + 0.5, 0.3, 1.2), roof, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(Vector3(c.x, floor_y + low_h - 0.15, c.z) + fwd * (d * 0.5 + 0.45), fwd, rt, Vector3(2.2, 0.85, 0.14), accent, verts, norms, uvs, cols, idx)
			# Pitched overhanging dark charcoal kawara roof (24 tris)
			var ridge_h: float = rng.randf_range(1.7, 2.4)
			_add_pitched_roof(Vector3(c.x, floor_y + h, c.z), fwd, rt, w, d, ridge_h, 1.05, 0.9, roof, wood, wood, verts, norms, uvs, cols, idx)
			# Warm shoji panels
			for sx: float in [-1.0, 1.0]:
				RoadMesher._add_box(Vector3(c.x, floor_y + h * 0.36, c.z) + rt * (sx * w * 0.28) + fwd * (d * 0.5 + 0.05), fwd, rt, Vector3(1.5, 1.45, 0.12), glow, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(Vector3(c.x, floor_y + h * 0.45, c.z) - rt * (w * 0.5 + 0.05), fwd, rt, Vector3(0.12, 1.25, 1.6), glow, verts, norms, uvs, cols, idx)

		_:
			# Dubai/Jais desert oasis house & stall: sandstone plinth + warm sand stucco + roof parapet + teal awning or barjeel wind-tower (~120 tris)
			RoadMesher._add_box(Vector3(c.x, foot_y + base_h * 0.5, c.z), fwd, rt, Vector3(w + 0.5, base_h, d + 0.5), stone, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(Vector3(c.x, floor_y + h * 0.5, c.z), fwd, rt, Vector3(w, h, d), wall, verts, norms, uvs, cols, idx)
			# Roof parapet rim
			RoadMesher._add_box(Vector3(c.x, floor_y + h + 0.35, c.z), fwd, rt, Vector3(w + 0.25, 0.7, d + 0.25), roof, verts, norms, uvs, cols, idx)
			if bi == 0:
				# Traditional barjeel wind-tower with teal trim band
				RoadMesher._add_box(Vector3(c.x, floor_y + h + 1.9, c.z) - rt * (w * 0.2), fwd, rt, Vector3(2.4, 2.6, 2.4), wall, verts, norms, uvs, cols, idx)
				RoadMesher._add_box(Vector3(c.x, floor_y + h + 3.05, c.z) - rt * (w * 0.2), fwd, rt, Vector3(2.7, 0.45, 2.7), accent, verts, norms, uvs, cols, idx)
			# Front teal shade awning on twin timber posts
			RoadMesher._add_box(Vector3(c.x, floor_y + 2.85, c.z) + fwd * (d * 0.5 + 1.15), fwd, rt, Vector3(w * 0.82, 0.24, 2.3), accent, verts, norms, uvs, cols, idx)
			for sx: float in [-1.0, 1.0]:
				RoadMesher._add_box(Vector3(c.x, floor_y + 1.4, c.z) + rt * (sx * w * 0.35) + fwd * (d * 0.5 + 2.1), fwd, rt, Vector3(0.24, 2.8, 0.24), wood, verts, norms, uvs, cols, idx)
			# Dark doorway + warm oasis lantern windows
			RoadMesher._add_box(Vector3(c.x, floor_y + 1.2, c.z) + fwd * (d * 0.5 + 0.05), fwd, rt, Vector3(1.3, 2.3, 0.14), wood, verts, norms, uvs, cols, idx)
			for sx: float in [-1.0, 1.0]:
				RoadMesher._add_box(Vector3(c.x, floor_y + h * 0.58, c.z) + rt * (sx * w * 0.28) + fwd * (d * 0.5 + 0.05), fwd, rt, Vector3(0.95, 1.2, 0.12), glow, verts, norms, uvs, cols, idx)


static func _emit_village_prop(reg: String, c: Vector3, fwd: Vector3, rt: Vector3, pal: Dictionary, verts: PackedVector3Array, norms: PackedVector3Array, uvs: PackedVector2Array, cols: PackedColorArray, idx: PackedInt32Array) -> void:
	var stone: Color = pal["stone"]
	var wall: Color = pal["wall"]
	var wood: Color = pal["wood"]
	var roof: Color = pal["roof"]
	var accent: Color = pal["accent"]
	var glow: Color = pal["glow"]
	match reg:
		"tokyo_hakone":
			# Small roadside red torii & lantern post (60 tris)
			for sx: float in [-1.0, 1.0]:
				RoadMesher._add_box(c + rt * (sx * 1.45) + Vector3(0.0, 1.7, 0.0), fwd, rt, Vector3(0.32, 4.2, 0.32), accent, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(c + Vector3(0.0, 3.85, 0.0), fwd, rt, Vector3(4.2, 0.38, 0.5), accent, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(c + Vector3(0.0, 3.15, 0.0), fwd, rt, Vector3(3.5, 0.24, 0.3), accent, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(c + rt * 2.5 + Vector3(0.0, 1.1, 0.0), fwd, rt, Vector3(0.45, 2.2, 0.45), glow, verts, norms, uvs, cols, idx)
		"monaco_alps":
			# Alpine stone fountain / roadside dry-stone wall & shelter (60 tris)
			RoadMesher._add_box(c + Vector3(0.0, 0.2, 0.0), fwd, rt, Vector3(5.2, 1.8, 0.7), stone, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(c - fwd * 1.6 + Vector3(0.0, 0.4, 0.0), fwd, rt, Vector3(2.4, 1.4, 2.4), stone, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(c - fwd * 1.6 + Vector3(0.0, 1.7, 0.0), fwd, rt, Vector3(0.6, 1.6, 0.6), wall, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(c - fwd * 1.6 + Vector3(0.0, 2.75, 0.0), fwd, rt, Vector3(2.8, 0.35, 2.8), roof, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(c - fwd * 1.6 + Vector3(0.0, 2.3, 0.0), fwd, rt, Vector3(0.45, 0.45, 0.45), glow, verts, norms, uvs, cols, idx)
		_:
			# Desert oasis roadside tea stall / teal canopy pergola (72 tris)
			RoadMesher._add_box(c + Vector3(0.0, 0.0, 0.0), fwd, rt, Vector3(4.6, 1.2, 3.4), stone, verts, norms, uvs, cols, idx)
			for sx: float in [-1.0, 1.0]:
				for sz: float in [-1.0, 1.0]:
					RoadMesher._add_box(c + rt * (sx * 1.9) + fwd * (sz * 1.3) + Vector3(0.0, 1.6, 0.0), fwd, rt, Vector3(0.22, 2.8, 0.22), wood, verts, norms, uvs, cols, idx)
			RoadMesher._add_box(c + Vector3(0.0, 3.1, 0.0), fwd, rt, Vector3(4.8, 0.26, 3.6), accent, verts, norms, uvs, cols, idx)


## Pitched overhanging gable roof (ridge runs along rt, slopes face +fwd and -fwd): 6 quads + ridge beam = 24 tris.
static func _add_pitched_roof(base_c: Vector3, fwd: Vector3, rt: Vector3, w: float, d: float, ridge_h: float, over_x: float, over_z: float, roof_col: Color, gable_col: Color, ridge_col: Color, verts: PackedVector3Array, norms: PackedVector3Array, uvs: PackedVector2Array, cols: PackedColorArray, idx: PackedInt32Array) -> void:
	var hx: float = w * 0.5 + over_x
	var hz: float = d * 0.5 + over_z
	var rhz: float = 0.14  # narrow ridge width keeps gable quads cleanly non-degenerate
	var eave_y: float = -0.25
	var lf_e: Vector3 = base_c - rt * hx + fwd * hz + Vector3(0.0, eave_y, 0.0)
	var rf_e: Vector3 = base_c + rt * hx + fwd * hz + Vector3(0.0, eave_y, 0.0)
	var lb_e: Vector3 = base_c - rt * hx - fwd * hz + Vector3(0.0, eave_y, 0.0)
	var rb_e: Vector3 = base_c + rt * hx - fwd * hz + Vector3(0.0, eave_y, 0.0)
	var l_rf: Vector3 = base_c - rt * hx + fwd * rhz + Vector3(0.0, ridge_h, 0.0)
	var r_rf: Vector3 = base_c + rt * hx + fwd * rhz + Vector3(0.0, ridge_h, 0.0)
	var l_rb: Vector3 = base_c - rt * hx - fwd * rhz + Vector3(0.0, ridge_h, 0.0)
	var r_rb: Vector3 = base_c + rt * hx - fwd * rhz + Vector3(0.0, ridge_h, 0.0)

	var nf: Vector3 = (fwd * ridge_h + Vector3.UP * hz).normalized()
	var nb: Vector3 = (-fwd * ridge_h + Vector3.UP * hz).normalized()
	var slope_l: float = Vector2(hz, ridge_h - eave_y).length()
	var rw: float = hx * 2.0

	# Top roof slopes (+fwd and -fwd) + undersides so eaves look solid from below
	_emit_quad(lf_e, l_rf, r_rf, rf_e, nf, Vector2(0.0, 0.0), Vector2(0.0, slope_l), Vector2(rw, slope_l), Vector2(rw, 0.0), roof_col, verts, norms, uvs, cols, idx)
	_emit_quad(rb_e, r_rb, l_rb, lb_e, nb, Vector2(0.0, 0.0), Vector2(0.0, slope_l), Vector2(rw, slope_l), Vector2(rw, 0.0), roof_col, verts, norms, uvs, cols, idx)
	_emit_quad(rf_e, r_rf, l_rf, lf_e, -nf, Vector2(0.0, 0.0), Vector2(0.0, slope_l), Vector2(rw, slope_l), Vector2(rw, 0.0), ridge_col, verts, norms, uvs, cols, idx)
	_emit_quad(lb_e, l_rb, r_rb, rb_e, -nb, Vector2(0.0, 0.0), Vector2(0.0, slope_l), Vector2(rw, slope_l), Vector2(rw, 0.0), ridge_col, verts, norms, uvs, cols, idx)

	# Gable end walls (flush with building walls at +/- w * 0.5)
	var ghx: float = w * 0.5
	var ghz: float = d * 0.5
	var glf: Vector3 = base_c - rt * ghx + fwd * ghz
	var glb: Vector3 = base_c - rt * ghx - fwd * ghz
	var glrf: Vector3 = base_c - rt * ghx + fwd * rhz + Vector3(0.0, ridge_h, 0.0)
	var glrb: Vector3 = base_c - rt * ghx - fwd * rhz + Vector3(0.0, ridge_h, 0.0)
	var grf: Vector3 = base_c + rt * ghx + fwd * ghz
	var grb: Vector3 = base_c + rt * ghx - fwd * ghz
	var grrf: Vector3 = base_c + rt * ghx + fwd * rhz + Vector3(0.0, ridge_h, 0.0)
	var grrb: Vector3 = base_c + rt * ghx - fwd * rhz + Vector3(0.0, ridge_h, 0.0)
	_emit_quad(glb, glrb, glrf, glf, -rt, Vector2(0.0, 0.0), Vector2(ghz, ridge_h), Vector2(ghz, ridge_h), Vector2(d, 0.0), gable_col, verts, norms, uvs, cols, idx)
	_emit_quad(grf, grrf, grrb, grb, rt, Vector2(0.0, 0.0), Vector2(ghz, ridge_h), Vector2(ghz, ridge_h), Vector2(d, 0.0), gable_col, verts, norms, uvs, cols, idx)

	# Ridge cap beam (12 tris)
	RoadMesher._add_box(base_c + Vector3(0.0, ridge_h + 0.06, 0.0), fwd, rt, Vector3(rw + 0.1, 0.28, 0.36), ridge_col, verts, norms, uvs, cols, idx)


## Emits a single quad with guaranteed clockwise front-face winding relative to outward normal n.
static func _emit_quad(p0: Vector3, p1: Vector3, p2: Vector3, p3: Vector3, n: Vector3, uv0: Vector2, uv1: Vector2, uv2: Vector2, uv3: Vector2, col: Color, verts: PackedVector3Array, norms: PackedVector3Array, uvs: PackedVector2Array, cols: PackedColorArray, idx: PackedInt32Array) -> void:
	if (p1 - p0).cross(p2 - p0).dot(n) > 0.0:
		RoadMesher._quad_uv(p0, p3, p2, p1, n, uv0, uv3, uv2, uv1, col, verts, norms, uvs, cols, idx)
	else:
		RoadMesher._quad_uv(p0, p1, p2, p3, n, uv0, uv1, uv2, uv3, col, verts, norms, uvs, cols, idx)


static func _palette(reg: String) -> Dictionary:
	match reg:
		"tokyo_hakone":
			var wall := Color(0.90, 0.86, 0.78).srgb_to_linear(); wall.a = 0.45
			var wood := Color(0.22, 0.14, 0.09).srgb_to_linear(); wood.a = 0.45
			var roof := Color(0.13, 0.15, 0.19).srgb_to_linear(); roof.a = 0.45
			var accent := Color(0.88, 0.14, 0.10).srgb_to_linear(); accent.a = 0.45
			var stone := Color(0.42, 0.41, 0.38).srgb_to_linear(); stone.a = 0.45
			var metal := Color(0.30, 0.32, 0.35).srgb_to_linear(); metal.a = 0.25
			return {"wall": wall, "wood": wood, "roof": roof, "accent": accent, "stone": stone, "metal": metal, "glow": Color(1.0, 0.84, 0.52, 0.84), "glow_q": Color(1.0, 0.80, 0.48, 0.90)}
		"monaco_alps":
			var wall := Color(0.95, 0.89, 0.77).srgb_to_linear(); wall.a = 0.45
			var wall2 := Color(0.89, 0.75, 0.58).srgb_to_linear(); wall2.a = 0.45
			var wood := Color(0.34, 0.21, 0.13).srgb_to_linear(); wood.a = 0.45
			var roof := Color(0.14, 0.16, 0.20).srgb_to_linear(); roof.a = 0.45
			var accent := Color(0.56, 0.27, 0.19).srgb_to_linear(); accent.a = 0.45
			var stone := Color(0.46, 0.45, 0.42).srgb_to_linear(); stone.a = 0.45
			var metal := Color(0.28, 0.30, 0.34).srgb_to_linear(); metal.a = 0.25
			return {"wall": wall, "wall2": wall2, "wood": wood, "roof": roof, "accent": accent, "stone": stone, "metal": metal, "glow": Color(1.0, 0.86, 0.58, 0.84), "glow_q": Color(1.0, 0.84, 0.55, 0.90)}
		_:
			var wall := Color(0.90, 0.80, 0.62).srgb_to_linear(); wall.a = 0.45
			var wall2 := Color(0.94, 0.88, 0.76).srgb_to_linear(); wall2.a = 0.45
			var wood := Color(0.32, 0.23, 0.15).srgb_to_linear(); wood.a = 0.45
			var roof := Color(0.80, 0.70, 0.53).srgb_to_linear(); roof.a = 0.45
			var accent := Color(0.10, 0.60, 0.64).srgb_to_linear(); accent.a = 0.45
			var stone := Color(0.62, 0.53, 0.40).srgb_to_linear(); stone.a = 0.45
			var metal := Color(0.48, 0.38, 0.24).srgb_to_linear(); metal.a = 0.25
			return {"wall": wall, "wall2": wall2, "wood": wood, "roof": roof, "accent": accent, "stone": stone, "metal": metal, "glow": Color(1.0, 0.88, 0.60, 0.84), "glow_q": Color(1.0, 0.86, 0.56, 0.90)}


static func _tile_region(tx: int, tz: int) -> String:
	var cx: float = tx * TileGen.TILE + TileGen.TILE * 0.5
	var cz: float = tz * TileGen.TILE + TileGen.TILE * 0.5
	for r: Dictionary in OsmWorld.meta.get("regions", []):
		var b: Array = r.get("bounds", [])
		if b.size() >= 4 and cx >= float(b[0]) and cx <= float(b[2]) and cz >= float(b[1]) and cz <= float(b[3]):
			return str(r.get("id", ""))
	return ""


static func _face_road_dir(wx: float, wy: float, wz: float) -> Vector3:
	var np: Dictionary = RoadGraph.nearest_point(Vector3(wx, wy, wz), 250.0)
	if not np.is_empty():
		var rp: Vector3 = np["pos"]
		var d := Vector3(rp.x - wx, 0.0, rp.z - wz)
		if d.length_squared() > 1.0:
			return d.normalized()
	var yaw: float = fposmod(sin(wx * 0.013 + wz * 0.029) * 43758.5453, TAU)
	return Vector3(sin(yaw), 0.0, cos(yaw))


static func _terrain_y(verts: PackedVector3Array, x: float, z: float) -> float:
	var n: int = TileGen.GRID[TileGen.FULL]
	if verts.size() < n * n:
		return NAN
	var cell: float = TileGen.TILE / float(n - 1)
	var fx: float = clampf(x / cell, 0.0, float(n) - 1.001)
	var fz: float = clampf(z / cell, 0.0, float(n) - 1.001)
	var i: int = int(fx)
	var j: int = int(fz)
	fx -= i
	fz -= j
	var ha: float = verts[j * n + i].y
	var hb: float = verts[j * n + i + 1].y
	var hc: float = verts[(j + 1) * n + i].y
	var hd: float = verts[(j + 1) * n + i + 1].y
	if fx + fz <= 1.0:
		return ha + (hb - ha) * fx + (hc - ha) * fz
	return hd + (hc - hd) * (1.0 - fx) + (hb - hd) * (1.0 - fz)


## Returns Vector2(base_y, foot_y) for a landmark (seats waterfront markers on a quay above water).
static func _landmark_ground(t_verts: PackedVector3Array, origin: Vector3, lx: float, lz: float, fwd: Vector3, rt: Vector3) -> Vector2:
	var ty: float = _terrain_y(t_verts, lx, lz)
	if is_nan(ty):
		ty = OsmWorld.height(lx + origin.x, lz + origin.z)
	var wl: float = OsmWorld.water_level_at(lx + origin.x, lz + origin.z)
	if wl > OsmWorld.NONE + 1.0 and ty < wl:
		return Vector2(wl + 0.65, minf(ty, wl - 2.6))
	var min_y: float = ty
	for sx: float in [-1.0, 1.0]:
		for sz: float in [-1.0, 1.0]:
			var px: float = clampf(lx + rt.x * (sx * 5.0) + fwd.x * (sz * 5.0), 1.0, TileGen.TILE - 1.0)
			var pz: float = clampf(lz + rt.z * (sx * 5.0) + fwd.z * (sz * 5.0), 1.0, TileGen.TILE - 1.0)
			var cy: float = _terrain_y(t_verts, px, pz)
			if not is_nan(cy):
				min_y = minf(min_y, cy)
	return Vector2(maxf(ty, min_y + 0.1), min_y - 2.4)


## Returns Vector3(center_y, min_corner_y, max_corner_y) across a rectangular footprint.
static func _ground_span(t_verts: PackedVector3Array, origin: Vector3, lx: float, lz: float, fwd: Vector3, rt: Vector3, hw: float, hd: float) -> Vector3:
	var cy: float = _terrain_y(t_verts, lx, lz)
	if is_nan(cy):
		return Vector3(NAN, NAN, NAN)
	var lo: float = cy
	var hi: float = cy
	for sx: float in [-1.0, 1.0]:
		for sz: float in [-1.0, 1.0]:
			var px: float = lx + rt.x * (sx * hw) + fwd.x * (sz * hd)
			var pz: float = lz + rt.z * (sx * hw) + fwd.z * (sz * hd)
			if px < 1.0 or px > TileGen.TILE - 1.0 or pz < 1.0 or pz > TileGen.TILE - 1.0:
				return Vector3(NAN, NAN, NAN)
			var hy: float = _terrain_y(t_verts, px, pz)
			if is_nan(hy):
				return Vector3(NAN, NAN, NAN)
			lo = minf(lo, hy)
			hi = maxf(hi, hy)
	# Also reject if terrain itself sits underwater anywhere inside the footprint.
	if OsmWorld.water_level_at(lx + origin.x, lz + origin.z) > OsmWorld.NONE + 1.0:
		return Vector3(NAN, NAN, NAN)
	return Vector3(cy, lo, hi)


static func _dry_area(origin: Vector3, lx: float, lz: float, rad: float) -> bool:
	var wx: float = lx + origin.x
	var wz: float = lz + origin.z
	if OsmWorld.water_level_at(wx, wz) > OsmWorld.NONE + 1.0:
		return false
	for d: Vector2 in [Vector2(rad, 0.0), Vector2(-rad, 0.0), Vector2(0.0, rad), Vector2(0.0, -rad)]:
		if OsmWorld.water_level_at(wx + d.x, wz + d.y) > OsmWorld.NONE + 1.0:
			return false
	return true


static func _far_enough(p: Vector2, pts: Array[Vector2], min_d: float) -> bool:
	var m2: float = min_d * min_d
	for q: Vector2 in pts:
		if p.distance_squared_to(q) < m2:
			return false
	return true


static func _far_from_packed(p: Vector2, pts: PackedVector2Array, min_d: float) -> bool:
	var m2: float = min_d * min_d
	for q: Vector2 in pts:
		if p.distance_squared_to(q) < m2:
			return false
	return true


static func _rect_clear(c: Vector3, fwd: Vector3, rt: Vector3, hw: float, hd: float, y_lo: float, y_hi: float, origin: Vector3) -> bool:
	for sx: float in [-1.0, 0.0, 1.0]:
		for sz: float in [-1.0, 0.0, 1.0]:
			if not RoadMesher._clear(c + rt * (sx * hw) + fwd * (sz * hd), origin, 1.8, y_lo, y_hi):
				return false
	return true


## The apron (26 x 18 m) and the price totem stay off every road corridor; a station whose site overlaps a road is skipped.
static func _site_clear(c: Vector3, fwd: Vector3, rt: Vector3, origin: Vector3) -> bool:
	for sx: float in [-1.0, -0.5, 0.0, 0.5, 1.0]:
		for sz: float in [-1.0, 0.0, 1.0]:
			if not RoadMesher._clear(c + rt * (sx * 13.0) + fwd * (sz * 9.0), origin, 2.0, c.y - 0.4, c.y + 6.0):
				return false
	return RoadMesher._clear(c + rt * 12.5 + fwd * 7.0, origin, 1.4, c.y, c.y + 9.4)


static func _append(dst: Dictionary, verts: PackedVector3Array, norms: PackedVector3Array, uvs: PackedVector2Array, cols: PackedColorArray, idx: PackedInt32Array) -> void:
	var base: int = (dst["verts"] as PackedVector3Array).size()
	dst["verts"] = (dst["verts"] as PackedVector3Array) + verts
	dst["norms"] = (dst["norms"] as PackedVector3Array) + norms
	dst["uvs"] = (dst["uvs"] as PackedVector2Array) + uvs
	dst["cols"] = (dst["cols"] as PackedColorArray) + cols
	var shifted := PackedInt32Array()
	for k: int in idx:
		shifted.append(k + base)
	dst["idx"] = (dst["idx"] as PackedInt32Array) + shifted
