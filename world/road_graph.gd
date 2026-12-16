class_name RoadGraph
extends RefCounted
## Road network (PLAN 2.4 / RD2), loaded once from data/roads/network.json. Pure static and
## immutable after load, so tile workers read it freely (hence no autoload node).
## Every edge is resampled to a dense polyline with uniform spacing (~STEP m).

enum { HIGHWAY, COUNTRY, MOUNTAIN, CITY, RAMP, RURAL }
const TYPE_NAMES: PackedStringArray = ["highway", "country", "mountain", "city", "ramp", "rural"]
const WIDTH: PackedFloat32Array = [22.0, 8.0, 6.5, 10.0, 7.5, 5.5]  # paved width
const MAX_GRADE: PackedFloat32Array = [0.05, 0.08, 0.115, 0.06, 0.075, 0.095]

enum { KIND_ROAD, KIND_BRIDGE, KIND_OVERPASS, KIND_TUNNEL }
const KIND_NAMES: PackedStringArray = ["road", "bridge", "overpass", "tunnel"]

enum { NODE_NORMAL, NODE_MERGE, NODE_ROUNDABOUT, NODE_SIGNAL }
const NODE_KIND_NAMES: PackedStringArray = ["normal", "merge", "roundabout", "signal"]

const STEP: float = 4.0
const MARGIN: float = 128.0  # index runs cover the tile grown by this (terrain stamping reach)
const TILE: float = 1024.0

static var nodes: PackedVector3Array = []
static var node_town: PackedByteArray = []
static var node_kind: PackedInt32Array = []
static var node_radius: PackedFloat32Array = []
static var node_edges: Array[PackedInt32Array] = []
static var e_type: PackedInt32Array = []
static var e_a: PackedInt32Array = []
static var e_b: PackedInt32Array = []
static var e_kind: PackedInt32Array = []
static var e_width: PackedFloat32Array = []  # paved width (m) of each edge
static var e_elev: PackedByteArray = []
static var e_pts: Array[PackedVector3Array] = []  # dense polyline, world coords
static var e_step: PackedFloat32Array = []  # exact spacing of that edge's polyline
static var e_bank: Array[PackedFloat32Array] = []  # roll angle (rad), + = right edge higher (left turn)
static var spawn_edge: int = -1
static var spawn_i: int = 0
static var spawn_pos: Vector3 = Vector3.ZERO
static var spawn_fwd: Vector3 = Vector3.FORWARD
static var _index: Dictionary[Vector2i, Array] = {}  # tile -> [Vector3i(edge, first, last)]
static var e_cap: Array[PackedFloat32Array] = []  # OSM: slab half-width so a parallel carriageway is not stacked
static var e_side: Array[PackedFloat32Array] = []  # +1 neighbour lies to the right of travel
static var islands: Array[PackedVector3Array] = []  # OSM: rim of each small closed road loop's middle, ring order
static var _fine: Dictionary[Vector2i, PackedInt64Array] = {}  # OSM: 16 m cell -> samples (edge << 16 | i)
const FINE: float = 16.0


static func _static_init() -> void:
	load_file(OsmWorld.DIR + "network.json" if OsmWorld.enabled else "res://data/roads/network.json")


static func load_file(path: String) -> void:
	nodes = []
	node_town = []
	node_kind = []
	node_radius = []
	node_edges = []
	e_type = []
	e_a = []
	e_b = []
	e_kind = []
	e_elev = []
	e_width = []
	e_pts = []
	e_step = []
	e_bank = []
	spawn_edge = -1
	spawn_i = 0
	spawn_pos = Vector3.ZERO
	spawn_fwd = Vector3.FORWARD
	_index = {}
	e_cap = []
	e_side = []
	islands = []
	if not FileAccess.file_exists(path):
		return
	var d: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(path))
	for n: Dictionary in d["nodes"]:
		nodes.append(Vector3(n["p"][0], n["p"][1], n["p"][2]))
		node_town.append(1 if n.get("town", false) else 0)
		var nk_i: int = NODE_KIND_NAMES.find(str(n.get("kind", "normal")))
		node_kind.append(nk_i if nk_i >= 0 else NODE_NORMAL)
		node_radius.append(float(n.get("radius", 0.0)))
		node_edges.append(PackedInt32Array())
	for e: Dictionary in d["edges"]:
		var id: int = e_type.size()
		var ctrl := PackedVector3Array()
		for p: Array in e["pts"]:
			ctrl.append(Vector3(p[0], p[1], p[2]))
		var t_i: int = TYPE_NAMES.find(str(e["type"]))
		e_type.append(t_i)
		e_a.append(int(e["a"]))
		e_b.append(int(e["b"]))
		var ek_str: String = str(e.get("kind", "bridge" if bool(e.get("elevated", false)) else "road"))
		var ek_i: int = KIND_NAMES.find(ek_str)
		if ek_i < 0:
			ek_i = KIND_ROAD
		e_kind.append(ek_i)
		var elev: int = 1 if (bool(e.get("elevated", false)) or ek_i == KIND_BRIDGE or ek_i == KIND_OVERPASS) else 0
		e_elev.append(elev)
		node_edges[e_a[id]].append(id)
		node_edges[e_b[id]].append(id)
		e_width.append(float(e.get("width", WIDTH[maxi(t_i, 0)])))
		# Baked OSM polylines are already a 10 m spline. Re-fitting Catmull-Rom with phantom
		# endpoints curls the first and last span and kinks every node. Just resample those.
		var curve: PackedVector3Array = ctrl if bool(e.get("dense", false)) else spline(ctrl, 8)
		var dense: PackedVector3Array = resample(_despike(curve), STEP)
		e_pts.append(dense)
		var step_d: float = dense[0].distance_to(dense[1]) if dense.size() >= 2 else STEP
		e_step.append(step_d)
		e_bank.append(_compute_bank(t_i, elev, dense, step_d))
		_index_edge(id, dense)
	_pin_node_heights()
	_smooth_highway_kinks()
	_bridge_approaches()
	_smooth_profiles()
	_level_twins(false)
	_fit_carriageways()
	_plane_junctions()
	_plane_clusters()
	_lock_gores()
	# Last height pass: a lesser road follows the greater one's final surface where they overlap, gores included (run
	# before the junction passes, a ramp left 5-10 cm proud of the motorway through a gore jolted a stock car at 195).
	_level_twins(true)
	_build_fine()
	_find_islands()

	var sp: Dictionary = d.get("spawn", {})
	if sp.has("edge") and int(sp["edge"]) >= 0 and int(sp["edge"]) < e_pts.size():
		spawn_edge = int(sp["edge"])
		var spts: PackedVector3Array = e_pts[spawn_edge]
		spawn_i = clampi(roundi(float(sp["s"]) / e_step[spawn_edge]) if sp.has("s") else int(sp.get("i", spts.size() / 2)), 0, spts.size() - 1)
		spawn_pos = spts[spawn_i]
		spawn_fwd = tangent(spawn_edge, spawn_i)
		if float(sp.get("dir", 1.0)) < 0.0:
			spawn_fwd = -spawn_fwd
	elif not e_pts.is_empty():
		spawn_edge = 0
		spawn_i = mini(10, e_pts[0].size() - 1)
		spawn_pos = e_pts[0][spawn_i]
		spawn_fwd = tangent(0, spawn_i)


static func _compute_bank(type: int, elev: int, pts: PackedVector3Array, step_d: float) -> PackedFloat32Array:
	var n: int = pts.size()
	var bank_arr := PackedFloat32Array()
	bank_arr.resize(n)
	if elev == 1 or n < 10 or (type != HIGHWAY and type != RAMP and type != COUNTRY):
		return bank_arr
	var max_b: float = deg_to_rad(4.0 if type == HIGHWAY else (4.5 if type == RAMP else 3.0))
	var gain: float = 950.0 if type == HIGHWAY else (520.0 if type == RAMP else 560.0)
	var w: int = 3
	if OsmWorld.enabled:
		# Surveyed polylines carry sub-degree kinks; over a 12 m chord any of them saturates the bank and the
		# sign flips every few samples (a +-0.45 m heave in the outer lane). Measure the turn over 120 m and
		# reach full bank at R = 600 m.
		w = maxi(roundi(60.0 / maxf(step_d, 1.0)), 3)
		gain = max_b * 600.0
	for i: int in range(w, n - w):
		var v0 := Vector2(pts[i].x - pts[i - w].x, pts[i].z - pts[i - w].z)
		var v1 := Vector2(pts[i + w].x - pts[i].x, pts[i + w].z - pts[i].z)
		if v0.length_squared() < 1e-4 or v1.length_squared() < 1e-4:
			continue
		var d0: Vector2 = v0.normalized()
		var d1: Vector2 = v1.normalized()
		# In XZ (+X east, +Z south): d0.x*d1.y - d0.y*d1.x < 0 is a LEFT turn -> +rt (outer) rises (+bank).
		var turn_left: float = -(d0.x * d1.y - d0.y * d1.x)
		var kappa: float = turn_left / maxf(step_d * float(w), 1.0)
		bank_arr[i] = clampf(kappa * gain, -max_b, max_b)
	for _pass: int in 8:
		var prev: float = bank_arr[0]
		for i: int in range(1, n - 1):
			var cur: float = bank_arr[i]
			bank_arr[i] = (prev + 2.0 * cur + bank_arr[i + 1]) * 0.25
			prev = cur
	var fade_pts: float = 40.0 / maxf(step_d, 1.0)
	for i: int in n:
		var end_fade: float = clampf(minf(float(i), float(n - 1 - i)) / maxf(fade_pts, 1.0), 0.0, 1.0)
		bank_arr[i] *= end_fade * end_fade * (3.0 - 2.0 * end_fade)
	return bank_arr


## The bake stores one height per node, taken from whichever edge was written last, so two
## edges can meet with a multi-metre step. Keep the highest-class road's height and blend
## every other edge up to it. XZ is already shared; only Y moves, so the tile index stays valid.
static func _pin_node_heights() -> void:
	var rank: PackedInt32Array = [3, 1, 1, 1, 2, 1]  # highway, country, mountain, city, ramp, rural
	var best := PackedInt32Array()
	best.resize(nodes.size())
	best.fill(-1)
	var acc_y := PackedFloat32Array()
	acc_y.resize(nodes.size())
	var acc_n := PackedInt32Array()
	acc_n.resize(nodes.size())
	for e: int in e_pts.size():
		var r: int = rank[clampi(e_type[e], 0, rank.size() - 1)]
		for end_i: int in 2:
			var n: int = e_a[e] if end_i == 0 else e_b[e]
			var y: float = e_pts[e][0 if end_i == 0 else e_pts[e].size() - 1].y
			if r > best[n]:
				best[n] = r
				acc_y[n] = y
				acc_n[n] = 1
			elif r == best[n]:
				acc_y[n] += y
				acc_n[n] += 1
	for n: int in nodes.size():
		if acc_n[n] > 0:
			var p: Vector3 = nodes[n]
			p.y = acc_y[n] / float(acc_n[n])
			nodes[n] = p
	for e: int in e_pts.size():
		var pts: PackedVector3Array = e_pts[e]
		var npts: int = pts.size()
		if npts < 2:
			continue
		var dy_a: float = nodes[e_a[e]].y - pts[0].y
		var dy_b: float = nodes[e_b[e]].y - pts[npts - 1].y
		if absf(dy_a) >= 0.01 or absf(dy_b) >= 0.01:
			for i: int in npts:
				var t: float = float(i) / float(npts - 1)
				var p: Vector3 = pts[i]
				p.y += lerpf(dy_a, dy_b, t)
				pts[i] = p
		pts = resample(pts, STEP)
		e_pts[e] = pts
		var step_d: float = pts[0].distance_to(pts[1]) if pts.size() >= 2 else STEP
		e_step[e] = step_d
		e_bank[e] = _compute_bank(e_type[e], e_elev[e], pts, step_d)
	_index.clear()
	for e: int in e_pts.size():
		_index_edge(e, e_pts[e])


