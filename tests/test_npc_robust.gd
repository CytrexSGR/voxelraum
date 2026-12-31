extends SceneTree
const TimingCalib := preload("res://tests/timing_calib.gd")
## NPC robustness (sandbox track S3, docs/plan-sandbox-track.md): a rock or a station freed under a pilot that flies to it,
## the progress watchdog, traffic that refills after kills, a live battle that outlives its cap.
## Every case counts engine and script errors with a Logger (the plan's "0 errors").
## Run: godot --audio-driver Dummy --headless --fixed-fps 60 --path . --script tests/test_npc_robust.gd

var _failed := 0
var _holder: Holder
var _log := ErrLog.new()


class Holder extends Node3D:
	var player: Ship


class FakeSpace extends SystemSpace:
	pass


## Counts engine errors and script errors (warnings are not counted).
class ErrLog extends Logger:
	var n := 0
	var lines: Array[String] = []
	var _mu := Mutex.new()

	func _log_error(function: String, file: String, line: int, code: String, rationale: String, _editor_notify: bool, error_type: int, _bt: Array[ScriptBacktrace]) -> void:
		if error_type == Logger.ERROR_TYPE_WARNING:
			return
		_mu.lock()
		n += 1
		if lines.size() < 8:
			lines.append("%s:%d %s %s %s" % [file, line, function, code, rationale])
		_mu.unlock()


class StubSim extends FactionSim:
	var back: Array[Dictionary] = []

	func back_offscreen(event_id: int, _now: float, survivors: Dictionary) -> void:
		back.append({"event": event_id, "survivors": survivors})


class FakeLive extends LiveBattle:
	var active := true
	var age := 0.0
	var handed := 0

	func hand_back() -> Dictionary:
		if not active:
			return {}
		active = false
		handed += 1
		return {"event": 7, "survivors": {"alpha": 2}}

	func is_active() -> bool:
		return active

	func age_s() -> float:
		return age


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	StartScreen.shown = true
	_run.call_deferred()


func _run() -> void:
	await process_frame
	VoxelBody.async_meshing = false
	OS.add_logger(_log)
	_holder = Holder.new()
	root.add_child(_holder)
	Fleet.warm_up()
	await _test_rock_freed()
	await _test_station_freed()
	await _test_patrol_station_freed()
	await _test_pinned()
	await _test_exempt_and_slow()
	await _test_traffic_recovers()
	await _test_live_overdue()
	await _test_rammed_by_the_freed()
	_holder.queue_free()
	VoxelBody.async_meshing = true
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers ---------------------------------------------------------------------------------

func _space_with(stations: Array[NpcStation], gates: Array[Gate]) -> FakeSpace:
	var sp := FakeSpace.new()
	sp._stations = stations
	sp._gates = gates
	_holder.add_child(sp)
	return sp


func _gate_at(p: Vector3, yaw := 0.0) -> Gate:
	var g := Gate.new()
	_holder.add_child(g)
	g.global_position = p
	g.rotate_y(yaw)
	return g


func _rock_at(p: Vector3) -> VoxelBody:
	var grid := VoxelGrid.new(9, 9, 9)
	for z in 9:
		for y in 9:
			for x in 9:
				grid.set_at(x, y, z, Blocks.HULL)
	var r := VoxelBody.new()
	_holder.add_child(r)
	r.setup(grid, 1.0, true)
	r.global_position = p
	return r


## A frozen ship at `p` with a pilot of `mode`, plus the flag that tells when it departed.
func _pilot(sp: SystemSpace, mode: int, p: Vector3, gate_in: Gate, seed_value := 9) -> Array:
	var s := Fleet.spawn(sp, Fleet.blueprint("freighter", "shipwrights", 2), 0, "shipwrights", Transform3D(Basis.IDENTITY, p))
	s.freeze = true
	var pilot := NpcPilot.new()
	s.add_child(pilot)
	pilot.arrival_gate = gate_in
	pilot.setup(s, mode, sp, seed_value)
	var gone: Array[float] = [-1.0]
	var clock: Array[float] = [0.0]
	pilot.departed.connect(func(_p: NpcPilot) -> void: gone[0] = clock[0])
	return [s, pilot, gone, clock]


