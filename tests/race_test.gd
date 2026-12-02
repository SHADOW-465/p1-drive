extends Node
## Race gate: every race of data/races.json is on the road graph (<15 m) and routable checkpoint to checkpoint, medal
## times follow the length formula; a race driven through its checkpoints (one of them crossed in a single huge step)
## pays by medal, saves the best time, survives a save/reload; slower than bronze and cancel pay nothing.
## Wallet uses a temp file, never the real progress.cfg or settings.cfg. Run with --map=triland.
## Prints RACE PASS / RACE FAIL (n).

const TMP: String = "user://race_test.cfg"
const MISS_M: float = 60.0

var fails: int = 0
var rm: RaceManager
var car: Car


func _check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1


func _frames(n: int) -> void:
	for i: int in n:
		await get_tree().physics_frame


func _put(w: Vector3) -> void:
	car.teleport(Transform3D(Basis.IDENTITY, Origin.to_local(w) + Vector3(0.0, 0.4, 0.0)))


func _ready() -> void:
	var real_path: String = Wallet.config_path
	Wallet.config_path = TMP
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP))
	Wallet.load_progress()
	_check(Wallet.cash == 10000 and Wallet.best_times.is_empty(), "fresh wallet starts at $10,000 with no times")
	Wallet.add_cash(-50)
	_check(Wallet.cash == 10000, "add_cash ignores negative")
	_check(not Wallet.spend(10001) and Wallet.cash == 10000, "spend more than cash refused, cash unchanged")
	_check(Wallet.spend(2000) and Wallet.cash == 8000, "spend 2000 -> 8000")
	Wallet.add_cash(2000)

	if OsmWorld.DIR != OsmWorld.MAP_DIRS["triland"]:
		_check(false, "run with --map=triland")
		_finish(real_path)
		return
	car = (load("res://cars/p1/p1.tscn") as PackedScene).instantiate() as Car
	car.player_controlled = false
	car.freeze = true
	add_child(car)
	rm = RaceManager.new()
	add_child(rm)
	rm.car = car
	_check(rm.setup(), "setup loads races.json")
	_check(rm.races.size() == 6, "6 races loaded (%d)" % rm.races.size())
	var events: int = MapData.pois.filter(func(p: Dictionary) -> bool: return p["kind"] == "event").size()
	_check(events == 6, "6 event POIs in MapData.pois (%d)" % events)

	for i: int in rm.races.size():
		var r: Dictionary = rm.races[i]
		var cps: Array = r["checkpoints"]
		var prev := Vector2((r["start_w"] as Vector3).x, (r["start_w"] as Vector3).z)
		var all_ok: bool = true
		var legs: float = 0.0
		for c: Array in cps:
			var xz := Vector2(float(c[0]), float(c[1]))
			var snap: Dictionary = GpsRoute._snap_xz(xz, 15.0)
			var np: Vector3 = snap.get("pos", Vector3(1e9, 0.0, 1e9))
			if snap.is_empty() or Vector2(np.x, np.z).distance_to(xz) > 15.0:
				all_ok = false
			GpsRoute.clear()
			if not GpsRoute.place(prev, xz, 100.0) or not GpsRoute.reachable:
				all_ok = false
			legs += GpsRoute.total_m
			prev = xz
		GpsRoute.clear()
		var len_m: float = float(r["length_m"])
		var times: Dictionary = r["times"]
		var ok_len: bool = absf(legs - len_m) < 2.0 and len_m > 2000.0 and len_m < 5500.0
		var ok_t: bool = absf(float(times["gold"]) - len_m / 22.0) < 0.2 and absf(float(times["silver"]) - float(times["gold"]) * 1.15) < 0.2 and absf(float(times["bronze"]) - float(times["gold"]) * 1.35) < 0.2
		var pay: Dictionary = r["payout"]
		var ok_pay: bool = int(pay["bronze"]) >= 2500 and int(pay["gold"]) <= 15000 and int(pay["bronze"]) < int(pay["silver"]) and int(pay["silver"]) < int(pay["gold"])
		_check(all_ok and ok_len and ok_t and ok_pay, "%s: %d cps on road (<15 m) and routable, %.0f m, gold %.1f s, pay %d/%d/%d" % [r["id"], cps.size(), len_m, float(times["gold"]), pay["bronze"], pay["silver"], pay["gold"]])

	# --- start gating
	var r0: Dictionary = rm.races[0]
	var s0: Vector3 = r0["start_w"]
	_put(s0)
	await _frames(2)
	_check(rm.can_start(0, 0.0) and not rm.can_start(0, 100.0), "start needs speed < 40 km/h inside the arch")
	_put(s0 + Vector3(60.0, 0.0, 0.0))
	await _frames(2)
	_check(not rm.can_start(0, 0.0), "no start 60 m from the arch")
	_check(rm.state == RaceManager.State.IDLE and rm._arch.visible, "arch visible within 300 m, idle")
	_put(s0 + Vector3(900.0, 0.0, 900.0))
	await _frames(2)
	_check(not rm._arch.visible, "arch hidden at 1270 m")

	# --- gold run: countdown, then every checkpoint in order (cp 1 crossed in one 60 m step, endpoints 30 m away)
	_put(s0)
	var cash0: int = Wallet.cash
	rm.start_race(0)
	await _frames(40)
	_check(rm.state == RaceManager.State.COUNTDOWN and rm.countdown > 0.0, "countdown running")
	await _frames(160)
	_check(rm.state == RaceManager.State.RACING and rm.elapsed >= 0.0 and rm.elapsed < 1.0, "GO after 3 s, timer running (%.2f)" % rm.elapsed)
	var cps_w: Array = r0["cps_w"]
	var tans: Array = r0["cps_t"]
	var seq_ok: bool = true
	for k: int in cps_w.size():
		var cp: Vector3 = cps_w[k]
		if k == 1:
			var t: Vector3 = (tans[k] as Vector3) * Vector3(1.0, 0.0, 1.0)
			t = t.normalized()
			_put(cp - t * 30.0)
			await _frames(2)
			var before: int = rm.cp_i
			_put(cp + t * 30.0)
			await _frames(2)
			seq_ok = seq_ok and rm.cp_i == before + 1
		else:
			_put(cp + Vector3(MISS_M, 0.0, 0.0))  # near miss is not a pass
			await _frames(2)
			seq_ok = seq_ok and rm.cp_i == k
			_put(cp)
			await _frames(2)
	_check(seq_ok, "checkpoints pass in order; a miss does not count; segment crossing counts at 60 m/frame")
	_check(rm.state == RaceManager.State.IDLE and rm.last_medal == "gold", "finished: gold (%s %.2f s)" % [rm.last_medal, rm.elapsed])
	var gold_pay: int = int((r0["payout"] as Dictionary)["gold"])
	_check(Wallet.cash == cash0 + gold_pay and rm.last_payout == gold_pay, "cash +%d (%d -> %d)" % [gold_pay, cash0, Wallet.cash])
	_check(is_equal_approx(Wallet.best_time(str(r0["id"])), rm.elapsed), "best time saved (%.2f s)" % Wallet.best_time(str(r0["id"])))
	_check(rm.toast.begins_with("GOLD") and rm.toast.contains("$7,500") and rm.toast_left > 0.0, "finish toast: %s" % rm.toast)
	var best_saved: float = Wallet.best_time(str(r0["id"]))
	var cash_saved: int = Wallet.cash
	Wallet.cash = 1
	Wallet.best_times.clear()
	Wallet.load_progress()
	_check(Wallet.cash == cash_saved and is_equal_approx(Wallet.best_time(str(r0["id"])), best_saved), "save/reload keeps cash %d and best time" % Wallet.cash)

	# --- slower than bronze: no pay, the old best time stays
	_put(s0)
	rm.start_race(0)
	await _frames(200)
	rm.elapsed = float((r0["times"] as Dictionary)["bronze"]) + 50.0
	for k: int in cps_w.size():
		_put(cps_w[k])
		await _frames(2)
	_check(rm.last_medal == "" and rm.last_payout == 0 and Wallet.cash == cash_saved, "slower than bronze pays nothing (%s)" % rm.toast)
	_check(is_equal_approx(Wallet.best_time(str(r0["id"])), best_saved), "slower run keeps the old best")

	var tm: Dictionary = r0["times"]
	_check(rm.medal_for(0, float(tm["silver"])) == "silver" and rm.medal_for(0, float(tm["bronze"])) == "bronze" and rm.medal_for(0, float(tm["bronze"]) + 0.1) == "", "medal thresholds")

	# --- cancel through the real action: no pay, state idle
	_put(s0)
	rm.start_race(0)
	await _frames(200)
	_put(cps_w[0])
	await _frames(2)
	Input.action_press("race_cancel")
	await _frames(3)
	Input.action_release("race_cancel")
	_check(rm.state == RaceManager.State.IDLE and Wallet.cash == cash_saved and rm.toast == "Race cancelled", "race_cancel aborts, nothing paid")
	_check(InputMap.has_action("race_cancel") and Settings.BIND_LABELS.has("race_cancel"), "race_cancel is a rebindable action")

	_finish(real_path)


func _finish(real_path: String) -> void:
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP))
	Wallet.config_path = real_path
	Wallet.load_progress()
	print("RACE %s" % ("PASS" if fails == 0 else "FAIL (%d)" % fails))
	get_tree().quit(1 if fails > 0 else 0)
