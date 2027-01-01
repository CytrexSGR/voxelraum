class_name BattleSky
extends Node3D
## The sky and the light of a battle scene: nebula, stars, sun with flare, a ringed planet, dust and rocks,
## and the WorldEnvironment with its lights. `apply` sets a preset; everything else moves single things of it.
## Time only passes through `tick` (by itself each frame while `auto_tick` is on), so the same calls give the
## same picture. The planet is painted into the sky: it has a direction and an angular size, no position.

const PRESETS: Array[String] = ["dawn", "battle", "inferno", "lumen", "after"]

const DIR := "res://assets/battle/sky/"
const SKY_SHADER := preload("res://src/fx/battle/battle_sky.gdshader")
const LENS_SHADER := preload("res://src/fx/battle/battle_sky_lens.gdshader")
const DUST_SHADER := preload("res://src/fx/battle/battle_sky_dust.gdshader")

## Motes and wisps of `dust(1.0)`.
const MOTES := 2600
const WISPS := 40
const LUT_SIZE := 17
## How much of the colour the tone curve took from bright light the grade gives back.
const CHROMA_BACK := 0.65
## Degrees: how far inside and above the planet's limb `sunrise(0)` and `sunrise(1)` put the sun.
const SUNRISE_FROM := -2.5
const SUNRISE_TO := 7.0

## The preset on, "" before the first `apply`.
var preset := ""
var env := Environment.new()
var sun := DirectionalLight3D.new()
## From behind what the camera looks at: draws the silhouette.
var rim := DirectionalLight3D.new()
## The planet's shine and the nebula's glow on the shadow sides.
var planet_light := DirectionalLight3D.new()
var fill_light := DirectionalLight3D.new()
## Toward the sun and toward the middle of the planet (unit vectors), the planet's angular radius in degrees.
var sun_dir := Vector3(0.6, 0.5, -0.6).normalized()
var planet_dir := Vector3(-0.5, -0.4, -0.75).normalized()
var planet_radius := 30.0
## False: nothing moves until `tick` is called.
var auto_tick := true
var time := 0.0
## Strength of the lens flare, 0 switches it off.
var flare := 1.0
## How far the sun's shadows reach (m).
var shadow_reach := 2500.0:
	set(value):
		shadow_reach = value
		sun.directional_shadow_max_distance = value

var _sky := ShaderMaterial.new()
var _lens := ShaderMaterial.new()
var _flash_light := DirectionalLight3D.new()
var _p: Dictionary = {}
var _flashes: Array[Dictionary] = []
var _bolts: Array[Dictionary] = []
var _motes: MultiMeshInstance3D
var _wisps: MultiMeshInstance3D
var _fields: Array[Dictionary] = []
var _pixel_angle := 0.0

static var _rock_cache: Array[Array] = []


func _init() -> void:
	_sky.shader = SKY_SHADER
	for pair: Array in [["nebula_tex", "nebula.png"], ["surface_tex", "planet_surface.jpg"], ["data_tex", "planet_data.jpg"],
			["ring_tex", "ring.png"]]:
		_sky.set_shader_parameter(pair[0] as String, load(DIR + (pair[1] as String)) as Texture2D)
	var sky := Sky.new()
	sky.sky_material = _sky
	sky.radiance_size = Sky.RADIANCE_SIZE_256
	sky.process_mode = Sky.PROCESS_MODE_REALTIME   # flashes change the light every frame
	env.background_mode = Environment.BG_SKY
	env.sky = sky
	_setup_environment()
	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)

	sun.name = "Sun"
	sun.light_angular_distance = 0.35
	sun.light_specular = 0.06   # hulls seen at a flat angle would mirror the sun as a second one
	sun.shadow_enabled = true
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
	sun.directional_shadow_split_1 = 0.06
	sun.directional_shadow_split_2 = 0.16
	sun.directional_shadow_split_3 = 0.42
	sun.directional_shadow_blend_splits = true
	sun.directional_shadow_max_distance = shadow_reach
	sun.shadow_normal_bias = 1.4
	sun.shadow_bias = 0.04
	sun.sky_mode = DirectionalLight3D.SKY_MODE_LIGHT_ONLY
	add_child(sun)
	rim.name = "Rim"
	planet_light.name = "PlanetLight"
	fill_light.name = "NebulaLight"
	_flash_light.name = "Flash"
	for l: DirectionalLight3D in [rim, planet_light, fill_light, _flash_light]:
		l.sky_mode = DirectionalLight3D.SKY_MODE_LIGHT_ONLY
		l.shadow_enabled = false
		l.light_specular = 0.45
		add_child(l)
	rim.light_specular = 0.8
	_flash_light.light_energy = 0.0
	_flash_light.visible = false

	var quad := QuadMesh.new()
	quad.size = Vector2(2.0, 2.0)
	_lens.shader = LENS_SHADER
	_lens.render_priority = 100
	var lens := MeshInstance3D.new()
	lens.name = "Lens"
	lens.mesh = quad
	lens.material_override = _lens
	lens.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	lens.custom_aabb = AABB(Vector3.ONE * -1.0e6, Vector3.ONE * 2.0e6)
	lens.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	add_child(lens)
	process_priority = 100   # after whoever moves the camera


