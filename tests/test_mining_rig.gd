extends "res://tests/test_outposts.gd"
## The mining rig (docs/plan-sandbox-5-outposts.md): the block and its price, what it digs where, the cap of a kind,
## two rigs and no more, a wreck digs nothing, the home and an outpost never touch each other, a long absence equals
## the small steps, and no rock loses a cell for it.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_mining_rig.gd

var _holder: Node3D


func _run() -> void:
	_scratch = OS.get_environment("XDG_DATA_HOME").path_join("mining_rig_saves")
	DirAccess.make_dir_recursive_absolute(_scratch)
	VoxelBody.async_meshing = false
	_holder = Node3D.new()
	root.add_child(_holder)
	_catalogue()
	_rates()
	_digging()
	_readout()
	await _look()
	_holder.queue_free()
	await process_frame
	await _away()
	await _home_and_outpost()
	await _built_by_hand()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


## A system of the given ring and type, as the galaxy table holds it.
func _info(ring: int, type: int) -> SystemInfo:
	var s := SystemInfo.new()
	s.ring = ring
	s.type = type
	return s


## A station with `rigs` mining rigs side by side and an empty storage.
func _station(rigs: int, stock := {}) -> Station:
	var g := VoxelGrid.new(maxi(rigs, 1) * 8 + 3, 14, 7)
	g.set_at(0, 0, 3, Blocks.CORE)
	for x in range(1, g.sx):
		g.set_at(x, 0, 3, Blocks.S_HULL)
	for i in rigs:
		_check("rig %d stamps" % i, Modules.stamp(g, Vector3i(i * 8 + 4, 1, 3), Blocks.MINING_RIG, 0))
	var st := Station.new()
	_holder.add_child(st)
	st.setup_station({"grid": g, "voxel_size": 1.0})
	for item: String in st.storage:
		st.storage[item] = 0.0
	for item: String in stock:
		st.storage[item] = stock[item]
	return st


## An hour of work in whole seconds, the step an outpost away is worked with.
func _hour(st: Station) -> void:
	for i in 3600:
		st.tick_factory(1.0)


func _catalogue() -> void:
	_check("appended at the end of the table", Blocks.MINING_RIG == Blocks.COUNT - 1, "%d of %d" % [Blocks.MINING_RIG, Blocks.COUNT])
	_check("its name", Blocks.NAME[Blocks.MINING_RIG] == "Mining rig", Blocks.NAME[Blocks.MINING_RIG])
	_check("its price", Economy.cost_of(Blocks.MINING_RIG) == {Economy.STEEL: 200.0, Economy.PARTS: 60.0, Economy.ELECTRONICS: 20.0},
		str(Economy.cost_of(Blocks.MINING_RIG)))
	_check("in the station palette", Economy.STATION_PALETTE.has(Blocks.MINING_RIG))
	_check("not in the ship palette", not Economy.SHIP_PALETTE.has(Blocks.MINING_RIG))
	_check("a module", Modules.is_anchor(Blocks.MINING_RIG) and Modules.footprint(Blocks.MINING_RIG, 0).size() > 40,
		str(Modules.footprint(Blocks.MINING_RIG, 0).size()))
	var mirrored := true
	var cells := Modules.footprint(Blocks.MINING_RIG, 0)
	var ids := Modules.footprint_ids(Blocks.MINING_RIG)
	for k in cells.size():
		var other := cells.find(Vector3i(-cells[k].x, cells[k].y, cells[k].z))
		mirrored = mirrored and other >= 0 and ids[other] == ids[k]
	_check("the frame is mirror symmetric", mirrored)
	_no_cell_twice()
	var grid := VoxelGrid.new(15, 15, 15)
	var at := Vector3i(7, 2, 7)
	var found := Modules.stamp(grid, at, Blocks.MINING_RIG, 0)
	for o in cells:
		found = found and Modules.find_anchor(grid, at + o) == at
	_check("every cell of the derrick knows its rig", found)
	grid.set_at(0, 0, 0, Blocks.LIGHT)
	_check("a lamp beside it is nobody's", Modules.find_anchor(grid, Vector3i.ZERO) == Modules.NONE)
	var detail := BuildPanel.row_detail(Blocks.MINING_RIG)
	_check("the palette says what it does", detail.contains("ore") and detail.contains("2"), detail)


## No module holds a cell twice: build mode would find the second one taken by the first.
func _no_cell_twice() -> void:
	for id: int in Modules._fp_off:
		for rot in 24:
			var seen := {}
			for o in Modules.footprint(id, rot):
				seen[o] = true
			if seen.size() != Modules.footprint(id, rot).size():
				_check("%s holds no cell twice" % Blocks.NAME[id], false, "rotation %d" % rot)
				break
	_check("every module's cells are its own", true)


