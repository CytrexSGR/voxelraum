extends SceneTree
## Exact economy resume under the v3 arm of `data/lab/knobs.json` (decisions "2026-12-15 exact econ resume with route spread"): an economy saved
## (JSON round trip) and loaded at tick N continues bit-identically to the one that kept running, `EconSim.fingerprint()` equal on EVERY tick of
## the next 2 game hours. The v3 arm holds `econ_route_spread` 3, `econ_routes_v2`, `econ_serve_v2`, `econ_detour` + `econ_detour_frac` 0.5 and
## `econ_price_v2`; the route cache, the spread queue and the search memo are the state a save has to carry (or rebuild) for that. Cases per seed 1-4:
##   settled   a warm economy (2 h run) is loaded and continues
##   late      the same after 6 h, when the lines have run dry enough for the consumers to dispatch
##   direct    the flip case without the JSON round trip (the dict as `to_dict` hands it over: ints stay ints)
##   lag       the galaxy changed hands for three producers three ticks before the save, the economy has not seen it yet (it checks the owners of
##             one stride slot a tick): the load gets the galaxy's owners, as `FactionSim.bind` passes them, and has to flip when the original does
##   cold      loaded at tick 20, in the middle of the cold-start spread (most consumers still wait for their rows)
##   flip      two producer flips, loaded two ticks after the second one (consumers waiting, old places in the reverse index), one more flip
##             and a third flip a little later in both runs
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_econ_resume.gd [-- --seeds=1,2 --cases=settled]

const TICK_S := 10.0
const TICKS_2H := 720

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
	var seeds: Array[int] = [1, 2, 3, 4]
	var cases: Array[String] = ["settled", "late", "cold", "flip", "lag", "direct"]
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--seeds="):
			seeds = []
			for p in a.substr(8).split(",", false):
				seeds.append(p.to_int())
		elif a.begins_with("--cases="):
			cases = []
			for p in a.substr(8).split(",", false):
				cases.append(p)
	for case_name in cases:
		for seed_value in seeds:
			_with_arm("v3", _case.bind(case_name, seed_value))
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
	fn.call()
	Tuning.g().econ_enabled = was_enabled
	LabKnobs.restore(snap)


func _sim(seed_value: int) -> FactionSim:
	return FactionSim.fresh(Galaxy.generate(seed_value, Factions.all()), Factions.all())


func _now(k: int) -> float:
	return float(k + 1) * TICK_S + 0.5 * TICK_S


## A real flip of `count` producer sites (from the `from`-th of the ascending list) to the next faction, applied to every economy of `all`:
## the galaxy's faction changes once (as the faction sim does it), then each economy runs its own `_flip`.
func _flip_producers(sim: FactionSim, all: Array[EconSim], from: int, count: int, consumers := false) -> void:
	var e := all[0]
	var seen := {}
	if consumers:
		# sites that make nothing for others (no producer entry): the flip moves no producer list, so every memo of the queued consumers stays valid
		var prod := {}
		for it in Economy.ITEMS:
			for sid in e._producers[it] as Array[int]:
				prod[sid] = true
		for sid: int in e.sites:
			if not prod.has(sid) and not (e._needs.get(sid, []) as Array[String]).is_empty():
				seen[sid] = true
	else:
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
	for x in all:
		x._flip(owners.duplicate(), changed.duplicate())


## What differs between two economies, by save key (the first lines of a divergence report).
func _diff_keys(a: EconSim, b: EconSim) -> String:
	var da := a._dict(true)
	var db := b._dict(true)
	var out := PackedStringArray()
	for key: String in da:
		if JSON.stringify(da[key]) != JSON.stringify(db.get(key)):
			out.append(key)
			if key == "shipments":
				var sa := da[key] as Array
				var sb := db[key] as Array
				out.append("(%d vs %d shipments)" % [sa.size(), sb.size()])
				for i in mini(sa.size(), sb.size()):
					if JSON.stringify(sa[i]) != JSON.stringify(sb[i]):
						out.append(JSON.stringify(sa[i]) + " | " + JSON.stringify(sb[i]))
						break
	return " ".join(out)


## The route state of an economy as one string: the rows of the cached consumers (ascending), the waiting ones, the search memos that are valid.
func _route_digest(e: EconSim) -> String:
	var ids: Array = e._route_cache.keys()
	ids.sort()
	var parts := PackedStringArray()
	for c: int in ids:
		parts.append("%d=%s" % [c, JSON.stringify(e._route_cache[c])])
	var wait: Array = e._cache_pending.duplicate()
	wait.sort()
	return "|".join(parts) + "#" + str(wait) + "#" + str(e._memo_extras())


