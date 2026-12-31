class_name LabSoak
extends RefCounted
## Soak layer A (docs/plan-sandbox-track.md "Runs well", A1-A8): the faction-side numbers of one lab run and the nightly summary.
## `LabCollector` owns one per run and feeds it every sim tick (`on_tick`: the happenings of `FactionSim.advance` and, every 60 s,
## a sample taken the way `SimBench.run` does, so the figures are comparable with `bench_galaxy`); `LabWorld.run_json` adds
## `record()` to the run JSON as `soak`. The static half turns the run JSONs of one night into the summary file that
## `tools/soak_summary.gd` writes and `tools/soak_a.py` pushes to the branch `soak-log` (`night_summary`, `skipped_summary`).
## Node-free, no randomness (MP5), no static state (MP8). Nothing here fails a night: the flags say what is green, the calendar rule
## (plan, "Calendar rule") decides later what counts.

const SCHEMA := 1
## One faction sample per this many game seconds (the bench's `SimBench.SAMPLE_S`).
const SAMPLE_S := 60.0
## Flags per seed. The plan's A8 is an arm-level verdict (`arm_block`: `A8_seed` on every seed AND X1, X2, X3), so the per-seed part is
## called `A8_seed`. A2 (determinism) is the pair of hashes per seed plus the night's rerun record (`night_summary`), not a flag.
const A_IDS: Array[String] = ["A1", "A3", "A4", "A5", "A6", "A7", "A8_seed"]

## A1: conservation error and the sink's share of production in `winner_calm` (the control arm).
const CONS_MAX := 1.0e-6
const SINK_SHARE_MAX := 0.01
## A3: band of power against the start power (W15) and the share of samples that must lie in it.
const BAND_LO := 0.4
const BAND_HI := 2.5
const BAND_MIN_PCT := 90.0
## A4: dominance, strongest over weakest territorial power above this ratio, at most this share of samples.
const DOM_RATIO := 3.0
const DOM_MAX_PCT := 25.0
## A5: power under this (absolute) while the faction still holds systems, at most this long.
const DEAD_POWER := 0.1
const DEAD_MAX_H := 2.0
## A6: first flip, flips per hour, owned total at the end against the start (W8), resources stuck at zero (W16).
const FIRST_FLIP_MAX_H := 6.0
const FLIPS_LO := 0.15
const FLIPS_HI := 1.0
const OWNED_LO := 70.0
const OWNED_HI := 150.0
const STUCK_MAX_H := 2.0
## A7: pirate raids per game hour (W1).
const RAIDS_LO := 4.0
const RAIDS_HI := 12.0
## A8: X1 and X3 must be green on this share of seed-days (50 of 56), X2 on all of them.
const XDAY_MIN := 50.0 / 56.0

var _terr: Array[String] = []
var _start: Dictionary = {}
var _cap: Dictionary = {}
var _tick_s := 10.0
var _every := 6
var _k := 0
var _seen: Dictionary = {}
var _raids := 0
var _flips := 0
var _first_flip_h := -1.0
var _n := 0
var _band_in := 0
var _band_cap_in := 0
var _band_n := 0
var _dom := 0
var _dead_run: Dictionary = {}
var _dead_max := 0
var _stuck_run: Dictionary = {}
var _stuck_max := 0
var _out_range := 0
var _res_cap := 0.0
var _pir_first := 0
var _pir_min := 1 << 30
var _pir_max := 0
var _pir_sum := 0
var _pir_last := 0
var _owned_first := 0
var _owned_last := 0
## faction id -> [min, max] of power over start power over the run (diagnostics for the summary).
var _ratio: Dictionary = {}
## The `territory` block (fbal): per territorial faction the systems held at the start, the expansions (a flip with no defender)
## and conquests it made, the samples it was at peace in, and how often it was the weakest in a dominance sample (A4).
var _start_owned: Dictionary = {}
var _exp: Dictionary = {}
var _conq: Dictionary = {}
var _peace_n: Dictionary = {}
var _dom_weak: Dictionary = {}


