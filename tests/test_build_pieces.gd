extends SceneTree
## Large pieces in the build mode (docs/plan-parts.md): the key, placing and removing, painting, undo, the host's check,
## driven by real input events (Input.parse_input_event through BuildMode).
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_build_pieces.gd

var _failed := 0
var _holder: Node3D
var _station: Station
var _ship: Ship
var _build: BuildMode
var _cam: ShipCamera


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run()


## A 32 x 2 x 32 slab, the CORE in its top layer: the first free layer above is y = 2.
func _slab() -> Dictionary:
	var g := VoxelGrid.new(40, 12, 40)
	for x in range(4, 36):
		for z in range(4, 36):
			for y in 2:
				g.set_at(x, y, z, Blocks.S_HULL)
	g.set_at(20, 1, 20, Blocks.CORE)
	return {"grid": g, "voxel_size": 1.0}


## A new station, ship and build mode, entered with B, looking down on cell (11, 2, 11), station hull picked.
func _fresh(piece := 1) -> void:
	var old := _holder.get_children()
	old.reverse()  # the build mode leaves before its camera goes
	for n in old:
		_holder.remove_child(n)
		n.queue_free()
	_station = Station.new()
	_holder.add_child(_station)
	_station.setup_station(_slab())
	_ship = Ship.new()
	_holder.add_child(_ship)
	_ship.setup_ship(Blueprints.player(), 0)
	_ship.global_position = Vector3(0, 0, 40)
	var ctrl := PlayerController.new()
	_holder.add_child(ctrl)
	_cam = ShipCamera.new()
	_holder.add_child(_cam)
	_cam.ship = _ship
	_cam.ctrl = ctrl
	ctrl.ship = _ship
	_build = BuildMode.new()
	_holder.add_child(_build)
	_build.setup(_station, _ship)
	_build.ctrl = ctrl
	_build.cam = _cam
	_station.storage[Economy.STEEL] = 30000.0
	_station.storage[Economy.CRYSTAL] = 5000.0
	_station.storage[Economy.PARTS] = 5000.0
	await physics_frame
	await physics_frame
	await _key(KEY_B)
	await _view()
	_select(Blocks.S_HULL)
	while _build.stepper.piece != piece:
		await _key(KEY_R)


func _view() -> void:
	_cam.orbit_pitch = 1.35
	_cam.orbit_yaw = 0.0
	_cam.orbit_dist = 32.0
	_cam.orbit_focus_on(_station.cell_center_world(Vector3i(11, 2, 11)), 32.0)
	for i in 80:
		await process_frame
	_cam._fov_now = Tuning.g().fov
	for i in 4:
		await process_frame


func _select(id: int) -> void:
	_build.select(_build.palette().find(id))


func _id(c: Vector3i) -> int:
	return _station.grid.get_at(c.x, c.y, c.z)


func _rot(c: Vector3i) -> int:
	return _station.grid.rot[_station.grid.index(c.x, c.y, c.z)]


func _count() -> int:
	return _station.grid.count


func _steel() -> float:
	return _station.amount(Economy.STEEL)


## True when the cube of `n` at `low` is one whole piece of `id`.
func _is_piece(low: Vector3i, n: int, id := Blocks.S_HULL) -> bool:
	var cells := Pieces.cube(low, n)
	var codes := Pieces.codes(n)
	for k in cells.size():
		if _id(cells[k]) != id or _rot(cells[k]) != codes[k]:
			return false
	return true


func _set_blocks(cells: Array[Vector3i]) -> void:
	var ids := PackedByteArray()
	ids.resize(cells.size())
	ids.fill(Blocks.S_HULL)
	var zero := PackedByteArray()
	zero.resize(cells.size())
	_station.place_cells(cells, ids, zero, zero)


## A whole piece stamped in, past the build mode and its mirror.
func _stamp(low: Vector3i, n: int) -> void:
	var cells := Pieces.cube(low, n)
	var ids := PackedByteArray()
	ids.resize(cells.size())
	ids.fill(Blocks.S_HULL)
	var paints := PackedByteArray()
	paints.resize(cells.size())
	_station.place_cells(cells, ids, Pieces.codes(n), paints)


func _standing(low: Vector3i, n: int) -> int:
	return Pieces.cube(low, n).filter(func(c: Vector3i) -> bool: return _id(c) != 0).size()


func _painted(low: Vector3i, n: int) -> int:
	return Pieces.cube(low, n).filter(func(c: Vector3i) -> bool: return _id(c) != 0 and _station.grid.paint[_station.grid.index(c.x, c.y, c.z)] == 1).size()


# --- input ---------------------------------------------------------------------------------------

func _event(k: Key, pressed: bool, shift := false) -> InputEventKey:
	var ev := InputEventKey.new()
	ev.physical_keycode = k
	ev.keycode = k
	ev.pressed = pressed
	ev.shift_pressed = shift
	return ev


func _key(k: Key, shift := false) -> void:
	if shift:
		Input.parse_input_event(_event(KEY_SHIFT, true, true))
		await process_frame
	Input.parse_input_event(_event(k, true, shift))
	await process_frame
	Input.parse_input_event(_event(k, false, shift))
	await process_frame
	if shift:
		Input.parse_input_event(_event(KEY_SHIFT, false))
		await process_frame


