extends SceneTree
## Modules in the world (docs/plan-build-2.md, P1): ships and the station read their strength from module
## anchors, turrets aim through the MountSystem, the starter station is built from stamped modules.
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_modules_world.gd

const DT := 1.0 / 30.0

var _failed := 0
var _holder: Node3D


## A MountSystem whose barrel never lines up (aim_error_deg is large), to test the fire gate.
class Misaligned:
	extends MountSystem

	func aim_error_deg(_anchor_index: int) -> float:
		return 90.0


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	Tuning.g().unlimited_hold = false  # cargo_cap is checked
	Tuning.g().unlimited_storage = false  # and the station's capacity
	_run()


func _new_holder() -> void:
	if _holder != null:
		_holder.queue_free()
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder


func _run_ticks(seconds: float) -> void:
	for i in int(seconds / DT):
		await physics_frame


## A flat plate of S_HULL (x 0..sx-1, y 0, z 0..sz-1) with a CORE, as a body of the given kind.
func _plate(sx: int, sz: int, sy := 10) -> VoxelGrid:
	var g := VoxelGrid.new(sx, sy, sz)
	for z in sz:
		for x in sx:
			g.set_at(x, 0, z, Blocks.S_HULL)
	g.set_at(0, 0, 0, Blocks.CORE)
	return g


func _ship_from(g: VoxelGrid, team := 0) -> Ship:
	var s := Ship.new()
	_holder.add_child(s)
	s.setup_ship({"grid": g, "voxel_size": 0.5, "cockpit": Vector3(1, 3, 1)}, team)
	return s


func _station_from(g: VoxelGrid) -> Station:
	var st := Station.new()
	_holder.add_child(st)
	st.setup_station({"grid": g, "voxel_size": 1.0})
	st.storage.clear()
	for item: String in Economy.ITEMS:
		st.storage[item] = 0.0
	return st


func _make_pirate(pos: Vector3) -> Ship:
	var s := Ship.new()
	_holder.add_child(s)
	s.setup_ship(Blueprints.pirate(), 1)
	s.global_transform = Transform3D(Basis.IDENTITY, pos)
	s.mode = Ship.Mode.COMBAT
	s.can_sleep = false
	s.reset_physics_interpolation()
	return s


func _run() -> void:
	await process_frame
	VoxelBody.async_meshing = false
	_new_holder()

	_test_station_units()
	_test_ship_stats()
	_test_factions()
	await _test_starter_station()
	await _test_turret_destruction()
	await _test_turret_fire_gate()
	await _test_laser_mount()

	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _test_station_units() -> void:
	# One STORAGE module -> capacity BASE + 4 * PER_BLOCK.
	var g := _plate(7, 5, 6)
	Modules.stamp(g, Vector3i(3, 1, 2), Blocks.STORAGE, 0)
	var st := _station_from(g)
	_check("1 STORAGE module is 4 units", st.block_count(Blocks.STORAGE) == 4, str(st.block_count(Blocks.STORAGE)))
	_check("capacity = BASE + 4 * PER_BLOCK", absf(st.capacity() - (Economy.STORAGE_BASE + 4.0 * Economy.STORAGE_PER_BLOCK)) < 0.001, str(st.capacity()))

	# A refinery module runs 2 batches: 2 steel after one batch time, not 1.
	g = _plate(7, 5, 8)
	Modules.stamp(g, Vector3i(3, 1, 2), Blocks.REFINERY, 0)
	st = _station_from(g)
	st.storage[Economy.IRON_ORE] = 20.0
	for i in int(2.05 / DT):
		st.tick_factory(DT)
	_check("a refinery module runs 2 batches", absf(st.amount(Economy.STEEL) - 2.0) < 0.01, str(st.storage))

	# Filler cells give nothing: a REF_SHELL without its anchor is no refinery.
	g = _plate(7, 5, 8)
	Modules.stamp(g, Vector3i(3, 1, 2), Blocks.REFINERY, 0)
	g.set_at(3, 1, 2, Blocks.AIR)
	st = _station_from(g)
	_check("an orphaned refinery shell has no units", st.block_count(Blocks.REFINERY) == 0, str(st.block_count(Blocks.REFINERY)))
	_check("orphan: no recipe runs", st.production_rates().is_empty())


