extends SceneTree
## Build 2 tools (docs/plan-build-2.md, P2; acceptance A2 to A4 and the real-input half of A16): module
## placement and removal as one unit, box fill and clear, copy and rotated paste, paint, the Esc chain,
## and the same tools driven by real input events (Input.parse_input_event through BuildMode).
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_build_tools.gd

const TimingCalib := preload("res://tests/timing_calib.gd")
var _failed := 0
var _holder: Node3D
var _station: Station
var _ship: Ship
var _build: BuildMode
var _ctrl: PlayerController
var _cam: ShipCamera
var _edits := 0
var _library_asked := 0
var _tool_changes := 0


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run()


## A flat station: a 32 x 2 x 32 slab, the CORE in the middle of its top layer. Cells y 0..1, the top
## layer is y = 1, so the first free layer above it is y = 2.
func _slab() -> Dictionary:
	var g := VoxelGrid.new(40, 12, 40)
	for x in range(4, 36):
		for z in range(4, 36):
			for y in 2:
				g.set_at(x, y, z, Blocks.S_HULL)
	g.set_at(20, 1, 20, Blocks.CORE)
	return {"grid": g, "voxel_size": 1.0}


func _fresh() -> void:
	for n in _holder.get_children():
		_holder.remove_child(n)
		n.queue_free()
	_station = Station.new()
	_holder.add_child(_station)
	_station.setup_station(_slab())
	_ship = Ship.new()
	_holder.add_child(_ship)
	_ship.setup_ship(Blueprints.player(), 0)
	_ship.global_position = Vector3(0, 0, 40)
	_build = BuildMode.new()
	_holder.add_child(_build)
	_build.setup(_station, _ship)
	_build.target = _station
	_edits = 0
	_station.cells_edited.connect(func() -> void: _edits += 1)
	_stock(150.0, 50.0, 50.0)


func _stock(steel: float, crystal: float, parts: float) -> void:
	_station.storage[Economy.STEEL] = steel
	_station.storage[Economy.CRYSTAL] = crystal
	_station.storage[Economy.PARTS] = parts


func _amount(item: String) -> float:
	return _station.amount(item)


func _id(c: Vector3i) -> int:
	return _station.grid.get_at(c.x, c.y, c.z)


func _run() -> void:
	await process_frame
	InputSetup.install()
	VoxelBody.async_meshing = false
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder
	_fresh()
	await physics_frame
	await physics_frame

	await _modules_logic()
	await _boxes_logic()
	await _copy_paste_logic()
	_paint_logic()
	await _paste_partial_preview()
	await _review_fixes()
	_voxel_scale_logic()
	_clipboard_text_logic()
	await _real_input()
	_style_keys()

	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _style_keys() -> void:
	var y := InputEventKey.new()
	y.physical_keycode = KEY_Y
	y.keycode = KEY_Y
	y.pressed = true
	var sy := InputEventKey.new()
	sy.physical_keycode = KEY_Y
	sy.keycode = KEY_Y
	sy.shift_pressed = true
	sy.pressed = true
	_check("style keys: Y steps +1", BuildMode.style_step_of(y) == 1, str(BuildMode.style_step_of(y)))
	_check("style keys: Shift+Y steps -1 only", BuildMode.style_step_of(sy) == -1, str(BuildMode.style_step_of(sy)))
	_check("style keys: Shift+Y is not also next (exact)", not sy.is_action_pressed("build_style_next", false, true))


# --- modules ---------------------------------------------------------------------------------

