class_name CombatFx
extends Node
## Muzzle flashes, impact sparks, explosions, shield ripples and their sounds, driven by Combat signals
## (docs/plan-combat-2.md, section looks and sound). Everything goes through the pooled `Fx` / `Sfx`
## helpers, so a heavy fight costs a fixed amount of particles and sound voices.

const COL_SHIELD := Color(0.35, 1.5, 2.0)
const COL_ARMOR := Color(1.8, 1.8, 1.9)
const COL_HULL := Color(2.0, 0.9, 0.3)
const COL_ROCK := Color(0.9, 0.8, 0.7)
const COL_FLASH_KINETIC := Color(2.0, 1.6, 0.8)
const COL_FLASH_LASER := Color(2.0, 0.7, 0.4)
const COL_FLASH_RAIL := Color(0.6, 1.6, 2.0)
const COL_FLASH_MISSILE := Color(2.0, 1.2, 0.4)
const COL_FLASH_PD := Color(1.8, 1.8, 1.2)
const COL_BLAST := Color(2.0, 0.85, 0.25)
const COL_BLAST_CORE := Color(2.0, 1.8, 1.2)
## Same sound at most once per this many seconds (a salvo is one sound, not eight).
const SOUND_GAP_S := 0.045
## Impact and ripple effects per target at most this often: beams call apply_hit every physics tick, and a
## continuous laser must not flood the shared Fx pools or the sound voices (main.gd also sparks on its own).
const HIT_FX_GAP_S := 0.12
const SHIELD_FX_GAP_S := 0.2
## A single hit at least this heavy has its own gate, so a beam ticking on the same layer cannot swallow it.
const HEAVY_HIT := 15.0
## Point-defence muzzle effects per turret at most this often (the sound has its own gap).
const PD_FX_GAP_S := 0.2
const SHIELD_SOUND_GAP_S := 0.25
const MISSILE_HEARD_M := 160.0
const SHAKE_RANGE_M := 120.0
## Camera shake never exceeds this per explosion (ShipCamera caps the sum at 1.5).
const SHAKE_MAX := 0.55
## Seconds between looks at the missile pool for the flight hum.
const LOOP_TICK_S := 0.15
## Fireball sprites (additive spheres that swell and fade) and how long they live.
const BALLS := 6
const BALL_LIFE_S := 0.55

var combat: Combat
var fx: Fx
var sfx: Sfx

var _clock := 0.0
var _last_sound: Dictionary = {}
var _last_fx: Dictionary = {}  # gate key -> clock of the last accepted effect
var _loop_t := 0.0
var _balls: Array[MeshInstance3D] = []
var _ball_mats: Array[StandardMaterial3D] = []
var _ball_t: PackedFloat32Array = PackedFloat32Array()
var _ball_r: PackedFloat32Array = PackedFloat32Array()
var _next_ball := 0


## `fx` / `sfx` default to the ones on the parent (Main); pass them in a test or tool scene.
func setup(c: Combat, fx_in: Fx = null, sfx_in: Sfx = null) -> void:
	if combat != null:
		return
	combat = c
	fx = fx_in if fx_in != null else _from_parent("fx") as Fx
	sfx = sfx_in if sfx_in != null else _from_parent("sfx") as Sfx
	combat.fired.connect(_on_fired)
	combat.hit_landed.connect(_on_hit_landed)
	combat.missile_destroyed.connect(_on_missile_destroyed)
	combat.exploded.connect(_on_exploded)
	combat.shield_hit.connect(_on_shield_hit)
	_build_balls()


func _build_balls() -> void:
	if not _balls.is_empty():
		return
	var sph := SphereMesh.new()
	sph.radius = 1.0
	sph.height = 2.0
	sph.radial_segments = 12
	sph.rings = 6
	for i in BALLS:
		var m := Fx.beam_material(Color(COL_BLAST, 0.0)) as StandardMaterial3D
		var mi := MeshInstance3D.new()
		mi.mesh = sph
		mi.material_override = m
		mi.visible = false
		mi.top_level = true
		add_child(mi)
		_balls.append(mi)
		_ball_mats.append(m)
		_ball_t.append(1.0)
		_ball_r.append(1.0)


