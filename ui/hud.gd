class_name HUD
extends Control
## Driving HUD (H1): Forza-style Speedo + Minimap + next-turn card, radio track, time, FPS (F3).
## Design units are 720p pixels; _layout() scales them to the viewport height.

var car: Car
var sky: DayNight
var autopilot_kmh: float = 0.0  # > 0 while the player autopilot is on (set by main.gd)
var race: RaceManager  # null on maps without races
var police: PoliceManager

var _radio_lbl: Label
var _ap_lbl: Label
var _mode_lbl: Label
var _fps_lbl: Label
var _cash_lbl: Label
var _race_lbl: Label
var _big_lbl: Label
var _police_banner: Label
var _heat_stars: _HeatStars
var _speedo: Speedo
var _minimap: Minimap
var _gps: _GpsPanel
var _radio_text: String = "No music"
var _last_drive_mode: String = ""


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	_build_ui()
	resized.connect(_layout)
	_layout()
	_fps_lbl.visible = Settings.fps_visible
	_minimap.visible = Settings.minimap_visible
	_update_drive_mode()
	set_radio_text(Radio.status_text())
	_cash_lbl.text = Wallet.money(Wallet.cash)
	Wallet.cash_changed.connect(func(c: int) -> void: _cash_lbl.text = Wallet.money(c))
	Radio.track_changed.connect(set_radio_text)
	Settings.settings_changed.connect(func() -> void:
		if _fps_lbl != null:
			_fps_lbl.visible = Settings.fps_visible
		if _minimap != null:
			_minimap.visible = Settings.minimap_visible
		_update_drive_mode()
	)


func _exit_tree() -> void:
	MapData.shutdown_bg()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("fps_toggle"):
		Settings.fps_visible = not Settings.fps_visible
		_fps_lbl.visible = Settings.fps_visible
		get_viewport().set_input_as_handled()
	elif event.is_action_pressed("drive_mode_toggle"):
		Settings.drive_mode = "sport" if Settings.drive_mode != "sport" else "normal"
		Settings.settings_changed.emit()
		_update_drive_mode()
		get_viewport().set_input_as_handled()


func _update_drive_mode() -> void:
	if _mode_lbl == null:
		return
	var dm: String = Settings.drive_mode
	if dm == _last_drive_mode:
		return
	_last_drive_mode = dm
	var sport: bool = dm == "sport"
	_mode_lbl.text = "SPORT" if sport else "NORMAL"
	_mode_lbl.add_theme_color_override("font_color", Color(1.0, 0.48, 0.14, 0.98) if sport else Color(0.84, 0.91, 0.98, 0.92))


func _update_race() -> void:
	var racing: bool = race != null and race.state == RaceManager.State.RACING
	var counting: bool = race != null and race.state == RaceManager.State.COUNTDOWN
	_race_lbl.visible = racing
	if racing:
		_race_lbl.text = "%s    CP %d/%d
Gold %s" % [RaceManager.fmt_time(race.elapsed), mini(race.cp_i + 1, race.cp_count()), race.cp_count(), RaceManager.fmt_time(race.medal_time("gold"))]
	_big_lbl.visible = counting or (race != null and race.toast_left > 0.0)
	if counting:
		_big_lbl.text = str(ceili(race.countdown))
		_big_lbl.add_theme_font_size_override("font_size", 96)
	elif _big_lbl.visible:
		_big_lbl.text = race.toast
		_big_lbl.add_theme_font_size_override("font_size", 40)
		var medal_col := {"gold": Color(1.0, 0.82, 0.2), "silver": Color(0.85, 0.88, 0.95), "bronze": Color(0.85, 0.55, 0.3)}
		_big_lbl.add_theme_color_override("font_color", medal_col.get(race.last_medal, Color(1.0, 0.9, 0.9)))


func set_radio_text(txt: String) -> void:
	_radio_text = txt
	if _radio_lbl != null:
		_radio_lbl.text = _format_top_left()


