class_name MissilePool
extends RefCounted
## Pooled missiles and explosions (docs/plan-combat-2.md, decision 5). Struct-of-arrays, no node per missile.
##
## Flight: proportional navigation (N = 4) towards the locked or acquired target, thrust along the heading
## up to the def's speed, lateral acceleration capped by `missile_turn_deg`, seeker cone 60 deg (a target
## that leaves the cone is lost for good: straight flight), lifetime, hit points.
## Hit test per physics tick on the segment p -> p + v dt: hostile shield bubble, then a Jolt ray (mask 1,
## shooter and friendly bodies skipped), then a proximity fuse (2 m) near the locked target.
## Explosions: a hostile bubble that contains the point (or that the missile struck) takes the blast first,
## then up to 4 bodies from a Jolt sphere query take `Combat.apply_hit(EXPLOSIVE)` plus an impulse. At most
## `explosions_per_tick` resolve per tick, the rest queues to the next one.
##
## Ids are `generation << 10 | slot`: a stale id (missile gone, slot reused) is ignored by every call.

const NAV_N := 4.0
const SEEKER_CONE_DEG := 60.0
## Seconds after launch in which the seeker cone is not enforced (the missile is still turning out of the tube).
const SEEKER_GRACE_S := 0.4
## Seconds between seeker scans of a missile without a target.
const ACQUIRE_INTERVAL_S := 0.2
## Proximity fuse distance to a hostile hull (m) and arming time (s).
const PROX_M := 2.0
const ARM_S := 0.15
## Launch speed as a fraction of the def's cruise speed (added to the shooter's velocity).
const LAUNCH_SPEED_FRAC := 0.35
## Impulse (N s) per point of nominal blast damage at the centre; falls off with distance.
const EXPLOSION_IMPULSE := 3.0
const EXPLOSION_BODIES := 4
const SLOT_BITS := 10
const MAX_SLOTS := 1 << SLOT_BITS
const _COS_CONE := 0.5   # cos(60 deg)

## Bodies the seeker may acquire are the `Ship` children of this node; default: the parent of `Combat.current`.
var candidate_root: Node = null

var _n := 0
var _live := 0
var _alive := PackedByteArray()
var _gen := PackedInt32Array()
var _pos := PackedVector3Array()
var _prev := PackedVector3Array()
var _vel := PackedVector3Array()
var _hp := PackedFloat32Array()
var _life := PackedFloat32Array()
var _age := PackedFloat32Array()
var _dmg := PackedFloat32Array()
var _next_acq := PackedFloat32Array()
var _team := PackedInt32Array()
var _kind := PackedByteArray()
var _lost := PackedByteArray()
## Anchor of the subsystem of `_target` it was fired at (`Subsystems.choice_for`), -1 = its middle.
var _sub := PackedInt32Array()
var _turret := PackedByteArray()
## Stable ids of shooters and targets (NetIds in a booted game, see `ProjectilePool.BodyIds`; MP7: no instance ids).
var ids := ProjectilePool.BodyIds.new()
var _shooter := PackedInt64Array()   # shooter id (0 = none)
var _target := PackedInt64Array()    # target id (0 = none)
var _defs: Array[WeaponDef] = []
var _free := PackedInt32Array()
var _per_body: Dictionary = {}
var _queue: Array[Dictionary] = []
var _blasts := 0
var _blast_frame := -1
var _tick := 0
var _ver := 0   # bumped by everything that changes which missiles live or where they are
var _snap := {}   # team -> hostile snapshot (see `_hostile_snapshot`)
var _rq := PhysicsRayQueryParameters3D.new()
var _sq := PhysicsShapeQueryParameters3D.new()
var _sphere := SphereShape3D.new()
var _view: MissileView = null

static var _meshes_ready := false


# --- public API (Combat facade) ----------------------------------------------------------------

