class_name FactionSites
extends Node
## The building sites of the factions (docs/plan-sandbox-8-sites.md): where they stand, their bills, what he brings, the clock
## they build on by, and their bodies in the current system. `GameState.sites`, optional in a save:
## {"slots": {"0".."3": {"life", "system" (-1: the next one is not started), "kind", "faction", "pos": [x, y, z], "yaw",
## "stage": stages that stand, "since": world time the stage began (welding: the welding began), "goods": {item: units},
## "weld": seconds of welding from `since`, 0 while goods are wanted, "his": Cr at base prices, "rep": standing given,
## "raid": stage of the last raid}}, "done": [{"system", "kind", "faction", "slot", "life", "pos", "yaw", "t", "his", "worth"}]}.
## Keys are strings, numbers may come back as floats. Every query first brings the records up to the world time, event by
## event, so any absence gives the same as watching. The factions' simulation knows nothing of them.

signal stage_done(site: Dictionary)
signal site_done(site: Dictionary, partner: bool)

const KINDS: Array[String] = SiteShape.KINDS
const SLOTS := 4
const STAGES := GreatWorks.STAGES
## World seconds they take for a stage alone, and to weld it when nothing more is wanted.
const STAGE_S := 28800
const WELD_S := 600
## After one is finished the next starts this much later (and a second per slot, so that they are not picked in one frame).
const PAUSE_S := 43200
## Finished sites kept as bodies, the newest.
const KEPT_BODIES := 12
## The five stages of a site together at base prices, by ring.
const WORTH: Array[float] = [90000.0, 90000.0, 105000.0, 125000.0, 140000.0, 160000.0]
## Of the base price. Stations pay 1.1 to 1.9 times of it for a little and less with every unit; a site pays the same for all it wants.
const PAY := 1.35
## The first four have been building for so long, in stages, when he first looks.
const HEAD_START: Array[float] = [1.45, 2.7, 0.6, 3.5]
const CR_PER_REP := 3000.0
const REP_CAP := 12
const PARTNER_SHARE := 0.2
## What a finished site does for its partner. Each is asked here and only where he pays.
const FOUNDRY_GOODS: Array[String] = [Economy.STEEL, Economy.ALLOY, Economy.PARTS, Economy.TITANIUM]
const FOUNDRY_OFF := 0.12
const DOCKYARD_OFF := 0.1
const HABITAT_OFF := 0.2
## A site as a place of a captain's order: not its bare id, which reads like the id of a station.
const PLACE := "@"
## Two goods every stage of a kind takes, and those it draws the rest from.
const CORE_GOODS := {
	"foundry": [Economy.STEEL, Economy.TITANIUM],
	"dockyard": [Economy.STEEL, Economy.PARTS],
	"bastion": [Economy.STEEL, Economy.MUNITIONS],
	"habitat": [Economy.STEEL, Economy.SUPPLIES],
}
const MORE_GOODS := {
	"foundry": [Economy.ALLOY, Economy.PARTS, Economy.CRYSTAL],
	"dockyard": [Economy.ALLOY, Economy.ELECTRONICS, Economy.TITANIUM],
	"bastion": [Economy.ALLOY, Economy.PARTS, Economy.ELECTRONICS],
	"habitat": [Economy.ELECTRONICS, Economy.CRYSTAL, Economy.PARTS],
}
const DOCKYARD_BUILDERS: Array[String] = ["shipwrights", "cranefolk", "salvagers"]
## Faction -> its hull and trim paint (`Blocks.PAINT`).
const PAINTS := {"shipwrights": Vector2i(1, 8), "cranefolk": Vector2i(13, 14), "salvagers": Vector2i(3, 15), "lumen": Vector2i(14, 5)}

## A site stands this far from the largest station of its system.
const NEAR_M := 1300.0
const FAR_M := 2600.0
## No shape reaches further from its middle than this.
const SITE_R := 370.0
const GATE_M := 1200.0
const STATION_M := 900.0
const WRECK_M := 700.0
const LANE_M := SITE_R + 60.0
const ARRIVAL_M := SITE_R + 400.0
const OUTPOST_M := 1200.0
## Free room to a rock beyond one and a half of its radius.
const ROCK_M := SITE_R + 30.0
const SPOT_TRIES := 200
const SALT := 0x51E5
const EPS := 0.000001

var main: Main
## The pirates on a site and the guards, null in a shared world.
var fights: SiteFights
var _bodies: Dictionary = {}   # id -> WorkSite
var _lamps_at: Dictionary = {}   # id -> stage the body's lamps have seen
var _tick_t := 0.0
var _task := -1
var _task_key := ""
var _task_out: Array = []
## "kind/faction" -> the plan in the faction's colours.
static var _painted: Dictionary = {}
static var _bills: Dictionary = {}


func setup(m: Main) -> void:
	main = m
	if ShipCommands.refusal(main) == "":
		_advance(main.state)
		fights = SiteFights.new()
		fights.name = "Fights"
		fights.setup(self)
		add_child(fights)


