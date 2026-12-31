class_name CaptainRuns
## The runs of a captain (`Captains`): what he does next, his legs from gate to gate, what he buys, sells, mines, loads,
## unloads and hands to a great work (its id stands where an order names a place), and his pay. Every step happens at the world time it was due (`Captains.tick`), so a jump of hours gives the same
## as many small ticks.

## The price records are the local player's (`EconView`).
const OWNER := "local"
const HOME := "home"
## Seconds of a hop (one gate) for a freighter that pulls 12 m/s2 in the hands of a captain of skill 1, and of a dock.
const HOP_S := 75.0
const DOCK_S := 60.0
## He looks again after this long when there is nothing to do.
const WAIT_S := 300.0
## Guard and escort are paid by the period.
const PERIOD_S := 3600.0
## At most one report of earnings per captain in this time.
const TELL_S := 600.0
const MINE_MAX_S := 3600.0
const PACE_SKILL: Array[float] = [1.0, 0.9, 0.8]
## A price record is taken to have gone back towards the target by the time passed over this: the shelves of a site fill far
## more slowly than `Tuning.market_tau_s` (measured 2026-12-30, tools/measure_captains.gd).
const EASE_S := 3600.0
## A captain mines this share of what the beam yields in the player's hands.
const MINE_SHARE := 0.6
## Units of ore a minute of aimed beam of one mining laser (measured on the rocks of the generator, 2026-12-30).
const ORE_PER_LASER_MIN := {Economy.IRON_ORE: 117.0, Economy.CRYSTAL_ORE: 131.0, Economy.TITANIUM_ORE: 132.0,
	Economy.IRIDIUM_ORE: 108.0}
## Steps that are dropped when a new order waits; a sale and an unloading are finished first.
const DROPPED: Array[String] = ["buy", "load", "mine", "home", "join", "guard", "escort"]


## `_mining_mults` by hull.
static var _mults := {}


## What one call of `tick` or `quote` reads more than once.
class Ctx:
	var state: GameState
	## The home station with its storage, null when it cannot be reached.
	var home: Station
	## The home station was destroyed: nothing can be brought there or fetched.
	var gone := false
	## His outposts and their storage, null without a scene.
	var posts: Outposts
	## The great works and their clock, null without a scene.
	var works: GreatWorks
	## The building sites of the factions, null without a scene.
	var sites: FactionSites
	var entries := {}
	var known: Array[Dictionary] = []
	## Where each good is on a shelf of `known`: item -> [[station record, its row], ...].
	var shelves := {}
	## World time `known` was worked out for, -1 when it is stale.
	var read_at := -1.0

	func _init(gs: GameState, station: Station, outposts: Outposts = null) -> void:
		state = gs
		home = station
		posts = outposts


static func snap_t(t: float) -> float:
	return snappedf(t, 0.001)


# --- places and ships --------------------------------------------------------------------------

static func entry_of(ctx: Ctx, sid: String) -> Dictionary:
	if not ctx.entries.has(sid):
		# Working out what a system holds costs far more than the look: all its stations are kept at once.
		var sys := Trade.system_of(sid)
		if sys >= 0 and sys < ctx.state.galaxy.systems.size():
			for e in SystemContent.describe(ctx.state.galaxy.get_system(sys), ctx.state.galaxy).stations:
				ctx.entries[e["id"]] = e
		if not ctx.entries.has(sid):
			ctx.entries[sid] = {}
	return ctx.entries[sid] as Dictionary


## A great work's id ("w3") or a faction's building site as a place ("@s0_1"): what takes goods and has no dock.
static func is_work(sid: String) -> bool:
	return FactionSites.is_place(sid) or (sid.length() > 1 and sid[0] == "w" and sid.substr(1).is_valid_int())


## The record of work `sid`, {} when there is none. A building site's carries "site".
static func work_of(state: GameState, sid: String) -> Dictionary:
	if FactionSites.is_place(sid):
		return FactionSites.work_view(state, sid.substr(FactionSites.PLACE.length()))
	return GreatWorks.record(state, sid)


static func title_of(work: Dictionary) -> String:
	return work["title"] as String if work.has("site") else GreatWorks.title(work)


## What the running stage of `work` still takes, {item: units}.
static func missing_of(state: GameState, work: Dictionary) -> Dictionary:
	return FactionSites.wanted(state, work) if work.has("site") else GreatWorks.missing(work)


## What stage `stage` of `work` takes.
static func share_of(state: GameState, work: Dictionary, stage: int) -> Dictionary:
	return FactionSites.stage_bill(state, work["site"] as String, stage) if work.has("site") else GreatWorks.share(work, stage)


## -1 for a work that is gone.
static func sys_of(state: GameState, sid: String) -> int:
	if is_work(sid):
		return work_of(state, sid).get("system", -1) as int
	return state.galaxy.home_id if sid == HOME or sid == "" else Trade.system_of(sid)


static func ship(state: GameState, c: Dictionary) -> Dictionary:
	return Hangar.find(state, c["ship"] as int) if (c["ship"] as int) > 0 else {}


## The system he is in.
static func pos_sys(state: GameState, c: Dictionary) -> int:
	var e := ship(state, c)
	return sys_of(state, c["at"] as String) if e.is_empty() else e["system"] as int


## The station he lies at, "" when he is in open space of another system.
static func pos_station(state: GameState, c: Dictionary) -> String:
	var at := c["at"] as String
	return at if sys_of(state, at) == pos_sys(state, c) else ""


## Factor on the time of a hop: a slow hull needs longer, a fast one less.
static func pace(accel: float) -> float:
	if accel <= 12.0:
		return remap(clampf(accel, 4.0, 12.0), 4.0, 12.0, 1.4, 1.0)
	return remap(minf(accel, 20.0), 12.0, 20.0, 1.0, 0.8)


static func hop_s(c: Dictionary, sheet: Dictionary) -> float:
	return snap_t(HOP_S * pace(sheet.get("accel", 12.0) as float) * PACE_SKILL[(c["skill"] as int) - 1])


## Seconds of a leg over `gates` gates with the dock at its end; a way inside one system takes one hop.
static func leg_s(c: Dictionary, sheet: Dictionary, gates: int) -> float:
	return float(maxi(gates, 1)) * hop_s(c, sheet) + DOCK_S


## Seconds in each of the `systems` a route passes: the hops of the leg, shared among them.
static func stay_s(c: Dictionary, sheet: Dictionary, systems: int) -> float:
	return snap_t(hop_s(c, sheet) * float(maxi(systems - 1, 1)) / float(systems))


static func wage_for(state: GameState, c: Dictionary, seconds: float) -> int:
	return state.price(roundi(float(Captains.wage(c, state)) * seconds / 3600.0))


## What is left of a run's profit after the captain's share.
static func kept(state: GameState) -> float:
	return 1.0 if state.creative else 1.0 - Captains.SHARE


## Cr he may spend now.
static func budget(state: GameState, c: Dictionary) -> int:
	return maxi(mini(c["purse"] as int, state.credits), 0)


static func place(state: GameState, sid: String) -> String:
	if sid == HOME:
		return HOME
	if is_work(sid):
		var work := work_of(state, sid)
		if work.is_empty():
			return "the building site" if FactionSites.is_place(sid) else "the great work"
		return title_of(work)
	if Outposts.is_id(sid):
		var own := Outposts.entry(state, sid)
		if not own.is_empty():
			return own["name"] as String
	var sys := Trade.system_of(sid)
	return state.galaxy.get_system(sys).name if sys >= 0 and sys < state.galaxy.systems.size() else "?"


# --- his own stations ----------------------------------------------------------------------------

## The station with the storage of `sid` ("home" or an outpost id), an outpost worked up to the world time of now; null when
## it cannot be reached.
static func depot(ctx: Ctx, sid: String) -> Station:
	if sid == HOME:
		return ctx.home
	if ctx.posts == null or not Outposts.is_id(sid):
		return null
	var st := ctx.posts.worked(sid)
	return st if st != null and st.is_alive() else null


## The same station as it stands: a quote works nothing.
static func peek(ctx: Ctx, sid: String) -> Station:
	if sid == HOME:
		return ctx.home
	return ctx.posts.body(sid) if ctx.posts != null and Outposts.is_id(sid) else null


static func _cannot_reach(sid: String) -> String:
	if is_work(sid):
		return "Cannot reach the site" if FactionSites.is_place(sid) else "Cannot reach the work"
	return "Cannot reach the home storage" if sid == HOME else "Cannot reach the storage"


static func _full(state: GameState, sid: String) -> String:
	return "Home storage is full" if sid == HOME else "Storage at %s is full" % place(state, sid)


static func _gone(state: GameState, sid: String) -> bool:
	if is_work(sid):
		return work_of(state, sid).is_empty()
	return Outposts.is_id(sid) and Outposts.entry(state, sid).is_empty()


# --- reports -----------------------------------------------------------------------------------

## "+1 940" for credits.
static func money(cr: int) -> String:
	var digits := str(absi(cr))
	var out := ""
	while digits.length() > 3:
		out = " " + digits.right(3) + out
		digits = digits.left(-3)
	return ("-" if cr < 0 else "+") + digits + out


static func log_line(c: Dictionary, t: float, text: String, cr: int) -> void:
	var list := c["log"] as Array
	list.append({"t": t, "text": text, "cr": cr})
	while list.size() > Captains.LOG_MAX:
		list.pop_front()


## For the player to read at once: handed out by the next `Captains.tick`.
static func tell(state: GameState, c: Dictionary, text: String, cr: int, level: int) -> void:
	state.captain_news.append({"captain": c["id"] as int, "text": text, "cr": cr, "level": level})


# --- the hold ----------------------------------------------------------------------------------

static func goods(e: Dictionary) -> Dictionary:
	var snap := e["snap"] as Dictionary
	if not snap.has("goods"):
		snap["goods"] = {}
	return snap["goods"] as Dictionary


## The ore aboard with block ids as keys (a loaded save has them as text).
static func ore(e: Dictionary) -> Dictionary:
	var snap := e["snap"] as Dictionary
	var out := {}
	var cargo := snap.get("cargo", {}) as Dictionary
	for k: Variant in cargo:
		out[int(str(k))] = cargo[k] as float
	snap["cargo"] = out
	return out


static func is_ore(item: String) -> bool:
	return Economy.ORE_BLOCK.has(item)


static func aboard(e: Dictionary, item: String) -> float:
	if is_ore(item):
		return ore(e).get(Economy.ORE_BLOCK[item], 0.0) as float
	return goods(e).get(item, 0.0) as float


## `units` into (or with a negative number out of) the hold.
static func stow(e: Dictionary, item: String, units: float) -> void:
	var hold := ore(e) if is_ore(item) else goods(e)
	var key: Variant = Economy.ORE_BLOCK[item] if is_ore(item) else item
	var left := (hold.get(key, 0.0) as float) + units
	if left > 0.0001:
		hold[key] = left
	else:
		hold.erase(key)


## The volume of the hold `item` goes into: ore into the ore hold, goods into the cargo hold.
static func hold_of(e: Dictionary, item: String) -> float:
	if item == Captains.NEEDS:  # works take market goods only
		return (e["sheet"] as Dictionary).get("goods_cap", 0.0) as float
	var items := Captains.haul_items(item)
	if items.is_empty():
		return 0.0
	return (e["sheet"] as Dictionary).get("ore_cap" if is_ore(items[0]) else "goods_cap", 0.0) as float