## Launches one missile; the new id, or -1 (pool full, the shooter has `missile_per_body_max` in flight).
## `scale` multiplies the def's damage (NPC scale); `target` may be null (straight flight, seeker scan).
func launch(def: WeaponDef, from: Vector3, dir: Vector3, inherit_v: Vector3, team: int, shooter: VoxelBody, target: VoxelBody, scale: float) -> int:
	if def == null:
		return -1
	var t := Tuning.g()
	if _live >= mini(t.missile_max, MAX_SLOTS):
		return -1
	var sid := 0
	if shooter != null and is_instance_valid(shooter):
		sid = ids.id_of(shooter)
		if (_per_body.get(sid, 0) as int) >= t.missile_per_body_max:
			return -1
	var d := dir.normalized() if dir.length_squared() > 1e-12 else Vector3.FORWARD
	var slot := _alloc()
	if slot < 0:
		return -1
	_ver += 1
	_alive[slot] = 1
	_defs[slot] = def
	_pos[slot] = from
	_prev[slot] = from
	_vel[slot] = inherit_v + d * def.speed * LAUNCH_SPEED_FRAC
	_hp[slot] = def.missile_hp
	_life[slot] = def.lifetime_s if def.lifetime_s > 0.0 else 6.0
	_age[slot] = 0.0
	_dmg[slot] = def.amount * scale * t.weapon_dmg_mult
	_next_acq[slot] = 0.0
	_team[slot] = team
	_kind[slot] = _kind_of(def)
	_lost[slot] = 0
	_sub[slot] = Subsystems.choice_for(shooter, target) if target != null else -1
	_turret[slot] = 1 if Combat.turret_firing else 0
	_shooter[slot] = sid
	_target[slot] = ids.id_of(target)
	_live += 1
	if sid != 0:
		_per_body[sid] = (_per_body.get(sid, 0) as int) + 1
	_ensure_view()
	return (_gen[slot] << SLOT_BITS) | slot


## Detonates a blast now (or next tick when `explosions_per_tick` is used up). Shields first, then bodies.
func explode(pos: Vector3, radius: float, amount: float, team: int, source: Node) -> void:
	_blast(pos, radius, amount, team, ids.id_of(source as VoxelBody), null)


## Live hostile missiles within `range_m` of `origin`, nearest first.
func hostile(team: int, origin: Vector3, range_m: float) -> PackedInt32Array:
	var snap := _hostile_snapshot(team)
	var all_ids := snap[1] as PackedInt32Array
	var all_p := snap[2] as PackedVector3Array
	var ids := PackedInt32Array()
	var dists := PackedFloat32Array()
	var r2 := range_m * range_m
	for j in all_ids.size():
		var d2 := origin.distance_squared_to(all_p[j])
		if d2 > r2:
			continue
		# insertion sort: the list is short
		var k := ids.size()
		ids.append(0)
		dists.append(0.0)
		while k > 0 and dists[k - 1] > d2:
			ids[k] = ids[k - 1]
			dists[k] = dists[k - 1]
			k -= 1
		ids[k] = all_ids[j]
		dists[k] = d2
	return ids


## The live hostile missiles within `range_m` of `origin` with their positions and velocities in one pass:
## [ids, positions, velocities]. Same set as `hostile` but in slot order, not nearest first (no sort: callers that
## rank by their own key skip the O(n^2) insertion). Every turret system of a tick asks for the same list of one
## team, so the hostile set of a team is built once per pool state (`_ver`) and each call only cuts it by range.
func hostile_state(team: int, origin: Vector3, range_m: float) -> Array:
	var snap := _hostile_snapshot(team)
	var all_ids := snap[1] as PackedInt32Array
	var all_p := snap[2] as PackedVector3Array
	var all_v := snap[3] as PackedVector3Array
	var ids := PackedInt32Array()
	var ps := PackedVector3Array()
	var vs := PackedVector3Array()
	var r2 := range_m * range_m
	for j in all_ids.size():
		var p := all_p[j]
		if origin.distance_squared_to(p) > r2:
			continue
		ids.append(all_ids[j])
		ps.append(p)
		vs.append(all_v[j])
	return [ids, ps, vs]


## [ver, ids, positions, velocities] of all live missiles hostile to `team`, slot order. Cached per team until the
## pool changes (a launch, a kill, a step). One hostility verdict per distinct team (the rule can be a Callable).
func _hostile_snapshot(team: int) -> Array:
	var c: Variant = _snap.get(team)
	if c != null and (c as Array)[0] == _ver:
		return c as Array
	var ids := PackedInt32Array()
	var ps := PackedVector3Array()
	var vs := PackedVector3Array()
	var verdict := {}
	for i in _n:
		if _alive[i] == 0:
			continue
		var mt := _team[i]
		var h: Variant = verdict.get(mt)
		if h == null:
			h = Teams.hostile(mt, team)
			verdict[mt] = h
		if not (h as bool):
			continue
		ids.append((_gen[i] << SLOT_BITS) | i)
		ps.append(_pos[i])
		vs.append(_vel[i])
	var out: Array = [_ver, ids, ps, vs]
	_snap[team] = out
	return out


func has(id: int) -> bool:
	return _slot(id) >= 0


func pos(id: int) -> Vector3:
	var i := _slot(id)
	return _pos[i] if i >= 0 else Vector3.ZERO


func vel(id: int) -> Vector3:
	var i := _slot(id)
	return _vel[i] if i >= 0 else Vector3.ZERO


## Hit points left (0 for a stale id).
func hp(id: int) -> float:
	var i := _slot(id)
	return _hp[i] if i >= 0 else 0.0


