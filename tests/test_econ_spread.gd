extends SceneTree
## Econ tick spikes (docs/decisions.md "2026-12-14 econ tick spikes"): `econ_route_spread` N > 0 spreads the route rebuild of the cold tick
## and of an ownership flip over several ticks, N breadth-first searches per tick, consumers in the order of their next step. Pins: knob off
## builds everything in one tick (as before); a spread tick runs at most N searches; the order is the next-step order with the sid as
## tie-break; the cache converges to the rows a fresh build gives; a flip in the middle of a spread, and a consumer waiting for its rebuild,
## break nothing (`_serve` skips it); the save lists the waiting consumers; the run is reproducible; without `econ_routes_v2` the knob does nothing.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_econ_spread.gd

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
	_test_knob()
	_with_arm("v3", _cold_body)
	_with_arm("v3", _order_body)
	_with_arm("v3", _flip_body)
	_with_arm("v3", _save_body)
	_with_arm("v3", _repro_body)
	_with_arm("", _needs_routes_v2_body)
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


func _step(sim: FactionSim, k: int) -> void:
	sim.econ.step(sim, {"now": _now(k), "home_offers": {}})


## The sites that need something: they get a route entry (`_rebuild_scratch` queues exactly these).
func _consumers(e: EconSim) -> Array[int]:
	var out: Array[int] = []
	for sid: int in e.sites:
		if not (e._needs.get(sid, []) as Array[String]).is_empty():
			out.append(sid)
	out.sort()
	return out


func _cached(e: EconSim) -> Array[int]:
	var out: Array[int] = []
	for c: int in _consumers(e):
		if e._route_cache.has(c):
			out.append(c)
	return out


## A real flip of `count` producer sites (from the `from`-th of the ascending list) to the next faction: the galaxy's faction changes, as the faction
## sim does it, so `_check_owners` does not undo it; the producer lists move and the consumers that need those items need a search again (a flip of
## a non-producer leaves every memo key as it was). Returns the number of sites flipped.
func _flip_producers(sim: FactionSim, e: EconSim, from: int, count: int) -> int:
	var seen := {}
	for it in Economy.ITEMS:
		for sid in e._producers[it] as Array[int]:
			seen[sid] = true
	var ids: Array = seen.keys()
	ids.sort()
	var fids := Factions.all()
	var changed: Array[int] = []
	for i in range(from, mini(from + count, ids.size())):
		var sid := ids[i] as int
		var info := sim.galaxy.get_system(sid)
		var at := 0
		for j in fids.size():
			if fids[j].id == info.faction:
				at = (j + 1) % fids.size()
		info.faction = fids[at].id
		changed.append(sid)
	var owners := {}
	for info in sim.galaxy.systems:
		owners[info.id] = info.faction
	e._flip(owners, changed)
	return changed.size()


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


## Every cached entry against a fresh build (one BFS per consumer).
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


## `_served_by` against the route cache: the sorted set of the consumers whose cached rows name the producer. While consumers wait
## for their rebuild, `_pending_old` still holds their old places, so this is checked on a settled cache only.
func _served_by_ok(e: EconSim) -> bool:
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


func _test_knob() -> void:
	var tu := Tuning.g()
	_check("econ_route_spread defaults to 3 since the S13 sync (the arm v3; 0 = off on main)", tu.econ_route_spread == 3)
	var spec := ((LabKnobs.schema().get("knobs", {}) as Dictionary).get("econ_route_spread", {}) as Dictionary)
	_check("econ_route_spread is a lab knob (int, 0..%s)" % str(spec.get("max")), not spec.is_empty() and (spec.get("min") as float) == 0.0 and (spec.get("step") as float) == 1.0)
	var v3t := (((LabKnobs.schema().get("arms", {}) as Dictionary).get("v3", {}) as Dictionary).get("tuning", {}) as Dictionary)
	_check("arm v3 sets econ_route_spread to a positive budget", int(v3t.get("econ_route_spread", 0) as float) > 0, str(v3t.get("econ_route_spread")))


