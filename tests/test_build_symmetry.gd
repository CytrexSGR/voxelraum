extends SceneTree
## Symmetry on stations (docs/plan-builder-1.md P2): up to three mirror planes, every tool, modules mirrored with their
## orientation, each mirrored action ONE undo step. Plain logic (no Main): the commands run on their direct path, which is
## the same code the host runs.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_build_symmetry.gd

const N := 44
const LO := 9   # the cube is cells 9..31 on every axis, so the plane through the core cell 20 is its centre
const HI := 31
const PIV := 40  # 2 * 20.5 - 1: the mirror image of cell coordinate v is 40 - v

var _failed := 0
var _holder: Node3D
var _station: Station
var _ship: Ship
var _build: BuildMode


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


## A solid cube of S_HULL, the CORE in the middle cell: the three planes (x, y, z) all run through the cube's centre.
func _cube() -> Dictionary:
	var g := VoxelGrid.new(N, N, N)
	for x in range(LO, HI + 1):
		for y in range(LO, HI + 1):
			for z in range(LO, HI + 1):
				g.set_at(x, y, z, Blocks.S_HULL)
	g.set_at(20, 20, 20, Blocks.CORE)
	return {"grid": g, "voxel_size": 1.0}


func _fresh() -> void:
	for n in _holder.get_children():
		_holder.remove_child(n)
		n.queue_free()
	_station = Station.new()
	_holder.add_child(_station)
	_station.setup_station(_cube())
	_ship = Ship.new()
	_holder.add_child(_ship)
	_ship.setup_ship(Blueprints.player(), 0)
	_ship.global_position = Vector3(0, 0, 80)
	_build = BuildMode.new()
	_holder.add_child(_build)
	_build.setup(_station, _ship)
	_build.target = _station
	_stock(100000.0)
	_build.select(Economy.STATION_PALETTE.find(Blocks.S_HULL))


func _stock(v: float) -> void:
	for it in Economy.ITEMS:
		_station.storage[it] = v


func _storage() -> Dictionary:
	var out := {}
	for it: String in Economy.ITEMS:
		out[it] = _station.amount(it)
	return out


func _storage_same(a: Dictionary, b: Dictionary) -> bool:
	for it: String in a:
		if absf((a[it] as float) - (b.get(it, 0.0) as float)) > 1e-6:
			return false
	return true


func _steel_cost() -> float:
	return Economy.cost_of(Blocks.S_HULL).get(Economy.STEEL, 0.0) as float


func _id(c: Vector3i) -> int:
	return _station.grid.get_at(c.x, c.y, c.z)


## Order-independent hash of the grid: position, id, rotation, paint.
func _hash() -> int:
	var g := _station.grid
	var off := BuildUndo.offset_of(_station)
	var h := 0
	for z in g.sz:
		for y in g.sy:
			for x in g.sx:
				var i := g.index(x, y, z)
				if g.cells[i] != 0:
					h += hash([x + off.x, y + off.y, z + off.z, g.cells[i], g.rot[i], g.paint[i]])
	return h


static func _flip(c: Vector3i, mask: int) -> Vector3i:
	var out := c
	for a in 3:
		if (mask & (1 << a)) != 0:
			out[a] = PIV - c[a]
	return out


func _run() -> void:
	await process_frame
	InputSetup.install()
	VoxelBody.async_meshing = false
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder
	_orientation_math()
	_fresh()
	await physics_frame
	await physics_frame
	await _planes_and_keys()
	await _box_two_planes()
	await _box_three_planes()
	await _single_and_remove()
	await _place_ghost_colours()
	await _clear_and_paint()
	await _module_place()
	await _module_paste()
	await _refusals()
	await _host_path()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- orientation math ---------------------------------------------------------------------------------------

