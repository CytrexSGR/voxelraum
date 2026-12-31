class_name ObsEvents
extends RefCounted
## Per-seat event rings of the observation (docs/plan-mp-stage1.md 3.5, "Where per-seat events come from"). A ring
## holds 256 events with a per-seat increasing `seq`. Sources: `Seats.docked_changed`, `Commands.executed` (command,
## traded), `Combat` (hit_taken, shield_down) filtered by the seat's ship, `Autopilots.intent_changed`, `Ship.disabled`
## and `Ship.died` of the seat's ship, the seat's ship changing to or from the base shuttle (ejected, rescued), and a
## few `WorldEvents` (system_entered, notify, ship_destroyed). `WorldEvents.docked/undocked/traded` are local-only
## signals and never feed a seat's ring. `tick` (called by the Observer every physics tick) adds what is polled:
## shield_up, hull_low, cargo_full, contact_new / contact_lost and the coalesced hit_taken / under_fire.

signal added(seat_id: String, ev: Dictionary)

const RING := 256
const HULL_LOW := 0.3
const HULL_LOW_REARM := 0.45
## Hits of one source on one seat are summed for this many ticks and reported as one `hit_taken`.
const HIT_WINDOW_TICKS := 10
## `under_fire` repeats only after this many quiet ticks; the alert stays on this long after a hit.
const UNDER_FIRE_QUIET_TICKS := 120
const UNDER_FIRE_ALERT_TICKS := 180
## Who hit a seat's ship is remembered this long after their last hit (the observation's `attackers`).
const ATTACKER_TICKS := 600
const CONTACT_EVERY := 6
const SKIP_COMMAND_LEVELS := ["query"]

var main: Main
var _rings: Dictionary = {}     # seat id -> Array[Dictionary]
var _seq: Dictionary = {}       # seat id -> last seq
var _watch: Dictionary = {}     # seat id -> per-seat tracking
var _pending_hits: Dictionary = {}   # seat id -> {from id -> {"dmg", "tick"}}
var _levels: Dictionary = {}    # command name -> level
var _raid_wired := false
var _hooks: Dictionary = {}     # seat id -> ShipHooks


## The ship signal targets of one seat. Callables bound on one object compare by method, not by their arguments, so
## two seats on one ship (a handover) need one object each.
class ShipHooks:
	extends RefCounted
	var events: WeakRef
	var seat_id: String

	func _init(ev: ObsEvents, id: String) -> void:
		events = weakref(ev)
		seat_id = id

	func disabled(reason: String) -> void:
		var ev := events.get_ref() as ObsEvents
		if ev != null:
			ev.push(seat_id, "disabled", {"reason": reason})

	func died() -> void:
		var ev := events.get_ref() as ObsEvents
		if ev != null:
			ev.push(seat_id, "ship_lost")


func setup(m: Main) -> void:
	main = m
	var seats := m.seats
	if seats != null:
		seats.docked_changed.connect(_on_docked_changed)
		seats.seat_ship_changed.connect(_on_seat_ship_changed)
		seats.seat_added.connect(_on_seat_added)
		seats.seat_removed.connect(_on_seat_removed)
		for seat in seats.all():
			_ring(seat.id)
			_wire_ship(seat, null, seat.ship)
	var cmds := Commands.of(m)
	if cmds != null:
		cmds.executed.connect(_on_executed)
	if m.combat != null:
		m.combat.hit_landed.connect(_on_hit_landed)
		m.combat.shield_hit.connect(_on_shield_hit)
	if m.events != null:
		m.events.system_entered.connect(_on_system_entered)
		m.events.notify.connect(_on_notify)
		m.events.ship_destroyed.connect(_on_ship_destroyed)


## Connects the intent signal of the Autopilots node (1.5): `intent_changed(seat_id, intent)`.
func connect_autopilots(ap: Node) -> void:
	if ap != null and ap.has_signal("intent_changed") and not ap.is_connected("intent_changed", _on_intent_changed):
		ap.connect("intent_changed", _on_intent_changed)


## Appends an event to the ring of `seat_id` (ignored for an unknown seat). Other packages push their kinds here.
func push(seat_id: String, kind: String, fields: Dictionary = {}) -> void:
	if main == null or main.seats == null or main.seats.get_seat(seat_id) == null:
		return
	var ring := _ring(seat_id)
	var seq := (_seq.get(seat_id, 0) as int) + 1
	_seq[seat_id] = seq
	var ev := {"seq": seq, "tick": main.host_tick(), "k": kind}
	for k: Variant in fields:
		ev[k] = fields[k]
	ring.append(ev)
	if ring.size() > RING:
		ring.pop_front()
	added.emit(seat_id, ev)