func _spawn_ball(pos: Vector3, radius: float) -> void:
	if _balls.is_empty():
		return
	var i := _next_ball
	_next_ball = (_next_ball + 1) % BALLS
	_balls[i].global_position = pos
	_ball_t[i] = 0.0
	_ball_r[i] = radius
	_balls[i].visible = true


func _from_parent(prop: String) -> Object:
	var p := get_parent()
	if p == null:
		return null
	return p.get(prop) as Object


func _process(delta: float) -> void:
	_clock += delta
	_update_balls(delta)
	_loop_t -= delta
	if _loop_t > 0.0 or combat == null or sfx == null:
		return
	_loop_t = LOOP_TICK_S
	_update_missile_loop()


func _update_balls(delta: float) -> void:
	for i in _balls.size():
		var t := _ball_t[i]
		if t >= 1.0:
			continue
		t = minf(t + delta / BALL_LIFE_S, 1.0)
		_ball_t[i] = t
		if t >= 1.0:
			_balls[i].visible = false
			continue
		var grow := 1.0 - pow(1.0 - t, 3.0)
		var sz := _ball_r[i] * (0.25 + 0.75 * grow)
		_balls[i].scale = Vector3(sz, sz, sz)
		var a := (1.0 - t) * (1.0 - t) * 0.35
		_ball_mats[i].albedo_color = Color(2.0, 1.1 - 0.6 * t, 0.3, a)


## Flight hum: loudest when a missile is close to the camera, silent when none is within earshot.
func _update_missile_loop() -> void:
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	var level := 0.0
	if cam != null and combat.missile_count() > 0:
		var ids := combat.hostile_missiles(-99, cam.global_position, MISSILE_HEARD_M)
		var n := mini(ids.size(), 4)
		if n > 0:
			var d := cam.global_position.distance_to(combat.missile_pos(ids[0]))
			level = clampf(1.0 - d / MISSILE_HEARD_M, 0.0, 1.0) * clampf(0.5 + 0.2 * float(n), 0.0, 1.0)
	sfx.set_loop("missile_loop", level * 0.7, 1.0)


func _on_fired(_source: VoxelBody, def: WeaponDef, muzzle: Vector3, dir: Vector3) -> void:
	if fx == null or def == null:
		return
	var small := def.size == "S"
	var big := def.size == "L"
	var sz := 0.6 if small else (1.6 if big else 1.0)
	match def.family:
		"laser":
			fx.flash(muzzle, 1.5 * sz)
			fx.burst(muzzle, COL_FLASH_LASER, 4, 3.0 * sz)
		"kinetic":
			if def.visual == "slug":
				fx.flash(muzzle, 3.0 * sz)
				fx.burst(muzzle, COL_FLASH_RAIL, 8, 9.0 * sz)
				_sound("rail", muzzle, -2.0 + 3.0 * (sz - 1.0), 1.0 if not small else 1.15)
			else:
				fx.flash(muzzle, 2.0 * sz)
				fx.burst(muzzle, COL_FLASH_KINETIC, 6, 6.0 * sz)
				fx.spark(muzzle, dir, true, 4, 8.0 * sz)
				_sound("cannon", muzzle, -4.0 + 3.0 * (sz - 1.0), 1.25 if small else (0.85 if big else 1.0))
		"missile":
			fx.flash(muzzle, 1.5 * sz)
			fx.burst(muzzle, COL_FLASH_MISSILE, 10, 4.0 * sz)
			_sound("launch", muzzle, -3.0, 1.0 if not big else 0.8)
		"pd":
			if _gate(_source, 20, PD_FX_GAP_S):
				fx.flash(muzzle, 0.8)
				fx.burst(muzzle, COL_FLASH_PD, 3, 4.0)
			_sound("pd_rattle", muzzle, -8.0, Rand.cosmetic().randf_range(0.95, 1.1))