## For every module with a footprint, every one of the 24 orientations and all 7 plane subsets: the mirrored orientation exists,
## its footprint is the mirrored footprint, and the muzzle points to the mirrored direction. Mirroring twice is the identity.
func _orientation_math() -> void:
	var ids: Array[int] = [Blocks.TURRET, Blocks.LASER_M, Blocks.LASER_L, Blocks.CANNON_S, Blocks.MISSILE_M]
	var bad_fp := ""
	var bad_mz := ""
	var bad_inv := ""
	var combos := 0
	for id in ids:
		for rot in Modules.ORIENT_COUNT:
			for mask in range(1, 8):
				var r2 := Modules.mirrored(rot, mask)
				combos += 1
				var want := {}
				for o in Modules.footprint(id, rot):
					var f := o
					for a in 3:
						if (mask & (1 << a)) != 0:
							f[a] = -o[a]
					want[f] = true
				var got := {}
				for o in Modules.footprint(id, r2):
					got[o] = true
				if want.size() != got.size():
					bad_fp = "id %d rot %d mask %d: size" % [id, rot, mask]
				for k: Vector3i in want:
					if not got.has(k):
						bad_fp = "id %d rot %d mask %d" % [id, rot, mask]
				var m0 := Modules.muzzle(id, rot)
				var m1 := Modules.muzzle(id, r2)
				var fm := m0
				for a in 3:
					if (mask & (1 << a)) != 0:
						fm[a] = -m0[a]
				if m1.distance_to(fm) > 1e-4:
					bad_mz = "id %d rot %d mask %d: %s vs %s" % [id, rot, mask, m1, fm]
				if Modules.mirrored(r2, mask) != rot:
					bad_inv = "rot %d mask %d" % [rot, mask]
	print("MEASURE orientation combos checked: ", combos)
	_check("math: the footprint of a mirrored orientation is the mirrored footprint", bad_fp == "", bad_fp)
	_check("math: the muzzle of a mirrored orientation points to the mirrored direction", bad_mz == "", bad_mz)
	_check("math: mirroring twice is the identity", bad_inv == "", bad_inv)
	var legacy := true
	for rot in Modules.ORIENT_COUNT:
		legacy = legacy and Modules.mirror_x(rot) == Modules.mirrored(rot, 1)
	_check("math: mirror_x is the x-plane case", legacy)


# --- planes and keys ----------------------------------------------------------------------------------------

func _planes_and_keys() -> void:
	_fresh()
	await physics_frame
	_check("planes: none on at the start", _build.mirror_axes() == 0 and not _build.mirror_active())
	for a in 3:
		_build.toggle_mirror_axis(a)
	_check("planes: M, comma and period switch x, y and z", _build.mirror_axes() == 7 and _build.mirror, str(_build.mirror_axes()))
	_check("planes: mirror_cell flips each axis through the core", _build.mirror_cell(Vector3i(24, 33, 25), 0) == Vector3i(16, 33, 25)
		and _build.mirror_cell(Vector3i(24, 33, 25), 1) == Vector3i(24, 7, 25) and _build.mirror_cell(Vector3i(24, 33, 25), 2) == Vector3i(24, 33, 15))
	_check("planes: a cell on a plane is its own partner", _build.mirror_cell(Vector3i(20, 33, 25), 0) == Vector3i(20, 33, 25))
	_check("planes: 3 planes give 7 images of an off-plane cell", _build._sym_images(Vector3i(24, 33, 25)).size() == 7)
	_check("planes: a cell on one plane has 3 images", _build._sym_images(Vector3i(20, 33, 25)).size() == 3)
	_check("planes: the core cell has none", _build._sym_images(Vector3i(20, 20, 20)).is_empty())
	_build.toggle_mirror_axis(1)
	_check("planes: each plane switches off alone", _build.mirror_axes() == 5)
	_build.toggle_mirror_axis(0)
	_build.toggle_mirror_axis(2)
	_check("planes: all off again", _build.mirror_axes() == 0 and not _build.mirror_active())
	# The three keys through the real input path.
	var keys: Array[Key] = [KEY_M, KEY_COMMA, KEY_PERIOD]
	_build.active = true
	for k in 3:
		var e := InputEventKey.new()
		e.physical_keycode = keys[k]
		e.keycode = keys[k]
		e.pressed = true
		_build._unhandled_input(e)
	_build.active = false
	_check("keys: M, comma and period reach the three planes", _build.mirror_axes() == 7, str(_build.mirror_axes()))
	_build.toggle_mirror_axis(0)
	_build.toggle_mirror_axis(1)
	_build.toggle_mirror_axis(2)
	# The ship keeps its one plane and its own state.
	_build.target = _ship
	_check("planes: the station's planes do not leak to the ship", _build.mirror_axes() == 0)
	_build.toggle_mirror_axis(0)
	_check("planes: the ship has x", _build.mirror_axes() == 1)
	_build.toggle_mirror_axis(0)
	_build.target = _station


