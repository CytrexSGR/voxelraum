extends "res://tests/test_captain_haul.gd"
## Captains and the great works (docs/plan-sandbox-6-works.md): a haul whose "to" is a work and a supply whose "place" is
## one, both with the item "needs"; welding, finishing and taking down; a long absence against small steps with three
## captains, an outpost that produces and a work; and a ledger over 300 runs with pirates on the way.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_captain_works.gd

const STEEL := Economy.STEEL
const ALLOY := Economy.ALLOY
const TITANIUM := Economy.TITANIUM


func _run() -> void:
	_scratch = OS.get_environment("XDG_DATA_HOME").path_join("captain_works_saves")
	DirAccess.make_dir_recursive_absolute(_scratch)
	Tuning.g().econ_enabled = true
	var risk := Tuning.g().econ_risk_base
	Tuning.g().econ_risk_base = 0.0
	var t0 := Time.get_ticks_msec()
	for part: Callable in [_orders_w, _haul_work, _source_lacks, _welding, _finished, _supply_work, _gone_work, _recalled,
			_others_bring, _quotes_w, _page_w, _live_w, _long_absence, _ledger_runs]:
		if _wanted(part.get_method()):
			await part.call()
			print("     %s at %d s" % [part.get_method(), (Time.get_ticks_msec() - t0) / 1000])
	Tuning.g().econ_risk_base = risk
	await MpBoot.free_main(_m)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


## CW_ONLY=_haul_work runs one part.
func _wanted(part: String) -> bool:
	var only := OS.get_environment("CW_ONLY")
	return only == "" or only.split(",").has(part)


# --- the world -------------------------------------------------------------------------------

## A work record as `GreatWorks.place` writes it, without the rules of the spot.
func _work(kind: String, sys := -1, stage := 0) -> String:
	var st := _m.state
	var system := st.galaxy.home_id if sys < 0 else sys
	var near: Vector3 = _m.station.com_world() if sys < 0 else Vector3.ZERO  # the outpost is not in the scene
	st.work_seq += 1
	var id := "w%d" % st.work_seq
	st.works.append({"id": id, "kind": kind, "system": system, "pos": GridCodec.vec_out(near + Vector3(0.0, 1600.0, 0.0)),
			"yaw": 0.0, "stage": stage, "goods": {}, "weld": 0, "t": floori(st.world_time), "to": "", "done": 0})
	return id


func _w(id: String) -> Dictionary:
	return GreatWorks.record(_m.state, id)


func _needs(from: String, to: String, above := 0.0) -> Dictionary:
	return _haul("needs", from, to, above)


func _supply(work: String) -> Dictionary:
	return {"kind": "supply", "item": "needs", "place": work}


func _game_step(seconds: float, step := 5.0) -> void:
	var end := _m.state.world_time + seconds
	while _m.state.world_time < end:
		_m.state.world_time = minf(_m.state.world_time + step, end)
		Captains.tick(_m.state)
		_m.outposts.tick()
		_m.works.tick()


func _await_that(done: Callable, limit := 14400.0) -> bool:
	var end := _m.state.world_time + limit
	while not done.call() and _m.state.world_time < end:
		_game_step(5.0)
	return done.call()


func _stations() -> Array[Station]:
	var out: Array[Station] = [_m.station]
	for rec in _m.state.outposts:
		out.append(_m.outposts.body(rec["id"] as String))
	return out


## Units of `item` in storage, in holds and standing in works.
func _owned(item: String) -> float:
	var sum := 0.0
	for st in _stations():
		sum += st.amount(item)
	for e in _m.state.hangar:
		if e["state"] != Hangar.LOST:
			sum += CaptainRuns.aboard(e, item)
	for w in _m.state.works:
		sum += GreatWorks.standing(w).get(item, 0.0) as float
	return sum


func _stock_yard(st: Station, units: float) -> void:
	for item: String in [STEEL, ALLOY, TITANIUM]:
		_stock(st, item, units)


func _waits_with(id: int, words: String) -> bool:
	return (_c(id)["wait"] as String).contains(words)


# --- the order ---------------------------------------------------------------------------------

