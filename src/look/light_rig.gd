class_name LightRig
extends Node3D
## The one owner of the light of a scene: sun, fill lights, ambient, sky, fog, tone, glow and grade. Whoever enters a star
## system says what its sky looks like (`show_home`, `show_system`); nothing else writes these values.
## PLAIN is the plain look: a near black ambient, ACES, the sun and a cool rim light (Tuning). With the look on the sky lights
## the shadow sides, AgX tones the picture, and in build mode two more lights travel with the camera (the dock light).
## The lamps themselves belong to `LightManager`; their values are in this block.

# --- sun and fills (look on) ---
const SUN_ENERGY := 2.4
## Apparent size of the sun in degrees: above 0 the shadows get softer with distance from what casts them.
const SUN_SOFTNESS := 0.35
## At 1 a bright hull that mirrors the sun burns out to a white patch without a seam; this keeps the glint and the plates.
const SUN_SPECULAR := 0.35
const SHADOW_ATLAS_FULL := 8192
const SHADOW_ATLAS_REDUCED := 4096
const SHADOW_SPLITS := Vector3(0.07, 0.18, 0.42)
const SHADOW_NORMAL_BIAS := 1.4
const SHADOW_BIAS := 0.04
## The cool light from behind, opposite the sun: draws the silhouette.
const RIM_ENERGY := 0.45
const RIM_COLOUR := Color(0.45, 0.68, 1.0)
## Nebula bounce from below: keeps the undersides apart from each other.
const BOUNCE_ENERGY := 0.14
const BOUNCE_COLOUR := Color(0.45, 0.55, 0.85)
# --- sky light ---
const AMBIENT_ENERGY := 0.55
## Faint visible nebula in the two directions the coloured sky light comes from.
const HAZE := 0.085
## The two coloured lobes of the sky light where no nebula tints them (the defaults of sky.gdshader).
const LOBE_A := Color(0.12, 0.45, 0.58)
const LOBE_B := Color(0.30, 0.23, 0.36)
## How far the thickest nebula pulls the lobes towards its own colour; their brightness stays.
const NEBULA_PULL := 0.85
# --- ambient occlusion and screen space light ---
const SSAO_RADIUS := 1.4
const SSAO_INTENSITY := 3.2
const SSAO_POWER := 1.6
const SSAO_LIGHT_AFFECT := 0.25
const SSIL_RADIUS := 4.0
const SSIL_INTENSITY := 1.0
# --- tone, glow, grade ---
const EXPOSURE := 1.0
const WHITE := 8.0
const AGX_CONTRAST := 1.4
const GLOW_INTENSITY := 0.85
## 0: with any bloom every lit surface glows a little.
const GLOW_BLOOM := 0.0
## Above what a sunlit white plate reaches, so only lamps, beams and hard glints glow.
const GLOW_THRESHOLD := 1.05
## The two widest levels stay faint: more of them turns a mining beam into a fog bank.
const GLOW_LEVELS: Array[float] = [0.0, 0.8, 0.9, 0.6, 0.2, 0.08, 0.0]
## Grade: blue into the shadows, amber into the highlights, a gentle S curve.
const GRADE_SHADOW := Vector3(-0.008, 0.004, 0.018)
const GRADE_HIGH := Vector3(0.025, 0.006, -0.022)
const GRADE_CONTRAST := 0.16
const GRADE_SATURATION := 1.06
const LUT_SIZE := 17
# --- dock light (build mode) ---
const DOCK_KEY_ENERGY := 1.15
const DOCK_KEY_COLOUR := Color(0.90, 0.95, 1.0)
const DOCK_FILL_ENERGY := 0.6
const DOCK_FILL_COLOUR := Color(1.0, 0.88, 0.76)
## Ambient, sun and glow while building, the fade in seconds.
const DOCK_AMBIENT := 1.6
const DOCK_SUN := 0.6
const DOCK_GLOW := 0.6
const DOCK_SUN_SPECULAR := 0.2
const DOCK_FADE := 0.35
## Share of the ambient light that stays when the inspector turns the studio light off.
const STUDIO_OFF_AMBIENT := 0.08
# --- lamps (LightManager) ---
## Real lights alive at once, LIGHT blocks, windows and lit modules together.
const LIGHT_BUDGET_FULL := 48
const LIGHT_BUDGET_REDUCED := 32
## Lights further from the camera than this get none.
const LIGHT_REACH := 220.0
## Of those, how many throw shadows (FULL only).
const LIGHT_SHADOWS := 6
## A light that is on (or casts a shadow) counts as this much nearer than it is, so it does not flicker in and out.
const LIGHT_KEEP := 0.7
const LIGHT_FADE := 0.3
## Flat near the lamp: a wall right beside it is not burnt out. Low specular: no white ball on that wall.
const LIGHT_ATTENUATION := 0.9
const LIGHT_SPECULAR := 0.08
const LAMP_RANGE := 11.0
const LAMP_ENERGY := 1.15
## Windows and lit modules: block id -> [colour, energy, range]. One light per cube of `WINDOW_CLUSTER` metres.
const WINDOW_LIGHTS := {
	Blocks.GLASS: [Color(1.0, 0.72, 0.42), 1.1, 5.0],
	Blocks.REFINERY: [Color(1.0, 0.48, 0.16), 2.2, 7.0],
	Blocks.ASSEMBLER: [Color(0.35, 0.85, 1.0), 1.8, 7.0],
	Blocks.STORAGE: [Color(0.25, 0.9, 0.8), 0.9, 5.0],
}
const WINDOW_CLUSTER := 4.0

