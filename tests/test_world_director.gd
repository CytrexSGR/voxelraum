extends SceneTree
const TimingCalib := preload("res://tests/timing_calib.gd")
## F4 world director: notifications, home raid recording, siege hand-over, live hand-over, save round trip, market
## factors and cost (docs/plan-faction-sim.md, WorldDirector). The simulation, RaidDirector and LiveBattle are doubles
## here, so the test checks the director's wiring and not F1/F2/F3.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --path . --script tests/test_world_director.gd

## A simulation that returns what the test queued and records every call the director makes.
class StubSim extends FactionSim:
	var queued: Array[Dictionary] = []
	var calls: Array[String] = []
	var home_calls: Array[Array] = []
	var finished: Array[int] = []
	var results: Array[int] = []
	var back: Array[Dictionary] = []
	var next_id := 1

	func plan(kind: int, target: int, attacker: String, defender: String, t_start: float, phase: int) -> SimEvent:
		var ev := SimEvent.new()
		ev.id = next_id
		next_id += 1
		ev.kind = kind
		ev.target = target
		ev.attacker = attacker
		ev.defender = defender
		ev.from_system = target
		ev.t_start = t_start
		ev.phase = phase
		events.append(ev)
		return ev

	func advance(_now: float, _ctx: Dictionary) -> Array[Dictionary]:
		calls.append("advance")
		var out := queued.duplicate()
		queued.clear()
		return out as Array[Dictionary]

	func tick(_ctx: Dictionary) -> Array[Dictionary]:
		calls.append("tick")
		var out := queued.duplicate()
		queued.clear()
		return out as Array[Dictionary]

	func go_live(event_id: int, _now: float) -> Dictionary:
		calls.append("go_live")
		var ev := event(event_id)
		if ev != null:
			ev.phase = SimEvent.Phase.LIVE
		return {"alpha": 3}

	func back_offscreen(event_id: int, _now: float, survivors: Dictionary) -> void:
		calls.append("back_offscreen")
		back.append({"event": event_id, "survivors": survivors})
		var ev := event(event_id)
		if ev != null:
			ev.phase = SimEvent.Phase.ACTIVE

	func finish(event_id: int, _now: float, _result: Dictionary) -> Array[Dictionary]:
		calls.append("finish")
		finished.append(event_id)
		return [{"type": "end", "event": event_id, "system": 0, "result": {"win": true}}] as Array[Dictionary]

	func home_result(event_id: int, _result: Dictionary) -> Array[Dictionary]:
		calls.append("home_result")
		results.append(event_id)
		return [] as Array[Dictionary]

	func note_home_raid(raid_index: int, size: int, phase: String, _result: Dictionary) -> Array[Dictionary]:
		home_calls.append([raid_index, size, phase])
		return [] as Array[Dictionary]

	func home_attack(event_id: int) -> Dictionary:
		return {"event": event_id, "attacker": "cranefolk", "force": {"scout": 2}}


class FakeRaid extends RaidDirector:
	var queued_attacks_got: Array[Dictionary] = []
	var running: Dictionary = {}

	func queue_attack(attack: Dictionary) -> bool:
		queued_attacks_got.append(attack)
		return true

	func current_attack() -> Dictionary:
		return running


class FakeLive extends LiveBattle:
	var active := false
	var current := -1
	var begun: Array[Dictionary] = []

	func begin(ev: SimEvent, survivors: Dictionary, arriving: bool) -> void:
		active = true
		current = ev.id
		begun.append({"event": ev.id, "survivors": survivors, "arriving": arriving})

	func hand_back() -> Dictionary:
		if not active:
			return {}
		active = false
		return {"event": current, "survivors": {"alpha": 2}}

	func is_active() -> bool:
		return active


var _failed := 0
var _real_econ: EconSim
var _main: Main
var _dir: WorldDirector
var _sim: StubSim
var _raid: FakeRaid
var _live: FakeLive
var _notes: Array[String] = []
var _folded: Array = []  ## [old_action, new_action, text] of notify_folded
var _levels: Array[int] = []
var _flips: Array[Array] = []
var _rels: Array[Array] = []
var _started: Array[Array] = []
var _ended: Array[Array] = []


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	StartScreen.shown = true
	_run.call_deferred()