func _on_hit_landed(_source: Node, target: VoxelBody, layer: int, amount: float, pos: Vector3) -> void:
	# a shield hit is always followed by `shield_hit` (Combat.apply_hit), which draws the ripple
	if fx == null or layer == Damage.Layer.SHIELD:
		return
	var heavy := amount >= HEAVY_HIT
	if not _gate(target, layer + (4 if heavy else 0), HIT_FX_GAP_S):
		return
	var k := clampf(amount / 30.0, 0.0, 1.0)
	match layer:
		Damage.Layer.ARMOR:
			fx.spark(pos, Vector3.ZERO, true, 5 + int(7.0 * k), 9.0)
			fx.burst(pos, COL_ARMOR, 3 + int(4.0 * k), 5.0)
			fx.flash(pos, 0.8 + 1.2 * k)
		Damage.Layer.HULL:
			fx.spark(pos, Vector3.ZERO, true, 4 + int(6.0 * k), 7.0)
			fx.burst(pos, COL_HULL, 4 + int(6.0 * k), 5.0)
			fx.flash(pos, 0.6 + 1.0 * k)
		_:
			fx.spark(pos, Vector3.ZERO, false, 3, 6.0)
			fx.burst(pos, COL_ROCK, 3, 4.0)


func _on_shield_hit(body: VoxelBody, pos: Vector3, collapsed: bool) -> void:
	if fx == null:
		return
	if collapsed:
		fx.burst(pos, COL_SHIELD, 40, 16.0)
		fx.flash(pos, 5.0)
		_sound("shield_down", pos, 0.0, 1.0)
		_shake_from(pos, 0.25)
	elif _gate(body, -2, SHIELD_FX_GAP_S):
		fx.burst(pos, COL_SHIELD, 10, 6.0)
		fx.flash(pos, 1.6)
		_sound("shield_hit", pos, -6.0, Rand.cosmetic().randf_range(0.9, 1.15), SHIELD_SOUND_GAP_S)


## True when the effect of `kind` on `target` may play now (and records it). A null target shares one key.
func _gate(target: Object, kind: int, gap: float) -> bool:
	var key := (target.get_instance_id() if target != null else 0) * 32 + (kind + 2)
	var last: float = _last_fx.get(key, -10.0)
	if _clock - last < gap:
		return false
	if _last_fx.size() > 64:
		for k: int in _last_fx.keys():
			var t: float = _last_fx[k]
			if _clock - t > 1.0:
				_last_fx.erase(k)
	_last_fx[key] = _clock
	return true


func _on_missile_destroyed(pos: Vector3, intercepted: bool, _team: int, _source: VoxelBody) -> void:
	if fx == null:
		return
	if intercepted:
		# a pop, not a blast: the interceptor won
		fx.burst(pos, COL_FLASH_PD, 14, 9.0)
		fx.flash(pos, 2.5)
		_sound("hit", pos, -2.0, 1.6)
	else:
		fx.burst(pos, COL_FLASH_MISSILE, 8, 5.0)


func _on_exploded(pos: Vector3, radius: float) -> void:
	if fx == null:
		return
	var r := clampf(radius, 1.0, 40.0)
	fx.burst(pos, COL_BLAST, int(30.0 + 2.0 * r), 8.0 + r)
	fx.burst(pos, COL_BLAST_CORE, int(12.0 + r), 4.0 + 0.4 * r)
	fx.flash(pos, 4.0 + 0.5 * r)
	_spawn_ball(pos, r * 0.7)
	_sound("blast", pos, 2.0 + clampf(r * 0.15, 0.0, 4.0), clampf(1.2 - r * 0.015, 0.7, 1.2))
	_shake_from(pos, clampf(0.15 + r * 0.02, 0.0, SHAKE_MAX))


## Shake falls off with the distance to the camera.
func _shake_from(pos: Vector3, strength: float) -> void:
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	if cam == null or not cam.has_method("add_shake"):
		return
	var d := cam.global_position.distance_to(pos)
	var f := clampf(1.0 - d / SHAKE_RANGE_M, 0.0, 1.0)
	if f > 0.0:
		cam.call("add_shake", strength * f * f)


func _sound(name_: String, pos: Vector3, db: float, pitch: float, gap := SOUND_GAP_S) -> void:
	if sfx == null:
		return
	var last: float = _last_sound.get(name_, -10.0)
	if _clock - last < gap:
		return
	_last_sound[name_] = _clock
	sfx.play_at(name_, pos, db, pitch)
