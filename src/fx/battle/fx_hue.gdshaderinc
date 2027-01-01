// The tone curve (AgX) washes a very bright saturated colour out to pastel and cream. Effect shaders pass their light
// through this: a saturated colour is held near the brightness where it still keeps its hue (and still blooms), white
// hot light is left alone.

vec3 keep_hue(vec3 c) {
	float mx = max(c.r, max(c.g, c.b));
	if (mx <= 2.2) {
		return c;
	}
	float sat = (mx - min(c.r, min(c.g, c.b))) / mx;
	float held = 2.2 + (mx - 2.2) * 0.35;
	return c * mix(1.0, held / mx, smoothstep(0.5, 0.92, sat));
}
