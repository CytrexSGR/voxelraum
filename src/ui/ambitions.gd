class_name Ambitions
## The long goals after the first steps (`Goals`): each asks for a new place, ship or skill and pays nothing but its line in
## the chronicle. The near ones of the first quarter hour ("First steps") also pay a small "reward" in credits. What the state does not keep by itself is counted in `GameState.counters`: "trade_cr", "sold_in" (system
## id as text -> 1), "nests", "large_nests", "designs", "done" (id -> world time, below 0 = before the records began) and
## "pin", "pirate_hit" (he has hit a pirate), "signals" (used up), "charted" and "found" (relic index as text -> 1, told in the chronicle). `Chronicle` fills them and marks goals done.

const GROUPS: Array[String] = ["First steps", "Trade", "Ships", "Station", "Danger", "Discovery"]
## Items tiers of a red and a purple part.
const TIER_RED := 3
const TIER_PURPLE := 4
## A freighter is no military class, so a player's hull never classifies as one: it is a long hull, short of a cruiser,
## with this much hold.
const FREIGHTER_HOLD := 45

static var _list: Array[Dictionary] = []
## The station's rank costs a look at every block of it: kept while grid, block count and yard stay.
static var _rank_key: Array = []
static var _rank := 1


## [{"id", "group", "text", "need": int, "from": int (where its progress starts), "have": Callable(Main) -> int,
## "reward": int (credits)}]
static func list() -> Array[Dictionary]:
	if _list.is_empty():
		_add("First steps", "first_sale", "Make your first sale", 1, _has_sold, 0, 150)
		_add("First steps", "first_gate", "Fly through a gate", 1, func(m: Main) -> int: return int(m.state.visited.size() > 1), 0, 150)
		_add("First steps", "first_hit", "Hit a pirate", 1, func(m: Main) -> int: return _count(m.state, "pirate_hit"), 0, 200)
		_add("Trade", "earn_10k", "Earn 10 000 Cr by trade", 10000, func(m: Main) -> int: return _count(m.state, "trade_cr"))
		_add("Trade", "earn_100k", "Earn 100 000 Cr by trade", 100000, func(m: Main) -> int: return _count(m.state, "trade_cr"))
		_add("Trade", "earn_1m", "Earn 1 000 000 Cr by trade", 1000000, func(m: Main) -> int: return _count(m.state, "trade_cr"))
		_add("Trade", "sell_10", "Sell in 10 different systems", 10,
				func(m: Main) -> int: return (m.state.counters.get("sold_in", {}) as Dictionary).size())
		_add("Trade", "friend", "Reach standing %d with a faction" % GameState.ALLIED_FROM, GameState.ALLIED_FROM, _standing)
		_add("Trade", "site_partner", "Become partner of a building site", 1, _partnerships)
		_add("Ships", "ships_2", "Own 2 ships", 2, _ships, 1)
		_add("Ships", "ships_5", "Own 5 ships", 5, _ships, 1)
		_add("Ships", "fly_freighter", "Fly a freighter", 1, _flies_freighter)
		_add("Ships", "fly_cruiser", "Fly a cruiser", 1, func(m: Main) -> int: return int(_flown_class(m) == "cruiser"))
		_add("Ships", "fly_capital", "Fly a capital", 1, func(m: Main) -> int: return int(_flown_class(m) == "capital"))
		_add("Ships", "design", "Build a ship of your own design in the yard", 1,
				func(m: Main) -> int: return _count(m.state, "designs"))
		_add("Station", "yard_3", "Shipyard level 3", 3, _yard, 1)
		_add("Station", "yard_5", "Shipyard level 5", 5, _yard, 1)
		_add("Station", "bastion", "Make your station a Bastion", 3, station_rank, 1)
		_add("Station", "citadel", "Make your station a Citadel", 4, station_rank, 1)
		_add("Station", "electronics", "Build a refinery and an electronics fab", 2, _chain)
		_add("Station", "plan", "Learn a rare plan", 1, _rare_plan)
		_add("Danger", "nest", "Destroy a pirate nest", 1, func(m: Main) -> int: return _count(m.state, "nests"))
		_add("Danger", "large_nest", "Destroy a large pirate nest", 1,
				func(m: Main) -> int: return _count(m.state, "large_nests"))
		_add("Danger", "hulk", "Strip an old hulk", 1, _hulks)
		_add("Danger", "ring_3", "Reach ring 3", 3, func(m: Main) -> int: return ring(m.state))
		_add("Danger", "ring_5", "Reach ring 5", 5, func(m: Main) -> int: return ring(m.state))
		_add("Danger", "part_red", "Fit a red part", 1, func(m: Main) -> int: return int(_best_tier(m) >= TIER_RED))
		_add("Danger", "part_purple", "Fit a purple part", 1, func(m: Main) -> int: return int(_best_tier(m) >= TIER_PURPLE))
		_add("Discovery", "signal_1", "Follow a signal to its end", 1, func(m: Main) -> int: return _count(m.state, "signals"))
		_add("Discovery", "signal_10", "Follow 10 signals", 10, func(m: Main) -> int: return _count(m.state, "signals"))
		_add("Discovery", "chart", "Finish a chart", 1, _charts)
		_add("Discovery", "relic_1", "Find one of the old places", 1, _relics)
		_add("Discovery", "relic_5", "Find all five old places", Signals.RELICS.size(), _relics)
	return _list


