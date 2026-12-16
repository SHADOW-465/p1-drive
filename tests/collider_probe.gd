extends Node
## Probe: ray-casts the physics colliders down along a line of the cruise map and prints the surface height profile at
## lateral offsets, flagging steps > STEP m between neighbours. Used to find the bumps that kick a fast car.
## Run: ... res://tests/collider_probe.tscn -- --map=cruise --from=x,z --to=x,z [--lat=0,-4,4]

const STEP: float = 0.08

var main: Node3D
var car: Car
var k: int = 0
var a: Vector2
var b: Vector2


func _ready() -> void:
	var f: PackedStringArray = Settings.arg_value("--from", "2690,9760").split(",")
	var t: PackedStringArray = Settings.arg_value("--to", "2760,9790").split(",")
	a = Vector2(float(f[0]), float(f[1]))
	b = Vector2(float(t[0]), float(t[1]))
	main = (load("res://main.tscn") as PackedScene).instantiate() as Node3D
	add_child(main)
	car = main.get_node("P1") as Car


func _physics_process(_dt: float) -> void:
	k += 1
	if k < 30 or car.freeze and k < 60:
		return
	if Settings.arg_value("--wall_audit", "") != "":
		_audit_tick()
		return
	if k == 60:
		var np: Dictionary = RoadGraph.nearest_point(Vector3(a.x, 0.0, a.y), 800.0)
		var p: Vector3 = RoadGraph.e_pts[int(np["edge"])][int(np["i"])]
		car.freeze = true
		car.teleport(Transform3D(Basis.IDENTITY, Origin.to_local(p) + Vector3(0.0, 1.0, 0.0)))
		return
	var world := main.get_node(^"World") as TileStreamer
	var c: Vector3 = Origin.to_world(car.global_position)
	if not (world.centre == Vector2i(floori(c.x / TileGen.TILE), floori(c.z / TileGen.TILE)) and world.is_ready()):
		return
	if k < 200:
		return
	_scan()
	get_tree().quit()


