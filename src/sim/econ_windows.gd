class_name EconWindows
extends RefCounted
## Engine, metrics and windows of the headless economy bench (docs/plan-economy.md E7, windows X1-X10).
## `tools/bench_economy.gd` is the command line around it, `tests/test_bench_economy.gd` the test. No nodes: a
## `GameState`, its `FactionSim` and `EconSim`, stepped like `SimBench.run` (sim tick, then the econ tick half a tick later).
##
## A **run** is a plain Dictionary (so hand-made logs can feed the metric functions, see the test):
##   "seed", "hours", "scenario", "tick_s", "wall_s", "econ_hash", "tick_ms": PackedFloat64Array (one per `advance`),
##   "econ_ms": PackedFloat64Array (one per econ tick), "pairs": {key: pair record, see `observe`}, "ledger": {item: {...}},
##   "nominal_u" / "full_u": {item: units} after hour 2, "made_u0": {item: made at hour 2}, "pi_n" / "pi_sum", "pi_fac": {owner: [sum, n]},
##   "flight_max", "json_bytes", "dispatched", "lost": {cause: [count, units]}, "violations": Array[String], "x4": Dictionary,
##   "income": {faction: [sum of ratio, n]}, "nest": [sum of income ratio, n, sum of loot per hour], "p_pickups".
## `metrics(run)` turns one run into the flat per-seed numbers the windows read, `pool(metrics)` into the pooled ones.

const SAMPLE_S := 60.0
## The slow sample (pi, income, JSON size) runs this often.
const SLOW_S := 600.0
const HOUR_S := 3600.0
const MAX_VIOLATIONS := 24
const NONE_HI := 1.0e9
## Scenario P: units the synthetic home offers at the start, per hour refilled, and the ceiling of the offer.
const P_START := 200.0
const P_REFILL_H := 200.0
const P_CEIL := 800.0
## Scenario P also buys this much ore per open order (surplus above a site's target only), so the buy side of the port runs.
const P_BUY_UNITS := 100.0
## The two factions forced to war in scenario W (from hour 2).
const WAR_A := "cranefolk"
const WAR_B := "salvagers"
const WAR_FROM_H := 2.0
## Scenario R: raids on the busiest supplies route from hour 4 to hour 6 (a run may override them in `opts`).
const RAID_FROM_H := 4.0
const RAID_TO_H := 6.0
## X4 after F.3 (docs/plan-sandbox.md): the lane window is a recovery of at most this many hours after the raids end. The
## bench cannot pair against a no-raid arm (the lab does, `paired_recovery_h`), so it reads "destination not short and crew >= 1".
const RECOVER_MAX_H := 24.0
## Game hours the R scenario needs at least: the raids end at RAID_TO_H, the window follows.
const R_MIN_HOURS := 32.0
const SCENARIOS: Array[String] = ["N", "R", "W", "P"]

