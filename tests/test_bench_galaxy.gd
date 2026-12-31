extends SceneTree
## F6 galaxy bench (docs/plan-faction-sim.md): determinism, structural invariants, metric functions on hand-made logs,
## the balance window table, the decision 1a reachability rule, the home raid reference, and the whole run pipeline
## against a scripted stand-in simulation (F1's logic is not in this tree; the stand-in emits real `SimEvent`s).
## Run: tools/slot_godot.sh --headless --path . --script tests/test_bench_galaxy.gd

const TimingCalib := preload("res://tests/timing_calib.gd")
var _failed := 0


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run()


func _run() -> void:
	await process_frame
	_test_windows_table()
	_test_hours_to_war()
	_test_reachability()
	_test_home_reference()
	_test_metrics_on_hand_made_log()
	_test_standin_pipeline()
	_test_standin_violations()
	_test_contract_holes()
	_test_real_sim_runs()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- a scripted stand-in for F1's logic ------------------------------------------------------------

class StandIn extends FactionSim:
	## "" (clean), "peace_attack", "survivors", "core_flip": the invariant violation to provoke.
	var bad := ""
	var _pending: SimEvent = null
	var _border: SimEvent = null
	var _border_n := 0
	var _flipped := -1

	static func wrap(s: FactionSim, mode: String) -> StandIn:
		var w := StandIn.new()
		w.bad = mode
		w.galaxy = s.galaxy
		w.seed = s.seed
		w.factions = s.factions
		w.records = s.records
		w.relations = s.relations
		w.contacts = s.contacts
		w.home_next = s.home_next
		if mode != "peace_attack":
			(w.relations[FactionSim.pair_key("cranefolk", "salvagers")] as Dictionary)["state"] = FactionSim.Rel.WAR
		return w

	func _first_owned(faction_id: String, core: bool) -> int:
		for s in galaxy.systems:
			if s.faction == faction_id and (s.type == SystemInfo.Type.FACTION_CORE) == core and s.type != SystemInfo.Type.HOME:
				return s.id
		return -1

	func _new_event(kind: int, attacker: String, defender: String, target: int, now: float, phase: int) -> SimEvent:
		var e := SimEvent.new()
		event_seq += 1
		e.id = event_seq
		e.kind = kind
		e.attacker = attacker
		e.defender = defender
		e.target = target
		e.t_plan = now
		e.t_start = now
		e.phase = phase
		events.append(e)
		return e

	func _happening(typ: String, e: SimEvent) -> Dictionary:
		return {"type": typ, "event": e.id, "system": e.target, "attacker": e.attacker, "defender": e.defender,
			"text": "%s %d" % [typ, e.id], "level": 0}

	func advance(now: float, ctx: Dictionary) -> Array[Dictionary]:
		tick_no += 1
		t = now
		var out: Array[Dictionary] = []
		# home raid: warned 150 s ahead, resolved by RaidSim.resolve at home_next (decision 6)
		if _pending == null and now >= home_next - 150.0:
			var n := RaidDirector.wave_size(home_raid_index)
			_pending = _new_event(SimEvent.Kind.HOME_RAID, "pirates", "player", galaxy.home_id, now, SimEvent.Phase.WARNED)
			_pending.force = {"raider": n}
			out.append(_happening("warn", _pending))
		elif _pending != null and now >= home_next:
			_pending.result = RaidSim.resolve(ctx["home_defence"] as Dictionary, (_pending.force["raider"] as int), 0)
			_pending.t_end = now
			_pending.phase = SimEvent.Phase.DONE
			events.erase(_pending)
			out.append(_happening("end", _pending))
			_pending = null
			home_next += Tuning.g().raid_interval + Tuning.g().raid_warn_time
			home_raid_index += 1
		# border attacks of salvagers on cranefolk, one per 600 s, 30 s long
		if _border != null and now >= _border.t_start + 30.0:
			_border_n += 1
			var left := 5 if bad == "survivors" else 1
			_border.result = {"win": _border_n % 2 == 0, "turrets_lost": 1, "attackers_left": {"fighter": left}}
			_border.t_end = now
			_border.phase = SimEvent.Phase.DONE
			events.erase(_border)
			out.append(_happening("end", _border))
			_border = null
		elif _border == null and tick_no % 60 == 1:
			_border = _new_event(SimEvent.Kind.BORDER_ATTACK, "salvagers", "cranefolk", _first_owned("cranefolk", false), now, SimEvent.Phase.ACTIVE)
			_border.force = {"fighter": 2}
			out.append(_happening("start", _border))
		# a pirate raid on an independent-or-faction system every 450 s, ended the next tick
		if tick_no % 45 == 3:
			var e := _new_event(SimEvent.Kind.PIRATE_RAID, "pirates", "", _first_owned("salvagers", false), now, SimEvent.Phase.ACTIVE)
			e.force = {"fighter": 3}
			out.append(_happening("start", e))
		elif tick_no % 45 == 4:
			for e: SimEvent in events.duplicate():
				if e.kind == SimEvent.Kind.PIRATE_RAID:
					e.result = {"win": event_seq % 3 != 0, "turrets_lost": 0}
					e.t_end = now
					e.phase = SimEvent.Phase.DONE
					events.erase(e)
					out.append(_happening("end", e))
		# flips: a cranefolk system goes over at tick 100 and comes back at tick 130 (inside the protection window)
		if tick_no == 100 or tick_no == 130:
			var sid := _first_owned("cranefolk", bad == "core_flip") if tick_no == 100 else _flipped
			_flipped = sid
			if sid >= 0:
				galaxy.systems[sid].faction = "salvagers" if tick_no == 100 else "cranefolk"
				out.append({"type": "flip", "event": -1, "system": sid, "attacker": "", "defender": "", "text": "flip", "level": 0})
		return out


