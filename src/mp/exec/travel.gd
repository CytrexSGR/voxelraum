class_name TravelExec
extends IntentExecutor
## `travel {system, station = ""}`: fly the open gate route to a system and, when a station is given, dock there;
## without one the ship stops near the arrival. Undocks first when docked. Each leg lines up in front of the right
## gate (his own gate: from the side the ship is on) and goes through its middle; the jump itself is the game's own
## (`JumpController`), the order lives on in the next system. Fails when no open lane is left, the hull drops below
## half on the way, or a leg gets no closer.

const HULL_MIN := 0.5
const LINE_M := 220.0     # how far in front of a ring the ship lines up (more for a long one)
const GATE_MPS := 60.0    # through the ring; a heavy ship goes slower
const HEAVY_GATE_MPS := 45.0
const PASSED_M := 30.0    # this far behind the ring without a jump: missed it
const MAX_TRIES := 3
const ROUTE_TICKS := 60
const LEG_M := 6000.0     # guess for a leg not yet seen, for the time shown
const GATE_S := 6.0       # a jump, for the time shown

var _dock := GoDockExec.new()
var _undock := UndockOutExec.new()


func validate(ctx: AutopilotCtx, args: Dictionary) -> CmdResult:
	var m := ctx.main
	var gal := m.state.galaxy
	var target := args.get("system", -1) as int
	var station := args.get("station", "") as String
	if target < 0 or target >= gal.systems.size():
		return CmdResult.fail("invalid_target", "No such system.")
	var cur := m.state.current_system
	if target == cur:
		if station == "":
			return CmdResult.fail("refused", "You are already there.")
		return _dock.validate(ctx, {"station": station})
	if ctx.ship != m.player or not CoreCommands.is_captain(m, ctx.seat):
		return CmdResult.fail("not_allowed", "Only the owner jumps; the gates open for the owner's ship.")
	if m.has_meta(StationMatch.LATCH):
		return CmdResult.fail("refused", JumpController.IN_MATCH)
	if m.build != null and m.build.active:
		return CmdResult.fail("refused", "Leave build mode first")
	if gal.route(cur, target, m.state).is_empty():
		return CmdResult.fail("refused", _no_route(ctx, target))
	if station != "" and not _has_station(m, target, station):
		return CmdResult.fail("invalid_target", "No such station in %s." % gal.get_system(target).name)
	return null


func start(ctx: AutopilotCtx, it: Intent) -> void:
	it.phase = "planning"
	var s := ctx.ship
	it.scratch["hull0"] = s.hull_fraction()
	it.scratch["from"] = ctx.main.state.current_system
	it.scratch["route"] = PackedInt32Array()
	it.scratch["route_t"] = 0
	it.scratch["hops0"] = maxi(ctx.main.state.galaxy.route(ctx.main.state.current_system, it.args["system"] as int,
			ctx.main.state).size() - 1, 0)
	it.progress = 0.0


func tick(ctx: AutopilotCtx, it: Intent, delta: float) -> void:
	var m := ctx.main
	var s := ctx.ship
	var hull := s.hull_fraction()
	if hull < HULL_MIN and hull < (it.scratch["hull0"] as float) - 0.001:
		_fail(it, "Hit hard: hull below %d %%." % int(HULL_MIN * 100.0))
		return
	if m.jump.state != JumpController.State.IDLE:
		it.phase = "jumping"
		s.cmd_thrust = Vector3.ZERO
		s.cmd_brake = false
		s.cmd_boost = false
		_reset_leg(ctx, it)
		return
	var target := it.args["system"] as int
	var station := it.args.get("station", "") as String
	var cur := m.state.current_system
	var docked := UndockOutExec._dock_id(ctx)
	if it.scratch.has("sub"):
		_tick_sub(ctx, it, delta)
		return
	if cur == target:
		if station == "":
			# Out of the arrival gate: just stop.
			it.phase = "arriving"
			it.goal_dist_m = 0.0
			Steer.hold(s)
			if s.speed() < 2.0:
				_done(it, "Arrived in %s." % m.state.galaxy.get_system(target).name)
			return
		if docked == station:
			_done(it, "Docked.")
			return
		if docked == "":
			_start_sub(ctx, it, "dock", {"station": station})
			return
	if docked != "":
		_start_sub(ctx, it, "undock", {})
		return
	_leg(ctx, it, delta)


## Seconds left, roughly; for the status line.
static func eta_s(it: Intent) -> float:
	return it.scratch.get("eta_s", -1.0) as float


## Gates still to fly through, 0 in the target system.
static func gates_left(it: Intent) -> int:
	var path := it.scratch.get("route", PackedInt32Array()) as PackedInt32Array
	return maxi(path.size() - 1, 0)


