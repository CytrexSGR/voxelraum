class_name BattleFx
extends Node3D
## Destruction for the battle film and, later, the game: blasts, shock rings, sparks, glowing voxel debris, wounds that keep
## burning and the death of a whole ship. Everything is a function of the time since it began and of the seed, so the same
## calls at the same times give the same picture. Time runs with `_process`; set `manual` and call `advance` to drive it.
##
## Scale: film units are metres. `radius` of a blast is the radius its fireball reaches; how long it burns follows from it
## (a big one is slow), so a 900 m blast reads as big and a 5 m one as small.

## A blast lit the scene. The stage may hand this to the sky (`BattleSky.flash`).
signal flashed(pos: Vector3, colour: Color, energy: float, seconds: float)
## The final blast of `death`: the craft is hidden from now on and its pieces drift.
signal died(craft: Node3D)
## Something to hear, at the moment it happens: "blast_small" / "blast_ship" / "blast_capital" / "blast_reactor"
## (size: fireball radius), "shockwave" (size: reach), "death_start" / "death" (size: ship length). Metres, seconds.
signal cue(kind: String, pos: Vector3, size: float, seconds: float)

const VOLUME_SHADER := preload("res://src/fx/battle/fx_volume.gdshader")
const FLASH_SHADER := preload("res://src/fx/battle/fx_flash.gdshader")
const RING_SHADER := preload("res://src/fx/battle/fx_ring.gdshader")
const STREAK_SHADER := preload("res://src/fx/battle/fx_streak.gdshader")
const CHUNK_SHADER := preload("res://src/fx/battle/fx_chunk.gdshader")
const PUFF_SHADER := preload("res://src/fx/battle/fx_puff.gdshader")
const SHAFT_SHADER := preload("res://src/fx/battle/fx_shaft.gdshader")
const JET_SHADER := preload("res://src/fx/battle/fx_jet.gdshader")
const CRACK_SHADER := preload("res://src/fx/battle/fx_crack.gdshader")
const WRECK := preload("res://src/fx/battle/fx_wreck.gd")
const NOISE_PATH := "res://assets/battle/fx/noise3d.bin"
const NOISE_SIZE := 96

const LIGHTS := 20
## Longest step of the things that emit over time; `advance` splits a longer one.
const MAX_STEP := 1.0 / 60.0
## Puffs alive at once in the smoke behind wounds (a ring buffer).
const SMOKE_SLOTS := 3000
const SEEDS_MAX := 24

## Same seed and same calls = same picture.
@export var seed_value := 1
## True: nothing moves until `advance` is called.
var manual := false
## Seconds since the start (or the last `clear`).
var time := 0.0
## Zero: the strongest DirectionalLight3D of the tree lights the smoke. Else the direction towards the sun.
var sun_dir := Vector3.ZERO
var sun_colour := Color(1.0, 0.94, 0.86)
var sun_energy := 2.4
## Sky light on the shadow side of smoke.
var ambient_colour := Color(0.07, 0.09, 0.14)
## Scales the energy of the blast lights.
var light_scale := 1.0

var _calls := 0
var _frame := 0
var _items: Array[Item] = []
var _later: Array[Later] = []
var _lights: Array[OmniLight3D] = []
var _light_busy: PackedFloat32Array = PackedFloat32Array()
var _wounds: Array[Wound] = []
var _deaths: Array[Death] = []
## Volumes and smoke: they take the sun and, the volumes, their step count from the camera.
var _lit: Array[GeometryInstance3D] = []
var _sun: DirectionalLight3D
var _sun_search := 0
var _noise: ImageTexture3D
var _box_volume: BoxMesh
var _box_jet: ArrayMesh
var _quad: ArrayMesh
var _streak_quad: ArrayMesh
var _chunk_meshes: Array[ArrayMesh] = []
var _smoke: MultiMeshInstance3D
var _smoke_next := 0
var _smoke_mat: ShaderMaterial


## One running effect: `update(age)` every step until it is `life` seconds old, then its nodes go.
class Item:
	extends RefCounted
	var born := 0.0
	var life := 1.0
	var nodes: Array[Node] = []
	var update := Callable()


class Later:
	extends RefCounted
	var at := 0.0
	var run := Callable()


class Wound:
	extends RefCounted
	var root: Node3D
	var size := 1.0
	var born := 0.0
	var jet: MeshInstance3D
	var jet_mat: ShaderMaterial
	var rim_mat: ShaderMaterial
	var light: OmniLight3D
	var rng := RandomNumberGenerator.new()
	var next_puff := 0.0
	var next_spark := 0.0
	var next_lick := 0.0
	var phase := 0.0
	var strength := 1.0


func _ready() -> void:
	_noise = _load_noise()
	_box_volume = BoxMesh.new()
	_box_volume.size = Vector3.ONE * 2.9
	_box_jet = _box_mesh([AABB(Vector3(-0.5, 0.0, -0.5), Vector3.ONE)])
	_quad = _quad_mesh(Vector2(-0.5, -0.5), Vector2(0.5, 0.5))
	_streak_quad = _quad_mesh(Vector2(0.0, -0.5), Vector2(1.0, 0.5))
	_build_chunk_meshes()
	for i in LIGHTS:
		var l := OmniLight3D.new()
		l.visible = false
		l.shadow_enabled = false
		l.omni_attenuation = 0.8
		l.light_specular = 0.25
		add_child(l)
		_lights.append(l)
		_light_busy.append(0.0)
	_build_smoke()


func _process(delta: float) -> void:
	if not manual:
		advance(delta)


## Moves every effect on by `dt` seconds.
func advance(dt: float) -> void:
	var left := dt
	while left > 1e-6:
		var step := minf(left, MAX_STEP)
		left -= step
		time += step
		_run_later()
		_step_wounds(step)
		_step_items()
	_frame += 1
	_update_sun()
	_refresh_views()


## Removes every effect and starts the clock and the seed again.
func clear() -> void:
	for it in _items:
		for n in it.nodes:
			if is_instance_valid(n):
				n.queue_free()
	_items.clear()
	_later.clear()
	for w in _wounds:
		if is_instance_valid(w.root):
			w.root.queue_free()
	_wounds.clear()
	_deaths.clear()
	_lit.clear()
	for i in _lights.size():
		_lights[i].visible = false
		_light_busy[i] = 0.0
	var mm := _smoke.multimesh
	for i in mm.instance_count:
		mm.set_instance_custom_data(i, Color(0, 0, 0, -1000.0))
		mm.set_instance_color(i, Color(0, 0, 0.001, 0))
	_smoke_next = 0
	time = 0.0
	_calls = 0
	_frame = 0


func reseed(value: int) -> void:
	seed_value = value
	_calls = 0


# --- public effects ---------------------------------------------------------------------------

## A detonation with a fireball of `radius` metres. `kind`: "small" (a fighter), "ship", "capital", "reactor" (the white core of a
## great ship going up). `velocity` is that of what blew up; the cloud drifts on with it.
func blast(pos: Vector3, radius: float, kind := "ship", velocity := Vector3.ZERO) -> void:
	_detonate(pos, radius, kind, velocity, true)


