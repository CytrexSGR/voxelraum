class_name Trade
## Buying and selling at NPC stations, moving goods between ship and home station storage, scan data and
## faction blueprints (docs/plan-world-1.md, P4). Static, all-or-nothing: a deal either happens in full or
## changes nothing. Mission freight never moves.

## Event bus for `traded` and notifications; the MissionBoard sets it when it joins the scene.
static var events: WorldEvents = null


static func is_freight(item: String) -> bool:
	return item.begins_with(Economy.FREIGHT)


## Why `station` cannot be traded with, "" when it can.
static func refusal(state: GameState, entry: Dictionary) -> String:
	var f := entry.get("faction", "") as String
	if f != "" and state.standing(f) == GameState.Standing.HOSTILE:
		return "Docking refused"
	return ""


## Why `sell` would do nothing, "" when it can: the one failing condition. `units` 0 asks about everything in the hold.
static func sell_problem(state: GameState, ship: Ship, entry: Dictionary, info: SystemInfo, item: String, units: float) -> String:
	if (entry.get("kind", -1) as int) == NpcStation.Kind.OWN:
		return Outposts.TRADE_REFUSAL
	var name := Economy.item_name(item)
	if is_freight(item):
		return "%s is mission freight and cannot be traded: take it where the mission says." % name
	if Ship.is_counted(item):
		return "%s is not a market good: sell it on the Parts tab." % name
	if not Market.trades(entry, state).has(item):
		return "This station does not trade %s: try another station." % name
	if refusal(state, entry) != "":
		return refusal(state, entry)
	var held := ship.hold_units(item)
	if held <= 0.0:
		return "Nothing to sell: you hold no %s. Mine or buy it first." % name
	if held < units - 0.0001:
		return "Cannot sell %d %s: you hold only %d." % [roundi(units), name, floori(held)]
	if floori(Market.batch_total(state, entry, info, item, units if units > 0.0 else held, false)) <= 0:
		return "Cannot sell so little %s: it is worth less than 1 Cr here, sell more at once." % name
	return ""


## Why `buy` would do nothing, "" when it can.
static func buy_problem(state: GameState, ship: Ship, entry: Dictionary, info: SystemInfo, item: String, units: float) -> String:
	if (entry.get("kind", -1) as int) == NpcStation.Kind.OWN:
		return Outposts.TRADE_REFUSAL
	var name := Economy.item_name(item)
	if is_freight(item):
		return "%s is mission freight and not for sale: take a mission for it." % name
	if not Market.trades(entry, state).has(item):
		return "This station does not trade %s: try another station." % name
	if refusal(state, entry) != "":
		return refusal(state, entry)
	var head := "Cannot buy %d %s" % [roundi(units), name]
	var stock := Market.stock(state, entry, item)
	if stock < units - 0.0001:
		return "%s: the station is out of it." % head if stock < 1.0 else "%s: the station has only %d in stock." % [head, floori(stock)]
	var room := ship.goods_room()
	if room < units - 0.0001:
		return "%s: your hold is full, sell or store cargo first." % head if room < 1.0 else "%s: your hold has room for only %d." % [head, floori(room)]
	var cost := ceili(Market.batch_total(state, entry, info, item, units, true))
	if cost > state.credits:
		return "%s: it costs %d Cr and you have %d Cr, sell something first." % [head, cost, state.credits]
	return ""


## Sells `units` of `item` from the hold. Returns the credits received, 0 when nothing happened.
static func sell(state: GameState, ship: Ship, entry: Dictionary, info: SystemInfo, item: String, units: float,
		owner_id := "local") -> int:
	if units <= 0.0 or sell_problem(state, ship, entry, info, item, units) != "":
		return 0
	var credits := floori(Market.batch_total(state, entry, info, item, units, false))
	var taken := ship.take_hold(item, units)
	if taken < units - 0.001:
		# Cannot happen after the check above; give back what left the hold rather than lose it.
		ship.put_goods(item, taken)
		return 0
	Market.apply(state, entry, item, units, owner_id)
	state.credits += credits
	var cost := roundi(_take_basis(state, item, units))
	_trim_basis(state, ship, item, 0.0)
	if state.trade_run.get("item", "") == item and ship.hold_units(item) < 1.0:
		state.trade_run = {}
	_log_trade(state, entry, item, units, credits, credits - cost)
	_settled(state, entry, item, units, credits, owner_id)
	return credits


