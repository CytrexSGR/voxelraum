class_name Market
## Prices and stock of the NPC stations (docs/plan-world-1.md, P4). Pure functions over `GameState.market`
## (station id -> {"t": world time of the last change, "stock": {item: float}}) and a station entry of
## `SystemDef.stations`. Nothing is simulated: stock relaxes to its target in closed form when looked at.

## Shortages change every this many seconds, drawn from the station seed.
const SHORTAGE_EPOCH_S := 1800.0
const SHORTAGE_CHANCE := 0.5
const SHORTAGE_FACTOR := 1.5
## What a shelf is to the price (`shelf_factor`): held by no site (or priced the old way), made at its site, or only
## eaten there.
const SHELF_PLAIN := 0
const SHELF_MADE := 1
const SHELF_EATEN := 2
const MIN_TARGET := 40.0
const MAX_TARGET := 400.0
## Share of the half spread an allied or friendly standing may take back; keeps a round trip at one station a loss.
const MAX_STANDING_SHARE := 0.8
## Player demand floor (Decision 7): a hub trade post takes the export rows' units per hour of each tier-2 good off the
## player's hands. What the player sells there fills a backlog of this many hours of the rate; the backlog drains at the
## rate, and only what does not fit in it reaches the site stock (and moves the price).
const EXPORT_BUFFER_H := 1.0
## `GameState.market` key of the units the player took off a shelf and has not brought back: "s<system>:<item>" for a
## shelf the site holds (its stations share it), else "<station id>:<item>" -> {"b": units, "t": world time of the last
## buy, "p": credits paid per unit}. It holds for `BOUGHT_KEEP_S`. These units return to the shelf before the export
## row takes anything, and on a site's shelf they never pay more than they cost: otherwise an emptied shelf brought
## back in drips, as the site eats it or the export row takes it, earns money from one station.
const BOUGHT_KEY := "_bought"
const BOUGHT_KEEP_S := 86400.0
const _ORES: Array[String] = [Economy.IRON_ORE, Economy.CRYSTAL_ORE, Economy.TITANIUM_ORE, Economy.IRIDIUM_ORE]


## Items the station trades, in `Economy.ITEMS` order; empty when it does not trade at all (nests, wrecks,
## small outposts). Trade posts and shipyards carry 6-8 of the nine legacy items (a seeded draw over
## `Economy.LEGACY_ITEMS`, frozen: it never changes with the item list), large outposts the same. Background rows
## for the four new goods follow (`trades` = `legacy_trades` + `new_good_rows`).
static func trades(entry: Dictionary, state: GameState = null) -> PackedStringArray:
	var out := legacy_trades(entry)
	out.append_array(new_good_rows(entry))
	var site := site_of(state, entry)
	if site == null:
		return out
	# Economy on (E2): the site's own items join the background rows, in `Economy.ITEMS` order. Cached per station
	# entry; the cache is valid while the site definition is the same object (an ownership flip builds a new one).
	var id := entry.get("id", "") as String
	var hit := state.trades_cache.get(id, {}) as Dictionary
	if hit.get("def") == site:
		return hit["list"] as PackedStringArray
	var merged := PackedStringArray()
	for it in Economy.ITEMS:
		if out.has(it) or site.targets.has(it):
			merged.append(it)
	state.trades_cache[id] = {"def": site, "list": merged}
	return merged


## True for the stations that trade at all: trade posts, shipyards and outposts of size 1 or more.
static func _trader(entry: Dictionary) -> bool:
	var kind := entry.get("kind", -1) as int
	var K := NpcStation.Kind
	return kind == K.TRADE_POST or kind == K.SHIPYARD or (kind == K.OUTPOST and (entry.get("size", 0) as int) >= 1)


## The economy while `econ_enabled` is on, else null (every site-market path below is gated by it).
static func econ_of(state: GameState) -> EconSim:
	if state == null or state.sim == null or not Tuning.g().econ_enabled:
		return null
	return state.sim.econ


## The economy site behind a station entry (all stations of a system share it), null when the economy is off, the
## station does not trade or its system has no site.
static func site_of(state: GameState, entry: Dictionary) -> EconSiteDef:
	var econ := econ_of(state)
	if econ == null or not _trader(entry):
		return null
	var sys := Trade.system_of(entry.get("id", "") as String)
	return econ.sites.get(sys) as EconSiteDef