static func _done(it: Intent, why: String) -> void:
	it.progress = 1.0
	it.reason = why
	it.state = Intent.State.DONE


static func _fail(it: Intent, why: String) -> void:
	it.reason = why
	it.state = Intent.State.FAILED


static func _has_station(m: Main, system_id: int, station: String) -> bool:
	if station == "home":
		return system_id == m.state.galaxy.home_id
	if Outposts.is_id(station):
		return Outposts.system_of(station) == system_id and not Outposts.entry(m.state, station).is_empty()
	var def := SystemContent.describe(m.state.galaxy.get_system(system_id), m.state.galaxy)
	return def.stations.any(func(e: Dictionary) -> bool: return e.get("id", "") == station)


static func _no_route(ctx: AutopilotCtx, target: int) -> String:
	var m := ctx.main
	var plan := GalaxyMap.plan(m.state.galaxy, m.state, m.state.current_system, target)
	var blockers := plan["blockers"] as Array[String]
	var why := blockers[0] if not blockers.is_empty() else "no lane leads there"
	return "No open route to %s: %s." % [m.state.galaxy.get_system(target).name, why]


# --- undock and dock: the orders that do it, run inside this one ------------------------

func _start_sub(ctx: AutopilotCtx, it: Intent, kind: String, args: Dictionary) -> void:
	var ex: IntentExecutor = _dock if kind == "dock" else _undock
	var bad := ex.validate(ctx, args)
	if bad != null:
		_fail(it, bad.reason)
		return
	var sub := Intent.new()
	sub.args = args
	ctx.steer = SteerState.new()
	ex.start(ctx, sub)
	it.scratch["sub"] = sub
	it.scratch["sub_kind"] = kind


func _tick_sub(ctx: AutopilotCtx, it: Intent, delta: float) -> void:
	var kind := it.scratch["sub_kind"] as String
	var ex: IntentExecutor = _dock if kind == "dock" else _undock
	var sub := it.scratch["sub"] as Intent
	ex.tick(ctx, sub, delta)
	it.phase = sub.phase
	it.goal_dist_m = sub.goal_dist_m
	it.scratch["eta_s"] = sub.goal_dist_m / (ctx.cruise_mps * 0.6) + 4.0
	if sub.state == Intent.State.ACTIVE:
		return
	ex.stop(ctx, sub)
	it.scratch.erase("sub")
	ctx.steer = SteerState.new()
	if sub.state == Intent.State.FAILED:
		_fail(it, sub.reason)
	elif kind == "dock":
		_done(it, "Docked.")


# --- one gate leg --------------------------------------------------------------------------

func _reset_leg(ctx: AutopilotCtx, it: Intent) -> void:
	if it.scratch.has("leg"):
		it.scratch.erase("leg")
		it.scratch["route_t"] = 0
		ctx.steer = SteerState.new()


func _leg(ctx: AutopilotCtx, it: Intent, delta: float) -> void:
	var m := ctx.main
	var target := it.args["system"] as int
	var cur := m.state.current_system
	var path := it.scratch["route"] as PackedInt32Array
	var t := it.scratch["route_t"] as int
	if t <= 0 or path.is_empty() or path[0] != cur:
		path = m.state.galaxy.route(cur, target, m.state)
		it.scratch["route"] = path
		t = ROUTE_TICKS
	it.scratch["route_t"] = t - 1
	if path.size() < 2:
		_fail(it, _no_route(ctx, target))
		return
	var gate: Gate = m.system.own_gate_to(path[1])   # his own gate is never closed
	if gate == null:
		for g: Gate in m.system.gates():
			if is_instance_valid(g) and g.to_system == path[1]:
				gate = g
	if gate == null:
		_fail(it, "No gate to %s here." % m.state.galaxy.get_system(path[1]).name)
		return
	var blocked := m.jump.can_use_gate(gate)
	if blocked != "":
		_fail(it, blocked)
		return
	if (it.scratch.get("leg", "") as String) != gate.gate_id:
		it.scratch["leg"] = gate.gate_id
		it.scratch["gate_phase"] = "line"
		it.scratch["axis"] = gate.through_axis(ctx.ship.global_position)   # held for the leg
		it.scratch["tries"] = 0
		it.scratch["stall"] = Intent.new()
		ctx.steer = SteerState.new()
	var done_hops := (it.scratch["hops0"] as int) - (path.size() - 1)
	it.progress = clampf(float(done_hops) / maxf(float(it.scratch["hops0"] as int), 1.0), 0.0, 0.99)
	_through(ctx, it, gate, delta)
	var legs_more := float(path.size() - 2)
	var cruise := ctx.cruise_mps * (1.4 if ctx.boost else 0.8)
	it.scratch["eta_s"] = (it.goal_dist_m + legs_more * LEG_M) / cruise + GATE_S * float(path.size() - 1) \
			+ (LEG_M * 0.5 / cruise if (it.args.get("station", "") as String) != "" else 0.0)


