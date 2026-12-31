extends SceneTree
## P6 (plan Builder 1): the raid report. Block losses by area, repair cost and theft of a live raid and of an away raid match the
## grid diff exactly (recomputed here cell by cell, independent of RaidReport), the last 5 reports survive a save.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --audio-driver Dummy --headless --fixed-fps 60 --path . --script tests/test_raid_report.gd

const DT := 1.0 / 60.0

var _failed := 0
var _holder: Node3D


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
	_test_areas()
	await _test_diff_price()
	await _test_partial_module()
	await _test_live()
	await _test_live_escaped()
	await _test_away()
	await _test_away_two()
	await _test_away_siege()
	await _test_live_siege()
	await _test_leave_live_siege()
	_test_save()
	await _test_save_game()
	await _test_panel()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _clear() -> void:
	for nn: Node in _holder.get_children():
		nn.queue_free()
	await physics_frame
	await physics_frame


## A base of `w` x `h` x `w` hull cells with the core in the middle and `turrets` TURRET cells on the roof (corners first).
func make_base(turrets: int, w: int, h: int, armor := false) -> VoxelBody:
	var g := VoxelGrid.new(w, h + 1, w)
	for z in w:
		for y in h:
			for x in w:
				var shell := x == 0 or z == 0 or x == w - 1 or z == w - 1 or y == 0 or y == h - 1
				g.set_at(x, y, z, Blocks.ARMOR if (armor and shell) else Blocks.S_HULL)
	g.set_at(w / 2, h / 2, w / 2, Blocks.CORE)
	var spots: Array[Vector2i] = [Vector2i(1, 1), Vector2i(w - 2, w - 2), Vector2i(w - 2, 1), Vector2i(1, w - 2)]
	for i in mini(turrets, spots.size()):
		g.set_at(spots[i].x, h, spots[i].y, Blocks.TURRET)
	var b := VoxelBody.new()
	_holder.add_child(b)
	b.setup(g, 1.0, true)
	b.anchor = g.first_of(Blocks.CORE)
	b.reset_physics_interpolation()
	return b


## The loss between two cell arrays, counted cell by cell, and its price (own arithmetic: no RaidReport call). A lost anchor
## pays its module, a lost filler pays 1/footprint of its module when the anchor stands, else nothing. The owner of every
## filler cell comes from walking each anchor's footprint in `before` (`g` gives the geometry, `rot` the orientations).
func expected(before: PackedByteArray, after: PackedByteArray, g: VoxelGrid, rot: PackedByteArray) -> Dictionary:
	var owner := {}
	for a in before.size():
		if before[a] != 0 and Modules.is_anchor(before[a]) and Modules.footprint_ids(before[a]).size() > 1:
			var offs := Modules.footprint(before[a], rot[a])
			var ids := Modules.footprint_ids(before[a])
			var ac := g.coords(a)
			for k in range(1, offs.size()):
				var c := ac + offs[k]
				var ci := g.index(c.x, c.y, c.z)
				if before[ci] == ids[k] and Modules.is_filler(ids[k]):   # a LIGHT pillar top is a plain priced cell
					owner[ci] = a
	var by_id := {}
	var total := 0
	var cost := {}
	for i in before.size():
		if before[i] != 0 and after[i] == 0:
			by_id[before[i]] = (by_id.get(before[i], 0) as int) + 1
			total += 1
			var c := {}
			var f := 1.0
			if owner.has(i):
				var a := owner[i] as int
				if after[a] != 0:
					c = Economy.COST.get(int(before[a]), {}) as Dictionary
					f = 1.0 / float(Modules.footprint_ids(before[a]).size())
			else:
				c = Economy.COST.get(int(before[i]), {}) as Dictionary
			for item: String in c:
				cost[item] = (cost.get(item, 0.0) as float) + (c[item] as float) * f
	var cr := 0.0
	for item: String in cost:
		cr += (cost[item] as float) * (Economy.BASE_PRICE.get(item, 0.0) as float)
	return {"total": total, "by_id": by_id, "cost": cost, "cr": cr}


func same_loss(r: Dictionary, e: Dictionary) -> String:
	var lost := r["lost"] as Dictionary
	if (lost["total"] as int) != (e["total"] as int):
		return "total %d vs %d" % [lost["total"] as int, e["total"] as int]
	var by_block := lost["by_block"] as Dictionary
	var ex := e["by_id"] as Dictionary
	if by_block.size() != ex.size():
		return "kinds %s vs %s" % [str(by_block), str(ex)]
	for k: Variant in ex:
		if (by_block.get(str(k as int), -1) as int) != (ex[k] as int):
			return "block %s: %s vs %s" % [str(k), str(by_block.get(str(k as int), -1)), str(ex[k])]
	var area_sum := 0
	for a: Variant in lost["by_area"] as Dictionary:
		area_sum += (lost["by_area"] as Dictionary)[a] as int
	if area_sum != (e["total"] as int):
		return "areas sum %d" % area_sum
	var rep := r["repair"] as Dictionary
	var cost := rep["cost"] as Dictionary
	var ec := e["cost"] as Dictionary
	for item: String in ec:
		if absf((cost.get(item, 0.0) as float) - (ec[item] as float)) > 0.001:
			return "cost %s %s vs %s" % [item, str(cost.get(item, 0.0)), str(ec[item])]
	if cost.size() != ec.size():
		return "cost items %s vs %s" % [str(cost), str(ec)]
	if absf((rep["cr"] as float) - (e["cr"] as float)) > 0.01:
		return "cr %s vs %s" % [str(rep["cr"]), str(e["cr"])]
	return ""


# --- pure parts ---------------------------------------------------------------------------------------------