## Row: {"id", "metric" (key of `pool`), "min", "max", "scenario", "active" (bool), "from" (package that activates it),
## "soft" (a target that prints a WARN but does not fail), "text"}. Inactive rows are listed, never asserted.
const WINDOWS: Array[Dictionary] = [
	{"id": "X1", "metric": "x1_share_max_pct_max_seed", "min": 0.0, "max": 30.0, "scenario": "N", "active": true, "from": "E7", "text": "worst (site, needed item) share of time short, %"},
	{"id": "X1", "metric": "x1_longest_h_max_seed", "min": 0.0, "max": 2.0, "scenario": "N", "active": true, "from": "E7", "text": "longest continuous shortage, h"},
	{"id": "X2", "metric": "x2_band_pct_min_seed", "min": 85.0, "max": 100.0, "scenario": "N", "active": true, "from": "E7", "text": "share of (site, item) samples with stock/target in 0.25-2.0, %"},
	{"id": "X3", "metric": "x3_item_min_pct_min_seed", "min": 95.0, "max": NONE_HI, "scenario": "N", "active": true, "from": "E7", "text": "galaxy (made + full) vs nominal x hp, worst item low, %"},
	{"id": "X3", "metric": "x3_item_max_pct_max_seed", "min": 0.0, "max": 105.0, "scenario": "N", "active": true, "from": "E7", "text": "galaxy (made + full) vs nominal x hp, worst item high, %"},
	{"id": "X3", "metric": "pi_mean_min_seed", "min": 0.95, "max": 1.0, "scenario": "N", "active": true, "from": "E7", "text": "galaxy mean pi after hour 2"},
	{"id": "X4", "metric": "x4_short_min_max_seed", "min": 0.0, "max": 30.0, "scenario": "R", "active": false, "from": "F.3 (relaxed, reported not gated)", "text": "destination short after raids start, min (the plan's 30 min lane window, unreachable with the transit arithmetic: S11 decisions)"},
	{"id": "X4", "metric": "x4_crew_lt1_min_seed", "min": 1.0, "max": 1.0, "scenario": "R", "active": false, "from": "F.3 (relaxed, reported not gated)", "text": "lines at crew < 1 (1 = yes)"},
	{"id": "X4", "metric": "x4_price_min_max_seed", "min": 0.0, "max": 45.0, "scenario": "R", "active": false, "from": "F.3 (relaxed, reported not gated)", "text": "price +20 % within, min (price part)"},
	{"id": "X4", "metric": "x4_recover_h_max_seed", "min": 0.0, "max": RECOVER_MAX_H, "scenario": "R", "active": true, "from": "F.3", "text": "raided supplies lane: destination clean again within, h after the raids end (0 = never ran short)"},
	{"id": "X5", "metric": "income_ratio_min_min_seed", "min": 0.9, "max": 1.05, "scenario": "N", "active": false, "from": "E8 (inactive while econ_income_weight = 0, S11)", "text": "income at the E8 weight vs flat, per territorial faction"},
	{"id": "X5", "metric": "nest_ratio_min_seed", "min": 0.85, "max": 1.15, "scenario": "N", "active": false, "from": "E8 (inactive while econ_income_weight = 0, S11)", "text": "pirate loot income vs flat nest income"},
	{"id": "X6", "metric": "", "min": 0.0, "max": 0.0, "scenario": "N", "active": false, "from": "E8 (inactive while econ_income_weight = 0, S11)", "text": "faction sim windows W1-W17 (bench_galaxy A/B, not this bench)"},
	{"id": "X7", "metric": "econ_p95_ms_max_seed", "min": 0.0, "max": 0.3, "scenario": "N", "active": true, "from": "E7", "text": "econ tick p95, ms (hard bound)"},
	{"id": "X7", "metric": "econ_p95_ms_max_seed", "min": 0.0, "max": 0.15, "scenario": "N", "active": true, "from": "E7", "soft": true, "text": "econ tick p95, ms (target)"},
	{"id": "X7", "metric": "econ_max_ms_max_seed", "min": 0.0, "max": 0.5, "scenario": "N", "active": true, "from": "E7", "soft": true, "text": "econ tick max, ms (target)"},
	{"id": "X7", "metric": "tick_p95_delta_ms", "min": -NONE_HI, "max": 0.02, "scenario": "N", "active": true, "from": "E7", "text": "tick_ms p95 vs a control run of the first seed with the economy off, ms"},
	{"id": "X7", "metric": "flight_max_max_seed", "min": 0.0, "max": 160.0, "scenario": "N", "active": true, "from": "E7", "text": "shipments in flight, max"},
	{"id": "X7", "metric": "json_kb_max_seed", "min": 0.0, "max": 40.0, "scenario": "N", "active": true, "from": "E7", "text": "econ JSON, KB"},
	{"id": "X7", "metric": "econ_wall_s_max_seed", "min": 0.0, "max": 1.5, "scenario": "N", "active": true, "from": "E7", "text": "wall added by the econ ticks per seed (sum of econ_ms), s"},
	{"id": "X8", "metric": "lost_share_pct_min_seed", "min": 2.0, "max": NONE_HI, "scenario": "N", "active": true, "from": "E7", "text": "shipments lost, share of dispatched, worst seed low, %"},
	{"id": "X8", "metric": "lost_share_pct_max_seed", "min": 0.0, "max": 8.0, "scenario": "N", "active": true, "from": "E7", "text": "shipments lost, share of dispatched, worst seed high, %"},
	{"id": "X9", "metric": "x9_munitions_pct_min_seed", "min": 25.0, "max": NONE_HI, "scenario": "W", "active": false, "from": "E2 (waived by name, S11)", "text": "munitions buy price at the warring factions' posts vs before the war, rise in % (measured and printed, not gated: the economy has no war demand for munitions, S11 decisions)"},
	{"id": "X10", "metric": "", "min": 1.0, "max": 2.0, "scenario": "P", "active": false, "from": "E4 (income part waived by name, S11; port part is `_check_p`)", "text": "reference factory income vs iridium mining (not measurable node-free, no player income model in the bench); no NPC site empty > 2 h because of the port is judged by pair in bench_economy `_check_p`"},
]


# --- the metric functions (pure, fed by hand-made logs in the test) --------------------------------------------------

## Registers one sample of one (site, item) pair in `pairs` (key = any int/String). `needed` pairs count for X1 (short share,
## longest shortage, blocked samples excluded and ending a shortage run), every pair counts for X2 (stock / target in 0.25-2.0).
static func observe(pairs: Dictionary, key: Variant, stock: float, target: float, needed: bool, blocked: bool, short_frac: float) -> void:
	var p := pairs.get(key, {}) as Dictionary
	if p.is_empty():
		p = {"n": 0, "band": 0, "nn": 0, "short": 0, "blocked": 0, "run": 0, "longest": 0}
		pairs[key] = p
	p["n"] = (p["n"] as int) + 1
	var ratio := stock / target if target > 0.0 else 1.0
	if ratio >= 0.25 and ratio <= 2.0:
		p["band"] = (p["band"] as int) + 1
	if not needed:
		return
	if blocked:
		p["blocked"] = (p["blocked"] as int) + 1
		p["run"] = 0
		return
	p["nn"] = (p["nn"] as int) + 1
	if stock < short_frac * target:
		p["short"] = (p["short"] as int) + 1
		p["run"] = (p["run"] as int) + 1
		p["longest"] = maxi(p["longest"] as int, p["run"] as int)
	else:
		p["run"] = 0


