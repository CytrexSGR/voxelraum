// Shared noise and depth helpers of the battle gun shaders (`BattleGuns`).

// pow() of a negative base is undefined in GLSL (a NaN pixel that the glow blows up into a white ball): squares go
// through g_sq, everything else through g_pow. Noise can leave 0..1 by a rounding step.
#include "res://src/fx/battle/fx_hue.gdshaderinc"

float g_pow(float x, float y) {
	return pow(max(x, 0.0), y);
}

float g_sq(float x) {
	return x * x;
}

float g_hash(vec3 p) {
	p = fract(mod(p, 289.0) * 0.3183099 + vec3(0.11, 0.17, 0.23));
	p *= 17.0;
	return fract(p.x * p.y * p.z * (p.x + p.y + p.z));
}

float g_noise(vec3 x) {
	vec3 i = floor(x);
	vec3 f = fract(x);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(mix(g_hash(i), g_hash(i + vec3(1.0, 0.0, 0.0)), f.x),
			mix(g_hash(i + vec3(0.0, 1.0, 0.0)), g_hash(i + vec3(1.0, 1.0, 0.0)), f.x), f.y),
			mix(mix(g_hash(i + vec3(0.0, 0.0, 1.0)), g_hash(i + vec3(1.0, 0.0, 1.0)), f.x),
			mix(g_hash(i + vec3(0.0, 1.0, 1.0)), g_hash(i + vec3(1.0, 1.0, 1.0)), f.x), f.y), f.z);
}

float g_fbm(vec3 p) {
	return g_noise(p) * 0.57 + g_noise(p * 2.13 + vec3(7.1, 3.3, 1.7)) * 0.29 + g_noise(p * 4.41 + vec3(2.9, 8.5, 5.2)) * 0.14;
}