func _orders_w() -> void:
	await _world()
	var st := _m.state
	var id := _crew()
	var yard := _work("yard")
	var done := _work("exchange", -1, 5)
	var before := _plain(_c(id))
	for bad: Array in [[_needs("home", "w99"), "No such great work"], [_needs("home", done), "finished"],
			[_needs(yard, "home"), "No such outpost"], [_needs("home", _a), "Pick a good"],
			[_haul(STEEL, "home", yard, 0.0), "what it needs"], [_needs("o9_99", yard), "No such outpost"],
			[_supply("w99"), "No such great work"], [_supply(done), "finished"],
			[{"kind": "supply", "item": STEEL, "until": 100.0, "place": yard}, "what it needs"],
			[{"kind": "supply", "item": "needs", "until": 100.0}, "Pick a good"],
			[{"kind": "surplus", "item": STEEL, "above": 100.0, "place": yard}, "No such outpost"]]:
		var why := Captains.order(st, id, bad[0] as Dictionary)
		_ok("refused: %s" % JSON.stringify(bad[0]), why.contains(bad[1] as String), why)
	_ok("a refusal changes nothing", _plain(_c(id)) == before)

	var res := CrewCommands.run("captain_order", {"captain": id, "kind": "haul", "item": "needs", "from": "home", "to": yard}, _m, "")
	_ok("haul to a work by command", res.ok, res.reason)
	_ok("the order as kept", _plain(_c(id)["order"]) == _plain(_needs("home", yard)), _plain(_c(id)["order"]))
	_ok("the order's way ends at the work", CaptainRuns.sys_of(st, yard) == st.galaxy.home_id
			and CaptainRuns.place(st, yard) == "Ring yard", CaptainRuns.place(st, yard))
	_ok("a haul brings to a work", Captains.drop_of(_c(id)["order"] as Dictionary) == "home")
	_ok("an outpost is not a work", not CaptainRuns.is_work(_a) and not CaptainRuns.is_work("home")
			and not CaptainRuns.is_work("s1_0") and CaptainRuns.is_work("w12"))
	res = CrewCommands.run("captain_order", {"captain": id, "kind": "supply", "item": "needs", "place": yard}, _m, "")
	_ok("supply to a work by command", res.ok, res.reason)
	_ok("its order keeps the work", _plain(_c(id)["order"]) == _plain(_supply(yard)), _plain(_c(id)["order"]))


# --- haul to a work ------------------------------------------------------------------------------

func _haul_work() -> void:
	await _world()
	var id := _crew()
	var yard := _work("yard")
	var bill := GreatWorks.bill("yard", 0)
	_stock_yard(_m.station, 6000.0)
	_give(id, _needs("home", yard))
	_game_step(5.0)
	var e := _ship_of(id)
	var run := _c(id)["run"] as Dictionary
	_ok("he loads what the stage lacks", not run.is_empty() and run.get("work", "") == yard, _plain(run))
	var held := 0.0
	var mixed := 0
	for item: String in bill:
		var n := CaptainRuns.aboard(e, item)
		held += n * Ship.unit_volume(item)
		mixed += 1 if n > 0.0 else 0
		_ok("no more than it lacks of %s" % item, n <= (bill[item] as float) + 0.001, "%f of %f" % [n, bill[item]])
	_ok("the hold is used", held >= (e["sheet"] as Dictionary)["goods_cap"] - 0.001 or mixed == 3, "%f" % held)
	var cap := (e["sheet"] as Dictionary)["goods_cap"] as float
	_ok("the greatest lack first", CaptainRuns.aboard(e, STEEL) >= minf(bill[STEEL] as float, floorf(cap / Ship.unit_volume(STEEL))) - 0.001,
			"%f cap %f" % [CaptainRuns.aboard(e, STEEL), cap])
	_ok("nothing lost on loading", _owned(STEEL) == 6000.0 and _owned(ALLOY) == 6000.0 and _owned(TITANIUM) == 6000.0)
	var rows := Captains.in_system(_m.state, _m.state.galaxy.home_id)
	_ok("the card says where to", rows.size() == 1 and (rows[0]["text"] as String).begins_with("to Ring yard with ")
			and rows[0]["station"] == yard, str(rows))

	_ok("the stage is welded", _await_that(func() -> bool: return (_w(yard)["weld"] as int) > 0), "%s %s" % [_plain(_w(yard)), _c(id)["wait"]])
	_ok("delivered and counted", _owned(STEEL) == 6000.0 and _owned(ALLOY) == 6000.0 and _owned(TITANIUM) == 6000.0,
			"%f %f %f" % [_owned(STEEL), _owned(ALLOY), _owned(TITANIUM)])
	_ok("the storage gave exactly the bill", _m.station.amount(STEEL) == 6000.0 - (bill[STEEL] as float)
			- CaptainRuns.aboard(_ship_of(id), STEEL), "%f %f" % [_m.station.amount(STEEL), CaptainRuns.aboard(_ship_of(id), STEEL)])
	_ok("a line for the run", _await_that(func() -> bool: return _log_has(id, "to Ring yard"), 3600.0), str(_c(id)["log"]))
	_ok("he waits while it is welded", _await_that(func() -> bool: return _waits_with(id, "welded"), 3600.0), _c(id)["wait"] as String)
	_ok("several goods in one hold", _await_that(func() -> bool:
			return ((_c(id)["run"] as Dictionary).get("what", "") as String).contains(" and ")),
			"%s %s" % [_plain(_c(id)["run"]), _c(id)["wait"]])
	_ok("then stage two is filled", _await_that(func() -> bool: return (_w(yard)["stage"] as int) >= 2),
			"%s %s %s" % [_plain(_w(yard)), _c(id)["wait"], _phase(id)])
	_ok("all accounted for", _owned(STEEL) == 6000.0 and _owned(ALLOY) == 6000.0 and _owned(TITANIUM) == 6000.0)


