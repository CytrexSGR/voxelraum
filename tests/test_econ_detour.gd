extends SceneTree
## Steel plan step 9 (docs/plan-steel.md): `econ_detour` lets a consumer that is below target and has a blocked route look past its cached suppliers for a
## producer that a breadth-first search around the blocked systems reaches. Off by default; each case switches it on and puts the default back.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_econ_detour.gd

var _failed := 0
const AllOff := preload("res://tests/econ_all_off.gd")


const TICK_S := 10.0
const OFF := {"econ_serve_v2": true, "econ_routes_v2": true, "econ_blocked_v2": true}
const ON := {"econ_serve_v2": true, "econ_routes_v2": true, "econ_blocked_v2": true, "econ_detour": true}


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
	_with_knobs(ON, _detour_body)
	_with_knobs(ON, _owner_body)
	_with_knobs(ON, _run_body)
	_test_off()
	LabKnobs.restore(base)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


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


func _set_stock(e: EconSim, sid: int, item: String, v: float) -> void:
	((e.site_state[sid] as Dictionary)["stock"] as Dictionary)[item] = v
	e._inbound.erase(EconSim._key(sid, e._idx[item] as int))


## A consumer c of `item` with a cached row (every producer in reach is one: `econ_supplier_mode` 1) whose path, producer first, has an inner system `block`
## and whose producer p a search around `block` still reaches: {"c", "item", "idx", "p", "block"}.
func _find(sim: FactionSim) -> Dictionary:
	var e := sim.econ
	var tu := Tuning.g()
	var cs: Array = e.sites.keys()
	cs.sort()
	for c: int in cs:
		if not (e._needs.get(c, []) as Array).is_empty() and not e._route_cache.has(c):
			e._build_routes(sim, c, tu)
		if not e._route_cache.has(c):
			continue
		var dc := e.sites[c] as EconSiteDef
		for item: String in e._needs.get(c, []) as Array[String]:
			if dc.made_rate(item) > 0.0 or not dc.targets.has(item):
				continue
			var idx := e._idx[item] as int
			var rows := (e._route_cache[c] as Dictionary)[item] as Array
			for row: Dictionary in rows:
				var path := row["path"] as Array[int]
				if path.size() < 3:
					continue
				var block := path[1]
				if block == c or e._path_blocked(sim, (e.sites[row["p"] as int] as EconSiteDef).owner, path):
					continue	# a path that a war already blocks is not the case under test
				var r := EconRoutes.new()
				e.lab_mod = {"blocked": {block: true}}
				r.bfs_avoid(sim, c, tu.econ_route_hops, func(sys: int) -> bool: return e._hostile(sim, dc.owner, sys))
				e.lab_mod = {}
				var p := row["p"] as int
				if r.hops(p) >= 1 and (e.sites[p] as EconSiteDef).loads.has(item):
					return {"c": c, "item": item, "idx": idx, "p": p, "block": block}
	return {}


## Every producer of `item` except `keep` is empty (never spare), the others are untouched.
func _drain_producers(e: EconSim, item: String, keep: Array) -> void:
	for q: int in e._producers[item] as Array[int]:
		if not keep.has(q):
			_set_stock(e, q, item, 0.0)


func _launch_from(e: EconSim, first_id: int, to: int) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for sh: Dictionary in e.shipments:
		if (sh["id"] as int) >= first_id and (sh["to_sid"] as int) == to:
			out.append(sh)
	return out


