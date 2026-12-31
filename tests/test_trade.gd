extends SceneTree
const TimingCalib := preload("res://tests/timing_calib.gd")
## P4 trade: market prices and stock, buy/sell, ship <-> storage transfers, repair, beauty score
## (docs/plan-world-1.md), and the site markets of the economy (E2). The closed stock curve of the old market is tested
## where it still prices: rows a station's site does not hold. Run: godot --audio-driver Dummy --headless --path . --script tests/test_trade.gd

var _failed := 0
var _holder: Node3D
var _state: GameState


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	Tuning.g().unlimited_hold = false
	_run()


func _run() -> void:
	_holder = Node3D.new()
	root.add_child(_holder)
	_state = GameState.new_game(1234)
	_test_prices()
	_test_standing()
	_test_stock()
	_test_epoch_shortage()
	await _test_trade()
	await _test_buy_max()
	await _test_transfer()
	await _test_repair()
	await _test_repair_after_edits()
	await _test_repair_after_undo()
	_test_hostile()
	_test_beauty()
	await _test_site_markets()
	await _test_no_money_pump()
	await _test_slow_pump()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


## First station entry of `kind` (and `faction` when given) anywhere in the galaxy: {"entry", "info"}.
func _find(kind: int, faction := "") -> Dictionary:
	for s in _state.galaxy.systems:
		for e in SystemContent.describe(s, _state.galaxy).stations:
			if (e["kind"] as int) == kind and (faction == "" or (e["faction"] as String) == faction):
				return {"entry": e, "info": s}
	return {}


func _fresh() -> GameState:
	var s := GameState.new_game(1234)
	s.credits = 100000
	return s


## The first trade post row its site does not hold: {"entry", "info", "item"}. Such a row keeps the closed stock curve.
func _unheld() -> Dictionary:
	var state := _fresh()
	for s in _state.galaxy.systems:
		for e in SystemContent.describe(s, _state.galaxy).stations:
			if (e["kind"] as int) != NpcStation.Kind.TRADE_POST:
				continue
			var site := Market.site_of(state, e)
			for it in Market.trades(e):
				if site != null and not site.targets.has(it):
					return {"entry": e, "info": s, "item": it}
	return {}


func _info(ring: int, type: int) -> SystemInfo:
	var i := SystemInfo.new()
	i.ring = ring
	i.type = type
	return i


func _set_stock(state: GameState, entry: Dictionary, item: String, units: float) -> void:
	state.market[entry["id"] as String] = {"t": state.world_time, "stock": {item: units}}


func _ship(cargo_l := true) -> Ship:
	var g := VoxelGrid.new(16, 8, 12)
	for z in 12:
		for x in 16:
			g.set_at(x, 0, z, Blocks.S_HULL)
	g.set_at(0, 0, 0, Blocks.CORE)
	if cargo_l:
		Modules.stamp(g, Vector3i(4, 1, 6), Blocks.CARGO_L, 0)
	var s := Ship.new()
	_holder.add_child(s)
	s.setup_ship({"grid": g, "voxel_size": 0.5, "cockpit": Vector3(1, 3, 1)}, 0)
	return s


# --- prices ---------------------------------------------------------------------------------

func _test_prices() -> void:
	var f := _unheld()
	_check("a trade post with a row its site does not hold exists", not f.is_empty())
	var entry := f["entry"] as Dictionary
	var info := f["info"] as SystemInfo
	var list := Market.trades(entry)
	var legacy := Market.legacy_trades(entry)
	_check("trade post trades 6-8 legacy items", legacy.size() >= 6 and legacy.size() <= 8, str(legacy.size()))
	_check("new goods are appended rows", list.size() == legacy.size() + Market.new_good_rows(entry).size(), str(list.size()))
	_check("trades is deterministic", Market.trades(entry) == list)
	var nest := _find(NpcStation.Kind.NEST)
	if not nest.is_empty():
		_check("a nest trades nothing", Market.trades(nest["entry"] as Dictionary).is_empty())
	var sy := _find(NpcStation.Kind.SHIPYARD)
	if not sy.is_empty():
		var n := Market.legacy_trades(sy["entry"] as Dictionary).size()
		_check("a shipyard trades 6-8 legacy items", n >= 6 and n <= 8, str(n))
	var state := _fresh()
	var item := f["item"] as String
	var target := Market.target_stock(entry, item)
	_check("target stock within 40-400", target >= 40.0 and target <= 400.0, str(target))
	_set_stock(state, entry, item, target * 0.25)
	var p_low := Market.mid_price(state, entry, info, item)
	_set_stock(state, entry, item, target)
	var p_mid := Market.mid_price(state, entry, info, item)
	_set_stock(state, entry, item, target * 4.0)
	var p_high := Market.mid_price(state, entry, info, item)
	_check("price falls as stock rises", p_low > p_mid and p_mid > p_high, "%f %f %f" % [p_low, p_mid, p_high])
	_check("price at target stock is the base price (ring 0 factor aside)",
		p_mid > 0.0 and p_low / p_mid <= 1.6 / 1.0 + 0.001 and p_mid / p_high <= 1.0 / 0.6 + 0.001,
		"%f %f %f" % [p_low, p_mid, p_high])
	# Ring factor: an ore costs more in ring 0 than in a deep ring (ORE_RING is 2 for titanium).
	_set_stock(state, entry, Economy.TITANIUM_ORE, target_of(entry, Economy.TITANIUM_ORE))
	var r0 := Market.mid_price(state, entry, _info(0, SystemInfo.Type.TRADE_HUB), Economy.TITANIUM_ORE)
	var r2 := Market.mid_price(state, entry, _info(2, SystemInfo.Type.TRADE_HUB), Economy.TITANIUM_ORE)
	_check("ring factor: +15% per ring below the ore's ring", absf(r0 / r2 - 1.3) < 0.01 or (Market.shortage(state, entry) != "" and r0 > r2),
		"%f %f" % [r0, r2])
	var belt := Market.mid_price(state, entry, _info(2, SystemInfo.Type.MINING_BELT), Economy.TITANIUM_ORE)
	_check("mining belts sell ore 15% cheaper", absf(belt / r2 - 0.85) < 0.01, "%f %f" % [belt, r2])
	var b := Market.buy_price(state, entry, info, item)
	var s := Market.sell_price(state, entry, info, item)
	_check("spread: buy price above sell price", b > s, "%d %d" % [b, s])


func target_of(entry: Dictionary, item: String) -> float:
	return Market.target_stock(entry, item)


# --- standing -------------------------------------------------------------------------------

func _test_standing() -> void:
	var f := _find(NpcStation.Kind.TRADE_POST)
	var entry := f["entry"] as Dictionary
	var info := f["info"] as SystemInfo
	var fid := entry["faction"] as String
	var item := Market.trades(entry)[0]
	var state := _fresh()
	var all_ok := true
	var why := ""
	var prev_buy := 1 << 30
	var seen: Array[int] = []
	for rep: int in [0, 30, 70]:
		state.reputation[fid] = rep
		var st := state.standing(fid)
		seen.append(st)
		var b := Market.buy_price(state, entry, info, item)
		var s := Market.sell_price(state, entry, info, item)
		if b > prev_buy:
			all_ok = false
			why = "buy price rose with standing at rep %d" % rep
		prev_buy = b
		if s >= b:
			all_ok = false
			why = "sell %d >= buy %d at rep %d" % [s, b, rep]
	_check("better standing never raises the price and the spread stays open", all_ok, why)
	_check("the three reps reach neutral, friendly and allied",
		seen == [GameState.Standing.NEUTRAL, GameState.Standing.FRIENDLY, GameState.Standing.ALLIED], str(seen))
	state.reputation[fid] = 0
	var bonus0 := Market.standing_bonus(state, fid)
	state.reputation[fid] = 30
	var bonus1 := Market.standing_bonus(state, fid)
	state.reputation[fid] = 70
	var bonus2 := Market.standing_bonus(state, fid)
	_check("standing bonus grows 0 < friendly < allied", bonus0 == 0.0 and bonus1 > 0.0 and bonus2 > bonus1,
		"%f %f %f" % [bonus0, bonus1, bonus2])
	# Round trip at one station loses at every standing, for 1 and for 50 units.
	var lost := true
	var detail := ""
	for rep: int in [0, 30, 70]:
		for units: float in [1.0, 50.0]:
			state.reputation[fid] = rep
			state.market.clear()
			var pay := Market.batch_total(state, entry, info, item, units, true)
			var got := Market.batch_total(state, entry, info, item, units, false)
			# Selling after buying starts at the stock the buy left behind.
			Market.apply(state, entry, item, -units)
			var got2 := Market.batch_total(state, entry, info, item, units, false)
			if not (got2 < pay):
				lost = false
				detail = "rep %d units %d: paid %f got back %f (cold %f)" % [rep, int(units), pay, got2, got]
	_check("a round trip loses at every standing", lost, detail)
	# And through the real buy/sell calls.
	var ship := _ship()
	state.reputation[fid] = 70
	state.market.clear()
	state.credits = 100000
	var c0 := state.credits
	var paid := Trade.buy(state, ship, entry, info, item, 10.0)
	var got3 := Trade.sell(state, ship, entry, info, item, 10.0)
	_check("buy then sell 10 units at an allied station is a loss", paid > 0 and got3 > 0 and state.credits < c0,
		"paid %d got %d credits %d -> %d" % [paid, got3, c0, state.credits])
	ship.queue_free()


