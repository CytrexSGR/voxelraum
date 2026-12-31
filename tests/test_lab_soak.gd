extends SceneTree
## Soak layer A (docs/plan-sandbox-track.md row S1): `LabSoak` (the faction-side numbers of a lab run, the A flags, the nightly summary)
## and the sink volume of `EconSim`. Guards the definitions and the file shapes, not the balance numbers.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_lab_soak.gd

const SOAK_KEYS: Array[String] = ["schema", "hours", "faction_hash", "conservation_error", "sink_units", "production_units", "sink_share",
	"band_pct", "band_cap_pct", "dominance_pct", "dead_longest_h", "first_flip_h", "flips", "flips_per_h", "owned_total_pct",
	"resources_out_of_range", "resources_stuck_max_h", "raids", "raids_per_h", "pirate_systems", "days", "x1_days", "x2_days", "x3_days",
	"spiral", "samples", "power_ratio", "build", "territory", "pass"]

var _failed := 0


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
	var t0 := Time.get_ticks_msec()
	_test_definitions()
	_test_summary_shapes()
	print("  definitions, summary ", Time.get_ticks_msec() - t0, " ms")
	t0 = Time.get_ticks_msec()
	_test_parity_with_bench()
	print("  parity with the bench ", Time.get_ticks_msec() - t0, " ms")
	t0 = Time.get_ticks_msec()
	_test_determinism_and_keys()
	_test_sink()
	print("  determinism, sink ", Time.get_ticks_msec() - t0, " ms")
	t0 = Time.get_ticks_msec()
	_test_territory()
	print("  territory block ", Time.get_ticks_msec() - t0, " ms")
	_test_experiment_file()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _scn(hours: float, events: Array = [], tuning: Dictionary = {}) -> Dictionary:
	return LabScenario.resolve({"id": "soak_test", "seeds": [1], "hours": hours, "overrides": {"tuning": tuning}, "events": events})


func _world(scn: Dictionary, seed_value: int, hours: float) -> LabWorld:
	var w := LabWorld.create(scn, seed_value, 600.0)
	if w.error == "":
		w.run_hours(hours)
	return w


# --- definitions ---------------------------------------------------------------------------------------------

func _test_definitions() -> void:
	# cap-aware band: start 20, cap 84 -> in band from 8 up to 84 (the old band stops at 50)
	_check("band: a faction at its cap is in", LabSoak.band_cap_ok(84.0, 20.0, 84.0))
	_check("band: 60 of cap 84 is in (old band: out)", LabSoak.band_cap_ok(60.0, 20.0, 84.0) and 60.0 / 20.0 > LabSoak.BAND_HI)
	_check("band: under 0.4 x start is out", not LabSoak.band_cap_ok(7.9, 20.0, 84.0))
	_check("band: above the cap is out", not LabSoak.band_cap_ok(84.5, 20.0, 84.0))
	_check("band: cap below 2.5 x start keeps the 2.5 edge", LabSoak.band_cap_ok(45.0, 20.0, 30.0) and not LabSoak.band_cap_ok(50.5, 20.0, 30.0))
	var good := {"conservation_error": 1.0e-12, "band_cap_pct": 95.0, "dominance_pct": 10.0, "dead_longest_h": 0.0, "first_flip_h": 3.0,
		"flips_per_h": 0.3, "owned_total_pct": 100.0, "resources_out_of_range": 0, "resources_stuck_max_h": 0.0, "raids_per_h": 8.0,
		"spiral": false, "x2_days": 7, "days": 7}
	var j := LabSoak.judge(good)
	var all_green := true
	for a in LabSoak.A_IDS:
		all_green = all_green and (j[a] as bool)
	_check("judge: a good record is green on every flag (%s)" % str(j), all_green and j.size() == LabSoak.A_IDS.size())
	var cases := {"A1": {"conservation_error": 1.0e-5}, "A3": {"band_cap_pct": 89.0}, "A4": {"dominance_pct": 26.0},
		"A5": {"dead_longest_h": 2.2}, "A6": {"first_flip_h": 7.0}, "A7": {"raids_per_h": 3.9}, "A8_seed": {"spiral": true}}
	for a: String in cases:
		var r := good.duplicate()
		r.merge(cases[a] as Dictionary, true)
		var jj := LabSoak.judge(r)
		var only := true
		for b in LabSoak.A_IDS:
			only = only and ((jj[b] as bool) == (b != a))
		_check("judge: only %s turns red on %s" % [a, str(cases[a])], only, str(jj))
	var nf := good.duplicate()
	nf["first_flip_h"] = null
	_check("judge: no flip at all fails A6", not (LabSoak.judge(nf)["A6"] as bool))
	var r2 := good.duplicate()
	r2["x2_days"] = 6
	_check("judge: X2 short of one day fails A8_seed", not (LabSoak.judge(r2)["A8_seed"] as bool))
	_check("judge: the plan's A8 is not a per-seed flag", not LabSoak.judge(good).has("A8"))
	var r3 := good.duplicate()
	r3["resources_out_of_range"] = 1
	_check("judge: a resource out of range fails A6", not (LabSoak.judge(r3)["A6"] as bool))