func setup(w: LabWorld) -> void:
	var tu := Tuning.g()
	_tick_s = tu.sim_tick_s
	_every = maxi(1, roundi(SAMPLE_S / _tick_s))
	_res_cap = tu.res_cap
	_terr = []
	for d in Factions.all():
		if d.sim_role == "territorial":
			_terr.append(d.id)
	_terr.sort()
	for f in _terr:
		var st := w.state.sim.faction_state(f)
		_start[f] = maxf(st.start_power, 0.0001)
		_cap[f] = Factions.get_def(f).fleet_cap
		_start_owned[f] = w.state.sim.owned_ids(f).size()
		_exp[f] = 0
		_conq[f] = 0
		_peace_n[f] = 0
		_dom_weak[f] = 0
	_sample(w.state.sim, true)


## Called by `LabWorld` after every `sim.advance` with its happenings.
func on_tick(w: LabWorld, happenings: Array[Dictionary]) -> void:
	var sim := w.state.sim
	for e in sim.events:
		if not _seen.has(e.id):
			_seen[e.id] = e
	for h in happenings:
		var typ := str(h.get("type", ""))
		if typ == "end":
			var ev := _seen.get(h.get("event", -1)) as SimEvent
			if ev != null and ev.kind == SimEvent.Kind.PIRATE_RAID:
				_raids += 1
			_seen.erase(h.get("event", -1))
		elif typ == "flip":
			_flips += 1
			var who := str(h.get("attacker", ""))
			if _exp.has(who):
				if str(h.get("defender", "")) == "":
					_exp[who] = (_exp[who] as int) + 1
				else:
					_conq[who] = (_conq[who] as int) + 1
			if _first_flip_h < 0.0:
				_first_flip_h = sim.t / 3600.0
	_k += 1
	if _k % _every == 0:
		_sample(sim, false)


func _sample(sim: FactionSim, first: bool) -> void:
	_n += 1
	var lo := INF
	var hi := 0.0
	var weakest := ""
	for f in _terr:
		var st := sim.faction_state(f)
		var p := st.power()
		if sim.peaceful(f):
			_peace_n[f] = (_peace_n[f] as int) + 1
		if weakest == "" or p < sim.faction_state(weakest).power():
			weakest = f
		var start := _start[f] as float
		var ratio := p / start
		_band_n += 1
		_band_in += 1 if (ratio >= BAND_LO and ratio <= BAND_HI) else 0
		_band_cap_in += 1 if band_cap_ok(p, start, _cap[f] as float) else 0
		var mm := _ratio.get(f, [INF, 0.0]) as Array
		mm[0] = minf(mm[0] as float, ratio)
		mm[1] = maxf(mm[1] as float, ratio)
		_ratio[f] = mm
		lo = minf(lo, p)
		hi = maxf(hi, p)
		var held := sim.owned_ids(f).size()
		if p < DEAD_POWER and held > 0:
			_dead_run[f] = (_dead_run.get(f, 0) as int) + 1
			_dead_max = maxi(_dead_max, _dead_run[f] as int)
		else:
			_dead_run[f] = 0
		var rv := st.resources
		if rv < 0.0 or rv > _res_cap + 0.001:
			_out_range += 1
		if rv <= 0.0:
			_stuck_run[f] = (_stuck_run.get(f, 0) as int) + 1
			_stuck_max = maxi(_stuck_max, _stuck_run[f] as int)
		else:
			_stuck_run[f] = 0
	if not _terr.is_empty() and (lo <= 0.0 or hi / lo > DOM_RATIO):
		_dom += 1
		_dom_weak[weakest] = (_dom_weak[weakest] as int) + 1
	var owned := 0
	for s in sim.galaxy.systems:
		if _is_builder(s.faction):
			owned += 1
	var pir := sim.owned_ids("pirates").size()
	if first:
		_owned_first = owned
		_pir_first = pir
	_owned_last = owned
	_pir_min = mini(_pir_min, pir)
	_pir_max = maxi(_pir_max, pir)
	_pir_sum += pir
	_pir_last = pir


