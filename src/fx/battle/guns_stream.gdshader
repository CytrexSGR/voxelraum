shader_type spatial;
render_mode blend_add, unshaded, cull_disabled, depth_draw_never, shadows_disabled, fog_disabled;
// A smooth ribbon of light turned to the camera (the arms the Maw draws in): a triangle strip whose two vertices per
// point share the position, turned apart here. NORMAL = tangent, UV = (side -1..1, width in metres), UV2 = (0 at the
// ball .. 1 at the far end, number of the arm), COLOR = colour with alpha = brightness. Filaments run inwards.

#include "res://src/fx/battle/guns_common.gdshaderinc"

uniform float fx_time = 0.0;

void vertex() {
	vec3 world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec3 tangent = normalize(mat3(MODEL_MATRIX) * NORMAL);
	vec3 side = cross(tangent, normalize(CAMERA_POSITION_WORLD - world));
	side /= max(length(side), 0.0001);
	world += side * UV.x * UV.y * 1.5;
	POSITION = PROJECTION_MATRIX * (VIEW_MATRIX * vec4(world, 1.0));
}

void fragment() {
	float d = abs(UV.x) * 3.0;
	float n = g_noise(vec3(UV2.x * 26.0 + fx_time * 5.0, UV.x * 3.5, UV2.y * 7.3));
	float n2 = g_noise(vec3(UV2.x * 60.0 + fx_time * 9.0, UV.x * 8.0, UV2.y * 3.1 + 4.0));
	float body = exp(-d * d * 0.9) * (0.45 + 1.7 * n * n);
	float thread = g_pow(n2, 4.0) * exp(-d * d * 0.7) * 3.0;
	float halo = exp(-d * 1.3) * smoothstep(3.0, 1.6, d) * 0.35;
	ALBEDO = keep_hue(COLOR.rgb * COLOR.a * (body + thread + halo) * 1.3);
	ALPHA = 1.0;
}
