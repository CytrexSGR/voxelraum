shader_type sky;
// Space sky: the generated panorama (nebula band, dark planet) as base, the sharp procedural stars on
// top, a hot sun disc with glare in `sun_dir` (set from the DirectionalLight in main.gd). No TIME, static.

uniform sampler2D panorama : source_color, filter_linear_mipmap, repeat_enable;
uniform float panorama_gain = 2.2;
uniform float panorama_yaw = 0.0;
// Per system (src/look/system_sky.gd): a colour over the panorama, its hues turned (turns), how many stars.
uniform vec3 panorama_tint : source_color = vec3(1.0);
uniform float panorama_hue = 0.0;
uniform float star_density = 1.0;
uniform vec3 sun_dir = vec3(0.4, 0.5, 0.75);
uniform vec3 sun_color : source_color = vec3(1.0, 0.92, 0.78);
uniform float sun_size = 0.018;
uniform float sun_glare = 1.0;

uniform vec3 nebula_color_a : source_color = vec3(0.10, 0.22, 0.55);
uniform vec3 nebula_color_b : source_color = vec3(0.45, 0.12, 0.38);
uniform float nebula_strength = 0.0;
uniform vec3 band_normal = vec3(0.35, 0.80, 0.48);
uniform float star_gain = 1.6;

// With `rig_light` the radiance map (ambient light and reflections) sees a light rig instead of the dark sky, and `haze`
// shows a faint nebula in the directions of its two coloured lobes. Both off: the plain look (src/look/light_rig.gd).
uniform bool rig_light = false;
uniform vec3 rig_top : source_color = vec3(0.30, 0.42, 0.72);
uniform vec3 rig_bottom : source_color = vec3(0.25, 0.23, 0.24);
uniform vec3 rig_lobe_a : source_color = vec3(0.12, 0.45, 0.58);
uniform vec3 rig_lobe_b : source_color = vec3(0.30, 0.23, 0.36);
uniform float haze = 0.0;

float hash13(vec3 p) {
	p = fract(p * 0.1031);
	p += dot(p, p.zyx + 31.32);
	return fract((p.x + p.y) * p.z);
}

vec3 hash33(vec3 p) {
	return vec3(hash13(p), hash13(p + 17.7), hash13(p + 41.3));
}

float vnoise(vec3 p) {
	vec3 i = floor(p);
	vec3 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	float a = mix(mix(hash13(i), hash13(i + vec3(1.0, 0.0, 0.0)), f.x),
			mix(hash13(i + vec3(0.0, 1.0, 0.0)), hash13(i + vec3(1.0, 1.0, 0.0)), f.x), f.y);
	float b = mix(mix(hash13(i + vec3(0.0, 0.0, 1.0)), hash13(i + vec3(1.0, 0.0, 1.0)), f.x),
			mix(hash13(i + vec3(0.0, 1.0, 1.0)), hash13(i + vec3(1.0, 1.0, 1.0)), f.x), f.y);
	return mix(a, b, f.z);
}

float fbm(vec3 p) {
	float v = 0.0;
	float a = 0.5;
	for (int k = 0; k < 4; k++) {
		v += a * vnoise(p);
		p = p * 2.03 + 11.7;
		a *= 0.5;
	}
	return v;
}

// One star layer: a cube grid, a few cells hold a star with jittered position.
vec3 stars(vec3 dir, float scale, float density, float radius, float seed) {
	vec3 p = dir * scale + seed;
	vec3 cell = floor(p);
	vec3 h = hash33(cell);
	if (h.x > density) {
		return vec3(0.0);
	}
	vec3 pos = cell + 0.5 + (hash33(cell + 7.3) - 0.5) * 0.5;
	float d = length(p - pos);
	float s = smoothstep(radius, 0.0, d);
	float bright = 0.5 + 0.5 * h.y;
	vec3 tint = mix(vec3(0.65, 0.78, 1.0), vec3(1.0, 0.82, 0.62), h.z);
	return tint * s * s * bright;
}

// Soft round panel of light around `c`, `tight` = how small.
float lobe(vec3 dir, vec3 c, float tight) {
	return pow(max(dot(dir, normalize(c)), 0.0), tight);
}

