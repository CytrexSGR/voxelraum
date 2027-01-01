shader_type sky;
render_mode disable_fog;
// The sky of the battle film: nebula in layers with dust in front, painted clouds, stars, the sun, and a
// ringed planet traced as a sphere (part of the sky, so no far plane and no depth). No TIME: the picture
// depends only on the uniforms. Every direction is in world space.

uniform sampler2D nebula_tex : filter_linear_mipmap, repeat_enable;
uniform sampler2D surface_tex : source_color, filter_linear_mipmap, repeat_enable;
uniform sampler2D data_tex : filter_linear_mipmap, repeat_enable;
uniform sampler2D ring_tex : filter_linear_mipmap, repeat_disable;
uniform sampler2D plate_a_tex : source_color, filter_linear_mipmap, repeat_disable;
uniform sampler2D plate_b_tex : source_color, filter_linear_mipmap, repeat_disable;

// angle of one pixel, set from the camera
uniform float pixel_angle = 0.0016;

// --- nebula ---
uniform mat3 nebula_basis = mat3(1.0);
uniform vec3 void_color : source_color = vec3(0.02, 0.03, 0.06);
uniform vec3 neb_a : source_color = vec3(0.10, 0.35, 0.55);
uniform vec3 neb_b : source_color = vec3(0.35, 0.16, 0.45);
uniform vec3 neb_hot : source_color = vec3(0.95, 0.72, 0.50);
uniform vec3 neb_wisp : source_color = vec3(0.30, 0.55, 0.70);
uniform float neb_gain = 1.0;
uniform float wisp_gain = 1.0;
uniform float dust_dark = 0.85;
uniform vec3 neb_focus = vec3(-0.5, 0.2, -0.8);
uniform float neb_focus_gain = 0.7;
uniform float star_gain = 1.0;
uniform vec3 star_cloud : source_color = vec3(0.45, 0.50, 0.70);
// painted clouds laid onto the sky around a direction
uniform vec3 plate_a_dir = vec3(0.0, 0.0, -1.0);
uniform float plate_a_half = 0.8;
uniform float plate_a_roll = 0.0;
uniform vec3 plate_a_tint : source_color = vec3(1.0);
uniform float plate_a_gain = 0.0;
uniform float plate_a_sat = 1.0;
uniform vec3 plate_b_dir = vec3(0.0, 0.0, 1.0);
uniform float plate_b_half = 0.8;
uniform float plate_b_roll = 0.0;
uniform vec3 plate_b_tint : source_color = vec3(1.0);
uniform float plate_b_gain = 0.0;
uniform float plate_b_sat = 1.0;

// --- sun ---
uniform vec3 sun_dir = vec3(0.6, 0.5, -0.6);
uniform vec3 sun_color : source_color = vec3(1.0, 0.94, 0.84);
uniform float sun_size = 0.011;
uniform float sun_power = 1.0;

// --- planet ---
uniform vec3 planet_dir = vec3(-0.5, -0.4, -0.75);
uniform float planet_dist = 2.0;      // in planet radii
uniform mat3 planet_basis = mat3(1.0); // world -> texture frame
uniform float planet_gain = 1.0;
uniform float city_gain = 1.0;
uniform vec3 atmo_color : source_color = vec3(0.34, 0.60, 1.0);
uniform vec3 dusk_color : source_color = vec3(1.0, 0.42, 0.16);
uniform float atmo_height = 0.022;
uniform vec3 ring_normal = vec3(0.0, 1.0, 0.0);
uniform float ring_inner = 1.28;
uniform float ring_outer = 2.05;
uniform float ring_opacity = 1.0;
uniform vec3 ring_tint : source_color = vec3(1.0);

// --- events ---
uniform vec3 flash_color : source_color = vec3(1.0, 0.7, 0.4);
uniform float flash = 0.0;
uniform vec3 bolt_dir = vec3(0.0, 0.0, -1.0);
uniform vec3 bolt_color : source_color = vec3(1.0, 0.12, 0.08);
uniform float bolt = 0.0;
uniform float bolt_seed = 0.0;

