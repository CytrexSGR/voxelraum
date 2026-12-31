class_name NpcPilot
extends Node
## Flies an NPC Ship with the commands the player uses (cmd_target, cmd_thrust, cmd_brake, cmd_fire), driven
## by point targets: no pathfinding beyond "fly to a point and veer off what a ray ahead hits".
## Modes (docs/plan-world-1.md, P7): TRADE (station dock point, wait, gate, gone), MINING (hover off a rock,
## beam it, leave through a gate), CONSTRUCT (orbit a station, never leaves), PATROL (loop gate, station,
## gate; the ship's TurretSystem does the shooting), FLEE (away from `threat`, then through the nearest gate).
## Hostility (Combat 2, K8): a ship whose faction is hostile to the player (standing HOSTILE, or a hostile faction
## such as the pirates) is on the hostile team (team 1) while it is hostile; when it can hit ships and has the player
## within `ENGAGE_IN_M` it also leaves its route and fights with its loadout: guns aimed with the lead (beams: at the
## target), launchers when the lock is complete, the TurretSystem on its own. Beyond `ENGAGE_OUT_M` it goes back to
## its route; when the faction calms down it returns to its team, damage scale and mode. Ships of every other
## faction stay neutral.
## Faction simulation (docs/plan-faction-sim.md decisions 7 and 8): ASSAULT flies to the target station and fights
## what is hostile (by `Teams.hostile`) on the way, DEFEND holds near the station and engages hostiles within
## `DEFEND_RADIUS_M` (set by `join_battle`, ended by `leave_battle`). Regime switch of decision 8: while `Teams` is
## installed a hostile faction ship keeps its faction team and only its damage scale switches, and whether it fights
## the player is `Teams.hostile(ship.team, player.team)`; not installed, everything is as before.
## Escape shuttles (docs/plan-day-shuttle.md, S1b): ESCAPE flies the crew's shuttle to a station of its faction (pirates:
## the nest, else the nearest gate) and departs there; while another ship has it in tow (`rescued_by`) it holds still.
## RESCUE flies a Traffic ship to such a shuttle and emits `picked_up`; `leave_rescue()` puts it back on its route.
## `think(delta)` is the whole brain and needs no physics tick, so tests can drive it by moving the ship.

enum Mode { TRADE, MINING, CONSTRUCT, PATROL, FLEE, ASSAULT, DEFEND, ESCAPE, RESCUE }
enum Phase { ENTER, GO_STATION, WAIT, GO_ROCK, WORK, GO_GATE, ORBIT, PATROL, FLEE, DONE, ASSAULT, DEFEND, ESCAPE, RESCUE }

## The ship left through a gate (or has nothing left to do); Traffic frees it.
signal departed(pilot: NpcPilot)
## A rescuer reached its shuttle (`rescue_target`); Escape frees the shuttle and calls `leave_rescue()`.
signal picked_up(pilot: NpcPilot)
## A visitor reached the dock range of the player's station (`visit`).
signal arrived(pilot: NpcPilot)

var ship: Ship
var mode := Mode.TRADE
var phase := Phase.ENTER
var space: SystemSpace
var arrival_gate: Gate
var exit_gate: Gate
var station: NpcStation
var rock: Node3D
var threat: Node3D
## Convoy: offset from the route point (a follower keeps its place beside the leader).
var formation := Vector3.ZERO
var cruise_speed := 55.0
var wait_s := 30.0
var work_s := 90.0
## Home traffic (`Traffic`, all empty elsewhere): what the ship does there, the rocks a miner stays with (it never
## leaves), the loop of a patrol or tug, the points a freighter passes before its gate and the station a visitor docks at.
var role := ""
var home_rocks: Array[Node3D] = []
var route: Array[Vector3] = []
var via: Array[Vector3] = []
## True: the ship jumps out after the last `via` point (no gate ring to hit).
var jump_out := false
var visit: VoxelBody
## What `visit` is called, "" for the player's home station.
var visit_name := ""
## The trading house this ship buys for at the player's dock ("" for every other ship): its line names it.
var house := ""

## Hostility inputs: the player ship and the reputation. Both default to `space.main` when it exists; tests set them.
var player: Ship
var state: GameState
## True while the ship fights the player (see the header).
var engaged := false

const ENGAGE_IN_M := 650.0
const ENGAGE_OUT_M := 950.0
const HOSTILE_REFRESH := 0.5
const LAUNCH_ANGLE_DEG := 25.0
const DEFEND_RADIUS_M := 1200.0
const ASSAULT_SCAN_M := 1500.0
const BATTLE_SCAN_S := 0.5

## Progress watchdog (sandbox S3, docs/plan-sandbox-track.md). Same definition as the progress table of S2
## (`SandboxCensus`: path flown in a window under `STUCK_PATH_M`, WAIT, WORK and DONE exempt), but a window of
## `WATCH_WINDOW_S` (the plan's 120 s, inside the 300 s of B2) and tracked here, so it works with the probe off.
## Stuck: re-route (another gate, a shuttle drops its station, a rescuer gives up), and when the ship still has not moved
## `WATCH_REROUTE_PATH_M` after `WATCH_DEPART_S`, depart.
const WATCH_WINDOW_S := 120.0
const WATCH_STEP_S := 5.0
const WATCH_STUCK_PATH_M := 30.0
const WATCH_DEPART_S := 20.0
const WATCH_REROUTE_PATH_M := 15.0

