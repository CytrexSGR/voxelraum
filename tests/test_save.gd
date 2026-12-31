extends SceneTree
const TimingCalib := preload("res://tests/timing_calib.gd")
## Save and load (docs/plan-world-1.md P5): GameState round trip through JSON, ship and home station snapshots,
## damaged files, .bak, autosave refusals, timing with a 30k-cell home.
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_save.gd

var _failed := 0
var _holder: Node3D
const DIR := "user://test_saves/"


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	InputSetup.install()
	_run()


func _run() -> void:
	await process_frame
	VoxelBody.async_meshing = false
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder
	_clean_dir()
	SaveGame.dir_override = DIR
	_test_codec()
	_test_state_roundtrip()
	await _test_game_roundtrip()
	_test_bad_files()
	await _test_bak_and_refusals()
	await _test_backup_fallback_and_pending()
	await _test_station_lost_saves()
	await _test_damaged_ship_loads_damaged()
	await _test_raid_loaded_away()
	await _test_main_flow()
	await _test_grown_mounts()
	await _test_load_inside_rock()
	await _test_load_shuttle_inside_rock()
	await _test_input_without_viewport()
	await _test_timing()
	_clean_dir()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _clean_dir() -> void:
	var d := DirAccess.open("user://")
	if d == null:
		return
	if d.dir_exists("test_saves"):
		var s := DirAccess.open(DIR)
		for f in s.get_files():
			s.remove(f)


func _grids_equal(a: VoxelGrid, b: VoxelGrid) -> bool:
	return a.sx == b.sx and a.sy == b.sy and a.sz == b.sz and a.cells == b.cells and a.shade == b.shade \
		and a.rot == b.rot and a.paint == b.paint and a.hp == b.hp and a.count == b.count and is_equal_approx(a.m, b.m)


# --- codec -------------------------------------------------------------------

func _test_codec() -> void:
	var g := Blueprints.player()["grid"] as VoxelGrid
	g.hp[g.cells.find(Blocks.CORE)] = 3.5
	var d := GridCodec.encode(g)
	var json := JSON.parse_string(JSON.stringify(d)) as Dictionary
	var back := GridCodec.decode(json)
	_check("codec: grid survives JSON byte-equal", back != null and _grids_equal(g, back))
	var bad := json.duplicate(true)
	bad["cells"] = (bad["cells"] as String).substr(0, (bad["cells"] as String).length() - 12)
	_check("codec: truncated base64 is refused", GridCodec.decode(bad) == null)
	var bad2 := d.duplicate(true)
	var raw := g.cells.duplicate()
	raw[raw.find(Blocks.CORE)] = Blocks.COUNT
	bad2["cells"] = GridCodec._pack(raw)
	_check("codec: unknown block id is refused", GridCodec.decode(bad2) == null)
	var bad3 := d.duplicate(true)
	bad3["size"] = [0, 5, 5]
	_check("codec: bad size is refused", GridCodec.decode(bad3) == null)


# --- GameState ---------------------------------------------------------------

func _busy_state() -> GameState:
	var s := GameState.new_game(777)
	var home := s.galaxy.home_id
	var l := s.galaxy.links_of(home)[0]
	s.current_system = s.galaxy.other_end(l, home)
	s.visit(s.current_system)
	s.credits = 4321
	s.add_rep("cranefolk" if s.reputation.has("cranefolk") else s.reputation.keys()[0] as String, 17)
	s.mission_seq = 3
	s.missions.append({"id": 3, "kind": "ship_order", "giver": "x", "faction": s.reputation.keys()[0] as String,
		"title": "Build a hauler", "system": s.current_system, "station": "st1", "link": -1, "item": "",
		"units": 0.0, "kills": 0, "spec": {"class": "hauler", "min_cells": 120, "modules": {Blocks.TURRET: 2.0}},
		"score": 0, "progress": 0.0, "reward_cr": 900, "reward_rep": 5})
	s.market["st1"] = {"t": 123.5, "stock": {"ore": 7.25}}
	s.repaired_links[l["id"] as int] = true
	s.route_target = home
	s.world_time = 5000.5
	s.play_time = 4000.25
	s.stolen_total = 9
	s.owned_blueprints.append("bp_a")
	return s


