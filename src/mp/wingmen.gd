class_name Wingmen
extends Node
## The owner's two milestone scenes (docs/plan-mp-stage1.md 3.10 and package 1.9, Main child "Wingmen"):
## a seat with role "wingman" flies its own ship next to the owner; a seat with role "pilot" gets the owner's ship
## handed over (F6 or the host flag) and gives it back the moment the owner touches a flight control.
##
## Wingman ship: session-only (not saved), parented under `main.system`, follows through a jump (a fresh ship next to
## the owner after `travel_finished`), respawns `mp_wingman_respawn_s` game seconds after it died, freed with its seat
## (MP10: owner = seat, lifetime = connection plus linger, at most one per seat and `Seats.MAX_SEATS` seats).
## Handover: `driving_local`, `Seats.set_ship`, `PlayerController.set_driver` (3.8); the driver seam does the rest.
## Nothing here runs in observer mode.

## `on` true: the seat now drives the owner's ship; false: the owner has it back.
signal handover_changed(seat_id: String, on: bool)
## S14: a wingman ship came into the world (spawn, respawn, the new one after a jump) / died. The soak measures the
## respawn delay between the two (`mp_wingman_respawn_s`).
signal wingman_spawned(seat_id: String)
signal wingman_lost(seat_id: String)

## Ticks between two tries while a spawn spot or a handover is not available yet.
const RETRY_TICKS := 30

var main: Main
## Set by the host harness (`--handover=<seat>`): hand over to this seat as soon as it connects.
var auto_handover_seat := ""
## The last answer of the automatic handover (null before the first try); the host flag reports its reason.
var auto_result: CmdResult

var _driving := ""                 # seat id that drives the owner's ship, "" = the owner
var _driven_ship: Ship             # the owner's ship at handover time
var _ships: Dictionary = {}        # seat id -> wingman Ship
var _hold: Dictionary = {}         # seat id -> {"cargo", "goods"} on the way to the new ship after a jump
var _due: Dictionary = {}          # seat id -> host tick at which its wingman is (re)spawned
var _auto_pending := false


static func of(m: Main) -> Wingmen:
	return m.mp_node("Wingmen") as Wingmen


func setup(m: Main) -> void:
	main = m
	if Main.observer or m.autoplay_dir != "":
		set_physics_process(false)
		set_process_unhandled_input(false)
		return
	var port := SeatPort.of(m)
	if port != null:
		port.seat_connected.connect(_on_seat_connected)
		port.seat_disconnected.connect(_on_seat_disconnected)
	if m.seats != null:
		m.seats.seat_removed.connect(_on_seat_removed)
		m.seats.seat_ship_changed.connect(_on_seat_ship_changed)
	if m.ctrl != null:
		m.ctrl.takeover_requested.connect(_on_takeover_requested)
	if m.jump != null:
		m.jump.travel_finished.connect(_on_travel_finished)
	if m.events != null:
		m.events.system_left.connect(_on_system_left)


# --- API (3.10) ----------------------------------------------------------------------------------

## F6 path: role "pilot", connected, not docked, not in build mode, not in the shuttle, not observer, the owner's ship
## alive -> the seat drives it. A refusal says why in the result and as a notice to the owner and the agent.
func handover(seat_id: String) -> CmdResult:
	var r := _try_handover(seat_id)
	if not r.ok:
		_refused(seat_id, r)
	return r


## Gives the ship back to the owner: the intent is cancelled in this tick, the controller drives again, the agent
## hears `handover {on: false}` and the notice "Owner took control". No-op when nobody drives.
func take_back(reason := "owner") -> void:
	if _driving == "":
		return
	var id := _driving
	_driving = ""
	_driven_ship = null
	# The host gave this seat the helm for good: after a lost ship it flies the next one too.
	if id == auto_handover_seat and reason in ["ship lost", "ship changed"]:
		_auto_pending = true
	var ap := Autopilots.of(main)
	if ap != null:
		ap.cancel(id, "control taken back")
	if main.ctrl != null:
		main.ctrl.set_driver("")
	var seat := main.seats.get_seat(id) if main.seats != null else null
	if seat != null:
		seat.driving_local = false
		main.seats.set_ship(id, null)
	_tell(id, "handover", {"on": false, "reason": reason})
	_tell(id, "notice", {"text": "Owner took control"})
	handover_changed.emit(id, false)