// What the hull sees around itself: cool above, warm bounce below, two nebula lobes opposite the sun,
// a warm card near the sun and a narrow strip for a highlight. No sun disc (the DirectionalLight does that).
vec3 rig(vec3 dir) {
	vec3 sd = normalize(sun_dir);
	vec3 side = normalize(cross(sd, vec3(0.0, 1.0, 0.0)) + vec3(1e-5, 0.0, 0.0));
	vec3 col = mix(rig_bottom * 0.35, rig_top * 0.38, smoothstep(-0.6, 0.7, dir.y));
	col += rig_lobe_a * lobe(dir, -sd + side * 0.9 + vec3(0.0, 0.2, 0.0), 3.0) * 1.3;
	col += rig_lobe_b * lobe(dir, -sd - side * 1.1 - vec3(0.0, 0.25, 0.0), 3.0) * 0.9;
	col += sun_color * lobe(dir, sd, 6.0) * 0.7;
	col += vec3(0.75, 0.85, 1.0) * lobe(dir, vec3(-sd.x, 0.9, -sd.z), 14.0) * 0.8;
	float strip = exp(-pow((dir.y - 0.12) * 9.0, 2.0)) * smoothstep(0.0, 0.8, dot(dir, -side));
	col += vec3(0.5, 0.65, 0.9) * strip * 0.6;
	return col;
}

vec3 space(vec3 dir) {
	vec3 col = vec3(0.002, 0.003, 0.006);

	// Equirectangular panorama.
	float lon = atan(dir.x, -dir.z) / TAU + 0.5 + panorama_yaw;
	float lat = acos(clamp(dir.y, -1.0, 1.0)) / PI;
	vec3 pan = texture(panorama, vec2(lon, lat)).rgb;
	// turned around the grey axis: brightness stays, the hue moves
	const vec3 GREY = vec3(0.57735);
	float turn = panorama_hue * TAU;
	pan = pan * cos(turn) + cross(GREY, pan) * sin(turn) + GREY * dot(GREY, pan) * (1.0 - cos(turn));
	col += max(pan, vec3(0.0)) * panorama_tint * panorama_gain;

	// Nebula band around a plane through the centre.
	vec3 n = normalize(band_normal);
	float across = dot(dir, n);
	float band = exp(-across * across * 14.0);
	float cloud = fbm(dir * 3.2);
	float mixer = fbm(dir * 1.7 + 5.0);
	vec3 neb = mix(nebula_color_a, nebula_color_b, smoothstep(0.3, 0.7, mixer));
	col += neb * band * smoothstep(0.25, 0.85, cloud) * nebula_strength;

	// Stars: small and dense, large and rare. Denser inside the band.
	vec3 st = stars(dir, 70.0, (0.10 + 0.08 * band) * star_density, 0.20, 0.0);
	st += stars(dir, 28.0, 0.07 * star_density, 0.22, 3.1) * 1.4;
	col += st * star_gain;

	// Sun: small hot disc, tight halo and a long soft glare.
	vec3 sd = normalize(sun_dir);
	float c = clamp(dot(dir, sd), -1.0, 1.0);
	float ang = acos(c);
	float disc = smoothstep(sun_size, sun_size * 0.6, ang);
	float halo = exp(-ang * 40.0) * 0.8 + exp(-ang * 9.0) * 0.12 + exp(-ang * 3.0) * 0.008;
	col += sun_color * (disc * 40.0 + halo * 3.0 * sun_glare);

	if (haze > 0.0) {
		vec3 side = normalize(cross(sd, vec3(0.0, 1.0, 0.0)) + vec3(1e-5, 0.0, 0.0));
		float a = lobe(dir, -sd + side * 0.9 + vec3(0.0, 0.2, 0.0), 5.0);
		float b = lobe(dir, -sd - side * 1.1 - vec3(0.0, 0.25, 0.0), 5.0);
		float cl = smoothstep(0.35, 0.85, fbm(dir * 3.5 + 2.0));
		float wisp = fbm(dir * 9.0);
		col += (rig_lobe_a * a + rig_lobe_b * b) * cl * (0.4 + wisp) * haze;
	}
	return col;
}

void sky() {
	vec3 dir = normalize(EYEDIR);
	if (rig_light && AT_CUBEMAP_PASS) {
		COLOR = rig(dir);
	} else {
		COLOR = space(dir);
	}
}