static func _is_builder(faction_id: String) -> bool:
	if faction_id == "":
		return false
	var d := Factions.get_def(faction_id)
	return d != null and not d.hostile and d.sim_role != "raider"


## The cap-aware band of W15 (A3): a faction is in band when its power is at least `BAND_LO` x start and at most the larger of
## `BAND_HI` x start and its `fleet_cap`. The old band ("x start" only) cannot hold a faction whose cap is more than 2.5 x its start
## power: one that grew to its cap is out of band for having done what the sim lets it do. S5 records this as the definition.
static func band_cap_ok(power: float, start: float, cap: float) -> bool:
	return power >= BAND_LO * start and power <= maxf(BAND_HI * start, cap) + 1.0e-9


static func _pct(num: float, den: float) -> float:
	return 100.0 * num / den if den > 0.0 else NAN


## The soak block of the run JSON. `days` and `spiral` are the collector's (X windows per game day), `cons` the conservation error.
func record(w: LabWorld, days: Array, spiral: bool, cons: float) -> Dictionary:
	var sim := w.state.sim
	var hours := maxf(w.hours(), 1.0e-9)
	var sink := 0.0
	var sunk := sim.econ.sink_units()
	for k: Variant in sunk:
		sink += sunk[k] as float
	var made := 0.0
	var led := sim.econ.ledger()
	for it: Variant in led:
		made += (led[it] as Dictionary)["made"] as float
	var x1 := 0
	var x2 := 0
	var x3 := 0
	for d_v: Variant in days:
		var p := (d_v as Dictionary)["pass"] as Dictionary
		x1 += 1 if (p["X1"] as bool) else 0
		x2 += 1 if (p["X2"] as bool) else 0
		x3 += 1 if (p["X3"] as bool) else 0
	var ratio_out := {}
	for f: Variant in _ratio:
		var mm := _ratio[f] as Array
		ratio_out[f] = {"min": mm[0], "max": mm[1], "cap_over_start": (_cap[f] as float) / (_start[f] as float)}
	var rec := {
		"schema": SCHEMA, "hours": w.hours(), "faction_hash": "%016x" % sim.fingerprint(),
		"conservation_error": cons, "sink_units": sink, "production_units": made, "sink_share": sink / made if made > 0.0 else 0.0,
		"band_pct": _pct(float(_band_in), float(_band_n)), "band_cap_pct": _pct(float(_band_cap_in), float(_band_n)),
		"dominance_pct": _pct(float(_dom), float(_n)),
		"dead_longest_h": float(_dead_max) * SAMPLE_S / 3600.0,
		"first_flip_h": null if _first_flip_h < 0.0 else _first_flip_h, "flips": _flips, "flips_per_h": float(_flips) / hours,
		"owned_total_pct": _pct(float(_owned_last), float(_owned_first)),
		"resources_out_of_range": _out_range, "resources_stuck_max_h": float(_stuck_max) * SAMPLE_S / 3600.0,
		"raids": _raids, "raids_per_h": float(_raids) / hours,
		"pirate_systems": {"start": _pir_first, "min": _pir_min, "max": _pir_max, "last": _pir_last,
			"mean": float(_pir_sum) / float(maxi(_n, 1))},
		"days": days.size(), "x1_days": x1, "x2_days": x2, "x3_days": x3, "spiral": spiral, "samples": _n, "power_ratio": ratio_out,
		"build": sim.build_diag.duplicate(true), "territory": _territory(sim)}
	rec["pass"] = judge(rec)
	return rec