func _ready() -> void:
	RenderingServer.directional_shadow_atlas_set_size(8192, false)
	RenderingServer.directional_soft_shadow_filter_set_quality(RenderingServer.SHADOW_QUALITY_SOFT_HIGH)
	RenderingServer.environment_set_ssao_quality(RenderingServer.ENV_SSAO_QUALITY_HIGH, false, 0.6, 2, 2000.0, 4000.0)
	RenderingServer.environment_set_ssil_quality(RenderingServer.ENV_SSIL_QUALITY_MEDIUM, true, 0.5, 4, 2000.0, 4000.0)
	RenderingServer.environment_glow_set_use_bicubic_upscale(true)
	get_viewport().use_debanding = true
	if preset == "":
		apply("battle")


# --- the presets --------------------------------------------------------------------------------

func apply(preset_name: String) -> void:
	assert(PRESETS.has(preset_name), "unknown sky preset " + preset_name)
	preset = preset_name
	_p = _preset(preset_name)
	_flashes.clear()
	_bolts.clear()
	sun_dir = (_p["sun"] as Vector3).normalized()
	planet_dir = (_p["planet"] as Vector3).normalized()
	planet_radius = _p["planet_radius"] as float
	if _p.has("rise"):
		sun_dir = _over_limb(_p["rise"] as float, _p["rise_up"] as Vector3).normalized()
	for key: String in ["void_color", "neb_a", "neb_b", "neb_hot", "neb_wisp", "neb_gain", "wisp_gain", "dust_dark",
			"neb_focus", "neb_focus_gain", "star_gain", "star_cloud", "planet_gain", "city_gain", "atmo_color",
			"dusk_color", "ring_opacity", "ring_tint", "rig_top", "rig_bottom", "rig_lobe_a", "rig_lobe_b", "rig_gain",
			"sun_color", "sun_size", "sun_power"]:
		_sky.set_shader_parameter(key, _p[key])
	_sky.set_shader_parameter("nebula_basis", Basis.from_euler(_p["nebula_turn"] as Vector3))
	_sky.set_shader_parameter("planet_basis", Basis.from_euler(_p["planet_turn"] as Vector3))
	for which: String in ["a", "b"]:
		var plate := _p.get("plate_" + which, {}) as Dictionary
		var tex: Texture2D = null
		if not plate.is_empty() and ResourceLoader.exists(DIR + (plate["file"] as String)):
			tex = load(DIR + (plate["file"] as String)) as Texture2D
		_sky.set_shader_parameter("plate_%s_gain" % which, 0.0 if tex == null else plate["gain"] as float)
		if tex != null:
			_sky.set_shader_parameter("plate_%s_tex" % which, tex)
			_sky.set_shader_parameter("plate_%s_dir" % which, (plate["dir"] as Vector3).normalized())
			_sky.set_shader_parameter("plate_%s_half" % which, deg_to_rad(plate["half"] as float))
			_sky.set_shader_parameter("plate_%s_roll" % which, deg_to_rad(plate.get("roll", 0.0) as float))
			_sky.set_shader_parameter("plate_%s_tint" % which, plate.get("tint", Color.WHITE) as Color)
			_sky.set_shader_parameter("plate_%s_sat" % which, plate.get("sat", 1.0) as float)

	env.ambient_light_energy = _p["ambient"] as float
	env.tonemap_exposure = _p["exposure"] as float
	env.fog_light_color = _p["fog_color"] as Color
	env.fog_density = _p["fog_density"] as float
	env.adjustment_color_correction = _lut(_p["grade_shadow"] as Vector3, _p["grade_high"] as Vector3)
	env.adjustment_saturation = _p["saturation"] as float
	_lens.set_shader_parameter("sun_color", _p["sun_color"] as Color)
	_lens.set_shader_parameter("wrap", _p["wrap"] as float)
	_lens.set_shader_parameter("wrap_tint", _p["wrap_tint"] as Color)
	_lens.set_shader_parameter("edge_color", _p["rim_color"] as Color)
	_lens.set_shader_parameter("edge", _p["edge"] as float)
	for m: MultiMeshInstance3D in [_motes, _wisps]:
		if m != null:
			(m.material_override as ShaderMaterial).set_shader_parameter("colour", _p["dust_color"] as Color)
	_write_bodies()
	_write_events()


func set_sun(toward: Vector3) -> void:
	sun_dir = toward.normalized()
	_write_bodies()


## Where the planet hangs and how large (angular radius in degrees, 2 to 80).
func set_planet(toward: Vector3, radius_deg: float) -> void:
	planet_dir = toward.normalized()
	planet_radius = clampf(radius_deg, 2.0, 80.0)
	_write_bodies()


## The sun rises over the planet's limb: 0 hidden just below it, 1 clear above. `up` picks the spot on the limb.
func sunrise(k: float, up := Vector3(-0.35, 1.0, 0.0)) -> void:
	set_sun(_over_limb(k, up))


func _over_limb(k: float, up: Vector3) -> Vector3:
	var side := (up - planet_dir * up.dot(planet_dir)).normalized()
	var a := deg_to_rad(planet_radius + lerpf(SUNRISE_FROM, SUNRISE_TO, clampf(k, 0.0, 1.0)))
	return planet_dir * cos(a) + side * sin(a)