## Units of `item` that still fit.
static func room(e: Dictionary, item: String) -> float:
	var sheet := e["sheet"] as Dictionary
	var used := 0.0
	if is_ore(item):
		var held := ore(e)
		for k: int in held:
			used += held[k] as float
		return floorf(maxf((sheet.get("ore_cap", 0.0) as float) - used, 0.0) + 0.0001)
	var held := goods(e)
	for k: String in held:
		used += (held[k] as float) * Ship.unit_volume(k)
	return floorf(maxf((sheet.get("goods_cap", 0.0) as float) - used, 0.0) / Ship.unit_volume(item) + 0.0001)


## What he brought aboard himself and may hand out again.
static func carried(e: Dictionary, c: Dictionary, item: String) -> float:
	return floorf(minf((c["held"] as Dictionary).get(item, 0.0) as float, aboard(e, item)) + 0.0001)


static func _note_held(c: Dictionary, item: String, units: float) -> void:
	var held := c["held"] as Dictionary
	var left := (held.get(item, 0.0) as float) + units
	if left > 0.0001:
		held[item] = left
	else:
		held.erase(item)


static func _take_aboard(e: Dictionary, c: Dictionary, item: String, units: float) -> void:
	stow(e, item, units)
	_note_held(c, item, units)


## Forgets what is no longer in the hold.
static func _check_held(e: Dictionary, c: Dictionary) -> void:
	var held := c["held"] as Dictionary
	for item: String in held.keys():
		if aboard(e, item) < 1.0 or (held[item] as float) < 1.0:
			held.erase(item)


## Moves what he carries into the storage of `into`, as far as it fits.
static func _unload(into: Station, e: Dictionary, c: Dictionary) -> void:
	var items: Array = (c["held"] as Dictionary).keys()
	items.sort()
	for item: String in items:
		var n := floorf(minf(carried(e, c, item), into.room(item)) + 0.0001)
		if n < 1.0:
			continue
		into.storage[item] = into.amount(item) + n
		_take_aboard(e, c, item, -n)
	_check_held(e, c)


static func _take_out(from: Station, item: String, units: float) -> void:
	var left := from.amount(item) - units
	if left > 0.0001:
		from.storage[item] = left
	else:
		from.storage.erase(item)


# --- the end of a run --------------------------------------------------------------------------

static func pay_owed(state: GameState, c: Dictionary) -> void:
	var paid := clampi(state.credits, 0, c["owed"] as int)
	state.credits -= paid
	c["owed"] = (c["owed"] as int) - paid


static func _line(state: GameState, c: Dictionary, run: Dictionary) -> String:
	var item := Captains.haul_title(run.get("item", "") as String)
	var units := int(run.get("sold", 0.0) as float)
	if run.get("robbed", false) as bool:
		return "%s lost to pirates" % (run.get("what", item) as String)
	if run.has("work"):
		return _work_line(state, run)
	match run.get("kind", "") as String:
		Captains.TRADE, Captains.SUPPLY, Captains.SURPLUS:
			if units <= 0:
				if run.get("switch", false) as bool and (run.get("cost", 0) as int) == 0:
					return "called back"
				return "found nothing to buy" if (run.get("cost", 0) as int) == 0 else "%s brought back" % item
			var from := run.get("from", "") as String
			var to := run.get("to", "") as String
			if from == "":
				return "%d %s to %s" % [units, item, place(state, to)]
			return "%d %s %s to %s" % [units, item, place(state, from), place(state, to)]
		Captains.HAUL:
			if units <= 0:
				return "found nothing to fetch"
			return "%d %s %s to %s" % [units, item, place(state, run["from"] as String), place(state, run["to"] as String)]
		Captains.MINE:
			return "%d %s mined in %s" % [units, item, state.galaxy.get_system(run.get("sys", 0) as int).name]
		Captains.GUARD:
			return "guard duty"
		Captains.ESCORT:
			return "escort duty"
	return "flew home"


## Books the running run: the wage for its time and his share, his earnings and one line.
static func close_run(state: GameState, c: Dictionary, t: float) -> void:
	var run := c["run"] as Dictionary
	if run.is_empty():
		return
	var seconds := maxf(t - (run["t0"] as float), 0.0)
	var wage := wage_for(state, c, seconds)
	var income := run.get("income", 0) as int
	if income > 0:
		wage += state.price(Captains.share(income - (run.get("cost", 0) as int)))
	c["owed"] = (c["owed"] as int) + wage
	pay_owed(state, c)
	var net := income - (run.get("cost", 0) as int) - wage
	c["earned"] = (c["earned"] as int) + net
	c["runs"] = (c["runs"] as int) + 1
	var text := "%s: %s, %s Cr, %d min" % [c["name"], _line(state, c, run), money(net), maxi(roundi(seconds / 60.0), 1)]
	log_line(c, t, text, net)
	if income > 0 and t - (c["told"] as float) >= TELL_S:
		c["told"] = t
		tell(state, c, text, net, WorldEvents.Level.INFO)
	c["run"] = {}


## Ends the run and lets him decide again, after `wait_s` seconds when there is nothing to do (`why`).
static func finish(ctx: Ctx, c: Dictionary, t: float, why := "", wait_s := 0.0) -> void:
	close_run(ctx.state, c, t)
	c["wait"] = why
	c["due"] = snap_t(t + wait_s)


static func _wait(c: Dictionary, t: float, why: String) -> void:
	c["wait"] = why
	c["due"] = snap_t(t + WAIT_S)


## His order cannot go on: it ends, he says why and comes home.
static func stop(ctx: Ctx, c: Dictionary, t: float, why: String) -> void:
	var text := "%s: %s. The order is stopped" % [c["name"], why]
	log_line(c, t, text, 0)
	tell(ctx.state, c, text, 0, WorldEvents.Level.WARN)
	c["order"] = {}
	c["recall"] = true
	finish(ctx, c, t, why)


## There is no home station to go to: the captain rests where the ship is, with what is aboard, and the ship is free for the player.
static func _homeless(ctx: Ctx, c: Dictionary, t: float) -> void:
	var text := "%s: the home station is gone. The ship waits with what it carries" % c["name"]
	close_run(ctx.state, c, t)
	log_line(c, t, text, 0)
	tell(ctx.state, c, text, 0, WorldEvents.Level.WARN)
	idle(ctx.state, c)


## In the dock with nothing to do; the ship rests and can be boarded.
static func idle(state: GameState, c: Dictionary) -> void:
	c["order"] = {}
	c["run"] = {}
	c["leg"] = {}
	c["due"] = 0.0
	c["recall"] = false
	c["wait"] = ""
	c["rest"] = ""
	var e := ship(state, c)
	if not e.is_empty() and e["state"] == Hangar.OUT:
		e["state"] = Hangar.HERE
		e["station"] = pos_station(state, c)
		# A work has no dock: the ship lies in open space there.
		if is_work(e["station"] as String):
			e["station"] = ""
		# He cannot lie at an outpost that is no more.
		if _gone(state, e["station"] as String):
			Hangar.send_home(state, e["station"] as String)
			c["at"] = HOME


# --- the price book ----------------------------------------------------------------------------

## The stations with a price record, as `PriceBook.stations` answers, with the stock and price a shelf has recovered to since
## the record was written: a captain knows that it does.
static func known(ctx: Ctx) -> Array[Dictionary]:
	var state := ctx.state
	if ctx.read_at == state.world_time:
		return ctx.known
	ctx.read_at = state.world_time
	ctx.known = []
	ctx.shelves = {}
	if Market.econ_of(state) == null:
		return ctx.known
	var ids: Array = state.price_seen.keys()
	ids.sort()
	for sid: String in ids:
		var entry := entry_of(ctx, sid)
		if entry.is_empty() or Trade.refusal(state, entry) != "" or state.destroyed_npc.has(sid):
			continue
		var rec := state.price_seen[sid] as Dictionary
		var eased := exp(-maxf(state.world_time - (rec["t"] as float), 0.0) / EASE_S)
		var rows: Array[Dictionary] = []
		var makes := rec.get("makes", []) as Array
		var needs := rec.get("needs", []) as Array
		for v: Variant in rec.get("rows", []) as Array:
			var r := v as Dictionary
			var stock := r["stock"] as float
			var target := r["target"] as float
			var now := target + (stock - target) * eased
			var kind := PriceBook.shelf_kind(str(r["item"]), makes, needs)
			# How far an old price has gone back is a cautious rule of the crews, not the market's curve: many shelves never
			# fill again, and by the curve one recorded empty would look as cheap as a full one and draw them back for good.
			var move := clampf(sqrt((stock + 100.0) / (now + 100.0)), 0.4, 1.6)
			var bid := PriceBook.unit_price(r, "sell") * move
			# Units taken off this shelf never pay more back than they cost: the crew knows what it paid.
			if Market.bought(state, entry, str(r["item"])) >= 1.0:
				var paid := Market._bought_price(state, entry, str(r["item"]))
				if is_finite(paid):
					bid = minf(bid, paid)
			var ask := PriceBook.unit_price(r, "buy") * move
			rows.append({"item": str(r["item"]), "buy": roundi(ask), "sell": roundi(bid), "ask": ask, "bid": bid, "stock": now,
				"target": target, "room": r.get("room", 0.0), "kind": kind, "state": str(r["state"])})
		var sys := Trade.system_of(sid)
		var place_of := {"id": sid, "system": sys, "system_name": state.galaxy.get_system(sys).name,
			"title": Trade.station_title(state, entry), "age_s": 0.0, "live": false, "rows": rows}
		ctx.known.append(place_of)
		for r in rows:
			if not ctx.shelves.has(r["item"]):
				ctx.shelves[r["item"]] = []
			(ctx.shelves[r["item"]] as Array).append([place_of, r])
	return ctx.known


static func row_of(ctx: Ctx, sid: String, item: String) -> Dictionary:
	for s in known(ctx):
		if s["id"] == sid:
			for r: Dictionary in s["rows"] as Array:
				if r["item"] == item:
					return r
	return {}


## He is there: the prices go into the price book as for a docked player.
static func report(ctx: Ctx, sid: String) -> void:
	EconView.new(ctx.state).report(OWNER, sid)
	ctx.read_at = -1.0


static func _trades(ctx: Ctx, sid: String, item: String) -> bool:
	var entry := entry_of(ctx, sid)
	return not entry.is_empty() and Trade.refusal(ctx.state, entry) == "" and not ctx.state.destroyed_npc.has(sid) \
			and Market.trades(entry, ctx.state).has(item)


# --- choosing what to do -----------------------------------------------------------------------

## What the other captains are about to take off and put on the shelves: "<station>|<item>" -> units. The player's crew
## knows each other's loads, so two of them do not count on the same stock.
static func booked(state: GameState, c: Dictionary) -> Dictionary:
	var out := {}
	for o in state.captains:
		var run := o["run"] as Dictionary
		var step := run.get("step", "") as String
		if o["id"] == c["id"] or (step != "buy" and step != "load" and step != "sell"):
			continue
		var item := run["item"] as String
		var units := run.get("units", 0.0) as float
		if step == "sell":
			var e := ship(state, o)
			units = 0.0 if e.is_empty() else carried(e, o, item)
		for side: String in ["from", "to"]:
			var sid := run.get(side, "") as String
			if sid == "" or sid == HOME or (side == "from" and step != "buy"):
				continue
			var key := "%s|%s" % [sid, item]
			out[key] = (out.get(key, 0.0) as float) + (-units if side == "from" else units)
	return out


