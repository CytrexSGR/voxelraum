shader_type spatial;
render_mode blend_premul_alpha, unshaded, cull_disabled, depth_draw_never, shadows_disabled, fog_disabled;
// Smoke puffs (missile trails, flak): billboards with a torn outline, a fake round normal for the sun and the glow of
// what made them while young. They drift, curl and thin out, all from the start time.
// Instance: origin = birth place, basis x = velocity, basis y = (drag, curl metres, curl speed), basis z = (seed,
// heat, density), custom = (start time, life, first radius, last radius), colour = glow colour of the heat, alpha = tone
// (0 black smoke, 1 light).

#include "res://src/fx/battle/guns_common.gdshaderinc"

uniform sampler2D depth_tex : hint_depth_texture, filter_nearest;
uniform float fx_time = 0.0;
uniform vec3 sun_dir = vec3(0.4, 0.6, 0.5);
uniform vec3 sun_col : source_color = vec3(1.0, 0.92, 0.82);
uniform vec3 shade_col : source_color = vec3(0.16, 0.18, 0.24);
uniform vec3 smoke_col : source_color = vec3(0.62, 0.62, 0.66);

varying vec2 v_uv;
varying flat vec4 v_par;   // age, age share, seed, heat
varying flat vec3 v_glow;
varying flat vec3 v_sun;
varying flat float v_density;
varying flat float v_tone;
varying float v_depth;

void vertex() {
	float t0 = INSTANCE_CUSTOM.x;
	float life = INSTANCE_CUSTOM.y;
	float age = fx_time - t0;
	POSITION = vec4(2.0, 2.0, 2.0, 1.0);
	v_uv = vec2(0.0);
	v_glow = COLOR.rgb;
	v_tone = COLOR.a;
	v_depth = 0.0;
	float seed = MODEL_MATRIX[2].x;
	float k = clamp(age / life, 0.0, 1.0);
	v_par = vec4(age, k, seed, MODEL_MATRIX[2].y);
	v_density = MODEL_MATRIX[2].z;
	v_sun = normalize((VIEW_MATRIX * vec4(sun_dir, 0.0)).xyz);
	if (age >= 0.0 && age <= life) {
		vec3 par = MODEL_MATRIX[1].xyz;
		float drag = max(par.x, 0.001);
		vec3 world = MODEL_MATRIX[3].xyz + MODEL_MATRIX[0].xyz * (1.0 - exp(-drag * age)) / drag;
		// a slow swirl that opens the trail up: each puff turns on its own small circle
		float a = age * par.z + seed * 40.0;
		vec3 swirl = vec3(sin(a), sin(a * 1.31 + 2.0 + seed * 9.0), cos(a * 0.83 + 4.0));
		world += swirl * par.y * (1.0 - exp(-age * 1.2));
		float r = mix(INSTANCE_CUSTOM.z, INSTANCE_CUSTOM.w, 1.0 - g_sq(1.0 - k));
		vec3 v = (VIEW_MATRIX * vec4(world, 1.0)).xyz;
		float spin = seed * 6.2831 + age * (seed - 0.5) * 1.6;
		mat2 rot = mat2(vec2(cos(spin), sin(spin)), vec2(-sin(spin), cos(spin)));
		v_uv = rot * VERTEX.xy;
		vec3 p = v + vec3(VERTEX.xy * r, 0.0);
		v_depth = -p.z;
		POSITION = PROJECTION_MATRIX * vec4(p, 1.0);
	}
}

void fragment() {
	float k = v_par.y;
	float seed = v_par.z;
	vec2 uv = v_uv;
	float n = g_fbm(vec3(uv * 2.3, seed * 50.0 + v_par.x * 0.45));
	float n2 = g_noise(vec3(uv * 5.5, seed * 80.0 + v_par.x * 0.9));
	// young smoke is one soft body, it only tears as it spreads
	float torn = smoothstep(0.02, 0.4, k);
	float r = length(uv) + (n - 0.5) * (0.35 + 0.55 * torn) + (n2 - 0.5) * 0.25 * torn;
	float shape = smoothstep(1.0, 0.05, r);
	// it disperses: holes open as it ages
	shape *= smoothstep(k * 0.75 - 0.15, k * 0.75 + 0.3, n + 0.12);
	float fade = smoothstep(0.0, 0.03, v_par.x + 0.012) * g_pow(1.0 - k, 1.3);
	float a = clamp(shape * fade * v_density, 0.0, 1.0);
	if (a < 0.003) {
		discard;
	}
	// round normal from the billboard, bent by the noise
	vec2 nc = v_uv * 0.85 + (vec2(n, n2) - 0.5) * 0.8;
	vec3 nrm = normalize(vec3(nc, sqrt(max(1.0 - dot(nc, nc), 0.05))));
	// v_uv is turned against the screen, the sun has to be turned the same way: use the unturned normal's height only
	float lit = clamp(dot(nrm.xy, v_sun.xy) * 0.6 + nrm.z * max(v_sun.z, 0.0) * 0.5 + 0.35, 0.0, 1.0);
	vec3 c = smoke_col * mix(0.12, 1.0, v_tone) * mix(shade_col, sun_col * 0.85, lit);
	float back = g_pow(clamp(-dot(VIEW, v_sun), 0.0, 1.0), 4.0);
	c += sun_col * back * (1.0 - shape) * 0.7;
	float heat = v_par.w * exp(-v_par.x * 7.0);
	vec3 glow = v_glow * heat * (0.4 + 1.6 * n) * 3.0;
	float depth = textureLod(depth_tex, SCREEN_UV, 0.0).r;
	vec4 vp = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, depth, 1.0);
	float soft = clamp((-(vp.z / vp.w) - v_depth) / 2.0, 0.0, 1.0);
	a *= soft;
	ALBEDO = c * a + glow * a;
	ALPHA = a;
}