func _hold(k: Key, pressed: bool) -> void:
	Input.parse_input_event(_event(k, pressed))
	await process_frame
	await process_frame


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
	mb.shift_pressed = shift
	mb.position = p
	mb.global_position = p
	Input.parse_input_event(mb)
	await process_frame


func _click(p: Vector2, idx: MouseButton = MOUSE_BUTTON_LEFT, shift := false) -> void:
	await _move(p)
	await _button(p, idx, true, shift)
	await _button(p, idx, false, shift)
	await process_frame


## Screen position of the top face centre of a cell.
func _top(c: Vector3i) -> Vector2:
	return _cam.unproject_position(_station.cell_center_world(c) + Vector3(0, 0.5, 0))


func _at() -> Vector3i:
	return (_build.pick_info["place"] as Vector3i) if not _build.pick_info.is_empty() else Vector3i.ONE * -99


## True when the ghost's box in `slot` covers exactly the cells [a, b].
func _box_is(a: Vector3i, b: Vector3i, slot := 0) -> bool:
	var bi: MeshInstance3D = _build._ghost._boxes[slot]
	if not bi.visible:
		return false
	var centre := (_station.cell_center_world(a) + _station.cell_center_world(b)) * 0.5
	var size := Vector3(b - a + Vector3i.ONE) * 1.005
	return bi.global_position.distance_to(centre) < 0.01 and bi.global_transform.basis.get_scale().distance_to(size) < 0.01


func _green(slot := 0) -> bool:
	return (_build._ghost._boxes[slot].material_override as StandardMaterial3D).albedo_color.g > 0.5


func _run() -> void:
	await process_frame
	InputSetup.install()
	VoxelBody.async_meshing = false
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder

	await _piece_key()
	await _place_one()
	await _walls()
	await _raster()
	await _remove()
	await _paint_and_undo()
	await _host()
	await _size()
	await _rows()
	await _box()
	await _face()
	await _mirrored()
	await _mirrored_partly()
	await _mirrored_row_of_singles()
	await _panel()
	await _preview()

	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- the key -------------------------------------------------------------------------------------

func _piece_key() -> void:
	await _fresh()
	_check("key: build_piece is R and in the key list", InputSetup.label("build_piece") == "R", InputSetup.label("build_piece"))
	for n: int in [2, 4, 1]:
		await _key(KEY_R)
		_check("key: R gives piece %d" % n, _build.stepper.piece == n and _build.message == "Piece %d x %d x %d" % [n, n, n], _build.message)
	await _key(KEY_R)
	await _key(KEY_END)
	_check("key: End leaves the piece size", _build.stepper.piece == 2, str(_build.stepper.piece))
	await _key(KEY_B)
	await _key(KEY_B)
	_check("key: the choice stays when build mode is left", _build.active and _build.stepper.piece == 2, str(_build.stepper.piece))
	_select(Blocks.HULL if _build.palette().has(Blocks.HULL) else Blocks.GLASS)
	_check("key: and when the block changes", _build.stepper.piece == 2 and _build.piece_size() == 2, str(_build.piece_size()))
	var unit := -1
	for id in _build.palette():
		if BuildMode.is_unit(id):
			unit = id
			break
	_select(unit)
	await _key(KEY_R)
	_check("key: a module comes in one size", _build.stepper.piece == 2 and _build.piece_size() == 1 and _build.message == "This block comes in one size" and not _build.message_good,
		"%s %d" % [_build.message, _build.stepper.piece])


# --- one piece -----------------------------------------------------------------------------------

func _place_one() -> void:
	await _fresh()
	await _move(_top(Vector3i(8, 1, 8)))
	await _key(KEY_R)
	await _key(KEY_R)
	_check("ghost: setup, the reference cell is above the slab", _at() == Vector3i(8, 2, 8), str(_at()))
	_check("ghost: one box over the 4x4x4, centred on the cursor", _box_is(Vector3i(7, 2, 7), Vector3i(10, 5, 10)) and _green(), _build.ghost_reason)
	_check("ghost: no single cube", not _build._ghosts[0].visible)
	var n0 := _count()
	var s0 := _steel()
	await _click(_top(Vector3i(8, 1, 8)))
	_check("place: a click puts the whole piece down", _count() == n0 + 64 and _is_piece(Vector3i(7, 2, 7), 4), "%d %s" % [_count() - n0, _build.message])
	_check("place: says so", _build.message == "Station hull 4x4x4 built", _build.message)
	_check("place: each block costs its price", is_equal_approx(s0 - _steel(), 64.0 * (Economy.cost_of(Blocks.S_HULL)[Economy.STEEL] as float)), str(s0 - _steel()))
	await _key(KEY_Z)
	_check("undo: the piece goes", _count() == n0, _build.message)
	await _key(KEY_Z, true)
	_check("redo: and comes back as one piece", _count() == n0 + 64 and _is_piece(Vector3i(7, 2, 7), 4), _build.message)

	await _fresh(2)
	await _click(_top(Vector3i(8, 1, 8)))
	_check("place: a 2x2x2 reaches one further in +x and +z", _is_piece(Vector3i(8, 2, 8), 2) and _build.message == "Station hull 2x2x2 built", _build.message)

	await _fresh(4)
	await _move(_top(Vector3i(8, 1, 8)))
	await _key(KEY_PAGEUP)
	_check("keys: a stepped piece in the air is red, Not connected", _build.ghost_reason == "Not connected" and not _green(), _build.ghost_reason)
	await _key(KEY_PAGEDOWN)
	await _key(KEY_PAGEDOWN)
	_check("keys: inside the slab there is no room", _build.ghost_reason == "No room for a 4x4x4 piece", _build.ghost_reason)
	var n1 := _count()
	await _key(KEY_ENTER)
	_check("keys: and Enter builds nothing", _count() == n1 and _build.message == "No room for a 4x4x4 piece", _build.message)
	await _key(KEY_PAGEUP)
	await _key(KEY_ENTER)
	_check("keys: Enter builds the piece centred on the stepped cell", _is_piece(Vector3i(7, 2, 7), 4), _build.message)
	_check("keys: and moves on by the piece along the face", _at() == Vector3i(8, 6, 8), str(_at()))


