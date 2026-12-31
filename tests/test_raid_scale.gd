extends SceneTree
## P7 (plan Builder 1): raids grow with game time and base worth. Budget, class mix, grace, warning, live wave and away
## resolution agree. Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_raid_scale.gd
## Default: the fast checks. Measurements (live raids, LAPTOP only, minutes): -- --only=live [--case=starter|mid|rich] [--runs=10]
## prints SCALE lines and checks the done-when of row P7 (starter 4 turrets, repaired between raids as a player does: of the planned
## first 3 raids per run at least 90 % won, raids a lost station never reached count as lost; mid base after 2 h: won at least 7 of 10
## and turrets lost in at least 5 of 10; rich under-defended: median of at least 30 blocks lost). Options: --runs=N --first=K (seed
## offset, to split a long measurement over processes) --repair=0 (no repair: the old no-repair measurement).

const DT := 1.0 / 60.0
const HOUR := 3600.0

var _failed := 0
var _holder: Node3D
var _args: Array[String] = []


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run()


func _run() -> void:
	await process_frame
	InputSetup.install()
	VoxelBody.async_meshing = false
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder
	_args.assign(OS.get_cmdline_user_args())
	var only := ""
	for a in _args:
		if a.begins_with("--only="):
			only = a.substr(7)
	if only == "" or only == "fast":
		_test_budget()
		_test_plan()
		_test_worth()
		await _test_director()
		await _test_away()
	if only == "live":
		await _live()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _clear() -> void:
	for nn: Node in _holder.get_children():
		nn.queue_free()
	await physics_frame
	await physics_frame


func _arg(key: String, default: String) -> String:
	for a in _args:
		if a.begins_with("--%s=" % key):
			return a.substr(key.length() + 3)
	return default


# --- stations -----------------------------------------------------------------------------------------------

## A base of `w` x `h` x `w` hull cells (the top layer is the roof) with the core in the middle and `turrets` TURRET cells
## on the roof (corners first, then edge middles). `armor`: the outer shell is ARMOR (3 steel a cell) instead of S_HULL.
func make_base(turrets: int, w: int, h: int, armor := false) -> VoxelBody:
	var g := VoxelGrid.new(w, h + 1, w)
	for z in w:
		for y in h:
			for x in w:
				var shell := x == 0 or z == 0 or x == w - 1 or z == w - 1 or y == 0 or y == h - 1
				g.set_at(x, y, z, Blocks.ARMOR if (armor and shell) else Blocks.S_HULL)
	g.set_at(w / 2, h / 2, w / 2, Blocks.CORE)
	var m := w / 2
	var spots: Array[Vector2i] = [Vector2i(1, 1), Vector2i(w - 2, w - 2), Vector2i(w - 2, 1), Vector2i(1, w - 2),
			Vector2i(m, 1), Vector2i(m, w - 2), Vector2i(1, m), Vector2i(w - 2, m)]
	for i in mini(turrets, spots.size()):
		g.set_at(spots[i].x, h, spots[i].y, Blocks.TURRET)
	var b := VoxelBody.new()
	_holder.add_child(b)
	b.setup(g, 1.0, true)
	b.anchor = g.first_of(Blocks.CORE)
	b.reset_physics_interpolation()
	return b


func _director(st: VoxelBody, game_time: float) -> RaidDirector:
	var d := RaidDirector.new()
	d.station = st
	d.world = _holder
	root.add_child(d)
	d.first_time = 0.1
	d.interval = 0.3
	d.warn_time = 0.1
	d.time_left = 0.1
	d.time_base = game_time
	return d


# --- fast checks --------------------------------------------------------------------------------------------