const SKY := preload("res://src/world/sky.gdshader")
const HOME_SUN_DEG := Vector3(-35.0, -40.0, 0.0)
const ENV_PROPS: Array[String] = ["ambient_light_source", "ambient_light_sky_contribution", "ambient_light_energy",
	"reflected_light_source", "ssao_enabled", "ssao_radius", "ssao_intensity", "ssao_power", "ssao_light_affect", "ssil_enabled",
	"ssil_radius", "ssil_intensity", "tonemap_mode", "tonemap_exposure", "tonemap_white", "tonemap_agx_contrast", "glow_intensity",
	"glow_bloom", "glow_hdr_threshold", "glow_blend_mode", "adjustment_enabled", "adjustment_saturation",
	"adjustment_color_correction", "background_energy_multiplier"]
const SUN_PROPS: Array[String] = ["light_angular_distance", "light_specular", "sky_mode", "directional_shadow_mode",
	"directional_shadow_split_1", "directional_shadow_split_2", "directional_shadow_split_3", "directional_shadow_blend_splits",
	"directional_shadow_max_distance", "shadow_normal_bias", "shadow_bias"]

static var _lut_cache: ImageTexture3D

var env := Environment.new()
var sun := DirectionalLight3D.new()
var rim := DirectionalLight3D.new()
## The game whose build mode switches the dock light on; null in the inspector.
var world: Main
## How far the dock light is on, 0 to 1.
var dock := 0.0

var _sky := ShaderMaterial.new()
var _shadow_distance: float
## Look on only: the nebula bounce and the two dock lights.
var _extra: Array[DirectionalLight3D] = []
var _studio := true
var _home := true
var _toward := Vector3.UP
var _sun_colour := Color.WHITE
var _tint := Color.WHITE
var _nebula := 0.0
var _nebula_colour := Color.BLACK
## The system's own sky (`SystemSky.of`); empty: the plain one of the values above.
var _look: Dictionary = {}


func _init(shadow_distance := 350.0) -> void:
	var t := Tuning.g()
	_shadow_distance = shadow_distance
	sun.name = "Sun"
	sun.shadow_enabled = true
	add_child(sun)
	rim.name = "Rim"
	rim.shadow_enabled = false
	rim.rotation_degrees = Vector3(25, 140, 0)
	add_child(rim)
	_sky.shader = SKY
	_sky.set_shader_parameter("panorama", load("res://assets/sky_panorama.png") as Texture2D)
	_sky.set_shader_parameter("panorama_gain", t.sky_panorama_gain)
	_sky.set_shader_parameter("star_gain", t.sky_star_gain)
	var sky := Sky.new()
	sky.sky_material = _sky
	env.background_mode = Environment.BG_SKY
	env.sky = sky
	env.glow_enabled = true
	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)


func _ready() -> void:
	apply()


## The sky of the home system.
func show_home() -> void:
	_home = true
	_write_system()


