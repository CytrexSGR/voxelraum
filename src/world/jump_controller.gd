class_name JumpController
extends Node
## Gate and jump drive travel: charge, tunnel, arrival (docs/plan-world-1.md, P1).
## Flying through an open gate ring (or a finished drive spool) charges, then the ship is frozen, the old
## system goes, the target system is built a little each tick behind the tunnel, and the ship appears out
## of the paired gate. The next system's grids are already running on workers during the charge.

## SPOOL (jump drive countdown, cancellable) is appended after the spec's four states: same flow as CHARGE.
enum State { IDLE, CHARGE, TUNNEL, ARRIVE, SPOOL }

signal travel_started(target: int)
signal travel_finished(system_id: int)
signal travel_cancelled(reason: String)

## Flash ramp before the old system is swapped out (s), flash-out after arrival (s).
const TUNNEL_IN_S := 0.35
const ARRIVE_S := 0.5
## A gate is only entered from its front (the side facing the system centre) within this reach.
const GATE_NEAR_M := 400.0
const GATE_HINT_M := 1500.0
const BOUNCE_KEEP := 0.4
## A match is played in one system: leaving it would take the bases' world away.
const IN_MATCH := "Not during a match"
const NOTIFY_GAP_S := 3.0
## How long the entry marker stays after a wrong-side crossing (game seconds).
const WRONG_SIDE_MARK_S := 20.0
const FOV_KICK_DEG := 25.0
const CHARGE_SPEED_KEEP := 0.4
## Ring wedge guard (P4): a ship centred in the solid ring (grown by WEDGE_SLACK_M) and slower than WEDGE_SPEED for
## WEDGE_S seconds is put back on the entry side. The cause of a wedge is not proven; this only frees the ship.
const WEDGE_S := 2.0
const WEDGE_SPEED := 3.0
const WEDGE_SLACK_M := 4.0
const WEDGE_FREE_M := 40.0

var state: int = State.IDLE
var main: Main
var tunnel: JumpTunnel
## System the running travel leads to, -1 when idle.
var target := -1
## True for a jump drive travel (no gate).
var drive := false
## Seconds of the last tunnel from entry to arrival, and the main-thread steps of that build (ms).
var last_tunnel_s := 0.0
var last_build_ms := 0.0
var last_steps_max_ms := 0.0

var _space: SystemSpace
var _def: SystemDef
var _from_gate := ""
var _arrive_gate := ""
var _t := 0.0
var _total := 1.0
var _swapped := false
var _prev := Vector3.ZERO
var _have_prev := false
var _msg_cd := 0.0
var _refresh_t := 0.0
var _fov_base := 0.0
var _tint := JumpTunnel.JUMP_TINT
var _gate_node: Gate
## Crossings of a ring opening in either direction, and how often the wedge guard had to move the ship (P4 record).
var ring_passes := 0
var wedge_clamps := 0
## Gate the player last crossed from the wrong side, "" = none, and until when (world seconds) its entry is marked.
var wrong_side_gate := ""
var wrong_side_until := 0.0
var _wedge_t := 0.0
var _wedge_id := ""


func _ready() -> void:
	tunnel = JumpTunnel.new()
	tunnel.name = "JumpTunnel"
	add_child(tunnel)


# --- rules -----------------------------------------------------------------------

## "" when the lane of `gate` is passable, else why not (also used for the label on the gate).
func lane_block(gate: Gate) -> String:
	var gal := main.state.galaxy
	var link := gal.lane(gate.link_id, main.state)
	if link.is_empty():
		return "Not available"
	if gal.lane_open(link, main.state):
		return ""
	if (link["state"] as int) == Galaxy.Lane.LOCKED:
		var fid := link["faction"] as String
		var def := Factions.get_def(fid)
		var fname := def.display_name if def != null else fid
		return "Locked: %s reputation %d (you: %d)" % [fname, link["rep"] as int, main.state.rep(fid)]
	return "Damaged: repair mission needed"


## Gives `gate` its lane state (Galaxy.Lane, open once the lock or damage is gone) and label.
func apply_lane_state(gate: Gate) -> void:
	var reason := lane_block(gate)
	var st := Galaxy.Lane.OPEN
	if reason != "":
		st = main.state.galaxy.lane(gate.link_id, main.state).get("state", Galaxy.Lane.OPEN) as int
	gate.set_lane_state(st, reason)


## "" when the player may fly through `gate`, else the reason shown on the HUD.
func can_use_gate(gate: Gate) -> String:
	if main == null or gate == null:
		return "Not available"
	if main.has_meta(StationMatch.LATCH):
		return IN_MATCH
	if state != State.IDLE:
		return "Travel in progress"
	if main.build != null and main.build.active:
		return "Leave build mode first"
	return lane_block(gate)