## The station a live battle is about, the current target of the battle fight (a ship or that station).
var battle_station: NpcStation
var battle_target: VoxelBody
var _pre_mode := 0
## RESCUE: the shuttle this ship flies to. ESCAPE: the ship coming for this shuttle (null when none).
var rescue_target: Ship
var rescued_by: NpcPilot
var _rescue_pre_mode := 0
var _rescue_pre_phase := 0
var _rescue_pre_t := 0.0
var _pre_scale := 1.0
var _battle_scan := 0.0
var _hold_angle := 0.0

var dock_point := Vector3.ZERO
var _home_team := 0
var _home_dmg_scale := 1.0
var _home_mode := 0
var _restore_mode := false
var _on_hostile_side := false
## Staggered by instance, so ships spawned on one tick do not all scan their grids on the same tick.
var _hostile_t := float(get_instance_id() % 50) * 0.01
var _hostile_cached := false
var _armed_cached := false
var _g1_speed := 0.0
var _engage_t := 0.0
var _err := Vector3.ZERO
var _err_goal := Vector3.ZERO
var _err_t := 0.0
var _hover_extra := 45.0
var _t := 0.0
var _prev := Vector3.ZERO
var _have_prev := false
var _orbit := 0.0
var _patrol_i := 0
var _rng := RandomNumberGenerator.new()
var _avoid_close := false
var _steer := SteerState.new()
## Watchdog: position samples every `WATCH_STEP_S` of the current window, the time since the last one, and stage 1 once a
## re-route is in force.
var _watch_ring := PackedVector3Array()
var _watch_t := 0.0
var _watch_rerouted := false


## Picks station, rock and gates from `sp` for `m`; `seed_value` makes the choices repeatable.
func setup(s: Ship, m: int, sp: SystemSpace, seed_value: int) -> void:
	ship = s
	mode = m as Mode
	space = sp
	_rng.seed = seed_value
	wait_s = _rng.randf_range(20.0, 40.0)
	work_s = _rng.randf_range(60.0, 120.0)
	_hover_extra = _rng.randf_range(30.0, 60.0)
	_orbit = _rng.randf_range(0.0, TAU)
	var stations: Array[NpcStation] = []
	var gates: Array[Gate] = []
	if sp != null:
		stations = sp.npc_stations()
		gates = sp.gates()
	if not stations.is_empty():
		station = stations[_rng.randi() % stations.size()]
	if not gates.is_empty():
		exit_gate = gates[_rng.randi() % gates.size()]
		if arrival_gate != null and gates.size() > 1:
			while exit_gate == arrival_gate:
				exit_gate = gates[_rng.randi() % gates.size()]
	if mode == Mode.MINING and sp != null and not sp.rocks.is_empty() and s != null:
		var best: Node3D = null
		var best_d := INF
		for r: Variant in sp.rocks:
			if not is_instance_valid(r):
				continue   # mined out and freed; casting it would be a script error
			var n := r as Node3D
			if n == null:
				continue
			var d := n.global_position.distance_squared_to(s.global_position)
			if d < best_d:
				best_d = d
				best = n
		rock = best
	phase = Phase.ENTER


func _physics_process(delta: float) -> void:
	if ship == null or not is_instance_valid(ship) or not ship.is_inside_tree():
		return
	var pt := PerfProbe.begin()
	think(delta)
	PerfProbe.add(PerfProbe.Slot.PILOT, pt)


## Starts fleeing from `from` (the player who shot this ship).
func flee_from(from: Node3D) -> void:
	threat = from
	mode = Mode.FLEE
	phase = Phase.FLEE
	_t = 0.0
	via.clear()
	jump_out = false
	if ship != null:
		ship.cmd_fire = false


## One line on what the ship is doing, for the target panel and the ship marker.
func activity_text() -> String:
	if engaged:
		return "attacking"
	if house != "" and mode == Mode.TRADE:
		match phase:
			Phase.WAIT:
				return "%s, buying" % house
			Phase.ENTER, Phase.GO_STATION:
				return "%s, docking" % house
		return "%s, leaving" % house
	match mode:
		Mode.FLEE:
			return "fleeing"
		Mode.ESCAPE:
			return "escaping"
		Mode.RESCUE:
			return "picking up a crew shuttle"
		Mode.ASSAULT:
			return "attacking"
		Mode.DEFEND:
			return "defending"
		Mode.PATROL:
			return "yard work" if role == "tug" else "patrol"
		Mode.MINING:
			if phase != Phase.GO_GATE and phase != Phase.DONE:
				return "mining"
	match phase:
		Phase.ORBIT:
			return "building at %s" % _station_name()
		Phase.WAIT:
			return "docked at %s" % (_visit_word() if visit != null else _station_name())
		Phase.GO_STATION:
			return "docking at %s" % (_visit_word() if visit != null else _station_name())
		Phase.ENTER:
			if visit != null:
				return "docking at %s" % _visit_word()
			if station != null:
				return "docking at %s" % _station_name()
	var to := _gate_name(exit_gate, _state())
	return "to %s gate" % to if to != "" else "leaving"


