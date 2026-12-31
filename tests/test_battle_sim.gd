extends SceneTree
## Faction simulation F2 (docs/plan-faction-sim.md decisions 5 and 6): the battle engine of RaidSim and the home attack
## path (RaidDirector siege queue, HomeKeeper.resolve_attack, save). Pure model first, then nodes.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --path . --script tests/test_battle_sim.gd

const DT := 0.1

var _failed := 0
var _holder: Node3D


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run()


func _run() -> void:
	await process_frame
	InputSetup.install()
	VoxelBody.async_meshing = false
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder
	_test_calibration()
	_test_resolve_identical()
	_test_regen_ships_immune()
	_test_chunks_and_survivors()
	_test_mixed_and_system()
	await _test_pirate_cadence()
	await _test_slot()
	await _test_live_siege()
	await _test_steal_flag()
	await _test_away_resolution()
	await _test_leave_in_siege()
	await _test_save()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _clear() -> void:
	for nn: Node in _holder.get_children():
		nn.queue_free()
	await physics_frame
	await physics_frame


# --- helpers --------------------------------------------------------------------------------

func _rand_defence(rng: RandomNumberGenerator, with_shield := true) -> Dictionary:
	var shield := 0.0
	if with_shield and rng.randf() < 0.5:
		shield = rng.randf_range(200.0, 5000.0)
	return {"turrets": rng.randi_range(0, 9), "turret_eq_each": rng.randf_range(0.4, 1.6), "shield": shield,
		"unprotected_share": rng.randf_range(0.2, 1.0)}


func _same_result(a: Dictionary, b: Dictionary) -> bool:
	for k: String in ["win", "turrets_lost", "pirates_left", "core_lost", "shield_left", "seconds", "loot_frac", "blocks_stolen"]:
		if a[k] != b[k]:
			return false
	return true


func _groups(list: Array) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for g: Variant in list:
		out.append(g as Dictionary)
	return out


func _left_total(r: Dictionary) -> int:
	var n := 0
	for k: Variant in r["attackers_left"] as Dictionary:
		n += (r["attackers_left"] as Dictionary)[k] as int
	return n


## A mixed battle: cranefolk corvettes and a frigate against 3 turrets, a shield and two garrison corvettes.
func _mixed(regen := 0.0, with_ships := true) -> Dictionary:
	var def := {"turrets": 3, "turret_eq_each": 1.0, "shield": 800.0, "unprotected_share": 1.0, "regen": regen,
		"ships": [ClassPower.group("corvette", "salvagers", 2)] if with_ships else []}
	var atk := _groups([ClassPower.group("corvette", "cranefolk", 3), ClassPower.group("frigate", "cranefolk", 1)])
	return RaidSim.battle_start(def, atk, {"core_immune": true, "steal": false, "siege_s": 60, "max_s": 900})


# --- pure model -----------------------------------------------------------------------------

func _test_calibration() -> void:
	var ok := true
	var why := ""
	for c in RaidSim.CALIBRATION:
		var def := {"turrets": c["turrets"], "unprotected_share": 1.0}
		var r := RaidSim.resolve(def, c["pirates"] as int, 0)
		var left := (c["turrets"] as int) - (r["turrets_lost"] as int)
		var atk: Array[Dictionary] = [RaidSim.pirate_group(c["pirates"] as int, 0)]
		var rb := RaidSim.resolve_battle(def, atk, {"level": 0})
		if (r["win"] as bool) != (c["win"] as bool) or (r["core_lost"] as bool) != (c["core_lost"] as bool) \
				or absi(left - (c["turrets_left"] as int)) > 1 or not _same_result(r, rb):
			ok = false
			why += " %dx%d win=%s left=%d core=%s;" % [c["turrets"], c["pirates"], str(r["win"]), left, str(r["core_lost"])]
	_check("battle: the six calibration rows reproduce, resolve == resolve_battle", ok and RaidSim.CALIBRATION.size() == 6, why)


func _test_resolve_identical() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 424242
	var bad := 0
	var first := ""
	for i in 200:
		var def := _rand_defence(rng)
		var n := rng.randi_range(0, 7)
		var lvl := rng.randi_range(0, 10)
		var a := _legacy_resolve(def, n, lvl)
		var b := RaidSim.resolve(def, n, lvl)
		if not (a.size() == b.size() and _same_result(a, b)):
			bad += 1
			if first == "":
				first = "%s vs %s (def %s n %d lvl %d)" % [str(a), str(b), str(def), n, lvl]
	_check("battle: resolve identical to the pre-change code on 200 random defences (all 8 fields, exact)", bad == 0, "%d differ, first %s" % [bad, first])
	# Tuning moved: still identical (the engine reads the same knobs).
	var t := Tuning.g()
	var old := [t.sim_turret_dps, t.sim_pirate_hp, t.sim_stagger_s]
	t.sim_turret_dps = 60.0
	t.sim_pirate_hp = 2300.0
	t.sim_stagger_s = 3.0
	var bad2 := 0
	for i in 60:
		var def2 := _rand_defence(rng)
		var n2 := rng.randi_range(0, 7)
		if not _same_result(_legacy_resolve(def2, n2, 2), RaidSim.resolve(def2, n2, 2)):
			bad2 += 1
	t.sim_turret_dps = old[0]
	t.sim_pirate_hp = old[1]
	t.sim_stagger_s = old[2]
	_check("battle: identical with other sim knobs too", bad2 == 0, str(bad2))


