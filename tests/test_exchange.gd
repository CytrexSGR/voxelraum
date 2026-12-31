extends SceneTree
## The trade exchange (docs/plan-sandbox-6-works.md, lane E2): quotes over the stations within three gates, deals that move
## real stock, no circle that pays, the standing orders with their purse, the catch up, the save, the commands and the page.
## Run: godot --audio-driver Dummy --headless --fixed-fps 60 --path . --script tests/test_exchange.gd

const HOUR := 3600.0

var _failed := 0
var _holder: Node3D
var _scratch := ""


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	InputSetup.install()
	_scratch = OS.get_environment("XDG_DATA_HOME").path_join("exchange_saves")
	StartScreen.shown = true
	_run.call_deferred()


## `ok` is a Variant: a comparison with a value out of a record is one to the type check.
func _check(name: String, ok: Variant, reason := "") -> void:
	var good := ok as bool
	if not good:
		_failed += 1
	print(("ok   " if good else "FAIL ") + name + ("" if good or reason == "" else " (%s)" % reason))


func _run() -> void:
	_holder = Node3D.new()
	root.add_child(_holder)
	await process_frame
	_test_stands()
	_test_quote()
	_test_sell_and_buy()
	_test_refusals()
	_test_no_pump()
	_test_stations_out()
	_test_orders()
	_test_left_to_the_stations()
	_test_trader_keeps()
	_test_catch_up()
	_test_house_cap()
	_test_save()
	await _test_main()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers ---------------------------------------------------------------------------------------

func _station(stock := {}) -> Station:
	var g := VoxelGrid.new(20, 3, 3)
	g.set_at(0, 0, 1, Blocks.CORE)
	for x in range(1, g.sx):
		g.set_at(x, 0, 1, Blocks.STORAGE)
	var s := Station.new()
	_holder.add_child(s)
	s.setup_station({"grid": g, "voxel_size": 1.0})
	s.storage.clear()
	for item: String in stock:
		s.storage[item] = float(stock[item] as int)
	return s


func _built(st: GameState) -> void:
	st.works.append({"id": "w1", "kind": "exchange", "system": st.galaxy.home_id, "pos": [0.0, 900.0, 0.0], "yaw": 0.0,
			"stage": GreatWorks.STAGES, "goods": {}, "weld": 0, "t": 0.0, "done": 0.0})


func _game(seed_value := 1) -> GameState:
	var st := GameState.new_game(seed_value)
	_built(st)
	st.credits = 200000
	return st


## The stations within reach that trade `item`: [{"entry", "info", "gates"}].
func _near(st: GameState, item: String) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var gates := PriceBook.reach(st, st.galaxy.home_id, Exchange.REACH)
	for sys: int in gates:
		var info := st.galaxy.get_system(sys)
		for entry in SystemContent.describe(info, st.galaxy).stations:
			if Market.trades(entry, st).has(item) and Trade.refusal(st, entry) == "":
				out.append({"entry": entry, "info": info, "gates": gates[sys] as int})
	return out


func _total_stock(st: GameState, item: String) -> float:
	var seen := {}
	var sum := 0.0
	for r in _near(st, item):
		var key := Market._shelf_key(st, r["entry"] as Dictionary, item)
		if not seen.has(key):
			seen[key] = true
			sum += Market.stock(st, r["entry"] as Dictionary, item)
	return sum


func _fee(gates: int) -> float:
	return Exchange.FEE + Exchange.FEE_GATE * float(gates)


# --- what stands -----------------------------------------------------------------------------------

func _test_stands() -> void:
	var st := GameState.new_game(1)
	var home := _station({Economy.STEEL: 500})
	_check("no exchange at the start", not Exchange.stands(st))
	var before := JSON.stringify(st.to_dict())
	var why := Exchange.trade(st, home, "sell", Economy.STEEL, 100.0)
	_check("without it nothing is sold", why != "" and home.amount(Economy.STEEL) == 500.0, why)
	_check("without it no order is taken", Exchange.set_order(st, "sell", Economy.STEEL, 100.0, 5) != "")
	st.world_time = 2.0 * HOUR
	var reports := Exchange.tick(st, home)
	st.world_time = 0.0
	_check("without it the tick does and keeps nothing", reports.is_empty() and JSON.stringify(st.to_dict()) == before)
	home.queue_free()