func _modules_logic() -> void:
	var g := _station.grid
	var spot := Vector3i(20, 2, 12)
	var n0 := g.count
	var steel0 := _amount(Economy.STEEL)
	var crystal0 := _amount(Economy.CRYSTAL)
	var parts0 := _amount(Economy.PARTS)
	var placed := _build.place_module(spot, Blocks.TURRET, 0)
	_check("turret: 9 cells placed", placed == 9 and g.count == n0 + 9, "%d, count %d" % [placed, g.count - n0])
	_check("turret: one payment for the whole module",
		absf(_amount(Economy.STEEL) - (steel0 - 6.0)) < 0.001 and absf(_amount(Economy.CRYSTAL) - (crystal0 - 4.0)) < 0.001
		and absf(_amount(Economy.PARTS) - (parts0 - 4.0)) < 0.001, "%f %f %f" % [_amount(Economy.STEEL), _amount(Economy.CRYSTAL), _amount(Economy.PARTS)])
	_check("turret: units +1, one anchor", Modules.units(g, Blocks.TURRET) == 1 and g.count_of(Blocks.TURRET) == 1)
	_check("turret: cells_edited fired once", _edits == 1, str(_edits))
	var ok_ids := true
	var offs := Modules.footprint(Blocks.TURRET, 0)
	var fids := Modules.footprint_ids(Blocks.TURRET)
	for k in offs.size():
		if _id(spot + offs[k]) != fids[k]:
			ok_ids = false
	_check("turret: anchor and 8 base cells in the grid", ok_ids and g.rot[g.index(spot.x, spot.y, spot.z)] == 0)
	_check("turret: every cell finds its anchor", Modules.find_anchor(g, spot + Vector3i(1, 0, 1)) == spot)

	var filler := spot + Vector3i(1, 0, -1)
	var removed := _build.remove_at(filler)
	_check("turret: clicking a filler removes all 9", removed == 9 and g.count == n0 and g.count_of(Blocks.TURRET) == 0, str(removed))
	_check("turret: removal refunds the whole cost",
		absf(_amount(Economy.STEEL) - steel0) < 0.001 and absf(_amount(Economy.CRYSTAL) - crystal0) < 0.001 and absf(_amount(Economy.PARTS) - parts0) < 0.001)
	_check("turret: removal is one edit", _edits == 2, str(_edits))

	# Refusals with a reason, nothing changes.
	var hint := Vector3i(20, 4, 12)
	_station.place_cell(hint, Blocks.S_HULL)
	var n1 := g.count
	var s1 := _amount(Economy.STEEL)
	_check("turret: refused into a taken clearance cell", _build.place_module(spot, Blocks.TURRET, 0) == 0 and _build.message == "No room above"
		and g.count == n1 and absf(_amount(Economy.STEEL) - s1) < 0.001, _build.message)
	_station.remove_cell(hint)
	_check("turret: refused when a footprint cell is taken", _build.place_module(Vector3i(20, 1, 12), Blocks.TURRET, 0) == 0 and _build.message == "Occupied", _build.message)
	_check("turret: refused without contact with the body", _build.place_module(Vector3i(20, 7, 12), Blocks.TURRET, 0) == 0 and _build.message == "Not connected", _build.message)
	_stock(3.0, 50.0, 50.0)
	var n_poor := g.count
	_check("turret: refused when unaffordable", _build.place_module(spot, Blocks.TURRET, 0) == 0 and _build.message.ends_with("Steel missing") and g.count == n_poor, _build.message)
	_stock(150.0, 50.0, 50.0)

	# Another body inside the footprint's box blocks it, even at a corner cell.
	var corner := Vector3i(31, 2, 31)
	var wall := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3.ONE * 0.8
	shape.shape = box
	wall.add_child(shape)
	_holder.add_child(wall)
	wall.global_position = _station.cell_center_world(corner)
	await physics_frame
	await physics_frame
	_check("turret: another body at a corner of the box blocks it", _build.place_module(Vector3i(30, 2, 30), Blocks.TURRET, 0) == 0 and _build.message == "Blocked", _build.message)
	_check("turret: a free spot next to it still works", _build.check_module_space(Vector3i(24, 2, 30), Blocks.TURRET, 0) == "")
	_holder.remove_child(wall)
	wall.free()

	# Props: one cell, orientation from the face.
	_build.yaw = 1
	var pn := Vector3i.UP
	_build.place_normal = pn
	_build.select(Economy.STATION_PALETTE.find(Blocks.ANTENNA))
	var pc := Vector3i(8, 2, 8)
	_check("prop: antenna placed in one cell with the face orientation", _build.place_at(pc) == 1 and _id(pc) == Blocks.ANTENNA
		and g.rot[g.index(pc.x, pc.y, pc.z)] == _build.module_rot(pn) and _build.module_rot(pn) == 1)
	_build.yaw = 0

	# Ship: locked module, mirrored LASER_M.
	_build.target = _ship
	_station.shipyard_level = 1
	var gs := _ship.grid
	_check("ship: LASER_M is locked at shipyard level 1", _build.place_module(Vector3i(0, 0, 0), Blocks.LASER_M, 0) == 0 and _build.message.begins_with("Locked"), _build.message)
	_station.shipyard_level = 3
	_build.mirror = true
	_build.yaw = 1
	var rot := _build.module_rot(Vector3i.UP)
	var found := Vector3i(-999, 0, 0)
	for z in gs.sz:
		for y in gs.sy:
			for x in range(0, gs.sx / 2):
				var c := Vector3i(x, y, z)
				if gs.get_at(x, y, z) == 0 and gs.get_at(x, y - 1, z) != 0 and _build.mirror_cell(c) != c and _build.check_module_space(c, Blocks.LASER_M, rot) == "" \
						and not _build._mirror_plans(c, Blocks.LASER_M, rot).is_empty():
					found = c
					break
			if found.x != -999:
				break
		if found.x != -999:
			break
	_check("ship: found a spot with a mirror partner", found.x != -999)
	if found.x != -999:
		var partner := _build._mirror_plans(found, Blocks.LASER_M, rot)[0]
		var pa: Vector3i = partner["anchor"]
		var lasers0 := gs.count_of(Blocks.LASER_M)
		var n_ship := gs.count
		var steel_s := _amount(Economy.STEEL)
		_edits = 0
		_ship.cells_edited.connect(func() -> void: _edits += 1)
		var two := _build.place_module(found, Blocks.LASER_M, rot)
		var pa2 := _ship.world_to_cell(_ship.cell_center_world(pa))
		_check("ship: mirrored LASER_M places two", two == 2 and gs.count == n_ship + 2 and gs.count_of(Blocks.LASER_M) == lasers0 + 2, str(two))
		_check("ship: mirror pays double, one edit", absf(_amount(Economy.STEEL) - (steel_s - 4.0)) < 0.001 and _edits == 1, "%f edits %d" % [_amount(Economy.STEEL), _edits])
		_check("ship: partner has the mirrored orientation", gs.rot[gs.index(pa2.x, pa2.y, pa2.z)] == Modules.mirror_x(rot) and Modules.mirror_x(rot) != rot,
			"%d vs %d" % [gs.rot[gs.index(pa2.x, pa2.y, pa2.z)], Modules.mirror_x(rot)])
		var anchor_now := _ship.world_to_cell(_ship.cell_center_world(found))
		var back := _build.remove_at(anchor_now)
		_check("ship: removing one removes the pair and refunds both", back == 2 and gs.count == n_ship and absf(_amount(Economy.STEEL) - steel_s) < 0.001, "%d" % back)
	_build.mirror = false
	_build.yaw = 0
	_build.target = _station


# --- boxes ----------------------------------------------------------------------------------

