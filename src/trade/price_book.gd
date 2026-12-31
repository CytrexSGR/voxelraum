class_name PriceBook
extends RefCounted
## What the player knows about prices elsewhere, as answers (docs/plan-sandbox-2.md, step 1): where does a good sell best,
## where is it cheapest, which run pays most from here. Reads only the stored records (`GameState.price_seen` through
## `EconView`), never live prices of a place he is not at: every number has an age. Pure functions; nothing is written
## except what `EconView.station` records for a place he is at.
##
## A stored price is the price of the first unit. Selling a load pushes it down along the market's own curve
## (`Market.shelf_factor`: response to stock and shortage), so `sale_total` and `purchase_total` estimate a whole load
## as the stored price times the ratio of that factor along the way to the factor at the stored stock. Standing, war,
## ring and discounts are in the stored price; what a site makes and eats, and what a hub takes off his hands before its
## price moves, are in the record.

## A run is not offered below this profit.
const MIN_PROFIT := 50
## Seconds of a run besides flying from gate to gate: docking, trading, the way to the first and from the last gate.
const RUN_BASE_S := 75.0
## Seconds per gate on the way (flight between two gates plus the gate charge and tunnel), for `per_min`.
const RUN_GATE_S := 60.0
## Parts of a load `profit_bound` counts on their own.
const BOUND_PARTS := 4


## Gates from system `from` to every system over open lanes: system id -> gates.
static func reach(state: GameState, from: int, max_gates := 99) -> Dictionary:
	var dist := {from: 0}
	var queue: Array[int] = [from]
	var head := 0
	while head < queue.size():
		var u := queue[head]
		head += 1
		var d := dist[u] as int
		if d >= max_gates:
			continue
		for l in state.galaxy.lanes_for(u, state):
			if not state.galaxy.lane_open(l, state):
				continue
			var v := state.galaxy.other_end(l, u)
			if not dist.has(v):
				dist[v] = d + 1
				queue.append(v)
	return dist


## Every station with a stored price record: [{"id", "system", "system_name", "title", "age_s", "live", "rows", "makes",
## "needs"}], by id. A station whose owner refuses the player (Trade.refusal) is left out: he could not sell there.
static func stations(view: EconView, owner_id: String) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if view == null or not view.enabled():
		return out
	var st := view.state
	var ids: Array = st.price_seen.keys()
	ids.sort()
	for sid: String in ids:
		var row := _station(view, owner_id, sid)
		if not row.is_empty():
			out.append(row)
	return out


## One entry of `stations`, {} when it is left out.
static func _station(view: EconView, owner_id: String, sid: String) -> Dictionary:
	var st := view.state
	var entry := Trade.entry_of(st, sid)
	if entry.is_empty() or Trade.refusal(st, entry) != "":
		return {}
	var v := view.station(owner_id, sid)
	if not (v["known"] as bool):
		return {}
	var sys := Trade.system_of(sid)
	return {"id": sid, "system": sys, "system_name": st.galaxy.get_system(sys).name, "title": Trade.station_title(st, entry),
		"age_s": v["age_s"], "live": v["live"], "rows": v["rows"], "makes": v["makes"], "needs": v["needs"]}


## Where `item` sells best, dearest first: rows {"station", "title", "system", "system_name", "gates" (-1 = no open way),
## "price", "unit" (that price unrounded), "stock", "target", "kind" (`shelf_kind`), "room" (`Market.export_room`),
## "state", "age_s"}. `from` is the system the gates are counted from, `skip` a station id to leave out.
static func best_sales(view: EconView, owner_id: String, item: String, from: int, limit := 5, skip := "") -> Array[Dictionary]:
	var out := _offers(stations(view, owner_id), item, "sell", reach(view.state, from) if view != null and view.state != null else {}, skip)
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if (a["price"] as int) != (b["price"] as int):
			return (a["price"] as int) > (b["price"] as int)
		return _nearer(a, b))
	return out.slice(0, limit)