func _detour_body() -> void:
	var sim := _sim(2)
	var e := sim.econ
	var tu := Tuning.g()
	for k in 3:
		_step(sim, k)
	var f := _find(sim)
	_check("test setup: a consumer with a blocked row and a detour producer exists", not f.is_empty())
	if f.is_empty():
		return
	var c := f["c"] as int
	var item := f["item"] as String
	var p := f["p"] as int
	var block := f["block"] as int
	var dc := e.sites[c] as EconSiteDef
	var dp := e.sites[p] as EconSiteDef
	var tgt := dc.targets[item] as float
	var stepped: Array[int] = [c]
	e.shipments.clear()
	e._outbound.clear()
	e._inbound.clear()
	_drain_producers(e, item, [p])
	_set_stock(e, c, item, 0.2 * tgt)
	_set_stock(e, p, item, (e.sites[p] as EconSiteDef).targets[item] as float + 150.0)
	# the blockade closes the row of p
	e.lab_mod = {"blocked": {block: true}}
	tu.econ_detour = false
	var first := e.next_id
	e._dispatch(sim, 100.0, stepped, tu)
	_check("detour off: the blocked row sends nothing (%d shipments to c)" % _launch_from(e, first, c).size(), _launch_from(e, first, c).is_empty())
	tu.econ_detour = true
	e.shipments.clear()
	e._outbound.clear()
	e._inbound.clear()
	first = e.next_id
	e._dispatch(sim, 100.0, stepped, tu)
	var sent := _launch_from(e, first, c)
	_check("detour on: one load reaches c from p = %d by another path (%d loads)" % [p, sent.size()], sent.size() == 1 and (sent[0]["from_sid"] as int) == p)
	if sent.size() == 1:
		var path := sent[0]["route"] as Array
		var clean := true
		for sys: int in path:
			if sys == block:
				clean = false
		_check("detour on: the path avoids the blocked system %d" % block, clean and not e._path_blocked(sim, dp.owner, path as Array[int]))
		_check("detour on: the load is at most econ_load and room-limited (%.2f)" % (sent[0]["units"] as float), (sent[0]["units"] as float) <= tu.econ_load + 1.0e-9 and (sent[0]["units"] as float) >= tu.econ_load_floor)
	# no blockade: the knob changes nothing (same shipments as with it off)
	e.lab_mod = {}
	var shape := func() -> Array:
		e.shipments.clear()
		e._outbound.clear()
		e._inbound.clear()
		_set_stock(e, c, item, 0.2 * tgt)
		_set_stock(e, p, item, (e.sites[p] as EconSiteDef).targets[item] as float + 150.0)
		var first_id := e.next_id
		e._dispatch(sim, 100.0, stepped, tu)
		var out: Array = []
		for sh: Dictionary in e.shipments:
			if (sh["id"] as int) >= first_id:
				out.append([sh["from_sid"], sh["to_sid"], snappedf(sh["units"] as float, 0.0001)])
		return out
	tu.econ_detour = true
	var open_on := shape.call() as Array
	tu.econ_detour = false
	var open_off := shape.call() as Array
	tu.econ_detour = true
	_check("detour: without a blockade the knob changes nothing (%s vs %s)" % [str(open_on), str(open_off)], open_on == open_off)
	# the consumer itself blockaded: nothing is sent to it
	e.lab_mod = {"blocked": {c: true}}
	e.shipments.clear()
	e._outbound.clear()
	e._inbound.clear()
	_set_stock(e, c, item, 0.2 * tgt)
	first = e.next_id
	e._dispatch(sim, 100.0, stepped, tu)
	_check("detour: a blockaded consumer is sent nothing (%d)" % _launch_from(e, first, c).size(), _launch_from(e, first, c).is_empty())
	# a producer without a free dock slot sends nothing
	e.lab_mod = {"blocked": {block: true}}
	e.shipments.clear()
	e._outbound.clear()
	e._outbound[p] = 99
	e._inbound.clear()
	_set_stock(e, c, item, 0.2 * tgt)
	first = e.next_id
	e._dispatch(sim, 100.0, stepped, tu)
	_check("detour: a producer without a free dock slot sends nothing (%d)" % _launch_from(e, first, c).size(), _launch_from(e, first, c).is_empty())
	e._outbound.clear()
	e.lab_mod = {}


## An independent consumer c (owner "") with a cached row from a faction producer p (owner F) whose path, producer first, has an inner system owned by another
## faction G, and a search around the systems hostile to F (once F is at war with G) still reaches p: {"c", "item", "idx", "p", "own", "foe"}. The war is not set here.
func _find_owner(sim: FactionSim) -> Dictionary:
	var e := sim.econ
	var tu := Tuning.g()
	var cs: Array = e.sites.keys()
	cs.sort()
	for c: int in cs:
		var dc := e.sites[c] as EconSiteDef
		if dc.owner != "":
			continue
		if not (e._needs.get(c, []) as Array).is_empty() and not e._route_cache.has(c):
			e._build_routes(sim, c, tu)
		if not e._route_cache.has(c):
			continue
		for item: String in e._needs.get(c, []) as Array[String]:
			if dc.made_rate(item) > 0.0 or not dc.targets.has(item):
				continue
			for row: Dictionary in (e._route_cache[c] as Dictionary)[item] as Array:
				var p := row["p"] as int
				var dp := e.sites[p] as EconSiteDef
				var path := row["path"] as Array[int]
				if path.size() < 3 or not e._faction_owner(dp.owner) or not dp.loads.has(item):
					continue
				for i in range(1, path.size() - 1):
					var g := sim.owner(path[i])
					if g == "" or g == dp.owner or not e._faction_owner(g):
						continue
					_set_war(sim, dp.owner, g, true)
					var r := EconRoutes.new()
					r.bfs_avoid(sim, c, tu.econ_route_hops, func(sys: int) -> bool: return e._hostile(sim, dp.owner, sys))
					var around := r.path_from(p)
					var ok := e._path_blocked(sim, dp.owner, path) and around.size() >= 2 and not e._path_blocked(sim, dp.owner, around)
					_set_war(sim, dp.owner, g, false)
					if ok:
						return {"c": c, "item": item, "idx": e._idx[item] as int, "p": p, "own": dp.owner, "foe": g}
	return {}