## Buys `units` of `item` into the hold (as goods). Returns the credits paid, 0 when nothing happened (not
## traded here, not in stock, hold full, not enough credits).
static func buy(state: GameState, ship: Ship, entry: Dictionary, info: SystemInfo, item: String, units: float,
		owner_id := "local") -> int:
	if units <= 0.0 or buy_problem(state, ship, entry, info, item, units) != "":
		return 0
	var cost := ceili(Market.batch_total(state, entry, info, item, units, true))
	if ship.put_goods(item, units) < units - 0.001:
		return 0
	Market.apply(state, entry, item, -units, owner_id)
	state.credits -= cost
	_trim_basis(state, ship, item, units)
	var basis := state.cost_basis.get(item, {}) as Dictionary
	state.cost_basis[item] = {"units": (basis.get("units", 0.0) as float) + units, "cr": (basis.get("cr", 0.0) as float) + float(cost)}
	_log_trade(state, entry, item, -units, cost)
	_settled(state, entry, item, -units, cost, owner_id)
	return cost


# --- purchase price memory -----------------------------------------------------------------------

## Takes the average cost of `units` out of the basis of `item` and returns it. Units beyond the basis (mined,
## produced) cost nothing.
static func _take_basis(state: GameState, item: String, units: float) -> float:
	var basis := state.cost_basis.get(item, {}) as Dictionary
	var held := basis.get("units", 0.0) as float
	if held <= 0.0:
		return 0.0
	var n := minf(units, held)
	var cr := (basis["cr"] as float) * n / held
	_set_basis(state, item, held - n, (basis["cr"] as float) - cr)
	return cr


## Caps the basis of `item` at what the player still has (the holds and the home storage), so goods built with or lost
## do not charge a later sale. `just_bought` units are aboard but not yet in the basis. Without the running game the
## home storage is unknown and the basis stays as bought.
static func _trim_basis(state: GameState, ship: Ship, item: String, just_bought: float) -> void:
	var basis := state.cost_basis.get(item, {}) as Dictionary
	var held := basis.get("units", 0.0) as float
	if held <= 0.0 or events == null or not is_instance_valid(events):
		return
	var m := events.get_parent() as Main
	if m == null or not is_instance_valid(m.station):
		return
	var ships: Array[Ship] = [ship]
	if is_instance_valid(m.player) and not ships.has(m.player):
		ships.append(m.player)
	if m.seats != null:
		for seat in m.seats.all():
			if is_instance_valid(seat.ship) and not ships.has(seat.ship):
				ships.append(seat.ship)
	var have := m.station.amount(item) - just_bought
	for rec in state.outposts:   # what lies in his outposts is owned as well
		var post := m.own_station(rec["id"] as String)
		if post != null:
			have += post.amount(item)
	for s in ships:
		have += s.hold_units(item)
	if have < held:
		have = maxf(have, 0.0)
		_set_basis(state, item, have, (basis["cr"] as float) * have / held)


static func _set_basis(state: GameState, item: String, units: float, cr: float) -> void:
	if units < 0.001:
		state.cost_basis.erase(item)
	else:
		state.cost_basis[item] = {"units": units, "cr": cr}


## Appends to the trade log; `units` is negative for a purchase, which has no profit.
static func _log_trade(state: GameState, entry: Dictionary, item: String, units: float, credits: int, profit := 0) -> void:
	var row := {"t": state.world_time, "station": entry.get("id", "") as String, "item": item, "units": units, "credits": credits}
	if units > 0.0:
		row["profit"] = profit
	state.trade_log.append(row)
	while state.trade_log.size() > GameState.TRADE_LOG_MAX:
		state.trade_log.pop_front()


