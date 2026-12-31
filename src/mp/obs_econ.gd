class_name ObsEcon
extends RefCounted
## The economy part of what a seat sees (docs/plan-economy.md Decision 14, package E9; rules MP1, MP3, MP9): the optional
## observation blocks `station` and `base`, the events `factory_waiting`, `order_filled`, `shipment_lost` and
## `supply_offer`, the alerts `factory_idle` and `port_order_stuck`, and the knowledge-filtered pull calls behind
## `Observer.econ_station / econ_base / econ_known_prices /
## econ_best_runs`. Held by the `Observer` (it calls `tick` every physics tick and pushes the events through `ObsEvents`). Nothing here changes the game: it reads `EconView` (which writes only the
## player's own `price_seen`), the base station and the economy's shipment list. Observation `v` stays 1: every field is
## optional and a consumer ignores what it does not know.
##
## Who sees what: `station` only for the NPC station the seat is docked at; `base` and every base event only for members
## of the base (`Bases.may_edit`); a station's rows come from `EconView.station` (live when the owner is docked or in the
## system, else the stored record with its age, else nothing).

## A factory waiting this long raises the alert `factory_idle` (game seconds).
const IDLE_ALERT_S := 600.0
## A standing order with something to do that stays unfilled this long raises `port_order_stuck`.
const ORDER_STUCK_S := 3600.0
const POLL_TICKS := 15
const MAX_PORT_ROWS := 6
const MAX_PRICE_ROWS := 5
const BEST_RUNS := 5
const MAX_SEEN_OFFERS := 128

var main: Main
var _events: ObsEvents
var _wait_since: Dictionary = {}    # "base|x,y,z" -> world time the module started waiting
var _waiting: Dictionary = {}       # "base|x,y,z" -> true while a factory_waiting event was sent for this wait
var _order_since: Dictionary = {}   # "base|item" -> world time the order started having something to do
var _order_sig: Dictionary = {}     # "base|item" -> signature of the order row (a change restarts the clock)
var _idle_alert: Dictionary = {}    # base -> true
var _stuck_alert: Dictionary = {}   # base -> true
var _lines: Dictionary = {}         # shipment id -> {"item", "units", "credits"} of a port shipment seen in a pickup
var _seen_offers: Dictionary = {}   # seat id -> {offer uid: true}
var _wired := false


func setup(m: Main, ev: ObsEvents) -> void:
	main = m
	_events = ev
	if m.seats != null:
		m.seats.docked_changed.connect(_on_docked_changed)
		m.seats.seat_removed.connect(forget_seat)
	if m.events != null:
		m.events.shipment_lost.connect(_on_shipment_lost)
		m.events.missions_changed.connect(_on_missions_changed)


## Called by the Observer every physics tick.
func tick() -> void:
	if main == null or main.state == null:
		return
	if not _wired and main.home_keeper != null:
		_wired = true
		main.home_keeper.pickups_applied.connect(_on_pickups)
	if not Tuning.g().econ_enabled or main.host_tick() % POLL_TICKS != 0:
		return   # economy off: no economy events or alerts, the observation is what it was before E9
	_poll_base(Bases.HOME)


func forget_seat(seat_id: String) -> void:
	_seen_offers.erase(seat_id)


# --- members and base --------------------------------------------------------------------------

func is_member(seat: PlayerSession, base_id: String) -> bool:
	return seat != null and Bases.may_edit(seat.owner_id, base_id)


func _members(base_id: String) -> Array[PlayerSession]:
	var out: Array[PlayerSession] = []
	if main.seats == null:
		return out
	for seat in main.seats.all():
		if is_member(seat, base_id):
			out.append(seat)
	return out


func _station_of(base_id: String) -> Station:
	return FactoryCommands.station_of(main, base_id)


static func _key(base_id: String, anchor: Vector3i) -> String:
	return "%s|%d,%d,%d" % [base_id, anchor.x, anchor.y, anchor.z]


static func _anchor_arr(c: Vector3i) -> Array:
	return [c.x, c.y, c.z]


static func _units(x: float) -> float:
	return snappedf(x, 0.1)


