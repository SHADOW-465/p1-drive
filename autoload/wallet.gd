extends Node
## Cash, best race times, owned cars and tuning levels, saved to user://progress.cfg (never the settings cfg).

signal cash_changed(amount: int)

const PROGRESS_PATH: String = "user://progress.cfg"
const START_CASH: int = 10000
const STARTER_CAR: String = "bentley_exp10_speed6"

var config_path: String = PROGRESS_PATH  # tests point this at a temp file
var cash: int = START_CASH
var best_times: Dictionary = {}  # race id -> seconds
var owned_cars: Array[String] = [STARTER_CAR]
var upgrades: Dictionary = {}  # car id -> {"engine": 0..3, "brakes": 0..3, "tyres": 0..3}; missing = level 0


func _ready() -> void:
	load_progress()


func add_cash(amount: int) -> void:
	if amount > 0:
		cash += amount
		save_progress()
		cash_changed.emit(cash)


## False (and nothing spent) when the wallet cannot cover it; cash never goes negative.
func spend(amount: int) -> bool:
	if amount < 0 or amount > cash:
		return false
	cash -= amount
	save_progress()
	cash_changed.emit(cash)
	return true


## Keeps the faster time; true when this one is a new best.
func record_time(race_id: String, seconds: float) -> bool:
	if best_times.has(race_id) and float(best_times[race_id]) <= seconds:
		return false
	best_times[race_id] = seconds
	save_progress()
	return true


## Free cars (price 0: the starter and the code-built P1) are always owned.
func owns(id: String) -> bool:
	return owned_cars.has(id) or price(id) <= 0


func price(id: String) -> int:
	return int(CarRegistry.get_def(id).get("price", 0))


## False (nothing changes) when the car is unknown, already owned or unaffordable.
func buy_car(id: String) -> bool:
	if CarRegistry.get_def(id).is_empty() or owns(id) or not spend(price(id)):
		return false
	owned_cars.append(id)
	save_progress()
	return true


func upgrade_level(id: String, part: String) -> int:
	return int((upgrades.get(id, {}) as Dictionary).get(part, 0))


func set_upgrade_level(id: String, part: String, level: int) -> void:
	var d: Dictionary = upgrades.get(id, {})
	d[part] = clampi(level, 0, 3)
	upgrades[id] = d
	save_progress()


## 12345 -> "$12,345"
func money(c: int) -> String:
	var s: String = str(c)
	for i: int in range(s.length() - 3, 0, -3):
		s = s.insert(i, ",")
	return "$" + s


func best_time(race_id: String) -> float:
	return float(best_times.get(race_id, -1.0))


func load_progress() -> void:
	cash = START_CASH
	best_times = {}
	owned_cars = [STARTER_CAR]
	upgrades = {}
	var cfg := ConfigFile.new()
	if cfg.load(config_path) != OK:
		return
	var c: Variant = cfg.get_value("wallet", "cash", START_CASH)
	if c is int or c is float:
		cash = maxi(int(c), 0)
	for id: String in cfg.get_section_keys("best_times") if cfg.has_section("best_times") else PackedStringArray():
		var t: Variant = cfg.get_value("best_times", id)
		if (t is float or t is int) and float(t) > 0.0:
			best_times[id] = float(t)
	var oc: Variant = cfg.get_value("wallet", "owned_cars", [])
	if oc is Array:
		for id: Variant in oc:
			if id is String and not owned_cars.has(id):
				owned_cars.append(id)
	for id: String in cfg.get_section_keys("upgrades") if cfg.has_section("upgrades") else PackedStringArray():
		var lv: Variant = cfg.get_value("upgrades", id)
		if lv is Dictionary:
			var d := {}
			for part: String in CarUpgrades.PARTS:
				d[part] = clampi(int((lv as Dictionary).get(part, 0)), 0, 3)
			upgrades[id] = d
	cash_changed.emit(cash)


func save_progress() -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("wallet", "cash", cash)
	cfg.set_value("wallet", "owned_cars", owned_cars)
	for id: String in upgrades:
		cfg.set_value("upgrades", id, upgrades[id])
	for id: String in best_times:
		cfg.set_value("best_times", id, best_times[id])
	cfg.save(config_path)
