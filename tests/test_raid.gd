extends SceneTree
## Turrets and raids. Run:
## godot --audio-driver Dummy --headless --path . --script tests/test_raid.gd
## Optional: -- --only=turret | raid | ai | balance | calibrate | fit | siege
## calibrate: -- --only=calibrate --turrets=2|4 --pirates=1|2|4 [--runs=3] prints CAL lines (live raid, real time);
## siege: -- --only=siege [--turrets=4] [--faction=cranefolk] [--class=corvette] [--count=3] [--runs=3] a faction siege through
## the director (queue_attack, live, real time) against the big test station; prints CAL siege lines (docs/plan-faction-sim.md F2).
## fit: grid-searches the sim_* knobs against RaidSim.CALIBRATION and prints FIT lines.

const DT := 1.0 / 60.0
const DEFENCE_RUNS := 5

var _failed := 0
var _holder: Node3D


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


## --mounts: the two turrets are stamped TURRET modules with a MountSystem (barrels aim, fire waits for alignment).
var _mounts := false


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run()


func _run() -> void:
	await process_frame
	InputSetup.install()
	VoxelBody.async_meshing = false
	_new_holder()
	var only := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--only="):
			only = a.substr(7)
		elif a == "--mounts":
			_mounts = true
		elif a.begins_with("--tdps="):
			Tuning.g().turret_dps = a.substr(7).to_float()
		elif a.begins_with("--pscale="):
			Tuning.g().pirate_dmg_scale = a.substr(9).to_float()
	if only == "" or only == "turret":
		await _test_turrets()
	if only == "" or only == "raid":
		await _test_director()
	if only == "" or only == "ai":
		await _test_pirate_target()
	if only == "defence":
		await _test_defence()
	if only == "wave":
		await _wave_run()
	if only == "balance":
		await _balance()
	if only == "calibrate":
		await _calibrate()
	if only == "fit":
		_fit()
	if only == "siege":
		await _siege()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _new_holder() -> void:
	if _holder != null:
		_holder.queue_free()
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder


func _clear() -> void:
	for nn: Node in _holder.get_children():
		nn.queue_free()
	await physics_frame
	await physics_frame


## A plain static body with a CORE anchor and TURRET cells (what the real Station will be).
## 9x5x9 hull block, core in the middle of the lower layer, turrets on top at two opposite corners.
func make_station(pos := Vector3.ZERO) -> VoxelBody:
	var g := VoxelGrid.new(9, 5, 9)
	for z in 9:
		for y in 4:
			for x in 9:
				g.set_at(x, y, z, Blocks.S_HULL)
	g.set_at(4, 1, 4, Blocks.CORE)
	g.set_at(1, 4, 1, Blocks.TURRET)
	g.set_at(7, 4, 7, Blocks.TURRET)
	var b := VoxelBody.new()
	_holder.add_child(b)
	b.global_position = pos
	b.setup(g, 1.0, true)
	b.anchor = g.first_of(Blocks.CORE)
	b.reset_physics_interpolation()
	return b


func make_pirate(pos: Vector3) -> Ship:
	var s := Ship.new()
	_holder.add_child(s)
	s.setup_ship(Blueprints.pirate(), 1)
	s.global_transform = Transform3D(Basis.IDENTITY, pos)
	s.mode = Ship.Mode.COMBAT
	s.reset_physics_interpolation()
	return s


func make_player(pos: Vector3) -> Ship:
	var s := Ship.new()
	_holder.add_child(s)
	s.setup_ship(Blueprints.player(), 0)
	s.global_transform = Transform3D(Basis.IDENTITY, pos)
	s.reset_physics_interpolation()
	return s


func make_turrets(body: VoxelBody) -> TurretSystem:
	var ts := TurretSystem.new()
	ts.owner_body = body
	ts.team = 0
	body.add_child(ts)
	if _mounts:
		MountSystem.attach(body)
		ts.rescan()
		print("MOUNTS turret mounts on body: ", body.mounts.count("turret"))
	return ts


func _run_ticks(seconds: float) -> void:
	for i in int(seconds / DT):
		await physics_frame