## Id (NetId) of the missile's target (0 = none or lost).
func target_of(id: int) -> int:
	var i := _slot(id)
	return _target[i] if i >= 0 else 0


## True once the seeker lost its target (left the cone).
func is_lost(id: int) -> bool:
	var i := _slot(id)
	return i >= 0 and _lost[i] != 0


## Shot at by point defence: past its hit points the missile pops without damage.
func damage(id: int, amount: float) -> void:
	var i := _slot(id)
	if i < 0 or amount <= 0.0:
		return
	_hp[i] -= amount
	if _hp[i] <= 0.0:
		var p := _pos[i]
		var owner_team := _team[i]
		var owner_body := _shooter_body(i)
		_kill(i)
		if Combat.current != null:
			Combat.current.missile_destroyed.emit(p, true, owner_team, owner_body)


## Missiles aimed at `b` that are within `Tuning.missile_warn_dist` of it (HUD warning).
func targeting(b: VoxelBody) -> int:
	if b == null or not is_instance_valid(b):
		return 0
	return targeting_within(b, Tuning.g().missile_warn_dist)


## Missiles aimed at `b` within `dist` metres of its centre of mass (any distance with INF).
func targeting_within(b: VoxelBody, dist: float) -> int:
	if b == null or not is_instance_valid(b) or _live == 0:
		return 0
	var bid := ids.id_of(b)
	var c := b.com_world()
	var d2 := dist * dist if dist < INF else INF
	var n := 0
	for i in _n:
		if _alive[i] != 0 and _target[i] == bid and c.distance_squared_to(_pos[i]) <= d2:
			n += 1
	return n


func count() -> int:
	return _live


## Every missile and queued blast gone, without a hit (a round of mp/duel.gd ends).
func clear() -> void:
	for i in _n:
		_kill(i)
	_queue.clear()


