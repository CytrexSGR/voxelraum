class_name Workshop
extends RefCounted
## The benches of a station: every assembler makes one item at a time (docs/plan-sandbox-2-items.md, lane W). It belongs to a
## `Station` (`Station.workshop`), is saved with its factory snapshot and runs on while the player is away. Parts and
## materials move through the station's storage in whole units, past its capacity: nothing made or given back is lost.

## A part is ready or a plan is learned (`HomeKeeper` shows it).
signal notice(text: String)

const MAX_JOBS := 20
## Seconds per tier; size L takes twice that, size S half.
const TIER_S: Array[float] = [20.0, 45.0, 90.0, 150.0, 240.0]
const SIZE_FACTOR := {"S": 0.5, "M": 1.0, "L": 2.0}
## Taking this many parts of one red or purple type apart teaches its plan.
const PLAN_AFTER := 3
const PLAN_FROM_TIER := 3
const EPS := 0.0001

## Running and waiting jobs in order: {"id": String, "left_s": float, "total_s": float}. The first `benches()` run.
var jobs: Array[Dictionary] = []
## Parts taken apart towards a plan: type id -> count below `PLAN_AFTER`.
var taken: Dictionary = {}
var station: Station


func _init(st: Station = null) -> void:
	station = st


## One per intact assembler; a switched-off one still has its bench.
func benches() -> int:
	if station == null or station.grid == null or not station.is_alive():
		return 0
	return Modules.units(station.grid, Blocks.ASSEMBLER)


## What he can make: grey and green of every base, and the plans in `state.item_plans`; in creative every type.
static func known(state: GameState) -> Array[String]:
	var out: Array[String] = []
	for base in Items.bases():
		out.append(Items.make_id(base, 0))
		for tier in range(1, Items.TIERS if state.creative else 2):
			for v in Items.variants(base):
				var id := Items.make_id(base, tier, v)
				if id != "":
					out.append(id)
	for id in state.item_plans:
		if Items.is_item(id) and not out.has(id):
			out.append(id)
	return out


## Seconds one `id` takes on a bench.
static func time_of(id: String) -> float:
	if id == OutpostKit.ID:
		return OutpostKit.SECONDS
	var item := Items.parse(id)
	if item.is_empty():
		return 0.0
	var size := Items._info(item["base"] as String)["size"] as String
	return TIER_S[item["tier"] as int] * (SIZE_FACTOR[size] as float)


## Parts of the type `id` already taken apart towards its plan.
func taken_apart(id: String) -> int:
	return taken.get(id, 0) as int


## Why `id` cannot be started now, "" when it can.
func problem(state: GameState, id: String) -> String:
	return _problem(state, id, 1)


func _no_bench() -> String:
	return "No assembler: build a %s" % Blocks.NAME[Blocks.ASSEMBLER]


func _problem(state: GameState, id: String, n: int) -> String:
	if benches() == 0:
		return _no_bench()
	if id != OutpostKit.ID and not known(state).has(id):   # the outpost kit needs no plan
		return "No plan for this"
	var missing: Array[String] = []
	var bill := OutpostKit.bill_of(id)
	for key: String in bill:
		var short := (bill[key] as float) * n - station.available(key)
		if short > EPS:
			missing.append("%d %s" % [ceili(short - EPS), _good_name(key)])
	if not missing.is_empty():
		var last: String = missing.pop_back()
		var head := "" if missing.is_empty() else ", ".join(missing) + " and "
		return "Needs %s%s more" % [head, last]
	if jobs.size() + n > MAX_JOBS:
		return "The queue is full"
	return ""


static func _good_name(key: String) -> String:
	var name := Items.name_of(key)
	return key.capitalize() if name == key else name


## Takes the bill of `n` pieces from the storage and queues them.
func start(state: GameState, id: String, n := 1) -> String:
	if n < 1:
		return "Nothing to make"
	var why := _problem(state, id, n)
	if why != "":
		return why
	var bill := OutpostKit.bill_of(id)
	for key: String in bill:
		bill[key] = (bill[key] as float) * n
	station.pay(bill)
	var seconds := time_of(id)
	for _i in n:
		jobs.append({"id": id, "left_s": seconds, "total_s": seconds})
	station.factory_changed.emit()
	return ""


