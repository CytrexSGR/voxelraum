extends "res://tests/test_outposts.gd"
## Captains and his outposts (docs/plan-sandbox-5-outposts.md): the haul order, a place for supply, mine and sell surplus,
## resting at an outpost, an outpost that goes while a captain works it, and that the loads are booked in the order of the
## world clock. A ledger counts every unit he owns, with a save in every phase of a run.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_captain_haul.gd

const IRON := Economy.IRON_ORE
const CRYSTAL_ORE := Economy.CRYSTAL_ORE
const PHASES: Array[String] = ["load/fly", "load/dock", "unload/fly", "unload/dock"]

var _m: Main
var _sys := -1
var _a := ""  # the outpost, one gate from home
var _removed := {}  # item -> units that left with an outpost


func _run() -> void:
	_scratch = OS.get_environment("XDG_DATA_HOME").path_join("captain_haul_saves")
	DirAccess.make_dir_recursive_absolute(_scratch)
	Tuning.g().econ_enabled = true
	var risk := Tuning.g().econ_risk_base
	Tuning.g().econ_risk_base = 0.0
	await _orders()
	await _quote_of_a_rig()
	await _ledger_and_saves()
	await _long_step()
	await _taken_down()
	await _places()
	await _resting()
	Tuning.g().econ_risk_base = risk
	await MpBoot.free_main(_m)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _ok(title: String, ok: Variant, reason := "") -> void:
	_check(title, ok as bool, reason)


# --- the world -------------------------------------------------------------------------------

## A campaign with an outpost one gate from home, its storage empty, every factory off, the clock in the test's hand.
func _world(rigs := 0, refinery := false) -> void:
	await MpBoot.free_main(_m)
	var state := GameState.new_game(1)
	state.credits = 100000
	_m = await _boot(state)
	_hold_still()
	_removed = {}
	var view := EconView.new(state)
	for sys: int in PriceBook.reach(state, state.galaxy.home_id, 2):
		for e in SystemContent.describe(state.galaxy.get_system(sys), state.galaxy).stations:
			if Market.site_of(state, e) != null:
				view.report("local", e["id"] as String)
	_sys = -1
	var near := PriceBook.reach(state, state.galaxy.home_id, 1)
	for sys: int in near:
		if sys != state.galaxy.home_id and (near[sys] as int) == 1 and _sys < 0:
			_sys = sys
	_a = _outpost("Far Reach", rigs, refinery)
	for item: String in _m.station.storage.keys():
		_m.station.storage[item] = 0.0


func _outpost(title: String, rigs: int, refinery := false) -> String:
	var design := Blueprints.station()
	if rigs > 0:
		var g := VoxelGrid.new(rigs * 8 + (13 if refinery else 3), 14, 7)
		g.set_at(0, 0, 3, Blocks.CORE)
		for x in range(1, g.sx):
			g.set_at(x, 0, 3, Blocks.S_HULL)
		for i in rigs:
			Modules.stamp(g, Vector3i(i * 8 + 4, 1, 3), Blocks.MINING_RIG, 0)
		if refinery:
			Modules.stamp(g, Vector3i(rigs * 8 + 6, 1, 3), Blocks.REFINERY, 0)
		design = {"grid": g, "voxel_size": 1.0}
	for k in 40:
		var pos := Vector3(0.0, 900.0 + 60.0 * k, 0.0).rotated(Vector3.FORWARD, 0.4 * k)
		var made := _m.outposts.found(_sys, pos, Basis.IDENTITY, design, title)
		if made[0] != "":
			var id := made[0] as String
			_factories_off(_m.outposts.body(id))
			return id
	_ok("setup: an outpost can be founded", false)
	return ""


func _factories_off(st: Station) -> void:
	for id in Economy.producers():
		for c: Vector3i in st._anchors.get(id, []) as Array:
			st.factory_off[c] = true
	st.refresh_counts(true)


