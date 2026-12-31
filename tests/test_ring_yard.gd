extends SceneTree
## What the finished ring yard does (docs/plan-sandbox-6-works.md, E1): blocks three times as fast, the first two jobs at
## once, hulls one size above the yard's level, the second job seen in the dock of the ring yard, and a ledger over many
## runs with cancels, missing goods, the ring yard taken down and long absences in which no good is lost or doubled.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_ring_yard.gd

const STOCK := 5000.0
const RUNS := 200
const RING_AT := Vector3(0.0, 0.0, 2500.0)
const RING_YAW := 0.5

var _failed := 0
var _m: Main
var _yard: YardJobs
var _station: Station
var _stored: Array[String] = []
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
	var scratch := OS.get_user_data_dir().path_join("ring_yard")
	DirAccess.make_dir_recursive_absolute(scratch)
	BlueprintStore.dir_override = scratch.path_join("blueprints")
	_write_designs()
	_m = await MpBoot.boot(self, 1, "home", scratch)
	_yard = _m.yard
	_station = _m.station
	_yard.store_ship = _fake_store
	_station.set_physics_process(false)
	_test_size_level()
	_test_rate_and_two_jobs()
	_test_waiting_does_not_block()
	_test_third_waits()
	_test_sections_that_touch()
	_test_taken_down()
	_test_away_split()
	await _test_picture()
	_test_berth_is_free()
	await _test_page()
	_test_ledger()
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


func _fake_store(_state: GameState, _snap: Dictionary, ship_name: String, _system: int, _at: String, _style: int, _debt := {}, _sheet := {}) -> int:
	if _list_full:
		return 0
	_stored.append(ship_name)
	return _stored.size()


func _ring(on: bool, done := 0) -> void:
	var works := _m.state.works
	for i in range(works.size() - 1, -1, -1):
		if works[i]["kind"] == "yard":
			works.remove_at(i)
	if on:
		works.append({"id": "w90", "kind": "yard", "system": _m.state.galaxy.home_id, "pos": GridCodec.vec_out(RING_AT), "yaw": RING_YAW,
				"stage": GreatWorks.STAGES, "goods": {}, "weld": 0, "t": done, "to": "", "done": done})


func _fill(units := STOCK) -> void:
	for item: String in Economy.ITEMS:
		_station.storage[item] = units


func _clear() -> void:
	while not _yard.view().is_empty():
		_yard.cancel(0)
	_stored.clear()
	_list_full = false
	_station.shipyard_level = 1
	_ring(false)
	_fill()


func _job(i := 0) -> Dictionary:
	var v := _yard.view()
	return v[i] if i < v.size() else {}


func _done(i := 0) -> int:
	return _job(i).get("done", -1) as int


func _jobs() -> Array:
	return _m.state.yard.get("jobs", []) as Array


# --- spots for sections ----------------------------------------------------------------------------

## A paste cell for the wing above (`up`) or below a block of the station, clear of everything else.
func _spot(up: bool) -> Vector3i:
	var g := _station.grid
	for n in g.sy:
		var y := g.sy - 1 - n if up else n
		for z in g.sz:
			for x in g.sx:
				if g.get_at(x, y, z) == 0:
					continue
				var free := true
				for dy in range(1, 7):
					for dz in range(-1, 2):
						for dx in range(-1, 2):
							free = free and g.get_at(x + dx, y + (dy if up else -dy), z + dz) == 0
				if free:
					return Vector3i(x - 1, y + 1 if up else y - 4, z - 1)
	return Vector3i(-1, -1, -1)


## Stable cells of the station as it is.
func _cells() -> Dictionary:
	var g := _station.grid
	var off := BuildUndo.offset_of(_station)
	var out := {}
	for i in g.cells.size():
		if g.cells[i] != 0:
			out[g.coords(i) + off] = true
	return out


