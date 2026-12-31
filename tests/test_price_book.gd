extends SceneTree
## PriceBook and MarketReport (docs/plan-sandbox-2.md, step 1): what the player knows about prices elsewhere, the best run
## from here, and the report that brings the prices in. Pure state, no scene.
## Run: godot --audio-driver Dummy --headless --fixed-fps 60 --path . --script tests/test_price_book.gd

const OWNER := "local"

var _failed := 0


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	Tuning.g().econ_enabled = true
	_report()
	_book()
	_estimate()
	_search()
	_off()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


## A new game an hour in: goods have moved and shelves differ.
func _state(seed_value := 1) -> GameState:
	var st := GameState.new_game(seed_value)
	var tick := Tuning.g().sim_tick_s
	while st.world_time + tick <= 3600.0:
		st.world_time += tick
		st.sim.advance(st.world_time, {"home_defence": SimBench.home_defence(5, false), "home_external": false, "player_system": -1,
				"rep": {}, "pirate_level": 0})
		st.sim.econ_tick({"now": st.world_time + 0.5 * tick, "home_offers": {}})
	return st


func _report() -> void:
	var st := _state()
	var view := EconView.new(st)
	var rep := MarketReport.new(st, view, OWNER)
	_check("report: a new game knows no prices", st.price_seen.is_empty())
	var per_call := 0
	for _i in 200:
		var before := st.price_seen.size()
		rep.tick()
		per_call = maxi(per_call, st.price_seen.size() - before)
		if rep.reports > 0:
			break
	var covered := MarketReport.covered(st, Tuning.g().market_report_gates)
	_check("report: prices came in, one station a call", rep.reports == 1 and st.price_seen.size() >= 3 and per_call == 1,
			"%d reports, %d stations, %d at once" % [rep.reports, st.price_seen.size(), per_call])
	var outside := ""
	for sid: String in st.price_seen:
		if not covered.has(Trade.system_of(sid)):
			outside += sid + " "
	_check("report: only stations within two gates", outside == "" and covered.has(st.galaxy.home_id) and covered.size() < st.galaxy.systems.size(), outside)
	var one := st.price_seen.keys()[0] as String
	var t0 := (st.price_seen[one] as Dictionary)["t"] as float
	st.world_time += Tuning.g().market_report_s * 0.9
	for _i in 200:
		rep.tick()
	_check("report: nothing before the time is up", rep.reports == 1 and is_equal_approx((st.price_seen[one] as Dictionary)["t"] as float, t0))
	_check("report: the record ages", is_equal_approx(view.age_of(OWNER, one), Tuning.g().market_report_s * 0.9))
	st.world_time += Tuning.g().market_report_s * 0.2
	for _i in 200:
		rep.tick()
	_check("report: the next one brings new values", rep.reports == 2 and view.age_of(OWNER, one) == 0.0, "%d" % rep.reports)
	# Another system: its surroundings come in at once, not after ten minutes.
	var far := st.galaxy.systems[st.galaxy.systems.size() - 1].id
	var known := st.price_seen.size()
	st.current_system = far
	for _i in 200:
		rep.tick()
	_check("report: a jump widens it at once", rep.reports == 3 and st.price_seen.size() > known, "%d -> %d" % [known, st.price_seen.size()])


