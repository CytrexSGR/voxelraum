extends SceneTree
## P4 missions: offers, the seven mission kinds from accept to payout, reputation, abandon, scan data
## (docs/plan-world-1.md). Run: godot --audio-driver Dummy --headless --path . --script tests/test_missions.gd

const KINDS: Array[String] = ["clear", "haul", "deliver", "ship_order", "scan", "showcase", "repair_gate"]
## Jobs that are filled with tradable goods, and what each pays on base price x ring factor (economy on).
const GOODS_REWARD_F := {"deliver": 1.5, "resupply": 1.4, "supply": 1.3}

var _failed := 0
var _holder: Node3D
var _state: GameState
var _board: MissionBoard
var _events: WorldEvents
var _ship: Ship
var _home: Station
var _outposts: Array[Dictionary] = []
var _notes: Array[String] = []


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	Tuning.g().unlimited_hold = true
	_run()


func _run() -> void:
	_holder = Node3D.new()
	root.add_child(_holder)
	await _setup(1234)
	_test_offers()
	_test_kinds_present()
	_test_clear()
	await _test_haul()
	_test_deliver()
	_test_deliver_econ_reward()
	_test_ship_order()
	_test_scan()
	await _test_showcase()
	_test_repair_gate()
	_test_abandon_and_limit()
	_test_scan_data()
	_test_scan_needs_unscanned_wrecks()
	_test_save_roundtrip()
	await _test_shelf_jobs()
	await _test_showcase_pays_once()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _setup(seed_value: int) -> void:
	_state = GameState.new_game(seed_value)
	_state.credits = 10000
	_events = WorldEvents.new()
	_events.notify.connect(func(text: String, _l: int, _a: String) -> void: _notes.append(text))
	if _board != null:
		_board.queue_free()
	_board = MissionBoard.new()
	root.add_child(_board)
	_board.bind(_state, _events)
	if _ship == null:
		_ship = _mk_ship()
	_board.ship_override = _ship
	_ship.goods.clear()
	_ship.cargo.clear()
	_outposts.clear()
	for s in _state.galaxy.systems:
		for e in SystemContent.describe(s, _state.galaxy).stations:
			if (e["kind"] as int) == NpcStation.Kind.OUTPOST:
				_outposts.append(e)
	await physics_frame


func _mk_ship() -> Ship:
	var g := VoxelGrid.new(16, 8, 12)
	for z in 12:
		for x in 16:
			g.set_at(x, 0, z, Blocks.S_HULL)
	g.set_at(0, 0, 0, Blocks.CORE)
	var s := Ship.new()
	_holder.add_child(s)
	s.setup_ship({"grid": g, "voxel_size": 0.5, "cockpit": Vector3(1, 3, 1)}, 0)
	return s


## First offer of `kind` over epochs 0..59 and all outposts that give it. Sets the world time to that epoch.
func _find_offer(kind: String) -> Dictionary:
	for ep in 60:
		_state.world_time = float(ep) * Tuning.g().mission_refresh_s + 1.0
		for e in _outposts:
			var def := Factions.get_def(e["faction"] as String)
			if def == null or not def.mission_kinds.has(kind):
				continue
			for o in _board.offers(e["id"] as String):
				if (o["kind"] as String) == kind:
					return o
	return {}


func _reset_missions() -> void:
	_state.missions.clear()
	_ship.goods.clear()
	_ship.cargo.clear()
	_state.market.erase(MissionBoard.TAKEN_KEY)


# --- offers ---------------------------------------------------------------------------------

func _test_offers() -> void:
	_check("outposts exist", _outposts.size() >= 4, str(_outposts.size()))
	var good := true
	var det := true
	var count_ok := true
	var any := 0
	var why := ""
	var differ := false
	for e in _outposts:
		var id := e["id"] as String
		var def := Factions.get_def(e["faction"] as String)
		for ep in 6:
			_state.world_time = float(ep) * Tuning.g().mission_refresh_s + 3.0
			var a := _board.offers(id)
			_state.world_time += 17.0
			var b := _board.offers(id)
			if a.size() != b.size():
				det = false
			else:
				for i in a.size():
					if (a[i]["uid"] as String) != (b[i]["uid"] as String) or (a[i]["reward_cr"] as int) != (b[i]["reward_cr"] as int) \
							or (a[i]["title"] as String) != (b[i]["title"] as String):
						det = false
			if a.size() > 3:
				count_ok = false
			any += a.size()
			for o in a:
				if def == null or not def.mission_kinds.has(o["kind"] as String):
					good = false
					why = "%s offers %s" % [e["faction"], o["kind"]]
			if ep > 0:
				_state.world_time = 3.0
				var first := _board.offers(id)
				if first.size() != a.size():
					differ = true
				else:
					for i in first.size():
						if (first[i]["uid"] as String) != (a[i]["uid"] as String):
							differ = true
	_check("offers are the same within an epoch", det)
	_check("at most three offers per station", count_ok)
	_check("a station only offers kinds of its faction", good, why)
	_check("outposts offer something", any > 0, str(any))
	_check("offers differ between epochs", differ)
	# Non-outposts offer nothing.
	var tp := ""
	for s in _state.galaxy.systems:
		for e in SystemContent.describe(s, _state.galaxy).stations:
			if (e["kind"] as int) == NpcStation.Kind.TRADE_POST and tp == "":
				tp = e["id"] as String
	_check("a trade post gives no missions", _board.offers(tp).is_empty())
	_check("the home station gives no missions", _board.offers("home").is_empty())


