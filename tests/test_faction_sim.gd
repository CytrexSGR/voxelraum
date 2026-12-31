extends SceneTree
## Faction simulation F1 (docs/plan-faction-sim.md, "F1 Faction simulation core"): the pure model without nodes.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --path . --script tests/test_faction_sim.gd

const TimingCalib := preload("res://tests/timing_calib.gd")
var _failed := 0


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
	_test_determinism()
	_test_core_never_flips()
	_test_min_systems()
	_test_flip_protection()
	_test_pirates_own_nests()
	_test_pair_rules()
	_test_reachability()
	_test_game_context_matches_bench()
	_test_truce_after_weariness()
	_test_expansion()
	_test_economy()
	_test_siege_rules()
	_test_home_bench()
	_test_note_home_raid()
	_test_hand_over()
	_test_garrison_wiped_but_held()
	_test_tick_time()
	_test_econ_coupling()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers ------------------------------------------------------------------------------------

func _sim(seed_value: int) -> FactionSim:
	return FactionSim.fresh(Galaxy.generate(seed_value, Factions.all()), Factions.all())


func _ctx(external := false, rep := {}, player_system := -1) -> Dictionary:
	return {"home_defence": {"turrets": 5, "turret_cells": [] as Array[Vector3i], "unprotected_share": 1.0, "turret_eq": 5.0,
		"turret_eq_each": 1.0, "shield": 0.0}, "home_external": external, "player_system": player_system,
		"rep": rep, "pirate_level": 0}


## Ticks until world time `until`; returns every happening.
func _run_to(sim: FactionSim, until: float, ctx: Dictionary) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	while sim.t + Tuning.g().sim_tick_s <= until + 0.001:
		out.append_array(sim.tick(ctx))
	return out


func _roundtrip(sim: FactionSim) -> FactionSim:
	var back: Variant = JSON.parse_string(JSON.stringify(sim.to_dict()))
	var r := FactionSim.from_dict(back as Dictionary)
	var g := Galaxy.generate(sim.galaxy.seed, Factions.all())  # own galaxy: the original keeps flipping owners in its own
	for i in g.systems.size():
		g.systems[i].faction = sim.galaxy.systems[i].faction
	r.bind(g)
	return r


func _first_noncore_of(sim: FactionSim, faction_id: String) -> int:
	for sid in sim.owned_ids(faction_id):
		if not SimTerritory.is_core(sim, sid):
			return sid
	return -1


## A finished live result in which the attackers won (RaidSim: "win" means the defence won).
func _attacker_wins() -> Dictionary:
	return {"win": false, "turrets_lost": 2, "pirates_left": 2, "core_lost": false, "shield_left": 0.0, "seconds": 60.0,
		"loot_frac": 0.2, "blocks_stolen": 0, "attackers_left": {"raider": 2}, "defenders_left": {}, "turrets_left": 0}


func _defender_wins() -> Dictionary:
	return {"win": true, "turrets_lost": 0, "pirates_left": 0, "core_lost": false, "shield_left": 0.0, "seconds": 60.0,
		"loot_frac": 0.0, "blocks_stolen": 0, "attackers_left": {"raider": 0}, "turrets_left": 3}


# --- tests --------------------------------------------------------------------------------------

func _test_determinism() -> void:
	var a := _sim(1)
	var b := _sim(1)
	var ha := _run_to(a, 7200.0, _ctx(false, {"cranefolk": -60}))
	var hb := _run_to(b, 7200.0, _ctx(false, {"cranefolk": -60}))
	_check("same seed and ctx: identical happenings after 2 h", JSON.stringify(ha) == JSON.stringify(hb),
		"%d vs %d happenings" % [ha.size(), hb.size()])
	_check("same seed and ctx: identical fingerprint after 2 h", a.fingerprint() == b.fingerprint())
	_check("2 h of simulation happened", ha.size() > 5 and a.tick_no == 720, "%d happenings, tick %d" % [ha.size(), a.tick_no])
	var c := _sim(2)
	_run_to(c, 7200.0, _ctx())
	_check("another galaxy ends elsewhere", c.fingerprint() != a.fingerprint())
	var r := _roundtrip(a)
	_check("a JSON round trip keeps the fingerprint mid-run", r.fingerprint() == a.fingerprint())
	_run_to(a, 10800.0, _ctx(false, {"cranefolk": -60}))
	_run_to(r, 10800.0, _ctx(false, {"cranefolk": -60}))
	_check("the restored sim continues exactly like the original", r.fingerprint() == a.fingerprint())


func _test_core_never_flips() -> void:
	var sim := _sim(1)
	var core := sim.galaxy.core_of("cranefolk")
	var ok := true
	var why := ""
	for i in 10:
		var e := sim.force_event(SimEvent.Kind.BORDER_ATTACK, core, "salvagers", 0.0)
		sim.finish(e.id, sim.t, _attacker_wins())
		if sim.owner(core) != "cranefolk" or sim.record(core).control < 1.0:
			ok = false
			why += " round %d owner %s control %.1f;" % [i, sim.owner(core), sim.record(core).control]
	_check("a core never flips under 10 forced won attacks", ok, why)
	_check("its control floors at 1", is_equal_approx(sim.record(core).control, 1.0), str(sim.record(core).control))
	var home := sim.galaxy.home_id
	var e2 := sim.force_event(SimEvent.Kind.BORDER_ATTACK, home, "salvagers", 0.0)
	_check("the player's home is never captured", sim.owner(home) == "" and e2 != null)