## One think step with the scripted flight model (the ship goes where the pilot's commands say).
func _step(s: Ship, pilot: NpcPilot, clock: Array[float], dt: float, fly := true) -> void:
	clock[0] += dt
	pilot.think(dt)
	if fly and s.cmd_has_target:
		s.global_transform = Transform3D(s.cmd_target, s.global_position)
		s.global_position += -s.cmd_target.z * 60.0 * s.cmd_thrust.z * dt


# --- freed targets -----------------------------------------------------------------------------

func _test_rock_freed() -> void:
	_log.n = 0
	var rock := _rock_at(Vector3(0, 0, 0))
	var gate_a := _gate_at(Vector3(0, 0, 1600))
	var gate_b := _gate_at(Vector3(1800, 0, -200), PI * 0.5)
	var sp := _space_with([], [gate_a, gate_b])
	sp.rocks.append(rock)
	var r := _pilot(sp, NpcPilot.Mode.MINING, Vector3(0, 0, -900), gate_a)
	var s := r[0] as Ship
	var pilot := r[1] as NpcPilot
	var gone := r[2] as Array[float]
	var clock := r[3] as Array[float]
	var dt := 0.1
	var steps := 0
	var d0 := s.global_position.distance_to(rock.global_position)
	while pilot.phase != NpcPilot.Phase.GO_ROCK or s.global_position.distance_to(rock.global_position) > d0 - 150.0:
		_step(s, pilot, clock, dt)
		steps += 1
		if steps > 3000:
			break
	_check("rock: the miner is on its way to the rock", pilot.phase == NpcPilot.Phase.GO_ROCK and pilot.rock == rock, "phase %d steps %d" % [pilot.phase, steps])
	rock.free()
	steps = 0
	while gone[0] < 0.0 and steps < 30000:
		_step(s, pilot, clock, dt)
		steps += 1
	_check("rock freed mid-approach: 0 errors", _log.n == 0, "%d: %s" % [_log.n, str(_log.lines)])
	_check("rock freed mid-approach: the ship departs through a gate", gone[0] >= 0.0 and pilot.phase == NpcPilot.Phase.DONE,
		"phase %d steps %d" % [pilot.phase, steps])
	sp.queue_free()
	await process_frame


func _test_station_freed() -> void:
	_log.n = 0
	var st := NpcStation.new()
	_holder.add_child(st)
	st.global_position = Vector3(0, 0, -1500)
	var gate_a := _gate_at(Vector3(0, 0, 1600))
	var gate_b := _gate_at(Vector3(1800, 0, -200), PI * 0.5)
	var sp := _space_with([st], [gate_a, gate_b])
	var r := _pilot(sp, NpcPilot.Mode.TRADE, gate_a.exit_transform().origin, gate_a)
	var s := r[0] as Ship
	var pilot := r[1] as NpcPilot
	var gone := r[2] as Array[float]
	var clock := r[3] as Array[float]
	var dt := 0.1
	var steps := 0
	while pilot.phase != NpcPilot.Phase.GO_STATION or s.global_position.distance_to(st.global_position) > 2500.0:
		_step(s, pilot, clock, dt)
		steps += 1
		if steps > 3000:
			break
	_check("station: the trader is on its way to the station", pilot.phase == NpcPilot.Phase.GO_STATION and pilot.station == st, "phase %d" % pilot.phase)
	st.free()
	steps = 0
	while gone[0] < 0.0 and steps < 30000:
		_step(s, pilot, clock, dt)
		steps += 1
	_check("station freed mid-approach: 0 errors", _log.n == 0, "%d: %s" % [_log.n, str(_log.lines)])
	_check("station freed mid-approach: the ship departs through a gate", gone[0] >= 0.0 and pilot.phase == NpcPilot.Phase.DONE,
		"phase %d steps %d" % [pilot.phase, steps])
	sp.queue_free()
	await process_frame