## `rings` off: for the many blasts of a dying ship, which ends in one shock ring of its own.
func _detonate(pos: Vector3, radius: float, kind: String, velocity: Vector3, rings: bool) -> void:
	var rng := _rng()
	var r := maxf(radius, 0.2)
	var tau := tau_of(r)
	var drift := velocity * 0.85
	var lobes := 1
	var debris := 70
	var debris_chunks := 16
	var trails := 0
	var embers := 90
	var flash := 1.0
	var tint := Color(1.0, 0.72, 0.42)
	match kind:
		"small":
			lobes = 2
		"ship":
			lobes = 4
			debris = 240
			debris_chunks = 70
			trails = 6
			embers = 260
		"capital":
			lobes = 8
			debris = 420
			debris_chunks = 100
			trails = 8
			embers = 450
			flash = 1.15
		"reactor":
			lobes = 7
			debris = 620
			debris_chunks = 110
			trails = 8
			embers = 600
			flash = 1.7
			tint = Color(0.66, 0.8, 1.0)
		_:
			push_warning("BattleFx.blast: unknown kind '%s', taken as ship" % kind)
			lobes = 4
			debris = 240
			debris_chunks = 70
			trails = 6
			embers = 260

	cue.emit("blast_" + kind, pos, r, tau)
	_flash(rng, pos, r, tau, flash, tint, drift)
	_blast_light(pos, r, tau, flash, tint, drift)
	flashed.emit(pos, tint, 2.0 * flash, 0.35 * tau)

	# The fireball: one middle and lobes around it, so the outline is never a ball.
	_fireball(rng, pos, r * 0.92, tau, 0.0, drift, 1.0)
	var axis := _unit(rng)
	for i in lobes - 1:
		var dir := _unit(rng)
		if i % 2 == 0:
			dir = (axis * (1.0 if i % 4 == 0 else -1.0) + dir * 0.75).normalized()
		var reach := r * rng.randf_range(0.6, 1.1)
		var size := r * rng.randf_range(0.28, 0.56)
		var wait := rng.randf_range(0.02, 0.16) * tau
		if i >= 3:
			wait += rng.randf_range(0.05, 0.3) * tau
			reach *= 1.12
			size *= 0.82
		_fireball(rng, pos + dir * reach * 0.55, size, tau * 0.82, wait, drift + dir * reach * 0.42 / tau, 1.0)
	if kind == "reactor":
		# The core: a small, far too hot ball that is gone before the rest has grown.
		_fireball(rng, pos, r * 0.6, tau * 0.45, 0.0, drift, 1.35, Color(0.8, 0.95, 1.35), 2.0)

	# Splinters, embers, voxel debris and the burning pieces that pull smoke behind them.
	_streaks(rng, pos, drift, debris, r * 0.25, r * 0.7 / tau, r * 3.4 / tau, 0.35 * tau, 1.5 * tau, r * 0.007,
		0.9, 1.4, 0.85 / tau, 0.11 * tau, 0.0, 1.3)
	_streaks(rng, pos, drift, embers, r * 0.55, r * 0.08 / tau, r * 0.95 / tau, 1.6 * tau, 4.6 * tau, r * 0.0034,
		0.55, 0.95, 0.9 / tau, 0.035 * tau, 1.0, 0.85)
	var chunk_size := clampf(r * 0.036, 0.15, 10.0)
	_chunks(rng, pos, drift, debris_chunks, chunk_size, r * 0.5 / tau, r * 2.7 / tau, r * 0.35, 1.3, 1.35 * tau, 4.8 * tau,
		Color(0.28, 0.28, 0.3), Vector3.ZERO, PI)
	if trails > 0:
		_burning_pieces(rng, pos, drift, trails, r, tau)

	if rings and kind != "small":
		rng.seed = hash(Vector2i(rng.seed, 77))
		var normal := _ring_normal(rng, pos)
		var reach := 3.0 if kind == "ship" else 3.6
		if kind == "reactor":
			reach = 5.2
		_ring(pos, normal, r * reach, 1.05 * tau, 1.0, drift, rng.randf())
		if kind == "reactor":
			var second := normal.cross(_unit(rng)).normalized()
			_ring(pos, second, r * 3.0, 0.9 * tau, 0.24, drift, rng.randf())


## The thin ring a detonation pushes out, flat in the plane with `normal`, out to `radius` metres within `seconds`.
func shockwave(pos: Vector3, normal: Vector3, radius: float, seconds: float) -> void:
	cue.emit("shockwave", pos, radius, seconds)
	_ring(pos, normal, radius, seconds, 1.0, Vector3.ZERO, _rng().randf())


## A spray of `amount` hot sparks along `dir` (a hit, a short circuit).
func sparks(pos: Vector3, dir: Vector3, amount: int) -> void:
	if amount <= 0:
		return
	var rng := _rng()
	var d := dir.normalized() if dir.length_squared() > 1e-6 else Vector3.UP
	var reach := sqrt(float(amount)) * 1.6
	_streaks(rng, pos, Vector3.ZERO, amount, 0.0, reach * 0.6, reach * 3.2, 0.25, 0.95, 0.07, 0.85, 1.4, 1.4, 0.07, 0.0, 1.0,
		d, 0.75)


## Glowing voxel debris of `colour` that cools: `amount` pieces thrown out with up to `speed` m/s.
func chunks(pos: Vector3, amount: int, speed: float, colour: Color) -> void:
	if amount <= 0:
		return
	var rng := _rng()
	_chunks(rng, pos, Vector3.ZERO, amount, 1.0, speed * 0.25, speed, 0.5, 1.15, 1.6, 7.0, colour, Vector3.ZERO, PI)


## A burning hole that stays: a glowing voxel rim, fire venting along `normal`, smoke, sparks and a flickering light, `size`
## metres across. Returns its node (a child of `parent`); free it to close the wound.
func wound(parent: Node3D, local_pos: Vector3, normal: Vector3, size: float) -> Node3D:
	var w := Wound.new()
	w.rng.seed = _next_seed()
	w.size = maxf(size, 0.3)
	w.born = time
	w.phase = w.rng.randf() * 100.0
	var root := Node3D.new()
	root.name = "Wound"
	var n := normal.normalized() if normal.length_squared() > 1e-6 else Vector3.UP
	root.transform = Transform3D(_basis_up(n), local_pos)
	parent.add_child(root)
	w.root = root
	_wound_rim(w)
	var jet := MeshInstance3D.new()
	jet.mesh = _box_jet
	var mat := ShaderMaterial.new()
	mat.shader = JET_SHADER
	mat.set_shader_parameter(&"noise_tex", _noise)
	mat.set_shader_parameter(&"seed", w.rng.randf() * 7.0)
	mat.render_priority = 1
	jet.material_override = mat
	jet.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	jet.scale = Vector3(w.size * 2.8, w.size * 6.5, w.size * 2.8)
	jet.rotation.y = w.rng.randf() * TAU
	root.add_child(jet)
	w.jet = jet
	w.jet_mat = mat
	var l := OmniLight3D.new()
	l.position = Vector3(0.0, w.size * 0.6, 0.0)
	l.light_color = Color(1.0, 0.48, 0.14)
	l.omni_range = w.size * 9.0
	l.omni_attenuation = 1.0
	l.light_specular = 0.2
	root.add_child(l)
	w.light = l
	w.next_puff = time
	w.next_spark = time + w.rng.randf_range(0.05, 0.4)
	_wounds.append(w)
	return root


## The death of a ship of `length_m` metres over about `seconds`: blasts walk along the hull, light breaks out of the seams,
## then the core goes up, the hull falls into pieces that drift apart, and `craft` is hidden.
func death(craft: Node3D, length_m: float, seconds: float) -> void:
	var d := Death.new()
	d.fx = self
	d.rng.seed = _next_seed()
	_deaths.append(d)
	cue.emit("death_start", craft.global_position, length_m, seconds)
	d.begin(craft, maxf(length_m, 4.0), maxf(seconds, 0.5))


# --- timing and views -------------------------------------------------------------------------

## A plane roughly level, but tipped far enough towards the camera of this moment that the ring reads as a ring.
func _ring_normal(rng: RandomNumberGenerator, pos: Vector3) -> Vector3:
	var n := Vector3(rng.randf_range(-0.35, 0.35), 1.0, rng.randf_range(-0.35, 0.35)).normalized()
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return n
	var view := (cam.global_position - pos).normalized()
	var facing := n.dot(view)
	if absf(facing) < 0.3:
		n = (n + view * (0.34 - facing)).normalized()
	return n


## The time scale of a blast of this radius: bigger is slower.
static func tau_of(radius: float) -> float:
	return clampf(pow(maxf(radius, 0.2) / 20.0, 0.4), 0.45, 4.5)


func at_time(wait: float, run: Callable) -> void:
	if wait <= 0.0:
		run.call()
		return
	var l := Later.new()
	l.at = time + wait
	l.run = run
	_later.append(l)


func _run_later() -> void:
	var i := 0
	while i < _later.size():
		var l := _later[i]
		if l.at <= time:
			_later.remove_at(i)
			l.run.call()
		else:
			i += 1


func _add_item(life: float, nodes: Array[Node], update: Callable) -> Item:
	var it := Item.new()
	it.born = time
	it.life = life
	it.nodes = nodes
	it.update = update
	_items.append(it)
	if update.is_valid():
		update.call(0.0)
	return it


func _step_items() -> void:
	var i := 0
	while i < _items.size():
		var it := _items[i]
		var age := time - it.born
		if age >= it.life:
			for n in it.nodes:
				if is_instance_valid(n):
					n.queue_free()
			_items.remove_at(i)
			continue
		if it.update.is_valid():
			it.update.call(age)
		i += 1


## What depends on the camera and the sun: the step count of the volumes and the light on smoke.
func _refresh_views() -> void:
	var sun := _sun_vector()
	var col := _sun_radiance()
	var amb := Vector3(ambient_colour.r, ambient_colour.g, ambient_colour.b)
	_smoke_mat.set_shader_parameter(&"now", time)
	_smoke_mat.set_shader_parameter(&"sun_dir_world", sun)
	_smoke_mat.set_shader_parameter(&"sun_colour", col)
	_smoke_mat.set_shader_parameter(&"ambient_colour", amb)
	var cam := get_viewport().get_camera_3d()
	var half := get_viewport().get_visible_rect().size.y * 0.5
	var zoom := half / tan(deg_to_rad(cam.fov if cam != null else 60.0) * 0.5)
	var i := 0
	while i < _lit.size():
		if not is_instance_valid(_lit[i]) or _lit[i].is_queued_for_deletion():
			_lit.remove_at(i)
			continue
		var mi := _lit[i]
		i += 1
		var mat := mi.material_override as ShaderMaterial
		mat.set_shader_parameter(&"sun_dir_world", sun)
		mat.set_shader_parameter(&"sun_colour", col)
		mat.set_shader_parameter(&"ambient_colour", amb)
		if mat.shader == VOLUME_SHADER and cam != null:
			var radius := mi.global_basis.x.length()
			var dist := maxf(cam.global_position.distance_to(mi.global_position), radius * 0.4)
			var px := radius / dist * zoom
			mat.set_shader_parameter(&"steps", clampi(int(px * 0.3) + 26, 26, 96))
			mat.set_shader_parameter(&"detail", smoothstep(14.0, 70.0, px))
			mat.set_shader_parameter(&"jitter", float(_frame % 61))
	for w in _wounds:
		if is_instance_valid(w.root):
			w.jet_mat.set_shader_parameter(&"jitter", float(_frame % 61))


