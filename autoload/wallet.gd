extends Node
## Cash and best race times, saved to user://progress.cfg (never the settings cfg).

signal cash_changed(amount: int)

const PROGRESS_PATH: String = "user://progress.cfg"
const START_CASH: int = 10000

var config_path: String = PROGRESS_PATH  # tests point this at a temp file
var cash: int = START_CASH
var best_times: Dictionary = {}  # race id -> seconds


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
	var cfg := ConfigFile.new()
	if cfg.load(config_path) != OK:
		return
	var c: Variant = cfg.get_value("wallet", "cash", START_CASH)
	if c is int or c is float:
		cash = maxi(int(c), 0)
	for id: String in cfg.get_section_keys("best_times"):
		var t: Variant = cfg.get_value("best_times", id)
		if (t is float or t is int) and float(t) > 0.0:
			best_times[id] = float(t)
	cash_changed.emit(cash)


func save_progress() -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("wallet", "cash", cash)
	for id: String in best_times:
		cfg.set_value("best_times", id, best_times[id])
	cfg.save(config_path)
