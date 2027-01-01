class_name Hangar
## The ships of the player beside the one he flies (docs/plan-sandbox-3-ships.md, lane H1): a list in `GameState.hangar`, plain
## data. Entry: {"id", "name", "state": "here" | "transit" | "lost" | "out", "system", "station", "arrives", "snap", "style", "debt",
## "sheet", "fee"} and "own", what he put into a hull that carries a debt (`BuildMode`), while there is some. A grid is
## decoded only when a ship is boarded, shown or changed. Functions that act return "" or the reason they did not, and a refusal
## changes nothing.

const MAX_SHIPS := 40
const HERE := "here"
const TRANSIT := "transit"
const LOST := "lost"
## A captain flies it (`Captains`).
const OUT := "out"
const BRING_CR_PER_GATE := 150
const BRING_S_PER_GATE := 90.0
const REBUILD_S := 60.0
const NAME_MAX := 40
## Share of what is left that a yard pays.
const SELL_SHARE := 0.5


# --- the list ------------------------------------------------------------------------------------

## Puts a ship on the list and returns its id, 0 when the list is full. `snap` is `SaveGame._ship_snapshot`; `sheet` is its
## `sheet_of` when the caller has it already (a large hull takes a while).
static func store(state: GameState, snap: Dictionary, name: String, system: int, station: String, style: int, debt := {}, sheet := {}) -> int:
	if state.hangar.size() >= MAX_SHIPS:
		return 0
	return _add(state, snap, name, system, station, style, debt, 0, sheet)["id"] as int


## A new entry without the cap: a ship he owns already is never turned away. `id` is kept when it is free.
static func _add(state: GameState, snap: Dictionary, name: String, system: int, station: String, style: int, debt: Dictionary,
		id := 0, sheet := {}) -> Dictionary:
	if id <= 0 or not find(state, id).is_empty():
		state.hangar_seq += 1
		id = state.hangar_seq
	var e := {"id": id, "name": name, "state": HERE, "system": system, "station": station, "arrives": 0.0,
		"snap": snap.duplicate(true), "style": style, "debt": debt.duplicate(), "sheet": sheet if not sheet.is_empty() else sheet_of(snap), "fee": 0}
	if name == "":
		e["name"] = _default_name(e["sheet"] as Dictionary, id)
	state.hangar.append(e)
	return e


static func _default_name(sheet: Dictionary, id: int) -> String:
	var cls := ShipClasses.get_def(sheet.get("class", "") as String)
	return "%s %d" % [cls.display_name if cls != null else "Ship", id]


static func find(state: GameState, id: int) -> Dictionary:
	for e in state.hangar:
		if (e["id"] as int) == id:
			return e
	return {}


## Ships lying at `station` ("home" or a station id), ready to board.
static func here(state: GameState, station: String) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for e in state.hangar:
		if e["state"] == HERE and e["station"] == station:
			out.append(e)
	return out


## Ships that lie at `station` or are on their way there.
static func lying_at(state: GameState, station: String) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for e in state.hangar:
		if e["station"] == station and (e["state"] == HERE or e["state"] == TRANSIT):
			out.append(e)
	return out


## A dock that is gone: every ship of the list that names it belongs to the home station from now on.
static func send_home(state: GameState, station: String) -> void:
	for e in state.hangar:
		if e["station"] == station:
			e["station"] = "home"
			e["system"] = state.galaxy.home_id


static func all(state: GameState) -> Array[Dictionary]:
	return state.hangar


## "home station", or the station and its system.
static func place_name(state: GameState, station: String) -> String:
	if station == "home":
		return state.home_title("home station")
	var entry := Trade.entry_of(state, station)
	if not entry.is_empty() and (entry["kind"] as int) == NpcStation.Kind.OWN:
		return "%s in %s" % [entry["name"], state.galaxy.get_system(Trade.system_of(station)).name]
	if entry.is_empty():
		return "a station"
	return Trade.station_title(state, entry)


# --- numbers -------------------------------------------------------------------------------------

