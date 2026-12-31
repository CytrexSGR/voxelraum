extends SceneTree
## Economy lab L1 (docs/plan-sandbox.md, Decision C): LabWorld (the one advance loop), LabCollector (columns, CSV, day windows),
## LabSellActor, the event seams in a run. Guards interfaces, not numbers.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_lab_world.gd

const RUN_KEYS: Array[String] = ["schema", "status", "error", "experiment", "arm", "seed", "hours", "sample_s", "commit", "knobs_digest",
	"knobs", "scenario", "where", "econ_hash", "conservation_error", "violations", "days", "survived_days", "spiral", "recovery_h",
	"stable", "actors", "lines", "finals", "soak", "perf"]

var _failed := 0


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


## Main's knob values before L6 (docs/decisions.md 2026-12-08 L6), for the cases that need shipments early in the run.
const PRE_LAB := {"econ_supplier_mode": 0, "econ_slots_min": 1, "econ_supplies_hubs": false, "econ_regional_works": false,
		"econ_load": 90.0, "econ_route_hops": 5, "econ_stride": 24, "econ_demand_mult": 1.0}


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	StartScreen.shown = true
	_run.call_deferred()


func _run() -> void:
	await process_frame
	var t0 := Time.get_ticks_msec()
	_test_parity()
	print("  parity ", Time.get_ticks_msec() - t0, " ms")
	t0 = Time.get_ticks_msec()
	_test_determinism_csv_json()
	_test_close_and_errors()
	print("  determinism, csv, json, close ", Time.get_ticks_msec() - t0, " ms")
	t0 = Time.get_ticks_msec()
	_test_review_fixes()
	_test_pirates()
	_test_blockade()
	_test_war()
	_test_player_sell()
	_test_sell_noop_fails()
	print("  events ", Time.get_ticks_msec() - t0, " ms")
	t0 = Time.get_ticks_msec()
	_test_full_lines()
	_test_set_knob()
	print("  full lines, set_knob ", Time.get_ticks_msec() - t0, " ms")
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers ------------------------------------------------------------------------------------------

func _scn(hours: float, events: Array = [], tuning: Dictionary = {}) -> Dictionary:
	return LabScenario.resolve({"id": "lab_test", "seeds": [1], "hours": hours, "overrides": {"tuning": tuning}, "events": events})


func _world(scn: Dictionary, seed_value: int, hours: float, sample_s := 600.0) -> LabWorld:
	var w := LabWorld.create(scn, seed_value, sample_s)
	if w.error == "":
		w.run_hours(hours)
	return w


func _sum(w: LabWorld, col: String) -> float:
	var s := 0.0
	for v in w.collector.series(col):
		s += v
	return s


# --- tests --------------------------------------------------------------------------------------------

## baseline seed 1, 8 h: the day-1 X numbers and the econ hash equal the bench's (the bench prints percent, the lab fractions).
func _test_parity() -> void:
	var bench := EconWindows.run(1, 8.0, "N")
	var m := EconWindows.metrics(bench)
	var scn := LabScenario.resolve("baseline")
	scn["hours"] = 8.0
	var w := _world(scn, 1, 8.0)
	_check("parity: world created", w.error == "", w.error)
	var days := w.collector.day_windows()
	_check("parity: one day", days.size() == 1, str(days.size()))
	var x := days[0]["x"] as Dictionary
	var pairs := [["X1_share", (m["x1_share_max_pct"] as float) / 100.0], ["X1_longest_h", m["x1_longest_h"] as float],
		["X2_band", (m["x2_band_pct"] as float) / 100.0], ["X3_min", (m["x3_item_min_pct"] as float) / 100.0],
		["X3_max", (m["x3_item_max_pct"] as float) / 100.0], ["X3_pi", m["pi_mean"] as float],
		["X8_lost_share", (m["lost_share_pct"] as float) / 100.0]]
	for p: Array in pairs:
		var got := x[p[0]] as float
		var want := p[1] as float
		_check("parity %s" % p[0], absf(got - want) <= 1.0e-9, "lab %s bench %s" % [str(got), str(want)])
	var js := w.run_json()
	_check("parity: econ hash equals the bench's", js["econ_hash"] == "%016x" % (bench["econ_hash"] as int),
		"%s vs %016x" % [js["econ_hash"], bench["econ_hash"] as int])
	_check("parity: conservation equals the bench's", absf((js["conservation_error"] as float) - (bench["conservation"] as float)) <= 1.0e-12)
	w.close()


