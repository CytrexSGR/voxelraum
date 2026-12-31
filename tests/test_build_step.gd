extends SceneTree
## Build by steps, axes and faces in the build mode (docs/plan-build-step.md): every row of the key table, rules 2 to 10
## and the faults F1 to F5, driven by real input events (Input.parse_input_event through BuildMode). The pure logic is
## in test_build_cursor.gd.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_build_step.gd

var _failed := 0
var _holder: Node3D
var _station: Station
var _ship: Ship
var _build: BuildMode
var _cam: ShipCamera
var _edits := 0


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


## A new station, ship and build mode, entered with B, looking down on cell (11, 2, 11) with yaw 0:
## right = +X, away = -Z, up = +Y.
func _fresh() -> void:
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
	_edits = 0
	_station.cells_edited.connect(func() -> void: _edits += 1)
	_stock(3000.0)
	await physics_frame
	await physics_frame
	await _key(KEY_B)
	await _view()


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


func _stock(steel: float) -> void:
	_station.storage[Economy.STEEL] = steel
	_station.storage[Economy.CRYSTAL] = 500.0
	_station.storage[Economy.PARTS] = 500.0


func _steel() -> float:
	return _station.amount(Economy.STEEL)


func _id(c: Vector3i) -> int:
	return _station.grid.get_at(c.x, c.y, c.z)


func _count() -> int:
	return _station.grid.count


func _set_blocks(cells: Array[Vector3i]) -> void:
	var ids := PackedByteArray()
	ids.resize(cells.size())
	ids.fill(Blocks.S_HULL)
	var zero := PackedByteArray()
	zero.resize(cells.size())
	_station.place_cells(cells, ids, zero, zero)


# --- input ---------------------------------------------------------------------------------------

func _event(k: Key, pressed: bool, shift := false, alt := false, echo := false) -> InputEventKey:
	var ev := InputEventKey.new()
	ev.physical_keycode = k
	ev.keycode = k
	ev.pressed = pressed
	ev.shift_pressed = shift
	ev.alt_pressed = alt
	ev.echo = echo
	return ev


func _key(k: Key, shift := false, alt := false) -> void:
	Input.parse_input_event(_event(k, true, shift, alt))
	await process_frame
	Input.parse_input_event(_event(k, false, shift, alt))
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


func _button(p: Vector2, idx: MouseButton, pressed: bool, double := false) -> void:
	p = _win(p)
	var mb := InputEventMouseButton.new()
	mb.button_index = idx
	mb.pressed = pressed
	mb.double_click = double
	mb.position = p
	mb.global_position = p
	Input.parse_input_event(mb)
	await process_frame


func _click(p: Vector2, idx: MouseButton = MOUSE_BUTTON_LEFT) -> void:
	await _move(p)
	await _button(p, idx, true)
	await _button(p, idx, false)
	await process_frame


## Screen position of the top face centre of a cell, and of a cell centre.
func _top(c: Vector3i) -> Vector2:
	return _cam.unproject_position(_station.cell_center_world(c) + Vector3(0, 0.5, 0))


func _mid(c: Vector3i) -> Vector2:
	return _cam.unproject_position(_station.cell_center_world(c))


## A screen position with nothing of the station under it.
func _sky() -> Vector2:
	return Vector2(4, 4)


func _frames(n: int) -> void:
	for i in n:
		await process_frame


## The cell the ghost shows, (-99, -99, -99) with no ghost.
func _at() -> Vector3i:
	return (_build.pick_info["place"] as Vector3i) if not _build.pick_info.is_empty() else Vector3i.ONE * -99


func _ghost_is(ok: bool) -> bool:
	return _build._ghosts[0].visible and ((_build._ghosts[0].material_override as StandardMaterial3D).albedo_color.g > 0.5) == ok


func _run() -> void:
	await process_frame
	InputSetup.install()
	VoxelBody.async_meshing = false
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder

	await _steps()
	await _back_to_mouse()
	await _start_cell()
	await _size()
	await _confirm_and_delete()
	await _locks()
	await _match_face()
	await _planes()
	await _plan()
	await _camera_and_marks()
	await _faults()
	await _typing()
	await _panel()
	await _panel_aim()
	await _pick_across_growth()
	await _plan_after_damage()
	await _face_and_locks()
	await _face_plan_reuse()
	await _stepped_into_block()
	await _keys_under_modal()
	await _roll()
	await _mouse_keys()

	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- rule 2: the stepped ghost -------------------------------------------------------------------

func _steps() -> void:
	await _fresh()
	await _move(_top(Vector3i(8, 1, 8)))
	_check("step: setup, the mouse ghost is above the slab", _at() == Vector3i(8, 2, 8), str(_at()))
	var moves: Array = [
		[KEY_RIGHT, Vector3i(9, 2, 8)], [KEY_LEFT, Vector3i(8, 2, 8)], [KEY_UP, Vector3i(8, 2, 7)], [KEY_DOWN, Vector3i(8, 2, 8)],
		[KEY_PAGEUP, Vector3i(8, 3, 8)], [KEY_PAGEDOWN, Vector3i(8, 2, 8)],
		[KEY_KP_6, Vector3i(9, 2, 8)], [KEY_KP_4, Vector3i(8, 2, 8)], [KEY_KP_8, Vector3i(8, 2, 7)], [KEY_KP_2, Vector3i(8, 2, 8)],
		[KEY_KP_9, Vector3i(8, 3, 8)], [KEY_KP_3, Vector3i(8, 2, 8)]]
	for m: Array in moves:
		await _key(m[0] as Key)
		_check("step: %s moves one cell" % OS.get_keycode_string(m[0] as Key), _build.stepper.stepped and _at() == (m[1] as Vector3i), "%s, want %s" % [_at(), m[1]])
	Input.parse_input_event(_event(KEY_RIGHT, true))
	await process_frame
	Input.parse_input_event(_event(KEY_RIGHT, true, false, false, true))
	await process_frame
	Input.parse_input_event(_event(KEY_RIGHT, false))
	await _frames(2)
	_check("step: a held key repeats", _at() == Vector3i(10, 2, 8), str(_at()))
	_check("step: on the slab the ghost is green", _build.ghost_reason == "" and _ghost_is(true), _build.ghost_reason)
	await _key(KEY_PAGEUP)
	_check("step: in empty space it is red, Not connected", _build.ghost_reason == "Not connected" and _ghost_is(false), _build.ghost_reason)
	await _key(KEY_PAGEDOWN)
	await _key(KEY_PAGEDOWN)
	_check("step: inside a block it says Occupied", _at() == Vector3i(10, 1, 8) and _build.ghost_reason == "Occupied", "%s %s" % [_at(), _build.ghost_reason])
	_check("F4: inside a block the removal is outlined and no place ghost shows", _build._ghost.removal == [Vector3i(10, 1, 8)] and not _build._ghosts[0].visible,
		str(_build._ghost.removal))


