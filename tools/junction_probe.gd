extends Node
## Measures the road collider at every junction (degree >= 3) and every bridge/overpass end (kind change at a node).
## Samples a 0.5 m grid round each node. Where the drawn paved surface is, it looks for the drive slab collider at that
## level (+-0.6 m). Reports per node: HOLE = paved sample with no slab whose terrain collider is > 0.5 m below
## (the car drops), catch = hole the terrain bench catches, STEP = height spread between slab layers at one point,
## RAIL = prop collider point standing 0.05..1.0 m above paved road (a wall the car can hit).
## Usage: godot --headless --path . res://tools/junction_probe.tscn -- [--map=lofoten] [--limit=N]
## Prints the worst 20 and JPROBE totals.

const SP: float = 0.5
const CELL: float = 2.0
var _cache: Dictionary = {}  # Vector2i -> {pv, sl, pr, hm, hn}


func _ready() -> void:
	var limit: int = 1 << 30
	for a: String in OS.get_cmdline_user_args():
		if a.begins_with("--limit="):
			limit = int(a.substr(8))
	var todo: Array = []
	for n: int in RoadGraph.nodes.size():
		var ids: PackedInt32Array = RoadGraph.node_edges[n]
		var kinds: Dictionary = {}
		for e: int in ids:
			kinds[RoadGraph.e_kind[e]] = true
		var bridge_end: bool = kinds.size() > 1 and (kinds.has(RoadGraph.KIND_BRIDGE) or kinds.has(RoadGraph.KIND_OVERPASS))
		if ids.size() >= 3 or bridge_end:
			var p: Vector3 = RoadGraph.nodes[n]
			todo.append([floori(p.x / TileGen.TILE), floori(p.z / TileGen.TILE), n, bridge_end])
	todo.sort()
	var rows: Array = []
	var t0: int = Time.get_ticks_msec()
	var tot := {"nodes": 0, "bridge_ends": 0, "hole_nodes": 0, "holes": 0, "catch": 0, "step_nodes": 0, "rail_nodes": 0}
	for k: int in mini(todo.size(), limit):
		var tx: int = todo[k][0]
		for key: Vector2i in _cache.keys():
			if key.x < tx - 1:
				_cache.erase(key)
		var r: Dictionary = _probe(todo[k][2], todo[k][3])
		rows.append(r)
		tot["nodes"] += 1
		tot["bridge_ends"] += 1 if r["bridge"] else 0
		tot["holes"] += r["hole"]
		tot["catch"] += r["catch"]
		tot["hole_nodes"] += 1 if r["hole"] > 0 else 0
		tot["step_nodes"] += 1 if r["step"] > 0.10 else 0
		tot["rail_nodes"] += 1 if r["rail"] > 0 else 0
		tot["rails"] = tot.get("rails", 0) + r["rail"]
		tot["med_nodes"] = tot.get("med_nodes", 0) + (1 if r["med"] > 0 else 0)
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a["score"] > b["score"])
	print("JPROBE map=%s worst 20 (hole=paved samples with no collider and terrain >0.5 m below, 0.25 m2 each)" % OsmWorld.DIR)
	for i: int in mini(20, rows.size()):
		var r: Dictionary = rows[i]
		print("  node %d %s deg %d bridge %s  hole %d (off %d) (max drop %.1f m at %.0f,%.0f) catch %d  step %.2f m  vis-col %.2f m  rail %d (median %d) %s  at (%.0f, %.0f, %.0f)" % [r["n"], r["kinds"], r["deg"], r["bridge"], r["hole"], r["off"], r["drop"], r["hole_at"].x, r["hole_at"].z, r["catch"], r["step"], r["vis"], r["rail"], r["med"], r["rail_at"].map(func(q: Vector3) -> String: return "(%.1f,%.1f,%.1f)" % [q.x, q.y, q.z]), r["p"].x, r["p"].y, r["p"].z])
	print("JPROBE rail nodes: %s" % [rows.filter(func(r: Dictionary) -> bool: return r["rail"] > 0).map(func(r: Dictionary) -> String: return "%d:%d%s" % [r["n"], r["rail"], r["rail_at"]])])
	print("JPROBE step>0.25 nodes: %s" % [rows.filter(func(r: Dictionary) -> bool: return r["step"] > 0.25).map(func(r: Dictionary) -> String: return "%d:%.2f" % [r["n"], r["step"]])])
	var steps: Array = rows.map(func(r: Dictionary) -> float: return r["step"])
	steps.sort()
	print("JPROBE totals %s  step p50 %.2f p95 %.2f max %.2f  (%d s)" % [tot, steps[steps.size() / 2] if steps.size() > 0 else 0.0, steps[int(steps.size() * 0.95)] if steps.size() > 0 else 0.0, steps.back() if steps.size() > 0 else 0.0, (Time.get_ticks_msec() - t0) / 1000])
	get_tree().quit()


