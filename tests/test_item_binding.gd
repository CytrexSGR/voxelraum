extends SceneTree
## Item binding (docs/design-items.md, section 5.1): `VoxelGrid.items` names the item on a part by its anchor cell. It
## goes wherever the orientation and paint of a grid go (save, split, growth, mirror, raid report and repair, wreck,
## shipyard), not into clips or blueprints; a grid without items encodes as before.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_item_binding.gd

## sha256 of `JSON.stringify(GridCodec.encode(g))` of the two built-in blueprints before grids could carry items.
const SHIP_SHA := "99c3cf7aa4a99659b6a1562c58b5eaf68fd4a0cdea10c50b800950cb165ddbe9"
const STATION_SHA := "fbcd4136bf6dea1216332193a69253145a6ec10d3ec257eadf80fd1485f689a1"

var _failed := 0
var _laser := ""
var _laser2 := ""
var _cannon := ""
var _holder: Node3D


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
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
	_laser = Items.make_id("laser_s", 1, "long")
	_laser2 = Items.make_id("laser_s", 3, "focus")
	_cannon = Items.make_id("cannon_m", 2, Items.variants("cannon_m")[0])
	_holder = Node3D.new()
	root.add_child(_holder)
	_test_plain_bytes()
	_test_codec()
	_test_fit_take()
	await _test_split()
	_test_growth()
	await _test_mirror()
	_test_clip()
	await _test_wreck()
	_holder.queue_free()
	await process_frame
	var scratch := OS.get_user_data_dir().path_join("item_binding_saves")
	DirAccess.make_dir_recursive_absolute(scratch)
	var main := await MpBoot.boot(self, 1, "home", scratch)
	await _test_ship(main)
	await _test_raid(main)
	await MpBoot.free_main(main)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers -------------------------------------------------------------------------------------------

## A hull bar with the core in the middle and a gun laser on top of each end: cells (1, 1, 1) and (11, 1, 1).
func _bar() -> VoxelGrid:
	var g := VoxelGrid.new(13, 3, 3)
	for x in range(1, 12):
		g.set_at(x, 0, 1, Blocks.HULL)
	g.set_at(6, 0, 1, Blocks.CORE)
	g.set_at(1, 1, 1, Blocks.LASER_M)
	g.set_at(11, 1, 1, Blocks.LASER_M)
	return g


func _body(g: VoxelGrid) -> VoxelBody:
	var b := VoxelBody.new()
	_holder.add_child(b)
	b.setup(g, 1.0, false)
	b.anchor = g.first_of(Blocks.CORE)
	b.freeze = true
	return b


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _sha(g: VoxelGrid) -> String:
	return JSON.stringify(GridCodec.encode(g)).sha256_text()


## Items by stable cell (survives grid growth).
func _stable(b: VoxelBody) -> Dictionary:
	var off := BuildUndo.offset_of(b)
	var out := {}
	for c: Vector3i in b.grid.items:
		out[c + off] = b.grid.items[c]
	return out


func _round_trip(g: VoxelGrid) -> VoxelGrid:
	return GridCodec.decode(JSON.parse_string(JSON.stringify(GridCodec.encode(g))) as Dictionary)


# --- save ------------------------------------------------------------------------------------------------

func _test_plain_bytes() -> void:
	var ship := Blueprints.player()["grid"] as VoxelGrid
	var station := Blueprints.station()["grid"] as VoxelGrid
	_check("plain: the starter ship encodes byte for byte as before", _sha(ship) == SHIP_SHA, _sha(ship))
	_check("plain: the station encodes byte for byte as before", _sha(station) == STATION_SHA, _sha(station))
	var g := _bar()
	var before := _sha(g)
	g.items[Vector3i(1, 1, 1)] = _laser
	g.items.erase(Vector3i(1, 1, 1))
	_check("plain: the last item gone leaves no field", _sha(g) == before and not GridCodec.encode(g).has("items"))


func _test_codec() -> void:
	var g := _bar()
	g.items[Vector3i(11, 1, 1)] = _laser2
	g.items[Vector3i(1, 1, 1)] = _laser
	var back := _round_trip(g)
	_check("save: items come back at their cells", back != null and back.items == g.items, str(back.items if back != null else {}))
	var d := GridCodec.encode(g)
	d["items"] = [[1, 1, 1, _laser], [2, 0, 1, _laser], [11, 1, 1, _cannon], [99, 0, 0, _laser], [6, 0, 1, "junk"], "x", [1]]
	var cut := GridCodec.decode(d)
	_check("save: entries that fit no part are left out", cut != null and cut.items == {Vector3i(1, 1, 1): _laser},
			str(cut.items if cut != null else {}))
	_check("copy: a copy has the items of its own", g.copy().items == g.items and not is_same(g.copy().items, g.items))


