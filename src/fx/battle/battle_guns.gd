class_name BattleGuns
extends Node3D
## Weapons and drives of the battle film: tracers, beams, missiles, flak, shields, engine plumes and light trails, the
## jump, and the Maw's charge and beam (docs/plan-battle-film.md, part D).
##
## Everything runs on this node's own clock, advanced by `_process` (or by hand: `manual = true`, then `advance(dt)`),
## and draws its chances from `seed_with`: the same calls in the same order give the same picture. Tracers, sparks,
## flashes, smoke and ribbons are moved by their shaders from their start time, so thousands cost the processor next to
## nothing. All lengths are metres, all positions world space unless a parameter says local.

## Something arrived: kind "tracer", "missile", "beam" (and again 4 times a second while it burns), "maw" (the same) or
## "jump" (the hull snaps to its length).
signal landed(pos: Vector3, kind: String)
## Something to hear, at the moment it happens: "shot" (size: bolt width), "hit" (a bolt arrives), "missile" /
## "missile_hit", "beam" (seconds), "flak", "shield", "shield_collapse", "jump_start" / "jump" (size: ship length),
## "maw_charge" (size: ball radius), "maw_beam" (size: core width). Lengths in metres.
signal cue(kind: String, pos: Vector3, size: float, seconds: float)

const Pool := preload("res://src/fx/battle/guns_pool.gd")
const Effect := preload("res://src/fx/battle/guns_effect.gd")
const Missile := preload("res://src/fx/battle/guns_missile.gd")
const Trail := preload("res://src/fx/battle/guns_trail.gd")
const Shield := preload("res://src/fx/battle/guns_shield.gd")
const Jump := preload("res://src/fx/battle/guns_jump.gd")
const STREAK := preload("res://src/fx/battle/guns_streak.gdshader")
const SPRITE := preload("res://src/fx/battle/guns_sprite.gdshader")
const SMOKE := preload("res://src/fx/battle/guns_smoke.gdshader")
const RIBBON := preload("res://src/fx/battle/guns_ribbon.gdshader")
const PLUME := preload("res://src/fx/battle/guns_plume.gdshader")

## Colours of the three sides (plasma and drives).
const BLUE := Color(0.22, 0.52, 1.0)
const RED := Color(1.0, 0.16, 0.05)
const ORANGE := Color(1.0, 0.45, 0.08)
const TEAL := Color(0.08, 1.0, 0.72)

## Short lived lights of hits, muzzles and explosions of this part.
const FLASH_LIGHTS := 24
const BUCKETS_PER_S := 30.0
## Omni falloff of all lights here (see `light_energy`).
const ATTENUATION := 0.7


class Pending:
	var t := 0.0
	var pos := Vector3.ZERO
	var kind := ""
	var colour := Color.WHITE
	var light := 0.0
	var range_m := 0.0
	var size := 0.0


var clock := 0.0
## True: `_process` leaves the clock alone, the caller drives it with `advance`.
var manual := false
var rng := RandomNumberGenerator.new()

var _streaks: Pool = null
var _sprites: Pool = null
var _smoke: Pool = null
var _ribbons: Pool = null
var _live_sprites: Pool = null
var _live_streaks: Pool = null
var _live_ribbons: Pool = null
var _plumes: Pool = null
var _bodies: Pool = null
var _effects: Array[Effect] = []
var _plume_list: Array[GunsPlume] = []
var _shields: Dictionary = {}       # craft instance id -> Shield
var _pending: Dictionary = {}       # bucket -> Array[Pending]
var _bucket := 0
var _flash_lights: Array[OmniLight3D] = []
var _flash_left := PackedFloat32Array()
var _flash_life := PackedFloat32Array()
var _flash_peak := PackedFloat32Array()
var _sphere: SphereMesh = null
var _quad: QuadMesh = null


