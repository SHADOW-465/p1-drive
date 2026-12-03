shader_type spatial;
// Water: multi-band directional swells + crisp wind wavelets (10-40 m) + scrolling ripples,
// deep navy-slate ocean body, controlled dielectric sky/sun glint (no flat white sheet), shore-only foam.
// UV = world-space XZ in metres; COLOR.r = depth factor (0 shallow .. 1 deep; OSM sea ~0.37), COLOR.g = river flow mask.

global uniform float night_factor;
global uniform float wetness;

varying vec3 v_world_pos;

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}

float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(
		mix(hash(i), hash(i + vec2(1.0, 0.0)), f.x),
		mix(hash(i + vec2(0.0, 1.0)), hash(i + vec2(1.0, 1.0)), f.x),
		f.y
	);
}

// Directional sharpened wave (trochoid-like crest via 2nd harmonic): returns vec3(slope_x, slope_z, height).
vec3 dir_wave(vec2 p, vec2 dir, float k, float spd, float amp, float t) {
	float ph = dot(p, dir) * k + t * spd;
	float h = sin(ph) + 0.28 * sin(2.0 * ph);
	float dh = (cos(ph) + 0.56 * cos(2.0 * ph)) * amp;
	return vec3(dir.x * dh, dir.y * dh, h * amp);
}

// Broad ocean swells (6-24 m) + distinct near/mid wind waves (1.2-4.2 m, clearly visible at 10-40 m and beyond).
vec3 wave_field(vec2 p, float flow, float near_w, float mid_w, float far_fade) {
	float t = TIME;
	vec3 w = vec3(0.0);
	float swell_m = mix(0.45, 1.0, far_fade);
	// Long / medium swells
	w += dir_wave(p, vec2(0.82, 0.57), 0.28, 0.65, 0.125 * swell_m, t);
	w += dir_wave(p, vec2(-0.52, 0.85), 0.48, 0.92, 0.115 * swell_m, t);
	w += dir_wave(p, vec2(0.28, -0.96), 0.90, 1.25 + flow * 1.4, 0.105 * mid_w, t);
	w += dir_wave(p, vec2(-0.92, -0.39), 1.40, 1.55, 0.095 * mid_w, t);
	// Small wind waves (~1.3-3.5 m wavelengths): crisp wave faces at 10-40 m
	if (near_w > 0.005) {
		w += dir_wave(p, vec2(0.68, -0.73), 2.05, 1.95, 0.135 * near_w, t);
		w += dir_wave(p, vec2(-0.34, 0.94), 2.85, 2.35 + flow * 1.6, 0.115 * near_w, t);
		w += dir_wave(p, vec2(0.95, 0.31), 4.10, 2.80, 0.080 * near_w, t);
	}
	return w;
}

float ripple_h(vec2 p, float flow) {
	vec2 p1 = p * 0.85 + vec2(TIME * 0.32, -TIME * (0.24 + 0.85 * flow));
	vec2 p2 = vec2(p.x * 1.65 - p.y * 0.88, p.x * 0.88 + p.y * 1.65) + vec2(-TIME * 0.42, TIME * 0.31);
	return vnoise(p1) * 0.6 + vnoise(p2) * 0.4;
}

