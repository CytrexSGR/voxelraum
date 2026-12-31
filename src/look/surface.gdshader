shader_type spatial;
// Machined blocks. Same inputs as src/voxel/voxel.gdshader plus CUSTOM1 = (face u, face v in 0..1, edge code, AO) from the
// mesher (VoxelMesher.edge_data). Edges are bent normals (no extra geometry): free outer edges are rounded and worn, inner
// corners get a fillet and dirt, faces that run on get a fine seam. Surface response per tile layer comes from mat_*.
// Large pieces (edge code bit 8192 = 2, 16384 = 4 blocks per side): no seam between their blocks (edge type 5), one tile panel
// over the whole side, so everything at block scale is placed by the object position instead of the tile coordinate.

#include "res://src/look/surface_common.gdshaderinc"
#include "res://src/look/surface_canopy.gdshaderinc"

uniform sampler2DArray albedo_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray emit_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;

uniform float voxels_per_tile = 4.0;
uniform float voxel_size = 1.0;
uniform float albedo_gain = 1.0;
uniform vec3 albedo_tint = vec3(1.0);
uniform float emission_energy = 2.5;
uniform float paint_emission_gain = 1.6;
uniform vec3 glow_by_layer[160];
uniform float roughness_offset = 0.0;

// Per tile layer: x metal, y roughness, z albedo gain, w texture contrast.
uniform vec4 mat_surf[160];
// x kind (0 plate, 1 glass, 2 rock, 3 lamp/fixture, 4 machine), y edge wear, z seam, w bevel width in voxels.
uniform vec4 mat_edge[160];
// rgb tint, a desaturation of the unsaturated parts.
uniform vec4 mat_tint[160];

// Surface.KNOBS.
uniform float bevel_strength = 1.0;
uniform float dirt_width = 0.42;
uniform float seam_width = 0.017;
uniform float window_energy = 1.0;
uniform float window_lit_share = 0.6;
// Ships: glass is a dark coated canopy (surface_canopy.gdshaderinc). Stations: windows into rooms.
uniform bool canopy = false;
uniform vec3 canopy_coat : source_color = vec3(0.62, 0.84, 0.92);
// Stations and asteroids: plates, streaks and replacement panels at their scale.
uniform bool big = false;

instance uniform float engine = 0.0;

varying vec3 v_tex;
varying vec2 v_face;
varying float v_ao;
varying flat float v_flags;
varying vec3 v_obj;
varying vec2 v_blk;          // place on the face in blocks, from the object position
varying flat vec3 v_onrm;
varying flat vec3 v_udir;
varying flat vec3 v_vdir;
varying flat float v_up_u;
varying flat float v_up_v;
varying vec3 v_ray;          // camera to fragment, object space

void vertex() {
	v_tex = CUSTOM0.xyz;
	v_face = CUSTOM1.xy;
	v_flags = CUSTOM1.z;
	v_ao = CUSTOM1.w;
	v_obj = VERTEX;
	v_onrm = NORMAL;
	// Face axes in object space, same table as VoxelMesher (u x v = n).
	vec3 n = NORMAL;
	vec3 u;
	vec3 v;
	if (n.x > 0.5) {
		u = vec3(0.0, 1.0, 0.0); v = vec3(0.0, 0.0, 1.0);
	} else if (n.x < -0.5) {
		u = vec3(0.0, 0.0, 1.0); v = vec3(0.0, 1.0, 0.0);
	} else if (n.y > 0.5) {
		u = vec3(0.0, 0.0, 1.0); v = vec3(1.0, 0.0, 0.0);
	} else if (n.y < -0.5) {
		u = vec3(1.0, 0.0, 0.0); v = vec3(0.0, 0.0, 1.0);
	} else if (n.z > 0.5) {
		u = vec3(1.0, 0.0, 0.0); v = vec3(0.0, 1.0, 0.0);
	} else {
		u = vec3(0.0, 1.0, 0.0); v = vec3(1.0, 0.0, 0.0);
	}
	v_blk = vec2(dot(VERTEX, u), dot(VERTEX, v)) / voxel_size;
	v_udir = mat3(MODELVIEW_MATRIX) * u;
	v_vdir = mat3(MODELVIEW_MATRIX) * v;
	v_up_u = u.y;
	v_up_v = v.y;
	v_ray = VERTEX + transpose(mat3(MODELVIEW_MATRIX)) * MODELVIEW_MATRIX[3].xyz;
}

