class_name CarUpgrades
extends RefCounted
## Auto-shop tuning. Levels live in Wallet.upgrades; apply() rewrites the Car's numbers from the stock values it
## remembers on first use (meta "base_tune"), so it is idempotent and never touches data/cars.json.
## Call it once the car is in the tree: GlbBody sets the stock numbers in its _ready.

const PARTS: PackedStringArray = ["engine", "brakes", "tyres"]
const LABELS: Dictionary = {"engine": "Engine", "brakes": "Brakes", "tyres": "Tyres"}
const INFO: Dictionary = {
	"engine": "+8% power and drive force, +10 km/h top speed per level",
	"brakes": "+10% brake force per level",
	"tyres": "+8% rear grip per level",
}
const PRICES: Dictionary = {"engine": [3000, 7000, 15000], "brakes": [2000, 5000, 10000], "tyres": [2000, 5000, 10000]}
const MAX_LEVEL: int = 3


static func apply(car: Car, id: String) -> void:
	if not car.has_meta("base_tune"):
		car.set_meta("base_tune", {
			"power": car.max_power, "force": car.max_force, "limiter": car.limiter_kmh, "gears": car.gear_tops.duplicate(),
			"bf": car.brake_front, "br": car.brake_rear, "grip": car.rear_grip_normal, "drift": car.rear_grip_drift,
		})
	var b: Dictionary = car.get_meta("base_tune")
	var e: int = Wallet.upgrade_level(id, "engine")
	var k: int = Wallet.upgrade_level(id, "brakes")
	var t: int = Wallet.upgrade_level(id, "tyres")
	car.max_power = float(b["power"]) * (1.0 + 0.08 * e)
	car.max_force = float(b["force"]) * (1.0 + 0.08 * e)
	car.limiter_kmh = float(b["limiter"]) + 10.0 * e
	var tops: PackedFloat32Array = (b["gears"] as PackedFloat32Array).duplicate()
	if not tops.is_empty():
		tops[tops.size() - 1] += 10.0 * e  # top gear must reach the raised limiter
	car.gear_tops = tops
	car.drivetrain.gear_tops = tops
	car.brake_front = float(b["bf"]) * (1.0 + 0.10 * k)
	car.brake_rear = float(b["br"]) * (1.0 + 0.10 * k)
	car.rear_grip_normal = float(b["grip"]) * (1.0 + 0.08 * t)
	car.rear_grip_drift = float(b["drift"]) * (1.0 + 0.08 * t)


## Price of the next level of a part, or -1 at max level.
static func next_price(id: String, part: String) -> int:
	var lv: int = Wallet.upgrade_level(id, part)
	return -1 if lv >= MAX_LEVEL else int((PRICES[part] as Array)[lv])


## Pays for the next level and re-applies to the car. False (nothing changes) at max level or without cash.
static func buy(car: Car, id: String, part: String) -> bool:
	var p: int = next_price(id, part)
	if p < 0 or not Wallet.spend(p):
		return false
	Wallet.set_upgrade_level(id, part, Wallet.upgrade_level(id, part) + 1)
	apply(car, id)
	return true
