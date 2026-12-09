extends Node
## Input map (PLAN §5) and persistent user settings + Low/Medium/High presets (T17b/T29).

signal settings_changed
signal high_preset_hook(enabled: bool, env: Environment, sun: DirectionalLight3D)

const CONFIG_PATH: String = "user://settings.cfg"

const KEYS: Dictionary = {
	"throttle": [KEY_W, KEY_UP], "brake": [KEY_S, KEY_DOWN],
	"steer_left": [KEY_A, KEY_LEFT], "steer_right": [KEY_D, KEY_RIGHT],
	"handbrake": [KEY_SPACE], "drs": [KEY_SHIFT], "camera_toggle": [KEY_C],
	"respawn": [KEY_R], "radio_next": [KEY_N], "radio_prev": [KEY_B], "radio_toggle": [KEY_V],
	"map_toggle": [KEY_M], "time_skip": [KEY_T], "fps_toggle": [KEY_F3], "pause": [KEY_ESCAPE],
	"companion_toggle": [KEY_P], "drift_toggle": [KEY_G],
	"look_left": [KEY_Q], "look_right": [KEY_E],
	"autopilot_toggle": [KEY_F6], "garage_interact": [KEY_F],  # E is Look Right
	"drive_mode_toggle": [KEY_X], "race_cancel": [KEY_BACKSPACE],
	"police_toggle": [KEY_F7],
}
## Rebindable actions (keyboard only) in menu order. companion_toggle stays fixed: nothing handles it yet.
const BIND_LABELS: Dictionary = {
	"throttle": "Throttle", "brake": "Brake / Reverse", "steer_left": "Steer Left", "steer_right": "Steer Right",
	"handbrake": "Handbrake", "drift_toggle": "Drift Mode", "drs": "DRS", "camera_toggle": "Camera",
	"look_left": "Look Left", "look_right": "Look Right", "map_toggle": "Map", "respawn": "Respawn",
	"autopilot_toggle": "Autopilot", "time_skip": "Time +1h", "radio_next": "Radio Next",
	"radio_prev": "Radio Previous", "radio_toggle": "Radio Play / Pause", "fps_toggle": "FPS Counter",
	"pause": "Pause Menu", "garage_interact": "Garage (paint)",
	"drive_mode_toggle": "Drive Mode", "race_cancel": "Cancel Race",
	"police_toggle": "Police On / Off",
}
const PAD_BUTTONS: Dictionary = {
	"handbrake": 0, "drs": 10, "camera_toggle": 3, "respawn": 4, "radio_next": 14,
	"radio_prev": 13, "radio_toggle": 11, "time_skip": 12, "pause": 6, "drift_toggle": 2,
}
# action -> [axis, sign]
const PAD_AXES: Dictionary = {
	"throttle": [5, 1.0], "brake": [4, 1.0], "steer_left": [0, -1.0], "steer_right": [0, 1.0],
}

const PRESET_NAMES: PackedStringArray = ["low", "medium", "high"]
const PRESETS: Dictionary = {
	"low": {
		"resolution_scale": 0.85,
		"shadow_quality": 1,
		"aa_mode": 0,
		"glow": false,
		"ssao": false,
		"ssr": false,
		"reflections": 0,
		"draw_distance": 2400.0,
		"scatter_density": 0.5,
		"scatter_range": 300.0,
		"motion_blur": false,
	},
	"medium": {
		"resolution_scale": 1.0,
		"shadow_quality": 2,
		"aa_mode": 1,
		"glow": true,
		"ssao": false,
		"ssr": false,
		"reflections": 1,
		"draw_distance": 3600.0,
		"scatter_density": 1.0,
		"scatter_range": 450.0,
		"motion_blur": false,
	},
	"high": {
		"resolution_scale": 1.0,
		"shadow_quality": 3,
		"aa_mode": 2,
		"glow": true,
		"ssao": true,
		"ssr": true,
		"reflections": 2,
		"draw_distance": 4500.0,
		"scatter_density": 1.35,
		"scatter_range": 600.0,
		"motion_blur": true,
	},
}