## Takes away again what sections added since `before` (`_cells`).
func _strip(before: Dictionary) -> void:
	var off := BuildUndo.offset_of(_station)
	var extra: Array[Vector3i] = []
	for c: Vector3i in _cells():
		if not before.has(c):
			extra.append(c - off)
	if not extra.is_empty():
		_station.remove_cells(extra)


func _queue_section(at_stable: Vector3i) -> String:
	return _yard.start_section(_section_path, at_stable - BuildUndo.offset_of(_station), 0, "Wing")


# --- tests -----------------------------------------------------------------------------------------

func _test_size_level() -> void:
	_clear()
	_check("size: no ring yard, the yard's level", YardJobs.size_level(_m.state, 1) == 1 and YardJobs.size_level(null, 3) == 3)
	_ring(true)
	_check("size: one level more with it", YardJobs.size_level(_m.state, 1) == 2 and YardJobs.size_level(_m.state, 4) == 5)
	_check("size: at the top level the top level", YardJobs.size_level(_m.state, Economy.SHIPYARD_MAX_LEVEL) == Economy.SHIPYARD_MAX_LEVEL)
	_ring(false)
	var long := VoxelGrid.new(3, 3, 45)   # 22.5 m: over a fighter, under a corvette
	for z in 45:
		long.set_at(1, 1, z, Blocks.HULL)
	long.set_at(0, 1, 0, Blocks.THRUSTER)
	_check("size: too long for level 1", _yard.problem(long, 0.5).begins_with("Too big: shipyard level 1 allows a Fighter"), _yard.problem(long, 0.5))
	_check("size: build mode says the same", _m.build.max_class().id == "fighter", _m.build.max_class().id)
	_ring(true)
	_check("size: the ring yard takes it", _yard.problem(long, 0.5) == "", _yard.problem(long, 0.5))
	var cls := _m.build.max_class()
	_check("size: build mode allows the class above", cls.player_level == 2 and _m.build.ship_block_limit() == cls.player_budget, cls.id)
	_check("size: and names the yard's real level", _m.build.too_big_text().begins_with("Ship too big: shipyard level 1 allows a %s" % cls.display_name), _m.build.too_big_text())
	_station.shipyard_level = Economy.SHIPYARD_MAX_LEVEL
	var huge := VoxelGrid.new(3, 3, 450)   # 225 m: over a capital
	for z in 450:
		huge.set_at(1, 1, z, Blocks.HULL)
	huge.set_at(0, 1, 0, Blocks.THRUSTER)
	_check("size: nothing above a capital", _yard.problem(huge, 0.5).contains("allows a Capital"), _yard.problem(huge, 0.5))
	_station.shipyard_level = 1


func _test_rate_and_two_jobs() -> void:
	_clear()
	_yard.start(_ship_path, 0, "A")
	_yard.start(_ship_path, 0, "B")
	_yard.work(1.0)
	_check("plain: one job at 12 blocks a second", _done(0) == 12 and _done(1) == 0, str(_yard.view()))
	_ring(true)
	var had := _done(0)
	_yard.work(1.0)
	_check("ring: three times as fast", _done(0) == had + 36, str(_done(0)))
	_check("ring: the second runs beside it, at the full rate", _done(1) == 36, str(_done(1)))
	_check("ring: time left at the fast rate", absf((_job(0)["left_s"] as float) - float((_job(0)["blocks"] as int) - _done(0)) / 36.0) < 0.01, str(_job(0)["left_s"]))
	var bill := _job(0)["bill"] as Dictionary
	var before := {}
	for item: String in bill:
		before[item] = _station.amount(item) + (_job(0)["taken"] as Dictionary).get(item, 0.0) + (_job(1)["taken"] as Dictionary).get(item, 0.0)
	_yard.work(1000.0)
	_check("ring: both finished", _yard.view().is_empty() and _stored == ["A", "B"], str(_stored))
	for item: String in bill:
		_check("ring: two ships cost two bills of %s" % item, absf((before[item] as float) - _station.amount(item) - 2.0 * (bill[item] as float)) < 0.001,
				"%f %f" % [before[item], _station.amount(item)])


