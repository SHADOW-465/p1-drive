class_name T3dBridge
extends Node
## Terrain3D spike: the baked OsmWorld raster (n=513, 64 m lattice) as a Terrain3D clipmap with real collision.
## Old tile terrain meshes are hidden; tile road/prop/city colliders and the old terrain catch-net collider stay.
## Terrain3D ignores its own transform, so regions sit in floating-origin local space and are re-imported on a shift.

## Clipmap vertex spacing. 4x the 64 m lattice; heights between lattice points are Catmull-Rom, same as OsmWorld.height.
## ponytail: 2049^2 upsample in GDScript (~1-2 s at boot); go to 8 m (4097^2) only if 16 m facets show next to roads.
const SPACING: float = 16.0
const UP: int = 4  # int(OsmWorld.lattice / SPACING)
const CARVE_DEPTH: float = 0.35  ## ground under a road sits this far below its drivable surface
const SLAB_CLEAR: float = 0.15  ## and nowhere under a road's clear corridor or a junction plate does it reach closer than this
const FILL_MAX: float = 8.0  ## ground up to this far below a road is filled up to it (embankment); deeper stays a gap

var terrain: Terrain3D
var _img: Image
var _target: Node3D
var _placed: Vector3  ## Origin.offset the regions are laid out for
var _regions: Array[Terrain3DRegion] = []  ## the imported regions, relabelled in place on a shift


func _init(target: Node3D) -> void:
	name = "T3dBridge"
	_target = target


func _ready() -> void:
	terrain = Terrain3D.new()
	terrain.name = "Terrain3D"
	terrain.vertex_spacing = SPACING
	terrain.region_size = Terrain3D.SIZE_256
	add_child(terrain)
	terrain.material.world_background = Terrain3DMaterial.NONE
	terrain.material.auto_shader_enabled = true
	var desert: bool = OsmWorld.DIR == OsmWorld.MAP_DIRS["cruise"]
	# Desert map: real sand, not tinted grass (it read as flat straw); macro variation breaks the tiling into the
	# lighter and darker drifts of real dunes. Rock stays the slope overlay.
	terrain.assets.set_texture_asset(0, _tex("sand_01", 0.08) if desert else _tex("leafy_grass", 0.1))
	if desert:
		terrain.material.set_shader_param("macro_variation_enabled", true)
		terrain.material.set_shader_param("macro_variation1", Vector3(1.0, 0.95, 0.88))
		terrain.material.set_shader_param("macro_variation2", Vector3(0.86, 0.80, 0.72))
	terrain.assets.set_texture_asset(1, _tex("rock_face_03", 0.05))
	terrain.collision_target = _target
	_img = _cached_ground()
	OsmWorld.ground = _img.get_data().to_float32_array()
	OsmWorld.ground_n = _img.get_width()
	OsmWorld.ground_step = SPACING
	RenderingServer.global_shader_parameter_set("verge_sand", 1.0 if OsmWorld.DIR == OsmWorld.MAP_DIRS["cruise"] else 0.0)  # desert flag for road / building shaders
	_import()
	Origin.shifted.connect(_on_shift)
	get_tree().node_added.connect(_hide_tile_terrain)
	for mi: Node in get_tree().root.find_children("Terrain", "MeshInstance3D", true, false):
		_hide_tile_terrain(mi)


## Ground height at a world position (NaN outside the imported map).
func height(wx: float, wz: float) -> float:
	return terrain.data.get_height(Origin.to_local(Vector3(wx, 0.0, wz)))


func _tex(nm: String, uv: float) -> Terrain3DTextureAsset:
	var base: String = "res://assets/textures/ground/%s/%s_" % [nm, nm]
	var ta := Terrain3DTextureAsset.new()
	ta.set_asset_name(nm)
	ta.albedo_texture = load(base + "diffuse_1k.jpg")
	ta.normal_texture = load(base + "nor_gl_1k.jpg")
	ta.uv_scale = uv
	return ta


