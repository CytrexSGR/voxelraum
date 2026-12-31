class_name PlayerRecord
extends RefCounted
## Stage 1: a view onto the per-player fields of GameState (credits, reputation, missions, owned_blueprints, escape).
## Stage 3 (docs/plan-mp-stage1.md, 3.1) moves the storage into PlayerProfile; callers keep this API. No state of its
## own, so nothing here is saved (MP11).

## "local" in stage 1: agents act for their owner, every seat shares this record.
var key := "local"
var state: GameState


func _init(s: GameState = null) -> void:
	state = s


func credits() -> int:
	return state.credits if state != null else 0


## Clamps at 0, returns the new balance.
func add_credits(delta: int) -> int:
	if state == null:
		return 0
	state.credits = maxi(0, state.credits + delta)
	return state.credits


func rep(faction_id: String) -> int:
	return state.rep(faction_id) if state != null else 0


func add_rep(faction_id: String, delta: int) -> int:
	return state.add_rep(faction_id, delta) if state != null else 0