static func _add(group: String, id: String, text: String, need: int, have_fn: Callable, from := 0, reward := 0) -> void:
	_list.append({"id": id, "group": group, "text": text, "need": need, "from": from, "have": have_fn, "reward": reward})


static func find(id: String) -> Dictionary:
	for d in list():
		if d["id"] == id:
			return d
	return {}


## Whether this game keeps goals and a chronicle: a match and the lasting world do not.
static func active(m: Main) -> bool:
	return m != null and m.state != null and not m.state.shared.has("v") and StationMatch.of(m) == null \
			and not m.has_meta(StationMatch.LATCH)


static func done(state: GameState, id: String) -> bool:
	return (state.counters.get("done", {}) as Dictionary).has(id)


## World time the goal was reached, below 0 for before the records began.
static func done_at(state: GameState, id: String) -> float:
	return (state.counters.get("done", {}) as Dictionary).get(id, -1.0) as float


static func have(m: Main, id: String) -> int:
	var d := find(id)
	return 0 if d.is_empty() else (d["have"] as Callable).call(m) as int


static func met(m: Main, d: Dictionary) -> bool:
	var at := (d["have"] as Callable).call(m) as int
	return at >= (d["need"] as int)


## 0..1 of the way there.
static func share(m: Main, d: Dictionary) -> float:
	var from := d["from"] as int
	var at := (d["have"] as Callable).call(m) as int
	return clampf(float(at - from) / float((d["need"] as int) - from), 0.0, 1.0)


## Picks goal `id` for the "Next:" line; the picked one again lets go.
static func pin(state: GameState, id: String) -> void:
	state.counters["pin"] = "" if state.counters.get("pin", "") == id else id


## The goal on the "Next:" line: the picked one, else the nearest by share done; {} when none is left.
static func next_def(m: Main) -> Dictionary:
	var picked := find(m.state.counters.get("pin", "") as String)
	if not picked.is_empty() and not done(m.state, picked["id"] as String):
		return picked
	var best := {}
	var best_share := -1.0
	for d in list():
		if done(m.state, d["id"] as String):
			continue
		var s := share(m, d)
		if s > best_share:
			best = d
			best_share = s
	return best


static func next_line(m: Main) -> String:
	if not active(m) or m.state.creative:
		return ""
	var d := next_def(m)
	if d.is_empty():
		return ""
	var progress := progress_text(m, d)
	return "Next: %s%s" % [d["text"], "" if progress == "" else ", " + progress]


## "4 of 10", "" for a goal that is only yes or no.
static func progress_text(m: Main, d: Dictionary) -> String:
	var need := d["need"] as int
	if need <= 1:
		return ""
	return "%s of %s" % [_number(clampi((d["have"] as Callable).call(m) as int, 0, need)), _number(need)]


