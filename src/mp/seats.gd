class_name Seats
extends Node
## The seat list of one world (Main child "Seats", docs/plan-mp-stage1.md 3.2). The local seat is "the player":
## `local_seat().ship == main.player` after every `Main.set_player`. NPCs pick their targets here
## (`targets_for`, `nearest_target`), never by reading `main.player` themselves.

signal seat_added(seat: PlayerSession)
signal seat_removed(seat_id: String)
signal seat_ship_changed(seat: PlayerSession, old_ship: Ship, new_ship: Ship)
## The only per-seat dock signal; WorldEvents.docked/undocked stay local-only for the existing UI.
signal docked_changed(seat: PlayerSession, old_station: String, new_station: String)

const MAX_SEATS := 8
## A non-local seat keeps `docked_at` this many physics ticks after its ship left the dock range.
const UNDOCK_TICKS := 10

var main: Main
var record: PlayerRecord
var _seats: Array[PlayerSession] = []
var _away_ticks: Dictionary = {}   # seat id -> ticks since the ship left the dock range
var _touched: Dictionary = {}   # seat id -> bodies its ship touched last tick (world only)


static func of(m: Main) -> Seats:
	return m.mp_node("Seats") as Seats


func setup(m: Main) -> void:
	main = m
	record = PlayerRecord.new(m.state)
	var local := _make("local", PlayerSession.Kind.HUMAN, "You")
	local.ship = m.player
	local.docked_at = m.docked_at
	_seats.append(local)


func local_seat() -> PlayerSession:
	return _seats[0]


## Local first, then in add order.
func all() -> Array[PlayerSession]:
	return _seats.duplicate()


func get_seat(id: String) -> PlayerSession:
	for s in _seats:
		if s.id == id:
			return s
	return null


## Null when the id is taken, malformed or the list is full.
func add_seat(id: String, kind: int, display_name: String) -> PlayerSession:
	if _seats.size() >= MAX_SEATS or get_seat(id) != null or not _valid_id(id):
		return null
	var seat := _make(id, kind, display_name)
	_seats.append(seat)
	seat_added.emit(seat)
	return seat


## Not the local seat; clears the ship binding only, the ship itself stays in the world.
func remove_seat(id: String) -> void:
	var seat := get_seat(id)
	if seat == null or seat.is_local():
		return
	seat.ship = null
	seat.connected = false
	_seats.erase(seat)
	_away_ticks.erase(id)
	seat_removed.emit(id)


## The local seat goes through `Main.set_player` (which calls `player_rebound` back); others are bound directly.
func set_ship(seat_id: String, s: Ship) -> void:
	var seat := get_seat(seat_id)
	if seat == null:
		return
	if seat.is_local():
		if s != null:
			main.set_player(s)
		return
	_bind(seat, s)


## Called by `Main.set_player` after `player` is set.
func player_rebound(s: Ship) -> void:
	_bind(local_seat(), s)


## The seat that drives `s`. During a handover the local seat and the pilot both point at main.player: the one that
## flies it (`driving_local`) wins, so the agent hears the hits and remembers who fired.
func seat_of_ship(s: Ship) -> PlayerSession:
	if s == null:
		return null
	var first: PlayerSession = null
	for seat in _seats:
		if seat.ship != s:
			continue
		if seat.driving_local:
			return seat
		if first == null:
			first = seat
	return first


## Writes `docked_at` and emits `docked_changed` on a change only.
func set_docked(seat_id: String, station_id: String) -> void:
	var seat := get_seat(seat_id)
	if seat == null or seat.docked_at == station_id:
		return
	var old := seat.docked_at
	seat.docked_at = station_id
	docked_changed.emit(seat, old, station_id)


## Distinct live ships of all seats.
func seat_ships() -> Array[Ship]:
	var out: Array[Ship] = []
	for seat in _seats:
		var s := seat.ship
		if s != null and is_instance_valid(s) and s.alive and not out.has(s):
			out.append(s)
	return out


## Seat ships an NPC may pick: alive, inside the tree, in the attacker's system, not a shuttle. With only the local
## seat this is exactly [main.player] (or [] while he flies the base shuttle).
func targets_for(attacker: Ship) -> Array[Ship]:
	var out: Array[Ship] = []
	var root := _system_of(attacker)
	for s in seat_ships():
		if not s.is_inside_tree() or not Escape.targetable(s):
			continue
		var r := _system_of(s)
		if root != null and r != null and r != root:
			continue
		out.append(s)
	return out