func _exit_tree() -> void:
	if Origin.shifted.is_connected(_on_shift):
		Origin.shifted.disconnect(_on_shift)


## A shift by whole regions only relabels them (~ms); anything else re-imports the map (~1.2 s, a visible freeze).
func _on_shift(_d: Vector3) -> void:
	if not is_inside_tree():
		return
	var t0: int = Time.get_ticks_usec()
	var rw: float = float(terrain.region_size) * SPACING
	var moved: Vector3 = Origin.offset - _placed
	var rx: float = moved.x / rw
	var rz: float = moved.z / rw
	if absf(rx - roundf(rx)) > 1e-4 or absf(rz - roundf(rz)) > 1e-4:
		_import()
		return
	var dk := Vector2i(roundi(rx), roundi(rz))
	var regions: Array[Terrain3DRegion] = _regions  # our own list: get_regions_active() also returned stale entries
	for loc: Vector2i in terrain.data.get_region_locations():
		if terrain.data.has_region(loc):
			terrain.data.remove_regionl(loc, false)
	var locs: Array[Vector2i] = []
	for r: Terrain3DRegion in regions:
		r.set_location(r.get_location() - dk)
		r.set_deleted(false)
		terrain.data.add_region(r, false)
		r.set_edited(false)  # only the region map and the height layers below are rebuilt
		locs.append(r.get_location())
	terrain.data.set_region_locations(locs)  # add_region(update = false) leaves this list stale: the next shift's removes failed
	terrain.data.update_maps(Terrain3DRegion.TYPE_MAX, false, false)
	# The height layers too: with only the region map rebuilt, a re-centre that did not come straight back drew the ground
	# from stale height layers (flat streaky sheets, hills gone) while the collider stayed right.
	# ponytail: ~0.3 s per re-centre (every 4 km); keep the layer order stable across a relabel to drop it if it shows.
	terrain.data.update_maps(Terrain3DRegion.TYPE_HEIGHT, true, false)
	_placed = Origin.offset
	print("T3D shift relabel %d regions in %d ms" % [regions.size(), (Time.get_ticks_usec() - t0) / 1000])


func _import() -> void:
	var t0: int = Time.get_ticks_usec()
	_placed = Origin.offset
	for loc: Vector2i in terrain.data.get_region_locations():
		terrain.data.remove_regionl(loc, false)
	var o: float = OsmWorld.origin
	# 4097^2 is 16 regions + 1 vertex: with the world centred on the map's south / west edge that last row fell past
	# region 15 and Terrain3D refused the whole import (no ground, no ground collision at Al Ghail). The map's far 16 m
	# edge strip goes; 4096^2 fits at every centre the car can be at.
	var fit: Image = _img.get_region(Rect2i(0, 0, _img.get_width() - 1, _img.get_height() - 1))
	terrain.data.import_images([fit, null, null], Origin.to_local(Vector3(o, 0.0, o)), 0.0, 1.0)
	_regions.assign(terrain.data.get_regions_active())
	print("T3D import %d ms" % ((Time.get_ticks_usec() - t0) / 1000))


