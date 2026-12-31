extends SceneTree
## X7 (docs/plan-x7.md): the cheaper econ tick must decide exactly as the code it replaced. Each case compares the new path with a
## reference written from the old definition: the route pick (bucket sort vs insertion sort), the paths, the spare check from the keyed
## dicts, the shipment queue order, the war memo. The hashes of bench_economy (8 seeds, both arms) are the broad guard; this file pins the
## pieces.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_econ_x7.gd

var _failed := 0

const TICK_S := 10.0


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
	_test_pick_and_path()
	_with_arm("", _spare_and_queue_body)
	_with_arm("v3", _spare_and_queue_body)
	_with_arm("", _war_memo_body)
	_with_arm("v3", _routes_survive_flips_body)
	_test_regional_memo()
	_with_arm("", _routes_survive_flips_body)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


## Runs `fn` with the lab arm `arm` ("" = the defaults) and the economy on, then puts every lab knob back.
func _with_arm(arm: String, fn: Callable) -> void:
	var snap := LabKnobs.resolved()
	var was_enabled := Tuning.g().econ_enabled
	if arm != "":
		var def := ((LabKnobs.schema().get("arms", {}) as Dictionary).get(arm, {}) as Dictionary)
		var r := LabKnobs.apply({"tuning": def.get("tuning", {})})
		assert(not r.has("error"), str(r))
	Tuning.g().econ_enabled = true
	fn.call(arm if arm != "" else "defaults")
	Tuning.g().econ_enabled = was_enabled
	LabKnobs.restore(snap)


func _sim(seed_value: int) -> FactionSim:
	return FactionSim.fresh(Galaxy.generate(seed_value, Factions.all()), Factions.all())


func _now(k: int) -> float:
	return float(k + 1) * TICK_S + 0.5 * TICK_S


## The insertion sort `EconRoutes.pick` used before X7, on the hops of the last search.
func _pick_ref(r: EconRoutes, producers: Array[int], n: int, exclude: int) -> Array[int]:
	var out: Array[int] = []
	for p in producers:
		var h := r.hops(p)
		if p == exclude or h < 0:
			continue
		var at := out.size()
		while at > 0 and r.hops(out[at - 1]) > h:
			at -= 1
		if at >= n:
			continue
		out.insert(at, p)
		if out.size() > n:
			out.resize(n)
	return out


func _test_pick_and_path() -> void:
	var sim := _sim(3)
	var r := EconRoutes.new()
	var n_sys := sim.galaxy.systems.size()
	var rng := RandomNumberGenerator.new()
	rng.seed = 77
	var same_pick := true
	var same_path := true
	var cases := 0
	var sources: Array[int] = [0, 5, n_sys / 2, n_sys - 1]
	var hop_limits: Array[int] = [1, 2, 4, 10]
	for source: int in sources:
		for max_hops: int in hop_limits:
			r.bfs(sim, source, max_hops)
			var prods: Array[int] = []
			for s in n_sys:
				if rng.randf() < 0.4:
					prods.append(s)
			var sparse: Array[int] = []
			for s in prods:
				if rng.randf() < 0.2:
					sparse.append(s)
			var lists: Array[Array] = [prods, sparse, [] as Array[int]]
			for list_a: Array in lists:
				var list: Array[int] = []
				list.assign(list_a)
				var ns: Array[int] = [0, 1, 3, 17, list.size(), list.size() + 5, 100000]
				for n: int in ns:
					cases += 1
					if r.pick(list, n, source) != _pick_ref(r, list, n, source):
						same_pick = false
					if n > 0 and not list.is_empty():
						var excl := list[0]
						if r.pick(list, n, excl) != _pick_ref(r, list, n, excl):
							same_pick = false
			for p in prods:
				var path := r.path_from(p)
				var h := r.hops(p)
				if h < 0:
					if not path.is_empty():
						same_path = false
				else:
					# producer first, source last, one lane per step
					var ok: bool = path.size() == h + 1 and path[0] == p and path[path.size() - 1] == source
					for i in range(1, path.size()):
						if not sim.adjacent(path[i - 1]).has(path[i]):
							ok = false
					if not ok:
						same_path = false
	_check("pick equals the insertion sort (%d cases)" % cases, same_pick)
	_check("path_from: producer first, source last, one lane per step", same_path)
	r.bfs(sim, -1, 4)
	_check("pick after a search from outside the galaxy is empty", r.pick([1, 2, 3] as Array[int], 5, 0).is_empty())
	_check("adjacency() is what adjacent() reads", sim.adjacency()[7] == sim.adjacent(7) and sim.adjacency().size() == n_sys)


