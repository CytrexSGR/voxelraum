extends SceneTree
## ES1 economy stability (docs/plan-econ-stability.md): the exact X3 counters, the route cache v2, the honest blocked flag, the specialist
## multiplier, the start surplus and the producer-side serve pass. Every knob is off by default; each case switches its own on and puts the
## default back.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_econ_es1.gd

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
	## S13: these cases pin a mechanism that is off by default no longer; they run on the pre-S13 knob base (`econ_all_off.gd`) and switch their own knobs on. `_test_v3_balance` runs on the shipped defaults.
	var base := AllOff.apply()
	_test_x3_exact()
	_test_routes_v2()
	_test_blocked_v2()
	_test_start_surplus()
	_test_serve_v2()
	_test_arrival_cap()
	LabKnobs.restore(base)
	_test_v3_balance()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


const TICK_S := 10.0
const AllOff := preload("res://tests/econ_all_off.gd")


## Runs `fn` with the given knobs on, then puts every lab knob back.
func _with_knobs(knobs: Dictionary, fn: Callable) -> void:
	var snap := LabKnobs.resolved()
	var was_enabled := Tuning.g().econ_enabled
	var r := LabKnobs.apply({"tuning": knobs})
	assert(not r.has("error"), str(r))
	Tuning.g().econ_enabled = true
	fn.call()
	Tuning.g().econ_enabled = was_enabled
	LabKnobs.restore(snap)


func _sim(seed_value: int) -> FactionSim:
	return FactionSim.fresh(Galaxy.generate(seed_value, Factions.all()), Factions.all())


func _now(k: int) -> float:
	return float(k + 1) * TICK_S + 0.5 * TICK_S


func _step(sim: FactionSim, k: int) -> Dictionary:
	return sim.econ.step(sim, {"now": _now(k), "home_offers": {}})


## JSON of one consumer's route rows ({item: [{"p", "path"}]}), for comparing caches.
func _rows_json(rows: Dictionary) -> String:
	return JSON.stringify(rows, "", true)


# --- helpers ------------------------------------------------------------------------------------------

## A bare economy with one hand-made hub that makes `item` (rate_h) and eats `eat_h` of it itself, started at its cap.
func _hand_hub(item: String, rate_h: float, eat_h: float) -> EconSim:
	var e := EconSim.new()
	e._galaxy = Galaxy.generate(1, Factions.all())
	var d := EconSiteDef.new()
	d.sid = 5
	d.kind = "hub"
	d.stations = 1
	d.slots = 1
	d.lines = [{"item": item, "rate_h": rate_h, "raw_h": rate_h, "in": {}, "grp": "", "role": ""}] as Array[Dictionary]
	d.eats = {item: eat_h}
	d.targets = {item: 36.0}
	d.caps = {item: 72.0}
	d.loads = {item: 18.0}
	e.sites = {5: d}
	e.t = 0.0
	e.site_state = {5: e._warm(d)}
	((e.site_state[5] as Dictionary)["stock"] as Dictionary)[item] = 72.0
	e._rebuild_scratch()
	return e


# --- step 2: X3 exact ---------------------------------------------------------------------------------