func _test_min_systems() -> void:
	var sim := _sim(1)
	var keep := _first_noncore_of(sim, "cranefolk")
	var core := sim.galaxy.core_of("cranefolk")
	for sid: int in sim.owned_ids("cranefolk").duplicate():
		if sid != keep and sid != core:
			sim.galaxy.systems[sid].faction = ""
	sim.on_ownership_changed()
	var ok := sim.owned_ids("cranefolk").size() == 2
	for i in 10:
		var e := sim.force_event(SimEvent.Kind.BORDER_ATTACK, keep, "salvagers", 0.0)
		sim.finish(e.id, sim.t, _attacker_wins())
	_check("a faction with two systems keeps both", ok and sim.owner(keep) == "cranefolk" and sim.owned_ids("cranefolk").size() == 2,
		"owner %s count %d" % [sim.owner(keep), sim.owned_ids("cranefolk").size()])


func _test_flip_protection() -> void:
	var sim := _sim(1)
	var target := _first_noncore_of(sim, "cranefolk")
	var flips := 0
	for i in 8:
		var e := sim.force_event(SimEvent.Kind.BORDER_ATTACK, target, "salvagers", 0.0)
		var hap := sim.finish(e.id, sim.t, _attacker_wins())
		for h in hap:
			if h["type"] == "flip":
				flips += 1
		if flips > 0:
			break
	_check("repeated won attacks flip a non-core system", flips == 1 and sim.owner(target) == "salvagers", "flips %d owner %s" % [flips, sim.owner(target)])
	var flipped_at := sim.record(target).flipped_at
	# Win again at once: protected, so it stays and floors at 1.
	for i in 5:
		var e := sim.force_event(SimEvent.Kind.BORDER_ATTACK, target, "cranefolk", 0.0)
		sim.finish(e.id, sim.t, _attacker_wins())
	_check("a flipped system does not flip back inside flip_protect_h", sim.owner(target) == "salvagers" and sim.record(target).flips == 1,
		"owner %s flips %d" % [sim.owner(target), sim.record(target).flips])
	_check("and the planner leaves it alone", not SimPlanner.target_free(sim, target))
	var until := flipped_at + Tuning.g().flip_protect_h * 3600.0
	var bad := ""
	var forced_until := sim.event_seq
	_run_to(sim, sim.t + 3000.0, _ctx())
	for e in sim.events:
		if e.target == target and e.t_start < until - 0.001:
			bad += " event %d start %.0f;" % [e.id, e.t_start]
	for l in sim.log:
		if (l["target"] as int) == target and (l["t"] as float) < until - 0.001 and (l["cancelled"] as String) == "" and (l["id"] as int) > forced_until:
			bad += " log %d;" % (l["id"] as int)
	_check("no event hits it before protection ends (a retake waits)", bad == "", bad)


func _test_pirates_own_nests() -> void:
	var sim := _sim(3)
	var nests: Array[int] = []
	for s in sim.galaxy.systems:
		if s.faction == "pirates":
			nests.append(s.id)
	_run_to(sim, 3.0 * 3600.0, _ctx(false, {"cranefolk": -60}))
	var ok := true
	var count := 0
	for s in sim.galaxy.systems:
		if s.faction == "pirates":
			count += 1
			if s.type != SystemInfo.Type.PIRATE_NEST or not nests.has(s.id):
				ok = false
	_check("pirates own only their nests, all of them, after 3 h", ok and count == nests.size(), "%d of %d" % [count, nests.size()])
	var raids := (sim.stats["events"] as Dictionary).get(SimEvent.Kind.PIRATE_RAID, 0) as int
	_check("nests raided in 3 h", raids >= 3, str(raids))


func _test_pair_rules() -> void:
	var sim := _sim(1)
	var bad := ""
	var truce_seen := false
	var wars_ok := true
	var ctx := _ctx()
	for i in 1500:
		sim.tick(ctx)
		for e in sim.events:
			var pair := e.kind == SimEvent.Kind.BORDER_ATTACK or e.kind == SimEvent.Kind.COUNTER
			if pair and (e.phase == SimEvent.Phase.ACTIVE or e.phase == SimEvent.Phase.LIVE) and absf(e.t_start - sim.t) < 0.001 \
					and not sim.at_war(e.attacker, e.defender):
				bad += " event %d (%s vs %s) state %d;" % [e.id, e.attacker, e.defender, sim.rel_state(e.attacker, e.defender)]
			if pair and (e.phase == SimEvent.Phase.PLANNED or e.phase == SimEvent.Phase.WARNED) \
					and sim.rel_state(e.attacker, e.defender) == FactionSim.Rel.TRUCE:
				bad += " truce event %d;" % e.id
		for w in sim.wars():
			if not sim.contacts.has(FactionSim.pair_key(w["a"] as String, w["b"] as String)):
				wars_ok = false
		for k: Variant in sim.relations:
			if (((sim.relations[k] as Dictionary)["state"] as int) == FactionSim.Rel.TRUCE):
				truce_seen = true
	_check("no attack starts or waits between a pair in PEACE or TRUCE", bad == "", bad)
	_check("a war needs contact", wars_ok)
	print("pair rules: truce seen ", truce_seen, ", border attacks ", (sim.stats["events"] as Dictionary).get(SimEvent.Kind.BORDER_ATTACK, 0))
	# A pair without contact never goes to war, whatever its value.
	var s7 := _sim(1)
	var key := FactionSim.pair_key("cranefolk", "shipwrights")
	var no_contact := not s7.contacts.has(key)
	(s7.relations[key] as Dictionary)["value"] = -100.0
	(s7.relations[key] as Dictionary)["state"] = FactionSim.Rel.PEACE
	var tu := Tuning.g()
	var keep := [tu.rel_relax_k]
	tu.rel_relax_k = 0.0
	_run_to(s7, 600.0, _ctx())
	tu.rel_relax_k = keep[0] as float
	_check("a pair at -100 without contact stays at peace", not no_contact or s7.rel_state("cranefolk", "shipwrights") == FactionSim.Rel.PEACE)
	_check("lumen is never at war with a builder", not sim.at_war("lumen", "cranefolk") and not sim.at_war("lumen", "shipwrights"))


