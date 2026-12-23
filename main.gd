extends Node3D
## Composes world + car + camera + UI; boot/respawn flow; dev args (T19).

@onready var car: Car = $P1
@onready var world: TileStreamer = $World
@onready var sky: DayNight = $Sky
var rig: CameraRig
var hud: HUD
var pause_menu: PauseMenu
var full_map: FullMap
var garage: Garage
var garage_menu: GarageMenu
var dealership: Dealership
var auto_shop: Dealership
var race_manager: RaceManager
var traffic_manager: TrafficManager
var pedestrian_crowd: PedestrianCrowd
var police_manager: PoliceManager
var _fade: ColorRect
var _boot_ready: bool = false
var _fade_a: float = 1.0
const AUTOPILOT_OVERRIDE_DEADZONE: float = 0.15

var _autodrive: Autodrive = null
var _autopilot: Autodrive = null  # player autopilot (F6); null = off. Separate from the --autodrive test driver.
var spawn: Transform3D
var _frames: int = 0
var _shot_at: int = 0
var fall_count: int = 0
var _fall_cool: float = 0.0


func _ready() -> void:
	get_tree().auto_accept_quit = false
	get_window().title = "Redline Atlas"  # ponytail: overrides the engine's " (DEBUG)" suffix
	var ic := load("res://icon.png") as Texture2D  # null until the editor has imported it (headless runs)
	if ic != null:
		DisplayServer.set_icon(ic.get_image())
	Origin.reset()
	car.set_meta("car_id", "p1")
	_install_car(Settings.arg_value("--car", Settings.car_id))
	CarPaint.apply_saved(car)
	CarUpgrades.apply(car, str(car.get_meta("car_id", "p1")))
	var spawn_w: Vector3 = Vector3(0.0, 20.0, 0.0)
	var spawn_fwd: Vector3 = Vector3.FORWARD
	# Every spawn goes through RoadMesher.spawn_pose: a lane of a real road stretch, never a junction pad or a sidewalk.
	var pose: Dictionary = {}
	if RoadGraph.spawn_edge >= 0:
		pose = RoadMesher.spawn_pose(RoadGraph.spawn_pos, RoadGraph.spawn_fwd.dot(RoadGraph.tangent(RoadGraph.spawn_edge, RoadGraph.spawn_i)))
	elif not RoadGraph.e_pts.is_empty():
		pose = RoadMesher.spawn_pose(RoadGraph.e_pts[0][mini(10, RoadGraph.e_pts[0].size() - 1)])
	var arg_sp: String = Settings.arg_value("--spawn", "")
	if arg_sp != "":
		var sp_parts: PackedStringArray = arg_sp.split(",")
		if sp_parts.size() >= 2:
			# --spawn=x,z[,dir[,y]]: dir -1 drives against the edge order; y picks the deck of stacked roads.
			var sp_y: float = float(sp_parts[3]) if sp_parts.size() >= 4 else 0.0
			var sp_pose: Dictionary = RoadMesher.spawn_pose(Vector3(float(sp_parts[0]), sp_y, float(sp_parts[1])), -1.0 if sp_parts.size() >= 3 and float(sp_parts[2]) < 0.0 else 1.0)
			if not sp_pose.is_empty():
				pose = sp_pose
	if not pose.is_empty():
		spawn_w = pose["pos"]
		spawn_fwd = pose["fwd"]
	Origin.offset = Vector3(floorf(spawn_w.x / TileGen.TILE), 0.0, floorf(spawn_w.z / TileGen.TILE)) * TileGen.TILE
	spawn_fwd.y = 0.0
	if spawn_fwd.length_squared() < 1e-4:
		spawn_fwd = Vector3.FORWARD
	spawn = Transform3D(Basis.looking_at(spawn_fwd.normalized(), Vector3.UP), Origin.to_local(spawn_w) + Vector3(0.0, 0.38, 0.0))
	car.freeze = true
	car.teleport(spawn)
	world.target = car
	if OsmWorld.enabled:
		add_child(T3dBridge.new(car))  # Terrain3D spike: clipmap ground + collision

	rig = CameraRig.new()
	rig.car = car
	var arg_cam: String = Settings.arg_value("--cam", "")
	if arg_cam == "cockpit":
		rig.set_mode(CameraRig.Mode.COCKPIT)
	elif arg_cam == "hood":
		rig.set_mode(CameraRig.Mode.HOOD)
	add_child(rig)
	rig.snap()

	var ui := CanvasLayer.new()
	ui.name = "UI"
	add_child(ui)
	hud = (preload("res://ui/hud.tscn") as PackedScene).instantiate() as HUD
	hud.car = car
	hud.sky = sky
	ui.add_child(hud)
	pause_menu = (preload("res://ui/pause_menu.tscn") as PackedScene).instantiate() as PauseMenu
	pause_menu.respawn_requested.connect(_respawn)
	pause_menu.car_selected.connect(_swap_car)
	pause_menu.quit_requested.connect(quit_game)
	pause_menu.time_set_requested.connect(sky.set_time)
	ui.add_child(pause_menu)
	full_map = FullMap.new()
	full_map.name = "FullMap"
	full_map.car = car
	pause_menu.map.car = car
	ui.add_child(full_map)
	garage_menu = GarageMenu.new()
	garage_menu.name = "GarageMenu"
	ui.add_child(garage_menu)
	if RoadGraph.spawn_edge >= 0:
		garage = Garage.new()
		garage.name = "Garage"
		add_child(garage)
		if garage.place(RoadGraph.spawn_pos):
			garage.car = car
			garage.menu = garage_menu
			print("GARAGE at world (%.1f, %.1f, %.1f)" % [garage.world_pos.x, garage.world_pos.y, garage.world_pos.z])
		else:
			garage.queue_free()
			garage = null
		var taken: Array[Vector3] = []
		if garage != null:
			taken.append(garage.world_pos)
		var dmenu := DealershipMenu.new()
		dmenu.name = "DealershipMenu"
		dmenu.drive_cb = _drive_from_dealer
		ui.add_child(dmenu)
		dealership = _place_shop("dealer", dmenu, taken)
		var tmenu := TuneMenu.new()
		tmenu.name = "TuneMenu"
		ui.add_child(tmenu)
		auto_shop = _place_shop("shop", tmenu, taken)

	race_manager = RaceManager.new()
	race_manager.name = "RaceManager"
	add_child(race_manager)
	if race_manager.setup():
		race_manager.car = car
		hud.race = race_manager
	else:
		race_manager.queue_free()
		race_manager = null

	traffic_manager = TrafficManager.new()
	traffic_manager.name = "TrafficManager"
	add_child(traffic_manager)
	traffic_manager.car = car

	pedestrian_crowd = PedestrianCrowd.new()
	pedestrian_crowd.name = "PedestrianCrowd"
	add_child(pedestrian_crowd)
	pedestrian_crowd.car = car

	police_manager = PoliceManager.new()
	police_manager.name = "PoliceManager"
	add_child(police_manager)
	police_manager.car = car
	police_manager.traffic = traffic_manager
	police_manager.peds = pedestrian_crowd
	police_manager.respawn_cb = _respawn
	hud.set_police(police_manager)

	_fade = ColorRect.new()
	_fade.name = "Fade"
	_fade.color = Color(0.0, 0.0, 0.0, 1.0)
	_fade.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_fade.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	ui.add_child(_fade)

	if Settings.has_arg("--autodrive"):
		car.player_controlled = false
		_autodrive = Autodrive.new()
		_autodrive.sync_to_world(spawn_w, spawn_fwd)

	_shot_at = int(Settings.arg_value("--shot", "0"))
	Settings.apply_all(self)
	var arg_w: String = Settings.arg_value("--weather", "")
	if arg_w != "":
		Settings.weather_mode = arg_w
	var arg_h: String = Settings.arg_value("--hour", "")
	if arg_h != "":
		sky.set_time(float(arg_h))
	var wp_arg: String = Settings.arg_value("--waypoint", "")
	if wp_arg != "":
		var wp_parts: PackedStringArray = wp_arg.split(",")
		if wp_parts.size() >= 2:
			var car_w: Vector3 = Origin.to_world(car.global_position)
			GpsRoute.place(Vector2(car_w.x, car_w.z), Vector2(float(wp_parts[0]), float(wp_parts[1])))


