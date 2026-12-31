extends SceneTree
## His own yard (docs/plan-sandbox-3-ships.md, lane H3): the bill is what build mode charges, a job takes its goods as it grows
## and waits when one runs out, cancel gives them back, it goes on after a save and while he is away, a section of the station is
## placed like a paste, the yard levels are paid in part deliveries, and the growing hull is a picture, not a ship.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_yard_jobs.gd

const STOCK := 5000.0

var _failed := 0
var _m: Main
var _yard: YardJobs
var _station: Station
## What the fake list took: [{"snap", "name", "system", "station", "style"}].
var _stored: Array[Dictionary] = []
var _list_full := false
var _ship_path := ""
var _section_path := ""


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
	var scratch := OS.get_user_data_dir().path_join("yard_jobs")
	DirAccess.make_dir_recursive_absolute(scratch)
	BlueprintStore.dir_override = scratch.path_join("blueprints")
	_write_designs()
	_test_level_costs()
	_m = await MpBoot.boot(self, 1, "home", scratch)
	_yard = _m.yard
	_station = _m.station
	_yard.store_ship = _fake_store
	_station.set_physics_process(false)  # the tests drive the work themselves
	if not _station.has_shipyard():
		_check("setup: the home station has a shipyard", false, "no shipyard block")
	_test_bill()
	_test_refusals()
	_test_waits_and_goes_on()
	_test_full_list()
	_test_cancel()
	_test_long_call()
	_test_save_load()
	await _test_copy_of_flown()
	await _test_away()
	await _test_station_process()
	await _test_picture()
	await _test_section()
	_test_level_parts()
	await MpBoot.free_main(_m)
	BlueprintStore.dir_override = ""
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _frames(n: int) -> void:
	for i in n:
		await physics_frame
		await process_frame


## Frames pass without the station working: an edit of the station switches its physics process on again.
func _idle(n: int) -> void:
	_m.yard = null
	await _frames(n)
	_m.yard = _yard


# --- helpers ----------------------------------------------------------------------------------------

## A small ship (hull, a plain thruster, one thruster module) and a small station wing, as library files.
func _write_designs() -> void:
	var g := VoxelGrid.new(5, 3, 8)
	for x in 5:
		for y in 2:
			for z in 8:
				g.set_at(x, y, z, Blocks.HULL)
	Modules.stamp(g, Vector3i(2, 2, 2), Blocks.THRUSTER_M, 0)
	g.set_at(0, 2, 7, Blocks.THRUSTER)
	var ship := VoxelClip.from_region(g, Vector3i.ZERO, Vector3i(4, 2, 7))
	ship.kind = "ship"
	ship.voxel_size = 0.5
	BlueprintStore.save(ship, "Yardling")
	_ship_path = BlueprintStore.user_dir() + "yardling.vxbp"

	var s := VoxelGrid.new(3, 4, 3)
	for x in 3:
		for y in 3:
			for z in 3:
				s.set_at(x, y, z, Blocks.S_HULL)
	Modules.stamp(s, Vector3i(1, 3, 1), Blocks.THRUSTER_M, 0)
	var wing := VoxelClip.from_region(s, Vector3i.ZERO, Vector3i(2, 3, 2))
	wing.kind = "station"
	wing.voxel_size = 1.0
	BlueprintStore.save(wing, "Wing")
	_section_path = BlueprintStore.user_dir() + "wing.vxbp"


func _fake_store(_state: GameState, snap: Dictionary, ship_name: String, system: int, station: String, style: int, _debt := {}, _sheet := {}) -> int:
	if _list_full:
		return 0
	_stored.append({"snap": snap, "name": ship_name, "system": system, "station": station, "style": style})
	return _stored.size()


func _fill(units := STOCK) -> void:
	for item: String in Economy.ITEMS:
		_station.storage[item] = units


func _have() -> Dictionary:
	var out := {}
	for item: String in Economy.ITEMS:
		out[item] = _station.amount(item)
	return out


func _same(a: Dictionary, b: Dictionary) -> bool:
	for k: Variant in a.keys() + b.keys():
		if absf((a.get(k, 0.0) as float) - (b.get(k, 0.0) as float)) > 0.001:
			return false
	return true


## `before` less what the storage holds now.
func _gone(before: Dictionary) -> Dictionary:
	var out := {}
	for item: String in before:
		var d := (before[item] as float) - _station.amount(item)
		if absf(d) > 0.001:
			out[item] = d
	return out


