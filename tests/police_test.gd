extends Node3D
## Police chase gate: verifies PoliceCar procedural mesh budget (400-600 tris, 2 surfaces,
## cast_shadow OFF on low/medium), hard cap 3 cruisers, Phase 1 (--heat=1 stationary player
## gets BUSTED -> fine, respawn, heat 0), Phase 2 (teleport 400 m -> advance -> ESCAPED ->
## bonus, heat 0, 0 leaked PoliceCar nodes), and Wallet cash >= 0 clamp.
## Uses temp cfg files, never real settings.cfg or progress.cfg. Prints POLICE PASS / FAIL.

const TMP_SETTINGS: String = "user://police_test_settings.cfg"
const TMP_PROGRESS: String = "user://police_test_progress.cfg"

var fails: int = 0
var wall_fails: int = 0


func _check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1


func _check_wall(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1
		wall_fails += 1


func _ready() -> void:
	var real_settings_path: String = Settings.config_path
	var settings_snap: Dictionary = Settings.snapshot()
	Settings.config_path = TMP_SETTINGS
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP_SETTINGS))

	var real_wallet_path: String = Wallet.config_path
	var saved_cash: int = Wallet.cash
	Wallet.config_path = TMP_PROGRESS
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP_PROGRESS))

	# 1. Procedural mesh budget & surface count (2 draw calls)
	var cm: ArrayMesh = PoliceCar.cruiser_mesh()
	var tris: int = PoliceCar.tri_count(cm)
	_check(tris >= 400 and tris <= 600, "cruiser mesh tris in [400, 600] (%d)" % tris)
	_check(cm.get_surface_count() == 2, "cruiser mesh has 2 surfaces / 2 draw calls (%d)" % cm.get_surface_count())

	# 2. RoadGraph loaded (pinned --map=triland)
	_check(not RoadGraph.e_pts.is_empty(), "RoadGraph loaded (%d edges)" % RoadGraph.e_pts.size())
	if RoadGraph.e_pts.is_empty():
		_finish(real_settings_path, settings_snap, real_wallet_path, saved_cash)
		return

	Origin.reset()
	var spawn_w: Vector3 = RoadGraph.spawn_pos
	var spawn_fwd: Vector3 = RoadGraph.spawn_fwd
	spawn_fwd.y = 0.0
	if spawn_fwd.length_squared() < 1e-4:
		spawn_fwd = Vector3.FORWARD
	Origin.offset = Vector3(floorf(spawn_w.x / 1024.0), 0.0, floorf(spawn_w.z / 1024.0)) * 1024.0

	var dummy := Node3D.new()
	dummy.name = "DummyPlayer"
	add_child(dummy)
	dummy.global_transform = Transform3D(Basis.looking_at(spawn_fwd.normalized(), Vector3.UP), Origin.to_local(spawn_w))

	var pm := PoliceManager.new()
	pm.name = "PoliceManager"
	add_child(pm)
	pm.car = dummy

	# Shadow casting check across presets
	Settings.apply_preset("low")
	Settings.settings_changed.emit()
	_check(pm._cruiser_mmi.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_OFF, "cast_shadow OFF on low")
	Settings.apply_preset("medium")
	Settings.settings_changed.emit()
	_check(pm._cruiser_mmi.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_OFF, "cast_shadow OFF on medium")
	Settings.apply_preset("high")
	Settings.settings_changed.emit()
	_check(pm._cruiser_mmi.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_ON, "cast_shadow ON on high")
	Settings.apply_preset("medium")
	Settings.settings_changed.emit()

	# Respawn callback tracker
	var respawn_state: Dictionary = {"count": 0}
	pm.respawn_cb = func() -> void:
		respawn_state["count"] = int(respawn_state["count"]) + 1

	# Phase 1: --heat=1 (or fallback set_heat(1) if invoked without flag), stationary player gets BUSTED
	Wallet.cash = 1000
	var used_cli_heat: bool = Settings.arg_value("--heat", "") != ""
	if not used_cli_heat:
		pm.set_heat(1)

	var max_active_p1: int = 0
	var any_nan: bool = false
	var saw_heat1: bool = false
	var max_lane_err_p1: float = 0.0
	for _tick: int in 900:
		await get_tree().physics_frame
		if pm.heat >= 1:
			saw_heat1 = true
		max_active_p1 = maxi(max_active_p1, pm.active_count())
		for wp: Vector3 in pm.active_world_positions():
			if not wp.is_finite():
				any_nan = true
		for c: Node in pm.get_children():
			if c is PoliceCar:
				max_lane_err_p1 = maxf(max_lane_err_p1, (c as PoliceCar).last_lane_err_m)
		if pm.busted_count >= 1:
			break

	_check(saw_heat1, "Phase 1 activated heat >= 1 (cli --heat=%s)" % Settings.arg_value("--heat", "none"))
	_check(max_active_p1 >= 1 and max_active_p1 <= PoliceManager.MAX_CRUISERS, "Phase 1 spawned cruiser within cap 3 (max %d)" % max_active_p1)
	_check(max_lane_err_p1 < 3.5, "Phase 1 cruiser stayed within 3.5 m of lane centre (max=%.2f m)" % max_lane_err_p1)
	_check(pm.busted_count == 1, "Phase 1 stationary player got BUSTED (busted_count=%d)" % pm.busted_count)
	_check(pm.heat == 0 and pm.active_count() == 0, "Phase 1 busted reset heat=0 and despawned cruisers")
	_check(pm.banner_kind == "busted" and pm.banner_text.begins_with("BUSTED"), "Phase 1 BUSTED banner set (%s)" % pm.banner_text.replace("\n", " "))
	_check(int(respawn_state["count"]) == 1, "Phase 1 busted invoked respawn callback (%d)" % int(respawn_state["count"]))
	_check(Wallet.cash == 500, "Phase 1 fine $500*1 deducted from Wallet (cash=%d)" % Wallet.cash)
	_check(not any_nan, "Phase 1 no NaN/Inf in cruiser world positions")

	# Wait for queue_free to flush after Phase 1
	await get_tree().physics_frame
	await get_tree().physics_frame
	_check(_count_police_nodes(pm) == 0, "Phase 1 leaked PoliceCar nodes == 0 (%d)" % _count_police_nodes(pm))

	# Cash floor check (cash >= 0 when fine exceeds Wallet.cash)
	Wallet.cash = 200
	pm.set_heat(1)
	pm._trigger_busted()
	_check(Wallet.cash == 0, "Fine never makes Wallet.cash negative (cash=%d)" % Wallet.cash)

	# Hard cap check: heat clamps at 5 stars, cruisers never exceed the per-preset cap
	pm.set_heat(9)
	_check(pm.heat == 5, "Heat clamped to MAX_HEAT=5 (%d)" % pm.heat)
	for _t: int in 90:
		await get_tree().physics_frame
	_check(pm.active_count() <= 3 and pm.active_count() >= 1, "Hard cap 3 cruisers enforced (%d)" % pm.active_count())
	_check(pm._roadblock.size() == PoliceManager.ROADBLOCK_CARS, "5 stars put a roadblock of %d cruisers ahead (%d)" % [PoliceManager.ROADBLOCK_CARS, pm._roadblock.size()])
	pm.clear_chase()
	# Crime points: one traffic hit is 1 star, more crimes stack up, clear_chase wipes them
	pm.add_crime(PoliceManager.CRIME_TRAFFIC)
	_check(pm.heat == 1, "One crime gives 1 star (%d)" % pm.heat)
	pm.add_crime(PoliceManager.CRIME_PED + PoliceManager.CRIME_RAM)
	_check(pm.heat == 2, "Crimes stack to 2 stars (%d wanted %.0f)" % [pm.heat, pm.wanted])
	pm.clear_chase()
	_check(pm.wanted == 0.0 and pm.heat == 0, "clear_chase wipes wanted points")
	pm.clear_chase()
	await get_tree().physics_frame
	await get_tree().physics_frame

	# Phase 2: heat 1, spawn cruiser, teleport player 400 m away, advance -> ESCAPED, 0 leaked nodes
	Wallet.cash = 1000
	pm.set_heat(1)
	for _t: int in 60:
		await get_tree().physics_frame
		if pm.active_count() >= 1:
			break
	_check(pm.active_count() == 1, "Phase 2 spawned 1 cruiser (%d)" % pm.active_count())

	var cpos: Vector3 = pm.active_world_positions()[0] if pm.active_count() > 0 else spawn_w
	var tp_w: Vector3 = _find_far_road_point(cpos, 410.0, 520.0)
	dummy.global_position = Origin.to_local(tp_w)

	var escaped_ok: bool = false
	for tick: int in 900:
		await get_tree().physics_frame
		if tick == 300:
			var shift := Vector3(1024.0, 0.0, 0.0)
			dummy.global_position -= shift
			Origin.shift_by(shift)
		if pm.escaped_count >= 1:
			escaped_ok = true
			break

	_check(escaped_ok, "Phase 2 teleport >400 m and advance -> ESCAPED (escaped_count=%d)" % pm.escaped_count)
	_check(pm.heat == 0 and pm.active_count() == 0, "Phase 2 escaped reset heat=0 and despawned cruisers")
	_check(pm.banner_kind == "escaped" and pm.banner_text.begins_with("ESCAPED"), "Phase 2 ESCAPED banner set (%s)" % pm.banner_text.replace("\n", " "))
	_check(Wallet.cash == 1500, "Phase 2 escape bonus +$500*1 added to Wallet (cash=%d)" % Wallet.cash)

	# Flush queue_free and verify 0 leaked PoliceCar nodes
	await get_tree().physics_frame
	await get_tree().physics_frame
	var leaked: int = _count_police_nodes(pm)
	_check(leaked == 0 and pm.get_child_count() == 1, "Phase 2 0 leaked nodes (PoliceCar=%d, children=%d)" % [leaked, pm.get_child_count()])

	# Phase 3: Wall & thin-barrier blocking + lateral <= 4 m spline clamp
	await _run_wall_test()

	# Phase 4: Moving pursuit lane discipline (didn't weave off spline)
	await _run_lane_test()

	_finish(real_settings_path, settings_snap, real_wallet_path, saved_cash)


