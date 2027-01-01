shader_type spatial;
render_mode blend_add, unshaded, cull_disabled, depth_draw_never, shadows_disabled, fog_disabled;
// A ring of hot gas in its own plane (quad -1..1 in x, y), running outwards.

#include "res://src/fx/battle/guns_common.gdshaderinc"

uniform vec3 colour = vec3(0.4, 0.7, 1.0);
uniform float age = 0.0;      // 0..1 of its life
uniform float seed = 0.0;
uniform float strength = 1.0;

varying vec2 v_uv;

void vertex() {
	v_uv = VERTEX.xy;
}

void fragment() {
	float r = length(v_uv);
	if (r > 1.0) {
		discard;
	}
	// noise on the circle itself, so there is no seam where the angle wraps
	vec2 dir = v_uv / max(r, 0.001);
	float n = g_fbm(vec3(dir * 5.0, seed + age * 2.0));
	float n2 = g_noise(vec3(dir * 17.0, seed + 3.0 + r * 9.0 - age * 9.0));
	// a torn front of hot gas, not a drawn circle: its place, its width and its brightness wander round the ring
	float front = 0.86 + (n - 0.5) * 0.16 * (0.4 + age);
	float thick = 0.03 + 0.07 * age;
	float edge = exp(-g_sq((r - front) / (thick * (r > front ? 0.5 : 1.4))));
	float wake = exp(-max(front - r, 0.0) * 7.0) * step(r, front) * n2;
	float fade = g_pow(1.0 - age, 1.6) * smoothstep(0.0, 0.12, age);
	float broken = smoothstep(0.3, 0.75, g_noise(vec3(dir * 2.4, seed + 9.0 + age * 3.0)));
	vec3 c = colour * (edge * (0.15 + 2.4 * broken * n2) + wake * 0.5 * broken) + mix(colour, vec3(1.0, 0.7, 0.4), 0.6) * edge * broken * g_pow(n2, 4.0) * 1.6;
	ALBEDO = keep_hue(c * fade * strength * smoothstep(1.0, 0.97, r));
	ALPHA = 1.0;
}
