class_name OutpostCommands
extends RefCounted
## Founding, renaming and taking down outposts (docs/plan-sandbox-5-outposts.md), for the player and for agents. Same
## shape as `ShipCommands`; what they do is `OutpostKit`.

const NAMES: Array[String] = ["found_outpost", "rename_outpost", "take_down_outpost"]
const PATH_MAX := 256


static func install(cmds: Commands, m: Main) -> void:
	var id := {"id": {"type": "string", "required": true, "min": 1, "max": 32}}
	var called := {"name": {"type": "string", "max": Outposts.NAME_MAX}}
	var rows := {
		"found_outpost": ["Unfold the outpost kit in your hold at pos, 150 to 400 m from your ship; turn = orientation 0..23; design = a saved station design instead of the kit platform.",
				[{"pos": {"type": "vec3", "required": true}, "turn": {"type": "int", "min": 0, "max": 23}, "design": {"type": "string", "max": PATH_MAX}}, called]],
		"rename_outpost": ["Name one of your outposts.", [id, {"name": {"type": "string", "required": true, "min": 1, "max": Outposts.NAME_MAX}}]],
		"take_down_outpost": ["Take down the outpost you are docked at: first its blocks become goods in its storage, then, once that is empty, the kit goes into your hold.", [id]],
	}
	for cmd: String in NAMES:
		var row := rows[cmd] as Array
		var args := {}
		for part: Dictionary in row[1] as Array:
			args.merge(part.duplicate(true))
		cmds.register(cmd, {"level": "L1", "summary": row[0], "args": args}, _valid.bind(cmd, m), _run.bind(cmd, m))


static func _valid(seat: PlayerSession, args: Dictionary, cmd: String, m: Main) -> CmdResult:
	var why := ShipCommands.refusal(m)
	if why != "":
		return CmdResult.fail("refused", why)
	if not CoreCommands.is_captain(m, seat):
		return CmdResult.fail("not_allowed", "Only the owner does that.")
	if cmd == "take_down_outpost" and seat.docked_at != (args["id"] as String):
		return CmdResult.fail("not_docked", "Dock at the outpost to take it down.")
	return null


static func _run(_seat: PlayerSession, args: Dictionary, cmd: String, m: Main) -> CmdResult:
	return run(cmd, args, m)


static func run(cmd: String, args: Dictionary, m: Main) -> CmdResult:
	match cmd:
		"found_outpost":
			var p := args["pos"] as Array
			var res := OutpostKit.found(m, Vector3(p[0] as float, p[1] as float, p[2] as float), args.get("turn", 0) as int,
					args.get("name", "") as String, args.get("design", "") as String)
			if (res[0] as String) == "":
				return CmdResult.fail("refused", res[1] as String)
			return CmdResult.success({"id": res[0], "name": OutpostKit.record(m.state, res[0] as String)["name"]})
		"rename_outpost":
			var why := m.outposts.rename(args["id"] as String, args["name"] as String)
			return CmdResult.success({"id": args["id"]}) if why == "" else CmdResult.fail("refused", why)
		"take_down_outpost":
			var why := OutpostKit.take_down(m, args["id"] as String)
			if why == "":
				return CmdResult.success({"id": args["id"], "gone": true})
			return CmdResult.fail("refused", why)
	return CmdResult.fail("unknown_command", "Unknown command.")
