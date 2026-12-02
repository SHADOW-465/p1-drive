extends Node
## Shop gate: cars cannot be bought without cash, buying deducts and records ownership, Engine / Brakes / Tyres
## Lv1-3 change the Car numbers as specified (and applying twice does not stack), everything survives a wallet
## save/reload onto a fresh car, Free Play off hides unowned cars, the buildings place on Map 1 and the menus work.
## Wallet uses a temp file, never the real progress.cfg or settings.cfg. Run with --map=triland.
## Prints SHOP PASS / SHOP FAIL (n).

const TMP: String = "user://shop_test.cfg"
const CAR_ID: String = "mclaren_600lt"

var fails: int = 0
var driven: String = ""


func _check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1


func _near(a: float, b: float) -> bool:
	return absf(a - b) <= absf(b) * 1e-5 + 1e-6


func _ready() -> void:
	var real_path: String = Wallet.config_path
	var real_free: bool = Settings.free_play
	Wallet.config_path = TMP
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP))
	Wallet.load_progress()
	var id: String = CAR_ID if CarRegistry.is_available(CAR_ID) else "p1"
	var price: int = Wallet.price(id)
	_check(Wallet.owned_cars == [Wallet.STARTER_CAR] and Wallet.cash == 10000, "fresh wallet: starter car only, $10,000")
	_check(Wallet.price("koenigsegg_gemera") == 120000 and Wallet.price("mclaren_p1_vecarz") == 60000 and Wallet.price("mclaren_600lt") == 25000 and Wallet.price(Wallet.STARTER_CAR) == 0 and Wallet.price("p1") == 0, "prices in cars.json")
	_check(not Wallet.buy_car("koenigsegg_gemera") and Wallet.cash == 10000 and not Wallet.owns("koenigsegg_gemera"), "cannot buy the Gemera with $10,000")
	_check(not Wallet.buy_car("no_such_car") and Wallet.owns(Wallet.STARTER_CAR) and not Wallet.buy_car(Wallet.STARTER_CAR), "unknown / already owned car refused")
	if id != "p1":
		_check(not Wallet.buy_car(id) and Wallet.cash == 10000, "cannot buy the 600LT with $10,000")
		Wallet.add_cash(20000)
		_check(Wallet.buy_car(id) and Wallet.cash == 30000 - price and Wallet.owns(id), "buy 600LT: $25,000 deducted, now owned")
		_check(not Wallet.buy_car(id) and Wallet.cash == 30000 - price, "buying it twice refused, no charge")

	# upgrades on a real car
	var car: Car = CarRegistry.instantiate(id)
	add_child(car)
	car.freeze = true
	car.player_controlled = false
	var p0: float = car.max_power
	var f0: float = car.max_force
	var l0: float = car.limiter_kmh
	var bf0: float = car.brake_front
	var br0: float = car.brake_rear
	var g0: float = car.rear_grip_normal
	var d0: float = car.rear_grip_drift
	var h0: float = car.rear_grip_handbrake
	var top0: float = car.gear_tops[car.gear_tops.size() - 1]
	CarUpgrades.apply(car, id)
	_check(_near(car.max_power, p0) and _near(car.limiter_kmh, l0) and _near(car.brake_front, bf0) and _near(car.rear_grip_normal, g0), "level 0 leaves the stock numbers")
	Wallet.add_cash(60000)
	var cash: int = Wallet.cash
	var spent: int = 0
	for lv: int in range(1, 4):
		var e_price: int = (CarUpgrades.PRICES["engine"] as Array)[lv - 1]
		_check(CarUpgrades.buy(car, id, "engine"), "engine Lv%d bought" % lv)
		spent += e_price
		_check(_near(car.max_power, p0 * (1.0 + 0.08 * lv)) and _near(car.max_force, f0 * (1.0 + 0.08 * lv)), "engine Lv%d: +%d%% power and force" % [lv, 8 * lv])
		_check(_near(car.limiter_kmh, l0 + 10.0 * lv) and _near(car.gear_tops[car.gear_tops.size() - 1], top0 + 10.0 * lv) and _near(car.drivetrain.gear_tops[car.gear_tops.size() - 1], top0 + 10.0 * lv), "engine Lv%d: limiter and top gear +%d km/h" % [lv, 10 * lv])
		CarUpgrades.apply(car, id)
		CarUpgrades.apply(car, id)
		_check(_near(car.max_power, p0 * (1.0 + 0.08 * lv)) and _near(car.limiter_kmh, l0 + 10.0 * lv), "engine Lv%d: applying again does not stack" % lv)
	_check(not CarUpgrades.buy(car, id, "engine") and Wallet.upgrade_level(id, "engine") == 3, "engine past Lv3 refused")
	for lv: int in range(1, 4):
		CarUpgrades.buy(car, id, "brakes")
		CarUpgrades.buy(car, id, "tyres")
		spent += (CarUpgrades.PRICES["brakes"] as Array)[lv - 1] + (CarUpgrades.PRICES["tyres"] as Array)[lv - 1]
		if lv == 1:
			_check(_near(car.brake_front, bf0 * 1.1) and _near(car.brake_rear, br0 * 1.1), "brakes Lv1: +10% front and rear")
			_check(_near(car.rear_grip_normal, g0 * 1.08) and _near(car.rear_grip_drift, d0 * 1.08), "tyres Lv1: +8% rear grip (normal and drift)")
	_check(_near(car.brake_front, bf0 * 1.3) and _near(car.brake_rear, br0 * 1.3), "brakes Lv3: +30%")
	_check(_near(car.rear_grip_normal, g0 * 1.24) and _near(car.rear_grip_drift, d0 * 1.24) and _near(car.rear_grip_handbrake, h0), "tyres Lv3: +24% rear grip, handbrake grip untouched")
	_check(_near(car.max_power, p0 * 1.24) and _near(car.limiter_kmh, l0 + 30.0), "engine numbers untouched by brakes / tyres")
	_check(spent == 25000 + 17000 + 17000 and Wallet.cash == cash - spent, "total spent $%d, cash deducted exactly" % spent)

	# broke: refused, nothing changes
	var other: String = "bentley_exp10_speed6"
	Wallet.set_upgrade_level(other, "engine", 0)
	Wallet.spend(Wallet.cash)
	var cp: int = Wallet.cash
	_check(not CarUpgrades.buy(car, other, "engine") and Wallet.upgrade_level(other, "engine") == 0 and Wallet.cash == cp, "no cash -> no upgrade")

	# save, reload, fresh car
	Wallet.add_cash(500)
	Wallet.cash = 0
	Wallet.owned_cars = [Wallet.STARTER_CAR]
	Wallet.upgrades = {}
	Wallet.load_progress()
	_check(Wallet.cash == 500 and Wallet.owns(id) and Wallet.upgrade_level(id, "engine") == 3 and Wallet.upgrade_level(id, "brakes") == 3 and Wallet.upgrade_level(id, "tyres") == 3, "owned cars + upgrade levels survive reload")
	var fresh: Car = CarRegistry.instantiate(id)
	add_child(fresh)
	fresh.freeze = true
	fresh.player_controlled = false
	CarUpgrades.apply(fresh, id)
	_check(_near(fresh.max_power, p0 * 1.24) and _near(fresh.limiter_kmh, l0 + 30.0) and _near(fresh.brake_front, bf0 * 1.3) and _near(fresh.rear_grip_normal, g0 * 1.24), "reloaded levels re-applied to a fresh car")
	_check(_near(car.max_power, p0 * 1.24), "old car unchanged")
	fresh.queue_free()
	car.queue_free()
	var bad := ConfigFile.new()
	bad.set_value("wallet", "owned_cars", "nope")
	bad.set_value("upgrades", "x", 7)
	bad.set_value("upgrades", "y", {"engine": 99})
	bad.save(TMP)
	Wallet.load_progress()
	_check(Wallet.owned_cars == [Wallet.STARTER_CAR] and Wallet.upgrade_level("y", "engine") == 3 and Wallet.upgrade_level("x", "engine") == 0, "malformed save entries ignored / clamped")
	Wallet.cash = 0
	Wallet.owned_cars = [Wallet.STARTER_CAR]
	Wallet.upgrades = {}

	# Free Play off hides unowned cars in the pause menu
	var pm := (load("res://ui/pause_menu.tscn") as PackedScene).instantiate() as PauseMenu
	add_child(pm)
	await get_tree().process_frame
	Settings.free_play = true
	pm._sync_from_settings()
	_check(pm._car_ids == CarRegistry.available_ids(), "free play on: every available car listed (%d)" % pm._car_ids.size())
	Settings.free_play = false
	pm._sync_from_settings()
	var expect := PackedStringArray()
	for cid: String in CarRegistry.available_ids():
		if Wallet.owns(cid):
			expect.append(cid)
	_check(pm._car_ids == expect and not pm._car_ids.has("koenigsegg_gemera") and not pm._car_ids.has("mclaren_600lt"), "free play off: only owned cars %s" % str(pm._car_ids))
	Wallet.owned_cars.append("mclaren_600lt")
	pm._sync_from_settings()
	_check(pm._car_ids.has("mclaren_600lt") or not CarRegistry.is_available("mclaren_600lt"), "bought car shows up after a refresh")
	Settings.free_play = real_free
	pm.queue_free()
	Wallet.owned_cars = [Wallet.STARTER_CAR]

	await _buildings_and_menus()
	Wallet.config_path = real_path
	Wallet.load_progress()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP))
	print("SHOP %s" % ("PASS" if fails == 0 else "FAIL (%d)" % fails))
	get_tree().quit(1 if fails > 0 else 0)