func _update_sun() -> void:
	if sun_dir != Vector3.ZERO or (_sun != null and is_instance_valid(_sun)):
		return
	_sun_search -= 1
	if _sun_search > 0:
		return
	_sun_search = 30
	var best: DirectionalLight3D = null
	for n in get_tree().root.find_children("*", "DirectionalLight3D", true, false):
		var l := n as DirectionalLight3D
		if best == null or l.light_energy > best.light_energy:
			best = l
	_sun = best
	if best != null:
		_sun_search = 0


func _sun_vector() -> Vector3:
	if sun_dir != Vector3.ZERO:
		return sun_dir.normalized()
	if _sun != null and is_instance_valid(_sun):
		return _sun.global_basis.z.normalized()
	return Vector3(0.45, 0.6, 0.55).normalized()


func _sun_radiance() -> Vector3:
	var c := sun_colour
	var e := sun_energy
	if sun_dir == Vector3.ZERO and _sun != null and is_instance_valid(_sun):
		c = _sun.light_color
		e = _sun.light_energy
	var lin := c.srgb_to_linear()
	return Vector3(lin.r, lin.g, lin.b) * e


func _next_seed() -> int:
	_calls += 1
	return hash(Vector2i(seed_value, _calls))


func _rng() -> RandomNumberGenerator:
	var rng := RandomNumberGenerator.new()
	rng.seed = _next_seed()
	return rng


static func _unit(rng: RandomNumberGenerator) -> Vector3:
	var y := rng.randf_range(-1.0, 1.0)
	var a := rng.randf() * TAU
	var s := sqrt(maxf(1.0 - y * y, 0.0))
	return Vector3(cos(a) * s, y, sin(a) * s)


## A direction within `spread` radians of `axis`.
static func _cone(rng: RandomNumberGenerator, axis: Vector3, spread: float) -> Vector3:
	if spread >= PI - 0.01:
		return _unit(rng)
	var b := _basis_up(axis)
	var c := lerpf(1.0, cos(spread), rng.randf())
	var a := rng.randf() * TAU
	var s := sqrt(maxf(1.0 - c * c, 0.0))
	return b * Vector3(cos(a) * s, c, sin(a) * s)


static func _basis_up(up: Vector3) -> Basis:
	var y := up.normalized()
	var x := y.cross(Vector3.FORWARD if absf(y.z) < 0.9 else Vector3.RIGHT).normalized()
	return Basis(x, y, x.cross(y))


# --- fireball ---------------------------------------------------------------------------------

func _fireball(rng: RandomNumberGenerator, pos: Vector3, radius: float, tau: float, wait: float, velocity: Vector3,
		heat_scale: float, tint := Color(1, 1, 1), fade := 1.0) -> void:
	var seed_off := Vector3(rng.randf(), rng.randf(), rng.randf())
	var rot := Basis(_unit(rng), rng.randf() * TAU)
	var stretch := Vector3(rng.randf_range(0.88, 1.15), rng.randf_range(0.85, 1.1), rng.randf_range(0.88, 1.15))
	# Big clouds carry finer billows for their size: that is what makes them read as big.
	var billow := rng.randf_range(0.9, 1.1) * clampf(0.72 + log(maxf(radius, 1.0)) * 0.12, 0.85, 1.5)
	at_time(wait, _spawn_fireball.bind(seed_off, rot, stretch, pos, radius, tau, velocity, heat_scale, tint, fade, billow))


func _spawn_fireball(seed_off: Vector3, rot: Basis, stretch: Vector3, pos: Vector3, radius: float, tau: float,
		velocity: Vector3, heat_scale: float, tint: Color, fade: float, billow: float) -> void:
	var mi := MeshInstance3D.new()
	mi.mesh = _box_volume
	var mat := ShaderMaterial.new()
	mat.shader = VOLUME_SHADER
	mat.set_shader_parameter(&"noise_tex", _noise)
	mat.set_shader_parameter(&"seed_off", seed_off)
	mat.set_shader_parameter(&"billow", billow)
	mat.set_shader_parameter(&"soft_m", radius * 0.06)
	mat.set_shader_parameter(&"fire_tint", Vector3(tint.r, tint.g, tint.b))
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_lit.append(mi)
	add_child(mi)
	var update := func(age: float) -> void:
		var u := age / tau
		var grow := (0.2 + 0.8 * (1.0 - exp(-u * 3.6))) * (1.0 + 0.3 * u)
		var size := radius * grow
		mi.global_transform = Transform3D(rot * Basis.from_scale(stretch * size), pos + velocity * age)
		# White only for a moment, then fire with structure: a big blast that stays white is a ball of light, not fire.
		mat.set_shader_parameter(&"heat", (1.12 * exp(-u * 2.4) + 0.58 * exp(-u * 0.4)) * heat_scale)
		# Thins and tears apart early: late smoke that stays full reads as a ball of wool.
		var thin := 1.0 - 0.5 * smoothstep(0.8, 2.4, u * fade)
		mat.set_shader_parameter(&"density", (1.3 - 0.3 * smoothstep(0.0, 1.0, u)) * thin * (1.0 - smoothstep(1.6, 4.0, u * fade)))
		mat.set_shader_parameter(&"erode", smoothstep(0.4, 3.2, u * fade))
		mat.set_shader_parameter(&"soot", smoothstep(0.08, 0.9, u))
		mat.set_shader_parameter(&"hollow", 0.8 * smoothstep(0.2, 2.0, u))
		mat.set_shader_parameter(&"flow", 0.9 * (1.0 - exp(-u * 1.6)) + 0.14 * u)
	_add_item(4.0 * tau / fade, [mi], update)


# --- flash and light --------------------------------------------------------------------------

## The white flash of one blast. Every one has its own shape: the ellipse of its core, its rays, how much of a lens
## line it draws. Big ones are over sooner for their size, so that the fire can be seen.
func _flash(rng: RandomNumberGenerator, pos: Vector3, radius: float, tau: float, strength: float, tint: Color,
		velocity: Vector3) -> void:
	var mi := MeshInstance3D.new()
	mi.mesh = _quad
	var mat := ShaderMaterial.new()
	mat.shader = FLASH_SHADER
	mat.render_priority = 4
	var warm := rng.randf()
	var colour := tint.lerp(Color(1.0, 0.45, 0.14), warm * 0.5) if strength < 1.5 else tint
	mat.set_shader_parameter(&"colour", Vector3(colour.r, colour.g, colour.b))
	mat.set_shader_parameter(&"reach", radius * 1.1)
	mat.set_shader_parameter(&"noise_tex", _noise)
	mat.set_shader_parameter(&"seed", rng.randf())
	mat.set_shader_parameter(&"spin", rng.randf() * TAU)
	mat.set_shader_parameter(&"squash", rng.randf_range(1.0, 1.9))
	mat.set_shader_parameter(&"spike_n", float(rng.randi_range(2, 4)))
	mat.set_shader_parameter(&"spike_k", maxf(rng.randf_range(-0.5, 1.0), 0.0))
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.custom_aabb = AABB(Vector3.ONE * -radius * 8.0, Vector3.ONE * radius * 16.0)
	add_child(mi)
	var big := smoothstep(6.0, 28.0, radius)
	var line_k := rng.randf_range(0.06, 0.22) if rng.randf() < 0.75 else rng.randf_range(0.35, 0.55)
	var short := lerpf(1.0, 0.6, big)
	var update := func(age: float) -> void:
		var u := age / tau
		mi.global_position = pos + velocity * age
		mat.set_shader_parameter(&"size", radius * (3.4 + 3.2 * (1.0 - exp(-u * 9.0))) * sqrt(strength) * lerpf(1.0, 0.7, big))
		mat.set_shader_parameter(&"core", strength * (exp(-u / (0.07 * short)) * 1.1 + 0.02 * exp(-u / 0.3)) * lerpf(1.0, 0.75, big))
		mat.set_shader_parameter(&"halo", strength * (exp(-u / (0.11 * short)) + 0.04 * exp(-u / 0.45)) * lerpf(1.0, 0.7, big))
		mat.set_shader_parameter(&"line", line_k * strength * (exp(-u / 0.13) + 0.06 * exp(-u / 0.6)))
	_add_item(1.6 * tau, [mi], update)