func _test_fit_take() -> void:
	var b := _body(_bar())
	var a := Vector3i(1, 1, 1)
	var changed := [0]
	b.cells_edited.connect(func() -> void: changed[0] += 1)
	_check("fit: junk is refused", b.fit_item(a, "junk") != "")
	_check("fit: empty cell is refused", b.fit_item(Vector3i(3, 2, 1), _laser).contains("No part"), b.fit_item(Vector3i(3, 2, 1), _laser))
	_check("fit: the wrong block is refused", b.fit_item(a, _cannon).contains("Wrong part"), b.fit_item(a, _cannon))
	_check("fit: nothing was fitted so far", b.grid.items.is_empty() and changed[0] == 0)
	_check("fit: a matching part takes the item", b.fit_item(a, _laser) == "" and b.grid.items == {a: _laser} and changed[0] == 1)
	_check("fit: a fitted part takes no second one", b.fit_item(a, _laser2) != "" and b.grid.items[a] == _laser)
	b.would_disconnect(a)
	b.would_disconnect(Vector3i(3, 0, 1))
	_check("edit: the connectivity probe keeps items", b.grid.items == {a: _laser}, str(b.grid.items))
	_check("take: gives the id and frees the part", b.take_item(a) == _laser and b.grid.items.is_empty() and b.take_item(a) == "")
	b.fit_item(a, _laser)
	b.remove_cell(a)
	_check("edit: removing the part removes the entry", b.grid.items.is_empty())
	b.queue_free()


# --- split and growth --------------------------------------------------------------------------------------

func _test_split() -> void:
	var b := _body(_bar())
	b.fit_item(Vector3i(1, 1, 1), _laser)
	b.fit_item(Vector3i(11, 1, 1), _laser2)
	var pieces: Array[VoxelBody] = []
	b.piece_hook = func(p: VoxelBody) -> void: pieces.append(p)
	b.drop_cells(PackedInt32Array([b.grid.index(8, 0, 1)]))
	await _frames(4)
	_check("split: the bar broke in two", pieces.size() == 1, str(pieces.size()))
	_check("split: the body keeps its own item", b.grid.items == {Vector3i(1, 1, 1): _laser}, str(b.grid.items))
	if pieces.size() == 1:
		var p := pieces[0]
		var at := p.grid.coords(p.grid.first_of(Blocks.LASER_M))
		_check("split: the other item goes with the part that broke off", p.grid.items == {at: _laser2}, str(p.grid.items))
		p.queue_free()
	b.queue_free()


func _test_growth() -> void:
	var b := _body(_bar())
	b.fit_item(Vector3i(1, 1, 1), _laser)
	var want := _stable(b)
	var cells: Array[Vector3i] = [Vector3i(1, 0, -3)]
	b.place_cells(cells, PackedByteArray([Blocks.HULL]), PackedByteArray(), PackedByteArray())
	var at := b.grid.coords(b.grid.first_of(Blocks.LASER_M))
	_check("growth: the grid grew", b.grid.sz > 3)
	_check("growth: the item moved with its part", _stable(b) == want and b.grid.items.get(at, "") == _laser, str(b.grid.items))
	b.queue_free()


# --- mirror ------------------------------------------------------------------------------------------------