# --- quotes ----------------------------------------------------------------------------------------

func _test_quote() -> void:
	var st := _game()
	var goods := Exchange.goods(st)
	_check("it deals in what the stations around deal in", goods.has(Economy.STEEL) and goods.has(Economy.IRON_ORE) and goods.size() >= 10,
			str(goods))
	var lot := 100.0
	var q := Exchange.quote(st, Economy.STEEL, lot, false)
	var best := 0.0
	for r in _near(st, Economy.STEEL):
		var total := Market.batch_total(st, r["entry"] as Dictionary, r["info"] as SystemInfo, Economy.STEEL, lot, false)
		best = maxf(best, total * (1.0 - _fee(r["gates"] as int)))
	_check("a sale pays at least what the best single station pays less the fee", (q["units"] as int) == 100
			and (q["total"] as int) >= floori(best) - 1, "%d / %.1f" % [q["total"], best])
	var cheapest := INF
	for r in _near(st, Economy.STEEL):
		var e := r["entry"] as Dictionary
		if Market.stock(st, e, Economy.STEEL) >= lot:
			cheapest = minf(cheapest, Market.batch_total(st, e, r["info"] as SystemInfo, Economy.STEEL, lot, true) * (1.0 + _fee(r["gates"] as int)))
	var b := Exchange.quote(st, Economy.STEEL, lot, true)
	_check("a purchase costs the lot's price, more than a sale brings", (b["units"] as int) == 100 and (b["total"] as int) > (q["total"] as int),
			"%d / %d" % [b["total"], q["total"]])
	_check("a purchase costs about the cheapest station's lot at least", (b["total"] as int) >= floori(cheapest) - 2,
			"%d / %.1f" % [b["total"], cheapest])
	var big := Exchange.quote(st, Economy.STEEL, 3000.0, false)
	var parts := big["parts"] as Array
	var sum := 0
	for p: Dictionary in parts:
		sum += p["units"] as int
	_check("a big lot goes to several stations and adds up", parts.size() > 1 and sum == (big["units"] as int) and sum == 3000,
			"%d parts, %d units" % [parts.size(), sum])
	_check("a big lot pays less a unit than a small one", (big["total"] as float) / 3000.0 < (q["total"] as float) / 100.0 + 0.001)
	var all := Exchange.quote(st, Economy.STEEL, 1.0e7, true)
	_check("no more is offered than the shelves hold", (all["units"] as int) <= floori(_total_stock(st, Economy.STEEL))
			and (all["units"] as int) > 0, "%d of %d" % [all["units"], floori(_total_stock(st, Economy.STEEL))])
	_check("a quote changes nothing", st.credits == 200000 and st.market.is_empty() and st.exchange.is_empty())


# --- deals -----------------------------------------------------------------------------------------

func _test_sell_and_buy() -> void:
	var st := _game()
	var home := _station({Economy.STEEL: 800})
	var stock_before := _total_stock(st, Economy.STEEL)
	var credits := st.credits
	var q := Exchange.quote(st, Economy.STEEL, 500.0, false)
	var out := {}
	var why := Exchange.trade(st, home, "sell", Economy.STEEL, 500.0, -1, out)
	_check("sells what was quoted", why == "" and st.credits - credits == (q["total"] as int) and home.amount(Economy.STEEL) == 300.0,
			"%s %d %d" % [why, st.credits - credits, q["total"]])
	_check("the stations hold what was sold (up to a site's cap)", _total_stock(st, Economy.STEEL) > stock_before)
	_check("it is in the trade log, station by station", not st.trade_log.is_empty()
			and (st.trade_log.back() as Dictionary)["item"] == Economy.STEEL)
	_check("standing moves as with any deal", not st.rep_cr.is_empty() or not st.reputation.is_empty())
	_check("the exchange notes it in its log", not Exchange.log_rows(st).is_empty())
	stock_before = _total_stock(st, Economy.ELECTRONICS)
	credits = st.credits
	q = Exchange.quote(st, Economy.ELECTRONICS, 60.0, true)
	why = Exchange.trade(st, home, "buy", Economy.ELECTRONICS, 60.0)
	_check("buys what was quoted into the storage", why == "" and credits - st.credits == (q["total"] as int)
			and home.amount(Economy.ELECTRONICS) == 60.0, "%s %d %d" % [why, credits - st.credits, q["total"]])
	_check("the shelves hold that much less", absf(stock_before - _total_stock(st, Economy.ELECTRONICS) - 60.0) < 1.0,
			"%.1f" % (stock_before - _total_stock(st, Economy.ELECTRONICS)))
	_check("the purchase price is kept for the profit", (st.cost_basis.get(Economy.ELECTRONICS, {}) as Dictionary).get("units", 0.0) == 60.0)
	home.queue_free()