## {"class", "length_m", "blocks", "blocks_full", "hp_share", "goods_cap", "ore_cap", "accel", "shield", "weapons", "value_cr"}.
static func sheet_of(snap: Dictionary) -> Dictionary:
	var r := SaveGame.restore_snapshot(snap)
	if r.is_empty():
		return {}
	var g := r["grid"] as VoxelGrid
	var design := r["design"] as VoxelGrid
	return _sheet(g, design if design != null else g, r["voxel_size"] as float)


## The sheet of a ship that flies now.
static func sheet_of_ship(ship: Ship) -> Dictionary:
	if ship == null or ship.grid == null:
		return {}
	return _sheet(ship.grid, ship.design if ship.design != null else ship.grid, ship.voxel_size)


static func _sheet(g: VoxelGrid, design: VoxelGrid, vs: float) -> Dictionary:
	var built := ShieldSystem._grid_bounds(design).size
	var length := built[built.max_axis_index()] * vs
	var m := DesignSheet.measure_grid(g, vs, true)
	var hp := 0.0
	for i in g.cells.size():
		if g.cells[i] != 0:
			hp += g.hp[i]
	var full := 0.0
	for id in design.cells:
		if id != 0:
			full += Blocks.HP[id]
	var cls := ShipClasses.hull_class(length, design.count)
	var goods := Tuning.UNLIMITED if Tuning.g().unlimited_hold else m["cargo"] as float
	return {"class": cls.id if cls != null else "", "length_m": length, "blocks": g.count, "blocks_full": design.count,
		"hp_share": clampf(hp / maxf(full, 1.0), 0.0, 1.0), "goods_cap": goods,
		"ore_cap": Tuning.UNLIMITED if Tuning.g().unlimited_hold else goods * Tuning.g().ore_hold_mult,
		"accel": m["accel"] as float, "shield": (m["shields"] as Dictionary)["capacity"] as float,
		"weapons": (m["turrets"] as Dictionary)["total"] as int, "value_cr": roundi(Economy.value_cr(_bill(g)))}


## What the blocks of `g` cost, item -> units, as taking them apart would give it back: a plain block its cost, a module its
## share of the module cost.
static func _bill(g: VoxelGrid) -> Dictionary:
	var out := {}
	var seen := {}
	for i in g.cells.size():
		if g.cells[i] == 0:
			continue
		var c := g.coords(i)
		if seen.has(c):
			continue
		var an := Modules.find_anchor(g, c)
		var id: int = g.cells[i]
		var share := 1.0
		if an == Modules.NONE:
			if Modules.is_filler(id):
				continue
		else:
			id = g.get_at(an.x, an.y, an.z)
			share = Modules.intact_fraction(g, an)
			for mc in Modules.module_cells(g, an):
				seen[mc] = true
		var cost := Economy.cost_of(id)
		for item: String in cost:
			out[item] = (out.get(item, 0.0) as float) + (cost[item] as float) * share
	return out


## The hull for a picture or a flight: {"grid", "design", "voxel_size", "cockpit", ...}, as `SaveGame.restore_ship` reads it.
static func blueprint(entry: Dictionary) -> Dictionary:
	var r := SaveGame.restore_snapshot(entry.get("snap", {}) as Dictionary)
	if r.is_empty():
		return {}
	var design := r["design"] as VoxelGrid
	var out := {"grid": r["grid"], "design": design if design != null else (r["grid"] as VoxelGrid).copy(), "voxel_size": r["voxel_size"],
		"cockpit": r["cockpit"], "cargo": r["cargo"], "goods": r["goods"], "mode": r["mode"],
		"kit": entry.get("style", FactionKits.PLAYER) as int, "own_design": true}
	out.merge(HullSkin.named_in(r))
	return out


# --- boarding ------------------------------------------------------------------------------------

