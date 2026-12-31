extends SceneTree
## Income plan (docs/plan-income.md, step 4): the price mapping `EconSim.stock_resp` behind `econ_price_v2`, `econ_price_premium`, `econ_price_depth`.
## (a) knob off: every held (station, item) at stock x {0, 0.1, 0.5, 1, 3, 50} x target prices exactly as the old expression, for the dock (`Market.mid_price`)
##     and the port (`EconSim.site_price`), bit for bit.
## (b) knob on: non-increasing in stock, a made item at target + load gives 1.0 (depth 0), a pure consumer at target gives min(1 + premium, 1.6), always 0.6-1.6.
## (c) knob on: selling 100 units into a consumer with a thin shelf averages well above the old clamp.
## (d) the v3 arm: `econ_hash` after 24 h of the sim plus the econ tick is the same with `econ_price_v2` on and off (prices do not feed NPC dispatch), seeds 1-3.
## Run: tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_econ_price_v2.gd

const MULTS: Array[float] = [0.0, 0.1, 0.5, 1.0, 3.0, 50.0]
const HASH_HOURS := 24.0

var _failed := 0
var _state: GameState
var _holder: Node3D
var _rep: Dictionary = {}
## Results of the cases run inside `_with_knobs` (a lambda captures plain locals by value, so it writes here).
var _res: Dictionary = {}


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
	var was_enabled := Tuning.g().econ_enabled
	Tuning.g().econ_enabled = true
	_test_defaults()
	_with_knobs(OFF, _test_off_identical)
	_test_on_shape()
	_test_hold_depth()
	_test_hash_identity()
	Tuning.g().econ_enabled = was_enabled
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


## The three knobs at their value on main (the S13 sync flipped the shipped defaults to the arm v3).
const OFF := {"econ_price_v2": false, "econ_price_premium": 0.0, "econ_price_depth": 0.0}


## S13 sync: the shipped defaults are the arm v3 (price v2, premium 0.40, depth 100), the same as the arm in data/lab/knobs.json; main ships them off.
func _test_defaults() -> void:
	var tu := Tuning.g()
	var v3 := ((LabKnobs.schema().get("arms", {}) as Dictionary).get("v3", {}) as Dictionary).get("tuning", {}) as Dictionary
	_check("the three knobs default to the arm v3 (on, 0.40, 100)", tu.econ_price_v2 and is_equal_approx(tu.econ_price_premium, 0.4) and is_equal_approx(tu.econ_price_depth, 100.0)
			and v3.get("econ_price_v2") == true and is_equal_approx(v3.get("econ_price_premium", 0.0) as float, tu.econ_price_premium)
			and is_equal_approx(v3.get("econ_price_depth", 0.0) as float, tu.econ_price_depth))


func _with_knobs(knobs: Dictionary, fn: Callable) -> void:
	var snap := LabKnobs.resolved()
	var r := LabKnobs.apply({"tuning": knobs})
	assert(not r.has("error"), str(r))
	fn.call()
	LabKnobs.restore(snap)


func _boot(seed_v: int) -> void:
	_state = GameState.new_game(seed_v)
	_state.credits = 100000
	_state.world_time = 0.0
	_rep.clear()
	for d in Factions.all():
		if not d.hostile:
			_rep[d.id] = _state.rep(d.id)


## Every (entry, info, item, site) a held row of the world has.
func _held_rows() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for info in _state.galaxy.systems:
		for e in SystemContent.describe(info, _state.galaxy).stations:
			var site := Market.site_of(_state, e)
			if site == null:
				continue
			for item in Market.trades(e, _state):
				if site.targets.has(item) and not Tuning.g().econ_legacy_price_items.has(item):
					out.append({"entry": e, "info": info, "item": item, "site": site})
	return out


func _set_stock(site: EconSiteDef, item: String, units: float) -> void:
	((_state.sim.econ.site_state[site.sid] as Dictionary)["stock"] as Dictionary)[item] = units


# --- (a) ---------------------------------------------------------------------------------------------------

