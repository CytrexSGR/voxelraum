class_name Exchange
## The trade exchange (docs/plan-sandbox-6-works.md): once that great work stands, he sells and buys at his own dock what the
## stations within `REACH` gates over open lanes sell and buy. Every deal is a deal with those stations (`Market.batch_total`,
## `Market.apply`): the exchange only does the freight, for a fee. Plain data in `GameState.exchange`:
## {"orders": [{"id", "side": "sell"|"buy", "item", "amount": keep above / buy up to, "price": worst he takes, "hist": [[t, cr]]}],
## "seq": last order id, "purse": Cr standing purchases may still spend, "next_t": world time of the next trader call,
## "paid"/"taken": {item: [[t, Cr per unit]]} of the last day, "log": [{"t", "text"}], "call"/"away"/"made": a call or a catch up
## under way}. Functions that act return "" or the reason they did not, and a refusal changes nothing.
##
## No circle pays: an ask is never under `MARGIN` times what any station in reach bids for a unit right now, nor under
## `MARGIN` times what the exchange paid him within a day, and a bid never above what it took within a day divided by `MARGIN`.

const REACH := 3
const FEE := 0.05
const FEE_GATE := 0.015
const MARGIN := 1.04
const MEMORY_S := 86400.0
const MAX_ORDERS := 8
const AMOUNT_MAX := 1000000.0
const PURSE_MAX := 2000000000
## A trader calls this often and does one lot of at most this worth for every standing order.
const CALL_S := 300.0
const CALL_CR := 3000.0
## What that trader keeps of a standing sale on top of the fee, for doing it without him: what his stations make stays
## worth less by order than in a captain's hold (tools/measure_exchange.gd, part metals).
const ORDER_CUT := 0.37
## Most calls settled after a long time away.
const CATCH_UP_MAX := 1000
## A quote is good for this long in world time.
const QUOTE_KEEP_S := 10.0
## What an order brought is told for this long.
const EARNED_S := 3600.0
const LOG_MAX := 40
## A lot is shared out in this many pieces, over this many shelves (more when one has too little).
const CHUNKS := 8
const SHELVES_MAX := 5
## A standing order's lot is small: two shelves and two pieces price it, so that a long catch up stays short.
const ORDER_CHUNKS := 2
const ORDER_SHELVES := 2
## The most stations a standing purchase deals with in one lot: each one costs time in the frame the deal is booked.
const ORDER_PARTS := 3
## What a station keeps back from the exchange, as a share of its target stock. A lot he buys at the dock leaves the last
## quarter; a standing order leaves more, and never takes a shelf under `ORDER_LEAST` units, so that a day of standing
## purchases leaves no shelf empty (tools/measure_exchange.gd, part shortages).
const KEEP := 0.25
const ORDER_KEEP := 0.75
const ORDER_LEAST := 80
## A call away from home is told from this sum on.
const LOUD_CR := 1000
## Time one step of the running game takes.
const STEP_US := 700
const SIDES: Array[String] = ["sell", "buy"]

static var _near_key := ""
static var _near: Array[Dictionary] = []
static var _systems := {}  # "<galaxy>:<system>" -> its stations
static var _quotes := {}   # "<state>|<item>|<buying>|<units>" -> {"t", "result"}
static var _job := {}      # the order a call is working out: {"state", "id", "t", "quote"}


## Whether it stands: nothing of this works without it.
static func stands(state: GameState) -> bool:
	return GreatWorks.has(state, "exchange")


## Every station within reach: [{"entry", "info", "gates", "trades"}].
static func near(state: GameState) -> Array[Dictionary]:
	var key := "%d:%d" % [state.get_instance_id(), floori(state.world_time / QUOTE_KEEP_S)]
	if key == _near_key:
		return _near
	_near_key = key
	_near = []
	var gates := PriceBook.reach(state, state.galaxy.home_id, REACH)
	for sys: int in gates:
		var info := state.galaxy.get_system(sys)
		for entry: Dictionary in _stations_of(state, sys):
			var trades := Market.trades(entry, state)
			if not trades.is_empty():
				_near.append({"entry": entry, "info": info, "gates": gates[sys] as int, "trades": trades})
	return _near


static func _stations_of(state: GameState, sys: int) -> Array:
	var at := "%d:%d" % [state.galaxy.get_instance_id(), sys]
	if not _systems.has(at):
		_systems[at] = SystemContent.describe(state.galaxy.get_system(sys), state.galaxy).stations
	return _systems[at] as Array


## Reads one system in reach that has not been read yet, so that the first list costs no long frame; true when none was left.
static func _warm(state: GameState) -> bool:
	for sys: int in PriceBook.reach(state, state.galaxy.home_id, REACH):
		if not _systems.has("%d:%d" % [state.galaxy.get_instance_id(), sys]):
			_stations_of(state, sys)
			return false
	return true


