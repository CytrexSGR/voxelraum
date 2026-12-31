class_name FirstGrace
## A new campaign leaves him alone until his first sale or first shipyard upgrade, 15 minutes into the game at the
## latest: no raid countdown and no site fight (docs/plan-first-quarter.md, 13). The mark is set where a new game is
## started, not by `GameState.new_game`, and it is saved with the game's counters. Creative games, the lasting world
## and games from before have none.

const KEY := "first_grace"
const SECONDS := 900.0


## The state of a game that starts now.
static func new_game(seed_value: int, creative := false) -> GameState:
	if creative:
		return GameState.new_creative(seed_value)
	return begin(GameState.new_game(seed_value))


static func begin(state: GameState) -> GameState:
	state.counters[KEY] = 1
	return state


## True while the quiet time runs. Ending it is final.
static func holds(m: Main) -> bool:
	var s := m.state
	if s == null or not s.counters.has(KEY) or not s.shared.is_empty():
		return false
	var upgraded := m.station != null and m.station.shipyard_level > 1
	if s.play_time >= SECONDS or upgraded or _sold(s):
		s.counters.erase(KEY)
		return false
	return true


static func _sold(state: GameState) -> bool:
	for e: Dictionary in state.trade_log:
		if (e["units"] as float) > 0.0:
			return true
	return false