func _test_areas() -> void:
	_check("area: core", RaidReport.area_of(Blocks.CORE) == "core")
	_check("area: turret block", RaidReport.area_of(Blocks.TURRET) == "turrets")
	_check("area: hull", RaidReport.area_of(Blocks.S_HULL) == "hull" and RaidReport.area_of(Blocks.ARMOR) == "hull")
	var mod := ""
	for id in range(1, Blocks.COUNT):
		if Modules.is_anchor(id) and id != Blocks.TURRET and not Weapons.is_weapon(id) and id != Blocks.HEAVY_BASE and id != Blocks.TURRET_BASE:
			mod = RaidReport.area_of(id)
			break
	_check("area: a module anchor is modules", mod == "modules", mod)
	var every := true
	for id in range(1, Blocks.COUNT):
		every = every and RaidReport.AREAS.has(RaidReport.area_of(id))
	_check("area: every block has an area", every)


func _test_diff_price() -> void:
	var st := make_base(4, 15, 6)
	var snap := RaidReport.snapshot(st)
	var before := st.grid.cells.duplicate()
	var rot0 := st.grid.rot.duplicate()
	var d0 := RaidReport.diff(snap, st)
	_check("diff: nothing lost on an untouched grid", (d0["exact"] as bool) and (d0["counts"] as Dictionary).is_empty())
	var tc := Vector3i(1, 6, 1)
	st.damage_sphere(st.cell_world(st.grid.index(tc.x, tc.y, tc.z)), 0.0, 1.0e6, 1.0, 1.0, null)
	st.damage_sphere(st.cell_world(st.grid.index(14 - 1, 5, 4)), 1.6, 1.0e6, 1.0, 1.0, null)
	var after := st.grid.cells.duplicate()
	var e := expected(before, after, st.grid, rot0)
	var d := RaidReport.diff(snap, st)
	var r := RaidReport.empty("live", 0, {"raider": 1})
	RaidReport.set_loss(r, d["counts"] as Dictionary, d["exact"] as bool)
	_check("diff: lost cells are counted", (e["total"] as int) > 1 and (d["idx"] as PackedInt32Array).size() == (e["total"] as int),
			"%d vs %d" % [(d["idx"] as PackedInt32Array).size(), e["total"] as int])
	var why := same_loss(r, e)
	_check("diff: loss by block and area, repair cost equal the cell-by-cell diff", why == "", why)
	var lost := r["lost"] as Dictionary
	_check("diff: the turret cell shows under turrets, the rest under hull",
			((lost["by_area"] as Dictionary).get("turrets", 0) as int) == 1 and ((lost["by_area"] as Dictionary).get("hull", 0) as int) == (e["total"] as int) - 1, str(lost))
	var sub := RaidReport.diff(snap, null)
	var total_cells := 0
	for i in before.size():
		if before[i] != 0:
			total_cells += 1
	_check("diff: freed body = all %d cells" % total_cells, (sub["idx"] as PackedInt32Array).size() == total_cells)
	await _clear()


# --- a scripted live raid -----------------------------------------------------------------------------------

func _test_live() -> void:
	var st := make_base(4, 25, 12, true)
	var ts := TurretSystem.new()
	ts.owner_body = st
	ts.team = 0
	st.add_child(ts)
	ts.rescan()
	var d := RaidDirector.new()
	d.station = st
	d.world = _holder
	root.add_child(d)
	d.first_time = 0.1
	d.interval = 0.3
	d.warn_time = 0.1
	d.time_left = 0.1
	d.time_base = 2.0 * 3600.0
	var log := RaidLog.new()
	root.add_child(log)
	log.turrets = ts
	log.bind(d)
	var got: Array[Dictionary] = []
	log.reported.connect(func(r: Dictionary) -> void: got.append(r))
	for i in 90:
		d._physics_process(0.05)
		if d.phase == RaidDirector.Phase.WAVE and d.arriving() == 0:
			break
	var ships := d.raiders()
	_check("live: a wave of several raiders is on", d.phase == RaidDirector.Phase.WAVE and ships.size() >= 2, "phase %d, %d ships" % [d.phase, ships.size()])
	var force := d.wave_force.duplicate()
	var index := d.wave_index
	var before := st.grid.cells.duplicate()
	var rot0 := st.grid.rot.duplicate()
	var t0 := ts.anchor_index_of(0)
	var t1 := ts.anchor_index_of(1)
	var c0 := st.grid.coords(t0)
	# Two turrets fall, a piece of the roof and the shell goes with them.
	for t: int in [t0, t1]:
		st.damage_sphere(st.cell_world(t), 0.0, 1.0e6, 1.0, 1.0, null)
	st.damage_sphere(st.cell_world(st.grid.index(12, 0, 5)), 2.5, 1.0e6, 1.0, 1.0, null)
	# One kill by a turret (the second turret never shot), the rest die with nobody to credit.
	ts._targets[0] = ships[0]
	ts.turret_fired.emit(0)
	var n := ships.size()
	for s in ships:
		s.died.emit()
		s.alive = false
	for i in 20:
		d._physics_process(0.05)
	log._physics_process(Tuning.g().raid_end_delay + 0.1)
	var after := st.grid.cells.duplicate()
	_check("live: one report is made", got.size() == 1 and log.reports.size() == 1, str(got.size()))
	if got.is_empty():
		d.queue_free()
		log.queue_free()
		await _clear()
		return
	var r := got[0]
	var e := expected(before, after, st.grid, rot0)
	var why := same_loss(r, e)
	_check("live: block losses by area and repair cost match the grid diff exactly (%d cells)" % (e["total"] as int), why == "" and (e["total"] as int) > 2, why)
	_check("live: the report keeps one repair record per lost cell (P6b)", (r["fix_n"] as int) == ((r["lost"] as Dictionary)["total"] as int) and (r["fix_n"] as int) > 2,
			"%s records for %s cells" % [str(r["fix_n"]), str((r["lost"] as Dictionary)["total"])])
	_check("live: the report is exact, outcome repelled", (r["exact"] as bool) and r["outcome"] == "repelled" and (r["win"] as bool) and not (r["pending"] as bool), str(r["outcome"]))
	_check("live: who came (force and ship count)", r["force"] == force and (r["ships"] as int) == n and (r["raid_index"] as int) == index,
			"%s vs %s, ships %s vs %d" % [str(r["force"]), str(force), str(r["ships"]), n])
	_check("live: every raider is accounted for", (r["killed"] as int) == n)
	var tk := 0
	var shooter_ok := false
	var lost_flags := 0
	for t: Variant in r["turrets"] as Array:
		var td := t as Dictionary
		tk += td["kills"] as int
		var cc := td["cell"] as Array
		if (cc[0] as int) == c0.x and (cc[1] as int) == c0.y and (cc[2] as int) == c0.z and (td["kills"] as int) == 1:
			shooter_ok = true
		if td["lost"] as bool:
			lost_flags += 1
	_check("live: the kill is credited to the turret that fired", shooter_ok and (r["kills_exact"] as bool), str(r["turrets"]))
	_check("live: kills of turrets + player + others = killed", tk + (r["kills_player"] as int) + (r["kills_other"] as int) == (r["killed"] as int)
			and (r["kills_other"] as int) == n - 1, "%d + %d + %d vs %d" % [tk, r["kills_player"] as int, r["kills_other"] as int, r["killed"] as int])
	_check("live: the turrets that fell are marked lost", lost_flags == 2 and (r["turrets"] as Array).size() == 4, "%d lost of %d" % [lost_flags, (r["turrets"] as Array).size()])
	_check("live: summary text is set", (r["text"] as String) != "" and RaidReport.lines(r).size() >= 4, str(r["text"]))
	d.queue_free()
	log.queue_free()
	await _clear()


