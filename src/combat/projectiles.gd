class_name ProjectilePool
extends RefCounted
## Pooled kinetic projectiles (docs/plan-combat-2.md, decision 5): struct-of-arrays, no node per shot.
##
## `fire(def, from, vel, team, shooter, scale)`: `vel` is the MUZZLE velocity relative to the shooter (speed x
## aim direction); the pool adds the shooter's own velocity (so `CombatMath.intercept(p, v, tp, tv, speed)`
## leads correctly) and the def's spread. Callers must not add the shooter velocity themselves.
##
## Per physics tick every shot sweeps the segment p -> p + v dt: (1) hostile shield bubbles
## (`shield_query`, default `ShieldSystem.first_hit`), (2) a Jolt ray (mask 1, shooter excluded; friendly bodies
## are passed through), (3) on a VoxelBody `Combat.apply_hit` (sphere, shield, hit_landed), then for rounds with
## `pierce` a `VoxelBody.damage_line` through the grid and an impulse. A shield that breaks lets the overflow
## continue with the rest of the shot. PD and flak rounds carry a proximity fuse against hostile missiles
## (closest approach inside the tick, so the burst sits at the intercept point). Rendering: one MultiMesh per
## visual bucket in a `ProjectileView` child of `Combat.current`, positions interpolated.

const BUCKETS: Array[String] = ["tracer", "slug", "flak", "tracer_pd"]
const _COLORS: Array[Color] = [Color(1.0, 0.72, 0.28), Color(0.55, 0.95, 1.0), Color(1.0, 0.5, 0.15), Color(0.7, 0.85, 1.0)]
## Fallback meshes (length along -Z, metres), used when MeshSlots has no `proj_<visual>`.
const _FALLBACK_SIZE: Array[Vector3] = [Vector3(0.07, 0.07, 2.4), Vector3(0.18, 0.18, 7.0), Vector3(0.45, 0.45, 0.45), Vector3(0.05, 0.05, 1.4)]
const _MAX_SEGMENT_HOPS := 4

## Query for the first hostile bubble on a segment: Callable(from, to, team) -> Dictionary (see ShieldSystem.first_hit).
var shield_query: Callable = ShieldSystem.first_hit
## Spread dice (tests seed it).
var rng := Rand.make()
## Seconds the last `step` took, microseconds spent (read by measurements).
var last_step_us := 0

## Stable ids for the shooter records (MP7: no instance ids in combat data). In a booted game these are the `NetIds`
## of the world; bodies without one (a Main-less test holder, a detached home) get a local id above `NetIds.MAX_ID`.
var ids := BodyIds.new()
## Shots fired so far per shooter id: the counter of `shot_seed` (the spread of a shot depends on shooter and count only).
var _shot_count: Dictionary = {}

var _n := 0
var _cap_alloc := 0
var _serial := 0
var _pos := PackedVector3Array()
var _vel := PackedVector3Array()
var _life := PackedFloat32Array()
var _age := PackedFloat32Array()
var _amount := PackedFloat32Array()
var _pierce := PackedFloat32Array()
var _impulse := PackedFloat32Array()
var _def := PackedInt32Array()
var _team := PackedInt32Array()
var _shooter := PackedInt64Array()
var _born := PackedInt64Array()
var _turret := PackedByteArray()
var _rid: Array[RID] = []

var _defs: Array[WeaponDef] = []
var _def_index: Dictionary = {}
var _def_bucket := PackedInt32Array()

var _q := PhysicsRayQueryParameters3D.new()
var _ex: Array[RID] = []
var _view: Node3D = null
var _mm: Array[MultiMesh] = []
## One float buffer for every bucket: bucket b owns [b * _cap_alloc * 12, (b + 1) * _cap_alloc * 12).
var _buf := PackedFloat32Array()


func _init() -> void:
	_q.collision_mask = 1
	_q.collide_with_areas = false
	_q.hit_from_inside = false


# --- public -----------------------------------------------------------------------------------

## The seed of one shot's spread dice: a hash of the shooter's NetId and its shot counter (1 for the first shot), so the
## host and anything replaying it draw the same vector (MP5). Pure function, no state.
static func shot_seed(shooter_net_id: int, shot_counter: int) -> int:
	return Galaxy.mix(shooter_net_id, shot_counter)


