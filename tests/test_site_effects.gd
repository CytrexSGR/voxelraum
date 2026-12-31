extends "res://tests/test_captain_haul.gd"
## What the factions' finished sites do for their partner, that none of it pumps money, the pirates on a running site,
## captains who deliver to one and what may not be placed in one (docs/plan-sandbox-8-sites.md, lane T4).
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_site_effects.gd

const STEEL := Economy.STEEL


func _run() -> void:
	_scratch = OS.get_environment("XDG_DATA_HOME").path_join("site_effects_saves")
	DirAccess.make_dir_recursive_absolute(_scratch)
	Tuning.g().econ_enabled = true
	var risk := Tuning.g().econ_risk_base
	var pace := Settings.raid_pace
	Settings.raid_pace = "often"
	for part: Callable in [_foundry, _no_pump, _dockyard, _bastion, _habitat, _supply_site, _haul_site, _placing,
			_raid_won, _raid_lost, _raid_new_game, _raid_paces, _raid_saved]:
		if OS.get_environment("SE_ONLY") == "" or OS.get_environment("SE_ONLY").split(",").has(part.get_method()):
			await part.call()
	Tuning.g().econ_risk_base = risk
	Settings.raid_pace = pace
	await MpBoot.free_main(_m)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- the world -------------------------------------------------------------------------------

func _await(done: Callable) -> void:
	var t0 := Time.get_ticks_msec()
	while not done.call() and Time.get_ticks_msec() - t0 < 30000:
		await physics_frame
	await _frames(2)


func _fresh() -> GameState:
	await _world()
	FactionSites.list(_m.state)
	return _m.state


## A finished site of `kind` in `system` of which he is partner (or is not, with `share` 0).
func _partner(kind: String, system: int, share := 0.5) -> void:
	var done := _m.state.sites["done"] as Array
	done.append({"system": system, "kind": kind, "faction": "cranefolk", "slot": 0, "life": 90 + done.size(),
			"pos": [0.0, 0.0, -2600.0], "yaw": 0.0, "t": floori(_m.state.world_time), "his": 100000.0 * share,
			"worth": 100000.0})


func _unpartner() -> void:
	(_m.state.sites["done"] as Array).clear()


## [system, entry, item] of every foundry good a station of `system` sells.
func _shelves(system: int) -> Array:
	var out := []
	var st := _m.state
	for entry in SystemContent.describe(st.galaxy.get_system(system), st.galaxy).stations:
		var trades := Market.trades(entry, st)
		for item in FactionSites.FOUNDRY_GOODS:
			if trades.has(item) and Market.stock(st, entry, item) >= 20.0:
				out.append([entry, item])
	return out


## The first system within three gates that sells a foundry good.
func _shop() -> int:
	var st := _m.state
	var near := PriceBook.reach(st, st.galaxy.home_id, 3)
	for sys: int in near:
		if sys != st.galaxy.home_id and not _shelves(sys).is_empty():
			return sys
	_ok("setup: a shop", false)
	return -1


func _buy(entry: Dictionary, item: String, units: float) -> int:
	var st := _m.state
	var info := st.galaxy.get_system(Trade.system_of(entry["id"] as String))
	var cost := ceili(Market.batch_total(st, entry, info, item, units, true))
	Market.apply(st, entry, item, -units)
	st.credits -= cost
	return cost


func _sell(entry: Dictionary, item: String, units: float) -> int:
	var st := _m.state
	var info := st.galaxy.get_system(Trade.system_of(entry["id"] as String))
	var got := floori(Market.batch_total(st, entry, info, item, units, false))
	Market.apply(st, entry, item, units)
	st.credits += got
	return got


# --- the effects -------------------------------------------------------------------------------

