extends SceneTree
## Steel plan (docs/plan-steel.md): `econ_fill_h` caps what an NPC shipment brings a consumer above its target. Off by default; each case
## switches it on and puts the default back. (A re-export rule tried beside it was measured and dropped, see decisions.md.)
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_econ_destock.gd

var _failed := 0
const AllOff := preload("res://tests/econ_all_off.gd")


const TICK_S := 10.0
const FILL := {"econ_serve_v2": true, "econ_routes_v2": true, "econ_fill_h": 2.0}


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
	## S13: these cases pin a mechanism that is off by default no longer; they run on the pre-S13 knob base (`econ_all_off.gd`) and switch their own knobs on.
	var base := AllOff.apply()
	_test_index()
	_test_fill()
	_test_off()
	LabKnobs.restore(base)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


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


func _stock_of(e: EconSim, sid: int) -> Dictionary:
	return (e.site_state[sid] as Dictionary)["stock"] as Dictionary


func _set_stock(e: EconSim, sid: int, item: String, v: float) -> void:
	_stock_of(e, sid)[item] = v
	e._inbound.erase(EconSim._key(sid, e._idx[item] as int))


## A producer with an open-path consumer of one item that does not make it: {"p", "c", "item", "idx"}.
func _find_pair(sim: FactionSim) -> Dictionary:
	var e := sim.econ
	var keys: Array = e._served_by.keys()
	keys.sort()
	for key: int in keys:
		var idx := key % 16
		var p := key / 16
		var item := Economy.ITEMS[idx]
		var dp := e.sites[p] as EconSiteDef
		if not dp.loads.has(item):
			continue
		for c in e._served_by[key] as Array[int]:
			var dc := e.sites[c] as EconSiteDef
			if dc.made_rate(item) > 0.0 or not dc.targets.has(item) or (dc.caps[item] as float) < 1.5 * (dc.targets[item] as float):
				continue
			for row: Dictionary in (e._route_cache[c] as Dictionary)[item] as Array:
				if (row["p"] as int) == p and not e._path_blocked(sim, dp.owner, row["path"] as Array[int]) and (row["path"] as Array).size() >= 2:
					return {"p": p, "c": c, "item": item, "idx": idx}
	return {}


# --- step 1: the derived index ---------------------------------------------------------------------------

func _test_index() -> void:
	_with_knobs(FILL, _index_body)


func _index_body() -> void:
	var sim := _sim(2)
	var e := sim.econ
	for k in 3:
		_step(sim, k)
	var bad := 0
	var rows := 0
	for sid: int in e.sites:
		var d := e.sites[sid] as EconSiteDef
		for item: String in e._needs[sid] as Array[String]:
			var key := EconSim._key(sid, e._idx[item] as int)
			rows += 1
			if not is_equal_approx(e._net_need.get(key, -1.0) as float, maxf(d.eaten_rate(item) - d.made_rate(item), 0.0)):
				bad += 1
	_check("index: _net_need = max(eaten - made, 0) for every need (%d rows, %d errors)" % [rows, bad], bad == 0 and rows > 20)
	# a flip keeps the index equal to the defs
	var flipped := -1
	for sid: int in e.sites:
		if (e.sites[sid] as EconSiteDef).kind == "core":
			flipped = sid
			break
	SimTerritory.flip(sim, flipped, "shipwrights" if (e.sites[flipped] as EconSiteDef).owner != "shipwrights" else "cranefolk")
	e._check_owners(sim, [flipped] as Array[int])
	_step(sim, 4)
	var bad2 := 0
	for sid: int in e.sites:
		var d := e.sites[sid] as EconSiteDef
		for item: String in e._needs[sid] as Array[String]:
			if not is_equal_approx(e._net_need.get(EconSim._key(sid, e._idx[item] as int), -1.0) as float, maxf(d.eaten_rate(item) - d.made_rate(item), 0.0)):
				bad2 += 1
	_check("index: after a flip it still agrees with the defs (%d errors)" % bad2, bad2 == 0)


# --- step 2: the fill cap ----------------------------------------------------------------------------------

func _test_fill() -> void:
	_with_knobs(FILL, _fill_body)


## Units of the one shipment a call left (or 0), looking at the shipments with an id from `first_id`.
func _units_sent(e: EconSim, first_id: int, to: int) -> float:
	var total := 0.0
	for s: Dictionary in e.shipments:
		if (s["id"] as int) >= first_id and (s["to_sid"] as int) == to:
			total += s["units"] as float
	return total