## The seat id that flies the owner's ship, "" while the owner does.
func driving_seat() -> String:
	return _driving


## The wingman ship of `seat_id`; null when none (or it is gone).
func wingman_ship(seat_id: String) -> Ship:
	var v: Variant = _ships.get(seat_id, null)
	if v == null or not is_instance_valid(v):
		return null
	return v as Ship


## S14: who gets the credit for a kill. A ship a wingman destroyed counts as the owner's kill: `owner_ship` comes back
## for a wingman ship (and for a hangar drone of the owner's side, stage 2(a) D7; another side's drone gives its carrier), anything else (a stranger, the owner himself, null) comes back unchanged. Kill consumers
## (missions, the faction kill pause, live battles) call this on `ship_destroyed`'s `killer`; `Ship.last_hit_by` itself
## stays the wingman (pirates retaliate against the ship that hit them, `Seats.targets_for`).
static func credited(m: Main, killer: Node, owner_ship: Node) -> Node:
	if m == null or killer == null or owner_ship == null or not is_instance_valid(killer):
		return killer
	var drone := killer as Drone   # D7: a drone's kill is its carrier's: the owner's own when the drone flies on the owner's side
	if drone != null:
		var os := owner_ship as Ship
		if os != null and drone.team == os.team:
			return owner_ship
		return drone.carrier if is_instance_valid(drone.carrier) else killer
	var w := of(m)
	if w != null and w.is_wingman_ship(killer):
		return owner_ship
	return killer


## True for the ship of any wingman seat.
func is_wingman_ship(n: Node) -> bool:
	for id: String in _ships:
		if _ships[id] == n:
			return true
	return false


## F6: take the ship back while an agent drives it, else hand it to the first connected pilot seat.
func toggle_handover() -> CmdResult:
	if _driving != "":
		take_back("owner")
		return CmdResult.success({"on": false})
	var seat := _first_pilot()
	if seat == null:
		var r := CmdResult.fail("no_seat", "No agent pilot is connected.")
		_refused("", r)
		return r
	return handover(seat.id)


## HUD: `{"name": String, "pos": Vector3}` of every live wingman ship in view of the owner.
func marks() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if main == null or main.seats == null:
		return out
	for id: String in _ships:
		var s := wingman_ship(id)
		var seat := main.seats.get_seat(id)
		if s == null or not s.alive or not s.is_inside_tree() or seat == null:
			continue
		out.append({"name": Observer.clean(seat.display_name, 24), "pos": s.global_position})
	return out


## HUD: the line while an agent flies the owner's ship, "" otherwise.
func takeover_line() -> String:
	if _driving == "" or main.seats == null:
		return ""
	var seat := main.seats.get_seat(_driving)
	var who := Observer.clean(seat.display_name, 24) if seat != null else "An agent"
	return "Agent %s is flying. Press %s or any flight key to take over." % [who, InputSetup.label("agent_handover")]


# --- input ---------------------------------------------------------------------------------------

func _unhandled_input(event: InputEvent) -> void:
	if Main.observer or not event.is_action_pressed("agent_handover") or event.is_echo():
		return
	if UiModal.is_open() or StartScreen.title_open:
		return
	get_viewport().set_input_as_handled()
	toggle_handover()


# --- handover ------------------------------------------------------------------------------------

