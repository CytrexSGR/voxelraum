class_name FactoryCommands
extends RefCounted
## Commands of the player's production (docs/plan-economy.md, Decision 12; rule MP2): `factory.set_enabled` switches a
## producer module on or off, `factory.set_keep` sets the reserve floor of an item. Level L1, rate free: settings, not
## flight intents. They work from anywhere (a base owner manages his base remotely) and only for members of the base
## (`Bases.may_edit`). The station is the one the base id names, never "the player's home" (MP1).


static func install(cmds: Commands, m: Main) -> void:
	cmds.register("factory.set_enabled", {"level": "L1", "rate": "free",
		"summary": "Switch a production module of a base on or off.",
		"args": {"base": {"type": "string", "required": true, "min": 1, "max": Commands.MAX_STATION_ID},
			"anchor": {"type": "vec3", "required": true},
			"on": {"type": "bool", "required": true}}},
		_v_enabled.bind(m), _x_enabled.bind(m))
	cmds.register("factory.set_keep", {"level": "L1", "rate": "free",
		"summary": "Set the reserve floor of an item: no factory of the base consumes it below that amount.",
		"args": {"base": {"type": "string", "required": true, "min": 1, "max": Commands.MAX_STATION_ID},
			"item": {"type": "enum", "required": true, "values": Economy.ITEMS},
			"units": {"type": "float", "required": true, "min": 0.0, "max": 100000.0}}},
		_v_keep.bind(m), _x_keep.bind(m))


## The station of base `base_id`, null when there is none: the base "home" is `Main.station`, an outpost its own id.
static func station_of(m: Main, base_id: String) -> Station:
	var st: Station = m.station if base_id == Bases.HOME else null
	if Outposts.is_id(base_id) and m.outposts != null:
		st = m.outposts.body(base_id)
	return st if st != null and is_instance_valid(st) and st.grid != null else null


## Grid cell of a vec3 argument (rounded to cells).
static func cell_of(v: Array) -> Vector3i:
	return Vector3i(roundi(v[0] as float), roundi(v[1] as float), roundi(v[2] as float))


static func _member(seat: PlayerSession, base_id: String) -> CmdResult:
	# An outpost is its owner's as the home is.
	if not Bases.may_edit(seat.owner_id, Bases.HOME if Outposts.is_id(base_id) else base_id):
		return CmdResult.fail("not_allowed", "You are not a member of this base.")
	return null


static func _v_enabled(seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	var base := args["base"] as String
	var denied := _member(seat, base)
	if denied != null:
		return denied
	var st := station_of(m, base)
	if st == null or st.producer_at(cell_of(args["anchor"] as Array)) < 0:
		return CmdResult.fail("invalid_target", "No production module there.")
	return null


static func _x_enabled(_seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	var st := station_of(m, args["base"] as String)
	var cell := cell_of(args["anchor"] as Array)
	var on := args["on"] as bool
	if st == null or not st.set_factory_enabled(cell, on):
		return CmdResult.fail("invalid_target", "No production module there.")
	return CmdResult.success({"base": args["base"], "anchor": [cell.x, cell.y, cell.z], "on": on})


static func _v_keep(seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	var base := args["base"] as String
	var denied := _member(seat, base)
	if denied != null:
		return denied
	if station_of(m, base) == null:
		return CmdResult.fail("invalid_target", "No such base.")
	return null


static func _x_keep(_seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	var st := station_of(m, args["base"] as String)
	if st == null:
		return CmdResult.fail("invalid_target", "No such base.")
	var units := args["units"] as float
	st.set_factory_keep(args["item"] as String, units)
	return CmdResult.success({"base": args["base"], "item": args["item"], "units": units})