## Spawns a shot; returns its id (a serial, stable while it lives) or -1. Over `Tuning.proj_max` the shooter's
## oldest shot (else the oldest of all) is recycled.
func fire(def: WeaponDef, from: Vector3, vel: Vector3, team: int, shooter: VoxelBody, scale: float) -> int:
	if def == null or vel.length_squared() < 1e-6:
		return -1
	var cap := maxi(Tuning.g().proj_max, 1)
	_ensure_alloc(cap)
	var sid: int = ids.id_of(shooter) if (shooter != null and is_instance_valid(shooter)) else 0
	var slot := _n
	if _n >= cap:
		slot = _oldest_slot(sid)
	else:
		_n += 1
	var kit := shooter.faction if sid != 0 else -1
	var speed := vel.length()
	var muzzle := vel
	if def.spread_deg > 0.0:
		var dice := rng
		if sid != 0:
			var n := (_shot_count.get(sid, 0) as int) + 1
			_shot_count[sid] = n
			dice = RandomNumberGenerator.new()
			dice.seed = shot_seed(sid, n)
		muzzle = _spread(vel, deg_to_rad(def.spread_deg), dice)
	var v := muzzle
	var rid := RID()
	if sid != 0:
		rid = shooter.get_rid()
		if not shooter.freeze:
			v += shooter.linear_velocity
	var life := Weapons.stat(def, "lifetime_s", kit)
	if life <= 0.0:
		life = 3.0
	var rng_m := Weapons.stat(def, "range_m", kit)
	if rng_m > 0.0:
		life = minf(life, rng_m / speed)
	_serial += 1
	_pos[slot] = from
	_vel[slot] = v
	_life[slot] = life
	_age[slot] = 0.0
	_amount[slot] = Weapons.stat(def, "amount", kit) * scale
	_pierce[slot] = def.pierce * scale
	_impulse[slot] = def.impulse * Tuning.g().kinetic_impulse_mult
	_def[slot] = _def_slot(def)
	_team[slot] = team
	_shooter[slot] = sid
	_born[slot] = _serial
	_turret[slot] = 1 if Combat.turret_firing else 0
	_rid[slot] = rid
	return _serial


func count() -> int:
	return _n


## True while shot `id` (as returned by `fire`) is in flight.
func has(id: int) -> bool:
	return id > 0 and _born.find(id) >= 0 and _born.find(id) < _n


func position_of(id: int) -> Vector3:
	var s := _slot_of(id)
	return _pos[s] if s >= 0 else Vector3.ZERO


func velocity_of(id: int) -> Vector3:
	var s := _slot_of(id)
	return _vel[s] if s >= 0 else Vector3.ZERO


func clear() -> void:
	for s in _n:
		_born[s] = 0
	_n = 0


## As new: no shots, and shooters are numbered from 1 again (the spread dice hang on that number, see `shot_seed`).
func restart() -> void:
	clear()
	ids = BodyIds.new()
	_shot_count.clear()


## Advances every shot by `delta` and resolves hits.
func step(delta: float) -> void:
	if _n == 0:
		last_step_us = 0
		return
	var t0 := Time.get_ticks_usec()
	var combat := Combat.current
	if combat == null or not combat.is_inside_tree():
		_age_out(delta)
		last_step_us = Time.get_ticks_usec() - t0
		return
	var space := combat.get_world_3d().direct_space_state
	var fuse_on := combat.missile_count() > 0
	var i := _n - 1
	while i >= 0:
		if _advance(i, delta, combat, space, fuse_on):
			_remove(i)
		i -= 1
	last_step_us = Time.get_ticks_usec() - t0


## Writes the MultiMesh buffers for the current positions, `frac` = physics interpolation fraction.
func render(frac: float) -> void:
	if _mm.is_empty():
		return
	var dt := 1.0 / float(Engine.physics_ticks_per_second)
	var counts := PackedInt32Array([0, 0, 0, 0])
	var up := Vector3.UP
	for s in _n:
		var b := _def_bucket[_def[s]]
		var v := _vel[s]
		var p := _pos[s] - v * minf((1.0 - frac) * dt, _age[s])
		var d := v.normalized()
		var z := -d
		var x := (up if absf(d.y) < 0.99 else Vector3.RIGHT).cross(z).normalized()
		var y := z.cross(x)
		var k := (b * _cap_alloc + counts[b]) * 12
		_buf[k] = x.x
		_buf[k + 1] = y.x
		_buf[k + 2] = z.x
		_buf[k + 3] = p.x
		_buf[k + 4] = x.y
		_buf[k + 5] = y.y
		_buf[k + 6] = z.y
		_buf[k + 7] = p.y
		_buf[k + 8] = x.z
		_buf[k + 9] = y.z
		_buf[k + 10] = z.z
		_buf[k + 11] = p.z
		counts[b] += 1
	for b in BUCKETS.size():
		var mm := _mm[b]
		mm.visible_instance_count = counts[b]
		if counts[b] > 0:
			mm.buffer = _buf.slice(b * _cap_alloc * 12, (b + 1) * _cap_alloc * 12)