func _process(delta: float) -> void:
	_tick_t += delta
	if _tick_t >= 1.0:
		_tick_t = 0.0
		tick()
	_sync_bodies()


func _exit_tree() -> void:
	_join_task()


# --- queries -------------------------------------------------------------------------------------

## The running sites, in slot order.
static func list(state: GameState) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if not _advance(state):
		return out
	for slot in SLOTS:
		var rec := _slot(state, slot)
		if (rec["system"] as int) >= 0:
			out.append(_view(state, slot, rec))
	return out


## The finished ones, oldest first.
static func finished(state: GameState) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if not _advance(state):
		return out
	for e: Dictionary in _done(state):
		out.append(_done_view(e))
	return out


## The running or finished site in `system`, {} for none.
static func at(state: GameState, system: int) -> Dictionary:
	if not _advance(state):
		return {}
	for slot in SLOTS:
		var rec := _slot(state, slot)
		if (rec["system"] as int) == system:
			return _view(state, slot, rec)
	var done := _done(state)
	for i in range(done.size() - 1, -1, -1):
		if ((done[i] as Dictionary)["system"] as int) == system:
			return _done_view(done[i] as Dictionary)
	return {}


## {item: units} the running stage of `site` still takes now; {} while it is welded and when it is finished.
static func wanted(state: GameState, site: Dictionary) -> Dictionary:
	var out := {}
	if not _advance(state):
		return out
	var rec := _running(state, site.get("id", "") as String)
	if rec.is_empty() or (rec["weld"] as int) > 0:
		return out
	var bill := _bill_of(state, rec)
	var goods := rec["goods"] as Dictionary
	for item: String in bill:
		var left := _left(state, rec, bill[item] as float, goods.get(item, 0.0) as float)
		if left > EPS:
			out[item] = ceilf(left - EPS)
	return out


static func price(item: String) -> float:
	return (Economy.BASE_PRICE.get(item, 0.0) as float) * PAY


## True when he is partner of a finished site of `kind` in `system`.
static func partner(state: GameState, system: int, kind: String) -> bool:
	if not _advance(state):
		return false
	for e: Dictionary in _done(state):
		if (e["system"] as int) == system and (e["kind"] as String) == kind and _is_partner(e):
			return true
	return false


# --- what the partner gets -----------------------------------------------------------------------

## Factor on what `item` costs him at station `station_id` and on what it brings him there: the same both ways, so that
## buying and selling in the system gains nothing by it.
static func price_factor(state: GameState, station_id: String, item: String) -> float:
	if not FOUNDRY_GOODS.has(item) or not _serves(state, Trade.system_of(station_id), "foundry"):
		return 1.0
	return 1.0 - FOUNDRY_OFF


static func hull_factor(state: GameState, system: int) -> float:
	return 1.0 - DOCKYARD_OFF if _serves(state, system, "dockyard") else 1.0


static func free_repair(state: GameState, system: int) -> bool:
	return _serves(state, system, "dockyard")


static func no_random_pirates(state: GameState, system: int) -> bool:
	return _serves(state, system, "bastion")


## Factor on the wage of a captain hired in `system`.
static func wage_factor(state: GameState, system: int) -> float:
	return 1.0 - HABITAT_OFF if _serves(state, system, "habitat") else 1.0


## Captains he may hire beyond the usual: one with any habitat, not one for each.
static func crew_bonus(state: GameState) -> int:
	for e: Dictionary in state.sites.get("done", []) as Array:
		if e["kind"] == "habitat" and _is_partner(e):
			return 1
	return 0


## `partner` for what asks it all the time, a price for one: reads the records as the last tick left them.
static func _serves(state: GameState, system: int, kind: String) -> bool:
	for e: Dictionary in state.sites.get("done", []) as Array:
		if (e["system"] as int) == system and e["kind"] == kind and _is_partner(e):
			return true
	return false


# --- a site as a place ---------------------------------------------------------------------------

static func is_place(sid: String) -> bool:
	return sid.begins_with(PLACE)


## The site `id` the way a great work is read: {"kind", "system", "faction", "pos", "stage", "weld" (s), "t", "title",
## "site", "id"}; {} when there is none of that id.
static func work_view(state: GameState, id: String) -> Dictionary:
	if not _advance(state):
		return {}
	var rec := _running(state, id)
	if not rec.is_empty():
		return {"kind": rec["kind"], "system": rec["system"], "faction": rec["faction"], "pos": rec["pos"],
				"stage": rec["stage"], "weld": rec["weld"], "t": rec["since"], "title": title(rec), "site": id, "id": id}
	for e: Dictionary in _done(state):
		if _id(e["slot"] as int, e["life"] as int) == id:
			return {"kind": e["kind"], "system": e["system"], "faction": e["faction"], "pos": e["pos"], "stage": STAGES,
					"weld": 0, "t": e["t"], "title": title(e), "site": id, "id": id}
	return {}


