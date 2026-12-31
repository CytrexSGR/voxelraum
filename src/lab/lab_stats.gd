class_name LabStats extends RefCounted
## Statistics of the economy lab (docs/plan-sandbox.md, Decision D): pure functions, no state (MP8), no randomness (MP5).
## `mean`, `sd`, `ci95`, `paired_d`, `verdict`, `paired_recovery_h` are the frozen helpers; `aggregate` turns the runs of an
## experiment into the aggregate JSON (D), `summary_text` into the one-line-per-arm table, `mean_csv` into `mean_<arm>.csv`.
## `tools/lab_aggregate.gd` only reads the run files and writes what these functions return.

## t(0.975, df) for df 1..29, i.e. n = 2..30 values.
const T95: Array[float] = [12.706, 4.303, 3.182, 2.776, 2.571, 2.447, 2.365, 2.306, 2.262, 2.228, 2.201, 2.179, 2.160, 2.145,
	2.131, 2.120, 2.110, 2.101, 2.093, 2.086, 2.080, 2.074, 2.069, 2.064, 2.060, 2.056, 2.052, 2.048, 2.045]
const T95_LARGE := 1.96
const D_CAP := 99.0
const DAY_H := 24.0
## Recovery (plan C.3): the arm's short share is back at 1.2 x the control's of the same seed and time + 0.02, held for 1 h.
const REC_FACTOR := 1.2
const REC_ABS := 0.02
const REC_HOLD_H := 1.0
## Keep rule of plan F.2.
const KEEP_D := -0.8
const KEEP_WORST := 0.02
const KEEP_DAYS := 2.0
## Sample spacing assumed by `paired_recovery_h` when no time column is given (the default `sample_s` of 600 s).
const DEFAULT_STEP_H := 1.0 / 6.0

## Metric columns where a higher value is worse for the economy; everything else listed under LOW_WORSE is worse when lower.
## A metric in neither list counts as "higher is worse".
const LOW_WORSE_PARTS: Array[String] = ["pi_", "power_ratio", "made_", "stock_ratio", "spread", "flight", "dispatched"]


static func mean(v: PackedFloat64Array) -> float:
	if v.is_empty():
		return 0.0
	var s := 0.0
	for x in v:
		s += x
	return s / float(v.size())


## Sample standard deviation (n - 1); 0 for fewer than two values.
static func sd(v: PackedFloat64Array) -> float:
	if v.size() < 2:
		return 0.0
	var m := mean(v)
	var s := 0.0
	for x in v:
		s += (x - m) * (x - m)
	return sqrt(s / float(v.size() - 1))


## [lo, hi] = mean +- t(0.975, n-1) x sd / sqrt(n); [mean, mean] for fewer than two values.
static func ci95(v: PackedFloat64Array) -> PackedFloat64Array:
	var m := mean(v)
	var n := v.size()
	if n < 2:
		return PackedFloat64Array([m, m])
	var t := T95[n - 2] if n <= T95.size() + 1 else T95_LARGE
	var half := t * sd(v) / sqrt(float(n))
	return PackedFloat64Array([m - half, m + half])


## Paired effect size of `treat` against `control` (same seeds, same order): mean of the differences (treat - control) over
## their sd; 0 when the differences are all 0, +-99 when they are all equal and not 0 (and as a cap).
static func paired_d(control: PackedFloat64Array, treat: PackedFloat64Array) -> float:
	var n := mini(control.size(), treat.size())
	if n == 0:
		return 0.0
	var diff := PackedFloat64Array()
	for i in n:
		diff.append(treat[i] - control[i])
	var m := mean(diff)
	var s := sd(diff)
	if s < 1.0e-12:
		if absf(m) < 1.0e-12:
			return 0.0
		return D_CAP if m > 0.0 else -D_CAP
	return clampf(m / s, -D_CAP, D_CAP)