func _test_x3_exact() -> void:
	var e := _hand_hub(Economy.ITEMS[0], 24.0, 6.0)
	var item := Economy.ITEMS[0]
	var led0 := e.ledger()
	var snapshot_full := 0
	var t := 0.0
	for i in 2:
		t += 480.0
		e._step_site(5, t, 1.0)
		var st := ((e.site_state[5] as Dictionary)["stock"] as Dictionary)[item] as float
		if st >= 72.0 - 1.0e-6:
			snapshot_full += 1
	var led1 := e.ledger()
	var l1 := led1[item] as Dictionary
	_check("snapshot: the hub is never seen at its cap after a step (eats run after the line)", snapshot_full == 0)
	var stock := ((e.site_state[5] as Dictionary)["stock"] as Dictionary)[item] as float
	_check("the step ends at cap minus eats x dt (%.3f)" % stock, absf(stock - (72.0 - 6.0 * 480.0 / 3600.0)) < 1.0e-9)
	_check("exact full is limit - runs and positive (%.4f)" % (l1["full"] as float), (l1["full"] as float) > 0.0)
	var ir := EconWindows.item_ratios_exact(led0, led1)
	var pct := (ir["items"] as Dictionary)[item] as float
	_check("exact X3 = 100 %% (%.9f)" % pct, absf(pct - 100.0) < 1.0e-7)
	# the snapshot ratio of the same period
	var made := (l1["made"] as float) - ((led0[item] as Dictionary)["made"] as float)
	var snap := EconWindows.item_ratios({item: made}, {item: 0.0}, {item: l1["nominal"] as float})
	_check("snapshot X3 of the same period stays under 95 %% (%.1f)" % ((snap["items"] as Dictionary)[item] as float), ((snap["items"] as Dictionary)[item] as float) < 95.0)
	# conservation is untouched by the new ledger keys
	var flight := {}
	var start := {item: 72.0}
	var cons := EconWindows.conservation_error(start, {item: stock}, flight, led1)
	_check("conservation_error ignores the exact keys (" + String.num_scientific(cons) + ")", cons < 1.0e-9)
	# a starved line is not counted as full: no crew
	var e2 := _hand_hub(item, 24.0, 6.0)
	var d2 := e2.sites[5] as EconSiteDef
	d2.crew_h = 10.0
	((e2.site_state[5] as Dictionary)["stock"] as Dictionary)[Economy.SUPPLIES] = 0.0
	d2.targets[Economy.SUPPLIES] = 10.0
	d2.caps[Economy.SUPPLIES] = 20.0
	((e2.site_state[5] as Dictionary)["stock"] as Dictionary)[item] = 0.0
	var l2a := e2.ledger()
	e2._step_site(5, 480.0, 1.0)
	var ir2 := EconWindows.item_ratios_exact(l2a, e2.ledger())
	var pct2 := (ir2["items"] as Dictionary).get(item, -1.0) as float
	_check("a hub without crew supplies is starved, not full: exact X3 = 0 (%.3f)" % pct2, absf(pct2) < 1.0e-9)


# --- step 3: route cache v2 ---------------------------------------------------------------------------

func _test_routes_v2() -> void:
	_with_knobs({"econ_routes_v2": true}, _routes_v2_body)
	# default off: the first tick builds at most one entry (the old budget)
	var sim := _sim(3)
	_step(sim, 0)
	_check("off: the first tick builds at most one route entry (%d)" % sim.econ._route_cache.size(), sim.econ._route_cache.size() <= 1)


