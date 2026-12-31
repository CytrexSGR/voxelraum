extends SceneTree
## Large pieces through the data paths (docs/plan-parts.md, rules 9 and 10): grid and blueprint files, turn and mirror,
## growth and split, undo and redo, ship and station design, and what the two repairs bring back after a hit.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_piece_data.gd

## The test ship: a hull deck with the core, a 4 piece (A), an armor 2 piece (B) and a glass 2 piece (C) on it.
const A := Vector3i(1, 3, 1)
const B := Vector3i(7, 3, 1)
const C := Vector3i(7, 3, 5)

var _failed := 0
var _main: Main
var _cmds: Commands
var _holder: Node3D


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _run() -> void:
	await process_frame
	InputSetup.install()
	VoxelBody.async_meshing = false
	_test_grid_file()
	_test_blueprint_file()
	_test_turn_and_mirror()
	_test_growth_and_split()
	_test_module_lamp()
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder
	await _test_ship_repair()
	await _test_ship_design()
	_holder.queue_free()
	await process_frame
	var scratch := OS.get_user_data_dir().path_join("piece_data_saves")
	DirAccess.make_dir_recursive_absolute(scratch)
	_main = await MpBoot.boot(self, 1, "home", scratch)
	_cmds = Commands.of(_main)
	await _test_station()
	await MpBoot.free_main(_main)
	_main = null
	_cmds = null
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- fixtures ----------------------------------------------------------------------------------------

func _put(g: VoxelGrid, low: Vector3i, n: int, id: int, paint := 0) -> void:
	var codes := Pieces.codes(n)
	var cube := Pieces.cube(low, n)
	for k in cube.size():
		var c := cube[k]
		g.set_at(c.x, c.y, c.z, id, 128, codes[k], paint)


## How many cells of the piece of `n` at `low` stand with their own code.
func _standing(g: VoxelGrid, low: Vector3i, n: int, id: int) -> int:
	var codes := Pieces.codes(n)
	var cube := Pieces.cube(low, n)
	var count := 0
	for k in cube.size():
		var c := cube[k]
		if g.get_at(c.x, c.y, c.z) == id and g.rot[g.index(c.x, c.y, c.z)] == codes[k]:
			count += 1
	return count


## The pieces of a grid as sorted "id size cells" lines, one per low corner: what every move and turn must keep.
func _pieces_of(g: VoxelGrid) -> PackedStringArray:
	var by := {}
	for i in g.cells.size():
		var id := g.cells[i]
		if id == 0 or not Pieces.takes(id) or g.rot[i] == 0:
			continue
		var c := g.coords(i)
		var key := [Pieces.low_of(g, c), id, Pieces.size_of(g.rot[i])]
		by[key] = (by.get(key, 0) as int) + 1
	var out := PackedStringArray()
	for key: Array in by:
		out.append("%d %d %d" % [key[1], key[2], by[key]])
	out.sort()
	return out


## A grid with a whole 4 piece, a whole 2 piece, a 2 piece that lost a cell, a single block, the core and a prop.
func _mixed_grid() -> VoxelGrid:
	var g := VoxelGrid.new(12, 6, 9)
	_put(g, Vector3i(0, 0, 0), 4, Blocks.HULL, 3)
	_put(g, Vector3i(5, 0, 0), 2, Blocks.GLASS)
	_put(g, Vector3i(5, 0, 3), 2, Blocks.LIGHT)
	g.set_index(g.index(6, 1, 4), 0)
	g.set_at(8, 0, 0, Blocks.ARMOR, 128, 0, 2)
	g.set_at(8, 0, 2, Blocks.CORE, 128)
	g.set_at(8, 0, 4, Blocks.PIPE, 128, 17)
	return g


# --- files -------------------------------------------------------------------------------------------

