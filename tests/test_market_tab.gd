extends SceneTree
## The Market tab of the station menu (docs/plan-sandbox-2.md, step 1) with the Trade tab's "Best elsewhere" column and
## the header's two holds.
## Run: godot --audio-driver Dummy --headless --fixed-fps 60 --path . --script tests/test_market_tab.gd

const OWNER := "local"

var _failed := 0
var _holder: Node3D


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	Tuning.g().econ_enabled = true
	Tuning.g().unlimited_hold = false
	_run()


func _run() -> void:
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.async_meshing = false
	VoxelBody.debris_parent = _holder
	await physics_frame
	_tabs()
	await _home_tab()
	await _trade_tab()
	await _one_size()
	await _arrives_with_goods()
	await _run_target()
	await _off()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _frames(n: int) -> void:
	for _i in n:
		await process_frame


## A new game an hour in: goods have moved and shelves differ.
func _state() -> GameState:
	var st := GameState.new_game(1)
	var tick := Tuning.g().sim_tick_s
	while st.world_time + tick <= 3600.0:
		st.world_time += tick
		st.sim.advance(st.world_time, {"home_defence": SimBench.home_defence(5, false), "home_external": false, "player_system": -1,
				"rep": {}, "pirate_level": 0})
		st.sim.econ_tick({"now": st.world_time + 0.5 * tick, "home_offers": {}})
	st.credits = 100000
	return st


func _report(st: GameState) -> void:
	var rep := MarketReport.new(st, EconView.new(st), OWNER)
	for _i in 300:
		if rep.tick():
			return


func _ship() -> Ship:
	var ship := Ship.new()
	_holder.add_child(ship)
	ship.setup_ship(Blueprints.player(), 0)
	return ship


func _station() -> Station:
	var g := VoxelGrid.new(8, 8, 8)
	g.set_at(0, 0, 0, Blocks.S_HULL)
	var home := Station.new()
	_holder.add_child(home)
	home.setup_station({"grid": g, "voxel_size": 1.0})
	home.storage.clear()
	return home


func _menu(st: GameState, ship: Ship, home: Station) -> StationMenu:
	var menu := StationMenu.new()
	root.add_child(menu)
	menu.state = st
	menu.ship = ship
	menu.home = home
	return menu


func _text(n: Node) -> String:
	var out := ""
	if n is Label:
		out = (n as Label).text + " "
	elif n is Button:
		out = (n as Button).text + " "
	for c in n.get_children():
		out += _text(c)
	return out


## Waits until the Market tab has searched its runs.
func _searched(menu: StationMenu) -> void:
	var feed := menu._market_memory.get("runs") as PriceBook.RunFeed
	for _i in 600:
		if feed == null or not feed.busy():
			break
		await process_frame
	await process_frame


## Every trading station reports its prices.
func _report_all(st: GameState) -> void:
	var view := EconView.new(st)
	for sys in st.galaxy.systems.size():
		for e in SystemContent.describe(st.galaxy.get_system(sys), st.galaxy).stations:
			if Market.site_of(st, e) != null:
				view.report(OWNER, e["id"] as String)


func _rows(menu: StationMenu, prefix: String) -> Array[Node]:
	var out: Array[Node] = []
	for c in menu._body.find_children("%s*" % prefix, "HBoxContainer", true, false):
		out.append(c)
	return out


func _press(row: Node, text: String) -> bool:
	for c in row.get_children():
		if c is Button and (c as Button).text == text:
			(c as Button).pressed.emit()
			return true
	return false


func _trade_entry(st: GameState) -> Dictionary:
	for e in SystemContent.describe(st.galaxy.get_system(st.current_system), st.galaxy).stations:
		if (e["kind"] as int) == NpcStation.Kind.TRADE_POST:
			return e
	for s in st.galaxy.systems:
		for e in SystemContent.describe(s, st.galaxy).stations:
			if (e["kind"] as int) == NpcStation.Kind.TRADE_POST and Market.site_of(st, e) != null and Trade.refusal(st, e) == "":
				st.current_system = s.id
				return e
	return {}