func _hold_still() -> void:
	_m.set_physics_process(false)
	_m.outposts.set_physics_process(false)
	_m.director.enabled = false
	_factories_off(_m.station)
	for rec in _m.state.outposts:
		_factories_off(_m.outposts.body(rec["id"] as String))


## Saves and starts again from the file.
func _save_and_load() -> void:
	_m.save.write("proof")
	var state := SaveGame.read(SaveGame.path_of("proof"))
	await MpBoot.free_main(_m)
	_m = await _boot(state)
	_hold_still()


func _stock(st: Station, item: String, units: float) -> void:
	st.storage[item] = units


func _a_body() -> Station:
	return _m.outposts.body(_a)


## A captain with a ship of the hull market that lies at `at`.
func _crew(cls := "freighter", at := "home") -> int:
	var rec := HullMarket._make(HullMarket._player_class(cls), "cranefolk", 3, false)[0] as Dictionary
	var sys := _m.state.galaxy.home_id if at == "home" else Trade.system_of(at)
	var ship := Hangar.store(_m.state, HullMarket._snapshot(rec, FactionKits.PLAYER), "", sys, at, FactionKits.PLAYER)
	_m.state.captain_seq += 1
	var id := _m.state.captain_seq
	_m.state.captains.append(Captains.make(id, "Test %d" % id, 2, 1, "home"))
	var why := Captains.assign(_m.state, id, ship)
	if why != "":
		_ok("setup: the ship is given to him", false, why)
	return id


func _c(id: int) -> Dictionary:
	return Captains.find(_m.state, id)


func _ship_of(id: int) -> Dictionary:
	return Hangar.find(_m.state, _c(id)["ship"] as int)


func _give(id: int, order: Dictionary) -> void:
	var why := Captains.order(_m.state, id, order)
	if why != "":
		_ok("setup: the order is taken", false, why)


func _haul(item: String, from: String, to: String, above: float) -> Dictionary:
	return {"kind": "haul", "item": item, "from": from, "to": to, "above": above}


## World time goes on by `seconds`: the captains first, then the outposts, as in `Main`.
func _advance(seconds: float, step := 1.0) -> void:
	var end := _m.state.world_time + seconds
	while _m.state.world_time < end:
		_m.state.world_time = minf(_m.state.world_time + step, end)
		Captains.tick(_m.state)
		_m.outposts.tick()


## "load/fly" and so on: what he is at; "" without a run.
func _phase(id: int) -> String:
	var run := _c(id)["run"] as Dictionary
	if run.is_empty():
		return ""
	return "%s/%s" % [run["step"], "dock" if (_c(id)["leg"] as Dictionary).is_empty() else "fly"]


func _until(id: int, phase: String, limit := 7200.0) -> bool:
	var end := _m.state.world_time + limit
	while _phase(id) != phase and _m.state.world_time < end:
		_advance(5.0, 5.0)
	return _phase(id) == phase


## Every unit of `item` he owns: home, outposts, holds and what went with an outpost.
func _total(item: String) -> float:
	var sum := _m.station.amount(item) + (_removed.get(item, 0.0) as float)
	for rec in _m.state.outposts:
		sum += _m.outposts.body(rec["id"] as String).amount(item)
	for e in _m.state.hangar:
		sum += CaptainRuns.aboard(e, item)
	return sum


func _plain(v: Variant) -> String:
	return JSON.stringify(JSON.parse_string(JSON.stringify(v)))