func _test_kinds_present() -> void:
	var missing: Array[String] = []
	for k in KINDS:
		if _find_offer(k).is_empty():
			missing.append(k)
	_check("every mission kind is offered somewhere (seed 1234)", missing.is_empty(), str(missing))
	_state.world_time = 0.0


# --- helpers for payouts -----------------------------------------------------------------------

func _accept_found(kind: String) -> Dictionary:
	_reset_missions()
	var o := _find_offer(kind)
	if o.is_empty():
		return {}
	var rep0 := _state.rep(o["faction"] as String)
	var cr0 := _state.credits
	var r := _board.accept(o)
	if r != "":
		_check("accept %s" % kind, false, r)
		return {}
	var m := _board.find(_state.mission_seq)
	m["_rep0"] = rep0
	m["_cr0"] = cr0
	return m


func _paid(m: Dictionary, cr: int) -> bool:
	var fid := m["faction"] as String
	var rep_expect := mini(GameState.REP_MAX, (m["_rep0"] as int) + (m["reward_rep"] as int))
	return _state.credits == (m["_cr0"] as int) + cr and _state.rep(fid) == rep_expect \
		and _board.find(m["id"] as int).is_empty()


# --- the seven kinds -----------------------------------------------------------------------------

func _test_clear() -> void:
	var m := _accept_found("clear")
	if m.is_empty():
		_check("clear: offer found and accepted", false)
		return
	var sys := m["system"] as int
	var kills := m["kills"] as int
	_check("clear: an active mission with kills", kills >= 2 and _board.active_count() == 1, str(kills))
	_check("clear: extra pirates are the kills still to make", _board.extra_pirates(sys) == kills and _board.extra_pirates(sys + 1000) == 0)
	_events.pirate_killed.emit(sys + 1, null)
	_check("clear: a kill elsewhere does not count", (_board.find(m["id"] as int)["progress"] as float) == 0.0)
	for i in kills - 1:
		_events.pirate_killed.emit(sys, null)
	_check("clear: one kill short is not done", not _board.find(m["id"] as int).is_empty()
		and _board.extra_pirates(sys) == 1)
	_events.pirate_killed.emit(sys, null)
	_check("clear: the last kill pays credits and reputation exactly", _paid(m, m["reward_cr"] as int),
		"credits %d expected %d" % [_state.credits, (m["_cr0"] as int) + (m["reward_cr"] as int)])
	_check("clear: no more extra pirates", _board.extra_pirates(sys) == 0)


func _test_haul() -> void:
	var m := _accept_found("haul")
	if m.is_empty():
		_check("haul: offer found and accepted", false)
		return
	var key := MissionBoard.freight_key(m["id"] as int)
	var units := m["units"] as float
	_check("haul: the freight is in the hold", is_equal_approx(_ship.hold_units(key), units), "%f" % _ship.hold_units(key))
	var dest := m["station"] as String
	_events.docked.emit("home")
	_check("haul: docking elsewhere does nothing", not _board.find(m["id"] as int).is_empty())
	_events.undocked.emit("home")
	_events.docked.emit(dest)
	_check("haul: arriving with the freight pays exactly", _paid(m, m["reward_cr"] as int), "credits %d" % _state.credits)
	_check("haul: the freight left the hold", _ship.hold_units(key) == 0.0)
	# Freight missing at the destination: no payout.
	var m2 := _accept_found("haul")
	if not m2.is_empty():
		var key2 := MissionBoard.freight_key(m2["id"] as int)
		_ship.take_hold(key2, 1.0e9)
		_events.docked.emit(m2["station"] as String)
		_check("haul: without the freight nothing is paid", not _board.find(m2["id"] as int).is_empty()
			and _state.credits == (m2["_cr0"] as int))
	_events.undocked.emit("")
	await physics_frame


func _test_deliver() -> void:
	var m := _accept_found("deliver")
	if m.is_empty():
		_check("deliver: offer found and accepted", false)
		return
	var item := m["item"] as String
	var units := m["units"] as float
	_check("deliver: not at the giver", _board.deliver(m["id"] as int) != "")
	_events.docked.emit(m["giver"] as String)
	_check("deliver: nothing in the hold", _board.deliver(m["id"] as int) == "Nothing to deliver")
	_ship.put_goods(item, floorf(units / 2.0))
	_check("deliver: half is accepted", _board.deliver(m["id"] as int) == "" and not _board.find(m["id"] as int).is_empty()
		and is_equal_approx(_board.find(m["id"] as int)["progress"] as float, floorf(units / 2.0)))
	_ship.put_goods(item, units * 2.0)
	_check("deliver: the rest completes", _board.deliver(m["id"] as int) == "" and _paid(m, m["reward_cr"] as int))
	_check("deliver: only what was needed left the hold", is_equal_approx(_ship.hold_units(item), units * 2.0 - (units - floorf(units / 2.0))),
		"%f" % _ship.hold_units(item))
	_events.undocked.emit(m["giver"] as String)