func _test_turrets() -> void:
	# Two turrets are found.
	var st := make_station()
	var ts := make_turrets(st)
	await physics_frame
	_check("turret scan finds both TURRET cells", ts.turret_count() == 2, str(ts.turret_count()))

	# Hits a hostile in range, in line of sight.
	var p := make_pirate(Vector3(0, 0, -200))
	p.can_sleep = false
	await _run_ticks(2.0)
	_check("turret damages a hostile ship in range", p.hull_fraction() < 0.95, "hull %.3f" % p.hull_fraction())
	_check("turret exposes beams in Ship.beams format", ts.beams.size() > 0 and ts.beams[0].has("from") and ts.beams[0].has("to") and ts.beams[0].has("hit"), str(ts.beams))
	await _clear()

	# Ignores team 0.
	st = make_station()
	ts = make_turrets(st)
	var pl := make_player(Vector3(0, 0, -200))
	await _run_ticks(2.0)
	_check("turret ignores a friendly (team 0) ship", pl.hull_fraction() > 0.999 and ts.beams.is_empty(), "hull %.3f beams %d" % [pl.hull_fraction(), ts.beams.size()])
	await _clear()

	# Out of range.
	st = make_station()
	ts = make_turrets(st)
	p = make_pirate(Vector3(0, 0, -(Tuning.g().turret_range + 60.0)))
	await _run_ticks(2.0)
	_check("turret does not fire beyond turret_range", p.hull_fraction() > 0.999, "hull %.3f" % p.hull_fraction())
	await _clear()

	# Nearest of two.
	st = make_station()
	ts = make_turrets(st)
	var far := make_pirate(Vector3(120, 0, -240))
	var near := make_pirate(Vector3(-100, 0, -120))
	await _run_ticks(1.5)
	_check("turret picks the nearest hostile", near.hull_fraction() < 0.995 and far.hull_fraction() > 0.999, "near %.3f far %.3f" % [near.hull_fraction(), far.hull_fraction()])
	await _clear()

	# Line of sight: a rock between station and pirate takes the shot, the pirate stays untouched.
	st = make_station()
	ts = make_turrets(st)
	var rg := VoxelGrid.new(20, 20, 20)
	for z in 20:
		for y in 20:
			for x in 20:
				rg.set_at(x, y, z, Blocks.ROCK)
	var rock := VoxelBody.new()
	_holder.add_child(rock)
	rock.global_position = Vector3(0, 0, -100)
	rock.setup(rg, 1.0, true)
	p = make_pirate(Vector3(0, 0, -220))
	await _run_ticks(2.0)
	_check("turret needs line of sight (rock in between)", p.hull_fraction() > 0.999, "hull %.3f" % p.hull_fraction())
	_check("turret does not carve the rock", rg.count == 20 * 20 * 20, "count %d" % rg.count)
	await _clear()

	# Rescan after a turret is destroyed.
	st = make_station()
	ts = make_turrets(st)
	await physics_frame
	var tpos := st.to_global(ts.turrets_local[0])
	st.damage_sphere(tpos - Vector3(0, 0.5, 0), 1.0, 5000.0, 1.0, 1.0, null)
	await _run_ticks(0.3)
	_check("turret count drops when a turret block is destroyed", ts.turret_count() == 1, str(ts.turret_count()))
	await _clear()


func _make_director(st: VoxelBody, pl: Ship) -> RaidDirector:
	var d := RaidDirector.new()
	d.station = st
	d.player = pl
	d.world = _holder
	root.add_child(d)
	# Short times so the sequence runs in a few ticks.
	d.first_time = 0.5
	d.interval = 0.5
	d.warn_time = 0.5
	d.time_left = 0.5
	return d


