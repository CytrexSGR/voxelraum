extends SceneTree
## Economy stabilisation candidates L5a (docs/plan-sandbox.md F.1, package L5a): the five knobs `econ_supplier_mode`,
## `econ_spare_partial`, `econ_slots_min`, `econ_site_cap_trade`, `econ_restock_h`. Defaults reproduce main (econ_hash of a 2 h
## seed-1 run pinned from main 5c83bbe), each knob has one case that shows its mechanism, all five on keep conservation.
## L5b adds the layout knobs `econ_supplies_hubs`, `econ_regional_works`, `econ_demand_mult`, `econ_export_mult` and the save key "lv".
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_econ_candidates.gd

const TICK_S := 10.0
const TICKS_2H := 720
## econ_hash after 720 ticks of seed 1 at the defaults, measured on main 5c83bbe before the five knobs existed.
const MAIN_HASH_2H := 0x4a003fafa4a5a41c

## Today's behaviour before L6 (main d98782a), the base every mechanism case below runs on: L6 moved the shipped defaults of these
## eight knobs to the lab's winning set (docs/decisions.md 2026-12-08 L6), so the cases set them back explicitly.
const PRE_LAB := {"econ_supplier_mode": 0, "econ_slots_min": 1, "econ_supplies_hubs": false, "econ_regional_works": false,
		"econ_load": 90.0, "econ_route_hops": 5, "econ_stride": 24, "econ_demand_mult": 1.0,
		"econ_margin": 1.15, "econ_sink_tau_h": 0.0, "econ_place_v2": false, "econ_x3_exact": false, "econ_routes_v2": false, "econ_blocked_v2": false, "econ_specialist_mult": 2.0, "econ_start_surplus": 0.0, "econ_serve_v2": false, "econ_arrival_cap": false, "econ_fill_h": 0.0, "faction_balance_v2": false}

var _failed := 0
var _snap := {}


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
	_snap = LabKnobs.resolved()
	_test_l6_defaults()
	_test_defaults()
	_test_supplier_mode()
	_test_spare_partial()
	_test_slots_min()
	_test_site_cap_trade()
	_test_restock()
	_test_sink()
	_test_all_on_conservation()
	_test_l5b_defaults()
	_test_supplies_hubs()
	_test_regional_works()
	_test_demand_mult()
	_test_export_mult()
	_test_lv_save()
	_test_lv_save_shipped()
	_reset()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers ------------------------------------------------------------------------------------------

func _reset() -> void:
	LabKnobs.restore(_snap)
	var r := LabKnobs.apply({"tuning": PRE_LAB})
	assert(not r.has("error"), str(r))


func _knobs(knobs: Dictionary) -> void:
	_reset()
	var r := LabKnobs.apply({"tuning": knobs})
	assert(not r.has("error"), str(r))


func _sim() -> FactionSim:
	return FactionSim.fresh(Galaxy.generate(1, Factions.all()), Factions.all())


func _step(sim: FactionSim, k: int) -> void:
	sim.econ.step(sim, {"now": float(k + 1) * TICK_S + 0.5 * TICK_S, "home_offers": {}})


func _hash_2h(knobs: Dictionary) -> int:
	_knobs(knobs)
	var sim := _sim()
	for k in TICKS_2H:
		_step(sim, k)
	return sim.econ.fingerprint()


func _sorted_ids(e: EconSim) -> Array:
	var ids: Array = e.sites.keys()
	ids.sort()
	return ids


func _set_stock(e: EconSim, sid: int, item: String, v: float) -> void:
	((e.site_state[sid] as Dictionary)["stock"] as Dictionary)[item] = v


## Route rows of consumer `c` for `item` under the knobs set now (fresh cache; a scratch economy only).
func _rows(sim: FactionSim, c: int, item: String) -> Array:
	var e := sim.econ
	e._route_cache = {}
	var all := e._build_routes(sim, c, Tuning.g())
	e._route_cache = {}
	return all[item] as Array


## True when a shipment of `item` from `from_sid` (to `to_sid`, any when -1) is in flight; the units of the first one in `units`.
func _flying(e: EconSim, from_sid: int, to_sid: int, item: String) -> float:
	for s in e.shipments:
		if (s["from_sid"] as int) == from_sid and (to_sid < 0 or (s["to_sid"] as int) == to_sid) and (s["item"] as String) == item:
			return s["units"] as float
	return -1.0