func _test_regen_ships_immune() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 99
	var worse_regen := 0
	var worse_ships := 0
	var cases := 0
	for i in 120:
		var def := _rand_defence(rng, false)
		def["shield"] = rng.randf_range(300.0, 4000.0)
		var atk := _groups([ClassPower.group("corvette", "cranefolk", rng.randi_range(1, 4)), ClassPower.group("raider", "pirates", rng.randi_range(0, 3))])
		var base := RaidSim.resolve_battle(def, atk, {"core_immune": true, "steal": false})
		var d2 := def.duplicate()
		d2["regen"] = rng.randf_range(1.0, 40.0)
		var with_regen := RaidSim.resolve_battle(d2, atk, {"core_immune": true, "steal": false})
		cases += 1
		if (with_regen["turrets_lost"] as int) > (base["turrets_lost"] as int) or _left_total(with_regen) > _left_total(base) \
				or ((base["win"] as bool) and not (with_regen["win"] as bool)):
			worse_regen += 1
		var d3 := def.duplicate()
		d3["ships"] = [ClassPower.group("corvette", "salvagers", rng.randi_range(1, 3))]
		var with_ships := RaidSim.resolve_battle(d3, atk, {"core_immune": true, "steal": false})
		if (with_ships["turrets_lost"] as int) > (base["turrets_lost"] as int) or _left_total(with_ships) > _left_total(base) \
				or ((base["win"] as bool) and not (with_ships["win"] as bool)):
			worse_ships += 1
	_check("battle: shield regeneration never makes a station weaker (%d random cases)" % cases, worse_regen == 0, "%d worse" % worse_regen)
	_check("battle: defender ships never make it worse (%d random cases)" % cases, worse_ships == 0, "%d worse" % worse_ships)
	# core_immune: no turret, no ship, a strong force: the core stays, nothing is stolen, a tribute is due.
	var strong := _groups([{"class": "corvette", "count": 6, "hp": 5000.0, "dps": 400.0}])
	var bare := {"turrets": 0, "unprotected_share": 1.0}
	var imm := RaidSim.resolve_battle(bare, strong, {"core_immune": true, "steal": false, "siege_s": 90})
	var open := RaidSim.resolve_battle(bare, strong, {})
	_check("battle: core_immune never loses the core and takes no blocks, the siege ends after siege_s",
			not (imm["core_lost"] as bool) and (imm["blocks_stolen"] as int) == 0 and (imm["loot_frac"] as float) > 0.0
			and not (imm["win"] as bool) and (imm["seconds"] as float) <= 90.0 + 6.0 * 6.0 + 1.0, str(imm))
	_check("battle: the same force without core_immune takes the core", (open["core_lost"] as bool) and (open["blocks_stolen"] as int) > 0, str(open))
	var rng2 := RandomNumberGenerator.new()
	rng2.seed = 7
	var core_ok := true
	for i in 60:
		var def := _rand_defence(rng2)
		def["turrets"] = rng2.randi_range(0, 2)
		var atk := _groups([ClassPower.group("frigate", "cranefolk", rng2.randi_range(1, 5))])
		var r := RaidSim.resolve_battle(def, atk, {"core_immune": true, "steal": false})
		core_ok = core_ok and not (r["core_lost"] as bool) and (r["blocks_stolen"] as int) == 0
	_check("battle: core_immune on 60 random defences: core never lost, never a block", core_ok)


func _test_chunks_and_survivors() -> void:
	var whole := RaidSim.battle_run(_mixed())
	var ref := RaidSim.battle_result(whole)
	var all_ok := true
	var why := ""
	for chunk: int in [1, 7, 60]:
		var b := _mixed()
		var guard := 0
		while not RaidSim.battle_done(b) and guard < 5000:
			RaidSim.battle_step(b, chunk)
			guard += 1
		if b != whole:
			all_ok = false
			why += " chunk %d differs;" % chunk
	_check("battle: stepping in chunks of 1, 7 and 60 s gives the same state as one run", all_ok and RaidSim.battle_done(whole), why)
	_check("battle: a mixed fight ends and reports both sides (%s)" % str({"win": ref["win"], "t": ref["seconds"], "att": ref["attackers_left"], "def": ref["defenders_left"], "tur": ref["turrets_left"]}),
			ref.has("attackers_left") and ref.has("defenders_left") and ref.has("turrets_left"))
	# survivors round trip: handing the same survivors back changes nothing.
	var a := _mixed()
	RaidSim.battle_step(a, 25)
	var surv := RaidSim.battle_survivors(a)
	var c: Dictionary = a.duplicate(true)
	RaidSim.battle_set_survivors(c, surv)
	_check("battle: survivors round trip (out and back in) leaves the state unchanged", c == a)
	_check("battle: survivors are bounded by what went in",
			_sum(surv["attackers"] as Dictionary) <= 4 and _sum(surv["defenders"] as Dictionary) <= 2 and (surv["turrets_left"] as int) <= 3
			and (surv["elapsed"] as float) == 25.0 and (surv["shield"] as float) <= 800.0 and (surv["station_hp"] as float) <= 1.0, str(surv))
	var more: Dictionary = surv.duplicate(true)
	more["attackers"] = {"corvette": 9, "frigate": 9}
	more["turrets_left"] = 99
	more["defenders"] = {"corvette": 9}
	var d: Dictionary = a.duplicate(true)
	RaidSim.battle_set_survivors(d, more)
	_check("battle: survivors never add ships or turrets", d == a)
	# fewer survivors after a live fight: the weakest die, the rest continues.
	var fewer: Dictionary = surv.duplicate(true)
	fewer["attackers"] = {"corvette": 1}
	fewer["turrets_left"] = 1
	var e: Dictionary = a.duplicate(true)
	RaidSim.battle_set_survivors(e, fewer)
	var es := RaidSim.battle_survivors(e)
	_check("battle: a smaller live survivor list is taken over per class", _sum(es["attackers"] as Dictionary) <= 1 and (es["turrets_left"] as int) <= 1, str(es))
	# the whole thing through JSON, mid battle.
	var js: Variant = JSON.parse_string(JSON.stringify(a))
	var jb := js as Dictionary
	var r1 := RaidSim.battle_result(RaidSim.battle_run(a.duplicate(true)))
	var r2 := RaidSim.battle_result(RaidSim.battle_run(jb))
	var close := true
	for k: String in ["win", "turrets_lost", "pirates_left", "core_lost", "blocks_stolen", "turrets_left", "attackers_left", "defenders_left"]:
		close = close and str(r1[k]) == str(r2[k])
	close = close and absf((r1["seconds"] as float) - (r2["seconds"] as float)) <= 1.0 \
			and absf((r1["shield_left"] as float) - (r2["shield_left"] as float)) < 1.0
	_check("battle: the state survives JSON.stringify/parse_string mid fight (ints come back as floats)", close, "%s vs %s" % [str(r1), str(r2)])
	# regen of a mixed fight, defender ships in the same battle.
	var with_ships := RaidSim.battle_result(RaidSim.battle_run(_mixed(0.0, true)))
	var no_ships := RaidSim.battle_result(RaidSim.battle_run(_mixed(0.0, false)))
	_check("battle: garrison ships in a mixed fight do not hurt (attackers left %d vs %d without)" % [_left_total(with_ships), _left_total(no_ships)],
			_left_total(with_ships) <= _left_total(no_ships))


