class_name UiCommands
extends RefCounted
## The commands behind the station menu, the mission screens, the mode keys and build mode (docs/plan-mp-stage1.md
## 1.3b, rules MP2/MP3/MP9). The seat is the actor, `ship` = `seat.ship`; credits and reputation stay on the shared
## record (`seat.record`, stage 1 = the owner's). The execute side is a set of static functions over a `Ctx`, so the
## station menu can run exactly the same code when it sits without a Main (test scenes); with a Main it always goes
## through `Commands.submit(.., "ui")`. `install()` is the single registration point (Commands.setup calls it).

const ITEM_MAX := 64

## What an execute function needs, taken from Main for a seat (or given explicitly by a menu test).
class Ctx extends RefCounted:
	var state: GameState
	var ship: Ship
	var board: MissionBoard
	var home: Station
	var station_id := ""
	## The acting player (`seat.owner_id`); "local" for a menu without a seat.
	var owner_id := "local"

	func _init(gs: GameState, s: Ship, b: MissionBoard, h: Station, sid: String) -> void:
		state = gs
		ship = s
		board = b
		home = h
		station_id = sid

	func entry() -> Dictionary:
		return Trade.entry_of(state, station_id) if station_id != "" and station_id != "home" else {}

	func info() -> SystemInfo:
		var sys := Trade.system_of(station_id)
		if sys < 0 or sys >= state.galaxy.systems.size():
			return null
		return state.galaxy.get_system(sys)


