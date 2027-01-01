shader_type spatial;
render_mode blend_add, unshaded, cull_front, depth_test_disabled, depth_draw_never, shadows_disabled, fog_disabled;
// A beam as light in a volume: for each pixel the closest approach of the view ray to the segment a..b. White hot core,
// coloured sheath with filaments, wide soft glow, turbulence running from a to b. Drawn on a box around the beam;
// the scene depth cuts off what lies behind a hull, so a ship in front is veiled only by the glow before it.

#include "res://src/fx/battle/guns_common.gdshaderinc"

uniform sampler2D depth_tex : hint_depth_texture, filter_nearest;
uniform vec3 a;
uniform vec3 b;
uniform vec3 colour = vec3(0.3, 0.6, 1.0);
uniform vec3 deep = vec3(0.1, 0.2, 1.0);
uniform float core_r = 1.0;
uniform float sheath_r = 3.0;
uniform float glow_r = 8.0;
uniform float intensity = 1.0;
uniform float flow = 200.0;     // metres per second the turbulence runs
uniform float seed = 0.0;
uniform float fx_time = 0.0;
uniform float tip = 1.0;        // how much the end at b swells
uniform vec3 hot = vec3(0.86, 0.9, 1.0);
uniform float glow_gain = 0.3;
uniform float sheath_gain = 0.85;
uniform float core_base = 2.0;   // brightness of the core without its pulses
uniform float maw = 0.0;         // the Maw's beam: a thin white heart in a thick body of deep orange red

varying vec3 v_world;

void vertex() {
	v_world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec3 ro = CAMERA_POSITION_WORLD;
	vec3 rd = normalize(v_world - ro);
	vec3 u = b - a;
	float len = max(length(u), 0.001);
	u /= len;
	vec3 w0 = ro - a;
	float bd = dot(rd, u);
	float den = max(1.0 - bd * bd, 0.0004);
	float s = clamp((dot(u, w0) - bd * dot(rd, w0)) / den, 0.0, len);
	float t = max(dot(a + u * s - ro, rd), 0.0);
	vec3 q = ro + rd * t;
	s = clamp(dot(q - a, u), 0.0, len);
	vec3 off = q - (a + u * s);
	float d = length(off);
	float slant = max(sqrt(den), 0.12);

	float depth = textureLod(depth_tex, SCREEN_UV, 0.0).r;
	vec4 vp = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, depth, 1.0);
	float scene_t = length(vp.xyz / vp.w);
	float ahead = (scene_t - t) * slant;

	vec3 side = cross(u, rd);
	float across = dot(off, side / max(length(side), 0.0001));
	// turbulence: three layers running at different speeds
	float run = s - fx_time * flow;
	float n1 = g_fbm(vec3(run / (core_r * 7.0), across / (core_r * 1.6), seed));
	float n2 = g_fbm(vec3((s - fx_time * flow * 0.63) / (sheath_r * 3.0), across / (sheath_r * 0.55), seed + 11.0));
	float n3 = g_noise(vec3((s - fx_time * flow * 0.35) / (glow_r * 1.3), across / (glow_r * 0.8), seed + 23.0));
	float pulse = g_noise(vec3((s - fx_time * flow * 1.4) / (core_r * 22.0), seed + 5.0, 0.5));

	// narrow at the muzzle, a swelling at the end that hits
	float neck = 0.35 + 0.65 * smoothstep(0.0, core_r * 9.0, s);
	float swell = 1.0 + tip * 0.7 * smoothstep(len - core_r * 9.0, len, s);
	float shape = neck * swell;

	float cr = core_r * shape * (0.45 + 0.8 * n1) * (0.75 + 0.45 * pulse);
	float core = 1.0 - smoothstep(cr * 0.55, cr * 1.15, d);
	float corona = exp(-g_sq(d / (cr * 1.7)));
	float sr = sheath_r * shape;
	float sheath = exp(-g_sq(d / (sr * (0.3 + 1.45 * n2))));
	// bright strands twisting through the sheath
	float wob1 = (g_noise(vec3(run / (sheath_r * 4.0), seed + 41.0, 0.0)) - 0.5) * 2.6 * sr;
	float wob2 = (g_noise(vec3((s - fx_time * flow * 0.8) / (sheath_r * 2.6), seed + 57.0, 0.0)) - 0.5) * 2.2 * sr;
	float strand = exp(-g_sq((across - wob1) / (core_r * 0.22 * shape))) + 0.7 * exp(-g_sq((across - wob2) / (core_r * 0.16 * shape)));
	strand *= exp(-g_sq(d / (sr * 1.5)));
	float gr = glow_r * mix(neck, 1.0, 0.5) * swell;
	float glow = exp(-g_sq(d / (gr * 0.42))) * 0.75 + exp(-d / (gr * 0.2)) * 0.25;
	glow *= (0.62 + 0.76 * n3) * (1.0 - smoothstep(gr * 0.7, gr, d));

	float vis_core = smoothstep(-cr, cr * 0.3, ahead);
	float vis_sheath = smoothstep(-sr, sr, ahead);
	float vis_glow = smoothstep(-gr * 0.6, gr * 0.6, ahead);
	float look_in = min(1.0 / slant, 2.2);

	if (maw > 0.5) {
		// a narrow heart; round it a boiling body that stays red: bright cream across the whole width reads as milk
		float heart = 1.0 - smoothstep(cr * 0.12, cr * 0.36, d);
		float body = 1.0 - smoothstep(cr * 0.55, cr * 1.55, d);
		float boil = smoothstep(0.32, 0.72, n1) * 0.75 + n2 * n2 * 0.9;
		vec3 orange = vec3(1.0, 0.13, 0.006);
		vec3 blood = vec3(0.62, 0.012, 0.0);
		vec3 m = hot * heart * (2.2 + 1.6 * pulse) * vis_core;
		m += orange * exp(-g_sq(d / (cr * 0.52))) * 1.0 * vis_core * (1.0 - heart);
		m += mix(blood, orange, clamp(boil - 0.2, 0.0, 1.0)) * body * (0.1 + 1.05 * boil) * vis_core * (1.0 - heart);
		m += blood * sheath * (0.08 + 2.2 * n2 * n2 * n2) * vis_sheath * (1.0 - 0.6 * body);
		m += mix(blood, orange, 0.6) * strand * 0.8 * vis_sheath;
		m += blood * glow * glow_gain * 1.3 * vis_glow;
		ALBEDO = keep_hue(m * intensity * mix(1.0, look_in, 0.35));
		ALPHA = 1.0;
	} else {
	// the colour round the core is pushed toward its pure hue, else the tonemap washes it out to white
	vec3 pure = mix(colour, deep, 0.45);
	vec3 c = hot * core * (core_base + 3.4 * pulse * n1) * vis_core;
	c += pure * corona * 1.7 * vis_core * (1.0 - 0.7 * core);
	c += pure * sheath * (0.14 + 4.6 * n2 * n2 * n2) * sheath_gain * vis_sheath;
	c += mix(colour, hot, 0.15) * strand * 1.7 * vis_sheath;
	c += deep * glow * glow_gain * vis_glow;
	c *= mix(1.0, look_in, 0.5);
	ALBEDO = keep_hue(c * intensity);
	ALPHA = 1.0;
	}
}