## How much of the sun is clear of the planet, 0 to 1.
func sun_visibility() -> float:
	var over := rad_to_deg(sun_dir.angle_to(planet_dir)) - planet_radius
	var size := rad_to_deg(_p.get("sun_size", 0.011) as float)
	return smoothstep(-size, size * 1.5, over)


## A blast lights the whole scene for `seconds`: sky, hulls and lens. `from` (a world position) says where the
## light comes from; ZERO lights from behind the camera.
func flash(colour: Color, energy: float, seconds: float, from := Vector3.ZERO) -> void:
	_flashes.append({"colour": colour, "energy": energy, "seconds": maxf(seconds, 0.05), "from": from, "age": 0.0})
	_write_events()


## A storm of lightning far out in the direction `toward`, flickering for `seconds`.
func lightning(toward: Vector3, colour := Color(1.0, 0.10, 0.07), seconds := 0.6, seed_value := 0) -> void:
	_bolts.append({"dir": toward.normalized(), "colour": colour, "seconds": maxf(seconds, 0.05), "seed": seed_value, "age": 0.0})
	_write_events()


## Dust around the camera; 0 none, 1 a battlefield's.
func dust(density: float) -> void:
	if _motes == null:
		if density <= 0.0:
			return
		_motes = _cloud(MOTES, 130.0, 0.03, 0.22, 1.5, 11)
		_wisps = _cloud(WISPS, 700.0, 14.0, 45.0, 0.05, 23)
	_motes.multimesh.visible_instance_count = clampi(roundi(MOTES * density), 0, MOTES)
	_wisps.multimesh.visible_instance_count = clampi(roundi(WISPS * density), 0, WISPS)
	_motes.visible = density > 0.0
	_wisps.visible = density > 0.0


## A field of tumbling rocks in the box `centre` +- `extent` (world metres), radii between `min_radius` and
## `max_radius`, most of them small. Lives under this node; free it (or call `clear_rocks`) when the shot ends.
func rocks(centre: Vector3, extent: Vector3, count: int, seed_value: int, min_radius := 2.0,
		max_radius := 14.0) -> Node3D:
	var field := Node3D.new()
	field.name = "Rocks"
	add_child(field)
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var variants := _rocks_of(field)
	var per: Array[int] = []
	per.resize(variants.size())
	per.fill(0)
	var items: Array[Dictionary] = []
	for i in count:
		var v := rng.randi() % variants.size()
		var at := centre + Vector3(rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1)) * extent
		var radius := min_radius + (max_radius - min_radius) * pow(rng.randf(), 3.0)
		var axis := Vector3(rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1)).normalized()
		items.append({"v": v, "n": per[v], "at": at, "radius": radius, "axis": axis, "spin": rng.randf_range(-0.25, 0.25),
				"phase": rng.randf() * TAU, "drift": Vector3(rng.randf_range(-1, 1), rng.randf_range(-0.4, 0.4), rng.randf_range(-1, 1))})
		per[v] += 1
	var meshes: Array[MultiMesh] = []
	for v in variants.size():
		var parts: Array = variants[v]
		var own: Array[MultiMesh] = []
		for part: Dictionary in parts:
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.mesh = part["mesh"] as Mesh
			mm.instance_count = per[v]
			var mi := MultiMeshInstance3D.new()
			mi.multimesh = mm
			mi.material_override = part["material"] as Material
			field.add_child(mi)
			own.append(mm)
		meshes.append_array(own)
	_fields.append({"node": field, "items": items, "variants": variants, "meshes": meshes})
	_place_rocks(_fields.back() as Dictionary)
	return field


func clear_rocks() -> void:
	for f in _fields:
		if is_instance_valid(f["node"]):
			(f["node"] as Node).queue_free()
	_fields.clear()


# --- time ---------------------------------------------------------------------------------------

func tick(dt: float) -> void:
	time += dt
	var live := not (_flashes.is_empty() and _bolts.is_empty())
	for list: Array[Dictionary] in [_flashes, _bolts]:
		for i in range(list.size() - 1, -1, -1):
			list[i]["age"] = (list[i]["age"] as float) + dt
			if (list[i]["age"] as float) >= (list[i]["seconds"] as float):
				list.remove_at(i)
	if live:
		_write_events()
	for m: MultiMeshInstance3D in [_motes, _wisps]:
		if m != null:
			(m.material_override as ShaderMaterial).set_shader_parameter("time", time)
	for i in range(_fields.size() - 1, -1, -1):
		if not is_instance_valid(_fields[i]["node"]):
			_fields.remove_at(i)
		else:
			_place_rocks(_fields[i])


func _process(delta: float) -> void:
	if auto_tick:
		tick(delta)
	look_through(get_viewport().get_camera_3d())