## E4 (docs/plan-economy.md Decision 13): with the economy on a deliver offer pays 1.5 x base price x ring factor (never
## the going price, which the player moves himself), off it keeps 1.6 x the base price; the same rng gives the same units.
func _test_deliver_econ_reward() -> void:
	var was_on := Tuning.g().econ_enabled
	var tried := 0
	var ok_off := true
	var ok_on := true
	var why := ""
	for e in _outposts:
		var def := Factions.get_def(e["faction"] as String)
		var info := _state.galaxy.get_system(Trade.system_of(e["id"] as String))
		if def == null or def.deliver_items.is_empty():
			continue
		Tuning.g().econ_enabled = false
		var off := _board._gen_deliver(e, info, def, Galaxy.make_rng(77))
		Tuning.g().econ_enabled = true
		var on := _board._gen_deliver(e, info, def, Galaxy.make_rng(77))
		Tuning.g().econ_enabled = was_on
		if off.is_empty() or on.is_empty():
			continue
		tried += 1
		var units := off["units"] as float
		if (on["units"] as float) != units:
			ok_on = false
			why = "rng drifted"
		if (off["reward_cr"] as int) != roundi(1.6 * (Economy.BASE_PRICE.get(off["item"], 1.0) as float) * units):
			ok_off = false
			why = "off: %d" % (off["reward_cr"] as int)
		if (on["reward_cr"] as int) != _econ_reward(on, info):
			ok_on = false
			why = "on: %d vs %d" % [on["reward_cr"] as int, _econ_reward(on, info)]
	_check("deliver reward: offers were generated", tried >= 1, str(tried))
	_check("deliver reward: economy off keeps 1.6 x the base price", ok_off, why)
	_check("deliver reward: economy on pays 1.5 x base price x ring factor", ok_on, why)


## A blueprint clip that meets `spec` (length from its longest side at half a metre per cell).
func _clip_for(spec: Dictionary) -> VoxelClip:
	var cls := ShipClasses.get_def(spec["class"] as String)
	var sx := ceili(cls.length_min_m / 0.5) + 2
	var min_cells := spec["min_cells"] as int
	var sz := 40
	var g := VoxelGrid.new(sx, 12, sz)
	var layer := 0
	while g.count < min_cells + 400 and layer < 10:
		for z in sz:
			for x in sx:
				g.set_at(x, layer, z, Blocks.S_HULL)
		layer += 1
	var mods := spec["modules"] as Dictionary
	var y := layer
	for k: Variant in mods:
		var fam := int(str(k))
		var need := mods[k] as int
		var best := 0
		for m: int in Modules.FAMILY:
			if (Modules.FAMILY[m] as int) == fam and Economy.cost_of(m).size() > 0:
				if best == 0 or (Modules.POWER.get(m, 1) as int) < (Modules.POWER.get(best, 1) as int):
					best = m
		if best == 0:
			best = fam
		var tries := 0
		var xx := 1
		var zz := 1
		while MissionBoard.clip_units(VoxelClip.from_region(g, Vector3i.ZERO, Vector3i(sx - 1, y + 4, sz - 1)), fam) < need and tries < 400:
			tries += 1
			if not Modules.stamp(g, Vector3i(xx, y, zz), best, 0):
				pass
			xx += 7
			if xx > sx - 8:
				xx = 1
				zz += 7
				if zz > sz - 8:
					zz = 1
					y += 5
					if y + 5 >= g.sy:
						break
	return VoxelClip.from_region(g, Vector3i.ZERO, Vector3i(sx - 1, g.sy - 1, sz - 1))


func _test_ship_order() -> void:
	var m := _accept_found("ship_order")
	if m.is_empty():
		_check("ship_order: offer found and accepted", false)
		return
	var spec := m["spec"] as Dictionary
	var keys_ok := true
	for k: Variant in (spec["modules"] as Dictionary):
		if str(k) == "" or int(str(k)) <= 0:
			keys_ok = false
	_check("ship_order: spec has a class, min cells and module keys", spec.has("class") and spec.has("min_cells") and keys_ok, str(spec))
	_events.docked.emit(m["giver"] as String)
	_check("ship_order: no blueprint chosen", _board.deliver(m["id"] as int, null) == "Choose a blueprint")
	var small := VoxelClip.from_region(_ship.grid, Vector3i.ZERO, Vector3i(3, 1, 3))
	_check("ship_order: a too small blueprint is refused with a reason", MissionBoard.check_order(spec, small) != "",
		MissionBoard.check_order(spec, small))
	var clip := _clip_for(spec)
	_check("ship_order: the test blueprint meets the spec", clip != null and MissionBoard.check_order(spec, clip) == "",
		MissionBoard.check_order(spec, clip) if clip != null else "null clip")
	if clip == null:
		return
	var cost := clip.cost()
	_check("ship_order: materials missing in the hold", _board.deliver(m["id"] as int, clip) != "" and not _board.find(m["id"] as int).is_empty())
	# A part delivery: what is aboard is handed in, the mission says what is still missing.
	var first := cost.keys()[0] as String
	_ship.put_goods(first, 1.0)
	_check("ship_order: a part of the bill is taken", _board.deliver(m["id"] as int, clip) == "" and not _board.find(m["id"] as int).is_empty()
			and is_zero_approx(_ship.hold_units(first)), str(_ship.goods))
	_check("ship_order: the mission shows what is still missing", is_equal_approx((m.get("missing", {}) as Dictionary).get(first, 0.0) as float,
			(cost[first] as float) - 1.0) and (m["title"] as String).contains("needs"), "%s %s" % [str(m.get("missing")), m["title"]])
	var kept := GameState.from_dict(JSON.parse_string(JSON.stringify(_state.to_dict())) as Dictionary)
	var kept_given := 0.0
	for x in kept.missions:
		if (x["id"] as int) == (m["id"] as int):
			kept_given = (x.get("given", {}) as Dictionary).get(first, 0.0) as float
	_check("ship_order: the part handed in survives a save", is_equal_approx(kept_given, 1.0), str(kept_given))
	var rest := cost.duplicate()
	rest[first] = (cost[first] as float) - 1.0
	for it: String in rest:
		_ship.put_goods(it, (rest[it] as float) + 1.0)
	var expect := mini(roundi(1.25 * Economy.value_cr(cost)), 30000)
	var res := _board.deliver(m["id"] as int, clip)
	_check("ship_order: delivery succeeds", res == "", res)
	_check("ship_order: a large order pays 30 000 at most", MissionBoard.order_pay({Economy.STEEL: 100000.0}) == 30000,
		str(MissionBoard.order_pay({Economy.STEEL: 100000.0})))
	_check("ship_order: pays 1.25 x material value and the stated reputation", _paid(m, expect),
		"credits %d expected %d" % [_state.credits, (m["_cr0"] as int) + expect])
	var left_ok := true
	for it: String in cost:
		if absf(_ship.hold_units(it) - 1.0) > 0.01:
			left_ok = false
	_check("ship_order: exactly the blueprint's materials left the hold", left_ok)
	_events.undocked.emit(m["giver"] as String)


