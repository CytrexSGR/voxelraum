shader_type spatial;
render_mode blend_add, unshaded, cull_disabled, depth_draw_never, shadows_disabled, fog_disabled;
// Bright streaks (tracers, sparks, shrapnel): a camera facing capsule between where the head is and where it was
// `streak_s` seconds ago, computed here from the start time, so thousands cost the processor nothing.
// Instance: origin = start, basis x = velocity, basis y = (streak seconds, drag, range), basis z = (brightness, 0, 0),
// custom = (start time, life, width, 0), colour = colour.

#include "res://src/fx/battle/guns_common.gdshaderinc"

uniform float fx_time = 0.0;
uniform float min_px = 1.1;

varying vec2 v_uv;            // x: metres from the head towards the tail, y: metres across
varying flat vec4 v_shape;    // length, half width, brightness, seed
varying flat vec3 v_col;

float dist_at(float speed, float drag, float t) {
	return drag > 0.0001 ? speed * (1.0 - exp(-drag * t)) / drag : speed * t;
}

void vertex() {
	float t0 = INSTANCE_CUSTOM.x;
	float life = INSTANCE_CUSTOM.y;
	float width = INSTANCE_CUSTOM.z;
	float age = fx_time - t0;
	vec3 from = MODEL_MATRIX[3].xyz;
	vec3 vel = MODEL_MATRIX[0].xyz;
	vec3 par = MODEL_MATRIX[1].xyz;
	float bright = MODEL_MATRIX[2].x;
	v_col = COLOR.rgb;
	v_uv = vec2(0.0);
	v_shape = vec4(1.0, 1.0, 0.0, 0.0);
	POSITION = vec4(2.0, 2.0, 2.0, 1.0);
	if (age >= 0.0 && age <= life) {
		float speed = max(length(vel), 0.001);
		vec3 dir = vel / speed;
		float d1 = min(dist_at(speed, par.y, age), par.z);
		float d0 = min(dist_at(speed, par.y, max(age - par.x, 0.0)), par.z);
		vec3 head = (VIEW_MATRIX * vec4(from + dir * d1, 1.0)).xyz;
		vec3 tail = (VIEW_MATRIX * vec4(from + dir * d0, 1.0)).xyz;
		float near_z = -0.3;
		if (head.z <= near_z || tail.z <= near_z) {
			if (head.z > near_z) {
				head = mix(tail, head, (near_z - tail.z) / (head.z - tail.z));
			} else if (tail.z > near_z) {
				tail = mix(head, tail, (near_z - head.z) / (tail.z - head.z));
			}
			vec3 mid = (head + tail) * 0.5;
			vec3 look = normalize(mid);
			vec3 axis = tail - head;
			vec3 flat_axis = axis - look * dot(axis, look);
			float len = length(flat_axis);
			vec3 ax = len > 0.0001 ? flat_axis / len : vec3(1.0, 0.0, 0.0);
			vec3 side = normalize(cross(look, ax));
			float px = length(mid) * 2.0 / (abs(PROJECTION_MATRIX[1][1]) * VIEWPORT_SIZE.y);
			float half_w = max(width * 0.5, px * min_px);
			float thin = sqrt(clamp(width * 0.5 / half_w, 0.04, 1.0));
			float reach = half_w * 4.0;
			vec3 end = VERTEX.x < 0.0 ? head : tail;
			vec3 p = end + ax * VERTEX.x * reach + side * VERTEX.y * reach;
			v_uv = vec2(VERTEX.x < 0.0 ? -reach : len + reach, VERTEX.y * reach);
			float fade = par.y > 0.0001 ? g_pow(clamp(1.0 - age / life, 0.0, 1.0), 1.4) : 1.0;
			v_shape = vec4(max(len, 0.001), half_w, bright * thin * fade, fract(t0 * 7.31));
			POSITION = PROJECTION_MATRIX * vec4(p, 1.0);
		}
	}
}

void fragment() {
	float len = v_shape.x;
	float t = clamp(v_uv.x / len, 0.0, 1.0);
	float w = v_shape.y * mix(1.0, 0.3, t);
	float dx = max(max(-v_uv.x, v_uv.x - len), 0.0);
	float d = length(vec2(dx, v_uv.y)) / w;
	float core = exp(-d * d * 2.6);
	float sheath = exp(-d * d * 0.55);
	float halo = exp(-d * 1.15) * smoothstep(4.0, 2.2, d);
	float taper = 0.06 + 0.94 * g_pow(1.0 - t, 1.5);
	float head_dot = exp(-(v_uv.x * v_uv.x * 0.35 + v_uv.y * v_uv.y) / (w * w * 1.1));
	vec3 hot = mix(v_col, vec3(1.0), 0.72);
	vec3 c = hot * core * 6.5 + v_col * sheath * 2.0 + v_col * halo * 0.35;
	c *= taper;
	c += hot * head_dot * 1.4;
	ALBEDO = keep_hue(c * v_shape.z);
	ALPHA = 1.0;
}