# --- a module hit but not destroyed -------------------------------------------------------------------------

## A base with one real TURRET module (anchor + 8 TURRET_BASE) on its roof.
func make_module_base() -> VoxelBody:
	var g := VoxelGrid.new(9, 5, 9)
	for z in 9:
		for y in 3:
			for x in 9:
				g.set_at(x, y, z, Blocks.S_HULL)
	g.set_at(4, 1, 4, Blocks.CORE)
	var ok := Modules.stamp(g, Vector3i(4, 3, 4), Blocks.TURRET, 0)
	_check("module base: the turret module is stamped (9 cells)", ok and Modules.footprint_ids(Blocks.TURRET).size() == 9)
	var b := VoxelBody.new()
	_holder.add_child(b)
	b.setup(g, 1.0, true)
	b.anchor = g.first_of(Blocks.CORE)
	b.reset_physics_interpolation()
	return b


func _report_of(snap: Dictionary, st: VoxelBody) -> Dictionary:
	var d := RaidReport.diff(snap, st)
	var r := RaidReport.empty("live", 0, {"raider": 1})
	RaidReport.set_loss(r, d["counts"] as Dictionary, d["exact"] as bool, d["part"] as Dictionary)
	r["text"] = RaidReport.summary(r)
	return r


## The share of the turret module's cost that `cells` lost cells are worth (own arithmetic).
func _share(cells: int) -> Dictionary:
	var out := {}
	var c := Economy.COST[Blocks.TURRET] as Dictionary
	for item: String in c:
		out[item] = (c[item] as float) * float(cells) / 9.0
	return out


func _cost_is(r: Dictionary, want: Dictionary) -> String:
	var cost := (r["repair"] as Dictionary)["cost"] as Dictionary
	if cost.size() != want.size():
		return "items %s vs %s" % [str(cost), str(want)]
	for item: String in want:
		if absf((cost.get(item, 0.0) as float) - (want[item] as float)) > 0.001:
			return "%s: %s vs %s" % [item, str(cost.get(item, 0.0)), str(want[item])]
	return ""


func _test_partial_module() -> void:
	var st := make_module_base()
	var g := st.grid
	var snap := RaidReport.snapshot(st)
	var before := g.cells.duplicate()
	var rot0 := g.rot.duplicate()
	# Three of the eight sockets go, the anchor stands.
	for x in 3:
		g.set_at(3 + x, 3, 3, 0)
	var r := _report_of(snap, st)
	var lost := r["lost"] as Dictionary
	_check("partial module: 3 cells lost, all under turrets", (lost["total"] as int) == 3 and (lost["by_area"] as Dictionary) == {"turrets": 3}, str(lost))
	var why := _cost_is(r, _share(3))
	_check("partial module: repair is 3/9 of the module cost, not nothing", why == "" and (r["repair"] as Dictionary)["cr"] as float > 0.0, why)
	var e := expected(before, g.cells, g, rot0)
	why = same_loss(r, e)
	_check("partial module: equals the independent cell-by-cell price", why == "", why)
	var panel := "\n".join(RaidReport.lines(r))
	_check("partial module: the panel and summary name a repair", not panel.contains("Repair: nothing") and (r["text"] as String).contains("repair"), panel)
	# The anchor goes too: the module is paid once, the fillers lost with it are free.
	g.set_at(4, 3, 4, 0)
	r = _report_of(snap, st)
	why = _cost_is(r, _share(9))
	_check("partial module: anchor lost as well: the whole module once", why == "" and ((r["lost"] as Dictionary)["total"] as int) == 4, why)
	# Everything of the module is gone.
	for z in range(3, 6):
		for x in range(3, 6):
			g.set_at(x, 3, z, 0)
	r = _report_of(snap, st)
	why = _cost_is(r, _share(9))
	_check("partial module: whole module lost: the module cost exactly once", why == "" and ((r["lost"] as Dictionary)["total"] as int) == 9, why)
	why = same_loss(r, expected(before, g.cells, g, rot0))
	_check("partial module: whole loss equals the independent price", why == "", why)
	# Saved and loaded, the price stays.
	var back := RaidReport.normalize(JSON.parse_string(JSON.stringify(r)) as Dictionary)
	_check("partial module: the price survives a save", _cost_is(back, _share(9)) == "")
	await _clear()


# --- a live raid that is not repelled -----------------------------------------------------------------------