func _routes_v2_body() -> void:
	var sim := _sim(3)
	var e := sim.econ
	var tu := Tuning.g()
	_step(sim, 0)
	var with_needs: Array[int] = []
	for sid: int in e.sites:
		if not (e._needs[sid] as Array[String]).is_empty():
			with_needs.append(sid)
	var missing := 0
	for sid in with_needs:
		if not e._route_cache.has(sid):
			missing += 1
	_check("on: after tick 1 every consumer with needs has its route entry (%d of %d)" % [with_needs.size() - missing, with_needs.size()],
			missing == 0 and with_needs.size() > 50, str(missing))
	# flip a core (its specialist lines, hence the producer lists, change) through the live path
	var flipped := -1
	var new_owner := ""
	for sid: int in e.sites:
		var d := e.sites[sid] as EconSiteDef
		if d.kind == "core" and d.owner != "":
			flipped = sid
			new_owner = "shipwrights" if d.owner != "shipwrights" else "cranefolk"
			break
	_check("test setup: a core to flip exists", flipped >= 0)
	var before_n := e._route_cache.size()
	e._blocked_route[4242] = true
	SimTerritory.flip(sim, flipped, new_owner)
	e._check_owners(sim, [flipped] as Array[int])
	_check("a flip keeps most of the route cache (%d of %d entries)" % [e._route_cache.size(), before_n],
			e._route_cache.size() >= before_n / 2 and not e._route_cache.is_empty())
	_check("a flip keeps the blocked flags (not cleared)", e._blocked_route.get(4242, false) as bool)
	# a save written right after the flip, loaded; both run 2 h
	var d := JSON.parse_string(JSON.stringify(e.to_dict())) as Dictionary
	var owners := {}
	for info in sim.galaxy.systems:
		owners[info.id] = info.faction
	var e3 := EconSim.from_dict(d, sim.galaxy, owners, e.t)
	_check("resume after a flip: fingerprint equal right after the load", e.fingerprint() == e3.fingerprint())
	var first := -1
	for k in range(1, 721):
		var ctx := {"now": _now(k), "home_offers": {}}
		e.step(sim, ctx)
		e3.step(sim, ctx)
		if first < 0 and (k < 40 or k % 20 == 0) and e.fingerprint() != e3.fingerprint():
			first = k
	_check("resume after a flip: 2 h later both runs hash alike (first divergence tick %d)" % first, first < 0 and e.fingerprint() == e3.fingerprint())
	# the cache holds what a full rebuild builds
	var kept := {}
	for c: int in e._route_cache:
		kept[c] = _rows_json(e._route_cache[c] as Dictionary)
	var differs := 0
	for c: int in kept:
		e._build_routes(sim, c, tu)
		if _rows_json(e._route_cache[c] as Dictionary) != kept[c]:
			differs += 1
	_check("after the flip the cached rows equal a full rebuild's rows (%d of %d differ)" % [differs, kept.size()], differs == 0 and kept.size() > 50)
	var lack := 0
	for sid: int in e.sites:
		if not (e._needs[sid] as Array[String]).is_empty() and not e._route_cache.has(sid):
			lack += 1
	_check("no consumer with needs lacks a cache entry after the flip tick (%d)" % lack, lack == 0)


# --- step 4: honest blocked flag ----------------------------------------------------------------------

## A consumer, an item it needs and two rows with different producers where the first row passes a system the second does not.
func _find_pair(e: EconSim) -> Dictionary:
	for c: int in e._route_cache:
		var routes := e._route_cache[c] as Dictionary
		for item: String in routes:
			var rows := routes[item] as Array
			if rows.size() < 2 or not (e.sites[c] as EconSiteDef).line_of(item).is_empty():
				continue
			var p1 := (rows[0] as Dictionary)["path"] as Array[int]
			var p2 := (rows[1] as Dictionary)["path"] as Array[int]
			for i in range(1, p1.size() - 1):
				if not p2.has(p1[i]):
					var all_ok := true
					for r: Dictionary in rows:
						all_ok = all_ok and (r["path"] as Array[int]).size() >= 2
					if all_ok:
						return {"c": c, "item": item, "x": p1[i], "rows": rows}
	return {}


func _test_blocked_v2() -> void:
	for v2: bool in [true, false]:
		_with_knobs({"econ_blocked_v2": v2, "econ_routes_v2": true}, _blocked_body.bind(v2))


func _blocked_body(v2: bool) -> void:
	var sim := _sim(3)
	var e := sim.econ
	var tu := Tuning.g()
	_step(sim, 0)
	var pair := _find_pair(e)
	_check("test setup: a consumer with two differing routes exists", not pair.is_empty())
	if pair.is_empty():
		return
	var c := pair["c"] as int
	var item := pair["item"] as String
	var idx := Economy.ITEMS.find(item)
	var rows := pair["rows"] as Array
	# nothing is spare, the need is below target
	for r: Dictionary in rows:
		((e.site_state[r["p"] as int] as Dictionary)["stock"] as Dictionary)[item] = 0.0
	((e.site_state[c] as Dictionary)["stock"] as Dictionary)[item] = 0.0
	var key := c * 16 + idx
	# every one of its rows is one the owner could use unless a system on it is blocked: block a system of the first row only
	e._blocked_route.erase(key)
	e.lab_mod = {"blocked": {pair["x"] as int: true}}
	e._dispatch(sim, 100.0, [c] as Array[int], tu)
	var open_flag := e.is_blocked(c, item)
	e.lab_mod = {"blocked": {c: true}}
	e._dispatch(sim, 100.0, [c] as Array[int], tu)
	var all_flag := e.is_blocked(c, item)
	e.lab_mod = {}
	if v2:
		_check("v2: one row blocked, one open, none spare: flag false", not open_flag)
		_check("v2: every row blocked, none spare: flag true", all_flag)
	else:
		_check("off: no producer spare, the flag is never set (old behaviour)", not open_flag and not all_flag)


