class_name Leads
## What can be done from where the player is, with the ship he flies, best first (docs/plan-sandbox-10-leads.md). All
## static. It reads only: nothing is accepted or bought, and no generator of the state is drawn from. Only what he can know
## is named: price records, the map, visited systems, the deep array, sightings, rumours and charts.
##
## Gathering is split: `start` gives a `Gather`, `step` does a slice of it. A row:
## {"key", "kind", "group", "title", "todo", "system", "gates", "place", "pay" (-1 none), "pay_text", "minutes" (-1),
## "danger" 0..3, "missing" ("" = can be done now), "score", "nav": {"type", "id", "pos"}}.
## Kind "mine" digs ore from the rocks here and sells it, kind "board" names an outpost he has not been to yet.

const GROUPS: Array[String] = ["All", "Trade", "Contracts", "Fight", "Find", "Build"]
const DANGER_WORDS: Array[String] = ["calm", "a fight", "hard for this ship", "too strong for this ship"]
## A fight is calm below the first of these (strength of the enemies over his), a fight below the second, hard below the
## third. Set so that the start ship, a frigate and a cruiser read as measured (docs/decisions.md, step 8).
const DANGER_AT: Array[float] = [0.25, 0.75, 1.57]
## `strength_of` of a frigate and a cruiser as the Shipwrights sell them (measured 52.3..52.7 and 133.0..133.3).
const FRIGATE_STRENGTH := 52.0
const CRUISER_STRENGTH := 133.0
## The class a warlord of each ring asks for (`Warlords.HARD`: against it and his escorts about one fight in two).
const WARLORD_ASKS := {3: FRIGATE_STRENGTH, 4: CRUISER_STRENGTH, 5: CRUISER_STRENGTH, 6: CRUISER_STRENGTH}

## Rows of one kind on "All".
const PER_KIND := 4
const MISSING_SHARE := 0.25
const HERE_BONUS := 1.5
## Credits a minute a lead without a number of its own stands for.
const WORTH := {"contract": 500.0, "mission": 600.0, "site": 300.0, "work": 250.0, "warlord": 400.0, "nest": 300.0,
	"signal": 400.0, "chart": 500.0, "hull": 350.0, "captain": 450.0, "mine": 700.0, "board": 400.0}

const CONTRACT_GATES := MissionBoard.REACH_HOPS
const WARLORD_GATES := 5
const NEST_GATES := 3
const RUN_ROWS := 6
## Rows of outposts he has not been to, the nearest.
const BOARD_ROWS := 2
## The autopilot mining one ore (`MineExec`), measured on the rocks around the home station: this much of the ore cells
## of the rocks it works ends up aboard; in a rock of nothing but that ore it digs about this many times what a captain's
## laser does, less the more other ore it has to cut through (that share plus `MINE_SOLO` of it), and each rock costs
## some seconds on top (flying round to it).
const MINE_KEEP := 0.96
const MINE_PEAK := 1.75
const MINE_SOLO := 0.2
const MINE_ROCK_S := 3.0
## A mining lead in pirate space counts this much of its score, by danger.
const MINE_DANGER_SCORE := [1.0, 0.15, 0.07, 0.05]
## Seconds a wreck to scan takes besides the way to the giver.
const SCAN_WRECK_S := 150.0
## Where the course to a damaged gate ends, short of it: well inside `MissionBoard.REPAIR_RANGE`.
const GATE_SHORT_M := 120.0
## Seconds a fight adds to the way.
const FIGHT_S := 180.0
## Time a unit of work is expected to take (us): it is not begun when less than this is left of a step.
const ITEM_US := 100
const REACH_US := 450
const SYSTEM_US := 200
const BOARD_US := 700
const OFFER_US := 200
## A haul job reads the trade posts around its giver in one piece (1 ms and more): more than a step, so it starts one.
const HAUL_US := 1000
const ROWS_US := 250

const PIRATE_SENTENCE := " The way leads through pirate space."
const NO_WAY := "the way there is closed"
const NO_NAV := {"type": "none", "id": "", "pos": Vector3.ZERO}
## What a kind of job asks for, said after where to take it.
const JOB_HINTS := {"showcase": " It pays for a brighter home station.", "ship_order": " You design the ship and hand in its blueprint.",
	"scan": " Staying close to a wreck scans it."}


class Ctx:
	var main: Main
	var state: GameState
	var view: EconView
	## system id -> gates from where he is, over open lanes; `any` counts the closed ones too.
	var here := {}
	var any := {}
	## `strength_of` his ship.
	var strength := 1.0
	## The whole hold and what is free of it now, in units.
	var hold := 0.0
	var room := 0.0
	var credits := 0


## Beauty of the home station as last counted (some milliseconds of work): [instance id, its `shape_rev`, score].
static var _beauty: Array = []


class Gather:
	var rows: Array[Dictionary] = []
	var ctx: Ctx
	## Work left: {"run": (Gather, deadline us) -> bool done, "us": expected time}.
	var _units: Array[Dictionary] = []
	var _at := 0
	## The price records and the runs from here.
	var search: PriceBook.RunSearch
	## Contract givers: system content is read once.
	var wrecks := PackedStringArray()
	var wreck_system := 0
	## The rocks here that hold ore and no own station unloads at: block -> [[cells, instance id, position, distance²,
	## share of that ore among the ore of the rock]].
	var ore_rocks := {}
	## The ore that brings most a minute so far, {} before any.
	var best_ore := {}
	## Outposts listed that he has not been to.
	var boards := 0

	func add(run: Callable, us: int) -> void:
		_units.append({"run": run, "us": us})

	## Works for about `budget_us`; true when all is gathered.
	func step(budget_us: int) -> bool:
		var deadline := Time.get_ticks_usec() + budget_us
		var first := true
		while _at < _units.size():
			var unit := _units[_at]
			if not first and Time.get_ticks_usec() + (unit["us"] as int) > deadline:
				break
			if not ((unit["run"] as Callable).call(self, deadline) as bool):
				break
			_at += 1
			first = false
		if _at < _units.size():
			return false
		_units.clear()
		_at = 0
		return true


# --- gathering -----------------------------------------------------------------------------------

static func start(m: Main) -> Gather:
	var g := Gather.new()
	if not Ambitions.active(m) or not is_instance_valid(m.player):
		return g
	g.ctx = _context(m)
	_add_trade(g)
	g.add(_contracts, SYSTEM_US)
	g.add(_boards, ROWS_US)
	g.add(_missions, ROWS_US)
	g.add(_sites, REACH_US)
	g.add(_works, ROWS_US)
	g.add(_warlords, ROWS_US)
	g.add(_stations_near, ROWS_US)
	g.add(_adrift, ROWS_US)
	g.add(_signals, ROWS_US)
	g.add(_charts, BOARD_US)
	g.add(_captains, ROWS_US)
	return g


## Everything in one go (tests; the page uses `start`).
static func now(m: Main) -> Array[Dictionary]:
	var g := start(m)
	while not g.step(1_000_000):
		pass
	return g.rows


## The `limit` best of `rows`: of `group`, "All" for every group, where no kind takes more than `PER_KIND` places. What can
## be done now comes first, whatever the rest would pay.
static func shown(rows: Array[Dictionary], group: String, limit := 12) -> Array[Dictionary]:
	var sorted := rows.duplicate()
	sorted.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if (a.get("missing", "") == "") != (b.get("missing", "") == ""):
			return a.get("missing", "") == ""
		if (a["score"] as float) != (b["score"] as float):
			return (a["score"] as float) > (b["score"] as float)
		return (a["key"] as String) < (b["key"] as String))
	var out: Array[Dictionary] = []
	var of_kind := {}
	for r: Dictionary in sorted:
		if group != "All" and r["group"] != group:
			continue
		var n := (of_kind.get(r["kind"], 0) as int) + 1
		if group == "All" and n > PER_KIND:
			continue
		of_kind[r["kind"]] = n
		out.append(r)
		if out.size() >= limit:
			break
	return out


static func _context(m: Main) -> Ctx:
	var c := Ctx.new()
	c.main = m
	c.state = m.state
	c.view = EconView.of(m)
	c.here = PriceBook.reach(m.state, m.state.current_system)
	c.any = GalaxyMap.hops_from(m.state.galaxy, m.state.current_system, m.state.galaxy.systems.size(), m.state)
	c.strength = maxf(strength_of(m.player), 0.1)
	c.room = m.player.goods_room()
	c.hold = c.room + m.player.goods_used()
	c.credits = m.state.credits
	return c


# --- danger --------------------------------------------------------------------------------------