# --- the box fill ---------------------------------------------------------------------------------------------

func _box_cells(mn: Vector3i, mx: Vector3i) -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	for z in range(mn.z, mx.z + 1):
		for y in range(mn.y, mx.y + 1):
			for x in range(mn.x, mx.x + 1):
				out.append(Vector3i(x, y, z))
	return out


func _box_two_planes() -> void:
	_fresh()
	await physics_frame
	_build.toggle_mirror_axis(0)
	_build.toggle_mirror_axis(2)
	var h0 := _hash()
	var s0 := _storage()
	var n0 := _station.grid.count
	var mn := Vector3i(24, 32, 24)
	var mx := Vector3i(26, 33, 26)  # 3 x 2 x 3 = 18 cells on the top face
	var placed := _build.fill_box(mn, mx, Blocks.S_HULL)
	_check("box 2 planes: 4 boxes of 18 cells placed in one call", placed == 72 and _station.grid.count == n0 + 72, "%d, count +%d" % [placed, _station.grid.count - n0])
	var congruent := true
	var cells := 0
	for m: int in [0, 1, 4, 5]:
		for c in _box_cells(mn, mx):
			var f := _flip(c, m)
			cells += 1
			if _id(f) != Blocks.S_HULL:
				congruent = false
	_check("box 2 planes: all four boxes are full and are the mirror images of each other", congruent and cells == 72)
	# nothing else changed: the same box on a station without symmetry plus the other three give the same grid
	var h1 := _hash()
	var steel_spent := (s0[Economy.STEEL] as float) - _station.amount(Economy.STEEL)
	_check("box 2 planes: paid once for 72 cells", absf(steel_spent - _steel_cost() * 72.0) < 1e-3, str(steel_spent))
	_check("box 2 planes: ONE undo step", _build.undo_steps() == 1, str(_build.undo_steps()))
	_check("box 2 planes: one undo removes all four", _build.step_history(false) and _hash() == h0 and _storage_same(_storage(), s0) and _station.grid.count == n0,
		"count %d vs %d, storage same %s" % [_station.grid.count, n0, _storage_same(_storage(), s0)])
	_check("box 2 planes: one redo puts all four back", _build.step_history(true) and _hash() == h1)
	# a box that straddles a plane meets its own image: every cell once
	_fresh()
	await physics_frame
	_build.toggle_mirror_axis(0)
	var n1 := _station.grid.count
	var placed2 := _build.fill_box(Vector3i(18, 32, 24), Vector3i(23, 32, 24), Blocks.S_HULL)  # x 18..23 straddles the plane (images 22..17)
	_check("box straddling a plane: each cell once (x 17..23 = 7 cells)", placed2 == 7 and _station.grid.count == n1 + 7, "%d, +%d" % [placed2, _station.grid.count - n1])
	_check("box straddling a plane: one undo step", _build.undo_steps() == 1)
	# a box that straddles the plane without touching the body through its image is still fully placed if both connect
	# a 1-plane fill matches the old ship behaviour: 2 boxes
	_fresh()
	await physics_frame
	_build.toggle_mirror_axis(0)
	var n2 := _station.grid.count
	_check("box 1 plane: two boxes", _build.fill_box(mn, mx, Blocks.S_HULL) == 36 and _station.grid.count == n2 + 36)