## A bridge deck keeps its height while the ground road at its end follows the survey: a valley-floor road met a
## deck 4 m up at 31 % (a 2.3 m/s jolt at 58 km/h). Walking out from each bridge or tunnel end, the ground road stays
## within 1.3x its type's grade of the deck end (an embankment or cutting) until its own profile is inside that.
static func _bridge_approaches() -> void:
	if not OsmWorld.enabled:
		return
	for n_i: int in nodes.size():
		var ids: PackedInt32Array = node_edges[n_i]
		var deck: bool = false
		for e: int in ids:
			if e_elev[e] != 0:
				deck = true
		if not deck:
			continue
		var y0: float = nodes[n_i].y
		for e: int in ids:
			if e_elev[e] != 0:
				continue
			var pts: PackedVector3Array = e_pts[e]
			var n: int = pts.size()
			var at_a: bool = e_a[e] == n_i
			var g: float = MAX_GRADE[clampi(e_type[e], 0, MAX_GRADE.size() - 1)] * 1.3
			var d: float = 0.0
			var prev: Vector3 = pts[0 if at_a else n - 1]
			for k: int in range(1, n - 1):  # the far end stays on its own node
				var j: int = k if at_a else n - 1 - k
				var p: Vector3 = pts[j]
				d += Vector2(p.x - prev.x, p.z - prev.z).length()
				prev = p
				var y: float = clampf(p.y, y0 - g * d, y0 + g * d)
				if is_equal_approx(y, p.y):
					break
				p.y = y
				pts[j] = p
			e_pts[e] = pts


## Survey heights and the node pinning above leave grade breaks of 10 %+ inside one 4 m sample (a V-sag of
## vertical radius ~30 m bottoms a car out at 170 km/h). Every run of edges joined end to end through plain
## continuation nodes is smoothed as one profile: three passes of a centred moving average over +-PROFILE_HALF
## (~Gaussian, sigma = half / sqrt(2)), the window shrinking at both ends so junction heights stay exact. A 12 %
## break then spreads into a vertical curve of R ~ 600 m on motorways (half 36 m), ~350 m elsewhere (20 m),
## ~170 m on mountain roads (10 m), which keep their real switchback grades. Only y moves.
const PROFILE_HALF: PackedFloat32Array = [36.0, 20.0, 10.0, 20.0, 28.0, 20.0]


static func _smooth_profiles() -> void:
	if not OsmWorld.enabled:
		return
	var seen := PackedByteArray()
	seen.resize(e_pts.size())
	for e0: int in e_pts.size():
		if seen[e0] != 0:
			continue
		# Walk back to the start of the chain, then collect it forwards as (edge, forward?) pairs.
		var e: int = e0
		var fwd: bool = true
		for _guard: int in e_pts.size():
			var back_node: int = e_a[e] if fwd else e_b[e]
			if node_edges[back_node].size() != 2:
				break
			var pe: int = node_edges[back_node][0] if node_edges[back_node][1] == e else node_edges[back_node][1]
			if pe == e0 or seen[pe] != 0:
				break
			fwd = e_b[pe] == back_node
			e = pe
		var chain: Array[Vector2i] = []
		var y := PackedFloat32Array()
		var half: float = 0.0
		var step_sum: float = 0.0
		for _guard: int in e_pts.size():
			seen[e] = 1
			chain.append(Vector2i(e, 1 if fwd else 0))
			half = maxf(half, PROFILE_HALF[clampi(e_type[e], 0, PROFILE_HALF.size() - 1)])
			var pts: PackedVector3Array = e_pts[e]
			var n: int = pts.size()
			for k: int in range(0 if y.is_empty() else 1, n):
				y.append(pts[k if fwd else n - 1 - k].y)
			step_sum += e_step[e] * float(n - 1)
			var end_node: int = e_b[e] if fwd else e_a[e]
			if node_edges[end_node].size() != 2:
				break
			var ne: int = node_edges[end_node][0] if node_edges[end_node][1] == e else node_edges[end_node][1]
			if seen[ne] != 0:
				break
			fwd = e_a[ne] == end_node
			e = ne
		if y.size() < 5:
			continue
		var r: int = maxi(roundi(half / maxf(step_sum / float(y.size() - 1), 1.0)), 1)
		for _pass: int in 3:
			y = _box_pinned(y, r)
		var at: int = 0
		for c: Vector2i in chain:
			var pts: PackedVector3Array = e_pts[c.x]
			var n: int = pts.size()
			for k: int in n:
				var j: int = k if c.y == 1 else n - 1 - k
				var p: Vector3 = pts[j]
				p.y = y[at + k]
				pts[j] = p
			e_pts[c.x] = pts
			at += n - 1
			for end_i: int in 2:  # continuation nodes moved with the profile
				var nd: int = e_a[c.x] if end_i == 0 else e_b[c.x]
				if node_edges[nd].size() == 2:
					nodes[nd] = pts[0] if end_i == 0 else pts[n - 1]


## Centred moving average of radius r whose window shrinks to fit at both ends (so y[0] and y[n-1] stay put).
static func _box_pinned(y: PackedFloat32Array, r: int) -> PackedFloat32Array:
	var n: int = y.size()
	var pre := PackedFloat64Array()
	pre.resize(n + 1)
	for i: int in n:
		pre[i + 1] = pre[i] + y[i]
	var out := PackedFloat32Array()
	out.resize(n)
	for i: int in n:
		var w: int = mini(r, mini(i, n - 1 - i))
		out[i] = (pre[i + w + 1] - pre[i - w]) / float(2 * w + 1)
	return out


## Spread a sharp motorway kink over ~220 m so a fast car stays on the slab through the node.
## The through pair's endpoints move with the node; the other arms are dragged to the new point.
static func _smooth_highway_kinks() -> void:
	if not OsmWorld.enabled:
		return
	var use_a := PackedInt32Array()
	var use_b := PackedInt32Array()
	use_a.resize(e_pts.size())
	use_b.resize(e_pts.size())
	var jobs: Array[Vector3i] = []
	for n_i: int in nodes.size():
		var ids: PackedInt32Array = node_edges[n_i]
		if ids.size() < 3:
			continue
		var best_a: int = -1
		var best_b: int = -1
		var best_dot: float = 2.0
		for ia: int in ids.size():
			if e_type[ids[ia]] != HIGHWAY:
				continue
			var da: Vector3 = _arm_out(ids[ia], n_i)
			for ib: int in range(ia + 1, ids.size()):
				if e_type[ids[ib]] != HIGHWAY:
					continue
				var dot_ab: float = da.dot(_arm_out(ids[ib], n_i))
				if dot_ab < best_dot:
					best_dot = dot_ab
					best_a = ids[ia]
					best_b = ids[ib]
		if best_a < 0:
			continue
		var deflect: float = acos(clampf(-best_dot, -1.0, 1.0))
		if deflect < 0.12 or deflect > (1.75 if OsmWorld.enabled else 0.95):
			continue  # OSM: up to 100 deg, a motorway terminus snapped onto a junction turns square
		var want: int = clampi(roundi(220.0 / STEP), 12, 70)
		var ca: int = mini(want, e_pts[best_a].size() / 3)
		var cb: int = mini(want, e_pts[best_b].size() / 3)
		if mini(ca, cb) < 6:
			continue
		jobs.append(Vector3i(n_i, best_a, best_b))
		if e_a[best_a] == n_i:
			use_a[best_a] = maxi(use_a[best_a], ca)
		else:
			use_b[best_a] = maxi(use_b[best_a], ca)
		if e_a[best_b] == n_i:
			use_a[best_b] = maxi(use_a[best_b], cb)
		else:
			use_b[best_b] = maxi(use_b[best_b], cb)
	for e_i: int in e_pts.size():
		var spare: int = e_pts[e_i].size() - 8
		if use_a[e_i] + use_b[e_i] > spare and use_a[e_i] + use_b[e_i] > 0:
			var scale: float = float(maxi(spare, 0)) / float(use_a[e_i] + use_b[e_i])
			use_a[e_i] = int(float(use_a[e_i]) * scale)
			use_b[e_i] = int(float(use_b[e_i]) * scale)
	var touched: Dictionary = {}
	for job: Vector3i in jobs:
		var n_i: int = job.x
		var ea: int = job.y
		var eb: int = job.z
		var ca2: int = use_a[ea] if e_a[ea] == n_i else use_b[ea]
		var cb2: int = use_a[eb] if e_a[eb] == n_i else use_b[eb]
		if mini(ca2, cb2) < 6:
			continue
		if not _bend_pair(n_i, ea, eb, mini(ca2, cb2)):
			continue
		touched[ea] = true
		touched[eb] = true
		for oe: int in node_edges[n_i]:
			if oe == ea or oe == eb:
				continue
			_drag_endpoint(oe, n_i, nodes[n_i])
			touched[oe] = true
	if touched.is_empty():
		return
	for key: Variant in touched.keys():
		var e_i: int = int(key)
		var pts: PackedVector3Array = e_pts[e_i]
		if pts.size() >= 2:
			pts[0] = nodes[e_a[e_i]]
			pts[pts.size() - 1] = nodes[e_b[e_i]]
			pts = resample(pts, STEP)
			pts[0] = nodes[e_a[e_i]]
			pts[pts.size() - 1] = nodes[e_b[e_i]]
		e_pts[e_i] = pts
		var step_d: float = pts[0].distance_to(pts[1]) if pts.size() >= 2 else STEP
		e_step[e_i] = step_d
		e_bank[e_i] = _compute_bank(e_type[e_i], e_elev[e_i], pts, step_d)
	_index.clear()
	for e_i: int in e_pts.size():
		_index_edge(e_i, e_pts[e_i])


