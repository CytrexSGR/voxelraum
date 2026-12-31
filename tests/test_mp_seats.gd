extends SceneTree
## Multiplayer stage 1, package 1.2: the seat list, NPC targeting through Seats, the scenarios (docs/plan-mp-stage1.md).
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_mp_seats.gd

var _failed := 0
var _main: Main
var _ids := 0


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _run() -> void:
	await process_frame
	var scratch := OS.get_user_data_dir().path_join("mp_seats_saves")
	DirAccess.make_dir_recursive_absolute(scratch)
	_main = await MpBoot.boot(self, 1, "home", scratch)
	_test_local_seat()
	_test_slots_missing_ok()
	_test_set_player_sync()
	_test_add_remove()
	_test_targets_single()
	_test_targets_agent()
	_test_npc_engage_same()
	_test_provoke_by_seat()
	_test_freed_refs()
	_test_docked_signal()
	await MpBoot.free_main(_main)
	await _test_scenario_mine_sell()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _ship(team: int, at: Vector3, bp := {}) -> Ship:
	return _main.spawn_ship_here(bp if not bp.is_empty() else Blueprints.player(), team, Transform3D(Basis.IDENTITY, at))


func _test_local_seat() -> void:
	var sd := _main.seats
	_check("local_seat: Seats node exists", sd != null and Seats.of(_main) == sd)
	var l := _main.local_seat()
	_check("local_seat: id local, human", l.id == "local" and l.kind == PlayerSession.Kind.HUMAN and l.is_local())
	_check("local_seat: ship is main.player", l.ship == _main.player and l.ship != null)
	_check("local_seat: record credits", l.record.credits() == _main.state.credits)
	_check("local_seat: all() starts with local", sd.all()[0] == l and sd.all().size() == 1)
	var d := l.to_dict()
	_check("local_seat: to_dict", d["id"] == "local" and d["kind"] == "human" and d["ship"] == NetIds.of(_main).id_of(_main.player) and d["ship"] != 0 and d["role"] == "")
	var before := _main.state.credits
	var after := l.record.add_credits(-(before + 500))
	_check("local_seat: add_credits clamps at 0", after == 0 and _main.state.credits == 0, str(after))
	l.record.add_credits(before)
	_check("local_seat: credits restored", _main.state.credits == before)


func _test_slots_missing_ok() -> void:
	var ok := true
	var why := ""
	for slot: String in Main.MP_NODES:
		var exists := ResourceLoader.exists(Main.MP_NODES[slot] as String)
		var node := _main.mp_node(slot)
		if exists != (node != null):
			ok = false
			why += " %s(exists %s, node %s)" % [slot, exists, node != null]
	_check("slots_missing_ok: a slot exists as a node exactly when its script exists", ok, why)
	_check("local_seat mirrors Main.docked_at", _main.local_seat().docked_at == _main.docked_at)
	_check("slots_missing_ok: Seats slot filled", _main.mp_node("Seats") == _main.seats)


func _test_set_player_sync() -> void:
	var orig := _main.player
	var other := _ship(0, Vector3(400, 0, 60))
	var seen: Array = []
	var cb := func(seat: PlayerSession, old_s: Ship, new_s: Ship) -> void: seen.append([seat, old_s, new_s])
	_main.seats.seat_ship_changed.connect(cb)
	_main.set_player(other)
	_check("set_player_sync: local seat follows", _main.local_seat().ship == other and _main.player == other)
	_check("set_player_sync: emitted once", seen.size() == 1 and seen[0][1] == orig and seen[0][2] == other, str(seen.size()))
	_main.set_player(other)
	_check("set_player_sync: idempotent, no second signal", seen.size() == 1)
	_main.seats.set_ship("local", orig)
	_check("set_player_sync: Seats.set_ship goes through set_player", _main.player == orig and _main.local_seat().ship == orig
		and seen.size() == 2)
	_main.seats.seat_ship_changed.disconnect(cb)
	other.queue_free()