func _test_scan() -> void:
	var m := _accept_found("scan")
	if m.is_empty():
		_check("scan: offer found and accepted", false)
		return
	var n := int(m["units"] as float)
	for i in n - 1:
		_events.wreck_scanned.emit("s0_0")
	_check("scan: one scan short is not done", not _board.find(m["id"] as int).is_empty())
	_events.wreck_scanned.emit("s0_0")
	_check("scan: the last scan pays exactly", _paid(m, m["reward_cr"] as int), "credits %d" % _state.credits)


## A wreck is scanned once: no scan offer asks for more wrecks than the galaxy still has unscanned.
func _test_scan_needs_unscanned_wrecks() -> void:
	_reset_missions()
	var wrecks: Array[String] = []
	for s in _state.galaxy.systems:
		for e in SystemContent.describe(s, _state.galaxy).stations:
			if (e["kind"] as int) == NpcStation.Kind.WRECK:
				wrecks.append(e["id"] as String)
	_check("scan: the galaxy has wrecks", wrecks.size() > 3, str(wrecks.size()))
	for i in wrecks.size() - 1:
		_state.scanned[wrecks[i]] = true
	var most := 0
	for ep in 30:
		_state.world_time = float(ep) * Tuning.g().mission_refresh_s + 1.0
		for e in _outposts:
			for o in _board.offers(e["id"] as String):
				if (o["kind"] as String) == "scan":
					most = maxi(most, int(o["units"] as float))
	_check("scan: with one wreck left no offer asks for more", most == 1, str(most))
	_state.scanned[wrecks[wrecks.size() - 1]] = true
	_check("scan: with every wreck scanned nothing is offered", _find_offer("scan").is_empty())
	_state.scanned.clear()


func _beauty_grid(beautiful: bool) -> VoxelGrid:
	var g := VoxelGrid.new(40, 10, 40)
	g.set_at(0, 0, 0, Blocks.CORE)
	for z in 40:
		for y in 4:
			for x in 40:
				if x == 0 and y == 0 and z == 0:
					continue
				var paint := (1 + ((x / 3 + z / 3) % 8)) if beautiful else 0
				g.set_at(x, y, z, Blocks.S_HULL, 128, 0, paint)
	if beautiful:
		for z in range(1, 40, 4):
			for x in range(1, 20, 2):
				g.set_at(x, 4, z, Blocks.LIGHT)
				g.set_at(39 - x, 4, z, Blocks.LIGHT)
		for id in Blocks.COUNT:
			if Blocks.SHAPE[id] == Blocks.SHAPE_PROP and id != Blocks.LIGHT:
				for z in range(2, 40, 5):
					for x in range(3, 20, 4):
						g.set_at(x, 4, z, id)
						g.set_at(39 - x, 4, z, id)
				break
	return g


func _test_showcase() -> void:
	_home = Station.new()
	_holder.add_child(_home)
	_home.setup_station({"grid": _beauty_grid(false), "voxel_size": 1.0})
	_board.home_override = _home
	var m := _accept_found("showcase")
	if m.is_empty():
		_check("showcase: offer found and accepted", false)
		return
	var want := m["score"] as int
	_check("showcase: the plain station is below the wanted score", Beauty.score(_home.grid) < want, str(Beauty.score(_home.grid)))
	var gallery := m["giver"] as String
	_events.docked.emit(gallery)
	_check("showcase: the plain station is not paid", not _board.find(m["id"] as int).is_empty() and _state.credits == (m["_cr0"] as int))
	_events.undocked.emit(gallery)
	var nice := Station.new()
	_holder.add_child(nice)
	nice.setup_station({"grid": _beauty_grid(true), "voxel_size": 1.0})
	_board.home_override = nice
	_check("showcase: the decorated station reaches the wanted score", Beauty.score(nice.grid) >= want,
		"%d vs %d" % [Beauty.score(nice.grid), want])
	_events.docked.emit(gallery)
	_check("showcase: the decorated station is paid exactly", _paid(m, m["reward_cr"] as int), "credits %d" % _state.credits)
	_events.undocked.emit(gallery)
	_board.home_override = null
	nice.queue_free()
	_home.queue_free()
	await physics_frame