## X1 and X2 numbers of one run: worst per-pair short share (%), longest shortage (h), band share of all samples (%).
## NAN where nothing was observed.
static func pair_metrics(pairs: Dictionary, sample_s: float) -> Dictionary:
	var worst := NAN
	var longest := 0
	var band := 0
	var n := 0
	var seen := false
	for k: Variant in pairs:
		var p := pairs[k] as Dictionary
		band += p["band"] as int
		n += p["n"] as int
		if (p["nn"] as int) > 0:
			var share := 100.0 * float(p["short"] as int) / float(p["nn"] as int)
			worst = share if not seen else maxf(worst, share)
			seen = true
			longest = maxi(longest, p["longest"] as int)
	return {"x1_share_max_pct": worst, "x1_longest_h": float(longest) * sample_s / HOUR_S,
		"x2_band_pct": 100.0 * float(band) / float(n) if n > 0 else NAN}


## X3 per item: (made + full) / nominal, %, over the items with a nominal output. `made` and `full` are units, `nominal` units
## (rate x hp x time of the same period). Returns {"min": item ratio, "max": item ratio, "items": {item: %}}.
static func item_ratios(made: Dictionary, full: Dictionary, nominal: Dictionary) -> Dictionary:
	var items := {}
	var lo := NAN
	var hi := NAN
	for it: Variant in nominal:
		var nom := nominal[it] as float
		if nom <= 0.0:
			continue
		var r := 100.0 * ((made.get(it, 0.0) as float) + (full.get(it, 0.0) as float)) / nom
		items[it] = r
		lo = r if is_nan(lo) else minf(lo, r)
		hi = r if is_nan(hi) else maxf(hi, r)
	return {"min": lo, "max": hi, "items": items}


## ES1 (`econ_x3_exact`): X3 per item from two `EconSim.ledger()` snapshots of the same period, (made + full) / nominal over the deltas of the
## ledger keys "made", "full" (units the lines could not make because the output was at its cap) and "nominal". Same shape as `item_ratios`.
static func item_ratios_exact(led0: Dictionary, led1: Dictionary) -> Dictionary:
	var made := {}
	var full := {}
	var nominal := {}
	for it: Variant in led1:
		var a := led0.get(it, {}) as Dictionary
		var b := led1[it] as Dictionary
		made[it] = (b["made"] as float) - (a.get("made", 0.0) as float)
		full[it] = (b["full"] as float) - (a.get("full", 0.0) as float)
		nominal[it] = (b["nominal"] as float) - (a.get("nominal", 0.0) as float)
	return item_ratios(made, full, nominal)


## Conservation per item: stock now + in flight + used + lost = stock at the start + made + traded. Worst relative error
## (against max(1, rhs)). `ledger` is `EconSim.ledger()`.
static func conservation_error(start: Dictionary, now: Dictionary, flight: Dictionary, ledger: Dictionary) -> float:
	var worst := 0.0
	for it: Variant in ledger:
		var l := ledger[it] as Dictionary
		var lhs := (now.get(it, 0.0) as float) + (flight.get(it, 0.0) as float) + (l["used"] as float) + (l["lost"] as float)
		var rhs := (start.get(it, 0.0) as float) + (l["made"] as float) + (l["traded"] as float)
		worst = maxf(worst, absf(lhs - rhs) / maxf(1.0, rhs))
	return worst


static func quantile(sorted_vals: PackedFloat64Array, q: float) -> float:
	if sorted_vals.is_empty():
		return NAN
	return sorted_vals[clampi(ceili(q * float(sorted_vals.size())) - 1, 0, sorted_vals.size() - 1)]


static func sorted_copy(v: PackedFloat64Array) -> PackedFloat64Array:
	var c := v.duplicate()
	c.sort()
	return c


## Income factor of Decision 5 for one system: `clamp(1 + weight x (pi - pi_ref), 0.5, 1.1)`.
static func income_factor(weight: float, pi: float, pi_ref: float) -> float:
	return clampf(1.0 + weight * (pi - pi_ref), 0.5, 1.1)


static func median(vals: Array) -> float:
	var v: Array = []
	for x: Variant in vals:
		if not is_nan(x as float):
			v.append(x)
	if v.is_empty():
		return NAN
	v.sort()
	var n := v.size()
	return v[n / 2] as float if n % 2 == 1 else 0.5 * ((v[n / 2 - 1] as float) + (v[n / 2] as float))


# --- per-seed metrics and pooling ---------------------------------------------------------------------------------

static func _mean(pair: Variant) -> float:
	var a := pair as Array
	return (a[0] as float) / float(a[1] as int) if a != null and (a[1] as int) > 0 else NAN


