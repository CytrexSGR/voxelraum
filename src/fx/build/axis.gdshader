shader_type spatial;
// One grid axis through the ghost: a bar as wide on screen at any distance, drawn before the hologram so that it lies under it.
render_mode unshaded, cull_disabled, depth_test_disabled, blend_mix, shadows_disabled;

uniform vec4 tint : source_color = vec4(1.0);
uniform float width_px = 2.2;   // at 1080 lines

void vertex() {
	mat4 mvp = PROJECTION_MATRIX * MODELVIEW_MATRIX;
	vec4 here = mvp * vec4(VERTEX, 1.0);
	vec4 ahead = mvp * vec4(VERTEX + NORMAL * 0.01, 1.0);
	vec2 along = (ahead.xy / ahead.w - here.xy / here.w) * VIEWPORT_SIZE;
	vec2 across = normalize(vec2(-along.y, along.x) + vec2(0.000001, 0.0));
	here.xy += across * UV.x * width_px * (VIEWPORT_SIZE.y / 1080.0) / VIEWPORT_SIZE * here.w;
	POSITION = here;
}

void fragment() {
	ALBEDO = tint.rgb;
	ALPHA = tint.a;
}