func _test_repair_gate() -> void:
	var m := _accept_found("repair_gate")
	if m.is_empty():
		_check("repair_gate: offer found and accepted", false)
		return
	var link := m["link"] as int
	var l: Dictionary = _state.galaxy.links[link]
	var cost := (m["spec"] as Dictionary)["cost"] as Dictionary
	_check("repair_gate: the lane is damaged and closed", (l["state"] as int) == Galaxy.Lane.DAMAGED and not _state.galaxy.lane_open(l, _state))
	var a := l["a"] as int
	var b := l["b"] as int
	var before := _state.galaxy.route(a, b, _state)
	_check("repair_gate: the cost is a few hundred credits of goods", not cost.is_empty() and Economy.value_cr(cost) > 0.0)
	_check("repair_gate: without the goods nothing happens", not _board.try_repair(link, _ship) and not _state.repaired_links.has(link))
	for it: String in cost:
		_ship.put_goods(it, (cost[it] as float) - 1.0)
	var aboard := _ship.goods.duplicate()
	_check("repair_gate: one unit short, the hold could carry it all: nothing is taken", not _board.try_repair(link, _ship)
		and _ship.goods == aboard and not (m["missing"] as Dictionary).is_empty(), str(_ship.goods))
	var cap := _ship.cargo_cap
	_ship.cargo_cap = 5.0   # a hold too small for the bill brings it in parts
	_check("repair_gate: one unit short is taken as a part, the lane stays closed", not _board.try_repair(link, _ship)
		and not _state.repaired_links.has(link))
	var missing_ok := true
	for it: String in cost:
		if not is_zero_approx(_ship.hold_units(it)) or not is_equal_approx((m.get("missing", {}) as Dictionary).get(it, 0.0) as float, 1.0):
			missing_ok = false
	_check("repair_gate: the part is out of the hold, one of each is still missing", missing_ok, "%s %s" % [str(_ship.goods), str(m.get("missing"))])
	_ship.cargo_cap = cap
	var twin := m.duplicate(true)
	twin["id"] = 900001
	_state.missions.append(twin)
	var rep := _state.rep(twin["faction"] as String)
	_board.abandon(900001)
	_check("abandon: goods handed in as a part come back aboard", _ship.goods == aboard, "%s, was %s" % [_ship.goods, aboard])
	_state.reputation[twin["faction"]] = rep
	for it: String in cost:
		_ship.take_hold(it, 1.0e9)
	for it: String in cost:
		_ship.put_goods(it, 1.0 + 3.0)
	var repaired: Array[int] = []
	_events.gate_repaired.connect(func(lk: int) -> void: repaired.append(lk))
	_check("repair_gate: with the goods the lane is repaired", _board.try_repair(link, _ship) and _state.repaired_links.has(link))
	_check("repair_gate: gate_repaired is emitted", repaired == [link], str(repaired))
	_check("repair_gate: the lane is open now", _state.galaxy.lane_open(l, _state))
	var after := _state.galaxy.route(a, b, _state)
	_check("repair_gate: Galaxy.route finds a way across", after.size() >= 2 and after[0] == a and after[after.size() - 1] == b
		and (before.is_empty() or after.size() <= before.size()), "before %s after %s" % [str(before), str(after)])
	_check("repair_gate: pays the reward and reputation", _paid(m, m["reward_cr"] as int), "credits %d" % _state.credits)
	var left_ok := true
	for it: String in cost:
		if absf(_ship.hold_units(it) - 3.0) > 0.01:
			left_ok = false
	_check("repair_gate: exactly the cost left the hold", left_ok)
	_check("repair_gate: a repaired lane is not offered again", _find_offer_for_link(link).is_empty())


func _find_offer_for_link(link: int) -> Dictionary:
	for ep in 60:
		_state.world_time = float(ep) * Tuning.g().mission_refresh_s + 1.0
		for e in _outposts:
			for o in _board.offers(e["id"] as String):
				if (o["kind"] as String) == "repair_gate" and (o["link"] as int) == link:
					return o
	return {}


# --- abandon, limit ------------------------------------------------------------------------------

func _test_abandon_and_limit() -> void:
	_reset_missions()
	_state.world_time = 0.0
	# Accept up to the limit from whatever is offered, hauls included.
	var taken: Array[Dictionary] = []
	var haul := _find_offer("haul")
	var rep_before := 0
	if not haul.is_empty():
		rep_before = _state.rep(haul["faction"] as String)
		_check("abandon: accepting the haul works", _board.accept(haul) == "")
		var id := _state.mission_seq
		var key := MissionBoard.freight_key(id)
		_check("abandon: freight is aboard", _ship.hold_units(key) > 0.0)
		_board.abandon(id)
		_check("abandon: the mission is gone, freight too, reputation -2",
			_board.find(id).is_empty() and _ship.hold_units(key) == 0.0
			and _state.rep(haul["faction"] as String) == rep_before - 2,
			"rep %d -> %d" % [rep_before, _state.rep(haul["faction"] as String)])
	_reset_missions()
	var max_active := Tuning.g().missions_max_active
	var kinds_seen: Dictionary = {}
	for k: String in ["scan", "showcase", "deliver", "clear", "repair_gate", "haul"]:
		if taken.size() >= max_active:
			break
		var o := _find_offer(k)
		if o.is_empty() or kinds_seen.has(o["uid"]):
			continue
		if _board.accept(o) == "":
			taken.append(o)
			kinds_seen[o["uid"]] = true
	_check("limit: %d missions are accepted" % max_active, _board.active_count() == max_active, str(_board.active_count()))
	var extra := _find_offer("scan")
	var extra2 := {}
	for k: String in ["clear", "deliver", "showcase", "scan", "haul", "repair_gate", "ship_order"]:
		var o := _find_offer(k)
		if not o.is_empty() and not kinds_seen.has(o["uid"]):
			extra2 = o
			break
	if extra.is_empty():
		extra = extra2
	if not extra2.is_empty():
		extra = extra2
	if not extra.is_empty():
		var r := _board.accept(extra)
		_check("limit: one more is refused with a reason", r != "" and _board.active_count() == max_active, r)
	# A taken offer does not come back in the same epoch.
	var first := taken[0]
	var gone := true
	_state.world_time = _epoch_time_of(first["uid"] as String)
	for o in _board.offers(first["giver"] as String):
		if (o["uid"] as String) == (first["uid"] as String):
			gone = false
	_check("a taken offer is not offered again", gone)
	_reset_missions()