# --- step 7: start surplus ----------------------------------------------------------------------------

func _first_shipment_s(sim: FactionSim, ticks: int) -> float:
	for k in ticks:
		_step(sim, k)
		if not sim.econ.shipments.is_empty():
			return _now(k)
	return -1.0


func _test_start_surplus() -> void:
	# off: nothing ships in the first hour (dg1 point 4: ~84 min)
	var sim0 := _sim(1)
	_check("off: no shipment in the first hour", _first_shipment_s(sim0, 360) < 0.0)
	_with_knobs({"econ_start_surplus": 1.0, "econ_routes_v2": true}, _start_surplus_body)


func _start_surplus_body() -> void:
	var tu := Tuning.g()
	var worst_first := 0.0
	var max_flight := 0
	var cons_worst := 0.0
	for sd: int in [1, 2, 3]:
		var sim := _sim(sd)
		var e := sim.econ
		var start := EconWindows._stock_sum(e)
		var first := -1.0
		for k in 720:
			_step(sim, k)
			max_flight = maxi(max_flight, e.shipments.size())
			if first < 0.0 and not e.shipments.is_empty():
				first = _now(k)
		_check("on: seed %d sends its first shipment in under 600 s (%.0f s)" % [sd, first], first > 0.0 and first < 600.0)
		worst_first = maxf(worst_first, first)
		cons_worst = maxf(cons_worst, EconWindows.conservation_error(start, EconWindows._stock_sum(e), EconWindows._flight_sum(e), e.ledger()))
	_check("on: shipments in flight stay under the cap of %d (max %d)" % [tu.econ_max_shipments, max_flight], max_flight <= tu.econ_max_shipments and max_flight > 0)
	_check("on: conservation over 2 h on 3 seeds (%s)" % String.num_scientific(cons_worst), cons_worst <= 1.0e-6)
	# the start state: a made item with a surplus holds target + load, a pure consumer item holds its target, nothing above the cap
	var sim2 := _sim(1)
	var e2 := sim2.econ
	var above := 0
	var at_target := 0
	var over_cap := 0
	for sid: int in e2.sites:
		var d := e2.sites[sid] as EconSiteDef
		for it in d.items():
			var v := e2.stock(sid, it)
			if d.made_rate(it) > 0.0 and d.surplus_rate(it) > 0.0:
				if v > (d.targets[it] as float) + 1.0e-9:
					above += 1
			elif absf(v - (d.targets[it] as float)) < 1.0e-9:
				at_target += 1
			if v > (d.caps[it] as float) + 1.0e-9:
				over_cap += 1
	_check("on: producers start above target (%d), consumer items at target (%d), nothing over the cap (%d)" % [above, at_target, over_cap], above > 20 and at_target > 20 and over_cap == 0)
	# a flip rebuild does not hand out the start surplus again
	var flipped := -1
	for sid: int in e2.sites:
		if (e2.sites[sid] as EconSiteDef).kind == "core":
			flipped = sid
			break
	var item := ""
	for it in (e2.sites[flipped] as EconSiteDef).items():
		var dd := e2.sites[flipped] as EconSiteDef
		if dd.made_rate(it) > 0.0 and dd.surplus_rate(it) > 0.0:
			item = it
			break
	e2.site_state[flipped]["stock"][item] = (e2.sites[flipped] as EconSiteDef).targets[item]
	SimTerritory.flip(sim2, flipped, "shipwrights" if (e2.sites[flipped] as EconSiteDef).owner != "shipwrights" else "cranefolk")
	e2._check_owners(sim2, [flipped] as Array[int])
	_check("a flip keeps the stock it finds (no new start surplus)", absf(e2.stock(flipped, item) - e2.target(flipped, item)) < 1.0e-9 or e2.stock(flipped, item) <= e2.target(flipped, item) + 1.0e-9)