## `activity_text` of any NPC ship, a shipment freighter with its goods ("30 Steel to Quotis"); "" for the rest.
static func activity_of(s: Ship) -> String:
	var p := s.get_node_or_null("NpcPilot") as NpcPilot
	if p != null:
		return p.activity_text()
	var f := s.get_node_or_null("ShipmentFreighter") as ShipmentFreighter
	if f == null or s.goods.is_empty():
		return ""
	var item := s.goods.keys()[0] as String
	var load_text := "%d %s" % [roundi(s.goods[item] as float), Economy.item_name(item)]
	var m: Main = f.space.main if f.space != null and is_instance_valid(f.space) else null
	var to := _gate_name(f.exit_gate, m.state if m != null else null)
	return "%s to %s" % [load_text, to] if to != "" else "%s, unloading" % load_text


func _state() -> GameState:
	if state != null:
		return state
	if space != null and is_instance_valid(space) and space.main != null and is_instance_valid(space.main):
		return space.main.state
	return null


## Name of the system behind `gate`, "" when unknown.
static func _gate_name(gate: Gate, st: GameState) -> String:
	if gate == null or not is_instance_valid(gate) or st == null or st.galaxy == null or gate.to_system < 0:
		return ""
	var info := st.galaxy.get_system(gate.to_system)
	return info.name if info != null else ""


func _visit_word() -> String:
	return visit_name if visit_name != "" else _home_word()


func _home_word() -> String:
	var st := _state()
	return st.home_title("your station") if st != null else "your station"


func _station_name() -> String:
	if station == null or not is_instance_valid(station):
		return "a station"
	return Trade.name_of_station(_state(), station.entry, station.kind, station.faction_id)


func think(delta: float) -> void:
	if ship == null or not is_instance_valid(ship):
		return
	if not ship.alive:
		ship.cmd_thrust = Vector3.ZERO
		ship.cmd_fire = false
		ship.cmd_fire_secondary = false
		return
	var pos := ship.global_position
	_t += delta
	if _watch(delta, pos):
		_prev = pos
		_have_prev = true
		return
	if mode == Mode.ASSAULT or mode == Mode.DEFEND:
		_think_battle(delta)
		_prev = pos
		_have_prev = true
		return
	if mode == Mode.ESCAPE:
		_think_escape()
		_prev = pos
		_have_prev = true
		return
	if mode == Mode.RESCUE:
		_think_rescue()
		_prev = pos
		_have_prev = true
		return
	if _update_engagement(delta):
		_engage(delta)
		_prev = pos
		_have_prev = true
		return
	match phase:
		Phase.ENTER:
			_t = 0.0
			ship.cmd_fire = false
			match mode:
				Mode.TRADE:
					phase = Phase.GO_STATION if station != null or visit != null else Phase.GO_GATE
				Mode.MINING:
					phase = Phase.GO_ROCK if rock != null else Phase.GO_GATE
				Mode.CONSTRUCT:
					phase = Phase.ORBIT if station != null else Phase.DONE
				Mode.PATROL:
					phase = Phase.PATROL
				_:
					phase = Phase.FLEE
		Phase.GO_STATION:
			if visit != null and is_instance_valid(visit):
				_fly(dock_point, cruise_speed)
				if pos.distance_to(dock_point) < 18.0:
					phase = Phase.WAIT
					_t = 0.0
					arrived.emit(self)
			elif not is_instance_valid(station):
				# The station is gone (destroyed, system freed): nothing to dock at, leave.
				station = null
				phase = Phase.GO_GATE
				_t = 0.0
			else:
				dock_point = _dock_point(pos)
				_fly(dock_point + formation, cruise_speed)
				if pos.distance_to(dock_point + formation) < minf(station.dock_range() * 0.3, 18.0):
					phase = Phase.WAIT
					_t = 0.0
		Phase.WAIT:
			_hold()
			if _t >= wait_s:
				phase = Phase.GO_GATE
				_t = 0.0
		Phase.GO_ROCK:
			if not is_instance_valid(rock):
				# Mined out or freed on the way: the same exit as in WORK.
				rock = null
				phase = Phase.GO_GATE
				_t = 0.0
			else:
				var hover := _hover_point(pos)
				_fly(hover, cruise_speed)
				if pos.distance_to(hover) < 25.0:
					phase = Phase.WORK
					_t = 0.0
		Phase.WORK:
			if rock == null or not is_instance_valid(rock):
				phase = Phase.GO_GATE
				if not home_rocks.is_empty():
					_next_home_rock()
				return
			_hold()
			_face(rock.global_position, delta)
			ship.aim_point = rock.global_position
			ship.cmd_fire = _t < work_s
			if _t >= work_s:
				ship.cmd_fire = false
				phase = Phase.GO_GATE
				_t = 0.0
				if not home_rocks.is_empty():
					_next_home_rock()
		Phase.GO_GATE:
			ship.cmd_fire = false
			if not via.is_empty():
				var next := WorkWay.out_of(ship, via[0])
				_fly(next, cruise_speed * 1.4, false)
				# Reached, or flown past: a heavy hull cannot turn back for it.
				if pos.distance_to(next) < 120.0 or (ship.speed() > 20.0 and (next - pos).dot(ship.linear_velocity) < 0.0 \
						and pos.distance_to(next) < 500.0):
					via.remove_at(0)
					if via.is_empty() and jump_out:
						_depart()
			elif exit_gate == null or not is_instance_valid(exit_gate):
				_depart()
			else:
				var gp := exit_gate.global_position
				_fly(gp + formation * 0.2, cruise_speed * 1.4, false)
				if _have_prev and exit_gate.passes(_prev, pos):
					_depart()
				elif pos.distance_to(gp) < exit_gate.ring_radius() * 0.25:
					_depart()
		Phase.ORBIT:
			if station == null or not is_instance_valid(station):
				phase = Phase.DONE
				return
			_orbit += delta * 0.04
			var c := station.global_position
			_fly(c + Vector3(cos(_orbit), 0.15, sin(_orbit)) * 150.0, cruise_speed * 0.5, false)
		Phase.PATROL:
			var pts := _patrol_points()
			if pts.is_empty():
				_hold()
			else:
				var p := WorkWay.out_of(ship, pts[_patrol_i % pts.size()])
				_fly(p, cruise_speed, false)
				if pos.distance_to(p) < 60.0:
					_patrol_i += 1
		Phase.FLEE:
			var away := Vector3.FORWARD
			if threat != null and is_instance_valid(threat):
				away = pos - threat.global_position
			away = away.normalized() if away.length_squared() > 1e-6 else -ship.global_transform.basis.z
			_fly(pos + away * 600.0, cruise_speed * 1.2, false)
			if _t > 8.0:
				phase = Phase.GO_GATE
				mode = Mode.TRADE
				exit_gate = _nearest_gate(pos)
	_prev = pos
	_have_prev = true