func _epoch_time_of(uid: String) -> float:
	var ep := int(uid.get_slice(":", 1))
	return float(ep) * Tuning.g().mission_refresh_s + 1.0


# --- scan data -------------------------------------------------------------------------------------

func _test_scan_data() -> void:
	_reset_missions()
	_state.world_time = 0.0
	var wreck := {}
	var sal := {}
	for s in _state.galaxy.systems:
		for e in SystemContent.describe(s, _state.galaxy).stations:
			if (e["kind"] as int) == NpcStation.Kind.WRECK and wreck.is_empty() and (e["section"] as String) != "":
				wreck = e
			if sal.is_empty() and Trade.buys_scan_data(e):
				sal = e
	_check("a wreck with a blueprint section and a scan buyer exist", not wreck.is_empty() and not sal.is_empty())
	if wreck.is_empty() or sal.is_empty():
		return
	var wid := wreck["id"] as String
	var section := wreck["section"] as String
	var sys := Trade.system_of(wid)
	var ring := maxi(_state.galaxy.get_system(sys).ring, 1)
	_state.scans_unsold = PackedStringArray([wid])
	var no_data := Trade.sell_scan_data(_state, _ship, sal)
	_check("scan data: without the data in the hold nothing is sold", (no_data["count"] as int) == 0 and _state.scans_unsold.size() == 1)
	_ship.put_goods(Economy.SCAN_DATA, 1.0)
	var cr0 := _state.credits
	var rep0 := _state.rep("salvagers")
	var res := Trade.sell_scan_data(_state, _ship, sal)
	_check("scan data: sold for 250 x ring", (res["count"] as int) == 1 and (res["credits"] as int) == 250 * ring
		and _state.credits == cr0 + 250 * ring, "%s" % str(res))
	_check("scan data: +3 Salvager reputation", _state.rep("salvagers") == mini(GameState.REP_MAX, rep0 + 3),
		"%d -> %d" % [rep0, _state.rep("salvagers")])
	_check("scan data: the wreck's blueprint is added", _state.owned_blueprints.has(section) and (res["blueprints"] as Array[String]).has(section))
	_check("scan data: unsold list is empty", _state.scans_unsold.is_empty())
	var n_bp := _state.owned_blueprints.count(section)
	_state.scans_unsold = PackedStringArray([wid])
	_ship.put_goods(Economy.SCAN_DATA, 1.0)
	var res2 := Trade.sell_scan_data(_state, _ship, sal)
	_check("scan data: selling the same wreck again adds the blueprint once only", (res2["count"] as int) == 1
		and _state.owned_blueprints.count(section) == n_bp and n_bp == 1, "%d copies" % _state.owned_blueprints.count(section))
	# A buyer that is not a Salvager station does not buy.
	var other := {}
	for e in _outposts:
		if not Trade.buys_scan_data(e):
			other = e
			break
	if not other.is_empty():
		_state.scans_unsold = PackedStringArray([wid])
		_ship.put_goods(Economy.SCAN_DATA, 1.0)
		_check("scan data: other factions do not buy it", (Trade.sell_scan_data(_state, _ship, other)["count"] as int) == 0)
	_state.scans_unsold = PackedStringArray()


# --- save ----------------------------------------------------------------------------------------

func _test_save_roundtrip() -> void:
	_reset_missions()
	_state.world_time = 0.0
	var o := _find_offer("ship_order")
	if o.is_empty():
		_check("save: a ship order to round-trip", false)
		return
	_board.accept(o)
	var h := _find_offer("repair_gate")
	if not h.is_empty():
		_board.accept(h)
	var json := JSON.stringify(_state.to_dict())
	var back := GameState.from_dict(JSON.parse_string(json) as Dictionary)
	var ok := back.missions.size() == _state.missions.size()
	var spec_ok := true
	if ok:
		for i in back.missions.size():
			var a := back.missions[i]
			var b := _state.missions[i]
			if (a["kind"] as String) != (b["kind"] as String) or (a["reward_cr"] as int) != (b["reward_cr"] as int):
				ok = false
			if (a["kind"] as String) == "ship_order":
				var sa := a["spec"] as Dictionary
				var sb := b["spec"] as Dictionary
				if MissionBoard.order_text(sa) != MissionBoard.order_text(sb):
					spec_ok = false
	_check("save: missions survive JSON", ok)
	_check("save: a ship order spec keeps its meaning through JSON", spec_ok)
	_reset_missions()


# --- jobs and shelves (economy on) ---------------------------------------------------------------