## The galaxy gives `count` producers whose stride slot comes late (sid % 24 >= 16) to the next faction; no economy is told (they notice at their slot).
func _galaxy_flip_late(sim: FactionSim, e: EconSim, count: int) -> int:
	var seen := {}
	for it in Economy.ITEMS:
		for sid in e._producers[it] as Array[int]:
			if sid % 24 >= 16:
				seen[sid] = true
	var ids: Array = seen.keys()
	ids.sort()
	var fids := Factions.all()
	var n := 0
	for i in mini(count, ids.size()):
		var info := sim.galaxy.get_system(ids[i] as int)
		var at := 0
		for j in fids.size():
			if fids[j].id == info.faction:
				at = (j + 1) % fids.size()
		info.faction = fids[at].id
		n += 1
	return n


func _galaxy_owners(sim: FactionSim) -> Dictionary:
	var owners := {}
	for info in sim.galaxy.systems:
		owners[info.id] = info.faction
	return owners


func _case(case_name: String, seed_value: int) -> void:
	var tu := Tuning.g()
	var sim := _sim(seed_value)
	var e := sim.econ
	var save_at := TICKS_2H
	var flips_before: Dictionary = {}
	var flips_after: Dictionary = {}
	if case_name.begins_with("at"):
		save_at = case_name.substr(2).to_int()
	match case_name:
		"cold":
			save_at = 20
		"late":
			save_at = 3 * TICKS_2H
		"lag":
			save_at = 303
		"flip", "direct":
			flips_before = {300: [2 + seed_value, 4], 329: [seed_value, 10, true], 330: [10 + seed_value, 8]}
			flips_after = {40: [6, 3], 200: [3, 6, true], 400: [9 + seed_value, 4]}
			save_at = 331
	var lagged := 0
	for k in save_at:
		if case_name == "lag" and k == 300:
			lagged = _galaxy_flip_late(sim, e, 3)
		if flips_before.has(k):
			var fl := flips_before[k] as Array
			_flip_producers(sim, [e], fl[0] as int, fl[1] as int, fl.size() > 2)
		e.step(sim, {"now": _now(k), "home_offers": {}})
	var waiting := e._cache_pending.size()
	var d := e.to_dict() if case_name == "direct" else (JSON.parse_string(JSON.stringify(e.to_dict())) as Dictionary)
	var e3 := EconSim.from_dict(d, sim.galaxy, _galaxy_owners(sim), e.t)
	var all: Array[EconSim] = [e, e3]
	_check("%s seed %d: fingerprint equal right after the load (%d consumers waiting in the saved run, %d systems the economy has not seen change)" % [case_name, seed_value, waiting, lagged], e.fingerprint() == e3.fingerprint(), _diff_keys(e, e3))
	var first := -1
	var diff := ""
	var route_state_ok := true
	var searches_a := 0
	var searches_b := 0
	for i in TICKS_2H:
		var k := save_at + i
		if flips_after.has(i):
			var fl := flips_after[i] as Array
			_flip_producers(sim, all, fl[0] as int, fl[1] as int, fl.size() > 2)
		var ctx := {"now": _now(k), "home_offers": {}}
		var sa := e.route_searches
		var sb := e3.route_searches
		e.step(sim, ctx)
		e3.step(sim, ctx)
		if i == 0 or i == 1:
			route_state_ok = route_state_ok and _route_digest(e) == _route_digest(e3)
		searches_a += e.route_searches - sa
		searches_b += e3.route_searches - sb
		if first < 0 and e.fingerprint() != e3.fingerprint():
			first = i
			diff = _diff_keys(e, e3)
	_check("%s seed %d: 2 h after the load every tick hashes alike (first divergence tick %d: %s; searches %d vs %d, shipments %d, pending %d vs %d)" % [
		case_name, seed_value, first, diff, searches_a, searches_b, e.shipments.size(), e._cache_pending.size(), e3._cache_pending.size()],
		first < 0 and e.fingerprint() == e3.fingerprint(), "%d vs %d" % [e.fingerprint(), e3.fingerprint()])
	route_state_ok = route_state_ok and _route_digest(e) == _route_digest(e3)
	_check("%s seed %d: the route cache, the waiting consumers and the valid search memos are the same after the first step and after 2 h" % [case_name, seed_value], route_state_ok)
	_check("%s seed %d: the run did something (tick %d, shipments in flight %d, flips %s)" % [case_name, seed_value, e.tick_no, e.shipments.size(), str(not flips_before.is_empty())],
		e.shipments.size() > 10)
	tu.econ_enabled = true