# --- what the source has not ----------------------------------------------------------------------

func _source_lacks() -> void:
	await _world()
	var id := _crew()
	var yard := _work("yard")
	_give(id, _needs("home", yard))
	_game_step(10.0)
	_ok("nothing there: waits, the goods by name", _waits_with(id, "Steel") and _waits_with(id, "Alloy")
			and _waits_with(id, "Titanium") and _phase(id) == "", "%s / %s" % [_c(id)["wait"], _phase(id)])
	# Only one of the goods, but all of what is lacking of it: worth the way.
	_stock(_m.station, TITANIUM, 1000.0)
	_ok("the one good it has goes", _await_that(func() -> bool:
			return (_w(yard)["goods"] as Dictionary).get(TITANIUM, 0.0) == GreatWorks.bill("yard", 0)[TITANIUM], 3600.0),
			"%s %s" % [_plain(_w(yard)), _c(id)["wait"]])
	_game_step(1200.0)
	_ok("then he names what is still lacking", _waits_with(id, "Steel") and _waits_with(id, "Alloy")
			and not _waits_with(id, "Titanium"), _c(id)["wait"] as String)
	_stock(_m.station, STEEL, 2000.0)
	_stock(_m.station, ALLOY, 200.0)
	_give(id, _needs("home", yard, 1500.0))
	_game_step(3600.0)
	_ok("keeps Y at the source", _m.station.amount(STEEL) == 1500.0 and _m.station.amount(ALLOY) == 200.0,
			"%f %f" % [_m.station.amount(STEEL), _m.station.amount(ALLOY)])


# --- welding ---------------------------------------------------------------------------------------

func _welding() -> void:
	await _world()
	var id := _crew()
	var yard := _work("yard")
	_stock_yard(_m.station, 6000.0)
	_give(id, _needs("home", yard))
	_game_step(5.0)
	_ok("on the way", _phase(id) == "deliver/fly", _phase(id))
	# The player fills the stage while he flies.
	for item: String in GreatWorks.bill("yard", 0):
		_m.works.supply_from_ship(yard, item, 1.0e6)
	var given := GreatWorks.bill("yard", 0)
	for item: String in given:
		_m.station.storage[item] = _m.station.amount(item) - (given[item] as float)
	_ok("setup: welding", (_w(yard)["weld"] as int) == GreatWorks.WELD_S)
	_ok("he waits at the source or on the way for stage two", _await_that(func() -> bool:
			return (_w(yard)["stage"] as int) == 1 and not (_w(yard)["goods"] as Dictionary).is_empty()),
			"%s %s %s" % [_plain(_w(yard)), _c(id)["wait"], _phase(id)])
	_ok("nothing lost over the wait", _owned(STEEL) == 6000.0 and _owned(ALLOY) == 6000.0 and _owned(TITANIUM) == 6000.0,
			"%f %f %f" % [_owned(STEEL), _owned(ALLOY), _owned(TITANIUM)])


# --- finished ----------------------------------------------------------------------------------------