# --- rule 6: out of walls ------------------------------------------------------------------------

func _walls() -> void:
	await _fresh(4)
	_set_blocks([Vector3i(10, 2, 8)] as Array[Vector3i])
	await _move(_top(Vector3i(8, 1, 8)))
	_check("slide: the piece moves aside, still holding the cell", _box_is(Vector3i(6, 2, 7), Vector3i(9, 5, 10)), _build.ghost_reason)
	await _click(_top(Vector3i(8, 1, 8)))
	_check("slide: and is built there", _is_piece(Vector3i(6, 2, 7), 4), _build.message)

	await _fresh(4)
	_set_blocks([Vector3i(7, 2, 8), Vector3i(10, 2, 8)] as Array[Vector3i])
	await _move(_top(Vector3i(8, 1, 8)))
	_check("slide: no spot, red with the reason", _build.ghost_reason == "No room for a 4x4x4 piece" and not _green(), _build.ghost_reason)
	var n0 := _count()
	await _click(_top(Vector3i(8, 1, 8)))
	_check("slide: and nothing is built", _count() == n0 and _build.message == "No room for a 4x4x4 piece", _build.message)


# --- rule 5: pieces line up ----------------------------------------------------------------------

func _raster() -> void:
	await _fresh(4)
	await _click(_top(Vector3i(8, 1, 8)))  # 7..10
	await _move(_top(Vector3i(10, 5, 9)))
	_check("raster: on a large piece the next one takes its raster", _at() == Vector3i(10, 6, 9) and _box_is(Vector3i(7, 6, 7), Vector3i(10, 9, 10)), str(_at()))
	await _key(KEY_R)
	await _key(KEY_R)
	_check("raster: a 2x2x2 takes the quarter under the cursor", _box_is(Vector3i(9, 6, 9), Vector3i(10, 7, 10)), str(_at()))
	await _move(_top(Vector3i(14, 1, 8)))
	_check("raster: none on single blocks", _box_is(Vector3i(14, 2, 8), Vector3i(15, 3, 9)), str(_at()))


# --- rules 2 and 4: removing ----------------------------------------------------------------------

func _remove() -> void:
	await _fresh(4)
	var n0 := _count()
	await _click(_top(Vector3i(8, 1, 8)))
	var s0 := _steel()
	await _click(_top(Vector3i(9, 5, 9)), MOUSE_BUTTON_RIGHT)
	_check("remove: a right click takes the whole piece", _count() == n0 and _build.message == "Station hull 4x4x4 removed", _build.message)
	_check("remove: and refunds it", _steel() > s0, str(_steel() - s0))
	await _key(KEY_Z)
	_check("remove: undo brings it back as one", _is_piece(Vector3i(7, 2, 7), 4), _build.message)
	await _click(_top(Vector3i(9, 5, 9)), MOUSE_BUTTON_RIGHT, true)
	_check("cut: Shift + right click takes one block", _count() == n0 + 63 and _id(Vector3i(9, 5, 9)) == 0 and _build.message == "Station hull removed", _build.message)
	_check("cut: the rest keeps its codes", _rot(Vector3i(7, 2, 7)) == 9 and _rot(Vector3i(10, 5, 10)) == 72, "%d %d" % [_rot(Vector3i(7, 2, 7)), _rot(Vector3i(10, 5, 10))])
	await _click(_top(Vector3i(8, 5, 8)), MOUSE_BUTTON_RIGHT)
	_check("remove: a damaged piece goes whole too", _count() == n0 and _build.message == "Station hull 4x4x4 removed", _build.message)

	await _fresh(4)
	await _click(_top(Vector3i(8, 1, 8)))
	await _move(_top(Vector3i(9, 5, 9)))
	await _key(KEY_DELETE, true)
	_check("Delete: with Shift one block", _count() == n0 + 63, _build.message)
	await _key(KEY_DELETE)
	_check("Delete: the whole piece", _count() == n0 and _build.message == "Station hull 4x4x4 removed", _build.message)


