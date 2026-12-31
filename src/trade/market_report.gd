class_name MarketReport
extends RefCounted
## The market report (docs/plan-sandbox-2.md, step 1): every `Tuning.market_report_s` seconds of world time the prices of
## all trading stations within `Tuning.market_report_gates` gates of the player's system and of his home come in and are
## stored in `GameState.price_seen`, with the time they were true. So he can compare places he has never been to; what he
## sees when he is there himself stays the newer record. It reaches through closed lanes: news needs no gate. With a deep
## array (`DeepArray`) the stations in its reach are kept younger than two minutes on top of that.
## One call of `tick` looks at one system, picks a station, prices a few of its goods or stores it, so a report never
## costs a frame and never more than one station is written. Economy off: nothing happens.

## The array's stations are asked again at this age: well inside the two minutes it promises.
const DUE_S := 90.0
## Goods priced in one call, about 0.2 ms.
const ROWS_A_CALL := 4

var state: GameState
var view: EconView
var owner_id := ""
## Systems of the running report that are still to be looked at, and the station ids still to be written.
var _scan: Array[int] = []
var _todo: Array[String] = []
var _next_at := -1.0
var _from := -1
## Stations written by the last finished report, and how many reports have come in.
var last_count := 0
var reports := 0
var _count := 0
## The station in the works: its rows are priced a few a call, then one call stores it.
var _sid := ""
var _priced: Array[Dictionary] = []
var _all_priced := false
var _for_array := false
## The array: its system, the trading stations in its reach, and the next list of them while it is being read.
var _array := -1
var _reach: Array[String] = []
var _reach_scan: Array[int] = []
var _reach_next: Array[String] = []
var _reach_at := 0.0


func _init(gs: GameState, v: EconView, owner := "local") -> void:
	state = gs
	view = v
	owner_id = owner


## Call once per physics frame. True when a report has just been completed.
func tick() -> bool:
	if state == null or view == null or not view.enabled():
		return false
	if _sid != "":
		if _all_priced:
			return _store()
		_all_priced = view.price_rows(_sid, _priced, ROWS_A_CALL)
		return false
	if _tick_array():
		return false
	if not _scan.is_empty():
		for sid in _traders(_scan.pop_back() as int):
			var age := view.age_of(owner_id, sid)
			if not view.is_here(owner_id, sid) and (age < 0.0 or age >= Tuning.g().market_report_s * 0.5):
				_todo.append(sid)
	elif not _todo.is_empty():
		_pick(_todo.pop_back() as String, false)
	elif _next_at < 0.0 or state.world_time >= _next_at or _from != state.current_system:
		_start()
	return false


## The array's share of a call: reads one system of its reach, or picks the stalest station due. False when it needs none.
func _tick_array() -> bool:
	var at := DeepArray.system_of(state)
	if at != _array or (at >= 0 and state.world_time - _reach_at >= Tuning.g().market_report_s):
		if at != _array:
			_reach.clear()
		_array = at
		_reach_at = state.world_time
		_reach_next.clear()
		_reach_scan.assign(DeepArray.reach(state).keys())
	if not _reach_scan.is_empty():
		_reach_next.append_array(_traders(_reach_scan.pop_back() as int))
		if _reach_scan.is_empty():
			_reach.assign(_reach_next)
		return true
	var due := ""
	var oldest := DUE_S
	for sid in _reach:
		var age := view.age_of(owner_id, sid)
		if age < 0.0:
			age = INF
		if age >= oldest and not view.is_here(owner_id, sid):
			oldest = age
			due = sid
	if due == "":
		return false
	_pick(due, true)
	return true


## The stations of system `sys` that trade.
func _traders(sys: int) -> Array[String]:
	var out: Array[String] = []
	for e in DeepArray.stations(state, sys):
		if Market.site_of(state, e) != null:
			out.append(e["id"] as String)
	return out


func _pick(sid: String, for_array: bool) -> void:
	_sid = sid
	_for_array = for_array
	_priced.clear()
	_all_priced = false


func _store() -> bool:
	view.report(owner_id, _sid, _priced)
	_sid = ""
	if _for_array:
		return false
	_count += 1
	if not _todo.is_empty() or not _scan.is_empty():
		return false
	last_count = _count
	reports += 1
	return true


func _start() -> void:
	var t := Tuning.g()
	_count = 0
	# A new system widens the report at once (only its new surroundings are written), the clock starts again with it.
	_from = state.current_system
	_next_at = state.world_time + t.market_report_s
	_scan.assign(covered(state, t.market_report_gates))
	_scan.reverse()


## Systems the report covers, ascending: `gates` lanes around the current system and around home, open or not.
static func covered(gs: GameState, gates: int) -> PackedInt32Array:
	var seen := {}
	for start: int in [gs.current_system, gs.galaxy.home_id]:
		var ring: Array[int] = [start]
		var local := {start: true}
		for _k in gates:
			var next: Array[int] = []
			for u in ring:
				for l in gs.galaxy.lanes_for(u, gs):
					var v := gs.galaxy.other_end(l, u)
					if not local.has(v):
						local[v] = true
						next.append(v)
			ring = next
		seen.merge(local)
	var ids: Array = seen.keys()
	ids.sort()
	return PackedInt32Array(ids)