## The price row `r` as it will stand after `change` units: {"stock", "unit"} from its stored pair.
static func _after(r: Dictionary, stock: float, unit: float, change: float) -> Dictionary:
	var now := maxf(stock + change, 0.0)
	return {"stock": now, "unit": PriceBook.price_after(unit, stock, now, r["target"] as float, r["kind"] as int)}


## The known shelves that sell (`side` "buy") or take ("sell") `item`, with the crew's loads taken into account:
## [price, stock, system, station record, row, unrounded price, export room left] each. `near` limits the systems
## ({} = all). Kept this bare because choosing a
## run looks at some hundred of them.
static func _shelves(ctx: Ctx, item: String, side: String, loads: Dictionary, near := {}, skip := "") -> Array[Array]:
	var out: Array[Array] = []
	known(ctx)
	for pair: Array in ctx.shelves.get(item, []) as Array:
		var s := pair[0] as Dictionary
		var r := pair[1] as Dictionary
		var stock := r["stock"] as float
		if (side == "buy" and stock < 1.0) or (not near.is_empty() and not near.has(s["system"])) or s["id"] == skip:
			continue
		var price := r[side] as int
		var unit := PriceBook.unit_price(r, side)
		var left := r["room"] as float
		if not loads.is_empty():
			var change := loads.get("%s|%s" % [s["id"], item], 0.0) as float
			if change != 0.0:
				# What the others bring a hub fills its export room first.
				if change > 0.0:
					var taken := minf(change, left)
					left -= taken
					change -= taken
				var after := _after(r, stock, unit, change)
				stock = after["stock"]
				unit = after["unit"]
				price = roundi(unit)
				if side == "buy" and stock < 1.0:
					continue
		out.append([price, stock, s["system"], s, r, unit, left])
	return out


## A shelf in the shape of `PriceBook`'s offers.
static func _offer(shelf: Array, gates: int) -> Dictionary:
	var s := shelf[3] as Dictionary
	var r := shelf[4] as Dictionary
	return {"station": s["id"], "title": s["title"], "system": s["system"], "system_name": s["system_name"], "gates": gates,
		"price": shelf[0], "unit": shelf[5], "stock": shelf[1], "target": r["target"], "kind": r["kind"], "room": shelf[6],
		"state": r["state"], "age_s": 0.0}


static func _offers(ctx: Ctx, item: String, side: String, gates: Dictionary, skip: String, loads: Dictionary) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for shelf in _shelves(ctx, item, side, loads, {}, skip):
		out.append(_offer(shelf, gates.get(shelf[2], -1) as int))
	return out


## `PriceBook.profit_bound` for two shelves of `_shelves`.
static func _profit_bound(b: Array, s: Array, most: float) -> float:
	var from := b[4] as Dictionary
	var to := s[4] as Dictionary
	return PriceBook.profit_bound(b[5] as float, b[1] as float, from["target"] as float, from["kind"] as int, s[5] as float,
			s[1] as float, to["target"] as float, to["kind"] as int, s[6] as float, most)


## The known run that pays most per hour after the wage, both ends within `gates` of home; {} when none pays.
static func best_run(ctx: Ctx, c: Dictionary, e: Dictionary, gates: int) -> Dictionary:
	var state := ctx.state
	var near := PriceBook.reach(state, state.galaxy.home_id, gates)
	var sheet := e["sheet"] as Dictionary
	var here := PriceBook.reach(state, pos_sys(state, c))
	var at := pos_station(state, c)
	var from := {}
	var money_in := budget(state, c)
	var loads := booked(state, c)
	var best := {}
	var best_rate := 0.0
	var keep := kept(state)
	for item: String in Economy.ITEMS:
		var space := room(e, item)
		if space < 1.0:
			continue
		var buys := _shelves(ctx, item, "buy", loads, near)
		if buys.is_empty():
			continue
		var sales := _shelves(ctx, item, "sell", loads, near)
		sales.sort_custom(func(x: Array, y: Array) -> bool:  # dearest first: the search can stop early
			return (x[5] as float) > (y[5] as float) or (x[5] == y[5] and (x[3]["id"] as String) < (y[3]["id"] as String)))
		for b in buys:
			var bs := b[2] as int
			var way := here.get(bs, -1) as int
			if way < 0:
				continue
			# No load is larger than this, and no unit earns more than the two first prices lie apart.
			var most := minf(minf(space, floorf(b[1] as float)), float(money_in) / maxf(b[5] as float, 0.01))
			if most < 1.0:
				continue
			var to_buy := 0.0 if at == b[3]["id"] else leg_s(c, sheet, way)
			var shortest := leg_s(c, sheet, 1) + to_buy
			var least_wage := wage_for(state, c, shortest) - 1
			for s in sales:
				var bound := ((s[5] as float) - (b[5] as float)) * most * keep
				if bound < float(PriceBook.MIN_PROFIT) * keep or (bound - float(least_wage)) / shortest <= best_rate:
					break  # no cheaper sale can beat the best so far
				if s[2] == bs or (_profit_bound(b, s, most) * keep - float(least_wage)) / shortest <= best_rate:
					continue
				if not from.has(bs):
					from[bs] = PriceBook.reach(state, bs)
				var hops := (from[bs] as Dictionary).get(s[2], -1) as int
				if hops < 0:
					continue
				var seconds := leg_s(c, sheet, hops) + to_buy
				var wage := wage_for(state, c, seconds)
				if (_profit_bound(b, s, most) * keep - float(wage)) / seconds <= best_rate:
					continue  # cannot beat the best so far: the load need not be worked out
				var r := PriceBook._run(item, _offer(b, way), _offer(s, -1), hops, space, money_in)
				if r.is_empty():
					continue
				var net := (r["profit"] as int) - state.price(Captains.share(r["profit"] as int)) - wage
				var rate := float(net) / seconds
				if net > 0 and rate > best_rate:
					best_rate = rate
					best = {"item": item, "units": r["units"], "from": b[3]["id"], "to": s[3]["id"], "profit": r["profit"],
						"gates": hops}
	return best


## The load of the fixed route `from` to `to` that pays most at the known prices; {} when none does.
static func fixed_run(ctx: Ctx, c: Dictionary, e: Dictionary, item: String, from: String, to: String) -> Dictionary:
	var b := row_of(ctx, from, item)
	var s := row_of(ctx, to, item)
	if b.is_empty() or s.is_empty():
		return {}
	var path := ctx.state.galaxy.route(sys_of(ctx.state, from), sys_of(ctx.state, to), ctx.state)
	var most := floorf(minf(room(e, item), b["stock"] as float))
	if path.is_empty() or most < 1.0:
		return {}
	var best := {}
	var best_profit := 0
	for k in range(1, 9):
		var units := maxf(floorf(most * float(k) / 8.0), 1.0)
		var cost := PriceBook.purchase_total(b["ask"] as float, b["stock"] as float, units, b["target"] as float, b["kind"] as int)
		if cost > budget(ctx.state, c):
			break
		var profit := PriceBook.sale_total(s["bid"] as float, s["stock"] as float, units, s["target"] as float,
				s["kind"] as int, s["room"] as float) - cost
		if profit > best_profit:
			best_profit = profit
			best = {"item": item, "units": units, "from": from, "to": to, "profit": profit, "gates": path.size() - 1}
	return best


## The cheapest known place that sells `item`, has at least `least` of it and a way on to system `goal`, {} for none.
static func cheapest(ctx: Ctx, c: Dictionary, item: String, goal: int, least := 1.0) -> Dictionary:
	var here := PriceBook.reach(ctx.state, pos_sys(ctx.state, c))
	var best := {}
	for o in _offers(ctx, item, "buy", here, "", booked(ctx.state, c)):
		if (o["gates"] as int) < 0 or (o["stock"] as float) < least \
				or ctx.state.galaxy.route(o["system"] as int, goal, ctx.state).is_empty():
			continue
		if best.is_empty() or (o["price"] as int) < (best["price"] as int) \
				or (o["price"] == best["price"] and (o["gates"] as int) < (best["gates"] as int)):
			best = o
	return best


## The known place where `units` of `item` bring most after the wage for the way: {"station", "value", "gates"}; {} for none.
## `back` counts the way home too; `near` limits the places ({} = all).
static func best_sale(ctx: Ctx, c: Dictionary, e: Dictionary, item: String, units: float, back: bool, skip := "",
		near := {}) -> Dictionary:
	var sheet := e["sheet"] as Dictionary
	var here := PriceBook.reach(ctx.state, pos_sys(ctx.state, c))
	var best := {}
	var best_net := 0
	for o in _offers(ctx, item, "sell", here, skip, booked(ctx.state, c)):
		var gates := o["gates"] as int
		if gates < 0 or (not near.is_empty() and not near.has(o["system"])):
			continue
		var value := PriceBook.sale_total(o["unit"] as float, o["stock"] as float, units, o["target"] as float, o["kind"] as int,
				o["room"] as float)
		var seconds := leg_s(c, sheet, gates) * (2.0 if back else 1.0)
		var net := value - ctx.state.price(Captains.share(value)) - wage_for(ctx.state, c, seconds)
		if net > best_net:
			best_net = net
			best = {"station": o["station"], "value": value, "gates": gates}
	return best


## Units of ore a second the mining lasers of his ship bring. Kept per hull: reading a listed ship takes milliseconds.
static func mining_rate(e: Dictionary, item: String) -> float:
	return _mining_mults(e) * (ORE_PER_LASER_MIN.get(item, 0.0) as float) * MINE_SHARE / 60.0


## The mining factors of the lasers that feed from the reactor, summed.
static func _mining_mults(e: Dictionary) -> float:
	var grid := (e["snap"] as Dictionary).get("grid", {}) as Dictionary
	var key := "%d|%d" % [str(grid.get("cells", "")).hash(), str(grid.get("items", "")).hash()]
	if _mults.has(key):
		return _mults[key] as float
	var r := SaveGame.restore_snapshot(e["snap"] as Dictionary)
	if r.is_empty():
		return 0.0
	var g := r["grid"] as VoxelGrid
	var design := r["design"] as VoxelGrid
	var sheet := e["sheet"] as Dictionary
	var lasers := Ship.laser_order(g)
	var feeds := mini(lasers.size(), Ship.lasers_for(sheet.get("length_m", 0.0) as float, (design if design != null else g).count))
	var sum := 0.0
	for k in feeds:
		sum += Ship.laser_mod_at(g, lasers[k], true).mult("mining")
	if _mults.size() > 100:
		_mults.clear()
	_mults[key] = sum
	return sum


# --- legs --------------------------------------------------------------------------------------