## ", profit 412" for the sale just logged, "" when it had no purchase price to compare with.
static func profit_note(state: GameState) -> String:
	if state.trade_log.is_empty():
		return ""
	var row: Dictionary = state.trade_log.back()
	if not row.has("profit") or (row["profit"] as int) == (row["credits"] as int):
		return ""
	return ", profit %d" % (row["profit"] as int)


## Reputation (one point per `rep_trade_cr` credits traded with a faction's station) and the event. The accumulator is
## per player (`state.rep_cr[owner_id][station_id]`), not part of the station's market record.
static func _settled(state: GameState, entry: Dictionary, item: String, units: float, credits: int,
		owner_id := "local") -> void:
	var id := entry.get("id", "") as String
	var f := entry.get("faction", "") as String
	if f != "":
		var mine := state.rep_cr.get(owner_id, {}) as Dictionary
		var acc := (mine.get(id, 0.0) as float) + float(credits)
		var per := float(maxi(Tuning.g().rep_trade_cr, 1))
		var pts := floori(acc / per)
		if pts > 0:
			acc -= float(pts) * per
			state.add_rep(f, pts)
		mine[id] = acc
		state.rep_cr[owner_id] = mine
	if events != null and is_instance_valid(events):
		events.traded.emit(id, item, units, credits)


# --- ship <-> home station -----------------------------------------------------------------------

## Why a transfer would move nothing, "" when it moves something.
static func transfer_problem(station: Station, ship: Ship, item: String, to_station: bool) -> String:
	var name := Economy.item_name(item)
	if is_freight(item):
		return "%s is mission freight and stays aboard: take it where the mission says." % name
	var least := 1.0 if Ship.is_counted(item) else 0.0  # there is no half item to move
	if to_station:
		if ship.hold_units(item) <= 0.0 or ship.hold_units(item) < least:
			return "Nothing to move: the ship holds no %s. Mine or buy it first." % name
		if station.room(item) <= 0.0:
			return "Cannot move %s: the station's storage for it is full, use or sell some first." % name
		return ""
	if Economy.ORE_BLOCK.has(item):
		return "Cannot move %s into the ship: ore stays at the station, refine it there." % name
	if station.amount(item) <= 0.0 or station.amount(item) < least:
		return "Nothing to move: the station has no %s. Make or buy it first." % name
	if ship.units_room(item) <= 0.0:
		return "Cannot move %s: your hold is full, sell or store cargo first." % name
	return ""



## Moves up to `units` of `item` from storage into the hold (as goods), as far as storage has it and the hold
## has room. Ore stays at the station (ore only goes in); freight never moves. Returns the units moved.
static func transfer_to_ship(station: Station, ship: Ship, item: String, units: float) -> float:
	if units <= 0.0 or is_freight(item) or Economy.ORE_BLOCK.has(item):
		return 0.0
	var n := minf(minf(units, station.amount(item)), ship.units_room(item))
	if Ship.is_counted(item):
		n = floorf(n + 0.0001)
	if n <= 0.0:
		return 0.0
	# Out of the storage first, then aboard; what the hold did not take goes back.
	station.storage[item] = maxf(station.amount(item) - n, 0.0)
	var put := ship.put_goods(item, n)
	if put < n:
		station.storage[item] = station.amount(item) + (n - put)
	return put


## Moves up to `units` of `item` from the hold (goods first, then mined ore) into storage as far as storage
## capacity allows. Returns the units moved.
static func transfer_to_station(station: Station, ship: Ship, item: String, units: float) -> float:
	if units <= 0.0 or is_freight(item):
		return 0.0
	var n := minf(minf(units, ship.hold_units(item)), station.room(item))
	if Ship.is_counted(item):
		n = floorf(n + 0.0001)
	if n <= 0.0:
		return 0.0
	var taken := ship.take_hold(item, n)
	if taken <= 0.0:
		return 0.0
	station.storage[item] = station.amount(item) + taken
	return taken


# --- kits and blueprints -------------------------------------------------------------------------