static func install(cmds: Commands, m: Main) -> void:
	var st := {"station": {"type": "station"}}   # optional: defaults to where the seat is docked
	var item := {"type": "string", "required": true, "min": 1, "max": ITEM_MAX}
	var trade_args := {"item": item, "units": {"type": "float", "min": 0.0, "max": 1000000.0}}
	trade_args.merge(st)
	cmds.register("sell", {"level": "L1", "summary": "Sell goods or mined ore from the hold at the station you are docked at (units 0 = all).",
		"args": trade_args}, _v_trade.bind(m), _x_sell.bind(m))
	var buy_args := trade_args.duplicate(true)
	buy_args["max_price"] = {"type": "int", "min": 0, "max": 2000000000}
	cmds.register("buy", {"level": "L1", "summary": "Buy goods into the hold (units 0 = as many as stock, credits and hold allow; max_price = most credits you pay for the batch, 0 = any).",
		"args": buy_args}, _v_trade.bind(m), _x_buy.bind(m))
	cmds.register("repair", {"level": "L1", "summary": "Repair the ship at a shipyard for the quoted price.", "args": st.duplicate(true)},
		_v_trade.bind(m), _x_repair.bind(m))
	var kit_args := {"block": {"type": "int", "required": true, "min": 1, "max": 255}}
	kit_args.merge(st)
	cmds.register("buy_kit", {"level": "L1", "summary": "Buy one module kit at a shipyard into the hold.", "args": kit_args},
		_v_trade.bind(m), _x_buy_kit.bind(m))
	var bp_args := {"faction": {"type": "string", "required": true, "min": 1, "max": ITEM_MAX},
		"ref": {"type": "string", "required": true, "min": 1, "max": 128}}
	bp_args.merge(st)
	cmds.register("buy_blueprint", {"level": "L1", "summary": "Buy a faction blueprint the reputation has unlocked.", "args": bp_args},
		_v_trade.bind(m), _x_buy_blueprint.bind(m))
	cmds.register("sell_scans", {"level": "L1", "summary": "Sell all unsold scan data the hold carries.", "args": st.duplicate(true)},
		_v_trade.bind(m), _x_sell_scans.bind(m))
	cmds.register("move_cargo", {"level": "L1", "summary": "Move goods between the hold and the home station storage (units 0 = all).",
		"args": {"item": item, "units": {"type": "float", "min": 0.0, "max": 1000000.0},
			"to": {"type": "enum", "required": true, "values": ["station", "ship"]}}},
		_v_move.bind(m), _x_move.bind(m))
	var ms := st.duplicate(true)
	var accept_args := {"offer": {"type": "string", "required": true, "min": 1, "max": 128}}
	accept_args.merge(ms)
	cmds.register("accept_mission", {"level": "L1", "summary": "Take a mission offer of the station you are docked at (owner only).",
		"args": accept_args}, _v_mission.bind(m), _x_accept.bind(m))
	if HeadsPlayer.wanted():   # off by default: the command catalogue of a normal game does not change
		cmds.register("faction_reply", {"level": "L1", "summary": "Answer a faction's message with one of its buttons (owner only).",
			"args": {"msg": {"type": "int", "required": true, "min": 1},
				"choice": {"type": "string", "required": true, "min": 1, "max": 16}}},
			_v_faction_reply.bind(m), _x_faction_reply.bind(m))
	cmds.register("abandon_mission", {"level": "L1", "summary": "Give a mission up: -2 reputation (owner only).",
		"args": {"mission": {"type": "int", "required": true, "min": 1}}}, _v_mission.bind(m), _x_abandon.bind(m))
	cmds.register("deliver_mission", {"level": "L1", "summary": "Hand in a mission; ship orders name a saved blueprint in clip (owner only).",
		"args": {"mission": {"type": "int", "required": true, "min": 1}, "clip": {"type": "string", "min": 1, "max": MAX_CLIP_PATH}}},
		_v_mission.bind(m), _x_deliver.bind(m))
	cmds.register("deliver_contract", {"level": "L1", "summary": "Hand in a saved blueprint for a build contract at the home station: pays its credits and reputation once (owner only).",
		"args": {"contract": {"type": "string", "required": true, "min": 1, "max": ITEM_MAX},
			"clip": {"type": "string", "required": true, "min": 1, "max": MAX_CLIP_PATH}}},
		_v_contract.bind(m), _x_contract.bind(m))
	cmds.register("set_mode", {"level": "L1", "summary": "Switch the ship between mining and combat mode (no-op when already there).",
		"args": {"mode": {"type": "enum", "required": true, "values": ["mining", "combat"]}}}, _v_ship.bind(m), _x_set_mode.bind(m))
	cmds.register("set_turret_mode", {"level": "L1", "summary": "Set the ship's auto weapons: auto, defend (only answer attackers) or hold fire.",
		"args": {"mode": {"type": "enum", "required": true, "values": TURRET_MODES}}}, _v_ship.bind(m), _x_set_turret.bind(m))
	cmds.register("hangar_mode", {"level": "L1", "summary": "Set what the ship's hangar drones do: auto (launch at hostiles), defend (launch when the ship is hit) or dock (recall and stay in).",
		"args": {"mode": {"type": "enum", "required": true, "values": HANGAR_MODES}}}, _v_hangar.bind(m), _x_hangar_mode.bind(m))
	cmds.register("target_subsystem", {"level": "L1", "summary": "Pick the subsystem of the target (ship in the reticle or picked pirate nest) your guns, turrets and drones aim at: idx is \"next\" (the next kind: thrusters, shields, weapons, hangars, jump drive; then none), \"none\" or an anchor index from the target's list.",
		"args": {"idx": {"type": "string", "required": true, "min": 1, "max": 12}}}, _v_ship.bind(m), _x_target_sub.bind(m))
	var target := {"type": "enum", "required": true, "values": ["ship", "station"]}
	cmds.register("build.place", {"level": "L1", "summary": "Place blocks at home in one batch: cells with ids (and optional rots, paints) on the ship or the station (owner only).",
		"args": {"target": target, "cells": {"type": "cells", "required": true},
			"ids": {"type": "ints", "required": true, "min": 1, "max": 255},
			"rots": {"type": "ints", "min": 0, "max": 255}, "paints": {"type": "ints", "min": 0, "max": 255}}},
		_v_build.bind(m), _x_build_place.bind(m))
	cmds.register("build.remove", {"level": "L1", "summary": "Remove the blocks in these cells (whole modules go together) from the ship or the station (owner only).",
		"args": {"target": target, "cells": {"type": "cells", "required": true}}}, _v_build.bind(m), _x_build_remove.bind(m))
	cmds.register("build.paint", {"level": "L1", "summary": "Paint the blocks in these cells with a colour index (owner only).",
		"args": {"target": target, "cells": {"type": "cells", "required": true},
			"paint": {"type": "int", "required": true, "min": 0, "max": maxi(Blocks.PAINT.size() - 1, 0)}}},
		_v_build.bind(m), _x_build_paint.bind(m))
	cmds.register("build.undo", {"level": "L1", "summary": "Undo the last build edit of the ship or the station: blocks and storage go back exactly (owner only).",
		"args": {"target": target}}, _v_build.bind(m), _x_build_undo.bind(m))
	cmds.register("build.redo", {"level": "L1", "summary": "Redo the last undone build edit of the ship or the station (owner only).",
		"args": {"target": target}}, _v_build.bind(m), _x_build_redo.bind(m))


