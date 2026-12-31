class_name SeatWatchdog
extends Node
## Host-side watchdog and budget enforcement for agent seats (docs/plan-mp-stage1.md, 3.7; MP3: the host decides, not
## the agent's own report; MP4: everything is counted in game time, physics ticks / tick rate, so a paused game never
## makes a seat stuck).
##
## Every CHECK_TICKS physics ticks each non-local seat is looked at. **Progress** in a window is any of: an intent
## ended DONE; the seat's own cargo changed; one of its own commands settled credits (a trade, a mission payout: `Commands.executed`, ok, `data.credits`). The credit balance itself is never read: in stage 1 all seats share the owner's record, so it moves with other players' deals; `Intent.goal_dist_m` shrank to <= 95 % of the last mark; the intent is
## `standing` and `on_station`; the seat has no intent at all (idle is the agent's choice, the bridge's budget bounds
## it). The stuck clock runs only while a seat has an intent and shows none of these. `mp_stuck_game_s` without
## progress, or `mp_stuck_fail_streak` FAILED ends of the same intent name in a row, is **stuck**: event `stuck`,
## signal `stuck`, safe orders (origin "system"), clock and streak restart. `mp_stuck_park_count` stuck events within
## WINDOW_S game seconds park the seat (`parked = "stuck"`). A parked seat is refused every command except `status`,
## `catalog` and queries (gate "parked"); observe still works. `unpark` is the owner's action (F7 panel, inspector).
## The seat-port `budget` op ends here as well: `on_budget` (called from `SeatPort.handle_budget`).
##
## **Refused commands (S14, docs/plan-sandbox-track.md).** Refused orders open no intent, so the clocks above never see
## them: in the K8 soak a local model sent 911 `mine` orders at an empty rock and nothing parked it. Now every command of
## origin "seat" that the command layer answers with an error counts; REFUSAL_STREAK of them in a row (no accepted action
## order between) mark the seat stuck (event `stuck`, alert, signal, safe orders) and park it (`parked = "stuck"`) at once.
## Not counted: answers that are not the agent's mistake (`paused`, `rate_limited`, `internal`, `parked`, `no_seat`; `no_ship` only for the respawn gap plus SHIPLESS_MARGIN_S)
## and orders of other origins. Not resetting: queries, `say`, `fire_policy` (a seat polling `status` between refusals
## is still looping). Resetting: an accepted L1 order, an intent that ended DONE, `unpark`.

signal stuck(seat_id: String, info: Dictionary)
signal parked(seat_id: String, reason: String)

const CHECK_TICKS := 60
## Stuck events older than this many game seconds no longer count towards parking.
const WINDOW_S := 3600.0
## Safe orders send a seat to a friendly dock at most this far away, else they hold.
const DOCK_RADIUS_M := 5000.0
## A goal distance counts as shrunk when it fell to this share of the last mark.
const SHRINK_TO := 0.95
## Refused commands in a row that park a seat (S14). The plan row says "more than 10" and its test says "parks after
## <= 10 refusals": the 10th refusal parks, so a streak of 10 is the most a seat can ever send.
const REFUSAL_STREAK := 10
## Command answers that are no mistake of the agent: not counted, not a reset either. `no_ship` is a state, not a
## misjudgement: a wingman seat gets it for the whole respawn gap (60 s) and its own bot keeps asking (soak 2026-12-12:
## 21 `follow` refusals in one gap parked a healthy wingman). It is excluded only for a grace period, see
## SHIPLESS_MARGIN_S: the stuck timer does not cover a shipless seat (no intent, so no clock), and a seat that asks for
## ever without a ship would burn tokens without limit.
const NOT_REFUSALS: PackedStringArray = ["paused", "rate_limited", "internal", "parked", "no_seat"]
## `no_ship` answers are free while the seat has been shipless for less than `mp_wingman_respawn_s` + this many game
## seconds (the respawn gap plus a margin). After that every further `no_ship` counts as a refusal like any other.
const SHIPLESS_MARGIN_S := 15.0
const GATE_ID := "parked"
const OPEN_COMMANDS: Array[String] = ["status", "catalog"]

var main: Main

var _ticks := 0
## seat id -> {"mark": host tick of the last progress, "intent_id", "dist", "cargo", "fail_name", "fail_n",
## "done", "refused_n", "refused_last", "noship_tick" (host tick of the first `no_ship` answer of the current shipless
## spell, -1 if none), "stucks": Array[float] (game seconds), "stuck_on": bool}
var _w: Dictionary = {}
var _ap: Autopilots