# --- storage ----------------------------------------------------------------------------------

func _ensure_alloc(cap: int) -> void:
	if cap > _cap_alloc:
		_pos.resize(cap)
		_vel.resize(cap)
		_life.resize(cap)
		_age.resize(cap)
		_amount.resize(cap)
		_pierce.resize(cap)
		_impulse.resize(cap)
		_def.resize(cap)
		_team.resize(cap)
		_shooter.resize(cap)
		_born.resize(cap)
		_turret.resize(cap)
		_rid.resize(cap)
		_cap_alloc = cap
		_buf.resize(cap * 12 * BUCKETS.size())
		for b in _mm.size():
			_mm[b].instance_count = cap
	_ensure_view(_cap_alloc)


func _def_slot(def: WeaponDef) -> int:
	if _def_index.has(def):
		return _def_index[def] as int
	var k := _defs.size()
	_defs.append(def)
	_def_index[def] = k
	var vis := def.visual if BUCKETS.has(def.visual) else "tracer"
	if def.family == "pd" and vis == "tracer":
		vis = "tracer_pd"
	_def_bucket.append(BUCKETS.find(vis))
	return k


func _slot_of(id: int) -> int:
	if id <= 0:
		return -1
	var s := _born.find(id)
	return s if (s >= 0 and s < _n) else -1


func _oldest_slot(shooter_id: int) -> int:
	var best := -1
	var best_born := 9223372036854775807
	var any := -1
	var any_born := 9223372036854775807
	for s in _n:
		var bn := _born[s]
		if bn < any_born:
			any_born = bn
			any = s
		if _shooter[s] == shooter_id and bn < best_born:
			best_born = bn
			best = s
	return best if best >= 0 else any


func _remove(i: int) -> void:
	var last := _n - 1
	if i != last:
		_pos[i] = _pos[last]
		_vel[i] = _vel[last]
		_life[i] = _life[last]
		_age[i] = _age[last]
		_amount[i] = _amount[last]
		_pierce[i] = _pierce[last]
		_impulse[i] = _impulse[last]
		_def[i] = _def[last]
		_team[i] = _team[last]
		_shooter[i] = _shooter[last]
		_born[i] = _born[last]
		_turret[i] = _turret[last]
		_rid[i] = _rid[last]
	_born[last] = 0
	_n -= 1


func _age_out(delta: float) -> void:
	var i := _n - 1
	while i >= 0:
		_life[i] -= delta
		_pos[i] += _vel[i] * delta
		_age[i] += delta
		if _life[i] <= 0.0:
			_remove(i)
		i -= 1


func _spread(vel: Vector3, angle: float, dice: RandomNumberGenerator) -> Vector3:
	var d := vel.normalized()
	var a := (Vector3.UP if absf(d.y) < 0.99 else Vector3.RIGHT).cross(d).normalized()
	var b := d.cross(a)
	var theta := angle * sqrt(dice.randf())
	var phi := dice.randf() * TAU
	var dir := d * cos(theta) + (a * cos(phi) + b * sin(phi)) * sin(theta)
	return dir * vel.length()


# --- simulation -------------------------------------------------------------------------------

