shader_type spatial;
// Unshaded additive light: brackets, sparks, beams, beacons. Colour = instance or vertex colour times energy.
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, shadows_disabled;

uniform vec4 tint : source_color = vec4(1.0);
uniform float energy = 1.0;

void fragment() {
	ALBEDO = tint.rgb * COLOR.rgb * energy;
	ALPHA = tint.a * COLOR.a;
}
