extends SceneTree
## Producer coverage of the economy layout and its placement rule `econ_place_v2` (S7, docs/plan-sandbox-track.md).
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_econ_place.gd

const SEEDS: Array[int] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16]
## Seeds whose coverage is red at the founder state with the knob off (pirate nests block lanes): measured 2026-12-13 on b1-s5.
const RED_KNOB_OFF: Array[int] = [1, 5, 6, 7, 8, 11, 15]

var _failed := 0
var _snap := {}
const AllOff := preload("res://tests/econ_all_off.gd")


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
	# S13: the cases switch place v2 / ES1 knobs on themselves and compare against the knob off; the base is the pre-S13 knob set.
	var shipped := AllOff.apply()
	_snap = LabKnobs.resolved()
	_test_coverage_report()
	_test_place_v2_coverage()
	_test_place_v2_flip_stable()
	_test_place_v2_live_flip()
	_test_place_v2_layout_version()
	_test_place_v2_old_save()
	_test_es1_specialist_and_hops()
	LabKnobs.restore(shipped)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


## Coverage of one seed at the founder state: {"rep": balance_report, "cov": coverage, "sites", "g"}.
func _measure(sd: int, open: bool) -> Dictionary:
	var g := Galaxy.generate(sd, Factions.all())
	var owners := {}
	for s in g.systems:
		owners[s.id] = s.faction
	var f := EconSites.balance(g, owners)
	var sites := EconSites.build(g, owners, f)
	var hostile := Callable() if open else EconSites.hostile_of(FactionSim.fresh(g, Factions.all()))
	var rep := EconSites.balance_report(sites, f, g, hostile)
	return {"rep": rep, "cov": rep["coverage"], "sites": sites, "g": g}


func _red_seeds(open: bool) -> Array[int]:
	var red: Array[int] = []
	for sd in SEEDS:
		if not ((_measure(sd, open)["cov"] as Dictionary)["ok"] as bool):
			red.append(sd)
	return red


func _test_coverage_report() -> void:
	LabKnobs.restore(_snap)
	var m := _measure(1, true)
	var cov := m["cov"] as Dictionary
	_check("coverage: counts lines and covers every consumer line on open lanes (seed 1)", (cov["lines"] as int) > 100 and (cov["ok"] as bool),
			str(cov["uncovered"]))
	var again := _measure(1, true)["cov"] as Dictionary
	_check("coverage: deterministic", str(cov) == str(again))
	var rep := m["rep"] as Dictionary
	var g := m["g"] as Galaxy
	var plain := EconSites.balance_report(m["sites"] as Array[EconSiteDef], PackedFloat64Array())
	_check("coverage: balance_report has no coverage key without a galaxy", not plain.has("coverage") and rep.has("coverage"))
	var none := EconSites.coverage(g, [] as Array[EconSiteDef])
	_check("coverage: no sites, no lines, ok", (none["lines"] as int) == 0 and (none["ok"] as bool))
	var all_blocked := EconSites.coverage(g, m["sites"] as Array[EconSiteDef], func(_o: String, _s: int) -> bool: return true)
	_check("coverage: every lane blocked leaves lines uncovered, listed with owner and kind", (all_blocked["uncovered"] as Array).size() > 0
			and ((all_blocked["uncovered"] as Array)[0] as Dictionary).has("kind"))
	var red_open := _red_seeds(true)
	_check("coverage: 16/16 seeds on open lanes (reach alone is not the gap)", red_open.is_empty(), str(red_open))
	var red_off := _red_seeds(false)
	_check("coverage knob off: the founder state with pirate lanes blocked is red on the measured seeds %s" % str(RED_KNOB_OFF), red_off == RED_KNOB_OFF, str(red_off))
	var errs := (_measure(RED_KNOB_OFF[0], false)["rep"] as Dictionary)["errors"] as PackedStringArray
	var named := false
	for e in errs:
		named = named or e.begins_with("coverage:")
	_check("coverage: an uncovered line is named in the report's errors", named)


