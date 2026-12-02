class_name Dealership
extends Node3D
## Roadside shop beside a flat, plain road: kind "dealer" (glass-front showroom) or "shop" (auto shop, tuning).
## Boxes only, same frame as Garage: +X along the road, -Z toward the road (open front), origin on the floor at the front edge.
## Drive into the marked bay, stop, press garage_interact.

const BAY_X: float = 5.0
const BAY_Z0: float = 0.5
const BAY_Z1: float = 9.0
const STOP_KMH: float = 8.0
const MIN_DIST: float = 60.0  ## m from the default spawn
const AVOID: float = 60.0  ## m from the other buildings
const GAP: float = 3.0

var kind: String = "dealer"
var car: Car
var menu: GarageMenu
var world_pos: Vector3 = Vector3.ZERO
var _prompt: Label
var _near: bool = false


## Nearest flat plain road point at least MIN_DIST from spawn_w and AVOID from every point in avoid (world space).
func place(spawn_w: Vector3, avoid: Array[Vector3]) -> bool:
	var best: float = 1e18
	var e: int = -1
	var i: int = 0
	for ei: int in RoadGraph.e_pts.size():
		if RoadGraph.e_type[ei] in [RoadGraph.HIGHWAY, RoadGraph.RAMP] or RoadGraph.e_kind[ei] != RoadGraph.KIND_ROAD or RoadGraph.e_elev[ei] != 0:
			continue
		var pts: PackedVector3Array = RoadGraph.e_pts[ei]
		for k: int in range(16, pts.size() - 16, 2):
			var d: float = Vector2(pts[k].x - spawn_w.x, pts[k].z - spawn_w.z).length()
			if d < MIN_DIST or d >= best or absf(pts[k + 6].y - pts[k - 6].y) > 1.2:
				continue
			var clear: bool = true
			for a: Vector3 in avoid:
				if Vector2(pts[k].x - a.x, pts[k].z - a.z).length() < AVOID:
					clear = false
					break
			if clear:
				best = d
				e = ei
				i = k
	if e < 0:
		return false
	var c: Vector3 = RoadGraph.e_pts[e][i]
	var f: Vector3 = RoadGraph.tangent(e, i)
	f.y = 0.0
	f = f.normalized()
	var right: Vector3 = f.cross(Vector3.UP)
	world_pos = c + right * (RoadGraph.e_width[e] * 0.5 + GAP)
	world_pos.y = c.y
	transform = Transform3D(Basis(f, Vector3.UP, right), Origin.to_local(world_pos))
	_build()
	Origin.shifted.connect(func(s: Vector3) -> void: position -= s)
	MapData.ensure_roads()
	MapData.pois.append({"kind": kind, "pos": Vector2(world_pos.x, world_pos.z)})
	return true


func _mat(col: Color, emit: float = 0.0) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = col
	m.roughness = 0.85
	if emit > 0.0:
		m.emission_enabled = true
		m.emission = col
		m.emission_energy_multiplier = emit
	return m


func _box(body: StaticBody3D, at: Vector3, size: Vector3, mat: Material, solid: bool = true) -> void:
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = size
	mi.mesh = bm
	mi.material_override = mat
	mi.position = at
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF if size.y < 0.1 else GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	add_child(mi)
	if solid:
		var cs := CollisionShape3D.new()
		var bs := BoxShape3D.new()
		bs.size = size
		cs.shape = bs
		cs.position = at
		body.add_child(cs)