func _scan() -> void:
	if Settings.has_arg("--t3d"):
		_t3d_audit()
		if Settings.has_arg("--shift"):
			for d: Vector3 in [Vector3(4096.0, 0.0, -8192.0), Vector3(-4096.0, 0.0, 0.0), Vector3(20480.0, 0.0, 12288.0)]:
				Origin.shift_by(d)
				_t3d_audit()
		return
	if Settings.has_arg("--sunk"):
		# Dev: how far the ground beside each ground road (just past its sidewalk / verge) sits under the road edge.
		var br := main.get_node(^"T3dBridge") as T3dBridge
		for ty: int in [RoadGraph.CITY, RoadGraph.HIGHWAY, -1]:
			var hist: PackedInt32Array = [0, 0, 0, 0, 0]
			var cut: int = 0  # sunk because a carve lowered the ground under the raw raster
			var low: int = 0  # sunk because the raw raster itself lies under the road
			var worst: Array = []
			for e: int in RoadGraph.e_pts.size():
				var et: int = RoadGraph.e_type[e]
				if RoadGraph.e_elev[e] != 0 or RoadGraph.e_kind[e] == RoadGraph.KIND_TUNNEL or (et != ty if ty >= 0 else et in [RoadGraph.CITY, RoadGraph.HIGHWAY]):
					continue
				var pts: PackedVector3Array = RoadGraph.e_pts[e]
				var out: float = RoadMesher.half_width(e) + 3.0
				for i: int in range(0, pts.size(), 4):
					var rt: Vector3 = RoadGraph.right(e, i)
					for s: float in [-1.0, 1.0]:
						var q: Vector3 = pts[i] + rt * (s * out)
						var h: float = _t3d_h(br, q.x, q.z)
						if is_nan(h) or RoadMesher.corridor_top(q.x, q.z, -1e9, 1e9, 0.0) > -1e8:
							continue  # another road there
						var d: float = pts[i].y - h
						hist[clampi(int(d), 0, 4)] += 1
						if d > 1.0:
							cut += 1 if OsmWorld.height(q.x, q.z) - h > 0.5 else 0
							low += 1 if pts[i].y - OsmWorld.height(q.x, q.z) > 1.0 else 0
						if d > 1.5 and worst.size() < 3000:
							worst.append([d, q])
			worst.sort_custom(func(x: Array, y: Array) -> bool: return x[0] > y[0])
			print("SUNK type %d drop 0-1 m %d, 1-2 %d, 2-3 %d, 3-4 %d, 4+ %d | of >1 m: carved down %d, raster low %d" % [ty, hist[0], hist[1], hist[2], hist[3], hist[4], cut, low])
			for w_i: int in mini(12, worst.size()):
				print("  %.1f m at %.0f,%.0f" % [worst[w_i][0], worst[w_i][1].x, worst[w_i][1].z])
		return
	var gq: PackedStringArray = Settings.arg_value("--ground", "").split(",", false)
	if gq.size() == 2:
		# Dev: Terrain3D ground (corner reads) vs raw raster on a 5x5 grid +-200 m around x,z.
		var br := main.get_node(^"T3dBridge") as T3dBridge
		for dz: float in [-200.0, -100.0, 0.0, 100.0, 200.0]:
			var line: String = "GROUND z%+.0f:" % dz
			for dx: float in [-200.0, -100.0, 0.0, 100.0, 200.0]:
				var x: float = float(gq[0]) + dx
				var z: float = float(gq[1]) + dz
				line += "  %.1f/%.1f" % [br.height(x, z), OsmWorld.terrain[clampi(roundi((z - OsmWorld.origin) / OsmWorld.lattice), 0, OsmWorld.n - 1) * OsmWorld.n + clampi(roundi((x - OsmWorld.origin) / OsmWorld.lattice), 0, OsmWorld.n - 1)]]
			print(line)
		return
	if Settings.has_arg("--forks"):
		# Dev: ground junctions where two arms leave within 15 deg of each other (shallow Y forks / slip roads).
		var found: int = 0
		for nd: int in RoadGraph.nodes.size():
			var es: PackedInt32Array = RoadGraph.node_edges[nd]
			if es.size() < 3 or found >= 12:
				continue
			var dirs: Array[Vector2] = []
			for e: int in es:
				var pts: PackedVector3Array = RoadGraph.e_pts[e]
				var kk: int = mini(roundi(25.0 / RoadGraph.e_step[e]), pts.size() - 1)
				var q: Vector3 = pts[kk] if RoadGraph.e_a[e] == nd else pts[pts.size() - 1 - kk]
				dirs.append(Vector2(q.x - RoadGraph.nodes[nd].x, q.z - RoadGraph.nodes[nd].z).normalized())
			for x: int in dirs.size():
				for y: int in range(x + 1, dirs.size()):
					if dirs[x].dot(dirs[y]) > cos(deg_to_rad(15.0)) and RoadGraph.e_elev[es[x]] == 0 and RoadGraph.e_elev[es[y]] == 0:
						found += 1
						var c: Vector3 = RoadGraph.nodes[nd]
						var back: Vector2 = -(dirs[x] + dirs[y]).normalized() * 40.0
						print("FORK node %d at %.0f,%.0f types %d/%d widths %.0f/%.0f approach-from %.0f,%.0f" % [nd, c.x, c.z, RoadGraph.e_type[es[x]], RoadGraph.e_type[es[y]], RoadGraph.e_width[es[x]], RoadGraph.e_width[es[y]], c.x + back.x, c.z + back.y])
		return
	if Settings.has_arg("--towns"):
		# Dev: the 2 km cells with the most city-street samples, with one city sample in each to spawn on.
		var cells: Dictionary[Vector2i, int] = {}
		var at: Dictionary[Vector2i, Vector3] = {}
		for e: int in RoadGraph.e_pts.size():
			if RoadGraph.e_type[e] != RoadGraph.CITY:
				continue
			for q: Vector3 in RoadGraph.e_pts[e]:
				var c := Vector2i(floori(q.x / 2000.0), floori(q.z / 2000.0))
				cells[c] = cells.get(c, 0) + 1
				at[c] = q
		var ks: Array = cells.keys()
		ks.sort_custom(func(ca: Vector2i, cb: Vector2i) -> bool: return cells[ca] > cells[cb])
		for c: Vector2i in ks.slice(0, 10):
			print("TOWN %d samples spawn %.0f,%.0f" % [cells[c], at[c].x, at[c].z])
		return
	var nr: PackedStringArray = Settings.arg_value("--near", "").split(",", false)
	if nr.size() == 2:
		var c := Vector2(float(nr[0]), float(nr[1]))
		for e: int in RoadGraph.e_pts.size():
			var line: String = ""
			for i: int in RoadGraph.e_pts[e].size():
				var q: Vector3 = RoadGraph.e_pts[e][i]
				if Vector2(q.x, q.z).distance_to(c) < float(Settings.arg_value("--near_r", "30")):
					line += " %d:(%.1f,%.2f,%.1f cap%.1f s%.0f)" % [i, q.x, q.y, q.z, minf(RoadGraph.slab_cap(e, i), 99.0), RoadGraph.neighbor_side(e, i)]
			if line != "":
				print("NEAR %d type %d kind %d w %.0f elev %d div %s:%s" % [e, RoadGraph.e_type[e], RoadGraph.e_kind[e], RoadGraph.e_width[e], RoadGraph.e_elev[e], str(RoadGraph.divided(e)), line])
	for ns: String in Settings.arg_value("--nodes", "").split(",", false):
		var n_i: int = int(ns)
		var line: String = "NODE %d %s kind %d thru %s mesher_thru %s:" % [n_i, str(RoadGraph.nodes[n_i]), RoadGraph.node_kind[n_i], str(RoadGraph._through_arms(n_i)), str(RoadMesher._through_pair(n_i))]
		for e: int in RoadGraph.node_edges[n_i]:
			line += " e%d out%s cut%.1f" % [e, str(RoadGraph._arm_out(e, n_i)), RoadMesher.endpoint_cut(e, n_i)]
		print(line)
	if Settings.has_arg("--overlap_audit"):
		# A road's paved slab (with its shoulder) reaching over a parallel road's lane at a different height: a wall in
		# that lane. Lists the worst spots per edge pair.
		const CELL: float = 24.0
		var buckets: Dictionary = {}
		for e: int in RoadGraph.e_pts.size():
			if RoadGraph.e_elev[e] != 0:
				continue
			for i: int in RoadGraph.e_pts[e].size():
				var q: Vector3 = RoadGraph.e_pts[e][i]
				var key := Vector2i(floori(q.x / CELL), floori(q.z / CELL))
				if not buckets.has(key):
					buckets[key] = []
				(buckets[key] as Array).append(Vector2i(e, i))
		var worst: Dictionary = {}
		for e: int in RoadGraph.e_pts.size():
			if RoadGraph.e_elev[e] != 0:
				continue
			var pts: PackedVector3Array = RoadGraph.e_pts[e]
			var ph: float = RoadGraph.e_width[e] * 0.5
			for i: int in pts.size():
				var p: Vector3 = pts[i]
				var fwd: Vector3 = RoadGraph.tangent(e, i)
				var rt: Vector3 = fwd.cross(Vector3.UP).normalized()
				var key := Vector2i(floori(p.x / CELL), floori(p.z / CELL))
				for dz: int in range(-1, 2):
					for dx: int in range(-1, 2):
						for it: Vector2i in buckets.get(key + Vector2i(dx, dz), []):
							var o: int = it.x
							if o == e or RoadGraph.e_a[o] == RoadGraph.e_a[e] or RoadGraph.e_a[o] == RoadGraph.e_b[e] or RoadGraph.e_b[o] == RoadGraph.e_a[e] or RoadGraph.e_b[o] == RoadGraph.e_b[e]:
								continue
							var q: Vector3 = RoadGraph.e_pts[o][it.y]
							if absf(fwd.dot(RoadGraph.tangent(o, it.y))) < 0.9:
								continue
							var lat: float = (q - p).dot(rt)
							var d: float = absf(lat)
							var olat: float = (p - q).dot(RoadGraph.tangent(o, it.y).cross(Vector3.UP).normalized())
							var oph: float = RoadGraph.side_hw(o, it.y, signf(olat), RoadGraph.e_width[o] * 0.5)  # its lanes on our side
							var reach: float = RoadGraph.side_hw(e, i, signf(lat), ph + 1.15)  # the slab exactly as _emit_slab builds it
							var lane_in: float = reach - (d - oph + 0.5)  # how far e's slab reaches into o's lanes
							if d < 1.2 or lane_in <= 0.0:
								continue
							var ey: float = p.y + clampf(d - oph, 0.0, reach) * signf(lat) * tan(RoadGraph.bank(e, i))
							var dy: float = ey - q.y
							if dy < 0.25 or dy > 2.5:
								continue
							var pk: String = "%d>%d" % [e, o]
							if not worst.has(pk) or float(worst[pk][0]) < dy:
								worst[pk] = [dy, q, lane_in]
		var keys: Array = worst.keys()
		keys.sort_custom(func(x: String, y: String) -> bool: return float(worst[x][0]) > float(worst[y][0]))
		print("OVERLAP pairs ", keys.size())
		for pk: String in keys.slice(0, 30):
			print("OVERLAP %s wall %.2f m, %.1f m into the lane, at %s" % [pk, worst[pk][0], worst[pk][2], str((worst[pk][1] as Vector3).snapped(Vector3.ONE))])
	if Settings.has_arg("--crossovers"):
		# Short single roads joining two divided carriageways through the median (U-turn gaps).
		var cnt: int = 0
		for e: int in RoadGraph.e_pts.size():
			if RoadGraph.divided(e) or RoadGraph.e_elev[e] != 0 or RoadGraph.edge_length(e) > 150.0:
				continue
			var sides: Array[int] = []
			for n_i: int in [RoadGraph.e_a[e], RoadGraph.e_b[e]]:
				var dv: int = -1
				for o: int in RoadGraph.node_edges[n_i]:
					if o != e and RoadGraph.divided(o):
						dv = o
				sides.append(dv)
			if sides[0] < 0 or sides[1] < 0:
				continue
			var pts: PackedVector3Array = RoadGraph.e_pts[e]
			var mid: Vector3 = pts[pts.size() / 2]
			var near: Dictionary = RoadGraph.nearest_point(mid, 30.0)
			cnt += 1
			print("XOVER e%d type %d len %.0f mid %s sides %s near %s" % [e, RoadGraph.e_type[e], RoadGraph.edge_length(e), str(mid.snapped(Vector3.ONE)), str(sides), str(near.get("edge", -1))])
		print("XOVER count ", cnt)
	for ps: String in Settings.arg_value("--pad", "").split(",", false):
		# --pad=node: the junction pad's fan triangles (world x,y,z), to find a missing or folded wedge.
		var pv := PackedVector3Array()
		var pn := PackedVector3Array()
		var pu := PackedVector2Array()
		var pc := PackedColorArray()
		var pi := PackedInt32Array()
		RoadMesher._pad_fillet(int(ps), Vector3.ZERO, pv, pn, pu, pc, pi)
		for ti: int in range(0, pi.size(), 3):
			print("PADTRI %d: %s %s %s" % [ti / 3, str(pv[pi[ti]].snapped(Vector3.ONE * 0.01)), str(pv[pi[ti + 1]].snapped(Vector3.ONE * 0.01)), str(pv[pi[ti + 2]].snapped(Vector3.ONE * 0.01))])
	for es: String in Settings.arg_value("--edges", "").split(",", false):
		var e: int = int(es)
		var line: String = "EDGE %d kind %d range %s nodes %d,%d:" % [e, RoadGraph.node_kind[RoadGraph.e_a[e]], str(RoadMesher.edge_range(e)), RoadGraph.e_a[e], RoadGraph.e_b[e]]
		for i: int in RoadGraph.e_pts[e].size():
			line += " %d:(%.1f,%.2f,%.1f b%.1f cap%.1f s%.0f)" % [i, RoadGraph.e_pts[e][i].x, RoadGraph.e_pts[e][i].y, RoadGraph.e_pts[e][i].z, rad_to_deg(RoadGraph.bank(e, i)), minf(RoadGraph.slab_cap(e, i), 99.0), RoadGraph.neighbor_side(e, i)]
		print(line)
	var space: PhysicsDirectSpaceState3D = car.get_world_3d().direct_space_state
	var dir: Vector2 = (b - a).normalized()
	var nrm := Vector2(-dir.y, dir.x)
	if Settings.has_arg("--walls"):
		_walls(space, dir, nrm)
		return
	var lats: PackedStringArray = Settings.arg_value("--lat", "0,-3,3,-8,8").split(",")
	var len: float = a.distance_to(b)
	var bad: int = 0
	for ls: String in lats:
		var lat: float = float(ls)
		var prev: float = NAN
		var prev_c: String = ""
		var m: float = 0.0
		while m <= len:
			var p: Vector2 = a + dir * m + nrm * lat
			var from: Vector3 = Origin.to_local(Vector3(p.x, 1500.0, p.y))
			var q := PhysicsRayQueryParameters3D.create(from, from + Vector3(0.0, -1700.0, 0.0), 1)
			var hit: Dictionary = space.intersect_ray(q)
			var y: float = Origin.to_world(hit["position"]).y if not hit.is_empty() else NAN
			var cn: String = "%s/%s" % [(hit["collider"] as Node).get_parent().name, (hit["collider"] as Node).name] if not hit.is_empty() else "-"
			if not is_nan(prev) and not is_nan(y) and absf(y - prev) > STEP + 0.05 * 1.0:
				print("STEP lat %.0f at %.0f m (%.1f, %.1f): %.2f -> %.2f (%.2f) %s -> %s" % [lat, m, p.x, p.y, prev, y, y - prev, prev_c, cn])
				bad += 1
			if Settings.has_arg("--dump"):
				print("H lat %.0f m %.2f (%.1f, %.1f) %.2f %s%s" % [lat, m, p.x, p.y, y, cn, _face(hit) if Settings.has_arg("--tri") else ""])
			prev = y
			prev_c = cn
			m += float(Settings.arg_value("--res", "1.0"))
	print("COLLIDER PROBE done, %d steps > %.2f m per metre" % [bad, STEP + 0.05])