# --- the nightly summary -------------------------------------------------------------------------------------

func _row(econ: String, fac: String, extra := {}) -> Dictionary:
	var soak := {"schema": 1, "faction_hash": fac, "conservation_error": 0.0, "sink_units": 0.0, "production_units": 1000.0, "sink_share": 0.0,
		"band_pct": 80.0, "band_cap_pct": 95.0, "dominance_pct": 10.0, "dead_longest_h": 0.0, "first_flip_h": 2.0, "flips": 20, "flips_per_h": 0.12,
		"owned_total_pct": 100.0, "resources_out_of_range": 0, "resources_stuck_max_h": 0.0, "raids": 1300, "raids_per_h": 7.7,
		"pirate_systems": {"start": 6, "min": 5, "max": 7, "last": 6, "mean": 6.0}, "days": 7, "x1_days": 7, "x2_days": 7, "x3_days": 6,
		"spiral": false, "samples": 10081, "power_ratio": {}}
	soak.merge(extra, true)
	soak["pass"] = LabSoak.judge(soak)
	return {"status": "ok", "econ_hash": econ, "seed": 1, "soak": soak, "perf": {"wall_s": 50.0}, "survived_days": 7, "violations": []}


## The plan's A8 (X1 and X3 on >= 50/56 seed-days, X2 on all, no spiral) is an arm verdict: green seeds alone never make it green.
func _a8_verdict() -> void:
	var meta := {"date": "2026-12-12", "commit": "abc1234", "knobs_on": []}
	var det := {"arm": "winner_calm", "seed": 1, "same": true}
	# seeds green on A8_seed (no spiral, X2 on all days) but X3 at 6/7 days: red
	var red3 := {"winner_calm": {1: _row("e1", "f1"), 2: _row("e2", "f2")}}
	var s3 := LabSoak.night_summary(red3, "winner_calm", meta, det, {})
	var b3 := (s3["arms"] as Dictionary)["winner_calm"] as Dictionary
	var g3 := b3["green"] as Dictionary
	_check("A8: seeds green but X3 red gives A8 red", g3["A8_seed"] == true and b3["x3_ok"] == false and g3["A8"] == false, str(g3))
	_check("A8: the headline copies the combined verdict", ((s3["headline"] as Dictionary)["control_green"] as Dictionary)["A8"] == false)
	# X1 red (0 of 7 days) while the seeds stay green
	var red1 := {"winner_calm": {1: _row("e1", "f1", {"x1_days": 0, "x3_days": 7}), 2: _row("e2", "f2", {"x1_days": 0, "x3_days": 7})}}
	var b1 := (LabSoak.night_summary(red1, "winner_calm", meta, det, {})["arms"] as Dictionary)["winner_calm"] as Dictionary
	_check("A8: seeds green but X1 red gives A8 red", (b1["green"] as Dictionary)["A8_seed"] == true and b1["x1_ok"] == false
		and (b1["green"] as Dictionary)["A8"] == false)
	# everything green
	var all := {"winner_calm": {1: _row("e1", "f1", {"x3_days": 7}), 2: _row("e2", "f2", {"x3_days": 7})}}
	var ba := (LabSoak.night_summary(all, "winner_calm", meta, det, {})["arms"] as Dictionary)["winner_calm"] as Dictionary
	_check("A8: X1, X2, X3 and the seeds green gives A8 green", (ba["green"] as Dictionary)["A8"] == true)
	# a spiral on one seed: A8 red even with all X green
	var spi := {"winner_calm": {1: _row("e1", "f1", {"x3_days": 7, "spiral": true}), 2: _row("e2", "f2", {"x3_days": 7})}}
	var bs := (LabSoak.night_summary(spi, "winner_calm", meta, det, {})["arms"] as Dictionary)["winner_calm"] as Dictionary
	_check("A8: a spiral on one seed gives A8 red", (bs["green"] as Dictionary)["A8"] == false and (bs["green"] as Dictionary)["A8_seed"] == false)