func _stand_in(mode: String) -> Callable:
	return func(s: FactionSim) -> FactionSim: return StandIn.wrap(s, mode)


# --- tests ---------------------------------------------------------------------------------------

func _test_windows_table() -> void:
	var ok := true
	var why := ""
	var ids := {}
	for row in SimWindows.WINDOWS:
		for k: String in ["id", "metric", "min", "max", "scenario"]:
			if not row.has(k):
				ok = false
				why += " row without %s;" % k
		if (row["min"] as float) > (row["max"] as float):
			ok = false
			why += " %s min > max;" % row["metric"]
		for sc in str(row["scenario"]).split(","):
			if not ["N", "S3", "S8", "H", "H3", "all"].has(sc):
				ok = false
				why += " scenario %s;" % sc
		ids[row["id"]] = true
	for w: String in ["W1", "W2", "W3", "W4", "W4b", "W5", "W6", "W7", "W8", "W9", "W10", "W11", "W12", "W13", "W14", "W15", "W16", "W17"]:
		if not ids.has(w):
			ok = false
			why += " no row for %s;" % w
	_check("window table: shape, scenarios, W1-W17 all present", ok, why)
	# every metric a row reads exists in the pooled output
	var run_d := SimBench.run(1, 0.5, 5, false, "", _stand_in(""))
	var pooled := SimBench.pool([run_d] as Array[Dictionary])
	var missing := ""
	for row in SimWindows.WINDOWS:
		if not pooled.has(row["metric"]):
			missing += " " + str(row["metric"])
	_check("every window metric is produced by SimBench.pool", missing == "", missing)
	# check(): a hit passes, a miss and a NAN fail and are named
	var rows := SimWindows.check({"pirate_raids_per_h_median": 5.0, "faction_attacks_per_war_h_median": 9.0, "war_share_pct_min_seed": NAN}, "N")
	var by := {}
	for r in rows:
		by[r["metric"]] = r["ok"]
	_check("SimWindows.check: in window passes, out of window and NAN miss, missing metric misses", by["pirate_raids_per_h_median"] == true and by["faction_attacks_per_war_h_median"] == false and by["war_share_pct_min_seed"] == false and by["flips_per_h_median"] == false)
	_check("scenario rows: N has no siege rows, H has", SimWindows.check({}, "N").size() > 0 and not _has_metric(SimWindows.check({}, "N"), "siege_held_pct") and _has_metric(SimWindows.check({}, "H"), "siege_held_pct") and _has_metric(SimWindows.check({}, ""), "cores_flipped_total") and not _has_metric(SimWindows.check({}, ""), "pirate_raids_per_h_median"))
	_check("scenario_of maps the five flag sets", SimWindows.scenario_of(5, false, "") == "N" and SimWindows.scenario_of(3, false, "") == "S3" and SimWindows.scenario_of(8, true, "") == "S8" and SimWindows.scenario_of(5, false, "cranefolk") == "H" and SimWindows.scenario_of(3, false, "cranefolk") == "H3" and SimWindows.scenario_of(4, false, "") == "")