## The sky of another system: `toward` points at its sun, `look` is its `SystemSky.of`.
func show_system(toward: Vector3, sun_colour: Color, tint: Color, nebula: float, nebula_colour: Color,
		look: Dictionary = {}) -> void:
	_home = false
	_toward = toward
	_sun_colour = sun_colour
	_tint = tint
	_nebula = nebula
	_nebula_colour = nebula_colour
	_look = look
	_write_system()


## The inspector's switch for the sun and the fills.
func set_studio_light(on: bool) -> void:
	_studio = on
	_write_energies()


## Writes everything for the current `Look.level`; safe to call again after a switch.
func apply() -> void:
	var t := Tuning.g()
	var fresh_env := Environment.new()
	for p in ENV_PROPS:
		env.set(p, fresh_env.get(p))
	for i in 7:
		env.set_glow_level(i, fresh_env.get_glow_level(i))
	var fresh_light := DirectionalLight3D.new()
	for p in SUN_PROPS:
		sun.set(p, fresh_light.get(p))
		rim.set(p, fresh_light.get(p))
	fresh_light.free()
	var fresh_sky := Sky.new()
	env.sky.radiance_size = fresh_sky.radiance_size
	env.sky.process_mode = fresh_sky.process_mode
	for l in _extra:
		remove_child(l)
		l.queue_free()
	_extra.clear()
	dock = 0.0
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_energy = t.ambient_energy
	env.tonemap_mode = Environment.TONE_MAPPER_ACES
	env.tonemap_exposure = t.tonemap_exposure
	env.tonemap_white = t.tonemap_white
	env.glow_intensity = t.glow_intensity
	env.glow_bloom = t.glow_bloom
	env.glow_hdr_threshold = t.glow_hdr_threshold
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
	sun.directional_shadow_max_distance = _shadow_distance
	rim.light_color = t.rim_color
	_apply_renderer()
	if Look.on():
		_apply_look()
	_sky.set_shader_parameter("rig_light", Look.on())
	_sky.set_shader_parameter("haze", HAZE if Look.on() else 0.0)
	_write_system()
	set_process(Look.on())


func _apply_look() -> void:
	sun.light_angular_distance = SUN_SOFTNESS
	if Look.full():
		sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
		sun.directional_shadow_split_1 = SHADOW_SPLITS.x
		sun.directional_shadow_split_2 = SHADOW_SPLITS.y
		sun.directional_shadow_split_3 = SHADOW_SPLITS.z
	sun.directional_shadow_blend_splits = true
	sun.shadow_normal_bias = SHADOW_NORMAL_BIAS
	sun.shadow_bias = SHADOW_BIAS
	rim.light_color = RIM_COLOUR
	rim.light_specular = 0.7
	rim.sky_mode = DirectionalLight3D.SKY_MODE_LIGHT_ONLY
	_extra = [_directional(BOUNCE_COLOUR, 0.2), _directional(DOCK_KEY_COLOUR, 0.6), _directional(DOCK_FILL_COLOUR, 0.25)]
	_extra[1].visible = false
	_extra[2].visible = false

	# The sky: the visible one stays dark, its radiance map (ambient and reflections) sees the rig of sky.gdshader.
	env.sky.radiance_size = Sky.RADIANCE_SIZE_128
	env.sky.process_mode = Sky.PROCESS_MODE_QUALITY
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.reflected_light_source = Environment.REFLECTION_SOURCE_SKY

	env.ssao_enabled = true
	env.ssao_radius = SSAO_RADIUS
	env.ssao_intensity = SSAO_INTENSITY
	env.ssao_power = SSAO_POWER
	env.ssao_light_affect = SSAO_LIGHT_AFFECT
	env.ssil_enabled = Look.full()
	env.ssil_radius = SSIL_RADIUS
	env.ssil_intensity = SSIL_INTENSITY

	env.tonemap_mode = Environment.TONE_MAPPER_AGX
	env.tonemap_exposure = EXPOSURE
	env.tonemap_white = WHITE
	env.tonemap_agx_contrast = AGX_CONTRAST
	env.glow_bloom = GLOW_BLOOM
	env.glow_hdr_threshold = GLOW_THRESHOLD
	env.glow_blend_mode = Environment.GLOW_BLEND_MODE_SCREEN
	for i in GLOW_LEVELS.size():
		env.set_glow_level(i, GLOW_LEVELS[i])
	env.adjustment_enabled = true
	env.adjustment_saturation = GRADE_SATURATION
	env.adjustment_color_correction = grade_lut()


