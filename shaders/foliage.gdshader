shader_type spatial;
render_mode cull_disabled, depth_draw_opaque;
// Realistic vegetation shader (R3): PBR diff/nor/arm, per-instance tint, gentle wind sway,
// sunlit leaf backlight translucency, rain wetness, and screen-space dither LOD/distance fade.

global uniform float wetness;
global uniform float night_factor;

uniform sampler2D tex_diff : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D tex_nor : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D tex_arm : filter_linear_mipmap_anisotropic, repeat_enable;

uniform vec4 albedo_tint : source_color = vec4(1.0, 1.0, 1.0, 1.0);
uniform float uv_scale = 1.0;
uniform float alpha_scissor : hint_range(0.0, 1.0) = 0.0;
uniform float normal_strength : hint_range(0.0, 2.0) = 1.0;
uniform float normal_up_bias : hint_range(0.0, 1.0) = 0.0;
uniform float roughness_scale : hint_range(0.1, 2.0) = 1.0;
uniform float backlight_strength : hint_range(0.0, 1.0) = 0.25;
uniform float wind_amp : hint_range(0.0, 0.5) = 0.06;
uniform float wind_height_scale : hint_range(0.1, 20.0) = 1.0;
// How much rain glosses the surface (1 = full wet film). Needle cards shed water: low, or they mirror an overcast sky white.
uniform float wet_gloss : hint_range(0.0, 1.0) = 1.0;

uniform float fade_in_start = -10.0;
uniform float fade_in_end = -5.0;
uniform float fade_out_start = 420.0;
uniform float fade_out_end = 460.0;
// The engine culls a scatter chunk (256 m cell, scatter.gd) by its AABB centre with visibility ranges padded by the
// band's margin, so a tree's distance is clamped to its chunk centre distance +- margin per band: no tree waits on a
// LOD the engine already culled. Default margin 1e9: plain per-tree distance.
uniform float fade_in_margin = 1e9;
uniform float fade_out_margin = 1e9;

varying vec3 inst_pos;
varying float cam_dist;
varying vec2 inst_dist;  // main camera to instance origin, clamped for the fade-in / fade-out band: one value per tree, equal for LOD0, LOD1 and the shadow pass

float ign(vec2 p) {
	return fract(52.9829189 * fract(dot(p, vec2(0.06711056, 0.00583715))));
}

void vertex() {
	vec3 world_origin = (MODEL_MATRIX * vec4(0.0, 0.0, 0.0, 1.0)).xyz;
	inst_pos = world_origin;
	float h = clamp(VERTEX.y / wind_height_scale, 0.0, 1.5);
	if (wind_amp > 0.0001 && h > 0.01) {
		float phase = TIME * 1.45 + world_origin.x * 0.23 + world_origin.z * 0.19;
		float sway_x = sin(phase + VERTEX.y * 0.6) * wind_amp * h * h;
		float sway_z = cos(phase * 0.83 + VERTEX.x * 0.5) * wind_amp * 0.65 * h * h;
		VERTEX.x += sway_x;
		VERTEX.z += sway_z;
	}
	if (normal_up_bias > 0.001) {
		NORMAL = normalize(mix(NORMAL, vec3(0.0, 1.0, 0.0), normal_up_bias));
	}
	vec3 view_pos = (MODELVIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	cam_dist = length(view_pos);
	// Chunk centre from the tree's cell: chunks tile a 256 m grid and origin shifts are whole 1024 m steps, so the grid
	// holds in local space. ponytail: tree height stands in for the AABB centre height; scatter.gd CULL_SLACK covers it.
	vec2 cell_c = (floor(world_origin.xz / 256.0) + 0.5) * 256.0;
	vec3 lod_centre = vec3(cell_c.x, world_origin.y, cell_c.y);
	float chunk_d = length(lod_centre - MAIN_CAM_INV_VIEW_MATRIX[3].xyz);
	float tree_d = length(world_origin - MAIN_CAM_INV_VIEW_MATRIX[3].xyz);
	inst_dist = vec2(clamp(tree_d, chunk_d - fade_in_margin, chunk_d + fade_in_margin), clamp(tree_d, chunk_d - fade_out_margin, chunk_d + fade_out_margin));
	// Fully faded instance (outside this LOD's band): degenerate triangles, no fragments.
	if ((fade_in_end > fade_in_start && inst_dist.x <= fade_in_start) || (fade_out_end > fade_out_start && inst_dist.y >= fade_out_end)) {
		VERTEX = vec3(0.0);
	}
}

void fragment() {
	// Per-tree dithered crossfade (only inside the short 15 m fade bands): a fade-in keeps exactly the noise values
	// the matching fade-out drops, so LOD0 and LOD1 over the same band cover every pixel once (no see-through, no pop).
	bool in_fade_in = fade_in_end > fade_in_start && inst_dist.x < fade_in_end;
	bool in_fade_out = fade_out_end > fade_out_start && inst_dist.y > fade_out_start;
	if (in_fade_in || in_fade_out) {
		float noise = ign(FRAGCOORD.xy);
		if (in_fade_in && noise < 1.0 - smoothstep(fade_in_start, fade_in_end, inst_dist.x)) {
			discard;
		}
		if (in_fade_out && noise >= 1.0 - smoothstep(fade_out_start, fade_out_end, inst_dist.y)) {
			discard;
		}
	}

	vec2 t_uv = UV * uv_scale;
	vec4 diff = texture(tex_diff, t_uv);
	if (alpha_scissor > 0.001) {
		float alpha_cov = diff.a * (1.0 + clamp(cam_dist / 55.0, 0.0, 0.65));
		if (alpha_cov < alpha_scissor) {
			discard;
		}
	}

	vec3 arm = texture(tex_arm, t_uv).rgb;
	vec3 nor = texture(tex_nor, t_uv).rgb;

	vec3 base_col = diff.rgb * albedo_tint.rgb * COLOR.rgb;
	base_col *= mix(1.0, 0.78, wetness);

	float ao = mix(0.76, 1.0, arm.r);
	float rough = clamp(arm.g * roughness_scale, 0.22, 0.98);
	rough = mix(rough, max(rough * 0.48, 0.16), wetness * wet_gloss);

	ALBEDO = base_col * ao;
	ROUGHNESS = rough;
	METALLIC = arm.b * 0.1;
	SPECULAR = mix(0.35, 0.65, wetness * wet_gloss);
	if (cam_dist < 140.0) {
		NORMAL_MAP = nor;
		NORMAL_MAP_DEPTH = normal_strength * (1.0 - smoothstep(60.0, 140.0, cam_dist));
	}
	if (backlight_strength > 0.001) {
		BACKLIGHT = base_col * backlight_strength * (1.0 - 0.75 * night_factor);
	}
}