# --- stock relaxation ------------------------------------------------------------------------

func _test_stock() -> void:
	var f := _unheld()
	var entry := f["entry"] as Dictionary
	var item := f["item"] as String
	var state := _fresh()
	var target := Market.target_stock(entry, item)
	state.market[entry["id"] as String] = {"t": 0.0, "stock": {item: 0.0}}
	state.world_time = 0.0
	_check("stock right after a trade is what was stored", absf(Market.stock(state, entry, item)) < 0.001)
	state.world_time = Tuning.g().market_tau_s
	var after_tau := Market.stock(state, entry, item)
	_check("after one tau the gap to the target is 1/e", absf(after_tau - target * (1.0 - exp(-1.0))) < 0.01,
		"%f vs %f" % [after_tau, target * (1.0 - exp(-1.0))])
	state.world_time = Tuning.g().market_tau_s * 12.0
	_check("long afterwards stock is back at the target", absf(Market.stock(state, entry, item) - target) < 0.1)
	var fresh := _fresh()
	_check("an untouched market sits at the target", absf(Market.stock(fresh, entry, item) - target) < 0.001)


## The seeded shortage epochs price a station without a site. With the economy on every trader has one, so they are only
## reachable with the switch off (VOXELRAUM_ECON=0).
func _test_epoch_shortage() -> void:
	var f := _unheld()
	var entry := f["entry"] as Dictionary
	var info := f["info"] as SystemInfo
	var state := _fresh()
	var tu := Tuning.g()
	var was := tu.econ_enabled
	tu.econ_enabled = false
	var item := ""   # the first item with a shortage; its price then, and in an epoch that spares it
	var with := 0.0
	var without := 0.0
	var some := 0
	var steady := true
	for ep in 40:
		state.world_time = float(ep) * Market.SHORTAGE_EPOCH_S + 5.0
		var sh := Market.shortage(state, entry)
		state.world_time += 100.0
		steady = steady and Market.shortage(state, entry) == sh and (sh == "" or Market.trades(entry).has(sh))
		if sh != "":
			some += 1
			if item == "":
				item = sh
				with = Market.mid_price(state, entry, info, item)
	for ep in 40:
		state.world_time = float(ep) * Market.SHORTAGE_EPOCH_S + 5.0
		if Market.shortage(state, entry) != item:
			without = Market.mid_price(state, entry, info, item)
			break
	tu.econ_enabled = was
	_check("econ off: shortage is constant within an epoch and always a traded item", steady)
	_check("econ off: some epochs have a shortage and some do not", some > 5 and some < 35, "%d of 40" % some)
	_check("econ off: a shortage multiplies the price by 1.5", item != "" and absf(with - without * 1.5) < 1.0e-6, "%f %f" % [with, without])


# --- sell and buy ----------------------------------------------------------------------------

func _test_trade() -> void:
	var f := _find(NpcStation.Kind.TRADE_POST)
	var entry := f["entry"] as Dictionary
	var info := f["info"] as SystemInfo
	var state := _fresh()
	var list := Market.trades(entry, state)
	var item := list[0]
	var ship := _ship()
	await physics_frame
	var events := WorldEvents.new()
	Trade.events = events
	var traded: Array[Dictionary] = []
	events.traded.connect(func(sid: String, it: String, u: float, cr: int) -> void: traded.append({"id": sid, "item": it, "units": u, "cr": cr}))
	# Buy.
	var c0 := state.credits
	var stock0 := Market.stock(state, entry, item)
	var paid := Trade.buy(state, ship, entry, info, item, 5.0)
	_check("buy 5 units: credits down, hold up, stock down", paid > 0 and state.credits == c0 - paid
		and ship.hold_units(item) == 5.0 and Market.stock(state, entry, item) < stock0,
		"paid %d hold %f" % [paid, ship.hold_units(item)])
	_check("buy emits traded", traded.size() == 1 and (traded[0]["id"] as String) == (entry["id"] as String) and (traded[0]["cr"] as int) == paid, str(traded))
	# All or nothing: more than the stock, more than the hold room, more than the credits.
	var snap_c := state.credits
	var snap_h := ship.hold_units(item)
	var r1 := Trade.buy(state, ship, entry, info, item, Market.stock(state, entry, item) + 50.0)
	_check("buying more than the stock changes nothing", r1 == 0 and state.credits == snap_c and ship.hold_units(item) == snap_h)
	var r2 := Trade.buy(state, ship, entry, info, item, ship.cargo_cap + 1.0)
	_check("buying more than the hold fits changes nothing", r2 == 0 and state.credits == snap_c and ship.hold_units(item) == snap_h)
	state.credits = 1
	var r3 := Trade.buy(state, ship, entry, info, item, 3.0)
	_check("buying without the credits changes nothing", r3 == 0 and state.credits == 1 and ship.hold_units(item) == snap_h)
	state.credits = 100000
	var r4 := Trade.sell(state, ship, entry, info, item, 99.0)
	_check("selling more than the hold has changes nothing", r4 == 0 and ship.hold_units(item) == snap_h)
	var r5 := Trade.buy(state, ship, entry, info, "no_such_item", 1.0)
	_check("an item the station does not trade is refused", r5 == 0)
	var not_traded := ""
	for it: String in Economy.ITEMS:
		if not list.has(it):
			not_traded = it
			break
	if not_traded != "":
		ship.put_goods(not_traded, 2.0)
		_check("selling an item the station does not trade is refused",
			Trade.sell(state, ship, entry, info, not_traded, 1.0) == 0 and ship.hold_units(not_traded) == 2.0)
		ship.take_hold(not_traded, 2.0)
	# Freight never trades.
	ship.put_goods(Economy.FREIGHT + "#1", 3.0)
	_check("freight cannot be sold", Trade.sell(state, ship, entry, info, Economy.FREIGHT + "#1", 3.0) == 0
		and ship.hold_units(Economy.FREIGHT + "#1") == 3.0)
	ship.take_hold(Economy.FREIGHT + "#1", 3.0)
	# Sell.
	var c1 := state.credits
	var got := Trade.sell(state, ship, entry, info, item, 5.0)
	_check("sell 5 units: credits up, hold empty", got > 0 and state.credits == c1 + got and ship.hold_units(item) == 0.0,
		"got %d hold %f" % [got, ship.hold_units(item)])
	_check("a round trip at neutral standing loses credits", got < paid, "paid %d got %d" % [paid, got])
	_check("sell emits traded", traded.size() >= 2 and (traded[traded.size() - 1]["cr"] as int) == got)
	# Reputation: one point per rep_trade_cr credits traded.
	var st2 := _fresh()
	var fid := entry["faction"] as String
	var rep0 := st2.rep(fid)
	var ship2 := _ship()
	var per := Tuning.g().rep_trade_cr
	var spent := 0
	var guard := 0
	while spent < per + 50 and guard < 200:
		guard += 1
		var pc := Trade.buy(st2, ship2, entry, info, item, 1.0)
		if pc == 0:
			break
		spent += pc
		Trade.sell(st2, ship2, entry, info, item, 1.0)
	_check("trading rep_trade_cr credits earns reputation", st2.rep(fid) > rep0, "%d -> %d after %d" % [rep0, st2.rep(fid), spent])
	ship2.queue_free()
	ship.queue_free()
	Trade.events = null
	events.free()
	await physics_frame


# --- ship <-> station storage ----------------------------------------------------------------