func _test_director() -> void:
	var t := Tuning.g()
	var sizes: Array[int] = []
	var expect: Array[int] = []
	for i: int in [0, 1, 2, 3, 6, 9, 30]:
		sizes.append(RaidDirector.wave_size(i))
		expect.append(mini(1 + int(float(i) * t.raid_growth), t.raid_max_size))
	_check("wave size follows 1 + i * growth, capped", sizes == expect and sizes[0] == 1 and sizes[-1] == t.raid_max_size and sizes[4] > sizes[0], str(sizes))
	var st := make_station()
	var pl := make_player(Vector3(0, 0, 400))
	var d := _make_director(st, pl)
	var warned: Array[int] = []
	var spawned: Array[int] = []
	var cleared: Array[int] = []
	var lost := [false]
	d.warning_started.connect(func(i: int, n: int, _s: float) -> void: warned.append(n))
	d.wave_spawned.connect(func(_i: int, ships: Array[Ship]) -> void: spawned.append(ships.size()))
	d.wave_cleared.connect(func(i: int) -> void: cleared.append(i))
	d.station_lost.connect(func() -> void: lost[0] = true)
	_check("director starts calm", d.phase == RaidDirector.Phase.CALM and d.raid_index == 0, "")
	await _run_ticks(0.3)
	_check("still calm before the first raid", d.phase == RaidDirector.Phase.CALM and warned.is_empty(), "")
	await _run_ticks(0.4)
	_check("calm -> warning", d.phase == RaidDirector.Phase.WARNING and warned == [1], str(warned))
	await _run_ticks(0.7)
	_check("warning -> wave spawns", d.phase == RaidDirector.Phase.WAVE and spawned == [1], str(spawned))
	var rs := d.raiders()
	var dist := rs[0].global_position.distance_to(st.global_position) if rs.size() > 0 else -1.0
	_check("wave spawns ~spawn_dist from the station", absf(dist - Tuning.g().raid_spawn_dist) < 5.0, "dist %.1f" % dist)
	var ai := d.ai_of(rs[0])
	_check("raider's AI targets the station", ai != null and ai.target == st and ai.player == pl, "")
	# Kill the wave: the director goes back to calm and counts on.
	for s in rs:
		s.alive = false
	await _run_ticks(0.3)
	_check("wave cleared is reported", cleared == [0], str(cleared))
	await _run_ticks(Tuning.g().raid_end_delay + 0.2)
	_check("wave over -> next calm, raid index +1", d.phase == RaidDirector.Phase.CALM and d.raid_index == 1, "phase %d idx %d" % [d.phase, d.raid_index])
	# Raids 1 and 2: sizes from the formula.
	for k in 2:
		await _run_ticks(1.4)
		for s in d.raiders():
			s.alive = false
		await _run_ticks(Tuning.g().raid_end_delay + 0.4)
	_check("waves spawn the formula's size", spawned == [RaidDirector.wave_size(0), RaidDirector.wave_size(1), RaidDirector.wave_size(2)], str(spawned))
	# Station loss.
	await _run_ticks(1.4)
	st.damage_sphere(st.cell_world(st.anchor), 2.0, 5000.0, 1.0, 1.0, null)
	await _run_ticks(0.3)
	_check("station loss is detected (anchor destroyed)", d.phase == RaidDirector.Phase.LOST and (lost[0] as bool), "phase %d" % d.phase)
	d.queue_free()
	await _clear()
	# A station that leaves the tree counts as gone as well.
	st = make_station()
	d = _make_director(st, null)
	lost[0] = false
	d.station_lost.connect(func() -> void: lost[0] = true)
	st.get_parent().remove_child(st)
	await _run_ticks(0.1)
	_check("station loss is detected (left the tree)", lost[0] as bool, "")
	st.free()
	d.queue_free()
	await _clear()


func _test_pirate_target() -> void:
	var st := make_station()
	var pl := make_player(Vector3(0, 0, 900))
	var p := make_pirate(Vector3(0, 40, -420))
	p.can_sleep = false
	p.global_transform = Transform3D(Basis.looking_at(st.global_position - p.global_position, Vector3.UP), p.global_position)
	var ai := PirateAI.new()
	_holder.add_child(ai)
	ai.ship = p
	ai.target = st
	ai.player = pl
	ai.aggressive = true
	ai.home = p.global_position
	var hit_station := 0.0
	for i in int(25.0 / DT):
		await physics_frame
		for bm in p.beams:
			if (bm["hit"] as bool) and bm.get("target") == st:
				hit_station += DT
				break
	_check("pirate attacks the station by default", ai.current == st and hit_station > 1.0, "current %s beam on station %.1fs" % [str(ai.current), hit_station])
	_check("pirate ignores a distant player", ai.current != pl, "")
	# Provoked: the player hit it.
	p.last_hit_by = pl
	await _run_ticks(0.3)
	_check("pirate turns on the player when provoked", ai.current == pl and ai.provoked, str(ai.current))
	await _clear()

	# Proximity: player close to the pirate while it is in combat range.
	st = make_station()
	p = make_pirate(Vector3(0, 0, -300))
	pl = make_player(Vector3(0, 0, -300 + Tuning.g().raid_player_aggro_dist * 0.6))
	p.can_sleep = false
	ai = PirateAI.new()
	_holder.add_child(ai)
	ai.ship = p
	ai.target = st
	ai.player = pl
	ai.aggressive = true
	ai.home = p.global_position
	await _run_ticks(0.3)
	_check("pirate turns on a player that comes close", ai.current == pl and not ai.provoked, str(ai.current))
	pl.global_position = Vector3(0, 0, 900)
	pl.linear_velocity = Vector3.ZERO
	await _run_ticks(0.5)
	_check("pirate returns to the station when the player leaves", ai.current == st, str(ai.current))
	await _clear()

	# Station gone: no target left, the pirate idles.
	st = make_station()
	p = make_pirate(Vector3(0, 0, -300))
	ai = PirateAI.new()
	_holder.add_child(ai)
	ai.ship = p
	ai.target = st
	ai.aggressive = true
	ai.home = p.global_position
	await _run_ticks(0.2)
	st.damage_sphere(st.cell_world(st.anchor), 2.0, 5000.0, 1.0, 1.0, null)
	await _run_ticks(0.3)
	_check("pirate has no target once the station core is gone", ai.current == null and ai.state == PirateAI.State.IDLE, "state %d" % ai.state)
	await _clear()