## The flat per-seed numbers of one run (every window metric reads one of these or a `pool` key derived from them).
static func metrics(run: Dictionary) -> Dictionary:
	var m := {}
	var sample_s := SAMPLE_S
	m.merge(pair_metrics(run["pairs"] as Dictionary, sample_s))
	var ir := item_ratios(_sub(run["ledger"] as Dictionary, "made", run["made_u0"] as Dictionary), run["full_u"] as Dictionary, run["nominal_u"] as Dictionary)
	m["x3_item_min_pct"] = ir["min"]
	m["x3_item_max_pct"] = ir["max"]
	m["x3_items"] = ir["items"]
	if run.has("x3_snapshot_items"):
		m["x3_snapshot_items"] = run["x3_snapshot_items"]
	m["pi_mean"] = _mean([run["pi_sum"], run["pi_n"]])
	var te := run["tick_ms"] as PackedFloat64Array
	var ee := run["econ_ms"] as PackedFloat64Array
	var ts := sorted_copy(te)
	var es := sorted_copy(ee)
	m["tick_p50_ms"] = quantile(ts, 0.5)
	m["tick_p95_ms"] = quantile(ts, 0.95)
	m["tick_max_ms"] = quantile(ts, 1.0)
	m["econ_p50_ms"] = quantile(es, 0.5)
	m["econ_p95_ms"] = quantile(es, 0.95)
	m["econ_max_ms"] = quantile(es, 1.0)
	var esum := 0.0
	for v in ee:
		esum += v
	m["econ_wall_s"] = esum / 1000.0
	m["wall_s"] = run["wall_s"]
	m["flight_max"] = float(run["flight_max"] as int)
	m["json_kb"] = float(run["json_bytes"] as int) / 1024.0
	var lost_n := 0
	var lost_u := 0.0
	for c: Variant in run["lost"] as Dictionary:
		var e := (run["lost"] as Dictionary)[c] as Array
		lost_n += e[0] as int
		lost_u += e[1] as float
	m["dispatched"] = float(run["dispatched"] as int)
	m["lost_n"] = float(lost_n)
	m["lost_per_h"] = float(lost_n) / (run["hours"] as float)
	m["lost_share_pct"] = 100.0 * float(lost_n) / float(run["dispatched"] as int) if (run["dispatched"] as int) > 0 else NAN
	var inc := run["income"] as Dictionary
	var lo := NAN
	var hi := NAN
	for f: Variant in inc:
		var r := _mean(inc[f])
		lo = r if is_nan(lo) else minf(lo, r)
		hi = r if is_nan(hi) else maxf(hi, r)
	m["income_ratio_min"] = lo
	m["income_ratio_max"] = hi
	var nest := run["nest"] as Array
	m["nest_ratio"] = _mean([nest[0], nest[1]])
	m["nest_loot_h"] = _mean([nest[2], nest[1]])
	var x4 := run["x4"] as Dictionary
	if not x4.is_empty():
		m["x4_short_min"] = x4["short_min"]
		m["x4_crew_lt1"] = 1.0 if (x4["crew_lt1"] as bool) else 0.0
		m["x4_recover_h"] = x4["recover_h"]
	var x9 := run.get("x9", {}) as Dictionary
	if not x9.is_empty() and not is_nan(x9["before"] as float) and (x9["peak"] as float) > 0.0:
		m["x9_munitions_pct"] = 100.0 * ((x9["peak"] as float) / (x9["before"] as float) - 1.0)
	m["violations"] = float((run["violations"] as Array).size())
	return m


static func _sub(ledger: Dictionary, key: String, base: Dictionary) -> Dictionary:
	var out := {}
	for it: Variant in ledger:
		out[it] = ((ledger[it] as Dictionary)[key] as float) - (base.get(it, 0.0) as float)
	return out


## Pools per-seed metrics: for every numeric key `k` the median, `k_min_seed`, `k_max_seed` over the seeds (windows gate
## on the worst seed). `control_p95` is the faction-sim `tick_ms` p95 of the control run (NAN: none), compared with the
## first seed's p95 as `tick_p95_delta_ms`.
static func pool(ms: Array[Dictionary], control_p95: float) -> Dictionary:
	var p := {}
	var keys := {}
	for m in ms:
		for k: Variant in m:
			if m[k] is float:
				keys[k] = true
	for k: Variant in keys:
		var col: Array = []
		for m in ms:
			if m.has(k):
				col.append(m[k])
		var lo := NAN
		var hi := NAN
		for v: Variant in col:
			var x := v as float
			if is_nan(x):
				continue
			lo = x if is_nan(lo) else minf(lo, x)
			hi = x if is_nan(hi) else maxf(hi, x)
		p[str(k) + "_median"] = median(col)
		p[str(k) + "_min_seed"] = lo
		p[str(k) + "_max_seed"] = hi
	if not ms.is_empty() and not is_nan(control_p95):
		p["tick_p95_delta_ms"] = (ms[0]["tick_p95_ms"] as float) - control_p95
	# X4 minutes: the short time is stored in minutes already (see run), the lane price part is E2's.
	return p


