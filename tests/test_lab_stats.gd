extends SceneTree
## Economy lab L2 (docs/plan-sandbox.md, Decision D): LabStats (mean, sd, ci95, paired_d, verdict, paired_recovery_h) against hand
## numbers, and `LabStats.aggregate` of hand-made runs against a fixture. Pure functions, no world, well under 5 s.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_lab_stats.gd

var _failed := 0


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _near(a: float, b: float, eps := 1.0e-4) -> bool:
	return absf(a - b) <= eps


func _initialize() -> void:
	_test_basic()
	_test_paired_d()
	_test_verdict()
	_test_recovery()
	_test_aggregate()
	_test_text_and_csv()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _v(a: Array[float]) -> PackedFloat64Array:
	return PackedFloat64Array(a)


func _test_basic() -> void:
	_check("mean", _near(LabStats.mean(_v([1.0, 2.0, 6.0])), 3.0), str(LabStats.mean(_v([1.0, 2.0, 6.0]))))
	_check("mean empty", LabStats.mean(PackedFloat64Array()) == 0.0)
	_check("sd is the sample sd", _near(LabStats.sd(_v([1.0, 2.0, 3.0])), 1.0), str(LabStats.sd(_v([1.0, 2.0, 3.0]))))
	_check("sd of one value", LabStats.sd(_v([5.0])) == 0.0)
	# [1,2,3]: mean 2, sd 1, t(0.975, 2) = 4.303, half = 4.303 / sqrt(3) = 2.48424
	var ci := LabStats.ci95(_v([1.0, 2.0, 3.0]))
	_check("ci95 of 1,2,3", _near(ci[0], 2.0 - 2.48424) and _near(ci[1], 2.0 + 2.48424), str(ci))
	# n = 8: t(0.975, 7) = 2.365, values 0..7: mean 3.5, sd 2.4495, half = 2.365 x 2.4495 / sqrt(8) = 2.0481
	var ci8 := LabStats.ci95(_v([0.0, 1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0]))
	_check("ci95 of 0..7", _near(ci8[0], 3.5 - 2.0481, 1.0e-3) and _near(ci8[1], 3.5 + 2.0481, 1.0e-3), str(ci8))
	var one := LabStats.ci95(_v([4.0]))
	_check("ci95 of one value is the value", one[0] == 4.0 and one[1] == 4.0)
	_check("t table covers n = 2..30", LabStats.T95.size() == 29)


func _test_paired_d() -> void:
	# differences 1, 2, 2: mean 1.6667, sd 0.57735 -> d 2.88675
	var d := LabStats.paired_d(_v([1.0, 2.0, 3.0]), _v([2.0, 4.0, 5.0]))
	_check("paired_d hand number", _near(d, 2.88675), str(d))
	_check("paired_d sign: lower treatment is negative", LabStats.paired_d(_v([2.0, 4.0, 5.0]), _v([1.0, 2.0, 3.0])) < 0.0)
	_check("paired_d identical is 0", LabStats.paired_d(_v([1.0, 2.0]), _v([1.0, 2.0])) == 0.0)
	_check("paired_d constant shift is guarded to 99", LabStats.paired_d(_v([1.0, 2.0]), _v([2.0, 3.0])) == 99.0
		and LabStats.paired_d(_v([2.0, 3.0]), _v([1.0, 2.0])) == -99.0)
	_check("paired_d of nothing is 0", LabStats.paired_d(PackedFloat64Array(), PackedFloat64Array()) == 0.0)


func _runs(stable: int, failed: int, unstable: int) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for i in stable:
		out.append({"status": "ok", "stable": true, "survived_days": 7})
	for i in unstable:
		out.append({"status": "ok", "stable": false, "survived_days": 3})
	for i in failed:
		out.append({"status": "failed"})
	return out


