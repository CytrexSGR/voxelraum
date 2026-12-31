class_name DronePilot
extends NpcPilot
## The brain of a hangar drone (docs/plan-hangar.md, stage 2(a), track B). It reuses the flight and fight primitives of `NpcPilot`
## (`_fly`, `_avoid`, `_engage_body`) and replaces `think`: stay near the carrier, fight the hostiles that come within
## `drone_engage_m` of it, never chase beyond `drone_leash_m`, fly home and dock when recalled. A combat drone attacks; an interceptor
## covers the carrier on the side of the nearest threat (its PD_S shoots on its own). When the carrier is gone or its bay is lost with no
## other hangar to take the drone (D8), it fights on near where it is and breaks up after `drone_orphan_s`.
## Randomness: one `Rand.make()` stream per drone (MP5). Nothing here reads instance ids, so two runs of one seed fly the same.

const SCAN_S := 0.35
## Spare room beyond the engage range in the target index query (m).
const NEAR_SLACK_M := 120.0
## A target the drone already has is kept until it leaves this multiple of the engage range.
const KEEP_FACTOR := 1.3
## Final approach: inside this distance of the bay mouth the drone matches the carrier's velocity and closes in at this speed relative to it (m/s).
const FINAL_M := 30.0
const FINAL_SPEED := 22.0
## Sideways speed against the carrier (m/s) at which the final approach only brakes; below it the closing speed comes back step by step.
const FINAL_SIDE_MAX := 10.0
## Smallest forward command that `Ship` still steers to; below it the forward axis coasts instead of braking.
const THRUST_LIVE := 0.011
## A recalled drone that gets no closer to its bay mouth (by `PROGRESS_M`) for this long is stuck and breaks up.
const STUCK_S := 25.0
const PROGRESS_M := 10.0

var drone: Drone
var target: Ship = null
var orphan_s := 0.0

var _scan_t := 0.0
var _recall_best := INF
var _recall_t := 0.0
var _turn := 0.0
var _interceptor := false


## Takes over `d`: the pilot flies `d` and draws its randomness from one fresh stream.
func bind(d: Drone) -> void:
	drone = d
	ship = d
	mode = Mode.PATROL
	phase = Phase.PATROL
	var r := Rand.make()
	_rng.seed = r.randi()
	_orbit = r.randf() * TAU
	_scan_t = r.randf() * SCAN_S
	_interceptor = d.grid != null and d.grid.count_of(Blocks.PD_S) > 0 and d.grid.count_of(Blocks.CANNON_S) == 0
	_g1_speed = Loadouts.g1_speed(d)
	_armed_cached = true
	cruise_speed = Tuning.g().max_speed * d.speed_mult * 0.8


func _physics_process(delta: float) -> void:
	if drone == null or not is_instance_valid(drone) or not drone.is_inside_tree():
		return
	think(delta)


func think(delta: float) -> void:
	if drone == null or not is_instance_valid(drone):
		return
	if not drone.alive:
		drone.cmd_thrust = Vector3.ZERO
		drone.cmd_fire = false
		drone.cmd_fire_secondary = false
		return
	if drone.n_thrusters <= 0:
		# No drive left: it can neither fight nor fly home, and a hovering wreck outside would keep its slot occupied for good.
		drone.cmd_fire = false
		drone.destroy()
		return
	_t += delta
	if target != null and not is_instance_valid(target):
		target = null
	var t := Tuning.g()
	var c := drone.carrier
	var home := drone.home
	var adrift := drone.orphaned or not HangarSystem.carrier_alive(c) or home == null or not is_instance_valid(home)
	if adrift:
		orphan_s += delta
		if orphan_s >= t.drone_orphan_s:
			drone.cmd_fire = false
			drone.destroy()   # the drone breaks up
			return
	_scan_t -= delta
	if _scan_t <= 0.0:
		_scan_t = SCAN_S
		_pick_target(adrift)
	if adrift:
		_think_adrift(delta)
		return
	var cpos := c.com_world()
	var pos := drone.global_position
	if drone.recall:
		if _stuck_on_the_way_home(delta, home):
			drone.cmd_fire = false
			drone.destroy()   # blocked or crippled: lost, the slot rebuilds
			return
		_go_home(home)
		return
	_recall_best = INF
	_recall_t = 0.0
	if target != null and pos.distance_to(cpos) > t.drone_leash_m:
		# Past the leash: break off and come back to the carrier.
		target = null
	if _interceptor or target == null:
		drone.cmd_fire = false
		drone.cmd_fire_secondary = false
		drone.soft_target = target if is_instance_valid(target) else null
		_escort(delta, c, cpos)
		return
	_engage_body(delta, target)