void vertex() {
	v_world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	float depth_t = clamp(COLOR.r, 0.0, 1.0);
	float flow = COLOR.g;
	float dist = length(VERTEX);
	float calm = 1.0 - 0.50 * night_factor;
	// Keep small wind waves crisp through 10-70 m, fading gently into mid-field chop before aliasing
	float near_w = 1.0 - smoothstep(60.0, 200.0, dist);
	float fine_w = 1.0 - smoothstep(25.0, 110.0, dist);
	float mid_w = 1.0 - smoothstep(240.0, 800.0, dist);
	float far_fade = 1.0 - smoothstep(320.0, 1600.0, dist);

	vec2 wp = UV;
	vec3 wf = wave_field(wp, flow, near_w, mid_w, far_fade);
	vec2 slope = wf.xy;
	float wave_h = wf.z;

	// Scrolling near ripples (breaks up wave regularity at 5-100 m)
	float r0 = ripple_h(wp * 1.35, flow);
	if (fine_w > 0.005) {
		float rx = ripple_h((wp + vec2(0.10, 0.0)) * 1.35, flow);
		float rz = ripple_h((wp + vec2(0.0, 0.10)) * 1.35, flow);
		slope += vec2(r0 - rx, r0 - rz) * (3.2 * fine_w);
	}
	// Mid-field chop (~5 m wavelets) so 50-400 m water reads as textured sea, not a smooth sheet
	vec2 wm = wp * 0.22;
	float m0 = ripple_h(wm, flow);
	if (mid_w > 0.005) {
		float mx = ripple_h(wm + vec2(0.14, 0.0), flow);
		float mz = ripple_h(wm + vec2(0.0, 0.14), flow);
		slope += vec2(m0 - mx, m0 - mz) * (1.85 * mid_w);
	}

	slope *= calm * mix(1.0, 1.55, wetness);
	// Dampen extreme waves right at the very edge of the shore
	slope *= mix(0.35, 1.0, smoothstep(0.0, 0.07, depth_t));
	vec3 wn = normalize(vec3(-slope.x, 1.0, -slope.y));

	vec3 view_dir = normalize((INV_VIEW_MATRIX * vec4(VIEW, 0.0)).xyz);
	float ndv = clamp(dot(wn, view_dir), 0.0, 1.0);
	float fresnel = 0.02 + 0.98 * pow(1.0 - ndv, 5.0);

	// Depth colour: calibrated so OSM sea (depth_t ~0.37) and procedural sea both reach rich dark ocean depth.
	vec3 shallow_col = mix(vec3(0.030, 0.110, 0.125), vec3(0.065, 0.125, 0.085), flow);
	vec3 mid_col = mix(vec3(0.010, 0.048, 0.092), vec3(0.024, 0.075, 0.065), flow);
	vec3 deep_col = mix(vec3(0.004, 0.018, 0.044), vec3(0.012, 0.038, 0.040), flow);
	vec3 water_body = mix(shallow_col, mid_col, smoothstep(0.012, 0.13, depth_t));
	water_body = mix(water_body, deep_col, smoothstep(0.10, 0.32, depth_t));

	// Trough darkening & sunlit crest lift so waves show clear 3D relief even at grazing angles
	float crest = clamp(wave_h * 3.4 + (r0 - 0.5) * 0.55 * near_w + (m0 - 0.5) * 0.45 * mid_w, -1.0, 1.0);
	water_body *= mix(0.68, 1.32, crest * 0.5 + 0.5);
	// Overcast / rain: desaturated, darker slate sea
	water_body = mix(water_body, vec3(dot(water_body, vec3(0.33))) * vec3(0.88, 0.96, 1.04), wetness * 0.55) * (1.0 - 0.32 * wetness);
	water_body *= 1.0 - 0.78 * night_factor;

	// Subtle dark-navy Fresnel absorption tint only (let PBR sky IBL + sun handle actual reflections; no white sheet)
	vec3 sky_tint = mix(vec3(0.020, 0.052, 0.105), vec3(0.005, 0.010, 0.022), night_factor);
	sky_tint = mix(sky_tint, vec3(0.06, 0.07, 0.085) * (1.0 - 0.7 * night_factor), wetness * 0.7);
	vec3 col = mix(water_body, sky_tint, clamp(fresnel * 0.18, 0.0, 0.18));

	// Shoreline foam ONLY: narrow band tight to depth_t ~0, noise-broken and gently lapping
	float shore_band = 1.0 - smoothstep(0.003, 0.062, depth_t);
	float surf = r0 * 0.55 + 0.45 * vnoise(wp * 0.38 + vec2(TIME * 0.06, -TIME * 0.04));
	float foam_wave = smoothstep(0.48, 0.78, surf + shore_band * 0.36 + sin(TIME * 1.4 - depth_t * 42.0) * 0.10);
	float foam = shore_band * foam_wave * (1.0 - flow * 0.65) * (1.0 - smoothstep(160.0, 420.0, dist));
	vec3 foam_col = mix(vec3(0.68, 0.76, 0.80), vec3(0.09, 0.12, 0.16), night_factor) * (1.0 - 0.25 * wetness);
	col = mix(col, foam_col, foam * 0.84);

	ALBEDO = col;
	// Higher grazing/far roughness damps horizon sky mirror wash-out while near wave facets stay crisp for sun glints
	float chop_r = clamp(length(slope) * 0.14, 0.0, 0.09);
	float base_r = mix(0.22, 0.09, near_w) + chop_r + (1.0 - ndv) * 0.07;
	ROUGHNESS = mix(mix(clamp(base_r, 0.09, 0.36), 0.30, wetness), 0.75, foam);
	SPECULAR = mix(mix(0.18, 0.30, near_w), 0.08, foam);
	METALLIC = 0.0;
	// Opaque quickly past the shallow shore edge so bright sand seafloor stops washing out open sea colour
	ALPHA = clamp(mix(0.42, 0.98, smoothstep(0.002, 0.12, depth_t)) + fresnel * 0.22 + foam * 0.45, 0.0, 0.98);
	NORMAL = normalize((VIEW_MATRIX * vec4(wn, 0.0)).xyz);
}