## Everything a run changes, as one string.
func _print_world() -> String:
	var out := ""
	var stations: Array[Station] = [_m.station]
	for rec in _m.state.outposts:
		stations.append(_m.outposts.body(rec["id"] as String))
	for st in stations:
		var keys: Array = st.storage.keys()
		keys.sort()
		for k: String in keys:
			if st.amount(k) > 0.0005:
				out += "%s=%.2f;" % [k, st.amount(k)]
		out += "|"
	for c in _m.state.captains:
		var e := Hangar.find(_m.state, c["ship"] as int)
		var hold := ""
		for item: String in Economy.ITEMS:
			if not e.is_empty() and CaptainRuns.aboard(e, item) > 0.0005:
				hold += "%s=%.2f;" % [item, CaptainRuns.aboard(e, item)]
		out += "%s %s %s %.3f %s %d %d %s" % [c["at"], _plain(c["order"]), _phase(c["id"] as int), c["due"] as float, c["wait"],
				c["runs"] as int, c["earned"] as int, hold]
	return out + " cr=%d" % _m.state.credits


func _log_has(id: int, words: String) -> bool:
	return (_c(id)["log"] as Array).any(func(l: Dictionary) -> bool: return (l["text"] as String).contains(words))


# --- the order -------------------------------------------------------------------------------

## The quote of a haul goes by what the source makes an hour: a refinery there turns what the rigs dig into metal.
func _quote_of_a_rig() -> void:
	await _world(2)
	var id := _crew()
	var split := MiningRig.split_of(_m.state.galaxy.get_system(_sys))
	var iron := roundi((split[IRON] as float) * 2.0)
	var q := Captains.quote(_m.state, id, _haul(IRON, _a, "home", 0.0))
	_ok("quote: what the rigs dig an hour", q["units"] == iron and (q["per_hour"] as int) < 0
			and q["worth"] == roundi(iron * (Economy.BASE_PRICE[IRON] as float)), str(q))
	await _world(2, true)
	id = _crew()
	var post := _a_body()
	post.factory_off.clear()
	post.refresh_counts(true)
	_ok("setup: the refinery is on", post.block_count(Blocks.REFINERY) > 0)
	q = Captains.quote(_m.state, id, _haul(Economy.STEEL, _a, "home", 0.0))
	_ok("quote: the steel a refinery makes of it", q["units"] == floori(iron / 2.0) or q["units"] == roundi(iron / 2.0), str(q))
	q = Captains.quote(_m.state, id, _haul(Captains.ALL_METALS, _a, "home", 0.0))
	_ok("quote: all metals counts what a refinery makes", (q["units"] as int) >= floori(iron / 2.0), str(q))
	q = Captains.quote(_m.state, id, _haul(IRON, _a, "home", 0.0))
	_ok("quote: the ore a refinery takes is not there to fetch", q["units"] == 0, str(q))


