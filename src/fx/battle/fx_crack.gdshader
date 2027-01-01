// Laid over a dying hull (material_overlay) and its pieces: the seams between the pieces it breaks into scorch and glow,
// spreading along the spine. Everything is measured in the hull's own space, so the pieces keep their glowing edges when they drift.
shader_type spatial;
render_mode unshaded, blend_premul_alpha, depth_draw_never, fog_disabled, shadows_disabled;

#include "fx_common.gdshaderinc"

uniform sampler3D noise_tex : filter_linear, repeat_enable;
uniform mat4 to_hull;              // mesh space to hull space
uniform vec3 seeds[24];
uniform int seed_count = 8;
uniform vec3 spine_axis = vec3(0.0, 0.0, 1.0);
uniform float spine_from = -1.0;
uniform float spine_to = 1.0;
uniform float reach = 0.0;         // 0..1 along the spine, what lies behind it cracks
uniform float width = 1.0;         // m
uniform float heat = 0.8;
uniform float scorch = 0.0;        // soot over the whole hull, for the pieces
uniform float seam = 1.0;          // how brightly the seams glow (the pieces have real broken edges)
uniform float time = 0.0;
uniform float noise_scale = 0.05;  // 1/m

varying vec3 v_hull;

void vertex() {
	v_hull = (to_hull * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec3 wob = textureLod(noise_tex, v_hull * noise_scale * 0.6, 0.0).brg - 0.5;
	vec3 p = v_hull + wob * width * 14.0;
	float d1 = 1e12;
	float d2 = 1e12;
	for (int i = 0; i < seed_count; i++) {
		vec3 q = p - seeds[i];
		float d = dot(q, q);
		if (d < d1) {
			d2 = d1;
			d1 = d;
		} else if (d < d2) {
			d2 = d;
		}
	}
	float edge = sqrt(d2) - sqrt(d1);
	float along = (dot(v_hull, spine_axis) - spine_from) / max(spine_to - spine_from, 1e-3);
	float n = textureLod(noise_tex, v_hull * noise_scale + vec3(0.0, time * 0.11, 0.0), 0.0).r;
	float open_f = smoothstep(0.0, 0.14, reach * 1.16 - along + (n - 0.5) * 0.22);
	float line = exp(-edge / (width * (0.35 + 1.3 * n)));
	float blotch = smoothstep(0.70, 0.92, textureLod(noise_tex, v_hull * noise_scale * 2.3 + vec3(time * 0.07), 0.0).g);
	// The seam glows in stretches: a line that runs on unbroken looks painted.
	float broken = smoothstep(0.32, 0.62, textureLod(noise_tex, v_hull * noise_scale * 3.7 + 0.17, 0.0).a);
	float temp = heat * (line * 1.25 * broken * seam + blotch * 0.55 * open_f * seam) * (0.65 + 0.7 * n);
	// Scorched around the seams: the glow needs something dark to stand against on a sunlit hull.
	float soot = max(exp(-edge / (width * 5.0)) * 0.9, blotch * 0.7) * open_f;
	float grime = smoothstep(0.4, 0.75, textureLod(noise_tex, v_hull * noise_scale * 1.3 + 0.31, 0.0).b);
	soot = max(soot, scorch * (0.55 + 0.45 * grime));
	ALBEDO = keep_hue(fire_colour(temp) * open_f * smoothstep(0.25, 0.5, temp));
	ALPHA = soot * 0.88;
}
