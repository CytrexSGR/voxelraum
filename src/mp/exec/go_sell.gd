class_name GoSellExec
extends IntentExecutor
## `go_sell {item, units = 0 (all), min_price = 0, station}`: fly to a trader that buys `item` ("ore" = every ore item)
## and sell it through the `sell` command (origin "seat": it counts against the seat's rate limit, so a refused
## `rate_limited` is simply retried on the next tick). Without `station` the nearest friendly NPC station of the current
## system whose `Market.trades(entry, state)` has the item and that does not refuse docking; a seat already docked at such a
## station sells there. The flight is the `go_dock` executor. No trader -> failed "No trader for <item> in this system.".
## It never jumps. Done when everything asked for is sold; `reason` then carries the totals (the credits are also in
## the `traded` events of every sale). `GoBuyExec` is the same walk with the `buy` command.

var _dock := GoDockExec.new()


## The command that closes the trade; GoBuyExec overrides.
func _cmd() -> String:
	return "sell"


func validate(ctx: AutopilotCtx, args: Dictionary) -> CmdResult:
	var item := args["item"] as String
	if not _items_of(item).size() > 0:
		return CmdResult.fail("bad_args", "Unknown item.")
	if args.get("station", "") == "home":
		return CmdResult.fail("invalid_target", "The home station has no market. Give an NPC station, or none for the nearest trader.")
	if args.has("station") and not _is_market_station(ctx, args["station"] as String):
		return CmdResult.fail("invalid_target", "No such station here.")
	return null


func start(_ctx: AutopilotCtx, it: Intent) -> void:
	it.phase = "planning"
	it.scratch["credits"] = 0
	it.scratch["units"] = 0.0
	it.scratch["pending"] = _items_of(it.args["item"] as String)


func tick(ctx: AutopilotCtx, it: Intent, delta: float) -> void:
	match it.phase:
		"planning":
			_plan(ctx, it)
		"approach", "docking":
			_approach(ctx, it, delta)
		"trading":
			_trade(ctx, it)


# --- phases ------------------------------------------------------------------------------

func _plan(ctx: AutopilotCtx, it: Intent) -> void:
	var item := it.args["item"] as String
	var sid := _choose(ctx, it)
	if sid == "":
		it.state = Intent.State.FAILED
		it.reason = _no_trader(item) if not it.args.has("station") else "%s does not trade %s." % [
			_title(ctx, it.args["station"] as String), _item_label(item)]
		return
	if _cmd() == "sell":
		var held := 0.0
		for id: String in (it.scratch["pending"] as Array):
			held += ctx.ship.hold_units(id)
		if held <= 0.0001:
			it.state = Intent.State.FAILED
			it.reason = "Nothing to sell."
			return
	it.scratch["sid"] = sid
	if ctx.seat.docked_at == sid:
		it.phase = "trading"
		return
	var sub := Intent.new()
	sub.name = "go_dock"
	sub.args = {"station": sid}
	sub.seat_id = ctx.seat.id
	_dock.start(ctx, sub)
	it.scratch["sub"] = sub
	it.phase = "approach"
	it.goal_dist_m = sub.goal_dist_m


func _approach(ctx: AutopilotCtx, it: Intent, delta: float) -> void:
	var sub := it.scratch["sub"] as Intent
	_dock.tick(ctx, sub, delta)
	it.phase = sub.phase
	it.goal_dist_m = sub.goal_dist_m
	it.progress = sub.progress * 0.5
	if sub.state == Intent.State.FAILED:
		it.state = Intent.State.FAILED
		it.reason = sub.reason
	elif sub.state == Intent.State.DONE:
		it.phase = "trading"
		it.goal_dist_m = 0.0


func _trade(ctx: AutopilotCtx, it: Intent) -> void:
	var sid := it.scratch["sid"] as String
	if ctx.seat.docked_at != sid:
		it.state = Intent.State.FAILED
		it.reason = "Lost the dock before the trade."
		return
	var cmds := Commands.of(ctx.main)
	var pending := it.scratch["pending"] as Array
	while not pending.is_empty():
		var id := pending[0] as String
		var args := _trade_args(ctx, it, id)
		if args.is_empty():
			pending.pop_front()
			continue
		var res := cmds.submit(ctx.seat.id, _cmd(), args, "seat")
		if res.code == "rate_limited":
			return   # the bucket refills with game time; ask again next tick
		if not res.ok:
			if _cmd() == "sell" and (it.args["item"] as String) == "ore" and (it.scratch["units"] as float) > 0.0 \
					and res.code == "refused":
				pending.pop_front()   # this station takes no more of that ore, others sold
				continue
			it.state = Intent.State.FAILED
			it.reason = res.reason
			return
		it.scratch["credits"] = (it.scratch["credits"] as int) + (res.data.get("credits", 0) as int)
		it.scratch["units"] = (it.scratch["units"] as float) + (res.data.get("units", 0.0) as float)
		pending.pop_front()
		return   # one command per tick keeps the rate limit and the event order readable
	if (it.scratch["units"] as float) <= 0.0:
		it.state = Intent.State.FAILED
		it.reason = "Nothing to %s." % _cmd()
		return
	it.progress = 1.0
	it.reason = "%s %.0f units for %d Cr." % ["Sold" if _cmd() == "sell" else "Bought", it.scratch["units"] as float, it.scratch["credits"] as int]
	it.state = Intent.State.DONE