## Roadside dealership / auto shop (Dealership.kind); null when no flat road is left for it.
func _place_shop(kind: String, menu: GarageMenu, taken: Array[Vector3]) -> Dealership:
	var d := Dealership.new()
	d.name = "Dealership" if kind == "dealer" else "AutoShop"
	d.kind = kind
	add_child(d)
	if not d.place(RoadGraph.spawn_pos, taken):
		d.queue_free()
		return null
	d.car = car
	d.menu = menu
	taken.append(d.world_pos)
	print("%s at world (%.1f, %.1f, %.1f)" % [kind.to_upper(), d.world_pos.x, d.world_pos.y, d.world_pos.z])
	return d


func _drive_from_dealer(id: String) -> void:
	Settings.car_id = id
	Settings.save_settings()
	_swap_car(id)


## Replace the player car with CarRegistry id (before refs are wired). Keeps the node name "P1" for tests.
func _install_car(id: String) -> void:
	id = CarRegistry.resolve(id)
	if str(car.get_meta("car_id", "p1")) == id:
		return
	var old: Car = car
	var nc: Car = CarRegistry.instantiate(id)
	nc.name = "P1"
	nc.transform = old.transform
	nc.freeze = old.freeze
	remove_child(old)
	old.queue_free()
	add_child(nc)
	car = nc