# --- rule 3: back to the mouse -------------------------------------------------------------------

func _back_to_mouse() -> void:
	await _fresh()
	var home := _top(Vector3i(8, 1, 8))
	await _move(home)
	await _key(KEY_RIGHT)
	await _move(home + Vector2(9, 0))
	_check("mouse: within 14 px the ghost stays stepped", _build.stepper.stepped and _at() == Vector3i(9, 2, 8), str(_at()))
	await _move(home + Vector2(60, 0))
	_check("mouse: further than 14 px takes over", not _build.stepper.stepped and _at() != Vector3i(9, 2, 8), str(_at()))

	await _move(home)
	await _key(KEY_RIGHT)
	await _key(KEY_ESCAPE)
	_check("Esc: first leaves the stepped ghost", not _build.stepper.stepped and _build.active and _at() == Vector3i(8, 2, 8), str(_at()))
	await _key(KEY_G)
	await _key(KEY_ESCAPE)
	await _key(KEY_RIGHT)
	await _key(KEY_G)
	_check("tool change leaves the stepped ghost", not _build.stepper.stepped and _build.tool == BuildMode.Tool.BOX)
	await _key(KEY_ESCAPE)
	await _key(KEY_RIGHT)
	await _key(KEY_TAB)
	_check("Tab leaves the stepped ghost", not _build.stepper.stepped)

	await _fresh()
	await _move(home)
	await _key(KEY_RIGHT)
	await _button(home, MOUSE_BUTTON_RIGHT, true)
	var mm := InputEventMouseMotion.new()
	mm.position = _win(home + Vector2(50, 0))
	mm.relative = Vector2(50, 0)
	Input.parse_input_event(mm)
	await _frames(2)
	_check("orbit: the stepped ghost stays on screen", _build.stepper.stepped and _at() == Vector3i(9, 2, 8) and _build._ghosts[0].visible, str(_at()))
	await _button(home + Vector2(50, 0), MOUSE_BUTTON_RIGHT, false)
	await _move(home + Vector2(55, 0))
	_check("orbit: releasing the button takes a new reference", _build.stepper.stepped and _at() == Vector3i(9, 2, 8), str(_at()))
	var n0 := _count()
	await _button(home + Vector2(55, 0), MOUSE_BUTTON_LEFT, true)
	await _button(home + Vector2(55, 0), MOUSE_BUTTON_LEFT, false)
	_check("click: without movement the block goes to the stepped cell", _count() == n0 + 1 and _id(Vector3i(9, 2, 8)) != 0, _build.message)
	_check("click: the ghost does not move on", _at() == Vector3i(9, 2, 8), str(_at()))


# --- rule 2: where the first step starts ---------------------------------------------------------

func _start_cell() -> void:
	await _fresh()
	await _move(_sky())
	_check("start: setup, nothing under the cursor", _build.pick_info.is_empty())
	await _key(KEY_PAGEUP)
	_check("start: with nothing edited, at the cell nearest the orbit centre", _at() == Vector3i(11, 3, 11), str(_at()))
	await _fresh()
	await _click(_top(Vector3i(8, 1, 8)))
	await _move(_sky())
	await _key(KEY_PAGEUP)
	_check("start: else at the last edited cell", _at() == Vector3i(8, 3, 8), str(_at()))
	await _key(KEY_ESCAPE)
	await _key(KEY_PAGEUP)
	_check("start: or the last stepped cell", _at() == Vector3i(8, 4, 8), str(_at()))


# --- rule 5: size --------------------------------------------------------------------------------

func _size() -> void:
	await _fresh()
	await _move(_top(Vector3i(8, 1, 8)))
	await _key(KEY_RIGHT, true)
	await _key(KEY_RIGHT, true)
	_check("size: Shift+Right grows along x", _build.size_text() == "3 x 1 x 1" and _build.cursor_size_text() == "3 x 1 x 1", _build.size_text())
	await _key(KEY_LEFT, true)
	_check("size: Shift+Left shrinks", _build.size_text() == "2 x 1 x 1", _build.size_text())
	await _key(KEY_PAGEUP, true)
	await _key(KEY_UP, true)
	_check("size: Shift+PageUp and Shift+Up grow y and z", _build.size_text() == "2 x 2 x 2", _build.size_text())
	await _key(KEY_PAGEDOWN, true)
	await _key(KEY_DOWN, true)
	await _key(KEY_DOWN, true)
	_check("size: Shift+PageDown and Shift+Down shrink, at least 1", _build.size_text() == "2 x 1 x 1", _build.size_text())
	_check("size: the ghost did not step", not _build.stepper.stepped and _at() == Vector3i(8, 2, 8), str(_at()))
	await _key(KEY_RIGHT, true)
	_check("size: the ghost is the sized box", _build._ghost.shown == "box" and _build._ghost.shown_ok, _build._ghost.shown)
	var n0 := _count()
	var s0 := _steel()
	_edits = 0
	await _click(_top(Vector3i(8, 1, 8)))
	_check("size: a click builds 3 cells centred, one edit, one payment", _count() == n0 + 3 and _id(Vector3i(7, 2, 8)) != 0 and _id(Vector3i(9, 2, 8)) != 0
		and _edits == 1 and is_equal_approx(_steel(), s0 - 3.0), "%d cells, %d edits, %s" % [_count() - n0, _edits, _build.message])
	await _key(KEY_Z)
	_check("size: one undo takes it back", _count() == n0 and is_equal_approx(_steel(), s0), str(_count() - n0))

	_build.select(_build.palette().find(Blocks.TURRET))
	await _move(_top(Vector3i(12, 1, 12)))
	n0 = _count()
	await _click(_top(Vector3i(12, 1, 12)))
	_check("size: a module ignores it", _count() == n0 + 9 and _build.cursor_size_text() == "", "%d, %s" % [_count() - n0, _build.message])
	await _key(KEY_END)
	_check("End: size back to 1 x 1 x 1", _build.size_text() == "1 x 1 x 1", _build.size_text())


# --- rule 4, Enter and Delete --------------------------------------------------------------------

