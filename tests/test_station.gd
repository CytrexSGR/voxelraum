extends SceneTree
## Station checks. Run: godot --audio-driver Dummy --headless --path . --script tests/test_station.gd

const DT := 1.0 / 30.0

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
	Tuning.g().unlimited_storage = false  # these tests check the storage limits themselves
	_run()


## A tiny station: core plus the listed function blocks. Module ids (REFINERY ... STORAGE) are stamped as
## whole modules in a row along x, six cells apart; a REFINERY module counts 2 units, a STORAGE module 4.
func _station(blocks: Array[int], stock := {}) -> Station:
	var g := VoxelGrid.new(blocks.size() * 6 + 3, 8, 5)
	g.set_at(0, 0, 2, Blocks.CORE)
	for x in range(1, g.sx):
		g.set_at(x, 0, 2, Blocks.S_HULL)  # keel that joins everything
	for i in blocks.size():
		_check("stamp %s" % Blocks.NAME[blocks[i]], Modules.stamp(g, Vector3i(i * 6 + 3, 1, 2), blocks[i], 0))
	var s := Station.new()
	_holder.add_child(s)
	s.setup_station({"grid": g, "voxel_size": 1.0})
	s.storage.clear()
	for item: String in Economy.ITEMS:
		s.storage[item] = 0.0
	for item: String in stock:
		s.storage[item] = stock[item]
	return s


func _run_for(s: Station, seconds: float) -> void:
	var t := 0.0
	while t < seconds:
		s.tick_factory(DT)
		t += DT