## What stage `stage` of the running site `id` takes, {} when it runs no more.
static func stage_bill(state: GameState, id: String, stage: int) -> Dictionary:
	if not _advance(state):
		return {}
	var rec := _running(state, id)
	if rec.is_empty():
		return {}
	return bill(state.galaxy.seed, rec["kind"] as String, state.galaxy.get_system(rec["system"] as int).ring,
			_slot_of(id), rec["life"] as int, mini(stage, STAGES - 1))


## Whether a thing of `radius` at `pos` in `system` would stand in a building site, running or finished.
static func in_the_way(state: GameState, system: int, pos: Vector3, radius: float) -> bool:
	for site in list(state) + finished(state):
		if (site["system"] as int) == system and pos.distance_to(site["pos"] as Vector3) < SITE_R + radius:
			return true
	return false


static func title(site: Dictionary) -> String:
	var f := Factions.get_def(site.get("faction", "") as String)
	return "%s %s" % [f.display_name if f != null else "Faction", site.get("kind", "site")]


## The bill of stage `stage` (0..4) of the site `slot` in its life `life`: {item: units}. Goods that are scarce in `ring`
## (`Economy.ORE_RING`) and suit the kind are in every stage.
static func bill(seed_value: int, kind: String, ring: int, slot: int, life: int, stage: int) -> Dictionary:
	if not CORE_GOODS.has(kind) or stage < 0 or stage >= STAGES:
		return {}
	var key := "%d:%s:%d:%d:%d:%d" % [seed_value, kind, ring, slot, life, stage]
	if _bills.has(key):
		return (_bills[key] as Dictionary).duplicate()
	var items: Array[String] = []
	items.assign(CORE_GOODS[kind] as Array)
	var more: Array[String] = []
	for item: String in MORE_GOODS[kind] as Array:
		if (Economy.ORE_RING[item] as int) > ring:
			items.append(item)
		else:
			more.append(item)
	var rng := Galaxy.make_rng(Galaxy.mix(Galaxy.mix(seed_value, SALT + 1), (slot * 1009 + life) * 8 + stage))
	var count := maxi(items.size(), 3 + rng.randi() % 2)
	while items.size() < count and not more.is_empty():
		items.append(more.pop_at(rng.randi() % more.size()) as String)
	var worth := WORTH[clampi(ring, 0, WORTH.size() - 1)] * GreatWorks.SHARES[stage]
	var cheapest := items[0]
	for item in items:
		if (Economy.BASE_PRICE[item] as float) < (Economy.BASE_PRICE[cheapest] as float):
			cheapest = item
	var rest := worth
	var out := {}
	for item in items:
		if item == cheapest:
			continue
		var p := Economy.BASE_PRICE[item] as float
		out[item] = maxf(snappedf(worth / items.size() / p, 10.0), 10.0)
		rest -= (out[item] as float) * p
	# The cheapest good closes the sum, so that rounding changes it by little.
	out[cheapest] = maxf(snappedf(rest / (Economy.BASE_PRICE[cheapest] as float), 10.0), 10.0)
	_bills[key] = out
	return out.duplicate()


## The record of a save, its whole numbers as ints again.
static func loaded(v: Variant) -> Dictionary:
	if not v is Dictionary or (v as Dictionary).is_empty():
		return {}
	var out := (v as Dictionary).duplicate(true)
	var rows: Array = (out.get("slots", {}) as Dictionary).values()
	rows.append_array(out.get("done", []) as Array)
	for row: Dictionary in rows:
		for key: String in ["life", "slot", "system", "stage", "since", "weld", "rep", "raid", "t"]:
			if row.has(key):
				row[key] = roundi(row[key] as float)
		for key: String in ["his", "worth", "yaw"]:
			if row.has(key):
				row[key] = float(row[key] as float)
		var goods := row.get("goods", {}) as Dictionary
		for item: String in goods:
			goods[item] = float(goods[item] as float)
	return out


# --- deliveries ----------------------------------------------------------------------------------

## True when his ship is within `GreatWorks.HOLD_M` of its steel.
func in_reach(site: Dictionary) -> bool:
	var p := main.player
	var b := body(site.get("id", "") as String)
	if p == null or not is_instance_valid(p) or not p.alive or b == null or (site["system"] as int) != main.state.current_system:
		return false
	return p.centre_world().distance_to(site["pos"] as Vector3) - b.radius() <= GreatWorks.HOLD_M


## Why `id` takes nothing now, "" when its running stage takes goods.
func _closed(id: String) -> String:
	var rec := _running(main.state, id)
	if rec.is_empty():
		for e: Dictionary in _done(main.state):
			if _id(e["slot"] as int, e["life"] as int) == id:
				return "It is finished"
		return "No such building site"
	if main.state.standing(rec["faction"] as String) == GameState.Standing.HOSTILE:
		var f := Factions.get_def(rec["faction"] as String)
		return "%s will not take goods from an enemy" % (f.display_name if f != null else "They")
	if (rec["weld"] as int) > 0:
		return "Stage %d is being welded" % ((rec["stage"] as int) + 1)
	return ""