## Outcome and win of a live wave in which raiders escape and take blocks equal those of an away raid with survivors.
func _test_live_escaped() -> void:
	var st := make_base(4, 25, 12, true)
	var ts := TurretSystem.new()
	ts.owner_body = st
	ts.team = 0
	st.add_child(ts)
	ts.rescan()
	var d := RaidDirector.new()
	d.station = st
	d.world = _holder
	root.add_child(d)
	d.first_time = 0.1
	d.interval = 0.3
	d.warn_time = 0.1
	d.time_left = 0.1
	d.time_base = 2.0 * 3600.0
	var log := RaidLog.new()
	root.add_child(log)
	log.turrets = ts
	log.bind(d)
	var got: Array[Dictionary] = []
	log.reported.connect(func(r: Dictionary) -> void: got.append(r))
	for i in 90:
		d._physics_process(0.05)
		if d.phase == RaidDirector.Phase.WAVE and d.arriving() == 0:
			break
	var ships := d.raiders()
	_check("live escaped: a wave of at least 3 raiders is on", d.phase == RaidDirector.Phase.WAVE and ships.size() >= 3, "%d ships" % ships.size())
	var n := ships.size()
	# One is shot down, the others get away with 12 blocks.
	ships[0].died.emit()
	ships[0].alive = false
	for k in range(1, n):
		d.raider_escaped.emit(ships[k])
		ships[k].alive = false
	d.blocks_stolen.emit(12)
	for i in 20:
		d._physics_process(0.05)
	log._physics_process(Tuning.g().raid_end_delay + 0.1)
	_check("live escaped: one report is made", got.size() == 1, str(got.size()))
	if not got.is_empty():
		var r := got[0]
		_check("live escaped: outcome raided, not won (raiders got away with loot)", r["outcome"] == "raided" and not (r["win"] as bool), "%s win %s" % [str(r["outcome"]), str(r["win"])])
		_check("live escaped: escaped and stolen are in the report", (r["escaped"] as int) == n - 1 and (r["killed"] as int) == 1 and ((r["stolen"] as Dictionary)["blocks"] as int) == 12,
				"%s escaped, %s killed, %s" % [str(r["escaped"]), str(r["killed"]), str(r["stolen"])])
		_check("live escaped: the text says raided and names the theft", (r["text"] as String).contains("raided") and (r["text"] as String).contains("12 blocks stolen"), str(r["text"]))
		# Away: survivors give the same outcome and win.
		var res := {"win": false, "pirates_left": n - 1, "core_lost": false, "seconds": 30.0, "blocks_stolen": 12}
		var a := log.away_resolved(5, {"raider": n}, res, null, [] as Array[Vector3i], 0, {})
		_check("live vs away: same outcome and win when raiders survive", a["outcome"] == r["outcome"] and a["win"] == r["win"], "%s/%s vs %s/%s" % [str(a["outcome"]), str(a["win"]), str(r["outcome"]), str(r["win"])])
		var res2 := {"win": true, "pirates_left": 0, "core_lost": false, "seconds": 30.0, "blocks_stolen": 0}
		var a2 := log.away_resolved(6, {"raider": n}, res2, null, [] as Array[Vector3i], 0, {})
		_check("live vs away: a clean win is repelled and won in both", a2["outcome"] == "repelled" and (a2["win"] as bool))
	d.queue_free()
	log.queue_free()
	await _clear()


# --- away raids ---------------------------------------------------------------------------------------------

func _home() -> Station:
	var st := Station.new()
	_holder.add_child(st)
	st.setup_station(Blueprints.station())
	st.reset_physics_interpolation()
	return st


func _away_setup(st: Station) -> Dictionary:
	var home_root := Node3D.new()
	_holder.add_child(home_root)
	st.reparent(home_root)
	var events := WorldEvents.new()
	root.add_child(events)
	var rd := RaidDirector.new()
	rd.station = st
	root.add_child(rd)
	var log := RaidLog.new()
	root.add_child(log)
	log.bind(rd)
	var keeper := HomeKeeper.new()
	keeper.events = events
	keeper.state = GameState.new_game(3)
	keeper.raid_log = log
	root.add_child(keeper)
	keeper.leave(home_root, st, rd)
	return {"keeper": keeper, "log": log, "rd": rd, "events": events}


func _free_all(h: Dictionary) -> void:
	for k: String in h:
		(h[k] as Node).queue_free()


func _test_away() -> void:
	var t := Tuning.g()
	var old := [t.sim_pirate_dps, t.sim_pirate_hp]
	t.sim_pirate_dps = 60.0
	t.sim_pirate_hp = 3000.0
	var st := _home()
	await physics_frame
	var h := _away_setup(st)
	var keeper := h["keeper"] as HomeKeeper
	var log := h["log"] as RaidLog
	var got: Array[Dictionary] = []
	log.reported.connect(func(r: Dictionary) -> void: got.append(r))
	var before := st.grid.cells.duplicate()
	var rot0 := st.grid.rot.duplicate()
	keeper.resolve(0, 3, {"raider": 3})
	t.sim_pirate_dps = old[0]
	t.sim_pirate_hp = old[1]
	_check("away: a pending report exists after resolve, nothing destroyed yet",
			log.reports.size() == 1 and (log.reports[0]["pending"] as bool) and st.grid.cells == before and got.is_empty())
	var pr := log.reports[0]
	_check("away: pending report names who came and the outcome", pr["where"] == "away" and pr["force"] == {"raider": 3} and (pr["ships"] as int) == 3
			and (pr["outcome"] as String) != "" and not (pr["kills_exact"] as bool), str(pr))
	var applied := keeper.arrive()
	var after := st.grid.cells.duplicate()
	_check("away: the damage is applied", got.size() == 1 and not (log.reports[0]["pending"] as bool), "%d reported" % got.size())
	var r := log.reports[0]
	var e := expected(before, after, st.grid, rot0)
	var why := same_loss(r, e)
	_check("away: block losses by area and repair cost match the grid diff exactly (%d cells)" % (e["total"] as int), why == "" and (r["exact"] as bool), why)
	_check("away: the report keeps one repair record per lost cell (P6b)", (r["fix_n"] as int) == ((r["lost"] as Dictionary)["total"] as int) and (r["fix_n"] as int) > 0,
			"%s records for %s cells" % [str(r["fix_n"]), str((r["lost"] as Dictionary)["total"])])
	_check("away: it lost turrets and blocks as the resolve said",
			(applied["turrets_lost"] as int) >= 1 and (e["total"] as int) >= (applied["turrets_lost"] as int), "%s, %d cells" % [str(applied), e["total"] as int])
	var lost_flags := 0
	var kills := 0
	for tu: Variant in r["turrets"] as Array:
		if (tu as Dictionary)["lost"] as bool:
			lost_flags += 1
		kills += (tu as Dictionary)["kills"] as int
	_check("away: lost turrets match the keeper (%d)" % (applied["turrets_lost"] as int), lost_flags == (applied["turrets_lost"] as int), "%d flagged" % lost_flags)
	_check("away: kills shared out over the turrets add up to the killed ships", kills + (r["kills_other"] as int) == (r["killed"] as int)
			and (r["killed"] as int) == 3 - (r["survivors"] as int), "%d + %d vs %d, survivors %d" % [kills, r["kills_other"] as int, r["killed"] as int, r["survivors"] as int])
	_check("away: stolen blocks equal what the keeper took", ((r["stolen"] as Dictionary)["blocks"] as int) == (applied["blocks_stolen"] as int),
			"%s vs %s" % [str(r["stolen"]), str(applied)])
	_check("away: same field set as a live report", _keys(r) == _keys(RaidReport.empty("live", 0, {})), "%s" % str(_keys(r)))
	_check("away: summary text is set", (r["text"] as String) != "" and RaidReport.lines(r).size() >= 4)
	_free_all(h)
	await _clear()