func _test_reachability() -> void:
	var tu := Tuning.g()
	var closed_ok := true
	var why := ""
	var run_ok := true
	var why2 := ""
	var cut_log := ""
	var incident := tu.incident_per_h
	var truce_chance := tu.truce_chance_per_h
	tu.incident_per_h = 0.0
	tu.truce_chance_per_h = 0.0
	for seed_value in range(1, 9):
		var sim := _sim(seed_value)
		for f: String in ["shipwrights", "cranefolk", "salvagers"]:
			var best := INF
			var best_t := INF
			for k: Variant in sim.contacts:
				var ab := (k as String).split("|")
				if ab[0] != f and ab[1] != f:
					continue
				var start := sim._start_value(ab[0], ab[1])
				var p := sim.pair_pressure(k as String)
				best = minf(best, FactionSim.hours_to_war(start, start, p))
				best_t = minf(best_t, FactionSim.hours_to_war(start, tu.truce_rel, p))
			if best > tu.war_reach_h or best_t > tu.war_reach_h:
				closed_ok = false
				why += " seed %d %s %.1f/%.1f h;" % [seed_value, f, best, best_t]
		# 12 h without incidents: a war starts, and after a truce a second one.
		var wars_started := 0
		var in_war := {}
		# A flip moves the geography (seed 6: cranefolk take salvager systems, salvagers|shipwrights loses its contact and
		# the shipwrights only touch cranefolk, a pair that never drifts into war). Decision 1a is about the geography at
		# the start, so a faction that is in no war counts as met when a flip happened and the bench reachability rule no
		# longer holds for it on the final map (it is printed, not skipped silently).
		var flips := 0
		var ctx := _ctx()
		var end := 12.0 * 3600.0
		while sim.t + 10.0 <= end:
			for h in sim.tick(ctx):
				if h["type"] == "war":
					wars_started += 1
					in_war[h["attacker"]] = true
					in_war[h["defender"]] = true
				elif h["type"] == "flip":
					flips += 1
		if wars_started < 1:
			run_ok = false
			why2 += " seed %d no war;" % seed_value
		var final_reach := (SimBench.reachability(sim)["factions"] as Dictionary)
		for f: String in ["shipwrights", "cranefolk", "salvagers"]:
			if in_war.has(f):
				continue
			var still_reachable := ((final_reach.get(f, {}) as Dictionary).get("ok", false) as bool)
			if flips > 0 and not still_reachable:
				cut_log += " seed %d %s (%d flips);" % [seed_value, f, flips]
			else:
				run_ok = false
				why2 += " seed %d %s in no war;" % [seed_value, f]
	tu.incident_per_h = incident
	tu.truce_chance_per_h = truce_chance
	print("reachability run: factions in no war whose reachability a flip removed (exempt):", cut_log if cut_log != "" else " none")
	_check("reachability closed form: every faction reaches war_at within war_reach_h from start and from truce_rel (seeds 1-8)", closed_ok, why)
	_check("reachability run: 12 h without incidents puts every faction into a war on every seed", run_ok, why2)


## N5: the playtest saw no ownership flip in 12 h of `debug_advance` on seed 1 while the bench reports flips in its windows.
## The two run the same `FactionSim.advance`; only the ctx differs (game: home raids external, the player at home with a
## standing; bench: player away, home raids modelled). The flips must not depend on that ctx.
func _test_game_context_matches_bench() -> void:
	var same := true
	var why := ""
	var total := 0
	for seed_value: int in [1, 3]:
		var flips: Array[String] = []
		for game: bool in [false, true]:
			var sim := _sim(seed_value)
			var rep := {"cranefolk": 0, "salvagers": 0, "shipwrights": 0, "lumen": 0}
			var ctx := _ctx(game, rep, sim.galaxy.home_id if game else -1)
			var list := ""
			var now := 0.0
			while now < 14.0 * 3600.0:
				now += 600.0
				for h in sim.advance(now, ctx):
					if h["type"] == "flip":
						list += "%d@%.0f " % [h["system"], sim.t]
			flips.append(list)
		total += flips[0].split(" ", false).size()
		if flips[0] != flips[1]:
			same = false
			why += " seed %d bench [%s] game [%s];" % [seed_value, flips[0], flips[1]]
	_check("flips in 14 h are the same under the bench ctx and the game ctx (seeds 1, 3)", same and total > 0, "%d flips;%s" % [total, why])