## "+max" must buy exactly what the whole batch (rising price) lets the credits pay: never refused, never one short.
func _test_buy_max() -> void:
	var f := _find(NpcStation.Kind.TRADE_POST)
	var entry := f["entry"] as Dictionary
	var info := f["info"] as SystemInfo
	var item := Market.trades(entry)[0]
	var ship := _ship()
	await physics_frame
	var refused := 0
	var short := 0
	var tried := 0
	for cr in range(60, 1500, 37):
		var state := _fresh()
		state.credits = cr
		var u := StationMenu.max_buy_units(state, entry, info, ship, item)
		if u < 1.0:
			continue
		tried += 1
		var snap := ship.hold_units(item)
		var paid := Trade.buy(state, ship, entry, info, item, u)
		if paid <= 0:
			refused += 1
			continue
		# one more unit would not have been affordable
		var more := ceili(Market.batch_total(_fresh_with(cr), entry, info, item, u + 1.0, true))
		if more <= cr and Market.stock(state, entry, item) + u >= u + 1.0 and ship.cargo_cap - snap >= u + 1.0:
			short += 1
		ship.take_hold(item, ship.hold_units(item))
	_check("+max: the batch it picks is never refused", tried > 10 and refused == 0, "tried %d refused %d" % [tried, refused])
	_check("+max: and never one unit short of what the credits pay", short == 0, "short %d" % short)


func _fresh_with(cr: int) -> GameState:
	var s := _fresh()
	s.credits = cr
	return s


func _test_transfer() -> void:
	var g := VoxelGrid.new(24, 8, 5)
	g.set_at(0, 0, 2, Blocks.CORE)
	for x in range(1, g.sx):
		g.set_at(x, 0, 2, Blocks.S_HULL)
	Modules.stamp(g, Vector3i(3, 1, 2), Blocks.STORAGE, 0)
	var st := Station.new()
	_holder.add_child(st)
	st.setup_station({"grid": g, "voxel_size": 1.0})
	st.storage.clear()
	for item: String in Economy.ITEMS:
		st.storage[item] = 0.0
	var ship := _ship()
	await physics_frame
	var cap := st.capacity()
	_check("test station has capacity", cap > 0.0, str(cap))
	# Hold -> storage: goods and ore, limited by storage capacity.
	ship.put_goods(Economy.STEEL, 10.0)
	var moved := Trade.transfer_to_station(st, ship, Economy.STEEL, 4.0)
	_check("transfer_to_station moves what was asked", is_equal_approx(moved, 4.0) and is_equal_approx(st.amount(Economy.STEEL), 4.0)
		and is_equal_approx(ship.hold_units(Economy.STEEL), 6.0), "%f" % moved)
	var more := Trade.transfer_to_station(st, ship, Economy.STEEL, 99.0)
	_check("transfer_to_station takes at most what the hold has", is_equal_approx(more, 6.0) and ship.hold_units(Economy.STEEL) == 0.0)
	# Capacity is per item: fill one item's storage, then try again; with 2 units of room only 2 go in.
	st.storage[Economy.CRYSTAL] = cap - 2.0
	ship.put_goods(Economy.CRYSTAL, 5.0)
	var part := Trade.transfer_to_station(st, ship, Economy.CRYSTAL, 5.0)
	_check("transfer_to_station stops at the storage capacity", is_equal_approx(part, 2.0) and is_equal_approx(ship.hold_units(Economy.CRYSTAL), 3.0), "%f" % part)
	var full := Trade.transfer_to_station(st, ship, Economy.CRYSTAL, 5.0)
	_check("transfer_to_station respects the storage capacity", full == 0.0 and is_equal_approx(ship.hold_units(Economy.CRYSTAL), 3.0), "%f" % full)
	ship.take_hold(Economy.CRYSTAL, 5.0)
	# Storage -> hold: limited by hold room; ore refused; freight refused.
	var room := ship.cargo_cap - ship.cargo_used()
	st.storage[Economy.TITANIUM] = room + 50.0
	var up := Trade.transfer_to_ship(st, ship, Economy.TITANIUM, room + 40.0)
	_check("transfer_to_ship respects the hold capacity", is_equal_approx(up, room) and is_equal_approx(ship.cargo_used(), ship.cargo_cap),
		"%f of %f" % [up, room])
	_check("a full hold takes nothing more", Trade.transfer_to_ship(st, ship, Economy.TITANIUM, 1.0) == 0.0)
	st.storage[Economy.IRON_ORE] = 10.0
	ship.take_hold(Economy.TITANIUM, 1.0e9)
	_check("ore never leaves the station", Trade.transfer_to_ship(st, ship, Economy.IRON_ORE, 5.0) == 0.0
		and st.amount(Economy.IRON_ORE) == 10.0)
	st.storage[Economy.FREIGHT] = 10.0
	_check("freight never moves", Trade.transfer_to_ship(st, ship, Economy.FREIGHT, 5.0) == 0.0)
	var left := st.amount(Economy.TITANIUM)
	var back := Trade.transfer_to_ship(st, ship, Economy.TITANIUM, 3.0)
	_check("transfer_to_ship takes from storage", is_equal_approx(back, 3.0) and is_equal_approx(st.amount(Economy.TITANIUM), left - 3.0))
	ship.queue_free()
	st.queue_free()
	await physics_frame


# --- repair ------------------------------------------------------------------------------------

func _test_repair() -> void:
	var ship := _ship()
	await physics_frame
	var state := _fresh()
	state.credits = 100000
	_check("an undamaged ship needs no repair", (ShipRepair.quote(ship)["credits"] as int) == 0 and not ShipRepair.apply(state, ship))
	var before_cells := ship.grid.cells.duplicate()
	var before_count := ship.grid.count
	# Destroy 30 hull cells (grid only; damage never touches the design).
	var killed := 0
	for i in ship.grid.cells.size():
		if killed >= 30:
			break
		if ship.grid.cells[i] == Blocks.S_HULL:
			ship.grid.set_index(i, 0)
			ship.grid.hp[i] = 0.0
			killed += 1
	ship.hp_lost = 1000.0
	_check("30 cells are gone", ship.grid.count == before_count - 30, "%d" % (before_count - ship.grid.count))
	var q := ShipRepair.quote(ship)
	_check("quote counts 30 missing cells and a positive price", (q["cells"] as int) == 30 and (q["credits"] as int) > 0, str(q))
	state.credits = (q["credits"] as int) - 1
	var cr_short := state.credits
	_check("repair is refused when the credits are short", not ShipRepair.apply(state, ship) and state.credits == cr_short
		and ship.grid.count == before_count - 30)
	state.credits = (q["credits"] as int) + 7
	var ok := ShipRepair.apply(state, ship)
	_check("repair succeeds with the credits", ok)
	_check("the price paid is the quoted price", state.credits == 7, "%d" % state.credits)
	_check("the cell bytes are restored", ship.grid.cells == before_cells)
	_check("hull fraction is back to 1.0", is_equal_approx(ship.hull_fraction(), 1.0), "%f" % ship.hull_fraction())
	_check("nothing left to repair", (ShipRepair.quote(ship)["credits"] as int) == 0)
	# Damaged-but-standing cells: hit points back for credits.
	var hit := 0
	for i in ship.grid.cells.size():
		if ship.grid.cells[i] == Blocks.S_HULL and hit < 10:
			ship.grid.hp[i] = 1.0
			hit += 1
	var q2 := ShipRepair.quote(ship)
	_check("hit-point damage has a price", (q2["credits"] as int) > 0 and (q2["cells"] as int) == 0, str(q2))
	state.credits = 100000
	ShipRepair.apply(state, ship)
	var full := true
	for i in ship.grid.cells.size():
		if ship.grid.cells[i] != 0 and ship.grid.hp[i] < Blocks.HP[ship.grid.cells[i]] - 0.01:
			full = false
	_check("repair restores hit points", full)
	ship.queue_free()
	await physics_frame