func _test_refusals() -> void:
	var st := _game()
	var home := _station({Economy.STEEL: 40})
	var cases := {
		"more than the storage holds": ["sell", Economy.STEEL, 41.0, -1],
		"half a unit is not all of it": ["sell", Economy.STEEL, 0.5, -1],
		"nothing in the storage": ["sell", Economy.PARTS, 10.0, -1],
		"no credits": ["buy", Economy.ELECTRONICS, 50.0, -1],
		"more than the stations have": ["buy", Economy.STEEL, 1.0e7, -1],
		"a sale under his limit": ["sell", Economy.STEEL, 40.0, 100000],
		"a purchase over his limit": ["buy", Economy.STEEL, 10.0, 1],
		"no such good": ["buy", Economy.FREIGHT, 1.0, -1],
	}
	st.credits = 100
	for name: String in cases:
		var c := cases[name] as Array
		var before := [st.credits, home.storage.duplicate(), st.market.duplicate(true), st.trade_log.size(), st.exchange.duplicate(true)]
		var why := Exchange.trade(st, home, c[0] as String, c[1] as String, c[2] as float, c[3] as int)
		var after := [st.credits, home.storage.duplicate(), st.market.duplicate(true), st.trade_log.size(), st.exchange.duplicate(true)]
		_check("refused and nothing changed: " + name, why != "" and var_to_str(before) == var_to_str(after), why)
	st.credits = 1000000
	home.storage[Economy.ELECTRONICS] = home.capacity()
	var full := Exchange.trade(st, home, "buy", Economy.ELECTRONICS, 10.0)
	_check("a full storage takes nothing", full != "" and st.credits == 1000000, full)
	home.queue_free()


# --- no circle pays --------------------------------------------------------------------------------

func _test_no_pump() -> void:
	for rep: int in [0, 100]:
		var st := _game()
		for f in Factions.all():
			if not f.hostile:
				st.reputation[f.id] = rep
		var worst_quote := ""
		var buy_first := -1.0e9
		var sell_first := -1.0e9
		var waited := -1.0e9
		for item: String in Exchange.goods(st):
			var home := _station({item: 50})
			var bid := Exchange.quote(st, item, 50.0, false)
			var ask := Exchange.quote(st, item, 50.0, true)
			if (ask["units"] as int) > 0 and (ask["total"] as float) / (ask["units"] as int) <= (bid["total"] as float) / 50.0:
				worst_quote = "%s ask %d/%d bid %d/50" % [item, ask["total"], ask["units"], bid["total"]]
			var credits := st.credits
			if Exchange.trade(st, home, "buy", item, 40.0) == "":
				var half := st.credits
				_check_quiet(Exchange.trade(st, home, "sell", item, 40.0) == "", "sell back " + item)
				buy_first = maxf(buy_first, float(st.credits - credits) / maxf(float(credits - half), 1.0))
			credits = st.credits
			if Exchange.trade(st, home, "sell", item, 40.0) == "":
				var got := st.credits - credits
				if Exchange.trade(st, home, "buy", item, 40.0) == "":
					sell_first = maxf(sell_first, float(st.credits - credits) / maxf(float(got), 1.0))
			# Waiting between the two legs, up to just under the exchange's memory.
			for wait: float in [300.0, 6.0 * HOUR, 23.9 * HOUR]:
				var t := st.world_time
				credits = st.credits
				if Exchange.trade(st, home, "buy", item, 40.0) != "":
					continue
				var cost := credits - st.credits
				st.world_time = t + wait
				_check_quiet(Exchange.trade(st, home, "sell", item, 40.0) == "", "sell later " + item)
				waited = maxf(waited, float(st.credits - credits) / maxf(float(cost), 1.0))
				st.world_time = t + MEMORY_GAP
			home.queue_free()
		_check("standing %d: the ask is above the bid for every good" % rep, worst_quote == "", worst_quote)
		_check("standing %d: buying and selling back loses" % rep, buy_first < 0.0 and buy_first > -1.0e8, "%.3f" % buy_first)
		_check("standing %d: selling and buying back loses" % rep, sell_first < 0.0 and sell_first > -1.0e8, "%.3f" % sell_first)
		_check("standing %d: waiting does not help within a day" % rep, waited < 0.0 and waited > -1.0e8, "%.3f" % waited)