func _knob(v2: bool) -> void:
	LabKnobs.restore(_snap)
	var tu := Tuning.g()
	tu.econ_place_v2 = v2
	tu.faction_balance_v2 = true


## The knob on: every consumer line has a producer over open lanes on all 16 seeds, and the balance rules the layout already met still hold.
func _test_place_v2_coverage() -> void:
	_knob(false)
	var red_off := _red_seeds(false)
	_knob(true)
	var red := _red_seeds(false)
	_check("place_v2: coverage 16/16 seeds with the knob on (off: %d red)" % red_off.size(), red.is_empty() and red_off.size() > 0, str(red))
	var bad := PackedStringArray()
	var lines := 0
	for sd in SEEDS:
		var m := _measure(sd, false)
		lines += (m["cov"] as Dictionary)["lines"] as int
		for e in (m["rep"] as Dictionary)["errors"] as PackedStringArray:
			bad.append("seed %d: %s" % [sd, e])
	_check("place_v2: no balance error on 16 seeds (S/D 1.15-1.30, rates, intervals, two producer groups; %d consumer lines)" % lines, bad.is_empty(), "; ".join(bad.slice(0, 3)))
	var red_open := _red_seeds(true)
	_check("place_v2: open lanes stay 16/16", red_open.is_empty(), str(red_open))
	var a := _place_dump(1)
	var b := _place_dump(1)
	_check("place_v2: the placement is deterministic", a == b and a.length() > 20, a)
	_knob(false)


func _place_dump(sd: int) -> String:
	var g := Galaxy.generate(sd, Factions.all())
	return str(EconSites._place_pick(g, EconSites.layouts(g)))


## A hub's works lines follow the galaxy, not its owner: a flip of every hub to another owner changes no line item.
func _test_place_v2_flip_stable() -> void:
	_knob(true)
	var g := Galaxy.generate(1, Factions.all())
	var owners := {}
	var flipped := {}
	for s in g.systems:
		owners[s.id] = s.faction
		flipped[s.id] = "shipwrights" if s.faction != "shipwrights" else "cranefolk"
	var f := EconSites.balance(g, owners)
	var items := func(sites: Array[EconSiteDef]) -> String:
		var out := PackedStringArray()
		for d in sites:
			if d.kind == "hub":
				var w: Array[String] = []
				for l in d.lines:
					if (l["role"] as String) == "works":
						w.append(l["item"] as String)
				w.sort()
				out.append("%d:%s" % [d.sid, ",".join(w)])
		return ";".join(out)
	var before := items.call(EconSites.build(g, owners, f)) as String
	var after := items.call(EconSites.build(g, flipped, f)) as String
	_check("place_v2: no hub works line moves when every owner flips", before == after and before.length() > 50, before.substr(0, 80))
	_knob(false)
	var off_before := items.call(EconSites.build(g, owners, EconSites.balance(g, owners))) as String
	var off_after := items.call(EconSites.build(g, flipped, EconSites.balance(g, owners))) as String
	_check("place_v2: with the knob off the owner still moves the lines (the old rule)", off_before != off_after)


## Hub works lines of built sites as text: "sid:item,item" per hub, ascending sid.
func _hub_lines(sites: Dictionary) -> String:
	var ids: Array = sites.keys()
	ids.sort()
	var out := PackedStringArray()
	for sid: int in ids:
		var d := sites[sid] as EconSiteDef
		if d.kind != "hub":
			continue
		var w: Array[String] = []
		for l in d.lines:
			if (l["role"] as String) == "works":
				w.append(l["item"] as String)
		w.sort()
		out.append("%d:%s" % [sid, ",".join(w)])
	return ";".join(out)