func _build() -> void:
	var dealer: bool = kind == "dealer"
	var w: float = 20.0 if dealer else 14.0  # outer width
	var accent: Color = Color(0.25, 0.7, 1.0) if dealer else Color(1.0, 0.45, 0.1)
	var body := StaticBody3D.new()
	body.name = "ShopBody"
	add_child(body)
	var concrete: StandardMaterial3D = _mat(Color(0.42, 0.42, 0.40))
	var wall: StandardMaterial3D = _mat(Color(0.88, 0.88, 0.9) if dealer else Color(0.55, 0.57, 0.6))
	var dark: StandardMaterial3D = _mat(Color(0.12, 0.12, 0.13))
	var strip: StandardMaterial3D = _mat(accent, 0.45)
	_box(body, Vector3(0.0, -0.6, -GAP * 0.5 + 0.5), Vector3(w + 2.0, 1.2, GAP + 1.0), concrete)
	_box(body, Vector3(0.0, -0.6, 6.0), Vector3(w + 2.0, 1.2, 12.0), concrete)
	_box(body, Vector3(-BAY_X, 0.012, 4.75), Vector3(0.25, 0.02, BAY_Z1 - BAY_Z0), strip, false)
	_box(body, Vector3(BAY_X, 0.012, 4.75), Vector3(0.25, 0.02, BAY_Z1 - BAY_Z0), strip, false)
	_box(body, Vector3(0.0, 0.012, BAY_Z1), Vector3(2.0 * BAY_X, 0.02, 0.25), strip, false)
	_box(body, Vector3(0.0, 2.6, 11.8), Vector3(w, 5.2, 0.4), wall)
	for sx: float in [-1.0, 1.0]:
		_box(body, Vector3(sx * (w * 0.5 - 0.2), 2.6, 6.0), Vector3(0.4, 5.2, 11.6), wall)
	_box(body, Vector3(0.0, 5.4, 6.0), Vector3(w + 1.0, 0.4, 13.0), dark)
	_box(body, Vector3(0.0, 4.55, 0.0), Vector3(w, 1.3, 0.4), wall)
	if dealer:  # glass front either side of the 10 m doorway
		var glass := _mat(Color(0.45, 0.75, 0.95, 0.28))
		glass.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		glass.metallic = 0.6
		glass.roughness = 0.08
		var gw: float = (w - 10.0) * 0.5
		for sx: float in [-1.0, 1.0]:
			_box(body, Vector3(sx * (5.0 + gw * 0.5), 1.95, 0.0), Vector3(gw, 3.9, 0.12), glass)
	_box(body, Vector3(0.0, 4.55, -0.25), Vector3(9.0 if dealer else 7.0, 1.0, 0.12), _mat(Color(0.05, 0.05, 0.06)), false)
	_box(body, Vector3(0.0, 3.85, -0.2), Vector3(w, 0.12, 0.12), strip, false)
	var lbl := Label3D.new()
	lbl.text = "DEALERSHIP" if dealer else "AUTO SHOP"
	lbl.font_size = 96
	lbl.pixel_size = 0.0085 if dealer else 0.0095
	lbl.modulate = accent
	lbl.outline_size = 0
	lbl.shaded = false
	lbl.rotation.y = PI
	lbl.position = Vector3(0.0, 4.55, -0.34)
	add_child(lbl)
	_box(body, Vector3(0.0, 5.12, 6.0), Vector3(10.0, 0.08, 0.5), _mat(Color(1.0, 0.95, 0.85), 3.0), false)
	var lamp := OmniLight3D.new()
	lamp.position = Vector3(0.0, 4.4, 6.0)
	lamp.light_color = Color(0.9, 0.95, 1.0) if dealer else Color(1.0, 0.8, 0.55)
	lamp.light_energy = 2.2
	lamp.omni_range = 16.0
	lamp.shadow_enabled = false
	add_child(lamp)
	var cl := CanvasLayer.new()
	add_child(cl)
	_prompt = Label.new()
	_prompt.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM)
	_prompt.offset_top = -170.0
	_prompt.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_prompt.add_theme_font_size_override("font_size", 26)
	_prompt.add_theme_color_override("font_outline_color", Color.BLACK)
	_prompt.add_theme_constant_override("outline_size", 8)
	_prompt.visible = false
	cl.add_child(_prompt)


func car_in_bay() -> bool:
	if car == null or not is_instance_valid(car):
		return false
	var p: Vector3 = to_local(car.global_position)
	return absf(p.x) < BAY_X and p.z > BAY_Z0 and p.z < BAY_Z1 and absf(p.y) < 4.0 and absf(car.speed_kmh) < STOP_KMH


func _physics_process(_dt: float) -> void:
	if _prompt == null or menu == null:
		return
	_near = car_in_bay() and not menu.is_open() and not get_tree().paused
	_prompt.visible = _near
	if _near:
		_prompt.text = "Press %s to %s" % [Settings.key_hint("garage_interact"), "browse cars" if kind == "dealer" else "tune your car"]
		if Input.is_action_just_pressed("garage_interact"):
			_prompt.visible = false
			menu.open(car)