## Horizontal rays across the road 0.4 m over the surface (both ways): vertical sheets a vertical ray cannot see.
func _walls(space: PhysicsDirectSpaceState3D, dir: Vector2, nrm: Vector2) -> void:
	var half: float = float(Settings.arg_value("--half", "12"))
	var len: float = a.distance_to(b)
	var m: float = 0.0
	var hits: int = 0
	while m <= len:
		var c: Vector2 = a + dir * m
		var top: Vector3 = Origin.to_local(Vector3(c.x, 400.0, c.y))
		var down: Dictionary = space.intersect_ray(PhysicsRayQueryParameters3D.create(top, top + Vector3(0.0, -600.0, 0.0), 0xFFFFFFFF))
		if down.is_empty():
			m += 1.0
			continue
		var y: float = (down["position"] as Vector3).y + 0.4
		for sgn: float in [1.0, -1.0]:
			var p0 := Vector3(c.x, 0.0, c.y)
			var p1: Vector2 = c + nrm * sgn * half
			var from: Vector3 = Origin.to_local(p0)
			from.y = y
			var to: Vector3 = Origin.to_local(Vector3(p1.x, 0.0, p1.y))
			to.y = y
			var hit: Dictionary = space.intersect_ray(PhysicsRayQueryParameters3D.create(from, to, 0xFFFFFFFF))
			if not hit.is_empty():
				var hp: Vector3 = Origin.to_world(hit["position"])
				print("WALL at %.1f m side %+.0f lat %.2f (%.1f, %.2f, %.1f) %s/%s" % [m, sgn, Vector2(hp.x, hp.z).distance_to(c), hp.x, hp.y, hp.z, (hit["collider"] as Node).get_parent().name, (hit["collider"] as Node).name])
				hits += 1
				var fi: int = int(hit.get("face_index", -1))
				var co := hit["collider"] as CollisionObject3D
				var sh: Shape3D = co.shape_owner_get_shape(co.shape_find_owner(int(hit["shape"])), 0) if co != null else null
				print("   shape %s idx %d face %d" % [sh.get_class() if sh != null else "?", int(hit["shape"]), fi])
				if sh is ConcavePolygonShape3D:
					var ff: PackedVector3Array = (sh as ConcavePolygonShape3D).get_faces()
					var xi: Transform3D = co.global_transform.affine_inverse()
					var lf: Vector3 = xi * from
					var ld: Vector3 = (xi * to - lf)
					for t3: int in ff.size() / 3:
						var r: Variant = Geometry3D.segment_intersects_triangle(lf, lf + ld, ff[t3 * 3], ff[t3 * 3 + 1], ff[t3 * 3 + 2])
						if r != null:
							var xf2: Transform3D = co.global_transform
							print("   tri %d/%d: %s %s %s" % [t3, ff.size() / 3, str(Origin.to_world(xf2 * ff[t3 * 3]).snapped(Vector3.ONE * 0.01)), str(Origin.to_world(xf2 * ff[t3 * 3 + 1]).snapped(Vector3.ONE * 0.01)), str(Origin.to_world(xf2 * ff[t3 * 3 + 2]).snapped(Vector3.ONE * 0.01))])
				if sh is ConcavePolygonShape3D and fi >= 0:
					var f: PackedVector3Array = (sh as ConcavePolygonShape3D).get_faces()
					var xf: Transform3D = co.global_transform
					print("   face %d: %s %s %s n %s" % [fi, str(Origin.to_world(xf * f[fi * 3]).snapped(Vector3.ONE * 0.01)), str(Origin.to_world(xf * f[fi * 3 + 1]).snapped(Vector3.ONE * 0.01)), str(Origin.to_world(xf * f[fi * 3 + 2]).snapped(Vector3.ONE * 0.01)), str((hit["normal"] as Vector3).snapped(Vector3.ONE * 0.01))])
		m += float(Settings.arg_value("--res", "1.0"))
	print("COLLIDER PROBE walls done, %d hits" % hits)