## Ledger residual of every item, relative: stock at start + made + traded = stock now + in flight + used + lost.
func _residual(e: EconSim, start: Dictionary) -> float:
	var worst := 0.0
	var led := e.ledger()
	for it in Economy.ITEMS:
		var now := 0.0
		for sid: int in e.sites:
			if (e.sites[sid] as EconSiteDef).targets.has(it):
				now += e.stock(sid, it)
		for s in e.shipments:
			if (s["item"] as String) == it:
				now += s["units"] as float
		var l := led[it] as Dictionary
		var lhs := now + (l["used"] as float) + (l["lost"] as float)
		var rhs := (start[it] as float) + (l["made"] as float) + (l["traded"] as float)
		worst = maxf(worst, absf(lhs - rhs) / maxf(1.0, rhs))
	return worst


func _start_sums(e: EconSim) -> Dictionary:
	var out := {}
	for it in Economy.ITEMS:
		out[it] = 0.0
		for sid: int in e.sites:
			if (e.sites[sid] as EconSiteDef).targets.has(it):
				out[it] = (out[it] as float) + e.stock(sid, it)
	return out


# --- defaults -----------------------------------------------------------------------------------------

## L6: the shipped defaults are the lab's best set, `pre_lab` still means the old ones, the candidates that failed stay off.
func _test_l6_defaults() -> void:
	LabKnobs.restore(_snap)
	var tu := Tuning.g()
	_check("L6 defaults: the winning set is the shipped default", tu.econ_supplier_mode == 1 and tu.econ_slots_min == 2
			and tu.econ_supplies_hubs and tu.econ_regional_works and tu.econ_route_hops == 10 and tu.econ_stride == 48
			and is_equal_approx(tu.econ_load, 150.0) and is_equal_approx(tu.econ_demand_mult, 1.0))
	_check("L6 defaults: the rejected candidates stay off, econ itself is on since S13 (hops 10 is the v3 arm), no income coupling", not tu.econ_spare_partial
			and not tu.econ_site_cap_trade and tu.econ_restock_h == 0.0 and is_equal_approx(tu.econ_export_mult, 1.0)
			and tu.econ_enabled and tu.econ_income_weight == 0.0)
	var pre := LabScenario.resolve("pre_lab")
	var ov := ((pre.get("overrides", {}) as Dictionary).get("tuning", {}) as Dictionary)
	var same := not pre.has("errors")
	for k: String in PRE_LAB:
		same = same and ov.has(k) and is_equal_approx(ov[k] as float, PRE_LAB[k] as float)
	_check("L6 defaults: scenario pre_lab holds today's old values as explicit overrides", same, str(ov))
	var h := _hash_2h({})
	_check("L6 defaults: with PRE_LAB set the 2 h seed-1 econ_hash is main's again", h == MAIN_HASH_2H, "%x" % h)

func _test_defaults() -> void:
	_reset()
	var tu := Tuning.g()
	_check("defaults: the five knobs sit at today's behaviour", tu.econ_supplier_mode == 0 and not tu.econ_spare_partial
			and tu.econ_slots_min == 1 and not tu.econ_site_cap_trade and tu.econ_restock_h == 0.0)
	var h := _hash_2h({})
	_check("defaults: econ_hash of a 2 h seed-1 run is main's (%x)" % h, h == MAIN_HASH_2H, "%x vs %x" % [h, MAIN_HASH_2H])
	var knobs := LabKnobs.schema().get("knobs", {}) as Dictionary
	var ctl := 0
	for k: String in ["econ_supplier_mode", "econ_spare_partial", "econ_slots_min"]:
		if (knobs.get(k, {}) as Dictionary).get("control", false) as bool:
			ctl += 1
	_check("knobs.json: all five are in, supplier_mode / spare_partial / slots_min are control knobs",
			ctl == 3 and knobs.has("econ_site_cap_trade") and knobs.has("econ_restock_h"))
	_check("knobs.json: econ_site_cap_trade and econ_restock_h are no control knobs", not (knobs["econ_site_cap_trade"] as Dictionary).has("control")
			and not (knobs["econ_restock_h"] as Dictionary).has("control"))


# --- econ_supplier_mode -------------------------------------------------------------------------------

