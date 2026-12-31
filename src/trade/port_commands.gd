class_name PortCommands
extends RefCounted
## Commands of the player's trade port (docs/plan-economy.md, Decision 11): `port.set_order` sets a standing sell or buy
## order for one item of a base, `port.clear_order` removes it. Level L1, rate free: settings, not flight intents. Only
## members of the base (`Bases.may_edit`) and only where the base has a trade port. The orders live in the economy
## (`EconSim.orders[base_id]`), where the dispatch reads them; the command is the only writer (MP2).


static func install(cmds: Commands, m: Main) -> void:
	cmds.register("port.set_order", {"level": "L1", "rate": "free",
		"summary": "Set a standing order of a trade port: sell surplus of an item or buy it up to a level.",
		"args": {"base": {"type": "string", "required": true, "min": 1, "max": Commands.MAX_STATION_ID},
			"item": {"type": "enum", "required": true, "values": Economy.ITEMS},
			"side": {"type": "enum", "required": true, "values": ["sell", "buy"]},
			"units": {"type": "float", "required": true, "min": 0.0, "max": 100000.0},
			"price": {"type": "int", "required": true, "min": 0, "max": 1000000}}},
		_v_set.bind(m), _x_set.bind(m))
	cmds.register("port.clear_order", {"level": "L1", "rate": "free",
		"summary": "Remove the standing order of an item at a trade port.",
		"args": {"base": {"type": "string", "required": true, "min": 1, "max": Commands.MAX_STATION_ID},
			"item": {"type": "enum", "required": true, "values": Economy.ITEMS}}},
		_v_clear.bind(m), _x_clear.bind(m))


static func _econ(m: Main) -> EconSim:
	var st := m.state
	return st.sim.econ if st != null and st.sim != null else null


static func _check(seat: PlayerSession, base: String, m: Main) -> CmdResult:
	if not Bases.may_edit(seat.owner_id, base):
		return CmdResult.fail("not_allowed", "You are not a member of this base.")
	var st := FactoryCommands.station_of(m, base)
	if st == null or st.block_count(Blocks.TRADE_PORT) < 1 or _econ(m) == null:
		return CmdResult.fail("refused", "No trade port at this base.")
	return null


static func _v_set(seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	return _check(seat, args["base"] as String, m)


static func _x_set(_seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	var e := _econ(m)
	if e == null:
		return CmdResult.fail("refused", "No trade port at this base.")
	var base := args["base"] as String
	var rows := (e.orders.get(base, {}) as Dictionary).duplicate(true)
	rows[args["item"]] = {"side": args["side"], "units": args["units"], "price": args["price"]}
	e.set_orders(base, rows)
	return CmdResult.success({"base": base, "item": args["item"], "side": args["side"],
		"units": args["units"], "price": args["price"]})


static func _v_clear(seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	return _check(seat, args["base"] as String, m)


static func _x_clear(_seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	var e := _econ(m)
	if e == null:
		return CmdResult.fail("refused", "No trade port at this base.")
	var base := args["base"] as String
	var rows := (e.orders.get(base, {}) as Dictionary).duplicate(true)
	rows.erase(args["item"])
	e.set_orders(base, rows)
	return CmdResult.success({"base": base, "item": args["item"]})
