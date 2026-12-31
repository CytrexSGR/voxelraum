shader_type spatial;
// Painted decals of the "form" look: INSTANCE_CUSTOM.x > 0 = hull number (mark + two digits), else a hazard stripe.
// COLOR = ink of the number. Digits are seven stencil bars, so they stay crisp at any distance.

// Metres at which a kind with share 1 (mesh UV2.x) is gone.
uniform float reach = 650.0;

varying flat vec4 v_inst;

void vertex() {
	v_inst = INSTANCE_CUSTOM;
	float end = reach * UV2.x;
	VERTEX *= 1.0 - smoothstep(0.8 * end, end, distance(MODEL_MATRIX[3].xyz, MAIN_CAM_INV_VIEW_MATRIX[3].xyz));
}

float wear(vec2 p) {
	vec2 i = floor(p);
	return fract(sin(dot(i, vec2(12.9898, 78.233))) * 43758.5453);
}

// Coverage of a box (centre c, half size h) in metres of the decal, antialiased.
float bar(vec2 p, vec2 c, vec2 h) {
	vec2 d = abs(p - c) - h;
	float e = max(d.x, d.y);
	return clamp(0.5 - e / max(fwidth(e), 0.0005), 0.0, 1.0);
}

float digit(vec2 p, int n) {
	// Bits: top, upper right, lower right, bottom, lower left, upper left, middle.
	const int SEG[10] = {63, 6, 91, 79, 102, 109, 125, 7, 127, 111};
	int s = SEG[n];
	float a = 0.0;
	float t = 0.045;
	if ((s & 1) != 0) a = max(a, bar(p, vec2(0.0, -0.27), vec2(0.13, t)));
	if ((s & 2) != 0) a = max(a, bar(p, vec2(0.155, -0.137), vec2(t, 0.125)));
	if ((s & 4) != 0) a = max(a, bar(p, vec2(0.155, 0.137), vec2(t, 0.125)));
	if ((s & 8) != 0) a = max(a, bar(p, vec2(0.0, 0.27), vec2(0.13, t)));
	if ((s & 16) != 0) a = max(a, bar(p, vec2(-0.155, 0.137), vec2(t, 0.125)));
	if ((s & 32) != 0) a = max(a, bar(p, vec2(-0.155, -0.137), vec2(t, 0.125)));
	if ((s & 64) != 0) a = max(a, bar(p, vec2(0.0, 0.0), vec2(0.13, t)));
	return a;
}

void fragment() {
	ROUGHNESS = 0.55;
	SPECULAR = 0.35;
	float chip = wear(UV * vec2(140.0, 46.0) + v_inst.w * 50.0);
	if (v_inst.x > 0.5) {
		int num = int(v_inst.x + 0.5);
		// Position in voxel units from the middle of the 2.5 x 0.8 quad.
		vec2 p = (UV - 0.5) * vec2(2.5, 0.8);
		vec2 q = p - vec2(-0.78, 0.0);
		float slant = q.x + abs(q.y) * 0.75;
		float a = step(abs(q.y), 0.3) * max(bar(vec2(slant, 0.0), vec2(0.02, 0.0), vec2(0.055, 1.0)),
				bar(vec2(slant, 0.0), vec2(0.22, 0.0), vec2(0.055, 1.0)));
		a = max(a, digit(p - vec2(0.0, 0.0), (num / 10) % 10));
		a = max(a, digit(p - vec2(0.58, 0.0), num % 10));
		ALBEDO = COLOR.rgb * (0.6 + 0.2 * wear(UV * vec2(18.0, 7.0) + v_inst.w * 9.0));
		ALPHA = a;
		ALPHA_SCISSOR_THRESHOLD = 0.5;
	} else {
		float band = step(fract(UV.x * 5.0 + UV.y * 0.9), 0.5);
		ALBEDO = mix(vec3(0.012), vec3(0.62, 0.36, 0.02), band) * (0.8 + 0.2 * chip);
	}
}