## The `territory` block: what moved owned_total_pct and who was the weakest in A4. Read-only (nothing here touches the sim or a rng).
## owned_total_pct is 100 x (1 + expansions / start_owned): pirate systems never change hands and a conquest leaves the total alone.
func _territory(sim: FactionSim) -> Dictionary:
	var fs := {}
	var start_sum := 0
	var end_sum := 0
	var exp_sum := 0
	var conq_sum := 0
	for f in _terr:
		var held := sim.owned_ids(f).size()
		fs[f] = {"start_owned": _start_owned[f], "end_owned": held, "expansions": _exp[f], "conquests": _conq[f],
			"peace_share": float(_peace_n[f] as int) / float(maxi(_n, 1))}
		start_sum += _start_owned[f] as int
		end_sum += held
		exp_sum += _exp[f] as int
		conq_sum += _conq[f] as int
	return {"start_owned": start_sum, "end_owned": end_sum, "expansions": exp_sum, "conquests": conq_sum, "factions": fs,
		"dominance_weakest": _dom_weak.duplicate()}


## The A flags of one record (see the constants). `A8_seed` means no spiral and X2 on every day; it is only a part of A8 (X1 and X3 are
## judged over all seed-days of an arm and the verdict `A8` is made in `arm_block`); the sink share of A1 is judged there too, for the control arm only.
static func judge(rec: Dictionary) -> Dictionary:
	var first: Variant = rec.get("first_flip_h")
	var out := {}
	out["A1"] = _f(rec["conservation_error"]) <= CONS_MAX
	out["A3"] = _f(rec["band_cap_pct"]) >= BAND_MIN_PCT
	out["A4"] = _f(rec["dominance_pct"]) <= DOM_MAX_PCT
	out["A5"] = _f(rec["dead_longest_h"]) <= DEAD_MAX_H
	var flips_h := _f(rec["flips_per_h"])
	var owned := _f(rec["owned_total_pct"])
	out["A6"] = first != null and _f(first) <= FIRST_FLIP_MAX_H and flips_h >= FLIPS_LO and flips_h <= FLIPS_HI \
		and owned >= OWNED_LO and owned <= OWNED_HI and int(_f(rec["resources_out_of_range"])) == 0 \
		and _f(rec["resources_stuck_max_h"]) <= STUCK_MAX_H
	var raids_h := _f(rec["raids_per_h"])
	out["A7"] = raids_h >= RAIDS_LO and raids_h <= RAIDS_HI
	out["A8_seed"] = not (rec["spiral"] as bool) and int(_f(rec["x2_days"])) == int(_f(rec["days"])) and int(_f(rec["days"])) > 0
	return out


static func _f(v: Variant) -> float:
	if v is float:
		return v as float
	if v is int:
		return float(v as int)
	return NAN


# --- the nightly summary ---------------------------------------------------------------------------------

## Numbers of a per-seed row of the summary taken from one run JSON (`soak` block plus hashes); null for a failed run.
static func seed_row(js: Dictionary) -> Dictionary:
	var row := {"status": js.get("status", "missing")}
	if str(js.get("status", "")) != "ok" or not (js.get("soak") is Dictionary):
		row["error"] = str(js.get("error", "no run JSON"))
		return row
	var s := js["soak"] as Dictionary
	row["econ_hash"] = js.get("econ_hash", "")
	row["faction_hash"] = s.get("faction_hash", "")
	row["wall_s"] = (js.get("perf", {}) as Dictionary).get("wall_s", 0.0)
	for k: String in ["conservation_error", "sink_units", "production_units", "sink_share", "band_pct", "band_cap_pct", "dominance_pct",
			"dead_longest_h", "first_flip_h", "flips", "flips_per_h", "owned_total_pct", "resources_out_of_range", "resources_stuck_max_h",
			"raids", "raids_per_h", "pirate_systems", "days", "x1_days", "x2_days", "x3_days", "spiral", "power_ratio", "territory"]:
		row[k] = s.get(k)
	row["pass"] = judge(row)  # from the numbers, never the flags stored in the run JSON (a run JSON of an older judge would carry stale ones)
	row["survived_days"] = js.get("survived_days")
	row["violations"] = (js.get("violations", []) as Array).size()
	return row


static func _median(vals: Array) -> Variant:
	var v: Array = []
	for x: Variant in vals:
		if x != null and not is_nan(_f(x)):
			v.append(_f(x))
	if v.is_empty():
		return null
	v.sort()
	var m := v.size() / 2
	return v[m] if v.size() % 2 == 1 else 0.5 * ((v[m - 1] as float) + (v[m] as float))