## The patrol loop asks for the dock point of its station too.
func _test_patrol_station_freed() -> void:
	_log.n = 0
	var st := NpcStation.new()
	_holder.add_child(st)
	st.global_position = Vector3(0, 0, -800)
	var gate_a := _gate_at(Vector3(0, 0, 1000))
	var sp := _space_with([st], [gate_a])
	var r := _pilot(sp, NpcPilot.Mode.PATROL, Vector3(0, 0, 400), gate_a)
	var s := r[0] as Ship
	var pilot := r[1] as NpcPilot
	var clock := r[3] as Array[float]
	for i in 100:
		_step(s, pilot, clock, 0.1)
	st.free()
	for i in 300:
		_step(s, pilot, clock, 0.1)
	_check("station freed under a patrol: 0 errors", _log.n == 0, "%d: %s" % [_log.n, str(_log.lines)])
	sp.queue_free()
	await process_frame


# --- progress watchdog -------------------------------------------------------------------------

func _test_pinned() -> void:
	_log.n = 0
	var gate_a := _gate_at(Vector3(0, 0, 1600))
	var gate_b := _gate_at(Vector3(1800, 0, -200), PI * 0.5)
	var st := NpcStation.new()
	_holder.add_child(st)
	st.global_position = Vector3(0, 0, -1500)
	var sp := _space_with([st], [gate_a, gate_b])
	var r := _pilot(sp, NpcPilot.Mode.TRADE, Vector3(0, 0, 0), gate_a)
	var s := r[0] as Ship
	var pilot := r[1] as NpcPilot
	var gone := r[2] as Array[float]
	var clock := r[3] as Array[float]
	var dt := 0.1
	var rerouted := -1.0
	var phase0 := pilot.phase
	# Pinned: the ship never moves, whatever the pilot commands.
	while gone[0] < 0.0 and clock[0] < 400.0:
		_step(s, pilot, clock, dt, false)
		if rerouted < 0.0 and pilot.phase == NpcPilot.Phase.GO_GATE:
			rerouted = clock[0]
	print("pinned: phase0 %d, rerouted at %.1f s, departed at %.1f s" % [phase0, rerouted, gone[0]])
	_check("pinned ship: not touched before 120 s", rerouted >= 119.0 and gone[0] >= 119.0, "rerouted %.1f gone %.1f" % [rerouted, gone[0]])
	_check("pinned ship: re-routed to a gate by 121 s", rerouted > 0.0 and rerouted <= 121.0, "rerouted %.1f" % rerouted)
	_check("pinned ship leaves within 150 s", gone[0] > 0.0 and gone[0] <= 150.0, "gone %.1f" % gone[0])
	_check("pinned ship: 0 errors", _log.n == 0, "%d: %s" % [_log.n, str(_log.lines)])
	# The same ship in every mode that flies: ESCAPE (no station, one gate) and a shuttle that is towed (held, not stuck).
	var r2 := _pilot(sp, NpcPilot.Mode.TRADE, Vector3(100, 0, 0), gate_a)
	var s2 := r2[0] as Ship
	var p2 := r2[1] as NpcPilot
	var gone2 := r2[2] as Array[float]
	var clock2 := r2[3] as Array[float]
	p2.begin_escape()
	while gone2[0] < 0.0 and clock2[0] < 400.0:
		_step(s2, p2, clock2, dt, false)
	_check("pinned escape shuttle leaves within 150 s", gone2[0] > 0.0 and gone2[0] <= 150.0, "gone %.1f" % gone2[0])
	var r3 := _pilot(sp, NpcPilot.Mode.TRADE, Vector3(200, 0, 0), gate_a)
	var s3 := r3[0] as Ship
	var p3 := r3[1] as NpcPilot
	var gone3 := r3[2] as Array[float]
	var clock3 := r3[3] as Array[float]
	p3.begin_escape()
	var tower := NpcPilot.new()
	tower.mode = NpcPilot.Mode.RESCUE
	tower.rescue_target = s3
	p3.rescued_by = tower
	while clock3[0] < 400.0:
		_step(s3, p3, clock3, dt, false)
	_check("a shuttle in tow is held, not stuck", gone3[0] < 0.0, "gone %.1f" % gone3[0])
	p3.rescued_by = null
	tower.free()
	_check("pinned: 0 errors with every mode", _log.n == 0, "%d: %s" % [_log.n, str(_log.lines)])
	sp.queue_free()
	await process_frame