## Hands over up to `units` of `item` from the hold. Returns [units taken, credits paid, reason]. Creative mode takes
## nothing and pays nothing.
func deliver(id: String, item: String, units: float) -> Array:
	var why := ShipCommands.refusal(main)
	if why != "":
		return [0.0, 0, why]
	tick()
	why = _closed(id)
	if why != "":
		return [0.0, 0, why]
	var rec := _running(main.state, id)
	var site := _view(main.state, _slot_of(id), rec)
	var rows := wanted(main.state, site)
	if not rows.has(item):
		if _bill_of(main.state, rec).has(item):
			return [0.0, 0, "It has all the %s this stage takes" % Economy.item_name(item)]
		return [0.0, 0, "This stage takes no %s" % Economy.item_name(item)]
	var taken := minf(maxf(units, 0.0), rows[item] as float)
	if taken <= 0.0:
		return [0.0, 0, "Nothing to hand over"]
	if not main.state.creative:
		if not in_reach(site):
			return [0.0, 0, "Fly within %d m to hand over from your hold" % roundi(GreatWorks.HOLD_M)]
		taken = main.player.take_hold(item, taken)
		if taken <= 0.0:
			return [0.0, 0, "Your hold has no %s" % Economy.item_name(item)]
	var pay := _book(rec, item, taken)
	if pay > 0:
		main.events.rewarded.emit("site")
	return [taken, pay, ""]


## Every good the running stage still takes, as far as the hold has it. Returns [units, credits, reason].
func deliver_all(id: String) -> Array:
	var rec := _running(main.state, id)
	var total := 0.0
	var credits := 0
	var why := ShipCommands.refusal(main)
	if why == "":
		tick()
		why = _closed(id)
	if why != "":
		return [0.0, 0, why]
	var rows := wanted(main.state, _view(main.state, _slot_of(id), rec))
	for item: String in rows:
		var res := deliver(id, item, rows[item] as float)
		total += res[0] as float
		credits += res[1] as int
		if (res[0] as float) <= 0.0:
			why = res[2] as String
	return [total, credits, "" if total > 0.0 else why]


## A captain unloads: returns what the running stage took of `units` and pays the player; the caller keeps the rest.
func deliver_from_ship(id: String, item: String, units: float) -> float:
	if ShipCommands.refusal(main) != "":
		return 0.0
	tick()
	if _closed(id) != "":
		return 0.0
	var rec := _running(main.state, id)
	var taken := minf(maxf(units, 0.0), wanted(main.state, _view(main.state, _slot_of(id), rec)).get(item, 0.0) as float)
	if taken > 0.0:
		_book(rec, item, taken)
	return taken


## Books `units` of `item` as his: goods, pay, standing, and the welding when nothing more is wanted. Returns the credits.
func _book(rec: Dictionary, item: String, units: float) -> int:
	var state := main.state
	var goods := rec["goods"] as Dictionary
	goods[item] = (goods.get(item, 0.0) as float) + units
	var before := rec["his"] as float
	var his := before + units * (Economy.BASE_PRICE[item] as float)
	rec["his"] = his
	var pay := 0
	if not state.creative:
		# By the running total, so that many small loads earn what one large one does.
		pay = floori(his * PAY + 0.001) - floori(before * PAY + 0.001)
		state.credits += pay
	var due := mini(REP_CAP, floori(his / CR_PER_REP + EPS)) - (rec["rep"] as int)
	if due > 0:
		state.add_rep(rec["faction"] as String, due)
		rec["rep"] = (rec["rep"] as int) + due
	var bill := _bill_of(state, rec)
	for it: String in bill:
		if _left(state, rec, bill[it] as float, goods.get(it, 0.0) as float) > EPS:
			return pay
	rec["since"] = floori(state.world_time)
	rec["weld"] = WELD_S
	return pay


## Pirates got at it: the running stage loses `hours` of their work, never goods he brought.
func set_back(id: String, hours: float) -> void:
	if ShipCommands.refusal(main) != "":
		return
	tick()
	var rec := _running(main.state, id)
	if rec.is_empty() or (rec["weld"] as int) > 0:
		return
	rec["since"] = mini(floori(main.state.world_time), (rec["since"] as int) + roundi(maxf(hours, 0.0) * 3600.0))


# --- the clock -----------------------------------------------------------------------------------

## Brings the records up to the world time and tells of what happened since the last call.
func tick() -> void:
	if main == null or ShipCommands.refusal(main) != "":
		return
	_advance(main.state)
	if is_instance_valid(main.player):
		main.player.yard_free = free_repair(main.state, main.state.current_system)
	var news := main.state.site_news.duplicate()
	main.state.site_news.clear()
	for n: Dictionary in news:
		if n["done"] as bool:
			site_done.emit(n["site"] as Dictionary, n["partner"] as bool)
		else:
			stage_done.emit(n["site"] as Dictionary)


