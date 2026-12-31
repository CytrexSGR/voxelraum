shader_type spatial;
render_mode blend_add, unshaded, cull_disabled, depth_draw_never, shadows_disabled, fog_disabled;
// Shield bubble (docs/plan-combat-2.md, decision 3): fresnel rim, a faint hex-like grid, up to four
// ripples from the last hits, a cell-by-cell break-up when the bubble collapses. One unit sphere mesh
// scaled to the body's ellipsoid; `v_pos` is the position on the unit sphere. The camera inside the
// bubble sees the back faces only (`inside`), the camera outside the front faces.

uniform vec3 tint : source_color = vec3(0.25, 0.8, 1.0);
uniform vec3 tint_down : source_color = vec3(1.0, 0.55, 0.15);
uniform float now = 0.0;       // clock shared with the start times below
uniform float glow = 0.0;      // overall visibility 0..1
uniform float inside = 0.0;    // 1 when the camera is inside the bubble
uniform float level = 1.0;     // shield fraction, drives the recharge flicker
uniform float down = 0.0;      // 1 while collapsed
uniform float pop_t0 = -100.0; // start time of the last collapse
uniform vec4 rip[4];           // xyz: direction on the unit sphere, w: start time (< 0: unused)
uniform vec4 rip_s;            // strength per ripple

varying vec3 v_pos;

float hash11(float x) {
	return fract(sin(x * 127.1 + 311.7) * 43758.5453);
}

float hash21(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}

void vertex() {
	v_pos = normalize(VERTEX);
}

void fragment() {
	if (inside > 0.5) {
		if (FRONT_FACING) {
			discard;
		}
	} else if (!FRONT_FACING) {
		discard;
	}
	vec3 n = normalize(NORMAL);
	float fres = pow(1.0 - clamp(abs(dot(n, VIEW)), 0.0, 1.0), 2.4);
	float lon = atan(v_pos.z, v_pos.x);
	float lat = asin(clamp(v_pos.y, -1.0, 1.0));
	vec2 cell = vec2(lon * 7.0 / 3.14159, lat * 9.0 / 3.14159);
	vec2 f = abs(fract(cell) - 0.5);
	float grid = smoothstep(0.42, 0.5, max(f.x, f.y));
	float acc = 0.0;
	for (int i = 0; i < 4; i++) {
		if (rip[i].w < 0.0) {
			continue;
		}
		float age = now - rip[i].w;
		float d = acos(clamp(dot(v_pos, rip[i].xyz), -1.0, 1.0));
		float r = age * 2.4;
		float ring = exp(-pow((d - r) / 0.13, 2.0));
		float core = exp(-d * d / 0.06) * exp(-age * 5.0);
		float fade = clamp(1.0 - age / 1.3, 0.0, 1.0);
		acc += (ring * 1.1 + core * 1.5) * fade * rip_s[i];
	}
	float base = 0.05 + 0.45 * fres + 0.22 * grid * (0.3 + fres);
	float k = base + acc * (0.6 + 0.4 * fres) * 1.4;
	// collapse: the flash drops away cell by cell
	float t = now - pop_t0;
	float cell_id = hash21(floor(cell));
	if (t >= 0.0 && t < 0.9) {
		float flash = exp(-t * 3.0) * 1.1;
		float alive = step(t * 1.4, cell_id + 0.15);
		k = k * alive + flash * (0.4 + 0.6 * fres) * alive;
	}
	float flicker = 1.0;
	if (down > 0.5) {
		flicker = step(0.55, hash21(floor(cell) + floor(now * 9.0))) * 0.9;
		k = (0.1 + 0.5 * fres + 0.4 * grid) * 0.6;
	} else {
		float lack = 1.0 - clamp(level, 0.0, 1.0);
		flicker = mix(1.0, 0.6 + 0.4 * step(0.3, hash11(floor(now * 11.0))), lack);
	}
	vec3 col = mix(tint, tint_down, down) * (1.0 + 0.5 * acc);
	float a = clamp(k * flicker * glow, 0.0, 1.0);
	ALBEDO = min(col, vec3(1.6));
	ALPHA = a;
}