func _test_determinism_csv_json() -> void:
	var a := _world(_scn(2.0), 2, 2.0)
	var b := _world(_scn(2.0), 2, 2.0)
	var ja := a.run_json()
	var jb := b.run_json()
	_check("determinism: same econ hash", ja["econ_hash"] == jb["econ_hash"], "%s %s" % [ja["econ_hash"], jb["econ_hash"]])
	_check("determinism: identical CSV", a.collector.to_csv() == b.collector.to_csv())
	b.close()
	var c := _world(_scn(2.0, [], {"econ_margin": 1.3}), 2, 2.0)
	_check("override changes the hash", c.run_json()["econ_hash"] != ja["econ_hash"])
	_check("override changes the knob digest", c.run_json()["knobs_digest"] != ja["knobs_digest"])
	c.close()
	# CSV header, round trip
	var cols := a.collector.columns()
	var path := "user://lab_test_world.csv"
	_check("csv: written", a.collector.write_csv(path) == OK)
	var head := FileAccess.get_file_as_string(path).split("\n")[0]
	_check("csv: header equals columns()", head == ",".join(cols), head.substr(0, 80))
	var back := LabCollector.read_csv(path)
	_check("csv: read_csv columns", (back["columns"] as PackedStringArray) == cols)
	var tcol := (back["data"] as Dictionary)["t_h"] as PackedFloat32Array
	_check("csv: 2 h at 600 s is 12 rows", tcol.size() == 12 and a.collector.rows() == 12, str(tcol.size()))
	_check("csv: t_h ends at 2", absf(tcol[tcol.size() - 1] - 2.0) < 1.0e-6)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
	for c_name: String in ["short_share", "full_lines", "spread_best", "item.vorraete.stock_ratio", "fac.indep.sites"]:
		_check("columns hold %s" % c_name, cols.has(c_name))
	_check("spread_best is at least 1", a.collector.series("spread_best")[0] >= 1.0)
	# run JSON keys
	var keys: Array = ja.keys()
	keys.sort()
	var want := RUN_KEYS.duplicate()
	want.sort()
	_check("run JSON keys equal C.4", keys == want, str(keys))
	var day := (ja["days"] as Array)[0] as Dictionary
	var dkeys: Array = (day["x"] as Dictionary).keys()
	dkeys.sort()
	var dwant: Array = LabCollector.X_KEYS.duplicate()
	dwant.sort()
	_check("day x keys", dkeys == dwant and day.has("pass") and day.has("green"), str(dkeys))
	_check("JSON round trip", JSON.parse_string(JSON.stringify(ja)) is Dictionary)
	_check("lines hold per item windows", (ja["lines"] as Dictionary).size() > 0 and \
		((ja["lines"] as Dictionary).values()[0] as Dictionary).has("full_longest_h"))
	a.close()


func _test_close_and_errors() -> void:
	var tu := Tuning.g()
	var before := LabKnobs.digest(LabKnobs.resolved())
	var was := tu.econ_enabled
	var w := _world(_scn(1.0, [], {"econ_risk_base": 0.05}), 1, 0.1)
	_check("close: create applied the override and forced econ on", is_equal_approx(tu.econ_risk_base, 0.05) and tu.econ_enabled)
	w.close()
	w.close()
	_check("close restores Tuning (idempotent)", LabKnobs.digest(LabKnobs.resolved()) == before and tu.econ_enabled == was)
	# a dead selector fails the run with its reason, Tuning restored
	var dead := _scn(1.0, [{"id": "nowhere", "at_h": 0, "type": "player_sell", "where": {"near_home": 60}, "item": "eisenerz", "units_h": 10}],
		{"econ_risk_base": 0.05})
	var d := LabWorld.create(dead, 1)
	_check("dead selector: error names the event and the reason", d.error.contains("event 'nowhere'"), d.error)
	_check("dead selector: Tuning restored", LabKnobs.digest(LabKnobs.resolved()) == before and tu.econ_enabled == was)
	var js := d.run_json()
	_check("dead selector: run JSON is failed with all keys", js["status"] == "failed" and js.size() == RUN_KEYS.size())
	var bad := LabWorld.create(_scn(1.0), 1, 15.0)
	_check("sample_s must be a multiple of the tick", bad.error != "", bad.error)
	var badk := _scn(1.0)
	(badk["overrides"] as Dictionary)["tuning"] = {"econ_income_weight": 1.0}
	_check("a coupling knob is refused", LabWorld.create(badk, 1).error != "")