## OSM junctions: every arm leaves the node at its own grade, so slabs that overlap there step against each other.
## Fit one plane through the node (least squares over the arms' first 25 m, slope <= 12 %) and lay each arm on it for
## 15 m, blending back to its own profile by 45 m: the centreline height and the cross-fall (bank), so the overlapping
## slabs are the same surface. Only y and bank move.
static func _plane_junctions() -> void:
	if not OsmWorld.enabled:
		return
	for n_i: int in nodes.size():
		var ids: PackedInt32Array = node_edges[n_i]
		if ids.size() < 3:
			continue
		var thru: Vector2i = _through_arms(n_i)
		if thru.x >= 0:
			_vertical_curve(n_i, thru)
		var c: Vector3 = nodes[n_i]
		var sxx: float = 0.0
		var sxz: float = 0.0
		var szz: float = 0.0
		var sxy: float = 0.0
		var szy: float = 0.0
		for e: int in ids:
			var pts: PackedVector3Array = e_pts[e]
			var at_a: bool = e_a[e] == n_i
			# The through road keeps its own grade (a bent motorway launches a fast car); side arms adapt to it.
			var wt: float = 20.0 if e == thru.x or e == thru.y else 1.0
			for k: int in mini(ceili(25.0 / maxf(e_step[e], 1.0)) + 1, pts.size()):
				var p: Vector3 = pts[k if at_a else pts.size() - 1 - k] - c
				sxx += wt * p.x * p.x
				sxz += wt * p.x * p.z
				szz += wt * p.z * p.z
				sxy += wt * p.x * p.y
				szy += wt * p.z * p.y
		var det: float = sxx * szz - sxz * sxz
		if absf(det) < 1e-3:
			continue
		var g := Vector2((sxy * szz - szy * sxz) / det, (szy * sxx - sxy * sxz) / det)
		if g.length() > 0.12:
			g = g.normalized() * 0.12
		if thru.x >= 0:
			# Collinear through points fix only the plane's slope along the road; its cross-fall would come from the side
			# arms alone (a connector climbing to the other carriageway tilted a straight motorway 7 % and twisted it back
			# within 45 m: a jolt at speed). Pin the cross-fall to the through road's own bank.
			var tp: PackedVector3Array = e_pts[thru.x]
			var tj: int = 0 if e_a[thru.x] == n_i else tp.size() - 1
			var tt: Vector3 = tangent(thru.x, tj)
			var u := Vector2(tt.x, tt.z).normalized()
			var v := Vector2(-u.y, u.x)  # tangent x UP in XZ
			var tb: PackedFloat32Array = e_bank[thru.x]
			g = u * g.dot(u) + v * (tan(tb[tj]) if not tb.is_empty() else 0.0)
		for e: int in ids:
			if e == thru.x or e == thru.y:
				continue  # the through road keeps its own profile; the plane was fitted to it
			var pts: PackedVector3Array = e_pts[e]
			var at_a: bool = e_a[e] == n_i
			var step_d: float = maxf(e_step[e], 1.0)
			# A short edge gives each end half of it: the blend must reach 0 by then, or the two ends meet in a step.
			var reach: float = minf(45.0, (pts.size() - 1) * step_d * 0.5)
			var kmax: int = floori(reach / step_d)
			var bk: PackedFloat32Array = e_bank[e]
			for k: int in kmax + 1:
				var j: int = k if at_a else pts.size() - 1 - k
				var p: Vector3 = pts[j]
				var w: float = 1.0 - smoothstep(reach / 3.0, reach, k * step_d)
				p.y = lerpf(p.y, c.y + g.x * (p.x - c.x) + g.y * (p.z - c.z), w)
				pts[j] = p
				if not bk.is_empty():
					var rt: Vector3 = tangent(e, j).cross(Vector3.UP).normalized()
					bk[j] = lerpf(bk[j], atan(g.x * rt.x + g.y * rt.z), w)
			e_pts[e] = pts
			if not bk.is_empty():
				e_bank[e] = bk


## Junctions joined by a short minor street (a triangle island, a jog) overlap each other's asphalt. Planed one node at a
## time on a hillside, a side street climbing off one corner stood 0.34 m over the road it still overlapped (a jolt at
## 45 km/h). Fit one plane to the whole cluster: its nodes and short streets lie on it, the outer arms blend into it.
const CLUSTER_LEN: float = 24.0


static func _plane_clusters() -> void:
	if not OsmWorld.enabled:
		return
	var root := PackedInt32Array()
	root.resize(nodes.size())
	for n_i: int in nodes.size():
		root[n_i] = n_i
	var inner := {}
	for e: int in e_pts.size():
		var a: int = e_a[e]
		var b: int = e_b[e]
		if a == b or node_edges[a].size() < 3 or node_edges[b].size() < 3 or e_elev[e] != 0:
			continue
		if e_type[e] == HIGHWAY or e_type[e] == RAMP or divided(e) or edge_length(e) > CLUSTER_LEN:
			continue
		inner[e] = true
		var ra: int = _uf_root(root, a)
		var rb: int = _uf_root(root, b)
		if ra != rb:
			root[ra] = rb
	var groups := {}
	for e: int in inner:
		var r: int = _uf_root(root, e_a[e])
		if not groups.has(r):
			groups[r] = {}
		(groups[r] as Dictionary)[e_a[e]] = true
		(groups[r] as Dictionary)[e_b[e]] = true
	for r: int in groups:
		var ns: Array = (groups[r] as Dictionary).keys()
		if ns.size() > 6:
			continue  # a dense street grid, not a junction
		var outer: Array[Vector2i] = []  # (edge, node) arms leaving the cluster
		var ok: bool = true
		for n_i: int in ns:
			for e: int in node_edges[n_i]:
				if inner.has(e) and (groups[r] as Dictionary).has(e_a[e]) and (groups[r] as Dictionary).has(e_b[e]):
					continue
				if e_type[e] == HIGHWAY or e_elev[e] != 0:
					ok = false  # a motorway keeps its own profile
				outer.append(Vector2i(e, n_i))
		if not ok:
			continue
		var c := Vector3.ZERO
		for n_i: int in ns:
			c += nodes[n_i]
		c /= ns.size()
		var sxx: float = 0.0
		var sxz: float = 0.0
		var szz: float = 0.0
		var sxy: float = 0.0
		var szy: float = 0.0
		var samples: Array[Vector4] = []  # x, y, z, weight
		for n_i: int in ns:
			var q: Vector3 = nodes[n_i]
			samples.append(Vector4(q.x, q.y, q.z, 4.0))
		for oa: Vector2i in outer:
			var pts: PackedVector3Array = e_pts[oa.x]
			var at_a: bool = e_a[oa.x] == oa.y
			for k: int in range(1, mini(ceili(20.0 / maxf(e_step[oa.x], 1.0)) + 1, pts.size())):
				var q: Vector3 = pts[k if at_a else pts.size() - 1 - k]
				samples.append(Vector4(q.x, q.y, q.z, 1.0))
		var my: float = 0.0
		var mw: float = 0.0
		for sm: Vector4 in samples:
			my += sm.y * sm.w
			mw += sm.w
		my /= mw
		for sm: Vector4 in samples:
			var dx: float = sm.x - c.x
			var dz: float = sm.z - c.z
			var dy: float = sm.y - my
			sxx += sm.w * dx * dx
			sxz += sm.w * dx * dz
			szz += sm.w * dz * dz
			sxy += sm.w * dx * dy
			szy += sm.w * dz * dy
		var det: float = sxx * szz - sxz * sxz
		if absf(det) < 1e-3:
			continue
		var g := Vector2((sxy * szz - szy * sxz) / det, (szy * sxx - sxy * sxz) / det)
		if g.length() > 0.12:
			g = g.normalized() * 0.12
		c.y = my
		for n_i: int in ns:
			var q: Vector3 = nodes[n_i]
			q.y = c.y + g.x * (q.x - c.x) + g.y * (q.z - c.z)
			nodes[n_i] = q
		for e: int in inner:
			if not ((groups[r] as Dictionary).has(e_a[e]) and (groups[r] as Dictionary).has(e_b[e])):
				continue
			var pts: PackedVector3Array = e_pts[e]
			var bk: PackedFloat32Array = e_bank[e]
			for j: int in pts.size():
				var p: Vector3 = pts[j]
				p.y = c.y + g.x * (p.x - c.x) + g.y * (p.z - c.z)
				pts[j] = p
				if not bk.is_empty():
					var rt: Vector3 = tangent(e, j).cross(Vector3.UP).normalized()
					bk[j] = atan(g.x * rt.x + g.y * rt.z)
			e_pts[e] = pts
			if not bk.is_empty():
				e_bank[e] = bk
		for oa: Vector2i in outer:
			var e: int = oa.x
			var pts: PackedVector3Array = e_pts[e]
			var at_a: bool = e_a[e] == oa.y
			var step_d: float = maxf(e_step[e], 1.0)
			var reach: float = minf(45.0, (pts.size() - 1) * step_d * 0.5)
			var kmax: int = floori(reach / step_d)
			var bk: PackedFloat32Array = e_bank[e]
			for k: int in kmax + 1:
				var j: int = k if at_a else pts.size() - 1 - k
				var p: Vector3 = pts[j]
				var w: float = 1.0 - smoothstep(reach / 3.0, reach, k * step_d)
				p.y = lerpf(p.y, c.y + g.x * (p.x - c.x) + g.y * (p.z - c.z), w)
				pts[j] = p
				if not bk.is_empty():
					var rt: Vector3 = tangent(e, j).cross(Vector3.UP).normalized()
					bk[j] = lerpf(bk[j], atan(g.x * rt.x + g.y * rt.z), w)
			e_pts[e] = pts
			if not bk.is_empty():
				e_bank[e] = bk


static func _uf_root(root: PackedInt32Array, i: int) -> int:
	while root[i] != i:
		root[i] = root[root[i]]
		i = root[i]
	return i


## The through road keeps its own profile at a junction, so a grade break there is a crest or dip in one sample (+2.4 %
## into -6.2 % threw a car off the ground at 59 km/h). Replace +-r around the node with a cubic Hermite curve that keeps
## the heights and the local grades where it starts and ends (C1 there), smooth through the node.
const VC_R: float = 30.0
const VC_MIN_BREAK: float = 0.02


