class_name SystemSky
## The sky of one star system, derived from its seed and region: pure, so it is the same every time he comes back.
## The region sets the look (mining belts hang full of warm dust, Lumen places are teal and violet, the outer pirate
## rings are sparse with a small red sun, faction space shares the faction's tint), the seed varies it.
## Keys are the uniforms of sky.gdshader plus "sun_colour". Home keeps the shader's own sky and gets {}.

## Ring from which pirate space counts as the outer dark.
const OUTER_RING := 4
## Luminance of the nebula colour times its strength at most.
const MAX_GLOW := 0.3


static func of(info: SystemInfo) -> Dictionary:
	if info == null or info.type == SystemInfo.Type.HOME:
		return {}
	var rng := RandomNumberGenerator.new()
	rng.seed = hash("sky|%d|%d" % [info.seed, info.id])
	var hue := rng.randf()
	var hue_b := fposmod(hue + rng.randf_range(0.1, 0.45), 1.0)
	var sat := rng.randf_range(0.45, 0.7)
	var value := rng.randf_range(0.35, 0.55)
	var nebula := rng.randf_range(0.15, 0.55)
	var stars := rng.randf_range(0.7, 1.6)
	var gain := rng.randf_range(1.3, 2.4)
	var sun := Color.from_hsv(rng.randf_range(0.03, 0.16), rng.randf_range(0.1, 0.45), 1.0)
	if rng.randf() < 0.2:
		sun = Color.from_hsv(rng.randf_range(0.56, 0.64), rng.randf_range(0.15, 0.4), 1.0)  # a blue-white one
	var sun_size := rng.randf_range(0.012, 0.035)
	var glare := rng.randf_range(0.8, 1.3)
	var tint_share := 0.35
	match info.type:
		SystemInfo.Type.MINING_BELT:
			hue = rng.randf_range(0.06, 0.11)
			hue_b = rng.randf_range(0.02, 0.07)
			nebula = rng.randf_range(0.55, 0.8)
			stars = rng.randf_range(0.45, 0.8)
			sun = Color.from_hsv(rng.randf_range(0.07, 0.11), rng.randf_range(0.4, 0.6), 1.0)
			sun_size = rng.randf_range(0.022, 0.04)
			glare = rng.randf_range(1.3, 1.8)
			tint_share = 0.55
		SystemInfo.Type.PIRATE_NEST:
			hue = rng.randf_range(0.96, 1.02)
			hue_b = rng.randf_range(0.78, 0.9)
			if info.ring >= OUTER_RING:
				nebula = rng.randf_range(0.35, 0.6)
				stars = rng.randf_range(0.25, 0.45)
				gain = rng.randf_range(0.8, 1.2)
				sun = Color.from_hsv(rng.randf_range(0.0, 0.03), rng.randf_range(0.65, 0.8), 1.0)
				sun_size = rng.randf_range(0.008, 0.012)
				glare = 0.6
			tint_share = 0.6
		SystemInfo.Type.EMPTY:
			nebula = rng.randf_range(0.8, 1.0)
			stars = rng.randf_range(0.5, 0.9)
		SystemInfo.Type.FACTION_CORE:
			nebula = rng.randf_range(0.4, 0.65)
			sun_size = rng.randf_range(0.025, 0.045)
	# faction space: its tint, whatever the type
	var lumen := info.gallery or info.founder == "lumen"
	var region := "lumen" if lumen and info.founder == "" else info.founder
	var own := Factions.get_def(region) if region != "" and region != "pirates" else null
	if own != null:
		hue = fposmod(own.map_colour.h + rng.randf_range(-0.025, 0.025), 1.0)
		sat = rng.randf_range(0.55, 0.75)
		tint_share = 0.5
	if lumen:
		hue_b = rng.randf_range(0.72, 0.8)
		nebula = maxf(nebula, rng.randf_range(0.55, 0.75))
		stars = rng.randf_range(1.6, 2.2)
		sun = Color.from_hsv(rng.randf_range(0.48, 0.54), rng.randf_range(0.2, 0.35), 1.0)
	# space stays dark enough to read a ship against it
	var colour := Color.from_hsv(hue, sat, value)
	var glow := colour.get_luminance() * nebula
	if glow > MAX_GLOW:
		colour = Color.from_hsv(hue, sat, value * MAX_GLOW / glow)
	return {
		"panorama_yaw": rng.randf(),
		"panorama_gain": gain,
		"panorama_tint": Color(1, 1, 1).lerp(Color.from_hsv(hue, 0.85, 1.0), tint_share),
		# turns the panorama's own colours, so the same clouds are not the same picture twice
		"panorama_hue": rng.randf_range(-0.12, 0.12),
		"star_density": stars,
		"star_gain": rng.randf_range(0.8, 1.2),
		"band_normal": Vector3(rng.randf_range(-0.8, 0.8), rng.randf_range(0.4, 1.0), rng.randf_range(-0.8, 0.8)).normalized(),
		"nebula": nebula,
		"nebula_a": colour,
		"nebula_b": Color.from_hsv(hue_b, sat, value * 0.8),
		"sun_colour": sun,
		"sun_size": sun_size,
		"sun_glare": glare,
	}