func _test_state_roundtrip() -> void:
	var s := _busy_state()
	var text := JSON.stringify(s.to_dict())
	var parsed: Variant = JSON.parse_string(text)
	_check("state: shape check accepts own file", parsed is Dictionary and GameState.check_shape(parsed as Dictionary) == "")
	var b := GameState.from_dict(parsed as Dictionary)
	_check("state: second serialisation is identical", JSON.stringify(b.to_dict()) == text)
	_check("state: credits, rep, visited, route, links, galaxy",
			b.credits == s.credits and b.reputation == s.reputation and b.visited == s.visited
			and b.route_target == s.route_target and b.repaired_links == s.repaired_links
			and b.galaxy.fingerprint() == s.galaxy.fingerprint() and b.current_system == s.current_system)
	_check("state: mission fields keep their types", b.missions.size() == 1 and b.missions[0]["id"] is int
			and ((b.missions[0]["spec"] as Dictionary)["modules"] as Dictionary).has(Blocks.TURRET)
			and b.missions[0]["units"] is float)
	_check("state: market, clocks, stolen", b.market == s.market and b.world_time == s.world_time
			and b.play_time == s.play_time and b.stolen_total == 9 and b.owned_blueprints == s.owned_blueprints)
	var seed_s: Variant = ((parsed as Dictionary)["galaxy"] as Dictionary)["seed"]
	_check("state: 64-bit seed is a string", seed_s is String)


# --- ship + home through SaveGame --------------------------------------------

func _make_station() -> Station:
	var st := Station.new()
	_holder.add_child(st)
	st.global_transform = Transform3D(Basis.from_euler(Vector3(0.1, 0.2, 0.3)), Vector3(120.5, -30.25, 800.125))
	st.setup_station(Blueprints.station())
	st.reset_physics_interpolation()
	return st


func _test_game_roundtrip() -> void:
	var s := _busy_state()
	var ship := Ship.new()
	_holder.add_child(ship)
	ship.setup_ship(Blueprints.player(), 0)
	ship.global_transform = Transform3D(Basis.from_euler(Vector3(0.4, 1.0, -0.2)), Vector3(1234.567, 89.123, -4000.001))
	# Damage: remove a few hull cells.
	var gone := 0
	var i := ship.grid.cells.find(Blocks.S_HULL)
	while i >= 0 and gone < 12:
		ship.remove_cell(ship.grid.coords(i))
		gone += 1
		i = ship.grid.cells.find(Blocks.S_HULL, i + 1)
	ship.cargo = {Blocks.IRON: 3.5}
	ship.goods = {"alloy": 1.25}
	ship.mode = Ship.Mode.COMBAT
	var st := _make_station()
	st.storage["iron"] = 77.5
	st.shipyard_level = 2
	var rd := RaidDirector.new()
	rd.station = st
	root.add_child(rd)
	rd.raid_index = 2
	rd.phase = RaidDirector.Phase.WAVE
	rd.time_left = 0.0
	var keeper := HomeKeeper.new()
	root.add_child(keeper)
	var sg := SaveGame.new()
	root.add_child(sg)
	sg.state = s
	sg.ship = ship
	sg.station = st
	sg.raid = rd
	sg.keeper = keeper
	_check("write quick", sg.write("quick") == OK, SaveGame.last_error)
	var r := SaveGame.read(SaveGame.path_of("quick"))
	_check("read quick", r != null, SaveGame.last_error)
	if r == null:
		return
	_check("newest() finds the file", SaveGame.newest() == SaveGame.path_of("quick"))
	_check("peek names the system", (SaveGame.peek(SaveGame.path_of("quick")) as Dictionary).get("ok", false) as bool)
	# JSON turns every number into a float: compare both sides in that normal form.
	var da := JSON.parse_string(JSON.stringify(r.to_dict())) as Dictionary
	var db := JSON.parse_string(JSON.stringify(s.to_dict())) as Dictionary
	var diff := ""
	for k: String in db:
		if JSON.stringify(da.get(k)) != JSON.stringify(db[k]):
			diff += k + " "
	_check("game: every GameState field equal", diff == "", diff)
	var rs := SaveGame.restore_ship(r)
	_check("ship: restore gives a blueprint", not rs.is_empty() and not (rs["use_arrival"] as bool))
	var ship2 := Ship.new()
	_holder.add_child(ship2)
	SaveGame.apply_ship(ship2, rs)
	_check("ship: grid byte-equal (damage kept)", _grids_equal(ship.grid, ship2.grid))
	_check("ship: position within 1 mm", ship2.global_position.distance_to(ship.global_position) < 0.001,
			str(ship2.global_position.distance_to(ship.global_position)))
	_check("ship: rotation kept", ship2.global_basis.get_rotation_quaternion().angle_to(ship.global_basis.get_rotation_quaternion()) < 1e-3)
	_check("ship: origin offset, cockpit, cargo, goods, mode", ship2.origin_offset.is_equal_approx(ship.origin_offset)
			and ship2.cockpit_local.distance_to(ship.cockpit_local) < 1e-3 and ship2.cargo == ship.cargo
			and ship2.goods == ship.goods and ship2.mode == ship.mode)
	var rh := SaveGame.restore_station(r)
	_check("home: restore gives a station", not rh.is_empty())
	var st2 := Station.new()
	_holder.add_child(st2)
	SaveGame.apply_station(st2, rh)
	_check("home: grid byte-equal", _grids_equal(st.grid, st2.grid))
	_check("home: position within 1 mm", st2.global_position.distance_to(st.global_position) < 0.001)
	_check("home: storage and shipyard", is_equal_approx(st2.amount("iron"), 77.5) and st2.shipyard_level == 2)
	var rd2 := RaidDirector.new()
	rd2.station = st2
	root.add_child(rd2)
	SaveGame.apply_raid(rd2, rh)
	_check("raid clock: live WAVE comes back as WARNING with 10 s", rd2.phase == RaidDirector.Phase.WARNING
			and is_equal_approx(rd2.time_left, 10.0) and rd2.raid_index == 2, "%d %f %d" % [rd2.phase, rd2.time_left, rd2.raid_index])
	# Version mismatch: the ship appears at the arrival point.
	var sd := r.ship.duplicate(true)
	sd["system_version"] = SystemDef.VERSION + 1
	var r2 := GameState.from_dict(r.to_dict())
	r2.ship = sd
	_check("ship: other system version asks for the arrival point", SaveGame.restore_ship(r2)["use_arrival"] as bool)
	for n: Node in [ship, ship2, st, st2, rd, rd2, keeper, sg]:
		n.queue_free()
	await physics_frame