## Whether a station takes part: it lives and does not refuse him.
static func usable(state: GameState, entry: Dictionary) -> bool:
	return Trade.refusal(state, entry) == "" \
			and (state.destroyed_npc.get(entry.get("id", ""), -1.0) as float) <= state.world_time


## The goods the stations in reach deal in, in the order of the market.
static func goods(state: GameState) -> Array[String]:
	var seen := {}
	for row in near(state):
		if usable(state, row["entry"] as Dictionary):
			for item: String in row["trades"]:
				seen[item] = true
	var out: Array[String] = []
	for item in Economy.ITEMS:
		if seen.has(item):
			out.append(item)
	return out


static func fee(gates: int) -> float:
	return FEE + FEE_GATE * float(gates)


## The units of `item` the station has to spare when it keeps `keep` of its target, and `least` units in any case.
static func spare(state: GameState, entry: Dictionary, item: String, keep := KEEP, least := 0) -> int:
	return maxi(floori(Market.stock(state, entry, item) - maxf(keep * Market._target_of(state, entry, item), least) + 0.0001), 0)


# --- quotes ------------------------------------------------------------------------------------------

## A lot being priced, in small steps: first every station is looked at, then the lot is shared out piece by piece to
## whichever takes the next piece best.
class Quote extends RefCounted:
	var state: GameState
	var item: String
	var asked: int
	var buying: bool
	## Worst price a unit he takes on the whole lot (0 = any) and the most the lot may be worth.
	var limit := 0.0
	var budget := INF
	## Share kept on top of the fee.
	var extra := 0.0
	## Share of its target stock a station holds back, and the units it holds back in any case.
	var keep := KEEP
	var least := 0
	var done := false
	var result := {}

	var _near: Array[Dictionary]
	var _at := 0
	var _shelves := {}
	var _rows: Array[Dictionary] = []
	var _cap := INF     # a unit is bid at most this
	var _floor := 0.0   # a unit is asked at least this
	var _best_bid := 0.0
	var _stock := 0
	var _want := 0
	var _chunk := 0
	var _units := 0
	var _raw := 0.0

	func _init(gs: GameState, what: String, units: int, purchase: bool, stations: Array[Dictionary] = []) -> void:
		state = gs
		item = what
		asked = units
		buying = purchase
		_near = stations if not stations.is_empty() else Exchange.near(gs)

	## One small piece of work; true when the result is there.
	func step() -> bool:
		if done:
			return true
		if _at < _near.size():
			_look(_near[_at])
			_at += 1
			if _at == _near.size():
				_pick()
		elif _near.is_empty():
			_pick()
		else:
			_share()
		return done

	func _look(row: Dictionary) -> void:
		var entry := row["entry"] as Dictionary
		if not (row["trades"] as PackedStringArray).has(item) or not Exchange.usable(state, entry):
			return
		var info := row["info"] as SystemInfo
		var cut := Exchange.fee(row["gates"] as int) + extra
		var mid := Market.mid_price(state, entry, info, item)
		var bid := Market._sell_f(state, entry, mid, item) * (1.0 - cut)
		_best_bid = maxf(_best_bid, bid)
		var stock := Exchange.spare(state, entry, item, keep, least) if buying else 0
		if buying and stock < 1:
			return
		var unit := Market._buy_f(state, entry, mid, item) * (1.0 + cut) if buying else bid
		# All stations of a system share a shelf of the economy: the best of them stands for it.
		var shelf := Market._shelf_key(state, entry, item)
		var had := _shelves.get(shelf, {}) as Dictionary
		if had.is_empty() or (unit < (had["unit"] as float) if buying else unit > (had["unit"] as float)):
			_shelves[shelf] = {"entry": entry, "info": info, "gates": row["gates"], "cut": cut, "unit": unit, "stock": stock,
					"units": 0, "value": 0.0, "next": 0.0, "piece": 0}

	func _pick() -> void:
		var all: Array[Dictionary] = []
		for row: Dictionary in _shelves.values():
			all.append(row)
			_stock += row["stock"] as int
		all.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			if (a["unit"] as float) != (b["unit"] as float):
				return (a["unit"] as float) < (b["unit"] as float) if buying else (a["unit"] as float) > (b["unit"] as float)
			return ((a["entry"] as Dictionary)["id"] as String) < ((b["entry"] as Dictionary)["id"] as String))
		var held := 0
		var most := Exchange.SHELVES_MAX if budget == INF else Exchange.ORDER_SHELVES
		for row in all:
			if _rows.size() >= most and (not buying or held >= asked or (budget < INF and _rows.size() >= Exchange.ORDER_PARTS)):
				break
			_rows.append(row)
			held += row["stock"] as int
		if _rows.is_empty():
			_finish()
			return
		_want = mini(asked, held) if buying else asked
		if buying:
			_floor = Exchange.floor_ask(state, item, _best_bid)
		else:
			_cap = Exchange.sale_cap(state, item)
		if budget < INF:  # no more pieces than the budget can hold
			var first := maxf(_rows[0]["unit"] as float, _floor) if buying else minf(_rows[0]["unit"] as float, _cap)
			_want = mini(_want, floori(budget / maxf(first, 0.01)) if buying else ceili(budget / maxf(first, 0.01)) + 1)
		_chunk = ceili(float(_want) / float(Exchange.CHUNKS if budget == INF else Exchange.ORDER_CHUNKS))
		if _want < 1:
			_finish()

	## Prices one shelf's next piece; with all of them known, the best one gets it.
	func _share() -> void:
		var left := _want - _units
		var best: Dictionary = {}
		for row in _rows:
			var piece := mini(_chunk, left)
			if buying:
				piece = mini(piece, (row["stock"] as int) - (row["units"] as int))
			if piece <= 0:
				continue
			if (row["piece"] as int) != piece:
				var total := Market.batch_total(state, row["entry"] as Dictionary, row["info"] as SystemInfo, item,
						float((row["units"] as int) + piece), buying)
				total *= 1.0 + (row["cut"] as float) if buying else 1.0 - (row["cut"] as float)
				row["next"] = total - (row["value"] as float)
				row["piece"] = piece
				return
			if best.is_empty():
				best = row
				continue
			var mine := (row["next"] as float) / float(piece)
			var theirs := (best["next"] as float) / float(best["piece"] as int)
			if (mine < theirs if buying else mine > theirs):
				best = row
		if best.is_empty():
			_finish()
			return
		var taken := best["piece"] as int
		var units := _units + taken
		var raw := _raw + (best["next"] as float)
		var total := Exchange.guarded(raw, units, buying, _floor if buying else _cap)
		var off := float(total) > budget or (limit > 0.0 and (float(total) / units > limit if buying else float(total) / units < limit))
		if off:  # the whole piece is too much: try what the money left pays for at its price, else half of it
			var left_over := budget - float(Exchange.guarded(_raw, _units, buying, _floor if buying else _cap)) if _units > 0 else budget
			if float(total) <= budget:
				_chunk = floori(taken / 2.0)
			elif _units > 0 and left_over < budget * 0.1:
				_chunk = 0  # nearly all of it is spent
			else:
				_chunk = mini(floori(left_over / ((float(total) - (budget - left_over)) / taken)), taken - 1)
			for row in _rows:
				row["piece"] = 0
			if _chunk < 1:
				_finish()
			return
		_units = units
		_raw = raw
		best["units"] = (best["units"] as int) + taken
		best["value"] = (best["value"] as float) + (best["next"] as float)
		best["piece"] = 0
		if _units >= _want:
			_finish()

	func _finish() -> void:
		var parts: Array[Dictionary] = []
		for row in _rows:
			if (row["units"] as int) > 0:
				parts.append({"id": (row["entry"] as Dictionary)["id"], "entry": row["entry"], "info": row["info"],
						"gates": row["gates"], "units": row["units"], "net": row["value"]})
		parts.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return (a["units"] as int) > (b["units"] as int))
		var total := Exchange.guarded(_raw, _units, buying, _floor if buying else _cap) if _units > 0 else 0
		var why := ""
		if _rows.is_empty():
			why = "No station within reach %s %s" % ["can spare" if buying else "buys", Economy.item_name(item)]
		result = {"item": item, "buying": buying, "asked": asked, "units": _units, "total": total, "stock": _stock, "parts": parts,
				"floor": _floor, "extra": extra, "keep": keep, "least": least, "why": why}
		done = true
		if limit <= 0.0 and budget == INF:
			Exchange._quotes[Exchange._quote_key(state, item, asked, buying)] = {"t": state.world_time, "result": result}


