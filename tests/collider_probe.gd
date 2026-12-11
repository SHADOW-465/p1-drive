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
	for es: String in Settings.arg_value("--edges", "").split(",", false):
		var e: int = int(es)
		var line: String = "EDGE %d kind %d:" % [e, RoadGraph.node_kind[RoadGraph.e_a[e]]]
		for i: int in RoadGraph.e_pts[e].size():
			line += " %d:(%.1f,%.2f,%.1f b%.1f)" % [i, RoadGraph.e_pts[e][i].x, RoadGraph.e_pts[e][i].y, RoadGraph.e_pts[e][i].z, rad_to_deg(RoadGraph.bank(e, i))]
		print(line)
	var space: PhysicsDirectSpaceState3D = car.get_world_3d().direct_space_state
	var dir: Vector2 = (b - a).normalized()
	var nrm := Vector2(-dir.y, dir.x)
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
			var from: Vector3 = Origin.to_local(Vector3(p.x, 400.0, p.y))
			var q := PhysicsRayQueryParameters3D.create(from, from + Vector3(0.0, -600.0, 0.0), 1)
			var hit: Dictionary = space.intersect_ray(q)
			var y: float = Origin.to_world(hit["position"]).y if not hit.is_empty() else NAN
			var cn: String = "%s/%s" % [(hit["collider"] as Node).get_parent().name, (hit["collider"] as Node).name] if not hit.is_empty() else "-"
			if not is_nan(prev) and not is_nan(y) and absf(y - prev) > STEP + 0.05 * 1.0:
				print("STEP lat %.0f at %.0f m (%.1f, %.1f): %.2f -> %.2f (%.2f) %s -> %s" % [lat, m, p.x, p.y, prev, y, y - prev, prev_c, cn])
				bad += 1
			if Settings.has_arg("--dump"):
				print("H lat %.0f m %.0f (%.1f, %.1f) %.2f %s" % [lat, m, p.x, p.y, y, cn])
			prev = y
			prev_c = cn
			m += 1.0
	print("COLLIDER PROBE done, %d steps > %.2f m per metre" % [bad, STEP + 0.05])