# --- target ----------------------------------------------------------------------------

## The hostile to fight: the one the carrier's pilot has in the reticle when it is a player ship, else the nearest hostile ship to the
## carrier (to the drone itself while it is adrift), within `drone_engage_m` of that centre. A target already held stays until it
## leaves 1.3 times the range.
func _pick_target(adrift: bool) -> void:
	var t := Tuning.g()
	var centre := drone.global_position
	var c: VoxelBody = drone.carrier if is_instance_valid(drone.carrier) else null
	if not adrift and c != null:
		centre = c.com_world()
	var reach := t.drone_engage_m
	if target != null:
		if not is_instance_valid(target) or not target.alive or not Escape.targetable(target) \
				or centre.distance_to(target.com_world()) > reach * KEEP_FACTOR:
			target = null
	var cs := c as Ship
	if not adrift and cs != null and cs.soft_target != null and is_instance_valid(cs.soft_target):
		var st := cs.soft_target as Ship
		if st != null and _hostile(st) and centre.distance_to(st.com_world()) <= reach:
			target = st
			return
	if target != null:
		return
	var root := drone.get_parent()
	if root == null:
		return
	var ti := TargetIndex.of(root)
	var best: Ship = null
	var best_d := reach * reach
	for i in ti.near(centre, reach + NEAR_SLACK_M):
		var v: Variant = ti.ships[i]   # the frame's index: a ship in it may be freed by now
		if not is_instance_valid(v):
			continue
		var s := v as Ship
		if not _hostile(s):
			continue
		var d2 := centre.distance_squared_to(s.com_world())
		if d2 < best_d:
			best_d = d2
			best = s
	target = best


func _hostile(s: Ship) -> bool:
	return s != null and s != drone and is_instance_valid(s) and s.alive and s.grid != null and s.is_inside_tree() \
		and Teams.hostile(drone.team, s.team) and Escape.targetable(s) and not s.has_meta(Warlords.TRUCE)


## Own drones go for the part the player chose on the target (D10); without a choice, or on a carrier that is no player ship, for
## its middle.
func _mark(p: VoxelBody) -> Vector3:
	return Subsystems.aim_point(drone, p)


# --- movement --------------------------------------------------------------------------

## No target: circle the carrier, an interceptor on the side of the nearest threat.
func _escort(delta: float, c: VoxelBody, cpos: Vector3) -> void:
	var radius := _carrier_radius(c) + (45.0 if _interceptor else 90.0)
	var point := Vector3.ZERO
	var threat_pos := _nearest_threat()
	if _interceptor and threat_pos != Vector3.INF:
		var d := threat_pos - cpos
		var dist := d.length()
		point = cpos + d.normalized() * minf(radius + 60.0, dist * 0.5) if dist > 1e-3 else cpos + Vector3.UP * radius
	else:
		_turn += delta * 0.12
		point = cpos + Vector3(cos(_orbit + _turn), 0.25, sin(_orbit + _turn)) * radius
	_fly(point, cruise_speed, false)


## Where the drone's target is; INF while it has none.
func _nearest_threat() -> Vector3:
	if target != null and is_instance_valid(target):
		return target.com_world()
	return Vector3.INF