func _test_truce_after_weariness() -> void:
	var tu := Tuning.g()
	var chance := tu.truce_chance_per_h
	tu.truce_chance_per_h = 0.0
	var sim := _sim(1)
	var key := FactionSim.pair_key("cranefolk", "salvagers")
	var r := sim.relations[key] as Dictionary
	r["state"] = FactionSim.Rel.WAR
	r["value"] = -80.0
	r["since"] = 0.0
	r["power0"] = {"cranefolk": 40.0, "salvagers": 40.0}
	sim.t = tu.war_min_h * 3600.0 + 100.0
	var ctx := _ctx()
	sim.tick(ctx)
	_check("a war without losses stays a war after war_min_h", sim.at_war("cranefolk", "salvagers"))
	(sim.faction_state("salvagers") as FactionState).war_losses["cranefolk"] = 0.5 * 40.0
	var hap := sim.tick(ctx)
	var truce := false
	for h in hap:
		if h["type"] == "truce":
			truce = true
	_check("one side's losses of war_weariness end the war in a truce", truce and sim.rel_state("cranefolk", "salvagers") == FactionSim.Rel.TRUCE
		and is_equal_approx(sim.relations[key]["value"] as float, tu.truce_rel))
	var early := _sim(1)
	var r2 := early.relations[key] as Dictionary
	r2["state"] = FactionSim.Rel.WAR
	r2["since"] = 0.0
	r2["power0"] = {"cranefolk": 40.0, "salvagers": 40.0}
	early.t = 600.0
	(early.faction_state("salvagers") as FactionState).war_losses["cranefolk"] = 40.0
	early.tick(ctx)
	_check("no truce before war_min_h", early.at_war("cranefolk", "salvagers"))
	sim.t += tu.truce_h * 3600.0
	sim.tick(ctx)
	_check("the truce ends in peace after truce_h", sim.rel_state("cranefolk", "salvagers") == FactionSim.Rel.PEACE)
	tu.truce_chance_per_h = chance


func _test_expansion() -> void:
	var tu := Tuning.g()
	var rate := tu.expand_per_h
	# S13 sync: with `faction_balance_v2` on (default since S13) a `v2_expand_per_h` above 0 replaces `expand_per_h` as the chance per hour; the arm fbal ships 0.05,
	# which would ignore the boost below. The knob is 0 here so that this case boosts `expand_per_h` as it always did (the v2 rate has its own cases in test_faction_balance).
	var v2_rate := tu.v2_expand_per_h
	tu.v2_expand_per_h = 0.0
	tu.expand_per_h = 20.0
	var sim := _sim(1)
	var ctx := _ctx()
	var before := {}
	for s in sim.galaxy.systems:
		before[s.id] = s.faction
	_run_to(sim, 4.0 * 3600.0, ctx)
	tu.expand_per_h = rate
	tu.v2_expand_per_h = v2_rate
	var n := 0
	var ok := true
	var why := ""
	for l in sim.log:
		if (l["kind"] as int) == SimEvent.Kind.EXPAND and (l["attacker_won"] as bool):
			n += 1
			var tgt := l["target"] as int
			if before[tgt] != "" or sim.record(tgt).prev_owner != "" and sim.record(tgt).flips == 1:
				ok = false
				why += " %d was %s;" % [tgt, before[tgt]]
	_check("expansion happens (boosted)", n >= 1, str(n))
	_check("expansion only takes independent systems", ok, why)
	var pirates_ok := true
	for s in sim.galaxy.systems:
		if s.faction == "pirates" and s.type != SystemInfo.Type.PIRATE_NEST:
			pirates_ok = false
		if s.type == SystemInfo.Type.HOME and s.faction != "":
			pirates_ok = false
	_check("no nest or home was claimed", pirates_ok)


func _test_economy() -> void:
	var tu := Tuning.g()
	var sim := _sim(1)
	var ctx := _ctx()
	var ok := true
	var why := ""
	for i in 600:
		sim.tick(ctx)
		for f in sim.faction_ids():
			var st := sim.faction_state(f)
			if st.resources < -0.0001 or st.resources > tu.res_cap + 0.0001:
				ok = false
				why += " %s %.1f t%d;" % [f, st.resources, sim.tick_no]
	_check("economy: resources stay inside 0..res_cap for 100 min", ok, why)
	(sim.faction_state("shipwrights") as FactionState).resources = 1.0e9
	sim.tick(ctx)
	var rich := (sim.faction_state("shipwrights") as FactionState).resources
	_check("economy: a huge balance is clamped to res_cap (less at most one ship bought)", rich <= tu.res_cap + 0.0001 and rich > tu.res_cap - 500.0, str(rich))
	# No income at all: the pool is scrapped, never below 0.
	var poor := _sim(1)
	for s in poor.galaxy.systems:
		if s.faction == "salvagers":
			s.faction = ""
	poor.on_ownership_changed()
	var sal := poor.faction_state("salvagers")
	sal.resources = 0.0
	var p0 := sal.power()
	for i in 360:
		poor.tick(ctx)
	_check("economy: without income resources stay >= 0 and the fleet shrinks", sal.resources >= 0.0 and sal.power() < p0,
		"%.1f -> %.1f res %.1f" % [p0, sal.power(), sal.resources])
	# fleet_cap
	var d := Factions.get_def("cranefolk")
	var cap := d.fleet_cap
	var sim2 := _sim(1)
	var st := sim2.faction_state("cranefolk")
	d.fleet_cap = st.power() + 3.0
	st.resources = tu.res_cap
	var peak := 0.0
	for i in 720:
		sim2.tick(ctx)
		st.resources = tu.res_cap
		peak = maxf(peak, st.power())
	var cap_now := d.fleet_cap
	d.fleet_cap = cap
	_check("build stops at fleet_cap", peak <= cap_now + 0.0001 and peak > st.start_power, "peak %.2f cap %.2f start %.2f" % [peak, cap_now, st.start_power])
	var sim3 := _sim(1)
	var st3 := sim3.faction_state("shipwrights")
	st3.resources = tu.res_cap
	var n0 := 0.0
	for k: Variant in st3.fleet:
		n0 += st3.fleet[k] as float
	_run_to(sim3, 1800.0, ctx)
	var n1 := 0.0
	for k: Variant in st3.fleet:
		n1 += st3.fleet[k] as float
	print("economy: shipwrights ships ", n0, " -> ", n1, " power ", st3.power(), " res ", st3.resources)


