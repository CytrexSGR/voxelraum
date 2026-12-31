// The ship's canopy (surface.gdshader): dark cockpit glass. Straight on it lets a dim interior show through, towards grazing
// angles the sky takes over. No real transparency: the interior is found along the view ray behind the pane, so it moves
// against the frames as the camera does. Positions and directions are in voxels of the body.

// The dim cockpit behind the point `p` of a pane with normal `n`, seen along `rd`. px = pixel size on the pane.
vec3 canopy_inside(vec3 p, vec3 rd, vec3 n, float px) {
	float into = max(-dot(rd, n), 0.3);
	bool roof = n.y > 0.7;
	bool side = abs(n.x) > abs(n.z);
	// Back wall: one low console running along it, its light uneven, small lamps among it. (A glow per seat read as stripes.)
	vec3 wall = p + rd * (1.1 / into);
	vec2 far = roof ? wall.xz : vec2(side ? wall.z : wall.x, wall.y);
	float console = (mod(far.y + 0.55, 2.0) - 0.45) * 2.4;
	float uneven = texture(noise_tex, far * vec2(0.11, 0.03)).g;
	vec3 col = vec3(0.80, 0.62, 0.42) * (0.005 + 0.045 * exp(-console * console) * (0.4 + 1.2 * uneven));
	vec3 lattice = wall * 3.0;
	float pick = hash12(floor(lattice.xz) + floor(lattice.y) * 17.0);
	float lamp = step(0.90, pick) * smoothstep(0.30, 0.16, length(fract(lattice) - 0.5)) * clamp(0.11 / px - 1.0, 0.0, 1.0);
	col += (pick > 0.975 ? vec3(0.25, 0.85, 0.65) : vec3(1.0, 0.62, 0.22)) * lamp * 0.6;
	// Seat backs halfway in: soft dark shapes against the glow, so they move against it and the frames.
	vec3 mid = p + rd * (0.55 / into);
	vec2 at = roof ? mid.xz : vec2(side ? mid.z : mid.x, mid.y);
	vec2 c = vec2(mod(at.x, 1.8) - 0.9, mod(at.y + 0.35, 2.0) - 1.0);
	float back = length(max(abs(c - vec2(0.0, -0.20)) - vec2(0.24, 0.42), 0.0)) - 0.16;
	float rest = length(max(abs(c - vec2(0.0, 0.34)) - vec2(0.10, 0.14), 0.0)) - 0.12;
	float soft = max(px, 0.09);
	col *= 1.0 - 0.6 * smoothstep(soft, -soft, min(back, rest));
	return col;
}

// What the glass mirrors in the world direction `r`: space is black and would leave it matte, so a soft sky, a bright horizon
// and two long streaks are made up. They travel over the panes as the camera or the ship turns.
vec3 canopy_sky(vec3 r) {
	vec3 sky = mix(vec3(0.008, 0.016, 0.03), vec3(0.11, 0.24, 0.40), smoothstep(-0.15, 0.95, r.y));
	sky += vec3(0.70, 0.86, 1.0) * 0.55 * (1.0 - smoothstep(0.0, 0.07, abs(r.y - 0.26)));
	sky += vec3(1.0, 0.95, 0.86) * 0.45 * smoothstep(0.90, 1.0, sin(dot(r, vec3(4.3, 3.1, 2.3))));
	sky += vec3(0.45, 0.70, 1.0) * 0.30 * smoothstep(0.93, 1.0, sin(dot(r, vec3(-2.1, 5.2, -4.4))));
	return sky;
}