## Rows of the windows that apply to `scenario`: [{"row": window, "value": float, "ok": bool, "status": "OK"|"MISS"|"WARN"}] for
## the active ones, `inactive` for the others of the scenario (every scenario's rows when `scenario` is "all").
static func check(pooled: Dictionary, scenario: String) -> Dictionary:
	var rows: Array[Dictionary] = []
	var inactive: Array[Dictionary] = []
	for w in WINDOWS:
		if scenario != "all" and (w["scenario"] as String) != scenario:
			continue
		if not (w["active"] as bool):
			inactive.append(w)
			continue
		var v := pooled.get(w["metric"], NAN) as float
		var ok := not is_nan(v) and v >= (w["min"] as float) and v <= (w["max"] as float)
		var status := "OK"
		if not ok:
			status = "WARN" if (w.get("soft", false) as bool) else "MISS"
		rows.append({"row": w, "value": v, "ok": ok, "status": status})
	return {"rows": rows, "inactive": inactive}


## True when no active, hard row of `check` missed.
static func passes(res: Dictionary) -> bool:
	for r: Variant in res["rows"] as Array:
		if (r as Dictionary)["status"] == "MISS":
			return false
	return true


# --- the engine ---------------------------------------------------------------------------------------------------

static func _violate(run: Dictionary, text: String) -> void:
	var v := run["violations"] as Array
	if v.size() < MAX_VIOLATIONS:
		v.append(text)


static func _stock_sum(e: EconSim) -> Dictionary:
	var out := {}
	for it in Economy.ITEMS:
		out[it] = 0.0
	for sid: int in e.sites:
		var st := (e.site_state[sid] as Dictionary)["stock"] as Dictionary
		for it: String in st:
			out[it] = (out[it] as float) + (st[it] as float)
	return out


static func _flight_sum(e: EconSim) -> Dictionary:
	var out := {}
	for it in Economy.ITEMS:
		out[it] = 0.0
	for s in e.shipments:
		out[s["item"]] = (out[s["item"]] as float) + (s["units"] as float)
	return out


## The busiest supplies route so far: [from_sid, to_sid] with the most units dispatched, ties to the lower pair; [] when none.
static func busiest(units_by_route: Dictionary) -> Array[int]:
	var best: Array[int] = []
	var best_u := -1.0
	var keys: Array = units_by_route.keys()
	keys.sort()
	for k: Variant in keys:
		var u := units_by_route[k] as float
		if u > best_u:
			best_u = u
			var parts := str(k).split(">")
			best = [parts[0].to_int(), parts[1].to_int()]
	return best


## Runs `hours` game hours of `seed_value` in scenario `scenario` ("N", "R", "W", "P") with `econ_enabled` forced true (restored
## afterwards). `opts`: "weight" (income ratio, default 1.0), "raid_from_h" / "raid_to_h" (R), "econ_off" (a control run: the
## economy is not ticked and not measured; only `tick_ms` is meaningful).
static func run(seed_value: int, hours: float, scenario: String, opts := {}) -> Dictionary:
	var wall0 := Time.get_ticks_usec()
	var tu := Tuning.g()
	var was_enabled := tu.econ_enabled
	tu.econ_enabled = not (opts.get("econ_off", false) as bool)
	var out := _run(seed_value, hours, scenario, opts, wall0)
	tu.econ_enabled = was_enabled
	return out


