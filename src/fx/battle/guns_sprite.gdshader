shader_type spatial;
render_mode blend_add, unshaded, cull_disabled, depth_draw_never, shadows_disabled, fog_disabled;
// Billboard light: flashes, flares, nozzle glows, rings.
// Instance: origin = centre, basis x = velocity, basis y = (start size share, pull to camera in sizes, turn), basis z =
// (seed, ray count, 0), custom = (start time, life, radius, kind), colour = colour with alpha = brightness.
// Kinds: 0 flash, 1 flare with rays, 2 ring, 3 steady glow, 4 steady flare.

#include "res://src/fx/battle/guns_common.gdshaderinc"

uniform float fx_time = 0.0;

varying vec2 v_uv;
varying flat vec4 v_par;   // kind, age share, seed, rays
varying flat vec4 v_col;
varying flat float v_turn;

void vertex() {
	float t0 = INSTANCE_CUSTOM.x;
	float life = INSTANCE_CUSTOM.y;
	float radius = INSTANCE_CUSTOM.z;
	float kind = INSTANCE_CUSTOM.w;
	float age = fx_time - t0;
	vec3 par = MODEL_MATRIX[1].xyz;
	POSITION = vec4(2.0, 2.0, 2.0, 1.0);
	v_uv = vec2(0.0);
	v_col = COLOR;
	v_turn = par.z;
	float k = clamp(age / life, 0.0, 1.0);
	v_par = vec4(kind, k, MODEL_MATRIX[2].x, MODEL_MATRIX[2].y);
	if (age >= 0.0 && age <= life) {
		float grow = kind > 2.5 ? 1.0 : mix(par.x, 1.0, 1.0 - g_pow(1.0 - k, 3.0));
		float r = radius * grow;
		vec3 world = MODEL_MATRIX[3].xyz + MODEL_MATRIX[0].xyz * age;
		vec3 v = (VIEW_MATRIX * vec4(world, 1.0)).xyz;
		float px = length(v) * 2.0 / (abs(PROJECTION_MATRIX[1][1]) * VIEWPORT_SIZE.y);
		r = max(r, px * 1.5);
		float pull = min(radius * par.y, max(length(v) - 1.0, 0.0) * 0.6);
		vec3 pulled = v - normalize(v) * pull;
		r *= length(pulled) / max(length(v), 0.001);
		v_uv = VERTEX.xy * (kind > 0.5 && kind != 3.0 && kind != 2.0 ? 2.2 : 1.0);
		vec3 p = pulled + vec3(v_uv * r, 0.0);
		POSITION = PROJECTION_MATRIX * vec4(p, 1.0);
	}
}

void fragment() {
	float kind = v_par.x;
	float k = v_par.y;
	float seed = v_par.z;
	vec3 col = v_col.rgb;
	vec3 hot = mix(col, vec3(1.0), 0.75);
	float r = length(v_uv);
	float env = kind > 2.5 ? 1.0 : g_pow(1.0 - k, 2.2) * smoothstep(0.0, 0.06, k + 0.02);
	vec3 c = vec3(0.0);
	float edge = smoothstep(1.0, 0.65, r);
	if (kind > 1.5 && kind < 2.5) {
		float ring_r = 0.86;
		float w = 0.025 + 0.06 * k;
		float n = g_noise(vec3(atan(v_uv.y, v_uv.x) * 9.0, seed * 31.0, k * 3.0));
		float ring = exp(-g_sq((r - ring_r) / w)) * (0.55 + 0.9 * n);
		float inner = smoothstep(0.3, ring_r, r) * step(r, ring_r) * 0.12;
		c = (hot * ring * 2.5 + col * (ring * 1.5 + inner)) * smoothstep(1.0, 0.95, r);
	} else {
		float core = exp(-r * r * 38.0);
		float mid = exp(-r * r * 9.0);
		float wide = exp(-r * 3.6) * edge;
		c = hot * core * 7.0 + col * mid * 1.6 + col * wide * 0.55;
		if (kind == 1.0 || kind == 4.0) {
			float ang = atan(v_uv.y, v_uv.x + 0.00001) + v_turn;
			float rays = max(v_par.w, 4.0);
			float spoke = g_pow(abs(cos(ang * rays * 0.5)), 90.0) * (0.4 + 0.8 * g_noise(vec3(floor(ang * rays / 6.2831 + 0.5), seed * 17.0, 0.0)));
			float rr = r / 2.2;
			c += (hot * 1.4 + col) * spoke * exp(-rr * 4.5) * smoothstep(1.0, 0.6, rr) * 1.2;
			float ana = exp(-abs(v_uv.y) * 38.0) * exp(-abs(v_uv.x) * 1.7) * smoothstep(2.2, 1.4, abs(v_uv.x));
			c += (col * 1.8 + hot * 0.5) * ana;
		}
	}
	ALBEDO = keep_hue(c * env * v_col.a);
	ALPHA = 1.0;
}