## The lot's price with the exchange's own limits on it. `bound` = the least a unit is asked, or the most it is bid.
static func guarded(raw: float, units: int, buying: bool, bound: float) -> int:
	if buying:
		return ceili(maxf(raw, bound * units) - 0.000001)
	return floori(minf(raw, bound * units) + 0.000001)


## The price of a lot of `units`: {"units" the stations take or hold, "total" Cr for them, "stock" all shelves in reach hold
## (of those looked at), "parts": [{"id", "entry", "gates", "units"}] largest first, "why"}. Changes nothing.
static func quote(state: GameState, item: String, units: float, buying: bool) -> Dictionary:
	var q := Quote.new(state, item, clampi(floori(units), 0, floori(AMOUNT_MAX) * 10), buying)
	while not q.step():
		pass
	return q.result


static func _quote_key(state: GameState, item: String, units: int, buying: bool) -> String:
	return "%d|%s|%s|%d" % [state.get_instance_id(), item, buying, units]


## The price worked out within the last `QUOTE_KEEP_S`, {} when there is none.
static func cached(state: GameState, item: String, units: int, buying: bool) -> Dictionary:
	var row := _quotes.get(_quote_key(state, item, units, buying), {}) as Dictionary
	if row.is_empty() or absf(state.world_time - (row["t"] as float)) > QUOTE_KEEP_S:
		return {}
	return row["result"] as Dictionary