# Graphics
var preset: String = "medium"
var resolution_scale: float = 1.0
var shadow_quality: int = 2  # 0 Off, 1 Low, 2 Med, 3 High
var aa_mode: int = 1  # 0 Off, 1 MSAA 2x, 2 MSAA 4x, 3 FXAA
var glow: bool = true
var ssao: bool = false
var ssr: bool = false
var reflections: int = 1  # 0 Off, 1 Sky, 2 High
var draw_distance: float = 3600.0
var scatter_density: float = 1.0
var scatter_range: float = 450.0
var motion_blur: bool = false

# Display
var fullscreen: bool = false
var vsync: bool = true
var fov_offset: float = 0.0
var fps_visible: bool = false
var minimap_visible: bool = true

# Audio
var master_vol: float = 1.0
var sfx_vol: float = 1.0
var music_vol: float = 0.8

# Controls
var steer_sensitivity: float = 1.0
var countersteer_assist: float = 0.5

const TRAFFIC_DENSITIES: PackedStringArray = ["off", "low", "normal"]
const DRIVE_MODES: PackedStringArray = ["normal", "sport"]

# Gameplay
var auto_headlights: bool = true
var car_id: String = "mclaren_p1_vecarz"  # data/cars.json id; CarRegistry.resolve() falls back when the asset is missing
var weather_mode: String = "clear"
var companion_visible: bool = false
var music_dir: String = ""
var map_id: String = "triland"  # OsmWorld reads this from CONFIG_PATH at start-up (applies on next start)
var drive_mode: String = "normal"  # "normal" | "sport" (DRIVE_MODES)
var autopilot_max_kmh: float = 90.0
var free_play: bool = true  # false: the Car dropdown lists only cars owned (Wallet)
var traffic_density: String = "low"  # "off" | "low" | "normal"
var pedestrian_density: String = "low"  # "off" | "low" | "normal" (TRAFFIC_DENSITIES)
var police_enabled: bool = true  # F7 / pause: no chases when false

var paint: Dictionary = {}  # car id -> {"color": Color, "matte": bool}; missing = the car's own colour
var key_binds: Dictionary = {}  # BIND_LABELS action -> [primary, optional secondary] physical keycodes
var config_path: String = CONFIG_PATH  # tests point this at a temp file

var _high_handlers: Array[Callable] = []
var _headless: bool = false


func _init() -> void:
	_headless = DisplayServer.get_name() == "headless"
	for action: String in KEYS:
		if not InputMap.has_action(action):
			InputMap.add_action(action, 0.15)
		for key: int in KEYS[action]:
			var ev := InputEventKey.new()
			ev.physical_keycode = key as Key
			InputMap.action_add_event(action, ev)
	for action: String in PAD_BUTTONS:
		if not InputMap.has_action(action):
			InputMap.add_action(action, 0.15)
		var ev := InputEventJoypadButton.new()
		ev.button_index = PAD_BUTTONS[action] as JoyButton
		InputMap.action_add_event(action, ev)
	for action: String in PAD_AXES:
		if not InputMap.has_action(action):
			InputMap.add_action(action, 0.15)
		var ev := InputEventJoypadMotion.new()
		ev.axis = PAD_AXES[action][0] as JoyAxis
		ev.axis_value = PAD_AXES[action][1]
		InputMap.action_add_event(action, ev)
	reset_keys()


func _ready() -> void:
	if music_dir == "":
		music_dir = _default_music_dir()
	load_settings()
	var arg_dm: String = arg_value("--drive_mode", "").to_lower()
	if DRIVE_MODES.has(arg_dm):
		drive_mode = arg_dm
	call_deferred("apply_all")


func _default_music_dir() -> String:
	var home: String = OS.get_environment("USERPROFILE")
	if home == "":
		home = OS.get_environment("HOME")
	return home.path_join("Music").path_join("P1Drive") if home != "" else ""


func is_high() -> bool:
	return preset == "high"


func is_sport() -> bool:
	return drive_mode == "sport"