## The measure of `ClassPower.row` for the ship as it is flown: sqrt(hit points / 1600 * damage a second / 40).
static func strength_of(ship: Ship) -> float:
	var dps := float(mini(ship.lasers_local.size(), ship.max_lasers())) * Tuning.g().combat_dps
	for id: int in [Blocks.CANNON_S, Blocks.MISSILE_S, Blocks.MISSILE_M, Blocks.TORPEDO_L, Blocks.TURRET]:
		for i in Modules.anchors(ship.grid, id):
			var def := Weapons.for_anchor(ship.grid, i)
			if def != null:
				dps += Weapons.dps(def, ship.faction)
	var shield := ship.shield.capacity if ship.shield != null and is_instance_valid(ship.shield) else 0.0
	return sqrt((ship.initial_hp + shield) / 1600.0 * dps / 40.0)


## The pirates of a `ring`: the classes of a raid there (`SiteFights.RAIDS`) at the level pirates have in it.
static func ring_force(ring: int) -> float:
	var classes := SiteFights.RAIDS[clampi(ring, SiteFights.RAIDS.keys().min() as int, SiteFights.RAIDS.keys().max() as int)] as Array
	if ring < 1:
		classes = classes.slice(0, 1)
	var sum := 0.0
	for c: String in classes:
		sum += ClassPower.row(c, "pirates")["power"] as float
	return sum * sqrt(1.0 + Tuning.g().pirate_level_dmg * float(maxi(ring, 0)))


## 0..3, an index of `DANGER_WORDS`.
static func danger_of(force: float, strength: float) -> int:
	var ratio := force / maxf(strength, 0.001)
	for k in DANGER_AT.size():
		if ratio < DANGER_AT[k]:
			return k
	return DANGER_AT.size()


## What is missing when `force` is too much for his ship.
static func _bigger(force: float) -> String:
	var need := force / DANGER_AT[2]
	if need <= FRIGATE_STRENGTH:
		return "needs a frigate or larger"
	return "needs a cruiser or larger" if need <= CRUISER_STRENGTH else "needs a capital ship"


static func _pirate_system(state: GameState, system: int) -> bool:
	if state.galaxy.get_system(system).type == SystemInfo.Type.PIRATE_NEST:
		return true
	var def := Factions.get_def(state.sim.owner(system)) if state.sim != null else null
	return def != null and (def.sim_role == "raider" or def.hostile)


## The highest ring of the pirate systems one way from the start of `dist` to `target` enters, -1 for none.
static func _pirate_ring(state: GameState, dist: Dictionary, target: int) -> int:
	var at := target
	var worst := -1
	var d := dist.get(target, -1) as int
	while d > 0:
		if _pirate_system(state, at):
			worst = maxi(worst, state.galaxy.get_system(at).ring)
		for l in state.galaxy.lanes_for(at, state):
			var v := state.galaxy.other_end(l, at)
			if (dist.get(v, -1) as int) == d - 1 and state.galaxy.lane_open(l, state):
				at = v
				break
		d -= 1
	return worst


# --- rows ----------------------------------------------------------------------------------------

static func _name(state: GameState, system: int) -> String:
	return state.galaxy.get_system(system).name


static func _minutes(gates: int, extra_s := 0.0) -> float:
	return (PriceBook.RUN_BASE_S + PriceBook.RUN_GATE_S * float(maxi(gates, 0)) + extra_s) / 60.0


## Adds a row. `gain` is what the score counts when it is not `pay`; `force` the enemies, 0 for none.
static func _add_row(g: Gather, kind: String, group: String, key: String, title: String, todo: String, system: int, place: String,
		pay: int, pay_text: String, minutes: float, force: float, missing: String, nav: Dictionary, gain := -1) -> Dictionary:
	var c := g.ctx
	var danger := 0 if force <= 0.0 else danger_of(force, c.strength)
	var gates := c.here.get(system, -1) as int
	if gates < 0:
		gates = c.any.get(system, -1) as int
		missing = NO_WAY
	if gates < 0:
		return {}
	if missing == "" and danger >= DANGER_AT.size():
		missing = _bigger(force)
	var counted := gain if gain >= 0 else pay
	var score := float(counted) / minutes if counted >= 0 and minutes > 0.0 else WORTH.get(kind, 250.0) as float
	if missing != "":
		score *= MISSING_SHARE
	if system == c.state.current_system:
		score *= HERE_BONUS
	var row := {"key": key, "kind": kind, "group": group, "title": title, "todo": todo, "system": system, "gates": gates,
		"place": place, "pay": pay, "pay_text": pay_text, "minutes": minutes, "danger": danger, "missing": missing,
		"score": score, "nav": nav.duplicate()}
	g.rows.append(row)
	return row


## A way that enters pirate space: the danger of its pirates, said in the todo.
static func _mark_way(g: Gather, row: Dictionary, ring: int) -> void:
	if row.is_empty() or ring < 0:
		return
	row["danger"] = maxi(maxi(danger_of(ring_force(ring), g.ctx.strength), 1), row["danger"] as int)
	row["todo"] = (row["todo"] as String) + PIRATE_SENTENCE


static func _nav(type: String, id: String, pos := Vector3.ZERO) -> Dictionary:
	return {"type": type, "id": id, "pos": pos}


## A station of `system` as a place to set a course to.
static func _station_nav(state: GameState, system: int, id: String) -> Dictionary:
	if id == "home" or Outposts.is_id(id):
		return _nav("station", id)
	for e in DeepArray.stations(state, system):
		if (e["id"] as String) == id:
			return _nav("station", id, e.get("pos", Vector3.ZERO) as Vector3)
	return _nav("station", id)


static func _destroyed(state: GameState, station_id: String) -> bool:
	return (state.destroyed_npc.get(station_id, 0.0) as float) > state.world_time


# --- trade ---------------------------------------------------------------------------------------

## The runs of `PriceBook.runs`, searched step by step, and the best sale of what is in the hold.
static func _add_trade(g: Gather) -> void:
	var c := g.ctx
	if not Tuning.g().econ_enabled or not c.view.enabled():
		return
	g.search = PriceBook.RunSearch.new(c.view, "local", c.state.current_system, c.hold, c.credits, RUN_ROWS, c.here)
	g.add(func(into: Gather, deadline: int) -> bool:
		return into.search.step(maxi(deadline - Time.get_ticks_usec(), 0)), REACH_US)
	for item: String in Economy.ITEMS:
		g.add(func(into: Gather, _deadline: int) -> bool:
			_sales_of(into, item)
			return true, ITEM_US)
	g.add(_run_rows, ROWS_US)
	_add_mining(g)


## One unit per rock here, then the row: it needs the price records read above.
static func _add_mining(g: Gather) -> void:
	var space := g.ctx.main.system
	if space == null or _mining_power(g.ctx.main.player) <= 0.0:
		return
	for rock: Variant in space.rocks:
		if not is_instance_valid(rock):
			continue
		var iid := (rock as Object).get_instance_id()
		g.add(func(into: Gather, _deadline: int) -> bool:
			_read_rock(into, iid)
			return true, ITEM_US)
	# One ore a piece: each looks through all price records.
	for block: int in Economy.ORE_ITEM:
		g.add(func(into: Gather, _deadline: int) -> bool:
			_weigh_ore(into, block)
			return true, REACH_US)
	g.add(_mine_row, ROWS_US)


## The mining factors of his lasers that feed from the reactor, summed; 0 without one or without an ore hold.
static func _mining_power(ship: Ship) -> float:
	var sum := 0.0
	for k in mini(ship.lasers_local.size(), ship.max_lasers()):
		sum += ship.laser_mod(k, true).mult("mining")
	return sum if ship.ore_cap >= 1.0 else 0.0


static func _read_rock(g: Gather, iid: int) -> void:
	var m := g.ctx.main
	var rock := _live_rock(iid)
	if rock == null or MineExec.unloads_at(m, m.player, rock):
		return
	var far := rock.global_position.distance_squared_to(m.player.global_position)
	var counts := {}
	var all := 0
	for block: int in Economy.ORE_ITEM:
		counts[block] = rock.grid.count_of(block)
		all += counts[block] as int
	for block: int in counts:
		var cells := counts[block] as int
		if cells > 0:
			(g.ore_rocks.get_or_add(block, []) as Array).append([cells, iid, rock.com_world(), far, float(cells) / all])


static func _live_rock(iid: int) -> VoxelBody:
	if not is_instance_id_valid(iid):
		return null
	var rock := instance_from_id(iid) as VoxelBody
	if rock == null or rock.grid == null or not rock.is_inside_tree() or rock.is_queued_for_deletion():
		return null
	return rock