func _test_summary_shapes() -> void:
	var meta := {"date": "2026-12-12", "commit": "abc1234", "knobs_on": []}
	var arms := {"winner_calm": {1: _row("e1", "f1"), 2: _row("e2", "f2", {"sink_share": 0.02})},
		"war_ring1": {1: _row("e3", "f3", {"dominance_pct": 40.0}), 2: {"status": "failed", "error": "godot exit 1"}}}
	var det := {"arm": "winner_calm", "seed": 1, "same": true}
	var s := LabSoak.night_summary(arms, "winner_calm", meta, det, {})
	_check("summary: a failed run makes the night failed", s["status"] == "failed" and s["runs"] == 4 and s["runs_ok"] == 3, str(s["status"]))
	var cb := (s["arms"] as Dictionary)["winner_calm"] as Dictionary
	_check("summary: control sink share above 1 percent turns A1 red for that seed only",
		(((cb["seeds"] as Dictionary)["1"] as Dictionary)["pass"] as Dictionary)["A1"] == true
		and (((cb["seeds"] as Dictionary)["2"] as Dictionary)["pass"] as Dictionary)["A1"] == false, str(cb["pass_seeds"]))
	_check("summary: pass_seeds counts", (cb["pass_seeds"] as Dictionary)["A1"] == 1 and (cb["pass_seeds"] as Dictionary)["A3"] == 2)
	_check("summary: X1 and X3 seed-day shares (14/14 and 12/14 against 50/56)", cb["x1_ok"] == true and cb["x3_ok"] == false and cb["seed_days"] == 14,
		"%s %s %s" % [str(cb["x1_ok"]), str(cb["x3_ok"]), str(cb["seed_days"])])
	var wb := (s["arms"] as Dictionary)["war_ring1"] as Dictionary
	_check("summary: the stress arm does not carry the sink rule", (((wb["seeds"] as Dictionary)["1"] as Dictionary)["pass"] as Dictionary)["A1"] == true)
	_check("summary: a failed seed has its error and no flags", (((wb["seeds"] as Dictionary)["2"]) as Dictionary).get("error", "") == "godot exit 1")
	_check("summary: A4 red seed counted", (wb["pass_seeds"] as Dictionary)["A4"] == 0 and (wb["green"] as Dictionary)["A4"] == false)
	_check("summary: headline holds the rerun record and the control flags", (s["headline"] as Dictionary)["A2_rerun_same"] == true
		and (s["headline"] as Dictionary).has("control_green"))
	_a8_verdict()
	_check("summary: first night has no diff", (s["diff"] as Dictionary)["first_night"] == true)
	# JSON round trip keeps the shape (the file is written with JSON.stringify and read back next night)
	var back: Variant = JSON.parse_string(JSON.stringify(s))
	_check("summary: JSON round trip", back is Dictionary and ((back as Dictionary)["arms"] as Dictionary).size() == 2)
	# next night: same commit, one hash changed (a determinism break) and one flag turned
	var prev := back as Dictionary
	var arms2 := {"winner_calm": {1: _row("e1", "f1"), 2: _row("e2", "fX", {"sink_share": 0.0})},
		"war_ring1": {1: _row("e3", "f3", {"dominance_pct": 40.0}), 2: _row("e4", "f4")}}
	var s2 := LabSoak.night_summary(arms2, "winner_calm", {"date": "2026-12-13", "commit": "abc1234", "knobs_on": []}, det, prev)
	var d2 := s2["diff"] as Dictionary
	_check("diff: against the night before", d2["against"] == "2026-12-12" and d2["first_night"] == false, str(d2))
	_check("diff: a changed hash on the same commit is a determinism break", d2["nondeterminism"] == true and d2["hash_changes"] == 1, str(d2["hash_changes_sample"]))
	var turned := false
	for c: Variant in d2["flag_changes_sample"] as Array:
		var cd := c as Dictionary
		turned = turned or (cd["arm"] == "winner_calm" and cd["a"] == "A1" and cd["from"] == false and cd["to"] == true)
	_check("diff: the flag that turned is listed", turned, str(d2["flag_changes_sample"]))
	var s3 := LabSoak.night_summary(arms2, "winner_calm", {"date": "2026-12-13", "commit": "def5678", "knobs_on": []}, det, prev)
	_check("diff: another commit explains changed hashes", (s3["diff"] as Dictionary)["nondeterminism"] == false)
	var sk := LabSoak.skipped_summary("lock held", {"date": "2026-12-14"}, s2)
	_check("skipped: a night without a run is one summary", sk["status"] == "skipped" and sk["reason"] == "lock held" and (sk["diff"] as Dictionary)["against"] == "2026-12-13")
	var after_skip := LabSoak.night_summary(arms2, "winner_calm", {"date": "2026-12-15", "commit": "abc1234", "knobs_on": []}, det, sk)
	_check("diff: after a skipped night there is nothing to compare", (after_skip["diff"] as Dictionary).get("hash_changes", 0) == 0)