func _finished() -> void:
	await _world()
	var id := _crew()
	var yard := _work("yard", -1, 4)
	_stock_yard(_m.station, 9000.0)
	_give(id, _needs("home", yard))
	_ok("the work is finished", _await_that(func() -> bool: return (_w(yard)["stage"] as int) == 5),
			"%s %s" % [_plain(_w(yard)), _c(id)["wait"]])
	_game_step(3600.0)
	_ok("the order ends with a report", (_c(id)["order"] as Dictionary).is_empty() and _log_has(id, "Ring yard is finished"),
			"%s %s" % [_c(id)["order"], _c(id)["log"]])
	_ok("he is home and free", Captains.is_idle(_c(id)) and _c(id)["at"] == "home" and _ship_of(id)["state"] == Hangar.HERE
			and _ship_of(id)["station"] == "home", "%s %s" % [_c(id)["at"], _ship_of(id)["station"]])
	_ok("all accounted for", is_equal_approx(_owned(STEEL), 9000.0 + _standing_before("yard", 4, STEEL)),
			"%f" % _owned(STEEL))


func _standing_before(kind: String, stages: int, item: String) -> float:
	var sum := 0.0
	for k in stages:
		sum += GreatWorks.bill(kind, k).get(item, 0.0) as float
	return sum


# --- supply to a work ------------------------------------------------------------------------------

func _supply_work() -> void:
	await _world()
	var st := _m.state
	var id := _crew()
	var yard := _work("yard")
	var credits := st.credits
	_give(id, _supply(yard))
	_ok("he buys and brings it", _await_that(func() -> bool: return not (_w(yard)["goods"] as Dictionary).is_empty()),
			"%s %s" % [_c(id)["wait"], _phase(id)])
	_ok("he paid", st.credits < credits, "%d %d" % [st.credits, credits])
	_ok("nothing from the storage", _m.station.amount(STEEL) == 0.0 and _m.station.amount(TITANIUM) == 0.0)
	_ok("a line with the goods", _await_that(func() -> bool: return _log_has(id, "to Ring yard"), 3600.0), str(_c(id)["log"]))
	for item: String in GreatWorks.bill("yard", 0):
		_ok("never more than the bill of %s" % item, _owned(item) <= (GreatWorks.bill("yard", _w(yard)["stage"] as int)[item] as float)
				+ _standing_before("yard", _w(yard)["stage"] as int, item) + 0.001, "%f" % _owned(item))


# --- taken down ------------------------------------------------------------------------------------

func _gone_work() -> void:
	for phase: String in ["deliver/fly", "deliver/dock", "load/fly", "unload/fly"]:
		await _world()
		var id := _crew()
		var yard := _work("yard", -1, 0)
		var from := _a if phase == "load/fly" else "home"
		_stock_yard(_a_body() if from == _a else _m.station, 3000.0)
		# A wide lane: a delivery leaves something aboard for the way back.
		if phase == "unload/fly":
			_stock(_m.station, STEEL, 3000.0)
		_give(id, _needs(from, yard))
		if phase == "unload/fly":
			_ok("setup: on the way", _until(id, "deliver/fly"), _phase(id))
			for item: String in GreatWorks.bill("yard", 0):
				var short := 100.0 if item == STEEL else 0.0
				var put := (GreatWorks.bill("yard", 0)[item] as float) - short
				_m.works.supply_from_ship(yard, item, put)
				_m.station.storage[item] = _m.station.amount(item) - put
		if not _until(id, phase):
			_ok("%s: reached" % phase, false, "%s %s" % [_phase(id), _c(id)["wait"]])
			continue
		var total := [_owned(STEEL), _owned(ALLOY), _owned(TITANIUM)]
		var why := _m.works.take_down(yard)
		_ok("%s: taken down" % phase, why == "", why)
		_game_step(5.0, 1.0)
		if phase != "unload/fly":
			_ok("%s: the order stops with a line" % phase, (_c(id)["order"] as Dictionary).is_empty()
					and _log_has(id, "great work is gone"), "%s %s" % [_c(id)["order"], _c(id)["log"]])
		var at := _print_world()
		await _save_and_load()
		_ok("%s: the same after a load" % phase, _print_world() == at, "\n%s\n%s" % [at, _print_world()])
		_game_step(3600.0)
		var e := _ship_of(id)
		_ok("%s: the ship is home" % phase, _c(id)["at"] == "home" and e["station"] == "home" and e["state"] == Hangar.HERE
				and Captains.is_idle(_c(id)), "%s %s %s %s" % [_c(id)["at"], e["station"], e["state"], _phase(id)])
		_ok("%s: nothing lost or doubled" % phase, [_owned(STEEL), _owned(ALLOY), _owned(TITANIUM)] == total
				and CaptainRuns.aboard(e, STEEL) == 0.0, "%s %s aboard %f" % [total,
				[_owned(STEEL), _owned(ALLOY), _owned(TITANIUM)], CaptainRuns.aboard(e, STEEL)])