func _through(ctx: AutopilotCtx, it: Intent, gate: Gate, delta: float) -> void:
	var s := ctx.ship
	var n := it.scratch["axis"] as Vector3
	var gp := gate.global_position
	var mid := s.centre_world()
	var rel := mid - gp
	var axial := rel.dot(n)
	var lat := rel - n * axial
	var radial := lat.length()
	var off := s.global_position - mid
	off -= n * off.dot(n)
	# Room for the ship's middle beside the axis: the opening less half the diagonal of its cross section.
	var cross := 0.5 * Vector2(s.grid.sx, s.grid.sy).length() * s.voxel_size
	var lane := maxf(gate.ring_radius() * 0.9 - cross, 4.0)
	var line := maxf(LINE_M, s.built_m * 2.0 + 100.0)
	var nose := -s.global_transform.basis.z.normalized()
	it.goal_dist_m = mid.distance_to(gp)
	var at := gp - n * line + off
	var phase := it.scratch["gate_phase"] as String
	# Each phase has its own goal to get closer to: the line point, then the ring.
	if FlyToExec.stalled(it.scratch["stall"] as Intent,
			s.global_position.distance_to(at) if phase == "line" else it.goal_dist_m, delta):
		_fail(it, FlyToExec.STALL_REASON)
		return
	if phase == "line":
		var near := s.global_position.distance_to(at) < 30.0 and s.speed() < 10.0
		var lined := axial < -(s.built_m * 0.5 + 20.0) and axial > -line * 1.6 \
				and radial < maxf(lane, -axial * 0.12) and nose.dot(n) > 0.9
		if near or (lined and s.linear_velocity.dot(n) > -5.0):
			it.scratch["gate_phase"] = "gate"
			it.scratch["stall"] = Intent.new()
		else:
			it.phase = "lining up"
			# The work round his own gate is left out once the way to the line point cannot run into it: ship and
			# point on the same side, clear of its depth.
			var skip: Array = []
			if gate.own and axial < -(gate.ring_depth() + s.built_m) * 0.5:
				skip.append(ctx.main.works.site(gate.work_id))
			var via := FlyToExec.route(ctx, s.global_position, at, skip)
			if via != at:
				ctx.fly(via, FlyToExec.detour_limit(ctx, s.global_position.distance_to(at), via), false)
			else:
				ctx.fly(at, ctx.cruise_mps, true)
			return
	it.phase = "gate"
	if axial > PASSED_M or (axial > -(s.built_m + 40.0) and radial > maxf(lane * 2.0, 8.0) and axial < 0.0):
		it.scratch["gate_phase"] = "line"
		it.scratch["tries"] = (it.scratch["tries"] as int) + 1
		it.scratch["stall"] = Intent.new()
		if (it.scratch["tries"] as int) > MAX_TRIES:
			_fail(it, "Could not get through the gate.")
		return
	# Nose along the axis, side thrusters hold the middle: turning towards a point would swing a long hull into the ring.
	Steer.face(s, s.global_position + n * 500.0)
	var vg := HEAVY_GATE_MPS if s.built_m > 60.0 else GATE_MPS
	var fwd := vg if radial <= maxf(lane, -axial * 0.1) and nose.dot(n) > 0.97 else 0.0
	# Sideways no faster than the side thrusters can stop again, else a heavy ship swings from wall to wall.
	var side_a := Steer.decel(s) * Tuning.g().strafe_frac
	var side := minf(minf(radial * 0.6, 12.0), sqrt(2.0 * side_a * 0.5 * radial))
	var want := n * fwd - lat.normalized() * side
	var local := s.global_transform.basis.orthonormalized().inverse() * want
	var t := Tuning.g()
	var side_v := t.max_speed * s.speed_mult * t.strafe_speed_frac
	var vmax := t.max_speed * s.speed_mult * (1.0 if -local.z >= 0.0 else t.reverse_frac)
	var z := -local.z / vmax
	var x := local.x / side_v
	var y := local.y / side_v
	s.cmd_thrust = Vector3(_drive(x), _drive(y), _drive(z))
	s.cmd_brake = false
	s.cmd_boost = false


## A thrust command that is a velocity setpoint even when it is nearly zero: a plain 0 would only coast.
static func _drive(v: float) -> float:
	return v if absf(v) >= 0.011 else (-0.011 if v < 0.0 else 0.011)