## One physics tick: queued blasts, guidance, hit tests, expiry, trail particles.
func step(delta: float) -> void:
	var cb := Combat.current
	if cb == null or not cb.is_inside_tree():
		return
	_tick += 1
	_ver += 1
	var frame := Engine.get_physics_frames()
	if frame != _blast_frame:   # blasts other nodes resolved earlier this frame keep counting
		_blast_frame = frame
		_blasts = 0
	var per_tick := Tuning.g().explosions_per_tick
	while not _queue.is_empty() and _blasts < per_tick:
		var e: Dictionary = _queue.pop_front()
		_blasts += 1
		var hv: Variant = e.get("hint")   # may be freed since it was queued: never cast before the check
		var hint: ShieldSystem = hv as ShieldSystem if is_instance_valid(hv) else null
		_resolve_blast(e["pos"] as Vector3, e["radius"] as float, e["amount"] as float, e["team"] as int, e["src"] as int, hint, e["turret"] as bool)
	if _live == 0:
		return
	var space := cb.get_world_3d().direct_space_state
	var trail: GPUParticles3D = _view.trail if _view != null and is_instance_valid(_view) else null
	var seeker_cos := cos(deg_to_rad(SEEKER_CONE_DEG))
	for i in _n:
		if _alive[i] == 0:
			continue
		var def := _defs[i]
		var age := _age[i] + delta
		_age[i] = age
		var life := _life[i] - delta
		_life[i] = life
		var p := _pos[i]
		if life <= 0.0:
			var owner_body := _shooter_body(i)
			_kill(i)
			cb.missile_destroyed.emit(p, false, _team[i], owner_body)
			continue
		# --- guidance ---
		var v := _vel[i]
		var speed := v.length()
		var hd := v / speed if speed > 1e-3 else Vector3.FORWARD
		var tid := _target[i]
		var tb: VoxelBody = null
		if tid != 0:
			tb = _target_body(tid)
			if tb == null:
				_target[i] = 0
				tid = 0
		if tb == null and _lost[i] == 0:
			_next_acq[i] -= delta
			if _next_acq[i] <= 0.0:
				_next_acq[i] = ACQUIRE_INTERVAL_S
				tb = _acquire(p, hd, _team[i], def.range_m)
				if tb != null:
					_target[i] = ids.id_of(tb)
					_sub[i] = -1
					tid = _target[i]
		var vmax := maxf(def.speed, speed)
		if tb != null:
			var tp := tb.com_world() if _sub[i] < 0 else Subsystems.world_point(tb, _sub[i])
			var tv := tb.linear_velocity
			var r := tp - p
			var d2 := r.length_squared()
			var d := sqrt(d2)
			var los := r / maxf(d, 1e-6)
			if age > SEEKER_GRACE_S and hd.dot(los) < seeker_cos:
				_target[i] = 0
				_lost[i] = 1
				tb = null
			else:
				var a_max := speed * deg_to_rad(def.missile_turn_deg)
				var rv := tv - v
				var vc := -r.dot(rv) / maxf(d, 1e-6)
				var acc := Vector3.ZERO
				if vc > 0.0:
					# true proportional navigation, inlined from CombatMath.pn_accel
					acc = (r.cross(rv) / maxf(d2, 1e-9)).cross(los) * (NAV_N * vc)
				else:
					var perp := los - hd * hd.dot(los)
					if perp.length_squared() > 1e-6:
						acc = perp.normalized() * a_max
				var al := acc.length()
				if al > a_max and al > 0.0:
					acc *= a_max / al
				v += acc * delta
				var nl := v.length()
				if nl > 1e-6:
					hd = v / nl
		speed = move_toward(speed, vmax, def.missile_accel * delta)
		v = hd * speed
		_vel[i] = v
		# --- hit test on the segment ---
		var p1 := p + v * delta
		var team := _team[i]
		var seg_end := p1
		var hint: ShieldSystem = null
		var sh := ShieldSystem.first_hit(p, p1, team)
		if not sh.is_empty():
			var hs := sh["shield"] as ShieldSystem
			# `first_hit` caches one list per frame: a bubble an earlier blast collapsed is not an obstacle.
			if hs != null and is_instance_valid(hs) and hs.is_up():
				hint = hs
				seg_end = sh["pos"] as Vector3
		var hit_pos := Vector3.ZERO
		var hit := false
		if hint != null:
			hit = true
			hit_pos = seg_end
		else:
			var rh := _ray(space, p, p1, _shooter[i], team)
			if not rh.is_empty():
				hit = true
				var col := rh["collider"] as VoxelBody
				var vs := col.voxel_size if col != null else 1.0
				hit_pos = (rh["position"] as Vector3) - (rh["normal"] as Vector3) * 0.3 * vs
		if not hit and tb != null and age > ARM_S:
			var bound := _bound_radius(tb)
			if tb.com_world().distance_to(p1) < bound + PROX_M + 4.0 and _near_hostile(space, p1, team, _shooter[i]):
				hit = true
				hit_pos = p1
		if hit:
			var dmg := _dmg[i]
			var rad := def.radius
			var src := _shooter[i]
			_kill(i)
			_blast(hit_pos, rad, dmg, team, src, hint, _turret[i] == 1)
			continue
		_prev[i] = p
		_pos[i] = p1
		if trail != null:
			trail.visible = true
			# Two particles per tick, spread along the segment, so the trail has no square steps.
			for f: float in [0.5, 1.0]:
				trail.emit_particle(Transform3D(Basis.IDENTITY, p.lerp(p1, f)), -hd * 2.0, Color(1.0, 0.65, 0.3, 1.0), Color(1, 1, 1, 1),
						GPUParticles3D.EMIT_FLAG_POSITION | GPUParticles3D.EMIT_FLAG_VELOCITY | GPUParticles3D.EMIT_FLAG_COLOR)
	_ver += 1   # a list built by a question during the step holds positions from before the moves after it


# --- slots -------------------------------------------------------------------------------------

func _alloc() -> int:
	if not _free.is_empty():
		var s := _free[_free.size() - 1]
		_free.resize(_free.size() - 1)
		return s
	if _n >= MAX_SLOTS:
		return -1
	var s := _n
	_n += 1
	_alive.append(0)
	_gen.append(1)   # generation starts at 1: a valid id is never 0
	_pos.append(Vector3.ZERO)
	_prev.append(Vector3.ZERO)
	_vel.append(Vector3.ZERO)
	_hp.append(0.0)
	_life.append(0.0)
	_age.append(0.0)
	_dmg.append(0.0)
	_next_acq.append(0.0)
	_team.append(0)
	_kind.append(0)
	_lost.append(0)
	_sub.append(-1)
	_turret.append(0)
	_shooter.append(0)
	_target.append(0)
	_defs.append(null)
	return s


func _slot(id: int) -> int:
	if id < 0:
		return -1
	var s := id & (MAX_SLOTS - 1)
	if s >= _n or _alive[s] == 0 or _gen[s] != (id >> SLOT_BITS):
		return -1
	return s


func _kill(i: int) -> void:
	if _alive[i] == 0:
		return
	_ver += 1
	_alive[i] = 0
	_gen[i] = (_gen[i] + 1) & 0xFFFFF
	_defs[i] = null
	_live -= 1
	var sid := _shooter[i]
	if sid != 0 and _per_body.has(sid):
		var c := (_per_body[sid] as int) - 1
		if c <= 0:
			_per_body.erase(sid)
		else:
			_per_body[sid] = c
	_free.append(i)