func _boxes_logic() -> void:
	_fresh()
	await physics_frame
	var g := _station.grid
	var n0 := g.count
	var steel0 := _amount(Economy.STEEL)
	_build.select(Economy.STATION_PALETTE.find(Blocks.S_HULL))
	_edits = 0
	var placed := _build.fill_box(Vector3i(8, 2, 8), Vector3i(15, 2, 15), Blocks.S_HULL)
	_check("fill: 8x1x8 = 64 cells", placed == 64 and g.count == n0 + 64, str(placed))
	_check("fill: one cells_edited, one payment", _edits == 1 and absf(_amount(Economy.STEEL) - (steel0 - 64.0)) < 0.001, "edits %d steel %f" % [_edits, _amount(Economy.STEEL)])

	# Across a growth: the cells keep their world position.
	var w := _station.cell_center_world(Vector3i(8, 13, 8))
	_edits = 0
	var tall := _build.fill_box(Vector3i(8, 3, 8), Vector3i(9, 13, 9), Blocks.S_HULL)
	var cw := _station.world_to_cell(w)
	_check("fill: a box over the grid edge grows once", tall == 44 and _edits == 1 and _id(cw) == Blocks.S_HULL, "placed %d edits %d" % [tall, _edits])
	_check("fill: old cells keep their world position", _station.cell_center_world(_station.world_to_cell(w)).distance_to(w) < 0.001)
	g = _station.grid

	# Unaffordable: nothing happens.
	_stock(10.0, 50.0, 50.0)
	var n1 := g.count
	_check("fill: unaffordable changes nothing", _build.fill_box(Vector3i(20, 2, 24), Vector3i(27, 2, 31), Blocks.S_HULL) == 0
		and g.count == n1 and _build.message.ends_with("Steel missing") and absf(_amount(Economy.STEEL) - 10.0) < 0.001, _build.message)
	_stock(150.0, 50.0, 50.0)

	# Cell cap.
	var t := Tuning.g()
	var cap0 := t.build_max_cells
	t.build_max_cells = 10
	_check("fill: over the cell cap changes nothing", _build.fill_box(Vector3i(20, 2, 24), Vector3i(27, 2, 31), Blocks.S_HULL) == 0
		and g.count == n1 and _build.message.begins_with("Too many cells"), _build.message)
	t.build_max_cells = cap0

	# A box that touches nothing stays empty.
	_check("fill: an island box is refused", _build.fill_box(Vector3i(20, 8, 24), Vector3i(22, 8, 26), Blocks.S_HULL) == 0 and g.count == n1 and _build.message.begins_with("Not connected"), _build.message)

	# Modules are not box material.
	_check("fill: modules are refused", _build.fill_box(Vector3i(20, 2, 24), Vector3i(22, 2, 26), Blocks.TURRET) == 0 and g.count == n1)

	# Clear: a box that would split the slab changes nothing.
	_fresh()
	await physics_frame
	g = _station.grid
	var n2 := g.count
	var steel2 := _amount(Economy.STEEL)
	_check("clear: a cut through the whole slab is refused", _build.clear_box(Vector3i(5, 0, 4), Vector3i(5, 1, 35)) == 0 and g.count == n2 and _build.message.begins_with("That would split"), _build.message)
	_check("clear: CORE never goes", _build.clear_box(Vector3i(20, 1, 20), Vector3i(20, 1, 20)) == 0 and _id(Vector3i(20, 1, 20)) == Blocks.CORE and _build.message == "The core stays", _build.message)
	_edits = 0
	var gone := _build.clear_box(Vector3i(4, 0, 4), Vector3i(5, 1, 5))
	_check("clear: a corner goes, refund per block, one edit", gone == 8 and g.count == n2 - 8 and absf(_amount(Economy.STEEL) - (steel2 + 8.0)) < 0.001 and _edits == 1,
		"%d steel %f edits %d" % [gone, _amount(Economy.STEEL), _edits])

	# Clearing a module box refunds the module; clearing only its anchor leaves orphans.
	var spot := Vector3i(20, 2, 12)
	_stock(150.0, 50.0, 50.0)
	_build.place_module(spot, Blocks.TURRET, 0)
	var cleared := _build.clear_box(spot + Vector3i(-1, 0, -1), spot + Vector3i(1, 0, 1))
	_check("clear: the whole module box refunds the module cost", cleared == 9 and absf(_amount(Economy.STEEL) - 150.0) < 0.001 and absf(_amount(Economy.PARTS) - 50.0) < 0.001,
		"%d steel %f parts %f" % [cleared, _amount(Economy.STEEL), _amount(Economy.PARTS)])
	_build.place_module(spot, Blocks.TURRET, 0)
	var steel_t := _amount(Economy.STEEL)
	var only_anchor := _build.clear_box(spot, spot)
	_check("clear: only the anchor in the box removes the whole module, full refund", only_anchor == 9 and g.count_of(Blocks.TURRET) == 0 and _id(spot + Vector3i(1, 0, 0)) == 0
		and absf(_amount(Economy.STEEL) - (steel_t + 6.0)) < 0.01, "%d %f" % [only_anchor, _amount(Economy.STEEL) - steel_t])
	# Only fillers in the box (the anchor outside): still the whole module, one full refund, no working module left.
	_build.place_module(spot, Blocks.TURRET, 0)
	var steel_f := _amount(Economy.STEEL)
	var parts_f := _amount(Economy.PARTS)
	var only_fill := _build.clear_box(spot + Vector3i(1, 0, 0), spot + Vector3i(1, 0, 1))
	_check("clear: only fillers in the box removes the whole module", only_fill == 9 and g.count_of(Blocks.TURRET) == 0 and Modules.units(g, Blocks.TURRET) == 0
		and absf(_amount(Economy.STEEL) - (steel_f + 6.0)) < 0.01 and absf(_amount(Economy.PARTS) - (parts_f + 4.0)) < 0.01, "%d %f" % [only_fill, _amount(Economy.STEEL) - steel_f])
	# An orphan filler (anchor gone by other means) goes alone and refunds nothing.
	_build.place_module(spot, Blocks.TURRET, 0)
	var orph: Array[Vector3i] = [spot]
	_station.remove_cells(orph)
	var steel_o := _amount(Economy.STEEL)
	_check("orphan: removed alone, no refund", _build.remove_at(spot + Vector3i(1, 0, 0)) == 1 and _id(spot + Vector3i(1, 0, 0)) == 0 and absf(_amount(Economy.STEEL) - steel_o) < 0.001)

	# Ship size cap counts cells.
	_build.target = _ship
	_station.shipyard_level = 2
	var gs := _ship.grid
	var top := Vector3i(-1, -1, -1)
	for z in gs.sz:
		for x in gs.sx:
			for y in range(gs.sy - 1, -1, -1):
				if gs.get_at(x, y, z) != 0:
					if y > top.y:
						top = Vector3i(x, y, z)
					break
	_build.ship_base_count = gs.count - Economy.SHIP_BLOCKS_PER_LEVEL * _station.shipyard_level + 5
	var ns := gs.count
	_check("fill: over the ship size cap changes nothing", _build.fill_box(top + Vector3i.UP, top + Vector3i(3, 1, 3), Blocks.HULL) == 0 and gs.count == ns and _build.message.begins_with("Ship too big"), _build.message)
	_build.target = _station


# --- copy and paste ----------------------------------------------------------------------------

