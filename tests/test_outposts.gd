extends SceneTree
## Outposts (docs/plan-sandbox-5-outposts.md): a second station of his own in another system. It is founded,
## docked at, filled, saved, loaded, left by a jump and entered again, and the home station is untouched by it.

var _failed := 0
var _scratch := ""


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	InputSetup.install()
	_run.call_deferred()


func _check(name: String, ok: bool, reason := "") -> void:
	if not ok:
		_failed += 1
	print(("ok   " if ok else "FAIL ") + name + ("" if ok or reason == "" else " (%s)" % reason))


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _boot(state: GameState) -> Main:
	StartScreen.shown = true
	Main.boot_state = state
	SaveGame.dir_override = _scratch
	var m := (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(m)
	current_scene = m
	await _frames(4)
	return m


## Jumps without the checks of the drive (range, cooldown) and waits for the arrival.
func _jump(m: Main, target: int) -> void:
	m.jump._begin(target, true, 0.05)
	for i in 3000:
		await physics_frame
		if m.jump.state == JumpController.State.IDLE and m.state.current_system == target:
			return


func _foreign(state: GameState) -> int:
	for i in state.galaxy.systems.size():
		var info := state.galaxy.get_system(i)
		if i == state.galaxy.home_id:
			continue
		if info.faction != "" and state.standing(info.faction) == GameState.Standing.HOSTILE:
			continue
		return i
	return -1


## Founds at the first free spot: {"id": String, "pos": Vector3, "why": String}.
func _found(m: Main, sys: int, name: String) -> Dictionary:
	var why := ""
	for k in 40:
		var pos := Vector3(0.0, 900.0 + 60.0 * k, 0.0).rotated(Vector3.FORWARD, 0.4 * k)
		var res := m.outposts.found(sys, pos, Basis(Vector3.UP, 0.7), Blueprints.station(), name)
		if res[0] != "":
			return {"id": res[0] as String, "pos": pos, "why": ""}
		why = res[1] as String
	return {"id": "", "pos": Vector3.ZERO, "why": why}


func _dock_at(m: Main, st: Station) -> void:
	var p := m.player
	var away := st.global_transform.basis.z
	p.global_position = st.com_world() + away * (st.dock_range(p) * 0.85)
	p.linear_velocity = Vector3.ZERO
	p.angular_velocity = Vector3.ZERO
	p.reset_physics_interpolation()
	await _frames(5)


## What must survive of an outpost, as one string.
func _print_of(st: Station) -> String:
	var snap := SaveGame.station_snapshot(st)
	var keys: Array = (snap["storage"] as Dictionary).keys()
	keys.sort()
	var stock := ""
	for k: String in keys:
		stock += "%s=%.3f;" % [k, (snap["storage"] as Dictionary)[k] as float]
	return JSON.stringify({"grid": snap["grid"], "storage": stock, "factory": snap["factory"],
			"design": st.design.size(), "level": snap["shipyard_level"]})


func _home_of(m: Main) -> String:
	var s := m.save.capture()
	return JSON.stringify(s.home["station"])


func _run() -> void:
	_scratch = OS.get_environment("XDG_DATA_HOME").path_join("outposts_saves")
	DirAccess.make_dir_recursive_absolute(_scratch)
	await _proof()
	await _docking()
	await _lost()
	await _take_down()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _proof() -> void:
	var m: Main = await _boot(MpScenario.new_state(1, "home"))
	var home := m.station
	# The home factory is switched off so that the home cannot change by itself while the test runs.
	for id in Economy.producers():
		for c: Vector3i in home._anchors.get(id, []) as Array:
			home.factory_off[c] = true
	home.refresh_counts(true)
	var sys := _foreign(m.state)
	_check("a foreign system exists", sys >= 0)

	var all_before := JSON.stringify(m.save.capture().home)
	var made := _found(m, sys, "Far Reach")
	var id := made["id"] as String
	_check("founded", id == "o%d_1" % sys, "%s / %s" % [id, made["why"]])
	_check("home untouched by founding, byte for byte", JSON.stringify(m.save.capture().home) == all_before)
	_check("Main.station is home", m.station == home)
	var home_station_before := _home_of(m)
	var st := m.outposts.body(id)
	_check("body exists while away", st != null and not st.is_inside_tree() and st.is_alive())
	if st == null:
		return
	_check("starts with an empty storage", st.storage.values().all(func(v: float) -> bool: return v == 0.0), str(st.storage))
	_check("own_station", m.own_station(id) == st and m.own_station("home") == home and m.own_station("s1_0") == null)
	_check("dock_body", m.dock_body(id) == st and m.dock_body("home") == home)

	await _jump(m, sys)
	_check("in the foreign system", m.state.current_system == sys)
	_check("in the tree there", st.is_inside_tree() and m.outposts.here() == st and m.system.is_ancestor_of(st))
	_check("Main.station is still home", m.station == home)
	_check("turrets of his team", (st.get_node_or_null(^"TurretSystem") as TurretSystem) != null and st.team == 0)

	for pid in Economy.producers():
		for c: Vector3i in st._anchors.get(pid, []) as Array:
			st.factory_off[c] = true
	st.refresh_counts(true)
	st.factory_keep[Economy.IRON_ORE] = 7.0
	await _dock_at(m, st)
	_check("docked at the outpost", m.docked_at == id, m.docked_at)
	m.player.cargo[Blocks.IRON] = 40.0
	for i in 600:
		await physics_frame
		if (m.player.cargo.get(Blocks.IRON, 0.0) as float) <= 0.0:
			break
	_check("ore unloads into its storage", absf(st.amount(Economy.IRON_ORE) - 40.0) < 0.01, str(st.amount(Economy.IRON_ORE)))
	_check("rename", m.outposts.rename(id, "Cold Harbour") == "")
	_check("Main.station is still home", m.station == home)

	var want := _print_of(st)
	_check("save", m.save.write("proof") == OK, SaveGame.last_error)
	var saved := SaveGame.read(SaveGame.path_of("proof"))
	_check("read", saved != null, SaveGame.last_error)
	await MpBoot.free_main(m)
	_check("freed with the scene", not is_instance_valid(st))
	m = await _boot(saved)
	await _frames(6)
	home = m.station
	st = m.outposts.body(id)
	_check("loaded: there", st != null and st.is_inside_tree() and m.outposts.here() == st)
	if st == null:
		return
	_check("loaded: the same grid, storage, factory, design", _print_of(st) == want)
	_check("loaded: the name", (Outposts.entry(m.state, id).get("name", "") as String) == "Cold Harbour")
	_check("loaded: home the same", _home_of(m) == home_station_before)

	await _jump(m, m.state.galaxy.home_id)
	_check("left: out of the tree, alive", is_instance_valid(st) and not st.is_inside_tree() and st.is_alive())
	_check("left: nothing here", m.outposts.here() == null)
	_check("left: Main.station is home", m.station == home)
	await _frames(120)
	await _jump(m, sys)
	_check("entered again", is_instance_valid(st) and st.is_inside_tree() and m.outposts.here() == st)
	_check("entered again: the same grid, storage, factory, design", _print_of(st) == want)
	_check("entered again: the name", (Outposts.entry(m.state, id).get("name", "") as String) == "Cold Harbour")
	_check("home the same at the end", _home_of(m) == home_station_before)
	_check("Main.station is home at the end", m.station == home)
	await MpBoot.free_main(m)


## A game with an outpost in a foreign system, the player there and docked: {"m", "sys", "id", "st"}.
func _at_outpost(title: String) -> Dictionary:
	var m: Main = await _boot(MpScenario.new_state(1, "home"))
	m.state.credits = 100000
	var sys := _foreign(m.state)
	var id := _found(m, sys, title)["id"] as String
	await _jump(m, sys)
	var st := m.outposts.body(id)
	await _dock_at(m, st)
	return {"m": m, "sys": sys, "id": id, "st": st}


func _docking() -> void:
	var w: Dictionary = await _at_outpost("Cold Harbour")
	var m := w["m"] as Main
	var id := w["id"] as String
	var sys := w["sys"] as int
	var st := w["st"] as Station
	_check("docked", m.docked_at == id and m.seats.local_seat().docked_at == id, "%s / %s" % [m.docked_at, m.seats.local_seat().docked_at])

	# Trade: found like a station, nothing is bought or sold.
	var entry := Trade.entry_of(m.state, id)
	_check("Trade finds it", not entry.is_empty() and (entry["kind"] as int) == NpcStation.Kind.OWN and Trade.system_of(id) == sys)
	_check("its title is its name", Trade.station_title(m.state, entry).contains("Cold Harbour"), Trade.station_title(m.state, entry))
	_check("entries_in", Outposts.entries_in(m.state, sys).size() == 1 and Outposts.entries_in(m.state, sys + 1).is_empty()
			and Outposts.all(m.state).size() == 1)
	var info := m.state.galaxy.get_system(sys)
	var sell := Trade.sell_problem(m.state, m.player, entry, info, Economy.IRON_ORE, 1.0)
	var buy := Trade.buy_problem(m.state, m.player, entry, info, Economy.IRON_ORE, 1.0)
	_check("selling refused", sell == "Nobody trades here", sell)
	_check("buying refused", buy == "Nobody trades here", buy)
	_check("no missions there", m.missions.offers(id).is_empty())
	m.state.price_seen.get_or_add(id, {})
	var view := EconView.of(m)
	_check("no price book row", PriceBook.stations(view, "local").all(func(r: Dictionary) -> bool: return (r["id"] as String) != id))
	_check("no market", Market.trades(entry, m.state).is_empty() and Market.site_of(m.state, entry) == null)
	m.state.price_seen.erase(id)

	# Commands: undock, dock again, no yard.
	var res := Commands.of(m).submit("local", "undock", {}, "ui")
	_check("undock command", res.ok, res.reason)
	res = Commands.of(m).submit("local", "dock", {"station": id}, "ui")
	await _frames(3)
	_check("dock command", m.docked_at == id, "%s %s" % [res.code, res.reason])
	_check("seat stays docked", m.seats.local_seat().docked_at == id)

	# Ships of the list: brought there, boarded there.
	var snap := m.save._ship_snapshot(m.player)
	var ship := Hangar.store(m.state, snap, "Spare", m.state.galaxy.home_id, "home", FactionKits.PLAYER)
	var why := Hangar.bring(m.state, ship, sys, id)
	_check("brought there", why == "", why)
	m.state.world_time += 100000.0
	Hangar.tick(m.state)
	_check("it lies there", Hangar.here(m.state, id).size() == 1)
	_check("the place has its name", Hangar.place_name(m.state, id).contains("Cold Harbour"), Hangar.place_name(m.state, id))
	_check("boarding allowed", Hangar.board_refusal(m, ship) == "", Hangar.board_refusal(m, ship))
	why = Hangar.board(m, ship)
	await _frames(5)
	_check("boarded", why == "", why)
	_check("still docked there, the old one lies there", m.docked_at == id and Hangar.here(m.state, id).size() == 1, m.docked_at)
	_check("take down refused while ships lie there", m.outposts.take_down(id).begins_with("Your ships lie there"), m.outposts.take_down(id))

	# Escape: it is a friendly dock.
	_check("friendly for a rescue", m.escape._dock_friendly(id))
	_check("nearest dock", (m.escape.nearest_dock().get("id", "") as String) == id, str(m.escape.nearest_dock()))

	# Autopilot knows the way.
	var ctx := AutopilotCtx.new()
	ctx.main = m
	_check("autopilot finds its body", ctx.station_body(id) == st)
	await _jump(m, m.state.galaxy.home_id)
	_check("no body from another system", ctx.station_body(id) == null)
	_check("not docked after leaving", m.docked_at == "", m.docked_at)
	_check("travel knows where it is", TravelExec._has_station(m, sys, id) and not TravelExec._has_station(m, m.state.galaxy.home_id, id))

	# A lasting world has none.
	m.state.shared["v"] = 1
	var made := m.outposts.found(sys + 1, Vector3(0, 900, 0), Basis.IDENTITY, Blueprints.station(), "Nope")
	_check("lasting world refused", (made[0] as String) == "" and (made[1] as String) == ShipCommands.refusal(m), str(made))
	m.state.shared.clear()
	var again := m.outposts.found(sys, Vector3(0, 900, 0), Basis.IDENTITY, Blueprints.station(), "Nope")
	_check("one per system", (again[0] as String) == "" and (again[1] as String) != "", str(again))
	var home := m.outposts.found(m.state.galaxy.home_id, Vector3(0, 900, 0), Basis.IDENTITY, Blueprints.station(), "Nope")
	_check("not at home", (home[0] as String) == "", str(home))
	await MpBoot.free_main(m)


func _loot(m: Main, item: String) -> float:
	var n := 0.0
	for c: Node in m.system.find_children("*", "LootContainer", true, false):
		n += (c as LootContainer).goods.get(item, 0.0) as float
	return n


func _lost() -> void:
	var w: Dictionary = await _at_outpost("Short Lived")
	var m := w["m"] as Main
	var id := w["id"] as String
	var st := w["st"] as Station
	st.storage[Economy.STEEL] = 25.0
	var ship := Hangar.store(m.state, m.save._ship_snapshot(m.player), "Spare", w["sys"] as int, id, FactionKits.PLAYER)
	var notes: Array[String] = []
	m.events.notify.connect(func(text: String, _l: int, _a: String) -> void: notes.append(text))
	# By damage, the way a fight does it: only the damage tick tells a station that its core went.
	st.damage_sphere(st.cell_world(st.anchor), 6.0, 100000.0, 1.0, 1.0, null)
	await _frames(5)
	_check("gone", m.state.outposts.is_empty() and m.outposts.body(id) == null and Trade.entry_of(m.state, id).is_empty())
	_check("notice", notes.any(func(t: String) -> bool: return t.contains("Short Lived")), str(notes))
	_check("its goods drift", absf(_loot(m, Economy.STEEL) - 25.0) < 0.01, str(_loot(m, Economy.STEEL)))
	_check("the ship there went home", (Hangar.find(m.state, ship)["station"] as String) == "home")
	_check("not docked at what is gone", m.docked_at == "", m.docked_at)
	await MpBoot.free_main(m)


func _take_down() -> void:
	var w: Dictionary = await _at_outpost("Packed Up")
	var m := w["m"] as Main
	var id := w["id"] as String
	var st := w["st"] as Station
	var worth := Outposts.block_goods(st.grid)
	_check("blocks are worth goods", not worth.is_empty())
	st.storage[Economy.STEEL] = 5.0
	var why := m.outposts.take_down(id)
	_check("first the blocks go into the storage", why.begins_with("Its blocks are in its storage"), why)
	st = m.outposts.body(id)
	_check("still there, its core", st != null and st.is_inside_tree() and st.is_alive() and st.grid.count < 100,
			str(st.grid.count) if st != null else "gone")
	var all_in := true
	for item: String in worth:
		var want := (worth[item] as float) + (5.0 if item == Economy.STEEL else 0.0)
		all_in = all_in and absf(st.amount(item) - want) < 0.01
	_check("every block's worth is there", all_in, str(st.storage))
	why = m.outposts.take_down(id)
	_check("not while it holds goods", why == "Empty its storage first", why)
	for item: String in st.storage.keys():
		st.storage[item] = 0.0
	why = m.outposts.take_down(id)
	await _frames(3)
	_check("taken down", why == "" and m.state.outposts.is_empty() and m.outposts.body(id) == null and m.outposts.here() == null, why)
	await MpBoot.free_main(m)