func _init() -> void:
	process_priority = 100   # after whoever moves the ships
	rng.seed = 1
	_quad = QuadMesh.new()
	_quad.size = Vector2(2.0, 2.0)
	_sphere = SphereMesh.new()
	_sphere.radius = 1.0
	_sphere.height = 2.0
	_sphere.radial_segments = 96
	_sphere.rings = 48
	_streaks = _pool(16000, _quad, _material(STREAK, 2))
	_sprites = _pool(6000, _quad, _material(SPRITE, 3))
	_smoke = _pool(24000, _quad, _material(SMOKE, 0))
	_ribbons = _pool(24000, _quad, _material(RIBBON, 1))
	_live_sprites = _pool(1600, _quad, _material(SPRITE, 3))
	_live_streaks = _pool(1024, _quad, _material(STREAK, 2))
	_live_ribbons = _pool(4000, _quad, _material(RIBBON, 2))
	var box := BoxMesh.new()
	box.size = Vector3(2.0, 2.0, 1.0)
	_plumes = _pool(1024, box, _material(PLUME, 2))
	var shell := CylinderMesh.new()
	shell.top_radius = 0.18
	shell.bottom_radius = 0.5
	shell.height = 1.0
	shell.radial_segments = 8
	shell.rings = 1
	var metal := StandardMaterial3D.new()
	metal.albedo_color = Color(0.22, 0.22, 0.25)
	metal.metallic = 0.6
	metal.roughness = 0.4
	_bodies = _pool(512, shell, metal)
	for i in FLASH_LIGHTS:
		var l := OmniLight3D.new()
		l.top_level = true
		l.shadow_enabled = false
		l.omni_attenuation = ATTENUATION
		l.light_energy = 0.0
		l.visible = false
		add_child(l)
		_flash_lights.append(l)
	_flash_left.resize(FLASH_LIGHTS)
	_flash_life.resize(FLASH_LIGHTS)
	_flash_peak.resize(FLASH_LIGHTS)


func _process(delta: float) -> void:
	if not manual:
		advance(delta)


## Seeds every chance this part takes (one seed per shot).
func seed_with(value: int) -> void:
	rng.seed = value


## Where the sun stands (towards it) and its colour, for the shading of smoke.
func set_sun(direction: Vector3, colour: Color) -> void:
	var m := _smoke.material
	m.set_shader_parameter("sun_dir", direction.normalized())
	m.set_shader_parameter("sun_col", colour)


## Moves every effect `dt` seconds on.
func advance(dt: float) -> void:
	clock += dt
	_live_sprites.begin()
	_live_streaks.begin()
	_live_ribbons.begin()
	_plumes.begin()
	_bodies.begin()
	_run_pending()
	var i := 0
	while i < _effects.size():
		if _effects[i].step(self, dt):
			i += 1
		else:
			_effects.remove_at(i)
	_run_plumes()
	_live_sprites.finish()
	_live_streaks.finish()
	_live_ribbons.finish()
	_plumes.finish()
	_bodies.finish()
	_run_lights(dt)
	for p: Pool in [_streaks, _sprites, _smoke, _ribbons, _live_sprites, _live_streaks, _live_ribbons, _plumes]:
		p.set_time(clock)


## Ends every effect at once (between shots). Plume nodes stay with their ships.
func clear() -> void:
	for e in _effects:
		e.drop()
	_effects.clear()
	_shields.clear()
	_pending.clear()
	for p: Pool in [_streaks, _sprites, _smoke, _ribbons, _live_sprites, _live_streaks, _live_ribbons, _plumes, _bodies]:
		p.clear()
	for i in FLASH_LIGHTS:
		_flash_left[i] = 0.0
		_flash_lights[i].visible = false


# --- weapons ----------------------------------------------------------------------------