## Events of `seat_id` with `seq > since_seq`, ascending.
func since(seat_id: String, since_seq: int) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var ring: Array = _rings.get(seat_id, []) as Array
	for e: Variant in ring:
		var d := e as Dictionary
		if (d["seq"] as int) > since_seq:
			out.append(d.duplicate())
	return out


## The newest events of the last `window_ticks` ticks, at most `limit`, ascending.
func recent(seat_id: String, window_ticks: int, limit: int) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var ring: Array = _rings.get(seat_id, []) as Array
	var now := main.host_tick()
	var i := ring.size() - 1
	while i >= 0 and out.size() < limit:
		var d := ring[i] as Dictionary
		if now - (d["tick"] as int) > window_ticks:
			break
		out.push_front(d.duplicate())
		i -= 1
	return out


func last_seq(seat_id: String) -> int:
	return _seq.get(seat_id, 0) as int


## True while the seat's ship took a hit in the last `UNDER_FIRE_ALERT_TICKS`.
func under_fire(seat_id: String) -> bool:
	var w := _watch.get(seat_id, {}) as Dictionary
	return w.has("last_hit") and main.host_tick() - (w["last_hit"] as int) <= UNDER_FIRE_ALERT_TICKS


## Who hit the seat's ship lately: {source NetId (0 unknown): {"tick": last hit, "dmg": damage since the first of them}}.
func hitters(seat_id: String) -> Dictionary:
	var all := (_watch.get(seat_id, {}) as Dictionary).get("hitters", {}) as Dictionary
	for from: int in all.keys():
		if main.host_tick() - (all[from]["tick"] as int) > ATTACKER_TICKS:
			all.erase(from)
	return all


func _ring(seat_id: String) -> Array:
	if not _rings.has(seat_id):
		_rings[seat_id] = []
	return _rings[seat_id] as Array


func _id_of(n: Node) -> int:
	var ids := NetIds.of(main)
	return ids.id_of(n) if ids != null and n != null and is_instance_valid(n) else 0


## Seats that hear about the owner's world: the local seat and a seat that drives the local ship.
func _owner_seats() -> Array[PlayerSession]:
	var out: Array[PlayerSession] = []
	if main.seats == null:
		return out
	for seat in main.seats.all():
		if seat.is_local() or seat.driving_local:
			out.append(seat)
	return out


# --- signal handlers ---------------------------------------------------------------------------

func _on_docked_changed(seat: PlayerSession, old_station: String, new_station: String) -> void:
	if old_station != "":
		push(seat.id, "undocked", {"station": old_station})
	if new_station != "":
		push(seat.id, "docked", {"station": new_station})


func _on_seat_added(seat: PlayerSession) -> void:
	_ring(seat.id)
	_wire_ship(seat, null, seat.ship)


func _on_seat_removed(seat_id: String) -> void:
	_rings.erase(seat_id)
	_seq.erase(seat_id)
	_watch.erase(seat_id)
	_pending_hits.erase(seat_id)
	_hooks.erase(seat_id)   # a freed hook object drops its connections


func _on_seat_ship_changed(seat: PlayerSession, old_ship: Ship, new_ship: Ship) -> void:
	_wire_ship(seat, old_ship, new_ship)
	var w := _w(seat.id)
	w.erase("contacts")   # a new ship starts a new contact picture, silently
	if old_ship != null and new_ship != null and is_instance_valid(old_ship) and is_instance_valid(new_ship):
		if new_ship.is_escape and not old_ship.is_escape:
			push(seat.id, "ejected")
		elif old_ship.is_escape and not new_ship.is_escape:
			push(seat.id, "rescued", {"station": seat.docked_at})