## A home miner that is done moves on to the next of its rocks that still exists.
func _next_home_rock() -> void:
	var at := home_rocks.find(rock)
	for i in home_rocks.size():
		var r: Variant = home_rocks[(at + 1 + i) % home_rocks.size()]
		if is_instance_valid(r):
			rock = r as Node3D
			phase = Phase.GO_ROCK
			return


# --- progress watchdog ------------------------------------------------------------------

## Samples the position every `WATCH_STEP_S` and acts on a ship that flew less than `WATCH_STUCK_PATH_M` in a full window
## outside the phases where standing still is the job. True when the ship departed this tick (the caller stops thinking).
func _watch(delta: float, pos: Vector3) -> bool:
	if phase == Phase.DONE or engaged or in_battle() or phase == Phase.WAIT or phase == Phase.WORK \
			or (mode == Mode.ESCAPE and rescued_by != null):
		_watch_reset()
		return false
	if _watch_ring.is_empty():
		_watch_ring.append(pos)
		_watch_t = 0.0
		return false
	_watch_t += delta
	if _watch_t < WATCH_STEP_S:
		return false
	_watch_t -= WATCH_STEP_S   # carry the remainder, so the window is not stretched by the tick size
	_watch_ring.append(pos)
	var path := _watch_path()
	if _watch_rerouted:
		if _watch_ring.size() <= int(WATCH_DEPART_S / WATCH_STEP_S):
			return false
		if path >= WATCH_REROUTE_PATH_M:
			_watch_reset()   # it moves again: back to normal watching
			return false
		_watch_reset()
		_depart()
		return true
	var full := int(WATCH_WINDOW_S / WATCH_STEP_S) + 1
	if _watch_ring.size() < full:
		return false
	if path >= WATCH_STUCK_PATH_M:
		_watch_ring.remove_at(0)
		return false
	_reroute()
	_watch_reset()
	_watch_rerouted = true
	_watch_ring.append(pos)
	return false


func _watch_reset() -> void:
	_watch_ring.clear()
	_watch_t = 0.0
	_watch_rerouted = false


func _watch_path() -> float:
	var path := 0.0
	for i in range(1, _watch_ring.size()):
		path += _watch_ring[i].distance_to(_watch_ring[i - 1])
	return path


## First answer to a stuck ship: another way out. A shuttle forgets its station and flies to a gate, a rescuer gives up and
## goes back to its route, everyone else heads for a gate other than the one it was heading for.
func _reroute() -> void:
	push_warning("NpcPilot: %s stuck in %s/%s, re-routing" % [ship.name, Mode.keys()[mode], Phase.keys()[phase]])
	if mode == Mode.RESCUE:
		leave_rescue()
		return
	exit_gate = _other_gate(ship.global_position, exit_gate)
	_t = 0.0
	if mode == Mode.ESCAPE:
		station = null
		return
	if mode == Mode.FLEE:
		mode = Mode.TRADE
	phase = Phase.GO_GATE


