extends SceneTree
## E5 player production (docs/plan-economy.md, Decision 8 and 12): recipes of the four new modules, module state,
## switching off, reserve floors, the two commands, the Production tab, lamps and particles, unlock rows, save.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_factory.gd

const DT := 1.0 / 30.0
const NEW_KINDS: Array[int] = [Blocks.FOUNDRY, Blocks.ELECTRONICS_FAB, Blocks.GREENHOUSE, Blocks.MUNITIONS_WORKS]

var _failed := 0
var _holder: Node3D
var _scratch := ""


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	Tuning.g().unlimited_storage = false
	_run.call_deferred()


## A station with the listed modules stamped 6 cells apart along x (anchor of module i at (i*6+3, 1, 2)).
func _station(blocks: Array[int], stock := {}) -> Station:
	var g := VoxelGrid.new(blocks.size() * 6 + 3, 8, 5)
	g.set_at(0, 0, 2, Blocks.CORE)
	for x in range(1, g.sx):
		g.set_at(x, 0, 2, Blocks.S_HULL)
	for i in blocks.size():
		if not Modules.stamp(g, Vector3i(i * 6 + 3, 1, 2), blocks[i], 0):
			print("FAIL stamp ", Blocks.NAME[blocks[i]])
			_failed += 1
	var s := Station.new()
	_holder.add_child(s)
	s.setup_station({"grid": g, "voxel_size": 1.0})
	s.storage.clear()
	for item: String in Economy.ITEMS:
		s.storage[item] = 0.0
	for item: String in stock:
		s.storage[item] = stock[item]
	return s


func _cell(i: int) -> Vector3i:
	return Vector3i(i * 6 + 3, 1, 2)


func _run_for(s: Station, seconds: float) -> void:
	var t := 0.0
	while t < seconds:
		s.tick_factory(DT)
		t += DT


func _rids(s: Station) -> Array[RID]:
	var out: Array[RID] = []
	for mi in s.chunk_meshes():
		out.append(mi.mesh.get_rid())
	return out


func _run() -> void:
	await process_frame
	VoxelBody.async_meshing = false
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder
	_scratch = OS.get_user_data_dir().path_join("factory_saves")
	DirAccess.make_dir_recursive_absolute(_scratch)

	_test_recipes()
	_test_states()
	_test_off()
	_test_keep()
	await _test_lamps()
	await _test_particles()
	_test_unlocks()
	await _test_save()
	await _test_goods_flow()
	await _test_commands_and_tab()

	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- recipes ---------------------------------------------------------------------------------

func _test_recipes() -> void:
	for id in NEW_KINDS:
		var r: Dictionary = (Economy.recipes_of(id)[0] as Dictionary)
		var out_item := Station.main_output(r)
		var units := Modules.POWER.get(id, 1) as int
		var stock := {}
		for item: String in r["in"]:
			stock[item] = 300.0
		var s := _station([id], stock)
		var name := Blocks.NAME[id]
		_check("%s: block_count is its power (%d)" % [name, units], s.block_count(id) == units, str(s.block_count(id)))
		_run_for(s, (r["time"] as float) * 3.0 + 0.3)
		var want := units * 3.0 * ((r["out"] as Dictionary)[out_item] as float)
		_check("%s: makes %d x 3 batches of %s" % [name, units, out_item], absf(s.amount(out_item) - want) < 0.01,
			"%s want %f" % [str(s.storage), want])
		# Idle without input: nothing made, nothing eaten, no rates.
		var idle := _station([id])
		_run_for(idle, 20.0)
		_check("%s: idle without input" % name, idle.amount(out_item) == 0.0 and idle.production_rates().is_empty(), str(idle.storage))
		# Output full: the inputs stay.
		var full := _station([id], stock)
		full.storage[out_item] = full.capacity() - 0.2
		_run_for(full, 20.0)
		var untouched := true
		for item: String in r["in"]:
			untouched = untouched and absf(full.amount(item) - 300.0) < 0.001
		_check("%s: stops when the output is full, inputs stay" % name, untouched and full.amount(out_item) <= full.capacity() + 0.001, str(full.storage))
		var st := full.module_state(_cell(0))
		_check("%s: module_state says full" % name, st["state"] == "full" and st["recipe"] == out_item, str(st))


