class_name EconLive
extends RefCounted
## Which systems are "live" for the economy (docs/plan-economy.md, Decision 6): the systems with at least one seat that has
## a living ship in the world. Only there do shipments become freighters; every other system stays numbers.
## Stage 1: the one loaded system is `state.current_system`; when stage 5 loads several systems only this body changes.


## System id -> PackedStringArray of the seat ids in it (seats whose ship is alive and inside the tree), local seat first.
static func occupied(main: Main) -> Dictionary:
	var out := {}
	if main == null or not is_instance_valid(main) or main.state == null:
		return out
	var seats := Seats.of(main)
	if seats == null:
		return out
	var ids := PackedStringArray()
	for seat in seats.all():
		var s := seat.ship
		if s != null and is_instance_valid(s) and s.alive and s.is_inside_tree():
			ids.append(seat.id)
	if not ids.is_empty():
		out[main.state.current_system] = ids
	return out