func _set_war(sim: FactionSim, a: String, b: String, war: bool) -> void:
	var r := sim.relations[FactionSim.pair_key(a, b)] as Dictionary
	r["state"] = FactionSim.Rel.WAR if war else FactionSim.Rel.PEACE


## The block is the producer's owner's war, not the consumer's: an independent consumer whose only spare producer is a faction's, cut off by that faction's war with
## a system between them, is served over a path around the systems hostile to the producer's owner (docs/plan-spiral.md). Without that search the old detour
## looked around the hostile systems of the consumer (none for an independent one) and found the blocked path again.
func _owner_body() -> void:
	var sim: FactionSim = null
	var f := {}
	for seed_value: int in [2, 3, 4, 5, 6, 7, 8, 9]:
		sim = _sim(seed_value)
		for k in 3:
			_step(sim, k)
		f = _find_owner(sim)
		if not f.is_empty():
			break
	_check("test setup (owner): an independent consumer with a faction producer behind a third faction exists", not f.is_empty())
	if f.is_empty():
		return
	var e := sim.econ
	var tu := Tuning.g()
	var c := f["c"] as int
	var item := f["item"] as String
	var p := f["p"] as int
	var own := f["own"] as String
	var tgt := (e.sites[c] as EconSiteDef).targets[item] as float
	var stepped: Array[int] = [c]
	_set_war(sim, own, f["foe"] as String, true)
	var setup := func() -> void:
		e.shipments.clear()
		e._outbound.clear()
		e._inbound.clear()
		_drain_producers(e, item, [p])
		_set_stock(e, c, item, 0.2 * tgt)
		_set_stock(e, p, item, (e.sites[p] as EconSiteDef).targets[item] as float + 150.0)
	setup.call()
	tu.econ_detour = false
	var first := e.next_id
	e._dispatch(sim, 100.0, stepped, tu)
	_check("owner, detour off: the war-blocked row sends nothing (%d)" % _launch_from(e, first, c).size(), _launch_from(e, first, c).is_empty())
	tu.econ_detour = true
	setup.call()
	first = e.next_id
	var loads0 := e.detour_loads
	e._dispatch(sim, 100.0, stepped, tu)
	var sent := _launch_from(e, first, c)
	_check("owner, detour on: exactly one load from p = %d (%d loads, detour_loads +%d)" % [p, sent.size(), e.detour_loads - loads0],
			sent.size() == 1 and (sent[0]["from_sid"] as int) == p and e.detour_loads - loads0 == 1)
	if sent.size() == 1:
		var path := sent[0]["route"] as Array[int]
		var clean := true
		for sys: int in path:
			clean = clean and not e._hostile(sim, own, sys)
		_check("owner, detour on: no system of the path is hostile to the producer's owner %s (%d systems)" % [own, path.size()], clean and path.size() - 1 <= tu.econ_route_hops)
	# econ_detour_frac: the consumer holds 0.2 x target; a share of 0.1 keeps the detour off it, 0.5 serves it
	tu.econ_detour_frac = 0.1
	setup.call()
	first = e.next_id
	loads0 = e.detour_loads
	e._dispatch(sim, 100.0, stepped, tu)
	_check("owner, detour_frac 0.1, consumer at 0.2 x target: no load (%d, detour_loads +%d)" % [_launch_from(e, first, c).size(), e.detour_loads - loads0],
			_launch_from(e, first, c).is_empty() and e.detour_loads == loads0)
	tu.econ_detour_frac = 0.5
	setup.call()
	first = e.next_id
	loads0 = e.detour_loads
	e._dispatch(sim, 100.0, stepped, tu)
	_check("owner, detour_frac 0.5, consumer at 0.2 x target: one load (%d, detour_loads +%d)" % [_launch_from(e, first, c).size(), e.detour_loads - loads0],
			_launch_from(e, first, c).size() == 1 and e.detour_loads - loads0 == 1)
	tu.econ_detour_frac = 1.0
	# no way around: every neighbour of the consumer is closed, so no search reaches p
	e.lab_mod = {"blocked": {}}
	for v in sim.adjacent(c):
		((e.lab_mod["blocked"]) as Dictionary)[v] = true
	setup.call()
	first = e.next_id
	e._dispatch(sim, 100.0, stepped, tu)
	_check("owner, detour on, no path around: no load (%d)" % _launch_from(e, first, c).size(), _launch_from(e, first, c).is_empty())
	e.lab_mod = {}
	_set_war(sim, own, f["foe"] as String, false)