func _test_off_identical() -> void:
	_boot(7)
	var n := 0
	var bad := 0
	var worst := ""
	var tu := Tuning.g()
	_check("the three knobs are off in this case", not tu.econ_price_v2 and tu.econ_price_premium == 0.0 and tu.econ_price_depth == 0.0)
	for row in _held_rows():
		var site := row["site"] as EconSiteDef
		var item := row["item"] as String
		var e := row["entry"] as Dictionary
		var info := row["info"] as SystemInfo
		var target := site.targets[item] as float
		var base := Economy.BASE_PRICE.get(item, 0.0) as float
		for m in MULTS:
			_set_stock(site, item, target * m)
			var old_resp := clampf(sqrt(target / maxf(target * m, 1.0)), 0.6, 1.6)
			var site_old := base * old_resp
			var site_new := _state.sim.econ.site_price(site.sid, item)
			var ring_f := 1.0 + 0.15 * maxf(0.0, float((Economy.ORE_RING.get(item, 0) as int) - info.ring))
			var mid_old := base * ring_f * old_resp
			if info.type == SystemInfo.Type.MINING_BELT and Market._ORES.has(item):
				mid_old *= 0.85
			if Market.shortage(_state, e) == item:
				mid_old *= Market.SHORTAGE_FACTOR
			var mid_new := Market.mid_price(_state, e, info, item)
			n += 1
			if var_to_bytes(site_old) != var_to_bytes(site_new) or var_to_bytes(mid_old) != var_to_bytes(mid_new):
				bad += 1
				if worst == "":
					worst = "%s %s x%.1f dock %s vs %s port %s vs %s" % [e["id"], item, m, str(mid_new), str(mid_old), str(site_new), str(site_old)]
	print("  off: %d (station, item, stock) points compared with the old expression, %d differ" % [n, bad])
	_check("off: the dock and the port price every held row bit for bit as the old expression (%d points)" % n, n > 1000 and bad == 0, worst)


# --- (b) ---------------------------------------------------------------------------------------------------

func _test_on_shape() -> void:
	_boot(7)
	var rows := _held_rows()
	_res = {"shape_bad": 0, "range_bad": 0, "made_checked": 0, "cons_checked": 0, "made_bad": 0, "cons_bad": 0, "worst": ""}
	for prem: float in [0.3, 0.4]:
		for depth: float in [0.0, 100.0]:
			_with_knobs({"econ_price_v2": true, "econ_price_premium": prem, "econ_price_depth": depth}, func() -> void:
				for row in rows:
					var site := row["site"] as EconSiteDef
					var item := row["item"] as String
					var target := site.targets[item] as float
					var prev := INF
					for m in MULTS:
						var r := EconSim.stock_resp(site, item, target, target * m)
						if r > prev + 1.0e-12:
							_res["shape_bad"] = (_res["shape_bad"] as int) + 1
							_res["worst"] = "%d %s not monotone at x%.1f" % [site.sid, item, m]
						prev = r
						if r < 0.6 or r > 1.6:
							_res["range_bad"] = (_res["range_bad"] as int) + 1
							_res["worst"] = "%d %s x%.1f -> %.4f" % [site.sid, item, m, r]
					if depth == 0.0:
						if site.made_rate(item) > 0.0:
							_res["made_checked"] = (_res["made_checked"] as int) + 1
							var at_top := EconSim.stock_resp(site, item, target, target + (site.loads.get(item, 0.0) as float))
							if absf(at_top - 1.0) > 1.0e-9 and not (target + (site.loads.get(item, 0.0) as float)) < 1.0:
								_res["made_bad"] = (_res["made_bad"] as int) + 1
								_res["worst"] = "made %d %s at target + load -> %.6f" % [site.sid, item, at_top]
						elif site.eaten_rate(item) > 0.0:
							_res["cons_checked"] = (_res["cons_checked"] as int) + 1
							var at_t := EconSim.stock_resp(site, item, target, target)
							if absf(at_t - minf(1.0 + prem, 1.6)) > 1.0e-9 and target >= 1.0:
								_res["cons_bad"] = (_res["cons_bad"] as int) + 1
								_res["worst"] = "consumer %d %s at target -> %.6f vs %.3f" % [site.sid, item, at_t, minf(1.0 + prem, 1.6)]
			)
	var shape_bad := _res["shape_bad"] as int
	var range_bad := _res["range_bad"] as int
	var made_checked := _res["made_checked"] as int
	var made_bad := _res["made_bad"] as int
	var cons_checked := _res["cons_checked"] as int
	var cons_bad := _res["cons_bad"] as int
	var worst := _res["worst"] as String
	print("  on: shape violations %d, range violations %d, made rows checked %d (bad %d), consumer rows checked %d (bad %d)" % [shape_bad, range_bad, made_checked, made_bad, cons_checked, cons_bad])
	_check("on: the response never rises with stock", shape_bad == 0, worst)
	_check("on: the response stays inside 0.6-1.6", range_bad == 0, worst)
	_check("on: a made item at target + load gives 1.0 (%d rows)" % made_checked, made_checked > 20 and made_bad == 0, worst)
	_check("on: a pure consumer at target gives min(1 + premium, 1.6) (%d rows)" % cons_checked, cons_checked > 20 and cons_bad == 0, worst)