static func of(m: Main) -> SeatWatchdog:
	return m.mp_node("SeatWatchdog") as SeatWatchdog


func setup(m: Main) -> void:
	main = m
	if Main.observer:
		return
	_ap = Autopilots.of(m)
	if _ap != null:
		_ap.intent_changed.connect(_on_intent_changed)
	var sd := Seats.of(m)
	if sd != null:
		sd.seat_removed.connect(func(id: String) -> void: _w.erase(id))
	var cmds := Commands.of(m)
	if cmds != null:
		cmds.add_gate(GATE_ID, _gate)
		cmds.executed.connect(_on_executed)


func _physics_process(_delta: float) -> void:
	if Main.observer or main == null or main.seats == null:
		return
	_ticks += 1
	if _ticks % CHECK_TICKS != 0:
		return
	for seat in main.seats.all():
		if seat.is_local() or seat.kind == PlayerSession.Kind.HUMAN or seat.parked != "":
			continue
		_check(seat)


# --- public API (3.7) ----------------------------------------------------------------------------

## The owner lets a parked seat act again (also a budget park). The clocks and the stuck count start fresh.
func unpark(seat_id: String) -> void:
	var seat := _seat(seat_id)
	if seat == null or seat.parked == "":
		return
	var old := seat.parked
	seat.parked = ""
	var st := _state(seat_id)
	st["stucks"] = []
	st["fail_n"] = 0
	st["refused_n"] = 0
	st["noship_tick"] = -1
	st["mark"] = main.host_tick()
	_alert(seat_id, "parked", false)
	_alert(seat_id, "stuck", false)
	_event(seat_id, "unparked", {"was": old})


## `fire_policy return`, then `go_dock` to the nearest friendly dock within DOCK_RADIUS_M, else `hold`; origin "system".
func safe_orders(seat_id: String) -> void:
	var seat := _seat(seat_id)
	var cmds := Commands.of(main)
	if seat == null or cmds == null:
		return
	cmds.submit(seat_id, "fire_policy", {"policy": "return"}, "system")
	if seat.docked_at != "":
		cmds.submit(seat_id, "cancel_intent", {}, "system")
		return
	var dock := _nearest_dock(seat)
	if dock != "" and cmds.submit(seat_id, "go_dock", {"station": dock}, "system").ok:
		return
	cmds.submit(seat_id, "hold", {}, "system")


## The seat-port `budget` op (state "ok" | "warn" | "exhausted"). Returns the reply fields for `SeatPort`.
func on_budget(seat: PlayerSession, fields: Dictionary) -> Dictionary:
	var state := fields.get("state", "ok") as String
	var info := {"state": state, "used": fields.get("used", 0), "limit": fields.get("limit", 0),
		"window": fields.get("window", "session")}
	match state:
		"warn":
			_event(seat.id, "budget", info)
			_alert(seat.id, "budget_warn", true)
		"exhausted":
			_event(seat.id, "budget", info)
			_alert(seat.id, "budget_warn", false)
			safe_orders(seat.id)
			if seat.parked == "":
				_park(seat, "budget")
		_:
			_alert(seat.id, "budget_warn", false)
			if seat.parked == "budget":
				unpark(seat.id)
			_event(seat.id, "budget", info)
	return {"ok": true, "parked": seat.parked}


# --- gate ----------------------------------------------------------------------------------------

func _gate(seat: PlayerSession, cmd: String, _args: Dictionary, _origin: String) -> CmdResult:
	if seat.parked == "" or OPEN_COMMANDS.has(cmd):
		return null
	var cmds := Commands.of(main)
	if cmds != null:
		for e in cmds.catalog():
			if e["name"] == cmd and e["level"] == "query":
				return null
	return CmdResult.fail("parked", "This seat is parked (%s); the owner has to unpark it." % seat.parked)


# --- watching ------------------------------------------------------------------------------------

