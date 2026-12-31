shader_type spatial;
// Light over blocks that just went down or got paint. Additive and fading to nothing: the block under it is the finished one
// from the first frame, so there is no jump at the end.
render_mode unshaded, blend_add, depth_draw_never, cull_back, shadows_disabled;

#include "res://src/fx/build/weld_cells.gdshaderinc"

uniform float fill_time = 0.2;
uniform float cool_time = 0.34;
uniform float pop_scale = 0.14;
uniform float gain = 1.0;
uniform vec3 grow = vec3(0.0, 1.0, 0.0);    // the front runs this way
uniform vec4 holo : source_color = vec4(0.22, 0.8, 1.0, 1.0);
uniform bool painting = false;
uniform vec4 paint : source_color = vec4(1.0);

void vertex() {
	v_obj = VERTEX;
	v_nrm = NORMAL;
	float time;
	vec4 shape;
	vec3 centre = cell_centre(INSTANCE_ID, shape, time);
	v_shape = shape;
	v_time = time;
	v_cell = centre;
	float k = INSTANCE_ID < count && v_time < fill_time + cool_time ? 1.012 : 0.0;
	if (k > 0.0 && !painting && v_time > 0.0) {
		k += pop_scale * (1.0 - smoothstep(0.0, fill_time, v_time));
	}
	// a piece swells about its middle, by what a single block does
	float s = k > 0.0 ? 1.0 + (k - 1.0) / shape.a : 0.0;
	VERTEX = centre - shape.xyz * cell + (shape.xyz + VERTEX) * cell * s;
}

vec3 heat(float h) {
	vec3 c = mix(vec3(0.16, 0.008, 0.002), vec3(0.62, 0.10, 0.006), smoothstep(0.05, 0.45, h));
	c = mix(c, vec3(1.0, 0.42, 0.06), smoothstep(0.45, 0.75, h));
	return mix(c, vec3(1.1, 0.85, 0.5), smoothstep(0.78, 1.0, h));
}

void fragment() {
	// a face between two blocks of one piece: it would draw the block's line back in while the piece swells
	if (dot(v_shape.xyz, v_nrm) < 0.5 * v_shape.a - 0.6) {
		discard;
	}
	float d = border();
	float aa = fwidth(d) + 0.001;
	float seam = 1.0 - smoothstep(0.045 - aa, 0.045 + aa, d);
	float inner = exp(-d * 9.0);
	float along = dot(v_obj + v_shape.xyz, grow) / v_shape.a + 0.5;   // 0 where the front starts, 1 where it ends
	float p = clamp(v_time / fill_time, 0.0, 1.0);
	float front = p * p * (3.0 - 2.0 * p) * 1.14 - 0.07;
	float left = 1.0 - clamp((v_time - fill_time) / cool_time, 0.0, 1.0);
	vec3 waiting = holo.rgb * (0.12 + 0.8 * seam + 0.1 * inner);
	vec3 col;
	if (painting) {
		col = paint.rgb * (seam * 0.7 + inner * 0.25 + 0.12) * step(along, front) * left;
		col += (paint.rgb + vec3(0.35)) * exp(-abs(along - front) * 14.0) * (1.0 - p * p);
		col *= step(0.0, v_time);
	} else {
		vec3 welded = heat(left) * (seam * 1.0 + inner * 0.28 + 0.05) * left;
		col = v_time < 0.0 || along > front ? waiting : welded;
		if (v_time >= 0.0) {
			col += vec3(1.3, 1.0, 0.55) * exp(-abs(along - front) * 24.0) * (1.0 - smoothstep(0.75, 1.0, p));
		}
	}
	ALBEDO = col * gain;
	ALPHA = 1.0;
}