static func _run(seed_value: int, hours: float, scenario: String, opts: Dictionary, wall0: int) -> Dictionary:
	var tu := Tuning.g()
	var weight := opts.get("weight", 1.0) as float
	var raid_from := (opts.get("raid_from_h", RAID_FROM_H) as float) * HOUR_S
	var raid_to := (opts.get("raid_to_h", RAID_TO_H) as float) * HOUR_S
	var econ_off := opts.get("econ_off", false) as bool
	var state := GameState.new_game(seed_value)
	var sim := state.sim
	var g := state.galaxy
	var e := sim.econ
	var tick_s := tu.sim_tick_s
	var steps := int(roundf(hours * HOUR_S / tick_s))
	var sample_every := maxi(1, roundi(SAMPLE_S / tick_s))
	var slow_every := maxi(1, roundi(SLOW_S / tick_s))
	var rep := {}
	for d in Factions.all():
		if not d.hostile:
			rep[d.id] = state.rep(d.id)
	var defence := SimBench.home_defence(5, false)
	var run_d := {"seed": seed_value, "hours": hours, "scenario": scenario, "tick_s": tick_s, "tick_ms": PackedFloat64Array(),
		"econ_ms": PackedFloat64Array(), "pairs": {}, "nominal_u": {}, "full_u": {}, "made_u0": {}, "pi_sum": 0.0, "pi_n": 0,
		"pi_fac": {}, "flight_max": 0, "json_bytes": 0, "dispatched": 0, "lost": {}, "violations": [], "x4": {}, "income": {},
		"nest": [0.0, 0, 0.0], "p_pickups": 0, "p_sites": {}, "ledger": {}, "wall_s": 0.0, "econ_hash": 0, "forced_losses": 0, "hourly": [], "led_u0": {},
		"sites": e.sites.size() if e != null else 0}
	var start_stock := _stock_sum(e)
	var tick_ms := run_d["tick_ms"] as PackedFloat64Array
	var econ_ms := run_d["econ_ms"] as PackedFloat64Array
	var pairs := run_d["pairs"] as Dictionary
	var nominal := run_d["nominal_u"] as Dictionary
	var full := run_d["full_u"] as Dictionary
	for it in Economy.ITEMS:
		nominal[it] = 0.0
		full[it] = 0.0
	var short_frac := tu.econ_short_frac
	var seen_ids := {}
	var route_units := {}
	var raid_route: Array[int] = []
	var raid_started := false
	var raid_dest_short_at := -1.0
	var raid_crew_lt1 := false
	var raid_end_clean_at := -1.0
	var p_avail := P_START
	var p_last := 0.0
	var home_sys := g.home_id
	var p_pickup_units := 0.0
	var loot_prev := {}
	var x9 := {"before": NAN, "peak": 0.0}
	run_d["x9"] = x9
	var slow_t0 := 0.0
	var u0_set := false
	var pi_from := 2.0 * HOUR_S
	for step in steps:
		var now := float(step + 1) * tick_s
		var ctx := {"home_defence": defence, "home_external": false, "player_system": -1, "rep": rep.duplicate(), "pirate_level": 0}
		var t0 := Time.get_ticks_usec()
		sim.advance(now, ctx)
		tick_ms.append(float(Time.get_ticks_usec() - t0) / 1000.0)
		if econ_off:
			continue
		if scenario == "W" and now >= WAR_FROM_H * HOUR_S and not sim.at_war(WAR_A, WAR_B):
			var key := FactionSim.pair_key(WAR_A, WAR_B)
			sim._start_war(key, key.split("|")[0], key.split("|")[1], sim.relations[key] as Dictionary)
			sim._refresh_wars()
		var econ_now := now + 0.5 * tick_s
		var ectx := {"now": econ_now, "home_offers": {}}
		if scenario == "P":
			p_avail = minf(p_avail + P_REFILL_H * (econ_now - p_last) / HOUR_S, P_CEIL)
			p_last = econ_now
			ectx["home_offers"] = {"home": {"sys": home_sys, "rows": {
				Economy.STEEL: {"side": "sell", "units": p_avail, "price": 0},
				Economy.IRIDIUM_ORE: {"side": "buy", "units": P_BUY_UNITS, "price": 0}}}}
		var e0 := Time.get_ticks_usec()
		var res := sim.econ_tick(ectx)
		econ_ms.append(float(Time.get_ticks_usec() - e0) / 1000.0)
		# losses by cause
		var lost := run_d["lost"] as Dictionary
		for l: Dictionary in res.get("losses", []) as Array:
			var c := l["cause"] as String
			var le := lost.get(c, [0, 0.0]) as Array
			le[0] = (le[0] as int) + 1
			le[1] = (le[1] as float) + (l["units"] as float)
			lost[c] = le
		var pk := res.get("pickups", {}) as Dictionary
		for b: Variant in pk:
			for pe: Dictionary in pk[b] as Array:
				run_d["p_pickups"] = (run_d["p_pickups"] as int) + 1
				p_pickup_units += pe["units"] as float
				if (pe["units"] as float) < 0.0:
					p_avail = maxf(p_avail + (pe["units"] as float), 0.0)
		# new shipments
		for s in e.shipments:
			var sid_ := s["id"] as int
			if not seen_ids.has(sid_):
				seen_ids[sid_] = true
				if s.has("base"):
					var far := (s["to_sid"] if (s.get("side", "") as String) == "sell" else s["from_sid"]) as int
					var pd := run_d["p_sites"] as Dictionary
					pd[far] = (pd.get(far, 0) as int) + 1
				run_d["dispatched"] = (run_d["dispatched"] as int) + 1
				if s["item"] == Economy.SUPPLIES and not raid_started:
					var rk := "%d>%d" % [s["from_sid"], s["to_sid"]]
					route_units[rk] = (route_units.get(rk, 0.0) as float) + (s["units"] as float)
		run_d["flight_max"] = maxi(run_d["flight_max"] as int, e.shipments.size())
		# scenario R: every supplies shipment into the destination of the busiest supplies route is lost while the raids run
		# (a consumer has two suppliers: losing only the one lane would leave the other open, see docs/decisions.md E7)
		if scenario == "R":
			if not raid_started and econ_now >= raid_from:
				raid_route = busiest(route_units)
				raid_started = not raid_route.is_empty()
			if raid_started and econ_now < raid_to:
				for s: Dictionary in e.shipments.duplicate():
					if s["item"] == Economy.SUPPLIES and (s["to_sid"] as int) == raid_route[1]:
						e.lose_shipment(s["id"] as int, "pirates", "")
						run_d["forced_losses"] = (run_d["forced_losses"] as int) + 1
			if raid_started:
				var dest := raid_route[1]
				var shorts := e.short_items(dest).has(Economy.SUPPLIES)
				if econ_now >= raid_from and raid_dest_short_at < 0.0 and shorts:
					raid_dest_short_at = econ_now
				if econ_now >= raid_from and econ_now < raid_to + 2.0 * HOUR_S and e.crew(dest) < 1.0:
					raid_crew_lt1 = true
				if econ_now >= raid_to and raid_end_clean_at < 0.0 and not shorts and e.crew(dest) >= 1.0 and raid_dest_short_at >= 0.0:
					raid_end_clean_at = econ_now
		if scenario == "W" and (step + 1) % sample_every == 0:
			# X9 (measured, not gated): munitions price at the warring factions' sites, before the war and its peak after
			var mp := _munitions_price(sim, e)
			if not is_nan(mp):
				if econ_now < WAR_FROM_H * HOUR_S:
					x9["before"] = mp
				elif econ_now >= WAR_FROM_H * HOUR_S + SAMPLE_S:
					x9["peak"] = maxf(x9["peak"] as float, mp)
		if (step + 1) % sample_every == 0:
			var dt_s := SAMPLE_S
			var after_pi := econ_now >= pi_from
			if after_pi and not u0_set:
				u0_set = true
				var led0 := e.ledger()
				var m0 := run_d["made_u0"] as Dictionary
				run_d["led_u0"] = led0
				for it: String in led0:
					m0[it] = (led0[it] as Dictionary)["made"]
			for sid: int in e.sites:
				var d := e.sites[sid] as EconSiteDef
				var st := (e.site_state[sid] as Dictionary)["stock"] as Dictionary
				var rec := sim.record(sid)
				var hp := clampf(rec.station_hp, 0.0, 1.0) if rec != null else 1.0
				for it: String in d.targets:
					var tgt := d.targets[it] as float
					var stock := st[it] as float
					var needed := d.eaten_rate(it) > 0.0 and d.made_rate(it) <= 0.0
					var blocked := needed and e.is_blocked(sid, it)
					observe(pairs, sid * 16 + Economy.ITEMS.find(it), stock, tgt, needed, blocked, short_frac)
					if stock > (d.caps[it] as float) + 1.0e-6 and (step + 1) % (sample_every * 5) == 0:
						_violate(run_d, "t=%.0f site %d holds %.2f of %s above its cap %.2f" % [econ_now, sid, stock, it, d.caps[it] as float])
				if after_pi:
					var cw := e.crew(sid)
					for l in d.lines:
						var it2 := l["item"] as String
						var rate := (l["rate_h"] as float) * hp * dt_s / HOUR_S
						nominal[it2] = (nominal[it2] as float) + rate
						if (st[it2] as float) >= (d.caps[it2] as float) - 1.0e-6:
							full[it2] = (full[it2] as float) + rate * cw
		if (step + 1) % slow_every == 0:
			if econ_now >= pi_from:
				var fac := run_d["pi_fac"] as Dictionary
				var sum := 0.0
				for sid: int in e.sites:
					var pi := e.production_index(sid)
					sum += pi
					var ow := (e.sites[sid] as EconSiteDef).owner
					var fe := fac.get(ow if ow != "" else "indep", [0.0, 0]) as Array
					fe[0] = (fe[0] as float) + pi
					fe[1] = (fe[1] as int) + 1
					fac[ow if ow != "" else "indep"] = fe
				run_d["pi_sum"] = (run_d["pi_sum"] as float) + sum / float(maxi(e.sites.size(), 1))
				run_d["pi_n"] = (run_d["pi_n"] as int) + 1
				_income_sample(run_d, sim, e, weight, tu.econ_pi_ref)
				var nest := run_d["nest"] as Array
				var dtn := (econ_now - slow_t0) / HOUR_S
				var ups := 0
				var down := (sim.stats.get("timers", {}) as Dictionary).get("nest_down", {}) as Dictionary
				var loot_h := 0.0
				for n in sim.nest_ids():
					if down.has(n):
						continue
					ups += 1
					loot_h += ((e.loot_value.get(n, 0.0) as float) - (loot_prev.get(n, 0.0) as float)) / maxf(dtn, 0.0001)
				if ups > 0:
					var flat := tu.income_nest
					var inc_w := flat * (1.0 - weight) + weight * (loot_h / float(ups)) * tu.econ_loot_income
					nest[0] = (nest[0] as float) + inc_w / maxf(flat, 0.0001)
					nest[1] = (nest[1] as int) + 1
					nest[2] = (nest[2] as float) + loot_h / float(ups)
			loot_prev = e.loot_value.duplicate()
			slow_t0 = econ_now
			if (step + 1) % (slow_every * 6) == 0:
				var pis := 0.0
				var short_pairs := 0
				for sid: int in e.sites:
					pis += e.production_index(sid)
					short_pairs += e.short_items(sid).size()
				(run_d["hourly"] as Array).append({"h": roundi(econ_now / HOUR_S), "pi": pis / float(maxi(e.sites.size(), 1)), "short": short_pairs,
					"flight": e.shipments.size(), "at_war": sim.wars().size()})
				run_d["json_bytes"] = maxi(run_d["json_bytes"] as int, JSON.stringify(e.to_dict()).length())
	run_d["tick_ms"] = tick_ms   # packed arrays are values: the local copies carry the samples
	run_d["econ_ms"] = econ_ms
	if not econ_off:
		run_d["json_bytes"] = maxi(run_d["json_bytes"] as int, JSON.stringify(e.to_dict()).length())
		run_d["ledger"] = e.ledger()
		if tu.econ_x3_exact and u0_set:
			# ES1: replace the snapshot counters by the model's own room cut over the same period; keep the snapshot figure as a diag.
			var snap := item_ratios(_sub(run_d["ledger"] as Dictionary, "made", run_d["made_u0"] as Dictionary), full, nominal)
			run_d["x3_snapshot_items"] = snap["items"]
			var l0 := run_d["led_u0"] as Dictionary
			var l1 := run_d["ledger"] as Dictionary
			for it: String in l1:
				full[it] = ((l1[it] as Dictionary)["full"] as float) - ((l0[it] as Dictionary)["full"] as float)
				nominal[it] = ((l1[it] as Dictionary)["nominal"] as float) - ((l0[it] as Dictionary)["nominal"] as float)
		var cons := conservation_error(start_stock, _stock_sum(e), _flight_sum(e), run_d["ledger"] as Dictionary)
		run_d["conservation"] = cons
		if cons > 1.0e-6:
			_violate(run_d, "conservation error %s over 1e-6" % String.num_scientific(cons))
		run_d["econ_hash"] = e.fingerprint()
		run_d["sites"] = e.sites.size()
		if scenario == "R":
			run_d["x4"] = _x4_result(raid_started, raid_route, raid_from, raid_to, raid_dest_short_at, raid_crew_lt1, raid_end_clean_at, hours * HOUR_S)
		if scenario == "P":
			run_d["p_pickup_units"] = p_pickup_units
	run_d["wall_s"] = float(Time.get_ticks_usec() - wall0) / 1.0e6
	return run_d


