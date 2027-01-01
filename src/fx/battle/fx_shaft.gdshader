// Light breaking out of a gap: a long soft cone of light that turns about its own axis towards the camera. The node looks
// along +Y; its scale is (width, length, width).
shader_type spatial;
render_mode unshaded, blend_add, cull_disabled, depth_draw_never, fog_disabled, shadows_disabled, skip_vertex_transform;

#include "res://src/fx/battle/fx_hue.gdshaderinc"

uniform sampler3D noise_tex : filter_linear, repeat_enable;
uniform float power = 1.0;
uniform float seed = 0.0;
uniform float time = 0.0;
uniform vec3 colour = vec3(1.0, 0.55, 0.2);

varying vec2 v_uv;
varying flat float v_facing;

void vertex() {
	vec3 origin = (MODELVIEW_MATRIX * vec4(0.0, 0.0, 0.0, 1.0)).xyz;
	vec3 axis = (MODELVIEW_MATRIX * vec4(0.0, 1.0, 0.0, 0.0)).xyz;
	float len = length(axis);
	vec3 dir = axis / max(len, 1e-4);
	float width = length((MODELVIEW_MATRIX * vec4(1.0, 0.0, 0.0, 0.0)).xyz);
	vec3 side = cross(dir, normalize(origin));
	side = length(side) > 1e-4 ? normalize(side) : vec3(1.0, 0.0, 0.0);
	float along = UV.x;
	VERTEX = origin + axis * along + side * (UV.y - 0.5) * width * (0.18 + 0.82 * along);
	v_uv = UV;
	// Pointing at the camera it would be a flat slab: fade it then.
	v_facing = 1.0 - smoothstep(0.85, 0.99, abs(dot(dir, normalize(origin))));
}

void fragment() {
	float across = abs(v_uv.y - 0.5) * 2.0;
	float fall = pow(max(1.0 - v_uv.x, 0.0), 2.2);
	float rays = textureLod(noise_tex, vec3(v_uv.y * 1.6 + seed, v_uv.x * 0.25 - time * 0.35, seed * 3.1), 0.0).r;
	float soft = pow(max(1.0 - across, 0.0), 1.8);
	float a = soft * fall * (0.25 + 1.5 * smoothstep(0.35, 0.8, rays));
	vec3 c = mix(colour, vec3(1.0, 0.95, 0.85), fall * soft);
	ALBEDO = keep_hue(c * a * power * v_facing);
}