## The site when it holds `item` (stock and target then come from the economy), else null (also for an item in
## `Tuning.econ_legacy_price_items`: the port prices it as it did before the economy).
static func _held_site(state: GameState, entry: Dictionary, item: String) -> EconSiteDef:
	if Tuning.g().econ_legacy_price_items.has(item):   # S7 fallback: this item keeps the legacy price and stock
		return null
	var site := site_of(state, entry)
	return site if site != null and site.targets.has(item) else null


## Stock level the price aims at: the site's target for an item it holds, else the station's seeded target.
static func _target_of(state: GameState, entry: Dictionary, item: String) -> float:
	var site := _held_site(state, entry, item)
	return (site.targets[item] as float) if site != null else target_stock(entry, item)


## Units per hour a hub trade post takes of `item` for the player (the site's `export` row), 0 elsewhere.
static func export_rate(state: GameState, entry: Dictionary, item: String) -> float:
	if (entry.get("kind", -1) as int) != NpcStation.Kind.TRADE_POST:
		return 0.0
	var site := _held_site(state, entry, item)
	return (site.export.get(item, 0.0) as float) if site != null else 0.0


## Backlog of `item` the export row has not yet taken, relaxed to now (it drains at the export rate).
static func _export_backlog(state: GameState, entry: Dictionary, item: String) -> float:
	var ex := (_rec(state, entry).get("export", {}) as Dictionary).get(item, {}) as Dictionary
	if ex.is_empty():
		return 0.0
	var dt_h := maxf(state.world_time - (ex.get("t", 0.0) as float), 0.0) / 3600.0
	return maxf((ex.get("b", 0.0) as float) - export_rate(state, entry, item) * dt_h, 0.0)


## Units the export row can still absorb now without touching the site stock.
static func export_room(state: GameState, entry: Dictionary, item: String) -> float:
	var rate := export_rate(state, entry, item)
	return maxf(rate * EXPORT_BUFFER_H - _export_backlog(state, entry, item), 0.0) if rate > 0.0 else 0.0


## Trade posts trade all four new goods, shipyards alloy and electronics, outposts none (the builder's outlet while
## the economy is off; E2 replaces it with real site markets). Appended after the legacy draw, no randomness.
static func new_good_rows(entry: Dictionary) -> PackedStringArray:
	var out := PackedStringArray()
	var kind := entry.get("kind", -1) as int
	var K := NpcStation.Kind
	if kind == K.TRADE_POST:
		out.append_array(Economy.NEW_GOODS)
	elif kind == K.SHIPYARD:
		out.append(Economy.ALLOY)
		out.append(Economy.ELECTRONICS)
	return out


## The draw as it was before the economy plan: 6-8 of `Economy.LEGACY_ITEMS`. Same entry, same result, forever.
static func legacy_trades(entry: Dictionary) -> PackedStringArray:
	var out := PackedStringArray()
	var kind := entry.get("kind", -1) as int
	var K := NpcStation.Kind
	var trader := kind == K.TRADE_POST or kind == K.SHIPYARD or (kind == K.OUTPOST and (entry.get("size", 0) as int) >= 1)
	if not trader:
		return out
	var seed_v := entry.get("seed", 0) as int
	var rng := Galaxy.make_rng(Galaxy.mix(seed_v, 7001))
	var order: Array[String] = []
	order.append_array(Economy.LEGACY_ITEMS)
	# Seeded shuffle, then keep 6-8.
	for i in range(order.size() - 1, 0, -1):
		var j := rng.randi_range(0, i)
		var t := order[i]
		order[i] = order[j]
		order[j] = t
	var keep := rng.randi_range(6, 8)
	var chosen: Array[String] = []
	for k in keep:
		chosen.append(order[k])
	for item: String in Economy.LEGACY_ITEMS:
		if chosen.has(item):
			out.append(item)
	return out


## Stock the market settles at, 40-400, from the station seed.
static func target_stock(entry: Dictionary, item: String) -> float:
	var idx := Economy.ITEMS.find(item)
	var seed_v := entry.get("seed", 0) as int
	var rng := Galaxy.make_rng(Galaxy.mix(seed_v, 7100 + idx))
	return MIN_TARGET + rng.randf() * (MAX_TARGET - MIN_TARGET)


## Items whose buy price rises while the station's owner is at war (the war eats them).
const WAR_ITEMS: Array[String] = [Economy.PARTS, Economy.STEEL, Economy.TITANIUM]
const WAR_BUY_FACTOR := 1.2
const MIN_SIM_FACTOR := 0.3