func _format_top_left() -> String:
	var h: float = sky.hour if sky != null else 17.0
	var hh: int = int(floorf(h)) % 24
	var mm: int = int(floorf((h - floorf(h)) * 60.0)) % 60
	var head: String = "%02d:%02d  •  Radio: %s" % [hh, mm, _radio_text]
	if car == null:
		return head
	var w: Vector3 = Origin.to_world(car.global_position)
	# Same numbers as fps_gate --spawn=x,z : world X / Y / Z so a screenshot pins the bug.
	return head + "
X %.1f  Y %.1f  Z %.1f" % [w.x, w.y, w.z]


func set_car(c: Car) -> void:
	car = c
	_minimap.car = c
	_speedo.set_car(c)


func set_police(p: PoliceManager) -> void:
	police = p
	if _minimap != null:
		_minimap.police = p
	if _heat_stars != null:
		_heat_stars.police = p


func _update_police() -> void:
	if police == null:
		return
	if _heat_stars != null:
		_heat_stars.police = police
		_heat_stars.visible = police.heat > 0
	if _police_banner != null:
		var show_banner: bool = police.banner_left > 0.0 and police.banner_text != ""
		_police_banner.visible = show_banner
		if show_banner:
			_police_banner.text = police.banner_text
			var col: Color = Color(1.0, 0.25, 0.28) if police.banner_kind == "busted" else Color(0.32, 0.95, 0.55)
			_police_banner.add_theme_color_override("font_color", col)


func _process(dt: float) -> void:
	if _fps_lbl.visible:
		_fps_lbl.text = "FPS %d" % Engine.get_frames_per_second()
	_radio_lbl.text = _format_top_left()
	_ap_lbl.visible = autopilot_kmh > 0.0
	if _ap_lbl.visible:
		_ap_lbl.text = "AUTOPILOT  %d km/h" % roundi(autopilot_kmh)
	_update_drive_mode()
	_update_race()
	_update_police()
	if car == null:
		return
	var fwd: Vector3 = -car.global_basis.z
	GpsRoute.update(Origin.to_world(car.global_position), Vector2(fwd.x, fwd.z), dt)
	if _gps != null:
		_gps.visible = GpsRoute.active


