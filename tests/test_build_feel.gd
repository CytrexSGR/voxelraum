extends SceneTree
## The feel of building (docs/plan-look.md, lane F): the hologram in every case of the ghost, one `cells_changed` per edit
## path with the right cells, the budget of the handler, teardown and the switch back to the plain ghost.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_build_feel.gd

const Feel := preload("res://src/look/feel_params.gd")
const Weld := preload("res://src/fx/build/build_weld.gd")

var _failed := 0
var _holder: Node3D
var _station: Station
var _ship: Ship
var _build: BuildMode
var _cam: ShipCamera
var _main: Main
var _sfx: Sfx
var _feel: BuildFeel
## [kind, body, cells, ids] of every cells_changed since the last `_clear_events`.
var _events: Array[Array] = []
var _t0 := 0
var _times: Array[float] = []


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run()


func _run() -> void:
	InputSetup.install()
	Look.boot()
	Look.level = Look.Level.FULL
	_holder = Node3D.new()
	root.add_child(_holder)
	await process_frame
	await _fresh()
	await _hologram()
	await _glide()
	await _driven()
	await _paths()
	await _pieces()
	await _overtaken()
	await _remote()
	await _budget()
	await _teardown()
	await _switch()
	_main.free()
	print("DONE failed=%d" % _failed)
	quit(1 if _failed > 0 else 0)


## A 32 x 2 x 32 slab, the CORE in its top layer: the first free layer above is y = 2.
func _slab() -> Dictionary:
	var g := VoxelGrid.new(40, 12, 40)
	for x in range(4, 36):
		for z in range(4, 36):
			for y in 2:
				g.set_at(x, y, z, Blocks.S_HULL)
	g.set_at(20, 1, 20, Blocks.CORE)
	return {"grid": g, "voxel_size": 1.0}


## Station, ship, build mode (entered) and the feel, looking down on cell (11, 2, 11).
func _fresh() -> void:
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
	_sfx = Sfx.new()
	_holder.add_child(_sfx)
	_main = Main.new()   # never enters the tree: the feel only reads `build` and `sfx`
	_main.build = _build
	_main.sfx = _sfx
	_build.cells_changed.connect(_before_feel)
	_feel = _new_feel()
	_build.cells_changed.connect(_after_feel)
	_stock()
	await _frames(2)
	_check("setup: build mode entered", _build.enter(), _build.message)
	await _view()


## Down on the deck, cell (11, 2, 11) in the middle.
func _view() -> void:
	_cam.orbit_pitch = 1.35
	_cam.orbit_yaw = 0.0
	_cam.orbit_dist = 32.0
	_cam.orbit_focus_on(_station.cell_center_world(Vector3i(11, 2, 11)), 32.0)
	await _frames(84)
	_cam._fov_now = Tuning.g().fov
	await _frames(4)


func _new_feel() -> BuildFeel:
	var f := BuildFeel.new()
	_holder.add_child(f)
	f.setup(_main)
	return f


func _stock() -> void:
	for item: String in Economy.ITEMS:
		_station.storage[item] = 1.0e7


func _frames(n: int) -> void:
	for i in n:
		await process_frame


func _before_feel(_k: String, _b: VoxelBody, _l: PackedVector3Array, _i: PackedByteArray) -> void:
	_t0 = Time.get_ticks_usec()


func _after_feel(kind: String, body: VoxelBody, local: PackedVector3Array, ids: PackedByteArray) -> void:
	_times.append(float(Time.get_ticks_usec() - _t0) / 1000.0)
	var cells: Array[Vector3i] = []
	for p in local:
		cells.append(Vector3i(((p - body.origin_offset) / body.voxel_size).floor()))
	_events.append([kind, body, cells, ids])


## The tints of every hologram surface `ghost` shows right now.
func _tints(ghost: BuildGhost) -> Array[Color]:
	var out: Array[Color] = []
	for n: Node in ghost.get_children():
		var mi := n as MeshInstance3D
		if mi != null and mi.visible and mi.material_override is ShaderMaterial:
			out.append((mi.material_override as ShaderMaterial).get_shader_parameter("tint") as Color)
	return out


func _all_tinted(ghost: BuildGhost, tint: Color, count: int) -> bool:
	var got := _tints(ghost)
	return got.size() == count and got.all(func(c: Color) -> bool: return c.is_equal_approx(tint))


