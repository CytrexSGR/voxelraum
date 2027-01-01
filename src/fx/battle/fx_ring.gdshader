// The thin shock ring: a hard leading edge, a faint torn wake behind it. A flat quad, UV 0..1; the node's scale is the
// final radius.
shader_type spatial;
render_mode unshaded, blend_add, cull_disabled, depth_draw_never, fog_disabled, shadows_disabled;

#include "res://src/fx/battle/fx_hue.gdshaderinc"

uniform sampler3D noise_tex : filter_linear, repeat_enable;
uniform float front = 0.5;   // 0..1 of the quad
uniform float power = 1.0;
uniform float width = 0.012;
uniform float wake = 0.28;
uniform float seed = 0.0;
uniform vec3 edge_colour = vec3(0.65, 0.8, 1.0);
uniform vec3 wake_colour = vec3(1.0, 0.45, 0.18);

void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	float r = length(p);
	if (r > 1.0) {
		discard;
	}
	vec2 dir = p / max(r, 1e-4);
	float n = textureLod(noise_tex, vec3(dir * 0.9, seed + r * 0.35), 0.0).b;
	float n2 = textureLod(noise_tex, vec3(dir * 2.6, seed * 1.7 + r * 0.8), 0.0).r;
	float f = front * (1.0 + (n - 0.5) * 0.018);
	float d = (r - f) / width;
	// Hard outside, soft inside.
	float lead = exp(-d * d * (d > 0.0 ? 4.0 : 1.1)) * (0.15 + 1.2 * n2 * n2);
	float behind = smoothstep(f - wake, f, r) * step(r, f);
	float streaks = smoothstep(0.35, 0.85, textureLod(noise_tex, vec3(dir * 6.0, r * 0.7 - front * 0.5 + seed), 0.0).r);
	vec3 col = edge_colour * (lead * 0.75 + behind * behind * behind * 0.07);
	col += wake_colour * pow(behind, 4.0) * (0.1 + 0.5 * streaks) * 0.22;
	// Seen edge on, a flat disc would be a bright needle: fade it.
	float facing = smoothstep(0.03, 0.22, abs(dot(NORMAL, VIEW)));
	ALBEDO = keep_hue(col * power * facing * smoothstep(1.0, 0.93, r));
}