func _sum(d: Dictionary) -> int:
	var n := 0
	for k: Variant in d:
		n += d[k] as int
	return n


func _test_mixed_and_system() -> void:
	var b := _mixed()
	var arr := b["aarr"] as Array
	_check("battle: attackers arrive sim_stagger_s apart in group order", (arr[1] as float) == Tuning.g().sim_stagger_s and (arr[3] as float) == 3.0 * Tuning.g().sim_stagger_s
			and str((b["ac"] as Array)[3]) == "frigate")
	var res := RaidSim.battle_result(b)
	_check("battle: result of a fresh battle is not done and nothing is forced", not (res["done"] as bool) and (res["seconds"] as float) == 0.0)
	# max_s ends a stalemate.
	var stall := RaidSim.battle_start({"turrets": 1, "turret_eq_each": 0.01, "unprotected_share": 1.0},
			_groups([{"class": "x", "count": 1, "hp": 1.0e9, "dps": 0.0}]), {"max_s": 120, "core_immune": true})
	RaidSim.battle_run(stall)
	_check("battle: max_s ends a fight nobody can win", RaidSim.battle_done(stall) and (RaidSim.battle_result(stall)["seconds"] as float) == 120.0)
	# defence_of_system
	var g := Galaxy.generate(1, Factions.all())
	var sim := FactionSim.fresh(g, Factions.all())
	var sid := -1
	var tdef: SystemDef = null
	for info in g.systems:
		if info.faction == "cranefolk":
			var d := SystemContent.describe(info, g)
			if ClassPower.system_defence(d, "cranefolk")["turrets"] as int >= 4:
				sid = info.id
				tdef = d
				break
	if sid < 0:
		_check("battle: defence_of_system (no cranefolk system with >= 4 turrets on seed 1)", false)
		return
	var full := RaidSim.defence_of_system(sim, sid, tdef)
	sim.record(sid).station_hp = 0.5
	var half := RaidSim.defence_of_system(sim, sid, tdef)
	var fs := sim.faction_state("cranefolk")
	fs.fleet = {"corvette": 6.0, "frigate": 2.0}
	fs.garrison[sid] = 4.0
	var gar := RaidSim.defence_of_system(sim, sid, tdef)
	var gf := sim.garrison_force(sid)
	var ship_n := 0
	for sg: Variant in gar["ships"] as Array:
		ship_n += (sg as Dictionary)["count"] as int
	var gn := 0
	for k: Variant in gf:
		gn += gf[k] as int
	_check("battle: defence_of_system scales turrets with station_hp (turret k of n offline below 1 - k/n)",
			(full["turrets"] as int) == (full["turrets_full"] as int) and (half["turrets"] as int) == ceili(float(full["turrets"] as int) * 0.5 - 0.0001)
			and (half["station_hp"] as float) == 0.5 and (full["ships"] as Array).is_empty(), "%s %s" % [str(full["turrets"]), str(half["turrets"])])
	_check("battle: defence_of_system carries the garrison as defender groups and runs a battle", ship_n == gn and gn > 0 and gar.has("regen"), "%d vs %d" % [ship_n, gn])
	var atk := _groups([ClassPower.group("corvette", "salvagers", 3)])
	var rr := RaidSim.resolve_battle(gar, atk, {"core_immune": true, "steal": false, "max_s": 900})
	var rs := RaidSim.battle_survivors(RaidSim.battle_run(RaidSim.battle_start(gar, atk, {"max_s": 900})))
	_check("battle: a system battle ends and reports survivors with station_hp", (rr["seconds"] as float) > 0.0 and (rs["station_hp"] as float) <= 1.0, str(rs))