## Every mesh `ghost` shows has its three axes on those of `hull`, whatever its size.
func _along(ghost: BuildGhost, hull: Basis) -> bool:
	for n: Node in ghost.get_children():
		var mi := n as MeshInstance3D
		if mi == null or not mi.visible:
			continue
		for a in 3:
			if not mi.global_basis[a].normalized().is_equal_approx(hull[a].normalized()):
				return false
	return true


func _label(ghost: BuildGhost) -> String:
	for n: Node in ghost.get_children():
		if n is Label3D and (n as Label3D).visible:
			return (n as Label3D).text
	return ""


func _shown_meshes(ghost: BuildGhost) -> int:
	return ghost.find_children("*", "MeshInstance3D", false, false).filter(func(n: Node) -> bool: return (n as MeshInstance3D).visible).size()


## Every case of the hologram, on a ghost of its own (the build mode redraws its own every frame).
func _hologram() -> void:
	var g := BuildGhost.new()
	_holder.add_child(g)
	await _frames(2)
	var c := Vector3i(8, 2, 8)

	g.show_block(_station, c, true, 0, Blocks.S_HULL)
	_check("block: blue hologram", g.cubes[0].visible and _all_tinted(g, Feel.GHOST_OK, 1), str(_tints(g)))
	_check("block: brackets, no wire cube", _shown_meshes(g) == 2 and not g.cube_lines[0].visible, "%d meshes" % _shown_meshes(g))
	g.show_block(_station, c, false, 0, Blocks.S_HULL)
	_check("block: red when refused", _all_tinted(g, Feel.GHOST_BAD, 1), str(_tints(g)))
	g.hide_all()
	g.show_block(_station, c, true, 0, Blocks.S_HULL)
	g.show_block(_station, c + Vector3i(4, 0, 0), true, 1, Blocks.S_HULL)
	_check("mirror: every image is a hologram", g.cubes[1].visible and _all_tinted(g, Feel.GHOST_OK, 2), str(_tints(g)))

	g.hide_all()
	g.show_box(_station, c, c + Vector3i(4, 1, 2), true)
	_check("box: hologram with its size", g.shown == "box" and _all_tinted(g, Feel.GHOST_OK, 1) and _label(g) == "5 x 2 x 3  =  30",
		"%s %s '%s'" % [g.shown, _tints(g), _label(g)])
	g.show_box(_station, c, c + Vector3i(4, 1, 2), true, 0, true)
	_check("box clear: orange", _all_tinted(g, Feel.GHOST_CLEAR, 1), str(_tints(g)))
	g.show_box(_station, c, c, true)
	_check("box of one cell: no label", _label(g) == "", _label(g))
	var straight := _station.global_transform
	_station.global_transform = Transform3D(Basis.from_euler(Vector3(0.4, 0.7, 0.2)), straight.origin)
	g.show_box(_station, c, c + Vector3i(4, 1, 2), true)
	_check("box on a turned hull: its sides run along the hull", _along(g, _station.global_basis), "skewed")
	_station.global_transform = straight

	g.hide_all()
	var clip := VoxelClip.from_region(_station.grid, Vector3i(20, 0, 20), Vector3i(22, 1, 21))
	g.show_clip(_station, clip, c, true)
	_check("paste: blue", g.shown == "clip" and not g.shown_partial and _all_tinted(g, Feel.GHOST_OK, 1), str(_tints(g)))
	g.show_clip(_station, clip, c, true, 0, true)
	_check("paste with parts left out: amber, thick frame", g.shown_partial and g.shown_frame and _all_tinted(g, Feel.GHOST_PARTIAL, 1), str(_tints(g)))
	g.show_clip(_station, clip, c, false)
	_check("paste refused: red, no frame", not g.shown_frame and _all_tinted(g, Feel.GHOST_BAD, 1), str(_tints(g)))

	g.hide_all()
	var cells: Array[Vector3i] = [c, c + Vector3i(1, 0, 0), c + Vector3i(1, 1, 0)]
	g.show_cells(_station, cells, true, 1)
	_check("cells (face plan): hologram with the count", g.shown == "cells" and _all_tinted(g, Feel.GHOST_OK, 1) and _label(g).ends_with("=  3"),
		"%s '%s'" % [_tints(g), _label(g)])

	g.hide_all()
	g.show_removal(_station, [Vector3i(8, 1, 8)] as Array[Vector3i])
	_check("removal: orange fill and outline", g.removal.size() == 1 and _all_tinted(g, Feel.GHOST_CLEAR, 1) and _shown_meshes(g) == 2, str(_tints(g)))
	g.hide_all()
	g.show_face(_station, Vector3i(8, 1, 8), Vector3i.UP, true)
	g.show_hover(_station, Vector3i(8, 1, 8))
	_check("face: marked, the block's wire outline is not", g.hover_face.visible and g.hover_face.material_override == null and not g.hover_lines.visible)
	g.show_under(_station, Vector3i(8, 1, 8))
	_check("delete target: its own outline", g.hover_lines.visible and g.hover_lines.global_position.distance_to(_station.cell_center_world(Vector3i(8, 1, 8))) < 0.01)
	var colours: Array[Color] = [Color.RED, Color.GREEN, Color.BLUE]
	g.show_axes(_station, c, colours)
	_check("axes: shown in their colours", g.axes_shown and g.axis_colour(1) == Color.GREEN)

	g.hide_all()
	_check("hide_all: nothing left", _shown_meshes(g) == 0 and _label(g) == "" and not g.axes_shown and g.drag_from == Vector3.INF)
	g.deny()
	g.show_block(_station, c, true, 0, Blocks.S_HULL)
	_check("deny: red for a moment", _all_tinted(g, Feel.GHOST_BAD, 1), str(_tints(g)))
	await _frames(int(Feel.DENY_TIME * 60.0) + 2)
	g.show_block(_station, c, true, 0, Blocks.S_HULL)
	_check("deny: blue again", _all_tinted(g, Feel.GHOST_OK, 1), str(_tints(g)))
	g.queue_free()