static func _vertical_curve(n_i: int, thru: Vector2i) -> void:
	var y0: float = nodes[n_i].y
	var r: float = VC_R
	for t: int in [thru.x, thru.y]:
		r = minf(r, (e_pts[t].size() - 2) * maxf(e_step[t], 1.0) * 0.45)
	if r < 4.0 or e_elev[thru.x] != 0 or e_elev[thru.y] != 0:
		return
	var ys: Array[float] = []  # height where the curve meets each side
	var gs: Array[float] = []  # local grade there, measured walking away from the node
	var ks: Array[int] = []
	for t: int in [thru.x, thru.y]:
		var pts: PackedVector3Array = e_pts[t]
		var k: int = clampi(roundi(r / maxf(e_step[t], 1.0)), 1, pts.size() - 2)
		var at_a: bool = e_a[t] == n_i
		var p0: Vector3 = pts[k if at_a else pts.size() - 1 - k]
		var p1: Vector3 = pts[k + 1 if at_a else pts.size() - 2 - k]
		ks.append(k)
		ys.append(p0.y)
		gs.append((p1.y - p0.y) / maxf(Vector2(p1.x - p0.x, p1.z - p0.z).length(), 0.01))
	var ra: float = ks[0] * maxf(e_step[thru.x], 1.0)
	var rb: float = ks[1] * maxf(e_step[thru.y], 1.0)
	var g_in: float = (y0 - ys[0]) / ra  # chord grades: is there a break worth smoothing?
	var g_out: float = (ys[1] - y0) / rb
	if absf(g_out - g_in) < VC_MIN_BREAK:
		return
	var span: float = ra + rb
	var m0: float = -gs[0] * span  # Hermite tangents in curve units (s from thru.x end to thru.y end)
	var m1: float = gs[1] * span
	for side: int in 2:
		var t: int = thru.x if side == 0 else thru.y
		var pts: PackedVector3Array = e_pts[t]
		var step_d: float = maxf(e_step[t], 1.0)
		var at_a: bool = e_a[t] == n_i
		for k: int in ks[side] + 1:
			var j: int = k if at_a else pts.size() - 1 - k
			var u: float = ((ra - k * step_d) if side == 0 else (ra + k * step_d)) / span
			var p: Vector3 = pts[j]
			p.y = _hermite(ys[0], m0, ys[1], m1, u)
			pts[j] = p
		e_pts[t] = pts
	var nv: Vector3 = nodes[n_i]
	nv.y = _hermite(ys[0], m0, ys[1], m1, ra / span)
	nodes[n_i] = nv


static func _hermite(y0: float, m0: float, y1: float, m1: float, u: float) -> float:
	var u2: float = u * u
	var u3: float = u2 * u
	return (2.0 * u3 - 3.0 * u2 + 1.0) * y0 + (u3 - 2.0 * u2 + u) * m0 + (-2.0 * u3 + 3.0 * u2) * y1 + (u3 - u2) * m1


## OSM gores: an arm leaving within ~35 deg of the through road overlaps its lanes for tens of metres. Lay it on the
## through road's surface (height and cross-fall at its lateral offset) until the two slabs part, then blend back to its
## own profile over 60 m, so the overlapping slabs are one surface and a car cannot ride up a climbing ramp.
const GORE_OVERLAP: float = 14.0  ## lock a side arm whose slab overlaps the through road further out than this (m)


static func _lock_gores() -> void:
	if not OsmWorld.enabled:
		return
	for n_i: int in nodes.size():
		var ids: PackedInt32Array = node_edges[n_i]
		if ids.size() < 3:
			continue
		var thru: Vector2i = _through_arms(n_i)
		if thru.x < 0:
			continue
		for e: int in ids:
			if e == thru.x or e == thru.y:
				continue
			var de: Vector3 = _arm_out(e, n_i)
			for t: int in [thru.x, thru.y]:
				# Lock while the two slabs overlap past the junction pad: a fixed 35 deg missed two 12 m roads meeting at
				# 38 deg, still overlapping 19 m out (0.5 m apart there: the body hit the carriageway's edge).
				var dd: float = de.dot(_arm_out(t, n_i))
				var sin_t: float = sqrt(maxf(1.0 - dd * dd, 0.0))
				if dd > 0.82 or (dd > 0.0 and (e_width[t] + e_width[e]) * 0.5 > GORE_OVERLAP * sin_t):
					# The minor road follows the major one: a 16 m carriageway locked onto a 6 m lane picked as "through" was
					# dragged off its bridge approach to the lane's valley floor (a 31 % ramp).
					if e_width[e] > e_width[t] * 1.5:
						_lock_arm(t, e, n_i)
					else:
						_lock_arm(e, t, n_i)
					break
	for n_i: int in nodes.size():
		if node_edges[n_i].size() < 3:
			continue
		var thru: Vector2i = _through_arms(n_i)
		if thru.x < 0:
			continue
		for e: int in node_edges[n_i]:
			# A divided carriageway's slab already stops at its twin's (e_cap): capping it under the twin dragged a climbing
			# carriageway 1.5 m down into a 36 % wall.
			if e != thru.x and e != thru.y and e_elev[e] == 0 and not divided(e):
				_cap_under(e, thru.x, n_i)
				_cap_under(e, thru.y, n_i)


## A side arm's slab overlaps the through road's out to the through road's edge (further when they run alongside). A
## median U-turn crossover climbing to the other carriageway stood 0.3 m above the inner lane it still overlapped (a 3 m/s
## jolt at 215 km/h). Wherever the arm's slab overlaps t's, keep it from rising above t's surface.
static func _cap_under(e: int, t: int, node: int) -> void:
	if e_width[e] > e_width[t] * 1.5:
		return  # a carriageway is not pressed under a lane beside it (a 32 % step on a bridge approach)
	var pe: PackedVector3Array = e_pts[e]
	var pt: PackedVector3Array = e_pts[t]
	var ne: int = pe.size()
	var nt: int = pt.size()
	var e_out: bool = e_a[e] == node
	var t_out: bool = e_a[t] == node
	var bt: PackedFloat32Array = e_bank[t]
	var be: PackedFloat32Array = e_bank[e]
	var j: int = 0
	for k: int in ne:
		var ie: int = k if e_out else ne - 1 - k
		var p: Vector3 = pe[ie]
		while j + 1 < nt:
			var a0: Vector3 = pt[j if t_out else nt - 1 - j]
			var a1: Vector3 = pt[j + 1 if t_out else nt - 2 - j]
			if Vector2(a1.x - p.x, a1.z - p.z).length_squared() < Vector2(a0.x - p.x, a0.z - p.z).length_squared():
				j += 1
			else:
				break
		if j >= nt - 1:
			break
		var it: int = j if t_out else nt - 1 - j
		var q: Vector3 = pt[it]
		var tt: Vector3 = tangent(t, it)
		var rt: Vector3 = tt.cross(Vector3.UP).normalized()
		var lat_s: float = (p - q).dot(rt)
		var lat: float = absf(lat_s)
		var along_out: float = (p - q).dot(tt) * (1.0 if t_out else -1.0)
		if j == 0 and along_out < 0.0:
			continue  # behind the node, past t's end: t has no slab there to overlap (dragged a bridge approach 1.7 m down)
		# Overlap reach: t's paved edge on that side plus e's half width as far as e runs alongside t.
		var te: Vector3 = tangent(e, ie)
		var par: float = absf(Vector2(te.x, te.z).normalized().dot(Vector2(tt.x, tt.z).normalized()))
		var reach: float = side_hw(t, it, signf(lat_s), e_width[t] * 0.5) + 1.15 + e_width[e] * 0.5 * par + 0.5
		if lat > reach + 10.0:
			break
		var txz := Vector2(tt.x, tt.z)
		var lxz: float = maxf(txz.length(), 1e-3)
		var along: float = Vector2(p.x - q.x, p.z - q.z).dot(txz / lxz)
		# 3 cm under t's surface: coplanar slabs with different tessellation took turns on top (3 cm ripples every 4 m).
		var ty: float = q.y + along * tt.y / lxz + lat_s * tan(bt[it] if not bt.is_empty() else 0.0) - 0.03
		# Ends stay on their nodes: fade out over the last 2 samples.
		var w: float = (1.0 - smoothstep(reach, reach + 4.0, lat)) * clampf((ne - 1 - k) / 2.0, 0.0, 1.0)
		# Only a lip: an arm 2 m over the road beside it is climbing to its own level (a ramp up to a bridge).
		w *= 1.0 - smoothstep(1.0, 2.0, p.y - ty)
		if k > 0 and w > 0.0:
			# Lower only where it runs alongside or sits in t's lanes: dragging a crossover's middle down to an unfitted
			# carriageway's shoulder sank the other carriageway's junction pad 0.5 m into its outer lane.
			var lanes: float = side_hw(t, it, signf(lat_s), e_width[t] * 0.5)
			if p.y > ty and (par > 0.6 or lat <= lanes):
				p.y = lerpf(p.y, ty, w)
				pe[ie] = p
			if not be.is_empty():
				# And its tilt: a crossover lying flat across a 3.5 % carriageway stood 0.13 m proud at its edge.
				var gv: Vector2 = txz / lxz * (tt.y / lxz) + Vector2(rt.x, rt.z) * tan(bt[it] if not bt.is_empty() else 0.0)
				var rte: Vector3 = te.cross(Vector3.UP).normalized()
				be[ie] = lerpf(be[ie], atan(gv.dot(Vector2(rte.x, rte.z))), w)
	e_pts[e] = pe
	e_bank[e] = be


static func _lock_arm(e: int, t: int, node: int) -> void:
	var pe: PackedVector3Array = e_pts[e]
	var pt: PackedVector3Array = e_pts[t]
	var ne: int = pe.size()
	var nt: int = pt.size()
	var e_out: bool = e_a[e] == node  # stored order runs away from the node
	var t_out: bool = e_a[t] == node
	var reach: float = e_width[t] * 0.5 + e_width[e] * 0.5 + 2.3
	var be: PackedFloat32Array = e_bank[e]
	var bt: PackedFloat32Array = e_bank[t]
	var orig := pe.duplicate()
	var orig_b := be.duplicate()
	var j: int = 0
	var last: int = -1
	var limit: int = ne / 2
	for k: int in limit:
		var ie: int = k if e_out else ne - 1 - k
		var p: Vector3 = pe[ie]
		while j + 1 < nt:
			var a0: Vector3 = pt[j if t_out else nt - 1 - j]
			var a1: Vector3 = pt[j + 1 if t_out else nt - 2 - j]
			if Vector2(a1.x - p.x, a1.z - p.z).length_squared() < Vector2(a0.x - p.x, a0.z - p.z).length_squared():
				j += 1
			else:
				break
		var it: int = j if t_out else nt - 1 - j
		var q: Vector3 = pt[it]
		var tt: Vector3 = tangent(t, it)
		var rt: Vector3 = tt.cross(Vector3.UP).normalized()
		var lat: float = (p - q).dot(rt)
		if absf(lat) > reach or j >= nt - 2:
			break
		# Lock only while the slabs overlap: a carriageway capped at its seam beside t no longer does, and locking on
		# dragged it off its bridge approach down to t's valley profile (a 1.5 m step where the lock ended).
		var re: Vector3 = tangent(e, ie).cross(Vector3.UP).normalized()
		var ext_e: float = side_hw(e, ie, signf((q - p).dot(re)), e_width[e] * 0.5)
		var ext_t: float = side_hw(t, it, signf(lat), e_width[t] * 0.5)
		if k > 0 and absf(lat) > ext_e + ext_t + 2.3:  # + both shoulders: the old reach when neither side is capped
			break
		# Height alongside p, not at the nearest sample: up to half a step away on a 10 % grade that left a 0.27 m ridge.
		var txz := Vector2(tt.x, tt.z)
		var lxz: float = maxf(txz.length(), 1e-3)
		var along: float = Vector2(p.x - q.x, p.z - q.z).dot(txz / lxz)
		p.y = q.y + along * tt.y / lxz + lat * tan(bt[it])
		pe[ie] = p
		# Bank = the through surface's slope across this arm, grade included: copying the bank alone left a 0.28 m lip
		# where a 25 deg side road overlapped a sloping carriageway.
		var gv: Vector2 = txz / lxz * (tt.y / lxz) + Vector2(rt.x, rt.z) * tan(bt[it])
		var rte: Vector3 = tangent(e, ie).cross(Vector3.UP).normalized()
		be[ie] = atan(gv.dot(Vector2(rte.x, rte.z)))
		last = k
	if last < 0:
		return
	var span: int = mini(15, ne - 1 - last - 4)
	var ie_l: int = last if e_out else ne - 1 - last
	var dy: float = pe[ie_l].y - orig[ie_l].y
	var db: float = be[ie_l] - orig_b[ie_l]
	for k: int in range(1, maxi(span, 0) + 1):
		var ie: int = last + k if e_out else ne - 1 - last - k
		var w: float = 1.0 - smoothstep(0.0, 1.0, float(k) / float(span + 1))
		var p: Vector3 = orig[ie]
		p.y += dy * w
		pe[ie] = p
		be[ie] = orig_b[ie] + db * w
	e_pts[e] = pe
	e_bank[e] = be