func _econ_reward(o: Dictionary, info: SystemInfo) -> int:
	var item := o["item"] as String
	var ring_f := 1.0 + 0.15 * maxf(0.0, float((Economy.ORE_RING.get(item, 0) as int) - info.ring))
	return roundi((GOODS_REWARD_F[o["kind"]] as float) * (Economy.BASE_PRICE.get(item, 0.0) as float) * ring_f * (o["units"] as float))


func _all_stations() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for s in _state.galaxy.systems:
		for e in SystemContent.describe(s, _state.galaxy).stations:
			out.append(e)
	return out


## Stations of one system share the shelf of an item the site holds; every other shelf is the station's own.
func _shelf_id(e: Dictionary, item: String) -> String:
	var site := Market.site_of(_state, e)
	return "%s:%s" % ["s%d" % site.sid if site != null and site.targets.has(item) else e["id"] as String, item]


func _goods_offers(stations: Array[Dictionary]) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for e in stations:
		for o in _board.offers(e["id"] as String):
			if GOODS_REWARD_F.has(o["kind"]):
				out.append(o)
	return out


func _world_snapshot() -> Dictionary:
	var stocks := {}
	for sid: int in _state.sim.econ.site_state:
		stocks[sid] = ((_state.sim.econ.site_state[sid] as Dictionary)["stock"] as Dictionary).duplicate()
	var hp: Array[float] = []
	for r in _state.sim.records:
		hp.append(r.station_hp)
	return {"stocks": stocks, "hp": hp, "market": _state.market.duplicate(true), "credits": _state.credits,
		"reputation": _state.reputation.duplicate(), "rep_cr": _state.rep_cr.duplicate(true), "time": _state.world_time}


func _world_restore(snap: Dictionary) -> void:
	for sid: int in (snap["stocks"] as Dictionary):
		(_state.sim.econ.site_state[sid] as Dictionary)["stock"] = ((snap["stocks"] as Dictionary)[sid] as Dictionary).duplicate()
	for i in _state.sim.records.size():
		_state.sim.records[i].station_hp = (snap["hp"] as Array[float])[i]
	_state.market = (snap["market"] as Dictionary).duplicate(true)
	_state.credits = snap["credits"] as int
	_state.reputation = (snap["reputation"] as Dictionary).duplicate()
	_state.rep_cr = (snap["rep_cr"] as Dictionary).duplicate(true)
	_state.world_time = snap["time"] as float
	_state.missions.clear()
	_ship.goods.clear()


## Accepts `o`, docks where the goods are wanted and hands in the hold. True when that completed the job.
func _fill(o: Dictionary) -> bool:
	if _board.accept(o) != "":
		return false
	var id := _state.mission_seq
	_events.docked.emit(o["station"] as String)
	_board.deliver(id)
	_events.undocked.emit(o["station"] as String)
	return _board.find(id).is_empty()


func _test_shelf_jobs() -> void:
	await _setup(1234)
	var tu := Tuning.g()
	var was := tu.econ_enabled
	tu.econ_enabled = true
	_state.credits = 100000000
	# Damaged stations ask for resupply; every third shelf of a site is nearly bare and asks for supply.
	for r in _state.sim.records:
		r.station_hp = 0.5
	var econ := _state.sim.econ
	var n_bare := 0
	for sid: int in econ.sites:
		var st := (econ.site_state[sid] as Dictionary)["stock"] as Dictionary
		for it: String in (econ.sites[sid] as EconSiteDef).targets:
			n_bare += 1
			if n_bare % 3 == 0:
				st[it] = 0.05 * econ.target(sid, it)
	var stations := _all_stations()
	var start := _world_snapshot()
	var kinds := {}
	var n := 0
	var covered := 0
	var earns := 0
	var wrong_reward := 0
	var why := ["", "", ""]
	for ep in 3:
		_world_restore(start)
		_state.world_time = float(ep) * tu.mission_refresh_s + 1.0
		var at := _world_snapshot()
		var offers := _goods_offers(stations)
		for o in offers:
			_world_restore(at)
			n += 1
			kinds[o["kind"]] = true
			var item := o["item"] as String
			var units := o["units"] as float
			var dest := Trade.entry_of(_state, o["station"] as String)
			var info := _state.galaxy.get_system(Trade.system_of(dest["id"] as String))
			var shelf := Market.stock(_state, dest, item) if Market.trades(dest, _state).has(item) else 0.0
			if shelf >= units:
				covered += 1
				why[0] = "%s %s %s: %.0f on the shelf, %.0f asked" % [o["uid"], o["kind"], item, shelf, units]
			if (o["reward_cr"] as int) != _econ_reward(o, info):
				wrong_reward += 1
				why[1] = "%s %s: %d vs %d" % [o["uid"], o["kind"], o["reward_cr"] as int, _econ_reward(o, info)]
			var c0 := _state.credits
			Trade.buy(_state, _ship, dest, info, item, minf(units, floorf(shelf)))
			_fill(o)
			Trade.sell(_state, _ship, dest, info, item, _ship.hold_units(item))
			if _state.credits > c0:
				earns += 1
				why[2] = "%s %s %s: +%d" % [o["uid"], o["kind"], item, _state.credits - c0]
	_check("shelf jobs: deliver, resupply and supply are all offered (%d offers)" % n, kinds.size() == 3 and n > 20, str(kinds.keys()))
	_check("shelf jobs: none asks for what the receiving station has on its shelf", covered == 0, "%d of %d, e.g. %s" % [covered, n, why[0]])
	_check("shelf jobs: the reward is the factor x base price x ring factor", wrong_reward == 0, "%d of %d, e.g. %s" % [wrong_reward, n, why[1]])
	_check("shelf jobs: buying at the receiving station and handing in at once earns nothing", earns == 0, "%d of %d, e.g. %s" % [earns, n, why[2]])

	# The player empties every shelf first, then looks at the board.
	var items: Array[String] = [Economy.PARTS, Economy.STEEL, Economy.TITANIUM, Economy.CRYSTAL]
	var seen := 0
	var loops := 0
	var loop_why := ""
	for ep in 3:
		_world_restore(start)
		_state.world_time = float(ep) * tu.mission_refresh_s + 1.0
		var taken := {}   # shelf -> [units, credits paid]
		for e in stations:
			if Trade.refusal(_state, e) != "":
				continue
			var info := _state.galaxy.get_system(Trade.system_of(e["id"] as String))
			var site := Market.site_of(_state, e)
			for item in Market.trades(e, _state):
				if not items.has(item) and (site == null or not site.targets.has(item)):
					continue
				var have := floorf(Market.stock(_state, e, item))
				_ship.goods.clear()
				var paid := Trade.buy(_state, _ship, e, info, item, have)
				if paid > 0:
					taken[_shelf_id(e, item)] = [have, paid]
		_ship.goods.clear()
		var at := _world_snapshot()
		for o in _goods_offers(stations):
			_world_restore(at)
			var item := o["item"] as String
			var dest := Trade.entry_of(_state, o["station"] as String)
			var got := taken.get(_shelf_id(dest, item), []) as Array
			if got.is_empty() or not Market.trades(dest, _state).has(item):
				continue
			seen += 1
			var info := _state.galaxy.get_system(Trade.system_of(dest["id"] as String))
			_ship.put_goods(item, got[0] as float)
			var c0 := _state.credits
			var done := _fill(o)
			Trade.sell(_state, _ship, dest, info, item, _ship.hold_units(item))
			var net := _state.credits - c0 - (got[1] as int)
			if done and net > 0:
				loops += 1
				loop_why = "%s %s %s: +%d for %.0f units" % [o["uid"], o["kind"], item, net, o["units"] as float]
	_check("shelf jobs: emptying the shelf first earns nothing either (%d jobs on emptied shelves)" % seen, loops == 0, "%d, e.g. %s" % [loops, loop_why])
	_world_restore(start)
	tu.econ_enabled = was