func _test_verdict() -> void:
	_check("verdict stable 8/8", LabStats.verdict(_runs(8, 0, 0), 7, 8) == "stable")
	_check("verdict partial 7/8", LabStats.verdict(_runs(7, 0, 1), 7, 8) == "partial")
	_check("verdict partial exactly half", LabStats.verdict(_runs(4, 0, 4), 7, 8) == "partial")
	_check("verdict unstable 3/8", LabStats.verdict(_runs(3, 0, 5), 7, 8) == "unstable")
	_check("a failed run is not stable", LabStats.verdict(_runs(7, 1, 0), 7, 8) == "partial")
	_check("too few survived days is not stable", LabStats.verdict([{"status": "ok", "stable": true, "survived_days": 5}], 7, 1) == "unstable")
	_check("min_seeds 0 means all", LabStats.verdict(_runs(3, 0, 1), 7, 0) == "partial")


func _recovery_series(hi_until_h: int, hi: float, lo: float, hours: int) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	for h in range(1, hours + 1):
		out.append(hi if h <= hi_until_h else lo)
	return out


func _hours(hours: int) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	for h in range(1, hours + 1):
		out.append(float(h))
	return out


func _test_recovery() -> void:
	var t := _hours(48)
	var ctrl := _recovery_series(0, 0.0, 0.1, 48)
	# the arm is high until hour 12, then equals the control: the first sample at or after the end (hour 10) that holds for
	# 1 h is hour 13 -> 3 h
	var arm := _recovery_series(12, 0.5, 0.1, 48)
	_check("paired_recovery_h hand number", _near(LabStats.paired_recovery_h(arm, ctrl, 10.0, t), 3.0), str(LabStats.paired_recovery_h(arm, ctrl, 10.0, t)))
	_check("never recovers is -1", LabStats.paired_recovery_h(_recovery_series(48, 0.5, 0.1, 48), ctrl, 10.0, t) == -1.0)
	_check("a hold cut short by the run end is -1", LabStats.paired_recovery_h(_recovery_series(47, 0.5, 0.1, 48), ctrl, 10.0, t) == -1.0)
	_check("recovered before the end counts from the end", _near(LabStats.paired_recovery_h(_recovery_series(5, 0.5, 0.1, 48), ctrl, 10.0, t), 0.0))
	# the threshold is relative to the control: 0.24 passes against 0.2 (1.2 x 0.2 + 0.02 = 0.26), 0.3 does not
	var c2 := _recovery_series(0, 0.0, 0.2, 48)
	_check("threshold is 1.2 x control + 0.02", _near(LabStats.paired_recovery_h(_recovery_series(0, 0.0, 0.25, 48), c2, 10.0, t), 0.0)
		and LabStats.paired_recovery_h(_recovery_series(0, 0.0, 0.3, 48), c2, 10.0, t) == -1.0)
	# without a time column the samples are 10 minutes apart: sample i at (i + 1) / 6 h
	var coarse := PackedFloat32Array()
	var base := PackedFloat32Array()
	for i in 60:
		coarse.append(0.5 if i < 30 else 0.1)
		base.append(0.1)
	_check("default step is 10 min", _near(LabStats.paired_recovery_h(coarse, base, 4.0), (31.0 + 1.0) / 6.0 - 4.0 - 1.0 / 6.0, 1.0e-3),
		str(LabStats.paired_recovery_h(coarse, base, 4.0)))


# --- aggregate -------------------------------------------------------------------------------------------------------

func _cols(ss: PackedFloat32Array) -> Dictionary:
	return {"t_h": _hours(48), "short_share": ss}


func _day(day: int, x1: bool, spread: float) -> Dictionary:
	return {"day": day, "green": x1, "pass": {"X1": x1, "X2": true, "X3": true, "X8": true}, "x": {"spread_med": spread}}


func _run(arm: String, seed_value: int, stable: bool, survived: int, spiral: bool, spread: float, lines: Dictionary, rec: Dictionary) -> Dictionary:
	return {"schema": 1, "status": "ok", "arm": arm, "seed": seed_value, "stable": stable, "survived_days": survived, "spiral": spiral,
		"days": [_day(1, true, spread), _day(2, stable, spread)], "recovery_h": rec, "lines": lines,
		"perf": {"econ_p95_ms": 0.1 * float(seed_value), "json_bytes": 1000 * seed_value, "wall_s": 10.0}}


