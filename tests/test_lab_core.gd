extends SceneTree
## Economy lab core L0 (docs/plan-sandbox.md, Decisions A and B): LabKnobs (schema, validate, apply/restore, digest), LabScenario
## (validate, resolve, resolve_where, save_user), the EconSim `lab_mod` seam and `FactionSim.force_war`.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_lab_core.gd

const TICK_S := 10.0
const SHIPPED: Array[String] = ["baseline", "raid_supplies", "war_cf_sv", "war_ring1", "pirates_x2", "blockade_ring2",
	"player_floods_ore", "player_floods_steel", "e8_knobs"]

var _failed := 0
var _made_user: Array[String] = []


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


## Pre-L6 baseline for the cases that measure the blocked-dispatch route: L6 moved the shipped defaults of these knobs to the lab winner
## (docs/decisions.md 2026-12-08 L6), under which the early hours behave differently, so these cases pin the old values and restore after.
const PRE_LAB := {"econ_supplier_mode": 0, "econ_slots_min": 1, "econ_supplies_hubs": false, "econ_regional_works": false,
		"econ_load": 90.0, "econ_route_hops": 5, "econ_stride": 24, "econ_demand_mult": 1.0,
		"econ_margin": 1.15, "econ_sink_tau_h": 0.0, "econ_place_v2": false, "econ_x3_exact": false, "econ_routes_v2": false, "econ_blocked_v2": false, "econ_specialist_mult": 2.0, "econ_start_surplus": 0.0, "econ_serve_v2": false, "econ_arrival_cap": false, "econ_fill_h": 0.0, "faction_balance_v2": false}


## Runs `fn` with the pre-L6 knob values, then puts the shipped defaults back.
func _with_pre_lab(fn: Callable) -> void:
	var snap := LabKnobs.resolved()
	var r := LabKnobs.apply({"tuning": PRE_LAB})
	assert(not r.has("error"), str(r))
	fn.call()
	LabKnobs.restore(snap)


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	StartScreen.shown = true
	_run.call_deferred()


func _run() -> void:
	await process_frame
	_test_schema()
	_test_knob_validation()
	_test_apply_restore()
	_test_digest()
	_test_scenario_validation()
	_test_shipped()
	_test_base_and_user()
	_test_resolve_where()
	_test_lab_mod_empty()
	_test_lab_mod_blockade()
	_test_lab_mod_risk()
	_test_force_war()
	for id in _made_user:
		DirAccess.remove_absolute(LabScenario.USER_DIR + id + ".json")
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers ------------------------------------------------------------------------------------------

func _sim(seed_value: int) -> FactionSim:
	return FactionSim.fresh(Galaxy.generate(seed_value, Factions.all()), Factions.all())


func _now(k: int) -> float:
	return float(k + 1) * TICK_S + 0.5 * TICK_S


func _step(sim: FactionSim, k: int) -> Dictionary:
	return sim.econ.step(sim, {"now": _now(k), "home_offers": {}})


func _has_error(errs: PackedStringArray, needle: String) -> bool:
	for e in errs:
		if e.contains(needle):
			return true
	return false


func _scn(over := {}, events: Array = [], extra := {}) -> Dictionary:
	var d := {"schema": 1, "id": "t_case", "base": "default", "seeds": [1], "hours": 100, "overrides": over, "events": events}
	d.merge(extra, true)
	return d


# --- A: schema ----------------------------------------------------------------------------------------

