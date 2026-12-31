class_name Houses
## Trading houses that send a buyer to his dock (docs/plan-sandbox-4-captains.md, lane C3). Plain data in `GameState.houses`:
## {"list": {house id: {"name": his standing with it 0..100}}, "next_t": world time of the next call, "seq": calls so far,
## "met": one has called, "offer": {}, "request": {}, "rules": {item: {"above", "price"}}}. Functions that act return "" or the
## reason they did not, and a refusal changes nothing.
##
## A house pays a little around the value of a good at home, never much more than selling it at a market nearby pays, and
## never enough to carry goods from a market next door to his dock for a living: a side income, not a second trade.

const SALT := 0x484f5553
const EVERY_MIN_S := 1200.0
const EVERY_MAX_S := 2400.0
const STAY_S := 360.0
## Price as a factor of the good's value at home; a full name adds `NAME_FACTOR`.
const FACTOR_MIN := 0.95
const FACTOR_MAX := 1.25
const NAME_FACTOR := 0.1
## No more than this times what the best market within two gates pays.
const MARKET_CAP := 1.1
## No more than this times what he pays (or paid) for it at a market within one gate.
const PUMP_CAP := 1.35
## A visit takes goods worth about this much, more from a house with a large style, a better name, a higher rank.
const LOT_CR := 3000.0
const LOT_MAX := 300
const LOT_PER_RANK := 0.15
## A pile is worth a call from this many units and this much value.
const USEFUL_UNITS := 10
const USEFUL_CR := 300.0
## The name: this many credits of sales are a point at the start; every further point takes more, towards `NAME_SOFT`.
const NAME_CR := 500.0
const NAME_SOFT := 120.0
const NAME_MAX := 100.0
const REQUEST_FROM := 25.0
const REQUEST_CHANCE := 0.2
const REQUEST_S := 3600.0
const REQUEST_FACTOR := 1.4
const MISS_COST := 3.0
const DISCOUNT_FROM := 60.0
const DISCOUNT_LOW := 0.05
const DISCOUNT_HIGH := 0.1
## Most calls settled in one step after a long time away.
const CATCH_UP_MAX := 1000

## How a house buys: the range of its price factor and the size of its lots.
const STYLES := {
	"bulk": {"low": 0.95, "high": 1.05, "size": 1.6},
	"fine": {"low": 1.1, "high": 1.18, "size": 0.6},
	"urgent": {"low": 1.03, "high": 1.13, "size": 1.0},
}
const DEFS: Array[Dictionary] = [
	{"id": "orlen", "name": "House Orlen", "faction": "cranefolk", "style": "bulk",
		"wants": [Economy.STEEL, Economy.PARTS, Economy.ALLOY, Economy.TITANIUM, Economy.SUPPLIES],
		"text": "Cranefolk builders. Takes building stock by the load and pays little for it."},
	{"id": "sefira", "name": "House Sefira", "faction": "lumen", "style": "fine",
		"wants": [Economy.ELECTRONICS, Economy.CRYSTAL, Economy.IRIDIUM, Economy.PARTS],
		"text": "Lumen instrument makers. Takes small lots and pays well."},
	{"id": "brakk", "name": "House Brakk", "faction": "salvagers", "style": "urgent",
		"wants": [Economy.PARTS, Economy.STEEL, Economy.MUNITIONS, Economy.ELECTRONICS],
		"text": "Salvager outfitters. Always short of something."},
	{"id": "tovar", "name": "House Tovar", "faction": "shipwrights", "style": "bulk",
		"wants": [Economy.STEEL, Economy.PARTS, Economy.ALLOY, Economy.TITANIUM, Economy.IRIDIUM, Economy.ELECTRONICS],
		"text": "Shipwright suppliers. Large orders, hard bargains."},
	{"id": "quill", "name": "House Quill", "faction": "", "style": "fine",
		"wants": [Economy.SUPPLIES, Economy.CRYSTAL, Economy.STEEL, Economy.MUNITIONS],
		"text": "Independent victuallers. Small orders, well paid."},
	{"id": "marrow", "name": "House Marrow", "faction": "", "style": "urgent",
		"wants": [Economy.MUNITIONS, Economy.SUPPLIES, Economy.PARTS, Economy.IRIDIUM, Economy.CRYSTAL],
		"text": "Independent convoy agents. Buys what the next run needs."},
]