## Live swap from the settings menu: new car, refs rewired, put back on the road.
func _swap_car(id: String) -> void:
	if str(car.get_meta("car_id", "p1")) == CarRegistry.resolve(id):
		return
	_install_car(id)
	CarPaint.apply_saved(car)
	CarUpgrades.apply(car, str(car.get_meta("car_id", "p1")))
	if garage != null:
		garage.car = car
	for shop: Dealership in [dealership, auto_shop]:
		if shop != null:
			shop.car = car
	if race_manager != null:
		race_manager.car = car
	if traffic_manager != null:
		traffic_manager.car = car
	if pedestrian_crowd != null:
		pedestrian_crowd.car = car
	if police_manager != null:
		police_manager.car = car
	world.target = car
	rig.car = car
	hud.set_car(car)
	full_map.car = car
	pause_menu.map.car = car
	if _autodrive != null:
		car.player_controlled = false
	car.set_cockpit_active(rig.mode == CameraRig.Mode.COCKPIT)
	_respawn()


func _set_autopilot(on: bool) -> void:
	if on == (_autopilot != null) or _autodrive != null:
		return
	if on:
		var wpos: Vector3 = Origin.to_world(car.position)
		if RoadGraph.e_pts.is_empty() or RoadGraph.nearest_point(wpos, 30.0).is_empty():
			return  # no road under the car to follow
		_autopilot = Autodrive.new()
		_autopilot.sync_to_world(wpos, -car.global_basis.z)
		_autopilot.max_speed = Settings.autopilot_max_kmh / 3.6
	else:
		_autopilot = null
		car.in_throttle = 0.0
		car.in_brake = 0.0
		car.in_steer = 0.0
	car.player_controlled = _autopilot == null
	if hud != null:
		hud.autopilot_kmh = Settings.autopilot_max_kmh if _autopilot != null else 0.0


func _autopilot_step() -> void:
	# any real pedal/steer input hands control back
	if Input.get_action_strength("throttle") > AUTOPILOT_OVERRIDE_DEADZONE \
			or Input.get_action_strength("brake") > AUTOPILOT_OVERRIDE_DEADZONE \
			or Input.get_action_strength("steer_left") > AUTOPILOT_OVERRIDE_DEADZONE \
			or Input.get_action_strength("steer_right") > AUTOPILOT_OVERRIDE_DEADZONE:
		_set_autopilot(false)
		return
	_autopilot.max_speed = Settings.autopilot_max_kmh / 3.6
	if hud != null:
		hud.autopilot_kmh = Settings.autopilot_max_kmh
	_autopilot.drive(car)


