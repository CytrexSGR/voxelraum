extends SceneTree
## The build moves: Replace (area, box, whole body), flip and tumble while pasting, and the x4 radial symmetry. Plain
## logic on the direct command path, then once through `build.replace` on a booted Main.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_build_moves.gd

const N := 44
const LO := 9    # the plate is cells 9..31 in x and z, so the axis through the core cell 20 is its middle
const HI := 31
const PIV := 40  # 2 * 20.5 - 1
const TOP := 20  # the plate's only layer; TOP + 1 is free

var _failed := 0
var _holder: Node3D
var _station: Station
var _ship: Ship
var _build: BuildMode
var _edits := 0


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _plate() -> Dictionary:
	var g := VoxelGrid.new(N, N, N)
	for x in range(LO, HI + 1):
		for z in range(LO, HI + 1):
			g.set_at(x, TOP, z, Blocks.S_HULL)
	g.set_at(20, TOP, 20, Blocks.CORE)
	return {"grid": g, "voxel_size": 1.0}


func _fresh() -> void:
	for n in _holder.get_children():
		_holder.remove_child(n)
		n.queue_free()
	_station = Station.new()
	_holder.add_child(_station)
	_station.setup_station(_plate())
	_ship = Ship.new()
	_ship.position = Vector3(0, 0, 90)   # out of the way before physics sees it
	_holder.add_child(_ship)
	_ship.setup_ship(Blueprints.player(), 0)
	_ship.global_position = Vector3(0, 0, 90)
	_build = BuildMode.new()
	_holder.add_child(_build)
	_build.setup(_station, _ship)
	_build.target = _station
	_edits = 0
	_station.cells_edited.connect(func() -> void: _edits += 1)
	_stock(2000.0)


func _unlimited(on: bool) -> void:
	Tuning.g().unlimited_hold = on
	Tuning.g().unlimited_storage = on


func _stock(units: float) -> void:
	for it in Economy.ITEMS:
		_station.storage[it] = units
	_unlimited(true)   # room for the stock and for refunds


func _id(c: Vector3i) -> int:
	return _station.grid.get_at(c.x, c.y, c.z)


func _cells_of_id(id: int) -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	var g := _station.grid
	for i in g.cells.size():
		if g.cells[i] == id:
			out.append(g.coords(i))
	return out


func _stocks() -> Dictionary:
	var out := {}
	for it in Economy.ITEMS:
		out[it] = _station.amount(it)
	return out


## The difference of cost(to) minus cost(from), per block, times n, against what left the storage.
func _paid_right(before: Dictionary, from: int, to: int, n: int) -> bool:
	for it in Economy.ITEMS:
		var want := ((Economy.cost_of(to).get(it, 0.0) as float) - (Economy.cost_of(from).get(it, 0.0) as float)) * float(n)
		if absf((before[it] as float) - _station.amount(it) - want) > 0.01:
			return false
	return true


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
	_replace_logic()
	_replace_refusals()
	_replace_ship()
	_clip_orientations()
	await _paste_keys()
	_radial_logic()
	_radial_ship()
	await _host_path()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- replace ---------------------------------------------------------------------------------