## Every road sample across the map: does the Terrain3D ground rise above the drivable surface (centre and +-0.8 hw)?
func _t3d_audit() -> void:
	var br := main.get_node_or_null(^"T3dBridge") as T3dBridge
	if br == null:
		print("T3D AUDIT: no T3dBridge")
		return
	var n: int = 0
	var poke: int = 0
	var poke30: int = 0
	var worst: Array = []
	for e: int in RoadGraph.e_pts.size():
		if RoadGraph.e_elev[e] != 0 or RoadGraph.e_kind[e] == RoadGraph.KIND_TUNNEL:
			continue
		var pts: PackedVector3Array = RoadGraph.e_pts[e]
		var hw: float = RoadGraph.e_width[e] * 0.5
		for i: int in range(0, pts.size(), 2):
			var rt: Vector3 = RoadGraph.right(e, i)
			for f: float in [-0.8, 0.0, 0.8]:
				var q: Vector3 = pts[i] + rt * (f * hw)
				var h: float = _t3d_h(br, q.x, q.z)
				if is_nan(h):
					continue
				n += 1
				var d: float = h - q.y
				if d > 0.05:
					poke += 1
					if d > 0.3:
						poke30 += 1
					if worst.size() < 400 or d > float(worst[worst.size() - 1][0]):
						worst.append([d, q, e])
						if worst.size() > 800:
							worst.sort_custom(func(x: Array, y: Array) -> bool: return x[0] > y[0])
							worst.resize(400)
	worst.sort_custom(func(x: Array, y: Array) -> bool: return x[0] > y[0])
	print("T3D AUDIT samples %d poke>5cm %d (%.2f%%) poke>30cm %d" % [n, poke, 100.0 * poke / maxf(n, 1), poke30])
	for w_i: int in mini(15, worst.size()):
		print("  %.2f m at %s edge %d" % [worst[w_i][0], str((worst[w_i][1] as Vector3).snapped(Vector3.ONE * 0.1)), worst[w_i][2]])