func _foundry() -> void:
	var st := await _fresh()
	var sys := _shop()
	var row := _shelves(sys)[0] as Array
	var entry := row[0] as Dictionary
	var item := row[1] as String
	var info := st.galaxy.get_system(sys)
	var buy := Market.buy_price(st, entry, info, item)
	var lot := Market.batch_total(st, entry, info, item, 20.0, true)
	var other := Market.buy_price(st, entry, info, Economy.ELECTRONICS)
	var before := _plain(st.market)
	_partner("foundry", sys, 0.1)
	_ok("foundry: nothing below a fifth share", Market.buy_price(st, entry, info, item) == buy)
	_unpartner()
	_partner("foundry", sys)
	var now := Market.buy_price(st, entry, info, item)
	_ok("foundry: 12 % off the price", absf(now - buy * 0.88) <= 1.0, "%d %d %s" % [now, buy, item])
	_ok("foundry: and off the lot", absf(Market.batch_total(st, entry, info, item, 20.0, true) - lot * 0.88) < 0.5)
	_ok("foundry: other goods as before", Market.buy_price(st, entry, info, Economy.ELECTRONICS) == other)
	_ok("foundry: the shelves are untouched", _plain(st.market) == before)
	var view := EconView.new(st)
	view.report("local", entry["id"] as String)
	var book := JSON.stringify(st.price_seen)
	_ok("foundry: the price book sees what he pays", book.contains(str(now)), book.left(200))
	_unpartner()
	_ok("foundry: off again", Market.buy_price(st, entry, info, item) == buy)


func _no_pump() -> void:
	var st := await _fresh()
	var sys := _shop()
	_partner("foundry", sys)
	# Buy and sell in the system, between any two of its stations.
	var worst := -INF
	for from: Array in _shelves(sys):
		for entry in SystemContent.describe(st.galaxy.get_system(sys), st.galaxy).stations:
			var item := from[1] as String
			if not Market.trades(entry, st).has(item):
				continue
			st.market = {}
			var had := st.credits
			_buy(from[0] as Dictionary, item, 10.0)
			_sell(entry, item, 10.0)
			worst = maxf(worst, float(st.credits - had))
	print("circle in the foundry system, best of all pairs: %d Cr" % worst)
	_ok("pump: buying and selling in the system gains nothing", worst <= 0.0, str(worst))
	# To the exchange and to a house.
	st.market = {}
	st.exchange = {}
	var row := _shelves(sys)[0] as Array
	var entry := row[0] as Dictionary
	var item := row[1] as String
	var paid := float(_buy(entry, item, 20.0)) / 20.0
	_ok("pump: the exchange and the houses bid under what he paid", Exchange.sale_cap(st, item) <= paid / Exchange.MARGIN + 0.01,
			"%f %f" % [Exchange.sale_cap(st, item), paid])
	var house := Houses._caps(st, item, {}).y
	_ok("pump: a house pays no more than he did", house <= floori(paid), "%d %f" % [house, paid])
	_stock(_m.station, item, 20.0)
	st.works.append({"id": "w1", "kind": "exchange", "system": st.galaxy.home_id, "pos": [0.0, 1600.0, 0.0], "yaw": 0.0,
			"stage": GreatWorks.STAGES, "goods": {}, "weld": 0, "t": 0, "to": "", "done": 0})
	var out := {}
	var why := Exchange.trade(st, _m.station, "sell", item, 20.0, -1, out)
	var got := out.get("cr", 0) as int
	print("circle over the exchange, 20 %s: paid %.0f Cr, got %d Cr" % [item, paid * 20.0, got])
	_ok("pump: the exchange gives less than he paid", why == "" and got < paid * 20.0, "%s %d" % [why, got])
	# At a site in the same system: no more than the site's markup, with the foundry's discount, on its limited bill.
	for kind: String in FactionSites.CORE_GOODS:
		var most := 0.0
		var paid_out := 0.0
		for ring in FactionSites.WORTH.size():
			for slot in FactionSites.SLOTS:
				var gain := 0.0
				var pays := 0.0
				for stage in FactionSites.STAGES:
					var bill := FactionSites.bill(st.galaxy.seed, kind, ring, slot, 0, stage)
					for want: String in bill:
						var off := FactionSites.FOUNDRY_OFF if FactionSites.FOUNDRY_GOODS.has(want) else 0.0
						var units := bill[want] as float
						pays += units * (Economy.BASE_PRICE[want] as float) * FactionSites.PAY
						gain += units * (Economy.BASE_PRICE[want] as float) * (FactionSites.PAY - (1.0 - off))
				if gain > most:
					most = gain
					paid_out = pays
		print("site %s, all bought at base in a foundry system, PAY %.1f: at most +%.0f Cr on %.0f Cr" % [kind, FactionSites.PAY, most, paid_out])
		_ok("pump: a %s takes a limited bill" % kind, most > 0.0 and most < paid_out)