func _test_siege_rules() -> void:
	var sim := _sim(1)
	_run_to(sim, 3.0 * 3600.0, _ctx(false, {}))
	var none := ((sim.stats["events"] as Dictionary).get(SimEvent.Kind.HOME_SIEGE, 0) as int) == 0
	_check("no siege without a hostile standing", none)
	var sim2 := _sim(1)
	var rep := {"cranefolk": -60, "salvagers": -10, "shipwrights": 0}
	var ctx := _ctx(false, rep)
	var seen: Array[SimEvent] = []
	var ids := {}
	var until := 3.0 * 3600.0
	while sim2.t + 10.0 <= until:
		sim2.tick(ctx)
		for e in sim2.events:
			if e.kind == SimEvent.Kind.HOME_SIEGE and not ids.has(e.id):
				ids[e.id] = true
				seen.append(e)
	var ok := not seen.is_empty()
	var why := ""
	var times: Array[float] = []
	for e in seen:
		var reach := sim2.bfs_from([sim2.galaxy.home_id] as Array[int], Tuning.g().siege_hops)
		var dist := (reach["dist"] as PackedInt32Array)[e.from_system]
		if e.attacker != "cranefolk" or dist < 1 or dist > Tuning.g().siege_hops:
			ok = false
			why += " %s from %d dist %d;" % [e.attacker, e.from_system, dist]
		times.append(e.t_plan)
	_check("sieges come only from a HOSTILE faction within siege_hops of home", ok, why + " seen " + str(seen.size()))
	var gap_ok := true
	for i in range(1, times.size()):
		if times[i] - times[i - 1] < Tuning.g().siege_interval_s - 0.001:
			gap_ok = false
	_check("at most one siege per siege_interval_s per faction", gap_ok, str(times))
	var core_ok := true
	for l in sim2.log:
		if (l["kind"] as int) == SimEvent.Kind.HOME_SIEGE and sim2.stats["home_siege"]["core_lost"] as int > 0:
			core_ok = false
	_check("a siege never costs the core", core_ok)


## Ticks to `until` and returns the HOME_RAID events that finished, in order (the log keeps only 64 entries).
func _raids_until(sim: FactionSim, until: float, ctx: Dictionary) -> Array[SimEvent]:
	var seen: Dictionary = {}
	var done: Array[SimEvent] = []
	while sim.t + Tuning.g().sim_tick_s <= until + 0.001:
		sim.tick(ctx)
		for e in sim.events:
			if e.kind == SimEvent.Kind.HOME_RAID and not seen.has(e.id):
				seen[e.id] = e
		for k: Variant in seen.keys():
			var e := seen[k] as SimEvent
			if e.phase == SimEvent.Phase.DONE:
				done.append(e)
				seen.erase(k)
	return done


func _test_home_bench() -> void:
	var tu := Tuning.g()
	var sim := _sim(1)
	var ctx := _ctx(false)
	var raids := _raids_until(sim, 3600.0, ctx)
	var expected := int((3600.0 - (tu.raid_first_time + tu.raid_warn_time)) / (tu.raid_interval + tu.raid_warn_time)) + 1
	_check("bench home raids per hour equal RaidDirector's away cadence", raids.size() == expected, "%d want %d" % [raids.size(), expected])
	var same := true
	var why := ""
	var held_ref := 0
	for i in raids.size():
		var ref := RaidSim.resolve(ctx["home_defence"] as Dictionary, RaidDirector.wave_size(i), 0)
		if (ref["win"] as bool):
			held_ref += 1
		if (raids[i].result["attacker_won"] as bool) == (ref["win"] as bool) or (raids[i].result["turrets_lost"] as int) != (ref["turrets_lost"] as int):
			same = false
			why += " raid %d;" % i
	_check("bench home raid outcomes equal RaidSim.resolve", same, why)
	var h := sim.stats["home"] as Dictionary
	_check("home stats count the raids", (h["attacks"] as int) == raids.size() and (h["held"] as int) == held_ref, str(h))
	var starts_ok := true
	var late := ""
	for i in raids.size():
		var want := tu.raid_first_time + tu.raid_warn_time + float(i) * (tu.raid_interval + tu.raid_warn_time)
		var got := raids[i].t_end
		if got < want - 0.001 or got > want + tu.sim_tick_s + 0.001:
			starts_ok = false
			late += " %d: %.0f want %.0f;" % [i, got, want]
	_check("each raid resolves on its slot (265 s, then every 205 s)", starts_ok, late)
	_check("home raids never draw from the pirates' pool", sim.faction_state("pirates").committed >= 0.0)
	# Siege pause.
	var s2 := _sim(1)
	var early := _raids_until(s2, 1000.0, ctx)
	var siege := s2.force_event(SimEvent.Kind.HOME_SIEGE, s2.galaxy.home_id, "cranefolk", 300.0)
	var raids2 := _raids_until(s2, 3600.0, ctx)
	raids2.append_array(early)
	var siege_s := siege.t_end - siege.t_warn
	var calm := 3600.0 - siege_s
	var want2 := int((calm - (tu.raid_first_time + tu.raid_warn_time)) / (tu.raid_interval + tu.raid_warn_time)) + 1
	var before := 0
	for e in raids2:
		if e.t_end <= 1000.0:
			before += 1
	print("siege pause: siege ", siege_s, " s, raids ", raids2.size(), " calm ", calm, " s, expected ", want2, " (", before, " before it)")
	_check("the siege pause leaves the raids per hour of calm time unchanged", siege_s > 0.0 and absi(raids2.size() - want2) <= 1,
		"%d vs %d" % [raids2.size(), want2])
	_check("the siege was recorded as home attack", (s2.stats["home_siege"] as Dictionary)["attacks"] as int == 1)