func _tabs() -> void:
	var home := StationMenu.tabs_for({}, "home")
	_check("tabs: Market right after Cargo at home", home.find("Market") == 1 and home[0] == "Cargo", str(home))
	var st := _state()
	var e := _trade_entry(st)
	var tabs := StationMenu.tabs_for(e, e["id"] as String)
	_check("tabs: Market right after Trade", tabs.find("Market") == tabs.find("Trade") + 1 and tabs[0] == "Trade", str(tabs))
	var yard := StationMenu.tabs_for({"kind": NpcStation.Kind.SHIPYARD, "faction": ""}, "x")
	_check("tabs: a shipyard still opens on Shipyard", yard[0] == "Shipyard" and yard.find("Market") == 2, str(yard))
	var small := StationMenu.tabs_for({"kind": NpcStation.Kind.OUTPOST, "size": 0, "faction": ""}, "x")
	_check("tabs: no Market without a Trade tab", not small.has("Market"), str(small))


func _home_tab() -> void:
	var st := _state()
	var ship := _ship()
	var home := _station()
	home.storage[Economy.STEEL] = 300.0
	home.storage[Economy.PARTS] = 40.0
	var menu := _menu(st, ship, home)
	await _frames(2)
	menu.open_for("home")
	menu._on_tab("Market")
	_check("home: no prices before the first report", _text(menu._body).contains(MarketTab.NO_PRICES), _text(menu._body))
	_report(st)
	menu._on_tab("Market")
	await _searched(menu)
	var rows := _rows(menu, "Sell_")
	var text := _text(menu._body)
	_check("home: a row per stored good", rows.size() == 2, text)
	_check("home: the source line", text.contains(MarketTab.SOURCE))
	_check("home: the runs are listed or said to be none", not _rows(menu, "Run_").is_empty() or text.contains(MarketTab.NO_RUN), text)
	_check("header: both holds with their caps", menu._header.text.contains("Hold 0 / %d   Ore 0 / %d" % [roundi(ship.cargo_cap), roundi(ship.ore_cap)]), menu._header.text)
	var steel := menu._body.find_child("Sell_%s" % Economy.STEEL, true, false)
	var want := 0
	for s in PriceBook.best_sales(EconView.new(st), OWNER, Economy.STEEL, st.current_system, 99):
		if (s["gates"] as int) >= 0:
			want = s["system"]
			break
	st.route_target = -1
	var room := ship.goods_room()
	_check("home: Load + route", steel != null and _press(steel, "Load + route"))
	var loaded := minf(300.0, floorf(room))
	_check("home: the load is aboard", is_equal_approx(ship.hold_units(Economy.STEEL), loaded) and is_equal_approx(home.amount(Economy.STEEL), 300.0 - loaded),
			"%f %f" % [ship.hold_units(Economy.STEEL), home.amount(Economy.STEEL)])
	_check("home: the route leads to the best place", st.route_target == (-1 if want == st.current_system else want), "%d %d" % [st.route_target, want])
	_check("home: the menu says what it did", menu._msg.begins_with("Loaded %d Steel" % roundi(loaded)), menu._msg)
	# A run's button sets the route to the buying place.
	var runs := PriceBook.runs(EconView.new(st), OWNER, st.current_system, ship.goods_room(), st.credits)
	if not runs.is_empty():
		var row := menu._body.find_child("Run_0", true, false)
		st.route_target = -1
		_check("run: Route", row != null and _press(row, "Route"))
		var buy := runs[0]["buy_system"] as int
		var sell := runs[0]["sell_system"] as int
		var to := sell if buy == st.current_system and ship.hold_units(runs[0]["item"] as String) >= 1.0 else buy
		_check("run: the route is set", st.route_target == (-1 if to == st.current_system else to), "%d %d" % [st.route_target, to])
	# With every price known the search takes several frames; the tab fills when it is done.
	_report_all(st)
	menu._refresh()
	var waiting := _text(menu._body)
	await _searched(menu)
	var all := PriceBook.runs(EconView.new(st), OWNER, st.current_system, ship.goods_room(), st.credits)
	var listed := _rows(menu, "Run_")
	_check("all prices: the old runs or a wait line first", waiting.contains(MarketTab.LOOKING) or waiting.contains("Profit") or waiting.contains(MarketTab.NO_RUN), waiting)
	_check("all prices: the tab lists the runs", listed.size() == all.size() and not all.is_empty()
			and _text(listed[0]).contains("%d Cr, %d/min" % [all[0]["profit"], roundi(all[0]["per_min"] as float)]), _text(menu._body))
	menu._refresh()
	_check("all prices: a rebuild shows them at once", _rows(menu, "Run_").size() == all.size() and not _text(menu._body).contains(MarketTab.LOOKING))
	ship.cargo_cap = Tuning.UNLIMITED
	menu._refresh()
	_check("header: the plain count while unlimited", menu._header.text.ends_with("Hold %d" % roundi(ship.cargo_used())), menu._header.text)
	menu.close()
	menu.queue_free()


