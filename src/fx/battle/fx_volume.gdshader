// A fireball that turns into smoke: an expanding, turbulent shell, ray marched through the noise of
// assets/battle/fx/noise3d.bin. The node's scale is the current radius, so the billows grow with the gas. Written for
// premultiplied alpha: fire adds, smoke hides. Deterministic: everything comes from the uniforms.
shader_type spatial;
render_mode unshaded, blend_premul_alpha, cull_front, depth_test_disabled, depth_draw_never, fog_disabled, shadows_disabled;

#include "fx_common.gdshaderinc"

uniform sampler3D noise_tex : filter_linear, repeat_enable;
uniform sampler2D depth_tex : hint_depth_texture, filter_nearest;

uniform vec3 seed_off;
uniform float heat = 1.0;       // temperature of the gas, 1.4 at birth, 0 cold
uniform float density = 1.0;    // overall thickness
uniform float erode = 0.0;      // 0 solid, 1 torn to wisps
uniform float hollow = 0.0;     // 0 a ball, 0.7 a thin shell
uniform float flow = 0.0;       // the billows roll outward
uniform float soot = 0.0;       // the tops of the billows turn black while their seams still burn
uniform float detail = 1.0;     // 0 far away (no fine noise)
uniform float billow = 1.0;     // frequency of the billows
uniform int steps = 64;
uniform float jitter = 0.0;     // changes every frame, the sub frames average it away
uniform float soft_m = 1.0;     // metres over which the gas fades out in front of a hull
uniform vec3 sun_dir_world = vec3(0.4, 0.7, 0.5);
uniform vec3 sun_colour = vec3(2.4, 2.25, 2.1);
uniform vec3 ambient_colour = vec3(0.07, 0.09, 0.14);
uniform vec3 smoke_colour = vec3(0.0165, 0.018, 0.022);
uniform vec3 fire_tint = vec3(1.0);

varying flat vec3 v_cam;
varying vec3 v_pos;
varying flat vec3 v_sun;
varying flat float v_scale;

void vertex() {
	mat4 inv = inverse(MODEL_MATRIX);
	v_cam = (inv * vec4(CAMERA_POSITION_WORLD, 1.0)).xyz;
	v_pos = VERTEX;
	v_sun = normalize((inv * vec4(sun_dir_world, 0.0)).xyz);
	v_scale = length(MODEL_MATRIX[0].xyz);
}

const float BOUND = 1.45;

// Density at p (the fireball's surface is near radius 1). `crack` comes back as how deep p sits between two billows.
float sample_gas(vec3 p, bool fine, out float crack, out float depth_in) {
	float r = length(p);
	vec3 dir = p / max(r, 1e-4);
	// Lumps: a few big arms and pits, so the outline is torn and never a circle.
	vec4 low = textureLod(noise_tex, dir * 0.37 + seed_off, 0.0);
	vec4 low2 = textureLod(noise_tex, dir * 0.93 + seed_off.yzx, 0.0);
	float surf = 1.0 + (low.b - 0.5) * 1.15 + (low.g - 0.5) * 0.35 + (low2.r - 0.5) * 0.45;
	if (r > surf * 1.3) {
		crack = 0.0;
		depth_in = 0.0;
		return 0.0;
	}
	vec3 q = p * (0.52 * billow) - dir * flow * 0.2 + seed_off.zxy;
	vec4 w = textureLod(noise_tex, q * 0.71 + vec3(0.31, 0.07, 0.59), 0.0);
	q += (vec3(w.b, w.r, w.g) - 0.5) * 0.26;
	vec4 n1 = textureLod(noise_tex, q, 0.0);
	vec4 n2 = textureLod(noise_tex, q * 2.57 + vec3(0.17, 0.43, 0.71), 0.0);
	float bumps = n1.r * 0.6 + n2.r * 0.4;
	float n3 = 0.5;
	if (fine) {
		vec4 f = textureLod(noise_tex, q * 6.3 + (vec3(w.g, w.b, w.r) - 0.5) * 0.5, 0.0);
		n3 = f.r * 0.65 + f.a * 0.35;
		bumps += (n3 - 0.5) * 0.24 * detail * (1.0 - 0.75 * erode);
	}
	float edge = surf * (0.44 + 0.78 * bumps);
	float d = clamp((edge - r) / 0.09, 0.0, 1.0);
	depth_in = clamp((edge - r) / max(edge * 0.5, 1e-3), 0.0, 1.0);
	// Big patches burn longer than others: the fire comes in tongues, not in an even speckle.
	crack = clamp(1.0 - smoothstep(0.26, 0.74, n2.r * 0.5 + n1.g * 0.22 + n3 * 0.28) + (n1.b - 0.5) * 0.9, 0.0, 1.0);
	if (hollow > 0.0) {
		float inner = hollow * surf * (0.55 + 0.6 * n1.b);
		d *= mix(1.0, smoothstep(inner - 0.22, inner + 0.12, r), clamp(hollow * 2.0, 0.0, 1.0));
	}
	if (erode > 0.0) {
		// Old smoke tears into soft wisps: the fine noise in the cut would leave it grainy.
		float keep = n1.g * 0.62 + n2.g * 0.31 + n3 * 0.07;
		float cut = erode * 0.9;
		d *= smoothstep(cut - 0.2, cut + 0.24, keep);
	}
	return d;
}

