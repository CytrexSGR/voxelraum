extends SceneTree
## F4 situational missions (docs/plan-faction-sim.md, "Missions from the situation"): defend, resupply, escort and strike
## are offered only while their condition holds, progress, pay exactly and lapse with their event. The simulation is a
## real `FactionSim.fresh` with a subclass that applies `add_station_hp` (F1 fills the real one); LiveBattle is a double.
## Run: tools/slot_godot.sh --headless --path . --script tests/test_sim_missions.gd

class HpSim extends FactionSim:
	func add_station_hp(system_id: int, amount: float) -> void:
		var r := record(system_id)
		if r != null:
			r.station_hp = clampf(r.station_hp + amount, 0.0, 1.0)


class FakeLive extends LiveBattle:
	var convoy: Array[Ship] = []
	var spawned := 0

	func can_escort() -> bool:
		return true

	func spawn_escort(_mission: Dictionary) -> Array[Ship]:
		if not convoy.is_empty():
			spawned += 1
		return convoy


var _failed := 0
var _holder: Node3D
var _state: GameState
var _sim: HpSim
var _board: MissionBoard
var _events: WorldEvents
var _player: Ship
var _live: FakeLive
var _goal: Node3D
var _notes: Array[String] = []
var _giver: Dictionary = {}
var _a := ""
var _b := ""
var _sys := -1
var _target := -1


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	Tuning.g().unlimited_hold = true
	_run.call_deferred()


func _run() -> void:
	await process_frame
	_setup()
	if _giver.is_empty():
		_check("a giver, an enemy and a target system exist", false)
		print("failed: ", _failed + 1)
		quit(1)
		return
	_test_quiet_world()
	_test_hostile_player()
	_test_defend()
	_test_defend_in_menu()
	_test_resupply()
	_test_escort()
	_test_escort_without_convoys()
	_test_strike()
	_test_limit_and_order()
	_test_supply()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _mk_ship(faction_id := "") -> Ship:
	var g := VoxelGrid.new(16, 8, 12)
	for z in 12:
		for x in 16:
			g.set_at(x, 0, z, Blocks.S_HULL)
	g.set_at(0, 0, 0, Blocks.CORE)
	var s := Ship.new()
	_holder.add_child(s)
	s.setup_ship({"grid": g, "voxel_size": 0.5, "cockpit": Vector3(1, 3, 1)}, 0)
	s.faction_id = faction_id
	return s


func _setup() -> void:
	_holder = Node3D.new()
	root.add_child(_holder)
	_state = GameState.new_game(1234)
	_state.credits = 10000
	var real := FactionSim.fresh(_state.galaxy, Factions.builders())
	_sim = HpSim.new()
	_sim.galaxy = real.galaxy
	_sim.seed = real.seed
	_sim.factions = real.factions
	_sim.records = real.records
	_sim.relations = real.relations
	_state.sim = _sim
	_events = WorldEvents.new()
	_events.notify.connect(func(t: String, _l: int, _a2: String) -> void: _notes.append(t))
	_board = MissionBoard.new()
	root.add_child(_board)
	_board.bind(_state, _events)
	_player = _mk_ship()
	_board.ship_override = _player
	_live = FakeLive.new()
	_board.live_override = _live
	_goal = Node3D.new()
	_holder.add_child(_goal)
	_board.convoy_goal_override = _goal
	# A giving outpost whose system has a builder neighbour with a system within reach.
	for s in _state.galaxy.systems:
		for e in SystemContent.describe(s, _state.galaxy).stations:
			if (e["kind"] as int) != NpcStation.Kind.OUTPOST:
				continue
			var fa := e["faction"] as String
			var da := Factions.get_def(fa)
			if da == null or da.hostile or da.sim_role != "territorial" or _sim.owner(s.id) != fa:
				continue
			var near := _board.reach(s.id, MissionBoard.REACH_HOPS)
			for f in Factions.builders():
				if f.id == fa or f.sim_role != "territorial":
					continue
				for k: int in near.keys():
					if _sim.owner(k) == f.id and k != s.id:
						_giver = e
						_a = fa
						_b = f.id
						_sys = s.id
						_target = k
						return


