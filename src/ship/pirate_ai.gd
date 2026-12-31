class_name PirateAI
extends Node
## Flies a Ship with the same commands the player uses (target orientation, thrust vector, fire).
## Target: `target` (the station, any VoxelBody) by default; `player` when it provoked this pirate
## (hit it) or is close while the pirate is in combat range. Against a body that is not a Ship it
## aims at the nearest turret block first, then at the anchor.

enum State { IDLE, ATTACK, BREAK, FLEE, DEAD }

## The raider ripped `count` blocks out of the station it is attacking (World 1 theft).
signal stole(count: int)

var ship: Ship
## What the pirate attacks by default (a station, or a ship).
var target: VoxelBody
## The player ship: becomes the target when provoked or close.
var player: Ship
var home := Vector3.ZERO
var state: int = State.IDLE
var provoked := false
## Pirate level of the system (World 1): raises the damage dealt (`pirate_level_dmg` per level).
var level := 0
## True: leaves IDLE for ATTACK at once (a raider knows where the station is).
var aggressive := false
## False for faction ships of a siege (docs/plan-faction-sim.md decision 6): they shoot and are shot at, but never
## creep up to the hull and take blocks (a faction takes a storage tribute instead).
var can_steal := true
## The body currently attacked (target or player); read by tests and the HUD.
var current: VoxelBody
## Seconds spent attacking: the clock of `Subsystems.npc_pick`.
var _pick_t := 0.0
## Arrival grace (docs/plan-day-balance.md): seconds left in which this pirate ignores the player unless provoked.
var player_grace_s := 0.0
## `ship.turret_mode` found when the grace started (held at DEFEND meanwhile); -1 = not holding.
var _grace_turret_mode := -1

const IDLE_RADIUS := 80.0
const BREAK_TIME := 2.5
## A raider that is told to move (thrust of at least `STUCK_THRUST`) and stays within `STUCK_MOVE` metres for `STUCK_TIME`
## seconds hangs on something its nose ray cannot see (a rock beside its line, the hull catches the edge). It backs off for
## `UNSTICK_TIME` seconds, away from what it touches; after `UNSTICK_MAX` escapes it gives up and flees (the director then
## retires it at `pirate_escape_dist`). decisions.md 2026-12-13 "B1 dg2".
const STUCK_THRUST := 0.3
const STUCK_MOVE := 3.0
const STUCK_TIME := 4.0
const UNSTICK_TIME := 3.0
const UNSTICK_MAX := 3
const CRUMB_EVERY := 0.5
const CRUMBS := 8

var _inited := false
var _rng := Rand.make()
var _break_t := 0.0
var _strafe_dir := 1.0
var _strafe_t := 0.0
var _err := Vector3.ZERO
var _err_goal := Vector3.ZERO
var _err_t := 0.0
var _break_side := 1.0
var _on_player := false
var _aim_cell := -1
var _aim_cell_t := 0.0
const TURRET_REFRESH := 1.0
const ARMED_REFRESH := 0.5
const LAUNCH_ANGLE_DEG := 25.0
var _armed := true
var _armed_t := 0.0
var _g1_speed := 0.0


func _physics_process(delta: float) -> void:
	var pt := PerfProbe.begin()
	_physics_step(delta)
	PerfProbe.add(PerfProbe.Slot.AI, pt)