## [{"id", "name", "faction" ("" = independent), "wants": [items], "standing" 0..100, "text": what he is to them}].
static func all(state: GameState) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for d in DEFS:
		out.append({"id": d["id"], "name": d["name"], "faction": d["faction"], "wants": (d["wants"] as Array).duplicate(),
			"standing": floori(name_of(state, d["id"] as String)), "text": d["text"]})
	return out


## His name with house `id`, 0..100.
static func name_of(state: GameState, id: String) -> float:
	var row := (state.houses.get("list", {}) as Dictionary).get(id, {}) as Dictionary
	return row.get("name", 0.0) as float


## The name in words.
static func word(standing: float) -> String:
	if standing >= 90.0:
		return "family"
	if standing >= DISCOUNT_FROM:
		return "trusted"
	if standing >= REQUEST_FROM:
		return "a regular"
	return "new"


## What a unit of `item` is worth at home: the price a market in his ring would start from.
static func value(state: GameState, item: String) -> float:
	var home := state.galaxy.get_system(state.galaxy.home_id)
	return (Economy.BASE_PRICE.get(item, 0.0) as float) * Market.ring_factor(home, item)


## The buyer at his dock: {"house", "name", "item", "units" (left), "price" (Cr each), "until": world time, "have": units in his
## storage}, {} when none is here.
static func offer(state: GameState) -> Dictionary:
	var o := state.houses.get("offer", {}) as Dictionary
	if o.is_empty() or (o["until"] as float) <= state.world_time or (o["units"] as int) < 1:
		return {}
	return {"house": o["house"], "name": o["name"], "item": o["item"], "units": o["units"] as int,
		"price": _capped(state, o["item"] as String, o["price"] as int), "until": o["until"] as float, "have": o["have"] as int}


## The house whose ship is here, also one that has just bought all it wanted: {"seq", "house", "name", "faction", "until"},
## {} for none.
static func buyer(state: GameState) -> Dictionary:
	var o := state.houses.get("offer", {}) as Dictionary
	if o.is_empty() or (o["until"] as float) <= state.world_time:
		return {}
	return {"seq": o["seq"] as int, "house": o["house"], "name": o["name"], "faction": _def(o["house"] as String)["faction"],
		"until": o["until"] as float}


## Whether a house has called yet.
static func met(state: GameState) -> bool:
	return state.houses.get("met", false) as bool


## What a house asks for: {"house", "name", "item", "units", "given", "price", "until"}, {} for nothing.
static func request(state: GameState) -> Dictionary:
	var r := state.houses.get("request", {}) as Dictionary
	if r.is_empty() or (r["until"] as float) <= state.world_time or (r["given"] as int) >= (r["units"] as int):
		return {}
	return {"house": r["house"], "name": r["name"], "item": r["item"], "units": r["units"] as int, "given": r["given"] as int,
		"price": _capped(state, r["item"] as String, r["price"] as int), "until": r["until"] as float}


## Sells up to `units` from the home storage to the buyer at the dock. `out` gets "units" and "cr".
static func sell(state: GameState, home: Station, units: float, out: Dictionary) -> String:
	var o := offer(state)
	if o.is_empty():
		return "No buyer is here"
	var item := o["item"] as String
	var why := _not_served(state, home, item, units)
	if why != "":
		return why
	var n := mini(floori(minf(units, home.amount(item))), o["units"] as int)
	var cr := _take(state, home, o["house"] as String, item, n, o["price"] as int)
	var stored := state.houses["offer"] as Dictionary
	stored["units"] = (stored["units"] as int) - n
	stored["sold"] = (stored["sold"] as int) + n
	stored["paid"] = (stored["paid"] as int) + cr
	stored["have"] = floori(home.amount(item))
	out["units"] = n
	out["cr"] = cr
	return ""


## Delivers up to `units` from the home storage for the open request.
static func deliver(state: GameState, home: Station, units: float, out: Dictionary) -> String:
	var r := request(state)
	if r.is_empty():
		return "Nobody asks for anything"
	var item := r["item"] as String
	var why := _not_served(state, home, item, units)
	if why != "":
		return why
	var n := mini(floori(minf(units, home.amount(item))), (r["units"] as int) - (r["given"] as int))
	var cr := _take(state, home, r["house"] as String, item, n, r["price"] as int)
	var stored := state.houses["request"] as Dictionary
	stored["given"] = (stored["given"] as int) + n
	out["units"] = n
	out["cr"] = cr
	out["done"] = (stored["given"] as int) >= (stored["units"] as int)
	if out["done"] as bool:
		state.houses.erase("request")
	return ""


