// One instance per cell of an edit (build_weld.gd): where the cells are and when the wave reaches each of them. The cells of
// a large piece share one time, one border and one size.
uniform sampler2D cells : filter_nearest;   // RGB = body-local centre, 256 to a row
uniform sampler2D rots : filter_nearest;    // R = piece code, one texel per cell like `cells`
uniform sampler2D shapes : filter_nearest;  // by piece code: RGB = the cell from its piece's middle in cells, A = per side
uniform int count = 0;
uniform float cell = 1.0;                   // metres
uniform vec3 from = vec3(0.0);              // where the wave starts, body-local
uniform float per_cell = 0.05;              // seconds of delay per cell of distance
uniform float wave_max = 0.48;
uniform float age = 0.0;                    // seconds since the edit

varying vec3 v_obj;
varying vec3 v_nrm;
varying flat float v_time;                  // seconds since the wave reached this cell
varying flat vec3 v_cell;
varying flat vec4 v_shape;                  // as in `shapes`; a single block: 0, 0, 0, 1

// Body-local centre of instance `id`, its `shape` and, in `time`, the seconds since the wave reached its piece. Spare
// instances sit on cell 0.
vec3 cell_centre(int id, out vec4 shape, out float time) {
	int i = id < count ? id : 0;
	ivec2 at = ivec2(i % 256, i / 256);
	vec3 centre = texelFetch(cells, at, 0).xyz;
	shape = texelFetch(shapes, ivec2(int(texelFetch(rots, at, 0).r * 255.0 + 0.5), 0), 0);
	time = age - min(distance(centre - shape.xyz * cell, from) / cell * per_cell, wave_max);
	return centre;
}

// Distance to the border of the piece's face, in cells.
float border() {
	vec3 an = abs(v_nrm);
	vec3 p = v_obj + v_shape.xyz;
	vec2 uv = an.x > 0.5 ? p.zy : (an.y > 0.5 ? p.xz : p.xy);
	return 0.5 * v_shape.a - max(abs(uv.x), abs(uv.y));
}