## Review fixes of L1: no ghost day at a multiple of 24 h, flood runs and cap-lowering knobs without cap violations, worlds
## closed out of order, CSV with 6 significant digits.
func _test_review_fixes() -> void:
	var d := _world(_scn(24.0), 1, 24.0)
	var js := d.run_json()
	_check("24 h run has exactly one day entry", (js["days"] as Array).size() == 1, str((js["days"] as Array).size()))
	d.close()
	var f := _world(_scn(3.0, [{"id": "fl", "at_h": 0, "type": "player_sell", "where": {"near_home": 1}, "item": "stahl", "units_h": 600}]), 1, 3.0)
	var fl_viol := 0
	for v: Variant in f.run_json()["violations"] as Array:
		if str(v).contains("above its cap"):
			fl_viol += 1
	_check("flood: the actor's stock above the cap is no violation", fl_viol == 0, str(f.run_json()["violations"]))
	f.close()
	var k := _world(_scn(3.0), 1, 1.0)
	k.set_knob("econ_buffer_h", 1.0)
	k.set_knob("econ_need_h", 2.0)
	k.run_hours(2.0)
	var kj := k.run_json()
	_check("cap-lowering knob: no violations, conservation holds", (kj["violations"] as Array).is_empty(), str(kj["violations"]))
	k.close()
	var before := LabKnobs.digest(LabKnobs.resolved())
	var wa := LabWorld.create(_scn(1.0, [], {"econ_risk_base": 0.05}), 1, 600.0)
	var wb := LabWorld.create(_scn(1.0, [], {"econ_risk_base": 0.07}), 1, 600.0)
	wb.close()
	_check("overlap: closing the newer world first leaves the older override", is_equal_approx(Tuning.g().econ_risk_base, 0.05))
	wa.close()
	_check("overlap: both closed restores Tuning", LabKnobs.digest(LabKnobs.resolved()) == before)
	_check("csv: 6 significant digits", LabCollector._sig6(84512.257812) == "84512.3" and LabCollector._sig6(0.1666667) == "0.166667"
		and LabCollector._sig6(1234567.0) == "1234570" and LabCollector._sig6(0.0) == "0", LabCollector._sig6(84512.257812))


## pirates x5 in the first hour: more units lost than in the baseline hour. The pre-L6 knobs explicitly: at the shipped L6 defaults (stride 48, load 150) the
## first hour has no shipment in flight yet for any loss to show (docs/decisions.md 2026-12-08 L6).
func _test_pirates() -> void:
	var base := _world(_scn(1.0, [], PRE_LAB), 1, 1.0)
	var pir := _world(_scn(1.0, [{"id": "pir", "at_h": 0, "type": "pirates", "mult": 5.0, "where": "all"}], PRE_LAB), 1, 1.0)
	var lb := _sum(base, "lost_units_h")
	var lp := _sum(pir, "lost_units_h")
	_check("pirates: lost_units_h rises", lp > lb, "base %s pirates %s" % [str(lb), str(lp)])
	_check("pirates: the event column is on", pir.collector.series("ev.pir.active")[0] == 1.0)
	_check("pirates: lab_mod set while active", not pir.state.sim.econ.lab_mod.is_empty() and base.state.sim.econ.lab_mod.is_empty())
	base.close()
	pir.close()


## A blockade of every system from hour 1: shipments already in flight through it are seized with cause blockade (new ones route around or wait).
## The pre-L6 knobs explicitly, like the pirates case: at the shipped L6 defaults no shipment is in flight at hour 1 yet.
func _test_blockade() -> void:
	var w := _world(_scn(6.0, [{"id": "blk", "at_h": 1, "type": "blockade", "where": "all"}], PRE_LAB), 1, 6.0)
	var lb := w.collector.loss_by_cause.get("blockade", [0, 0.0]) as Array
	_check("blockade: shipments lost with cause blockade", (lb[0] as int) > 0, str(w.collector.loss_by_cause))
	_check("blockade: lab_mod blocks systems", ((w.state.sim.econ.lab_mod.get("blocked", {}) as Dictionary).size()) > 0)
	w.close()


func _test_war() -> void:
	var w := _world(_scn(1.0, [{"id": "war1", "at_h": 0, "type": "war", "a": "cranefolk", "b": "salvagers"}]), 1, 0.05, 10.0)
	_check("war: at_war after the first ticks", w.state.sim.at_war("cranefolk", "salvagers"))
	_check("war: event column", w.collector.series("ev.war1.active")[0] == 1.0)
	var calm := _world(_scn(1.0), 1, 0.05, 10.0)
	_check("war: no war without the event", not calm.state.sim.at_war("cranefolk", "salvagers"))
	w.close()
	calm.close()