func register_high_handler(cb: Callable) -> void:
	if not _high_handlers.has(cb):
		_high_handlers.append(cb)


func apply_preset(preset_name: String) -> void:
	var key: String = preset_name.to_lower()
	if not PRESETS.has(key):
		return
	preset = key
	var p: Dictionary = PRESETS[key]
	resolution_scale = p["resolution_scale"]
	shadow_quality = p["shadow_quality"]
	aa_mode = p["aa_mode"]
	glow = p["glow"]
	ssao = p["ssao"]
	ssr = p["ssr"]
	reflections = p["reflections"]
	draw_distance = p["draw_distance"]
	scatter_density = p["scatter_density"]
	scatter_range = p["scatter_range"]
	motion_blur = p["motion_blur"]


func snapshot() -> Dictionary:
	return {
		"preset": preset, "resolution_scale": resolution_scale, "shadow_quality": shadow_quality,
		"aa_mode": aa_mode, "glow": glow, "ssao": ssao, "ssr": ssr, "reflections": reflections,
		"draw_distance": draw_distance, "scatter_density": scatter_density, "scatter_range": scatter_range,
		"motion_blur": motion_blur, "fullscreen": fullscreen, "vsync": vsync,
		"fov_offset": fov_offset, "fps_visible": fps_visible, "minimap_visible": minimap_visible,
		"master_vol": master_vol,
		"sfx_vol": sfx_vol, "music_vol": music_vol, "steer_sensitivity": steer_sensitivity,
		"countersteer_assist": countersteer_assist, "auto_headlights": auto_headlights,
		"weather_mode": weather_mode, "companion_visible": companion_visible, "music_dir": music_dir, "car_id": car_id, "map_id": map_id, "free_play": free_play,
		"autopilot_max_kmh": autopilot_max_kmh, "drive_mode": drive_mode, "traffic_density": traffic_density, "pedestrian_density": pedestrian_density, "police_enabled": police_enabled, "key_binds": key_binds.duplicate(true),
	}


func restore(d: Dictionary) -> void:
	for k: String in d:
		set(k, d[k].duplicate(true) if d[k] is Dictionary else d[k])
	apply_key_binds()


## Saved garage paint of a car: {"color", "matte"}, or {} for the default colour.
func get_paint(id: String) -> Dictionary:
	return paint.get(id, {})


## color null clears the entry (default colour).
func set_paint(id: String, color: Variant, matte: bool = false) -> void:
	if color is Color:
		paint[id] = {"color": color, "matte": matte}
	else:
		paint.erase(id)


## Replaces the keyboard events of every rebindable action with key_binds (gamepad events untouched).
func apply_key_binds() -> void:
	for a: String in key_binds:
		for ev: InputEvent in InputMap.action_get_events(a):
			if ev is InputEventKey:
				InputMap.action_erase_event(a, ev)
		for key: int in key_binds[a]:
			var ev := InputEventKey.new()
			ev.physical_keycode = key as Key
			InputMap.action_add_event(a, ev)


## Binds key to slot (0 primary, 1 secondary). A key already used is swapped: the other
## action takes this slot's old key. Returns a status message ("" when nothing to report).
func bind_key(action: String, slot: int, key: int) -> String:
	var mine: Array = key_binds[action]
	var old: int = mine[slot] if slot < mine.size() else 0
	if key == old:
		return ""
	var msg: String = ""
	for a: String in key_binds:
		var other: Array = key_binds[a]
		var j: int = other.find(key)
		if j < 0:
			continue
		if old == 0 and j == 0:
			return "%s is the only key for %s" % [key_name(key), BIND_LABELS[a]]
		if old == 0:
			other.remove_at(j)
			msg = "%s removed from %s" % [key_name(key), BIND_LABELS[a]]
		else:
			other[j] = old
			if a != action:
				msg = "Swapped: %s now uses %s" % [BIND_LABELS[a], key_name(old)]
	if slot < mine.size():
		mine[slot] = key
	else:
		mine.append(key)
	apply_key_binds()
	return msg


