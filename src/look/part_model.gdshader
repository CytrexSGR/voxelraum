shader_type spatial;
// The material of the modelled parts and props (src/style/part_models.gd): one surface per mesh, on the hull's own tile, maps,
// wear and dirt (surface_common.gdshaderinc), at twice the hull's texel density and with plate seams that fit a part of a few
// voxels. COLOR.rgb is the tone of the modeller's material (linear), COLOR.a the channel in eighths: 0 bare metal, 1 the kit's
// hull plate, 2 its faction colour, 3 glow, 4 hazard stripes, 5 marking paint, 6 dark glass. CUSTOM0 = per vertex the distance
// to each sharp edge of the face in metres, plus 1, as in surface_kit.gdshader.
// Every length is in the model's metres (two per voxel), so the detail grows with the ship's voxels like the hull's.

#include "res://src/look/surface_common.gdshaderinc"

uniform sampler2DArray albedo_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform float albedo_layer = 0.0;
uniform float tile_m = 1.0;
uniform vec3 albedo_tint = vec3(1.0);
// Surface.ROLE_MAT of the hull.
uniform vec4 role_surf = vec4(0.55, 0.43, 1.85, 0.55);
uniform vec4 role_tint = vec4(1.0);
uniform vec3 paint_colour : source_color = vec3(0.1, 0.56, 0.6);
uniform vec3 glow_colour : source_color = vec3(0.6, 0.82, 1.0);
uniform vec3 hazard_colour : source_color = vec3(1.0, 0.76, 0.10);
uniform vec3 mark_colour : source_color = vec3(0.86, 0.86, 0.82);
// Light that shines dimly through the glass (the greenhouse); black: none.
uniform vec3 behind_colour : source_color = vec3(0.0);
uniform float emission_energy = 2.0;
// Thrusters: the glow follows the engine level (INSTANCE_CUSTOM.x).
uniform float glow_engine = 0.0;
// Props: INSTANCE_CUSTOM is the player's paint (linear), alpha 1 = painted; it replaces the faction colour and the glow.
uniform float instance_paint = 0.0;
uniform float roughness_offset = 0.0;
// The unlit side: a weak cool light from above and one side, so a shape still reads there.
uniform vec3 fill_colour : source_color = vec3(0.66, 0.72, 0.84);
uniform float fill_light = 0.17;

varying vec3 v_pos;
varying vec3 v_nrm;
varying vec4 v_edge;
varying vec4 v_custom;
varying flat mat3 v_axes;

void vertex() {
	v_pos = VERTEX;
	v_nrm = NORMAL;
	v_edge = CUSTOM0;
	v_custom = INSTANCE_CUSTOM;
	v_axes = mat3(normalize(MODELVIEW_MATRIX[0].xyz), normalize(MODELVIEW_MATRIX[1].xyz), normalize(MODELVIEW_MATRIX[2].xyz));
}

