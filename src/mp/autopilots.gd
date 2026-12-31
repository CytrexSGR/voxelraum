class_name Autopilots
extends Node
## Executes L1 intents for any seat ship (Main child "Autopilots", docs/plan-mp-stage1.md, 3.4). One active intent per
## seat: a new one replaces it. `_physics_process` runs at priority -10 (before the ships) and ticks every active
## intent; the executors write `cmd_*` through `Steer`. A seat's ship that is the owner's (`main.player`) can only be
## driven while `main.ctrl.driver == seat.id` (3.8); an intent on it ends when the owner takes the ship back, and the
## controller is never released here. After an intent ends the ship holds (brake) until the next intent.

## Started, phase change, done, failed, cancelled (the state of the intent says which).
signal intent_changed(seat_id: String, intent: Intent)

## Ticks between two refreshes of `seat.intent` while nothing else changed (progress, goal distance).
const SEAT_REFRESH_TICKS := 15

var main: Main

var _executors: Dictionary = {}    # intent name -> IntentExecutor
var _active: Dictionary = {}       # seat id -> Intent
var _ctx: Dictionary = {}          # seat id -> AutopilotCtx
var _holding: Dictionary = {}      # seat id -> true: the last intent ended, keep the ship braked
var _last_phase: Dictionary = {}   # seat id -> phase last announced
var _next_id := 1
var _ticks := 0
var _fire := FirePolicy.new()      # 1.6: applies every seat's fire policy
var _rules := ReflexRules.new()    # 1.6: set_rule / clear_rule and their evaluation


static func of(m: Main) -> Autopilots:
	return m.mp_node("Autopilots") as Autopilots


func setup(m: Main) -> void:
	main = m
	process_physics_priority = -10
	var sd := Seats.of(m)
	if sd != null:
		sd.seat_removed.connect(_on_seat_removed)
		sd.seat_ship_changed.connect(_on_ship_changed)
	var cmds := Commands.of(m)
	if cmds != null:
		cmds.register("cancel_intent", {"level": "L1", "summary": "Cancel the current intent; the ship holds.", "args": {}},
			Callable(), _x_cancel)
		cmds.register("fire_policy", {"level": "meta", "summary": "Set when the ship fires by itself: hold (never), return (at those who hit or aim at it) or free (at every hostile in range).",
			"args": {"policy": {"type": "enum", "required": true, "values": ["hold", "return", "free"]}}}, Callable(), _x_fire_policy)
	_fire.setup(m)
	_rules.setup(m, self)
	if cmds != null:
		_rules.install(cmds)
	var helm := Helm.new()
	helm.name = "Helm"
	helm.main = m
	add_child(helm)
	register_executor("fly_to", FlyToExec.new(), {"level": "L1", "rate": "intent",
		"summary": "Fly to a point or a body and stop there.",
		"args": {"pos": {"type": "vec3"}, "body": {"type": "id"}, "arrive_speed": {"type": "float", "min": 0.0, "max": 200.0},
			"stop_m": {"type": "float", "min": 5.0, "max": 5000.0}}})
	register_executor("follow", FollowExec.new(), {"level": "L1", "rate": "intent",
		"summary": "Keep station behind a body (default: the owner's ship).",
		"args": {"body": {"type": "id"}, "range_m": {"type": "float", "min": 10.0, "max": 2000.0}}})
	register_executor("hold", HoldExec.new(), {"level": "L1", "rate": "intent",
		"summary": "Brake to a standstill and keep the heading.", "args": {}})
	register_executor("go_dock", GoDockExec.new(), {"level": "L1", "rate": "intent",
		"summary": "Fly to a station and dock.", "args": {"station": {"type": "station", "required": true}}})
	register_executor("travel", TravelExec.new(), {"level": "L1", "rate": "intent",
		"summary": "Fly to another system over open gate lanes (and dock at a station there, when given).",
		"args": {"system": {"type": "int", "required": true, "min": 0, "max": 100000}, "station": {"type": "station"}}})
	register_executor("undock_out", UndockOutExec.new(), {"level": "L1", "rate": "intent",
		"summary": "Undock and fly 150 m clear of the dock.", "args": {}})
	# 1.6: work and combat
	var item_arg := {"type": "string", "required": true, "min": 1, "max": 64}
	register_executor("mine", MineExec.new(), {"level": "L1", "rate": "intent",
		"summary": "Mine ore from a rock (default: the nearest within 3 km) until until_cargo units are aboard or mined (0 = hold full). With ore, only that ore is kept.",
		"args": {"rock": {"type": "id"}, "ore": {"type": "string", "min": 1, "max": 64}, "until_cargo": {"type": "float", "min": 0.0, "max": 100000.0}}})
	register_executor("go_sell", GoSellExec.new(), {"level": "L1", "rate": "intent",
		"summary": "Fly to a trader in this system and sell an item (ore = all mined ore) at its price.",
		"args": {"item": item_arg, "units": {"type": "float", "min": 0.0, "max": 1000000.0},
			"min_price": {"type": "int", "min": 0, "max": 2000000000}, "station": {"type": "station"}}})
	register_executor("go_buy", GoBuyExec.new(), {"level": "L1", "rate": "intent",
		"summary": "Fly to a trader in this system and buy an item into the hold.",
		"args": {"item": item_arg.duplicate(), "units": {"type": "float", "min": 0.0, "max": 1000000.0},
			"max_price": {"type": "int", "min": 0, "max": 2000000000}, "station": {"type": "station"}}})
	register_executor("attack", AttackExec.new(), {"level": "L1", "rate": "intent",
		"summary": "Fight a ship or station until it is destroyed (standoff keeps range, close goes to 150 m).",
		"args": {"body": {"type": "id", "required": true}, "style": {"type": "enum", "values": ["close", "standoff"]}}})
	register_executor("flee", FleeExec.new(), {"level": "L1", "rate": "intent",
		"summary": "Boost away from a threat (default: the nearest hostile) toward a dock if one lies that way.",
		"args": {"from": {"type": "id"}}})