func _box_three_planes() -> void:
	_fresh()
	await physics_frame
	for a in 3:
		_build.toggle_mirror_axis(a)
	var h0 := _hash()
	var s0 := _storage()
	var mn := Vector3i(24, 32, 24)
	var mx := Vector3i(25, 33, 25)  # 2 x 2 x 2 = 8 cells, images at y 7..8, x 15..16, z 15..16
	var placed := _build.fill_box(mn, mx, Blocks.S_HULL)
	_check("box 3 planes: 8 boxes of 8 cells", placed == 64, str(placed))
	var ok := true
	for m in range(8):
		for c in _box_cells(mn, mx):
			ok = ok and _id(_flip(c, m)) == Blocks.S_HULL
	_check("box 3 planes: every one of the 8 boxes is full", ok)
	_check("box 3 planes: ONE undo step, one undo restores grid and storage", _build.undo_steps() == 1 and _build.step_history(false) and _hash() == h0 and _storage_same(_storage(), s0))


# --- place, remove ---------------------------------------------------------------------------------------------

func _single_and_remove() -> void:
	_fresh()
	await physics_frame
	for a in 3:
		_build.toggle_mirror_axis(a)
	var h0 := _hash()
	var c := Vector3i(24, 32, 25)
	_check("place 3 planes: one block places 8", _build.place_at(c) == 8)
	var all := true
	for m in range(8):
		all = all and _id(_flip(c, m)) == Blocks.S_HULL
	_check("place 3 planes: all 8 cells hold the block", all)
	_check("place 3 planes: ONE undo step", _build.undo_steps() == 1)
	var h1 := _hash()
	_check("remove 3 planes: removing one takes all 8 (one step)", _build.remove_at(c) == 8 and _build.undo_steps() == 2 and _hash() == h0)
	_check("remove 3 planes: undo brings all 8 back", _build.step_history(false) and _hash() == h1)
	_check("place 3 planes: undo of the place removes all 8", _build.step_history(false) and _hash() == h0)
	# on a plane: 4 cells (x on the plane)
	var on := Vector3i(20, 32, 25)
	_check("place on a plane: 4 cells", _build.place_at(on) == 4)


## Colour of a place ghost slot: 1 green, -1 red, 0 hidden.
func _ghost_colour(i: int) -> int:
	if not _build._ghosts[i].visible:
		return 0
	var col := (_build._ghosts[i].material_override as StandardMaterial3D).albedo_color
	return 1 if col.g > col.r else -1


## The place ghosts are coloured by what `place_at` will do with each image: green where it builds, red where it skips
## (playtest 2026-12-12: all 8 ghosts green while 4 of the 7 images were "Not connected" and only 4 blocks were built).
func _place_ghost_colours() -> void:
	_fresh()
	await physics_frame
	_build._ensure_ghosts()
	_build.toggle_mirror_axis(0)
	_build.toggle_mirror_axis(1)
	var c := Vector3i(24, 32, 25)
	var id := _build.selected_block()
	_check("ghost colours: setup, planes x and y give 3 images", _build._sym_images(c).size() == 3)
	# One image cell is taken by another block: place_at skips that image.
	var taken := Vector3i(16, 8, 25)
	_check("ghost colours: setup, take one image cell", _station.place_cells([taken] as Array[Vector3i], PackedByteArray([Blocks.S_HULL]), PackedByteArray([0]), PackedByteArray([0])) == 1)
	_build.tool = BuildMode.Tool.PLACE
	_build.ghost_reason = _build.check_cell(c, id)
	_build.pick_info = {"hit": c + Vector3i.DOWN, "place": c, "normal": Vector3i.UP}
	_build._update_ghosts()
	var colours: Array[int] = []
	var want: Array[int] = [1 if _build.ghost_reason == "" else -1]
	for m in _build._sym_images(c):
		want.append(1 if _build.check_cell(m, id) == "" else -1)
	for i in 4:
		colours.append(_ghost_colour(i))
	print("MEASURE place ghosts: colours %s, expected %s, images %s" % [colours, want, _build._sym_images(c)])
	_check("ghost colours: each ghost is coloured by its own check_cell", colours == want and want.count(-1) == 1 and want.count(1) == 3, "%s vs %s" % [colours, want])
	var n0 := _station.grid.count
	var placed := _build.place_at(c)
	_check("ghost colours: the green ghosts are exactly the blocks that get built", placed == want.count(1) and _station.grid.count == n0 + placed, "%d placed, %s" % [placed, want])
	# A refused main cell (budget or taken) turns every ghost red, as before.
	_stock(0.0)
	_build.ghost_reason = "x"
	_build._update_ghosts()
	_check("ghost colours: with the main cell refused all stay red", _ghost_colour(0) == -1 and _ghost_colour(1) == -1 and _ghost_colour(2) == -1)