## What hangs on the camera: star size, rim light and the place of the flare. Runs every frame; call it after
## moving the camera when a picture is taken in the same frame.
func look_through(cam: Camera3D) -> void:
	if cam == null or _p.is_empty():
		return
	var height := _picture_height(cam)
	var angle := 2.0 * tan(deg_to_rad(cam.fov) * 0.5) / height
	if not is_equal_approx(angle, _pixel_angle):
		_pixel_angle = angle
		_sky.set_shader_parameter("pixel_angle", angle)
		for m: MultiMeshInstance3D in [_motes, _wisps]:
			if m != null:
				(m.material_override as ShaderMaterial).set_shader_parameter("pixel_angle", angle)
	var b := cam.global_basis.orthonormalized()
	var forward := -b.z
	# the rim: from beyond the subject, above, from the side the sun is not on
	var side := -b.x if sun_dir.dot(b.x) > 0.0 else b.x
	var from := (forward * 0.55 + b.y * 0.55 + side * 0.75).normalized()
	_aim(rim, from)
	# the fill: the nebula's direction, leaning toward the camera, so the side the lens sees never falls to black
	_aim(fill_light, ((_p["fill_dir"] as Vector3).normalized() + b.z * 0.9 - side * 0.3).normalized())
	# the outline light in the lens: from above, on the side the sun is not on (screen y runs down)
	var across := sun_dir.dot(b.x)
	_lens.set_shader_parameter("edge_from", Vector2(-signf(across) * 0.6 if absf(across) > 0.1 else 0.0, -0.8).normalized())
	var at := cam.global_position + sun_dir * 10000.0
	var seen := 0.0
	if not cam.is_position_behind(at):
		var size := cam.get_viewport().get_visible_rect().size
		var uv := cam.unproject_position(at) / size
		_lens.set_shader_parameter("sun_uv", uv)
		var out := maxf(maxf(-uv.x, uv.x - 1.0), maxf(-uv.y, uv.y - 1.0))
		seen = sun_visibility() * (1.0 - smoothstep(-0.01, 0.13, out))
	_lens.set_shader_parameter("sun_seen", seen)
	_lens.set_shader_parameter("flare", flare * (_p["flare"] as float))
	for f in _flashes:
		if (f["from"] as Vector3) != Vector3.ZERO:
			var to := ((f["from"] as Vector3) - cam.global_position).normalized()
			_aim(_flash_light, (to * 0.7 - forward * 0.3 + b.y * 0.2).normalized())
		else:
			_aim(_flash_light, (-forward + b.y * 0.6).normalized())


## Height in pixels of the picture `cam` draws.
static func _picture_height(cam: Camera3D) -> float:
	var vp := cam.get_viewport()
	var tex := vp.get_texture()
	return maxf(float(tex.get_height()) if tex != null else vp.get_visible_rect().size.y, 1.0)


# --- writing ------------------------------------------------------------------------------------

static func _aim(light: DirectionalLight3D, toward: Vector3) -> void:
	var up := Vector3.RIGHT if absf(toward.y) > 0.98 else Vector3.UP
	light.basis = Basis.looking_at(-toward, up)   # local: the sky stands at the origin, and may not be in a tree yet


## Sun, planet, ring and the lights that come from them.
func _write_bodies() -> void:
	if _p.is_empty():
		return
	_sky.set_shader_parameter("sun_dir", sun_dir)
	_sky.set_shader_parameter("planet_dir", planet_dir)
	var dist := 1.0 / sin(deg_to_rad(planet_radius))
	_sky.set_shader_parameter("planet_dist", dist)
	_sky.set_shader_parameter("ring_inner", _p["ring_inner"] as float)
	_sky.set_shader_parameter("ring_outer", _p["ring_outer"] as float)
	# The ring plane: seen from `elevation` above it, the ellipse turned by `roll` on the screen.
	var up := Vector3.RIGHT if absf(planet_dir.y) > 0.98 else Vector3.UP
	var across := (up - planet_dir * up.dot(planet_dir)).normalized().rotated(planet_dir, deg_to_rad(_p["ring_roll"] as float))
	var e := deg_to_rad(_p["ring_elevation"] as float)
	var normal := (across * cos(e) - planet_dir * sin(e)).normalized()
	_sky.set_shader_parameter("ring_normal", normal)

	var visible_part := sun_visibility()
	var over := rad_to_deg(sun_dir.angle_to(planet_dir)) - planet_radius
	var low := 1.0 - smoothstep(0.0, 10.0, over)
	var colour := (_p["sun_color"] as Color).lerp(_p["dusk_color"] as Color, low * 0.65)
	_aim(sun, sun_dir)
	sun.light_color = colour
	sun.light_energy = (_p["sun_energy"] as float) * visible_part
	sun.visible = visible_part > 0.0
	# the planet's shine: as strong as the share of its lit side that is turned here
	var phase := clampf(0.5 - 0.5 * sun_dir.dot(planet_dir), 0.0, 1.0)
	var width := clampf(planet_radius / 30.0, 0.15, 1.6)
	var shine := (_p["planet_shine"] as Color) * (0.12 + 0.88 * phase)
	_aim(planet_light, planet_dir)
	planet_light.light_color = _p["planet_shine"] as Color
	planet_light.light_energy = (_p["planet_energy"] as float) * (0.15 + 0.85 * phase) * width
	_sky.set_shader_parameter("rig_planet", shine * clampf(width, 0.3, 1.2))
	fill_light.light_color = _p["fill_color"] as Color
	fill_light.light_energy = _p["fill_energy"] as float
	rim.light_color = _p["rim_color"] as Color
	rim.light_energy = _p["rim_energy"] as float