## False where there are none (the lasting world). The events of all slots are taken in the order of their times.
static func _advance(state: GameState) -> bool:
	if state == null or not state.shared.is_empty():
		return false
	var now := floori(state.world_time)
	var slots := state.sites.get_or_add("slots", {}) as Dictionary
	state.sites.get_or_add("done", [])
	var first := false
	for slot in SLOTS:
		if not slots.has(str(slot)):
			slots[str(slot)] = _empty(0, now - floori(HEAD_START[slot] * (STAGE_S + WELD_S)))
			first = true
	while true:
		var next := -1
		var t := now + 1
		for slot in SLOTS:
			var due := _due(state, slots[str(slot)] as Dictionary)
			if due < t:
				next = slot
				t = due
		if next < 0:
			break
		_event(state, next, t)
	if first:
		state.site_news.clear()   # what they built before he looked is no news
	return true


static func _empty(life: int, since: int) -> Dictionary:
	return {"life": life, "system": -1, "kind": "", "faction": "", "pos": [0.0, 0.0, 0.0], "yaw": 0.0, "stage": 0,
			"since": since, "goods": {}, "weld": 0, "his": 0.0, "rep": 0, "raid": 0}


## The world time of the next thing that happens in a slot.
static func _due(state: GameState, rec: Dictionary) -> int:
	var since := rec["since"] as int
	if (rec["system"] as int) < 0:
		return since
	if (rec["weld"] as int) > 0:
		return since + (rec["weld"] as int)
	var bill := _bill_of(state, rec)
	var goods := rec["goods"] as Dictionary
	var brought := 1.0
	for item: String in bill:
		brought = minf(brought, (goods.get(item, 0.0) as float) / (bill[item] as float))
	return since + maxi(ceili(STAGE_S * (1.0 - brought) - 0.001), 0)


static func _event(state: GameState, slot: int, t: int) -> void:
	var rec := _slot(state, slot)
	if (rec["system"] as int) < 0:
		if not _start(state, slot, rec):
			rec["since"] = t + PAUSE_S   # nowhere free: later
		return
	if (rec["weld"] as int) <= 0:
		rec["since"] = t
		rec["weld"] = WELD_S
		return
	rec["stage"] = (rec["stage"] as int) + 1
	rec["goods"] = {}
	rec["weld"] = 0
	rec["since"] = t
	_tell(state, _view_at(state, slot, rec, t), false, false)
	if (rec["stage"] as int) < STAGES:
		return
	var ring := state.galaxy.get_system(rec["system"] as int).ring
	var worth := 0.0
	for k in STAGES:
		worth += Economy.value_cr(bill(state.galaxy.seed, rec["kind"] as String, ring, slot, rec["life"] as int, k))
	var e := {"system": rec["system"], "kind": rec["kind"], "faction": rec["faction"], "slot": slot, "life": rec["life"],
			"pos": (rec["pos"] as Array).duplicate(), "yaw": rec["yaw"], "t": t, "his": rec["his"], "worth": worth}
	_done(state).append(e)
	state.sites["slots"][str(slot)] = _empty((rec["life"] as int) + 1, t + PAUSE_S + slot)
	_tell(state, _done_view(e), true, _is_partner(e))


## Keeps what happened for the next `tick`.
static func _tell(state: GameState, site: Dictionary, done: bool, is_partner: bool) -> void:
	state.site_news.append({"site": site, "done": done, "partner": is_partner})
	if state.site_news.size() > 64:
		state.site_news.pop_front()


# --- where the next one goes ---------------------------------------------------------------------

## Takes a system for the slot: by the galaxy's seed, the slot and its life. False when none is free.
static func _start(state: GameState, slot: int, rec: Dictionary) -> bool:
	var g := state.galaxy
	var rng := Galaxy.make_rng(Galaxy.mix(Galaxy.mix(g.seed, SALT), slot * 1009 + (rec["life"] as int)))
	for group in _candidates(state, slot):
		var left := group.duplicate()
		while not left.is_empty():
			var system := left.pop_at(rng.randi() % left.size()) as int
			var may := _kinds_for(state, system, _builder(g, system))
			if may.is_empty():
				continue
			var spot := _spot(state, system, rng)
			if spot == Vector3.INF:
				continue
			var faction := _builder(g, system)
			rec["system"] = system
			rec["faction"] = faction
			rec["kind"] = _kind(state, may, rng)
			rec["pos"] = GridCodec.vec_out(spot)
			rec["yaw"] = snappedf(rng.randf_range(-PI, PI), 0.001)
			return true
	return false


