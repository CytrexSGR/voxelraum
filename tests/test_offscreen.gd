extends SceneTree
## Off-screen home (docs/plan-world-1.md P5): factory away = live, away raid timing, RaidSim against the live
## calibration, pending turret losses, theft rules, live STEAL, core loss, leaving during a wave.
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_offscreen.gd

const DT := 1.0 / 60.0

var _failed := 0
var _holder: Node3D


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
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
	_new_holder()
	_test_calibration_cases()
	await _test_factory()
	await _test_raid_timing()
	await _test_disabled_director()
	await _test_pending_turrets()
	await _test_theft()
	await _test_steal()
	await _test_core_loss()
	await _test_leave_in_wave()
	await _test_siege_away()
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


func _home() -> Station:
	var st := Station.new()
	_holder.add_child(st)
	st.setup_station(Blueprints.station())
	st.reset_physics_interpolation()
	return st


func _turret_anchor_cells(st: Station) -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	for k in Modules.anchors(st.grid, Blocks.TURRET):
		out.append(st.grid.coords(k))
	return out


# --- model against the live table -----------------------------------------------

func _test_calibration_cases() -> void:
	var ok := true
	var why := ""
	for c in RaidSim.CALIBRATION:
		var r := RaidSim.resolve({"turrets": c["turrets"], "unprotected_share": 1.0}, c["pirates"] as int, 0)
		var left := (c["turrets"] as int) - (r["turrets_lost"] as int)
		if (r["win"] as bool) != (c["win"] as bool) or (r["core_lost"] as bool) != (c["core_lost"] as bool) \
				or absi(left - (c["turrets_left"] as int)) > 1:
			ok = false
			why += " %dx%d sim win=%s left=%d core_lost=%s;" % [c["turrets"], c["pirates"], str(r["win"]), left, str(r["core_lost"])]
	_check("calibration: all %d live cases reproduce (win, core, turrets within 1)" % RaidSim.CALIBRATION.size(), ok and RaidSim.CALIBRATION.size() == 6, why)
	var a := RaidSim.resolve({"turrets": 2, "unprotected_share": 0.5}, 4, 0)
	var b := RaidSim.resolve({"turrets": 2, "unprotected_share": 1.0}, 4, 0)
	_check("calibration: deterministic and the unprotected share scales stolen blocks",
			a == RaidSim.resolve({"turrets": 2, "unprotected_share": 0.5}, 4, 0)
			and (b["blocks_stolen"] as int) > 0 and (a["blocks_stolen"] as int) < (b["blocks_stolen"] as int),
			"%s %s" % [str(a["blocks_stolen"]), str(b["blocks_stolen"])])
	_check("calibration: higher pirate level hurts more", (RaidSim.resolve({"turrets": 2, "unprotected_share": 1.0}, 2, 8)["turrets_lost"] as int)
			>= (RaidSim.resolve({"turrets": 2, "unprotected_share": 1.0}, 2, 0)["turrets_lost"] as int))


# --- factory ---------------------------------------------------------------------

func _stock(st: Station) -> void:
	for item: String in Economy.ITEMS:
		st.storage[item] = 400.0


func _test_factory() -> void:
	var live := _home()
	var away_st := _home()
	_stock(live)
	_stock(away_st)
	var keeper := HomeKeeper.new()
	root.add_child(keeper)
	var home_root := Node3D.new()
	_holder.add_child(home_root)
	away_st.reparent(home_root)
	var rd := RaidDirector.new()
	rd.station = away_st
	root.add_child(rd)
	keeper.leave(home_root, away_st, rd)
	_check("factory: leave detaches the home root", keeper.away and home_root.get_parent() == null and rd.away)
	for i in int(120.0 / DT):
		live._physics_process(DT)
		keeper.tick(DT)
	var worst := 0.0
	for item: String in Economy.ITEMS:
		worst = maxf(worst, absf(live.amount(item) - away_st.amount(item)))
	_check("factory: away stock = live stock within one batch over 120 s", worst <= 1.0, "worst %.2f" % worst)
	var changed := false
	for item: String in Economy.ITEMS:
		if absf(live.amount(item) - 400.0) > 0.5:
			changed = true
	_check("factory: the factory really produced something", changed)
	keeper.arrive()
	_check("factory: arrive re-attaches the home root", not keeper.away and home_root.get_parent() == _holder and not rd.away)
	home_root.queue_free()
	keeper.queue_free()
	rd.queue_free()
	await _clear()