func _glide() -> void:
	var g := BuildGhost.new()
	_holder.add_child(g)
	await _frames(2)
	var c := Vector3i(8, 2, 8)
	g.show_block(_station, c, true, 0, Blocks.S_HULL)
	await process_frame
	g.show_block(_station, c + Vector3i.RIGHT, true, 0, Blocks.S_HULL)
	var to := _station.cell_center_world(c + Vector3i.RIGHT)
	var d := g.cubes[0].global_position.distance_to(to)
	_check("glide: on the way after one frame", d > 0.05 and d < 0.6, "%.2f cells behind" % d)
	for i in 3:
		await process_frame
		g.show_block(_station, c + Vector3i.RIGHT, true, 0, Blocks.S_HULL)
	d = g.cubes[0].global_position.distance_to(to)
	_check("glide: arrived after about 60 ms", d < 0.06, "%.3f cells behind" % d)
	var worst := 0.0
	for k in 8:   # a step every frame
		await process_frame
		g.show_block(_station, c + Vector3i(2 + k, 0, 0), true, 0, Blocks.S_HULL)
		worst = maxf(worst, g.cubes[0].global_position.distance_to(_station.cell_center_world(c + Vector3i(2 + k, 0, 0))))
	_check("glide: never more than a cell behind fast steps", worst < 1.0, "%.2f" % worst)
	g.show_block(_station, c + Vector3i(0, 0, 12), true, 0, Blocks.S_HULL)
	_check("glide: a far jump does not slide", g.cubes[0].global_position.distance_to(_station.cell_center_world(c + Vector3i(0, 0, 12))) < 0.01)
	g.queue_free()


func _key(k: Key, shift := false) -> void:
	for pressed: bool in [true, false]:
		var ev := InputEventKey.new()
		ev.physical_keycode = k
		ev.keycode = k
		ev.pressed = pressed
		ev.shift_pressed = shift
		Input.parse_input_event(ev)
		await process_frame


func _aim(c: Vector3i) -> void:
	_build.cursor = _cam.unproject_position(_station.cell_center_world(c) + Vector3.UP * 0.5)
	await _frames(3)