func _run() -> void:
	await process_frame
	await _boot()
	_test_warn_and_flip()
	_test_debug_advance_warns()
	_test_shortage_notices()
	_test_war_map_action()
	_test_home_raids_recorded()
	_test_siege_handover()
	_test_live_handover()
	_test_stale_live_and_context()
	_test_context_while_jumping()
	_test_save_roundtrip()
	_test_market_factors()
	_test_jump_ticks_econ()
	_test_jump_equals_single_advance()
	await _test_cost()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _boot() -> void:
	Tuning.g().sim_enabled = true
	_main = (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(_main)
	await physics_frame
	await physics_frame
	_dir = _main.director
	var real := _main.state.sim
	_real_econ = real.econ
	_sim = StubSim.new()
	_sim.galaxy = real.galaxy
	_sim.seed = real.seed
	_sim.factions = real.factions
	_sim.records = real.records
	_sim.relations = real.relations
	_main.state.sim = _sim
	_dir.sim = _sim
	_dir.enabled = true
	_raid = FakeRaid.new()
	_dir.bind_raid(_raid)
	_live = FakeLive.new()
	_main.live = _live
	_live.finished.connect(_dir._on_live_finished)
	_main.events.notify.connect(func(t: String, l: int, _a: String) -> void:
		_notes.append(t)
		_levels.append(l))
	_main.events.notify_folded.connect(func(o: String, a: String, n: String) -> void: _folded.append([o, n, a]))
	_main.events.ownership_changed.connect(func(s: int, o: String, n: String) -> void: _flips.append([s, o, n]))
	_main.events.relation_changed.connect(func(a: String, b: String, st: int) -> void: _rels.append([a, b, st]))
	_main.events.battle_started.connect(func(e: int, s: int, lv: bool) -> void: _started.append([e, s, lv]))
	_main.events.battle_ended.connect(func(e: int, s: int, r: Dictionary) -> void: _ended.append([e, s, r]))


func _neighbour(of: int) -> int:
	var g := _main.state.galaxy
	var l := g.links_of(of)[0]
	return g.other_end(l, of)


func _other_faction(not_id: String) -> String:
	for f in Factions.builders():
		if f.sim_role == "territorial" and f.id != not_id:
			return f.id
	return ""


# --- shortages and war news ------------------------------------------------------------------------------

## The first item a station of system `sys` trades and would pay for: {"item", "price", "title"}.
func _offer(sys: int) -> Dictionary:
	var st := _main.state
	var info := st.galaxy.get_system(sys)
	for e in SystemContent.describe(info, st.galaxy).stations:
		if Market.site_of(st, e) == null or Trade.refusal(st, e) != "":
			continue
		for item in Market.trades(e, st):
			if Market.sell_price(st, e, info, item) > 0:
				return {"item": item, "price": Market.sell_price(st, e, info, item), "title": Trade.station_title(st, e)}
	return {}


func _best_price(sys: int, item: String) -> Dictionary:
	var st := _main.state
	var info := st.galaxy.get_system(sys)
	var out := {"price": 0, "title": ""}
	for e in SystemContent.describe(info, st.galaxy).stations:
		if Market.site_of(st, e) != null and Trade.refusal(st, e) == "" and Market.trades(e, st).has(item) \
				and Market.sell_price(st, e, info, item) > (out["price"] as int):
			out = {"price": Market.sell_price(st, e, info, item), "title": Trade.station_title(st, e)}
	return out


func _test_shortage_notices() -> void:
	var st := _main.state
	_sim.econ = _real_econ
	var near: Array[Dictionary] = []   # {"sid", "item", "price", "title"}
	var far := -1
	var covered := MarketReport.covered(st, 2)
	for s in st.galaxy.systems:
		var o := _offer(s.id)
		if o.is_empty():
			continue
		if not covered.has(s.id):
			far = s.id if far < 0 else far
		elif near.size() < 2 and (near.is_empty() or near[0]["item"] != o["item"]):
			var best := _best_price(s.id, o["item"] as String)
			near.append({"sid": s.id, "item": o["item"], "price": best["price"], "title": best["title"]})
	_check("shortage test: two stations near and one far", near.size() == 2 and far >= 0, "%s %d" % [near, far])
	if near.size() < 2 or far < 0:
		return
	var actions: Array[String] = []
	var catch := func(_t: String, _l: int, a: String) -> void: actions.append(a)
	_main.events.notify.connect(catch)
	_notes.clear()
	_dir.note_shortage({"sid": far, "item": _offer(far)["item"], "short": true})
	_dir.send_shortage()
	_check("a shortage far from the player and home is not announced", _notes.is_empty(), str(_notes))
	var cheap := near[0] if (near[0]["price"] as int) <= (near[1]["price"] as int) else near[1]
	var dear := near[1] if cheap == near[0] else near[0]
	_dir.note_shortage({"sid": cheap["sid"], "item": cheap["item"], "short": true})
	_dir.note_shortage({"sid": dear["sid"], "item": dear["item"], "short": true})
	_dir.send_shortage()
	_check("the dearest shortage comes first, with station and price", _notes.size() == 1
			and _notes[0].contains(dear["title"] as String) and _notes[0].contains("%d Cr" % (dear["price"] as int))
			and _notes[0].contains(Economy.item_name(dear["item"] as String)), "%s %s" % [_notes, near])
	_check("the shortage opens the map on its system", actions == ["map:%d" % (dear["sid"] as int)], str(actions))
	st.world_time += 200.0
	_dir.send_shortage()
	_check("at most one shortage in five minutes", _notes.size() == 1, str(_notes))
	st.world_time += 101.0
	_dir.send_shortage()
	_check("the next one follows after five minutes", _notes.size() == 2 and _notes[1].contains(cheap["title"] as String), str(_notes))
	_dir.note_shortage({"sid": cheap["sid"], "item": cheap["item"], "short": true})
	_dir.note_shortage({"sid": cheap["sid"], "item": cheap["item"], "short": false})
	st.world_time += 400.0
	_dir.send_shortage()
	_check("a shortage that has ended is not announced", _notes.size() == 2, str(_notes))
	_main.events.notify.disconnect(catch)
	_sim.econ = null


func _test_war_map_action() -> void:
	var here := _main.state.current_system
	var faction := ""
	for sys in MarketReport.covered(_main.state, 2):
		var f := _main.state.galaxy.get_system(sys).faction
		if f != "" and f != "pirates":
			faction = f
			break
	var actions: Array[String] = []
	var catch := func(_t: String, _l: int, a: String) -> void: actions.append(a)
	_main.events.notify.connect(catch)
	_sim.queued.append({"type": "war", "event": -1, "attacker": faction, "defender": _other_faction(faction)})
	_dir.tick_now()
	var sys := int(actions[0].trim_prefix("map:")) if not actions.is_empty() and actions[0].begins_with("map:") else -1
	_check("war news near the player opens the map on their territory", sys >= 0 and MarketReport.covered(_main.state, 2).has(sys),
			"%s here %d" % [actions, here])
	actions.clear()
	_sim.queued.append({"type": "truce", "event": -1, "attacker": "a", "defender": "b"})
	_dir.tick_now()
	_check("news of factions with no territory near has no action", actions == [""], str(actions))
	_main.events.notify.disconnect(catch)
	_rels.clear()   # the war checks further down count from here


# --- warn, flip, war --------------------------------------------------------------------------------------

## N5: `debug_advance` keeps the skipped time quiet but a warning of an event still coming is shown.
func _test_debug_advance_warns() -> void:
	var here := _main.state.current_system
	var target := _neighbour(here)
	var defender := _main.state.galaxy.get_system(target).faction
	var attacker := _other_faction(defender)
	var past := _sim.plan(SimEvent.Kind.BORDER_ATTACK, target, attacker, defender, _main.state.world_time + 5.0, SimEvent.Phase.DONE)
	var siege := _sim.plan(SimEvent.Kind.HOME_SIEGE, _main.state.galaxy.home_id, attacker, "player", _main.state.world_time + 4000.0, SimEvent.Phase.WARNED)
	_sim.queued.append({"type": "warn", "event": past.id, "system": target, "attacker": attacker, "defender": defender})
	_sim.queued.append({"type": "end", "event": past.id, "system": target, "attacker": attacker, "defender": defender, "result": {"win": true}})
	_notes.clear()
	_dir.debug_advance(60.0)
	_check("debug_advance shows the warning of an event still coming and nothing of the skipped time",
			_notes.size() == 1 and _notes[0].contains("heading for your station"), str(_notes))
	_sim.events.erase(siege)
	_sim.events.erase(past)


func _test_warn_and_flip() -> void:
	var here := _main.state.current_system
	var target := _neighbour(here)
	var defender := _main.state.galaxy.get_system(target).faction
	var attacker := _other_faction(defender)
	var ev := _sim.plan(SimEvent.Kind.BORDER_ATTACK, target, attacker, defender, _main.state.world_time + 60.0, SimEvent.Phase.WARNED)
	_notes.clear()
	_sim.queued.append({"type": "warn", "event": ev.id, "system": target, "attacker": attacker, "defender": defender})
	_dir.tick_now()
	_check("a warned attack near the player shows one notification with the countdown",
			_notes.size() == 1 and _notes[0].contains(" in "), str(_notes))
	_check("the warning is at least WARN level", _levels.size() == 1 and _levels[0] >= WorldEvents.Level.WARN, str(_levels))
	# The same kind again inside notify_gap_s is merged away.
	_sim.queued.append({"type": "warn", "event": ev.id, "system": target, "attacker": attacker, "defender": defender})
	_dir.tick_now()
	_check("a second warning of the same kind inside the gap is merged", _notes.size() == 1, str(_notes))
	_sim.queued.append({"type": "flip", "event": ev.id, "system": target, "attacker": attacker, "defender": defender})
	_dir.tick_now()
	_check("a flip emits ownership_changed once", _flips.size() == 1 and _flips[0] == [target, defender, attacker], str(_flips))
	_sim.queued.append({"type": "war", "event": -1, "attacker": "a", "defender": "b"})
	_dir.tick_now()
	_check("a war happening emits relation_changed", _rels.size() == 1 and _rels[0][0] == "a", str(_rels))
	# Two help requests of different kinds (or defenders) inside the gap are both announced.
	_notes.clear()
	_main.state.world_time += Tuning.g().notify_gap_s + 5.0
	var friendly := ""
	for f in Factions.builders():
		if f.sim_role == "territorial" and f.id != attacker:
			friendly = f.id
			break
	if friendly != "":
		_main.state.reputation[friendly] = 100
		var e1 := _sim.plan(SimEvent.Kind.BORDER_ATTACK, target, attacker, friendly, _main.state.world_time + 60.0, SimEvent.Phase.WARNED)
		var e2 := _sim.plan(SimEvent.Kind.PIRATE_RAID, target, "pirates", friendly, _main.state.world_time + 60.0, SimEvent.Phase.WARNED)
		_sim.queued.append({"type": "warn", "event": e1.id, "system": target, "attacker": attacker, "defender": friendly})
		_sim.queued.append({"type": "warn", "event": e2.id, "system": target, "attacker": "pirates", "defender": friendly})
		_dir.tick_now()
		_check("two help requests of different kinds are not merged", _notes.size() == 2, str(_notes))
		_sim.queued.append({"type": "warn", "event": e1.id, "system": target, "attacker": attacker, "defender": friendly})
		_dir.tick_now()
		_check("a repeated help request of one kind inside the gap is merged", _notes.size() == 2, str(_notes))
		# A call for help for another system inside the gap is not lost: the live toast is told the newest target.
		var other_target := target
		for l in _main.state.galaxy.links_of(target):
			var o := _main.state.galaxy.other_end(l, target)
			if o != target:
				other_target = o
				break
		var e3 := _sim.plan(SimEvent.Kind.BORDER_ATTACK, other_target, attacker, friendly, _main.state.world_time + 60.0, SimEvent.Phase.WARNED)
		_sim.queued.append({"type": "warn", "event": e3.id, "system": other_target, "attacker": attacker, "defender": friendly})
		_dir.tick_now()
		_check("a folded call for help names the old and the newest target, no second toast", _notes.size() == 2 and _folded.size() >= 1
			and _folded[_folded.size() - 1][1] == "map:%d" % other_target and (_folded[_folded.size() - 1][0] as String).begins_with("map:"), str(_folded))
	# A flip resets the flipped system's stations' stock records; other markets stay.
	var flip_sys := here
	var here_ids: Array[String] = []
	for si in _main.state.galaxy.systems:
		var sts := SystemContent.describe(si, _main.state.galaxy).stations
		if not sts.is_empty():
			flip_sys = si.id
			for en in sts:
				here_ids.append(en["id"] as String)
				_main.state.market[en["id"] as String] = {"stock": {"steel": 1.0}}
			break
	_main.state.market["keep:other"] = {"stock": {"steel": 2.0}}
	_sim.queued.append({"type": "flip", "event": -1, "system": flip_sys, "attacker": attacker, "defender": defender})
	_dir.tick_now()
	var kept := true
	for id in here_ids:
		if _main.state.market.has(id):
			kept = false
	_check("a flip restarts its stations' stock records", not here_ids.is_empty() and kept, str(here_ids))
	_check("other markets are untouched by the flip", _main.state.market.has("keep:other"))
	_main.state.market.erase("keep:other")
	# A system far from the player stays quiet.
	var far := -1
	for s in _main.state.galaxy.systems:
		if WorldDirector.lane_hops(_main.state.galaxy, here, s.id, 6) > 5:
			far = s.id
			break
	if far >= 0:
		_notes.clear()
		_main.state.world_time += Tuning.g().notify_gap_s + 5.0
		var fe := _sim.plan(SimEvent.Kind.BORDER_ATTACK, far, attacker, "", _main.state.world_time + 60.0, SimEvent.Phase.WARNED)
		_sim.queued.append({"type": "warn", "event": fe.id, "system": far, "attacker": attacker, "defender": ""})
		_dir.tick_now()
		_check("a distant attack on an independent system is not announced", _notes.is_empty(), str(_notes))
	_sim.events.clear()


# --- pirate raids at home are recorded once ----------------------------------------------------------------

func _test_home_raids_recorded() -> void:
	_sim.home_calls.clear()
	_raid.running = {}
	_raid.warning_started.emit(4, 6, 30.0)
	_raid.wave_began.emit(4, 6)
	_raid.wave_cleared.emit(4)
	_main.events.home_raid_resolved.emit({"raid_index": 4, "size": 6})
	var phases: Array[String] = []
	for c in _sim.home_calls:
		phases.append(c[2] as String)
	_check("each pirate raid phase is recorded once, in order", phases == ["warn", "live", "cleared", "away"], str(phases))
	_check("recorded raid keeps its index and size", _sim.home_calls[0][0] == 4 and _sim.home_calls[0][1] == 6, str(_sim.home_calls))
	_sim.home_calls.clear()
	_raid.running = {"event": 99}
	_raid.warning_started.emit(5, 3, 30.0)
	_raid.wave_cleared.emit(5)
	_check("raid signals while a siege runs are not recorded as pirate raids", _sim.home_calls.is_empty(), str(_sim.home_calls))
	_raid.station_lost.emit()
	_check("a lost station is recorded", _sim.home_calls.size() == 1 and _sim.home_calls[0][2] == "lost", str(_sim.home_calls))
	_raid.running = {}


# --- sieges --------------------------------------------------------------------------------------------------

func _test_siege_handover() -> void:
	var here := _main.state.galaxy.home_id
	var from := _neighbour(here)
	var ev := _sim.plan(SimEvent.Kind.HOME_SIEGE, here, "cranefolk", "player", _main.state.world_time, SimEvent.Phase.ACTIVE)
	ev.from_system = from
	_raid.queued_attacks_got.clear()
	_ended.clear()
	_sim.queued.append({"type": "home_attack", "event": ev.id, "system": here, "attacker": "cranefolk", "defender": "player"})
	_dir.tick_now()
	_check("a siege reaches RaidDirector.queue_attack once", _raid.queued_attacks_got.size() == 1, str(_raid.queued_attacks_got.size()))
	var atk: Dictionary = _raid.queued_attacks_got[0] if not _raid.queued_attacks_got.is_empty() else {}
	var sf: Variant = atk.get("spawn_from")
	_check("the queued attack carries a non-zero spawn_from (the home gate towards the staging system)",
			sf is Vector3 and (sf as Vector3).length() > 1.0, str(sf))
	_check("spawn_from is the director's gate position for that staging system",
			sf is Vector3 and (sf as Vector3).is_equal_approx(_dir._spawn_from(from)), str(sf))
	_raid.attack_resolved.emit(ev.id, {"win": true})
	_raid.attack_resolved.emit(ev.id, {"win": true})
	_check("the siege result goes to the simulation exactly once", _sim.results == [ev.id], str(_sim.results))
	var n := 0
	for e in _ended:
		if e[0] == ev.id:
			n += 1
	_check("battle_ended is emitted once for the siege", n == 1, str(n))
	_sim.events.clear()
	# A siege fought live gets a result toast (the away path has its own in HomeKeeper): winner, turrets, loot.
	_notes.clear()
	var ev2 := _sim.plan(SimEvent.Kind.HOME_SIEGE, here, "cranefolk", "player", _main.state.world_time, SimEvent.Phase.ACTIVE)
	ev2.from_system = from
	_sim.queued.append({"type": "home_attack", "event": ev2.id, "system": here, "attacker": "cranefolk", "defender": "player"})
	_dir.tick_now()
	_notes.clear()
	_raid.attack_resolved.emit(ev2.id, {"win": true, "live": true, "turrets_lost": 2, "blocks_stolen": 0, "loot_frac": 0.0, "faction": "cranefolk"})
	_check("a live siege result toasts who won, turrets lost and loot", _notes.size() == 1 and _notes[0] == "Cranefolk siege repelled: 2 turrets lost, nothing taken", str(_notes))
	var lost_txt := WorldDirector.live_siege_text({"win": false, "turrets_lost": 1, "blocks_stolen": 3, "loot_frac": 0.2, "faction": "cranefolk"})
	_check("a lost live siege names blocks and storage taken", lost_txt == "Cranefolk sieged your station: 1 turret lost, 3 blocks and 20 % of the storage taken", lost_txt)


# --- live battles ---------------------------------------------------------------------------------------------

func _test_live_handover() -> void:
	var here := _main.state.current_system
	_started.clear()
	_live.begun.clear()
	_sim.calls.clear()
	# 1) a warned event whose time comes while the player is there: the happening "live" starts it as arriving.
	var ev := _sim.plan(SimEvent.Kind.PIRATE_RAID, here, "pirates", _main.state.galaxy.get_system(here).faction,
			_main.state.world_time, SimEvent.Phase.ACTIVE)
	_sim.queued.append({"type": "live", "event": ev.id, "system": here, "attacker": "pirates", "defender": ev.defender})
	_dir.tick_now()
	_check("a live happening begins the battle as arriving",
			_live.begun.size() == 1 and _live.begun[0]["arriving"] == true, str(_live.begun))
	_check("the player counts as present", ev.player_present)
	_check("battle_started is emitted with live=true", _started.size() == 1 and _started[0][2] == true, str(_started))
	_check("arriving does not ask the sim to go live", not _sim.calls.has("go_live"), str(_sim.calls))
	# 1b) arriving while the event is only WARNED does not start it; the later "live" happening does.
	var wev := _sim.plan(SimEvent.Kind.BORDER_ATTACK, here, "pirates", "", _main.state.world_time + 30.0, SimEvent.Phase.WARNED)
	ev.phase = SimEvent.Phase.LIVE
	_live.active = false
	_live.begun.clear()
	_dir._on_system_entered(here)
	_check("arrival during a WARNED event does not start the fight yet", _live.begun.is_empty(), str(_live.begun))
	wev.phase = SimEvent.Phase.ACTIVE
	_sim.queued.append({"type": "live", "event": wev.id, "system": here, "attacker": "pirates", "defender": ""})
	_dir.tick_now()
	_check("it starts arriving at t_start", _live.begun.size() == 1 and _live.begun[0]["arriving"] == true, str(_live.begun))
	_live.active = true
	_live.current = ev.id
	_sim.events.erase(wev)
	_ended.clear()
	# 2) leaving hands it back with the survivors.
	_main.jump.travel_started.emit(_neighbour(here))
	_check("leaving mid-battle hands the survivors back off-screen",
			_sim.back.size() == 1 and _sim.back[0]["event"] == ev.id and _sim.back[0]["survivors"] == {"alpha": 2}, str(_sim.back))
	# 2b) cancelling the travel (jump spool, gate charge) re-engages the fight: the player is still here.
	_live.begun.clear()
	_main.jump.travel_cancelled.emit("Cancelled")
	_check("a cancelled travel puts the fight back live from the stored state",
			_live.begun.size() == 1 and _live.begun[0]["arriving"] == false and _live.begun[0]["survivors"] == {"alpha": 3},
			str(_live.begun))
	_check("the re-engaged event is live again for the sim", ev.phase == SimEvent.Phase.LIVE, str(ev.phase))
	_live.begun.clear()
	_main.jump.travel_cancelled.emit("Cancelled")
	_check("a cancel with the fight already live does not begin it twice", _live.begun.is_empty(), str(_live.begun))
	_main.jump.travel_started.emit(_neighbour(here))
	var was_alive := _main.player.alive
	_main.player.alive = false
	_main.jump.travel_cancelled.emit("Ship destroyed")
	_main.player.alive = was_alive
	_check("a cancel after the ship died does not re-engage", _live.begun.is_empty(), str(_live.begun))
	# 3) entering a system with a running off-screen battle goes live from its state.
	_live.begun.clear()
	_dir._on_system_entered(here)
	_check("entering a system with an active battle goes live from the stored state",
			_live.begun.size() == 1 and _live.begun[0]["arriving"] == false and _live.begun[0]["survivors"] == {"alpha": 3},
			str(_live.begun))
	# 4) death hands back too.
	_sim.back.clear()
	_dir.hand_back_live()
	_check("hand_back_live is idempotent", _sim.back.size() == 1, str(_sim.back))
	_dir.hand_back_live()
	_check("a second hand_back_live does nothing", _sim.back.size() == 1, str(_sim.back))
	# 5) a finished battle goes through sim.finish and battle_ended with player_present.
	_live.active = true
	_live.current = ev.id
	_ended.clear()
	_live.finished.emit(ev.id, {"win": true})
	_check("a finished battle reports to the simulation", _sim.finished == [ev.id], str(_sim.finished))
	_check("battle_ended is emitted once and carries player_present", _ended.size() == 1 and (_ended[0][2] as Dictionary).get("player_present", false) == true,
			str(_ended))
	_sim.events.clear()


## `current_system` changes only when the jump arrives: while charging, spooling or in the tunnel on the way, the
## player is in no system, or a battle falling due then would start in the system the fleet just left for.
func _test_context_while_jumping() -> void:
	var here := _main.state.current_system
	var j := _main.jump
	var was_state := j.state
	var was_target := j.target
	var rows: Array = [["idle", JumpController.State.IDLE, -1, here], ["charge", JumpController.State.CHARGE, here + 1, -1],
		["spool", JumpController.State.SPOOL, here + 1, -1], ["tunnel on the way", JumpController.State.TUNNEL, here + 1, -1],
		["tunnel arrived", JumpController.State.TUNNEL, here, here], ["arrive", JumpController.State.ARRIVE, here, here]]
	for r: Array in rows:
		j.state = r[1] as int
		j.target = r[2] as int
		var got := _dir.home_context()["player_system"] as int
		_check("context: player_system %s" % str(r[0]), got == r[3] as int, "%d, want %d" % [got, r[3] as int])
	j.state = was_state
	j.target = was_target


func _test_stale_live_and_context() -> void:
	var here := _main.state.current_system
	var ev := _sim.plan(SimEvent.Kind.PIRATE_RAID, here, "pirates", "", 0.0, SimEvent.Phase.LIVE)
	_sim.back.clear()
	_dir._recover_stale_live(_main.state.world_time)
	_check("a LIVE event from a save goes back off-screen", _sim.back.size() == 1 and _sim.back[0]["event"] == ev.id, str(_sim.back))
	_sim.events.clear()
	var ctx := _dir.home_context()
	_check("home_context marks the home as externally driven", ctx.get("home_external", false) == true)
	_check("home_context carries the player system and reputation",
			ctx.get("player_system", -1) == _main.state.current_system and (ctx.get("rep", {}) as Dictionary).size() > 0, str(ctx.keys()))
	_check("home_context carries the pirate level", ctx.has("pirate_level"))


# --- save ----------------------------------------------------------------------------------------------------

func _test_save_roundtrip() -> void:
	var g := _main.state.galaxy
	var real := FactionSim.fresh(g, Factions.builders())
	var ev := SimEvent.new()
	ev.id = 1
	ev.kind = SimEvent.Kind.BORDER_ATTACK
	ev.attacker = "cranefolk"
	ev.defender = "shipwrights"
	ev.target = 3
	ev.t_start = 500.0
	ev.phase = SimEvent.Phase.WARNED
	ev.force = {"scout": 2}
	real.events.append(ev)
	real.event_seq = 1
	var fp := real.fingerprint()
	var back := FactionSim.from_dict(JSON.parse_string(JSON.stringify(real.to_dict())) as Dictionary)
	back.bind(g)
	_check("a saved simulation keeps its fingerprint across JSON", back.fingerprint() == fp)
	_check("a planned event survives the save", back.events.size() == 1 and back.events[0].phase == SimEvent.Phase.WARNED
			and back.events[0].t_start == 500.0, str(back.events.size()))


# --- market -------------------------------------------------------------------------------------------------

func _test_market_factors() -> void:
	var g := _main.state.galaxy
	var real := FactionSim.fresh(g, Factions.builders())
	var st := GameState.new_game(77)
	st.sim = real
	var entry := {}
	for s in st.galaxy.systems:
		for e in SystemContent.describe(s, st.galaxy).stations:
			if (e["kind"] as int) == NpcStation.Kind.OUTPOST:
				entry = e
				break
		if not entry.is_empty():
			break
	_check("test station found", not entry.is_empty())
	if entry.is_empty():
		return
	_check("an untouched sim leaves the stock factor at 1", is_equal_approx(Market.sim_factor(st, entry, "steel"), 1.0))
	_check("an untouched sim leaves the price factor at 1", is_equal_approx(Market.war_factor(st, entry, "steel"), 1.0))
	var sys := Trade.system_of(entry["id"] as String)
	real.record(sys).station_hp = 0.5
	_check("a damaged station stocks proportionally to its hit points", is_equal_approx(Market.sim_factor(st, entry, "steel"), 0.5))
	real.record(sys).station_hp = 0.05
	_check("the stock factor has a floor", is_equal_approx(Market.sim_factor(st, entry, "steel"), Market.MIN_SIM_FACTOR))
	st.sim = null
	_check("without a sim the factors are 1", is_equal_approx(Market.sim_factor(st, entry, "steel"), 1.0)
			and is_equal_approx(Market.war_factor(st, entry, "steel"), 1.0))


# --- cost ---------------------------------------------------------------------------------------------------

func _test_cost() -> void:
	_sim.queued.clear()
	_dir.ticks = 0
	_dir.tick_us_total = 0
	_dir.tick_us_log.clear()
	var t0 := Time.get_ticks_usec()
	var frames := 600
	for i in frames:
		_main.state.world_time += 1.0
		_dir._physics_process(0.016)
	var per := float(Time.get_ticks_usec() - t0) / float(frames) / 1000.0
	_check("the director costs at most 0.05 ms per physics frame (stub sim): %.4f ms" % per, per <= TimingCalib.limit(0.05), "%.4f" % per)
	_check("sim ticks ran at the configured pace", _dir.ticks > 0 and _dir.ticks <= int(float(frames) / Tuning.g().sim_tick_s) + 2,
			str(_dir.ticks))
	_check("tick p95 is within the budget: %.4f ms" % _dir.tick_ms_p95(), _dir.tick_ms_p95() <= TimingCalib.limit(Tuning.g().sim_tick_budget_ms))


# --- time jump on the real simulation (plan-sandbox L3) -------------------------------------------------------

## Swaps the stub for the real FactionSim of a new game, started at the current world time; returns it.
func _use_real_sim() -> FactionSim:
	var real := GameState.new_game(1).sim
	real.start_at(_main.state.world_time)
	_main.state.sim = real
	_dir.sim = real
	_dir._last_econ = _main.state.world_time
	_dir._last_tick = _main.state.world_time
	return real


func _test_jump_ticks_econ() -> void:
	var tu := Tuning.g()
	var was := tu.econ_enabled
	tu.econ_enabled = true
	var real := _use_real_sim()
	var e := real.econ
	var n0 := e.tick_no
	var t0 := Time.get_ticks_usec()
	_dir.debug_advance(3600.0)
	var ms := float(Time.get_ticks_usec() - t0) / 1000.0
	var target := _main.state.world_time
	tu.econ_enabled = was
	_check("a 1 h jump with econ on raises econ.tick_no by 360 (+-1): %d in %.0f ms" % [e.tick_no - n0, ms],
			absi(e.tick_no - n0 - 360) <= 1, str(e.tick_no - n0))
	var worst := 0.0
	for sid: int in e.site_state:
		worst = maxf(worst, target - ((e.site_state[sid] as Dictionary)["t"] as float))
	_check("every site was stepped within econ_stride x sim_tick_s of the target: %.0f s" % worst,
			worst <= float(tu.econ_stride) * tu.sim_tick_s + 0.001, str(worst))
	_check("the sim clock and the director clocks end on the target",
			absf(real.t - target) < tu.sim_tick_s and is_equal_approx(_dir._last_econ, target), "%f %f" % [real.t, target])
	_main.state.sim = _sim
	_dir.sim = _sim


func _test_jump_equals_single_advance() -> void:
	var real := _use_real_sim()
	var other := GameState.new_game(1).sim
	other.start_at(real.t)
	var span := 6.0 * 3600.0
	_dir.debug_advance(span)
	other.advance(_main.state.world_time, _dir.home_context())
	_check("a 6 h jump leaves the faction fingerprint of one sim.advance(now)",
			real.fingerprint() == other.fingerprint(), "%d vs %d" % [real.fingerprint(), other.fingerprint()])
	_main.state.sim = _sim
	_dir.sim = _sim