func _physics_step(delta: float) -> void:
	if ship == null or not is_instance_valid(ship) or not ship.is_inside_tree():
		return
	var t := Tuning.g()
	if not _inited:
		_inited = true
		ship.dmg_scale = t.pirate_dmg_scale * (1.0 + t.pirate_level_dmg * float(level))
		_strafe_t = _rng.randf_range(2.0, 4.0)
	if not ship.alive:
		state = State.DEAD
		ship.cmd_fire = false
		ship.cmd_fire_secondary = false
		ship.cmd_thrust = Vector3.ZERO
		ship.cmd_boost = false
		return
	var cands := _candidates()
	var hitter: Ship = ship.last_hit_by as Ship if is_instance_valid(ship.last_hit_by) else null
	provoked = provoked or (hitter != null and cands.has(hitter))
	if player_grace_s > 0.0 or _grace_turret_mode != -1:
		_grace_step(delta)
	current = _pick_target(cands)
	var have_target := current != null
	var b := ship.global_transform.basis.orthonormalized()
	var pos := ship.global_position
	var tpos := Vector3.ZERO
	var dist := INF
	if have_target:
		tpos = _aim_pos(current, delta)
		dist = pos.distance_to(tpos)

	# State transitions.
	# No G1 gun and no turret left (lasers, cannons, M/L weapons): nothing to fight with.
	_armed_t -= delta
	if _armed_t <= 0.0:
		_armed_t = ARMED_REFRESH
		_armed = Loadouts.has_guns(ship) or Loadouts.has_turrets(ship)
		_g1_speed = Loadouts.g1_speed(ship)
	if not _armed and state != State.FLEE:
		state = State.FLEE
	if state == State.BREAK:
		_break_t -= delta
		if _break_t <= 0.0:
			state = State.ATTACK
	elif state != State.FLEE:
		if not have_target:
			state = State.IDLE
		elif state == State.IDLE and (dist < t.pirate_detect or provoked or aggressive):
			state = State.ATTACK
		elif state == State.ATTACK and dist < t.pirate_break_dist and not _closing:
			state = State.BREAK
			_break_t = BREAK_TIME
			_break_side = -1.0 if _rng.randf() < 0.5 else 1.0

	var dir := -b.z
	var thrust := Vector3.ZERO
	var boost := false
	var fire := false
	var fire_secondary := false
	var aim_pt := pos + dir * 500.0
	match state:
		State.IDLE:
			dir = _idle_dir(pos, b)
			thrust = Vector3(0, 0, 0.3)
			aim_pt = pos + dir * 500.0
		State.ATTACK:
			_update_error(delta)
			_strafe_t -= delta
			if _strafe_t <= 0.0:
				_strafe_t = _rng.randf_range(2.0, 4.0)
				_strafe_dir = -_strafe_dir
			var to_t := tpos - pos
			_pick_t += delta
			var prey := current as Ship if _on_player else null
			Subsystems.npc_pick(ship, prey, _pick_t)
			var mark := Subsystems.world_point(prey, ship.target_sub) if prey != null and ship.target_sub >= 0 else tpos
			aim_pt = _lead_point(mark) + _err * dist * tan(deg_to_rad(t.pirate_aim_error_deg))
			var to_aim := aim_pt - pos
			if to_aim.length_squared() > 1e-6:
				dir = to_aim.normalized()
			if _closing:
				# Nobody shoots back: creep up to the hull and take what is loose (see `_steal_step`). The approach
				# speed follows the distance, so the raider stops by itself instead of ramming the station.
				var v_fwd := ship.linear_velocity.dot(-b.z)
				var v_goal := clampf((_hull_dist - t.steal_range * 0.6) * 0.5, 0.0, t.pirate_close_speed)
				thrust.z = clampf((v_goal - v_fwd) * 0.3, -1.0, 0.6)
				if _ahead_dist < t.steal_range * 0.5:
					thrust.z = -1.0
			elif dist > t.pirate_range_max:
				thrust.z = t.pirate_throttle
				var via := WorkWay.past(ship, tpos)
				if via != tpos:
					dir = (via - pos).normalized()
			elif dist < t.pirate_range_min:
				thrust.z = -0.5
			else:
				thrust.z = 0.0
			thrust.x = _strafe_dir * 0.7 * (0.0 if _closing else 1.0)
			if ship.mode != Ship.Mode.COMBAT:
				ship.toggle_mode()
			var ang := (-b.z).angle_to(to_aim) if to_aim.length_squared() > 1e-6 else PI
			fire = ship.mode == Ship.Mode.COMBAT and ang < deg_to_rad(t.pirate_fire_angle_deg) and to_t.length() <= t.combat_range
			# G2: launchers fire when the lock is complete and the nose is roughly on the target.
			if ship.weapons != null and ship.mode == Ship.Mode.COMBAT:
				ship.soft_target = current
				fire_secondary = ang < deg_to_rad(LAUNCH_ANGLE_DEG) and ship.weapons.lock_ready(current)
		State.BREAK:
			var away := pos - tpos
			away = away.normalized() if away.length_squared() > 1e-6 else dir
			var side := away.cross(Vector3.UP)
			side = side.normalized() if side.length_squared() > 1e-6 else b.x
			dir = (away + side * 0.35 * _break_side).normalized()
			thrust = Vector3(0, 0, 1.0)
			boost = true
			aim_pt = pos + dir * 500.0
		State.FLEE:
			if have_target:
				var away2 := pos - tpos
				dir = away2.normalized() if away2.length_squared() > 1e-6 else dir
			# A disarmed raider limps away: boosting would make it uncatchable.
			thrust = Vector3(0, 0, t.pirate_flee_throttle)
			boost = false
			aim_pt = pos + dir * 500.0
	var planned := thrust   # what the state wants, before the obstacle ray holds it back
	dir = _avoid(pos, dir, b, thrust)
	if _avoid_close:
		thrust.z = minf(thrust.z, 0.2)
		fire = false
		fire_secondary = false
	if _unstick_t > 0.0:
		# Backing off a rock the hull hangs on. The thrust goes along the escape direction on all three axes (forward, strafe,
		# lift) at once, whichever way the nose points, and the nose is held where it is: a wedged hull cannot turn, and the
		# torque of an attitude command against the contact is what keeps it in place.
		_unstick_t -= delta
		if _unstick_t <= 0.0:
			_release_rocks()
		var l := b.inverse() * _unstick_dir
		thrust = Vector3(l.x, l.y, -l.z) / maxf(maxf(absf(l.x), absf(l.y)), absf(l.z))
		dir = -b.z   # hold the attitude: a torque against the contact is what keeps a wedged hull in place
		boost = false
		fire = false
		fire_secondary = false
	else:
		_watch_stuck(delta, planned)
		_drop_crumb(delta)

	ship.cmd_target = _look_basis(dir, b)
	ship.cmd_has_target = true
	ship.cmd_thrust = thrust
	ship.cmd_boost = boost
	ship.cmd_fire = fire
	ship.cmd_fire_secondary = fire_secondary
	ship.aim_point = aim_pt
	_steal_step(delta)