## One arm: per-seed rows, pass counts per A, X1/X3 seed-day shares, medians of the headline numbers.
static func arm_block(runs: Dictionary, control: bool) -> Dictionary:
	var seeds_out := {}
	var ids: Array = runs.keys()
	ids.sort()
	var pass_n := {}
	for a in A_IDS:
		pass_n[a] = 0
	var ok_n := 0
	var days_n := 0
	var x1 := 0
	var x2 := 0
	var x3 := 0
	var col := {"raids_per_h": [], "flips_per_h": [], "band_cap_pct": [], "band_pct": [], "dominance_pct": [], "sink_share": [],
		"first_flip_h": []}
	for sd: Variant in ids:
		var row := seed_row(runs[sd] as Dictionary)
		seeds_out[str(int(_f(sd)))] = row
		if str(row["status"]) != "ok":
			continue
		ok_n += 1
		var flags := (row["pass"] as Dictionary).duplicate()
		if control and _f(row["sink_share"]) > SINK_SHARE_MAX:
			flags["A1"] = false
		row["pass"] = flags
		for a in A_IDS:
			pass_n[a] = (pass_n[a] as int) + (1 if (flags.get(a, false) as bool) else 0)
		days_n += int(_f(row["days"]))
		x1 += int(_f(row["x1_days"]))
		x2 += int(_f(row["x2_days"]))
		x3 += int(_f(row["x3_days"]))
		for k: String in col:
			(col[k] as Array).append(row.get(k))
	var med := {}
	for k: String in col:
		med[k] = _median(col[k] as Array)
	var n := ids.size()
	var green := {}
	for a in A_IDS:
		green[a] = n > 0 and (pass_n[a] as int) == n
	var x13 := float(x1 + x3) / float(2 * days_n) if days_n > 0 else NAN
	var x1_ok := days_n > 0 and float(x1) / float(days_n) >= XDAY_MIN
	var x3_ok := days_n > 0 and float(x3) / float(days_n) >= XDAY_MIN
	var x2_ok := days_n > 0 and x2 == days_n
	# The plan's A8: X1 and X3 on >= 50/56 seed-days, X2 on all, no spiral. Green only when every seed passes `A8_seed` AND all three X hold.
	green["A8"] = (green["A8_seed"] as bool) and x1_ok and x2_ok and x3_ok
	return {"seeds": seeds_out, "runs": n, "runs_ok": ok_n, "pass_seeds": pass_n, "green": green,
		"seed_days": days_n, "x1_days": x1, "x2_days": x2, "x3_days": x3,
		"x1_ok": x1_ok, "x3_ok": x3_ok,
		"x2_ok": x2_ok, "x13_share": null if is_nan(x13) else x13, "median": med}


## The summary of one night. `arms`: arm name -> {seed -> run JSON}; `control`: the control arm's name; `meta`: commit, branch, date,
## wall, load, lock, knobs_on ... as `tools/soak_a.py` gathers them; `det`: the rerun record; `prev`: the summary of the night
## before (empty on the first night).
static func night_summary(arms: Dictionary, control: String, meta: Dictionary, det: Dictionary, prev: Dictionary) -> Dictionary:
	var out_arms := {}
	var names: Array = arms.keys()
	names.sort()
	var runs := 0
	var ok := 0
	for name: Variant in names:
		var block := arm_block(arms[name] as Dictionary, str(name) == control)
		out_arms[str(name)] = block
		runs += block["runs"] as int
		ok += block["runs_ok"] as int
	var s := {"schema": SCHEMA, "kind": "soak-a", "status": "ok" if runs > 0 and ok == runs else "failed", "meta": meta,
		"control": control, "determinism": det, "arms": out_arms, "runs": runs, "runs_ok": ok}
	s["headline"] = headline(out_arms, control, det)
	s["diff"] = diff(s, prev)
	return s