func _test_ship_stats() -> void:
	# The legacy blueprints give exactly the numbers they had before modules (measured on main 63f0a13).
	var player := Ship.new()
	_holder.add_child(player)
	player.setup_ship(Blueprints.player(), 0)
	_check("player n_thrusters unchanged (46)", player.n_thrusters == 46, str(player.n_thrusters))
	_check("player cargo_cap: 45 units, 450", absf(player.cargo_cap - 450.0) < 0.001, str(player.cargo_cap))
	_check("player laser count unchanged (2)", player.lasers_local.size() == 2, str(player.lasers_local.size()))
	_check("player first laser muzzle unchanged", player.lasers_local[0].is_equal_approx(Vector3(-2.5, -0.5, -1.5)), str(player.lasers_local[0]))
	var pirate := Ship.new()
	_holder.add_child(pirate)
	pirate.setup_ship(Blueprints.pirate(), 1)
	_check("pirate n_thrusters unchanged (44)", pirate.n_thrusters == 44, str(pirate.n_thrusters))
	_check("pirate cargo_cap unchanged (0)", absf(pirate.cargo_cap) < 0.001, str(pirate.cargo_cap))
	_check("pirate laser count unchanged (4)", pirate.lasers_local.size() == 4, str(pirate.lasers_local.size()))

	# THRUSTER_M adds 6 units; CARGO_M adds 12 x cargo_per_block.
	var g := _plate(9, 9, 8)
	var base := _ship_from(g)
	var n0 := base.n_thrusters
	var c0 := base.cargo_cap
	_check("bare plate has no thrusters and no cargo", n0 == 0 and absf(c0) < 0.001)
	_check("stamping THRUSTER_M", Modules.stamp(base.grid, Vector3i(2, 1, 2), Blocks.THRUSTER_M, 0))
	base.place_cell(Vector3i(8, 1, 8), Blocks.HULL)  # any edit refreshes the stats
	_check("THRUSTER_M adds 6 to n_thrusters", base.n_thrusters == n0 + 6, str(base.n_thrusters))
	base.grid.set_at(6, 1, 6, Blocks.CARGO)
	base.place_cell(Vector3i(7, 1, 8), Blocks.HULL)
	_check("legacy single thruster and cargo still count 1 each", base.n_thrusters == n0 + 6 and absf(base.cargo_cap - Tuning.g().cargo_per_block) < 0.001, "%d %.1f" % [base.n_thrusters, base.cargo_cap])
	var g2 := _plate(9, 9, 8)
	Modules.stamp(g2, Vector3i(4, 1, 4), Blocks.CARGO_M, 0)
	var cs := _ship_from(g2)
	_check("CARGO_M adds 12 x cargo_per_block", absf(cs.cargo_cap - 12.0 * Tuning.g().cargo_per_block) < 0.001, str(cs.cargo_cap))
	_check("no extra lasers from thruster and cargo modules", base.lasers_local.is_empty() and cs.lasers_local.is_empty())


func _test_factions() -> void:
	var player := Ship.new()
	_holder.add_child(player)
	player.setup_ship(Blueprints.player(), 0)
	var pirate := Ship.new()
	_holder.add_child(pirate)
	pirate.setup_ship(Blueprints.pirate(), 1)
	var st := _station_from(Blueprints.station()["grid"] as VoxelGrid)
	var rock := VoxelBody.new()
	_holder.add_child(rock)
	var rg := VoxelGrid.new(4, 4, 4)
	rg.set_at(1, 1, 1, Blocks.ROCK)
	rock.setup(rg, 1.0, true)
	_check("player ship has the PLAYER kit", player.faction == FactionKits.PLAYER)
	_check("pirate ship has the PIRATE kit", pirate.faction == FactionKits.PIRATE)
	_check("station has the PLAYER kit", st.faction == FactionKits.PLAYER)
	_check("rock has the WORLD kit", rock.faction == FactionKits.WORLD)