func _confirm_and_delete() -> void:
	await _fresh()
	await _move(_top(Vector3i(8, 1, 8)))
	var n0 := _count()
	await _key(KEY_RIGHT)
	_edits = 0
	await _key(KEY_ENTER)
	await _key(KEY_ENTER)
	await _key(KEY_KP_ENTER)
	_check("Enter: Right, Enter, Enter, Enter builds a row", _count() == n0 + 3 and _id(Vector3i(9, 2, 8)) != 0 and _id(Vector3i(10, 2, 8)) != 0
		and _id(Vector3i(11, 2, 8)) != 0 and _edits == 3, "%d, %s" % [_count() - n0, _build.message])
	_check("Enter: the ghost moved on", _at() == Vector3i(12, 2, 8), str(_at()))
	for i in 3:
		await _key(KEY_Z)
	_check("Enter: each block is one undo step", _count() == n0, str(_count() - n0))

	await _fresh()
	await _move(_top(Vector3i(8, 1, 8)))
	await _key(KEY_ENTER)
	await _key(KEY_ENTER)
	_check("Enter: from the mouse ghost it goes on along the face normal", _id(Vector3i(8, 2, 8)) != 0 and _id(Vector3i(8, 3, 8)) != 0 and _at() == Vector3i(8, 4, 8), str(_at()))
	await _key(KEY_ESCAPE)
	await _move(_top(Vector3i(14, 1, 8)))
	for i in 2:
		await _key(KEY_RIGHT, true)
	await _key(KEY_RIGHT)
	await _key(KEY_ENTER)
	_check("Enter: a sized block moves on by its own size", _at() == Vector3i(18, 2, 8), str(_at()))

	await _fresh()
	await _move(_top(Vector3i(8, 1, 8)))
	n0 = _count()
	await _key(KEY_DELETE)
	_check("Delete: removes the block under the cursor", _count() == n0 - 1 and _id(Vector3i(8, 1, 8)) == 0, _build.message)
	await _key(KEY_Z)
	_check("Delete: undo", _count() == n0 and _id(Vector3i(8, 1, 8)) != 0)
	await _move(_top(Vector3i(8, 1, 8)) + Vector2(1, 0))
	await _key(KEY_RIGHT)
	await _key(KEY_PAGEDOWN)
	await _key(KEY_DELETE)
	_check("Delete: removes the block at the stepped cell, not under the cursor", _count() == n0 - 1 and _id(Vector3i(9, 1, 8)) == 0 and _id(Vector3i(8, 1, 8)) != 0, _build.message)
	await _key(KEY_DELETE)
	_check("Delete: an empty stepped cell removes nothing", _count() == n0 - 1 and _build.message == "No block there", _build.message)
	await _key(KEY_Z)
	_check("Delete: undo of the stepped removal", _count() == n0)


# --- rule 7: axis locks --------------------------------------------------------------------------

func _locks() -> void:
	await _fresh()
	await _move(_top(Vector3i(8, 1, 8)))
	await _key(KEY_PAGEUP, false, true)
	_check("lock: Alt+PageUp locks y", not _build.axis_free(1) and _build.axis_free(0) and _build.axis_free(2) and not _build.stepper.stepped)
	await _move(_mid(Vector3i(12, 2, 12)))
	_check("lock: the mouse ghost stays in the plane", _at() == Vector3i(12, 2, 12), str(_at()))
	var n0 := _count()
	await _click(_mid(Vector3i(12, 2, 12)))
	_check("lock: a click builds there", _count() == n0 + 1 and _id(Vector3i(12, 2, 12)) != 0, _build.message)
	await _move(_mid(Vector3i(12, 2, 12)) + Vector2(1, 0))
	_check("lock: with a block under the cursor the ghost stays at the locked height", _at().y == 2, str(_at()))
	await _key(KEY_PAGEUP)
	_check("lock: a step along it does nothing and names the axis", _at().y == 2 and _build.message == "Y axis is locked", "%s %s" % [_at(), _build.message])
	await _key(KEY_ESCAPE)
	await _key(KEY_PAGEDOWN, false, true)
	_check("lock: Alt+the other key frees it", _build.axis_free(1))

	await _move(_top(Vector3i(8, 1, 8)))
	await _key(KEY_PAGEUP, false, true)
	await _key(KEY_UP, false, true)
	await _move(_mid(Vector3i(13, 2, 14)))
	_check("lock: one free axis, a line", _at() == Vector3i(13, 2, 8), str(_at()))
	await _key(KEY_RIGHT, false, true)
	var held := _at()
	await _move(_mid(Vector3i(6, 2, 6)))
	_check("lock: all three, the ghost stands still", _at() == held, "%s %s" % [_at(), held])
	_build.toggle_axis_lock(0)
	_check("lock: toggle_axis_lock is the panel's switch", _build.axis_free(0))
	await _key(KEY_END)
	_check("End: all axes free", _build.axis_free(0) and _build.axis_free(1) and _build.axis_free(2))


# --- rule 6: match face --------------------------------------------------------------------------

func _match_face() -> void:
	await _fresh()
	var pad: Array[Vector3i] = []
	for x in range(8, 11):
		for z in range(8, 11):
			pad.append(Vector3i(x, 2, z))
	_set_blocks(pad)
	await _move(_top(Vector3i(9, 2, 9)))
	await _key(KEY_X)
	_check("face: X switches it on", _build.match_face)
	await _frames(2)
	_check("face: the ghost covers the whole flat face", _build._ghost.shown == "cells" and _build._ghost.shown_ok and _build._shown_plan.cells.size() == 9, _build._ghost.shown)
	var plan := _build._shown_plan
	await _frames(5)
	_check("face: a still ghost keeps its plan", _build._shown_plan == plan)
	var n0 := _count()
	var s0 := _steel()
	_edits = 0
	await _click(_top(Vector3i(9, 2, 9)))
	_check("face: one click adds a full layer, one edit", _count() == n0 + 9 and _edits == 1 and is_equal_approx(_steel(), s0 - 9.0), "%d %d %s" % [_count() - n0, _edits, _build.message])
	await _key(KEY_Z)
	_check("face: one undo step", _count() == n0 and is_equal_approx(_steel(), s0))
	await _key(KEY_PAGEUP, true)
	await _move(_top(Vector3i(9, 2, 9)) + Vector2(1, 0))
	_check("face: the size on the normal axis is the depth", _build._shown_plan.cells.size() == 18, str(_build._shown_plan.cells.size()))
	var cap := Tuning.g().build_max_cells
	Tuning.g().build_max_cells = 10
	await _click(_top(Vector3i(9, 2, 9)) + Vector2(2, 0))
	_check("face: over the cap it is red with the number and the limit", _count() == n0 and not _build._ghost.shown_ok
		and _build.ghost_reason == "Too many cells: more than 10 (limit 10)" and _build.message == _build.ghost_reason, "%s | %s" % [_build.ghost_reason, _build.message])
	Tuning.g().build_max_cells = cap
	_stock(2.0)
	await _frames(2)
	_check("face: storage that runs low turns the ghost red", _build.ghost_reason.ends_with("Steel missing") and not _build._ghost.shown_ok, _build.ghost_reason)
	_stock(3000.0)
	await _frames(2)
	_check("face: and green again", _build.ghost_reason == "" and _build._ghost.shown_ok, _build.ghost_reason)
	await _key(KEY_RIGHT)
	_check("face: off while the ghost is stepped", _build.match_face and _build._ghost.shown != "cells", _build._ghost.shown)
	await _key(KEY_END)
	_check("End: match face off", not _build.match_face)
	_build.toggle_match_face()
	_check("face: toggle_match_face is the panel's switch", _build.match_face)