## Through the build mode itself: aimed block, sized block, removal of what Delete takes.
func _driven() -> void:
	var ghost := _build.ghost()
	_build.select(_build.palette().find(Blocks.S_HULL))
	await _aim(Vector3i(11, 1, 11))
	_check("aimed: the build mode shows the hologram", ghost.cubes[0].visible and ghost.cubes[0].material_override is ShaderMaterial,
		"%s %s" % [_build.pick_info.get("place"), _build.ghost_reason])
	_clear_events()
	await _key(KEY_RIGHT, true)
	await _key(KEY_RIGHT, true)
	await _frames(3)
	_check("sized: hologram with its size", ghost.shown == "box" and _label(ghost) == "3 x 1 x 1  =  3", "%s '%s'" % [ghost.shown, _label(ghost)])
	await _key(KEY_ENTER)
	_one("sized: Enter places the three cells once", "place", [Vector3i(10, 2, 11), Vector3i(11, 2, 11), Vector3i(12, 2, 11)])
	_build.stepper.reset()
	_build.stepper.leave()
	await _aim(Vector3i(14, 1, 11))
	await _key(KEY_ENTER)
	_check("quick clicks: the ghost is there for the next one", ghost.shown != "" or ghost.cubes[0].visible)
	_clear_events()
	await _frames(90)


func _clear_events() -> void:
	_events.clear()


func _welds_on(body: Node) -> int:
	return body.get_children().filter(func(n: Node) -> bool: return n is Weld and not n.is_queued_for_deletion()).size()


## Exactly one cells_changed of `kind` with `want` cells (any order), and one light over it on the target.
func _one(name: String, kind: String, want: Array[Vector3i]) -> void:
	var ok := _events.size() == 1
	var got: Array[Vector3i] = []
	if ok:
		got = _events[0][2]
		var a := got.duplicate()
		var b := want.duplicate()
		a.sort()
		b.sort()
		ok = _events[0][0] == kind and a == b and _welds_on(_events[0][1] as VoxelBody) >= 1
	_check(name, ok, "%d events, %s %s; %s" % [_events.size(), "" if _events.is_empty() else str(_events[0][0]), str(got).left(120), _build.message])
	_clear_events()


func _box(a: Vector3i, b: Vector3i) -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	for x in range(a.x, b.x + 1):
		for y in range(a.y, b.y + 1):
			for z in range(a.z, b.z + 1):
				out.append(Vector3i(x, y, z))
	return out


func _paths() -> void:
	_build.set_tool(BuildMode.Tool.PLACE)
	_build.cursor = Vector2.ZERO
	await _frames(3)
	_build.select(_build.palette().find(Blocks.S_HULL))
	_clear_events()
	var c := Vector3i(8, 2, 8)

	_build.place_at(c)
	_one("place", "place", [c])
	_build.remove_at(c)
	_one("remove", "remove", [c])
	_build.fill_box(Vector3i(6, 2, 6), Vector3i(10, 2, 6), Blocks.S_HULL)
	var row := _box(Vector3i(6, 2, 6), Vector3i(10, 2, 6))
	_one("row", "place", row)
	_build.cmd_undo("station")
	_one("undo", "remove", row)
	_build.cmd_redo("station")
	_one("redo", "place", row)
	var paint := 1
	while not _build.paint_usable(paint):
		paint += 1
	_build.set_paint(paint)
	_build.paint_cells(row)
	_check("paint: the colour comes along", _events.size() == 1 and (_events[0][3] as PackedByteArray)[0] == paint, str(_events.size()))
	_one("paint", "paint", row)
	_build.cmd_undo("station")
	_one("undo of paint", "paint", row)
	_build.clear_box(Vector3i(6, 2, 6), Vector3i(10, 2, 6))
	_one("clear", "remove", row)

	_build.fill_box(Vector3i(4, 2, 30), Vector3i(8, 4, 33), Blocks.S_HULL)
	_one("box fill", "place", _box(Vector3i(4, 2, 30), Vector3i(8, 4, 33)))

	var clip := VoxelClip.from_region(_station.grid, Vector3i(4, 2, 30), Vector3i(5, 2, 31))
	_build.paste_at(Vector3i(26, 2, 6), clip)
	_one("paste", "place", _box(Vector3i(26, 2, 6), Vector3i(27, 2, 7)))

	_build.place_module(Vector3i(20, 2, 8), Blocks.STORAGE, 0)
	_check("module: one event with all its cells", _events.size() == 1 and (_events[0][2] as Array).size() > 1,
		"%d events; %s" % [_events.size(), _build.message])
	_clear_events()

	_build.toggle_mirror()
	_build.place_at(Vector3i(14, 2, 14))
	_check("mirror: one event with the image", _events.size() == 1 and (_events[0][2] as Array).size() == 2
		and (_events[0][2] as Array).has(Vector3i(14, 2, 14)), "%s; %s" % [_events, _build.message])
	_build.toggle_mirror()
	_clear_events()
	_check("voice: the plain sounds are silenced while the feel is there", _build.edit_voice == _feel)
	await _frames(120)
	_check("lights: all gone again", _feel.welds.is_empty() and _welds_on(_station) == 0, "%d" % _welds_on(_station))


