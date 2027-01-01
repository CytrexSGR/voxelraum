shader_type spatial;
render_mode unshaded, blend_add, depth_test_disabled, depth_draw_never, cull_disabled, fog_disabled, shadows_disabled;
// One quad over the whole picture: the sun's flare (hidden by whatever stands in front of the sun) and the
// light of the sky spilling a little over the edges of hulls, so a dark ship keeps its outline.

uniform sampler2D screen_tex : hint_screen_texture, filter_linear_mipmap;
uniform sampler2D depth_tex : hint_depth_texture, filter_nearest;

uniform vec2 sun_uv = vec2(0.5);
uniform float sun_seen = 0.0;          // 0: behind the camera or behind the planet
uniform vec3 sun_color : source_color = vec3(1.0, 0.94, 0.84);
uniform float flare = 1.0;
uniform float wrap = 0.6;
uniform vec3 wrap_tint : source_color = vec3(0.25, 0.35, 0.55);
uniform vec3 veil_color : source_color = vec3(1.0, 0.7, 0.4);
uniform float veil = 0.0;              // a blast close by washes the lens
uniform vec3 edge_color : source_color = vec3(0.5, 0.7, 1.0);
uniform float edge = 0.5;              // the thin outline of light on a dark hull against the sky
uniform vec2 edge_from = vec2(0.0, -1.0); // screen direction the outline light comes from

void vertex() {
	POSITION = vec4(VERTEX.xy, 0.5, 1.0);
}

float hash11(float p) {
	p = fract(p * 0.1031);
	p *= p + 33.33;
	p *= p + p;
	return fract(p);
}

float ray_noise(float a, float n) {
	float x = a * n;
	float i = floor(x);
	float f = fract(x);
	f = f * f * (3.0 - 2.0 * f);
	return mix(hash11(mod(i, n * 6.2831853)), hash11(mod(i + 1.0, n * 6.2831853)), f);
}

float ghost(vec2 p, vec2 c, float r) {
	vec2 q = p - c;
	// six blades of the iris
	float a = atan(q.y, q.x);
	float k = cos(mod(a + 0.26, 1.0472) - 0.5236);
	float d = length(q) * k;
	return smoothstep(r, r * 0.86, d) * (0.45 + 0.55 * smoothstep(r * 0.2, r, d));
}

