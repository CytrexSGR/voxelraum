extends SceneTree
## The workshop of the home station (docs/plan-sandbox-2-items.md, lane W): every intact assembler is a bench, a job takes
## its bill at the start and finishes on its own, also while the player is away; taking parts apart teaches plans.
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_workshop.gd

const GREY := "shield_m:0:standard"
const GREEN_L := "shield_l:1:"
const RED := "cannon_m:3:long"

var _failed := 0
var _holder: Node3D
var _notes: Array[String] = []


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	Tuning.g().unlimited_storage = false
	_run()


## Core, a keel and one module per entry of `blocks`; an empty storage.
func _station(blocks: Array[int]) -> Station:
	var g := VoxelGrid.new(blocks.size() * 6 + 3, 8, 5)
	g.set_at(0, 0, 2, Blocks.CORE)
	for x in range(1, g.sx):
		g.set_at(x, 0, 2, Blocks.S_HULL)
	for i in blocks.size():
		Modules.stamp(g, Vector3i(i * 6 + 3, 1, 2), blocks[i], 0)
	var s := Station.new()
	_holder.add_child(s)
	s.setup_station({"grid": g, "voxel_size": 1.0})
	s.storage.clear()
	for item: String in Economy.ITEMS:
		s.storage[item] = 0.0
	s.workshop.notice.connect(func(t: String) -> void: _notes.append(t))
	return s


func _stock(s: Station, id: String, n := 1) -> void:
	var bill := Items.bill(id)
	for item: String in bill:
		s.storage[item] = s.amount(item) + (bill[item] as float) * n


func _queue(s: Station) -> String:
	var out := ""
	for j in s.workshop.jobs:
		out += "%s %.2f;" % [j["id"], j["left_s"]]
	return out


func _run() -> void:
	await process_frame
	VoxelBody.async_meshing = false
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder
	_test_known()
	_test_start()
	_test_cancel()
	_test_tick()
	_test_dismantle()
	_test_save()
	_test_station_runs()
	_test_away()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _test_known() -> void:
	var state := GameState.new()
	var known := Workshop.known(state)
	var want := 0
	for base in Items.bases():
		want += 1 + Items.variants(base).size()
	_check("known: grey and every green of every base", known.size() == want and known.has(GREY)
		and known.has("cannon_m:1:long") and not known.has(RED), "%d of %d" % [known.size(), want])
	state.item_plans.append(RED)
	_check("known: a plan adds its type", Workshop.known(state).has(RED) and Workshop.known(state).size() == want + 1)


func _test_start() -> void:
	var state := GameState.new()
	var bare := _station([Blocks.REFINERY])
	_stock(bare, GREY)
	_check("start: no assembler", bare.workshop.benches() == 0
		and bare.workshop.problem(state, GREY) == "No assembler: build a Fabricator"
		and bare.workshop.start(state, GREY) != "" and bare.workshop.jobs.is_empty(), bare.workshop.problem(state, GREY))
	var s := _station([Blocks.ASSEMBLER, Blocks.ASSEMBLER])
	_check("start: one bench per assembler", s.workshop.benches() == 2, str(s.workshop.benches()))
	_check("start: no plan", s.workshop.problem(state, RED) == "No plan for this"
		and s.workshop.problem(state, "nonsense") == "No plan for this", s.workshop.problem(state, RED))
	var bill := Items.bill(GREY)
	var keys := bill.keys()
	var first := keys[0] as String
	_stock(s, GREY)
	s.storage[first] = (bill[first] as float) - 3.0
	var why := s.workshop.problem(state, GREY)
	_check("start: the missing good with its amount", why == "Needs 3 %s more" % Items.name_of(first), why)
	for item: String in bill:
		s.storage[item] = 0.0
	why = s.workshop.problem(state, GREY)
	var all := true
	for item: String in bill:
		all = all and why.contains("%d %s" % [ceili(bill[item] as float), Items.name_of(item)])
	_check("start: every missing good is named", all and why.begins_with("Needs ") and why.ends_with(" more"), why)
	_stock(s, GREY, 2)
	s.storage[first] = s.amount(first) - 1.0
	_check("start: a batch is whole or nothing", s.workshop.start(state, GREY, 2) != "" and s.workshop.jobs.is_empty()
		and s.amount(first) == (bill[first] as float) * 2.0 - 1.0, _queue(s))
	s.storage[first] = s.amount(first) + 1.0
	s.set_factory_keep(first, 1.0e6)
	_check("start: takes the bill at once, whatever the reserve floor", s.workshop.start(state, GREY, 2) == ""
		and s.workshop.jobs.size() == 2 and s.amount(first) == 0.0, "%s %s" % [_queue(s), s.storage])
	_check("start: nothing for a count below one", s.workshop.start(state, GREY, 0) != "" and s.workshop.jobs.size() == 2)
	_stock(s, GREY, 19)
	_check("start: the queue takes 20", s.workshop.start(state, GREY, 19) == "The queue is full"
		and s.workshop.start(state, GREY, 18) == "" and s.workshop.jobs.size() == 20
		and s.workshop.problem(state, GREY) == "The queue is full", str(s.workshop.jobs.size()))
	state.item_plans.append(RED)
	var t := _station([Blocks.ASSEMBLER])
	var times: Array[float] = []
	for id: String in ["shield_m:0:standard", "cannon_m:1:long", "shield_l:0:standard", "cannon_s:0:standard", RED,
			"cannon_m:4:long"]:
		state.item_plans.append(id)
		_stock(t, id)
		t.workshop.start(state, id)
		times.append(t.workshop.jobs.back()["total_s"] as float if not t.workshop.jobs.is_empty() else 0.0)
	_check("start: time by tier and size", times == ([20.0, 45.0, 40.0, 10.0, 150.0, 240.0] as Array[float]), str(times))