# --- raid clock --------------------------------------------------------------------

func _test_raid_timing() -> void:
	var st := _home()
	var live := RaidDirector.new()
	live.station = st
	live.world = _holder
	root.add_child(live)
	var away := RaidDirector.new()
	away.station = st
	root.add_child(away)
	away.away = true
	for rd: RaidDirector in [live, away]:
		rd.first_time = 300.0
		rd.time_left = 300.0
		rd.warn_time = 25.0
		rd.interval = 200.0
	var warned_at := [-1.0]
	away.warning_started.connect(func(_i: int, _n: int, secs: float) -> void: warned_at[0] = secs)
	var resolved := []
	away.wave_resolved.connect(func(i: int, n: int) -> void: resolved.append([i, n]))
	var t_live := -1.0
	var t_away := -1.0
	var t_warn_away := -1.0
	var away_warn_signal := [false]
	away.warning_started.connect(func(_i: int, _n: int, _s: float) -> void: away_warn_signal[0] = true)
	for i in int(400.0 / DT):
		var t := float(i + 1) * DT
		live._physics_process(DT)
		away._physics_process(DT)
		if t_live < 0.0 and live.phase == RaidDirector.Phase.WAVE:
			t_live = t
		if t_warn_away < 0.0 and away_warn_signal[0] as bool:
			t_warn_away = t
		if t_away < 0.0 and not resolved.is_empty():
			t_away = t
		if t_live > 0.0 and t_away > 0.0:
			break
	_check("raid clock: live wave comes at first_time + warn_time", absf(t_live - 325.0) < 0.1, str(t_live))
	_check("raid clock: away wave comes at the same world time", t_live > 0.0 and absf(t_away - t_live) < 0.1, "%f vs %f" % [t_away, t_live])
	_check("raid clock: away warning leads by raid_warn_time_away", absf((t_away - t_warn_away) - Tuning.g().raid_warn_time_away) < 0.1,
			str(t_away - t_warn_away))
	_check("raid clock: nothing spawned away, one resolution, next raid", resolved.size() == 1 and away.raiders().is_empty()
			and away.raid_index == 1 and away.phase == RaidDirector.Phase.CALM)
	var warn_len := warned_at[0] as float
	_check("raid clock: away warning announces about 150 s", absf(warn_len - Tuning.g().raid_warn_time_away) < 1.0, str(warn_len))
	live.queue_free()
	away.queue_free()
	await _clear()


# --- director switched off while away -------------------------------------------------

## Main may set `process_mode = DISABLED` on the director while the home is detached: the keeper still carries its
## clock, the away raid is resolved.
func _test_disabled_director() -> void:
	var st := _home()
	var home_root := Node3D.new()
	_holder.add_child(home_root)
	st.reparent(home_root)
	var rd := RaidDirector.new()
	rd.station = st
	root.add_child(rd)
	rd.first_time = 100.0
	rd.time_left = 100.0
	rd.warn_time = 10.0
	rd.interval = 500.0
	var keeper := HomeKeeper.new()
	keeper.state = GameState.new_game(3)
	root.add_child(keeper)
	keeper.leave(home_root, st, rd)
	rd.process_mode = Node.PROCESS_MODE_DISABLED
	var seen := []
	keeper.events = WorldEvents.new()
	root.add_child(keeper.events)
	keeper.events.home_raid_resolved.connect(func(r: Dictionary) -> void: seen.append(r))
	for i in int(130.0 / DT):
		keeper.tick(DT)
	_check("disabled director: the keeper carries the away clock, the raid is resolved once",
			seen.size() == 1 and rd.raid_index == 1, "%d resolved, raid_index %d" % [seen.size(), rd.raid_index])
	keeper.arrive()
	rd.queue_free()
	keeper.queue_free()
	keeper.events.queue_free()
	await _clear()


