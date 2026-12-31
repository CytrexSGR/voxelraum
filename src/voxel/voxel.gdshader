shader_type spatial;
// Voxel look. Per vertex: COLOR.rgb = paint colour (white when unpainted), COLOR.a = brightness
// (AO, damage, face shade) / 1.25, UV = glow (x constant, y with engine power),
// CUSTOM0 = (u, v, layer): texture coordinate in voxels on the face plane and the Texture2DArray layer.
// Tiles come from assets/tiles (style sheets, tools/make_tiles.py): one layer per (faction sheet, role).
// The emission texture is a greyscale mask; the glow COLOUR comes from function (glow_by_layer, filled per
// material from Roles.GLOW_COLOUR and the faction kit's emissive) or from the paint colour.

uniform sampler2DArray albedo_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray emit_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
// One tile spans this many voxels (set per material from Tuning "Look").
uniform float voxels_per_tile = 4.0;
uniform float albedo_gain = 1.0;
uniform vec3 albedo_tint = vec3(1.0);
uniform float emission_energy = 2.5;
uniform float paint_emission_gain = 1.6;
uniform float roughness_value = 0.75;
uniform float specular_value = 0.35;
// Linear glow colour per tile layer.
uniform vec3 glow_by_layer[160];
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
	ALBEDO = alb * COLOR.a * 1.25 * paint * albedo_tint * albedo_gain;
	ROUGHNESS = roughness_value;
	SPECULAR = specular_value;
	float mask = texture(emit_tex, tc).r;
	bool painted = (paint.r + paint.g + paint.b) < 2.99;
	vec3 glow = painted ? paint * paint_emission_gain : glow_by_layer[int(layer)];
	EMISSION = mask * glow * (UV.x + UV.y * engine) * emission_energy;
}