## Sends him to `to_station` (or, with "", to system `to_sys`); `step` is what he does there.
static func fly(ctx: Ctx, c: Dictionary, t: float, to_station: String, to_sys: int, step: String) -> void:
	var state := ctx.state
	var run := c["run"] as Dictionary
	run["step"] = step
	var e := ship(state, c)
	var from_sys := e["system"] as int
	var from := pos_station(state, c)
	if (to_station != "" and from == to_station) or (to_station == "" and from_sys == to_sys):
		c["due"] = t
		return
	var path := state.galaxy.route(from_sys, to_sys, state)
	if path.is_empty():
		stop(ctx, c, t, "No way leads to %s" % state.galaxy.get_system(to_sys).name)
		return
	var route: Array[int] = []
	for sys in path:
		route.append(sys)
	run["hops"] = (run["hops"] as int) + 1
	c["leg"] = {"route": route, "hop": 0, "enter": t, "leave": snap_t(t + stay_s(c, e["sheet"] as Dictionary, route.size())), "from": from,
		"to": to_station, "roll": ""}
	c["due"] = (c["leg"] as Dictionary)["leave"]


static func _fly_home(ctx: Ctx, c: Dictionary, t: float, step: String) -> void:
	fly(ctx, c, t, HOME, ctx.state.galaxy.home_id, step)


## To where the run leaves its load: its "drop", home without one.
static func _fly_drop(ctx: Ctx, c: Dictionary, t: float, step: String) -> void:
	var sid := (c["run"] as Dictionary).get("drop", HOME) as String
	fly(ctx, c, t, sid, sys_of(ctx.state, sid), step)


## Whether a lane joins two systems, open or not.
static func _has_lane(state: GameState, a: int, b: int) -> bool:
	for l in state.galaxy.lanes_for(a, state):
		if state.galaxy.other_end(l, a) == b:
			return true
	return false


static func _hop_end(ctx: Ctx, c: Dictionary, t: float) -> void:
	var state := ctx.state
	var leg := c["leg"] as Dictionary
	if leg["roll"] == "attack":
		CaptainRisk.settle(state, c, t)
		if (c["ship"] as int) == 0:
			return
	var e := ship(state, c)
	var run := c["run"] as Dictionary
	var route := leg["route"] as Array
	var hop := (leg["hop"] as int) + 1
	if hop < route.size() and not _has_lane(state, route[hop - 1] as int, route[hop] as int):
		# His own gate was taken down while the captain was on the way: on over the lanes there are.
		var path := state.galaxy.route(route[hop - 1] as int, route[-1] as int, state)
		if path.size() > 1:
			route = Array(path)
			leg["route"] = route
			hop = 1
	if hop < route.size():
		var sys := route[hop] as int
		leg["hop"] = hop
		leg["enter"] = leg["leave"]
		leg["leave"] = snap_t((leg["enter"] as float) + stay_s(c, e["sheet"] as Dictionary, route.size()))
		run["hops"] = (run["hops"] as int) + 1
		leg["roll"] = CaptainRisk.roll(state, c, e["sheet"] as Dictionary, sys)
		e["system"] = sys
		c["due"] = leg["leave"]
		return
	var to := leg["to"] as String
	e["system"] = route[route.size() - 1] as int
	if to != "":
		c["at"] = to
		e["station"] = to
	c["leg"] = {}
	if run["step"] == "mining":
		var item := run["item"] as String
		var seconds := (leg["leave"] as float) - (leg["enter"] as float)
		var units := floorf(minf(room(e, item), mining_rate(e, item) * seconds) + 0.0001)
		_take_aboard(e, c, item, units)
		run["sold"] = units
		_fly_drop(ctx, c, t, "unload")
		return
	c["due"] = t if to == "" else snap_t(t + DOCK_S)


# --- one step ----------------------------------------------------------------------------------

## What is due at `t`: the end of a hop, the thing to do in the dock, or the next run.
static func step(ctx: Ctx, c: Dictionary, t: float) -> void:
	c["due"] = 0.0
	var e := ship(ctx.state, c)
	if e.is_empty():
		c["ship"] = 0
		idle(ctx.state, c)
	elif not (c["leg"] as Dictionary).is_empty():
		_hop_end(ctx, c, t)
	elif (c["run"] as Dictionary).is_empty():
		_plan(ctx, c, e, t)
	else:
		_act(ctx, c, e, t)


static func _new_run(c: Dictionary, t: float, kind: String, more := {}) -> Dictionary:
	var run := {"n": c["seq"] as int, "kind": kind, "t0": t, "hops": 0, "step": "", "item": "", "from": "", "to": "",
		"cost": 0, "income": 0}
	run.merge(more, true)
	c["seq"] = (c["seq"] as int) + 1
	c["run"] = run
	c["wait"] = ""
	return run


## No order, or called back: when called, first home or to the outpost he is to rest at, then the dock.
static func _rest(ctx: Ctx, c: Dictionary, e: Dictionary, t: float) -> void:
	var state := ctx.state
	pay_owed(state, c)
	var rest := c.get("rest", "") as String
	if rest == "":
		rest = HOME
	if ctx.gone and rest == HOME:
		idle(state, c)
		c["wait"] = "The home station is gone"
		return
	if (c["recall"] as bool or is_work(pos_station(state, c))) and pos_station(state, c) != rest:
		if state.galaxy.route(e["system"] as int, sys_of(state, rest), state).is_empty():
			idle(state, c)
			c["wait"] = "No way leads home"
			return
		_new_run(c, t, HOME, {"drop": rest})
		_fly_drop(ctx, c, t, "home")
		return
	var at := pos_station(state, c)
	var full := ""
	var into := depot(ctx, at)
	if into != null:
		_unload(into, e, c)
		if not (c["held"] as Dictionary).is_empty():
			full = _full(state, at)
	idle(state, c)
	if full != "":
		c["wait"] = full


## Makes the ship whole before a run; false when he has to wait for the money.
static func _repaired(ctx: Ctx, c: Dictionary, e: Dictionary, t: float) -> bool:
	var full := CaptainRisk.repair_price(e)
	if full <= 0:
		return true
	var price := 0 if FactionSites.free_repair(ctx.state, e["system"] as int) else ctx.state.price(full)
	if price > budget(ctx.state, c):
		if not (c["wait"] as String).begins_with("Needs "):  # told once
			var text := "%s: repairs cost %d Cr, more than you allow. Waits in the dock" % [c["name"], price]
			log_line(c, t, text, 0)
			tell(ctx.state, c, text, 0, WorldEvents.Level.WARN)
		_wait(c, t, "Needs %d Cr for repairs" % price)
		return false
	ctx.state.credits -= price
	c["earned"] = (c["earned"] as int) - price
	CaptainRisk.repair(e)
	if price > 0:
		log_line(c, t, "%s: repairs, %s Cr" % [c["name"], money(-price)], -price)
	return true


## Goods left in his hold from a run that could not end: sell them for a trading order, else bring them where the order
## leaves its goods.
static func _leftovers(ctx: Ctx, c: Dictionary, e: Dictionary, t: float) -> bool:
	var held := c["held"] as Dictionary
	if held.is_empty():
		return false
	var order := c["order"] as Dictionary
	var kind := order["kind"] as String
	var drop := Captains.drop_of(order)
	var items: Array = held.keys()
	items.sort()
	var item := items[0] as String
	if kind == Captains.TRADE or kind == Captains.SURPLUS:
		var sale := best_sale(ctx, c, e, item, carried(e, c, item), false)
		if not sale.is_empty():
			_new_run(c, t, kind, {"item": item, "to": sale["station"], "drop": drop})
			fly(ctx, c, t, sale["station"] as String, sys_of(ctx.state, sale["station"] as String), "sell")
			return true
	if ctx.gone and drop == HOME:
		_homeless(ctx, c, t)
		return true
	if pos_station(ctx.state, c) != drop:
		_new_run(c, t, HOME, {"drop": drop})
		_fly_drop(ctx, c, t, "home")
		return true
	var into := depot(ctx, drop)
	if into == null:
		_wait(c, t, _cannot_reach(drop))
		return true
	_unload(into, e, c)
	if not held.is_empty():
		_wait(c, t, _full(ctx.state, drop))
		return true
	return false


## Whether an order cannot be done without the home station.
static func needs_home(order: Dictionary) -> bool:
	# What he buys for a work never passes the home storage.
	if order.get("kind", "") == Captains.SUPPLY and is_work(order.get("place", "") as String):
		return false
	match order.get("kind", "") as String:
		Captains.GUARD:
			return true
		Captains.HAUL:
			return order.get("from", "") == HOME or order.get("to", "") == HOME
		Captains.SUPPLY, Captains.SURPLUS, Captains.MINE:
			return Captains.drop_of(order) == HOME
	return false


## Whether the step a run has come to is done at the home station.
static func _at_home(run: Dictionary) -> bool:
	match run["step"] as String:
		"guard":
			return true
		"load":
			return run.get("from", HOME) == HOME
		"unload", "home":
			return run.get("drop", HOME) == HOME
	return false


static func _plan(ctx: Ctx, c: Dictionary, e: Dictionary, t: float) -> void:
	var state := ctx.state
	var order := c["order"] as Dictionary
	_check_held(e, c)
	if c["recall"] as bool or order.is_empty():
		_rest(ctx, c, e, t)
		return
	pay_owed(state, c)
	if (c["owed"] as int) > 0:
		_wait(c, t, "Waits for wages")
		return
	if ctx.gone and needs_home(order):
		_homeless(ctx, c, t)
		return
	if not _repaired(ctx, c, e, t) or _leftovers(ctx, c, e, t):
		return
	match order["kind"] as String:
		Captains.TRADE:
			_plan_trade(ctx, c, e, t)
		Captains.SUPPLY:
			if is_work(order.get("place", "") as String):
				_plan_supply_work(ctx, c, e, t)
			else:
				_plan_supply(ctx, c, e, t)
		Captains.SURPLUS:
			_plan_surplus(ctx, c, e, t)
		Captains.HAUL:
			if is_work(order["to"] as String):
				_plan_haul_work(ctx, c, e, t)
			else:
				_plan_haul(ctx, c, e, t)
		Captains.MINE:
			var sys := order["system"] as int
			_new_run(c, t, Captains.MINE, {"item": order["item"], "sys": sys, "drop": Captains.drop_of(order)})
			fly(ctx, c, t, "", sys, "mine")
		Captains.GUARD:
			_new_run(c, t, Captains.GUARD)
			_fly_home(ctx, c, t, "guard")
		Captains.ESCORT:
			_new_run(c, t, Captains.ESCORT)
			fly(ctx, c, t, "", state.current_system, "join")


static func _plan_trade(ctx: Ctx, c: Dictionary, e: Dictionary, t: float) -> void:
	var order := c["order"] as Dictionary
	var pick := {}
	if order.has("gates"):
		pick = best_run(ctx, c, e, order["gates"] as int)
		if pick.is_empty():
			_wait(c, t, "Finds no run worth flying")
			return
	else:
		var from := order["from"] as String
		if pos_station(ctx.state, c) == from:
			report(ctx, from)
		pick = fixed_run(ctx, c, e, order["item"] as String, from, order["to"] as String)
		if pick.is_empty():
			_wait(c, t, "No profit on that route now")
			return
	_new_run(c, t, Captains.TRADE, {"item": pick["item"], "units": pick["units"], "from": pick["from"], "to": pick["to"]})
	fly(ctx, c, t, pick["from"] as String, sys_of(ctx.state, pick["from"] as String), "buy")