func _test_grid_file() -> void:
	var g := _mixed_grid()
	var back := GridCodec.decode(JSON.parse_string(JSON.stringify(GridCodec.encode(g))) as Dictionary)
	_check("grid file: a grid with pieces loads", back != null)
	if back != null:
		_check("grid file: every code survives", back.rot == g.rot and back.cells == g.cells and back.paint == g.paint)
	var bad := g.copy()
	bad.rot[bad.index(8, 0, 2)] = 30
	_check("grid file: a code on the core is refused", GridCodec.decode(GridCodec.encode(bad)) == null)
	bad = g.copy()
	bad.rot[bad.index(0, 0, 0)] = Pieces.MAX_CODE + 1
	_check("grid file: a code past the last one is refused", GridCodec.decode(GridCodec.encode(bad)) == null)
	bad = g.copy()
	bad.rot[bad.index(8, 0, 4)] = 24
	_check("grid file: an orientation past 23 on a prop is refused", GridCodec.decode(GridCodec.encode(bad)) == null)


func _clip_of(g: VoxelGrid) -> VoxelClip:
	return VoxelClip.from_region(g, Vector3i.ZERO, Vector3i(g.sx, g.sy, g.sz) - Vector3i.ONE)


func _test_blueprint_file() -> void:
	var clip := _clip_of(_mixed_grid())
	var back := VoxelClip.from_dict(JSON.parse_string(JSON.stringify(clip.to_dict())) as Dictionary)
	_check("blueprint: a clip with pieces loads", back != null)
	if back != null:
		_check("blueprint: every code survives", back.rots == clip.rots and back.ids == clip.ids)
	var i := clip.ids.find(Blocks.PIPE)
	clip.rots[i] = 24
	_check("blueprint: an orientation past 23 on a prop is refused", VoxelClip.from_dict(clip.to_dict()) == null)
	clip.rots[i] = 0
	clip.rots[0] = Pieces.MAX_CODE + 1
	_check("blueprint: a code past the last one is refused", VoxelClip.from_dict(clip.to_dict()) == null)


func _test_turn_and_mirror() -> void:
	# No prop or core here: only the pieces are asked.
	var g := VoxelGrid.new(8, 4, 5)
	_put(g, Vector3i(0, 0, 0), 4, Blocks.HULL)
	_put(g, Vector3i(5, 0, 0), 2, Blocks.PLATE)
	_put(g, Vector3i(5, 2, 3), 2, Blocks.ACCENT)
	g.set_index(g.index(6, 3, 4), 0)
	var want := _pieces_of(g)
	_check("turn: the fixture holds three pieces", want.size() == 3, str(want))
	var clip := _clip_of(g)
	for t in range(1, 4):
		var out := clip.rotated_y(t).mesh_grid()
		_check("turn %d: the same pieces, whole where they were whole" % t, _pieces_of(out) == want, str(_pieces_of(out)))
	var round_trip := clip.rotated_y(1).rotated_y(1).rotated_y(1).rotated_y(1)
	_check("four quarter turns give the clip back", round_trip.rots == clip.rots and round_trip.ids == clip.ids)
	for axes in range(1, 8):
		var out := clip.mirrored(axes).mesh_grid()
		_check("mirror %d: the same pieces" % axes, _pieces_of(out) == want, str(_pieces_of(out)))
		var twice := clip.mirrored(axes).mirrored(axes)
		_check("mirror %d twice gives the clip back" % axes, twice.rots == clip.rots and twice.ids == clip.ids)


func _test_growth_and_split() -> void:
	var g := _mixed_grid()
	var want := _pieces_of(g)
	var big := g.grown(Vector3i(3, 2, 5), Vector3i(g.sx + 4, g.sy + 2, g.sz + 6))
	_check("growth keeps the pieces", _pieces_of(big) == want, str(_pieces_of(big)))
	# Half of the 4 piece and the whole glass piece split off.
	for twin: String in ["native", "gd"]:
		var from := g.copy()
		var take := PackedInt32Array()
		for c in Pieces.cube(Vector3i(0, 0, 0), 4):
			if c.x >= 2:
				take.append(from.index(c.x, c.y, c.z))
		for c in Pieces.cube(Vector3i(5, 0, 0), 2):
			take.append(from.index(c.x, c.y, c.z))
		var r := from.extract(take) if twin == "native" else from.extract_gd(take)
		var part := r["grid"] as VoxelGrid
		var kept := 0
		for i in take:
			var q := g.coords(i) - (r["min"] as Vector3i)
			kept += 1 if part.rot[part.index(q.x, q.y, q.z)] == g.rot[i] else 0
		_check("split (%s): the part keeps every code" % twin, kept == take.size(), "%d of %d" % [kept, take.size()])
		var halves := 0
		for i in part.cells.size():
			if part.cells[i] == Blocks.HULL:
				halves += 1 if Pieces.low_of(part, part.coords(i)).x == -2 else 0
		_check("split (%s): a cut piece knows its low corner outside the new grid" % twin, halves == 32, str(halves))
		_check("split (%s): the rest keeps its half" % twin, _standing(from, Vector3i(0, 0, 0), 4, Blocks.HULL) == 32)


