shader_type spatial;
// Hologram of what the build tool is about to do: the real tile of the block, tinted, with scan lines,
// a sweeping band, bright cell edges with a dark band inside them (readable on bright hull) and a soft pulse.
render_mode unshaded, blend_mix, depth_draw_never, cull_back, shadows_disabled;

uniform sampler2DArray albedo_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray emit_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform float voxels_per_tile = 4.0;
uniform vec4 tint : source_color = vec4(0.22, 0.8, 1.0, 1.0);
uniform float now = 0.0;
uniform float intensity = 1.15;
uniform float fill_alpha = 0.26;
uniform float edge_width = 0.045;
uniform bool box_mode = false;   // a scaled unit box: cell lines come from the scale
uniform float cell = 1.0;        // metres per cell, for box_mode
uniform bool edges = true;       // off for meshes that are not on the cell grid
uniform float presence = 1.0;    // share of the fill shown, the edges stay
uniform bool textured = true;
uniform float cell_offset = 0.5; // 0.5 for meshes centred on the cell, 0 for meshes starting at a corner

varying vec3 v_tex;
varying vec3 v_obj;
varying vec3 v_world;

void vertex() {
	v_tex = CUSTOM0.xyz;
	vec3 s = vec3(length(MODEL_MATRIX[0].xyz), length(MODEL_MATRIX[1].xyz), length(MODEL_MATRIX[2].xyz));
	v_obj = box_mode ? (VERTEX + 0.5) * s / cell : VERTEX + cell_offset;
	v_world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec3 f = abs(fract(v_obj + 0.5) - 0.5);
	float lo = min(f.x, min(f.y, f.z));
	float hi = max(f.x, max(f.y, f.z));
	float d = f.x + f.y + f.z - lo - hi;
	float aa = fwidth(d) * 1.2;
	float edge = edges ? 1.0 - smoothstep(edge_width - aa, edge_width + aa, d) : 0.0;
	float rim = edges ? (1.0 - smoothstep(edge_width * 2.6 - aa, edge_width * 2.6 + aa, d)) * (1.0 - edge) : 0.0;
	float glow = edges ? exp(-d * 13.0) : 0.0;
	vec3 base = vec3(0.14);
	float mask = 0.0;
	if (textured) {
		vec3 tc = vec3(v_tex.xy / voxels_per_tile, floor(v_tex.z + 0.5));
		base = texture(albedo_tex, tc).rgb;
		mask = texture(emit_tex, tc).r;
	}
	float lum = dot(base, vec3(0.299, 0.587, 0.114));
	// slightly slanted planes, so a level top face shows lines instead of blinking as a whole
	float hgt = v_world.y + (v_world.x + v_world.z) * 0.23;
	float line = fract(hgt * 7.0 - now * 1.6);
	float scan = smoothstep(0.1, 0.35, line) * (1.0 - smoothstep(0.55, 0.8, line));
	float band = fract(hgt * 0.42 - now * 0.6) - 0.5;
	float sweep = exp(-band * band * 90.0);
	float fres = pow(1.0 - clamp(dot(NORMAL, VIEW), 0.0, 1.0), 2.0);
	float pulse = 0.86 + 0.14 * sin(now * 5.5);
	// The tile itself stays readable (its own light and dark), only pushed towards the tint.
	vec3 col = textured ? mix(base * 1.7, tint.rgb * (0.03 + lum * 2.6), 0.62) : tint.rgb * 0.22;
	col *= 0.8 + 0.4 * scan;
	col += tint.rgb * (mask * 1.5 + sweep * 0.45 + fres * 0.25 + glow * 0.22);
	col = mix(col, vec3(0.004, 0.008, 0.012), rim * 0.8);
	col = mix(col, tint.rgb * 1.35 + vec3(0.12), edge);
	ALBEDO = col * intensity * pulse;
	float a = (fill_alpha + scan * 0.08 + sweep * 0.14 + fres * 0.12 + glow * 0.12 + mask * 0.3) * presence + edge * 0.75 + rim * 0.45;
	ALPHA = clamp(a, 0.0, 0.96);
}