func _test_supplier_mode() -> void:
	_knobs({"econ_supplier_mode": 1})
	var sim := _sim()
	var e := sim.econ
	var c := -1
	var item := ""
	var wide: Array = []
	for sid: int in _sorted_ids(e):
		for it: String in e._needs[sid] as Array[String]:
			var rows := _rows(sim, sid, it)
			if rows.size() >= 3:
				c = sid
				item = it
				wide = rows
				break
		if c >= 0:
			break
	_check("supplier mode: a consumer with three or more producers in reach exists", c >= 0)
	if c < 0:
		return
	var near := _rows_mode(sim, c, item, 0)
	var hops_ok := true
	for i in range(1, wide.size()):
		hops_ok = hops_ok and ((wide[i - 1] as Dictionary)["path"] as Array).size() <= ((wide[i] as Dictionary)["path"] as Array).size()
	_check("supplier mode 0 keeps econ_suppliers (%d) rows, mode 1 keeps every producer in reach (%d), nearest first" % [near.size(), wide.size()],
			near.size() == Tuning.g().econ_suppliers and wide.size() > near.size() and hops_ok)
	var third := (wide[2] as Dictionary)["p"] as int
	for mode: int in [0, 1]:
		_knobs({"econ_supplier_mode": mode})
		var s2 := _sim()
		var e2 := s2.econ
		var rows2 := _rows(s2, c, item)
		for r: Dictionary in rows2:
			var p := r["p"] as int
			var d := e2.sites[p] as EconSiteDef
			_set_stock(e2, p, item, (d.caps[item] as float) if p == third else 0.0)
		_set_stock(e2, c, item, 0.0)
		e2._build_routes(s2, c, Tuning.g())
		for k in 36:
			_step(s2, k)
			if _flying(e2, third, c, item) > 0.0:
				break
		var got := _flying(e2, third, c, item) > 0.0
		if mode == 1:
			_check("supplier mode 1: the consumer is fed by the third producer when the two nearest have no spare", got)
		else:
			_check("supplier mode 0: the same setup ships nothing from the third producer (its cache holds two rows)", not got)
	_reset()


func _rows_mode(sim: FactionSim, c: int, item: String, mode: int) -> Array:
	_knobs({"econ_supplier_mode": mode})
	return _rows(sim, c, item)


# --- econ_spare_partial -------------------------------------------------------------------------------

func _test_spare_partial() -> void:
	_reset()
	var sim := _sim()
	var e := sim.econ
	var c := -1
	var item := ""
	var p := -1
	for sid: int in _sorted_ids(e):
		for it: String in e._needs[sid] as Array[String]:
			var rows := _rows(sim, sid, it)
			if rows.is_empty():
				continue
			var pp := (rows[0] as Dictionary)["p"] as int
			var dp := e.sites[pp] as EconSiteDef
			var dc := e.sites[sid] as EconSiteDef
			if (dp.loads[it] as float) >= 10.0 and (dc.targets[it] as float) >= 0.4 * (dp.loads[it] as float):
				c = sid
				item = it
				p = pp
				break
		if c >= 0:
			break
	_check("spare partial: a consumer and a producer of a shipment-sized item exist", c >= 0)
	if c < 0:
		return
	var load_p := (e.sites[p] as EconSiteDef).loads[item] as float
	var res := {}
	for partial: bool in [false, true]:
		_knobs({"econ_spare_partial": partial})
		var s2 := _sim()
		var e2 := s2.econ
		for r: Dictionary in _rows(s2, c, item):
			var q := r["p"] as int
			var tgt_q := (e2.sites[q] as EconSiteDef).targets[item] as float
			_set_stock(e2, q, item, tgt_q + (0.4 * load_p if q == p else 0.0))
		_set_stock(e2, c, item, 0.0)
		e2._build_routes(s2, c, Tuning.g())
		var units := -1.0
		for k in 36:
			_step(s2, k)
			units = _flying(e2, p, -1, item)
			if units > 0.0:
				break
		res[partial] = units
	_check("spare partial off: a producer holding 0.4 loads above target ships nothing", (res[false] as float) < 0.0, str(res[false]))
	_check("spare partial on: it ships the spare, a shipment below its load (%.1f of %.1f)" % [res[true], load_p],
			(res[true] as float) >= Tuning.g().econ_load_floor and (res[true] as float) < load_p)
	_reset()


# --- econ_slots_min -----------------------------------------------------------------------------------