func _reset() -> void:
	_state.missions.clear()
	_state.market.erase(MissionBoard.TAKEN_KEY)
	_sim.events.clear()
	_player.goods.clear()
	_player.cargo.clear()
	_state.world_time = 1000.0
	_state.current_system = -1
	_set_war(false)
	for r in _sim.records:
		r.station_hp = 1.0
	_state.add_rep(_a, 0 - _state.rep(_a))
	_board._convoys.clear()
	_live.convoy.clear()
	_live.spawned = 0
	_board._docked = ""


func _set_war(on: bool) -> void:
	(_sim.relations[FactionSim.pair_key(_a, _b)] as Dictionary)["state"] = FactionSim.Rel.WAR if on else FactionSim.Rel.PEACE


func _plan(kind: int, target: int, attacker: String, defender: String, phase: int) -> SimEvent:
	var ev := SimEvent.new()
	ev.id = _sim.event_seq + 1
	_sim.event_seq = ev.id
	ev.kind = kind
	ev.target = target
	ev.attacker = attacker
	ev.defender = defender
	ev.from_system = target
	ev.t_start = _state.world_time + 60.0
	ev.phase = phase
	_sim.events.append(ev)
	return ev


func _sim_offers(kind := "") -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for o in _board.offers(_giver["id"] as String):
		if (o["uid"] as String).begins_with("sim:") and (kind == "" or (o["kind"] as String) == kind):
			out.append(o)
	return out


func _accept(kind: String) -> Dictionary:
	var os := _sim_offers(kind)
	if os.is_empty() or _board.accept(os[0]) != "":
		return {}
	var m := _state.missions[_state.missions.size() - 1]
	m["_cr0"] = _state.credits
	m["_rep0"] = _state.rep(m["faction"] as String)
	return m


func _paid(m: Dictionary, cr: int) -> bool:
	var rep_expect := mini(GameState.REP_MAX, (m["_rep0"] as int) + (m["reward_rep"] as int))
	return _state.credits == (m["_cr0"] as int) + cr and _state.rep(m["faction"] as String) == rep_expect \
			and _board.find(m["id"] as int).is_empty()


func _ring(system_id: int) -> int:
	return _state.galaxy.get_system(system_id).ring


# --- the defend offer in the station menu, while the fight is on ----------------------------------------

func _menu_rows(menu: StationMenu) -> Array[HBoxContainer]:
	var out: Array[HBoxContainer] = []
	for c in menu._body.get_children():
		if c is HBoxContainer:
			out.append(c as HBoxContainer)
	return out


## The row whose first label starts with `prefix` (after trimming), null when none.
func _row_with(menu: StationMenu, prefix: String) -> HBoxContainer:
	for r in _menu_rows(menu):
		for c in r.get_children():
			if c is Label and (c as Label).text.strip_edges().begins_with(prefix):
				return r
	return null


func _press_accept(row: HBoxContainer) -> void:
	for c in row.get_children():
		if c is Button and (c as Button).text == "Accept":
			(c as Button).pressed.emit()


func _test_defend_in_menu() -> void:
	_reset()
	UiModal.reset()
	var ev := _plan(SimEvent.Kind.BORDER_ATTACK, _sys, _b, _a, SimEvent.Phase.LIVE)
	var menu := StationMenu.new()
	root.add_child(menu)
	menu.state = _state
	menu.ship = _player
	menu.board = _board
	menu.open_for(_giver["id"] as String)
	_check("menu: the outpost opens on the Missions tab", menu._tab == "Missions", menu._tab)
	var row := _row_with(menu, "Defend")
	_check("menu: Defend is listed in the Missions tab while the fight is on (event %d, phase LIVE)" % ev.id, row != null)
	menu._tab = "Situation"
	menu._refresh()
	var srow := _row_with(menu, "Defend")
	_check("menu: Defend is listed in the Situation tab, with an Accept button", srow != null)
	_press_accept(srow)
	var got := false
	for m in _state.missions:
		if (m["kind"] as String) == "defend" and (m["event"] as int) == ev.id:
			got = true
	_check("menu: pressing Accept in the Situation tab takes the Defend mission", got, str(_state.missions))
	menu._tab = "Missions"
	menu._refresh()
	_check("menu: the accepted mission is no longer offered", _sim_offers("defend").is_empty())
	menu.close()
	menu.queue_free()
	_reset()