## A bolt of plasma `width` metres thick flying `from` -> `to` at `speed` m/s, with muzzle flash and impact. `delay`
## holds it back that many seconds (the guns of a volley).
func tracer(from: Vector3, to: Vector3, speed: float, colour: Color, width: float, delay := 0.0) -> void:
	var way := to - from
	var dist := way.length()
	if dist < 0.1 or speed <= 0.0:
		return
	var dir := way / dist
	var length := clampf(speed * 0.048, width * 14.0, maxf(dist * 0.6, width * 14.0))
	var tail_s := length / speed
	var flight := dist / speed
	streak(from, dir * speed, tail_s, 0.0, dist, flight + tail_s, width, colour, 1.0, delay)
	sprite(from, colour, 0.8, width * 4.0, 0.09, 1, delay, Vector3.ZERO, 0.5, 0.8, 4)
	sprite(to, colour, 1.0, width * 7.0, 0.24, 1, delay + flight, Vector3.ZERO, 0.3, 1.2, 7)
	sprite(to, Color(1.0, 0.55, 0.2), 0.6, width * 3.5, 0.45, 0, delay + flight, Vector3.ZERO, 0.4, 1.5)
	sparks(to, -dir, 5, width * 45.0, colour.lerp(Color(1.0, 0.7, 0.35), 0.55), width * 0.22, 0.45, delay + flight, 1.0)
	var lit := width >= 0.7
	_later(delay + flight, to, "tracer", colour, 3.0 if lit else 0.0, width * 24.0, 0.16, width)
	if delay > 0.0:
		_later(delay, from, "cue:shot", colour, 0.0, 0.0, 0.0, width)
	else:
		cue.emit("shot", from, width, flight)
	if lit:
		flash_light(from, colour, 2.0, width * 18.0, 0.1, delay)


## A beam from `from_local` on the node `from` to `to` (a point, or a Node3D it then follows) for `seconds`; `width` is
## the thickness of its white core in metres.
func beam(from: Node3D, from_local: Vector3, to: Variant, seconds: float, colour: Color, width: float) -> GunsBeam:
	var e := GunsBeam.new()
	e.from_node = from
	e.from_local = from_local
	_aim(e, to)
	e.seconds = seconds
	e.colour = colour
	e.deep = _deepen(colour)
	e.core_r = width * 0.4
	e.sheath_r = width * 1.9
	e.glow_r = width * 4.8
	e.seed_value = rng.randf() * 50.0
	e.a = from.to_global(from_local)
	e.start(self)
	_effects.append(e)
	cue.emit("beam", e.a, width, seconds)
	return e


## A missile from `from` to `to` (a point or a Node3D that it homes on), arriving after `seconds`.
func missile(from: Vector3, to: Variant, seconds: float, colour: Color) -> void:
	var m := Missile.new()
	m.from = from
	if to is Node3D:
		m.target_node = to
		m.target_pos = m.target_node.global_position
	else:
		m.target_pos = to
	m.seconds = maxf(seconds, 0.1)
	m.colour = colour
	var way := m.target_pos - from
	var dist := way.length()
	var dir := way / maxf(dist, 0.001)
	var off := dir.cross(random_dir()).normalized()
	m.side_a = dir.cross(off).normalized()
	m.side_b = off
	m.lead = from + (dir * 0.35 + off * rng.randf_range(0.5, 1.0)).normalized() * dist * rng.randf_range(0.25, 0.42)
	m.bend = -dir * dist * 0.22 + (off * rng.randf_range(-0.3, 0.6) + m.side_a * rng.randf_range(-0.5, 0.5)) * dist * 0.28
	m.wobble = clampf(dist * 0.016, 0.5, 14.0)
	m.phase = rng.randf() * TAU
	m.spacing = maxf(0.75, dist / 1400.0)
	m.begin()
	_effects.append(m)
	sprite(from, colour, 1.0, 7.0, 0.22, 1, 0.0, Vector3.ZERO, 0.4, 0.8, 5)
	flash_light(from, colour, 2.0, 30.0, 0.25)
	cue.emit("missile", from, 3.0, m.seconds)


## A burst of flak: flash, shrapnel and a black cloud of about `radius` metres.
func flak(pos: Vector3, radius: float) -> void:
	var hot := Color(1.0, 0.55, 0.16)
	sprite(pos, hot, 0.7, radius * 0.9, 0.16, 1, 0.0, Vector3.ZERO, 0.3, 0.6, 6)
	sprite(pos, Color(1.0, 0.3, 0.06), 0.28, radius * 1.6, 0.45, 0)
	for i in 22:
		var dir := random_dir()
		streak(pos, dir * radius * rng.randf_range(5.0, 13.0), rng.randf_range(0.02, 0.06), 5.0, 100000.0,
				rng.randf_range(0.18, 0.55), radius * 0.035, hot, rng.randf_range(0.5, 1.3))
	for i in 11:
		var dir := random_dir()
		smoke(pos + dir * radius * 0.2, dir * radius * rng.randf_range(0.8, 2.4), 2.8, radius * 0.08, 1.2,
				radius * 0.22, radius * rng.randf_range(0.5, 0.85), rng.randf_range(1.6, 3.0), Color(1.0, 0.4, 0.08), 0.28,
				1.5 if i < 4 else 0.3, 0.8)
	flash_light(pos, hot, 2.0, radius * 8.0, 0.22)
	cue.emit("flak", pos, radius, 0.0)