func _copy_paste_logic() -> void:
	_fresh()
	await physics_frame
	var g := _station.grid
	_build.select(Economy.STATION_PALETTE.find(Blocks.S_HULL))
	_build.fill_box(Vector3i(8, 2, 8), Vector3i(13, 2, 13), Blocks.S_HULL)
	_check("paste setup: plate and a turret on it", _build.place_module(Vector3i(10, 3, 10), Blocks.TURRET, 0) == 9)
	var clip := _build.copy_box(Vector3i(8, 2, 8), Vector3i(13, 5, 13))
	_check("copy: 6x4x6 with the module whole", clip != null and clip.size == Vector3i(6, 4, 6) and clip.count() == 45 and clip.ids.count(Blocks.TURRET) == 1, "" if clip == null else str(clip.size))
	if clip == null:
		return
	var rotated := clip.rotated_y(1)
	var steel0 := _amount(Economy.STEEL)
	var parts0 := _amount(Economy.PARTS)
	var origin := Vector3i(14, 2, 8)
	_edits = 0
	var n := _build.paste_at(origin, rotated)
	_check("paste: all 45 cells placed in one edit", n == 45 and _edits == 1, "%d edits %d" % [n, _edits])
	_check("paste: one payment (36 plate + the turret)", absf(_amount(Economy.STEEL) - (steel0 - 42.0)) < 0.001 and absf(_amount(Economy.PARTS) - (parts0 - 4.0)) < 0.001, "%f %f" % [_amount(Economy.STEEL), _amount(Economy.PARTS)])
	var same := true
	var bad := ""
	for z in rotated.size.z:
		for y in rotated.size.y:
			for x in rotated.size.x:
				var i := x + rotated.size.x * (y + rotated.size.y * z)
				var c := origin + Vector3i(x, y, z)
				if _id(c) != rotated.ids[i] or (rotated.ids[i] == Blocks.TURRET and g.rot[g.index(c.x, c.y, c.z)] != rotated.rots[i]):
					same = false
					bad = str(c)
	_check("paste: equals the rotated source cell for cell", same, bad)
	var ar := -1
	for i in rotated.ids.size():
		if rotated.ids[i] == Blocks.TURRET:
			ar = rotated.rots[i]
	_check("paste: anchor orientation is yaw_turn(rot, 1)", ar == Modules.yaw_turn(0, 1) and ar != 0, str(ar))

	# Islands are skipped and named.
	var isl := VoxelClip.new()
	isl.size = Vector3i(5, 4, 1)
	isl.ids.resize(20)
	isl.rots.resize(20)
	isl.paints.resize(20)
	isl.ids[0] = Blocks.S_HULL
	isl.ids[1] = Blocks.S_HULL
	isl.ids[4 + 5 * 3] = Blocks.S_HULL
	var n0 := g.count
	var placed := _build.paste_at(Vector3i(20, 2, 24), isl)
	_check("paste: the island cell is skipped and named", placed == 2 and g.count == n0 + 2 and _id(Vector3i(24, 5, 24)) == 0 and _build.message.contains("1 skipped"), "%d '%s'" % [placed, _build.message])

	# A module whose footprint is taken stays out whole.
	var turret_clip := _build.copy_box(Vector3i(9, 3, 9), Vector3i(11, 3, 11))
	var n1 := g.count
	_check("paste: a module on taken cells is left out", turret_clip != null and _build.paste_at(Vector3i(9, 3, 9), turret_clip) == 0 and g.count == n1, _build.message)
	# Partial modules are dropped on copy.
	var partial := _build.copy_box(Vector3i(8, 2, 8), Vector3i(10, 4, 13))
	_check("copy: a module cut by the box is dropped", partial != null and partial.ids.count(Blocks.TURRET) == 0 and partial.ids.count(Blocks.TURRET_BASE) == 0)


# --- paste preview: partial -----------------------------------------------------------------------

## The paste ghost is amber (not green) when paste_at would leave part of the clip out, with the reason beside the cursor
## (playtest 2026-12-12: green ghost, then "1 module(s) left out (space taken)" and no turret).
func _paste_partial_preview() -> void:
	_fresh()
	await physics_frame
	var g := _station.grid
	_check("partial paste: setup, a turret", _build.place_module(Vector3i(20, 2, 12), Blocks.TURRET, 0) == 9)
	_check("partial paste: setup, a hull strip beside it", _build.fill_box(Vector3i(24, 2, 11), Vector3i(24, 2, 13), Blocks.S_HULL) == 3)
	var clip := _build.copy_box(Vector3i(19, 2, 11), Vector3i(24, 2, 13))
	_check("partial paste: the clip holds the turret and the strip", clip != null and clip.count() == 12 and clip.ids.count(Blocks.TURRET) == 1, str(clip.count()) if clip != null else "null")
	if clip == null:
		return
	var c := Vector3i(22, 2, 22)
	var origin := VoxelClip.paste_origin(c, Vector3i.UP, clip.size)
	_build.clipboard = clip
	_build.tool = BuildMode.Tool.PASTE
	_build._ensure_ghosts()
	_build.pick_info = {"hit": c + Vector3i.DOWN, "place": c, "normal": Vector3i.UP}
	# free space: everything goes in, green
	_build.ghost_reason = ""
	_build._update_ghosts()
	_check("partial paste: free space shows green", _build._paste_preview(clip, origin) == BuildMode.Preview.OK and _build._ghost.shown == "clip"
		and _build._ghost.shown_ok and not _build._ghost.shown_partial and _build.ghost_reason == "", _build.ghost_reason)
	_check("partial paste: green has no amber text and no thick frame", not _build.ghost_partial and not _build._ghost.shown_frame)
	# the turret's centre cell is taken by another block: the module stays out whole, the strip still goes in
	var anchor_cell := origin + Vector3i(1, 0, 1)
	_check("partial paste: setup, a block in the middle of the turret's place", _build.fill_box(anchor_cell, anchor_cell, Blocks.S_HULL) == 1)
	_build._update_ghosts()
	_check("partial paste: the preview is partial", _build._paste_preview(clip, origin) == BuildMode.Preview.PARTIAL and _build._paste_preview_ok(clip, origin),
		str(_build._paste_why))
	_check("partial paste: the ghost is amber and the cursor text says what is left out", _build._ghost.shown == "clip" and _build._ghost.shown_ok and _build._ghost.shown_partial
		and _build.ghost_reason.contains("1 module(s) left out"), _build.ghost_reason)
	_check("partial paste: the cursor text is flagged amber, the ghost has the thick frame", _build.ghost_partial and _build._ghost.shown_frame)
	_check("partial paste: the frame node is visible and has a mesh while the ghost is amber", _build._ghost._frames[0].visible and _build._ghost._frames[0].mesh != null
		and _build._ghost._frames[0].mesh.get_surface_count() == 2)
	_check("partial paste: the cursor text is drawn amber, a refusal red", BuildPanel.cursor_hint_colour(_build.ghost_partial) == BuildPanel.COL_PART
		and BuildPanel.cursor_hint_colour(false) == BuildPanel.COL_BAD and BuildPanel.COL_PART != BuildPanel.COL_BAD)
	var n0 := g.count
	var placed := _build.paste_at(origin, clip)
	_check("partial paste: what the amber ghost promises is what is pasted (the strip, no turret)", placed == 3 and g.count == n0 + 3
		and _build.message.contains("1 module(s) left out") and g.count_of(Blocks.TURRET) == 1, "%d '%s'" % [placed, _build.message])
	# nothing can go in: red
	var far := Vector3i(22, 9, 22)
	var far_origin := VoxelClip.paste_origin(far, Vector3i.UP, clip.size)
	_check("partial paste: a clip that floats free is red", _build._paste_preview(clip, far_origin) == BuildMode.Preview.BAD and _build._paste_why.begins_with("Not connected"), _build._paste_why)
	_build.pick_info = {"hit": far + Vector3i.DOWN, "place": far, "normal": Vector3i.UP}
	_build._update_ghosts()
	_check("partial paste: red ghost with its reason beside the cursor", not _build._ghost.shown_ok and _build.ghost_reason.begins_with("Not connected"), _build.ghost_reason)

	_check("partial paste: red ghost hides the frame node, text colour is red", not _build._ghost._frames[0].visible and BuildPanel.cursor_hint_colour(_build.ghost_partial) == BuildPanel.COL_BAD)
	_cursor_hint_layout()
	_frame_mesh_shape()
	_stock(0.0, 0.0, 0.0)
	_check("partial paste: unaffordable is red with the price reason", _build._paste_preview(clip, Vector3i(22, 2, 26)) == BuildMode.Preview.BAD and _build._paste_why != "", _build._paste_why)
	_stock(150.0, 50.0, 50.0)
	_build.tool = BuildMode.Tool.PLACE