func _test_slots_min() -> void:
	_reset()
	var probe := _sim()
	var e := probe.econ
	var by_p := {}
	for sid: int in _sorted_ids(e):
		for it: String in e._needs[sid] as Array[String]:
			for r: Dictionary in _rows(probe, sid, it):
				var p := r["p"] as int
				var dp := e.sites[p] as EconSiteDef
				if dp.slots == 1 and (dp.kind == "mine" or dp.kind == "post") and p != sid:
					var key := "%d/%s" % [p, it]
					if not by_p.has(key):
						by_p[key] = []
					(by_p[key] as Array).append(sid)
	var p := -1
	var item := ""
	var cons: Array = []
	var keys: Array = by_p.keys()
	keys.sort()
	for key: String in keys:
		if (by_p[key] as Array).size() >= 2:
			p = int(key.get_slice("/", 0))
			item = key.get_slice("/", 1)
			cons = by_p[key] as Array
			break
	_check("slots min: a one-slot mine or post feeding two consumers exists", p >= 0)
	if p < 0:
		return
	var most := {}
	for slots_min: int in [1, 2]:
		_knobs({"econ_slots_min": slots_min})
		Tuning.g().econ_stride = 1
		var s2 := _sim()
		var e2 := s2.econ
		var d := e2.sites[p] as EconSiteDef
		_set_stock(e2, p, item, d.caps[item] as float)
		for c: int in cons:
			_set_stock(e2, c, item, 0.0)
			e2._build_routes(s2, c, Tuning.g())
		var peak := 0
		for k in 12:
			_step(s2, k)
			peak = maxi(peak, e2._outbound.get(p, 0) as int)
		most[slots_min] = peak
	_check("slots min 1: one shipment at a time leaves the one-slot site (%d)" % (most[1] as int), (most[1] as int) == 1)
	_check("slots min 2: two shipments are in flight from it (%d)" % (most[2] as int), (most[2] as int) == 2)
	_check("slots min 2 at a 2 h seed-1 run changes the econ_hash", _hash_2h({"econ_slots_min": 2}) != MAIN_HASH_2H)
	_reset()


# --- econ_site_cap_trade ------------------------------------------------------------------------------

func _test_site_cap_trade() -> void:
	var sid := -1
	var item := ""
	_reset()
	var probe := _sim().econ
	for s: int in _sorted_ids(probe):
		var d := probe.sites[s] as EconSiteDef
		if not d.lines.is_empty():
			sid = s
			item = (d.lines[0] as Dictionary)["item"] as String
			break
	_check("site cap trade: a site with a line exists", sid >= 0)
	if sid < 0:
		return
	for on: bool in [false, true]:
		_knobs({"econ_site_cap_trade": on})
		var sim := _sim()
		var e := sim.econ
		var cap := (e.sites[sid] as EconSiteDef).caps[item] as float
		var was := e.stock(sid, item)
		var t0 := (e.ledger()[item] as Dictionary)["traded"] as float
		e.trade(sid, item, 10.0 * cap, "")
		var after := e.stock(sid, item)
		var booked := ((e.ledger()[item] as Dictionary)["traded"] as float) - t0
		for k in 30:
			_step(sim, k)
		var later := e.stock(sid, item)
		if on:
			_check("site cap trade on: a sale of 10 caps leaves the stock at the cap (%.2f of %.2f), only the room is booked (%.2f)" % [after, cap, booked],
					absf(after - cap) < 1.0e-6 and absf(booked - (cap - was)) < 1.0e-6 and later <= cap + 1.0e-6, "%f %f %f" % [after, booked, later])
			var before := e.stock(sid, item)
			e.trade(sid, item, -5.0, "")
			_check("site cap trade on: a purchase still takes stock", absf(e.stock(sid, item) - (before - 5.0)) < 1.0e-6)
		else:
			_check("site cap trade off: the same sale lifts the stock far above the cap (%.2f of %.2f), all of it booked" % [after, cap],
					after > 5.0 * cap and absf(booked - (after - was)) < 1.0e-6)
	_reset()


# --- econ_restock_h -----------------------------------------------------------------------------------

func _test_restock() -> void:
	var sid := -1
	_reset()
	var probe := _sim().econ
	for s: int in _sorted_ids(probe):
		var d := probe.sites[s] as EconSiteDef
		if d.crew_h > 0.0 and d.targets.has(Economy.SUPPLIES):
			sid = s
			break
	_check("restock: a crewed site exists", sid >= 0)
	if sid < 0:
		return
	var res := {}
	for h: float in [0.0, 20.0]:
		_knobs({"econ_restock_h": h})
		var sim := _sim()
		var e := sim.econ
		var start := _start_sums(e)
		_set_stock(e, sid, Economy.SUPPLIES, 0.0)
		start[Economy.SUPPLIES] = (start[Economy.SUPPLIES] as float) - (e.sites[sid] as EconSiteDef).targets[Economy.SUPPLIES]
		for k in 30:
			_step(sim, k)
		res[h] = {"stock": e.stock(sid, Economy.SUPPLIES), "crew": e.crew(sid),
				"made": (e.ledger()[Economy.SUPPLIES] as Dictionary)["made"] as float, "resid": _residual(e, start)}
	var off := res[0.0] as Dictionary
	var on := res[20.0] as Dictionary
	_check("restock off: a site without supplies stays without (crew %.2f)" % (off["crew"] as float), (off["crew"] as float) < 0.5, str(off))
	_check("restock on: its supplies rise and its crew works (stock %.2f vs %.2f, crew %.2f)" % [on["stock"], off["stock"], on["crew"]],
			(on["stock"] as float) > (off["stock"] as float) and (on["crew"] as float) > (off["crew"] as float))
	_check("restock on: the supplies are booked as made (%.2f vs %.2f)" % [on["made"], off["made"]], (on["made"] as float) > (off["made"] as float))
	_check("restock on: conservation holds (%s)" % String.num_scientific(on["resid"] as float), (on["resid"] as float) <= 1.0e-6)
	_reset()