func _build_ui() -> void:
	_radio_lbl = Label.new()
	_radio_lbl.position = Vector2(18.0, 14.0)
	_radio_lbl.add_theme_font_size_override("font_size", 14)
	_radio_lbl.add_theme_color_override("font_color", Color(0.90, 0.92, 0.96, 0.90))
	_radio_lbl.add_theme_color_override("font_shadow_color", Color(0.0, 0.0, 0.0, 0.65))
	_radio_lbl.add_theme_constant_override("shadow_offset_x", 1)
	_radio_lbl.add_theme_constant_override("shadow_offset_y", 1)
	add_child(_radio_lbl)

	_ap_lbl = Label.new()
	_ap_lbl.set_anchors_preset(PRESET_TOP_WIDE)
	_ap_lbl.offset_top = 14.0
	_ap_lbl.offset_bottom = 40.0
	_ap_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_ap_lbl.visible = false
	_ap_lbl.add_theme_font_size_override("font_size", 14)
	_ap_lbl.add_theme_color_override("font_color", Color(0.90, 0.92, 0.96, 0.90))
	_ap_lbl.add_theme_color_override("font_shadow_color", Color(0.0, 0.0, 0.0, 0.65))
	_ap_lbl.add_theme_constant_override("shadow_offset_x", 1)
	_ap_lbl.add_theme_constant_override("shadow_offset_y", 1)
	add_child(_ap_lbl)

	_fps_lbl = Label.new()
	_fps_lbl.set_anchors_preset(PRESET_TOP_RIGHT)
	_fps_lbl.offset_left = -120.0
	_fps_lbl.offset_top = 14.0
	_fps_lbl.offset_right = -18.0
	_fps_lbl.offset_bottom = 40.0
	_fps_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_fps_lbl.add_theme_font_size_override("font_size", 14)
	_fps_lbl.add_theme_color_override("font_color", Color(0.60, 0.95, 0.55))
	_fps_lbl.add_theme_color_override("font_shadow_color", Color(0.0, 0.0, 0.0, 0.65))
	add_child(_fps_lbl)

	_cash_lbl = Label.new()
	_cash_lbl.set_anchors_preset(PRESET_TOP_RIGHT)
	_cash_lbl.offset_left = -220.0
	_cash_lbl.offset_top = 40.0
	_cash_lbl.offset_right = -18.0
	_cash_lbl.offset_bottom = 72.0
	_cash_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_cash_lbl.add_theme_font_size_override("font_size", 22)
	_cash_lbl.add_theme_color_override("font_color", Color(0.55, 1.0, 0.55))
	_cash_lbl.add_theme_color_override("font_shadow_color", Color(0.0, 0.0, 0.0, 0.7))
	_cash_lbl.add_theme_constant_override("shadow_offset_x", 1)
	_cash_lbl.add_theme_constant_override("shadow_offset_y", 1)
	add_child(_cash_lbl)

	_race_lbl = Label.new()
	_race_lbl.set_anchors_preset(PRESET_TOP_WIDE)
	_race_lbl.offset_top = 44.0
	_race_lbl.offset_bottom = 110.0
	_race_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_race_lbl.visible = false
	_race_lbl.add_theme_font_size_override("font_size", 26)
	_race_lbl.add_theme_color_override("font_color", Color(0.92, 0.97, 1.0))
	_race_lbl.add_theme_color_override("font_outline_color", Color.BLACK)
	_race_lbl.add_theme_constant_override("outline_size", 6)
	add_child(_race_lbl)

	_big_lbl = Label.new()
	_big_lbl.set_anchors_preset(PRESET_CENTER_TOP)
	_big_lbl.anchor_left = 0.0
	_big_lbl.anchor_right = 1.0
	_big_lbl.offset_left = 0.0
	_big_lbl.offset_right = 0.0
	_big_lbl.anchor_top = 0.22
	_big_lbl.anchor_bottom = 0.22
	_big_lbl.offset_top = 0.0
	_big_lbl.offset_bottom = 120.0
	_big_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_big_lbl.visible = false
	_big_lbl.add_theme_color_override("font_outline_color", Color.BLACK)
	_big_lbl.add_theme_constant_override("outline_size", 10)
	add_child(_big_lbl)

	_police_banner = Label.new()
	_police_banner.set_anchors_preset(PRESET_CENTER_TOP)
	_police_banner.anchor_left = 0.0
	_police_banner.anchor_right = 1.0
	_police_banner.offset_left = 0.0
	_police_banner.offset_right = 0.0
	_police_banner.anchor_top = 0.22
	_police_banner.anchor_bottom = 0.22
	_police_banner.offset_top = 0.0
	_police_banner.offset_bottom = 130.0
	_police_banner.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_police_banner.visible = false
	_police_banner.add_theme_font_size_override("font_size", 52)
	_police_banner.add_theme_color_override("font_outline_color", Color.BLACK)
	_police_banner.add_theme_constant_override("outline_size", 10)
	add_child(_police_banner)

	_heat_stars = _HeatStars.new()
	_heat_stars.police = police
	_heat_stars.visible = false
	_heat_stars.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_heat_stars)

	_speedo = Speedo.new()
	_speedo.car = car
	add_child(_speedo)

	_mode_lbl = Label.new()
	_mode_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_mode_lbl.add_theme_font_override("font", Speedo.F_NUM)
	_mode_lbl.add_theme_font_size_override("font_size", 15)
	_mode_lbl.add_theme_color_override("font_outline_color", Color(0.0, 0.0, 0.0, 0.85))
	_mode_lbl.add_theme_constant_override("outline_size", 3)
	_mode_lbl.add_theme_color_override("font_shadow_color", Color(0.0, 0.0, 0.0, 0.65))
	_mode_lbl.add_theme_constant_override("shadow_offset_x", 1)
	_mode_lbl.add_theme_constant_override("shadow_offset_y", 1)
	add_child(_mode_lbl)

	_minimap = Minimap.new()
	_minimap.car = car
	_minimap.police = police
	add_child(_minimap)

	_gps = _GpsPanel.new()
	_gps.visible = false
	_gps.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_gps)