func _test_starter_station() -> void:
	var bp := Blueprints.station()
	var g: VoxelGrid = bp["grid"]
	# Silhouette and size as before (47 x 30 x 38 m).
	_check("silhouette: grid 56 x 32 x 45 as before", g.sx == 56 and g.sy == 32 and g.sz == 45, "%d %d %d" % [g.sx, g.sy, g.sz])
	var mn := Vector3i(1 << 20, 1 << 20, 1 << 20)
	var mx := Vector3i(-(1 << 20), -(1 << 20), -(1 << 20))
	for i in g.cells.size():
		if g.cells[i] != 0:
			var c := g.coords(i)
			mn = mn.min(c)
			mx = mx.max(c)
	var ext := mx - mn + Vector3i.ONE
	_check("silhouette: 30-50 m across", ext.x >= 30 and ext.x <= 50 and ext.z >= 30 and ext.z <= 50 and ext.y >= 20, str(ext))

	var st := _station_from(g)
	_check("units: storage 4, refinery 2, assembler 1, shipyard 2, turret 5",
		st.block_count(Blocks.STORAGE) == 4 and st.block_count(Blocks.REFINERY) == 2 and st.block_count(Blocks.ASSEMBLER) == 1
		and st.block_count(Blocks.SHIPYARD) == 2 and st.block_count(Blocks.TURRET) == 5,
		"%d/%d/%d/%d/%d" % [st.block_count(Blocks.STORAGE), st.block_count(Blocks.REFINERY), st.block_count(Blocks.ASSEMBLER), st.block_count(Blocks.SHIPYARD), st.block_count(Blocks.TURRET)])
	_check("anchors: 1 storage, 1 refinery, 1 assembler, 2 shipyard, 5 turret",
		g.count_of(Blocks.STORAGE) == 1 and g.count_of(Blocks.REFINERY) == 1 and g.count_of(Blocks.ASSEMBLER) == 1
		and g.count_of(Blocks.SHIPYARD) == 2 and g.count_of(Blocks.TURRET) == 5)
	_check("capacity = BASE + 4 storage units", absf(st.capacity() - (Economy.STORAGE_BASE + 4.0 * Economy.STORAGE_PER_BLOCK)) < 0.001, str(st.capacity()))

	# Every module is whole, and all of the station is one piece.
	var whole := true
	var clear_sky := true
	for fam: int in [Blocks.REFINERY, Blocks.ASSEMBLER, Blocks.STORAGE, Blocks.SHIPYARD, Blocks.TURRET]:
		for i in Modules.anchors(g, fam):
			var a := g.coords(i)
			if Modules.intact_fraction(g, a) < 1.0:
				whole = false
			if fam == Blocks.TURRET:
				for o in Modules.clearance(Blocks.TURRET, g.rot[i]):
					if g.get_at(a.x + o.x, a.y + o.y, a.z + o.z) != Blocks.AIR:
						clear_sky = false
	_check("all modules are whole", whole)
	_check("the five turrets have clear sky above (3x3x3)", clear_sky)
	_check("station is one connected body", _connected(g) == g.count, "%d of %d" % [_connected(g), g.count])

	# Painted ACCENT/LIGHT in two colours.
	var colours := {}
	for i in g.cells.size():
		if g.paint[i] != 0 and (g.cells[i] == Blocks.ACCENT or g.cells[i] == Blocks.LIGHT):
			colours[g.paint[i]] = true
	_check("ACCENT and LIGHT painted in two colours", colours.size() == 2, str(colours))

	# The turret system finds the five mounts; the factory has its three producers' units.
	var ts := TurretSystem.new()
	ts.owner_body = st
	st.add_child(ts)
	await physics_frame
	_check("TurretSystem sees 5 turret anchors", ts.turret_count() == 5, str(ts.turret_count()))
	var ms := MountSystem.attach(st)
	_check("MountSystem sees 5 turret mounts", ms.count("turret") == 5, str(ms.count("turret")))