func _try_handover(seat_id: String) -> CmdResult:
	if Main.observer:
		return CmdResult.fail("refused", "Nothing is handed over in observer mode.")
	if main.has_meta(StationMatch.LATCH):   # the pilot seat here is the opponent's (docs/plan-match.md)
		return CmdResult.fail("refused", "Nothing is handed over in a match.")
	var seat := main.seats.get_seat(seat_id) if main.seats != null else null
	if seat == null:
		return CmdResult.fail("no_seat", "No such seat.")
	if seat.role != "pilot":
		return CmdResult.fail("not_allowed", "Only a pilot seat can fly your ship.")
	if not seat.connected:
		return CmdResult.fail("refused", "The agent is not connected.")
	if _driving != "":
		return CmdResult.fail("busy", "An agent is already flying your ship.")
	var p := main.player
	if p == null or not is_instance_valid(p) or not p.alive or not p.is_inside_tree():
		return CmdResult.fail("no_ship", "Your ship is not available.")
	if p.is_escape or (main.escape != null and main.escape.active()):
		return CmdResult.fail("refused", "Not from the shuttle.")
	if main.docked_at != "":
		return CmdResult.fail("refused", "Undock first: nobody takes the helm while docked.")
	if main.build != null and main.build.active:
		return CmdResult.fail("refused", "Leave build mode first.")
	if main.jump != null and main.jump.state != JumpController.State.IDLE:
		return CmdResult.fail("refused", "Not during a jump.")
	if main.ctrl == null or not main.ctrl.auto.is_empty():
		return CmdResult.fail("refused", "The ship is on autoplay.")
	seat.driving_local = true
	main.seats.set_ship(seat_id, p)
	main.ctrl.set_driver(seat_id)
	if main.ctrl.driver != seat_id:
		seat.driving_local = false
		main.seats.set_ship(seat_id, null)
		return CmdResult.fail("refused", "The controls could not be handed over.")
	_driving = seat_id
	_driven_ship = p
	_tell(seat_id, "handover", {"on": true})
	_notify("%s is flying your ship. %s or any flight key takes it back." % [Observer.clean(seat.display_name, 24), InputSetup.label("agent_handover")],
		WorldEvents.Level.INFO)
	handover_changed.emit(seat_id, true)
	return CmdResult.success({"on": true})


## Refusal: toast for the owner, notice for the agent (when the seat exists).
func _refused(seat_id: String, r: CmdResult) -> void:
	_notify("Handover refused: %s" % r.reason, WorldEvents.Level.WARN)
	if seat_id != "":
		_tell(seat_id, "notice", {"text": "Handover refused: %s" % r.reason})


func _first_pilot() -> PlayerSession:
	if main.seats == null:
		return null
	for seat in main.seats.all():
		if seat.role == "pilot" and seat.connected:
			return seat
	return null


## Automatic handover (host flag): tries on connect and again every RETRY_TICKS while the reason may pass (docked,
## jumping, build mode); a reason that cannot pass ends it.
func _auto_try() -> void:
	var r := _try_handover(auto_handover_seat)
	var first := auto_result == null
	auto_result = r
	if r.ok:
		_auto_pending = false
		return
	if first:
		print("WINGMEN automatic handover waits: %s" % r.reason)
	if r.code in ["not_allowed", "no_seat", "busy"]:
		_auto_pending = false


# --- seat port and world signals -----------------------------------------------------------------

func _on_seat_connected(seat: PlayerSession) -> void:
	if Main.observer:
		return
	if seat.role == "wingman":
		var s := wingman_ship(seat.id)
		if s != null and s.alive:
			if seat.ship != s:
				main.seats.set_ship(seat.id, s)   # reconnect inside the linger: the ship is still there
		elif not _due.has(seat.id):
			_due[seat.id] = main.host_tick()
			_spawn_due()
	elif seat.role == "pilot" and not main.has_meta(StationMatch.LATCH):
		_notify("Agent %s is connected. %s hands your ship over." % [Observer.clean(seat.display_name, 24), InputSetup.label("agent_handover")],
			WorldEvents.Level.INFO)
		if auto_handover_seat == seat.id:
			_auto_pending = true
			_auto_try()


func _on_seat_disconnected(seat_id: String, reason: String) -> void:
	if _driving == seat_id:
		take_back("disconnect (%s)" % reason)
	if auto_handover_seat == seat_id:
		_auto_pending = false


func _on_seat_removed(seat_id: String) -> void:
	if _driving == seat_id:
		take_back("seat removed")
	_due.erase(seat_id)
	_hold.erase(seat_id)
	var s := wingman_ship(seat_id)
	_ships.erase(seat_id)
	if s != null:
		s.queue_free()


## The owner's ship changed under a handover (eject, respawn): the agent no longer has what it was given.
func _on_seat_ship_changed(seat: PlayerSession, _old: Ship, new_ship: Ship) -> void:
	if _driving != "" and seat.is_local() and new_ship != _driven_ship:
		take_back("ship changed")


func _on_takeover_requested() -> void:
	if _driving != "":
		take_back("owner")


## The wingman ship does not jump, a new one is spawned on arrival: its hold is taken along.
func _on_system_left(_system_id: int) -> void:
	for id: String in _ships:
		var s := wingman_ship(id)
		if s != null:
			_hold[id] = {"cargo": s.cargo.duplicate(), "goods": s.goods.duplicate()}


