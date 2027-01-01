// Glowing voxel debris: white hot when torn off, cooling to the paint of the hull it came from. One instance per piece:
// INSTANCE_CUSTOM = (velocity m/s, size m), instance colour = (delay s, temperature at birth, cooling s, spin rad/s). The
// instance transforms stay at identity.
shader_type spatial;
render_mode diffuse_burley, specular_schlick_ggx, cull_back, fog_disabled;

#include "fx_common.gdshaderinc"

uniform float age = 0.0;
uniform float life = 6.0;
uniform float drag = 0.12;
uniform float aligned = 0.0;  // 1: the blocks keep the grid of the hull (the rim of a wound)
uniform float glow = 1.0;
uniform vec3 paint : source_color = vec3(0.5, 0.5, 0.52);

varying flat float v_temp;
varying flat float v_shade;
varying vec3 v_local;
varying flat vec3 v_face;

mat3 turn(vec3 axis, float a) {
	float s = sin(a);
	float c = cos(a);
	float o = 1.0 - c;
	return mat3(
		vec3(o * axis.x * axis.x + c, o * axis.x * axis.y + axis.z * s, o * axis.z * axis.x - axis.y * s),
		vec3(o * axis.x * axis.y - axis.z * s, o * axis.y * axis.y + c, o * axis.y * axis.z + axis.x * s),
		vec3(o * axis.z * axis.x + axis.y * s, o * axis.y * axis.z - axis.x * s, o * axis.z * axis.z + c));
}

void vertex() {
	float t = age - COLOR.r;
	float h = hash13(vec3(float(INSTANCE_ID) * 7.13, 3.1, 1.7));
	vec3 axis = normalize(vec3(hash13(vec3(h, 1.0, 2.0)), hash13(vec3(h, 3.0, 4.0)), hash13(vec3(h, 5.0, 6.0))) - 0.5 + vec3(1e-4));
	mat3 m = aligned > 0.5 ? mat3(1.0) : turn(axis, h * 6.28 + COLOR.a * max(t, 0.0));
	float s = drag > 1e-3 ? (1.0 - exp(-drag * max(t, 0.0))) / drag : max(t, 0.0);
	// Pieces shrink away at the end instead of popping.
	float size = INSTANCE_CUSTOM.w * (t > 0.0 ? 1.0 - smoothstep(0.72, 1.0, t / life) : 0.0);
	v_local = VERTEX;
	v_face = NORMAL;
	VERTEX = m * (VERTEX * size) + INSTANCE_CUSTOM.xyz * s;
	NORMAL = m * NORMAL;
	// A few stay hot far longer than the rest.
	float keep = 0.6 + 2.2 * fract(h * 7.31) * fract(h * 7.31);
	v_temp = COLOR.g * exp(-max(t, 0.0) / max(COLOR.b * keep, 0.05));
	v_shade = 0.55 + 0.6 * h;
}

void fragment() {
	// Each face has its own heat: the broken sides glow, the old outer skin is already darker.
	float f = hash13(floor(v_face * 1.5 + 2.0) + vec3(v_shade * 31.0));
	float speck = hash13(floor(v_local * 3.0 + 7.0) + vec3(v_shade * 57.0));
	float temp = v_temp * (0.35 + 0.8 * f) * (0.6 + 0.9 * speck * speck);
	float char_f = clamp(v_temp * 1.4 + 0.25 * speck, 0.0, 0.8);
	ALBEDO = mix(paint * v_shade, vec3(0.025, 0.02, 0.018), char_f);
	ROUGHNESS = 0.6;
	METALLIC = 0.25;
	EMISSION = fire_colour(temp * glow) * 0.9 * smoothstep(0.26, 0.5, temp * glow);
}
