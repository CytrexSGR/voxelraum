shader_type spatial;
render_mode blend_add, unshaded, cull_back, depth_draw_never, shadows_disabled, fog_disabled;

#include "res://src/fx/battle/guns_common.gdshaderinc"
// Laid over the hull of a ship that has just arrived: it is still light and cools into metal.

uniform vec3 colour = vec3(0.4, 0.65, 1.0);
uniform float heat = 0.0;
uniform vec3 nose = vec3(0.0);             // world position of the bow
uniform vec3 axis = vec3(0.0, 0.0, -1.0);  // towards the bow
uniform float hull_length = 100.0;
uniform float sweep = -1.0;                // where the line of light stands, 0 bow .. 1 stern
uniform float sweep_glow = 0.0;

void fragment() {
	float fres = g_sq(1.0 - clamp(abs(dot(NORMAL, VIEW)), 0.0, 1.0));
	vec3 world = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float along = dot(nose - world, axis) / max(hull_length, 0.001);
	// faces across the line of flight would light up all at once, as a bright square
	float across = 1.0 - 0.9 * abs(dot(mat3(INV_VIEW_MATRIX) * NORMAL, axis));
	float line = exp(-g_sq((along - sweep) / 0.035)) * sweep_glow * across;
	// Mostly the grazing faces: a fill over the whole hull would hide the ship at the very moment it is seen first.
	float h4 = heat * heat * heat * heat;
	vec3 white = mix(colour, vec3(1.0, 0.92, 0.82), 0.6);
	ALBEDO = keep_hue(colour * (0.006 * heat + 1.5 * fres * fres * fres * heat) + white * (h4 * h4 * 0.16 + line * 1.7));
	ALPHA = 1.0;
}