func _test_budget() -> void:
	var t := Tuning.g()
	var rich := 400000.0
	_check("budget: a new game stays at the grace budget however rich the base",
			RaidBudget.budget(0.0, rich) == t.raid_grace_budget and RaidBudget.budget(t.raid_grace_s - 1.0, rich) == t.raid_grace_budget)
	var after := t.raid_grace_s + 1.0
	_check("budget: after the grace the rich base draws a bigger raid", RaidBudget.budget(after, rich) > RaidBudget.budget(after, 0.0))
	_check("budget: grows with game time", RaidBudget.budget(4.0 * HOUR, 0.0) > RaidBudget.budget(1.0 * HOUR, 0.0)
			and RaidBudget.budget(1.0 * HOUR, 0.0) > RaidBudget.budget(after, 0.0))
	_check("budget: below the free worth the base adds nothing", is_equal_approx(RaidBudget.budget(2.0 * HOUR, 0.0), RaidBudget.budget(2.0 * HOUR, t.raid_worth_free)))
	_check("budget: capped", RaidBudget.budget(1000.0 * HOUR, 1.0e9) == t.raid_budget_cap)
	_check("budget: never below the grace budget", RaidBudget.budget(after, 0.0) >= t.raid_grace_budget)
	_check("budget: an old save in its load grace is held down, then released",
			RaidBudget.budget(10.0 * HOUR, rich, 10.0 * HOUR + 100.0) == t.raid_grace_budget and RaidBudget.budget(10.0 * HOUR + 101.0, rich, 10.0 * HOUR + 100.0) > t.raid_grace_budget)


func _test_plan() -> void:
	var t := Tuning.g()
	_check("plan: budget 1 is one raider", RaidBudget.plan(1.0) == {"raider": 1}, str(RaidBudget.plan(1.0)))
	_check("plan: budget 0 still sends one raider", RaidBudget.plan(0.0) == {"raider": 1})
	var ok := true
	var why := ""
	var b := 1.0
	while b <= t.raid_budget_cap + 0.001:
		var f := RaidBudget.plan(b)
		var s := RaidBudget.strength(f)
		var n := RaidBudget.ships(f)
		if n > t.raid_max_ships or n < 1:
			ok = false
			why = "budget %.2f: %d ships %s" % [b, n, str(f)]
		elif n < t.raid_max_ships and absf(s - b) > t.raid_min_fill + 0.01:
			ok = false
			why = "budget %.2f: strength %.2f off by more than the fill %s" % [b, s, str(f)]
		elif RaidBudget.plan(b) != f:
			ok = false
			why = "not deterministic"
		b += 0.25
	_check("plan: strength within the fill of the budget, ship count capped, deterministic", ok, why)
	_check("plan: a small budget is raiders only", (RaidBudget.plan(2.0) as Dictionary).keys() == ["raider"])
	var big := RaidBudget.plan(t.raid_budget_cap)
	_check("plan: the capped budget brings a class mix", big.size() >= 2 and RaidBudget.ships(big) <= t.raid_max_ships, str(big))
	_check("plan: text names the classes and the strength", RaidBudget.text({"raider": 3, "fighter": 1}).begins_with("1 fighter + 3 raiders, strength "), RaidBudget.text({"raider": 3, "fighter": 1}))
	var groups := RaidSim.force_groups({"raider": 3, "fighter": 2}, 0)
	var raider_group := RaidSim.pirate_group(3, 0)
	_check("plan: RaidSim groups take raiders as the sim pirate, the rest from ClassPower",
			groups.size() == 2 and groups[0] == raider_group and groups[1]["class"] == "fighter" and groups[1]["count"] == 2, str(groups))