## The nearest gate that is not `not_this`; the nearest one at all when it is the only gate.
func _other_gate(pos: Vector3, not_this: Gate) -> Gate:
	var best: Gate = null
	var best_d := INF
	if space != null:
		for g in space.gates():
			if not is_instance_valid(g) or g == not_this:
				continue
			var d := g.global_position.distance_squared_to(pos)
			if d < best_d:
				best_d = d
				best = g
	return best if best != null else _nearest_gate(pos)


# --- hostility --------------------------------------------------------------------------

func _player_ship() -> Ship:
	if player != null and is_instance_valid(player):
		return player
	if space != null and space.main != null and is_instance_valid(space.main):
		var p := space.main.player
		if p != null and is_instance_valid(p):
			return p
	return null


## The seats of this ship's world, found through `space.main`; null without a Main (holder tests, inspector stage).
func _seats() -> Seats:
	if space != null and space.main != null and is_instance_valid(space.main):
		return space.main.seats
	return null


## The ship to fight within `max_m`: the nearest seat ship (`Seats.nearest_target`), else the player ship as before.
func _engage_target(pl: Ship, max_m: float) -> Ship:
	var sd := _seats()
	if sd != null:
		return sd.nearest_target(ship, max_m)
	if pl != null and pl.alive and Escape.targetable(pl) and ship.global_position.distance_to(pl.global_position) < max_m:
		return pl
	return null


## True when the faction of the ship is hostile to the player: a hostile faction (pirates) always, any other by
## reputation below the hostile line. Ships without a faction are neutral.
func hostile_to_player() -> bool:
	var fid := ship.faction_id
	if fid == "":
		return false
	# The base shuttle does not change this: the side (team, damage scale) stays with the faction; only the
	# engagement in _update_engagement skips an untargetable player.
	var pl := _player_ship()
	if Teams.installed():
		if pl != null:
			return Teams.hostile(ship.team, pl.team)
	var def := Factions.get_def(fid)
	if def != null and def.hostile:
		return true
	var st := state
	if st == null and space != null and space.main != null and is_instance_valid(space.main):
		st = space.main.state
	return st != null and st.standing(fid) == GameState.Standing.HOSTILE


## Refreshes hostility and armament twice a second and decides whether the ship fights the player now. A hostile
## faction is ONE team (team 1, like the pirates) for as long as it is hostile, near or far, so its ships never shoot
## each other; the engagement itself (route given up, guns on the player) follows the distance. Back to the home
## team, the damage scale and the flight mode when the faction calms down.
func _update_engagement(delta: float) -> bool:
	_hostile_t -= delta
	if _hostile_t <= 0.0:
		_hostile_t = HOSTILE_REFRESH
		_hostile_cached = hostile_to_player()
		# A flak-only hull is armed against missiles, not against ships: it never charges the player.
		_armed_cached = Loadouts.can_hit_ships(ship)
		_g1_speed = Loadouts.g1_speed(ship)
		_set_hostile_side(_hostile_cached)
	if _restore_mode and not engaged:
		# The mode switch takes time and is refused while one is running: ask until the ship is back.
		if ship.mode == _home_mode:
			_restore_mode = false
		else:
			ship.toggle_mode()
	var pl := _player_ship()
	var want := false
	if pl != null and threat == pl and not Escape.targetable(pl):
		threat = null
	var p := _engage_target(pl, ENGAGE_OUT_M if engaged else ENGAGE_IN_M)
	if _hostile_cached and _armed_cached and p != null:
		want = true
	if want and engaged and threat != p:
		threat = p   # another seat ship became the nearest
	if want == engaged:
		return engaged
	engaged = want
	if engaged:
		_set_hostile_side(true)
		_home_mode = ship.mode
		_restore_mode = false
		_engage_t = 0.0
		threat = p
	else:
		ship.cmd_fire = false
		ship.cmd_fire_secondary = false
		ship.cmd_thrust = Vector3.ZERO
		ship.cmd_brake = false
		ship.soft_target = null
		threat = null
		_restore_mode = true
	return engaged


## Joins (or leaves) the hostile team; remembers and restores the team and the damage scale of the ship.
func _set_hostile_side(on: bool) -> void:
	if on == _on_hostile_side:
		return
	_on_hostile_side = on
	var keep_team := Teams.installed()
	if on:
		_home_team = ship.team
		_home_dmg_scale = ship.dmg_scale
		ship.dmg_scale = Tuning.g().pirate_dmg_scale
		if not keep_team:
			_set_team(1)
	else:
		ship.dmg_scale = _home_dmg_scale
		if not keep_team:
			_set_team(_home_team)


func _set_team(team_id: int) -> void:
	ship.team = team_id
	TargetIndex.invalidate()
	var ts := ship.get_node_or_null("TurretSystem") as TurretSystem
	if ts != null:
		ts.team = team_id


## Fights the player: keeps the pirate stand-off band, strafes, aims the guns with the lead (beams: at the core),
## fires inside the cone and combat range, launchers when the lock is complete. Same commands as the player.
func _engage(delta: float) -> void:
	var p := threat as Ship if is_instance_valid(threat) else _player_ship()
	if p == null:
		return
	_engage_body(delta, p)