## A warning loaded in another system (home detached) picks its spawn point when the player flies home.
func _test_raid_loaded_away() -> void:
	var st := _make_station()
	_holder.remove_child(st)
	var rd := RaidDirector.new()
	rd.station = st
	root.add_child(rd)
	rd.away = true
	SaveGame.apply_raid(rd, {"raid": {"phase": RaidDirector.Phase.WARNING, "time_left": 20.0, "raid_index": 1}})
	_holder.add_child(st)
	rd.away = false
	var d := rd.spawn_pos.distance_to(st.global_position)
	_check("raid: a warning loaded away from home spawns at the raid distance", absf(d - rd.spawn_dist) < 1.0,
			"%.1f m, want %.1f" % [d, rd.spawn_dist])
	rd.queue_free()
	st.queue_free()
	await physics_frame


## A lost station does not stop saving: the game goes on without it, and the save loads with the wreck.
func _test_station_lost_saves() -> void:
	var m := await _boot(GameState.new_game(777))
	var st := m.station
	var told: Array[String] = []
	m.events.notify.connect(func(text: String, _level: int, _action: String) -> void: told.append(text))
	for n in 40:
		if st.anchor < 0 or st.grid.cells[st.anchor] == 0:
			break
		st.damage_sphere(st.cell_world(st.anchor), 1.5, 1.0e7, 1.0, 1.0, null)
		for i in 5:
			await physics_frame
	_check("lost station: the raid layer says lost", m.raid.phase == RaidDirector.Phase.LOST, str(m.raid.phase))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(SaveGame.path_of("auto")))
	m.save.autosave()
	_check("lost station: the autosave writes", SaveGame.last_refusal == "" and FileAccess.file_exists(SaveGame.path_of("auto")),
			SaveGame.last_refusal)
	_check("lost station: nothing says saving is off", not str(told).contains("Saving is off"), str(told))
	await _unboot(m)
	var loaded := SaveGame.read(SaveGame.path_of("auto"))
	_check("lost station: the save reads", loaded != null, SaveGame.last_error)
	if loaded == null:
		return
	var m2 := await _boot(loaded)
	_check("lost station: loaded as lost", m2.home_keeper.lost and m2.raid.phase == RaidDirector.Phase.LOST)
	_check("lost station: the loaded wreck is no working station", m2.station == null or not m2.station.is_alive())
	_check("lost station: saving goes on after loading", m2.save.blocked_reason() == "", m2.save.blocked_reason())
	await _unboot(m2)


