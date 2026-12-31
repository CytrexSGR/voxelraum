shader_type canvas_item;
// Full-screen jump tunnel: radial streaks that grow with `progress`, a white-blue flash on top.
// `tint` is the accent of the gate's faction kit (white-blue for the jump drive).

uniform float progress : hint_range(0.0, 1.0) = 0.0;
uniform float flash : hint_range(0.0, 1.0) = 0.0;
uniform vec3 tint : source_color = vec3(0.55, 0.78, 1.0);
uniform float time = 0.0;

float hash(float n) {
	return fract(sin(n * 127.1) * 43758.5453);
}

void fragment() {
	vec2 uv = UV - vec2(0.5);
	uv.x *= SCREEN_PIXEL_SIZE.y / SCREEN_PIXEL_SIZE.x;
	float r = length(uv);
	float a = atan(uv.y, uv.x) / 6.2831853 + 0.5;
	float cells = 140.0;
	float id = floor(a * cells);
	float rnd = hash(id);
	float across = abs(fract(a * cells) - 0.5) * 2.0;
	float width = mix(0.55, 0.12, rnd);
	float line = smoothstep(width, 0.0, across);
	// Streaks run outwards; faster and longer with progress.
	float speed = 0.8 + 2.4 * rnd;
	float along = fract(r * mix(2.0, 0.7, progress) - time * speed + rnd * 7.0);
	float streak = pow(along, mix(6.0, 1.6, progress)) * line;
	streak *= smoothstep(0.03, 0.35, r);
	vec3 deep = tint * 0.06;
	vec3 col = mix(deep, tint * 1.5 + vec3(0.25), streak);
	// Bright core where the tunnel ends.
	col += tint * smoothstep(0.25, 0.0, r) * progress * 0.9;
	float alpha = clamp(progress * 0.96, 0.0, 1.0);
	vec3 outc = mix(col, vec3(0.85, 0.93, 1.0), flash);
	COLOR = vec4(outc, clamp(alpha + flash, 0.0, 1.0));
}