# --- rule 2: paint ---------------------------------------------------------------------------------

func _paint_and_undo() -> void:
	await _fresh(4)
	await _click(_top(Vector3i(8, 1, 8)))
	_build.set_paint(1)
	_build.set_tool(BuildMode.Tool.PAINT)
	await _click(_top(Vector3i(9, 5, 9)))
	var painted := 0
	for c in Pieces.cube(Vector3i(7, 2, 7), 4):
		painted += 1 if _station.grid.paint[_station.grid.index(c.x, c.y, c.z)] == 1 else 0
	_check("paint: colours the whole piece", painted == 64, "%d %s" % [painted, _build.message])
	await _key(KEY_Z)
	_check("paint: one undo takes it back", _station.grid.paint[_station.grid.index(7, 2, 7)] == 0, _build.message)


# --- rule 3: Size counts in pieces -----------------------------------------------------------------

func _size() -> void:
	await _fresh(4)
	await _move(_top(Vector3i(16, 1, 8)))
	await _key(KEY_RIGHT, true)
	await _key(KEY_RIGHT, true)
	_check("size: says pieces", _build.message == "Size 3 x 1 x 1 pieces of 4x4x4", _build.message)
	var shown := BuildPanel.new()
	shown.build = _build
	_check("size: said once, not beside the cursor while the message in the middle says it", not shown.cursor_lines().has(_build.cursor_size_text()),
		str(shown.cursor_lines()))
	_build.message_t = 0.0
	_check("size: beside the cursor once the message is gone", shown.cursor_lines().has(_build.cursor_size_text()), str(shown.cursor_lines()))
	shown.free()
	_check("size: beside the cursor too, the panel's number stays bare", _build.cursor_size_text() == "3 x 1 x 1 pieces of 4x4x4" and _build.size_text() == "3 x 1 x 1",
		"%s / %s" % [_build.cursor_size_text(), _build.size_text()])
	_check("size: the ghost spans three pieces", _box_is(Vector3i(11, 2, 7), Vector3i(22, 5, 10)), _build.ghost_reason)
	var n0 := _count()
	await _click(_top(Vector3i(16, 1, 8)))
	_check("size: a click builds three whole pieces", _count() == n0 + 192 and _is_piece(Vector3i(11, 2, 7), 4) and _is_piece(Vector3i(15, 2, 7), 4)
		and _is_piece(Vector3i(19, 2, 7), 4), "%d %s" % [_count() - n0, _build.message])
	await _key(KEY_Z)
	_check("size: one undo takes them all", _count() == n0, _build.message)
	for i in 20:
		await _key(KEY_RIGHT, true)
		await _key(KEY_PAGEUP, true)
	_check("size: stops at the side limits counted in pieces", _build.stepper.size == Vector3i(15, 8, 1), str(_build.stepper.size))

	await _fresh(4)
	await _move(_top(Vector3i(16, 1, 8)))
	await _key(KEY_RIGHT, true)
	await _key(KEY_RIGHT)
	await _key(KEY_ENTER)
	_check("size: Enter builds two pieces around the stepped cell", _is_piece(Vector3i(16, 2, 7), 4) and _is_piece(Vector3i(20, 2, 7), 4), _build.message)
	_check("size: and moves on by both of them", _at() == Vector3i(25, 2, 8), str(_at()))

	# Rule 7: what does not fit as a piece of 4 comes in pieces of 2 and single blocks.
	await _fresh(4)
	_set_blocks([Vector3i(16, 2, 8)] as Array[Vector3i])
	await _key(KEY_RIGHT, true)
	await _move(_top(Vector3i(17, 1, 8)))
	var n1 := _count()
	await _click(_top(Vector3i(17, 1, 8)))
	var fill := _codes_in(Vector3i(16, 2, 7), 4)
	_check("fill: around a block 7 pieces of 2 and 7 single blocks", fill == {1: 56, 0: 8}, str(fill))
	_check("fill: whole pieces elsewhere", _is_piece(Vector3i(20, 2, 7), 4) and _count() == n1 + 127, "%d %s" % [_count() - n1, _build.message])


## How many cells of the cube of `n` at `low` carry a piece of 2 (key 1) or are single blocks (key 0); -1 for other codes.
func _codes_in(low: Vector3i, n: int) -> Dictionary:
	var out := {}
	for c in Pieces.cube(low, n):
		var code := _rot(c)
		var k := -1 if code > 8 or _id(c) != Blocks.S_HULL else (0 if code == 0 else 1)
		out[k] = (out.get(k, 0) as int) + 1
	return out


# --- rule 3: a dragged row -------------------------------------------------------------------------

func _drag(from: Vector2, to: Vector2) -> void:
	await _move(from)
	await _button(from, MOUSE_BUTTON_LEFT, true)
	for i in 10:
		await process_frame
	await _move(to)
	for i in 20:
		await process_frame
	await _button(to, MOUSE_BUTTON_LEFT, false)
	await process_frame


