shader_type spatial;
// Water: sine swells + scrolling ripple normals, depth-based turquoise to deep blue-green, Schlick sky reflection,
// noise-broken shore foam, sun glint via low roughness; duller under rain/overcast, calmer and darker at night.
// UV = world-space XZ in metres; COLOR.r = depth factor (0 shallow .. 1 deep), COLOR.g = river flow mask.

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

// Four directional sine swells (analytic slope, no value-noise grid) + two scrolling noise layers for near-field ripples.
vec2 swell_slope(vec2 p, float flow) {
	float t = TIME;
	vec2 g = vec2(0.0);
	vec2 d1 = vec2(0.80, 0.60);
	vec2 d2 = vec2(-0.55, 0.84);
	vec2 d3 = vec2(0.31, -0.95);
	vec2 d4 = vec2(-0.93, -0.36);
	g += d1 * cos(dot(p, d1) * 0.21 + t * 0.55) * 0.075;
	g += d2 * cos(dot(p, d2) * 0.37 + t * 0.78) * 0.060;
	g += d3 * cos(dot(p, d3) * 0.71 + t * 1.10 + flow * t * 2.0) * 0.045;
	g += d4 * cos(dot(p, d4) * 1.30 + t * 1.45) * 0.030;
	return g;
}

float ripple_h(vec2 p, float flow) {
	vec2 p1 = p * 0.9 + vec2(TIME * 0.30, -TIME * (0.20 + 0.8 * flow));
	vec2 p2 = vec2(p.x * 1.7 - p.y * 0.9, p.x * 0.9 + p.y * 1.7) + vec2(-TIME * 0.38, TIME * 0.26);
	return vnoise(p1) * 0.6 + vnoise(p2) * 0.4;
}

void vertex() {
	v_world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	float depth_t = clamp(COLOR.r, 0.0, 1.0);
	float flow = COLOR.g;
	float dist = length(VERTEX);
	float calm = 1.0 - 0.55 * night_factor;  // calmer at night
	float detail_w = 1.0 - smoothstep(25.0, 140.0, dist);
	float mid_w = 1.0 - smoothstep(250.0, 900.0, dist);
	float far_fade = 1.0 - smoothstep(300.0, 1800.0, dist);  // distant water calms (rougher below) instead of shimmering

	// Slope of the swell sum + near-field ripples (finite difference of two scrolling noise layers)
	vec2 wp = UV;
	vec2 slope = swell_slope(wp, flow) * mix(0.6, 1.0, far_fade);
	float r0 = ripple_h(wp, flow);
	float rx = ripple_h(wp + vec2(0.12, 0.0), flow);
	float rz = ripple_h(wp + vec2(0.0, 0.12), flow);
	slope += vec2(r0 - rx, r0 - rz) * (1.6 * detail_w);
	// Mid-field chop (~6 m wavelets) so the sea between 100 m and the horizon is not a flat sheet.
	vec2 wm = wp * 0.16;
	float m0 = ripple_h(wm, flow);
	slope += vec2(m0 - ripple_h(wm + vec2(0.15, 0.0), flow), m0 - ripple_h(wm + vec2(0.0, 0.15), flow)) * (0.55 * mid_w);
	slope *= calm * mix(1.0, 1.7, wetness);
	vec3 wn = normalize(vec3(-slope.x, 1.0, -slope.y));

	vec3 view_dir = normalize((INV_VIEW_MATRIX * vec4(VIEW, 0.0)).xyz);
	float ndv = clamp(dot(wn, view_dir), 0.0, 1.0);
	float fresnel = 0.02 + 0.98 * pow(1.0 - ndv, 5.0);  // Schlick, water F0 ~ 0.02

	// Depth colour: shallow turquoise -> teal -> deep blue-green. Rivers stay greener and murkier.
	vec3 shallow_col = mix(vec3(0.07, 0.34, 0.36), vec3(0.14, 0.26, 0.17), flow);
	vec3 mid_col = mix(vec3(0.03, 0.24, 0.32), vec3(0.05, 0.17, 0.15), flow);
	vec3 deep_col = mix(vec3(0.015, 0.10, 0.19), vec3(0.03, 0.10, 0.10), flow);
	vec3 water_body = mix(shallow_col, mid_col, smoothstep(0.03, 0.35, depth_t));
	water_body = mix(water_body, deep_col, smoothstep(0.30, 0.90, depth_t));
	// Overcast / rain: duller, greyer, darker body
	water_body = mix(water_body, vec3(dot(water_body, vec3(0.33))) * vec3(0.9, 1.0, 1.05), wetness * 0.5) * (1.0 - 0.3 * wetness);
	water_body *= 1.0 - 0.75 * night_factor;

	vec3 sky_col = mix(vec3(0.16, 0.32, 0.52), vec3(0.015, 0.025, 0.05), night_factor);
	sky_col = mix(sky_col, vec3(0.20, 0.22, 0.25) * (1.0 - 0.7 * night_factor), wetness * 0.7);

	// Shoreline foam: broken by noise so the line is not a ruler edge, pulsing in and out
	float shore_band = 1.0 - smoothstep(0.01, 0.16, depth_t);
	float surf = r0 * 0.5 + 0.5 * vnoise(wp * 0.35 + TIME * 0.05);
	float foam_wave = smoothstep(0.48, 0.80, surf + shore_band * 0.40 + sin(TIME * 1.3 - depth_t * 26.0) * 0.12);
	float foam = shore_band * foam_wave * (1.0 - smoothstep(180.0, 520.0, dist));
	vec3 foam_col = mix(vec3(0.80, 0.86, 0.88), vec3(0.12, 0.15, 0.20), night_factor) * (1.0 - 0.25 * wetness);

	vec3 col = mix(water_body, sky_col, clamp(fresnel * 0.4, 0.0, 0.4));
	col = mix(col, foam_col, foam * 0.8);

	ALBEDO = col;
	// Engine spec = sun glint + sky reflection. Kept below the dielectric default and rougher with distance so grazing
	// water does not turn into a white sky mirror (the "plastic sheet" look).
	ROUGHNESS = mix(mix(mix(0.16, 0.08, detail_w), 0.24, wetness), 0.7, foam);
	SPECULAR = mix(0.22, 0.12, foam);
	METALLIC = 0.0;
	ALPHA = clamp(mix(0.62, 0.97, smoothstep(0.005, 0.28, depth_t)) + fresnel * 0.3 + foam * 0.4, 0.0, 0.98);
	NORMAL = normalize((VIEW_MATRIX * vec4(wn, 0.0)).xyz);
}