## The hull after loading: as damaged as it was saved; a save without a design loads as whole.
func _test_damaged_ship_loads_damaged() -> void:
	var ship := Ship.new()
	_holder.add_child(ship)
	ship.setup_ship(Blueprints.player(), 0)
	var gone := ship.grid.cells.find(Blocks.HULL)
	ship.grid.set_index(gone, 0)
	ship.grid.hp[gone] = 0.0
	var hurt := ship.grid.cells.find(Blocks.HULL)
	ship.grid.hp[hurt] = 5.0
	var lost := 2.0 * Blocks.HP[Blocks.HULL] - 5.0
	ship.hp_lost = lost
	var frac := ship.hull_fraction()
	var sg := SaveGame.new()
	root.add_child(sg)
	sg.state = GameState.new_game(5)
	sg.ship = ship
	_check("damaged: write", sg.write("hurt") == OK, SaveGame.last_error)
	var r := SaveGame.read(SaveGame.path_of("hurt"))
	var ship2 := Ship.new()
	_holder.add_child(ship2)
	SaveGame.apply_ship(ship2, SaveGame.restore_ship(r))
	_check("damaged: the hull loads as damaged", frac < 1.0 and is_equal_approx(ship2.hull_fraction(), frac)
			and is_equal_approx(ship2.hp_lost, lost) and ship2.initial_count == ship.initial_count,
			"%f / %f, %d / %d" % [ship2.hull_fraction(), frac, ship2.initial_count, ship.initial_count])
	_check("damaged: the repair quote is the same", ShipRepair.quote(ship2) == ShipRepair.quote(ship),
			"%s / %s" % [ShipRepair.quote(ship2), ShipRepair.quote(ship)])
	r.ship.erase("design")
	var ship3 := Ship.new()
	_holder.add_child(ship3)
	SaveGame.apply_ship(ship3, SaveGame.restore_ship(r))
	_check("damaged: an old save without a design loads as before", ship3.hull_fraction() == 1.0
			and ship3.initial_count == ship3.grid.count)
	for n: Node in [ship, ship2, ship3, sg]:
		n.queue_free()
	await physics_frame


# --- damaged files -----------------------------------------------------------

func _write_raw(slot: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(DIR))
	var f := FileAccess.open(SaveGame.path_of(slot), FileAccess.WRITE)
	f.store_string(text)
	f.close()


func _good_text() -> String:
	var sg := SaveGame.new()
	sg.state = _busy_state()
	var ship := Ship.new()
	_holder.add_child(ship)
	ship.setup_ship(Blueprints.player(), 0)
	sg.ship = ship
	var t := JSON.stringify(sg.capture().to_dict())
	ship.free()
	sg.free()
	return t


func _test_bad_files() -> void:
	var good := _good_text()
	_write_raw("bad", good)
	_check("read: good text works", SaveGame.read(SaveGame.path_of("bad")) != null, SaveGame.last_error)
	_write_raw("bad", "{ this is not json")
	_check("read: corrupt JSON -> null with message", SaveGame.read(SaveGame.path_of("bad")) == null and SaveGame.last_error != "")
	_write_raw("bad", "[1,2,3]")
	_check("read: wrong top level -> null", SaveGame.read(SaveGame.path_of("bad")) == null and SaveGame.last_error != "")
	var d := JSON.parse_string(good) as Dictionary
	var cut := d.duplicate(true)
	var cells := (cut["ship"] as Dictionary)["grid"]["cells"] as String
	((cut["ship"] as Dictionary)["grid"] as Dictionary)["cells"] = cells.substr(0, cells.length() - 20)
	_write_raw("bad", JSON.stringify(cut))
	_check("read: truncated base64 -> null with message", SaveGame.read(SaveGame.path_of("bad")) == null and SaveGame.last_error.contains("damaged"), SaveGame.last_error)
	var unk := d.duplicate(true)
	var raw := GridCodec.decode(((unk["ship"] as Dictionary)["grid"] as Dictionary)).cells.duplicate()
	raw[raw.find(Blocks.CORE)] = 250
	((unk["ship"] as Dictionary)["grid"] as Dictionary)["cells"] = GridCodec._pack(raw)
	_write_raw("bad", JSON.stringify(unk))
	_check("read: unknown block id -> null", SaveGame.read(SaveGame.path_of("bad")) == null and SaveGame.last_error != "")
	var newer := d.duplicate(true)
	newer["version"] = GameState.VERSION + 1
	_write_raw("bad", JSON.stringify(newer))
	_check("read: newer version -> null with message", SaveGame.read(SaveGame.path_of("bad")) == null and SaveGame.last_error != "", SaveGame.last_error)
	var missing := d.duplicate(true)
	missing.erase("credits")
	_write_raw("bad", JSON.stringify(missing))
	_check("read: missing field -> null", SaveGame.read(SaveGame.path_of("bad")) == null)
	_check("read: missing file -> null", SaveGame.read(SaveGame.path_of("nothing")) == null and SaveGame.last_error != "")


# --- .bak, refusals ----------------------------------------------------------