func _replace_logic() -> void:
	_fresh()
	var g := _station.grid
	# A turret on the plate and a painted hull block.
	_check("setup: turret", _build.place_module(Vector3i(25, TOP + 1, 25), Blocks.TURRET, 0) > 1)
	var turret := _cells_of_id(Blocks.TURRET)
	var painted: Array[Vector3i] = [Vector3i(12, TOP, 12)]
	_station.set_paint(painted, 3)
	var hull := _cells_of_id(Blocks.S_HULL).size()
	var area := _build.replace_cells(Vector3i(12, TOP, 12), BuildMode.Replace.AREA)
	_check("area: the whole connected hull, neither core nor module", area.size() == hull and not area.has(Vector3i(20, TOP, 20))
		and not area.has(turret[0]), "%d of %d" % [area.size(), hull])
	var plan := _build.replace_plan(area, Blocks.ARMOR)
	_check("plan: count and price before the click", (plan["why"] as String) == "" and (plan["text"] as String).contains(str(hull))
		and (plan["text"] as String).contains("Steel"), str(plan.get("why")) + " / " + str(plan.get("text")))
	var before := _stocks()
	var count := g.count
	var r := _build.cmd_replace("station", area, Blocks.ARMOR)
	_check("replace: every hull block is armour now", r.ok and _cells_of_id(Blocks.ARMOR).size() == hull and _cells_of_id(Blocks.S_HULL).is_empty()
		and g.count == count, r.reason)
	_check("replace: charged the difference", _paid_right(before, Blocks.S_HULL, Blocks.ARMOR, hull), str(before) + " -> " + str(_stocks()))
	_check("replace: paint kept", g.paint[g.index(12, TOP, 12)] == 3, str(g.paint[g.index(12, TOP, 12)]))
	_check("replace: core and turret untouched", _id(Vector3i(20, TOP, 20)) == Blocks.CORE and _cells_of_id(Blocks.TURRET) == turret)
	_check("replace: one undo step", _build.undo_steps() == 2, str(_build.undo_steps()))
	_check("undo: hull, paint and storage back", _build.cmd_undo("station").ok and _cells_of_id(Blocks.S_HULL).size() == hull
		and _cells_of_id(Blocks.ARMOR).is_empty() and g.paint[g.index(12, TOP, 12)] == 3 and _stocks() == before)
	_check("redo: armour again, same price", _build.cmd_redo("station").ok and _cells_of_id(Blocks.ARMOR).size() == hull
		and _paid_right(before, Blocks.S_HULL, Blocks.ARMOR, hull))
	# Back again: cheaper, so the storage gets the difference.
	before = _stocks()
	r = _build.cmd_replace("station", _cells_of_id(Blocks.ARMOR), Blocks.S_HULL)
	_check("cheaper block: the difference comes back", r.ok and _paid_right(before, Blocks.ARMOR, Blocks.S_HULL, hull), r.reason)
	# Module and core cells handed to the command (an agent) are left alone.
	var all: Array[Vector3i] = []
	all.append_array(turret)
	all.append(Vector3i(20, TOP, 20))
	_check("command: modules and core are never turned", not _build.cmd_replace("station", all, Blocks.ARMOR).ok
		and _cells_of_id(Blocks.TURRET) == turret and _id(Vector3i(20, TOP, 20)) == Blocks.CORE)
	# Area is the connected part only; body is all of the kind.
	_fresh()
	var wall: Array[Vector3i] = []
	for z in range(LO, HI + 1):
		wall.append(Vector3i(15, TOP, z))
	_build.cmd_replace("station", wall, Blocks.ARMOR)
	var west := (15 - LO) * (HI - LO + 1)
	_check("area: stops at another block", _build.replace_cells(Vector3i(10, TOP, 10), BuildMode.Replace.AREA).size() == west)
	_check("body: every block of the kind", _build.replace_cells(Vector3i(10, TOP, 10), BuildMode.Replace.BODY).size()
		== _cells_of_id(Blocks.S_HULL).size())
	var box := _build.replace_box(Vector3i(10, TOP, 10), Vector3i(17, TOP, 11), Blocks.S_HULL)
	_check("box: only the kind, only in the box", box.size() == 14, str(box.size()))
	_build.select(Economy.STATION_PALETTE.find(Blocks.ARMOR))
	_check("ui: replace_blocks says what it did", _build.replace_blocks(box) == 14 and _build.message.contains("14"), _build.message)
	# A large piece stays a piece, and one touched cell takes the whole of it.
	_fresh()
	_build.select(Economy.STATION_PALETTE.find(Blocks.S_HULL))
	var low := Vector3i(12, TOP + 1, 12)
	var codes := Pieces.codes(2)
	var cube := Pieces.cube(low, 2)
	var ids := PackedByteArray()
	ids.resize(cube.size())
	ids.fill(Blocks.S_HULL)
	_check("setup: a 2x piece", _build.cmd_place("station", cube, ids, codes, PackedByteArray()).ok)
	var one: Array[Vector3i] = [cube[5]]
	r = _build.cmd_replace("station", one, Blocks.ARMOR)
	var whole := Pieces.cells(_station.grid, cube[0])
	_check("piece: replaced whole, still a piece", r.ok and whole.size() == 8 and _id(cube[0]) == Blocks.ARMOR, "%d %s" % [whole.size(), r.reason])


