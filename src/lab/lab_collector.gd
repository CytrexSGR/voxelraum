class_name LabCollector
extends RefCounted
## The one metrics collector of the economy lab (docs/plan-sandbox.md, Decision C.3/C.4). `LabWorld` calls `on_econ` after every
## econ tick. It (a) observes every (site, needed item) pair every 60 s with the bench's own pure functions
## (`EconWindows.observe`, `pair_metrics`, `item_ratios`, `conservation_error`), so the X numbers mean what they mean in
## `bench_economy`; (b) samples one wide row every `sample_s` of game time (the CSV); (c) folds the observations into the
## derived windows per game day. Node-free, no randomness (MP5), no static state (MP8). Wall-clock numbers (`tick_ms`,
## `econ_ms`) are kept for the run JSON `perf` block only.
##
## Units of the day windows follow the run JSON example: X1_share, X2_band, X3_min, X3_max and X8_lost_share are fractions
## (the bench prints percent), X1_longest_h is hours, X3_pi and spread_med are plain numbers.

const OBS_S := 60.0
const SLOW_S := 600.0
const HOUR_S := 3600.0
const DAY_S := 86400.0
## X3 and the production index count from hour 2, as the bench (`EconWindows.run`).
const X3_FROM_S := 7200.0
const MAX_VIOLATIONS := 24
## A day with fewer dispatched shipments has no X8.
const MIN_DISPATCHED_X8 := 20
## Green day thresholds (plan C.3).
const X1_MAX := 0.30
const X1_LONGEST_MAX_H := 2.0
const X2_MIN := 0.85
const X3_LO := 0.95
const X3_HI := 1.05
const PI_MIN := 0.95
const X8_LO := 0.02
const X8_HI := 0.08

const GALAXY_COLS: Array[String] = ["t_h", "short_sites", "short_share", "crew_lt1_sites", "pi_median", "pi_mean", "pi_min", "flight",
	"dispatched_h", "lost_units_h", "lost_share_day", "made_value_h", "full_lines", "spread_best"]
const ITEM_COLS: Array[String] = ["stock_ratio", "low_share", "made_h", "used_h", "lost_h", "price_med", "price_min", "price_max", "full_lines"]
const FAC_COLS: Array[String] = ["sites", "short_sites", "pi_mean", "lost_units_h", "lost_count_h", "power_ratio", "resources", "systems"]
const X_KEYS: Array[String] = ["X1_share", "X1_longest_h", "X2_band", "X3_min", "X3_max", "X3_pi", "X8_lost_share", "spread_med"]

## Wall-clock timings the world appends (ms per `advance` and per econ tick); not part of any hash.
var tick_ms := PackedFloat64Array()
var econ_ms := PackedFloat64Array()
## Largest `JSON.stringify(econ.to_dict())` length seen (hourly), bytes.
var json_bytes := 0
## item -> {"from>to": units dispatched so far} (the raid_route event reads the busiest of an item).
var route_units: Dictionary = {}
## cause -> [count, units] of every loss so far.
var loss_by_cause: Dictionary = {}
## Cap violations (a site above its cap at an observation), at most `MAX_VIOLATIONS`.
var violations: Array[String] = []

var _tick_s := 10.0
var _sample_s := 600.0
var _obs_every := 6
var _slow_every := 60
var _sample_every := 60
var _short_frac := 0.1
var _items: Array[String] = []
var _facs: Array[String] = []
var _events: Array[Dictionary] = []
var _cols := PackedStringArray()
var _data: Dictionary = {}
var _start_stock: Dictionary = {}
var _owner_of: Dictionary = {}
var _led_sample: Dictionary = {}
var _t_sample := 0.0
var _lost_f_units: Dictionary = {}
var _lost_f_count: Dictionary = {}
var _lost_units := 0.0
var _disp_n := 0
var _obs_n := 0
var _full_now: Dictionary = {}
var _line_items: Dictionary = {}
var _lines: Dictionary = {}
var _day: Dictionary = {}
var _days_done: Array[Dictionary] = []
var _prev_led: Dictionary = {}
var _spreads: Dictionary = {}
var _hours_seen := 0.0
## (site * 16 + item index) of every shelf a `player_sell` actor fills: stock above the cap there is the actor's, not a violation.
var _exempt: Dictionary = {}
## Until this econ time a shelf found above its cap is not a violation but "relief" (set by `LabWorld.set_knob` after a cap change:
## shipments dispatched under the old cap still arrive); a relief shelf stays exempt until it is back under its cap.
var cap_grace_until_s := -1.0
var _relief: Dictionary = {}
## Soak layer A numbers (docs/plan-sandbox-track.md A1-A8): pirate raids/h, pirate systems, the cap-aware W15 band, sink volume.
var soak := LabSoak.new()