## The richest of `rocks` (the nearer of two alike), where the digging starts.
static func _richest(rocks: Array) -> Array:
	var best: Array = []
	for r: Array in rocks:
		if best.is_empty() or (r[0] as int) > (best[0] as int) or ((r[0] as int) == (best[0] as int) and (r[3] as float) < (best[3] as float)):
			best = r
	return best


## What the autopilot brings when it starts at the richest rock and goes on to the nearest one with that ore, as
## `MineExec` does: {"units", "seconds" of digging, "iid" of the first}. `rocks` as in `Gather.ore_rocks`, `peak` the
## units a second in a rock of that ore alone.
static func _dig_plan(rocks: Array, room: float, peak: float) -> Dictionary:
	var left := rocks.duplicate()
	var at := _richest(left)
	var out := {"units": 0.0, "seconds": 0.0, "iid": at[1]}
	while not at.is_empty():
		left.erase(at)
		var got := minf((at[0] as int) * MINE_KEEP, room - (out["units"] as float))
		out["units"] = (out["units"] as float) + got
		out["seconds"] = (out["seconds"] as float) + got / (peak * (MINE_SOLO + (at[4] as float))) + MINE_ROCK_S
		if (out["units"] as float) >= room:
			break
		var next: Array = []
		var near := MineExec.NEXT_ROCK_M
		for r: Array in left:
			var d := (r[2] as Vector3).distance_to(at[2] as Vector3)
			if d <= near:
				near = d
				next = r
		at = next
	out["units"] = floorf(out["units"] as float)
	return out


## Pirates roam the system he is in (patrols or the guards of a nest), not just the gates on a way.
static func _pirates_here(m: Main) -> bool:
	if m.system == null or m.system.def == null:
		return false
	var p := m.system.def.pirates
	if (p.get("guards", 0) as int) > 0:
		return true
	return (p.get("patrols", 0) as int) > 0 and not FactionSites.no_random_pirates(m.state, m.state.current_system)


## What `block` of the rocks here would bring, kept in `best_ore` when it beats the ores before it: digging it with his
## mining lasers into the room of his ore hold, then selling it where his price records say it pays best.
static func _weigh_ore(g: Gather, block: int) -> void:
	if not g.ore_rocks.has(block):
		return
	var c := g.ctx
	var ship := c.main.player
	var room := ship.ore_cap if ship.ore_room() < 1.0 else ship.ore_room()
	var item := Economy.ORE_ITEM[block] as String
	# Units a second in a rock of that ore alone.
	var rate := _mining_power(ship) * (CaptainRuns.ORE_PER_LASER_MIN.get(item, 0.0) as float) / 60.0 * MINE_PEAK
	if rate <= 0.0:
		return
	var plan := _dig_plan(g.ore_rocks[block] as Array, room, rate)
	var units := plan["units"] as float
	if units < 1.0:
		return
	var dig_s := plan["seconds"] as float
	var sale := {}
	var total := -1
	var worth := units * (Economy.BASE_PRICE.get(item, 0.0) as float)
	var per := worth / _minutes(1, dig_s)
	for s in PriceBook._offers(g.search.known, item, "sell", c.here, ""):
		if (s["gates"] as int) < 0:
			continue
		var got := PriceBook.sale_total(s["unit"] as float, s["stock"] as float, units, s["target"] as float,
				s["kind"] as int, s["room"] as float)
		var here_per := float(got) / _minutes(s["gates"] as int, dig_s)
		if sale.is_empty() or here_per > per:
			sale = s
			total = got
			per = here_per
	# A place known to buy it beats a guess.
	var best := g.best_ore
	var better := best.is_empty() or (best["sale"] as Dictionary).is_empty() and not sale.is_empty()
	if not better and (best["sale"] as Dictionary).is_empty() == sale.is_empty():
		better = per > (best["per"] as float)
	if better:
		g.best_ore = {"item": item, "units": units, "dig_s": dig_s, "iid": plan["iid"], "sale": sale, "pay": total, "per": per}


## The row of the best ore `_weigh_ore` found.
static func _mine_row(g: Gather, _deadline: int) -> bool:
	var c := g.ctx
	var full := c.main.player.ore_room() < 1.0
	var best := g.best_ore
	if best.is_empty():
		return true
	var item := Economy.item_name(best["item"] as String)
	var sale := best["sale"] as Dictionary
	var pay := best["pay"] as int
	var gates := 1 if sale.is_empty() else sale["gates"] as int
	var at := "any trade post" if sale.is_empty() else sale["title"] as String
	var away := "" if sale.is_empty() or gates <= 0 else ", %s from here" % _gates_word(gates)
	var nav := _nav("rock", str(best["iid"]))
	nav["ore"] = best["item"]
	nav["after"] = "Sell it at %s%s." % [at, away]
	nav["units"] = best["units"]
	var force := ring_force(c.state.galaxy.get_system(c.state.current_system).ring) if _pirates_here(c.main) else 0.0
	var row := _add_row(g, "mine", "Trade", "mine:%s" % best["item"], "Mine %s and sell it" % item,
			"Mine %d %s from the rocks here, keeping only that ore, then sell it at %s." % [roundi(best["units"] as float), item, at],
			c.state.current_system, "rocks here" + ("" if away == "" else ", then " + _gates_word(gates)), pay,
			"price not known yet" if pay < 0 else "about %s" % Hud.format_credits(pay),
			_minutes(gates, best["dig_s"] as float), force,
			"your ore hold is full, sell the load first" if full else "", nav)
	if row.is_empty():
		return true
	if force > 0.0:
		row["danger"] = maxi(row["danger"] as int, 1)
		row["score"] = (row["score"] as float) * (MINE_DANGER_SCORE[row["danger"] as int] as float)
		row["todo"] = (row["todo"] as String) + " Pirates roam this system."
	if not sale.is_empty():
		_mark_way(g, row, _pirate_ring(c.state, c.here, sale["system"] as int))
	return true


static func _gates_word(gates: int) -> String:
	return "%d %s" % [gates, "gate" if gates == 1 else "gates"]


## The sale of what he holds of `item`.
static func _sales_of(g: Gather, item: String) -> void:
	var c := g.ctx
	if c.main.player.hold_units(item) < 1.0:
		return
	var sales: Array[Dictionary] = []
	for s in PriceBook._offers(g.search.known, item, "sell", c.here, ""):
		if (s["gates"] as int) >= 0:
			sales.append(s)
	_sell_row(g, item, sales)


static func _sell_row(g: Gather, item: String, sales: Array[Dictionary]) -> void:
	var c := g.ctx
	var held := c.main.player.hold_units(item)
	var pick := {}
	var most := 0
	for s in sales:
		var total := PriceBook.sale_total(s["unit"] as float, s["stock"] as float, held, s["target"] as float, s["kind"] as int,
				s["room"] as float)
		if total > most or (total == most and not pick.is_empty() and (s["gates"] as int) < (pick["gates"] as int)):
			most = total
			pick = s
	if pick.is_empty():
		return
	var sys := pick["system"] as int
	var row := _add_row(g, "sell", "Trade", "sell:%s" % item, "Sell your %s" % Economy.item_name(item),
			"Sell %d %s at %s." % [floori(held), Economy.item_name(item), pick["title"]], sys, pick["title"] as String, most,
			"about %s" % Hud.format_credits(most), _minutes(pick["gates"] as int), 0.0, "",
			_station_nav(c.state, sys, pick["station"] as String))
	_mark_way(g, row, _pirate_ring(c.state, c.here, sys))


static func _run_rows(g: Gather, _deadline: int) -> bool:
	var c := g.ctx
	for r in g.search.results():
		var item := Economy.item_name(r["item"] as String)
		var units := floori(r["units"] as float)
		var buy_sys := r["buy_system"] as int
		var sell_sys := r["sell_system"] as int
		var missing := "needs %d free units in your hold" % units if float(units) > c.room + 0.001 else ""
		# `system` is where the run begins: that is where "Go" leads.
		var row := _add_row(g, "run", "Trade", "run:%s:%s:%s" % [r["item"], r["buy_station"], r["sell_station"]],
				"%s to %s" % [item, r["sell_system_name"]],
				"Buy %d %s at %s, then sell it at %s." % [units, item, r["buy_title"], r["sell_title"]], buy_sys, r["buy_title"] as String,
				r["profit"] as int, "about %s profit" % Hud.format_credits(r["profit"] as int), r["minutes"] as float, 0.0, missing,
				_station_nav(c.state, buy_sys, r["buy_station"] as String))
		var way := _pirate_ring(c.state, c.here, buy_sys)
		way = maxi(way, _pirate_ring(c.state, g.search.from_buy[buy_sys] as Dictionary, sell_sys))
		_mark_way(g, row, way)
	return true