# --- when nothing is going on -------------------------------------------------------------------------

func _test_quiet_world() -> void:
	_reset()
	_check("peace, no event and whole stations: no situational offer", _sim_offers().is_empty(), str(_sim_offers()))


func _test_hostile_player() -> void:
	_reset()
	_plan(SimEvent.Kind.BORDER_ATTACK, _sys, _b, _a, SimEvent.Phase.WARNED)
	_check("the attack gives a defend offer to a neutral player", _sim_offers("defend").size() == 1)
	_state.add_rep(_a, -200)
	_check("no situational offer to a hostile player", _sim_offers().is_empty(), str(_state.standing(_a)))
	_reset()


# --- defend -------------------------------------------------------------------------------------------

func _test_defend() -> void:
	_reset()
	var ev := _plan(SimEvent.Kind.BORDER_ATTACK, _sys, _b, _a, SimEvent.Phase.WARNED)
	var os := _sim_offers("defend")
	_check("defend: offered for a warned attack on the giver", os.size() == 1)
	if os.is_empty():
		return
	var per := roundi(250.0 * (1.0 + float(_ring(_sys)) / 3.0))
	_check("defend: carries the event and lapses with its time box",
			(os[0]["event"] as int) == ev.id and is_equal_approx(os[0]["until"] as float, ev.t_start + float(Tuning.g().battle_sim_max_s)))
	_check("defend: reward is per kill by ring", (os[0]["reward_cr"] as int) == per, "%d vs %d" % [os[0]["reward_cr"], per])
	var m := _accept("defend")
	_check("defend: accepted", not m.is_empty())
	_check("defend: once taken it is not offered again", _sim_offers("defend").is_empty())
	# Two kills of the attacker count, a kill of someone else does not.
	var enemy := _mk_ship(_b)
	var other := _mk_ship("pirates")
	_events.ship_destroyed.emit(_sys, enemy, _player)
	_events.ship_destroyed.emit(_sys, enemy, _player)
	_events.ship_destroyed.emit(_sys, other, _player)
	_events.ship_destroyed.emit(_sys, enemy, null)
	_check("defend: counts the player's kills of the attacker only", is_equal_approx(m["progress"] as float, 2.0), str(m["progress"]))
	_events.battle_ended.emit(ev.id, _sys, {"win": true, "player_present": true})
	_check("defend: a won battle pays per kill exactly", _paid(m, per * 2), "credits %d" % _state.credits)
	# A win without the player lapses silently.
	_reset()
	var ev2 := _plan(SimEvent.Kind.PIRATE_RAID, _sys, "pirates", _a, SimEvent.Phase.ACTIVE)
	var m2 := _accept("defend")
	_check("defend: also offered against pirates", not m2.is_empty())
	var cr0 := _state.credits
	var rep0 := _state.rep(_a)
	_events.battle_ended.emit(ev2.id, _sys, {"win": true, "player_present": false})
	_check("defend: a battle without the player lapses without pay or loss",
			_board.find(m2["id"] as int).is_empty() and _state.credits == cr0 and _state.rep(_a) == rep0)
	# A lost battle lapses too; a missing event and the time box lapse on the periodic check.
	_reset()
	var ev3 := _plan(SimEvent.Kind.BORDER_ATTACK, _sys, _b, _a, SimEvent.Phase.WARNED)
	var m3 := _accept("defend")
	_sim.events.erase(ev3)
	_board.check_sim_missions()
	_check("defend: lapses when its event is gone", _board.find(m3["id"] as int).is_empty())
	_reset()
	_plan(SimEvent.Kind.BORDER_ATTACK, _sys, _b, _a, SimEvent.Phase.ACTIVE)
	var m4 := _accept("defend")
	_state.world_time = (m4["until"] as float) + 1.0
	_board.check_sim_missions()
	_check("defend: lapses after the time box", _board.find(m4["id"] as int).is_empty())
	_reset()
	_plan(SimEvent.Kind.BORDER_ATTACK, _sys, _a, _b, SimEvent.Phase.WARNED)
	_check("defend: not offered when the giver is the attacker", _sim_offers("defend").is_empty())
	_reset()


# --- resupply ------------------------------------------------------------------------------------------