## Same layout as main's TEMP station (15x7x15, core in the middle, turrets on two top corners).
func make_big_station(pos := Vector3.ZERO) -> VoxelBody:
	var g := VoxelGrid.new(15, 7, 15)
	for z in 15:
		for y in 6:
			for x in 15:
				g.set_at(x, y, z, Blocks.S_HULL)
	g.set_at(7, 3, 7, Blocks.CORE)
	if _mounts:
		# Real modules: 3x1x3 turret sockets on the roof, drawn and aimed by a MountSystem (see make_turrets).
		Modules.stamp(g, Vector3i(2, 6, 2), Blocks.TURRET, 0)
		Modules.stamp(g, Vector3i(12, 6, 12), Blocks.TURRET, 0)
	else:
		g.set_at(1, 6, 1, Blocks.TURRET)
		g.set_at(13, 6, 13, Blocks.TURRET)
	var b := VoxelBody.new()
	_holder.add_child(b)
	b.global_position = pos
	b.setup(g, 1.0, true)
	b.anchor = g.first_of(Blocks.CORE)
	b.reset_physics_interpolation()
	return b


func _attack_ai(st: VoxelBody, p: Ship, pl: Ship) -> PirateAI:
	var ai := PirateAI.new()
	_holder.add_child(ai)
	ai.ship = p
	ai.target = st
	ai.player = pl
	ai.aggressive = true
	ai.home = p.global_position
	p.global_transform = Transform3D(Basis.looking_at(st.global_position - p.global_position, Vector3.UP), p.global_position)
	return ai


func _turret_cells(st: VoxelBody) -> int:
	return st.grid.count_of(Blocks.TURRET)


## Two turrets against one attacking pirate (AI, from 500 m), and the same pirate against an
## undefended station. Slow (about 1.5 min): run with --only=defence.
func _test_defence() -> void:
	for seed_i in DEFENCE_RUNS:
		var st := make_big_station()
		make_turrets(st)
		var p := make_pirate(Vector3(float(seed_i) * 60.0 - 120.0, 30, -500))
		_attack_ai(st, p, null)
		var ttk := -1.0
		var t_in := -1.0
		for i in int(60.0 / DT):
			await physics_frame
			if t_in < 0.0 and is_instance_valid(p) and p.global_position.distance_to(st.global_position) <= Tuning.g().turret_range:
				t_in = float(i) * DT
			if not is_instance_valid(p) or not p.alive:
				ttk = float(i) * DT - t_in
				break
		var core_ok := st.grid.cells[st.anchor] != 0
		print("DEFENCE run %d: pirate broken %.1f s after entering turret range, turrets left %d, station hp lost %.0f" % [seed_i, ttk, _turret_cells(st), st.hp_lost])
		_check("two turrets break an attacking pirate in 8-45 s (run %d)" % seed_i, ttk >= 8.0 and ttk <= 45.0, "ttk %.1f" % ttk)
		_check("station core and both turrets survive one pirate (run %d)" % seed_i, core_ok and _turret_cells(st) == 2, "turrets %d" % _turret_cells(st))
		await _clear()
	var st2 := make_big_station()
	var p2 := make_pirate(Vector3(-40.0, 30, -400))
	_attack_ai(st2, p2, null)
	var t0 := _turret_cells(st2)
	var t_turret := -1.0
	for i in int(120.0 / DT):
		await physics_frame
		if _turret_cells(st2) < t0:
			t_turret = float(i) * DT
			break
	print("DEFENCE undefended: first turret down at %.1f s (-1: not within 120 s)" % t_turret)
	# Depends on how exposed the turret block is to the approach angle (measured 9-44 s): a sanity bound only.
	_check("an undefended turret does not fall at once (>4 s)", t_turret < 0.0 or t_turret > 4.0, "t %.1f" % t_turret)
	await _clear()