## No captain sets out for a handful: a third of what is wanted, at most 40 units.
static func _worth_going(wanted: float) -> float:
	return clampf(floorf(wanted * 0.3), 1.0, 40.0)


static func _plan_supply(ctx: Ctx, c: Dictionary, e: Dictionary, t: float) -> void:
	var order := c["order"] as Dictionary
	var item := order["item"] as String
	var until := order["until"] as float
	var drop := Captains.drop_of(order)
	var into := depot(ctx, drop)
	if into == null:
		_wait(c, t, _cannot_reach(drop))
		return
	var have := into.amount(item)
	if have >= until - 0.5:
		var holds := "the home storage" if drop == HOME else place(ctx.state, drop)
		var text := "%s: %s holds %d %s, the supply order is done" % [c["name"], holds, roundi(have), Economy.item_name(item)]
		log_line(c, t, text, 0)
		tell(ctx.state, c, text, 0, WorldEvents.Level.INFO)
		c["order"] = {}
		c["recall"] = true
		c["due"] = t
		return
	var space := minf(room(e, item), into.room(item))
	if space < 1.0:
		_wait(c, t, _full(ctx.state, drop) if into.room(item) < 1.0 else "The hold is full")
		return
	var goal := sys_of(ctx.state, drop)
	var wanted := minf(ceilf(until - have - 0.001), floorf(space))
	var source := cheapest(ctx, c, item, goal, _worth_going(wanted))
	if source.is_empty():
		var any := not cheapest(ctx, c, item, goal).is_empty()
		_wait(c, t, ("The shelves with %s are nearly empty" if any else "Knows no place that sells %s") % Economy.item_name(item))
		return
	if (source["price"] as int) > budget(ctx.state, c):
		_wait(c, t, "Cannot pay for %s" % Economy.item_name(item))
		return
	_new_run(c, t, Captains.SUPPLY, {"item": item, "units": wanted, "from": source["station"], "to": drop, "drop": drop})
	fly(ctx, c, t, source["station"] as String, source["system"] as int, "buy")


static func _plan_surplus(ctx: Ctx, c: Dictionary, e: Dictionary, t: float) -> void:
	var order := c["order"] as Dictionary
	var item := order["item"] as String
	var above := order["above"] as float
	var depot_id := Captains.drop_of(order)
	var source := depot(ctx, depot_id)
	if source == null:
		_wait(c, t, _cannot_reach(depot_id))
		return
	var spare := floorf(source.amount(item) - above + 0.0001)
	if spare < 1.0:
		if pos_station(ctx.state, c) != depot_id:  # he waits where the goods are
			_new_run(c, t, HOME, {"drop": depot_id})
			_fly_drop(ctx, c, t, "home")
			return
		_wait(c, t, _nothing_above(ctx.state, above, item, depot_id))
		return
	var units := minf(spare, room(e, item))
	if units < 1.0:
		_wait(c, t, "The hold is full")
		return
	var sale := best_sale(ctx, c, e, item, units, true)
	if sale.is_empty():
		_wait(c, t, "Knows no place that pays for %s" % Economy.item_name(item))
		return
	_new_run(c, t, Captains.SURPLUS, {"item": item, "units": units, "from": depot_id, "to": sale["station"], "drop": depot_id})
	_fly_drop(ctx, c, t, "load")


static func _nothing_above(state: GameState, above: float, item: String, sid: String) -> String:
	return "Nothing above %d %s %s" % [roundi(above), Economy.item_name(item),
			"in the storage" if sid == HOME else "at %s" % place(state, sid)]


## Takes goods from one of his stations to another. He flies there empty when need be, and only when there is a load worth
## the way: a fifth of the hold.
static func _plan_haul(ctx: Ctx, c: Dictionary, e: Dictionary, t: float) -> void:
	var order := c["order"] as Dictionary
	var item := order["item"] as String
	var from := order["from"] as String
	var to := order["to"] as String
	var keep := order["above"] as float
	var source := depot(ctx, from)
	var into := depot(ctx, to)
	if source == null or into == null:
		_wait(c, t, _cannot_reach(from if source == null else to))
		return
	var fetch := 0.0  # volume there is to take
	var fits := false
	var stows := false
	for one in Captains.haul_items(item):
		var spare := floorf(maxf(source.amount(one) - keep, 0.0) + 0.0001)
		fetch += spare * Ship.unit_volume(one)
		if spare >= 1.0:
			fits = fits or into.room(one) >= 1.0
			stows = stows or room(e, one) >= 1.0
	var least := maxf(0.2 * hold_of(e, item), 1.0)
	if fetch < least - 0.001:
		_wait(c, t, "Under %d %s to fetch at %s" % [ceili(least), Captains.haul_title(item), place(ctx.state, from)])
		return
	if not fits:
		_wait(c, t, _full(ctx.state, to))
		return
	if not stows:
		_wait(c, t, "The hold is full")
		return
	_new_run(c, t, Captains.HAUL, {"item": item, "from": from, "to": to, "drop": to})
	fly(ctx, c, t, from, sys_of(ctx.state, from), "load")


## At the place a haul starts: all that lies above what stays, as far as the hold and the other storage take it.
static func _load_haul(ctx: Ctx, c: Dictionary, e: Dictionary, t: float) -> void:
	var run := c["run"] as Dictionary
	if run.has("work"):
		_load_work(ctx, c, e, t)
		return
	var item := run["item"] as String
	var from := run["from"] as String
	var to := run["to"] as String
	var keep := (c["order"] as Dictionary).get("above", 0.0) as float
	var source := depot(ctx, from)
	var into := depot(ctx, to)
	if source == null or into == null:
		_wait(c, t, _cannot_reach(from if source == null else to))
		return
	var total := 0.0
	for one in Captains.haul_items(item):
		var units := floorf(minf(minf(source.amount(one) - keep, room(e, one)), into.room(one)) + 0.0001)
		if units < 1.0:
			continue
		_take_out(source, one, units)
		_take_aboard(e, c, one, units)
		total += units
	if total < 1.0:
		finish(ctx, c, t, "Nothing to fetch at %s" % place(ctx.state, from), WAIT_S)
		return
	run["sold"] = total
	fly(ctx, c, t, to, sys_of(ctx.state, to), "unload")


static func _act(ctx: Ctx, c: Dictionary, e: Dictionary, t: float) -> void:
	var state := ctx.state
	var run := c["run"] as Dictionary
	var what := run["step"] as String
	if run.get("switch", false) as bool and DROPPED.has(what):
		finish(ctx, c, t)
		return
	if ctx.gone and _at_home(run):
		_homeless(ctx, c, t)
		return
	match what:
		"buy":
			_buy(ctx, c, e, t)
		"sell":
			_sell(ctx, c, e, t)
		"load":
			if run["kind"] == Captains.HAUL:
				_load_haul(ctx, c, e, t)
			else:
				_load(ctx, c, e, t)
		"unload":
			var drop := run.get("drop", HOME) as String
			var into := depot(ctx, drop)
			if into == null:
				_wait(c, t, _cannot_reach(drop))
				return
			_unload(into, e, c)
			finish(ctx, c, t)
		"deliver":
			_deliver(ctx, c, e, t)
		"mine":
			var item := run["item"] as String
			var rate := mining_rate(e, item)
			if rate <= 0.0:
				stop(ctx, c, t, "The ship has no working mining laser")
				return
			var space := room(e, item)
			if space < 1.0:
				_wait(c, t, "The ore hold is full")
				run["step"] = "mine"
				if carried(e, c, item) >= 1.0:
					c["wait"] = ""
					_fly_drop(ctx, c, t, "unload")
				return
			var leave := snap_t(t + minf(space / rate, MINE_MAX_S))
			run["step"] = "mining"
			run["hops"] = (run["hops"] as int) + 1
			var route: Array[int] = [run["sys"] as int]
			c["leg"] = {"route": route, "hop": 0, "enter": t, "leave": leave, "from": "", "to": "",
				"roll": CaptainRisk.roll(state, c, e["sheet"] as Dictionary, run["sys"] as int)}
			c["due"] = leave
		"join":
			if (e["system"] as int) == state.current_system:
				run["step"] = "escort"
				c["due"] = t
			else:
				fly(ctx, c, t, "", state.current_system, "join")
		"guard", "escort":
			if run.get("on", false) as bool:
				finish(ctx, c, t)
			else:
				run["on"] = true
				c["due"] = snap_t(t + PERIOD_S)
		_:
			if pos_station(state, c) == HOME and ctx.home != null:
				_unload(ctx.home, e, c)
			finish(ctx, c, t)


static func _buy(ctx: Ctx, c: Dictionary, e: Dictionary, t: float) -> void:
	var state := ctx.state
	var run := c["run"] as Dictionary
	var item := run["item"] as String
	var sid := run["from"] as String
	report(ctx, sid)
	if not _trades(ctx, sid, item):
		var order := c["order"] as Dictionary
		if order.has("from"):
			stop(ctx, c, t, "%s does not sell %s any more" % [place(state, sid), Economy.item_name(item)])
		else:
			finish(ctx, c, t, "%s does not sell %s" % [place(state, sid), Economy.item_name(item)], WAIT_S)
		return
	if run.has("work"):
		# What the work lacks may have come in while he flew here.
		var want := _lack_of(ctx, c, run["work"] as String, item, t)
		if want <= 0.0:
			finish(ctx, c, t, "The %s takes no %s now" % [place(state, run["work"] as String), Economy.item_name(item)], WAIT_S)
			return
		run["units"] = minf(run["units"] as float, ceilf(want - 0.001))
	var entry := entry_of(ctx, sid)
	var info := state.galaxy.get_system(Trade.system_of(sid))
	var most := int(minf(minf(run["units"] as float, floorf(Market.stock(state, entry, item))), room(e, item)))
	var money_in := budget(state, c)
	var low := 0
	while low < most:
		var mid := ceili(float(low + most) / 2.0)
		if ceili(Market.batch_total(state, entry, info, item, float(mid), true)) <= money_in:
			low = mid
		else:
			most = mid - 1
	var units := float(low)
	if run["kind"] == Captains.TRADE and low >= 1:
		var sale := row_of(ctx, run["to"] as String, item)
		if not sale.is_empty():
			var after := _after(sale, sale["stock"] as float, sale["bid"] as float,
					booked(state, c).get("%s|%s" % [run["to"], item], 0.0) as float)
			sale = {"stock": after["stock"], "bid": after["unit"], "target": sale["target"], "kind": sale["kind"],
					"room": sale["room"]}
		var best := 0
		units = 0.0
		for k in range(1, 9):
			var u := maxf(floorf(float(low) * float(k) / 8.0), 1.0)
			if sale.is_empty():
				break
			var profit := PriceBook.sale_total(sale["bid"] as float, sale["stock"] as float, u, sale["target"] as float,
					sale["kind"] as int, sale["room"] as float) \
					- ceili(Market.batch_total(state, entry, info, item, u, true))
			if profit > best:
				best = profit
				units = u
	if units < 1.0:
		finish(ctx, c, t, "Nothing worth buying at %s" % place(state, sid), WAIT_S)
		return
	var cost := ceili(Market.batch_total(state, entry, info, item, units, true))
	Market.apply(state, entry, item, -units, OWNER)
	report(ctx, sid)  # the book holds the shelf as he leaves it
	state.credits -= cost
	_take_aboard(e, c, item, units)
	run["cost"] = (run["cost"] as int) + cost
	run["bought_t"] = t
	if run.has("work"):
		run["sold"] = units
		run["what"] = Economy.item_name(item)
		fly(ctx, c, t, run["work"] as String, sys_of(state, run["work"] as String), "deliver")
	elif run["kind"] == Captains.SUPPLY:
		run["sold"] = units
		_fly_drop(ctx, c, t, "unload")
	else:
		fly(ctx, c, t, run["to"] as String, sys_of(state, run["to"] as String), "sell")