## The pair of arms at a node that carry straight on (most opposite, higher road class preferred).
static func _through_arms(node: int) -> Vector2i:
	var rank: PackedInt32Array = [3, 1, 1, 1, 2, 1]
	var ids: PackedInt32Array = node_edges[node]
	var best := Vector2i(-1, -1)
	var best_score: float = 1e9
	for a: int in ids.size():
		var da: Vector3 = _arm_out(ids[a], node)
		for b: int in range(a + 1, ids.size()):
			var score: float = da.dot(_arm_out(ids[b], node)) - float(rank[clampi(e_type[ids[a]], 0, 5)] + rank[clampi(e_type[ids[b]], 0, 5)]) * 0.05
			if score < best_score:
				best_score = score
				best = Vector2i(ids[a], ids[b])
	return best


static func _build_fine() -> void:
	_fine = {}
	if not OsmWorld.enabled:
		return
	for e: int in e_pts.size():
		var pts: PackedVector3Array = e_pts[e]
		for i: int in pts.size():
			var k := Vector2i(floori(pts[i].x / FINE), floori(pts[i].z / FINE))
			if not _fine.has(k):
				_fine[k] = PackedInt64Array()
			_fine[k].append((e << 16) | i)


## True when (wx, wz) lies on the pavement (+ margin) of a road other than own_edge whose surface is within 2.5 m of y.
static func on_other_road(wx: float, wz: float, y: float, own_edge: int, margin: float) -> bool:
	var cx: int = floori(wx / FINE)
	var cz: int = floori(wz / FINE)
	for dz: int in range(-1, 2):
		for dx: int in range(-1, 2):
			for code: int in _fine.get(Vector2i(cx + dx, cz + dz), PackedInt64Array()):
				var e: int = code >> 16
				if e == own_edge:
					continue
				var p: Vector3 = e_pts[e][code & 0xFFFF]
				if absf(p.y - y) > 2.5:
					continue
				var r: float = e_width[e] * 0.5 + margin + e_step[e] * 0.5
				if (wx - p.x) * (wx - p.x) + (wz - p.z) * (wz - p.z) < r * r:
					return true
	return false


static func _arm_out(edge: int, node: int) -> Vector3:
	var pts: PackedVector3Array = e_pts[edge]
	var d: Vector3 = pts[mini(4, pts.size() - 1)] - pts[0] if e_a[edge] == node else pts[maxi(pts.size() - 5, 0)] - pts[pts.size() - 1]
	d.y = 0.0
	return d.normalized() if d.length_squared() > 1e-4 else Vector3.FORWARD


static func _bend_pair(node: int, ea: int, eb: int, count: int) -> bool:
	var pa: PackedVector3Array = e_pts[ea]
	var pb: PackedVector3Array = e_pts[eb]
	if count < 2 or pa.size() <= count + 1 or pb.size() <= count + 1:
		return false
	var a_start: bool = e_a[ea] == node
	var b_start: bool = e_a[eb] == node
	var ia: int = count if a_start else pa.size() - 1 - count
	var ib: int = count if b_start else pb.size() - 1 - count
	var p0: Vector3 = pa[ia]
	var p3: Vector3 = pb[ib]
	var tin: Vector3 = (pa[ia - 1] - pa[ia]) if a_start else (pa[ia + 1] - pa[ia])
	var tout: Vector3 = (pb[ib + 1] - pb[ib]) if b_start else (pb[ib - 1] - pb[ib])
	tin.y = 0.0
	tout.y = 0.0
	if tin.length_squared() < 1e-6 or tout.length_squared() < 1e-6:
		return false
	tin = tin.normalized()
	tout = tout.normalized()
	var handle: float = p0.distance_to(p3) * 0.28
	var c1: Vector3 = p0 + tin * handle
	var c2: Vector3 = p3 - tout * handle
	c1.y = lerpf(p0.y, p3.y, 0.35)
	c2.y = lerpf(p0.y, p3.y, 0.65)
	for i: int in count + 1:
		var t_a: float = 0.5 * float(count - i) / float(count) if a_start else 0.5 * float(i) / float(count)
		var idx_a: int = i if a_start else pa.size() - 1 - count + i
		pa[idx_a] = _bez(p0, c1, c2, p3, t_a)
		var t_b: float = 0.5 + 0.5 * float(i) / float(count) if b_start else 1.0 - 0.5 * float(i) / float(count)
		var idx_b: int = i if b_start else pb.size() - 1 - count + i
		pb[idx_b] = _bez(p0, c1, c2, p3, t_b)
	var mid: Vector3 = _bez(p0, c1, c2, p3, 0.5)
	pa[0 if a_start else pa.size() - 1] = mid
	pb[0 if b_start else pb.size() - 1] = mid
	nodes[node] = mid
	e_pts[ea] = pa
	e_pts[eb] = pb
	return true


static func _bez(p0: Vector3, c1: Vector3, c2: Vector3, p3: Vector3, t: float) -> Vector3:
	var u: float = 1.0 - t
	return p0 * (u * u * u) + c1 * (3.0 * u * u * t) + c2 * (3.0 * u * t * t) + p3 * (t * t * t)


static func _drag_endpoint(edge: int, node: int, target: Vector3) -> void:
	var pts: PackedVector3Array = e_pts[edge]
	if pts.size() < 2:
		return
	var at_a: bool = e_a[edge] == node
	var end_i: int = 0 if at_a else pts.size() - 1
	var shift: Vector3 = target - pts[end_i]
	if shift.length_squared() < 1e-4:
		return
	var blend: int = mini(48, pts.size() - 1)
	for i: int in blend + 1:
		var idx: int = i if at_a else pts.size() - 1 - i
		pts[idx] = pts[idx] + shift * (1.0 - float(i) / float(blend))
	pts[end_i] = target
	e_pts[edge] = pts


## Drops short reversals (a point that doubles back within 18 m). The bake leaves a few
## of these where a node sits just off the last straight sample; they kink the collider.
static func _despike(pts: PackedVector3Array) -> PackedVector3Array:
	if pts.size() < 4:
		return pts
	var out := PackedVector3Array()
	out.append(pts[0])
	for i: int in range(1, pts.size() - 1):
		var a: Vector3 = out[out.size() - 1]
		var b: Vector3 = pts[i]
		var c: Vector3 = pts[i + 1]
		var v1 := Vector2(b.x - a.x, b.z - a.z)
		var v2 := Vector2(c.x - b.x, c.z - b.z)
		var l1: float = v1.length()
		var l2: float = v2.length()
		if l1 > 0.05 and l2 > 0.05 and l1 < 18.0 and l2 < 18.0 and v1.dot(v2) < 0.0:
			continue
		out.append(b)
	out.append(pts[pts.size() - 1])
	return out if out.size() >= 2 else pts


## Centripetal Catmull-Rom through all control points, `sub` pieces per span.
static func spline(ctrl: PackedVector3Array, sub: int) -> PackedVector3Array:
	var n: int = ctrl.size()
	var out := PackedVector3Array()
	if n < 3:
		return ctrl
	for i: int in n - 1:
		var p1: Vector3 = ctrl[i]
		var p2: Vector3 = ctrl[i + 1]
		var p0: Vector3 = ctrl[i - 1] if i > 0 else p1 * 2.0 - p2
		var p3: Vector3 = ctrl[i + 2] if i < n - 2 else p2 * 2.0 - p1
		var t1: float = sqrt(p0.distance_to(p1))
		var t2: float = t1 + sqrt(p1.distance_to(p2))
		var t3: float = t2 + sqrt(p2.distance_to(p3))
		for k: int in sub:
			var t: float = lerpf(t1, t2, float(k) / sub)
			var a1: Vector3 = p0.lerp(p1, t / t1) if t1 > 0.0 else p1
			var a2: Vector3 = p1.lerp(p2, (t - t1) / (t2 - t1))
			var a3: Vector3 = p2.lerp(p3, (t - t2) / (t3 - t2)) if t3 > t2 else p2
			var b1: Vector3 = a1.lerp(a2, t / t2)
			var b2: Vector3 = a2.lerp(a3, (t - t1) / (t3 - t1))
			out.append(b1.lerp(b2, (t - t1) / (t2 - t1)))
	out.append(ctrl[n - 1])
	return out


## Uniform arc-length resampling; first and last points are kept exactly.
static func resample(pts: PackedVector3Array, step: float) -> PackedVector3Array:
	var total: float = 0.0
	for i: int in pts.size() - 1:
		total += pts[i].distance_to(pts[i + 1])
	var count: int = maxi(roundi(total / step), 1)
	var ds: float = total / count
	var out := PackedVector3Array([pts[0]])
	var seg: int = 0
	var seg_start: float = 0.0
	var seg_len: float = pts[0].distance_to(pts[1])
	for k: int in range(1, count):
		var s: float = k * ds
		while s > seg_start + seg_len and seg < pts.size() - 2:
			seg_start += seg_len
			seg += 1
			seg_len = pts[seg].distance_to(pts[seg + 1])
		out.append(pts[seg].lerp(pts[seg + 1], (s - seg_start) / maxf(seg_len, 1e-6)))
	out.append(pts[pts.size() - 1])
	return out


