class_name ItemShop
## The shelf of parts with tiers a station sells, and what it pays for them (docs/plan-sandbox-2-items.md, lane S).
## `entry` is the station entry of `Trade.entry_of`. Every function that acts returns "" or the reason it did not.
## The shelf is not stored: station and hour of world time give it again; `GameState.shelf_sold` keeps what left it.

const HOUR_S := 3600.0
## Own salt: the shelf draws from nobody else's stream.
const SALT := 0x5E1F
## Over the value when selling to him; what the station pays is below it everywhere.
const BUY_FACTOR := 1.15
const PAY_MADE := 0.5
const PAY_ELSEWHERE := 0.6
const PLAN_FACTOR := 5


## Whether this station trades parts at all (its kind and faction, not the standing).
static func open(entry: Dictionary) -> bool:
	var kind := entry.get("kind", -1) as int
	var faction := entry.get("faction", "") as String
	var f := Factions.get_def(faction)
	if f != null and f.hostile:
		return false
	return kind == NpcStation.Kind.TRADE_POST or kind == NpcStation.Kind.SHIPYARD \
			or (kind == NpcStation.Kind.OUTPOST and faction == "lumen")


## Whether he can deal here now: the station trades parts and lets him dock.
static func _serves(state: GameState, entry: Dictionary) -> bool:
	return open(entry) and Trade.refusal(state, entry) == ""


static func _ring(state: GameState, entry: Dictionary) -> int:
	var sys := Trade.system_of(entry.get("id", "") as String)
	return state.galaxy.get_system(sys).ring if sys >= 0 and sys < state.galaxy.systems.size() else 0


static func _hour(state: GameState) -> int:
	return floori(state.world_time / HOUR_S)


## "Needs Lumen 25", "" when the standing is there.
static func _need(state: GameState, faction: String, rep: int) -> String:
	if state.creative or state.rep(faction) >= rep:
		return ""
	return "Needs %s %d" % [Trade.faction_name(faction), rep]


## What left the shelf of `station_id` this hour: id -> units.
static func _sold(state: GameState, station_id: String) -> Dictionary:
	var row := state.shelf_sold.get(station_id, {}) as Dictionary
	return row.get("sold", {}) as Dictionary if (row.get("hour", -1) as int) == _hour(state) else {}


## Takes one of `from` at random out of it.
static func _draw(rng: RandomNumberGenerator, from: Array[String]) -> String:
	return from.pop_at(rng.randi() % from.size()) as String


## What lies on the shelf this hour: [{"id", "price": int, "left": int, "why": String}], grey first; `why` is "" or the
## reason it is not for sale to him (standing).
static func shelf(state: GameState, entry: Dictionary) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if not _serves(state, entry):
		return out
	var station_id := entry.get("id", "") as String
	var faction := entry.get("faction", "") as String
	var ring := _ring(state, entry)
	var rng := Galaxy.make_rng(Galaxy.mix(Galaxy.mix(SALT, station_id.hash()), _hour(state)))
	var want := rng.randi_range(3, 5)
	var grey := Items.pool(faction, ring, "shop", 0)
	var green := Items.pool(faction, ring, "shop", 1)
	var yellow := Items.pool(faction, ring, "shop", 2)
	var picked: Array[Array] = [[], [], []]  # per tier
	if not grey.is_empty():
		picked[0].append(_draw(rng, grey))
	if not green.is_empty():
		picked[1].append(_draw(rng, green))
	if not yellow.is_empty():
		picked[2].append(_draw(rng, yellow))
	var count := picked[0].size() + picked[1].size() + picked[2].size()
	while count < want and not (grey.is_empty() and green.is_empty()):
		var tier := 0 if green.is_empty() or (not grey.is_empty() and rng.randf() < 0.5) else 1
		picked[tier].append(_draw(rng, grey if tier == 0 else green))
		count += 1
	var sold := _sold(state, station_id)
	for tier in picked.size():
		for id: String in picked[tier]:
			var stock := rng.randi_range(1, 3)
			out.append({"id": id, "price": roundi(Items.value_cr(id) * BUY_FACTOR),
				"left": maxi(stock - (sold.get(id, 0) as int), 0),
				"why": _need(state, faction, GameState.FRIENDLY_FROM) if tier == 2 else ""})
	return out