## Clears a secondary key; primaries (including Pause) can only be replaced, never cleared.
func clear_key(action: String, slot: int) -> bool:
	var ks: Array = key_binds[action]
	if slot == 0 or ks.size() < 2:
		return false
	ks.remove_at(1)
	apply_key_binds()
	return true


## Restores defaults for one action (swapping out of other actions) or for all when action is "".
func reset_keys(action: String = "") -> void:
	if action == "":
		for a: String in BIND_LABELS:
			key_binds[a] = (KEYS[a] as Array).duplicate()
		apply_key_binds()
		return
	var def: Array = KEYS[action]
	for slot: int in def.size():
		bind_key(action, slot, def[slot])
	if def.size() == 1:
		clear_key(action, 1)


func key_name(key: int) -> String:
	return OS.get_keycode_string(key as Key)


func key_hint(action: String) -> String:
	var names: PackedStringArray = []
	for key: int in key_binds[action]:
		names.append(key_name(key))
	return " / ".join(names)


func load_settings() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(config_path) != OK:
		apply_preset("medium")
		drive_mode = "normal"
		traffic_density = "low"
		pedestrian_density = "low"
		paint.clear()
		return
	var saved_preset: String = str(cfg.get_value("graphics", "preset", "medium"))
	apply_preset(saved_preset if PRESETS.has(saved_preset) else "medium")
	for k: String in ["resolution_scale", "shadow_quality", "aa_mode", "glow", "ssao", "ssr", "reflections", "draw_distance", "scatter_density", "scatter_range", "motion_blur"]:
		if cfg.has_section_key("graphics", k):
			set(k, cfg.get_value("graphics", k))
	for k: String in ["fullscreen", "vsync", "fov_offset", "fps_visible", "minimap_visible"]:
		if cfg.has_section_key("display", k):
			set(k, cfg.get_value("display", k))
	for k: String in ["master_vol", "sfx_vol", "music_vol"]:
		if cfg.has_section_key("audio", k):
			set(k, cfg.get_value("audio", k))
	for k: String in ["steer_sensitivity", "countersteer_assist"]:
		if cfg.has_section_key("controls", k):
			set(k, cfg.get_value("controls", k))
	for a: String in BIND_LABELS:  # missing / invalid entries fall back to defaults
		var ks: Array = []
		var v: Variant = cfg.get_value("controls", "key_" + a, [])
		if v is Array or v is PackedInt32Array:
			for k: Variant in v:
				if typeof(k) == TYPE_INT and int(k) > 0 and not ks.has(int(k)) and ks.size() < 2:
					ks.append(int(k))
		key_binds[a] = ks if not ks.is_empty() else (KEYS[a] as Array).duplicate()
	apply_key_binds()
	for k: String in ["auto_headlights", "weather_mode", "companion_visible", "music_dir", "car_id", "map_id", "drive_mode", "autopilot_max_kmh", "free_play", "traffic_density", "pedestrian_density", "police_enabled"]:
		if cfg.has_section_key("gameplay", k):
			set(k, cfg.get_value("gameplay", k))
	drive_mode = str(cfg.get_value("gameplay", "drive_mode", "normal")).to_lower()
	if not DRIVE_MODES.has(drive_mode):
		drive_mode = "normal"
	traffic_density = str(cfg.get_value("gameplay", "traffic_density", "low")).to_lower()
	if not TRAFFIC_DENSITIES.has(traffic_density):
		traffic_density = "low"
	pedestrian_density = str(cfg.get_value("gameplay", "pedestrian_density", "low")).to_lower()
	if not TRAFFIC_DENSITIES.has(pedestrian_density):
		pedestrian_density = "low"
	if cfg.has_section_key("gameplay", "autopilot_max_kmh"):
		autopilot_max_kmh = clampf(float(cfg.get_value("gameplay", "autopilot_max_kmh")), 30.0, 400.0)
	if music_dir == "":
		music_dir = _default_music_dir()
	paint.clear()
	for id: String in cfg.get_section_keys("paint") if cfg.has_section("paint") else PackedStringArray():
		var v: Variant = cfg.get_value("paint", id)
		if v is Array and (v as Array).size() == 2 and v[0] is Color:
			paint[id] = {"color": v[0], "matte": bool(v[1])}


