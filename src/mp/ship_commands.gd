class_name ShipCommands
extends RefCounted
## The commands behind the Ships tab: board, bring here, sell, rename, rebuild, buy a hull, the yard at home and its name
## (docs/plan-sandbox-3-ships.md). Only the owner has ships; a match and the lasting world refuse them. They need a Main,
## because boarding swaps the ship that flies.

const NAMES: Array[String] = ["board_ship", "bring_ship", "sell_ship", "rename_ship", "rename_station", "rebuild_ship", "give_up_ship", "buy_hull",
	"yard_build", "yard_section", "yard_cancel", "yard_deliver"]
const NAME_MAX := 40
const PATH_MAX := 256


static func install(cmds: Commands, m: Main) -> void:
	var st := {"station": {"type": "station"}}
	var id := {"ship": {"type": "int", "required": true, "min": 1}}
	var any_id := {"ship": {"type": "int", "required": true, "min": 0}}
	var called := {"name": {"type": "string", "min": 1, "max": NAME_MAX}}
	var clip := {"clip": {"type": "string", "required": true, "min": 1, "max": PATH_MAX}}
	var rows := {
		"board_ship": ["Board one of your ships that lies at the station you are docked at; the old one stays there. cargo = take the hold along (default true).", [id, {"cargo": {"type": "bool"}}, st]],
		"bring_ship": ["Have one of your ships brought to the station you are docked at, for a fee and a flight time.", [id, st]],
		"sell_ship": ["Sell one of your ships that lies at the yard you are docked at.", [id, st]],
		"rename_ship": ["Name one of your ships (ship 0 = the one you fly).", [any_id, {"name": {"type": "string", "required": true, "min": 1, "max": NAME_MAX}}]],
		"rename_station": ["Name your station; an empty name takes it away.", [{"name": {"type": "string", "required": true, "min": 0, "max": GameState.HOME_NAME_MAX}}]],
		"rebuild_ship": ["Have a lost ship rebuilt for its fee.", [id]],
		"give_up_ship": ["Strike a lost ship off the list: it will not be rebuilt, parts on it are gone.", [id]],
		"buy_hull": ["Buy a hull offered at the yard you are docked at; it goes onto your list of ships there.", [{"key": {"type": "string", "required": true, "min": 1, "max": 64}}, st]],
		"yard_build": ["Have your yard build a ship from the storage: clip = a saved design, or ship = a copy of one of yours (0 = the one you fly).", [{"clip": {"type": "string", "min": 1, "max": PATH_MAX}, "ship": {"type": "int", "min": 0}}, called]],
		"yard_section": ["Have your yard build a saved design onto the station at the given cell (one cell), turned by rot quarter turns.", [clip, {"cells": {"type": "cells", "required": true}, "rot": {"type": "int", "min": 0, "max": 3}}, called]],
		"yard_cancel": ["Cancel a yard job by its place in the queue (0 is running, with a ring yard 1 as well); what it took comes back.", [{"job": {"type": "int", "required": true, "min": 0, "max": 99}}]],
		"yard_deliver": ["Put goods from the storage into the next yard level.", [{"item": {"type": "string", "required": true, "min": 1, "max": UiCommands.ITEM_MAX}, "units": {"type": "float", "min": 0.0, "max": 1000000.0}}]],
	}
	for cmd: String in NAMES:
		var row := rows[cmd] as Array
		var args := {}
		for part: Dictionary in row[1] as Array:
			args.merge(part.duplicate(true))
		cmds.register(cmd, {"level": "L1", "summary": row[0], "args": args}, _valid.bind(cmd, m), _run.bind(cmd, m))


## Why this kind of game has no list of ships, "" when it has one.
static func refusal(m: Main) -> String:
	if m == null or m.state == null or not m.state.shared.is_empty():
		return "Not in the lasting world."
	if m.has_meta(StationMatch.LATCH):
		return "Not in a match."
	return ""


static func _valid(seat: PlayerSession, args: Dictionary, cmd: String, m: Main) -> CmdResult:
	var why := refusal(m)
	if why != "":
		return CmdResult.fail("refused", why)
	if not CoreCommands.is_captain(m, seat):
		return CmdResult.fail("not_allowed", "Only the owner does that.")
	if cmd in ["rename_ship", "rename_station", "rebuild_ship", "give_up_ship"]:
		return null
	var docked := UiCommands._v_trade(seat, args, m)
	if docked != null:
		return docked
	if cmd.begins_with("yard_") and seat.docked_at != "home":
		return CmdResult.fail("refused", "Your yard is at the home station.")
	return null


static func _run(seat: PlayerSession, args: Dictionary, cmd: String, m: Main) -> CmdResult:
	return run(cmd, args, m, seat.docked_at)


## Runs `cmd` for the owner docked at `at` ("home" or a station id).
static func run(cmd: String, args: Dictionary, m: Main, at: String) -> CmdResult:
	var st := m.state
	var before := st.credits
	var id := args.get("ship", 0) as int
	var entry := Trade.entry_of(st, at) if at != "" and at != "home" else {}
	var system := st.galaxy.home_id if at == "home" else st.current_system
	var out := {}
	var why := ""
	match cmd:
		"board_ship":
			why = Hangar.board(m, id, args.get("cargo", true) as bool)
		"bring_ship":
			why = Hangar.bring(st, id, system, at)
		"sell_ship":
			why = "Only a yard buys ships" if entry.is_empty() else Hangar.sell(st, id, entry)
		"rename_ship":
			why = Hangar.rename(st, id, args["name"] as String)
		"rename_station":
			st.home_name = (args["name"] as String).strip_edges()
		"rebuild_ship":
			why = Hangar.rebuild(st, id)
		"give_up_ship":
			why = Hangar.give_up(st, id)
		"buy_hull":
			why = "There is no yard here." if entry.is_empty() else HullMarket.buy(st, entry, args["key"] as String)
		"yard_build":
			if args.has("clip") == args.has("ship"):
				return CmdResult.fail("bad_args", "Give either clip or ship.")
			why = _library(args) if args.has("clip") else ""
			if why == "":
				why = YardJobs.of(m).start(args.get("clip", "") as String, id, args.get("name", "") as String)
		"yard_section":
			var cells := args["cells"] as Array
			if cells.size() != 1:
				return CmdResult.fail("bad_args", "Give one cell.")
			var c := cells[0] as Array
			why = _library(args)
			if why == "":
				why = YardJobs.of(m).start_section(args["clip"] as String, Vector3i(c[0] as int, c[1] as int, c[2] as int), args.get("rot", 0) as int,
						args.get("name", "") as String)
		"yard_cancel":
			why = YardJobs.of(m).cancel(args["job"] as int)
		"yard_deliver":
			var want := args.get("units", 0.0) as float
			var given := YardJobs.of(m).deliver_level(args["item"] as String, want if want > 0.0 else 1000000.0)
			out["units"] = given
			why = "" if given > 0.0 else "Nothing of it is needed or in the storage."
		_:
			return CmdResult.fail("unknown_command", "Unknown command.")
	if why != "":
		return CmdResult.fail("refused", why)
	out["credits"] = st.credits - before
	out["balance"] = st.credits
	return CmdResult.success(out)


## "" when `args.clip` is a design of his library, so no command reads any other file.
static func _library(args: Dictionary) -> String:
	for e in BlueprintStore.list():
		if (e["path"] as String) == (args["clip"] as String):
			return ""
	return "No such saved design."
