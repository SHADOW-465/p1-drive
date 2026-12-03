extends Node3D
## Pedestrian gate: PedestrianMesh tri budget, Settings.pedestrian_density save/load and caps, PauseMenu
## dropdown, and PedestrianCrowd over 300 physics ticks next to a high-CITY-weight city edge
## (count <= cap, no NaN, everyone on a sidewalk and off every carriageway, walkers move, Origin.shifted).
## Uses a temp cfg, never the real user://settings.cfg. Prints PEDESTRIAN PASS / PEDESTRIAN FAIL (n).

const TMP: String = "user://pedestrian_test.cfg"
const TICKS: int = 300

var fails: int = 0


func _check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1


func _ready() -> void:
	var real_path: String = Settings.config_path
	var snap: Dictionary = Settings.snapshot()
	Settings.config_path = TMP
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP))

	# 1. Mesh budget
	var ms: Array[ArrayMesh] = PedestrianMesh.meshes()
	_check(ms.size() >= 2 and ms.size() <= 3, "pedestrian meshes count in [2, 3] (%d)" % ms.size())
	for k: int in ms.size():
		var m: ArrayMesh = ms[k]
		var tris: int = TrafficMesh.tri_count(m)
		var bb: AABB = m.get_aabb()
		_check(tris >= 500 and tris <= 2500, "pedestrian mesh %d tris in [500, 2500] (%d)" % [k, tris])
		_check(m.get_surface_count() == 2, "pedestrian mesh %d has 2 surfaces (%d)" % [k, m.get_surface_count()])
		_check(bb.size.y >= 1.5 and bb.size.y <= 1.9 and absf(bb.position.y) < 0.05, "pedestrian mesh %d height %.2f m, feet y=%.3f" % [k, bb.size.y, bb.position.y])

	# 2. Settings persistence and caps
	var legacy := ConfigFile.new()
	legacy.set_value("gameplay", "auto_headlights", true)
	legacy.save(TMP)
	Settings.pedestrian_density = "normal"
	Settings.load_settings()
	_check(Settings.pedestrian_density == "low", "missing pedestrian_density key defaults to low")
	legacy.set_value("gameplay", "pedestrian_density", "bogus")
	legacy.save(TMP)
	Settings.load_settings()
	_check(Settings.pedestrian_density == "low", "invalid pedestrian_density falls back to low")
	for pair: Array in [["off", 0], ["low", 12], ["normal", 24]]:
		Settings.pedestrian_density = pair[0]
		_check(Settings.pedestrian_cap() == pair[1], "%s cap = %d" % pair)
	Settings.pedestrian_density = "normal"
	Settings.save_settings()
	Settings.pedestrian_density = "off"
	Settings.load_settings()
	_check(Settings.pedestrian_density == "normal", "save/reload keeps pedestrian_density = normal")

	var pm: PauseMenu = (load("res://ui/pause_menu.tscn") as PackedScene).instantiate() as PauseMenu
	add_child(pm)
	var popt: OptionButton = pm._ctrls.get("pedestrian_density", null) as OptionButton
	_check(popt != null and popt.item_count == 3, "PauseMenu has Pedestrians dropdown (Off/Low/Normal)")
	pm.queue_free()

	# 3. Crowd simulation next to a city street
	var spot: Vector3 = _city_spot()
	_check(spot.is_finite(), "found a CITY edge with CITY weight >= %.1f" % PedestrianCrowd.CITY_MIN)
	if not spot.is_finite():
		_finish(real_path, snap)
		return
	Origin.reset()
	Origin.offset = Vector3(floorf(spot.x / 1024.0), 0.0, floorf(spot.z / 1024.0)) * 1024.0
	var dummy := Node3D.new()
	add_child(dummy)
	dummy.global_position = Origin.to_local(spot)

	Settings.pedestrian_density = "off"
	var pc := PedestrianCrowd.new()
	add_child(pc)
	pc.car = dummy
	for _t: int in 5:
		await get_tree().physics_frame
	_check(pc.active_count() == 0, "density off -> 0 pedestrians")

	Settings.pedestrian_density = "low"
	Settings.settings_changed.emit()
	var max_active: int = 0
	var any_nan: bool = false
	var bad_spot: int = 0
	var checked: int = 0
	var moved: float = 0.0
	var prev: Dictionary = {}
	for tick: int in TICKS:
		await get_tree().physics_frame
		if tick == 150:
			var shift := Vector3(1024.0, 0.0, 0.0)
			dummy.global_position -= shift
			Origin.shift_by(shift)
		var ac: int = pc.active_count()
		max_active = maxi(max_active, ac)
		if ac > pc.cap():
			_check(false, "tick %d: active_count %d > cap %d" % [tick, ac, pc.cap()])
			break
		for mmi: MultiMeshInstance3D in pc._mmis:
			for v: int in mmi.multimesh.visible_instance_count:
				if not mmi.multimesh.get_instance_transform(v).origin.is_finite():
					any_nan = true
		for i: int in PedestrianCrowd.MAX_POOL:
			if pc._active[i] == 0:
				continue
			var wp: Vector3 = pc._world_pos[i]
			if not wp.is_finite():
				any_nan = true
				continue
			if prev.has(i) and wp.distance_to(prev[i]) < 5.0:
				moved += wp.distance_to(prev[i])
			prev[i] = wp
			if tick % 20 == 0:
				checked += 1
				var e: int = pc._edge[i]
				var c: Vector3 = RoadGraph.sample(e, pc._dist[i])
				var lat: float = Vector2(wp.x - c.x, wp.z - c.z).length() - RoadGraph.e_width[e] * 0.5
				# On the sidewalk band (kerb .. outer edge) and outside every carriageway + kerb corridor
				if lat < RoadMesher.KERB_W - 0.05 or lat > RoadMesher.SIDEWALK + 0.05 or RoadMesher.corridor_edge(wp.x, wp.z, wp.y - 1.0, wp.y + 1.5, 0.0) >= 0:
					bad_spot += 1
	print("pedestrians: max active %d, sidewalk samples %d, off-sidewalk %d, walked %.1f m" % [max_active, checked, bad_spot, moved])
	_check(max_active > 0 and max_active <= 12, "low density active count in (0, 12] (max %d)" % max_active)
	_check(not any_nan, "no NaN/Inf in pedestrian transforms over %d ticks" % TICKS)
	_check(checked > 0 and bad_spot == 0, "every pedestrian on a sidewalk, off the carriageway (%d/%d bad)" % [bad_spot, checked])
	_check(moved > 5.0, "pedestrians walk (%.1f m total)" % moved)

	Settings.pedestrian_density = "normal"
	Settings.settings_changed.emit()
	for _t: int in 60:
		await get_tree().physics_frame
	var n_ac: int = pc.active_count()
	_check(n_ac > 12 and n_ac <= 24, "normal density active count in (12, 24] (%d)" % n_ac)
	_finish(real_path, snap)


## A point on a CITY road where the OsmWorld CITY weight passes the crowd threshold (INF if none).
func _city_spot() -> Vector3:
	for e: int in RoadGraph.e_pts.size():
		if RoadGraph.e_type[e] != RoadGraph.CITY or RoadGraph.e_kind[e] != RoadGraph.KIND_ROAD:
			continue
		var pts: PackedVector3Array = RoadGraph.e_pts[e]
		if pts.size() > 20 and PedestrianCrowd._city_weight(pts[pts.size() / 2]) >= PedestrianCrowd.CITY_MIN + 0.2:
			return pts[pts.size() / 2]
	return Vector3.INF


func _finish(real_path: String, snap: Dictionary) -> void:
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP))
	Settings.config_path = real_path
	Settings.restore(snap)
	print("PEDESTRIAN %s" % ("PASS" if fails == 0 else "FAIL (%d)" % fails))
	get_tree().quit(1 if fails > 0 else 0)
