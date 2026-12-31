class_name WorkCommands
extends RefCounted
## Marking, supplying and taking down the great works (docs/plan-sandbox-6-works.md), and delivering to the factions'
## building sites (`FactionSites`), for the player and for agents. Same shape as `ShipCommands`.

const NAMES: Array[String] = ["place_work", "supply_work", "take_down_work", "deliver_site"]


static func install(cmds: Commands, m: Main) -> void:
	var work := {"work": {"type": "string", "required": true, "min": 1, "max": 32}}
	var rows := {
		"place_work": ["Mark the place of a great work in the system you are in; a gate takes to = the station id of the other place for its first end, or the first end's id for the second.",
				[{"kind": {"type": "enum", "required": true, "values": Array(GreatWorks.KINDS)}, "pos": {"type": "vec3", "required": true},
						"yaw": {"type": "float"}, "to": {"type": "string", "max": 32}}]],
		"supply_work": ["Give goods to a great work: from = hold (within 400 m) or the id of your station in its system, whose storage sends them. Without item, everything the stage still takes.",
				[work, {"item": {"type": "string", "max": 64}, "units": {"type": "float", "min": 0.0}, "from": {"type": "string", "max": 32}}]],
		"take_down_work": ["Take a great work down; what stands of it goes to the storage of your station in that system.", [work]],
		"deliver_site": ["Sell goods from your hold to a faction's building site (within 400 m). Without item, everything the stage still takes.",
				[{"site": {"type": "string", "required": true, "min": 1, "max": 32}}, {"item": {"type": "string", "max": 64}, "units": {"type": "float", "min": 0.0}}]],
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
	return null


static func _run(_seat: PlayerSession, args: Dictionary, cmd: String, m: Main) -> CmdResult:
	return run(cmd, args, m)


static func run(cmd: String, args: Dictionary, m: Main) -> CmdResult:
	match cmd:
		"place_work":
			var p := args["pos"] as Array
			var res := m.works.place(args["kind"] as String, Vector3(p[0] as float, p[1] as float, p[2] as float),
					args.get("yaw", 0.0) as float, args.get("to", "") as String)
			if (res[0] as String) == "":
				return CmdResult.fail("refused", res[1] as String)
			return CmdResult.success({"id": res[0]})
		"supply_work":
			var id := args["work"] as String
			var from := args.get("from", "hold") as String
			if args.has("item"):
				var one := m.works.supply(id, args["item"] as String, args.get("units", 1.0e9) as float, from)
				if (one[0] as float) <= 0.0:
					return CmdResult.fail("refused", one[1] as String)
				return CmdResult.success({"id": id, "taken": one[0]})
			var all := m.works.supply_all(id, from)
			if (all[0] as float) <= 0.0:
				return CmdResult.fail("refused", all[1] as String)
			return CmdResult.success({"id": id, "taken": all[0]})
		"take_down_work":
			var why := m.works.take_down(args["work"] as String)
			if why != "":
				return CmdResult.fail("refused", why)
			return CmdResult.success({"id": args["work"], "gone": true})
		"deliver_site":
			var id := args["site"] as String
			var res := m.sites.deliver(id, args["item"] as String, args.get("units", 1.0e9) as float) if args.has("item") \
					else m.sites.deliver_all(id)
			if (res[0] as float) <= 0.0:
				return CmdResult.fail("refused", res[2] as String)
			return CmdResult.success({"id": id, "taken": res[0], "credits": res[1]})
	return CmdResult.fail("unknown_command", "Unknown command.")