## The pooled light that is free, else the one that ends soonest.
func _claim_light(seconds: float) -> OmniLight3D:
	var best := 0
	for i in _lights.size():
		if _light_busy[i] < _light_busy[best]:
			best = i
	_light_busy[best] = time + seconds
	var l := _lights[best]
	l.set_meta(&"claim", (l.get_meta(&"claim", 0) as int) + 1)
	l.visible = true
	return l


func _blast_light(pos: Vector3, radius: float, tau: float, strength: float, tint: Color, velocity: Vector3) -> void:
	var seconds := 2.4 * tau
	var l := _claim_light(seconds)
	var claim := l.get_meta(&"claim") as int
	l.omni_range = radius * 9.0 + 4.0
	var base := pow(maxf(radius, 1.0), 0.8) * light_scale
	var update := func(age: float) -> void:
		if (l.get_meta(&"claim") as int) != claim:
			return
		var u := age / tau
		l.global_position = pos + velocity * age
		var e := 16.0 * exp(-u / 0.09) + 5.0 * exp(-u / 0.55)
		l.light_energy = e * base * strength * (1.0 - smoothstep(1.8, 2.4, u))
		var hot := tint.lerp(Color(1.0, 0.55, 0.2), smoothstep(0.04, 0.35, u))
		l.light_color = hot.lerp(Color(1.0, 0.24, 0.05), smoothstep(0.5, 1.8, u))
		l.visible = u < 2.4
	_add_item(seconds + 0.02, [], update)


# --- ring -------------------------------------------------------------------------------------

func _ring(pos: Vector3, normal: Vector3, radius: float, seconds: float, power: float, velocity: Vector3, seed_f: float) -> void:
	var mi := MeshInstance3D.new()
	mi.mesh = _quad
	var mat := ShaderMaterial.new()
	mat.shader = RING_SHADER
	mat.render_priority = 2
	mat.set_shader_parameter(&"noise_tex", _noise)
	mat.set_shader_parameter(&"seed", seed_f * 9.0)
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)
	# The quad lies in its XY plane: its Z is the normal.
	var n := normal.normalized() if normal.length_squared() > 1e-6 else Vector3.UP
	var up := _basis_up(n)
	var basis_ring := Basis(up.x, up.z, -n) * Basis.from_scale(Vector3.ONE * radius * 2.0)
	var life := maxf(seconds, 0.05) * 1.6
	var update := func(age: float) -> void:
		var k := age / maxf(seconds, 0.05)
		var front := 0.95 * (1.0 - pow(1.0 - clampf(k / 1.6, 0.0, 1.0), 3.0))
		mi.global_transform = Transform3D(basis_ring, pos + velocity * age)
		mat.set_shader_parameter(&"front", front)
		# in shares of the front, or a young ring is a broad grey disc instead of an edge
		mat.set_shader_parameter(&"width", maxf(front * lerpf(0.022, 0.011, clampf(k, 0.0, 1.0)), 0.003))
		mat.set_shader_parameter(&"wake", front * (0.1 + 0.25 * clampf(k, 0.0, 1.0)))
		mat.set_shader_parameter(&"power", power * pow(1.0 - clampf(age / life, 0.0, 1.0), 2.6) * smoothstep(0.0, 0.04, k + 0.02))
	_add_item(life, [mi], update)


# --- streaks ----------------------------------------------------------------------------------

func _streaks(rng: RandomNumberGenerator, pos: Vector3, drift: Vector3, amount: int, start: float, speed_min: float,
		speed_max: float, life_min: float, life_max: float, width: float, temp_min: float, temp_max: float, drag: float,
		streak: float, flicker: float, power: float, axis := Vector3.UP, spread := PI) -> void:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.use_custom_data = true
	mm.mesh = _streak_quad
	mm.instance_count = amount
	# A few jets that carry more than their share: a burst is never even.
	var jets: Array[Vector3] = []
	for i in 7:
		jets.append(_cone(rng, axis, spread))
	for i in amount:
		var dir := _cone(rng, axis, spread)
		var quick := rng.randf()
		var speed := lerpf(speed_min, speed_max, quick * quick)
		if i % 3 == 0:
			dir = (jets[rng.randi() % jets.size()] + _unit(rng) * 0.16).normalized()
			speed *= 1.2
		var v := dir * speed + drift
		mm.set_instance_transform(i, Transform3D.IDENTITY)
		mm.set_instance_custom_data(i, Color(v.x, v.y, v.z, rng.randf_range(temp_min, temp_max)))
		mm.set_instance_color(i, Color(rng.randf() * life_min * 0.15, rng.randf_range(life_min, life_max),
			width * rng.randf_range(0.5, 1.7), start * rng.randf()))
	var mat := ShaderMaterial.new()
	mat.shader = STREAK_SHADER
	mat.render_priority = 3
	mat.set_shader_parameter(&"drag", drag)
	mat.set_shader_parameter(&"streak", streak)
	mat.set_shader_parameter(&"flicker", flicker)
	mat.set_shader_parameter(&"power", power)
	var mi := _multi(mm, mat, speed_max * 1.3 * minf(life_max, 1.0 / maxf(drag, 0.01)) + drift.length() * life_max + start + 5.0)
	mi.position = pos
	add_child(mi)
	var update := func(age: float) -> void:
		mat.set_shader_parameter(&"age", age)
	_add_item(life_max * 1.2, [mi], update)


func _multi(mm: MultiMesh, mat: ShaderMaterial, reach: float) -> MultiMeshInstance3D:
	var mi := MultiMeshInstance3D.new()
	mi.multimesh = mm
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.custom_aabb = AABB(Vector3.ONE * -reach, Vector3.ONE * reach * 2.0)
	mi.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	return mi


# --- voxel debris -----------------------------------------------------------------------------

func _chunks(rng: RandomNumberGenerator, pos: Vector3, drift: Vector3, amount: int, size: float, speed_min: float,
		speed_max: float, start: float, temp: float, cool: float, life: float, paint: Color, axis: Vector3, spread: float) -> void:
	var kinds := _chunk_meshes.size()
	for k in kinds:
		# Mostly single blocks, fewer of the larger bits of hull.
		var share: float = [0.46, 0.24, 0.18, 0.12][k]
		var n := maxi(roundi(amount * share), 1)
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_colors = true
		mm.use_custom_data = true
		mm.mesh = _chunk_meshes[k]
		mm.instance_count = n
		for i in n:
			var dir := _cone(rng, axis if axis != Vector3.ZERO else Vector3.UP, spread)
			var quick := rng.randf()
			var v := dir * lerpf(speed_min, speed_max, quick * quick) + drift
			var big := rng.randf()
			# The instance transform is identity; the start lies in the velocity: a piece begins at the rim.
			mm.set_instance_transform(i, Transform3D(Basis.IDENTITY, dir * start * rng.randf()))
			mm.set_instance_custom_data(i, Color(v.x, v.y, v.z, size * (0.45 + 1.9 * big * big * big * big)))
			mm.set_instance_color(i, Color(rng.randf() * 0.08, temp * rng.randf_range(0.6, 1.15), cool * rng.randf_range(0.5, 1.7),
				rng.randf_range(0.6, 7.0) / (1.0 + size * 0.5)))
		var mat := ShaderMaterial.new()
		mat.shader = CHUNK_SHADER
		mat.set_shader_parameter(&"life", life)
		mat.set_shader_parameter(&"drag", 0.16)
		mat.set_shader_parameter(&"paint", paint)
		var mi := _multi(mm, mat, speed_max * life * 0.8 + drift.length() * life + start + size * 3.0)
		mi.position = pos
		add_child(mi)
		var update := func(age: float) -> void:
			mat.set_shader_parameter(&"age", age)
		_add_item(life + 0.1, [mi], update)