## Flashes and lightning of this moment.
func _write_events() -> void:
	var energy := 0.0
	var colour := Color(0, 0, 0)
	for f in _flashes:
		var age := f["age"] as float
		var seconds := f["seconds"] as float
		var k := minf((age + 0.012) / 0.035, 1.0) * exp(-3.6 * age / seconds) * (1.0 - smoothstep(0.7, 1.0, age / seconds))
		var e := (f["energy"] as float) * k
		colour += (f["colour"] as Color) * e
		energy += e
	if energy > 0.0:
		colour /= energy
		colour.a = 1.0
	_flash_light.visible = energy > 0.001
	_flash_light.light_color = colour
	_flash_light.light_energy = energy * 2.2
	_sky.set_shader_parameter("flash", energy)
	_sky.set_shader_parameter("flash_color", colour)
	_lens.set_shader_parameter("veil", clampf(energy - 0.6, 0.0, 4.0) * 0.07)
	_lens.set_shader_parameter("veil_color", colour)
	if not _p.is_empty():
		env.ambient_light_energy = (_p["ambient"] as float) * (1.0 + energy * 0.5)
		env.glow_intensity = 0.9 * (1.0 + minf(energy, 3.0) * 0.2)

	var bolt := 0.0
	if not _bolts.is_empty():
		var b := _bolts.back() as Dictionary
		var age := b["age"] as float
		var seconds := b["seconds"] as float
		# three strokes, each with a new shape
		var stroke := int(age / seconds * 3.0)
		var part := fposmod(age / seconds * 3.0, 1.0)
		bolt = exp(-part * 4.5) * (1.0 - 0.25 * stroke) * (0.75 + 0.25 * signf(sin(age * 83.0)))
		_sky.set_shader_parameter("bolt_dir", b["dir"] as Vector3)
		_sky.set_shader_parameter("bolt_color", b["colour"] as Color)
		_sky.set_shader_parameter("bolt_seed", float((b["seed"] as int) % 97) + stroke * 13.0 + 1.0)
	_sky.set_shader_parameter("bolt", bolt)


# --- building -----------------------------------------------------------------------------------

func _setup_environment() -> void:
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
	env.ssao_enabled = true
	env.ssao_radius = 2.6
	env.ssao_intensity = 3.4
	env.ssao_power = 1.6
	env.ssao_light_affect = 0.25
	env.ssil_enabled = true
	env.ssil_radius = 6.0
	env.ssil_intensity = 1.0
	env.tonemap_mode = Environment.TONE_MAPPER_AGX
	env.tonemap_white = 8.0
	env.tonemap_agx_contrast = 1.4
	env.glow_enabled = true
	env.glow_intensity = 0.9
	env.glow_bloom = 0.0
	env.glow_hdr_threshold = 1.05
	env.glow_blend_mode = Environment.GLOW_BLEND_MODE_SCREEN
	var levels: Array[float] = [0.0, 0.8, 0.9, 0.6, 0.35, 0.18, 0.06]
	for i in levels.size():
		env.set_glow_level(i, levels[i])
	env.adjustment_enabled = true
	env.fog_enabled = true
	env.fog_sky_affect = 0.0
	env.fog_aerial_perspective = 0.0


## Colour grade: a tint into the shadows, one into the lights, a soft S curve. Black stays black.
static func _lut(shadow: Vector3, high: Vector3) -> ImageTexture3D:
	var slices: Array[Image] = []
	var step := 1.0 / float(LUT_SIZE - 1)
	for b in LUT_SIZE:
		var data := PackedByteArray()
		data.resize(LUT_SIZE * LUT_SIZE * 3)
		var i := 0
		for g in LUT_SIZE:
			for r in LUT_SIZE:
				var v := Vector3(r, g, b) * step
				var lum := v.dot(Vector3(0.2126, 0.7152, 0.0722))
				v = v.lerp(v * v * (Vector3(3, 3, 3) - 2.0 * v), 0.18)
				v += shadow * (smoothstep(0.0, 0.12, lum) * (1.0 - smoothstep(0.1, 0.6, lum)))
				v += high * smoothstep(0.35, 0.9, lum)
				# AgX turns bright colours pale: give the lights their colour back. Whites and greys stay.
				v = v.clamp(Vector3.ZERO, Vector3.ONE)
				var top := maxf(v.x, maxf(v.y, v.z))
				var chroma := top - minf(v.x, minf(v.y, v.z))
				# only the washed out ones: a colour that is still full stays as it is
				var k := 1.0 + CHROMA_BACK * smoothstep(0.72, 0.95, top) * smoothstep(0.08, 0.22, chroma) \
						* (1.0 - smoothstep(0.35, 0.65, chroma))
				v = Vector3(top, top, top) - (Vector3(top, top, top) - v) * k
				data[i] = clampi(roundi(v.x * 255.0), 0, 255)
				data[i + 1] = clampi(roundi(v.y * 255.0), 0, 255)
				data[i + 2] = clampi(roundi(v.z * 255.0), 0, 255)
				i += 3
		slices.append(Image.create_from_data(LUT_SIZE, LUT_SIZE, false, Image.FORMAT_RGB8, data))
	var lut := ImageTexture3D.new()
	lut.create(Image.FORMAT_RGB8, LUT_SIZE, LUT_SIZE, LUT_SIZE, false, slices)
	return lut