# --- econ_sink_tau_h ----------------------------------------------------------------------------------

## Builder 1 E1: off by default (the 2 h hash checks above stay main's), above-cap stock decays with tau and is booked as used.
func _test_sink() -> void:
	_reset()
	var knobs := LabKnobs.schema().get("knobs", {}) as Dictionary
	var kd := knobs.get("econ_sink_tau_h", {}) as Dictionary
	_check("sink: the default is off, floor at the cap itself", Tuning.g().econ_sink_tau_h == 0.0 and Tuning.g().econ_sink_floor == 1.0)
	var fd := knobs.get("econ_sink_floor", {}) as Dictionary
	_check("sink: knobs.json has the floor too, applies live, no control knob", not fd.is_empty() and fd.get("applies", "") == "live" and not fd.has("control"), str(fd))
	_check("sink: knobs.json has it, applies live, no control knob", not kd.is_empty() and kd.get("applies", "") == "live" and not kd.has("control"), str(kd))
	var sid := -1
	var item := ""
	var probe := _sim().econ
	for s: int in _sorted_ids(probe):
		var d := probe.sites[s] as EconSiteDef
		if not d.lines.is_empty() and not d.eats.has((d.lines[0] as Dictionary)["item"]) and (d.lines[0] as Dictionary)["in"] == {}:
			sid = s
			item = (d.lines[0] as Dictionary)["item"] as String
			break
	_check("sink: a site with an input-free line whose item it does not eat exists", sid >= 0)
	if sid < 0:
		return
	var res := {}
	for tau: float in [0.0, 0.25, 1.0]:
		_knobs({"econ_sink_tau_h": tau})
		var sim := _sim()
		var e := sim.econ
		var cap := (e.sites[sid] as EconSiteDef).caps[item] as float
		var start := _start_sums(e)
		var was := e.stock(sid, item)
		_set_stock(e, sid, item, 5.0 * cap)
		start[item] = (start[item] as float) + 5.0 * cap - was
		var used0 := (e.ledger()[item] as Dictionary)["used"] as float
		for k in 360:
			_step(sim, k)
		res[tau] = {"stock": e.stock(sid, item), "cap": cap, "used": ((e.ledger()[item] as Dictionary)["used"] as float) - used0,
				"resid": _residual(e, start)}
	var off := res[0.0] as Dictionary
	var fast := res[0.25] as Dictionary
	var slow := res[1.0] as Dictionary
	var cap_v := off["cap"] as float
	_check("sink off: the flood stays above the cap after 1 h (%.1f of cap %.1f)" % [off["stock"], cap_v], (off["stock"] as float) > 1.5 * cap_v)
	_check("sink tau 0.25: after 1 h the stock is far below the sink-off run (%.1f vs %.1f, cap %.1f)" % [fast["stock"], off["stock"], cap_v],
			(fast["stock"] as float) < 0.5 * (off["stock"] as float))
	_check("sink: a longer tau drains less (%.1f vs %.1f)" % [slow["stock"], fast["stock"]], (slow["stock"] as float) > (fast["stock"] as float)
			and (slow["stock"] as float) < (off["stock"] as float))
	_check("sink: the drained goods are booked as used (%.1f more than off)" % [(fast["used"] as float) - (off["used"] as float)],
			(fast["used"] as float) > (off["used"] as float) + 2.0 * cap_v)
	_check("sink: conservation holds (%s, %s)" % [String.num_scientific(fast["resid"] as float), String.num_scientific(slow["resid"] as float)],
			(fast["resid"] as float) <= 1.0e-6 and (slow["resid"] as float) <= 1.0e-6)
	# One exact step: the surplus over the cap decays by exp(-dt/tau), a stock under the cap is not touched.
	_knobs({"econ_sink_tau_h": 1.0})
	var e2 := _sim().econ
	var cap2 := (e2.sites[sid] as EconSiteDef).caps[item] as float
	_set_stock(e2, sid, item, 3.0 * cap2)
	var used_a := (e2.ledger()[item] as Dictionary)["used"] as float
	(e2.site_state[sid] as Dictionary)["t"] = 0.0
	e2._step_site(sid, 3600.0, 1.0)
	var want := cap2 + 2.0 * cap2 * exp(-1.0)
	_check("sink: one 1 h step at tau 1 leaves cap + 2 cap e^-1 (%.3f vs %.3f)" % [e2.stock(sid, item), want], absf(e2.stock(sid, item) - want) < 1.0e-6)
	_check("sink: exactly the drained part is booked as used (%.3f)" % [((e2.ledger()[item] as Dictionary)["used"] as float) - used_a],
			absf(((e2.ledger()[item] as Dictionary)["used"] as float) - used_a - 2.0 * cap2 * (1.0 - exp(-1.0))) < 1.0e-6)
	# Overdrive: floor 0.8 drains the stock down to 0.8 cap + 0.2 cap e^-1 worth of the surplus above 0.8 cap.
	_knobs({"econ_sink_tau_h": 1.0, "econ_sink_floor": 0.8})
	var e3 := _sim().econ
	_set_stock(e3, sid, item, 1.0 * cap2)
	(e3.site_state[sid] as Dictionary)["t"] = 0.0
	e3._step_site(sid, 3600.0, 1.0)
	var want3 := 0.8 * cap2 + 0.2 * cap2 * exp(-1.0)
	_check("sink floor 0.8: a full line is drained below its cap (%.3f vs %.3f, cap %.3f)" % [e3.stock(sid, item), want3, cap2],
			absf(e3.stock(sid, item) - want3) < 1.0e-6 and e3.stock(sid, item) < cap2 - 1.0e-6)
	_knobs({"econ_sink_tau_h": 1.0})
	_set_stock(e2, sid, item, 0.5 * cap2)
	used_a = (e2.ledger()[item] as Dictionary)["used"] as float
	e2._step_site(sid, 7200.0, 1.0)
	_check("sink: a stock under the cap is not drained", absf(((e2.ledger()[item] as Dictionary)["used"] as float) - used_a) < 1.0e-9 and e2.stock(sid, item) >= 0.5 * cap2)
	_reset()
	_test_sink_threshold()