## Adds an executor and registers its command (`spec` as `Commands.register`, "rate": "intent" for orders).
func register_executor(intent_name: String, ex: IntentExecutor, spec: Dictionary) -> void:
	_executors[intent_name] = ex
	var cmds := Commands.of(main)
	if cmds != null:
		cmds.register(intent_name, spec, _cmd_validate.bind(intent_name), _cmd_execute.bind(intent_name))


## True when `name` is a registered intent (the rules may start these).
func has_intent(intent_name: String) -> bool:
	return _executors.has(intent_name)


## The seat's fire policy ("hold" | "return" | "free"); "return" for a seat that never set one. The observer reads it.
func fire_policy_of(seat_id: String) -> String:
	var c := _ctx.get(seat_id, null) as AutopilotCtx
	return c.fire_policy if c != null else "return"


## The intent now active for `seat_id`, null when none (a finished one is not "current").
func current(seat_id: String) -> Intent:
	var it: Intent = _active.get(seat_id, null)
	return it


## True while an intent is active on that ship.
func drives(s: Ship) -> bool:
	if s == null:
		return false
	for sid: String in _active:
		var c := _ctx.get(sid, null) as AutopilotCtx
		if c != null and c.ship == s:
			return true
	return false


## The seat's context (aim profile, fire policy), created on first use; `ship` is refreshed on every call (null when the seat's ship is gone).
func ctx_of(seat: PlayerSession) -> AutopilotCtx:
	var c := _ctx.get(seat.id, null) as AutopilotCtx
	if c == null:
		c = AutopilotCtx.new()
		c.main = main
		c.seat = seat
		# Agent and bot seats aim like a skilled human (1.6); the local human's seat, tests and wingmen-less holders: perfect.
		c.aim = AimProfile.skilled_human() if seat.kind != PlayerSession.Kind.HUMAN else AimProfile.perfect()
		if seat.kind == PlayerSession.Kind.HUMAN:   # "Fly there" flies as well as the player would
			c.cruise_mps = Tuning.g().max_speed
			c.boost = true
		_ctx[seat.id] = c
	# A jump frees the ships of the old system while the seat still holds the reference: a freed ship is no ship (S4 soak, 930 script errors).
	var s: Variant = seat.ship
	c.ship = (s as Ship) if is_instance_valid(s) else null
	return c


