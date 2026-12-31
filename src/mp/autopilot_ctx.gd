class_name AutopilotCtx
extends RefCounted
## What an executor sees of its seat (docs/plan-mp-stage1.md, 3.4): the world, the seat, the ship it flies and the
## seat's aim profile and fire policy. One per seat, kept by Autopilots; `ship` is refreshed every tick.

## Speed (m/s) an autopilot cruises at; the NPC default.
const CRUISE_MPS := 55.0
## A seat with `boost` uses it on legs longer than this and is back at its cruise speed when the leg is this short.
const BOOST_LEG_M := 1500.0
const DRIFT_MPS := 15.0   # below this the ship may move any way it likes
const DRIFT_COS := 0.8    # above it, the velocity has to point this close to where the ship is heading

var main: Main
var seat: PlayerSession
var ship: Ship
## 1.6: `skilled_human()` for agent and bot seats; 1.5 uses `AimProfile.perfect()`.
var aim: AimProfile
## "hold" | "return" | "free"; 1.6 acts on it, 1.5 stores it.
var fire_policy := "return"
## Obstacle-ray memory of the flight primitives; reset at every intent start.
var steer := SteerState.new()
## Cruise speed of this seat's autopilot and whether it boosts: the human's own autopilot flies like a player.
var cruise_mps := CRUISE_MPS
var boost := false


## `Steer.fly` at cruise speed, round the great works on the way: for the orders that have no route of their own (`FlyToExec.route`).
func fly_past(point: Vector3, limit: float, stop := true, ignore: Array = []) -> void:
	var aim := WorkWay.way(ship, point)
	Steer.fly(ship, steer, aim, limit, stop and aim == point, ignore)


## `Steer.fly` for this seat: `limit` is the cruise speed wanted at most, raised by boost on a long leg. It also
## brakes off momentum that carries the ship past the point (`Steer.fly` thrusts along the nose and brakes by speed
## alone, so after a turn the old velocity takes it into rocks and hulls). Not while the ship is freeing itself
## (`Steer._unwedge` owns the brake then).
func fly(point: Vector3, limit: float, stop := true, ignore: Array = []) -> void:
	var s := ship
	var to := point - s.global_position
	var dist := to.length()
	var a := Steer.decel(s)
	var top := limit
	if boost and not s.is_escape and limit >= cruise_mps and dist > BOOST_LEG_M:
		var vmax := Tuning.g().max_speed * s.speed_mult * Tuning.g().boost_speed_mult
		top = minf(vmax, sqrt(limit * limit + 2.0 * a * 0.6 * (dist - BOOST_LEG_M)))
	Steer.fly(s, steer, point, top, stop, ignore)
	s.cmd_boost = top > limit and s.cmd_thrust.z > 0.0 and s.speed() < top
	if steer.freeing != 0:
		return
	var v := s.linear_velocity
	var want := minf(top, sqrt(2.0 * a * 0.6 * dist) + 1.0) if stop else top
	# A fast ship has to brake as soon as it is over the approach speed, or it shoots past.
	var fast := boost and v.length() > want * 1.05 + 2.0
	if fast or (v.length() > DRIFT_MPS and v.normalized().dot(to.normalized()) < DRIFT_COS):
		s.cmd_brake = true
		s.cmd_boost = false
	elif boost:
		var side := s.global_transform.basis.orthonormalized().inverse() * v
		# A touch of thrust against the sideways speed: the side thrusters then pull it out, not just the flight assist.
		if absf(side.x) > 3.0:
			s.cmd_thrust.x = -signf(side.x) * 0.02
		if absf(side.y) > 3.0:
			s.cmd_thrust.y = -signf(side.y) * 0.02


## The body of a NetId, null when it is gone or the id is 0.
func body(net_id: int) -> VoxelBody:
	var ids := NetIds.of(main)
	return ids.body(net_id) if ids != null and net_id > 0 else null


## The body of `station_id` (see `Main.dock_body`) in this system, null when there is none.
func station_body(station_id: String) -> VoxelBody:
	var body := main.dock_body(station_id) if main.system != null else null
	return body if body != null and is_instance_valid(body) and body.is_inside_tree() else null


## Range of `station` (home or NPC) inside which `s` counts as docked.
static func dock_range_of(station: VoxelBody, s: Ship) -> float:
	var npc := station as NpcStation
	if npc != null:
		return npc.dock_range(s)
	var home := station as Station
	return home.dock_range(s) if home != null else Tuning.g().dock_range


## `Station.is_docked` / `NpcStation.is_docked` of that body.
static func in_dock(station: VoxelBody, s: Ship) -> bool:
	var npc := station as NpcStation
	if npc != null:
		return npc.is_docked(s)
	var home := station as Station
	return home != null and home.is_docked(s)


## Half the diagonal of the body's grid in metres: a radius that holds every cell.
static func radius_of(b: VoxelBody) -> float:
	if b == null or b.grid == null:
		return 0.0
	return 0.5 * Vector3(b.grid.sx, b.grid.sy, b.grid.sz).length() * b.voxel_size


## `v` as a Vector3 whether it is one or the normalised [x, y, z] array a command carries.
static func vec(v: Variant) -> Vector3:
	if v is Vector3:
		return v as Vector3
	var a := v as Array
	return Vector3(a[0] as float, a[1] as float, a[2] as float)