# --- module_state ------------------------------------------------------------------------------

func _test_states() -> void:
	var s := _station([Blocks.FOUNDRY, Blocks.FOUNDRY, Blocks.FOUNDRY, Blocks.FOUNDRY],
		{Economy.STEEL: 400.0, Economy.TITANIUM: 20.0})
	s.storage[Economy.ALLOY] = s.capacity() - 0.2
	# Four anchors share one pool of one unit each; make three different situations through the settings.
	s.set_factory_enabled(_cell(3), false)
	_check("module_state: unknown anchor is {}", s.module_state(Vector3i(0, 0, 2)).is_empty() and s.module_state(Vector3i(99, 1, 2)).is_empty())
	var full := s.module_state(_cell(0))
	_check("module_state: full", full["state"] == "full" and full["kind"] == "foundry" and full["missing"] == "" and full["rate_h"] == 0.0, str(full))
	_check("module_state: off", s.module_state(_cell(3))["state"] == "off", str(s.module_state(_cell(3))))
	s.storage[Economy.ALLOY] = 0.0
	s.storage[Economy.TITANIUM] = 0.0
	var wait := s.module_state(_cell(0))
	_check("module_state: waiting names the missing item", wait["state"] == "waiting" and wait["missing"] == Economy.TITANIUM, str(wait))
	s.storage[Economy.TITANIUM] = 20.0
	_run_for(s, 0.5)
	var run := s.module_state(_cell(0))
	var cap_h := 3600.0 / 6.0
	_check("module_state: running with rate", run["state"] == "running" and absf((run["rate_h"] as float) - cap_h) < 0.01
		and run["recipe"] == Economy.ALLOY and absf((run["cap_h"] as float) - cap_h) < 0.01, str(run))
	_check("module_state: three running, one off", s.module_states().size() == 4
		and s.module_state(_cell(2))["state"] == "running" and s.module_state(_cell(3))["state"] == "off")
	# Greenhouse is two units and one anchor: its rate counts both.
	var g := _station([Blocks.GREENHOUSE], {Economy.CRYSTAL: 100.0})
	_run_for(g, 0.5)
	var gs := g.module_state(_cell(0))
	_check("module_state: a greenhouse (2 units) runs at twice one batch", absf((gs["rate_h"] as float) - 2.0 * 4.0 * 3600.0 / 5.0) < 0.01, str(gs))


# --- factory.set_enabled semantics ----------------------------------------------------------------

func _test_off() -> void:
	var s := _station([Blocks.FOUNDRY, Blocks.FOUNDRY], {Economy.STEEL: 150.0, Economy.TITANIUM: 40.0})
	s.set_factory_keep(Economy.STEEL, 0.0)
	_run_for(s, 0.1)
	_check("two foundries started two batches", absf(s.amount(Economy.STEEL) - 146.0) < 0.01, str(s.storage))
	_check("set_factory_enabled false on a producer", s.set_factory_enabled(_cell(0), false))
	_check("switching off refunds the stopped batch", absf(s.amount(Economy.STEEL) - 148.0) < 0.01 and absf(s.amount(Economy.TITANIUM) - 39.0) < 0.01, str(s.storage))
	_check("block_count drops by the module's units", s.block_count(Blocks.FOUNDRY) == 1)
	_run_for(s, 6.3)
	_check("one module left: one alloy per batch", absf(s.amount(Economy.ALLOY) - 1.0) < 0.01, str(s.storage))
	_check("set_factory_enabled on a cell without a producer is false", not s.set_factory_enabled(Vector3i(0, 0, 2), false))
	s.set_factory_enabled(_cell(1), false)
	var steel := s.amount(Economy.STEEL)
	var alloy := s.amount(Economy.ALLOY)
	_run_for(s, 30.0)
	_check("all off: no input consumed, no output", absf(s.amount(Economy.STEEL) - steel) < 0.001 and absf(s.amount(Economy.ALLOY) - alloy) < 0.001, str(s.storage))
	_check("all off: states are off, rates empty", s.module_state(_cell(0))["state"] == "off" and s.production_rates().is_empty())
	s.set_factory_enabled(_cell(0), true)
	_run_for(s, 6.3)
	_check("switched on again: it produces again", s.amount(Economy.ALLOY) > alloy + 0.5, str(s.storage))
	_check("a removed module's off entry is dropped", _drop_entry())
	_test_growth()