# --- movable mirror planes -----------------------------------------------------------------------

func _planes() -> void:
	await _fresh()
	await _move(_top(Vector3i(10, 1, 8)))
	var vs := _station.voxel_size
	var home := _build._plane_metres(_station, 0)
	var cell_m := _station.origin_offset.x + 10.5 * vs
	await _key(KEY_M, true)
	_check("plane: Shift+M moves it to the ghost's cell and switches it on", is_equal_approx(_build._plane_metres(_station, 0), cell_m) and _build.mirror,
		"%f want %f" % [_build._plane_metres(_station, 0), cell_m])
	_check("plane: the mirror image follows", _build.mirror_cell(Vector3i(8, 2, 8)) == Vector3i(12, 2, 8), str(_build.mirror_cell(Vector3i(8, 2, 8))))
	await _key(KEY_M, true)
	_check("plane: again, to the cell's face nearest the CORE", is_equal_approx(_build._plane_metres(_station, 0), cell_m + 0.5 * vs), str(_build._plane_metres(_station, 0)))
	_check("plane: between cells", _build.mirror_cell(Vector3i(10, 2, 8)) == Vector3i(11, 2, 8), str(_build.mirror_cell(Vector3i(10, 2, 8))))
	await _key(KEY_M, true)
	_check("plane: again, back to the CORE", is_equal_approx(_build._plane_metres(_station, 0), home), str(_build._plane_metres(_station, 0)))
	await _key(KEY_M, true)
	var n0 := _count()
	await _move(_top(Vector3i(8, 1, 8)))
	await _click(_top(Vector3i(8, 1, 8)))
	_check("plane: building mirrors about the moved plane", _count() == n0 + 2 and _id(Vector3i(8, 2, 8)) != 0 and _id(Vector3i(12, 2, 8)) != 0, _build.message)
	await _key(KEY_M)
	_check("plane: M alone still switches it off", not _build.mirror)
	await _key(KEY_PERIOD, true)
	await _key(KEY_COMMA, true)
	_check("plane: Shift+period and Shift+comma move z and y", _build.mirror_axes() == 6 and is_equal_approx(_build._plane_metres(_station, 1), _station.origin_offset.y + 3.5 * vs),
		"%d %f" % [_build.mirror_axes(), _build._plane_metres(_station, 1)])
	var yard: Array[Vector3i] = [Vector3i(20, 2, 20)]
	_station.place_cells(yard, PackedByteArray([Blocks.SHIPYARD]), PackedByteArray([0]), PackedByteArray([0]))
	_build.set_target(_ship)
	await process_frame
	await _key(KEY_PERIOD, true)
	_check("plane: the ship moves only x", _build.mirror_axes() == 0 and _build.message.begins_with("The ship mirrors left-right only"), _build.message)


# --- rule 8: one plan ----------------------------------------------------------------------------

func _plan() -> void:
	await _fresh()
	await _key(KEY_G)
	_stock(10.0)
	await _move(_top(Vector3i(8, 1, 8)))
	await _button(_top(Vector3i(8, 1, 8)), MOUSE_BUTTON_LEFT, true)
	await _move(_mid(Vector3i(13, 2, 13)))
	_check("plan: an unaffordable drag is red with the reason", _build._ghost.shown == "box" and not _build._ghost.shown_ok and _build.ghost_reason.ends_with("Steel missing"), _build.ghost_reason)
	var n0 := _count()
	await _button(_mid(Vector3i(13, 2, 13)), MOUSE_BUTTON_LEFT, false)
	_check("plan: release says the same and builds nothing", _count() == n0 and _build.message.ends_with("Steel missing"), _build.message)

	_stock(3000.0)
	_set_blocks([Vector3i(8, 3, 8)] as Array[Vector3i])
	var p := BuildPlan.box(_build, Vector3i(8, 2, 8), Vector3i(10, 2, 10), Blocks.S_HULL)
	var s0 := _steel()
	n0 = _count()
	var built := _build.fill_box(Vector3i(8, 2, 8), Vector3i(10, 2, 10), Blocks.S_HULL)
	_check("plan: cells and price are what fill_box builds", p.refusal() == "" and built == p.cells.size() and built == 9
		and is_equal_approx(s0 - _steel(), p.cost[Economy.STEEL] as float), "%d %d %s" % [built, p.cells.size(), p.cost])
	var q := BuildPlan.box(_build, Vector3i(14, 2, 14), Vector3i(14, 4, 14), Blocks.S_HULL)
	_check("plan: cells above each other all connect", q.cells.size() == 3 and q.skipped == 0)
	_set_blocks([Vector3i(16, 2, 16)] as Array[Vector3i])
	_set_blocks([Vector3i(16, 3, 16)] as Array[Vector3i])
	var far := BuildPlan.box(_build, Vector3i(2, 2, 16), Vector3i(4, 2, 16), Blocks.S_HULL)
	_check("plan: the skipped count", far.cells.size() == 3 and far.skipped == 0, "%d %d" % [far.cells.size(), far.skipped])
	var isle := BuildPlan.box(_build, Vector3i(0, 4, 16), Vector3i(0, 4, 16), Blocks.S_HULL)
	_check("plan: an island is refused by the plan", isle.refusal() == "Not connected: 1 cells skipped", isle.refusal())


# --- rules 9 and 10 ------------------------------------------------------------------------------

func _camera_and_marks() -> void:
	await _fresh()
	await _move(_top(Vector3i(11, 1, 11)))
	await _key(KEY_RIGHT)
	_check("camera: a step inside the view does not move it", not _cam._goal_on and _cam.orbit_focus.is_equal_approx(_station.cell_center_world(Vector3i(11, 2, 11)) - _cam.orbit_centre()))
	_check("marks: three lines through the cell", _build._ghost.axes_shown and _build._ghost.axis_colour(0).is_equal_approx(BuildMode.PLANE_COLOURS[0])
		and _build._ghost.axis_colour(2).is_equal_approx(BuildMode.PLANE_COLOURS[2]))
	await _key(KEY_PAGEUP, false, true)
	_check("marks: a locked axis is grey", _build._ghost.axis_colour(1).is_equal_approx(BuildGhost.COL_LOCKED), str(_build._ghost.axis_colour(1)))
	_check("marks: no size text at 1 x 1 x 1", _build.cursor_size_text() == "")
	var dist := _cam.orbit_dist
	var view := root.get_visible_rect().size
	var i := 0
	var inside: Array[bool] = []  # where each step lands, seen from the view before it
	while not _cam._goal_on and i < 60:
		inside.append(Rect2(view * 0.1, view * 0.8).has_point(_cam.unproject_position(_station.cell_center_world(_at() + Vector3i(1, 0, 0)))))
		await _key(KEY_RIGHT)
		i += 1
	var w := _station.cell_center_world(_at())
	_check("camera: leaving the inner 80 percent glides to the ghost", _cam._goal_on and inside.size() > 1 and not inside[inside.size() - 1]
		and inside.count(false) == 1, "%d steps %s" % [i, inside])
	await _frames(120)
	_check("camera: at the same distance", is_equal_approx(_cam.orbit_dist, dist) and (_cam.orbit_centre() + _cam.orbit_focus).distance_to(w) < 0.1,
		"%f %f" % [_cam.orbit_dist, dist])