# --- step 8: producer-side serving --------------------------------------------------------------------

const SERVE_KNOBS := {"econ_routes_v2": true, "econ_serve_v2": true, "econ_start_surplus": 1.0}


## The index agrees with the cache both ways: every row of a cached entry is listed under its producer, every listed consumer has such a row.
func _index_errors(e: EconSim) -> int:
	var bad := 0
	for c: int in e._route_cache:
		var entry := e._route_cache[c] as Dictionary
		for item: String in entry:
			var idx := e._idx[item] as int
			for row: Dictionary in entry[item] as Array:
				var list := e._served_by.get(EconSim._key(row["p"] as int, idx), [] as Array[int]) as Array[int]
				if not list.has(c):
					bad += 1
	for key: int in e._served_by:
		var idx := key % 16
		var p := key / 16
		for c in e._served_by[key] as Array[int]:
			var found := false
			var entry := e._route_cache.get(c, {}) as Dictionary
			for row: Dictionary in entry.get(Economy.ITEMS[idx], []) as Array:
				if (row["p"] as int) == p:
					found = true
			if not found:
				bad += 1
	return bad


## A producer with at least `n` open-path consumers for one item that none of them makes: {"p", "item", "idx", "list"}.
func _find_served(sim: FactionSim, n: int) -> Dictionary:
	var e := sim.econ
	var keys: Array = e._served_by.keys()
	keys.sort()
	for key: int in keys:
		var idx := key % 16
		var p := key / 16
		var item := Economy.ITEMS[idx]
		var dp := e.sites[p] as EconSiteDef
		var ok: Array[int] = []
		for c in e._served_by[key] as Array[int]:
			var dc := e.sites[c] as EconSiteDef
			if dc.made_rate(item) > 0.0 or not dc.targets.has(item) or not dp.loads.has(item):
				continue
			var path: Array[int] = []
			for row: Dictionary in (e._route_cache[c] as Dictionary)[item] as Array:
				if (row["p"] as int) == p:
					path = row["path"] as Array[int]
			if path.size() >= 2 and not e._path_blocked(sim, dp.owner, path):
				ok.append(c)
		if ok.size() >= n:
			return {"p": p, "item": item, "idx": idx, "list": ok}
	return {}


func _set_ratio(e: EconSim, c: int, item: String, r: float) -> void:
	var st := (e.site_state[c] as Dictionary)["stock"] as Dictionary
	st[item] = r * ((e.sites[c] as EconSiteDef).targets[item] as float)
	e._inbound.erase(EconSim._key(c, e._idx[item] as int))


func _test_serve_v2() -> void:
	_with_knobs(SERVE_KNOBS, _serve_v2_body)
	# off: the pass does not run and the index stays empty
	var sim := _sim(3)
	for k in 30:
		_step(sim, k)
	_check("off: no reverse index is kept", sim.econ._served_by.is_empty())


