shader_type spatial;
render_mode blend_add, unshaded, cull_disabled, depth_draw_never, shadows_disabled, fog_disabled;
// A shield that is only seen where it is hit: thin hex cells near the point of impact and a ripple running out from it.
// Only when it gives way does the whole of it show, once: a front runs over it from the last hit and the cells go out one
// by one. One unit sphere scaled to the craft's ellipsoid, up to eight hits at once.

#include "res://src/fx/battle/guns_common.gdshaderinc"

uniform vec3 radii = vec3(10.0);
uniform float fx_time = 0.0;
uniform float hex_m = 3.0;
uniform float reach_m = 30.0;
uniform vec4 hits[8];          // xyz: point on the ellipsoid in metres, w: start time
uniform vec3 tints[8];
uniform float collapse_at = -1.0;  // when the shield gave way, or -1
uniform vec3 collapse_from = vec3(0.0);
uniform vec3 collapse_tint = vec3(1.0, 0.5, 0.2);

varying vec3 v_p;

void vertex() {
	v_p = VERTEX * radii;
}

// x: 0 in the middle of a cell, 0.5 on its edge; y: a number of the cell
vec2 hex_at(vec2 p) {
	vec2 k = vec2(1.0, 1.7320508);
	vec2 c1 = floor(p / k) + 0.5;
	vec2 c2 = floor((p - vec2(0.5, 0.866)) / k) + 1.0;
	vec2 q1 = p - c1 * k;
	vec2 q2 = p - (c2 - 0.5) * k - vec2(0.5, 0.866);   // the second lattice sits half a cell over
	bool first = dot(q1, q1) < dot(q2, q2);
	vec2 q = abs(first ? q1 : q2);
	float edge = max(dot(q, vec2(0.5, 0.866)), q.x);
	vec2 id = first ? c1 : c2 + vec2(17.0, 29.0);
	return vec2(edge, g_hash(vec3(id, 3.0)));
}

void fragment() {
	// One grid for every hit: the one under the strongest. Grids laid over each other turn into a mat.
	float energy = 0.0;
	float ripple = 0.0;
	float flash = 0.0;
	float fresh = 0.0;
	float best = 0.0;
	vec3 best_h = vec3(0.0);
	vec3 tint = vec3(0.0);
	for (int i = 0; i < 8; i++) {
		float age = fx_time - hits[i].w;
		if (age < 0.0 || age > 1.2 || hits[i].w < 0.0) {
			continue;
		}
		float d = length(v_p - hits[i].xyz);
		if (d > reach_m * 2.6) {
			continue;
		}
		float spread = reach_m * (0.3 + 0.7 * clamp(age * 7.0, 0.0, 1.0));
		float fade = 1.0 - smoothstep(0.08, 0.65, age);
		float mask = exp(-g_sq(d / (spread * 0.52))) * fade;
		float front = age * reach_m * 2.6;
		float wave = exp(-g_sq((d - front) / (hex_m * 0.3))) * exp(-d / (reach_m * 0.7)) * (1.0 - smoothstep(0.2, 0.7, age));
		energy += mask;
		ripple += wave;
		flash += exp(-g_sq(d / (hex_m * 0.55))) * exp(-age * 14.0);
		fresh = max(fresh, mask * exp(-age * 8.0));
		tint += tints[i] * (mask + wave + 0.001);
		if (mask + wave > best) {
			best = mask + wave;
			best_h = hits[i].xyz;
		}
	}
	float broke = collapse_at < 0.0 ? -1.0 : fx_time - collapse_at;
	if (energy + ripple + flash < 0.002 && broke < 0.0) {
		discard;
	}
	float view = abs(dot(normalize(NORMAL), VIEW));
	float fres = g_pow(1.0 - clamp(view, 0.0, 1.0), 2.5);
	vec3 total = vec3(0.0);
	if (energy + ripple + flash >= 0.002) {
		tint /= max(energy + ripple, 0.001);
		tint = clamp(tint, vec3(0.0), vec3(1.0));
		vec3 n = normalize(best_h / (radii * radii));
		vec3 t1 = normalize(cross(n, abs(n.y) < 0.9 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0)));
		vec3 t2 = cross(n, t1);
		vec2 g = vec2(dot(v_p - best_h, t1), dot(v_p - best_h, t2)) / hex_m;
		vec2 cell = hex_at(g);
		// a line about a pixel wide at any distance, never thicker than a sliver of its cell
		float px = clamp(length(vec2(fwidth(g.x), fwidth(g.y))), 0.012, 0.12);
		float line = smoothstep(0.5 - px * 1.3, 0.5 - px * 0.2, cell.x);
		float e = min(energy, 1.0);
		float r = min(ripple, 1.2);
		float spark = step(0.86, fract(cell.y * 7.0 + floor(fx_time * 17.0) * 0.137)) * e * e;
		total = tint * (line * (e * 1.15 + r * 1.5) + r * 0.12 + spark * 0.14 + e * fres * 0.25);
		total += mix(tint, vec3(1.0), 0.65) * (line * min(fresh, 1.0) * 1.2 + min(flash, 1.0) * 2.2);
	}
	if (broke >= 0.0) {
		// the whole outline once, a front racing over it from the last hit, then the cells die in a crackle
		vec3 an = abs(normalize(v_p / (radii * radii)));
		vec2 g = (an.x > an.y && an.x > an.z ? v_p.zy : (an.y > an.z ? v_p.xz : v_p.xy)) / (hex_m * 2.0);
		vec2 cell = hex_at(g);
		float px = clamp(length(vec2(fwidth(g.x), fwidth(g.y))), 0.012, 0.12);
		float line = smoothstep(0.5 - px * 1.3, 0.5 - px * 0.2, cell.x);
		float far = length(radii) * 1.6;
		float d = length(v_p - collapse_from);
		float front = broke / 0.3 * far;
		float behind = step(d, front);
		float lead = exp(-g_sq((d - front) / (far * 0.035)));
		float dies = 0.12 + cell.y * cell.y * 0.55;
		float alive = behind * step(broke, dies) * (0.55 + 0.45 * step(0.4, fract(cell.y * 13.0 + floor(fx_time * 24.0) * 0.31)));
		float last = behind * exp(-g_sq((broke - dies) / 0.03));  // a cell flares as it goes out
		float rim = g_pow(1.0 - clamp(view, 0.0, 1.0), 4.0) * behind * exp(-broke * 4.5);
		vec3 c = collapse_tint;
		total += c * (line * (alive * (0.07 + fres * 1.1) + lead * 1.2) + rim * 2.0 + alive * step(0.95, cell.y) * 0.1);
		total += mix(c, vec3(1.0), 0.7) * (line * last * (0.3 + fres) * 1.6 + lead * line * 0.5);
	}
	// repeated hits on one spot stay a pattern and do not burn into a white blot
	float m = max(total.r, max(total.g, total.b));
	if (m > 1.5) {
		total *= (1.5 + (m - 1.5) * 0.2) / m;
	}
	if (dot(total, total) < 0.000004) {
		discard;
	}
	// the far side of the ellipsoid only shimmers through
	ALBEDO = keep_hue(total * (FRONT_FACING ? 1.0 : 0.12));
	ALPHA = 1.0;
}