## Factor on the stock target from the faction simulation (docs/plan-faction-sim.md, F4): the condition of the
## system's stations (`station_hp`, at least 0.3). 1.0 without a simulation or with undamaged stations.
static func sim_factor(state: GameState, entry: Dictionary, _item: String) -> float:
	if state == null or state.sim == null:
		return 1.0
	var sys := Trade.system_of(entry.get("id", "") as String)
	var rec := state.sim.record(sys)
	if rec == null:
		return 1.0
	return clampf(rec.station_hp, MIN_SIM_FACTOR, 1.0)


## Factor on the buy price: `WAR_BUY_FACTOR` for parts, steel and titanium while the owner is at war with a builder
## faction (pirates do not count), else 1.0.
static func war_factor(state: GameState, entry: Dictionary, item: String) -> float:
	if state == null or state.sim == null or not WAR_ITEMS.has(item):
		return 1.0
	var owner_id := entry.get("faction", "") as String
	if owner_id == "":
		return 1.0
	for w in state.sim.wars():
		if (w["a"] as String) == owner_id or (w["b"] as String) == owner_id:
			return WAR_BUY_FACTOR
	return 1.0


static func _rec(state: GameState, entry: Dictionary) -> Dictionary:
	return state.market.get(entry.get("id", "") as String, {}) as Dictionary


## Units in stock now: the stored amount relaxed towards the target by the time passed, or the target when
## nothing was traded here yet.
static func stock(state: GameState, entry: Dictionary, item: String) -> float:
	var site := _held_site(state, entry, item)
	if site != null:
		return state.sim.econ.stock(site.sid, item)
	var target := target_stock(entry, item) * sim_factor(state, entry, item)
	var rec := _rec(state, entry)
	if rec.is_empty():
		return target
	var st := rec.get("stock", {}) as Dictionary
	if not st.has(item):
		return target
	var dt := maxf(state.world_time - (rec.get("t", 0.0) as float), 0.0)
	return target + ((st[item] as float) - target) * exp(-dt / Tuning.g().market_tau_s)


static func _shelf_key(state: GameState, entry: Dictionary, item: String) -> String:
	var site := _held_site(state, entry, item)
	return "%s:%s" % ["s%d" % site.sid if site != null else entry.get("id", "") as String, item]


## Units taken off this shelf that the player has not brought back and that still count (`BOUGHT_KEY`).
static func bought(state: GameState, entry: Dictionary, item: String) -> float:
	var all := state.market.get(BOUGHT_KEY, {}) as Dictionary
	var rec := all.get(_shelf_key(state, entry, item), {}) as Dictionary
	if rec.is_empty():
		return 0.0
	if state.world_time - (rec.get("t", 0.0) as float) >= BOUGHT_KEEP_S:
		return 0.0
	return rec.get("b", 0.0) as float


## What a unit of the marked ones cost, INF when nothing is known (a shelf no site holds, or a mark without a price).
static func _bought_price(state: GameState, entry: Dictionary, item: String) -> float:
	if _held_site(state, entry, item) == null:
		return INF
	var all := state.market.get(BOUGHT_KEY, {}) as Dictionary
	return (all.get(_shelf_key(state, entry, item), {}) as Dictionary).get("p", INF) as float


## `cost`: credits per unit of a buy (`units` < 0), else unused.
static func _note_traded(state: GameState, entry: Dictionary, item: String, units: float, cost: float) -> void:
	var all := (state.market.get(BOUGHT_KEY, {}) as Dictionary).duplicate()
	var key := _shelf_key(state, entry, item)
	var old := all.get(key, {}) as Dictionary
	var had := bought(state, entry, item)
	var b := maxf(had - units, 0.0)
	if b > 0.001:
		var paid := old.get("p", cost) as float
		var t := old.get("t", state.world_time) as float
		if units < 0.0:
			paid = (paid * had - cost * units) / b if had > 0.0 else cost
			t = state.world_time
		all[key] = {"b": b, "t": t, "p": paid}
	else:
		all.erase(key)
	if all.is_empty():
		state.market.erase(BOUGHT_KEY)
	else:
		state.market[BOUGHT_KEY] = all