func _test_add_remove() -> void:
	var sd := _main.seats
	var added: Array[String] = []
	var removed: Array[String] = []
	sd.seat_added.connect(func(s: PlayerSession) -> void: added.append(s.id))
	sd.seat_removed.connect(func(id: String) -> void: removed.append(id))
	var ok := true
	for i in 7:
		ok = ok and sd.add_seat("agent:t%d" % i, PlayerSession.Kind.AGENT, "T%d" % i) != null
	_check("add_remove: seven agent seats fit", ok and sd.all().size() == 8 and added.size() == 7)
	_check("add_remove: the eighth agent is refused (MAX_SEATS 8 incl. local)", sd.add_seat("agent:t7", PlayerSession.Kind.AGENT, "x") == null)
	_check("add_remove: duplicate id refused", sd.add_seat("agent:t0", PlayerSession.Kind.AGENT, "x") == null)
	sd.remove_seat("agent:t6")
	_check("add_remove: bad id refused", sd.add_seat("Agent X", PlayerSession.Kind.AGENT, "x") == null and sd.add_seat("", PlayerSession.Kind.AGENT, "x") == null)
	sd.remove_seat("local")
	_check("add_remove: local seat cannot be removed", sd.get_seat("local") != null and sd.all()[0].id == "local")
	_check("add_remove: remove emits and shrinks", removed == ["agent:t6"] and sd.all().size() == 7 and sd.get_seat("agent:t6") == null)
	sd.remove_seat("nobody")
	for i in 6:
		sd.remove_seat("agent:t%d" % i)
	_check("add_remove: back to the local seat only", sd.all().size() == 1)


func _test_targets_single() -> void:
	var sd := _main.seats
	var pirate := _ship(1, Vector3(0, 0, 500), Blueprints.pirate())
	var t := sd.targets_for(pirate)
	_check("targets_single: [main.player]", t.size() == 1 and t[0] == _main.player, str(t))
	_check("targets_single: nearest within range", sd.nearest_target(pirate, 600.0) == _main.player and sd.nearest_target(pirate, 100.0) == null)
	var pl := _main.player
	pl.is_escape = true
	_check("targets_single: shuttle is not targetable", sd.targets_for(pirate).is_empty() and sd.nearest_target(pirate, INF) == null)
	pl.is_escape = false
	pl.alive = false
	_check("targets_single: dead is not targetable", sd.targets_for(pirate).is_empty())
	pl.alive = true
	_check("targets_single: restored", sd.targets_for(pirate).size() == 1)
	pirate.queue_free()


func _test_targets_agent() -> void:
	var sd := _main.seats
	var agent := sd.add_seat("agent:a1", PlayerSession.Kind.AGENT, "A1")
	var ship_a := _ship(0, _main.player.global_position + Vector3(300, 0, 0))
	sd.set_ship("agent:a1", ship_a)
	_check("targets_agent: seat bound", agent.ship == ship_a and sd.seat_of_ship(ship_a) == agent and sd.seat_of_ship(_main.player) == _main.local_seat())
	var near_agent := _ship(1, ship_a.global_position + Vector3(0, 0, 200), Blueprints.pirate())
	var near_player := _ship(1, _main.player.global_position + Vector3(0, 0, -200), Blueprints.pirate())
	_check("targets_agent: both seat ships are candidates", sd.targets_for(near_agent).size() == 2 and sd.seat_ships().size() == 2)
	_check("targets_agent: picks the nearer seat ship (agent)", sd.nearest_target(near_agent, INF) == ship_a)
	_check("targets_agent: picks the nearer seat ship (player)", sd.nearest_target(near_player, INF) == _main.player)
	_check("targets_agent: max distance respected", sd.nearest_target(near_agent, 150.0) == null)
	_check("targets_agent: the shared record", agent.record == _main.local_seat().record)
	sd.remove_seat("agent:a1")
	_check("targets_agent: removed seat ship is no candidate", sd.targets_for(near_agent).size() == 1 and sd.seat_of_ship(ship_a) == null)
	ship_a.queue_free()
	near_agent.queue_free()
	near_player.queue_free()


func _test_npc_engage_same() -> void:
	var pl := _main.player
	var s := Fleet.spawn(_main.system, Blueprints.pirate(), 1, "pirates",
		Transform3D(Basis.IDENTITY, pl.global_position + Vector3(0, 0, -500)))
	s.freeze = true
	var pilot := NpcPilot.new()
	s.add_child(pilot)
	pilot.setup(s, NpcPilot.Mode.PATROL, _main.system, 3)
	var hit := false
	for i in 20:
		pilot.think(0.1)
		if pilot.engaged and pilot.threat == pl:
			hit = true
			break
	_check("npc_engage_same: hostile pilot 500 m away engages the player within 2 s", hit, "engaged %s threat %s" % [pilot.engaged, pilot.threat])
	pl.is_escape = true
	pilot.think(0.6)
	_check("npc_engage_same: lets go of a shuttle", not pilot.engaged and pilot.threat == null)
	pl.is_escape = false
	s.queue_free()