## The control arm's A flags at a glance, and whether every arm is free of failed runs.
static func headline(arms: Dictionary, control: String, det: Dictionary) -> Dictionary:
	var out := {"control_green": {}, "control_pass_seeds": {}, "A2_rerun_same": det.get("same")}
	if arms.has(control):
		var b := arms[control] as Dictionary
		out["control_green"] = b["green"]
		out["control_pass_seeds"] = b["pass_seeds"]
		out["control_x1_ok"] = b["x1_ok"]
		out["control_x2_ok"] = b["x2_ok"]
		out["control_x3_ok"] = b["x3_ok"]
		out["control_runs"] = b["runs"]
	return out


## A night that did not run: the lock was held, or nothing could be built. Still one JSON, so the log has no silent gap.
static func skipped_summary(reason: String, meta: Dictionary, prev: Dictionary) -> Dictionary:
	var s := {"schema": SCHEMA, "kind": "soak-a", "status": "skipped", "reason": reason, "meta": meta, "runs": 0, "runs_ok": 0,
		"arms": {}, "determinism": {}, "headline": {}}
	s["diff"] = {"against": str((prev.get("meta", {}) as Dictionary).get("date", "")) if not prev.is_empty() else ""}
	return s


## Night against night before: commit change, hash changes (a changed hash on the same commit is a determinism break), flags that
## turned, and the control arm's medians.
static func diff(now: Dictionary, prev: Dictionary) -> Dictionary:
	if prev.is_empty() or str(prev.get("status", "")) == "skipped" or not (prev.get("arms") is Dictionary):
		return {"against": "" if prev.is_empty() else str((prev.get("meta", {}) as Dictionary).get("date", "")), "first_night": prev.is_empty()}
	var pm := prev.get("meta", {}) as Dictionary
	var nm := now["meta"] as Dictionary
	var same_commit := str(pm.get("commit", "a")) == str(nm.get("commit", "b")) and str(pm.get("knobs_on", [])) == str(nm.get("knobs_on", []))
	var hash_changes: Array = []
	var flag_changes: Array = []
	for arm: Variant in now["arms"] as Dictionary:
		var pa := (prev["arms"] as Dictionary).get(arm, {}) as Dictionary
		if pa.is_empty():
			continue
		var seeds := ((now["arms"] as Dictionary)[arm] as Dictionary)["seeds"] as Dictionary
		var pseeds := pa.get("seeds", {}) as Dictionary
		for sd: Variant in seeds:
			var row := seeds[sd] as Dictionary
			var prow := pseeds.get(sd, {}) as Dictionary
			if str(row.get("status", "")) != "ok" or str(prow.get("status", "")) != "ok":
				continue
			for hk: String in ["econ_hash", "faction_hash"]:
				if str(row.get(hk, "")) != str(prow.get(hk, "")):
					hash_changes.append("%s/seed%s %s" % [arm, sd, hk])
			var f := row["pass"] as Dictionary
			var pf := prow.get("pass", {}) as Dictionary
			for a in A_IDS:
				if pf.has(a) and (f.get(a, false) as bool) != (pf[a] as bool):
					flag_changes.append({"arm": arm, "seed": int(str(sd)), "a": a, "from": pf[a], "to": f.get(a, false)})
	var med := {}
	var nc := (now["arms"] as Dictionary).get(str(now.get("control", "")), {}) as Dictionary
	var pc := (prev["arms"] as Dictionary).get(str(now.get("control", "")), {}) as Dictionary
	if not nc.is_empty() and not pc.is_empty():
		for k: Variant in nc["median"] as Dictionary:
			med[str(k)] = {"prev": (pc.get("median", {}) as Dictionary).get(k), "now": (nc["median"] as Dictionary)[k]}
	return {"against": str(pm.get("date", "")), "first_night": false, "same_commit": same_commit, "prev_commit": str(pm.get("commit", "")),
		"hash_changes": hash_changes.size(), "hash_changes_sample": hash_changes.slice(0, 20),
		"nondeterminism": same_commit and not hash_changes.is_empty(),
		"flag_changes": flag_changes.size(), "flag_changes_sample": flag_changes.slice(0, 40), "control_median": med}