## `runs` = run JSONs of one arm (a missing or failed run is `{"status": "failed"}`). A run counts as stable when its status is
## ok, `stable` is true and it survived at least `days` days. "stable" = at least `min_seeds` stable runs, "partial" = at least
## half of the runs, else "unstable".
static func verdict(runs: Array[Dictionary], days: int, min_seeds: int) -> String:
	var n := runs.size()
	var stable := 0
	for r in runs:
		if _is_stable(r, days):
			stable += 1
	var need := min_seeds if min_seeds > 0 else n
	if n > 0 and stable >= need:
		return "stable"
	if n > 0 and stable * 2 >= n:
		return "partial"
	return "unstable"


static func _is_stable(r: Dictionary, days: int) -> bool:
	return str(r.get("status", "")) == "ok" and (r.get("stable", false) as bool) and _num(r.get("survived_days", 0)) >= float(days)


## Hours from `end_h` until the arm's series is back to `REC_FACTOR` x the control's series (same seed, same sample) + `REC_ABS`,
## and stays so for `REC_HOLD_H`; -1 = never (also when the run ends before the hold is complete). `t_h` is the time of each
## sample in hours; empty = sample i is at (i + 1) x `DEFAULT_STEP_H`.
static func paired_recovery_h(arm_series: PackedFloat32Array, control_series: PackedFloat32Array, end_h: float,
		t_h: PackedFloat32Array = PackedFloat32Array()) -> float:
	var n := mini(arm_series.size(), control_series.size())
	var ts := PackedFloat64Array()
	for i in n:
		ts.append(float(t_h[i]) if i < t_h.size() else float(i + 1) * DEFAULT_STEP_H)
	for i in n:
		if ts[i] < end_h - 1.0e-6:
			continue
		var held := true
		var covered := false
		for j in range(i, n):
			if ts[j] > ts[i] + REC_HOLD_H + 1.0e-6:
				break
			covered = covered or ts[j] >= ts[i] + REC_HOLD_H - 1.0e-6
			if arm_series[j] > REC_FACTOR * control_series[j] + REC_ABS:
				held = false
				break
		if held and covered:
			return ts[i] - end_h
	return -1.0


## True when a higher value of the metric column is the worse one.
static func higher_is_worse(col: String) -> bool:
	for p in LOW_WORSE_PARTS:
		if col.contains(p):
			return false
	return true


## Day means of one column: 24 h blocks of `t_h` (a sample at exactly 24 h closes day 1); the last block may be short.
static func day_means(t_h: PackedFloat32Array, col: PackedFloat32Array) -> PackedFloat64Array:
	var sums: Array[float] = []
	var counts: Array[int] = []
	for i in mini(t_h.size(), col.size()):
		var d := maxi(ceili((float(t_h[i]) - 1.0e-4) / DAY_H), 1) - 1
		while sums.size() <= d:
			sums.append(0.0)
			counts.append(0)
		sums[d] += col[i]
		counts[d] += 1
	var out := PackedFloat64Array()
	for d in sums.size():
		out.append(sums[d] / float(counts[d]) if counts[d] > 0 else 0.0)
	return out


## One metric of one run: {"end": mean of the last day, "worst": the worst day mean}; {} when the column is missing.
static func metric_of_run(cols: Dictionary, col: String) -> Dictionary:
	if not cols.has(col) or not cols.has("t_h"):
		return {}
	var days := day_means(cols["t_h"] as PackedFloat32Array, cols[col] as PackedFloat32Array)
	if days.is_empty():
		return {}
	var worst := days[0]
	for x in days:
		worst = maxf(worst, x) if higher_is_worse(col) else minf(worst, x)
	return {"end": days[days.size() - 1], "worst": worst}


# --- aggregate -----------------------------------------------------------------------------------------------------