# --- contracts and missions ----------------------------------------------------------------------

## One unit per system whose outposts he knows about: visited, or in the reach of his array.
static func _contracts(g: Gather, _deadline: int) -> bool:
	var c := g.ctx
	if c.main.missions == null:
		return true
	var array := DeepArray.reach(c.state)
	for sys: int in c.here:
		if (c.here[sys] as int) <= CONTRACT_GATES and (c.state.visited.has(sys) or array.has(sys)):
			g.add(func(into: Gather, _d: int) -> bool:
				_add_givers(into, sys)
				return true, SYSTEM_US)
	return true


## True for an outpost that would give him work: friendly enough, standing, with jobs of its own.
static func _gives_work(state: GameState, entry: Dictionary) -> bool:
	var fid := entry.get("faction", "") as String
	var def := Factions.get_def(fid) if fid != "" else null
	return (entry["kind"] as int) == NpcStation.Kind.OUTPOST and def != null and not def.hostile and not def.mission_kinds.is_empty() \
			and state.standing(fid) != GameState.Standing.HOSTILE and not _destroyed(state, entry["id"] as String)


## The nearest outposts the map shows that he has not been to: that there are jobs, not which. The map shows one where a
## price record names it, and at the seat of a faction.
static func _boards(g: Gather, _deadline: int) -> bool:
	var c := g.ctx
	if c.main.missions == null:
		return true
	var array := DeepArray.reach(c.state)
	var priced := {}
	for sid: String in c.state.price_seen:
		priced[Trade.system_of(sid)] = true
	var found: Array = []
	for system: int in GalaxyMap.known_systems(c.state):
		var gates := c.here.get(system, -1) as int
		if gates > 0 and gates <= CONTRACT_GATES and not c.state.visited.has(system) and not array.has(system) \
				and (priced.has(system) or c.state.galaxy.get_system(system).type == SystemInfo.Type.FACTION_CORE):
			found.append([gates, system])
	found.sort()
	for pair: Array in found:
		var system := pair[1] as int
		g.add(func(into: Gather, _d: int) -> bool:
			_board_row(into, system)
			return true, SYSTEM_US)
	return true


static func _board_row(g: Gather, system: int) -> void:
	var c := g.ctx
	if g.boards >= BOARD_ROWS:
		return
	var seat := c.state.galaxy.get_system(system).type == SystemInfo.Type.FACTION_CORE
	for entry in DeepArray.stations(c.state, system):
		var id := entry["id"] as String
		if not (seat or c.state.price_seen.has(id)) or not _gives_work(c.state, entry):
			continue
		var place := Trade.station_title(c.state, entry)
		var row := _add_row(g, "board", "Contracts", "board:%s" % id, "%s: contracts" % place,
				"Fly to %s and dock there to see the jobs on offer." % place, system, place, -1, "rewards not known yet",
				_minutes(c.here.get(system, 0) as int), 0.0, "", _station_nav(c.state, system, id))
		_mark_way(g, row, _pirate_ring(c.state, c.here, system))
		g.boards += 1
		return


## The offers of the board (`MissionBoard.offers`), one slot per unit: a whole board at once takes several ms.
static func _add_givers(g: Gather, system: int) -> void:
	var state := g.ctx.state
	for entry in DeepArray.stations(state, system):
		if not _gives_work(state, entry):
			continue
		var def := Factions.get_def(entry["faction"] as String)
		g.add(func(into: Gather, _d: int) -> bool:
			for offer in into.ctx.main.missions.sim_offers(entry):
				_contract_row(into, entry, offer)
			return true, BOARD_US)
		if def.mission_kinds.has("scan"):
			g.add(_find_wrecks, SYSTEM_US)
		for slot in MissionBoard.OFFERS:
			var kind := def.mission_kinds[_slot_rng(g, entry, slot).randi() % def.mission_kinds.size()]
			g.add(func(into: Gather, _d: int) -> bool:
				_offer_slot(into, entry, def, slot)
				return true, HAUL_US if kind == "haul" else OFFER_US)


## A scan job only asks whether enough wrecks are unscanned. Three are enough to know, without building every system of the
## galaxy as the board does when it is asked for the first time.
static func _find_wrecks(g: Gather, deadline: int) -> bool:
	var state := g.ctx.state
	var did := false
	while g.wrecks.size() < 3 and g.wreck_system < state.galaxy.systems.size():
		if did and Time.get_ticks_usec() + SYSTEM_US > deadline:
			return false
		for e in DeepArray.stations(state, g.wreck_system):
			if (e["kind"] as int) == NpcStation.Kind.WRECK and not Salvage.is_hulk(e) and not state.scanned.has(e["id"] as String):
				g.wrecks.append(e["id"] as String)
		g.wreck_system += 1
		did = true
	return true


static func _slot_rng(g: Gather, entry: Dictionary, slot: int) -> RandomNumberGenerator:
	return Galaxy.make_rng(Galaxy.mix(Galaxy.mix(entry["seed"] as int, g.ctx.main.missions.epoch()), 7300 + slot))


static func _offer_slot(g: Gather, entry: Dictionary, def: FactionDef, slot: int) -> void:
	var board := g.ctx.main.missions
	var station := entry["id"] as String
	var info := g.ctx.state.galaxy.get_system(Trade.system_of(station))
	var epoch := board.epoch()
	var rng := _slot_rng(g, entry, slot)
	var kinds := def.mission_kinds
	var first := rng.randi() % kinds.size()
	var kept := board._wrecks
	var kept_of := board._wrecks_of
	if kept_of != g.ctx.state.galaxy:
		board._wrecks = g.wrecks
		board._wrecks_of = g.ctx.state.galaxy
	var offer := {}
	for k in kinds.size():
		offer = board._generate(kinds[(first + k) % kinds.size()], entry, info, def, rng)
		if not offer.is_empty():
			break
	board._wrecks = kept
	board._wrecks_of = kept_of
	if offer.is_empty():
		return
	offer["uid"] = "%s:%d:%d" % [station, epoch, slot]
	if not board._taken().has(offer["uid"]):
		_contract_row(g, entry, offer)


static func _contract_row(g: Gather, entry: Dictionary, offer: Dictionary) -> void:
	var c := g.ctx
	var station := entry["id"] as String
	var system := Trade.system_of(station)
	var target := offer["system"] as int
	var kind := offer["kind"] as String
	var place := Trade.station_title(c.state, entry)
	var reward := offer["reward_cr"] as int
	var fight := ["clear", "strike", "defend", "escort"].has(kind)
	var legs := PriceBook.reach(c.state, system) if target != system else {system: 0}
	var gates := maxi(c.here.get(system, 0) as int, 0) + maxi(legs.get(target, 0) as int, 0)
	var units := offer.get("units", 0.0) as float
	var missing := ""
	var gain := reward
	var extra := FIGHT_S if fight else 0.0
	var cost := _goods_bill(c, _wanted_goods(offer, kind))
	var goods := ""
	if c.state.missions.size() >= Tuning.g().missions_max_active:
		missing = "you cannot take more missions until one is done"
	elif kind == "haul" and units > c.room + 0.001:
		missing = "needs %d free units in your hold" % ceili(units)
	if cost > 0.0:
		# Goods he has to get first cost something.
		gain = maxi(reward - roundi(cost), 0)
		extra += _fetch_s(cost)
		goods = " The goods you still need cost about %s." % Hud.format_credits(roundi(cost))
		if missing == "":
			missing = _unprofitable(c, cost, reward)
	var timed := true
	if kind == "scan":
		extra += SCAN_WRECK_S * units
	elif kind == "showcase":
		var lack := _beauty_lack(c, offer.get("score", 0) as int)
		if lack != "":
			timed = false
			if missing == "":
				missing = lack
	var pay := reward if reward > 0 else -1
	var pay_text := Hud.format_credits(reward) if reward > 0 else \
			"up to %s, by the design" % Hud.format_credits(MissionBoard.ORDER_PAY_MAX)
	var row := _add_row(g, "contract", "Contracts", "contract:%s" % offer["uid"], offer["title"] as String,
			"Dock at %s and take the job on the Missions tab.%s%s" % [place, JOB_HINTS.get(kind, ""), goods], system, place, pay, pay_text,
			_minutes(gates, extra) if timed else -1.0,
			ring_force(c.state.galaxy.get_system(target).ring) if fight else 0.0, missing,
			_station_nav(c.state, system, station), gain if reward > 0 else -1)
	if not fight:
		var way := _pirate_ring(c.state, c.here, system)
		_mark_way(g, row, maxi(way, _pirate_ring(c.state, legs, target)))