func _run() -> void:
	await process_frame
	VoxelBody.async_meshing = false
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder

	# Refinery module (2 units = 2 batches at once): 2 iron ore -> 1 steel in 2 s per batch.
	var s := _station([Blocks.REFINERY], {Economy.IRON_ORE: 40.0})
	_check("a refinery module is 2 units", s.block_count(Blocks.REFINERY) == 2, str(s.block_count(Blocks.REFINERY)))
	_run_for(s, 10.05)
	_check("one refinery module makes 10 steel in 10 s", absf(s.amount(Economy.STEEL) - 10.0) < 0.01, str(s.storage))
	_check("iron ore consumed (5 rounds of 2 batches done, a sixth started)", absf(s.amount(Economy.IRON_ORE) - 16.0) < 0.01, str(s.storage))

	# Two refinery modules run four batches at once.
	s = _station([Blocks.REFINERY, Blocks.REFINERY], {Economy.IRON_ORE: 80.0})
	_run_for(s, 10.05)
	_check("two refinery modules make 20 steel in 10 s", absf(s.amount(Economy.STEEL) - 20.0) < 0.01, str(s.storage))

	# No input, no output.
	s = _station([Blocks.REFINERY, Blocks.ASSEMBLER])
	_run_for(s, 10.0)
	_check("idle without input", s.amount(Economy.STEEL) == 0.0 and s.amount(Economy.PARTS) == 0.0, str(s.storage))
	_check("idle rates are empty", s.production_rates().is_empty(), str(s.production_rates()))

	# Assembler: 2 steel + 1 crystal -> 1 part in 4 s, leaving its reserve (200 steel, 40 crystal) alone.
	s = _station([Blocks.ASSEMBLER], {Economy.STEEL: 210.0, Economy.CRYSTAL: 42.0})
	_run_for(s, 4.05)
	_check("assembler makes a part", absf(s.amount(Economy.PARTS) - 1.0) < 0.01, str(s.storage))
	_run_for(s, 4.05)
	_check("assembler stops when crystal runs out", absf(s.amount(Economy.PARTS) - 2.0) < 0.01 and absf(s.amount(Economy.CRYSTAL) - 40.0) < 0.01, str(s.storage))
	_run_for(s, 8.0)
	_check("no third part below the crystal reserve", absf(s.amount(Economy.PARTS) - 2.0) < 0.01, str(s.storage))
	_check("start stock is enough to build (steel 600, crystal 120, parts 60)", Economy.START_STOCK[Economy.STEEL] >= 600.0 and Economy.START_STOCK[Economy.CRYSTAL] >= 100.0 and Economy.START_STOCK[Economy.PARTS] >= 50.0)
	_check("steel reserve untouched", s.amount(Economy.STEEL) >= 200.0, str(s.storage))

	# Both recipes of the refinery get a turn.
	s = _station([Blocks.REFINERY], {Economy.IRON_ORE: 100.0, Economy.CRYSTAL_ORE: 100.0})
	_run_for(s, 12.0)
	_check("refinery alternates recipes", s.amount(Economy.STEEL) > 0.0 and s.amount(Economy.CRYSTAL) > 0.0, str(s.storage))

	# Rates while running.
	s = _station([Blocks.REFINERY], {Economy.IRON_ORE: 20.0})
	_run_for(s, 0.5)
	var rates := s.production_rates()
	_check("rates show steel +60/min, ore -120/min (2 batches)", absf((rates.get(Economy.STEEL, 0.0) as float) - 60.0) < 0.01 and absf((rates.get(Economy.IRON_ORE, 0.0) as float) + 120.0) < 0.01, str(rates))

	# Capacity: base + 50 per storage unit (a STORAGE module = 4 units); production stops at the cap.
	s = _station([Blocks.REFINERY, Blocks.STORAGE])
	_check("capacity: one STORAGE module = base + 4 units", absf(s.capacity() - (Economy.STORAGE_BASE + 4.0 * Economy.STORAGE_PER_BLOCK)) < 0.01, str(s.capacity()))
	s = _station([Blocks.REFINERY, Blocks.STORAGE, Blocks.STORAGE])
	_check("capacity counts storage units", absf(s.capacity() - (Economy.STORAGE_BASE + 8.0 * Economy.STORAGE_PER_BLOCK)) < 0.01, str(s.capacity()))
	s = _station([Blocks.REFINERY], {Economy.IRON_ORE: 100.0, Economy.STEEL: Economy.STORAGE_BASE - 1.0})
	_run_for(s, 30.0)
	_check("output never exceeds capacity", s.amount(Economy.STEEL) <= s.capacity() + 0.001 and absf(s.amount(Economy.STEEL) - s.capacity()) < 0.01, str(s.storage))
	_check("ore kept when the output is full", s.amount(Economy.IRON_ORE) > 90.0, str(s.storage))

	# Pay and refund.
	s = _station([Blocks.STORAGE], {Economy.STEEL: 10.0, Economy.PARTS: 1.0})
	var cost := {Economy.STEEL: 4.0, Economy.PARTS: 2.0}
	_check("cannot afford", not s.can_afford(cost))
	_check("pay refuses without change", not s.pay(cost) and s.amount(Economy.STEEL) == 10.0 and s.amount(Economy.PARTS) == 1.0, str(s.storage))
	var cheap := {Economy.STEEL: 4.0}
	_check("pay works", s.pay(cheap) and absf(s.amount(Economy.STEEL) - 6.0) < 0.001)
	s.refund({Economy.STEEL: 500.0})
	_check("refund clamps at capacity", absf(s.amount(Economy.STEEL) - s.capacity()) < 0.001, str(s.storage))

	# Unloading.
	s = _station([Blocks.STORAGE])
	var ship := Ship.new()
	_holder.add_child(ship)
	ship.setup_ship(Blueprints.player(), 0)
	ship.cargo = {Blocks.IRON: 30.0, Blocks.CRYSTAL: 10.0}
	var moved := s.unload(ship, 0.2)
	_check("unload moves rate * delta", absf(moved - Tuning.g().unload_rate * 0.2) < 0.001, str(moved))
	var guard := 0
	while ship.cargo_used() > 0.0 and guard < 200:
		s.unload(ship, 0.1)
		guard += 1
	_check("unload empties the hold", ship.cargo_used() == 0.0 and not ship.cargo_full, str(ship.cargo))
	_check("unload fills storage", absf(s.amount(Economy.IRON_ORE) - 30.0) < 0.01 and absf(s.amount(Economy.CRYSTAL_ORE) - 10.0) < 0.01, str(s.storage))
	# Storage full: ore stays in the hold.
	s.storage[Economy.IRON_ORE] = s.capacity() - 5.0
	ship.cargo = {Blocks.IRON: 20.0}
	s.unload(ship, 5.0)
	_check("full storage keeps the rest in the hold", absf(ship.cargo_used() - 15.0) < 0.01 and s.storage_blocks(ship), str(ship.cargo))

	# Dock range and speed.
	s.global_position = Vector3(500, 0, 0)
	ship.global_position = Vector3(500 + Tuning.g().dock_range - 1.0, 0, 0)
	ship.linear_velocity = Vector3.ZERO
	_check("docked in range and slow", s.is_docked(ship))
	ship.linear_velocity = Vector3(Tuning.g().dock_max_speed + 5.0, 0, 0)
	_check("not docked when fast", not s.is_docked(ship))
	ship.linear_velocity = Vector3.ZERO
	ship.global_position = Vector3(500 + Tuning.g().dock_range + 5.0, 0, 0)
	_check("not docked out of range", not s.is_docked(ship))

	# The real blueprint.
	var st := Station.new()
	_holder.add_child(st)
	st.setup_station(Blueprints.station())
	_check("blueprint: units 4 storage 2 refinery 1 assembler 2 shipyard 5 turret",
		st.block_count(Blocks.STORAGE) == 4 and st.block_count(Blocks.REFINERY) == 2 and st.block_count(Blocks.ASSEMBLER) == 1
		and st.block_count(Blocks.SHIPYARD) == 2 and st.block_count(Blocks.TURRET) == 5,
		"%d/%d/%d/%d/%d" % [st.block_count(Blocks.STORAGE), st.block_count(Blocks.REFINERY), st.block_count(Blocks.ASSEMBLER), st.block_count(Blocks.SHIPYARD), st.block_count(Blocks.TURRET)])
	_check("blueprint: alive, has anchor, shipyard", st.is_alive() and st.anchor >= 0 and st.has_shipyard())
	_check("blueprint: starts with the start stock", absf(st.amount(Economy.STEEL) - (Economy.START_STOCK[Economy.STEEL] as float)) < 0.001)
	print("blueprint blocks: ", st.grid.count, " size cells: ", st.grid.sx, "x", st.grid.sy, "x", st.grid.sz)

	# E5: module_state on the real blueprint, and the default settings.
	var bms := st.module_states()
	_check("blueprint: module_state lists its producers with a kind and a state",
		bms.size() >= 2 and (bms[0]["kind"] as String) != "" and ["running", "waiting", "full", "off"].has(bms[0]["state"]), str(bms))
	_check("blueprint: factory settings default to all on, no floors", st.factory_off.is_empty() and st.factory_keep.is_empty())
	var kept := st.block_count(Blocks.REFINERY)
	st.set_factory_enabled(st.producer_anchors(Blocks.REFINERY)[0], false)
	_check("blueprint: a refinery switched off stops counting", st.block_count(Blocks.REFINERY) < kept)
	st.set_factory_enabled(st.producer_anchors(Blocks.REFINERY)[0], true)
	_check("blueprint: and counts again when switched on", st.block_count(Blocks.REFINERY) == kept)

	# Losing the core destroys the station.
	var gone := [false]
	st.destroyed.connect(func() -> void: gone[0] = true)
	st.damage_sphere(st.cell_world(st.anchor), 6.0, 100000.0, 1.0, 1.0, null)
	for i in 5:
		await physics_frame
	_check("core loss emits destroyed", gone[0] as bool and not st.is_alive())

	_dock_hint()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