func _book() -> void:
	var st := _state()
	var view := EconView.new(st)
	var rep := MarketReport.new(st, view, OWNER)
	for _i in 200:
		rep.tick()
	var home := st.galaxy.home_id
	var gates := PriceBook.reach(st, home)
	_check("book: gates are counted over open lanes", (gates[home] as int) == 0 and gates.size() > 10)
	var sales := PriceBook.best_sales(view, OWNER, Economy.STEEL, home)
	var falling := true
	for i in range(1, sales.size()):
		falling = falling and (sales[i]["price"] as int) <= (sales[i - 1]["price"] as int)
	_check("book: steel sells somewhere, the dearest place first", sales.size() >= 2 and falling and (sales[0]["system_name"] as String) != ""
			and (sales[0]["age_s"] as float) >= 0.0, str(sales.map(func(r: Dictionary) -> int: return r["price"])))
	if not sales.is_empty():
		var rest := PriceBook.best_sales(view, OWNER, Economy.STEEL, home, 5, sales[0]["station"] as String)
		_check("book: a station can be left out", rest.all(func(r: Dictionary) -> bool: return r["station"] != sales[0]["station"]))
	var buys := PriceBook.best_buys(view, OWNER, Economy.STEEL, home)
	_check("book: buying offers only what is on the shelf", buys.all(func(r: Dictionary) -> bool: return (r["stock"] as float) >= 1.0))
	# The estimate of a load follows the market's own curve.
	var worst := 0.0
	for r in sales:
		var entry := Trade.entry_of(st, r["station"] as String)
		var info := st.galaxy.get_system(r["system"] as int)
		var real := Market.batch_total(st, entry, info, Economy.STEEL, 80.0, false)
		var guess := PriceBook.sale_total(r["unit"] as float, r["stock"] as float, 80.0, r["target"] as float, r["kind"] as int)
		worst = maxf(worst, absf(float(guess) - real) / maxf(real, 1.0))
	_check("book: a load of 80 is estimated within 25 %", worst <= 0.25, "%.2f" % worst)
	_check("book: a bigger load earns less per unit", PriceBook.sale_total(100, 50.0, 200.0, 100.0, Market.SHELF_PLAIN) < 4 * PriceBook.sale_total(100, 50.0, 50.0, 100.0, Market.SHELF_PLAIN))
	var runs := PriceBook.runs(view, OWNER, home, 450.0, 5000)
	print("best runs: ", runs.map(func(r: Dictionary) -> String: return "%s x%d %s -> %s +%d, %d gates" % [r["item"], r["units"], r["buy_system_name"], r["sell_system_name"], r["profit"], r["gates"]]))
	_check("book: there are runs that pay", not runs.is_empty())
	var ok := true
	for i in runs.size():
		var r := runs[i]
		ok = ok and (r["cost"] as int) <= 5000 and (r["units"] as float) <= 450.0 and (r["profit"] as int) == (r["revenue"] as int) - (r["cost"] as int) \
				and r["buy_system"] != r["sell_system"] and (i == 0 or (r["per_min"] as float) <= (runs[i - 1]["per_min"] as float))
	_check("book: every run fits hold and purse, the best first", ok)
	# The best run is real: buying and selling at the market's own prices earns about what the list promises.
	if not runs.is_empty():
		var r := runs[0]
		var cost := Market.batch_total(st, Trade.entry_of(st, r["buy_station"] as String), st.galaxy.get_system(r["buy_system"] as int), r["item"] as String, r["units"] as float, true)
		var back := Market.batch_total(st, Trade.entry_of(st, r["sell_station"] as String), st.galaxy.get_system(r["sell_system"] as int), r["item"] as String, r["units"] as float, false)
		_check("book: the promised profit is real", back - cost > 0.6 * float(r["profit"] as int), "%d promised, %d real" % [r["profit"], roundi(back - cost)])
	_check("book: no purse or no hold, no run", PriceBook.runs(view, OWNER, home, 0.0, 5000).is_empty() and PriceBook.runs(view, OWNER, home, 100.0, 0).is_empty())


## What a run promises is what the market pays for it at the same stock: the shown profit of the listed runs against
## `Market.batch_total` for the purchase and the sale, over several games and purses.
func _estimate() -> void:
	var off := PackedFloat64Array()
	var worst_line := ""
	var worst := 0.0
	for seed_value: int in [1, 2, 3, 4]:
		var st := _reported(seed_value)
		var view := EconView.new(st)
		for purse: int in [500, 5000, 50000]:
			for r in PriceBook.runs(view, OWNER, st.current_system, 450.0, purse):
				var item := r["item"] as String
				var units := r["units"] as float
				var cost := ceili(Market.batch_total(st, Trade.entry_of(st, r["buy_station"] as String),
						st.galaxy.get_system(r["buy_system"] as int), item, units, true))
				var back := floori(Market.batch_total(st, Trade.entry_of(st, r["sell_station"] as String),
						st.galaxy.get_system(r["sell_system"] as int), item, units, false))
				var d := absf(float((r["profit"] as int) - (back - cost))) / maxf(absf(float(back - cost)), 1.0)
				off.append(d)
				if d >= worst:
					worst = d
					worst_line = "seed %d purse %d %s x%d: %d promised, %d real" % [seed_value, purse, item, units, r["profit"], back - cost]
	off.sort()
	var median := off[off.size() / 2] if not off.is_empty() else 1.0
	print("estimate: %d runs, off by median %.1f %%, worst %.1f %% (%s)" % [off.size(), median * 100.0, worst * 100.0, worst_line])
	_check("estimate: enough runs to judge", off.size() >= 24, "%d" % off.size())
	_check("estimate: median within 5 %", median <= 0.05, "%.3f" % median)
	_check("estimate: worst within 15 %", worst <= 0.15, "%.3f %s" % [worst, worst_line])