# --- F1 to F5 ------------------------------------------------------------------------------------

func _faults() -> void:
	await _fresh()
	var p := _top(Vector3i(8, 1, 8))
	await _click(p)
	var n0 := _count()
	await _button(p, MOUSE_BUTTON_LEFT, true, true)
	await _button(p, MOUSE_BUTTON_LEFT, false)
	await process_frame
	_check("F1: a second quick click builds and does not move the view", _count() == n0 + 1 and not _cam._goal_on, "%d" % (_count() - n0))

	await _fresh()
	await _key(KEY_G)
	await _key(KEY_BRACKETRIGHT)
	await _move(_top(Vector3i(10, 1, 10)))
	await _hold(KEY_SHIFT, true)
	var bi := _build._ghost._boxes[0]
	_check("F2: with Shift the box preview shows what is cleared", bi.visible and bi.global_position.distance_to(_station.cell_center_world(Vector3i(10, 1, 10)) - Vector3(0, 0.5, 0)) < 0.05,
		str(bi.global_position))
	await _hold(KEY_SHIFT, false)

	await _fresh()
	await _key(KEY_G)
	var cap := Tuning.g().build_max_cells
	Tuning.g().build_max_cells = 3
	await _move(_top(Vector3i(8, 1, 8)))
	await _hold(KEY_SHIFT, true)
	await _button(_top(Vector3i(8, 1, 8)), MOUSE_BUTTON_LEFT, true)
	await _move(_mid(Vector3i(10, 1, 10)))
	_check("F3: a clear over the cell cap is not red", _build.box_dragging() and _build._ghost.shown_ok and _build.ghost_reason == "", _build.ghost_reason)
	n0 = _count()
	await _button(_mid(Vector3i(10, 1, 10)), MOUSE_BUTTON_LEFT, false)
	await _hold(KEY_SHIFT, false)
	_check("F3: and it clears", _count() < n0, "%d %s" % [_count() - n0, _build.message])
	await _move(_top(Vector3i(14, 1, 14)))
	await _button(_top(Vector3i(14, 1, 14)), MOUSE_BUTTON_LEFT, true)
	await _move(_mid(Vector3i(16, 2, 16)))
	_check("F3: a fill over the cap is red with the reason", not _build._ghost.shown_ok and _build.ghost_reason == "Too many cells: 9 (limit 3)", _build.ghost_reason)
	await _button(_mid(Vector3i(16, 2, 16)), MOUSE_BUTTON_LEFT, false)
	_check("F3: the same as on release", _build.message == "Too many cells: 9 (limit 3)", _build.message)
	Tuning.g().build_max_cells = cap

	await _fresh()
	_build.place_module(Vector3i(8, 2, 8), Blocks.TURRET, 0)
	_build.place_module(Vector3i(32, 2, 8), Blocks.TURRET, 0)
	await _move(_top(Vector3i(8, 2, 8)))
	await _button(_top(Vector3i(8, 2, 8)), MOUSE_BUTTON_RIGHT, true)
	await _frames(2)
	_check("F4: the right button down outlines the whole module", _build._ghost.removal.size() == 9 and not _build._ghosts[0].visible and _build._ghost.shown == "",
		str(_build._ghost.removal.size()))
	await _button(_top(Vector3i(8, 2, 8)), MOUSE_BUTTON_RIGHT, false)
	await _frames(2)
	_check("F4: released, the module goes and the outline with it", _build._ghost.removal.is_empty() and _id(Vector3i(8, 2, 8)) == 0)
	_build.place_module(Vector3i(8, 2, 8), Blocks.TURRET, 0)
	await _key(KEY_M)
	await _move(_top(Vector3i(8, 2, 8)))
	await _button(_top(Vector3i(8, 2, 8)), MOUSE_BUTTON_RIGHT, true)
	await _frames(2)
	_check("F4: with the mirror image", _build._ghost.removal.size() == 18, str(_build._ghost.removal.size()))
	await _button(_top(Vector3i(8, 2, 8)), MOUSE_BUTTON_RIGHT, false)

	await _fresh()
	await _move(_top(Vector3i(8, 1, 8)))
	await _button(_top(Vector3i(8, 1, 8)), MOUSE_BUTTON_LEFT, true)
	n0 = _count()
	_edits = 0
	await _frames(8)
	_check("F5: holding still adds nothing", _count() == n0, str(_count() - n0))
	await _move(_mid(Vector3i(14, 2, 8)))
	await _frames(8)
	var line := true
	for x in range(8, 15):
		line = line and _id(Vector3i(x, 2, 8)) != 0
	_check("F5: a fast drag leaves no holes, one batch", line and _count() == n0 + 6 and _edits == 1, "%d cells, %d edits, %s" % [_count() - n0, _edits, _build.message])
	await _move(_mid(Vector3i(14, 2, 12)))
	await _button(_mid(Vector3i(14, 2, 12)), MOUSE_BUTTON_LEFT, false)
	_check("F5: the last stretch is built at release", _id(Vector3i(14, 2, 12)) != 0 and _id(Vector3i(14, 2, 10)) != 0, "%d" % (_count() - n0))
	await _key(KEY_Z)
	_check("F5: a stretch is one undo step", _id(Vector3i(14, 2, 10)) == 0 and _id(Vector3i(14, 2, 8)) != 0)

	# A slanted drag over a gap: placing needs a face, so the corner steps are filled in.
	await _fresh()
	_set_blocks([Vector3i(8, 2, 8)] as Array[Vector3i])
	await _move(_top(Vector3i(8, 2, 8)))
	await _button(_top(Vector3i(8, 2, 8)), MOUSE_BUTTON_LEFT, true)
	n0 = _count()
	await _move(_mid(Vector3i(14, 3, 11)))
	await _frames(8)
	await _button(_mid(Vector3i(14, 3, 11)), MOUSE_BUTTON_LEFT, false)
	var seen: Array[Vector3i] = [Vector3i(8, 3, 8)]
	for c in seen:
		for d: Vector3i in [Vector3i(1, 0, 0), Vector3i(-1, 0, 0), Vector3i(0, 0, 1), Vector3i(0, 0, -1)]:
			if _id(c + d) != 0 and not seen.has(c + d):
				seen.append(c + d)
	_check("F5: a slanted drag over a gap leaves no holes", seen.has(Vector3i(14, 3, 11)) and _count() == n0 + 9, "%d cells, %s" % [_count() - n0, _build.message])

	await _key(KEY_K)
	await _key(KEY_N)
	var g := _station.grid
	await _move(_top(Vector3i(8, 1, 12)))
	await _button(_top(Vector3i(8, 1, 12)), MOUSE_BUTTON_LEFT, true)
	_edits = 0
	await _move(_top(Vector3i(13, 1, 12)))
	await _frames(8)
	await _button(_top(Vector3i(13, 1, 12)), MOUSE_BUTTON_LEFT, false)
	var painted := true
	for x in range(8, 14):
		painted = painted and g.paint[g.index(x, 1, 12)] == 1
	_check("F5: a fast paint drag leaves no holes", painted, _build.message)