# --- faction sieges -------------------------------------------------------------------------

func _siege(id: int, n: int, hp: float, dps: float) -> Dictionary:
	return {"event": id, "kind": "siege", "faction": "cranefolk", "level": 0, "force": {"corvette": n},
		"groups": [{"class": "corvette", "count": n, "hp": hp, "dps": dps}],
		"opts": {"core_immune": true, "steal": false, "siege_s": 90.0, "max_s": 300.0}, "spawn_from": Vector3.ZERO, "seed": 5}


## A siege that comes while the player is away leaves a report he can read and repair from, like a pirate raid.
func _test_away_siege() -> void:
	var st := _home()
	await physics_frame
	st.storage[Economy.STEEL] = 400.0
	var h := _away_setup(st)
	var keeper := h["keeper"] as HomeKeeper
	var log := h["log"] as RaidLog
	var got: Array[Dictionary] = []
	log.reported.connect(func(r: Dictionary) -> void: got.append(r))
	var before := st.grid.cells.duplicate()
	var rot0 := st.grid.rot.duplicate()
	var res := keeper.resolve_attack(_siege(31, 6, 5000.0, 400.0))
	_check("siege away: it cost turrets and storage", (res["turrets_lost"] as int) > 0 and st.amount(Economy.STEEL) < 400.0, str(res))
	_check("siege away: a pending report names the siege", log.reports.size() == 1 and (log.reports[0]["pending"] as bool)
			and log.reports[0].get("siege", "") == "cranefolk" and log.reports[0]["where"] == "away", str(log.reports))
	keeper.arrive()
	if not log.reports.is_empty():
		var r := log.reports[0]
		var e := expected(before, st.grid.cells, st.grid, rot0)
		var why := same_loss(r, e)
		_check("siege away: losses and repair price equal the grid diff", got.size() == 1 and why == "" and (e["total"] as int) > 0, why)
		_check("siege away: there is something to repair", (r["fix_n"] as int) == (e["total"] as int) and RaidRepair.open_reports(log.reports).size() == 1,
				"%s records" % str(r["fix_n"]))
		_check("siege away: the looted goods are in the report", absf((((r["stolen"] as Dictionary)["goods"] as Dictionary).get(Economy.STEEL, 0.0) as float)
				- (400.0 - st.amount(Economy.STEEL))) < 0.01, str(r["stolen"]))
		var who := Factions.get_def("cranefolk").display_name
		var panel := "\n".join(RaidReport.lines(r))
		_check("siege away: the text names the faction and its ships", (r["text"] as String).contains(who + " siege") and (r["text"] as String).contains("6 corvettes")
				and panel.contains(who + " siege") and panel.contains("Came: 6 corvettes"), "%s / %s" % [str(r["text"]), panel])
		var back := RaidReport.normalize(JSON.parse_string(JSON.stringify(r)) as Dictionary)
		_check("siege away: it survives a save", back.get("siege", "") == "cranefolk" and RaidReport.summary(back) == r["text"])
	_free_all(h)
	await _clear()


## A live siege director with its log on a fresh home station; the first of `n` corvettes has jumped in, or with `all_in` every one.
func _live_siege_setup(id: int, n: int, all_in: bool) -> Dictionary:
	var st := _home()
	await physics_frame
	var d := RaidDirector.new()
	d.station = st
	d.world = _holder
	root.add_child(d)
	d.first_time = 500.0
	d.time_left = 500.0
	d.warn_time = 0.5
	var log := RaidLog.new()
	root.add_child(log)
	log.bind(d)
	var gap := Tuning.g().siege_gap_s
	Tuning.g().siege_gap_s = 5.0
	d.queue_attack(_siege(id, n, 5000.0, 400.0))
	for i in int(8.0 / DT):
		d._physics_process(DT)
		if d.attack_phase == RaidDirector.AttackPhase.WAVE:
			break
	Tuning.g().siege_gap_s = gap
	if all_in:
		_all_besiegers(d, n)
	return {"st": st, "rd": d, "log": log}


## They jump in one after another.
func _all_besiegers(d: RaidDirector, n: int) -> void:
	for i in int(10.0 / DT):
		if d.attack_ships().size() >= n:
			return
		d._physics_process(DT)


## Shoots the first turret of `st` off.
func _lose_turret(st: Station) -> void:
	var i := Modules.anchors(st.grid, Blocks.TURRET)[0]
	st.damage_sphere(st.cell_world(i), 0.0, 1.0e6, 1.0, 1.0, null)