## The goods a job asks him to bring, item -> units.
static func _wanted_goods(job: Dictionary, kind: String) -> Dictionary:
	var cost := (job.get("spec", {}) as Dictionary).get("cost", {}) as Dictionary
	if not cost.is_empty():
		return MissionBoard._open_of(job, cost)
	var item := job.get("item", "") as String
	if kind == "haul" or not Economy.BASE_PRICE.has(item):
		return {}
	return {item: job.get("units", 0.0) as float}


## What the goods of `wanted` he does not hold cost at base prices.
static func _goods_bill(c: Ctx, wanted: Dictionary) -> float:
	var cost := 0.0
	for item: String in wanted:
		cost += maxf((wanted[item] as float) - c.main.player.hold_units(item), 0.0) * (Economy.BASE_PRICE.get(item, 0.0) as float)
	return cost


## Why a job whose goods cost `cost` and that pays `reward` is not for now, "" when it is.
static func _unprofitable(c: Ctx, cost: float, reward: int) -> String:
	var out := _unaffordable(c, cost)
	if out == "" and reward > 0 and cost >= float(reward):
		out = "costs more than it pays: the goods are about %s" % Hud.format_credits(roundi(cost))
	return out


## What a showcase job that wants `want` still lacks, "" when his home station has it.
static func _beauty_lack(c: Ctx, want: int) -> String:
	var home := c.main.station
	var have := 0
	if home != null and is_instance_valid(home):
		if _beauty.is_empty() or _beauty[0] != home.get_instance_id() or _beauty[1] != home.shape_rev:
			_beauty = [home.get_instance_id(), home.shape_rev, Beauty.score(home.grid)]
		have = _beauty[2] as int
	return "" if have >= want else "your home station has beauty %d, needs %d" % [have, want]


## The next place of each running mission.
static func _missions(g: Gather, _deadline: int) -> bool:
	var c := g.ctx
	for m: Dictionary in c.state.missions:
		var kind := m.get("kind", "") as String
		var id := m["id"] as int
		var item := m.get("item", "") as String
		var station := ""
		var system := m.get("system", c.state.current_system) as int
		var todo := ""
		var fight := 0.0
		var missing := ""
		var work := 0.0
		var timed := true
		match kind:
			"haul", "deliver", "resupply", "supply":
				station = m.get("station", "") as String
				var name := Economy.item_name(item)
				var held := c.main.player.hold_units(c.main.missions.freight_key(id) if kind == "haul" else item)
				todo = "Deliver %s to %%s." % ("the freight" if kind == "haul" else name)
				if held < 1.0 and kind != "haul":
					missing = "you need %s in your hold" % name
			"ship_order":
				station = m.get("giver", "") as String
				todo = "Save a blueprint that fits the order, then hand it in at %s."
				system = Trade.system_of(station)
			"showcase":
				# Paid when he docks there with a home station that is beautiful enough.
				station = m.get("giver", "") as String
				system = Trade.system_of(station)
				todo = "Give your home station more light and colour, then dock at %s."
				missing = _beauty_lack(c, m.get("score", 0) as int)
				timed = missing == ""
			"repair_gate":
				todo = "Bring the goods to the damaged gate in %s."
			"scan":
				system = c.state.current_system
				todo = "Stay close to wrecks you have not scanned yet, starting around %s."
				work = SCAN_WRECK_S * maxf((m.get("units", 1.0) as float) - (m.get("progress", 0.0) as float), 1.0)
			_:
				todo = "Fight the pirates in %s."
				fight = ring_force(c.state.galaxy.get_system(system).ring)
				work = FIGHT_S
		var nav := NO_NAV
		var place := ""
		if kind == "scan":
			var wreck := _known_wreck(c)
			if not wreck.is_empty():
				var entry := wreck["entry"] as Dictionary
				system = wreck["system"] as int
				nav = _nav("station", entry["id"] as String, entry.get("pos", Vector3.ZERO) as Vector3)
		elif kind == "repair_gate":
			var link: Dictionary = c.state.galaxy.links[m["link"] as int]
			if c.state.current_system == (link["a"] as int) or c.state.current_system == (link["b"] as int):
				system = c.state.current_system
			nav = _nav("gate", Galaxy.gate_id(m["link"] as int, system))
		place = _name(c.state, system)
		if station == "home":
			place = "your home station"
			nav = _nav("station", "home")
		elif station != "":
			var entry := Trade.entry_of(c.state, station)
			if not entry.is_empty():
				system = Trade.system_of(station)
				place = Trade.station_title(c.state, entry)
				nav = _station_nav(c.state, system, station)
		if fight > 0.0 and system == c.state.current_system:
			var enemy := _enemy_nav(c, m, kind)
			if not enemy.is_empty():
				nav = enemy
		var reward := m.get("reward_cr", 0) as int
		var gain := -1
		var cost := _goods_bill(c, _wanted_goods(m, kind))
		var text := todo % place
		if cost > 0.0:
			gain = maxi(reward - roundi(cost), 0) if reward > 0 else -1
			work += _fetch_s(cost)
			text += " The goods you still need cost about %s." % Hud.format_credits(roundi(cost))
			var why := _unprofitable(c, cost, reward)
			if why != "":
				missing = why
		var row := _add_row(g, "mission", "Contracts", "mission:%d" % id, m.get("title", "Mission") as String, text,
				system, place, reward if reward > 0 else -1, Hud.format_credits(reward) if reward > 0 else "paid on delivery",
				_minutes(maxi(c.here.get(system, 0) as int, 0), work) if timed else -1.0, fight, missing, nav, gain)
		if fight <= 0.0:
			_mark_way(g, row, _pirate_ring(c.state, c.here, system))
	return true


## The nearest wreck not scanned yet in a system he has been to or the array sees: {"system", "entry"}, {} for none.
static func _known_wreck(c: Ctx) -> Dictionary:
	return _nearest(c.state, c.here, func(e: Dictionary) -> bool:
			return (e["kind"] as int) == NpcStation.Kind.WRECK and not Salvage.is_hulk(e) and not c.state.scanned.has(e["id"] as String))


## The nearest enemy of a fighting job on his sensors in this system, {} for none.
static func _enemy_nav(c: Ctx, job: Dictionary, kind: String) -> Dictionary:
	var spec := job.get("spec", {}) as Dictionary
	var faction := "pirates"
	if kind == "strike" or kind == "escort":
		faction = spec.get("enemy", faction) as String
	elif kind == "defend":
		faction = spec.get("attacker", faction) as String
	if c.main.scan == null:
		return {}
	var best := {}
	var near := INF
	for it in c.main.scan.items(c.main):
		var ref := it.get("ref") as WeakRef
		var ship := ref.get_ref() as Ship if ref != null else null
		if ship == null or not ship.alive or not (it["key"] as String).begins_with("ship:") \
				or not (Hud.is_pirate_ship(ship) if faction == "pirates" else ship.faction_id == faction):
			continue
		var d := ship.global_position.distance_squared_to(c.main.player.global_position)
		if d < near:
			near = d
			best = _nav("node", (it["key"] as String).get_slice(":", 1))
	return best


# --- building ------------------------------------------------------------------------------------

## What the running stage of a marked site still wants of what fits his hold, at the site's prices.
## Goods he does not hold are bought first: the time a run takes without its gates.
static func _fetch_s(cost: float) -> float:
	return PriceBook.RUN_BASE_S if cost > 0.0 else 0.0


## What is missing when the goods he does not hold cost more (at base prices) than he has.
static func _unaffordable(c: Ctx, cost: float) -> String:
	return "you need about %s to buy the goods" % Hud.format_credits(roundi(cost)) if cost > float(c.credits) else ""