# --- a real run ----------------------------------------------------------------------------------------------

## 20 h of seed 1: the faction-side numbers equal the bench's (the lab's faction sim sees the same ctx and the economy does not feed it).
func _test_parity_with_bench() -> void:
	var run := SimBench.run(1, 20.0, 5, false, "")
	var m := SimBench.seed_metrics(run)
	var scn := LabScenario.resolve("baseline")
	scn["hours"] = 20.0
	var w := _world(scn, 1, 20.0)
	_check("parity: world created", w.error == "", w.error)
	var rec := w.run_json()["soak"] as Dictionary
	var pairs := [["raids_per_h", "pirate_raids_per_h"], ["flips_per_h", "flips_per_h"], ["band_pct", "faction_band_pct"],
		["dominance_pct", "dominance_pct"], ["owned_total_pct", "owned_total_pct"], ["resources_stuck_max_h", "resources_stuck_max_h"],
		["resources_out_of_range", "resources_out_of_range"]]
	for p: Array in pairs:
		var got := float(rec[p[0]] as float) if rec[p[0]] is float else float(rec[p[0]] as int)
		var want := float(m[p[1]] as float) if m[p[1]] is float else float(m[p[1]] as int)
		_check("parity: %s equals the bench's %s (%s)" % [p[0], p[1], str(want)], absf(got - want) <= 1.0e-9, "lab %s bench %s" % [str(got), str(want)])
	_check("parity: faction hash equals the bench's sim hash", rec["faction_hash"] == "%016x" % (run["sim_hash"] as int),
		"%s vs %016x" % [rec["faction_hash"], run["sim_hash"] as int])
	_check("parity: the cap-aware band is never below the old band", (rec["band_cap_pct"] as float) >= (rec["band_pct"] as float))
	_check("parity: 20 h at 60 s is 1201 samples", rec["samples"] == 1201, str(rec["samples"]))
	var ps := rec["pirate_systems"] as Dictionary
	_check("parity: pirates hold nests", (ps["min"] as int) > 0 and (ps["max"] as int) >= (ps["min"] as int), str(ps))
	w.close()