## Terrain3D's get_height returns the cell corner's height (no interpolation): read the four corners and take the
## highest of either diagonal's triangle and bilinear, the most any renderer or collider can put there.
func _t3d_h(br: T3dBridge, x: float, z: float) -> float:
	var s: float = T3dBridge.SPACING
	var gx: float = (x - OsmWorld.origin) / s
	var gz: float = (z - OsmWorld.origin) / s
	var x0: float = OsmWorld.origin + floorf(gx) * s
	var z0: float = OsmWorld.origin + floorf(gz) * s
	var fx: float = gx - floorf(gx)
	var fz: float = gz - floorf(gz)
	var h00: float = br.height(x0, z0)
	var h10: float = br.height(x0 + s, z0)
	var h01: float = br.height(x0, z0 + s)
	var h11: float = br.height(x0 + s, z0 + s)
	var t1: float = h00 + (h10 - h00) * fx + (h11 - h10) * fz if fx >= fz else h00 + (h01 - h00) * fz + (h11 - h01) * fx
	var t2: float = h00 + (h10 - h00) * fx + (h01 - h00) * fz if fx + fz <= 1.0 else h11 + (h01 - h11) * (1.0 - fx) + (h10 - h11) * (1.0 - fz)
	return maxf(maxf(t1, t2), lerpf(lerpf(h00, h10, fx), lerpf(h01, h11, fx), fz))