static func board_refusal(main: Main, id: int) -> String:
	var why := ShipCommands.refusal(main)
	if why != "":
		return why
	var e := find(main.state, id)
	if e.is_empty():
		return "No such ship"
	why = _away(e)
	if why != "":
		return why
	if not is_instance_valid(main.player) or not main.player.alive:
		return "There is no ship to leave"
	if main.player.is_escape or (main.escape != null and main.escape.active()):
		return "Not from the escape shuttle"
	if main.jump != null and main.jump.state != JumpController.State.IDLE:
		return "Not while jumping"
	if main.docked_at != (e["station"] as String):
		return "Dock where that ship lies"
	if main.own_station(main.docked_at) == null:
		var st := main.npc_station_by_id(main.docked_at)
		if st == null or main.state.standing(st.faction_id) == GameState.Standing.HOSTILE:
			return "No boarding at a hostile station"
	var box := main.player.grid
	if maxi(box.sx, maxi(box.sy, box.sz)) > GridCodec.MAX_DIM or box.sx * box.sy * box.sz > GridCodec.MAX_CELLS:
		return "Your ship is too large to leave here"
	var sheet := e["sheet"] as Dictionary
	if sheet.is_empty():
		return "That ship cannot be read"
	# Mission freight always comes along, or the mission could not be finished.
	var freight := 0.0
	for item: String in main.player.goods:
		if item.begins_with(Economy.FREIGHT):
			freight += main.player.goods[item] as float
	if freight > 0.0:
		var room := sheet["goods_cap"] as float
		var aboard := (e["snap"] as Dictionary).get("goods", {}) as Dictionary
		for item: String in aboard:
			room -= (aboard[item] as float) * Ship.unit_volume(item)
		if freight > room + 0.001:
			return "Its hold is too small for your mission cargo"
	return ""


## Why `e` is not lying anywhere, "" when it is.
static func _away(e: Dictionary) -> String:
	if e["state"] == TRANSIT:
		return "That ship is still on its way"
	if e["state"] == LOST:
		return "That ship is lost: rebuild it first"
	if e["state"] == OUT:
		return "A captain flies that ship: call it back first"
	return ""


static func board(main: Main, id: int, take_cargo := true) -> String:
	var why := board_refusal(main, id)
	if why != "":
		return why
	var state := main.state
	var e := find(state, id)
	var bp := blueprint(e)
	if bp.is_empty():
		return "That ship cannot be read"
	var was := state.flown.duplicate(true)
	var old_style := state.styles.get("ship", FactionKits.PLAYER) as int
	var station := main.docked_at
	var mid := main.player.centre_world()
	var left := {}  # filled while both ships exist
	var s := ShipPark.replace(main, bp, bp["kit"] as int, func(from: Ship, to: Ship) -> void:
		to.load_design(bp["design"] as VoxelGrid)
		to.mode = bp["mode"] as int
		to.load_hold(bp["cargo"] as Dictionary, bp["goods"] as Dictionary)
		left["stayed"] = _move_hold(from, to, take_cargo)
		left["snap"] = main.save._ship_snapshot(from))
	_keep_docked(main, station, s, mid)
	_make_flown(state, e)
	var old := _add(state, left["snap"] as Dictionary, was.get("name", "") as String, state.current_system, station, old_style,
			was.get("debt", {}) as Dictionary, was.get("id", 0) as int)
	_carry_own(was, old)
	var text := "You are aboard %s" % (e["name"] as String)
	if not (left["stayed"] as PackedStringArray).is_empty():
		text += ". Left behind in %s: %s" % [old["name"], ", ".join(left["stayed"] as PackedStringArray)]
	main.events.notify.emit(text, WorldEvents.Level.INFO, "")
	return ""


## Takes entry `e` off the list: it is the ship he flies now.
static func _make_flown(state: GameState, e: Dictionary) -> void:
	Captains.unship(state, e["id"] as int)  # a captain's resting ship is taken from him
	state.hangar.erase(e)
	state.flown = {"id": e["id"], "name": e["name"], "debt": (e["debt"] as Dictionary).duplicate()}
	_carry_own(e, state.flown)
	state.styles["ship"] = e["style"]
	state.parked_from = ""


static func _carry_own(from: Dictionary, to: Dictionary) -> void:
	var own := from.get("own", {}) as Dictionary
	if not own.is_empty():
		to["own"] = own.duplicate()


