class_name GreatWorks
extends Node3D
## The great works (docs/plan-sandbox-6-works.md): the rules, the bills, the deliveries, the welding clock and the sites
## of the current system. The records live in `GameState.works`:
## {"id": "w<n>", "kind", "system", "pos": [x, y, z], "yaw", "stage": stages that stand, "goods": {item: units} of the
## running stage, "weld": seconds left, "t": world time the clock has reached, "to": id of a gate's other end, "done": t},
## a gate end also "price" (its bill times this) and the first one "far" (the station where the other end belongs).
## The factions' simulation does not know them, nothing can shoot at them.

const KINDS: Array[String] = WorkShape.KINDS
const STAGES := 5
const STAGE_NAMES: Array[String] = ["frame", "hull", "machinery", "fitting", "light"]
## World seconds a full stage is welded.
const WELD_S := 600
## The hold reaches this far beyond a work's radius.
const HOLD_M := 400.0
## A work stands at most this far from his dock in its system, so that it is in the picture from there.
const DOCK_M := 6000.0
## Free room around stations and gates, rocks and other works.
const CLEAR_M := 1200.0
const ROCK_CLEAR_M := 30.0
const WORK_CLEAR_M := 200.0
## A further gate costs this much more than the one before.
const GATE_STEP := 1.5
const EPS := 0.001

const NAMES := {"yard": "Ring yard", "exchange": "Trade exchange", "array": "Deep array", "gate": "Gate"}
## What a finished work does, as the page says it.
const USES := {
	"yard": "Hulls and sections are laid three times as fast, two jobs run at once, and the yard takes hulls one size up.",
	"exchange": "Your dock is a market: sell to and buy from the stations within three gates, at once or by standing order. Others carry the goods for a fee.",
	"array": "Live prices, hunting shipments, warlords, wrecks and adrift hulls in every system within three gates, on the map.",
	"gate": "A lane between its two ends for you, your ships and your captains. Nobody else uses it.",
}
## What the five stages of a kind are worth together at Economy's base prices (a gate: both ends).
const WORTH := {"yard": 350000.0, "exchange": 250000.0, "array": 400000.0, "gate": 500000.0}
const SHARES: Array[float] = [0.10, 0.15, 0.20, 0.25, 0.30]
## Every stage asks for each of these, in equal worth.
const GOODS := {
	"yard": [Economy.STEEL, Economy.ALLOY, Economy.TITANIUM],
	"exchange": [Economy.STEEL, Economy.PARTS, Economy.ELECTRONICS, Economy.SUPPLIES],
	"array": [Economy.ELECTRONICS, Economy.CRYSTAL, Economy.ALLOY],
	"gate": [Economy.IRIDIUM, Economy.ELECTRONICS, Economy.ALLOY],
}

var main: Main
## The ghost of "Mark the place" and the hand-over key.
var placer: WorkPlacer
var _sites: Dictionary = {}   # id -> WorkSite
var _tick_t := 0.0
var _warm := -1
var _warmed := false
## The little picture of each kind for the page, painted with the plans: kind -> Image.
static var _pictures: Dictionary = {}


func setup(m: Main) -> void:
	main = m
	placer = WorkPlacer.new()
	placer.name = "WorkPlacer"
	placer.works = self
	add_child(placer)
	if not main.state.works.is_empty():
		warm()
	tick()


func _process(delta: float) -> void:
	_tick_t += delta
	if _tick_t >= 1.0:
		_tick_t = 0.0
		tick()
	_sync_sites()


func _exit_tree() -> void:
	_join_warm()


# --- the bills -----------------------------------------------------------------------------------

## The bill of stage `stage` (0..4) of a whole work, {item: units}; a gate's covers both ends.
static func bill(kind: String, stage: int) -> Dictionary:
	if not GOODS.has(kind) or stage < 0 or stage >= STAGES:
		return {}
	# A gate's in twenties, so that half of it is in tens too.
	return _amounts(kind, (WORTH[kind] as float) * SHARES[stage], 20.0 if kind == "gate" else 10.0)


## What the site of `work` owes for stage `stage`: the bill, or for a gate end half of its worth at the end's price.
static func share(work: Dictionary, stage: int) -> Dictionary:
	var kind := work.get("kind", "") as String
	if kind != "gate" or stage < 0 or stage >= STAGES:
		return bill(kind, stage)
	return _amounts(kind, (WORTH[kind] as float) * SHARES[stage] * 0.5 * (work.get("price", 1.0) as float), 10.0)


