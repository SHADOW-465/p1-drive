class_name CarPaint
extends RefCounted
## Garage paint: preset palette and one entry point for GLB cars (GlbBody.set_paint_color) and the code-built P1 (car_paint shader).

## [name, colour or null = the car's own, matte]. Albedos sit a little bright: the paint is metallic and darkens.
const PALETTE: Array = [
	["Default", null, false], ["Black", Color(0.015, 0.015, 0.02), false], ["White", Color(0.93, 0.93, 0.92), false],
	["Silver", Color(0.62, 0.64, 0.66), false], ["Red", Color(0.75, 0.03, 0.04), false], ["Blue", Color(0.04, 0.16, 0.72), false],
	["Orange", Color(1.0, 0.30, 0.02), false], ["Yellow", Color(1.0, 0.76, 0.03), false], ["Green", Color(0.04, 0.45, 0.14), false],
	["Purple", Color(0.34, 0.08, 0.60), false], ["Gunmetal", Color(0.14, 0.15, 0.17), false], ["Matte Grey", Color(0.30, 0.31, 0.33), true],
]


## color null = the car's own colour and gloss.
static func apply(car: Car, color: Variant, matte: bool = false) -> void:
	var body := car.get_node_or_null("Body") as GlbBody
	if body != null:
		if color is Color:
			body.set_paint_color(color, matte)
		else:
			body.reset_paint()
		return
	var shell := car.find_child("Shell", true, false) as MeshInstance3D  # code-built P1: shader params on its shared paint material
	if shell == null:
		return
	var mat := shell.mesh.surface_get_material(0) as ShaderMaterial
	if color is Color:
		mat.set_shader_parameter("paint_color", Vector3((color as Color).r, (color as Color).g, (color as Color).b))
		mat.set_shader_parameter("coat_gloss", 0.0 if matte else 1.0)
	else:
		mat.set_shader_parameter("paint_color", null)
		mat.set_shader_parameter("coat_gloss", null)


## Saved colour of the car's id (or default).
static func apply_saved(car: Car) -> void:
	var p: Dictionary = Settings.get_paint(str(car.get_meta("car_id", "")))
	apply(car, p.get("color", null), bool(p.get("matte", false)))