func _rows() -> void:
	await _fresh(4)
	var n0 := _count()
	await _drag(_top(Vector3i(8, 1, 8)), _top(Vector3i(16, 1, 8)))
	_check("row: steps in whole pieces from the first one", _count() == n0 + 192 and _is_piece(Vector3i(7, 2, 7), 4) and _is_piece(Vector3i(11, 2, 7), 4)
		and _is_piece(Vector3i(15, 2, 7), 4), "%d %s" % [_count() - n0, _build.message])

	await _fresh(4)
	_set_blocks([Vector3i(12, 2, 8)] as Array[Vector3i])
	var n1 := _count()
	await _drag(_top(Vector3i(8, 1, 8)), _top(Vector3i(16, 1, 8)))
	_check("row: places only complete pieces", _count() == n1 + 128 and _is_piece(Vector3i(7, 2, 7), 4) and _is_piece(Vector3i(15, 2, 7), 4),
		"%d %s" % [_count() - n1, _build.message])


# --- rules 3-5: Box -------------------------------------------------------------------------------

func _box() -> void:
	await _fresh(4)
	await _key(KEY_G)
	await _key(KEY_BRACKETRIGHT)
	_check("depth: counted in pieces", _build.message == "Box depth 2 pieces", _build.message)
	await _key(KEY_BRACKETLEFT)
	_check("depth: one piece", _build.message == "Box depth 1 piece", _build.message)
	for i in 12:
		await _key(KEY_BRACKETRIGHT)
	_check("depth: stops at the limit counted in pieces", _build.box_depth == 8, str(_build.box_depth))
	for i in 7:
		await _key(KEY_BRACKETLEFT)

	var n0 := _count()
	await _move(_top(Vector3i(8, 1, 8)))
	_check("box: hovering shows the first piece, the block a corner of it", _box_is(Vector3i(8, 2, 8), Vector3i(11, 5, 11)), str(_at()))
	await _move(_top(Vector3i(8, 1, 8)))
	await _button(_top(Vector3i(8, 1, 8)), MOUSE_BUTTON_LEFT, true)
	await _move(_top(Vector3i(13, 1, 8)))
	_check("box: a drag grows in whole pieces", _box_is(Vector3i(8, 2, 8), Vector3i(15, 5, 11)), str(_build.box_bounds()))
	await _button(_top(Vector3i(13, 1, 8)), MOUSE_BUTTON_LEFT, false)
	_check("box: and comes out as whole pieces", _count() == n0 + 128 and _is_piece(Vector3i(8, 2, 8), 4) and _is_piece(Vector3i(12, 2, 8), 4),
		"%d %s" % [_count() - n0, _build.message])

	await _fresh(4)
	await _key(KEY_G)
	await _move(_top(Vector3i(13, 1, 8)))
	await _button(_top(Vector3i(13, 1, 8)), MOUSE_BUTTON_LEFT, true)
	await _move(_top(Vector3i(8, 1, 8)))
	_check("box: backwards the start block is the far corner", _box_is(Vector3i(6, 2, 8), Vector3i(13, 5, 11)), str(_build.box_bounds()))
	await _button(_top(Vector3i(8, 1, 8)), MOUSE_BUTTON_LEFT, false)

	# Rule 7 in a box: one block in the way.
	await _fresh(4)
	_set_blocks([Vector3i(9, 2, 9)] as Array[Vector3i])
	await _key(KEY_G)
	n0 = _count()
	await _move(_top(Vector3i(8, 1, 8)))
	await _button(_top(Vector3i(8, 1, 8)), MOUSE_BUTTON_LEFT, true)
	await _move(_top(Vector3i(13, 1, 8)))
	_check("box preview: with a block in the way, the cells to be built and not a clean box", _build._ghost.shown == "cells"
		and (not Look.on() or _build._ghost._label.text.ends_with("=  127")), "%s %s" % [_build._ghost.shown, _build._ghost._label.text])
	# The fill is culled from the back, so every face of the cell mesh has to be clockwise seen from outside.
	var faces := BuildGhost._surface_of([Vector3i.ZERO] as Array[Vector3i], Vector3i.ZERO).surface_get_arrays(0)[Mesh.ARRAY_VERTEX] as PackedVector3Array
	var inward := 0
	for t in range(0, faces.size(), 3):
		var normal := (faces[t + 1] - faces[t]).cross(faces[t + 2] - faces[t])
		if normal.dot((faces[t] + faces[t + 1] + faces[t + 2]) / 3.0 - Vector3.ONE * 0.5) >= 0.0:
			inward += 1
	_check("box preview: the cells are filled from every side", faces.size() == 36 and inward == 0, "%d of %d" % [inward, faces.size() / 3])
	await _button(_top(Vector3i(13, 1, 8)), MOUSE_BUTTON_LEFT, false)
	var fill := _codes_in(Vector3i(8, 2, 8), 4)
	_check("box fill: 7 pieces of 2 and 7 single blocks around it, the next one whole", fill == {1: 56, 0: 8} and _is_piece(Vector3i(12, 2, 8), 4)
		and _count() == n0 + 127, "%s %d" % [fill, _count() - n0])

	# Rule 5 and rule 4: on a large piece the box takes its raster, and Shift+drag takes it whole.
	await _fresh(4)
	await _click(_top(Vector3i(8, 1, 8)))  # 7..10
	n0 = _count()
	await _key(KEY_G)
	await _move(_top(Vector3i(10, 5, 9)))
	_check("box raster: on a large piece", _box_is(Vector3i(7, 6, 7), Vector3i(10, 9, 10)), str(_at()))
	Input.parse_input_event(_event(KEY_SHIFT, true, true))
	await process_frame
	await _move(_top(Vector3i(9, 5, 9)))
	_check("clear: the outline is the piece", _box_is(Vector3i(7, 2, 7), Vector3i(10, 5, 10)), str(_at()))
	await _button(_top(Vector3i(9, 5, 9)), MOUSE_BUTTON_LEFT, true, true)
	await _button(_top(Vector3i(9, 5, 9)), MOUSE_BUTTON_LEFT, false, true)
	Input.parse_input_event(_event(KEY_SHIFT, false))
	await process_frame
	_check("clear: and takes it whole", _count() == n0 - 64 and _build.message == "Cleared 64 cells", "%d %s" % [_count() - n0, _build.message])

	# Copy counts in blocks.
	await _fresh(4)
	await _key(KEY_C)
	await _move(_top(Vector3i(8, 1, 8)))
	_check("copy: one block is one block", _box_is(Vector3i(8, 1, 8), Vector3i(8, 1, 8)), str(_at()))
	await _drag(_top(Vector3i(8, 1, 8)), _top(Vector3i(10, 1, 8)))
	_check("copy: counts blocks", _build.clipboard != null and _build.clipboard.size == Vector3i(3, 1, 1),
		str(_build.clipboard.size) if _build.clipboard != null else _build.message)