## `def` = definition.json (arms, seeds, control, metrics, verdict); `runs` = {arm: {seed (int): {"json": run JSON, "cols":
## {column: PackedFloat32Array}}}} (a missing run is simply absent). Returns the aggregate JSON of plan D plus, per arm,
## `keep_vs_control` (the keep rule of F.2) and, per metric, `worst` (the worst day mean per seed, aggregated alike).
static func aggregate(def: Dictionary, runs: Dictionary) -> Dictionary:
	var control := str(def.get("control", ""))
	var vcfg := def.get("verdict", {}) as Dictionary
	var days_req := roundi(_num(vcfg.get("days", 7)))
	var seeds: Array[int] = []
	for s: Variant in def.get("seeds", []) as Array:
		seeds.append(roundi(_num(s)))
	var min_seeds := roundi(_num(vcfg.get("min_stable_seeds", seeds.size())))
	var metrics: Array[String] = []
	for m: Variant in def.get("metrics", []) as Array:
		metrics.append(str(m))
	if not metrics.has("short_share"):
		metrics.append("short_share")  # the keep rule reads it; `hidden` below drops it from the output again
	var listed := {}
	for m: Variant in def.get("metrics", []) as Array:
		listed[str(m)] = true
	var arm_defs := {}
	for a: Variant in def.get("arms", []) as Array:
		arm_defs[str((a as Dictionary)["name"])] = a
	# per arm, per metric, per seed
	var vals := {}
	for name: String in arm_defs:
		var per_metric := {}
		for m in metrics:
			var per_seed := {}
			for s in seeds:
				var r := _run_of(runs, name, s)
				if r.is_empty() or not _ok(r):
					continue
				var mv := metric_of_run(r["cols"] as Dictionary, m)
				if not mv.is_empty():
					per_seed[s] = mv
			per_metric[m] = per_seed
		vals[name] = per_metric
	var out_arms := {}
	for name: String in arm_defs:
		var arm_def := arm_defs[name] as Dictionary
		var is_control := name == control
		var list_runs: Array[Dictionary] = []
		var ok_runs: Array[Dictionary] = []
		for s in seeds:
			var r := _run_of(runs, name, s)
			if r.is_empty():
				list_runs.append({"status": "failed"})
			else:
				var js := r["json"] as Dictionary
				list_runs.append(js)
				if _ok(r):
					ok_runs.append(js)
		var entry := {"n": ok_runs.size(), "failed": seeds.size() - ok_runs.size()}
		var stable_seeds := 0
		var spiral_seeds := 0
		var survived := PackedFloat64Array()
		for js in ok_runs:
			if _is_stable(js, days_req):
				stable_seeds += 1
			if (js.get("spiral", false) as bool):
				spiral_seeds += 1
			survived.append(_num(js.get("survived_days", 0)))
		entry["stable_seeds"] = stable_seeds
		entry["verdict"] = verdict(list_runs, days_req, min_seeds)
		entry["survived_days"] = _min_med_max(survived)
		entry["spiral_seeds"] = spiral_seeds
		entry["windows"] = _windows(ok_runs)
		var mdict := {}
		for m in metrics:
			if not listed.has(m):
				continue
			mdict[m] = _metric_entry(m, vals[name][m] as Dictionary, null if is_control else (vals[control][m] as Dictionary))
		entry["metrics"] = mdict
		entry["recovery_h"] = _recoveries(arm_defs, name, control, seeds, runs)
		entry["lines"] = _lines(arm_defs, name, control, seeds, runs)
		entry["spread_med"] = _spread(ok_runs, null if is_control else out_arms.get(control, {}))
		entry["perf"] = _perf(ok_runs)
		if not is_control and vals.has(control):
			entry["keep_vs_control"] = _keep(vals[name]["short_share"] as Dictionary, vals[control]["short_share"] as Dictionary,
				survived, _survived_of(control, seeds, runs))
		out_arms[name] = entry
	return {"schema": 1, "experiment": def.get("id", ""), "commit": def.get("commit", ""), "control": control, "arms": out_arms}