func _test_determinism_and_keys() -> void:
	var a := _world(_scn(6.0), 3, 6.0)
	var b := _world(_scn(6.0), 3, 6.0)
	var ja := a.run_json()
	var jb := b.run_json()
	b.close()
	_check("soak: same seed, same soak block byte for byte", JSON.stringify(ja["soak"]) == JSON.stringify(jb["soak"]))
	var rec := ja["soak"] as Dictionary
	var keys: Array = rec.keys()
	keys.sort()
	var want := SOAK_KEYS.duplicate()
	want.sort()
	_check("soak: record keys", keys == want, str(keys))
	var pass_keys: Array = (rec["pass"] as Dictionary).keys()
	pass_keys.sort()
	var want_pass := LabSoak.A_IDS.duplicate()
	want_pass.sort()
	_check("soak: one flag per A id", pass_keys == want_pass, str(pass_keys))
	var row := LabSoak.seed_row(ja)
	_check("soak: seed_row of a good run carries hashes and flags", row["status"] == "ok" and str(row["econ_hash"]).length() == 16
		and str(row["faction_hash"]).length() == 16 and (row["pass"] as Dictionary).size() == LabSoak.A_IDS.size())
	var stale := ja.duplicate(true)
	((stale["soak"] as Dictionary)["pass"] as Dictionary).clear()
	((stale["soak"] as Dictionary)["pass"] as Dictionary)["A8"] = true
	var srow := LabSoak.seed_row(stale)
	var skeys: Array = (srow["pass"] as Dictionary).keys()
	skeys.sort()
	_check("soak: seed_row judges from the numbers, stored flags of an older judge do not count", skeys == want_pass, str(skeys))
	_check("soak: a run without the soak block is a failed row", LabSoak.seed_row({"status": "ok"}).has("error"))
	a.close()


## The `territory` block (fbal step 1): read-only, it explains owned_total_pct and the A4 verdict. owned_total_pct is exactly
## 100 x (1 + expansions / start_owned): pirate systems never change hands and a flip between factions leaves the total alone.
func _test_territory() -> void:
	var w := _world(_scn(48.0), 17, 48.0)
	_check("territory: world created", w.error == "", w.error)
	var js := w.run_json()
	var rec := js["soak"] as Dictionary
	var tr := rec["territory"] as Dictionary
	var start_sum := 0
	var end_sum := 0
	var exp_sum := 0
	var flips_sum := 0
	var fs := tr["factions"] as Dictionary
	for f: Variant in fs:
		var row := fs[f] as Dictionary
		start_sum += int(_n(row["start_owned"]))
		end_sum += int(_n(row["end_owned"]))
		exp_sum += int(_n(row["expansions"]))
		flips_sum += int(_n(row["conquests"]))
		_check("territory: %s start_owned equals FactionState.start_systems" % f,
			int(_n(row["start_owned"])) == w.state.sim.faction_state(str(f)).start_systems, str(row))
		var ps := _n(row["peace_share"])
		_check("territory: %s peace_share in 0..1" % f, ps >= 0.0 and ps <= 1.0, str(row))
	_check("territory: start_owned is the sum over the territorial factions", int(_n(tr["start_owned"])) == start_sum, str(tr))
	_check("territory: end_owned is the sum over the territorial factions", int(_n(tr["end_owned"])) == end_sum, str(tr))
	var sim_exp := int(_n(w.state.sim.stats.get("expansions", 0)))
	_check("territory: expansions agree with the sim's own counter", exp_sum == int(_n(tr["expansions"])) and exp_sum == sim_exp,
		"%d vs %d" % [exp_sum, sim_exp])
	_check("territory: expansions + conquests are the flips", exp_sum + flips_sum == int(_n(rec["flips"])),
		"%d + %d vs %s" % [exp_sum, flips_sum, str(rec["flips"])])
	var want_pct := 100.0 * (1.0 + float(exp_sum) / float(start_sum))
	_check("territory: owned_total_pct = 100 x (1 + expansions / start_owned)", absf(_n(rec["owned_total_pct"]) - want_pct) < 1.0e-9,
		"%s vs %s" % [str(rec["owned_total_pct"]), str(want_pct)])
	var dom_n := 0.0
	var dby := tr["dominance_weakest"] as Dictionary
	for f: Variant in dby:
		dom_n += _n(dby[f])
	var want_dom := _n(rec["dominance_pct"]) * _n(rec["samples"]) / 100.0
	_check("territory: dominance_weakest counts every dominance sample", absf(dom_n - want_dom) < 1.0e-6, "%s vs %s" % [str(dom_n), str(want_dom)])
	_check("territory: the summary row carries the block", LabSoak.seed_row(js).get("territory") is Dictionary)
	w.close()
	# Read-only: recording twice changes neither the block nor the sim hash.
	var a := _world(_scn(6.0), 1, 6.0)
	var ha := "%016x" % a.state.sim.fingerprint()
	var ja := a.run_json()
	var jb := a.run_json()
	var sa := ja["soak"] as Dictionary
	_check("territory: recording twice changes neither hash nor the block", JSON.stringify(sa) == JSON.stringify(jb["soak"]) and sa["faction_hash"] == ha)
	a.close()