func _orders() -> void:
	await _world()
	var id := _crew()
	var st := _m.state
	var before := _plain(_c(id))
	for bad: Array in [[_haul(IRON, _a, _a, 0.0), "two different"], [_haul(IRON, "o9_99", "home", 0.0), "No such outpost"],
			[_haul(IRON, _a, "s1_0", 0.0), "No such outpost"], [_haul("nope", _a, "home", 0.0), "Pick a good"],
			[_haul(IRON, _a, "home", -1.0), "keep"],
			[{"kind": "supply", "item": Economy.STEEL, "until": 100.0, "place": "o9_99"}, "No such outpost"],
			[{"kind": "surplus", "item": Economy.STEEL, "above": 100.0, "place": "o9_99"}, "No such outpost"],
			[{"kind": "mine", "item": IRON, "system": _sys, "place": "o9_99"}, "No such outpost"]]:
		var why := Captains.order(st, id, bad[0] as Dictionary)
		_ok("refused: %s" % JSON.stringify(bad[0]), why.contains(bad[1] as String), why)
	_ok("a refusal changes nothing", _plain(_c(id)) == before)

	var supply := Captains._clean({"kind": "supply", "item": Economy.STEEL, "until": 100, "from": "x"})
	_ok("an order without place keeps none", not supply.has("place") and not supply.has("from"), str(supply))
	supply = Captains._clean({"kind": "supply", "item": Economy.STEEL, "until": 100, "place": "home"})
	_ok("home as place is no place", not supply.has("place"), str(supply))
	supply = Captains._clean({"kind": "surplus", "item": Economy.STEEL, "above": 100, "place": _a})
	_ok("an outpost as place is kept", supply.get("place", "") == _a, str(supply))

	var res := CrewCommands.run("captain_order", {"captain": id, "kind": "haul", "item": "all_ores", "from": _a, "to": "home",
			"above": 100.0}, _m, "")
	_ok("haul by command", res.ok, res.reason)
	_ok("the order as kept", _plain(_c(id)["order"]) == _plain(_haul("all_ores", _a, "home", 100.0)), _plain(_c(id)["order"]))

	_advance(10.0)
	_ok("too little to fetch: waits with a reason", (_c(id)["wait"] as String).contains("Far Reach") and _phase(id) == "",
			"%s / %s" % [_c(id)["wait"], _phase(id)])
	_ok("he stays where he is", _c(id)["at"] == "home" and (_c(id)["earned"] as int) == 0, str(_c(id)["at"]))

	# A fifth of the ore hold is what makes the way worth it.
	var cap := (_ship_of(id)["sheet"] as Dictionary)["ore_cap"] as float
	_stock(_a_body(), IRON, floorf(0.2 * cap) + 99.0)
	_advance(400.0)
	_ok("under a fifth: still waits", _phase(id) == "", _phase(id))
	_stock(_a_body(), CRYSTAL_ORE, 101.0)
	_ok("a fifth, ores together: flies", _until(id, "load/fly", 400.0), "%s %s" % [_phase(id), _c(id)["wait"]])
	var rows := Captains.in_system(st, st.galaxy.home_id)
	_ok("the card says where to and why", rows.size() == 1 and rows[0]["text"] == "to Far Reach for ore", str(rows))
	_advance(3600.0)
	_ok("keeps Y there", is_equal_approx(_a_body().amount(IRON), 100.0) and is_equal_approx(_a_body().amount(CRYSTAL_ORE), 100.0),
			"%f %f" % [_a_body().amount(IRON), _a_body().amount(CRYSTAL_ORE)])
	_ok("the rest is home", is_equal_approx(_m.station.amount(IRON), floorf(0.2 * cap) - 1.0)
			and is_equal_approx(_m.station.amount(CRYSTAL_ORE), 1.0), str(_m.station.storage))
	_ok("one line for the run", _log_has(id, "ore Far Reach to home"), str(_c(id)["log"]))
	_ok("wages only", (_c(id)["earned"] as int) < 0 and st.credits == 100000 + (_c(id)["earned"] as int),
			"%d %d" % [_c(id)["earned"], st.credits])

	# The quote.
	var q := Captains.quote(st, id, _haul("all_ores", _a, "home", 100.0))
	_ok("quote with nothing there", q["why"] == "" and (q["text"] as String) != "", str(q))
	_stock(_a_body(), IRON, 5000.0)
	st.world_time += 20.0
	q = Captains.quote(st, id, _haul(IRON, _a, "home", 0.0))
	_ok("quote: units, cost and worth", q["why"] == "" and (q.get("units", 0) as int) > 0 and (q["per_hour"] as int) < 0
			and (q.get("worth", 0) as int) > 0, str(q))
	_ok("quoting moves nothing", _a_body().amount(IRON) == 5000.0)


# --- the ledger, with a save in every phase ----------------------------------------------------

