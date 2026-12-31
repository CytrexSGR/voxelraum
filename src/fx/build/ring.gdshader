shader_type spatial;
// Square shock ring on the surface a new block stands on.
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, shadows_disabled;

uniform float progress = 0.0;
uniform float half_start = 0.55;
uniform float half_end = 1.6;
uniform float quad_half = 2.5;
uniform vec4 tint : source_color = vec4(1.0, 0.62, 0.25, 1.0);
uniform float energy = 0.85;

void fragment() {
	vec2 p = abs(UV - 0.5) * 2.0 * quad_half;
	float d = max(p.x, p.y);
	float e = 1.0 - pow(1.0 - progress, 3.0);
	float at = mix(half_start, half_end, e);
	float w = 0.03 + 0.10 * (1.0 - progress);
	float ring = exp(-pow((d - at) / w, 2.0));
	float wake = smoothstep(at - 0.6, at, d) * step(d, at) * 0.18;
	ALBEDO = tint.rgb * (ring + wake) * energy * (1.0 - progress) * (1.0 - progress);
	ALPHA = 1.0;
}