## Mean `EconSim.site_price` of munitions over the sites (with a munitions target) of the two warring factions' systems; NAN when none.
static func _munitions_price(sim: FactionSim, e: EconSim) -> float:
	var sum := 0.0
	var n := 0
	for fid: String in [WAR_A, WAR_B]:
		for sid: int in sim.owned_ids(fid):
			var d := e.sites.get(sid) as EconSiteDef
			if d == null or not d.targets.has(Economy.MUNITIONS):
				continue
			sum += e.site_price(sid, Economy.MUNITIONS)
			n += 1
	return sum / float(n) if n > 0 else NAN


static func _x4_result(started: bool, route: Array[int], from_s: float, to_s: float, short_at: float, crew_lt1: bool, clean_at: float, end_s: float) -> Dictionary:
	var out := {"route": route, "from_h": from_s / HOUR_S, "to_h": to_s / HOUR_S, "crew_lt1": crew_lt1,
		"short_min": NAN, "recover_h": NAN, "raided": started}
	if not started:
		return out
	# short_at < 0: the destination never ran short, the lane figures are a number of their own ("never" = 1e6, reported only)
	out["short_min"] = (short_at - from_s) / 60.0 if short_at >= 0.0 else 1.0e6
	if end_s <= to_s:
		return out
	if short_at < 0.0:
		out["recover_h"] = 0.0   # nothing to recover from (the raid did not bite; the run's forced losses say how hard it tried)
	elif clean_at >= 0.0:
		out["recover_h"] = (clean_at - to_s) / HOUR_S
	elif end_s - to_s >= RECOVER_MAX_H * HOUR_S:
		out["recover_h"] = 1.0e6   # observed for the whole window and still not clean
	# else: the run ended inside the window, NaN = not judgeable (a MISS in `check`)
	return out


