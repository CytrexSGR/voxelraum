extends SceneTree
## His list of ships (docs/plan-sandbox-3-ships.md, lane H1): store, board, bring, sell, rename, loss and rebuild, the debt of a
## used hull in build mode, saves. Real Main scene, headless. Run (scratch save folder, never the real one):
## XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_ship_hangar.gd
## Optional: -- --only=board | refuse | loss | bring | sell | debt | save | random

const DIR := "/tmp/voxelraum_test_ship_hangar/"

var _failed := 0
var _main: Main
var _notes: Array[String] = []


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok == true:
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
	DirAccess.make_dir_recursive_absolute(DIR)
	SaveGame.dir_override = DIR
	var only := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--only="):
			only = a.substr(7)
	if only == "" or only == "board":
		await _test_board_there_and_back()
		await _test_cargo_split()
		await _test_freight()
		await _test_big_ship_stays_docked()
	if only == "" or only == "refuse":
		await _test_refusals()
		await _test_rename()
	if only == "" or only == "loss":
		await _test_loss_open_space_paid()
		await _test_loss_lasting_world()
		await _test_loss_no_money()
		await _test_loss_at_dock_no_money()
		await _test_loss_second_ship()
		await _test_loss_creative_second_ship()
	if only == "" or only == "bring":
		await _test_bring()
	if only == "" or only == "sell":
		await _test_sell()
	if only == "" or only == "debt":
		await _test_debt()
	if only == "" or only == "save":
		await _test_old_save()
		await _test_save_in_shuttle()
	if only == "" or only == "random":
		await _test_random_boardings()
	await _end()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers ---------------------------------------------------------------------------------