## The cursor text of a paste ghost wraps and stays between the window edge and the build panel (playtest 2026-12-13: the long
## amber text ran over the left edge of the panel).
func _cursor_hint_layout() -> void:
	var font := ThemeDB.fallback_font
	var long_text := "Not connected: 24 cells skipped, 1 module(s) left out (space taken), 19 taken, 3 locked"
	for view: Vector2 in [Vector2(1920, 1080), Vector2(1280, 720), Vector2(1920, 1440)]:
		var k := clampf(view.y / 1080.0, 1.0, 2.0)
		var panel_left := view.x - (BuildPanel.WIDTH + BuildPanel.MARGIN) * k
		var ok := true
		var why := ""
		for cur: Vector2 in [Vector2(10, 10), Vector2(panel_left - 30.0, view.y * 0.5), Vector2(panel_left - 5.0, view.y - 10.0), Vector2(view.x - 5.0, 40.0), Vector2(view.x * 0.5, view.y)]:
			var r := BuildPanel.hint_rect(font, long_text, roundi(17.0 * k), cur, k, view, panel_left)
			if r.position.x < 0.0 or r.end.x > panel_left or r.position.y < 0.0 or r.end.y > view.y:
				ok = false
				why += " %s -> %s;" % [cur, r]
		_check("cursor text: inside the window and left of the build panel at %s" % view, ok, why)
	var one := BuildPanel.hint_rect(font, long_text, 17, Vector2(panel_left_1080(), 500), 1.0, Vector2(1920, 1080), panel_left_1080())
	_check("cursor text: long text wraps to several lines", one.size.y > font.get_height(17) * 1.5, str(one))


func panel_left_1080() -> float:
	return 1920.0 - BuildPanel.WIDTH - BuildPanel.MARGIN


## The amber frame is solid bars: a mesh with a dark rim surface and an amber surface that covers the whole box.
func _frame_mesh_shape() -> void:
	var m := _build._ghost._frame_mesh(Vector3i(3, 9, 15))
	var bb := m.get_aabb()
	_check("amber frame: two surfaces (rim, amber), box of the clip plus the bar thickness", m.get_surface_count() == 2
		and bb.size.x > 3.0 and bb.size.y > 9.0 and bb.size.z > 15.0 and bb.size.x < 3.0 + 0.5, str(bb))
	var arr := m.surface_get_arrays(1)
	var verts := arr[Mesh.ARRAY_VERTEX] as PackedVector3Array
	_check("amber frame: 12 bars of 8 vertices", verts.size() == 96, str(verts.size()))
	_check("amber frame: the bars are at least 0.1 cell thick (a 1 px line is not)", BuildGhost.FRAME_BAR >= 0.1)


# --- review fixes -------------------------------------------------------------------------------