func _test_growth() -> void:
	var s := _station([Blocks.REFINERY, Blocks.FOUNDRY, Blocks.GREENHOUSE])
	var f0 := Vector3i(9, 1, 2)
	s.set_factory_enabled(f0, false)
	var rev := s.layout_rev
	s.place_cell(Vector3i(4, 0, 4), Blocks.S_HULL)
	_check("a plain hull edit does not bump layout_rev", s.layout_rev == rev, str(s.layout_rev - rev))
	s.place_cell(Vector3i(-2, 0, 2), Blocks.S_HULL)
	var fa := s.producer_anchors(Blocks.FOUNDRY)
	_check("growth toward negative: the off switch follows its module", fa.size() == 1 and s.factory_off.has(fa[0]) and s.factory_off.size() == 1 and s.module_state(fa[0])["state"] == "off", str(fa, s.factory_off.keys()))
	_check("growth keeps the other modules on", s.module_state(s.producer_anchors(Blocks.REFINERY)[0])["state"] != "off")


func _drop_entry() -> bool:
	var s := _station([Blocks.FOUNDRY])
	s.set_factory_enabled(_cell(0), false)
	for o in Modules.footprint(Blocks.FOUNDRY, 0):
		var c := _cell(0) + o
		s.grid.set_at(c.x, c.y, c.z, 0)
	s.refresh_counts()
	return s.factory_off.is_empty()


# --- reserve floors -----------------------------------------------------------------------------

func _test_keep() -> void:
	var s := _station([Blocks.FOUNDRY, Blocks.REFINERY], {Economy.STEEL: 60.0, Economy.TITANIUM: 40.0})
	_check("default floor is the recipe's keep", s.reserve_of(Economy.STEEL) == 200.0 and s.reserve_of(Economy.CRYSTAL) == 40.0)
	_run_for(s, 20.0)
	_check("default keep 200 blocks the foundry at 60 steel", s.amount(Economy.ALLOY) == 0.0)
	s.set_factory_keep(Economy.STEEL, 56.0)
	_check("floor read back", s.reserve_of(Economy.STEEL) == 56.0)
	var low := 1.0e9
	for i in int(20.0 / DT):
		s.tick_factory(DT)
		low = minf(low, s.amount(Economy.STEEL))
	_check("foundry stops at the floor", absf(s.amount(Economy.ALLOY) - 2.0) < 0.01 and absf(s.amount(Economy.STEEL) - 56.0) < 0.01 and low >= 55.99, "%s low %f" % [str(s.storage), low])
	s.storage[Economy.IRON_ORE] = 40.0
	low = 1.0e9
	for i in int(30.0 / DT):
		s.tick_factory(DT)
		low = minf(low, s.amount(Economy.STEEL))
	_check("while the refinery fills steel the foundry runs on the surplus only", s.amount(Economy.ALLOY) > 4.0 and low >= 55.99, "%s low %f" % [str(s.storage), low])


# --- lamps -----------------------------------------------------------------------------------------