# --- pending turret losses ---------------------------------------------------------

func _test_pending_turrets() -> void:
	var t := Tuning.g()
	var old := [t.sim_pirate_dps, t.sim_pirate_hp]
	t.sim_pirate_dps = 60.0
	t.sim_pirate_hp = 3000.0
	var st := _home()
	var home_root := Node3D.new()
	_holder.add_child(home_root)
	st.reparent(home_root)
	var events := WorldEvents.new()
	root.add_child(events)
	var notes: Array[String] = []
	events.notify.connect(func(text: String, _l: int, _a: String) -> void: notes.append(text))
	var rd := RaidDirector.new()
	rd.station = st
	root.add_child(rd)
	var keeper := HomeKeeper.new()
	keeper.events = events
	keeper.state = GameState.new_game(3)
	root.add_child(keeper)
	var before := _turret_anchor_cells(st)
	keeper.leave(home_root, st, rd)
	var res := keeper.resolve(0, 2)
	var pend := keeper.pending()
	t.sim_pirate_dps = old[0]
	t.sim_pirate_hp = old[1]
	var lost_cells := pend.get("turret_cells", []) as Array
	_check("pending: the raid cost turrets and is notified", (pend.get("turrets_lost", 0) as int) >= 1 and not notes.is_empty()
			and not (res["core_lost"] as bool), str(pend))
	_check("pending: loot left the storage at once", (res["loot_frac"] as float) == 0.0 or st.amount(Economy.STEEL) < Economy.START_STOCK[Economy.STEEL])
	var intact := true
	for lc: Vector3i in lost_cells:
		intact = intact and st.grid.get_at(lc.x, lc.y, lc.z) != 0
	_check("pending: nothing is destroyed before the player arrives", intact)
	var applied := keeper.arrive()
	var after := _turret_anchor_cells(st)
	var gone: Array[Vector3i] = []
	for c in before:
		if not after.has(c):
			gone.append(c)
	var same := gone.size() == lost_cells.size()
	for c in gone:
		same = same and lost_cells.has(c)
	_check("pending: exactly the lost anchors are gone", same and gone.size() == (pend["turrets_lost"] as int), "%d gone, %d lost" % [gone.size(), lost_cells.size()])
	_check("pending: arrive reports what it applied", (applied["turrets_lost"] as int) == gone.size())
	_check("pending: nothing pending after arrive", keeper.pending().is_empty())
	for n: Node in [events, rd, keeper]:
		n.queue_free()
	await _clear()


# --- theft -------------------------------------------------------------------------

func _test_theft() -> void:
	var st := _home()
	await physics_frame
	var t := Tuning.g()
	var cells := Theft.candidates(st, 400)
	_check("theft: there are candidates", cells.size() > 50, str(cells.size()))
	var again := Theft.candidates(st, 400)
	_check("theft: deterministic", cells == again)
	var g := st.grid
	var anchors: Array[Vector3i] = []
	var i := g.cells.find(Blocks.ANCHOR)
	while i >= 0:
		anchors.append(g.coords(i))
		i = g.cells.find(Blocks.ANCHOR, i + 1)
	var turrets := _turret_anchor_cells(st)
	var bad := ""
	for c in cells:
		var id := g.get_at(c.x, c.y, c.z)
		if id == Blocks.CORE or Modules.is_anchor(id) or Modules.is_filler(id):
			bad += "module/core %s; " % str(c)
		for a in anchors:
			if (c - a).length_squared() <= t.anchor_radius * t.anchor_radius:
				bad += "near ANCHOR %s; " % str(c)
		for a in turrets:
			if (c - a).length_squared() <= t.turret_cover_cells * t.turret_cover_cells:
				bad += "turret cover %s; " % str(c)
		if Theft.protected(st, c):
			bad += "protected() %s; " % str(c)
	_check("theft: no protected cell is a candidate (CORE, modules, ANCHOR radius, turret cover)", bad == "", bad.left(200))
	var take := Theft.safe_subset(st, cells)
	_check("theft: safe_subset keeps most of them", take.size() > 0 and take.size() <= cells.size())
	_check("theft: the chosen set does not disconnect", not st.would_disconnect_cells(take))
	var core := Theft.core_cell(st)
	st.remove_cells(take)
	_check("theft: core still stands and the station is in one piece", st.grid.get_at(core.x, core.y, core.z) == Blocks.CORE
			and st.grid.find_detached(PackedInt32Array(), st.anchor).is_empty())
	# A cell next to an ANCHOR block is never offered.
	var near_ok := true
	if not anchors.is_empty():
		var a0 := anchors[0]
		for d: Vector3i in [Vector3i(1, 0, 0), Vector3i(0, 1, 0), Vector3i(0, 0, 1), Vector3i(-1, 0, 0), Vector3i(0, -1, 0), Vector3i(0, 0, -1)]:
			near_ok = near_ok and Theft.protected(st, a0 + d)
	_check("theft: cells beside an ANCHOR block are protected", near_ok)
	await _clear()