func _dockyard() -> void:
	var st := await _fresh()
	var entry := {}
	var sys := -1
	for s: int in PriceBook.reach(st, st.galaxy.home_id, 6):
		for e in SystemContent.describe(st.galaxy.get_system(s), st.galaxy).stations:
			if entry.is_empty() and HullMarket.open(e) and Trade.refusal(st, e) == "":
				entry = e
				sys = s
	for i in 3000:
		if HullMarket.pending(st, entry) == 0 and not HullMarket.offers(st, entry).is_empty():
			break
		HullMarket.offers(st, entry)
		await physics_frame
	var before := HullMarket.offers(st, entry)
	_partner("dockyard", sys)
	var after := HullMarket.offers(st, entry)
	var ok := not before.is_empty() and after.size() == before.size()
	for i in mini(before.size(), after.size()):
		ok = ok and absf((after[i]["price"] as int) - (before[i]["price"] as int) * 0.9) <= 1.0
	_ok("dockyard: hulls 10 % off", ok, "%s %s" % [before.map(func(o: Dictionary) -> int: return o["price"]),
			after.map(func(o: Dictionary) -> int: return o["price"])])
	var p := _m.player
	var cell := -1
	for i in p.design.cells.size():
		if p.design.cells[i] != 0 and i != p.anchor and Blocks.HP[p.design.cells[i]] > 1.0:
			cell = i
	p.grid.hp[cell] -= 5.0
	_m.sites.tick()
	_ok("dockyard: away from it the repair costs", ShipRepair.quote(p)["credits"] > 0)
	var home := st.current_system
	_unpartner()
	_partner("dockyard", home)
	_m.sites.tick()
	var had := st.credits
	_ok("dockyard: repair free there", ShipRepair.quote(p)["credits"] == 0 and ShipRepair.apply(st, p) and st.credits == had,
			str(ShipRepair.quote(p)))
	var ship := _crew()
	var c := _c(ship)
	var listed := Hangar.find(st, c["ship"] as int)
	var r := SaveGame.restore_snapshot(listed["snap"] as Dictionary)
	var g := r["grid"] as VoxelGrid
	for i in g.cells.size():
		if g.cells[i] != 0 and Blocks.HP[g.cells[i]] > 1.0:
			g.hp[i] -= 5.0
			break
	(listed["snap"] as Dictionary)["grid"] = GridCodec.encode(g)
	(listed["sheet"] as Dictionary)["hp_share"] = 0.9
	had = st.credits
	_ok("dockyard: a captain's repair there is free", CaptainRuns._repaired(Captains._ctx(st), c, listed, st.world_time)
			and st.credits == had)


func _bastion() -> void:
	var st := await _fresh()
	var sys := -1
	var patrols := 0
	for s: int in PriceBook.reach(st, st.galaxy.home_id, 4):
		var p := SystemContent.describe(st.galaxy.get_system(s), st.galaxy).pirates
		var n := (p.get("patrols", 0) as int) * maxi(p.get("patrol_size", 1) as int, 1) + (p.get("gate_ambush", 0) as int)
		if s != st.galaxy.home_id and n > 0 and sys < 0 and FactionSites.at(st, s).is_empty():
			sys = s
			patrols = n
	Tuning.g().econ_risk_base = 0.3
	var sheet := {"power": 1.0, "class": "freighter"}
	var c := {"skill": 1}
	var risk := CaptainRisk.chance(st, c, sheet, sys)
	await _go(sys)
	var random := func() -> int:
		var space := _m.system as SystemSpace
		return space.pirates_by_role("patrol").size() + space.pirates_by_role("ambush").size()
	_ok("bastion: without it pirates are about", random.call() > 0, "%d of %d" % [random.call(), patrols])
	_ok("bastion: and no guards", _m.sites.fights.guards().is_empty())
	await _go(st.galaxy.home_id)
	_partner("bastion", sys)
	_ok("bastion: a captain is not attacked there", CaptainRisk.chance(st, c, sheet, sys) == 0.0, "%f before" % risk)
	await _go(sys)
	await _await(func() -> bool: return _m.sites.fights.guards().size() == 2)
	_ok("bastion: no random pirates", random.call() == 0, str(random.call()))
	_ok("bastion: two guards of the faction by him", _m.sites.fights.guards().size() == 2
			and _m.sites.fights.guards()[0].faction_id == "cranefolk"
			and not Teams.hostile(_m.sites.fights.guards()[0].team, _m.player.team))
	await _go(st.galaxy.home_id)
	_ok("bastion: they stay behind", _m.sites.fights.guards().is_empty())
	Tuning.g().econ_risk_base = 0.0