## A lamp shot off a module and a light piece built over the spot: the piece is not the module's.
func _test_module_lamp() -> void:
	for id: int in [Blocks.SHIPYARD, Blocks.ELECTRONICS_FAB, Blocks.TRADE_PORT]:
		var g := VoxelGrid.new(16, 12, 16)
		var at := Vector3i(6, 1, 6)
		Modules.stamp(g, at, id, 0)
		var lamp := Modules.NONE
		var ids := Modules.footprint_ids(id)
		var offs := Modules.footprint(id, 0)
		for k in ids.size():
			if ids[k] == Blocks.LIGHT and offs[k].x > 0 and offs[k].z > 0:
				lamp = at + offs[k]
		var all := Modules.module_cells(g, at).size()
		g.set_at(lamp.x, lamp.y, lamp.z, 0)
		_put(g, lamp, 2, Blocks.LIGHT)
		_check("%s: a light piece over its lost lamp is not part of it" % Blocks.NAME[id],
				_standing(g, lamp, 2, Blocks.LIGHT) == 8 and Modules.module_cells(g, at).size() == all - 1, "%d of %d" % [Modules.module_cells(g, at).size(), all])


# --- the ship ----------------------------------------------------------------------------------------

func _ship() -> Ship:
	var g := VoxelGrid.new(12, 7, 9)
	for x in 12:
		for y in 3:
			for z in 9:
				g.set_at(x, y, z, Blocks.HULL, 128)
	g.set_at(5, 1, 4, Blocks.CORE, 128)
	_put(g, A, 4, Blocks.HULL)
	_put(g, B, 2, Blocks.ARMOR)
	_put(g, C, 2, Blocks.GLASS, 3)
	var ship := Ship.new()
	_holder.add_child(ship)
	ship.setup_ship({"grid": g, "voxel_size": 0.5, "cockpit": Vector3(3.5, 2.5, 2.5)}, 0)
	ship.can_sleep = false
	return ship


## One hit that destroys exactly the cell `c` (not an edit of the builder).
func _shoot(ship: Ship, cells: Array[Vector3i]) -> void:
	var before := ship.grid.count
	for c in cells:
		ship.damage_sphere(ship.cell_center_world(c), 0.1, 100000.0, 1.0, 1.0)
	await physics_frame
	await physics_frame
	_check("setup: %d hits, %d blocks gone" % [cells.size(), before - ship.grid.count], before - ship.grid.count == cells.size())


## The builder's edit: what `build.place` and undo call.
func _build_on(ship: Ship, cells: Array[Vector3i], ids: PackedByteArray, rots: PackedByteArray, paints: PackedByteArray) -> void:
	ship.place_cells(cells, ids, rots, paints)


func _repair(ship: Ship) -> void:
	var state := GameState.new()
	state.credits = 1000000
	ShipRepair.apply(state, ship)


func _drop(ship: Ship) -> void:
	ship.queue_free()
	await physics_frame


func _test_ship_repair() -> void:
	var ship := _ship()
	await physics_frame
	var lost: Array[Vector3i] = [A, A + Vector3i(3, 3, 3), A + Vector3i(1, 3, 0), C]
	await _shoot(ship, lost)
	_check("after the hit the piece is incomplete", _standing(ship.grid, A, 4, Blocks.HULL) == 61)
	_repair(ship)
	_check("repair: the shot blocks come back into their pieces",
			_standing(ship.grid, A, 4, Blocks.HULL) == 64 and _standing(ship.grid, C, 2, Blocks.GLASS) == 8,
			"%d %d" % [_standing(ship.grid, A, 4, Blocks.HULL), _standing(ship.grid, C, 2, Blocks.GLASS)])
	_check("repair: the paint of the piece comes back", ship.grid.paint[ship.grid.index(C.x, C.y, C.z)] == 3)
	# A whole piece shot away is still the design.
	await _shoot(ship, Pieces.cube(B, 2))
	_repair(ship)
	_check("repair: a piece shot away whole comes back", _standing(ship.grid, B, 2, Blocks.ARMOR) == 8)
	await _drop(ship)