## The body that fired missile slot `i`, null when it is gone (or unknown).
func _shooter_body(i: int) -> VoxelBody:
	var sid := _shooter[i]
	return ids.body(sid)


static func _kind_of(def: WeaponDef) -> int:
	if def.visual == "torpedo":
		return 2
	return 1 if def.size == "M" else 0


# --- queries -----------------------------------------------------------------------------------

func _target_body(tid: int) -> VoxelBody:
	var b := ids.body(tid)
	if b == null or not b.is_inside_tree():
		return null
	var s := b as Ship
	if s != null and not s.alive:
		return null
	return b


func _acquire(p: Vector3, hd: Vector3, team: int, range_m: float) -> VoxelBody:
	var root := candidate_root
	if root == null and Combat.current != null:
		root = Combat.current.get_parent()
		# In the game Combat hangs under Main; the ships live under the current system's node.
		var game := root as Main
		if game != null and game.system != null:
			root = game.system
	if root == null:
		return null
	var best: VoxelBody = null
	var best_d := range_m
	var ti := TargetIndex.of(root)
	var reach := range_m + TurretSystem.NEAR_SLACK_M
	for i in ti.hostile_to(team):
		if p.distance_squared_to(ti.pos[i]) > reach * reach:
			continue
		var v: Variant = ti.ships[i]
		if not is_instance_valid(v):
			continue
		var s := v as Ship
		if not s.alive or not Teams.hostile(s.team, team) or s.grid == null or not s.is_inside_tree() or not Escape.targetable(s) \
				or (team == Teams.PLAYER and s.has_meta(Warlords.TRUCE)):
			continue
		var r := s.com_world() - p
		var d := r.length()
		if d > best_d or d < 1.0:
			continue
		if hd.dot(r / d) < _COS_CONE:
			continue
		best_d = d
		best = s
	return best


func _ray(space: PhysicsDirectSpaceState3D, a: Vector3, b: Vector3, shooter_id: int, team: int) -> Dictionary:
	var ex: Array[RID] = []
	if shooter_id != 0:
		var so := ids.body(shooter_id)
		if so != null:
			ex.append(so.get_rid())
	_rq.from = a
	_rq.to = b
	_rq.collision_mask = 1
	for attempt in 4:
		_rq.exclude = ex
		var h := space.intersect_ray(_rq)
		if h.is_empty():
			return h
		var col := h["collider"] as VoxelBody
		if col != null and team >= 0 and Combat.team_of(col) == team:
			ex.append(col.get_rid())
			continue
		return h
	return {}


## A hostile body within `PROX_M` of `p` (proximity fuse).
func _near_hostile(space: PhysicsDirectSpaceState3D, p: Vector3, team: int, shooter_id: int) -> bool:
	_sphere.radius = PROX_M
	_sq.shape = _sphere
	_sq.transform = Transform3D(Basis.IDENTITY, p)
	_sq.collision_mask = 1
	_sq.exclude = []
	for r in space.intersect_shape(_sq, 8):
		var col := r["collider"] as VoxelBody
		if col == null or shooter_id != 0 and ids.id_of(col) == shooter_id:
			continue
		if team >= 0 and Combat.team_of(col) == team:
			continue
		return true
	return false


static func _bound_radius(b: VoxelBody) -> float:
	if b.grid == null:
		return 5.0
	return Vector3(b.grid.sx, b.grid.sy, b.grid.sz).length() * 0.5 * b.voxel_size


# --- explosions --------------------------------------------------------------------------------

func _blast(pos: Vector3, radius: float, amount: float, team: int, src: int, hint: ShieldSystem, turret := false) -> void:
	# Blasts called by other nodes before `step` count against the same per-tick quota.
	var frame := Engine.get_physics_frames()
	if frame != _blast_frame:
		_blast_frame = frame
		_blasts = 0
	if _blasts < Tuning.g().explosions_per_tick:
		_blasts += 1
		_resolve_blast(pos, radius, amount, team, src, hint, turret)
	else:
		_queue.append({"pos": pos, "radius": radius, "amount": amount, "team": team, "src": src, "hint": hint, "turret": turret})