func _fixture_def() -> Dictionary:
	var ev := {"id": "e1", "at_h": 6.0, "until_h": 10.0, "type": "pirates", "mult": 2.0, "where": "all"}
	return {"id": "t", "commit": "abc", "control": "control", "seeds": [1, 2], "metrics": ["short_share"],
		"verdict": {"days": 7, "min_stable_seeds": 2},
		"arms": [{"name": "control", "scenario": {"events": []}}, {"name": "arm", "scenario": {"events": [ev]}}]}


func _fixture_runs() -> Dictionary:
	var c1 := _run("control", 1, true, 7, false, 1.5, {"stahl": {"full_longest_h": {"all": 0.5, "e1": 0.5}}}, {})
	var c2 := _run("control", 2, true, 7, false, 1.5, {"stahl": {"full_longest_h": {"all": 0.5, "e1": 0.5}}}, {})
	var a1 := _run("arm", 1, true, 7, false, 1.2, {"stahl": {"full_longest_h": {"all": 2.0, "e1": 1.5}}}, {"e1": 3.0})
	var a2 := _run("arm", 2, false, 5, true, 1.2, {"stahl": {"full_longest_h": {"all": 2.0, "e1": 0.5}}}, {"e1": 5.0})
	return {
		"control": {1: {"json": c1, "cols": _cols(_recovery_series(0, 0.0, 0.1, 48))}, 2: {"json": c2, "cols": _cols(_recovery_series(0, 0.0, 0.2, 48))}},
		"arm": {1: {"json": a1, "cols": _cols(_recovery_series(12, 0.5, 0.1, 48))}, 2: {"json": a2, "cols": _cols(_recovery_series(14, 0.5, 0.2, 48))}}}