## Where `item` is cheapest to buy, cheapest first; only places that had stock. Rows as in `best_sales`.
static func best_buys(view: EconView, owner_id: String, item: String, from: int, limit := 5, skip := "") -> Array[Dictionary]:
	var out := _offers(stations(view, owner_id), item, "buy", reach(view.state, from) if view != null and view.state != null else {}, skip)
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if (a["price"] as int) != (b["price"] as int):
			return (a["price"] as int) < (b["price"] as int)
		return _nearer(a, b))
	return out.slice(0, limit)


static func _nearer(a: Dictionary, b: Dictionary) -> bool:
	var ga := a["gates"] as int
	var gb := b["gates"] as int
	if ga != gb:
		return gb < 0 or (ga >= 0 and ga < gb)
	return (a["station"] as String) < (b["station"] as String)


static func _offers(known: Array[Dictionary], item: String, side: String, gates: Dictionary, skip: String) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for s in known:
		if s["id"] == skip:
			continue
		for r: Dictionary in s["rows"] as Array:
			if r["item"] != item or (side == "buy" and (r["stock"] as float) < 1.0):
				continue
			out.append({"station": s["id"], "title": s["title"], "system": s["system"], "system_name": s["system_name"],
				"gates": gates.get(s["system"], -1), "price": r[side], "unit": unit_price(r, side), "stock": r["stock"],
				"target": r["target"], "room": r.get("room", 0.0),
				"kind": shelf_kind(item, s["makes"] as Array, s["needs"] as Array), "state": r["state"], "age_s": s["age_s"]})
	return out


## What the shelf of `item` is at a station that makes `makes` and eats `needs` (`Market.SHELF_*`).
static func shelf_kind(item: String, makes: Array, needs: Array) -> int:
	if Tuning.g().econ_legacy_price_items.has(item):
		return Market.SHELF_PLAIN
	if makes.has(item):
		return Market.SHELF_MADE
	return Market.SHELF_EATEN if needs.has(item) else Market.SHELF_PLAIN


## The unrounded first price of a record's row, "buy" or "sell".
static func unit_price(row: Dictionary, side: String) -> float:
	return row.get("ask" if side == "buy" else "bid", row[side]) as float


## Credits for selling `units` at a shelf whose first unit pays `price` at `stock`: the price falls as the shelf fills.
## `target`, `kind` and `room` as the record has them. An estimate; the station prices the load itself.
static func sale_total(price: float, stock: float, units: float, target: float, kind: int, room := 0.0) -> int:
	return floori(_curve(price, stock, units, 1.0, target, kind, room))


## Credits for buying `units` from a shelf of `stock` whose first unit costs `price`: the price climbs as it empties.
static func purchase_total(price: float, stock: float, units: float, target: float, kind: int) -> int:
	return ceili(_curve(price, stock, minf(units, stock), -1.0, target, kind))


## The price of the first unit once the shelf has moved from `stock` to `now`.
static func price_after(price: float, stock: float, now: float, target: float, kind: int) -> float:
	return price * Market.shelf_factor(kind, target, now) / Market.shelf_factor(kind, target, stock)


## No load of at most `most` units earns more than this, bought where the first one costs `ask` and sold where it pays
## `bid` (stock, target, kind and export room of both shelves as for the totals): every further unit earns less than the
## one before (the price climbs here and falls there), so each part of the load is counted at what its first unit earns.
## A few factors instead of whole curves: searches leave out with it what cannot win.
static func profit_bound(ask: float, stock: float, target: float, kind: int, bid: float, to_stock: float, to_target: float,
		to_kind: int, room: float, most: float) -> float:
	var pay := ask / Market.shelf_factor(kind, target, stock)
	var earn := bid / Market.shelf_factor(to_kind, to_target, to_stock)
	var part := most / float(BOUND_PARTS)
	var gain := 0.0
	for k in BOUND_PARTS:
		var at := float(k) * part
		var unit := earn * Market.shelf_factor(to_kind, to_target, to_stock + maxf(at - room, 0.0)) \
				- pay * Market.shelf_factor(kind, target, maxf(stock - at, 0.0))
		if unit <= 0.0:
			break
		gain += unit * part
	return gain * 1.02 + 5.0