static func _sell(ctx: Ctx, c: Dictionary, e: Dictionary, t: float) -> void:
	var state := ctx.state
	var run := c["run"] as Dictionary
	var item := run["item"] as String
	var sid := run["to"] as String
	var have := carried(e, c, item)
	if have < 1.0:
		finish(ctx, c, t)
		return
	report(ctx, sid)
	var ok := _trades(ctx, sid, item)
	var entry := entry_of(ctx, sid)
	var revenue := 0
	if ok:
		var info := state.galaxy.get_system(Trade.system_of(sid))
		revenue = floori(Market.batch_total(state, entry, info, item, have, false))
	if (not ok or revenue < (run["cost"] as int)) and not (run.get("again", false) as bool):
		var order := c["order"] as Dictionary
		var near := PriceBook.reach(state, state.galaxy.home_id, order["gates"] as int) if order.has("gates") else {}
		var other := best_sale(ctx, c, e, item, have, false, sid, near)
		if not other.is_empty():
			var extra := wage_for(state, c, leg_s(c, e["sheet"] as Dictionary, other["gates"] as int))
			if not ok or (other["value"] as int) - extra > revenue:
				run["again"] = true
				run["to"] = other["station"]
				fly(ctx, c, t, run["to"] as String, sys_of(state, run["to"] as String), "sell")
				return
	if not ok:
		_fly_drop(ctx, c, t, "unload")
		return
	Market.apply(state, entry, item, have, OWNER)
	report(ctx, sid)
	state.credits += revenue
	_take_aboard(e, c, item, -have)
	run["income"] = (run["income"] as int) + revenue
	run["sold"] = have
	finish(ctx, c, t)


static func _load(ctx: Ctx, c: Dictionary, e: Dictionary, t: float) -> void:
	var run := c["run"] as Dictionary
	var item := run["item"] as String
	var sid := run.get("from", "") as String
	if sid == "":
		sid = HOME
	var source := depot(ctx, sid)
	if source == null:
		_wait(c, t, _cannot_reach(sid))
		return
	var above := (c["order"] as Dictionary).get("above", 0.0) as float
	var units := floorf(minf(minf(source.amount(item) - above, run["units"] as float), room(e, item)) + 0.0001)
	if units < 1.0:
		finish(ctx, c, t, _nothing_above(ctx.state, above, item, sid), WAIT_S)
		return
	_take_out(source, item, units)
	_take_aboard(e, c, item, units)
	fly(ctx, c, t, run["to"] as String, sys_of(ctx.state, run["to"] as String), "sell")


# --- the great works ---------------------------------------------------------------------------

## The record of work `id` with its clock brought up to now; {} when it is gone or there is no scene.
static func _work_now(ctx: Ctx, id: String) -> Dictionary:
	if FactionSites.is_place(id):
		if ctx.sites == null:
			return {}
		ctx.sites.tick()
	elif ctx.works == null:
		return {}
	else:
		ctx.works.tick()
	return work_of(ctx.state, id)


## The stage that opens next while `work` takes nothing at time `t`, and when: {"stage", "at"}; {} when it takes goods or
## is finished. The work's clock may already have run past `t`: then the stage it stands at had not opened yet.
static func _welding(work: Dictionary, t: float) -> Dictionary:
	if (work["weld"] as int) > 0:
		return {"stage": (work["stage"] as int) + 1, "at": float((work["t"] as int) + (work["weld"] as int))}
	if (work["t"] as int) > floori(t):
		return {"stage": work["stage"] as int, "at": float(work["t"] as int)}
	return {}


## What the running stage of work `id` lacks and no other captain is already bringing: [[item, units], ...], the greatest
## volume first. Only of a work that takes goods now.
static func lacks(ctx: Ctx, c: Dictionary, id: String) -> Array[Array]:
	var state := ctx.state
	var rows := missing_of(state, work_of(state, id))
	for o in state.captains:
		var run := o["run"] as Dictionary
		if o["id"] == c["id"] or run.get("work", "") != id:
			continue
		var step := run.get("step", "") as String
		if step == "buy" and rows.has(run["item"]):
			rows[run["item"]] = (rows[run["item"]] as float) - (run["units"] as float)
		elif step == "deliver":
			var e := ship(state, o)
			for item: String in o["held"] as Dictionary:
				if rows.has(item) and not e.is_empty():
					rows[item] = (rows[item] as float) - carried(e, o, item)
	var out: Array[Array] = []
	for item: String in rows:
		if (rows[item] as float) > GreatWorks.EPS:
			out.append([item, rows[item]])
	out.sort_custom(func(a: Array, b: Array) -> bool:
		var va := (a[1] as float) * Ship.unit_volume(a[0] as String)
		var vb := (b[1] as float) * Ship.unit_volume(b[0] as String)
		return va > vb or (va == vb and (a[0] as String) < (b[0] as String)))
	return out


## What he may still bring of `item` to work `id` at time `t`.
static func _lack_of(ctx: Ctx, c: Dictionary, id: String, item: String, t: float) -> float:
	var work := _work_now(ctx, id)
	if work.is_empty() or not _welding(work, t).is_empty():
		return 0.0
	for row in lacks(ctx, c, id):
		if row[0] == item:
			return row[1] as float
	return 0.0


## "Steel, Alloy or Titanium".
static func _names(items: Array, last := "or") -> String:
	var names: Array[String] = []
	for item: String in items:
		names.append(Economy.item_name(item))
	if names.size() < 2:
		return "".join(names)
	return "%s %s %s" % [", ".join(names.slice(0, names.size() - 1)), last, names[names.size() - 1]]


## He does not wait at a work, which has no dock: he goes back to `base`, where his goods are, and waits there.
static func _wait_off(ctx: Ctx, c: Dictionary, t: float, why: String, base: String) -> void:
	if is_work(pos_station(ctx.state, c)) and not (ctx.gone and base == HOME):
		_new_run(c, t, HOME, {"drop": base})
		_fly_drop(ctx, c, t, "home")
		c["wait"] = why
		return
	_wait(c, t, why)


static func _work_done(ctx: Ctx, c: Dictionary, t: float, id: String) -> void:
	var order := c["order"] as Dictionary
	var text := "%s: the %s is finished, the %s order is done" % [c["name"], place(ctx.state, id), order["kind"]]
	log_line(c, t, text, 0)
	tell(ctx.state, c, text, 0, WorldEvents.Level.INFO)
	c["order"] = {}
	c["recall"] = true
	c["wait"] = ""
	c["due"] = t


## True when work `id` takes goods now; else he reports the end of the order or waits at `base`.
static func _work_open(ctx: Ctx, c: Dictionary, t: float, id: String, base: String) -> bool:
	var work := _work_now(ctx, id)
	if work.is_empty():
		_wait_off(ctx, c, t, _cannot_reach(id), base)
	elif (work["stage"] as int) >= GreatWorks.STAGES:
		_work_done(ctx, c, t, id)
	elif work.has("site") and ctx.state.standing(work["faction"] as String) == GameState.Standing.HOSTILE:
		_wait_off(ctx, c, t, "The %s takes nothing from an enemy" % place(ctx.state, id), base)
	elif not _welding(work, t).is_empty():
		_wait_off(ctx, c, t, "The %s is being welded" % place(ctx.state, id), base)
	elif lacks(ctx, c, id).is_empty():
		_wait_off(ctx, c, t, "Others bring what the %s lacks" % place(ctx.state, id), base)
	else:
		return true
	return false


## A haul whose end is a work takes what the running stage lacks, several goods in one hold. A load worth the way is a fifth
## of the hold, or all that is still lacking of one good.
static func _plan_haul_work(ctx: Ctx, c: Dictionary, e: Dictionary, t: float) -> void:
	var order := c["order"] as Dictionary
	var from := order["from"] as String
	var id := order["to"] as String
	var keep := order["above"] as float
	if not _work_open(ctx, c, t, id, from):
		return
	var source := depot(ctx, from)
	if source == null:
		_wait(c, t, _cannot_reach(from))
		return
	var fetch := 0.0  # volume there is to take
	var lacking := 0.0
	var whole := false
	var stows := false
	var items: Array[String] = []
	for row in lacks(ctx, c, id):
		var item := row[0] as String
		var want := ceilf((row[1] as float) - 0.001)
		var units := minf(floorf(maxf(source.amount(item) - keep, 0.0) + 0.0001), want)
		items.append(item)
		lacking += want * Ship.unit_volume(item)
		fetch += units * Ship.unit_volume(item)
		if units >= 1.0:
			whole = whole or units >= want
			stows = stows or room(e, item) >= 1.0
	var least := minf(0.2 * hold_of(e, Captains.NEEDS), lacking)
	if fetch <= 0.0 or (fetch < least - 0.001 and not whole):
		var there := "at home" if from == HOME else "at %s" % place(ctx.state, from)
		_wait_off(ctx, c, t, ("No %s to fetch %s" if fetch <= 0.0 else "Too little %s to fetch %s") % [_names(items), there], from)
		return
	if not stows:
		_wait_off(ctx, c, t, "The hold is full", from)
		return
	_new_run(c, t, Captains.HAUL, {"item": Captains.NEEDS, "from": from, "to": id, "drop": from, "work": id})
	fly(ctx, c, t, from, sys_of(ctx.state, from), "load")


static func _load_work(ctx: Ctx, c: Dictionary, e: Dictionary, t: float) -> void:
	var run := c["run"] as Dictionary
	var from := run["from"] as String
	var id := run["work"] as String
	var keep := (c["order"] as Dictionary).get("above", 0.0) as float
	var source := depot(ctx, from)
	if source == null:
		_wait(c, t, _cannot_reach(from))
		return
	var work := _work_now(ctx, id)
	var total := 0.0
	var loaded: Array[String] = []
	if not work.is_empty() and _welding(work, t).is_empty():
		for row in lacks(ctx, c, id):
			var item := row[0] as String
			var units := floorf(minf(minf(source.amount(item) - keep, ceilf((row[1] as float) - 0.001)), room(e, item)) + 0.0001)
			if units < 1.0:
				continue
			_take_out(source, item, units)
			_take_aboard(e, c, item, units)
			loaded.append(item)
			total += units
	if total < 1.0:
		finish(ctx, c, t, "Nothing to fetch for the %s" % place(ctx.state, id), WAIT_S)
		return
	run["sold"] = total
	run["what"] = _names(loaded, "and")
	fly(ctx, c, t, id, sys_of(ctx.state, id), "deliver")