func _has_metric(rows: Array[Dictionary], metric: String) -> bool:
	for r in rows:
		if r["metric"] == metric:
			return true
	return false


func _test_hours_to_war() -> void:
	var k := 0.15
	var near := func(a: float, b: float) -> bool: return absf(a - b) < 0.05
	var one := SimBench.hours_to_war(-40.0, -40.0, 4.0, k, -50.0)
	var one_t := SimBench.hours_to_war(-20.0, -40.0, 4.0, k, -50.0)
	var two := SimBench.hours_to_war(-40.0, -40.0, 8.0, k, -50.0)
	var two_t := SimBench.hours_to_war(-20.0, -40.0, 8.0, k, -50.0)
	var con := SimBench.hours_to_war(-25.0, -25.0, 6.0, k, -50.0)
	var con_t := SimBench.hours_to_war(-20.0, -25.0, 6.0, k, -50.0)
	_check("closed form of decision 1a: 1 lane 3.1 h / 6.9 h, 2+ lanes 1.4 h / 3.5 h, contact 6.5 h / 7.3 h",
		near.call(one, 3.1) and near.call(one_t, 6.9) and near.call(two, 1.4) and near.call(two_t, 3.5) and near.call(con, 6.5) and near.call(con_t, 7.3),
		"%.2f %.2f %.2f %.2f %.2f %.2f" % [one, one_t, two, two_t, con, con_t])
	_check("hours_to_war: never when the equilibrium stays above war_at, 0 when already below",
		is_inf(SimBench.hours_to_war(30.0, 30.0, 6.0, k, -50.0)) and SimBench.hours_to_war(-60.0, -40.0, 4.0, k, -50.0) == 0.0)


func _test_reachability() -> void:
	var bad := ""
	var shapes := ""
	for sd in range(1, 9):
		var sim := GameState.new_game(sd).sim
		var r := SimBench.reachability(sim)
		if not (r["ok"] as bool):
			bad += " seed %d: %s;" % [sd, r["factions"]]
		var per := r["factions"] as Dictionary
		if per.size() != 3:
			shapes += " seed %d has %d territorial entries;" % [sd, per.size()]
	_check("decision 1a reachability holds on seeds 1-8 with the knobs in force", bad == "", bad)
	_check("reachability reports the three territorial factions", shapes == "", shapes)


func _test_home_reference() -> void:
	var tu := Tuning.g()
	var n20 := SimBench.home_reference(SimBench.home_defence(5, false), 20.0, 0)
	var expect := 1 + int(floorf((72000.0 - (tu.raid_first_time + tu.raid_warn_time)) / (tu.raid_interval + tu.raid_warn_time)))
	_check("home reference: first raid at raid_first_time + raid_warn_time, then every raid_interval + raid_warn_time, %d in 20 h" % expect,
		n20.size() == expect and is_equal_approx(n20[0]["t"] as float, tu.raid_first_time + tu.raid_warn_time) and is_equal_approx((n20[1]["t"] as float) - (n20[0]["t"] as float), tu.raid_interval + tu.raid_warn_time),
		"%d entries" % n20.size())
	var held := func(turrets: int, shield: bool) -> int:
		var h := 0
		for e in SimBench.home_reference(SimBench.home_defence(turrets, shield), 20.0, 0):
			h += 1 if ((e["result"] as Dictionary)["win"] as bool) else 0
		return h
	_check("home reference: 5 turrets and 8 turrets + SHIELD_L hold every raid, 3 turrets hold only the first 9 (waves reach 4)",
		held.call(5, false) == n20.size() and held.call(8, true) == n20.size() and held.call(3, false) == 9,
		"5: %d, 8+shield: %d, 3: %d of %d" % [held.call(5, false), held.call(8, true), held.call(3, false), n20.size()])
	_check("synthetic home defence: turret_eq = turrets, SHIELD_L capacity 4000 with the shield flag",
		(SimBench.home_defence(5, false)["turret_eq"] as float) == 5.0 and (SimBench.home_defence(8, true)["shield"] as float) == 4000.0 and (SimBench.home_defence(8, false)["shield"] as float) == 0.0)