static func _num(v: Variant) -> float:
	if v is float:
		return v as float
	if v is int:
		return float(v as int)
	return 0.0


static func _run_of(runs: Dictionary, arm: String, seed_value: int) -> Dictionary:
	var per := runs.get(arm, {}) as Dictionary
	return per.get(seed_value, {}) as Dictionary


static func _ok(r: Dictionary) -> bool:
	return str((r.get("json", {}) as Dictionary).get("status", "")) == "ok"


static func _survived_of(arm: String, seeds: Array[int], runs: Dictionary) -> PackedFloat64Array:
	var out := PackedFloat64Array()
	for s in seeds:
		var r := _run_of(runs, arm, s)
		if not r.is_empty() and _ok(r):
			out.append(_num((r["json"] as Dictionary).get("survived_days", 0)))
	return out


static func _median(v: PackedFloat64Array) -> float:
	if v.is_empty():
		return 0.0
	var a := Array(v)
	a.sort()
	var n := a.size()
	if n % 2 == 1:
		return a[n / 2] as float
	return 0.5 * ((a[n / 2 - 1] as float) + (a[n / 2] as float))


static func _min_med_max(v: PackedFloat64Array) -> Dictionary:
	if v.is_empty():
		return {"min": 0, "median": 0, "max": 0}
	var lo := v[0]
	var hi := v[0]
	for x in v:
		lo = minf(lo, x)
		hi = maxf(hi, x)
	return {"min": roundi(lo), "median": roundf(_median(v) * 2.0) / 2.0, "max": roundi(hi)}


static func _windows(ok_runs: Array[Dictionary]) -> Dictionary:
	var out := {}
	for k: String in ["X1", "X2", "X3", "X8"]:
		var green := 0
		var total := 0
		for js in ok_runs:
			for d: Variant in js.get("days", []) as Array:
				total += 1
				if ((d as Dictionary).get("pass", {}) as Dictionary).get(k, false) as bool:
					green += 1
		out[k] = {"green_seed_days": green, "of": total}
	return out


static func _stat_block(v: PackedFloat64Array) -> Dictionary:
	var lo := 0.0
	var hi := 0.0
	if not v.is_empty():
		lo = v[0]
		hi = v[0]
		for x in v:
			lo = minf(lo, x)
			hi = maxf(hi, x)
	var ci := ci95(v)
	return {"mean": mean(v), "sd": sd(v), "ci95": [ci[0], ci[1]], "min": lo, "max": hi}


## `per_seed` = {seed: {"end", "worst"}}; `ctrl` = the control's (null for the control itself). Paired by seed.
static func _metric_entry(col: String, per_seed: Dictionary, ctrl: Variant) -> Dictionary:
	var ends := PackedFloat64Array()
	var worsts := PackedFloat64Array()
	var c_ends := PackedFloat64Array()
	var c_worsts := PackedFloat64Array()
	var p_ends := PackedFloat64Array()
	var p_worsts := PackedFloat64Array()
	var seeds_sorted: Array = per_seed.keys()
	seeds_sorted.sort()
	for s: Variant in seeds_sorted:
		var e := (per_seed[s] as Dictionary)["end"] as float
		var w := (per_seed[s] as Dictionary)["worst"] as float
		ends.append(e)
		worsts.append(w)
		if ctrl != null and (ctrl as Dictionary).has(s):
			var cm := (ctrl as Dictionary)[s] as Dictionary
			c_ends.append(cm["end"] as float)
			c_worsts.append(cm["worst"] as float)
			p_ends.append(e)
			p_worsts.append(w)
	var out := _stat_block(ends)
	out["worse"] = "high" if higher_is_worse(col) else "low"
	var worst := _stat_block(worsts)
	if ctrl != null:
		_add_diff(out, p_ends, c_ends)
		_add_diff(worst, p_worsts, c_worsts)
	out["worst"] = worst
	return out