func _check(seat: PlayerSession) -> void:
	var st := _state(seat.id)
	var now := main.host_tick()
	var progress := false
	var cargo := _cargo_of(seat)
	if absf(cargo - (st["cargo"] as float)) > 0.01:
		progress = true
	st["cargo"] = cargo
	if st["done"] as bool:
		progress = true
		st["done"] = false
	var it := _ap.current(seat.id) if _ap != null else null
	if it == null:
		progress = true
		st["intent_id"] = -1
	else:
		if it.id != (st["intent_id"] as int):
			if (st["intent_id"] as int) == -1:
				st["mark"] = now   # the first order after idle opens the window
			st["intent_id"] = it.id
			st["dist"] = it.goal_dist_m   # a new order is not progress by itself, only a window of its own
		elif it.goal_dist_m >= 0.0:
			var mark := st["dist"] as float
			if mark < 0.0:
				st["dist"] = it.goal_dist_m
			elif it.goal_dist_m <= mark * SHRINK_TO:
				st["dist"] = it.goal_dist_m
				progress = true
		if it.standing and it.on_station:
			progress = true
	if progress:
		st["mark"] = now
		if st["stuck_on"] as bool:
			st["stuck_on"] = false
			_alert(seat.id, "stuck", false)
	var elapsed := float(now - (st["mark"] as int)) / float(Engine.physics_ticks_per_second)
	var t := Tuning.g()
	var reason := ""
	if (st["fail_n"] as int) >= t.mp_stuck_fail_streak:
		reason = "%s failed %d times in a row" % [st["fail_name"], st["fail_n"]]
	elif it != null and elapsed >= t.mp_stuck_game_s:
		reason = "no progress for %d s" % roundi(elapsed)
	if reason != "":
		_on_stuck(seat, it, reason)


func _on_stuck(seat: PlayerSession, it: Intent, reason: String) -> void:
	var st := _state(seat.id)
	var now_s := float(main.host_tick()) / float(Engine.physics_ticks_per_second)
	var info := {"reason": reason, "intent": it.name if it != null else str(st["fail_name"]),
		"phase": it.phase if it != null else ""}
	st["mark"] = main.host_tick()
	st["fail_n"] = 0
	st["stuck_on"] = true
	var recent: Array = []
	for s: Variant in (st["stucks"] as Array):
		if now_s - (s as float) <= WINDOW_S:
			recent.append(s)
	recent.append(now_s)
	st["stucks"] = recent
	_event(seat.id, "stuck", info)
	_alert(seat.id, "stuck", true)
	stuck.emit(seat.id, info)
	safe_orders(seat.id)
	if recent.size() >= Tuning.g().mp_stuck_park_count:
		_park(seat, "stuck")


func _park(seat: PlayerSession, reason: String) -> void:
	seat.parked = reason
	_event(seat.id, "parked", {"reason": reason})
	_alert(seat.id, "parked", true)
	parked.emit(seat.id, reason)


## Commands that carry `data.credits` but are no progress: the `status` query reports the shared balance, the rest spend.
const NOT_PROGRESS: PackedStringArray = ["status", "repair", "buy", "buy_kit", "buy_blueprint"]


## An own earning command that settled credits counts as progress (the shared record's balance does not, see the header).
## Every answer also feeds the refusal streak (S14).
func _on_executed(seat_id: String, cmd: String, _args: Dictionary, result: CmdResult, origin: String) -> void:
	_count_refusal(seat_id, cmd, result, origin)
	if NOT_PROGRESS.has(cmd):
		return
	if result.ok and result.data.has("credits") and _w.has(seat_id):
		(_w[seat_id] as Dictionary)["done"] = true


## S14: the refused-command streak of an agent seat. Synchronous with the refused command: the seat is parked before its
## next order reaches the gate; the events and the safe orders follow in the same frame (they submit commands, which must
## not run inside the answer that is still being announced).
func _count_refusal(seat_id: String, cmd: String, result: CmdResult, origin: String) -> void:
	if origin != "seat" or main == null:
		return
	var seat := _seat(seat_id)
	if seat == null or seat.is_local() or seat.kind == PlayerSession.Kind.HUMAN or seat.parked != "":
		return
	var st := _state(seat_id)
	if _has_ship(seat):
		st["noship_tick"] = -1
	if result.ok:
		if _is_action(cmd):
			st["refused_n"] = 0
			st["noship_tick"] = -1
		return
	if result.code == "no_ship":
		# A state for the length of a respawn gap, a refusal when the seat stays shipless longer.
		var now := main.host_tick()
		if (st["noship_tick"] as int) < 0:
			st["noship_tick"] = now
		var grace := Tuning.g().mp_wingman_respawn_s + SHIPLESS_MARGIN_S
		if float(now - (st["noship_tick"] as int)) / float(Engine.physics_ticks_per_second) <= grace:
			return
	elif NOT_REFUSALS.has(result.code):
		return
	else:
		st["noship_tick"] = -1   # a different answer: the seat has a ship (or never asks for one)
	var n := (st["refused_n"] as int) + 1
	st["refused_n"] = n
	st["refused_last"] = "%s: %s" % [cmd, result.code]
	if n < REFUSAL_STREAK:
		return
	st["refused_n"] = 0
	seat.parked = "stuck"
	_park_refused.call_deferred(seat_id, n, st["refused_last"] as String)


