extends Node
## Windowed check on the real map: teleports the car into the garage bay, expects the prompt, opens the menu with the
## garage_interact key, picks a colour, cancels. Saves logs/garage_prompt.png and logs/garage_open.png. Args: --map=<id>

var main: Node3D


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	get_window().size = Vector2i(1366, 768)
	main = (load("res://main.tscn") as PackedScene).instantiate() as Node3D
	add_child(main)
	while not main._boot_ready:
		await get_tree().process_frame
	await get_tree().create_timer(3.0).timeout
	var g: Garage = main.garage
	if g == null:
		print("GARAGEDRIVE FAIL no garage on this map")
		get_tree().quit(1)
		return
	var car: Car = main.car
	var p: Vector3 = g.to_global(Vector3(0.0, 0.5, 4.0))
	car.teleport(Transform3D(g.global_basis * Basis(Vector3.UP, PI), p))  # nose toward the road
	car.freeze = true
	await get_tree().create_timer(1.0).timeout
	print("car local: ", g.to_local(car.global_position), " kmh ", car.speed_kmh)
	print("in bay: ", g.car_in_bay(), " prompt: ", g._prompt.visible, " text: ", g._prompt.text)
	get_viewport().get_texture().get_image().save_png("res://logs/garage_prompt.png")
	var ev := InputEventKey.new()
	ev.physical_keycode = KEY_F
	ev.pressed = true
	Input.parse_input_event(ev)
	await get_tree().create_timer(1.5).timeout
	print("menu open: ", main.garage_menu.is_open(), " paused: ", get_tree().paused)
	main.garage_menu._color = Color(0.04, 0.16, 0.72)
	main.garage_menu._push()
	await get_tree().create_timer(1.0).timeout
	get_viewport().get_texture().get_image().save_png("res://logs/garage_open.png")
	main.garage_menu._cancel()
	print("after cancel: open ", main.garage_menu.is_open(), " paused ", get_tree().paused)
	get_tree().quit()
