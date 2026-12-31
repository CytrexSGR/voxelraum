class_name CrewCommands
extends RefCounted
## The commands behind the Captains page and the houses at the dock (docs/plan-sandbox-4-captains.md). Only the owner has captains;
## a match and the lasting world refuse them.

const NAMES: Array[String] = ["hire_captain", "dismiss_captain", "captain_ship", "captain_purse", "captain_order", "captain_recall",
	"house_sell", "house_deliver", "house_rule"]
const ID_MAX := 64


static func install(cmds: Commands, m: Main) -> void:
	var who := {"captain": {"type": "int", "required": true, "min": 1}}
	var st := {"station": {"type": "station"}}
	var item := {"item": {"type": "string", "min": 1, "max": UiCommands.ITEM_MAX}}
	var units := {"units": {"type": "float", "min": 0.0, "max": 1000000.0}}
	var rows := {
		"hire_captain": ["Hire a captain at the outpost you are docked at, for one hour's wage.", [{"key": {"type": "string", "required": true, "min": 1, "max": ID_MAX}}, st]],
		"dismiss_captain": ["Let a captain go; the ship stays where it is.", [who]],
		"captain_ship": ["Give a captain one of your listed ships (ship 0 = take it away).", [who, {"ship": {"type": "int", "required": true, "min": 0}}]],
		"captain_purse": ["How many of your credits a captain may spend.", [who, {"credits": {"type": "int", "required": true, "min": 0, "max": 100000000}}]],
		"captain_order": ["Order a captain. kind trade: gates, or item with from and to. haul: item (or all_ores, all_metals), from and to (home or an outpost id), above (what stays). supply: item, until. surplus: item, above. mine: item, system. supply, surplus and mine take place (an outpost id) instead of home. A great work (its id) takes what its stage needs: haul with item needs and to, supply with item needs and place, without until. guard and escort take nothing. none ends the order.",
			[who, item, {"kind": {"type": "enum", "required": true, "values": ["none"] + Captains.KINDS}, "gates": {"type": "int", "min": 1, "max": 4},
				"from": {"type": "string", "max": ID_MAX}, "to": {"type": "string", "max": ID_MAX}, "until": {"type": "float", "min": 0.0, "max": 1000000.0},
				"above": {"type": "float", "min": 0.0, "max": 1000000.0}, "system": {"type": "int", "min": 0},
				"place": {"type": "string", "max": ID_MAX}}]],
		"captain_recall": ["Call a captain back: to the home station, or to the outpost of his order when that is nearer.", [who]],
		"house_sell": ["Sell from the home storage to the trading house at your dock.", [units]],
		"house_deliver": ["Deliver from the home storage what a trading house asks for.", [units]],
		"house_rule": ["Standing order: sell to any trading house what lies above that many units, at that price or better. above -1 ends it.",
			[item, {"above": {"type": "float", "required": true, "min": -1.0, "max": 1000000.0}, "price": {"type": "int", "min": 0, "max": 100000}}]],
	}
	for cmd: String in NAMES:
		var row := rows[cmd] as Array
		var args := {}
		for part: Dictionary in row[1] as Array:
			args.merge(part.duplicate(true))
		cmds.register(cmd, {"level": "L1", "summary": row[0], "args": args}, _valid.bind(cmd, m), _run.bind(m, cmd))


static func _valid(seat: PlayerSession, args: Dictionary, cmd: String, m: Main) -> CmdResult:
	var why := ShipCommands.refusal(m)
	if why != "":
		return CmdResult.fail("refused", why)
	if not CoreCommands.is_captain(m, seat):
		return CmdResult.fail("not_allowed", "Only the owner does that.")
	if cmd == "hire_captain":
		return UiCommands._v_trade(seat, args, m)
	return null


static func _run(seat: PlayerSession, args: Dictionary, m: Main, cmd: String) -> CmdResult:
	return run(cmd, args, m, seat.docked_at)


## Runs `cmd` for the owner docked at `at` ("" in space, "home" or a station id).
static func run(cmd: String, args: Dictionary, m: Main, at: String) -> CmdResult:
	var st := m.state
	var before := st.credits
	var id := args.get("captain", 0) as int
	var units := args.get("units", 0.0) as float
	units = units if units > 0.0 else 1000000.0
	var out := {}
	var why := ""
	match cmd:
		"hire_captain":
			var entry := Trade.entry_of(st, at) if at != "" and at != "home" else {}
			why = "Nobody is for hire here." if entry.is_empty() else Captains.hire(st, entry, args["key"] as String)
		"dismiss_captain":
			why = Captains.dismiss(st, id)
		"captain_ship":
			why = Captains.assign(st, id, args["ship"] as int)
		"captain_purse":
			why = Captains.set_purse(st, id, args["credits"] as int)
		"captain_order":
			var order := {}
			if (args["kind"] as String) != "none":
				for k: String in ["kind", "item", "gates", "from", "to", "until", "above", "system", "place"]:
					if args.has(k):
						order[k] = args[k]
			why = Captains.order(st, id, order)
		"captain_recall":
			why = Captains.recall(st, id)
		"house_sell":
			why = Houses.sell(st, m.station, units, out)
		"house_deliver":
			why = Houses.deliver(st, m.station, units, out)
		"house_rule":
			why = Houses.set_rule(st, args.get("item", "") as String, args["above"] as float, args.get("price", 0) as int)
		_:
			return CmdResult.fail("unknown_command", "Unknown command.")
	if why != "":
		return CmdResult.fail("refused", why)
	out["credits"] = st.credits - before
	out["balance"] = st.credits
	return CmdResult.success(out)