## Settings of the renderer and the screen, not of the scene: PLAIN gets the project's own back.
func _apply_renderer() -> void:
	var on := Look.on()
	var atlas := SHADOW_ATLAS_FULL if Look.full() else SHADOW_ATLAS_REDUCED
	RenderingServer.directional_shadow_atlas_set_size(atlas if on else _setting("lights_and_shadows/directional_shadow/size"),
			_setting("lights_and_shadows/directional_shadow/16_bits") != 0)
	RenderingServer.directional_soft_shadow_filter_set_quality((RenderingServer.SHADOW_QUALITY_SOFT_MEDIUM if on
			else _setting("lights_and_shadows/directional_shadow/soft_shadow_filter_quality")) as RenderingServer.ShadowQuality)
	RenderingServer.positional_soft_shadow_filter_set_quality((RenderingServer.SHADOW_QUALITY_SOFT_LOW if on
			else _setting("lights_and_shadows/positional_shadow/soft_shadow_filter_quality")) as RenderingServer.ShadowQuality)
	if on:
		RenderingServer.environment_set_ssao_quality(RenderingServer.ENV_SSAO_QUALITY_MEDIUM, false, 0.5, 2, 200.0, 400.0)
		RenderingServer.environment_set_ssil_quality(RenderingServer.ENV_SSIL_QUALITY_MEDIUM, true, 0.5, 4, 200.0, 400.0)
	var view := get_viewport()
	view.positional_shadow_atlas_size = 4096 if on else _setting("lights_and_shadows/positional_shadow/atlas_size")
	view.use_debanding = on or _setting("anti_aliasing/quality/use_debanding") != 0


static func _setting(name: String) -> int:
	return ProjectSettings.get_setting_with_override("rendering/" + name) as int


func _directional(colour: Color, specular: float) -> DirectionalLight3D:
	var l := DirectionalLight3D.new()
	l.light_energy = 0.0
	l.light_color = colour
	l.light_specular = specular
	l.shadow_enabled = false
	l.sky_mode = DirectionalLight3D.SKY_MODE_LIGHT_ONLY
	add_child(l)
	return l


## Sun, sky, fog and ambient colour of the system shown.
func _write_system() -> void:
	var t := Tuning.g()
	if _home:
		sun.rotation_degrees = HOME_SUN_DEG
		sun.light_color = t.sun_color
		env.ambient_light_color = t.ambient_color
	else:
		var up := Vector3.RIGHT if absf(_toward.y) > 0.98 else Vector3.UP
		sun.basis = Basis.looking_at(-_toward, up)
		sun.light_color = _sun_colour
		env.ambient_light_color = t.ambient_color.lerp(_tint, 0.3)
	# null = the shader's own default, which is the home sky.
	var own := {} if _home else _look
	var strength: Variant = null if _home else own.get("nebula", _nebula)
	var colour_a := own.get("nebula_a", _nebula_colour) as Color
	var colour_b := own.get("nebula_b", _nebula_colour.lerp(_tint, 0.5)) as Color
	_sky.set_shader_parameter("sun_dir", sun.basis.z if _home else _toward)
	_sky.set_shader_parameter("sun_color", null if _home else _sun_colour)
	_sky.set_shader_parameter("nebula_strength", strength)
	_sky.set_shader_parameter("nebula_color_a", null if _home else colour_a)
	_sky.set_shader_parameter("nebula_color_b", null if _home else colour_b)
	for p: String in ["panorama_yaw", "panorama_tint", "panorama_hue", "star_density", "band_normal", "sun_size", "sun_glare"]:
		_sky.set_shader_parameter(p, own.get(p))
	var t_gain := t.sky_panorama_gain
	_sky.set_shader_parameter("panorama_gain", own.get("panorama_gain", t_gain))
	_sky.set_shader_parameter("star_gain", t.sky_star_gain * (own.get("star_gain", 1.0) as float))
	# the light on the hulls takes the sky's colour as strongly as the sky shows it
	var pull := 0.0 if _home else (strength as float) * NEBULA_PULL * (0.6 if own else 1.0)
	_sky.set_shader_parameter("rig_lobe_a", _lobe(LOBE_A, colour_a, pull))
	_sky.set_shader_parameter("rig_lobe_b", _lobe(LOBE_B, colour_b, pull))
	env.fog_enabled = not _home and _nebula > 0.05
	env.fog_sky_affect = 0.0
	env.fog_light_color = colour_a.darkened(0.5)
	env.fog_density = 0.00002 + 0.00012 * _nebula
	if _extra.size() > 0:
		var from := (-sun.basis.z * 0.6 + Vector3.DOWN * 0.8).normalized()
		_extra[0].basis = Basis.looking_at(-from, Vector3.RIGHT)
	_write_energies()


