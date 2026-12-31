class_name WarlordCommands
extends RefCounted
## Paying a warlord's toll (docs/plan-sandbox-7-plunder.md, "Warlords"), for the key and for agents alike. A match and
## the lasting world have no warlords. It needs a Main: the ships that hold their fire are in the world.


static func install(cmds: Commands, m: Main) -> void:
	cmds.register("pay_toll", {"level": "L1", "summary": "Pay the toll a warlord asks for in this system; his ships let you pass until you leave.",
			"args": {}}, _valid.bind(m), _run.bind(m))


static func _valid(seat: PlayerSession, _args: Dictionary, m: Main) -> CmdResult:
	var why := ShipCommands.refusal(m)
	if why != "":
		return CmdResult.fail("refused", why)
	if not CoreCommands.is_captain(m, seat):
		return CmdResult.fail("not_allowed", "Only the owner does that.")
	return null


static func _run(_seat: PlayerSession, _args: Dictionary, m: Main) -> CmdResult:
	var watch := WarlordWatch.of(m)
	var why := watch.pay() if watch != null else "No warlord is asking for a toll."
	return CmdResult.success({"credits": m.state.credits}) if why == "" else CmdResult.fail("refused", why)