const MEMORY_GAP := Exchange.MEMORY_S + 1.0


func _check_quiet(ok: bool, name: String) -> void:
	if not ok:
		_check(name, false)


# --- stations that take no part --------------------------------------------------------------------

func _test_stations_out() -> void:
	var st := _game()
	var q := Exchange.quote(st, Economy.STEEL, 200.0, false)
	var first := (q["parts"] as Array)[0] as Dictionary
	st.destroyed_npc[first["id"]] = st.world_time + HOUR
	var again := Exchange.quote(st, Economy.STEEL, 200.0, false)
	_check("a destroyed station takes no part", (again["parts"] as Array).all(func(p: Dictionary) -> bool: return p["id"] != first["id"]))
	st.destroyed_npc.erase(first["id"])
	var faction := ""
	for r in _near(st, Economy.STEEL):
		if (r["entry"] as Dictionary)["id"] == first["id"]:
			faction = (r["entry"] as Dictionary)["faction"] as String
	if faction != "":
		st.reputation[faction] = GameState.HOSTILE_BELOW - 1
		again = Exchange.quote(st, Economy.STEEL, 200.0, false)
		_check("a station at war with him takes no part", (again["parts"] as Array).all(func(p: Dictionary) -> bool: return p["id"] != first["id"]))


# --- what stays where it is ------------------------------------------------------------------------

## Buying every unit the exchange offers leaves every station its share; a standing order leaves more.
func _test_left_to_the_stations() -> void:
	var st := _game()
	var home := _station()
	for item: String in [Economy.STEEL, Economy.PARTS]:
		var most := Exchange.quote(st, item, 1000000.0, true)
		var short := ""
		for part: Dictionary in most["parts"] as Array:
			var entry := part["entry"] as Dictionary
			var left := Market.stock(st, entry, item) - float(part["units"] as int)
			if left + 1.0 < 0.25 * Market._target_of(st, entry, item):
				short = "%s left %.0f of %.0f" % [entry["id"], left, Market._target_of(st, entry, item)]
		_check("a lot leaves the station its share of %s" % item, (most["units"] as int) > 0 and short == "", short)
	Exchange.set_order(st, "buy", Economy.STEEL, 1000000.0, 100000)
	Exchange.set_purse(st, 2000000000)
	st.credits = 2000000000
	for k in 300:
		st.world_time += Exchange.CALL_S
		Exchange.tick(st, home)
		home.storage.clear()
	# Three quarters of its target and 80 units at least stay on every shelf the order drew from.
	var short := ""
	for r in _near(st, Economy.STEEL):
		var entry := r["entry"] as Dictionary
		var sid := entry["id"] as String
		if st.trade_log.any(func(t: Dictionary) -> bool: return t["station"] == sid):
			var least := maxf(0.75 * Market._target_of(st, entry, Economy.STEEL), 80.0)
			if Market.stock(st, entry, Economy.STEEL) + 1.0 < least:
				short = "%s holds %.0f, keeps %.0f" % [sid, Market.stock(st, entry, Economy.STEEL), least]
	_check("standing purchases leave a good stock", not st.trade_log.is_empty() and short == "", short)
	# Booking a deal costs time with every station in it, and it happens in one frame.
	var fresh := _game()
	Exchange.set_order(fresh, "buy", Economy.CRYSTAL_ORE, 1000000.0, 100000)
	Exchange.set_purse(fresh, 2000000000)
	fresh.world_time = Exchange.CALL_S + 1.0
	home.storage.clear()
	Exchange.tick(fresh, home)
	_check("a standing purchase deals with at most three stations", fresh.trade_log.size() >= 1 and fresh.trade_log.size() <= 3,
			str(fresh.trade_log.size()))
	home.queue_free()


