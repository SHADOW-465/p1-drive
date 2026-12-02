extends Node3D
## Police chase gate: verifies PoliceCar procedural mesh budget (400-600 tris, 2 surfaces,
## cast_shadow OFF on low/medium), hard cap 3 cruisers, Phase 1 (--heat=1 stationary player
## gets BUSTED -> fine, respawn, heat 0), Phase 2 (teleport 400 m -> advance -> ESCAPED ->
## bonus, heat 0, 0 leaked PoliceCar nodes), and Wallet cash >= 0 clamp.
## Uses temp cfg files, never real settings.cfg or progress.cfg. Prints POLICE PASS / FAIL.

const TMP_SETTINGS: String = "user://police_test_settings.cfg"
const TMP_PROGRESS: String = "user://police_test_progress.cfg"

var fails: int = 0


func _check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1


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
	for _tick: int in 900:
		await get_tree().physics_frame
		if pm.heat >= 1:
			saw_heat1 = true
		max_active_p1 = maxi(max_active_p1, pm.active_count())
		for wp: Vector3 in pm.active_world_positions():
			if not wp.is_finite():
				any_nan = true
		if pm.busted_count >= 1:
			break

	_check(saw_heat1, "Phase 1 activated heat >= 1 (cli --heat=%s)" % Settings.arg_value("--heat", "none"))
	_check(max_active_p1 >= 1 and max_active_p1 <= PoliceManager.MAX_CRUISERS, "Phase 1 spawned cruiser within cap 3 (max %d)" % max_active_p1)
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

	# Hard cap check: heat clamps at 3 and cruisers never exceed 3
	pm.set_heat(5)
	_check(pm.heat == 3, "Heat clamped to MAX_HEAT=3 (%d)" % pm.heat)
	for _t: int in 90:
		await get_tree().physics_frame
	_check(pm.active_count() <= 3 and pm.active_count() >= 1, "Hard cap 3 cruisers enforced (%d)" % pm.active_count())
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

	_finish(real_settings_path, settings_snap, real_wallet_path, saved_cash)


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