func _test_mirror() -> void:
	var b := _body(_bar())
	b.fit_item(Vector3i(11, 1, 1), _laser2)
	var journal := EditJournal.new()
	b.journal = journal
	var m := GridMirror.from_body(b)
	_check("mirror: a new copy has the items", m.grid.items == b.grid.items, str(m.grid.items))
	var crc := EditJournal.crc_of(b)
	var diffs: Array[String] = []
	var tick := [0]
	var sync := func(step: String) -> void:
		var batch := journal.take_key(journal.key_of(b))
		EditJournal.encoded_size(batch)
		m.apply(batch)
		var d := m.diff(b)
		if d != "" or m.grid.items != b.grid.items:
			diffs.append("%s: %s %s / %s" % [step, d, m.grid.items, b.grid.items])
	var next := func() -> void:
		tick[0] += 1
		journal.begin_tick(tick[0] as int)
	next.call()
	b.fit_item(Vector3i(1, 1, 1), _laser)
	_check("mirror: the checksum sees an item", EditJournal.crc_of(b) != crc)
	sync.call("fit")
	next.call()
	b.take_item(Vector3i(1, 1, 1))
	sync.call("take")
	next.call()
	b.take_item(Vector3i(11, 1, 1))
	b.fit_item(Vector3i(11, 1, 1), _laser)
	sync.call("swap")
	next.call()
	var cells: Array[Vector3i] = [Vector3i(1, 0, -3)]
	b.place_cells(cells, PackedByteArray([Blocks.HULL]), PackedByteArray(), PackedByteArray())
	sync.call("grow")
	var at := b.grid.coords(b.grid.first_of(Blocks.LASER_M))
	next.call()
	b.fit_item(at, _laser2)
	b.drop_cells(PackedInt32Array([b.grid.index(8, 0, b.grid.coords(b.anchor).z)]))
	await _frames(4)
	sync.call("split")
	_check("mirror: items follow every edit", diffs.is_empty(), "; ".join(diffs))
	b.grid.items.clear()
	_check("mirror: a missing item is a difference", m.diff(b) != "")
	for c in _holder.get_children():
		c.queue_free()


# --- clip and wreck ------------------------------------------------------------------------------------------

func _test_clip() -> void:
	var g := _bar()
	g.items[Vector3i(1, 1, 1)] = _laser
	var clip := VoxelClip.from_region(g, Vector3i.ZERO, Vector3i(g.sx - 1, g.sy - 1, g.sz - 1))
	var back := VoxelClip.from_dict(JSON.parse_string(JSON.stringify(clip.to_dict())) as Dictionary)
	_check("blueprint: arrives without items", back != null and back.mesh_grid().items.is_empty()
			and not JSON.stringify(clip.to_dict()).contains(_laser))


func _test_wreck() -> void:
	var s := Ship.new()
	_holder = Node3D.new()
	root.add_child(_holder)
	_holder.add_child(s)
	s.setup_ship({"grid": _bar(), "voxel_size": 0.5, "cockpit": Vector3(6, 1, 1)}, 0)
	s.fit_item(Vector3i(1, 1, 1), _laser)
	var w := Wreck.from_ship(s, 60.0, _holder)
	_check("wreck: the hull keeps the items", w.grid.items == {Vector3i(1, 1, 1): _laser}, str(w.grid.items))
	var again := Wreck.from_dict(JSON.parse_string(JSON.stringify(w.save_dict())) as Dictionary, _holder)
	_check("wreck: a saved one too", again != null and again.grid.items == w.grid.items)
	await _frames(2)


# --- player ship and shipyard ----------------------------------------------------------------------------