## Moves mission freight, and with `take_cargo` whatever else fits, into the new hold. Returns what stayed, as text.
static func _move_hold(from: Ship, to: Ship, take_cargo: bool) -> PackedStringArray:
	var items: Array = from.goods.keys()
	# Freight first: the room for it was checked, other goods must not take it.
	items.sort_custom(func(a: String, b: String) -> bool: return a.begins_with(Economy.FREIGHT) and not b.begins_with(Economy.FREIGHT))
	var stayed := PackedStringArray()
	for item: String in items:
		var have := from.goods[item] as float
		if take_cargo or item.begins_with(Economy.FREIGHT):
			var want := have
			if Items.is_item(item):  # a part moves whole or not at all
				want = minf(have, to.units_room(item))
			from.take_hold(item, to.put_goods(item, want))
		var rest := from.goods.get(item, 0.0) as float
		if rest > 0.001:
			stayed.append("%d %s" % [ceili(rest - 0.001), Economy.item_name(item)])
	for id: int in from.cargo.keys():
		var units := from.cargo[id] as float
		var take := minf(units, to.ore_room()) if take_cargo else 0.0
		if take > 0.0:
			to.cargo[id] = (to.cargo.get(id, 0.0) as float) + take
			units -= take
			if units > 0.001:
				from.cargo[id] = units
			else:
				from.cargo.erase(id)
		if units > 0.001:
			stayed.append("%d %s" % [ceili(units - 0.001), Economy.item_name(Economy.ORE_ITEM[id] as String)])
	from.update_mass()
	from.note_full()
	to.update_mass()
	to.note_full()
	return stayed


## He stays docked: a ship of another size that ended up outside the range (a small one where a large one lay) goes to the
## closest clear place on the same side.
static func _keep_docked(main: Main, station: String, s: Ship, mid: Vector3) -> void:
	var body := main.dock_body(station)
	main.settle_at_dock(body, s)
	var docked := (body as Station).in_dock_range(s) if body is Station else (body as NpcStation).is_docked(s)
	if not docked:
		var c := body.com_world()
		s.global_position += c + (mid - c).normalized() - s.centre_world()   # from the middle outwards until it is clear
		s.reset_physics_interpolation()
		main.settle_at_dock(body, s)


# --- bring, sell, rebuild, rename ------------------------------------------------------------------

## {"cr", "seconds", "gates"}; {} when no way leads there.
static func bring_quote(state: GameState, id: int, to_system: int) -> Dictionary:
	var e := find(state, id)
	if e.is_empty() or e["state"] == LOST or e["state"] == OUT:
		return {}
	return tow_quote(state, e["system"] as int, to_system)


## {"cr", "seconds", "gates"} for having a ship taken from one system to another; {} when no way leads there.
static func tow_quote(state: GameState, from_system: int, to_system: int) -> Dictionary:
	var path := state.galaxy.route(from_system, to_system, state)
	if path.is_empty():
		return {}
	var gates := path.size() - 1
	return {"cr": state.price(gates * BRING_CR_PER_GATE), "seconds": 0.0 if state.creative else gates * BRING_S_PER_GATE,
			"gates": gates}


## A hull taken in `from_system` (`AdriftHull`) goes onto the list and is towed home for the fee of bringing a ship from
## there. "" when it is on its way, else why not; then nothing changed.
static func claim(state: GameState, snap: Dictionary, name: String, from_system: int, style: int, debt: Dictionary) -> String:
	if state.hangar.size() >= MAX_SHIPS:
		return "Your list of ships is full"
	var q := tow_quote(state, from_system, state.galaxy.home_id)
	if q.is_empty():
		return "No way leads home over open lanes"
	var cr := q["cr"] as int
	if cr > state.credits:
		return "Towing it home costs %d Cr and you have %d Cr" % [cr, state.credits]
	var e := find(state, store(state, snap, name, state.galaxy.home_id, "home", style, debt))
	state.credits -= cr
	if (q["seconds"] as float) > 0.0:
		e["state"] = TRANSIT
		e["arrives"] = state.world_time + (q["seconds"] as float)
	return ""


