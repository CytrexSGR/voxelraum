class_name WorldGate
extends RefCounted
## What a seat may do in the lasting world (docs/plan-server.md, section 5): an allow list per role
## (data/world/shared_rules.json), closed by default. The gate asks the realm, never the command's origin, and runs for
## every origin but "system".
## Roles: "local" (him, nothing is closed), "resident" (a neighbour), "deputy" (his own agent: patron "local", which the
## switch on the board clears), "guest" (a person, or somebody else's agent: nothing). A seat without a realm has no
## role, an F6 pilot included. A token that names a role of its own narrows the realm's role, it never widens it.

const RULES_PATH := "res://data/world/shared_rules.json"
const GATE_ID := "world"
const CALL_RAID := "raid.call"
## Meta of the `Commands` node: the `SharedWorld` the gate was installed for.
const WORLD_META := &"shared_world"
## Port ops that show and change nothing of the world (`command` is gated per command).
const PORT_OPEN: Array[String] = ["hello", "command", "budget", "ping", "bye"]

static var _rules: Dictionary = {}


## data/world/shared_rules.json, read once.
static func rules() -> Dictionary:
	if _rules.is_empty():
		_rules = JSON.parse_string(FileAccess.get_file_as_string(RULES_PATH)) as Dictionary
	return _rules


static func role_of(r: Realm) -> String:
	if r == null:
		return ""
	if r.id == "local":
		return "local"
	if r.kind == "human":
		return "guest"
	if r.patron == "local":
		return "deputy"
	return "resident" if r.patron == "" else "guest"


## "" or why this realm may not. Asks the realm, never the command's origin.
static func refusal(r: Realm, cmd: String, args: Dictionary) -> String:
	var role := role_of(r)
	if role == "":
		return "Not open: this seat has no part in this world."
	return "" if role == "local" else _role_refusal(role, cmd, args)


## `refusal` for a seat. The realm is the one of the seat's id (never of `owner_id`, which is "local" for every seat).
static func seat_refusal(w: SharedWorld, seat: PlayerSession, cmd: String, args: Dictionary) -> String:
	if seat.is_local():
		return ""
	var why := refusal(w.realm(seat.id), cmd, args)
	if why == "" and (rules()["roles"] as Dictionary).has(seat.role):
		why = _role_refusal(seat.role, cmd, args)
	return why


static func _role_refusal(role: String, cmd: String, args: Dictionary) -> String:
	var all := rules()
	if not ((all["roles"] as Dictionary).get(role, []) as Array).has(cmd):
		return "Not open to a %s in this world." % role
	var only := ((all["args"] as Dictionary).get(role, {}) as Dictionary).get(cmd, {}) as Dictionary
	for key: String in only:
		if not (only[key] as Array).has(args.get(key)):
			return "Not open to a %s in this world: %s %s." % [role, key, str(args.get(key))]
	return ""


## "" or why the seat port must not answer the op. "say" is a command in another coat and is asked like one; what the
## other ops read is open to whoever may ask the query "world" (him, neighbours, the deputy), not to guests or a seat
## without a realm. A neighbour or the deputy that has just connected has no realm yet and reads by its token's role.
## Outside a lasting world nothing is closed.
static func port_refusal(m: Main, seat: PlayerSession, op: String) -> String:
	var cmds := Commands.of(m)
	if cmds == null or not cmds.has_meta(WORLD_META) or op in PORT_OPEN:
		return ""
	var w := cmds.get_meta(WORLD_META) as SharedWorld
	if w == null or seat.is_local():
		return ""
	var what := "say" if op == "say" else "world"
	if w.realm(seat.id) == null and ["resident", "deputy"].has(seat.role):   # its realm comes with the next poll
		return _role_refusal(seat.role, what, {})
	return seat_refusal(w, seat, what, {})


## True when `seat` is the world's deputy, the one seat besides the captain that builds (`UiCommands._v_build`). What he
## may build is the gate's business.
static func is_deputy(m: Main, seat: PlayerSession) -> bool:
	var cmds := Commands.of(m)
	if cmds == null or not cmds.has_meta(WORLD_META):
		return false
	var w := cmds.get_meta(WORLD_META) as SharedWorld
	return w != null and role_of(w.realm(seat.id)) == "deputy" and seat_refusal(w, seat, "build.place", {"target": "station"}) == ""


## Called once by `SharedWorld.attach`: the gate on `Commands` (every origin but "system"), what it needs from the
## world (rock quota, full store) and the command `raid.call`.
static func install(w: SharedWorld) -> void:
	var m := w.get_parent() as Main
	var cmds := Commands.of(m)
	cmds.set_meta(WORLD_META, w)
	cmds.register(CALL_RAID, {"level": "L1", "summary": "Call the next raid on the home station now (owner only).", "args": {}},
		_v_call.bind(m), _x_call.bind(m))
	cmds.add_gate(GATE_ID, _gate.bind(w), true)


static func _gate(seat: PlayerSession, cmd: String, args: Dictionary, _origin: String, w: SharedWorld) -> CmdResult:
	if seat.is_local():
		return null
	var why := seat_refusal(w, seat, cmd, args)
	if why != "":
		return CmdResult.fail("not_allowed", why)
	if cmd == "mine" and w.rocks() != null:
		why = w.rocks().refusal(w.realm(seat.id))
		if why != "":
			return CmdResult.fail("refused", why)
	if cmd == "move_cargo" and args["to"] == "station":
		return _ore_cap(seat, args, w.get_parent() as Main)
	return null


## The storage takes `store.ore_cap` units of ore, all kinds together: a delivery is cut to the room left.
static func _ore_cap(seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	if not Economy.ORE_BLOCK.has(args["item"]) or not is_instance_valid(m.station):
		return null
	var room := (rules()["store"] as Dictionary)["ore_cap"] as float
	for ore: String in Economy.ORE_BLOCK:
		room -= m.station.amount(ore)
	if room <= 0.0001:
		return CmdResult.fail("refused", "The ore store is full.")
	var want := args.get("units", 0.0) as float
	if want <= 0.0 or want > room:
		args["units"] = room
	return null


static func _v_call(_seat: PlayerSession, _args: Dictionary, m: Main) -> CmdResult:
	if m.raid.away or not m.raid.can_call_raid():
		return CmdResult.fail("refused", "No raid can be called now.")
	return null


static func _x_call(_seat: PlayerSession, _args: Dictionary, m: Main) -> CmdResult:
	if not m.raid.call_raid():
		return CmdResult.fail("refused", "No raid can be called now.")
	return CmdResult.success({"size": RaidBudget.ships(m.raid.wave_force), "seconds": m.raid.time_left})