func _test_ship_design() -> void:
	# Cutting one block of a damaged piece: the shot ones stay in the design, the cut one does not.
	var ship := _ship()
	await physics_frame
	await _shoot(ship, [A, A + Vector3i(3, 3, 3)] as Array[Vector3i])
	var cut := A + Vector3i(0, 3, 3)
	ship.remove_cell(cut)
	_repair(ship)
	_check("cut one block: shot blocks come back, the cut one does not",
			_standing(ship.grid, A, 4, Blocks.HULL) == 63 and ship.grid.get_at(cut.x, cut.y, cut.z) == 0,
			"%d stand" % _standing(ship.grid, A, 4, Blocks.HULL))
	await _drop(ship)
	# Removing a damaged piece: nothing of it comes back. Its undo brings the shot blocks back into the design.
	ship = _ship()
	await physics_frame
	var shot: Array[Vector3i] = [B, B + Vector3i(1, 1, 1), B + Vector3i(0, 1, 0)]
	await _shoot(ship, shot)
	var left := Pieces.cells(ship.grid, B + Vector3i(1, 0, 0))
	var ids := PackedByteArray()
	var rots := PackedByteArray()
	var paints := PackedByteArray()
	for c in left:
		var i := ship.grid.index(c.x, c.y, c.z)
		ids.append(ship.grid.cells[i])
		rots.append(ship.grid.rot[i])
		paints.append(ship.grid.paint[i])
	ship.remove_cells(left)
	_check("remove a damaged piece: none of it stays in the design", _standing(ship.design, B, 2, Blocks.ARMOR) == 0,
			"%d in the design" % _standing(ship.design, B, 2, Blocks.ARMOR))
	_check("remove a damaged piece: repair has no block to bring", (ShipRepair.quote(ship)["cells"] as int) == 0, str(ShipRepair.quote(ship)))
	ship.place_cells(left, ids, rots, paints)
	_check("undo of the removal: the whole piece is the design again", _standing(ship.design, B, 2, Blocks.ARMOR) == 8)
	_repair(ship)
	_check("undo of the removal: repair completes the piece", _standing(ship.grid, B, 2, Blocks.ARMOR) == 8)
	await _drop(ship)
	# A hole filled by the player is remembered through removing the piece and undoing that.
	ship = _ship()
	await physics_frame
	await _shoot(ship, [B] as Array[Vector3i])
	_build_on(ship, [B] as Array[Vector3i], PackedByteArray([Blocks.HULL]), PackedByteArray([0]), PackedByteArray([0]))
	left = Pieces.cells(ship.grid, B + Vector3i(1, 0, 0))
	ids = PackedByteArray()
	rots = PackedByteArray()
	paints = PackedByteArray()
	for c in left:
		var i := ship.grid.index(c.x, c.y, c.z)
		ids.append(ship.grid.cells[i])
		rots.append(ship.grid.rot[i])
		paints.append(ship.grid.paint[i])
	ship.remove_cells(left)
	_build_on(ship, left, ids, rots, paints)
	ship.remove_cell(B)
	_check("fill, remove, undo, unfill: the hole is the design's again", _standing(ship.design, B, 2, Blocks.ARMOR) == 8
			and (ShipRepair.quote(ship)["cells"] as int) == 1, "%d %s" % [_standing(ship.design, B, 2, Blocks.ARMOR), ShipRepair.quote(ship)])
	await _drop(ship)
	# Paint on a damaged piece colours its destroyed blocks too, also one a single block stands in.
	ship = _ship()
	await physics_frame
	var holes: Array[Vector3i] = [A, A + Vector3i(3, 3, 3)]
	await _shoot(ship, holes)
	_build_on(ship, [A] as Array[Vector3i], PackedByteArray([Blocks.HULL]), PackedByteArray([0]), PackedByteArray([0]))
	ship.set_paint(Pieces.cells(ship.grid, A + Vector3i(1, 0, 0)), 2)
	ship.remove_cell(A)
	_repair(ship)
	var painted := Pieces.cube(A, 4).filter(func(q: Vector3i) -> bool: return ship.grid.paint[ship.grid.index(q.x, q.y, q.z)] == 2).size()
	_check("paint on a damaged piece: repair brings back one colour", _standing(ship.grid, A, 4, Blocks.HULL) == 64 and painted == 64,
			"%d painted" % painted)
	await _drop(ship)
	# Block by block: the holes leave the design with the last block of the piece, not before.
	ship = _ship()
	await physics_frame
	await _shoot(ship, [B] as Array[Vector3i])
	left = Pieces.cells(ship.grid, B + Vector3i(1, 0, 0))
	for k in left.size() - 1:
		ship.remove_cell(left[k])
	_check("block by block: the hole stays while a block stands", ship.design.get_at(B.x, B.y, B.z) == Blocks.ARMOR)
	ship.remove_cell(left[left.size() - 1])
	_check("block by block: the hole goes with the last block", _standing(ship.design, B, 2, Blocks.ARMOR) == 0)
	await _drop(ship)
	# A single block built into a hole, then the piece removed, then the single block: no crumb is left.
	ship = _ship()
	await physics_frame
	await _shoot(ship, [B] as Array[Vector3i])
	ship.place_cell(B, Blocks.HULL)
	ship.remove_cells(Pieces.cells(ship.grid, B + Vector3i(1, 0, 0)))
	ship.remove_cell(B)
	_check("a filled hole: nothing of the removed piece returns", (ShipRepair.quote(ship)["cells"] as int) == 0,
			str(ShipRepair.quote(ship)))
	await _drop(ship)