## The live path (S7 review): `SimTerritory.flip` writes the new owner into `galaxy.systems[].faction` itself, and `EconSim` reads
## it back as the owner and rebuilds the flipped site (`_flip`). No hub line may move on the way, on any of the 16 seeds, and a full
## rebuild from a save written after the flip (`from_dict`) must give the founder placement again.
func _test_place_v2_live_flip() -> void:
	_knob(true)
	var moved := PackedStringArray()
	var moved_full := PackedStringArray()
	var cov_red: Array[int] = []
	var hubs_flipped := 0
	for sd in SEEDS:
		var g := Galaxy.generate(sd, Factions.all())
		var sim := FactionSim.fresh(g, Factions.all())
		var e := sim.econ
		var before := _hub_lines(e.sites)
		var order: Array[int] = []
		for s in g.systems:
			if s.type == SystemInfo.Type.TRADE_HUB and s.faction != "pirates" and s.faction != "shipwrights":
				order.append(s.id)
		var flips := mini(order.size(), 4)
		for k in flips:
			SimTerritory.flip(sim, order[k], "shipwrights")
			e._check_owners(sim, [order[k]] as Array[int])
			hubs_flipped += 1
		var after := _hub_lines(e.sites)
		if after != before:
			moved.append(str(sd))
		var d := JSON.parse_string(JSON.stringify(e.to_dict())) as Dictionary
		var owners := {}
		for s in g.systems:
			owners[s.id] = s.faction
		var re := EconSim.from_dict(d, g, owners, e.t)
		if _hub_lines(re.sites) != before or re.f != e.f:
			moved_full.append(str(sd))
		var list: Array[EconSiteDef] = []
		for sid: int in e.sites:
			list.append(e.sites[sid] as EconSiteDef)
		if not (EconSites.coverage(g, list)["ok"] as bool):
			cov_red.append(sd)
	_check("place_v2 live flip: SimTerritory.flip + EconSim._flip move no hub works line (%d flips on 16 seeds)" % hubs_flipped,
			moved.is_empty() and hubs_flipped >= 16, "moved on seeds " + ",".join(moved))
	_check("place_v2 live flip: a full rebuild from a save after the flips gives the founder lines and the frozen f", moved_full.is_empty(),
			"differs on seeds " + ",".join(moved_full))
	_check("place_v2 live flip: coverage on open lanes stays 16/16 after the flips", cov_red.is_empty(), str(cov_red))
	_knob(false)


func _test_place_v2_layout_version() -> void:
	_knob(false)
	var off := EconSites.layout_version()
	_knob(true)
	var on := EconSites.layout_version()
	_check("place_v2: the layout version gets the suffix p2 only with the knob on (%s / %s)" % [off, on], on == off + ",p2" and not off.ends_with("p2"))
	_knob(false)


