shader_type spatial;
// Faint grid on the plane the tool works on, fading around the cursor, with the two axis guides of the
// hovered cell running further out.
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, shadows_disabled;

uniform vec4 tint : source_color = vec4(0.18, 0.62, 1.0, 1.0);
uniform float energy = 0.55;
uniform float size_m = 22.0;
uniform float cell = 1.0;
uniform float radius = 4.6;
uniform float amount = 0.0;
uniform float now = 0.0;

float line_at(float dist, float w) {
	float aa = fwidth(dist) * 1.3 + 0.0001;
	return 1.0 - smoothstep(w, w + aa, dist);
}

void fragment() {
	vec2 p = (UV - 0.5) * size_m / cell;           // cells, the hovered cell is centred on 0
	vec2 b = abs(fract(p) - 0.5);                  // distance to the next cell boundary
	float grid = max(line_at(b.x, 0.012), line_at(b.y, 0.012));
	float dots = line_at(length(b), 0.07);
	float r = length(p);
	float fade = pow(clamp(1.0 - r / radius, 0.0, 1.0), 2.2);
	float gx = line_at(abs(abs(p.x) - 0.5), 0.02) * step(abs(p.y), 9.0);
	float gy = line_at(abs(abs(p.y) - 0.5), 0.02) * step(abs(p.x), 9.0);
	float guide = max(gx * exp(-abs(p.y) * 0.28), gy * exp(-abs(p.x) * 0.28)) * step(0.5, max(abs(p.x), abs(p.y)));
	// a slow ring of light running outward keeps the plane alive
	float ring = exp(-pow((r - mod(now * 3.0, 11.0)) * 1.6, 2.0));
	float v = (grid * (0.55 + ring * 0.9) + dots * 1.6) * fade + guide * 0.35 * clamp(1.0 - r / (radius * 1.5), 0.0, 1.0);
	ALBEDO = tint.rgb * v * energy * amount;
	ALPHA = 1.0;
}