## Editing and painting a damaged ship forgets no hole; only what the player removes leaves the design.
func _test_repair_after_edits() -> void:
	var g := VoxelGrid.new(16, 8, 12)
	for z in 12:
		for x in 16:
			g.set_at(x, 0, z, Blocks.S_HULL)
	g.set_at(0, 0, 0, Blocks.CORE)
	g.set_at(0, 1, 11, Blocks.THRUSTER)
	for y: int in [1, 2, 3]:
		g.set_at(14, y, 2, Blocks.S_HULL)
	Modules.stamp(g, Vector3i(8, 1, 6), Blocks.TURRET, 0)
	var ship := Ship.new()
	_holder.add_child(ship)
	ship.setup_ship({"grid": g, "voxel_size": 0.5, "cockpit": Vector3(1, 3, 1)}, 0)
	await physics_frame
	var cells0 := ship.grid.count
	var hp0 := ship.initial_hp
	_check("edit: a fresh ship is whole", ship.hull_fraction() == 1.0 and ship.hp_lost == 0.0 and ship.initial_count == cells0
			and ship.n_thrusters_initial == 1 and (ShipRepair.quote(ship)["credits"] as int) == 0)
	# World positions survive the growth below, cell coordinates do not.
	var at := func(c: Vector3i) -> Vector3: return ship.origin_offset + (Vector3(c) + Vector3(0.5, 0.5, 0.5)) * ship.voxel_size
	var pos: Dictionary = {}
	for c: Vector3i in [Vector3i(2, 0, 5), Vector3i(5, 0, 5), Vector3i(6, 0, 5), Vector3i(14, 1, 2), Vector3i(8, 1, 6), Vector3i(-1, 0, 5)]:
		pos[c] = at.call(c)
	var now := func(c: Vector3i) -> Vector3i: return Vector3i(((pos[c] as Vector3 - ship.origin_offset) / ship.voxel_size).floor())
	# Battle damage: three hull holes, the thruster gone, the arm's two top cells, one turret base cell, one cell hurt.
	for c: Vector3i in [Vector3i(2, 0, 5), Vector3i(3, 0, 5), Vector3i(4, 0, 5), Vector3i(0, 1, 11), Vector3i(14, 2, 2),
			Vector3i(14, 3, 2), Vector3i(7, 1, 6)]:
		var i := ship.grid.index(c.x, c.y, c.z)
		ship.grid.set_index(i, 0)
		ship.grid.hp[i] = 0.0
	ship.grid.hp[ship.grid.index(5, 0, 5)] = 10.0
	var holes := 7

	ship.set_paint([Vector3i(6, 0, 5)] as Array[Vector3i], 3)
	var q := ShipRepair.quote(ship)
	_check("edit: a paint stroke keeps every hole", (q["cells"] as int) == holes and (q["hp"] as int) > 0, str(q))
	_check("edit: the hull stays damaged after painting", ship.hull_fraction() < 1.0 and ship.initial_count == cells0
			and is_equal_approx(ship.initial_hp, hp0), "%f %d" % [ship.hull_fraction(), ship.initial_count])
	_check("edit: the destroyed thruster still counts in the design", ship.n_thrusters == 0 and ship.n_thrusters_initial == 1)

	_check("edit: a block beyond the edge grows the grid", ship.place_cell(Vector3i(-1, 0, 5), Blocks.S_HULL))
	q = ShipRepair.quote(ship)
	_check("edit: after growth the holes are still quoted", not q.has("error") and (q["cells"] as int) == holes, str(q))
	_check("edit: the new block and the paint are in the design", ship.initial_count == cells0 + 1
			and ship.design.cells[ship.design.first_of(Blocks.CORE)] == Blocks.CORE
			and ship.design.get_at((now.call(Vector3i(-1, 0, 5)) as Vector3i).x, 0, (now.call(Vector3i(-1, 0, 5)) as Vector3i).z) == Blocks.S_HULL
			and ship.design.paint[ship.design.index((now.call(Vector3i(6, 0, 5)) as Vector3i).x, 0, (now.call(Vector3i(6, 0, 5)) as Vector3i).z)] == 3)

	ship.remove_cell(now.call(Vector3i(5, 0, 5)) as Vector3i)
	q = ShipRepair.quote(ship)
	_check("edit: a removed cell leaves the design", (q["cells"] as int) == holes and (q["hp"] as int) == 0
			and ship.initial_count == cells0, str(q))
	ship.remove_cell(now.call(Vector3i(14, 1, 2)) as Vector3i)
	q = ShipRepair.quote(ship)
	_check("edit: holes cut off by the removal are dropped (nothing floats)", (q["cells"] as int) == holes - 2
			and ship.initial_count == cells0 - 3, str(q))
	var turret := now.call(Vector3i(8, 1, 6)) as Vector3i
	ship.remove_cells(Modules.module_cells(ship.grid, turret))
	q = ShipRepair.quote(ship)
	_check("edit: removing a damaged module takes its destroyed cell along", (q["cells"] as int) == holes - 3
			and ship.design.count_of(Blocks.TURRET_BASE) == 0 and ship.design.count_of(Blocks.TURRET) == 0, str(q))
	var lost := 0.0
	for i in ship.design.cells.size():
		if ship.design.cells[i] != 0 and ship.grid.cells[i] == 0:
			lost += Blocks.HP[ship.design.cells[i]]
	_check("edit: hp_lost is exactly what is missing from the design", is_equal_approx(ship.hp_lost, lost)
			and is_equal_approx(ship.hull_fraction(), 1.0 - lost / ship.initial_hp), "%f %f" % [ship.hp_lost, lost])

	var state := _fresh()
	state.credits = 100000
	_check("edit: the repair still works", ShipRepair.apply(state, ship) and ship.grid.cells == ship.design.cells
			and ship.hull_fraction() == 1.0 and ship.n_thrusters == 1 and (ShipRepair.quote(ship)["credits"] as int) == 0)
	ship.queue_free()
	await physics_frame


## A plate with the core, a turret on it and a three-block arm on the x = 14 column.
func _arm_ship() -> Ship:
	var g := VoxelGrid.new(16, 8, 12)
	for z in 12:
		for x in 16:
			g.set_at(x, 0, z, Blocks.S_HULL)
	g.set_at(0, 0, 0, Blocks.CORE)
	for y: int in [1, 2, 3]:
		g.set_at(14, y, 2, Blocks.S_HULL)
	Modules.stamp(g, Vector3i(8, 1, 6), Blocks.TURRET, 0)
	var s := Ship.new()
	_holder.add_child(s)
	s.setup_ship({"grid": g, "voxel_size": 0.5, "cockpit": Vector3(1, 3, 1)}, 0)
	return s


## Battle damage: the cells leave the grid, the design keeps them.
func _destroy(ship: Ship, cells: Array[Vector3i]) -> void:
	var idx := PackedInt32Array()
	for c in cells:
		idx.append(ship.grid.index(c.x, c.y, c.z))
	ship.drop_cells(idx)


func _put(ship: Ship, c: Vector3i, id: int) -> int:
	return ship.place_cells([c] as Array[Vector3i], PackedByteArray([id]), PackedByteArray([0]), PackedByteArray([0]))