## Item with a shortage at this station right now ("" for none): from `mix(seed, epoch)`, half of the
## epochs have one, always an item the station trades.
static func shortage(state: GameState, entry: Dictionary) -> String:
	var site := site_of(state, entry)
	if site != null:
		# Economy on: the item furthest under its target (stock / target), under `econ_short_frac`; ties keep the
		# `Economy.ITEMS` order.
		var worst := ""
		var worst_r := INF
		for it in state.sim.econ.short_items(site.sid):
			var r := state.sim.econ.stock(site.sid, it) / maxf(site.targets[it] as float, 1.0e-9)
			if r < worst_r:
				worst_r = r
				worst = it
		return worst
	var list := legacy_trades(entry)   # the draw ranges over the frozen list: old shortages stay where they were
	if list.is_empty():
		return ""
	var epoch := floori(state.world_time / SHORTAGE_EPOCH_S)
	var seed_v := entry.get("seed", 0) as int
	var rng := Galaxy.make_rng(Galaxy.mix(Galaxy.mix(seed_v, 7200), epoch))
	if rng.randf() >= SHORTAGE_CHANCE:
		return ""
	return list[rng.randi_range(0, list.size() - 1)]


## Whether a unit priced at `at_stock` carries the shortage factor. Economy on: the item's own stock is under
## `econ_short_frac` of its target, whatever the other shelves hold (`shortage` only names the scarcest one).
static func _short_at(state: GameState, entry: Dictionary, item: String, at_stock: float) -> bool:
	if site_of(state, entry) == null:
		return shortage(state, entry) == item
	var held := _held_site(state, entry, item)
	return held != null and _short_stock(held.targets[item] as float, at_stock)


static func _short_stock(target: float, at_stock: float) -> bool:
	return at_stock < Tuning.g().econ_short_frac * target


static func plain_resp(target: float, at_stock: float) -> float:
	return clampf(sqrt(target / maxf(at_stock, 1.0)), 0.6, 1.6)


## The part of `_mid_at` that moves with the stock, for a shelf known only by its `kind` (`SHELF_*`) and target: the
## same response and shortage factor. Two of these for one shelf give the ratio of its two prices.
static func shelf_factor(kind: int, target: float, at_stock: float) -> float:
	if kind == SHELF_PLAIN:
		return plain_resp(target, at_stock)
	var made := kind == SHELF_MADE
	var resp := EconSim.resp_of(made, not made, EconSiteDef.load_of(target) if made else 0.0, target, at_stock)
	return resp * SHORTAGE_FACTOR if _short_stock(target, at_stock) else resp


## Factor on the base price for how far in from its home ring `item` is dealt with in `info`.
static func ring_factor(info: SystemInfo, item: String) -> float:
	return 1.0 + 0.15 * maxf(0.0, float((Economy.ORE_RING.get(item, 0) as int) - info.ring))


## Price before spread and standing: base x ring factor x stock response x shortage.
static func mid_price(state: GameState, entry: Dictionary, info: SystemInfo, item: String) -> float:
	return _mid_at(state, entry, info, item, stock(state, entry, item))


static func _mid_at(state: GameState, entry: Dictionary, info: SystemInfo, item: String, at_stock: float) -> float:
	var base := Economy.BASE_PRICE.get(item, 0.0) as float
	var ring_f := ring_factor(info, item)
	var held := _held_site(state, entry, item)
	var resp: float
	if held != null:
		resp = EconSim.stock_resp(held, item, held.targets[item] as float, at_stock)   # the same response as the port (EconSim.site_price)
	else:
		resp = plain_resp(target_stock(entry, item), at_stock)   # legacy rows keep today's expression
	var p := base * ring_f * resp
	if info.type == SystemInfo.Type.MINING_BELT and _ORES.has(item):
		p *= 0.85
	if _short_at(state, entry, item, at_stock):
		p *= SHORTAGE_FACTOR
	return p


## Fraction the standing takes off the buy price and adds to the sell price (0, 0.05, 0.10), limited so the
## spread never closes.
static func standing_bonus(state: GameState, faction_id: String) -> float:
	var half := Tuning.g().market_spread * 0.5
	var b := 0.0
	match state.standing(faction_id) if faction_id != "" else GameState.Standing.NEUTRAL:
		GameState.Standing.FRIENDLY:
			b = 0.05
		GameState.Standing.ALLIED:
			b = 0.10
	# Scale by tier so friendly stays below allied even when the cap bites.
	return minf(b, half * MAX_STANDING_SHARE * (b / 0.10))


static func _buy_f(state: GameState, entry: Dictionary, mid: float, item: String) -> float:
	var half := Tuning.g().market_spread * 0.5
	return mid * (1.0 + half - standing_bonus(state, entry.get("faction", "") as String)) * war_factor(state, entry, item) \
			* FactionSites.price_factor(state, entry.get("id", "") as String, item)