## The definition `_is_spare` had before X7, from the site definition and the stock.
func _spare_ref(e: EconSim, sid: int, item: String) -> bool:
	var d := e.sites.get(sid) as EconSiteDef
	if d == null or not d.loads.has(item) or not d.targets.has(item):
		return false
	var stock_d := (e.site_state[sid] as Dictionary)["stock"] as Dictionary
	var spare := (stock_d[item] as float) - (d.targets[item] as float)
	if Tuning.g().econ_spare_partial:
		return spare >= Tuning.g().econ_load_floor
	return spare >= (d.loads[item] as float)


func _all_spare_equal(e: EconSim) -> bool:
	var tu := Tuning.g()
	for sid: int in e.sites:
		for i in Economy.ITEMS.size():
			var item := Economy.ITEMS[i]
			var stock_d := (e.site_state[sid] as Dictionary)["stock"] as Dictionary
			if not stock_d.has(item):
				continue
			if e._is_spare_k(sid, sid * 16 + i, item, tu) != _spare_ref(e, sid, item) or e._is_spare(sid, item) != _spare_ref(e, sid, item):
				return false
	return true


## `_cons_tc` is the definition's (target, cap) exactly for the sites that hold a target and do not make the item.
func _cons_ok(e: EconSim) -> bool:
	var n := 0
	for sid: int in e.sites:
		var d := e.sites[sid] as EconSiteDef
		for i in Economy.ITEMS.size():
			var item := Economy.ITEMS[i]
			var want := d.targets.has(item) and not d.made_rate(item) > 0.0
			var got: Variant = e._cons_tc.get(sid * 16 + i)
			if want != (got != null):
				return false
			if want:
				n += 1
				var tc := got as PackedFloat64Array
				if tc[0] != (d.targets[item] as float) or tc[1] != (d.caps[item] as float):
					return false
	return n > 0 and e._cons_tc.size() == n


## `_serve_items[p]`, where built, lists exactly the item indices that have a `_served_by` key of p.
func _serve_items_ok(e: EconSim) -> bool:
	for p: int in e._serve_items:
		var want := PackedInt32Array()
		for i in Economy.ITEMS.size():
			if e._served_by.has(p * 16 + i):
				want.append(i)
		if (e._serve_items[p] as PackedInt32Array) != want:
			return false
	return true


## `_served_by` against the route cache: every non-empty list is the sorted set of the consumers whose cached rows name the producer.
func _served_by_ok(e: EconSim) -> bool:
	if not Tuning.g().econ_serve_v2:
		return e._served_by.is_empty()   # nothing is entered while the serve pass is off
	var want := {}
	for c: int in e._route_cache:
		var entry := e._route_cache[c] as Dictionary
		for item: String in entry:
			for row: Dictionary in entry[item] as Array:
				var key := EconSim._key(row["p"] as int, e._idx[item] as int)
				if not want.has(key):
					want[key] = [] as Array[int]
				(want[key] as Array[int]).append(c)
	for key: int in want:
		(want[key] as Array[int]).sort()
	for key: int in e._served_by:
		var have := e._served_by[key] as Array[int]
		if have.is_empty():
			if want.has(key):
				return false
		elif not want.has(key) or have != (want[key] as Array[int]):
			return false
	for key: int in want:
		if not e._served_by.has(key):
			return false
	return true


## Every cached entry against a fresh build with the old algorithm (insertion sort, one BFS per consumer).
func _rows_ok(e: EconSim, sim: FactionSim) -> bool:
	var tu := Tuning.g()
	var r := EconRoutes.new()
	for c: int in e._route_cache:
		r.bfs(sim, c, tu.econ_route_hops)
		var want := {}
		for item: String in e._needs.get(c, []) as Array[String]:
			var rows: Array[Dictionary] = []
			var reach := tu.econ_suppliers
			if tu.econ_supplier_mode == 1:
				reach = (e._producers[item] as Array[int]).size()
			for p in _pick_ref(r, e._producers[item] as Array[int], reach, c):
				rows.append({"p": p, "path": r.path_from(p)})
			want[item] = rows
		if JSON.stringify(want, "", true) != JSON.stringify(e._route_cache[c], "", true):
			return false
	return true


func _flip_some(e: EconSim, from: int, count: int) -> void:
	var owners := (e._owners as Dictionary).duplicate()
	var changed: Array[int] = []
	var fids := Factions.all()
	var ids: Array = e.sites.keys()
	ids.sort()
	for i in range(from, mini(from + count, ids.size())):
		var sid := ids[i] as int
		var cur := owners.get(sid, "") as String
		owners[sid] = fids[(fids.size() - 1) if cur != fids[fids.size() - 1].id else 0].id
		changed.append(sid)
	e._flip(owners, changed)


func _queue_sorted(e: EconSim) -> bool:
	for i in range(1, e.shipments.size()):
		if EconSim._ship_before(e.shipments[i], e.shipments[i - 1]):
			return false
	return true


