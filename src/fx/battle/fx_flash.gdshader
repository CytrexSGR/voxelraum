// The white flash of a detonation: a burning core, a soft halo, a thin anamorphic line and six short spikes. A quad that
// faces the camera; it dims as much as its middle is hidden behind something.
shader_type spatial;
render_mode unshaded, blend_add, cull_disabled, depth_test_disabled, depth_draw_never, fog_disabled, shadows_disabled, skip_vertex_transform;

#include "fx_common.gdshaderinc"

uniform sampler2D depth_tex : hint_depth_texture, filter_nearest;
uniform float size = 10.0;     // m, half width of the quad
uniform float core = 1.0;      // brightness of the core
uniform float halo = 1.0;
uniform float line = 1.0;
uniform float spin = 0.0;
uniform float reach = 5.0;     // m, what is nearer to the camera than the centre by this much hides it
uniform sampler3D noise_tex : filter_linear, repeat_enable;
uniform float seed = 0.0;      // 0..1: the shape of this flash
uniform float squash = 1.0;    // the core is this much wider than high (before `spin`)
uniform float spike_n = 3.0;
uniform float spike_k = 0.0;   // strength of the straight spikes; most flashes have none
uniform vec3 colour = vec3(1.0, 0.72, 0.42);

varying vec2 v_p;
varying flat vec2 v_centre;
varying flat float v_dist;

void vertex() {
	vec3 centre = (VIEW_MATRIX * vec4(MODEL_MATRIX[3].xyz, 1.0)).xyz;
	v_dist = length(centre);
	vec4 clip = PROJECTION_MATRIX * vec4(centre, 1.0);
	v_centre = clip.xy / clip.w * 0.5 + 0.5;
	v_p = UV * 2.0 - 1.0;
	VERTEX = centre + vec3(v_p * size, 0.0);
}

void fragment() {
	float seen = 0.0;
	float spread = reach / max(v_dist, 1.0) * PROJECTION_MATRIX[1][1] * 0.2;
	for (int i = 0; i < 9; i++) {
		vec2 o = vec2(float(i % 3 - 1), float(i / 3 - 1)) * spread * vec2(VIEWPORT_SIZE.y / VIEWPORT_SIZE.x, 1.0);
		vec2 uv = clamp(v_centre + o, vec2(0.001), vec2(0.999));
		float depth = textureLod(depth_tex, uv, 0.0).r;
		float d = depth < 1e-7 ? 1e9 : scene_distance(depth, uv, INV_PROJECTION_MATRIX);
		seen += step(v_dist - reach, d);
	}
	seen /= 9.0;
	float r = length(v_p);
	float edge = smoothstep(1.0, 0.55, r);
	float cs = cos(spin);
	float sn = sin(spin);
	vec2 q = vec2(cs * v_p.x - sn * v_p.y, sn * v_p.x + cs * v_p.y);
	float ang = atan(q.y, q.x);
	// A broken outline: the rays and the core come out of noise around the circle.
	float lobe = textureLod(noise_tex, vec3(cos(ang), sin(ang), seed * 7.0) * 0.32, 0.0).r;
	float fine = textureLod(noise_tex, vec3(cos(ang), sin(ang), seed * 3.0 + 0.5) * 1.3, 0.0).r;
	float er = length(vec2(q.x, q.y * squash)) * (1.45 - lobe * 0.9);
	float c = exp(-er * er * 260.0);
	vec3 col = vec3(1.0, 0.97, 0.92) * c * 12.0 * core;
	col += colour * halo * (0.55 * exp(-er * er * 38.0) * 2.4 + 0.14 / (1.0 + r * r * 90.0));
	float rays = smoothstep(0.55, 0.85, fine) * smoothstep(0.4, 0.7, lobe);
	col += colour * rays * exp(-r * 8.5) * 2.4 * core;
	float streak = exp(-abs(v_p.y) * 150.0) * exp(-abs(v_p.x) * 3.4) + 0.35 * exp(-abs(v_p.y) * 42.0) * exp(-abs(v_p.x) * 6.0);
	col += mix(colour, vec3(0.55, 0.7, 1.0), 0.45) * streak * 2.2 * line;
	float spikes = pow(abs(cos(ang * spike_n)), 160.0) * exp(-r * 9.0);
	col += colour * spikes * 0.9 * core * spike_k;
	ALBEDO = col * edge * mix(0.12, 1.0, seen);
}