func _habitat() -> void:
	var st := await _fresh()
	var id := _crew()
	var c := _c(id)
	var full := Captains.wage(c, st)
	c["hired"] = _sys
	_partner("habitat", _sys)
	_ok("habitat: 20 % less wage for who was hired there", Captains.wage(c, st) == roundi(full * 0.8), "%d %d" % [full, Captains.wage(c, st)])
	c["hired"] = st.galaxy.home_id
	_ok("habitat: others as before", Captains.wage(c, st) == full)
	_ok("habitat: one captain more", Captains.crew_max(st) == Captains.CREW_MAX + 1)
	_partner("habitat", st.galaxy.home_id)
	_ok("habitat: once, not for each", Captains.crew_max(st) == Captains.CREW_MAX + 1)
	_unpartner()
	_ok("habitat: off again", Captains.crew_max(st) == Captains.CREW_MAX and Captains.wage(c, st) == full)


# --- captains -----------------------------------------------------------------------------------

## The running site of slot 1, moved to the outpost's system, and its place id.
func _site_here() -> String:
	var st := _m.state
	var site := FactionSites.list(st)[1]
	var rec := (st.sites["slots"] as Dictionary)["1"] as Dictionary
	rec["system"] = _sys
	rec["pos"] = [0.0, 0.0, -2600.0]
	return FactionSites.PLACE + (site["id"] as String)


func _step(seconds: float) -> void:
	var end := _m.state.world_time + seconds
	while _m.state.world_time < end:
		_m.state.world_time = minf(_m.state.world_time + 5.0, end)
		Captains.tick(_m.state)
		_m.outposts.tick()
		_m.sites.tick()


func _ledger_of(place: String) -> float:
	var rec := FactionSites._running(_m.state, place.substr(1))
	return rec.get("his", 0.0) as float


func _supply_site() -> void:
	var st := await _fresh()
	var place := _site_here()
	var id := _crew()
	var why := Captains.order(st, id, {"kind": "supply", "item": "needs", "place": place})
	_ok("supply to a site is taken as an order", why == "", why)
	_ok("its place reads as the site", CaptainRuns.sys_of(st, place) == _sys and CaptainRuns.place(st, place).contains(" "),
			CaptainRuns.place(st, place))
	var good := FactionSites.wanted(st, FactionSites.list(st)[1]).keys()[0] as String
	var pays := FactionSites.price(good)
	_ok("he buys nothing for more than the site pays", CaptainRuns._too_dear(place, good, ceili(pays) + 1)
			and not CaptainRuns._too_dear(place, good, floori(pays)) and not CaptainRuns._too_dear("w0", good, 1000000))
	for i in 600:
		_step(30.0)
		if _ledger_of(place) > 0.0:
			break
	_ok("he buys and delivers", _ledger_of(place) > 0.0, str(_c(id)["wait"]))
	_step(600.0)
	var text := ""
	for line: Dictionary in _c(id)["log"] as Array:
		text += (line.get("text", "") as String) + "\n"
	_ok("the report says what the run brought", text.contains("paid"), text)
	# Finished: the order ends with a report.
	var rec := FactionSites._running(st, place.substr(1))
	rec["stage"] = FactionSites.STAGES - 1
	rec["weld"] = 1
	rec["since"] = floori(st.world_time)
	for i in 600:
		_step(30.0)
		if (_c(id)["order"] as Dictionary).is_empty():
			break
	text = ""
	for line: Dictionary in _c(id)["log"] as Array:
		text += (line.get("text", "") as String) + "\n"
	_ok("finished: the order is done", (_c(id)["order"] as Dictionary).is_empty() and text.contains("is finished"), text)