## The point of `p` the ship goes for: its middle, or the part of the player's ship it picked for a while.
func _mark(p: VoxelBody) -> Vector3:
	Subsystems.npc_pick(ship, p as Ship if p == _player_ship() else null, _engage_t)
	return Subsystems.world_point(p, ship.target_sub) if ship.sub_by_pilot and ship.target_sub >= 0 else p.com_world()


## `_engage` against any body: the player, an enemy ship or a station (stand-off from its hull, no launchers on it).
func _engage_body(delta: float, p: VoxelBody) -> void:
	var t := Tuning.g()
	_engage_t += delta
	var pos := ship.global_position
	var b := ship.global_transform.basis.orthonormalized()
	var dist := pos.distance_to(p.com_world())
	var tpos := _mark(p)
	var pad := 0.0
	var st := p as NpcStation
	if st != null:
		pad = st.dock_range() - Tuning.g().dock_range
		dist = maxf(dist - pad, 1.0)
	if _g1_speed > 0.0 and st == null:
		tpos = CombatMath.intercept(pos, ship.linear_velocity, tpos, p.linear_velocity, _g1_speed)
	_err_t -= delta
	if _err_t <= 0.0:
		_err_t = _rng.randf_range(0.8, 1.6)
		_err_goal = Vector3(_rng.randf_range(-1, 1), _rng.randf_range(-1, 1), _rng.randf_range(-1, 1))
		if _err_goal.length() > 1.0:
			_err_goal = _err_goal.normalized()
	_err = _err.lerp(_err_goal, 1.0 - exp(-1.5 * delta))
	var aim := tpos + _err * dist * tan(deg_to_rad(t.pirate_aim_error_deg))
	var to_aim := aim - pos
	var dir := to_aim.normalized() if to_aim.length_squared() > 1e-6 else -b.z
	if dist > t.pirate_range_max:
		var via := WorkWay.past(ship, tpos)
		if via != tpos:
			dir = (via - pos).normalized()
	dir = _avoid(pos, dir, b)
	if ship.mode != Ship.Mode.COMBAT:
		ship.toggle_mode()
	var thrust := Vector3.ZERO
	if dist > t.pirate_range_max:
		thrust.z = t.pirate_throttle
	elif dist < t.pirate_range_min:
		thrust.z = -0.5
	thrust.x = (1.0 if sin(_engage_t * 0.8) >= 0.0 else -1.0) * 0.6
	if _avoid_close:
		thrust.z = minf(thrust.z, 0.2)
	ship.cmd_target = _look_basis(dir, b)
	ship.cmd_has_target = true
	ship.cmd_thrust = thrust
	ship.cmd_brake = false
	ship.cmd_boost = false
	ship.aim_point = aim
	var ang := (-b.z).angle_to(to_aim) if to_aim.length_squared() > 1e-6 else PI
	var in_range := dist <= t.combat_range
	ship.cmd_fire = ship.mode == Ship.Mode.COMBAT and in_range and not _avoid_close and ang < deg_to_rad(t.pirate_fire_angle_deg)
	ship.soft_target = p
	ship.cmd_fire_secondary = ship.weapons != null and ship.mode == Ship.Mode.COMBAT and ang < deg_to_rad(LAUNCH_ANGLE_DEG) \
		and ship.weapons.lock_ready(p)


# --- live battle ------------------------------------------------------------------------

func in_battle() -> bool:
	return mode == Mode.ASSAULT or mode == Mode.DEFEND


## Enters a live battle as `m` (ASSAULT or DEFEND) around `st`. The ship fights on `pirate_dmg_scale` (decision 8).
func join_battle(m: int, st: NpcStation) -> void:
	leave_rescue()
	if not in_battle():
		_pre_mode = mode
		_pre_scale = ship.dmg_scale
	mode = m as Mode
	phase = Phase.ASSAULT if m == Mode.ASSAULT else Phase.DEFEND
	battle_station = st
	battle_target = null
	engaged = false
	_battle_scan = 0.0
	ship.dmg_scale = Tuning.g().pirate_dmg_scale


## Back to the route the ship had before the battle (a patrol flies its loop again).
func leave_battle() -> void:
	if not in_battle():
		return
	mode = _pre_mode as Mode
	phase = Phase.PATROL if mode == Mode.PATROL else Phase.ENTER
	battle_station = null
	battle_target = null
	if ship != null and is_instance_valid(ship):
		ship.dmg_scale = _pre_scale
		ship.cmd_fire = false
		ship.cmd_fire_secondary = false
		ship.cmd_thrust = Vector3.ZERO
		ship.soft_target = null


## Ships a battle pilot may fight: the hostile ones under the system space (from the shared `TargetIndex`, in the
## order of its children) and the player.
func _battle_candidates() -> Array[Ship]:
	var out: Array[Ship] = []
	var root: Node = space if space != null and is_instance_valid(space) else ship.get_parent()
	if root != null:
		var ti := TargetIndex.of(root)
		for i in ti.hostile_to(ship.team):
			var v: Variant = ti.ships[i]
			if not is_instance_valid(v):
				continue
			var s := v as Ship
			if s.alive and s.grid != null and Escape.targetable(s):
				out.append(s)
	var pl := _player_ship()
	if pl != null and pl.alive and not out.has(pl) and Escape.targetable(pl):
		out.append(pl)
	return out