func _test_note_home_raid() -> void:
	var probe := _sim(1)
	_run_to(probe, 600.0, _ctx(true))
	probe.note_home_raid(0, 1, "warn", {})
	var ticked: Array[Dictionary] = []
	for i in 3:
		ticked.append_array(probe.tick(_ctx(true)))
	var ended_by_sim := false
	for h in ticked:
		if h["type"] == "end" and (h["text"] as String).contains("Pirates"):
			ended_by_sim = true
	_check("a noted raid is not resolved by the sim's own ticks", not ended_by_sim and (probe.stats["home"] as Dictionary)["attacks"] as int == 0,
		str(probe.stats["home"]))
	probe.note_home_raid(0, 1, "live", {})
	for i in 2:
		probe.tick(_ctx(true))
	probe.note_home_raid(0, 1, "cleared", {})
	_check("a noted raid ticked in between is counted once", (probe.stats["home"] as Dictionary)["attacks"] as int == 1, str(probe.stats["home"]))
	var sim := _sim(1)
	_run_to(sim, 600.0, _ctx(true))
	var before := {"f": JSON.stringify(sim.to_dict()["factions"]), "r": JSON.stringify(sim.to_dict()["records"]),
		"rel": JSON.stringify(sim.to_dict()["relations"])}
	sim.note_home_raid(0, 1, "warn", {})
	sim.note_home_raid(0, 1, "live", {})
	var open_n := 0
	for e in sim.events:
		if e.kind == SimEvent.Kind.HOME_RAID:
			open_n += 1
	sim.note_home_raid(0, 1, "cleared", {})
	sim.note_home_raid(1, 2, "warn", {})
	sim.note_home_raid(1, 2, "lost", {})
	sim.note_home_raid(2, 2, "warn", {})
	sim.note_home_raid(2, 2, "away", {"win": true, "core_lost": false})
	var after := {"f": JSON.stringify(sim.to_dict()["factions"]), "r": JSON.stringify(sim.to_dict()["records"]),
		"rel": JSON.stringify(sim.to_dict()["relations"])}
	_check("note_home_raid only records (pools, records, relations unchanged)", before == after)
	_check("an open raid is one event", open_n == 1, str(open_n))
	var h := sim.stats["home"] as Dictionary
	_check("noted raids are counted: 3 attacks, 2 held, 1 core lost", (h["attacks"] as int) == 3 and (h["held"] as int) == 2
		and (h["core_lost"] as int) == 1, str(h))
	var open_left := 0
	for e in sim.events:
		if e.kind == SimEvent.Kind.HOME_RAID:
			open_left += 1
	_check("finished home raids leave the open list", open_left == 0 and sim.home_raid_index == 3, "%d idx %d" % [open_left, sim.home_raid_index])
	var hap_a := sim.tick(_ctx(true))
	var raids_planned := 0
	for l in sim.log:
		if (l["kind"] as int) == SimEvent.Kind.HOME_RAID:
			raids_planned += 1
	_check("with home_external the sim plans no home raid of its own", raids_planned == 3 and hap_a.size() >= 0)


## A live fight the defence held on its turrets alone: the garrison ships that all died are lost to the owner's fleet.
func _test_garrison_wiped_but_held() -> void:
	var sim := _sim(1)
	_run_to(sim, 600.0, _ctx())
	var target := _first_noncore_of(sim, "cranefolk")
	var e := sim.force_event(SimEvent.Kind.BORDER_ATTACK, target, "salvagers", 20.0)
	var gf := sim.garrison_force(target)
	_check("wiped garrison: the system has a garrison", not gf.is_empty(), str(gf))
	var fleet := sim.faction_state("cranefolk").fleet
	var before := fleet.duplicate()
	var res := _defender_wins()
	res["defenders_left"] = {}
	sim.finish(e.id, sim.t, res)
	var ok := true
	for c: Variant in gf:
		var want := (before[c] as float) - minf(gf[c] as float, before[c] as float)
		ok = ok and is_equal_approx(fleet[c] as float, want)
	_check("wiped garrison: its ships leave the fleet though the defence held", ok, "%s -> %s, garrison %s" % [str(before), str(fleet), str(gf)])