## Starts `intent_name` for `seat`, replacing the active intent (which is cancelled first).
func start(seat: PlayerSession, intent_name: String, args: Dictionary) -> CmdResult:
	var bad := _check(seat, intent_name, args)
	if bad != null:
		return bad
	var ctx := ctx_of(seat)
	var ex := _executors[intent_name] as IntentExecutor
	cancel(seat.id, "replaced by " + intent_name)
	var it := Intent.new()
	it.id = _next_id
	_next_id += 1
	it.name = intent_name
	it.args = args.duplicate(true)
	it.seat_id = seat.id
	it.started_tick = main.host_tick()
	ctx.steer = SteerState.new()
	ctx.steer.unwedge = ctx.boost   # his own ship: he looks away while it flies
	_holding.erase(seat.id)
	ex.start(ctx, it)
	_active[seat.id] = it
	_last_phase[seat.id] = it.phase
	seat.intent = it.to_dict()
	intent_changed.emit(seat.id, it)
	var est := -1.0
	if it.goal_dist_m >= 0.0 and not it.standing:
		est = it.goal_dist_m / (ctx.cruise_mps * 0.7)
	return CmdResult.success({"intent": it.to_dict()}, est)


## Cancels the active intent of `seat_id` (if any); the ship holds afterwards.
func cancel(seat_id: String, reason := "cancelled") -> void:
	var it := current(seat_id)
	if it == null:
		return
	it.state = Intent.State.CANCELLED
	it.reason = reason
	_end(seat_id, it)


# --- commands --------------------------------------------------------------------------

func _cmd_validate(seat: PlayerSession, args: Dictionary, intent_name: String) -> CmdResult:
	return _check(seat, intent_name, args)


func _cmd_execute(seat: PlayerSession, args: Dictionary, intent_name: String) -> CmdResult:
	return start(seat, intent_name, args)


func _x_fire_policy(seat: PlayerSession, args: Dictionary) -> CmdResult:
	var c := ctx_of(seat)
	var old := c.fire_policy
	c.fire_policy = args["policy"] as String
	return CmdResult.success({"policy": c.fire_policy, "changed": old != c.fire_policy})


func _x_cancel(seat: PlayerSession, _args: Dictionary) -> CmdResult:
	var had := current(seat.id) != null
	cancel(seat.id)
	if seat.ship != null and is_instance_valid(seat.ship):
		_holding[seat.id] = true
	return CmdResult.success({"cancelled": had})


## null when `seat` may run `intent_name` with `args`, else the failing result.
func _check(seat: PlayerSession, intent_name: String, args: Dictionary) -> CmdResult:
	if not _executors.has(intent_name):
		return CmdResult.fail("unknown_command", "Unknown intent.")
	if Main.observer:
		return CmdResult.fail("refused", "Nothing flies in observer mode.")
	var s := seat.ship
	if s == null or not is_instance_valid(s) or not s.alive or not s.is_inside_tree():
		return CmdResult.fail("no_ship", "You have no ship to fly.")
	if s.is_escape and not (seat.is_local() and s == main.player):
		return CmdResult.fail("not_allowed", "A shuttle cannot take orders.")   # only the owner's own shuttle flies home (P5)
	if s == main.player and main.ctrl.driver != seat.id:
		return CmdResult.fail("not_allowed", InputSetup.expand("Hand over first ({agent_handover})."))
	var ex := _executors[intent_name] as IntentExecutor
	return ex.validate(ctx_of(seat), args)


# --- ticking ---------------------------------------------------------------------------

func _physics_process(delta: float) -> void:
	if Main.observer or main == null:
		return
	_ticks += 1
	var sd := Seats.of(main)
	if sd == null:
		return
	for seat_id: String in _active.keys():
		var it := _active[seat_id] as Intent
		var seat := sd.get_seat(seat_id)
		if seat == null:
			_active.erase(seat_id)
			continue
		_tick_one(seat, it, delta)
	_tick_fire(sd, delta)
	_rules.tick()
	for seat_id: String in _holding.keys():
		var seat := sd.get_seat(seat_id)
		var s: Ship = seat.ship if seat != null else null
		if s == null or not is_instance_valid(s) or not s.alive or _active.has(seat_id) \
				or (s == main.player and main.ctrl.driver != seat_id):
			_holding.erase(seat_id)
			continue
		Steer.hold(s)