static func _sites(g: Gather, _deadline: int) -> bool:
	var c := g.ctx
	var marks := SiteInfo.marks(c.state)
	for system: int in marks:
		var site := marks[system] as Dictionary
		var wanted := FactionSites.wanted(c.state, site)
		var items: Array = wanted.keys()
		items.sort_custom(func(a: String, b: String) -> bool: return FactionSites.price(a) > FactionSites.price(b))
		var left := c.hold
		var take := {}
		var pay := 0.0
		var cost := 0.0
		for item: String in items:
			var units := minf(ceilf(wanted[item] as float), floorf(left / Ship.unit_volume(item)))
			if units < 1.0:
				continue
			take[item] = units
			left -= units * Ship.unit_volume(item)
			pay += units * FactionSites.price(item)
			cost += maxf(units - c.main.player.hold_units(item), 0.0) * (Economy.BASE_PRICE.get(item, 0.0) as float)
		# Never more than what is wanted: whole units are asked for above.
		var most := 0.0
		for item: String in take:
			most += minf(take[item] as float, wanted[item] as float) * FactionSites.price(item)
		if most < 1.0:
			continue
		var faction := site["faction"] as String
		var def := Factions.get_def(faction)
		var missing := "%s refuse to deal with you" % (def.display_name if def != null else faction) if SiteInfo.hostile(c.state, site) \
				else _unaffordable(c, cost)
		var title := FactionSites.title(site)
		var id := site["id"] as String
		var row := _add_row(g, "site", "Build", "site:%s" % id, title,
				"Bring %s to the building site in %s. Each load is paid." % [SiteInfo.goods_text(take), _name(c.state, system)], system,
				_name(c.state, system), floori(most), Hud.format_credits(floori(most)),
				_minutes(maxi(c.here.get(system, 0) as int, 0), _fetch_s(cost)), 0.0, missing, _nav("site", id, site["pos"] as Vector3),
				maxi(roundi(pay - cost), 0))
		_mark_way(g, row, _pirate_ring(c.state, c.here, system))
	return true


static func _works(g: Gather, _deadline: int) -> bool:
	var c := g.ctx
	for work in GreatWorks.all(c.state):
		if (work["stage"] as int) >= GreatWorks.STAGES:
			continue
		var wanted := GreatWorks.missing(work)
		if wanted.is_empty():
			continue
		var system := work["system"] as int
		var title := GreatWorks.title(work)
		var id := work["id"] as String
		var row := _add_row(g, "work", "Build", "work:%s" % id, "Your %s" % title.to_lower(),
				"Bring %s to the %s in %s." % [SiteInfo.goods_text(wanted), title.to_lower(), _name(c.state, system)], system,
				_name(c.state, system), -1, "no pay, the %s is yours" % title.to_lower(),
				_minutes(maxi(c.here.get(system, 0) as int, 0)), 0.0, "",
				_nav("site", id, GridCodec.vec_from(work["pos"])))
		_mark_way(g, row, _pirate_ring(c.state, c.here, system))
	return true


static func _captains(g: Gather, _deadline: int) -> bool:
	var c := g.ctx
	for hand: Dictionary in c.state.captains:
		var doing := CaptainsPage.doing(c.state, hand)
		var waits := doing["waiting"] as bool
		if not waits and not Captains.is_idle(hand):
			continue
		var name := hand["name"] as String
		var system := c.state.current_system
		var ship := hand.get("ship", 0) as int
		var at := hand.get("at", "") as String
		var entry := Hangar.find(c.state, ship) if ship != 0 else {}
		if at == "home":
			system = c.state.galaxy.home_id
		elif Trade.system_of(at) >= 0:
			system = Trade.system_of(at)
		elif not entry.is_empty():
			system = entry["system"] as int
		var title := "%s is waiting" % name if waits else "Give %s an order" % name
		var todo := "%s. Change the order on the Captains page of the Ships tab." % doing["text"] if waits else \
				"Give a trade, supply, mining or guard order on the Captains page of the Ships tab."
		var missing := ""
		if not waits and ship == 0:
			todo = "Give %s a ship from your hangar, then an order, on the Captains page of the Ships tab." % name
			if not c.state.hangar.any(func(e: Dictionary) -> bool: return e["state"] == Hangar.HERE):
				missing = "you need a second ship in your hangar"
		var nav := NO_NAV
		if at == "home":
			nav = _nav("station", "home")
		elif Trade.system_of(at) >= 0:
			nav = _station_nav(c.state, system, at)
		_add_row(g, "captain", "Build", "captain:%d" % (hand["id"] as int), title, todo, system, _name(c.state, system), -1,
				"earns nothing while idle" if not waits else "earns nothing while waiting", -1.0, 0.0, missing, nav)
	return true


# --- fights --------------------------------------------------------------------------------------

## Warlords last sighted within `WARLORD_GATES` gates.
static func _warlords(g: Gather, _deadline: int) -> bool:
	var c := g.ctx
	for w in Warlords.list(c.state):
		var seen := Warlords.last_seen(c.state, w["slot"] as int)
		if seen.is_empty():
			continue
		var system := int(seen["system"] as float)
		var gates := c.here.get(system, -1) as int
		if gates < 0 or gates > WARLORD_GATES:
			continue
		var name := w["name"] as String
		var bounty := w["bounty"] as int
		var ago := Warlords.ago(c.state.world_time - (seen["t"] as float))
		var nav := NO_NAV
		if system == c.state.current_system:
			var ship := _warlord_ship(c.main, w["slot"] as int)
			if ship != "":
				nav = _nav("node", ship)
		var row := _add_row(g, "warlord", "Fight", "warlord:%d:%d" % [w["slot"], w["life"]], Warlords.title(w),
				"Hunt %s in %s, last seen %s." % [name, _name(c.state, system), ago], system, _name(c.state, system), bounty,
				"%s bounty" % Hud.format_credits(bounty), _minutes(gates, FIGHT_S),
				WARLORD_ASKS.get(w["ring"] as int, CRUISER_STRENGTH) as float, "", nav)
		_mark_way(g, row, -1)
	return true


## The instance id of the lead ship of warlord `slot` on the system map, "" when it is not there.
static func _warlord_ship(m: Main, slot: int) -> String:
	if m.scan == null:
		return ""
	for it in m.scan.items(m, 0.0):
		var ref := it.get("ref") as WeakRef
		var node := ref.get_ref() as Node if ref != null else null
		if node == null or not (it["key"] as String).begins_with("ship:"):
			continue
		var tag := Warlords.tag(node)
		if not tag.is_empty() and (tag["slot"] as int) == slot and (tag.get("lead", false) as bool):
			return (it["key"] as String).get_slice(":", 1)
	return ""


## Nests in visited systems within `NEST_GATES` gates that stand; a breakers' yard is listed for its hull.
static func _stations_near(g: Gather, _deadline: int) -> bool:
	var c := g.ctx
	for system: int in c.here:
		if (c.here[system] as int) <= NEST_GATES and c.state.visited.has(system):
			g.add(func(into: Gather, _d: int) -> bool:
				_nest_rows(into, system)
				return true, SYSTEM_US)
	return true


static func _nest_rows(g: Gather, system: int) -> void:
	var c := g.ctx
	var info := c.state.galaxy.get_system(system)
	var sees := DeepArray.reach(c.state).has(system)
	for e in DeepArray.stations(c.state, system):
		var id := e["id"] as String
		if (e["kind"] as int) != NpcStation.Kind.NEST or _destroyed(c.state, id):
			continue
		var faction := e.get("faction", "") as String
		var what := NestKinds.title(e, NpcStation.Kind.NEST, faction)
		var nav := _nav("station", id, e.get("pos", Vector3.ZERO) as Vector3)
		var minutes := _minutes(c.here[system] as int, FIGHT_S)
		if NestKinds.of_entry(e) == NestKinds.Kind.YARD:
			var hull := DeepArray._class_name_of(NestKinds.hull_of(c.state, e, info.ring))
			_add_row(g, "hull", "Find", "hull:%s" % id, "%s hull in a breakers' yard" % hull,
					"Destroy the yard in %s and take the hull." % info.name, system, info.name, -1, "a ship hull", minutes,
					ring_force(info.ring), "", nav)
			continue
		var loot := roundi(Plunder.robbed(c.state, info, e)) if sees else 0
		_add_row(g, "nest", "Fight", "nest:%s" % id, "%s in %s" % [what, info.name], "Fight past its guns and take the stolen goods.",
				system, info.name, loot if loot >= 1 else -1,
				"%s of stolen goods" % Hud.format_credits(loot) if loot >= 1 else "goods, amount not known", minutes,
				ring_force(info.ring), "", nav)


# --- finds ---------------------------------------------------------------------------------------