## The standing order for `item`: sell to any house what lies above `above` units, at `price` Cr or better. `above` < 0 ends it.
static func set_rule(state: GameState, item: String, above: float, price: int) -> String:
	if not DEFS.any(func(d: Dictionary) -> bool: return (d["wants"] as Array).has(item)):
		return "No house buys that"
	var all_rules := rules(state).duplicate()
	if above < 0.0:
		all_rules.erase(item)
	else:
		all_rules[item] = {"above": floorf(above), "price": maxi(price, 0)}
	state.houses["rules"] = all_rules
	return ""


static func rules(state: GameState) -> Dictionary:
	return state.houses.get("rules", {}) as Dictionary


## Share off the hull prices at yards of `faction` for a good name with its house (0..0.1).
static func discount(state: GameState, faction: String) -> float:
	for d in DEFS:
		if faction != "" and (d["faction"] as String) == faction:
			var standing := name_of(state, d["id"] as String)
			if standing >= DISCOUNT_FROM:
				return lerpf(DISCOUNT_LOW, DISCOUNT_HIGH, clampf((standing - DISCOUNT_FROM) / (NAME_MAX - DISCOUNT_FROM), 0.0, 1.0))
	return 0.0


## The buyer goes now (his ship was attacked); the next second says goodbye.
static func send_off(state: GameState) -> void:
	var o := state.houses.get("offer", {}) as Dictionary
	if not o.is_empty():
		o["units"] = 0


## Once a second at home and with the whole absence when he comes back. Returns reports [{"text", "level"}].
## A call whose whole stay has passed unseen only sells what a standing order sells, so many small steps and one long one
## end the same.
static func tick(state: GameState, home: Station) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if home == null or not is_instance_valid(home) or home.grid == null:
		return out
	_close(state, out)
	var h := state.houses
	var now := state.world_time
	if not h.has("next_t"):
		h["next_t"] = now + _rng(state, 0).randf_range(EVERY_MIN_S, EVERY_MAX_S)
	var cache := {}
	var unseen := {}  # item -> [units, cr] sold by the standing orders while nobody looked
	var calls := 0
	while (h["next_t"] as float) <= now and calls < CATCH_UP_MAX:
		calls += 1
		_call(state, home, h["next_t"] as float, cache, unseen, out)
	if (h["next_t"] as float) <= now:
		h["next_t"] = now + EVERY_MIN_S
	if not unseen.is_empty():
		var goods: Array[String] = []
		var cr := 0
		for item: String in unseen:
			goods.append("%d %s" % [unseen[item][0] as int, Economy.item_name(item)])
			cr += unseen[item][1] as int
		_report(out, "While you were away the houses bought %s under your rules: +%d Cr" % [", ".join(goods), cr])
	var o := h.get("offer", {}) as Dictionary
	if not o.is_empty():
		o["have"] = floori(home.amount(o["item"] as String))
	return out


## What the house `d` would buy of the home storage as it is.
static func _tempted(state: GameState, home: Station, d: Dictionary) -> Array[String]:
	var items: Array[String] = []
	for item: String in d["wants"]:
		if floori(home.amount(item)) >= maxi(USEFUL_UNITS, ceili(USEFUL_CR / value(state, item))):
			items.append(item)
	return items


## Whether any house would call for what the home storage holds.
static func tempting(state: GameState, home: Station) -> bool:
	for d in DEFS:
		var faction := d["faction"] as String
		if (faction == "" or state.standing(faction) != GameState.Standing.HOSTILE) and not _tempted(state, home, d).is_empty():
			return true
	return false


# --- a call ----------------------------------------------------------------------------------------