func _replace_refusals() -> void:
	_fresh()
	var cells := _build.replace_cells(Vector3i(12, TOP, 12), BuildMode.Replace.AREA)
	var n := cells.size()
	_check("same block: refused", (_build.replace_plan(cells, Blocks.S_HULL)["why"] as String).begins_with("Already"))
	_check("module as B: refused", (_build.replace_plan(cells, Blocks.TURRET)["why"] as String).contains("not modules"))
	_stock(1.0)
	var r := _build.cmd_replace("station", cells, Blocks.ARMOR)
	_check("too expensive: refused with the missing item, nothing changes", not r.ok and r.reason.ends_with("missing")
		and _cells_of_id(Blocks.S_HULL).size() == n and _station.amount(Economy.STEEL) == 1.0, r.reason)
	_stock(2000.0)
	_check("air only: refused", not _build.cmd_replace("station", [Vector3i(1, 1, 1)] as Array[Vector3i], Blocks.ARMOR).ok)
	# A refund that does not fit: the storage is full.
	_fresh()
	_unlimited(false)
	for it in Economy.ITEMS:
		_station.storage[it] = _station.capacity()
	var armour: Array[Vector3i] = []
	for x in range(10, 14):
		armour.append(Vector3i(x, TOP, 10))
	var ids := PackedByteArray([Blocks.ARMOR, Blocks.ARMOR, Blocks.ARMOR, Blocks.ARMOR])
	_station.remove_cells(armour)
	_station.place_cells(armour, ids, PackedByteArray(), PackedByteArray())
	r = _build.cmd_replace("station", armour, Blocks.S_HULL)
	_check("refund does not fit: refused", not r.ok and r.reason.contains("full") and _id(armour[0]) == Blocks.ARMOR, r.reason)
	_unlimited(true)


func _replace_ship() -> void:
	_fresh()
	_build.target = _ship
	var g := _ship.grid
	var from := 0
	var at := Vector3i.ZERO
	for i in g.cells.size():
		var c := g.coords(i)
		if g.cells[i] == Blocks.HULL or g.cells[i] == Blocks.PLATE:
			from = g.cells[i]
			at = c
			break
	var to := Blocks.PLATE if from == Blocks.HULL else Blocks.HULL
	var cells := _build.replace_cells(at, BuildMode.Replace.BODY)
	var count := g.count
	var anchor := _ship.anchor
	var r := _build.cmd_replace("ship", cells, to)
	_check("ship: body replace", from != 0 and r.ok and g.count == count and g.get_at(at.x, at.y, at.z) == to and _ship.anchor == anchor, r.reason)
	_check("ship: undo", _build.cmd_undo("ship").ok and g.get_at(at.x, at.y, at.z) == from)


# --- flip and tumble -------------------------------------------------------------------------

## A clip with a 2x piece, a prop on its side and a turret, on no plane of symmetry.
func _sample() -> VoxelClip:
	var g := VoxelGrid.new(8, 8, 8)
	var k := 0
	var codes := Pieces.codes(2)
	for c in Pieces.cube(Vector3i(0, 0, 0), 2):
		g.set_at(c.x, c.y, c.z, Blocks.S_HULL, 128, codes[k])
		k += 1
	for x in range(2, 6):
		for z in range(0, 3):
			g.set_at(x, 0, z, Blocks.S_HULL)
	g.set_at(2, 1, 0, Blocks.ANTENNA, 128, Modules.from_face(Vector3i.RIGHT, 1))
	for i in Modules.footprint(Blocks.TURRET, 0).size():
		var c := Vector3i(4, 1, 1) + Modules.footprint(Blocks.TURRET, 0)[i]
		g.set_at(c.x, c.y, c.z, Modules.footprint_ids(Blocks.TURRET)[i], 128, 0)
	return VoxelClip.from_region(g, Vector3i.ZERO, Vector3i(7, 7, 7))