## A small hit: flash, sparks against `normal`, a little smoke and light.
func impact(pos: Vector3, normal: Vector3, colour: Color, size: float) -> void:
	sprite(pos, colour, 1.0, size * 1.6, 0.3, 1, 0.0, Vector3.ZERO, 0.3, 0.7, 7)
	sprite(pos, Color(1.0, 0.5, 0.15), 0.8, size, 0.6, 0, 0.0, Vector3.ZERO, 0.4, 0.8)
	sparks(pos, normal, 18, size * 14.0, Color(1.0, 0.65, 0.3), size * 0.05, 0.8, 0.0, 1.2)
	for i in 5:
		smoke(pos, (normal + random_dir()) * size * 1.2, 2.0, size * 0.2, 1.0, size * 0.25,
				size * rng.randf_range(0.7, 1.1), rng.randf_range(1.0, 2.2), Color(1.0, 0.45, 0.1), 0.35, 1.4, 0.7)
	flash_light(pos, colour, 3.0, size * 6.0, 0.3)


## The shield of `craft` takes a hit at `hit_pos`: hex cells light up there, a ripple runs out over the ellipsoid of
## half axes `radius_xyz` around `centre` (craft space) and fades. Returns the point on the ellipsoid.
func shield(craft: Node3D, radius_xyz: Vector3, hit_pos: Vector3, colour: Color, centre := Vector3.ZERO) -> Vector3:
	var s := _shield_of(craft, radius_xyz, centre)
	var local := s.add_hit(craft.to_local(hit_pos), colour, clock)
	var at := craft.to_global(local)
	var mid := (radius_xyz.x + radius_xyz.y + radius_xyz.z) / 3.0
	sprite(at, colour, 0.35, mid * 0.07, 0.16, 1, 0.0, Vector3.ZERO, 0.4, 0.8, 6)
	sparks(at, (at - craft.to_global(centre)).normalized(), 9, mid * 2.0, colour, mid * 0.008, 0.5, 0.0, 1.6)
	flash_light(at, colour, 1.0, mid * 1.2, 0.35)
	cue.emit("shield", at, mid, 0.0)
	return at


## The shield of `craft` gives way at `hit_pos`: its whole outline shows once, a front races over it, the cells go out and
## splinters of light fly off. It is gone after that. Returns the point on the ellipsoid.
func shield_collapse(craft: Node3D, radius_xyz: Vector3, hit_pos: Vector3, colour: Color, centre := Vector3.ZERO) -> Vector3:
	var s := _shield_of(craft, radius_xyz, centre)
	var local := s.give_way(craft.to_local(hit_pos), colour, clock)
	_shields.erase(craft.get_instance_id())
	var at := craft.to_global(local)
	var mid := (radius_xyz.x + radius_xyz.y + radius_xyz.z) / 3.0
	var middle := craft.to_global(centre)
	var reach := radius_xyz.length()
	for i in 90:
		var out := random_dir()
		var p := craft.to_global(centre + out * radius_xyz)
		var away := (p - middle).normalized()
		streak(p, (away + random_dir() * 0.5) * mid * rng.randf_range(0.5, 1.6), rng.randf_range(0.02, 0.06), 1.6,
				mid * 1.2, rng.randf_range(0.25, 0.8), mid * rng.randf_range(0.003, 0.007), colour, rng.randf_range(0.4, 1.1),
				clampf(local.distance_to(centre + out * radius_xyz) / maxf(reach * 1.6, 0.001), 0.0, 1.0) * 0.3)
	sprite(at, colour.lerp(Color.WHITE, 0.4), 0.7, mid * 0.2, 0.22, 1, 0.0, Vector3.ZERO, 0.4, 0.8, 6)
	sparks(at, (at - middle).normalized(), 50, mid * 2.6, colour, mid * 0.007, 0.8, 0.0, 1.0)
	flash_light(middle, colour, 2.0, reach * 2.2, 0.45)
	cue.emit("shield_collapse", at, mid, 0.0)
	return at