## Building into holes, removing and taking it back (build.undo runs the same body calls) forgets no hole.
func _test_repair_after_undo() -> void:
	# A hit module goes as a whole; building into one of its holes leaves the others in the design.
	var ship := _arm_ship()
	await physics_frame
	var count := ship.initial_count
	_destroy(ship, [Vector3i(7, 1, 6)] as Array[Vector3i])
	_put(ship, Vector3i(7, 1, 6), Blocks.S_HULL)
	var q := ShipRepair.quote(ship)
	_check("undo: a block in one hole of a module keeps the other holes", (q["cells"] as int) == 8
			and ship.initial_count == count and ship.design.get_at(9, 1, 6) == Blocks.TURRET_BASE, str(q))
	ship.queue_free()
	await physics_frame

	# Building into a hole and taking the block back reopens the hole.
	ship = _arm_ship()
	await physics_frame
	var pos := ship.cell_center_world(Vector3i(3, 0, 5))
	count = ship.initial_count
	_destroy(ship, [Vector3i(3, 0, 5)] as Array[Vector3i])
	for id: int in [Blocks.S_HULL, Blocks.ARMOR]:
		_put(ship, ship.world_to_cell(pos), id)
		if id == Blocks.ARMOR:  # a growth in between moves the cell coordinates
			_put(ship, Vector3i(-1, 0, 5), Blocks.S_HULL)
			count += 1
		var at := ship.world_to_cell(pos)
		ship.remove_cells([at] as Array[Vector3i])
		q = ShipRepair.quote(ship)
		_check("undo: taking a patch back reopens the hole (block %d)" % id, (q["cells"] as int) == 1
				and ship.design.get_at(at.x, at.y, at.z) == Blocks.S_HULL and ship.initial_count == count
				and ship.hull_fraction() < 1.0, "%s %d" % [q, ship.initial_count - count])
	var turret := ship.design.coords(ship.design.first_of(Blocks.TURRET))
	var cells := Modules.module_cells(ship.design, turret)
	var ids := PackedByteArray()
	for c in cells:
		ids.append(ship.grid.get_at(c.x, c.y, c.z))
	_destroy(ship, cells)
	ship.place_cells(cells, ids, PackedByteArray(), PackedByteArray())
	ship.remove_cells(cells)
	q = ShipRepair.quote(ship)
	_check("undo: taking back a module built over a destroyed one reopens its holes",
			cells.size() == 9 and (q["cells"] as int) == 10 and ship.initial_count == count, str(q))

	# What the shipyard rebuilt is not a patch: removing it takes it out of the design.
	var state := _fresh()
	_check("undo: the shipyard repairs after all that", ShipRepair.apply(state, ship) and ship.hull_fraction() == 1.0)
	var spot := ship.world_to_cell(pos)
	ship.remove_cell(spot)
	_check("undo: removing a repaired block takes it out of the design", (ShipRepair.quote(ship)["cells"] as int) == 0
			and ship.initial_count == count - 1 and ship.hull_fraction() == 1.0)
	ship.queue_free()
	await physics_frame


	# Undo of a removal brings back what the removal took out of the design.
	ship = _arm_ship()
	await physics_frame
	turret = ship.design.coords(ship.design.first_of(Blocks.TURRET))
	_destroy(ship, [turret + Vector3i(-1, 0, 0), Vector3i(14, 2, 2), Vector3i(14, 3, 2)] as Array[Vector3i])  # 9 + 2 cells
	count = ship.initial_count
	var stub := ship.cell_center_world(Vector3i(14, 1, 2))
	var edge := ship.cell_center_world(Vector3i(-1, 0, 6))
	for round_nr in 2:  # undo, redo, undo
		var was := ship.world_to_cell(stub)
		ids = PackedByteArray([ship.grid.get_at(was.x, was.y, was.z)])
		ship.remove_cells([was] as Array[Vector3i])
		var gone := count - ship.initial_count
		_check("undo: the removal drops 2 destroyed cells with it (%d)" % round_nr, gone == 3, str(gone))
		# A growth in between moves the cell coordinates.
		_put(ship, ship.world_to_cell(edge + Vector3.LEFT * (round_nr * ship.voxel_size)), Blocks.S_HULL)
		count += 1
		ship.place_cells([ship.world_to_cell(stub)] as Array[Vector3i], ids, PackedByteArray(), PackedByteArray())
		q = ShipRepair.quote(ship)
		_check("undo: taking the removal back restores them (%d)" % round_nr,
				ship.initial_count == count and (q["cells"] as int) == 11, "%s %d" % [q, ship.initial_count - count])
	spot = ship.world_to_cell(stub)
	ship.remove_cell(spot)
	_put(ship, spot, Blocks.ARMOR)
	q = ShipRepair.quote(ship)
	_check("undo: another block in the removed one's place brings nothing back", (q["cells"] as int) == 9
			and ship.initial_count == count - 2, "%s %d" % [q, ship.initial_count - count])
	ship.queue_free()
	await physics_frame


# --- hostile -------------------------------------------------------------------------------------

func _test_hostile() -> void:
	var f := _find(NpcStation.Kind.TRADE_POST)
	var entry := f["entry"] as Dictionary
	var info := f["info"] as SystemInfo
	var fid := entry["faction"] as String
	var state := _fresh()
	state.reputation[fid] = -60
	_check("the standing is hostile", state.standing(fid) == GameState.Standing.HOSTILE)
	_check("a hostile faction refuses docking", Trade.refusal(state, entry) == "Docking refused")
	var ship := _ship()
	var item := Market.trades(entry)[0]
	_check("a hostile station does not trade", Trade.buy(state, ship, entry, info, item, 1.0) == 0)
	_check("a hostile station sells no kits", Trade.buy_kit(state, ship, entry, Blocks.TURRET) == "Docking refused")
	var tabs := StationMenu.tabs_for(entry, entry["id"] as String)
	_check("tabs_for lists tabs for a trade post", tabs.size() > 0)
	ship.queue_free()


# --- beauty --------------------------------------------------------------------------------------

func _test_beauty() -> void:
	var plain := VoxelGrid.new(40, 10, 40)
	for z in 40:
		for y in 4:
			for x in 40:
				plain.set_at(x, y, z, Blocks.S_HULL)
	var s0 := Beauty.score(plain)
	_check("a plain hull scores under 10", s0 < 10, str(s0))
	_check("an empty grid scores 0", Beauty.score(VoxelGrid.new(4, 4, 4)) == 0)
	# Lit and painted and with props, mirrored.
	var props: Array[int] = []
	for id in Blocks.COUNT:
		if Blocks.SHAPE[id] == Blocks.SHAPE_PROP and id != Blocks.LIGHT:
			props.append(id)
	var g := VoxelGrid.new(40, 10, 40)
	for z in 40:
		for y in 4:
			for x in 40:
				var paint := 1 + ((x / 3 + z / 3) % 8)
				g.set_at(x, y, z, Blocks.S_HULL, 128, 0, paint)
	# Lights on a mirrored pattern: about 5% of the footprint on the top layer.
	for z in range(1, 40, 4):
		for x in range(1, 20, 2):
			g.set_at(x, 4, z, Blocks.LIGHT)
			g.set_at(39 - x, 4, z, Blocks.LIGHT)
	# Props: 1.2% of 6400+ cells on the top layer, mirrored.
	if not props.is_empty():
		for z in range(2, 40, 5):
			for x in range(3, 20, 4):
				g.set_at(x, 4, z, props[0])
				g.set_at(39 - x, 4, z, props[0])
	var s1 := Beauty.score(g)
	_check("a lit, painted, mirrored hull scores over 60", s1 > 60, str(s1))
	# Monotonic with added lights.
	var m := VoxelGrid.new(40, 10, 40)
	for z in 40:
		for y in 4:
			for x in 40:
				m.set_at(x, y, z, Blocks.S_HULL, 128, 0, 1 + ((x / 5) % 3))
	var prev := Beauty.score(m)
	var mono := true
	var seq: Array[int] = [prev]
	var placed := 0
	for z in range(0, 40, 2):
		for x in range(0, 40, 2):
			m.set_at(x, 4, z, Blocks.LIGHT)
			placed += 1
			if placed % 12 == 0:
				var sc := Beauty.score(m)
				seq.append(sc)
				if sc < prev:
					mono = false
				prev = sc
	_check("more lights never lower the score", mono, str(seq))
	_check("lights raise it overall", seq[seq.size() - 1] > seq[0], str(seq))
	# Timing: 40k cells under 20 ms.
	var big := VoxelGrid.new(50, 20, 50)
	var n := 0
	for z in 50:
		for y in 16:
			for x in 50:
				var id := Blocks.S_HULL
				if (x + y + z) % 17 == 0:
					id = Blocks.LIGHT
				big.set_at(x, y, z, id, 128, 0, (x + z) % 9)
				n += 1
	var best := 1.0e9
	for rep in 5:
		var t0 := Time.get_ticks_usec()
		Beauty.score(big)
		best = minf(best, float(Time.get_ticks_usec() - t0) / 1000.0)
	_check("scoring %d cells takes under 20 ms (best of 5: %.1f ms)" % [n, best], best <= TimingCalib.limit(20.0), "%.1f ms" % best)


# --- site markets (E2, economy on) -----------------------------------------------------------

## Every trader entry whose system has an economy site: [{"entry", "info", "sid"}], in galaxy order.
func _site_entries(state: GameState) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for s in state.galaxy.systems:
		if not state.sim.econ.sites.has(s.id):
			continue
		for e in SystemContent.describe(s, state.galaxy).stations:
			var k := e["kind"] as int
			if k == NpcStation.Kind.TRADE_POST or k == NpcStation.Kind.SHIPYARD \
					or (k == NpcStation.Kind.OUTPOST and (e["size"] as int) >= 1):
				out.append({"entry": e, "info": s, "sid": s.id})
	return out


## Sets the economy stock of `item` at the site (test seam: the same dictionary the economy's step writes).
func _set_site_stock(econ: EconSim, sid: int, item: String, units: float) -> void:
	((econ.site_state[sid] as Dictionary)["stock"] as Dictionary)[item] = units