static func _forget(item: String) -> void:
	for key: String in _quotes.keys():
		if key.get_slice("|", 1) == item:
			_quotes.erase(key)


# --- the memory of a day -----------------------------------------------------------------------------

## The most the exchange bids for a unit of `item`, INF when he bought none there within a day. Trading houses keep to it too.
static func sale_cap(state: GameState, item: String) -> float:
	var least := INF
	for row: Array in (state.exchange.get("taken", {}) as Dictionary).get(item, []):
		if state.world_time - (row[0] as float) < MEMORY_S:
			least = minf(least, row[1] as float)
	return least / MARGIN


## The least the exchange asks for a unit of `item`; `best_bid` is the most any station in reach pays him through it now.
static func floor_ask(state: GameState, item: String, best_bid: float) -> float:
	var most := best_bid
	for row: Array in (state.exchange.get("paid", {}) as Dictionary).get(item, []):
		if state.world_time - (row[0] as float) < MEMORY_S:
			most = maxf(most, row[1] as float)
	return most * MARGIN


## Keeps the deal at `price` a unit unless a newer one says more: `higher` = the highest price counts, else the lowest.
## He bought `item` at `price` a unit cheaper than the galaxy sells it: what is paid for it without a shelf stays under that.
static func note_bought(state: GameState, item: String, price: float) -> void:
	_note(state, "taken", item, price, false)
	_forget(item)


static func _note(state: GameState, side: String, item: String, price: float, higher: bool) -> void:
	var all := state.exchange.get(side, {}) as Dictionary
	var now := state.world_time
	var keep: Array = []
	var needed := true
	for row: Array in all.get(item, []):
		var t := row[0] as float
		var p := row[1] as float
		if now - t >= MEMORY_S or (t <= now and (p <= price if higher else p >= price)):
			continue
		keep.append(row)
		needed = needed and not (t >= now and (p >= price if higher else p <= price))
	if needed:
		keep.append([now, price])
	all[item] = keep
	state.exchange[side] = all


# --- deals -------------------------------------------------------------------------------------------

## Sells `units` from the home storage (0 = all of it) or buys them into it. `limit` = the least he takes for a sale, the
## most he pays for a purchase, -1 = the price of now. `out` gets "units" and "cr".
static func trade(state: GameState, home: Station, side: String, item: String, units: float, limit := -1, out := {}) -> String:
	if not stands(state):
		return "No trade exchange stands"
	if home == null or not is_instance_valid(home):
		return "The home station is gone"
	if not SIDES.has(side) or not Economy.ITEMS.has(item):
		return "The exchange does not deal in that"
	var buying := side == "buy"
	var n := floori(units)
	if units == 0.0 and not buying:
		n = floori(home.amount(item) + 0.0001)
	var why := _cannot(state, home, buying, item, n)
	if why != "":
		return why
	var q := cached(state, item, n, buying)
	if q.is_empty() or (q["parts"] as Array).any(func(p: Dictionary) -> bool: return not _holds(state, p, item, buying)):
		q = quote(state, item, n, buying)
	return _commit(state, home, q, limit, out, false)


## Why `n` units cannot change hands whatever they cost.
static func _cannot(state: GameState, home: Station, buying: bool, item: String, n: int) -> String:
	var name := Economy.item_name(item)
	if n < 1:
		return "Say how much to buy" if buying or home.amount(item) >= 1.0 else "No %s in the storage" % name
	if not buying:
		var have := floori(home.amount(item) + 0.0001)
		if have < n:
			return "No %s in the storage" % name if have < 1 else "Only %d %s in the storage" % [have, name]
		return ""
	var room := floori(home.room(item) + 0.0001)
	if room < n:
		return "The home storage is full of %s" % name if room < 1 else "The storage has room for only %d %s" % [room, name]
	return ""