## Per territorial faction: income at `weight` over the flat base, from the owned systems' flat incomes (Decision 5; E3 is not
## merged, this is the formula the plan fixes). Added to run["income"] as [sum of ratios, samples].
static func _income_sample(run_d: Dictionary, sim: FactionSim, e: EconSim, weight: float, pi_ref: float) -> void:
	var tu := Tuning.g()
	var inc := run_d["income"] as Dictionary
	for fid in sim.faction_ids():
		var d := Factions.get_def(fid)
		if d == null or d.sim_role != "territorial":
			continue
		var flat := 0.0
		var weighted := 0.0
		for sid in sim.owned_ids(fid):
			var base := 0.0
			match sim.galaxy.systems[sid].type:
				SystemInfo.Type.FACTION_CORE:
					base = tu.income_core
				SystemInfo.Type.TRADE_HUB:
					base = tu.income_hub
				SystemInfo.Type.MINING_BELT:
					base = tu.income_belt
				SystemInfo.Type.PIRATE_NEST:
					base = 0.0
				_:
					base = tu.income_empty
			base *= clampf(sim.records[sid].station_hp, 0.0, 1.0)
			flat += base
			weighted += base * income_factor(weight, e.production_index(sid), pi_ref)
		if flat > 0.0:
			var ie := inc.get(fid, [0.0, 0]) as Array
			ie[0] = (ie[0] as float) + weighted / flat
			ie[1] = (ie[1] as int) + 1
			inc[fid] = ie