## The sound Sfx played last and its pitch.
func _heard() -> Array:
	var p := _sfx._pool_2d[posmod(_sfx._next_2d - 1, _sfx._pool_2d.size())]
	var names: Array = _sfx.streams.keys().filter(func(k: String) -> bool: return _sfx.streams[k] == p.stream)
	return ["" if names.is_empty() else str(names[0]), snappedf(p.pitch_scale, 0.01)]


func _sounded(name: String, pitch: float) -> bool:
	var heard := _heard()
	return str(heard[0]) == name and absf((heard[1] as float) - pitch) < 0.006


## The newest light on the station: the piece codes it was handed, one per block.
func _weld_codes(count: int) -> PackedByteArray:
	var w := _feel.welds[-1] as Weld
	var tex: Variant = (w.material_override as ShaderMaterial).get_shader_parameter("rots")
	return (tex as ImageTexture).get_image().get_data().slice(0, count) if tex is ImageTexture else PackedByteArray()


## A large piece lands and leaves as one: its light gets the codes, and it sounds like one block, not like a fill.
func _pieces() -> void:
	var shapes := Weld._shape_table().get_image()
	var first := shapes.get_pixel(Pieces.code(Vector3i.ZERO, 2), 0)
	var last := shapes.get_pixel(Pieces.code(Vector3i.ONE * 3, 4), 0)
	_check("pieces: the table gives each block's place from its piece's middle", first == Color(-0.5, -0.5, -0.5, 2.0)
		and last == Color(1.5, 1.5, 1.5, 4.0) and shapes.get_pixel(0, 0) == Color(0.0, 0.0, 0.0, 1.0), "%s %s" % [first, last])
	_build.set_piece(2)
	var low := Vector3i(24, 2, 22)
	var two := Pieces.codes(2)
	var none := PackedByteArray()
	none.resize(8)
	_clear_events()
	_build.fill_box(low, low + Vector3i.ONE, Blocks.S_HULL)
	_check("piece placed: the codes of its blocks", _build.changed_rots == two and _weld_codes(8) == two,
		"%s %s; %s" % [_build.changed_rots, _weld_codes(8), _build.message])
	_check("piece placed: sounds like one block", str(_heard()[0]) == "build_place" and _feel.sounds._queue.is_empty(),
		"%s, %d ticks" % [_heard(), _feel.sounds._queue.size()])
	var ring := _feel.bursts._rings[posmod(_feel.bursts._next_ring - 1, _feel.bursts._rings.size())]
	var foot := _station.cell_center_world(low) + Vector3(0.5, -0.44, 0.5)
	_check("piece placed: one ring under all of it", absf(ring.global_transform.basis.x.length() - 2.0) < 0.01
		and ring.global_position.distance_to(foot) < 0.02, "%.2f at %s" % [ring.global_transform.basis.x.length(), ring.global_position])
	_build.remove_at(low)
	_check("piece removed: leaves as one, sounds like one block", _weld_codes(8) == two and _sounded("build_remove", 1.15),
		"%s %s" % [_weld_codes(8), _heard()])
	_build.cmd_undo("station")
	_check("piece back by undo: one block again", _weld_codes(8) == two and str(_heard()[0]) == "build_place", "%s %s" % [_weld_codes(8), _heard()])
	_build.cmd_redo("station")
	_check("piece gone by redo: one block again", _weld_codes(8) == two and _sounded("build_remove", 1.15), str(_heard()))
	_build.cmd_undo("station")
	_build.remove_at(low + Vector3i.ONE, true)
	_check("one block cut out: it leaves by itself", _weld_codes(1) == PackedByteArray([0]) and _sounded("build_remove", 1.15),
		"%s %s; %s" % [_weld_codes(1), _heard(), _build.message])
	var paint := 0
	while not _build.paint_usable(paint) or paint == _station.grid.paint[_station.grid.index(low.x, low.y, low.z)]:
		paint += 1
	_build.set_paint(paint)
	_build.paint_cells([low] as Array[Vector3i])
	_check("cut piece painted: block by block", _weld_codes(7) == none.slice(1), str(_weld_codes(7)))
	_build.clear_box(low, low + Vector3i.ONE)
	_build.fill_box(low, low + Vector3i(3, 1, 1), Blocks.S_HULL)
	_check("two pieces: still single blocks to the ear", str(_heard()[0]) == "build_place" and _feel.sounds._queue.is_empty(),
		"%s; %s" % [_heard(), _build.message])
	_build.clear_box(low, low + Vector3i(3, 1, 1))
	_check("two pieces cleared: the sound of two", _sounded("build_remove", 1.0945), str(_heard()))
	_build.fill_box(low, low + Vector3i(3, 3, 3), Blocks.S_HULL)
	_check("eight pieces: a fill", str(_heard()[0]) == "build_fill" and not _feel.sounds._queue.is_empty(), "%s; %s" % [_heard(), _build.message])
	_build.clear_box(low, low + Vector3i(3, 3, 3))
	_build.set_piece(1)
	await _frames(120)
	_clear_events()