static func _holds(state: GameState, part: Dictionary, item: String, buying: bool, keep := KEEP, least := 0) -> bool:
	var entry := part["entry"] as Dictionary
	return usable(state, entry) and (not buying or spare(state, entry, item, keep, least) >= (part["units"] as int))


## Does the deal of quote `q` at the prices of now. `quiet`: a standing order, told in the call's report instead.
static func _commit(state: GameState, home: Station, q: Dictionary, limit: int, out: Dictionary, quiet: bool) -> String:
	var item := q["item"] as String
	var buying := q["buying"] as bool
	var n := q["units"] as int
	var name := Economy.item_name(item)
	if (q["why"] as String) != "":
		return q["why"] as String
	if n < (q["asked"] as int) and not quiet:
		return "The stations within reach can spare only %d %s" % [q["stock"], name]
	if n < 1:
		return "No station within reach %s %s" % ["can spare" if buying else "buys", name]
	var why := _cannot(state, home, buying, item, n)
	if why != "":
		return why
	var raw := 0.0
	var parts := q["parts"] as Array
	var nets: Array[float] = []
	for p: Dictionary in parts:
		if not _holds(state, p, item, buying, q.get("keep", KEEP) as float, q.get("least", 0) as int):
			return "The price has moved, ask again"
		var entry := p["entry"] as Dictionary
		var cut := fee(p["gates"] as int) + (q.get("extra", 0.0) as float)
		var net := Market.batch_total(state, entry, p["info"] as SystemInfo, item, float(p["units"] as int), buying) \
				* (1.0 + cut if buying else 1.0 - cut)
		nets.append(net)
		raw += net
	var total := guarded(raw, n, buying, floor_ask(state, item, (q["floor"] as float) / MARGIN) if buying else sale_cap(state, item))
	if total < 1:
		return "%s is worth less than 1 Cr, sell more at once" % name
	if limit >= 0 and (total > limit if buying else total < limit):
		return "The price has moved: %d Cr now" % total
	if buying and total > state.credits:
		return "That costs %d Cr and you have %d Cr" % [total, state.credits]
	var cost := 0
	if buying:
		home.storage[item] = home.amount(item) + float(n)
		var basis := state.cost_basis.get(item, {}) as Dictionary
		state.cost_basis[item] = {"units": (basis.get("units", 0.0) as float) + float(n), "cr": (basis.get("cr", 0.0) as float) + float(total)}
		state.credits -= total
	else:
		home.storage[item] = maxf(home.amount(item) - float(n), 0.0)
		cost = roundi(Trade._take_basis(state, item, float(n)))
		state.credits += total
	var paid := 0
	var costed := 0
	var done_units := 0
	for i in parts.size():
		var p := parts[i] as Dictionary
		var entry := p["entry"] as Dictionary
		var units := p["units"] as int
		done_units += units
		# The stations' shares of the lot add up to what he paid or got, whole credits each.
		var share := total - paid if i == parts.size() - 1 else floori(total * nets[i] / raw)
		paid += share
		var part_cost := (cost if i == parts.size() - 1 else roundi(float(cost) * done_units / n)) - costed
		costed += part_cost
		var signed := -float(units) if buying else float(units)
		Market.apply(state, entry, item, signed)
		Trade._log_trade(state, entry, item, signed, share, 0 if buying else share - part_cost)
		var events := Trade.events
		if quiet:
			Trade.events = null  # a call is told once, not station by station
			if not buying and state.counters.has("trade_cr"):
				state.counters["trade_cr"] = (state.counters["trade_cr"] as int) + maxi(share - part_cost, 0)
		Trade._settled(state, entry, item, signed, share)
		Trade.events = events
	_note(state, "taken" if buying else "paid", item, float(total) / n, not buying)
	_forget(item)
	if not quiet:
		var first := Trade.station_title(state, (parts[0] as Dictionary)["entry"] as Dictionary)
		var more := "" if parts.size() == 1 else " and %d more" % (parts.size() - 1)
		_write_log(state, "%s %d %s %s %s%s for %d Cr" % ["Bought" if buying else "Sold", n, name, "from" if buying else "to", first,
				more, total])
	out["units"] = n
	out["cr"] = total
	return ""


static func _write_log(state: GameState, text: String) -> void:
	var rows := state.exchange.get("log", []) as Array
	rows.append({"t": state.world_time, "text": text})
	while rows.size() > LOG_MAX:
		rows.pop_front()
	state.exchange["log"] = rows


## [{"t", "text"}], the oldest first.
static func log_rows(state: GameState) -> Array:
	return state.exchange.get("log", []) as Array


# --- standing orders ---------------------------------------------------------------------------------

## The standing orders, the oldest first.
static func orders(state: GameState) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	out.assign(_stored(state))
	return out


static func _stored(state: GameState) -> Array:
	return state.exchange.get("orders", []) as Array