## The slices of `Market.batch_total`, each priced by the stored price moved to its own stock. The first `room` units
## sold do not move it.
static func _curve(price: float, stock: float, units: float, way: float, target: float, kind: int, room := 0.0) -> float:
	if units <= 0.0:
		return 0.0
	var slices := clampi(ceili(units), 1, 16)
	var w := units / float(slices)
	var per := price / Market.shelf_factor(kind, target, stock)
	var total := 0.0
	for k in slices:
		var at := maxf(stock + way * maxf((float(k) + 0.5) * w - room, 0.0), 0.0)
		total += per * Market.shelf_factor(kind, target, at) * w
	return total


## Changes with every new or newer price record and with what decides which stations and ways count.
static func signature(state: GameState) -> String:
	var times := 0.0
	for sid: String in state.price_seen:
		times += (state.price_seen[sid] as Dictionary)["t"] as float
	return "%d|%.1f|%d|%d|%d|%d|%d|%d" % [state.price_seen.size(), times, state.visited.size(), state.current_system,
		state.repaired_links.size(), state.rep("shipwrights") * 1000000 + state.rep("cranefolk") * 1000 + state.rep("salvagers"),
		hash(Galaxy.own_lanes(state)), state.get_instance_id()]


## The runs that pay most per minute from system `from`, best first: buy one good at a known place, carry it, sell it at
## another. {"item", "units", "buy_station", "buy_title", "buy_system", "buy_system_name", "buy_price", "sell_station",
## "sell_title", "sell_system", "sell_system_name", "sell_price", "cost", "revenue", "profit", "gates" (the whole way
## from here), "minutes", "per_min", "age_s" (of the older record)}. `room` = free hold units, `credits` = his purse.
## One row per good and selling system, so the list shows different ideas and not one idea six times. `only` = one good.
## `shown` (system id -> bool), when given, leaves out runs that start or end in a system it refuses.
static func runs(view: EconView, owner_id: String, from: int, room: float, credits: int, limit := 6, only := "",
		shown := Callable()) -> Array[Dictionary]:
	if view == null or not view.enabled() or room < 1.0 or credits < 1:
		return [] as Array[Dictionary]
	var search := RunSearch.new(view, owner_id, from, room, credits, limit)
	search.only = only
	search.shown = shown
	while not search.step(1_000_000):
		pass
	return search.results()