## Kits a shipyard of `faction_id` sells to this player: Shipwrights all, others turret / laser / thruster /
## cargo; a kit of a faction-locked block only once the block is unlocked. Block ids in palette order.
static func kits_for(state: GameState, faction_id: String) -> Array[int]:
	var out: Array[int] = []
	var basic: Array[int] = [Blocks.TURRET, Blocks.LASER_M, Blocks.THRUSTER_M, Blocks.CARGO_M]
	for id: int in Economy.SHIP_PALETTE:
		if not Economy.KIT_ITEMS.has(id):
			continue
		if faction_id != "shipwrights" and not basic.has(id):
			continue
		if not state.unlocked_block(id):
			continue
		out.append(id)
	return out


static func kit_price(block_id: int) -> int:
	return maxi(1, roundi(Economy.value_cr(Economy.cost_of(block_id)) * Economy.KIT_MARKUP))


## Buys one kit into the hold. Returns "" or the reason.
static func buy_kit(state: GameState, ship: Ship, entry: Dictionary, block_id: int) -> String:
	var r := refusal(state, entry)
	if r != "":
		return r
	var item := Economy.kit_item(block_id)
	if item == "":
		return "Not for sale"
	if not kits_for(state, entry.get("faction", "") as String).has(block_id):
		return "Not sold here"
	var price := state.price(kit_price(block_id))
	if price > state.credits:
		return "Not enough credits (%d Cr)" % price
	if ship.goods_room() < 1.0:
		return "Hold full"
	ship.put_goods(item, 1.0)
	state.credits -= price
	_settled(state, entry, item, -1.0, price)
	return ""


## Name of a blueprint ref for the UI: "crane_spire" -> "Crane spire".
static func blueprint_title(ref: String) -> String:
	var s := ref.get_slice("/", ref.get_slice_count("/") - 1).replace("_", " ")
	return s.substr(0, 1).to_upper() + s.substr(1)


## Library key of a faction blueprint.
static func blueprint_key(faction_id: String, ref: String) -> String:
	return "%s/%s" % [faction_id, ref]


## Buys the blueprint of unlock row `row` of `faction`. Returns "" or the reason.
static func buy_blueprint(state: GameState, faction: FactionDef, row: Dictionary) -> String:
	if (row.get("kind", "") as String) != "blueprint":
		return "Not a blueprint"
	var key := blueprint_key(faction.id, row["ref"] as String)
	if state.owned_blueprints.has(key):
		return "Already owned"
	if not state.unlocked(faction.id, row):
		return "Needs %s %d" % [faction.display_name, row["rep"] as int]
	var price := row.get("price", 0) as int
	if price > state.credits:
		return "Not enough credits (%d Cr)" % price
	state.credits -= price
	state.owned_blueprints.append(key)
	return ""


# --- scan data -----------------------------------------------------------------------------------

## The entry of station `station_id` ("s<system>_<k>") from its system's content, {} when unknown.
static func entry_of(state: GameState, station_id: String) -> Dictionary:
	if Outposts.is_id(station_id):
		return Outposts.entry(state, station_id)
	if not station_id.begins_with("s") or station_id.find("_") < 2:
		return {}
	var sys := int(station_id.substr(1, station_id.find("_") - 1))
	if sys < 0 or sys >= state.galaxy.systems.size():
		return {}
	var def := SystemContent.describe(state.galaxy.get_system(sys), state.galaxy)
	for e in def.stations:
		if (e["id"] as String) == station_id:
			return e
	return {}


## System id of an NPC station or outpost id, -1 for "home" or junk.
static func system_of(station_id: String) -> int:
	if Outposts.is_id(station_id):
		return Outposts.system_of(station_id)
	if not station_id.begins_with("s") or station_id.find("_") < 2:
		return -1
	return int(station_id.substr(1, station_id.find("_") - 1))


## Whether `entry` buys scan data: Salvager outposts and trade posts.
static func buys_scan_data(entry: Dictionary) -> bool:
	var k := entry.get("kind", -1) as int
	return (entry.get("faction", "") as String) == "salvagers" \
		and (k == NpcStation.Kind.OUTPOST or k == NpcStation.Kind.TRADE_POST)


## Credits the unsold scans are worth: 250 per wreck times the ring of its system.
static func scan_value(state: GameState) -> int:
	var total := 0
	for wid in state.scans_unsold:
		total += _scan_credits(state, wid)
	return total