## The standing order for one side of `item`; a second one for the same replaces it.
static func set_order(state: GameState, side: String, item: String, amount: float, price: int) -> String:
	if not stands(state):
		return "No trade exchange stands"
	if not SIDES.has(side) or not Economy.ITEMS.has(item):
		return "The exchange does not deal in that"
	if not is_finite(amount) or amount < 0.0 or amount > AMOUNT_MAX or price < 0:
		return "An order needs an amount and a price of 0 or more"
	var rows := _stored(state).duplicate()
	var seq := state.exchange.get("seq", 0) as int
	var order := {"side": side, "item": item, "amount": floorf(amount), "price": mini(price, PURSE_MAX)}
	for i in rows.size():
		var old := rows[i] as Dictionary
		if old["side"] == side and old["item"] == item:
			order.merge({"id": old["id"], "hist": old["hist"]})
			rows[i] = order
			state.exchange["orders"] = rows
			return ""
	if rows.size() >= MAX_ORDERS:
		return "There are %d standing orders already, strike one first" % MAX_ORDERS
	order.merge({"id": seq + 1, "hist": []})
	rows.append(order)
	state.exchange["seq"] = seq + 1
	state.exchange["orders"] = rows
	if not state.exchange.has("next_t"):
		state.exchange["next_t"] = state.world_time + CALL_S
	return ""


static func cancel(state: GameState, id: int) -> String:
	var rows := _stored(state)
	for i in rows.size():
		if ((rows[i] as Dictionary)["id"] as int) == id:
			rows.remove_at(i)
			return ""
	return "No such order"


static func purse(state: GameState) -> int:
	return state.exchange.get("purse", 0) as int


## What standing purchases may spend from now on. The money stays with him until it is spent.
static func set_purse(state: GameState, cr: int) -> String:
	if not stands(state):
		return "No trade exchange stands"
	if cr < 0:
		return "A purse holds 0 Cr or more"
	state.exchange["purse"] = mini(cr, PURSE_MAX)
	return ""


## What `order` brought in the last hour (a purchase: what it cost, below zero).
static func earned(state: GameState, order: Dictionary) -> int:
	var sum := 0
	for row: Array in order.get("hist", []):
		if state.world_time - (row[0] as float) < EARNED_S:
			sum += row[1] as int
	return sum


# --- the trader --------------------------------------------------------------------------------------

## Whether a call is under way or due.
static func busy(state: GameState) -> bool:
	return state.exchange.has("call") or (state.exchange.has("next_t") and (state.exchange["next_t"] as float) <= state.world_time)


## Everything that is due, at once. Returns reports [{"text", "level"}].
static func tick(state: GameState, home: Station) -> Array[Dictionary]:
	return step(state, home, -1)


## A piece of what is due: as much as `budget_us` holds (0 = one piece, -1 = all). Every physics frame in the running game;
## many small steps and one long one end the same.
static func step(state: GameState, home: Station, budget_us := STEP_US) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if home == null or not is_instance_valid(home):
		return out
	var h := state.exchange
	if orders(state).is_empty() or not stands(state):
		for key: String in ["next_t", "call", "away", "made", "idle"]:
			h.erase(key)
		return out
	var start := Time.get_ticks_usec()
	var now := state.world_time
	if not h.has("next_t"):
		h["next_t"] = now + CALL_S
	var stations: Array[Dictionary] = []
	while true:
		if not h.has("call"):
			var due := h["next_t"] as float
			if due > now:
				break
			if (h.get("made", 0) as int) >= CATCH_UP_MAX:
				h["next_t"] = now + CALL_S
				_end_call(state, {}, out)
				break
			h["made"] = (h.get("made", 0) as int) + 1
			h["next_t"] = due + CALL_S
			var left: Array = []
			var idle := h.get("idle", []) as Array
			for order: Dictionary in orders(state):
				if not idle.has(order["id"]):
					left.append(order["id"])
			h["call"] = {"t": due, "left": left, "tally": _tally(), "late": due + CALL_S <= now}
		var call := h["call"] as Dictionary
		if not (call["left"] as Array).is_empty():
			if stations.is_empty():  # listed at the time of now: the calls made up use it too
				if budget_us >= 0 and not _warm(state):
					break
				stations = near(state)
			state.world_time = call["t"] as float
			_work(state, home, call, stations)
			state.world_time = now
		if (call["left"] as Array).is_empty():
			h.erase("call")
			_end_call(state, call["tally"] as Dictionary, out)
		# A deal is the longest piece: it gets a frame of its own.
		if budget_us >= 0 and (Time.get_ticks_usec() - start >= budget_us
				or (not _job.is_empty() and (_job["quote"] as Quote).done)):
			break
	return out