func _test_worth() -> void:
	var st := make_base(2, 9, 5)
	var hull := st.grid.count_of(Blocks.S_HULL)
	var want := float(hull) * Economy.value_cr(Economy.cost_of(Blocks.S_HULL)) + 2.0 * Economy.value_cr(Economy.cost_of(Blocks.TURRET))
	_check("worth: hull cells and turrets at their base price, the core free", is_equal_approx(RaidBudget.worth(st), want), "%.0f vs %.0f" % [RaidBudget.worth(st), want])
	var armored := make_base(2, 9, 5, true)
	_check("worth: armor is worth more than hull", RaidBudget.worth(armored) > RaidBudget.worth(st))
	_check("worth: nothing for no body", RaidBudget.worth(null) == 0.0)
	var big := make_base(8, 30, 14, true)
	var t0 := Time.get_ticks_usec()
	var w := RaidBudget.worth(big)
	var us := Time.get_ticks_usec() - t0
	print("INFO worth of a %d cell base: %.0f cr in %d us" % [big.grid.count, w, us])
	_check("worth: a 12000 cell base is priced in under 5 ms", us < 5000, "%d us" % us)


func _test_director() -> void:
	# New game: grace, one raider, the warning carries it.
	var st := make_base(4, 15, 6)
	var d := _director(st, 100.0)
	var warned: Array = []
	var spawned: Array = []
	d.warning_started.connect(func(i: int, n: int, _s: float) -> void: warned.append([i, n, d.wave_force.duplicate()]))
	d.wave_spawned.connect(func(_i: int, ships: Array[Ship]) -> void: spawned.append(ships))
	for i in 20:
		d._physics_process(0.05)
	_check("director: a new game's first raid is the grace raid", warned.size() == 1 and warned[0][1] == 1 and warned[0][2] == {"raider": 1}, str(warned))
	await _clear()
	# Two hours in, a worth-30000-plus base: the warning shows the planned mix, the wave spawns exactly it.
	st = make_base(4, 25, 12, true)
	d = _director(st, 2.0 * HOUR)
	warned.clear()
	spawned.clear()
	d.warning_started.connect(func(i: int, n: int, _s: float) -> void: warned.append([i, n, d.wave_force.duplicate()]))
	d.wave_spawned.connect(func(_i: int, ships: Array[Ship]) -> void: spawned.append(ships))
	for i in 20:
		d._physics_process(0.05)
	var worth := RaidBudget.worth(st)
	var expect := RaidBudget.plan(RaidBudget.budget(2.0 * HOUR, worth))
	_check("director: after 2 h the warning carries the budget's mix (worth %.0f)" % worth,
			warned.size() == 1 and warned[0][2] == expect and warned[0][1] == RaidBudget.ships(expect) and RaidBudget.ships(expect) > 1, str(warned))
	_check("director: the warning's strength is above the grace raid", RaidBudget.strength(expect) > Tuning.g().raid_grace_budget)
	for i in 30:
		d._physics_process(0.05)
	var ships: Array[Ship] = []
	if spawned.size() == 1:
		ships.assign(spawned[0] as Array)
	var by_class := {}
	for s in ships:
		var c := s.class_id if s.class_id != "" else ClassPower.RAIDER
		by_class[c] = (by_class.get(c, 0) as int) + 1
	_check("director: the wave that spawns is the warned mix, class by class", by_class == expect, "%s vs %s" % [str(by_class), str(expect)])
	await _clear()
	# An old save: arrives at 2 h with a big base, its first raid is held down, the one after the grace is not.
	st = make_base(4, 25, 12, true)
	d = _director(st, 2.0 * HOUR)
	d.start_load_grace()
	var f1 := d.plan_wave()
	_check("director: after loading an old save the first raid is the grace raid", f1 == {"raider": 1}, str(f1))
	d.raid_index = 1
	d.time_base += Tuning.g().raid_load_grace_s + 1.0
	_check("director: once the load grace is over the raid is back at its budget", RaidBudget.strength(d.plan_wave()) > 1.5, str(d.wave_force))
	await _clear()
	# A station that frees itself (its last cell fell in the frame the core died) is a lost station: LOST and one signal.
	st = make_base(1, 9, 4)
	d = _director(st, 100.0)
	var losses := [0]
	d.station_lost.connect(func() -> void: losses[0] = (losses[0] as int) + 1)
	d._physics_process(0.05)
	st.free()
	for i in 4:
		d._physics_process(0.05)
	_check("director: a freed station is a lost station, signalled once", d.phase == RaidDirector.Phase.LOST and losses[0] == 1, "phase %d, %d signals" % [d.phase, losses[0]])
	d.queue_free()
	var unset := RaidDirector.new()
	root.add_child(unset)
	var unset_losses := [0]
	unset.station_lost.connect(func() -> void: unset_losses[0] = (unset_losses[0] as int) + 1)
	unset._physics_process(0.05)
	_check("director: a director that never had a station does not lose one", unset.phase != RaidDirector.Phase.LOST and unset_losses[0] == 0)
	unset.queue_free()
	await _clear()