# --- called back -------------------------------------------------------------------------------------

func _recalled() -> void:
	await _world()
	var id := _crew()
	var yard := _work("yard")
	_stock_yard(_m.station, 3000.0)
	_give(id, _needs("home", yard))
	_ok("setup: on the way", _until(id, "deliver/fly"), _phase(id))
	var why := Captains.recall(_m.state, id)
	_game_step(3600.0)
	var e := _ship_of(id)
	_ok("called back: delivers, then home", why == "" and Captains.is_idle(_c(id)) and _c(id)["at"] == "home"
			and e["station"] == "home" and e["state"] == Hangar.HERE and not (_w(yard)["goods"] as Dictionary).is_empty(),
			"%s %s %s" % [why, _c(id)["at"], _phase(id)])
	_ok("nothing lost", _owned(STEEL) == 3000.0 and _owned(ALLOY) == 3000.0 and _owned(TITANIUM) == 3000.0)


# --- two bring the same ----------------------------------------------------------------------------

func _others_bring() -> void:
	await _world()
	var one := _crew()
	var two := _crew()
	var yard := _work("yard")
	_stock_yard(_m.station, 6000.0)
	_give(one, _needs("home", yard))
	_give(two, _needs("home", yard))
	_game_step(5.0)
	var bill := GreatWorks.bill("yard", 0)
	for item: String in bill:
		var n := CaptainRuns.aboard(_ship_of(one), item) + CaptainRuns.aboard(_ship_of(two), item)
		_ok("together no more than the stage takes of %s" % item, n <= (bill[item] as float) + 0.001, "%f of %f" % [n, bill[item]])


# --- the quote -----------------------------------------------------------------------------------------

func _quotes_w() -> void:
	await _world()
	var st := _m.state
	var id := _crew()
	var yard := _work("yard")
	var q := Captains.quote(st, id, _needs("home", yard))
	_ok("quote with nothing there: says so", q["why"] == "" and (q["text"] as String).contains("Steel")
			and (q.get("units", -1) as int) == 0, str(q))
	_stock_yard(_m.station, 6000.0)
	st.world_time += 20.0
	q = Captains.quote(st, id, _needs("home", yard))
	_ok("haul: goods an hour, wages, the time of the stage", q["why"] == "" and (q.get("units", 0) as int) > 0
			and (q["per_hour"] as int) < 0 and (q.get("worth", 0) as int) > 0 and (q["text"] as String).contains("stage 1 takes"), str(q))
	var takes := 0.0
	for units: float in GreatWorks.missing(_w(yard)).values():
		takes += units
	var found := RegEx.create_from_string("(\\d+) min with welding").search(q["text"] as String)
	var minutes := 0 if found == null else found.get_string(1).to_int()
	_ok("the goods an hour count the welding", minutes > 10 and absf((q["units"] as int) * minutes / 60.0 - takes) < takes * 0.06,
			"%s an hour, %d min, %.0f units" % [q["units"], minutes, takes])
	_ok("quoting moves nothing", _m.station.amount(STEEL) == 6000.0 and (_w(yard)["goods"] as Dictionary).is_empty()
			and _phase(id) == "")
	_stock(_m.station, STEEL, 100.0)
	st.world_time += 20.0
	q = Captains.quote(st, id, _needs("home", yard))
	_ok("too little at the source: the trips are for what is there, not for the stage",
			(q["text"] as String).contains("not all Steel is at home") and (q["text"] as String).contains("What is there takes")
			and not (q["text"] as String).contains("welding"), str(q))
	_stock(_m.station, STEEL, 6000.0)
	st.world_time += 20.0
	q = Captains.quote(st, id, _supply(yard))
	var wage := st.price(Captains.wage(_c(id)))
	_ok("supply: what it costs with the goods", q["why"] == "" and (q.get("units", 0) as int) > 0
			and (q["per_hour"] as int) < -wage and (q["text"] as String).contains("stage 1 takes"), "%s wage %d" % [q, wage])


# --- the page of the works -------------------------------------------------------------------------