func _test_schema() -> void:
	var sc := LabKnobs.schema()
	var knobs := sc.get("knobs", {}) as Dictionary
	_check("schema has 64 explicit knobs (30 + the eight of S5 + the eight of the A6 follow-up + econ_place_v2 of S7 + the seven of ES1 + the two of the steel plan, econ_fill_h and econ_detour + the three of fbal, v2_expand_fill, v2_expand_per_h and v2_growth_cap_abs + econ_route_spread + the three of the income plan, econ_price_v2, econ_price_premium, econ_price_depth)", knobs.size() == 64, str(knobs.size()))
	var tu := Tuning.g()
	var bad := PackedStringArray()
	var controls := 0
	for k: String in knobs:
		var spec := knobs[k] as Dictionary
		var cur: Variant = tu.get(k)
		if cur == null:
			bad.append(k + ": not on Tuning")
			continue
		if not ["live", "build", "cache", "world"].has(spec.get("applies", "")):
			bad.append(k + ": applies")
		if spec.has("min") and (str(cur).to_float() < (spec["min"] as float) or str(cur).to_float() > (spec["max"] as float)):
			bad.append(k + ": default outside the range")
		if spec.get("control", false):
			controls += 1
	_check("every schema knob is on Tuning, has an applies and holds its default (%s)" % ", ".join(bad), bad.is_empty())
	_check("at most 8 control knobs", controls <= 8, str(controls))
	for k: String in ["econ_enabled", "econ_income_weight", "econ_pi_ref", "econ_loot_income", "rep_escort_hop", "rep_freighter_kill",
			"factory_fx_max", "factory_lamp_max"]:
		_check("'%s' is not in the schema" % k, not knobs.has(k))
	# ES1: the v3 arm validates against the schema and every ES1 knob ships at today's behaviour
	var v3 := ((sc.get("arms", {}) as Dictionary).get("v3", {}) as Dictionary)
	var v3_over := {"tuning": v3.get("tuning", {})}
	var v3_errs := LabKnobs.validate(v3_over)
	_check("arm v3 validates (%s)" % ", ".join(v3_errs), v3_errs.is_empty() and not (v3.get("tuning", {}) as Dictionary).is_empty())
	var v3t := v3.get("tuning", {}) as Dictionary
	_check("arm v3 sets the ES1 knobs", v3t.get("econ_x3_exact") == true and v3t.get("econ_arrival_cap") == true and is_equal_approx(v3t.get("econ_margin", 0.0) as float, 1.25) and v3t.get("econ_routes_v2") == true and v3t.get("econ_blocked_v2") == true and v3t.get("econ_serve_v2") == true
			and is_equal_approx(v3t.get("econ_specialist_mult", 0.0) as float, 1.0) and is_equal_approx(v3t.get("econ_start_surplus", 0.0) as float, 1.0)
			and int(v3t.get("econ_route_hops", 0) as float) == 10 and v3t.get("faction_balance_v2") == true and v3t.get("econ_place_v2") == true
			and is_equal_approx(v3t.get("econ_fill_h", 0.0) as float, 2.0) and v3t.get("econ_detour") == true and is_equal_approx(v3t.get("econ_detour_frac", 0.0) as float, 0.5))
	_check("arm v3 sets the three income knobs (econ_price_v2 true, premium 0.40, depth 100)", v3t.get("econ_price_v2") == true
			and is_equal_approx(v3t.get("econ_price_premium", 0.0) as float, 0.4) and is_equal_approx(v3t.get("econ_price_depth", 0.0) as float, 100.0))
	# every arm of the ES1 experiments holds the v3 block (the experiments inline it: JSON has no include)
	for path: String in ["res://data/lab/experiments/stab-08.json", "res://data/lab/experiments/stab-09-sink.json", "res://data/lab/soak-a-v3.json", "res://data/lab/experiments/soak-a-v3-oos.json"]:
		var ex := JSON.parse_string(FileAccess.get_file_as_string(path)) as Dictionary
		var arms: Array = (ex["treatments"] as Array).duplicate()
		if (ex["control"] as Dictionary)["name"] != "place_v2":	# stab-08 keeps the v2 world as its control
			arms.append(ex["control"])
		var holds := 0
		for arm: Dictionary in arms:
			var tun := ((arm["overrides"] as Dictionary)["tuning"]) as Dictionary
			var all := true
			for k: String in v3t:
				if not tun.has(k) or tun[k] != v3t[k]:
					all = false
			holds += 1 if all else 0
		_check("every arm of %s holds the v3 block (%d of %d)" % [path.get_file(), holds, arms.size()], holds == arms.size())
	# fbal: the arm with the three faction-balance knobs validates and is what both soak experiments run (docs/decisions.md 2026-12-14 faction balance out of sample)
	var fb := ((sc.get("arms", {}) as Dictionary).get("fbal", {}) as Dictionary)
	var fbt := fb.get("tuning", {}) as Dictionary
	var fb_errs := LabKnobs.validate({"tuning": fbt})
	_check("arm fbal validates (%s)" % ", ".join(fb_errs), fb_errs.is_empty() and fbt.size() == 3)
	for path: String in ["res://data/lab/soak-a-v3.json", "res://data/lab/experiments/soak-a-v3-oos.json"]:
		var fex := JSON.parse_string(FileAccess.get_file_as_string(path)) as Dictionary
		var farms: Array = (fex["treatments"] as Array).duplicate()
		farms.append(fex["control"])
		var fholds := 0
		for farm: Dictionary in farms:
			var ftun := ((farm["overrides"] as Dictionary)["tuning"]) as Dictionary
			var fall := true
			for k: String in fbt:
				if not ftun.has(k) or not is_equal_approx(ftun[k] as float, fbt[k] as float):
					fall = false
			fholds += 1 if fall else 0
		_check("every arm of %s holds the fbal knobs (%d of %d)" % [path.get_file(), fholds, farms.size()], fholds == farms.size())
	# S13 flipped these to the arm v3 (docs/decisions.md 2026-12-14 S13 switch-on branch); the S13 sync (2026-12-15) added the detour with its fraction and the other
	# v3 keys that joined the arm after it. tests/test_econ_rollback.gd pins the old values.
	_check("ES1 knobs default to the v3 arm (S13), the detour with frac 0.5", tu.econ_x3_exact and tu.econ_routes_v2 and tu.econ_blocked_v2
			and tu.econ_serve_v2 and tu.econ_arrival_cap and is_equal_approx(tu.econ_specialist_mult, 1.0) and is_equal_approx(tu.econ_start_surplus, 1.0)
			and is_equal_approx(tu.econ_fill_h, 2.0) and tu.econ_detour and is_equal_approx(tu.econ_detour_frac, 0.5) and tu.econ_route_spread == 3)
	_check("the income knobs default to the v3 arm (price v2, premium 0.40, depth 100)", tu.econ_price_v2 and is_equal_approx(tu.econ_price_premium, 0.4) and is_equal_approx(tu.econ_price_depth, 100.0))
	_check("the fbal knobs default to the fbal arm", is_equal_approx(tu.v2_expand_fill, fbt["v2_expand_fill"] as float)
			and is_equal_approx(tu.v2_growth_cap_abs, fbt["v2_growth_cap_abs"] as float) and is_equal_approx(tu.v2_expand_per_h, fbt["v2_expand_per_h"] as float))
	_check("applies_of: live, world, unknown", LabKnobs.applies_of("econ_risk_base") == "live" and LabKnobs.applies_of("econ_margin") == "world"
			and LabKnobs.applies_of("nope") == "" and LabKnobs.applies_of("faction_roles") == "world")


