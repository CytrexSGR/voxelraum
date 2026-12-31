class_name CoreCommands
extends RefCounted
## The first six commands (docs/plan-mp-stage1.md 3.3): eject, dock, undock, jump, status, catalog. The seat is the
## actor, `ship` = `seat.ship`. "Owner acts": the local seat, or a seat with `driving_local` whose ship is the
## owner's ship (`owner_acts`); jump and build are stricter (`is_captain`), eject is for the local seat only.


## An agent enters a gate from at most this far (its flight executors stop short of a ring instead of crossing it).
const AGENT_GATE_M := 400.0


static func install(cmds: Commands, m: Main) -> void:
	cmds.register("eject", {"level": "L1", "summary": "Leave the ship in the base shuttle (owner only).", "args": {}},
		_v_eject.bind(m), _x_eject.bind(m))
	cmds.register("dock", {"level": "L1", "summary": "Dock at a station within range.",
		"args": {"station": {"type": "station", "required": true}}}, _v_dock.bind(m), _x_dock.bind(m))
	cmds.register("undock", {"level": "L1", "summary": "Leave the dock.", "args": {}}, _v_undock.bind(m), _x_undock.bind(m))
	cmds.register("jump", {"level": "L1", "summary": "Start a jump to a system, or enter a gate (owner only).",
		"args": {"system": {"type": "int", "min": 0}, "gate": {"type": "string", "min": 1, "max": 64}}},
		_v_jump.bind(m), _x_jump.bind(m))
	cmds.register("status", {"level": "query", "summary": "Your seat, credits and ship.", "args": {}},
		Callable(), _x_status.bind(m))
	cmds.register("catalog", {"level": "query", "summary": "Every command with its arguments.", "args": {}},
		Callable(), _x_catalog.bind(cmds))


## True for the local seat, or a seat driving the owner's ship (`driving_local`). Missions, build and the like need it.
static func owner_acts(m: Main, seat: PlayerSession) -> bool:
	return seat.is_local() or (seat.driving_local and seat.ship == m.player)


## True for the local seat, or the seat the host gave the helm for good (`--handover`: the agent plays this game, a person at most
## looks on). Jumping and building need it: an agent that only borrowed the ship with F6 does neither.
static func is_captain(m: Main, seat: PlayerSession) -> bool:
	var wm := Wingmen.of(m)
	return seat.is_local() or (owner_acts(m, seat) and wm != null and wm.auto_handover_seat == seat.id)


static func _live_ship(seat: PlayerSession) -> Ship:
	var s := seat.ship
	return s if s != null and is_instance_valid(s) and s.alive else null


# --- eject -------------------------------------------------------------------------------

static func _v_eject(seat: PlayerSession, _args: Dictionary, m: Main) -> CmdResult:
	if not seat.is_local():
		return CmdResult.fail("not_allowed", "Only the owner can eject.")
	if _live_ship(seat) == null or m.escape == null:
		return CmdResult.fail("no_ship", "There is no ship to leave.")
	var why := m.escape.eject_block_reason()
	if why != "":
		return CmdResult.fail("refused", why if why != "silent" else "Cannot eject now")
	return null


static func _x_eject(_seat: PlayerSession, _args: Dictionary, m: Main) -> CmdResult:
	if not m.escape.request_eject("manual"):
		return CmdResult.fail("refused", "Cannot eject now")
	return CmdResult.success()


# --- dock / undock -------------------------------------------------------------------------

## The body of `station_id` (see `Main.dock_body`) in this system, null when there is none.
static func _station_body(m: Main, station_id: String) -> VoxelBody:
	var body := m.dock_body(station_id) if m.system != null else null
	return body if body != null and is_instance_valid(body) and body.is_inside_tree() else null


static func _in_dock_range(body: VoxelBody, s: Ship) -> bool:
	var home := body as Station
	if home != null:
		return home.is_docked(s)
	var npc := body as NpcStation
	return npc != null and npc.is_docked(s)


