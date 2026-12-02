extends Node
## Windowed proof shots: the start arch from the road (logs/race_arch.png) and an in-race frame with HUD
## (logs/race_hud.png). Run with the map and a spawn about 100 m before race 0's arch, e.g.
##   godot --path . res://tests/race_shots.tscn -- --map=triland --spawn=-4408.8,6157.5,1
## Uses a temp Wallet file, never the real progress.cfg.

var main: Node3D
var car: Car
var rm: RaceManager
var f: int = 0
var t_boot: int = -1
var phase: int = 0


func _ready() -> void:
	Wallet.config_path = "user://race_shots.cfg"
	Wallet.load_progress()
	main = (load("res://main.tscn") as PackedScene).instantiate() as Node3D
	add_child(main)
	car = main.get_node("P1") as Car


func _put(w: Vector3, look: Vector3) -> void:
	look.y = 0.0
	car.teleport(Transform3D(Basis.looking_at(look.normalized(), Vector3.UP), Origin.to_local(w) + Vector3(0.0, 0.45, 0.0)))
	(main.get("rig") as CameraRig).snap()


func _shot(name: String) -> void:
	get_viewport().get_texture().get_image().save_png("res://logs/%s.png" % name)
	print("saved ", name)


func _physics_process(_dt: float) -> void:
	f += 1
	if t_boot < 0:
		if not car.freeze:
			t_boot = f
			rm = main.get("race_manager") as RaceManager
		return
	var k: int = f - t_boot
	if rm == null:
		print("SHOTS FAIL: no race manager")
		get_tree().quit(1)
		return
	if k == 200:
		_shot("race_arch")
		var r0: Dictionary = rm.races[0]
		var s: Vector3 = r0["start_w"]
		_put(s, Vector3(-sin(deg_to_rad(float(r0["start"]["yaw_deg"]))), 0.0, -cos(deg_to_rad(float(r0["start"]["yaw_deg"])))))
	elif k == 260:
		print("can_start ", rm.can_start(0, 0.0), " prompt ", rm._prompt.visible, " ", rm._prompt.text)
		_shot("race_prompt")
		rm.start_race(0)
	elif k == 330:
		_shot("race_countdown")
	elif k == 520:
		var cps: Array = rm.races[0]["cps_w"]
		_put(cps[0], (cps[1] as Vector3) - (cps[0] as Vector3))
	elif k == 524:
		var cps: Array = rm.races[0]["cps_w"]
		var dir: Vector3 = (cps[1] as Vector3) - (cps[0] as Vector3)
		dir.y = 0.0
		_put((cps[1] as Vector3) - dir.normalized() * 120.0, dir)
	elif k == 600:
		print("state ", rm.state, " cp ", rm.cp_i, " t ", rm.elapsed)
		_shot("race_hud")
		rm.elapsed = 100.0
	elif k > 600 and k < 650 and k % 4 == 0 and rm.state == RaceManager.State.RACING:
		var cps: Array = rm.races[0]["cps_w"]
		_put(cps[rm.cp_i], Vector3.FORWARD)
	elif k == 660:
		_shot("race_finish")
		Wallet.config_path = "user://race_shots.cfg"
		DirAccess.remove_absolute(ProjectSettings.globalize_path("user://race_shots.cfg"))
		get_tree().quit()
