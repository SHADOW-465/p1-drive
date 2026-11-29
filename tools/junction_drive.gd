extends Node
## Dev: autodrives the car through one junction / bridge end. Two steps:
##   godot --headless --path . res://tools/junction_drive.tscn --map=triland -- --node=N --back=90   -> prints SPAWN x,z,dir,y
##   godot --headless --path . res://tools/junction_drive.tscn --map=triland --spawn=<that> --autodrive -- --node=N [--png=path]
## Second step prints JDRIVE PASS/FAIL: closest pass to the node, lowest clearance to the nearest road, max speed.
## FAIL = never got within 12 m of the node, or the body sank > 1.2 m under the nearest road (fell through / off).

var main: Node3D
var car: Car
var node: int = 0
var png: String = ""
var f: int = 0
var t0: int = -1
var min_d: float = 1e9
var min_clear: float = 1e9
var max_kmh: float = 0.0
var passed_f: int = -1
var shot_done: bool = false


func _ready() -> void:
	var back: float = -1.0
	for a: String in OS.get_cmdline_user_args():
		if a.begins_with("--node="):
			node = int(a.substr(7))
		elif a.begins_with("--back="):
			back = float(a.substr(7))
		elif a.begins_with("--png="):
			png = a.substr(6)
	if back > 0.0:
		_print_spawn(back)
		get_tree().quit()
		return
	main = (load("res://main.tscn") as PackedScene).instantiate() as Node3D
	add_child(main)
	car = main.get_node(^"P1") as Car


## Point `back` metres up the first arm (prefer a bridge/overpass arm), facing the node.
func _print_spawn(back: float) -> void:
	var ids: PackedInt32Array = RoadGraph.node_edges[node]
	var e: int = ids[0]
	for o: int in ids:
		if RoadGraph.e_kind[o] == RoadGraph.KIND_BRIDGE or RoadGraph.e_kind[o] == RoadGraph.KIND_OVERPASS:
			e = o
			break
	var pts: PackedVector3Array = RoadGraph.e_pts[e]
	var at_a: bool = RoadGraph.e_a[e] == node
	var k: int = mini(int(back / RoadGraph.e_step[e]), pts.size() - 1)
	var i: int = k if at_a else pts.size() - 1 - k
	var p: Vector3 = pts[i]
	print("SPAWN %.1f,%.1f,%d,%.1f edge %d" % [p.x, p.z, -1 if at_a else 1, p.y, e])


func _physics_process(_dt: float) -> void:
	if car == null:
		return
	f += 1
	if t0 < 0:
		if not car.freeze:
			t0 = f
		elif f > 20000:
			_finish("boot timeout")
		return
	var k: int = f - t0
	var w: Vector3 = Origin.to_world(car.global_position)
	var c: Vector3 = RoadGraph.nodes[node]
	var d: float = Vector2(w.x - c.x, w.z - c.z).length()
	min_d = minf(min_d, d)
	max_kmh = maxf(max_kmh, car.linear_velocity.length() * 3.6)
	if k > 60:
		var np: Dictionary = RoadGraph.nearest_point(w, 60.0)
		if not np.is_empty():
			min_clear = minf(min_clear, w.y - (np["pos"] as Vector3).y)
	if d < 12.0 and passed_f < 0:
		passed_f = k
	if png != "" and not shot_done and d < 30.0:
		shot_done = true
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png(png)
	if min_clear < -1.2:
		_finish("sank %.1f m under the road at (%.0f, %.1f, %.0f)" % [-min_clear, w.x, w.y, w.z])
	elif passed_f >= 0 and k > passed_f + 240:
		_finish("")
	elif k > 3600:
		_finish("never reached node (closest %.0f m)" % min_d)


func _finish(why: String) -> void:
	set_physics_process(false)
	print("JDRIVE %s node %d: closest %.1f m, min clearance %.2f m, max %.0f km/h%s" % ["PASS" if why == "" else "FAIL", node, min_d, min_clear, max_kmh, "" if why == "" else " - " + why])
	get_tree().quit(0 if why == "" else 1)
