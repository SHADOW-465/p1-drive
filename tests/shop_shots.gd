extends Node
## Windowed proof shots: dealership from the road, its menu, the auto shop menu (logs/shop_*.png).
## godot --path . res://tests/shop_shots.tscn -- --map=triland --spawn=<near the dealership>
## Uses a temp Wallet file, never the real progress.cfg.

var main: Node3D
var car: Car
var f: int = 0
var t_boot: int = -1


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	Wallet.config_path = "user://shop_shots.cfg"
	Wallet.load_progress()
	Wallet.cash = 50000
	main = (load("res://main.tscn") as PackedScene).instantiate() as Node3D
	add_child(main)
	car = main.get_node("P1") as Car


func _put(d: Dealership, local: Vector3) -> void:
	var dir: Vector3 = d.global_basis.x
	car.teleport(Transform3D(Basis.looking_at(dir, Vector3.UP), d.to_global(local)))
	(main.get("rig") as CameraRig).snap()


func _shot(n: String) -> void:
	get_viewport().get_texture().get_image().save_png("res://logs/%s.png" % n)
	print("saved ", n)


func _physics_process(_dt: float) -> void:
	f += 1
	if t_boot < 0:
		if not car.freeze:
			t_boot = f
		return
	var k: int = f - t_boot
	var d: Dealership = main.get("dealership") as Dealership
	var s: Dealership = main.get("auto_shop") as Dealership
	if d == null or s == null:
		print("SHOTS FAIL: no dealership / shop")
		get_tree().quit(1)
		return
	if k == 30:
		_put(d, Vector3(-30.0, 0.5, -6.0))
	elif k == 150:
		_shot("shop_dealer_road")
		_put(s, Vector3(-30.0, 0.5, -6.0))
	elif k == 270:
		_shot("shop_autoshop_road")
		_put(d, Vector3(0.0, 0.5, 5.0))
	elif k == 330:
		print("prompt ", d._prompt.visible, " ", d._prompt.text)
		_shot("shop_prompt")
		d.menu.open(car)
	elif k == 420:
		_shot("shop_dealer_menu")
		(d.menu as DealershipMenu)._select("koenigsegg_gemera")
	elif k == 480:
		_shot("shop_dealer_menu2")
		(d.menu as DealershipMenu)._cancel()
		_put(s, Vector3(0.0, 0.5, 5.0))
	elif k == 540:
		s.menu.open(car)
		(s.menu as TuneMenu)._on_upgrade("engine")
	elif k == 600:
		_shot("shop_tune_menu")
		get_tree().quit()