## Which of the waves on the station show blocks coming and which blocks leaving.
func _waves() -> String:
	var out: Array[String] = []
	for w: Node in _station.get_children():
		if w is Weld and not w.is_queued_for_deletion():
			out.append("gone" if ((w as Weld).material_override as ShaderMaterial).shader == Weld.DISSOLVE else "new")
	out.sort()
	return " ".join(out)


## A wave the next edit overtakes ends at once: no light over emptied cells, no old dust over a new block.
func _overtaken() -> void:
	var c := Vector3i(8, 2, 8)
	_build.place_at(c)
	_build.place_at(Vector3i(8, 2, 14))
	_build.remove_at(c)
	_check("overtaken: removing a fresh block ends its weld, not the one elsewhere", _waves() == "gone new", _waves())
	_build.place_at(c)
	_check("overtaken: a new block ends the dust on its cell", _waves() == "new new", _waves())
	_build.fill_box(Vector3i(6, 2, 18), Vector3i(12, 3, 22), Blocks.S_HULL)
	await _frames(2)
	_build.cmd_undo("station")
	_check("overtaken: undo of a box ends its weld and the ticks still to come", _waves() == "gone new new" and _feel.sounds._queue.is_empty(),
		"%s, %d ticks" % [_waves(), _feel.sounds._queue.size()])
	await _frames(120)
	_clear_events()


## A repair screen or an agent edits while nobody is building: the plain sounds voice it, the feel being there or not.
func _remote() -> void:
	_build.leave()
	_build.sfx = _sfx
	var cell: Array[Vector3i] = [Vector3i(8, 2, 8)]
	var voice := _sfx._next_2d
	var r := _build.cmd_remove("station", cell)
	_check("remote: an edit outside build mode is heard", r.ok and _sfx._next_2d != voice, "%s %s" % [r.ok, r.reason])
	_build.sfx = null
	_build.enter()
	await _frames(3)


func _budget() -> void:
	var a := Vector3i(4, 6, 4)
	var b := Vector3i(35, 9, 35)
	# The lowest layer of the box stands on pillars so the box is connected.
	_build.fill_box(Vector3i(4, 2, 4), Vector3i(4, 5, 4), Blocks.S_HULL)
	_times.clear()
	var placed := true
	for i in 6:
		_stock()
		_clear_events()
		_build.fill_box(a, b, Blocks.S_HULL)
		placed = placed and _events.size() == 1 and (_events[0][2] as Array).size() == 4096
		await _frames(3)
		_build.clear_box(a, b)
		await _frames(3)
	_check("budget: 4096 cells placed and cleared", placed and _times.size() == 12, "%d times; %s" % [_times.size(), _build.message])
	_times.sort()
	var median := _times[_times.size() / 2] if not _times.is_empty() else 99.0
	print("BUDGET 4096 cells: median %.3f ms, min %.3f, max %.3f" % [median, _times[0], _times[-1]])
	_check("budget: below 0.5 ms", median < 0.5, "%.3f ms" % median)
	await _frames(120)