## Fixes the cadences and the column list from the world (its tick, its events, the factions of the rules).
func setup(w: LabWorld, sample_s: float) -> void:
	var tu := Tuning.g()
	_tick_s = tu.sim_tick_s
	_sample_s = sample_s
	_short_frac = tu.econ_short_frac
	_obs_every = maxi(1, roundi(OBS_S / _tick_s))
	_slow_every = maxi(1, roundi(SLOW_S / _tick_s))
	_sample_every = maxi(1, roundi(sample_s / _tick_s))
	_items = Economy.ITEMS.duplicate()
	_facs = []
	for d in Factions.all():
		if not d.hostile:
			_facs.append(d.id)
	_facs.sort()
	_facs.append("indep")
	_events = []
	for ev_v: Variant in w.scenario.get("events", []) as Array:
		var ev := ev_v as Dictionary
		var at_s := _num(ev.get("at_h", 0.0)) * HOUR_S
		var until_s := _num(ev["until_h"]) * HOUR_S if ev.has("until_h") else INF
		_events.append({"id": str(ev["id"]), "at_s": at_s, "until_s": until_s, "type": str(ev.get("type", "")),
			"at_h": _num(ev.get("at_h", 0.0)), "until_h": _num(ev["until_h"]) if ev.has("until_h") else INF})
	_exempt = {}
	for a in w.actors:
		if a is LabSellActor:
			var sa := a as LabSellActor
			var site := Market.site_of(w.state, sa.entry)
			if site != null and sa.units_h > 0.0:
				_exempt[site.sid * 16 + Economy.ITEMS.find(sa.item)] = true
	_cols = PackedStringArray(GALAXY_COLS)
	for it in _items:
		for c in ITEM_COLS:
			_cols.append("item.%s.%s" % [it, c])
	for f in _facs:
		for c in FAC_COLS:
			_cols.append("fac.%s.%s" % [f, c])
	for ev in _events:
		_cols.append("ev.%s.active" % (ev["id"] as String))
	_data = {}
	for c in _cols:
		_data[c] = PackedFloat32Array()
	var e := w.state.sim.econ
	_start_stock = _stock_sum(e)
	_led_sample = e.ledger()
	_prev_led = _led_sample
	_t_sample = 0.0
	_reset_interval()
	_day = _new_day(0, {})
	_lines = {}
	_scope_reset("all")
	for ev in _events:
		_scope_reset(ev["id"] as String)
	soak = LabSoak.new()
	soak.setup(w)


func columns() -> PackedStringArray:
	return _cols


func series(col: String) -> PackedFloat32Array:
	return _data.get(col, PackedFloat32Array()) as PackedFloat32Array


## Number of rows sampled so far.
func rows() -> int:
	return series("t_h").size()


# --- the per-tick hook ----------------------------------------------------------------------------------------

## Called by `LabWorld` after every `sim.advance` with the happenings of that tick (the faction side of the soak numbers).
func on_sim(w: LabWorld, happenings: Array[Dictionary]) -> void:
	soak.on_tick(w, happenings)


