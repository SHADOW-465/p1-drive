extends Node
## Dev: autodrives the car over one bridge at a capped speed and reports whether it stays on the deck. Two steps:
##   godot --headless --path . res://tools/bridge_drive.tscn -- --map=triland --list   -> one "BRIDGE e spawn=x,z,dir,y" per bridge
##   godot --headless --path . res://tools/bridge_drive.tscn --map=triland --spawn=<that> --autodrive -- --edge=E --kmh=150
## Prints BDRIVE PASS/FAIL: min/max height of the car body origin over the banked deck surface under it, frames on the deck with < 4 and
## 0 wheels in contact, worst lateral offset vs the deck half width, speed on the deck.
## FAIL = never reached the deck, left the deck footprint, or sank > 1.2 m under the deck.

var main: Node3D
var car: Car
var edge: int = -1
var kmh: float = 150.0
var f: int = 0
var t0: int = -1
var on_f: int = 0
var done_f: int = -1
var min_h: float = 1e9
var max_h: float = -1e9
var max_lat: float = 0.0
var lt4: int = 0
var zero: int = 0
var v_min: float = 1e9
var v_max: float = 0.0
var reached_end: bool = false


func _ready() -> void:
	for a: String in OS.get_cmdline_user_args():
		if a.begins_with("--edge="):
			edge = int(a.substr(7))
		elif a.begins_with("--kmh="):
			kmh = float(a.substr(6))
		elif a == "--list":
			_list()
			get_tree().quit()
			return
	main = (load("res://main.tscn") as PackedScene).instantiate() as Node3D
	add_child(main)
	car = main.get_node(^"P1") as Car


## Bridge edges (> 30 m) and a spawn 150 m up the straightest approach, facing the deck's a end.
func _list() -> void:
	for e: int in RoadGraph.e_pts.size():
		if RoadGraph.e_kind[e] != RoadGraph.KIND_BRIDGE or RoadGraph.edge_length(e) < 30.0:
			continue
		var back: Vector3i = Autodrive._next_edge_from(e, -1, -RoadGraph.tangent(e, 0))  # carry on backwards off the a end
		var ap: int = back.x
		var pts: PackedVector3Array = RoadGraph.e_pts[ap]
		var k: int = mini(int(150.0 / RoadGraph.e_step[ap]), pts.size() - 1)
		var i: int = k if back.y > 0 else pts.size() - 1 - k  # walking away from the node along the approach
		var p: Vector3 = pts[i]
		print("BRIDGE %d len %.0f m y %.0f spawn=%.1f,%.1f,%d,%.1f approach %d" % [e, RoadGraph.edge_length(e), RoadGraph.e_pts[e][0].y, p.x, p.z, -back.y, p.y, ap])


func _physics_process(_dt: float) -> void:
	if car == null:
		return
	f += 1
	if t0 < 0:
		if not car.freeze:
			t0 = f
			var ad: Autodrive = main.get("_autodrive") as Autodrive
			ad.max_speed = kmh / 3.6
			car.linear_velocity = -car.global_transform.basis.z * (kmh / 3.6)  # start at speed: no 400 m run-up
		elif f > 20000:
			_finish("boot timeout")
		return
	var k: int = f - t0
	var w: Vector3 = Origin.to_world(car.global_position)
	var pr: Vector3 = _project(w)  # (t along the deck 0..1, lateral m, deck y)
	var hw: float = RoadMesher.clear_hw(edge)
	var on_deck: bool = pr.x > 0.0 and pr.x < 1.0 and absf(pr.y) < hw + 2.0
	if on_deck:
		on_f += 1
		var h: float = w.y - pr.z
		min_h = minf(min_h, h)
		max_h = maxf(max_h, h)
		max_lat = maxf(max_lat, absf(pr.y))
		var wc: int = car.wheels_in_contact()
		lt4 += 1 if wc < 4 else 0
		zero += 1 if wc == 0 else 0
		var v: float = car.linear_velocity.length() * 3.6
		v_min = minf(v_min, v)
		v_max = maxf(v_max, v)
		if h < -1.2:
			_finish("sank %.1f m under the deck at (%.0f, %.1f, %.0f)" % [-h, w.x, w.y, w.z])
			return
	elif pr.x > 0.0 and pr.x < 1.0 and on_f > 0 and w.y < pr.z - 1.2:
		_finish("left the deck footprint (lateral %.1f m, half width %.1f) and fell to %.1f m under it at (%.0f, %.0f)" % [pr.y, hw, pr.z - w.y, w.x, w.z])
		return
	if on_f > 0 and pr.x >= 1.0:
		reached_end = true
	if reached_end and done_f < 0:
		done_f = k
	if done_f >= 0 and k > done_f + 120:
		_finish("")
	elif k > Engine.physics_ticks_per_second * (40.0 + RoadGraph.edge_length(edge) / (kmh / 3.6) * 1.5):
		_finish("never crossed the deck (on it %d frames)" % on_f)


## Polyline projection of world xz onto the bridge edge.
func _project(w: Vector3) -> Vector3:
	var pts: PackedVector3Array = RoadGraph.e_pts[edge]
	var best: float = 1e18
	var out := Vector3(-1.0, 1e9, 0.0)
	var n: int = pts.size()
	for i: int in n - 1:
		var a := Vector2(pts[i].x, pts[i].z)
		var b := Vector2(pts[i + 1].x, pts[i + 1].z)
		var ab: Vector2 = b - a
		var p := Vector2(w.x, w.z)
		var t: float = (p - a).dot(ab) / maxf(ab.length_squared(), 1e-6)
		var tc: float = clampf(t, 0.0, 1.0)
		var d2: float = (a + ab * tc).distance_squared_to(p)
		if d2 < best:
			best = d2
			var lat: float = ab.normalized().cross(p - a)
			var tt: float = (i + t) / (n - 1)
			var rt: Vector3 = RoadGraph.right(edge, i)  # banked deck: the lane sits above / below the centreline
			out = Vector3(tt, lat, lerpf(pts[i].y, pts[i + 1].y, tc) + lat * rt.y / maxf(Vector2(rt.x, rt.z).length(), 0.5) * signf(Vector2(rt.x, rt.z).dot(Vector2(-ab.y, ab.x))))
	return out


func _finish(why: String) -> void:
	set_physics_process(false)
	var ok: bool = why == "" and on_f > 0
	if why == "" and on_f == 0:
		why = "never on the deck"
	print("BDRIVE %s edge %d @%d km/h: deck frames %d, body over deck min %.2f max %.2f m, max lateral %.1f m (half width %.1f), frames <4 wheels %d, 0 wheels %d, speed on deck %.0f..%.0f km/h%s" % ["PASS" if ok else "FAIL", edge, int(kmh), on_f, min_h, max_h, max_lat, RoadMesher.clear_hw(edge), lt4, zero, v_min, v_max, "" if why == "" else " - " + why])
	get_tree().quit(0 if ok else 1)