# --- the station -------------------------------------------------------------------------------------

func _fill_storage(st: Station, amount: float) -> void:
	for it: String in Economy.ITEMS:
		st.storage[it] = amount
	for id: int in Economy.KIT_ITEMS:
		st.storage[Economy.KIT_ITEMS[id] as String] = 0.0


func _cell_lists(cells: Array[Vector3i]) -> Array:
	var out: Array = []
	for c in cells:
		out.append([c.x, c.y, c.z])
	return out


func _place(st: Station, low: Vector3i, n: int, id: int) -> CmdResult:
	var ids := PackedByteArray()
	ids.resize(n * n * n)
	ids.fill(id)
	var c := low - BuildUndo.offset_of(st)
	return _cmds.submit("local", "build.place", {"target": "station", "cells": _cell_lists(Pieces.cube(c, n)),
			"ids": Array(ids), "rots": Array(Pieces.codes(n))}, "ui")


## Stable-frame positions: the grid may grow between the steps.
func _here(st: Station, low: Vector3i) -> Vector3i:
	return low - BuildUndo.offset_of(st)


func _count(st: Station, low: Vector3i, n: int, id: int) -> int:
	return _standing(st.grid, _here(st, low), n, id)


func _in_design(st: Station, low: Vector3i, n: int) -> int:
	var count := 0
	for s in Pieces.cube(low, n):
		if st.design.has(s):
			count += 1
	return count


## The player takes `cells` (grid frame) down: the grid and the design, as `build.remove` does.
func _take_down(st: Station, cells: Array[Vector3i]) -> void:
	var off := BuildUndo.offset_of(st)
	var stable: Array[Vector3i] = []
	for c in cells:
		stable.append(c + off)
	st.remove_cells(cells)
	st.design_edited(stable)


func _report(snap: Dictionary, st: Station) -> void:
	var d := RaidReport.diff(snap, st)
	var r := RaidReport.empty("live", 0, {})
	RaidReport.set_loss(r, d["counts"] as Dictionary, d["exact"] as bool, d["part"] as Dictionary)
	RaidReport.set_fix(r, RaidReport.fix_fields(snap, d))
	_main.raid_log.reports.clear()
	_main.raid_log._push(r)