## A supply whose place is a work buys what the running stage lacks, the greatest lack first that he knows where to get.
static func _plan_supply_work(ctx: Ctx, c: Dictionary, e: Dictionary, t: float) -> void:
	var id := (c["order"] as Dictionary)["place"] as String
	if not _work_open(ctx, c, t, id, HOME):
		return
	var why := ""
	var unknown: Array[String] = []
	for row in lacks(ctx, c, id):
		var item := row[0] as String
		var space := floorf(room(e, item))
		if space < 1.0:
			why = "The hold is full" if why == "" else why
			continue
		var wanted := minf(ceilf((row[1] as float) - 0.001), space)
		var source := cheapest(ctx, c, item, sys_of(ctx.state, id), _worth_going(wanted))
		if source.is_empty():
			unknown.append(item)
		elif _too_dear(id, item, source["price"] as int):
			why = "%s costs more than the site pays" % Economy.item_name(item) if why == "" else why
		elif (source["price"] as int) > budget(ctx.state, c):
			why = "Cannot pay for %s" % Economy.item_name(item) if why == "" else why
		else:
			_new_run(c, t, Captains.SUPPLY, {"item": item, "units": wanted, "from": source["station"], "to": id, "drop": HOME,
					"work": id})
			fly(ctx, c, t, source["station"] as String, source["system"] as int, "buy")
			return
	if why == "":
		why = "Knows no shelf with enough %s" % _names(unknown)
	_wait_off(ctx, c, t, why, HOME)


## Whether a unit of `item` at `price` costs more than a building site pays for it. A great work pays nothing: never for one.
static func _too_dear(id: String, item: String, price: int) -> bool:
	return FactionSites.is_place(id) and float(price) > FactionSites.price(item)


## At the work: he hands over what the stage takes and brings the rest back. While the stage is welded he waits there when
## the next one takes something of what he holds.
static func _deliver(ctx: Ctx, c: Dictionary, e: Dictionary, t: float) -> void:
	var run := c["run"] as Dictionary
	var id := run["work"] as String
	var work := _work_now(ctx, id)
	if work.is_empty():
		_wait(c, t, _cannot_reach(id))
		return
	_check_held(e, c)
	var items: Array = (c["held"] as Dictionary).keys()
	items.sort()
	var welded := _welding(work, t)
	if not welded.is_empty():
		var next := welded["stage"] as int
		if next < GreatWorks.STAGES:
			var takes := share_of(ctx.state, work, next)
			if items.any(func(item: String) -> bool: return takes.has(item)):
				c["wait"] = "The %s is being welded" % place(ctx.state, id)
				c["due"] = snap_t(maxf(welded["at"] as float, t + 1.0))
				return
	else:
		for item: String in items:
			var have := carried(e, c, item)
			if have < 1.0:
				continue
			var had := ctx.state.credits
			var took := 0.0
			if work.has("site"):
				took = ctx.sites.deliver_from_ship(work["site"] as String, item, have)
				# A site pays him on the spot: it is what the run brought.
				run["income"] = (run.get("income", 0) as int) + ctx.state.credits - had
			else:
				took = ctx.works.supply_from_ship(id, item, have)
			if took > 0.0:
				_take_aboard(e, c, item, -took)
				run["given"] = (run.get("given", 0.0) as float) + took
		_check_held(e, c)
	c["wait"] = ""
	if (c["held"] as Dictionary).is_empty():
		finish(ctx, c, t)
	else:
		_fly_drop(ctx, c, t, "unload")


## The line of a run to a work.
static func _work_line(state: GameState, run: Dictionary) -> String:
	var what := run.get("what", "") as String
	var given := int(run.get("given", 0.0) as float)
	if given > 0:
		var from := run.get("from", "") as String
		var text := "%d %s %s to %s" % [given, what, place(state, from), place(state, run["work"] as String)]
		var paid := run.get("income", 0) as int
		return text if paid <= 0 else "%s, paid %s Cr" % [text, money(paid).substr(1)]
	if what != "":
		return "%s brought back" % what
	return "found nothing to fetch" if run["kind"] == Captains.HAUL else "found nothing to buy"


## What the running stage of a work takes with this order, or the next one while the running one is welded: the goods an
## hour, what they cost with the wage, and how long until the stage stands.
static func _estimate_work(ctx: Ctx, c: Dictionary, e: Dictionary, order: Dictionary, id: String, wage: int) -> Dictionary:
	var state := ctx.state
	var sheet := e["sheet"] as Dictionary
	var work := work_of(state, id)
	var stage := work["stage"] as int
	var rows := missing_of(state, work)
	if rows.is_empty():
		stage = mini(stage + 1, GreatWorks.STAGES - 1)
		rows = share_of(state, work, stage)
	var goal := work["system"] as int
	var hold := hold_of(e, Captains.NEEDS)
	var hauls := (order["kind"] as String) == Captains.HAUL
	var from := order.get("from", HOME) as String
	var source := peek(ctx, from) if hauls else null
	var units := 0.0
	var volume := 0.0
	var seconds := 0.0
	var cost := 0.0
	var worth := 0.0
	var trips := 0
	var calm := 1.0
	var short: Array[String] = []
	var dear: Array[String] = []   # of those, what costs more than the site pays
	for item: String in rows:
		var want := ceilf((rows[item] as float) - 0.001)
		var n := want
		if hauls:
			n = 0.0 if source == null else minf(floorf(maxf(source.amount(item) - (order.get("above", 0.0) as float), 0.0)), want)
		else:
			var shelf := cheapest(ctx, c, item, goal)
			if shelf.is_empty():
				n = 0.0
			elif _too_dear(id, item, shelf["price"] as int):
				n = 0.0
				dear.append(item)
			else:
				var each := PriceBook.purchase_total(shelf["unit"] as float, shelf["stock"] as float,
						minf(want, maxf(floorf(shelf["stock"] as float), 1.0)), shelf["target"] as float, shelf["kind"] as int)
				cost += float(each) * want / maxf(minf(want, floorf(shelf["stock"] as float)), 1.0)
				var sys := shelf["system"] as int
				var way := 2.0 * leg_s(c, sheet, maxi(state.galaxy.route(sys, goal, state).size() - 1, 0))
				var loads := ceili(want * Ship.unit_volume(item) / maxf(hold, 1.0))
				trips += loads
				seconds += float(loads) * way
				calm = minf(calm, _calm(state, c, sheet, sys, goal) * _calm(state, c, sheet, goal, sys))
		if n < want:
			short.append(item)
		units += n
		volume += n * Ship.unit_volume(item)
		worth += n * (Economy.BASE_PRICE.get(item, 0.0) as float)
	if hauls:
		var a := sys_of(state, from)
		trips = ceili(volume / maxf(hold, 1.0))
		seconds = float(trips) * 2.0 * leg_s(c, sheet, maxi(state.galaxy.route(a, goal, state).size() - 1, 0))
		calm = _calm(state, c, sheet, a, goal) * _calm(state, c, sheet, goal, a)
	var missed := ""
	if not short.is_empty():
		missed = ("Not all %s is %s" % [_names(short, "and"), "at home" if from == HOME else "at %s" % place(state, from)]) \
				if hauls else "Knows no place that sells %s" % _names(short) if dear.is_empty() \
				else "No shop sells %s for less than the site pays" % _names(short)
	var risk := CaptainRisk.word(1.0 - calm)
	if units < 1.0:
		var nothing := "No %s to fetch %s" % [_names(rows.keys()), "at home" if from == HOME else "at %s" % place(state, from)] \
				if hauls else missed
		return {"per_hour": 0, "text": "%s: waits" % nothing, "risk": risk, "why": "", "units": 0, "worth": 0}
	# A stage that gets all it lacks is welded before the next goods are taken; one that does not is not.
	var whole := short.is_empty()
	var spent := seconds + (GreatWorks.WELD_S as float if whole else 0.0)
	var hours := maxf(spent, 1.0) / 3600.0
	var run := "%d %s, %d min" % [trips, "trip" if trips == 1 else "trips", roundi(spent / 60.0)]
	var text := "%s to %s: " % [_names(rows.keys(), "and"), place(state, id)]
	if whole:
		text += "stage %d takes %s with welding" % [stage + 1, run]
	else:
		text += "%s. What %s takes %s" % [missed.left(1).to_lower() + missed.substr(1), "is there" if hauls else "can be bought", run]
	if not hauls:
		text += ", %s Cr in goods" % money(roundi(cost)).substr(1)
	# "lot": what this stage gets in all. The rates alone would promise more than the stage takes or the place holds.
	var lot := {"units": roundi(units), "worth": roundi(worth), "cost": roundi(cost + wage * hours)}
	var per_hour := -roundi(cost / hours) - wage
	if work.has("site") and not state.creative:
		lot["pay"] = roundi(worth * FactionSites.PAY)
		per_hour = roundi((worth * FactionSites.PAY - cost) * kept(state) / hours) - wage
	return {"per_hour": per_hour, "text": text, "risk": risk, "why": "", "units": roundi(units / hours),
		"worth": roundi(worth / hours), "lot": lot}


# --- what an order would bring -----------------------------------------------------------------

## The chance over the systems a way enters, as not happening.
static func _calm(state: GameState, c: Dictionary, sheet: Dictionary, from: int, to: int) -> float:
	var path := state.galaxy.route(from, to, state)
	var calm := 1.0
	for k in range(1, path.size()):
		calm *= 1.0 - CaptainRisk.chance(state, c, sheet, path[k])
	return calm


## `lasts`: for how many runs there are goods in the coming hour.
static func _quote_of(value: float, seconds: float, wage: int, text: String, calm: float, lasts := INF) -> Dictionary:
	return {"per_hour": roundi(value * minf(3600.0 / maxf(seconds, 1.0), lasts)) - wage, "text": text,
		"risk": CaptainRisk.word(1.0 - calm), "why": ""}


static func _no_run(text: String) -> Dictionary:
	return {"per_hour": 0, "text": text, "risk": "safe", "why": ""}


## The listed ship without what its captain carries just now: a quote is about the next run, which starts empty.
static func _emptied(e: Dictionary, c: Dictionary) -> Dictionary:
	var out := e.duplicate()
	var snap := (e["snap"] as Dictionary).duplicate()
	snap["goods"] = goods(e).duplicate()
	out["snap"] = snap
	for item: String in c["held"] as Dictionary:
		stow(out, item, -carried(e, c, item))
	return out