# --- the code before the battle engine, kept as the reference (git 3bfc408) ---

static func _legacy_resolve(defence: Dictionary, pirates: int, level: int) -> Dictionary:
	var t := Tuning.g()
	@warning_ignore("unsafe_call_argument")
	var n_turrets := int(defence.get("turrets", 0))
	@warning_ignore("unsafe_call_argument")
	var eq_per := float(defence.get("turret_eq_each", 1.0))
	@warning_ignore("unsafe_call_argument")
	var shield_left := float(defence.get("shield", 0.0))
	@warning_ignore("unsafe_call_argument")
	var share := float(defence.get("unprotected_share", 1.0))
	var tur_hp: Array[float] = []
	tur_hp.resize(n_turrets)
	tur_hp.fill(t.sim_turret_hp)
	var pir_hp: Array[float] = []
	pir_hp.resize(maxi(pirates, 0))
	pir_hp.fill(t.sim_pirate_hp)
	var dps := t.sim_pirate_dps * (1.0 + t.pirate_level_dmg * float(level))
	var turret_dps := t.sim_turret_dps * t.sim_turret_eff
	var core_hp := t.sim_core_hp
	var siege := 0
	var stolen := 0.0
	var sec := 0
	while sec < RaidSim.MAX_SECONDS:
		var arrived: Array[int] = []
		for i in pir_hp.size():
			if pir_hp[i] > 0.0 and float(i) * t.sim_stagger_s <= float(sec):
				arrived.append(i)
		if arrived.is_empty():
			var any_alive := false
			for h in pir_hp:
				if h > 0.0:
					any_alive = true
			if not any_alive:
				break
			sec += 1
			continue
		sec += 1
		var alive_t := 0
		for h in tur_hp:
			if h > 0.0:
				alive_t += 1
		var incoming := float(arrived.size()) * dps
		if alive_t > 0:
			pir_hp[arrived[0]] -= pow(float(alive_t) * eq_per, t.sim_focus_exp) * turret_dps
			# Each raider picks one standing turret (the n-th raider the n-th turret, round robin) and keeps firing at it.
			var standing: Array[int] = []
			for k in tur_hp.size():
				if tur_hp[k] > 0.0:
					standing.append(k)
			for j in arrived.size():
				var through := dps
				if shield_left > 0.0:
					var soak := minf(shield_left, dps * RaidSim.SHIELD_BEAM_MULT)
					shield_left -= soak
					through = dps - soak / RaidSim.SHIELD_BEAM_MULT
				tur_hp[standing[j % standing.size()]] -= through
		else:
			var through_all := incoming
			if shield_left > 0.0:
				var soak_all := minf(shield_left, incoming * RaidSim.SHIELD_BEAM_MULT)
				shield_left -= soak_all
				through_all = incoming - soak_all / RaidSim.SHIELD_BEAM_MULT
			core_hp -= through_all
			siege += 1
			stolen += float(arrived.size()) * t.sim_steal_per_min / 60.0
			if core_hp <= 0.0 or siege >= int(t.sim_siege_s):
				break
	var turrets_left := 0
	for h in tur_hp:
		if h > 0.0:
			turrets_left += 1
	var left := 0
	for h in pir_hp:
		if h > 0.0:
			left += 1
	var win := left == 0
	return {"win": win, "turrets_lost": n_turrets - turrets_left, "pirates_left": left, "core_lost": core_hp <= 0.0,
		"shield_left": shield_left, "seconds": float(sec), "loot_frac": 0.0 if (win or siege == 0) else t.sim_loot_frac,
		"blocks_stolen": 0 if win else int(roundf(stolen * share))}


# --- nodes: the siege path ----------------------------------------------------------------------

func _body() -> VoxelBody:
	var g := VoxelGrid.new(9, 5, 9)
	for z in 9:
		for y in 4:
			for x in 9:
				g.set_at(x, y, z, Blocks.S_HULL)
	g.set_at(4, 1, 4, Blocks.CORE)
	g.set_at(1, 4, 1, Blocks.TURRET)
	g.set_at(7, 4, 7, Blocks.TURRET)
	var b := VoxelBody.new()
	_holder.add_child(b)
	b.setup(g, 1.0, true)
	b.anchor = g.first_of(Blocks.CORE)
	b.reset_physics_interpolation()
	return b


func _home() -> Station:
	var st := Station.new()
	_holder.add_child(st)
	st.setup_station(Blueprints.station())
	st.reset_physics_interpolation()
	for item: String in Economy.ITEMS:
		st.storage[item] = 400.0
	return st


func _attack(id: int, faction: String, force: Dictionary, groups: Array = []) -> Dictionary:
	var gs: Array = groups
	if gs.is_empty():
		var names: Array = force.keys()
		names.sort()
		for c: Variant in names:
			gs.append(ClassPower.group(str(c), faction, force[c] as int))
	return {"event": id, "kind": "siege", "faction": faction, "level": 0, "force": force, "groups": gs,
		"opts": {"core_immune": true, "steal": false, "siege_s": 90.0, "max_s": 300.0}, "spawn_from": Vector3.ZERO, "seed": 5}


func _director(st: VoxelBody, away: bool) -> RaidDirector:
	var rd := RaidDirector.new()
	rd.station = st
	rd.world = _holder
	root.add_child(rd)
	rd.away = away
	return rd