# --- rules 3 and 5: match face ----------------------------------------------------------------------

func _face() -> void:
	await _fresh(4)
	await _click(_top(Vector3i(8, 1, 8)))  # 7..10
	await _key(KEY_X)
	var n0 := _count()
	await _click(_top(Vector3i(9, 5, 9)))
	_check("face: a layer one piece thick on the raster of the piece", _count() == n0 + 64 and _is_piece(Vector3i(7, 6, 7), 4),
		"%d %s" % [_count() - n0, _build.message])

	await _fresh(4)
	var pad: Array[Vector3i] = []
	for x in range(14, 18):
		for z in range(6, 10):
			pad.append(Vector3i(x, 2, z))
	_set_blocks(pad)
	await _key(KEY_X)
	n0 = _count()
	await _click(_top(Vector3i(16, 2, 8)))
	_check("face: on single blocks the low corner of the face is the raster", _count() == n0 + 64 and _is_piece(Vector3i(14, 3, 6), 4),
		"%d %s" % [_count() - n0, _build.message])


# --- rule 8: mirror --------------------------------------------------------------------------------

func _mirrored() -> void:
	await _fresh(4)
	_build.set_mirror_axis(0, true)  # through the CORE's cell: x mirrors to 40 - x
	var n0 := _count()
	await _move(_top(Vector3i(8, 1, 8)))
	_check("mirror: both pieces in the ghost", _box_is(Vector3i(7, 2, 7), Vector3i(10, 5, 10)) and _box_is(Vector3i(30, 2, 7), Vector3i(33, 5, 10), 1) and _green(1),
		_build.ghost_reason)
	await _click(_top(Vector3i(8, 1, 8)))
	_check("mirror: the image of a piece is a piece", _count() == n0 + 128 and _is_piece(Vector3i(7, 2, 7), 4) and _is_piece(Vector3i(30, 2, 7), 4),
		"%d %s" % [_count() - n0, _build.message])
	_check("mirror: says both", _build.message == "2x Station hull 4x4x4 built", _build.message)
	await _click(_top(Vector3i(9, 5, 9)), MOUSE_BUTTON_RIGHT)
	_check("mirror: a right click takes both", _count() == n0 and _build.message == "Station hull 4x4x4 removed", "%d %s" % [_count() - n0, _build.message])

	# A piece that straddles the plane off centre: the free cells of its image go in as single blocks.
	await _fresh(4)
	_build.set_mirror_axis(0, true)
	await _move(_top(Vector3i(19, 1, 8)))  # 18..21, its image 19..22
	_check("straddle: the ghost shows every cell", _build._ghost.shown == "cells" and _build._ghost.shown_ok, _build._ghost.shown + " " + _build.ghost_reason)
	await _click(_top(Vector3i(19, 1, 8)))
	var odd := 0
	for c in _column(22):
		odd += 1 if _id(c) == Blocks.S_HULL and _rot(c) == 0 else 0
	_check("straddle: the piece and single blocks beside it", _count() == n0 + 80 and _is_piece(Vector3i(18, 2, 7), 4) and odd == 16, "%d %d %s" % [_count() - n0, odd, _build.message])
	_check("straddle: one piece built", _build.message == "Station hull 4x4x4 built", _build.message)

	await _fresh(4)
	_build.set_mirror_axis(0, true)
	await _drag(_top(Vector3i(8, 1, 8)), _top(Vector3i(12, 1, 8)))
	_check("mirror: a dragged row and its image", _is_piece(Vector3i(11, 2, 7), 4) and _is_piece(Vector3i(26, 2, 7), 4), _build.message)