## Called by `LabWorld` after the econ tick of the sim tick at `now` with the tick's result.
func on_econ(w: LabWorld, now: float, res: Dictionary) -> void:
	var e := w.state.sim.econ
	var k := roundi(now / _tick_s)
	var econ_now := now + 0.5 * _tick_s
	_hours_seen = econ_now / HOUR_S
	for s in e.shipments:
		var sid_ := s["id"] as int
		if not _owner_of.has(sid_):
			_owner_of[sid_] = s["owner"] as String
			_disp_n += 1
			_day["disp"] = (_day["disp"] as int) + 1
			var it := s["item"] as String
			var by_route := route_units.get(it, {}) as Dictionary
			var rk := "%d>%d" % [s["from_sid"] as int, s["to_sid"] as int]
			by_route[rk] = (by_route.get(rk, 0.0) as float) + (s["units"] as float)
			route_units[it] = by_route
	for l: Dictionary in res.get("losses", []) as Array:
		var cause := l["cause"] as String
		var units := l["units"] as float
		var lc := loss_by_cause.get(cause, [0, 0.0]) as Array
		lc[0] = (lc[0] as int) + 1
		lc[1] = (lc[1] as float) + units
		loss_by_cause[cause] = lc
		_lost_units += units
		_day["lost_n"] = (_day["lost_n"] as int) + 1
		var fk := _fac_key(_owner_of.get(l["id"] as int, "") as String)
		if fk != "":
			_lost_f_units[fk] = (_lost_f_units.get(fk, 0.0) as float) + units
			_lost_f_count[fk] = (_lost_f_count.get(fk, 0) as int) + 1
	if k % _obs_every == 0:
		_observe(w, econ_now)
		_prune_owners(e)
	if k % _slow_every == 0:
		_slow(w, econ_now)
	if k % _sample_every == 0:
		sample(w)


func _prune_owners(e: EconSim) -> void:
	var live := {}
	for s in e.shipments:
		live[s["id"] as int] = true
	for id: Variant in _owner_of.keys():
		if not live.has(id):
			_owner_of.erase(id)


func _fac_key(owner_id: String) -> String:
	if owner_id == "":
		return "indep"
	if _facs.has(owner_id):
		return owner_id
	var d := Factions.get_def(owner_id)
	if d != null and d.hostile:
		return ""
	return "indep"


## One observation (every 60 s): the bench's (site, item) pairs, X3 nominal/full units, at-cap lines.
func _observe(w: LabWorld, econ_now: float) -> void:
	var sim := w.state.sim
	var e := sim.econ
	_obs_n += 1
	# The day of the observation by its sim tick `now` (ceil - 1, as `sample`): the observation at exactly 24 h ends day 1, it
	# does not open a ghost day 2 (the econ tick runs half a tick after `now`).
	var day_idx := maxi(ceili((econ_now - 0.5 * _tick_s) / DAY_S) - 1, 0)
	if day_idx != (_day["idx"] as int):
		_days_done.append(_finalize(_day, _prev_led))
		_day = _new_day(day_idx, _prev_led)
	var led := e.ledger()
	var pairs := _day["pairs"] as Dictionary
	var after_x3 := day_idx > 0 or econ_now >= X3_FROM_S
	if after_x3 and not (_day["base_set"] as bool):
		_day["base"] = led
		_day["base_set"] = true
	var nominal := _day["nominal"] as Dictionary
	var full := _day["full"] as Dictionary
	for it in _items:
		_full_now[it] = 0
	var capped_now := {}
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
			EconWindows.observe(pairs, sid * 16 + Economy.ITEMS.find(it), stock, tgt, needed, blocked, _short_frac)
			var pkey := sid * 16 + Economy.ITEMS.find(it)
			var over_cap := stock > (d.caps[it] as float) + 1.0e-6
			if not over_cap:
				_relief.erase(pkey)
			elif econ_now < cap_grace_until_s:
				_relief[pkey] = true
			if over_cap and _obs_n % 5 == 0 and not _exempt.has(pkey) and not _relief.has(pkey):
				_violate("t=%.0f site %d holds %.2f of %s above its cap %.2f" % [econ_now, sid, stock, it, d.caps[it] as float])
		var cw := e.crew(sid) if after_x3 else 0.0
		for j in d.lines.size():
			var l := d.lines[j] as Dictionary
			var it2 := l["item"] as String
			_line_items[it2] = true
			var at_cap := (st[it2] as float) >= (d.caps[it2] as float) - 1.0e-6
			if after_x3:
				var rate := (l["rate_h"] as float) * hp * OBS_S / HOUR_S
				nominal[it2] = (nominal[it2] as float) + rate
				if at_cap:
					full[it2] = (full[it2] as float) + rate * cw
			if at_cap:
				_full_now[it2] = (_full_now[it2] as int) + 1
				capped_now[sid * 64 + j] = it2
	_track_lines(econ_now, capped_now)
	_prev_led = led