## The call due at `t`: a house that wants something he has comes, buys what the standing order gives it, and stays with an
## offer or leaves a request if `t` is not long past.
static func _call(state: GameState, home: Station, t: float, cache: Dictionary, unseen: Dictionary,
		out: Array[Dictionary]) -> void:
	var h := state.houses
	var seq := (h.get("seq", 0) as int) + 1
	h["seq"] = seq
	# Everything is drawn here, whatever happens next: a call looks the same seen and unseen.
	var rng := _rng(state, seq)
	h["next_t"] = t + rng.randf_range(EVERY_MIN_S, EVERY_MAX_S)
	var pick_house := rng.randi()
	var pick_item := rng.randi()
	var roll_price := rng.randf()
	var roll_request := rng.randf()
	var options: Array[Dictionary] = []
	for d in DEFS:
		var faction := d["faction"] as String
		if faction != "" and state.standing(faction) == GameState.Standing.HOSTILE:
			continue
		var items := _tempted(state, home, d)
		if not items.is_empty():
			options.append({"def": d, "items": items})
	if options.is_empty():
		return
	var option := options[pick_house % options.size()]
	var def := option["def"] as Dictionary
	var items := option["items"] as Array[String]
	var item := items[pick_item % items.size()]
	var id := def["id"] as String
	var standing := name_of(state, id)
	var style := STYLES[def["style"]] as Dictionary
	var caps := _caps(state, item, cache)
	var factor := clampf(lerpf(style["low"] as float, style["high"] as float, roll_price) + NAME_FACTOR * standing / NAME_MAX,
			FACTOR_MIN, FACTOR_MAX)
	var price := maxi(mini(roundi(value(state, item) * factor), mini(caps.x, caps.y)), 1)
	if not cache.has("rank"):
		cache["rank"] = HomeStanding.of(home, state)["rank"]
	var lot := clampi(floori(LOT_CR * (style["size"] as float) * (1.0 + standing / 200.0)
			* (1.0 + LOT_PER_RANK * float((cache["rank"] as int) - 1)) / value(state, item)), 1, LOT_MAX)
	var units := mini(lot, floori(home.amount(item)))
	var rule := rules(state).get(item, {}) as Dictionary
	var ruled := 0
	if not rule.is_empty() and price >= (rule["price"] as int):
		ruled = clampi(floori(home.amount(item) - (rule["above"] as float)), 0, units)
	var live := t + STAY_S > state.world_time
	if live and ruled == 0 and standing >= REQUEST_FROM and request(state).is_empty() and roll_request < REQUEST_CHANCE:
		var wanted := maxi(lot, USEFUL_UNITS)
		var premium := maxi(mini(roundi(value(state, item) * REQUEST_FACTOR), caps.y), 1)
		h["met"] = true
		h["request"] = {"house": id, "name": def["name"], "item": item, "units": wanted, "given": 0, "price": premium,
			"until": t + REQUEST_S}
		_report(out, "%s asks for %d %s within an hour, at %d Cr each" % [def["name"], wanted, Economy.item_name(item), premium])
		return
	if not live:
		if ruled > 0:
			h["met"] = true
			var row := unseen.get(item, [0, 0]) as Array
			unseen[item] = [(row[0] as int) + ruled, (row[1] as int) + _take(state, home, id, item, ruled, price)]
		return
	h["met"] = true
	var o := {"seq": seq, "house": id, "name": def["name"], "item": item, "units": units, "price": price, "until": t + STAY_S,
		"have": floori(home.amount(item)), "sold": 0, "paid": 0}
	h["offer"] = o
	_report(out, "%s has a buyer at your dock: up to %d %s at %d Cr, stays %d min" % [def["name"], units,
			Economy.item_name(item), price, roundi(STAY_S / 60.0)])
	if ruled > 0:
		var cr := _take(state, home, id, item, ruled, price)
		o["units"] = units - ruled
		o["sold"] = ruled
		o["paid"] = cr
		o["have"] = floori(home.amount(item))
		_report(out, "Sold %d %s to %s under your rule: +%d Cr" % [ruled, Economy.item_name(item), def["name"], cr])


## Says goodbye to a buyer whose time is up or who has all he wanted, and drops a request nobody filled in time.
static func _close(state: GameState, out: Array[Dictionary]) -> void:
	var h := state.houses
	var o := h.get("offer", {}) as Dictionary
	if not o.is_empty() and ((o["until"] as float) <= state.world_time or (o["units"] as int) < 1):
		var paid := o["paid"] as int
		_report(out, "%s's buyer left. %s" % [o["name"], "It paid %d Cr" % paid if paid > 0 else "It bought nothing"])
		h.erase("offer")
	var r := h.get("request", {}) as Dictionary
	if not r.is_empty() and (r["until"] as float) <= state.world_time:
		var missing := (r["units"] as int) - (r["given"] as int)
		var id := r["house"] as String
		var had := name_of(state, id)
		# It costs a little of the name, never more than the whole order would have won.
		var cost := minf(MISS_COST, _named(had, (r["units"] as int) * (r["price"] as int)) - had)
		_set_name(state, id, maxf(had - cost, 0.0))
		_report(out, "%s stopped waiting for %d %s" % [r["name"], missing, Economy.item_name(r["item"] as String)],
				WorldEvents.Level.WARN)
		h.erase("request")


