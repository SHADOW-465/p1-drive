extends Node
## Terrain-over-road + deck-overlap probe. Builds stamped FULL terrain for tiles round a point and samples every ground
## lane across its clear corridor: POKE = terrain triangle within 0.10 m of (or above) the drawn lane surface.
## Also counts XZ crossings of drive corridors at |dY| < 3 m with no shared node (stacked decks).
## Usage: godot --headless --path . res://tests/overlap_probe.tscn -- --map=cruise [--at=x,z] [--r=tiles]

var _h: Dictionary = {}  # Vector2i -> stamped heights


func _ready() -> void:
	var at := Vector2(2113.9, 9504.1)
	var r: int = 1
	var lod: int = TileGen.FULL
	for a: String in OS.get_cmdline_user_args():
		if a.begins_with("--at="):
			var p: PackedStringArray = a.substr(5).split(",")
			at = Vector2(float(p[0]), float(p[1]))
		elif a.begins_with("--r="):
			r = int(a.substr(4))
		elif a.begins_with("--lod="):
			lod = int(a.substr(6))
	var n: int = TileGen.GRID[lod]
	var cell: float = TileGen.TILE / (n - 1)
	var c := Vector2i(floori(at.x / TileGen.TILE), floori(at.y / TileGen.TILE))
	var samples: int = 0
	var pokes: int = 0
	var worst: float = -1e9
	var worst_at := Vector3.ZERO
	for tz: int in range(c.y - r, c.y + r + 1):
		for tx: int in range(c.x - r, c.x + r + 1):
			var h: PackedFloat32Array = _tile(tx, tz, n, lod)
			var ox: float = tx * TileGen.TILE
			var oz: float = tz * TileGen.TILE
			for run: Vector3i in RoadGraph.runs_in_tile(tx, tz):
				if RoadGraph.e_elev[run.x] == 1 or RoadGraph.e_kind[run.x] == RoadGraph.KIND_TUNNEL:
					continue
				var pts: PackedVector3Array = RoadGraph.e_pts[run.x]
				var hw: float = RoadGraph.e_width[run.x] * 0.5
				for i: int in range(run.y, run.z + 1):
					var rt: Vector3 = RoadGraph.right(run.x, i)
					for k: int in range(-4, 5):
						var lat: float = hw * k / 4.0
						var p: Vector3 = pts[i] + rt * lat
						var lx: float = (p.x - ox) / cell
						var lz: float = (p.z - oz) / cell
						if lx < 0.0 or lz < 0.0 or lx >= n - 1 or lz >= n - 1:
							continue
						# a lane passing under another deck at its own level is the crossing check's business
						if RoadGraph.on_other_road(p.x, p.z, pts[i].y, run.x, 0.0):
							continue
						var ty: float = _tri(h, n, lx, lz)
						var d: float = ty - p.y
						samples += 1
						if d > -0.10:
							pokes += 1
						if d > worst:
							worst = d
							worst_at = p
	print("OVERLAP terrain samples %d poke %d (%.2f%%) worst %.2f m at (%.0f, %.0f, %.0f)" % [samples, pokes, 100.0 * pokes / maxf(samples, 1), worst, worst_at.x, worst_at.y, worst_at.z])
	var stacked: int = 0
	var cross: Dictionary = {}
	for e: int in RoadGraph.e_pts.size():
		var pts: PackedVector3Array = RoadGraph.e_pts[e]
		for i: int in range(0, pts.size(), 2):
			var p: Vector3 = pts[i]
			var cx: int = floori(p.x / RoadGraph.FINE)
			var cz: int = floori(p.z / RoadGraph.FINE)
			for code: int in RoadGraph._fine.get(Vector2i(cx, cz), PackedInt64Array()):
				var o: int = code >> 16
				if o <= e or cross.has(Vector2i(e, o)):
					continue
				if RoadGraph.e_a[o] == RoadGraph.e_a[e] or RoadGraph.e_a[o] == RoadGraph.e_b[e] or RoadGraph.e_b[o] == RoadGraph.e_a[e] or RoadGraph.e_b[o] == RoadGraph.e_b[e]:
					continue
				var q: Vector3 = RoadGraph.e_pts[o][code & 0xFFFF]
				var rr: float = (RoadGraph.e_width[e] + RoadGraph.e_width[o]) * 0.25
				if Vector2(p.x - q.x, p.z - q.z).length() > rr or absf(p.y - q.y) > 3.0:
					continue
				var ta: Vector3 = RoadGraph.tangent(e, i)
				var tb: Vector3 = RoadGraph.tangent(o, code & 0xFFFF)
				if absf(Vector2(ta.x, ta.z).normalized().dot(Vector2(tb.x, tb.z).normalized())) > cos(deg_to_rad(25.0)):
					continue
				cross[Vector2i(e, o)] = true
				stacked += 1
	print("OVERLAP stacked crossings (|dY|<3, >25 deg, no shared node) %d" % stacked)
	get_tree().quit()


func _tile(tx: int, tz: int, n: int, lod: int) -> PackedFloat32Array:
	var cols := PackedColorArray()
	var dw := PackedFloat32Array()
	var fw := PackedFloat32Array()
	var cw := PackedFloat32Array()
	var h: PackedFloat32Array = TileGen._heights(tx, tz, n, cols, dw, fw, cw)
	var wn: int = (n - 1) / 2
	TileGen._carve_water(h, n, OsmWorld.water_grid(tx, tz, wn), wn)
	RoadMesher.stamp(tx, tz, n, lod, h, cols)
	return h


## Height of the drawn terrain triangle (diagonal (i+1,j)-(i,j+1), as TileGen._build_indices) at lattice coords.
func _tri(h: PackedFloat32Array, n: int, lx: float, lz: float) -> float:
	var m: int = n + 2
	var i: int = floori(lx)
	var j: int = floori(lz)
	var u: float = lx - i
	var v: float = lz - j
	var q: int = (j + 1) * m + i + 1
	if u + v <= 1.0:
		return h[q] + u * (h[q + 1] - h[q]) + v * (h[q + m] - h[q])
	return h[q + m + 1] + (1.0 - u) * (h[q + m] - h[q + m + 1]) + (1.0 - v) * (h[q + 1] - h[q + m + 1])