func _job(i := 0) -> Dictionary:
	var v := _yard.view()
	return v[i] if i < v.size() else {}


func _clear() -> void:
	while not _yard.view().is_empty():
		_yard.cancel(0)
	_stored.clear()
	_list_full = false
	_station.shipyard_level = 1
	_fill()


func _done() -> int:
	return _job().get("done", -1) as int


# --- tests ------------------------------------------------------------------------------------------

func _test_level_costs() -> void:
	var want: Array[Dictionary] = [
		{Economy.STEEL: 120.0, Economy.PARTS: 40.0},
		{Economy.STEEL: 300.0, Economy.PARTS: 80.0, Economy.TITANIUM: 60.0, Economy.ALLOY: 30.0},
		{Economy.STEEL: 600.0, Economy.ALLOY: 120.0, Economy.ELECTRONICS: 60.0},
		{Economy.STEEL: 1200.0, Economy.ALLOY: 300.0, Economy.ELECTRONICS: 160.0, Economy.IRIDIUM: 80.0},
	]
	for i in want.size():
		var got := Economy.shipyard_upgrade_cost(i + 1)
		_check("levels: cost of level %d" % (i + 2), _same(got, want[i]), str(got))
	_check("levels: nothing above the top", Economy.shipyard_upgrade_cost(Economy.SHIPYARD_MAX_LEVEL).is_empty())


func _test_bill() -> void:
	_clear()
	for item: String in _station.storage.keys():
		if not Economy.ITEMS.has(item):
			_station.storage[item] = 0.0  # kits: build mode would take them instead of the materials
	var clip := BlueprintStore.load_clip(_ship_path)
	var data := clip.cells_at(Vector3i.ZERO)
	var cells: Array[Vector3i] = data["cells"]
	var charged := _m.build.plan_cost(cells, data["ids"] as PackedByteArray, data["rots"] as PackedByteArray)
	var bill := YardJobs.bill(clip.mesh_grid())
	_check("bill: what build mode charges for the same blocks", not bill.is_empty() and _same(bill, charged), "%s vs %s" % [bill, charged])
	var g := clip.mesh_grid()
	var each := 0.0
	for i in g.cells.size():
		if g.cells[i] != 0:
			each += Economy.cost_of(g.cells[i]).get(Economy.STEEL, 0.0) as float
	_check("bill: the module counts once, its fillers nothing", (bill[Economy.STEEL] as float) <= each and g.count_of(Blocks.THRUSTER_RING) == 8,
			"%s of %s, %d ring cells" % [bill[Economy.STEEL], each, g.count_of(Blocks.THRUSTER_RING)])


func _test_refusals() -> void:
	_clear()
	_check("refuse: no such file", _yard.start(BlueprintStore.user_dir() + "nothing.vxbp", 0, "") != "" and _yard.view().is_empty())
	_check("refuse: a station design is no ship", _yard.start(_section_path, 0, "") != "" and _yard.view().is_empty())
	var bare := VoxelGrid.new(3, 3, 3)
	for i in 3:
		bare.set_at(i, 0, 0, Blocks.HULL)
	_check("refuse: no thrusters", _yard.problem(bare, 0.5) == "No thrusters", _yard.problem(bare, 0.5))
	var huge := VoxelGrid.new(3, 3, 90)
	for z in 90:
		huge.set_at(1, 1, z, Blocks.HULL)
	huge.set_at(0, 1, 0, Blocks.THRUSTER)
	_check("refuse: too long for the yard level", _yard.problem(huge, 0.5).begins_with("Too big"), _yard.problem(huge, 0.5))
	_check("refuse: a design that fits", _yard.problem(BlueprintStore.load_clip(_ship_path).mesh_grid(), 0.5) == "",
			_yard.problem(BlueprintStore.load_clip(_ship_path).mesh_grid(), 0.5))
	var big := VoxelGrid.new(9, 9, 24)
	for z in 24:
		big.set_at(0, 0, z, Blocks.HULL)
	Modules.stamp(big, Vector3i(4, 4, 12), Blocks.THRUSTER_L, 0)
	var level := _station.shipyard_level
	_station.shipyard_level = Economy.SHIPYARD_MAX_LEVEL
	_check("refuse: a block he has not earned, with who gives it", _yard.problem(big, 0.5) == "Locked: Large thruster (Shipwrights 25)",
			_yard.problem(big, 0.5))
	_m.state.reputation["shipwrights"] = 25
	_check("refuse: free once he has", not _yard.problem(big, 0.5).begins_with("Locked"), _yard.problem(big, 0.5))
	_m.state.reputation.erase("shipwrights")
	_station.shipyard_level = level
	_check("cancel: no such job", _yard.cancel(0) == "No such job" and _yard.cancel(-1) == "No such job")