## Upsampled + road-carved ground, cached in user:// under a hash of everything it is made of (terrain raster, the
## processed road arrays, the constants): ~5 s of GDScript at boot becomes a file read. Any data or code change that moves
## a road or the ground changes the hash.
func _cached_ground() -> Image:
	var t0: int = Time.get_ticks_msec()
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_MD5)
	ctx.update(OsmWorld.terrain.to_byte_array())
	ctx.update(var_to_bytes([OsmWorld.n, OsmWorld.origin, SPACING, UP, CARVE_DEPTH, FILL_MAX, SLAB_CLEAR, 5]))
	for e: int in RoadGraph.e_pts.size():
		ctx.update(RoadGraph.e_pts[e].to_byte_array())
		ctx.update(RoadGraph.e_bank[e].to_byte_array())
	ctx.update(RoadGraph.e_width.to_byte_array())
	ctx.update(var_to_bytes([RoadGraph.e_elev, RoadGraph.e_kind]))
	var path: String = "user://t3d_ground_%s.res" % ctx.finish().hex_encode()
	if FileAccess.file_exists(path):
		var img := load(path) as Image
		if img != null:
			print("T3D ground from cache in %d ms" % (Time.get_ticks_msec() - t0))
			return img
	var out: Image = _upsample()
	for old: String in DirAccess.get_files_at("user://"):
		if old.begins_with("t3d_ground_"):
			DirAccess.remove_absolute("user://" + old)
	ResourceSaver.save(out, path)
	print("T3D ground built in %d ms" % (Time.get_ticks_msec() - t0))
	return out


## Separable Catmull-Rom (OsmWorld._cr weights) from the lattice to SPACING. Godot's Image cubic resize is not
## interpolating (off by up to 11 m against OsmWorld.height), which would float or bury the roads.
func _upsample() -> Image:
	var n: int = OsmWorld.n
	var m: int = (n - 1) * UP + 1
	var src: PackedFloat32Array = OsmWorld.terrain
	var w: Array[PackedFloat32Array] = []
	for k: int in UP:
		w.append(OsmWorld._cr(float(k) / UP))
	var rows := PackedFloat32Array()  # n rows x m cols
	rows.resize(n * m)
	for j: int in n:
		var r: int = j * n
		for i: int in m:
			var ix: int = i / UP
			var wk: PackedFloat32Array = w[i % UP]
			rows[j * m + i] = wk[0] * src[r + maxi(ix - 1, 0)] + wk[1] * src[r + ix] + wk[2] * src[r + mini(ix + 1, n - 1)] + wk[3] * src[r + mini(ix + 2, n - 1)]
	var out := PackedFloat32Array()  # m x m
	out.resize(m * m)
	for j: int in m:
		var jz: int = j / UP
		var wk: PackedFloat32Array = w[j % UP]
		var r0: int = maxi(jz - 1, 0) * m
		var r1: int = jz * m
		var r2: int = mini(jz + 1, n - 1) * m
		var r3: int = mini(jz + 2, n - 1) * m
		for i: int in m:
			out[j * m + i] = wk[0] * rows[r0 + i] + wk[1] * rows[r1 + i] + wk[2] * rows[r2 + i] + wk[3] * rows[r3 + i]
	var t0: int = Time.get_ticks_msec()
	_carve_roads(out, m)
	print("T3D carve %d ms" % (Time.get_ticks_msec() - t0))
	return Image.create_from_data(m, m, false, Image.FORMAT_RF, out.to_byte_array())


## The raw raster knows nothing of the roads: it stood above 10 % of the road surface (up to 18 m), so the ground poked
## through lanes and launched the car. Sink every vertex within a road's half-width + one cell to CARVE_DEPTH under the
## (banked) surface, so every triangle under the slab is below it. Bridges and tunnels keep the ground as it is.
func _carve_roads(h: PackedFloat32Array, m: int) -> void:
	_bench_roads(h, m, true)
	_bench_roads(h, m, false)
	_clear_slabs(h, m)