func _on_travel_finished(_system_id: int) -> void:
	if Main.observer or main.seats == null:
		return
	for seat in main.seats.all():
		if seat.role != "wingman" or not seat.connected or _due.has(seat.id):
			continue
		var old := wingman_ship(seat.id)
		_ships.erase(seat.id)
		if old != null:
			old.queue_free()
		if not _spawn(seat):
			_due[seat.id] = main.host_tick() + RETRY_TICKS


func _on_wingman_died(seat_id: String, s: Ship) -> void:
	if wingman_ship(seat_id) != s:
		return
	_ships.erase(seat_id)
	var seat := main.seats.get_seat(seat_id)
	if seat == null:
		return
	wingman_lost.emit(seat_id)
	if seat.ship == s:
		main.seats.set_ship(seat_id, null)   # Observer already said ship_lost (it hears `died` first)
	_due[seat_id] = main.host_tick() + ceili(Tuning.g().mp_wingman_respawn_s * float(Engine.physics_ticks_per_second))


# --- ticking -------------------------------------------------------------------------------------

func _physics_process(_delta: float) -> void:
	if Main.observer:
		return
	if _driving != "":
		var p := main.player
		if p == null or not is_instance_valid(p) or not p.alive:
			take_back("ship lost")
	var tick := main.host_tick()
	if not _due.is_empty():
		_spawn_due()
	if _auto_pending and tick % RETRY_TICKS == 0:
		_auto_try()


## Spawns every wingman whose time has come; a spot that is not there yet (owner in a jump) retries later.
func _spawn_due() -> void:
	var tick := main.host_tick()
	for id: String in _due.keys():
		if tick < (_due[id] as int):
			continue
		var seat := main.seats.get_seat(id)
		if seat == null or seat.role != "wingman":
			_due.erase(id)
			continue
		if _spawn(seat):
			_due.erase(id)
		else:
			_due[id] = tick + RETRY_TICKS


## The first place beside the owner with no other wingman in it: right, left, then twice as far, and so on.
func _free_spot(p: Ship, pb: Basis) -> Vector3:
	var off := Tuning.g().mp_wingman_offset
	for k in Seats.MAX_SEATS:
		var side := 1.0 if k % 2 == 0 else -1.0
		var at := p.global_position + pb * Vector3(off.x * side * ((k >> 1) + 1), off.y, off.z)
		if _ships.values().all(func(w: Variant) -> bool:
				return not is_instance_valid(w) or (w as Ship).global_position.distance_to(at) > off.x * 0.5):
			return at
	return p.global_position + pb * off


## A wingman for `seat` next to the owner. False when the owner's ship is not in the world right now.
func _spawn(seat: PlayerSession) -> bool:
	var p := main.player
	if p == null or not is_instance_valid(p) or not p.is_inside_tree() or not p.alive or main.system == null:
		return false
	if main.jump != null and main.jump.state != JumpController.State.IDLE:
		return false
	var t := Tuning.g()
	var bp := Fleet.blueprint(t.mp_wingman_class, "shipwrights", 1)
	var pb := p.global_basis.orthonormalized()
	var xf := Transform3D(pb, _free_spot(p, pb))
	var s := Fleet.spawn(main.system, bp, 0, "", xf)   # class firepower, toughness and turrets as every fleet ship
	s.ejects = false
	s.linear_velocity = p.linear_velocity
	BuildMode.apply_style(s, main.state, "ship")
	main.track_lights(s)
	_ships[seat.id] = s
	main.seats.set_ship(seat.id, s)
	if _hold.has(seat.id):
		var h := _hold[seat.id] as Dictionary
		s.load_hold(h["cargo"] as Dictionary, h["goods"] as Dictionary)
		_hold.erase(seat.id)
	s.died.connect(_on_wingman_died.bind(seat.id, s))
	wingman_spawned.emit(seat.id)
	return true


# --- events --------------------------------------------------------------------------------------

## An event for the agent: into its ring (polling, `wait_for`) and as a live frame (SeatPort.push_event).
func _tell(seat_id: String, kind: String, fields: Dictionary) -> void:
	var obs := Observer.of(main)
	if obs != null:
		obs.push_event(seat_id, kind, fields)
	var port := SeatPort.of(main)
	if port != null:
		var ev := {"k": kind, "tick": main.host_tick()}
		ev.merge(fields)
		port.push_event(seat_id, ev)


func _notify(text: String, level: int) -> void:
	if main.events != null:
		main.events.notify.emit(text, level, "")