func _test_hand_over() -> void:
	var ctx := _ctx()
	var a := _sim(1)
	var b := _sim(1)
	var target := _first_noncore_of(a, "cranefolk")
	var ea := a.force_event(SimEvent.Kind.BORDER_ATTACK, target, "salvagers", 20.0)
	var eb := b.force_event(SimEvent.Kind.BORDER_ATTACK, target, "salvagers", 20.0)
	for i in 2:
		a.tick(ctx)
		b.tick(ctx)
	_check("the event is off-screen ACTIVE after its lead", ea.phase == SimEvent.Phase.ACTIVE and eb.phase == SimEvent.Phase.ACTIVE,
		"phase %d" % ea.phase)
	var surv := b.go_live(eb.id, b.t)
	var total_in := 0
	for c: Variant in eb.force:
		total_in += eb.force[c] as int
	var total_out := 0
	for c: Variant in surv.get("attackers", {}) as Dictionary:
		total_out += (surv["attackers"] as Dictionary)[c] as int
	_check("hand over: LIVE, survivors never exceed what went in", eb.phase == SimEvent.Phase.LIVE and total_out <= total_in,
		"%d out of %d" % [total_out, total_in])
	b.back_offscreen(eb.id, b.t, surv)
	_check("hand back: ACTIVE again", eb.phase == SimEvent.Phase.ACTIVE)
	for i in 8:
		a.tick(ctx)
		b.tick(ctx)
	_check("round trip with the same survivors: identical result to an uninterrupted battle", a.fingerprint() == b.fingerprint()
		and a.event(ea.id) == null and b.event(eb.id) == null, "%d vs %d" % [a.fingerprint(), b.fingerprint()])
	# A player in the target system: the event goes LIVE at its start, finish() applies the live result.
	var c := _sim(1)
	var t2 := _first_noncore_of(c, "cranefolk")
	var ec := c.force_event(SimEvent.Kind.BORDER_ATTACK, t2, "salvagers", 20.0)
	var live_seen := false
	for i in 4:
		for h in c.tick(_ctx(false, {}, t2)):
			if h["type"] == "live":
				live_seen = true
	_check("an event on the player's system goes LIVE with a live happening", live_seen and ec.phase == SimEvent.Phase.LIVE)
	var hap := c.finish(ec.id, c.t, _attacker_wins())
	var kinds := {}
	for h in hap:
		kinds[h["type"]] = true
	_check("finish applies the consequences once", kinds.has("end") and c.event(ec.id) == null and c.record(t2).attacks == 1,
		str(kinds))
	var again := c.finish(ec.id, c.t, _attacker_wins())
	_check("finish twice does nothing", again.is_empty())
	_check("station condition falls after a won attack", c.record(t2).station_hp < 1.0, str(c.record(t2).station_hp))
	c.add_station_hp(t2, 0.2)
	_check("add_station_hp raises it (clamped to 1)", c.record(t2).station_hp > 0.5 and c.record(t2).station_hp <= 1.0)
	# home_result and home_attack for a siege with an external director.
	var h2 := _sim(1)
	var es := h2.force_event(SimEvent.Kind.HOME_SIEGE, h2.galaxy.home_id, "cranefolk", 10.0)
	var hap2: Array[Dictionary] = []
	for i in 3:
		hap2.append_array(h2.tick(_ctx(true)))
	var att := h2.home_attack(es.id)
	var types := {}
	for h in hap2:
		types[h["type"]] = true
	_check("an external siege reports home_attack and waits LIVE", types.has("home_attack") and es.phase == SimEvent.Phase.LIVE, str(types))
	_check("home_attack builds the queue dictionary", (att.get("kind", "") as String) == "siege" and (att.get("faction", "") as String) == "cranefolk"
		and not (att["groups"] as Array).is_empty() and ((att["opts"] as Dictionary)["core_immune"] as bool))
	h2.home_result(es.id, _attacker_wins())
	_check("home_result concludes it, the core stays", h2.event(es.id) == null and (h2.stats["home_siege"] as Dictionary)["core_lost"] as int == 0)


func _test_tick_time() -> void:
	var sim := _sim(1)
	var ctx := _ctx(false, {"cranefolk": -60})
	var times: Array[float] = []
	for i in 3000:
		var t0 := Time.get_ticks_usec()
		sim.tick(ctx)
		times.append(float(Time.get_ticks_usec() - t0) / 1000.0)
	times.sort()
	var p95 := times[int(float(times.size()) * 0.95)]
	var p50 := times[times.size() / 2]
	print("tick time on ", sim.galaxy.systems.size(), " systems: p50 ", snappedf(p50, 0.001), " ms, p95 ", snappedf(p95, 0.001),
		" ms, max ", snappedf(times[times.size() - 1], 0.001), " ms (budget ", Tuning.g().sim_tick_budget_ms, " ms)")
	_check("tick p95 within sim_tick_budget_ms", p95 <= TimingCalib.limit(Tuning.g().sim_tick_budget_ms), "p95 %.3f ms" % p95)


# --- economy coupling (E3, docs/plan-economy.md Decision 5) -------------------------------------------

## econ_pi_ref for the coupling tests: the galaxy mean `pi` of the undisturbed N bench (E7), measured with
##   tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tools/bench_economy.gd -- --seeds=1..8 --hours=20 --scenario=N
## ("galaxy mean pi (econ_pi_ref candidate): 0.7794"). The tuning default stays 1.0 until E8.
const BENCH_PI_REF := 0.7794


## Ticks the sim and its economy together to world time `until` (the order `SimBench.advance` uses).
func _run_econ_to(sim: FactionSim, until: float, ctx: Dictionary) -> void:
	var tick_s := Tuning.g().sim_tick_s
	while sim.t + tick_s <= until + 0.001:
		sim.tick(ctx)
		sim.econ_tick({"now": sim.t + 0.5 * tick_s, "home_offers": {}})


## The income cache of the sim after a fresh `_refresh_income` (faction -> credits per hour).
func _income_now(sim: FactionSim) -> Dictionary:
	sim._refresh_income()
	return (sim.to_dict()["caches"] as Dictionary)["income"] as Dictionary