func _page_w() -> void:
	await _world()
	var one := _crew()
	var two := _crew()
	var idle := _crew()
	var yard := _work("yard")
	_stock_yard(_m.station, 3000.0)
	_give(one, _needs("home", yard))
	_give(two, _supply(yard))
	var names := PackedStringArray([_c(one)["name"] as String, _c(two)["name"] as String])
	var who := WorksPage.delivering(_m.state, yard)
	_ok("who delivers: both orders, not the idle one", who.size() == 2 and who[0].begins_with(names[0]) and who[1].begins_with(names[1]), str(who))
	_m.station_menu.open_for("home")
	_m.station_menu._on_tab(StationMenu.WORKS_TAB)
	for _i in 5:
		await process_frame
	var page := _m.station_menu.find_children("*", "WorksPage", true, false)[0] as WorksPage
	var text := ""
	for l: Label in page.find_children("*", "Label", true, false):
		text += l.text + "\n"
	_ok("the card says who delivers", text.contains("Delivering: %s" % names[0]) and text.contains(names[1]), text)
	var send := page.find_child("Send_%s" % yard, true, false) as Button
	_ok("the card offers to send a captain", send != null and send.text == "Send a captain")
	if send != null:
		send.pressed.emit()
		for _i in 5:
			await process_frame
		var to := _m.station_menu.find_child("Pick_haul_to", true, false) as OptionButton
		_ok("the captains page opens with the order to the work", to != null and to.selected >= 0 and to.get_item_metadata(to.selected) == yard)
		var chosen := _m.station_menu.find_child("Captain_%d" % idle, true, false) as Button
		_ok("a captain without an order is chosen", chosen != null and chosen.button_pressed)
		var give := _m.station_menu.find_child("Give", true, false) as Button
		_ok("and the order can be given", give != null and not give.disabled)
		if give != null:
			give.pressed.emit()
			_ok("given: a haul of what it needs", _plain(_c(idle)["order"]) == _plain(_needs("home", yard)), _plain(_c(idle)["order"]))
	_m.station_menu.close()


# --- his ship in flight ------------------------------------------------------------------------------

## The closest the middle of `s` comes to anything solid of `site`, in metres.
func _clear_of(site: WorkSite, s: Ship) -> float:
	var best := INF
	var p := s.centre_world()
	for shape: CollisionShape3D in site.find_children("*", "CollisionShape3D", true, false):
		var box := shape.shape as BoxShape3D
		if box != null:
			var b := shape.global_transform * AABB(-box.size * 0.5, box.size)
			best = minf(best, p.distance_to(p.clamp(b.position, b.end)))
	return best


## Frames of the game with his ship in it, until `done`: the closest it came to the work on the way.
func _fly_until(site: WorkSite, id: int, done: Callable, limit_s := 240.0) -> float:
	var clear := INF
	for i in int(limit_s * 60.0):
		await physics_frame
		_m.state.world_time += 1.0 / 60.0
		if i % 15 == 0:
			Captains.tick(_m.state)
			_m.works.tick()
		var s := _m.crew.ship_of(id)
		if s != null and i % 6 == 0:
			clear = minf(clear, _clear_of(site, s))
		if done.call():
			break
	return clear


func _live_w() -> void:
	await _world()
	var id := _crew()
	var yard := _work("yard", -1, 3)
	_stock_yard(_m.station, 6000.0)
	_give(id, _needs("home", yard))
	var site: WorkSite = null
	for _i in 3000:
		await process_frame
		site = _m.works.site(yard)
		if site != null and site.settled(_m.works.cells_of(_w(yard))):
			break
	_ok("the yard stands", site != null and site.shown_cells() > 0)
	var there := func() -> bool: return (_c(id)["leg"] as Dictionary).get("to", "") == yard
	var clear := await _fly_until(site, id, there)
	# The stage is being welded when he arrives: he waits at the work.
	_w(yard).merge({"weld": GreatWorks.WELD_S, "t": floori(_m.state.world_time)}, true)
	var lies := func() -> bool:
		var s := _m.crew.ship_of(id)
		return s != null and (_c(id)["leg"] as Dictionary).is_empty() and _c(id)["at"] == yard and s.speed() < 3.0
	clear = minf(clear, await _fly_until(site, id, lies))
	var ship := _m.crew.ship_of(id)
	_ok("his ship lies at the work", ship != null and lies.call(), str(_c(id)["at"]))
	if ship == null:
		return
	var from_middle := ship.global_position.distance_to(site.global_position)
	var half := ship.built_m * 0.5   # it is gone once it is home
	var label := _m.crew.label_of(ship)
	print("MEASURE captain at the yard: %.0f m from its middle (radius %.0f), closest %.0f m to its hull, %s" % [from_middle,
			site.radius(), clear, label])
	_ok("he unloads there", label.get("doing", "") == "unloading at the Ring yard", str(label))
	_ok("beside it, not inside", from_middle <= site.radius() + 60.0 and clear > half, "%.0f %.0f" % [from_middle, clear])
	_w(yard).merge({"weld": 0}, true)
	var home := func() -> bool: return _c(id)["at"] == "home" or (_c(id)["run"] as Dictionary).get("given", 0.0) as float > 0.0 \
			and (_c(id)["leg"] as Dictionary).is_empty()
	_w(yard)["goods"] = {}
	clear = await _fly_until(site, id, home, 120.0)
	_ok("and leaves without flying through it", clear > half, "%.0f" % clear)