static func _tally() -> Dictionary:
	return {"sold": {}, "bought": {}, "in": 0, "out": 0}


## One piece of the order the call is at.
static func _work(state: GameState, home: Station, call: Dictionary, stations: Array[Dictionary]) -> void:
	var left := call["left"] as Array
	var id := left[0] as int
	var order: Dictionary = {}
	for row: Dictionary in orders(state):
		if (row["id"] as int) == id:
			order = row
	if order.is_empty():
		left.pop_front()
		return
	if _job.get("state", 0) != state.get_instance_id() or _job.get("id", 0) != id or _job.get("t", 0.0) != state.world_time:
		var q := _order_quote(state, home, order, stations)
		if q == null:
			_rest(state, call, id)
			left.pop_front()
			return
		_job = {"state": state.get_instance_id(), "id": id, "t": state.world_time, "quote": q}
	var job := _job["quote"] as Quote
	if not job.done:
		job.step()
		return
	_job = {}
	left.pop_front()
	var result := job.result
	var out := {}
	if (result["units"] as int) < 1 or _commit(state, home, result, -1, out, true) != "":
		_rest(state, call, id)
		return
	var item := order["item"] as String
	var buying := (order["side"] as String) == "buy"
	var cr := out["cr"] as int
	var tally := call["tally"] as Dictionary
	var side := tally["bought" if buying else "sold"] as Dictionary
	side[item] = (side.get(item, 0) as int) + (out["units"] as int)
	tally["out" if buying else "in"] = (tally["out" if buying else "in"] as int) + cr
	if buying:
		state.exchange["purse"] = maxi(purse(state) - cr, 0)
	var hist := (order["hist"] as Array).filter(func(r: Array) -> bool: return state.world_time - (r[0] as float) < EARNED_S)
	hist.append([state.world_time, -cr if buying else cr])
	order["hist"] = hist


## An order that does nothing in a call made up does nothing in the later ones either: no shelf fills in between.
static func _rest(state: GameState, call: Dictionary, id: int) -> void:
	if not call.get("late", false) as bool:
		return  # the last call due, or one in its own time
	var idle := state.exchange.get("idle", []) as Array
	idle.append(id)
	state.exchange["idle"] = idle


## The lot a call would do for `order` now, null when there is nothing to do.
static func _order_quote(state: GameState, home: Station, order: Dictionary, stations: Array[Dictionary]) -> Quote:
	var item := order["item"] as String
	var buying := (order["side"] as String) == "buy"
	var price := order["price"] as int
	var have := home.amount(item)
	var units := 0
	var budget := CALL_CR
	if buying:
		units = floori(minf((order["amount"] as float) - have, home.room(item)) + 0.0001)
		budget = minf(budget, float(mini(purse(state), state.credits)))
		if price < 1:
			return null
	else:
		units = floori(have - (order["amount"] as float) + 0.0001)
	if units < 1 or budget < 1.0:
		return null
	var q := Quote.new(state, item, units, buying, stations)
	q.limit = float(price)
	q.budget = budget
	q.extra = 0.0 if buying else ORDER_CUT
	q.keep = ORDER_KEEP
	q.least = ORDER_LEAST
	return q


## The call is over: its deals go to the log and the report; calls made up after an absence are told as one.
static func _end_call(state: GameState, tally: Dictionary, out: Array[Dictionary]) -> void:
	var h := state.exchange
	var more := (h.get("next_t", 0.0) as float) <= state.world_time
	var away := h.get("away", {}) as Dictionary
	if not tally.is_empty():
		var line := _line(tally)
		if line != "":
			_write_log(state, "A trader " + line)
		if more or not away.is_empty():
			if away.is_empty():
				away = _tally()
			for side: String in ["sold", "bought"]:
				for item: String in tally[side]:
					(away[side] as Dictionary)[item] = ((away[side] as Dictionary).get(item, 0) as int) + (tally[side][item] as int)
			for key: String in ["in", "out"]:
				away[key] = (away[key] as int) + (tally[key] as int)
			h["away"] = away
	if more:
		return
	var told := away if not away.is_empty() else tally
	h.erase("away")
	h.erase("made")
	h.erase("idle")
	if told.is_empty() or _line(told) == "":
		return
	if state.current_system != state.galaxy.home_id and (told["in"] as int) + (told["out"] as int) <= LOUD_CR:
		return
	var lead := "While you were away the exchange " if not away.is_empty() else "The exchange "
	out.append({"text": lead + _line(told), "level": WorldEvents.Level.INFO})