# --- helpers ---------------------------------------------------------------------------------------

static func _report(out: Array[Dictionary], text: String, level := WorldEvents.Level.INFO) -> void:
	out.append({"text": text, "level": level})


static func _rng(state: GameState, seq: int) -> RandomNumberGenerator:
	return Galaxy.make_rng(Galaxy.mix(Galaxy.mix(SALT, state.galaxy.seed), seq))


static func _def(id: String) -> Dictionary:
	for d in DEFS:
		if (d["id"] as String) == id:
			return d
	return {}


## Why nothing can leave the home storage now, "" when `units` of `item` can.
static func _not_served(state: GameState, home: Station, item: String, units: float) -> String:
	if home == null or not is_instance_valid(home):
		return "The home station is gone"
	if state.current_system != state.galaxy.home_id:
		return "You are not at home"
	if units < 1.0:
		return "Nothing to sell"
	if home.amount(item) < 1.0:
		return "No %s in the storage" % Economy.item_name(item)
	return ""


## `n` units of the storage for credits; the name with the house grows. Returns the credits.
static func _take(state: GameState, home: Station, id: String, item: String, n: int, price: int) -> int:
	var cr := n * price
	home.storage[item] = home.amount(item) - float(n)
	state.credits += cr
	if Exchange.stands(state):   # what a house paid for is not bought back cheaper at the exchange
		Exchange._note(state, "paid", item, float(price), true)
	_set_name(state, id, _named(name_of(state, id), cr))
	return cr


## The name after sales of `cr` credits from `had`. The same in one lot or in many.
static func _named(had: float, cr: int) -> float:
	return minf(NAME_SOFT - (NAME_SOFT - had) * exp(-float(cr) / (NAME_SOFT * NAME_CR)), NAME_MAX)


static func _set_name(state: GameState, id: String, standing: float) -> void:
	var list := state.houses.get("list", {}) as Dictionary
	list[id] = {"name": standing}
	state.houses["list"] = list


## `price`, or less: what he bought at the trade exchange within a day never sells to a house above what he paid there.
static func _capped(state: GameState, item: String, price: int) -> int:
	var cap := Exchange.sale_cap(state, item)
	return price if cap == INF else mini(price, maxi(floori(cap), 1))


## The most a house pays for `item`, as (by the best market within two gates, by what he pays or paid within one). The
## second guards against hauling next door's goods to the dock.
static func _caps(state: GameState, item: String, cache: Dictionary) -> Vector2i:
	if cache.has(item):
		return cache[item] as Vector2i
	if not cache.has("near"):
		var near: Array[Dictionary] = []
		var gates := PriceBook.reach(state, state.galaxy.home_id, 2)
		for sys: int in gates:
			var info := state.galaxy.get_system(sys)
			for entry in SystemContent.describe(info, state.galaxy).stations:
				if Trade.refusal(state, entry) == "":
					near.append({"entry": entry, "info": info, "gates": gates[sys]})
		cache["near"] = near
	var best := 0
	var least := INF
	var bought := state.market.get(Market.BOUGHT_KEY, {}) as Dictionary
	for row: Dictionary in cache["near"] as Array[Dictionary]:
		var entry := row["entry"] as Dictionary
		if not Market.trades(entry, state).has(item):
			continue
		var info := row["info"] as SystemInfo
		best = maxi(best, Market.sell_price(state, entry, info, item))
		if (row["gates"] as int) > 1:
			continue
		if Market.stock(state, entry, item) >= 1.0:
			least = minf(least, float(Market.buy_price(state, entry, info, item)))
		if Market.bought(state, entry, item) > 0.0:
			var rec := bought.get(Market._shelf_key(state, entry, item), {}) as Dictionary
			least = minf(least, rec.get("p", INF) as float)
	var by_market := floori(MARKET_CAP * float(best)) if best > 0 else 1 << 30
	var by_pump := _capped(state, item, floori(PUMP_CAP * least) if least < INF else 1 << 30)
	cache[item] = Vector2i(by_market, by_pump)
	return cache[item] as Vector2i