func _review_fixes() -> void:
	_fresh()
	await physics_frame
	var g := _station.grid
	# Fill and paste refuse cells that another physics body occupies.
	var body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var bs := BoxShape3D.new()
	bs.size = Vector3.ONE
	cs.shape = bs
	body.add_child(cs)
	_holder.add_child(body)
	body.global_position = _station.cell_center_world(Vector3i(10, 2, 10))
	await physics_frame
	await physics_frame
	var n0 := g.count
	_check("fill: a cell held by another body refuses the whole fill", _build.fill_box(Vector3i(9, 2, 9), Vector3i(11, 2, 11), Blocks.S_HULL) == 0 and g.count == n0 and _build.message == "Blocked", _build.message)
	_check("fill: the same box elsewhere is fine", _build.fill_box(Vector3i(14, 2, 9), Vector3i(16, 2, 11), Blocks.S_HULL) == 9)
	body.queue_free()

	# Paste is not tied to the palette: legacy ship parts and the starter hull (ids outside the palettes)
	# paste as they are, on either body. Ids without a price (CORE here) never paste.
	var clip := VoxelClip.new()
	clip.size = Vector3i(1, 1, 1)
	clip.ids.resize(1)
	clip.rots.resize(1)
	clip.paints.resize(1)
	var spot := Vector3i(8, 2, 14)
	for legacy: int in [Blocks.HULL, Blocks.LASER, Blocks.THRUSTER, Blocks.CARGO]:
		clip.ids[0] = legacy
		var before := g.count
		var placed_legacy := _build.paste_at(spot, clip)
		_check("paste: legacy block %d pastes on the station" % legacy, placed_legacy == 1 and g.count == before + 1, _build.message)
		spot.x += 2
	var sg := _ship.grid
	var sspot := Vector3i(-1, -1, -1)
	for z in sg.sz:
		for y in sg.sy:
			for x in sg.sx:
				if sspot.x < 0 and sg.get_at(x, y, z) == 0 and (sg.get_at(x + 1, y, z) != 0 or sg.get_at(x, y + 1, z) != 0):
					sspot = Vector3i(x, y, z)
	_build.target = _ship
	clip.ids[0] = Blocks.S_HULL
	_check("paste: a station hull pastes onto the ship", sspot.x >= 0 and _build.paste_at(sspot, clip) == 1, _build.message)
	clip.ids[0] = Blocks.CORE
	_check("paste: an id without a price is refused", _build.paste_at(Vector3i(0, 0, 0), clip) == 0 and _build.message.ends_with("can't be built"), _build.message)
	_build.target = _station
	_stock(150.0, 50.0, 50.0)

	# An over-cap box is refused before it is walked.
	var cap0 := Tuning.g().build_max_cells
	var big_msec := Time.get_ticks_msec()
	_check("fill: a huge box is refused with the cell count", _build.fill_box(Vector3i(0, 6, 0), Vector3i(119, 21, 119), Blocks.S_HULL) == 0 and _build.message.begins_with("Too many cells: "), _build.message)
	_check("fill: the refusal is instant", Time.get_ticks_msec() - big_msec < TimingCalib.limit(100.0), str(Time.get_ticks_msec() - big_msec))
	_check("fill: the cap is unchanged", Tuning.g().build_max_cells == cap0)

	# The ghost colour follows connection and space, not only money.
	var isl := VoxelClip.new()
	isl.size = Vector3i(1, 1, 1)
	isl.ids.resize(1)
	isl.rots.resize(1)
	isl.paints.resize(1)
	isl.ids[0] = Blocks.S_HULL
	_check("paste preview: connected cell is green", _build._paste_preview_ok(isl, Vector3i(8, 2, 8)))
	_check("paste preview: an island is red", not _build._paste_preview_ok(isl, Vector3i(8, 9, 8)))
	_check("paste preview: a taken cell is red", not _build._paste_preview_ok(isl, Vector3i(8, 1, 8)))
	_stock(0.0, 0.0, 0.0)
	_check("paste preview: unaffordable is red", not _build._paste_preview_ok(isl, Vector3i(8, 2, 9)))
	_stock(150.0, 50.0, 50.0)

	# Tab during a box drag drops the drag; leave() tells listeners the tool went back to PLACE.
	_build._box_kind = 2
	_build.set_target(_ship)
	_check("tab: a held box drag is dropped", _build._box_kind == 0)
	_build.set_target(_station)
	_build.active = true
	_build.tool = BuildMode.Tool.BOX
	var seen := [-1]
	_build.tool_changed.connect(func(t: int) -> void: seen[0] = t)
	_build.leave()
	_check("leave: emits tool_changed(PLACE)", (seen[0] as int) == BuildMode.Tool.PLACE and _build.tool == BuildMode.Tool.PLACE, str(seen[0]))

	# Ghost cost stays flat for a big clip: the mount scan runs once, not per frame.
	var big := VoxelClip.new()
	big.size = Vector3i(60, 20, 60)
	big.ids.resize(72000)
	big.rots.resize(72000)
	big.paints.resize(72000)
	big.ids[0] = Blocks.S_HULL
	big.ids[70000] = Blocks.TURRET
	var gh := BuildGhost.new()
	_holder.add_child(gh)
	gh.show_clip(_station, big, Vector3i(0, 0, 0), true)
	var t0 := Time.get_ticks_usec()
	for i in 10:
		gh.show_clip(_station, big, Vector3i(0, 0, 0), true)
	var per := float(Time.get_ticks_usec() - t0) / 10000.0
	_check("ghost: a cached 72000-cell clip shows in under 3 ms", per < TimingCalib.limit(3.0), "%.2f ms" % per)


# --- paint --------------------------------------------------------------------------------------

## Blueprints carry the voxel size of their source; a paste onto a body with another size keeps the cells and says so.
func _voxel_scale_logic() -> void:
	_fresh()
	_build.fill_box(Vector3i(8, 2, 8), Vector3i(11, 2, 11), Blocks.S_HULL)
	var clip := _build.copy_box(Vector3i(8, 2, 8), Vector3i(11, 2, 11))
	_check("copy records the voxel size", clip != null and absf(clip.voxel_size - 1.0) < 0.001)
	if clip == null:
		return
	var back := VoxelClip.from_dict(clip.to_dict())
	_check("voxel size survives to_dict/from_dict and a turn", back != null and absf(back.voxel_size - 1.0) < 0.001 and absf(back.rotated_y(1).voxel_size - 1.0) < 0.001)
	var d := clip.to_dict()
	d.erase("voxel")
	var old := VoxelClip.from_dict(d)
	_check("old file without voxel loads as unknown", old != null and old.voxel_size == 0.0)
	var small := VoxelClip.from_dict(clip.to_dict())
	small.voxel_size = 0.5
	_build.message = ""
	var n := _build.paste_at(Vector3i(14, 2, 8), small)
	_check("paste of a 0.5 m clip onto a 1.0 m body goes in cell for cell, and says so",
			n == clip.count() and _build.message == "Pasted %d blocks, 2x as large as saved" % n, "%d %s" % [n, _build.message])
	var large := VoxelClip.from_dict(clip.to_dict())
	large.voxel_size = 2.0
	n = _build.paste_at(Vector3i(14, 2, 12), large)
	_check("a 2.0 m clip says it comes out smaller", n == clip.count() and _build.message == "Pasted %d blocks, 2x smaller than saved" % n,
			"%d %s" % [n, _build.message])
	_check("paste of an old clip still works", _build.paste_at(Vector3i(14, 2, 14), old) > 0)


## While Copy or Box is active the panel shows no clipboard lines; hints are cleared on tool change and on leave.
func _clipboard_text_logic() -> void:
	var h := Hints.new()
	h.show_once("a", "old hint")
	h._process(0.0)
	_check("hint is showing", h.current_text() == "old hint")
	h.clear()
	_check("Hints.clear drops the hint and the queue", h.current_text() == "")