void fragment() {
	int channel = int(COLOR.a * 8.0 + 0.5);
	vec3 tone = COLOR.rgb;
	float painted = step(0.5, v_custom.a) * instance_paint;
	vec3 paint = mix(paint_colour, v_custom.rgb, painted);
	vec3 glow = mix(glow_colour, v_custom.rgb, painted);
	float engine = mix(1.0, 0.15 + 0.85 * v_custom.x, glow_engine);

	vec3 w = pow(abs(v_nrm), vec3(4.0));
	w /= (w.x + w.y + w.z + 1e-5);
	vec3 p = v_pos / tile_m;
	vec3 tex = vec3(0.0);
	vec3 mean = vec3(0.0);
	vec2 maps = vec2(0.0);
	vec3 pert = vec3(0.0);
	// One sample set per projection that shows: the parts are mostly flat and axis aligned, so usually one.
	for (int a = 0; a < 3; a++) {
		float wa = w[a];
		vec3 tc = vec3(a == 0 ? p.zy : (a == 1 ? p.xz : p.xy), albedo_layer);
		tex += texture(albedo_tex, tc).rgb * wa;
		mean += textureLod(albedo_tex, tc, 5.5).rgb * wa;
		maps += texture(surface_tex, tc).rg * wa;
		vec2 n = (texture(normal_tex, tc).rg * 2.0 - 1.0) * wa;
		pert += a == 0 ? vec3(0.0, n.y, n.x) : (a == 1 ? vec3(n.x, 0.0, n.y) : vec3(n.x, n.y, 0.0));
	}
	// The dominant projection, for noise and seams.
	int axis = w.x > w.y && w.x > w.z ? 0 : (w.y > w.z ? 1 : 2);
	vec2 flat_m = axis == 0 ? v_pos.zy : (axis == 1 ? v_pos.xz : v_pos.xy);
	vec2 q = flat_m * 2.0;  // in the hull's units (voxels)
	vec3 nz_big = texture(noise_tex, q * 0.093).rgb;
	vec3 nz_fine = vec3(texture(noise_tex, q * 0.61).r, texture(noise_tex, q * 0.41 + 0.31).g, texture(noise_tex, q * 1.3 + 0.57).b);
	float chip_noise = texture(noise_tex, q * 0.8 + 0.73).a;
	float px = max(length(fwidth(v_pos)) * 0.7, 1e-5);
	float relief = clamp(dot(tex, vec3(0.333)) / max(dot(mean, vec3(0.333)), 0.01), 0.55, 1.35);

	// Plates of a little over half a metre by a third, staggered, each with its own tone, a seam around and rivets along it.
	vec2 plate = vec2(0.52, 0.34);
	vec2 g = flat_m / plate + vec2(0.0, 0.27);
	g.x += mod(floor(g.y), 2.0) * 0.5;
	vec2 to_seam = (0.5 - abs(fract(g) - 0.5)) * plate;
	float seam = line_cov(min(to_seam.x, to_seam.y), 0.0045, px) * near_fade(px, 0.012);
	float plate_tone = (hash12(floor(g) + float(axis) * 17.0) - 0.5) * near_fade(px, 0.09);
	vec2 along = to_seam.x < to_seam.y ? vec2(flat_m.y, to_seam.x) : vec2(flat_m.x, to_seam.y);
	float rivet = line_cov(length(vec2((fract(along.x / 0.085) - 0.5) * 0.085, along.y - 0.026)), 0.008, px) * near_fade(px, 0.008);

	Surf s;
	float keep = 0.8;
	if (channel == 1) {
		s = tile_surface(tex, mean, maps.g, role_surf, role_tint, false);
		s.base = soft_ceiling(s.base * albedo_tint) * tone;
		gunmetal_floor(s);
	} else if (channel == 2) {
		s = Surf(paint * tone * mix(1.0, relief, 0.5) * 1.15, 0.05, 0.40, 0.55);
		keep = 0.95;
	} else if (channel == 3) {
		s = Surf(glow * tone * 0.08, 0.0, 0.5, 0.0);
	} else if (channel == 4) {
		// Hazard stripes along the diagonal; where they get thinner than a pixel they average out.
		float u = (v_pos.x + v_pos.y + v_pos.z) / 0.17;
		float du = max(fwidth(u), 1e-4);
		float stripe = clamp((abs(fract(u) - 0.5) - 0.25) / du + 0.5, 0.0, 1.0);
		stripe = mix(stripe, 0.5, smoothstep(0.25, 0.6, du));
		s = Surf(mix(hazard_colour * 0.8, vec3(0.012), stripe) * tone * mix(1.0, relief, 0.4), 0.08, 0.48, 0.3);
		keep = 0.85;
	} else if (channel == 5) {
		s = Surf(mark_colour * tone * mix(1.0, relief, 0.4) * 0.8, 0.0, 0.55, 0.2);
		keep = 0.9;
	} else if (channel == 6) {
		s = Surf(vec3(0.006, 0.012, 0.014), 0.0, 0.07, 1.0);
	} else {
		s = Surf(bare_metal * 0.62 * tone * mix(1.0, relief, 0.7), role_surf.x, 0.42, 0.0);  // as metallic as the hull: more mirrors black space
	}

	// From afar struts and barrels are barely a pixel wide: edge lines, relief and some of the brightness go, or they shimmer.
	float near = 1.0 - smoothstep(0.06, 0.11, length(fwidth(VERTEX)));
	float d = v_edge.x > 0.5 ? max(min(min(v_edge.x, v_edge.y), min(v_edge.z, v_edge.w)) - 1.0, 0.0) : 10.0;
	float pd = max(fwidth(d), 1e-4);
	bool solid = channel != 3 && channel != 6;
	if (solid) {
		s.base *= 1.0 + plate_tone * (channel <= 2 ? 0.26 : 0.10);
		s.rough += plate_tone * 0.14;
		scuffs(s, nz_big, nz_fine);
		cavities(s, maps.r);
		if (channel <= 2) {
			s.base *= 1.0 + rivet * 0.45;
			s.rough -= rivet * 0.12;
			s.base *= 1.0 - seam * 0.6;
			s.rough += seam * 0.25;
		}
		float convex = clamp(1.0 - d / 0.03, 0.0, 1.0);
		float n = chip_noise * 0.65 + nz_fine.y * 0.35;
		float wear = smoothstep(0.62, 0.70, n + convex * convex * 0.34 - 0.08) * smoothstep(0.0, 0.25, convex) * 0.9 * wear_amount;
		// And chips out in the open, mostly along the seams.
		wear += smoothstep(0.80, 0.88, chip_noise * 0.7 + nz_big.b * 0.3 + seam * 0.2) * 0.6 * wear_amount;
		wear *= mix(0.3, 1.0, near);
		float tip = line_cov(d, 0.006, pd) * wear_amount * (0.5 + 0.55 * nz_fine.y) * near;
		edge_wear(s, wear, tip, nz_fine.z, keep);
		// Dirt gathers in blotches and runs down from the seams.
		float streak = smoothstep(0.55, 0.85, texture(noise_tex, vec2(q.x * 0.9, q.y * 0.09)).r) * (axis == 1 ? 0.0 : 1.0);
		grime(s, (smoothstep(0.58, 0.85, nz_big.g) * 0.38 + streak * 0.22) * dirt_amount);
	}
	s.rough += roughness_offset;

	// --- normal: the tile's relief, and the sharp edges rounded off ---------------------------------------------
	vec3 nrm = normalize(NORMAL);
	if (solid) {
		nrm = normalize(nrm + v_axes * pert * normal_map_strength * role_surf.w * near);
	}
	vec3 dpx = dFdx(VERTEX);
	vec3 dpy = dFdy(VERTEX);
	vec3 r1 = cross(dpy, NORMAL);
	vec3 r2 = cross(NORMAL, dpx);
	float det = dot(dpx, r1);
	vec3 rise = (r1 * dFdx(d) + r2 * dFdy(d)) * sign(det);
	float bw = max(0.012, pd * 1.1);
	float x = clamp(1.0 - d / bw, 0.0, 1.0) * clamp(0.015 / bw, 0.0, 1.0) * mix(0.4, 1.0, near);
	if (x > 0.0 && dot(rise, rise) > 1e-20) {
		nrm = normalize(nrm - normalize(rise) * x * 0.9);
	}
	NORMAL = nrm;

	ALBEDO = s.base * mix(0.82, 1.0, near);
	METALLIC = clamp(s.metal, 0.0, 1.0);
	ROUGHNESS = clamp(s.rough, 0.03, 1.0);
	SPECULAR = channel == 6 ? 0.8 : 0.5;
	CLEARCOAT = s.coat * 0.6;
	CLEARCOAT_ROUGHNESS = 0.24;

	// --- light of its own ---------------------------------------------------------------------------------------
	// From afar (the range of the far mesh) lamps and colours are lifted, or a part is a dark spot between lit windows.
	float afar = smoothstep(50.0, 130.0, length(VERTEX));
	vec3 wn = (INV_VIEW_MATRIX * vec4(nrm, 0.0)).xyz;
	float rim = pow(1.0 - clamp(dot(nrm, VIEW), 0.0, 1.0), 3.0);
	vec3 lift = s.base + vec3(0.012);
	EMISSION = lift * fill_colour * fill_light * max(0.55 + 0.35 * wn.y + 0.25 * wn.x, 0.1) + fill_colour * rim * 0.018;
	if (channel == 3) {
		EMISSION += glow * tone * emission_energy * engine * (1.0 + afar * 2.0);
	} else if (channel == 2) {
		EMISSION += paint * tone * (0.16 + afar * 0.45);
	} else if (channel == 4 || channel == 5) {
		EMISSION += s.base * (0.06 + afar * 0.35);
	} else if (channel == 6) {
		float blotch = texture(noise_tex, flat_m * 1.7).g;
		EMISSION += behind_colour * (0.15 + 0.85 * blotch * blotch) * (0.7 + afar);
	}
}