func _buildings_and_menus() -> void:
	if OsmWorld.DIR != OsmWorld.MAP_DIRS["triland"]:
		_check(false, "run with --map=triland")
		return
	var car: Car = (load("res://cars/p1/p1.tscn") as PackedScene).instantiate() as Car
	car.player_controlled = false
	car.freeze = true
	add_child(car)
	var dmenu := DealershipMenu.new()
	dmenu.drive_cb = func(i: String) -> void: driven = i
	var tmenu := TuneMenu.new()
	var cl := CanvasLayer.new()
	add_child(cl)
	cl.add_child(dmenu)
	cl.add_child(tmenu)
	var taken: Array[Vector3] = []
	var spots: Array[Dealership] = []
	for kind: String in ["dealer", "shop"]:
		var d := Dealership.new()
		d.kind = kind
		add_child(d)
		_check(d.place(RoadGraph.spawn_pos, taken), "%s placed on Map 1 at (%.1f, %.1f, %.1f)" % [kind, d.world_pos.x, d.world_pos.y, d.world_pos.z])
		d.car = car
		d.menu = dmenu if kind == "dealer" else tmenu
		taken.append(d.world_pos)
		spots.append(d)
		car.teleport(Transform3D(d.global_transform.basis, d.to_global(Vector3(0.0, 0.5, 5.0))))
		_check(d.car_in_bay(), "%s: parked car is in the bay" % kind)
		car.teleport(Transform3D(d.global_transform.basis, d.to_global(Vector3(0.0, 0.5, -8.0))))
		_check(not d.car_in_bay(), "%s: car on the road is not in the bay" % kind)
	_check(Vector2(taken[0].x - taken[1].x, taken[0].z - taken[1].z).length() >= Dealership.AVOID, "dealer and shop are %.0f m apart" % Vector2(taken[0].x - taken[1].x, taken[0].z - taken[1].z).length())
	var dealers: int = MapData.pois.filter(func(p: Dictionary) -> bool: return p["kind"] == "dealer" or p["kind"] == "shop").size()
	_check(dealers == 2, "dealer + shop POIs on the map (%d)" % dealers)

	# dealership menu: Gemera greyed / unbuyable on $10,000, buy a car with cash, drive it
	car.set_meta("car_id", "p1")
	Wallet.cash = 10000
	dmenu.open(car)
	_check(get_tree().paused and not car.visible, "dealership menu open: game paused, player car hidden for the preview")
	if CarRegistry.is_available("koenigsegg_gemera"):
		dmenu._select("koenigsegg_gemera")
		_check(dmenu._buy.disabled and dmenu._drive.disabled and dmenu._preview != null, "Gemera: Buy and Drive disabled on $10,000, preview shown")
		Wallet.cash = 130000
		dmenu._select("koenigsegg_gemera")
		_check(not dmenu._buy.disabled and dmenu._drive.disabled, "with $130,000 Buy is enabled, Drive not yet")
		dmenu._on_buy()
		_check(Wallet.cash == 10000 and Wallet.owns("koenigsegg_gemera") and not dmenu._drive.disabled and dmenu._buy.disabled, "bought: $120,000 deducted, Drive enabled")
		dmenu._on_drive()
		_check(driven == "koenigsegg_gemera" and not get_tree().paused and car.visible and dmenu._preview == null, "Drive: callback got the id, menu closed, game unpaused, preview freed")
	# tune menu
	Wallet.cash = 3000
	tmenu.open(car)
	_check(get_tree().paused and tmenu._rows["engine"]["btn"].text.contains("$3,000") and not tmenu._rows["engine"]["btn"].disabled and tmenu._rows["brakes"]["btn"].text.contains("$2,000"), "tune menu shows Lv1 prices")
	var p_before: float = car.max_power
	tmenu._on_upgrade("engine")
	_check(Wallet.cash == 0 and car.max_power > p_before * 1.07 and tmenu._rows["engine"]["btn"].disabled, "engine Lv1 bought through the menu: power up, $0 left, next level disabled")
	tmenu._cancel()
	_check(not get_tree().paused, "tune menu closed, game unpaused")
	Wallet.upgrades = {}
	for d: Dealership in spots:
		d.queue_free()
	car.queue_free()