## The line the panel shows while docked: unloading only while something is unloaded, else what the goods are for.
func _dock_hint() -> void:
	var st := GameState.new_game(1)
	var sid := ""
	for s in st.galaxy.systems:
		for e in SystemContent.describe(s, st.galaxy).stations:
			if sid == "" and (e["kind"] as int) == NpcStation.Kind.OUTPOST:
				sid = e["id"] as String
	var place := Trade.station_title(st, Trade.entry_of(st, sid))
	var ship := Ship.new()
	var say := func() -> String: return StationPanel.dock_hint(st, ship, false)
	_check("dock hint: empty holds", say.call() as String == "Docked", say.call() as String)
	ship.goods[Economy.STEEL] = 450.0
	_check("dock hint: goods without a run", say.call() as String == "450 Steel on board", say.call() as String)
	Trade.set_run(st, Economy.STEEL, sid)
	_check("dock hint: goods say what they are for", say.call() as String == "450 Steel on board for %s" % place, say.call() as String)
	ship.cargo[Economy.ORE_BLOCK[Economy.IRON_ORE] as int] = 10.0
	_check("dock hint: unloading while ore goes into storage", say.call() as String == "Docked: unloading cargo", say.call() as String)
	_check("dock hint: storage full", StationPanel.dock_hint(st, ship, true) == "Storage full", StationPanel.dock_hint(st, ship, true))
	ship.free()