func _test_waiting_does_not_block() -> void:
	_clear()
	_ring(true)
	var at := _spot(true)
	_check("waiting: a spot above", at.y >= 0)
	var was := _cells()
	_queue_section(at + BuildUndo.offset_of(_station))
	_yard.start(_ship_path, 0, "Behind")
	var cell := (_jobs()[0] as Dictionary)["cell"] as Array
	cell[1] = (cell[1] as int) + 40   # nothing to hang on: it waits
	_yard.work(1.0)
	_check("waiting: the job behind goes on", _done(0) == 0 and _job(0)["missing"] == YardJobs.NO_HOLD and _done(1) == 36, str(_yard.view()))
	_yard.cancel(0)
	_list_full = true
	_yard.start(_ship_path, 0, "Next")
	_yard.work(1000.0)
	_check("waiting: both at the list", _yard.view().size() == 2 and _job(0)["missing"] == YardJobs.FULL_LIST
			and _job(1)["missing"] == YardJobs.FULL_LIST, str(_yard.view()))
	_list_full = false
	_yard.work(0.1)
	_check("waiting: both go on the list", _yard.view().is_empty() and _stored.size() == 2, str(_stored))
	_strip(was)


func _test_third_waits() -> void:
	_clear()
	_ring(true)
	for n: String in ["A", "B", "C"]:
		_yard.start(_ship_path, 0, n)
	_yard.work(1.0)
	_check("third: waits", _done(2) == 0, str(_yard.view()))
	# A is cancelled: B keeps its place, C starts.
	_yard.cancel(0)
	_yard.work(1.0)
	_check("third: moves up when one goes", _done(0) == 72 and _done(1) == 36, str(_yard.view()))
	# B is done in 36 blocks' time less than C needs: C is second and goes on, nothing is lost in the change.
	var blocks := _job(0)["blocks"] as int
	_yard.work(float(blocks - 72) / 36.0 + 0.5)
	_check("third: the time runs on for the other", _yard.view().size() == 1 and _done(0) == 36 + roundi((float(blocks - 72) / 36.0 + 0.5) * 36.0),
			"%s of %d" % [_done(0), blocks])
	_clear()
	_ring(true)
	for n: String in ["A", "B", "C"]:
		_yard.start(_ship_path, 0, n)
	var each := float(blocks) / 36.0
	_yard.work(each * 1.5)
	_check("third: takes over the time the first left", _stored.size() == 2 and _done(0) == roundi(blocks * 0.5), "%s %s of %d" % [_stored, _done(0), blocks])


func _test_sections_that_touch() -> void:
	_clear()
	_ring(true)
	var was := _cells()
	var above := _spot(true) + BuildUndo.offset_of(_station)
	var below := _spot(false) + BuildUndo.offset_of(_station)
	_check("sections: two spots apart", _queue_section(above) == "" and _queue_section(below) == "", str(_yard.view()))
	_yard.work(0.7)
	_check("sections: apart, both grow", _done(0) > 0 and _done(1) > 0, str(_yard.view()))
	_clear()
	_ring(true)
	_strip(was)
	_check("sections: twice on the same spot", _queue_section(above) == "" and _queue_section(above) == "", str(_yard.view()))
	_yard.start(_ship_path, 0, "Beside")
	_yard.work(0.7)
	_check("sections: the later one waits", _done(0) > 0 and _done(1) == 0 and _job(1)["missing"] == YardJobs.BEFORE_IT, str(_yard.view()))
	_check("sections: it holds its place, the third waits", _done(2) == 0, str(_yard.view()))
	var before := {}
	for item: String in Economy.ITEMS:
		before[item] = _station.amount(item) + (_job(0)["taken"] as Dictionary).get(item, 0.0)
	var bill := _job(0)["bill"] as Dictionary
	var ship := _job(2)["bill"] as Dictionary
	_yard.work(1000.0)
	_check("sections: both done", _yard.view().is_empty(), str(_yard.view()))
	for item: String in bill:
		var want := (bill[item] as float) + (ship.get(item, 0.0) as float)
		_check("sections: the second found it built and paid no %s" % item, absf((before[item] as float) - _station.amount(item) - want) < 0.001,
				"%f %f, want %f" % [before[item], _station.amount(item), want])
	_strip(was)