func _serve_v2_body() -> void:
	var sim := _sim(2)
	var e := sim.econ
	var tu := Tuning.g()
	for k in 3:
		_step(sim, k)
	_check("index agrees with the route cache after 3 ticks (%d errors, %d lists)" % [_index_errors(e), e._served_by.size()], _index_errors(e) == 0 and e._served_by.size() > 20)
	var f := _find_served(sim, 3)
	_check("test setup: a producer with three open consumers of one item exists", not f.is_empty())
	if f.is_empty():
		return
	var p := f["p"] as int
	var item := f["item"] as String
	var list := f["list"] as Array[int]
	var a := list[0]
	var b := list[1]
	var c3 := list[2]
	var dp := e.sites[p] as EconSiteDef
	# everybody else on the list is full; the producer has two loads spare and a free dock
	for c in e._served_by[EconSim._key(p, f["idx"] as int)] as Array[int]:
		_set_ratio(e, c, item, 1.0)
	((e.site_state[p] as Dictionary)["stock"] as Dictionary)[item] = (dp.targets[item] as float) + 2.0 * (dp.loads[item] as float)
	var stepped: Array[int] = [p]
	# 1. lowest ratio wins: a 0.0, b 0.95
	for pair: Array in [[a, 0.0, b, 0.95], [a, 0.95, b, 0.0], [a, 0.4, b, 0.4]]:
		var x := pair[0] as int
		var y := pair[2] as int
		_set_ratio(e, x, item, pair[1] as float)
		_set_ratio(e, y, item, pair[3] as float)
		_set_ratio(e, c3, item, 1.0)
		e.shipments.clear()
		e._outbound.erase(p)
		e._inbound.clear()
		var before := e.shipments.size()
		e._serve(sim, 100.0, stepped, tu)
		var to := -1
		if e.shipments.size() > before:
			to = e.shipments[e.shipments.size() - 1]["to_sid"] as int
		var want := x if (pair[1] as float) < (pair[3] as float) or ((pair[1] as float) == (pair[3] as float) and x < y) else y
		_check("serve: ratios %.2f / %.2f go to the lower one, ties to the lower sid (to %d, want %d)" % [pair[1], pair[3], to, want], to == want)
		# put the stock back for the next case
		((e.site_state[p] as Dictionary)["stock"] as Dictionary)[item] = (dp.targets[item] as float) + 2.0 * (dp.loads[item] as float)
	# 2. one load per (producer, item) per step, even with a spare for two
	e.shipments.clear()
	e._outbound.erase(p)
	_set_ratio(e, a, item, 0.0)
	_set_ratio(e, b, item, 0.0)
	e._inbound.clear()
	e._serve(sim, 100.0, stepped, tu)
	_check("serve: one load per producer and item per step (%d)" % e.shipments.size(), e.shipments.size() == 1)
	# 3. a full dock serves nobody
	e.shipments.clear()
	e._outbound[p] = 99
	e._serve(sim, 100.0, stepped, tu)
	_check("serve: a producer with no free dock slot ships nothing", e.shipments.is_empty())
	e._outbound.erase(p)
	# 4. a producer without a spare load serves nobody
	((e.site_state[p] as Dictionary)["stock"] as Dictionary)[item] = dp.targets[item]
	e._serve(sim, 100.0, stepped, tu)
	_check("serve: a producer at target ships nothing", e.shipments.is_empty())
	# 5. the cap of shipments holds
	((e.site_state[p] as Dictionary)["stock"] as Dictionary)[item] = (dp.targets[item] as float) + 2.0 * (dp.loads[item] as float)
	var full: Array[Dictionary] = []
	for i in tu.econ_max_shipments:
		full.append({"id": -i})
	var saved := e.shipments
	e.shipments = full
	e._serve(sim, 100.0, stepped, tu)
	_check("serve: nothing leaves at the shipment cap", e.shipments.size() == tu.econ_max_shipments)
	e.shipments = saved
	# 6. the consumer that makes the item itself is skipped
	var maker := -1
	for c in e._served_by[EconSim._key(p, f["idx"] as int)] as Array[int]:
		if (e.sites[c] as EconSiteDef).made_rate(item) > 0.0:
			maker = c
			break
	if maker >= 0:
		e.shipments.clear()
		_set_ratio(e, maker, item, 0.0)
		for c in list:
			_set_ratio(e, c, item, 1.0)
		e._serve(sim, 100.0, stepped, tu)
		_check("serve: a consumer that makes the item is not served", e.shipments.is_empty())
	# 7. a flip keeps the index equal to the cache; the run keeps the laws
	var flipped := -1
	for sid: int in e.sites:
		if (e.sites[sid] as EconSiteDef).kind == "core":
			flipped = sid
			break
	SimTerritory.flip(sim, flipped, "shipwrights" if (e.sites[flipped] as EconSiteDef).owner != "shipwrights" else "cranefolk")
	e._check_owners(sim, [flipped] as Array[int])
	_step(sim, 4)
	_check("after a flip the index still agrees with the cache (%d errors)" % _index_errors(e), _index_errors(e) == 0)
	# resume + conservation + caps over 3 h on a fresh world
	var sim2 := _sim(4)
	var e2 := sim2.econ
	var start := EconWindows._stock_sum(e2)
	var over := 0
	var flight_max := 0
	for k in 1080:
		_step(sim2, k)
		flight_max = maxi(flight_max, e2.shipments.size())
		if k % 60 == 0:
			for sid: int in e2.sites:
				var d2 := e2.sites[sid] as EconSiteDef
				for it in d2.items():
					if e2.stock(sid, it) > (d2.caps[it] as float) + 1.0e-6:
						over += 1
	_check("3 h with serving: no stock above its cap (%d), shipments <= cap (max %d)" % [over, flight_max], over == 0 and flight_max <= tu.econ_max_shipments)
	var cons := EconWindows.conservation_error(start, EconWindows._stock_sum(e2), EconWindows._flight_sum(e2), e2.ledger())
	_check("3 h with serving: conservation (%s)" % String.num_scientific(cons), cons <= 1.0e-6)
	var d := JSON.parse_string(JSON.stringify(e2.to_dict())) as Dictionary
	var owners := {}
	for info in sim2.galaxy.systems:
		owners[info.id] = info.faction
	var e3 := EconSim.from_dict(d, sim2.galaxy, owners, e2.t)
	_check("resume with serving: fingerprint equal after the load", e2.fingerprint() == e3.fingerprint())
	var first := -1
	for k in range(1081, 1441):
		var ctx := {"now": _now(k), "home_offers": {}}
		e2.step(sim2, ctx)
		e3.step(sim2, ctx)
		if first < 0 and (k < 1120 or k % 20 == 0) and e2.fingerprint() != e3.fingerprint():
			first = k
	_check("resume with serving: 1 h later both runs hash alike (first divergence %d)" % first, first < 0 and e2.fingerprint() == e3.fingerprint())