func _test_live_siege() -> void:
	var h: Dictionary = await _live_siege_setup(41, 2, false)
	var st := h["st"] as Station
	var d := h["rd"] as RaidDirector
	var log := h["log"] as RaidLog
	_check("siege live: the first ship comes alone", d.attack_ships().size() == 1, str(d.attack_ships().size()))
	var before := st.grid.cells.duplicate()
	var rot0 := st.grid.rot.duplicate()
	_lose_turret(st)   # what the first ship does belongs to the report
	_all_besiegers(d, 2)
	var ships := d.attack_ships()
	_check("siege live: the ships are on the field", ships.size() == 2, str(ships.size()))
	for s in ships:
		s.died.emit()
		s.alive = false
	for i in int((Tuning.g().raid_end_delay + 1.0) / DT):
		d._physics_process(DT)
	_check("siege live: one report", log.reports.size() == 1, str(log.reports.size()))
	if not log.reports.is_empty():
		var r := log.reports[0]
		var why := same_loss(r, expected(before, st.grid.cells, st.grid, rot0))
		_check("siege live: the report has the losses and what to repair", why == "" and (r["fix_n"] as int) > 0 and r.get("siege", "") == "cranefolk"
				and r["where"] == "live", "%s fix %s" % [why, str(r["fix_n"])])
		_check("siege live: repelled with both ships shot down", r["outcome"] == "repelled" and (r["killed"] as int) == 2 and (r["ships"] as int) == 2, str(r))
	d.queue_free()
	log.queue_free()
	await _clear()


func _test_leave_live_siege() -> void:
	var h: Dictionary = await _live_siege_setup(51, 4, true)
	var st := h["st"] as Station
	var d := h["rd"] as RaidDirector
	var log := h["log"] as RaidLog
	_lose_turret(st)
	var home_root := Node3D.new()
	_holder.add_child(home_root)
	st.reparent(home_root)
	var keeper := HomeKeeper.new()
	keeper.state = GameState.new_game(3)
	keeper.raid_log = log
	root.add_child(keeper)
	keeper.leave(home_root, st, d)
	_check("siege left: the part he saw and the part resolved as numbers", log.reports.size() == 2, str(log.reports.size()))
	if log.reports.size() == 2:
		var a := log.reports[0]
		var b := log.reports[1]
		_check("siege left: the live report keeps his damage for repair", a["where"] == "live" and a["outcome"] == "interrupted" and a.get("siege", "") == "cranefolk"
				and (a["fix_n"] as int) > 0 and (a["survivors"] as int) == 4, str(a))
		_check("siege left: the away report waits for him", b["where"] == "away" and (b["pending"] as bool) and b.get("siege", "") == "cranefolk")
	keeper.arrive()
	for n: Node in [keeper, d, log, home_root]:
		n.queue_free()
	await _clear()


func _keys(d: Dictionary) -> Array:
	var k := d.keys()
	k.sort()
	return k


## Two raids that come while away, applied together: the reports divide the loss, their sum is the diff.
func _test_away_two() -> void:
	var t := Tuning.g()
	var old := [t.sim_pirate_dps, t.sim_pirate_hp]
	t.sim_pirate_dps = 60.0
	t.sim_pirate_hp = 3000.0
	var st := _home()
	await physics_frame
	var h := _away_setup(st)
	var keeper := h["keeper"] as HomeKeeper
	var log := h["log"] as RaidLog
	var before := st.grid.cells.duplicate()
	var rot0 := st.grid.rot.duplicate()
	keeper.resolve(0, 2, {"raider": 2})
	keeper.resolve(1, 2, {"raider": 2})
	t.sim_pirate_dps = old[0]
	t.sim_pirate_hp = old[1]
	_check("away x2: two pending reports", log.reports.size() == 2 and (log.reports[0]["pending"] as bool) and (log.reports[1]["pending"] as bool))
	keeper.arrive()
	var after := st.grid.cells.duplicate()
	var e := expected(before, after, st.grid, rot0)
	var total := 0
	var cr := 0.0
	var by_id := {}
	for r in log.reports:
		total += (r["lost"] as Dictionary)["total"] as int
		cr += (r["repair"] as Dictionary)["cr"] as float
		for k: Variant in (r["lost"] as Dictionary)["by_block"] as Dictionary:
			by_id[(k as String).to_int()] = (by_id.get((k as String).to_int(), 0) as int) + (((r["lost"] as Dictionary)["by_block"] as Dictionary)[k] as int)
	_check("away x2: both are applied", not (log.reports[0]["pending"] as bool) and not (log.reports[1]["pending"] as bool))
	_check("away x2: the two reports together lose exactly the diff (%d cells)" % (e["total"] as int), total == (e["total"] as int) and by_id == (e["by_id"] as Dictionary),
			"%d vs %d" % [total, e["total"] as int])
	var records := {}
	var fix_sum := 0
	for r in log.reports:
		fix_sum += r["fix_n"] as int
		var fu := RaidReport.fix_unpack(r)
		var fc := fu.get("cells", PackedInt32Array()) as PackedInt32Array
		for k in fc.size() / 3:
			records[Vector3i(fc[k * 3], fc[k * 3 + 1], fc[k * 3 + 2])] = true
	_check("away x2: the records of the two reports are the lost cells, none twice (P6b)", fix_sum == total and records.size() == total, "%d records, %d distinct, %d lost" % [fix_sum, records.size(), total])
	_check("away x2: and cost exactly its repair", absf(cr - (e["cr"] as float)) < 0.01, "%s vs %s" % [str(cr), str(e["cr"])])
	_free_all(h)
	await _clear()


# --- save ---------------------------------------------------------------------------------------------------