## An order that was found good, at the known prices: a round trip after wages.
static func estimate(ctx: Ctx, c: Dictionary, order: Dictionary) -> Dictionary:
	var state := ctx.state
	var e := _emptied(ship(state, c), c)
	var sheet := e["sheet"] as Dictionary
	var wage := state.price(Captains.wage(c, state))
	var home := state.galaxy.home_id
	var item := order.get("item", "") as String
	var name := Economy.item_name(item)
	var drop := Captains.drop_of(order)
	var base := sys_of(state, drop)  # where his order starts and ends
	var work := order.get("to" if order["kind"] == Captains.HAUL else "place", "") as String
	if is_work(work):
		return _estimate_work(ctx, c, e, order, work, wage)
	match order["kind"] as String:
		Captains.HAUL:
			return _estimate_haul(ctx, c, e, order, wage)
		Captains.TRADE:
			var pick := best_run(ctx, c, e, order["gates"] as int) if order.has("gates") \
					else fixed_run(ctx, c, e, item, order["from"] as String, order["to"] as String)
			if pick.is_empty():
				return _no_run("No run worth flying at the known prices: waits")
			var from := pick["from"] as String
			var to := pick["to"] as String
			var seconds := 2.0 * leg_s(c, sheet, pick["gates"] as int)
			var calm := _calm(state, c, sheet, sys_of(state, from), sys_of(state, to)) * _calm(state, c, sheet, sys_of(state, to), sys_of(state, from))
			return _quote_of(float(pick["profit"] as int) * kept(state), seconds, wage, "%s from %s to %s, %d a run, %d min" % [
					Economy.item_name(pick["item"] as String), place(state, from), place(state, to), int(pick["units"] as float),
					roundi(seconds / 60.0)], calm)
		Captains.SUPPLY:
			if cheapest(ctx, c, item, base).is_empty():
				return _no_run("Knows no place that sells %s: waits" % name)
			var lacking := order["until"] as float
			var into := peek(ctx, drop)
			if into != null:
				lacking = ceilf(lacking - into.amount(item) - 0.001)
				if lacking < 1.0:
					return _no_run("The storage holds %d %s already" % [floori(into.amount(item)), name])
			var units := minf(room(e, item), lacking)
			var source := cheapest(ctx, c, item, base, _worth_going(units))
			if source.is_empty():
				return _no_run("The shelves with %s are nearly empty: waits" % name)
			units = minf(units, source["stock"] as float)
			var cost := PriceBook.purchase_total(source["unit"] as float, source["stock"] as float, units, source["target"] as float,
					source["kind"] as int)
			var sys := source["system"] as int
			var seconds := 2.0 * leg_s(c, sheet, maxi(state.galaxy.route(sys, base, state).size() - 1, 0))
			return _quote_of(-float(cost), seconds, wage, "%s from %s to %s, %d a run, %d min" % [name, place(state,
					source["station"] as String), place(state, drop), int(units), roundi(seconds / 60.0)],
					_calm(state, c, sheet, base, sys) * _calm(state, c, sheet, sys, base), lacking / maxf(units, 1.0))
		Captains.SURPLUS:
			var units := room(e, item)
			var stock := peek(ctx, drop)
			var lasts := INF
			if stock != null:
				var spare := floorf(stock.amount(item) - (order["above"] as float))
				units = clampf(spare, 0.0, units)
				if units < 1.0:
					return _no_run("Nothing above %d %s in the storage: waits" % [roundi(order["above"] as float), name])
				lasts = (spare + (_made_an_hour(stock).get(item, 0.0) as float)) / units
			var sale := best_sale(ctx, c, e, item, units, true)
			if sale.is_empty():
				return _no_run("Knows no place that pays for %s: waits" % name)
			var sys := sys_of(state, sale["station"] as String)
			var seconds := 2.0 * leg_s(c, sheet, sale["gates"] as int)
			return _quote_of(float(sale["value"] as int) * kept(state), seconds, wage, "%s from %s to %s, %d a run, %d min" % [name,
					place(state, drop), place(state, sale["station"] as String), int(units), roundi(seconds / 60.0)],
					_calm(state, c, sheet, base, sys) * _calm(state, c, sheet, sys, base), lasts)
		Captains.MINE:
			var sys := order["system"] as int
			var rate := mining_rate(e, item)
			var units := floorf(minf(sheet.get("ore_cap", 0.0) as float, rate * MINE_MAX_S))
			var seconds := units / maxf(rate, 0.001) + 2.0 * leg_s(c, sheet, maxi(state.galaxy.route(base, sys, state).size() - 1, 0))
			var sale := best_sale(ctx, c, e, item, units, false)
			var value := sale["value"] as int if not sale.is_empty() else roundi(units * (Economy.BASE_PRICE.get(item, 0.0) as float))
			var goal := "" if drop == HOME else " to %s" % place(state, drop)
			return _quote_of(float(value), seconds, wage, "%s in %s%s, %d a run, %d min" % [name, state.galaxy.get_system(sys).name,
					goal, int(units), roundi(seconds / 60.0)], _calm(state, c, sheet, base, sys) * _calm(state, c, sheet, sys, base)
					* (1.0 - CaptainRisk.chance(state, c, sheet, sys)))
		Captains.GUARD:
			return _quote_of(0.0, 3600.0, wage, "Stays at the home station and guards it", 1.0)
	return _quote_of(0.0, 3600.0, wage, "Flies with you", 1.0)


## What the rigs of a station put on its piles an hour: item -> units. A refinery that runs there takes the ore as it
## comes, so what gathers is what it makes of it.
static func _made_an_hour(st: Station) -> Dictionary:
	var out := {}
	var rigs := float(MiningRig.rigs_of(st))
	for ore: String in st.rig_field:
		var made := ore
		var rate := (st.rig_field[ore] as float) * rigs
		if st.block_count(Blocks.REFINERY) > 0:
			for r: Dictionary in Economy.recipes_of(Blocks.REFINERY):
				var takes := r["in"] as Dictionary
				if takes.has(ore):
					var gives := r["out"] as Dictionary
					made = gives.keys()[0] as String
					rate *= (gives[made] as float) / (takes[ore] as float)
		out[made] = (out.get(made, 0.0) as float) + rate
	return out


## A haul brings no money of its own: what it carries an hour, what that costs in wages, and what it is worth at the base
## prices. A rig at the source sets the pace; without one it is what the ship can carry.
static func _estimate_haul(ctx: Ctx, c: Dictionary, e: Dictionary, order: Dictionary, wage: int) -> Dictionary:
	var state := ctx.state
	var sheet := e["sheet"] as Dictionary
	var item := order["item"] as String
	var from := order["from"] as String
	var to := order["to"] as String
	var a := sys_of(state, from)
	var b := sys_of(state, to)
	var trip := 2.0 * leg_s(c, sheet, maxi(state.galaxy.route(a, b, state).size() - 1, 0))
	var hold := hold_of(e, item)
	var items := Captains.haul_items(item)
	var source := peek(ctx, from)
	var made := {} if source == null else _made_an_hour(source)
	var dug := 0.0
	var spare := 0.0
	var dug_cr := 0.0
	var spare_cr := 0.0
	var base_cr := 0.0
	for one in items:
		var price := Economy.BASE_PRICE.get(one, 0.0) as float
		base_cr += price / float(items.size())
		if source == null:
			continue
		var rate := made.get(one, 0.0) as float
		var lies := maxf(source.amount(one) - (order.get("above", 0.0) as float), 0.0)
		dug += rate
		dug_cr += rate * price
		spare += lies
		spare_cr += lies * price
	var calm := _calm(state, c, sheet, a, b) * _calm(state, c, sheet, b, a)
	var least := 0.2 * hold
	if dug <= 0.0 and spare < least:
		var idle_text := "Under %d %s to fetch at %s: waits" % [ceili(least), Captains.haul_title(item), place(state, from)]
		return {"per_hour": 0, "text": idle_text, "risk": CaptainRisk.word(1.0 - calm), "why": "", "units": 0, "worth": 0}
	var most := hold * 3600.0 / maxf(trip, 1.0)
	var units := most
	var load := hold
	var price := spare_cr / spare if spare >= 1.0 else base_cr
	if dug > 0.0:
		units = minf(most, dug)
		load = clampf(units * trip / 3600.0, least, hold)
		price = dug_cr / dug
	# Waiting is not paid: the wage runs while he is on the way.
	var duty := minf(units * trip / (maxf(load, 1.0) * 3600.0), 1.0)
	var text := "%s from %s to %s, %d a run, %d min" % [Captains.haul_title(item), place(state, from), place(state, to),
			int(load), roundi(trip / 60.0)]
	return {"per_hour": -roundi(float(wage) * duty), "text": text.left(1).to_upper() + text.substr(1),
		"risk": CaptainRisk.word(1.0 - calm), "why": "", "units": roundi(units), "worth": roundi(units * price)}


# --- once a tick -------------------------------------------------------------------------------

## What changed around him since the last tick: the ship may be gone, and an escort is where the player is.
static func sync(ctx: Ctx, c: Dictionary) -> void:
	var state := ctx.state
	_check_posts(ctx, c)
	if (c["ship"] as int) <= 0:
		return
	var e := ship(state, c)
	if e.is_empty():
		Captains.unship(state, c["ship"] as int)
		return
	var run := c["run"] as Dictionary
	if run.get("step", "") != "escort" or not (c["leg"] as Dictionary).is_empty():
		return
	var sys := state.current_system
	if (e["system"] as int) == sys:
		return
	e["system"] = sys
	var sid := HOME
	if sys != state.galaxy.home_id:
		var there := SystemContent.describe(state.galaxy.get_system(sys), state.galaxy).stations
		sid = there[0]["id"] as String if not there.is_empty() else ""
	if sid != "":
		c["at"] = sid
		e["station"] = sid


## An outpost he has to do with is gone, taken down or lost: an order that names it ends, and he comes home with what he
## carries. A run that was only on its way there goes home instead.
static func _check_posts(ctx: Ctx, c: Dictionary) -> void:
	var state := ctx.state
	var order := c["order"] as Dictionary
	var run := c["run"] as Dictionary
	var leg := c["leg"] as Dictionary
	var gone := ""
	for sid in Captains.posts_named(c):
		if _gone(state, sid):
			gone = sid
	var stops: bool = _gone(state, order.get("place", "") as String) or _gone(state, order.get("from", "") as String) \
			or _gone(state, order.get("to", "") as String)
	var heads: bool = _gone(state, c.get("rest", "") as String) or _gone(state, leg.get("to", "") as String) \
			or _gone(state, run.get("drop", "") as String) or _gone(state, run.get("to", "") as String) \
			or _gone(state, run.get("work", "") as String) \
			or (run.get("step", "") == "load" and _gone(state, run.get("from", "") as String))
	if stops or heads:
		var lost := place(state, gone) if is_work(gone) else "the outpost in %s" % state.galaxy.get_system(Outposts.system_of(gone)).name
		var text := "%s: %s is gone. %s" % [c["name"], lost, "The order is stopped" if stops else "Flies home"]
		log_line(c, snap_t(state.world_time), text, 0)
		tell(state, c, text, 0, WorldEvents.Level.WARN)
		if stops:
			c["order"] = {}
			c["recall"] = true
		if stops or _gone(state, c.get("rest", "") as String):
			c["rest"] = ""
		c["wait"] = ""
		if not run.is_empty():
			var what := run["step"] as String
			var lost_end := _gone(state, run.get("drop", "") as String) or _gone(state, run.get("to", "") as String)
			if (what == "load" and (lost_end or _gone(state, run.get("from", "") as String))) \
					or ((what == "unload" or what == "deliver") and lost_end):
				run["step"] = HOME
				run["kind"] = HOME
			if _gone(state, run.get("drop", "") as String):
				run.erase("drop")
			if _gone(state, run.get("to", "") as String):
				run["to"] = ""
			if _gone(state, run.get("work", "") as String):
				run["work"] = ""
			if stops:
				run["switch"] = true
		if not leg.is_empty():
			if _gone(state, leg.get("to", "") as String):
				leg["to"] = ""  # he flies the way out and turns there
		else:
			c["due"] = snap_t(state.world_time)
	# Lost with him at its dock: the list has sent his ship home already.
	if leg.is_empty() and _gone(state, c["at"] as String):
		var e := ship(state, c)
		if e.is_empty() or (e["station"] == HOME and e["system"] == state.galaxy.home_id):
			c["at"] = HOME