## A new game an hour in with the first market report read.
func _reported(seed_value: int) -> GameState:
	var st := _state(seed_value)
	var rep := MarketReport.new(st, EconView.new(st), OWNER)
	for _i in 400:
		rep.tick()
		if rep.reports > 0:
			break
	return st


## The search behind `runs` leaves out nothing that pays (against every pair worked out without pruning), and in small
## steps it answers the same.
func _search() -> void:
	var st := _reported(2)
	var view := EconView.new(st)
	var from := st.current_system
	for purse: int in [500, 50000]:
		var want := _every_pair(view, from, 450.0, purse, 6)
		var got := PriceBook.runs(view, OWNER, from, 450.0, purse)
		_check("search: purse %d, the same runs as every pair worked out" % purse, not got.is_empty() and str(got) == str(want),
				"\n%s\n%s" % [got, want])
		var search := PriceBook.RunSearch.new(view, OWNER, from, 450.0, purse)
		var steps := 1
		while not search.step(100):
			steps += 1
		_check("search: purse %d, in small steps the same" % purse, steps > 3 and str(search.results()) == str(got), "%d steps" % steps)
	var feed := PriceBook.RunFeed.new()
	_check("feed: nothing before a search", not feed.ready and feed.wants("here", "a"))
	feed.ask("here", "a", PriceBook.RunSearch.new(view, OWNER, from, 450.0, 500))
	while not feed.step(100):
		pass
	var first := feed.rows.duplicate()
	_check("feed: the answer of runs", feed.ready and str(first) == str(PriceBook.runs(view, OWNER, from, 450.0, 500)) and not feed.wants("here", "a"))
	feed.ask("here", "b", PriceBook.RunSearch.new(view, OWNER, from, 450.0, 50000))
	_check("feed: the last answer stays while the next is searched", feed.busy() and feed.ready and str(feed.rows) == str(first))
	feed.ask("here", "c", PriceBook.RunSearch.new(view, OWNER, from, 450.0, 500))
	while not feed.step(100):
		pass
	_check("feed: a running search ends before the next one begins", feed.busy()
			and str(feed.rows) == str(PriceBook.runs(view, OWNER, from, 450.0, 50000)))
	while not feed.step(100):
		pass
	_check("feed: then the newest one", not feed.busy() and str(feed.rows) == str(first))
	feed.ask("there", "d", PriceBook.RunSearch.new(view, OWNER, from, 450.0, 500))
	_check("feed: another place drops the answer", feed.busy() and not feed.ready and feed.rows.is_empty())


## `PriceBook.runs` the plain way: every good, purchase and sale.
func _every_pair(view: EconView, from: int, room: float, credits: int, limit: int) -> Array[Dictionary]:
	var known := PriceBook.stations(view, OWNER)
	var here := PriceBook.reach(view.state, from)
	var best := {}
	var legs := {}
	for item: String in Economy.ITEMS:
		var sales := PriceBook._offers(known, item, "sell", here, "")
		for b in PriceBook._offers(known, item, "buy", here, ""):
			var bs := b["system"] as int
			if (b["gates"] as int) < 0:
				continue
			if not legs.has(bs):
				legs[bs] = PriceBook.reach(view.state, bs)
			var order := []
			for s in sales:
				var hop := (legs[bs] as Dictionary).get(s["system"], -1) as int
				if s["system"] == bs or (s["gates"] as int) < 0 or hop < 0:
					continue
				order.append([s, (b["gates"] as int) + hop])
			for pair: Array in order:
				var s := pair[0] as Dictionary
				var r := PriceBook._run(item, b, s, pair[1] as int, room, credits)
				if r.is_empty():
					continue
				var key := "%s|%d" % [item, s["system"]]
				if not best.has(key) or (r["per_min"] as float) > ((best[key] as Dictionary)["per_min"] as float):
					best[key] = r
	var out: Array[Dictionary] = []
	for k: String in best:
		out.append(best[k] as Dictionary)
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if (a["per_min"] as float) != (b["per_min"] as float):
			return (a["per_min"] as float) > (b["per_min"] as float)
		return "%s%s" % [a["item"], a["sell_station"]] < "%s%s" % [b["item"], b["sell_station"]])
	return out.slice(0, limit)


func _off() -> void:
	Tuning.g().econ_enabled = false
	var st := GameState.new_game(1)
	var view := EconView.new(st)
	var rep := MarketReport.new(st, view, OWNER)
	for _i in 50:
		rep.tick()
	_check("off: no report, no runs", rep.reports == 0 and st.price_seen.is_empty() and PriceBook.runs(view, OWNER, st.galaxy.home_id, 100.0, 5000).is_empty())
	Tuning.g().econ_enabled = true