func _test_lamps() -> void:
	var kinds: Array[int] = [Blocks.REFINERY, Blocks.ASSEMBLER, Blocks.FOUNDRY, Blocks.ELECTRONICS_FAB, Blocks.GREENHOUSE, Blocks.MUNITIONS_WORKS]
	var s := _station(kinds, {Economy.IRON_ORE: 50.0})
	var fx := s.fx
	_check("the station has its FactoryFx child", fx != null and fx.get_parent() == s)
	fx.refresh()
	_check("one lamp per producer module", fx.lamp_count() == 6, str(fx.lamp_count()))
	var shared := true
	var above := true
	for i in 6:
		var lamp := fx.lamp_of(_cell(i))
		shared = shared and lamp != null and lamp.material_override == fx.lamp_of(_cell(0)).material_override
		var top := s.cell_world(s.grid.index(_cell(i).x, _cell(i).y, _cell(i).z)).y + 0.4
		above = above and lamp != null and lamp.global_position.y > top
	_check("all lamps share one material", shared)
	_check("a lamp sits above its module", above)
	var writes0 := fx.writes
	var rids0 := _rids(s)
	_run_for(s, 0.5)   # the refinery starts: waiting -> running
	fx.refresh()
	_check("a state change is one instance-uniform write (the refinery lamp)", fx.writes == writes0 + 1, "%d -> %d" % [writes0, fx.writes])
	s.set_factory_enabled(_cell(2), false)
	fx.refresh()
	_check("switching a module off writes one more", fx.writes == writes0 + 2, "%d" % fx.writes)
	var w := fx.writes
	fx.refresh()
	fx.refresh()
	_check("refresh without a change writes nothing", fx.writes == w)
	_check("chunk mesh RIDs unchanged", _rids(s) == rids0 and not rids0.is_empty())
	# Removing a module lays the lamps out again.
	for o in Modules.footprint(Blocks.GREENHOUSE, 0):
		var c := _cell(4) + o
		s.grid.set_at(c.x, c.y, c.z, 0)
	s.refresh_counts()
	fx.refresh()
	_check("a removed module loses its lamp", fx.lamp_count() == 5 and fx.lamp_of(_cell(4)) == null)
	# At most factory_lamp_max (64) lamps.
	var many: Array[int] = []
	for i in 70:
		many.append(Blocks.ASSEMBLER)
	var big := _station(many)
	big.fx.refresh()
	_check("lamps are capped at 64", big.fx.lamp_count() == Tuning.g().factory_lamp_max and big.fx.lamp_count() == 64, str(big.fx.lamp_count()))
	await process_frame


func _test_particles() -> void:
	var many: Array[int] = []
	for i in 30:
		many.append(Blocks.REFINERY)
	var s := _station(many, {Economy.IRON_ORE: 190.0})
	_run_for(s, 0.5)
	var running := 0
	for st in s.module_states():
		if st["state"] == "running":
			running += 1
	s.fx.refresh()
	_check("30 refineries run", running == 30, str(running))
	_check("particles are capped at 24", s.fx.particle_count() == 24 and Tuning.g().factory_fx_max == 24, str(s.fx.particle_count()))
	var few := _station([Blocks.REFINERY, Blocks.REFINERY, Blocks.ASSEMBLER], {Economy.IRON_ORE: 50.0})
	_run_for(few, 0.5)
	few.fx.refresh()
	_check("one emitter per running module", few.fx.particle_count() == 2, str(few.fx.particle_count()))
	few.set_factory_enabled(_cell(0), false)
	few.fx.refresh()
	_check("a module switched off loses its emitter", few.fx.particle_count() == 1)
	await process_frame


# --- unlock rows -----------------------------------------------------------------------------------