func save_settings() -> void:
	var cfg := ConfigFile.new()
	for k: String in ["preset", "resolution_scale", "shadow_quality", "aa_mode", "glow", "ssao", "ssr", "reflections", "draw_distance", "scatter_density", "scatter_range", "motion_blur"]:
		cfg.set_value("graphics", k, get(k))
	for k: String in ["fullscreen", "vsync", "fov_offset", "fps_visible", "minimap_visible"]:
		cfg.set_value("display", k, get(k))
	for k: String in ["master_vol", "sfx_vol", "music_vol"]:
		cfg.set_value("audio", k, get(k))
	for k: String in ["steer_sensitivity", "countersteer_assist"]:
		cfg.set_value("controls", k, get(k))
	for a: String in key_binds:
		cfg.set_value("controls", "key_" + a, key_binds[a])
	for k: String in ["auto_headlights", "weather_mode", "companion_visible", "music_dir", "car_id", "map_id", "drive_mode", "autopilot_max_kmh", "free_play", "traffic_density", "pedestrian_density", "police_enabled"]:
		cfg.set_value("gameplay", k, get(k))
	for id: String in paint:
		cfg.set_value("paint", id, [paint[id]["color"], paint[id]["matte"]])
	cfg.save(config_path)


func apply_all(root: Node = null) -> void:
	_apply_audio()
	_apply_display_and_viewport()
	var scene_root: Node = root if root != null else (get_tree().current_scene if is_inside_tree() else null)
	if scene_root != null:
		var we: WorldEnvironment = null
		var env: Environment = null
		var sun: DirectionalLight3D = null
		for n: Node in scene_root.find_children("*", "WorldEnvironment", true, false):
			we = n as WorldEnvironment
			env = we.environment
			break
		if we != null and we.camera_attributes is CameraAttributesPractical:
			var is_fwd_ae: bool = RenderingServer.get_current_rendering_method() == "forward_plus"
			(we.camera_attributes as CameraAttributesPractical).auto_exposure_enabled = is_fwd_ae and (preset != "low")
		for n: Node in scene_root.find_children("*", "DirectionalLight3D", true, false):
			sun = n as DirectionalLight3D
			break
		var cam: Camera3D = get_viewport().get_camera_3d() if is_inside_tree() else null
		apply_graphics_to_world(env, sun, cam)
	settings_changed.emit()


func apply_graphics_to_world(env: Environment, sun: DirectionalLight3D, cam: Camera3D = null) -> void:
	var is_fwd: bool = RenderingServer.get_current_rendering_method() == "forward_plus"
	if env != null:
		env.glow_enabled = glow
		env.tonemap_mode = Environment.TONE_MAPPER_FILMIC if preset == "low" else Environment.TONE_MAPPER_ACES
		if env.sky != null:
			if preset == "low":
				env.sky.radiance_size = Sky.RADIANCE_SIZE_64
			elif is_high():
				env.sky.radiance_size = Sky.RADIANCE_SIZE_256
			else:
				env.sky.radiance_size = Sky.RADIANCE_SIZE_128
		if reflections == 0:
			env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
			env.ambient_light_sky_contribution = 0.0
			env.reflected_light_source = Environment.REFLECTION_SOURCE_DISABLED
		else:
			env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
			env.ambient_light_sky_contribution = 0.70 if preset == "low" else (0.90 if reflections == 1 else 1.0)
			env.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
		if is_fwd:
			env.ssao_enabled = ssao
			env.ssil_enabled = ssao and is_high()
			env.sdfgi_enabled = is_high()
			env.ssr_enabled = ssr
			env.volumetric_fog_enabled = (preset != "low")
	if sun != null:
		sun.shadow_enabled = shadow_quality > 0
		var sizes: PackedInt32Array = [512, 1024, 2048, 4096]
		if not _headless:
			RenderingServer.directional_shadow_atlas_set_size(sizes[clampi(shadow_quality, 0, 3)], true)
		var dists: PackedFloat32Array = [0.0, 85.0, 175.0, 320.0]
		sun.directional_shadow_max_distance = dists[clampi(shadow_quality, 0, 3)]
		sun.directional_shadow_fade_start = 0.85
		if shadow_quality <= 1:
			sun.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
			sun.directional_shadow_blend_splits = false
			sun.shadow_bias = 0.05
			sun.shadow_normal_bias = 1.8
		elif shadow_quality == 2:
			sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
			sun.directional_shadow_split_1 = 0.16
			sun.directional_shadow_blend_splits = true
			sun.shadow_bias = 0.03
			sun.shadow_normal_bias = 1.4
		else:
			sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
			sun.directional_shadow_split_1 = 0.07
			sun.directional_shadow_split_2 = 0.22
			sun.directional_shadow_split_3 = 0.50
			sun.directional_shadow_blend_splits = true
			sun.shadow_bias = 0.025
			sun.shadow_normal_bias = 1.2
	if cam != null:
		cam.far = draw_distance
	var high_on: bool = is_high()
	for cb: Callable in _high_handlers:
		if cb.is_valid():
			cb.call(high_on, env, sun)
	high_preset_hook.emit(high_on, env, sun)