## The nearest-point bench is exact under a planar (graded, banked) road, not on curves, ramps and junction plates where
## a cell spans road at several heights. Check points across every slab (and a disc over every junction) against the
## ground the way any renderer / collider reads a cell (either diagonal, or bilinear) and lower the corners only as far
## as that point needs, weighted by how much each corner counts there (Kaczmarz projection; a few passes converge).
func _clear_slabs(h: PackedFloat32Array, m: int) -> void:
	var pts_xz := PackedVector2Array()
	var tops := PackedFloat32Array()
	for e: int in RoadGraph.e_pts.size():
		if RoadGraph.e_elev[e] != 0 or RoadGraph.e_kind[e] == RoadGraph.KIND_TUNNEL:
			continue
		var pts: PackedVector3Array = RoadGraph.e_pts[e]
		var chw: float = RoadMesher.clear_hw(e)
		var every: int = maxi(1, roundi(3.0 / maxf(RoadGraph.e_step[e], 0.5)))
		for i: int in range(0, pts.size(), every):
			var rt: Vector3 = RoadGraph.tangent(e, i).cross(Vector3.UP).normalized()
			var tb: float = tan(RoadGraph.bank(e, i))
			for lat: float in [-chw, 0.0, chw]:
				pts_xz.append(Vector2(pts[i].x + rt.x * lat, pts[i].z + rt.z * lat))
				tops.append(pts[i].y + lat * tb - SLAB_CLEAR)
	for n: int in RoadGraph.nodes.size():
		if RoadGraph.node_edges[n].is_empty() or RoadGraph.e_elev[RoadGraph.node_edges[n][0]] != 0:
			continue
		var c: Vector3 = RoadGraph.nodes[n]
		var rr: float = RoadGraph.node_radius[n] + 4.0
		var x: float = -rr
		while x <= rr:
			var z: float = -rr
			while z <= rr:
				if x * x + z * z <= rr * rr:
					pts_xz.append(Vector2(c.x + x, c.z + z))
					tops.append(c.y - SLAB_CLEAR)
				z += 3.0
			x += 3.0
	var o: float = OsmWorld.origin
	var inv: float = 1.0 / SPACING
	var w := PackedFloat32Array([0.0, 0.0, 0.0, 0.0])
	for _pass: int in 6:
		var fixed: int = 0
		for p: int in pts_xz.size():
			var gx: float = (pts_xz[p].x - o) * inv
			var gz: float = (pts_xz[p].y - o) * inv
			var k: int = floori(gx)
			var j: int = floori(gz)
			if k < 0 or j < 0 or k >= m - 1 or j >= m - 1:
				continue
			var fx: float = gx - k
			var fz: float = gz - j
			var i00: int = j * m + k
			var ids := PackedInt32Array([i00, i00 + 1, i00 + m, i00 + m + 1])
			for form: int in 3:  # diagonal 00-11, diagonal 10-01, bilinear
				if form == 0:
					if fx >= fz:
						w[0] = 1.0 - fx; w[1] = fx - fz; w[2] = 0.0; w[3] = fz
					else:
						w[0] = 1.0 - fz; w[1] = 0.0; w[2] = fz - fx; w[3] = fx
				elif form == 1:
					if fx + fz <= 1.0:
						w[0] = 1.0 - fx - fz; w[1] = fx; w[2] = fz; w[3] = 0.0
					else:
						w[0] = 0.0; w[1] = 1.0 - fz; w[2] = 1.0 - fx; w[3] = fx + fz - 1.0
				else:
					w[0] = (1.0 - fx) * (1.0 - fz); w[1] = fx * (1.0 - fz); w[2] = (1.0 - fx) * fz; w[3] = fx * fz
				var v: float = w[0] * h[ids[0]] + w[1] * h[ids[1]] + w[2] * h[ids[2]] + w[3] * h[ids[3]] - tops[p]
				if v <= 0.0:
					continue
				var ww: float = w[0] * w[0] + w[1] * w[1] + w[2] * w[2] + w[3] * w[3]
				for q: int in 4:
					h[ids[q]] -= w[q] * (v + 0.01) / ww
				fixed += 1
		print("T3D slab clear pass %d: %d points lowered" % [_pass, fixed])
		if fixed == 0:
			break


