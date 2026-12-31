shader_type canvas_item;
// Build mood: the edges of the screen sink into a cool dark. Sits under the HUD.
uniform float amount = 0.0;
uniform float strength = 0.6;

void fragment() {
	vec2 q = (UV - vec2(0.43, 0.5)) * vec2(1.05, 0.95);
	float v = smoothstep(0.22, 0.78, length(q));
	COLOR = vec4(0.002, 0.008, 0.022, v * strength * amount);
}
