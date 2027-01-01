class_name Steer
extends RefCounted
## The flight primitives of NpcPilot as pure static functions over a ship (docs/plan-mp-stage1.md, 1.5): they write
## the ship's `cmd_target`, `cmd_has_target`, `cmd_thrust`, `cmd_brake`, `cmd_boost` exactly as a player's controller
## would, and nothing else. No seat, no Autopilots and no node is needed, so NPC pilots, seat autopilots and the
## economy's shipment freighters share one set of numbers. The math is the one NpcPilot had before the extraction
## (tests/test_steer_parity.gd holds the recorded table). `st` carries the one bit that outlives a call.


const WEDGED_CALLS := 180
const FREE_CALLS := 120
const FREE_SIDES: Array[Vector2] = [Vector2(0, 1), Vector2(1, 0), Vector2(0, -1), Vector2(-1, 0)]
## A stall without thrust: the ship cannot turn (contact), so it is never aligned and never thrusts. Progress is leaving
## a spot by MOVE_M within IDLE_CALLS; nearer than NEAR_M to the point, standing still is arriving.
const MOVE_M := 4.0
const IDLE_CALLS := 600
const NEAR_M := 15.0
## After HOPELESS_TRIES ways out without getting HOPELESS_M away, the order is given up (`SteerState.lost`).
const HOPELESS_M := 40.0
const HOPELESS_TRIES := 6
## After a sharp turn the ship still slides the old way, where the obstacle ray along its nose does not look: from DRIFT_V
## (m/s across the nose) on, the hull is swept along its velocity for DRIFT_S seconds.
const DRIFT_V := 5.0
const DRIFT_S := 4.0
const DRIFT_MARGIN := 2.0


## Deceleration the ship can really produce (m/s^2): brake force of its thrusters over its mass. A freighter
## manages a fraction of a fighter's, so the approach speed has to follow it.
static func decel(ship: Ship) -> float:
	return maxf(ship.thrust_max() * Tuning.g().brake_frac / maxf(ship.mass, 0.01), 0.05)


## Brakes to a standstill without turning: thrust zero, brake on.
static func hold(ship: Ship) -> void:
	ship.cmd_thrust = Vector3.ZERO
	ship.cmd_brake = true
	ship.cmd_boost = false


## Turns the ship to look at `point`.
static func face(ship: Ship, point: Vector3) -> void:
	var b := ship.global_transform.basis.orthonormalized()
	var d := point - ship.global_position
	ship.cmd_target = look_basis(d, b)
	ship.cmd_has_target = true


## Steers at `target`: thrusts only roughly aligned, brakes when too fast. With `stop` the approach speed is
## the one the ship can still shed before the point (a stopping distance with a 40 % reserve for turning and
## thruster lag), so it comes to rest at the point; without it the point is only passed (gate, orbit, flight).
## `ignore`: bodies the obstacle ray may hit without bending the heading (the goal itself).
static func fly(ship: Ship, st: SteerState, target: Vector3, speed_limit: float, stop := true, ignore: Array = []) -> void:
	var b := ship.global_transform.basis.orthonormalized()
	var pos := ship.global_position
	var to := target - pos
	var dist := to.length()
	var dir := to / dist if dist > 1e-3 else -b.z
	dir = avoid(ship, st, pos, dir, b, ignore)
	ship.cmd_target = look_basis(dir, b)
	ship.cmd_has_target = true
	var want := speed_limit
	if stop:
		want = minf(speed_limit, sqrt(2.0 * decel(ship) * 0.6 * dist) + 1.0)
	var sp := ship.speed()
	var aligned := (-b.z).dot(dir) > (0.3 if st.close else 0.6)
	var thrust := 0.0
	if aligned and sp < want:
		thrust = clampf((want - sp) * 0.25, 0.0, 1.0)
	if st.close:
		thrust = minf(thrust, 0.2)
	ship.cmd_thrust = Vector3(0.0, 0.0, thrust)
	ship.cmd_brake = sp > want * 1.3
	ship.cmd_boost = false
	# A ship on its brakes stays on them: they are stronger than the side thrusters and take the slide out as well.
	if not ship.cmd_brake:
		var push := _drift(ship, pos, b, ignore)
		if push != Vector3.ZERO:
			ship.cmd_thrust = push
	if st.unwedge:
		_unwedge(ship, st, dist)