## Fly home: above the bay mouth first, then in. All speeds of the way home are relative to the carrier: the way to the ring is flown at
## cruise speed plus the carrier's own speed along the way (a ship that flies on is caught, one that flies at the drone is not rammed), and
## the last `FINAL_M` are a velocity match, see `_final_approach`.
func _go_home(home: HangarSystem) -> void:
	drone.cmd_fire = false
	drone.cmd_fire_secondary = false
	var mouth := home.mouth_world(drone.bay_idx)
	var out := home.mouth_dir(drone.bay_idx)
	var pos := drone.global_position
	var cv := _carrier_velocity()
	if pos.distance_to(mouth) > FINAL_M:
		var wp := mouth + out * 18.0
		var to := wp - pos
		var dir := to.normalized() if to.length() > 1e-3 else Vector3.UP
		var vmax := Tuning.g().max_speed * drone.speed_mult
		_fly(wp, clampf(cruise_speed + cv.dot(dir), FINAL_SPEED, vmax), false)
		return
	_final_approach(mouth, cv)


func _carrier_velocity() -> Vector3:
	var c := drone.carrier
	return c.linear_velocity if c != null and is_instance_valid(c) else Vector3.ZERO


## The last stretch: the drone flies at the velocity of the carrier plus `FINAL_SPEED` towards the bay mouth (less as the mouth comes
## close, so it stops there on a carrier at rest). The drone's three thrust axes are set so that this velocity is reached, which also
## brakes away the sideways speed against the carrier. While that speed is high the drone does not close in at all: pulled towards the
## mouth at the same time it went into an orbit just outside `HangarSystem.DOCK_M`. At rest (`cv` zero) this is the old approach, on a ship that flies it is the same relative to the ship.
func _final_approach(mouth: Vector3, cv: Vector3) -> void:
	var t := Tuning.g()
	var to := mouth - drone.global_position
	var dist := to.length()
	var dir := to / dist if dist > 1e-3 else Vector3.UP
	var want := minf(FINAL_SPEED, sqrt(2.0 * Steer.decel(drone) * 0.6 * dist) + 1.0)
	var rel := drone.linear_velocity - cv
	want *= clampf(1.0 - (rel - dir * rel.dot(dir)).length() / FINAL_SIDE_MAX, 0.0, 1.0)
	var v_des := cv + dir * want
	var b := drone.global_transform.basis.orthonormalized()
	drone.cmd_target = Steer.look_basis(v_des if v_des.length() > 3.0 else dir, b)
	drone.cmd_has_target = true
	var vl := b.inverse() * v_des
	var vmax := t.max_speed * drone.speed_mult
	var side_v := maxf(vmax * t.strafe_speed_frac, 1.0)
	var cz := -vl.z / vmax
	if cz < 0.0:
		cz /= maxf(t.reverse_frac, 0.1)
	if absf(cz) < THRUST_LIVE:
		cz = THRUST_LIVE
	drone.cmd_thrust = Vector3(clampf(vl.x / side_v, -1.0, 1.0), clampf(vl.y / side_v, -1.0, 1.0), clampf(cz, -1.0, 1.0))
	drone.cmd_brake = false
	drone.cmd_boost = false


## True once the drone has not come `PROGRESS_M` closer to the bay mouth for `STUCK_S` seconds.
func _stuck_on_the_way_home(delta: float, home: HangarSystem) -> bool:
	var dm := drone.global_position.distance_to(home.mouth_world(drone.bay_idx))
	if dm < _recall_best - PROGRESS_M:
		_recall_best = dm
		_recall_t = 0.0
		return false
	_recall_t += delta
	return _recall_t >= STUCK_S


## No carrier or no bay (D8): fight what comes near, else hold.
func _think_adrift(delta: float) -> void:
	if target != null and is_instance_valid(target) and target.alive:
		_engage_body(delta, target)
		return
	drone.cmd_fire = false
	drone.cmd_fire_secondary = false
	drone.soft_target = null
	_hold()


func _carrier_radius(c: VoxelBody) -> float:
	if c == null or c.grid == null:
		return 20.0
	return 0.5 * Vector3(c.grid.sx, c.grid.sy, c.grid.sz).length() * c.voxel_size


## The carrier is never an obstacle for its own drones (they fly in and out of the bay), nor is the target.
func _avoid_ignore() -> Array:
	return [drone.carrier, target]