## `base` pulled towards the hue of `nebula` by `pull`, as bright as before: a nebula colours the light, it does not dim it.
static func _lobe(base: Color, nebula: Color, pull: float) -> Color:
	if pull <= 0.0:
		return base
	var tinted := nebula * (base.get_luminance() / maxf(nebula.get_luminance(), 0.02))
	return base.lerp(tinted, pull).clamp()


## Everything that depends on the dock light or the studio switch.
func _write_energies() -> void:
	var t := Tuning.g()
	var on := 1.0 if _studio else 0.0
	if not Look.on():
		sun.light_energy = t.sun_energy * on
		rim.light_energy = t.rim_energy * on
		return
	sun.light_energy = SUN_ENERGY * lerpf(1.0, DOCK_SUN, dock) * on
	sun.light_specular = lerpf(SUN_SPECULAR, DOCK_SUN_SPECULAR, dock)
	rim.light_energy = RIM_ENERGY * on
	env.ambient_light_energy = lerpf(AMBIENT_ENERGY, DOCK_AMBIENT, dock) * (1.0 if _studio else STUDIO_OFF_AMBIENT)
	env.glow_intensity = GLOW_INTENSITY * lerpf(1.0, DOCK_GLOW, dock)
	if _extra.size() < 3:
		return
	_extra[0].light_energy = BOUNCE_ENERGY * on
	_extra[1].light_energy = DOCK_KEY_ENERGY * dock * on
	_extra[2].light_energy = DOCK_FILL_ENERGY * dock * on
	_extra[1].visible = dock > 0.0
	_extra[2].visible = dock > 0.0


func _process(delta: float) -> void:
	var building := world != null and world.build != null and world.build.active
	var want := 1.0 if building else 0.0
	if dock != want:
		dock = move_toward(dock, want, delta / DOCK_FADE)
		_write_energies()
	if dock <= 0.0:
		return
	# The dock lights travel with the camera, so no side the player turns to is black.
	var cam := get_viewport().get_camera_3d()
	if cam != null:
		var b := cam.global_basis.orthonormalized()
		_extra[1].global_basis = b * Basis.from_euler(Vector3(deg_to_rad(-32.0), deg_to_rad(-38.0), 0.0))
		_extra[2].global_basis = b * Basis.from_euler(Vector3(deg_to_rad(18.0), deg_to_rad(55.0), 0.0))


## The colour grade as a lookup table, built once per process (a few milliseconds).
static func grade_lut() -> ImageTexture3D:
	if _lut_cache != null:
		return _lut_cache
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
				v = v.lerp(v * v * (Vector3(3, 3, 3) - 2.0 * v), GRADE_CONTRAST)
				# Pure black stays black.
				v += GRADE_SHADOW * (smoothstep(0.0, 0.12, lum) * (1.0 - smoothstep(0.1, 0.6, lum)))
				v += GRADE_HIGH * smoothstep(0.35, 0.9, lum)
				data[i] = clampi(roundi(v.x * 255.0), 0, 255)
				data[i + 1] = clampi(roundi(v.y * 255.0), 0, 255)
				data[i + 2] = clampi(roundi(v.z * 255.0), 0, 255)
				i += 3
		slices.append(Image.create_from_data(LUT_SIZE, LUT_SIZE, false, Image.FORMAT_RGB8, data))
	_lut_cache = ImageTexture3D.new()
	_lut_cache.create(Image.FORMAT_RGB8, LUT_SIZE, LUT_SIZE, LUT_SIZE, false, slices)
	return _lut_cache