func _test_waits_and_goes_on() -> void:
	_clear()
	_check("start: queued", _yard.start(_ship_path, 0, "Dart") == "" and _yard.view().size() == 1, str(_yard.view()))
	var bill := _job()["bill"] as Dictionary
	var blocks := _job()["blocks"] as int
	_check("view: a ship of its blocks, nothing done", _job()["kind"] == "ship" and _job()["name"] == "Dart" and _done() == 0 and blocks > 80, str(_job()))
	_check("view: time left at 12 blocks a second", absf((_job()["left_s"] as float) - float(blocks) / 12.0) < 0.01, str(_job()["left_s"]))
	_station.storage[Economy.STEEL] = 30.0
	var before := _have()
	_yard.work(1.0)
	_check("work: 12 blocks in one second", _done() == 12, str(_done()))
	_yard.work(100.0)
	_check("waits: stops and says for what", _done() < blocks and _job()["missing"] == Economy.STEEL and _station.amount(Economy.STEEL) < 10.0, str(_job()))
	_check("waits: the storage gave what the job holds", _same(_gone(before), _job()["taken"] as Dictionary), "%s %s" % [_gone(before), _job()["taken"]])
	var stopped := _have()
	var at := _done()
	_yard.work(100.0)
	_check("waits: takes nothing more", _done() == at and _same(_have(), stopped))
	_station.storage[Economy.STEEL] = STOCK
	before = _have()
	_yard.work(100.0)
	_check("goes on: finished and on the list", _yard.view().is_empty() and _stored.size() == 1, str(_yard.view()))
	var taken := _gone(before)
	_check("goes on: took the rest of the bill", (taken[Economy.STEEL] as float) > 0.0
			and absf((taken[Economy.STEEL] as float) + 30.0 - (stopped[Economy.STEEL] as float) - (bill[Economy.STEEL] as float)) < 0.001, str(taken))
	if _stored.is_empty():
		return
	var e := _stored[0]
	var snap := e["snap"] as Dictionary
	var g := GridCodec.decode(snap.get("grid", {}) as Dictionary)
	_check("finished: at home, under its name", e["name"] == "Dart" and e["station"] == "home" and e["system"] == _m.state.galaxy.home_id, str([e["name"], e["station"], e["system"]]))
	_check("finished: the whole hull with a core", g != null and g.count == blocks and g.count_of(Blocks.CORE) > 0 and g.count_of(Blocks.THRUSTER_M) == 1)
	var holder := GameState.new_game(1)
	holder.ship = snap
	var r := SaveGame.restore_ship(holder)
	_check("finished: boards like a saved ship", not r.is_empty() and r["design"] != null and (r["voxel_size"] as float) == 0.5
			and g.get_at(floori((r["cockpit"] as Vector3).x), floori((r["cockpit"] as Vector3).y), floori((r["cockpit"] as Vector3).z)) == Blocks.CORE, str(r.keys()))


func _test_full_list() -> void:
	_clear()
	_list_full = true
	_yard.start(_ship_path, 0, "Waiting")
	_yard.work(1000.0)
	_check("full list: the finished ship waits at the yard", _yard.view().size() == 1 and _done() == _job()["blocks"]
			and _job()["missing"] == YardJobs.FULL_LIST, str(_yard.view()))
	_list_full = false
	_yard.work(0.1)
	_check("full list: goes on the list when there is room", _yard.view().is_empty() and _stored.size() == 1, str(_yard.view()))