func _test_bak_and_refusals() -> void:
	var sg := SaveGame.new()
	root.add_child(sg)
	sg.state = _busy_state()
	var ship := Ship.new()
	_holder.add_child(ship)
	ship.setup_ship(Blueprints.player(), 0)
	sg.ship = ship
	sg.state.credits = 111
	_check("bak: first write", sg.write("slot") == OK)
	var first := FileAccess.get_file_as_string(SaveGame.path_of("slot"))
	sg.state.credits = 222
	_check("bak: second write", sg.write("slot") == OK)
	_check("bak: previous file kept as .bak", FileAccess.get_file_as_string(SaveGame.path_of("slot") + ".bak") == first)
	var second := FileAccess.get_file_as_string(SaveGame.path_of("slot"))
	# A failed write (the .tmp name is taken by a folder) changes nothing.
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(SaveGame.path_of("slot") + ".tmp"))
	sg.state.credits = 333
	_check("bak: failed write reports an error", sg.write("slot") != OK)
	_check("bak: failed write leaves file and .bak alone", FileAccess.get_file_as_string(SaveGame.path_of("slot")) == second
			and FileAccess.get_file_as_string(SaveGame.path_of("slot") + ".bak") == first)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(SaveGame.path_of("slot") + ".tmp"))

	# Refusals: dead, tunnel, station lost.
	var gone := func() -> void:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(SaveGame.path_of("auto")))
	gone.call()
	sg.autosave()
	_check("autosave: writes when all is well", FileAccess.file_exists(SaveGame.path_of("auto")) and SaveGame.last_refusal == "")
	gone.call()
	ship.alive = false
	sg.autosave()
	_check("autosave: refused while dead", not FileAccess.file_exists(SaveGame.path_of("auto")) and SaveGame.last_refusal != "")
	ship.alive = true
	var jc := JumpController.new()
	root.add_child(jc)
	jc.state = JumpController.State.TUNNEL
	sg.jump = jc
	sg.autosave()
	_check("autosave: refused in the tunnel", not FileAccess.file_exists(SaveGame.path_of("auto")) and SaveGame.last_refusal != "")
	jc.state = JumpController.State.IDLE
	var keeper := HomeKeeper.new()
	root.add_child(keeper)
	keeper.lost = true
	sg.keeper = keeper
	sg.autosave()
	_check("autosave: writes after the home station was lost", FileAccess.file_exists(SaveGame.path_of("auto")) and SaveGame.last_refusal == "", SaveGame.last_refusal)
	for n: Node in [sg, ship, jc, keeper]:
		n.queue_free()
	await physics_frame


# --- .bak as fallback, pending raid results, blueprint-shaped restore --------------------

func _test_backup_fallback_and_pending() -> void:
	var good := _good_text()
	_write_raw("fb", good)
	_write_raw("fb", good)
	var sg := SaveGame.new()
	root.add_child(sg)
	sg.state = _busy_state()
	var ship := Ship.new()
	_holder.add_child(ship)
	ship.setup_ship(Blueprints.player(), 0)
	sg.ship = ship
	sg.state.credits = 4242
	sg.write("fb")
	sg.state.credits = 4343
	sg.write("fb")
	var bak_credits := ((JSON.parse_string(FileAccess.get_file_as_string(SaveGame.path_of("fb") + ".bak")) as Dictionary)["credits"] as float)
	_check("fallback: .bak holds the save before the last write", bak_credits == 4242.0, str(bak_credits))
	_write_raw("fb", "{ damaged")
	var r := SaveGame.read(SaveGame.path_of("fb"))
	_check("fallback: a damaged main file reads the .bak", r != null and r.credits == 4242 and SaveGame.last_from_backup,
			SaveGame.last_error)
	_check("fallback: peek and newest see the slot through the .bak", SaveGame.peek(SaveGame.path_of("fb"))["ok"] as bool)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(SaveGame.path_of("fb")))
	_check("fallback: newest() still names a slot whose main file is gone", SaveGame.newest() != "")
	var newer := JSON.parse_string(good) as Dictionary
	newer["version"] = GameState.VERSION + 1
	_write_raw("fb", JSON.stringify(newer))
	_check("fallback: a newer file is refused, not replaced by the old .bak", SaveGame.read(SaveGame.path_of("fb")) == null
			and SaveGame.last_error.contains("newer"), SaveGame.last_error)
	# Pending raid results survive a save.
	var st := _make_station()
	var rd := RaidDirector.new()
	rd.station = st
	root.add_child(rd)
	var keeper := HomeKeeper.new()
	keeper.state = sg.state
	root.add_child(keeper)
	var root_node := Node3D.new()
	_holder.add_child(root_node)
	st.reparent(root_node)
	keeper.leave(root_node, st, rd)
	var res := keeper.resolve(0, 4)
	var before := keeper.pending()
	sg.station = st
	sg.raid = rd
	sg.keeper = keeper
	sg.write("pend")
	var back := SaveGame.read(SaveGame.path_of("pend"))
	var k2 := HomeKeeper.new()
	root.add_child(k2)
	k2.pending_load((back.home["pending"] as Dictionary) if back != null and back.home.has("pending") else {})
	var after := k2.pending()
	var same: bool = back != null and back.home.has("pending") \
			and str(before["raids"]) == str(after.get("raids")) and str(before["blocks_stolen"]) == str(after.get("blocks_stolen")) \
			and str(before["turrets_lost"]) == str(after.get("turrets_lost")) \
			and (before["turret_cells"] as Array) == (after.get("turret_cells", []) as Array)
	_check("pending: turret losses and stolen blocks are in the save", same, "%s vs %s (%s)" % [str(before), str(after), str(res)])
	# The restore result works as a blueprint for `Ship.setup_ship` / `Station.setup_station`.
	var rs := SaveGame.restore_ship(back)
	var s3 := Ship.new()
	_holder.add_child(s3)
	s3.setup_ship(rs, 0)
	_check("restore_ship: usable as a blueprint (grid, voxel_size, cockpit at top level)", s3.grid != null and s3.grid.count == ship.grid.count)
	var st3 := Station.new()
	_holder.add_child(st3)
	st3.setup_station(SaveGame.restore_station(back))
	_check("restore_station: usable as a blueprint", st3.grid != null and st3.grid.count == st.grid.count)
	for n: Node in [sg, ship, st, rd, keeper, k2, s3, st3, root_node]:
		n.queue_free()
	await physics_frame