# --- typing --------------------------------------------------------------------------------------

func _typing() -> void:
	await _fresh()
	await _move(_top(Vector3i(8, 1, 8)))
	var line := LineEdit.new()
	_holder.add_child(line)
	line.grab_focus()
	await process_frame
	var n0 := _count()
	await _key(KEY_X)
	await _key(KEY_RIGHT)
	await _key(KEY_RIGHT, true)
	await _key(KEY_DELETE)
	await _key(KEY_ENTER)
	await _key(KEY_M, true)
	_check("typing: no hotkey acts in a text field", not _build.match_face and not _build.stepper.stepped and _build.size_text() == "1 x 1 x 1"
		and _count() == n0 and not _build.mirror)
	line.release_focus()


func _set_block(c: Vector3i, id: int) -> void:
	var one := PackedByteArray([id])
	var zero := PackedByteArray([0])
	_station.place_cells([c] as Array[Vector3i], one, zero, zero)


# --- the panel's switches ------------------------------------------------------------------------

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
	await _move(_top(Vector3i(8, 1, 8)))
	await _frames(3)
	var n0 := _count()
	for a in 3:
		_check("panel: the Move %s switch locks the axis" % "XYZ"[a], await _switch(panel, "lock", a) and not _build.axis_free(a))
		await _switch(panel, "lock", a)
		_check("panel: and frees it again (%s)" % "XYZ"[a], _build.axis_free(a))
	await _move(_top(Vector3i(8, 1, 8)))
	await _frames(12)
	await _switch(panel, "lock", 0)
	await _move(_top(Vector3i(13, 1, 10)))
	_check("panel: a lock by click keeps the cell aimed at, not the one behind the panel", _at().x == 8, str(_at()))
	await _switch(panel, "lock", 0)
	for a in 3:
		await _switch(panel, "mirror", a)
	_check("panel: the Mirror switches turn the three planes on", _build.mirror_axes() == 7, str(_build.mirror_axes()))
	await _switch(panel, "mirror", 1)
	_check("panel: and one off again", _build.mirror_axes() == 5, str(_build.mirror_axes()))
	await _switch(panel, "face", 0)
	_check("panel: Match face by click", _build.match_face)
	await _switch(panel, "face", 0)
	_check("panel: clicks on the switches never build", not _build.match_face and _count() == n0, str(_count() - n0))
	await _move(_top(Vector3i(8, 1, 8)))
	_check("panel: no cursor text for one free block", panel.cursor_lines().is_empty(), str(panel.cursor_lines()))
	await _key(KEY_RIGHT, true)
	_build.message_t = 0.0  # while the message says the size, the cursor does not
	_check("panel: the size is written at the cursor", panel.cursor_lines() == ["2 x 1 x 1"], str(panel.cursor_lines()))

	_set_block(Vector3i(30, 2, 30), Blocks.SHIPYARD)
	_build.set_target(_ship)
	await _frames(3)
	var mirrors := panel._hits.filter(func(h: Dictionary) -> bool: return (h["kind"] as String) == "mirror")
	_check("panel: the ship shows only the X mirror", mirrors.size() == 1, str(mirrors.size()))

	# Fits: every group of station and ship, with a full storage and the longest tool, at both screen sizes.
	for item: String in Economy.ITEMS:
		_station.storage[item] = 8888.0
	_build.clipboard = VoxelClip.new()
	for view: Vector2 in [Vector2(1920, 1080), Vector2(1280, 720)]:
		for body: VoxelBody in [_station, _ship]:
			_build.set_target(body)
			var worst := 0.0
			for g in _build.groups().size():
				_build.group_idx = g
				for t: int in [BuildMode.Tool.PLACE, BuildMode.Tool.PASTE]:
					_build.tool = t
					panel.size = view
					panel._k = 1.0
					worst = maxf(worst, BuildPanel.TOP + panel._fit_form(view.x - BuildPanel.WIDTH - BuildPanel.MARGIN))
			_check("panel: fits %s (%s)" % [view, "ship" if body == _ship else "station"], worst <= view.y, "bottom at %d" % roundi(worst))
	_build.tool = BuildMode.Tool.PLACE
	_check("panel: the long price goes under the name",
		not panel.price_beside_name("Large shield generator", Economy.cost_text(Economy.cost_of(Blocks.SHIELD_L)), 1.0)
		and panel.price_beside_name("Hull", Economy.cost_text(Economy.cost_of(Blocks.HULL)), 1.0))
	var widest := 0.0
	for line: String in BuildPanel.HELP + BuildPanel.HELP_SHORT + BuildPanel.HELP_TIGHT:
		widest = maxf(widest, ThemeDB.fallback_font.get_string_size(InputSetup.expand(line), HORIZONTAL_ALIGNMENT_LEFT, -1, 13).x)
	_check("panel: every help line fits", widest <= BuildPanel.WIDTH - 2.0 * BuildPanel.PAD, str(widest))


# --- review findings -----------------------------------------------------------------------------

## The pointer travels from `from` to `to` in `n` motion events, one per frame, as a hand moves a mouse.
func _glide(from: Vector2, to: Vector2, n := 40) -> void:
	for i in range(1, n + 1):
		var mm := InputEventMouseMotion.new()
		mm.position = _win(from.lerp(to, float(i) / float(n)))
		mm.global_position = mm.position
		Input.parse_input_event(mm)
		await process_frame


func _switch_pos(panel: BuildPanel, kind: String, arg: int) -> Vector2:
	for h: Dictionary in panel._hits:
		if (h["kind"] as String) == kind and (h["arg"] as int) == arg:
			return (h["rect"] as Rect2).get_center()
	return Vector2.ZERO


func _with_panel() -> BuildPanel:
	await _fresh()
	var panel := BuildPanel.new()
	panel.build = _build
	_holder.add_child(panel)
	await _frames(3)
	return panel


func _press(p: Vector2) -> void:
	await _button(p, MOUSE_BUTTON_LEFT, true)
	await _button(p, MOUSE_BUTTON_LEFT, false)
	await _frames(2)