func _track_lines(econ_now: float, capped: Dictionary) -> void:
	var scopes: Array[String] = ["all"]
	for ev in _events:
		var on := econ_now >= (ev["at_s"] as float) and econ_now < (ev["until_s"] as float)
		if on:
			scopes.append(ev["id"] as String)
		else:
			_scope_reset(ev["id"] as String)
	for sc in scopes:
		var s := _lines[sc] as Dictionary
		var runs := s["runs"] as Dictionary
		var longest := s["longest"] as Dictionary
		var line_obs := s["line_obs"] as Dictionary
		for key: Variant in runs.keys():
			if not capped.has(key):
				runs.erase(key)
		for key: Variant in capped:
			var it := capped[key] as String
			var n := (runs.get(key, 0) as int) + 1
			runs[key] = n
			longest[it] = maxi(longest.get(it, 0) as int, n)
			line_obs[it] = (line_obs.get(it, 0) as int) + 1


func _scope_reset(scope: String) -> void:
	var old := _lines.get(scope, {}) as Dictionary
	_lines[scope] = {"runs": {}, "longest": old.get("longest", {}), "line_obs": old.get("line_obs", {})}


## The slow sample (every 600 s): production index for X3, and the economy's JSON size (hourly).
func _slow(w: LabWorld, econ_now: float) -> void:
	var e := w.state.sim.econ
	if econ_now >= X3_FROM_S:
		var sum := 0.0
		for sid: int in e.sites:
			sum += e.production_index(sid)
		_day["pi_sum"] = (_day["pi_sum"] as float) + sum / float(maxi(e.sites.size(), 1))
		_day["pi_n"] = (_day["pi_n"] as int) + 1
	if roundi(econ_now / SLOW_S) % 6 == 0 or json_bytes == 0:
		json_bytes = maxi(json_bytes, JSON.stringify(e.to_dict()).length())


func _violate(text: String) -> void:
	if violations.size() < MAX_VIOLATIONS:
		violations.append(text)


# --- the row -----------------------------------------------------------------------------------------------

func _reset_interval() -> void:
	_lost_f_units = {}
	_lost_f_count = {}
	_lost_units = 0.0
	_disp_n = 0