## Hulls adrift where he is or where the array looks.
static func _adrift(g: Gather, _deadline: int) -> bool:
	var c := g.ctx
	var systems: Dictionary = DeepArray.reach(c.state).duplicate()
	systems[c.state.current_system] = 0
	for system: int in systems:
		var count := 0
		for v: Variant in c.state.crates.get(str(system), []) as Array:
			var rec := v as Dictionary
			if system != c.state.current_system and rec.has("hull") and (rec.get("until", 0.0) as float) > c.state.world_time:
				_adrift_row(g, system, "hull_%d_%d" % [system, count], rec["hull"] as Dictionary, NO_NAV)
				count += 1
		if system != c.state.current_system or c.main.system == null:
			continue
		for n: Node in c.main.system.find_children("*", "AdriftHull", true, false):
			var h := n as AdriftHull
			if h.is_queued_for_deletion() or h.moored or h.until <= c.state.world_time:
				continue
			var id := "hull_%d" % h.get_instance_id()
			_adrift_row(g, system, id, h.spec, _nav("point", id, h.global_position))
	return true


static func _adrift_row(g: Gather, system: int, id: String, spec: Dictionary, nav: Dictionary) -> void:
	var c := g.ctx
	var hull := DeepArray._class_name_of(spec)
	var row := _add_row(g, "hull", "Find", "hull:%s" % id, "%s hull adrift" % hull,
			InputSetup.expand("Fly up to it in %s and hold {station_menu} to claim it for a fee." % _name(c.state, system)), system,
			_name(c.state, system), -1, "a ship hull",
			_minutes(maxi(c.here.get(system, 0) as int, 0)), 0.0, "", nav)
	_mark_way(g, row, _pirate_ring(c.state, c.here, system))


## The signal here, the ones the array sees and the bought rumours.
static func _signals(g: Gather, _deadline: int) -> bool:
	var c := g.ctx
	if SignalInfo.sites(c.main) == null:
		return true
	var done := {}
	var cur := SignalInfo.current(c.main)
	if not cur.is_empty():
		var sig := cur["signal"] as Dictionary
		var relic := cur["relic"] as bool
		# A charted relic has its own row.
		if not relic or (not (sig.get("charted", false) as bool) and not (sig.get("found", false) as bool)):
			var id := SignalInfo.id_of(cur)
			done[id] = true
			var detail := SignalInfo.detail(cur)
			_signal_row(g, c.state.current_system, id, SignalInfo.title(cur),
					detail if detail != "" else "Fly close to see what it is.", _nav("signal", id, cur["pos"] as Vector3))
	var seen: Array = DeepArray.reach(c.state).keys()
	var rumours := c.state.finds.get("rumours", {}) as Dictionary
	for key: String in rumours:
		var system := key.to_int()
		if not seen.has(system) and system >= 0 and system < c.state.galaxy.systems.size() \
				and Signals._roll(c.state, system).get("id", "") == rumours[key]:
			seen.append(system)
	for system: int in seen:
		if system == c.state.current_system:
			continue
		var sig := Signals._roll(c.state, system)
		if sig.is_empty() or done.has(sig["id"]):
			continue
		var id := sig["id"] as String
		var rest := (sig["until"] as float) - c.state.world_time
		if rest < 60.0 * _minutes(maxi(c.here.get(system, 0) as int, 0)):
			continue   # gone before he is there
		_signal_row(g, system, id, SignalInfo.UNKNOWN,
				"Something sends a signal in %s: fly there and look. It is gone in %s." % [_name(c.state, system), _lasts(rest)],
				_nav("signal", id))
	return true


## "about 37 min", "about 2 h 10 min".
static func _lasts(seconds: float) -> String:
	var m := maxi(int(seconds / 60.0), 1)
	if m < 60:
		return "about %d min" % m
	return "about %d h" % (m / 60) if m % 60 == 0 else "about %d h %d min" % [m / 60, m % 60]


static func _signal_row(g: Gather, system: int, id: String, title: String, todo: String, nav: Dictionary) -> void:
	var c := g.ctx
	_add_row(g, "signal", "Find", "signal:%s" % id, title, todo, system, _name(c.state, system), -1, "reward not known",
			_minutes(maxi(c.here.get(system, 0) as int, 0)), ring_force(c.state.galaxy.get_system(system).ring), "", nav)


## Charted relics not found yet; their names are told only there.
static func _charts(g: Gather, _deadline: int) -> bool:
	var c := g.ctx
	if SignalInfo.sites(c.main) == null:
		return true
	for r in Signals.relics(c.state):
		if not (r["charted"] as bool) or (r["found"] as bool):
			continue
		var system := r["system"] as int
		var id := r["id"] as String
		_add_row(g, "chart", "Find", "chart:%s" % id, "The place on your chart",
				"Your chart is complete: fly to the marked place in %s." % _name(c.state, system), system, _name(c.state, system), -1,
				"a rare old part", _minutes(maxi(c.here.get(system, 0) as int, 0)),
				ring_force(c.state.galaxy.get_system(system).ring), "", _nav("signal", id, r["pos"] as Vector3))
	return true


# --- not tried yet -------------------------------------------------------------------------------

## Up to three things of the game he has not done, the easiest first:
## {"key", "title", "why", "cost_text", "system" (-1: none known), "gates", "place", "nav"}.
static func firsts(m: Main) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if not Ambitions.active(m):
		return out
	var state := m.state
	var here := PriceBook.reach(state, state.current_system)
	for key: String in ["part", "rumour", "captain", "site", "ship", "outpost", "warlord", "raid", "work"]:
		if _tried(m, key):
			continue
		var f := _first(m, key, here)
		var system := f.get("system", -1) as int
		f["key"] = key
		f["gates"] = maxi(here.get(system, 0) as int, 0)
		out.append(f)
		if out.size() >= 3:
			break
	return out


static func _tried(m: Main, key: String) -> bool:
	var s := m.state
	match key:
		"part":
			var home := m.station   # always the one at home
			return not s.item_plans.is_empty() or (home != null and home.workshop != null and not home.workshop.jobs.is_empty())
		"rumour":
			return not (s.finds.get("sold", {}) as Dictionary).is_empty() or not (s.finds.get("rumours", {}) as Dictionary).is_empty()
		"captain":
			return s.captain_seq > 0 or not s.captains.is_empty()
		"site":
			var rows: Array = (s.sites.get("slots", {}) as Dictionary).values()
			rows.append_array(s.sites.get("done", []) as Array)
			return rows.any(func(r: Dictionary) -> bool: return (r.get("his", 0.0) as float) > 0.0)
		"ship":
			return s.hangar_seq > 0 or not s.hangar.is_empty()
		"outpost":
			return s.outpost_seq > 0 or not s.outposts.is_empty()
		"warlord":
			return not (s.warlords.get("paid", {}) as Dictionary).is_empty() or not (s.warlords.get("dead", {}) as Dictionary).is_empty()
		"raid":
			return not s.raided.is_empty()
		"work":
			return s.work_seq > 0 or not s.works.is_empty()
	return true


## The nearest station he knows that `fits` (func(entry) -> bool), {} for none: visited systems and the array's reach.
static func _nearest(state: GameState, here: Dictionary, fits: Callable) -> Dictionary:
	var array := DeepArray.reach(state)
	for system: int in here:   # `reach` lists them nearest first
		if not state.visited.has(system) and not array.has(system):
			continue
		for e in DeepArray.stations(state, system):
			if not _destroyed(state, e["id"] as String) and fits.call(e) as bool:
				return {"system": system, "entry": e}
	return {}


static func _placed(state: GameState, found: Dictionary, otherwise: String) -> Dictionary:
	if found.is_empty():
		return {"system": -1, "place": otherwise, "nav": NO_NAV.duplicate()}
	var entry := found["entry"] as Dictionary
	var system := found["system"] as int
	return {"system": system, "place": Trade.station_title(state, entry),
		"nav": _nav("station", entry["id"] as String, entry.get("pos", Vector3.ZERO) as Vector3)}