func _test_cancel() -> void:
	var state := GameState.new()
	var s := _station([Blocks.ASSEMBLER])
	_stock(s, GREY, 2)
	var before := s.storage.duplicate()
	s.workshop.start(state, GREY, 2)
	s.workshop.tick(5.0)
	_check("cancel: no such job", s.workshop.cancel(2) == "No such job" and s.workshop.cancel(-1) == "No such job")
	_check("cancel: a running and a waiting job give the bill back", s.workshop.cancel(0) == ""
		and s.workshop.cancel(0) == "" and s.workshop.jobs.is_empty() and s.storage == before, str(s.storage))
	s.workshop.start(state, GREY, 2)
	for item: String in Items.bill(GREY):
		s.storage[item] = s.capacity()
	s.workshop.cancel(0)
	var first := Items.bill(GREY).keys()[0] as String
	_check("cancel: also over the capacity", s.amount(first) == s.capacity() + (Items.bill(GREY)[first] as float),
		str(s.amount(first)))
	var c := _station([Blocks.ASSEMBLER])
	c.free_build = true
	_check("creative: nothing is taken or given back", c.workshop.start(state, GREY) == ""
		and c.workshop.cancel(0) == "" and c.amount(first) == 0.0, str(c.storage))


func _test_tick() -> void:
	var state := GameState.new()
	var s := _station([Blocks.ASSEMBLER, Blocks.ASSEMBLER])
	for id: String in [GREY, "shield_l:0:standard", GREY]:
		_stock(s, id)
		s.workshop.start(state, id)
	_notes.clear()
	s.workshop.tick(19.0)
	_check("tick: the first two run, the third waits",
		_queue(s) == "shield_m:0:standard 1.00;shield_l:0:standard 21.00;shield_m:0:standard 20.00;", _queue(s))
	var view := s.workshop.view()
	_check("tick: the view says which run", view.size() == 3 and view[0]["running"] as bool
		and view[1]["running"] as bool and not (view[2]["running"] as bool), str(view))
	s.workshop.tick(1.0)
	_check("tick: a finished part lies in the storage, the next starts", s.amount(GREY) == 1.0
		and _queue(s) == "shield_l:0:standard 20.00;shield_m:0:standard 20.00;", _queue(s))
	_check("tick: a notice", _notes == (["Workshop: Grey Shield M is ready"] as Array[String]), str(_notes))

	var ids: Array[String] = [GREY, "shield_l:0:standard", "cannon_s:0:standard", GREY, "cannon_m:1:long"]
	var big := _station([Blocks.ASSEMBLER, Blocks.ASSEMBLER])
	var small := _station([Blocks.ASSEMBLER, Blocks.ASSEMBLER])
	for st: Station in [big, small]:
		for id in ids:
			_stock(st, id)
			st.workshop.start(state, id)
	big.workshop.tick(33.0)
	for _i in 33 * 60:
		small.workshop.tick(1.0 / 60.0)
	_check("tick: one long tick is many short ones, half way", _queue(big) == _queue(small) and big.storage == small.storage,
		"%s | %s" % [_queue(big), _queue(small)])
	big.workshop.tick(100000.0)
	for _i in 100 * 60:
		small.workshop.tick(1.0 / 60.0)
	_check("tick: one long tick is many short ones, to the end", big.workshop.jobs.is_empty()
		and small.workshop.jobs.is_empty() and big.storage == small.storage and big.amount(GREY) == 2.0, str(big.storage))

	# A full storage of a limited station still takes the finished part.
	var full := _station([Blocks.ASSEMBLER])
	_stock(full, GREY)
	full.workshop.start(state, GREY)
	full.storage[GREY] = full.capacity()
	full.workshop.tick(20.0)
	_check("tick: a part comes over the capacity", full.amount(GREY) == full.capacity() + 1.0, str(full.amount(GREY)))

	# Without an assembler the jobs wait.
	var lost := _station([Blocks.ASSEMBLER])
	_stock(lost, GREY)
	lost.workshop.start(state, GREY)
	var cells: Array[Vector3i] = []
	for i in lost.grid.cells.size():
		if lost.grid.cells[i] != 0 and lost.grid.coords(i).y > 0:
			cells.append(lost.grid.coords(i))
	lost.remove_cells(cells)
	lost.workshop.tick(100.0)
	_check("tick: without an assembler the job waits", lost.workshop.benches() == 0 and _queue(lost) == GREY + " 20.00;"
		and lost.amount(GREY) == 0.0, "%d %s" % [lost.workshop.benches(), _queue(lost)])