func enter_gate(gate: Gate) -> bool:
	if can_use_gate(gate) != "":
		return false
	_from_gate = gate.gate_id
	_arrive_gate = Galaxy.gate_id(gate.link_id, gate.to_system)
	_gate_node = gate
	_tint = _gate_tint(gate)
	_begin(gate.to_system, false, Tuning.g().gate_charge_s)
	return true


## "" when a jump to system `target_id` is possible, else the reason.
func can_jump(target_id: int) -> String:
	if main == null or main.player == null or not is_instance_valid(main.player):
		return "Not available"
	if main.has_meta(StationMatch.LATCH):
		return IN_MATCH
	var st := main.state
	if state != State.IDLE:
		return "Travel in progress"
	if not main.player.has_jump_drive():
		return "No jump drive"
	if not st.creative and not st.visited.has(target_id):
		return "Not visited yet"
	if target_id == st.current_system:
		return "You are already here"
	if not st.creative:   # creative: the drive reaches every system at once, to try out any place
		var t := Tuning.g()
		var d := st.galaxy.distance_ly(st.current_system, target_id)
		if d > t.jump_drive_range_ly:
			return "Out of range (%d ly, drive %d ly)" % [ceili(d), roundi(t.jump_drive_range_ly)]
		if st.world_time < st.jump_cooldown_until:
			return "Drive cooling down (%d s)" % ceili(st.jump_cooldown_until - st.world_time)
	if main.build != null and main.build.active:
		return "Leave build mode first"
	return ""


func start_jump(target_id: int) -> bool:
	if can_jump(target_id) != "":
		return false
	_from_gate = ""
	_arrive_gate = ""
	_gate_node = null
	_tint = JumpTunnel.JUMP_TINT
	_begin(target_id, true, Tuning.g().jump_spool_s)
	return true


## Cancels a charge or spool (the tunnel cannot be left).
func cancel() -> void:
	if state == State.CHARGE or state == State.SPOOL:
		_abort("Cancelled")


## Seconds left of the gate charge or drive spool, 0 when idle.
func charge_left() -> float:
	return maxf(_t, 0.0) if state == State.CHARGE or state == State.SPOOL else 0.0


# --- flow ------------------------------------------------------------------------

func _begin(target_id: int, by_drive: bool, charge_s: float) -> void:
	target = target_id
	drive = by_drive
	_total = maxf(charge_s, 0.05)
	_t = _total
	_swapped = false
	state = State.SPOOL if by_drive else State.CHARGE
	var gal := main.state.galaxy
	_def = SystemContent.describe(gal.get_system(target_id), gal)
	if target_id == gal.home_id:
		_space = main.home_root
	else:
		_space = SystemSpace.new()
		_space.name = "System%d" % target_id
		_space.main = main
		_space.plan_build(_def)
	_fov_base = Tuning.g().fov
	main.sfx.cue("gate_spool")
	travel_started.emit(target_id)


## The options screen changed the field of view during a travel: that is the one to return to.
func set_base_fov(v: float) -> void:
	if state != State.IDLE:
		_fov_base = v


## A scene reload (R, quick load) in the middle of a travel must not leave the kicked FOV in the static Tuning.
func _exit_tree() -> void:
	if state != State.IDLE and _fov_base > 0.0:
		Tuning.g().fov = _fov_base


func _physics_process(delta: float) -> void:
	if main == null or not is_instance_valid(main.player):
		return
	_msg_cd -= delta
	match state:
		State.IDLE:
			_scan_gates(delta)
		State.CHARGE, State.SPOOL:
			_charge(delta)
		State.TUNNEL:
			_tunnel(delta)
		State.ARRIVE:
			_arrive(delta)


func _scan_gates(delta: float) -> void:
	var p := main.player
	if not p.alive or not p.is_inside_tree():
		_have_prev = false
		return
	var pos := p.global_position
	_refresh_t -= delta
	if _refresh_t <= 0.0:
		_refresh_t = 1.0
		main.system.refresh_gates()
	var nearest := INF
	for g in main.system.all_gates():
		if not is_instance_valid(g) or not g.is_inside_tree():
			continue
		var gp := g.global_position
		nearest = minf(nearest, pos.distance_to(gp))
		if not _have_prev or pos.distance_to(gp) > GATE_NEAR_M + g.ring_radius():
			continue
		var axis := g.through_axis(_prev)
		if _ring_guard(g, pos, delta):
			pos = p.global_position
			break
		var crossed := g.passes(_prev, pos)
		if crossed:
			ring_passes += 1
		# Front (the system side) to back only; the other way round says so. His own gate takes both.
		if (_prev - gp).dot(axis) >= 0.0:
			if crossed:
				_wrong_side(g)
			continue
		if not crossed:
			continue
		var reason := can_use_gate(g)
		if reason == "":
			enter_gate(g)
			_prev = pos
			return
		_bounce(g, reason)
		pos = p.global_position
		break
	if nearest < GATE_HINT_M and main.hud != null:
		main.hud.hints.show_once("gate", InputSetup.expand("Fly through the gate ring to travel. {galaxy_map}: galaxy map"))
	_prev = pos
	_have_prev = true