## The x the locked ghost keeps: looked up with the pointer far away from where it was aimed.
func _locked_x() -> int:
	await _move(_top(Vector3i(17, 1, 15)))
	await _frames(2)
	return _at().x


func _panel_aim() -> void:
	for x: int in [8, 13, 11]:
		var panel := await _with_panel()
		var aim := _top(Vector3i(x, 1, 10))
		await _move(aim)
		await _frames(12)
		var to := _switch_pos(panel, "lock", 0)
		await _glide(aim, to)
		await _press(to)
		var got := await _locked_x()
		_check("panel: the pointer's way to the switch does not move the lock (x = %d)" % x, not _build.axis_free(0) and got == x, "locked at %d" % got)

	var panel := await _with_panel()
	var aim := _top(Vector3i(8, 1, 10))
	await _move(aim)
	for i in 3:
		await _key(KEY_RIGHT)
	var to := _switch_pos(panel, "lock", 0)
	await _glide(aim, to)
	await _press(to)
	var got := await _locked_x()
	_check("panel: a stepped ghost can be locked from the panel", not _build.axis_free(0) and got == 11, "locked at %d" % got)


func _pick_across_growth() -> void:
	await _fresh()
	await _move(_top(Vector3i(15, 1, 15)))
	var p := _top(Vector3i(15, 1, 15))
	var pressed := _station.cell_center_world(Vector3i(15, 1, 15))
	var other := _station.cell_center_world(Vector3i(7, 1, 15))
	var strip: Array[Vector3i] = []
	for x in 4:
		strip.append(Vector3i(x, 1, 11))
	_set_blocks(strip)
	await _move(_top(Vector3i(4, 1, 11)))
	for i in 5:
		await _key(KEY_LEFT)
	await _key(KEY_PAGEDOWN)
	await _frames(120)
	p = _cam.unproject_position(pressed + Vector3(0, 0.5, 0))
	var sx := _station.grid.sx
	await _button(p, MOUSE_BUTTON_RIGHT, true)
	await _key(KEY_ENTER)
	await _button(p, MOUSE_BUTTON_RIGHT, false)
	await _frames(2)
	var a := BuildCursor.metres_to_cell(_station, _station.to_local(pressed))
	var b := BuildCursor.metres_to_cell(_station, _station.to_local(other))
	_check("remove: setup, Enter with the right button down grew the grid", _station.grid.sx > sx, "%d %s" % [_station.grid.sx, _build.message])
	_check("remove: the release takes the pressed block after the grid grew", _id(a) == 0 and _id(b) != 0, "%d %d" % [_id(a), _id(b)])


func _plan_after_damage() -> void:
	await _fresh()
	var pad: Array[Vector3i] = []
	for x in range(8, 11):
		for z in range(8, 11):
			pad.append(Vector3i(x, 2, z))
	_set_blocks(pad)
	await _move(_top(Vector3i(9, 2, 9)))
	await _key(KEY_X)
	await _frames(2)
	var g := _station.grid
	_station.drop_cells(PackedInt32Array([g.index(8, 2, 8)]))
	for i in 6:
		await physics_frame
	await _frames(2)
	_check("plan: a destroyed block leaves the preview without a mouse move", _build._shown_plan != null and _build._shown_plan.cells.size() == 8,
		str(_build._shown_plan.cells.size() if _build._shown_plan != null else -1))


func _face_and_locks() -> void:
	var panel := await _with_panel()
	await _move(_top(Vector3i(8, 1, 8)))
	await _key(KEY_X)
	_check("face: setup, the panel says it is on", _build.face_paused() == "" and panel.face_text().ends_with("Match face"), panel.face_text())
	await _key(KEY_PAGEUP, false, true)
	_check("face: a locked axis pauses it, and the game says so", _build.match_face and _build.face_paused() == "axis locked"
		and _build.message == "Y axis locked, match face paused" and panel.face_text().ends_with("Face paused"), "%s | %s" % [_build.message, panel.face_text()])
	await _key(KEY_X)
	await _key(KEY_X)
	_check("face: switching it on under a lock says why it waits", _build.message == "Match face on (paused: axis locked)", _build.message)
	await _key(KEY_PAGEDOWN, false, true)
	_check("face: free again, it works again", _build.face_paused() == "" and panel.face_text().ends_with("Match face"), panel.face_text())
	await _key(KEY_RIGHT)
	_check("face: paused while the ghost is stepped", _build.face_paused() == "ghost stepped" and panel.face_text().ends_with("Face paused"), _build.face_paused())


func _face_plan_reuse() -> void:
	await _fresh()
	var pad: Array[Vector3i] = []
	for x in range(8, 11):
		for z in range(8, 11):
			pad.append(Vector3i(x, 2, z))
	_set_blocks(pad)
	await _move(_top(Vector3i(9, 2, 9)))
	await _key(KEY_X)
	await _frames(2)
	var plan := _build._shown_plan
	await _move(_top(Vector3i(8, 2, 10)))
	_check("face: another cell of the same face keeps the plan", _at() == Vector3i(8, 3, 10) and _build._shown_plan == plan, str(_at()))
	await _move(_top(Vector3i(14, 1, 14)))
	_check("face: another face gets its own", _build._shown_plan != plan and _build._shown_plan.cells.size() > 9, str(_build._shown_plan.cells.size()))
	await _move(_top(Vector3i(9, 2, 9)))
	plan = _build._shown_plan
	_set_blocks([Vector3i(11, 2, 9)] as Array[Vector3i])
	await _move(_top(Vector3i(8, 2, 8)))
	_check("face: an edit makes a new one", _build._shown_plan != plan and _build._shown_plan.cells.size() == 10, str(_build._shown_plan.cells.size()))


func _stepped_into_block() -> void:
	await _fresh()
	await _move(_top(Vector3i(11, 1, 11)))
	await _key(KEY_RIGHT, true)
	await _key(KEY_RIGHT, true)
	await _key(KEY_PAGEDOWN)
	_check("F4: a sized ghost inside a block outlines what Delete takes", _at() == Vector3i(11, 1, 11) and _build._ghost.removal == [Vector3i(11, 1, 11)],
		"%s %s" % [_at(), _build._ghost.removal])
	var n0 := _count()
	await _key(KEY_DELETE)
	_check("F4: and Delete takes just that", _count() == n0 - 1 and _id(Vector3i(11, 1, 11)) == 0, _build.message)

	await _fresh()
	await _move(_top(Vector3i(11, 1, 11)))
	await _key(KEY_PAGEUP, false, true)
	_check("Delete: setup, the locked ghost is over an empty cell", _at() == Vector3i(11, 2, 11), str(_at()))
	_check("Delete: the block under the cursor is outlined", _build._hover_lines.visible
		and _build._hover_lines.global_position.distance_to(_station.cell_center_world(Vector3i(11, 1, 11))) < 0.05, str(_build._hover_lines.global_position))