# --- live steal --------------------------------------------------------------------

func _raider(st: Station, from: Vector3, frozen: bool) -> Array:
	var p := Ship.new()
	_holder.add_child(p)
	p.setup_ship(Blueprints.pirate(), 1)
	p.global_transform = Transform3D(Basis.IDENTITY, from)
	p.freeze = frozen
	p.reset_physics_interpolation()
	var ai := PirateAI.new()
	_holder.add_child(ai)
	ai.ship = p
	ai.target = st
	ai.aggressive = true
	ai.home = p.global_position
	return [p, ai]


## Live STEAL with the real PirateAI and the default tuning: the raider is not hit, so after `steal_time_s` it closes
## in on the hull and takes blocks from within `steal_range`; a hit sends it back; a raider that cannot get close
## takes nothing.
func _test_steal() -> void:
	var t := Tuning.g()
	var st := _home()
	st.global_position = Vector3.ZERO
	await physics_frame
	var aim := st.cell_world(st.grid.first_of(Blocks.CORE))
	var r := _raider(st, aim + Vector3(0, 130, 0), false)
	var p: Ship = r[0]
	var ai: PirateAI = r[1]
	var count := [0]
	var dists: Array[float] = []
	ai.stole.connect(func(c: int) -> void:
		count[0] = (count[0] as int) + c
		var h := Theft.nearest_free(st, p.global_position)
		dists.append(h["dist"] as float if not h.is_empty() else INF))
	# Hit all the time: it keeps its distance and takes nothing.
	for i in int(12.0 / DT):
		p.hit_flash = 1.0
		await physics_frame
	_check("steal: nothing is taken while the raider is hit", (count[0] as int) == 0, str(count[0]))
	var cells0 := st.grid.count
	var waited := 0
	while (count[0] as int) < 1 and waited < int(90.0 / DT):
		await physics_frame
		waited += 1
	_check("steal: an unhit raider closes in and takes a block (default tuning, real PirateAI)", (count[0] as int) >= 1,
			"%d after %.0f s, hull dist %.1f m" % [count[0], waited * DT, ai._hull_dist])
	_check("steal: the station lost cells", st.grid.count < cells0)
	_check("steal: the block was taken from within steal_range of the hull",
			not dists.is_empty() and dists[0] <= t.steal_range + 1.0, str(dists))
	var held := (count[0] as int)
	# Hit again: it backs off to its stand-off range and takes nothing more.
	for i in int(12.0 / DT):
		p.hit_flash = 1.0
		await physics_frame
	_check("steal: a hit stops the stealing", (count[0] as int) == held, "%d vs %d" % [count[0], held])
	await _clear()
	# A raider that cannot move (frozen far away) never gets in range.
	st = _home()
	st.global_position = Vector3.ZERO
	await physics_frame
	aim = st.cell_world(st.grid.first_of(Blocks.CORE))
	r = _raider(st, aim + Vector3(0, 400, 0), true)
	var count2 := [0]
	(r[1] as PirateAI).stole.connect(func(c: int) -> void: count2[0] = (count2[0] as int) + c)
	for i in int(12.0 / DT):
		(r[0] as Ship).hit_flash = 0.0
		await physics_frame
	_check("steal: out of range takes nothing", (count2[0] as int) == 0, str(count2[0]))
	await _clear()