## The ship flew through the ring from its back: nothing happens in the game, so say why and mark the entry.
func _wrong_side(g: Gate) -> void:
	wrong_side_gate = g.gate_id
	wrong_side_until = main.state.world_time + WRONG_SIDE_MARK_S
	if _msg_cd > 0.0:
		return
	_msg_cd = NOTIFY_GAP_S
	var text := "This gate only opens from the other side: fly around to the entry marker"
	main.events.notify.emit(text, WorldEvents.Level.WARN, "")
	if main.hud != null:
		main.hud.show_warning(text, 3.0)


## Wedge guard: see WEDGE_S. Returns true when it moved the ship.
func _ring_guard(g: Gate, pos: Vector3, delta: float) -> bool:
	var p := main.player
	if not g.in_ring_body(pos, WEDGE_SLACK_M) or p.linear_velocity.length() > WEDGE_SPEED:
		if _wedge_id == g.gate_id:
			_wedge_t = 0.0
		return false
	if _wedge_id != g.gate_id:
		_wedge_id = g.gate_id
		_wedge_t = 0.0
	_wedge_t += delta
	if _wedge_t < WEDGE_S:
		return false
	_wedge_t = 0.0
	wedge_clamps += 1
	var axis := g.global_transform.basis.z.normalized()
	p.global_position = g.global_position - axis * (g.ring_depth() * 0.5 + WEDGE_FREE_M)
	p.linear_velocity = Vector3.ZERO
	p.angular_velocity = Vector3.ZERO
	p.reset_physics_interpolation()
	main.events.notify.emit("Freed from the gate ring", WorldEvents.Level.WARN, "")
	return true


## A closed gate: the ship is put back in front of the ring and thrown back with some of its speed.
func _bounce(g: Gate, reason: String) -> void:
	var p := main.player
	var axis := g.through_axis(_prev)
	p.global_position = _prev
	var v := p.linear_velocity
	var vn := v.dot(axis)
	if vn > 0.0:
		v -= axis * vn * (1.0 + BOUNCE_KEEP)
	p.linear_velocity = v
	p.reset_physics_interpolation()
	if _msg_cd <= 0.0:
		_msg_cd = NOTIFY_GAP_S
		main.events.notify.emit(reason, WorldEvents.Level.WARN, "")
		if main.hud != null:
			main.hud.hints.show_once("gate_closed", reason)


func _charge(delta: float) -> void:
	var p := main.player
	if not p.alive:
		_abort("Ship destroyed")
		return
	if main.build != null and main.build.active:
		_abort("Leave build mode first")
		return
	_t -= delta
	var k := clampf(1.0 - _t / _total, 0.0, 1.0)
	if not drive:
		p.linear_velocity *= exp(log(CHARGE_SPEED_KEEP) / _total * delta)
		if is_instance_valid(_gate_node) and _gate_node.has_method("charge"):
			_gate_node.call("charge", k)
	tunnel.set_look(0.0, 0.0, _tint)
	_set_fov(_fov_base + FOV_KICK_DEG * 0.3 * k)
	if _t <= 0.0:
		_enter_tunnel()


func _enter_tunnel() -> void:
	state = State.TUNNEL
	_t = 0.0
	_swapped = false
	_freeze_player(true)
	if drive:
		main.state.jump_cooldown_until = main.state.world_time + Tuning.g().jump_drive_cooldown_s


func _tunnel(delta: float) -> void:
	var t := Tuning.g()
	_t += delta
	var flash_in := clampf(_t / TUNNEL_IN_S, 0.0, 1.0)
	if not _swapped:
		tunnel.set_look(flash_in, flash_in, _tint)
		_set_fov(_fov_base + FOV_KICK_DEG * (0.3 + 0.7 * flash_in))
		if _t >= TUNNEL_IN_S:
			_swap()
		return
	var build_t := Time.get_ticks_usec()
	var done := _space.step(t.jump_build_budget_ms)
	last_build_ms += float(Time.get_ticks_usec() - build_t) / 1000.0
	var look := clampf((_t - TUNNEL_IN_S) / 0.4, 0.0, 1.0)
	tunnel.set_look(1.0, 1.0 - look, _tint)
	_set_fov(_fov_base + FOV_KICK_DEG)
	if done and _t >= t.jump_tunnel_min_s:
		_arrive_now()