func _keys_under_modal() -> void:
	await _fresh()
	await _move(_top(Vector3i(8, 1, 8)))
	var screen := Node.new()
	_holder.add_child(screen)
	UiModal.open(screen)
	var n0 := _count()
	await _key(KEY_ENTER)
	await _key(KEY_DELETE)
	await _key(KEY_X)
	await _key(KEY_RIGHT)
	await _key(KEY_M)
	_check("modal: no build key acts behind an open screen", _count() == n0 and not _build.match_face and not _build.stepper.stepped and not _build.mirror,
		"%d blocks, %s" % [_count() - n0, _build.message])
	InputSetup.rebind("build_confirm", -MOUSE_BUTTON_XBUTTON2)
	await _thumb(MOUSE_BUTTON_XBUTTON2)
	_check("modal: nor one on a mouse button", _count() == n0, "%d blocks, %s" % [_count() - n0, _build.message])
	InputSetup.reset_bindings()
	UiModal.close(screen)
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	await _key(KEY_ENTER)
	_check("modal: closed, Enter builds again", _count() == n0 + 1, _build.message)


## Where the body's own up points on the screen: 0 = straight up, positive = clockwise (deg).
func _lean(b: VoxelBody) -> float:
	var up := _cam.global_basis.orthonormalized().inverse() * b.global_basis.y.normalized()
	return rad_to_deg(atan2(up.x, up.y))


func _wait(n: int) -> void:
	for i in n:
		await process_frame


## Q/E: the body rolls in the view, a module is turned instead, Shift rolls always, End puts the view upright.
func _roll() -> void:
	await _fresh()
	_cam.orbit_pitch = 0.0
	await _wait(3)
	await _hold(KEY_Q, true)
	await _wait(25)
	await _hold(KEY_Q, false)
	var q := _lean(_station)
	_check("roll: Q held turns the body anticlockwise", q < -20.0 and q > -80.0, "%.1f deg" % q)
	await _wait(10)
	_check("roll: it stays when the key is up", absf(_lean(_station) - q) < 0.1, "%.1f deg" % _lean(_station))
	await _hold(KEY_E, true)
	await _wait(55)
	await _hold(KEY_E, false)
	_check("roll: E turns it clockwise", _lean(_station) > 20.0, "%.1f deg" % _lean(_station))
	await _key(KEY_END)
	await _wait(90)
	_check("roll: End puts the view upright", absf(_lean(_station)) < 0.5, "%.1f deg" % _lean(_station))

	_cam.orbit_yaw = PI
	await _wait(3)
	await _hold(KEY_E, true)
	await _wait(25)
	await _hold(KEY_E, false)
	_check("roll: E is clockwise on the screen from the front as well", _lean(_station) > 20.0, "%.1f deg" % _lean(_station))
	await _key(KEY_END)
	await _wait(90)

	await _key(KEY_0)
	await _key(KEY_0)
	await _key(KEY_1 + _build._group_ids(2).find(Blocks.TURRET))
	var yaw0 := _build.yaw
	await _hold(KEY_Q, true)
	await _wait(20)
	await _hold(KEY_Q, false)
	_check("roll: with a module in hand Q turns the module by a quarter and leaves the view", _build.yaw == posmod(yaw0 + 1, 4) and absf(_lean(_station)) < 0.5,
		"yaw %d -> %d, %.1f deg" % [yaw0, _build.yaw, _lean(_station)])
	Input.parse_input_event(_event(KEY_SHIFT, true, true))
	Input.parse_input_event(_event(KEY_Q, true, true))
	await _wait(25)
	Input.parse_input_event(_event(KEY_Q, false, true))
	Input.parse_input_event(_event(KEY_SHIFT, false))
	await _wait(2)
	_check("roll: Shift+Q rolls the view and leaves the module", _build.yaw == posmod(yaw0 + 1, 4) and _lean(_station) < -20.0,
		"yaw %d, %.1f deg" % [_build.yaw, _lean(_station)])

	# A ship that came to rest askew stands straight in the view.
	await _key(KEY_B)
	_ship.global_basis = Basis.from_euler(Vector3(0.7, 1.1, 2.3))
	await physics_frame
	await _key(KEY_B)
	await _key(KEY_TAB)
	await _wait(60)
	_check("roll: the ship is the target", _build.target == _ship)
	var side := _cam.global_basis.x.normalized().dot(_ship.global_basis.y.normalized())
	_check("roll: a ship at rest at an odd angle is upright in the view", absf(side) < 0.01 and _cam.global_basis.y.dot(_ship.global_basis.y) > 0.0, "%.3f" % side)
	await _key(KEY_B)


# --- build keys on a mouse button (the options screen allows it) ------------------------------------

func _thumb(idx: MouseButton, shift := false) -> void:
	for down: bool in [true, false]:
		var mb := InputEventMouseButton.new()
		mb.button_index = idx
		mb.pressed = down
		mb.shift_pressed = shift
		mb.position = _win(_top(Vector3i(11, 1, 11)))
		mb.global_position = mb.position
		Input.parse_input_event(mb)
		await process_frame


func _mouse_keys() -> void:
	await _fresh()
	await _move(_top(Vector3i(11, 1, 11)))
	InputSetup.rebind("build_colour_next", -MOUSE_BUTTON_XBUTTON1)
	var paint := _build.paint_idx
	await _thumb(MOUSE_BUTTON_XBUTTON1)
	var next := _build.paint_idx
	_check("thumb button: next colour", next != paint, "%d -> %d" % [paint, next])
	await _thumb(MOUSE_BUTTON_XBUTTON1, true)
	_check("thumb button: with Shift the colour before", _build.paint_idx == paint, "%d -> %d" % [next, _build.paint_idx])
	InputSetup.rebind("build_step_right", -MOUSE_BUTTON_XBUTTON1)
	InputSetup.rebind("build_colour_next", KEY_N)
	await _thumb(MOUSE_BUTTON_XBUTTON1)
	_check("thumb button: a step key moves the ghost", _build.stepper.stepped and _at() == Vector3i(12, 2, 11), str(_at()))
	InputSetup.rebind("build_confirm", -MOUSE_BUTTON_XBUTTON2)
	var n0 := _count()
	await _thumb(MOUSE_BUTTON_XBUTTON2)
	_check("thumb button: place at ghost", _count() == n0 + 1 and _id(Vector3i(12, 2, 11)) != 0, _build.message)
	InputSetup.reset_bindings()
	InputSetup.rebind("build_delete", -MOUSE_BUTTON_XBUTTON1)
	await _key(KEY_LEFT)   # the ghost had moved on past the new block
	await _thumb(MOUSE_BUTTON_XBUTTON1)
	_check("thumb button: remove at ghost", _count() == n0, "%d, %s" % [_count(), _build.message])
	InputSetup.reset_bindings()