func _end(kind: int, attacker: String, defender: String, target: int, t: float, win: bool, war := false, has := true) -> Dictionary:
	return {"id": 0, "kind": kind, "attacker": attacker, "defender": defender, "target": target, "t": t, "war": war, "force": {},
		"has_result": has, "win": win, "turrets_lost": 0, "core_lost": false, "cmp": {}}


func _test_metrics_on_hand_made_log() -> void:
	var ends: Array = []
	# 8 pirate raids on systems 1..8, 3 won by the pirates (the defence held in 5)
	for i in 8:
		ends.append(_end(SimEvent.Kind.PIRATE_RAID, "pirates", "", i + 1, 100.0 * float(i), i >= 3))
	# 4 border attacks on salvagers (defence wins T F F T), 2 on cranefolk (both held), 1 counter; 6 of the 7 end while a war runs
	for w: bool in [true, false, false, true]:
		ends.append(_end(SimEvent.Kind.BORDER_ATTACK, "cranefolk", "salvagers", 9, 1000.0, w, true))
	ends.append(_end(SimEvent.Kind.BORDER_ATTACK, "salvagers", "cranefolk", 10, 1000.0, true, true))
	ends.append(_end(SimEvent.Kind.BORDER_ATTACK, "salvagers", "cranefolk", 10, 1000.0, true, false))
	ends.append(_end(SimEvent.Kind.COUNTER, "salvagers", "cranefolk", 10, 1000.0, true, true))
	var targets := PackedInt32Array()
	for i in range(1, 21):
		targets.append(i)
	var samples: Array = []
	var power := [[1.0, 1.0, 1.0], [3.0, 1.0, 1.0], [1.0, 1.0, 0.2]]
	for i in 3:
		var p := power[i] as Array
		samples.append({"t": 60.0 * float(i), "power": {"a": p[0], "b": p[1], "c": p[2]}, "power_abs": {"a": 10.0 * (p[0] as float), "b": 10.0 * (p[1] as float), "c": 10.0 * (p[2] as float)},
			"res": {"a": 100.0, "b": 0.0 if i > 0 else 5.0, "c": 5000.0 if i == 2 else 5.0}, "systems": {"a": 10, "b": 10, "c": 1 if i == 2 else 10}, "owned_total": 30 + i * 3,
			"station_hp": [1.0, 0.8, 0.6][i], "pirate_ratio": [1.0, 0.5, 1.5][i]})
	var run_d := {"seed": 0, "hours": 20.0, "tick_s": 10.0, "ticks": 7200, "scenario": "N", "tick_ms": PackedFloat64Array([0.1, 0.2, 0.3, 0.4, 1.0]),
		"ends": ends, "flips": [{"t": 1000.0, "system": 5}, {"t": 2000.0, "system": 5}, {"t": 10000.0, "system": 7}, {"t": 20000.0, "system": 3}],
		"samples": samples, "ticks_total": 7200, "war_ticks": 1800, "pair_war_ticks": {}, "cores": PackedInt32Array([3]), "targets_pool": targets,
		"territorial": ["a", "b", "c"], "home_ref": [], "violations": [], "happenings": {}, "untracked_ends": 0, "wall_s": 2.5}
	var m := SimBench.seed_metrics(run_d)
	var near := func(k: String, want: float) -> bool: return absf((m[k] as float) - want) < 1.0e-6
	_check("metric: pirate raids per hour 0.4, attacker wins 3 of 8", near.call("pirate_raids_per_h", 0.4) and m["raid_att_wins"] == 3 and m["raid_n"] == 8, str(m["raid_att_wins"]))
	_check("metric: border attacker wins 2 of 6, defence counts per faction", m["border_n"] == 6 and m["border_att_wins"] == 2 and m["def_n|salvagers"] == 4 and m["def_win|salvagers"] == 2 and m["def_n|cranefolk"] == 2 and m["def_win|cranefolk"] == 2)
	_check("metric: war share 25 %, faction attacks per war hour (6 attacks in 5 war hours = 1.2)", near.call("war_share_pct", 25.0) and near.call("faction_attacks_per_war_h", 1.2), "%s %s" % [m["war_share_pct"], m["faction_attacks_per_war_h"]])
	_check("metric: flips 4 (0.2/h), max of one system 2, one inside the protection window, one core flip", m["flips"] == 4 and near.call("flips_per_h", 0.2) and m["max_flips_one_system"] == 2 and m["flips_in_protect"] == 1 and m["cores_flipped"] == 1)
	_check("metric: attacked share of the target pool = systems 1..10 of 20 = 50 %", near.call("attacked_share_pct", 50.0), str(m["attacked_share_pct"]))
	_check("metric: min-systems violations 1, resources out of range 1 (5000 > res_cap), stuck at 0 for 2 samples", m["min_systems_violations"] == 1 and m["resources_out_of_range"] == 1 and near.call("resources_stuck_max_h", 2.0 * SimBench.SAMPLE_S / 3600.0))
	_check("metric: faction band 7 of 9, dominance in 1 of 3 samples (a=30 vs b=10 is x3, not above; c=2 vs 10 is x5)", near.call("faction_band_pct", 700.0 / 9.0) and near.call("dominance_pct", 100.0 / 3.0), "%s %s" % [m["faction_band_pct"], m["dominance_pct"]])
	_check("metric: pirate ratio 0.5..1.5, station_hp mean 0.8, owned total 36 of 30 = 120 %", near.call("pirate_power_ratio_min", 0.5) and near.call("pirate_power_ratio_max", 1.5) and near.call("station_hp_mean", 0.8) and near.call("owned_total_pct", 120.0))
	_check("metric: tick percentiles p50 0.3, p95 1.0, max 1.0", near.call("tick_p50_ms", 0.3) and near.call("tick_p95_ms", 1.0) and near.call("tick_max_ms", 1.0))
	var pooled := SimBench.pool([run_d, run_d] as Array[Dictionary], 1.0)
	_check("pool: pooled win rates are ratios of sums, spread = 100 - 50 points, medians over seeds",
		absf((pooled["attacker_win_pct_raid"] as float) - 37.5) < 1.0e-6 and absf((pooled["attacker_win_pct_border"] as float) - 100.0 / 3.0) < 1.0e-6 and absf((pooled["defender_win_spread_pts"] as float) - 50.0) < 1.0e-6 and absf((pooled["flips_per_h_median"] as float) - 0.2) < 1.0e-6 and (pooled["flips_in_protect_total"] as float) == 2.0)
	_check("percentile and median helpers", SimBench.median([3.0, 1.0, NAN, 2.0]) == 2.0 and SimBench.median([1.0, 3.0]) == 2.0 and is_nan(SimBench.median([NAN])) and SimBench.percentile(PackedFloat64Array([5.0, 1.0, 3.0]), 0.5) == 3.0 and is_nan(SimBench.percentile(PackedFloat64Array(), 0.5)))


