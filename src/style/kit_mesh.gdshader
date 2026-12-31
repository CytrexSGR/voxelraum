shader_type spatial;
// Kit material for meshes (mounts, props, imported GLBs): triplanar sampling of one role tile of the
// faction's style sheet in object space, so the texture turns with the part. Emission = the tile's glow mask
// times the function colour (Roles.GLOW_COLOUR / kit.emissive). docs/plan-build-2.md decision 3.
// Used by the plain look; with the look on, src/look/surface_kit.gdshader takes its place.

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
uniform float roughness_value = 0.75;
uniform float specular_value = 0.35;
instance uniform float engine = 0.0;

varying vec3 v_pos;
varying vec3 v_nrm;

void vertex() {
	v_pos = VERTEX;
	v_nrm = NORMAL;
}

vec3 tri(sampler2DArray t, vec3 p, vec3 w) {
	vec3 a = texture(t, vec3(p.zy / tile_m, albedo_layer)).rgb;
	vec3 b = texture(t, vec3(p.xz / tile_m, albedo_layer)).rgb;
	vec3 c = texture(t, vec3(p.xy / tile_m, albedo_layer)).rgb;
	return a * w.x + b * w.y + c * w.z;
}

void fragment() {
	vec3 w = pow(abs(v_nrm), vec3(4.0));
	w /= (w.x + w.y + w.z + 1e-5);
	ALBEDO = tri(albedo_tex, v_pos, w) * albedo_tint;
	ROUGHNESS = roughness_value;
	SPECULAR = specular_value;
	float mask = tri(emit_tex, v_pos, w).r;
	EMISSION = glow_colour * clamp(mask + glow_floor, 0.0, 1.0) * (glow_const + glow_engine * engine) * emission_energy;
}