func _test_away() -> void:
	var t := Tuning.g()
	var old := t.raid_warn_time_away
	t.raid_warn_time_away = 0.2
	var st := Station.new()
	_holder.add_child(st)
	st.setup_station(Blueprints.station())
	st.reset_physics_interpolation()
	var home_root := Node3D.new()
	_holder.add_child(home_root)
	st.reparent(home_root)
	var events := WorldEvents.new()
	root.add_child(events)
	var seen: Array[Dictionary] = []
	events.home_raid_resolved.connect(func(r: Dictionary) -> void: seen.append(r))
	var rd := RaidDirector.new()
	rd.station = st
	rd.world = _holder
	root.add_child(rd)
	rd.first_time = 0.3
	rd.time_left = 0.3
	rd.warn_time = 0.1
	rd.time_base = 3.0 * HOUR
	var keeper := HomeKeeper.new()
	keeper.events = events
	keeper.state = GameState.new_game(3)
	root.add_child(keeper)
	keeper.leave(home_root, st, rd)
	var def := RaidSim.defence_of(st)
	var warned: Array = []
	rd.warning_started.connect(func(_i: int, n: int, _s: float) -> void: warned.append([n, rd.wave_force.duplicate()]))
	for i in 40:
		rd._physics_process(0.05)
	var force := rd.wave_force
	var want := RaidSim.resolve_force(def, force, 0)
	_check("away: the director planned a mixed raid for the 3 h home", RaidBudget.ships(force) > 1 and warned.size() == 1 and warned[0][1] == force, str(force))
	_check("away: the raid resolved once, with the mix the warning named",
			seen.size() == 1 and seen[0]["force"] == force and absf((seen[0]["strength"] as float) - RaidBudget.strength(force)) < 0.001, str(seen))
	if seen.size() == 1:
		var r := seen[0]
		_check("away: result equals RaidSim.resolve_force of the same mix against the same defence",
				r["win"] == want["win"] and r["turrets_lost"] == mini(want["turrets_lost"] as int, (def["turret_cells"] as Array).size()) and r["blocks_stolen"] == want["blocks_stolen"]
				and r["core_lost"] == want["core_lost"], "%s vs %s" % [str(r), str(want)])
	_check("away: a raider-only force is the old resolve, bit for bit", RaidSim.resolve_force(def, {"raider": 3}, 1) == RaidSim.resolve(def, 3, 1))
	t.raid_warn_time_away = old
	for n: Node in [events, rd, keeper, home_root]:
		n.queue_free()
	await _clear()


# --- live measurements (laptop) -----------------------------------------------------------------------------

