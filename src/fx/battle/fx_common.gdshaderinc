// Shared by the battle effect shaders: the colour of hot gas and metal, in linear light (values above 1 bloom).

#include "res://src/fx/battle/fx_hue.gdshaderinc"

vec3 fire_colour(float t) {
	// 0 cold, 0.25 dull red, 0.5 orange, 0.75 yellow, 1.0 yellow white, 1.4 white.
	// Deeper than a black body: the tone curve (AgX) washes bright orange out to pink.
	vec3 c = mix(vec3(0.0), vec3(0.2, 0.004, 0.0), smoothstep(0.06, 0.26, t));
	c = mix(c, vec3(1.1, 0.065, 0.001), smoothstep(0.26, 0.50, t));
	c = mix(c, vec3(3.4, 0.5, 0.006), smoothstep(0.50, 0.76, t));
	c = mix(c, vec3(8.0, 2.7, 0.22), smoothstep(0.76, 1.05, t));
	c = mix(c, vec3(14.0, 11.0, 6.5), smoothstep(1.08, 1.55, t));
	return c;
}

float hash12(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

float hash13(vec3 p3) {
	p3 = fract(p3 * 0.1031);
	p3 += dot(p3, p3.zyx + 31.32);
	return fract((p3.x + p3.y) * p3.z);
}

// Length along the view ray to what is already drawn at this pixel.
float scene_distance(float depth, vec2 screen_uv, mat4 inv_proj) {
	vec4 v = inv_proj * vec4(screen_uv * 2.0 - 1.0, depth, 1.0);
	return length(v.xyz / v.w);
}