## A haul of ores from the outpost, then one of steel back out to it: the same with a save in each phase of the run.
func _script_run(saves: bool) -> String:
	await _world()
	var id := _crew()
	_stock(_a_body(), IRON, 4000.0)
	_stock(_a_body(), CRYSTAL_ORE, 2000.0)
	_stock(_m.station, Economy.STEEL, 1500.0)
	var all := {IRON: 4000.0, CRYSTAL_ORE: 2000.0, Economy.STEEL: 1500.0}
	var tag := "saved" if saves else "plain"
	for leg: Array in [[_haul("all_ores", _a, "home", 200.0), 2], [_haul("all_metals", "home", _a, 100.0), 2]]:
		_give(id, leg[0] as Dictionary)
		for phase in PHASES:
			var found := _until(id, phase)
			# A haul from home has no way to fly to the load: he is there.
			if not found:
				continue
			for item: String in all:
				_ok("%s %s: nothing lost or doubled of %s" % [tag, phase, item], is_equal_approx(_total(item), all[item] as float),
						"%f" % _total(item))
			if saves:
				var at := _print_world()
				await _save_and_load()
				_ok("%s: the same after a load" % phase, _print_world() == at, "\n%s\n%s" % [at, _print_world()])
		# Both runs end at the same world time.
		_advance(maxf((8000.0 if (leg[0] as Dictionary)["from"] == _a else 16000.0) - _m.state.world_time, 0.0), 5.0)
		for item: String in all:
			_ok("%s end: nothing lost or doubled of %s" % [tag, item], is_equal_approx(_total(item), all[item] as float),
					"%f" % _total(item))
	_ok("%s: the ore is home but Y" % tag, _m.station.amount(IRON) + _m.station.amount(CRYSTAL_ORE) == 5600.0
			and _a_body().amount(IRON) + _a_body().amount(CRYSTAL_ORE) == 400.0,
			"%f %f" % [_m.station.amount(IRON), _a_body().amount(IRON)])
	_ok("%s: the steel is out but Y" % tag, _m.station.amount(Economy.STEEL) == 100.0 and _a_body().amount(Economy.STEEL) == 1400.0,
			"%f %f" % [_m.station.amount(Economy.STEEL), _a_body().amount(Economy.STEEL)])
	return _print_world()


func _ledger_and_saves() -> void:
	var plain: String = await _script_run(false)
	var saved: String = await _script_run(true)
	_ok("a save in any phase gives the same future", plain == saved, "\n%s\n%s" % [plain, saved])


# --- one long step -----------------------------------------------------------------------------

## Rigs dig while two captains take ore off the outpost and one brings it back: the order of the world clock decides what
## each finds.
func _long_setup() -> void:
	await _world(2)
	var one := _crew()
	var two := _crew("miner")
	_give(one, _haul("all_ores", _a, "home", 0.0))
	_give(two, _haul(IRON, _a, "home", 50.0))
	_stock(_a_body(), IRON, 700.0)


func _long_step() -> void:
	await _long_setup()
	_advance(6.0 * 3600.0)
	var small := _print_world()
	_ok("the rig's ore is carried", _m.station.amount(IRON) > 1000.0, str(_m.station.amount(IRON)))

	await _long_setup()
	# The worst order: the outposts are asked to work before the captains are.
	_m.state.world_time += 6.0 * 3600.0
	_m.outposts.tick()
	Captains.tick(_m.state)
	_m.outposts.tick()
	var long := _print_world()
	_ok("one long step equals many small ones", small == long, "\n%s\n%s" % [small, long])

	await _long_setup()
	_m.state.world_time += 6.0 * 3600.0
	_m.outposts.tick()
	_m.save.write("proof")
	var state := SaveGame.read(SaveGame.path_of("proof"))
	await MpBoot.free_main(_m)
	_m = await _boot(state)
	_hold_still()
	Captains.tick(_m.state)
	_m.outposts.tick()
	_ok("and with a save before the captains ran", _print_world() == small, "\n%s\n%s" % [small, _print_world()])


# --- the outpost goes ----------------------------------------------------------------------------

## Takes the outpost down as he would: what it holds is carried off first (counted), then its blocks.
func _remove_outpost() -> String:
	var st := _a_body()
	for item: String in Economy.ITEMS:
		_removed[item] = (_removed.get(item, 0.0) as float) + st.amount(item)
		st.storage[item] = 0.0
	var why := _m.outposts.take_down(_a)
	if why.begins_with("Its blocks"):
		st = _a_body()
		st.storage.clear()
		why = _m.outposts.take_down(_a)
	return why