# --- a beauty score pays once --------------------------------------------------------------------

## An open showcase offer asking for `score` from a gallery, {} when none turns up in 60 epochs.
func _find_showcase(score: int) -> Dictionary:
	for ep in 60:
		_state.world_time = float(ep) * Tuning.g().mission_refresh_s + 1.0
		for e in _outposts:
			for o in _board.offers(e["id"] as String):
				if (o["kind"] as String) == "showcase" and (o["score"] as int) == score:
					return o
	return {}


func _test_showcase_pays_once() -> void:
	await _setup(1234)
	var nice := Station.new()
	_holder.add_child(nice)
	nice.setup_station({"grid": _beauty_grid(true), "voxel_size": 1.0})
	_board.home_override = nice
	var beauty := Beauty.score(nice.grid)
	_check("showcase once: the test station reaches the top tier", beauty >= 50, str(beauty))

	# Three jobs held at once (30 first, then 20, then 30 again): one dock pays each score once.
	var held: Array[Dictionary] = [_find_showcase(30), _find_showcase(20)]
	if held[0].is_empty() or held[1].is_empty():
		_check("showcase once: offers for 20 and 30 exist", false)
		return
	var twin := held[0].duplicate(true)
	twin["uid"] = "twin"
	held.append(twin)
	for o in held:
		_board.accept(o)
	var cr0 := _state.credits
	_events.docked.emit(held[0]["giver"] as String)
	_events.undocked.emit(held[0]["giver"] as String)
	_check("showcase once: one dock pays 20 and 30 once each and drops the second 30", _state.credits - cr0 == (600 + 40 * 20) + (600 + 40 * 30)
		and _board.active_count() == 0, "+%d, %d left" % [_state.credits - cr0, _board.active_count()])

	var asked: Array[int] = []
	for ep in 60:
		_state.world_time = float(ep) * Tuning.g().mission_refresh_s + 1.0
		for e in _outposts:
			for o in _board.offers(e["id"] as String):
				if (o["kind"] as String) == "showcase" and not asked.has(o["score"] as int):
					asked.append(o["score"] as int)
	asked.sort()
	_check("showcase once: after 30 only 40 and 50 are asked for", asked == [40, 50], str(asked))

	var back := GameState.from_dict(JSON.parse_string(JSON.stringify(_state.to_dict())) as Dictionary)
	_board.state = back
	_check("showcase once: the paid score survives a save", _find_showcase(30).is_empty() and not _find_showcase(40).is_empty())
	_board.state = _state

	var top := _find_showcase(50)
	_board.accept(top)
	cr0 = _state.credits
	_events.docked.emit(top["giver"] as String)
	_events.undocked.emit(top["giver"] as String)
	_check("showcase once: the top tier pays", _state.credits - cr0 == 600 + 40 * 50, "+%d" % (_state.credits - cr0))
	var any := false
	for score: int in [20, 30, 40, 50]:
		any = any or not _find_showcase(score).is_empty()
	_check("showcase once: at the top there is no showcase offer", not any)
	_board.home_override = null
	nice.queue_free()
	await physics_frame