func _connected(g: VoxelGrid) -> int:
	var start := -1
	for i in g.cells.size():
		if g.cells[i] != 0:
			start = i
			break
	if start < 0:
		return 0
	var seen := PackedByteArray()
	seen.resize(g.cells.size())
	var q := PackedInt32Array([start])
	seen[start] = 1
	var h := 0
	while h < q.size():
		var i := q[h]
		h += 1
		for o in g.nb:
			var j := i + o
			if g.cells[j] != 0 and seen[j] == 0:
				seen[j] = 1
				q.append(j)
	return q.size()


func _test_turret_destruction() -> void:
	await _new_holder_after_frame()
	# A hull plate with two stamped turrets.
	var g := _plate(15, 9, 8)
	Modules.stamp(g, Vector3i(3, 1, 4), Blocks.TURRET, 0)
	Modules.stamp(g, Vector3i(11, 1, 4), Blocks.TURRET, 0)
	var st := _station_from(g)
	var ts := TurretSystem.new()
	ts.owner_body = st
	st.add_child(ts)
	var ms := MountSystem.attach(st)
	await physics_frame
	_check("two turret anchors counted", ts.turret_count() == 2 and ms.count("turret") == 2, "%d %d" % [ts.turret_count(), ms.count("turret")])
	_check("turret reference point is on top of the socket", absf(ts.turrets_local[0].y - (st.origin_offset.y + 2.0)) < 0.001, str(ts.turrets_local[0]))

	# Destroying a filler (socket cell) changes nothing.
	st.remove_cell(Vector3i(2, 1, 3))
	await physics_frame
	_check("destroying a filler keeps turret_count and mount", ts.turret_count() == 2 and ms.count("turret") == 2, "%d %d" % [ts.turret_count(), ms.count("turret")])
	_check("filler loss counts in the module's intact fraction", Modules.intact_fraction(g, Vector3i(3, 1, 4)) < 1.0)
	_check("units of a damaged module stay (anchor lives)", st.block_count(Blocks.TURRET) == 2)

	# Destroying the anchor ends the function and the mount; fillers stay as wreck.
	var anchor_cell := Vector3i(11, 1, 4)
	st.damage_sphere(st.cell_world(g.index(anchor_cell.x, anchor_cell.y, anchor_cell.z)), 0.4, 1.0e6, 1.0, 1.0, null)
	await _run_ticks(0.3)
	_check("anchor cell is gone", g.get_at(anchor_cell.x, anchor_cell.y, anchor_cell.z) != Blocks.TURRET)
	_check("destroying a turret anchor drops turret_count", ts.turret_count() == 1, str(ts.turret_count()))
	_check("... and mounts.count(turret)", ms.count("turret") == 1, str(ms.count("turret")))
	_check("... and the station's turret units", st.block_count(Blocks.TURRET) == 1, str(st.block_count(Blocks.TURRET)))


func _new_holder_after_frame() -> void:
	_new_holder()
	await physics_frame
	await physics_frame