func _haul_site() -> void:
	var st := await _fresh()
	var place := _site_here()
	var id := _crew()
	for item: String in FactionSites.wanted(st, FactionSites.list(st)[1]):
		_stock(_m.station, item, 400.0)
	var why := Captains.order(st, id, {"kind": "haul", "item": "needs", "from": "home", "to": place, "above": 0.0})
	_ok("haul to a site is taken as an order", why == "", why)
	var had := st.credits
	for i in 600:
		_step(30.0)
		if _ledger_of(place) > 0.0:
			break
	_ok("he hauls from home and the site pays", _ledger_of(place) > 0.0 and st.credits > had, str(_c(id)["wait"]))
	var rec := FactionSites._running(st, place.substr(1))
	(st.sites["slots"] as Dictionary)["1"] = FactionSites._empty((rec["life"] as int) + 1, floori(st.world_time) + 100000)
	for i in 600:
		_step(30.0)
		if (_c(id)["order"] as Dictionary).is_empty():
			break
	_ok("gone: the order ends", (_c(id)["order"] as Dictionary).is_empty(), str(_c(id)["wait"]))


func _placing() -> void:
	var st := await _fresh()
	var site := FactionSites.list(st)[0]
	var pos := site["pos"] as Vector3
	var sys := site["system"] as int
	_ok("in the way at the site, not away from it", FactionSites.in_the_way(st, sys, pos, 50.0)
			and not FactionSites.in_the_way(st, sys, pos + Vector3(0, 900, 0), 50.0))
	var why := _m.outposts.found_refusal(sys, pos, Blueprints.station())
	_ok("no outpost in a building site", why == "A building site is in the way", why)
	# A great work is marked from his own dock: the site is moved home for it.
	var rec := (st.sites["slots"] as Dictionary)["0"] as Dictionary
	rec["system"] = st.galaxy.home_id
	rec["pos"] = [0.0, 0.0, -2600.0]
	why = _m.works.place_refusal("yard", st.galaxy.home_id, Vector3(0.0, 0.0, -2600.0), "")
	_ok("no great work in a building site", why == "A building site is in the way", why)


# --- the pirates on a site -----------------------------------------------------------------------

func _go(sys: int) -> void:
	if _m.state.current_system == sys:
		return
	_m.jump._begin(sys, true, 0.05)
	for i in 3000:
		await physics_frame
		if _m.jump.state == JumpController.State.IDLE and _m.state.current_system == sys:
			break
	_m.player.global_position = Vector3(0.0, 0.0, 3000.0)
	await _frames(3)


func _rec0() -> Dictionary:
	return (_m.state.sites["slots"] as Dictionary)["0"] as Dictionary


## In the system of slot 0, five hours into its stage, with the raid announced.
func _to_raid() -> Dictionary:
	var st := await _fresh()
	st.world_time += 6.0 * 3600.0
	FactionSites.list(st)
	var site := FactionSites.list(st)[0]
	_rec0()["stage"] = 0
	_rec0()["weld"] = 0
	_rec0()["since"] = floori(st.world_time) - 5 * 3600
	await _go(site["system"] as int)
	_m.player.hp_lost = 0.0
	await _frames(70)
	return site


func _raid_up() -> void:
	_m.sites.fights.warn_left = 0.01
	await _await(func() -> bool: return not _m.sites.fights.raiders().is_empty())
	await _frames(3)


func _raid_won() -> void:
	if true:
		var site := await _to_raid()
		var st := _m.state
		var f := _m.sites.fights
		_ok("raid: announced first", f.warn_left > 0.0 and f.raiders().is_empty(), str(f.warn_left))
		await _frames(70)
		var said := "\n".join(_m.hud.warning_lines())
		_ok("raid: the warning names the place and how far", said.contains("Attack on %s in " % FactionSites.title(site))
				and (said.ends_with(" km") or said.ends_with(" m")), said)
		await _raid_up()
		var ring := st.galaxy.get_system(site["system"] as int).ring
		var n := f.raiders().size()
		_ok("raid: a group by ring comes", n == clampi(1 + ring, CaptainLive.ATTACK_MIN, CaptainLive.ATTACK_MAX), "%d ring %d" % [n, ring])
		_ok("raid: two guards of the faction", f.guards().size() == 2)
		var had := st.credits
		var rep := st.rep(site["faction"] as String)
		var since := _rec0()["since"] as int
		for s in f.raiders():
			_kill(s)
		await _frames(10)
		_ok("raid won: 800 Cr a ring", st.credits - had >= 800 * ring, "%d ring %d" % [st.credits - had, ring])
		_ok("raid won: standing", st.rep(site["faction"] as String) == mini(rep + 2, GameState.REP_MAX), "%d %d" % [rep, st.rep(site["faction"] as String)])
		_ok("raid won: no time lost", (_rec0()["since"] as int) == since and (_rec0()["raid"] as int) == 1)
		print("raid won, ring %d: %d pirates, +%d Cr" % [ring, n, st.credits - had])
		await _frames(120)
		_ok("raid: once a stage", f.warn_left <= 0.0 and f.raiders().is_empty())
		_rec0()["stage"] = 1
		await _frames(120)
		_ok("raid: again in the next stage", f.warn_left > 0.0, str(f.warn_left))