static func bring(state: GameState, id: int, to_system: int, station: String) -> String:
	var e := find(state, id)
	if e.is_empty():
		return "No such ship"
	var why := _away(e)
	if why != "":
		return why
	if station == "":
		return "Dock where it should go"
	if e["station"] == station:
		return "That ship lies here already"
	var q := bring_quote(state, id, to_system)
	if q.is_empty():
		return "No way leads there over open lanes"
	var cr := q["cr"] as int
	if cr > state.credits:
		return "Bringing it costs %d Cr and you have %d Cr" % [cr, state.credits]
	state.credits -= cr
	e["system"] = to_system
	e["station"] = station
	# A captain at rest goes with the ship.
	var c := Captains.of_ship(state, id)
	if not c.is_empty():
		c["at"] = station
	if (q["seconds"] as float) > 0.0:
		e["state"] = TRANSIT
		e["arrives"] = state.world_time + (q["seconds"] as float)
	return ""


static func sell_quote(state: GameState, id: int) -> int:
	var e := find(state, id)
	if e.is_empty() or e["state"] != HERE:
		return 0
	var value := (e["sheet"] as Dictionary).get("value_cr", 0) as float
	return maxi(floori(SELL_SHARE * (value - Economy.value_cr(e["debt"] as Dictionary))), 0) + _parts_cr(e)


## What the yard adds for the parts with tiers still fitted: what a shop that makes them would pay.
static func _parts_cr(e: Dictionary) -> int:
	var total := 0.0
	var grid := (e["snap"] as Dictionary).get("grid", {}) as Dictionary
	for row: Variant in grid.get("items", []) as Array:
		if row is Array and (row as Array).size() == 4:
			total += Items.value_cr(str((row as Array)[3])) * ItemShop.PAY_MADE
	return floori(total)


## Why ship `id` cannot be sold at `entry` (the yard's station entry, {} at home), "" when it can.
static func sell_refusal(state: GameState, id: int, entry: Dictionary) -> String:
	if id == 0 or id == (state.flown.get("id", 0) as int):
		return "You cannot sell the ship you fly"
	var e := find(state, id)
	if e.is_empty():
		return "No such ship"
	var why := _away(e)
	if why != "":
		return why
	if not entry.is_empty() and not HullMarket.open(entry):
		return "Only a yard buys ships"
	if e["station"] != (entry.get("id", "home") as String):
		return "That ship does not lie here"
	var snap := e["snap"] as Dictionary
	for hold: Dictionary in [snap.get("cargo", {}), snap.get("goods", {})]:
		for k: Variant in hold:
			if (hold[k] as float) > 0.001:
				return "Empty its hold first"
	return ""


static func sell(state: GameState, id: int, entry: Dictionary) -> String:
	var why := sell_refusal(state, id, entry)
	if why != "":
		return why
	state.credits += sell_quote(state, id)
	state.hangar.erase(find(state, id))
	return ""


## Strikes a lost ship off the list: he will not have it rebuilt.
static func give_up(state: GameState, id: int) -> String:
	var e := find(state, id)
	if e.is_empty():
		return "No such ship"
	if e["state"] != LOST:
		return "Only a lost ship is given up"
	state.hangar.erase(e)
	return ""


static func rebuild(state: GameState, id: int) -> String:
	var e := find(state, id)
	if e.is_empty():
		return "No such ship"
	if e["state"] != LOST:
		return "Only a lost ship is rebuilt"
	var fee := state.price(e["fee"] as int)
	if fee > state.credits:
		return "Rebuilding costs %d Cr and you have %d Cr" % [fee, state.credits]
	state.credits -= fee
	e["state"] = TRANSIT
	e["system"] = state.galaxy.home_id
	e["station"] = "home"
	e["arrives"] = state.world_time + REBUILD_S
	e["fee"] = 0
	return ""


## `id` 0 names the ship he flies.
static func rename(state: GameState, id: int, name: String) -> String:
	name = name.strip_edges()
	if name == "":
		return "Give it a name"
	if name.length() > NAME_MAX:
		return "That name is too long"
	if id == 0:
		if state.flown.is_empty():
			state.hangar_seq += 1
			state.flown = {"id": state.hangar_seq, "name": name, "debt": {}}
		state.flown["name"] = name
		return ""
	var e := find(state, id)
	if e.is_empty():
		return "No such ship"
	e["name"] = name
	return ""