func _pick_battle_target() -> VoxelBody:
	if not _armed_cached:
		return null
	var me := ship.team
	var pos := ship.global_position
	var centre := pos
	var reach := ASSAULT_SCAN_M
	if mode == Mode.DEFEND:
		reach = DEFEND_RADIUS_M
		if battle_station != null and is_instance_valid(battle_station):
			centre = battle_station.global_position
	var best: VoxelBody = null
	var best_d := reach * reach
	for s in _battle_candidates():
		if not Teams.hostile(me, s.team) or not Escape.targetable(s) or (me == Teams.PLAYER and s.has_meta(Warlords.TRUCE)):
			continue
		var d := centre.distance_squared_to(s.global_position)
		if d < best_d:
			best_d = d
			best = s
	if best == null and mode == Mode.ASSAULT and battle_station != null and is_instance_valid(battle_station):
		if battle_station.team >= 0 and battle_station.hp_pool > 0.0 and Teams.hostile(me, battle_station.team):
			best = battle_station
	return best


func _think_battle(delta: float) -> void:
	_battle_scan -= delta
	if _battle_scan <= 0.0:
		_battle_scan = BATTLE_SCAN_S + float(get_instance_id() % 7) * 0.02
		_armed_cached = Loadouts.can_hit_ships(ship)
		_g1_speed = Loadouts.g1_speed(ship)
		battle_target = _pick_battle_target()
	var tgt := battle_target
	if tgt != null and (not is_instance_valid(tgt) or ((tgt as Ship) != null and not (tgt as Ship).alive)):
		tgt = null
		battle_target = null
	if tgt != null:
		engaged = true
		_engage_body(delta, tgt)
		return
	engaged = false
	ship.cmd_fire = false
	ship.cmd_fire_secondary = false
	ship.soft_target = null
	var st := battle_station
	if st == null or not is_instance_valid(st):
		_hold()
		return
	if mode == Mode.ASSAULT:
		# Nothing to shoot yet: close in on the station.
		_fly(st.global_position, cruise_speed * 1.2, false)
	else:
		# Defender: hold a slow circle near the station.
		_hold_angle += delta * 0.05
		var r := st.dock_range() * 0.8 + 60.0
		_fly(st.global_position + Vector3(cos(_hold_angle), 0.1, sin(_hold_angle)) * r, cruise_speed * 0.6)


# --- escape shuttle and rescue ------------------------------------------------------------

## The ship is a crew shuttle that flees: to the nearest station of its faction that is no wreck, pirates to the nest,
## else (no such station) to the nearest gate.
func begin_escape() -> void:
	mode = Mode.ESCAPE
	phase = Phase.ESCAPE
	engaged = false
	threat = null
	rescued_by = null
	station = _escape_station()
	exit_gate = _nearest_gate(ship.global_position)


func _escape_station() -> NpcStation:
	var pirate := Hud.is_pirate_ship(ship)
	var best: NpcStation = null
	var best_d := INF
	if space == null:
		return null
	for st in space.npc_stations():
		if not is_instance_valid(st) or not st.is_inside_tree():
			continue
		if pirate:
			if st.kind != NpcStation.Kind.NEST:
				continue
		elif st.kind == NpcStation.Kind.WRECK or st.kind == NpcStation.Kind.NEST or ship.faction_id == "" or st.faction_id != ship.faction_id:
			continue
		var d := st.global_position.distance_squared_to(ship.global_position)
		if d < best_d:
			best_d = d
			best = st
	return best


func _think_escape() -> void:
	ship.cmd_fire = false
	if rescued_by != null and (not is_instance_valid(rescued_by) or rescued_by.mode != Mode.RESCUE or rescued_by.rescue_target != ship):
		rescued_by = null
	if rescued_by != null:
		_hold()
		return
	var pos := ship.global_position
	if station != null and not is_instance_valid(station):
		station = null
	if station != null:
		dock_point = _dock_point(pos)
		_fly(dock_point, cruise_speed)
		if pos.distance_to(dock_point) < station.dock_range() * 0.3:
			_depart()
		return
	if exit_gate == null or not is_instance_valid(exit_gate):
		exit_gate = _nearest_gate(pos)
	if exit_gate == null:
		_hold()
		return
	var gp := exit_gate.global_position
	_fly(gp, cruise_speed, false)
	if _have_prev and exit_gate.passes(_prev, pos):
		_depart()
	elif pos.distance_to(gp) < exit_gate.ring_radius() * 0.25:
		_depart()


func in_rescue() -> bool:
	return mode == Mode.RESCUE