## Appends one row of `columns()`: states at this instant, `*_h` columns as the change since the last row per hour.
func sample(w: LabWorld) -> void:
	var sim := w.state.sim
	var e := sim.econ
	var now := w.t
	var dt_h := maxf(now - _t_sample, 1.0e-9) / HOUR_S
	var led := e.ledger()
	var row := {}
	var pis := PackedFloat64Array()
	var short_sites := 0
	var crew_lt1 := 0
	var item_stock := {}
	var item_target := {}
	var item_low := {}
	var item_n := {}
	var prices := {}
	for it in _items:
		item_stock[it] = 0.0
		item_target[it] = 0.0
		item_low[it] = 0
		item_n[it] = 0
		prices[it] = [] as Array
	var fac_sites := {}
	var fac_short := {}
	var fac_pi := {}
	for f in _facs:
		fac_sites[f] = 0
		fac_short[f] = 0
		fac_pi[f] = 0.0
	for sid: int in e.sites:
		var d := e.sites[sid] as EconSiteDef
		var pi := e.production_index(sid)
		pis.append(pi)
		var shorts := e.short_items(sid).size()
		if shorts > 0:
			short_sites += 1
		if e.crew(sid) < 1.0:
			crew_lt1 += 1
		var fk := _fac_key(d.owner)
		if fk != "":
			fac_sites[fk] = (fac_sites[fk] as int) + 1
			fac_pi[fk] = (fac_pi[fk] as float) + pi
			if shorts > 0:
				fac_short[fk] = (fac_short[fk] as int) + 1
		for it: String in d.targets:
			var tgt := d.targets[it] as float
			var stock := e.stock(sid, it)
			item_stock[it] = (item_stock[it] as float) + stock
			item_target[it] = (item_target[it] as float) + tgt
			item_n[it] = (item_n[it] as int) + 1
			if stock < 0.1 * tgt:
				item_low[it] = (item_low[it] as int) + 1
			(prices[it] as Array).append(e.site_price(sid, it) / (Economy.BASE_PRICE.get(it, 1.0) as float))
	var n_sites := float(maxi(e.sites.size(), 1))
	var pi_list: Array = Array(pis)
	var spread := 1.0
	var made_value := 0.0
	for it in _items:
		var p := prices[it] as Array
		var pmin := 0.0
		var pmax := 0.0
		var pmed := 0.0
		if not p.is_empty():
			var ps := p.duplicate()
			ps.sort()
			pmin = ps[0] as float
			pmax = ps[ps.size() - 1] as float
			pmed = EconWindows.median(ps)
			if pmin > 0.0:
				spread = maxf(spread, pmax / pmin)
		var tg := item_target[it] as float
		var l1 := led[it] as Dictionary
		var l0 := _led_sample[it] as Dictionary
		var made_d := (l1["made"] as float) - (l0["made"] as float)
		made_value += made_d * (Economy.BASE_PRICE.get(it, 0.0) as float)
		row["item.%s.stock_ratio" % it] = (item_stock[it] as float) / tg if tg > 0.0 else 0.0
		row["item.%s.low_share" % it] = float(item_low[it] as int) / float(item_n[it] as int) if (item_n[it] as int) > 0 else 0.0
		row["item.%s.made_h" % it] = made_d / dt_h
		row["item.%s.used_h" % it] = ((l1["used"] as float) - (l0["used"] as float)) / dt_h
		row["item.%s.lost_h" % it] = ((l1["lost"] as float) - (l0["lost"] as float)) / dt_h
		row["item.%s.price_med" % it] = pmed
		row["item.%s.price_min" % it] = pmin
		row["item.%s.price_max" % it] = pmax
		row["item.%s.full_lines" % it] = float(_full_now.get(it, 0) as int)
	var full_total := 0.0
	for it in _items:
		full_total += float(_full_now.get(it, 0) as int)
	var day_i := maxi(ceili(now / DAY_S) - 1, 0)
	var sp := _spreads.get(day_i, []) as Array
	sp.append(spread)
	_spreads[day_i] = sp
	var disp_day := _day["disp"] as int
	row["t_h"] = now / HOUR_S
	row["short_sites"] = float(short_sites)
	row["short_share"] = float(short_sites) / n_sites
	row["crew_lt1_sites"] = float(crew_lt1)
	row["pi_median"] = EconWindows.median(pi_list) if not pi_list.is_empty() else 0.0
	var pi_sum := 0.0
	var pi_min := 1.0
	for v in pis:
		pi_sum += v
		pi_min = minf(pi_min, v)
	row["pi_mean"] = pi_sum / n_sites
	row["pi_min"] = pi_min
	row["flight"] = float(e.shipments.size())
	row["dispatched_h"] = float(_disp_n) / dt_h
	row["lost_units_h"] = _lost_units / dt_h
	row["lost_share_day"] = float(_day["lost_n"] as int) / float(disp_day) if disp_day > 0 else 0.0
	row["made_value_h"] = made_value / dt_h
	row["full_lines"] = full_total
	row["spread_best"] = spread
	for f in _facs:
		var ns := fac_sites[f] as int
		row["fac.%s.sites" % f] = float(ns)
		row["fac.%s.short_sites" % f] = float(fac_short[f] as int)
		row["fac.%s.pi_mean" % f] = (fac_pi[f] as float) / float(ns) if ns > 0 else 0.0
		row["fac.%s.lost_units_h" % f] = (_lost_f_units.get(f, 0.0) as float) / dt_h
		row["fac.%s.lost_count_h" % f] = float(_lost_f_count.get(f, 0) as int) / dt_h
		var st: FactionState = sim.factions.get(f)
		row["fac.%s.power_ratio" % f] = st.power() / st.start_power if st != null and st.start_power > 0.0 else 0.0
		row["fac.%s.resources" % f] = st.resources if st != null else 0.0
		row["fac.%s.systems" % f] = float(sim.owned_ids(f).size()) if st != null else 0.0
	for ev in _events:
		row["ev.%s.active" % (ev["id"] as String)] = 1.0 if w.is_active(ev["id"] as String) else 0.0
	for c in _cols:
		var col := _data[c] as PackedFloat32Array
		col.append(float(row.get(c, 0.0) as float))
		_data[c] = col
	_led_sample = led
	_t_sample = now
	_reset_interval()


# --- day windows --------------------------------------------------------------------------------------------

func _new_day(idx: int, base: Dictionary) -> Dictionary:
	var nominal := {}
	var full := {}
	for it in Economy.ITEMS:
		nominal[it] = 0.0
		full[it] = 0.0
	return {"idx": idx, "pairs": {}, "nominal": nominal, "full": full, "base": base, "base_set": idx > 0, "pi_sum": 0.0, "pi_n": 0,
		"disp": 0, "lost_n": 0}