## Groups of systems to take from, the first group with a free spot wins. Slot 0 stays as near to home as it can.
static func _candidates(state: GameState, slot: int) -> Array[Array]:
	var g := state.galaxy
	var busy := {}
	for k in SLOTS:
		busy[_slot(state, k)["system"]] = true
	for w in state.works:
		busy[w["system"]] = true
	for system in Signals.relic_systems(g):
		busy[system] = true
	var had := {}   # system -> when its newest finished one was
	for e: Dictionary in _done(state):
		had[e["system"]] = e["t"]
	var gates := {g.home_id: 0}   # system -> gates from home
	var front: Array[int] = [g.home_id]
	while slot == 0 and not front.is_empty():
		var next: Array[int] = []
		for a in front:
			for l in g.links_of(a):
				var b := g.other_end(l, a)
				if not gates.has(b):
					gates[b] = (gates[a] as int) + 1
					next.append(b)
		front = next
	var fresh: Array[Array] = [[], [], [], []]   # slot 0: up to two gates, three, four, more
	var again: Array[int] = []
	for info in g.systems:
		if info.id == g.home_id or info.ring < 1 or info.ring > 5 or info.type == SystemInfo.Type.PIRATE_NEST or busy.has(info.id):
			continue
		if not _builds(info.founder):
			continue
		var far := gates.get(info.id, 9) as int if slot == 0 else 0
		if not had.has(info.id):
			fresh[clampi(far - 2, 0, 3)].append(info.id)
		elif slot == 0 and far <= 3:
			again.append(info.id)
	var out: Array[Array] = [fresh[0], fresh[1]]
	again.sort_custom(func(a: int, b: int) -> bool: return (had[a] as int) < (had[b] as int))
	for system in again:
		out.append([system])
	out.append(fresh[2])
	out.append(fresh[3])
	return out


static func _builds(faction: String) -> bool:
	var f := Factions.get_def(faction) if faction != "" else null
	return f != null and not f.hostile


## The founders decide, not who owns it now: the simulation moves that.
static func _builder(g: Galaxy, system: int) -> String:
	var own := g.get_system(system).founder
	if _builds(own):
		return own
	for l in g.links_of(system):
		var f := g.get_system(g.other_end(l, system)).founder
		if _builds(f):
			return f
	return Factions.builders()[0].id


## The kinds `faction` builds that are of use in `system`; none where only wrecks are.
static func _kinds_for(state: GameState, system: int, faction: String) -> Array[String]:
	var may: Array[String] = []
	for e in DeepArray.stations(state, system):
		if [NpcStation.Kind.WRECK, NpcStation.Kind.NEST].has(e["kind"] as int):
			continue
		var fits: Array[String] = ["foundry"]
		if faction != "lumen":
			fits.append("bastion")
		if HullMarket.open(e) and DOCKYARD_BUILDERS.has(faction):
			fits.append("dockyard")
		if Captains.hires_here(e):
			fits.append("habitat")
		for kind in fits:
			if not may.has(kind):
				may.append(kind)
	may.sort()
	return may


## One of `may`, one that is not being built elsewhere when there is such a one.
static func _kind(state: GameState, may: Array[String], rng: RandomNumberGenerator) -> String:
	var taken: Array[String] = []
	for k in SLOTS:
		taken.append(_slot(state, k)["kind"] as String)
	var new_ones: Array[String] = may.filter(func(kind: String) -> bool: return not taken.has(kind))
	if not new_ones.is_empty():
		may = new_ones
	return may[rng.randi() % may.size()]


## A free spot by the largest station of `system`, Vector3.INF when none was found. Rocks never move aside: the spot does.
static func _spot(state: GameState, system: int, rng: RandomNumberGenerator) -> Vector3:
	var def := SystemContent.describe(state.galaxy.get_system(system), state.galaxy)
	var anchor := Vector3.ZERO
	var best := -1
	for e in def.stations:
		var kind := e["kind"] as int
		if kind == NpcStation.Kind.WRECK:
			continue
		var rank := (4 if e.get("landmark", false) else 0) + 2 * (e.get("size", 0) as int) + (1 if kind == NpcStation.Kind.SHIPYARD else 0)
		if rank > best:
			best = rank
			anchor = e["pos"] as Vector3
	var lanes := lanes_of(def)
	var own := Outposts.entries_in(state, system)
	var others: Array[Vector3] = []
	for e: Dictionary in _done(state):
		if (e["system"] as int) == system:
			others.append(GridCodec.vec_from(e["pos"]))
	for i in SPOT_TRIES:
		var angle := rng.randf() * TAU
		var d := rng.randf_range(NEAR_M + 1.0, FAR_M - 1.0)
		var y := rng.randf_range(-150.0, 150.0)
		var h := sqrt(d * d - y * y)
		var pos := anchor + Vector3(cos(angle) * h, y, sin(angle) * h)
		if _free(pos, def, lanes, own, others):
			return pos
	return Vector3.INF


## The ways traffic flies in `def`, as [from, to]: between its gates and everything but wrecks.
static func lanes_of(def: SystemDef) -> Array[Array]:
	var ends: Array[Vector3] = []
	for e in def.stations:
		if (e["kind"] as int) != NpcStation.Kind.WRECK:
			ends.append(e["pos"] as Vector3)
	var lanes: Array[Array] = []
	for a in def.gates.size():
		for b in range(a + 1, def.gates.size()):
			lanes.append([def.gates[a]["pos"], def.gates[b]["pos"]])
		for p in ends:
			lanes.append([def.gates[a]["pos"], p])
	for a in ends.size():
		for b in range(a + 1, ends.size()):
			lanes.append([ends[a], ends[b]])
	return lanes