func _boot(gs: GameState = null) -> Main:
	await _end()
	Main.boot_state = gs if gs != null else GameState.new_game(1)
	_main = (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(_main)
	current_scene = _main
	await _frames(3)
	_notes.clear()
	if _main.events != null:
		_main.events.notify.connect(func(t: String, _l: int, _a: String) -> void: _notes.append(t))
	return _main


## A game with the player docked at home.
func _boot_docked() -> Main:
	var m := await _boot()
	_to_home_dock(m)
	await _frames(8)
	return m


func _end() -> void:
	if _main != null and is_instance_valid(_main):
		_main.queue_free()
		await process_frame
		await process_frame
	_main = null
	current_scene = null
	Main.boot_state = null
	UiModal.reset()


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _to_home_dock(m: Main) -> void:
	m.player.global_position = m.station.com_world() + Vector3(0, 0, m.station.dock_range() * 0.5)
	m.player.linear_velocity = Vector3.ZERO
	m.player.angular_velocity = Vector3.ZERO
	m.player.reset_physics_interpolation()


func _to_open_space(m: Main) -> void:
	m.player.global_position = Vector3(0, 0, 500)
	m.player.linear_velocity = Vector3.ZERO
	m.player.reset_physics_interpolation()


func _has_note(part: String) -> bool:
	for n in _notes:
		if n.contains(part):
			return true
	return false


func _cells(s: VoxelBody, id: int) -> PackedInt32Array:
	var out := PackedInt32Array()
	for i in s.grid.cells.size():
		if s.grid.cells[i] == id:
			out.append(i)
	return out


## Puts a second ship of the starter design on the list, at `station` of `system`.
func _add_ship(m: Main, name: String, goods := {}, cargo := {}, vs := 0.0, station := "home", system := -1) -> int:
	var bp := Blueprints.player()
	if vs > 0.0:
		bp["voxel_size"] = vs
	var s := m.spawn_ship_here(bp, 0, Transform3D(Basis.IDENTITY, Vector3(0, 900, 0)))
	s.goods = goods.duplicate()
	s.cargo = cargo.duplicate()
	var snap := m.save._ship_snapshot(s)
	s.get_parent().remove_child(s)
	s.queue_free()
	return Hangar.store(m.state, snap, name, m.state.current_system if system < 0 else system, station, FactionKits.PLAYER)


## Every unit he owns in ships: item -> units (ore as its item).
func _totals(m: Main) -> Dictionary:
	var out := {}
	var holds: Array = [[m.player.cargo, m.player.goods]]
	for e in m.state.hangar:
		var snap := e["snap"] as Dictionary
		holds.append([snap.get("cargo", {}), snap.get("goods", {})])
	for h: Array in holds:
		for k: Variant in h[0] as Dictionary:
			var item := Economy.ORE_ITEM[int(str(k))] as String
			out[item] = (out.get(item, 0.0) as float) + ((h[0] as Dictionary)[k] as float)
		for item: Variant in h[1] as Dictionary:
			out[item] = (out.get(item, 0.0) as float) + ((h[1] as Dictionary)[item] as float)
	return out


func _same_totals(a: Dictionary, b: Dictionary) -> bool:
	for k: Variant in a.merged(b):
		if absf((a.get(k, 0.0) as float) - (b.get(k, 0.0) as float)) > 0.001:
			return false
	return true


## The cells of a ship relative to its own box: id, hp, rot, paint.
func _shape(g: VoxelGrid) -> Array:
	var out: Array = []
	for i in g.cells.size():
		if g.cells[i] != 0:
			out.append([g.coords(i), g.cells[i], snappedf(g.hp[i], 0.01), g.rot[i], g.paint[i]])
	return out


# --- board ---------------------------------------------------------------------------------------

func _test_board_there_and_back() -> void:
	var m := await _boot_docked()
	_check("board: docked at home", m.docked_at == "home", m.docked_at)
	var p := m.player
	var armor := _cells(p, Blocks.ARMOR)
	p.grid.hp[armor[0]] = 1.0
	p.grid.paint[armor[1]] = 3
	var item_cell := Vector3i(-1, -1, -1)
	for i in p.grid.cells.size():
		if p.grid.cells[i] != 0 and not Items.bases_for_block(p.grid.cells[i]).is_empty():
			item_cell = p.grid.coords(i)
			p.grid.items[item_cell] = Items.make_id(Items.bases_for_block(p.grid.cells[i])[0], 0)
			p.design.items[item_cell] = p.grid.items[item_cell]
			break
	_check("board: the starter has a part to fit", item_cell.x >= 0)
	p.goods = {"stahl": 4.0}
	p.cargo = {Blocks.IRON: 2.5}
	_check("rename: the flown ship", Hangar.rename(m.state, 0, "Alpha") == "" and m.state.flown["name"] == "Alpha")
	var shape := _shape(p.grid)
	var design := _shape(p.design)
	var items := p.grid.items.duplicate()
	var id := _add_ship(m, "Bravo")
	var alpha_id := m.state.flown["id"] as int
	_check("store: an id of its own", id > 0 and id != alpha_id and m.state.hangar.size() == 1)
	var sheet := Hangar.find(m.state, id)["sheet"] as Dictionary
	var mine := Hangar.sheet_of_ship(p)
	_check("sheet: every key", sheet.has_all(["class", "length_m", "blocks", "blocks_full", "hp_share", "goods_cap", "ore_cap",
			"accel", "shield", "weapons", "value_cr"]), str(sheet))
	_check("sheet: of the starter", sheet["blocks"] == sheet["blocks_full"] and is_equal_approx(sheet["hp_share"] as float, 1.0)
			and (sheet["value_cr"] as int) > 0 and (sheet["accel"] as float) > 0.0 and is_equal_approx(sheet["goods_cap"] as float, p.cargo_cap), str(sheet))
	_check("sheet: damage shows", (mine["hp_share"] as float) < 1.0, str(mine))
	var bp := Hangar.blueprint(Hangar.find(m.state, id))
	_check("blueprint: grid, design, size, cockpit", bp.has_all(["grid", "design", "voxel_size", "cockpit"])
			and (bp["grid"] as VoxelGrid).count == sheet["blocks"])
	var why := Hangar.board(m, id, false)
	_check("board: done", why == "", why)
	var b := m.player
	_check("board: flies the other ship", b != p and b.alive and b.ejects and m.state.flown["name"] == "Bravo" and m.state.flown["id"] == id)
	_check("board: nothing moved without the tick", b.goods.is_empty() and b.cargo.is_empty())
	_check("board: the old one is on the list", m.state.hangar.size() == 1 and m.state.hangar[0]["name"] == "Alpha"
			and m.state.hangar[0]["id"] == alpha_id and m.state.hangar[0]["station"] == "home" and m.state.hangar[0]["state"] == Hangar.HERE)
	_check("board: everything bound to it", m.ctrl.ship == b and m.cam.ship == b and m.hud.ship == b and m.save.ship == b
			and m.build.player == b)
	_check("board: message names what stayed", _has_note("Alpha") and _has_note("Steel") and _has_note("Iron"), str(_notes))
	await _frames(30)
	_check("board: stays docked", m.docked_at == "home", m.docked_at)
	_check("board: the old node is gone", not is_instance_valid(p))
	why = Hangar.board(m, alpha_id, false)
	_check("board back: done", why == "", why)
	var a := m.player
	_check("board back: cells, hp, rot, paint", _shape(a.grid) == shape)
	_check("board back: design", _shape(a.design) == design)
	_check("board back: goods and ore", a.goods == {"stahl": 4.0} and a.cargo == {Blocks.IRON: 2.5}, "%s %s" % [str(a.goods), str(a.cargo)])
	_check("board back: parts", a.grid.items == items and a.design.items == items, str(a.grid.items))
	_check("board back: name and id", m.state.flown["name"] == "Alpha" and m.state.flown["id"] == alpha_id)
	_check("board back: one ship on the list", m.state.hangar.size() == 1 and m.state.hangar[0]["name"] == "Bravo")


func _test_cargo_split() -> void:
	var m := await _boot_docked()
	var cap := m.player.cargo_cap
	var id := _add_ship(m, "Bravo", {"stahl": cap - 3.0})
	m.player.goods = {"stahl": 5.0, "teile": 1.0}
	m.player.cargo = {Blocks.IRON: 4.0}
	var before := _totals(m)
	var why := Hangar.board(m, id, true)
	_check("cargo: boarded", why == "", why)
	_check("cargo: moved what fits", is_equal_approx(m.player.goods_used(), cap) and is_equal_approx(m.player.cargo.get(Blocks.IRON, 0.0) as float, 4.0),
			"%s %s" % [str(m.player.goods), str(m.player.cargo)])
	_check("cargo: nothing lost or doubled", _same_totals(before, _totals(m)), "%s %s" % [str(before), str(_totals(m))])
	_check("cargo: message names what stayed", _has_note("Left behind") and (_has_note("Steel") or _has_note("Parts")), str(_notes))


func _test_freight() -> void:
	var m := await _boot_docked()
	var cap := m.player.cargo_cap
	var freight := MissionBoard.freight_key(7)
	var full := _add_ship(m, "Full", {"stahl": cap - 2.0})
	var free := _add_ship(m, "Free")
	m.player.goods = {freight: 5.0, "stahl": 1.0}
	var old := m.player
	var why := Hangar.board(m, full, false)
	_check("freight: no room, refused", why.contains("mission cargo") and m.player == old and m.player.goods == {freight: 5.0, "stahl": 1.0}
			and m.state.hangar.size() == 2, why)
	why = Hangar.board(m, free, false)
	_check("freight: comes along without the tick", why == "" and m.player.goods == {freight: 5.0}, "%s %s" % [why, str(m.player.goods)])


func _test_big_ship_stays_docked() -> void:
	var m := await _boot_docked()
	var id := _add_ship(m, "Big", {}, {}, 1.0)
	var back := 0
	var why := Hangar.board(m, id)
	await _frames(20)
	_check("big: boarded and docked", why == "" and m.docked_at == "home" and m.player.voxel_size == 1.0, "%s %s" % [why, m.docked_at])
	for e in m.state.hangar:
		back = e["id"] as int
	why = Hangar.board(m, back)
	await _frames(20)
	_check("big: and back", why == "" and m.docked_at == "home" and m.player.voxel_size == 0.5, "%s %s" % [why, m.docked_at])
	# A ship so long that its berth lies outside the range of the small one.
	id = _add_ship(m, "Huge", {}, {}, 2.5)
	why = Hangar.board(m, id)
	await _frames(20)
	var out := m.player.centre_world().distance_to(m.station.com_world())
	_check("huge: boarded, docked and further out than a small ship docks", why == "" and m.docked_at == "home" and out > Tuning.g().dock_range,
			"%s %s %.0f m" % [why, m.docked_at, out])
	why = Hangar.board(m, back)
	await _frames(20)
	_check("huge: the small one is docked again", why == "" and m.docked_at == "home" and m.player.voxel_size == 0.5, "%s '%s' %.0f m" % [why,
			m.docked_at, m.player.centre_world().distance_to(m.station.com_world())])
	_check("huge: and clear of the hull", not Main.hull_near(m.station, m.player.centre_world(), m.player.built_m * 0.5))


func _test_refusals() -> void:
	var m := await _boot_docked()
	var id := _add_ship(m, "Bravo")
	var away := _add_ship(m, "Away", {}, {}, 0.0, "s%d_0" % m.state.current_system)
	var old := m.player
	_check("refuse: unknown id", Hangar.board(m, 999) != "")
	_check("refuse: it lies elsewhere", Hangar.board(m, away) != "" and Hangar.board_refusal(m, away) != "")
	Hangar.find(m.state, id)["state"] = Hangar.TRANSIT
	_check("refuse: on its way", Hangar.board(m, id) != "")
	Hangar.find(m.state, id)["state"] = Hangar.LOST
	_check("refuse: lost", Hangar.board(m, id) != "")
	Hangar.find(m.state, id)["state"] = Hangar.HERE
	_to_open_space(m)
	await _frames(5)
	_check("refuse: not docked", Hangar.board(m, id) != "")
	m.escape.request_eject("manual")
	await _frames(3)
	_check("refuse: not from the shuttle", Hangar.board(m, id).contains("shuttle"))
	_check("refuse: nothing changed", m.state.hangar.size() == 2 and m.state.flown.is_empty())
	_check("refuse: the ship is still the ship", m.player.is_escape and old != m.player)
	m.state.hangar_seq = 100
	var e := Hangar.find(m.state, id)
	while m.state.hangar.size() < Hangar.MAX_SHIPS:
		Hangar.store(m.state, e["snap"] as Dictionary, "", 0, "home", FactionKits.PLAYER)
	_check("store: full at the cap", Hangar.store(m.state, e["snap"] as Dictionary, "", 0, "home", FactionKits.PLAYER) == 0
			and m.state.hangar.size() == Hangar.MAX_SHIPS)
	_check("store: a ship without a name gets one", (m.state.hangar[-1]["name"] as String) != "")


func _test_rename() -> void:
	var m := await _boot_docked()
	var id := _add_ship(m, "Bravo")
	_check("rename: a listed ship", Hangar.rename(m.state, id, "  Charlie ") == "" and Hangar.find(m.state, id)["name"] == "Charlie")
	_check("rename: empty refused", Hangar.rename(m.state, id, "  ") != "" and Hangar.find(m.state, id)["name"] == "Charlie")
	_check("rename: too long refused", Hangar.rename(m.state, id, "x".repeat(41)) != "")
	_check("rename: unknown refused", Hangar.rename(m.state, 999, "x") != "")


# --- loss ----------------------------------------------------------------------------------------

## Loses the ship in open space and lets the shuttle dock at home.
func _lose_and_rescue(m: Main) -> void:
	_to_open_space(m)
	await _frames(4)
	m.player.drop_cells(_cells(m.player, Blocks.THRUSTER))
	await _frames(10)
	_to_home_dock(m)
	await _frames(10)


func _test_loss_open_space_paid() -> void:
	var m := await _boot()
	m.state.credits = 100000
	m.state.flown = {"id": 0, "name": "Alpha", "debt": {"stahl": 3.0}}
	m.player.goods = {"stahl": 2.0}
	await _lose_and_rescue(m)
	_check("loss paid: rebuilt at once", not m.escape.active() and not m.player.is_escape and m.state.hangar.is_empty()
			and m.state.credits < 100000, "%d %d" % [m.state.hangar.size(), m.state.credits])
	_check("loss paid: cargo and debt stay", m.player.goods == {"stahl": 2.0} and m.state.flown["debt"] == {"stahl": 3.0}
			and m.state.flown["name"] == "Alpha", "%s %s" % [str(m.player.goods), str(m.state.flown)])


## The lasting world keeps no list of ships: rebuilt as ever, for what the purse holds.
func _test_loss_lasting_world() -> void:
	var m := await _boot()
	m.state.credits = 7
	m.state.shared = {"v": 1}
	await _lose_and_rescue(m)
	_check("loss lasting world: rebuilt, the purse emptied, no list", not m.escape.active() and not m.player.is_escape
			and m.state.credits == 0 and m.state.hangar.is_empty(), "%d %d" % [m.state.hangar.size(), m.state.credits])


func _test_loss_no_money() -> void:
	var m := await _boot()
	m.state.credits = 0
	m.state.flown = {"id": 0, "name": "Alpha", "debt": {"stahl": 3.0}}
	var item_cell := Vector3i(-1, -1, -1)
	var p := m.player
	for i in p.grid.cells.size():
		if p.grid.cells[i] != 0 and not Items.bases_for_block(p.grid.cells[i]).is_empty() and p.grid.cells[i] != Blocks.THRUSTER:
			item_cell = p.grid.coords(i)
			p.grid.items[item_cell] = Items.make_id(Items.bases_for_block(p.grid.cells[i])[0], 0)
			p.design.items[item_cell] = p.grid.items[item_cell]
			break
	var design_count := p.design.count
	m.player.goods = {"stahl": 2.0}
	var fee_seen := 0
	_to_open_space(m)
	await _frames(4)
	m.player.drop_cells(_cells(m.player, Blocks.THRUSTER))
	await _frames(10)
	fee_seen = m.escape.rescue_fee()
	_check("loss broke: the shuttle says so", m.escape.next_ship_line("home") == "Rebuild: %d Cr, too much now. A free starter takes you on" % fee_seen,
			m.escape.next_ship_line("home"))
	_to_home_dock(m)
	await _frames(10)
	_check("loss broke: a free starter", not m.escape.active() and not m.player.is_escape and m.player.alive and m.state.credits == 0
			and m.player.grid.count == (Blueprints.player()["grid"] as VoxelGrid).count and m.docked_at == "home",
			"%s %d %s" % [str(m.escape.active()), m.state.credits, m.docked_at])
	_check("loss broke: the lost one is on the list", m.state.hangar.size() == 1 and m.state.hangar[0]["state"] == Hangar.LOST
			and m.state.hangar[0]["name"] == "Alpha", str(m.state.hangar.size()))
	if m.state.hangar.size() != 1:
		return
	var e := m.state.hangar[0]
	var snap := e["snap"] as Dictionary
	_check("loss broke: full fee, more than the purse", e["fee"] == fee_seen and fee_seen > 0, "%s %d" % [str(e["fee"]), fee_seen])
	var kept := Hangar.blueprint(e)
	_check("loss broke: design kept, no damage, no cargo", (kept["grid"] as VoxelGrid).count == design_count
			and (e["sheet"] as Dictionary)["hp_share"] == 1.0 and (snap["goods"] as Dictionary).is_empty() and (snap["cargo"] as Dictionary).is_empty())
	_check("loss broke: parts of the design kept", (kept["grid"] as VoxelGrid).items.has(item_cell), str((kept["grid"] as VoxelGrid).items))
	_check("loss broke: the debt stays with it", e["debt"] == {"stahl": 3.0}, str(e["debt"]))
	_check("loss broke: the rescued cargo is aboard", m.player.goods == {"stahl": 2.0}, str(m.player.goods))
	_check("loss broke: the starter owes for itself", not (m.state.flown.get("debt", {}) as Dictionary).is_empty())
	_check("give up: only a lost ship", Hangar.give_up(m.state, 9999) != "" and m.state.hangar.size() == 1)
	var gone := m.state.hangar.duplicate()
	_check("give up: off the list, nothing paid", Hangar.give_up(m.state, e["id"] as int) == "" and m.state.hangar.is_empty() and m.state.credits == 0)
	m.state.hangar.assign(gone)
	_check("loss broke: message", _has_note("Alpha") and _has_note("list") and _has_note("%d Cr" % fee_seen), str(_notes))
	var id := e["id"] as int
	var why := Hangar.rebuild(m.state, id)
	_check("rebuild: not without the money", why != "" and m.state.credits == 0 and e["state"] == Hangar.LOST, why)
	m.state.credits = fee_seen + 10
	why = Hangar.rebuild(m.state, id)
	_check("rebuild: fee taken, on its way home", why == "" and m.state.credits == 10 and e["state"] == Hangar.TRANSIT
			and e["station"] == "home" and e["system"] == m.state.galaxy.home_id
			and is_equal_approx(e["arrives"] as float, m.state.world_time + 60.0), "%s %d" % [why, m.state.credits])
	_check("rebuild: not twice", Hangar.rebuild(m.state, id) != "" and m.state.credits == 10)
	m.state.world_time += 59.0
	await _frames(125)  # past the 60 s, and one more of the once-a-second ticks
	_check("rebuild: ready after 60 s, and said", e["state"] == Hangar.HERE and _has_note("has arrived at home station"), str(_notes))
	why = Hangar.board(m, id)
	_check("rebuild: boarded, debt back with it", why == "" and m.state.flown["debt"] == {"stahl": 3.0} and m.state.flown["name"] == "Alpha", why)


func _test_loss_at_dock_no_money() -> void:
	var m := await _boot_docked()
	m.state.credits = 0
	m.player.goods = {"stahl": 2.0}
	m.player.drop_cells(_cells(m.player, Blocks.THRUSTER))
	await _frames(10)
	_check("loss at dock: a starter, the ship on the list", not m.escape.active() and not m.player.is_escape and m.state.hangar.size() == 1
			and m.state.hangar[0]["state"] == Hangar.LOST and m.player.goods == {"stahl": 2.0} and m.docked_at == "home",
			"%d %s %s" % [m.state.hangar.size(), str(m.player.goods), m.docked_at])


func _test_loss_second_ship() -> void:
	var m := await _boot()
	m.state.credits = 100000
	var id := _add_ship(m, "Bravo", {"stahl": 4.0})
	m.player.goods = {"stahl": 2.0, "teile": 1.0}
	await _lose_and_rescue(m)
	_check("loss with a second ship: boards it", not m.escape.active() and m.state.flown["id"] == id and m.state.flown["name"] == "Bravo"
			and m.state.credits == 100000, "%s %d" % [str(m.state.flown), m.state.credits])
	_check("loss with a second ship: both holds in it", m.player.goods == {"stahl": 6.0, "teile": 1.0}, str(m.player.goods))
	_check("loss with a second ship: the lost one waits", m.state.hangar.size() == 1 and m.state.hangar[0]["state"] == Hangar.LOST
			and (m.state.hangar[0]["fee"] as int) > 0)


func _test_loss_creative_second_ship() -> void:
	var m := await _boot(GameState.new_game(1))
	m.state.creative = true
	m.state.credits = 5
	_add_ship(m, "Bravo")
	await _lose_and_rescue(m)
	var lost := m.state.hangar.filter(func(e: Dictionary) -> bool: return e["state"] == Hangar.LOST)
	_check("creative: the lost one is on the list", lost.size() == 1)
	if lost.size() == 1:
		var why := Hangar.rebuild(m.state, (lost[0] as Dictionary)["id"] as int)
		_check("creative: rebuild is free", why == "" and m.state.credits == 5, "%s %d" % [why, m.state.credits])


# --- bring ---------------------------------------------------------------------------------------

func _test_bring() -> void:
	var m := await _boot_docked()
	var home := m.state.galaxy.home_id
	var far := -1
	for i in m.state.galaxy.systems.size():
		if m.state.galaxy.route(i, home, m.state).size() == 3:
			far = i
			break
	_check("bring: a system two gates away", far >= 0)
	var id := _add_ship(m, "Far", {"stahl": 1.0}, {}, 0.0, "s%d_0" % far, far)
	var q := Hangar.bring_quote(m.state, id, home)
	_check("bring: quote", q == {"cr": 300, "seconds": 180.0, "gates": 2}, str(q))
	m.state.credits = 299
	var why := Hangar.bring(m.state, id, home, "home")
	_check("bring: not without the money", why != "" and m.state.credits == 299 and Hangar.find(m.state, id)["station"] == "s%d_0" % far, why)
	m.state.credits = 1000
	why = Hangar.bring(m.state, id, home, "home")
	var e := Hangar.find(m.state, id)
	_check("bring: paid, on its way", why == "" and m.state.credits == 700 and e["state"] == Hangar.TRANSIT and e["station"] == "home", why)
	_check("bring: not twice", Hangar.bring(m.state, id, home, "home") != "" and m.state.credits == 700)
	_check("bring: cannot be boarded on the way", Hangar.board(m, id) != "")
	# Across a save and a load.
	var text := JSON.stringify(m.state.to_dict())
	var gs := GameState.from_dict(JSON.parse_string(text) as Dictionary)
	var le := Hangar.find(gs, id)
	_check("bring save: the entry comes back", not le.is_empty() and le["state"] == Hangar.TRANSIT and le["system"] == home
			and gs.hangar_seq == m.state.hangar_seq, str(le.get("state")))
	gs.world_time += 179.0
	_check("bring save: not yet", Hangar.tick(gs).is_empty())
	gs.world_time += 2.0
	var got := Hangar.tick(gs)
	_check("bring save: arrives", got.size() == 1 and got[0]["id"] == id and le["state"] == Hangar.HERE and Hangar.tick(gs).is_empty())
	var m2 := await _boot(gs)
	_to_home_dock(m2)
	await _frames(8)
	why = Hangar.board(m2, id)
	_check("bring save: boarded after the load", why == "" and m2.player.goods == {"stahl": 1.0}, "%s %s" % [why, str(m2.player.goods)])
	var same := Hangar.bring_quote(m2.state, (m2.state.hangar[0]["id"] as int), home)
	_check("bring: within a system no gate", same == {"cr": 0, "seconds": 0.0, "gates": 0}, str(same))
	m2.state.creative = true
	var far_id := _add_ship(m2, "Far2", {}, {}, 0.0, "s%d_0" % far, far)
	var credits := m2.state.credits
	why = Hangar.bring(m2.state, far_id, home, "home")
	_check("bring creative: free and at once", why == "" and m2.state.credits == credits and Hangar.find(m2.state, far_id)["state"] == Hangar.HERE, why)


# --- sell ----------------------------------------------------------------------------------------

func _test_sell() -> void:
	var m := await _boot_docked()
	var id := _add_ship(m, "Bravo", {"stahl": 2.0})
	var clean := _add_ship(m, "Clean")
	var e := Hangar.find(m.state, clean)
	var value := (e["sheet"] as Dictionary)["value_cr"] as int
	_check("sell: half the value", Hangar.sell_quote(m.state, clean) == floori(value * 0.5), "%d %d" % [Hangar.sell_quote(m.state, clean), value])
	e["debt"] = {"stahl": 10.0}
	_check("sell: minus the debt", Hangar.sell_quote(m.state, clean) == floori((value - 120) * 0.5))
	e["debt"] = {"stahl": 100000.0}
	_check("sell: never below zero", Hangar.sell_quote(m.state, clean) == 0)
	e["debt"] = {}
	var credits := m.state.credits
	var why := Hangar.sell(m.state, id, {})
	_check("sell: not with goods aboard", why == "Empty its hold first" and m.state.hangar.size() == 2 and m.state.credits == credits, why)
	Hangar.rename(m.state, 0, "Mine")
	why = Hangar.sell(m.state, m.state.flown["id"] as int, {})
	_check("sell: not the ship he flies", why != "" and m.state.credits == credits, why)
	why = Hangar.sell(m.state, clean, {"id": "s0_1", "kind": NpcStation.Kind.SHIPYARD, "faction": "guild"})
	_check("sell: it must lie there", why != "" and m.state.hangar.size() == 2, why)
	why = Hangar.sell(m.state, clean, {"id": "home", "kind": NpcStation.Kind.OUTPOST, "faction": "guild"})
	_check("sell: only at a yard", why != "" and m.state.hangar.size() == 2, why)
	_check("sell: the reason is there before he tries", Hangar.sell_refusal(m.state, id, {}) == "Empty its hold first"
			and Hangar.sell_refusal(m.state, clean, {}) == "" and m.state.credits == credits)
	why = Hangar.sell(m.state, clean, {})
	_check("sell: at home", why == "" and m.state.hangar.size() == 1 and m.state.credits == credits + floori(value * 0.5), why)


# --- debt ----------------------------------------------------------------------------------------

func _test_debt() -> void:
	var debt := {"stahl": 3.0}
	_check("pay_debt: part", Hangar.pay_debt(debt, "stahl", 2.0) == 0.0 and debt == {"stahl": 1.0}, str(debt))
	_check("pay_debt: the rest comes back", Hangar.pay_debt(debt, "stahl", 5.0) == 4.0 and debt.is_empty(), str(debt))
	_check("pay_debt: nothing owed", Hangar.pay_debt(debt, "teile", 2.0) == 2.0 and debt.is_empty())
	var m := await _boot_docked()
	var p := m.player
	var cell := Vector3i(-1, -1, -1)
	var cost := {}
	for i in p.grid.cells.size():
		var id := p.grid.cells[i]
		if id != Blocks.HULL and id != Blocks.ARMOR:
			continue
		var c := p.grid.coords(i)
		var one: Array[Vector3i] = [c]
		if not p.would_disconnect_cells(one):
			cell = c
			cost = Economy.cost_of(id)
			break
	_check("debt: a block to take off", cell.x >= 0 and not cost.is_empty())
	var item := cost.keys()[0] as String
	var units := cost[item] as float
	for k: String in cost:
		m.station.storage[k] = 50.0
	var owed := units * 0.5
	m.state.flown = {"id": 0, "name": "Used", "debt": {item: owed}}
	var cells: Array[Vector3i] = [cell]
	var r := m.build.cmd_remove("ship", cells)
	_check("debt: removed", r.ok, r.reason)
	_check("debt: the refund pays the debt first", is_equal_approx(m.station.amount(item), 50.0 + units - owed)
			and (m.state.flown["debt"] as Dictionary).is_empty(), "%s %s" % [str(m.station.amount(item)), str(m.state.flown)])
	r = m.build.cmd_undo("ship")
	_check("debt: undo takes what arrived and restores the debt", r.ok and is_equal_approx(m.station.amount(item), 50.0)
			and m.state.flown["debt"] == {item: owed}, "%s %s %s" % [r.reason, str(m.station.amount(item)), str(m.state.flown)])
	r = m.build.cmd_redo("ship")
	_check("debt: redo pays it again", r.ok and is_equal_approx(m.station.amount(item), 50.0 + units - owed)
			and (m.state.flown["debt"] as Dictionary).is_empty(), "%s %s %s" % [r.reason, str(m.station.amount(item)), str(m.state.flown)])
	r = m.build.cmd_undo("ship")
	# All of the refund goes to the debt.
	m.state.flown["debt"] = {item: units * 3.0}
	var have := m.station.amount(item)
	r = m.build.cmd_remove("ship", cells)
	_check("debt: nothing arrives while he owes more", r.ok and is_equal_approx(m.station.amount(item), have)
			and m.state.flown["debt"] == {item: units * 2.0}, "%s %s" % [str(m.station.amount(item)), str(m.state.flown)])
	r = m.build.cmd_undo("ship")
	_check("debt: and the step back gives nothing away", r.ok and is_equal_approx(m.station.amount(item), have)
			and m.state.flown["debt"] == {item: units * 3.0}, "%s %s" % [str(m.station.amount(item)), str(m.state.flown)])
	# What he puts in himself comes back whole, whatever the hull owes.
	r = m.build.cmd_remove("ship", cells)
	var due := {item: units * 2.0}
	r = m.build.cmd_place("ship", cells, PackedByteArray([Blocks.HULL]), PackedByteArray([0]), PackedByteArray([0]))
	var paid := have - m.station.amount(item)
	_check("own: placed and paid", r.ok and paid > 0.0 and m.state.flown.get("own", {}) == {item: paid}, "%s %s" % [r.reason, str(m.state.flown)])
	r = m.build.cmd_remove("ship", cells)
	_check("own: taken off again it comes back whole", r.ok and is_equal_approx(m.station.amount(item), have) and m.state.flown["debt"] == due
			and not m.state.flown.has("own"), "%s %s" % [str(m.station.amount(item)), str(m.state.flown)])
	r = m.build.cmd_undo("ship")
	_check("own: undo of that", r.ok and is_equal_approx(m.station.amount(item), have - paid) and m.state.flown.get("own", {}) == {item: paid}
			and m.state.flown["debt"] == due, "%s %s" % [str(m.station.amount(item)), str(m.state.flown)])
	r = m.build.cmd_undo("ship")
	_check("own: undo of placing", r.ok and is_equal_approx(m.station.amount(item), have) and not m.state.flown.has("own")
			and m.state.flown["debt"] == due, "%s %s" % [str(m.station.amount(item)), str(m.state.flown)])
	r = m.build.cmd_redo("ship")
	r = m.build.cmd_redo("ship")
	_check("own: both again", r.ok and is_equal_approx(m.station.amount(item), have) and not m.state.flown.has("own")
			and m.state.flown["debt"] == due, "%s %s" % [str(m.station.amount(item)), str(m.state.flown)])
	r = m.build.cmd_place("ship", cells, PackedByteArray([Blocks.HULL]), PackedByteArray([0]), PackedByteArray([0]))
	var other := _add_ship(m, "Other")
	_check("own: goes with the ship onto the list and back", Hangar.board(m, other) == "" and m.state.hangar[0].get("own", {}) == {item: paid}
			and not m.state.flown.has("own") and Hangar.board(m, m.state.hangar[0]["id"] as int) == "" and m.state.flown.get("own", {}) == {item: paid},
			str(m.state.flown))


# --- saves ---------------------------------------------------------------------------------------

func _test_old_save() -> void:
	var m := await _boot()
	var d := m.state.to_dict()
	for k: String in ["hangar", "hangar_seq", "flown", "yard", "hulls_sold"]:
		d.erase(k)
	var gs := GameState.from_dict(JSON.parse_string(JSON.stringify(d)) as Dictionary)
	_check("old save: no ships, no flown entry", gs.hangar.is_empty() and gs.hangar_seq == 0 and gs.flown.is_empty())


## A save made while he is in the shuttle, without the new fields.
func _test_save_in_shuttle() -> void:
	var m := await _boot()
	m.state.credits = 0
	_to_open_space(m)
	await _frames(4)
	m.player.drop_cells(_cells(m.player, Blocks.THRUSTER))
	await _frames(10)
	m.save.capture()
	var d := m.state.to_dict()
	for k: String in ["hangar", "hangar_seq", "flown"]:
		d.erase(k)
	var gs := GameState.from_dict(JSON.parse_string(JSON.stringify(d)) as Dictionary)
	var m2 := await _boot(gs)
	await _frames(5)
	_check("shuttle save: still in the shuttle", m2.escape.active())
	_to_home_dock(m2)
	await _frames(10)
	_check("shuttle save: rescued, the lost one on the list", not m2.escape.active() and not m2.player.is_escape
			and m2.state.hangar.size() == 1 and m2.state.hangar[0]["state"] == Hangar.LOST and (m2.state.hangar[0]["name"] as String) != "",
			"%s %d" % [str(m2.escape.active()), m2.state.hangar.size()])


# --- many boardings ------------------------------------------------------------------------------

func _test_random_boardings() -> void:
	# The home dock would unload the ore of the flown ship while we count.
	var rate := Tuning.g().unload_rate
	Tuning.g().unload_rate = 0.0
	var m := await _boot_docked()
	_add_ship(m, "Bravo", {"stahl": 30.0, "teile": 8.0}, {Blocks.IRON: 20.0})
	_add_ship(m, "Charlie", {"stahl": 5.5, MissionBoard.freight_key(3): 4.0}, {Blocks.CRYSTAL: 12.0}, 1.0)
	_add_ship(m, "Delta")
	m.player.goods = {"stahl": 12.0, "elektronik": 3.0}
	m.player.cargo = {Blocks.IRON: 7.5}
	Hangar.rename(m.state, 0, "Alpha")
	var before := _totals(m)
	var rng := Galaxy.make_rng(Galaxy.mix(1, 4711))
	var bad: Array[String] = []
	var done := 0
	for i in 20:
		var e := m.state.hangar[rng.randi_range(0, m.state.hangar.size() - 1)]
		var why := Hangar.board(m, e["id"] as int, rng.randf() < 0.7)
		if why == "":
			done += 1
		elif not why.contains("mission cargo"):
			bad.append(why)
		await _frames(3)
		if m.state.hangar.size() != 3 or not _same_totals(before, _totals(m)) or m.docked_at != "home":
			bad.append("step %d: %d ships, %s, docked '%s'" % [i, m.state.hangar.size(), str(_totals(m)), m.docked_at])
			break
	var names: Array[String] = [m.state.flown["name"] as String]
	for e in m.state.hangar:
		names.append(e["name"] as String)
	names.sort()
	_check("random: ship count and goods constant over 20 boardings", bad.is_empty() and done >= 10, "%d done, %s" % [done, str(bad)])
	_check("random: the same four ships", names == (["Alpha", "Bravo", "Charlie", "Delta"] as Array[String]), str(names))
	Tuning.g().unload_rate = rate
