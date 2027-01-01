// Soft smoke puffs: trails behind burning debris and out of wounds. Each instance is born at a place and a moment:
// instance transform origin = where, INSTANCE_CUSTOM = (velocity m/s, birth time s), instance colour =
// (start size m, end size m, life s, temperature at birth). A quad with UV 0..1, lit like a ball of smoke by the sun.
shader_type spatial;
render_mode unshaded, blend_premul_alpha, cull_disabled, depth_draw_never, depth_test_disabled, fog_disabled, shadows_disabled, skip_vertex_transform;

#include "fx_common.gdshaderinc"

uniform sampler3D noise_tex : filter_linear, repeat_enable;
uniform sampler2D depth_tex : hint_depth_texture, filter_nearest;
uniform float now = 0.0;
uniform float drag = 0.35;
uniform float opacity = 0.75;
uniform float cooling = 3.2;   // 1/s, how fast the fire in a puff goes out
uniform vec3 sun_dir_world = vec3(0.4, 0.7, 0.5);
uniform vec3 sun_colour = vec3(2.4, 2.25, 2.1);
uniform vec3 ambient_colour = vec3(0.07, 0.09, 0.14);
uniform vec3 smoke_colour = vec3(0.018, 0.02, 0.0245);

varying vec2 v_p;
varying flat float v_k;
varying flat float v_temp;
varying flat float v_seed;
varying flat float v_size;
varying flat vec3 v_sun;
varying vec3 v_view;

void vertex() {
	float t = now - INSTANCE_CUSTOM.w;
	float life = max(COLOR.b, 1e-3);
	float k = clamp(t / life, 0.0, 1.0);
	float s = drag > 1e-3 ? (1.0 - exp(-drag * max(t, 0.0))) / drag : max(t, 0.0);
	vec3 world = MODEL_MATRIX[3].xyz + INSTANCE_CUSTOM.xyz * s;
	vec3 centre = (VIEW_MATRIX * vec4(world, 1.0)).xyz;
	float size = mix(COLOR.r, COLOR.g, 1.0 - (1.0 - k) * (1.0 - k));
	v_seed = fract(INSTANCE_CUSTOM.w * 7.31 + float(INSTANCE_ID) * 0.137);
	float a = v_seed * 6.28 + t * (v_seed - 0.5) * 0.5;
	mat2 rot = mat2(vec2(cos(a), sin(a)), vec2(-sin(a), cos(a)));
	vec2 p = UV * 2.0 - 1.0;
	VERTEX = centre + vec3(p * size, 0.0);
	if (t <= 0.0 || t >= life) {
		VERTEX = vec3(0.0, 0.0, 10.0);
	}
	v_p = rot * p;
	v_k = k;
	v_temp = COLOR.a * exp(-max(t, 0.0) * cooling);
	v_size = size;
	vec3 sv = normalize((VIEW_MATRIX * vec4(sun_dir_world, 0.0)).xyz);
	// The sun in the turned frame of the puff.
	v_sun = vec3(rot * sv.xy, sv.z);
	v_view = VERTEX;
}

void fragment() {
	float r = length(v_p);
	if (r > 1.0) {
		discard;
	}
	vec4 n = textureLod(noise_tex, vec3(v_p * 0.27, v_seed + v_k * 0.12), 0.0);
	vec4 f = textureLod(noise_tex, vec3(v_p * 0.85 + 0.37, v_seed * 3.0 - v_k * 0.2), 0.0);
	float shape = (1.0 - r) * 1.55 + (n.r - 0.55) * 1.25 + (f.r - 0.5) * 0.45 * (1.0 - 0.7 * v_k);
	shape -= v_k * 0.35;
	float a = smoothstep(0.0, 0.7, shape) * smoothstep(1.0, 0.82, r);
	float depth = textureLod(depth_tex, SCREEN_UV, 0.0).r;
	float solid = depth < 1e-7 ? 1e9 : scene_distance(depth, SCREEN_UV, INV_PROJECTION_MATRIX);
	a *= clamp((solid - length(v_view)) / max(v_size * 0.6, 0.05) + 0.3, 0.0, 1.0);
	a *= opacity * (1.0 - v_k) * smoothstep(0.0, 0.06, v_k + 0.02);
	// The puff's own shape as a normal, bumped by the noise.
	vec3 nrm = normalize(vec3(v_p + (vec2(n.g, f.g) - 0.5) * 1.1, sqrt(max(1.0 - r * r, 0.0)) + 0.15));
	float diff = clamp(dot(nrm, v_sun) * 0.6 + 0.4, 0.0, 1.0);
	vec3 sun_grey = mix(sun_colour, vec3(dot(sun_colour, vec3(0.33))), 0.65);
	vec3 col = smoke_colour * (sun_grey * diff * diff * 1.1 + ambient_colour);
	float temp = v_temp * (0.35 + 1.3 * (1.0 - f.r)) * (1.0 - r * 0.6);
	col = mix(col, fire_colour(temp), smoothstep(0.1, 0.5, temp));
	vec3 glow = fire_colour(temp * 0.75) * 0.25 * (1.0 - r);
	ALBEDO = col * a + glow * a;
	ALPHA = a;
}