## One raid of the director against `st` (game time `game_time`): {"win", "lost", "turrets_left", "blocks_lost", "seconds",
## "force"}. The run number seeds the director's dice (spawn direction), so runs differ. A station that is freed (the whole
## body gone) counts as lost, whether or not the director saw the loss.
func _live_raid(d: RaidDirector, st: VoxelBody, cap_s: float) -> Dictionary:
	# The raid before may still be in its end delay: wait for the calm, then for this wave.
	while d.phase == RaidDirector.Phase.WAVE:
		await physics_frame
	var count0 := st.grid.count
	var turrets0 := st.grid.count_of(Blocks.TURRET)
	var idx := d.raid_index
	var started := false
	var t_start := 0.0
	var lost := false
	var gone := false
	var t_clear := -1.0
	var force := {}
	for i in int(cap_s / DT):
		await physics_frame
		if not started and d.phase == RaidDirector.Phase.WAVE:
			started = true
			t_start = float(i) * DT
			force = d.wave_force.duplicate()
		if d.phase == RaidDirector.Phase.LOST:
			lost = true
			break
		if not is_instance_valid(st):
			lost = true
			gone = true
			break
		if started and d.raiders().is_empty():
			t_clear = float(i) * DT - t_start
			break
	if gone:
		return {"index": idx, "win": false, "lost": true, "turrets_left": 0, "turrets_lost": turrets0, "blocks_lost": count0, "seconds": -1.0,
				"force": force, "freed": true, "signalled": d.phase == RaidDirector.Phase.LOST, "left": 0, "core": false}
	return {"index": idx, "win": t_clear >= 0.0 and not lost, "lost": lost, "turrets_left": st.grid.count_of(Blocks.TURRET), "freed": false,
			"signalled": d.phase == RaidDirector.Phase.LOST, "left": st.grid.count, "core": RaidDirector.body_alive(st),
			"turrets_lost": turrets0 - st.grid.count_of(Blocks.TURRET), "blocks_lost": count0 - st.grid.count, "seconds": t_clear, "force": force}


## What the base is made of, by cell coordinate: the snapshot a player repairs back to.
func _snapshot(st: VoxelBody) -> Dictionary:
	var out := {}
	var g := st.grid
	for z in g.sz:
		for y in g.sy:
			for x in g.sx:
				var id := g.get_at(x, y, z)
				if id != 0:
					out[Vector3i(x, y, z)] = id
	return out


## A player's repair between raids: every cell the raid took goes back, every hit point is full, the debris is swept.
## Returns the number of cells put back.
func _repair(st: VoxelBody, pristine: Dictionary) -> int:
	var cells: Array[Vector3i] = []
	var ids := PackedByteArray()
	for k: Variant in pristine:
		var c := k as Vector3i
		if st.grid.get_at(c.x, c.y, c.z) == 0:
			cells.append(c)
			ids.append(pristine[k] as int)
	var n := st.place_cells(cells, ids, PackedByteArray(), PackedByteArray())
	st.restore_hp_full()
	for b: Node in _holder.get_children():
		if b != st and b is VoxelBody and (b as VoxelBody).is_debris:
			b.queue_free()
	return n


## `repair`: the base is put back to its pristine state after every raid (a player who repairs); without it the damage of
## one raid carries into the next.
func _live_case(case_id: String, run: int, raids: int, repair: bool, first_run := 0) -> Array[Dictionary]:
	var st: VoxelBody
	var game_time := 0.0
	match case_id:
		"starter":
			st = make_base(4, 15, 6)
			game_time = 240.0
		"mid":
			st = make_base(5, 24, 10, true)
			game_time = 2.0 * HOUR
		_:
			st = make_base(2, 30, 16, true)
			game_time = 2.0 * HOUR
	var ts := TurretSystem.new()
	ts.owner_body = st
	ts.team = 0
	st.add_child(ts)
	var pristine := _snapshot(st) if repair else {}
	var d := _director(st, game_time)
	d._rng = Galaxy.make_rng(5150 + first_run + run)
	var out: Array[Dictionary] = []
	for r in raids:
		var res := await _live_raid(d, st, 240.0)
		res["worth"] = RaidBudget.worth(st) if is_instance_valid(st) else 0.0
		out.append(res)
		if res["lost"] as bool:
			break
		if repair and r < raids - 1:
			# The calm after a raid is the player's time: repair, then the next raid comes by itself.
			res["repaired"] = _repair(st, pristine)
	d.queue_free()
	await _clear()
	return out