## A sale by standing order brings less a unit than the same lot sold at the dock.
func _test_trader_keeps() -> void:
	var st := _game()
	var home := _station({Economy.STEEL: 100})
	var at_dock := Exchange.quote(st, Economy.STEEL, 100.0, false)
	Exchange.set_order(st, "sell", Economy.STEEL, 0.0, 0)
	st.world_time = Exchange.CALL_S + 1.0
	var credits := st.credits
	Exchange.tick(st, home)
	var share := float(st.credits - credits) / (at_dock["total"] as float)
	_check("the trader keeps his share of a standing sale", home.amount(Economy.STEEL) == 0.0 and share > 0.5 and share < 0.65, "%.2f" % share)
	home.queue_free()


# --- standing orders -------------------------------------------------------------------------------

func _test_orders() -> void:
	var st := _game()
	var home := _station({Economy.STEEL: 1000, Economy.ELECTRONICS: 0})
	_check("a sell order is taken", Exchange.set_order(st, "sell", Economy.STEEL, 400.0, 5) == "")
	_check("a buy order is taken", Exchange.set_order(st, "buy", Economy.ELECTRONICS, 30.0, 100000) == "")
	_check("the purse starts empty", Exchange.purse(st) == 0)
	_check("a second order for the same replaces it", Exchange.set_order(st, "sell", Economy.STEEL, 300.0, 5) == ""
			and Exchange.orders(st).size() == 2)
	var reports := Exchange.tick(st, home)
	_check("nobody has called yet", reports.is_empty() and home.amount(Economy.STEEL) == 1000.0)
	st.world_time = Exchange.CALL_S + 1.0
	var credits := st.credits
	reports = Exchange.tick(st, home)
	var sold := 1000.0 - home.amount(Economy.STEEL)
	var got := st.credits - credits
	_check("a call sells one lot of at most 3 000 Cr", sold > 0.0 and got > 0 and got <= 3100, "%.0f for %d" % [sold, got])
	_check("an empty purse buys nothing", home.amount(Economy.ELECTRONICS) == 0.0)
	_check("one report for the call", reports.size() <= 1, str(reports))
	_check("the order knows what it brought", Exchange.earned(st, Exchange.orders(st)[0]) == got, str(Exchange.earned(st, Exchange.orders(st)[0])))
	for k in 40:
		st.world_time += Exchange.CALL_S
		Exchange.tick(st, home)
	_check("it keeps what it shall", home.amount(Economy.STEEL) == 300.0, str(home.amount(Economy.STEEL)))
	_check("an hour later the order has earned nothing", Exchange.earned(st, Exchange.orders(st)[0]) == 0)
	_check("the purse is set", Exchange.set_purse(st, 1500) == "" and Exchange.purse(st) == 1500)
	credits = st.credits
	for k in 40:
		st.world_time += Exchange.CALL_S
		Exchange.tick(st, home)
	var spent := credits - st.credits
	_check("purchases take no more than the purse", spent > 0 and spent <= 1500 and Exchange.purse(st) == 1500 - spent,
			"%d, left %d" % [spent, Exchange.purse(st)])
	Exchange.set_purse(st, 100000)
	for k in 40:
		st.world_time += Exchange.CALL_S
		Exchange.tick(st, home)
	_check("it buys up to the amount", home.amount(Economy.ELECTRONICS) == 30.0, str(home.amount(Economy.ELECTRONICS)))
	home.storage[Economy.STEEL] = 1000.0
	Exchange.set_order(st, "sell", Economy.STEEL, 300.0, 100000)
	st.world_time += Exchange.CALL_S
	Exchange.tick(st, home)
	_check("a price he does not accept sells nothing", home.amount(Economy.STEEL) == 1000.0)
	var items: Array[String] = [Economy.IRON_ORE, Economy.CRYSTAL_ORE, Economy.PARTS, Economy.ALLOY, Economy.SUPPLIES, Economy.MUNITIONS]
	for item in items:
		Exchange.set_order(st, "sell", item, 0.0, 1)
	_check("eight orders and no more", Exchange.orders(st).size() == 8 and Exchange.set_order(st, "sell", Economy.TITANIUM, 0.0, 1) != "")
	var id := (Exchange.orders(st)[0])["id"] as int
	_check("an order can be struck", Exchange.cancel(st, id) == "" and Exchange.orders(st).size() == 7 and Exchange.cancel(st, id) != "")
	_check("bad orders are refused", Exchange.set_order(st, "swap", Economy.STEEL, 1.0, 1) != "" and Exchange.set_order(st, "sell", "nonsense", 1.0, 1) != ""
			and Exchange.set_order(st, "sell", Economy.STEEL, -1.0, 1) != "")
	st.works.clear()
	var kept := home.storage.duplicate()
	st.world_time += 10.0 * Exchange.CALL_S
	Exchange.tick(st, home)
	_check("a work taken down stops the orders and keeps them", var_to_str(home.storage) == var_to_str(kept) and Exchange.orders(st).size() == 7)
	home.queue_free()