static func _add_diff(block: Dictionary, treat: PackedFloat64Array, ctrl: PackedFloat64Array) -> void:
	var tm := mean(treat)
	var cm := mean(ctrl)
	block["diff_abs_vs_control"] = tm - cm
	block["diff_vs_control"] = (tm - cm) / absf(cm) if absf(cm) > 1.0e-12 else (0.0 if absf(tm - cm) < 1.0e-12 else null)
	block["d_vs_control"] = paired_d(ctrl, treat)


## Recovery per event with an end: paired against the control's same-seed run when the control has no event of that id,
## else the run JSON's own figure (`"paired": false`).
static func _recoveries(arm_defs: Dictionary, name: String, control: String, seeds: Array[int], runs: Dictionary) -> Dictionary:
	var out := {}
	var events := ((arm_defs[name] as Dictionary).get("scenario", {}) as Dictionary).get("events", []) as Array
	var c_ids := {}
	if arm_defs.has(control):
		for ce: Variant in (((arm_defs[control] as Dictionary).get("scenario", {}) as Dictionary).get("events", []) as Array):
			c_ids[str((ce as Dictionary).get("id", ""))] = true
	for ev_v: Variant in events:
		var ev := ev_v as Dictionary
		if not ev.has("until_h") or ev["until_h"] == null:
			continue
		var id := str(ev["id"])
		var paired := name != control and not c_ids.has(id)
		var figs := PackedFloat64Array()
		for s in seeds:
			var r := _run_of(runs, name, s)
			if r.is_empty() or not _ok(r):
				continue
			if paired:
				var c := _run_of(runs, control, s)
				if c.is_empty() or not _ok(c):
					continue
				var rc := r["cols"] as Dictionary
				var cc := c["cols"] as Dictionary
				if rc.has("short_share") and cc.has("short_share") and rc.has("t_h"):
					figs.append(paired_recovery_h(rc["short_share"] as PackedFloat32Array, cc["short_share"] as PackedFloat32Array,
						_num(ev["until_h"]), rc["t_h"] as PackedFloat32Array))
			else:
				var rec: Variant = ((r["json"] as Dictionary).get("recovery_h", {}) as Dictionary).get(id)
				if rec != null:
					figs.append(_num(rec))
		var finite := PackedFloat64Array()
		var never := 0
		for f in figs:
			if f < 0.0:
				never += 1
			else:
				finite.append(f)
		var mx := 0.0
		for f in finite:
			mx = maxf(mx, f)
		out[id] = {"median": _median(finite) if not finite.is_empty() else -1.0, "max": mx if not finite.is_empty() else -1.0,
			"never": never, "n": figs.size(), "paired": paired}
	return out


## Per item and event window: the largest paired difference of `full_longest_h` (arm minus control, same seed). A control
## without that event has no window of its own: no figure is written for that item and event (the whole-run `all` figure is not
## comparable with an event window).
static func _lines(arm_defs: Dictionary, name: String, control: String, seeds: Array[int], runs: Dictionary) -> Dictionary:
	var out := {}
	if name == control:
		return out
	var events := ((arm_defs[name] as Dictionary).get("scenario", {}) as Dictionary).get("events", []) as Array
	for ev_v: Variant in events:
		var ev := ev_v as Dictionary
		if not ev.has("until_h"):
			continue
		var id := str(ev["id"])
		var best := {}
		for s in seeds:
			var r := _run_of(runs, name, s)
			var c := _run_of(runs, control, s)
			if r.is_empty() or c.is_empty() or not _ok(r) or not _ok(c):
				continue
			var lines := (r["json"] as Dictionary).get("lines", {}) as Dictionary
			var c_lines := (c["json"] as Dictionary).get("lines", {}) as Dictionary
			for item: String in lines:
				var fl := ((lines[item] as Dictionary).get("full_longest_h", {}) as Dictionary)
				if not fl.has(id):
					continue
				var cfl := ((c_lines.get(item, {}) as Dictionary).get("full_longest_h", {}) as Dictionary)
				if not cfl.has(id):
					continue  # no window in the control: the whole-run figure is no paired difference
				var basis := "window"
				var diff := _num(fl[id]) - _num(cfl[id])
				var key := "full_longest_h_" + id
				if not best.has(item):
					best[item] = {}
				var b := best[item] as Dictionary
				if not b.has(key) or diff > (b[key] as Dictionary)["max_diff_vs_control"]:
					b[key] = {"max_diff_vs_control": diff, "control_basis": basis}
		for item: String in best:
			if not out.has(item):
				out[item] = {}
			(out[item] as Dictionary).merge(best[item] as Dictionary, true)
	return out