## Goods of `kind` worth `worth` in equal parts, in steps of `step` units.
static func _amounts(kind: String, worth: float, step: float) -> Dictionary:
	var items := GOODS[kind] as Array
	var cheapest := items[0] as String
	for item: String in items:
		if (Economy.BASE_PRICE[item] as float) < (Economy.BASE_PRICE[cheapest] as float):
			cheapest = item
	var rest := worth
	var units := {}
	for item: String in items:
		if item == cheapest:
			continue
		var price := Economy.BASE_PRICE[item] as float
		units[item] = snappedf(worth / items.size() / price, step)
		rest -= (units[item] as float) * price
	# The cheapest good closes the sum, so that rounding changes it by little.
	units[cheapest] = snappedf(rest / (Economy.BASE_PRICE[cheapest] as float), step)
	var out := {}
	for item: String in items:
		out[item] = units[item]
	return out


## What the running stage of `work` still takes, {item: units}; {} while it is welded and when it is finished.
static func missing(work: Dictionary) -> Dictionary:
	if work.is_empty() or (work["stage"] as int) >= STAGES or (work["weld"] as int) > 0:
		return {}
	var out := {}
	var need := share(work, work["stage"] as int)
	var goods := work["goods"] as Dictionary
	for item: String in need:
		var left := (need[item] as float) - (goods.get(item, 0.0) as float)
		if left > EPS:
			out[item] = left
	return out


# --- the records ---------------------------------------------------------------------------------

static func all(state: GameState) -> Array[Dictionary]:
	return state.works


static func record(state: GameState, id: String) -> Dictionary:
	for w in state.works:
		if w["id"] == id:
			return w
	return {}


## True when a work of `kind` is finished; a gate needs both its ends.
static func has(state: GameState, kind: String) -> bool:
	for w in state.works:
		if w["kind"] != kind or (w["stage"] as int) < STAGES:
			continue
		if kind != "gate":
			return true
		var other := record(state, w["to"] as String)
		if not other.is_empty() and (other["stage"] as int) >= STAGES:
			return true
	return false


static func title(work: Dictionary) -> String:
	return NAMES.get(work.get("kind", ""), "Great work") as String


## The price factor of the next work of `kind`: only gates come more than once.
func next_price(kind: String) -> float:
	if kind != "gate":
		return 1.0
	var gates := 0
	for w in main.state.works:
		if w["kind"] == "gate" and w.get("far", "") != "":
			gates += 1
	return pow(GATE_STEP, gates)


## The id of his station in `system`: "home", his outpost there, or "".
func dock_id(system: int) -> String:
	if system == main.state.galaxy.home_id:
		return "home"
	var there := Outposts.entries_in(main.state, system)
	return "" if there.is_empty() else there[0]["id"] as String


## The system of his station `id`, -1 when he has no such station.
func system_of_station(id: String) -> int:
	if id == "home":
		return main.state.galaxy.home_id
	return -1 if Outposts.entry(main.state, id).is_empty() else Outposts.system_of(id)


# --- the shapes ----------------------------------------------------------------------------------

## Has the four plans made on a worker, so that nothing waits for them on the main thread.
func warm() -> void:
	if _warmed or _warm >= 0:
		return
	Blocks.color(0)  # fills the lazy colour table before a worker reads it
	_warm = WorkerThreadPool.add_task(_make_plans)


static func _make_plans() -> void:
	for kind in KINDS:
		var made := WorkShape.plan(kind)
		if not _pictures.has(kind):
			_pictures[kind] = WorksPage.paint(made)


## True when `plan` answers without waiting.
func ready_to_draw() -> bool:
	warm()
	if _warm >= 0 and WorkerThreadPool.is_task_completed(_warm):
		_join_warm()
	return _warmed


func _join_warm() -> void:
	if _warm >= 0:
		WorkerThreadPool.wait_for_task_completion(_warm)
		_warm = -1
		_warmed = true


func plan(kind: String) -> WorkShape.Plan:
	_join_warm()
	return WorkShape.plan(kind)


func radius(kind: String) -> float:
	return plan(kind).radius_m


## Null until `ready_to_draw`.
func picture(kind: String) -> Image:
	return (_pictures.get(kind) as Image) if ready_to_draw() else null


# --- marking the place ---------------------------------------------------------------------------