## Gives the bill of job `i` back.
func cancel(i: int) -> String:
	if station == null or i < 0 or i >= jobs.size():
		return "No such job"
	_give(OutpostKit.bill_of(jobs[i]["id"] as String))
	jobs.remove_at(i)
	station.factory_changed.emit()
	return ""


## Takes one `id` from the storage apart for half of its bill; the third of a red or purple type teaches its plan.
func dismantle(state: GameState, id: String) -> String:
	if benches() == 0:
		return _no_bench()
	var item := Items.parse(id)
	if item.is_empty():
		return "No such part"
	var have := station.amount(id)
	if have < 1.0 - EPS:
		return "Not in the storage"
	if have - 1.0 > EPS:
		station.storage[id] = have - 1.0
	else:
		station.storage.erase(id)
	_give(Items.scrap(id))
	if (item["tier"] as int) >= PLAN_FROM_TIER and item["variant"] != Items.RELIC and not state.item_plans.has(id):
		var n := (taken.get(id, 0) as int) + 1
		if n < PLAN_AFTER:
			taken[id] = n
		else:
			taken.erase(id)
			state.item_plans.append(id)
			notice.emit("Plan learned: %s" % Items.title(id))
	station.factory_changed.emit()
	return ""


## Puts goods back past the capacity; a creative station takes and gives nothing.
func _give(goods: Dictionary) -> void:
	if station.free_build:
		return
	for key: String in goods:
		station.storage[key] = station.amount(key) + (goods[key] as float)


## `seconds` of work on the first `benches()` jobs. A bench that gets free takes the next job within the same call, so
## one long tick ends like many short ones.
func tick(seconds: float) -> void:
	if jobs.is_empty():
		return
	var n := benches()
	var rest := seconds
	while rest > 0.0 and n > 0 and not jobs.is_empty():
		var step := rest
		for i in mini(n, jobs.size()):
			step = minf(step, jobs[i]["left_s"] as float)
		rest -= step
		var done: Array[String] = []
		var i := 0
		var running := mini(n, jobs.size())
		while i < running:
			var left := (jobs[i]["left_s"] as float) - step
			if left > EPS:
				jobs[i]["left_s"] = left
				i += 1
			else:
				done.append(jobs[i]["id"] as String)
				jobs.remove_at(i)
				running -= 1
		for id in done:
			station.storage[id] = station.amount(id) + 1.0
			notice.emit("Workshop: %s is ready" % Items.name_of(id))
		if not done.is_empty():
			station.factory_changed.emit()


## The queue for UI and agents: {"id", "left_s", "total_s", "running"} in order.
func view() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var n := benches()
	for i in jobs.size():
		var row := jobs[i].duplicate()
		row["running"] = i < n
		out.append(row)
	return out


## Save data (JSON-safe), {} when there is nothing to keep.
func to_dict() -> Dictionary:
	var out := {}
	if not jobs.is_empty():
		out["jobs"] = jobs.duplicate(true)
	if not taken.is_empty():
		out["taken"] = taken.duplicate()
	return out


## Restores `to_dict` data; anything malformed is skipped.
func from_dict(d: Dictionary) -> void:
	clear()
	var list: Variant = d.get("jobs")
	if list is Array:
		for e: Variant in list as Array:
			if not (e is Dictionary):
				continue
			var job := e as Dictionary
			var id: Variant = job.get("id")
			var left: Variant = job.get("left_s")
			var total: Variant = job.get("total_s")
			if not (id is String and (Items.is_item(id as String) or id == OutpostKit.ID) and (left is float or left is int)
					and (total is float or total is int)):
				continue
			var seconds := maxf(total as float, 0.0)
			jobs.append({"id": id, "left_s": clampf(left as float, 0.0, seconds), "total_s": seconds})
	var counts: Variant = d.get("taken")
	if counts is Dictionary:
		for id: Variant in counts as Dictionary:
			var v: Variant = (counts as Dictionary)[id]
			if id is String and (v is float or v is int) and (Items.parse(id as String).get("tier", 0) as int) >= PLAN_FROM_TIER:
				var n := int(v as float)
				if n > 0 and n < PLAN_AFTER:
					taken[id] = n


func clear() -> void:
	jobs.clear()
	taken.clear()