## Goes to `target` (a crew shuttle) and picks it up; the route the ship had is remembered for `leave_rescue`.
func rescue(target: Ship) -> void:
	if in_rescue() or in_battle() or target == null:
		return
	_rescue_pre_mode = mode
	_rescue_pre_phase = phase
	_rescue_pre_t = _t
	mode = Mode.RESCUE
	phase = Phase.RESCUE
	rescue_target = target
	engaged = false
	ship.cmd_fire = false
	ship.cmd_fire_secondary = false
	ship.soft_target = null
	var tp := target.get_node_or_null("NpcPilot") as NpcPilot
	if tp != null:
		tp.rescued_by = self


## Back to the route the ship had before the rescue (same mode, same phase).
func leave_rescue() -> void:
	if not in_rescue():
		return
	mode = _rescue_pre_mode as Mode
	phase = _rescue_pre_phase as Phase
	_t = _rescue_pre_t
	rescue_target = null
	if ship != null and is_instance_valid(ship):
		ship.cmd_thrust = Vector3.ZERO
		ship.cmd_brake = false
		ship.cmd_fire = false


func _think_rescue() -> void:
	var t := rescue_target
	if t == null or not is_instance_valid(t) or not t.alive or not t.is_inside_tree():
		leave_rescue()
		return
	var half := 0.0
	if ship.grid != null:
		half = float(ship.grid.sz) * ship.voxel_size * 0.5
	var pos := ship.global_position
	if pos.distance_to(t.global_position) < Tuning.g().rescue_pickup_m + half:
		_hold()
		picked_up.emit(self)
		return
	_fly(t.global_position, cruise_speed)


func _depart() -> void:
	phase = Phase.DONE
	ship.cmd_thrust = Vector3.ZERO
	ship.cmd_fire = false
	departed.emit(self)


func _nearest_gate(pos: Vector3) -> Gate:
	var best: Gate = null
	var best_d := INF
	var gates: Array[Gate] = []
	if space != null:
		gates = space.gates()
	for g in gates:
		var d := g.global_position.distance_squared_to(pos)
		if d < best_d:
			best_d = d
			best = g
	return best


## A point inside the station's dock range, on the side the ship comes from.
func _dock_point(pos: Vector3) -> Vector3:
	var c := station.global_position
	var d := pos - c
	d = d.normalized() if d.length_squared() > 1e-6 else Vector3.BACK
	# Outside the hull (its bounding radius plus a margin), inside the dock range.
	var dist := station.dock_range() * 0.5
	if station.grid != null:
		var r := 0.5 * Vector3(station.grid.sx, station.grid.sy, station.grid.sz).length() * station.voxel_size
		dist = clampf(r + 20.0, dist, station.dock_range() * 0.9)
	return c + d * dist


func _hover_point(pos: Vector3) -> Vector3:
	var c := rock.global_position
	var d := pos - c
	d = d.normalized() if d.length_squared() > 1e-6 else Vector3.BACK
	var radius := 0.0
	var vb := rock as VoxelBody
	if vb != null and vb.grid != null:
		radius = float(maxi(vb.grid.sx, maxi(vb.grid.sy, vb.grid.sz))) * vb.voxel_size * 0.5
	return c + d * (radius + _hover_extra)


func _patrol_points() -> Array[Vector3]:
	if not route.is_empty():
		return route
	var pts: Array[Vector3] = []
	var gates: Array[Gate] = []
	if space != null:
		gates = space.gates()
	if not gates.is_empty():
		pts.append(gates[0].exit_transform().origin)
	if is_instance_valid(station):
		pts.append(_dock_point(ship.global_position))
	if gates.size() > 1:
		pts.append(gates[1].exit_transform().origin)
	elif not gates.is_empty() and is_instance_valid(station):
		pts.append(station.global_position + (gates[0].global_position - station.global_position) * 0.5)
	return pts


## The flight primitives live in `Steer` (docs/plan-mp-stage1.md, 1.5); these are thin wrappers with the same names.
func _hold() -> void:
	Steer.hold(ship)


func _face(point: Vector3, _delta: float) -> void:
	Steer.face(ship, point)


## Deceleration the ship can really produce (m/s^2), see `Steer.decel`.
func _decel() -> float:
	return Steer.decel(ship)


## Steers at `target`, see `Steer.fly`, round the great works that lie between.
func _fly(target: Vector3, speed_limit: float, stop := true) -> void:
	var aim := WorkWay.aside(ship, target)
	Steer.fly(ship, _steer, aim, speed_limit, stop and aim == target, _avoid_ignore())
	_avoid_close = _steer.close


## Bodies the obstacle ray may touch: the route's own goal (rock, gate, threat, the station while approaching it).
func _avoid_ignore() -> Array:
	var out: Array = [rock, exit_gate, threat]
	if phase == Phase.GO_STATION or phase == Phase.WAIT or phase == Phase.ESCAPE:
		out.append(station)
		out.append(visit)
	return out


## Ray ahead, see `Steer.avoid`.
func _avoid(pos: Vector3, dir: Vector3, b: Basis) -> Vector3:
	var d := Steer.avoid(ship, _steer, pos, dir, b, _avoid_ignore())
	_avoid_close = _steer.close
	return d


func _look_basis(dir: Vector3, b: Basis) -> Basis:
	return Steer.look_basis(dir, b)