## A mirror image that only partly covers a piece takes (and paints) no more than it should: x mirrors to 40 - x.
func _mirrored_partly() -> void:
	# A small piece whose image lies inside a large one takes its own blocks there, not the large piece.
	await _fresh(2)
	_stamp(Vector3i(30, 2, 7), 4)
	_stamp(Vector3i(8, 2, 8), 2)
	_build.set_mirror_axis(0, true)
	var n0 := _count()
	_build.remove_at(Vector3i(8, 2, 8))
	_check("mirror removal: a small piece leaves the large one beside its image standing", n0 - _count() == 16 and _standing(Vector3i(30, 2, 7), 4) == 56
		and _build.message == "Station hull 2x2x2 removed", "%d gone, %s" % [n0 - _count(), _build.message])

	# One block off the counterpart: only the image is taken from the two pieces it reaches into.
	await _fresh(2)
	_stamp(Vector3i(30, 2, 8), 2)
	_stamp(Vector3i(32, 2, 8), 2)
	_stamp(Vector3i(8, 2, 8), 2)
	_build.set_mirror_axis(0, true)
	n0 = _count()
	_build.remove_at(Vector3i(8, 2, 8))
	_check("mirror removal: an offset image takes the mirrored blocks alone", n0 - _count() == 16 and _standing(Vector3i(30, 2, 8), 2) == 4
		and _standing(Vector3i(32, 2, 8), 2) == 4, "%d gone" % (n0 - _count()))

	# A damaged piece still takes its whole counterpart.
	await _fresh(4)
	_stamp(Vector3i(30, 2, 7), 4)
	_stamp(Vector3i(7, 2, 7), 4)
	_station.remove_cells([Vector3i(7, 5, 7)] as Array[Vector3i])
	_build.set_mirror_axis(0, true)
	_build.remove_at(Vector3i(8, 5, 8))
	_check("mirror removal: a damaged piece takes its whole counterpart", _standing(Vector3i(30, 2, 7), 4) == 0 and _standing(Vector3i(7, 2, 7), 4) == 0,
		"%d left of the image" % _standing(Vector3i(30, 2, 7), 4))

	# Paint: the whole piece is mirrored, also when the image of the block clicked is gone.
	await _fresh(4)
	_stamp(Vector3i(7, 2, 7), 4)
	_stamp(Vector3i(30, 2, 7), 4)
	_station.remove_cells([Vector3i(31, 5, 8)] as Array[Vector3i])
	_build.set_mirror_axis(0, true)
	_build.set_paint(1)
	_build.paint_cells([Vector3i(9, 5, 8)] as Array[Vector3i])
	_check("mirror paint: both pieces, also with the opposite block missing", _painted(Vector3i(7, 2, 7), 4) == 64 and _painted(Vector3i(30, 2, 7), 4) == 63,
		"%d %d" % [_painted(Vector3i(7, 2, 7), 4), _painted(Vector3i(30, 2, 7), 4)])


## A row of pieces none of which hangs on the body, while single blocks of their mirror images do.
func _mirrored_row_of_singles() -> void:
	await _fresh(4)
	_set_blocks([Vector3i(30, 2, 8), Vector3i(30, 3, 8), Vector3i(30, 4, 8)] as Array[Vector3i])
	_build.set_mirror_axis(0, true)
	var n0 := _count()
	var plan := BuildPlan.row(_build, [Vector3i(8, 4, 8)] as Array[Vector3i], 4, Blocks.S_HULL)
	_check("row of singles: setup, 63 blocks of the image and no whole piece", plan.cells.size() == 63 and plan.pieces.is_empty(),
		"%d %d" % [plan.cells.size(), plan.pieces.size()])
	var placed := _build._commit_pieces(plan)
	_check("row of singles: built and said", placed == 63 and _count() == n0 + 63 and _build.message == "63x Station hull built", "%d %s" % [placed, _build.message])


## The 4 x 4 slice of pieces at x across y 2..5, z 7..10.
func _column(x: int) -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	for y in range(2, 6):
		for z in range(7, 11):
			out.append(Vector3i(x, y, z))
	return out


# --- the panel -------------------------------------------------------------------------------------

func _switch(panel: BuildPanel, kind: String, arg: int) -> bool:
	for h: Dictionary in panel._hits:
		if (h["kind"] as String) == kind and (h["arg"] as int) == arg:
			await _click((h["rect"] as Rect2).get_center())
			return true
	return false