func _probe(n: int, bridge: bool) -> Dictionary:
	var c: Vector3 = RoadGraph.nodes[n]
	var ids: PackedInt32Array = RoadGraph.node_edges[n]
	var rad: float = 10.0
	var kinds: Array = []
	for e: int in ids:
		rad = maxf(rad, RoadMesher.endpoint_cut(e, n) + RoadGraph.e_width[e] * 0.5 + 4.0)
		kinds.append(RoadGraph.KIND_NAMES[RoadGraph.e_kind[e]].substr(0, 1) + RoadGraph.TYPE_NAMES[RoadGraph.e_type[e]].substr(0, 2))
	rad = minf(rad, 45.0)
	var tiles: Array = []
	for dz: int in [-1, 0, 1]:
		for dx: int in [-1, 0, 1]:
			var t := Vector2i(floori((c.x + dx * rad) / TileGen.TILE), floori((c.z + dz * rad) / TileGen.TILE))
			if not tiles.has(t):
				tiles.append(t)
	var td: Array = tiles.map(func(t: Vector2i) -> Dictionary: return _tile(t))
	var hole: int = 0
	var off: int = 0  # holes with a collider 0.6..3 m away vertically (pad drawn off the slab), rest have none at all
	var hole_at := Vector3.ZERO
	var catch_n: int = 0
	var drop: float = 0.0
	var step: float = 0.0
	var vis: float = 0.0
	var m: int = int(rad / SP)
	for j: int in range(-m, m + 1):
		for i: int in range(-m, m + 1):
			var x: float = c.x + i * SP
			var z: float = c.z + j * SP
			if Vector2(i, j).length() * SP > rad:
				continue
			var pav := PackedFloat32Array()
			var col := PackedFloat32Array()
			var ter: float = -1e9
			for d: Dictionary in td:
				_heights_at(d["pv"], d["pvg"], x, z, pav)
				_heights_at(d["sl"], d["slg"], x, z, col)
				var t: float = _terrain_at(d, x, z)
				if t > -1e8:
					ter = t
			for yv: float in pav:
				if absf(yv - c.y) > 4.0:
					continue  # another level (overpass/underpass): its own node covers it
				var lo: float = 1e9
				var hi: float = -1e9
				var best: float = 1e9
				for yc: float in col:
					if absf(yc - yv) <= 0.6:
						lo = minf(lo, yc)
						hi = maxf(hi, yc)
						best = minf(best, absf(yc - yv))
				if hi < lo:
					if yv - ter > 0.5:
						hole += 1
						for yc: float in col:
							if absf(yc - yv) <= 3.0:
								off += 1
								break
						if hole_at == Vector3.ZERO or yv - ter > drop:
							hole_at = Vector3(x, yv, z)
						drop = maxf(drop, minf(yv - ter, 99.0))
					else:
						catch_n += 1
				else:
					step = maxf(step, hi - lo)
					vis = maxf(vis, best)
	var rail: int = 0
	var med: int = 0  # the undivided highway's own centre barrier (it stands on that road by design)
	var rail_at: Array = []
	for d: Dictionary in td:
		var pr: PackedVector3Array = d["pr"]
		for q: int in pr.size():
			var p: Vector3 = pr[q]
			if Vector2(p.x - c.x, p.z - c.z).length() > rad or absf(p.y - c.y) > 5.0:
				continue
			var pav := PackedFloat32Array()
			for d2: Dictionary in td:
				_heights_at(d2["pv"], d2["pvg"], p.x, p.z, pav)
			for yv: float in pav:
				if p.y - yv > 0.05 and p.y - yv < 1.0:
					if _on_median(p, yv):
						med += 1
					else:
						rail += 1
						if rail_at.size() < 3:
							rail_at.append(p)
					break
	var score: float = hole * 10.0 + step * 100.0 + rail * 2.0
	return {"n": n, "deg": ids.size(), "bridge": bridge, "kinds": "/".join(kinds), "hole": hole, "off": off, "hole_at": hole_at, "catch": catch_n, "drop": drop, "step": step, "vis": vis, "rail": rail, "med": med, "rail_at": rail_at, "p": c, "score": score}