## One whole raid through the director against the two-turret station: --only=wave --raid=N
## (raid index N: 1 + N/2 pirates, at most 4). Prints WAVE lines.
func _wave_run() -> void:
	var idx := 0
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--raid="):
			idx = a.substr(7).to_int()
	var st := make_big_station()
	if OS.get_cmdline_user_args().has("--turrets=4"):
		# Two more turret blocks on the other top corners (the cells were hull): set via the grid, then the system scans them.
		st.grid.set_at(13, 6, 1, Blocks.TURRET)
		st.grid.set_at(1, 6, 13, Blocks.TURRET)
	make_turrets(st)
	var d := RaidDirector.new()
	d.station = st
	d.player = null
	d.world = _holder
	root.add_child(d)
	d.first_time = 0.1
	d.warn_time = 0.1
	d.time_left = 0.1
	d.raid_index = idx
	var turrets0 := _turret_cells(st)
	var n := RaidDirector.wave_size(idx)
	var t_clear := -1.0
	var started := false
	var t_start := 0.0
	var lost := false
	for i in int(150.0 / DT):
		await physics_frame
		if not started and d.phase == RaidDirector.Phase.WAVE:
			started = true
			t_start = float(i) * DT
		if d.phase == RaidDirector.Phase.LOST:
			lost = true
			break
		if started and d.raiders().is_empty():
			t_clear = float(i) * DT - t_start
			break
	print("WAVE raid %d (%d pirates): cleared after %.1f s (-1: not within 150 s), station lost %s, turrets %d of %d, station hp lost %.0f, raiders left %d" % [idx, n, t_clear, str(lost), _turret_cells(st), turrets0, st.hp_lost, d.raiders().size()])
	d.queue_free()
	await _clear()