## Big burning pieces that pull fire and smoke behind them.
func _burning_pieces(rng: RandomNumberGenerator, pos: Vector3, drift: Vector3, count: int, radius: float, tau: float) -> void:
	var puffs := 90
	var drag := 0.55 / tau
	var mm := _puff_multimesh(count * puffs)
	var i := 0
	var heads: Array[Vector3] = []
	for c in count:
		var v := _unit(rng) * radius * rng.randf_range(2.1, 3.7) / tau
		heads.append(v)
		var burn := rng.randf_range(1.0, 2.0) * tau
		var thick := rng.randf_range(0.65, 1.25)
		for k in puffs:
			var f := (float(k) + rng.randf() * 0.6) / float(puffs)
			var born := f * burn + 0.04 * tau
			var at := v * (1.0 - exp(-drag * born)) / drag + drift * born
			mm.set_instance_transform(i, Transform3D(Basis.IDENTITY, at + _unit(rng) * radius * 0.012))
			var push := v * exp(-drag * born) * 0.12 + _unit(rng) * radius * 0.04 / tau + drift
			mm.set_instance_custom_data(i, Color(push.x, push.y, push.z, born))
			var start := radius * 0.06 * thick * (1.0 - f * 0.5) * rng.randf_range(0.7, 1.3)
			mm.set_instance_color(i, Color(start, start * rng.randf_range(1.9, 3.0), rng.randf_range(1.2, 2.8) * tau,
				1.3 * (1.0 - f * 0.55)))
			i += 1
	var mat := _puff_material(0.92)
	mat.set_shader_parameter(&"drag", 0.8 / tau)
	mat.set_shader_parameter(&"cooling", 2.0 / tau)
	var mi := _multi(mm, mat, radius * 8.0 + drift.length() * 6.0 * tau)
	mi.position = pos
	_lit.append(mi)
	add_child(mi)
	var update := func(age: float) -> void:
		mat.set_shader_parameter(&"now", age)
	_add_item(4.6 * tau, [mi], update)
	# The burning heads: short bright streaks that lead the trails.
	var head_mm := MultiMesh.new()
	head_mm.transform_format = MultiMesh.TRANSFORM_3D
	head_mm.use_colors = true
	head_mm.use_custom_data = true
	head_mm.mesh = _streak_quad
	head_mm.instance_count = count
	for c in count:
		var v := heads[c] + drift
		head_mm.set_instance_transform(c, Transform3D.IDENTITY)
		head_mm.set_instance_custom_data(c, Color(v.x, v.y, v.z, 1.15))
		head_mm.set_instance_color(c, Color(0.02, 1.9 * tau, radius * 0.035, 0.0))
	var head_mat := ShaderMaterial.new()
	head_mat.shader = STREAK_SHADER
	head_mat.render_priority = 3
	head_mat.set_shader_parameter(&"drag", drag)
	head_mat.set_shader_parameter(&"streak", 0.05 * tau)
	head_mat.set_shader_parameter(&"power", 1.8)
	var head := _multi(head_mm, head_mat, radius * 8.0)
	head.position = pos
	add_child(head)
	var head_update := func(age: float) -> void:
		head_mat.set_shader_parameter(&"age", age)
	_add_item(2.2 * tau, [head], head_update)


# --- smoke ------------------------------------------------------------------------------------

func _puff_multimesh(n: int) -> MultiMesh:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.use_custom_data = true
	# The shader takes the quad from UV; the corners of `_quad` only give the instance its size for culling.
	mm.mesh = _quad
	mm.instance_count = n
	return mm


func _puff_material(opacity: float) -> ShaderMaterial:
	var mat := ShaderMaterial.new()
	mat.shader = PUFF_SHADER
	mat.set_shader_parameter(&"noise_tex", _noise)
	mat.set_shader_parameter(&"opacity", opacity)
	return mat


func _build_smoke() -> void:
	var mm := _puff_multimesh(SMOKE_SLOTS)
	for i in SMOKE_SLOTS:
		mm.set_instance_transform(i, Transform3D.IDENTITY)
		mm.set_instance_custom_data(i, Color(0, 0, 0, -1000.0))
		mm.set_instance_color(i, Color(0, 0, 0.001, 0))
	_smoke_mat = _puff_material(0.7)
	_smoke = _multi(mm, _smoke_mat, 60000.0)
	add_child(_smoke)


## One puff of the shared smoke, born now at a world place.
func _emit_puff(at: Vector3, velocity: Vector3, start: float, end: float, life: float, temp: float) -> void:
	var mm := _smoke.multimesh
	mm.set_instance_transform(_smoke_next, Transform3D(Basis.IDENTITY, at))
	mm.set_instance_custom_data(_smoke_next, Color(velocity.x, velocity.y, velocity.z, time))
	mm.set_instance_color(_smoke_next, Color(start, end, life, temp))
	_smoke_next = (_smoke_next + 1) % SMOKE_SLOTS


# --- wounds -----------------------------------------------------------------------------------

## The torn rim: glowing voxel blocks around a charred middle, set into the hull.
func _wound_rim(w: Wound) -> void:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.use_custom_data = true
	mm.mesh = _chunk_meshes[0]
	var block := w.size / 8.0
	var cells: Array[Vector3] = []
	var heat: Array[float] = []
	for x in range(-6, 7):
		for z in range(-6, 7):
			var p := Vector2(x, z)
			var d := p.length() + w.rng.randf_range(-1.1, 1.1)
			if d > 5.2 or (d > 3.8 and w.rng.randf() < 0.55):
				continue
			var lift := w.rng.randf_range(-0.35, 0.25) + (0.45 if d > 2.6 and d < 3.9 and w.rng.randf() < 0.4 else 0.0)
			cells.append(Vector3(x, lift, z) * block)
			# Hot in the middle and along the tears, charred plate further out.
			var t := clampf(1.05 - d * 0.2 + w.rng.randf_range(-0.35, 0.3), 0.0, 1.0)
			heat.append(t if w.rng.randf() < 0.75 else 0.0)
	mm.instance_count = cells.size()
	for i in cells.size():
		mm.set_instance_transform(i, Transform3D(Basis.IDENTITY, cells[i]))
		mm.set_instance_custom_data(i, Color(0, 0, 0, block * w.rng.randf_range(0.8, 1.1)))
		mm.set_instance_color(i, Color(0.0, heat[i], 1.0e7, 0.0))
	var mat := ShaderMaterial.new()
	mat.shader = CHUNK_SHADER
	mat.set_shader_parameter(&"life", 1.0e9)
	mat.set_shader_parameter(&"drag", 0.0)
	mat.set_shader_parameter(&"aligned", 1.0)
	mat.set_shader_parameter(&"paint", Color(0.09, 0.08, 0.08))
	mat.set_shader_parameter(&"age", 0.001)
	w.rim_mat = mat
	var mi := _multi(mm, mat, w.size * 2.0)
	w.root.add_child(mi)


func _step_wounds(step: float) -> void:
	var i := 0
	while i < _wounds.size():
		var w := _wounds[i]
		if not is_instance_valid(w.root) or w.root.is_queued_for_deletion():
			_wounds.remove_at(i)
			continue
		i += 1
		if not w.root.is_visible_in_tree():
			continue
		var age := time - w.born
		var t := time + w.phase
		# It flares when torn open and then sputters.
		var flick := 0.78 + 0.13 * sin(t * 13.0) + 0.09 * sin(t * 31.7 + 1.3)
		var flare := 1.0 + 1.2 * exp(-age / 0.5)
		var gasp := 0.62 + 0.38 * smoothstep(-0.5, 0.4, sin(t * 2.1) + sin(t * 0.77))
		w.strength = gasp
		w.jet_mat.set_shader_parameter(&"time", t * clampf(2.2 / sqrt(w.size), 0.35, 1.6))
		w.jet_mat.set_shader_parameter(&"power", clampf(gasp * flare * flick * 1.35, 0.35, 1.6))
		w.jet.scale = Vector3(w.size * 2.8, w.size * 6.5 * (0.65 + 0.35 * gasp) * minf(flare, 1.5), w.size * 2.8)
		w.rim_mat.set_shader_parameter(&"glow", 0.72 + 0.28 * flick)
		w.light.light_energy = 2.6 * pow(w.size, 0.9) * flick * flare * gasp * light_scale
		var basis := w.root.global_basis.orthonormalized()
		var origin := w.root.global_position
		if time >= w.next_puff:
			var gap := clampf(0.05 * sqrt(w.size), 0.04, 0.22)
			w.next_puff = maxf(w.next_puff + gap, time)
			var side := basis.x * w.rng.randf_range(-0.2, 0.2) + basis.z * w.rng.randf_range(-0.2, 0.2)
			var v := (basis.y * w.rng.randf_range(0.8, 1.5) + side) * w.size * 1.1
			_emit_puff(origin + (basis.y * 2.2 + side) * w.size, v, w.size * 0.3, w.size * w.rng.randf_range(0.8, 1.35),
				w.rng.randf_range(2.4, 4.2), 0.55 * gasp)
		# Tongues of fire that break off the jet: the wound has to read as burning from far off, not as a lamp in soot.
		if time >= w.next_lick:
			w.next_lick = time + w.rng.randf_range(0.16, 0.34) / (0.5 + gasp)
			var off := basis.x * w.rng.randf_range(-0.7, 0.7) + basis.z * w.rng.randf_range(-0.7, 0.7)
			_fireball(w.rng, origin + (basis.y * w.rng.randf_range(0.5, 1.4) + off) * w.size,
				w.size * w.rng.randf_range(1.0, 1.8), w.rng.randf_range(0.24, 0.4), 0.0,
				(basis.y * w.rng.randf_range(1.6, 3.2) + off) * w.size, 0.85)
		if time >= w.next_spark:
			w.next_spark = time + w.rng.randf_range(0.18, 0.9)
			var n := w.rng.randi_range(8, 26)
			var reach := maxf(w.size, 0.6)
			_streaks(w.rng, origin, Vector3.ZERO, n, 0.0, reach * 1.2, reach * 4.5, 0.2, 0.8, w.size * 0.022, 0.8, 1.3, 1.6, 0.07,
				0.0, 1.0, basis.y, 0.95)