static func _first(m: Main, key: String, here: Dictionary) -> Dictionary:
	var state := m.state
	var home := state.galaxy.home_id
	var at_home := {"system": home, "place": "your home station", "nav": _nav("station", "home")}
	var out := {}
	match key:
		"part":
			out = at_home
			out.merge({"title": "Make a part in the workshop", "why": "Parts make your ship stronger, and you choose which.",
					"cost_text": "Materials from your hold or your storage"})
		"rumour":
			out = _placed(state, _nearest(state, here, func(e: Dictionary) -> bool:
					return (e["kind"] as int) == NpcStation.Kind.OUTPOST and Trade.refusal(state, e) == ""), "any outpost")
			out.merge({"title": "Buy a rumour", "why": "It marks a signal on your map, with something to find there.",
					"cost_text": "From %s" % Hud.format_credits(Signals.RUMOUR_CR)})
		"captain":
			out = _placed(state, _nearest(state, here, func(e: Dictionary) -> bool:
					return Captains.hires_here(e) and Trade.refusal(state, e) == ""), "any outpost")
			out.merge({"title": "Hire a captain", "why": "Flies another ship of yours and earns money while you do something else.",
					"cost_text": "Wage from %s an hour, plus up to %s to trade with" % [Hud.format_credits(state.price(Captains.WAGE[0])),
							Hud.format_credits(Captains.PURSE_START)]})
		"site":
			var marks := SiteInfo.marks(state)
			var best := -1
			for system: int in here:
				if marks.has(system):
					best = system
					break
			if best < 0:
				out = {"system": -1, "place": "a building site on your map", "nav": NO_NAV.duplicate()}
			else:
				var site := marks[best] as Dictionary
				out = {"system": best, "place": "%s in %s" % [FactionSites.title(site), _name(state, best)],
						"nav": _nav("site", site["id"] as String, site["pos"] as Vector3)}
			out.merge({"title": "Bring goods to a building site",
					"why": "The faction pays well for them, and its partners get a lasting bonus.", "cost_text": "The goods it wants"})
		"ship":
			out = _placed(state, _nearest(state, here, func(e: Dictionary) -> bool:
					return HullMarket.open(e) and Trade.refusal(state, e) == ""), "a shipyard")
			out.merge({"title": "Buy a second ship", "why": "Keep one for each kind of job, or give it to a captain.",
					"cost_text": "The price of the hull at the yard"})
		"outpost":
			out = at_home
			out.merge({"title": "Found an outpost", "why": "Your own station in another system, with storage and production.",
					"cost_text": "An outpost kit: %s" % Economy.cost_text(OutpostKit.bill_of(OutpostKit.ID))})
		"warlord":
			out = {"system": -1, "place": "the wanted line of an outpost board", "nav": NO_NAV.duplicate()}
			var nearest := -1
			for w in Warlords.list(state):
				var seen := Warlords.last_seen(state, w["slot"] as int)
				var system := int(seen.get("system", -1.0) as float)
				if system >= 0 and here.has(system) and (nearest < 0 or (here[system] as int) < (here[nearest] as int)):
					nearest = system
					out = {"system": system, "place": "%s, seen in %s" % [w["name"], _name(state, system)], "nav": NO_NAV.duplicate()}
			out.merge({"title": "Pay or beat a warlord", "why": "Beating one pays a bounty, paying the toll lets you pass.",
					"cost_text": "A toll from %s, or a hard fight" % Hud.format_credits(Warlords.toll(3))})
		"raid":
			var nest := _nearest(state, here, func(e: Dictionary) -> bool: return (e["kind"] as int) == NpcStation.Kind.NEST)
			out = _placed(state, nest, "a pirate nest")
			out.merge({"title": "Raid a station", "why": "What it holds is yours, but its owner will not forget it.",
					"cost_text": "A fight"})
		"work":
			out = {"system": -1, "place": "any system where you have a dock", "nav": NO_NAV.duplicate()}
			out.merge({"title": "Start a great work", "why": "A ring yard, exchange, deep array or gate of your own.",
					"cost_text": "Goods worth about %s in five stages" % Hud.format_credits(roundi(GreatWorks.WORTH.values().min() as float))})
	return out


# --- go ------------------------------------------------------------------------------------------

## True when "Go" has something to set for `row`: a route, or a course in this system.
static func can_go(current_system: int, row: Dictionary) -> bool:
	var system := row.get("system", -1) as int
	return system >= 0 and (system != current_system or (row.get("nav", NO_NAV) as Dictionary).get("type", "none") != "none")


## The route to another system, the course in this one, as the maps set them. Returns the line to say.
static func go(m: Main, row: Dictionary) -> String:
	var state := m.state
	var system := row.get("system", -1) as int
	if system < 0:
		return ""
	var name := _name(state, system)
	# A trade lead marks its station until the goods are sold.
	var lead := (row.get("key", "") as String).split(":")
	if lead.size() == 2 and lead[0] == "sell":
		Trade.set_run(state, lead[1], (row.get("nav", NO_NAV) as Dictionary).get("id", "") as String)
	elif lead.size() == 4 and lead[0] == "run":
		Trade.set_run(state, lead[1], lead[3], lead[2])
	if system != state.current_system:
		if m.galaxy_map != null and m.galaxy_map.state == state:
			m.galaxy_map.set_route(system)   # the map redraws its plan
		else:
			state.route_target = system   # the map was not opened yet
		var gates := PriceBook.reach(state, state.current_system).get(system, -1) as int
		if gates < 0:
			return "Route set to %s, but the way there is closed" % name
		return "Route set to %s, %d %s" % [name, gates, "gate" if gates == 1 else "gates"]
	var nav := row.get("nav", NO_NAV) as Dictionary
	var type := nav.get("type", "none") as String
	var place := row.get("place", name) as String
	if type == "none":
		return "%s is in this system" % place
	var id := nav.get("id", "") as String
	if type == "rock":
		return _go_rock(m, nav, system)
	if type == "gate":
		return _go_gate(m, id, system, place)
	var keys: Array[String] = [id, "ship:" + id]
	if type == "signal":
		keys = ["signal:" + id]
	elif type == "site":
		keys = ["site:" + id, "work:" + id]
	for it in (m.scan.items(m, 0.0) if m.scan != null else []):
		var key := it["key"] as String
		if not keys.has(key):
			continue
		var label := it["name"] as String
		var ref := it["ref"] as WeakRef
		var node: Node = ref.get_ref() as Node if ref != null else null
		var kind := _course_kind(state, it["kind"] as int, key)
		if node != null and is_instance_valid(node):
			m.nav.set_node(kind, key, node, label, system)
		else:
			m.nav.set_point(kind, key, it["pos"] as Vector3, label, system)
		return "Course set to %s" % label
	var pos := nav.get("pos", Vector3.ZERO) as Vector3
	if pos == Vector3.ZERO:
		return "%s is in this system" % place
	m.nav.set_point(_course_kind(state, MapMath.K_STATION, keys[0]), keys[0], pos, place, system)
	return "Course set to %s" % place


## "Fly there" docks at a station target. Where the dock would be refused (a pirate nest), the course is a plain one that
## flies up to it.
static func _course_kind(state: GameState, kind: int, station_id: String) -> int:
	if kind != MapMath.K_STATION:
		return kind
	var entry := Trade.entry_of(state, station_id)
	if not entry.is_empty() and Trade.refusal(state, entry) != "":
		return MapMath.K_NAV
	return kind


## The course to the rock of a mining lead, with its errand: "Fly there" then digs that ore. Another rock when the one
## counted is used up.
static func _go_rock(m: Main, nav: Dictionary, system: int) -> String:
	var ore := nav.get("ore", "") as String
	var block := MineExec.block_of(ore)
	var rock := _live_rock((nav.get("id", "") as String).to_int())
	if rock == null or rock.grid.count_of(block) < 1 or MineExec.unloads_at(m, m.player, rock):
		var rocks: Array = []
		for r: Variant in (m.system.rocks if m.system != null else []):
			if not is_instance_valid(r):
				continue
			var other := r as VoxelBody
			if other.grid == null or other.grid.count_of(block) < 1 or MineExec.unloads_at(m, m.player, other):
				continue
			rocks.append([other.grid.count_of(block), other.get_instance_id(), other.com_world(),
					other.global_position.distance_squared_to(m.player.global_position)])
		rock = null if rocks.is_empty() else _live_rock(_richest(rocks)[1] as int)
	if rock == null:
		return "No %s left to mine here" % Economy.item_name(ore)
	m.nav.set_node(MapMath.K_FIELD, "rock:%d" % rock.get_instance_id(), rock, "Asteroid", system)
	m.nav.ore = ore
	m.nav.after = nav.get("after", "") as String
	return InputSetup.expand("Course set to an asteroid: {fly_there} flies there and mines the %s" % Economy.item_name(ore))


## The course to a point just short of a gate, not through it.
static func _go_gate(m: Main, gate_id: String, system: int, place: String) -> String:
	for gate: Gate in (m.system.all_gates() if m.system != null else []):
		if gate.gate_id == gate_id:
			var at := gate.global_position
			var to := at + (m.player.global_position - at).normalized() * GATE_SHORT_M
			var label := "Gate to %s" % _name(m.state, gate.to_system)
			m.nav.set_point(MapMath.K_NAV, "gate:" + gate_id, to, label, system)
			return "Course set to the damaged gate"
	return "%s is in this system" % place