# --- core loss ---------------------------------------------------------------------

func _test_core_loss() -> void:
	var t := Tuning.g()
	var old := [t.sim_turret_hp, t.sim_core_hp, t.sim_pirate_hp]
	t.sim_turret_hp = 1.0
	t.sim_core_hp = 1.0
	t.sim_pirate_hp = 1.0e6
	var st := _home()
	var home_root := Node3D.new()
	_holder.add_child(home_root)
	st.reparent(home_root)
	var events := WorldEvents.new()
	root.add_child(events)
	var notes: Array[String] = []
	events.notify.connect(func(text: String, level: int, _a: String) -> void: notes.append("%d:%s" % [level, text]))
	var seen := []
	events.home_raid_resolved.connect(func(r: Dictionary) -> void: seen.append(r))
	var rd := RaidDirector.new()
	rd.station = st
	root.add_child(rd)
	var keeper := HomeKeeper.new()
	keeper.events = events
	root.add_child(keeper)
	keeper.leave(home_root, st, rd)
	keeper.resolve(0, 4)
	t.sim_turret_hp = old[0]
	t.sim_core_hp = old[1]
	t.sim_pirate_hp = old[2]
	_check("core loss: the home is marked lost", keeper.lost and keeper.pending().get("core_lost", false) as bool)
	_check("core loss: DANGER notification and event", notes.size() == 1 and notes[0] == "%d:Home station destroyed" % WorldEvents.Level.DANGER and seen.size() == 1, str(notes))
	var sg := SaveGame.new()
	root.add_child(sg)
	sg.state = GameState.new_game(1)
	sg.keeper = keeper
	_check("core loss: saving goes on without the home station", sg.blocked_reason() == "", sg.blocked_reason())
	var gone := [false]
	st.destroyed.connect(func() -> void: gone[0] = true)
	var core := Theft.core_cell(st)
	keeper.arrive()
	await physics_frame
	await physics_frame
	_check("core loss: arriving blows the core (station destroyed)", gone[0] as bool or st.anchor < 0 or st.grid.get_at(core.x, core.y, core.z) == 0,
			"anchor %d" % st.anchor)
	var again := keeper.resolve(1, 1)
	_check("core loss: a lost home is not raided again", again.is_empty())
	for n: Node in [events, rd, keeper, sg]:
		n.queue_free()
	await _clear()


# --- leaving during a live wave -----------------------------------------------------

func _test_leave_in_wave() -> void:
	var st := _home()
	var home_root := Node3D.new()
	_holder.add_child(home_root)
	st.reparent(home_root)
	var events := WorldEvents.new()
	root.add_child(events)
	var seen := []
	events.home_raid_resolved.connect(func(r: Dictionary) -> void: seen.append(r))
	var rd := RaidDirector.new()
	rd.station = st
	rd.world = home_root
	root.add_child(rd)
	rd.first_time = 0.1
	rd.warn_time = 0.1
	rd.time_left = 0.1
	rd.raid_index = 3
	for i in 180:
		await physics_frame
		if rd.phase == RaidDirector.Phase.WAVE and rd.arriving() == 0:
			break
	var n_live := rd.raiders().size()
	_check("leave: a live wave is on", rd.phase == RaidDirector.Phase.WAVE and n_live == RaidBudget.ships(rd.wave_force) and n_live > 0, str(n_live))
	var keeper := HomeKeeper.new()
	keeper.events = events
	root.add_child(keeper)
	keeper.leave(home_root, st, rd)
	await physics_frame
	await physics_frame
	_check("leave: the raiders are gone and the wave is over", rd.raiders().is_empty() and rd.phase == RaidDirector.Phase.CALM and rd.raid_index == 4)
	_check("leave: the wave was resolved exactly once", seen.size() == 1 and ((seen[0] as Dictionary)["size"] as int) == n_live, str(seen.size()))
	keeper.leave(home_root, st, rd)
	_check("leave: leaving again does nothing", seen.size() == 1)
	keeper.arrive()
	_check("leave: arriving hands the director back", not rd.away and not keeper.away)
	for n: Node in [events, rd, keeper, home_root]:
		n.queue_free()
	await _clear()


