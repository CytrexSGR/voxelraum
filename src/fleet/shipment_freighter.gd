class_name ShipmentFreighter
extends Node
## Drives the live freighter of one economy shipment (docs/plan-economy.md, Decision 6). It is a child of the ship, calls
## 1.5's static `Steer` primitives each physics tick (the same flight math as `NpcPilot` and the autopilot intents, no seat
## and no new flight code) and nothing else: when the shipment ends is the sim's schedule (`Traffic.sync_shipments` retires
## the ship at the hop's `leave`), so the freighter only flies where the hop goes and holds when it is there early.
## Transit: to the gate towards `next_sys`. Destination (`next_sys` -1): to the dock point of the station, then hold.

enum Phase { GO, HOLD }

var ship: Ship
var space: SystemSpace
var shipment_id := 0
## Gate of the lane the hop leaves by; null when the shipment docks here.
var exit_gate: Gate = null
## Station the shipment docks at (null for a transit hop).
var dock: VoxelBody = null
var cruise_speed := 55.0
var phase: int = Phase.GO

## On the way through the player's own gate: its axis, held for the flight, and whether the ship is in line with it.
var _axis := Vector3.ZERO
var _lined := false

var _steer := SteerState.new()
var _prev := Vector3.ZERO
var _have_prev := false


func setup(s: Ship, sp: SystemSpace, id: int, gate: Gate, dock_body: VoxelBody) -> void:
	ship = s
	space = sp
	shipment_id = id
	exit_gate = gate
	dock = dock_body
	s.set_meta("shipment_id", id)


func _physics_process(_delta: float) -> void:
	if ship == null or not is_instance_valid(ship) or not ship.is_inside_tree():
		return
	think()


## One steering step; also callable by a test.
func think() -> void:
	if not ship.alive:
		ship.cmd_thrust = Vector3.ZERO
		ship.cmd_fire = false
		return
	var pos := ship.global_position
	ship.cmd_fire = false
	if phase == Phase.HOLD:
		Steer.hold(ship)
	elif dock != null and is_instance_valid(dock):
		var p := dock_point(dock, pos)
		var aim := WorkWay.aside(ship, p)   # round a great work on the way
		Steer.fly(ship, _steer, aim, cruise_speed, aim == p, [dock])
		if pos.distance_to(p) < 18.0:
			phase = Phase.HOLD
	elif exit_gate != null and is_instance_valid(exit_gate):
		if exit_gate.own:
			_fly_through_work(pos)
		else:
			Steer.fly(ship, _steer, WorkWay.aside(ship, exit_gate.global_position), cruise_speed * 1.4, false, [exit_gate])
		if _have_prev and exit_gate.passes(_prev, pos):
			phase = Phase.HOLD
	else:
		Steer.hold(ship)
	_prev = pos
	_have_prev = true


## The player's own gate lies in the mouth of a great work, 100 m deep: first in front of the mouth, then along its axis.
func _fly_through_work(pos: Vector3) -> void:
	var at := exit_gate.global_position
	if _axis == Vector3.ZERO:
		_axis = exit_gate.through_axis(pos)
	var axial := (pos - at).dot(_axis)
	var off := (pos - at - _axis * axial).length()
	if _lined and axial < 0.0 and off > exit_gate.ring_radius() * 0.5:
		_lined = false   # pushed out of line
	if not _lined:
		var front := WorkWay.out_of(ship, at - _axis * (exit_gate.ring_depth() * 0.5 + ship.built_m + 150.0))
		_lined = axial < -exit_gate.ring_depth() * 0.5 and off < exit_gate.ring_radius() * 0.25
		Steer.fly(ship, _steer, WorkWay.aside(ship, front), cruise_speed, true, [exit_gate])
		return
	Steer.fly(ship, _steer, at + _axis * (exit_gate.ring_depth() + 200.0), cruise_speed, false, [exit_gate])


## A point just outside the hull and inside the dock range, on the side the ship comes from (as `NpcPilot` does).
static func dock_point(station: VoxelBody, from: Vector3) -> Vector3:
	var c := station.global_position
	var d := from - c
	d = d.normalized() if d.length_squared() > 1e-6 else Vector3.BACK
	var range_m := 150.0
	if station.has_method("dock_range"):
		range_m = station.call("dock_range") as float
	var dist := range_m * 0.5
	if station.grid != null:
		var r := 0.5 * Vector3(station.grid.sx, station.grid.sy, station.grid.sz).length() * station.voxel_size
		dist = clampf(r + 20.0, dist, range_m * 0.9)
	return c + d * dist