void fragment() {
	vec3 rd = normalize(v_pos - v_cam);
	vec3 ro = v_cam;
	float b = dot(ro, rd);
	float c = dot(ro, ro) - BOUND * BOUND;
	float h = b * b - c;
	if (h <= 0.0) {
		discard;
	}
	h = sqrt(h);
	float t0 = max(-b - h, 0.0);
	float t1 = -b + h;
	float depth = textureLod(depth_tex, SCREEN_UV, 0.0).r;
	float solid = scene_distance(depth, SCREEN_UV, INV_PROJECTION_MATRIX) / v_scale;
	if (depth < 1e-7) {
		solid = 1e9;
	}
	t1 = min(t1, solid);
	if (t1 <= t0) {
		discard;
	}
	float ds = 2.0 * BOUND / float(steps);
	float soft = max(soft_m / v_scale, 1e-4);
	float n = hash12(FRAGCOORD.xy + jitter * vec2(37.0, 17.0));
	float t = t0 + ds * n;
	float trans = 1.0;
	vec3 col = vec3(0.0);
	float cos_s = dot(rd, v_sun);
	float g = 0.55;
	float phase = 0.55 + 0.45 * (1.0 - g * g) / pow(1.0 + g * g - 2.0 * g * cos_s, 1.5) * 0.55;
	bool fine = detail > 0.05;
	int count = 0;
	while (t < t1 && count < steps * 2) {
		count++;
		vec3 p = ro + rd * t;
		float crack;
		float deep;
		float d = sample_gas(p, fine, crack, deep);
		if (d <= 0.002) {
			t += ds * 1.35;
			continue;
		}
		d *= clamp((solid - t) / soft, 0.0, 1.0);
		float sigma = d * density * 17.0;
		float a = 1.0 - exp(-sigma * ds);
		// How much sun gets here: two looks towards it.
		float c2;
		float e2;
		float s1 = sample_gas(p + v_sun * 0.08, fine, c2, e2);
		float s2 = sample_gas(p + v_sun * 0.26, false, c2, e2);
		float sun_t = exp(-(s1 * 3.4 + s2 * 3.6) * density);
		float r = length(p);
		float temp = heat * (0.06 + 0.92 * crack * (0.4 + deep) + 0.62 * deep * deep);
		temp += max(heat - 0.85, 0.0) * (1.1 - r * 0.45) * 0.6;
		temp *= 1.0 - soot * clamp(1.15 - crack * 1.1 - deep * 0.75, 0.0, 1.0);
		vec3 fire = fire_colour(temp) * fire_tint;
		float inner = clamp(1.25 - r, 0.0, 1.0);
		vec3 glow_in = fire_colour(clamp(heat * 0.62, 0.0, 0.8)) * fire_tint * inner * (0.05 + 0.22 * crack) * smoothstep(0.28, 0.65, heat);
		float up = 0.5 + 0.5 * dot(p / max(r, 1e-4), v_sun);
		vec3 sun_grey = mix(sun_colour, vec3(dot(sun_colour, vec3(0.33))), 0.65);
		vec3 lit = smoke_colour * (sun_grey * sun_t * phase * (0.35 + 1.25 * up * up) * 2.4 + ambient_colour * (0.25 + 0.6 * up));
		float hot = smoothstep(0.12, 0.55, temp);
		vec3 src = mix(lit + glow_in, fire, hot);
		col += trans * a * src;
		// Thin hot gas glows without hiding anything.
		col += trans * fire_colour(temp * 0.9) * fire_tint * d * ds * 1.4;
		trans *= 1.0 - a;
		if (trans < 0.012) {
			trans = 0.0;
			break;
		}
		t += ds;
	}
	float alpha = 1.0 - trans;
	if (alpha < 0.002 && dot(col, col) < 1e-6) {
		discard;
	}
	ALBEDO = keep_hue(col);
	ALPHA = alpha;
}