## The search behind `runs`, in pieces: `step` does about `budget_us` of it (always at least one piece) and is true once
## the search is done. It reads the price records, sorts the offers per good by the most any run from there could pay and
## compares purchases with sales, the most promising first, until nothing left could enter the `limit` best.
class RunSearch:
	## Expected time of a piece (us): it is not begun when less than this is left of a step.
	const REACH_US := 450
	const STATION_US := 200
	const ITEM_US := 300
	const PAIR_US := 150
	const RUN_US := 400

	var view: EconView
	var owner_id := ""
	var from := 0
	var room := 0.0
	var credits := 0
	var limit := 6
	var only := ""
	var shown := Callable()
	## The price records read (`PriceBook.stations`) and the gates from `from`: system id -> gates.
	var known: Array[Dictionary] = []
	var here := {}
	## Buying system -> gates from it, for the systems a run was compared for.
	var from_buy := {}
	var _ids: Array = []
	var _goods: Array[Dictionary] = []
	## "<item>|<selling system>" -> the best run of them.
	var _best := {}
	var _least := 0.0
	var _id_at := -1
	var _item_at := 0
	var _good_at := 0
	var _buy_at := 0
	var _sale_at := 0
	var _deadline := 0
	var _did := false
	## The sales of the good being read, and the pair whose run is still to be worked out: pieces of their own.
	var _sales: Array[Dictionary] = []
	var _due: Array = []

	## `gates` = `PriceBook.reach` from `from`, when the caller has it.
	func _init(v: EconView, owner: String, start: int, hold: float, purse: int, most := 6, gates := {}) -> void:
		view = v
		owner_id = owner
		from = start
		room = hold
		credits = purse
		limit = most
		here = gates

	func step(budget_us: int) -> bool:
		_deadline = Time.get_ticks_usec() + budget_us
		_did = false
		return _read() and _sort_goods() and _compare()

	## Whether a piece of `us` may still be begun in this step; the first one always.
	func _fits(us: int) -> bool:
		if _did and Time.get_ticks_usec() + us > _deadline:
			return false
		_did = true
		return true

	func _read() -> bool:
		if _id_at < 0:
			if view == null or not view.enabled():
				return true
			if here.is_empty():
				if not _fits(REACH_US):
					return false
				here = PriceBook.reach(view.state, from)
			_ids = view.state.price_seen.keys()
			_ids.sort()
			_id_at = 0
		while _id_at < _ids.size():
			if not _fits(STATION_US):
				return false
			var row := PriceBook._station(view, owner_id, _ids[_id_at] as String)
			if not row.is_empty():
				known.append(row)
			_id_at += 1
		return true

	func _sort_goods() -> bool:
		if room < 1.0 or credits < 1:
			return true
		while _item_at < Economy.ITEMS.size():
			var item := Economy.ITEMS[_item_at] as String
			if only == "" or only == item:
				if _sales.is_empty():
					if not _fits(ITEM_US):
						return false
					_read_sales(item)
				if not _sales.is_empty():
					if not _fits(ITEM_US):
						return false
					_add_good(item)
			_sales = []
			_item_at += 1
		return true

	func _read_sales(item: String) -> void:
		for s in PriceBook._offers(known, item, "sell", here, ""):
			if (s["gates"] as int) >= 0 and _allowed(s["system"] as int):
				_sales.append(s)

	## The purchases of `item` set against the sales read before.
	func _add_good(item: String) -> void:
		var sales := _sales
		var top := 0.0
		for s in sales:
			top = maxf(top, s["unit"] as float)
		var buys: Array[Dictionary] = []
		for b in PriceBook._offers(known, item, "buy", here, ""):
			var price := b["unit"] as float
			if (b["gates"] as int) < 0 or price >= top or not _allowed(b["system"] as int):
				continue
			# No load is larger than this, and no unit earns more than the two first prices lie apart.
			var most := minf(maxf(floorf(minf(room, b["stock"] as float)), 1.0), floorf(float(credits) / maxf(price, 0.01)))
			b["most"] = most
			b["bound"] = (top - price) * most / PriceBook._minutes((b["gates"] as int) + 1)
			b["order"] = buys.size()
			b["memo"] = {}
			buys.append(b)
		if buys.is_empty():
			return
		# Dearest sale first: the pair loop stops at the first one too cheap to matter. "at" keeps the order by station.
		for i in sales.size():
			sales[i]["at"] = i
		sales.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return (a["unit"] as float) > (b["unit"] as float))
		buys.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return (a["bound"] as float) > (b["bound"] as float))
		_goods.append({"buys": buys, "sales": sales, "item": item, "bound": buys[0]["bound"], "order": Economy.ITEMS.find(item)})
		_goods.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return (a["bound"] as float) > (b["bound"] as float))

	func _allowed(system: int) -> bool:
		return not shown.is_valid() or (shown.call(system) as bool)

	func _compare() -> bool:
		if not _work_out():
			return false
		while _good_at < _goods.size():
			var good := _goods[_good_at]
			if (good["bound"] as float) < _least:
				break
			var buys := good["buys"] as Array[Dictionary]
			var sales := good["sales"] as Array[Dictionary]
			while _buy_at < buys.size():
				var b := buys[_buy_at]
				if (b["bound"] as float) < _least:
					break
				var bs := b["system"] as int
				if not from_buy.has(bs):
					if not _fits(REACH_US):
						return false
					from_buy[bs] = PriceBook.reach(view.state, bs)
				var legs := from_buy[bs] as Dictionary
				while _sale_at < sales.size():
					if not _fits(PAIR_US):
						return false
					var s := sales[_sale_at]
					_sale_at += 1
					var apart := (s["unit"] as float) - (b["unit"] as float)
					# No sale after this one pays more, and none is nearer than the purchase.
					if apart <= 0.0 or apart * (b["most"] as float) / PriceBook._minutes(b["gates"] as int) < _least:
						break
					var hop := legs.get(s["system"], -1) as int
					if s["system"] == bs or hop < 0:
						continue
					var gates := (b["gates"] as int) + hop
					var minutes := PriceBook._minutes(gates)
					if apart * (b["most"] as float) / minutes < _least:
						continue
					# What the curves leave of it: too little to list, or to beat the run kept for this good and system.
					var bound := PriceBook.profit_bound(b["unit"] as float, b["stock"] as float, b["target"] as float,
							b["kind"] as int, s["unit"] as float, s["stock"] as float, s["target"] as float, s["kind"] as int,
							s["room"] as float, b["most"] as float)
					var kept := _best.get("%s|%d" % [good["item"], s["system"]], {}) as Dictionary
					if bound < float(PriceBook.MIN_PROFIT) or bound / minutes < maxf(_least, kept.get("per_min", 0.0) as float):
						continue
					_due = [good, b, s, gates]
					if not _work_out():
						return false
				_sale_at = 0
				_buy_at += 1
			_sale_at = 0
			_buy_at = 0
			_good_at += 1
		_good_at = _goods.size()
		return true

	## The run of the pair found last, false when this step has no time left for it.
	func _work_out() -> bool:
		if _due.is_empty():
			return true
		if not _fits(RUN_US):
			return false
		var s := _due[2] as Dictionary
		_keep(_due[0] as Dictionary, _due[1] as Dictionary, s, _due[3] as int, s["at"] as int)
		_due = []
		return true

	## Works the run out and keeps it when it is the best of its good and selling system. Of two equal ones the one
	## with the earlier purchase, then the earlier sale (by station id) stays.
	func _keep(good: Dictionary, b: Dictionary, s: Dictionary, gates: int, at: int) -> void:
		var item := good["item"] as String
		var r := PriceBook._run(item, b, s, gates, room, credits, b["memo"] as Dictionary)
		if r.is_empty():
			return
		r["order"] = [good["order"], b["order"], at]
		var key := "%s|%d" % [item, s["system"]]
		var old := _best.get(key, {}) as Dictionary
		if old.is_empty() or (r["per_min"] as float) > (old["per_min"] as float) \
				or ((r["per_min"] as float) == (old["per_min"] as float) and (r["order"] as Array) < (old["order"] as Array)):
			_best[key] = r
			_least = _floor_of()

	## The least a run must pay a minute to be among the `limit` best.
	func _floor_of() -> float:
		if _best.size() < limit or limit < 1:
			return 0.0
		var all := PackedFloat64Array()
		for k: String in _best:
			all.append((_best[k] as Dictionary)["per_min"] as float)
		all.sort()
		return all[all.size() - limit]

	## The runs as `PriceBook.runs` answers them, once `step` is true.
	func results() -> Array[Dictionary]:
		var out: Array[Dictionary] = []
		for k: String in _best:
			var r := (_best[k] as Dictionary).duplicate()
			r.erase("order")
			out.append(r)
		out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			if (a["per_min"] as float) != (b["per_min"] as float):
				return (a["per_min"] as float) > (b["per_min"] as float)
			return "%s%s" % [a["item"], a["sell_station"]] < "%s%s" % [b["item"], b["sell_station"]])
		return out.slice(0, limit)