func _run_wall_test() -> void:
	var wall_body: StaticBody3D = get_node_or_null(^"TestWall") as StaticBody3D
	var wall_shape: CollisionShape3D = wall_body.get_node_or_null(^"CollisionShape3D") as CollisionShape3D if wall_body != null else null
	_check_wall(wall_body != null and wall_shape != null, "Phase 3 TestWall StaticBody3D present in police_test.tscn")
	if wall_body == null or wall_shape == null:
		print("POLICE WALL FAIL")
		return

	# Pick a straight road segment with >= 22 samples (~88 m)
	var test_e: int = RoadGraph.spawn_edge if (RoadGraph.spawn_edge >= 0 and RoadGraph.e_pts[RoadGraph.spawn_edge].size() >= 22) else -1
	var i0: int = 2
	if test_e >= 0:
		var max_i0: int = RoadGraph.e_pts[test_e].size() - 20
		i0 = clampi(RoadGraph.spawn_i - 6, 2, maxi(max_i0, 2))
	else:
		for e: int in RoadGraph.e_pts.size():
			if RoadGraph.e_pts[e].size() >= 22:
				test_e = e
				i0 = 2
				break
	_check_wall(test_e >= 0, "Phase 3 found road edge for wall test (edge=%d)" % test_e)
	if test_e < 0:
		print("POLICE WALL FAIL")
		return

	var pts: PackedVector3Array = RoadGraph.e_pts[test_e]
	var wall_i: int = i0 + 5
	var tgt_i: int = mini(i0 + 16, pts.size() - 2)
	var start_w: Vector3 = pts[i0]
	var wall_w: Vector3 = pts[wall_i]
	var target_w: Vector3 = pts[tgt_i]
	var wall_fwd: Vector3 = pts[wall_i + 1] - pts[wall_i - 1]
	wall_fwd.y = 0.0
	wall_fwd = wall_fwd.normalized() if wall_fwd.length_squared() > 1e-4 else Vector3.FORWARD

	Origin.offset = Vector3(floorf(wall_w.x / 1024.0), 0.0, floorf(wall_w.z / 1024.0)) * 1024.0

	# 3A: Solid StaticBody3D BoxShape3D wall placed directly across the road
	wall_body.collision_layer = 1
	wall_body.collision_mask = 1
	wall_body.global_transform = Transform3D(Basis.looking_at(wall_fwd, Vector3.UP), Origin.to_local(wall_w) + Vector3(0.0, 1.5, 0.0))
	wall_shape.disabled = false
	await get_tree().physics_frame
	await get_tree().physics_frame

	var pc_box := PoliceCar.new()
	add_child(pc_box)
	pc_box.setup(0, start_w, wall_fwd, 36.0, test_e, i0)
	pc_box._repath_to(test_e, tgt_i)
	var peers_empty: Array[PoliceCar] = []

	var max_signed_box: float = -1e9
	var max_lat_box: float = 0.0
	var box_finite: bool = true
	for _t: int in 120:
		await get_tree().physics_frame
		pc_box.step(1.0 / 60.0, target_w, wall_fwd, 25.0, test_e, tgt_i, 2, false, peers_empty)
		if not pc_box.world_pos.is_finite():
			box_finite = false
		var sd: float = Vector3(pc_box.world_pos.x - wall_w.x, 0.0, pc_box.world_pos.z - wall_w.z).dot(wall_fwd)
		max_signed_box = maxf(max_signed_box, sd)
		max_lat_box = maxf(max_lat_box, pc_box.last_lateral_m)

	_check_wall(box_finite, "Phase 3A box wall no NaN/Inf")
	_check_wall(max_signed_box < -0.5, "Phase 3A cruiser stopped on allowed side of TestWall (max_signed=%.2f m < -0.5)" % max_signed_box)
	_check_wall(pc_box.wall_hits >= 1, "Phase 3A cruiser registered wall collision (wall_hits=%d)" % pc_box.wall_hits)
	_check_wall(max_lat_box <= PoliceCar.MAX_LATERAL_M + 0.15, "Phase 3A lateral offset stayed within 4 m spline limit (max=%.2f m)" % max_lat_box)

	pc_box.queue_free()
	wall_shape.disabled = true
	await get_tree().physics_frame
	await get_tree().physics_frame

	# 3B: Zero-thickness ConcavePolygonShape3D barrier sheet (matches RoadMesher._rail_strip median/guardrail collider)
	var sheet_body := StaticBody3D.new()
	sheet_body.name = "TestBarrierSheet"
	sheet_body.collision_layer = 1
	sheet_body.collision_mask = 1
	var sheet_cs := CollisionShape3D.new()
	var sheet_shape := ConcavePolygonShape3D.new()
	sheet_shape.backface_collision = true
	var wall_rt: Vector3 = wall_fwd.cross(Vector3.UP).normalized()
	var wc_local: Vector3 = Origin.to_local(wall_w)
	var p_l0: Vector3 = wc_local - wall_rt * 12.0
	var p_r0: Vector3 = wc_local + wall_rt * 12.0
	var p_l1: Vector3 = p_l0 + Vector3(0.0, 0.95, 0.0)
	var p_r1: Vector3 = p_r0 + Vector3(0.0, 0.95, 0.0)
	sheet_shape.set_faces(PackedVector3Array([p_l0, p_r0, p_l1, p_l1, p_r0, p_r1]))
	sheet_cs.shape = sheet_shape
	sheet_body.add_child(sheet_cs)
	add_child(sheet_body)
	await get_tree().physics_frame
	await get_tree().physics_frame

	var pc_rail := PoliceCar.new()
	add_child(pc_rail)
	pc_rail.setup(1, start_w, wall_fwd, 45.0, test_e, i0)
	pc_rail._repath_to(test_e, tgt_i)

	var max_signed_rail: float = -1e9
	var rail_finite: bool = true
	for _t: int in 120:
		await get_tree().physics_frame
		pc_rail.step(1.0 / 60.0, target_w, wall_fwd, 30.0, test_e, tgt_i, 3, false, peers_empty)
		if not pc_rail.world_pos.is_finite():
			rail_finite = false
		var sd: float = Vector3(pc_rail.world_pos.x - wall_w.x, 0.0, pc_rail.world_pos.z - wall_w.z).dot(wall_fwd)
		max_signed_rail = maxf(max_signed_rail, sd)

	_check_wall(rail_finite, "Phase 3B thin barrier sheet no NaN/Inf")
	_check_wall(max_signed_rail < 0.0, "Phase 3B cruiser did not tunnel through 0-thickness barrier sheet (max_signed=%.2f m < 0.0)" % max_signed_rail)
	_check_wall(pc_rail.wall_hits >= 1, "Phase 3B cruiser registered thin barrier hit (wall_hits=%d)" % pc_rail.wall_hits)

	pc_rail.queue_free()
	sheet_body.queue_free()
	await get_tree().physics_frame
	await get_tree().physics_frame

	print("POLICE WALL %s" % ("PASS" if wall_fails == 0 else "FAIL (%d)" % wall_fails))