func _trade_tab() -> void:
	var st := _state()
	var e := _trade_entry(st)
	var sid := e["id"] as String
	_report(st)
	var ship := _ship()
	var menu := _menu(st, ship, null)
	await _frames(2)
	menu.open_for(sid)
	var view := EconView.new(st)
	view.dock(OWNER, sid)
	var item := ""
	var best: Dictionary = {}
	for it in Market.trades(e, st):
		var offers := PriceBook.best_sales(view, OWNER, it, st.current_system, 99, sid)
		for o in offers:
			if (o["gates"] as int) >= 0:
				item = it
				best = o
				break
		if item != "":
			break
	var row := menu._body.find_child("Row_%s" % item, true, false)
	_check("trade: Best elsewhere column", _text(menu._body).contains("Best elsewhere") and row != null and row.has_node("Elsewhere"), item)
	if row != null and row.has_node("Elsewhere"):
		var cell := row.get_node("Elsewhere") as Label
		_check("trade: price, system and gates", cell.text.begins_with("%d  %s" % [best["price"], best["system_name"]]) and (cell.text.contains("gate") or cell.text.contains("this system")), cell.text)
		var known := MarketTab.best_known(view, OWNER, st.current_system, sid).get(item, {}) as Dictionary
		_check("best_known agrees with PriceBook.best_sales", (known.get("price", -1) as int) == (best["price"] as int) and (known.get("gates", -1) as int) == (best["gates"] as int), str(known))
		var here := Market.buy_price(st, e, st.galaxy.get_system(st.current_system), item)
		var good := float(best["price"] as int) > 1.1 * float(here)
		_check("trade: green only above a tenth over the buy price", cell.modulate == (StationMenu.COL_GOOD if good else StationMenu.COL_DIM))
		_check("trade: Sell is white without goods", (row.get_node("Sell") as Label).modulate == Color(1, 1, 1))
		# With the item aboard and no better place known, selling here is green.
		ship.put_goods(item, 5.0)
		var seen := st.price_seen.duplicate(true)
		for k: String in st.price_seen:
			if k != sid:
				for r_v: Variant in (st.price_seen[k] as Dictionary)["rows"] as Array:
					(r_v as Dictionary)["sell"] = 0
		menu._refresh()
		var again := menu._body.find_child("Row_%s" % item, true, false)
		_check("trade: Sell is green where it is best", (again.get_node("Sell") as Label).modulate == StationMenu.COL_GOOD)
		st.price_seen = seen
	menu._on_tab("Market")
	_check("npc: runs without the stock list", _text(menu._body).contains("Best runs from here") and not _text(menu._body).contains("Your stock sells best at"))
	menu.close()
	menu.queue_free()


func _off() -> void:
	Tuning.g().econ_enabled = false
	_check("off: no Market tab", not StationMenu.tabs_for({}, "home").has("Market"))
	var st := GameState.new_game(1)
	var menu := _menu(st, _ship(), _station())
	await _frames(2)
	menu.open_for("home")
	menu._tab = "Market"
	menu._refresh()
	_check("off: the tab does not crash and says it has no prices", _text(menu._body).contains(MarketTab.NO_PRICES))
	menu.close()
	menu.queue_free()
	Tuning.g().econ_enabled = true


## The first outpost that trades, with the player's state moved to its system.
func _outpost_entry(st: GameState) -> Dictionary:
	for s in st.galaxy.systems:
		for e in SystemContent.describe(s, st.galaxy).stations:
			if (e["kind"] as int) == NpcStation.Kind.OUTPOST and StationMenu.tabs_for(e, e["id"] as String).has("Trade") \
					and Trade.refusal(st, e) == "":
				st.current_system = s.id
				return e
	return {}


func _one_size() -> void:
	var st := _state()
	_report_all(st)
	var ship := _ship()
	var home := _station()
	var menu := _menu(st, ship, home)
	await _frames(2)
	var view := menu.size
	var want := Vector2(clampf(view.x - 80.0, StationMenu.W, StationMenu.SHIPS_W), clampf(view.y - 80.0, StationMenu.H, StationMenu.SHIPS_H))
	var e := _outpost_entry(st)
	var seen := {}
	for station: String in ["home", e["id"] as String]:
		menu.open_for(station)
		for tab: String in menu._tabs_here(station):
			menu._on_tab(tab)
			await _frames(3)
			seen["%s %s" % [station, tab]] = [menu._panel.size, menu._panel.position]
		menu.close()
	var places := {}
	for k: String in seen:
		places[str(seen[k])] = k
	_check("size: one size and one upper edge for every tab, at home and at an outpost", places.size() == 1
			and ((seen.values()[0] as Array)[0] as Vector2) == want and seen.size() > 8, "%s want %s" % [places, want])
	menu.queue_free()