## The `base` block of the observation for a member seat; {} for anyone else or when the base has no station.
func base_block(seat: PlayerSession, base_id: String = Bases.HOME) -> Dictionary:
	if not is_member(seat, base_id):
		return {}
	var st := _station_of(base_id)
	if st == null:
		return {}
	var storage := {}
	for item: String in Economy.ITEMS:
		var have := st.amount(item)
		if have > 0.0:
			storage[item] = _units(have)
	var factories: Array = []
	for ms in st.module_states():
		factories.append({"anchor": _anchor_arr(ms["anchor"] as Vector3i), "kind": ms["kind"],
			"state": ms["state"], "missing": ms["missing"], "rate_h": snappedf(ms["rate_h"] as float, 1.0)})
	var keep := {}
	for item: String in st.factory_keep:
		keep[item] = _units(st.factory_keep[item] as float)
	var out := {"id": base_id, "storage": storage, "factories": factories, "keep": keep, "orders": _orders(base_id)}
	if not st.workshop.jobs.is_empty():
		var queue: Array = []
		for job in st.workshop.view():
			queue.append({"id": job["id"], "left_s": ceili(job["left_s"] as float), "running": job["running"]})
		out["workshop"] = queue
	if st.block_count(Blocks.TRADE_PORT) > 0 and Market.econ_of(main.state) != null:
		out["port"] = _port(base_id)
	return out


func _orders(base_id: String) -> Array:
	var out: Array = []
	var e := Market.econ_of(main.state)
	if e == null:
		return out
	var rows := e.orders.get(base_id, {}) as Dictionary
	var items: Array = rows.keys()
	items.sort()
	for item: String in items:
		var o := rows[item] as Dictionary
		var sell := (o["side"] as String) == "sell"
		var row := {"item": item, "side": o["side"], "keep": _units(o["units"] as float)}
		row["min_price" if sell else "max_price"] = o["price"] as int
		out.append(row)
	return out


func _port(base_id: String) -> Dictionary:
	var e := Market.econ_of(main.state)
	var view := EconView.of(main)
	var inb: Array[Dictionary] = []
	var outb: Array[Dictionary] = []
	if e != null:
		for s in e.shipments:
			if str(s.get("base", "")) != base_id:
				continue
			var row := {"item": s["item"], "units": _units(s["units"] as float), "eta_s": roundi(view.eta_s(s))}
			if (s.get("side", "") as String) == "buy":
				inb.append(row)
			else:
				outb.append(row)
	return {"inbound": inb.slice(0, MAX_PORT_ROWS), "outbound": outb.slice(0, MAX_PORT_ROWS)}


# --- station block and pull calls ----------------------------------------------------------------

## The `station` block of NPC station `station_id` as the seat's owner may see it: {"id", "makes", "needs", "short",
## "rows": [{"item", "buy" (you pay), "sell" (you get), "stock", "state"}], "live", "age_s"}; {} when nothing is known.
func station_block(seat: PlayerSession, station_id: String) -> Dictionary:
	var v := EconView.of(main).station(seat.owner_id, station_id)
	if not (v["known"] as bool):
		return {}
	var rows: Array = []
	for r: Dictionary in v["rows"] as Array:
		rows.append({"item": r["item"], "buy": r["buy"], "sell": r["sell"], "stock": _units(r["stock"] as float), "state": r["state"]})
	return {"id": station_id, "makes": v["makes"], "needs": v["needs"], "short": v["short"], "rows": rows,
		"live": v["live"], "age_s": roundi(v["age_s"] as float)}


## The observation's `station` block: the NPC station the seat is docked at (null when it is docked nowhere, at home or at
## a station without a site).
func observation_station(seat: PlayerSession) -> Variant:
	if seat.docked_at == "" or seat.docked_at == Bases.HOME:
		return null
	var b := station_block(seat, seat.docked_at)
	return b if not b.is_empty() else null


## Pull call `econ_station`: the station block plus `known`; {"known": false} for an unvisited system, an unseen station or
## with the economy off.
func econ_station(seat: PlayerSession, station_id: String) -> Dictionary:
	var b := station_block(seat, station_id)
	if b.is_empty():
		return {"v": Observer.VERSION, "known": false, "id": station_id}
	b["v"] = Observer.VERSION
	b["known"] = true
	return b


## Pull call `econ_base`: the base block of a member plus `known`; {"known": false} for anyone else (no hint whether the base
## exists).
func econ_base(seat: PlayerSession, base_id: String) -> Dictionary:
	var b := base_block(seat, base_id)
	if b.is_empty():
		return {"v": Observer.VERSION, "known": false, "id": base_id}
	b["v"] = Observer.VERSION
	b["known"] = true
	return b