## Why a work of `kind` cannot be marked in `system` wherever the spot is, "" when some spot there may do. `to` is "" but
## for a gate: for the first end the id of the station where the other one belongs, for the second the id of the first.
func mark_refusal(kind: String, system: int, to: String) -> String:
	var why := ShipCommands.refusal(main)
	if why != "":
		return why
	if not NAMES.has(kind):
		return "No such great work"
	if system != main.state.current_system:
		return "Fly there to mark the place"
	if (kind == "yard" or kind == "exchange") and system != main.state.galaxy.home_id:
		return "Only in the home system"
	var station_id := dock_id(system)
	if station_id == "" or main.own_station(station_id) == null:
		return "Only at home or where you have an outpost"
	return _end_refusal(system, to) if kind == "gate" else _once_refusal(kind, to)


## Why a work of `kind` cannot be marked at `pos` in `system`, "" when it can (`to` as in `mark_refusal`).
func place_refusal(kind: String, system: int, pos: Vector3, to: String) -> String:
	var why := mark_refusal(kind, system, to)
	if why != "":
		return why
	var state := main.state
	var station := main.own_station(dock_id(system))
	var r := radius(kind)
	if pos.length() + r > Tuning.g().system_hard_bound:
		return "Outside the system"
	if FactionSites.in_the_way(state, system, pos, r):
		return "A building site is in the way"
	if Signals.in_the_way(state, system, pos, r):
		return "Something old is in the way"
	var from_dock := pos.distance_to(station.com_world())
	if from_dock > DOCK_M:
		return "Too far from your dock: %d km at most" % roundi(DOCK_M / 1000.0)
	if from_dock < CLEAR_M:
		return "Too close to a station"
	for v: Variant in main.system.npc_stations():
		if is_instance_valid(v) and pos.distance_to((v as NpcStation).com_world()) < CLEAR_M:
			return "Too close to a station"
	for v: Variant in main.system.gates():
		if is_instance_valid(v) and pos.distance_to((v as Gate).global_position) < CLEAR_M:
			return "Too close to a gate"
	for v: Variant in main.system.rocks:
		if not is_instance_valid(v):
			continue
		var rock := v as VoxelBody
		if pos.distance_to(rock.com_world()) < r + AutopilotCtx.radius_of(rock) + ROCK_CLEAR_M:
			return "Too close to a rock"
	for w in state.works:
		if (w["system"] as int) == system and pos.distance_to(GridCodec.vec_from(w["pos"])) < r + radius(w["kind"] as String) + WORK_CLEAR_M:
			return "Too close to a great work"
	return ""


func _once_refusal(kind: String, to: String) -> String:
	if to != "":
		return "Only a gate has two ends"
	for w in main.state.works:
		if w["kind"] == kind:
			return "You have one already"
	return ""


func _end_refusal(system: int, to: String) -> String:
	if to == "":
		return "Choose where the other end goes"
	var first := record(main.state, to)
	if not first.is_empty():
		if first["kind"] != "gate" or first["to"] != "" or first.get("far", "") == "":
			return "That gate has both its ends"
		var there := system_of_station(first["far"] as String)
		if there < 0 and (system == (first["system"] as int) or dock_id(system) == ""):   # that outpost is gone: any other will do
			return "The other end needs another place of yours: home or an outpost"
		if there >= 0 and system != there:
			return "The other end belongs at %s" % main.state.galaxy.get_system(there).name
		return ""
	var other := system_of_station(to)
	if other < 0:
		return "A gate needs two places: home or an outpost"
	if other == system:
		return "The other end must be in another system"
	return ""


## Marks the place of a work where the ship is, in the current system. Returns [id, ""] or ["", reason].
func place(kind: String, pos: Vector3, yaw: float, to: String) -> Array:
	var state := main.state
	var system := state.current_system
	var why := place_refusal(kind, system, pos, to)
	if why != "":
		return ["", why]
	var price := next_price(kind)
	state.work_seq += 1
	var id := "w%d" % state.work_seq
	var rec := {"id": id, "kind": kind, "system": system, "pos": GridCodec.vec_out(pos), "yaw": snappedf(wrapf(yaw, -PI, PI), 0.001),
			"stage": 0, "goods": {}, "weld": 0, "t": floori(state.world_time), "to": "", "done": 0}
	if kind == "gate":
		var first := record(state, to)
		if first.is_empty():
			rec["far"] = to
			rec["price"] = price
		else:
			rec["price"] = first["price"]
			rec["to"] = first["id"]
			first["to"] = id
			if system_of_station(first["far"] as String) < 0:
				first["far"] = dock_id(system)
	state.works.append(rec)
	return [id, ""]


# --- deliveries ----------------------------------------------------------------------------------