func _test_unlocks() -> void:
	var n := GameState.new_game(1)
	var rows := {Blocks.FOUNDRY: ["cranefolk", 10, "Cranefolk 10"], Blocks.ELECTRONICS_FAB: ["shipwrights", 15, "Shipwrights 15"],
		Blocks.GREENHOUSE: ["lumen", 10, "Lumen 10"], Blocks.MUNITIONS_WORKS: ["salvagers", 10, "Salvagers 10"]}
	for id: int in rows:
		var row := rows[id] as Array
		var ref := Blocks.NAME[id]
		var ident := ["FOUNDRY", "ELECTRONICS_FAB", "GREENHOUSE", "MUNITIONS_WORKS"][NEW_KINDS.find(id)] as String
		_check("%s locked at reputation 0 (%s)" % [ref, row[2]], not n.unlocked_block(id) and n.unlock_reason("block", ident) == row[2], n.unlock_reason("block", ident))
		n.add_rep(row[0] as String, (row[1] as int) - 1)
		_check("%s still locked one below" % ref, not n.unlocked_block(id))
		n.add_rep(row[0] as String, 1)
		_check("%s unlocked at the row's reputation" % ref, n.unlocked_block(id) and n.unlock_reason("block", ident) == "")
	_check("the trade port is free from the start", GameState.new_game(1).unlocked_block(Blocks.TRADE_PORT))


# --- save ------------------------------------------------------------------------------------------

func _test_save() -> void:
	var a := Station.new()
	_holder.add_child(a)
	a.setup_station(Blueprints.station())
	var anchors := a.producer_anchors(Blocks.REFINERY)
	_check("the blueprint station has refinery anchors", anchors.size() >= 1, str(anchors))
	a.set_factory_enabled(anchors[0], false)
	a.set_factory_keep(Economy.STEEL, 123.0)
	var snap := GridCodec.body_snapshot(a)
	snap["storage"] = {Economy.STEEL: 400.0, Economy.IRON_ORE: 100.0}
	snap["shipyard_level"] = 1
	snap["factory"] = JSON.parse_string(JSON.stringify(a.factory_snapshot()))   # what a save file does to it
	var gs := GameState.new_game(1)
	gs.home = {"station": snap}
	var r := SaveGame.restore_station(gs)
	var b := Station.new()
	_holder.add_child(b)
	SaveGame.apply_station(b, r)
	_check("settings round trip: off anchor, keep floor", b.factory_off.has(anchors[0]) and b.factory_off.size() == 1
		and absf(b.reserve_of(Economy.STEEL) - 123.0) < 0.001 and b.module_state(anchors[0])["state"] == "off", str(b.factory_off))
	_check("settings round trip: block_count reflects the off module", b.block_count(Blocks.REFINERY) == a.block_count(Blocks.REFINERY))
	# An old save has no "factory" key at all.
	snap.erase("factory")
	gs.home = {"station": snap}
	var old := Station.new()
	_holder.add_child(old)
	SaveGame.apply_station(old, SaveGame.restore_station(gs))
	_check("old save: loads with everything on, default floors", old.factory_off.is_empty() and old.factory_keep.is_empty()
		and old.block_count(Blocks.REFINERY) == a.block_count(Blocks.REFINERY) + Modules.POWER.get(Blocks.REFINERY, 1) as int)
	_run_for(old, 1.0)
	_check("old save: keeps producing", old.amount(Economy.IRON_ORE) < 100.0, str(old.storage))
	await process_frame


# --- goods leave the base ---------------------------------------------------------------------------