func _test_taken_down() -> void:
	_clear()
	_ring(true)
	_yard.start(_ship_path, 0, "A")
	_yard.start(_ship_path, 0, "B")
	_yard.work(1.0)
	_ring(false)
	_yard.work(1.0)
	_check("taken down: back to one job at the plain rate", _done(0) == 48 and _done(1) == 36, str(_yard.view()))
	_ring(true)
	_yard.work(1.0)
	_check("taken down: up again, both go on", _done(0) == 84 and _done(1) == 72, str(_yard.view()))


func _test_away_split() -> void:
	_clear()
	_yard.start(_ship_path, 0, "A")
	_yard.start(_ship_path, 0, "B")
	_yard.work(0.0)
	var t0 := _m.state.world_time
	# Finished 2 s into an absence of 3 s.
	_ring(true, floori(t0) + 2)
	_m.state.yard["seen"] = floori(t0)
	_m.state.world_time = floori(t0) + 3.0
	_yard.catch_up()
	_check("away: plain until the ring yard stood, fast after", _done(0) == 24 + 36 and _done(1) == 36, str(_yard.view()))
	_m.state.world_time = t0


func _test_picture() -> void:
	_clear()
	_ring(true)
	_yard.start(_ship_path, 0, "Beside")
	_yard.start(_ship_path, 0, "Docked")
	_yard.work(1.0)
	await _idle(20)
	_check("picture: both are seen", is_instance_valid(_yard.site) and is_instance_valid(_yard.second), "")
	if not is_instance_valid(_yard.site) or not is_instance_valid(_yard.second):
		return
	var berth := RING_AT + Basis(Vector3.UP, RING_YAW) * YardJobs.BERTH
	var dock := _yard.second.hull_centre()
	_check("picture: the second grows in the dock of the ring yard", dock.distance_to(berth) < 2.0, "%s" % dock)
	_check("picture: the first stays by the station", _yard.site.hull_centre().distance_to(_station.com_world()) < 300.0, str(_yard.site.hull_centre()))
	_check("picture: the second has its blocks", _yard.second.shown_blocks() == 36, str(_yard.second.shown_blocks()))
	var docked := _yard.second
	_yard.cancel(0)
	await _idle(6)
	_check("picture: the docked one stays where it grows", _yard.site == docked and not is_instance_valid(_yard.second)
			and _yard.site.hull_centre().distance_to(berth) < 2.0, str(_yard.site.hull_centre() if is_instance_valid(_yard.site) else Vector3.ZERO))
	_yard.start(_ship_path, 0, "Third")
	_yard.work(1.0)
	await _idle(20)
	_check("picture: the new one by the station", is_instance_valid(_yard.second)
			and _yard.second.hull_centre().distance_to(_station.com_world()) < 300.0,
			str(_yard.second.hull_centre().distance_to(_station.com_world()) if is_instance_valid(_yard.second) else -1.0))
	_ring(false)
	await _idle(6)
	_check("picture: without the ring yard one, by the station", not is_instance_valid(_yard.second) and is_instance_valid(_yard.site)
			and _yard.site.hull_centre().distance_to(_station.com_world()) < 300.0, "")
	_clear()
	await _idle(3)


