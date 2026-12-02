extends Node3D
## Traffic gate: verifies TrafficMesh tri/material budget, Settings.traffic_density save/load
## and caps, PauseMenu dropdown, and TrafficManager over 300 physics ticks on RoadGraph
## (count <= cap, within 10 m of RoadGraph, no NaN, cars advance, Origin.shifted, collider range).
## Uses a temp cfg, never the real user://settings.cfg. Prints TRAFFIC PASS / TRAFFIC FAIL (n).

const TMP: String = "user://traffic_test.cfg"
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
	var sm: ArrayMesh = TrafficMesh.sedan_mesh()
	var tris: int = TrafficMesh.tri_count(sm)
	_check(tris >= 350 and tris <= 500, "sedan mesh tris in [350, 500] (%d)" % tris)
	_check(sm.get_surface_count() >= 1 and sm.get_surface_count() <= 2, "sedan mesh surfaces <= 2 (%d)" % sm.get_surface_count())
	_check(TrafficMesh.COLORS.size() == 8, "8 traffic instance colours (%d)" % TrafficMesh.COLORS.size())

	# 2. Settings persistence, missing/bad key fallback, and cap rules
	var legacy := ConfigFile.new()
	legacy.set_value("gameplay", "auto_headlights", true)
	legacy.save(TMP)
	Settings.traffic_density = "normal"
	Settings.load_settings()
	_check(Settings.traffic_density == "low", "missing traffic_density key defaults to low")

	legacy.set_value("gameplay", "traffic_density", "bogus")
	legacy.save(TMP)
	Settings.load_settings()
	_check(Settings.traffic_density == "low", "invalid traffic_density key falls back to low")

	Settings.apply_preset("medium")
	Settings.traffic_density = "off"
	_check(Settings.traffic_cap() == 0, "off cap = 0")
	Settings.traffic_density = "low"
	_check(Settings.traffic_cap() == 6, "low cap = 6 (medium)")
	Settings.traffic_density = "normal"
	_check(Settings.traffic_cap() == 10, "normal cap = 10 (medium)")
	Settings.apply_preset("high")
	_check(Settings.traffic_cap() == 14, "normal cap = 14 (high)")
	Settings.traffic_density = "low"
	_check(Settings.traffic_cap() == 6, "low cap = 6 (high)")
	Settings.traffic_density = "off"
	_check(Settings.traffic_cap() == 0, "off cap = 0 (high)")

	Settings.traffic_density = "normal"
	Settings.save_settings()
	Settings.traffic_density = "off"
	Settings.load_settings()
	_check(Settings.traffic_density == "normal", "save/reload keeps traffic_density = normal")

	# 3. PauseMenu Gameplay dropdown check
	var pm: PauseMenu = (load("res://ui/pause_menu.tscn") as PackedScene).instantiate() as PauseMenu
	add_child(pm)
	var tropt: OptionButton = pm._ctrls.get("traffic_density", null) as OptionButton
	_check(tropt != null and tropt.item_count == 3, "PauseMenu has Traffic Density dropdown (Off/Low/Normal)")
	pm.queue_free()

	# 4. RoadGraph + TrafficManager simulation on a dummy car pose
	_check(not RoadGraph.e_pts.is_empty(), "RoadGraph loaded (%d edges)" % RoadGraph.e_pts.size())
	if RoadGraph.e_pts.is_empty():
		_finish(real_path, snap)
		return

	Origin.reset()
	var spawn_w: Vector3 = RoadGraph.spawn_pos
	var spawn_fwd: Vector3 = RoadGraph.spawn_fwd
	spawn_fwd.y = 0.0
	if spawn_fwd.length_squared() < 1e-4:
		spawn_fwd = Vector3.FORWARD
	Origin.offset = Vector3(floorf(spawn_w.x / 1024.0), 0.0, floorf(spawn_w.z / 1024.0)) * 1024.0

	var dummy := Node3D.new()
	dummy.name = "DummyCar"
	add_child(dummy)
	dummy.global_transform = Transform3D(Basis.looking_at(spawn_fwd.normalized(), Vector3.UP), Origin.to_local(spawn_w))

	Settings.apply_preset("medium")
	Settings.traffic_density = "off"
	Settings.settings_changed.emit()

	var tm := TrafficManager.new()
	tm.name = "TrafficManager"
	add_child(tm)
	tm.car = dummy

	await get_tree().physics_frame
	await get_tree().physics_frame
	_check(tm.active_count() == 0 and tm.active_collider_count() == 0, "density off -> 0 active cars and 0 colliders")

	Settings.traffic_density = "low"
	Settings.settings_changed.emit()

	var max_active: int = 0
	var max_road_err: float = 0.0
	var any_nan: bool = false
	var col_rule_ok: bool = true
	var prev_pos: Dictionary = {}
	var moved_total: float = 0.0
	var moved_samples: int = 0

	for tick: int in TICKS:
		await get_tree().physics_frame
		if tick == 150:
			var shift := Vector3(1024.0, 0.0, 0.0)
			dummy.global_position -= shift
			Origin.shift_by(shift)
		var ac: int = tm.active_count()
		max_active = maxi(max_active, ac)
		if ac > tm.cap():
			_check(false, "tick %d: active_count %d > cap %d" % [tick, ac, tm.cap()])
			break
		var player_w: Vector3 = Origin.to_world(dummy.global_position)
		for i: int in TrafficManager.MAX_POOL:
			if tm._active[i] == 0:
				continue
			var wp: Vector3 = tm._world_pos[i]
			var lx: Vector3 = tm._local_xf[i].origin
			if not wp.is_finite() or not lx.is_finite():
				any_nan = true
			if tick % 10 == 0 or tick == TICKS - 1:
				var np: Dictionary = RoadGraph.nearest_point(wp, 30.0)
				if np.is_empty():
					max_road_err = maxf(max_road_err, 999.0)
				else:
					max_road_err = maxf(max_road_err, wp.distance_to(np["pos"] as Vector3))
				var d_player: float = wp.distance_to(player_w)
				var has_col: bool = tm._collider_on[i] != 0
				if (d_player <= TrafficManager.COLLIDER_DIST - 0.5 and not has_col) or (d_player > TrafficManager.COLLIDER_DIST + 0.5 and has_col):
					col_rule_ok = false
			if prev_pos.has(i):
				var step_d: float = wp.distance_to(prev_pos[i] as Vector3)
				if step_d < 50.0:  # exclude recycle jumps
					moved_total += step_d
					moved_samples += 1
			prev_pos[i] = wp

	_check(max_active > 0 and max_active <= 6, "low density active count in (0, 6] (max %d)" % max_active)
	_check(not any_nan, "no NaN/Inf in traffic transforms over %d ticks" % TICKS)
	_check(max_road_err <= 10.0, "all cars within 10 m of RoadGraph (max %.2f m)" % max_road_err)
	_check(moved_samples > 0 and moved_total > 100.0, "cars advance smoothly (total %.1f m across %d slot-ticks)" % [moved_total, moved_samples])
	_check(col_rule_ok, "pooled AnimatableBody3D colliders enabled only within 100 m")

	# Normal density check (medium preset -> cap 10)
	Settings.traffic_density = "normal"
	Settings.settings_changed.emit()
	for _t: int in 20:
		await get_tree().physics_frame
	var norm_ac: int = tm.active_count()
	_check(norm_ac > 0 and norm_ac <= 10, "normal density active count in (0, 10] (%d)" % norm_ac)

	_finish(real_path, snap)


func _finish(real_path: String, snap: Dictionary) -> void:
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP))
	Settings.config_path = real_path
	Settings.restore(snap)
	print("TRAFFIC %s" % ("PASS" if fails == 0 else "FAIL (%d)" % fails))
	get_tree().quit(1 if fails > 0 else 0)
