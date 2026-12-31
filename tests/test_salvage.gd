extends SceneTree
## Salvage: what cutting a wreck gives, the pump, what is kept of a galaxy wreck, old hulks, the `mine` intent. Real Main
## scene away from home, headless. Run (scratch save folder, never the real one):
## XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_salvage.gd

const DIR := "/tmp/voxelraum_test_salvage/"

var _failed := 0
var _main: Main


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
	DirAccess.make_dir_recursive_absolute(DIR)
	SaveGame.dir_override = DIR
	_test_content()
	_test_hulk_grid()
	_test_scan()
	await _test_wreck()
	await _test_hulk()
	await _end()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _end() -> void:
	if _main != null and is_instance_valid(_main):
		_main.queue_free()
		await process_frame
		await process_frame
	_main = null
	current_scene = null
	Main.boot_state = null
	UiModal.reset()


func _boot(gs: GameState, system_id: int) -> Main:
	await _end()
	gs.current_system = system_id
	gs.visit(system_id)
	Main.boot_state = gs
	_main = (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(_main)
	current_scene = _main
	await _frames(3)
	_main.traffic.use_worker = false
	await _frames(4)
	return _main


static func _hulk_entry(gs: GameState, info: SystemInfo) -> Dictionary:
	for e in SystemContent.describe(info, gs.galaxy).stations:
		if (e.get("section", "") as String).begins_with(Salvage.HULK_PREFIX):
			return e
	return {}


func _test_content() -> void:
	var seen := {}
	var total := {}
	var guarded := 0
	var hulks := 0
	for gseed: int in [1, 2, 3, 4, 5, 6, 7, 8]:
		var gs := GameState.new_game(gseed)
		for s in gs.galaxy.systems:
			total[s.ring] = (total.get(s.ring, 0) as int) + 1
			var e := _hulk_entry(gs, s)
			if e.is_empty():
				continue
			seen[s.ring] = (seen.get(s.ring, 0) as int) + 1
			hulks += 1
			if (e["guards"] as int) > 0:
				guarded += 1
			if hulks == 1:
				_check("hulk: the same for the same seed", _hulk_entry(gs, s) == e)
	_check("hulk: none inside ring 3", not seen.has(0) and not seen.has(1) and not seen.has(2), str(seen))
	var r3 := float(seen.get(3, 0) as int) / (total[3] as int)
	var r6 := float(seen.get(6, 0) as int) / (total[6] as int)
	_check("hulk: rarer than one in six in ring 3", r3 > 0.02 and r3 < 1.0 / 6.0, str(r3))
	_check("hulk: about one in three at most in ring 6, more than ring 3", r6 > r3 and r6 < 0.37, str(r6))
	_check("hulk: pirates in about half", float(guarded) / hulks > 0.3 and float(guarded) / hulks < 0.7, "%d/%d" % [guarded, hulks])


func _test_hulk_grid() -> void:
	for what: String in ["cruiser/shipwrights", "capital/cranefolk"]:
		for sd in 4:
			var whole := (Fleet.blueprint(what.get_slice("/", 0), what.get_slice("/", 1), sd)["grid"] as VoxelGrid)
			var g := StationComposer.compose_wreck(Salvage.HULK_PREFIX + what, sd)
			var again := StationComposer.compose_wreck(Salvage.HULK_PREFIX + what, sd)
			var share := float(g.count) / whole.count
			_check("hulk grid %s %d: same bytes, damaged, no core or light" % [what, sd], g.cells == again.cells and share > 0.45
				and share < 0.95 and g.count_of(Blocks.CORE) == 0 and g.count_of(Blocks.LIGHT) == 0, "%d of %d" % [g.count, whole.count])


## The count per block id pays what a walk over every cell pays, whole ship and torn hulk alike.
func _test_scan() -> void:
	var grids := {"fighter": Fleet.blueprint("fighter", "pirates", 1)["grid"], "cruiser": Fleet.blueprint("cruiser", "cranefolk", 2)["grid"],
		"hulk": StationComposer.compose_wreck(Salvage.HULK_PREFIX + "capital/cranefolk", 3)}
	for what: String in grids:
		var s := Salvage.new()
		var t0 := Time.get_ticks_usec()
		s._scan(grids[what] as VoxelGrid)
		var took := Time.get_ticks_usec() - t0
		var total := {}
		var paying := PackedInt32Array()
		for i in s._cells.size():
			var y := s.yield_of(i) if s._cells[i] != 0 else {}
			if not y.is_empty():
				paying.append(i)
			for item: String in y:
				total[item] = (total.get(item, 0.0) as float) + (y[item] as float)
		for item: String in total:
			total[item] = floorf((total[item] as float) + 0.001)
		_check("scan %s (%d us): pays what its cells pay" % [what, took], s._cap == total and total.size() > 2, "%s / %s" % [s._cap, total])
		_check("scan %s: the same paying cells" % what, s._priced_cells() == paying and paying.size() > 50, str(paying.size()))


## A ship of `faction` at `pos`, wired like Traffic wires its ships.
func _ship(m: Main, cls: String, faction: String, team: int, pos: Vector3) -> Ship:
	var s := Fleet.spawn(m.system, Fleet.blueprint(cls, faction, 5), team, faction, Transform3D(Basis.IDENTITY, pos))
	s.died.connect(m._on_ship_died.bind(s))
	return s


static func _value(goods: Dictionary) -> float:
	return Economy.value_cr(goods)


static func _cost_of_grid(g: VoxelGrid) -> float:
	var sum := 0.0
	for i in g.cells.size():
		if g.cells[i] == 0:
			continue
		var id := g.cells[i]
		sum += Economy.value_cr(Economy.cost_of(id))
	return sum


func _cut_at(m: Main, body: VoxelBody, cell: int, amount := 1e6, radius := 1.5) -> bool:
	return Salvage.of(body).cut(m.player, body, body.cell_world(cell), Vector3.UP, radius, amount)


func _test_wreck() -> void:
	var gs := GameState.new_game(1)
	var m := await _boot(gs, (gs.galaxy.home_id + 1) % gs.galaxy.systems.size())
	m.player.cargo_cap = 1e6
	m.player.global_position = Vector3(1200, 500, 1200)
	var t := Tuning.g()
	var ship := _ship(m, "fighter", "pirates", Teams.PIRATES, Vector3(-3000, 0, -3000))
	var full_cost := _cost_of_grid(ship.grid)
	var credits := m.state.credits
	ship.destroy()
	await _frames(3)
	var wrecks := m.escape.wrecks()
	_check("wreck: a shot pirate leaves one that lasts", wrecks.size() == 1 and wrecks[0].life_left > 590.0, str(wrecks.size()))
	if wrecks.is_empty():
		return
	var w := wrecks[0]
	_check("wreck: worth cutting", Salvage.of(w) != null)
	var mine := _ship(m, "fighter", "", 0, Vector3(3000, 0, -3000))
	mine.destroy()
	await _frames(3)
	var own: Wreck = null
	for o in m.escape.wrecks():
		if o != w:
			own = o
	_check("wreck: a ship of his own side pays nothing", own != null and Salvage.of(own) == null)

	# A full hold cuts nothing.
	var cap := m.player.cargo_cap
	m.player.cargo_cap = m.player.goods_used()
	var before := w.grid.count
	var first := Salvage.of(w).nearest_cell(w, m.player.global_position)
	_check("wreck: a full hold cuts nothing", not _cut_at(m, w, first) and w.grid.count == before)
	m.player.cargo_cap = cap

	var goods0 := m.player.goods.duplicate()
	var guard := 0
	var cell := first
	while cell >= 0 and guard < 3000:
		_cut_at(m, w, cell)
		cell = Salvage.of(w).nearest_cell(w, m.player.global_position)
		guard += 1
	var got := {}
	for item: String in m.player.goods:
		got[item] = (m.player.goods[item] as float) - (goods0.get(item, 0.0) as float)
	var value := _value(got)
	_check("wreck: cut to the end it gives the salvage share of the cost", value > full_cost * t.salvage_share * 0.8
		and value <= full_cost * t.salvage_share + 0.01, "%.0f of %.0f" % [value, full_cost])
	_check("wreck: no credits, and less than the ship cost", m.state.credits == credits and value < full_cost * 0.5)

	# The mine intent takes a wreck.
	var ship2 := _ship(m, "fighter", "pirates", Teams.PIRATES, m.player.global_position + Vector3(0, 0, -120))
	ship2.destroy()
	await _frames(5)
	var w2: Wreck = null
	for o in m.escape.wrecks():
		if o != w and o != own and Salvage.of(o) != null:
			w2 = o
	_check("mine: second wreck", w2 != null)
	if w2 == null:
		return
	var at := w2.global_position + Vector3(0, 0, 150)
	var seat := m.seats.add_seat("agent:s1", PlayerSession.Kind.AGENT, "Salvager")
	var ship3 := m.spawn_ship_here(Blueprints.player(), 0, Transform3D(Basis.looking_at(Vector3.FORWARD, Vector3.UP), at))
	m.seats.set_ship(seat.id, ship3)
	ship3.cargo_cap = 40.0
	ship3.invulnerable = true
	var r := Commands.of(m).submit(seat.id, "mine", {"rock": NetIds.of(m).id_of(w2)}, "system")
	_check("mine: accepts a wreck", r.ok, r.code + " " + r.reason)
	var it := Autopilots.of(m).current(seat.id)
	for i in 60 * 60:
		if it == null or it.state != Intent.State.ACTIVE:
			break
		await physics_frame
	_check("mine: ends with a full hold", it != null and it.state == Intent.State.DONE and ship3.salvage_taken >= 39.0,
		"%s %s %.1f phase %s dist %.0f mode %d cells %d" % [str(it.state) if it != null else "-", it.reason if it != null else "",
		ship3.salvage_taken, it.phase if it != null else "", ship3.global_position.distance_to(w2.global_position) if is_instance_valid(w2) else -1.0,
		ship3.mode, w2.grid.count if is_instance_valid(w2) else -1])
	if not is_instance_valid(w2):
		return
	# His own ship, handed over: the same intent cuts the rest.
	m.player.global_position = w2.com_world() + Vector3(0, 0, 150)
	m.player.linear_velocity = Vector3.ZERO
	m.player.reset_physics_interpolation()
	# The other ship hangs in his line of fire: he goes round it.
	ship3.global_position = w2.com_world() + Vector3(0, 0, 95)
	ship3.freeze = true
	ship3.reset_physics_interpolation()
	m.player.cargo_cap = m.player.goods_used() + 20.0
	var mine0 := m.player.salvage_taken
	m.ctrl.set_driver("local")
	var own_r := Commands.of(m).submit("local", "mine", {"rock": NetIds.of(m).id_of(w2), "until_cargo": 10.0}, "system")
	_check("mine: his own ship takes a wreck", own_r.ok, own_r.code + " " + own_r.reason)
	var own_it := Autopilots.of(m).current("local")
	var took := 0
	while took < 60 * 120 and own_it != null and own_it.state == Intent.State.ACTIVE:
		took += 1
		await physics_frame
	print("MEASURE his own ship: %.0f s for %.1f units" % [took / 60.0, m.player.salvage_taken - mine0])
	_check("mine: stops at the wanted units", own_it != null and own_it.state == Intent.State.DONE
		and m.player.salvage_taken - mine0 >= 10.0, "%s %.1f phase %s dist %.0f cells %d" % [own_it.reason if own_it != null else "", m.player.salvage_taken - mine0,
		own_it.phase if own_it != null else "", m.player.global_position.distance_to(w2.global_position) if is_instance_valid(w2) else -1.0, w2.grid.count if is_instance_valid(w2) else -1])
	m.ctrl.set_driver("")


func _test_hulk() -> void:
	var gs := GameState.new_game(1)
	var info: SystemInfo = null
	var entry := {}
	for s in gs.galaxy.systems:
		var e := _hulk_entry(gs, s)
		if not e.is_empty() and (e["guards"] as int) > 0:
			info = s
			entry = e
			break
	_check("hulk: seed 1 has a guarded one", info != null)
	if info == null:
		return
	_check("hulk: unknown before he is near", Salvage.unknown_signal(gs, entry))
	var m := await _boot(gs, info.id)
	await _frames(30)
	var hulk := m.npc_station_by_id(entry["id"] as String)
	_check("hulk: built and worth cutting", hulk != null and Salvage.of(hulk) != null)
	if hulk == null or Salvage.of(hulk) == null:
		return
	print("hulk cells ", hulk.grid.count, " rocks ", m.system.rocks.size(), " class ", entry["section"])
	var basis := hulk.global_basis
	m.player.cargo_cap = 1e6
	m.player.invulnerable = true
	m.player.global_position = hulk.global_position + Vector3(0, 60, 0)
	await _frames(60)
	_check("hulk: no scan data off it", not m.state.scanned.has(entry["id"]) and hulk.scan_progress() == 0.0, str(hulk.scan_progress()))
	_check("hulk: found when in scan range", not Salvage.unknown_signal(m.state, entry))
	_check("hulk: turns slowly", not hulk.global_basis.is_equal_approx(basis))
	var near := 0
	for p: Ship in m.system.pirates():
		if is_instance_valid(p) and p.global_position.distance_to(hulk.global_position) < 500.0:
			near += 1
	_check("hulk: pirates by it", near >= (entry["guards"] as int), str(near))
	var sv := Salvage.of(hulk)
	var hoard := sv.hoard.duplicate()
	var worth := _value(hoard)
	var ring_worth := Tuning.g().hulk_hoard_cr_per_ring * info.ring
	_check("hulk: hoard is a trade run of the ring", worth > ring_worth * 0.7 and worth < ring_worth * 1.3, "%.0f" % worth)
	var goods0 := m.player.goods.duplicate()
	var count0 := hulk.grid.count
	for i in 6:
		_cut_at(m, hulk, sv.nearest_cell(hulk, m.player.global_position), 1e6, 3.0)
	await _frames(2)
	var took_all := true
	for item: String in hoard:
		took_all = took_all and (m.player.goods.get(item, 0.0) as float) - (goods0.get(item, 0.0) as float) >= (hoard[item] as float) - 0.01
	_check("hulk: breached, the hoard is in the hold", took_all and sv.hoard.is_empty(), "%s %s" % [m.player.goods, hoard])
	var cut := count0 - hulk.grid.count
	var kept := {}
	for key: String in m.state.destroyed_npc:
		if key.begins_with("salvage_"):
			kept[key] = m.state.destroyed_npc[key]
	var bytes := var_to_bytes(kept).size()
	print("hulk save bytes ", bytes, " keys ", kept.keys())
	_check("hulk: a small entry in the save", bytes > 0 and bytes < 1000, str(bytes))
	var saved := GameState.from_dict(m.state.to_dict())
	m = await _boot(saved, info.id)
	await _frames(30)
	var again := m.npc_station_by_id(entry["id"] as String)
	_check("hulk: what was cut stays gone", again != null and again.grid.count <= count0 - cut, "%d %d" % [again.grid.count if again != null else -1, count0 - cut])
	_check("hulk: the hoard stays taken", again != null and Salvage.of(again) != null and Salvage.of(again).hoard.is_empty())
