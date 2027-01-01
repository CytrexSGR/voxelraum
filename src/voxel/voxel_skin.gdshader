shader_type spatial;
// The fine skin of a ship (HullSkin): the flat vertex format of voxel.gdshader, and a painted cell looks like the
// lacquer of src/look (surface_common.gdshaderinc, lacquer()), so the skin and the hull under it agree when one takes
// over from the other. A dark paint is black metal with a sheen, not a hole. Unpainted cells keep the kit's tile.

uniform sampler2DArray albedo_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray emit_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform float voxels_per_tile = 4.0;
uniform float albedo_gain = 1.0;
uniform vec3 albedo_tint = vec3(1.0);
uniform float emission_energy = 2.5;
uniform float paint_emission_gain = 1.6;
uniform float roughness_value = 0.75;
uniform float specular_value = 0.35;
uniform vec3 glow_by_layer[160];
// How worn the paint is (FactionKit.skin_weather): muted, darker, every cell a little different, the tile showing through.
uniform float weather = 0.0;
instance uniform float engine = 0.0;

varying vec3 v_tex;

void vertex() {
	v_tex = CUSTOM0.xyz;
}

void fragment() {
	float layer = floor(v_tex.z + 0.5);
	vec3 tc = vec3(v_tex.xy / voxels_per_tile, layer);
	vec3 alb = texture(albedo_tex, tc).rgb;
	vec3 paint = COLOR.rgb;
	bool painted = (paint.r + paint.g + paint.b) < 2.99;
	if (painted) {
		vec3 mean = textureLod(albedo_tex, tc, 5.5).rgb;
		float relief = clamp(dot(alb, vec3(0.333)) / max(dot(mean, vec3(0.333)), 0.01), 0.55, 1.35);
		float lum = dot(paint, vec3(0.2126, 0.7152, 0.0722));
		float speck = fract(sin(dot(floor(v_tex.xy) + floor(v_tex.z) * 7.3, vec2(12.9898, 78.233))) * 43758.5453) - 0.5;
		vec3 worn = mix(paint, vec3(lum), 0.4 * weather) * (1.0 - 0.45 * weather) * (1.0 + 0.45 * weather * speck);
		float black = 1.0 - smoothstep(0.02, 0.05, lum);
		vec3 base = worn * mix(1.0, relief, mix(0.45, 0.85, weather)) * 0.62;
		// black metal: the dark paint gets a floor that follows the tile's panels, and reflects like gunmetal
		base += vec3(0.022, 0.023, 0.028) * black * relief;
		// a thin darker seam around every cell, so large plates of one colour still read as built from blocks
		vec2 edge = abs(fract(v_tex.xy) - 0.5);
		float seam = smoothstep(0.46, 0.5, max(edge.x, edge.y)) * clamp(1.0 - 3.0 * max(fwidth(v_tex.x), fwidth(v_tex.y)), 0.0, 1.0);
		ALBEDO = base * COLOR.a * 1.25 * (1.0 - 0.3 * seam);
		METALLIC = mix(0.12, 0.6, black);
		ROUGHNESS = mix(0.42, 0.34, black);
		SPECULAR = 0.5;
	} else {
		vec3 bare = alb * COLOR.a * 1.25 * albedo_tint * albedo_gain;
		// as surface.gdshader's soft_ceiling: white kit tiles under a high gain burn out and bloom
		float l = dot(bare, vec3(0.2126, 0.7152, 0.0722));
		ALBEDO = l > 0.36 ? bare * ((0.36 + (l - 0.36) * 0.3) / l) : bare;
		ROUGHNESS = roughness_value;
		SPECULAR = specular_value;
	}
	float mask = texture(emit_tex, tc).r;
	// a painted lamp (glow 1) lights its whole face: rows of small windows and unbroken lines, not a chain of bulbs
	if (painted && UV.x > 0.95) {
		mask = max(mask, 0.3);
	}
	vec3 glow = painted ? paint * paint_emission_gain : glow_by_layer[int(layer)];
	EMISSION = mask * glow * (UV.x + UV.y * engine) * emission_energy;
}