func _shield_of(craft: Node3D, radius_xyz: Vector3, centre: Vector3) -> Shield:
	var key := craft.get_instance_id()
	var s: Shield = _shields.get(key, null)
	if s == null or not is_instance_valid(s.mesh):
		s = Shield.new()
		s.craft = craft
		s.radii = radius_xyz
		s.centre = centre
		s.start(_sphere)
		_shields[key] = s
		_effects.append(s)
	return s


# --- drives -----------------------------------------------------------------------------

## An engine plume at `local` on `parent`, burning along +Z of the returned node: nozzle radius `radius`, `length` at
## full power. Set `power` (0..1) on the returned node; it goes with its parent.
func plume(parent: Node3D, local: Vector3, radius: float, colour: Color, length: float) -> Node3D:
	var p := GunsPlume.new()
	p.radius = radius
	p.length = length
	p.colour = colour
	p.seed_value = rng.randf()
	parent.add_child(p)
	p.position = local
	if radius >= 2.0:
		p.light = make_light(colour, radius * 12.0)
		p.light.reparent(p, false)
		p.light.top_level = false
		p.light.position = Vector3(0.0, 0.0, radius * 2.5)
	_plume_list.append(p)
	return p


## A light ribbon `width` metres wide behind `node`, each piece living `seconds`. `offset` is in the node's space.
func trail(node: Node3D, colour: Color, width: float, seconds: float, offset := Vector3.ZERO) -> void:
	var t := Trail.new()
	t.node = node
	t.colour = colour
	t.width = width
	t.seconds = seconds
	t.offset = offset
	_effects.append(t)


## `node` (a ship of `length_m`, nose at -Z, already standing where it will arrive) comes out of a jump over about
## `seconds` (1.5 to 2 reads well): it is hidden at once, a rift tears open behind its place, the hull shoots out drawn
## long and snaps to its length with a ring of light. Works with a node the caller keeps moving. The node's meshes get a
## `material_overlay` while they glow. A physics body below the node should be frozen, or give a plain Node3D.
func jump_in(node: Node3D, length_m: float, colour: Color, seconds: float) -> void:
	var j := Jump.new()
	j.node = node
	j.length_m = length_m
	j.colour = colour
	j.seconds = maxf(seconds, 0.4)
	j.start(self)
	_effects.append(j)
	cue.emit("jump_start", node.global_position, length_m, j.seconds)


# --- the Maw ----------------------------------------------------------------------------

## Light and motes gather in the throat at `local` on `node` over `seconds`, the ball grows to `radius` metres. `axis`
## (node space) points out of the mouth. It holds at full until `stop` on the returned effect or the end of a
## `maw_beam` from the same node.
func maw_charge(node: Node3D, local: Vector3, radius: float, seconds: float, colour := Color(1.0, 0.17, 0.015),
		axis := Vector3.FORWARD) -> GunsCharge:
	var c := GunsCharge.new()
	c.node = node
	c.local = local
	c.radius = radius
	c.seconds = seconds
	c.colour = colour
	c.axis = axis
	c.start(self, _quad)
	_effects.append(c)
	cue.emit("maw_charge", node.to_global(local), radius, seconds)
	return c


## The Maw's beam from `local` on `node` to `to` (a point or a Node3D) for `seconds`: a thin pilot line, then 40 m of
## white core in 300 m of glow, lightning wound round it and rings running out of the muzzle.
func maw_beam(node: Node3D, local: Vector3, to: Variant, seconds: float, colour := Color(1.0, 0.14, 0.008),
		core_width := 40.0, glow_width := 300.0) -> GunsBeam:
	var e := GunsBeam.new()
	e.maw = true
	e.from_node = node
	e.from_local = local
	_aim(e, to)
	e.seconds = seconds
	e.colour = colour
	e.deep = _deepen(colour)
	e.core_r = core_width * 0.5
	e.sheath_r = core_width * 1.35
	e.glow_r = glow_width * 0.5
	e.seed_value = rng.randf() * 50.0
	e.a = node.to_global(local)
	e.start(self)
	_effects.append(e)
	for other in _effects:
		var charge := other as GunsCharge
		if charge != null and charge.node == node:
			charge.seconds = minf(charge.seconds, charge.age + 0.01)
			charge.stop(seconds)
	sprite(e.a, Color(1.0, 0.36, 0.07), 0.7, core_width * 4.0, 0.45, 1, 0.22, Vector3.ZERO, 0.2, 0.8, 10)
	cue.emit("maw_beam", e.a, core_width, seconds)
	return e