## fill: raise ground that lies up to FILL_MAX under a road's bench to it (the short road edge meets ground instead of
## floating over an embankment gap). Then the cut pass lowers everything over the bench: where roads cross the lower
## one wins, so a fill never buries a road.
## Each vertex takes its bench height from the nearest point of each road (per road, the closest polyline segment), not
## from every sample within reach: a sample 24 m down a 6 % grade dragged the ground beside the road 1.5 m under it,
## and a quarter of town street edges stood a metre or more over sunk ground. A plane through vertices on the road's own
## (graded, banked) plane stays under it, so the slab is still clear of the ground.
func _bench_roads(h: PackedFloat32Array, m: int, fill: bool) -> void:
	var o: float = OsmWorld.origin
	var inv: float = 1.0 / SPACING
	var stamp := PackedInt32Array()  # road that last touched each vertex
	stamp.resize(m * m)
	stamp.fill(-1)
	var best := PackedFloat32Array()  # that road's nearest squared distance
	best.resize(m * m)
	var cap := PackedFloat32Array()
	cap.resize(m * m)
	var touched := PackedInt32Array()
	for e: int in RoadGraph.e_pts.size():
		if RoadGraph.e_elev[e] != 0 or RoadGraph.e_kind[e] == RoadGraph.KIND_TUNNEL:
			continue
		var pts: PackedVector3Array = RoadGraph.e_pts[e]
		var hw: float = RoadGraph.e_width[e] * 0.5
		var r: float = hw + SPACING * 1.5  # every corner of a cell the slab touches (cell diagonal 1.41 SPACING)
		var stride: int = maxi(1, floori(8.0 / maxf(RoadGraph.e_step[e], 0.5)))
		touched.clear()
		var i: int = 0
		while i < pts.size() - 1 or pts.size() == 1:
			var j: int = mini(i + stride, pts.size() - 1)
			var a: Vector3 = pts[i]
			var b: Vector3 = pts[j]
			var ab := Vector2(b.x - a.x, b.z - a.z)
			var ab2: float = maxf(ab.length_squared(), 1e-6)
			var rt := Vector2(-ab.y, ab.x).normalized() if ab2 > 1e-4 else Vector2(1.0, 0.0)
			var tb_a: float = tan(RoadGraph.bank(e, i))
			var tb_b: float = tan(RoadGraph.bank(e, j))
			var i0: int = maxi(ceili((minf(a.x, b.x) - r - o) * inv), 0)
			var i1: int = mini(floori((maxf(a.x, b.x) + r - o) * inv), m - 1)
			var j0: int = maxi(ceili((minf(a.z, b.z) - r - o) * inv), 0)
			var j1: int = mini(floori((maxf(a.z, b.z) + r - o) * inv), m - 1)
			for jj: int in range(j0, j1 + 1):
				var vz: float = o + jj * SPACING - a.z
				for k: int in range(i0, i1 + 1):
					var vx: float = o + k * SPACING - a.x
					var t: float = clampf((vx * ab.x + vz * ab.y) / ab2, 0.0, 1.0)
					var dx: float = vx - ab.x * t
					var dz: float = vz - ab.y * t
					var d2: float = dx * dx + dz * dz
					if d2 > r * r:
						continue
					var idx: int = jj * m + k
					if stamp[idx] == e and best[idx] <= d2:
						continue
					if stamp[idx] != e:
						stamp[idx] = e
						touched.append(idx)
					best[idx] = d2
					var lat: float = clampf(dx * rt.x + dz * rt.y, -hw, hw)
					cap[idx] = lerpf(a.y, b.y, t) + lat * lerpf(tb_a, tb_b, t) - CARVE_DEPTH
			if j == pts.size() - 1:
				break
			i = j
		for idx: int in touched:
			if fill:
				if h[idx] < cap[idx] and h[idx] > cap[idx] - FILL_MAX:
					h[idx] = cap[idx]
			elif h[idx] > cap[idx]:
				h[idx] = cap[idx]


## Terrain3D is the ground now; the old tile terrain mesh would z-fight it.
func _hide_tile_terrain(node: Node) -> void:
	if node is MeshInstance3D and node.name == &"Terrain" and node.get_parent() is TileNode:
		(node as MeshInstance3D).visible = false
