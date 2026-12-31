extends SceneTree
## The limited hold (docs/plan-sandbox-2.md, lane D): the beam on ore it cannot take, stock that is never
## thrown away, and the holds of armed NPC hulls.
##   tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_hold.gd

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
	Tuning.g().unlimited_hold = false
	Tuning.g().unlimited_storage = false
	_run.call_deferred()


func _run() -> void:
	await process_frame
	VoxelBody.async_meshing = false
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder
	await _test_beam(false)
	await _test_beam(true)
	_test_no_hold()
	_test_stock_kept()
	_test_npc_holds()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _miner() -> Ship:
	var g := VoxelGrid.new(5, 3, 8)
	for z in 8:
		for x in 5:
			g.set_at(x, 1, z, Blocks.HULL)
	g.set_at(2, 1, 4, Blocks.CORE)
	g.set_at(2, 1, 7, Blocks.THRUSTER)
	g.set_at(2, 1, 0, Blocks.LASER)
	g.set_at(1, 1, 4, Blocks.CARGO)
	var ship := Ship.new()
	_holder.add_child(ship)
	ship.setup_ship({"grid": g, "voxel_size": 1.0, "cockpit": Vector3(2.5, 1.5, 1.5)}, 0)
	return ship


## A rock cube with an ore core in its near face, `dist` ahead of the ship's laser.
func _rock(ship: Ship) -> VoxelBody:
	var g := VoxelGrid.new(7, 7, 7)
	for z in 7:
		for y in 7:
			for x in 7:
				g.set_at(x, y, z, Blocks.IRON if x == 3 and y == 3 and z >= 4 else Blocks.ROCK)
	var body := VoxelBody.new()
	_holder.add_child(body)
	body.setup(g, 1.0, false)
	body.global_position += ship.laser_muzzle_world(0) + Vector3(0, 0, -14) - body.cell_center_world(Vector3i(3, 3, 6))
	return body


func _count(body: VoxelBody, id: int) -> int:
	return body.grid.cells.count(id)


func _test_beam(with_combat: bool) -> void:
	var tag := "beam (combat)" if with_combat else "beam"
	var combat: Combat = null
	if with_combat:
		combat = Combat.new()
		_holder.add_child(combat)
	var ship := _miner()
	var body := _rock(ship)
	for i in 3:
		await physics_frame
	var mined: Array[bool] = []
	ship.ore_mined.connect(func(_id: int, _p: Vector3, _n: Vector3, stored: bool) -> void: mined.append(stored))
	var layers: Array[int] = []
	if combat != null:
		combat.hit_landed.connect(func(_s: Node, _t: VoxelBody, layer: int, _a: float, _p: Vector3) -> void: layers.append(layer))
	ship.mode = Ship.Mode.MINING
	ship.cmd_fire = true
	ship.aim_point = body.cell_center_world(Vector3i(3, 3, 6))
	ship.cargo = {Blocks.IRON: ship.ore_cap}
	ship.note_full()
	var ore := _count(body, Blocks.IRON)
	var rock := _count(body, Blocks.ROCK)
	for i in 240:
		ship.beams.clear()
		ship._fire_lasers(1.0 / 60.0)
		await physics_frame
	_check("%s, hold full: no ore cell is destroyed" % tag, _count(body, Blocks.IRON) == ore, "%d of %d left" % [_count(body, Blocks.IRON), ore])
	_check("%s, hold full: rock is still cut" % tag, _count(body, Blocks.ROCK) < rock, "%d of %d" % [_count(body, Blocks.ROCK), rock])
	_check("%s, hold full: he is told, nothing counts as stored" % tag, ship.cargo_full and mined.has(false) and not mined.has(true),
		"full %s, %d reports" % [ship.cargo_full, mined.size()])
	if combat != null:
		_check("%s, hold full: the hit is reported as one on rock" % tag, layers.has(Damage.Layer.ROCK), str(layers.size()))
	_check("%s, hold full: the hold stays as it was" % tag, is_equal_approx(ship.ore_used(), ship.ore_cap), str(ship.cargo))
	ship.cargo = {}
	ship.note_full()
	for i in 240:
		ship.beams.clear()
		ship._fire_lasers(1.0 / 60.0)
		await physics_frame
	var gone := ore - _count(body, Blocks.IRON)
	_check("%s, room again: ore is mined and all of it arrives" % tag, gone > 0 and is_equal_approx(ship.ore_used(), float(gone)),
		"%d cells, %f aboard" % [gone, ship.ore_used()])
	ship.queue_free()
	body.queue_free()
	if combat != null:
		combat.queue_free()
	await physics_frame