func _taken_down() -> void:
	var cases: Array[Array] = []
	for phase in PHASES:
		cases.append([phase, "from", false])
		cases.append([phase, "to", false])
	cases.append(["load/dock", "from", true])
	cases.append(["unload/fly", "to", true])
	for row in cases:
		var phase := row[0] as String
		var side := row[1] as String
		var destroyed := row[2] as bool
		var name := "%s %s, %s" % [side, "destroyed" if destroyed else "taken down", phase]
		await _world()
		var id := _crew()
		var src := _a_body() if side == "from" else _m.station
		_stock(src, IRON, 2000.0)
		_give(id, _haul(IRON, _a if side == "from" else "home", "home" if side == "from" else _a, 0.0))
		if not _until(id, phase):
			# A haul from home loads where he is, in the same moment.
			_ok("%s: no such phase on this way" % name, side == "to" and phase.begins_with("load"), _phase(id))
			continue
		var aboard := CaptainRuns.aboard(_ship_of(id), IRON)
		if destroyed:
			_removed[IRON] = (_removed.get(IRON, 0.0) as float) + _a_body().amount(IRON)
			_m.outposts._on_destroyed(_a)
		else:
			var why := _remove_outpost()
			_ok("%s: taken down" % name, why == "", why)
		_advance(3.0, 1.0)
		_ok("%s: the order stops with a line" % name, (_c(id)["order"] as Dictionary).is_empty() and _log_has(id, "is gone"),
				"%s %s" % [_c(id)["order"], _c(id)["log"]])
		_ok("%s: the load stays aboard or is home" % name, is_equal_approx(_total(IRON), 2000.0),
				"%f aboard %f" % [_total(IRON), aboard])
		var at := _print_world()
		await _save_and_load()
		_ok("%s: the same after a load" % name, _print_world() == at, "\n%s\n%s" % [at, _print_world()])
		_advance(1200.0, 5.0)
		var e := _ship_of(id)
		_ok("%s: the ship is home" % name, _c(id)["at"] == "home" and e["station"] == "home" and e["state"] == Hangar.HERE
				and e["system"] == _m.state.galaxy.home_id and Captains.is_idle(_c(id)),
				"%s %s %s %s" % [_c(id)["at"], e["station"], e["state"], _phase(id)])
		_ok("%s: with what it carried" % name, CaptainRuns.aboard(e, IRON) == 0.0 and is_equal_approx(_total(IRON), 2000.0)
				and _m.station.amount(IRON) >= aboard, "%f %f" % [_total(IRON), _m.station.amount(IRON)])


# --- supply, mine and sell surplus with a place ----------------------------------------------