static func _v_dock(seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	var s := _live_ship(seat)
	if s == null:
		return CmdResult.fail("no_ship", "You have no ship to dock.")
	var id := args["station"] as String
	var body := _station_body(m, id)
	if body == null:
		return CmdResult.fail("invalid_target", "No such station here.")
	if seat.docked_at == id and (s != m.player or m.docked_at == id):
		return null   # already docked there: execute answers ok without moving anything
	if not s.is_inside_tree() or not _in_dock_range(body, s):
		return CmdResult.fail("not_in_range", "Too far from the station, or too fast, to dock.")
	var npc := body as NpcStation
	if npc != null and Trade.refusal(m.state, npc.entry) != "":
		return CmdResult.fail("refused", "Docking refused")
	return null


static func _x_dock(seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	var id := args["station"] as String
	var s := seat.ship
	# Asked before the dock: docking the base shuttle rebuilds the ship and swaps `m.player` (and frees the shuttle).
	var owners := s == m.player
	if seat.docked_at != id or (owners and m.docked_at != id):
		if owners:
			m.dock_local(id)   # the path proximity docking takes: seat, settle, events.docked
		m.seats.set_docked(seat.id, id)
		if not owners:
			m.settle_at_dock(_station_body(m, id), s)
	return CmdResult.success({"docked_at": id})


static func _v_undock(seat: PlayerSession, _args: Dictionary, m: Main) -> CmdResult:
	var s := _live_ship(seat)
	if s == null:
		return CmdResult.fail("no_ship", "You have no ship.")
	if seat.docked_at == "" and not (s == m.player and m.docked_at != ""):
		return CmdResult.fail("not_docked", "You are not docked.")
	return null


static func _x_undock(seat: PlayerSession, _args: Dictionary, m: Main) -> CmdResult:
	if seat.ship == m.player:
		m.undock_local()
	m.seats.set_docked(seat.id, "")
	return CmdResult.success()


# --- jump ----------------------------------------------------------------------------------

static func _gate_of(m: Main, gate_id: String) -> Gate:
	if m.system == null:
		return null
	for g in m.system.all_gates():
		if is_instance_valid(g) and g.gate_id == gate_id:
			return g
	return null


static func _v_jump(seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	if not is_captain(m, seat):
		return CmdResult.fail("not_allowed", "Only the owner jumps; the drive belongs to the owner's ship.")
	if args.has("system") == args.has("gate"):
		return CmdResult.fail("bad_args", "Give either 'system' or 'gate'.")
	if _live_ship(seat) == null or m.jump == null:
		return CmdResult.fail("no_ship", "There is no ship to jump with.")
	var why := ""
	if args.has("system"):
		why = m.jump.can_jump(args["system"] as int)
	else:
		var g := _gate_of(m, args["gate"] as String)
		if g == null:
			return CmdResult.fail("invalid_target", "No such gate here.")
		why = m.jump.can_use_gate(g)
		var far := seat.ship.global_position.distance_to(g.global_position)
		if why == "" and not seat.is_local() and far > AGENT_GATE_M:   # a person flies through the ring, so an agent flies there too
			why = "The gate is %d m away: fly to it first, closer than %d m" % [roundi(far), roundi(AGENT_GATE_M)]
	if why != "":
		return CmdResult.fail("refused", why)
	return null


static func _x_jump(_seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	var started := false
	var target := -1
	if args.has("system"):
		target = args["system"] as int
		started = m.jump.start_jump(target)
	else:
		var g := _gate_of(m, args["gate"] as String)
		target = g.to_system if g != null else -1
		started = g != null and m.jump.enter_gate(g)
	if not started:
		return CmdResult.fail("refused", "The jump could not start.")
	return CmdResult.success({"target": target}, Tuning.g().jump_spool_s if args.has("system") else Tuning.g().gate_charge_s)


# --- queries ---------------------------------------------------------------------------------

static func ship_dict(m: Main, s: Ship) -> Dictionary:
	if s == null or not is_instance_valid(s):
		return {}
	var cargo := {}
	for k: Variant in s.cargo:
		var item := Economy.ORE_ITEM.get(k, str(k)) as String
		cargo[item] = (cargo.get(item, 0.0) as float) + (s.cargo[k] as float)
	for k: Variant in s.goods:
		cargo[str(k)] = (cargo.get(str(k), 0.0) as float) + (s.goods[k] as float)
	var ids := NetIds.of(m)
	return {"id": ids.id_of(s) if ids != null else 0, "alive": s.alive, "shuttle": s.is_escape,
		"hull": snappedf(s.hull_fraction(), 0.001), "speed": snappedf(s.speed(), 0.1),
		"cargo_used": snappedf(s.goods_used(), 0.01), "cargo_cap": s.cargo_cap,
		"ore_used": snappedf(s.ore_used(), 0.01), "ore_cap": s.ore_cap, "cargo": cargo}


static func _x_status(seat: PlayerSession, _args: Dictionary, m: Main) -> CmdResult:
	return CmdResult.success({"seat": seat.to_dict(), "credits": seat.record.credits(), "system": m.state.current_system,
		"ship": ship_dict(m, seat.ship)})


static func _x_catalog(_seat: PlayerSession, _args: Dictionary, cmds: Commands) -> CmdResult:
	return CmdResult.success({"commands": cmds.catalog()})