func _clear_and_paint() -> void:
	_fresh()
	await physics_frame
	for a in 3:
		_build.toggle_mirror_axis(a)
	_build.fill_box(Vector3i(24, 32, 24), Vector3i(25, 33, 25), Blocks.S_HULL)
	var steps := _build.undo_steps()
	var h_full := _hash()
	var removed := _build.clear_box(Vector3i(24, 32, 24), Vector3i(25, 33, 25))
	_check("clear 3 planes: 8 boxes cleared in one call", removed == 64, str(removed))
	_check("clear 3 planes: one undo step", _build.undo_steps() == steps + 1)
	_check("clear 3 planes: undo restores", _build.step_history(false) and _hash() == h_full)
	# paint
	var cells: Array[Vector3i] = [Vector3i(24, 32, 24)]
	_build.paint_idx = 3
	var p0 := _build.undo_steps()
	var painted := _build.paint_cells(cells)
	var g := _station.grid
	var all := true
	for m in range(8):
		var f := _flip(cells[0], m)
		all = all and g.paint[g.index(f.x, f.y, f.z)] == 3
	_check("paint 3 planes: the cell and its 7 images get the colour", painted == 8 and all, "%d" % painted)
	_check("paint 3 planes: one undo step", _build.undo_steps() == p0 + 1)
	_check("paint 3 planes: undo restores the old colour on all 8", _build.step_history(false) and g.paint[g.index(24, 32, 24)] == 0 and g.paint[g.index(16, 8, 16)] == 0)


# --- modules ----------------------------------------------------------------------------------------------------

func _module_valid(anchor: Vector3i, id: int) -> bool:
	var g := _station.grid
	if g.get_at(anchor.x, anchor.y, anchor.z) != id:
		return false
	var cells := Modules.module_cells(g, anchor)
	if cells.size() != Modules.footprint_ids(id).size():
		return false
	var rot := g.rot[g.index(anchor.x, anchor.y, anchor.z)]
	var fp := Modules.footprint(id, rot)
	var fids := Modules.footprint_ids(id)
	for k in fp.size():
		var c := anchor + fp[k]
		if g.get_at(c.x, c.y, c.z) != fids[k] or Modules.find_anchor(g, c) != anchor:
			return false
	return true


func _module_place() -> void:
	_fresh()
	await physics_frame
	for a in 3:
		_build.toggle_mirror_axis(a)
	var h0 := _hash()
	var anchor := Vector3i(25, 32, 24)
	var rot := Modules.yaw_turn(0, 1)
	var n := _build.place_module(anchor, Blocks.TURRET, rot)
	var per := Modules.footprint_ids(Blocks.TURRET).size()
	_check("module 3 planes: 8 turrets placed in one call", n == 8 * per, "%d (one turret %d cells)" % [n, per])
	var valid := true
	var orient := true
	var g := _station.grid
	for m in range(8):
		var a := _flip(anchor, m)
		valid = valid and _module_valid(a, Blocks.TURRET)
		orient = orient and g.rot[g.index(a.x, a.y, a.z)] == Modules.mirrored(rot, m)
	_check("module 3 planes: every copy is a whole, valid module", valid)
	_check("module 3 planes: every copy has the mirrored orientation", orient)
	_check("module 3 planes: ONE undo step, one undo removes all copies", _build.undo_steps() == 1 and _build.step_history(false) and _hash() == h0)
	_check("module 3 planes: redo restores them", _build.step_history(true) and _module_valid(_flip(anchor, 7), Blocks.TURRET))
	# remove through the tool: one turret takes its images
	_build.step_history(false)
	_build.place_module(anchor, Blocks.TURRET, rot)
	var steps := _build.undo_steps()
	var gone := _build.remove_module_at(anchor)
	_check("module 3 planes: removing one takes the copies, one step", gone == 8 * per and _build.undo_steps() == steps + 1 and _hash() == h0, "%d" % gone)


