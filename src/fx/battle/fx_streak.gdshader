// Sparks, flying splinters and embers as light streaks. Every instance is a path: INSTANCE_CUSTOM = (starting velocity m/s,
// temperature), the instance colour = (delay s, life s, width m, start distance m). The instance transforms stay at
// identity. The mesh is a quad with UV.x 0..1 from tail to head and UV.y across.
shader_type spatial;
render_mode unshaded, blend_add, cull_disabled, depth_draw_never, fog_disabled, shadows_disabled, skip_vertex_transform;

#include "fx_common.gdshaderinc"

uniform float age = 0.0;
uniform float drag = 0.6;
uniform float streak = 0.06;   // seconds of the path the streak covers
uniform float flicker = 0.0;   // 1 = embers
uniform float power = 1.0;
uniform vec3 tint = vec3(1.0);

varying vec2 v_uv;
varying flat float v_temp;
varying flat float v_fade;

vec3 path(vec3 v, float t, float start) {
	float s = drag > 1e-3 ? (1.0 - exp(-drag * t)) / drag : t;
	return v / max(length(v), 1e-4) * start + v * s;
}

void vertex() {
	vec3 velocity = INSTANCE_CUSTOM.xyz;
	float delay = COLOR.r;
	float life = max(COLOR.g, 1e-3);
	float t = age - delay;
	float k = clamp(t / life, 0.0, 1.0);
	vec3 head = (MODEL_MATRIX * vec4(path(velocity, max(t, 0.0), COLOR.a), 1.0)).xyz;
	vec3 tail = (MODEL_MATRIX * vec4(path(velocity, max(t - streak, 0.0), COLOR.a), 1.0)).xyz;
	vec3 hv = (VIEW_MATRIX * vec4(head, 1.0)).xyz;
	vec3 tv = (VIEW_MATRIX * vec4(tail, 1.0)).xyz;
	float width = COLOR.b * (1.0 - 0.5 * k);
	// Never thinner than about a pixel and a half: far streaks dim instead of shimmering.
	float px = abs(max(-hv.z, 0.1) * 2.0 / (PROJECTION_MATRIX[1][1] * VIEWPORT_SIZE.y));
	float w = max(width, px * 1.6);
	vec3 axis = hv - tv;
	float len = length(axis);
	vec3 along = len > 1e-4 ? axis / len : vec3(1.0, 0.0, 0.0);
	vec3 side = cross(along, normalize(hv));
	side = length(side) > 1e-4 ? normalize(side) : vec3(0.0, 1.0, 0.0);
	vec3 pos = mix(tv - along * w * 0.6, hv + along * w * 0.6, UV.x) + side * (UV.y - 0.5) * w;
	if (t <= 0.0 || t >= life) {
		pos = vec3(0.0, 0.0, 10.0);
	}
	VERTEX = pos;
	v_uv = UV;
	v_temp = INSTANCE_CUSTOM.w * (1.0 - k * 0.72);
	float f = (1.0 - k * k) * min(width / w + 0.2, 1.0);
	if (flicker > 0.0) {
		float tick = floor(age * 14.0 + COLOR.b * 977.0);
		f *= mix(1.0, 0.25 + 0.75 * step(0.4, hash12(vec2(tick, COLOR.g * 31.0))), flicker);
	}
	v_fade = f;
}

void fragment() {
	float across = abs(v_uv.y - 0.5) * 2.0;
	float along = v_uv.x;
	float a = (1.0 - across * across) * smoothstep(0.0, 0.75, along) * smoothstep(1.0, 0.9, along);
	ALBEDO = keep_hue(fire_colour(v_temp * (0.6 + 0.4 * along)) * tint * power * a * v_fade);
}