## The X numbers of one day accumulator (the day ends at ledger `led_end`); floats, NAN where nothing was observed.
func _finalize(acc: Dictionary, led_end: Dictionary) -> Dictionary:
	var pm := EconWindows.pair_metrics(acc["pairs"] as Dictionary, OBS_S)
	var made := {}
	if acc["base_set"] as bool:
		var base := acc["base"] as Dictionary
		for it: Variant in led_end:
			made[it] = ((led_end[it] as Dictionary)["made"] as float) - ((base[it] as Dictionary)["made"] as float)
	var ir := EconWindows.item_ratios(made, acc["full"] as Dictionary, acc["nominal"] as Dictionary)
	var ir_snap := ir
	if Tuning.g().econ_x3_exact and acc["base_set"] as bool:
		# ES1: the model's own room cut over the same ledger period, not the 60 s snapshot (plan-economy Decision 5).
		ir = EconWindows.item_ratios_exact(acc["base"] as Dictionary, led_end)
	var pi_n := acc["pi_n"] as int
	var disp := acc["disp"] as int
	return {"day": (acc["idx"] as int) + 1, "observed": not (acc["pairs"] as Dictionary).is_empty(), "diag": _diag(acc, ir, ir_snap),
		"x": {"X1_share": (pm["x1_share_max_pct"] as float) / 100.0, "X1_longest_h": pm["x1_longest_h"] as float,
			"X2_band": (pm["x2_band_pct"] as float) / 100.0, "X3_min": (ir["min"] as float) / 100.0,
			"X3_max": (ir["max"] as float) / 100.0, "X3_pi": (acc["pi_sum"] as float) / float(pi_n) if pi_n > 0 else NAN,
			"X8_lost_share": float(acc["lost_n"] as int) / float(disp) if disp >= MIN_DISPATCHED_X8 else NAN, "spread_med": NAN}}


## What stands behind X1 and X3 of one day (S7 diagnosis, extra keys only): X3 ratio per item, the number of needed (site, item)
## pairs above the X1 share limit per item, and the worst pair with its share.
func _diag(acc: Dictionary, ir: Dictionary, ir_snap: Dictionary) -> Dictionary:
	var over := {}
	var worst_share := -1.0
	var worst := ""
	var pairs := acc["pairs"] as Dictionary
	for k: Variant in pairs:
		var p := pairs[k] as Dictionary
		if (p["nn"] as int) <= 0:
			continue
		var share := float(p["short"] as int) / float(p["nn"] as int)
		var key := k as int
		var it: String = Economy.ITEMS[key % 16]
		if share > X1_MAX:
			over[it] = (over.get(it, 0) as int) + 1
		if share > worst_share:
			worst_share = share
			worst = "%d:%s" % [key / 16, it]
	var ratios := {}
	for it: Variant in ir["items"] as Dictionary:
		ratios[it] = snappedf((ir["items"] as Dictionary)[it] as float, 0.1)
	var out := {"x3_items_pct": ratios, "x1_over_pairs": over, "x1_worst": worst, "x1_worst_share": snappedf(worst_share, 0.001)}
	if Tuning.g().econ_x3_exact:
		var snap := {}
		for it: Variant in ir_snap["items"] as Dictionary:
			snap[it] = snappedf((ir_snap["items"] as Dictionary)[it] as float, 0.1)
		out["x3_snapshot_pct"] = snap
	return out


## The window checks of one day's `x` and whether it is green. NAN fails a check, except X8 (n/a passes).
static func judge(x: Dictionary) -> Dictionary:
	var x1s := x["X1_share"] as float
	var x1l := x["X1_longest_h"] as float
	var x2 := x["X2_band"] as float
	var x3lo := x["X3_min"] as float
	var x3hi := x["X3_max"] as float
	var x3pi := x["X3_pi"] as float
	var x8 := x["X8_lost_share"] as float
	var p := {
		"X1": not is_nan(x1s) and x1s <= X1_MAX and x1l <= X1_LONGEST_MAX_H,
		"X2": not is_nan(x2) and x2 >= X2_MIN,
		"X3": not is_nan(x3lo) and not is_nan(x3hi) and not is_nan(x3pi) and x3lo >= X3_LO and x3hi <= X3_HI and x3pi >= PI_MIN,
		"X8": is_nan(x8) or (x8 >= X8_LO and x8 <= X8_HI)}
	return {"pass": p, "green": (p["X1"] as bool) and (p["X2"] as bool) and (p["X3"] as bool) and (p["X8"] as bool)}