func _panel() -> void:
	await _fresh()
	var panel := BuildPanel.new()
	panel.build = _build
	_holder.add_child(panel)
	for i in 3:
		await process_frame
	_check("panel: the key beside the Piece row", panel.piece_text() == "R", panel.piece_text())
	var n0 := _count()
	_check("panel: button 4 picks the piece", await _switch(panel, "piece", 4) and _build.stepper.piece == 4 and _build.message == "Piece 4 x 4 x 4", _build.message)
	_check("panel: and says the blocks", panel.piece_text() == "R  (64 blocks)", panel.piece_text())
	await _switch(panel, "piece", 2)
	_check("panel: 2 x 2 x 2", _build.stepper.piece == 2 and panel.piece_text() == "R  (8 blocks)", panel.piece_text())
	var unit := -1
	for id in _build.palette():
		if BuildMode.is_unit(id):
			unit = id
			break
	_select(unit)
	for i in 3:
		await process_frame
	await _switch(panel, "piece", 4)
	_check("panel: a module comes in one size", _build.stepper.piece == 2 and _build.message == "This block comes in one size" and panel.piece_text() == "R", panel.piece_text())
	_check("panel: clicks on the row never build", _count() == n0, str(_count() - n0))
	_check("help: Shift takes one block", BuildPanel.HELP[0] == "Left click: place (drag: row)   Right click: remove   +Shift: one block", BuildPanel.HELP[0])
	_check("help: the size line names the piece key", BuildPanel.HELP.any(func(l: String) -> bool: return l.ends_with("{build_piece}: piece size 1 2 4")))


# --- hover and removal preview ---------------------------------------------------------------------

## True when the hover outline is the cube of `n` blocks at `low`.
func _outlines(low: Vector3i, n: int) -> bool:
	var h := _build._ghost.hover_lines
	var centre := (_station.cell_center_world(low) + _station.cell_center_world(low + Vector3i.ONE * (n - 1))) * 0.5
	return h.visible and h.global_position.distance_to(centre) < 0.01 and h.global_transform.basis.get_scale().distance_to(Vector3.ONE * (float(n) + 0.04)) < 0.01


func _removal_vertices() -> int:
	return (_build._ghost._removal_lines.mesh as ArrayMesh).surface_get_array_len(0)


func _preview() -> void:
	await _fresh(4)
	await _click(_top(Vector3i(8, 1, 8)))  # 7..10
	await _move(_top(Vector3i(9, 5, 9)))
	_check("hover: a large piece is outlined whole", _outlines(Vector3i(7, 2, 7), 4))
	Input.parse_input_event(_event(KEY_SHIFT, true, true))
	await process_frame
	await process_frame
	_check("hover: with Shift the one block", _outlines(Vector3i(9, 5, 9), 1))
	await _button(_top(Vector3i(9, 5, 9)), MOUSE_BUTTON_RIGHT, true, true)
	await process_frame
	await process_frame
	_check("preview: with Shift one block", _build._ghost.removal.size() == 1 and _removal_vertices() == 24, str(_build._ghost.removal.size()))
	Input.parse_input_event(_event(KEY_SHIFT, false))
	await process_frame
	await process_frame
	_check("preview: the whole piece as one cube", _build._ghost.removal.size() == 64 and _removal_vertices() == 24, "%d %d" % [_build._ghost.removal.size(), _removal_vertices()])
	var n0 := _count()
	await _button(_top(Vector3i(9, 5, 9)), MOUSE_BUTTON_RIGHT, false)
	await process_frame
	_check("preview: Shift counts at the release", _count() == n0 - 64, str(_count() - n0))
	# A cut piece is not complete: every block that is left gets its own cube.
	await _key(KEY_Z)
	await _click(_top(Vector3i(9, 5, 9)), MOUSE_BUTTON_RIGHT, true)
	await _button(_top(Vector3i(8, 5, 8)), MOUSE_BUTTON_RIGHT, true)
	await process_frame
	await process_frame
	_check("preview: an incomplete piece block by block", _build._ghost.removal.size() == 63 and _removal_vertices() == 63 * 24, "%d %d" % [_build._ghost.removal.size(), _removal_vertices()])
	await _button(_top(Vector3i(8, 5, 8)), MOUSE_BUTTON_RIGHT, false)

	# A cut piece is outlined as what stands: the full cube would take in the single block built into its hole.
	await _fresh(4)
	await _click(_top(Vector3i(8, 1, 8)))
	await _click(_top(Vector3i(9, 5, 9)), MOUSE_BUTTON_RIGHT, true)
	_set_blocks([Vector3i(9, 5, 9)] as Array[Vector3i])
	await _move(_top(Vector3i(8, 5, 8)))
	await process_frame
	var lines := (_build._ghost.hover_lines.mesh as ArrayMesh).surface_get_array_len(0)
	_check("hover: a cut piece block by block", _build._ghost.hover_lines.visible and lines == 63 * 24 and not _outlines(Vector3i(7, 2, 7), 4), str(lines))


# --- the host's check -----------------------------------------------------------------------------

func _host() -> void:
	await _fresh()
	var cell: Array[Vector3i] = [Vector3i(8, 2, 8)]
	var n0 := _count()
	var r := _build.cmd_place("station", cell, PackedByteArray([Blocks.S_HULL]), PackedByteArray([73]), PackedByteArray([0]))
	_check("host: a code beyond the pieces is refused", not r.ok and r.reason == "Unknown orientation" and _count() == n0, r.reason)
	r = _build.cmd_place("station", cell, PackedByteArray([Blocks.S_HULL]), PackedByteArray([72]), PackedByteArray([0]))
	_check("host: a lone cell of a piece is a normal state", r.ok and _rot(cell[0]) == 72, r.reason)