## `runs` for a view that must not stall: it asks with what the answer hangs on and steps the search frame by frame.
## The last answer stays until the next one is ready.
class RunFeed:
	## Time of one step (us).
	const STEP_US := 3000

	## The last finished answer.
	var rows: Array[Dictionary] = []
	## False until there is an answer for the place asked about.
	var ready := false
	var _place := ""
	var _key := ""
	var _search: RunSearch
	## The search that follows the running one.
	var _next: RunSearch

	## Whether `ask` would take a new search.
	func wants(place: String, key: String) -> bool:
		return place != _place or key != _key

	## `place` = what makes the last answer wrong to show (another system, another good): a change drops it at once.
	## `key` = what else the answer hangs on: the running search is finished first, then the newest one asked for, so
	## that a purse which changes all the time cannot keep every search from ending.
	func ask(place: String, key: String, search: RunSearch) -> void:
		if not wants(place, key):
			return
		if place != _place:
			rows = []
			ready = false
			_search = null
		_place = place
		_key = key
		if _search == null:
			_search = search
			_next = null
		else:
			_next = search

	## One step of the running search; true when `rows` got a new answer.
	func step(budget_us := STEP_US) -> bool:
		if _search == null or not _search.step(budget_us):
			return false
		rows = _search.results()
		ready = true
		_search = _next
		_next = null
		return true

	func busy() -> bool:
		return _search != null