# --- (c) ---------------------------------------------------------------------------------------------------

## Average of a 100-unit sale into the thinnest electronics consumer shelf, as a share of the spot sell price at its target.
func _hold_ratio() -> Dictionary:
	_boot(7)
	var best := {}
	for row in _held_rows():
		var site := row["site"] as EconSiteDef
		var item := row["item"] as String
		if item != Economy.ELECTRONICS or site.made_rate(item) > 0.0 or site.eaten_rate(item) <= 0.0:
			continue
		var target := site.targets[item] as float
		if best.is_empty() or target < (best["target"] as float):
			best = row.duplicate()
			best["target"] = target
	if best.is_empty():
		return {}
	var site := best["site"] as EconSiteDef
	var item := best["item"] as String
	var e := best["entry"] as Dictionary
	var info := best["info"] as SystemInfo
	_set_stock(site, item, best["target"] as float)
	var spot := float(Market.sell_price(_state, e, info, item))
	var total := Market.batch_total(_state, e, info, item, 100.0, false)
	best["spot"] = spot
	best["avg"] = total / 100.0
	best["ratio"] = total / 100.0 / maxf(spot, 1.0)
	return best


func _test_hold_depth() -> void:
	var off := {}
	_with_knobs(OFF, func() -> void:
		_res["hold_off"] = _hold_ratio()
	)
	off = _res.get("hold_off", {}) as Dictionary
	_with_knobs({"econ_price_v2": true, "econ_price_premium": 0.4, "econ_price_depth": 100.0}, func() -> void:
		_res["hold"] = _hold_ratio()
	)
	var on := _res.get("hold", {}) as Dictionary
	if off.is_empty() or on.is_empty():
		_check("a thin consumer shelf exists in the seed-7 world", false)
		return
	print("  hold: %s %s target %.1f, 100 units sold: spot %.0f, off avg %.1f (%.2f of spot), on avg %.1f (%.2f of spot)" % [
		(off["entry"] as Dictionary)["id"], off["item"], off["target"] as float, off["spot"] as float, off["avg"] as float, off["ratio"] as float, on["avg"] as float, on["ratio"] as float])
	_check("hold: selling 100 units into a thin consumer shelf averages at least 0.75 x its spot sell price with the knob on (%.2f)" % (on["ratio"] as float), (on["ratio"] as float) >= 0.75)
	_check("hold: with the knob off the same sale averages clearly less (%.2f against %.2f), the clamp the knob lifts" % [off["ratio"] as float, on["ratio"] as float],
		(off["ratio"] as float) < (on["ratio"] as float) - 0.1)


# --- (d) ---------------------------------------------------------------------------------------------------

func _hash_after(seed_v: int, hours: float) -> int:
	_boot(seed_v)
	var tick := Tuning.g().sim_tick_s
	var ctx_def := SimBench.home_defence(5, false)
	var t := 0.0
	var end := hours * 3600.0
	while t + tick <= end + 0.0001:
		t += tick
		_state.world_time = t
		var ctx := {"home_defence": ctx_def, "home_external": false, "player_system": -1, "rep": _rep.duplicate(), "pirate_level": 0}
		_state.sim.advance(t, ctx)
		_state.sim.econ_tick({"now": t + 0.5 * tick, "home_offers": {}})
	return _state.sim.econ.fingerprint()


func _test_hash_identity() -> void:
	var v3 := ((LabKnobs.schema().get("arms", {}) as Dictionary).get("v3", {}) as Dictionary).get("tuning", {}) as Dictionary
	var knobs_on := v3.duplicate()
	var knobs_off := v3.duplicate()
	knobs_off["econ_price_v2"] = false
	var equal := 0
	for seed_v: int in [1, 2, 3]:
		_with_knobs(knobs_off, func() -> void:
			_res["h_off"] = _hash_after(seed_v, HASH_HOURS)
		)
		_with_knobs(knobs_on, func() -> void:
			_res["h_on"] = _hash_after(seed_v, HASH_HOURS)
		)
		var h_off := _res["h_off"] as int
		var h_on := _res["h_on"] as int
		print("  seed %d, v3, %.0f h: econ_hash price_v2 off %016x, on %016x" % [seed_v, HASH_HOURS, h_off, h_on])
		if h_on == h_off and h_on != 0:
			equal += 1
	_check("v3: econ_hash after %.0f h is nonzero and identical with econ_price_v2 on and off on seeds 1-3 (%d of 3)" % [HASH_HOURS, equal], equal == 3)