# --- faction siege while away (docs/plan-faction-sim.md decision 6, F2) -------------------------

## A siege that comes while the player is away: the warning leads by `raid_warn_time_away`, the keeper resolves it as
## numbers (tribute, never blocks, never the core), the pirate raids keep their world time shifted only by the siege.
func _test_siege_away() -> void:
	var t := Tuning.g()
	var old := [t.raid_warn_time_away, t.siege_gap_s]
	t.raid_warn_time_away = 20.0
	t.siege_gap_s = 10.0
	var st := _home()
	_stock(st)
	var home_root := Node3D.new()
	_holder.add_child(home_root)
	st.reparent(home_root)
	var events := WorldEvents.new()
	root.add_child(events)
	var notes: Array[String] = []
	events.notify.connect(func(text: String, _l: int, _a: String) -> void: notes.append(text))
	var rd := RaidDirector.new()
	rd.station = st
	root.add_child(rd)
	rd.first_time = 200.0
	rd.time_left = 200.0
	rd.warn_time = 10.0
	rd.interval = 100.0
	var keeper := HomeKeeper.new()
	keeper.events = events
	keeper.state = GameState.new_game(3)
	root.add_child(keeper)
	keeper.leave(home_root, st, rd)
	var warned := []
	rd.attack_started.connect(func(a: Dictionary, s: float) -> void: warned.append([a["event"], s]))
	var done := []
	rd.attack_resolved.connect(func(id: int, r: Dictionary) -> void: done.append([id, r]))
	var raids := []
	rd.wave_resolved.connect(func(i: int, n: int) -> void: raids.append([i, n]))
	var attack := {"event": 3, "kind": "siege", "faction": "cranefolk", "level": 0, "force": {"corvette": 4},
		"groups": [{"class": "corvette", "count": 4, "hp": 4000.0, "dps": 300.0}],
		"opts": {"core_immune": true, "steal": false, "siege_s": 90.0, "max_s": 600.0}, "spawn_from": Vector3.ZERO, "seed": 1}
	var turrets := (RaidSim.defence_of(st)["turrets"] as int)
	_check("siege away: queued", rd.queue_attack(attack))
	var guard := int(300.0 / DT)
	while done.is_empty() and guard > 0:
		rd._physics_process(DT)
		guard -= 1
	var r := (done[0] as Array)[1] as Dictionary if not done.is_empty() else {}
	var applied := keeper.arrive()
	var core := Theft.core_cell(st)
	_check("siege away: turrets lost, no block taken, the core stands", (r.get("turrets_lost", -1) as int) == turrets and (applied["blocks_stolen"] as int) == 0
			and not (applied["core_lost"] as bool) and st.grid.get_at(core.x, core.y, core.z) == Blocks.CORE and not keeper.lost, str(applied))
	_check("siege away: the tribute left the storage", absf(st.amount(Economy.STEEL) - 400.0 * (1.0 - t.sim_loot_frac)) < 0.5, str(st.amount(Economy.STEEL)))
	_check("siege away: the warning led by raid_warn_time_away", warned.size() == 1 and absf((warned[0] as Array)[1] as float - 20.0) < 0.01, str(warned))
	_check("siege away: resolved once, no pirate raid in between", done.size() == 1 and raids.is_empty(), "%s %s" % [str(done.size()), str(raids)])
	_check("siege away: the keeper notified the result", not notes.is_empty() and (notes[0] as String).begins_with("Cranefolk sieged your station"), str(notes))
	t.raid_warn_time_away = old[0]
	t.siege_gap_s = old[1]
	for n: Node in [events, rd, keeper, home_root]:
		n.queue_free()
	await _clear()