static func _row(rows: Array[Dictionary], id: String) -> Dictionary:
	for r in rows:
		if (r["id"] as String) == id:
			return r
	return {}


## Why he cannot deal here at all, "" when he can.
static func _closed(state: GameState, entry: Dictionary, otherwise: String) -> String:
	return otherwise if not open(entry) else Trade.refusal(state, entry)


## Buys one `id` into the goods hold of `ship`.
static func buy(state: GameState, ship: Ship, entry: Dictionary, id: String) -> String:
	var closed := _closed(state, entry, "Not for sale here")
	if closed != "":
		return closed
	var row := _row(shelf(state, entry), id)
	if row.is_empty():
		return "Not on the shelf"
	if (row["why"] as String) != "":
		return row["why"] as String
	if (row["left"] as int) <= 0:
		return "Sold out"
	var price := state.price(row["price"] as int)
	if price > state.credits:
		return "Not enough credits (%d Cr)" % price
	if ship.units_room(id) < 1.0:
		return "Your hold has no room: %s takes %d." % [Items.name_of(id), Items.volume(id)]
	_take_from_shelf(state, entry.get("id", "") as String, id)
	ship.put_goods(id, 1.0)
	state.credits -= price
	Trade._settled(state, entry, id, -1.0, price)
	return ""


static func _take_from_shelf(state: GameState, station_id: String, id: String) -> void:
	var hour := _hour(state)
	for other: String in state.shelf_sold.keys():
		if ((state.shelf_sold[other] as Dictionary).get("hour", -1) as int) != hour:
			state.shelf_sold.erase(other)
	var row := state.shelf_sold.get(station_id, {"hour": hour, "sold": {}}) as Dictionary
	var sold := row["sold"] as Dictionary
	sold[id] = (sold.get(id, 0) as int) + 1
	state.shelf_sold[station_id] = row


## What the station pays for one `id`, 0 when it does not take it. A part is worth less where its base is made;
## materials fetch the same everywhere.
static func sell_price(state: GameState, entry: Dictionary, id: String) -> int:
	if Items.volume(id) <= 0 or not _serves(state, entry):
		return 0
	var share := PAY_ELSEWHERE
	var item := Items.parse(id)
	if not item.is_empty() and Items.available(Items.make_id(item["base"] as String, 0),
			entry.get("faction", "") as String, _ring(state, entry), "shop"):
		share = PAY_MADE
	return roundi(Items.value_cr(id) * share)


## Sells `n` of `id` out of the hold.
static func sell(state: GameState, ship: Ship, entry: Dictionary, id: String, n: int) -> String:
	var closed := _closed(state, entry, "Not bought here")
	if closed != "":
		return closed
	var price := sell_price(state, entry, id)
	if price <= 0:
		return "Not bought here"
	if n <= 0:
		return "Nothing to sell"
	var held := floori((ship.goods.get(id, 0.0) as float) + 0.0001)
	if held < n:
		return "You hold only %d %s." % [held, Items.name_of(id)]
	ship.take_hold(id, float(n))
	state.credits += price * n
	Trade._settled(state, entry, id, float(n), price * n)
	return ""


## Plans on offer: [{"id", "price": int, "why": String}]. A faction sells the plans of its own yellow variants.
static func plans(state: GameState, entry: Dictionary) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if not _serves(state, entry):
		return out
	var faction := entry.get("faction", "") as String
	for base in Items.bases():
		var id := Items.make_id(base, 2, Items.faction_variant(base, faction))
		if id == "":
			continue
		var why := "Already owned" if state.item_plans.has(id) else _need(state, faction, GameState.ALLIED_FROM)
		out.append({"id": id, "price": PLAN_FACTOR * Items.value_cr(id), "why": why})
	return out


static func buy_plan(state: GameState, entry: Dictionary, id: String) -> String:
	var closed := _closed(state, entry, "Not for sale here")
	if closed != "":
		return closed
	var row := _row(plans(state, entry), id)
	if row.is_empty():
		return "Not for sale here"
	if (row["why"] as String) != "":
		return row["why"] as String
	var price := state.price(row["price"] as int)
	if price > state.credits:
		return "Not enough credits (%d Cr)" % price
	state.credits -= price
	state.item_plans.append(id)
	return ""
