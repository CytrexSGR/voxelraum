// Fire venting out of a breach: a torn flame tongue along +Y that ends in soot. The node's scale is (width, length,
// width); the mesh is a box x,z -0.5..0.5, y 0..1. Loops for ever, driven by `time`.
shader_type spatial;
render_mode unshaded, blend_premul_alpha, cull_front, depth_test_disabled, depth_draw_never, fog_disabled, shadows_disabled;

#include "fx_common.gdshaderinc"

uniform sampler3D noise_tex : filter_linear, repeat_enable;
uniform sampler2D depth_tex : hint_depth_texture, filter_nearest;
uniform float time = 0.0;
uniform float seed = 0.0;
uniform float power = 1.0;
uniform float jitter = 0.0;
uniform int steps = 40;

varying flat vec3 v_cam;
varying vec3 v_pos;
varying flat vec3 v_scale;

void vertex() {
	mat4 inv = inverse(MODEL_MATRIX);
	v_cam = (inv * vec4(CAMERA_POSITION_WORLD, 1.0)).xyz;
	v_pos = VERTEX;
	v_scale = vec3(length(MODEL_MATRIX[0].xyz), length(MODEL_MATRIX[1].xyz), length(MODEL_MATRIX[2].xyz));
}

void fragment() {
	vec3 rd = normalize(v_pos - v_cam);
	vec3 inv = 1.0 / (rd + vec3(1e-6));
	vec3 a0 = (vec3(-0.5, 0.0, -0.5) - v_cam) * inv;
	vec3 a1 = (vec3(0.5, 1.0, 0.5) - v_cam) * inv;
	vec3 mn = min(a0, a1);
	vec3 mx = max(a0, a1);
	float t0 = max(max(max(mn.x, mn.y), mn.z), 0.0);
	float t1 = min(min(mx.x, mx.y), mx.z);
	float depth = textureLod(depth_tex, SCREEN_UV, 0.0).r;
	// Metres per unit of the ray's parameter in the node's own space.
	float metre = length(rd * v_scale);
	float solid = depth < 1e-7 ? 1e9 : scene_distance(depth, SCREEN_UV, INV_PROJECTION_MATRIX) / metre;
	t1 = min(t1, solid);
	if (t1 <= t0) {
		discard;
	}
	float ds = (t1 - t0) / float(steps);
	float t = t0 + ds * hash12(FRAGCOORD.xy + jitter * vec2(37.0, 17.0));
	float trans = 1.0;
	vec3 col = vec3(0.0);
	for (int i = 0; i < steps; i++) {
		if (t >= t1) {
			break;
		}
		vec3 p = v_cam + rd * t;
		float y = p.y;
		vec3 q = vec3(p.x * 0.55, y * 0.75 - time * 0.55, p.z * 0.55) + seed;
		vec4 w = textureLod(noise_tex, q * 0.9, 0.0);
		q += (w.brg - 0.5) * 0.22;
		vec4 n = textureLod(noise_tex, q, 0.0);
		vec4 f = textureLod(noise_tex, q * 3.1 - vec3(0.0, time * 0.9, 0.0), 0.0);
		float radius = 0.11 + 0.36 * pow(max(y, 0.0), 0.7);
		float rad = length(p.xz + (w.rg - 0.5) * 0.35 * y) / radius;
		float d = 1.0 - rad + (n.r - 0.55) * 1.6 + (f.r - 0.5) * 0.7;
		d = clamp(d * 1.8, 0.0, 1.0) * smoothstep(1.0, 0.55, y) * smoothstep(0.0, 0.03, y);
		if (d > 0.01) {
			float sigma = d * (5.0 + 9.0 * y);
			float a = 1.0 - exp(-sigma * ds);
			float temp = (1.25 - y * 1.75) * (0.55 + 0.9 * (1.0 - n.g)) * (1.15 - 0.5 * min(rad, 1.0)) * power;
			temp += (f.a - 0.6) * 0.5;
			vec3 fire = fire_colour(clamp(temp, 0.0, 1.4));
			vec3 soot = vec3(0.035, 0.028, 0.025) * (0.5 + n.r);
			float hot = smoothstep(0.1, 0.45, temp);
			col += trans * a * mix(soot, fire, hot);
			col += trans * fire * d * ds * 1.6;
			trans *= 1.0 - a;
			if (trans < 0.02) {
				break;
			}
		}
		t += ds;
	}
	ALBEDO = keep_hue(col);
	ALPHA = 1.0 - trans;
}
