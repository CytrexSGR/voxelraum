class_name PlayerSession
extends RefCounted
## One seat of the game: the local human, or an agent or bot that acts for him (docs/plan-mp-stage1.md, 3.2).
## Plain data; `Seats` owns the list. `intent` is written by Autopilots, `rules` by 1.6, `parked` by 1.13,
## `role` and `connected` by the seat port (1.8), `driving_local` by 1.9.

enum Kind { HUMAN, AGENT, BOT }

## "local" | "agent:<name>" | "bot:<name>"; unique, [a-z0-9:_-]{1,40}.
var id := ""
var kind: int = Kind.HUMAN
## Shown in HUD and inspector; untrusted text for other seats.
var display_name := ""
## "local" for every stage-1 seat.
var owner_id := "local"
## The ship this seat acts with; null = no ship (yet).
var ship: Ship
## Stage 1: every seat shares the local record (credits go to the owner).
var record: PlayerRecord
## "" | "home" | npc station id; the local seat mirrors Main.docked_at.
var docked_at := ""
## Current intent as Intent.to_dict(); {} = none.
var intent: Dictionary = {}
## Reflex rules.
var rules: Array[Dictionary] = []
## "" = active, else the reason ("stuck", "budget", "owner").
var parked := ""
## True while this agent seat drives the local player's ship (1.9).
var driving_local := false
## "" (local) | "pilot" | "wingman"; set by SeatPort from the token file.
var role := ""
## True while a seat-port connection (or an in-process test client) holds the seat.
var connected := false
## Set by Seats: NetId of a body (NetIds.id_of, 1.3a), 0 while that node does not exist.
var net_id_of := Callable()


func is_local() -> bool:
	return id == "local"


func to_dict() -> Dictionary:
	var ship_id := 0
	if ship != null and is_instance_valid(ship) and net_id_of.is_valid():
		ship_id = net_id_of.call(ship) as int
	return {"id": id, "kind": (Kind.keys()[kind] as String).to_lower(), "name": display_name, "owner": owner_id,
		"role": role, "ship": ship_id, "docked_at": docked_at, "parked": parked, "driving_local": driving_local}