func _resolve_blast(pos: Vector3, radius: float, amount: float, team: int, src: int, hint: ShieldSystem, turret: bool) -> void:
	var cb := Combat.current
	if cb == null or not cb.is_inside_tree():
		return
	cb.turret_hit = turret
	cb.exploded.emit(pos, radius)
	var source: Node = null
	if src != 0:
		source = ids.body(src)
	var space := cb.get_world_3d().direct_space_state
	var done: Dictionary = {}   # body -> true: the bubble handled it
	var bubbles: Array[ShieldSystem] = []
	if hint != null and is_instance_valid(hint):
		bubbles.append(hint)
	for sh in ShieldSystem.all:
		if sh != null and is_instance_valid(sh) and sh != hint and sh.is_up() and sh.contains(pos):
			bubbles.append(sh)
	for sh in bubbles:
		var body := sh.body
		if body == null or not is_instance_valid(body) or done.has(body) or (team >= 0 and Combat.team_of(body) == team):
			continue
		if not sh.is_up():
			continue
		done[body] = true
		var left := sh.absorb(amount, Damage.Type.EXPLOSIVE, pos)
		if left < amount:
			cb.hit_landed.emit(source, body, Damage.Layer.SHIELD, amount - left, pos)
			cb.shield_hit.emit(body, pos, not sh.is_up())
		if left > 0.0:
			# The breaking blast: what the bubble could not hold reaches the hull.
			var hp := _hull_point(space, pos, body)
			var normal := (body.com_world() - hp).normalized()
			cb.apply_hit(body, hp, normal, Damage.Type.EXPLOSIVE, left, radius, source, team, hp + normal * 1000.0)
			_push(body, pos, amount * (left / amount), radius)
	# A queued blast whose bubble collapsed meanwhile: the burst point sits on the old bubble surface, out of
	# reach of the hull, so the hull takes it straight.
	if hint != null and is_instance_valid(hint) and not hint.is_up():
		var hb := hint.body
		if hb != null and is_instance_valid(hb) and not done.has(hb) and not (team >= 0 and Combat.team_of(hb) == team):
			done[hb] = true
			var hp2 := _hull_point(space, pos, hb)
			var n2 := (hb.com_world() - hp2).normalized()
			cb.apply_hit(hb, hp2, n2, Damage.Type.EXPLOSIVE, amount, radius, source, team, hp2 + n2 * 1000.0)
			_push(hb, pos, amount, radius)
	# Bodies in reach.
	_sphere.radius = maxf(radius, 0.1)
	_sq.shape = _sphere
	_sq.transform = Transform3D(Basis.IDENTITY, pos)
	_sq.collision_mask = 1
	_sq.exclude = []
	var found: Array[VoxelBody] = []
	var keys: Array[float] = []
	for r in space.intersect_shape(_sq, 96):
		var vb := r["collider"] as VoxelBody
		if vb == null or done.has(vb) or found.has(vb):
			continue
		var d := vb.com_world().distance_to(pos) - _bound_radius(vb)
		var k := found.size()
		found.append(vb)
		keys.append(d)
		while k > 0 and keys[k - 1] > d:
			found[k] = found[k - 1]
			keys[k] = keys[k - 1]
			k -= 1
		found[k] = vb
		keys[k] = d
	for k in mini(found.size(), EXPLOSION_BODIES):
		var vb := found[k]
		if team >= 0 and Combat.team_of(vb) == team:
			continue
		var normal := (vb.com_world() - pos).normalized()
		if normal.length_squared() < 0.5:
			normal = Vector3.UP
		cb.apply_hit(vb, pos, normal, Damage.Type.EXPLOSIVE, amount, radius, source, team, pos)
		_push(vb, pos, amount, radius)
	cb.turret_hit = false


## Point on `body` nearest to an explosion at `pos` (a ray towards its centre), else `pos`.
func _hull_point(space: PhysicsDirectSpaceState3D, pos: Vector3, body: VoxelBody) -> Vector3:
	var to := body.com_world()
	if pos.distance_squared_to(to) < 1.0:
		return pos
	_rq.from = pos
	_rq.to = to
	_rq.collision_mask = 1
	_rq.exclude = []
	var h := space.intersect_ray(_rq)
	if not h.is_empty() and h["collider"] == body:
		return (h["position"] as Vector3) - (h["normal"] as Vector3) * 0.3 * body.voxel_size
	return pos


## Blast impulse on a body: away from the centre, falling off with the gap to its hull.
func _push(body: VoxelBody, pos: Vector3, amount: float, radius: float) -> void:
	if body.freeze or not body.is_inside_tree():
		return
	var com := body.com_world()
	var size := _bound_radius(body)
	var gap := maxf(pos.distance_to(com) - size, 0.0)
	var f := clampf(1.0 - gap / (radius + 1.0), 0.1, 1.0)
	var dir := (com - pos).normalized()
	if dir.length_squared() < 0.5:
		dir = Vector3.UP
	var at := com + (pos - com).limit_length(size * 0.5)
	body.apply_impulse(dir * amount * EXPLOSION_IMPULSE * f, at - body.global_position)


# --- rendering ---------------------------------------------------------------------------------

func _ensure_view() -> void:
	if _view != null and is_instance_valid(_view):
		return
	var cb := Combat.current
	if cb == null or not cb.is_inside_tree():
		return
	_ensure_meshes()
	_view = MissileView.new()
	_view.pool = self
	_view.name = "MissileView"
	cb.add_child(_view)