func _apply_audio() -> void:
	_set_bus_vol("Master", master_vol)
	_set_bus_vol("SFX", sfx_vol)
	_set_bus_vol("Music", music_vol)


func _set_bus_vol(bus_name: String, lin: float) -> void:
	var idx: int = AudioServer.get_bus_index(bus_name)
	if idx >= 0:
		AudioServer.set_bus_mute(idx, lin <= 0.001)
		AudioServer.set_bus_volume_db(idx, linear_to_db(maxf(lin, 0.001)))


func _apply_display_and_viewport() -> void:
	if _headless or not is_inside_tree():
		return
	var vp: Viewport = get_viewport()
	if vp != null:
		vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR
		vp.scaling_3d_scale = clampf(resolution_scale, 0.5, 1.0)
		match aa_mode:
			0:
				vp.msaa_3d = Viewport.MSAA_DISABLED
				vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_DISABLED
			1:
				vp.msaa_3d = Viewport.MSAA_2X
				vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_DISABLED
			2:
				vp.msaa_3d = Viewport.MSAA_4X
				vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_DISABLED
			3:
				vp.msaa_3d = Viewport.MSAA_DISABLED
				vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA
	var target_mode: DisplayServer.WindowMode = DisplayServer.WINDOW_MODE_FULLSCREEN if fullscreen else DisplayServer.WINDOW_MODE_WINDOWED
	if DisplayServer.window_get_mode() != target_mode:
		DisplayServer.window_set_mode(target_mode)
	var target_vsync: DisplayServer.VSyncMode = DisplayServer.VSYNC_ENABLED if vsync else DisplayServer.VSYNC_DISABLED
	if DisplayServer.window_get_vsync_mode() != target_vsync:
		DisplayServer.window_set_vsync_mode(target_vsync)


func rain_particle_count() -> int:
	if preset == "low":
		return 300
	if preset == "high":
		return 1000
	return 600


func traffic_cap() -> int:
	match traffic_density:
		"off":
			return 0
		"normal":
			return 14 if preset == "high" else 10
		_:
			return 6


func pedestrian_cap() -> int:
	match pedestrian_density:
		"off":
			return 0
		"normal":
			return 24
		_:
			return 12


## True if the flag was passed either as a user arg (after --) or a plain arg.
func has_arg(flag: String) -> bool:
	return OS.get_cmdline_user_args().has(flag) or OS.get_cmdline_args().has(flag)


## Value of "--name=value" from the command line, or def.
func arg_value(flag: String, def: String) -> String:
	for a: String in OS.get_cmdline_user_args() + OS.get_cmdline_args():
		if a.begins_with(flag + "="):
			return a.substr(flag.length() + 1)
	return def