## Placed as he places it: picked in build mode and set on top of the station.
func _built_by_hand() -> void:
	var m: Main = await _boot(MpScenario.new_state(1, "home"))
	var st := m.station
	for item: String in [Economy.STEEL, Economy.PARTS, Economy.ELECTRONICS]:
		st.storage[item] = 3000.0
	for dir: Vector3 in [Vector3.BACK, Vector3.UP, Vector3.FORWARD, Vector3.RIGHT, Vector3.LEFT, Vector3.DOWN]:
		if m.docked_at == "":
			m.player.global_position = st.com_world() + dir * st.dock_range(m.player) * 0.85
			m.player.linear_velocity = Vector3.ZERO
			await _frames(4)
	_check("build mode opens on the station", m.build.enter() and m.build.target == st, "%s, docked at '%s'" % [m.build.message, m.docked_at])
	m.build.select(m.build.palette().find(Blocks.MINING_RIG))
	var g := st.grid
	var rot := m.build.module_rot(Vector3i.UP)
	var placed := 0
	for x in range(3, g.sx - 3):
		for z in range(3, g.sz - 3):
			var y := g.sy - 1
			while y >= 0 and g.get_at(x, y, z) == 0:
				y -= 1
			var at := Vector3i(x, y + 1, z)
			if placed > 0 or y < 0 or m.build.check_module_space(at, Blocks.MINING_RIG, rot) != "":
				continue
			m.build.place_normal = Vector3i.UP
			placed = m.build.place_at(at)
	_check("a rig is built in build mode", placed == Modules.footprint(Blocks.MINING_RIG, 0).size() and st.block_count(Blocks.MINING_RIG) == 1,
		"%d placed, %s" % [placed, m.build.message])
	await MpBoot.free_main(m)


func _rates() -> void:
	var normal := _info(3, SystemInfo.Type.EMPTY)
	var belt := _info(3, SystemInfo.Type.MINING_BELT)
	var home := _info(0, SystemInfo.Type.HOME)
	_check("120 an hour in a normal system", is_equal_approx(MiningRig.rate_of(normal), 120.0), str(MiningRig.rate_of(normal)))
	_check("240 in a mining belt", is_equal_approx(MiningRig.rate_of(belt), 240.0), str(MiningRig.rate_of(belt)))
	_check("60 at home", is_equal_approx(MiningRig.rate_of(home), 60.0), str(MiningRig.rate_of(home)))
	for ring: int in [1, 2]:
		var info := _info(ring, SystemInfo.Type.EMPTY)
		var want := MiningRig.INNER_RATE if ring == 1 else MiningRig.RATE
		_check("rate of ring %d" % ring, is_equal_approx(MiningRig.rate_of(info), want), str(MiningRig.rate_of(info)))
	for ring: int in [0, 1, 2, 3, 4, 5, 6]:
		var info := _info(ring, SystemInfo.Type.EMPTY)
		var split := MiningRig.split_of(info)
		var want: Array[String] = []
		for ore: int in SystemContent.ores_for_ring(ring):
			want.append(Economy.ORE_ITEM[ore] as String)
		var have: Array = split.keys()
		have.sort()
		want.sort()
		var sum := 0.0
		for item: String in split:
			sum += split[item] as float
		_check("ring %d digs the ores of its ring, all of the rate" % ring,
			str(have) == str(want) and is_equal_approx(sum, MiningRig.rate_of(info)), "%s %.2f" % [have, sum])