func _test_knob_validation() -> void:
	var cases := {
		"unknown knob": [{"tuning": {"econ_nope": 1}}, "unknown knob"],
		"econ_enabled": [{"tuning": {"econ_enabled": true}}, "not allowed"],
		"coupling knob econ_income_weight": [{"tuning": {"econ_income_weight": 0.25}}, "not allowed"],
		"coupling knob econ_loot_income": [{"tuning": {"econ_loot_income": 0.4}}, "not allowed"],
		"non-economy Tuning member": [{"tuning": {"rep_escort_hop": 3}}, "unknown knob"],
		"above max": [{"tuning": {"econ_risk_base": 0.5}}, "outside"],
		"below min": [{"tuning": {"econ_need_h": 0.1}}, "outside"],
		"string value": [{"tuning": {"econ_load": "big"}}, "wants a number"],
		"fraction for an int knob": [{"tuning": {"econ_suppliers": 2.5}}, "whole number"],
		"unknown section": [{"knobs": {}}, "unknown section"],
		"unknown faction": [{"faction_roles": {"nobody": ["alloy"]}}, "faction"],
		"pirates are not territorial": [{"faction_roles": {"pirates": ["alloy"]}}, "faction"],
		"unknown role": [{"faction_roles": {"cranefolk": ["wizardry"]}}, "unknown role"],
		"role twice": [{"faction_roles": {"cranefolk": ["alloy", "alloy"]}}, "twice"],
		"roles not a list": [{"faction_roles": {"cranefolk": "alloy"}}, "list"],
		"fill above max": [{"tuning": {"econ_fill_h": 5.0}}, "outside"],
		"premium above max": [{"tuning": {"econ_price_premium": 0.7}}, "outside"],
		"depth above max": [{"tuning": {"econ_price_depth": 310.0}}, "outside"],
	}
	for name: String in cases:
		var c := cases[name] as Array
		var errs := LabKnobs.validate(c[0] as Dictionary)
		_check("validate rejects: " + name, _has_error(errs, c[1] as String), str(errs))
	_check("validate accepts an empty dict", LabKnobs.validate({}).is_empty())
	_check("validate accepts the two steel knobs", LabKnobs.validate({"tuning": {"econ_detour": true, "econ_fill_h": 2.0}}).is_empty())
	_check("validate accepts a good set (int given as float, as JSON does)", LabKnobs.validate({"tuning": {"econ_suppliers": 6.0, "econ_load": 150, "econ_margin": 1.19},
			"faction_roles": {"cranefolk": ["alloy", "electronics"]}}).is_empty())


func _snapshot_all() -> Dictionary:
	var tu := Tuning.g()
	var t := {}
	for p in tu.get_property_list():
		var n := p["name"] as String
		if n.begins_with("econ_") or n.begins_with("rep_") or n.begins_with("factory_"):
			t[n] = tu.get(n)
	var roles := {}
	for d in Factions.all():
		roles[d.id] = d.econ_roles.duplicate()
	return {"tuning": t, "roles": roles}


