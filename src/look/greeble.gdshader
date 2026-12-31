shader_type spatial;
// Greebles of the "form" look. COLOR = mesh colour x instance colour (rgb factor, a = material),
// INSTANCE_CUSTOM = (tile layer, lattice u, lattice v, random).

uniform sampler2DArray albedo_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform float voxels_per_tile = 4.0;
uniform float albedo_gain = 1.0;
uniform vec3 albedo_tint = vec3(1.0);
uniform float roughness_value = 0.75;
uniform float specular_value = 0.35;
uniform vec3 cool_light : source_color = vec3(0.85, 0.93, 1.0);
uniform vec3 warm_light : source_color = vec3(1.0, 0.72, 0.38);
uniform float window_energy = 2.2;
uniform float window_lit = 0.7;
uniform float lamp_energy = 5.0;
// Filled from the hull material when look "material" dresses it.
uniform bool hull_mat = false;
uniform vec4 mat_surf[160];
uniform vec4 mat_tint[160];
uniform float albedo_ceiling = 0.40;
// Metres at which a kind with share 1 (mesh UV2.x) is gone.
uniform float reach = 650.0;

varying flat float v_vs;
varying flat vec3 v_up;
varying vec3 v_tex;
varying flat vec4 v_inst;

void vertex() {
	v_inst = INSTANCE_CUSTOM;
	v_vs = length(MODEL_MATRIX[0].xyz);
	v_up = normalize(mat3(VIEW_MATRIX) * MODEL_MATRIX[1].xyz);
	// Texture follows the face plane, the height of a greeble shifts it so side walls do not smear.
	v_tex = vec3(VERTEX.x + INSTANCE_CUSTOM.y + VERTEX.y, VERTEX.z + INSTANCE_CUSTOM.z + VERTEX.y, INSTANCE_CUSTOM.x);
	// Each instance shrinks into the face it sits on over the last fifth of its distance, so nothing pops.
	float end = reach * UV2.x;
	VERTEX *= 1.0 - smoothstep(0.8 * end, end, distance(MODEL_MATRIX[3].xyz, MAIN_CAM_INV_VIEW_MATRIX[3].xyz));
}

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}

void fragment() {
	float mode = COLOR.a;
	// From afar a greeble is a few pixels: its parts take the hull's tone and shade like the face they sit on, or they shimmer.
	float far = smoothstep(0.06, 0.11, length(fwidth(VERTEX)) / v_vs);
	vec3 tone_of_part = COLOR.rgb;
	if (mode > 0.65) {
		tone_of_part = mix(COLOR.rgb, vec3(mode > 0.9 ? 1.0 : 3.0), far * 0.8);
		NORMAL = normalize(mix(NORMAL, v_up, far * 0.7));
	}
	ROUGHNESS = roughness_value;
	SPECULAR = specular_value;
	if (mode > 0.9) {
		vec3 tc = vec3(v_tex.xy / voxels_per_tile, floor(v_tex.z + 0.5));
		vec3 alb = texture(albedo_tex, tc).rgb;
		if (hull_mat) {
			int li = int(tc.z);
			vec4 surf = mat_surf[li];
			vec3 mean = textureLod(albedo_tex, tc, 5.5).rgb;
			alb = max(mix(mean, alb, surf.w), vec3(0.0));
			alb = mix(alb, vec3(dot(alb, vec3(0.2126, 0.7152, 0.0722))), mat_tint[li].a);
			float mean_lum = dot(mean, vec3(0.2126, 0.7152, 0.0722));
			float pale = smoothstep(0.30, 0.60, mean_lum);
			alb *= mat_tint[li].rgb * min(surf.z, max(albedo_ceiling / max(mean_lum, 0.01), 0.85));
			METALLIC = surf.x * (1.0 - pale * 0.75);
			ROUGHNESS = mix(surf.y, 0.55, pale);
			SPECULAR = 0.5;
		}
		ALBEDO = alb * tone_of_part * albedo_tint * albedo_gain;
	} else if (mode > 0.65) {
		ALBEDO = vec3(0.055, 0.058, 0.065) * tone_of_part;
		METALLIC = 0.55;
		ROUGHNESS = mix(0.42, 0.75, far);
		SPECULAR = 0.5;
	} else if (mode > 0.4) {
		float pane = floor(UV.x);
		vec2 q = vec2(fract(UV.x), UV.y);
		float room = hash(vec2(v_inst.w * 91.0, pane * 3.0));
		float lit = step(hash(vec2(v_inst.w * 37.0, pane * 0.13 + 1.0)), window_lit);
		vec3 tone = mix(cool_light, warm_light, step(0.35, hash(vec2(v_inst.w * 13.0, 5.0))));
		// Soft light from the ceiling down, a dim sill and one low silhouette: a room, not a lamp panel.
		float light = mix(1.0, 0.2, smoothstep(0.05, 0.9, q.y));
		float thing = smoothstep(0.3, 0.12, abs(q.x - (0.25 + 0.5 * room))) * smoothstep(0.55 + 0.2 * room, 0.8 + 0.2 * room, q.y);
		float edge = smoothstep(0.0, 0.12, q.x) * smoothstep(1.0, 0.88, q.x);
		ALBEDO = vec3(0.015, 0.02, 0.03);
		ROUGHNESS = 0.08;
		SPECULAR = 0.8;
		EMISSION = tone * window_energy * lit * light * (1.0 - 0.45 * thing) * (0.45 + 0.75 * room) * (0.55 + 0.45 * edge);
		// A dark window still reads as glass: a faint slanted glint across the upper part.
		EMISSION += cool_light * (1.0 - lit) * 0.035 * smoothstep(0.22, 0.0, abs(q.x + q.y * 0.6 - 0.62)) * (1.0 - q.y);
	} else if (mode > 0.15) {
		float blink = v_inst.w > 0.55 ? step(fract(TIME * 0.55 + v_inst.w * 7.0), 0.16) : 1.0;
		ALBEDO = vec3(0.02);
		EMISSION = COLOR.rgb * lamp_energy * (0.04 + 0.96 * blink) * (1.0 - 0.6 * far);
	} else {
		ALBEDO = COLOR.rgb * 0.8;
		ROUGHNESS = 0.55;
	}
}