## Once a second: entries that arrived or were rebuilt since the last call.
static func tick(state: GameState) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for e in state.hangar:
		if e["state"] == TRANSIT and state.world_time >= (e["arrives"] as float):
			e["state"] = HERE
			e["arrives"] = 0.0
			out.append(e)
	return out


# --- loss ----------------------------------------------------------------------------------------

## The ship he flies is gone (`Escape`): it goes on the list as lost, with its design (whole, hold empty), its debt and the
## fee of its rebuild. Returns the entry; the caller puts him into another ship (`take` or `starter`). `skin` is its
## `HullSkin.record`.
static func lose(state: GameState, design: VoxelGrid, voxel_size: float, cockpit: Vector3, mode: int, fee: int,
		skin := {}) -> Dictionary:
	var whole := design.copy()
	for i in whole.cells.size():
		if whole.cells[i] != 0:
			whole.hp[i] = Blocks.HP[whole.cells[i]]
	var encoded := GridCodec.encode(whole)
	var snap := {"grid": encoded, "design": encoded, "voxel_size": voxel_size, "cockpit": GridCodec.vec_out(cockpit),
		"cargo": {}, "goods": {}, "mode": mode, "team": 0, "system_version": SystemDef.VERSION}
	snap.merge(skin)
	var e := _add(state, snap, state.flown.get("name", "") as String, state.current_system, "",
			state.styles.get("ship", FactionKits.PLAYER) as int, state.flown.get("debt", {}) as Dictionary,
			state.flown.get("id", 0) as int)
	_carry_own(state.flown, e)
	e["state"] = LOST
	e["fee"] = fee
	state.flown = {}
	return e


## He moves into the listed ship `e` after a loss; returns its `blueprint`, {} (and it stays listed) when it cannot be read.
static func take(state: GameState, e: Dictionary) -> Dictionary:
	var bp := blueprint(e)
	if not bp.is_empty():
		_make_flown(state, e)
	return bp


## He gets the free starter hull. It owes for all of itself: taken apart or sold it brings nothing, so losing ships is no
## source of money.
static func starter(state: GameState) -> Dictionary:
	var bp := Blueprints.player()
	state.hangar_seq += 1
	state.flown = {"id": state.hangar_seq, "name": "Starter", "debt": _bill(bp["grid"] as VoxelGrid)}
	state.styles["ship"] = FactionKits.PLAYER
	state.parked_from = ""
	return bp


# --- debt ----------------------------------------------------------------------------------------

## A refund of `units` of `item` for ship `flown` (`GameState.flown`): what he put into the hull himself comes back whole, the
## rest pays the debt first. {"rest": units that come back, "own": of them his own, "debt": units the debt took}.
static func refund_split(flown: Dictionary, item: String, units: float) -> Dictionary:
	var own := flown.get("own", {}) as Dictionary
	var mine := clampf(own.get(item, 0.0) as float, 0.0, units)
	if mine > 0.0:
		add_own(flown, item, -mine)
	var over := pay_debt(flown["debt"] as Dictionary, item, units - mine)
	return {"rest": mine + over, "own": mine, "debt": units - mine - over}


## He put `units` of `item` into a hull with a debt (negative: took them out again).
static func add_own(flown: Dictionary, item: String, units: float) -> void:
	var own := flown.get_or_add("own", {}) as Dictionary
	own[item] = (own.get(item, 0.0) as float) + units
	if (own[item] as float) <= 0.0001:
		own.erase(item)
	if own.is_empty():
		flown.erase("own")


## What build mode still owes for a used hull before a refund reaches the storage: takes from `debt` and returns the rest.
static func pay_debt(debt: Dictionary, item: String, units: float) -> float:
	var owed := debt.get(item, 0.0) as float
	var paid := clampf(units, 0.0, owed)
	if paid <= 0.0:
		return units
	if owed - paid <= 0.0001:
		debt.erase(item)
	else:
		debt[item] = owed - paid
	return units - paid
