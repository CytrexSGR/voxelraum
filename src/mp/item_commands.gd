class_name ItemCommands
extends RefCounted
## The commands behind the Parts tab and the item rows of build mode: buy, sell, fit, take off, make, take apart, plans
## (docs/plan-sandbox-2-items.md). Same shape as `UiCommands`: static execute functions over its `Ctx`, so the menu runs the
## same code with and without a Main.

const NAMES: Array[String] = ["item_buy", "item_sell", "item_fit", "item_take", "item_make", "item_cancel", "item_scrap", "plan_buy"]


static func install(cmds: Commands, m: Main) -> void:
	var st := {"station": {"type": "station"}}
	var id := {"id": {"type": "string", "required": true, "min": 1, "max": UiCommands.ITEM_MAX}}
	var at := {"target": {"type": "enum", "required": true, "values": ["ship", "station"]}, "cells": {"type": "cells", "required": true}}
	var many := {"units": {"type": "int", "min": 1, "max": 100}}
	var rows := {
		"item_buy": ["Buy one part from the shelf of the station you are docked at into the hold; id = <base>:<tier>:<variant>.", [id, st]],
		"item_sell": ["Sell parts or materials (pirate_tech, relic_core) from the hold at the station you are docked at.", [id, many, st]],
		"item_fit": ["Fit a part from the storage (at home) or the hold to the mount whose anchor cell is given (one cell); what was there comes back.", [id, at]],
		"item_take": ["Take the part off the mount whose anchor cell is given (one cell).", [at]],
		"item_make": ["Make parts in the workshop of the home station; the bill is taken from the storage at once.", [id, many]],
		"item_cancel": ["Cancel a workshop job by its place in the queue (0 = first); the bill comes back.", [{"job": {"type": "int", "required": true, "min": 0, "max": 999}}]],
		"item_scrap": ["Take one part from the home storage apart for half of its bill.", [id]],
		"plan_buy": ["Buy the plan of a part from the station you are docked at.", [id, st]],
	}
	for cmd: String in NAMES:
		var row := rows[cmd] as Array
		var args := {}
		for part: Dictionary in row[1] as Array:
			args.merge(part.duplicate(true))
		cmds.register(cmd, {"level": "L1", "summary": row[0], "args": args}, _valid.bind(cmd, m), _run.bind(cmd, m))


static func _valid(seat: PlayerSession, args: Dictionary, cmd: String, m: Main) -> CmdResult:
	var why := UiCommands._v_trade(seat, args, m)
	if why != null:
		return why
	var home_only := cmd in ["item_make", "item_cancel", "item_scrap"]
	if home_only and m.own_station(seat.docked_at) == null:
		return CmdResult.fail("refused", "The workshop is at the home station.")
	if home_only or args.get("target", "") == "station" or cmd == "plan_buy":
		if not CoreCommands.is_captain(m, seat):
			return CmdResult.fail("not_allowed", "Only the owner does that.")
	return null


static func _run(seat: PlayerSession, args: Dictionary, cmd: String, m: Main) -> CmdResult:
	return run(cmd, args, UiCommands.ctx_of(m, seat))


## Runs `cmd` for the player of `c`, docked at `c.station_id`.
static func run(cmd: String, args: Dictionary, c: UiCommands.Ctx) -> CmdResult:
	var id := args.get("id", "") as String
	# Materials (pirate tech, relic cores) are sold like parts and nothing else; the outpost kit is made and not sold.
	if args.has("id") and not Items.is_item(id) and not (cmd == "item_sell" and Items.volume(id) > 0 and id != OutpostKit.ID) \
			and not (cmd == "item_make" and id == OutpostKit.ID):
		return CmdResult.fail("bad_args", "No such part.")
	if cmd == "item_make" and id == OutpostKit.ID and c.station_id != "home":
		return CmdResult.fail("refused", "The outpost kit is made at the home station.")
	var n := args.get("units", 1) as int
	var before := c.state.credits
	# His station at this dock: the home or an outpost.
	var home := c.home if c.station_id == "home" or Outposts.is_id(c.station_id) else null
	var why := ""
	match cmd:
		"item_buy", "item_sell", "plan_buy":
			var entry := c.entry()
			if entry.is_empty():
				return CmdResult.fail("refused", "There is no shop here.")
			if cmd == "item_buy":
				why = ItemShop.buy(c.state, c.ship, entry, id)
			elif cmd == "item_sell":
				why = ItemShop.sell(c.state, c.ship, entry, id, n)
			else:
				why = ItemShop.buy_plan(c.state, entry, id)
		"item_fit", "item_take":
			var cells := args["cells"] as Array
			if cells.size() != 1:
				return CmdResult.fail("bad_args", "Give the one anchor cell of the mount.")
			var body: VoxelBody = c.ship
			if args["target"] == "station":
				body = home
			if body == null:
				return CmdResult.fail("refused", "Your station is not here.")
			var c3 := cells[0] as Array
			var at := Vector3i(c3[0] as int, c3[1] as int, c3[2] as int)
			why = Fitting.fit(body, at, id, c.ship, home) if cmd == "item_fit" else Fitting.take(body, at, c.ship, home)
		"item_make", "item_cancel", "item_scrap":
			if home == null:
				return CmdResult.fail("refused", "The workshop is at the home station.")
			if cmd == "item_make":
				why = home.workshop.start(c.state, id, n)
			elif cmd == "item_cancel":
				why = home.workshop.cancel(args["job"] as int)
			else:
				why = home.workshop.dismantle(c.state, id)
		_:
			return CmdResult.fail("unknown_command", "Unknown command.")
	if why != "":
		return CmdResult.fail("refused", why)
	return CmdResult.success({"id": id, "credits": c.state.credits - before, "balance": c.state.credits})