func _test_station() -> void:
	var m := _main
	var st := m.station
	m.build.target = st
	m.player.global_position = st.com_world() + Vector3(0, 0, Tuning.g().dock_range * 0.4)
	m.player.linear_velocity = Vector3.ZERO
	_fill_storage(st, 100000.0)
	await physics_frame
	st.keep_design()  # creative mode keeps one: it hears of every build edit
	# On top of the highest block, so the pieces stand free and hang on the station.
	var top := -1
	for i in st.grid.cells.size():
		if st.grid.cells[i] != 0 and (top < 0 or st.grid.coords(i).y > st.grid.coords(top).y):
			top = i
	var a := st.grid.coords(top) + Vector3i(0, 1, 0) + BuildUndo.offset_of(st)
	var b := a + Vector3i(4, 0, 0)
	var c := a + Vector3i(0, 0, 4)  # on A, not on B: B gets taken down
	var placed := _place(st, a, 4, Blocks.HULL)
	_check("station: a 4 piece is placed", placed.ok, placed.reason)
	_check("station: a 2 piece is placed", _place(st, b, 2, Blocks.ARMOR).ok)
	_check("station: a second 2 piece is placed", _place(st, c, 2, Blocks.GLASS).ok)
	_check("station: the codes are in the grid and the design",
			_count(st, a, 4, Blocks.HULL) == 64 and _count(st, b, 2, Blocks.ARMOR) == 8 and _in_design(st, c, 2) == 8
			and (st.design.get(a + Vector3i(1, 0, 0), Vector3i.ZERO) as Vector3i).y == 10)
	_cmds.submit("local", "build.undo", {"target": "station"}, "ui")
	_check("undo takes the last piece out of grid and design", _count(st, c, 2, Blocks.GLASS) == 0 and _in_design(st, c, 2) == 0)
	_cmds.submit("local", "build.redo", {"target": "station"}, "ui")
	_check("redo brings the piece back with its codes", _count(st, c, 2, Blocks.GLASS) == 8 and _in_design(st, c, 2) == 8)
	_cmds.submit("local", "build.remove", {"target": "station", "cells": _cell_lists(Pieces.cube(_here(st, c), 2))}, "ui")
	_cmds.submit("local", "build.undo", {"target": "station"}, "ui")
	_check("undo of a removal brings the codes back", _count(st, c, 2, Blocks.GLASS) == 8)
	# The raid takes some of A, some of B and all of C.
	var snap := RaidReport.snapshot(st)
	var shot_a: Array[Vector3i] = [_here(st, a + Vector3i(0, 3, 0)), _here(st, a + Vector3i(3, 3, 3)), _here(st, a + Vector3i(2, 3, 1))]
	var shot_b: Array[Vector3i] = [_here(st, b + Vector3i(1, 1, 0)), _here(st, b + Vector3i(0, 1, 1))]
	var gone: Array[Vector3i] = []
	gone.append_array(shot_a)
	gone.append_array(shot_b)
	gone.append_array(Pieces.cube(_here(st, c), 2))
	st.remove_cells(gone)
	_report(snap, st)
	# The player takes the rest of B down and cuts one block of A.
	_take_down(st, Pieces.cells(st.grid, _here(st, b)))
	var cut := a + Vector3i(0, 3, 3)
	_take_down(st, [_here(st, cut)] as Array[Vector3i])
	_check("station design: the holes of a removed piece go with it", _in_design(st, b, 2) == 0, "%d left" % _in_design(st, b, 2))
	_check("station design: the holes of a cut piece stay", _in_design(st, a, 4) == 63 and not st.design.has(cut),
			"%d in the design" % _in_design(st, a, 4))
	var p := RaidRepair.plan(st, m.raid_log.reports, m.build)
	var cells := p["cells"] as Array[Vector3i]
	var rots := p["rots"] as PackedByteArray
	var high := 0
	for r in rots:
		high = maxi(high, r)
	_check("raid plan: the shot blocks of A and all of C, nothing of B", cells.size() == 3 + 8, "%d cells" % cells.size())
	_check("raid plan: no value past the last code leaves the report", high <= Pieces.MAX_CODE, str(high))
	var res := RaidRepair.run(m, m.raid_log)
	_check("raid repair runs", res["ok"] as bool, res["text"] as String)
	_check("raid repair: A is whole but for the cut block", _count(st, a, 4, Blocks.HULL) == 63, str(_count(st, a, 4, Blocks.HULL)))
	_check("raid repair: C is rebuilt as a piece", _count(st, c, 2, Blocks.GLASS) == 8, str(_count(st, c, 2, Blocks.GLASS)))
	_check("raid repair: nothing of B comes back", Pieces.cube(_here(st, b), 2).all(func(q: Vector3i) -> bool: return st.grid.get_at(q.x, q.y, q.z) == 0))
	_check("raid repair: the report lists nothing more", RaidRepair.open_reports(m.raid_log.reports).is_empty(),
			str(m.raid_log.reports[0]["fix_n"]))
	# A damaged piece taken down and nothing else lost: the report closes without placing a block.
	snap = RaidReport.snapshot(st)
	st.remove_cells([_here(st, c)] as Array[Vector3i])
	_report(snap, st)
	_take_down(st, Pieces.cells(st.grid, _here(st, c + Vector3i(1, 0, 0))))
	res = RaidRepair.run(m, m.raid_log)
	_check("raid repair after a removal: nothing to repair", (res["placed"] as int) == 0 and (res["text"] as String) == "Nothing to repair.", res["text"] as String)
	_check("raid repair after a removal: the report is closed", RaidRepair.open_reports(m.raid_log.reports).is_empty())
	_check("raid repair after a removal: the piece stays away", _count(st, c, 2, Blocks.GLASS) == 0)
	# A damaged piece taken down and put back by undo is as damaged in the design as before: with its holes.
	_check("station: a 2 piece at the same place again", _place(st, c, 2, Blocks.ARMOR).ok)
	st.remove_cells([_here(st, c), _here(st, c + Vector3i(1, 1, 1))] as Array[Vector3i])
	var standing := Pieces.cells(st.grid, _here(st, c + Vector3i(1, 0, 0)))
	_cmds.submit("local", "build.remove", {"target": "station", "cells": _cell_lists(standing)}, "ui")
	_check("station: a removed damaged piece leaves the design", _in_design(st, c, 2) == 0)
	_cmds.submit("local", "build.undo", {"target": "station"}, "ui")
	_check("station: undo of the removal keeps the holes in the design", _count(st, c, 2, Blocks.ARMOR) == 6 and _in_design(st, c, 2) == 8,
			"%d stand, %d in the design" % [_count(st, c, 2, Blocks.ARMOR), _in_design(st, c, 2)])
	# The six that stand, in an order that leaves nothing hanging loose on the way.
	for off: Vector3i in [Vector3i(0, 0, 1), Vector3i(0, 1, 1), Vector3i(1, 0, 1), Vector3i(0, 1, 0), Vector3i(1, 1, 0), Vector3i(1, 0, 0)]:
		var q := _here(st, c + off)
		var r := _cmds.submit("local", "build.remove", {"target": "station", "cells": _cell_lists([q] as Array[Vector3i])}, "ui")
		_check("station: one block goes", r.ok, r.reason)
	_check("station: the same block by block", _in_design(st, c, 2) == 0)
	for k in 6:
		_cmds.submit("local", "build.undo", {"target": "station"}, "ui")
	_check("station: and undone block by block", _count(st, c, 2, Blocks.ARMOR) == 6 and _in_design(st, c, 2) == 8,
			"%d stand, %d in the design" % [_count(st, c, 2, Blocks.ARMOR), _in_design(st, c, 2)])
	var painted := _cmds.submit("local", "build.paint", {"target": "station", "cells": _cell_lists([_here(st, c + Vector3i(1, 0, 0))] as Array[Vector3i]), "paint": 1}, "ui")
	_check("station: the damaged piece is painted", painted.ok, painted.reason)
	var one_colour := Pieces.cube(c, 2).all(func(q: Vector3i) -> bool: return (st.design.get(q, Vector3i.ZERO) as Vector3i).z == 1)
	_check("station: paint on a damaged piece colours its holes in the design", one_colour,
			str(Pieces.cube(c, 2).map(func(q: Vector3i) -> int: return (st.design.get(q, Vector3i.ZERO) as Vector3i).z)))