func _test_goods_flow() -> void:
	var s := _station([Blocks.FOUNDRY], {Economy.STEEL: 400.0, Economy.TITANIUM: 40.0})
	_run_for(s, 6.05 * 5.0)
	var made := s.amount(Economy.ALLOY)
	_check("the foundry made alloy", made >= 4.0, str(s.storage))
	var ship := Ship.new()
	_holder.add_child(ship)
	ship.setup_ship(Blueprints.player(), 0)
	await physics_frame
	var moved := Trade.transfer_to_ship(s, ship, Economy.ALLOY, 99.0)
	_check("alloy moves to the ship (Trade.transfer_to_ship, what move_cargo calls)", absf(moved - made) < 0.01 and absf(ship.hold_units(Economy.ALLOY) - made) < 0.01, "%f %f" % [moved, made])
	var state := GameState.new_game(1234)
	state.credits = 0
	var found := {}
	for sys in state.galaxy.systems:
		for e in SystemContent.describe(sys, state.galaxy).stations:
			if found.is_empty() and (e["kind"] as int) == NpcStation.Kind.TRADE_POST and Trade.refusal(state, e) == "":
				found = {"entry": e, "info": sys}
	var credits := Trade.sell(state, ship, found["entry"] as Dictionary, found["info"] as SystemInfo, Economy.ALLOY, moved)
	_check("alloy sells at a trade post's background row", credits > 0 and state.credits == credits and ship.hold_units(Economy.ALLOY) < 0.01, "credits %d" % credits)
	ship.queue_free()


# --- commands, contract, tab ------------------------------------------------------------------------