func _test_cancel() -> void:
	_clear()
	_station.storage[Economy.STEEL] = 30.0
	var before := _have()
	_yard.start(_ship_path, 0, "A")
	_yard.start(_ship_path, 0, "B")
	_yard.work(100.0)
	_check("queue: the second waits behind the first", _yard.view().size() == 2 and _done() > 0 and (_job(1)["done"] as int) == 0, str(_yard.view()))
	_check("cancel: ok", _yard.cancel(0) == "" and _yard.view().size() == 1 and _job()["name"] == "B")
	_check("cancel: the storage is as before", _same(_have(), before), "%s vs %s" % [_have(), before])
	# More than the storage holds comes back in full.
	_clear()
	_yard.start(_ship_path, 0, "C")
	_yard.work(5.0)
	var cap := _station.capacity()
	_station.storage[Economy.STEEL] = cap
	var taken := (_job()["taken"] as Dictionary)[Economy.STEEL] as float
	_yard.cancel(0)
	_check("cancel: nothing is cut off by the capacity", absf(_station.amount(Economy.STEEL) - cap - taken) < 0.001, "%f %f %f" % [_station.amount(Economy.STEEL), cap, taken])


func _test_long_call() -> void:
	_clear()
	_station.storage[Economy.STEEL] = 55.0
	_yard.start(_ship_path, 0, "Long")
	_yard.work(6.0)
	var done := _done()
	var left := _have()
	_clear()
	_station.storage[Economy.STEEL] = 55.0
	_yard.start(_ship_path, 0, "Short")
	for i in 360:
		_yard.work(1.0 / 60.0)
	_check("long call: the same as many short ones", _done() == done and _same(_have(), left) and done > 30, "%d/%d %s %s" % [done, _done(), left, _have()])


func _test_save_load() -> void:
	_clear()
	_yard.start(_ship_path, 0, "Saved")
	var before := _have()
	_yard.work(3.0)
	var done := _done()
	var text := JSON.stringify(_m.state.to_dict())
	var loaded := GameState.from_dict(JSON.parse_string(text) as Dictionary)
	_m.state.yard = loaded.yard
	_yard.work(0.0)
	_check("save: the job is where it was", _done() == done and done == 36 and _job()["name"] == "Saved", str(_yard.view()))
	var bill := _job()["bill"] as Dictionary
	_yard.work(1000.0)
	_check("save: finishes after loading", _yard.view().is_empty() and _stored.size() == 1)
	_check("save: paid the bill once", _same(_gone(before), bill), "%s vs %s" % [_gone(before), bill])


func _test_copy_of_flown() -> void:
	_clear()
	_station.shipyard_level = Economy.SHIPYARD_MAX_LEVEL
	var p := _m.player
	var blocks := p.design.count if p.design != null else p.grid.count
	var before := _have()
	var why := _yard.start("", 0, "Twin")
	_check("copy: of the ship he flies", why == "", why)
	_yard.work(1000.0)
	_check("copy: built and stored", _stored.size() == 1, str(_yard.view()))
	if _stored.size() == 1:
		var g := GridCodec.decode((_stored[0]["snap"] as Dictionary)["grid"] as Dictionary)
		_check("copy: same blocks, no items", g.count == blocks and g.items.is_empty(), "%d vs %d" % [g.count, blocks])
	_check("copy: cost its bill", not _gone(before).is_empty())
	await _frames(1)


func _test_away() -> void:
	_clear()
	_yard.start(_ship_path, 0, "Away")
	_yard.work(1.0)
	_m.detach_home()
	_m.state.world_time += 4.0
	_check("away: nothing happens before he is back", _done() == 12, str(_done()))
	_m.attach_home()
	_check("away: the whole absence at once", _done() == 60, str(_done()))
	_m.detach_home()
	_m.state.world_time += 10000.0
	_m.attach_home()
	_check("away: finished while he was gone", _yard.view().is_empty() and _stored.size() == 1, str(_yard.view()))
	await _frames(2)


func _test_station_process() -> void:
	_clear()
	_yard.start(_ship_path, 0, "Home")
	_station.set_physics_process(true)
	await _frames(30)
	_station.set_physics_process(false)
	_check("at home: the station's process drives the work", _done() >= 4, str(_done()))