func _module_paste() -> void:
	_fresh()
	await physics_frame
	# A source plate with a turret, built on the +x +z top quadrant (no symmetry yet), copied, then pasted with 2 planes.
	_build.fill_box(Vector3i(24, 32, 24), Vector3i(27, 32, 27), Blocks.S_HULL)
	var turret_at := Vector3i(25, 33, 25)
	var rot := Modules.yaw_turn(0, 1)
	_check("paste setup: a turret on the plate", _build.place_module(turret_at, Blocks.TURRET, rot) > 1)
	var clip := _build.copy_box(Vector3i(24, 32, 24), Vector3i(27, 35, 27))
	_check("paste setup: a clip with the module", clip != null and clip.ids.count(Blocks.TURRET) == 1)
	if clip == null:
		return
	# Remove the source so the paste goes to the same place as the original: paste it on the -x side first, mirrored by x and z.
	_build.step_history(false)
	_build.step_history(false)
	_build.toggle_mirror_axis(0)
	_build.toggle_mirror_axis(2)
	var h0 := _hash()
	var s0 := _storage()
	var origin := Vector3i(24, 32, 24)
	var n := _build.paste_at(origin, clip)
	var per := Modules.footprint_ids(Blocks.TURRET).size()
	var plate := 16
	_check("paste 2 planes: 4 copies (plates and turrets) in one call", n == 4 * (plate + per), "%d" % n)
	var valid := true
	var g := _station.grid
	var orient := true
	for m: int in [0, 1, 4, 5]:
		var a := _flip(turret_at, m)
		valid = valid and _module_valid(a, Blocks.TURRET)
		orient = orient and g.rot[g.index(a.x, a.y, a.z)] == Modules.mirrored(rot, m)
	_check("paste 2 planes: every pasted module is whole and valid", valid)
	_check("paste 2 planes: every pasted module has the mirrored orientation", orient)
	_check("paste 2 planes: ONE undo step, one undo removes every copy, storage back", _build.undo_steps() == 1 and _build.step_history(false) and _hash() == h0 and _storage_same(_storage(), s0))
	# a clip that straddles a plane meets its own image: no module is placed half, no cell twice
	_build.toggle_mirror_axis(2)  # z off, only x
	var wide := clip  # the same source, its source plate is gone (undone), the clip is a copy
	_check("paste straddle: setup", wide != null)
	if wide == null:
		return
	var steps := _build.undo_steps()
	var m_origin := Vector3i(18, 32, 24)  # x 18..21 reaches over the plane (x = 20.5): its image is x 19..22
	var placed := _build.paste_at(m_origin, wide)
	var turrets := 0
	var half := false
	for z in range(0, N):
		for y in range(28, 38):
			for x in range(10, 32):
				var id := g.get_at(x, y, z)
				if id == Blocks.TURRET:
					turrets += 1
					half = half or not _module_valid(Vector3i(x, y, z), Blocks.TURRET)
	_check("paste straddle: placed something, no module is cut", placed > 0 and not half and turrets <= 2, "%d placed, %d turrets, half %s" % [placed, turrets, half])
	_check("paste straddle: one undo step", _build.undo_steps() == steps + 1)


# --- refusals ----------------------------------------------------------------------------------------------------

