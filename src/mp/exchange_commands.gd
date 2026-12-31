class_name ExchangeCommands
extends RefCounted
## Dealing at the trade exchange, its standing orders and their purse (docs/plan-sandbox-6-works.md), for the player and for
## agents. Same shape as `WorkCommands`; what they do is `Exchange`. All of it happens at his own dock.

const NAMES: Array[String] = ["exchange_trade", "exchange_order", "exchange_cancel", "exchange_purse"]


static func install(cmds: Commands, m: Main) -> void:
	var side := {"side": {"type": "enum", "required": true, "values": Array(Exchange.SIDES)}}
	var item := {"item": {"type": "string", "required": true, "min": 1, "max": UiCommands.ITEM_MAX}}
	var rows := {
		"exchange_trade": ["At the trade exchange of your station: sell goods from the storage (units 0 = all) or buy them into it. limit = the least you take or the most you pay for the lot.",
				[side, item, {"units": {"type": "float", "min": 0.0, "max": Exchange.AMOUNT_MAX}, "limit": {"type": "int", "min": 0, "max": Exchange.PURSE_MAX}}]],
		"exchange_order": ["Set a standing order of the trade exchange (at most 8; one per side and good): sell what lies above amount, or buy up to amount, at price a unit or better.",
				[side, item, {"amount": {"type": "float", "required": true, "min": 0.0, "max": Exchange.AMOUNT_MAX},
						"price": {"type": "int", "required": true, "min": 0, "max": Exchange.PURSE_MAX}}]],
		"exchange_cancel": ["Strike a standing order of the trade exchange.", [{"id": {"type": "int", "required": true, "min": 1}}]],
		"exchange_purse": ["Set what the standing purchases of the trade exchange may still spend (0 = none).",
				[{"amount": {"type": "int", "required": true, "min": 0, "max": Exchange.PURSE_MAX}}]],
	}
	for cmd: String in NAMES:
		var row := rows[cmd] as Array
		var args := {}
		for part: Dictionary in row[1] as Array:
			args.merge(part.duplicate(true))
		cmds.register(cmd, {"level": "L1", "summary": row[0], "args": args}, _valid.bind(m), _run.bind(cmd, m))


static func _valid(seat: PlayerSession, _args: Dictionary, m: Main) -> CmdResult:
	var why := ShipCommands.refusal(m)
	if why != "":
		return CmdResult.fail("refused", why)
	if not CoreCommands.is_captain(m, seat):
		return CmdResult.fail("not_allowed", "Only the owner does that.")
	if not Exchange.stands(m.state):
		return CmdResult.fail("refused", "No trade exchange stands.")
	if seat.docked_at != "home":
		return CmdResult.fail("refused", "The exchange is at your home station.")
	return null


static func _run(_seat: PlayerSession, args: Dictionary, cmd: String, m: Main) -> CmdResult:
	return run(cmd, args, m)


static func run(cmd: String, args: Dictionary, m: Main) -> CmdResult:
	var st := m.state
	var why := ""
	var out := {}
	match cmd:
		"exchange_trade":
			why = Exchange.trade(st, m.station, args["side"] as String, args["item"] as String, args.get("units", 0.0) as float,
					args.get("limit", -1) as int, out)
		"exchange_order":
			why = Exchange.set_order(st, args["side"] as String, args["item"] as String, args["amount"] as float, args["price"] as int)
		"exchange_cancel":
			why = Exchange.cancel(st, args["id"] as int)
		"exchange_purse":
			why = Exchange.set_purse(st, args["amount"] as int)
		_:
			return CmdResult.fail("unknown_command", "Unknown command.")
	if why != "":
		return CmdResult.fail("refused", why + ("" if why.ends_with(".") else "."))
	return CmdResult.success(out)
