shader_type spatial;
render_mode blend_premul_alpha, unshaded, cull_disabled, depth_draw_never, shadows_disabled, fog_disabled;
// The tear a jump comes out of: a jagged slit that faces the camera, dark inside with swirling light, a white hot rim
// and short lightning around it.

#include "res://src/fx/battle/guns_common.gdshaderinc"

uniform vec3 colour = vec3(0.4, 0.6, 1.0);
uniform vec2 size = vec2(20.0, 40.0);   // half width, half height in metres
uniform vec3 up_dir = vec3(0.0, 1.0, 0.0);
uniform float open = 0.0;
uniform float glow = 1.0;
uniform float fx_time = 0.0;
uniform float seed = 0.0;

varying vec2 v_uv;

void vertex() {
	vec3 c = (VIEW_MATRIX * vec4(MODEL_MATRIX[3].xyz, 1.0)).xyz;
	vec2 up = (VIEW_MATRIX * vec4(up_dir, 0.0)).xy;
	up = length(up) > 0.05 ? normalize(up) : vec2(0.0, 1.0);
	vec2 side = vec2(up.y, -up.x);
	v_uv = VERTEX.xy;
	vec3 p = c + vec3(side * VERTEX.x * size.x + up * VERTEX.y * size.y, 0.0);
	POSITION = PROJECTION_MATRIX * vec4(p, 1.0);
}

void fragment() {
	vec2 uv = v_uv;
	float y = uv.y;
	float taper = max(1.0 - y * y, 0.0);
	float jag = (g_fbm(vec3(y * 4.0 + seed, floor(fx_time * 18.0) * 0.21, seed)) - 0.5) * 0.45
			+ (g_noise(vec3(y * 17.0, seed * 3.0, fx_time * 6.0)) - 0.5) * 0.16;
	float x = uv.x - jag * taper;
	float half_w = open * 0.3 * g_pow(taper, 1.6) * (0.75 + 0.5 * g_noise(vec3(y * 7.0, fx_time * 4.0, seed)));
	float d = abs(x) - half_w;
	float inner = smoothstep(0.012, -0.012, d) * step(0.001, half_w);
	float reach = smoothstep(1.0, 0.55, abs(y)) * smoothstep(1.0, 0.6, abs(uv.x)) * step(0.001, open);
	// never thinner than a pixel: from far away the white core is what tells a tear in space from a red patch
	float thin = max(0.011, fwidth(uv.x) * 0.8);
	float rim = exp(-g_sq(d / thin)) * g_pow(taper, 0.7);
	float halo = (exp(-max(d, 0.0) * 14.0) * 0.45 + exp(-max(d, 0.0) * 3.6) * 0.16) * g_pow(taper, 1.4);
	float warp = g_fbm(vec3(uv * vec2(6.0, 3.0), fx_time * 1.3 + seed));
	float swirl = g_fbm(vec3(uv.x * 11.0 + warp * 4.0, uv.y * 4.0 - fx_time * 2.4 + warp * 3.0, seed + 5.0));
	float ridge = 1.0 - abs(g_noise(vec3(uv * vec2(9.0, 6.0) + warp * 3.0, fx_time * 11.0 + seed)) * 2.0 - 1.0);
	float bolt = g_pow(ridge, 22.0) * exp(-max(d, 0.0) * 4.5) * (1.0 - inner) * step(0.35, warp);
	vec3 white = mix(colour, vec3(1.0, 0.9, 0.78), 0.82);
	vec3 deep = colour * colour;
	// A hole into the dark: a white hot lip, a deep coloured breath around it, and only a few threads of light inside.
	vec3 c = white * rim * 3.4 + colour * rim * 0.6 + deep * (halo * 0.8 * (1.0 - inner * 0.93) + bolt * 2.6);
	float lip = smoothstep(-0.035, 0.0, d);  // the inside glows only at its edge
	c += (deep * (g_pow(swirl, 6.0) * 1.3 + lip * 0.25) + white * g_pow(swirl, 16.0) * 4.0) * inner * (1.0 - rim);
	float life = step(0.001, open);
	ALBEDO = keep_hue(c * glow * reach * life);
	ALPHA = clamp(inner * 0.95 * (1.0 - rim), 0.0, 1.0) * reach;
}