const MAX_CLIP_PATH := 256
const TURRET_MODES: Array[String] = ["auto", "defend", "hold"]
## In the order of `HangarSystem.Mode` (AUTO, DEFEND, DOCK).
const HANGAR_MODES: Array[String] = ["auto", "defend", "dock"]


# --- seat checks (validate) --------------------------------------------------------------------

static func _live_ship(seat: PlayerSession) -> Ship:
	var s := seat.ship
	return s if s != null and is_instance_valid(s) and s.alive else null


static func _owner_only(m: Main, seat: PlayerSession) -> CmdResult:
	if not CoreCommands.owner_acts(m, seat):
		return CmdResult.fail("not_allowed", "Missions are flown with the owner's ship in stage 1.")
	return null


static func _docked_check(seat: PlayerSession, args: Dictionary) -> CmdResult:
	if seat.docked_at == "":
		return CmdResult.fail("not_docked", "You are not docked.")
	if args.has("station") and (args["station"] as String) != seat.docked_at:
		return CmdResult.fail("not_docked", "You are not docked there.")
	return null


static func _v_trade(seat: PlayerSession, args: Dictionary, _m: Main) -> CmdResult:
	if _live_ship(seat) == null:
		return CmdResult.fail("no_ship", "You have no ship.")
	return _docked_check(seat, args)