## A foundry's discount takes as much off what he is paid: else buying and selling at its system would gain him money.
static func _sell_f(state: GameState, entry: Dictionary, mid: float, item := "") -> float:
	var half := Tuning.g().market_spread * 0.5
	return mid * (1.0 - half + standing_bonus(state, entry.get("faction", "") as String)) \
			* FactionSites.price_factor(state, entry.get("id", "") as String, item)


## Credits the player pays per unit now.
static func buy_price(state: GameState, entry: Dictionary, info: SystemInfo, item: String) -> int:
	return maxi(1, ceili(_buy_f(state, entry, mid_price(state, entry, info, item), item)))


## Credits the player gets per unit now.
static func sell_price(state: GameState, entry: Dictionary, info: SystemInfo, item: String) -> int:
	return maxi(0, floori(_sell_f(state, entry, mid_price(state, entry, info, item), item)))


## Total price (float, unrounded) of moving `units` through the stock curve: the stock changes by -units
## (player buys) or +units (player sells) along the way and each slice is priced at its own stock. Buying
## and selling the same amount between the same stocks cover the same slices, so a round trip loses the
## spread. Equal slices, midpoint rule.
static func batch_total(state: GameState, entry: Dictionary, info: SystemInfo, item: String, units: float,
		buying: bool) -> float:
	if units <= 0.0:
		return 0.0
	var slices := clampi(ceili(units), 1, 16)
	var w := units / float(slices)
	var s0 := stock(state, entry, item)
	var room := 0.0 if buying else export_room(state, entry, item)
	var back := 0.0 if buying else bought(state, entry, item)
	var cap := INF if buying else _bought_price(state, entry, item)
	var total := 0.0
	for k in slices:
		var off := (float(k) + 0.5) * w
		# Selling: units bought off this shelf go back first; units the export row absorbs do not raise the stock
		# they are priced at.
		var at_stock := s0 - off if buying else s0 + minf(off, back) + maxf(off - back - room, 0.0)
		var mid := _mid_at(state, entry, info, item, maxf(at_stock, 0.0))
		if buying:
			total += _buy_f(state, entry, mid, item) * w
			continue
		var unit := _sell_f(state, entry, mid, item)
		var own := clampf(back - float(k) * w, 0.0, w)   # the part of this slice he bought off this shelf
		total += unit * (w - own) + minf(unit, cap) * own
	return total


## Stores the stock after the player moved `units` of `item` (positive: sold to the station, negative:
## bought). Everything stored for the station is first relaxed to now, so one timestamp serves all items. An item
## the economy site holds goes to `econ.trade` instead (stock is world state, `owner_id` is only logged there). The
## single write path for stock.
static func apply(state: GameState, entry: Dictionary, item: String, units: float, owner_id := "local") -> void:
	var back := minf(maxf(units, 0.0), bought(state, entry, item))
	var cost := 0.0
	if units < 0.0:   # priced before the stock moves, as the buyer was charged
		var info := state.galaxy.get_system(Trade.system_of(entry.get("id", "") as String))
		cost = batch_total(state, entry, info, item, -units, true) / -units
		# Cheap off a partner's foundry: the exchange and the trading houses, who pay without a shelf, bid under it.
		if FactionSites.price_factor(state, entry.get("id", "") as String, item) < 1.0:
			Exchange.note_bought(state, item, cost)
	_note_traded(state, entry, item, units, cost)
	var site := _held_site(state, entry, item)
	if site != null:
		var rest := units
		var room := export_room(state, entry, item) if units > 0.0 else 0.0
		var take := minf(units - back, room)
		if take > 0.0:
			var rec2 := _rec(state, entry).duplicate(true)
			var ex := rec2.get("export", {}) as Dictionary
			ex[item] = {"b": _export_backlog(state, entry, item) + take, "t": state.world_time}
			rec2["export"] = ex
			state.market[entry.get("id", "") as String] = rec2
			rest -= take
		if rest > 0.0 or units < 0.0:
			state.sim.econ.trade(site.sid, item, rest, owner_id)
		return
	var id := entry.get("id", "") as String
	var rec := _rec(state, entry).duplicate(true)
	var old := rec.get("stock", {}) as Dictionary
	var st := {}
	for k: String in old:
		st[k] = stock(state, entry, k)
	st[item] = maxf(stock(state, entry, item) + units, 0.0)
	rec["stock"] = st
	rec["t"] = state.world_time
	state.market[id] = rec