var _avoid_close := false
## Stuck watch (`_watch_stuck`): where the hull was when it last moved, how long it has been told to move without getting
## anywhere, the running escape (direction and seconds left), and how many escapes this raider has needed.
var _stuck_ref := Vector3.ZERO
var _stuck_t := 0.0
var _unstick_t := 0.0
var _unstick_dir := Vector3.ZERO
var _ghosts: Array[PhysicsBody3D] = []
var unstick_count := 0
var _crumbs: Array[Vector3] = []
var _crumb_t := 0.0
var _steal_t := 0.0
## Seconds since the raider was last hit; at `steal_time_s` it starts closing in on the hull.
var _calm_t := 0.0
var _closing := false
## Metres to the nearest stealable cell of the station (INF = none / not measured), refreshed every `HULL_REFRESH`.
var _hull_dist := INF
var _hull_cell := Vector3i.ZERO
var _hull_t := 0.0
var _has_hull := false
## Distance along the nose to the attacked body (INF when the ray hits something else or nothing).
var _ahead_dist := INF
const HULL_REFRESH := 0.3


## World 1 theft: a raider that has not been hit for `steal_time_s` stops keeping its stand-off distance and creeps
## up to the station hull (`_closing`). Within `steal_range` of the nearest stealable block, still unhit for
## `steal_time_s`, it takes one safe outer block (never a protected one, never anything that would split the
## station). Any hit sends it back to its normal range, so working turrets keep thieves off.
func _steal_step(delta: float) -> void:
	var b := current
	if not can_steal or b == null or b is Ship or b.grid == null or state == State.FLEE:
		_reset_steal()
		return
	var t := Tuning.g()
	if ship.hit_flash > 0.0:
		_reset_steal()
		return
	_calm_t += delta
	if _calm_t < t.steal_time_s or state != State.ATTACK:
		_closing = false
		return
	_hull_t -= delta
	if _hull_t <= 0.0:
		var h := Theft.nearest_free(b, ship.global_position)
		_has_hull = not h.is_empty()
		_hull_t = HULL_REFRESH if _has_hull else 3.0
		_hull_dist = h["dist"] as float if _has_hull else INF
		if _has_hull:
			_hull_cell = h["cell"] as Vector3i
	_closing = _has_hull
	if not _closing:
		return
	if _hull_dist > t.steal_range:
		_steal_t = 0.0
		return
	_steal_t += delta
	if _steal_t < t.steal_time_s:
		return
	_steal_t = 0.0
	var pick := Theft.safe_subset(b, Theft.candidates_near(b, _hull_cell, 3, 6))
	if pick.is_empty():
		_hull_t = 0.0
		return
	var one: Array[Vector3i] = [pick[0]]
	b.remove_cells(one)
	Theft.forget(b, one)
	_hull_t = 0.0
	stole.emit(1)