func _test_picture() -> void:
	_clear()
	_yard.start(_ship_path, 0, "Seen")
	_yard.work(4.0)
	await _frames(20)
	var site := _yard.site
	_check("picture: at the station", is_instance_valid(site) and site.is_inside_tree())
	if not is_instance_valid(site):
		return
	_check("picture: the laid blocks and no more", site.shown_blocks() == 48, str(site.shown_blocks()))
	_check("picture: not a ship and not a voxel body", site.find_children("*", "VoxelBody", true, false).is_empty())
	_check("picture: a box keeps ships out", site.find_children("*", "StaticBody3D", true, false).size() == 1)
	_check("picture: welding while it grows", site.welding())
	var reach := 0.5 * Vector3(_station.grid.sx, _station.grid.sy, _station.grid.sz).length() * _station.voxel_size
	_check("picture: beside the station, clear of it", site.hull_centre().distance_to(_station.com_world()) > reach, str(site.hull_centre()))
	for item: String in Economy.ITEMS:
		_station.storage[item] = 0.0
	_yard.work(1.0)
	await _frames(3)
	_check("picture: dark while it waits", not site.welding())
	_fill()
	_yard.work(1000.0)
	await _frames(3)
	_check("picture: gone with the finished ship", not is_instance_valid(_yard.site))


## A free spot above a block of the station where the wing fits and touches: the paste cell.
func _spot() -> Vector3i:
	var g := _station.grid
	for y in range(g.sy - 1, -1, -1):
		for z in g.sz:
			for x in g.sx:
				if g.get_at(x, y, z) == 0:
					continue
				var free := true
				for dy in range(1, 7):
					for dz in range(-1, 2):
						for dx in range(-1, 2):
							free = free and g.get_at(x + dx, y + dy, z + dz) == 0
				if free:
					return Vector3i(x - 1, y + 1, z - 1)
	return Vector3i(-1, -1, -1)


func _station_count() -> int:
	return _station.grid.count


func _test_section() -> void:
	_clear()
	_station.shipyard_level = Economy.SHIPYARD_MAX_LEVEL
	var at := _spot()
	_check("section: found a spot", at.y >= 0)
	var off := BuildUndo.offset_of(_station)
	var stable := at + off
	var blocks_before := _station_count()
	var before := _have()
	_check("section: refused in mid air", _yard.start_section(_section_path, at + Vector3i(0, 40, 0), 0, "") != "" and _yard.view().is_empty())
	var why := _yard.start_section(_section_path, at, 0, "Wing")
	_check("section: queued", why == "" and _job()["kind"] == "section", why)
	if why != "":
		return
	var clip := BlueprintStore.load_clip(_section_path)
	var n := clip.count()
	var bill := _job()["bill"] as Dictionary
	_check("section: its blocks and bill", _job()["blocks"] == n and _same(bill, YardJobs.bill(clip.mesh_grid())), str(_job()))
	_check("section: nothing placed or taken at the start", _station_count() == blocks_before and _same(_have(), before))
	# What it hangs on is gone (moved into mid air here): it waits, nothing floats in space and nothing is paid.
	var cell := (_m.state.yard["jobs"][0] as Dictionary)["cell"] as Array
	cell[1] = (cell[1] as int) + 40
	_yard.work(10.0)
	_check("section: without a hold it waits", _done() == 0 and _job()["missing"] == YardJobs.NO_HOLD
			and _station_count() == blocks_before and _same(_have(), before), str(_job()))
	cell[1] = (cell[1] as int) - 40
	await _idle(20)
	_check("section: a ghost of what is missing", is_instance_valid(_yard.site) and _yard.site.shown_blocks() == n, str(_yard.site.shown_blocks() if is_instance_valid(_yard.site) else -1))
	_yard.work(0.1)
	_check("section: blocks go in a few times a second, not every frame", _done() == 0 and _station_count() == blocks_before, str(_done()))
	_yard.work(0.2)
	var half := _done()
	_check("section: grows block by block", half > 0 and half < n and _station_count() == blocks_before + half, "%d %d" % [half, _station_count() - blocks_before])
	await _idle(10)
	_check("section: the ghost shrinks", is_instance_valid(_yard.site) and _yard.site.shown_blocks() == n - half, str(n - half))
	# Cancel: what stands stays, nothing is given back twice.
	var held := _have()
	_yard.cancel(0)
	_check("section: cancel keeps what stands and what it cost", _station_count() == blocks_before + half and _same(_have(), held))
	# Again: the standing part is left out as in a paste, one more cell gets taken meanwhile.
	before = _have()
	why = _yard.start_section(_section_path, stable - BuildUndo.offset_of(_station), 0, "Wing")
	_check("section: the rest is queued", why == "" and _job()["blocks"] == n - half, why + str(_yard.view()))
	var origin := stable - BuildUndo.offset_of(_station)
	var taken_cell := Vector3i(-1, -1, -1)
	var data := clip.cells_at(origin)
	var cells: Array[Vector3i] = data["cells"]
	var ids: PackedByteArray = data["ids"]
	for k in cells.size():
		var c := cells[k]
		if ids[k] == Blocks.S_HULL and c.y == origin.y + 2 and _station.grid.get_at(c.x, c.y, c.z) == 0:
			taken_cell = c
			break
	var in_way: Array[Vector3i] = [taken_cell]
	var taken_stable := taken_cell + BuildUndo.offset_of(_station)
	_station.place_cells(in_way, PackedByteArray([Blocks.ACCENT]), PackedByteArray([0]), PackedByteArray([0]))
	bill = (_job()["bill"] as Dictionary).duplicate()
	for item: String in Economy.cost_of(Blocks.S_HULL):
		bill[item] = (bill[item] as float) - (Economy.cost_of(Blocks.S_HULL)[item] as float)
	_yard.work(1000.0)
	_check("section: done", _yard.view().is_empty(), str(_yard.view()))
	_check("section: the occupied cell is skipped and not paid", _same(_gone(before), bill), "%s vs %s" % [_gone(before), bill])
	off = BuildUndo.offset_of(_station)
	var wrong := 0
	data = clip.cells_at(stable - off)
	cells = data["cells"]
	ids = data["ids"]
	for k in cells.size():
		var want := int(ids[k])
		if cells[k] + off == taken_stable:
			want = Blocks.ACCENT
		if _station.grid.get_at(cells[k].x, cells[k].y, cells[k].z) != want:
			wrong += 1
	_check("section: stands cell for cell", wrong == 0, "%d wrong" % wrong)
	_check("section: connected, one more block each", _station_count() == blocks_before + n and _station.is_alive(), "%d" % (_station_count() - blocks_before))
	await _frames(3)