# --- building blocks (also for the effect classes) ----------------------------------------

## A flash that lives by itself. Kinds: 0 soft, 1 with rays, 2 ring.
func sprite(pos: Vector3, colour: Color, alpha: float, radius: float, life: float, kind: int, delay := 0.0,
		velocity := Vector3.ZERO, grow := 0.35, pull := 1.0, rays := 6) -> void:
	var xf := Transform3D(Basis(velocity, Vector3(grow, pull, rng.randf() * TAU), Vector3(rng.randf(), float(rays), 0.0)), pos)
	_sprites.add(xf, Color(colour, alpha), Color(clock + delay, life, radius, float(kind)))


## A light for this step only. Kinds: 3 glow, 4 glow with rays.
func glow(pos: Vector3, colour: Color, alpha: float, radius: float, kind := 3, pull := 1.0, rays := 6, turn := 0.0) -> void:
	var xf := Transform3D(Basis(Vector3.ZERO, Vector3(1.0, pull, turn), Vector3(0.37, float(rays), 0.0)), pos)
	_live_sprites.push(xf, Color(colour, alpha), Color(clock, 1000000.0, radius, float(kind)))


## A streak moved by its shader: it starts at `from` with `velocity`, is as long as it flew in the last `tail_s`
## seconds, slows by `drag` and stops at `range_m`.
func streak(from: Vector3, velocity: Vector3, tail_s: float, drag: float, range_m: float, life: float, width: float,
		colour: Color, bright := 1.0, delay := 0.0) -> void:
	var xf := Transform3D(Basis(velocity, Vector3(tail_s, drag, range_m), Vector3(bright, 0.0, 0.0)), from)
	_streaks.add(xf, colour, Color(clock + delay, life, width, 0.0))


## A streak for this step only, standing: head at `head`, the tail `length` metres along `back`.
func live_streak(head: Vector3, back: Vector3, length: float, width: float, colour: Color, bright := 1.0) -> void:
	# flying from the tail to the head, seen at the moment it arrives
	var xf := Transform3D(Basis(-back * length, Vector3(1.0, 0.0, length), Vector3(bright, 0.0, 0.0)), head + back * length)
	_live_streaks.push(xf, colour, Color(clock - 1.0, 2.0, width, 0.0))


## `amount` sparks thrown from `pos` about `dir` (`spread` 0 = straight, 1.5 = half the sky).
func sparks(pos: Vector3, dir: Vector3, amount: int, speed: float, colour: Color, width: float, life: float,
		delay := 0.0, spread := 1.0) -> void:
	for i in amount:
		var d := (dir + random_dir() * spread).normalized()
		streak(pos, d * speed * rng.randf_range(0.25, 1.0), rng.randf_range(0.025, 0.07), 2.5, 100000.0,
				life * rng.randf_range(0.35, 1.0), width, colour, rng.randf_range(0.4, 1.1), delay)


## One puff: from radius `r0` to `r1` over `life`, curling `curl_m` metres; `tone` 0 black .. 1 light, `heat` the glow
## of its first moment in `heat_colour`.
func smoke(pos: Vector3, velocity: Vector3, drag: float, curl_m: float, curl_speed: float, r0: float, r1: float,
		life: float, heat_colour: Color, tone: float, heat: float, density: float, delay := 0.0) -> void:
	var xf := Transform3D(Basis(velocity, Vector3(drag, curl_m, curl_speed), Vector3(rng.randf(), heat, density)), pos)
	_smoke.add(xf, Color(heat_colour, tone), Color(clock + delay, life, r0, r1))