## Numbers for docs/decisions.md. Prints BALANCE lines.
func _balance() -> void:
	var t := Tuning.g()
	var _only_a := OS.get_cmdline_user_args().has("--a-only")
	print("BALANCE knobs turret_dps=%.0f pirate_dmg_scale=%.2f combat_dps=%.0f" % [t.turret_dps, t.pirate_dmg_scale, t.combat_dps])
	var args := OS.get_cmdline_user_args()
	var only_b := args.has("--b-only")
	var only_c := args.has("--c-only")
	# A: two turrets against one pirate held still at 150 m (pure beam time).
	for dist: float in ([] if (only_b or only_c) else [150.0, 300.0]):
		var st := make_big_station()
		make_turrets(st)
		var p := make_pirate(Vector3(0, 10, -dist))
		p.freeze = true
		var ttk := -1.0
		for i in int(90.0 / DT):
			await physics_frame
			if not is_instance_valid(p) or not p.alive:
				ttk = float(i) * DT
				break
		print("BALANCE A still pirate at %.0f m: two turrets break it in %.1f s" % [dist, ttk])
		await _clear()
	if _only_a:
		return
	# B: the same pirate flying its attack AI from 500 m, two turrets.
	for seed_i in (2 if not only_c else 0):
		var st := make_big_station()
		make_turrets(st)
		var p := make_pirate(Vector3(seed_i * 80.0 - 40.0, 30, -500))
		var ai := _attack_ai(st, p, null)
		var ttk := -1.0
		var in_range_t := -1.0
		var turrets0 := _turret_cells(st)
		var core_ok := true
		for i in int(90.0 / DT):
			await physics_frame
			if in_range_t < 0.0 and is_instance_valid(p) and p.global_position.distance_to(st.global_position) <= t.turret_range:
				in_range_t = float(i) * DT
			if i % 300 == 0 and is_instance_valid(p) and args.has("--trace"):
				var tb: Array[Node] = st.get_children()
				var ts_n := 0
				var blk := ""
				for ch in tb:
					if ch is TurretSystem:
						ts_n = (ch as TurretSystem).beams.size()
						var lb := (ch as TurretSystem).last_block
						blk = "%s/%s" % [str(lb), str((lb as VoxelBody).source_body) if lb is VoxelBody else ""]
				print("TRACE t=%d pirate_dist=%.0f hull=%.2f alive=%s state=%d lasers=%d turret_beams=%d turrets=%d thr=%d block=%s" % [i / 60, p.global_position.distance_to(st.global_position), p.hull_fraction(), str(p.alive), ai.state, p.lasers_local.size(), ts_n, _turret_cells(st), p.n_thrusters, blk])
			if not is_instance_valid(p) or not p.alive:
				ttk = float(i) * DT
				break
		core_ok = st.grid.cells[st.anchor] != 0
		print("BALANCE B AI pirate (run %d): killed at %.1f s (entered turret range at %.1f s, fight %.1f s); station hp lost %.0f, turrets %d of %d, core ok %s, pirate state %d" % [seed_i, ttk, in_range_t, ttk - in_range_t, st.hp_lost, _turret_cells(st), turrets0, str(core_ok), ai.state])
		await _clear()
	# C: the pirate alone against the station (no turrets): time to burn out one turret, and the core.
	for seed_i in (1 if not only_b else 0):
		var st := make_big_station()
		var p := make_pirate(Vector3(seed_i * 80.0 - 40.0, 30, -400))
		var ai := _attack_ai(st, p, null)
		var t_turret := -1.0
		var t_core := -1.0
		var turrets0 := _turret_cells(st)
		for i in int(150.0 / DT):
			await physics_frame
			if t_turret < 0.0 and _turret_cells(st) < turrets0:
				t_turret = float(i) * DT
			if st.grid.cells[st.anchor] == 0:
				t_core = float(i) * DT
				break
		print("BALANCE C undefended station (run %d): first turret down at %.1f s, core down at %.1f s (-1 = not within 150 s; station hp lost %.0f, turrets %d of %d, pirate state %d)" % [seed_i, t_turret, t_core, st.hp_lost, _turret_cells(st), turrets0, ai.state])
		await _clear()


## One live raid of `pirates` ships against the big test station with 2 or 4 turrets, no player. Returns
## {"win", "turrets_left", "core_lost", "seconds"}.
func _calibration_case(n_turrets: int, pirates: int) -> Dictionary:
	var idx := -1
	for i in 60:
		if RaidDirector.wave_size(i) == pirates:
			idx = i
			break
	if idx < 0:
		print("CAL no raid index gives a wave of ", pirates)
		return {}
	var st := make_big_station()
	if n_turrets == 4:
		st.grid.set_at(13, 6, 1, Blocks.TURRET)
		st.grid.set_at(1, 6, 13, Blocks.TURRET)
	make_turrets(st)
	var d := RaidDirector.new()
	d.station = st
	d.player = null
	d.world = _holder
	root.add_child(d)
	d.first_time = 0.1
	d.warn_time = 0.1
	d.time_left = 0.1
	d.raid_index = idx
	var started := false
	var t_start := 0.0
	var lost := false
	var t_clear := -1.0
	for i in int(240.0 / DT):
		await physics_frame
		if not started and d.phase == RaidDirector.Phase.WAVE:
			started = true
			t_start = float(i) * DT
		if d.phase == RaidDirector.Phase.LOST:
			lost = true
			break
		if started and d.raiders().is_empty():
			t_clear = float(i) * DT - t_start
			break
	var left := _turret_cells(st)
	var raiders := d.raiders().size()
	d.queue_free()
	await _clear()
	return {"win": t_clear >= 0.0 and not lost, "turrets_left": left, "core_lost": lost, "seconds": t_clear,
			"raiders_left": raiders}


func _calibrate() -> void:
	var nt := 2
	var np := 1
	var runs := 3
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--turrets="):
			nt = a.substr(10).to_int()
		elif a.begins_with("--pirates="):
			np = a.substr(10).to_int()
		elif a.begins_with("--runs="):
			runs = a.substr(7).to_int()
	for r in runs:
		var c := await _calibration_case(nt, np)
		if c.is_empty():
			continue
		print("CAL turrets=%d pirates=%d run=%d win=%s turrets_left=%d core_lost=%s seconds=%.1f raiders_left=%d" % [
				nt, np, r, str(c["win"]), c["turrets_left"], str(c["core_lost"]), c["seconds"], c["raiders_left"]])