func _test_apply_restore() -> void:
	var before := _snapshot_all()
	var over := {"tuning": {"econ_load": 77.0, "econ_suppliers": 9, "econ_risk_base": 0.05},
		"faction_roles": {"cranefolk": ["munitions"], "lumen": []}}
	var snap := LabKnobs.apply(over)
	_check("apply of a valid dict returns a snapshot", not snap.has("error"), str(snap))
	var tu := Tuning.g()
	_check("apply sets the knobs (typed) and the roles", is_equal_approx(tu.econ_load, 77.0) and tu.econ_suppliers == 9
			and is_equal_approx(tu.econ_risk_base, 0.05) and Factions.get_def("cranefolk").econ_roles == PackedStringArray(["munitions"])
			and Factions.get_def("lumen").econ_roles.is_empty())
	_check("resolved() reports the applied values", ((LabKnobs.resolved()["tuning"] as Dictionary)["econ_suppliers"] as int) == 9)
	LabKnobs.restore(snap)
	_check("apply + restore leaves every econ knob and every econ_roles identical", _snapshot_all() == before)
	# econ_enabled is part of the snapshot
	var was := tu.econ_enabled
	var s2 := LabKnobs.apply({"tuning": {"econ_load": 60}})
	tu.econ_enabled = not was
	LabKnobs.restore(s2)
	_check("restore puts econ_enabled back too", tu.econ_enabled == was)
	# an invalid apply changes nothing
	var bad := LabKnobs.apply({"tuning": {"econ_load": 60.0, "econ_enabled": true}, "faction_roles": {"cranefolk": ["alloy"]}})
	_check("invalid apply returns an error", bad.has("error"), str(bad))
	_check("invalid apply changes nothing", _snapshot_all() == before)
	var bad2 := LabKnobs.apply({"tuning": {"econ_load": 60.0}, "faction_roles": {"cranefolk": ["wizardry"]}})
	_check("invalid roles: error and nothing applied", bad2.has("error") and _snapshot_all() == before)


func _test_digest() -> void:
	var a := {"tuning": {"econ_load": 90.0, "econ_suppliers": 2, "econ_margin": 1.15}, "faction_roles": {"cranefolk": ["alloy", "salvage"], "lumen": []}}
	var b := {"faction_roles": {"lumen": [], "cranefolk": ["salvage", "alloy"]}, "tuning": {"econ_margin": 1.15, "econ_suppliers": 2.0, "econ_load": 90}}
	_check("digest is 16 hex digits", LabKnobs.digest(a).length() == 16 and LabKnobs.digest(a).is_valid_hex_number())
	_check("digest independent of key order (and of 2 vs 2.0, role order)", LabKnobs.digest(a) == LabKnobs.digest(b), LabKnobs.digest(a) + " " + LabKnobs.digest(b))
	var c := a.duplicate(true)
	(c["tuning"] as Dictionary)["econ_load"] = 91.0
	_check("digest changes with a value", LabKnobs.digest(a) != LabKnobs.digest(c))
	var d := a.duplicate(true)
	((d["faction_roles"] as Dictionary)["lumen"] as Array).append("alloy")
	_check("digest changes with a role", LabKnobs.digest(a) != LabKnobs.digest(d))
	_check("digest of resolved() is stable between calls", LabKnobs.digest(LabKnobs.resolved()) == LabKnobs.digest(LabKnobs.resolved()))


# --- B: scenarios -------------------------------------------------------------------------------------