# --- title screen, Continue, fresh Main ----------------------------------------------------

func _file(slot: String) -> String:
	return FileAccess.get_file_as_string(SaveGame.path_of(slot))


## The stored game is never replaced by the default game behind the title screen, Space / a click continues it, and a
## fresh Main built from the save has the ship where it was (within 1 mm).
func _test_main_flow() -> void:
	var scene := load("res://src/world/main.tscn") as PackedScene
	StartScreen.shown = true
	Main.boot_state = GameState.new_game(777)
	Main.boot_state.credits = 12345
	var m1 := scene.instantiate() as Main
	root.add_child(m1)
	current_scene = m1
	await process_frame
	await process_frame
	m1.player.global_transform = Transform3D(Basis.from_euler(Vector3(0.3, 0.9, -0.1)), Vector3(321.123, 45.5, -2000.25))
	m1.player.linear_velocity = Vector3.ZERO
	m1.player.angular_velocity = Vector3.ZERO
	m1.player.cargo = {Blocks.IRON: 6.5}
	m1.player.mode = Ship.Mode.COMBAT
	m1.station.storage["iron"] = 91.25
	var gone := m1.player.grid.cells.find(Blocks.HULL)
	m1.player.grid.set_index(gone, 0)
	m1.player.grid.hp[gone] = 0.0
	var frac := 1.0 - Blocks.HP[Blocks.HULL] / m1.player.initial_hp
	var pos := m1.player.global_position
	var rot := m1.player.global_basis.get_rotation_quaternion()
	_check("main: write auto", m1.save.write("auto") == OK, SaveGame.last_error)
	var stored := _file("auto")
	m1.queue_free()
	current_scene = null
	await process_frame
	await process_frame

	# Title screen up, default game built behind it.
	StartScreen.shown = false
	Main.boot_state = null
	var m2 := scene.instantiate() as Main
	root.add_child(m2)
	current_scene = m2
	await process_frame
	await process_frame
	_check("title: the title screen is open and the world paused", StartScreen.title_open and paused)
	m2.save.autosave()
	_check("title: autosave is refused", m2.save.last_refusal == "game not started" and _file("auto") == stored, m2.save.last_refusal)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(SaveGame.path_of("quick")))
	m2.save.quick_save()
	_check("title: quick save is refused too", not FileAccess.file_exists(SaveGame.path_of("quick")))
	var ss: StartScreen = null
	for c: Node in m2.get_children():
		if c is StartScreen:
			ss = c as StartScreen
	_check("title: Space is offered as Continue", ss != null and ss._continue_path == SaveGame.path_of("auto"))
	var ev := InputEventKey.new()
	ev.keycode = KEY_SPACE
	ev.pressed = true
	ss._input(ev)
	# The world keeps pulling on the ship once physics runs: look at the first physics frame of the new Main.
	var waited := 0
	while (current_scene == null or current_scene == m2 or not (current_scene as Main).save.boot_applied) and waited < 30:
		await physics_frame
		waited += 1
	var m3 := current_scene as Main
	_check("continue: a fresh Main was built from the save", m3 != null and m3 != m2 and m3.state.galaxy.seed == 777
			and m3.state.credits == 12345, "seed %s credits %s" % [str(m3.state.galaxy.seed) if m3 != null else "-", str(m3.state.credits) if m3 != null else "-"])
	if m3 != null:
		_check("continue: ship position within 1 mm", m3.player.global_position.distance_to(pos) < 0.001,
				str(m3.player.global_position.distance_to(pos)))
		_check("continue: ship rotation, cargo and mode", m3.player.global_basis.get_rotation_quaternion().angle_to(rot) < 1e-3
				and m3.player.cargo == {Blocks.IRON: 6.5} and m3.player.mode == Ship.Mode.COMBAT)
		_check("continue: the hull is still damaged", is_equal_approx(m3.player.hull_fraction(), frac),
				"%f / %f" % [m3.player.hull_fraction(), frac])
		_check("continue: home storage", is_equal_approx(m3.station.amount("iron"), 91.25), str(m3.station.amount("iron")))
		_check("continue: the title is gone, autosave is allowed again", not StartScreen.title_open and m3.save.blocked_reason() == "",
				m3.save.blocked_reason())
		_check("continue: nothing was overwritten on the way", _file("auto") == stored)
		m3.queue_free()
	current_scene = null
	await process_frame
	await process_frame
	Main.boot_state = null
	StartScreen.shown = true