func _cloud(count: int, box: float, small: float, large: float, strength: float, seed_value: int) -> MultiMeshInstance3D:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var quad := QuadMesh.new()
	quad.size = Vector2(2.0, 2.0)
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.mesh = quad
	mm.instance_count = count
	for i in count:
		mm.set_instance_transform(i, Transform3D.IDENTITY)
		mm.set_instance_custom_data(i, Color(rng.randf(), rng.randf(), rng.randf(), lerpf(small, large, pow(rng.randf(), 3.0))))
	var m := ShaderMaterial.new()
	m.shader = DUST_SHADER
	m.set_shader_parameter("box", box)
	m.set_shader_parameter("strength", strength)
	m.set_shader_parameter("pixel_angle", maxf(_pixel_angle, 0.001))
	if not _p.is_empty():
		m.set_shader_parameter("colour", _p["dust_color"] as Color)
	var mi := MultiMeshInstance3D.new()
	mi.multimesh = mm
	mi.material_override = m
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.custom_aabb = AABB(Vector3.ONE * -1.0e6, Vector3.ONE * 2.0e6)
	add_child(mi)
	return mi


## Three rocks of the game's own generator and mesher, as meshes and materials for MultiMeshes.
func _rocks_of(holder: Node3D) -> Array[Array]:
	if not _rock_cache.is_empty():
		return _rock_cache
	for spec: Array in [[5, 411], [7, 97], [9, 1201]]:
		var grid := AsteroidGen.make(spec[0] as int, spec[1] as int)
		var body := VoxelBody.new()
		holder.add_child(body)
		body.setup(grid, 1.0, true)
		body.flush_meshing()
		var parts: Array = []
		for n in body.find_children("*", "MeshInstance3D", true, false):
			var mi := n as MeshInstance3D
			if mi.mesh == null:
				continue
			var mesh := mi.mesh.duplicate() as ArrayMesh
			if mesh == null:
				continue
			parts.append({"mesh": _moved(mesh, body.global_transform.affine_inverse() * mi.global_transform, mi),
					"material": mi.material_override, "radius": (spec[0] as int) as float})
		holder.remove_child(body)
		body.queue_free()
		_rock_cache.append(parts)
	return _rock_cache


## `mesh` with `xf` baked into its points (a chunk sits at its own place inside the body), materials kept.
static func _moved(mesh: ArrayMesh, xf: Transform3D, from: MeshInstance3D) -> ArrayMesh:
	var out := ArrayMesh.new()
	for s in mesh.get_surface_count():
		var arrays := mesh.surface_get_arrays(s)
		var verts := arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array
		for i in verts.size():
			verts[i] = xf * verts[i]
		arrays[Mesh.ARRAY_VERTEX] = verts
		var flags := 0
		for c in 4:
			var shift := Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT + c * Mesh.ARRAY_FORMAT_CUSTOM_BITS
			flags |= mesh.surface_get_format(s) & (Mesh.ARRAY_FORMAT_CUSTOM_MASK << shift)
		out.add_surface_from_arrays(mesh.surface_get_primitive_type(s), arrays, [], {}, flags)
		var mat := from.get_surface_override_material(s)
		out.surface_set_material(s, mat if mat != null else mesh.surface_get_material(s))
	return out


func _place_rocks(field: Dictionary) -> void:
	var variants := field["variants"] as Array[Array]
	var meshes := field["meshes"] as Array[MultiMesh]
	var first: Array[int] = []
	var at_mesh := 0
	for parts: Array in variants:
		first.append(at_mesh)
		at_mesh += parts.size()
	for it: Dictionary in field["items"] as Array[Dictionary]:
		var v := it["v"] as int
		var parts: Array = variants[v]
		if parts.is_empty():
			continue
		var scale := (it["radius"] as float) / ((parts[0] as Dictionary)["radius"] as float)
		var basis := Basis(it["axis"] as Vector3, (it["phase"] as float) + (it["spin"] as float) * time).scaled(Vector3.ONE * scale)
		var xf := Transform3D(basis, (it["at"] as Vector3) + (it["drift"] as Vector3) * time)
		for k in parts.size():
			meshes[first[v] + k].set_instance_transform(it["n"] as int, xf)


# --- preset values ------------------------------------------------------------------------------