func _digging() -> void:
	var info := _info(3, SystemInfo.Type.EMPTY)
	var split := MiningRig.split_of(info)
	var st := _station(1)
	_hour(st)
	_check("no field, nothing dug", st.amount(Economy.IRON_ORE) == 0.0)
	st.set_rig_field(info)
	_hour(st)
	var ok := true
	for item: String in split:
		ok = ok and absf(st.amount(item) - (split[item] as float)) < 0.01
	_check("an hour digs the rate", ok, str(st.storage))
	_check("nothing but ore", st.amount(Economy.STEEL) == 0.0 and st.amount(Economy.PARTS) == 0.0)

	var bare := _station(0)
	bare.set_rig_field(info)
	_hour(bare)
	_check("no rig, nothing", bare.amount(Economy.IRON_ORE) == 0.0)
	var two := _station(2)
	two.set_rig_field(info)
	_hour(two)
	_check("two rigs dig twice", absf(two.amount(Economy.IRON_ORE) - 2.0 * (split[Economy.IRON_ORE] as float)) < 0.01, str(two.amount(Economy.IRON_ORE)))
	var three := _station(3)
	three.set_rig_field(info)
	_hour(three)
	_check("a third adds nothing", absf(three.amount(Economy.IRON_ORE) - two.amount(Economy.IRON_ORE)) < 0.01, str(three.amount(Economy.IRON_ORE)))

	var near := _station(1, {Economy.IRON_ORE: 2999.0, Economy.CRYSTAL_ORE: 5000.0})
	near.set_rig_field(info)
	_hour(near)
	_check("stops at 3000 of a kind", is_equal_approx(near.amount(Economy.IRON_ORE), 3000.0), str(near.amount(Economy.IRON_ORE)))
	_check("never takes from a pile above it", is_equal_approx(near.amount(Economy.CRYSTAL_ORE), 5000.0))
	_check("the other kinds go on", near.amount(Economy.TITANIUM_ORE) > 1.0, str(near.amount(Economy.TITANIUM_ORE)))

	var wreck := _station(1)
	wreck.set_rig_field(info)
	wreck._alive = false
	_hour(wreck)
	_check("a wreck digs nothing", wreck.amount(Economy.IRON_ORE) == 0.0)


func _readout() -> void:
	var st := _station(1)
	st.set_rig_field(_info(3, SystemInfo.Type.EMPTY))
	var line := MiningRig.line(st)
	_check("the line names every ore and the hour", line == "Mining rig: +40 iron, +40 crystal, +40 titanium an hour", line)
	st.storage[Economy.IRON_ORE] = 3000.0
	line = MiningRig.line(st)
	_check("a full kind says so", line == "Mining rig: iron full, +40 crystal, +40 titanium an hour", line)
	st.storage[Economy.CRYSTAL_ORE] = 3000.0
	st.storage[Economy.TITANIUM_ORE] = 3000.0
	line = MiningRig.line(st)
	_check("all full", line == "Mining rig: storage full", line)
	_check("no rig, no line", MiningRig.line(_station(0)) == "")
	_check("no field, no line", MiningRig.line(_station(1)) == "")


## A rock of 7x7x7 cells centred on `pos`.
func _rock(space: SystemSpace, pos: Vector3) -> VoxelBody:
	var g := VoxelGrid.new(7, 7, 7)
	for x in 7:
		for y in 7:
			for z in 7:
				g.set_at(x, y, z, Blocks.ROCK)
	var a := VoxelBody.new()
	space.add_child(a)
	a.position = pos
	a.setup(g, 1.0, true)
	space.rocks.append(a)
	return a


## The glow and the beam: near, digging and with a rock in reach; nothing otherwise, and the rock stays whole.
func _look() -> void:
	var space := SystemSpace.new()
	_holder.add_child(space)
	var st := _station(1)
	st.get_parent().remove_child(st)
	space.add_child(st)
	st.set_rig_field(_info(3, SystemInfo.Type.EMPTY))
	var cam := Camera3D.new()
	space.add_child(cam)
	cam.position = Vector3(0, 0, 100)
	cam.make_current()
	await _frames(3)
	var fx := st.rig_fx
	fx.recheck()
	_check("a rig at work glows", fx.lit())
	_check("no rock, no beam", fx.beam_count() == 0)

	var far_rock := _rock(space, Vector3(0, 600, 0))
	var rock := _rock(space, Vector3(150, 40, 0))
	var cells := rock.grid.count
	await _frames(3)
	fx.recheck()
	_check("one beam", fx.beam_count() == 1, str(fx.beam_count()))
	var end := fx.beam_end(0)
	_check("it ends on the nearest rock", end != Vector3.INF and end.distance_to(rock.com_world()) < 7.0, str(end))
	_check("on its surface", end.distance_to(rock.com_world()) > 2.5, str(end.distance_to(rock.com_world())))
	_hour(st)
	_check("the rock stays whole", rock.grid.count == cells and far_rock.grid.count == cells)

	space.rocks.erase(rock)
	rock.position = Vector3(5000, 0, 0)
	far_rock.position = Vector3(0, 900, 0)
	await _frames(3)
	fx.recheck()
	_check("a rock beyond 800 m gets none", fx.lit() and fx.beam_count() == 0, str(fx.beam_count()))

	cam.position = Vector3(0, 0, 2000)
	fx.recheck()
	_check("nothing when he is far", not fx.lit() and fx.beam_count() == 0)
	cam.position = Vector3(0, 0, 100)
	for item: String in st.rig_field:
		st.storage[item] = 3000.0
	fx.recheck()
	_check("no glow with the storage full", not fx.lit())
	var bare := _station(0)
	_check("a station without a rig runs no show", not bare.rig_fx.is_processing())
	_check("one with a rig does", fx.is_processing())
	space.queue_free()
	await process_frame