static func _minutes(gates: int) -> float:
	return (RUN_BASE_S + RUN_GATE_S * float(gates)) / 60.0


## The largest load of at most `most` units that `credits` pay for.
static func _affordable(b: Dictionary, most: float, credits: int) -> float:
	var price := b["unit"] as float
	var stock := b["stock"] as float
	var target := b["target"] as float
	var kind := b["kind"] as int
	if purchase_total(price, stock, most, target, kind) <= credits:
		return most
	var low := 0
	var high := mini(int(most), floori(float(credits) / maxf(price, 0.01)))
	while low < high:
		var mid := ceili(float(low + high) / 2.0)
		if purchase_total(price, stock, float(mid), target, kind) <= credits:
			low = mid
		else:
			high = mid - 1
	return float(low)


## The load of one run that earns most: more units push both prices, so the best load can be smaller than the hold.
## `memo` keeps what depends on the purchase alone, for one `room` and `credits`.
static func _run(item: String, b: Dictionary, s: Dictionary, gates: int, room: float, credits: int, memo := {}) -> Dictionary:
	if not memo.has("most"):
		var whole := maxf(floorf(minf(room, b["stock"] as float)), 1.0)
		memo["most"] = _affordable(b, whole, credits)
	var most := memo["most"] as float
	if most < 1.0:
		return {}
	var pick := 0.0
	var profit := 0
	var cost := 0
	var revenue := 0
	var last := 0.0
	for k in range(1, 9):
		var u := maxf(floorf(most * float(k) / 8.0), 1.0)
		if u == last:
			continue
		last = u
		if not memo.has(u):
			memo[u] = purchase_total(b["unit"] as float, b["stock"] as float, u, b["target"] as float, b["kind"] as int)
		var c := memo[u] as int
		var v := sale_total(s["unit"] as float, s["stock"] as float, u, s["target"] as float, s["kind"] as int,
				s["room"] as float)
		if v - c > profit:
			pick = u
			profit = v - c
			cost = c
			revenue = v
	if profit < MIN_PROFIT:
		return {}
	var minutes := _minutes(gates)
	return {"item": item, "units": pick, "buy_station": b["station"], "buy_title": b["title"], "buy_system": b["system"],
		"buy_system_name": b["system_name"], "buy_price": b["price"], "sell_station": s["station"], "sell_title": s["title"],
		"sell_system": s["system"], "sell_system_name": s["system_name"], "sell_price": s["price"], "cost": cost,
		"revenue": revenue, "profit": profit, "gates": gates, "minutes": minutes, "per_min": float(profit) / minutes,
		"age_s": maxf(b["age_s"] as float, s["age_s"] as float)}
