extends SceneTree
## Faction simulation F3 (docs/plan-faction-sim.md): live battles and hand-over. Real Main scene, headless. Run:
## XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --path . --script tests/test_live_battle.gd
## Optional: -- --only=unit | rep | station | perf | calibrate   (calibrate prints CAL lines, never part of the default run)
## CAL lines with timeout=true carry no win/loss information (the timeout verdict only says that some defender lives): F7 fits on timeout=false rows only.

const TimingCalib := preload("res://tests/timing_calib.gd")
var _failed := 0
var _main: Main
var _installed := false
var _rel: Dictionary = {}     # "a|b" -> true: pairs of factions at war (for the test's own Teams relation)


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok:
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
	var only := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--only="):
			only = a.substr(7)
	if only == "render":
		await _render()
		quit(0)
		return
	if only == "breaks":
		await _breaks()
		quit(0)
		return
	if only == "calibrate":
		await _calibrate()
		print("failed: ", _failed)
		quit(0)
		return
	if only == "" or only == "unit":
		await _boot()
		await _test_station_pool()
		await _test_nest_unchanged()
		await _test_not_installed()
	if only == "" or only == "unit":
		await _boot()
		await _test_hand_over()
		await _test_leave_and_return()
		await _test_keep_across_leave()
		await _test_arrival_gate()
		await _test_teams_and_targeting()
	if only == "" or only == "rep":
		await _boot()
		await _test_traffic_battle_flag()
		await _boot()
		await _test_reputation()
		await _boot()
		await _test_reputation_single()
		await _boot()
		await _test_patrol_prehit()
	if only == "" or only == "unit":
		await _boot()
		await _test_apply_owner()
	if only == "" or only == "unit" or only == "visit":
		await _boot()
		await _test_visit_turret_share()
		await _boot()
		await _test_visit_shield_share()
	if only == "" or only == "perf":
		await _boot()
		await _test_perf()
	Teams.reset()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers --------------------------------------------------------------------------------------