## The cold tick: knob off builds every consumer's routes in tick 0; knob on builds at most N searches a tick and converges to the same rows.
func _cold_body(_label: String) -> void:
	var tu := Tuning.g()
	# knob off: one tick builds all (the behaviour before the knob)
	tu.econ_route_spread = 0
	var sim0 := _sim(2)
	var e0 := sim0.econ
	var total := _consumers(e0).size()
	_step(sim0, 0)
	var off_searches := e0.route_searches
	_check("off: tick 0 builds every consumer (%d, %d searches), nothing waits" % [total, off_searches],
		total > 20 and e0._cache_pending.is_empty() and _cached(e0).size() == total and off_searches >= total - 5)
	# knob on
	var n := 3
	tu.econ_route_spread = n
	var sim := _sim(2)
	var e := sim.econ
	_check("fresh economy: same consumers", _consumers(e).size() == total)
	var worst := 0
	var ticks_to_done := -1
	var pending_ok := true
	var disjoint := true
	var last := e.route_searches
	for k in 400:
		_step(sim, k)
		var d := e.route_searches - last
		last = e.route_searches
		worst = maxi(worst, d)
		if ticks_to_done < 0 and e._cache_pending.is_empty():
			ticks_to_done = k + 1
		# every consumer is cached or waits, never both
		for c in e._cache_pending:
			if e._route_cache.has(c):
				disjoint = false
		if k == 0:
			pending_ok = e._cache_pending.size() > 0 and e._cache_pending.size() + _cached(e).size() == total and d <= n
	_check("on (N=%d): tick 0 builds at most N searches and leaves the rest waiting" % n, pending_ok, str(e._cache_pending.size()))
	_check("on: no tick runs more than N searches (worst %d)" % worst, worst <= n and worst > 0)
	_check("on: the cache is complete after %d ticks (about %d searches / N, the cold build is one search per consumer)" % [ticks_to_done, off_searches],
		ticks_to_done > 1 and ticks_to_done <= (total + n - 1) / n + 2)
	_check("on: a consumer is never cached and waiting at once", disjoint)
	_check("on: the cached rows equal a fresh build and the reverse index the rows", _rows_ok(e, sim) and _served_by_ok(e) and e._pending_old.is_empty())
	_check("on: every consumer is cached after the spread", _cached(e).size() == total)


## The order: the consumers whose next step is nearest first (a consumer stepped this tick is built before its dispatch), the sid breaks ties.
func _order_body(_label: String) -> void:
	var tu := Tuning.g()
	tu.econ_route_spread = 2
	var sim := _sim(3)
	var e := sim.econ
	var stride := maxi(tu.econ_stride, 1)
	var ok := true
	var checked := 0
	for k in 30:
		var slot := e.tick_no % stride
		var before_pending := e._cache_pending.duplicate()
		_step(sim, k)
		var built: Array[int] = []
		var waiting: Array[int] = []
		for c: int in before_pending:
			if e._route_cache.has(c):
				built.append(c)
			else:
				waiting.append(c)
		for b in built:
			for w in waiting:
				var kb := (((b % stride) - slot + stride) % stride) * 1000000 + b
				var kw := (((w % stride) - slot + stride) % stride) * 1000000 + w
				checked += 1
				if kb > kw:
					ok = false
	_check("order: every consumer built in a tick precedes every one left waiting in (distance to next step, sid) (%d pairs)" % checked, ok and checked > 0)
	# a stepped consumer has its routes at its step: with the cold build spread over 2 searches a tick, the first ticks serve those stepped now
	var sim2 := _sim(3)
	var e2 := sim2.econ
	_step(sim2, 0)
	var stepped0: Array[int] = []
	for sid: int in e2.sites:
		if sid % stride == 0 and not (e2._needs.get(sid, []) as Array[String]).is_empty():
			stepped0.append(sid)
	stepped0.sort()
	var first_built := 0
	for c in stepped0:
		if e2._route_cache.has(c):
			first_built += 1
	_check("order: of the %d consumers stepped in tick 0, %d have their rows after it (N = 2 searches)" % [stepped0.size(), first_built],
		stepped0.size() > 0 and first_built == mini(stepped0.size(), 2))


## Flips in the middle of a spread and after it: no consumer is served from a stale or missing entry, the cache converges to a fresh build.
func _flip_body(_label: String) -> void:
	var tu := Tuning.g()
	tu.econ_route_spread = 1   # the tightest budget: the longest window in which consumers wait
	var sim := _sim(4)
	var e := sim.econ
	var k := 0
	var disjoint := true
	var budget_ok := true
	var waited := 0
	var rounds := 0
	# flips while the cold build is still running
	for step_n in 40:
		_step(sim, k)
		k += 1
	_check("flip body: the cold build is still running after 40 ticks at N = 1", not e._cache_pending.is_empty())
	var last := e.route_searches
	_flip_producers(sim, e, 3, 2)
	_flip_producers(sim, e, 12, 1)
	for step_n in 200:
		if step_n == 60:
			_flip_producers(sim, e, 0, 4)
		if step_n == 120:
			e._flip(e._owners.duplicate(), [] as Array[int])   # nothing changed
		_step(sim, k)
		k += 1
		var d := e.route_searches - last
		last = e.route_searches
		budget_ok = budget_ok and d <= 1
		waited = maxi(waited, e._cache_pending.size())
		for c in e._cache_pending:
			if e._route_cache.has(c):
				disjoint = false
		rounds += 1
	_check("flip body: at most one search a tick through %d ticks with three flips (up to %d consumers waiting)" % [rounds, waited], budget_ok and waited > 3)
	_check("flip body: waiting consumers are out of the cache", disjoint)
	# the spread ends; let it settle
	for step_n in 400:
		_step(sim, k)
		k += 1
	_check("flip body: after settling the queue is empty, rows and reverse index equal a fresh build", e._cache_pending.is_empty() and e._pending_old.is_empty() and _rows_ok(e, sim) and _served_by_ok(e))
	_check("flip body: every consumer is cached", _cached(e).size() == _consumers(e).size())
	# a flip of a settled economy: a bounded number of searches a tick
	var base := e.route_searches
	_flip_producers(sim, e, 5, 6)
	var pend := e._cache_pending.size()
	var worst := 0
	var before := e.route_searches
	for step_n in 120:
		_step(sim, k)
		k += 1
		worst = maxi(worst, e.route_searches - before)
		before = e.route_searches
	_check("flip body: a settled flip queues %d consumers and no tick runs more than one search (worst %d, %d searches in all)" % [pend, worst, e.route_searches - base],
		pend > 0 and worst == 1 and e.route_searches - base > 5 and e._cache_pending.is_empty() and _rows_ok(e, sim) and _served_by_ok(e))