func _stock_ref(e: EconSim, sid: int, item: String) -> float:
	var st := e.site_state.get(sid, {}) as Dictionary
	return ((st.get("stock", {}) as Dictionary).get(item, 0.0)) as float


func _spare_and_queue_body(label: String) -> void:
	var sim := _sim(2)
	var e := sim.econ
	var spare_ok := true
	var queue_ok := true
	var stock_ok := true
	var live := 0
	for k in 1500:
		e.step(sim, {"now": _now(k), "home_offers": {}})
		live = maxi(live, e.shipments.size())
		if k % 50 == 0:
			spare_ok = spare_ok and _all_spare_equal(e) and _cons_ok(e) and _serve_items_ok(e)
			queue_ok = queue_ok and _queue_sorted(e)
			for sid: int in e.sites:
				for item in Economy.ITEMS:
					stock_ok = stock_ok and is_equal_approx(e.stock(sid, item), _stock_ref(e, sid, item)) and e.stock(sid, item) == _stock_ref(e, sid, item)
	_check("%s: _is_spare_k, _cons_tc and _serve_items equal the definition (live shipments up to %d)" % [label, live], spare_ok)
	_check("%s: the shipment queue stays in event order" % label, queue_ok and live > 0)
	_check("%s: stock() equals the old read, also for an unknown site and item" % label, stock_ok and e.stock(-9, "x") == 0.0 and e.stock(e.sites.keys()[0] as int, "nope") == 0.0)
	# a flip: the keyed dicts follow the changed sites
	var owners := (e._owners as Dictionary).duplicate()
	var flipped: Array[int] = []
	for sid: int in e.sites:
		if flipped.size() < 3:
			flipped.append(sid)
	var fid := Factions.all()[0].id as String
	for sid in flipped:
		owners[sid] = fid if owners.get(sid, "") != fid else ""
	e._flip(owners, flipped)
	_check("%s: _is_spare_k and _cons_tc equal the definition after a flip" % label, _all_spare_equal(e) and _cons_ok(e))
	for k in range(1500, 1560):
		e.step(sim, {"now": _now(k), "home_offers": {}})
	_check("%s: ... and 60 ticks after it (serve items too)" % label, _all_spare_equal(e) and _cons_ok(e) and _serve_items_ok(e) and _queue_sorted(e))


## `_hostile` inside a step reads the memo; it must answer what `at_war` answers, for every faction against every system, with wars on.
func _war_memo_body(_label: String) -> void:
	var sim := _sim(2)
	var e := sim.econ
	for k in 20:
		e.step(sim, {"now": _now(k), "home_offers": {}})
	var fids := sim.faction_ids()
	# start the first two wars the relation table allows, as the W scenario of the bench does
	var started := 0
	for i in fids.size():
		for j in range(i + 1, fids.size()):
			if started < 2 and not sim.at_war(fids[i], fids[j]):
				var key := FactionSim.pair_key(fids[i], fids[j])
				sim._start_war(key, key.split("|")[0], key.split("|")[1], sim.relations[key] as Dictionary)
				started += 1
	sim._refresh_wars()
	var owners: Array[String] = ["", "pirates", "base_x"]
	owners.append_array(fids)
	var same := true
	var wars_seen := 0
	var modes: Array[bool] = [false, true, true]
	for in_step: bool in modes:
		e._war_memo = {} if not in_step else e._war_memo
		e._in_step = in_step
		for oid in owners:
			for sys in sim.galaxy.systems.size():
				var o := sim.owner(sys)
				var want := e._faction_owner(oid) and o != "" and o != oid and sim.at_war(oid, o)
				if e._hostile(sim, oid, sys) != want:
					same = false
				if want:
					wars_seen += 1
	e._in_step = false
	_check("_hostile with the war memo equals at_war (%d hostile answers over %d wars)" % [wars_seen, sim.wars().size()], same and wars_seen > 0)
	# the memo is per step: a step starts it empty and leaves the flag off
	e.step(sim, {"now": _now(20), "home_offers": {}})
	_check("step leaves _in_step off", not e._in_step)


