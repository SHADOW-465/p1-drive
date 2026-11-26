class_name CarLights
extends Node3D
## Brake/tail/reverse lamps, disc heat glow, headlights.
## Expects Head/Tail/Reverse mesh children (from the car's mesh builder) and Wheel*/Disc.
## Tail glow comes only from the car's lamp lenses plus one short spot per lamp aimed down/back at the road.
## Lamp lights skip render layer 2 (the car's own meshes), so the red spill never paints the bodywork.

const TAIL_ENERGY: float = 1.2  ## night tail lens; x0.3 by day, brake is ~4x brighter
const BRAKE_ENERGY: float = 5.5
const LAMP_RANGE: float = 3.5  ## m, red spill reaches the road just behind the car
const WORLD_ONLY: int = 1  ## light_cull_mask: world layer only, never the car (layer 2)

@export var tail_lamp: Vector3 = Vector3(0.74, 0.62, 2.03)  ## right lamp centre; mirrored for the left

## Set by a GLB car body before _ready; the P1 uses its Head/Tail/Reverse mesh children instead.
var head_mat: StandardMaterial3D
var tail_mat: StandardMaterial3D
var rev_mat: StandardMaterial3D
var stop_mat: StandardMaterial3D  ## optional brake-only lamps (third brake light)
var spot_pos: Vector3 = Vector3(0.68, 0.56, -2.18)

var headlights: bool = false
var auto_headlights: bool = true  # follow DayNight.night_factor
var heat: float = 0.0
var brake_energy: float = 0.0

var _tail: StandardMaterial3D
var _rev: StandardMaterial3D
var _head: StandardMaterial3D
var _disc_std: StandardMaterial3D
var _disc_sh: ShaderMaterial
var _spot_l: SpotLight3D
var _spot_r: SpotLight3D
var _lamp_l: SpotLight3D
var _lamp_r: SpotLight3D
@onready var car: Car = get_parent() as Car


func _make_spot(pos: Vector3, yaw_deg: float) -> SpotLight3D:
	var sp := SpotLight3D.new()
	sp.position = pos
	sp.rotation_degrees = Vector3(-3.5, yaw_deg, 0.0)
	sp.spot_range = 92.0
	sp.spot_angle = 38.0
	sp.spot_attenuation = 0.75
	sp.light_energy = 4.2
	sp.light_color = Color(0.95, 0.97, 1.0)
	sp.visible = false
	add_child(sp)
	return sp


func _ready() -> void:
	_tail = tail_mat if tail_mat != null else ($Tail as MeshInstance3D).material_override as StandardMaterial3D
	_rev = rev_mat if rev_mat != null else ($Reverse as MeshInstance3D).material_override as StandardMaterial3D
	_head = head_mat if head_mat != null else ($Head as MeshInstance3D).material_override as StandardMaterial3D
	var disc := car.get_node_or_null("WheelFL/Disc") as MeshInstance3D
	if disc != null:
		_disc_std = disc.material_override as StandardMaterial3D
		_disc_sh = disc.material_override as ShaderMaterial
	_spot_l = _make_spot(Vector3(-spot_pos.x, spot_pos.y, spot_pos.z), 2.5)
	_spot_r = _make_spot(spot_pos, -2.5)
	_lamp_l = _make_lamp(Vector3(-tail_lamp.x, tail_lamp.y, tail_lamp.z + 0.1))
	_lamp_r = _make_lamp(Vector3(tail_lamp.x, tail_lamp.y, tail_lamp.z + 0.1))


## Small red spot just behind one lamp lens, aimed back and down: lights the road behind that lamp only.
func _make_lamp(pos: Vector3) -> SpotLight3D:
	var o := SpotLight3D.new()
	o.position = pos
	o.rotation_degrees = Vector3(-35.0, 180.0, 0.0)  # -Z is the beam: yaw to +Z (rear), pitch down
	o.spot_range = LAMP_RANGE
	o.spot_angle = 55.0
	o.spot_attenuation = 1.2
	o.light_cull_mask = WORLD_ONLY
	o.light_color = Color(1.0, 0.06, 0.03)
	o.light_specular = 0.0  # diffuse spill only: a specular hotspot on wet asphalt reads as a stray red dot
	o.visible = false
	add_child(o)
	return o


func _physics_process(dt: float) -> void:
	var night: float = DayNight.night_factor
	if Settings.auto_headlights and auto_headlights:
		headlights = night > 0.45
	elif not Settings.auto_headlights:
		headlights = false
	brake_energy = BRAKE_ENERGY if car.brake_now > 0.05 else TAIL_ENERGY * (1.2 if headlights else 0.3)
	_tail.emission_energy_multiplier = brake_energy
	if stop_mat != null:
		stop_mat.emission_energy_multiplier = BRAKE_ENERGY if car.brake_now > 0.05 else 0.0
	_rev.emission_energy_multiplier = 3.2 if car.reversing else 0.0
	_head.emission_energy_multiplier = 4.8 if headlights else 1.2
	var is_low: bool = Settings.preset == "low"
	_spot_l.position.x = 0.0 if is_low else -spot_pos.x
	_spot_l.light_energy = 5.4 if is_low else 4.2
	_spot_l.visible = headlights
	_spot_r.visible = headlights and not is_low
	var lamp_on: bool = (not is_low) and (headlights or car.brake_now > 0.05)
	var lamp_e: float = clampf(brake_energy * 0.22, 0.0, 1.2)
	_lamp_l.visible = lamp_on
	_lamp_r.visible = lamp_on
	_lamp_l.light_energy = lamp_e
	_lamp_r.light_energy = lamp_e
	heat += car.brake_now * (car.speed_kmh / 3.6 / 90.0) * 0.95 * dt
	heat = clampf(heat - heat * 0.35 * dt, 0.0, 1.0)
	if _disc_sh != null:
		_disc_sh.set_shader_parameter("heat", heat)
	elif _disc_std != null:
		_disc_std.emission_energy_multiplier = heat * heat * 5.0