## A piece of a fading ribbon between two points that were passed at `ta` and `tb`.
func ribbon(a: Vector3, b: Vector3, ta: float, tb: float, width: float, colour: Color, bright: float, life: float,
		core := 1.0) -> void:
	var xf := Transform3D(Basis(b - a, Vector3(ta, tb, bright), Vector3(width, width, bright)), a)
	_ribbons.add(xf, colour, Color(life, core, 0.0, 0.0))


## A piece of ribbon for this step only (lightning, the head of a trail). `bright_b` is the brightness at `b` when it
## differs from the one at `a`.
func live_ribbon(a: Vector3, b: Vector3, wa: float, wb: float, colour: Color, bright: float, core := 1.0,
		bright_b := -1.0) -> void:
	var end_bright := bright if bright_b < 0.0 else bright_b
	var xf := Transform3D(Basis(b - a, Vector3(clock, clock, bright), Vector3(wa, wb, end_bright)), a)
	_live_ribbons.push(xf, colour, Color(1.0, core, 0.0, 0.0))


## A missile's body for this step.
func body(pos: Vector3, dir: Vector3, length: float, thick: float) -> void:
	var up := Vector3.UP if absf(dir.y) < 0.95 else Vector3.RIGHT
	var x := up.cross(dir).normalized()
	var z := x.cross(dir)
	_bodies.push(Transform3D(Basis(x * thick * 2.0, dir * length, z * thick * 2.0), pos), Color.WHITE, Color(0, 0, 0, 0))


## A short light: `amount` as `light_energy` takes it.
func flash_light(pos: Vector3, colour: Color, amount: float, range_m: float, life: float, delay := 0.0) -> void:
	if delay > 0.0:
		_later(delay, pos, "", colour, amount, range_m, life)
		return
	var best := 0
	for i in FLASH_LIGHTS:
		if _flash_left[i] <= 0.0:
			best = i
			break
		if _flash_peak[i] * _flash_left[i] / _flash_life[i] < _flash_peak[best] * _flash_left[best] / _flash_life[best]:
			best = i
	var l := _flash_lights[best]
	l.global_position = pos
	l.light_color = colour
	l.omni_range = range_m
	l.visible = true
	_flash_peak[best] = light_energy(amount, range_m)
	_flash_life[best] = life
	_flash_left[best] = life
	l.light_energy = _flash_peak[best]


## A lasting light of this part, dark until its effect sets the energy. The effect frees it.
func make_light(colour: Color, range_m: float) -> OmniLight3D:
	var l := OmniLight3D.new()
	l.top_level = true
	l.shadow_enabled = false
	l.light_color = colour
	l.omni_range = range_m
	l.omni_attenuation = ATTENUATION
	l.light_energy = 0.0
	add_child(l)
	return l


## Energy for an omni light of `range_m` that lights a hull a quarter of the range away about as much as a
## directional light of energy `amount` would.
static func light_energy(amount: float, range_m: float) -> float:
	return amount * pow(maxf(range_m * 0.25, 1.0), ATTENUATION)


func random_dir() -> Vector3:
	var z := rng.randf_range(-1.0, 1.0)
	var a := rng.randf() * TAU
	var r := sqrt(maxf(1.0 - z * z, 0.0))
	return Vector3(r * cos(a), r * sin(a), z)


## The box of all meshes below `node`, in its space; zero size when it has none.
static func bounds_of(node: Node3D) -> AABB:
	var out := AABB()
	var first := true
	var inv := node.global_transform.affine_inverse()
	var list: Array[Node] = node.find_children("*", "MeshInstance3D", true, false)
	if node is MeshInstance3D:
		list.append(node)
	for n in list:
		var mi := n as MeshInstance3D
		if mi.mesh == null or mi.top_level:
			continue
		var bb := (inv * mi.global_transform) * mi.mesh.get_aabb()
		out = bb if first else out.merge(bb)
		first = false
	return out


# --- inside -------------------------------------------------------------------------------

func _aim(e: GunsBeam, to: Variant) -> void:
	if to is Node3D:
		e.to_node = to
		e.b = e.to_node.global_position
	else:
		e.to_pos = to
		e.b = e.to_pos


static func _deepen(c: Color) -> Color:
	var top := maxf(c.r, maxf(c.g, maxf(c.b, 0.001)))
	return Color(c.r * c.r / top, c.g * c.g / top, c.b * c.b / top)