## 3 h through step() with a ring of systems closed: caps and the conservation law hold, the shipment cap holds.
func _run_body() -> void:
	var sim := _sim(4)
	var e := sim.econ
	var tu := Tuning.g()
	var start := EconWindows._stock_sum(e)
	for k in 3:
		_step(sim, k)
	var f := _find(sim)
	if f.is_empty():
		_check("test setup (run): a blocked pair exists", false)
		return
	var closed := _closed_set(sim)
	e.lab_mod = {"blocked": closed}
	var over := 0
	var flight_max := 0
	for k in range(3, 1083):
		_step(sim, k)
		flight_max = maxi(flight_max, e.shipments.size())
		if k % 60 == 0:
			for sid: int in e.sites:
				var d := e.sites[sid] as EconSiteDef
				for it in d.items():
					if e.stock(sid, it) > (d.caps[it] as float) + 1.0e-6:
						over += 1
	var cons := EconWindows.conservation_error(start, EconWindows._stock_sum(e), EconWindows._flight_sum(e), e.ledger())
	_check("3 h with %d systems closed: detour loads %d, caps %d, in flight max %d <= %d, conservation %s" % [closed.size(), e.detour_loads, over, flight_max, tu.econ_max_shipments, String.num_scientific(cons)],
			e.detour_loads > 0 and over == 0 and flight_max <= tu.econ_max_shipments and cons < 1.0e-9)
	_check("3 h closed: no shipment path passes a closed system", _no_closed_on_paths(e, closed))
	var h1 := _hash_blockade(5)
	var h2 := _hash_blockade(5)
	_check("determinism: seed 5, 12 h, 6 systems closed, twice: equal hash (%x / %x)" % [h1, h2], h1 == h2)


## Six systems that are inner systems of cached routes (the second system of a route, counted from its producer), the same on every call for one world.
func _closed_set(sim: FactionSim) -> Dictionary:
	var e := sim.econ
	var tu := Tuning.g()
	var closed := {}
	var cs: Array = e.sites.keys()
	cs.sort()
	for c: int in cs:
		if closed.size() >= 6:
			break
		if not (e._needs.get(c, []) as Array).is_empty() and not e._route_cache.has(c):
			e._build_routes(sim, c, tu)
		if not e._route_cache.has(c):
			continue
		for item: String in (e._route_cache[c] as Dictionary):
			for row: Dictionary in (e._route_cache[c] as Dictionary)[item] as Array:
				var path := row["path"] as Array[int]
				if path.size() >= 3 and closed.size() < 6 and path[1] != c:
					closed[path[1]] = true
	return closed


func _no_closed_on_paths(e: EconSim, closed: Dictionary) -> bool:
	for sh: Dictionary in e.shipments:
		var path := sh["route"] as Array
		for i in range(1, path.size()):
			if closed.has(path[i] as int):
				return false
	return true


func _hash_blockade(seed_value: int) -> int:
	var sim := _sim(seed_value)
	var e := sim.econ
	for k in 3:
		_step(sim, k)
	var closed := _closed_set(sim)
	e.lab_mod = {"blocked": closed}
	for k in range(3, 4323):
		_step(sim, k)
	return e.fingerprint()


func _test_off() -> void:
	# off: no detour counter moves, even with systems closed
	_with_knobs(OFF, func() -> void:
		var sim := _sim(4)
		var e := sim.econ
		for k in 3:
			_step(sim, k)
		e.lab_mod = {"blocked": _closed_set(sim)}
		for k in range(3, 723):
			_step(sim, k)
		_check("off: no detour load in 2 h with systems closed (%d)" % e.detour_loads, e.detour_loads == 0)
	)
	# no blockade: the knob acts only where a war blocks a route (the baseline world has wars), so no detour load means the same econ hash
	var h_on := [0]
	var h_off := [0]
	var n_on := [0]
	_with_knobs(ON, func() -> void:
		var s1 := _sim(3)
		for k in 2160:
			_step(s1, k)
		h_on[0] = s1.econ.fingerprint()
		n_on[0] = s1.econ.detour_loads
	)
	_with_knobs(OFF, func() -> void:
		var s2 := _sim(3)
		for k in 2160:
			_step(s2, k)
		h_off[0] = s2.econ.fingerprint()
	)
	_check("no blockade, seed 3, 6 h: %d detour loads (a war blocks a route), hash on %x off %x: equal unless a detour load happened" % [n_on[0], h_on[0], h_off[0]], n_on[0] > 0 or h_on[0] == h_off[0])