func _test_level_parts() -> void:
	_clear()
	_m.state.yard.erase("level_goods")
	for item: String in Economy.ITEMS:
		_station.storage[item] = 0.0
	_station.storage[Economy.STEEL] = 50.0
	var got := _yard.deliver_level(Economy.STEEL, 30.0)
	_check("level: a part delivery", got == 30.0 and _station.amount(Economy.STEEL) == 20.0 and _station.shipyard_level == 1, str(got))
	var p := _yard.level_progress()
	_check("level: progress is kept", p["level"] == 2 and (p["given"] as Dictionary)[Economy.STEEL] == 30.0 and (p["need"] as Dictionary)[Economy.STEEL] == 120.0, str(p))
	_check("level: an item it does not need is not taken", _yard.deliver_level(Economy.CRYSTAL, 10.0) == 0.0)
	var text := JSON.stringify(_m.state.to_dict())
	_m.state.yard = GameState.from_dict(JSON.parse_string(text) as Dictionary).yard
	_check("level: the deliveries are saved", ((_yard.level_progress()["given"] as Dictionary)[Economy.STEEL] as float) == 30.0)

	# The upgrade key of build mode delivers what the storage has and says what is still missing.
	_station.storage[Economy.STEEL] = 100.0
	_station.storage[Economy.PARTS] = 10.0
	_m.player.global_position = _station.com_world() + Vector3(0, 0, 30)
	_check("level: build mode opens", _m.build.enter())
	if _m.build.target == _station:
		_m.build.switch_target()
	var raised := _m.build.upgrade_shipyard()
	_check("level key: delivers and says what is missing", not raised and _station.shipyard_level == 1 and _station.amount(Economy.STEEL) == 10.0
			and _station.amount(Economy.PARTS) == 0.0 and _m.build.message.contains("30 ") and not _m.build.message.contains("Steel"), _m.build.message)
	_station.storage[Economy.PARTS] = 100.0
	raised = _m.build.upgrade_shipyard()
	_check("level key: the last part raises the level", raised and _station.shipyard_level == 2 and _station.amount(Economy.PARTS) == 70.0, _m.build.message)
	_check("level: the next one starts empty", _yard.level_progress()["level"] == 3 and (_yard.level_progress()["given"] as Dictionary).is_empty())
	_m.build.leave()
	_station.shipyard_level = Economy.SHIPYARD_MAX_LEVEL
	_check("level: nothing above the top", _yard.level_progress().is_empty() and _yard.deliver_level(Economy.STEEL, 1.0) == 0.0)