func _test_exempt_and_slow() -> void:
	_log.n = 0
	var gate_a := _gate_at(Vector3(0, 0, 1600))
	var st := NpcStation.new()
	_holder.add_child(st)
	st.global_position = Vector3(0, 0, -500)
	var sp := _space_with([st], [gate_a])
	# WAIT is a hold: 400 s at the dock, no watchdog.
	var r := _pilot(sp, NpcPilot.Mode.TRADE, Vector3(0, 0, -400), gate_a)
	var s := r[0] as Ship
	var pilot := r[1] as NpcPilot
	var gone := r[2] as Array[float]
	var clock := r[3] as Array[float]
	pilot.wait_s = 1.0e9
	pilot.phase = NpcPilot.Phase.WAIT
	while clock[0] < 400.0:
		_step(s, pilot, clock, 0.1, false)
	_check("WAIT is exempt: a ship holding at the dock stays", gone[0] < 0.0 and pilot.phase == NpcPilot.Phase.WAIT, "gone %.1f phase %d" % [gone[0], pilot.phase])
	# WORK at the rock too.
	var rock := _rock_at(Vector3(900, 0, 0))
	sp.rocks.append(rock)
	var r2 := _pilot(sp, NpcPilot.Mode.MINING, Vector3(900, 0, -80), gate_a)
	var s2 := r2[0] as Ship
	var p2 := r2[1] as NpcPilot
	var gone2 := r2[2] as Array[float]
	var clock2 := r2[3] as Array[float]
	p2.work_s = 1.0e9
	p2.phase = NpcPilot.Phase.WORK
	while clock2[0] < 400.0:
		_step(s2, p2, clock2, 0.1, false)
	_check("WORK is exempt: a miner at its rock stays", gone2[0] < 0.0 and p2.phase == NpcPilot.Phase.WORK, "gone %.1f phase %d" % [gone2[0], p2.phase])
	# A ship that creeps 0.5 m/s covers 60 m in 120 s: that is progress.
	var r3 := _pilot(sp, NpcPilot.Mode.TRADE, Vector3(0, 0, 0), gate_a)
	var s3 := r3[0] as Ship
	var p3 := r3[1] as NpcPilot
	var gone3 := r3[2] as Array[float]
	var clock3 := r3[3] as Array[float]
	while clock3[0] < 300.0:
		_step(s3, p3, clock3, 0.1, false)
		s3.global_position += Vector3(0.5, 0, 0) * 0.1
	_check("a ship that creeps 0.5 m/s is moving: left alone for 300 s", gone3[0] < 0.0, "gone %.1f phase %d" % [gone3[0], p3.phase])
	_check("exempt and slow: 0 errors", _log.n == 0, "%d: %s" % [_log.n, str(_log.lines)])
	sp.queue_free()
	await process_frame


# --- traffic -----------------------------------------------------------------------------------