## True when the ship is near enough to hand over from the hold.
func in_reach(work: Dictionary) -> bool:
	var p := main.player
	if p == null or not is_instance_valid(p) or not p.alive or (work["system"] as int) != main.state.current_system:
		return false
	return p.centre_world().distance_to(GridCodec.vec_from(work["pos"])) - radius(work["kind"] as String) <= HOLD_M


## Why `id` takes nothing now, "" when its running stage takes goods.
func _closed(work: Dictionary) -> String:
	if work.is_empty():
		return "No such great work"
	if (work["stage"] as int) >= STAGES:
		return "It is finished"
	if (work["weld"] as int) > 0:
		return "Stage %d is being welded" % ((work["stage"] as int) + 1)
	return ""


## Hands over up to `units` of `item` from "hold" or from the storage of his station in the work's system (`from` = its
## id). What the stage does not take stays where it is. Creative mode takes nothing. Returns [units taken, reason].
func supply(id: String, item: String, units: float, from: String) -> Array:
	var why := ShipCommands.refusal(main)
	if why != "":
		return [0.0, why]
	tick()
	var work := record(main.state, id)
	why = _closed(work)
	if why != "":
		return [0.0, why]
	var want := minf(maxf(units, 0.0), missing(work).get(item, 0.0) as float)
	if not missing(work).has(item):
		if share(work, work["stage"] as int).has(item):
			return [0.0, "It has all the %s this stage takes" % Economy.item_name(item)]
		return [0.0, "This stage takes no %s" % Economy.item_name(item)]
	if want <= 0.0:
		return [0.0, "Nothing to hand over"]
	var taken := want
	if main.state.creative:
		pass
	elif from == "hold":
		if not in_reach(work):
			return [0.0, "Fly within %d m to hand over from your hold" % roundi(HOLD_M)]
		taken = main.player.take_hold(item, want)
		if taken <= 0.0:
			return [0.0, "Your hold has no %s" % Economy.item_name(item)]
	else:
		var station := main.own_station(from) if from == dock_id(work["system"] as int) else null
		if station == null:
			return [0.0, "Only your station in that system sends goods"]
		taken = minf(want, station.amount(item))
		if taken <= EPS:
			return [0.0, "The storage has no %s" % Economy.item_name(item)]
		station.storage[item] = station.amount(item) - taken
	_deliver(work, item, taken)
	return [taken, ""]


## Every good the running stage still takes, as far as `from` has it. Returns [units taken, reason].
func supply_all(id: String, from: String) -> Array:
	var work := record(main.state, id)
	var total := 0.0
	var why := _closed(work)
	var rows := missing(work)
	for item: String in rows:
		var res := supply(id, item, rows[item] as float, from)
		total += res[0] as float
		if (res[0] as float) <= 0.0:
			why = res[1] as String
	return [total, "" if total > 0.0 else why]


## A captain unloads: returns what the running stage took of `units`; the caller keeps the rest.
func supply_from_ship(id: String, item: String, units: float) -> float:
	if ShipCommands.refusal(main) != "":
		return 0.0
	tick()
	var work := record(main.state, id)
	var taken := minf(maxf(units, 0.0), missing(work).get(item, 0.0) as float)
	if taken > 0.0:
		_deliver(work, item, taken)
	return taken


func _deliver(work: Dictionary, item: String, units: float) -> void:
	var goods := work["goods"] as Dictionary
	var need := share(work, work["stage"] as int)[item] as float
	var have := (goods.get(item, 0.0) as float) + units
	goods[item] = need if need - have <= EPS else have
	if not missing(work).is_empty():
		return
	if main.state.creative:
		_raise(work, floori(main.state.world_time))
		return
	work["weld"] = WELD_S
	work["t"] = floori(main.state.world_time)


## The welded stage stands.
func _raise(work: Dictionary, at: int) -> void:
	work["stage"] = (work["stage"] as int) + 1
	work["goods"] = {}
	var stage := work["stage"] as int
	var text := "%s: %s welded, stage %d of %d" % [title(work), STAGE_NAMES[stage - 1], stage, STAGES]
	if stage >= STAGES:
		work["done"] = at
		text = "%s finished" % title(work)
	if main.events != null:
		main.events.notify.emit(text, WorldEvents.Level.INFO, "")


## The clock: brings every welding work up to the world time, in whole seconds, however long that was.
func tick() -> void:
	if main == null or ShipCommands.refusal(main) != "":
		return
	var now := floori(main.state.world_time)
	for work in main.state.works:
		var weld := work["weld"] as int
		if weld <= 0:
			continue
		var due := now - (work["t"] as int)
		if due <= 0:
			continue
		if due < weld:
			work["weld"] = weld - due
			work["t"] = now
		else:
			var at := (work["t"] as int) + weld
			work["weld"] = 0
			work["t"] = at
			_raise(work, at)