func _fake(i: int) -> Dictionary:
	var r := RaidReport.empty("live" if i % 2 == 0 else "away", i, {"raider": 1 + i})
	r["ships"] = 1 + i
	r["killed"] = i
	r["outcome"] = "repelled"
	r["win"] = true
	r["seconds"] = 12.5 + float(i)
	r["turrets"] = [{"cell": [1, 2, i], "weapon": "turret", "kills": i, "lost": i % 2 == 1}]
	RaidReport.set_loss(r, {Blocks.S_HULL: 3 + i, Blocks.TURRET: 1}, true)
	(r["stolen"] as Dictionary)["blocks"] = i
	r["text"] = RaidReport.summary(r)
	return r


func _test_save() -> void:
	var log := RaidLog.new()
	for i in 7:
		log._push(_fake(i))
	_check("save: only the last 5 are kept", log.reports.size() == 5 and (log.reports[0]["raid_index"] as int) == 2 and (log.reports[4]["raid_index"] as int) == 6)
	var text := JSON.stringify(log.save())
	var parsed := JSON.parse_string(text) as Array
	var back := RaidLog.new()
	back.load_saved(parsed)
	_check("save: 5 reports come back after JSON", back.reports.size() == 5, str(back.reports.size()))
	_check("save: and equal what was saved (typed again)", JSON.stringify(back.save()) == text and back.reports[0] == log.reports[0] and back.reports[4] == log.reports[4])
	var again := RaidLog.new()
	var longer := parsed.duplicate()
	longer.append(JSON.parse_string(JSON.stringify(_fake(9))))
	again.load_saved(longer)
	_check("save: a longer list is cut to the newest 5", again.reports.size() == 5 and (again.reports[4]["raid_index"] as int) == 9 and (again.reports[0]["raid_index"] as int) == 3)
	var junk := RaidLog.new()
	junk.load_saved([1, "x", {}, parsed[0]])
	_check("save: malformed entries are ignored", junk.reports.size() == 1)
	log.free()
	back.free()
	again.free()
	junk.free()


## The same through `SaveGame`: a real save file with a pending away report and more than 5 reports, written and read back, and the
## pending report is completed by `arrive` after the load, to the exact diff.
func _test_save_game() -> void:
	var t := Tuning.g()
	var old := [t.sim_pirate_dps, t.sim_pirate_hp]
	t.sim_pirate_dps = 60.0
	t.sim_pirate_hp = 3000.0
	var st := _home()
	await physics_frame
	var h := _away_setup(st)
	var keeper := h["keeper"] as HomeKeeper
	var log := h["log"] as RaidLog
	var rd := h["rd"] as RaidDirector
	for i in 5:
		log._push(_fake(i))
	keeper.resolve(7, 3, {"raider": 3})
	t.sim_pirate_dps = old[0]
	t.sim_pirate_hp = old[1]
	_check("save game: 6 reports pushed, the oldest dropped", log.reports.size() == 5 and (log.reports[0]["raid_index"] as int) == 1 and (log.reports[4]["pending"] as bool))
	var ship := Ship.new()
	_holder.add_child(ship)
	ship.setup_ship(Blueprints.player(), 0)
	var sg := SaveGame.new()
	root.add_child(sg)
	sg.state = GameState.new_game(3)
	sg.ship = ship
	sg.station = st
	sg.raid = rd
	sg.keeper = keeper
	sg.raid_log = log
	var before := st.grid.cells.duplicate()
	var rot0 := st.grid.rot.duplicate()
	_check("save game: write", sg.write("p6") == OK, SaveGame.last_error)
	var back := SaveGame.read(SaveGame.path_of("p6"))
	_check("save game: read", back != null, SaveGame.last_error)
	if back != null:
		var rh := SaveGame.restore_station(back)
		var saved := rh.get("reports", []) as Array
		_check("save game: the file keeps 5 reports (the pending one included)", saved.size() == 5 and (saved[4] as Dictionary)["pending"] as bool, str(saved.size()))
		# A fresh session: new keeper and log fed from the file, then the player arrives home.
		var log2 := RaidLog.new()
		root.add_child(log2)
		log2.load_saved(saved)
		var k2 := HomeKeeper.new()
		k2.raid_log = log2
		root.add_child(k2)
		k2.pending_load(rh["pending"] as Dictionary)
		k2.station = st
		k2.away = true  # the loaded game's next trip home: leave, then arrive
		var got: Array[Dictionary] = []
		log2.reported.connect(func(r: Dictionary) -> void: got.append(r))
		_check("save game: 5 reports after load, last one pending", log2.reports.size() == 5 and (log2.reports[4]["pending"] as bool))
		_holder.add_child(st.get_parent())  # the home root the first keeper took away
		var applied := k2.arrive()
		var e := expected(before, st.grid.cells, st.grid, rot0)
		var r := log2.reports[4]
		var why := same_loss(r, e)
		_check("save game: the pending report completes after the load and matches the diff (%d cells)" % (e["total"] as int),
				got.size() == 1 and not (r["pending"] as bool) and why == "" and (e["total"] as int) > 0, "%d reported, %s" % [got.size(), why])
		_check("save game: loaded away report has the live field set", _keys(r) == _keys(RaidReport.empty("live", 0, {})))
		var flagged := 0
		for tu: Variant in r["turrets"] as Array:
			if (tu as Dictionary)["lost"] as bool:
				flagged += 1
		_check("save game: lost turrets of the report equal the keeper's (%d)" % (applied.get("turrets_lost", -1) as int),
				flagged == (applied.get("turrets_lost", -2) as int), str(applied))
		log2.queue_free()
		k2.queue_free()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(SaveGame.path_of("p6")))
	sg.queue_free()
	ship.queue_free()
	_free_all(h)
	await _clear()


# --- panel --------------------------------------------------------------------------------------------------