func _kill(s: Ship) -> void:
	s.alive = false
	s.died.emit()
	s.queue_free()


func _raid_lost() -> void:
	var site := await _to_raid()
	await _raid_up()
	var since := _rec0()["since"] as int
	var had := _m.state.credits
	await _go(_m.state.galaxy.home_id)
	await _frames(5)
	_ok("raid: he goes, two hours are lost", (_rec0()["since"] as int) == since + 7200 and _m.state.credits == had,
			"%d" % ((_rec0()["since"] as int) - since))
	_ok("raid: and it is over", _m.sites.fights.raiders().is_empty() and (_rec0()["raid"] as int) == 1)
	# Three minutes by the site with nobody at them.
	site = await _to_raid()
	await _raid_up()
	since = _rec0()["since"] as int
	var f := _m.sites.fights
	for s in f.raiders():
		s.global_position = (site["pos"] as Vector3) + Vector3(420.0, 0.0, 0.0)
		s.reset_physics_interpolation()
	f.calm_s = SiteFights.HOLD_S - 0.1
	await _frames(20)
	_ok("raid: three minutes undisturbed cost two hours", (_rec0()["since"] as int) == since + 7200
			and (_rec0()["raid"] as int) == 1, "%d" % ((_rec0()["since"] as int) - since))
	await _await(func() -> bool: return f.raiders().is_empty())
	_ok("raid: they draw off", f.raiders().is_empty())
	print("raid lost: stage loses %d s" % ((_rec0()["since"] as int) - since))


## A new game that has not sold or upgraded yet gets no site fight either (`FirstGrace`).
func _raid_new_game() -> void:
	var st := await _fresh()
	st.counters[FirstGrace.KEY] = 1
	st.world_time += 6.0 * 3600.0
	var site := FactionSites.list(st)[0]
	_rec0()["stage"] = 0
	_rec0()["weld"] = 0
	_rec0()["since"] = floori(st.world_time) - 5 * 3600
	await _go(site["system"] as int)
	await _frames(120)
	_ok("raid: none in the first quarter hour of a new game", _m.sites.fights.warn_left <= 0.0 and (_rec0()["raid"] as int) == 0)
	st.play_time = FirstGrace.SECONDS
	await _frames(120)
	_ok("raid: announced once that is over", _m.sites.fights.warn_left > 0.0)


func _raid_paces() -> void:
	for pace: String in ["off", "call"]:
		Settings.raid_pace = pace
		await _to_raid()
		await _frames(120)
		_ok("raid pace %s: none come" % pace, _m.sites.fights.warn_left <= 0.0 and _m.sites.fights.raiders().is_empty()
				and (_rec0()["raid"] as int) == 0)
	Settings.raid_pace = "often"


func _raid_saved() -> void:
	var site := await _to_raid()
	await _raid_up()
	var since := _rec0()["since"] as int
	_ok("raid: marked while it runs", (_rec0()["raid"] as int) == -1, str(_rec0()["raid"]))
	await _save_and_load()
	await _frames(90)
	var f := _m.sites.fights
	_ok("raid: after loading it is announced again, nothing lost", _m.state.current_system == site["system"]
			and f.warn_left > 0.0 and (_rec0()["since"] as int) == since and (_rec0()["raid"] as int) == -1,
			"%f %d %d" % [f.warn_left, (_rec0()["since"] as int) - since, _rec0()["raid"]])