# --- meshes and data --------------------------------------------------------------------------

static func _load_noise() -> ImageTexture3D:
	var packed := FileAccess.get_file_as_bytes(NOISE_PATH)
	var raw := packed.decompress(NOISE_SIZE * NOISE_SIZE * NOISE_SIZE * 4, FileAccess.COMPRESSION_GZIP)
	if raw.size() != NOISE_SIZE * NOISE_SIZE * NOISE_SIZE * 4:
		push_error("BattleFx: %s is missing or broken (assets/battle/fx/make_noise.py bakes it)" % NOISE_PATH)
		raw.resize(NOISE_SIZE * NOISE_SIZE * NOISE_SIZE * 4)
	var slices: Array[Image] = []
	var bytes := NOISE_SIZE * NOISE_SIZE * 4
	for z in NOISE_SIZE:
		slices.append(Image.create_from_data(NOISE_SIZE, NOISE_SIZE, false, Image.FORMAT_RGBA8, raw.slice(z * bytes, (z + 1) * bytes)))
	var tex := ImageTexture3D.new()
	tex.create(Image.FORMAT_RGBA8, NOISE_SIZE, NOISE_SIZE, NOISE_SIZE, false, slices)
	return tex


static func _quad_mesh(from: Vector2, to: Vector2) -> ArrayMesh:
	var v := PackedVector3Array([Vector3(from.x, from.y, 0), Vector3(to.x, from.y, 0), Vector3(to.x, to.y, 0), Vector3(from.x, to.y, 0)])
	var uv := PackedVector2Array([Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)])
	var n := PackedVector3Array([Vector3.BACK, Vector3.BACK, Vector3.BACK, Vector3.BACK])
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = v
	arrays[Mesh.ARRAY_NORMAL] = n
	arrays[Mesh.ARRAY_TEX_UV] = uv
	arrays[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2, 0, 2, 3])
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return m


## A mesh of boxes with flat faces (winding as Godot's own BoxMesh).
static func _box_mesh(boxes: Array[AABB]) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for box in boxes:
		var unit := BoxMesh.new()
		unit.size = box.size
		st.append_from(unit, 0, Transform3D(Basis.IDENTITY, box.get_center()))
	return st.commit()


## Single block, bar, plate and corner: the shapes a voxel hull breaks into, a unit cell each.
func _build_chunk_meshes() -> void:
	var one := Vector3.ONE
	var shapes: Array = [
		[AABB(Vector3(-0.5, -0.5, -0.5), one)],
		[AABB(Vector3(-1.0, -0.4, -0.4), Vector3(2.0, 0.8, 0.8))],
		[AABB(Vector3(-1.2, -0.25, -0.9), Vector3(2.4, 0.5, 1.8)), AABB(Vector3(-0.2, 0.25, -0.3), Vector3(0.8, 0.5, 0.8))],
		[AABB(Vector3(-1.0, -0.5, -0.5), Vector3(2.0, 1.0, 1.0)), AABB(Vector3(0.0, 0.5, -0.5), one)],
	]
	for s: Array in shapes:
		var boxes: Array[AABB] = []
		boxes.assign(s)
		_chunk_meshes.append(_box_mesh(boxes))


# --- the death of a ship ----------------------------------------------------------------------

