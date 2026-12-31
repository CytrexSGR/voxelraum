shader_type spatial;
// Blocks that just came out: each breaks up into square dust of its own colour, the pieces about to leave lit in it.
render_mode unshaded, cull_back, shadows_disabled;

#include "res://src/fx/build/weld_cells.gdshaderinc"

uniform sampler2D ids : filter_nearest;       // R = block id, one texel per cell like `cells`
uniform sampler2D paints : filter_nearest;    // R = its paint
uniform sampler2D colours : filter_nearest;   // row 0 by block id, row 1 by paint
uniform float remove_time = 0.34;

varying flat vec3 v_col;
varying flat float v_shade;

void vertex() {
	v_obj = VERTEX;
	v_nrm = NORMAL;
	float time;
	vec4 shape;
	vec3 centre = cell_centre(INSTANCE_ID, shape, time);
	v_shape = shape;
	v_time = time;
	v_cell = centre;
	int i = INSTANCE_ID < count ? INSTANCE_ID : 0;
	ivec2 at = ivec2(i % 256, i / 256);
	int paint = int(texelFetch(paints, at, 0).r * 255.0 + 0.5);
	int id = int(texelFetch(ids, at, 0).r * 255.0 + 0.5);
	v_col = texelFetch(colours, paint > 0 ? ivec2(paint, 1) : ivec2(id, 0), 0).rgb;
	v_shade = 0.2 + 0.55 * max(dot(normalize(MODEL_NORMAL_MATRIX * NORMAL), vec3(0.42, 0.78, 0.46)), 0.0);
	float p = clamp(v_time / remove_time, 0.0, 1.0);
	float k = INSTANCE_ID < count && p < 1.0 ? 1.006 - 0.3 * p * p : 0.0;
	VERTEX = centre - shape.xyz * cell + (shape.xyz + VERTEX) * cell * k;   // a piece shrinks as one
}

float hash13(vec3 p) {
	p = fract(p * 0.1031);
	p += dot(p, p.zyx + 31.32);
	return fract((p.x + p.y) * p.z);
}

void fragment() {
	float p = clamp(v_time / remove_time, 0.0, 1.0);
	float d = border();
	float aa = fwidth(d) + 0.001;
	float edge = 1.0 - smoothstep(0.05 - aa, 0.05 + aa, d);
	float n = hash13(floor((v_obj - v_nrm * 0.02) * 6.0 + 3.0) + floor(v_cell * 7.0));
	float cut = 0.14 + p * 0.91;   // crumbling from its first frame: it must never read as a solid flat cube
	if (n < cut) {
		discard;
	}
	vec3 col = v_col * v_shade * (0.6 + 0.4 * fract(n * 17.0)) * (1.0 - 0.4 * edge);
	float leaving = (1.0 - smoothstep(0.0, 0.14, n - cut)) * step(0.001, v_time);
	ALBEDO = mix(col, v_col * 1.3 + 0.04, leaving);
}