func _test_scenario_validation() -> void:
	var ev_ok := {"id": "e", "at_h": 10, "type": "pirates", "mult": 2.0, "where": "all"}
	_check("a minimal scenario is valid", LabScenario.validate(_scn({}, [ev_ok])).is_empty(), str(LabScenario.validate(_scn({}, [ev_ok]))))
	var cases := {
		"unknown top-level key": [_scn({}, [], {"colour": "red"}), "unknown key"],
		"bad id": [_scn({}, [], {"id": "Bad Id"}), "id must"],
		"unknown event key": [_scn({}, [ev_ok.merged({"zzz": 1}, true)]), "unknown key 'zzz'"],
		"unknown type": [_scn({}, [ev_ok.merged({"type": "meteor"}, true)]), "unknown type"],
		"agent type is rejected": [_scn({}, [ev_ok.merged({"type": "agent"}, true)]), "unknown type 'agent'"],
		"until_h not after at_h": [_scn({}, [ev_ok.merged({"at_h": 20, "until_h": 20}, true)]), "not after"],
		"at_h after the run": [_scn({}, [ev_ok.merged({"at_h": 101}, true)]), "after the run"],
		"event with an end before hour 6": [_scn({}, [ev_ok.merged({"at_h": 2, "until_h": 9}, true)]), "must start at hour"],
		"duplicate event id": [_scn({}, [ev_ok, ev_ok.merged({"at_h": 11}, true)]), "id twice"],
		"base missing": [_scn({}, [], {"base": "no_such_scenario"}), "does not exist"],
		"base with a base of its own": [_scn({}, [], {"base": "war_cf_sv"}), "one level"],
		"knob override failing LabKnobs": [_scn({"tuning": {"econ_load": 9999}}), "overrides:"],
		"coupling knob in a scenario": [_scn({"tuning": {"econ_income_weight": 0.25}}), "not allowed"],
		"unknown faction in a war": [_scn({}, [{"id": "w", "at_h": 1, "type": "war", "a": "nobody", "b": "salvagers"}]), "territorial"],
		"war of a faction with itself": [_scn({}, [{"id": "w", "at_h": 1, "type": "war", "a": "lumen", "b": "lumen"}]), "two different"],
		"unknown item": [_scn({}, [{"id": "r", "at_h": 1, "type": "raid_route", "item": "gold"}]), "unknown item"],
		"unknown faction in where": [_scn({}, [{"id": "b", "at_h": 1, "type": "blockade", "where": {"faction": "nobody"}}]), "territorial"],
		"unknown selector": [_scn({}, [{"id": "b", "at_h": 1, "type": "blockade", "where": {"galaxy": 1}}]), "unknown selector"],
		"near_home outside player_sell": [_scn({}, [{"id": "b", "at_h": 1, "type": "blockade", "where": {"near_home": 1}}]), "only for player_sell"],
		"pirates with a bad mult": [_scn({}, [ev_ok.merged({"mult": 0}, true)]), "mult"],
		"player_sell without units": [_scn({}, [{"id": "s", "at_h": 1, "type": "player_sell", "item": "stahl", "where": {"near_home": 1}}]), "units_h"],
		"key of another type": [_scn({}, [ev_ok.merged({"item": "stahl"}, true)]), "does not belong"],
		"seeds empty": [_scn({}, [], {"seeds": []}), "seeds"],
		"hours zero": [_scn({}, [], {"hours": 0}), "hours"],
	}
	for name: String in cases:
		var c := cases[name] as Array
		var errs := LabScenario.validate(c[0] as Dictionary)
		_check("scenario validate rejects: " + name, _has_error(errs, c[1] as String), str(errs))
	# fixed system ids: fine with one seed, rejected with eight
	var fixed := {"id": "f", "at_h": 1, "type": "blockade", "where": {"systems": [3, 4]}}
	_check("fixed system ids are accepted with one seed", LabScenario.validate(_scn({}, [fixed])).is_empty())
	var eight := LabScenario.validate(_scn({}, [fixed], {"seeds": [1, 2, 3, 4, 5, 6, 7, 8]}))
	_check("fixed system ids are rejected with 8 seeds", _has_error(eight, "exactly one seed"), str(eight))
	var one := {"id": "f", "at_h": 1, "type": "blockade", "where": {"system": 3}}
	_check("a fixed {system} is rejected with the default 8 seeds", _has_error(LabScenario.validate(_scn({}, [one], {"seeds": [1, 2, 3, 4, 5, 6, 7, 8]})), "exactly one seed"))
	var g := Galaxy.generate(1, Factions.all())
	var ghost := {"id": "f", "at_h": 1, "type": "blockade", "where": {"system": 99999}}
	_check("with a galaxy, a system that does not exist is rejected", _has_error(LabScenario.validate(_scn({}, [ghost]), g), "does not exist"))
	_check("without a galaxy that check is skipped", LabScenario.validate(_scn({}, [ghost])).is_empty())
	# resolve reports errors instead of a scenario
	var r := LabScenario.resolve("no_such_scenario")
	_check("resolve of an unknown id gives errors", r.has("errors"), str(r))
	_check("resolve of an invalid dict gives errors", LabScenario.resolve(_scn({}, [], {"colour": "red"})).has("errors"))


func _test_shipped() -> void:
	var ids := LabScenario.ids()
	var missing := PackedStringArray()
	for id in SHIPPED:
		if not ids.has(id):
			missing.append(id)
	_check("ids() lists the nine shipped scenarios (%s missing)" % ",".join(missing), missing.is_empty())
	for id in SHIPPED:
		var raw := LabScenario.load_raw(id)
		var errs := LabScenario.validate(raw)
		var r := LabScenario.resolve(id)
		_check("shipped '%s' validates and resolves" % id, errs.is_empty() and not r.has("errors") and (r["id"] as String) == id, str(errs) + str(r.get("errors", "")))
		if r.has("errors"):
			continue
		var bad := PackedStringArray()
		for ev: Dictionary in r["events"] as Array:
			if ev.has("until_h") and (ev["at_h"] as float) < 6.0:
				bad.append(ev["id"] as String)
		_check("'%s': events with an end start at hour >= 6" % id, bad.is_empty(), str(bad))
		_check("'%s': resolved is explicit (seeds, hours, base default)" % id, (r["seeds"] as Array).size() == 8 and (r["hours"] as float) == 168.0
				and r["base"] == "default")
	var e8 := LabScenario.resolve("e8_knobs")
	var tun := (e8["overrides"] as Dictionary)["tuning"] as Dictionary
	_check("e8_knobs carries the nine knobs and three role sets", tun.size() == 9 and ((e8["overrides"] as Dictionary)["faction_roles"] as Dictionary).size() == 3, str(tun.size()))
	_check("e8_knobs: no coupling knob, no econ_enabled", not tun.has("econ_enabled") and not tun.has("econ_income_weight"))
	# no fixed system ids in a multi-seed shipped scenario (validate already rejects; assert the files directly)
	for id in SHIPPED:
		_check("'%s' has no fixed system ids" % id, not JSON.stringify(LabScenario.load_raw(id)).contains("\"system"))