## The dock keeps a box of 32 x 60 x 120 m free around the berth.
func _test_berth_is_free() -> void:
	var grid := WorkShape.plan("yard").grid
	var mid := Vector3(grid.sx, grid.sy, grid.sz) * WorkShape.VOXEL_M * 0.5 + YardJobs.BERTH
	var half := Vector3(16.0, 30.0, 60.0)
	var lo := Vector3i(((mid - half) / WorkShape.VOXEL_M).floor())
	var hi := Vector3i(((mid + half) / WorkShape.VOXEL_M).ceil())
	var taken := 0
	for x in range(lo.x, hi.x):
		for y in range(lo.y, hi.y):
			for z in range(lo.z, hi.z):
				if grid.get_at(x, y, z) != 0:
					taken += 1
	_check("berth: nothing of the ring yard stands in it", taken == 0 and lo.x > 0 and hi.y < grid.sy, "%d cells" % taken)


func _find(node: Node, name_is: String) -> Node:
	return node.find_child(name_is, true, false)


func _labels(node: Node) -> String:
	var out := PackedStringArray()
	for l in node.find_children("*", "Label", true, false):
		out.append((l as Label).text)
	return "\n".join(out)


## The yard page says in one line what the ring yard adds, and shows both running jobs.
func _test_page() -> void:
	_clear()
	_yard.start(_ship_path, 0, "A")
	_yard.start(_ship_path, 0, "B")
	_m.player.global_position = _station.com_world() + Vector3(0, 0, 30)
	var body := VBoxContainer.new()
	body.size = Vector2(1400, 750)
	body.set_meta(ShipsTab.VIEW_KEY, {"sub": ShipsTab.YARD, "sel": 0, "offer": "", "confirm": -1, "renaming": false, "cargo": true,
			"scroll": {}, "cache": {}})
	root.add_child(body)
	var tab := ShipsTab.build(body, _m, _m.state, _m.player, "home", {}, func(_c: String, _a: Dictionary) -> String: return "",
			func(_t: String, _bad := false) -> void: pass)
	await _idle(3)
	tab.update_rows()
	await _idle(2)
	_check("page: no ring yard line without one", not _labels(tab).contains("Ring yard"), "")
	_check("page: only the first job has a bar", _find(tab, "JobBar") != null and _find(tab, "JobBar_1") == null)
	_ring(true)
	tab.update_rows()
	await _idle(2)
	_check("page: one line about the ring yard", _labels(tab).count("Ring yard") == 1, _labels(tab))
	_check("page: both running jobs have a bar", _find(tab, "JobBar") != null and _find(tab, "JobBar_1") != null)
	_check("page: the second is not called queued", not _labels(tab).contains("queued"), _labels(tab))
	_yard.work(1.0)
	tab.update_rows()
	_check("page: the second bar moves", _find(tab, "JobBar_1") != null and (_find(tab, "JobBar_1") as ProgressBar).value == 36.0)
	body.queue_free()
	await _idle(2)