## S8 fail criterion (docs/plan-sandbox-track.md): a sink threshold must not lie below the cap or below target + load (the share
## a producer needs above its target before `_is_spare` lets it ship). On the v2 world, seeds 1-16, every line: the default threshold
## (floor 1.0 = the cap) clears both; the overdrive floor 0.75 lies under the cap on every line, so an overdrive arm fails by construction.
func _test_sink_threshold() -> void:
	_knobs({"faction_balance_v2": true, "econ_place_v2": true})
	var lines := 0
	var below_target_load := 0
	var od_below_cap := 0
	var od_below_target_load := 0
	for sd in 16:
		var g := Galaxy.generate(sd + 1, Factions.all())
		var e := FactionSim.fresh(g, Factions.all()).econ
		for sid: int in e.sites:
			var d := e.sites[sid] as EconSiteDef
			for item: String in d.caps:
				var cap := d.caps[item] as float
				var need := (d.targets[item] as float) + (d.loads[item] as float)
				lines += 1
				if cap * Tuning.g().econ_sink_floor < need:
					below_target_load += 1
				if 0.75 * cap < cap:
					od_below_cap += 1
				if 0.75 * cap < need:
					od_below_target_load += 1
	_check("sink threshold: floor 1.0 (the cap) is never below target + load on %d lines of the v2 world, seeds 1-16" % lines, lines > 1000 and below_target_load == 0)
	_check("sink threshold: overdrive floor 0.75 is below the cap on every line (%d) and below target + load on %d" % [od_below_cap, od_below_target_load],
			od_below_cap == lines)
	_reset()


# --- all five on --------------------------------------------------------------------------------------

func _test_all_on_conservation() -> void:
	_knobs({"econ_supplier_mode": 1, "econ_spare_partial": true, "econ_slots_min": 3, "econ_site_cap_trade": true, "econ_restock_h": 5.0})
	var sim := _sim()
	var e := sim.econ
	var start := _start_sums(e)
	var ids := _sorted_ids(e)
	for k in TICKS_2H:
		_step(sim, k)
		if k % 100 == 50:
			for i in 6:
				var sid := ids[(i * 7 + k / 100) % ids.size()] as int
				var d := e.sites[sid] as EconSiteDef
				var items := d.items()
				var it := items[(i + k) % items.size()]
				e.trade(sid, it, 4.0 * (d.caps[it] as float), "")
	var r := _residual(e, start)
	_check("all five on: conservation over 2 h with large sales (%s)" % String.num_scientific(r), r <= 1.0e-6, str(r))
	var h := e.fingerprint()
	_check("all five on: the run differs from main's (%x)" % h, h != MAIN_HASH_2H)
	_reset()