func _teardown() -> void:
	# A body that is freed in the middle of its wave.
	var rock := VoxelBody.new()
	_holder.add_child(rock)
	var locals := PackedVector3Array()
	var ids := PackedByteArray()
	for i in 20:
		locals.append(Vector3(i, 0, 0))
		ids.append(Blocks.S_HULL)
	_build.cells_changed.disconnect(_after_feel)
	_build.cells_changed.emit("place", rock, locals, ids)
	_check("freed: its light hangs on the body", _welds_on(rock) == 1)
	await _frames(3)
	_holder.remove_child(rock)
	rock.free()
	await _frames(3)
	_check("freed: nothing left", _feel.welds.is_empty())
	_build.cells_changed.connect(_after_feel)

	# Another target in the middle of a wave.
	_build.fill_box(Vector3i(4, 2, 10), Vector3i(15, 3, 20), Blocks.S_HULL)
	await _frames(5)
	_build.switch_target()
	await _frames(5)
	_check("Tab: the wave stays with its body", _build.target_is_ship() and _welds_on(_station) == 1 and _welds_on(_ship) == 0, _build.message)
	_build.switch_target()

	# Leaving build mode in the middle of a wave.
	_build.clear_box(Vector3i(4, 2, 10), Vector3i(15, 3, 20))
	await _frames(5)
	_check("leave: a wave is running", _welds_on(_station) >= 1 and _feel.drones.visible)
	_build.leave()
	await _frames(3)
	_check("leave: nothing left behind", _feel.welds.is_empty() and _welds_on(_station) == 0 and not _feel.drones.visible,
		"%d welds, drones %s" % [_welds_on(_station), _feel.drones.visible])
	_build.enter()
	await _frames(3)

	# The shipyard grows.
	var dock: Array[Vector3i] = [Vector3i(30, 2, 30)]
	_station.place_cells(dock, PackedByteArray([Blocks.SHIPYARD]), PackedByteArray([0]), PackedByteArray([0]))
	_stock()
	_build.switch_target()
	await _frames(3)
	var up := _build.upgrade_shipyard()
	_check("upgrade: the shipyard grows with the feel on", up, _build.message)
	await _frames(40)
	_build.switch_target()


## The welds the feel itself holds: an edit's weld hangs on its body.
func _warm_welds() -> int:
	return _feel.find_children("*", "MultiMeshInstance3D", false, false).size()


func _switch() -> void:
	var ghost := _build.ghost()
	_build.fill_box(Vector3i(4, 2, 10), Vector3i(8, 2, 12), Blocks.S_HULL)
	await _frames(3)
	Look.level = Look.Level.PLAIN
	_feel.queue_free()
	ghost.look_changed()
	await _frames(3)
	_check("plain: the feel's lights went with it", _welds_on(_station) == 0)
	_check("plain: the build mode voices its edits again", not is_instance_valid(_build.edit_voice))
	await _view()
	await _aim(Vector3i(11, 1, 14))
	var cube := ghost.cubes[0]
	_check("plain: the cube ghost as without the look", cube.visible and cube.material_override is StandardMaterial3D and cube.mesh is BoxMesh
		and ghost.cube_lines[0].visible and _tints(ghost).is_empty(), "%s %s '%s' %s" % [cube.visible, cube.material_override, _build.ghost_reason, _build.pick_info])
	ghost.show_box(_station, Vector3i(8, 2, 8), Vector3i(10, 2, 8), true)
	_check("plain: no label, no brackets", _label(ghost) == "" and _tints(ghost).is_empty())

	# Main frees the old feel and makes the new one in the same frame.
	Look.level = Look.Level.FULL
	var old := _new_feel()
	await _frames(2)
	old.queue_free()
	_feel = _new_feel()
	await _frames(3)
	_check("switch: the new feel keeps the voice", _build.edit_voice == _feel)
	_check("warm-up: a new feel meets both weld shaders", _warm_welds() == 2 and _feel.welds.is_empty(), str(_warm_welds()))
	await create_timer(0.7).timeout
	_check("warm-up: and leaves nothing behind", _warm_welds() == 0, str(_warm_welds()))
	_build.leave()
	_feel.queue_free()
	await _frames(2)