func _layout() -> void:
	var u: float = clampf(size.y / 720.0, 0.6, 3.0)
	var m: float = 16.0 * u
	_speedo.set_ui_scale(u)
	_speedo.position = size - _speedo.size - Vector2(m * 0.5, m * 0.5)
	if _mode_lbl != null:
		_mode_lbl.add_theme_font_size_override("font_size", roundi(15.0 * u))
		_mode_lbl.size = Vector2(_speedo.size.x, 24.0 * u)
		_mode_lbl.position = Vector2(_speedo.position.x, _speedo.position.y - 22.0 * u)
	_minimap.set_ui_scale(u)
	_minimap.position = Vector2(m * 0.5, size.y - _minimap.size.y - m * 0.5)
	_gps.u = u
	_gps.size = Vector2(Minimap.BOX - 6.0, 50.0) * u
	_gps.position = Vector2(m * 0.5 + 3.0 * u, _minimap.position.y - _gps.size.y - 4.0 * u)
	_gps.queue_redraw()
	if _heat_stars != null:
		_heat_stars.u = u
		_heat_stars.size = Vector2(176.0, 52.0) * u
		_heat_stars.position = Vector2(size.x - _heat_stars.size.x - 18.0 * u, 76.0 * u)
		_heat_stars.queue_redraw()


class _GpsPanel extends Control:
	var u: float = 1.0
	var _key: String = ""
	var _card: StyleBoxFlat

	func _init() -> void:
		_card = StyleBoxFlat.new()
		_card.bg_color = Color(0.03, 0.05, 0.08, 0.72)
		_card.set_corner_radius_all(14)
		_card.set_border_width_all(1)
		_card.anti_aliasing = true
		_card.shadow_color = Color(0.0, 0.0, 0.0, 0.35)
		_card.shadow_size = 6

	func _process(_dt: float) -> void:
		if not visible:
			return
		var key: String = "%s|%d|%d|%s" % [GpsRoute.turn_kind, roundi(GpsRoute.turn_dist_m), roundi(GpsRoute.remain_m), GpsRoute.reachable]
		if key != _key:
			_key = key
			queue_redraw()

	func _draw() -> void:
		if not GpsRoute.active:
			return
		var kind: String = GpsRoute.turn_kind
		var accent := Color(0.22, 0.95, 1.0, 0.95)
		var ang: float = 0.0
		var title: String = "ROUTE"
		if kind == "left":
			ang = -PI * 0.5
			title = "LEFT"
		elif kind == "right":
			ang = PI * 0.5
			title = "RIGHT"
		elif kind == "uturn":
			ang = PI
			title = "U-TURN"
		elif kind == "arrive":
			title = "ARRIVE"
		elif kind == "straight":
			title = "STRAIGHT"
		elif kind == "none":
			title = "NO ROUTE"
			accent = Color(1.0, 0.55, 0.25, 0.95)
		_card.border_color = Color(accent, 0.5)
		draw_style_box(_card, Rect2(Vector2.ZERO, size))
		draw_set_transform(Vector2.ZERO, 0.0, Vector2(u, u))
		var h: float = size.y / u
		var pivot := Vector2(27.0, h * 0.5)
		draw_circle(pivot, 17.0, Color(accent, 0.12))
		draw_arc(pivot, 17.0, 0.0, TAU, 32, Color(accent, 0.55), 1.2, true)
		if kind == "arrive":
			draw_arc(pivot, 8.0, 0.0, TAU, 20, accent, 2.0, true)
			draw_circle(pivot, 2.8, accent)
		elif kind != "none":
			var tip := Vector2(0.0, -10.0).rotated(ang) + pivot
			var bl := Vector2(-7.0, 7.0).rotated(ang) + pivot
			var br := Vector2(7.0, 7.0).rotated(ang) + pivot
			draw_colored_polygon(PackedVector2Array([tip, br, bl]), accent)
		draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
		var ts: int = roundi(17.0 * u)
		var ss: int = roundi(12.0 * u)
		var tx: float = 52.0 * u
		var dist: String = ""
		var show_turn: bool = kind == "left" or kind == "right" or kind == "uturn"
		if GpsRoute.reachable and not (kind == "uturn" and GpsRoute.turn_dist_m < 1.0):
			dist = GpsRoute.format_dist(GpsRoute.turn_dist_m if show_turn else GpsRoute.remain_m)
		var ty: float = 22.0 * u + 0.35 * ts
		draw_string(Speedo.F_NUM, Vector2(tx, ty + 1.5), title, HORIZONTAL_ALIGNMENT_LEFT, -1, ts, Color(0, 0, 0, 0.45))
		draw_string(Speedo.F_NUM, Vector2(tx, ty), title, HORIZONTAL_ALIGNMENT_LEFT, -1, ts, Color(0.95, 0.98, 1.0))
		if dist != "":
			draw_string(Speedo.F_NUM, Vector2(0.0, ty), dist, HORIZONTAL_ALIGNMENT_RIGHT, size.x - 12.0 * u, ts, accent)
		var sub: String = ""
		if kind == "uturn" and GpsRoute.turn_dist_m < 1.0:
			sub = "Turn around  •  %s left" % GpsRoute.format_dist(GpsRoute.remain_m)
		elif show_turn:
			sub = "%s to waypoint" % GpsRoute.format_dist(GpsRoute.remain_m)
		elif kind == "none":
			sub = "No road reaches this pin"
		if sub != "":
			draw_string(Speedo.F_TXT, Vector2(tx, 41.0 * u + 0.35 * ss), sub, HORIZONTAL_ALIGNMENT_LEFT, -1, ss, Color(0.72, 0.80, 0.86))