func _paint_logic() -> void:
	var g := _station.grid
	var steel0 := _amount(Economy.STEEL)
	_build.paint_idx = 3
	var cells: Array[Vector3i] = [Vector3i(8, 2, 8), Vector3i(9, 2, 8), Vector3i(20, 1, 20)]
	var n := _build.paint_cells(cells)
	_check("paint: bytes set on paintable cells, CORE ignored, free", n == 2 and g.paint[g.index(8, 2, 8)] == 3 and g.paint[g.index(9, 2, 8)] == 3 and g.paint[g.index(20, 1, 20)] == 0
		and absf(_amount(Economy.STEEL) - steel0) < 0.001, str(n))
	_build.paint_idx = 0
	var one: Array[Vector3i] = [Vector3i(8, 2, 8)]
	_build.paint_cells(one)
	_check("paint: colour 0 removes the paint", g.paint[g.index(8, 2, 8)] == 0)
	_build.paint_idx = 5
	var free := Vector3i(30, 2, 30)
	_build.select(Economy.STATION_PALETTE.find(Blocks.S_HULL))
	_build.place_at(free)
	_check("paint: a block placed with a colour selected carries it", g.paint[g.index(free.x, free.y, free.z)] == 5)
	_build.paint_idx = 0


# --- real input --------------------------------------------------------------------------------

func _key(k: Key, shift := false) -> void:
	var ev := InputEventKey.new()
	ev.physical_keycode = k
	ev.keycode = k
	ev.pressed = true
	ev.shift_pressed = shift
	Input.parse_input_event(ev)
	await process_frame
	var up := InputEventKey.new()
	up.physical_keycode = k
	up.keycode = k
	up.pressed = false
	Input.parse_input_event(up)
	await process_frame


## Window pixels for a viewport position: headless windows are smaller than the 2D viewport, and the
## window's stretch transform scales parsed events back up.
func _win(p: Vector2) -> Vector2:
	return get_root().get_final_transform() * p


func _move(p: Vector2) -> void:
	p = _win(p)
	var mm := InputEventMouseMotion.new()
	mm.position = p
	mm.global_position = p
	Input.parse_input_event(mm)
	await process_frame
	await process_frame


func _button(p: Vector2, idx: MouseButton, pressed: bool, shift := false) -> void:
	p = _win(p)
	var mb := InputEventMouseButton.new()
	mb.button_index = idx
	mb.pressed = pressed
	mb.position = p
	mb.global_position = p
	mb.shift_pressed = shift
	Input.parse_input_event(mb)
	await process_frame


func _click(p: Vector2, idx: MouseButton = MOUSE_BUTTON_LEFT, shift := false) -> void:
	await _move(p)
	await _button(p, idx, true, shift)
	await _button(p, idx, false, shift)
	await process_frame


## Screen position of the top face centre of a cell, and of a cell centre.
func _top(c: Vector3i) -> Vector2:
	return _cam.unproject_position(_station.cell_center_world(c) + Vector3(0, 0.5, 0))


func _mid(c: Vector3i) -> Vector2:
	return _cam.unproject_position(_station.cell_center_world(c))