## "" when the piece is a whole piece and the module stands on its footprint.
func _sound(clip: VoxelClip) -> String:
	var g := clip.mesh_grid()
	var turrets := 0
	var piece_cells := 0
	for z in clip.size.z:
		for y in clip.size.y:
			for x in clip.size.x:
				var c := Vector3i(x, y, z)
				var id := g.get_at(x, y, z)
				if id == 0:
					continue
				if Pieces.code_at(g, c) != 0:
					piece_cells += 1
					if Pieces.cells(g, c).size() != 8:
						return "broken piece at %s" % c
				if id == Blocks.TURRET:
					turrets += 1
					var rot := g.rot[g.index(x, y, z)]
					var offs := Modules.footprint(id, rot)
					for i in offs.size():
						var q := c + offs[i]
						if g.get_at(q.x, q.y, q.z) != Modules.footprint_ids(id)[i]:
							return "turret footprint wrong at %s rot %d" % [q, rot]
	if turrets != 1 or piece_cells != 8:
		return "turrets %d, piece cells %d" % [turrets, piece_cells]
	return ""


func _clip_orientations() -> void:
	var src := _sample()
	var bad: Array[String] = []
	for flip: bool in [false, true]:
		var base := src.mirrored(1) if flip else src
		var seen := {}
		for o in Modules.ORIENT_COUNT:
			var t := base.turned(o)
			var why := _sound(t)
			if why != "" or t.count() != src.count():
				bad.append("flip %s orient %d: %s" % [flip, o, why])
			seen[[t.size, t.ids, t.rots]] = true
			var inv := 0
			for q in Modules.ORIENT_COUNT:
				if Modules.compose(q, o) == 0:
					inv = q
			var back := t.turned(inv)
			if back.ids != base.ids or back.rots != base.rots or back.size != base.size:
				bad.append("flip %s orient %d does not turn back" % [flip, o])
		if seen.size() != Modules.ORIENT_COUNT:
			bad.append("flip %s: only %d different clips" % [flip, seen.size()])
	_check("all 24 orientations, plain and flipped: pieces whole, module on its footprint", bad.is_empty(), "\n".join(bad.slice(0, 6)))
	var y1 := src.rotated(1, 1)
	_check("rotated about y equals rotated_y", y1.ids == src.rotated_y(1).ids and y1.rots == src.rotated_y(1).rots)
	_check("rotated about x and z: the box turns with it", src.rotated(0, 1).size == Vector3i(src.size.x, src.size.z, src.size.y)
		and src.rotated(2, 1).size == Vector3i(src.size.y, src.size.x, src.size.z))
	# The prop keeps pointing where the turn takes it.
	var x1 := src.rotated(0, 1)
	var up_of := func(c: VoxelClip) -> Vector3i:
		for i in c.ids.size():
			if c.ids[i] == Blocks.ANTENNA:
				return Modules.rotate(c.rots[i], Vector3i.UP)
		return Vector3i.ZERO
	var before := up_of.call(src) as Vector3i
	var want := Vector3i(before.x, -before.z, before.y)   # +90 deg about x
	_check("prop turned about x", (up_of.call(x1) as Vector3i) == want, "%s -> %s, want %s" % [before, up_of.call(x1), want])