## Within MEDIAN_HW + 0.3 m of an undivided highway's centreline at that height.
func _on_median(p: Vector3, yv: float) -> bool:
	var codes: Variant = RoadMesher._corridor_grid.get(Vector2i(floori(p.x / RoadMesher.CORRIDOR_CELL), floori(p.z / RoadMesher.CORRIDOR_CELL)))
	if codes == null:
		return false
	for code: int in codes as PackedInt32Array:
		var e: int = code >> 16
		var i: int = code & 0xFFFF
		var pts: PackedVector3Array = RoadGraph.e_pts[e]
		if RoadMesher._median[e] != 1 or i + 1 >= pts.size():
			continue
		var a: Vector3 = pts[i]
		var b: Vector3 = pts[i + 1]
		var ab := Vector2(b.x - a.x, b.z - a.z)
		var t: float = clampf(Vector2(p.x - a.x, p.z - a.z).dot(ab) / maxf(ab.length_squared(), 1e-6), 0.0, 1.0)
		if (Vector2(a.x, a.z) + ab * t).distance_to(Vector2(p.x, p.z)) < RoadMesher.MEDIAN_HW + 0.3 and absf(lerpf(a.y, b.y, t) - yv) < 1.0:
			return true
	return false


func _tile(t: Vector2i) -> Dictionary:
	if _cache.has(t):
		return _cache[t]
	var lod: int = TileGen.FULL
	var gn: int = TileGen.GRID[lod]
	var d: Dictionary = {"tx": t.x, "tz": t.y, "lod": lod}
	var cols := PackedColorArray()
	var dw := PackedFloat32Array()
	var fw := PackedFloat32Array()
	var cw := PackedFloat32Array()
	var h: PackedFloat32Array = TileGen._heights(t.x, t.y, gn, cols, dw, fw, cw)
	var wn: int = (gn - 1) / 2
	var wg: PackedFloat32Array = OsmWorld.water_grid(t.x, t.y, wn)
	TileGen._carve_water(h, gn, wg, wn)
	var bw: PackedFloat32Array = RoadMesher.stamp(t.x, t.y, gn, lod, h, cols)
	TileGen._terrain(d, t.x, t.y, gn, lod, h, cols, dw, fw, bw, cw)
	RoadMesher.mesh(d, t.x, t.y, lod)
	RoadMesher.props(d, t.x, t.y)
	var o := Vector3(t.x * TileGen.TILE, 0.0, t.y * TileGen.TILE)
	var pv := PackedVector3Array()
	if d.has("road"):
		var r: Dictionary = d["road"]
		var v: PackedVector3Array = r["verts"]
		var cc: PackedColorArray = r["cols"]
		var ix: PackedInt32Array = r["idx"]
		for k: int in range(0, ix.size(), 3):
			if cc[ix[k]].b < 0.1 and cc[ix[k + 1]].b < 0.1 and cc[ix[k + 2]].b < 0.1:
				pv.append_array([v[ix[k]] + o, v[ix[k + 1]] + o, v[ix[k + 2]] + o])
	var sl := PackedVector3Array()
	for p: Vector3 in d.get("road_faces", PackedVector3Array()):
		sl.append(p + o)
	var pr := PackedVector3Array()
	var pf: PackedVector3Array = d.get("prop_faces", PackedVector3Array())
	for k: int in range(0, pf.size(), 3):
		for p: Vector3 in [pf[k], pf[k + 1], pf[k + 2], (pf[k] + pf[k + 1] + pf[k + 2]) / 3.0]:
			pr.append(p + o)
	var shape: HeightMapShape3D = TileNode.make_terrain_shape(d["hm"], lod)
	var out := {"pv": pv, "pvg": _grid(pv), "sl": sl, "slg": _grid(sl), "pr": pr, "hm": shape.map_data, "hn": shape.map_width, "o": o}
	_cache[t] = out
	return out