func _run_lane_test() -> void:
	# Pick a long edge (>= 60 samples ~240 m) and chase a moving target from 60 m behind
	var test_e: int = -1
	var best_len: int = 0
	for e: int in RoadGraph.e_pts.size():
		if RoadGraph.e_pts[e].size() > best_len:
			best_len = RoadGraph.e_pts[e].size()
			test_e = e
	if test_e < 0 or best_len < 60:
		_check(false, "Phase 4 found long road edge for lane weave test")
		return

	var step_m: float = maxf(RoadGraph.e_step[test_e], 0.1)
	var cop_i0: int = 4
	var cop_s0: float = float(cop_i0) * step_m
	var p_s: float = cop_s0 + 60.0
	var elen: float = RoadGraph.edge_length(test_e)
	var c0: Vector3 = RoadGraph.sample(test_e, cop_s0)
	var t0: Vector3 = RoadGraph.tangent(test_e, cop_i0)
	t0.y = 0.0
	t0 = t0.normalized() if t0.length_squared() > 1e-4 else Vector3.FORWARD
	var rt0: Vector3 = RoadGraph.right(test_e, cop_i0)
	rt0.y = 0.0
	rt0 = rt0.normalized() if rt0.length_squared() > 1e-4 else Vector3.RIGHT
	var init_lat: float = clampf(RoadGraph.lane_offset(test_e, cop_i0, 1), -PoliceCar.MAX_LATERAL_M, PoliceCar.MAX_LATERAL_M)
	var start_w: Vector3 = c0 + rt0 * init_lat

	Origin.offset = Vector3(floorf(start_w.x / 1024.0), 0.0, floorf(start_w.z / 1024.0)) * 1024.0
	var pc := PoliceCar.new()
	add_child(pc)
	pc.setup(0, start_w, t0, 34.0, test_e, cop_i0)
	var peers_empty: Array[PoliceCar] = []

	var max_lane_err: float = 0.0
	var max_lat: float = 0.0
	var max_hdg_deg: float = 0.0
	var yaw_reversals: int = 0
	var prev_yaw_sign: int = 0
	var dt: float = 1.0 / 60.0
	var p_speed: float = 28.0
	for _t: int in 150:
		await get_tree().physics_frame
		p_s = minf(p_s + p_speed * dt, elen - 8.0)
		var pi: int = clampi(roundi(p_s / step_m), 0, RoadGraph.e_pts[test_e].size() - 1)
		var pc_pos: Vector3 = RoadGraph.sample(test_e, p_s)
		var prt: Vector3 = RoadGraph.right(test_e, pi)
		prt.y = 0.0
		var p_lat: float = clampf(RoadGraph.lane_offset(test_e, pi, 1), -PoliceCar.MAX_LATERAL_M, PoliceCar.MAX_LATERAL_M)
		var pw: Vector3 = pc_pos + (prt.normalized() if prt.length_squared() > 1e-4 else Vector3.RIGHT) * p_lat
		var pt: Vector3 = RoadGraph.tangent(test_e, pi)
		pt.y = 0.0
		pt = pt.normalized() if pt.length_squared() > 1e-4 else Vector3.FORWARD

		var prev_fwd := Vector2(pc.world_fwd.x, pc.world_fwd.z).normalized()
		pc.step(dt, pw, pt, p_speed, test_e, pi, 2, false, peers_empty)
		var cur_fwd := Vector2(pc.world_fwd.x, pc.world_fwd.z).normalized()
		var yaw_rate: float = prev_fwd.angle_to(cur_fwd) / dt
		if absf(yaw_rate) > 0.25:
			var ys: int = 1 if yaw_rate > 0.0 else -1
			if prev_yaw_sign != 0 and ys != prev_yaw_sign:
				yaw_reversals += 1
			prev_yaw_sign = ys

		max_lane_err = maxf(max_lane_err, pc.last_lane_err_m)
		max_lat = maxf(max_lat, pc.last_lateral_m)
		if pc.edge >= 0 and pc.edge < RoadGraph.e_pts.size():
			var rt_tan: Vector3 = RoadGraph.tangent(pc.edge, clampi(pc.edge_idx, 0, RoadGraph.e_pts[pc.edge].size() - 1))
			var rt_xz := Vector2(rt_tan.x, rt_tan.z)
			if rt_xz.length_squared() > 1e-4:
				var dev: float = rad_to_deg(absf(cur_fwd.angle_to(rt_xz.normalized())))
				if dev > 90.0:
					dev = 180.0 - dev
				max_hdg_deg = maxf(max_hdg_deg, dev)

	_check(max_lane_err < 3.5, "Phase 4 moving chase stayed < 3.5 m from lane centre (max=%.2f m)" % max_lane_err)
	_check(max_lat <= PoliceCar.MAX_LATERAL_M + 0.15, "Phase 4 moving chase stayed within 4 m spline limit (max=%.2f m)" % max_lat)
	_check(max_hdg_deg < 28.0 and yaw_reversals <= 4, "Phase 4 moving chase didn't weave off spline (max_hdg=%.1f deg, yaw_reversals=%d)" % [max_hdg_deg, yaw_reversals])
	pc.queue_free()
	await get_tree().physics_frame
	await get_tree().physics_frame


func _find_far_road_point(from_w: Vector3, min_d: float, max_d: float) -> Vector3:
	for e: int in RoadGraph.e_pts.size():
		var pts: PackedVector3Array = RoadGraph.e_pts[e]
		for i: int in range(0, pts.size(), 4):
			var p: Vector3 = pts[i]
			var d: float = p.distance_to(from_w)
			if d >= min_d and d <= max_d:
				return p
	return from_w + Vector3(420.0, 0.0, 0.0)


func _count_police_nodes(pm: PoliceManager) -> int:
	var n: int = 0
	for c: Node in pm.get_children():
		if c is PoliceCar:
			n += 1
	return n


func _finish(real_settings_path: String, settings_snap: Dictionary, real_wallet_path: String, saved_cash: int) -> void:
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP_SETTINGS))
	Settings.config_path = real_settings_path
	Settings.restore(settings_snap)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP_PROGRESS))
	Wallet.config_path = real_wallet_path
	Wallet.cash = saved_cash
	print("POLICE %s" % ("PASS" if fails == 0 else "FAIL (%d)" % fails))
	get_tree().quit(1 if fails > 0 else 0)