## A hull without a cargo module: nothing to put ore in, and nothing reads as "full".
func _test_no_hold() -> void:
	var ship := _miner()
	ship.remove_cell(Vector3i(1, 1, 4))
	_check("no cargo module: no hold", ship.cargo_cap == 0.0 and ship.ore_cap == 0.0 and ship.ore_room() == 0.0 and not ship.cargo_full,
			"%f %f %s" % [ship.cargo_cap, ship.ore_cap, ship.cargo_full])
	_check("no cargo module: nothing is bought into it", ship.put_goods(Economy.STEEL, 5.0) == 0.0 and ship.goods.is_empty())
	ship.queue_free()


func _test_stock_kept() -> void:
	var g := VoxelGrid.new(9, 8, 5)
	g.set_at(0, 0, 2, Blocks.CORE)
	for x in range(1, g.sx):
		g.set_at(x, 0, 2, Blocks.S_HULL)
	Modules.stamp(g, Vector3i(3, 1, 2), Blocks.REFINERY, 0)
	var s := Station.new()
	_holder.add_child(s)
	s.setup_station({"grid": g, "voxel_size": 1.0})
	for item: String in Economy.ITEMS:
		s.storage[item] = 0.0
	var over := s.capacity() + 500.0
	s.storage[Economy.STEEL] = over
	s.refund({Economy.STEEL: 10.0})
	_check("refund never shrinks a pile over the cap", is_equal_approx(s.amount(Economy.STEEL), over), str(s.amount(Economy.STEEL)))
	# A running batch: its output and its refund leave an over-full pile alone.
	s.storage[Economy.STEEL] = 0.0
	s.storage[Economy.IRON_ORE] = 100.0
	s.tick_factory(0.1)
	_check("a batch runs", s.amount(Economy.IRON_ORE) < 100.0, str(s.storage))
	s.storage[Economy.STEEL] = over
	for i in 600:
		s.tick_factory(0.1)
	_check("batch output never shrinks a pile over the cap", s.amount(Economy.STEEL) >= over - 0.001, str(s.amount(Economy.STEEL)))
	s.storage[Economy.STEEL] = 0.0
	s.storage[Economy.IRON_ORE] = 100.0
	s.tick_factory(0.1)
	var ore_over := s.capacity() + 300.0
	s.storage[Economy.IRON_ORE] = ore_over
	for z in range(0, g.sz):
		for y in range(1, g.sy):
			for x in range(1, g.sx):
				var c := Vector3i(x, y, z)
				if s.grid.get_at(c.x, c.y, c.z) != 0:
					s.remove_cell(c)
	s.refresh_counts(true)
	_check("batch refund never shrinks a pile over the cap", s.amount(Economy.IRON_ORE) >= ore_over - 0.001, str(s.amount(Economy.IRON_ORE)))
	s.queue_free()


## Armed NPC hulls: the carriers keep their cargo, every class keeps a cargo module.
func _test_npc_holds() -> void:
	var carriers := {}
	var bare: PackedStringArray = []
	for cls in ShipClasses.all():
		for f in Factions.all():
			if not f.ship_classes.has(cls.id):
				continue
			for seed_v: int in [1, 2, 3]:
				var bp := Fleet.blueprint(cls.id, f.id, seed_v)
				if bp.is_empty():
					continue
				var grid := bp["grid"] as VoxelGrid
				var units := Modules.units(grid, Blocks.CARGO)
				if units < 12:
					bare.append("%s/%s/%d" % [cls.id, f.id, seed_v])
				if cls.id == "freighter" or cls.id == "miner":
					var hold := units * Tuning.g().cargo_per_block
					carriers[cls.id] = minf(carriers.get(cls.id, INF) as float, hold)
	_check("every armed hull keeps a cargo module", bare.is_empty(), ", ".join(bare.slice(0, 8)))
	_check("an NPC freighter carries a full trade load", (carriers.get("freighter", 0.0) as float) >= float(Tuning.g().econ_load), str(carriers))
	_check("a miner keeps a whole cargo hold", (carriers.get("miner", 0.0) as float) >= 24.0 * Tuning.g().cargo_per_block, str(carriers))
