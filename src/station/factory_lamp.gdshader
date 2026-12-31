shader_type spatial;
render_mode unshaded, cull_disabled, shadows_disabled;
// Status lamp of a producer module (docs/plan-economy.md, Decision 8): one shared material, one instance uniform
// pair per lamp, so a state change is a per-instance write and never a remesh.

instance uniform vec3 state_col = vec3(0.03);
instance uniform float pulse_hz = 0.0;
// Production view of the build mode: lamps brighter.
uniform float boost = 1.0;

void fragment() {
	float p = 1.0;
	if (pulse_hz > 0.0) {
		p = 0.6 + 0.4 * sin(TIME * 6.2831853 * pulse_hz);
	}
	ALBEDO = state_col * p * boost;
}