## "sold 200 Steel for 2800 Cr and bought 30 Electronics for 9000 Cr", "" when nothing changed hands.
static func _line(tally: Dictionary) -> String:
	var parts: Array[String] = []
	for side: Array in [["sold", "in"], ["bought", "out"]]:
		var goods_done: Array[String] = []
		for item: String in tally[side[0]]:
			goods_done.append("%d %s" % [tally[side[0]][item] as int, Economy.item_name(item)])
		if not goods_done.is_empty():
			parts.append("%s %s for %d Cr" % [side[0], ", ".join(goods_done), tally[side[1]] as int])
	return " and ".join(parts)


# --- the save ----------------------------------------------------------------------------------------

## A saved value made safe: whatever does not fit is left out.
static func loaded(v: Variant) -> Dictionary:
	var out := {}
	if not v is Dictionary:
		return out
	var d := v as Dictionary
	var rows: Array = []
	var seq := 0
	for raw: Variant in _list(d.get("orders")):
		if not raw is Dictionary or rows.size() >= MAX_ORDERS:
			continue
		var o := raw as Dictionary
		var side: Variant = o.get("side")
		var item: Variant = o.get("item")
		if not side is String or not item is String or not SIDES.has(side as String) or not Economy.ITEMS.has(item as String) \
				or _number(o.get("id")) < 1.0 or _number(o.get("amount")) < 0.0 or _number(o.get("price")) < 0.0:
			continue
		var id := int(_number(o["id"]))
		var hist: Array = []
		for pair: Variant in _list(o.get("hist")):
			var p := _list(pair)
			if p.size() == 2 and (p[0] is float or p[0] is int) and (p[1] is float or p[1] is int):
				hist.append([_number(p[0]), int(p[1] as float)])
		rows.append({"id": id, "side": side, "item": item, "amount": _number(o["amount"]), "price": int(_number(o["price"])), "hist": hist})
		seq = maxi(seq, id)
	if not rows.is_empty():
		out["orders"] = rows
	seq = maxi(seq, int(_number(d.get("seq"), 0.0)))
	if seq > 0:
		out["seq"] = seq
	if _number(d.get("purse")) > 0.0:
		out["purse"] = mini(int(_number(d["purse"])), PURSE_MAX)
	for key: String in ["next_t", "made"]:
		if _number(d.get(key)) >= 0.0:
			out[key] = int(_number(d[key])) if key == "made" else _number(d[key])
	for key: String in ["paid", "taken"]:
		var all := d.get(key) as Dictionary if d.get(key) is Dictionary else {}
		var kept := {}
		for item: Variant in all:
			var pairs: Array = []
			for pair: Variant in _list(all[item]):
				var p := _list(pair)
				if p.size() == 2 and _number(p[0]) >= 0.0 and _number(p[1]) >= 0.0:
					pairs.append([_number(p[0]), _number(p[1])])
			if item is String and not pairs.is_empty():
				kept[item] = pairs
		if not kept.is_empty():
			out[key] = kept
	var lines: Array = []
	for raw: Variant in _list(d.get("log")):
		if raw is Dictionary and _number((raw as Dictionary).get("t")) >= 0.0 and (raw as Dictionary).get("text") is String:
			lines.append({"t": _number((raw as Dictionary)["t"]), "text": (raw as Dictionary)["text"]})
	if not lines.is_empty():
		out["log"] = lines.slice(maxi(lines.size() - LOG_MAX, 0))
	if d.get("away") is Dictionary:
		out["away"] = _loaded_tally(d["away"] as Dictionary)
	if d.get("call") is Dictionary:
		var call := d["call"] as Dictionary
		if _number(call.get("t")) >= 0.0:
			var left: Array = []
			for id: Variant in _list(call.get("left")):
				if _number(id) >= 1.0:
					left.append(int(_number(id)))
			var tally: Variant = call.get("tally")
			out["call"] = {"t": _number(call["t"]), "left": left,
					"tally": _loaded_tally(tally as Dictionary) if tally is Dictionary else _tally()}
	return out


static func _loaded_tally(d: Dictionary) -> Dictionary:
	var out := _tally()
	for side: String in ["sold", "bought"]:
		var all := d.get(side) as Dictionary if d.get(side) is Dictionary else {}
		for item: Variant in all:
			if item is String and Economy.ITEMS.has(item as String) and _number(all[item]) > 0.0:
				(out[side] as Dictionary)[item] = int(_number(all[item]))
	for key: String in ["in", "out"]:
		out[key] = int(_number(d.get(key), 0.0))
	return out


static func _list(v: Variant) -> Array:
	return v as Array if v is Array else []


## `v` as a number of 0 or more, `none` when it is none.
static func _number(v: Variant, none := -1.0) -> float:
	if not (v is float or v is int):
		return none
	var n := v as float
	return n if is_finite(n) and n >= 0.0 else none