func _paste_keys() -> void:
	_fresh()
	var src := _sample()
	_build.set_clipboard(src)
	_build.turn(1)
	var was := _build.rotated_clipboard()
	_build.tumble_paste(0)
	_check("tumble after a turn goes about the body's x, not the clip's", _build.rotated_clipboard().ids == was.rotated(0, 1).ids
		and _build.rotated_clipboard().rots == was.rotated(0, 1).rots)
	was = _build.rotated_clipboard()
	_build.tumble_paste(2)
	_check("tumble about z", _build.rotated_clipboard().ids == was.rotated(2, 1).ids)
	_build.set_clipboard(src)
	_build.flip_paste()
	_check("flip mirrors the clipboard about its own x", _build.rotated_clipboard().ids == src.mirrored(1).ids
		and _build.rotated_clipboard().rots == src.mirrored(1).rots)
	_build.flip_paste()
	_check("flip twice is the clipboard again", _build.rotated_clipboard().ids == src.ids and _build.rotated_clipboard().rots == src.rots)
	_build.tumble_paste(0)
	_build.flip_paste()
	_build.set_clipboard(src)
	_check("a new clipboard starts straight", _build.rotated_clipboard().ids == src.ids)
	# Real keys.
	_build.active = true
	var keys: Array[String] = ["build_flip", "build_tumble", "build_tool_replace", "build_radial"]
	_check("new actions have keys and no clash", keys.all(func(a: String) -> bool:
		return InputMap.has_action(a) and InputSetup.primary(a) != 0 and InputSetup.clash(a, InputSetup.primary(a)) == ""))
	_press("build_flip", false)
	_check("key: flip", _build.rotated_clipboard().ids == src.mirrored(1).ids)
	_press("build_flip", false)
	_press("build_tumble", false)
	_check("key: tumble", _build.rotated_clipboard().ids == src.rotated(0, 1).ids)
	_press("build_tumble", true)
	_check("key: shift tumble goes about z", _build.rotated_clipboard().ids == src.rotated(0, 1).rotated(2, 1).ids)
	_press("build_radial", false)
	_check("key: x4", _build.radial())
	_press("build_radial", false)
	_press("build_tool_replace", false)
	_check("key: replace tool on", _build.tool == BuildMode.Tool.REPLACE)
	_press("build_tool_replace", false)
	_check("key: replace tool off", _build.tool == BuildMode.Tool.PLACE)
	_build.active = false
	# A tumbled clip pasted into free space stands as the ghost showed it.
	_fresh()
	_build.set_clipboard(src)
	_build.tumble_paste(2)
	var clip := _build.rotated_clipboard()
	var origin := Vector3i(12, TOP + 1, 12)
	var plan := _build._paste_plan(origin, clip)
	var placed := _build.paste_at(origin, clip)
	_check("paste tumbled: the module is in", placed == (plan["cells"] as Array).size() and placed == clip.count()
		and _cells_of_id(Blocks.TURRET).size() == 1, "%d of %d, %s" % [placed, clip.count(), _build.message])
	await process_frame


func _press(action: String, shift: bool) -> void:
	for e: InputEvent in InputMap.action_get_events(action):
		if e is InputEventKey:
			var k := (e as InputEventKey).duplicate() as InputEventKey
			k.pressed = true
			k.shift_pressed = shift
			_build._unhandled_input(k)
			return


# --- x4 --------------------------------------------------------------------------------------

func _turns(c: Vector3i) -> Array[Vector3i]:
	var x := c.x
	var z := c.z
	var out: Array[Vector3i] = [c, Vector3i(z, c.y, PIV - x), Vector3i(PIV - x, c.y, PIV - z), Vector3i(PIV - z, c.y, x)]
	return out


func _radial_logic() -> void:
	_fresh()
	_build.set_radial(true)
	_build.select(Economy.STATION_PALETTE.find(Blocks.S_HULL))
	var c := Vector3i(24, TOP + 1, 22)
	_check("x4 place: four blocks", _build.place_at(c) == 4 and _turns(c).all(func(q: Vector3i) -> bool: return _id(q) == Blocks.S_HULL), _build.message)
	_check("x4: one undo step", _build.undo_steps() == 1 and _build.cmd_undo("station").ok and _turns(c).all(func(q: Vector3i) -> bool: return _id(q) == 0))
	# Box fill, clear and paint.
	var a := Vector3i(23, TOP + 1, 24)
	var b := Vector3i(25, TOP + 1, 24)
	var plan := BuildPlan.box(_build, a, b, Blocks.S_HULL)
	_check("x4 box preview: every image", plan.cells.size() == 12 and plan.refusal() == "", "%d %s" % [plan.cells.size(), plan.refusal()])
	_check("x4 box fill", _build.fill_box(a, b, Blocks.S_HULL) == 12 and _turns(b).all(func(q: Vector3i) -> bool: return _id(q) == Blocks.S_HULL))
	_build.set_paint(3)
	_build.paint_cells([a] as Array[Vector3i])
	_check("x4 paint", _turns(a).all(func(q: Vector3i) -> bool: return _station.grid.paint[_station.grid.index(q.x, q.y, q.z)] == 3))
	_build.set_paint(0)
	_check("x4 box clear", _build.clear_box(a, b) == 12 and _turns(b).all(func(q: Vector3i) -> bool: return _id(q) == 0), _build.message)
	# With both mirrors: eight images of a cell off every diagonal.
	_build.set_mirror_axis(0, true)
	_build.set_mirror_axis(2, true)
	_check("x4 with mirrors: eight, each once", _build.place_at(c) == 8 and _id(Vector3i(PIV - c.x, c.y, c.z)) == Blocks.S_HULL, _build.message)
	_build.set_mirror_axis(0, false)
	_build.set_mirror_axis(2, false)
	# Modules come out turned.
	_fresh()
	_build.set_radial(true)
	var anchor := Vector3i(26, TOP + 1, 23)
	var rot := Modules.from_face(Vector3i.UP, 1)
	_build.place_module(anchor, Blocks.TURRET, rot)
	var anchors := _cells_of_id(Blocks.TURRET)
	var stood := anchors.size() == 4
	for at in anchors:
		var r := _station.grid.rot[_station.grid.index(at.x, at.y, at.z)]
		var offs := Modules.footprint(Blocks.TURRET, r)
		for i in offs.size():
			stood = stood and _id(at + offs[i]) == Modules.footprint_ids(Blocks.TURRET)[i]
	_check("x4 module: four turrets, each on its footprint", stood, "%d %s" % [anchors.size(), _build.message])
	# Paste.
	_fresh()
	_build.set_radial(true)
	var g := VoxelGrid.new(3, 1, 2)
	g.set_at(0, 0, 0, Blocks.S_HULL)
	g.set_at(1, 0, 0, Blocks.S_HULL)
	g.set_at(2, 0, 0, Blocks.ARMOR)
	var clip := VoxelClip.from_region(g, Vector3i.ZERO, Vector3i(2, 0, 1))
	_build.set_clipboard(clip)
	_check("x4 paste: four copies", _build.paste_at(Vector3i(23, TOP + 1, 27), clip) == 12
		and _turns(Vector3i(25, TOP + 1, 27)).all(func(q: Vector3i) -> bool: return _id(q) == Blocks.ARMOR), _build.message)
	# Replace takes the images of the aimed area.
	_check("x4 off again", not _off().radial())