static func _scan_credits(state: GameState, wreck_id: String) -> int:
	var sys := system_of(wreck_id)
	if sys < 0 or sys >= state.galaxy.systems.size():
		return 0
	return 250 * maxi(state.galaxy.get_system(sys).ring, 1)


## Sells every unsold scan the hold has data for. {"count", "credits", "blueprints": Array[String]}. Each
## scan pays, gives the Salvagers +3 reputation and the wreck's section blueprint (once, "Recovered
## blueprint: ..."). Scans without data in the hold stay unsold.
static func sell_scan_data(state: GameState, ship: Ship, entry: Dictionary) -> Dictionary:
	var res := {"count": 0, "credits": 0, "blueprints": [] as Array[String]}
	if not buys_scan_data(entry) or refusal(state, entry) != "":
		return res
	var left := PackedStringArray()
	for wid in state.scans_unsold:
		if ship.hold_units(Economy.SCAN_DATA) < 0.999:
			left.append(wid)
			continue
		ship.take_hold(Economy.SCAN_DATA, 1.0)
		var cr := _scan_credits(state, wid)
		state.credits += cr
		state.add_rep("salvagers", 3)
		res["count"] = (res["count"] as int) + 1
		res["credits"] = (res["credits"] as int) + cr
		var e := entry_of(state, wid)
		var section := e.get("section", "") as String
		if section != "" and not state.owned_blueprints.has(section):
			state.owned_blueprints.append(section)
			(res["blueprints"] as Array[String]).append(section)
			if events != null and is_instance_valid(events):
				events.notify.emit("Recovered blueprint: %s" % blueprint_title(section), WorldEvents.Level.INFO, "")
	state.scans_unsold = left
	if (res["count"] as int) > 0 and events != null and is_instance_valid(events):
		events.traded.emit(entry.get("id", "") as String, Economy.SCAN_DATA, float(res["count"] as int), res["credits"] as int)
	return res


# --- names ---------------------------------------------------------------------------------------

const KIND_NAME: Array[String] = ["Trade post", "Shipyard", "Outpost", "Pirate nest", "Wreck"]


## "Vael Theta Shipyard" for the menus and notifications.
static func station_title(state: GameState, entry: Dictionary) -> String:
	var sys := system_of(entry.get("id", "") as String)
	var sname := state.galaxy.get_system(sys).name if sys >= 0 and sys < state.galaxy.systems.size() else "?"
	var k := entry.get("kind", 0) as int
	if k == NpcStation.Kind.OWN:
		return "%s %s" % [sname, entry.get("name", "Outpost") as String]
	var kname := KIND_NAME[k] if k >= 0 and k < KIND_NAME.size() else "Station"
	if k == NpcStation.Kind.OUTPOST and (entry.get("faction", "") as String) == "lumen":
		kname = "Gallery"
	return "%s %s" % [sname, kname]


## The one name of a station wherever it is shown: `station_title`, as the menu says it. A nest and a wreck are told
## by what they are, and so is a body without a place in the galaxy (a match, the inspector's stage).
static func name_of_station(state: GameState, entry: Dictionary, kind: int, faction_id: String) -> String:
	if kind == NpcStation.Kind.NEST or kind == NpcStation.Kind.WRECK or state == null \
			or system_of(entry.get("id", "") as String) < 0:
		return NestKinds.title(entry, kind, faction_id)
	return station_title(state, entry)


## Remembers what he carries to where: `item` is sold at the station `sell`, and got at `buy` first when it is named.
static func set_run(state: GameState, item: String, sell_id: String, buy_id := "") -> void:
	state.trade_run = {"item": item, "sell": sell_id, "buy": buy_id}


## The station the run points at now: the seller once the good is aboard, before that the shop. "" for none.
static func run_target(state: GameState, ship: Ship) -> String:
	if state == null or ship == null or state.trade_run.is_empty():
		return ""
	var held := ship.hold_units(state.trade_run["item"] as String) >= 1.0
	return state.trade_run["sell" if held else "buy"] as String


static func faction_name(faction_id: String) -> String:
	var f := Factions.get_def(faction_id)
	return f.display_name if f != null else "Independent"