func _test_site_markets() -> void:
	var tu := Tuning.g()
	var was := tu.econ_enabled
	# Economy off: the new parameters change nothing; trades(entry, state) is trades(entry).
	var off := _fresh()
	var tp := _find(NpcStation.Kind.TRADE_POST)
	var e0 := tp["entry"] as Dictionary
	tu.econ_enabled = false
	_check("E2 off: trades(entry, state) == trades(entry)", Market.trades(e0, off) == Market.trades(e0))
	_check("E2 off: no site behind a station", Market.site_of(off, e0) == null)
	var item0 := Market.trades(e0)[0]
	var st_off0 := Market.stock(off, e0, item0)
	Market.apply(off, e0, item0, -3.0, "agent:x")
	_check("E2 off: apply writes the market record", absf(Market.stock(off, e0, item0) - (st_off0 - 3.0)) < 0.001
		and off.market.has(e0["id"] as String))

	tu.econ_enabled = true
	var state := _fresh()
	var econ := state.sim.econ
	var rows := _site_entries(state)
	_check("E2 on: stations with an economy site exist", rows.size() > 10, str(rows.size()))
	# A trade post whose site holds a good with room in the hold; its faction is set (reputation progress).
	var pick := {}
	var item := ""
	for r in rows:
		var en := r["entry"] as Dictionary
		if (en["kind"] as int) != NpcStation.Kind.TRADE_POST or (en["faction"] as String) == "":
			continue
		var site := econ.sites[r["sid"] as int] as EconSiteDef
		for it in site.items():
			if site.targets[it] as float >= 30.0 and (Economy.ITEMS.find(it) >= 0):
				pick = r
				item = it
				break
		if item != "":
			break
	_check("E2 on: found a trade post with a stocked site item", item != "")
	var entry := pick["entry"] as Dictionary
	var info := pick["info"] as SystemInfo
	var sid := pick["sid"] as int
	var sid_s := entry["id"] as String
	_check("E2 on: the site's items are in trades(entry, state)", Market.trades(entry, state).has(item))
	_check("E2 on: trades is cached per entry and stable", Market.trades(entry, state) == Market.trades(entry, state)
		and state.trades_cache.has(sid_s))
	_check("E2 on: stock() reads the site stock", Market.stock(state, entry, item) == econ.stock(sid, item))
	# S7 fallback: an item in econ_legacy_price_items keeps the legacy stock and price, and a trade leaves the site stock alone.
	tu.econ_legacy_price_items = PackedStringArray([item])
	_check("S7 mask: stock() is the legacy stock, not the site's", Market.stock(state, entry, item) == Market.target_stock(entry, item) * Market.sim_factor(state, entry, item),
		"%f vs %f" % [Market.stock(state, entry, item), Market.target_stock(entry, item)])
	var site_before := econ.stock(sid, item)
	Market.apply(state, entry, item, -2.0, "agent:x")
	_check("S7 mask: apply writes the market record and leaves the site stock", econ.stock(sid, item) == site_before and state.market.has(sid_s))
	state.market.erase(sid_s)
	tu.econ_legacy_price_items = PackedStringArray()
	_check("S7 mask: empty again, stock() reads the site stock", Market.stock(state, entry, item) == econ.stock(sid, item))
	var ship := _ship()
	await physics_frame
	var rec_before := state.market.duplicate(true)

	# Buy and sell move the site stock by exactly the units, and not the station record.
	var s0 := econ.stock(sid, item)
	var paid := Trade.buy(state, ship, entry, info, item, 5.0)
	_check("E2 on: buy 5 moves the site stock by exactly -5", paid > 0 and econ.stock(sid, item) == s0 - 5.0,
		"%f -> %f paid %d" % [s0, econ.stock(sid, item), paid])
	_check("E2 on: a site item leaves the station record alone", (state.market.get(sid_s, {}) as Dictionary) == (rec_before.get(sid_s, {}) as Dictionary))
	var got := Trade.sell(state, ship, entry, info, item, 5.0)
	_check("E2 on: sell 5 moves the site stock by exactly +5", got > 0 and econ.stock(sid, item) == s0,
		"%f -> %f got %d" % [s0, econ.stock(sid, item), got])
	_check("E2 on: a round trip loses the spread", got < paid, "paid %d got %d" % [paid, got])

	# Price is monotonic (non-increasing) in stock; strictly falling between 0.4 and 2.5 x target.
	var tgt := econ.target(sid, item)
	var prev := INF
	var mono := true
	var strict := true
	var seq: Array[float] = []
	for k: float in [0.0, 0.1, 0.3, 0.5, 0.8, 1.0, 1.5, 2.5, 4.0]:
		_set_site_stock(econ, sid, item, tgt * k)
		var p := Market.mid_price(state, entry, info, item)
		seq.append(p)
		mono = mono and p <= prev + 1.0e-9
		prev = p
	for i in range(3, 7):
		strict = strict and seq[i] < seq[i - 1] - 1.0e-9
	_check("E2 on: price is monotonic in stock", mono, str(seq))
	_check("E2 on: price falls strictly while the clamp is not hit", strict, str(seq))
	_set_site_stock(econ, sid, item, tgt)

	# shortage() names the item furthest under its target.
	var site_items: Array[String] = (econ.sites[sid] as EconSiteDef).items()
	_check("E2 on: the site holds several items", site_items.size() >= 2, str(site_items))
	for it in site_items:
		_set_site_stock(econ, sid, it, econ.target(sid, it))
	_check("E2 on: no shortage at target", Market.shortage(state, entry) == "")
	var a := site_items[0]
	var b := site_items[1]
	_set_site_stock(econ, sid, a, 0.20 * econ.target(sid, a))
	_set_site_stock(econ, sid, b, 0.05 * econ.target(sid, b))
	_check("E2 on: shortage() names the most short item", Market.shortage(state, entry) == b, Market.shortage(state, entry))
	_set_site_stock(econ, sid, b, 0.22 * econ.target(sid, b))
	_check("E2 on: ... and moves with the stock", Market.shortage(state, entry) == a, Market.shortage(state, entry))
	var short_price := Market.mid_price(state, entry, info, a)
	var short_frac := tu.econ_short_frac
	tu.econ_short_frac = 0.0   # the same stock, nothing counted as short
	var plain_price := Market.mid_price(state, entry, info, a)
	tu.econ_short_frac = short_frac
	_check("E2 on: a shortage multiplies the price by 1.5", Market.SHORTAGE_FACTOR == 1.5
		and absf(short_price - plain_price * 1.5) < 1.0e-6, "%f %f" % [short_price, plain_price])
	for it in site_items:
		_set_site_stock(econ, sid, it, econ.target(sid, it))

	# Two stations of one system share the stock.
	var mate := {}
	for r in rows:
		if (r["sid"] as int) == sid and (r["entry"]["id"] as String) != sid_s:
			mate = r
			break
	if mate.is_empty():
		for r in rows:
			if mate.is_empty():
				var same: Array[Dictionary] = []
				for q in rows:
					if (q["sid"] as int) == (r["sid"] as int):
						same.append(q)
				if same.size() >= 2:
					mate = same[1]
					pick = same[0]
	var me := mate["entry"] as Dictionary
	var pe := pick["entry"] as Dictionary
	var sid2 := mate["sid"] as int
	var item2 := ""
	for it in (econ.sites[sid2] as EconSiteDef).items():
		if Market.trades(me, state).has(it) and Market.trades(pe, state).has(it) and econ.target(sid2, it) >= 10.0:
			item2 = it
			break
	_check("E2 on: a system with two trading stations and a common site item exists", not mate.is_empty() and item2 != "")
	var pinfo := pick["info"] as SystemInfo
	var s_a := Market.stock(state, pe, item2)
	Trade.buy(state, ship, pe, pinfo, item2, 3.0)
	_check("E2 on: two stations of one system share the stock", (Market.stock(state, me, item2) == s_a - 3.0
		and Market.stock(state, pe, item2) == s_a - 3.0), "%f vs %f" % [Market.stock(state, me, item2), s_a - 3.0])
	Trade.sell(state, ship, pe, pinfo, item2, 3.0)

	# Two owner ids at one station: same price and stock, separate reputation progress.
	state.market.clear()
	state.rep_cr.clear()
	var fid := entry["faction"] as String
	var q1 := Market.buy_price(state, entry, info, item)
	var ship2 := _ship()
	await physics_frame
	var paid_a := Trade.buy(state, ship, entry, info, item, 4.0, "agent:a")
	var q2 := Market.buy_price(state, entry, info, item)
	var stock_mid := Market.stock(state, entry, item)
	var paid_b := Trade.buy(state, ship2, entry, info, item, 4.0, "bob")
	_check("E2 on: owner ids see the same stock (second buyer saw a's effect)", Market.stock(state, entry, item) == stock_mid - 4.0)
	_check("E2 on: owner ids pay by the same curve (price rose with a's buy)", q2 >= q1 and paid_b >= paid_a, "%d %d %d %d" % [q1, q2, paid_a, paid_b])
	var per := float(tu.rep_trade_cr)
	var acc_a := ((state.rep_cr.get("agent:a", {}) as Dictionary).get(sid_s, -1.0)) as float
	var acc_b := ((state.rep_cr.get("bob", {}) as Dictionary).get(sid_s, -1.0)) as float
	_check("E2 on: reputation progress is kept per owner", absf(acc_a - fmod(float(paid_a), per)) < 0.001
		and absf(acc_b - fmod(float(paid_b), per)) < 0.001 and not state.rep_cr.has("local"), "%f %f (%d %d) %s" % [acc_a, acc_b, paid_a, paid_b, fid])
	_check("E2 on: the accumulator no longer lives in the market record", not (state.market.get(sid_s, {}) as Dictionary).has("rep_cr"))

	# Old save: rep_cr in the market record migrates once.
	var old := _fresh()
	old.market["s1_0"] = {"t": 0.0, "stock": {}, "rep_cr": 123.0}
	old.market["s2_0"] = {"t": 0.0, "stock": {}}
	old.migrate_rep_cr()
	var mig := (old.rep_cr.get("local", {}) as Dictionary)
	_check("E2: old rep_cr migrates into the local player's record", (mig.get("s1_0", -1.0) as float) == 123.0 and not mig.has("s2_0")
		and not (old.market["s1_0"] as Dictionary).has("rep_cr"))
	old.migrate_rep_cr()
	_check("E2: ... once (a second call changes nothing)", ((old.rep_cr["local"] as Dictionary).get("s1_0", -1.0) as float) == 123.0)
	var d := old.to_dict()
	d["market"] = {"s7_1": {"t": 5.0, "stock": {}, "rep_cr": 77.5}}
	d.erase("rep_cr")
	var loaded := GameState.from_dict(d)
	_check("E2: from_dict of an old save migrates", ((loaded.rep_cr.get("local", {}) as Dictionary).get("s7_1", -1.0)) as float == 77.5
		and not (loaded.market["s7_1"] as Dictionary).has("rep_cr"))
	var again := GameState.from_dict(loaded.to_dict())
	_check("E2: rep_cr survives a save round trip", ((again.rep_cr.get("local", {}) as Dictionary).get("s7_1", -1.0)) as float == 77.5)

	# A flip erases the station's market record (WorldDirector) but not the site stock.
	_set_site_stock(econ, sid, item, 0.7 * tgt)
	var before := Market.stock(state, entry, item)
	var owners := {}
	for si in state.galaxy.systems:
		owners[si.id] = si.faction
	owners[sid] = "" if (owners[sid] as String) != "" else "builders"
	state.market.erase(sid_s)
	Market.trades(entry, state)   # fills the cache with the pre-flip definition
	var def_before: Variant = econ.sites[sid]
	econ._flip(owners, [sid] as Array[int])
	_check("E2: a flip erases the record, not the site stock", econ.sites.has(sid) and (econ.sites[sid] as EconSiteDef).targets.has(item)
		and Market.stock(state, entry, item) == before, "%f -> %f" % [before, Market.stock(state, entry, item)])
	var fresh_list := Market.trades(entry, state)
	var cached: Variant = (state.trades_cache.get(sid_s, {}) as Dictionary).get("def")
	_check("E2: the cache follows the new site definition", is_same(cached, econ.sites[sid]) and not is_same(def_before, econ.sites[sid]),
		"cache holds a stale site def, or the flip kept the old one")
	state.trades_cache.erase(sid_s)
	_check("E2: ... and equals a recomputation", Market.trades(entry, state) == fresh_list)

	# Export rows (Decision 7): the post takes `rate` units/h off the player's hands.
	var hub := {}
	var ex_item := ""
	for r in rows:
		var en2 := r["entry"] as Dictionary
		var sd := econ.sites[r["sid"] as int] as EconSiteDef
		if (en2["kind"] as int) != NpcStation.Kind.TRADE_POST or sd.export.is_empty():
			continue
		for it: String in sd.export:
			if Market.trades(en2, state).has(it) and sd.targets.has(it):
				hub = r
				ex_item = it
				break
		if ex_item != "":
			break
	_check("E2 on: a hub post with an export row exists", ex_item != "")
	var hen := hub["entry"] as Dictionary
	var hinfo := hub["info"] as SystemInfo
	var hsid := hub["sid"] as int
	var rate := Market.export_rate(state, hen, ex_item)
	_check("E2 on: the export rate is the site's row (30/h)", rate == 30.0, "%f" % rate)
	_check("E2 on: a non-export item or a non-post station has no export rate",
		Market.export_rate(state, hen, Economy.IRON_ORE) == 0.0 or not (econ.sites[hsid] as EconSiteDef).export.has(Economy.IRON_ORE))
	var t_h := Market._target_of(state, hen, ex_item)
	_set_site_stock(econ, hsid, ex_item, 0.5 * t_h)
	var s_start := Market.stock(state, hen, ex_item)
	var p_start := Market.sell_price(state, hen, hinfo, ex_item)
	var room0 := Market.export_room(state, hen, ex_item)
	_check("E2 on: the export row has room for an hour of its rate", room0 == rate, "%f" % room0)
	var flat := Market.batch_total(state, hen, hinfo, ex_item, 20.0, false)
	_check("E2 on: units inside the room are priced flat", absf(flat - 20.0 * Market._sell_f(state, hen, Market._mid_at(state, hen, hinfo, ex_item, s_start))) < 0.01)
	Market.apply(state, hen, ex_item, 20.0, "local")
	_check("E2 on: selling inside the room leaves the site stock alone", Market.stock(state, hen, ex_item) == s_start
		and Market.sell_price(state, hen, hinfo, ex_item) == p_start)
	_check("E2 on: ... and uses the room up", absf(Market.export_room(state, hen, ex_item) - (rate - 20.0)) < 0.001)
	Market.apply(state, hen, ex_item, 25.0, "local")
	_check("E2 on: what does not fit reaches the site stock", absf(Market.stock(state, hen, ex_item) - (s_start + 15.0)) < 0.001,
		"%f vs %f" % [Market.stock(state, hen, ex_item), s_start + 15.0])
	state.world_time += 1800.0
	_check("E2 on: the backlog drains at the rate (half an hour: 15 units)", absf(Market.export_room(state, hen, ex_item) - 15.0) < 0.001,
		"%f" % Market.export_room(state, hen, ex_item))
	var s_mid := Market.stock(state, hen, ex_item)
	Market.apply(state, hen, ex_item, -10.0, "local")
	_check("E2 on: a buy still takes the site stock down by the units", absf(Market.stock(state, hen, ex_item) - (s_mid - 10.0)) < 0.001)

	tu.econ_enabled = was
	ship.queue_free()
	ship2.queue_free()