func _tick(rd: RaidDirector, seconds: float, clock: Array = []) -> void:
	for i in int(seconds / DT + 0.5):
		if not clock.is_empty():
			clock[0] = (clock[0] as float) + DT
		rd._physics_process(DT)


## Away director with short numbers: raid at 110 s, every 70 s after; away warning 30 s, gap 20 s.
func _timeline(with_siege: bool) -> Dictionary:
	var t := Tuning.g()
	var old := [t.raid_warn_time_away, t.siege_gap_s]
	t.raid_warn_time_away = 30.0
	t.siege_gap_s = 20.0
	var st := _body()
	var rd := _director(st, true)
	rd.first_time = 100.0
	rd.time_left = 100.0
	rd.warn_time = 10.0
	rd.interval = 60.0
	var clock := [0.0]
	var raids: Array = []
	rd.wave_resolved.connect(func(i: int, n: int) -> void: raids.append([clock[0], i, n]))
	var due: Array = []
	var done: Array = []
	rd.attack_due.connect(func(a: Dictionary) -> void:
		due.append(clock[0])
		rd.finish_attack(a["event"] as int, {"win": true, "turrets_lost": 0, "core_lost": false}))
	rd.attack_resolved.connect(func(id: int, _r: Dictionary) -> void: done.append(id))
	if with_siege:
		if not rd.queue_attack(_attack(1, "cranefolk", {"corvette": 2})):
			print("timeline: queue refused")
	_tick(rd, 500.0, clock)
	t.raid_warn_time_away = old[0]
	t.siege_gap_s = old[1]
	rd.queue_free()
	st.queue_free()
	return {"raids": raids, "due": due, "done": done}


func _test_pirate_cadence() -> void:
	var ref := await _timeline(false)
	var sg := await _timeline(true)
	var a := ref["raids"] as Array
	var b := sg["raids"] as Array
	var same := a.size() >= 4 and b.size() >= 4
	var shift_ok := same
	var why := ""
	if same:
		for i in mini(a.size(), b.size()) - 1:
			var ra := a[i] as Array
			var rb := b[i] as Array
			same = same and ra[1] == rb[1] and ra[2] == rb[2]
			shift_ok = shift_ok and absf(((rb[0] as float) - (ra[0] as float)) - 30.0) < 0.35
			why += " %s/%s" % [str(ra), str(rb)]
	_check("siege: same raid indices and sizes with and without a siege, every raid later by exactly the siege (30 s)", same and shift_ok, why)
	_check("siege: the away siege came due once and resolved once", (sg["due"] as Array).size() == 1 and (sg["done"] as Array) == [1]
			and absf((sg["due"] as Array)[0] as float - 30.0) < 0.35, str(sg["due"]))
	_check("siege: without a siege the raid timer is today's (first away resolution at first_time + warn_time)",
			absf(((a[0] as Array)[0] as float) - 110.0) < 0.2 and absf(((a[1] as Array)[0] as float) - 180.0) < 0.2, str(a))
	await _clear()


func _test_slot() -> void:
	var t := Tuning.g()
	var old := [t.raid_warn_time_away, t.siege_gap_s, t.sim_enabled]
	t.raid_warn_time_away = 30.0
	t.siege_gap_s = 20.0
	var st := _body()
	var rd := _director(st, true)
	rd.first_time = 100.0
	rd.time_left = 100.0
	rd.warn_time = 10.0
	rd.interval = 60.0
	var raids: Array = []
	rd.wave_resolved.connect(func(i: int, n: int) -> void: raids.append([i, n]))
	var started: Array = []
	rd.attack_started.connect(func(a: Dictionary, s: float) -> void: started.append([a["event"], s, rd.raid_index, rd.phase, rd.time_left]))
	rd.attack_due.connect(func(a: Dictionary) -> void: rd.finish_attack(a["event"] as int, {"win": true}))
	var left_at_end: Array = []
	rd.attack_resolved.connect(func(_id: int, _r: Dictionary) -> void: left_at_end.append(rd.time_left))
	# the pirate raid warns at 80 s: the siege queued then waits for its calm slot
	_tick(rd, 85.0)
	_check("siege: the pirate warning is running when the siege is queued", rd.phase == RaidDirector.Phase.WARNING)
	_check("siege: queue_attack accepts a siege", rd.queue_attack(_attack(5, "salvagers", {"corvette": 1})))
	_check("siege: the same event twice, a malformed one and an empty force are refused",
			not rd.queue_attack(_attack(5, "salvagers", {"corvette": 1})) and not rd.queue_attack({"event": 9})
			and not rd.queue_attack({"event": 9, "groups": [], "force": {}}))
	_tick(rd, 20.0)
	_check("siege: it waits while a pirate raid warns (queued, not started)", rd.attack_phase == RaidDirector.AttackPhase.NONE
			and rd.queued_attacks().size() == 1 and started.is_empty(), str(started))
	_tick(rd, 15.0)
	# the raid resolved at 110 s; calm restarts with `interval` 60 >= gap 20
	_check("siege: it starts right after the raid in the new calm (warning %d s away)" % 30,
			started.size() == 1 and ((started[0] as Array)[0] as int) == 5 and absf((started[0] as Array)[1] as float - 30.0) < 0.01
			and ((started[0] as Array)[2] as int) == 1 and ((started[0] as Array)[3] as int) == RaidDirector.Phase.CALM, str(started))
	var tl := (started[0] as Array)[4] as float
	_check("siege: the raid timer is paused while it warns (time_left unchanged)", absf(rd.time_left - tl) < 0.001 and rd.attack_phase == RaidDirector.AttackPhase.WARNING,
			"%f vs %f" % [rd.time_left, tl])
	_tick(rd, 31.0)
	_check("siege: when it ends the timer has the time_left it had (%.2f), index and size untouched, then it runs on" % tl,
			rd.attack_phase == RaidDirector.AttackPhase.NONE and rd.raid_index == 1 and raids.size() == 1 and left_at_end.size() == 1
			and absf((left_at_end[0] as float) - tl) < 0.001 and rd.time_left < tl, "idx %d ends %s was %f" % [rd.raid_index, str(left_at_end), tl])
	# no slot when the calm time is short: the siege waits until the knob allows it
	t.siege_gap_s = 200.0
	_check("siege: queued again (another event)", rd.queue_attack(_attack(6, "salvagers", {"corvette": 1})))
	_tick(rd, 5.0)
	_check("siege: with less calm time than siege_gap_s left it keeps waiting", rd.attack_phase == RaidDirector.AttackPhase.NONE and rd.queued_attacks().size() == 1)
	t.siege_gap_s = 1.0
	_tick(rd, 1.0)
	_check("siege: and starts as soon as the slot is there", rd.attack_phase == RaidDirector.AttackPhase.WARNING and rd.queued_attacks().is_empty()
			and (rd.current_attack()["state"] as String) == "warning")
	t.sim_enabled = false
	_check("siege: with sim_enabled false no siege is accepted", not rd.queue_attack(_attack(7, "salvagers", {"corvette": 1})))
	t.raid_warn_time_away = old[0]
	t.siege_gap_s = old[1]
	t.sim_enabled = old[2]
	rd.queue_free()
	await _clear()