## The values every preset starts from; a preset writes over what differs.
static func _base() -> Dictionary:
	return {
		"sun": Vector3(0.80, 0.45, -0.40), "sun_color": Color(1.0, 0.94, 0.85), "sun_size": 0.011, "sun_power": 1.0,
		"sun_energy": 2.7, "flare": 1.0,
		"planet": Vector3(-0.52, -0.40, -0.75), "planet_radius": 27.0, "planet_turn": Vector3(0.35, 2.3, 0.15),
		"planet_gain": 1.0, "city_gain": 1.0, "planet_shine": Color(0.56, 0.69, 0.96), "planet_energy": 0.55,
		"atmo_color": Color(0.36, 0.62, 1.0), "dusk_color": Color(1.0, 0.45, 0.18),
		"ring_inner": 1.28, "ring_outer": 2.05, "ring_elevation": 13.0, "ring_roll": -16.0, "ring_opacity": 1.0,
		"ring_tint": Color(0.94, 0.95, 0.96),
		"void_color": Color(0.030, 0.045, 0.082), "neb_a": Color(0.07, 0.34, 0.46), "neb_b": Color(0.34, 0.16, 0.44),
		"neb_hot": Color(0.90, 0.62, 0.42), "neb_wisp": Color(0.24, 0.50, 0.70), "neb_gain": 1.0, "wisp_gain": 1.0,
		"dust_dark": 0.86, "neb_focus": Vector3(0.45, 0.25, -0.85), "neb_focus_gain": 0.7, "nebula_turn": Vector3(0.0, 0.0, 0.0),
		"star_gain": 1.0, "star_cloud": Color(0.46, 0.50, 0.72),
		"rig_top": Color(0.36, 0.45, 0.66), "rig_bottom": Color(0.24, 0.20, 0.20), "rig_lobe_a": Color(0.10, 0.45, 0.60),
		"rig_lobe_b": Color(0.34, 0.22, 0.42), "rig_gain": 1.0, "ambient": 0.75,
		"rim_color": Color(0.50, 0.70, 1.0), "rim_energy": 1.8,
		"fill_dir": Vector3(-0.8, -0.1, 0.5), "fill_color": Color(0.56, 0.60, 0.76), "fill_energy": 1.45,
		"wrap": 0.60, "wrap_tint": Color(0.22, 0.34, 0.55), "edge": 0.52,
		"fog_color": Color(0.05, 0.085, 0.15), "fog_density": 0.000045,
		"exposure": 1.0, "saturation": 1.08,
		"grade_shadow": Vector3(-0.008, 0.004, 0.020), "grade_high": Vector3(0.026, 0.006, -0.022),
		"dust_color": Color(0.55, 0.66, 0.85),
	}