# --- arrival cap ----------------------------------------------------------------------------------------

func _arrive_into_full_hub(on: bool) -> Dictionary:
	var item := Economy.ITEMS[0]
	var out := {}
	_with_knobs({"econ_arrival_cap": on}, func() -> void:
		var e := _hand_hub(item, 24.0, 6.0)
		((e.site_state[5] as Dictionary)["stock"] as Dictionary)[item] = 60.0
		var s := {"id": 1, "item": item, "units": 30.0, "owner": "", "from_sid": 9, "to_sid": 5, "route": [9, 5] as Array[int],
			"hop": 0, "enter": 0.0, "leave": 1.0, "in": true, "roll": false}
		e._book(s, 1.0)
		e._arrive(s)
		out["stock"] = e.stock(5, item)
		out["lost"] = ((e.ledger()[item] as Dictionary)["lost"] as float))
	return out


func _test_arrival_cap() -> void:
	var off := _arrive_into_full_hub(false)
	var on := _arrive_into_full_hub(true)
	_check("off: a load arriving at a nearly full site lifts it above the cap (%.1f of 72)" % (off["stock"] as float), (off["stock"] as float) > 72.0)
	_check("on: the same load is clipped at the cap (%.1f)" % (on["stock"] as float), absf((on["stock"] as float) - 72.0) < 1.0e-9)
	_check("on: the excess is written off (lost %.1f, expected 18)" % (on["lost"] as float), absf((on["lost"] as float) - 18.0) < 1.0e-9)
	_check("off: nothing is written off (lost %.1f)" % (off["lost"] as float), absf(off["lost"] as float) < 1.0e-9)