## One entry per game day seen (the last may be partial): {"day", "x": {...}, "pass": {...}, "green"}; NAN stays NAN here.
func day_windows() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var all: Array[Dictionary] = _days_done.duplicate()
	all.append(_finalize(_day, _prev_led))
	for d in all:
		if not (d["observed"] as bool):
			continue
		var x := (d["x"] as Dictionary).duplicate()
		var sp := _spreads.get((d["day"] as int) - 1, []) as Array
		x["spread_med"] = EconWindows.median(sp) if not sp.is_empty() else NAN
		var j := judge(x)
		out.append({"day": d["day"], "x": x, "pass": j["pass"], "green": j["green"], "diag": d["diag"]})
	return out


## Consecutive green days from day 1.
func survived_days() -> int:
	var n := 0
	for d in day_windows():
		if not (d["green"] as bool):
			break
		n += 1
	return n


## Last sample at or before hour `h`: value of `col`, NAN when none.
func _at_hour(col: String, h: float) -> float:
	var ts := series("t_h")
	var vs := series(col)
	var best := NAN
	for i in ts.size():
		if ts[i] <= h + 1.0e-6:
			best = vs[i]
		else:
			break
	return best


## Spiral (plan C.3): the last three day-end `short_sites` rise strictly and the last exceeds 1.5 x day 1's, or `pi_median` falls
## by more than 10 % over the last three days.
func spiral() -> bool:
	var days := day_windows().size()
	var complete := int(floorf(_hours_seen / 24.0))
	days = mini(days, complete)
	if days < 3:
		return false
	var s1 := _at_hour("short_sites", 24.0)
	var a := _at_hour("short_sites", 24.0 * float(days - 2))
	var b := _at_hour("short_sites", 24.0 * float(days - 1))
	var c := _at_hour("short_sites", 24.0 * float(days))
	if a < b and b < c and c > 1.5 * s1:
		return true
	var p0 := _at_hour("pi_median", 24.0 * float(days - 2))
	var p2 := _at_hour("pi_median", 24.0 * float(days))
	return p0 > 0.0 and (p0 - p2) / p0 > 0.1


## Recovery of one event with an end (plan C.3): hours from its end until `short_share` <= 1.2 x its pre-event 6 h mean + 0.02,
## held for 1 h; -1 = never (also when the run ends first); null for an event without an end or one that starts before hour 6.
func recovery_h() -> Dictionary:
	var out := {}
	var ts := series("t_h")
	var sh := series("short_share")
	for ev in _events:
		var at_h := ev["at_h"] as float
		var until_h := ev["until_h"] as float
		if is_inf(until_h) or at_h < 6.0:
			out[ev["id"]] = null
			continue
		var sum := 0.0
		var n := 0
		for i in ts.size():
			if ts[i] > at_h - 6.0 + 1.0e-6 and ts[i] <= at_h + 1.0e-6:
				sum += sh[i]
				n += 1
		var limit := 1.2 * (sum / float(n) if n > 0 else 0.0) + 0.02
		var found := -1.0
		for i in ts.size():
			if ts[i] < until_h - 1.0e-6:
				continue
			var held := true
			var covered := false
			for j in range(i, ts.size()):
				if ts[j] > ts[i] + 1.0 + 1.0e-6:
					break
				covered = covered or ts[j] >= ts[i] + 1.0 - 1.0e-6
				if sh[j] > limit:
					held = false
					break
			if held and covered:
				found = ts[i] - until_h
				break
		out[ev["id"]] = found
	return out


## Run JSON `lines`: per item with an NPC line, `full_longest_h` and `full_line_h` ({"all": x, "<event id>": y}).
func lines_summary() -> Dictionary:
	var out := {}
	var scopes: Array[String] = ["all"]
	for ev in _events:
		scopes.append(ev["id"] as String)
	for it in _items:
		if not _line_items.has(it):
			continue
		var longest := {}
		var line_h := {}
		for sc in scopes:
			var s := _lines.get(sc, {}) as Dictionary
			longest[sc] = float((s.get("longest", {}) as Dictionary).get(it, 0) as int) * OBS_S / HOUR_S
			line_h[sc] = float((s.get("line_obs", {}) as Dictionary).get(it, 0) as int) * OBS_S / HOUR_S
		out[it] = {"full_longest_h": longest, "full_line_h": line_h}
	return out