static func _preset(name: String) -> Dictionary:
	var p := _base()
	var over: Dictionary = {}
	match name:
		"dawn":
			over = {
				"planet": Vector3(0.22, -0.50, -0.84), "planet_radius": 31.0, "planet_turn": Vector3(0.25, 0.7, 0.1),
				"rise": 0.45, "rise_up": Vector3(-0.5, 1.0, 0.0), "city_gain": 1.8,
				"sun_color": Color(1.0, 0.86, 0.66), "sun_energy": 2.8, "sun_size": 0.010, "sun_power": 1.15, "flare": 1.25,
				"ring_elevation": 9.0, "ring_roll": -13.0,
				"neb_a": Color(0.08, 0.22, 0.45), "neb_b": Color(0.40, 0.15, 0.34), "neb_gain": 0.8,
				"neb_focus": Vector3(0.7, 0.45, -0.55), "nebula_turn": Vector3(0.2, 1.1, 0.0),
				"rim_color": Color(1.0, 0.66, 0.40), "rim_energy": 1.7, "ambient": 0.75,
				"wrap_tint": Color(0.40, 0.28, 0.24),
				"fog_color": Color(0.085, 0.060, 0.085),
				"grade_shadow": Vector3(-0.006, 0.000, 0.022), "grade_high": Vector3(0.034, 0.008, -0.030),
			}
		"battle":
			over = {
				"plate_a": {"file": "neb_a.jpg", "dir": Vector3(0.45, 0.22, -0.86), "half": 46.0, "roll": 8.0, "gain": 0.40},
				"plate_b": {"file": "neb_a.jpg", "dir": Vector3(-0.62, -0.20, 0.76), "half": 55.0, "roll": 155.0, "gain": 0.30,
						"tint": Color(0.70, 0.85, 1.0), "sat": 0.65},
			}
		"inferno":
			over = {
				"sun": Vector3(-0.60, 0.26, -0.76), "sun_color": Color(1.0, 0.74, 0.52), "sun_energy": 2.8, "sun_power": 0.9,
				"planet": Vector3(0.62, -0.34, -0.71), "planet_radius": 21.0, "planet_turn": Vector3(-0.2, 4.0, 0.0),
				"planet_gain": 0.75, "planet_shine": Color(0.85, 0.42, 0.30), "planet_energy": 0.45,
				"atmo_color": Color(0.80, 0.34, 0.30), "dusk_color": Color(1.0, 0.24, 0.08),
				"ring_tint": Color(0.95, 0.66, 0.52), "ring_elevation": 10.0, "ring_roll": 18.0,
				"void_color": Color(0.055, 0.018, 0.026), "neb_a": Color(0.45, 0.045, 0.035), "neb_b": Color(0.24, 0.04, 0.13),
				"neb_hot": Color(1.0, 0.42, 0.10), "neb_wisp": Color(0.70, 0.14, 0.08), "neb_gain": 0.90, "wisp_gain": 1.0,
				"dust_dark": 0.96, "neb_focus": Vector3(-0.3, 0.1, -0.95), "neb_focus_gain": 0.65,
				"nebula_turn": Vector3(0.5, 2.6, 0.3), "star_gain": 0.6, "star_cloud": Color(0.60, 0.34, 0.30),
				"rig_top": Color(0.42, 0.30, 0.36), "rig_bottom": Color(0.24, 0.11, 0.10), "rig_lobe_a": Color(0.66, 0.16, 0.11),
				"rig_lobe_b": Color(0.42, 0.14, 0.24), "ambient": 0.85,
				"rim_color": Color(1.0, 0.40, 0.22), "rim_energy": 2.0,
				"fill_dir": Vector3(0.7, -0.2, 0.65), "fill_color": Color(0.50, 0.68, 0.86), "fill_energy": 1.8,
				"wrap": 0.55, "wrap_tint": Color(0.52, 0.18, 0.10),
				"fog_color": Color(0.13, 0.024, 0.018), "fog_density": 0.00007,
				"grade_shadow": Vector3(0.012, -0.003, 0.006), "grade_high": Vector3(0.020, 0.004, -0.018),
				"dust_color": Color(1.0, 0.45, 0.28),
				"plate_a": {"file": "neb_a.jpg", "dir": Vector3(-0.28, 0.12, -0.95), "half": 56.0, "roll": 96.0, "gain": 0.34,
						"tint": Color(1.0, 0.26, 0.14), "sat": 0.45},
				"plate_b": {"file": "neb_a.jpg", "dir": Vector3(0.65, 0.3, 0.70), "half": 52.0, "roll": -70.0, "gain": 0.26,
						"tint": Color(1.0, 0.30, 0.20), "sat": 0.40},
			}
		"lumen":
			over = {
				"sun": Vector3(-0.72, 0.50, -0.30), "sun_color": Color(0.82, 0.93, 1.0), "sun_energy": 2.4,
				"planet": Vector3(0.52, -0.52, -0.68), "planet_radius": 25.0, "planet_turn": Vector3(0.1, 5.2, -0.2),
				"planet_shine": Color(0.30, 0.80, 0.90), "atmo_color": Color(0.26, 0.82, 0.90),
				"ring_tint": Color(0.82, 0.94, 1.0), "ring_roll": 14.0,
				"void_color": Color(0.018, 0.050, 0.068), "neb_a": Color(0.02, 0.50, 0.46), "neb_b": Color(0.22, 0.14, 0.58),
				"neb_hot": Color(0.55, 1.0, 0.90), "neb_wisp": Color(0.12, 0.68, 0.66), "neb_gain": 1.1,
				"neb_focus": Vector3(0.2, 0.3, -0.93), "nebula_turn": Vector3(-0.4, 4.2, 0.2),
				"star_cloud": Color(0.40, 0.66, 0.74),
				"rig_top": Color(0.18, 0.56, 0.66), "rig_bottom": Color(0.14, 0.16, 0.28), "rig_lobe_a": Color(0.05, 0.66, 0.60),
				"rig_lobe_b": Color(0.34, 0.18, 0.62), "ambient": 0.85,
				"rim_color": Color(0.30, 1.0, 0.86), "rim_energy": 1.9,
				"fill_dir": Vector3(0.75, -0.2, 0.6), "fill_color": Color(0.54, 0.50, 0.92), "fill_energy": 1.4,
				"wrap_tint": Color(0.10, 0.52, 0.50),
				"fog_color": Color(0.020, 0.100, 0.115), "fog_density": 0.00006,
				"grade_shadow": Vector3(-0.012, 0.010, 0.020), "grade_high": Vector3(-0.012, 0.012, 0.008),
				"dust_color": Color(0.35, 0.95, 0.88),
				"plate_a": {"file": "neb_a.jpg", "dir": Vector3(-0.12, 0.3, -0.95), "half": 54.0, "roll": -14.0, "gain": 0.75,
						"tint": Color(0.55, 1.0, 0.95), "sat": 0.6},
				"plate_b": {"file": "neb_a.jpg", "dir": Vector3(0.5, 0.2, 0.85), "half": 55.0, "roll": -130.0, "gain": 0.35,
						"tint": Color(0.60, 0.80, 1.0), "sat": 0.7},
			}
		"after":
			over = {
				"sun": Vector3(0.52, 0.13, -0.84), "sun_color": Color(1.0, 0.80, 0.55), "sun_energy": 2.9, "sun_power": 1.1,
				"planet": Vector3(-0.34, -0.70, -0.63), "planet_radius": 40.0, "planet_turn": Vector3(0.5, 1.6, -0.1),
				"planet_gain": 1.0, "planet_shine": Color(0.70, 0.66, 0.74), "planet_energy": 0.6, "city_gain": 2.2,
				"ring_elevation": 11.0, "ring_roll": -24.0,
				"neb_a": Color(0.16, 0.20, 0.36), "neb_b": Color(0.34, 0.18, 0.20), "neb_hot": Color(1.0, 0.72, 0.46),
				"neb_gain": 0.75, "neb_focus": Vector3(0.55, 0.15, -0.82), "nebula_turn": Vector3(0.1, 3.4, -0.2),
				"rig_top": Color(0.34, 0.38, 0.60), "rig_bottom": Color(0.30, 0.20, 0.17), "rig_lobe_a": Color(0.40, 0.28, 0.20),
				"rig_lobe_b": Color(0.24, 0.20, 0.38),
				"rim_color": Color(1.0, 0.62, 0.34), "rim_energy": 1.6, "ambient": 0.75,
				"wrap_tint": Color(0.46, 0.30, 0.18),
				"fog_color": Color(0.12, 0.078, 0.066), "fog_density": 0.00004,
				"grade_shadow": Vector3(0.002, 0.000, 0.016), "grade_high": Vector3(0.036, 0.010, -0.034),
				"dust_color": Color(1.0, 0.76, 0.50),
				"plate_a": {"file": "neb_a.jpg", "dir": Vector3(0.1, 0.45, -0.89), "half": 52.0, "roll": -118.0, "gain": 0.22,
						"tint": Color(1.0, 0.82, 0.70), "sat": 0.6},
			}
	p.merge(over, true)
	return p