## Fire policy of every seat whose ship an autopilot owns: seats of agents and bots (any ship but the owner's, which
## only while handed over). Seats whose intent shoots for them (attack, mine) are left to it.
func _tick_fire(sd: Seats, delta: float) -> void:
	for seat in sd.all():
		var s := seat.ship
		if s == null or not is_instance_valid(s) or not s.alive or not s.is_inside_tree() or s.is_escape:
			continue
		if s == main.player:
			if main.ctrl.driver != seat.id:
				continue
		elif seat.kind == PlayerSession.Kind.HUMAN:
			continue
		var it := current(seat.id)
		if it != null and (it.name == "attack" or it.name == "mine"):
			continue
		var facing := it == null or it.name == "hold"
		_fire.tick(ctx_of(seat), delta, facing)


func _tick_one(seat: PlayerSession, it: Intent, delta: float) -> void:
	var ctx := ctx_of(seat)
	var ex := _executors[it.name] as IntentExecutor
	var s := ctx.ship
	if s == null or not is_instance_valid(s) or not s.alive:
		it.state = Intent.State.FAILED
		it.reason = "ship lost"
	elif s == main.player and main.ctrl.driver != seat.id:
		it.state = Intent.State.CANCELLED
		it.reason = "control taken back"
	else:
		ex.tick(ctx, it, delta)
		if it.state == Intent.State.ACTIVE and ctx.steer != null and ctx.steer.lost:
			it.state = Intent.State.FAILED
			it.reason = "Stuck: the ship cannot get free."
	if it.state != Intent.State.ACTIVE:
		_end(seat.id, it)
		return
	if it.phase != _last_phase.get(seat.id, ""):
		_last_phase[seat.id] = it.phase
		seat.intent = it.to_dict()
		intent_changed.emit(seat.id, it)
	elif _ticks % SEAT_REFRESH_TICKS == 0:
		seat.intent = it.to_dict()


## Closes `it` (state already set): neutral commands, the seat shows the final state, the ship holds, listeners hear it.
func _end(seat_id: String, it: Intent) -> void:
	_active.erase(seat_id)
	_last_phase.erase(seat_id)
	var sd := Seats.of(main)
	var seat := sd.get_seat(seat_id) if sd != null else null
	if seat != null:
		var ctx := ctx_of(seat)
		if ctx.ship != null and is_instance_valid(ctx.ship):
			(_executors[it.name] as IntentExecutor).stop(ctx, it)
			if ctx.ship.alive:
				_holding[seat_id] = true
		seat.intent = it.to_dict()
	intent_changed.emit(seat_id, it)


func _on_seat_removed(seat_id: String) -> void:
	_leave_stopped(seat_id)
	_fire.forget(seat_id)
	_rules.forget(seat_id)
	_active.erase(seat_id)
	_ctx.erase(seat_id)
	_holding.erase(seat_id)
	_last_phase.erase(seat_id)


## A removed seat's ship may stay in the world (a duel side): without this it flies on with the last order's thrust.
## `seat.ship` is already null here, the context still knows the ship.
func _leave_stopped(seat_id: String) -> void:
	var ctx := _ctx.get(seat_id, null) as AutopilotCtx
	if ctx == null or not is_instance_valid(ctx.ship) or (ctx.ship == main.player and main.ctrl.driver != seat_id):
		return
	var it := current(seat_id)
	if it != null:
		(_executors[it.name] as IntentExecutor).stop(ctx, it)
	Steer.hold(ctx.ship)
	ctx.ship.cmd_fire = false
	ctx.ship.cmd_fire_secondary = false


func _on_ship_changed(seat: PlayerSession, _old: Ship, _new: Ship) -> void:
	cancel(seat.id, "ship changed")
	_holding.erase(seat.id)   # the new ship is not braked on behalf of an order it never got