# --- balance of the v3 arm ------------------------------------------------------------------------------

## balance_report of one seed at the founder state, without coverage: {"errors", "ratio", "f"}.
func _balance_of(sd: int) -> Dictionary:
	var g := Galaxy.generate(sd, Factions.all())
	var owners := {}
	for info in g.systems:
		owners[info.id] = info.faction
	var f := EconSites.balance(g, owners)
	var rep := EconSites.balance_report(EconSites.build(g, owners, f), f)
	return {"errors": rep["errors"], "ratio": rep["ratio"], "f": rep["f"]}


## The shipped margin is 1.25 (decisions 2026-12-14 ES1 items 4 and 13, decided at S13: option A by the main session on the measurement), so
## the balance band of Decision 2 is S/D 1.15-1.30 and the E0 target f <= 3 became `EconSites.F_TARGET` 3.75 (largest f on seeds 1-32:
## kristallerz 3.744, seed 21). This pins it: the v3 arm and the shipped defaults agree on the margin, the balance report has no error on
## seeds 1-32, every item sits at S/D 1.25, the largest f is kristallerz and lies in (3.5, 3.75], and the margin 1.10 is a band error.
func _test_v3_balance() -> void:
	var arm := (((LabKnobs.schema().get("arms", {}) as Dictionary).get("v3", {}) as Dictionary).get("tuning", {}) as Dictionary)
	_check("v3 balance: the arm and the shipped default both say econ_margin 1.25", absf((arm.get("econ_margin", 0.0) as float) - 1.25) < 1.0e-9
			and absf(Tuning.g().econ_margin - 1.25) < 1.0e-9)
	_check("v3 balance: band 1.15-1.30 and E0 target 3.75", is_equal_approx(EconSites.BAND_LO, 1.15) and is_equal_approx(EconSites.BAND_HI, 1.30)
			and is_equal_approx(EconSites.F_TARGET, 3.75))
	var bad := PackedStringArray()
	var fmax := 0.0
	var fmax_item := ""
	var lo := 9.0
	var hi := 0.0
	for sd in range(1, 33):
		var r := _balance_of(sd)
		for e in r["errors"] as PackedStringArray:
			bad.append("seed %d: %s" % [sd, e])
		for it in Economy.ITEMS:
			lo = minf(lo, (r["ratio"] as Dictionary)[it] as float)
			hi = maxf(hi, (r["ratio"] as Dictionary)[it] as float)
			var fv := (r["f"] as Dictionary)[it] as float
			if fv > fmax:
				fmax = fv
				fmax_item = it
	_check("v3 balance: seeds 1-32 have no balance error at the shipped defaults", bad.is_empty(), "; ".join(bad.slice(0, 3)))
	_check("v3 balance: every item at S/D %.3f-%.3f (all 1.25)" % [lo, hi], lo > 1.249 and hi < 1.251)
	_check("v3 balance: largest f on seeds 1-32 is kristallerz %.3f, in (3.5, 3.75]" % fmax, fmax_item == "kristallerz" and fmax > 3.5 and fmax <= EconSites.F_TARGET, fmax_item)
	var snap := LabKnobs.resolved()
	Tuning.g().econ_margin = 1.10
	var control_bad := PackedStringArray()
	for sd in range(1, 3):
		for e in (_balance_of(sd)["errors"] as PackedStringArray):
			control_bad.append("seed %d: %s" % [sd, e])
	LabKnobs.restore(snap)
	_check("v3 balance control: margin 1.10 (under the band) is a balance error on seed 1", not control_bad.is_empty() and control_bad[0].contains("outside 1.15-1.30"), "; ".join(control_bad.slice(0, 2)))