## Pull call `econ_known_prices`: the best known prices of `item` from `PriceBook`, so from `price_seen` only (the
## stations the owner was at and those the market report names; the current system is refreshed first). `buy_at` lists
## where it costs least to buy (cheapest first, only rows with stock), `sell_at` where it pays most (dearest first); each
## row {"station", "system", "gates" (from the current system, -1 = no open way), "price", "stock", "state", "age_s"};
## `best_buy` / `best_sell` are the first rows or null. Stations that refuse the player are left out.
func econ_known_prices(seat: PlayerSession, item: String) -> Dictionary:
	var out := {"v": Observer.VERSION, "item": item, "known": false, "best_buy": null, "best_sell": null,
		"buy_at": [] as Array, "sell_at": [] as Array}
	var e := Market.econ_of(main.state)
	if e == null or not Economy.ITEMS.has(item):
		return out
	var view := _noted_view(seat)
	var from := main.state.current_system
	var buys := _price_rows(PriceBook.best_buys(view, seat.owner_id, item, from, MAX_PRICE_ROWS))
	var sells := _price_rows(PriceBook.best_sales(view, seat.owner_id, item, from, MAX_PRICE_ROWS))
	out["known"] = not buys.is_empty() or not sells.is_empty()
	out["buy_at"] = buys
	out["sell_at"] = sells
	out["best_buy"] = buys[0] if not buys.is_empty() else null
	out["best_sell"] = sells[0] if not sells.is_empty() else null
	return out


## Pull call `econ_best_runs`: `PriceBook.runs` for the seat's ship (its free goods hold, its credits, from the current
## system), best first. {"known": false} without the economy or without a ship.
func econ_best_runs(seat: PlayerSession, limit := BEST_RUNS) -> Dictionary:
	var out := {"v": Observer.VERSION, "known": false, "runs": [] as Array}
	var s := seat.ship
	if Market.econ_of(main.state) == null or s == null or not is_instance_valid(s) or not s.alive:
		return out
	var credits := seat.record.credits() if seat.record != null else 0
	var runs: Array = []
	for r in PriceBook.runs(_noted_view(seat), seat.owner_id, main.state.current_system, s.goods_room(), credits, limit):
		runs.append(Observer.json_safe(r))
	out["known"] = true
	out["runs"] = runs
	return out


## The economy view after the current system was recorded for the seat's owner.
func _noted_view(seat: PlayerSession) -> EconView:
	var view := EconView.of(main)
	var s := seat.ship
	if s != null and is_instance_valid(s) and s.alive:
		view.note_system(seat.owner_id, main.state.current_system)
	return view


func _price_rows(offers: Array[Dictionary]) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for o in offers:
		out.append({"station": o["station"], "system": o["system"], "gates": o["gates"], "price": o["price"],
			"stock": _units(o["stock"] as float), "state": o["state"], "age_s": roundi(o["age_s"] as float)})
	return out


# --- alerts ----------------------------------------------------------------------------------------

## Alert names for the seat's observation: "factory_idle", "port_order_stuck" (members of the base only).
func alerts(seat: PlayerSession) -> Array[String]:
	var out: Array[String] = []
	if not is_member(seat, Bases.HOME):
		return out
	if _idle_alert.get(Bases.HOME, false) as bool:
		out.append("factory_idle")
	if _stuck_alert.get(Bases.HOME, false) as bool:
		out.append("port_order_stuck")
	return out


# --- polled: factories and orders ------------------------------------------------------------------

func _poll_base(base_id: String) -> void:
	var st := _station_of(base_id)
	var now := main.state.world_time
	if st == null:
		_wait_since.clear()
		_waiting.clear()
		_order_since.clear()
		_order_sig.clear()
		_idle_alert.erase(base_id)
		_stuck_alert.erase(base_id)
		return
	var seen := {}
	var idle := false
	for ms in st.module_states():
		var key := _key(base_id, ms["anchor"] as Vector3i)
		seen[key] = true
		if (ms["state"] as String) == "waiting":
			if not _wait_since.has(key):
				_wait_since[key] = now
			if now - (_wait_since[key] as float) >= IDLE_ALERT_S:
				idle = true
			if not _waiting.has(key) and (ms["missing"] as String) != "":
				_waiting[key] = true
				var ev := {"anchor": _anchor_arr(ms["anchor"] as Vector3i), "item": ms["missing"]}
				for seat in _members(base_id):
					_events.push(seat.id, "factory_waiting", ev)
		else:
			_wait_since.erase(key)
			_waiting.erase(key)
	for key: String in _wait_since.keys():
		if not seen.has(key):
			_wait_since.erase(key)
			_waiting.erase(key)
	_idle_alert[base_id] = idle
	_stuck_alert[base_id] = _poll_orders(base_id, st, now)