# --- a long absence --------------------------------------------------------------------------------

func _test_catch_up() -> void:
	var st := _game()
	var home := _station({Economy.STEEL: 5000, Economy.TITANIUM: 2000})
	Exchange.set_order(st, "sell", Economy.STEEL, 0.0, 1)
	Exchange.set_order(st, "sell", Economy.TITANIUM, 0.0, 1)
	Exchange.tick(st, home)
	var other := GameState.from_dict(JSON.parse_string(JSON.stringify(st.to_dict())) as Dictionary)
	var home2 := _station({Economy.STEEL: 5000, Economy.TITANIUM: 2000})
	st.world_time = 20.0 * HOUR
	other.world_time = 20.0 * HOUR
	var reports := Exchange.tick(st, home)
	var steps := 0
	var more: Array[Dictionary] = Exchange.step(other, home2, 0)
	while Exchange.busy(other) and steps < 1000000:
		more.append_array(Exchange.step(other, home2, 0))
		steps += 1
	_check("small steps end like one long one", home.amount(Economy.STEEL) == home2.amount(Economy.STEEL)
			and st.credits == other.credits and steps > 100, "%d / %d in %d steps" % [st.credits, other.credits, steps])
	_check("the world's clock is where it was", st.world_time == 20.0 * HOUR and other.world_time == 20.0 * HOUR)
	_check("the absence is one report", reports.size() == 1 and more.size() == 1, "%d %d" % [reports.size(), more.size()])
	_check("something was sold on the way", home.amount(Economy.STEEL) < 5000.0 and st.credits > 200000)
	_check("the next call lies ahead", (st.exchange.get("next_t", 0.0) as float) > st.world_time)
	st.world_time = 2000.0 * HOUR
	home.storage[Economy.STEEL] = 1.0e6
	var before := st.credits
	Exchange.tick(st, home)
	_check("at most a thousand calls are made up", st.credits - before <= Exchange.CATCH_UP_MAX * 2 * 3100
			and (st.exchange.get("next_t", 0.0) as float) > st.world_time)
	home.queue_free()
	home2.queue_free()


# --- the trading houses ----------------------------------------------------------------------------