## Thrust (ship axes, as `cmd_thrust`) away from what the ship slides into, zero when the way is clear. Other ships do not
## count (they move), nor do the bodies in `ignore`.
static func _drift(ship: Ship, pos: Vector3, b: Basis, ignore: Array) -> Vector3:
	var v := ship.linear_velocity
	var ahead := -b.z
	if ship.grid == null or not ship.is_inside_tree() or (v - ahead * v.dot(ahead)).length() < DRIFT_V:
		return Vector3.ZERO
	var ball := SphereShape3D.new()
	ball.radius = float(maxi(ship.grid.sx, maxi(ship.grid.sy, ship.grid.sz))) * ship.voxel_size * 0.5 + DRIFT_MARGIN
	var q := PhysicsShapeQueryParameters3D.new()
	q.shape = ball
	q.transform = Transform3D(Basis.IDENTITY, pos)
	q.motion = v * DRIFT_S
	q.collision_mask = 1
	var out: Array[RID] = [ship.get_rid()]
	for o: Variant in ignore:
		if is_instance_valid(o) and o is CollisionObject3D:
			out.append((o as CollisionObject3D).get_rid())
	q.exclude = out
	var space := ship.get_world_3d().direct_space_state
	var way := space.cast_motion(q)
	if way.size() < 2 or way[1] >= 1.0:
		return Vector3.ZERO
	q.transform.origin = pos + q.motion * way[1]
	q.motion = Vector3.ZERO
	var hit := space.get_rest_info(q)
	if hit.is_empty() or instance_from_id(hit["collider_id"] as int) is Ship:
		return Vector3.ZERO
	# Sideways off the line of flight, away from the contact; dead centre there is no side, then up.
	var dir := v.normalized()
	var off := q.transform.origin - (hit["point"] as Vector3)
	off -= dir * off.dot(dir)
	if off.length() < 0.5:
		off = b.y - dir * b.y.dot(dir)
	if off.length() < 0.1:
		off = b.x
	off = b.inverse() * off.normalized()
	return Vector3(off.x, off.y, -off.z)


## The obstacle ray starts at the ship's origin, so a wing can hang on something the ray passes by, at full thrust, for
## good; or so firmly that the ship cannot even turn towards its goal. After WEDGED_CALLS of thrust without speed, or
## IDLE_CALLS on one spot far from the goal: back off (later: push ahead) and to one side for a while, then on as before.
static func _unwedge(ship: Ship, st: SteerState, dist: float) -> void:
	if st.freeing == 0:
		var pos := ship.global_position
		st.still = st.still + 1 if ship.cmd_thrust.z > 0.05 and ship.speed() < 0.3 else 0
		if dist <= NEAR_M or pos.distance_to(st.anchor) > MOVE_M:
			st.anchor = pos
			st.idle = 0
		else:
			st.idle += 1
		if st.still < WEDGED_CALLS and st.idle < IDLE_CALLS:
			return
		if pos.distance_to(st.spot) > HOPELESS_M:
			st.spot = pos
			st.tries = 0
		st.tries += 1
		st.lost = st.tries > HOPELESS_TRIES
		st.still = 0
		st.idle = 0
		st.freeing = FREE_CALLS + FREE_CALLS * mini(st.wedges, 3) / 2
		st.wedges += 1
	st.freeing -= 1
	var n := st.wedges - 1
	var side := FREE_SIDES[n % FREE_SIDES.size()]
	# Four times backwards, one to each side; what holds the ship from behind needs the other direction.
	ship.cmd_thrust = Vector3(side.x, side.y, -1.0 if n % (2 * FREE_SIDES.size()) < FREE_SIDES.size() else 1.0)
	ship.cmd_brake = false


## Ray ahead; what it hits (not one of `ignore`) bends the heading along the hit normal. Sets `st.close`.
static func avoid(ship: Ship, st: SteerState, pos: Vector3, dir: Vector3, b: Basis, ignore: Array = []) -> Vector3:
	st.close = false
	if not ship.is_inside_tree():
		return dir
	var look_ahead := clampf(40.0 + ship.speed() * 1.5, 40.0, 220.0)
	var q := PhysicsRayQueryParameters3D.create(pos, pos + (-b.z) * look_ahead, 1, [ship.get_rid()])
	var hit := ship.get_world_3d().direct_space_state.intersect_ray(q)
	if hit.is_empty():
		return dir
	var col: Object = hit["collider"]
	for o: Variant in ignore:
		if col == o:
			return dir
	var p: Vector3 = hit["position"]
	var n: Vector3 = hit["normal"]
	var closeness := 1.0 - clampf(pos.distance_to(p) / look_ahead, 0.0, 1.0)
	st.close = closeness > 0.7
	# Slide along the obstacle: the sideways part of the normal. Head-on (normal against
	# the heading) there is none, so sidestep along the ship's right axis.
	var side := n - dir * n.dot(dir)
	if side.length() < 0.3:
		side = b.x
	var d := dir + side.normalized() * (0.6 + 2.0 * closeness)
	return d.normalized()


## A basis that looks along `dir` with the ship's own up as far as possible.
static func look_basis(dir: Vector3, b: Basis) -> Basis:
	var d := dir.normalized() if dir.length_squared() > 1e-8 else -b.z
	var up := b.y
	if absf(d.dot(up)) > 0.98:
		up = b.z
	if absf(d.dot(up)) > 0.98:
		up = b.x
	return Basis.looking_at(d, up).orthonormalized()