## A far-away hostile; the station has two turrets. With a barrel that never lines up nothing fires; on target
## (stub: aim error 0) the pirate is hit and the beams start at the mount's muzzle.
func _test_turret_fire_gate() -> void:
	await _new_holder_after_frame()
	var g := _plate(9, 9, 8)
	Modules.stamp(g, Vector3i(4, 1, 4), Blocks.TURRET, 0)
	var st := _station_from(g)
	var ms := Misaligned.new()
	ms.name = "MountSystem"
	ms.body = st
	st.mounts = ms
	st.add_child(ms)
	st.cells_edited.connect(ms.rescan)
	ms.rescan()
	var ts := TurretSystem.new()
	ts.owner_body = st
	st.add_child(ts)
	var p := _make_pirate(Vector3(0, 6, -150))
	await _run_ticks(1.5)
	_check("a barrel that is not on target does not fire", p.hull_fraction() > 0.999 and ts.beams.is_empty(), "hull %.3f beams %d" % [p.hull_fraction(), ts.beams.size()])
	_check("the turret was told where to aim", ms.has_aim(ts._anchor_idx[0]))

	# Same set-up with the stub (aligned): fires, from muzzle_world.
	await _new_holder_after_frame()
	g = _plate(9, 9, 8)
	Modules.stamp(g, Vector3i(4, 1, 4), Blocks.TURRET, 0)
	st = _station_from(g)
	var ms2 := MountSystem.attach(st)
	ts = TurretSystem.new()
	ts.owner_body = st
	st.add_child(ts)
	p = _make_pirate(Vector3(0, 6, -150))
	var from_ok := false
	for i in int(2.0 / DT):
		await physics_frame
		if not ts.beams.is_empty():
			var want := st.to_local(ms2.muzzle_world(ts._anchor_idx[0]))
			if (ts.beams[0]["from"] as Vector3).is_equal_approx(want):
				from_ok = true
	_check("an aligned turret damages a hostile in range", p.hull_fraction() < 0.99, "hull %.3f" % p.hull_fraction())
	_check("beams start at the muzzle (owner-local)", from_ok)


func _test_laser_mount() -> void:
	await _new_holder_after_frame()
	var g := _plate(9, 9, 8)
	var s := _ship_from(g)
	_check("no lasers on the bare plate", s.lasers_local.is_empty())
	_check("stamping LASER_M", Modules.stamp(s.grid, Vector3i(4, 1, 4), Blocks.LASER_M, 0))
	s.place_cell(Vector3i(8, 1, 8), Blocks.HULL)  # edit -> stats refresh
	_check("LASER_M adds a laser", s.lasers_local.size() == 1 and s.laser_anchor.size() == 1 and s.laser_anchor[0] >= 0, str(s.lasers_local.size()))
	var ms := MountSystem.attach(s)
	_check("mount system tracks the laser", ms.count("laser") == 1)
	_check("laser muzzle is mounts.muzzle_world", s.laser_muzzle_world(0).is_equal_approx(ms.muzzle_world(s.laser_anchor[0])))
	_check("rest muzzle: above the socket, in front", s.to_local(ms.muzzle_world(s.laser_anchor[0])).y > s.lasers_local[0].y - 0.001
		and absf(s.to_local(s.laser_muzzle_world(0)).distance_to(s.lasers_local[0])) < 0.001)

	# A rock in front: the beam starts at the muzzle and the mount got an aim point.
	var rg := VoxelGrid.new(12, 12, 12)
	for z in 12:
		for y in 12:
			for x in 12:
				rg.set_at(x, y, z, Blocks.ROCK)
	var rock := VoxelBody.new()
	_holder.add_child(rock)
	rock.global_position = Vector3(-6, -4, -60)
	rock.setup(rg, 1.0, true)
	await physics_frame
	s.global_position = Vector3.ZERO
	s.cmd_fire = true
	s.mode = Ship.Mode.COMBAT
	s.mode_timer = 0.0
	s.aim_point = rock.global_position + Vector3(6, 6, 12)
	await _run_ticks(0.3)
	_check("firing with a LASER_M gives one beam from the muzzle", s.beams.size() == 1
		and (s.beams[0]["from"] as Vector3).distance_to(s.to_local(ms.muzzle_world(s.laser_anchor[0]))) < 0.01, str(s.beams))
	_check("the mount is aimed at the (cone-limited) aim point", ms.has_aim(s.laser_anchor[0]))
	s.cmd_fire = false
	s.aim_point = Vector3(0, 0, -100)
	await _run_ticks(0.2)
	_check("idle ship keeps its laser mount aimed", ms.has_aim(s.laser_anchor[0]))