# --- taking down ---------------------------------------------------------------------------------

## The goods that stand in `work`: its finished stages and what the running one holds.
static func standing(work: Dictionary) -> Dictionary:
	var out := (work["goods"] as Dictionary).duplicate()
	for k in work["stage"] as int:
		var rows := share(work, k)
		for item: String in rows:
			out[item] = (out.get(item, 0.0) as float) + (rows[item] as float)
	return out


## Takes a work down (a gate: both ends): all its goods go to the storage of his station in its system. "" when done,
## else why not, and then nothing moved. In creative mode nothing comes back: nothing was taken.
func take_down(id: String) -> String:
	var why := ShipCommands.refusal(main)
	if why != "":
		return why
	tick()
	var state := main.state
	var work := record(state, id)
	if work.is_empty():
		return "No such great work"
	var ends: Array[Dictionary] = [work]
	var other := record(state, work["to"] as String)
	if not other.is_empty():
		ends.append(other)
	var back: Array[Array] = []   # [station, goods]
	if not state.creative:
		for e in ends:
			var goods := standing(e)
			if goods.is_empty():
				continue
			var system := e["system"] as int
			var station_id := dock_id(system)
			var station := main.own_station(station_id) if station_id != "" else null
			if station == null:
				return "Its goods need your station in %s" % state.galaxy.get_system(system).name
			for item: String in goods:
				if station.room(item) < (goods[item] as float) - EPS:
					return "No room in the storage for its %s" % Economy.item_name(item)
			back.append([station, goods])
	for row in back:
		var station := row[0] as Station
		var goods := row[1] as Dictionary
		for item: String in goods:
			station.storage[item] = station.amount(item) + (goods[item] as float)
	for e in ends:
		state.works.erase(e)
		_drop_site(e["id"] as String)
	return ""


# --- the sites -----------------------------------------------------------------------------------

## The site of `id`; it is in the tree only while he is in its system. Null before it was ever seen.
func site(id: String) -> WorkSite:
	return _sites.get(id) as WorkSite


## The sites in this system that have something standing: what ships must go round.
func solid_sites() -> Array[WorkSite]:
	var out: Array[WorkSite] = []
	for s: WorkSite in _sites.values():
		if s.is_inside_tree() and s.shown_cells() > 0:
			out.append(s)
	return out


## How many cells of its plan `work` shows now: the finished stages, and of a welding one as much as the clock says.
func cells_of(work: Dictionary) -> int:
	var p := plan(work["kind"] as String)
	var stage := work["stage"] as int
	var base := p.stage_end[stage - 1] if stage > 0 else 0
	var weld := work["weld"] as int
	if weld <= 0 or stage >= STAGES:
		return base
	var left := weld - clampf(main.state.world_time - (work["t"] as int), 0.0, 1.0)
	return base + floori((p.stage_end[stage] - base) * clampf(1.0 - left / WELD_S, 0.0, 1.0))


func _drop_site(id: String) -> void:
	var s := _sites.get(id) as WorkSite
	_sites.erase(id)
	if s != null:
		if s.get_parent() != null:
			remove_child(s)
		s.queue_free()


func _sync_sites() -> void:
	if main == null or main.state == null or (main.state.works.is_empty() and _sites.is_empty()):
		return
	var seen := {}
	for work in main.state.works:
		var id := work["id"] as String
		seen[id] = true
		var s := _sites.get(id) as WorkSite
		if (work["system"] as int) != main.state.current_system:
			if s != null and s.is_inside_tree():
				remove_child(s)   # its meshes stay, so that he finds it at once when he comes back
			continue
		if not ready_to_draw():
			continue
		if s == null:
			s = WorkSite.new()
			s.name = "Work_" + id
			s.setup(plan(work["kind"] as String))
			_sites[id] = s
		if not s.is_inside_tree():
			add_child(s)
		s.place(GridCodec.vec_from(work["pos"]), work["yaw"] as float)
		var stage := work["stage"] as int
		s.follow(cells_of(work), stage, (work["weld"] as int) > 0)
	for id: String in _sites.keys():
		if not seen.has(id):
			_drop_site(id)


func _notification(what: int) -> void:
	# Sites of other systems hang outside the tree and would outlive their owner.
	if what == NOTIFICATION_PREDELETE:
		for v: Variant in _sites.values():
			if is_instance_valid(v) and not (v as WorkSite).is_inside_tree():
				(v as WorkSite).free()