## One live siege of `count` ships of `cls` (`faction`) through the director's queue against the big test station
## with 2 or 4 turrets, no player. Returns {"win", "turrets_left", "core_lost", "seconds", "ships_left", "event"}.
func _siege_case(n_turrets: int, faction: String, cls: String, count: int) -> Dictionary:
	var st := make_big_station()
	if n_turrets == 4:
		st.grid.set_at(13, 6, 1, Blocks.TURRET)
		st.grid.set_at(1, 6, 13, Blocks.TURRET)
	make_turrets(st)
	var t := Tuning.g()
	var old_gap := t.siege_gap_s
	t.siege_gap_s = 1.0
	var d := RaidDirector.new()
	d.station = st
	d.player = null
	d.world = _holder
	root.add_child(d)
	d.first_time = 100000.0
	d.time_left = 100000.0
	d.warn_time = 0.1
	var done: Array[Dictionary] = []
	d.attack_resolved.connect(func(_id: int, r: Dictionary) -> void: done.append(r))
	var attack := {"event": 1, "kind": "siege", "faction": faction, "level": 0, "force": {cls: count},
		"groups": [ClassPower.group(cls, faction, count)],
		"opts": {"core_immune": true, "steal": false, "siege_s": 90.0, "max_s": 240.0}, "spawn_from": Vector3.ZERO, "seed": 3}
	var queued := d.queue_attack(attack)
	var started := false
	var t_start := 0.0
	var res := {}
	for i in int(240.0 / DT):
		await physics_frame
		if not started and d.attack_phase == RaidDirector.AttackPhase.WAVE:
			started = true
			t_start = float(i) * DT
		if not done.is_empty():
			res = done[0]
			res["seconds"] = float(i) * DT - t_start
			break
	var left := d.attack_ships().size()
	var turrets_left := _turret_cells(st)
	var raid_untouched := d.raid_index == 0 and d.time_left == 100000.0
	d.queue_free()
	t.siege_gap_s = old_gap
	await _clear()
	_check("siege: queued, started, ended with a result, pirate clock untouched", queued and started and not res.is_empty() and raid_untouched,
			"queued %s started %s result %s untouched %s" % [str(queued), str(started), str(not res.is_empty()), str(raid_untouched)])
	if res.is_empty():
		return {"win": false, "turrets_left": turrets_left, "core_lost": false, "seconds": -1.0, "ships_left": left}
	return {"win": res["win"] as bool, "turrets_left": turrets_left, "core_lost": res["core_lost"] as bool, "seconds": res["seconds"] as float,
			"ships_left": res.get("ships_left", left) as int}


func _siege() -> void:
	var nt := 4
	var faction := "cranefolk"
	var cls := "corvette"
	var count := 3
	var runs := 3
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--turrets="):
			nt = a.substr(10).to_int()
		elif a.begins_with("--faction="):
			faction = a.substr(10)
		elif a.begins_with("--class="):
			cls = a.substr(8)
		elif a.begins_with("--count="):
			count = a.substr(8).to_int()
		elif a.begins_with("--runs="):
			runs = a.substr(7).to_int()
	for r in runs:
		var c := await _siege_case(nt, faction, cls, count)
		print("CAL siege faction=%s class=%s count=%d turrets=%d run=%d win=%s turrets_left=%d core_lost=%s seconds=%.1f ships_left=%d" % [
				faction, cls, count, nt, r, str(c["win"]), c["turrets_left"], str(c["core_lost"]), c["seconds"], c["ships_left"]])
	var def := {"turrets": nt, "unprotected_share": 1.0}
	var atk: Array[Dictionary] = [ClassPower.group(cls, faction, count)]
	var m := RaidSim.resolve_battle(def, atk, {"core_immune": true, "steal": false, "siege_s": 90.0, "max_s": 240})
	print("CAL siege model: win=%s turrets_left=%d core_lost=%s seconds=%.0f attackers_left=%s" % [str(m["win"]), m["turrets_left"], str(m["core_lost"]), m["seconds"], str(m["attackers_left"])])