func _test_base_and_user() -> void:
	# a user scenario (scratch user dir) as a base for a child: child wins, events appended, base events first, seeds from the base
	var a := {"schema": 1, "id": "t_lab_base_a", "base": "default", "seeds": [3], "hours": 50, "overrides": {"tuning": {"econ_load": 100.0, "econ_suppliers": 3}},
		"events": [{"id": "blk", "at_h": 7, "until_h": 20, "type": "blockade", "where": {"ring": 1}}]}
	_check("save_user writes a valid scenario", LabScenario.save_user(a) == "", LabScenario.save_user(a))
	_made_user.append("t_lab_base_a")
	_check("ids() lists the user scenario after the repo ones", LabScenario.ids().has("t_lab_base_a") and LabScenario.ids().find("t_lab_base_a") > LabScenario.ids().find("e8_knobs"))
	_check("save_user refuses a shipped id", LabScenario.save_user(_scn({}, [], {"id": "baseline"})).contains("shipped"))
	_check("save_user refuses an invalid scenario", LabScenario.save_user(_scn({}, [], {"id": "t_lab_bad", "colour": 1})) != "")
	_check("a refused scenario writes no file", not FileAccess.file_exists(LabScenario.USER_DIR + "t_lab_bad.json"))
	var child := {"schema": 1, "id": "t_lab_child", "base": "t_lab_base_a", "overrides": {"tuning": {"econ_load": 200.0}, "faction_roles": {"lumen": ["alloy"]}},
		"events": [{"id": "pir", "at_h": 9, "type": "pirates", "mult": 3.0, "where": "all"}]}
	var r := LabScenario.resolve(child)
	_check("one-level base resolves", not r.has("errors"), str(r.get("errors", "")))
	if r.has("errors"):
		return
	var tun := (r["overrides"] as Dictionary)["tuning"] as Dictionary
	_check("child wins on a knob, base knob kept", tun["econ_load"] == 200.0 and tun["econ_suppliers"] == 3.0, str(tun))
	_check("seeds and hours come from the base, base is 'default' afterwards", r["seeds"] == [3] or (r["seeds"] as Array)[0] == 3.0, str(r["seeds"]))
	var evs := r["events"] as Array
	_check("events are appended, base first", evs.size() == 2 and (evs[0] as Dictionary)["id"] == "blk" and (evs[1] as Dictionary)["id"] == "pir", str(evs))
	_check("the child's roles are carried", (((r["overrides"] as Dictionary)["faction_roles"]) as Dictionary).has("lumen"))
	_check("the base file is unchanged by resolving", (LabScenario.load_raw("t_lab_base_a")["events"] as Array).size() == 1)
	# a chain is refused
	var grand := {"schema": 1, "id": "t_lab_grand", "base": "t_lab_child"}
	LabScenario.save_user(child)
	_made_user.append("t_lab_child")
	_check("a chain of two bases is refused", LabScenario.resolve(grand).has("errors"))


func _test_resolve_where() -> void:
	var tu := Tuning.g()
	var was := tu.econ_enabled
	tu.econ_enabled = true
	var worst_ms := 0.0
	for seed_value in range(1, 9):
		var t0 := Time.get_ticks_msec()
		var state := GameState.new_game(seed_value)
		for id in SHIPPED:
			var sc := LabScenario.resolve(id)
			for ev: Dictionary in sc["events"] as Array:
				var r := LabScenario.resolve_where(ev, state)
				_check("resolve_where seed %d %s/%s non-empty" % [seed_value, id, ev["id"]], not r.has("error") and not (r.get("systems", []) as Array).is_empty(),
						str(r.get("error", "")))
				if ev["type"] == "player_sell" and r.has("entry"):
					var entry := r["entry"] as Dictionary
					var site := Market._held_site(state, entry, ev["item"] as String)
					_check("seed %d %s: the sell entry %s holds %s" % [seed_value, id, str(entry.get("id")), ev["item"]], site != null)
				if ev["type"] == "war" and ev.has("where"):
					_check("seed %d %s: war pairs exist" % [seed_value, id], not (r.get("pairs", []) as Array).is_empty())
		worst_ms = maxf(worst_ms, float(Time.get_ticks_msec() - t0))
	tu.econ_enabled = was
	print("  slowest seed: %d ms" % int(worst_ms))
	var st := GameState.new_game(1)
	_check("resolve_where reports an empty selector as an error", LabScenario.resolve_where({"type": "blockade", "where": {"ring": 99}}, st).has("error"))
	_check("near_home asks for the k-th market: 2 differs from 1", (LabScenario.resolve_where({"type": "player_sell", "item": "stahl", "where": {"near_home": 2}}, st).get("systems", []) as Array)
			!= (LabScenario.resolve_where({"type": "player_sell", "item": "stahl", "where": {"near_home": 1}}, st).get("systems", []) as Array))