func _test_aggregate() -> void:
	var def := _fixture_def()
	var agg := LabStats.aggregate(def, _fixture_runs())
	_check("aggregate keys", agg["schema"] == 1 and agg["experiment"] == "t" and agg["control"] == "control" and (agg["arms"] as Dictionary).size() == 2)
	var arms := agg["arms"] as Dictionary
	var c := arms["control"] as Dictionary
	var a := arms["arm"] as Dictionary
	_check("control verdict stable, arm partial", c["verdict"] == "stable" and a["verdict"] == "partial", "%s %s" % [c["verdict"], a["verdict"]])
	_check("stable seeds and spiral seeds", c["stable_seeds"] == 2 and a["stable_seeds"] == 1 and a["spiral_seeds"] == 1 and c["spiral_seeds"] == 0)
	var sv := a["survived_days"] as Dictionary
	_check("survived_days min/median/max", sv["min"] == 5 and sv["max"] == 7 and _near(sv["median"] as float, 6.0), str(sv))
	var wx := (a["windows"] as Dictionary)["X1"] as Dictionary
	_check("window counts: X1 green 3 of 4 seed-days", wx["green_seed_days"] == 3 and wx["of"] == 4, str(wx))
	var m := (a["metrics"] as Dictionary)["short_share"] as Dictionary
	# end value = mean of the last day: arm 0.1 and 0.2, control 0.1 and 0.2
	_check("end mean and paired diff", _near(m["mean"] as float, 0.15) and _near(m["diff_abs_vs_control"] as float, 0.0) and _near(m["d_vs_control"] as float, 0.0), str(m))
	# worst day: arm seed 1 day 1 = (12 x 0.5 + 12 x 0.1) / 24 = 0.3, seed 2 = (14 x 0.5 + 10 x 0.2) / 24 = 0.375; control 0.1 and 0.2
	var w := m["worst"] as Dictionary
	_check("worst-day mean", _near(w["mean"] as float, 0.3375) and _near(w["diff_abs_vs_control"] as float, 0.1875), str(w))
	_check("control metric has no diff", not ((c["metrics"] as Dictionary)["short_share"] as Dictionary).has("d_vs_control"))
	var rec := (a["recovery_h"] as Dictionary)["e1"] as Dictionary
	# paired against the control (it has no e1): hour 13 - 10 = 3 h and hour 15 - 10 = 5 h
	_check("paired recovery", rec["paired"] == true and _near(rec["median"] as float, 4.0) and _near(rec["max"] as float, 5.0) and rec["never"] == 0, str(rec))
	var ln := ((a["lines"] as Dictionary)["stahl"] as Dictionary)["full_longest_h_e1"] as Dictionary
	_check("line figure: largest paired difference, control window", _near(ln["max_diff_vs_control"] as float, 1.0) and ln["control_basis"] == "window", str(ln))
	var sp := a["spread_med"] as Dictionary
	_check("spread ratio vs control", _near(sp["median"] as float, 1.2) and _near(sp["ratio_vs_control"] as float, 0.8), str(sp))
	var pf := a["perf"] as Dictionary
	_check("perf maxima", _near(pf["econ_p95_ms_max"] as float, 0.2) and pf["json_bytes_max"] == 2000, str(pf))
	var keep := a["keep_vs_control"] as Dictionary
	_check("keep rule says no for an arm that is not better", keep["keep"] == false, str(keep))
	# a failed or missing run is counted as failed, not as stable
	var runs := _fixture_runs()
	(runs["arm"] as Dictionary).erase(2)
	var agg2 := LabStats.aggregate(def, runs)
	var a2 := (agg2["arms"] as Dictionary)["arm"] as Dictionary
	_check("missing run is failed", a2["failed"] == 1 and a2["n"] == 1 and a2["verdict"] == "partial", str(a2))
	# the control stays green with a treatment that is much better on the same seeds: keep rule fires
	var better := _fixture_runs()
	(better["arm"] as Dictionary)[1]["cols"] = _cols(_recovery_series(0, 0.0, 0.0, 48))
	(better["arm"] as Dictionary)[2]["cols"] = _cols(_recovery_series(0, 0.0, 0.05, 48))
	var keep2 := (((LabStats.aggregate(def, better)["arms"] as Dictionary)["arm"] as Dictionary)["keep_vs_control"]) as Dictionary
	_check("keep rule fires for a clearly better arm", keep2["keep"] == true, str(keep2))


func _test_text_and_csv() -> void:
	var def := _fixture_def()
	var agg := LabStats.aggregate(def, _fixture_runs())
	var txt := LabStats.summary_text(agg, def)
	var lines := txt.strip_edges().split("\n")
	_check("summary: header and one line per arm", lines.size() == 3, str(lines.size()))
	_check("summary control line", lines[1].begins_with("control | stable | stable 2/2 | days 7/7/7 | spiral 0 | X1 4/4"), lines[1])
	_check("summary arm line", lines[2].begins_with("arm | partial | stable 1/2 | days 5/6/7 | spiral 1 | X1 3/4"), lines[2])
	_check("summary names the metric", lines[2].contains("short_share 0.15") and lines[2].contains("spread 0.80x"), lines[2])
	var a := {"t_h": PackedFloat32Array([1.0, 2.0]), "short_share": PackedFloat32Array([0.1, 0.3])}
	var b := {"t_h": PackedFloat32Array([1.0, 2.0]), "short_share": PackedFloat32Array([0.3, 0.5])}
	var csv := LabStats.mean_csv([a, b] as Array[Dictionary]).strip_edges().split("\n")
	_check("mean csv header", csv[0] == "t_h,short_share,short_share.min,short_share.max", csv[0])
	_check("mean csv rows", csv.size() == 3 and csv[1] == "1.0,0.2,0.1,0.3" and csv[2] == "2.0,0.4,0.3,0.5", str(csv))