## True when an order of the base has had something to do for `ORDER_STUCK_S` without a fill. "Something to do" is what
## `WorldDirector.home_offers` turns into a row: surplus above the floor for a sell order, room below the level for a buy order.
func _poll_orders(base_id: String, st: Station, now: float) -> bool:
	var e := Market.econ_of(main.state)
	var rows := (e.orders.get(base_id, {}) as Dictionary) if e != null else {}
	var stuck := false
	var live := {}
	for item: String in rows:
		var o := rows[item] as Dictionary
		var key := "%s|%s" % [base_id, item]
		live[key] = true
		var sig := "%s/%.1f/%d" % [o["side"], o["units"] as float, o["price"] as int]
		if _order_sig.get(key, "") != sig:
			_order_sig[key] = sig
			_order_since.erase(key)
		var have := st.amount(item)
		var todo := false
		if (o["side"] as String) == "sell":
			todo = have - maxf(o["units"] as float, st.reserve_of(item)) >= Tuning.g().econ_load_floor
		else:
			todo = minf(o["units"] as float, st.capacity()) - have >= Tuning.g().econ_load_floor
		if not todo:
			_order_since.erase(key)
			continue
		if not _order_since.has(key):
			_order_since[key] = now
		if now - (_order_since[key] as float) >= ORDER_STUCK_S:
			stuck = true
	for key: String in _order_sig.keys():
		if not live.has(key):
			_order_sig.erase(key)
			_order_since.erase(key)
	return stuck


# --- signals -----------------------------------------------------------------------------------------

## Pickups the base's trade port delivered (`HomeKeeper.pickups_applied`): a sell order is filled when its freighter arrives and
## pays, a buy order when the goods arrive. The dispatch row (goods leave, or credits are charged) names the shipment, so the
## arrival can be reported with its units and credits.
func _on_pickups(base_id: String, pickups: Array) -> void:
	for p: Variant in pickups:
		var d := p as Dictionary
		var sid := d.get("shipment", -1) as int
		var units := d.get("units", 0.0) as float
		var credits := d.get("credits", 0) as int
		if units < 0.0 or credits < 0:
			# Dispatch (sell: goods leave, buy: credits are charged): remember the line until the shipment lands.
			if _lines.size() > 64:
				_lines.clear()
			_lines[sid] = {"item": d.get("item", ""), "units": absf(units), "credits": credits}
			continue
		var line := _lines.get(sid, {}) as Dictionary
		_lines.erase(sid)
		# A buy order is charged at dispatch (negative credits in the row): the event always carries the amount as a positive
		# number, `side` says which way the money went.
		var paid := credits if credits != 0 else line.get("credits", 0) as int
		var filled := {"item": d.get("item", line.get("item", "")),
			"units": _units(maxf(units, line.get("units", 0.0) as float)),
			"credits": absi(paid), "side": "buy" if paid < 0 else "sell"}
		for seat in _members(base_id):
			_events.push(seat.id, "order_filled", filled)


func _on_shipment_lost(id: int, sid: int, item: String, units: float, cause: String, base_id: String) -> void:
	_lines.erase(id)   # the freighter never lands: its dispatch line would stay for good
	if main.seats == null:
		return
	var view := EconView.of(main)
	var info := main.state.galaxy.get_system(sid) if sid >= 0 and sid < main.state.galaxy.systems.size() else null
	var ev := {"base_id": base_id, "sid": sid}
	var told := {}
	for seat in main.seats.all():
		if told.has(seat.owner_id) or not view.notify_for(seat.owner_id, ev):
			continue
		told[seat.owner_id] = true
		for other in main.seats.all():
			if other.owner_id == seat.owner_id:
				_events.push(other.id, "shipment_lost", {"item": item, "units": _units(units),
					"system": info.name if info != null else "?", "cause": cause})


func _on_docked_changed(seat: PlayerSession, _old_station: String, new_station: String) -> void:
	if new_station != "":
		_offer_events(seat, new_station)


func _on_missions_changed() -> void:
	if main.seats == null:
		return
	for seat in main.seats.all():
		if seat.docked_at != "":
			_offer_events(seat, seat.docked_at)


## `supply_offer` for every supply offer of the station the seat is docked at, once per offer (the same rule as the pull call
## `missions`: only a seat that may take missions sees offers).
func _offer_events(seat: PlayerSession, station_id: String) -> void:
	if station_id == Bases.HOME or main.missions == null or not CoreCommands.owner_acts(main, seat):
		return
	var seen := _seen_offers.get(seat.id, {}) as Dictionary
	for o: Dictionary in main.missions.offers(station_id):
		if (o.get("kind", "") as String) != "supply":
			continue
		var uid := str(o.get("uid", ""))
		if uid == "" or seen.has(uid):
			continue
		if seen.size() >= MAX_SEEN_OFFERS:
			seen.clear()
		seen[uid] = true
		_events.push(seat.id, "supply_offer", {"uid": uid, "station": str(o.get("station", "")), "item": str(o.get("item", "")),
			"units": _units(o.get("units", 0.0) as float)})
	_seen_offers[seat.id] = seen