static func _index_edge(id: int, dense: PackedVector3Array) -> void:
	var open: Dictionary[Vector2i, int] = {}
	for i: int in dense.size() + 1:
		var now: Dictionary[Vector2i, bool] = {}
		if i < dense.size():
			var p: Vector3 = dense[i]
			for tz: int in range(floori((p.z - MARGIN) / TILE), floori((p.z + MARGIN) / TILE) + 1):
				for tx: int in range(floori((p.x - MARGIN) / TILE), floori((p.x + MARGIN) / TILE) + 1):
					now[Vector2i(tx, tz)] = true
					if not open.has(Vector2i(tx, tz)):
						open[Vector2i(tx, tz)] = i
		for key: Vector2i in open.keys():
			if not now.has(key):
				if not _index.has(key):
					_index[key] = []
				_index[key].append(Vector3i(id, open[key], i - 1))
				open.erase(key)


## Runs of dense points inside tile (tx, tz) grown by MARGIN: [Vector3i(edge, first, last)].
static func runs_in_tile(tx: int, tz: int) -> Array:
	return _index.get(Vector2i(tx, tz), [])


static func tangent(edge: int, i: int) -> Vector3:
	var pts: PackedVector3Array = e_pts[edge]
	return (pts[mini(i + 1, pts.size() - 1)] - pts[maxi(i - 1, 0)]).normalized()


static func bank(edge: int, i: int) -> float:
	if edge < 0 or edge >= e_bank.size():
		return 0.0
	var b: PackedFloat32Array = e_bank[edge]
	return b[clampi(i, 0, b.size() - 1)] if not b.is_empty() else 0.0


## Right-of-travel vector (includes superelevation roll when banked).
static func right(edge: int, i: int) -> Vector3:
	var rt: Vector3 = tangent(edge, i).cross(Vector3.UP).normalized()
	var b: float = bank(edge, i)
	if absf(b) > 1e-5:
		rt = (rt * cos(b) + Vector3.UP * sin(b)).normalized()
	return rt


## Lateral offset (m, + = right of travel) to the middle of a driving lane.
## `at` picks the local carriageway width where a parallel OSM way narrows the slab; `dir` is the travel direction along the edge.
static func lane_offset(edge: int, at: int = -1, dir: int = 1) -> float:
	var w: float = e_width[edge]
	var off: float = 0.0
	match e_type[edge]:
		HIGHWAY:
			off = w * 0.293  # center of outer right lane (6.45 m of 22)
		COUNTRY:
			off = w * 0.23
		MOUNTAIN:
			off = w * 0.223
		CITY:
			off = w * 0.22
		RURAL:
			off = w * 0.218
	if OsmWorld.enabled and edge >= 0 and edge < e_cap.size() and not e_cap[edge].is_empty():
		# A parallel carriageway narrows only the side facing it. Clamp the line 2.2 m inside both paved
		# edges, plus half the narrowing so the car keeps well clear of the gap between the twins.
		# The cap tapers, so the line drifts and never jumps.
		var idx: int = at if at >= 0 else e_cap[edge].size() / 2
		var hw: float = w * 0.5
		var l_hw: float = side_hw(edge, idx, -float(dir), hw)
		var r_hw: float = side_hw(edge, idx, float(dir), hw)
		var lo: float = -(l_hw - 2.2 - (hw - l_hw) * 0.5)
		var hi: float = r_hw - 2.2 - (hw - r_hw) * 0.5
		off = clampf(off, lo, hi) if lo <= hi else (lo + hi) * 0.5
	return off


## Usable half-width on one side (+1 = right of the edge tangent): hw, or the carriageway cap on the side facing the twin.
static func side_hw(edge: int, i: int, side: float, hw: float) -> float:
	var c: float = slab_cap(edge, i)
	return minf(hw, c) if c < hw and neighbor_side(edge, i) * side > 0.0 else hw


## Slab half-width at a sample. 1e6 means the full paved width (no parallel carriageway).
static func slab_cap(edge: int, i: int) -> float:
	if edge < 0 or edge >= e_cap.size() or e_cap[edge].is_empty():
		return 1.0e6
	var c: PackedFloat32Array = e_cap[edge]
	return c[clampi(i, 0, c.size() - 1)]


## +1 when the nearest parallel carriageway is to the right of travel, -1 to the left, 0 if none.
static func neighbor_side(edge: int, i: int) -> float:
	if edge < 0 or edge >= e_side.size() or e_side[edge].is_empty():
		return 0.0
	var s: PackedFloat32Array = e_side[edge]
	return s[clampi(i, 0, s.size() - 1)]


## True when a parallel way owns the other half, so a centre median would stand in a lane.
static func divided(edge: int) -> bool:
	if edge < 0 or edge >= e_cap.size() or edge >= e_width.size():
		return false
	var hw: float = e_width[edge] * 0.5 - 0.4
	var n: int = 0
	for v: float in e_cap[edge]:
		if v < hw:
			n += 1
	return n > 8


## Keep each OSM carriageway's collider on its own side of the gap. Ways that share a node
## are junctions (already inset), except along the run far from that node.
## XZ distance from p to the polyline segments either side of sample i.
static func _seg_dist_xz(p: Vector3, pts: PackedVector3Array, i: int) -> float:
	var best: float = Vector2(pts[i].x - p.x, pts[i].z - p.z).length()
	for j: int in [i - 1, i + 1]:
		if j < 0 or j >= pts.size():
			continue
		var a := Vector2(pts[i].x, pts[i].z)
		var ab := Vector2(pts[j].x, pts[j].z) - a
		var l2: float = ab.length_squared()
		if l2 < 1e-6:
			continue
		var t: float = clampf((Vector2(p.x, p.z) - a).dot(ab) / l2, 0.0, 1.0)
		best = minf(best, (a + ab * t - Vector2(p.x, p.z)).length())
	return best


## Dual carriageways are separate OSM ways, each surveyed and smoothed on its own: across a flat median one side sat
## a metre or more over the other. Each motorway / trunk carriageway (the classes OSM splits into twins; town streets
## here are all single 6 m ways) moves halfway to its parallel twin (same class, similar width,
## beside it within TWIN_LAT), the offset ramped in and out over TWIN_FADE along the road and faded out over TWIN_FADE into
## any junction. Continuation nodes move with the average of their two edges, so chains stay joined.
## A lesser road whose strip overlaps a motorway / trunk road beside it (a town street drawn along the motorway, ~1 m
## lower: the car drove into the motorway slab and ended up under it) takes that road's height instead.
const TWIN_LAT: float = 30.0
const TWIN_GAP: float = 40.0  # unpaired stretch this short inside a run keeps the offset
const TWIN_SMOOTH: float = 25.0
const TWIN_FADE: float = 60.0
const TWIN_DY: float = 3.0  # wider gaps are carriageways terraced into a hillside on purpose; leave them
const OVER_DY: float = 4.0  # a lesser ground road overlapping a greater one this close in height takes its height
const OVER_WALK: float = 2.5  # RoadMesher.SIDEWALK; naming RoadMesher here ran its static init mid-load (half-built profiles)
const OVER_FADE: float = 4.0  # an overlap reaches into the gore by its junction; a 30 m fade there undid it
const OVER_SINK: float = 0.04  # ... this much under it, so the two surfaces never z-fight where both are drawn
const TWIN_EVERY: int = 4  # check every 4th sample (~8-16 m); the offset is smoothed over 80 m anyway


static func _twin_rank(e: int) -> int:
	return 2 if e_type[e] == HIGHWAY else (1 if e_type[e] == COUNTRY else 0)