static func _free(pos: Vector3, def: SystemDef, lanes: Array[Array], own: Array[Dictionary], others: Array[Vector3]) -> bool:
	if pos.length() + SITE_R > Tuning.g().system_hard_bound or pos.distance_to(def.arrival) < ARRIVAL_M:
		return false
	for e in def.gates:
		if pos.distance_to(e["pos"] as Vector3) < GATE_M:
			return false
	for e in def.stations:
		if pos.distance_to(e["pos"] as Vector3) < (WRECK_M if (e["kind"] as int) == NpcStation.Kind.WRECK else STATION_M):
			return false
	for e in def.rocks:
		if pos.distance_to(e["pos"] as Vector3) < ROCK_M + (e["radius"] as int) * 1.5:
			return false
	for l in lanes:
		if Geometry3D.get_closest_point_to_segment(pos, l[0] as Vector3, l[1] as Vector3).distance_to(pos) < LANE_M:
			return false
	for e in own:
		if pos.distance_to(e["pos"] as Vector3) < OUTPOST_M:
			return false
	for p in others:
		if pos.distance_to(p) < SITE_R * 2.0 + GreatWorks.WORK_CLEAR_M:
			return false
	return true


# --- records -------------------------------------------------------------------------------------

static func _id(slot: int, life: int) -> String:
	return "s%d_%d" % [slot, life]


static func _slot_of(id: String) -> int:
	return id.substr(1).get_slice("_", 0).to_int()


static func _slot(state: GameState, slot: int) -> Dictionary:
	return (state.sites["slots"] as Dictionary)[str(slot)] as Dictionary


static func _done(state: GameState) -> Array:
	return state.sites["done"] as Array


## The record of the running site `id`, {} when it runs no more.
static func _running(state: GameState, id: String) -> Dictionary:
	var slots := state.sites.get("slots", {}) as Dictionary
	for key: String in slots:
		var rec := slots[key] as Dictionary
		if (rec["system"] as int) >= 0 and _id(key.to_int(), rec["life"] as int) == id:
			return rec
	return {}


static func _bill_of(state: GameState, rec: Dictionary) -> Dictionary:
	var slots := state.sites["slots"] as Dictionary
	return bill(state.galaxy.seed, rec["kind"] as String, state.galaxy.get_system(rec["system"] as int).ring,
			(slots.find_key(rec) as String).to_int(), rec["life"] as int, mini(rec["stage"] as int, STAGES - 1))


## What is still wanted of a good of the running stage: `bill x (1 - t / 8 h)` less what he brought.
static func _left(state: GameState, rec: Dictionary, of_bill: float, brought: float) -> float:
	var t := clampf(state.world_time - (rec["since"] as int), 0.0, STAGE_S)
	return maxf(of_bill * (1.0 - floorf(t) / STAGE_S) - brought, 0.0)


static func _is_partner(e: Dictionary) -> bool:
	return (e["his"] as float) >= (e["worth"] as float) * PARTNER_SHARE - 0.001


static func _view(state: GameState, slot: int, rec: Dictionary) -> Dictionary:
	return _view_at(state, slot, rec, floori(state.world_time))


static func _view_at(state: GameState, slot: int, rec: Dictionary, now: int) -> Dictionary:
	var stage := rec["stage"] as int
	var weld := rec["weld"] as int
	var share := 1.0
	if weld <= 0 and stage < STAGES:
		var due := 0.0
		var whole := 0.0
		var rows := _bill_of(state, rec)
		var part := clampf(float(now - (rec["since"] as int)) / STAGE_S, 0.0, 1.0)
		for item: String in rows:
			var p := Economy.BASE_PRICE[item] as float
			whole += (rows[item] as float) * p
			due += maxf((rows[item] as float) * (1.0 - part) - ((rec["goods"] as Dictionary).get(item, 0.0) as float), 0.0) * p
		share = clampf(1.0 - due / whole, 0.0, 1.0)
	return {"id": _id(slot, rec["life"] as int), "slot": slot, "life": rec["life"], "kind": rec["kind"], "system": rec["system"],
			"faction": rec["faction"], "pos": GridCodec.vec_from(rec["pos"]), "yaw": float(rec["yaw"] as float), "stage": stage,
			"weld": maxi((rec["since"] as int) + weld - now, 0) if weld > 0 else 0, "share": share}


static func _done_view(e: Dictionary) -> Dictionary:
	return {"id": _id(e["slot"] as int, e["life"] as int), "slot": e["slot"], "life": e["life"], "kind": e["kind"],
			"system": e["system"], "faction": e["faction"], "pos": GridCodec.vec_from(e["pos"]), "yaw": float(e["yaw"] as float),
			"stage": STAGES, "weld": 0, "share": 1.0, "partner": _is_partner(e)}


