shader_type spatial;
render_mode blend_add, unshaded, cull_disabled, depth_draw_never, shadows_disabled, fog_disabled;
// Light and motes drawn into the throat of the Maw: every instance is one streak that spirals inward again and again,
// all from its number and the time. The node stands at the throat; `axis` points out of the mouth.

#include "res://src/fx/battle/guns_common.gdshaderinc"

uniform float fx_time = 0.0;
uniform float progress = 0.0;
uniform float reach = 200.0;
uniform float mouth = 20.0;
uniform vec3 axis = vec3(0.0, 0.0, -1.0);
uniform vec3 colour = vec3(1.0, 0.35, 0.08);
uniform float strength = 1.0;

varying vec2 v_uv;
varying flat vec4 v_shape;
varying flat vec3 v_col;

float h1(float n) {
	return fract(sin(n * 91.3458 + 17.13) * 47453.5453);
}

vec3 spin(vec3 v, vec3 k, float a) {
	return v * cos(a) + cross(k, v) * sin(a) + k * dot(k, v) * (1.0 - cos(a));
}

void vertex() {
	float id = float(INSTANCE_ID);
	float speed = 0.35 + 0.45 * h1(id + 0.1) + 0.4 * progress;
	float cyc = fx_time * speed + h1(id + 0.2) * 11.0;
	float c = floor(cyc);
	float ph = fract(cyc);
	float s = id * 7.13 + mod(c, 97.0) * 1.91;
	vec3 rnd = vec3(h1(s), h1(s + 1.7), h1(s + 3.9)) * 2.0 - 1.0;
	vec3 dir = normalize(axis * 0.85 + normalize(rnd + vec3(0.001)));
	// most motes ride one of five streams wound round the axis
	if (h1(id + 0.91) < 0.62) {
		float arm = floor(h1(id + 0.53) * 5.0) * 1.2566 + fx_time * 0.6;
		vec3 e1 = normalize(cross(axis, vec3(0.0, 1.0, 0.0)));
		vec3 e2 = cross(axis, e1);
		dir = normalize(axis * 0.55 + e1 * cos(arm) + e2 * sin(arm) + rnd * 0.16);
	}
	float far = reach * (0.25 + 0.75 * h1(s + 5.1));
	float turn = 3.2 + 0.7 * h1(s + 6.3);
	float big = step(0.93, h1(id + 0.7));
	float ph0 = max(ph - mix(0.06 + 0.06 * h1(id), 0.012, big), 0.0);
	float d1 = mouth * 0.85 + far * (1.0 - g_pow(ph, 2.2));
	float d0 = mouth * 0.85 + far * (1.0 - g_pow(ph0, 2.2));
	vec3 a1 = spin(dir, axis, ph * ph * turn) * d1;
	vec3 a0 = spin(dir, axis, ph0 * ph0 * turn) * d0;
	vec3 head = (VIEW_MATRIX * MODEL_MATRIX * vec4(a1, 1.0)).xyz;
	vec3 tail = (VIEW_MATRIX * MODEL_MATRIX * vec4(a0, 1.0)).xyz;
	vec3 mid = (head + tail) * 0.5;
	vec3 look = normalize(mid);
	vec3 ax = tail - head;
	vec3 flat_ax = ax - look * dot(ax, look);
	float len = length(flat_ax);
	ax = len > 0.0001 ? flat_ax / len : vec3(1.0, 0.0, 0.0);
	vec3 side = normalize(cross(look, ax));
	float width = reach * 0.0034 * (0.4 + 1.1 * h1(id + 0.7) + big * 3.5);
	float px = length(mid) * 2.0 / (abs(PROJECTION_MATRIX[1][1]) * VIEWPORT_SIZE.y);
	// close to the lens a mote stays a thread of light, not a plank
	float half_w = clamp(width * 0.5, px * 0.8, max(px * 2.6, px * 0.8));
	float reach_q = half_w * 3.0;
	vec3 end = VERTEX.x < 0.0 ? head : tail;
	vec3 p = end + ax * VERTEX.x * reach_q + side * VERTEX.y * reach_q;
	v_uv = vec2(VERTEX.x < 0.0 ? -reach_q : len + reach_q, VERTEX.y * reach_q);
	float near_in = 1.0 - clamp((d1 - mouth) / (reach * 0.5), 0.0, 1.0);
	// they sink into the ball and are gone, so its own shape stays readable
	float bright = smoothstep(0.0, 0.3, ph) * (0.08 + 0.55 * near_in * near_in) * (1.0 - smoothstep(0.9, 1.0, ph)) * strength
			* smoothstep(mouth * 0.6, mouth * 3.5, length(mid));
	v_shape = vec4(max(len, 0.001), half_w, bright * sqrt(clamp(width * 0.5 / half_w, 0.1, 1.0)), 0.0);
	v_col = mix(colour, vec3(1.0, 0.72, 0.3), near_in * near_in * near_in);
	POSITION = PROJECTION_MATRIX * vec4(p, 1.0);
	if (h1(id + 0.33) > progress * 1.1 || head.z > -0.3 || tail.z > -0.3) {
		POSITION = vec4(2.0, 2.0, 2.0, 1.0);
	}
}

void fragment() {
	float len = v_shape.x;
	float t = clamp(v_uv.x / len, 0.0, 1.0);
	float w = v_shape.y * mix(1.0, 0.35, t);
	float dx = max(max(-v_uv.x, v_uv.x - len), 0.0);
	float d = length(vec2(dx, v_uv.y)) / w;
	float core = exp(-d * d * 2.4);
	float sheath = exp(-d * 0.9) * smoothstep(3.0, 1.2, d);
	vec3 c = mix(v_col, vec3(1.0, 0.85, 0.6), 0.4) * core * 2.4 + v_col * sheath * 0.9;
	ALBEDO = keep_hue(c * (1.0 - t * 0.9) * v_shape.z);
	ALPHA = 1.0;
}