## An old save (knob off, shipments in flight) loads with the knob on: the saved f no longer fits and is rebalanced (path 3), the shipments
## survive, goods are conserved over the next 2 h, and the next save carries the new layout version.
func _test_place_v2_old_save() -> void:
	_knob(false)
	var g := Galaxy.generate(1, Factions.all())
	var sim := FactionSim.fresh(g, Factions.all())
	var e := sim.econ
	var k := 0
	while e.shipments.size() < 3 and k < 2160:
		sim.econ.step(sim, {"now": float(k + 1) * 10.0 + 5.0, "home_offers": {}})
		k += 1
	var d := JSON.parse_string(JSON.stringify(e.to_dict())) as Dictionary
	var n_ship := (EconSave.unpack(d)["shipments"] as Array).size()
	_check("place_v2 old save: the save has shipments in flight (%d after %d ticks) and the old layout version" % [n_ship, k],
			n_ship >= 3 and str(d.get("lv", "")) == EconSites.layout_version())
	_knob(true)
	var re := EconSim.from_dict(d, g, e._owners, e.t)
	_check("place_v2 old save: loaded with the knob on, f is rebalanced and every shipment survives", re.f != e.f and re.shipments.size() == n_ship,
			"%d of %d" % [re.shipments.size(), n_ship])
	sim.econ = re
	var start := {}
	for it in Economy.ITEMS:
		var sum := 0.0
		for sid: int in re.sites:
			if (re.sites[sid] as EconSiteDef).targets.has(it):
				sum += re.stock(sid, it)
		for s in re.shipments:
			if (s["item"] as String) == it:
				sum += s["units"] as float
		start[it] = sum
	var arrived_before := re.shipments.size()
	for j in 720:
		re.step(sim, {"now": e.t + float(j + 1) * 10.0 + 5.0, "home_offers": {}})
	var led := re.ledger()
	var worst := 0.0
	for it in Economy.ITEMS:
		var now := 0.0
		for sid: int in re.sites:
			if (re.sites[sid] as EconSiteDef).targets.has(it):
				now += re.stock(sid, it)
		for s in re.shipments:
			if (s["item"] as String) == it:
				now += s["units"] as float
		var l := led[it] as Dictionary
		var rhs := (start[it] as float) + (l["made"] as float) + (l["traded"] as float)
		worst = maxf(worst, absf(now + (l["used"] as float) + (l["lost"] as float) - rhs) / maxf(1.0, rhs))
	_check("place_v2 old save: conservation over the next 2 h (%s), shipments keep flowing (%d at the load, %d now)" % [String.num_scientific(worst), arrived_before, re.shipments.size()],
			worst <= 1.0e-6 and re.next_id > e.next_id, str(worst))
	var again := JSON.parse_string(JSON.stringify(re.to_dict())) as Dictionary
	_check("place_v2 old save: the next save carries the p2 layout version and reloads with its f", str(again.get("lv", "")).ends_with(",p2")
			and EconSim.from_dict(again, g, e._owners, re.t).f == re.f)
	_knob(false)


## ES1 (docs/plan-econ-stability.md steps 5 and 6): the specialist multiplier 1.0 and the reach 10 on the v2 placement. Coverage with the
## pirate lanes blocked and no balance error on seeds 1-16 (mult 1.0, hops 8 and 10) and coverage on seeds 17-32 (hops 10); mult 2.0 and
## hops 8 stay what they were; the layout version names a changed multiplier.
func _test_es1_specialist_and_hops() -> void:
	_knob(true)
	var tu := Tuning.g()
	tu.econ_specialist_mult = 1.0
	var lv := EconSites.layout_version()
	_check("ES1: a specialist multiplier of 1.0 changes the layout version (%s)" % lv, lv.ends_with(",p2,m1.00"))
	for hops: int in [8, 10]:
		tu.econ_route_hops = hops
		var bad := PackedStringArray()
		var red: Array[int] = []
		for sd in SEEDS:
			var m := _measure(sd, false)
			if not ((m["cov"] as Dictionary)["ok"] as bool):
				red.append(sd)
			for e in (m["rep"] as Dictionary)["errors"] as PackedStringArray:
				if not e.begins_with("coverage:"):
					bad.append("seed %d: %s" % [sd, e])
		_check("ES1: mult 1.0, hops %d: no balance error on seeds 1-16 (S/D 1.15-1.30, rates, intervals)" % hops, bad.is_empty(), "; ".join(bad.slice(0, 3)))
		_check("ES1: mult 1.0, hops %d: coverage 16/16 on seeds 1-16, pirate lanes blocked" % hops, red.is_empty(), str(red))
	tu.econ_route_hops = 10
	var red2: Array[int] = []
	for sd in range(17, 33):
		if not ((_measure(sd, false)["cov"] as Dictionary)["ok"] as bool):
			red2.append(sd)
	_check("ES1: mult 1.0, hops 10: coverage 16/16 on seeds 17-32", red2.is_empty(), str(red2))
	_knob(true)
	tu.econ_specialist_mult = 2.0
	_check("ES1: mult 2.0 keeps the p2 layout version", EconSites.layout_version().ends_with(",p2") and not EconSites.layout_version().contains(",m"))
	_knob(false)