## Nearest of `targets_for(attacker)` closer than `max_m`, else null.
func nearest_target(attacker: Ship, max_m: float) -> Ship:
	var best: Ship = null
	var best_d := max_m
	for s in targets_for(attacker):
		var d := attacker.global_position.distance_to(s.global_position)
		if d < best_d:
			best = s
			best_d = d
	return best


func _physics_process(_delta: float) -> void:
	var world := main.state != null and main.state.shared.has("v")
	if world:
		process_physics_priority = -10   # before the ships' own tick: a hit is dropped before it is applied
	for seat in _seats:
		if seat.is_local() or seat.ship == null or not is_instance_valid(seat.ship):
			continue
		_dock_step(seat)
		if world and seat.ship != main.player:
			_no_ram(seat)


## The lasting world (docs/plan-server.md): the ships of the other seats deal and take no ram damage. `seat.ship` is
## immune, and the hits others took from it (his ship, a ship it touches or touched last tick) are dropped.
func _no_ram(seat: PlayerSession) -> void:
	var s := seat.ship
	s.ram_immune = true
	var touching: Array = s.get_colliding_bodies() if s.is_inside_tree() else []
	var near: Array = touching + (_touched.get(seat.id, []) as Array) + [main.player]
	_touched[seat.id] = touching
	for b: Variant in near:
		if is_instance_valid(b) and b is Ship:
			var q := (b as Ship)._ram_queue
			for i in range(q.size() - 1, -1, -1):
				var other: Variant = q[i]["other"]
				if is_instance_valid(other) and other == s:
					q.remove_at(i)


## Non-local seats dock through the dock command only; here they lose the dock once clear of the range, and a
## docked, slow ship takes no ram damage from the dock hull (as `Main._update_docking` does for the player).
func _dock_step(seat: PlayerSession) -> void:
	var s := seat.ship
	if seat.docked_at == "":
		return
	var body: VoxelBody = _dock_body(seat.docked_at)
	var in_range := body != null and s.is_inside_tree() and _is_docked(body, s)
	s.ram_immune = in_range and s.linear_velocity.length() < Main.RAM_IMMUNE_SPEED
	if in_range:
		_away_ticks[seat.id] = 0
		return
	var n := (_away_ticks.get(seat.id, 0) as int) + 1
	_away_ticks[seat.id] = n
	if n >= UNDOCK_TICKS:
		_away_ticks.erase(seat.id)
		set_docked(seat.id, "")


func _dock_body(station_id: String) -> VoxelBody:
	var body := main.dock_body(station_id)
	return body if body != null and is_instance_valid(body) and body.is_inside_tree() else null


static func _is_docked(body: VoxelBody, s: Ship) -> bool:
	var home := body as Station
	if home != null:
		return home.is_docked(s)
	var npc := body as NpcStation
	return npc != null and npc.is_docked(s)


func _make(id: String, kind: int, display_name: String) -> PlayerSession:
	var seat := PlayerSession.new()
	seat.id = id
	seat.kind = kind
	seat.display_name = display_name
	seat.record = record
	seat.net_id_of = _net_id_of
	return seat


func _net_id_of(b: Node) -> int:
	var ids := main.mp_node("NetIds")
	return (ids.call("id_of", b) as int) if ids != null else 0


func _bind(seat: PlayerSession, s: Ship) -> void:
	var last: Variant = seat.ship
	var old := last as Ship if is_instance_valid(last) else null   # a ship that is gone already is nobody's old ship
	if old == s and last == s:
		return
	seat.ship = s
	seat_ship_changed.emit(seat, old, s)


static func _valid_id(id: String) -> bool:
	if id.length() < 1 or id.length() > 40:
		return false
	for i in id.length():
		var c := id.unicode_at(i)
		if not ((c >= 97 and c <= 122) or (c >= 48 and c <= 57) or c == 58 or c == 95 or c == 45):
			return false
	return true


## The SystemSpace a node lives under, null outside any (holder tests, a ship in transit).
static func _system_of(n: Node) -> SystemSpace:
	var p: Node = n
	while p != null:
		var sp := p as SystemSpace
		if sp != null:
			return sp
		p = p.get_parent()
	return null