## Bare shelves at `entry` for both resupply goods: a job is only offered for what the station cannot sell itself.
func _empty_shelf(entry: Dictionary, items: Array[String] = [Economy.PARTS, Economy.STEEL]) -> void:
	var bare := {}
	for it in items:
		var site := Market.site_of(_state, entry)
		if site != null and site.targets.has(it):
			((_sim.econ.site_state[site.sid] as Dictionary)["stock"] as Dictionary)[it] = 0.0
		else:
			bare[it] = 0.0
	_state.market[entry["id"] as String] = {"t": _state.world_time, "stock": bare}


func _base_reward(factor: float, sys: int, item: String, units: float) -> int:
	return roundi(factor * (Economy.BASE_PRICE.get(item, 0.0) as float) * Market.ring_factor(_state.galaxy.get_system(sys), item) * units)


## E4: with the economy on a resupply offer pays 1.4 x base price x ring factor of the station that gets the goods.
func _test_resupply_econ_reward() -> void:
	_reset()
	_sim.record(_sys).station_hp = 0.5
	var was := Tuning.g().econ_enabled
	Tuning.g().econ_enabled = true
	_empty_shelf(_board._dock_entry(_sys, _a))
	var os := _sim_offers("resupply")
	Tuning.g().econ_enabled = was
	if os.is_empty():
		_check("resupply: offered with the economy on", false)
		return
	var o := os[0]
	var item := o["item"] as String
	var want := _base_reward(1.4, o["system"] as int, item, o["units"] as float)
	_check("resupply: econ on pays 1.4 x base price x ring factor", (o["reward_cr"] as int) == want, "%d vs %d" % [o["reward_cr"] as int, want])
	_reset()


func _test_resupply() -> void:
	_reset()
	_sim.record(_sys).station_hp = 0.5
	_empty_shelf(_board._dock_entry(_sys, _a))
	var os := _sim_offers("resupply")
	_check("resupply: offered for a damaged station", os.size() == 1)
	if os.is_empty():
		return
	var o := os[0]
	var item := o["item"] as String
	var units := o["units"] as float
	_check("resupply: parts or steel, 20 to 60 units", (item == Economy.PARTS or item == Economy.STEEL) and units >= 20.0 and units <= 60.0,
			"%s %f" % [item, units])
	# The reward follows the economy switch (E4): 1.4 x the base price, times the ring factor with the economy on (this suite also runs that way, S12).
	var want := _base_reward(1.4, o["system"] as int, item, units) if Tuning.g().econ_enabled \
			else roundi(1.4 * (Economy.BASE_PRICE.get(item, 1.0) as float) * units)
	_check("resupply: pays 1.4 x base price%s" % (" x ring factor" if Tuning.g().econ_enabled else ""), (o["reward_cr"] as int) == want)
	_check("resupply: is deterministic", _sim_offers("resupply")[0]["units"] == units)
	var m := _accept("resupply")
	_check("resupply: refused while not docked at the station", _board.deliver(m["id"] as int) != "")
	_events.docked.emit(m["station"] as String)
	_check("resupply: nothing in the hold", _board.deliver(m["id"] as int) == "Nothing to deliver")
	var half := floorf(units / 2.0)
	_player.put_goods(item, half)
	_check("resupply: part of it is taken", _board.deliver(m["id"] as int) == "" and not _board.find(m["id"] as int).is_empty())
	_check("resupply: the station heals 0.01 per unit", is_equal_approx(_sim.record(_sys).station_hp, 0.5 + half * 0.01),
			str(_sim.record(_sys).station_hp))
	_player.put_goods(item, units * 2.0)
	_check("resupply: the rest completes and pays exactly", _board.deliver(m["id"] as int) == "" and _paid(m, m["reward_cr"] as int))
	_events.undocked.emit(m["station"] as String)
	_test_resupply_econ_reward()
	# Lapses when the station is repaired by other means; not offered for a healthy one.
	_reset()
	_sim.record(_sys).station_hp = 0.5
	var m2 := _accept("resupply")
	_sim.record(_sys).station_hp = 0.96
	_board.check_sim_missions()
	_check("resupply: lapses once the station is repaired", _board.find(m2["id"] as int).is_empty())
	_sim.record(_sys).station_hp = 0.8
	_check("resupply: not offered above the threshold", _sim_offers("resupply").is_empty())
	_reset()