## Moves shot `i`; true when it is spent (hit, burst or out of life).
func _advance(i: int, delta: float, combat: Combat, space: PhysicsDirectSpaceState3D, fuse_on: bool) -> bool:
	var a := _pos[i]
	var v := _vel[i]
	var dt := delta
	var expiring := false
	if _life[i] <= delta:
		dt = maxf(_life[i], 0.0)
		expiring = true
	_life[i] -= delta
	_age[i] += delta
	var b := a + v * dt
	var def := _defs[_def[i]]
	var team := _team[i]
	if fuse_on and def.prox_m > 0.0:
		var fused := _fuse(i, def, a, v, dt, team, combat)
		if fused:
			return true
	var dir := v.normalized()
	var amount := _amount[i]
	var pierce := _pierce[i]
	var from := a
	_ex.clear()
	if _rid[i].is_valid():
		_ex.append(_rid[i])
	var shooter: VoxelBody = null
	if _shooter[i] != 0:
		shooter = ids.body(_shooter[i])
	for _hop in _MAX_SEGMENT_HOPS:
		var span := from.distance_to(b)
		if span < 1e-4:
			break
		var sh_t := INF
		var sh: Dictionary = {}
		if shield_query.is_valid():
			sh = shield_query.call(from, b, team) as Dictionary
			if not sh.is_empty():
				sh_t = (sh["t"] as float) * span
		_q.from = from
		_q.to = b
		_q.exclude = _ex
		var h := space.intersect_ray(_q)
		var ray_d := INF
		if not h.is_empty():
			ray_d = from.distance_to(h["position"] as Vector3)
		if sh_t < INF and sh_t <= ray_d:
			var shield := sh["shield"] as ShieldSystem
			var spos := sh["pos"] as Vector3
			if shield == null or not is_instance_valid(shield) or shield.body == null:
				break
			# vs_ships scales the bubble too (a ship's shield), same as the voxel path in _hit().
			var mult := def.vs_ships if shield.body is Ship else 1.0
			var left := shield.absorb(amount * mult, Damage.Type.KINETIC, spos) / maxf(mult, 1e-6)
			combat.turret_hit = _turret[i] == 1
			combat.hit_landed.emit(shooter, shield.body, Damage.Layer.SHIELD, (amount - left) * mult, spos)
			combat.turret_hit = false
			combat.shield_hit.emit(shield.body, spos, not shield.is_up())
			if left <= 0.0:
				return true
			var keep := left / maxf(amount, 1e-6)
			amount = left
			pierce *= keep
			from = spos + dir * 0.02
			continue
		if h.is_empty():
			break
		var vb := h["collider"] as VoxelBody
		var hit_pos := h["position"] as Vector3
		if vb != null and ((team >= 0 and Combat.team_of(vb) == team) or _is_debris_of(vb, shooter)):
			_ex.append(vb.get_rid())
			from = hit_pos + dir * 0.05
			continue
		_hit(i, def, vb, hit_pos, h["normal"] as Vector3, dir, amount, pierce, from, shooter, combat)
		return true
	# What a broken bubble left of the shot travels on with it.
	_amount[i] = amount
	_pierce[i] = pierce
	_pos[i] = b
	return expiring


## True when `vb` is the shooter itself or a piece torn off it (station turrets have no team of their own).
static func _is_debris_of(vb: VoxelBody, shooter: VoxelBody) -> bool:
	if shooter == null:
		return false
	var b := vb
	var hops := 0
	while b != null and hops < 8:
		if b == shooter:
			return true
		b = b.source_body
		hops += 1
	return false


## Damage of a shot that reached `vb` at `pos`.
func _hit(i: int, def: WeaponDef, vb: VoxelBody, pos: Vector3, normal: Vector3, dir: Vector3, amount: float, pierce: float, from: Vector3, shooter: VoxelBody, combat: Combat) -> void:
	if def.family == "pd" and def.radius > 1.5:
		_burst(combat, def, pos, amount, -1, 0.0, _team[i])
	if vb == null:
		return
	var eff := amount * (def.vs_ships if vb is Ship else 1.0)
	var sh := vb.shield
	var shielded := sh != null and is_instance_valid(sh) and sh.is_up() and not sh.holds(from)
	combat.turret_hit = _turret[i] == 1
	combat.apply_hit(vb, pos, normal, Damage.Type.KINETIC, eff, def.radius, shooter, _team[i], from)
	combat.turret_hit = false
	if shielded or not is_instance_valid(vb):
		return
	if pierce > 0.0 and vb.grid != null and vb.grid.count > 0:
		vb.damage_line(pos + dir * (0.02 * vb.voxel_size), dir, pierce, Damage.Type.KINETIC, shooter, Tuning.g().kinetic_dda_max_cells)
	if _impulse[i] > 0.0 and not vb.freeze and is_instance_valid(vb):
		vb.apply_impulse(dir * _impulse[i], pos - vb.global_position)


## Proximity fuse against hostile missiles: closest approach inside this tick within `prox_m`.
func _fuse(i: int, def: WeaponDef, a: Vector3, v: Vector3, dt: float, team: int, combat: Combat) -> bool:
	var reach := def.prox_m + (v.length() + 400.0) * dt
	var ids := combat.hostile_missiles(team, a, reach)
	if ids.is_empty():
		return false
	var best_t := INF
	var best_id := -1
	var best_p := Vector3.ZERO
	for id in ids:
		var r := combat.missile_pos(id) - a
		var w := combat.missile_vel(id) - v
		var ww := w.dot(w)
		var t := 0.0 if ww < 1e-9 else clampf(-r.dot(w) / ww, 0.0, dt)
		if (r + w * t).length() <= def.prox_m and t < best_t:
			best_t = t
			best_id = id
			best_p = a + v * t
	if best_id < 0:
		return false
	_burst(combat, def, best_p, _amount[i], best_id, best_t, team)
	return true