func _park_refused(seat_id: String, n: int, last: String) -> void:
	var seat := _seat(seat_id)
	if seat == null:
		return
	var st := _state(seat_id)
	var now_s := float(main.host_tick()) / float(Engine.physics_ticks_per_second)
	var it := _ap.current(seat_id) if _ap != null else null
	var info := {"reason": "refused %d times in a row (last: %s)" % [n, last], "intent": it.name if it != null else "",
		"phase": it.phase if it != null else ""}
	st["mark"] = main.host_tick()
	st["stuck_on"] = true
	var recent: Array = []
	for s: Variant in (st["stucks"] as Array):
		if now_s - (s as float) <= WINDOW_S:
			recent.append(s)
	recent.append(now_s)
	st["stucks"] = recent
	_event(seat_id, "stuck", info)
	_alert(seat_id, "stuck", true)
	stuck.emit(seat_id, info)
	safe_orders(seat_id)
	_park(seat, "stuck")


## An accepted order that does something (L1): a refusal streak ends with it. Queries and meta commands do not end it.
func _is_action(cmd: String) -> bool:
	var cmds := Commands.of(main)
	if cmds == null or OPEN_COMMANDS.has(cmd):
		return false
	for e in cmds.catalog():
		if e["name"] == cmd:
			return e["level"] == "L1"
	return false


func _on_intent_changed(seat_id: String, it: Intent) -> void:
	if it.state != Intent.State.DONE and it.state != Intent.State.FAILED:
		return
	var st := _state(seat_id)
	if it.state == Intent.State.DONE:
		st["done"] = true
		st["fail_n"] = 0
		st["refused_n"] = 0
		return
	if st["fail_name"] == it.name:
		st["fail_n"] = (st["fail_n"] as int) + 1
	else:
		st["fail_name"] = it.name
		st["fail_n"] = 1


# --- helpers -------------------------------------------------------------------------------------

func _seat(seat_id: String) -> PlayerSession:
	return main.seats.get_seat(seat_id) if main != null and main.seats != null else null


func _state(seat_id: String) -> Dictionary:
	if not _w.has(seat_id):
		_w[seat_id] = {"mark": main.host_tick(), "intent_id": -1, "dist": -1.0, "cargo": 0.0,
			"fail_name": "", "fail_n": 0, "refused_n": 0, "refused_last": "", "noship_tick": -1, "done": false, "stucks": [], "stuck_on": false}
		var seat := _seat(seat_id)
		if seat != null:
			(_w[seat_id] as Dictionary)["cargo"] = _cargo_of(seat)
	return _w[seat_id] as Dictionary


static func _has_ship(seat: PlayerSession) -> bool:
	return seat.ship != null and is_instance_valid(seat.ship)


static func _cargo_of(seat: PlayerSession) -> float:
	var s := seat.ship
	return s.cargo_used() if s != null and is_instance_valid(s) else 0.0


func _event(seat_id: String, kind: String, fields: Dictionary) -> void:
	var ob := Observer.of(main)
	if ob != null:
		ob.push_event(seat_id, kind, fields)


func _alert(seat_id: String, alert: String, on: bool) -> void:
	var ob := Observer.of(main)
	if ob != null:
		ob.set_alert(seat_id, alert, on)


## Station id of the nearest dock this seat may use within DOCK_RADIUS_M ("home" or an NPC station), "" if none.
func _nearest_dock(seat: PlayerSession) -> String:
	var s := seat.ship
	if s == null or not is_instance_valid(s) or not s.is_inside_tree() or main.system == null:
		return ""
	var best := ""
	var best_d := DOCK_RADIUS_M
	if is_instance_valid(main.station) and main.station.is_inside_tree():
		var d := s.global_position.distance_to(main.station.com_world())
		if d <= best_d:
			best = "home"
			best_d = d
	for st in main.system.npc_stations():
		if not is_instance_valid(st) or Trade.refusal(main.state, st.entry) != "":
			continue
		var d := s.global_position.distance_to(st.com_world())
		if d <= best_d:
			best = st.station_id
			best_d = d
	return best