# --- escort --------------------------------------------------------------------------------------------

func _test_escort() -> void:
	_reset()
	_check("escort: not offered in peace", _sim_offers("escort").is_empty())
	_set_war(true)
	var os := _sim_offers("escort")
	_check("escort: offered while the giver is at war", os.size() == 1)
	if os.is_empty():
		return
	_check("escort: pays by ring", (os[0]["reward_cr"] as int) == roundi(400.0 * (1.0 + float(_ring(_sys)) / 3.0)))
	var m := _accept("escort")
	_state.current_system = _sys
	_player.global_position = Vector3(0, 0, 0)
	# Nothing to escort without a battle layer.
	_live.convoy = [] as Array[Ship]
	_board.check_sim_missions()
	_check("escort: waits while no convoy can be spawned", not _board.find(m["id"] as int).is_empty() and not (m["spec"] as Dictionary)["started"] as bool)
	var freighter := _mk_ship(_a)
	freighter.global_position = Vector3(10, 0, 0)
	_goal.global_position = Vector3(5000, 0, 0)
	_live.convoy = [freighter] as Array[Ship]
	_board.check_sim_missions()
	_check("escort: the convoy is spawned once the player is there", _live.spawned == 1 and (m["spec"] as Dictionary)["started"] as bool)
	_board.check_sim_missions()
	_check("escort: no pay before arrival", not _board.find(m["id"] as int).is_empty())
	# Arrival with the player alongside.
	freighter.global_position = _goal.global_position + Vector3(50, 0, 0)
	_player.global_position = _goal.global_position + Vector3(100, 0, 0)
	_board.check_sim_missions()
	_check("escort: arrival with the player alongside pays exactly", _paid(m, m["reward_cr"] as int))
	_check("escort: no second convoy for a finished mission", _live.spawned == 1)
	# Player stayed away.
	_reset()
	_set_war(true)
	var m2 := _accept("escort")
	_state.current_system = _sys
	var f2 := _mk_ship(_a)
	_live.convoy = [f2] as Array[Ship]
	_player.global_position = Vector3.ZERO
	f2.global_position = Vector3(0, 0, 0)
	_board.check_sim_missions()
	f2.global_position = Vector3(4000, 0, 0)
	_player.global_position = Vector3(-4000, 0, 0)
	_goal.global_position = Vector3(4000, 0, 0)
	var cr0 := _state.credits
	_board.check_sim_missions()
	_board.check_sim_missions()
	_check("escort: arriving without the player nearby fails without pay",
			_board.find(m2["id"] as int).is_empty() and _state.credits == cr0)
	# Convoy lost.
	_reset()
	_set_war(true)
	var m3 := _accept("escort")
	_state.current_system = _sys
	var f3 := _mk_ship(_a)
	_live.convoy = [f3] as Array[Ship]
	_board.check_sim_missions()
	f3.alive = false
	_board.check_sim_missions()
	_check("escort: a lost convoy ends the mission", _board.find(m3["id"] as int).is_empty())
	# Leaving the system starts it over; the war ending lapses it.
	_reset()
	_set_war(true)
	var m4 := _accept("escort")
	_state.current_system = _sys
	_live.convoy = [_mk_ship(_a)] as Array[Ship]
	_board.check_sim_missions()
	_events.system_left.emit(_sys)
	_check("escort: leaving the system resets it", not (m4["spec"] as Dictionary)["started"] as bool and not _board.find(m4["id"] as int).is_empty())
	_set_war(false)
	_board.check_sim_missions()
	_check("escort: lapses when the war ends", _board.find(m4["id"] as int).is_empty())
	_reset()


## The real battle layer drives no convoys yet: no offer, and an escort accepted earlier is called off for free.
func _test_escort_without_convoys() -> void:
	_reset()
	_set_war(true)
	var m := _accept("escort")
	var real := LiveBattle.new()
	_board.live_override = real
	_check("escort: not offered while no convoy can sail", _sim_offers("escort").is_empty())
	_notes.clear()
	var rep := _state.rep(_a)
	var cr := _state.credits
	_board.check_sim_missions()
	_board.check_sim_missions()
	_check("escort: an accepted one is called off", _board.find(m["id"] as int).is_empty())
	_check("escort: without a penalty", _state.rep(_a) == rep and _state.credits == cr, "%d %d" % [_state.rep(_a) - rep, _state.credits - cr])
	_check("escort: and says so in one line", _notes == (["Escort called off: no convoy sails. No penalty."] as Array[String]), str(_notes))
	_board.live_override = _live
	real.free()
	_reset()