func _reset_steal() -> void:
	_calm_t = 0.0
	_steal_t = 0.0
	_closing = false
	_has_hull = false
	_hull_t = 0.0
	_hull_dist = INF


## Starts (or extends) the arrival grace: pilot and turrets leave the player alone for `seconds` unless he hits this pirate.
## The turrets are held through `ship.turret_mode` = DEFEND (they answer only ships that hit this pirate).
func start_grace(seconds: float) -> void:
	player_grace_s = maxf(player_grace_s, seconds)
	_hold_turrets()


func _player_in_grace() -> bool:
	return player_grace_s > 0.0 and not provoked


func _hold_turrets() -> void:
	if ship != null and is_instance_valid(ship) and _grace_turret_mode == -1:
		_grace_turret_mode = ship.turret_mode
		ship.turret_mode = TurretSystem.Mode.DEFEND


func _grace_step(delta: float) -> void:
	if player_grace_s > 0.0:
		player_grace_s -= delta
		_hold_turrets()
	if player_grace_s <= 0.0 or provoked:
		player_grace_s = 0.0
		if _grace_turret_mode != -1:
			ship.turret_mode = _grace_turret_mode
			_grace_turret_mode = -1


## Ships this pirate may turn on: the seat ships of its world (`Seats.targets_for`); without a Main (inspector stage,
## holder tests) the `player` field as before.
func _candidates() -> Array[Ship]:
	var sd := _seats()
	if sd != null:
		return sd.targets_for(ship)
	var out: Array[Ship] = []
	if RaidDirector.body_alive(player) and Escape.targetable(player):
		out.append(player)
	return out


## The seat list of the world this pirate flies in, found through its system root (never `current_scene`);
## looked up on every call, so a reparent into another system is picked up.
func _seats() -> Seats:
	var sp := ship.get_parent() as SystemSpace if ship != null else null
	if sp == null or sp.main == null or not is_instance_valid(sp.main):
		return null
	return sp.main.seats


## Nearest candidate; the one already attacked stays while it is not clearly farther.
func _nearest(cands: Array[Ship]) -> Ship:
	var pos := ship.global_position
	var best: Ship = null
	var best_d := INF
	for c in cands:
		var d := pos.distance_to(c.global_position)
		if d < best_d:
			best = c
			best_d = d
	var cur: Ship = current as Ship if is_instance_valid(current) else null
	if cur != null and cands.has(cur) and pos.distance_to(cur.global_position) <= best_d * 1.25:
		return cur
	return best


## Whether it is after a player's ship rather than its first target.
func on_player() -> bool:
	return _on_player


## Station by default; a seat ship once provoked, or while close and within combat range.
func _pick_target(cands: Array[Ship]) -> VoxelBody:
	var t := Tuning.g()
	var base: VoxelBody = target if RaidDirector.body_alive(target) else null
	if cands.is_empty() or _player_in_grace():
		_on_player = false
		return base
	var pl := _nearest(cands)
	if base == null:
		_on_player = true
		return pl
	var d := ship.global_position.distance_to(pl.global_position)
	var near := d < minf(t.raid_player_aggro_dist, t.combat_range)
	# Hysteresis: once on the player, stay until it is clearly far again (or never, if provoked).
	if provoked or near or (_on_player and d < t.raid_player_aggro_dist * 1.5):
		_on_player = true
		return pl
	_on_player = false
	return base


