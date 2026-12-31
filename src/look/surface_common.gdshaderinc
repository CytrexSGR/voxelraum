// What makes the hull (surface.gdshader) and the kit meshes (surface_kit.gdshader) one material: how a tile becomes metal and
// paint, how edges wear, where dirt sits. The knobs are Surface.KNOBS, the numbers per role Surface.ROLE_MAT:
// role_surf = (metal, roughness, albedo gain, tile contrast), role_tint = (rgb tint, desaturation of the unsaturated parts).

// Baked from the tiles (tools/bake_look_maps.gd): normal x/y, and r = cavity, g = paint mask (saturated pixels).
uniform sampler2DArray normal_tex : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray surface_tex : filter_linear_mipmap_anisotropic, repeat_enable;
// Tileable noise: r = fine scratches, g = blotches, b = grain, a = chips.
uniform sampler2D noise_tex : filter_linear_mipmap_anisotropic, repeat_enable;

uniform float wear_width = 0.16;
uniform float wear_amount = 1.0;
uniform float dirt_amount = 1.0;
uniform float normal_map_strength = 1.0;
// Highest mean brightness (linear) the albedo gain lifts a tile to.
uniform float albedo_ceiling = 0.40;
uniform vec3 bare_metal : source_color = vec3(0.66, 0.69, 0.73);

struct Surf {
	vec3 base;
	float metal;
	float rough;
	float coat;   // clear coat of paint and lacquer
};

const vec3 LUMA = vec3(0.2126, 0.7152, 0.0722);

float hash12(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

// 1 while a pixel is smaller than `fine` (same units as `px`), 0 from twice that: thin, contrasting detail goes before it shimmers.
float near_fade(float px, float fine) {
	return clamp(2.0 - px / fine, 0.0, 1.0);
}

// Coverage of a line of half width w along an edge at distance d, filtered to the pixel size px.
float line_cov(float d, float w, float px) {
	float we = max(w, px * 0.5);
	return clamp((we - d) / max(px, 1e-4) + 0.5, 0.0, 1.0) * clamp(w / we, 0.0, 1.0);
}

// The unpainted surface of a tile: tex at the pixel, mean around it (the far mip), sat = the tile's paint mask.
// `stone` keeps rock and ore as they are.
Surf tile_surface(vec3 tex, vec3 mean, float sat, vec4 role_surf, vec4 role_tint, bool stone) {
	// Lowering the contrast against the local mean takes the wood-like streaks out.
	vec3 base = max(mix(mean, tex, role_surf.w), vec3(0.0));
	base = mix(base, vec3(dot(base, LUMA)), role_tint.a * (1.0 - sat));
	// The gain lifts the dark steel tiles only: white and cream faction tiles would burn out.
	float mean_lum = dot(mean, LUMA);
	float gain = min(role_surf.z, max(albedo_ceiling / max(mean_lum, 0.01), 0.85));
	base *= mix(role_tint.rgb, vec3(1.0), sat) * mix(gain, 1.0, sat);
	Surf s = Surf(base, role_surf.x, role_surf.y, 0.0);
	// A light tile is a coated surface, not bare metal.
	float pale = smoothstep(0.30, 0.60, mean_lum);
	s.metal *= 1.0 - pale * 0.5;
	s.rough = mix(s.rough, 0.42, pale);
	if (!stone) {
		// Saturated tile parts (stripes, accent bars) are paint.
		s.metal = mix(s.metal, 0.0, sat);
		s.rough = mix(s.rough, 0.3, sat);
		s.coat = sat * 0.6;
	}
	return s;
}

// The player's paint: a lacquer over the panel relief.
void lacquer(inout Surf s, vec3 paint, vec3 tex, vec3 mean) {
	float relief = clamp(dot(tex, vec3(0.333)) / max(dot(mean, vec3(0.333)), 0.01), 0.55, 1.35);
	s = Surf(paint * mix(1.0, relief, 0.45) * 0.62, 0.12, 0.42, 0.55);
}

// Large scuffs and fine scratches live mostly in the roughness, so they show in the reflection.
void scuffs(inout Surf s, vec3 nz_big, vec3 nz_fine) {
	s.rough += (nz_big.g - 0.5) * 0.26 + (nz_fine.z - 0.5) * 0.025;
	float scratch = smoothstep(0.66, 0.82, nz_fine.x) * smoothstep(0.45, 0.7, nz_big.r);
	s.rough -= scratch * 0.16;
	s.base *= (1.0 + scratch * 0.18) * (0.88 + 0.24 * nz_big.g);
}

// Grooves and holes of the tile are darker and dull.
void cavities(inout Surf s, float cavity_map) {
	float cav = clamp((0.5 - cavity_map) * 2.0, 0.0, 1.0);
	s.base *= 1.0 - cav * 0.35;
	s.rough += cav * 0.15;
}

// Metal reflects in its own colour: a black tile would be a hole instead of dark gunmetal.
void gunmetal_floor(inout Surf s) {
	s.base += vec3(max(0.045 - dot(s.base, LUMA), 0.0) * step(0.3, s.metal));
}

// Paint and tarnish come off the outer edges. wear = broad and chipped, tip = the bright line on the very edge.
void edge_wear(inout Surf s, float wear, float tip, float grain, float keep) {
	vec3 bare = bare_metal * (0.82 + 0.2 * grain);
	float w = clamp(wear + tip * 0.75, 0.0, 1.0);
	s.base = mix(s.base, bare, w * keep);
	s.metal = mix(s.metal, 0.95, w);
	s.rough = mix(s.rough, 0.28, w);
	s.coat *= 1.0 - w;
}

void grime(inout Surf s, float dirt) {
	s.base *= mix(vec3(1.0), vec3(0.34, 0.30, 0.26), dirt);
	s.rough = mix(s.rough, 0.92, dirt * 0.9);
	s.metal *= 1.0 - dirt * 0.6;
	s.coat *= 1.0 - dirt;
}

// White kit tiles under a white tint burn out to flat plastic: brightness above the knee is compressed.
vec3 soft_ceiling(vec3 albedo) {
	float l = dot(albedo, LUMA);
	return l > 0.36 ? albedo * ((0.36 + (l - 0.36) * 0.3) / l) : albedo;
}