func _test_live_siege() -> void:
	var t := Tuning.g()
	var old_gap := t.siege_gap_s
	t.siege_gap_s = 5.0
	for variant in 2:
		if variant == 1:
			Teams.install(func(a: int, b: int) -> bool: return a != b)
		var st := _body()
		var rd := _director(st, false)
		rd.first_time = 500.0
		rd.time_left = 500.0
		rd.warn_time = 0.5
		var spawned: Array = []
		rd.attack_spawned.connect(func(_a: Dictionary, ships: Array[Ship]) -> void: spawned.append(ships))
		var done: Array = []
		rd.attack_resolved.connect(func(id: int, r: Dictionary) -> void: done.append([id, r]))
		var at := _attack(21, "cranefolk", {"corvette": 2})
		at["spawn_from"] = Vector3(0, 0, 400)
		_check("siege live (%d): queued" % variant, rd.queue_attack(at))
		_tick(rd, 1.5)
		if spawned.is_empty():
			_check("siege live (%d): ships spawned" % variant, false)
			rd.queue_free()
			continue
		var ships := spawned[0] as Array
		var s0 := ships[0] as Ship
		var ai0 := rd.ai_of(s0)
		var armed := true
		var cls_ok := true
		var near := true
		for sv: Variant in ships:
			var s := sv as Ship
			armed = armed and (Loadouts.has_guns(s) or Loadouts.has_turrets(s))
			cls_ok = cls_ok and s.class_id == "corvette" and s.faction_id == "cranefolk"
			near = near and s.global_position.distance_to(Vector3(0, 0, 400)) < 200.0
		var team_want := Teams.of_faction("cranefolk") if variant == 1 else Teams.PIRATES
		_check("siege live (%d): 2 faction corvettes with loadouts, class and faction set, near spawn_from" % variant, ships.size() == 2 and armed and cls_ok and near,
				"%d armed %s cls %s near %s" % [ships.size(), str(armed), str(cls_ok), str(near)])
		_check("siege live (%d): team %d (%s)" % [variant, team_want, "faction team, Teams installed" if variant == 1 else "pirates, Teams not installed"],
				s0.team == team_want and (variant == 0 or team_want >= Teams.FIRST_FACTION), str(s0.team))
		var ais_ok := true
		for e in rd._attack_entries:
			var ai := e["ai"] as PirateAI
			ais_ok = ais_ok and not ai.can_steal and ai.target == st and ai.aggressive
		_check("siege live (%d): drivers never steal, they target the station; dmg_scale is the pirate scale" % variant,
				ais_ok and ai0 == null and absf(s0.dmg_scale - t.pirate_dmg_scale) < 1.0e-6, str(s0.dmg_scale))
		_check("siege live (%d): not in raiders(), pirate raid index and timer untouched, state wave" % variant,
				rd.raiders().is_empty() and rd.raid_index == 0 and rd.time_left == 500.0 and (rd.current_attack()["state"] as String) == "wave"
				and rd.attack_ships().size() == 2)
		for sv: Variant in ships:
			(sv as Ship).alive = false
		_tick(rd, t.raid_end_delay + 1.0)
		var r := (done[0] as Array)[1] as Dictionary if done.size() == 1 else {}
		_check("siege live (%d): resolved once, won, text from the faction name" % variant, done.size() == 1 and (r["win"] as bool) and (r["live"] as bool)
				and (r["text"] as String).begins_with(Factions.get_def("cranefolk").display_name + " siege repelled"), str(done))
		_check("siege live (%d): the timer runs again afterwards" % variant, rd.attack_phase == RaidDirector.AttackPhase.NONE and rd.current_attack().is_empty())
		var before := rd.time_left
		_tick(rd, 1.0)
		_check("siege live (%d): pirate clock ticks after it (%.1f -> %.1f)" % [variant, before, rd.time_left], rd.time_left < before)
		rd.queue_free()
		Teams.reset()
		await _clear()
	t.siege_gap_s = old_gap