## The save lists every consumer with needs (`rc`), whether its rows exist yet or wait, and the ones that wait (`rp`). A reload keeps exactly those waiting and
## builds the others at once on its first step; it does not spread the whole cache again (decisions "2026-12-15 exact econ resume with route spread": the
## deliberate re-spread of the spike package made a loaded economy differ from the one that kept running; `tests/test_econ_resume.gd` pins the identity).
func _save_body(_label: String) -> void:
	var tu := Tuning.g()
	tu.econ_route_spread = 2
	var sim := _sim(5)
	var e := sim.econ
	for k in 3:
		_step(sim, k)
	var waiting := e._cache_pending.size()
	var rc := e.to_dict().get("rc", []) as Array
	var want := _consumers(e)
	var got: Array[int] = []
	for c: Variant in rc:
		got.append(int(c as float) if c is float else c as int)
	got.sort()
	var covers := true
	for c in want:
		if not got.has(c):
			covers = false
	_check("save: rc lists all %d consumers while %d still wait" % [want.size(), waiting], waiting > 0 and covers)
	var rp := e.to_dict().get("rp", []) as Array
	var want_wait: Array[int] = e._cache_pending.duplicate()
	want_wait.sort()
	var got_wait: Array[int] = []
	for c: Variant in rp:
		got_wait.append(int(c as float) if c is float else c as int)
	_check("save: rp lists the %d consumers that still wait, and only them" % waiting, got_wait == want_wait and waiting > 0)
	var back := EconSim.from_dict(JSON.parse_string(JSON.stringify(e.to_dict())) as Dictionary, sim.galaxy, e._owners, e.t)
	var back_wait: Array[int] = back._cache_pending.duplicate()
	back_wait.sort()
	_check("save: a reloaded economy queues the same %d waiting consumers (%d)" % [waiting, back_wait.size()], back_wait == want_wait)
	var sim2 := _sim(5)
	sim2.econ = back
	_step(sim2, 3)
	_step(sim, 3)
	_check("save: the reload builds the cached consumers on its first step, the waiting ones stay on the spread (%d waiting after its first tick, as the original: %d)" % [back._cache_pending.size(), e._cache_pending.size()],
		back._cache_pending == e._cache_pending and _cached(back) == _cached(e))


## Same seed, same knob, same flips: the same economy (hash), also across a flip in the middle of the spread.
func _repro_body(_label: String) -> void:
	var tu := Tuning.g()
	tu.econ_route_spread = 3
	var hashes: Array[int] = []
	for run in 2:
		var sim := _sim(6)
		var e := sim.econ
		for k in 300:
			if k == 5:
				_flip_producers(sim, e, 2, 3)
			if k == 150:
				_flip_producers(sim, e, 8, 2)
			_step(sim, k)
		hashes.append(e.fingerprint())
	_check("repro: two runs with spread 3 and flips give the same fingerprint (%x)" % hashes[0], hashes[0] == hashes[1])
	tu.econ_route_spread = 0
	var sim_off := _sim(6)
	for k in 300:
		_step(sim_off, k)
	var off_hash := sim_off.econ.fingerprint()
	tu.econ_route_spread = 3
	var sim_on := _sim(6)
	for k in 300:
		_step(sim_on, k)
	print("INFO spread 3 against off after 300 ticks, seed 6, no flips: off %x, on %x" % [off_hash, sim_on.econ.fingerprint()])
	_check("repro: with and without the spread both reach a settled cache", sim_on.econ._cache_pending.is_empty() and sim_off.econ._cache_pending.is_empty())


## Without `econ_routes_v2` the knob does nothing: the lazy build is unchanged.
func _needs_routes_v2_body(_label: String) -> void:
	var tu := Tuning.g()
	var hashes: Array[int] = []
	for n: int in [0, 4]:
		tu.econ_route_spread = n
		var sim := _sim(2)
		for k in 200:
			_step(sim, k)
		hashes.append(sim.econ.fingerprint())
	_check("defaults arm: econ_route_spread 4 changes nothing without econ_routes_v2 (%x)" % hashes[0], hashes[0] == hashes[1])