func _boot() -> void:
	if _main != null:
		_main.queue_free()
		await process_frame
		await process_frame
	Teams.reset()
	_installed = false
	_rel.clear()
	_main = (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(_main)
	await physics_frame
	await physics_frame
	_main.live.use_worker = false


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _install_teams(war_pairs: Array) -> void:
	_rel.clear()
	for p: Array in war_pairs:
		_rel["%d|%d" % [p[0], p[1]]] = true
		_rel["%d|%d" % [p[1], p[0]]] = true
	Teams.install(func(a: int, b: int) -> bool:
		if a == b:
			return false
		if a == Teams.PIRATES or b == Teams.PIRATES:
			return true
		return _rel.has("%d|%d" % [a, b]))
	_installed = true


func _find_info(t: int) -> SystemInfo:
	for s in _main.state.galaxy.systems:
		if s.type == t and s.id != _main.state.galaxy.home_id:
			return s
	return null


## Builds and enters a system as the current one (no jump), with Traffic.
func _enter(info: SystemInfo, owner_faction := "") -> SystemSpace:
	var gal := _main.state.galaxy
	if owner_faction != "":
		info.faction = owner_faction
	var d := SystemContent.describe(info, gal)
	var sp := SystemSpace.new()
	sp.main = _main
	sp.plan_build(d)
	while not sp.step(INF, true):
		pass
	if _main.system != null and is_instance_valid(_main.system) and _main.system != sp:
		_main.system.visible = false
	_main.add_child(sp)
	_main.system = sp
	_main.state.current_system = info.id
	if _main.player != null:
		_main.player.global_position = Vector3(0, 0, 3000)
	return sp


func _station_of(sp: SystemSpace, kinds: Array) -> NpcStation:
	for st in sp.npc_stations():
		if kinds.has(st.kind):
			return st
	return null


func _event(kind: int, attacker: String, defender: String, target: int, force: Dictionary) -> SimEvent:
	var ev := SimEvent.new()
	ev.id = 900 + randi() % 90
	ev.kind = kind
	ev.attacker = attacker
	ev.defender = defender
	ev.target = target
	ev.from_system = -1
	ev.force = force
	return ev


## Frames until `cond` holds or `max_frames` pass.
func _until(cond: Callable, max_frames: int) -> bool:
	for i in max_frames:
		if cond.call() as bool:
			return true
		await physics_frame
	return cond.call() as bool


func _counts(ships: Array[Ship]) -> Dictionary:
	var out := {}
	for s in ships:
		out[s.class_id] = (out.get(s.class_id, 0) as int) + 1
	return out


func _kill(s: Ship, by: Node = null) -> void:
	if by != null:
		s.last_hit_by = by
	s.alive = false
	s.died.emit()


# --- station condition pool ----------------------------------------------------------------------

func _test_station_pool() -> void:
	var info := _find_info(SystemInfo.Type.FACTION_CORE)
	if info == null:
		info = _find_info(SystemInfo.Type.TRADE_HUB)
	_check("owned system exists", info != null)
	if info == null:
		return
	var sp := _enter(info, "cranefolk")
	var st := _station_of(sp, [NpcStation.Kind.OUTPOST, NpcStation.Kind.SHIPYARD, NpcStation.Kind.TRADE_POST])
	_check("faction station exists", st != null)
	if st == null:
		return
	var n := st.turret_total()
	_check("station has turrets", n > 0, str(n))
	st.set_condition(1.0)
	_check("intact: all turrets online", st.turrets_online() == n, "%d/%d" % [st.turrets_online(), n])
	var prev := n
	var steps_ok := true
	var h := 1.0
	while h > 0.0:
		h -= 0.05
		st.set_condition(maxf(h, 0.0))
		var on := st.turrets_online()
		if on > prev:
			steps_ok = false
		prev = on
	_check("turrets go offline monotonically as the pool drops", steps_ok)
	_check("pool at zero: no turret", st.turrets_online() == 0, str(st.turrets_online()))
	# k of n offline below 1 - k/n
	st.set_condition(1.0)
	var half_ok := true
	for k in range(1, n + 1):
		st.set_condition(1.0 - float(k) / float(n) - 0.01)
		if st.turrets_online() > n - k:
			half_ok = false
	_check("turret k of n is offline below 1 - k/n", half_ok)
	# hit_landed drains
	st.set_condition(1.0)
	var enemy := Fleet.spawn(sp, Fleet.blueprint("corvette", "salvagers", 3), Teams.PIRATES, "salvagers", Transform3D(Basis.IDENTITY, st.global_position + Vector3(0, 0, 200)))
	enemy.freeze = true
	var c := _main.combat
	c.hit_landed.emit(enemy, st, Damage.Layer.HULL, 500.0, st.global_position)
	var drained := st.hp_pool < 1.0
	_check("hit_landed on a station drains the pool", drained, str(st.hp_pool))
	enemy.queue_free()


func _test_nest_unchanged() -> void:
	var info := _find_info(SystemInfo.Type.PIRATE_NEST)
	_check("nest system exists", info != null)
	if info == null:
		return
	var sp := _enter(info)
	var nest := _station_of(sp, [NpcStation.Kind.NEST])
	_check("nest present", nest != null)
	if nest == null:
		return
	_check("nest keeps its own turret system on team 1", nest.turrets != null and nest.turrets.team == Teams.PIRATES)
	_check("nest team is pirates (Combat skips pirate fire on it)", Combat.team_of(nest) == Teams.PIRATES, str(Combat.team_of(nest)))
	_check("player (team 0) fire is not skipped by the nest", Combat.team_of(nest) != Teams.PLAYER)
	var hp0 := nest.grid.count
	nest.damage_sphere(nest.com_world(), 12.0, 500.0, 1.0, 1.0, _main.player)
	await physics_frame
	_check("player fire damages the nest as before", nest.grid.count < hp0, "%d -> %d" % [hp0, nest.grid.count])
	var info2 := _find_info(SystemInfo.Type.FACTION_CORE)
	if info2 == null:
		info2 = _find_info(SystemInfo.Type.TRADE_HUB)
	var sp2 := _enter(info2, "cranefolk")
	var post := _station_of(sp2, [NpcStation.Kind.OUTPOST, NpcStation.Kind.SHIPYARD, NpcStation.Kind.TRADE_POST])
	if post != null:
		_check("faction station team is its faction team", Combat.team_of(post) == Teams.of_faction("cranefolk"), str(Combat.team_of(post)))
		var c0 := post.grid.count
		post.damage_sphere(post.com_world(), 12.0, 500.0, 1.0, 1.0, _main.player)
		_check("faction stations stay invulnerable", post.grid.count == c0)


func _test_not_installed() -> void:
	# A booted Main runs the WorldDirector, which installs Teams (F4); this test is about the pre-F4 regime.
	Teams.reset()
	_check("regime: Teams not installed", not Teams.installed())
	var info := _find_info(SystemInfo.Type.FACTION_CORE)
	if info == null:
		info = _find_info(SystemInfo.Type.TRADE_HUB)
	var sp := _enter(info, "salvagers")
	var s := Fleet.spawn(sp, Fleet.blueprint("corvette", "salvagers", 5), Teams.PLAYER, "salvagers",
		Transform3D(Basis.IDENTITY, Vector3(0, 0, 500)))
	s.freeze = true
	var pilot := NpcPilot.new()
	s.add_child(pilot)
	pilot.setup(s, NpcPilot.Mode.PATROL, sp, 1)
	pilot._set_hostile_side(true)
	_check("not installed: a hostile faction ship moves to team 1 as before", s.team == Teams.PIRATES, str(s.team))
	pilot._set_hostile_side(false)
	_check("not installed: and back to team 0", s.team == Teams.PLAYER, str(s.team))
	var st := _station_of(sp, [NpcStation.Kind.OUTPOST, NpcStation.Kind.SHIPYARD, NpcStation.Kind.TRADE_POST])
	if st != null and st.turrets != null:
		_check("not installed: station turrets idle without a battle", not st.turrets.is_physics_processing() or not st.turrets.get("active"),
			"active")
	s.queue_free()


# --- hand-over -----------------------------------------------------------------------------------

func _outpost_space(owner_faction: String) -> SystemSpace:
	var info := _find_info(SystemInfo.Type.FACTION_CORE)
	if info == null:
		info = _find_info(SystemInfo.Type.TRADE_HUB)
	return _enter(info, owner_faction)


func _freeze_all(lb: LiveBattle) -> void:
	for s in lb.ships():
		s.freeze = true


## Turrets of the stations that defend for the salvagers: all of them, or those that fire now.
func _salvager_turrets(sp: SystemSpace, online: bool) -> int:
	var n := 0
	for st in sp.npc_stations():
		if st.kind != NpcStation.Kind.NEST and st.kind != NpcStation.Kind.WRECK and st.faction_id == "salvagers":
			n += st.turrets_online() if online else st.turret_total()
	return n


## The sim and the live stations count turrets differently. A visit costs the sim only the share of turrets that went
## offline while it ran, whichever side counts more, and the hand-over itself takes no live turret offline.
func _test_visit_turret_share() -> void:
	_install_teams([[Teams.of_faction("cranefolk"), Teams.of_faction("salvagers")]])
	var sp := _outpost_space("salvagers")
	var sim := _main.state.sim
	var lb := _main.live
	var total := _salvager_turrets(sp, false)
	_check("visit: the defending stations have turrets", total >= 4, str(total))
	for n_sim: int in [total * 2, total / 2]:
		var tag := "visit (sim %d, live %d)" % [n_sim, total]
		var ev := sim.force_event(SimEvent.Kind.BORDER_ATTACK, _main.state.current_system, "cranefolk", 20.0)
		ev.battle = RaidSim.battle_start({"turrets": n_sim, "turrets_full": n_sim, "turret_eq_each": 1.0, "station_hp": 1.0},
			[RaidSim.pirate_group(2, 1)] as Array[Dictionary], {})
		ev.phase = SimEvent.Phase.ACTIVE
		sim.timer("stepped")[ev.id] = sim.t
		lb.begin(ev, sim.go_live(ev.id, sim.t), false)
		_check(tag + ": arriving takes no turret offline", _salvager_turrets(sp, true) == total,
			"%d of %d" % [_salvager_turrets(sp, true), total])
		sim.back_offscreen(ev.id, sim.t, lb.hand_back()["survivors"] as Dictionary)
		var left := RaidSim.battle_survivors(ev.battle)["turrets_left"] as int
		_check(tag + ": leaving without a loss costs the sim no turret", left == n_sim, "%d of %d" % [left, n_sim])
		# A second visit in which every defending station loses half its condition.
		lb.begin(ev, sim.go_live(ev.id, sim.t), false)
		for st in sp.npc_stations():
			if st.kind != NpcStation.Kind.NEST and st.kind != NpcStation.Kind.WRECK and st.faction_id == "salvagers":
				st.set_condition(0.5)
		var after := _salvager_turrets(sp, true)
		sim.back_offscreen(ev.id, sim.t, lb.hand_back()["survivors"] as Dictionary)
		left = RaidSim.battle_survivors(ev.battle)["turrets_left"] as int
		var want := ceili(float(n_sim) * float(after) / float(total) - 0.0001)
		_check(tag + ": the sim loses the share that went offline live", after < total and left == want,
			"left %d, want %d (live %d of %d)" % [left, want, after, total])
		sim.events.erase(ev)
		for st in sp.npc_stations():
			st.set_condition(1.0)
		await _frames(3)


## A visit costs the sim's shield pool the share of the defending stations' shields that went down while it ran; with no
## station shield on the live side it costs nothing.
func _test_visit_shield_share() -> void:
	_install_teams([[Teams.of_faction("cranefolk"), Teams.of_faction("salvagers")]])
	var sp := _outpost_space("salvagers")
	var sim := _main.state.sim
	var lb := _main.live
	var defending: Array[NpcStation] = []
	for st in sp.npc_stations():
		if st.kind != NpcStation.Kind.NEST and st.kind != NpcStation.Kind.WRECK and st.faction_id == "salvagers":
			defending.append(st)
	var ok := not defending.is_empty()
	for st in defending:
		ok = ok and st.shield != null
	_check("visit shield: the defending stations have a shield system", ok)
	if not ok:
		return
	for shielded: bool in [true, false]:
		for st in defending:
			st.shield.capacity = 100.0 if shielded else 0.0
			st.shield.value = st.shield.capacity
		var ev := sim.force_event(SimEvent.Kind.BORDER_ATTACK, _main.state.current_system, "cranefolk", 20.0)
		ev.battle = RaidSim.battle_start({"turrets": 4, "turrets_full": 4, "turret_eq_each": 1.0, "station_hp": 1.0, "shield": 400.0},
			[RaidSim.pirate_group(2, 1)] as Array[Dictionary], {})
		ev.phase = SimEvent.Phase.ACTIVE
		sim.timer("stepped")[ev.id] = sim.t
		lb.begin(ev, sim.go_live(ev.id, sim.t), false)
		for st in defending:
			st.shield.value = st.shield.capacity * 0.25
		sim.back_offscreen(ev.id, sim.t, lb.hand_back()["survivors"] as Dictionary)
		var got := RaidSim.battle_survivors(ev.battle)["shield"] as float
		var want := 100.0 if shielded else 400.0
		_check("visit shield: " + ("a quarter left live, a quarter left in the sim" if shielded else "no station shield, the pool stays"),
				absf(got - want) < 0.01, "%.1f, want %.1f" % [got, want])
		sim.events.erase(ev)
		await _frames(3)


func _test_hand_over() -> void:
	_install_teams([[Teams.of_faction("cranefolk"), Teams.of_faction("salvagers")]])
	var sp := _outpost_space("salvagers")
	var lb := _main.live
	var ev := _event(SimEvent.Kind.BORDER_ATTACK, "cranefolk", "salvagers", _main.state.current_system, {"corvette": 2, "fighter": 1})
	var surv := {"attackers": {"corvette": 2, "fighter": 1}, "defenders": {"corvette": 1}, "turrets_left": 2, "shield": 1.0,
		"station_hp": 0.8, "elapsed": 12.0}
	lb.begin(ev, surv, true)
	_check("begin activates", lb.is_active() and lb.event_id() == ev.id)
	var ok := await _until(func() -> bool: return lb.sides()["reserve"] == 0, 1800)
	_check("every ship built and entered", ok, str(lb.sides()))
	var sd := lb.sides()
	_check("sides: attackers 3, defenders >= 1", sd["att_alive"] == 3 and (sd["def_alive"] as int) >= 1, str(sd))
	_check("sides name the factions", sd["attacker"] == "cranefolk" and sd["defender"] == "salvagers", str(sd))
	var gate_ok := true
	for s in lb.ships():
		if lb.side_of(s) == "attacker":
			var u := lb.unit_of(s)
			if u.get("mid", false) as bool:
				gate_ok = false
	_check("arriving attackers do not start mid-fight", gate_ok)
	var st := lb.station()
	_check("station chosen", st != null)
	if st != null:
		var online := 0
		for x in sp.npc_stations():
			if x.faction_id == "salvagers" and x.kind != NpcStation.Kind.NEST:
				online += x.turrets_online()
		_check("turrets_left from the hand-over applied", online <= 2, str(online))
	_freeze_all(lb)
	# scripted kills: one attacker corvette, then the defenders' corvette
	var att_corvette: Ship = null
	var att_fighter: Ship = null
	for s in lb.ships():
		if lb.side_of(s) == "attacker":
			if s.class_id == "corvette" and att_corvette == null:
				att_corvette = s
			elif s.class_id == "fighter":
				att_fighter = s
	_check("attacker ships found", att_corvette != null and att_fighter != null)
	if att_corvette == null or att_fighter == null:
		lb.hand_back()
		return
	_kill(att_corvette)
	await _frames(3)
	var back := lb.hand_back()
	var sv := back.get("survivors", {}) as Dictionary
	var at := sv.get("attackers", {}) as Dictionary
	_check("hand_back: attackers counted exactly", at.get("corvette", 0) == 1 and at.get("fighter", 0) == 1, str(at))
	_check("hand_back: event id", back.get("event", -1) == ev.id)
	_check("hand_back: shape", sv.has("turrets_left") and sv.has("shield_share") and sv.has("station_hp") and sv.has("elapsed"), str(sv.keys()))
	_check("hand_back: elapsed continues", (sv["elapsed"] as float) >= 12.0, str(sv.get("elapsed")))
	_check("hand_back ends the battle", not lb.is_active())
	await _frames(3)
	_check("battle ships are gone after hand_back", lb.ships().is_empty())


func _test_leave_and_return() -> void:
	var sp := _outpost_space("salvagers")
	var lb := _main.live
	var ev := _event(SimEvent.Kind.BORDER_ATTACK, "cranefolk", "salvagers", _main.state.current_system, {"corvette": 3})
	lb.begin(ev, {"attackers": {"corvette": 3}, "defenders": {"corvette": 2}, "turrets_left": 1, "shield": 1.0, "station_hp": 0.6,
		"elapsed": 0.0}, false)
	var ok := await _until(func() -> bool: return lb.sides()["reserve"] == 0, 1800)
	_check("(leave) all built", ok, str(lb.sides()))
	_freeze_all(lb)
	var first := lb.sides()
	var back := lb.hand_back()
	var sv := back["survivors"] as Dictionary
	_check("leave: counts equal the alive ships",
		(sv["attackers"] as Dictionary).get("corvette", 0) == first["att_alive"] and (sv["defenders"] as Dictionary).get("corvette", 0) == 2,
		"%s vs %s" % [str(sv), str(first)])
	lb.begin(ev, sv, false)
	ok = await _until(func() -> bool: return lb.sides()["reserve"] == 0, 1800)
	var again := lb.sides()
	_check("return: every ship that was alive is back", ok and again["att_alive"] == first["att_alive"] and again["def_alive"] >= 2, str(again))
	lb.hand_back()
	await _frames(2)


## Leaving and returning to the SAME event keeps the reputation caps and each station's own condition; another
## event starts clean.
func _test_keep_across_leave() -> void:
	_install_teams([[Teams.of_faction("cranefolk"), Teams.of_faction("salvagers")]])
	var sp := _outpost_space("salvagers")
	var lb := _main.live
	var ev := _event(SimEvent.Kind.BORDER_ATTACK, "cranefolk", "salvagers", _main.state.current_system, {"corvette": 2})
	ev.id = 777
	lb.begin(ev, {"attackers": {"corvette": 2}, "defenders": {"corvette": 1}, "turrets_left": 3, "shield": 1.0, "station_hp": 0.7,
		"elapsed": 0.0}, false)
	await _until(func() -> bool: return lb.sides()["reserve"] == 0, 1800)
	_freeze_all(lb)
	lb._gain["salvagers"] = Tuning.g().rep_battle_cap
	lb._loss["cranefolk"] = Tuning.g().rep_battle_loss_cap
	var pools: Array[float] = []
	var k := 0
	for st in sp.npc_stations():
		if st.kind != NpcStation.Kind.NEST and st.kind != NpcStation.Kind.WRECK and st.faction_id == "salvagers":
			st.set_condition(0.3 + 0.2 * float(k))
			pools.append(st.hp_pool)
			k += 1
	var back := lb.hand_back()
	lb.begin(ev, back["survivors"] as Dictionary, false)
	_check("keep: gain cap survives leave and return", lb._gain.get("salvagers", 0) == Tuning.g().rep_battle_cap, str(lb._gain))
	_check("keep: loss cap survives leave and return", lb._loss.get("cranefolk", 0) == Tuning.g().rep_battle_loss_cap, str(lb._loss))
	var same := true
	var j := 0
	for st in sp.npc_stations():
		if st.kind != NpcStation.Kind.NEST and st.kind != NpcStation.Kind.WRECK and st.faction_id == "salvagers":
			same = same and j < pools.size() and absf(st.hp_pool - pools[j]) < 0.001
			j += 1
	_check("keep: each station keeps its own condition", same and j == pools.size(), "%s" % [str(pools)])
	lb.hand_back()
	var other := _event(SimEvent.Kind.BORDER_ATTACK, "cranefolk", "salvagers", _main.state.current_system, {"corvette": 1})
	other.id = 778
	lb.begin(other, {}, false)
	_check("keep: another event starts with empty caps", lb._gain.is_empty() and lb._loss.is_empty(), str(lb._gain))
	lb.hand_back()
	await _frames(2)


## `arriving` attackers come out at the exit of the gate that leads to `from_system`.
func _test_arrival_gate() -> void:
	_install_teams([[Teams.of_faction("cranefolk"), Teams.of_faction("salvagers")]])
	var sp := _outpost_space("salvagers")
	var lb := _main.live
	var gates := sp.gates()
	_check("gate: the system has at least two gates", gates.size() >= 2, str(gates.size()))
	if gates.size() < 2:
		return
	var want: Gate = gates[gates.size() - 1]
	var ev := _event(SimEvent.Kind.BORDER_ATTACK, "cranefolk", "salvagers", _main.state.current_system, {"corvette": 3})
	ev.from_system = want.to_system
	lb.begin(ev, {}, true)
	_check("gate: the gate towards from_system is chosen", lb._gate == want)
	var seen := 0
	var near := 0
	var done: Dictionary = {}
	for i in 1800:
		for s in lb.ships():
			if lb.side_of(s) != "attacker" or done.has(s):
				continue
			done[s] = true
			seen += 1
			s.freeze = true
			var d_want := s.global_position.distance_to(want.exit_transform().origin)
			var closest := true
			for g in gates:
				if g != want and s.global_position.distance_to(g.exit_transform().origin) <= d_want:
					closest = false
			if closest and d_want < 600.0:
				near += 1
		if seen >= 3:
			break
		await physics_frame
	_check("gate: arriving attackers appear at that gate's exit", seen >= 3 and near == seen, "%d of %d" % [near, seen])
	lb.hand_back()
	await _frames(2)


## A handed-over patrol that dies in the battle must not leave the replacement ship flagged as in battle.
func _test_traffic_battle_flag() -> void:
	_install_teams([[Teams.of_faction("cranefolk"), Teams.of_faction("salvagers")]])
	var st := _main.state
	var sp := _outpost_space("salvagers")
	_main.traffic.use_worker = false
	_main.traffic.populate(sp, sp.def, st)
	await _frames(1500)
	var got := _main.traffic.release_patrols("salvagers")
	if got.is_empty():
		print("INFO no salvagers patrol in this system, flag test skipped")
		return
	var victim := got[0]
	var slot: Dictionary = {}
	for e in _main.traffic._slots:
		if e.get("ship") == victim:
			slot = e
	_check("flag: the handed-over slot is marked", slot.get("battle", false) as bool)
	_main.traffic._retire(slot, false)
	_check("flag: retiring clears the battle flag", not (slot.get("battle", false) as bool))
	slot["at"] = 0.0
	await _frames(300)
	var back_ship := slot.get("ship") as Ship
	_check("flag: the slot respawned a ship", back_ship != null and is_instance_valid(back_ship))
	_check("flag: the replacement can be released again", _main.traffic.release_patrols("salvagers").has(back_ship))
	_main.traffic.reclaim(back_ship)


## Measurement (not a test): Traffic ships that "broke" (ship.gd enemy_break_hull, hull above 0 at death) in a run of
## forced battles. `--only=breaks` prints BREAKS lines; `-- --secs=600` sets the game time.
func _breaks() -> void:
	await _boot()
	_install_teams([[Teams.of_faction("cranefolk"), Teams.of_faction("salvagers")]])
	var secs := 600.0
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--secs="):
			secs = float(a.substr(7))
	var sp := _outpost_space("salvagers")
	_main.traffic.use_worker = false
	_main.traffic.populate(sp, sp.def, _main.state)
	await _frames(600)
	var lb := _main.live
	var seen: Dictionary = {}
	var cnt := {"broke": 0, "shot": 0}  # a lambda captures locals by value, so count in a Dictionary
	var traffic_total := 0
	var t0 := Time.get_ticks_msec()
	var battles := 0
	var frames := int(secs * 60.0)
	for i in frames:
		if not lb.is_active():
			var ev := _event(SimEvent.Kind.BORDER_ATTACK, "cranefolk", "salvagers", _main.state.current_system, {"corvette": 3, "fighter": 2})
			ev.id = 1000 + battles
			battles += 1
			lb.begin(ev, {}, true)
		for s in _main.traffic.ships():
			if not seen.has(s):
				seen[s] = true
				traffic_total += 1
				s.died.connect(func() -> void:
					if s.hull_fraction() > 0.01:
						cnt["broke"] = (cnt["broke"] as int) + 1
					else:
						cnt["shot"] = (cnt["shot"] as int) + 1)
		await physics_frame
	print("BREAKS secs=", secs, " battles=", battles, " traffic ships seen=", traffic_total, " broke(hull>1%)=", cnt["broke"],
		" destroyed=", cnt["shot"], " wall_s=", (Time.get_ticks_msec() - t0) / 1000)
	if lb.is_active():
		lb.hand_back()
	Teams.reset()

# --- teams and targeting -----------------------------------------------------------------------------

func _spawn_free(sp: SystemSpace, cls: String, fac: String, team: int, pos: Vector3) -> Ship:
	var s := Fleet.spawn(sp, Fleet.blueprint(cls, fac, 7), team, fac, Transform3D(Basis.IDENTITY, pos))
	var pilot := NpcPilot.new()
	pilot.name = "NpcPilot"
	s.add_child(pilot)
	pilot.setup(s, NpcPilot.Mode.PATROL, sp, 11)
	return s


func _test_teams_and_targeting() -> void:
	var cf := Teams.of_faction("cranefolk")
	var sv := Teams.of_faction("salvagers")
	var lm := Teams.of_faction("lumen")
	_install_teams([[cf, sv], [Teams.PLAYER, sv]])
	var sp := _outpost_space("lumen")
	_main.player.global_position = Vector3(0, 0, 2000)
	var a := _spawn_free(sp, "corvette", "cranefolk", cf, Vector3(400, 0, 0))
	var b := _spawn_free(sp, "corvette", "cranefolk", cf, Vector3(-400, 0, 0))
	_check("same faction is never hostile", not Teams.hostile(a.team, b.team))
	var ts := a.get_node_or_null("TurretSystem") as TurretSystem
	if ts != null:
		_check("turret system of a faction ship carries its team", ts.team == cf, str(ts.team))
	_check("a faction at war with another is hostile to it", Teams.hostile(cf, sv))
	var neutral := _spawn_free(sp, "corvette", "lumen", lm, Vector3(0, 0, 900))
	var pil := neutral.get_node("NpcPilot") as NpcPilot
	_check("lumen (neutral to the player, at war with nobody) does not count as hostile to the player", not pil.hostile_to_player())
	var enemy := _spawn_free(sp, "corvette", "salvagers", sv, Vector3(0, 0, 1000))
	var pil2 := enemy.get_node("NpcPilot") as NpcPilot
	_check("a faction hostile to the player is hostile_to_player", pil2.hostile_to_player())
	_check("a faction at war with someone else but not the player stays neutral", not (a.get_node("NpcPilot") as NpcPilot).hostile_to_player())
	for s: Ship in [a, b, neutral, enemy]:
		s.queue_free()
	await _frames(2)


# --- reputation ---------------------------------------------------------------------------------------

func _test_reputation() -> void:
	var cf := Teams.of_faction("cranefolk")
	var sv := Teams.of_faction("salvagers")
	_install_teams([[cf, sv]])
	var st := _main.state
	st.reputation.clear()
	var sp := _outpost_space("salvagers")
	var lb := _main.live
	var ev := _event(SimEvent.Kind.BORDER_ATTACK, "cranefolk", "salvagers", st.current_system, {"corvette": 10})
	lb.begin(ev, {"attackers": {"corvette": 10}, "defenders": {"corvette": 0}, "turrets_left": 0, "shield": 1.0, "station_hp": 1.0,
		"elapsed": 0.0}, false)
	var ok := await _until(func() -> bool: return lb.sides()["att_alive"] >= 8 and lb.sides()["reserve"] == 0, 2400)
	_check("rep: attackers built", ok, str(lb.sides()))
	_freeze_all(lb)
	var r0 := st.rep("cranefolk")
	var s0 := st.rep("salvagers")
	var killed := 0
	for s in lb.ships():
		if lb.side_of(s) == "attacker" and killed < 8:
			_kill(s, _main.player)
			killed += 1
	await _frames(3)
	var lost := r0 - st.rep("cranefolk")
	_check("rep: losses of one faction cap at rep_battle_loss_cap", lost == Tuning.g().rep_battle_loss_cap, "%d (cap %d)" % [lost, Tuning.g().rep_battle_loss_cap])
	var gained := st.rep("salvagers") - s0
	_check("rep: ally gain per kill capped at rep_battle_cap", gained == mini(killed * Tuning.g().rep_kill_ally, Tuning.g().rep_battle_cap),
		"%d" % gained)
	lb.hand_back()
	await _frames(2)


func _test_reputation_single() -> void:
	var cf := Teams.of_faction("cranefolk")
	var sv := Teams.of_faction("salvagers")
	_install_teams([[cf, sv]])
	var st := _main.state
	st.reputation.clear()
	var sp := _outpost_space("salvagers")
	_main.traffic.use_worker = false
	_main.traffic.populate(sp, sp.def, st)
	await _frames(1500)
	var patrols := 0
	for s in _main.traffic.ships():
		if s.faction_id == "salvagers":
			patrols += 1
	var lb := _main.live
	var ev := _event(SimEvent.Kind.BORDER_ATTACK, "cranefolk", "salvagers", st.current_system, {"corvette": 2})
	lb.begin(ev, {"attackers": {"corvette": 2}, "defenders": {"corvette": 1}, "turrets_left": 3, "shield": 1.0, "station_hp": 1.0,
		"elapsed": 0.0}, false)
	var ok := await _until(func() -> bool: return lb.sides()["reserve"] == 0, 2400)
	_check("rep1: battle built", ok, str(lb.sides()))
	_freeze_all(lb)
	var atts: Array[Ship] = []
	var defs: Array[Ship] = []
	for s in lb.ships():
		if lb.side_of(s) == "attacker":
			atts.append(s)
		else:
			defs.append(s)
	var r_cf := st.rep("cranefolk")
	var r_sv := st.rep("salvagers")
	_kill(atts[0], _main.player)
	await _frames(2)
	_check("rep1: a kill costs rep_kill_enemy with the victim's faction", st.rep("cranefolk") == r_cf + Tuning.g().rep_kill_enemy,
		"%d -> %d" % [r_cf, st.rep("cranefolk")])
	_check("rep1: a kill earns rep_kill_ally with the defender", st.rep("salvagers") == r_sv + Tuning.g().rep_kill_ally,
		"%d -> %d" % [r_sv, st.rep("salvagers")])
	# first hit on a defender that is not hostile to the player: once, patrols included
	var target: Ship = null
	for s in defs:
		if not Teams.hostile(s.team, _main.player.team):
			target = s
			break
	_check("rep1: a non-hostile defender exists", target != null)
	if target != null:
		var before := st.rep("salvagers")
		target.last_hit_by = _main.player
		await _frames(3)
		var after1 := st.rep("salvagers")
		target.last_hit_by = null
		target.last_hit_by = _main.player
		await _frames(3)
		_check("rep1: first hit charged once, in total", after1 == before + Traffic.REP_HIT and st.rep("salvagers") == after1,
			"%d -> %d -> %d" % [before, after1, st.rep("salvagers")])
	var r_win := st.rep("salvagers")
	_kill(atts[1], _main.player)
	await _frames(40)
	_check("rep1: battle ends when the attackers are gone", not lb.is_active())
	_check("rep1: defend win bonus", st.rep("salvagers") >= r_win + Tuning.g().rep_defend_win, "%d -> %d" % [r_win, st.rep("salvagers")])
	print("INFO patrols handed over: ", patrols)


## A patrol the player hit before the battle began was charged by Traffic; adopting it must not charge it again.
func _test_patrol_prehit() -> void:
	_install_teams([[Teams.of_faction("cranefolk"), Teams.of_faction("salvagers")]])
	var st := _main.state
	st.reputation.clear()
	var sp := _outpost_space("salvagers")
	_main.traffic.use_worker = false
	_main.traffic.populate(sp, sp.def, st)
	await _frames(1500)
	var pat: Ship = null
	for s in _main.traffic.ships():
		if s.faction_id == "salvagers":
			pat = s
			break
	if pat == null:
		print("INFO prehit: no salvagers patrol in this system, skipped")
		return
	pat.last_hit_by = _main.player
	await _frames(90)
	var charged := st.rep("salvagers")
	_check("prehit: Traffic charged the hit", charged == Traffic.REP_HIT, str(charged))
	var lb := _main.live
	var ev := _event(SimEvent.Kind.BORDER_ATTACK, "cranefolk", "salvagers", st.current_system, {"corvette": 2})
	lb.begin(ev, {"attackers": {"corvette": 2}, "defenders": {"corvette": 1}, "turrets_left": 3, "shield": 1.0, "station_hp": 1.0,
		"elapsed": 0.0}, false)
	await _frames(120)
	_check("prehit: the battle does not charge the same ship a second time", st.rep("salvagers") == charged,
		"%d -> %d" % [charged, st.rep("salvagers")])
	lb.hand_back()
	await _frames(2)


# --- apply_owner ------------------------------------------------------------------------------------

func _test_apply_owner() -> void:
	var info := _find_info(SystemInfo.Type.FACTION_CORE)
	if info == null:
		info = _find_info(SystemInfo.Type.TRADE_HUB)
	var sp := _enter(info, "salvagers")
	_main.traffic.populate(sp, sp.def, _main.state)
	_main.traffic.use_worker = false
	await _frames(1200)
	sp.apply_owner("cranefolk")
	var bad := 0
	var wrong := 0
	for s in _main.traffic.ships():
		if s.faction_id == "":
			bad += 1
		if s.faction_id == "salvagers":
			wrong += 1
	_check("apply_owner: no ship without a faction in an owned system", bad == 0, str(bad))
	_check("apply_owner: the old owner's ships are re-kitted", wrong == 0, str(wrong))
	for st in sp.npc_stations():
		if st.kind != NpcStation.Kind.NEST and st.kind != NpcStation.Kind.WRECK:
			_check("apply_owner: station faction", st.faction_id == "cranefolk", st.faction_id)
	for cls: String in ["miner", "tug"]:
		for fid: String in ["shipwrights"]:
			var bp := Fleet.blueprint(cls, fid, 1)
			_check("%s blueprint builds for %s" % [cls, fid], not bp.is_empty())


# --- performance -----------------------------------------------------------------------------------------

func _test_perf() -> void:
	var cf := Teams.of_faction("cranefolk")
	var sv := Teams.of_faction("salvagers")
	_install_teams([[cf, sv]])
	var sp := _outpost_space("salvagers")
	var lb := _main.live
	var ev := _event(SimEvent.Kind.BORDER_ATTACK, "cranefolk", "salvagers", _main.state.current_system, {"corvette": 8})
	lb.begin(ev, {"attackers": {"corvette": 8}, "defenders": {"corvette": 8}, "turrets_left": 3, "shield": 1.0, "station_hp": 1.0,
		"elapsed": 0.0}, false)
	var ok := await _until(func() -> bool: return lb.sides()["reserve"] == 0, 3600)
	_check("perf: 16 ships in the fight", ok and lb.ships().size() >= 14, "%d" % lb.ships().size())
	_freeze_all(lb)
	var samples: Array[float] = []
	for i in 120:
		var t0 := Time.get_ticks_usec()
		lb._physics_process(1.0 / 60.0)
		for s in lb.ships():
			var p := s.get_node_or_null("NpcPilot") as NpcPilot
			if p != null:
				p._physics_process(1.0 / 60.0)
		samples.append(float(Time.get_ticks_usec() - t0) / 1000.0)
	samples.sort()
	var p95 := samples[int(samples.size() * 0.95)]
	print("PERF live battle tick p95 ms: ", p95)
	_check("perf: LiveBattle plus pilots of 16 ships <= 0.5 ms p95", p95 <= TimingCalib.limit(0.5), "%.3f ms (limit %.3f)" % [p95, TimingCalib.limit(0.5)])
	lb.hand_back()


# --- calibration ---------------------------------------------------------------------------------------

## Scenario table: label, attacker faction, attackers, defender faction, defenders, station owner ("" = no defending station)
const CAL: Array[Dictionary] = [
	{"id": "a", "att": "cranefolk", "force": {"corvette": 2}, "def": "salvagers", "garrison": {}, "station": "salvagers"},
	{"id": "b", "att": "cranefolk", "force": {"corvette": 4}, "def": "salvagers", "garrison": {}, "station": "salvagers"},
	{"id": "c", "att": "cranefolk", "force": {"frigate": 2}, "def": "salvagers", "garrison": {"corvette": 2}, "station": "salvagers"},
	{"id": "d", "att": "pirates", "force": {"fighter": 3}, "def": "shipwrights", "garrison": {"corvette": 1}, "station": "shipwrights"},
	{"id": "e", "att": "salvagers", "force": {"fighter": 4, "corvette": 2}, "def": "cranefolk", "garrison": {"corvette": 3}, "station": ""},
	{"id": "f", "att": "shipwrights", "force": {"frigate": 3}, "def": "cranefolk", "garrison": {}, "station": "cranefolk"},
	{"id": "g", "att": "salvagers", "force": {"fighter": 6}, "def": "cranefolk", "garrison": {"frigate": 1}, "station": "cranefolk"},
	{"id": "h", "att": "cranefolk", "force": {"corvette": 2, "frigate": 1}, "def": "shipwrights", "garrison": {"frigate": 2}, "station": ""},
]


## Live faction fights, 3 runs each, `CAL` lines. Time runs at 3x and a fight is capped at 200 s of battle time
## (options `--cap=<s>`, `--scale=<x>`, `--runs=<n>` change that; a longer cap turns timeouts into outcomes).
func _calibrate() -> void:
	var only_ids := ""
	var cap_s := 200.0
	var scale := 3.0
	var runs := 3
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--cal="):
			only_ids = a.substr(6)
		elif a.begins_with("--cap="):
			cap_s = a.substr(6).to_float()
		elif a.begins_with("--scale="):
			scale = a.substr(8).to_float()
		elif a.begins_with("--runs="):
			runs = a.substr(7).to_int()
	for sc in CAL:
		if only_ids != "" and not only_ids.contains(sc["id"] as String):
			continue
		for run in runs:
			await _boot()
			Tuning.g().battle_live_max_s = cap_s
			Engine.time_scale = scale
			var af := sc["att"] as String
			var df := sc["def"] as String
			if af == "pirates":
				_install_teams([[Teams.PIRATES, Teams.of_faction(df)]])
			else:
				_install_teams([[Teams.of_faction(af), Teams.of_faction(df)]])
			var sp := _outpost_space(sc["station"] as String)
			var lb := _main.live
			lb.use_worker = false
			var ev := _event(SimEvent.Kind.BORDER_ATTACK, af, df, _main.state.current_system, sc["force"] as Dictionary)
			ev.id = 1000 + run * 17
			var result: Array[Dictionary] = []
			lb.finished.connect(func(_i: int, r: Dictionary) -> void: result.append(r))
			lb.begin(ev, {"attackers": sc["force"], "defenders": sc["garrison"], "turrets_left": -1, "shield": 1.0, "station_hp": 1.0,
				"elapsed": 0.0}, true)
			var guard := 0
			var trace := OS.get_cmdline_user_args().has("--trace")
			while result.is_empty() and guard < 200000:
				await physics_frame
				guard += 1
				if trace and guard % 300 == 0 and lb.station() != null:
					for s in lb.ships():
						var pl := s.get_node("NpcPilot") as NpcPilot
						print("TRACE ", guard, " ", lb.side_of(s), " ", s.class_id, " d=", int(s.global_position.distance_to(lb.station().global_position)),
							" mode=", pl.mode, " phase=", pl.phase, " hull=%.2f" % s.hull_fraction(), " eng=", pl.engaged, " spd=", int(s.linear_velocity.length()), " tgt=", (str(pl.battle_target.get("class_id")) + "/" + str(pl.battle_target.get("faction_id")) + "/t" + str(pl.battle_target.get("team")) + "/" + str(pl.battle_target.name)) if pl.battle_target != null else "-", " tmode=", str((pl.battle_target.get_node_or_null("NpcPilot") as NpcPilot).mode) if pl.battle_target != null and pl.battle_target.get_node_or_null("NpcPilot") != null else "-", " tphase=", str((pl.battle_target.get_node_or_null("NpcPilot") as NpcPilot).phase) if pl.battle_target != null and pl.battle_target.get_node_or_null("NpcPilot") != null else "-", " tdist=", int(s.global_position.distance_to(pl.battle_target.global_position)) if pl.battle_target != null else -1)
			Engine.time_scale = 1.0
			if result.is_empty():
				print("CAL ", sc["id"], " run ", run, " NO RESULT")
				continue
			var r := result[0]
			print("CAL %s run %d win=%s att_left=%s def_left=%s turrets_lost=%d turrets_left=%d seconds=%.1f timeout=%s" % [
				sc["id"], run, str(r["win"]), JSON.stringify(r["attackers_left"]), JSON.stringify(r["defenders_left"]),
				r["turrets_lost"] as int, r["turrets_left"] as int, r["seconds"] as float, str(r["timeout"])])


## Visual playtest (needs a window): a forced fight around an outpost, a PNG every 12 s and the side counts.
func _render() -> void:
	await _boot()
	var dir := OS.get_user_data_dir().path_join("live_battle_shots")
	DirAccess.make_dir_recursive_absolute(dir)
	_install_teams([[Teams.of_faction("cranefolk"), Teams.of_faction("salvagers")]])
	var sp := _outpost_space("salvagers")
	var lb := _main.live
	lb.use_worker = false
	var ev := _event(SimEvent.Kind.BORDER_ATTACK, "cranefolk", "salvagers", _main.state.current_system, {"corvette": 3, "frigate": 1})
	lb.begin(ev, {"attackers": {"corvette": 3, "frigate": 1}, "defenders": {"corvette": 2}, "turrets_left": -1, "shield": 1.0,
		"station_hp": 1.0, "elapsed": 0.0}, false)
	await _until(func() -> bool: return lb.station() != null, 10)
	var c := lb.station().global_position
	_main.player.global_position = c + Vector3(260, 120, 520)
	_main.player.look_at(c, Vector3.UP)
	_main.player.freeze = true
	for k in 8:
		for i in 720:
			await physics_frame
			if lb.is_active() and i % 120 == 0:
				var sd := lb.sides()
				print("SIDES t=%d att=%d/%d def=%d/%d turrets=%d" % [k * 12 + i / 60, sd["att_alive"], sd["att_total"], sd["def_alive"], sd["def_total"],
					lb._turrets_online()])
		var img := root.get_viewport().get_texture().get_image()
		if img != null:
			img.save_png("%s/battle_%02d.png" % [dir, k])
		if not lb.is_active():
			break