func _test_steal_flag() -> void:
	var st := _body()
	var p := Ship.new()
	_holder.add_child(p)
	p.setup_ship(Blueprints.pirate(), 1)
	p.reset_physics_interpolation()
	var res: Array = []
	for steal: bool in [true, false]:
		var ai := PirateAI.new()
		_holder.add_child(ai)
		ai.ship = p
		ai.target = st
		ai.current = st
		ai.state = PirateAI.State.ATTACK
		ai.can_steal = steal
		ai._steal_step(1.0)
		res.append(ai._calm_t)
	_check("steal flag: a thief counts calm time, a faction ship (can_steal false) never starts closing in", (res[0] as float) == 1.0 and (res[1] as float) == 0.0, str(res))
	await _clear()


func _test_away_resolution() -> void:
	var t := Tuning.g()
	var old := [t.raid_warn_time_away, t.siege_gap_s]
	t.raid_warn_time_away = 5.0
	t.siege_gap_s = 5.0
	var fname := Factions.get_def("cranefolk").display_name
	for strong: bool in [true, false]:
		var st := _home()
		var home_root := Node3D.new()
		_holder.add_child(home_root)
		st.reparent(home_root)
		var events := WorldEvents.new()
		root.add_child(events)
		var notes: Array[String] = []
		events.notify.connect(func(text: String, _l: int, _a: String) -> void: notes.append(text))
		var home_seen := []
		events.home_raid_resolved.connect(func(r: Dictionary) -> void: home_seen.append(r))
		var rd := RaidDirector.new()
		rd.station = st
		root.add_child(rd)
		rd.first_time = 1000.0
		rd.time_left = 1000.0
		var keeper := HomeKeeper.new()
		keeper.events = events
		keeper.state = GameState.new_game(3)
		root.add_child(keeper)
		var n_turrets := (RaidSim.defence_of(st)["turrets"] as int)
		keeper.leave(home_root, st, rd)
		var done: Array = []
		rd.attack_resolved.connect(func(id: int, r: Dictionary) -> void: done.append([id, r]))
		var groups: Array = [{"class": "corvette", "count": 6, "hp": 5000.0, "dps": 400.0}] if strong \
				else [{"class": "corvette", "count": 1, "hp": 60.0, "dps": 1.0}]
		var force := {"corvette": 6 if strong else 1}
		_check("away siege (%s): queued" % ("strong" if strong else "weak"), rd.queue_attack(_attack(31, "cranefolk", force, groups)))
		_tick(rd, 8.0)
		var tag := "strong" if strong else "weak"
		_check("away siege (%s): resolved once, no pirate raid recorded" % tag, done.size() == 1 and home_seen.is_empty() and rd.attack_phase == RaidDirector.AttackPhase.NONE, str(done.size()))
		var r := (done[0] as Array)[1] as Dictionary if done.size() == 1 else {}
		var pend := keeper.pending()
		if strong:
			_check("away siege (strong): all turrets lost, repelled never, no block taken, the core is never taken",
					not (r["win"] as bool) and (r["turrets_lost"] as int) == n_turrets and (r["blocks_stolen"] as int) == 0 and not (r["core_lost"] as bool)
					and (pend["turrets_lost"] as int) == n_turrets and (pend["blocks_stolen"] as int) == 0 and not keeper.lost, "%s %s n=%d" % [str(r), str(pend), n_turrets])
			_check("away siege (strong): a storage tribute of sim_loot_frac, not theft", absf(st.amount(Economy.STEEL) - 400.0 * (1.0 - t.sim_loot_frac)) < 0.01
					and (r["loot_frac"] as float) == t.sim_loot_frac, str(st.amount(Economy.STEEL)))
			_check("away siege (strong): notification names the faction, the turrets and the storage share",
					notes.size() >= 1 and notes[-1] == "%s sieged your station: %d turrets lost, %d %% of the storage taken" % [fname, n_turrets, int(roundf(t.sim_loot_frac * 100.0))], str(notes))
			var cells_before := st.grid.count
			var size := Modules.footprint(Blocks.TURRET, 0).size()  # a turret goes as a whole
			var ap := keeper.arrive()
			var core := Theft.core_cell(st)
			_check("away siege (strong): arriving removes exactly the turret cells, no neighbour block (N5)",
					cells_before - st.grid.count == n_turrets * size, "%d cells before, %d after, %d turrets" % [cells_before, st.grid.count, n_turrets])
			_check("away siege (strong): arriving removes the lost turrets only, core and blocks stand",
					(ap["turrets_lost"] as int) == n_turrets and (ap["blocks_stolen"] as int) == 0 and not (ap["core_lost"] as bool)
					and st.grid.get_at(core.x, core.y, core.z) == Blocks.CORE, str(ap))
		else:
			_check("away siege (weak): repelled without loss or tribute", (r["win"] as bool) and (r["turrets_lost"] as int) == 0 and absf(st.amount(Economy.STEEL) - 400.0) < 0.01, str(r))
			_check("away siege (weak): 'repelled' notification", notes.size() == 1 and notes[0] == "%s siege repelled: 0 turrets lost" % fname, str(notes))
			keeper.arrive()
		for n: Node in [events, rd, keeper, home_root]:
			n.queue_free()
		await _clear()
	t.raid_warn_time_away = old[0]
	t.siege_gap_s = old[1]