func _test_dismantle() -> void:
	var state := GameState.new()
	var bare := _station([Blocks.REFINERY])
	bare.storage[RED] = 1.0
	_check("dismantle: needs an assembler", bare.workshop.dismantle(state, RED) == "No assembler: build a Fabricator"
		and bare.amount(RED) == 1.0)
	var s := _station([Blocks.ASSEMBLER])
	_check("dismantle: nothing to take", s.workshop.dismantle(state, RED) != "" and s.workshop.to_dict().is_empty())
	s.storage[RED] = 4.0
	_notes.clear()
	_check("dismantle: one part for half of its bill", s.workshop.dismantle(state, RED) == "" and s.amount(RED) == 3.0)
	var ok := true
	for item: String in Items.scrap(RED):
		ok = ok and s.amount(item) == (Items.scrap(RED)[item] as float)
	_check("dismantle: the scrap", ok and not Items.scrap(RED).is_empty(), str(s.storage))
	s.workshop.dismantle(state, RED)
	_check("dismantle: two are no plan yet", not state.item_plans.has(RED) and _notes.is_empty())
	s.workshop.dismantle(state, RED)
	_check("dismantle: the third teaches the plan", Array(state.item_plans) == [RED]
		and _notes == (["Plan learned: Red Cannon M, long"] as Array[String]) and s.workshop.to_dict().is_empty(), str(_notes))
	s.workshop.dismantle(state, RED)
	_check("dismantle: a known plan is not counted again", state.item_plans.size() == 1 and _notes.size() == 1
		and s.workshop.to_dict().is_empty() and not s.storage.has(RED), str(s.storage))
	s.storage["cannon_m:1:long"] = 3.0
	for i in 3:
		s.workshop.dismantle(state, "cannon_m:1:long")
	_check("dismantle: green teaches nothing", state.item_plans.size() == 1 and s.workshop.to_dict().is_empty())