# --- no money from one station (economy on, the shipped market) ------------------------------------

## Every trading station of a world with an economy site: {"entry", "info", "sid"}, only where docking is allowed.
func _open_site_entries(state: GameState) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for r in _site_entries(state):
		if Trade.refusal(state, r["entry"] as Dictionary) == "":
			out.append(r)
	return out


## Everything a trade changes, so each loop starts from the same world.
func _snapshot(state: GameState, sid: int) -> Dictionary:
	return {"stock": ((state.sim.econ.site_state[sid] as Dictionary)["stock"] as Dictionary).duplicate(),
		"market": state.market.duplicate(true), "credits": state.credits, "reputation": state.reputation.duplicate(),
		"rep_cr": state.rep_cr.duplicate(true)}


func _restore(state: GameState, sid: int, snap: Dictionary, ship: Ship) -> void:
	(state.sim.econ.site_state[sid] as Dictionary)["stock"] = (snap["stock"] as Dictionary).duplicate()
	state.market = (snap["market"] as Dictionary).duplicate(true)
	state.credits = snap["credits"] as int
	state.reputation = (snap["reputation"] as Dictionary).duplicate()
	state.rep_cr = (snap["rep_cr"] as Dictionary).duplicate(true)
	ship.goods.clear()


func _test_no_money_pump() -> void:
	var tu := Tuning.g()
	var was := tu.econ_enabled
	var was_cargo := tu.unlimited_hold
	tu.econ_enabled = true
	tu.unlimited_hold = true
	var state := _fresh()
	state.credits = 100000000
	var econ := state.sim.econ
	var ship := _ship()
	await physics_frame
	var rows := _open_site_entries(state)

	# The shortage factor follows the item's own stock, not which other shelf is emptier.
	var probe := {}
	for r in rows:
		if (econ.sites[r["sid"] as int] as EconSiteDef).items().size() >= 2:
			probe = r
			break
	var pe := probe["entry"] as Dictionary
	var pinfo := probe["info"] as SystemInfo
	var psid := probe["sid"] as int
	var items: Array[String] = (econ.sites[psid] as EconSiteDef).items()
	var a := items[0]
	var b := items[1]
	for it in items:
		_set_site_stock(econ, psid, it, econ.target(psid, it))
	_set_site_stock(econ, psid, a, 0.2 * econ.target(psid, a))
	var alone := Market.mid_price(state, pe, pinfo, a)
	_set_site_stock(econ, psid, b, 0.0)
	var beside := Market.mid_price(state, pe, pinfo, a)
	_check("pump: an emptier shelf does not take the shortage price off a short item", absf(alone - beside) < 0.0001,
		"%f alone, %f beside an emptier shelf" % [alone, beside])
	for it in items:
		_set_site_stock(econ, psid, it, econ.target(psid, it))

	# Emptying a shelf and selling back at once, at the same station and at a sibling that shares the shelf.
	var n := 0
	var won := 0
	var worst := ""
	var n_sib := 0
	var won_sib := 0
	var worst_sib := ""
	var by_sid := {}
	for r in rows:
		if not by_sid.has(r["sid"]):
			by_sid[r["sid"]] = [] as Array[Dictionary]
		(by_sid[r["sid"]] as Array[Dictionary]).append(r)
	for r in rows:
		var e := r["entry"] as Dictionary
		var info := r["info"] as SystemInfo
		var sid := r["sid"] as int
		var snap := _snapshot(state, sid)
		for it in Market.trades(e, state):
			var u := floorf(Market.stock(state, e, it))
			if u < 1.0:
				continue
			for other: Dictionary in by_sid[sid] as Array[Dictionary]:
				var o := other["entry"] as Dictionary
				var same := (o["id"] as String) == (e["id"] as String)
				if not same and (not (econ.sites[sid] as EconSiteDef).targets.has(it) or not Market.trades(o, state).has(it)):
					continue
				var c0 := state.credits
				var paid := Trade.buy(state, ship, e, info, it, u)
				var got := Trade.sell(state, ship, o, info, it, u)
				var gain := state.credits - c0
				if paid > 0 and got > 0:
					if same:
						n += 1
						if gain >= 0:
							won += 1
							worst = "%s %s: paid %d got %d" % [e["id"], it, paid, got]
					else:
						n_sib += 1
						if gain >= 0:
							won_sib += 1
							worst_sib = "%s -> %s %s: paid %d got %d" % [e["id"], o["id"], it, paid, got]
				_restore(state, sid, snap, ship)
	_check("pump: emptying a shelf and selling back at once loses money (%d station items)" % n, n > 200 and won == 0,
		"%d of %d earn, e.g. %s" % [won, n, worst])
	_check("pump: buying at one station and selling at its neighbour on the same shelf loses money (%d)" % n_sib,
		n_sib > 20 and won_sib == 0, "%d of %d earn, e.g. %s" % [won_sib, n_sib, worst_sib])

	# Two items: A already low, empty B, empty A, put B back, put A back.
	var n2 := 0
	var won2 := 0
	var worst2 := ""
	for r in rows:
		var e := r["entry"] as Dictionary
		var info := r["info"] as SystemInfo
		var sid := r["sid"] as int
		var site := econ.sites[sid] as EconSiteDef
		var list := Market.trades(e, state)
		var clean := _snapshot(state, sid)
		for ia in list:
			if site.targets.has(ia):
				_set_site_stock(econ, sid, ia, 0.2 * (site.targets[ia] as float))
			var snap := _snapshot(state, sid)
			var ua := floorf(Market.stock(state, e, ia))
			for ib in list:
				var ub := floorf(Market.stock(state, e, ib))
				if ib == ia or ua < 1.0 or ub < 1.0:
					continue
				var c0 := state.credits
				var p1 := Trade.buy(state, ship, e, info, ib, ub)
				var p2 := Trade.buy(state, ship, e, info, ia, ua)
				var g1 := Trade.sell(state, ship, e, info, ib, ub)
				var g2 := Trade.sell(state, ship, e, info, ia, ua)
				if p1 > 0 and p2 > 0 and g1 > 0 and g2 > 0:
					n2 += 1
					if state.credits - c0 >= 0:
						won2 += 1
						worst2 = "%s %s+%s: paid %d+%d got %d+%d" % [e["id"], ia, ib, p1, p2, g1, g2]
				_restore(state, sid, snap, ship)
			_restore(state, sid, clean, ship)
	_check("pump: a two-item loop loses money for every pair (%d)" % n2, n2 > 1000 and won2 == 0,
		"%d of %d earn, e.g. %s" % [won2, n2, worst2])

	tu.econ_enabled = was
	tu.unlimited_hold = was_cargo
	ship.queue_free()