func _off() -> BuildMode:
	_build.set_radial(false)
	return _build


func _radial_ship() -> void:
	_fresh()
	_build.target = _ship
	_build.set_radial(true)
	var piv := _build._pivots(_ship)
	var c := Vector3i(roundi(piv.x / 2.0) + 3, 0, roundi(piv.z / 2.0) + 1)
	var images := _build._sym_images(c)
	_check("ship x4: three images about one axis", images.size() == 3, str(images))
	var centre := Vector2(piv.x, piv.z) * 0.5
	var far := Vector2(c.x, c.z).distance_to(centre)
	_check("ship x4: images at the same distance", images.all(func(q: Vector3i) -> bool: return absf(Vector2(q.x, q.z).distance_to(centre) - far) < 0.01))
	_build.set_mirror_axis(0, true)
	_check("ship mirror + x4: seven images", _build._sym_images(c).size() == 7)
	_build.target = _station
	_check("x4 is per body", not _build.radial())


# --- through the command layer ----------------------------------------------------------------

func _host_path() -> void:
	var scratch := OS.get_user_data_dir().path_join("build_moves_saves")
	DirAccess.make_dir_recursive_absolute(scratch)
	_holder.queue_free()
	await process_frame
	var m := await MpBoot.boot(self, 1, "home", scratch)
	var b := m.build
	var st := m.station
	b.target = st
	m.player.global_position = st.com_world() + Vector3(0, 0, Tuning.g().dock_range * 0.4)
	m.player.linear_velocity = Vector3.ZERO
	for it in Economy.ITEMS:
		st.storage[it] = 100000.0
	await physics_frame
	var cmds := Commands.of(m)
	_check("host: build.replace is registered", cmds.has_command("build.replace"))
	var g := st.grid
	var at := Vector3i(-1, -1, -1)
	for i in g.cells.size():
		if g.cells[i] == Blocks.S_HULL:
			at = g.coords(i)
			break
	b.select(Economy.STATION_PALETTE.find(Blocks.ARMOR))
	var cells := b.replace_cells(at, BuildMode.Replace.AREA)
	var n := b.replace_blocks(cells)
	_check("host: the tool replaces through build.replace", n > 0 and g.get_at(at.x, at.y, at.z) == Blocks.ARMOR
		and str((cmds.recent(1)[0] as Dictionary)["cmd"]) == "build.replace", "%d %s" % [n, b.message])
	var u := cmds.submit("local", "build.undo", {"target": "station"}, "ui")
	_check("host: build.undo takes it back", u.ok and g.get_at(at.x, at.y, at.z) == Blocks.S_HULL, u.reason)