## Where to shoot: a ship's core; a station's nearest turret, then its anchor, then its centre.
func _aim_pos(b: VoxelBody, delta: float) -> Vector3:
	var s := b as Ship
	if s != null:
		if s.anchor >= 0 and s.grid != null and s.grid.cells[s.anchor] != 0:
			return s.cell_world(s.anchor)
		return s.com_world()
	_aim_cell_t -= delta
	if _aim_cell_t <= 0.0 or _aim_cell < 0 or b.grid.cells[_aim_cell] == 0:
		_aim_cell_t = TURRET_REFRESH
		_aim_cell = _nearest_turret_cell(b)
	if _aim_cell >= 0:
		return b.cell_world(_aim_cell)
	if b.anchor >= 0 and b.grid.cells[b.anchor] != 0:
		return b.cell_world(b.anchor)
	return b.com_world()


## Where to point the guns: the target's aim point, led by the dominant G1 projectile speed when the ship carries
## cannons (the maths of `ShipWeapons.lead_point`, kept here so the raider aims right on its own), else the aim
## point itself (beams).
func _lead_point(tpos: Vector3) -> Vector3:
	if _g1_speed <= 0.0 or current == null:
		return tpos
	return CombatMath.intercept(ship.global_position, ship.linear_velocity, tpos, current.linear_velocity, _g1_speed)


func _nearest_turret_cell(b: VoxelBody) -> int:
	var best := -1
	var best_d := INF
	var i := b.grid.cells.find(Blocks.TURRET)
	while i >= 0:
		var d := ship.global_position.distance_squared_to(b.cell_world(i))
		if d < best_d:
			best_d = d
			best = i
		i = b.grid.cells.find(Blocks.TURRET, i + 1)
	return best


func _update_error(delta: float) -> void:
	_err_t -= delta
	if _err_t <= 0.0:
		_err_t = _rng.randf_range(0.8, 1.6)
		_err_goal = Vector3(_rng.randf_range(-1, 1), _rng.randf_range(-1, 1), _rng.randf_range(-1, 1))
		if _err_goal.length() > 1.0:
			_err_goal = _err_goal.normalized()
	_err = _err.lerp(_err_goal, 1.0 - exp(-1.5 * delta))


func _idle_dir(pos: Vector3, b: Basis) -> Vector3:
	var r := pos - home
	r.y = 0.0
	var rl := r.length()
	var out := r / rl if rl > 1e-3 else b.x
	var tangent := Vector3.UP.cross(out)
	var radial := clampf((IDLE_RADIUS - rl) / IDLE_RADIUS, -1.0, 1.0)
	var d := tangent + out * radial
	var dy := clampf((home.y - pos.y) / IDLE_RADIUS, -0.5, 0.5)
	d.y += dy
	return d.normalized() if d.length_squared() > 1e-6 else -b.z


## Ray ahead; if something other than the target is in the way, steer along the hit normal.
func _avoid(pos: Vector3, dir: Vector3, b: Basis, _thrust: Vector3) -> Vector3:
	_avoid_close = false
	_ahead_dist = INF
	var look_ahead := clampf(40.0 + ship.speed() * 1.5, 40.0, 220.0)
	var fwd := -b.z
	var q := PhysicsRayQueryParameters3D.create(pos, pos + fwd * look_ahead, 1, [ship.get_rid()])
	var hit := ship.get_world_3d().direct_space_state.intersect_ray(q)
	if hit.is_empty():
		return dir
	var col: Object = hit["collider"]
	if col == current:
		_ahead_dist = pos.distance_to(hit["position"] as Vector3)
		return dir
	var p: Vector3 = hit["position"]
	var n: Vector3 = hit["normal"]
	var closeness := 1.0 - clampf(pos.distance_to(p) / look_ahead, 0.0, 1.0)
	_avoid_close = closeness > 0.7
	var d := dir + n * (1.0 + 2.0 * closeness)
	return d.normalized() if d.length_squared() > 1e-6 else n