func _arrives_with_goods() -> void:
	var st := _state()
	var e := _outpost_entry(st)
	var sid := e["id"] as String
	var ship := _ship()
	var menu := _menu(st, ship, null)
	await _frames(2)
	menu.open_for(sid)
	_check("outpost: with empty holds it opens on Missions", menu._tab == "Missions", menu._tab)
	menu.close()
	ship.put_goods(Economy.STEEL, 100.0)
	menu.open_for(sid)
	await _frames(2)
	_check("outpost: with goods it buys it opens on Trade", menu._tab == "Trade", menu._tab)
	var row := menu._body.find_child("Row_%s" % Economy.STEEL, true, false)
	var other := menu._body.find_child("Row_%s" % Economy.PARTS, true, false)
	var buttons: Array[String] = []
	if row != null:
		for c in row.get_children():
			if c is Button:
				buttons.append((c as Button).text)
	_check("outpost: Sell all beside -all", buttons.find("Sell all") >= 0 and absi(buttons.find("Sell all") - buttons.find("-all")) == 1, str(buttons))
	_check("outpost: no Sell all without the good", other != null and not _text(other).contains("Sell all"), _text(menu._body))
	_check("outpost: Sell all sells it", row != null and _press(row, "Sell all") and ship.hold_units(Economy.STEEL) == 0.0,
			str(ship.hold_units(Economy.STEEL)))
	menu.close()
	ship.put_goods(Economy.STEEL, 100.0)
	st.missions.append({"id": 901, "kind": "deliver", "station": sid, "item": Economy.STEEL, "units": 50.0, "progress": 0.0,
			"title": "Bring Steel", "system": st.current_system, "reward": 100, "faction": e["faction"], "until": st.world_time + 9999.0})
	menu.open_for(sid)
	_check("outpost: goods a job here asks for keep it on Missions", menu._tab == "Missions", menu._tab)
	menu.close()
	menu.queue_free()


func _run_target() -> void:
	var st := _state()
	_report(st)
	var ship := _ship()
	var home := _station()
	home.storage[Economy.STEEL] = 300.0
	var menu := _menu(st, ship, home)
	await _frames(2)
	menu.open_for("home")
	menu._on_tab("Market")
	await _searched(menu)
	var row := menu._body.find_child("Sell_%s" % Economy.STEEL, true, false)
	var best := MarketTab.best_known(EconView.new(st), OWNER, st.current_system).get(Economy.STEEL, {}) as Dictionary
	_check("run: no target before", Trade.run_target(st, ship) == "" and row != null and _press(row, "Load + route"))
	var sid := Trade.run_target(st, ship)
	_check("run: the loaded run has a target, the station the row names", sid != ""
			and (Trade.entry_of(st, sid).get("id", "") as String) == sid and Trade.system_of(sid) == (best["system"] as int)
			and Trade.station_title(st, Trade.entry_of(st, sid)) == (best["title"] as String), "%s %s" % [sid, best])
	var again := GameState.from_dict(st.to_dict())
	_check("run: it is saved", Trade.run_target(again, ship) == sid, str(again.trade_run))
	if sid != "":
		var e := Trade.entry_of(st, sid)
		var info := st.galaxy.get_system(Trade.system_of(sid))
		st.current_system = info.id
		Trade.sell(st, ship, e, info, Economy.STEEL, 10.0)
		_check("run: a part sold, the target stays", Trade.run_target(st, ship) == sid, str(st.trade_run))
		Trade.sell(st, ship, e, info, Economy.STEEL, ship.hold_units(Economy.STEEL))
		_check("run: all sold, the target is gone", Trade.run_target(st, ship) == "" and st.trade_run.is_empty(), str(st.trade_run))
	# A run bought on the way: first the shop, then the seller.
	Trade.set_run(st, Economy.PARTS, "s2_0", "s3_0")
	var before := Trade.run_target(st, ship)
	ship.put_goods(Economy.PARTS, 5.0)
	_check("run: the shop first, the seller once it is aboard", before == "s3_0" and Trade.run_target(st, ship) == "s2_0",
			"%s %s" % [before, Trade.run_target(st, ship)])
	menu.close()
	menu.queue_free()