## Buying a hub shelf empty and bringing it back in drips of one export hour, with the economy running for six game
## hours: what was bought there must not come back worth more than it cost.
func _test_slow_pump() -> void:
	var tu := Tuning.g()
	var was := tu.econ_enabled
	tu.econ_enabled = true
	var state := _fresh()
	state.credits = 100000000
	var ship := _ship()
	await physics_frame
	ship.cargo_cap = 1.0e9
	var picks: Array[Dictionary] = []
	var systems := {}
	for r in _open_site_entries(state):
		var e := r["entry"] as Dictionary
		var sid := r["sid"] as int
		if (e["kind"] as int) != NpcStation.Kind.TRADE_POST:
			continue
		for it in Market.trades(e, state):
			var u := floorf(Market.stock(state, e, it))
			if Market.export_rate(state, e, it) <= 0.0 or u < 30.0 or systems.has("%d %s" % [sid, it]):
				continue
			systems["%d %s" % [sid, it]] = true
			var paid := Trade.buy(state, ship, e, r["info"] as SystemInfo, it, u)
			picks.append({"e": e, "info": r["info"], "item": it, "bought": u, "left": u, "paid": paid, "got": 0})
	_check("slow pump: hub shelves with an export row were bought empty (%d)" % picks.size(), picks.size() >= 3)
	for hour in 6:
		for k in 360:
			state.world_time += 10.0
			state.sim.econ_tick({"now": state.world_time, "home_offers": {}})
		for p in picks:
			var u := minf(floorf(Market.export_rate(state, p["e"] as Dictionary, p["item"] as String)), p["left"] as float)
			# He sells only while the price shown is above what a unit cost him.
			if u < 1.0 or float(Market.sell_price(state, p["e"] as Dictionary, p["info"] as SystemInfo, p["item"] as String)) <= float(p["paid"] as int) / (p["bought"] as float):
				continue
			p["got"] = (p["got"] as int) + Trade.sell(state, ship, p["e"] as Dictionary, p["info"] as SystemInfo, p["item"] as String, u)
			p["left"] = (p["left"] as float) - u
	var earned := 0
	var worst := 0.0
	var lines: Array[String] = []
	for p in picks:
		var sold := (p["bought"] as float) - (p["left"] as float)
		var cost := float(p["paid"] as int) * sold / (p["bought"] as float)
		var gain := float(p["got"] as int) - cost
		earned += int(gain > 0.0)
		worst = maxf(worst, gain)
		lines.append("%s %s: bought %.0f for %d, sold %.0f for %d, gain %.0f" % [(p["e"] as Dictionary)["id"], p["item"], p["bought"], p["paid"], sold, p["got"], gain])
	for l in lines:
		print("  ", l)
	_check("slow pump: what was bought at a hub does not sell back there at a profit within six hours", earned == 0,
		"%d of %d earn, best %.0f Cr" % [earned, picks.size(), worst])
	# The mark keeps the price of the buy, and it does not hold for ever.
	var clean := _fresh()
	var q := picks[0]
	var qe := q["e"] as Dictionary
	var qi := q["item"] as String
	var cost := Trade.buy(clean, ship, qe, q["info"] as SystemInfo, qi, 10.0)
	_check("slow pump: what was just bought there is marked", cost > 0 and Market.bought(clean, qe, qi) == 10.0, str(Market.bought(clean, qe, qi)))
	_check("slow pump: bringing more than was bought pays the extra on the curve",
		Market.batch_total(clean, qe, q["info"] as SystemInfo, qi, 20.0, false) > float(cost))
	clean.world_time += Market.BOUGHT_KEEP_S
	_check("slow pump: the mark ends after its time", Market.bought(clean, qe, qi) == 0.0)
	tu.econ_enabled = was
	ship.queue_free()