## Counts the seconds the raider has wanted to move (`planned` thrust of its state, also when `_avoid_close` holds the real
## thrust back: a hull wedged against a rock face sits in exactly that state) without leaving a `STUCK_MOVE` ball; at
## `STUCK_TIME` it starts an escape.
func _watch_stuck(delta: float, planned: Vector3) -> void:
	var wants_move := (state == State.ATTACK or state == State.FLEE) and ship.n_thrusters > 0 and planned.length() >= STUCK_THRUST
	var pos := ship.global_position
	if not wants_move or pos.distance_to(_stuck_ref) > STUCK_MOVE:
		_stuck_ref = pos
		_stuck_t = 0.0
		return
	_stuck_t += delta
	if _stuck_t < STUCK_TIME:
		return
	_stuck_t = 0.0
	_stuck_ref = pos
	unstick_count += 1
	if unstick_count > UNSTICK_MAX:
		state = State.FLEE   # the escapes go on in FLEE: a hull that hangs must come free to leave
	_unstick_dir = _escape_dir(pos)
	_unstick_t = UNSTICK_TIME
	_ghost_rocks()


## A hull interlocked with a rock (its concave frame around a spike of the trimesh) is blocked in every direction, also
## straight back: measured with `body_test_motion`, all 26 directions give 0 m travel, and full reverse thrust moves it
## 0.1 m/s. So for the length of the escape the raider does not collide with the rock bodies within one hull length; it
## flies clear along the escape direction and collides again afterwards (`_release_rocks`).
func _ghost_rocks() -> void:
	var sh := SphereShape3D.new()
	sh.radius = ship.length_m()
	var q := PhysicsShapeQueryParameters3D.new()
	q.shape = sh
	q.transform = Transform3D(Basis.IDENTITY, ship.global_position)
	q.collision_mask = 1
	q.exclude = [ship.get_rid()]
	for hit: Dictionary in ship.get_world_3d().direct_space_state.intersect_shape(q, 16):
		var rock := hit["collider"] as VoxelBody
		if rock == null or not rock.use_trimesh or rock == ship or _ghosts.has(rock):
			continue
		ship.add_collision_exception_with(rock)
		rock.add_collision_exception_with(ship)
		_ghosts.append(rock)


func _release_rocks() -> void:
	for rock in _ghosts:
		if is_instance_valid(rock) and is_instance_valid(ship):
			ship.remove_collision_exception_with(rock)
			rock.remove_collision_exception_with(ship)
	_ghosts.clear()


func _exit_tree() -> void:
	_release_rocks()


## Where to back out to: the oldest recent position the raider flew through freely (it came in that way, so the hull fits
## out that way), else straight back and a little up. Away from the nearest contact is not an answer: a hull wedged between
## two lobes of a rock has contacts on both sides.
func _escape_dir(pos: Vector3) -> Vector3:
	var b := ship.global_transform.basis
	# The candidates in turn, one per escape: the way it came in, straight back, up, back and up, down, left, right.
	var way: Array[Vector3] = [Vector3.ZERO, b.z, b.y, (b.z + b.y).normalized(), -b.y, -b.x, b.x]
	for c in _crumbs:
		var d := c - pos
		if d.length() > 10.0:
			way[0] = d.normalized()
			break
	var k := (unstick_count - 1) % way.size()
	if way[k] == Vector3.ZERO:
		k = 1
	return way[k]


## Remembers the last positions flown at speed (one every `CRUMB_EVERY` seconds, `CRUMBS` of them, oldest first).
func _drop_crumb(delta: float) -> void:
	_crumb_t -= delta
	if _crumb_t > 0.0 or ship.speed() < 5.0:
		return
	_crumb_t = CRUMB_EVERY
	_crumbs.append(ship.global_position)
	if _crumbs.size() > CRUMBS:
		_crumbs.pop_front()


func _look_basis(dir: Vector3, b: Basis) -> Basis:
	var d := dir.normalized() if dir.length_squared() > 1e-8 else -b.z
	var up := b.y
	if absf(d.dot(up)) > 0.98:
		up = b.z
	if absf(d.dot(up)) > 0.98:
		up = b.x
	return Basis.looking_at(d, up).orthonormalized()