static func _level_twins(over_pass: bool) -> void:
	if not OsmWorld.enabled:
		return
	var t0: int = Time.get_ticks_msec()
	var ok := PackedByteArray()
	ok.resize(e_pts.size())
	var lo := PackedVector2Array()
	var hi := PackedVector2Array()
	lo.resize(e_pts.size())
	hi.resize(e_pts.size())
	const CELL: float = 32.0  # >= TWIN_LAT: a twin sample lies in this sample's cell or a neighbour
	var grid: Dictionary[Vector2i, Array] = {}
	var dir := PackedVector2Array()
	dir.resize(e_pts.size())
	for e: int in e_pts.size():
		var pts: PackedVector3Array = e_pts[e]
		if e_elev[e] != 0 or e_kind[e] == KIND_TUNNEL or (e_type[e] == RAMP and not over_pass) or pts.size() < 4:
			continue
		ok[e] = 1  # a ramp is never a twin, but where it overlaps the motorway it sits under that surface
		if _twin_rank(e) == 0:
			continue  # town / rural / mountain roads only ever move (onto a road they overlap); nothing moves onto them
		var a := Vector2(1e9, 1e9)
		var b := Vector2(-1e9, -1e9)
		for q: Vector3 in pts:
			a = a.min(Vector2(q.x, q.z))
			b = b.max(Vector2(q.x, q.z))
		lo[e] = a
		hi[e] = b
		dir[e] = Vector2(pts[pts.size() - 1].x - pts[0].x, pts[pts.size() - 1].z - pts[0].z).normalized()
		for i: int in range(0, pts.size(), maxi(1, floori(16.0 / maxf(e_step[e], 0.5)))):
			var key := Vector2i(floori(pts[i].x / CELL), floori(pts[i].z / CELL))
			if not grid.has(key):
				grid[key] = []
			var arr: Array = grid[key]  # shared, appended in place
			if arr.is_empty() or arr[arr.size() - 1] != e:
				arr.append(e)
	var hot: Dictionary[Vector2i, bool] = {}  # cells with a rank-1+ road in them or a neighbour: the only ones worth a look
	for key: Vector2i in grid:
		for dz: int in range(-1, 2):
			for dx: int in range(-1, 2):
				hot[key + Vector2i(dx, dz)] = true
	var delta: Array[PackedFloat32Array] = []
	delta.resize(e_pts.size())
	var hist := PackedInt32Array([0, 0, 0, 0])
	var worst := Vector4(0.0, 0.0, 0.0, 0.0)  # gap, x, z, lat of the widest gap (printed for a look in game)
	var n_over: int = 0
	for e: int in e_pts.size():
		if ok[e] == 0 or (_twin_rank(e) == 2 if over_pass else _twin_rank(e) == 0):
			continue
		var pts: PackedVector3Array = e_pts[e]
		var n: int = pts.size()
		var partners: Dictionary[int, bool] = {}
		var seen_c: Dictionary[Vector2i, bool] = {}
		for i: int in range(0, n, maxi(1, floori(16.0 / maxf(e_step[e], 0.5)))):
			var c0 := Vector2i(floori(pts[i].x / CELL), floori(pts[i].z / CELL))
			if seen_c.has(c0) or not hot.has(c0):
				continue
			seen_c[c0] = true
			for dz: int in range(-1, 2):
				for dx: int in range(-1, 2):
					for o: int in grid.get(c0 + Vector2i(dx, dz), []):
						if o == e or partners.has(o):
							continue
						var twin: bool = e_type[o] == e_type[e] and absf(dir[e].dot(dir[o])) >= 0.7 and e_width[o] >= e_width[e] * 0.5 and e_width[o] <= e_width[e] * 2.0
						if (_twin_rank(o) > _twin_rank(e)) if over_pass else twin:
							partners[o] = true
		if partners.is_empty():
			continue
		var d := PackedFloat32Array()
		d.resize(n)
		var best := PackedFloat32Array()
		best.resize(n)
		best.fill(1e9)
		var ov := PackedByteArray()  # 1: sample follows an overlapping greater road, not a twin
		ov.resize(n)
		var paired: int = 0
		for o: int in partners:
			var po: PackedVector3Array = e_pts[o]
			var over: bool = _twin_rank(o) > _twin_rank(e)
			var lat_max: float = TWIN_LAT
			if over:  # paved (and sidewalk) strips overlapping in plan
				lat_max = (e_width[e] + e_width[o]) * 0.5 + (OVER_WALK if e_type[e] == CITY else 0.0)
			var j: int = -1
			for i: int in range(0, n, TWIN_EVERY):
				var p: Vector3 = pts[i]
				if p.x < lo[o].x - TWIN_LAT or p.x > hi[o].x + TWIN_LAT or p.z < lo[o].y - TWIN_LAT or p.z > hi[o].y + TWIN_LAT:
					continue
				var p2 := Vector2(p.x, p.z)
				if j < 0:
					var bd: float = 1e18
					for k: int in range(0, po.size(), 4):
						var dd: float = p2.distance_squared_to(Vector2(po[k].x, po[k].z))
						if dd < bd:
							bd = dd
							j = k
				else:
					while j + 1 < po.size() and p2.distance_squared_to(Vector2(po[j + 1].x, po[j + 1].z)) < p2.distance_squared_to(Vector2(po[j].x, po[j].z)):
						j += 1
					while j > 0 and p2.distance_squared_to(Vector2(po[j - 1].x, po[j - 1].z)) < p2.distance_squared_to(Vector2(po[j].x, po[j].z)):
						j -= 1
				var q: Vector3 = po[j]
				var off := Vector2(q.x - p.x, q.z - p.z)
				if off.length_squared() > lat_max * lat_max or absf(q.y - p.y) > (OVER_DY if over else TWIN_DY):
					continue
				var t3: Vector3 = tangent(e, i)
				var f2 := Vector2(t3.x, t3.z).normalized()
				var lat: float = absf(off.cross(f2))
				if absf(off.dot(f2)) > e_step[o] + 0.5 or (lat < 1.0 and not over) or lat >= best[i]:
					continue
				var to3: Vector3 = tangent(o, j)
				# A ramp meets the motorway at a shared node and overlaps it through the gore: that is exactly where it must
				# sit under the motorway (it stood 5-10 cm proud and lifted wheels at 195 km/h), so only twins skip it.
				if absf(f2.dot(Vector2(to3.x, to3.z).normalized())) < 0.94 or (not over and _junction_neighbour(e, o, p)):
					continue
				best[i] = lat
				if over:
					# The greater road's surface where this sample lies: its centreline plus cross-fall to this side.
					var rt_o := Vector2(-to3.z, to3.x).normalized()
					var lat_o: float = clampf(-off.dot(rt_o), -e_width[o] * 0.5, e_width[o] * 0.5)
					d[i] = q.y + lat_o * tan(bank(o, j)) - p.y - OVER_SINK
				else:
					d[i] = (q.y - p.y) * 0.5
				ov[i] = 1 if over else 0
				if over:
					n_over += 1
				elif absf(q.y - p.y) > worst.x:
					worst = Vector4(absf(q.y - p.y), p.x, p.z, lat)
		for i: int in range(0, n, TWIN_EVERY):
			if best[i] < 1e9:
				paired += 1
				if ov[i] == 1:
					continue
				hist[clampi(int(absf(d[i]) * 2.0 / 0.5) if absf(d[i]) * 2.0 < 1.0 else (2 if absf(d[i]) * 2.0 < 2.0 else 3), 0, 3)] += 1
		if paired < 2:
			continue
		# Full offset along each paired run (gaps up to TWIN_GAP bridged), ramping to 0 over TWIN_FADE outside it, then a
		# light smoothing. A box over +-40 m averaged a 20 m overlap with untouched road down to a few centimetres.
		var prev := PackedInt32Array()
		prev.resize(n)
		var last: int = -1
		for i: int in n:
			if i % TWIN_EVERY == 0 and best[i] < 1e9:
				last = i
			prev[i] = last
		var nxt: int = -1
		var out := PackedFloat32Array()
		out.resize(n)
		for i: int in range(n - 1, -1, -1):
			if i % TWIN_EVERY == 0 and best[i] < 1e9:
				nxt = i
			var pv: int = prev[i]
			if pv >= 0 and nxt >= 0 and (nxt - pv) * e_step[e] <= TWIN_GAP:
				out[i] = d[pv] if nxt == pv else lerpf(d[pv], d[nxt], float(i - pv) / float(nxt - pv))
			else:
				var da: float = (i - pv) * e_step[e] if pv >= 0 else 1e9
				var db: float = (nxt - i) * e_step[e] if nxt >= 0 else 1e9
				var src: int = pv if da <= db else nxt
				out[i] = d[src] * smoothstep(TWIN_FADE, 0.0, minf(da, db))
		delta[e] = _box_pinned(out, maxi(roundi((OVER_FADE if over_pass else TWIN_SMOOTH) / maxf(e_step[e], 0.5)), 1))
	# Each node moves by the mean offset of its leveled edges' ends, and every edge at it (leveled or not: a ramp at a
	# motorway merge) fades from that node offset, so a junction neither dips nor steps. Pinning junctions at 0 left a
	# 10 cm V-sag at a merge that kicked the car at 190 km/h. Nodes touching a bridge or tunnel stay put.
	var node_d := PackedFloat32Array()
	node_d.resize(nodes.size())
	for nd: int in nodes.size():
		var es: PackedInt32Array = node_edges[nd]
		var sum: float = 0.0
		var cnt: int = 0
		var fixed: bool = false
		for e: int in es:
			if e_elev[e] != 0 or e_kind[e] == KIND_TUNNEL or (over_pass and delta[e].is_empty() and _twin_rank(e) > 0):
				fixed = true  # (the overlap pass never moves a greater road, nor the junction it meets a lesser one at)
				break
			if not delta[e].is_empty():
				sum += delta[e][0] if e_a[e] == nd else delta[e][delta[e].size() - 1]
				cnt += 1
		if not fixed and cnt > 0:
			node_d[nd] = sum / cnt
	var moved: int = 0
	for e: int in e_pts.size():
		var d: PackedFloat32Array = delta[e]
		var na: int = e_a[e]
		var nb: int = e_b[e]
		if d.is_empty() and node_d[na] == 0.0 and node_d[nb] == 0.0:
			continue
		var pts: PackedVector3Array = e_pts[e]
		var n: int = pts.size()
		for i: int in n:
			var v: float = d[i] if not d.is_empty() else 0.0
			var sa: float = i * e_step[e]
			var sb: float = (n - 1 - i) * e_step[e]
			# Node offsets run straight end to end; the edge's own offset fades in TWIN_FADE from each end (short edges:
			# the far end's fade must not move the near end off its node).
			var base: float = lerpf(node_d[na], node_d[nb], sa / maxf(sa + sb, 1e-3))
			v = base + (v - base) * clampf(minf(sa, sb) / (OVER_FADE if over_pass else TWIN_FADE), 0.0, 1.0)
			var q: Vector3 = pts[i]
			q.y += v
			pts[i] = q
		e_pts[e] = pts
		moved += 1
	for nd: int in nodes.size():
		var np: Vector3 = nodes[nd]  # nodes[nd].y += ... does not write back into a static packed array
		np.y += node_d[nd]
		nodes[nd] = np
	# ponytail: ~2 s of boot on the cruise map; cache RoadGraph's processed arrays (like T3dBridge's ground) if boot drags.
	print("TWINS pass %d: %d overlap samples (lesser road onto the greater); %d edges leveled; twin height gap 0-0.5 m %d, 0.5-1 %d, 1-2 %d, 2+ %d samples (widest %.1f m at %.0f,%.0f, %.0f m apart); %d ms" % [1 if over_pass else 0, n_over, moved, hist[0], hist[1], hist[2], hist[3], worst.x, worst.y, worst.z, worst.w, Time.get_ticks_msec() - t0])


static func _fit_carriageways() -> void:
	e_cap = []
	e_side = []
	if not OsmWorld.enabled or e_pts.is_empty():
		return
	const CELL: float = 24.0
	var buckets: Dictionary = {}
	for e: int in e_pts.size():
		var pts: PackedVector3Array = e_pts[e]
		for i: int in pts.size():
			var key := Vector2i(floori(pts[i].x / CELL), floori(pts[i].z / CELL))
			if not buckets.has(key):
				var fresh: Array[Vector2i] = []
				buckets[key] = fresh
			(buckets[key] as Array[Vector2i]).append(Vector2i(e, i))
	for e: int in e_pts.size():
		var pts: PackedVector3Array = e_pts[e]
		var raw := PackedFloat32Array()
		raw.resize(pts.size())
		raw.fill(1.0e6)
		var sides := PackedFloat32Array()
		sides.resize(pts.size())
		var ph: float = e_width[e] * 0.5
		for i: int in pts.size():
			var p: Vector3 = pts[i]
			var best: float = 1.0e6
			var best_lat: float = 0.0
			var fwd: Vector3 = tangent(e, i)
			var rt: Vector3 = fwd.cross(Vector3.UP)
			var cx: int = floori(p.x / CELL)
			var cz: int = floori(p.z / CELL)
			for dz: int in range(-1, 2):
				for dx: int in range(-1, 2):
					var key := Vector2i(cx + dx, cz + dz)
					if not buckets.has(key):
						continue
					for item: Vector2i in buckets[key]:
						if item.x == e:
							continue
						var oph: float = e_width[item.x] * 0.5
						# A ramp beside a motorway is not the other carriageway. Only a similar-width
						# twin whose pavement overlaps ours gets a split, so the slab is not stacked.
						if oph < ph * 0.55 or oph > ph * 1.8:
							continue
						var q: Vector3 = e_pts[item.x][item.y]
						if absf(q.y - p.y) > 4.0:
							continue  # a deck with room for a car under it; a twin only 2.4 m lower kept full width under this slab

						if _junction_neighbour(e, item.x, p):
							continue
						if absf(fwd.dot(tangent(item.x, item.y))) < 0.9:
							continue  # crossing or diverging arm, not a parallel carriageway
						# Distance to the twin's polyline, not its nearest sample: point spacing made the two sides disagree near
						# the threshold, so one slab was capped and its twin kept full width over the first one's lane.
						var dist: float = _seg_dist_xz(p, e_pts[item.x], item.y)
						# Beside us, not ahead: the same road resuming 6 m on past a short bridge capped this end to 2.9 m and
						# left a 3 m hole beside the bridge joint.
						if absf((q - p).dot(rt)) < 0.7 * Vector2(q.x - p.x, q.z - p.z).length():
							continue
						if dist > 1.2 and ph + oph - dist > 0.5 and dist < best:
							best = dist
							best_lat = (q - p).dot(rt)
			if best < 1.0e5:
				raw[i] = maxf(best * 0.5 - 0.2, 2.4)
				sides[i] = signf(best_lat)
		# Taper 1 m per 20 m: the slab edge and the lane line drift, never step, at speed.
		var taper: float = 0.05 * e_step[e]
		for i: int in range(1, raw.size()):
			raw[i] = minf(raw[i], raw[i - 1] + taper)
		for i: int in range(raw.size() - 2, -1, -1):
			raw[i] = minf(raw[i], raw[i + 1] + taper)
		# Tapered samples have no twin point of their own; they keep the side of the nearest one.
		for pass_i: int in 2:
			var carry: float = 0.0
			for k: int in raw.size():
				var i: int = k if pass_i == 0 else raw.size() - 1 - k
				if sides[i] != 0.0:
					carry = sides[i]
				elif raw[i] < 1.0e5:
					sides[i] = carry
		e_cap.append(raw)
		e_side.append(sides)
		# Twins banked about their own centrelines leave a step in the gap between them; keep them flat there.
		var bk: PackedFloat32Array = e_bank[e]
		if not bk.is_empty():
			for i: int in bk.size():
				bk[i] *= clampf((raw[i] - ph) / 6.0, 0.0, 1.0)
			e_bank[e] = bk