func _respawn() -> void:
	_set_autopilot(false)
	var wpos: Vector3 = Origin.to_world(car.position)
	var xf: Transform3D = spawn
	var to_car: Vector3 = car.global_transform.basis.z * -1.0
	var pose: Dictionary = RoadMesher.spawn_pose(wpos, 1.0)
	if not pose.is_empty():
		# keep the heading the car had: respawn into the lane that runs that way
		if (pose["fwd"] as Vector3).dot(to_car) < 0.0:
			pose = RoadMesher.spawn_pose(wpos, -1.0)
		var fwd: Vector3 = pose["fwd"]
		fwd.y = 0.0
		if fwd.length_squared() < 1e-4:
			fwd = Vector3.FORWARD
		xf = Transform3D(Basis.looking_at(fwd.normalized(), Vector3.UP), Origin.to_local(pose["pos"]) + Vector3(0.0, 0.45, 0.0))
	car.teleport(xf)
	rig.snap()
	if _autodrive != null:
		_autodrive.sync_to_world(Origin.to_world(car.position))


## Offset from the road centreline into the right-hand lane (clears the highway median).
func _lane_shift(edge: int, fwd: Vector3, i: int = -1) -> Vector3:
	var flat := Vector3(fwd.x, 0.0, fwd.z)
	if flat.length_squared() < 1e-4:
		return Vector3.ZERO
	var dir: int = 1 if i < 0 or flat.dot(RoadGraph.tangent(edge, i)) >= 0.0 else -1
	return flat.normalized().cross(Vector3.UP) * RoadGraph.lane_offset(edge, i, dir)


func _physics_process(dt: float) -> void:
	if not _boot_ready:
		if world.is_ready():
			_boot_ready = true
			car.teleport(spawn)
			car.freeze = false
			rig.snap()
		return
	if Input.is_action_just_pressed("respawn"):
		_respawn()
	elif _fall_cool > 0.0:
		_fall_cool -= dt
	elif not car.freeze:
		_fall_guard()
	if _autodrive != null:
		_autodrive.drive(car)
	elif Input.is_action_just_pressed("autopilot_toggle"):
		_set_autopilot(_autopilot == null)
		if _autopilot != null:
			_autopilot.drive(car)
	elif Input.is_action_just_pressed("police_toggle"):
		Settings.police_enabled = not Settings.police_enabled
		Settings.save_settings()
		Settings.settings_changed.emit()
	elif _autopilot != null:
		_autopilot_step()


## Road deck when we are on one (including a river road built above the carve);
## otherwise the sculpted terrain. Tunnels and bridges use the deck only while
## the car is still up on it.
func surface_y(wpos: Vector3) -> float:
	var terrain_y: float = TerrainFn.base_height(wpos.x, wpos.z)
	var np: Dictionary = RoadGraph.nearest_point(wpos, 45.0)
	if np.is_empty():
		return terrain_y
	var rp: Vector3 = np["pos"]
	var horiz: float = Vector2(wpos.x - rp.x, wpos.z - rp.z).length()
	if horiz > 26.0:
		return terrain_y
	var road_y: float = rp.y
	var on_deck: bool = RoadGraph.e_elev[int(np["edge"])] == 1 or RoadGraph.e_kind[int(np["edge"])] == RoadGraph.KIND_TUNNEL
	if on_deck and wpos.y < road_y - 2.0:
		return terrain_y
	return road_y


func _fall_guard() -> void:
	var wpos: Vector3 = Origin.to_world(car.position)
	if wpos.y < surface_y(wpos) - 2.4:
		fall_count += 1
		_fall_cool = 1.0
		_respawn()


func _process(dt: float) -> void:
	if _boot_ready and _fade_a > 0.0:
		_fade_a = maxf(_fade_a - dt * 2.5, 0.0)
		_fade.color.a = _fade_a
		if _fade_a <= 0.0:
			_fade.visible = false
	if _boot_ready:
		_frames += 1
		if _frames == 2 and Settings.has_arg("--map") and full_map != null:
			full_map.open_map()
		if _shot_at > 0 and _frames == _shot_at:  # dev: --shot=<frame> saves logs/shot.png and quits
			get_viewport().get_texture().get_image().save_png("res://logs/shot.png")
			quit_game()


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		quit_game()


## Stops audio first: quitting with playing streams reports leaked playbacks.
func quit_game() -> void:
	get_tree().paused = false
	MapData.shutdown_bg()
	for p: Node in find_children("*", "AudioStreamPlayer", true, false):
		(p as AudioStreamPlayer).stop()
	await get_tree().create_timer(0.15).timeout
	get_tree().quit()