func _test_econ_coupling() -> void:
	var tu := Tuning.g()
	var saved := [tu.econ_enabled, tu.econ_income_weight, tu.econ_pi_ref, tu.econ_loot_income]
	var ctx := _ctx(false, {"cranefolk": -60})
	tu.econ_enabled = true
	# defaults (weight 0): the economy running changes nothing in the faction sim
	var off := _sim(1)
	tu.econ_enabled = false
	_run_to(off, 7200.0, ctx)
	var on := _sim(1)
	tu.econ_enabled = true
	tu.econ_income_weight = 0.0
	_run_econ_to(on, 7200.0, ctx)
	_check("coupling: weight 0 with the economy on keeps the faction fingerprint identical", on.fingerprint() == off.fingerprint())
	_check("coupling: weight 0 writes no loot timers", not (on.stats["timers"] as Dictionary).has("loot_prev"))
	# weight 1.0, undisturbed. At 2 h every pi is still 1.0 (stocks start at the buffer; the bench's shortages begin after ~6 h),
	# so with pi_ref = the N-bench mean (pi measured after hour 2) the factor sits on its 1.1 ceiling: +10 %, NOT within 5 %
	# (finding, see decisions.md "E3"). With pi_ref 1.0 the income is flat within 5 %. Both are asserted as they are.
	tu.econ_income_weight = 1.0
	var flat_cfg := {}
	for pref: float in [BENCH_PI_REF, 1.0]:
		tu.econ_pi_ref = pref
		tu.econ_income_weight = 1.0
		var coupled := _income_now(on)
		tu.econ_income_weight = 0.0
		var flat := _income_now(on)
		var lo := 9.0
		var hi := 0.0
		var line := ""
		for f: Variant in flat:
			var fid := str(f)
			var fl := flat[f] as float
			if fl <= 0.0 or fid == "pirates":
				continue
			var r := (coupled.get(fid, 0.0) as float) / fl
			lo = minf(lo, r)
			hi = maxf(hi, r)
			line += " %s %.3f" % [fid, r]
		print("coupling: weight 1.0 pi_ref ", pref, " income / flat after 2 h:", line)
		if pref == 1.0:
			_check("coupling: weight 1.0 undisturbed, pi_ref 1.0: every faction's income within 5 % of flat after 2 h", line != "" and lo >= 0.95 and hi <= 1.05, line)
		else:
			_check("coupling: weight 1.0, pi_ref = bench mean: income stays inside the clamp [1.0, 1.1] x flat at 2 h (pi still 1.0)", line != "" and lo >= 1.0 - 1.0e-6 and hi <= 1.1 + 1.0e-6, line)
			flat_cfg = flat
	var flat := flat_cfg
	# a starved system lowers its owner's income
	tu.econ_income_weight = 1.0
	tu.econ_pi_ref = 1.0
	var base_inc := _income_now(on)
	var victim := -1
	for sid: int in on.econ.sites:
		var ow := (on.econ.sites[sid] as EconSiteDef).owner
		if ow != "" and ow != "pirates" and Factions.get_def(ow) != null and Factions.get_def(ow).sim_role == "territorial" \
				and on.galaxy.systems[sid].type == SystemInfo.Type.FACTION_CORE:
			victim = sid
			break
	var owner_id := (on.econ.sites[victim] as EconSiteDef).owner if victim >= 0 else ""
	var backup := {}
	for sid: int in on.econ.site_state:
		var sst := on.econ.site_state[sid] as Dictionary
		backup[sid] = [(sst["made_v"] as Array).duplicate(), (sst["full_v"] as Array).duplicate(), (sst["nominal_v"] as Array).duplicate()]
		for i in (sst["made_v"] as Array).size():
			(sst["made_v"] as Array)[i] = 0.0
			(sst["full_v"] as Array)[i] = 0.0
			(sst["nominal_v"] as Array)[i] = 1.0
	var starved := _income_now(on)
	for sid: int in backup:
		var sst := on.econ.site_state[sid] as Dictionary
		sst["made_v"] = (backup[sid] as Array)[0]
		sst["full_v"] = (backup[sid] as Array)[1]
		sst["nominal_v"] = (backup[sid] as Array)[2]
	_check("coupling: a starved core lowers its owner's income", victim >= 0 and (starved[owner_id] as float) < (base_inc[owner_id] as float) - 0.01,
		"%s %s -> %s" % [owner_id, base_inc.get(owner_id), starved.get(owner_id)])
	_check("coupling: the factor is floored at 0.5 (every system at pi 0, weight 1: income stays at half of flat, not 0)", victim >= 0 and (starved[owner_id] as float) >= 0.5 * (flat[owner_id] as float) - 0.01 and (starved[owner_id] as float) > 0.0)
	# nest income follows loot
	tu.econ_loot_income = 0.05
	tu.econ_income_weight = 1.0
	_income_now(on)   # baseline of the loot rates
	var nests := on.nest_ids()
	var inc_a := 0.0
	var inc_b := 0.0
	for k in 2:
		for n in nests:
			on.econ.loot_value[n] = (on.econ.loot_value.get(n, 0.0) as float) + 1000.0 * float(k + 1)
		_run_econ_to(on, on.t + 3600.0, ctx)
		var inc := _income_now(on)
		if k == 0:
			inc_a = inc.get("pirates", 0.0) as float
		else:
			inc_b = inc.get("pirates", 0.0) as float
	print("coupling: pirate income after 1000 loot/nest/h ", inc_a, ", after 2000 ", inc_b)
	_check("coupling: nest income follows loot (more loot, more income)", inc_a > 0.0 and inc_b > inc_a * 1.5, "%s %s" % [inc_a, inc_b])
	# the loot timers survive a JSON round trip with the same (int) keys and values
	var rt := _roundtrip(on)
	var same := true
	for grp: String in ["loot_prev", "loot_rate"]:
		var a := on.timer(grp)
		var b := rt.timer(grp)
		same = same and a.size() > 0 and a.size() == b.size()
		for k: Variant in a:
			same = same and k is int and b.has(k) and absf((a[k] as float) - (b[k] as float)) < 1.0e-6
	_check("coupling: loot timers keep int keys and values through a JSON round trip", same)
	tu.econ_enabled = saved[0] as bool
	tu.econ_income_weight = saved[1] as float
	tu.econ_pi_ref = saved[2] as float
	tu.econ_loot_income = saved[3] as float