func _median(v: Array[int]) -> float:
	var s: Array[int] = v.duplicate()
	s.sort()
	if s.is_empty():
		return 0.0
	if s.size() % 2 == 1:
		return float(s[s.size() / 2])
	return 0.5 * float(s[s.size() / 2 - 1] + s[s.size() / 2])


func _live() -> void:
	var runs := int(_arg("runs", "10"))
	var first_run := int(_arg("first", "0"))
	var which := _arg("case", "all")
	var repair := _arg("repair", "1") == "1"
	var cases: Array[String] = []
	if which == "all":
		cases.assign(["starter", "mid", "rich"])
	else:
		cases.append(which)
	for c in cases:
		var raids := 3 if c == "starter" else 1
		var wins := 0
		var total := 0
		var played := 0
		var runs_won := 0
		var runs_lost_station := 0
		var runs_destroyed := 0
		var runs_core_only := 0
		var freed_runs := 0
		var turret_loss_runs := 0
		var blocks: Array[int] = []
		for run in runs:
			var res := await _live_case(c, run, raids, repair, first_run)
			var all_won := true
			var any_turret_lost := false
			var station_lost := false
			var destroyed := false
			var core_only := false
			# Every planned raid counts: the ones a lost station never got to are lost raids, not missing ones.
			total += raids
			for r in res:
				played += 1
				wins += 1 if (r["win"] as bool) else 0
				all_won = all_won and (r["win"] as bool)
				any_turret_lost = any_turret_lost or (r["turrets_lost"] as int) > 0
				station_lost = station_lost or (r["lost"] as bool)
				# A base reduced to its lone core still stands by the game's rule (anchor alive, no LOST phase) but is gone as a base.
				core_only = core_only or (not (r["lost"] as bool) and (r["left"] as int) <= 1)
				destroyed = destroyed or (r["lost"] as bool) or (r["left"] as int) <= 1
				freed_runs += 1 if (r["freed"] as bool) else 0
				blocks.append(r["blocks_lost"] as int)
				print("SCALE case=%s run=%d raid=%d win=%s lost=%s freed=%s signalled=%s left=%d core_stands=%s turrets_lost=%d blocks_lost=%d seconds=%.1f force=%s worth=%.0f" % [
						c, first_run + run, r["index"], str(r["win"]), str(r["lost"]), str(r["freed"]), str(r["signalled"]), r["left"], str(r["core"]), r["turrets_lost"], r["blocks_lost"], r["seconds"], str(r["force"]), r["worth"]])
			all_won = all_won and res.size() == raids
			runs_won += 1 if all_won else 0
			runs_lost_station += 1 if station_lost else 0
			runs_destroyed += 1 if destroyed else 0
			runs_core_only += 1 if core_only else 0
			turret_loss_runs += 1 if any_turret_lost else 0
		print("SCALE_SUM case=%s repair=%s runs=%d raids_planned=%d raids_played=%d won=%d runs_all_won=%d runs_station_lost=%d runs_core_only=%d runs_destroyed=%d freed_without_loss_phase=%d runs_with_turret_loss=%d median_blocks_lost=%.1f" % [
				c, str(repair), runs, total, played, wins, runs_won, runs_lost_station, runs_core_only, runs_destroyed, freed_runs, turret_loss_runs, _median(blocks)])
		match c:
			"starter":
				_check("live starter (4 turrets, repaired between raids): at least 90 % of the planned first 3 raids won", float(wins) >= 0.9 * float(total), "%d of %d planned (%d played)" % [wins, total, played])
			"mid":
				_check("live mid base after 2 h: won at least 70 %", float(wins) >= 0.7 * float(total), "%d of %d" % [wins, total])
				_check("live mid base after 2 h: turrets lost in at least half of the runs", float(turret_loss_runs) >= 0.5 * float(runs), "%d of %d" % [turret_loss_runs, runs])
			_:
				_check("live rich base, 2 turrets: median of at least 30 blocks lost per raid", _median(blocks) >= 30.0, "median %.1f" % _median(blocks))
