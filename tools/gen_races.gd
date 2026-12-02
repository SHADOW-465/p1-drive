extends Node
## Generates data/races.json: 2 point-to-point races per Triland region, each a stretch of one named road of the baked
## road graph (edge index + start/end distance along it), checkpoints every ~450 m, routed and measured with GpsRoute's
## solver. Run: godot --headless --path . res://tools/gen_races.tscn -- --map=triland
## --map=triland is required: the saved map_id in settings.cfg may select another map.
## Medal times from route length L: gold = L / 22 m/s, silver = gold * 1.15, bronze = gold * 1.35.
## Payouts: bronze B in $2,500..6,000 by length, silver 1.5 B, gold 2.5 B (max $15,000).

## edge = index in network.json "edges" (road name noted), s0/s1 = metres along the edge, forward = edge order
const SPECS: Array = [
	{"id": "dubai_jais_1", "name": "Dubai Skyline Blast", "edge": 83, "s0": 150.0, "s1": 3050.0},  # JBR Grand Promenade
	{"id": "dubai_jais_2", "name": "Jebel Jais Ascent", "edge": 94, "s0": 300.0, "s1": 3700.0},  # Jebel Jais Mountain Road
	{"id": "monaco_alps_1", "name": "Corniche Run", "edge": 79, "s0": 100.0, "s1": 3000.0},  # La Grande Corniche
	{"id": "monaco_alps_2", "name": "Col de Turini Switchbacks", "edge": 80, "s0": 800.0, "s1": 4200.0},  # Col de Turini East Ascent
	{"id": "tokyo_hakone_1", "name": "Tokyo Bayshore Sprint", "edge": 54, "s0": 100.0, "s1": 2550.0},  # Ginza Bayshore Boulevard
	{"id": "tokyo_hakone_2", "name": "Hakone Touge Climb", "edge": 66, "s0": 500.0, "s1": 4000.0},  # Hakone Turnpike
]
const CP_SPACING: float = 450.0
const GOLD_MS: float = 22.0


func _ready() -> void:
	if OsmWorld.DIR != OsmWorld.MAP_DIRS["triland"]:
		print("run with --map=triland")
		get_tree().quit(1)
		return
	var races: Array = []
	for spec: Dictionary in SPECS:
		var r: Dictionary = _build(spec)
		print("%s: %s" % [spec["id"], "FAILED" if r.is_empty() else "%d cps, %.0f m" % [r["checkpoints"].size(), r["length_m"]]])
		if not r.is_empty():
			races.append(r)
	var f := FileAccess.open("res://data/races.json", FileAccess.WRITE)
	f.store_string(JSON.stringify({"version": 1, "map": "triland", "races": races}, "\t") + "\n")
	f.close()
	get_tree().quit(0)


func _build(spec: Dictionary) -> Dictionary:
	var e: int = int(spec["edge"])
	var s0: float = float(spec["s0"])
	var s1: float = float(spec["s1"])
	if e >= RoadGraph.e_pts.size() or s1 > RoadGraph.edge_length(e) - 20.0 or RoadGraph.e_kind[e] != RoadGraph.KIND_ROAD or RoadGraph.e_elev[e] != 0:
		return {}
	var start: Vector3 = RoadGraph.sample(e, s0)
	var pose: Dictionary = RoadMesher.spawn_pose(start, 1.0, 40.0)
	if pose.is_empty():
		return {}
	var pp: Vector3 = pose["pos"]
	var fwd: Vector3 = pose["fwd"]
	var n: int = maxi(roundi((s1 - s0) / CP_SPACING), 4)
	var cps: Array = []
	var legs: float = 0.0
	var prev := Vector2(pp.x, pp.z)
	for i: int in n:
		var p: Vector3 = RoadGraph.sample(e, s0 + (s1 - s0) * float(i + 1) / float(n))
		var c := Vector2(p.x, p.z)
		GpsRoute.clear()
		if not GpsRoute.place(prev, c, 60.0) or not GpsRoute.reachable:
			return {}
		legs += GpsRoute.total_m
		prev = c
		cps.append([snappedf(c.x, 0.01), snappedf(c.y, 0.01)])
	GpsRoute.clear()
	var length: float = snappedf(legs, 1.0)
	var gold: float = snappedf(length / GOLD_MS, 0.1)
	var base: int = clampi(int(roundf((2500.0 + (length - 2400.0) * 1.3) / 500.0)) * 500, 2500, 6000)
	return {
		"id": spec["id"], "name": spec["name"], "type": RoadGraph.TYPE_NAMES[RoadGraph.e_type[e]], "edge": e,
		"start": {"pos": [snappedf(pp.x, 0.01), snappedf(pp.y, 0.01), snappedf(pp.z, 0.01)], "yaw_deg": snappedf(rad_to_deg(atan2(-fwd.x, -fwd.z)), 0.1)},
		"checkpoints": cps, "length_m": length,
		"times": {"gold": gold, "silver": snappedf(gold * 1.15, 0.1), "bronze": snappedf(gold * 1.35, 0.1)},
		"payout": {"gold": int(base * 2.5), "silver": int(base * 1.5), "bronze": base},
	}