func _test_ledger() -> void:
	_clear()
	var rng := RandomNumberGenerator.new()
	rng.seed = 2026
	var items := YardJobs.bill(BlueprintStore.load_clip(_ship_path).mesh_grid()).keys()
	for item: Variant in YardJobs.bill(BlueprintStore.load_clip(_section_path).mesh_grid()):
		if not items.has(item):
			items.append(item)
	var bad := PackedStringArray()
	var totals := {"finished": 0, "cancelled": 0, "waits": 0, "both": 0, "away": 0, "down": 0}
	for run in RUNS:
		_clear()
		var was := _cells()
		var spots: Array[Vector3i] = [_spot(true) + BuildUndo.offset_of(_station), _spot(false) + BuildUndo.offset_of(_station)]
		_ring(rng.randf() < 0.8)
		var given := {}
		for item: String in Economy.ITEMS:
			_station.storage[item] = 0.0
		for item: String in items:
			_station.storage[item] = roundf(rng.randf_range(0.0, 250.0))
			given[item] = _station.amount(item)
		var live: Array[Dictionary] = []
		var built := {}
		var ships := 0
		var next := 0
		for step in 14:
			var roll := rng.randf()
			if step < 2 or roll < 0.12:
				var pick := rng.randi() % 4
				var why := ""
				if pick < 2:
					next += 1
					why = _yard.start(_ship_path, 0, "s%d" % next)
				else:
					why = _queue_section(spots[pick - 2])
				if why == "" and not _jobs().is_empty():
					live.append(_jobs()[-1] as Dictionary)
			elif roll < 0.22 and not _jobs().is_empty():
				var i := rng.randi() % _jobs().size()
				var job := _jobs()[i] as Dictionary
				if _yard.cancel(i) == "":
					totals["cancelled"] += 1
					if job["kind"] == "section":
						_add(built, job["taken"] as Dictionary)
					live = live.filter(func(j: Dictionary) -> bool: return not is_same(j, job))
			elif roll < 0.34:
				var item := items[rng.randi() % items.size()] as String
				var more := roundf(rng.randf_range(20.0, 300.0))
				_station.storage[item] = _station.amount(item) + more
				given[item] = (given[item] as float) + more
			elif roll < 0.42:
				var on := not GreatWorks.has(_m.state, "yard")
				_ring(on, floori(_m.state.world_time))
				totals["down"] += 0 if on else 1
			elif roll < 0.55:
				_m.state.yard["seen"] = _m.state.world_time
				_m.state.world_time += rng.randf_range(0.0, 20.0 * 3600.0)
				if not GreatWorks.has(_m.state, "yard") and rng.randf() < 0.3:
					_ring(true, floori(rng.randf_range(_m.state.yard["seen"] as float, _m.state.world_time)))
				_yard.catch_up()
				totals["away"] += 1
			else:
				_yard.work(rng.randf_range(0.01, 12.0))
			var queued := _jobs()
			if queued.size() > 1 and GreatWorks.has(_m.state, "yard") and (queued[1] as Dictionary)["done"] > 0:
				totals["both"] += 1
			for job: Dictionary in live.duplicate():
				if (job.get("missing", "") as String) != "":
					totals["waits"] += 1
				if queued.any(func(j: Variant) -> bool: return is_same(j, job)):
					continue
				live = live.filter(func(j: Dictionary) -> bool: return not is_same(j, job))
				totals["finished"] += 1
				_add(built, job["taken"] as Dictionary)
				if job["kind"] == "ship":
					ships += 1
					if not _same(job["taken"] as Dictionary, job["bill"] as Dictionary):
						bad.append("run %d: finished ship paid %s of %s" % [run, job["taken"], job["bill"]])
		var held := {}
		for j: Variant in _jobs():
			_add(held, (j as Dictionary)["taken"] as Dictionary)
		for item: String in Economy.ITEMS:
			var out := (built.get(item, 0.0) as float) + (held.get(item, 0.0) as float) + _station.amount(item)
			if absf(out - (given.get(item, 0.0) as float)) > 0.001 or _station.amount(item) < -0.001:
				bad.append("run %d step end: %s in %f, out %f" % [run, item, given.get(item, 0.0), out])
		if ships != _stored.size() or live.size() != _jobs().size():
			bad.append("run %d: %d ships, %d stored; %d tracked, %d queued" % [run, ships, _stored.size(), live.size(), _jobs().size()])
		_clear()
		_strip(was)
		if _cells().size() != was.size() or not _station.is_alive():
			bad.append("run %d: the station is not as before" % run)
			break
	print("ledger: ", RUNS, " runs ", totals)
	_check("ledger: goods in = goods built + goods held + goods in storage", bad.is_empty(), "\n".join(bad.slice(0, 5)))
	_check("ledger: every case happened", totals.values().all(func(n: int) -> bool: return n > 0), str(totals))


static func _add(to: Dictionary, more: Dictionary) -> void:
	for item: String in more:
		to[item] = (to.get(item, 0.0) as float) + (more[item] as float)


static func _same(a: Dictionary, b: Dictionary) -> bool:
	for k: Variant in a.keys() + b.keys():
		if absf((a.get(k, 0.0) as float) - (b.get(k, 0.0) as float)) > 0.001:
			return false
	return true