## A player sale of alloy (export rows cover the four manufactured goods, not raw steel) at the nearest hub holding it: the hub's export row takes first, then the site stock; `taken` ~ `asked`.
func _test_player_sell() -> void:
	# The k-th nearest market holding alloy that is a trade post with an export row (an outpost has none).
	var probe := LabWorld.create(_scn(1.0), 1)
	var hub_k := 0
	for k in range(1, 12):
		var r := LabScenario.resolve_where({"type": "player_sell", "item": "legierung", "where": {"near_home": k}}, probe.state)
		if r.has("error"):
			break
		if Market.export_rate(probe.state, r["entry"] as Dictionary, "legierung") > 0.0:
			hub_k = k
			break
	probe.close()
	_check("sell: a hub with a alloy export row exists", hub_k > 0)
	var scn := _scn(1.0, [{"id": "sell", "at_h": 0, "type": "player_sell", "where": {"near_home": maxi(hub_k, 1)}, "item": "legierung", "units_h": 600}])
	var w := LabWorld.create(scn, 1)
	_check("sell: world created", w.error == "", w.error)
	var a := w.actors[0] as LabSellActor
	_check("sell: the station has an export row for alloy", Market.export_rate(w.state, a.entry, "legierung") > 0.0,
		str(a.entry.get("kind", -1)))
	w.step_ticks(1)
	_check("sell: first tick goes to the export row", a.export_taken > 0.0 and a.stock_taken == 0.0,
		"export %s stock %s" % [str(a.export_taken), str(a.stock_taken)])
	w.run_hours(1.0)
	_check("sell: later the site stock takes the rest", a.stock_taken > 0.0 and a.export_taken < a.asked,
		"export %s stock %s asked %s" % [str(a.export_taken), str(a.stock_taken), str(a.asked)])
	_check("sell: taken ~ asked", a.taken >= 0.99 * a.asked and a.taken <= 1.01 * a.asked, "%s of %s" % [str(a.taken), str(a.asked)])
	var js := w.run_json()
	var act := (js["actors"] as Dictionary)["sell"] as Dictionary
	_check("sell: run JSON actors", absf((act["asked"] as float) - a.asked) < 1.0e-9 and js["status"] == "ok", str(act))
	_check("sell: where names the station", ((js["where"] as Dictionary)["sell"] as Dictionary).get("station", "") == a.entry.get("id", "x"))
	w.close()


## A purchase from an empty shelf places less than 90 % of what was asked: the run fails as a no-op.
func _test_sell_noop_fails() -> void:
	var scn := _scn(0.5, [{"id": "buy", "at_h": 0, "type": "player_sell", "where": {"near_home": 1}, "item": "stahl", "units_h": -1.0e7}])
	var w := _world(scn, 1, 0.5)
	var js := w.run_json()
	_check("no-op actor fails the run", js["status"] == "failed" and (js["error"] as String).contains("buy"), str(js["error"]))
	_check("no-op actor: not stable", js["stable"] == false)
	w.close()


## A line forced to its cap shows in full_lines at the next observation.
func _test_full_lines() -> void:
	var w := LabWorld.create(_scn(1.0), 1, 60.0)
	w.step_ticks(5)
	var e := w.state.sim.econ
	var forced := 0
	for sid: int in e.sites:
		var d := e.sites[sid] as EconSiteDef
		var st := (e.site_state[sid] as Dictionary)["stock"] as Dictionary
		for l in d.lines:
			var it := l["item"] as String
			st[it] = d.caps[it] as float
			forced += 1
	w.step_ticks(1)
	var fl := w.collector.series("full_lines")
	_check("full_lines counts forced lines", fl.size() == 1 and fl[0] >= 1.0, "forced %d, column %s" % [forced, str(fl)])
	var per_item := 0.0
	for it in Economy.ITEMS:
		per_item += w.collector.series("item.%s.full_lines" % it)[0]
	_check("full_lines equals the sum of the item columns", absf(per_item - fl[0]) < 1.0e-6, "%s vs %s" % [str(per_item), str(fl[0])])
	w.close()


func _test_set_knob() -> void:
	var w := _world(_scn(2.0), 1, 1.0)
	_check("set_knob: build knob ok", w.set_knob("econ_need_h", 10.0) == "")
	w.run_hours(1.0)
	var cons := w.collector.conservation(w)
	_check("set_knob: conservation stays <= 1e-6 after a rebuild", cons <= 1.0e-6, String.num_scientific(cons))
	_check("set_knob: world knob refused", w.set_knob("econ_margin", 1.2) != "")
	_check("set_knob: coupling knob refused", w.set_knob("econ_income_weight", 1.0) != "")
	_check("set_knob: unknown knob refused", w.set_knob("no_such_knob", 1.0) != "")
	_check("set_knob: out of range refused", w.set_knob("econ_need_h", 500.0) != "")
	_check("set_knob: live knob ok", w.set_knob("econ_risk_base", 0.02) == "" and is_equal_approx(Tuning.g().econ_risk_base, 0.02))
	w.close()
	_check("set_knob: close restored the knob", is_equal_approx(Tuning.g().econ_risk_base, 0.01))