## Arguments of the next command for `item`, empty when nothing is left to do for it.
func _trade_args(ctx: AutopilotCtx, it: Intent, item: String) -> Dictionary:
	var sid := it.scratch["sid"] as String
	var args := {"item": item, "station": sid}
	var want := it.args.get("units", 0.0) as float
	var held := ctx.ship.hold_units(item)
	if held <= 0.0001:
		return {}
	if _cmd() == "sell":
		var e := Trade.entry_of(ctx.main.state, sid)
		if e.is_empty() or not Market.trades(e, ctx.main.state).has(item):
			return {}   # this station does not buy that one
	var min_price := it.args.get("min_price", 0) as int
	if min_price > 0:
		var entry := Trade.entry_of(ctx.main.state, sid)
		var sys := Trade.system_of(sid)
		var info := ctx.main.state.galaxy.get_system(sys) if sys >= 0 else null
		if info != null and Market.sell_price(ctx.main.state, entry, info, item) < min_price:
			return {}
	if want > 0.0:
		var left := want - (it.scratch["units"] as float)
		if left <= 0.0001:
			return {}
		args["units"] = minf(left, held)
	return args


# --- stations ----------------------------------------------------------------------------

## The station to trade at: the given one, else the docked-at one when it qualifies, else the nearest that does.
func _choose(ctx: AutopilotCtx, it: Intent) -> String:
	var items := it.scratch["pending"] as Array
	if _cmd() == "sell":
		# Only what is aboard counts: a trader for an ore the hold does not carry is no trader.
		var aboard: Array = []
		for id: String in items:
			if ctx.ship.hold_units(id) > 0.0001:
				aboard.append(id)
		if not aboard.is_empty():
			items = aboard
	if it.args.has("station"):
		var only := it.args["station"] as String
		return only if _qualifies(ctx, ctx.station_body(only), items, it) else ""
	var docked := ctx.seat.docked_at
	if docked != "" and docked != "home" and _qualifies(ctx, ctx.station_body(docked), items, it):
		return docked
	# Selling: the station that buys the most of what is aboard (a hold of mixed ore goes to one stop), ties by
	# distance. Buying: the nearest.
	var best := ""
	var best_d := INF
	var best_u := -1.0
	var from := ctx.ship.global_position
	for b in Sensors.stations_in_system(ctx.ship):
		var ns := b as NpcStation
		if ns == null or not _qualifies(ctx, ns, items, it):
			continue
		var d := from.distance_to(ns.global_position)
		var u := _sellable_units(ctx, ns, items) if _cmd() == "sell" else 0.0
		if u > best_u + 0.0001 or (absf(u - best_u) <= 0.0001 and d < best_d):
			best_u = u
			best_d = d
			best = ns.station_id
	return best


## Units of `items` aboard that `ns` buys.
func _sellable_units(ctx: AutopilotCtx, ns: NpcStation, items: Array) -> float:
	var trades := Market.trades(ns.entry, ctx.main.state)
	var n := 0.0
	for id: String in items:
		if trades.has(id):
			n += ctx.ship.hold_units(id)
	return n


func _qualifies(ctx: AutopilotCtx, b: VoxelBody, items: Array, it: Intent) -> bool:
	var ns := b as NpcStation
	if ns == null or ns.kind == NpcStation.Kind.WRECK or ns.entry.is_empty():
		return false
	if Sensors.is_hostile(ctx.ship, ns) or Trade.refusal(ctx.main.state, ns.entry) != "":
		return false
	var trades := Market.trades(ns.entry, ctx.main.state)
	var min_price := it.args.get("min_price", 0) as int
	var info := ctx.main.state.galaxy.get_system(Trade.system_of(ns.station_id)) if Trade.system_of(ns.station_id) >= 0 else null
	for id: String in items:
		if not trades.has(id):
			continue
		if _cmd() == "sell" and min_price > 0 and info != null \
				and Market.sell_price(ctx.main.state, ns.entry, info, id) < min_price:
			continue
		return true
	return false


func _is_market_station(ctx: AutopilotCtx, sid: String) -> bool:
	var ns := ctx.station_body(sid) as NpcStation
	return ns != null and ns.kind != NpcStation.Kind.WRECK


func _title(ctx: AutopilotCtx, sid: String) -> String:
	var ns := ctx.station_body(sid) as NpcStation
	return Trade.station_title(ctx.main.state, ns.entry) if ns != null and not ns.entry.is_empty() else "That station"


## The storage items `item` stands for ("ore" = every ore item; empty for an unknown id). GoBuyExec refuses "ore".
func _items_of(item: String) -> Array:
	if item == "ore":
		return Economy.ORE_ITEM.values()
	return [item] if Economy.ITEMS.has(item) else []


static func _no_trader(item: String) -> String:
	return "No trader for %s in this system." % _item_label(item)


static func _item_label(item: String) -> String:
	return "ore" if item == "ore" else Economy.item_name(item)