// --- what the hulls see around themselves (radiance map) ---
uniform vec3 rig_top : source_color = vec3(0.30, 0.42, 0.72);
uniform vec3 rig_bottom : source_color = vec3(0.20, 0.19, 0.22);
uniform vec3 rig_lobe_a : source_color = vec3(0.12, 0.45, 0.58);
uniform vec3 rig_lobe_b : source_color = vec3(0.30, 0.23, 0.36);
uniform vec3 rig_planet : source_color = vec3(0.25, 0.40, 0.65);
uniform float rig_gain = 1.0;

float hash13(vec3 p) {
	p = fract(p * 0.1031);
	p += dot(p, p.zyx + 31.32);
	return fract((p.x + p.y) * p.z);
}

vec3 hash33(vec3 p) {
	p = fract(p * vec3(0.1031, 0.1030, 0.0973));
	p += dot(p, p.yxz + 33.33);
	return fract((p.xxy + p.yxx) * p.zyx);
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

// Octaves fade out before they get finer than the pixels.
float fbm(vec3 p, float px, int octaves) {
	float v = 0.0;
	float a = 0.5;
	float size = px;
	for (int k = 0; k < octaves; k++) {
		float keep = clamp(2.0 - size * 2.5, 0.0, 1.0);
		v += a * mix(0.5, vnoise(p), keep);
		p = p * 2.07 + 11.7;
		size *= 2.07;
		a *= 0.55;
	}
	return v;
}

vec2 equirect(vec3 d) {
	return vec2(atan(d.x, -d.z) / TAU + 0.5, acos(clamp(d.y, -1.0, 1.0)) / PI);
}

float tex_lod(float radians_per_pixel, float width) {
	return max(log2(radians_per_pixel * width / TAU), 0.0);
}

// A painted cloud picture on the tangent plane around `c`, soft at its rim.
vec3 plate(sampler2D tex, vec3 dir, vec3 c, float half_angle, float roll, vec3 tint, float sat, vec3 wobble) {
	c = normalize(c);
	float k = dot(dir, c);
	if (k < 0.25) {
		return vec3(0.0);
	}
	vec3 r = normalize(cross(c, vec3(0.0, 1.0, 0.0)) + vec3(1e-5, 0.0, 0.0));
	vec3 u = cross(r, c);
	vec2 p = vec2(dot(dir + wobble, r), dot(dir + wobble, u)) / k / tan(half_angle);
	float cr = cos(roll);
	float sr = sin(roll);
	p = mat2(vec2(cr, sr), vec2(-sr, cr)) * p;
	float mask = smoothstep(1.0, 0.35, length(p * vec2(1.0, 1.55)));
	if (mask <= 0.0) {
		return vec3(0.0);
	}
	vec2 uv = vec2(p.x * 0.5 + 0.5, 0.5 - p.y * 0.875);
	vec3 col = max(textureLod(tex, uv, tex_lod(pixel_angle, TAU * 672.0 / half_angle)).rgb - 0.012, vec3(0.0));
	float lum = dot(col, vec3(0.3, 0.55, 0.15));
	return mix(vec3(lum), col, sat) * tint * mask;
}

// One layer of stars on a cube grid. A star is never smaller than the pixels, so none of them flickers.
vec3 stars(vec3 dir, float scale, float density, float size, float gain, float spikes, float seed) {
	vec3 p = dir * scale + seed;
	vec3 cell = floor(p);
	vec3 h = hash33(cell);
	if (h.x > density) {
		return vec3(0.0);
	}
	vec3 pos = cell + 0.5 + (hash33(cell + 7.3) - 0.5) * 0.4;
	// distance on the sphere, not in the cell's space
	vec3 to = pos - p;
	to -= dir * dot(to, dir);
	float d = length(to);
	float want = size;
	float r = max(want, pixel_angle * scale * 1.15);
	float s = smoothstep(r, 0.0, d);
	float dim = min((want * want) / (r * r) * 1.8, 1.0);
	float bright = 0.25 + 0.75 * h.y * h.y * h.y;
	vec3 tint = mix(vec3(0.62, 0.76, 1.0), vec3(1.0, 0.78, 0.55), smoothstep(0.25, 0.85, h.z));
	vec3 col = tint * s * s * bright * gain * dim;
	if (spikes > 0.0 && h.y > 0.72) {
		float halo = exp(-d * d / (r * r * 7.0)) * 0.16;
		vec3 ax = normalize(cross(dir, vec3(0.13, 0.99, 0.07)));
		vec3 ay = cross(dir, ax);
		vec2 q = vec2(dot(to, ax), dot(to, ay));
		float thin = pixel_angle * scale * 0.7;
		float ray = exp(-abs(q.y) / thin) * exp(-abs(q.x) * 14.0) + exp(-abs(q.x) / thin) * exp(-abs(q.y) * 14.0);
		float window = smoothstep(0.42, 0.18, d);
		col += tint * (halo + ray * 0.22) * window * gain * spikes * (h.y - 0.72) * 3.5;
	}
	return col;
}

// Nebula, star clouds and dust along `dir`; `veil` comes back as how much the dust hides.
vec3 deep(vec3 dir, float px, out float veil, out float cloud_stars) {
	vec3 d = nebula_basis * dir;
	vec3 w = vec3(vnoise(d * 13.0), vnoise(d * 13.0 + 19.0), vnoise(d * 13.0 + 47.0)) - 0.5;
	vec3 w2 = vec3(vnoise(d * 47.0), vnoise(d * 47.0 + 5.0), vnoise(d * 47.0 + 9.0)) - 0.5;
	vec3 dw = normalize(d + w * 0.035 + w2 * 0.011);
	vec4 t = textureLod(nebula_tex, equirect(dw), tex_lod(px, 2048.0));
	float fine = fbm(dw * 38.0, px * 38.0, 5);
	float grit = fbm(dw * 90.0 + 5.0, px * 90.0, 4);
	float focus = mix(1.0 - neb_focus_gain * 0.40, 1.0 + neb_focus_gain,
			smoothstep(-0.4, 0.95, dot(dir, normalize(neb_focus))));

	float em = t.r * clamp(0.15 + 1.7 * fine, 0.0, 2.0);
	float wi = t.g * clamp(grit * 2.6 - 0.55, 0.0, 1.6);
	float dust = smoothstep(0.08, 0.80, t.b * (0.35 + 1.3 * fine) + (grit - 0.5) * 0.35 * t.b);
	float hue = smoothstep(0.34, 0.66, vnoise(d * 1.7 + 4.0) + (vnoise(d * 4.3) - 0.5) * 0.35);

	vec3 col = mix(neb_a, neb_b, hue) * (em * 0.55 + em * em * 0.55);
	col += neb_hot * smoothstep(0.45, 1.25, em) * em * 0.45;
	col += neb_wisp * wi * 0.40 * wisp_gain;
	// a second sheet of gas behind, turned another way: no part of the sky is plain black
	vec3 d2 = dw.zxy * vec3(-1.0, 1.0, 1.0);
	vec4 t2 = textureLod(nebula_tex, equirect(d2), tex_lod(px, 2048.0));
	col += mix(neb_b, neb_a, hue) * (t2.r * 0.20 + t2.g * 0.06) * (0.35 + 1.3 * grit);
	col *= neb_gain * focus;
	// the far stars' glow
	cloud_stars = t.a;
	col += star_cloud * t.a * t.a * (0.035 + 0.09 * grit) * focus;
	col += void_color * (0.6 + 0.8 * vnoise(d * 2.6 + 9.0));

	vec3 wob = w * 0.018 + w2 * 0.006;
	if (plate_a_gain > 0.0) {
		col += plate(plate_a_tex, dir, plate_a_dir, plate_a_half, plate_a_roll, plate_a_tint, plate_a_sat, wob) * plate_a_gain;
	}
	if (plate_b_gain > 0.0) {
		col += plate(plate_b_tex, dir, plate_b_dir, plate_b_half, plate_b_roll, plate_b_tint, plate_b_sat, wob) * plate_b_gain;
	}

	// dust in front of it all: it swallows the light and its thin rims catch it
	float lit = dot(col, vec3(0.3, 0.5, 0.2));
	col *= 1.0 - dust * dust_dark;
	col += mix(neb_hot, neb_wisp, hue) * clamp(dust * (1.0 - dust) * 4.0, 0.0, 1.0) * lit * 0.5 * fine;
	veil = dust;

	// red storm far out
	if (bolt > 0.0) {
		vec3 c = normalize(bolt_dir);
		float k = dot(dir, c);
		if (k > 0.6) {
			vec3 r = normalize(cross(c, vec3(0.0, 1.0, 0.0)) + vec3(1e-5, 0.0, 0.0));
			vec3 u = cross(r, c);
			vec2 p = vec2(dot(dir, r), dot(dir, u)) / k;
			float cloud = exp(-dot(p, p) * 22.0);
			col += bolt_color * bolt * cloud * (0.08 + 0.7 * fine * fine + em * 0.6) * (1.0 - dust * 0.8);
			float line = 0.0;
			for (int i = 0; i < 5; i++) {
				float fi = float(i);
				float a = (hash13(vec3(bolt_seed, fi, 3.0)) - 0.5) * 2.4 + 1.5708 * step(1.5, fi);
				mat2 rot = mat2(vec2(cos(a), sin(a)), vec2(-sin(a), cos(a)));
				vec2 q = rot * (p - (vec2(hash13(vec3(bolt_seed, fi, 1.0)), hash13(vec3(bolt_seed, fi, 2.0))) - 0.5) * 0.20);
				float reach = 0.09 + 0.16 * hash13(vec3(bolt_seed, fi, 4.0));
				float off = (fbm(vec3(q.x * 32.0, fi * 7.0, bolt_seed), px * 32.0, 6) - 0.5) * 0.13;
				float dist = abs(q.y - off);
				float fade = smoothstep(reach, reach * 0.3, abs(q.x));
				line += (smoothstep(px * 2.6, 0.0, dist) + exp(-dist * 170.0) * 0.24) * fade / (1.0 + fi * 0.45);
			}
			col += mix(bolt_color, vec3(1.0, 0.8, 0.7), 0.35) * line * bolt * 2.4;
		}
	}
	return col;
}

// Density and colour of the ring at radius `r` (planet radii), `foot` = radius covered by one pixel.
vec4 ring_at(float r, float foot) {
	float width = ring_outer - ring_inner;
	float u = (r - ring_inner) / width;
	if (u <= 0.0 || u >= 1.0) {
		return vec4(0.0);
	}
	vec4 s = textureLod(ring_tex, vec2(u, 0.5), max(log2(foot / width * 2048.0), 0.0));
	// finer ringlets than the texture, as far as the pixels can hold them
	float k = clamp(1.0 - foot * 900.0, 0.0, 1.0);
	float m = clamp(1.0 - foot * 330.0, 0.0, 1.0);
	float thin = vnoise(vec3(r * 700.0, 0.3, 0.7)) - 0.5;
	float mid = vnoise(vec3(r * 260.0, 4.1, 2.3)) - 0.5;
	s.a *= 1.0 + thin * 0.9 * k + mid * 0.8 * m;
	s.rgb *= 1.0 + mid * 0.45 * m - thin * 0.25 * k;
	s.a = clamp(s.a * ring_opacity, 0.0, 0.98);
	return s;
}

void sky() {
	vec3 dir = normalize(EYEDIR);
	vec3 sd = normalize(sun_dir);
	vec3 pd = normalize(planet_dir);
	if (AT_CUBEMAP_PASS) {
		// What lights the hulls: cool above, dim below, two nebula lobes, the planet's shine, a warm card at the sun.
		vec3 side = normalize(cross(sd, vec3(0.0, 1.0, 0.0)) + vec3(1e-5, 0.0, 0.0));
		vec3 col = mix(rig_bottom * 0.5, rig_top * 0.5, smoothstep(-0.6, 0.7, dir.y));
		col += rig_lobe_a * pow(max(dot(dir, normalize(-sd + side * 0.9 + vec3(0.0, 0.2, 0.0))), 0.0), 3.0) * 1.4;
		col += rig_lobe_b * pow(max(dot(dir, normalize(-sd - side * 1.1 - vec3(0.0, 0.25, 0.0))), 0.0), 3.0) * 1.0;
		float pr = asin(clamp(1.0 / planet_dist, 0.0, 1.0));
		float pa = acos(clamp(dot(dir, pd), -1.0, 1.0));
		col = mix(col, rig_planet, smoothstep(pr * 1.25, pr * 0.6, pa));
		col += sun_color * pow(max(dot(dir, sd), 0.0), 10.0) * 0.8 * sun_power;
		col += vec3(0.75, 0.85, 1.0) * pow(max(dot(dir, normalize(vec3(-sd.x, 0.9, -sd.z))), 0.0), 16.0) * 0.6;
		float strip = exp(-pow((dir.y - 0.12) * 9.0, 2.0)) * smoothstep(0.0, 0.8, dot(dir, -side));
		col += rig_top * strip * 0.9;
		col += flash_color * flash * 0.35;
		COLOR = col * rig_gain;
	} else {
		float px = pixel_angle;
		float veil;
		float cloud_stars;
		vec3 col = deep(dir, px, veil, cloud_stars);
		col += flash_color * flash * (0.015 + 0.10 * dot(col, vec3(1.0)));

		vec3 st = stars(dir, 210.0, 0.07 + 0.34 * cloud_stars, 0.20, 0.55, 0.0, 0.0);
		st += stars(dir, 90.0, 0.08 + 0.08 * cloud_stars, 0.13, 1.5, 0.0, 3.1);
		st += stars(dir, 17.0, 0.11, 0.035, 5.0, 1.0, 8.7);
		col += st * star_gain * (1.0 - veil * 0.92);

		// ---- the planet ----
		vec3 centre = pd * planet_dist;
		float b = dot(dir, centre);
		float q2 = max(planet_dist * planet_dist - b * b, 0.0);
		float q = sqrt(q2);
		float cover = 0.0;
		float hit_t = 1e9;
		if (b > 0.0 && q < 1.0 + atmo_height * 12.0) {
			float wpx = px * b;
			cover = smoothstep(1.0 + wpx, 1.0 - wpx, q);
			if (cover > 0.0) {
				hit_t = b - sqrt(max(1.0 - q2, 0.0));
				vec3 n = normalize(dir * hit_t - centre);
				float mu = max(dot(n, -dir), 0.0);
				float ndl = dot(n, sd);
				vec3 local = planet_basis * n;
				vec3 sl = planet_basis * sd;
				float foot = px * hit_t / max(mu, 0.07);
				float lod = tex_lod(foot, 4096.0);
				vec2 uv = equirect(local);
				vec3 albedo = textureLod(surface_tex, uv, lod).rgb;
				vec3 data = textureLod(data_tex, uv, lod).rgb;
				float water = 1.0 - smoothstep(0.492, 0.503, data.b);

				// relief from the height map, and detail for the near view
				vec3 east = normalize(cross(vec3(0.0, 1.0, 0.0), local) + vec3(1e-6, 0.0, 0.0));
				vec3 north = cross(local, east);
				float e = max(foot, TAU / 4096.0) * 1.3;
				float hx = textureLod(data_tex, equirect(normalize(local + east * e)), lod).b - data.b;
				float hy = textureLod(data_tex, equirect(normalize(local + north * e)), lod).b - data.b;
				vec3 nl = normalize(local - (east * hx + north * hy) * (0.020 / e) * (1.0 - water));
				float near_detail = fbm(local * 700.0, foot * 700.0, 4);
				float finest = fbm(local * 2900.0 + 7.0, foot * 2900.0, 3);
				albedo *= 1.0 + (near_detail - 0.48) * 0.55 * (1.0 - water);
				albedo *= 1.0 + (finest - 0.45) * 0.45 * (1.0 - water) * clamp(2.0 - foot * 5800.0, 0.0, 1.0);

				vec3 sunlight = mix(mix(dusk_color, vec3(1.0), 0.40), vec3(1.0), smoothstep(-0.01, 0.18, ndl)) * sun_color;
				float day = smoothstep(-0.05, 0.12, ndl);
				vec3 surf = albedo * sunlight * max(dot(nl, sl), 0.0) * smoothstep(-0.04, 0.10, ndl) * 1.55;

				vec3 refl = reflect(dir, n);
				float rs = max(dot(refl, sd), 0.0);
				float ripple = 0.55 + 0.9 * fbm(local * 260.0, foot * 260.0, 4);
				surf += sunlight * (pow(rs, 140.0) * 1.9 * ripple + pow(rs, 18.0) * 0.16) * water * day;

				// clouds, broken up further at close range, throwing their shadows
				float puff = fbm(local * 210.0 + 3.0, foot * 210.0, 5);
				float cl = textureLod(data_tex, uv, lod).r;
				cl = clamp(cl * (0.35 + 1.35 * puff) + (puff - 0.5) * 0.25 * step(0.02, cl), 0.0, 1.0);
				// close up the map is coarse: break its soft edges into small cells
				float close_up = clamp(2.0 - foot * 2600.0, 0.0, 1.0);
				if (close_up > 0.0) {
					float cells = fbm(local * 1100.0 + 13.0, foot * 1100.0, 4);
					cl = mix(cl, clamp(cl + (cells - 0.5) * 2.2 * cl * (1.0 - cl * 0.6), 0.0, 1.0), close_up);
				}
				vec3 toward = sl - local * dot(sl, local);
				float shade = textureLod(data_tex, equirect(normalize(local + toward * 0.010)), lod + 0.5).r;
				surf *= 1.0 - shade * 0.55;
				float relief = clamp(1.0 + (cl - shade) * 0.6, 0.55, 1.35);
				vec3 cloud_col = sunlight * (max(ndl, 0.0) * 0.82 + 0.10 * day) * relief * smoothstep(-0.10, 0.08, ndl);
				surf = mix(surf, cloud_col, cl * 0.94);

				// night: towns, and a breath of starlight so the disc never is a hole
				float night = 1.0 - smoothstep(-0.14, 0.05, ndl);
				float towns = data.g * data.g;
				// close up a town is many small lamps, not one soft patch
				float lamps_k = clamp(2.3 - foot * 1100.0, 0.0, 1.0);
				if (lamps_k > 0.0 && data.g > 0.02) {
					float lamps = smoothstep(0.22, 0.56, vnoise(local * 850.0) * vnoise(local * 1800.0 + 3.0));
					float streets = smoothstep(0.90, 1.0, 1.0 - abs(vnoise(local * 420.0 + 11.0) * 2.0 - 1.0));
					towns = mix(towns, data.g * (lamps * 2.8 + streets * 0.45 + 0.02), lamps_k);
				}
				surf += vec3(1.0, 0.62, 0.26) * towns * 3.4 * night * (1.0 - cl * 0.85) * city_gain;
				surf += vec3(1.0, 0.55, 0.22) * textureLod(data_tex, uv, lod + 4.0).g * 0.10 * night * city_gain;
				surf += (albedo * 0.030 + vec3(0.0022, 0.0042, 0.0095) * (1.0 + cl * 5.0)) * night;

				// ring shadow on the planet
				float den = dot(sd, ring_normal);
				if (abs(den) > 1e-4) {
					float s = -dot(n, ring_normal) / den;
					if (s > 0.0) {
						float r = length(n + sd * s);
						float a = ring_at(r, 0.004 + foot).a;
						surf *= 1.0 - a * 0.88 * day;
					}
				}

				// the air over the surface, thickest at the limb
				float haze = 1.0 - exp(-0.055 / (mu * mu * 3.0 + mu * 0.35 + 0.045));
				vec3 air = mix(dusk_color, atmo_color, smoothstep(-0.05, 0.26, ndl)) * sun_color;
				surf = mix(surf, air * 0.62, haze * smoothstep(-0.16, 0.30, ndl));
				col = mix(col, surf * planet_gain, cover);
			}
			// the glowing shell around the disc
			vec3 nearest = normalize(dir * b - centre);
			float sl_n = dot(nearest, sd);
			float h = max(q - 1.0, 0.0) / atmo_height;
			float shell = (exp(-h * 1.35) + 0.16 * exp(-h * 0.33)) * (1.0 - cover);
			if (q < 1.0) {
				shell = (1.0 - cover);
			}
			float lit = smoothstep(-0.22, 0.28, sl_n);
			vec3 air_col = mix(dusk_color, atmo_color, smoothstep(-0.02, 0.36, sl_n)) * sun_color;
			col += air_col * shell * lit * 0.75 * planet_gain;
			// looking towards a sun behind the planet: the whole near limb burns
			float fwd = max(dot(dir, sd), 0.0);
			float ring_fire = pow(fwd, 60.0) * 5.0 + pow(fwd, 9.0) * 0.55;
			float edge = exp(-abs(q - 1.0) / (atmo_height * 0.55));
			col += mix(dusk_color, vec3(1.0, 0.86, 0.66), pow(fwd, 40.0)) * sun_color * edge * ring_fire
					* smoothstep(-0.45, 0.05, sl_n) * planet_gain * sun_power;
		}

		// ---- the sun, hidden by the disc ----
		float ang = acos(clamp(dot(dir, sd), -1.0, 1.0));
		float disc = smoothstep(sun_size + px, sun_size - px, ang);
		float limb_dark = 1.0 - 0.35 * pow(clamp(ang / sun_size, 0.0, 1.0), 2.0);
		float corona = exp(-ang / (sun_size * 1.1)) * 2.2 + exp(-ang * 16.0) * 0.30 + exp(-ang * 4.5) * 0.045;
		vec3 sun_light = sun_color * (disc * limb_dark * 45.0 + corona) * sun_power * (1.0 - cover);

		// ---- the ring ----
		float den = dot(dir, ring_normal);
		if (abs(den) > 1e-4) {
			float t = dot(centre, ring_normal) / den;
			if (t > 0.0 && (cover <= 0.0 || t < hit_t || cover < 1.0)) {
				vec3 p = dir * t - centre;
				float r = length(p);
				float foot = px * t / max(abs(den), 0.04);
				vec4 s = ring_at(r, foot);
				if (s.a > 0.0) {
					float a = s.a;
					if (t > hit_t) {
						a *= 1.0 - cover;
					}
					float along = dot(p, sd);
					float off = length(p - sd * along);
					float shadow = along < 0.0 ? smoothstep(0.975, 1.035, off) : 1.0;
					float same = dot(ring_normal, sd) * -den;
					float elev = abs(dot(ring_normal, sd));
					float face = same > 0.0 ? 0.35 + 0.75 * sqrt(elev) : 0.12 + 0.55 * (1.0 - s.a) * sqrt(elev);
					float grain = 0.72 + 0.56 * fbm(p * 160.0, foot * 160.0, 3);
					// broad patches of thinner and thicker rubble going round
					float patch_k = fbm(p * 7.5 + 2.0, foot * 7.5, 4);
					a *= clamp(0.55 + 0.95 * patch_k, 0.0, 1.05);
					vec3 rc = s.rgb * s.rgb * ring_tint * grain;
					vec3 lit = rc * sun_color * face * shadow * 0.85 * sun_power;
					lit += rc * sun_color * pow(max(dot(dir, sd), 0.0), 6.0) * (1.0 - s.a * 0.6) * shadow * 1.5 * sun_power;
					lit += rc * rig_planet * 0.10 + rc * 0.006;
					col = mix(col, lit, a);
					sun_light *= 1.0 - a * 0.75;
				}
			}
		}
		COLOR = col + sun_light;
	}
}