## Builds a rig beside the home station, as build mode does.
func _add_rig(st: Station) -> bool:
	var spot := Vector3i(st.grid.sx + 4, st.grid.sy / 2, st.grid.sz / 2)
	var cells: Array[Vector3i] = []
	for o in Modules.footprint(Blocks.MINING_RIG, 0):
		cells.append(spot + o)
	var none := PackedByteArray()
	none.resize(cells.size())
	st.place_cells(cells, Modules.footprint_ids(Blocks.MINING_RIG), none, none)
	st.refresh_counts()
	return st.block_count(Blocks.MINING_RIG) == 1


## Founds an outpost whose design holds a rig beside the station, its factories off so that the ore stays ore.
func _rigged_outpost(m: Main, sys: int, title: String) -> Station:
	var bp := Blueprints.station()
	var g := (bp["grid"] as VoxelGrid)
	g = g.grown(Vector3i.ZERO, Vector3i(g.sx + 8, g.sy, g.sz))
	_check("rig on the design", Modules.stamp(g, Vector3i(g.sx - 4, g.sy / 2, g.sz / 2), Blocks.MINING_RIG, 0))
	bp["grid"] = g
	for k in 40:
		var pos := Vector3(0.0, 900.0 + 60.0 * k, 0.0).rotated(Vector3.FORWARD, 0.4 * k)
		var res := m.outposts.found(sys, pos, Basis.IDENTITY, bp, title)
		if res[0] != "":
			var st := m.outposts.body(res[0] as String)
			_quiet(st)
			return st
	return null


## Switches every factory off.
func _quiet(st: Station) -> void:
	for id in Economy.producers():
		for c: Vector3i in st._anchors.get(id, []) as Array:
			st.factory_off[c] = true
	st.refresh_counts(true)


func _away() -> void:
	var one := await _worked(3600.0)
	var many := await _worked(1.0)
	_check("a long absence equals the small steps", one == many, "%s / %s" % [one, many])


## One hour of an outpost with a rig, the clock moved in steps of `step` seconds; its storage as text.
func _worked(step: float) -> String:
	var m: Main = await _boot(MpScenario.new_state(1, "home"))
	m.state.world_time = 1000.0
	var sys := _foreign(m.state)
	var st := _rigged_outpost(m, sys, "Dig")
	for i in roundi(3600.0 / step):
		m.state.world_time += step
		m.outposts.tick()
	var out := ""
	for item: String in MiningRig.split_of(m.state.galaxy.get_system(sys)):
		out += "%s=%.9f;" % [item, st.amount(item)]
		_check("dug %s" % item, st.amount(item) > 1.0, str(st.amount(item)))
	await MpBoot.free_main(m)
	return out


func _home_and_outpost() -> void:
	var m: Main = await _boot(MpScenario.new_state(1, "home"))
	var home := m.station
	_check("the home has its field", not home.rig_field.is_empty())
	_check("the home digs at half", is_equal_approx(MiningRig.rate_of(m.state.galaxy.get_system(m.state.galaxy.home_id)), 60.0))
	var sys := _foreign(m.state)
	var st := _rigged_outpost(m, sys, "Apart")
	_check("an outpost has its field", not st.rig_field.is_empty())
	_quiet(home)
	var home_before := _print_of(home)
	m.state.world_time += 3600.0
	m.outposts.tick()
	_check("the outpost dug", st.amount(Economy.IRON_ORE) > 1.0, str(st.storage))
	_check("the home got nothing of it", _print_of(home) == home_before)
	var ore_before := st.amount(Economy.IRON_ORE)
	_check("rig at home", _add_rig(home))
	home.storage[Economy.IRON_ORE] = 0.0
	for i in 3600:
		home.tick_factory(1.0)
	_check("the home dug half", absf(home.amount(Economy.IRON_ORE) - 30.0) < 0.01, str(home.amount(Economy.IRON_ORE)))
	_check("the outpost got nothing of that", st.amount(Economy.IRON_ORE) == ore_before)

	# the rocks of the system are what he mines by hand: a rig takes none of them
	await _jump(m, sys)
	var cells := 0
	for r: Variant in m.system.rocks:
		cells += (r as VoxelBody).grid.count
	for i in 3600:
		st.tick_factory(1.0)
	var after := 0
	for r: Variant in m.system.rocks:
		after += (r as VoxelBody).grid.count
	_check("no rock loses a cell", cells == after, "%d -> %d" % [cells, after])
	await MpBoot.free_main(m)
