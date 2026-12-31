extends SceneTree
## Purchase price memory and the feedback of a trade (docs/plan-sandbox-2.md, step 1): `GameState.cost_basis` and
## `trade_log`, the profit of a sale, their save round trip, the HUD's credit flash and toast.
## Run: godot --audio-driver Dummy --headless --fixed-fps 60 --path . --script tests/test_trade_log.gd

var _failed := 0
var _holder: Node3D


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _run() -> void:
	await process_frame
	_holder = Node3D.new()
	root.add_child(_holder)
	await _test_basis()
	await _test_in_game()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _ship() -> Ship:
	var g := VoxelGrid.new(16, 8, 12)
	for z in 12:
		for x in 16:
			g.set_at(x, 0, z, Blocks.S_HULL)
	g.set_at(0, 0, 0, Blocks.CORE)
	Modules.stamp(g, Vector3i(4, 1, 6), Blocks.CARGO_L, 0)
	var s := Ship.new()
	_holder.add_child(s)
	s.setup_ship({"grid": g, "voxel_size": 0.5, "cockpit": Vector3(1, 3, 1)}, 0)
	return s


## A trade post with an item it has in stock: {"entry", "info", "item"}.
func _post(state: GameState) -> Dictionary:
	for s in state.galaxy.systems:
		for e in SystemContent.describe(s, state.galaxy).stations:
			if (e["kind"] as int) != NpcStation.Kind.TRADE_POST or Trade.refusal(state, e) != "":
				continue
			for it in Market.trades(e, state):
				if Market.stock(state, e, it) >= 30.0 and Market.sell_price(state, e, s, it) > 2:
					return {"entry": e, "info": s, "item": it}
	return {}


func _basis(state: GameState, item: String, key: String) -> float:
	return (state.cost_basis.get(item, {}) as Dictionary).get(key, 0.0) as float


func _test_basis() -> void:
	var state := GameState.new_game(1234)
	state.credits = 1000000
	var f := _post(state)
	_check("a trade post with stock exists", not f.is_empty())
	var entry := f["entry"] as Dictionary
	var info := f["info"] as SystemInfo
	var item := f["item"] as String
	var sid := entry["id"] as String
	var ship := _ship()
	await physics_frame
	var events := WorldEvents.new()
	Trade.events = events
	var seen: Array[int] = []
	events.traded.connect(func(_s: String, _i: String, _u: float, _c: int) -> void: seen.append(state.trade_log.size()))

	var p1 := Trade.buy(state, ship, entry, info, item, 10.0)
	var p2 := Trade.buy(state, ship, entry, info, item, 10.0)
	_check("buys add to the basis", p1 > 0 and p2 > 0 and _basis(state, item, "units") == 20.0 and _basis(state, item, "cr") == float(p1 + p2),
		str(state.cost_basis))
	var row: Dictionary = state.trade_log[0]
	_check("a purchase is logged with negative units and no profit", row["station"] == sid and row["item"] == item
		and row["units"] == -10.0 and row["credits"] == p1 and not row.has("profit") and row.has("t"), str(row))
	_check("the log row is there when `traded` fires", seen == [1, 2], str(seen))

	var got := Trade.sell(state, ship, entry, info, item, 5.0)
	var cost := float(p1 + p2) / 4.0
	var sale := state.trade_log.back() as Dictionary
	_check("a sale takes the average out of the basis", _basis(state, item, "units") == 15.0
		and absf(_basis(state, item, "cr") - (float(p1 + p2) - cost)) < 0.01, str(state.cost_basis))
	_check("a sale logs credits minus cost as profit", sale["units"] == 5.0 and sale["credits"] == got and sale["profit"] == got - roundi(cost), str(sale))
	_check("the note for a sale with a basis", Trade.profit_note(state) == ", profit %d" % (got - roundi(cost)), Trade.profit_note(state))

	# More than was bought: the rest is mined or produced, pure earnings, and the basis is gone.
	ship.put_goods(item, 5.0)
	var left := _basis(state, item, "cr")
	var got2 := Trade.sell(state, ship, entry, info, item, 20.0)
	sale = state.trade_log.back() as Dictionary
	_check("selling more than was bought costs only the basis", got2 > 0 and sale["profit"] == got2 - roundi(left)
		and not state.cost_basis.has(item), "%s %s" % [sale, state.cost_basis])
	ship.put_goods(item, 3.0)
	var got3 := Trade.sell(state, ship, entry, info, item, 3.0)
	sale = state.trade_log.back() as Dictionary
	_check("units without a basis are pure earnings", sale["profit"] == got3 and sale["credits"] == got3, str(sale))
	_check("no note without a basis", Trade.profit_note(state) == "", Trade.profit_note(state))

	for i in GameState.TRADE_LOG_MAX + 5:
		ship.put_goods(item, 1.0)
		Trade.sell(state, ship, entry, info, item, 1.0)
	_check("the log keeps the newest rows only", state.trade_log.size() == GameState.TRADE_LOG_MAX
		and state.trade_log.back()["units"] == 1.0, str(state.trade_log.size()))

	Trade.buy(state, ship, entry, info, item, 4.0)
	var json: Variant = JSON.parse_string(JSON.stringify(state.to_dict()))
	var back := GameState.from_dict(json as Dictionary)
	_check("the basis survives a save", _basis(back, item, "units") == 4.0 and _basis(back, item, "cr") == _basis(state, item, "cr"), str(back.cost_basis))
	_check("the log survives a save with its types", back.trade_log.size() == state.trade_log.size()
		and back.trade_log.back()["credits"] is int and back.trade_log[0]["profit"] is int, str(back.trade_log.back()))
	var d := state.to_dict()
	d.erase("cost_basis")
	d.erase("trade_log")
	var old := GameState.from_dict(d)
	_check("a save without them loads", GameState.check_shape(d) == "" and old.cost_basis.is_empty() and old.trade_log.is_empty())

	Trade.events = null
	events.free()
	ship.queue_free()
	await physics_frame


