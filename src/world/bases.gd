class_name Bases
extends RefCounted
## Who may change which base (docs/plan-economy.md, Decision 11). Plain strings, the same values as the seat model
## (1.2: `PlayerSession.owner_id` is "local" for every stage-1 seat); nobody edits this when 1.2 lands. Stage 3.8
## replaces the body of `may_edit` with the base record's members.

## The player's home station.
const HOME := "home"
## The owner id of every stage-1 seat.
const LOCAL_OWNER := "local"


## Stage 1: only the local owner edits the home base.
static func may_edit(owner_id: String, base_id: String) -> bool:
	return base_id == HOME and owner_id == LOCAL_OWNER