func _test_house_cap() -> void:
	var st := _game()
	var home := _station({Economy.STEEL: 100})
	st.houses["offer"] = {"seq": 1, "house": "orlen", "name": "House Orlen", "item": Economy.STEEL, "units": 100, "price": 500,
			"until": st.world_time + 360.0, "have": 100, "sold": 0, "paid": 0}
	_check("without a purchase a house pays its price", (Houses.offer(st)["price"] as int) == 500)
	var credits := st.credits
	_check("bought at the exchange", Exchange.trade(st, home, "buy", Economy.STEEL, 50.0) == "")
	var unit := float(credits - st.credits) / 50.0
	var price := Houses.offer(st)["price"] as int
	_check("then the house pays less than he paid", price >= 1 and float(price) < unit, "%d / %.2f" % [price, unit])
	credits = st.credits
	var out := {}
	Houses.sell(st, home, 50.0, out)
	_check("buying there and selling to a house does not pay", st.credits - credits < roundi(unit * 50.0), "%d for %.0f" % [st.credits - credits, unit * 50.0])
	var caps := Houses._caps(st, Economy.STEEL, {})
	_check("new calls and requests respect it too", float(caps.y) < unit, "%s / %.2f" % [caps, unit])
	st.world_time += Exchange.MEMORY_S + 1.0
	_check("a day later it is forgotten", Exchange.sale_cap(st, Economy.STEEL) == INF)
	# The other way round: sold to a house first, then bought back.
	(st.houses["offer"] as Dictionary).merge({"units": 40, "price": 700, "until": st.world_time + 360.0, "sold": 0, "paid": 0}, true)
	_check("sold to a house", Houses.sell(st, home, 10.0, {}) == "")
	_check("what a house paid for costs more at the exchange for a day", Exchange.floor_ask(st, Economy.STEEL, 1.0) >= 700.0 * Exchange.MARGIN - 0.01,
			str(Exchange.floor_ask(st, Economy.STEEL, 1.0)))
	home.queue_free()


# --- the save --------------------------------------------------------------------------------------

func _test_save() -> void:
	var st := _game()
	var home := _station({Economy.STEEL: 1000})
	Exchange.set_order(st, "sell", Economy.STEEL, 100.0, 3)
	Exchange.set_purse(st, 777)
	Exchange.trade(st, home, "buy", Economy.PARTS, 10.0)
	Exchange.trade(st, home, "sell", Economy.STEEL, 100.0)
	st.world_time = Exchange.CALL_S + 1.0
	Exchange.tick(st, home)
	var text := JSON.stringify(st.to_dict())
	var back := GameState.from_dict(JSON.parse_string(text) as Dictionary)
	_check("the save keeps orders, purse, memory and log", Exchange.orders(back).size() == 1 and Exchange.purse(back) == 777
			and absf(Exchange.sale_cap(back, Economy.PARTS) - Exchange.sale_cap(st, Economy.PARTS)) < 0.01
			and Exchange.log_rows(back).size() == Exchange.log_rows(st).size()
			and Exchange.earned(back, Exchange.orders(back)[0]) == Exchange.earned(st, Exchange.orders(st)[0]))
	var plain := GameState.new_game(1).to_dict()
	_check("a game that never used it saves no field", not plain.has("exchange"))
	_check("an old save loads", GameState.from_dict(plain).exchange.is_empty())
	for bad: Variant in [7, "x", [1], null, {"orders": 5, "purse": "many", "paid": [], "taken": {"stahl": 4}, "log": {}, "next_t": "soon"},
			{"orders": [3, {"id": "a"}, {"side": "sell", "item": "nonsense"}], "purse": -5, "taken": {"stahl": [[1], "x", [0.0, -3.0]]},
			"call": {"t": "x", "left": 2}}]:
		var d := GameState.new_game(1).to_dict()
		d["exchange"] = bad
		var broken := GameState.from_dict(d)
		_built(broken)
		broken.world_time = 1000.0
		Exchange.tick(broken, home)
		_check("a damaged value falls back: %s" % str(bad).left(40), Exchange.orders(broken).is_empty() and Exchange.purse(broken) == 0
				and Exchange.sale_cap(broken, Economy.STEEL) == INF)
	home.queue_free()


# --- the running game ------------------------------------------------------------------------------