# --- a grown hull after loading ----------------------------------------------

func _boot(state: GameState) -> Main:
	StartScreen.shown = true
	Main.boot_state = state
	var m := (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(m)
	current_scene = m
	await process_frame
	await process_frame
	return m


func _unboot(m: Main) -> void:
	m.queue_free()
	current_scene = null
	await process_frame
	await process_frame


## Cells of `ship` that sit inside a solid cell of one of the rocks.
func _cells_in_rock(ship: Ship, rocks: Array) -> int:
	var n := 0
	for i in ship.grid.cells.size():
		if ship.grid.cells[i] == 0:
			continue
		var w := ship.cell_center_world(ship.grid.coords(i))
		for r: VoxelBody in rocks:
			var c := r.world_to_cell(w)
			if r.grid.get_at(c.x, c.y, c.z) != 0:
				n += 1
				break
	return n


## Rocks come back whole from the seed, mining cuts are not saved: a ship saved inside a tunnel is set down outside the
## rock, a ship saved in free space stays where it was.
func _test_load_inside_rock() -> void:
	var m1 := await _boot(GameState.new_game(777))
	var rock := m1.big_asteroid
	m1.player.freeze = true
	m1.player.global_position = rock.global_position + Vector3(6, 2, 0)
	_check("rock: the saved ship is inside the rock", _cells_in_rock(m1.player, m1.system.rocks) > 0)
	_check("rock: write", m1.save.write("auto") == OK, SaveGame.last_error)
	await _unboot(m1)

	var m2 := await _boot(SaveGame.read(SaveGame.path_of("auto")))
	var buried := _cells_in_rock(m2.player, m2.system.rocks)
	_check("rock: the loaded ship is clear of the rock", buried == 0, "%d cells inside" % buried)
	var near := m2.player.global_position.distance_to(m2.big_asteroid.global_position)
	_check("rock: and still beside it", near < 80.0, "%.1f m" % near)
	m2.player.freeze = true
	var free_at := Vector3(0, 150, 300)
	m2.player.global_position = free_at
	_check("rock: write in free space", m2.save.write("auto") == OK, SaveGame.last_error)
	await _unboot(m2)

	var m3 := await _boot(SaveGame.read(SaveGame.path_of("auto")))
	_check("rock: a ship saved in free space loads where it was", m3.player.global_position.distance_to(free_at) < 1.0,
			str(m3.player.global_position))
	await _unboot(m3)
	Main.boot_state = null


## The same for a save made in the rescue shuttle.
func _test_load_shuttle_inside_rock() -> void:
	var m1 := await _boot(GameState.new_game(777))
	m1.player.freeze = true
	m1.player.global_position = Vector3(0, 0, 400)   # away from the dock: no eject while docked
	for i in 4:
		await physics_frame
	await process_frame
	var out := m1.escape.request_eject("manual")
	for i in 2:
		await physics_frame
	await process_frame
	_check("shuttle rock: ejected", out and m1.escape.active(), "%s %s" % [out, m1.escape.eject_block_reason()])
	if not m1.escape.active():
		await _unboot(m1)
		Main.boot_state = null
		return
	m1.escape.shuttle.freeze = true
	m1.escape.shuttle.global_position = m1.big_asteroid.global_position + Vector3(6, 2, 0)
	_check("shuttle rock: the saved shuttle is inside the rock", _cells_in_rock(m1.escape.shuttle, m1.system.rocks) > 0)
	_check("shuttle rock: write", m1.save.write("auto") == OK, SaveGame.last_error)
	await _unboot(m1)

	var m2 := await _boot(SaveGame.read(SaveGame.path_of("auto")))
	_check("shuttle rock: loaded into the shuttle", m2.escape.active())
	if m2.escape.active():
		var buried := _cells_in_rock(m2.escape.shuttle, m2.system.rocks)
		_check("shuttle rock: the loaded shuttle is clear of the rock", buried == 0, "%d cells inside" % buried)
		var near := m2.escape.shuttle.global_position.distance_to(m2.big_asteroid.global_position)
		_check("shuttle rock: and still beside it", near < 80.0, "%.1f m" % near)
	await _unboot(m2)
	Main.boot_state = null


## A station and a ship grown toward negative x load with their mounts on the cells, not beside the hull.
func _test_grown_mounts() -> void:
	var m1 := await _boot(GameState.new_game(777))
	var offs: Array[Vector3] = []
	for b: VoxelBody in [m1.station, m1.player]:
		b.place_cell(Vector3i(-3, b.grid.sy / 2, b.grid.sz / 2), Blocks.S_HULL)
		offs.append(b.origin_offset)
	_check("grown: write", m1.save.write("auto") == OK, SaveGame.last_error)
	await _unboot(m1)

	var m2 := await _boot(SaveGame.read(SaveGame.path_of("auto")))
	var bodies: Array[VoxelBody] = [m2.station, m2.player]
	for k in bodies.size():
		var b := bodies[k]
		var who: String = ["station", "ship"][k]
		_check("grown: %s keeps its origin offset" % who, b.origin_offset.is_equal_approx(offs[k]), str(b.origin_offset))
		var stale := 0
		var total := 0
		for list: Array in b.mounts._mounts.values():
			for mount: MountSystem.Mount in list:
				total += 1
				if mount.pos_key != b.mounts._pos_key(mount.index):
					stale += 1
		_check("grown: %s mounts sit on their cells" % who, total > 0 and stale == 0,
				"%d of %d beside the hull" % [stale, total])
	await _unboot(m2)
	Main.boot_state = null


# --- F9 regression: the viewport is gone after a load replaced the scene -------

func _test_input_without_viewport() -> void:
	var scene := load("res://src/world/main.tscn") as PackedScene
	StartScreen.shown = true
	Main.boot_state = GameState.new_game(777)
	var m := scene.instantiate() as Main
	root.add_child(m)
	current_scene = m
	await process_frame
	await process_frame
	m.save.quick_save()
	_check("input: quick save exists", FileAccess.file_exists(SaveGame.path_of("quick")))
	# The real path: F9 reloads the scene inside the handler (get_viewport() was null afterwards: main.gd:994).
	var ev := InputEventAction.new()
	ev.action = "quick_load"
	ev.pressed = true
	m._unhandled_input(ev)
	var waited := 0
	while (current_scene == null or current_scene == m) and waited < 30:
		await process_frame
		waited += 1
	_check("input: F9 handler survived the reload and a new scene stands", current_scene != null and current_scene != m)
	Main._mark_handled(null)
	_check("input: _mark_handled(null) is a no-op", true)
	if current_scene != null and current_scene != m:
		current_scene.queue_free()
	await process_frame
	current_scene = null
	await process_frame
	Main.boot_state = null
	StartScreen.shown = true


# --- timing ------------------------------------------------------------------

func _test_timing() -> void:
	var g := VoxelGrid.new(32, 32, 32)
	for z in 31:
		for y in 31:
			for x in 31:
				g.set_at(x, y, z, Blocks.S_HULL, 100 + (x + y + z) % 50, 0, (x ^ y ^ z) % 4)
	g.set_at(15, 15, 15, Blocks.CORE)
	var st := Station.new()
	_holder.add_child(st)
	st.setup_station({"grid": g, "voxel_size": 1.0})
	st.anchor = g.first_of(Blocks.CORE)
	var sg := SaveGame.new()
	root.add_child(sg)
	sg.state = GameState.new_game(5)
	sg.station = st
	var n_cells := g.count
	var t0 := Time.get_ticks_msec()
	var err := sg.write("big")
	var t_write := Time.get_ticks_msec() - t0
	t0 = Time.get_ticks_msec()
	var r := SaveGame.read(SaveGame.path_of("big"))
	var rh := SaveGame.restore_station(r) if r != null else {}
	var st2 := Station.new()
	_holder.add_child(st2)
	if not rh.is_empty():
		SaveGame.apply_station(st2, rh)
	var t_read := Time.get_ticks_msec() - t0
	print("TIMING %d cells: write %d ms, read+build %d ms" % [n_cells, t_write, t_read])
	_check("timing: home has 30k cells", n_cells >= 29000, str(n_cells))
	_check("timing: write ok and <= 150 ms", err == OK and float(t_write) <= TimingCalib.limit(150.0), "%d ms" % t_write)
	_check("timing: read+build <= 1.5 s", r != null and float(t_read) <= TimingCalib.limit(1500.0), "%d ms" % t_read)
	_check("timing: big grid byte-equal", r != null and _grids_equal(st.grid, st2.grid))
	for n: Node in [sg, st, st2]:
		n.queue_free()
	await physics_frame