func _test_standin_pipeline() -> void:
	var a := SimBench.run(3, 6.0, 5, false, "", _stand_in(""))
	var b := SimBench.run(3, 6.0, 5, false, "", _stand_in(""))
	var c := SimBench.run(4, 6.0, 5, false, "", _stand_in(""))
	_check("stand-in run: same seed, same hash; another seed differs", a["hash"] == b["hash"] and a["log_hash"] == b["log_hash"] and a["hash"] != c["hash"])
	_check("stand-in run: no violations on a clean script", (a["violations"] as Array).is_empty(), str(a["violations"]))
	var m := SimBench.seed_metrics(a)
	var tu := Tuning.g()
	var want_raids := 1 + int(floorf((21600.0 - 270.0) / (tu.raid_interval + tu.raid_warn_time)))
	_check("stand-in run: every home raid recorded once, cadence diff 0, identical to RaidSim.resolve on the reference", m["home_raid_n"] == (a["home_ref"] as Array).size() and m["home_cadence_diff"] == 0 and m["home_ref_identical"] == m["home_ref_compared"] and (m["home_ref_compared"] as int) == m["home_raid_n"] and (m["home_raid_n"] as int) >= want_raids - 1,
		"%s raids, ref %d, diff %s, identical %s/%s" % [m["home_raid_n"], (a["home_ref"] as Array).size(), m["home_cadence_diff"], m["home_ref_identical"], m["home_ref_compared"]])
	_check("stand-in run: border, pirate and flip counts match the script (flip back inside the protection window)", m["border_n"] > 0 and m["raid_n"] > 0 and m["flips"] == 2 and m["flips_in_protect"] == 1 and m["max_flips_one_system"] == 2, "border %s raids %s flips %s protect %s" % [m["border_n"], m["raid_n"], m["flips"], m["flips_in_protect"]])
	# S3: the 3-turret home loses from raid 9 on, and the reference says the same
	var s3 := SimBench.run(3, 6.0, 3, false, "", _stand_in(""))
	var p3 := SimBench.pool([s3] as Array[Dictionary])
	_check("stand-in run, 3 turrets: held share equals the reference (W11 guard), identical results", absf(p3["raid_held_pct_vs_ref"] as float) < 1.0e-9 and (p3["raid_held_pct"] as float) < 100.0 and absf((p3["home_ref_identical_pct"] as float) - 100.0) < 1.0e-9, "%s vs %s" % [p3["raid_held_pct"], p3["raid_held_pct_ref"]])
	var s8 := SimBench.run(3, 6.0, 8, true, "", _stand_in(""))
	var p8 := SimBench.pool([s8] as Array[Dictionary])
	_check("stand-in run, 8 turrets + SHIELD_L: all held, no core lost", absf((p8["raid_held_pct"] as float) - 100.0) < 1.0e-9 and (p8["raid_core_lost_pct"] as float) == 0.0)
	_check("stand-in run: scenario names", a["scenario"] == "N" and s3["scenario"] == "S3" and s8["scenario"] == "S8")