## Writes the interpolated transforms of every live missile into the MultiMeshes (called from the view).
func render() -> void:
	if _view == null or not is_instance_valid(_view):
		return
	var frac := Engine.get_physics_interpolation_fraction()
	var idx := [0, 0, 0]
	for i in _n:
		if _alive[i] == 0:
			continue
		var k := _kind[i] as int
		var mm := _view.multimeshes[k]
		var n: int = idx[k]
		if n >= mm.instance_count:
			continue
		var p := (_prev[i] as Vector3).lerp(_pos[i] as Vector3, frac)
		var v := _vel[i]
		var b := Basis.IDENTITY
		if v.length_squared() > 1e-6:
			var up := Vector3.UP if absf(v.normalized().y) < 0.99 else Vector3.RIGHT
			b = Basis.looking_at(v, up)
		mm.set_instance_transform(n, Transform3D(b, p))
		idx[k] = n + 1
	for k in 3:
		_view.multimeshes[k].visible_instance_count = idx[k]


## Registers the procedural missile meshes with MeshSlots (a GLB `proj_missile_s.glb` etc. replaces them).
static func _ensure_meshes() -> void:
	if _meshes_ready:
		return
	_meshes_ready = true
	# Not lambdas: MeshSlots keeps the builders in a static Dictionary, and a lambda holds a reference to this
	# script that is still alive when the engine frees the script at exit (heap corruption, rc 134). A bound
	# static method is what the other registrations use.
	MeshSlots.register("proj_missile_s", _build_mesh.bind(2.4, 0.22))
	MeshSlots.register("proj_missile_m", _build_mesh.bind(3.4, 0.3))
	MeshSlots.register("proj_torpedo", _build_mesh.bind(7.0, 0.7))


## Missile mesh, nose at -Z, origin in the middle. Surfaces `metal`, `accent` (warhead band), `glow` (exhaust).
static func _build_mesh(length: float, radius: float) -> Mesh:
	var sides := 8
	var z_nose := -length * 0.5
	var z_tail := length * 0.5
	var z_cone := z_nose + length * 0.22
	var z_band0 := z_cone + length * 0.04
	var z_band1 := z_band0 + length * 0.10
	var metal := SurfaceTool.new()
	var accent := SurfaceTool.new()
	var glow := SurfaceTool.new()
	metal.begin(Mesh.PRIMITIVE_TRIANGLES)
	accent.begin(Mesh.PRIMITIVE_TRIANGLES)
	glow.begin(Mesh.PRIMITIVE_TRIANGLES)
	for s in sides:
		var a0 := TAU * float(s) / float(sides)
		var a1 := TAU * float(s + 1) / float(sides)
		var c0 := Vector2(cos(a0), sin(a0)) * radius
		var c1 := Vector2(cos(a1), sin(a1)) * radius
		var n0 := Vector3(c0.x, c0.y, 0.0)
		var n1 := Vector3(c1.x, c1.y, 0.0)
		# nose cone
		_tri(metal, Vector3(0, 0, z_nose), Vector3(c0.x, c0.y, z_cone), Vector3(c1.x, c1.y, z_cone), Vector3(0, 0, -1) + (n0 + n1) * 0.5 / radius)
		# body, with the accent band as its own surface
		_quad(metal, c0, c1, z_cone, z_band0, n0, n1)
		_quad(accent, c0, c1, z_band0, z_band1, n0, n1)
		_quad(metal, c0, c1, z_band1, z_tail, n0, n1)
		# exhaust disc
		_tri(glow, Vector3(0, 0, z_tail + 0.02), Vector3(c0.x * 0.8, c0.y * 0.8, z_tail), Vector3(c1.x * 0.8, c1.y * 0.8, z_tail), Vector3(0, 0, 1))
	# four fins
	for f in 4:
		var ang := TAU * float(f) / 4.0 + PI / 4.0
		var out := Vector3(cos(ang), sin(ang), 0.0)
		var side := Vector3(-sin(ang), cos(ang), 0.0) * 0.02
		var root0 := out * radius + Vector3(0, 0, z_tail - length * 0.22)
		var root1 := out * radius + Vector3(0, 0, z_tail)
		var tip := out * radius * 2.6 + Vector3(0, 0, z_tail)
		_tri(metal, root0 + side, root1 + side, tip + side, side)
		_tri(metal, root0 - side, root1 - side, tip - side, -side)
	var mesh := ArrayMesh.new()
	var mat_metal := StandardMaterial3D.new()
	mat_metal.albedo_color = Color(0.62, 0.64, 0.68)
	mat_metal.metallic = 0.5
	mat_metal.roughness = 0.5
	var mat_accent := StandardMaterial3D.new()
	mat_accent.albedo_color = Roles.WARNING
	mat_accent.roughness = 0.6
	var mat_glow := StandardMaterial3D.new()
	mat_glow.albedo_color = Color(1.0, 0.7, 0.3)
	mat_glow.emission_enabled = true
	mat_glow.emission = Color(1.0, 0.6, 0.2)
	mat_glow.emission_energy_multiplier = 2.0
	mat_glow.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	var sets: Array = [["metal", metal, mat_metal], ["accent", accent, mat_accent], ["glow", glow, mat_glow]]
	for e: Array in sets:
		var st := e[1] as SurfaceTool
		st.generate_normals()
		var arrays := st.commit_to_arrays()
		if (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array).is_empty():
			continue
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		var si := mesh.get_surface_count() - 1
		mesh.surface_set_name(si, e[0] as String)
		mesh.surface_set_material(si, e[2] as Material)
	return mesh