func _grid(tri: PackedVector3Array) -> Dictionary:
	var g: Dictionary = {}
	for k: int in range(0, tri.size(), 3):
		var a: Vector3 = tri[k]
		var b: Vector3 = tri[k + 1]
		var cc: Vector3 = tri[k + 2]
		for gz: int in range(floori(minf(a.z, minf(b.z, cc.z)) / CELL), floori(maxf(a.z, maxf(b.z, cc.z)) / CELL) + 1):
			for gx: int in range(floori(minf(a.x, minf(b.x, cc.x)) / CELL), floori(maxf(a.x, maxf(b.x, cc.x)) / CELL) + 1):
				var key := Vector2i(gx, gz)
				if not g.has(key):
					g[key] = PackedInt32Array()
				g[key].append(k)
	return g


func _heights_at(tri: PackedVector3Array, g: Dictionary, x: float, z: float, out: PackedFloat32Array) -> void:
	var key := Vector2i(floori(x / CELL), floori(z / CELL))
	if not g.has(key):
		return
	for k: int in g[key]:
		var a: Vector3 = tri[k]
		var b: Vector3 = tri[k + 1]
		var cc: Vector3 = tri[k + 2]
		var den: float = (b.z - cc.z) * (a.x - cc.x) + (cc.x - b.x) * (a.z - cc.z)
		if absf(den) < 1e-9:
			continue
		var w0: float = ((b.z - cc.z) * (x - cc.x) + (cc.x - b.x) * (z - cc.z)) / den
		var w1: float = ((cc.z - a.z) * (x - cc.x) + (a.x - cc.x) * (z - cc.z)) / den
		var w2: float = 1.0 - w0 - w1
		if w0 >= -1e-4 and w1 >= -1e-4 and w2 >= -1e-4:
			out.append(w0 * a.y + w1 * b.y + w2 * cc.y)


func _terrain_at(d: Dictionary, x: float, z: float) -> float:
	var o: Vector3 = d["o"]
	var n: int = d["hn"]
	var cell: float = TileGen.TILE / (n - 1)
	var fx: float = (x - o.x) / cell
	var fz: float = (z - o.z) / cell
	if fx < 0.0 or fz < 0.0 or fx > n - 1 or fz > n - 1:
		return -1e9
	var i: int = mini(int(fx), n - 2)
	var j: int = mini(int(fz), n - 2)
	fx -= i
	fz -= j
	var hm: PackedFloat32Array = d["hm"]
	var v: float = lerpf(lerpf(hm[j * n + i], hm[j * n + i + 1], fx), lerpf(hm[(j + 1) * n + i], hm[(j + 1) * n + i + 1], fx), fz)
	return -1e9 if is_nan(v) else v