static func _number(n: int) -> String:
	return Hud.format_credits(n).trim_suffix(" " + Economy.CREDITS_NAME)


# --- progress --------------------------------------------------------------------------------------

static func _count(state: GameState, key: String) -> int:
	return state.counters.get(key, 0) as int


static func _has_sold(m: Main) -> int:
	return int(m.state.trade_log.any(func(r: Dictionary) -> bool: return (r["units"] as float) > 0.0))


static func _standing(m: Main) -> int:
	var best := 0
	for f: String in m.state.reputation:
		best = maxi(best, m.state.reputation[f] as int)
	return best


static func _partnerships(m: Main) -> int:
	var n := 0
	for site in FactionSites.finished(m.state):
		n += int(site["partner"] as bool)
	return n


static func _ships(m: Main) -> int:
	var n := 1
	for e in m.state.hangar:
		if e["state"] != Hangar.LOST:
			n += 1
	return n


## The ship he flies as its design has it, null in the escape pod.
static func _design(m: Main) -> VoxelGrid:
	var ship := m.player
	if not is_instance_valid(ship) or ship.is_escape:
		return null
	return ship.design if ship.design != null else ship.grid


static func _length_m(m: Main, design: VoxelGrid) -> float:
	var box := ShieldSystem._grid_bounds(design).size
	return box[box.max_axis_index()] * m.player.voxel_size


static func _flown_class(m: Main) -> String:
	var design := _design(m)
	if design == null:
		return ""
	var cls := ShipClasses.hull_class(_length_m(m, design), design.count)
	return cls.id if cls != null else ""


static func _flies_freighter(m: Main) -> int:
	var design := _design(m)
	if design == null or Modules.units(design, Blocks.CARGO) < FREIGHTER_HOLD:
		return 0
	var length := _length_m(m, design)
	return int(length >= ShipClasses.get_def("freighter").length_min_m and length < ShipClasses.get_def("cruiser").length_min_m)


static func _yard(m: Main) -> int:
	return m.station.shipyard_level if is_instance_valid(m.station) else 1


## Rank of the home station, 1 to 5.
static func station_rank(m: Main) -> int:
	if not is_instance_valid(m.station) or m.station.grid == null:
		return 1
	var key := [m.station.grid.get_instance_id(), m.station.grid.count, m.station.shipyard_level]
	if key != _rank_key:
		_rank_key = key
		_rank = HomeStanding.of(m.station, m.state)["rank"] as int
	return _rank


static func _chain(m: Main) -> int:
	if not is_instance_valid(m.station) or m.station.grid == null:
		return 0
	var n := 0
	for id: int in [Blocks.REFINERY, Blocks.ELECTRONICS_FAB]:
		n += int(not Modules.anchors(m.station.grid, id).is_empty())
	return n


static func _rare_plan(m: Main) -> int:
	for id in m.state.item_plans:
		if (Items.parse(id).get("tier", 0) as int) >= Workshop.PLAN_FROM_TIER:
			return 1
	return 0


## The best tier fitted to the ship he flies or to his station.
static func _best_tier(m: Main) -> int:
	var best := 0
	var bodies: Array[VoxelBody] = [m.player, m.station]
	for body in bodies:
		if not is_instance_valid(body) or body.grid == null:
			continue
		for id: Variant in body.grid.items.values():
			best = maxi(best, Items.parse(str(id)).get("tier", 0) as int)
	return best


static func _hulks(m: Main) -> int:
	var n := 0
	for key: String in m.state.destroyed_npc:
		n += int(key.begins_with("salvage_stripped:"))
	return n


static func _charts(m: Main) -> int:
	var n := 0
	for pieces: Variant in (m.state.finds.get("pieces", {}) as Dictionary).values():
		n += int((pieces as float) >= Signals.PIECES)
	return n


static func _relics(m: Main) -> int:
	return (m.state.finds.get("relics", {}) as Dictionary).size()


## The outermost ring he has seen.
static func ring(state: GameState) -> int:
	var best := 0
	for id in state.visited:
		var info := state.galaxy.get_system(id)
		if info != null:
			best = maxi(best, info.ring)
	return best