func _test_panel() -> void:
	var log := RaidLog.new()
	var panel := RaidReportPanel.new()
	panel.raid_log = log
	var none := panel.rows()
	_check("panel: no raid yet says so", none.size() == 1)
	for i in 3:
		log._push(_fake(i))
	var rows := panel.rows()
	var texts := ""
	for row in rows:
		texts += (row["text"] as String) + "\n"
	_check("panel: newest in detail, older ones listed", rows.size() >= 6 and texts.contains("Before:"), texts)
	# Fifteen turrets (the 1080p playtest): the top five by kills and one line for the rest, the box stays under the window.
	var big := _fake(1)
	var tl: Array = []
	var kills_sum := 0
	for i in 15:
		var kills := 0 if i % 3 != 0 else i
		kills_sum += kills
		tl.append({"cell": [i, 2, 3], "weapon": "laser_m", "kills": kills, "lost": i == 14})
	big["turrets"] = tl
	log._push(big)
	var lines := RaidReport.lines(big)
	_check("panel: 15 turrets of one kind are one line with their name, kills and losses",
			lines[4] == "  %s x15: %d kills, 1 LOST" % [Weapons.get_def("laser_m").display_name, kills_sum], "%s | %s" % [lines[3], lines[4]])
	_check("panel: no internal id and no cell", not "\n".join(lines).contains("laser_m") and not "\n".join(lines).contains(",2,3"), "")
	var mixed := RaidReport.turret_lines([{"cell": [0, 0, 0], "weapon": "laser_m", "kills": 1, "lost": false},
			{"cell": [1, 0, 0], "weapon": "cannon_m", "kills": 3, "lost": false}])
	_check("panel: the weapon with the most kills comes first", mixed.size() == 2 and mixed[0].contains(Weapons.get_def("cannon_m").display_name)
			and mixed[0].ends_with(": 3 kills") and mixed[1].ends_with(": 1 kill"), str(mixed))
	panel.size = Vector2(1920, 1080)
	var h := panel.box_height()
	var bottom := RaidReportPanel.TOP - 28.0 + h
	print("MEASURE raid panel 1080p, 15 turrets, 2 reports: %d rows, box %.0f px tall, bottom at %.0f of 1080" % [panel.rows().size(), h, bottom])
	_check("panel: at 1080p the box ends above the bottom HUD corners", bottom <= 1080.0 - RaidReportPanel.BOTTOM, str(bottom))
	_check("panel: it starts right of the station readout (no cover of the stock list)", panel._x() - 12.0 >= StationPanel.MARGIN - 12.0 + StationPanel.WIDTH, str(panel._x()))
	_check("panel: and stays inside the window", panel._x() - 12.0 + panel._width() <= 1920.0 - RaidReportPanel.MARGIN + 0.5)
	# A small window cuts the rows: one line says how many, nothing runs off the bottom.
	panel.size = Vector2(1280, 600)
	var cut := RaidReportPanel.fit_rows(panel.rows(), panel.max_rows(0.0))
	var bottom_small := RaidReportPanel.TOP - 28.0 + float(cut.size()) * RaidReportPanel.LINE_H + 44.0
	_check("panel: a 600 px window cuts the rows and says so", cut.size() < panel.rows().size() and (cut[cut.size() - 1]["text"] as String).begins_with("... ") and bottom_small <= 600.0, "%d rows, bottom %.0f" % [cut.size(), bottom_small])
	_check("panel: a window that fits keeps every row", RaidReportPanel.fit_rows(panel.rows(), 100).size() == panel.rows().size())
	# The centre "Docked" hint (playtest 2026-12-13: the box covered it at 1080p, box bottom 684 / 708 against hint y 665 to 699).
	panel._font = ThemeDB.fallback_font
	panel._note = "Rebuilds 50 blocks (core path 1, turrets 5, hull 44) for 56 Steel, 2 Crystal, 2 Parts. Not rebuilt for lack of storage: turrets 9, modules 58, hull 60 (short 114 Steel, 12 Crystal, 14 Parts). Skipped: 5 blocks: locked; 2 blocks: something is in the way."
	for view: Vector2 in [Vector2(1920, 1080), Vector2(1920, 1200), Vector2(2560, 1440), Vector2(1920, 1440), Vector2(3840, 2160)]:
		panel.size = view
		var hint := StationPanel.hint_rect(view)
		for note: String in ["", panel._note]:
			panel._note = note
			var extra := panel._extra_height()
			var shown := RaidReportPanel.fit_rows(panel.rows(), panel.max_rows(extra))
			var box := Rect2(panel._x() - 12.0, RaidReportPanel.TOP - 28.0, panel._width(), panel.box_height())
			_check("panel: no overlap with the Docked hint at %s (note %d chars, %d rows, box bottom %.0f, hint top %.0f)" % [view, note.length(), shown.size(), box.end.y, hint.position.y],
					not box.intersects(hint) and box.end.y <= view.y - RaidReportPanel.BOTTOM, str(box))
	panel._note = ""
	panel.size = Vector2(1920, 1080)
	# A report line wider than the box is cut with "..." and then fits; a short one is left alone.
	var font := ThemeDB.fallback_font
	var lim := panel._width() - 24.0
	var long_row := "Raid 1 (live): 8 raiders, 41 blocks lost, 7 turrets lost, repair 178 Steel, 15 Crystal, 18 Parts, stolen 120 Steel, 30 Crystal"
	var cutrow := RaidReportPanel.ellipsize(font, long_row, RaidReportPanel.FONT_SIZE, lim)
	_check("panel: a long older-report line ends in ... and fits the box", cutrow.ends_with("...") and cutrow.length() < long_row.length()
			and font.get_string_size(cutrow, HORIZONTAL_ALIGNMENT_LEFT, -1.0, RaidReportPanel.FONT_SIZE).x <= lim and long_row.begins_with(cutrow.trim_suffix("...")), cutrow)
	_check("panel: a short line is not touched", RaidReportPanel.ellipsize(font, "Raid 2 (away)", RaidReportPanel.FONT_SIZE, lim) == "Raid 2 (away)")
	_check("panel: a real summary of the log fits after the cut", font.get_string_size(RaidReportPanel.ellipsize(font, RaidReport.summary(_fake(1)) + " " + long_row, RaidReportPanel.FONT_SIZE, lim), HORIZONTAL_ALIGNMENT_LEFT, -1.0, RaidReportPanel.FONT_SIZE).x <= lim)
	log.free()
	panel.free()