# --- L5b layout knobs ---------------------------------------------------------------------------------

func _hubs(e: EconSim) -> Array[EconSiteDef]:
	var out: Array[EconSiteDef] = []
	for sid: int in _sorted_ids(e):
		var d := e.sites[sid] as EconSiteDef
		if d.kind == "hub":
			out.append(d)
	return out


func _ratios_ok(e: EconSim) -> bool:
	var list: Array[EconSiteDef] = []
	for sid: int in _sorted_ids(e):
		list.append(e.sites[sid] as EconSiteDef)
	var rep := EconSites.balance_report(list, e.f)
	for it in Economy.ITEMS:
		var r := (rep["ratio"] as Dictionary)[it] as float
		if r < EconSites.BAND_LO - EconSites.BAND_EPS or r > EconSites.BAND_HI + EconSites.BAND_EPS:
			return false
	return true


func _test_l5b_defaults() -> void:
	_reset()
	var tu := Tuning.g()
	_check("L5b defaults: the four layout knobs sit at today's layout", not tu.econ_supplies_hubs and not tu.econ_regional_works
			and tu.econ_demand_mult == 1.0 and tu.econ_export_mult == 1.0 and EconSites.layout_version() == EconSites.DEFAULT_LV)
	var e := _sim().econ
	_check("L5b defaults: to_dict has no lv key at the defaults", not e.to_dict().has("lv"))
	var knobs := LabKnobs.schema().get("knobs", {}) as Dictionary
	var ok := true
	for k: String in ["econ_supplies_hubs", "econ_regional_works", "econ_demand_mult"]:
		ok = ok and knobs.has(k) and (knobs[k] as Dictionary).get("control", false) as bool
	_check("L5b defaults: knobs.json has the four, supplies_hubs / regional_works / demand_mult are control knobs",
			ok and knobs.has("econ_export_mult") and not (knobs["econ_export_mult"] as Dictionary).has("control"))


func _farm_lines(d: EconSiteDef) -> int:
	return d.lines.filter(func(l: Dictionary) -> bool: return l["item"] == Economy.SUPPLIES and l["role"] == "farm").size()


func _test_supplies_hubs() -> void:
	_knobs({})
	var off := _hubs(_sim().econ)
	_knobs({"econ_supplies_hubs": true})
	var e := _sim().econ
	var on := _hubs(e)
	var all_line := not on.is_empty()
	for d in on:
		all_line = all_line and _farm_lines(d) == 1
	var none_before := true
	for d in off:
		none_before = none_before and _farm_lines(d) == 0
	_check("supplies hubs: every hub has a supplies line (%d hubs), none had one at the defaults" % on.size(), all_line and none_before and off.size() == on.size())
	_check("supplies hubs: the balance pass still gives S/D 1.15-1.30 per item", _ratios_ok(e))
	_reset()


func _test_regional_works() -> void:
	_knobs({})
	var base := _sim()
	var owners := base.econ._owners
	var galaxy := base.galaxy
	var ones := PackedFloat64Array()
	ones.resize(Economy.ITEMS.size())
	ones.fill(1.0)
	var raw := {}
	for d in EconSites.build(galaxy, owners, ones):
		raw[d.sid] = d
	var off := base.econ.sites
	_knobs({"econ_regional_works": true})
	var sim := _sim()
	var e := sim.econ
	var router := EconRoutes.new()
	var checked := 0
	var bad := 0
	var line_count := 0
	for sid: int in _sorted_ids(e):
		var d := e.sites[sid] as EconSiteDef
		var o := off[sid] as EconSiteDef
		if d.kind != "hub" or d.owner == "" or not o.lines.filter(func(l: Dictionary) -> bool: return l["role"] == "works").is_empty():
			continue
		line_count += 1
		router.bfs(sim, sid, Tuning.g().econ_route_hops)
		var best := ""
		var best_gap := 0.0
		for g in Economy.NEW_GOODS:
			var gap := 0.0
			for s: int in raw:
				if router.hops(s) >= 0:
					gap += (raw[s] as EconSiteDef).eaten_rate(g) - (raw[s] as EconSiteDef).made_rate(g)
			if best == "" or gap > best_gap:
				best = g
				best_gap = gap
		var works := d.lines.filter(func(l: Dictionary) -> bool: return l["role"] == "works")
		checked += 1
		if works.size() != 1 or (works[0] as Dictionary)["item"] != best:
			bad += 1
	_check("regional works: %d owned role-less hubs, each has one works line of the largest local deficit (%d wrong)" % [checked, bad], checked > 0 and bad == 0)
	_check("regional works: the balance pass still gives S/D 1.15-1.30 per item", _ratios_ok(e))
	_reset()