## Grid search of the sim_* knobs against RaidSim.CALIBRATION (see raid_sim.gd). Prints the best rows.
func _fit() -> void:
	var st := make_big_station()
	var cases: Array[Dictionary] = []
	var skip := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--skip="):
			skip = a.substr(7)
	for c in RaidSim.CALIBRATION:
		if skip == "" or not skip.split(",").has("%dx%d" % [c["turrets"], c["pirates"]]):
			cases.append(c)
	if cases.is_empty():
		print("FIT RaidSim.CALIBRATION is empty")
		_failed += 1
		return
	var t := Tuning.g()
	var best := 1.0e9
	var best_vals := {}
	var base_def := RaidSim.defence_of(st)
	for php: float in [800.0, 1200.0, 1600.0, 2000.0, 2400.0, 3000.0, 3600.0, 4500.0]:
		for pdps: float in [20.0, 30.0, 40.0, 50.0, 60.0, 75.0, 90.0]:
			for thp: float in [400.0, 600.0, 900.0, 1300.0, 1800.0, 2500.0]:
				for eff: float in [0.4, 0.6, 0.8, 1.0, 1.2]:
					for stag: float in [3.0, 6.0, 10.0, 15.0]:
						for chp: float in [3000.0, 6000.0, 10000.0]:
							for siege: float in [60.0, 90.0, 150.0]:
								for fexp: float in [0.3, 0.5, 0.7, 0.85, 1.0]:
									t.sim_focus_exp = fexp
									t.sim_pirate_hp = php
									t.sim_pirate_dps = pdps
									t.sim_turret_hp = thp
									t.sim_turret_eff = eff
									t.sim_stagger_s = stag
									t.sim_core_hp = chp
									t.sim_siege_s = siege
									var cost := _fit_cost(base_def, cases)
									# Ties go to the set nearest (log scale) to the start values: no edge-of-grid fits.
									cost += 0.001 * (absf(log(php / 1600.0)) + absf(log(pdps / 40.0)) + absf(log(thp / 900.0))
											+ absf(log(eff / 0.8)) + absf(log(stag / 6.0)) + absf(log(chp / 6000.0))
											+ absf(log(siege / 90.0)) + absf(log(fexp)))
									if cost < best:
										best = cost
										best_vals = {"sim_pirate_hp": php, "sim_pirate_dps": pdps, "sim_turret_hp": thp,
												"sim_turret_eff": eff, "sim_stagger_s": stag, "sim_core_hp": chp,
												"sim_siege_s": siege, "focus_exp": fexp}
	print("FIT best cost %.2f %s" % [best, str(best_vals)])
	t.sim_pirate_hp = best_vals["sim_pirate_hp"]
	t.sim_pirate_dps = best_vals["sim_pirate_dps"]
	t.sim_turret_hp = best_vals["sim_turret_hp"]
	t.sim_turret_eff = best_vals["sim_turret_eff"]
	t.sim_stagger_s = best_vals["sim_stagger_s"]
	t.sim_core_hp = best_vals["sim_core_hp"]
	t.sim_siege_s = best_vals["sim_siege_s"]
	t.sim_focus_exp = best_vals["focus_exp"]
	for c in cases:
		var def := RaidSim.defence_of(st)
		def["turrets"] = c["turrets"]
		var r := RaidSim.resolve(def, c["pirates"] as int, 0)
		print("FIT turrets=%d pirates=%d live win=%s left=%d core_lost=%s | sim win=%s left=%d core_lost=%s" % [
				c["turrets"], c["pirates"], str(c["win"]), c["turrets_left"], str(c["core_lost"]),
				str(r["win"]), (c["turrets"] as int) - (r["turrets_lost"] as int), str(r["core_lost"])])


## Mismatch of the model against the live table: 100 per wrong win/lose, 100 per wrong core loss, 10 per turret
## off beyond one, 1 per turret off.
func _fit_cost(base_def: Dictionary, cases: Array[Dictionary]) -> float:
	var cost := 0.0
	for c in cases:
		var def := base_def.duplicate()
		def["turrets"] = c["turrets"]
		var r := RaidSim.resolve(def, c["pirates"] as int, 0)
		if (r["win"] as bool) != (c["win"] as bool):
			cost += 100.0
		if (r["core_lost"] as bool) != (c["core_lost"] as bool):
			cost += 100.0
		var off := absi(((c["turrets"] as int) - (r["turrets_lost"] as int)) - (c["turrets_left"] as int))
		cost += float(off) + (10.0 * float(off - 1) if off > 1 else 0.0)
	return cost