# --- a long absence --------------------------------------------------------------------------------

## Three captains on two works; the outpost's refinery makes the steel one of them hauls, and a stage is being welded when
## the player leaves.
func _absence_setup() -> void:
	await _world(2, true)
	var post := _a_body()
	post.factory_off.clear()
	post.refresh_counts(true)
	var yard := _work("yard")
	var exchange := _work("exchange")
	for item: String in GreatWorks.bill("exchange", 0):
		_m.works.supply_from_ship(exchange, item, 1.0e6)
	var one := _crew()
	var two := _crew()
	var three := _crew()
	_stock(post, STEEL, 300.0)
	_stock(_m.station, ALLOY, 700.0)
	_stock(_m.station, TITANIUM, 1200.0)
	_stock(_m.station, STEEL, 2500.0)
	_stock(_m.station, Economy.PARTS, 900.0)
	_stock(_m.station, Economy.ELECTRONICS, 500.0)
	_stock(_m.station, Economy.SUPPLIES, 8000.0)
	_give(one, _needs(_a, yard))
	_give(two, _needs("home", exchange))
	_give(three, _supply(yard))


## The world and the works, the welding clock as the time it ends.
func _print_all() -> String:
	var out := _print_world()
	for w in _m.state.works:
		out += " | %s %d %s %d" % [w["id"], w["stage"], _plain(w["goods"]), (w["t"] as int) + (w["weld"] as int)
				if (w["weld"] as int) > 0 else 0]
	return out


func _absence() -> String:
	await _absence_setup()
	_game_step(8.0 * 3600.0, 1.0)
	return _print_all()


func _long_absence() -> void:
	var small: String = await _absence()
	_ok("they built something", (_w("w1")["stage"] as int) >= 1 and (_w("w2")["stage"] as int) >= 2, small)

	await _absence_setup()
	# The worst order: the works' clock and the outposts run ahead of the captains.
	_m.state.world_time += 8.0 * 3600.0
	_m.works.tick()
	_m.outposts.tick()
	Captains.tick(_m.state)
	_m.outposts.tick()
	_m.works.tick()
	var long := _print_all()
	_ok("one long step equals many small ones", small == long, "\n%s\n%s" % [small, long])

	await _absence_setup()
	_m.state.world_time += 8.0 * 3600.0
	Captains.tick(_m.state)
	_m.outposts.tick()
	_m.works.tick()
	long = _print_all()
	_ok("and with the captains first", small == long, "\n%s\n%s" % [small, long])


# --- the ledger ------------------------------------------------------------------------------------

const GOODS: Array[String] = [Economy.STEEL, Economy.ALLOY, Economy.TITANIUM, Economy.PARTS, Economy.ELECTRONICS,
		Economy.SUPPLIES, Economy.CRYSTAL]


func _by_item(per: Callable) -> Dictionary:
	var out := {}
	for item in GOODS:
		out[item] = per.call(item)
	return out


func _holds() -> Dictionary:
	var out := {}
	for c in _m.state.captains:
		var e := _ship_of(c["id"] as int)
		out[c["id"]] = {} if e.is_empty() else _by_item(func(item: String) -> float: return CaptainRuns.aboard(e, item))
	return out


## Places of an order at random: two works may stand at a time of each kind the ledger uses.
func _random_order(rng: RandomNumberGenerator, id: int) -> String:
	var open: Array[String] = []
	for w in _m.state.works:
		if (w["stage"] as int) < GreatWorks.STAGES:
			open.append(w["id"] as String)
	var work := open[rng.randi() % open.size()]
	var pick := rng.randi() % 10
	if pick < 4:
		return Captains.order(_m.state, id, _needs("home", work, float(rng.randi() % 3) * 100.0))
	if pick < 6:
		return Captains.order(_m.state, id, _needs(_a, work))
	if pick < 9:
		return Captains.order(_m.state, id, _supply(work))
	return Captains.recall(_m.state, id)