func _test_demand_mult() -> void:
	_knobs({})
	var e1 := _sim().econ
	_knobs({"econ_demand_mult": 2.0})
	var e2 := _sim().econ
	var same := true
	for sid: int in e1.sites:
		var a := e1.sites[sid] as EconSiteDef
		var b := e2.sites[sid] as EconSiteDef
		same = same and is_equal_approx(b.crew_h, 2.0 * a.crew_h)
		for it: String in a.eats:
			same = same and is_equal_approx(b.eats[it] as float, 2.0 * (a.eats[it] as float))
	_check("demand x2: eats and crew of every site are doubled", same)
	var s1 := 0.0
	var s2 := 0.0
	for sid: int in e1.sites:
		s1 += (e1.sites[sid] as EconSiteDef).made_rate(Economy.SUPPLIES)
		s2 += (e2.sites[sid] as EconSiteDef).made_rate(Economy.SUPPLIES)
	_check("demand x2: supply is rescaled (supplies %.1f/h vs %.1f/h) and S/D stays in 1.15-1.30" % [s2, s1], s2 > 1.5 * s1 and _ratios_ok(e2))
	_reset()


func _test_export_mult() -> void:
	_knobs({})
	var e1 := _sim().econ
	_knobs({"econ_export_mult": 3.0})
	var e2 := _sim().econ
	var n := 0
	var ok := true
	for sid: int in e1.sites:
		var a := e1.sites[sid] as EconSiteDef
		var b := e2.sites[sid] as EconSiteDef
		ok = ok and a.export.size() == b.export.size()
		for it: String in a.export:
			n += 1
			ok = ok and is_equal_approx(b.export[it] as float, 3.0 * (a.export[it] as float))
	_check("export x3: every export row (%d) is tripled" % n, n > 0 and ok)
	_reset()


func _test_lv_save() -> void:
	_knobs({})
	var sim := _sim()
	var e := sim.econ
	var d := JSON.parse_string(JSON.stringify(e.to_dict())) as Dictionary
	var back := EconSim.from_dict(d, sim.galaxy, e._owners, e.t)
	_check("lv: a dict without lv loads with its saved f at the defaults", back.f == e.f)
	# A save from before L5b (no "lv") loaded under supplies_hubs true: the saved f no longer fits, so it is rebalanced.
	_knobs({"econ_supplies_hubs": true})
	var re := EconSim.from_dict(d, sim.galaxy, e._owners, e.t)
	_check("lv: the same dict under supplies_hubs true reloads with a rebalanced f", re.f != e.f and _ratios_ok(re))
	var again := JSON.parse_string(JSON.stringify(re.to_dict())) as Dictionary
	_check("lv: and then carries an lv key that differs from the defaults", again.get("lv", "") == EconSites.layout_version() and again["lv"] != EconSites.DEFAULT_LV)
	var kept := EconSim.from_dict(again, sim.galaxy, e._owners, e.t)
	_check("lv: a dict with a matching lv keeps its saved f", kept.f == re.f)
	sim.econ = re
	var start := _start_sums(re)
	for k in 60:
		_step(sim, k)
	var r := _residual(re, start)
	_check("lv: conservation holds on the reloaded economy (%s)" % String.num_scientific(r), r <= 1.0e-6, str(r))
	_reset()


## L6 (MP11): at the shipped defaults the layout differs from the pre-L6 one, so the save carries "lv"; a save without it (made
## before L5b/L6) is read as the pre-L6 layout and rebalanced on load (path 3); a save with a matching "lv" keeps its f (path 2).
func _test_lv_save_shipped() -> void:
	LabKnobs.restore(_snap)
	var sim := _sim()
	var e := sim.econ
	var d := JSON.parse_string(JSON.stringify(e.to_dict())) as Dictionary
	_check("lv shipped: a save at the shipped defaults carries an lv key that is not the pre-L6 one",
			str(d.get("lv", "")) == EconSites.layout_version() and d.get("lv", "") != EconSites.DEFAULT_LV, str(d.get("lv", "")))
	var kept := EconSim.from_dict(d, sim.galaxy, e._owners, e.t)
	_check("lv shipped: a save with a matching lv keeps its saved f", kept.f == e.f)
	var old := d.duplicate(true)
	old.erase("lv")
	var re := EconSim.from_dict(old, sim.galaxy, e._owners, e.t)
	_check("lv shipped: an old save without lv is rebalanced on load (f recomputed, ratios in band)", _ratios_ok(re))
	_reset()
