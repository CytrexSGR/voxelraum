shader_type spatial;
render_mode blend_add, unshaded, cull_disabled, depth_draw_never, shadows_disabled, fog_disabled;

#include "res://src/fx/battle/guns_common.gdshaderinc"
// Pieces of light ribbons: engine trails that fade with age, and lightning arcs.
// Instance: origin = first end, basis x = second end - first, basis y = (time of first, time of second, brightness),
// basis z = (width at first, width at second, brightness at second), custom = (life, core share, 0, 0), colour = colour.

uniform float fx_time = 0.0;
uniform float min_px = 0.8;

varying vec2 v_uv;          // x: age share (0 new), y: across -1..1
varying flat vec4 v_col;
varying flat float v_core;

void vertex() {
	vec3 a = MODEL_MATRIX[3].xyz;
	vec3 axis = MODEL_MATRIX[0].xyz;
	vec3 times = MODEL_MATRIX[1].xyz;
	vec3 widths = MODEL_MATRIX[2].xyz;
	float life = INSTANCE_CUSTOM.x;
	bool first = VERTEX.x < 0.0;
	vec3 p = first ? a : a + axis;
	float age = fx_time - (first ? times.x : times.y);
	float k = clamp(age / life, 0.0, 1.0);
	v_col = vec4(COLOR.rgb, first ? times.z : widths.z);
	v_core = INSTANCE_CUSTOM.y;
	v_uv = vec2(k, VERTEX.y);
	vec3 to_cam = CAMERA_POSITION_WORLD - p;
	vec3 side = cross(normalize(axis + vec3(0.00001)), normalize(to_cam));
	float sl = length(side);
	side = sl > 0.001 ? side / sl : vec3(0.0, 1.0, 0.0);
	float px = length(to_cam) * 2.0 / (abs(PROJECTION_MATRIX[1][1]) * VIEWPORT_SIZE.y);
	float w = (first ? widths.x : widths.y) * (1.0 - 0.6 * k);
	float half_w = max(w * 0.5, px * min_px);
	v_col.a *= sqrt(clamp(w * 0.5 / half_w, 0.05, 1.0)) * step(0.0, age);
	POSITION = PROJECTION_MATRIX * (VIEW_MATRIX * vec4(p + side * VERTEX.y * half_w * 3.0, 1.0));
	if (k >= 1.0) {
		POSITION = vec4(2.0, 2.0, 2.0, 1.0);
	}
}

void fragment() {
	float d = abs(v_uv.y) * 3.0;
	float core = exp(-d * d * 3.0) * v_core;
	float sheath = exp(-d * d * 0.9);
	float halo = exp(-d * 1.3) * smoothstep(3.0, 1.6, d);
	float fade = g_sq(1.0 - v_uv.x);
	vec3 hot = mix(v_col.rgb, vec3(1.0), 0.7);
	ALBEDO = keep_hue((hot * core * 5.0 + v_col.rgb * (sheath * 1.4 + halo * 0.35)) * fade * v_col.a);
	ALPHA = 1.0;
}