func _test_standin_violations() -> void:
	var peace := SimBench.run(3, 3.0, 5, false, "", _stand_in("peace_attack"))
	var surv := SimBench.run(3, 3.0, 5, false, "", _stand_in("survivors"))
	var core := SimBench.run(3, 3.0, 5, false, "", _stand_in("core_flip"))
	_check("invariant: an attack while at peace is caught", _any(peace["violations"] as Array, "not at war"), str(peace["violations"]))
	_check("invariant: survivors above the force sent are caught", _any(surv["violations"] as Array, "survivors"), str(surv["violations"]))
	_check("invariant: a flipped core is caught", _any(core["violations"] as Array, "core"), str(core["violations"]))


func _any(list: Array, needle: String) -> bool:
	for v: Variant in list:
		if str(v).contains(needle):
			return true
	return false


func _test_real_sim_runs() -> void:
	# The real FactionSim, whatever logic it carries in this tree: determinism, structure, tick budget.
	var a := SimBench.run(3, 4.0, 5, false, "")
	var b := SimBench.run(3, 4.0, 5, false, "")
	_check("real sim: seed 3 for 4 h twice gives identical event-log hashes", a["hash"] == b["hash"] and a["log_hash"] == b["log_hash"] and a["sim_hash"] == b["sim_hash"], "%x vs %x" % [a["hash"], b["hash"]])
	var r1 := SimBench.run(1, 6.0, 5, false, "")
	var r2 := SimBench.run(2, 6.0, 5, false, "")
	_check("real sim: seeds 1 and 2 differ", r1["hash"] != r2["hash"])
	var viol := (r1["violations"] as Array) + (r2["violations"] as Array)
	_check("real sim, seeds 1-2 x 6 h: cores never flip, >= 2 systems each, pirates only on nests, no PEACE/TRUCE attacks, home never captured, survivors <= sent", viol.is_empty(), str(viol))
	var ticks := PackedFloat64Array()
	ticks.append_array(r1["tick_ms"] as PackedFloat64Array)
	ticks.append_array(r2["tick_ms"] as PackedFloat64Array)
	var p95 := SimBench.percentile(ticks, 0.95)
	_check("real sim: tick p95 %.3f ms within sim_tick_budget_ms %.1f" % [p95, Tuning.g().sim_tick_budget_ms], p95 <= TimingCalib.limit(Tuning.g().sim_tick_budget_ms))
	var seen_events := not (r1["happenings"] as Dictionary).is_empty() or not (r2["happenings"] as Dictionary).is_empty()
	if seen_events:
		_check("real sim: the runs produced happenings (the determinism and invariant checks above are not vacuous)", true)
	else:
		# F1's logic is absent (stub FactionSim): nothing was exercised, so say so instead of letting the PASS lines stand alone
		print("SKIP real sim exercised: no happenings in 2 x 6 h, so the determinism and invariant checks above ran on an empty log (stub sim); re-run on the F1-merged tree")