func _places() -> void:
	await _world()
	var st := _m.state
	var id := _crew()
	_give(id, {"kind": "supply", "item": Economy.STEEL, "until": 300.0, "place": _a})
	_advance(7200.0, 5.0)
	_ok("supply fills the outpost", _a_body().amount(Economy.STEEL) == 300.0 and _m.station.amount(Economy.STEEL) == 0.0,
			"%f %f %s" % [_a_body().amount(Economy.STEEL), _m.station.amount(Economy.STEEL), _c(id)["wait"]])
	_ok("and is done", (_c(id)["order"] as Dictionary).is_empty() and _log_has(id, "Far Reach holds 300 Steel"), str(_c(id)["log"]))

	_stock(_a_body(), Economy.PARTS, 400.0)
	_stock(_m.station, Economy.PARTS, 400.0)
	var credits := st.credits
	_give(id, {"kind": "surplus", "item": Economy.PARTS, "above": 100.0, "place": _a})
	_advance(7200.0, 5.0)
	_ok("surplus sells the outpost's", _a_body().amount(Economy.PARTS) == 100.0 and _m.station.amount(Economy.PARTS) == 400.0,
			"%f %f %s" % [_a_body().amount(Economy.PARTS), _m.station.amount(Economy.PARTS), _c(id)["wait"]])
	_ok("and earns", st.credits > credits, "%d %d" % [st.credits, credits])

	await _world()
	var miner := _crew("miner")
	_give(miner, {"kind": "mine", "item": IRON, "system": _sys, "place": _a})
	_advance(7200.0, 5.0)
	_ok("mined ore goes to the outpost", _a_body().amount(IRON) > 0.0 and _m.station.amount(IRON) == 0.0,
			"%f %f %s" % [_a_body().amount(IRON), _m.station.amount(IRON), _c(miner)["wait"]])

	# An order of a save from before has no place: home, as ever.
	await _world()
	var old := _crew("miner")
	_give(old, {"kind": "mine", "item": IRON, "system": _sys})
	_c(old).erase("rest")
	await _save_and_load()
	_ok("an old save means home", not (_c(old)["order"] as Dictionary).has("place"), str(_c(old)["order"]))
	_advance(7200.0, 5.0)
	_ok("and brings it home", _m.station.amount(IRON) > 0.0 and _a_body().amount(IRON) == 0.0, str(_m.station.amount(IRON)))


# --- resting at an outpost ----------------------------------------------------------------------

func _resting() -> void:
	await _world()
	var id := _crew()
	_stock(_a_body(), IRON, 2000.0)
	_give(id, _haul(IRON, _a, "home", 0.0))
	_ok("there in the outpost's system", _until(id, "load/dock"), _phase(id))
	var why := Captains.recall(_m.state, id)
	_advance(600.0, 5.0)
	var e := _ship_of(id)
	_ok("recalled at the outpost: rests there", why == "" and Captains.is_idle(_c(id)) and _c(id)["at"] == _a
			and e["station"] == _a and e["state"] == Hangar.HERE, "%s %s %s %s" % [why, _c(id)["at"], e["station"], _phase(id)])
	_ok("his ship lies there", _m.outposts.take_down(_a).begins_with("Your ships lie there"))
	_ok("the page does not say home", not CaptainsPage.is_home(_c(id))
			and CaptainsPage.doing(_m.state, _c(id))["text"] == "No order, at Far Reach", str(CaptainsPage.doing(_m.state, _c(id))))
	why = Captains.recall(_m.state, id)
	_advance(600.0, 5.0)
	_ok("called again: home", why == "" and Captains.is_idle(_c(id)) and _c(id)["at"] == "home", "%s %s" % [why, _c(id)["at"]])

	# Near home, home is the nearer one.
	_give(id, _haul(IRON, _a, "home", 0.0))
	_ok("on the way back", _until(id, "unload/dock"), _phase(id))
	Captains.recall(_m.state, id)
	_advance(900.0, 5.0)
	_ok("recalled at home: stays", _c(id)["at"] == "home" and Captains.is_idle(_c(id)), str(_c(id)["at"]))

	# A ship that lies at an outpost can be given to a captain, and it works from there.
	var away := _crew("freighter", _a)
	_ok("assigned at the outpost", _c(away)["at"] == _a, str(_c(away)["at"]))
	_stock(_m.station, Economy.STEEL, 500.0)
	_give(away, _haul(Economy.STEEL, "home", _a, 0.0))
	_advance(1800.0, 5.0)
	_ok("and works from there", _a_body().amount(Economy.STEEL) == 500.0, "%f %s" % [_a_body().amount(Economy.STEEL), _c(away)["wait"]])

	# The outpost is lost while he rests there.
	await _world()
	var rest := _crew("freighter", _a)
	_m.outposts._on_destroyed(_a)
	_advance(3.0, 1.0)
	_ok("lost while he rests there: he is home", _c(rest)["at"] == "home" and Captains.is_idle(_c(rest)), str(_c(rest)["at"]))