func _fill_body() -> void:
	var sim := _sim(2)
	var e := sim.econ
	var tu := Tuning.g()
	for k in 3:
		_step(sim, k)
	var f := _find_pair(sim)
	_check("test setup: a producer with a non-making consumer of the item exists", not f.is_empty())
	if f.is_empty():
		return
	var p := f["p"] as int
	var c := f["c"] as int
	var item := f["item"] as String
	var idx := f["idx"] as int
	var dp := e.sites[p] as EconSiteDef
	var dc := e.sites[c] as EconSiteDef
	var tgt := dc.targets[item] as float
	var net := 9.0
	var key := EconSim._key(c, idx)
	e._net_need[key] = net
	var have := 0.9 * tgt
	var stepped: Array[int] = [p]
	for path_name: String in ["serve", "dispatch"]:
		# a flooded producer: 10 x its cap in stock, a free dock, an empty river; the consumer sits just under its target
		e.shipments.clear()
		e._outbound.clear()
		e._inbound.clear()
		e._queue_dirty = true
		_set_stock(e, p, item, 10.0 * (dp.caps[item] as float))
		for cc: int in e._served_by.get(EconSim._key(p, idx), [] as Array[int]) as Array[int]:
			if cc != c:
				_set_stock(e, cc, item, 2.0 * (e.sites[cc] as EconSiteDef).targets[item] as float)
		_set_stock(e, c, item, have)
		for row: Dictionary in (e._route_cache[c] as Dictionary)[item] as Array:
			if (row["p"] as int) != p:
				_set_stock(e, row["p"] as int, item, 0.0)
		var first := e.next_id
		var off_cap := minf(minf(tu.econ_load, 10.0 * (dp.caps[item] as float) - (dp.targets[item] as float)), (dc.caps[item] as float) - have)
		# knob on
		if path_name == "serve":
			e._serve(sim, 100.0, stepped, tu)
		else:
			var cstep: Array[int] = [c]
			e._dispatch(sim, 100.0, cstep, tu)
		var sent := _units_sent(e, first, c)
		var want := maxf(tgt + 2.0 * net - have, tu.econ_load_floor)
		_check("fill (%s): a load to a hub with net use 9/h carries target + 2 x 9 - have = %.2f (sent %.2f; without the knob it would be %.2f)" % [path_name, want, sent, off_cap],
				absf(sent - want) < 1.0e-6 and want < off_cap)
		# knob off, same state
		for s: Dictionary in e.shipments:
			if (s["id"] as int) >= first:
				e._book(s, -1.0)
		e.shipments.clear()
		e._outbound.clear()
		_set_stock(e, p, item, 10.0 * (dp.caps[item] as float))
		_set_stock(e, c, item, have)
		var saved := tu.econ_fill_h
		tu.econ_fill_h = 0.0
		first = e.next_id
		if path_name == "serve":
			e._serve(sim, 100.0, stepped, tu)
		else:
			var cstep2: Array[int] = [c]
			e._dispatch(sim, 100.0, cstep2, tu)
		var sent_off := _units_sent(e, first, c)
		tu.econ_fill_h = saved
		_check("fill (%s): with the knob at 0 the same state ships min(load, spare, room) = %.2f (sent %.2f)" % [path_name, off_cap, sent_off], absf(sent_off - off_cap) < 1.0e-6)
		for s: Dictionary in e.shipments:
			if (s["id"] as int) >= first:
				e._book(s, -1.0)
	# a pure consumer (it makes nothing: net use = eats, 4/h here): at most target + 2 x eats - have
	var eats := 4.0
	e._net_need[key] = eats
	e.shipments.clear()
	e._outbound.clear()
	e._inbound.clear()
	_set_stock(e, p, item, 10.0 * (dp.caps[item] as float))
	_set_stock(e, c, item, 0.5 * tgt)
	var first2 := e.next_id
	e._serve(sim, 100.0, stepped, tu)
	var sent2 := _units_sent(e, first2, c)
	var want2 := minf(maxf(tgt + 2.0 * eats - 0.5 * tgt, tu.econ_load_floor), minf(tu.econ_load, (dc.caps[item] as float) - 0.5 * tgt))
	_check("fill: the pure-consumer case is a real cut (want %.2f < 150)" % want2, want2 < tu.econ_load)
	_check("fill: a pure consumer gets at most target + 2 x eats - have, within the old limits (sent %.2f, want %.2f)" % [sent2, want2], absf(sent2 - want2) < 1.0e-6)
	# just under target: the cap is target + 2 x net use - have
	e.shipments.clear()
	e._outbound.clear()
	e._inbound.clear()
	e._net_need[key] = 9.0
	_set_stock(e, c, item, tgt - 0.5)
	_set_stock(e, p, item, 10.0 * (dp.caps[item] as float))
	var first3 := e.next_id
	e._serve(sim, 100.0, stepped, tu)
	_check("fill: a consumer just under target still gets a load of target + 2 x 9 - have = 18.5", absf(_units_sent(e, first3, c) - 18.5) < 1.0e-6, str(_units_sent(e, first3, c)))
	# a 3 h run keeps the laws
	var sim2 := _sim(4)
	var e2 := sim2.econ
	var start := EconWindows._stock_sum(e2)
	var over := 0
	for k in 1080:
		_step(sim2, k)
		if k % 60 == 0:
			for sid: int in e2.sites:
				var d2 := e2.sites[sid] as EconSiteDef
				for it in d2.items():
					if e2.stock(sid, it) > (d2.caps[it] as float) + 1.0e-6:
						over += 1
	var cons := EconWindows.conservation_error(start, EconWindows._stock_sum(e2), EconWindows._flight_sum(e2), e2.ledger())
	_check("3 h with fill: no stock above its cap (%d), conservation %s" % [over, String.num_scientific(cons)], over == 0 and cons < 1.0e-9)


func _econ_hash_24h(seed_value: int) -> int:
	var sim := _sim(seed_value)
	for k in 8640:
		_step(sim, k)
	return sim.econ.fingerprint()


func _test_off() -> void:
	# determinism: the same seed twice with the fill cap on gives the same econ hash after 24 h, and it differs from the run with the knob off
	var h1 := [0]
	var h2 := [0]
	_with_knobs(FILL, func() -> void: h1[0] = _econ_hash_24h(5))
	_with_knobs(FILL, func() -> void: h2[0] = _econ_hash_24h(5))
	var hoff := [0]
	_with_knobs({"econ_serve_v2": true, "econ_routes_v2": true}, func() -> void: hoff[0] = _econ_hash_24h(5))
	_check("determinism: fill on, seed 5, 24 h twice: equal hash (%x / %x)" % [h1[0], h2[0]], h1[0] == h2[0])
	_check("with the fill cap on the world differs from the one with it off (%x vs %x)" % [h1[0], hoff[0]], h1[0] != hoff[0])