func _material(shader: Shader, priority: int) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = shader
	m.render_priority = priority
	return m


func _pool(cap: int, mesh: Mesh, mat: Material) -> Pool:
	var p := Pool.new()
	p.setup(cap, mesh, mat)
	add_child(p)
	return p


func _later(delay: float, pos: Vector3, kind: String, colour: Color, light: float, range_m: float, life := 0.16,
		size := 0.0) -> void:
	var e := Pending.new()
	e.t = clock + delay
	e.pos = pos
	e.kind = kind
	e.colour = colour
	e.light = light
	e.range_m = range_m
	e.size = size
	if kind == "":
		e.kind = "light:%f" % life
	var key := int(e.t * BUCKETS_PER_S)
	if not _pending.has(key):
		var fresh: Array[Pending] = []
		_pending[key] = fresh
	(_pending[key] as Array[Pending]).append(e)


func _run_pending() -> void:
	var now := int(clock * BUCKETS_PER_S)
	while _bucket <= now:
		if _pending.has(_bucket):
			var list: Array[Pending] = _pending[_bucket]
			var keep: Array[Pending] = []
			for e in list:
				if e.t > clock:
					keep.append(e)
					continue
				var life := 0.16
				if e.kind.begins_with("light:"):
					life = e.kind.substr(6).to_float()
				elif e.kind.begins_with("cue:"):
					cue.emit(e.kind.substr(4), e.pos, e.size, 0.0)
				else:
					landed.emit(e.pos, e.kind)
					if e.kind == "tracer":
						cue.emit("hit", e.pos, e.size, 0.0)
				if e.light > 0.0:
					flash_light(e.pos, e.colour, e.light, e.range_m, life)
			if not keep.is_empty():
				_pending[_bucket] = keep
				return
			_pending.erase(_bucket)
		if _bucket == now:
			return
		_bucket += 1


func _run_plumes() -> void:
	var i := 0
	while i < _plume_list.size():
		if not is_instance_valid(_plume_list[i]):
			_plume_list.remove_at(i)
			continue
		var p := _plume_list[i]
		i += 1
		if not p.is_inside_tree() or not p.is_visible_in_tree() or p.power <= 0.005:
			if p.light != null:
				p.light.light_energy = 0.0
			continue
		var t := p.global_transform
		var scale_k := t.basis.z.length()
		var back := t.basis.z / maxf(scale_k, 0.0001)
		var half := p.radius * 2.7 * scale_k
		var box := Basis(t.basis.x.normalized() * half, t.basis.y.normalized() * half, back * p.length * scale_k)
		_plumes.push(Transform3D(box, t.origin), p.colour, Color(p.power, p.seed_value, 1.0 / 2.7, 1.0))
		var r := p.radius * scale_k
		var flick := 0.95 + 0.05 * sin(clock * 83.0 + p.seed_value * 40.0)
		# looking into the nozzle the halo is smaller and weaker: the disc and its rim stay readable
		var cam := get_viewport().get_camera_3d()
		var into := 0.0
		if cam != null:
			into = pow(maxf(back.dot((cam.global_position - t.origin).normalized()), 0.0), 4.0)
		glow(t.origin + back * r * 0.4, p.colour, 0.17 * p.power * flick * (1.0 - 0.6 * into), r * (3.6 - 1.4 * into), 3, 1.0)
		glow(t.origin + back * r * 0.2, p.colour.lerp(Color.WHITE, 0.3 * (1.0 - into)), 0.14 * p.power * flick * (1.0 - 0.4 * into),
				r * 1.25, 3, 1.5)
		if p.light != null:
			p.light.light_energy = light_energy(1.1 * p.power * flick, p.light.omni_range)


func _run_lights(dt: float) -> void:
	for i in FLASH_LIGHTS:
		if _flash_left[i] <= 0.0:
			continue
		_flash_left[i] -= dt
		var k := clampf(_flash_left[i] / _flash_life[i], 0.0, 1.0)
		_flash_lights[i].light_energy = _flash_peak[i] * k * k
		if _flash_left[i] <= 0.0:
			_flash_lights[i].visible = false