static func _quad(st: SurfaceTool, c0: Vector2, c1: Vector2, za: float, zb: float, n0: Vector3, n1: Vector3) -> void:
	var a := Vector3(c0.x, c0.y, za)
	var b := Vector3(c1.x, c1.y, za)
	var c := Vector3(c1.x, c1.y, zb)
	var d := Vector3(c0.x, c0.y, zb)
	var hint := (n0 + n1) * 0.5
	_tri(st, a, b, c, hint)
	_tri(st, a, c, d, hint)


## One triangle, wound so the front faces `hint` (Godot front faces are clockwise).
static func _tri(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, hint: Vector3) -> void:
	var n := (c - a).cross(b - a)
	if n.dot(hint) < 0.0:
		st.add_vertex(a)
		st.add_vertex(c)
		st.add_vertex(b)
	else:
		st.add_vertex(a)
		st.add_vertex(b)
		st.add_vertex(c)


## Child of `Combat`: three MultiMeshes (missile S, missile M, torpedo) and the trail particles.
class MissileView extends Node3D:
	var pool: MissilePool
	var multimeshes: Array[MultiMesh] = []
	var trail: GPUParticles3D

	func _ready() -> void:
		# `render` writes interpolated places every frame: the engine must not interpolate them once more.
		physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
		top_level = true
		global_transform = Transform3D.IDENTITY
		var keys: Array[String] = ["proj_missile_s", "proj_missile_m", "proj_torpedo"]
		for k in keys:
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.mesh = MeshSlots.get_mesh(k, FactionKits.PLAYER)
			mm.instance_count = clampi(Tuning.g().missile_max, 64, MAX_SLOTS)
			mm.visible_instance_count = 0
			var mi := MultiMeshInstance3D.new()
			mi.multimesh = mm
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			mi.custom_aabb = AABB(Vector3(-20000, -20000, -20000), Vector3(40000, 40000, 40000))
			# `render` interpolates itself; the engine on top flashed a new missile across the screen.
			mi.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
			add_child(mi)
			multimeshes.append(mm)
		trail = GPUParticles3D.new()
		trail.top_level = true
		trail.amount = 3072
		trail.lifetime = 0.7
		trail.local_coords = false
		trail.emitting = false
		trail.one_shot = false
		trail.visible = false   # hidden until the first emit_particle: a never-emitted particle node may draw garbage streaks
		trail.visibility_aabb = AABB(Vector3(-20000, -20000, -20000), Vector3(40000, 40000, 40000))
		trail.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var pm := ParticleProcessMaterial.new()
		pm.gravity = Vector3.ZERO
		pm.initial_velocity_min = 0.0
		pm.initial_velocity_max = 0.0
		pm.damping_min = 1.0
		pm.damping_max = 1.0
		var grad := Gradient.new()
		grad.set_color(0, Color(1.0, 0.8, 0.45, 0.9))
		grad.set_color(1, Color(0.45, 0.45, 0.5, 0.0))
		var ramp := GradientTexture1D.new()
		ramp.gradient = grad
		pm.color_ramp = ramp
		var curve := Curve.new()
		curve.add_point(Vector2(0.0, 0.6))
		curve.add_point(Vector2(1.0, 1.6))
		var ct := CurveTexture.new()
		ct.curve = curve
		pm.scale_curve = ct
		trail.process_material = pm
		var quad := QuadMesh.new()
		quad.size = Vector2(0.9, 0.9)
		var mat := StandardMaterial3D.new()
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		mat.vertex_color_use_as_albedo = true
		mat.albedo_color = Color(1, 1, 1, 0.8)
		mat.disable_receive_shadows = true
		quad.material = mat
		trail.draw_pass_1 = quad
		add_child(trail)

	func _process(_delta: float) -> void:
		if pool != null:
			pool.render()