## Conservation error against the start stock (`EconWindows.conservation_error`).
func conservation(w: LabWorld) -> float:
	var e := w.state.sim.econ
	return EconWindows.conservation_error(_start_stock, _stock_sum(e), _flight_sum(e), e.ledger())


## The run JSON body this collector knows (the world adds status, hash, actors, conservation, meta).
func summary() -> Dictionary:
	var days: Array = []
	for d in day_windows():
		var x := {}
		for key: String in X_KEYS:
			var v := (d["x"] as Dictionary)[key] as float
			x[key] = null if is_nan(v) else v
		days.append({"day": d["day"], "x": x, "pass": d["pass"], "green": d["green"], "diag": d["diag"]})
	var finals := {}
	for c in _cols:
		if c != "t_h":
			var v := series(c)
			finals[c] = v[v.size() - 1] if v.size() > 0 else 0.0
	var te := EconWindows.sorted_copy(tick_ms)
	var ee := EconWindows.sorted_copy(econ_ms)
	var perf := {"econ_p50_ms": _num0(EconWindows.quantile(ee, 0.5)), "econ_p95_ms": _num0(EconWindows.quantile(ee, 0.95)),
		"econ_max_ms": _num0(EconWindows.quantile(ee, 1.0)), "tick_p95_ms": _num0(EconWindows.quantile(te, 0.95)),
		"json_bytes": json_bytes, "wall_s": 0.0}
	return {"days": days, "survived_days": survived_days(), "spiral": spiral(), "recovery_h": recovery_h(), "lines": lines_summary(),
		"finals": finals, "perf": perf, "violations": violations.duplicate()}


# --- CSV ------------------------------------------------------------------------------------------------------

## The sampled rows as wide CSV text: header = `columns()`, values with 6 significant digits (plan C.3 `%.6g`, plain notation).
func to_csv() -> String:
	var lines := PackedStringArray()
	lines.append(",".join(_cols))
	var n := rows()
	for i in n:
		var cells := PackedStringArray()
		for c in _cols:
			cells.append(_sig6((_data[c] as PackedFloat32Array)[i]))
		lines.append(",".join(cells))
	return "\n".join(lines) + "\n"


func write_csv(path: String) -> Error:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return FileAccess.get_open_error()
	f.store_string(to_csv())
	f.close()
	return OK


## {"columns": PackedStringArray, "data": {col: PackedFloat32Array}}; empty columns when the file cannot be read.
static func read_csv(path: String) -> Dictionary:
	var txt := FileAccess.get_file_as_string(path)
	var out := {"columns": PackedStringArray(), "data": {}}
	if txt.is_empty():
		return out
	var lines := txt.strip_edges().split("\n")
	var cols := lines[0].split(",")
	var data := {}
	for c in cols:
		data[c] = PackedFloat32Array()
	for i in range(1, lines.size()):
		var cells := lines[i].split(",")
		for j in mini(cols.size(), cells.size()):
			var col := data[cols[j]] as PackedFloat32Array
			col.append(cells[j].to_float())
			data[cols[j]] = col
	out["columns"] = cols
	out["data"] = data
	return out


# --- helpers --------------------------------------------------------------------------------------------------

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


static func _num(v: Variant) -> float:
	if v is float:
		return v as float
	if v is int:
		return float(v as int)
	return 0.0


## `v` to 6 significant digits in plain notation (no exponent: `read_csv` and spreadsheets take it as is).
static func _sig6(v: float) -> String:
	if v == 0.0 or is_nan(v) or is_inf(v):
		return String.num(v) if v != 0.0 else "0"
	var mag := floori(log(absf(v)) / log(10.0))
	var decimals := 5 - mag
	if decimals < 0:
		return String.num(snappedf(v, pow(10.0, float(-decimals))), 0)
	return String.num(v, mini(decimals, 16))


static func _num0(v: float) -> float:
	return 0.0 if is_nan(v) else v
