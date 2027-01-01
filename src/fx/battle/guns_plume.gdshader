shader_type spatial;
render_mode blend_add, unshaded, cull_front, depth_test_disabled, depth_draw_never, shadows_disabled, fog_disabled;
// Engine plume, marched through its volume: white core with shock diamonds, a turbulent coloured sheath, a long soft
// tail. One box per plume (x, y -1..1, z 0..1 from the nozzle), all plumes in one MultiMesh.
// custom = (power, seed, nozzle radius / box half width, length / box length), colour = colour.

#include "res://src/fx/battle/guns_common.gdshaderinc"

uniform sampler2D depth_tex : hint_depth_texture, filter_nearest;
uniform float fx_time = 0.0;

varying vec3 v_local;
varying flat vec3 v_cam;
varying flat vec3 v_col;
varying flat vec4 v_par;
varying flat vec2 v_size;   // box half width, box length in metres
varying flat float v_far;    // 0 near .. 1 so far that the shock diamonds would read as beads

float power_gate(float p) {
	return smoothstep(0.0, 0.12, p);
}

void vertex() {
	VERTEX.z += 0.5;   // the box mesh is centred, the plume starts at its nozzle
	v_local = VERTEX;
	mat4 inv = inverse(MODEL_MATRIX);
	v_cam = (inv * vec4(CAMERA_POSITION_WORLD, 1.0)).xyz;
	v_col = COLOR.rgb;
	v_par = INSTANCE_CUSTOM;
	v_size = vec2(length(MODEL_MATRIX[0].xyz), length(MODEL_MATRIX[2].xyz));
	float away = length(CAMERA_POSITION_WORLD - MODEL_MATRIX[3].xyz) / max(v_par.z * v_size.x, 0.01);
	v_far = smoothstep(9.0, 40.0, away);
}