func _test_leave_in_siege() -> void:
	var t := Tuning.g()
	var old_gap := t.siege_gap_s
	t.siege_gap_s = 5.0
	var st := _home()
	var home_root := Node3D.new()
	_holder.add_child(home_root)
	st.reparent(home_root)
	var events := WorldEvents.new()
	root.add_child(events)
	var rd := RaidDirector.new()
	rd.station = st
	rd.world = home_root
	root.add_child(rd)
	rd.first_time = 1000.0
	rd.time_left = 1000.0
	rd.warn_time = 0.3
	var done: Array = []
	rd.attack_resolved.connect(func(id: int, r: Dictionary) -> void: done.append([id, r]))
	var spawned: Array = []
	rd.attack_spawned.connect(func(_a: Dictionary, ships: Array[Ship]) -> void: spawned.append(ships))
	var at := _attack(41, "cranefolk", {"corvette": 2})
	at["groups"] = [{"class": "corvette", "count": 2, "hp": 60.0, "dps": 1.0}]
	rd.queue_attack(at)
	_tick(rd, 1.2)
	_check("leave in siege: the siege ships are on the field", spawned.size() == 1 and rd.attack_ships().size() == 2 and rd.attack_phase == RaidDirector.AttackPhase.WAVE)
	var keeper := HomeKeeper.new()
	keeper.events = events
	root.add_child(keeper)
	keeper.leave(home_root, st, rd)
	await physics_frame
	_check("leave in siege: the ships are gone and the siege resolved exactly once", rd.attack_ships().is_empty() and done.size() == 1
			and rd.attack_phase == RaidDirector.AttackPhase.NONE and (keeper.pending().get("raids", 0) as int) == 1, "%d resolved" % done.size())
	_tick(rd, 3.0)
	keeper.leave(home_root, st, rd)
	_check("leave in siege: nothing resolves twice", done.size() == 1 and (keeper.pending().get("raids", 0) as int) == 1)
	keeper.arrive()
	for n: Node in [events, rd, keeper, home_root]:
		n.queue_free()
	t.siege_gap_s = old_gap
	await _clear()


func _test_save() -> void:
	var t := Tuning.g()
	var old_gap := t.siege_gap_s
	t.siege_gap_s = 5.0
	var st := _home()
	var rd := _director(st, false)
	rd.first_time = 500.0
	rd.time_left = 321.0
	rd.warn_time = 40.0
	var a := _attack(11, "cranefolk", {"corvette": 2, "frigate": 1})
	var b := _attack(12, "salvagers", {"corvette": 3})
	b["spawn_from"] = Vector3(1.5, 2.0, -3.25)
	b["seed"] = 77
	rd.queue_attack(a)
	_tick(rd, 1.0)
	rd.queue_attack(b)
	var sg := SaveGame.new()
	sg.station = st
	sg.raid = rd
	var snap := sg._home_snapshot()
	var raid_d := snap["raid"] as Dictionary
	_check("save: the running and the queued siege are in the home snapshot, the pirate clock is as it was",
			(raid_d["attacks"] as Array).size() == 2 and (raid_d["phase"] as int) == RaidDirector.Phase.CALM and absf((raid_d["time_left"] as float) - 321.0) < 0.001
			and (raid_d["raid_index"] as int) == 0, str(raid_d.keys()))
	var parsed := JSON.parse_string(JSON.stringify(raid_d)) as Dictionary
	var rd2 := _director(st, false)
	rd2.first_time = 500.0
	SaveGame.apply_raid(rd2, {"raid": parsed})
	var q := rd2.queued_attacks()
	var ok: bool = q.size() == 2 and (q[0]["event"] as int) == 11 and (q[1]["event"] as int) == 12 and typeof(q[0]["event"]) == TYPE_INT
	ok = ok and (q[1]["spawn_from"] as Vector3) == Vector3(1.5, 2.0, -3.25) and (q[1]["seed"] as int) == 77 and typeof(q[1]["seed"]) == TYPE_INT
	ok = ok and ((q[0]["force"] as Dictionary)["frigate"] as int) == 1 and typeof((q[0]["force"] as Dictionary)["frigate"]) == TYPE_INT
	ok = ok and typeof(((q[1]["groups"] as Array)[0] as Dictionary)["count"]) == TYPE_INT and str(q[1]["faction"]) == "salvagers"
	_check("save: after JSON and apply_raid both sieges are queued again with int and Vector3 fields restored", ok, str(q))
	_tick(rd2, 1.0)
	_check("save: the loaded director starts the first one again (a running siege warns anew)", rd2.attack_phase == RaidDirector.AttackPhase.WARNING
			and (rd2.current_attack()["event"] as int) == 11 and rd2.queued_attacks().size() == 1)
	_check("save: a snapshot without sieges has no \"attacks\" key (old saves stay the same)", not (_clean_snapshot(st).get("raid") as Dictionary).has("attacks"))
	sg.free()
	for n: Node in [rd, rd2]:
		n.queue_free()
	t.siege_gap_s = old_gap
	await _clear()


func _clean_snapshot(st: Station) -> Dictionary:
	var rd := _director(st, false)
	var sg := SaveGame.new()
	sg.station = st
	sg.raid = rd
	var snap := sg._home_snapshot()
	sg.free()
	rd.queue_free()
	return snap