## Fused or contact burst of a PD/flak round at `at`: the fused missile takes the damage, flak (radius over
## 1.5 m) also every hostile missile within `radius` of the burst (positions advanced by `t`).
func _burst(combat: Combat, def: WeaponDef, at: Vector3, amount: float, fused_id: int, t: float, team: int) -> void:
	if fused_id >= 0:
		combat.damage_missile(fused_id, amount)
	if def.radius > 1.5:
		for id in combat.hostile_missiles(team, at, def.radius + 60.0):
			if id == fused_id:
				continue
			if (combat.missile_pos(id) + combat.missile_vel(id) * t).distance_to(at) <= def.radius:
				combat.damage_missile(id, amount)
		combat.exploded.emit(at, def.radius)


# --- rendering --------------------------------------------------------------------------------

class ProjectileView extends Node3D:
	var pool: ProjectilePool

	func _process(_delta: float) -> void:
		if pool != null:
			pool.render(Engine.get_physics_interpolation_fraction())


func _ensure_view(cap: int) -> void:
	var host := Combat.current
	if host == null:
		return
	if _view != null and is_instance_valid(_view) and _view.get_parent() == host:
		return
	if _view != null and is_instance_valid(_view):
		_view.queue_free()
	var view := ProjectileView.new()
	view.name = "ProjectileView"
	view.pool = self
	_mm.clear()
	_buf.resize(cap * 12 * BUCKETS.size())
	for b in BUCKETS.size():
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = _bucket_mesh(b)
		mm.instance_count = cap
		mm.visible_instance_count = 0
		mm.custom_aabb = AABB(Vector3(-1.0e5, -1.0e5, -1.0e5), Vector3(2.0e5, 2.0e5, 2.0e5))
		var mmi := MultiMeshInstance3D.new()
		mmi.name = BUCKETS[b]
		mmi.multimesh = mm
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mmi.material_override = _bucket_material(b)
		view.add_child(mmi)
		_mm.append(mm)
	_view = view
	host.add_child(view)


func _bucket_mesh(b: int) -> Mesh:
	var key := "proj_" + (BUCKETS[b] as String).trim_suffix("_pd")
	var m := MeshSlots.get_mesh(key, FactionKits.WORLD)
	if m != null:
		return m
	var box := BoxMesh.new()
	box.size = _FALLBACK_SIZE[b]
	return box


func _bucket_material(b: int) -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = _COLORS[b]
	mat.emission_enabled = true
	mat.emission = _COLORS[b]
	mat.emission_energy_multiplier = 1.6
	return mat


## Body <-> stable id for the records of a pool. `NetIds` of the running world when there is one (Combat sits under
## Main), else ids of its own above `NetIds.MAX_ID`. Resolving never touches instance ids.
class BodyIds:
	extends RefCounted
	const LOCAL_BASE := 65536
	var _net: NetIds = null
	var _local: Dictionary = {}   # int -> VoxelBody
	var _of: Dictionary = {}      # VoxelBody -> int
	var _next := LOCAL_BASE

	func _netids() -> NetIds:
		if _net != null and is_instance_valid(_net):
			return _net
		_net = null
		var cb := Combat.current
		if cb != null:
			var m := cb.get_parent() as Main
			if m != null:
				_net = NetIds.of(m)
		return _net

	## 0 for null.
	func id_of(b: VoxelBody) -> int:
		if b == null or not is_instance_valid(b):
			return 0
		var n := _netids()
		if n != null:
			var id := n.id_of(b)
			if id != 0:
				return id
		var have := _of.get(b, 0) as int
		if have != 0:
			return have
		if _local.size() > 256:
			_prune()
		var nid := _next
		_next += 1
		_local[nid] = b
		_of[b] = nid
		b.tree_exiting.connect(_forget.bind(b), CONNECT_ONE_SHOT)
		return nid

	## Null when the id is unknown, the body is gone or (NetIds) outside the tree.
	func body(id: int) -> VoxelBody:
		if id <= 0:
			return null
		if id < LOCAL_BASE:
			var n := _netids()
			return n.body(id) if n != null else null
		var v: Variant = _local.get(id, null)
		if v == null or not is_instance_valid(v):
			return null
		return v as VoxelBody

	func _forget(b: VoxelBody) -> void:
		var id := _of.get(b, 0) as int
		_of.erase(b)
		_local.erase(id)

	func _prune() -> void:
		for k: int in _local.keys():
			if not is_instance_valid(_local[k]):
				_local.erase(k)