# --- the bodies ----------------------------------------------------------------------------------

## The body of `id`; it is in the tree only while he is in its system. Null before it was ever seen.
func body(id: String) -> WorkSite:
	return _bodies.get(id) as WorkSite


## The bodies in this system that have something standing: what ships must go round.
func solid_bodies() -> Array[WorkSite]:
	var out: Array[WorkSite] = []
	for b: WorkSite in _bodies.values():
		if b.is_inside_tree() and b.shown_cells() > 0:
			out.append(b)
	return out


## The plan of `kind` in the colours of `faction`, made on a worker, one at a time; null until it is there.
func _plan_for(kind: String, faction: String) -> WorkShape.Plan:
	if _task >= 0 and WorkerThreadPool.is_task_completed(_task):
		_join_task()
	var key := kind + "/" + faction
	if _painted.has(key):
		return _painted[key] as WorkShape.Plan
	if _task < 0:
		Blocks.color(0)  # fills the lazy colour table before a worker reads it
		_task_key = key
		_task_out = []
		_task = WorkerThreadPool.add_task(FactionSites._paint.bind(kind, PAINTS.get(faction, Vector2i(0, 0)) as Vector2i, _task_out))
	return null


func _join_task() -> void:
	if _task >= 0:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
		_painted[_task_key] = _task_out[0]


## On a worker: the shape of `kind` with the faction's two paints in place of the shape's.
static func _paint(kind: String, colours: Vector2i, out: Array) -> void:
	var base := SiteShape.plan(kind)
	var made := WorkShape.Plan.new()
	made.kind = kind
	made.voxel_size = base.voxel_size
	made.order = base.order
	made.stage_end = base.stage_end
	made.radius_m = base.radius_m
	made.grid = base.grid.copy()
	for i in made.order:
		var paint := made.grid.paint[i]
		if paint == SiteShape.HULL_PAINT:
			made.grid.paint[i] = colours.x
		elif paint == SiteShape.TRIM_PAINT:
			made.grid.paint[i] = colours.y
	out.append(made)


## How many cells of its plan `site` shows: the finished stages, of the running one nine tenths as its share says, the
## rest while it is welded.
func _cells_of(site: Dictionary, plan: WorkShape.Plan) -> int:
	var stage := site["stage"] as int
	var base := plan.stage_end[stage - 1] if stage > 0 else 0
	if stage >= STAGES:
		return base
	var part := (site["share"] as float) * 0.9
	if (site["weld"] as int) > 0:
		var since := _slot(main.state, site["slot"] as int)["since"] as int
		part = 0.9 + 0.1 * clampf((main.state.world_time - since) / WELD_S, 0.0, 1.0)
	return base + floori((plan.stage_end[stage] - base) * part)


func _sync_bodies() -> void:
	if main == null or ShipCommands.refusal(main) != "":
		return
	var rows := list(main.state)
	var done := finished(main.state)
	rows.append_array(done.slice(maxi(done.size() - KEPT_BODIES, 0)))
	var seen := {}
	for site in rows:
		var id := site["id"] as String
		seen[id] = true
		var b := _bodies.get(id) as WorkSite
		if (site["system"] as int) != main.state.current_system:
			if b != null and b.is_inside_tree():
				remove_child(b)   # its meshes stay, so that he finds it at once when he comes back
			continue
		var plan := _plan_for(site["kind"] as String, site["faction"] as String)
		if plan == null:
			continue
		if b == null:
			b = WorkSite.new()
			b.name = "Site_" + id
			b.setup(plan)
			_bodies[id] = b
		if not b.is_inside_tree():
			add_child(b)
		b.place(site["pos"] as Vector3, site["yaw"] as float)
		var stage := site["stage"] as int
		var cells := _cells_of(site, plan)
		# `WorkSite` lights a finished stage only while it shows exactly that stage: hold there once when one is added.
		if stage > 0 and (_lamps_at.get(id, -1) as int) != stage:
			var edge := plan.stage_end[stage - 1]
			if b.shown_cells() == 0 or b.shown_cells() == edge or cells - b.shown_cells() > WorkSite.BULK_CELLS:
				_lamps_at[id] = stage
			else:
				cells = edge
		b.follow(cells, stage, stage < STAGES)
	for id: String in _bodies.keys():
		if not seen.has(id):
			_drop_body(id)


func _drop_body(id: String) -> void:
	var b := _bodies.get(id) as WorkSite
	_bodies.erase(id)
	_lamps_at.erase(id)
	if b != null:
		if b.get_parent() != null:
			remove_child(b)
		b.queue_free()


func _notification(what: int) -> void:
	# Bodies of other systems hang outside the tree and would outlive their owner.
	if what == NOTIFICATION_PREDELETE:
		for v: Variant in _bodies.values():
			if is_instance_valid(v) and not (v as WorkSite).is_inside_tree():
				(v as WorkSite).free()