static func _spread(ok_runs: Array[Dictionary], control_entry: Variant) -> Dictionary:
	var v := PackedFloat64Array()
	for js in ok_runs:
		for d: Variant in js.get("days", []) as Array:
			var sp: Variant = ((d as Dictionary).get("x", {}) as Dictionary).get("spread_med")
			if sp != null:
				v.append(_num(sp))
	var med := _median(v)
	var out := {"median": med}
	if control_entry != null and not (control_entry as Dictionary).is_empty():
		var cmed := (((control_entry as Dictionary).get("spread_med", {}) as Dictionary).get("median", 0.0)) as float
		out["ratio_vs_control"] = med / cmed if cmed > 1.0e-12 else null
	return out


static func _perf(ok_runs: Array[Dictionary]) -> Dictionary:
	var p95 := 0.0
	var jb := 0.0
	var wall := PackedFloat64Array()
	for js in ok_runs:
		var p := js.get("perf", {}) as Dictionary
		p95 = maxf(p95, _num(p.get("econ_p95_ms", 0.0)))
		jb = maxf(jb, _num(p.get("json_bytes", 0.0)))
		wall.append(_num(p.get("wall_s", 0.0)))
	return {"econ_p95_ms_max": p95, "json_bytes_max": roundi(jb), "wall_s_mean": mean(wall)}


## The keep rule of F.2 on `short_share`: d <= -0.8 (end value) and the worst day improves by >= 0.02 absolute, or the median
## survived days rise by >= 2.
static func _keep(arm_vals: Dictionary, ctrl_vals: Dictionary, arm_surv: PackedFloat64Array, ctrl_surv: PackedFloat64Array) -> Dictionary:
	var a_end := PackedFloat64Array()
	var c_end := PackedFloat64Array()
	var a_worst := PackedFloat64Array()
	var c_worst := PackedFloat64Array()
	var ks: Array = arm_vals.keys()
	ks.sort()
	for s: Variant in ks:
		if ctrl_vals.has(s):
			a_end.append(((arm_vals[s] as Dictionary)["end"]) as float)
			c_end.append(((ctrl_vals[s] as Dictionary)["end"]) as float)
			a_worst.append(((arm_vals[s] as Dictionary)["worst"]) as float)
			c_worst.append(((ctrl_vals[s] as Dictionary)["worst"]) as float)
	var d := paired_d(c_end, a_end)
	var improve := mean(c_worst) - mean(a_worst)
	var gain := _median(arm_surv) - _median(ctrl_surv)
	var keep := (d <= KEEP_D and improve >= KEEP_WORST) or gain >= KEEP_DAYS
	return {"short_share_d": d, "worst_day_improvement": improve, "median_survived_days_gain": gain, "keep": keep}


# --- text and csv --------------------------------------------------------------------------------------------------