void fragment() {
	float layer = floor(v_tex.z + 0.5);
	int li = int(layer);
	vec4 surf = mat_surf[li];
	vec4 edge = mat_edge[li];
	vec4 tnt = mat_tint[li];
	int kind = int(edge.x + 0.5);
	vec2 uvt = v_tex.xy / voxels_per_tile;
	vec3 tc = vec3(uvt, layer);
	vec3 paint = COLOR.rgb;
	bool painted = (paint.r + paint.g + paint.b) < 2.99;

	int flags = int(floor(v_flags + 0.001));
	int piece = (flags & 8192) != 0 ? 2 : ((flags & 16384) != 0 ? 4 : 1);
	// Where the fragment lies on the face in blocks: the tile coordinate, which a piece stretches.
	vec2 st = piece > 1 ? v_blk : v_tex.xy;

	// Pixel size on the face in voxels, per face axis: everything thin fades with it.
	vec2 px = max(fwidth(st), vec2(1e-4));
	vec2 l = clamp(v_face, 0.0, 1.0);
	vec2 cell = floor(st - v_face + 0.5);
	float plane = floor(dot(v_obj, v_onrm) / voxel_size * 2.0 + 0.5);
	vec2 face_seed = vec2(plane * 0.371 + dot(v_onrm, vec3(0.13, 0.29, 0.47)), plane * 0.713 + dot(v_onrm, vec3(0.53, 0.11, 0.31)));

	vec2 map_n = texture(normal_tex, tc).rg;
	vec2 map_s = texture(surface_tex, tc).rg;
	vec3 tex = texture(albedo_tex, tc).rgb;
	// Local mean of the tile: lowering the contrast against it takes the wood-like streaks out.
	vec3 mean = textureLod(albedo_tex, tc, 5.5).rgb;
	vec3 nz_big = texture(noise_tex, st * 0.061 + face_seed).rgb;
	vec3 nz_fine = vec3(texture(noise_tex, st * vec2(0.43, 0.43) + face_seed * 1.7).r,
			texture(noise_tex, st * 0.29 + face_seed * 2.3).g,
			texture(noise_tex, st * 0.9 + face_seed * 3.1).b);
	float chip_noise = texture(noise_tex, st * 0.55 + face_seed * 0.9).a;

	// --- edges -------------------------------------------------------------------
	float cham = max(v_flags - float(flags), 0.0);   // width of the real chamfer the mesher cut
	bool bevel_face = (flags & 4096) != 0;          // this face IS a chamfer or a plate wall
	vec4 dist = vec4(l.x, 1.0 - l.x, l.y, 1.0 - l.y);
	vec2 bend = vec2(0.0);
	float convex_wear = 0.0;
	float convex_tip = 0.0;
	float concave = 0.0;
	float seam = 0.0;
	// The nearest border to anything but the same block (where a machine has its frame): distance, side, pixel size.
	float frame_d = 10.0;
	vec2 frame_dir = vec2(0.0);
	float frame_px = max(px.x, px.y);
	float near = near_fade(max(px.x, px.y), 0.05);
	for (int e = 0; e < 4; e++) {
		int t = (flags >> (e * 3)) & 7;
		float d = dist[e];
		float p = e < 2 ? px.x : px.y;
		vec2 dir = e == 0 ? vec2(-1.0, 0.0) : (e == 1 ? vec2(1.0, 0.0) : (e == 2 ? vec2(0.0, -1.0) : vec2(0.0, 1.0)));
		if (t != 0 && t != 5) {
			float dd = t == 4 ? max(d - cham, 0.0) : d;
			if (dd < frame_d) {
				frame_d = dd;
				frame_dir = dir;
				frame_px = p;
			}
		}
		if (t == 4) {
			// Geometry already turns the corner: only the worn crease where face and chamfer meet.
			float dd = max(d - cham, 0.0);
			convex_wear = max(convex_wear, clamp(1.0 - dd / (wear_width * 0.8), 0.0, 1.0));
			convex_tip = max(convex_tip, line_cov(dd, 0.018, p));
		} else if (t == 2) {
			float w = edge.w;
			float we = max(w, p * 1.1);
			float x = clamp(1.0 - d / we, 0.0, 1.0);
			bend += dir * (x / sqrt(2.0 - x * x)) * clamp(w / we * 1.25, 0.0, 1.0) * bevel_strength;
			convex_wear = max(convex_wear, clamp(1.0 - d / wear_width, 0.0, 1.0));
			convex_tip = max(convex_tip, line_cov(d, w * 0.33, p));
		} else if (t == 3) {
			float w = edge.w * 1.6;
			float we = max(w, p);
			float x = clamp(1.0 - d / we, 0.0, 1.0);
			bend -= dir * x * 0.55 * clamp(w / we, 0.0, 1.0) * bevel_strength;
			concave = max(concave, clamp(1.0 - d / dirt_width, 0.0, 1.0));
			seam = max(seam, line_cov(d, seam_width, p) * edge.z);
		} else if (t != 5) {
			float s = edge.z * (t == 1 ? 1.0 : 0.72);
			float w = 0.055;
			float we = max(w, p);
			float x = clamp(1.0 - d / we, 0.0, 1.0);
			bend += dir * x * 0.62 * s * clamp(w / we, 0.0, 1.0) * bevel_strength;
			seam = max(seam, line_cov(d, seam_width, p) * s);
		}
	}

	if (bevel_face) {
		convex_wear = max(convex_wear, 0.5);
		convex_tip = max(convex_tip, 0.25);
	}

	// --- base surface ------------------------------------------------------------
	float sat_mask = map_s.g;
	float pale = smoothstep(0.30, 0.60, dot(mean, LUMA));
	Surf s = tile_surface(tex, mean, sat_mask, surf, tnt, kind == 2);
	// The kit's gain tints the tile only: the floor, the frames and the worn edges stay what they are, so a dark kit keeps
	// its steel and a kit with a huge gain does not burn out.
	s.base *= albedo_gain * albedo_tint;
	gunmetal_floor(s);
	if (painted) {
		vec3 tile = s.base;
		lacquer(s, paint, tex, mean);
		// The coloured lines of a tile show through the paint as in the plain look (on Lumen stations they are all the colour there is).
		s.base = mix(s.base, max(s.base, min(tile * paint, vec3(0.6))), sat_mask);
	}

	// --- plates -------------------------------------------------------------------
	// Every block differs a little (so single blocks stay readable while building); the tone and finish that show from
	// afar belong to plates of several blocks, so a deck does not turn into a checkerboard.
	// Applied after the brightness ceiling, which would flatten it on white and cream hulls.
	float tone = 1.0;
	if (kind == 0) {
		float id = fract(face_seed.x * 5.3);
		float group_fade = clamp(2.0 - max(px.x, px.y), 0.0, 1.0);
		// A piece is one plate of its own: no tone per block, no plate groups and grooves across it.
		if (piece == 1) {
			float block_fade = clamp(1.6 - max(px.x, px.y) * 2.0, 0.0, 1.0);
			s.base *= 1.0 + (hash12(cell + face_seed * 57.0) - 0.5) * 0.04 * block_fade;
			vec2 size = big ? vec2(5.0, 3.0) : vec2(3.0, 2.0);
			vec2 pos = v_tex.xy + floor(face_seed * 37.0);
			float row = floor(pos.y / size.y);
			pos.x += floor(hash12(vec2(row, plane)) * size.x);
			id = hash12(vec2(floor(pos.x / size.x), row) + face_seed * 31.0);
			tone += (id - 0.5) * (big ? 0.40 : 0.08) * group_fade;
			s.rough += (fract(id * 7.3) - 0.5) * (big ? 0.20 : 0.07) * group_fade;
			// Grooves between the plates.
			vec2 m = mod(pos, size);
			vec2 gd = min(m, size - m);
			float gw = big ? 0.045 : 0.022;
			float groove = bevel_face ? 0.0 : max(line_cov(gd.x, gw, px.x), line_cov(gd.y, gw, px.y));
			if (!bevel_face) {
				vec2 slope = clamp(1.0 - gd / 0.1, 0.0, 1.0) * clamp(0.1 / px - 0.5, 0.0, 1.0);
				bend += sign(m - size * 0.5) * slope * 0.3 * bevel_strength;
			}
			s.base *= 1.0 - groove * 0.5;
			s.rough = mix(s.rough, 0.75, groove);
		}
		if (big) {
			// Some plate groups are bare gunmetal or replaced; wide blotches, hatches, and streaks down the walls.
			if (!painted && piece == 1) {
				float bare = step(0.83, fract(id * 5.7)) * group_fade;
				s.base = mix(s.base, bare_metal * 0.17 * (0.8 + 0.4 * nz_big.g), bare * 0.9);
				s.metal = mix(s.metal, 0.75, bare);
				s.rough = mix(s.rough, 0.36, bare);
			}
			// White and cream hulls are weathered coating, not fresh gloss: they would read as plastic.
			tone *= mix(1.0, 0.76, painted ? smoothstep(0.35, 0.75, dot(paint, LUMA)) : pale);
			s.coat *= 0.4;
			float patched = piece == 1 ? step(0.86, fract(id * 13.7)) * group_fade : 0.0;
			tone *= 1.0 - patched * 0.22;
			s.rough += patched * 0.12;
			vec3 op = v_obj / voxel_size;
			float blotch = texture(noise_tex, vec2(op.x + op.z * 0.7, op.y + op.z * 0.4) * 0.011 + face_seed).g;
			tone *= 0.70 + 0.55 * smoothstep(0.25, 0.75, blotch);
			// Placed by the face plane, not by v_face: form faces do not span one block.
			if (piece == 1 && hash12(floor(v_tex.xy) + face_seed * 11.0) > 0.94 && !bevel_face) {
				// A louvred service hatch in the middle of the block.
				vec2 c = abs(fract(v_tex.xy) - 0.5);
				float hatch_fade = clamp(0.2 / max(px.x, px.y) - 1.0, 0.0, 1.0);
				float hatch = clamp((0.34 - c.x) / px.x + 0.5, 0.0, 1.0) * clamp((0.22 - c.y) / px.y + 0.5, 0.0, 1.0) * hatch_fade;
				float louvre = mix(0.5, smoothstep(-0.5, 0.5, sin(v_tex.y * 56.5)), clamp(0.05 / px.y - 0.6, 0.0, 1.0));
				s.base = mix(s.base, vec3(0.02 + 0.06 * louvre), hatch);
				s.metal = mix(s.metal, 0.6, hatch);
				s.rough = mix(s.rough, 0.45, hatch);
			}
			if (abs(v_onrm.y) < 0.5) {
				float across = dot(op, vec3(v_onrm.z, 0.0, -v_onrm.x));
				float run = texture(noise_tex, vec2(across * 0.09, op.y * 0.006) + face_seed * 1.3).g;
				float streak = smoothstep(0.50, 0.78, run) * (0.3 + 0.7 * smoothstep(0.35, 0.7, nz_big.g));
				tone *= 1.0 - streak * 0.4;
				s.rough += streak * 0.2;
			}
		}
		// Brushed: streaks in one of the two face directions, one direction per plate group. Fades out before it gets
		// smaller than a pixel.
		float brush_fade = clamp(0.06 / max(px.x, px.y) - 0.6, 0.0, 1.0);
		vec2 buv = fract(id * 3.1) > 0.5 ? st : st.yx;
		float br = (texture(noise_tex, buv * vec2(0.02, 0.2) + face_seed * 4.7).b - 0.5) * brush_fade;
		s.rough += br * 0.16;
		s.base *= 1.0 + br * 0.10;
	}
	if (kind == 0 || kind == 3 || kind == 4) {
		scuffs(s, nz_big, nz_fine);
	}
	if (kind == 2) {
		// Veins and patches wider than a block break the repetition of the rock tile; broken edges are lighter.
		vec3 op = v_obj / voxel_size;
		float wide = texture(noise_tex, op.xy * 0.019 + op.z * 0.013).g;
		float mid = texture(noise_tex, op.zy * 0.047 + op.x * 0.021).g;
		s.base *= mix(vec3(0.58, 0.57, 0.60), vec3(1.30, 1.20, 1.08), smoothstep(0.32, 0.68, wide)) * (0.75 + 0.5 * mid);
		s.base *= 1.0 + convex_wear * 0.35;
	}
	cavities(s, map_s.r);

	// --- machines -------------------------------------------------------------------
	// Modules: a metal frame with bolts round the whole machine, ribbed steel or the tile's containers behind it, worn paint.
	float frame = 0.0;
	if (kind == 4) {
		float fw = 0.14;
		frame = bevel_face ? 1.0 : line_cov(frame_d, fw, frame_px);
		float lip = bevel_face ? 0.0 : clamp(line_cov(frame_d, fw + 0.06, frame_px) - frame, 0.0, 1.0);
		// Ribs on the bare steel only (a dark gap with a lit edge above it): the coloured parts keep their tile readable.
		bool side_u = abs(v_up_u) > 0.5;
		float up = side_u ? v_tex.x * sign(v_up_u) : v_tex.y * (v_up_v < -0.5 ? -1.0 : 1.0);
		float up_px = side_u ? px.x : px.y;
		float bare_area = 1.0 - smoothstep(0.08, 0.22, textureLod(surface_tex, tc, 6.0).g);
		float rib_fade = clamp(0.05 / up_px - 0.8, 0.0, 1.0) * bare_area * (1.0 - frame) * (bevel_face ? 0.0 : 1.0);
		float at = fract(up * 4.0) * 0.25;
		float gap = line_cov(abs(at - 0.07), 0.022, up_px) * rib_fade;
		float lit_edge = line_cov(abs(at - 0.11), 0.012, up_px) * rib_fade;
		s.base *= 1.0 - gap * 0.8;
		s.base = mix(s.base, bare_metal * 0.30, lit_edge * 0.7);
		s.rough = mix(s.rough, 0.3, lit_edge);
		s.base *= mix(0.6, 1.0, smoothstep(fw, fw + 0.14, frame_d));
		s.base = mix(s.base, vec3(dot(s.base, LUMA)), sat_mask * 0.15) * (1.0 + sat_mask * 0.2);
		float flake = smoothstep(0.66, 0.70, chip_noise * 0.7 + nz_fine.y * 0.3) * sat_mask;
		s.base = mix(s.base, vec3(0.05), flake);
		s.coat *= 1.0 - flake;

		frame *= bevel_face ? 1.0 : mix(0.5, 1.0, near);
		s.base = mix(s.base, bare_metal * 0.27 * (0.85 + 0.3 * nz_fine.z), frame);
		s.metal = mix(s.metal, 0.85, frame);
		s.rough = mix(s.rough, 0.34 + (nz_big.g - 0.5) * 0.2, frame);
		s.coat *= 1.0 - frame;
		float along = abs(frame_dir.x) > 0.5 ? v_tex.y : v_tex.x;
		float bolt = bevel_face ? 0.0 : line_cov(length(vec2(frame_d - fw * 0.5, (fract(along * 2.0) - 0.5) * 0.5)), 0.033, max(px.x, px.y)) * near;
		s.base = mix(s.base, bare_metal * 0.75, bolt);
		s.rough = mix(s.rough, 0.25, bolt);
		lip *= near;
		s.base *= 1.0 - lip * 0.7;
		bend -= frame_dir * lip * 0.6 * bevel_strength;
	}

	// --- edge wear: paint and tarnish come off the outer edges ------------------
	if (edge.y > 0.0 && convex_wear > 0.0) {
		float n = chip_noise * 0.65 + nz_fine.y * 0.35;
		float wear = smoothstep(0.62, 0.70, n + convex_wear * convex_wear * 0.34 - 0.08) * smoothstep(0.0, 0.25, convex_wear) * edge.y * wear_amount;
		wear *= mix(0.3, 1.0, near);
		float tip = convex_tip * edge.y * wear_amount * (0.55 + 0.6 * nz_fine.y) * (1.0 - pale * 0.6) * near;
		edge_wear(s, wear, tip, nz_fine.z, painted ? 0.95 : 0.8);
	}

	// --- dirt in inner corners -----------------------------------------------------------
	float occl = clamp((1.0 - v_ao) * 1.4, 0.0, 1.0);
	float dirt = clamp(concave * concave * 0.95 + occl * 0.45, 0.0, 1.0) * clamp(0.35 + 1.5 * (nz_big.g * 0.55 + nz_fine.y * 0.55 - 0.3), 0.15, 1.0);
	grime(s, kind == 1 && canopy ? 0.0 : dirt * dirt_amount);

	// Far away the rounded edges flatten: a highlight a fraction of a pixel wide only flickers.
	bend *= mix(0.1, 1.0, near);

	// --- seam line ------------------------------------------------------------------
	seam *= 1.0 - frame;
	s.base *= 1.0 - seam * 0.8;
	s.rough = mix(s.rough, 0.8, seam);
	s.metal *= 1.0 - seam * 0.7;

	// --- normal -------------------------------------------------------------------
	// Tiles whose contrast is turned down (the wooden-looking hull) get less relief too.
	vec2 nm = (map_n * 2.0 - 1.0) * normal_map_strength * surf.w * (1.0 - frame);
	float spec = 0.5;
	vec3 emis = vec3(0.0);
	float alpha_emit = 1.0;

	// --- glass --------------------------------------------------------------------
	if (kind == 1 && canopy) {
		// One body of glass over all its blocks: slim frames where it turns a chamfered edge and where it ends.
		float frame_cov = 0.0;
		float inset = 0.0;
		for (int e = 0; e < 4; e++) {
			int t = (flags >> (e * 3)) & 7;
			if (t == 0 || t == 5 || bevel_face) {
				continue;
			}
			float p = e < 2 ? px.x : px.y;
			float w = t == 4 ? 0.035 : 0.065;
			float d = t == 4 ? max(dist[e] - cham, 0.0) : dist[e];
			frame_cov = max(frame_cov, line_cov(d, w, p));
			inset = max(inset, line_cov(d, w + 0.025, p));
		}
		float pane = 1.0 - inset;
		vec3 frame_col = painted ? paint * 0.4 : bare_metal * 0.45 * (0.85 + 0.3 * nz_fine.z);
		s.base = mix(vec3(0.0025, 0.0065, 0.0095), frame_col, frame_cov);
		s.base = mix(s.base, vec3(0.002), clamp(inset - frame_cov, 0.0, 1.0));
		s.metal = mix(0.0, 0.85, frame_cov);
		s.rough = mix(0.06, 0.32, frame_cov);
		s.coat = 0.25 * pane;
		spec = 0.35;
		nm *= 0.0;
		// A slow swell of the glazing bends the reflection, so it does not jump from face to face.
		vec3 op = v_obj / voxel_size;
		vec2 wob = vec2(texture(noise_tex, op.xz * 0.045).g, texture(noise_tex, op.zy * 0.04 + 0.5).g) - 0.5;
		bend = bend * (1.0 - pane) + wob * (bevel_face ? 0.05 : 0.15) * pane;
		vec3 face_n = normalize(normalize(NORMAL) + normalize(v_udir) * bend.x + normalize(v_vdir) * bend.y);
		float ndv = clamp(dot(face_n, VIEW), 0.0, 1.0);
		float fres = pow(1.0 - ndv, 3.0);
		vec3 sky = canopy_sky(mat3(INV_VIEW_MATRIX) * reflect(-VIEW, face_n));
		vec3 tint = mix(canopy_coat, vec3(1.0), fres);
		// The chamfers are the curved rim of the glazing: they catch a highlight from any side.
		float mirror = bevel_face ? 0.09 + 1.3 * fres : 0.03 + 1.1 * fres;
		emis = sky * tint * mirror * pane;
		float px_pane = max(px.x, px.y);
		emis += canopy_inside(op, normalize(v_ray), v_onrm, px_pane) * (1.0 - fres) * (bevel_face ? 0.35 : 1.0) * pane;
	} else if (kind == 1) {
		// The window is built here, not taken from the tile: a frame where the glass ends and a thin mullion between its blocks.
		// A piece is one pane with one room: `pane_at` runs over its whole side (its panel is 1 tile cell, Pieces.TILE_CELLS).
		vec2 pane_at = l;
		vec2 room_at = floor(cell / vec2(2.0, 2.0));
		if (piece > 1) {
			vec2 k = floor(v_tex.xy * float(piece) - l + 0.5);
			pane_at = (mod(k, float(piece)) + l) / float(piece);
			room_at = floor(k / float(piece));
		}
		float frame_cov = 0.0;
		float inset = 0.0;
		for (int e = 0; e < 4; e++) {
			int t = (flags >> (e * 3)) & 7;
			if (t == 5) {
				continue;
			}
			float p = e < 2 ? px.x : px.y;
			float w = t == 0 ? 0.028 : 0.12;
			float d = dist[e];
			if (t == 4) {
				d = max(d - cham, 0.0);
				w *= 0.45;
			}
			frame_cov = max(frame_cov, line_cov(d, w, p));
			inset = max(inset, line_cov(d, w + 0.03, p));
		}
		if (bevel_face) {
			frame_cov = 1.0;
			inset = 1.0;
		}
		float pane = 1.0 - inset;
		float lip = clamp(inset - frame_cov, 0.0, 1.0);
		vec3 frame_col = painted ? paint * 0.4 : bare_metal * 0.22 * (0.8 + 0.4 * nz_fine.z);
		s.base = mix(vec3(0.004, 0.006, 0.009), frame_col, frame_cov);
		s.base = mix(s.base, vec3(0.004), lip);
		s.metal = mix(0.0, 0.85, frame_cov);
		s.rough = mix(0.035 + 0.05 * smoothstep(0.55, 0.8, nz_big.g), 0.34, frame_cov);
		s.coat = pane;
		spec = 1.0;
		nm *= 0.0;
		// A slightly domed pane: the reflection moves across it.
		bend = bend * (1.0 - pane) + (pane_at - 0.5) * 0.16 * pane;
		// Interior mapping: a small room behind the pane.
		vec3 ray = normalize(VERTEX);
		vec3 nv0 = normalize(NORMAL);
		vec3 rd = vec3(dot(ray, normalize(v_udir)), dot(ray, normalize(v_vdir)), max(-dot(ray, nv0), 0.02));
		float depth = 0.85;
		float tx = (step(0.0, rd.x) - pane_at.x) / (abs(rd.x) < 1e-4 ? 1e-4 : rd.x);
		float ty = (step(0.0, rd.y) - pane_at.y) / (abs(rd.y) < 1e-4 ? 1e-4 : rd.y);
		float tz = depth / rd.z;
		float th = min(min(tx, ty), tz);
		vec3 hit = vec3(pane_at, 0.0) + rd * th;
		float deep = clamp(hit.z / depth, 0.0, 1.0);
		float room = hash12(room_at + face_seed * 13.0);
		float lit = step(1.0 - window_lit_share, room);
		vec3 lamp = fract(room * 17.0) < 0.6 ? vec3(1.0, 0.66, 0.34) : vec3(0.36, 0.76, 1.0);
		// Height inside the room along the object's up axis (walls); floors and roofs take v.
		float up = abs(v_up_u) > 0.5 ? (v_up_u > 0.0 ? hit.x : 1.0 - hit.x) : (abs(v_up_v) > 0.5 && v_up_v < 0.0 ? 1.0 - hit.y : hit.y);
		float across = abs(v_up_u) > 0.5 ? hit.y : hit.x;
		float shade;
		// The small things of a room fade before they get smaller than a pixel.
		float detail_fade = clamp(0.08 / max(px.x, px.y) - 0.4, 0.0, 1.0);
		if (tz <= th + 1e-4) {
			// Back wall: a console with small lights, dark at the floor.
			shade = 0.12 + 0.30 * smoothstep(0.15, 0.95, up);
			shade *= 1.0 - 0.75 * step(up, 0.34) * step(abs(fract(across + room * 3.0) - 0.5), 0.34);
			vec2 dots = floor(vec2(across * 9.0, up * 9.0));
			shade += step(0.86, hash12(dots + room * 40.0)) * step(0.3, up) * step(up, 0.46) * 1.6 * detail_fade;
		} else {
			shade = mix(0.05, 0.42, smoothstep(0.0, 1.0, up)) * (1.0 - 0.6 * deep);
		}
		shade += smoothstep(0.90, 0.95, up) * smoothstep(0.2, 0.3, deep) * smoothstep(0.85, 0.7, deep) * 1.9;
		float fres = pow(1.0 - rd.z, 3.0);
		emis += lamp * shade * mix(0.035, 0.85 + 0.5 * fract(room * 7.0), lit) * window_energy * pane * (1.0 - fres);
	}

	vec2 bent = bend + nm * (kind == 1 ? 0.0 : 1.0);
	NORMAL = normalize(normalize(NORMAL) + normalize(v_udir) * bent.x + normalize(v_vdir) * bent.y);

	vec3 albedo = s.base * COLOR.a * 1.25;
	if (!painted && kind != 1) {
		albedo = soft_ceiling(albedo);
	}
	ALBEDO = albedo * tone;
	METALLIC = clamp(s.metal, 0.0, 1.0);
	ROUGHNESS = clamp(s.rough, 0.03, 1.0);
	SPECULAR = spec;
	CLEARCOAT = s.coat * 0.6;
	CLEARCOAT_ROUGHNESS = 0.24;
	AO = mix(1.0, v_ao, 0.8) * (1.0 - concave * concave * 0.45 * (kind == 2 ? 0.3 : 1.0));
	AO_LIGHT_AFFECT = 0.25;

	float mask = texture(emit_tex, tc).r;
	vec3 glow = painted ? paint * paint_emission_gain : glow_by_layer[li];
	mask *= kind == 1 ? 0.0 : 1.0 - frame;
	EMISSION = emis + mask * glow * (UV.x + UV.y * engine) * emission_energy;
}