func _ledger_runs() -> void:
	await _world()
	Tuning.g().econ_risk_base = 0.3
	var st := _m.state
	var rng := RandomNumberGenerator.new()
	rng.seed = 20261231
	_work("yard")
	_work("exchange")
	_work("array", _sys)
	var crew: Array[int] = []
	for k in 3:
		crew.append(_crew())
	var runs := 0
	var bought := 0.0
	var lost := 0.0
	var delivered := 0.0
	var taken_down := 0
	var broken := ""
	var last_runs := {}
	var tick := 0
	while runs < 300 and tick < 60000 and broken == "":
		tick += 1
		if tick % 120 == 1:
			for item in GOODS:
				_stock(_m.station, item, 2500.0 if rng.randf() < 0.8 else 0.0)
				_stock(_a_body(), item, 1200.0 if rng.randf() < 0.6 else 0.0)
			st.credits = 2000000
		for k in crew.size():
			var c := _c(crew[k])
			var e := _ship_of(crew[k])
			if e.is_empty() or e["state"] == Hangar.LOST:
				crew[k] = _crew()
				c = _c(crew[k])
			if Captains.is_idle(c) or rng.randf() < 0.004:
				c["purse"] = 1000000
				_random_order(rng, crew[k])
		# Take a work down now and then; a finished one makes room for a new one.
		if tick % 700 == 0:
			var w: Dictionary = st.works[rng.randi() % st.works.size()]
			var kind := w["kind"] as String
			var sys := -1 if (w["system"] as int) == st.galaxy.home_id else w["system"] as int
			if _m.works.take_down(w["id"] as String) == "":
				taken_down += 1
				_work(kind, sys)
		for w: Dictionary in st.works.duplicate():
			if (w["stage"] as int) >= GreatWorks.STAGES:
				var kind := w["kind"] as String
				var sys := -1 if (w["system"] as int) == st.galaxy.home_id else w["system"] as int
				if _m.works.take_down(w["id"] as String) == "":
					_work(kind, sys)
		var before := _by_item(_owned)
		var work_before := _by_item(_standing_now)
		var holds_before := _holds()
		var t_before := st.world_time
		_game_step(5.0)
		var after := _by_item(_owned)
		var holds_after := _holds()
		var want := _by_item(func(_item: String) -> float: return 0.0)
		for cid: int in holds_before:
			var c := _c(cid)
			var had := holds_before[cid] as Dictionary
			var has := holds_after.get(cid, {}) as Dictionary
			if had.is_empty():
				continue
			var robbed: bool = (c["log"] as Array).any(func(l: Dictionary) -> bool:
					return (l["t"] as float) > t_before and (l["text"] as String).contains("pirates took")) \
					or has.is_empty() or _ship_of(cid).get("state", "") == Hangar.LOST
			for item: String in had:
				var now := 0.0 if has.is_empty() or _ship_of(cid).get("state", "") == Hangar.LOST else has[item] as float
				var d := now - (had[item] as float)
				if robbed and d < 0.0:
					want[item] = (want[item] as float) + d
					lost -= d
				elif d > 0.0 and (c["run"] as Dictionary).get("kind", "") == Captains.SUPPLY:
					want[item] = (want[item] as float) + d
					bought += d
		for item in GOODS:
			delivered += maxf(_standing_now(item) - (work_before[item] as float), 0.0)
			if absf((after[item] as float) - (before[item] as float) - (want[item] as float)) > 0.001:
				broken = "tick %d %s: %f -> %f, bought or lost %f\n%s" % [tick, item, before[item], after[item], want[item], _print_all()]
		for c in st.captains:
			runs += (c["runs"] as int) - (last_runs.get(c["id"], 0) as int)
			last_runs[c["id"]] = c["runs"]
	print("     ledger: %d runs in %d ticks, %d bought, %d lost to pirates, %d delivered, %d works taken down, %d captains"
			% [runs, tick, roundi(bought), roundi(lost), roundi(delivered), taken_down, st.captains.size()])
	_ok("300 runs", runs >= 300, str(runs))
	_ok("the ledger holds in every tick", broken == "", broken)
	_ok("it saw deliveries, purchases and pirates", delivered > 0.0 and bought > 0.0 and lost > 0.0,
			"%f %f %f" % [delivered, bought, lost])
	Tuning.g().econ_risk_base = 0.0


func _standing_now(item: String) -> float:
	var sum := 0.0
	for w in _m.state.works:
		sum += GreatWorks.standing(w).get(item, 0.0) as float
	return sum