class Death:
	extends RefCounted
	var fx: BattleFx
	var rng := RandomNumberGenerator.new()
	var craft: Node3D
	var length := 100.0
	var seconds := 8.0
	var finale := 6.0
	# All in the craft's own space.
	var points := PackedVector3Array()
	var normals := PackedVector3Array()
	var box := AABB()
	var axis := Vector3(0, 0, 1)
	var seeds := PackedVector3Array()
	var meshes: Array[MeshInstance3D] = []
	var multis: Array[MultiMeshInstance3D] = []
	var overlays: Array[ShaderMaterial] = []
	var shafts: Array[MeshInstance3D] = []
	var shaft_mats: Array[ShaderMaterial] = []
	var shaft_at: Array[Transform3D] = []
	var shaft_born := PackedFloat32Array()
	var shaft_size: Array[Vector2] = []
	var last_pos := Vector3.ZERO
	var last_age := 0.0
	var velocity := Vector3.ZERO
	var inner: OmniLight3D
	## The voxel body of the ship when it has one: the ship then breaks into solid pieces along its cells.
	var solid: VoxelBody
	var drive := 1.0

	func begin(ship: Node3D, length_m: float, total: float) -> void:
		craft = ship
		if ship is VoxelBody:
			solid = ship as VoxelBody
		elif ship.has_method(&"make_solid"):
			ship.call(&"make_solid")
			solid = ship.get(&"body") as VoxelBody
		if ship.has_method(&"engines") and ship.get(&"engine_power") != null:
			drive = ship.get(&"engine_power") as float
		length = length_m
		seconds = total
		finale = total * 0.74
		last_pos = ship.global_position
		_survey()
		_cracks()
		inner = OmniLight3D.new()
		inner.light_color = Color(1.0, 0.5, 0.18)
		inner.omni_range = length * 1.2
		inner.omni_attenuation = 0.8
		fx.add_child(inner)
		_plan()
		fx._add_item(finale, [inner], _tick)
		fx.at_time(finale, _finale)

	## Points on the hull with the way they face, and the meshes that make it up.
	func _survey() -> void:
		var back := craft.global_transform.affine_inverse()
		for n in craft.find_children("*", "MeshInstance3D", true, false):
			var mi := n as MeshInstance3D
			if mi.mesh == null or not mi.is_visible_in_tree():
				continue
			meshes.append(mi)
			var to := back * mi.global_transform
			for s in mi.mesh.get_surface_count():
				var arrays := mi.mesh.surface_get_arrays(s)
				var v := arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array
				var vn := PackedVector3Array()
				if arrays[Mesh.ARRAY_NORMAL] != null:
					vn = arrays[Mesh.ARRAY_NORMAL] as PackedVector3Array
				var step := maxi(v.size() / 700, 1)
				for i in range(0, v.size(), step):
					points.append(to * v[i])
					normals.append((to.basis * vn[i]).normalized() if i < vn.size() else Vector3.UP)
		for n in craft.find_children("*", "MultiMeshInstance3D", true, false):
			var mmi := n as MultiMeshInstance3D
			if mmi.multimesh != null and mmi.is_visible_in_tree():
				multis.append(mmi)
		if points.is_empty():
			# No hull to read: a line along the ship.
			for i in 60:
				var z := (float(i) / 59.0 - 0.5) * length
				points.append(Vector3(rng.randf_range(-0.04, 0.04) * length, rng.randf_range(-0.04, 0.04) * length, z))
				normals.append(BattleFx._unit(rng))
		box = AABB(points[0], Vector3.ZERO)
		for p in points:
			box = box.expand(p)
		var a := box.size.max_axis_index()
		axis = Vector3.ZERO
		axis[a] = 1.0

	## A point of the hull near `along` (0..1 on the spine), preferably one that faces outward.
	func _pick(along: float) -> int:
		var from := box.position.dot(axis)
		var span := maxf(box.size.dot(axis), 0.01)
		var best := 0
		var best_score := 1e18
		for k in 40:
			var i := rng.randi() % points.size()
			var off := absf((points[i].dot(axis) - from) / span - along)
			var out := points[i] - box.get_center()
			out -= axis * out.dot(axis)
			var facing := normals[i].dot(out.normalized())
			var score := off * 4.0 - facing * 0.25 + rng.randf() * 0.12
			if score < best_score:
				best_score = score
				best = i
		return best

	## The seams along which the hull will part.
	func _cracks() -> void:
		var count := clampi(int(length / 22.0) + 5, 7, 18)
		var from := box.position.dot(axis)
		var span := maxf(box.size.dot(axis), 0.01)
		var mid := box.get_center()
		for i in count:
			var along := (float(i) + rng.randf_range(0.25, 0.75)) / float(count)
			var a := points[_pick(along)]
			var b := points[_pick(along)]
			var p := a.lerp(b, 0.5)
			p += axis * (from + along * span - p.dot(axis)) * 0.6
			p += (a - mid - axis * (a - mid).dot(axis)) * rng.randf_range(0.0, 0.35)
			seeds.append(p)
		for mi in meshes:
			var mat := _overlay(craft.global_transform.affine_inverse() * mi.global_transform)
			mi.material_overlay = mat
			overlays.append(mat)

	func _overlay(to_hull: Transform3D) -> ShaderMaterial:
		var mat := ShaderMaterial.new()
		mat.shader = BattleFx.CRACK_SHADER
		mat.set_shader_parameter(&"noise_tex", fx._noise)
		mat.set_shader_parameter(&"to_hull", Projection(to_hull))
		var list := PackedVector3Array(seeds)
		list.resize(BattleFx.SEEDS_MAX)
		mat.set_shader_parameter(&"seeds", list)
		mat.set_shader_parameter(&"seed_count", seeds.size())
		mat.set_shader_parameter(&"spine_axis", axis)
		mat.set_shader_parameter(&"spine_from", box.position.dot(axis))
		mat.set_shader_parameter(&"spine_to", box.end.dot(axis))
		mat.set_shader_parameter(&"width", clampf(length * 0.0055, 0.14, 4.0))
		mat.set_shader_parameter(&"noise_scale", 2.6 / length)
		mat.set_shader_parameter(&"reach", 0.0)
		return mat

	## Blasts that walk along the spine, each leaving a fire and light that breaks out of the hull.
	func _plan() -> void:
		var count := clampi(int(length / 20.0) + 7, 9, 22)
		var reverse := rng.randf() < 0.5
		for i in count:
			var f := float(i) / float(count - 1)
			var along := clampf((1.0 - f if reverse else f) * 0.9 + 0.05 + rng.randf_range(-0.09, 0.09), 0.02, 0.98)
			# Faster and faster towards the end.
			var wait := finale * 0.93 * pow(f, 0.68) + rng.randf_range(0.0, 0.03) * finale
			var idx := _pick(along)
			var big := i % 4 == 3
			var radius := length * rng.randf_range(0.085, 0.12) if big else length * rng.randf_range(0.035, 0.065)
			fx.at_time(wait, _hit.bind(idx, radius, "ship" if big else "small", i % 2 == 0))
		# Then light breaks out of the gaps, more and more of it: the reactor is loose inside before the hull goes.
		var rays := clampi(int(length / 6.0) + 14, 18, 40)
		for i in rays:
			var f := float(i) / float(rays - 1)
			var wait := finale * (0.4 + 0.585 * pow(f, 0.55)) + rng.randf_range(-0.01, 0.01) * finale
			fx.at_time(wait, _leak.bind(_pick(rng.randf_range(0.05, 0.95)), f))

	func _leak(idx: int, late: float) -> void:
		if not is_instance_valid(craft):
			return
		var dir := (normals[idx] + BattleFx._unit(rng) * 0.55).normalized()
		_shaft(points[idx], dir, length * rng.randf_range(0.2, 0.42) * (0.8 + 0.6 * late), rng.randf_range(0.05, 0.13))

	func _hit(idx: int, radius: float, kind: String, leave_wound: bool) -> void:
		if not is_instance_valid(craft):
			return
		var xf := craft.global_transform
		var p := points[idx]
		var n := normals[idx]
		fx._detonate(xf * (p + n * radius * 0.35), radius, kind, velocity, false)
		fx.sparks(xf * p, xf.basis * n, int(clampf(radius * 6.0, 20.0, 160.0)))
		if leave_wound:
			fx.wound(craft, p, n, clampf(radius * 0.7, 0.8, 16.0))
		for k in 3:
			var j := idx
			if k > 0:
				# Gaps near the hit.
				var best := 1e18
				for t in 30:
					var c := rng.randi() % points.size()
					var d := absf(points[c].distance_to(p) - radius * 1.4)
					if d < best:
						best = d
						j = c
			_shaft(points[j], (normals[j] + BattleFx._unit(rng) * 0.35).normalized(), length * rng.randf_range(0.1, 0.3))

	func _shaft(at: Vector3, dir: Vector3, reach: float, narrow := 0.0) -> void:
		var mi := MeshInstance3D.new()
		mi.mesh = fx._streak_quad
		var mat := ShaderMaterial.new()
		mat.shader = BattleFx.SHAFT_SHADER
		mat.render_priority = 2
		mat.set_shader_parameter(&"noise_tex", fx._noise)
		mat.set_shader_parameter(&"seed", rng.randf() * 5.0)
		mi.material_override = mat
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mi.custom_aabb = AABB(Vector3.ONE * -1.5, Vector3.ONE * 3.0)
		fx.add_child(mi)
		shafts.append(mi)
		shaft_mats.append(mat)
		shaft_at.append(Transform3D(BattleFx._basis_up(dir), at))
		shaft_born.append(fx.time)
		shaft_size.append(Vector2(reach * (narrow if narrow > 0.0 else rng.randf_range(0.14, 0.3)), reach))

	func _tick(age: float) -> void:
		if not is_instance_valid(craft):
			return
		if age > last_age + 1e-4:
			velocity = (craft.global_position - last_pos) / (age - last_age)
			last_pos = craft.global_position
			last_age = age
		var k := age / finale
		var xf := craft.global_transform
		var still := smoothstep(0.9, 0.985, k)
		var pulse := 0.85 + 0.15 * sin(age * 23.0) * sin(age * 7.3)
		for m in overlays:
			m.set_shader_parameter(&"reach", smoothstep(0.03, 0.86, k))
			m.set_shader_parameter(&"heat", (0.42 + 0.36 * k + 0.7 * still) * pulse)
			m.set_shader_parameter(&"time", age)
		for i in shafts.size():
			var a := fx.time - shaft_born[i]
			var size := shaft_size[i]
			var open := smoothstep(0.0, 0.25, a)
			var local := shaft_at[i]
			var grow := 0.45 + 0.55 * open + 0.5 * still
			shafts[i].global_transform = xf * Transform3D(local.basis * Basis.from_scale(Vector3(size.x, size.y * grow, size.x)), local.origin)
			var flick := 0.7 + 0.3 * sin(fx.time * 17.0 + float(i) * 2.4)
			shaft_mats[i].set_shader_parameter(&"power", (0.8 + 2.2 * exp(-a / 0.35) + 2.6 * still) * flick * open * 0.8)
			shaft_mats[i].set_shader_parameter(&"time", fx.time)
		if craft.has_method(&"engines"):
			# The drive stutters and dies.
			var cough := 1.0 if sin(age * 31.0) + sin(age * 17.3) > k * 2.6 - 1.4 else 0.15
			craft.call(&"engines", drive * cough * (1.0 - smoothstep(0.75, 0.97, k)))
		inner.global_position = xf * box.get_center()
		inner.light_energy = pow(length, 0.8) * (0.2 + 1.4 * k * k + 2.5 * still) * pulse * fx.light_scale

	func _finale() -> void:
		for s in shafts:
			s.queue_free()
		shafts.clear()
		if not is_instance_valid(craft):
			return
		var xf := craft.global_transform
		var centre := xf * box.get_center()
		var long_axis := (xf.basis * axis).normalized()
		var pieces: Array = _break_solid() if is_instance_valid(solid) else _break_apart()
		craft.visible = false
		if craft.get(&"broken") != null:
			craft.set(&"broken", true)
		fx.died.emit(craft)
		fx.cue.emit("death", centre, length, 0.0)
		fx._detonate(centre, length * 0.3, "reactor", velocity, false)
		# Two more along the spine a moment later, so the end is as long as the ship.
		for side: float in [-1.0, 1.0]:
			# off the middle and out of step, or the three blasts stand like lamps in a row
			var at := centre + long_axis * side * length * rng.randf_range(0.2, 0.42) + BattleFx._unit(rng) * length * 0.07
			fx.at_time(rng.randf_range(0.05, 0.14) if side < 0.0 else rng.randf_range(0.22, 0.4),
				fx._detonate.bind(at, length * rng.randf_range(0.13, 0.2), "capital", velocity, false))
		var flat := long_axis.cross(Vector3.UP)
		var normal := long_axis.cross(flat).normalized() if flat.length_squared() > 1e-4 else Vector3.UP
		fx.shockwave(centre, (normal + BattleFx._unit(rng) * 0.2).normalized(), length * 2.6, maxf(seconds - finale, 1.0) * 0.8)
		for i in 5:
			var p := points[_pick((float(i) + 0.5) / 5.0)]
			fx._chunks(rng, xf * p, velocity, 26, clampf(length * 0.009, 0.3, 3.5), length * 0.04, length * 0.28, length * 0.02, 1.3,
				seconds * 0.22, seconds * 1.8, Color(0.13, 0.12, 0.12), Vector3.ZERO, PI)
		_drift(pieces, centre)

	## The voxel body cut along its cells into solid pieces and rubble, one VoxelBody each, in the form `_drift` takes.
	func _break_solid() -> Array:
		var full := solid.grid.copy()
		var vs := solid.voxel_size
		var xf := solid.global_transform
		var to_cells := PackedVector3Array()
		for s in seeds:
			to_cells.append((xf.affine_inverse() * (craft.global_transform * s) - solid.origin_offset) / vs)
		# Fewer seeds than cracks: big pieces keep their shape and their weight.
		var want := clampi(int(length / 45.0) + 3, 4, 9)
		var chosen := PackedVector3Array()
		for i in mini(want, to_cells.size()):
			chosen.append(to_cells[int((float(i) + 0.5) * to_cells.size() / mini(want, to_cells.size()))])
		var parts := BattleFx.WRECK.cut(full, vs, chosen, rng)
		var back := craft.global_transform.affine_inverse()
		var cells: Array = []
		var all: Array = (parts["pieces"] as Array) + (parts["rubble"] as Array)
		var big := (parts["pieces"] as Array).size()
		for n in all.size():
			var ex := all[n] as Dictionary
			var node := Node3D.new()
			node.name = "Piece%d" % n
			fx.add_child(node)
			var origin := solid.origin_offset + Vector3(ex["min"] as Vector3i) * vs
			var b := BattleFx.WRECK.body(node, ex["grid"] as VoxelGrid, origin, vs, solid.faction)
			b.global_transform = xf
			b.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
			b.reset_physics_interpolation()
			var mats: Array[ShaderMaterial] = []
			if n < big:
				for mi in b.chunk_meshes():
					var mat := _overlay(back * mi.global_transform)
					mat.set_shader_parameter(&"reach", 1.0)
					mat.set_shader_parameter(&"scorch", 0.3)
					mat.set_shader_parameter(&"seam", 0.45)
					mi.material_overlay = mat
					mats.append(mat)
			cells.append({"node": node, "mats": mats, "sum": back * b.com_world(), "n": 1,
					"body": b, "rubble": n >= big})
		return cells

	## Every mesh cut into the cells around the seeds: [node, centre in hull space, overlay materials] per cell.
	func _break_apart() -> Array:
		var cells: Array = []
		var back := craft.global_transform.affine_inverse()
		for i in seeds.size():
			var node := Node3D.new()
			node.name = "Piece%d" % i
			var mats: Array[ShaderMaterial] = []
			cells.append({"node": node, "mats": mats, "sum": Vector3.ZERO, "n": 0})
			fx.add_child(node)
		for mi in meshes:
			if not is_instance_valid(mi) or mi.mesh == null:
				continue
			var to := back * mi.global_transform
			var per_cell: Array[ArrayMesh] = []
			per_cell.resize(seeds.size())
			for s in mi.mesh.get_surface_count():
				var arrays := mi.mesh.surface_get_arrays(s)
				var v := arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array
				var idx := PackedInt32Array()
				if arrays[Mesh.ARRAY_INDEX] != null:
					idx = arrays[Mesh.ARRAY_INDEX] as PackedInt32Array
				if idx.is_empty():
					idx.resize(v.size())
					for k in v.size():
						idx[k] = k
				var split: Array = []
				for c in seeds.size():
					split.append(PackedInt32Array())
				var hv := PackedVector3Array()
				hv.resize(v.size())
				for k in v.size():
					hv[k] = to * v[k]
				for t in range(0, idx.size() - 2, 3):
					var mid := (hv[idx[t]] + hv[idx[t + 1]] + hv[idx[t + 2]]) / 3.0
					var best := 0
					var best_d := 1e18
					for c in seeds.size():
						var d := mid.distance_squared_to(seeds[c])
						if d < best_d:
							best_d = d
							best = c
					var list := split[best] as PackedInt32Array
					list.append(idx[t])
					list.append(idx[t + 1])
					list.append(idx[t + 2])
					split[best] = list
					var cell := cells[best] as Dictionary
					cell["sum"] = (cell["sum"] as Vector3) + mid
					cell["n"] = (cell["n"] as int) + 1
				var flags := 0
				if mi.mesh is ArrayMesh:
					flags = (mi.mesh as ArrayMesh).surface_get_format(s)
				var material := mi.material_override if mi.material_override != null else mi.get_active_material(s)
				for c in seeds.size():
					var list := split[c] as PackedInt32Array
					if list.is_empty():
						continue
					if per_cell[c] == null:
						per_cell[c] = ArrayMesh.new()
					var part := arrays.duplicate()
					part[Mesh.ARRAY_INDEX] = list
					per_cell[c].add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, part, [], {}, flags)
					per_cell[c].surface_set_material(per_cell[c].get_surface_count() - 1, material)
			for c in seeds.size():
				if per_cell[c] == null:
					continue
				var cell := cells[c] as Dictionary
				var piece := MeshInstance3D.new()
				piece.mesh = per_cell[c]
				var mat := _overlay(to)
				mat.set_shader_parameter(&"reach", 1.0)
				mat.set_shader_parameter(&"scorch", 0.95)
				piece.material_overlay = mat
				(cell["mats"] as Array[ShaderMaterial]).append(mat)
				(cell["node"] as Node3D).add_child(piece)
				piece.global_transform = mi.global_transform
		for mmi in multis:
			if is_instance_valid(mmi):
				_split_instances(mmi, back * mmi.global_transform, cells)
		return cells

	## The details drawn as instances (greebles, props) go with the piece they sit on.
	func _split_instances(mmi: MultiMeshInstance3D, to: Transform3D, cells: Array) -> void:
		var mm := mmi.multimesh
		var count := mm.visible_instance_count if mm.visible_instance_count >= 0 else mm.instance_count
		var lists: Array = []
		for c in seeds.size():
			lists.append(PackedInt32Array())
		for i in count:
			var at := to * mm.get_instance_transform(i).origin
			var best := 0
			var best_d := 1e18
			for c in seeds.size():
				var d := at.distance_squared_to(seeds[c])
				if d < best_d:
					best_d = d
					best = c
			var list := lists[best] as PackedInt32Array
			list.append(i)
			lists[best] = list
		for c in seeds.size():
			var list := lists[c] as PackedInt32Array
			if list.is_empty():
				continue
			var part := MultiMesh.new()
			part.transform_format = mm.transform_format
			part.use_colors = mm.use_colors
			part.use_custom_data = mm.use_custom_data
			part.mesh = mm.mesh
			part.instance_count = list.size()
			for k in list.size():
				var i := list[k]
				part.set_instance_transform(k, mm.get_instance_transform(i))
				if mm.use_colors:
					part.set_instance_color(k, mm.get_instance_color(i))
				if mm.use_custom_data:
					part.set_instance_custom_data(k, mm.get_instance_custom_data(i))
			var node := MultiMeshInstance3D.new()
			node.multimesh = part
			node.material_override = mmi.material_override
			((cells[c] as Dictionary)["node"] as Node3D).add_child(node)
			node.global_transform = mmi.global_transform

	## The pieces fly apart, tumble, cool and keep burning. Slowly: they are heavy.
	func _drift(cells: Array, centre: Vector3) -> void:
		var xf := craft.global_transform
		var n := 0
		for c: Dictionary in cells:
			var node := c["node"] as Node3D
			if (c["n"] as int) == 0:
				node.queue_free()
				continue
			var mid := xf * ((c["sum"] as Vector3) / float(c["n"] as int))
			var out := mid - centre
			var rubble: bool = c.get("rubble", false)
			var v := velocity + (out.normalized() + BattleFx._unit(rng) * 0.35) * length \
					* (rng.randf_range(0.1, 0.3) if rubble else rng.randf_range(0.05, 0.11))
			var spin_axis := BattleFx._unit(rng)
			var spin := (rng.randf_range(0.4, 1.4) if rubble else rng.randf_range(0.04, 0.17)) * (1.0 if rng.randf() < 0.5 else -1.0)
			# The parts hang under the node with their places: move them so the node turns about its own middle.
			node.global_position = mid
			for child in node.get_children():
				(child as Node3D).global_position -= mid
			var mats := c["mats"] as Array[ShaderMaterial]
			var update := func(age: float) -> void:
				# A hard kick that the mass soon swallows.
				var s := (1.0 - exp(-0.22 * age)) / 0.22 + 0.55 * (1.0 - exp(-age * 2.5))
				node.global_transform = Transform3D(Basis(spin_axis, spin * age), mid + v * s)
				for m in mats:
					m.set_shader_parameter(&"heat", 0.62 + 0.8 * exp(-age / maxf(seconds * 0.25, 0.4)))
					m.set_shader_parameter(&"time", age)
			fx._add_item(90.0, [node], update)
			if rubble:
				continue
			n += 1
			var size := clampf(length * 0.05, 1.0, 16.0)
			if c.has("body"):
				# Fire vents from the broken face, the side that looked at the middle of the ship.
				var b := c["body"] as VoxelBody
				var spot := _face(b, centre + BattleFx._unit(rng) * length * 0.12)
				var w := fx.wound(node, node.to_local(spot), (centre - mid).normalized() * node.global_basis, size)
				w.set_meta(&"piece", true)
			elif n % 2 == 1:
				var p := (c["sum"] as Vector3) / float(c["n"] as int)
				var w := fx.wound(node, xf * p - mid, out.normalized(), size)
				w.set_meta(&"piece", true)

	## The point of `b`'s outside on the way from its centre of mass towards `target` (world).
	func _face(b: VoxelBody, target: Vector3) -> Vector3:
		var from := b.com_world()
		var dir := (target - from).normalized()
		var g := b.grid
		var best := from
		var step := b.voxel_size
		for k in int(length / step):
			var p := from + dir * step * float(k)
			var c := Vector3i(((b.to_local(p) - b.origin_offset) / b.voxel_size).floor())
			if not g.inside(c.x, c.y, c.z):
				break
			if g.cells[g.index(c.x, c.y, c.z)] != 0:
				best = p
		return best + dir * step