func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _test_main() -> void:
	DirAccess.make_dir_recursive_absolute(_scratch)
	var state := MpScenario.new_state(1, "home")
	Main.boot_state = state
	SaveGame.dir_override = _scratch
	var m := (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(m)
	current_scene = m
	await _frames(6)
	var cmds := Commands.of(m)
	for cmd: String in ["exchange_trade", "exchange_order", "exchange_cancel", "exchange_purse"]:
		_check("command %s is there" % cmd, cmds.has_command(cmd))
	m.station.storage[Economy.STEEL] = 600.0
	var r := cmds.submit("local", "exchange_trade", {"side": "sell", "item": Economy.STEEL, "units": 10.0}, "ui")
	_check("refused without an exchange", not r.ok and m.station.amount(Economy.STEEL) == 600.0, r.reason)
	m.station_menu.open_for("home")
	await _frames(3)
	_check("no tab before it stands", not m.station_menu._tabs_here("home").has("Exchange"))
	m.station_menu.close()
	_built(m.state)
	m.player.global_position = m.station.com_world() + Vector3(0, 0, Tuning.g().dock_range * 0.4)
	m.player.linear_velocity = Vector3.ZERO
	await _frames(30)
	var credits := m.state.credits
	r = cmds.submit("local", "exchange_trade", {"side": "sell", "item": Economy.STEEL, "units": 10.0}, "ui")
	_check("sells through the command", r.ok and m.state.credits > credits and m.station.amount(Economy.STEEL) == 590.0, r.reason)
	r = cmds.submit("local", "exchange_order", {"side": "sell", "item": Economy.STEEL, "amount": 100.0, "price": 1}, "ui")
	_check("takes an order through the command", r.ok and Exchange.orders(m.state).size() == 1, r.reason)
	r = cmds.submit("local", "exchange_purse", {"amount": 500}, "ui")
	_check("sets the purse through the command", r.ok and Exchange.purse(m.state) == 500, r.reason)
	var left := m.station.amount(Economy.STEEL)
	m.state.world_time += Exchange.CALL_S + 1.0
	await _frames(120)
	_check("the running game brings the trader", m.station.amount(Economy.STEEL) < left, str(m.station.amount(Economy.STEEL)))
	r = cmds.submit("local", "exchange_cancel", {"id": Exchange.orders(m.state)[0]["id"]}, "ui")
	_check("strikes an order through the command", r.ok and Exchange.orders(m.state).is_empty(), r.reason)
	m.state.shared = {"world": "x"}
	r = cmds.submit("local", "exchange_purse", {"amount": 1}, "ui")
	_check("nothing in the lasting world", not r.ok and Exchange.purse(m.state) == 500, r.reason)
	m.state.shared = {}
	m.station_menu.open_for("home")
	await _frames(3)
	_check("the tab is there once it stands", m.station_menu._tabs_here("home").has("Exchange"))
	m.station_menu._on_tab("Exchange")
	for i in 600:
		var shown := m.station_menu.find_children("*", "ExchangePage", true, false)
		if i > 30 and shown.size() == 1 and (shown[0] as ExchangePage).priced() == Exchange.goods(m.state).size() * 2:
			break
		await physics_frame
	var pages := m.station_menu.find_children("*", "ExchangePage", true, false)
	_check("the page is built", pages.size() == 1)
	if pages.size() == 1:
		var page := pages[0] as ExchangePage
		_check("every good has its two prices", page.priced() == Exchange.goods(m.state).size() * 2, "%d" % page.priced())
		var key := page.find_children("*", "Button", true, false).filter(func(b: Button) -> bool: return b.name == "Sell_" + Economy.STEEL)
		_check("a sell button for steel", key.size() == 1 and not (key[0] as Button).disabled)
		if key.size() == 1:
			var had := m.station.amount(Economy.STEEL)
			(key[0] as Button).pressed.emit()
			await _frames(30)
			_check("the button sells the lot", m.station.amount(Economy.STEEL) < had, str(m.station.amount(Economy.STEEL)))
	m.station_menu.close()
	m.queue_free()
	await _frames(3)