func _test_commands_and_tab() -> void:
	var m := await MpBoot.boot(self, 1, "home", _scratch)
	var cmds := Commands.of(m)
	var st := m.station
	var ref := st.producer_anchors(Blocks.REFINERY)
	_check("commands registered", cmds.has_command("factory.set_enabled") and cmds.has_command("factory.set_keep"))
	if ref.size() < 1:
		_check("home station has a refinery anchor", false, str(ref))
		await MpBoot.free_main(m)
		return
	var a := [ref[0].x, ref[0].y, ref[0].z]
	var outsider := m.seats.add_seat("agent:zz", PlayerSession.Kind.AGENT, "zz")
	outsider.owner_id = "agent:someone_else"
	var ok := true
	ok = MpContract.expect(self, cmds, "local", "factory.set_enabled", {"base": "home", "anchor": a, "on": false}, "ok") and ok
	_check("set_enabled ok: the module is off", ok and st.module_state(ref[0])["state"] == "off")
	ok = MpContract.expect(self, cmds, "local", "factory.set_enabled", {"base": "home", "anchor": a, "on": true}, "ok") and ok
	_check("set_enabled ok again: back on", st.module_state(ref[0])["state"] != "off")
	_check("set_enabled: a non-member owner is not_allowed", MpContract.expect(self, cmds, "agent:zz", "factory.set_enabled", {"base": "home", "anchor": a, "on": false}, "not_allowed") and st.module_state(ref[0])["state"] != "off")
	_check("set_enabled: another base is not_allowed", MpContract.expect(self, cmds, "local", "factory.set_enabled", {"base": "elsewhere", "anchor": a, "on": false}, "not_allowed"))
	_check("set_enabled: a bad anchor is invalid_target", MpContract.expect(self, cmds, "local", "factory.set_enabled", {"base": "home", "anchor": [0, 0, 0], "on": false}, "invalid_target"))
	_check("set_enabled: a missing argument is bad_args", MpContract.expect(self, cmds, "local", "factory.set_enabled", {"base": "home", "on": false}, "bad_args"))
	_check("set_enabled: anchors are rounded to cells", MpContract.expect(self, cmds, "local", "factory.set_enabled", {"base": "home", "anchor": [ref[0].x + 0.2, ref[0].y - 0.3, ref[0].z + 0.1], "on": true}, "ok"))
	_check("set_keep ok", MpContract.expect(self, cmds, "local", "factory.set_keep", {"base": "home", "item": Economy.STEEL, "units": 250.0}, "ok") and st.reserve_of(Economy.STEEL) == 250.0)
	_check("set_keep: a non-member owner is not_allowed", MpContract.expect(self, cmds, "agent:zz", "factory.set_keep", {"base": "home", "item": Economy.STEEL, "units": 1.0}, "not_allowed") and st.reserve_of(Economy.STEEL) == 250.0)
	_check("set_keep: negative units are bad_args", MpContract.expect(self, cmds, "local", "factory.set_keep", {"base": "home", "item": Economy.STEEL, "units": -1.0}, "bad_args"))
	_check("set_keep: an unknown item is bad_args", MpContract.expect(self, cmds, "local", "factory.set_keep", {"base": "home", "item": "gold", "units": 1.0}, "bad_args"))
	_check("set_keep: units above 100000 are bad_args", MpContract.expect(self, cmds, "local", "factory.set_keep", {"base": "home", "item": Economy.STEEL, "units": 100001.0}, "bad_args"))
	_check("the contract answers hold", ok)
	var f1 := MpContract.fuzz_args(cmds, "factory.set_enabled", 200)
	var f2 := MpContract.fuzz_args(cmds, "factory.set_keep", 200)
	_check("fuzz_args(factory.set_enabled, 200) == 0", f1 == 0, str(f1))
	_check("fuzz_args(factory.set_keep, 200) == 0", f2 == 0, str(f2))
	_check("fuzzing changed nothing", st.module_state(ref[0])["state"] != "off" and st.reserve_of(Economy.STEEL) == 250.0)

	# The Production tab: every button is one executed command with origin "ui".
	var log: Array = []
	cmds.executed.connect(func(_seat: String, cmd: String, _args: Dictionary, res: CmdResult, origin: String) -> void:
		log.append([cmd, res.code, origin]))
	var body := VBoxContainer.new()
	root.add_child(body)
	var tab := ProductionTab.build(body, st, m)
	var rows := 0
	for c in tab.get_children():
		if (c as Node).name.begins_with("Row_"):
			rows += 1
	_check("tab: one row per producer module", rows == st.module_states().size() and rows >= 2, "%d rows" % rows)
	var row := tab.get_node("Row_%d_%d_%d" % [ref[0].x, ref[0].y, ref[0].z])
	var toggle := row.get_children().back() as Button
	_check("tab: button reads On for a module that is on", toggle.text == "On", toggle.text)
	toggle.pressed.emit()
	_check("tab: the On/Off button submits one executed with origin ui", log.size() == 1 and log[0][0] == "factory.set_enabled" and log[0][1] == "ok" and log[0][2] == "ui", str(log))
	_check("tab: and changes the same state", st.module_state(ref[0])["state"] == "off" and toggle.text == "Off", toggle.text)
	toggle.pressed.emit()
	_check("tab: a second press switches it on again", st.module_state(ref[0])["state"] != "off" and log.size() == 2)
	var keep_row := tab.get_node("Keep_%s" % Economy.STEEL)
	var before := st.reserve_of(Economy.STEEL)
	(keep_row.get_child(3) as Button).pressed.emit()
	_check("tab: keep + raises the floor by one step, one executed", log.size() == 3 and log[2][0] == "factory.set_keep" and log[2][2] == "ui"
		and absf(st.reserve_of(Economy.STEEL) - (before + ProductionTab.KEEP_STEP)) < 0.001, str(log))
	(keep_row.get_child(1) as Button).pressed.emit()
	_check("tab: keep - lowers it again", log.size() == 4 and absf(st.reserve_of(Economy.STEEL) - before) < 0.001)
	_check("tab: the keep label shows the floor", ((keep_row.get_child(2)) as Label).text == "%d" % roundi(before))
	_check("station panel line summarises the modules", ProductionTab.summary(st).begins_with("Production: ") and ProductionTab.summary(st).contains("waiting"), ProductionTab.summary(st))
	var menu_tabs := StationMenu.tabs_for({}, "home")
	_check("station menu: Production tab at home", menu_tabs.has("Production") and menu_tabs.has("Cargo"), str(menu_tabs))
	body.queue_free()
	await MpBoot.free_main(m)