static func _junction_neighbour(e: int, other: int, p: Vector3) -> bool:
	var nodes_s: PackedInt32Array = PackedInt32Array()
	if e_a[e] == e_a[other] or e_a[e] == e_b[other]:
		nodes_s.append(e_a[e])
	if e_b[e] == e_a[other] or e_b[e] == e_b[other]:
		nodes_s.append(e_b[e])
	for n: int in nodes_s:
		if p.distance_squared_to(nodes[n]) < 28.0 * 28.0:
			return true
	return false


static func edge_length(edge: int) -> float:
	return e_step[edge] * (e_pts[edge].size() - 1)


## Position at distance `dist` along the edge (clamped).
static func sample(edge: int, dist: float) -> Vector3:
	var pts: PackedVector3Array = e_pts[edge]
	var f: float = clampf(dist / e_step[edge], 0.0, pts.size() - 1.0)
	var i: int = mini(int(f), pts.size() - 2)
	return pts[i].lerp(pts[i + 1], f - i)


## Nearest dense point: {pos, tangent, edge, i} or {} when nothing lies within max_dist.
static func nearest_point(w: Vector3, max_dist: float = 1e9) -> Dictionary:
	var best: float = max_dist * max_dist
	var be: int = -1
	var bi: int = 0
	var runs: Array = []
	var t := Vector2i(floori(w.x / TILE), floori(w.z / TILE))
	for dz: int in range(-1, 2):
		for dx: int in range(-1, 2):
			runs.append_array(_index.get(t + Vector2i(dx, dz), []))
	if runs.is_empty() or max_dist > TILE:
		runs = []
		for e: int in e_pts.size():
			runs.append(Vector3i(e, 0, e_pts[e].size() - 1))
	for r: Vector3i in runs:
		var pts: PackedVector3Array = e_pts[r.x]
		for i: int in range(r.y, r.z + 1):
			var d: float = pts[i].distance_squared_to(w)
			if d < best:
				best = d
				be = r.x
				bi = i
	if be < 0:
		return {}
	return {"pos": e_pts[be][bi], "tangent": tangent(be, bi), "edge": be, "i": bi}


static func total_km() -> float:
	var m: float = 0.0
	for e: int in e_pts.size():
		m += edge_length(e)
	return m / 1000.0


static func km_by_type() -> PackedFloat32Array:
	var km := PackedFloat32Array()
	km.resize(TYPE_NAMES.size())
	for e: int in e_pts.size():
		km[e_type[e]] += edge_length(e) / 1000.0
	return km


static func self_check() -> String:
	if e_pts.is_empty():
		return "no edges loaded"
	for e: int in e_pts.size():
		var pts: PackedVector3Array = e_pts[e]
		# Surveyed endpoints are rounded to 1 cm in the bake; the generator hits the node exactly.
		var end_tol: float = 0.03 if OsmWorld.enabled else 0.01
		if pts[0].distance_to(nodes[e_a[e]]) > end_tol or pts[pts.size() - 1].distance_to(nodes[e_b[e]]) > end_tol:
			return "edge %d does not end on its nodes" % e
		if e_type[e] < 0 or e_type[e] >= TYPE_NAMES.size():
			return "edge %d has an unknown type" % e
		# Real OSM approach ramps exceed the generator caps (worst baked chord is ~0.66).
		# 0.80 still rejects a broken vertical wall.
		var grade_cap: float = 0.80 if OsmWorld.enabled else MAX_GRADE[e_type[e]] + 0.01
		var max_dy: float = grade_cap * e_step[e]
		for i: int in pts.size() - 1:
			var d: float = pts[i].distance_to(pts[i + 1])
			if pts.size() == 2 and d < STEP:
				continue  # connector shorter than one sample
			# Euclidean gap can be under half a step where a hairpin folds inside one sample.
			# A gap over 1.5 steps is a broken resample.
			if d < 0.4 or d > STEP * 1.5:
				return "edge %d spacing %f at %d" % [e, d, i]
			if absf(pts[i + 1].y - pts[i].y) > max_dy:
				return "edge %d too steep at %d" % [e, i]
		for i: int in range(0, pts.size(), 7):
			var found: bool = false
			for r: Vector3i in runs_in_tile(floori(pts[i].x / TILE), floori(pts[i].z / TILE)):
				found = found or (r.x == e and i >= r.y and i <= r.z)
			if not found:
				return "edge %d point %d missing from the index" % [e, i]
	var np: Dictionary = nearest_point(e_pts[0][3] + Vector3(1.0, 5.0, 1.0), 50.0)
	if np.is_empty() or np["edge"] != 0:
		return "nearest_point failed"
	if total_km() < 100.0:
		return "network too short"
	if spawn_edge >= 0:
		for n: int in nodes.size():
			if node_edges[n].size() >= 3 and spawn_pos.distance_to(nodes[n]) < 200.0:
				return "spawn too close to junction node %d" % n
	return ""


## Small closed loops of ground road (turning loops, roundabouts drawn as ways): the 16 m ground grid cannot follow their
## middle, which sat as a 1.2 m pit the car dropped into when it cut the loop. Each gets a rim inset to the lane edge
## that RoadMesher fills as a grass island.
const ISLAND_PERIM: float = 110.0


static func _find_islands() -> void:
	if not OsmWorld.enabled:
		return
	var t0: int = Time.get_ticks_msec()
	var seen: Dictionary[String, bool] = {}
	for e0: int in e_pts.size():
		if e_elev[e0] != 0 or e_kind[e0] == KIND_TUNNEL or edge_length(e0) > ISLAND_PERIM:
			continue
		# Shortest way back from e0's far end to its start without e0 (<= 4 more edges): breadth first by edge count.
		var paths: Array = [[e0]]
		var found: Array = []
		for _depth: int in 5:
			var next: Array = []
			for path: Array in paths:
				var at: int = _path_end(path)
				if at == e_a[e0] and (path.size() > 1 or e_a[e0] == e_b[e0]):
					found = path
					break
				var used: float = 0.0
				for pe: int in path:
					used += edge_length(pe)
				for o: int in node_edges[at]:
					if path.has(o) or e_elev[o] != 0 or e_kind[o] == KIND_TUNNEL or used + edge_length(o) > ISLAND_PERIM:
						continue
					var np: Array = path.duplicate()
					np.append(o)
					next.append(np)
			if not found.is_empty() or next.is_empty():
				break
			paths = next
		if found.is_empty():
			continue
		var ids: Array = found.duplicate()
		ids.sort()
		var key: String = str(ids)
		if seen.has(key):
			continue
		seen[key] = true
		var rim: PackedVector3Array = _island_rim(found)
		if not rim.is_empty():
			islands.append(rim)
	print("ISLANDS %d small road loops filled in %d ms" % [islands.size(), Time.get_ticks_msec() - t0])


## Node a path of edges (starting with e_a of its first edge) has reached.
static func _path_end(path: Array) -> int:
	var at: int = e_a[path[0]]
	for pe: int in path:
		at = e_b[pe] if e_a[pe] == at else e_a[pe]
	return at


## The loop's samples in ring order, each moved in to its lane edge (banked height), or empty if the loop is not a
## clean ring: a road crossing its middle, a twisted shape, or too little room inside.
static func _island_rim(loop: Array) -> PackedVector3Array:
	var ring := PackedVector3Array()
	var ring_e := PackedInt32Array()
	var ring_i := PackedInt32Array()
	var at: int = e_a[loop[0]]
	for le: int in loop:
		var fwd: bool = e_a[le] == at
		var n: int = e_pts[le].size()
		for k: int in range(0, n - 1):
			var i: int = k if fwd else n - 1 - k
			ring.append(e_pts[le][i])
			ring_e.append(le)
			ring_i.append(i)
		at = e_b[le] if fwd else e_a[le]
	if ring.size() < 6:
		return PackedVector3Array()
	var c := Vector3.ZERO
	var y_lo: float = INF
	var y_hi: float = -INF
	for p: Vector3 in ring:
		c += p
		y_lo = minf(y_lo, p.y)
		y_hi = maxf(y_hi, p.y)
	c /= ring.size()
	if y_hi - y_lo > 3.0:
		return PackedVector3Array()
	# A clean ring turns one way all round its centre.
	var swept: float = 0.0
	for k: int in ring.size():
		var a: Vector3 = ring[k] - c
		var b: Vector3 = ring[(k + 1) % ring.size()] - c
		var da: float = wrapf(atan2(b.z, b.x) - atan2(a.z, a.x), -PI, PI)
		if k > 0 and signf(da) != signf(swept) and absf(da) > 0.05:
			return PackedVector3Array()
		swept += da
	if absf(absf(swept) - TAU) > 0.3:
		return PackedVector3Array()
	var rim := PackedVector3Array()
	var r_min: float = INF
	for k: int in ring.size():
		var p: Vector3 = ring[k]
		var e: int = ring_e[k]
		var hw: float = e_width[e] * 0.5
		var d := Vector3(c.x - p.x, 0.0, c.z - p.z)
		var dist: float = d.length()
		r_min = minf(r_min, dist - hw)
		d /= maxf(dist, 0.01)
		var lat: float = d.dot(right(e, ring_i[k])) * hw
		rim.append(Vector3(p.x + d.x * hw, p.y + lat * tan(bank(e, ring_i[k])), p.z + d.z * hw))
	if r_min < 1.5:
		return PackedVector3Array()
	# Nothing else may run through the middle (a street inside a block).
	for n_i: int in nodes.size():
		var q: Vector3 = nodes[n_i]
		if Vector2(q.x - c.x, q.z - c.z).length() < r_min:
			return PackedVector3Array()
	return rim