func _test_ship(main: Main) -> void:
	var s := main.player
	var core := s.grid.coords(s.grid.first_of(Blocks.CORE))
	# Two gun lasers on the first free cells above the hull next to the core.
	var spots: Array[Vector3i] = []
	for x in s.grid.sx:
		for z in s.grid.sz:
			for y in range(s.grid.sy - 2, -1, -1):
				if spots.size() < 2 and s.grid.get_at(x, y, z) != 0:
					var above := Vector3i(x, y + 1, z)
					if s.grid.get_at(x, y, z) == Blocks.HULL and above != core:
						spots.append(above)
					break
	s.place_cells(spots, PackedByteArray([Blocks.LASER_M, Blocks.LASER_M]), PackedByteArray(), PackedByteArray())
	var a := spots[0]
	var b := spots[1]
	_check("ship: both fit", s.fit_item(a, _laser) == "" and s.fit_item(b, _laser2) == "")
	_check("ship: the design has them", s.design.items == s.grid.items and s.design.items.size() == 2, str(s.design.items))
	var want := s.grid.items.duplicate()

	# Shot away: the design keeps the item, the shipyard rebuild puts it back.
	s.drop_cells(PackedInt32Array([s.grid.index(a.x, a.y, a.z)]))
	await _frames(4)
	_check("shipyard: the part is gone with its item", s.grid.items == {b: _laser2} and s.design.items == want, str(s.grid.items))
	var saved := main.save._ship_snapshot(s)
	_check("ship snapshot: hull and design keep their items", GridCodec.decode(saved["grid"] as Dictionary).items == {b: _laser2}
			and GridCodec.decode(saved["design"] as Dictionary).items == want)
	main.state.credits = 100000
	_check("shipyard: repairs", ShipRepair.apply(main.state, s))
	_check("shipyard: the same item at the same part", s.grid.items == want and s.design.items == want,
			"%s / %s" % [s.grid.items, s.design.items])

	# Taken by hand: it leaves the design too, and no repair brings it back.
	_check("ship: taken by hand leaves the design", s.take_item(a) == _laser and not s.design.items.has(a))
	s.drop_cells(PackedInt32Array([s.grid.index(a.x, a.y, a.z)]))
	await _frames(4)
	ShipRepair.apply(main.state, s)
	_check("shipyard: a taken item does not come back", s.grid.items == {b: _laser2}, str(s.grid.items))

	# Removed by hand, then another block: the design forgets the item.
	s.fit_item(a, _laser)
	var one: Array[Vector3i] = [a]
	s.remove_cells(one)
	_check("ship: a part removed by hand leaves the design with its item", not s.design.items.has(a), str(s.design.items))

	# Shot away and built again by hand: the new part is grey, in the design too.
	s.place_cells(one, PackedByteArray([Blocks.LASER_M]), PackedByteArray(), PackedByteArray())
	s.fit_item(a, _laser)
	s.drop_cells(PackedInt32Array([s.grid.index(a.x, a.y, a.z)]))
	await _frames(4)
	s.place_cells(one, PackedByteArray([Blocks.LASER_M]), PackedByteArray(), PackedByteArray())
	_check("ship: built again by hand it is plain", not s.grid.items.has(a) and not s.design.items.has(a), str(s.design.items))


# --- raid loss and repair ----------------------------------------------------------------------------------

func _test_raid(main: Main) -> void:
	var st := main.station
	var turrets := Modules.anchors(st.grid, Blocks.TURRET)
	_check("raid: the station has turrets", turrets.size() >= 3, str(turrets.size()))
	if turrets.size() < 3:
		return
	var ids: Array[String] = [Items.make_id("laser_m", 1, "long"), Items.make_id("laser_m", 3, "focus"), Items.make_id("laser_m", 2, "long")]
	var at: Array[Vector3i] = []
	for i in 3:
		at.append(st.grid.coords(turrets[i]))
		_check("raid: turret %d takes an item" % i, st.fit_item(at[i], ids[i]) == "", st.fit_item(at[i], ids[i]))
	var want := _stable(st)
	var home := main.save._home_snapshot()
	_check("home snapshot: the station keeps its items", GridCodec.decode((home["station"] as Dictionary)["grid"] as Dictionary).items == st.grid.items)

	var snap := RaidReport.snapshot(st)
	# The third turret is taken down by hand during the raid: its item is with the player now, not lost.
	_check("raid: taken by hand", st.take_item(at[2]) == ids[2])
	var gone: Array[Vector3i] = []
	for i in 3:
		for c in Modules.module_cells(st.grid, at[i]):
			gone.append(c)
	st.remove_cells(gone)
	var d := RaidReport.diff(snap, st)
	var r := RaidReport.empty("live", 0, {"fighter": 1})
	RaidReport.set_fix(r, RaidReport.fix_fields(snap, d))
	r = RaidReport.normalize(JSON.parse_string(JSON.stringify(r)) as Dictionary)
	var fix := RaidReport.fix_unpack(r)
	_check("raid: the report survives a save", not fix.is_empty() and (r.get("fix_items", []) as Array).size() == 2,
			str(r.get("fix_items", [])))
	main.player.global_position = st.com_world() + Vector3(0, 0, Tuning.g().dock_range * 0.4)
	await _frames(2)
	main.raid_log.reports.assign([r])
	for it: String in Economy.ITEMS:
		st.storage[it] = 100000.0
	var res := RaidRepair.run(main, main.raid_log)
	_check("raid: repaired", res["ok"] as bool, res["text"] as String)
	want.erase(at[2] + BuildUndo.offset_of(st))
	_check("raid: every repaired socket has its item back", _stable(st) == want, "%s / %s" % [_stable(st), want])
	_check("raid: the booked report holds no item any more", not r.has("fix_items"), str(r.get("fix_items", [])))