func _test_provoke_by_seat() -> void:
	var sd := _main.seats
	var agent := sd.add_seat("agent:p1", PlayerSession.Kind.AGENT, "P1")
	var ship_a := _ship(0, Vector3(300, 0, 60))
	sd.set_ship("agent:p1", ship_a)
	var pirate := _ship(1, Vector3(300, 0, 400), Blueprints.pirate())
	var ai := PirateAI.new()
	_main.system.add_child(ai)
	ai.ship = pirate
	ai.player = _main.player
	pirate.last_hit_by = ship_a
	ai._physics_step(0.016)
	_check("provoke_by_seat: hit by an agent seat's ship", ai.provoked and agent.ship == ship_a)
	var pirate2 := _ship(1, Vector3(-300, 0, 400), Blueprints.pirate())
	var ai2 := PirateAI.new()
	_main.system.add_child(ai2)
	ai2.ship = pirate2
	ai2.player = _main.player
	var freighter := _ship(0, Vector3(-300, 0, 300))
	pirate2.last_hit_by = freighter
	ai2._physics_step(0.016)
	_check("provoke_by_seat: hit by an NPC freighter is not provoked", not ai2.provoked)
	var pirate3 := _ship(1, Vector3(0, 300, 400), Blueprints.pirate())
	var ai3 := PirateAI.new()
	_main.system.add_child(ai3)
	ai3.ship = pirate3
	ai3.player = _main.player
	pirate3.last_hit_by = _main.player
	ai3._physics_step(0.016)
	_check("provoke_by_seat: hit by the player still provokes", ai3.provoked)
	sd.remove_seat("agent:p1")
	for n: Node in [ai, ai2, ai3, pirate, pirate2, pirate3, ship_a, freighter]:
		n.queue_free()


func _test_freed_refs() -> void:
	# A freed last_hit_by / current must not abort the step (a cast of a freed object is a script error).
	var pirate := _ship(1, Vector3(0, -300, 400), Blueprints.pirate())
	var ai := PirateAI.new()
	_main.system.add_child(ai)
	ai.ship = pirate
	ai.player = _main.player
	var gone := _ship(0, Vector3(0, -300, 300))
	pirate.last_hit_by = gone
	ai.current = gone
	gone.free()
	ai._physics_step(0.016)
	_check("freed_refs: step survives freed last_hit_by and current, picks the live player", ai.current == _main.player, str(ai.current))
	_check("freed_refs: freed hitter does not provoke", not ai.provoked)
	ai.queue_free()
	pirate.queue_free()


func _test_docked_signal() -> void:
	var sd := _main.seats
	var seen: Array = []
	var cb := func(seat: PlayerSession, o: String, n: String) -> void: seen.append([seat.id, o, n])
	sd.docked_changed.connect(cb)
	sd.set_docked("local", "home")
	sd.set_docked("local", "home")
	_check("docked_signal: once per change", seen.size() == 1 and seen[0] == ["local", "", "home"], str(seen))
	_check("docked_signal: seat field written", _main.local_seat().docked_at == "home")
	sd.set_docked("local", "")
	_check("docked_signal: change back emits", seen.size() == 2 and seen[1] == ["local", "home", ""])
	sd.set_docked("nobody", "home")
	_check("docked_signal: unknown seat ignored", seen.size() == 2)
	sd.docked_changed.disconnect(cb)


func _test_scenario_mine_sell() -> void:
	for seed_v: int in [1, 7, 42]:
		var st := MpScenario.new_state(seed_v, "mine_sell")
		var f := MpScenario.find_mine_sell(st)
		var ok := not f.is_empty() and (f["system_id"] as int) != st.galaxy.home_id
		var sells := false
		if ok:
			var entry := Trade.entry_of(st, f["station_id"] as String)
			sells = Market.trades(entry, st).has(f["ore"] as String) and Economy.ORE_ITEM.values().has(f["ore"])
			ok = ok and Trade.system_of(f["station_id"] as String) == (f["system_id"] as int)
		_check("scenario_mine_sell: seed %d finds a system with a buying trader" % seed_v, ok and sells, str(f))
		_check("scenario_mine_sell: seed %d state starts there, visited" % seed_v,
			ok and st.current_system == (f["system_id"] as int) and st.visited.has(f["system_id"] as int))
		var again := MpScenario.find_mine_sell(MpScenario.new_state(seed_v, "home"))
		_check("scenario_mine_sell: seed %d deterministic" % seed_v, again == f)
	var m := await MpBoot.boot(self, 1, "mine_sell", OS.get_user_data_dir().path_join("mp_seats_saves"))
	_check("scenario_mine_sell: boots away from home", m.system != m.home_root and not m.is_home())
	_check("scenario_mine_sell: not paused", not paused)
	_check("scenario_mine_sell: seats exist away from home", m.seats != null and m.local_seat().ship == m.player)
	await MpBoot.free_main(m)
	var h := await MpBoot.boot(self, 1, "raid", OS.get_user_data_dir().path_join("mp_seats_saves"))
	_check("scenario_raid: home start", h.is_home() and h.raid != null)
	await MpBoot.free_main(h)