func _wire_ship(seat: PlayerSession, old_ship: Ship, new_ship: Ship) -> void:
	var h := _hooks.get(seat.id) as ShipHooks
	if h == null:
		h = ShipHooks.new(self, seat.id)
		_hooks[seat.id] = h
	if old_ship != null and is_instance_valid(old_ship):
		if old_ship.disabled.is_connected(h.disabled):
			old_ship.disabled.disconnect(h.disabled)
		if old_ship.died.is_connected(h.died):
			old_ship.died.disconnect(h.died)
	if new_ship != null and is_instance_valid(new_ship):
		if not new_ship.disabled.is_connected(h.disabled):
			new_ship.disabled.connect(h.disabled)
		if not new_ship.died.is_connected(h.died):
			new_ship.died.connect(h.died)


func _on_executed(seat_id: String, cmd: String, _args: Dictionary, result: CmdResult, _origin: String) -> void:
	if (cmd == "sell" or cmd == "buy") and result.ok and result.data.has("item"):
		var d := result.data
		push(seat_id, "traded", {"item": str(d.get("item", "")), "units": snappedf(d.get("units", 0.0) as float, 0.1),
			"credits": d.get("credits", 0) as int, "station": str(d.get("station", ""))})
	if not SKIP_COMMAND_LEVELS.has(_level_of(cmd)):
		push(seat_id, "command", {"cmd": cmd, "ok": result.ok, "code": result.code})


func _level_of(cmd: String) -> String:
	if not _levels.has(cmd):
		var cmds := Commands.of(main)
		if cmds != null:
			for row in cmds.catalog():
				_levels[row["name"] as String] = row["level"] as String
	return _levels.get(cmd, "") as String


func _on_hit_landed(source: Node, target: VoxelBody, _layer: int, amount: float, _pos: Vector3) -> void:
	var ship := target as Ship
	if ship == null or main.seats == null:
		return
	var seat := main.seats.seat_of_ship(ship)
	if seat == null:
		return
	var from := _id_of(source)
	var per := _pending_hits.get(seat.id, {}) as Dictionary
	var row := per.get(from, {"dmg": 0.0, "tick": main.host_tick()}) as Dictionary
	row["dmg"] = (row["dmg"] as float) + amount
	per[from] = row
	_pending_hits[seat.id] = per
	var w := _w(seat.id)
	w["last_hit"] = main.host_tick()
	var all := hitters(seat.id)
	var hit := all.get(from, {"dmg": 0.0}) as Dictionary
	all[from] = {"tick": main.host_tick(), "dmg": (hit["dmg"] as float) + amount}
	w["hitters"] = all


func _on_shield_hit(body: VoxelBody, _pos: Vector3, collapsed: bool) -> void:
	var ship := body as Ship
	if not collapsed or ship == null or main.seats == null:
		return
	var seat := main.seats.seat_of_ship(ship)
	if seat == null:
		return
	var w := _w(seat.id)
	if (w.get("shield", "") as String) != "down":
		w["shield"] = "down"
		push(seat.id, "shield_down")


func _on_system_entered(system_id: int) -> void:
	for seat in _owner_seats():
		push(seat.id, "jumped", {"system": system_id})


func _on_notify(text: String, _level: int, _action: String) -> void:
	for seat in _owner_seats():
		push(seat.id, "notice", {"text": text.left(200), "untrusted": true})


func _on_ship_destroyed(_system_id: int, ship: Ship, killer: Node) -> void:
	var k := killer as Ship
	if k == null or main.seats == null:
		return
	var seat := main.seats.seat_of_ship(k)
	if seat != null and ship != null:
		push(seat.id, "kill", {"target": _id_of(ship), "kind": "ship"})


func _on_warning(_raid_index: int, size: int, seconds: float) -> void:
	if main.seats == null:
		return
	for seat in main.seats.all():
		push(seat.id, "raid_warning", {"seconds": snappedf(seconds, 0.1), "size": size})


## `intent_changed(seat_id, intent)`: started, phase change, done, failed, cancelled (Autopilots, 1.5).
func _on_intent_changed(seat_id: String, intent: Variant) -> void:
	var d: Dictionary = {}
	if intent is Dictionary:
		d = intent as Dictionary
	elif typeof(intent) == TYPE_OBJECT and is_instance_valid(intent) and (intent as Object).has_method("to_dict"):
		var v: Variant = (intent as Object).call("to_dict")
		if v is Dictionary:
			d = v as Dictionary
	if d.is_empty():
		return
	var w := _w(seat_id)
	var iid := d.get("id", 0) as int
	var iname := str(d.get("name", ""))
	var state := str(d.get("state", "active"))
	var phase := str(d.get("phase", ""))
	var seen_id := w.get("intent_id", -1) as int
	if iid != seen_id:
		w["intent_id"] = iid
		w["intent_phase"] = phase
		push(seat_id, "intent_started", {"intent": iname})
	elif state == "active" and phase != (w.get("intent_phase", "") as String):
		w["intent_phase"] = phase
		push(seat_id, "intent_phase", {"intent": iname})
	if state == "done":
		var note := str(d.get("reason", ""))
		push(seat_id, "intent_done", {"intent": iname} if note == "" else {"intent": iname, "reason": note.left(120)})
	elif state == "failed" or (state == "cancelled" and not str(d.get("reason", "")).begins_with("replaced by")):
		var why := str(d.get("reason", "")) if state == "failed" else "cancelled"
		push(seat_id, "intent_failed", {"intent": iname, "reason": why.left(120)})