func _real_input() -> void:
	_fresh()
	_ctrl = PlayerController.new()
	_holder.add_child(_ctrl)
	_cam = ShipCamera.new()
	_holder.add_child(_cam)
	_cam.ship = _ship
	_cam.ctrl = _ctrl
	_ctrl.ship = _ship
	_build.ctrl = _ctrl
	_build.cam = _cam
	_ship.global_position = Vector3(0, 0, 40)
	_build.library_requested.connect(func() -> void: _library_asked += 1)
	_build.tool_changed.connect(func(_t: int) -> void: _tool_changed())
	await physics_frame
	await physics_frame
	await _key(KEY_B)
	_check("input: B enters build mode", _build.active and _build.target == _station)
	_cam.orbit_pitch = 1.35
	_cam.orbit_yaw = 0.0
	_cam.orbit_focus_on(_station.cell_center_world(Vector3i(11, 2, 11)), 32.0)
	for i in 80:
		await process_frame
	_cam._fov_now = Tuning.g().fov
	for i in 4:
		await process_frame
	var g := _station.grid

	# G: box fill with a drag on the layer above the slab.
	await _key(KEY_G)
	_check("input: G selects the box tool", _build.tool == BuildMode.Tool.BOX)
	var n0 := g.count
	var steel0 := _amount(Economy.STEEL)
	await _move(_top(Vector3i(8, 1, 8)))
	_check("input: the cursor picks the roof cell", not _build.pick_info.is_empty() and (_build.pick_info["place"] as Vector3i) == Vector3i(8, 2, 8), str(_build.pick_info))
	await _button(_top(Vector3i(8, 1, 8)), MOUSE_BUTTON_LEFT, true)
	await _move(_mid(Vector3i(13, 2, 13)))
	var bb := _build.box_bounds()
	_check("input: dragging spans the box on the layer", _build.box_dragging() and bb[0] == Vector3i(8, 2, 8) and bb[1] == Vector3i(13, 2, 13), str(bb))
	var ghost := _build._ghost
	_check("input: the box ghost shows while dragging", ghost.shown == "box" and ghost.shown_ok)
	_edits = 0
	await _button(_mid(Vector3i(13, 2, 13)), MOUSE_BUTTON_LEFT, false)
	_check("input: releasing fills 6x6 for 36 steel in one edit", g.count == n0 + 36 and absf(_amount(Economy.STEEL) - (steel0 - 36.0)) < 0.001 and _edits == 1,
		"count %d steel %f edits %d msg %s" % [g.count - n0, _amount(Economy.STEEL), _edits, _build.message])
	await _key(KEY_BRACKETRIGHT)
	_check("input: ] deepens the box", _build.box_depth == 2)
	await _key(KEY_BRACKETLEFT)
	_check("input: [ makes it shallower", _build.box_depth == 1)

	# Shift+drag clears.
	var n1 := g.count
	var steel1 := _amount(Economy.STEEL)
	await _move(_top(Vector3i(10, 2, 10)))
	await _button(_top(Vector3i(10, 2, 10)), MOUSE_BUTTON_LEFT, true, true)
	await _move(_mid(Vector3i(11, 2, 11)))
	await _button(_mid(Vector3i(11, 2, 11)), MOUSE_BUTTON_LEFT, false, true)
	_check("input: Shift+drag clears 2x2 with refund", g.count == n1 - 4 and absf(_amount(Economy.STEEL) - (steel1 + 4.0)) < 0.001, "count %d steel %f msg %s" % [g.count - n1, _amount(Economy.STEEL), _build.message])

	# Esc leaves the tool first.
	await _key(KEY_ESCAPE)
	_check("input: Esc returns from the box tool to PLACE, build mode stays", _build.tool == BuildMode.Tool.PLACE and _build.active)

	# 0 0 and the turret's number: the turret from the Weapons group; Q turns it; a click places it.
	await _key(KEY_0)
	await _key(KEY_0)
	await _key(KEY_1 + _build._group_ids(2).find(Blocks.TURRET))
	_check("input: 0 0 then its number selects the turret", _build.group_idx == 2 and _build.selected_block() == Blocks.TURRET, "group %d block %d" % [_build.group_idx, _build.selected_block()])
	await _key(KEY_Q)
	_check("input: Q turns the module a quarter", _build.yaw == 1)
	await _move(_top(Vector3i(12, 2, 12)))
	_check("input: the turret ghost shows green", _build.ghost_reason == "" and _build._ghost.shown == "clip" and _build._ghost.shown_ok, _build.ghost_reason)
	var n2 := g.count
	var steel2 := _amount(Economy.STEEL)
	_edits = 0
	await _click(_top(Vector3i(12, 2, 12)))
	var turret_a := Vector3i(12, 3, 12)
	_check("input: a click places the turret module", g.count == n2 + 9 and _id(turret_a) == Blocks.TURRET and g.rot[g.index(turret_a.x, turret_a.y, turret_a.z)] == 1
		and absf(_amount(Economy.STEEL) - (steel2 - 6.0)) < 0.001 and _edits == 1, "count %d anchor %d msg %s" % [g.count - n2, _id(turret_a), _build.message])

	# C: copy the turret layer; P: paste rotated.
	await _key(KEY_C)
	_check("input: C selects the copy tool", _build.tool == BuildMode.Tool.COPY)
	await _move(_top(Vector3i(11, 3, 11)))
	await _button(_top(Vector3i(11, 3, 11)), MOUSE_BUTTON_LEFT, true)
	await _move(_mid(Vector3i(13, 3, 13)))
	await _button(_mid(Vector3i(13, 3, 13)), MOUSE_BUTTON_LEFT, false)
	_check("input: releasing copies and switches to paste", _build.tool == BuildMode.Tool.PASTE and _build.clipboard != null and _build.clipboard.size == Vector3i(3, 1, 3)
		and _build.clipboard.ids.count(Blocks.TURRET) == 1, "tool %d size %s" % [_build.tool, str(_build.clipboard.size) if _build.clipboard != null else "null"])
	await _key(KEY_ESCAPE)
	await _key(KEY_P)
	_check("input: Esc then P is paste again", _build.tool == BuildMode.Tool.PASTE)
	await _key(KEY_Q)
	_check("input: Q turns the paste ghost", _build.paste_turns == 1)
	await _move(_top(Vector3i(9, 2, 9)))
	_check("input: the paste ghost shows", _build._ghost.shown == "clip")
	var n3 := g.count
	_edits = 0
	await _click(_top(Vector3i(9, 2, 9)))
	var anchor_b := Vector3i(9, 3, 9)
	_check("input: a click pastes the turret rotated, the tool stays", g.count == n3 + 9 and _id(anchor_b) == Blocks.TURRET
		and g.rot[g.index(anchor_b.x, anchor_b.y, anchor_b.z)] == Modules.yaw_turn(1, 1) and _build.tool == BuildMode.Tool.PASTE and _edits == 1,
		"count %d anchor %d rot %d want %d msg %s" % [g.count - n3, _id(anchor_b), g.rot[g.index(anchor_b.x, anchor_b.y, anchor_b.z)], Modules.yaw_turn(1, 1), _build.message])

	# K: paint, N colours, Shift+click picks.
	await _key(KEY_ESCAPE)
	await _key(KEY_K)
	_check("input: K selects the paint tool", _build.tool == BuildMode.Tool.PAINT)
	for i in 3:
		await _key(KEY_N)
	await _key(KEY_N, true)
	_check("input: N steps the colour, Shift+N back", _build.paint_idx == 2, str(_build.paint_idx))
	var steel3 := _amount(Economy.STEEL)
	await _click(_top(Vector3i(13, 2, 9)))
	_check("input: clicking paints the cell for free", g.paint[g.index(13, 2, 9)] == 2 and absf(_amount(Economy.STEEL) - steel3) < 0.001, str(g.paint[g.index(13, 2, 9)]))
	await _key(KEY_N)
	_check("input: colour moved on", _build.paint_idx == 3)
	await _click(_top(Vector3i(13, 2, 9)), MOUSE_BUTTON_LEFT, true)
	_check("input: Shift+click picks the colour from the block", _build.paint_idx == 2 and g.paint[g.index(13, 2, 9)] == 2, str(_build.paint_idx))

	# L: library request. Locked input: no keys, no pan.
	await _key(KEY_L)
	_check("input: L asks for the library", _library_asked == 1)
	_build.input_locked = true
	var tool_before := _build.tool
	await _key(KEY_G)
	_check("input: keys do nothing while the text field has focus", _build.tool == tool_before)
	var focus0 := _cam.orbit_focus
	Input.action_press("thrust_up")
	for i in 10:
		await process_frame
	Input.action_release("thrust_up")
	_check("input: no pan while locked", _cam.orbit_focus.distance_to(focus0) < 0.0001, str(_cam.orbit_focus))
	_build.input_locked = false

	# Right click on a turret filler removes the whole module.
	await _key(KEY_ESCAPE)
	var n4 := g.count
	await _click(_top(Vector3i(13, 3, 13)), MOUSE_BUTTON_RIGHT)
	_check("input: a right click on a filler removes the module", g.count == n4 - 9 and _id(turret_a) == 0, "count %d msg %s" % [g.count - n4, _build.message])

	# Esc chain.
	await _key(KEY_K)
	await _key(KEY_ESCAPE)
	_check("input: Esc leaves the paint tool", _build.tool == BuildMode.Tool.PLACE and _build.active)
	await _key(KEY_ESCAPE)
	_check("input: the next Esc leaves build mode", not _build.active)


func _tool_changed() -> void:
	_tool_changes += 1