static func _v_move(seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	if _live_ship(seat) == null:
		return CmdResult.fail("no_ship", "You have no ship.")
	var why := _docked_check(seat, args)
	if why != null:
		return why
	if m.own_station(seat.docked_at) == null:   # the home or an outpost
		return CmdResult.fail("refused", "Cargo moves only at the home station.")
	return null


static func _v_mission(seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	var why := _owner_only(m, seat)
	if why != null:
		return why
	if _live_ship(seat) == null:
		return CmdResult.fail("no_ship", "You have no ship.")
	if args.has("offer"):
		return _docked_check(seat, args)
	return null


static func _v_faction_reply(seat: PlayerSession, _args: Dictionary, m: Main) -> CmdResult:
	return _owner_only(m, seat)


static func _x_faction_reply(seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	return HeadsPlayer.reply(m, seat, args["msg"] as int, args["choice"] as String)


static func _v_contract(seat: PlayerSession, _args: Dictionary, m: Main) -> CmdResult:
	var why := _owner_only(m, seat)
	if why != null:
		return why
	if _live_ship(seat) == null:
		return CmdResult.fail("no_ship", "You have no ship.")
	if seat.docked_at != "home":
		return CmdResult.fail("refused", "Contracts are handed in at the home station.")
	return null


static func _v_ship(seat: PlayerSession, _args: Dictionary, _m: Main) -> CmdResult:
	return null if _live_ship(seat) != null else CmdResult.fail("no_ship", "You have no ship.")


## Needs a live ship that carries a hangar anchor (the controller's G key sends nothing otherwise).
static func _v_hangar(seat: PlayerSession, _args: Dictionary, _m: Main) -> CmdResult:
	var s := _live_ship(seat)
	if s == null:
		return CmdResult.fail("no_ship", "You have no ship.")
	if Modules.anchors(s.grid, Blocks.HANGAR_S).is_empty():
		return CmdResult.fail("refused", "This ship has no hangar.")
	return null


static func _v_build(seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	if not CoreCommands.is_captain(m, seat):
		if not WorldGate.is_deputy(m, seat):
			return CmdResult.fail("not_allowed", "Only the owner builds in stage 1.")
		return _deputy_site(seat, args, m)
	if m.build == null:
		return CmdResult.fail("internal", "Build mode is not available.")
	return m.build.site_error(args["target"] as String)


## The world's deputy builds on the station he is docked at. The owner's ship and its range, which `BuildMode.site_error`
## asks about, do not matter.
static func _deputy_site(seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	if m.build == null:
		return CmdResult.fail("internal", "Build mode is not available.")
	if args["target"] != "station":
		return CmdResult.fail("not_allowed", "The deputy builds on the station only.")
	if _live_ship(seat) == null:
		return CmdResult.fail("no_ship", "You have no ship.")
	if seat.docked_at != "home":
		return CmdResult.fail("not_docked", "Dock at home to build.")
	if not is_instance_valid(m.station) or not m.station.is_inside_tree() or not m.station.is_alive():
		return CmdResult.fail("not_docked", "The station is lost")
	if m.jump != null and m.jump.state != JumpController.State.IDLE:
		return CmdResult.fail("refused", "No building while jumping")
	return null


static func ctx_of(m: Main, seat: PlayerSession) -> Ctx:
	var own := m.own_station(seat.docked_at)   # an outpost's storage and workshop while he lies there
	var c := Ctx.new(m.state, seat.ship, m.missions, own if own != null else m.station, seat.docked_at)
	c.owner_id = seat.owner_id
	return c


# --- trade (execute) ---------------------------------------------------------------------------

static func _trade_data(c: Ctx, item: String, units: float, credits: int) -> Dictionary:
	return {"station": c.station_id, "item": item, "units": units, "credits": credits, "balance": c.state.credits}


static func _x_sell(seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	return sell(ctx_of(m, seat), args)


static func sell(c: Ctx, args: Dictionary) -> CmdResult:
	var item := args["item"] as String
	var entry := c.entry()
	if entry.is_empty():
		return CmdResult.fail("refused", "There is no market here.")
	var want := args.get("units", 0.0) as float
	var units := want if want > 0.0 else c.ship.hold_units(item)
	var why := Trade.sell_problem(c.state, c.ship, entry, c.info(), item, units)
	if why != "":
		return CmdResult.fail("refused", why)
	var cr := Trade.sell(c.state, c.ship, entry, c.info(), item, units, c.owner_id)
	return CmdResult.success(_trade_data(c, item, units, cr))


static func _x_buy(seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	return buy(ctx_of(m, seat), args)


static func buy(c: Ctx, args: Dictionary) -> CmdResult:
	var item := args["item"] as String
	var entry := c.entry()
	if entry.is_empty():
		return CmdResult.fail("refused", "There is no market here.")
	var want := args.get("units", 0.0) as float
	var units := want
	if want <= 0.0:
		units = StationMenu.max_buy_units(c.state, entry, c.info(), c.ship, item)
	if units < 1.0:
		var none := Trade.buy_problem(c.state, c.ship, entry, c.info(), item, 1.0)   # not even one: why
		return CmdResult.fail("refused", none if none != "" else "Cannot buy less than 1 unit.")
	var why := Trade.buy_problem(c.state, c.ship, entry, c.info(), item, units)
	if why != "":
		return CmdResult.fail("refused", why)
	var limit := args.get("max_price", 0) as int
	if limit > 0:
		var quote := ceili(Market.batch_total(c.state, entry, c.info(), item, units, true))
		if quote > limit:
			return CmdResult.fail("refused", "The price is %d Cr, above your limit of %d Cr" % [quote, limit])
	var cr := Trade.buy(c.state, c.ship, entry, c.info(), item, units, c.owner_id)
	return CmdResult.success(_trade_data(c, item, units, cr))


static func _x_repair(seat: PlayerSession, _args: Dictionary, m: Main) -> CmdResult:
	return repair(ctx_of(m, seat))


static func repair(c: Ctx) -> CmdResult:
	if not StationMenu.tabs_for(c.entry(), c.station_id).has("Shipyard"):
		return CmdResult.fail("refused", "There is no shipyard here.")
	var price := c.state.price(ShipRepair.quote(c.ship).get("credits", 0) as int)
	var why := ShipRepair.refusal(c.state, c.ship)
	if why != "":
		return CmdResult.fail("refused", why)
	ShipRepair.apply(c.state, c.ship)
	return CmdResult.success({"station": c.station_id, "credits": price, "balance": c.state.credits})


static func _x_buy_kit(seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	return buy_kit(ctx_of(m, seat), args)


static func buy_kit(c: Ctx, args: Dictionary) -> CmdResult:
	var block := args["block"] as int
	var entry := c.entry()
	if entry.is_empty():
		return CmdResult.fail("refused", "There is no market here.")
	var why := Trade.buy_kit(c.state, c.ship, entry, block)
	if why != "":
		return CmdResult.fail("refused", why)
	var item := Economy.kit_item(block)
	return CmdResult.success({"station": c.station_id, "block": block, "item": item, "units": 1.0,
		"credits": c.state.price(Trade.kit_price(block)), "balance": c.state.credits})


static func _x_buy_blueprint(seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	return buy_blueprint(ctx_of(m, seat), args)


static func buy_blueprint(c: Ctx, args: Dictionary) -> CmdResult:
	var f := Factions.get_def(args["faction"] as String)
	if f == null:
		return CmdResult.fail("invalid_target", "No such faction.")
	var entry := c.entry()
	if entry.is_empty() or (entry.get("faction", "") as String) != f.id:
		return CmdResult.fail("refused", "This station does not sell that faction's blueprints.")
	var ref := args["ref"] as String
	var row: Dictionary = {}
	for r_v: Variant in f.unlocks:
		var r := r_v as Dictionary
		if (r["kind"] as String) == "blueprint" and (r["ref"] as String) == ref:
			row = r
	if row.is_empty():
		return CmdResult.fail("invalid_target", "No such blueprint.")
	var why := Trade.buy_blueprint(c.state, f, row)
	if why != "":
		return CmdResult.fail("refused", why)
	return CmdResult.success({"station": c.station_id, "faction": f.id, "ref": ref, "credits": row.get("price", 0) as int,
		"balance": c.state.credits})


static func _x_sell_scans(seat: PlayerSession, _args: Dictionary, m: Main) -> CmdResult:
	return sell_scans(ctx_of(m, seat))


static func sell_scans(c: Ctx) -> CmdResult:
	var entry := c.entry()
	if entry.is_empty():
		return CmdResult.fail("refused", "There is no market here.")
	var res := Trade.sell_scan_data(c.state, c.ship, entry)
	if (res["count"] as int) <= 0:
		return CmdResult.fail("refused", "You have no scan data to sell: scan a wreck first.")
	return CmdResult.success({"station": c.station_id, "count": res["count"] as int, "credits": res["credits"] as int,
		"balance": c.state.credits, "blueprints": (res["blueprints"] as Array[String]).duplicate()})


static func _x_move(seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	return move_cargo(ctx_of(m, seat), args)


static func move_cargo(c: Ctx, args: Dictionary) -> CmdResult:
	var item := args["item"] as String
	if c.home == null or not is_instance_valid(c.home):
		return CmdResult.fail("refused", "The home station is gone.")
	var want := args.get("units", 0.0) as float
	var n := want if want > 0.0 else 1.0e9
	var to_station := (args["to"] as String) == "station"
	var why := Trade.transfer_problem(c.home, c.ship, item, to_station)
	if why != "":
		return CmdResult.fail("refused", why)
	var moved := Trade.transfer_to_station(c.home, c.ship, item, n) if to_station else Trade.transfer_to_ship(c.home, c.ship, item, n)
	return CmdResult.success({"item": item, "units": moved, "to": args["to"]})


# --- missions (execute) ------------------------------------------------------------------------

static func _x_accept(seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	return accept_mission(ctx_of(m, seat), args)


static func accept_mission(c: Ctx, args: Dictionary) -> CmdResult:
	if c.board == null:
		return CmdResult.fail("refused", "No mission board.")
	var uid := args["offer"] as String
	var offer: Dictionary = {}
	for o in c.board.offers(c.station_id):
		if (o.get("uid", "") as String) == uid:
			offer = o
	if offer.is_empty():
		return CmdResult.fail("invalid_target", "Offer is gone")
	var why := c.board.accept(offer, c.owner_id)
	if why != "":
		return CmdResult.fail("refused", why)
	return CmdResult.success({"mission": c.state.mission_seq, "title": offer.get("title", "") as String})


static func _x_abandon(seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	return abandon_mission(ctx_of(m, seat), args)


static func abandon_mission(c: Ctx, args: Dictionary) -> CmdResult:
	if c.board == null:
		return CmdResult.fail("refused", "No mission board.")
	var id := args["mission"] as int
	if c.board.find(id).is_empty():
		return CmdResult.fail("invalid_target", "No such mission")
	c.board.abandon(id)
	return CmdResult.success({"mission": id})


static func _x_deliver(seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	return deliver_mission(ctx_of(m, seat), args)


static func deliver_mission(c: Ctx, args: Dictionary) -> CmdResult:
	if c.board == null:
		return CmdResult.fail("refused", "No mission board.")
	var id := args["mission"] as int
	var mission := c.board.find(id)
	if mission.is_empty():
		return CmdResult.fail("invalid_target", "No such mission")
	var clip: VoxelClip = null
	if (mission["kind"] as String) == "ship_order":
		var path := args.get("clip", "") as String
		if path == "":
			return CmdResult.fail("bad_args", "This order needs a saved blueprint in 'clip'.")
		var listed := false
		for e in BlueprintStore.list():
			listed = listed or (e["path"] as String) == path
		if not listed:
			return CmdResult.fail("invalid_target", "No such saved blueprint.")
		clip = BlueprintStore.load_clip(path)
	elif args.has("clip"):
		return CmdResult.fail("bad_args", "Only ship orders take a clip.")
	var why := c.board.deliver(id, clip, c.owner_id)
	if why != "":
		return CmdResult.fail("refused", why)
	return CmdResult.success({"mission": id, "completed": c.board.find(id).is_empty()})


static func _x_contract(seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	return deliver_contract(ctx_of(m, seat), args)


## Pays a contract for a saved blueprint (`Contracts.deliver`): credits and reputation once, nothing when a requirement
## fails (the reason lists every failed one). Data: the contract, the credits and reputation paid, what it opened.
static func deliver_contract(c: Ctx, args: Dictionary) -> CmdResult:
	var id := args["contract"] as String
	var contract := Contracts.find(id)
	if contract.is_empty():
		return CmdResult.fail("invalid_target", "No such contract")
	var path := args["clip"] as String
	# Only the player's own saved designs count: the shipped examples and faction blueprints (example = true) would
	# pay two of the three contracts in a fresh game without any design work.
	var listed := false
	for e in BlueprintStore.list():
		listed = listed or ((e["path"] as String) == path and not (e["example"] as bool))
	if not listed:
		return CmdResult.fail("invalid_target", "No such saved blueprint of your own.")
	var fid := contract["faction"] as String
	var before := c.state.rep(fid)
	var why := Contracts.deliver(c.state, id, BlueprintStore.load_clip(path))
	if why != "":
		return CmdResult.fail("refused", why)
	var opened := Contracts.opens(contract, before)
	var text := "Contract delivered: +%d Cr, %s +%d" % [contract["reward_cr"] as int, Trade.faction_name(fid), contract["reward_rep"] as int]
	if not opened.is_empty():
		text += ", unlocked: " + ", ".join(opened)
	if c.board != null and c.board.events != null:
		c.board.events.notify.emit(text, WorldEvents.Level.INFO, "mission_log")
	return CmdResult.success({"contract": id, "credits": contract["reward_cr"] as int, "rep": contract["reward_rep"] as int,
		"faction": fid, "opened": opened, "balance": c.state.credits, "text": text})


# --- modes -------------------------------------------------------------------------------------

static func _x_set_mode(seat: PlayerSession, args: Dictionary, _m: Main) -> CmdResult:
	return set_mode(seat.ship, args["mode"] as String)


## Idempotent: already in (or switching to) that mode answers ok with `changed` false. A switch under way to the other
## mode answers `busy`.
static func set_mode(ship: Ship, mode: String) -> CmdResult:
	var want := Ship.Mode.COMBAT if mode == "combat" else Ship.Mode.MINING
	var switching := ship.mode_timer > 0.0
	var effective := (Ship.Mode.COMBAT if ship.mode == Ship.Mode.MINING else Ship.Mode.MINING) if switching else ship.mode
	if effective == want:
		return CmdResult.success({"mode": mode, "changed": false})
	if switching:
		return CmdResult.fail("busy", "The ship is still switching modes.")
	ship.toggle_mode()
	return CmdResult.success({"mode": mode, "changed": true}, Tuning.g().mode_switch_time)


static func _x_set_turret(seat: PlayerSession, args: Dictionary, _m: Main) -> CmdResult:
	return set_turret_mode(seat.ship, args["mode"] as String)


static func set_turret_mode(ship: Ship, mode: String) -> CmdResult:
	var want := TURRET_MODES.find(mode)
	var changed := ship.turret_mode != want
	ship.turret_mode = want
	return CmdResult.success({"mode": mode, "changed": changed})


static func turret_mode_name(mode: int) -> String:
	return TURRET_MODES[posmod(mode, TURRET_MODES.size())]


static func _x_hangar_mode(seat: PlayerSession, args: Dictionary, _m: Main) -> CmdResult:
	return set_hangar_mode(seat.ship, args["mode"] as String)


## Idempotent: the mode already set answers ok with `changed` false. The drones follow it on their next think.
static func set_hangar_mode(ship: Ship, mode: String) -> CmdResult:
	var want := HANGAR_MODES.find(mode)
	var hs := HangarSystem.attach(ship)
	if hs == null:
		return CmdResult.fail("refused", "This ship has no hangar.")
	var changed := hs.mode != want
	hs.set_mode(want)
	return CmdResult.success({"mode": mode, "changed": changed})


static func hangar_mode_name(mode: int) -> String:
	return HANGAR_MODES[posmod(mode, HANGAR_MODES.size())]


static func _x_target_sub(seat: PlayerSession, args: Dictionary, _m: Main) -> CmdResult:
	return target_subsystem(seat.ship, args["idx"] as String)


## Stage 2(a) track D (docs/plan-hangar.md): the choice lives in `Ship.target_sub`, the game code computes the aim point from it.
## Idempotent for "none"; "next" and an index need a target in the reticle.
static func target_subsystem(ship: Ship, idx: String) -> CmdResult:
	var why: Array[String] = []
	var r: Variant = Subsystems.choose(ship, idx, why)
	if r == null:
		return CmdResult.fail("invalid_target", why[0])
	var i := r as int
	var kind := -1
	if i >= 0 and Subsystems.focus(ship) != null:
		kind = Subsystems.kind_of(Subsystems.focus(ship).grid.cells[i])
	return CmdResult.success({"idx": i, "kind": Subsystems.kind_name(kind) if kind >= 0 else "none"})


# --- build (execute side lives in BuildMode) -----------------------------------------------------

static func _cells_of(arr: Array) -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	for c_v: Variant in arr:
		var c := c_v as Array
		out.append(Vector3i(c[0] as int, c[1] as int, c[2] as int))
	return out


static func _bytes_of(arr: Array) -> PackedByteArray:
	var out := PackedByteArray()
	out.resize(arr.size())
	for i in arr.size():
		out[i] = arr[i] as int
	return out


static func _x_build_place(_seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	return m.build.cmd_place(args["target"] as String, _cells_of(args["cells"] as Array), _bytes_of(args["ids"] as Array),
		_bytes_of(args.get("rots", []) as Array), _bytes_of(args.get("paints", []) as Array))


static func _x_build_remove(_seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	return m.build.cmd_remove(args["target"] as String, _cells_of(args["cells"] as Array))


static func _x_build_paint(_seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	return m.build.cmd_paint(args["target"] as String, _cells_of(args["cells"] as Array), args["paint"] as int)


static func _x_build_undo(_seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	return m.build.cmd_undo(args["target"] as String)


static func _x_build_redo(_seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	return m.build.cmd_redo(args["target"] as String)


# --- the menu without a Main ---------------------------------------------------------------------

## Runs `cmd` over an explicit context (a station menu in a test scene, no Commands node). Same execute code as the
## registered commands, minus the seat checks. Unknown names answer `unknown_command`.
static func run_direct(cmd: String, args: Dictionary, c: Ctx) -> CmdResult:
	match cmd:
		"sell":
			return sell(c, args)
		"buy":
			return buy(c, args)
		"repair":
			return repair(c)
		"buy_kit":
			return buy_kit(c, args)
		"buy_blueprint":
			return buy_blueprint(c, args)
		"sell_scans":
			return sell_scans(c)
		"move_cargo":
			return move_cargo(c, args)
		"accept_mission":
			return accept_mission(c, args)
		"abandon_mission":
			return abandon_mission(c, args)
		"deliver_mission":
			return deliver_mission(c, args)
		"deliver_contract":
			return deliver_contract(c, args)
	return ItemCommands.run(cmd, args, c)
