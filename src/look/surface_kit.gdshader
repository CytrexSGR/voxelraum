shader_type spatial;
// The look's kit material for meshes (mounts, props, imported GLBs): triplanar sampling of one role tile in object space, so
// the texture turns with the part, on the same metal, wear and dirt as the hull (surface_common.gdshaderinc). Edges come from
// CUSTOM0 of the built meshes (MountMeshes.Builder): distance to each sharp edge of the face in metres, plus 1.

#include "res://src/look/surface_common.gdshaderinc"

uniform sampler2DArray albedo_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray emit_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform float albedo_layer = 0.0;
// Metres per texture tile (same texel density as the hull: tile_voxels * voxel size).
uniform float tile_m = 2.0;
uniform vec3 albedo_tint = vec3(1.0);
uniform vec3 glow_colour = vec3(0.0);
uniform float emission_energy = 2.5;
// Surface glow that does not need the mask (bells, throats): floor + mask.
uniform float glow_floor = 0.0;
uniform float glow_const = 1.0;
uniform float glow_engine = 0.0;
// Surface.ROLE_MAT of the role.
uniform vec4 role_surf = vec4(0.65, 0.46, 1.25, 0.85);
uniform vec4 role_edge = vec4(0.0, 0.8, 0.8, 0.085);
uniform vec4 role_tint = vec4(1.0);
uniform float roughness_offset = 0.0;
// Props: a MultiMesh instance colour with alpha 1 is the player's paint. fixed_paint with a = 1 paints in that colour.
uniform bool paintable = false;
uniform vec4 fixed_paint : source_color = vec4(0.0);
// Thin props (dishes, masts, girders): lighter steel and a faint cool rim, or their shape is lost against space.
uniform float lift = 0.0;
instance uniform float engine = 0.0;

varying vec3 v_pos;
varying vec3 v_nrm;
varying vec4 v_edge;
varying flat mat3 v_axes;

void vertex() {
	v_pos = VERTEX;
	v_nrm = NORMAL;
	v_edge = CUSTOM0;
	v_axes = mat3(normalize(MODELVIEW_MATRIX[0].xyz), normalize(MODELVIEW_MATRIX[1].xyz), normalize(MODELVIEW_MATRIX[2].xyz));
}

