shader_type spatial;
render_mode blend_add, unshaded, cull_front, depth_test_disabled, depth_draw_never, shadows_disabled, fog_disabled;
// The ball of plasma gathering in the throat, marched through a box of half width 1.8 (the ball has radius 1).

#include "res://src/fx/battle/guns_common.gdshaderinc"

uniform sampler2D depth_tex : hint_depth_texture, filter_nearest;
uniform float fx_time = 0.0;
uniform float progress = 0.0;
uniform float strength = 1.0;
uniform vec3 colour = vec3(1.0, 0.35, 0.08);

varying vec3 v_local;
varying flat vec3 v_cam;
varying flat float v_scale;

void vertex() {
	v_local = VERTEX;
	v_cam = (inverse(MODEL_MATRIX) * vec4(CAMERA_POSITION_WORLD, 1.0)).xyz;
	v_scale = length(MODEL_MATRIX[0].xyz);
}

void fragment() {
	vec3 ro = v_cam;
	vec3 rd = v_local - ro;
	float frag_m = length(rd) * v_scale;
	rd = normalize(rd);
	// against a sphere of radius 1.8
	float b = dot(ro, rd);
	float c = dot(ro, ro) - 3.24;
	float disc = b * b - c;
	if (disc <= 0.0) {
		discard;
	}
	float sq = sqrt(disc);
	float enter = max(-b - sq, 0.0);
	float leave = -b + sq;
	float depth = textureLod(depth_tex, SCREEN_UV, 0.0).r;
	vec4 vp = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, depth, 1.0);
	// the teeth and jaws in front hide it; a little of the glow still bleeds over them
	float scene = abs(vp.w) > 1e-9 ? length(vp.xyz / vp.w) / v_scale : 1.0e6;
	float open_share = clamp((scene - max(-b, 0.0)) / 1.2 + 0.55, 0.12, 1.0);
	leave = min(leave, max(scene, -b - 0.2));
	if (leave <= enter) {
		discard;
	}
	const int STEPS = 36;
	float dt = (leave - enter) / float(STEPS);
	float jitter = fract(52.9829189 * fract(dot(FRAGCOORD.xy, vec2(0.06711056, 0.00583715))));
	vec3 acc = vec3(0.0);
	vec3 white = vec3(1.0, 0.7, 0.3);
	vec3 deep = colour * vec3(0.9, 0.5, 0.3);
	for (int i = 0; i < STEPS; i++) {
		vec3 p = ro + rd * (enter + dt * (float(i) + jitter));
		float r = length(p);
		float a = fx_time * (1.1 + progress);
		vec3 q = vec3(p.x * cos(a + r * 2.0) - p.y * sin(a + r * 2.0), p.x * sin(a + r * 2.0) + p.y * cos(a + r * 2.0), p.z);
		float n = g_fbm(q * 3.1 + vec3(0.0, 0.0, fx_time * 1.9));
		float ridge = 1.0 - abs(g_noise(q * 4.7 - vec3(fx_time * 2.6, 0.0, 0.0)) * 2.0 - 1.0);
		float rr = r + (n - 0.5) * 0.75;
		float core = exp(-rr * rr * 34.0);
		float shell = exp(-g_sq((rr - 0.8) / 0.09)) * n * n * 3.0;
		// dark lanes between the cells of the surface, so it reads as a ball that turns
		float body = exp(-rr * rr * 2.6) * smoothstep(0.46, 0.7, n);
		float fil = g_pow(ridge, 9.0) * smoothstep(1.25, 0.35, rr);
		float halo = exp(-r * 3.4) * smoothstep(1.8, 1.1, r);
		acc += (white * core * 4.2 + colour * (body * 0.9 + shell * 2.6 + fil * 2.2) + deep * halo * 0.16) * dt;
	}
	ALBEDO = keep_hue(acc * strength * open_share * (0.45 + 0.55 * progress));
	ALPHA = 1.0;
}