# --- strike --------------------------------------------------------------------------------------------

func _test_strike() -> void:
	_reset()
	_check("strike: not offered in peace", _sim_offers("strike").is_empty())
	_set_war(true)
	var os := _sim_offers("strike")
	_check("strike: offered against a warring enemy within reach", os.size() == 1)
	if os.is_empty():
		_reset()
		return
	var tring := _ring((os[0]["system"] as int))
	var n := 2 + tring / 2
	_check("strike: N ships by ring", (os[0]["kills"] as int) == n, "%d vs %d" % [os[0]["kills"], n])
	_check("strike: pays 300 x N x (1 + 0.3 ring)", (os[0]["reward_cr"] as int) == roundi(300.0 * n * (1.0 + 0.3 * tring)))
	var m := _accept("strike")
	var sys := m["system"] as int
	_check("strike: the target is kept present", (_board.extra_strike(sys) as Dictionary).get(_b, 0) == n, str(_board.extra_strike(sys)))
	var enemy := _mk_ship(_b)
	var friend := _mk_ship(_a)
	_events.ship_destroyed.emit(sys, friend, _player)
	_events.ship_destroyed.emit(sys, enemy, null)
	_check("strike: only the player's kills of the enemy count", is_equal_approx(m["progress"] as float, 0.0), str(m["progress"]))
	for i in n - 1:
		_events.ship_destroyed.emit(sys, enemy, _player)
	_check("strike: one kill short is not paid", not _board.find(m["id"] as int).is_empty() and (_board.extra_strike(sys) as Dictionary).get(_b, 0) == 1)
	_events.ship_destroyed.emit(sys, enemy, _player)
	_check("strike: the last kill pays exactly", _paid(m, m["reward_cr"] as int))
	_check("strike: nothing is kept present afterwards", (_board.extra_strike(sys) as Dictionary).is_empty())
	# The war ending takes it back.
	_reset()
	_set_war(true)
	var m2 := _accept("strike")
	_set_war(false)
	_board.check_sim_missions()
	_check("strike: lapses when the war ends", _board.find(m2["id"] as int).is_empty())
	_reset()


# --- limit and order -----------------------------------------------------------------------------------

func _test_limit_and_order() -> void:
	_reset()
	_set_war(true)
	_sim.record(_sys).station_hp = 0.4
	_plan(SimEvent.Kind.BORDER_ATTACK, _sys, _b, _a, SimEvent.Phase.ACTIVE)
	var os := _sim_offers()
	_check("at most two situational offers", os.size() == MissionBoard.SIM_OFFERS, str(os.size()))
	var kinds: Array[String] = []
	for o in os:
		kinds.append(o["kind"] as String)
	_check("order is defend, then resupply", kinds == ["defend", "resupply"], str(kinds))
	_check("every offer is unique", os[0]["uid"] != os[1]["uid"])
	_reset()


# --- supply (E4) ---------------------------------------------------------------------------------------

## A short site of the giver's faction within reach: (system id, item), item without a production line so it is not blocked.
func _short_site() -> Array:
	var near := _board.reach(_sys, MissionBoard.REACH_HOPS)
	var ids: Array[int] = []
	for k: int in near.keys():
		ids.append(k)
	ids.sort()
	for sid in ids:
		if not _sim.econ.sites.has(sid) or _sim.owner(sid) != _a or _board._dock_entry(sid, _a).is_empty():
			continue
		var d := _sim.econ.sites[sid] as EconSiteDef
		for it in d.items():
			if d.line_of(it).is_empty() and (d.targets[it] as float) >= 40.0:
				return [sid, it]
	return []