void fragment() {
	float power = v_par.x;
	float seed = v_par.y;
	vec3 ro = v_cam;
	vec3 rd = v_local - ro;       // box units
	vec3 rd_m = rd * vec3(v_size.x, v_size.x, v_size.y);
	float frag_m = length(rd_m);
	rd /= frag_m;                 // box units per metre
	vec3 lo = vec3(-1.0, -1.0, 0.0);
	vec3 hi = vec3(1.0, 1.0, 1.0);
	vec3 inv_d = 1.0 / (rd + vec3(1e-9));
	vec3 t0 = (lo - ro) * inv_d;
	vec3 t1 = (hi - ro) * inv_d;
	vec3 tn = min(t0, t1);
	vec3 tf = max(t0, t1);
	float enter = max(max(max(tn.x, tn.y), tn.z), 0.0);
	float leave = min(min(tf.x, tf.y), tf.z);
	float depth = textureLod(depth_tex, SCREEN_UV, 0.0).r;
	vec4 vp = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, depth, 1.0);
	leave = min(leave, length(vp.xyz / vp.w));
	if (leave <= enter || power <= 0.005) {
		discard;
	}
	float nozzle = v_par.z * v_size.x;               // metres
	float full = v_par.w * v_size.y;
	float len = full * (0.25 + 0.75 * power);
	// narrow the march to the cylinder that holds the plume
	vec2 oxy = ro.xy * v_size.x;
	vec2 dxy = rd.xy * v_size.x;
	float qa = dot(dxy, dxy);
	float qb = dot(oxy, dxy);
	float outer = nozzle * 2.6;
	float qc = dot(oxy, oxy) - outer * outer;
	if (qa > 1e-8) {
		float disc = qb * qb - qa * qc;
		if (disc <= 0.0) {
			discard;
		}
		float sq = sqrt(disc);
		enter = max(enter, (-qb - sq) / qa);
		leave = min(leave, (-qb + sq) / qa);
		if (leave <= enter) {
			discard;
		}
	}
	const int STEPS = 40;
	float dt = (leave - enter) / float(STEPS);
	float jitter = fract(52.9829189 * fract(dot(FRAGCOORD.xy + fract(fx_time * 13.7) * 61.0, vec2(0.06711056, 0.00583715))));
	vec3 white = mix(v_col, vec3(1.0), 0.82);
	vec3 deep = v_col * v_col / max(max(v_col.r, max(v_col.g, v_col.b)), 0.001);
	// from behind the march adds up the whole length into a white ball; from the side there is little to add up
	float axial = abs(normalize(rd_m).z);
	float behind = smoothstep(0.75, 0.98, axial);
	white = mix(white, mix(v_col, vec3(1.0), 0.3), behind);
	float side = 1.0 - axial * axial;
	float core_len = nozzle * mix(7.0, 11.0, v_far) * (0.4 + 0.6 * power);
	float period = nozzle * 1.55 * (0.7 + 0.3 * power);
	float flick = 0.9 + 0.2 * g_noise(vec3(fx_time * 31.0, seed * 13.0, 0.0));
	vec3 acc = vec3(0.0);
	for (int i = 0; i < STEPS; i++) {
		float t = enter + dt * (float(i) + jitter);
		vec3 p = ro + rd * t;
		float z = p.z * v_size.y;
		float r = length(p.xy) * v_size.x;
		float zn = z / len;
		float start = smoothstep(0.0, nozzle * 0.35, z);
		float run = z / nozzle - fx_time * 34.0;
		float n = g_noise(vec3(p.xy * v_size.x / nozzle * 1.9, run * 0.55 + seed * 40.0));
		float n2 = g_noise(vec3(p.xy * v_size.x / nozzle * 0.9 + seed * 7.0, run * 0.2 + 3.0));
		// core with diamonds
		float cz = z / core_len;
		float wave = 0.5 + 0.5 * cos(6.2831 * (z / period - 0.42));
		float diamond = g_pow(wave, 3.0) * exp(-z / (core_len * 0.62));
		float core_rad = nozzle * (0.52 - 0.22 * clamp(cz, 0.0, 1.0))
				* (1.0 - 0.45 * (1.0 - wave) * (1.0 - v_far) * exp(-z / core_len));
		float core = exp(-g_sq(r / core_rad) * 2.0) * (1.0 - smoothstep(0.35, 1.0, cz));
		// lozenges: widest in their middle, pointed towards each other
		float jewel = diamond * exp(-g_sq(r / (core_rad * (0.2 + 0.75 * wave * wave))) * 2.0) * (1.0 - smoothstep(0.8, 1.5, cz));
		// sheath
		float sh_rad = nozzle * (0.82 + 0.75 * smoothstep(0.0, 1.0, zn) + (n2 - 0.5) * 0.7 * smoothstep(0.0, 0.3, zn));
		float sheath = exp(-g_pow(r / (sh_rad * 0.78), 4.0)) * g_sq(max(1.0 - zn * 1.55, 0.0)) * (0.25 + 1.5 * n * n);
		// tail
		float tl_rad = nozzle * (0.65 + 1.0 * zn);
		float tail = exp(-g_sq(r / tl_rad) * 1.6) * g_pow(max(1.0 - zn, 0.0), 2.2) * (0.35 + 1.3 * n2);
		float inside = start * (1.0 - smoothstep(outer * 0.85, outer, r));
		// streaks torn out of the flow
		float streaks = g_pow(g_noise(vec3(p.xy * v_size.x / nozzle * 4.2 + seed * 11.0, run * 0.11)), 3.0);
		vec3 e = white * (core * mix(2.1, 3.4, v_far) + jewel * mix(6.0, 0.0, v_far))
				+ (v_col * sheath * (0.6 + 4.0 * streaks) + deep * tail * (0.3 + 2.2 * streaks)) * (1.0 + side * (0.5 + v_far));
		acc += e * inside * dt;
	}
	acc *= flick * (0.3 + 0.7 * power) * power_gate(power) / nozzle;
	// seen along its axis the march adds up many nozzle widths: let it saturate instead of burning the frame white
	acc *= 1.0 - 0.6 * behind;
	float peak = max(acc.r, max(acc.g, acc.b));
	acc /= 1.0 + peak * 0.34;
	ALBEDO = keep_hue(acc);
	ALPHA = 1.0;
}