void fragment() {
	vec3 w = pow(abs(v_nrm), vec3(4.0));
	w /= (w.x + w.y + w.z + 1e-5);
	vec3 p = v_pos / tile_m;
	vec3 tex = vec3(0.0);
	vec3 mean = vec3(0.0);
	vec2 maps = vec2(0.0);
	vec3 pert = vec3(0.0);
	float mask = 0.0;
	// One sample set per projection that shows: the parts are mostly flat and axis aligned, so usually one.
	for (int a = 0; a < 3; a++) {
		float wa = w[a];
		vec3 tc = vec3(a == 0 ? p.zy : (a == 1 ? p.xz : p.xy), albedo_layer);
		tex += texture(albedo_tex, tc).rgb * wa;
		mean += textureLod(albedo_tex, tc, 5.5).rgb * wa;
		maps += texture(surface_tex, tc).rg * wa;
		mask += texture(emit_tex, tc).r * wa;
		vec2 n = (texture(normal_tex, tc).rg * 2.0 - 1.0) * wa;
		pert += a == 0 ? vec3(0.0, n.y, n.x) : (a == 1 ? vec3(n.x, 0.0, n.y) : vec3(n.x, n.y, 0.0));
	}
	// Noise on the dominant projection, in the hull's units (two voxels per metre of a ship).
	vec2 q = (w.x > w.y && w.x > w.z ? v_pos.zy : (w.y > w.z ? v_pos.xz : v_pos.xy)) * 2.0;
	vec3 nz_big = texture(noise_tex, q * 0.061 + albedo_layer * 0.137).rgb;
	vec3 nz_fine = vec3(texture(noise_tex, q * 0.43).r, texture(noise_tex, q * 0.29 + 0.31).g, texture(noise_tex, q * 0.9 + 0.57).b);
	float chip_noise = texture(noise_tex, q * 0.55 + 0.73).a;

	bool painted = fixed_paint.a > 0.5 || (paintable && COLOR.a > 0.5);
	vec3 paint = fixed_paint.a > 0.5 ? fixed_paint.rgb : COLOR.rgb;
	Surf s = tile_surface(tex, mean, maps.g, role_surf, role_tint, false);
	// The kit's gain tints the tile only: the floor and the worn edges stay what they are, so a dark kit stays dark.
	s.base = soft_ceiling(s.base * albedo_tint);
	gunmetal_floor(s);
	s.base = mix(s.base, bare_metal * 0.45, lift * 0.7);
	s.metal = mix(s.metal, 0.3, lift);
	if (painted) {
		lacquer(s, paint, tex, mean);
	}
	s.rough += roughness_offset;
	scuffs(s, nz_big, nz_fine);
	cavities(s, maps.r);

	// --- edges: distance in metres to the nearest sharp edge of the face; none in a mesh without the data ------
	float d = v_edge.x > 0.5 ? max(min(min(v_edge.x, v_edge.y), min(v_edge.z, v_edge.w)) - 1.0, 0.0) : 10.0;
	float pd = max(fwidth(d), 1e-4);
	float convex = clamp(1.0 - d / 0.045, 0.0, 1.0);
	float n = chip_noise * 0.65 + nz_fine.y * 0.35;
	float wear = smoothstep(0.62, 0.70, n + convex * convex * 0.34 - 0.08) * smoothstep(0.0, 0.25, convex) * role_edge.y * wear_amount;
	// From afar struts and barrels are barely a pixel wide: edge lines, relief and some of the brightness go, or they shimmer.
	float near = 1.0 - smoothstep(0.06, 0.11, length(fwidth(VERTEX)));
	wear *= mix(0.3, 1.0, near);
	float tip = line_cov(d, 0.007, pd) * role_edge.y * wear_amount * (0.55 + 0.6 * nz_fine.y) * near;
	tip *= 1.0 - smoothstep(0.30, 0.60, dot(mean, LUMA)) * 0.6;
	edge_wear(s, wear, tip, nz_fine.z, painted ? 0.95 : 0.8);
	grime(s, smoothstep(0.62, 0.85, nz_big.g) * 0.35 * dirt_amount);

	// --- normal: the tile's relief, and the sharp edges rounded off ---------------------------------------------
	vec3 nrm = normalize(normalize(NORMAL) + v_axes * pert * normal_map_strength * role_surf.w * near);
	vec3 dpx = dFdx(VERTEX);
	vec3 dpy = dFdy(VERTEX);
	vec3 r1 = cross(dpy, NORMAL);
	vec3 r2 = cross(NORMAL, dpx);
	float det = dot(dpx, r1);
	vec3 rise = (r1 * dFdx(d) + r2 * dFdy(d)) * sign(det);   // towards growing distance, away from the edge
	float bw = max(0.02, pd * 1.1);
	float x = clamp(1.0 - d / bw, 0.0, 1.0) * clamp(0.025 / bw, 0.0, 1.0) * mix(0.4, 1.0, near);
	if (x > 0.0 && dot(rise, rise) > 1e-20) {
		nrm = normalize(nrm - normalize(rise) * x * 0.9);
	}
	NORMAL = nrm;

	ALBEDO = s.base * mix(0.72, 1.0, near);
	METALLIC = clamp(s.metal, 0.0, 1.0);
	ROUGHNESS = clamp(s.rough, 0.03, 1.0);
	CLEARCOAT = s.coat * 0.6;
	CLEARCOAT_ROUGHNESS = 0.24;
	EMISSION = glow_colour * clamp(mask + glow_floor, 0.0, 1.0) * (glow_const + glow_engine * engine) * emission_energy;
	float rim = pow(1.0 - clamp(dot(nrm, VIEW), 0.0, 1.0), 2.0);
	EMISSION += lift * vec3(0.05, 0.07, 0.095) * (0.12 + rim);
}