## One line per arm (plan D), control first, then the arms in definition order; a header line names the experiment.
static func summary_text(agg: Dictionary, def: Dictionary) -> String:
	var lines: Array[String] = ["# %s  commit %s  control %s" % [str(agg.get("experiment", "")), str(agg.get("commit", "")), str(agg.get("control", ""))]]
	var arms := agg["arms"] as Dictionary
	var order: Array[String] = []
	for a: Variant in def.get("arms", []) as Array:
		order.append(str((a as Dictionary)["name"]))
	var seeds_n := (def.get("seeds", []) as Array).size()
	var metric := "short_share"
	var listed := def.get("metrics", []) as Array
	if not listed.has("short_share") and not listed.is_empty():
		metric = str(listed[0])
	for name in order:
		var e := arms[name] as Dictionary
		var sv := e["survived_days"] as Dictionary
		var w := e["windows"] as Dictionary
		var win_parts: Array[String] = []
		for k: String in ["X1", "X2", "X3", "X8"]:
			var wk := w[k] as Dictionary
			win_parts.append("%s %d/%d" % [k, wk["green_seed_days"], wk["of"]])
		var m := (e["metrics"] as Dictionary).get(metric, {}) as Dictionary
		var mtxt := "%s n/a" % metric
		if not m.is_empty():
			var worst := m["worst"] as Dictionary
			mtxt = "%s %.2f (worst day %.2f" % [metric, m["mean"], worst["mean"]]
			if m.has("d_vs_control"):
				var rel: Variant = m.get("diff_vs_control")
				mtxt += ", d %.1f, %s)" % [m["d_vs_control"], ("%+.2f" % rel) if rel != null else "n/a"]
			else:
				mtxt += ", control)"
		var sp := e["spread_med"] as Dictionary
		var sptxt := "spread %.2f" % sp["median"]
		if sp.has("ratio_vs_control"):
			var ratio: Variant = sp["ratio_vs_control"]
			sptxt = ("spread %.2fx" % ratio) if ratio != null else "spread n/a"
		var line := "%s | %s | stable %d/%d | days %d/%d/%d | spiral %d | %s | %s | %s | p95 %.2f ms" % [name, e["verdict"],
			e["stable_seeds"], seeds_n, sv["min"], sv["median"], sv["max"], e["spiral_seeds"], " ".join(win_parts), mtxt, sptxt,
			(e["perf"] as Dictionary)["econ_p95_ms_max"]]
		if (e["failed"] as int) > 0:
			line += " | failed %d" % e["failed"]
		lines.append(line)
	return "\n".join(lines) + "\n"


## `mean_<arm>.csv`: `t_h`, then for every other column `<col>`, `<col>.min`, `<col>.max` over the runs (cols = one dictionary
## {column: PackedFloat32Array} per run); rows are cut to the shortest run.
static func mean_csv(runs_cols: Array[Dictionary]) -> String:
	if runs_cols.is_empty():
		return ""
	var first := runs_cols[0]
	var names: Array[String] = []
	for c: Variant in first.keys():
		names.append(str(c))
	var rows := -1
	for rc in runs_cols:
		var n := (rc.get("t_h", PackedFloat32Array()) as PackedFloat32Array).size()
		rows = n if rows < 0 else mini(rows, n)
	var header: Array[String] = ["t_h"]
	for c in names:
		if c != "t_h":
			header.append_array([c, c + ".min", c + ".max"])
	var lines: Array[String] = [",".join(header)]
	for i in rows:
		var cells: Array[String] = [_fmt((first["t_h"] as PackedFloat32Array)[i])]
		for c in names:
			if c == "t_h":
				continue
			var sum := 0.0
			var lo := INF
			var hi := -INF
			var cnt := 0
			for rc in runs_cols:
				if rc.has(c):
					var x := (rc[c] as PackedFloat32Array)[i]
					sum += x
					lo = minf(lo, x)
					hi = maxf(hi, x)
					cnt += 1
			if cnt == 0:
				cells.append_array(["0", "0", "0"])
			else:
				cells.append_array([_fmt(sum / float(cnt)), _fmt(lo), _fmt(hi)])
		lines.append(",".join(cells))
	return "\n".join(lines) + "\n"


static func _fmt(v: float) -> String:
	return str(snappedf(v, 1.0e-6))