class _HeatStars extends Control:
	var police: PoliceManager = null
	var u: float = 1.0
	var _t: float = 0.0

	func _process(dt: float) -> void:
		if not visible:
			return
		_t += dt
		queue_redraw()

	func _draw() -> void:
		if police == null or police.heat <= 0:
			return
		draw_set_transform(Vector2.ZERO, 0.0, Vector2(u, u))
		var h: int = clampi(police.heat, 0, PoliceManager.MAX_HEAT)
		var bust_p: float = police.bust_progress()
		var esc_p: float = police.escape_progress()
		var flash_red: bool = fmod(_t * 4.5, 1.0) < 0.5
		var accent: Color = Color(1.0, 0.22, 0.26) if flash_red else Color(0.24, 0.62, 1.0)
		if esc_p > 0.0:
			accent = Color(0.26, 0.92, 1.0)
		elif bust_p > 0.0:
			accent = Color(1.0, 0.20, 0.22)
		for i: int in PoliceManager.MAX_HEAT:
			var cx: float = 22.0 + float(i) * 34.0
			var cy: float = 19.0
			var filled: bool = i < h and (esc_p <= 0.0 or flash_red)  # stars blink while you are losing them
			var star_pts: PackedVector2Array = _star_poly(Vector2(cx, cy), 13.0, 5.8)
			var shadow_pts: PackedVector2Array = _star_poly(Vector2(cx + 1.2, cy + 1.8), 13.0, 5.8)
			draw_colored_polygon(shadow_pts, Color(0.0, 0.0, 0.0, 0.55))
			if filled:
				draw_colored_polygon(star_pts, Color(1.0, 0.86, 0.24))
				var ring := PackedVector2Array(star_pts)
				ring.append(star_pts[0])
				draw_polyline(ring, accent, 1.8, true)
			else:
				draw_colored_polygon(star_pts, Color(0.08, 0.10, 0.14, 0.58))
				var ring := PackedVector2Array(star_pts)
				ring.append(star_pts[0])
				draw_polyline(ring, Color(0.55, 0.60, 0.68, 0.55), 1.2, true)
		if bust_p > 0.0 or esc_p > 0.0:
			var prog: float = bust_p if bust_p > 0.0 else esc_p
			var bar_col: Color = Color(1.0, 0.24, 0.26) if bust_p > 0.0 else Color(0.26, 0.92, 1.0)
			draw_rect(Rect2(6.0, 40.0, 164.0, 7.0), Color(0.04, 0.05, 0.08, 0.78))
			draw_rect(Rect2(7.0, 41.0, 162.0 * prog, 5.0), bar_col)
		draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)

	static func _star_poly(center: Vector2, r_out: float, r_in: float) -> PackedVector2Array:
		var pts := PackedVector2Array()
		for k: int in 10:
			var ang: float = -PI * 0.5 + float(k) * PI / 5.0
			var rad: float = r_out if (k % 2 == 0) else r_in
			pts.append(center + Vector2(cos(ang), sin(ang)) * rad)
		return pts