func _refusals() -> void:
	_fresh()
	await physics_frame
	for a in 3:
		_build.toggle_mirror_axis(a)
	# Not enough steel for all eight: nothing is placed and nothing is paid.
	_stock(0.0)
	_station.storage[Economy.STEEL] = _steel_cost() * 5.0
	var h0 := _hash()
	var s0 := _storage()
	var placed := _build.place_at(Vector3i(24, 32, 25))
	_check("refused: 8 blocks with money for 5 place nothing and cost nothing", placed == 0 and _hash() == h0 and _storage_same(_storage(), s0) and _build.undo_steps() == 0, "%d" % placed)
	_check("refused: the message names the copies", _build.message.contains("mirroring"), _build.message)
	# A mirror image that is out of the way does not stop the rest.
	_stock(100000.0)
	_station.grid.set_at(16, 32, 25, Blocks.S_HULL)  # the x image of (24,32,25) is taken
	var p2 := _build.place_at(Vector3i(24, 32, 25))
	_check("partial: a taken image is skipped, the others are placed", p2 == 7, "%d" % p2)


# --- through the host (Main, build.* commands, journal) --------------------------------------------------------

## The same edits on the home station through `Commands`: the host validates a mirrored batch like any other (it knows
## nothing about symmetry), it is one step in the log, and `build.undo` takes every copy out again.
func _host_path() -> void:
	var scratch := OS.get_user_data_dir().path_join("build_symmetry_saves")
	DirAccess.make_dir_recursive_absolute(scratch)
	var m := await MpBoot.boot(self, 1, "home", scratch)
	var b := m.build
	var st := m.station
	b.target = st
	m.player.global_position = st.com_world() + Vector3(0, 0, Tuning.g().dock_range * 0.4)
	m.player.linear_velocity = Vector3.ZERO
	for it in Economy.ITEMS:
		st.storage[it] = 100000.0
	await physics_frame
	b.select(Economy.STATION_PALETTE.find(Blocks.S_HULL))
	b.toggle_mirror_axis(0)
	b.toggle_mirror_axis(2)
	# a free cell above hull whose images are free too
	var g := st.grid
	var spot := Vector3i(-1, -1, -1)
	for y in range(1, g.sy - 1):
		for z in g.sz:
			for x in g.sx:
				if spot.x >= 0:
					break
				var c := Vector3i(x, y, z)
				if g.get_at(x, y, z) != 0 or g.get_at(x, y - 1, z) == 0 or b.check_cell(c, Blocks.S_HULL) != "":
					continue
				var imgs := b._sym_images(c)
				if imgs.size() == 3 and imgs.all(func(i: Vector3i) -> bool: return b.check_cell(i, Blocks.S_HULL) == ""):
					spot = c
	_check("host: a free spot with three free images on the home station", spot.x >= 0)
	if spot.x >= 0:
		var h0 := _hash_of(st)
		var s0 := {}
		for it: String in Economy.ITEMS:
			s0[it] = st.amount(it)
		var n := b.place_at(spot)
		_check("host: a mirrored place through build.place puts the cell and its three images in", n == 4, "%d %s" % [n, b.message])
		_check("host: one step in the log", b.undo_log.undo_count("station", st) == 1, str(b.undo_log.undo_count("station", st)))
		var r := Commands.of(m).submit("local", "build.undo", {"target": "station"}, "ui")
		await physics_frame
		var s_ok := true
		for it: String in Economy.ITEMS:
			s_ok = s_ok and absf(st.amount(it) - (s0[it] as float)) < 1e-6
		_check("host: build.undo takes every copy out, grid and storage as before", r.ok and _hash_of(st) == h0 and s_ok, "%s %s" % [r.code, r.reason])
	await MpBoot.free_main(m)


func _hash_of(body: VoxelBody) -> int:
	var g := body.grid
	var off := BuildUndo.offset_of(body)
	var h := 0
	for z in g.sz:
		for y in g.sy:
			for x in g.sx:
				var i := g.index(x, y, z)
				if g.cells[i] != 0:
					h += hash([x + off.x, y + off.y, z + off.z, g.cells[i], g.rot[i], g.paint[i]])
	return h