func _test_contract_holes() -> void:
	# W10: a sim result that lacks a key the reference carries must not count as identical
	var ref: Array = []
	var ends: Array = []
	for i in 5:
		var rr := {"win": true, "turrets_lost": 0, "core_lost": false, "loot_frac": 0.0, "blocks_stolen": 0}
		ref.append({"i": i, "t": 100.0 * float(i), "size": 2, "result": rr})
		var e := _end(SimEvent.Kind.HOME_RAID, "pirates", "player", 1, 100.0 * float(i), true)
		e["force"] = {"raider": 2}
		e["cmp"] = {"win": true}
		ends.append(e)
	var base := {"seed": 0, "hours": 1.0, "tick_s": 10.0, "ticks": 360, "scenario": "N", "tick_ms": PackedFloat64Array([0.1]), "ends": ends,
		"flips": [], "samples": [], "ticks_total": 360, "war_ticks": 0, "pair_war_ticks": {}, "cores": PackedInt32Array(), "targets_pool": PackedInt32Array(),
		"territorial": [], "home_ref": ref, "violations": [], "happenings": {}, "untracked_ends": 0, "wall_s": 1.0}
	var m := SimBench.seed_metrics(base)
	_check("W10: results carrying only {win} are compared and none is identical", m["home_ref_compared"] == 5 and m["home_ref_identical"] == 0, "%s/%s" % [m["home_ref_identical"], m["home_ref_compared"]])
	var full := {"win": true, "turrets_lost": 0, "core_lost": false, "loot_frac": 0.0, "blocks_stolen": 0}
	for e: Variant in ends:
		(e as Dictionary)["cmp"] = full.duplicate()
	m = SimBench.seed_metrics(base)
	_check("W10: results carrying every key and equal values are identical", m["home_ref_identical"] == 5 and m["home_ref_compared"] == 5)
	# W9: a siege that ended without a result still counts
	ends.append(_end(SimEvent.Kind.HOME_SIEGE, "pirates", "player", 1, 500.0, false, false, false))
	m = SimBench.seed_metrics(base)
	_check("W9: a siege that ended without a result counts in sieges_total", SimBench.pool([base] as Array[Dictionary])["sieges_total"] == 1.0 and m["siege_n"] == 0, str(m["siege_all"]))
	ends.pop_back()
	base["siege_started"] = 2
	_check("W9: sieges started and still running at the end count", SimBench.pool([base] as Array[Dictionary])["sieges_total"] == 2.0)