func _test_traffic_recovers() -> void:
	_log.n = 0
	var st := NpcStation.new()
	_holder.add_child(st)
	st.global_position = Vector3(0, 0, -900)
	var gate := _gate_at(Vector3(0, 0, 1200))
	var sp := _space_with([st], [gate])
	var def := SystemDef.new()
	def.info = SystemInfo.new()
	def.info.faction = "shipwrights"
	def.info.seed = 77
	def.traffic = {"freighters": 5, "miners": 3, "tugs": 2, "patrols": [{"faction": "shipwrights", "class": "corvette", "count": 2}]}
	var tr := Traffic.new()
	tr.use_worker = false
	_holder.add_child(tr)
	tr.populate(sp, def, GameState.new())
	var cap := Tuning.g().traffic_max
	for i in 40:
		tr._process(1.5)
	_check("traffic: full before the kills", tr.ships().size() == cap, "%d of %d" % [tr.ships().size(), cap])
	var killed := 0
	for s in tr.ships():
		s.alive = false
		killed += 1
	_check("traffic: 6 ships killed", killed == cap and killed == 6, "killed %d cap %d" % [killed, cap])
	var t := 0.0
	var back_at := -1.0
	var min_n := tr.ships().size()
	while t < 400.0:
		tr._process(1.0)
		t += 1.0
		min_n = mini(min_n, tr.ships().size())
		if back_at < 0.0 and tr.ships().size() >= cap:
			back_at = t
	print("traffic: 6 kills, refilled after ", back_at, " s (traffic_respawn_s ", Tuning.g().traffic_respawn_s, ")")
	_check("traffic refills within traffic_respawn_s + 30 s after 6 kills", back_at > 0.0 and back_at <= Tuning.g().traffic_respawn_s + 30.0,
		"back at %.0f s, limit %.0f" % [back_at, Tuning.g().traffic_respawn_s + 30.0])
	_check("traffic: not before traffic_respawn_s", back_at >= Tuning.g().traffic_respawn_s, "back at %.0f s" % back_at)
	_check("traffic: never above the cap", tr.ships().size() <= cap)
	_check("traffic: 0 errors", _log.n == 0, "%d: %s" % [_log.n, str(_log.lines)])
	tr.clear()
	tr.queue_free()
	sp.queue_free()
	await process_frame


# --- live battle -------------------------------------------------------------------------------

func _test_live_overdue() -> void:
	_log.n = 0
	var m := (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(m)
	await physics_frame
	await physics_frame
	var dir := m.director
	var sim := StubSim.new()
	var real := m.state.sim
	sim.galaxy = real.galaxy
	sim.seed = real.seed
	sim.factions = real.factions
	sim.records = real.records
	sim.relations = real.relations
	m.state.sim = sim
	dir.sim = sim
	dir.enabled = true
	var live := FakeLive.new()
	m.live = live
	var cap := Tuning.g().battle_live_max_s
	live.age = cap + 30.0
	dir.guard_live()
	_check("live: a battle inside cap + 60 s is left alone", live.active and sim.back.is_empty(), str(sim.back))
	live.age = cap + 61.0
	dir.guard_live()
	_check("live: a battle older than cap + 60 s goes back off-screen", not live.active and live.handed == 1 and sim.back.size() == 1
		and (sim.back[0]["event"] as int) == 7, str(sim.back))
	dir.guard_live()
	_check("live: handed back once", live.handed == 1 and sim.back.size() == 1)
	# Through the director tick: the check runs by itself.
	live.active = true
	live.age = cap + 100.0
	m.state.world_time += 5.0
	dir._director_tick(0.0)
	_check("live: the director tick runs the check", not live.active and sim.back.size() == 2, str(sim.back))
	# The real LiveBattle: its age is its own clock.
	var real_live := LiveBattle.new()
	_check("live: an idle LiveBattle has age 0", is_zero_approx(real_live.age_s()))
	real_live.free()
	_check("live: 0 errors", _log.n == 0, "%d: %s" % [_log.n, str(_log.lines)])
	m.live = null
	live.free()
	m.queue_free()
	await process_frame
	await process_frame


## The other body of a collision may be gone by the tick that applies it: the own hull is damaged all the same.
func _test_rammed_by_the_freed() -> void:
	var s := Fleet.spawn(_holder, Fleet.blueprint("fighter", "shipwrights", 1), 0, "shipwrights", Transform3D(Basis.IDENTITY, Vector3(0, 500, 0)))
	var other := Node3D.new()
	_holder.add_child(other)
	var solid := 0
	while s.grid.cells[solid] == 0:
		solid += 1
	var at := s.cell_world(solid)
	s._ram_queue.append({"pos": at, "dv": 40.0, "other": other})
	other.free()
	var errors := _log.n
	s._apply_ram()
	_check("rammed by a freed body: 0 errors", _log.n == errors, str(_log.lines))
	_check("rammed by a freed body: the hull takes the damage", s.hp_lost > 0.0, "%.1f" % s.hp_lost)
	s.queue_free()
	await process_frame