## In the running game: goods used up elsewhere leave the basis, the HUD shows the change and says what a sale earned.
func _test_in_game() -> void:
	var scratch := OS.get_user_data_dir().path_join("trade_log_saves")
	DirAccess.make_dir_recursive_absolute(scratch)
	var m := await MpBoot.boot(self, 1, "home", scratch)
	m.raid.process_mode = Node.PROCESS_MODE_DISABLED
	var state := m.state
	state.credits = 1000000
	var f := _post(state)
	var entry := f["entry"] as Dictionary
	var info := f["info"] as SystemInfo
	var item := f["item"] as String
	var notes: Array[String] = []
	m.events.notify.connect(func(t: String, _l: int, _a: String) -> void: notes.append(t))
	await process_frame
	m.station.storage[item] = 0.0
	Trade.events = m.events

	Trade.buy(state, m.player, entry, info, item, 10.0)
	_check("a purchase raises no toast", notes.is_empty(), str(notes))
	_check("a purchase shows what it cost", m.hud.credit_change_text().begins_with("-"), m.hud.credit_change_text())
	m.player.take_hold(item, 10.0)   # built with, not sold
	var paid := Trade.buy(state, m.player, entry, info, item, 2.0)
	_check("goods used up elsewhere leave the basis", _basis(state, item, "units") == 2.0 and _basis(state, item, "cr") == float(paid), str(state.cost_basis))
	Trade.transfer_to_station(m.station, m.player, item, 1.0)
	Trade.sell(state, m.player, entry, info, item, 1.0)
	_check("goods in home storage keep their basis", _basis(state, item, "units") == 1.0, str(state.cost_basis))
	notes.assign(notes.filter(func(t: String) -> bool: return not t.begins_with("Goal reached")))   # the first sale of a game is a goal as well
	_check("a sale with a basis is one toast with the profit", notes.size() == 1 and notes[0].begins_with("Sold 1 %s at %s: +" % [Economy.item_name(item), Trade.station_title(state, entry)])
		and notes[0].contains("\u00a0Cr, profit "), str(notes))

	m.hud.note_credit_change(0)
	m.hud._process(5.0)
	_check("the change fades out", m.hud.credit_change_text() == "", m.hud.credit_change_text())
	m.hud.note_credit_change(1000)
	m.hud._process(0.5)
	m.hud.note_credit_change(303)
	_check("changes within a second add up", m.hud.credit_change_text() == "+1 303 Cr", m.hud.credit_change_text())
	m.hud._process(1.5)
	m.hud.note_credit_change(-840)
	_check("a later change stands alone", m.hud.credit_change_text() == "-840 Cr", m.hud.credit_change_text())

	notes.clear()
	m.player.put_goods("steel", 5.0)
	state.cost_basis.clear()
	for it in Market.trades(entry, state):
		if it == item:
			m.player.put_goods(item, 2.0)
			Trade.sell(state, m.player, entry, info, item, 2.0)
	_check("a sale without a basis raises no toast", notes.is_empty(), str(notes))

	m.player.cargo.clear()
	m.player.goods.clear()
	m.player.cargo_cap = 450.0
	m.player.ore_cap = 1800.0
	_check("purse: nothing while flying empty", Hud.purse_entries(m.player, false).is_empty())
	var both := Hud.purse_entries(m.player, true)
	_check("purse: both while docked", both.size() == 2 and (both[0]["text"] as String) == "Ore 0 / %d" % roundi(m.player.ore_cap)
		and (both[1]["text"] as String) == "Hold 0 / %d" % roundi(m.player.cargo_cap), str(both))
	m.player.put_goods(item, 3.0)
	var one := Hud.purse_entries(m.player, false)
	_check("purse: only the filled hold in flight", one.size() == 1 and (one[0]["text"] as String).begins_with("Hold 3 /"), str(one))
	m.player.cargo[Blocks.IRON] = m.player.ore_cap
	m.player.note_full()
	var full := Hud.purse_entries(m.player, false)
	_check("purse: a full ore hold is marked", full.size() == 2 and full[0]["full"] == true and full[1]["full"] == false, str(full))
	m.player.cargo_cap = Tuning.UNLIMITED
	var plain := Hud.purse_entries(m.player, false)
	_check("purse: plain count while unlimited", (plain[1]["text"] as String) == "Hold 3", str(plain))

	m.hud.hints.clear()
	m.hud.hints._seen.erase("trading_station")
	m.events.docked.emit(entry["id"] as String)
	_check("docking at a trading station hints at Trade and Market", m.hud.hints.seen("trading_station"))
	await MpBoot.free_main(m)