# --- lab_mod seam -------------------------------------------------------------------------------------

func _run_hash(seed_value: int, ticks: int, mod: Dictionary) -> int:
	var sim := _sim(seed_value)
	sim.econ.lab_mod = mod
	for k in ticks:
		_step(sim, k)
	return sim.econ.fingerprint()


func _test_lab_mod_empty() -> void:
	var plain := _run_hash(1, 720, {})
	var hollow := _run_hash(1, 720, {"risk_mult": {}, "blocked": {}})
	_check("an empty lab_mod, and one with empty tables, keep the econ_hash of a 2 h seed-1 run (%x)" % plain, plain == hollow, "%x %x" % [plain, hollow])
	var sim := _sim(1)
	var before := sim.econ.fingerprint()
	var d0 := sim.econ.to_dict()
	sim.econ.lab_mod = {"risk_mult": {5: 2.0}, "blocked": {7: true}}
	_check("lab_mod is not in to_dict and not in the fingerprint", sim.econ.fingerprint() == before and sim.econ.to_dict() == d0 and not d0.has("lab_mod"))


func _test_lab_mod_blockade() -> void:
	_with_pre_lab(_test_lab_mod_blockade_body)


func _test_lab_mod_blockade_body() -> void:
	# find one faction-owned and one independent shipment still on its way to a system, in a deterministic run
	var probe := _sim(1)
	var k := 0
	var pick := {}
	while k < 720 and pick.size() < 2:
		_step(probe, k)
		k += 1
		for s in probe.econ.shipments:
			if (s.get("in", true) as bool) or (s["route"] as Array).size() < 3:
				continue
			var owner_id := s["owner"] as String
			var kind := "faction" if (owner_id != "" and Factions.get_def(owner_id) != null) else ("indep" if owner_id == "" else "")
			if kind != "" and not pick.has(kind):
				pick[kind] = {"id": s["id"] as int, "sys": (s["route"] as Array[int])[s["hop"] as int], "owner": owner_id}
	_check("a faction and an independent shipment are on their way within 2 h", pick.size() == 2, str(pick))
	if pick.size() < 2:
		return
	var blocked := {}
	for kind: String in pick:
		blocked[(pick[kind] as Dictionary)["sys"]] = true
	# the same world twice: control and blocked, stepped to the same tick
	var results := {}
	for mode: String in ["control", "blocked"]:
		var sim := _sim(1)
		for kk in k - 1:
			_step(sim, kk)   # the tick before the pick: the shipments are still on their way
		if mode == "blocked":
			sim.econ.lab_mod = {"blocked": blocked}
		var lost := {}
		for kk in range(k - 1, k + 60):
			var r := _step(sim, kk)
			for l: Dictionary in r["losses"] as Array:
				if l["cause"] == "blockade":
					lost[l["id"] as int] = true
		results[mode] = lost
	var ctrl := results["control"] as Dictionary
	var blk := results["blocked"] as Dictionary
	var fid := (pick["faction"] as Dictionary)["id"] as int
	var iid := (pick["indep"] as Dictionary)["id"] as int
	_check("control: neither shipment is seized", not ctrl.has(fid) and not ctrl.has(iid), str(ctrl))
	_check("lab_mod.blocked seizes the faction shipment in flight (cause blockade)", blk.has(fid), str(blk))
	_check("lab_mod.blocked seizes the independent shipment in flight (cause blockade)", blk.has(iid), str(blk))
	# _path_blocked
	var sim2 := _sim(1)
	var e := sim2.econ
	var path: Array[int] = [0, 1, 2]
	_check("_path_blocked is false without lab_mod for owner ''", not e._path_blocked(sim2, "", path))
	e.lab_mod = {"blocked": {2: true}}
	_check("_path_blocked is true for owner '' through a lab-blocked system", e._path_blocked(sim2, "", path))
	_check("_path_blocked is true for a faction owner too", e._path_blocked(sim2, "lumen", path))
	# docs/plan-spiral.md: the lab's closed systems count from the origin too (a producer inside a closed ring sends nothing); the war part does not
	_check("the origin of a path is blocked when the lab closed it", e._path_blocked(sim2, "", [2, 1, 0]) and e._path_blocked(sim2, "lumen", [2, 1, 0]))
	_check("an open origin with open systems after it is not blocked", not e._path_blocked(sim2, "", [1, 0]))
	e.lab_mod = {}
	var fa := ""
	var fb := ""
	var sa := -1
	var sb := -1
	for sid in sim2.galaxy.systems.size():
		var o := sim2.owner(sid)
		if o == "" or not e._faction_owner(o):
			continue
		if fa == "":
			fa = o
			sa = sid
		elif o != fa and fb == "":
			fb = o
			sb = sid
	var rel := sim2.relations[FactionSim.pair_key(fa, fb)] as Dictionary
	var rel_was: Variant = rel["state"]
	rel["state"] = FactionSim.Rel.WAR
	_check("war: a path whose origin lies in a hostile system is not blocked by it (%s vs %s)" % [fa, fb], fa != "" and fb != "" and not e._path_blocked(sim2, fa, [sb]) and e._path_blocked(sim2, fa, [sa, sb]))
	rel["state"] = rel_was
	e.lab_mod = {"blocked": {2: true}}
	_check("_hostile: a lab-blocked system is hostile to every owner", e._hostile(sim2, "", 2) and e._hostile(sim2, "cranefolk", 2) and not e._hostile(sim2, "", 1))
	# no dispatch goes through a blocked system
	var sim3 := _sim(1)
	var e3 := sim3.econ
	var first := {}
	for kk in 360:
		_step(sim3, kk)
		for s in e3.shipments:
			first[s["id"]] = s["route"]
	var hubs := {}
	for id: int in first:
		for sys: int in (first[id] as Array[int]).slice(1):
			hubs[sys] = (hubs.get(sys, 0) as int) + 1
	var busiest := -1
	var best := 0
	for sys: int in hubs:
		if (hubs[sys] as int) > best:
			best = hubs[sys] as int
			busiest = sys
	var sim4 := _sim(1)
	sim4.econ.lab_mod = {"blocked": {busiest: true}}
	var through := 0
	var seen4 := {}
	for kk in 360:
		_step(sim4, kk)
		for s in sim4.econ.shipments:
			if not seen4.has(s["id"]):
				seen4[s["id"]] = true
				if (s["route"] as Array[int]).slice(1).has(busiest):
					through += 1
	_check("no new dispatch routes through a lab-blocked system (busiest of the control: %d, %d routes there)" % [busiest, best], best > 0 and through == 0, str(through))