func _test_supply() -> void:
	_reset()
	var was := Tuning.g().econ_enabled
	Tuning.g().econ_enabled = false
	_check("supply: nothing with the economy off", _sim_offers("supply").is_empty())
	Tuning.g().econ_enabled = true
	var owners := {}
	for info in _state.galaxy.systems:
		owners[info.id] = info.faction
	_sim.econ = EconSim.fresh(_state.galaxy, owners, 0.0)
	var pick := _short_site()
	if pick.is_empty():
		_check("supply: a short site exists near the giver", false)
		Tuning.g().econ_enabled = was
		return
	var sid := pick[0] as int
	var item := pick[1] as String
	var e := _sim.econ
	_check("supply: not offered while the site is full", _sim_offers("supply").is_empty())
	((e.site_state[sid] as Dictionary)["stock"] as Dictionary)[item] = 0.0
	var os := _sim_offers("supply")
	_check("supply: offered for a short site", os.size() >= 1 and os[0]["kind"] == "supply", str(os.size()))
	if os.is_empty():
		Tuning.g().econ_enabled = was
		return
	var o := os[0]
	var units := o["units"] as float
	_check("supply: units are half the way to the target, clamped 10..120", units >= 10.0 and units <= 120.0
			and units == float(clampi(ceili(0.5 * e.target(sid, item)), 10, 120)), "%f" % units)
	_check("supply: pays 1.3 x base price x ring factor", (o["reward_cr"] as int) == _base_reward(1.3, sid, item, units))
	# Something already on the way: no offer.
	e._inbound[EconSim._key(sid, Economy.ITEMS.find(item))] = 5.0
	_check("supply: not offered with goods on the way", _sim_offers("supply").is_empty())
	e._inbound.erase(EconSim._key(sid, Economy.ITEMS.find(item)))
	_check("supply: the offer returns when nothing is on the way", not _sim_offers("supply").is_empty())
	# Owner-aware taken mark.
	_check("supply: accept by a named owner", _board.accept(_sim_offers("supply")[0], "agent:a") == "")
	var m := _state.missions[_state.missions.size() - 1]
	m["_cr0"] = _state.credits
	m["_rep0"] = _state.rep(m["faction"] as String)
	_check("supply: the taken mark names the owner", _board.taken_by(m["uid"] as String) == "agent:a")
	_check("supply: a second pilot is refused", _board.accept(o, "agent:b") == "Taken by another pilot.")
	_check("supply: the taker sees it gone", _board.accept(o, "agent:a") == "Offer is gone")
	_check("supply: refused while not docked", _board.deliver(m["id"] as int, null, "agent:a") != "")
	_events.docked.emit(m["station"] as String)
	var stock0 := e.stock(sid, item)
	_player.put_goods(item, floorf(units / 2.0))
	_check("supply: another owner cannot deliver the taker's mission", _board.deliver(m["id"] as int, null, "agent:b") == "Taken by another pilot."
			and is_equal_approx(e.stock(sid, item), stock0))
	_check("supply: part of it is taken", _board.deliver(m["id"] as int, null, "agent:a") == "" and not _board.find(m["id"] as int).is_empty())
	_check("supply: the site stock rises by what was handed in", is_equal_approx(e.stock(sid, item), stock0 + floorf(units / 2.0)), "%f" % e.stock(sid, item))
	_player.put_goods(item, units * 2.0)
	_check("supply: the rest completes and pays exactly", _board.deliver(m["id"] as int, null, "agent:a") == "" and _paid(m, m["reward_cr"] as int))
	_check("supply: the stock rose by exactly N", is_equal_approx(e.stock(sid, item), stock0 + units), "%f" % e.stock(sid, item))
	_events.undocked.emit(m["station"] as String)
	# Lapses once the site is no longer short.
	_reset()
	((e.site_state[sid] as Dictionary)["stock"] as Dictionary)[item] = 0.0
	var m2 := _accept("supply")
	((e.site_state[sid] as Dictionary)["stock"] as Dictionary)[item] = e.target(sid, item)
	_board.check_sim_missions()
	_check("supply: lapses once the stock is back", _board.find(m2["id"] as int).is_empty())
	# Old save format of the taken marks (a bare epoch int) still reads.
	_state.market[MissionBoard.TAKEN_KEY] = {"x": 1}
	_check("supply: an old taken mark reads as taken by nobody", _board.taken_by("x") == "" and _board._taken().has("x"))
	_reset()
	Tuning.g().econ_enabled = was
	_sim.econ = null