void fragment() {
	float aspect = VIEWPORT_SIZE.x / VIEWPORT_SIZE.y;
	vec3 add = vec3(0.0);

	// ---- light wrap ----
	if (wrap > 0.0 && textureLod(depth_tex, SCREEN_UV, 0.0).r > 0.0) {
		vec3 sum = vec3(0.0);
		float n = 0.0;
		for (int i = 0; i < 12; i++) {
			float a = (float(i) + 0.5) / 12.0 * TAU;
			vec2 o = vec2(cos(a) / aspect, sin(a));
			for (int k = 0; k < 2; k++) {
				vec2 uv = clamp(SCREEN_UV + o * (k == 0 ? 0.0032 : 0.0090), vec2(0.0), vec2(1.0));
				if (textureLod(depth_tex, uv, 0.0).r <= 0.0) {
					float w = k == 0 ? 1.0 : 0.55;
					sum += min(textureLod(screen_tex, uv, 2.0).rgb, vec3(1.4)) * w;
					n += w;
				}
			}
		}
		if (n > 0.0) {
			float f = n / (12.0 * 1.55);
			float k = smoothstep(0.0, 0.62, f);
			add += (sum / n * 0.55 + wrap_tint * 0.16) * k * k * wrap;
		}
	}

	// ---- outline: a dark hull catches a thin line of light where it ends against the sky ----
	if (edge > 0.0 && textureLod(depth_tex, SCREEN_UV, 0.0).r > 0.0) {
		vec2 px = 1.0 / VIEWPORT_SIZE;
		float scale = VIEWPORT_SIZE.y / 720.0;
		vec2 out_dir = vec2(0.0);
		float hit = 0.0;
		for (int i = 0; i < 8; i++) {
			float a = float(i) / 8.0 * TAU;
			vec2 o = vec2(cos(a), sin(a));
			for (int k = 0; k < 2; k++) {
				if (textureLod(depth_tex, SCREEN_UV + o * px * scale * (k == 0 ? 1.2 : 2.6), 0.0).r <= 0.0) {
					float w = k == 0 ? 1.0 : 0.4;
					out_dir += o * w;
					hit += w;
				}
			}
		}
		// Debris and other specks get none: it would turn each into a bright pebble. There must be hull further in.
		if (hit > 0.0 && textureLod(depth_tex, SCREEN_UV - normalize(out_dir + vec2(1e-5)) * px * scale * 8.0, 0.0).r > 0.0) {
			float facing = max(dot(normalize(out_dir + vec2(1e-5)), edge_from), 0.0);
			float own = dot(textureLod(screen_tex, SCREEN_UV, 0.0).rgb, vec3(0.3, 0.55, 0.15));
			float dark = 1.0 - smoothstep(0.03, 0.35, own);
			add += edge_color * edge * smoothstep(0.0, 3.0, hit) * (0.18 + 0.82 * facing * facing) * dark;
		}
	}

	// ---- flare ----
	if (sun_seen > 0.0 && flare > 0.0) {
		float open = 0.0;
		for (int i = 0; i < 17; i++) {
			float r = sqrt((float(i) + 0.5) / 17.0) * 0.011;
			float a = float(i) * 2.39996;
			vec2 uv = sun_uv + vec2(cos(a) / aspect, sin(a)) * r;
			if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) {
				open += 1.0;
			} else if (textureLod(depth_tex, uv, 0.0).r <= 0.0) {
				open += 1.0;
			}
		}
		float vis = open / 17.0 * sun_seen;
		if (vis > 0.0) {
			vec3 lens = vec3(0.0);
			vec2 p = (SCREEN_UV - 0.5) * vec2(aspect, 1.0);
			vec2 s = (sun_uv - 0.5) * vec2(aspect, 1.0);
			vec2 q = p - s;
			float d = length(q);
			vec3 warm = sun_color;
			lens += warm * (exp(-d * 26.0) * 0.85 + exp(-d * 7.0) * 0.11 + exp(-d * 1.7) * 0.022);
			// anamorphic streak
			float streak = exp(-abs(q.y) * 300.0) * exp(-abs(q.x) * 2.6) * 0.55 + exp(-abs(q.y) * 55.0) * exp(-abs(q.x) * 3.6) * 0.07;
			lens += vec3(0.45, 0.65, 1.0) * warm * streak;
			// starburst
			float a = atan(q.y, q.x) + 3.14159265;
			float rays = pow(ray_noise(a, 9.0), 6.0) * exp(-d * 9.0) * 0.30 + pow(ray_noise(a + 1.7, 31.0), 9.0) * exp(-d * 15.0) * 0.45;
			lens += warm * rays;
			// ghosts on the line through the middle
			float mid = smoothstep(1.3, 0.15, length(s));
			lens += vec3(0.30, 0.55, 1.00) * ghost(p, -s * 0.42, 0.030) * 0.020 * mid;
			lens += vec3(0.95, 0.55, 0.25) * ghost(p, -s * 0.78, 0.058) * 0.012 * mid;
			lens += vec3(0.35, 1.00, 0.70) * ghost(p, -s * 1.22, 0.022) * 0.022 * mid;
			lens += vec3(0.60, 0.45, 1.00) * ghost(p, -s * 1.75, 0.105) * 0.008 * mid;
			lens += vec3(1.00, 0.80, 0.50) * ghost(p, s * 0.45, 0.016) * 0.026 * mid;
			// the thin rainbow ring
			float rr = length(p + s * 0.25) - 0.62;
			lens += vec3(exp(-pow(rr * 60.0, 2.0)), exp(-pow((rr - 0.012) * 60.0, 2.0)), exp(-pow((rr - 0.024) * 60.0, 2.0)))
					* 0.012 * mid * smoothstep(0.1, 0.7, length(s));
			add += lens * vis * flare;
		}
	}

	if (veil > 0.0) {
		vec2 p = SCREEN_UV - 0.5;
		add += veil_color * veil * (0.55 - dot(p, p) * 0.5);
	}
	ALBEDO = add;
}