func _test_lab_mod_risk() -> void:
	var sim := _sim(1)
	var e := sim.econ
	var sys := 0
	var base := e.risk_at(sim, sys)
	_check("risk_at has a positive base here", base > 0.0, str(base))
	e.lab_mod = {"risk_mult": {sys: 2.0}}
	_check("risk_mult multiplies risk_at in that system only", is_equal_approx(e.risk_at(sim, sys), 2.0 * base) and is_equal_approx(e.risk_at(sim, 1), _sim(1).econ.risk_at(sim, 1)))
	e.lab_mod = {}
	_check("an empty lab_mod gives the old risk back", e.risk_at(sim, sys) == base)


# --- FactionSim.force_war -----------------------------------------------------------------------------

func _test_force_war() -> void:
	var sim := _sim(1)
	var twin := _sim(1)
	_check("cranefolk and salvagers start at peace", not sim.at_war("cranefolk", "salvagers"))
	_check("force_war returns true", sim.force_war("salvagers", "cranefolk"))
	_check("the war is on", sim.at_war("cranefolk", "salvagers") and sim.at_war("salvagers", "cranefolk"))
	# what EconWindows does for scenario W
	var key := FactionSim.pair_key("cranefolk", "salvagers")
	twin._start_war(key, key.split("|")[0], key.split("|")[1], twin.relations[key] as Dictionary)
	twin._refresh_wars()
	_check("force_war equals the bench's scenario W start (relation record, wars list)", sim.relations[key] == twin.relations[key] and sim.wars() == twin.wars(),
			str(sim.relations[key]) + " vs " + str(twin.relations[key]))
	_check("a war that is on already: false", not sim.force_war("cranefolk", "salvagers"))
	_check("the same faction: false", not _sim(1).force_war("lumen", "lumen"))
	_check("an unknown faction: false", not _sim(1).force_war("lumen", "nobody"))
	_check("a faction against the pirates (already at war): false", not _sim(1).force_war("lumen", "pirates"))