# --- polled events -----------------------------------------------------------------------------

func _w(seat_id: String) -> Dictionary:
	if not _watch.has(seat_id):
		_watch[seat_id] = {}
	return _watch[seat_id] as Dictionary


## Called by the Observer every physics tick.
func tick() -> void:
	if main.seats == null:
		return
	if not _raid_wired and main.raid != null:
		_raid_wired = true
		main.raid.warning_started.connect(_on_warning)
	var now := main.host_tick()
	_flush_hits(now)
	for seat in main.seats.all():
		var s := seat.ship
		if s == null or not is_instance_valid(s) or not s.alive:
			continue
		_poll_ship(seat, s)
		if (now + _stagger(seat.id)) % CONTACT_EVERY == 0:
			_poll_contacts(seat, s)


func _stagger(seat_id: String) -> int:
	return seat_id.hash() % CONTACT_EVERY


func _flush_hits(now: int) -> void:
	for seat_id: String in _pending_hits.keys():
		var per := _pending_hits[seat_id] as Dictionary
		for from: int in per.keys():
			var row := per[from] as Dictionary
			if now - (row["tick"] as int) < HIT_WINDOW_TICKS:
				continue
			per.erase(from)
			push(seat_id, "hit_taken", {"from": from, "dmg": snappedf(row["dmg"] as float, 0.1)})
			var w := _w(seat_id)
			if now - (w.get("under_fire_tick", -100000) as int) >= UNDER_FIRE_QUIET_TICKS:
				w["under_fire_tick"] = now
				push(seat_id, "under_fire", {"from": from})
		if per.is_empty():
			_pending_hits.erase(seat_id)


func _poll_ship(seat: PlayerSession, s: Ship) -> void:
	var w := _w(seat.id)
	var sh := s.shield
	var st := "none"
	if sh != null and is_instance_valid(sh):
		st = "up" if sh.state == ShieldSystem.State.UP else ("down" if sh.state == ShieldSystem.State.DOWN else "none")
	var prev := w.get("shield", "") as String
	if prev == "":
		w["shield"] = st
	elif st != prev:
		w["shield"] = st
		if st == "up" and prev == "down":
			push(seat.id, "shield_up")
		elif st == "down":
			push(seat.id, "shield_down")
	var hull := s.hull_fraction()
	var low := w.get("hull_low", false) as bool
	if not low and hull < HULL_LOW:
		w["hull_low"] = true
		push(seat.id, "hull_low", {"hull": snappedf(hull, 0.01)})
	elif low and hull > HULL_LOW_REARM:
		w["hull_low"] = false
	var full := w.get("cargo_full", false) as bool
	if s.cargo_full and not full:
		w["cargo_full"] = true
		push(seat.id, "cargo_full")
	elif not s.cargo_full and full:
		w["cargo_full"] = false


func _poll_contacts(seat: PlayerSession, s: Ship) -> void:
	var w := _w(seat.id)
	var now_set := {}
	var kinds := {}
	var host := {}
	for b in Sensors.contacts(s):
		var id := _id_of(b)
		if id > 0:
			now_set[id] = true
			kinds[id] = Sensors.kind_of(b)
			host[id] = Sensors.is_hostile(s, b)
	if w.has("contacts"):
		var old := w["contacts"] as Dictionary
		for id: int in now_set:
			if not old.has(id):
				push(seat.id, "contact_new", {"id": id, "kind": kinds[id], "hostile": host[id]})
		for id: int in old:
			if not now_set.has(id):
				push(seat.id, "contact_lost", {"id": id})
	w["contacts"] = now_set
