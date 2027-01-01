shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled, shadows_disabled;
// Motes around the camera: they live in a box that repeats in all directions, so the camera flies through
// them for ever. INSTANCE_CUSTOM: place in the box (0..1) and size. Drift comes from `time`, set by the film.

uniform float box = 160.0;
uniform float time = 0.0;
uniform vec3 drift = vec3(0.7, 0.15, -0.4);
uniform vec3 colour : source_color = vec3(0.5, 0.6, 0.8);
uniform float strength = 0.5;
uniform float pixel_angle = 0.0016;

varying float glow;

void vertex() {
	vec3 cam = CAMERA_POSITION_WORLD;
	vec3 p = INSTANCE_CUSTOM.xyz * box + drift * time;
	p = mod(p - cam + box * 0.5, box) - box * 0.5 + cam;
	float d = max(length(p - cam), 0.001);
	float want = INSTANCE_CUSTOM.w;
	float size = max(want, d * pixel_angle * 1.3);
	glow = min(want / size, 1.0);   // a mote under a pixel dims, but not away to nothing
	// gone before it fills the lens, gone before the box ends
	glow *= smoothstep(1.5, 9.0, d) * (1.0 - smoothstep(box * 0.30, box * 0.5, d));
	vec3 r = INV_VIEW_MATRIX[0].xyz * size;
	vec3 u = INV_VIEW_MATRIX[1].xyz * size;
	vec3 w = p + r * VERTEX.x + u * VERTEX.y;
	POSITION = PROJECTION_MATRIX * VIEW_MATRIX * vec4(w, 1.0);
}

void fragment() {
	float s = smoothstep(1.0, 0.0, length(UV - 0.5) * 2.0);
	ALBEDO = colour * s * s * glow * strength;
}
