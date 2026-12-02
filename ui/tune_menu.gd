class_name TuneMenu
extends DealershipMenu
## Auto shop: Engine / Brakes / Tyres, levels 0-3, applied live to the player car (see CarUpgrades).

var _rows: Dictionary = {}  # part -> {"lbl": Label, "btn": Button}


func _title() -> String:
	return "AUTO SHOP  -  TUNING"


func _build_body(vb: VBoxContainer) -> void:
	_stats = Label.new()
	_stats.autowrap_mode = TextServer.AUTOWRAP_WORD
	vb.add_child(_stats)
	for part: String in CarUpgrades.PARTS:
		var lbl := Label.new()
		lbl.autowrap_mode = TextServer.AUTOWRAP_WORD
		vb.add_child(lbl)
		var btn := Button.new()
		btn.pressed.connect(_on_upgrade.bind(part))
		vb.add_child(btn)
		_rows[part] = {"lbl": lbl, "btn": btn}


func open(car: Car) -> void:
	_begin(car)
	_refresh()


func _refresh() -> void:
	var id: String = str(_car.get_meta("car_id", ""))
	_cash.text = "Cash  " + Wallet.money(Wallet.cash)
	_stats.text = "%s\n%d PS    limiter %d km/h" % [CarRegistry.get_def(id).get("name", id), roundi(_car.max_power / 735.5 / 0.9), roundi(_car.limiter_kmh)]
	for part: String in CarUpgrades.PARTS:
		var lv: int = Wallet.upgrade_level(id, part)
		var np: int = CarUpgrades.next_price(id, part)
		(_rows[part]["lbl"] as Label).text = "%s  Lv %d/%d\n%s" % [CarUpgrades.LABELS[part], lv, CarUpgrades.MAX_LEVEL, CarUpgrades.INFO[part]]
		var btn := _rows[part]["btn"] as Button
		btn.text = "MAX" if np < 0 else "Upgrade  " + Wallet.money(np)
		btn.disabled = np < 0 or np > Wallet.cash


func _on_upgrade(part: String) -> void:
	if CarUpgrades.buy(_car, str(_car.get_meta("car_id", "")), part):
		_refresh()