func _test_save() -> void:
	var state := GameState.new()
	var s := _station([Blocks.ASSEMBLER])
	_check("save: an idle workshop writes no key", not s.factory_snapshot().has("workshop"))
	s.storage[RED] = 2.0
	s.workshop.dismantle(state, RED)
	_check("save: a count alone is written", s.factory_snapshot().has("workshop"))
	_stock(s, GREY, 2)
	s.workshop.start(state, GREY, 2)
	s.workshop.tick(7.5)
	var snap: Variant = JSON.parse_string(JSON.stringify(s.factory_snapshot()))
	var t := _station([Blocks.ASSEMBLER])
	t.apply_factory(snap as Dictionary)
	_check("save: jobs and counts come back", _queue(t) == _queue(s) and t.workshop.to_dict() == s.workshop.to_dict(),
		"%s | %s" % [t.workshop.to_dict(), s.workshop.to_dict()])
	t.apply_factory({"off": [], "keep": {}})
	_check("save: an old snapshot is empty", t.workshop.jobs.is_empty() and t.workshop.to_dict().is_empty())
	t.apply_factory({"workshop": {"jobs": [1, {"id": "nonsense", "left_s": 1.0, "total_s": 2.0}, {"id": GREY},
		{"id": GREY, "left_s": "x", "total_s": 20.0}, {"id": GREY, "left_s": 99.0, "total_s": 20.0}],
		"taken": {"nonsense": 1, RED: "two", GREY: 2, "cannon_m:4:long": 2}}})
	_check("save: broken data is skipped", _queue(t) == GREY + " 20.00;"
		and (t.workshop.to_dict().get("taken", {}) as Dictionary) == {"cannon_m:4:long": 2}, str(t.workshop.to_dict()))
	t.apply_factory({"workshop": {"jobs": "no", "taken": []}})
	_check("save: a broken shape is empty", t.workshop.to_dict().is_empty())
	# A station that is set up anew (the home was lost) starts with an empty workshop, like its storage.
	s.setup_station({"grid": s.grid, "voxel_size": 1.0})
	_check("save: a new setup drops jobs and counts", s.workshop.to_dict().is_empty())


func _test_station_runs() -> void:
	var state := GameState.new()
	var s := _station([Blocks.ASSEMBLER])
	_stock(s, GREY)
	s.workshop.start(state, GREY)
	for _i in 60:
		s._physics_process(1.0 / 60.0)
	_check("station: works in its own process", absf((s.workshop.jobs[0]["left_s"] as float) - 19.0) < 0.001, _queue(s))
	_check("station: the bench lamp works", s.fx != null)
	s.fx.refresh()
	var cell := s.producer_anchors(Blocks.ASSEMBLER)[0]
	var col := s.fx.lamp_of(cell).get_instance_shader_parameter("state_col") as Vector3
	var run := Roles.FACTORY_RUN_DEFAULT
	_check("station: the lamp of a busy bench shows work", col.is_equal_approx(Vector3(run.r, run.g, run.b)), str(col))
	s.workshop.cancel(0)
	s.fx.refresh()
	col = s.fx.lamp_of(cell).get_instance_shader_parameter("state_col") as Vector3
	_check("station: and waits again without a job", not col.is_equal_approx(Vector3(run.r, run.g, run.b)), str(col))


## While he is away the keeper carries the work on; raids take whole parts only.
func _test_away() -> void:
	var state := GameState.new()
	var events := WorldEvents.new()
	var said: Array[String] = []
	events.notify.connect(func(t: String, _l: int, _a: String) -> void: said.append(t))
	var s := _station([Blocks.ASSEMBLER])
	_stock(s, GREY)
	s.workshop.start(state, GREY)
	var k := HomeKeeper.new()
	_holder.add_child(k)
	k.events = events
	k.station = s
	k.away = true
	for _i in 21 * 30:
		k.tick(1.0 / 30.0)
	_check("away: the job finishes and says so", s.amount(GREY) == 1.0 and s.workshop.jobs.is_empty()
		and said == (["Workshop: Grey Shield M is ready"] as Array[String]), "%s %s" % [_queue(s), said])
	s.storage[GREY] = 7.0
	s.storage["pirate_tech"] = 3.0
	s.storage[Economy.STEEL] = 101.0
	var r := k.resolve(0, 40)
	var loot := r.get("loot_frac", 0.0) as float
	_check("away: a raid takes whole parts and materials", loot > 0.0 and s.amount(GREY) == 7.0 - floorf(7.0 * loot)
		and s.amount("pirate_tech") == 3.0 - floorf(3.0 * loot)
		and s.amount(Economy.STEEL) == 101.0 * (1.0 - loot), "%s %s" % [loot, s.storage])