func _n(v: Variant) -> float:
	return LabSoak._f(v)


## The sink books to `_used`; `sink_units` reports it apart. Off (tau 0): exactly 0. On, with a flood far over the cap: > 0 and
## part of `used`, conservation intact.
func _test_sink() -> void:
	var flood := [{"id": "flood", "at_h": 0.5, "type": "player_sell", "where": {"near_home": 1}, "item": "eisenerz", "units_h": 20000}]
	var off := _world(_scn(6.0, flood, {"econ_sink_tau_h": 0.0}), 1, 6.0)   # S13 ships tau 0.25, so off is set explicitly
	var on := _world(_scn(6.0, flood, {"econ_sink_tau_h": 0.25}), 1, 6.0)
	_check("sink: worlds created", off.error == "" and on.error == "", off.error + on.error)
	var joff := off.run_json()
	var jon := on.run_json()
	var soff := joff["soak"] as Dictionary
	var son := jon["soak"] as Dictionary
	_check("sink: off, the volume is exactly 0", soff["sink_units"] == 0.0 and soff["sink_share"] == 0.0)
	_check("sink: on, a flood over the cap is deleted (%s units)" % str(son["sink_units"]), (son["sink_units"] as float) > 0.0)
	var used := 0.0
	var led := on.state.sim.econ.ledger()
	for it: Variant in led:
		used += (led[it] as Dictionary)["used"] as float
	_check("sink: the volume is part of used", (son["sink_units"] as float) <= used + 1.0e-9, "%s of %s" % [str(son["sink_units"]), str(used)])
	_check("sink: conservation holds with the sink on", (jon["conservation_error"] as float) <= 1.0e-6, str(jon["conservation_error"]))
	_check("sink: share = volume / production", absf((son["sink_share"] as float) - (son["sink_units"] as float) / (son["production_units"] as float)) < 1.0e-12)
	on.close()
	off.close()


## data/lab/soak-a.json: resolves, six arms, seeds 1-16, 168 h, the arms the plan names.
func _test_experiment_file() -> void:
	var txt := FileAccess.get_file_as_string("res://data/lab/soak-a.json")
	var v: Variant = JSON.parse_string(txt)
	_check("soak-a.json parses", v is Dictionary)
	if not (v is Dictionary):
		return
	var exp := v as Dictionary
	_check("soak-a.json: 16 seeds, 168 h", (exp["seeds"] as Array).size() == 16 and int(exp["hours"] as float) == 168)
	var names: Array[String] = [str((exp["control"] as Dictionary)["name"])]
	for t: Variant in exp["treatments"] as Array:
		names.append(str((t as Dictionary)["name"]))
	_check("soak-a.json: the six arms of the plan (%s)" % ", ".join(names), names == ["winner_calm", "raid_supplies", "war_ring1", "pirates_x2",
		"blockade_ring2", "player_floods_ore"])
	var all_valid := true
	for arm_v: Variant in [exp["control"]] + (exp["treatments"] as Array):
		var arm := arm_v as Dictionary
		var scn := LabScenario.resolve(arm.get("scenario", exp.get("scenario", "baseline")))
		var errs := LabKnobs.validate(arm.get("overrides", {}) as Dictionary)
		if scn.has("errors") or not errs.is_empty():
			all_valid = false
			print("  arm ", arm["name"], ": ", scn.get("errors", []), " ", errs)
	_check("soak-a.json: every arm resolves and its knobs validate", all_valid)