var _aud: Array[Vector2i] = []  # (edge, sample) still to visit
var _aud_wait: int = 0
var _aud_hits: int = 0
var _aud_done: int = 0


## --wall_audit=N: N random ground road samples away from junctions, map-wide. Teleport, wait for the tiles, then cast
## across the carriageway 0.4 m over the surface at 5 points: any hit inside the lanes is a wall in the road.
func _audit_tick() -> void:
	if _aud.is_empty() and _aud_done == 0 and _aud_wait == 0:
		var rng := RandomNumberGenerator.new()
		rng.seed = int(Settings.arg_value("--seed", "7"))
		var want: int = int(Settings.arg_value("--wall_audit", "40"))
		var tries: int = 0
		while _aud.size() < want and tries < want * 200:
			tries += 1
			var e: int = rng.randi_range(0, RoadGraph.e_pts.size() - 1)
			if RoadGraph.e_elev[e] != 0 or RoadGraph.e_kind[e] == RoadGraph.KIND_TUNNEL or RoadGraph.e_pts[e].size() < 12:
				continue
			var i: int = rng.randi_range(5, RoadGraph.e_pts[e].size() - 6)
			_aud.append(Vector2i(e, i))
		_aud_wait = 1
	var world := main.get_node(^"World") as TileStreamer
	if _aud_wait == 1:
		if _aud.is_empty():
			print("WALL AUDIT done: %d samples, %d in-lane hits" % [_aud_done, _aud_hits])
			get_tree().quit()
			return
		var p: Vector3 = RoadGraph.e_pts[_aud[0].x][_aud[0].y]
		car.freeze = true
		car.teleport(Transform3D(Basis.IDENTITY, Origin.to_local(p) + Vector3(0.0, 30.0, 0.0)))
		_aud_wait = 2
		k = 0
		return
	var c: Vector3 = Origin.to_world(car.global_position)
	if not (world.centre == Vector2i(floori(c.x / TileGen.TILE), floori(c.z / TileGen.TILE)) and world.is_ready()) or k < 20:
		if k % 300 == 0:
			print("AUDIT wait k %d centre %s car %s ready %s" % [k, str(world.centre), str(c.snapped(Vector3.ONE)), str(world.is_ready())])
		if k > 3600:
			print("WALL AUDIT skip (tiles never ready) edge %d" % _aud[0].x)
			_aud.pop_front()
			_aud_wait = 1
		return
	var e: int = _aud[0].x
	var i0: int = _aud[0].y
	var space: PhysicsDirectSpaceState3D = car.get_world_3d().direct_space_state
	var excl: Array[RID] = [car.get_rid()]
	for di: int in [-4, -2, 0, 2, 4]:
		var i: int = clampi(i0 + di, 1, RoadGraph.e_pts[e].size() - 2)
		var q: Vector3 = RoadGraph.e_pts[e][i]
		var rt: Vector3 = RoadGraph.right(e, i)
		var hl: float = RoadGraph.side_hw(e, i, -1.0, RoadGraph.e_width[e] * 0.5) - 0.6
		var hr: float = RoadGraph.side_hw(e, i, 1.0, RoadGraph.e_width[e] * 0.5) - 0.6
		var top: Vector3 = Origin.to_local(q) + Vector3(0.0, 3.0, 0.0)
		var dn: Dictionary = space.intersect_ray(PhysicsRayQueryParameters3D.create(top, top + Vector3(0.0, -8.0, 0.0), 1, excl))
		if dn.is_empty():
			continue
		var y: float = (dn["position"] as Vector3).y + 0.4
		var a0: Vector3 = Origin.to_local(q - rt * hl)
		var a1: Vector3 = Origin.to_local(q + rt * hr)
		a0.y = y + (a0.y - Origin.to_local(q).y)
		a1.y = y + (a1.y - Origin.to_local(q).y)
		for pair: Array in [[a0, a1], [a1, a0]]:
			var rq := PhysicsRayQueryParameters3D.create(pair[0], pair[1], 1, excl)
			rq.hit_back_faces = false
			var h: Dictionary = space.intersect_ray(rq)
			if not h.is_empty() and absf((h["normal"] as Vector3).y) < 0.7:
				var hp: Vector3 = Origin.to_world(h["position"])
				if RoadGraph.e_type[e] == RoadGraph.HIGHWAY and not RoadGraph.divided(e) and absf((hp - q).dot(rt)) < 0.5:
					continue  # the designed centre median of an undivided motorway
				print("WALL IN LANE edge %d i %d type %d at %s lat %.1f (hw %.1f/%.1f) %s" % [e, i, RoadGraph.e_type[e], str(hp.snapped(Vector3.ONE * 0.1)), (hp - q).dot(rt), hl + 0.6, hr + 0.6, (h["collider"] as Node).name])
				_aud_hits += 1
	_aud_done += 1
	_aud.pop_front()
	_aud_wait = 1


## --tri: the hit triangle's world corners (which mesh piece a bump belongs to).
func _face(hit: Dictionary) -> String:
	if hit.is_empty():
		return ""
	var body := hit["collider"] as CollisionObject3D
	var owner_id: int = body.shape_find_owner(int(hit["shape"]))
	var sn: String = " " + str((body.shape_owner_get_owner(owner_id) as Node).name)
	if int(hit.get("face_index", -1)) < 0:
		return sn
	var shape := body.shape_owner_get_shape(owner_id, 0) as ConcavePolygonShape3D
	if shape == null:
		return ""
	var f: PackedVector3Array = shape.get_faces()
	var i: int = int(hit["face_index"]) * 3
	var xf: Transform3D = body.global_transform * body.shape_owner_get_transform(owner_id)
	var out: String = sn + " tri"
	for c: int in 3:
		var w: Vector3 = Origin.to_world(xf * f[i + c])
		out += " (%.1f,%.2f,%.1f)" % [w.x, w.y, w.z]
	return out