## Step 5: route rows and the reverse index after flips (one flip, two flips before the next step, a flip of nothing) equal a fresh build.
func _routes_survive_flips_body(label: String) -> void:
	var sim := _sim(4)
	var e := sim.econ
	for k in 300:
		e.step(sim, {"now": _now(k), "home_offers": {}})
	var k0 := 300
	var cached0 := e._route_cache.size()
	_check("%s: cache built before the flips (%d entries), rows and reverse index match a fresh build" % [label, cached0],
		cached0 > 0 and _rows_ok(e, sim) and _served_by_ok(e))
	var all_ok := true
	var pend_ok := true
	for round in 4:
		match round:
			0:
				_flip_some(e, 3, 1)
			1:
				_flip_some(e, 10, 2)
				_flip_some(e, 20, 1)   # two flips before the next step
			2:
				e._flip(e._owners.duplicate(), [] as Array[int])   # nothing changed
			3:
				_flip_some(e, 0, 4)
		if label == "v3":
			# between the flip and the rebuild the cache lists the pending consumers as not cached (the `rc` of a save)
			for c in e._cache_pending:
				if e._route_cache.has(c):
					pend_ok = false
		for k in range(k0, k0 + 60):
			e.step(sim, {"now": _now(k), "home_offers": {}})
		k0 += 60
		if label == "v3":
			all_ok = all_ok and _rows_ok(e, sim) and _served_by_ok(e) and e._pending_old.is_empty()
		else:
			all_ok = all_ok and _rows_ok(e, sim) and _served_by_ok(e)
	_check("%s: after 4 rounds of flips the rows and the reverse index equal a fresh build" % label, all_ok)
	_check("%s: pending consumers are out of the route cache until their rebuild" % label, pend_ok)


## Step 6: `_regional_pick` with the per-system memo equals the full pass, across faction changes, a changed multiplier and hop limit.
func _test_regional_memo() -> void:
	var g := Galaxy.generate(5, Factions.all())
	var lay := EconSites.layouts(g)
	var memo := {}
	var fids: Array[String] = [""]
	for f in Factions.all():
		fids.append(f.id as String)
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	var same := true
	var hubs := 0
	var diffs := 0
	var last := {}
	var last_lines := ""
	var term_moves := 0
	var tu := Tuning.g()
	var mult0 := tu.econ_specialist_mult
	var hops0 := tu.econ_route_hops
	for round in 14:
		if round == 9:
			tu.econ_specialist_mult = 1.0
		if round == 11:
			tu.econ_route_hops = 4
		# a few systems change hands, as in a flip; round 0 is the cold call, round 6 changes many at once
		var moves := 40 if round == 6 else (0 if round == 0 else rng.randi_range(1, 3))
		for m in moves:
			var info := g.systems[rng.randi_range(0, g.systems.size() - 1)]
			info.faction = fids[rng.randi_range(0, fids.size() - 1)]
		if round == 3 or round == 7 or round == 12:
			# one faction takes everything: the founders' roles decide what each hub's region lacks
			var all_to := fids[1 + (round % (fids.size() - 1))]
			for info in g.systems:
				info.faction = all_to
		var got := EconSites._regional_pick(g, lay, memo)
		var want := EconSites._regional_pick(g, lay)
		if got != want:
			same = false
		# the pick alone may not move with a faction change: compare the per-system terms it sums as well
		var raw := EconSites._raw_sites(g, {}, lay, [] as Array[int], true)
		var by := {}
		for d in raw:
			by[d.sid] = d
		var terms := memo["site"] as Dictionary
		for info in g.systems:
			var d := by.get(info.id) as EconSiteDef
			var v := (terms[info.id] as Array)[1] as PackedFloat64Array
			for gi in Economy.NEW_GOODS.size():
				var w := 0.0 if d == null else 0.0 - (d.made_rate(Economy.NEW_GOODS[gi]) - d.eaten_rate(Economy.NEW_GOODS[gi]))
				if v[gi] != w:
					same = false
			if (terms[info.id] as Array)[0] != info.faction:
				same = false
		if round > 0 and JSON.stringify(by.keys().map(func(k: int) -> Array: return (by[k] as EconSiteDef).lines)) != last_lines:
			term_moves += 1
		last_lines = JSON.stringify(by.keys().map(func(k: int) -> Array: return (by[k] as EconSiteDef).lines))
		hubs = want.size()
		if round > 0 and want != last:
			diffs += 1
		last = want
	tu.econ_specialist_mult = mult0
	tu.econ_route_hops = hops0
	_check("_regional_pick with the memo equals the full pass over 14 rounds (%d hubs, the pick moved in %d rounds, the sites' lines in %d)" % [hubs, diffs, term_moves], same and hubs > 0 and term_moves > 3)
	# the build a flip does: only the flipped site, same defs with and without the memo
	var owners := {}
	for info in g.systems:
		owners[info.id] = info.faction
	var f := EconSites.balance(g, owners, lay)
	var ids: Array[int] = [3, 8]
	var a := EconSites.build(g, owners, f, lay, ids, {}, memo)
	var b := EconSites.build(g, owners, f, lay, ids)
	var eq := a.size() == b.size()
	for i in mini(a.size(), b.size()):
		eq = eq and JSON.stringify(a[i].lines) == JSON.stringify(b[i].lines) and a[i].eats == b[i].eats
	_check("build with the memo gives the same site definitions", eq)