## The old system goes, the new root comes in (still empty for a built target; home returns whole).
func _swap() -> void:
	_swapped = true
	var m := main
	last_build_ms = 0.0
	var from_id := m.state.current_system
	m.player.reparent(m, true)
	m.outposts.leave()
	Plunder.keep_crates(m.state, from_id, m.system)
	if m.is_home():
		# The home space is kept whole: its crates come back from the record like those of any other system.
		for c: Node in m.system.find_children("*", "LootContainer", true, false):
			c.queue_free()
		m.detach_home()
	else:
		var old := m.system
		m.remove_child(old)
		old.queue_free()
	m.clear_transients()
	m.events.system_left.emit(from_id)
	m.system = _space
	if _space == m.home_root:
		m.attach_home()
	else:
		m.add_child(_space)
		m.outposts.enter(target, _space)


func _arrive_now() -> void:
	var m := main
	var p := m.player
	var xf := Transform3D(_def.arrival_basis, _def.arrival)
	var out_of_own := false
	if not drive:
		# His own gate may have been finished, or taken down, since this system was built.
		_space.sync_own_gates()
		for g in _space.all_gates():
			if g.gate_id == _arrive_gate:
				xf = g.exit_transform(p.built_m)
				out_of_own = g.own
				break
	p.reparent(_space, true)
	p.global_transform = xf
	if _space is SystemSpace:
		Fleet.make_room(p, (_space as SystemSpace).ships())   # a freighter may be waiting where the gate lets him out
	_freeze_player(false)
	p.linear_velocity = -xf.basis.z * Tuning.g().gate_exit_speed
	if _space is SystemSpace and _space != m.home_root:
		(_space as SystemSpace).start_arrival_grace(Tuning.g().pirate_arrival_grace_s, "" if drive else _arrive_gate)
	p.angular_velocity = Vector3.ZERO
	p.reset_physics_interpolation()
	if out_of_own:
		# His gate faces either way, not along the lane as others do: the aim goes with the ship, else it turns back in.
		m.ctrl.aim = xf.basis.orthonormalized()
		p.cmd_target = m.ctrl.aim
	m.track_lights(p)
	m.state.current_system = target
	if m.state.route_target == target:
		m.state.route_target = -1   # he is there: kept, it would lead back as soon as he leaves
	m.state.visit(target)
	Plunder.put_back_crates(m.state, target, _space)
	if _space == m.home_root:
		m.apply_home_environment()
		# The home space is never built again, so nothing else brings its traffic back.
		if m.traffic != null:
			m.traffic.populate(_space, _def, m.state)
	else:
		_space.apply_environment(m.space_env, m.sun)
	last_tunnel_s = _t
	last_steps_max_ms = _space.step_max_ms
	m.sfx.cue("gate_arrive")
	if _from_gate != "":
		m.events.gate_passed.emit(_from_gate)
	m.events.system_entered.emit(target)
	state = State.ARRIVE
	_t = ARRIVE_S
	_have_prev = false
	travel_finished.emit(target)
	m.save.autosave()


func _arrive(delta: float) -> void:
	_t -= delta
	var k := clampf(_t / ARRIVE_S, 0.0, 1.0)
	tunnel.set_look(0.0, k, _tint)
	_set_fov(_fov_base + FOV_KICK_DEG * k)
	if _t <= 0.0:
		_finish()


func _finish() -> void:
	state = State.IDLE
	target = -1
	_t = 0.0
	_space = null
	_gate_node = null
	tunnel.hide_all()
	_set_fov(_fov_base)
	main.ctrl.set_locked(UiModal.is_open())
	_have_prev = false


func _abort(reason: String) -> void:
	if _space != null and _space != main.home_root:
		_space.abort()
		_space.free()
	_space = null
	state = State.IDLE
	target = -1
	_t = 0.0
	_gate_node = null
	tunnel.hide_all()
	_set_fov(_fov_base)
	travel_cancelled.emit(reason)


func _freeze_player(on: bool) -> void:
	var p := main.player
	if on:
		p.linear_velocity = Vector3.ZERO
		p.angular_velocity = Vector3.ZERO
		p.cmd_thrust = Vector3.ZERO
		p.cmd_fire = false
		p.freeze = true
		main.ctrl.set_locked(true)
	else:
		p.freeze = false


func _set_fov(v: float) -> void:
	Tuning.g().fov = v


func _gate_tint(gate: Gate) -> Color:
	var def := Factions.get_def(gate.faction_id)
	if def != null and def.kit != null:
		return def.kit.accent.lightened(0.2)
	return JumpTunnel.JUMP_TINT
