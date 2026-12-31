extends SceneTree
## Captains (docs/plan-sandbox-4-captains.md, lane C1): hiring, giving a ship, the orders, the runs through the real shelves,
## the wage, danger, and that a save in any phase gives the same future. Pure state, no scene; the home storage is a bare
## `Station`. Run: tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_captains.gd

const OWNER := "local"

var _failed := 0
var _base := {}  # the world of `_state`, saved once: building it takes seconds
var _risk_base := 0.0


func _check(name: String, ok: Variant, reason: Variant = "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	Tuning.g().econ_enabled = true
	_risk_base = Tuning.g().econ_risk_base
	Tuning.g().econ_risk_base = 0.0  # danger is off; the tests of danger turn it on
	_hiring()
	_giving()
	_orders()
	_trade_run()
	_wage()
	_quotes_are_true()
	_called_back_and_moved()
	_free_in_creative()
	_home_gone()
	_supply()
	_surplus()
	_mine()
	_guard_escort()
	_changes()
	_judgement()
	_damage()
	_danger()
	_same_future()
	Tuning.g().econ_risk_base = _risk_base
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers ---------------------------------------------------------------------------------

## A campaign an hour in, the prices within two gates of home known.
func _state() -> GameState:
	if _base.is_empty():
		var st := GameState.new_game(1)
		var tick := Tuning.g().sim_tick_s
		while st.world_time + tick <= 3600.0:
			st.world_time += tick
			st.sim.advance(st.world_time, {"home_defence": SimBench.home_defence(5, false), "home_external": false,
					"player_system": -1, "rep": {}, "pirate_level": 0})
			st.sim.econ_tick({"now": st.world_time + 0.5 * tick, "home_offers": {}})
		st.world_time = 3600.0
		_learn(st, 2)
		st.credits = 100000
		_base = st.to_dict()
	return _copy_of(_base)


func _copy_of(d: Dictionary) -> GameState:
	return GameState.from_dict(JSON.parse_string(JSON.stringify(d)) as Dictionary)


func _learn(st: GameState, gates: int) -> void:
	var view := EconView.new(st)
	for sys: int in PriceBook.reach(st, st.galaxy.home_id, gates):
		for e in SystemContent.describe(st.galaxy.get_system(sys), st.galaxy).stations:
			if Market.site_of(st, e) != null:
				view.report(OWNER, e["id"] as String)


## A freighter of the hull market on the list at home.
func _freighter(st: GameState, seed_value := 3) -> int:
	return _ship(st, "freighter", seed_value)


func _ship(st: GameState, cls_id: String, seed_value := 3) -> int:
	var rec := HullMarket._make(HullMarket._player_class(cls_id), "cranefolk", seed_value, false)[0] as Dictionary
	return Hangar.store(st, HullMarket._snapshot(rec, FactionKits.PLAYER), "", st.galaxy.home_id, "home", FactionKits.PLAYER)


## A captain with a mining ship of the hull market (the freighters carry no mining laser).
func _miner(st: GameState) -> int:
	var id := _captain(st)
	var why := Captains.assign(st, id, _ship(st, "miner"))
	if why != "":
		_check("setup: the miner is given to him", false, why)
	return id


## A captain as `hire` makes him, with the licence and skill the test wants.
func _captain(st: GameState, licence := 2, skill := 1) -> int:
	st.captain_seq += 1
	st.captains.append(Captains.make(st.captain_seq, "Test %d" % st.captain_seq, licence, skill, "home"))
	return st.captain_seq


## A captain with a freighter of his own.
func _crew(st: GameState, seed_value := 3) -> int:
	var id := _captain(st)
	var why := Captains.assign(st, id, _freighter(st, seed_value))
	if why != "":
		_check("setup: the freighter is given to him", false, why)
	return id


## World time goes on by `seconds` in steps of `step`; returns the reports.
func _pass(st: GameState, home: Station, seconds: float, step: float) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var end := st.world_time + seconds
	while st.world_time < end:
		st.world_time = minf(st.world_time + step, end)
		out.append_array(Captains.tick(st, home))
	return out


func _entry_of_captain(st: GameState, id: int) -> Dictionary:
	return Hangar.find(st, Captains.find(st, id)["ship"] as int)


func _outpost(st: GameState) -> Dictionary:
	var dist := PriceBook.reach(st, st.galaxy.home_id)
	var ids: Array = dist.keys()
	ids.sort_custom(func(a: int, b: int) -> bool:
		return (dist[a] as int) < (dist[b] as int) or (dist[a] == dist[b] and a < b))
	for sys: int in ids:
		for e in SystemContent.describe(st.galaxy.get_system(sys), st.galaxy).stations:
			if Captains.hires_here(e) and Trade.refusal(st, e) == "":
				return e
	return {}


func _state_text(st: GameState) -> String:
	return JSON.stringify(st.to_dict())


# --- hiring ----------------------------------------------------------------------------------

func _hiring() -> void:
	var st := _state()
	var entry := _outpost(st)
	_check("hire: there is an outpost that hires", not entry.is_empty())
	var post := {"kind": NpcStation.Kind.TRADE_POST, "faction": entry["faction"]}
	_check("hire: a trade post does not", not Captains.hires_here(post))
	_check("hire: a pirate outpost does not", not Captains.hires_here({"kind": NpcStation.Kind.OUTPOST, "faction": "pirates"}))
	var rows := Captains.for_hire(st, entry)
	_check("hire: three names", rows.size() == 3, str(rows.size()))
	_check("hire: a light captain among them", rows.any(func(r: Dictionary) -> bool: return r["licence"] == 0))
	_check("hire: the same names at a second look", JSON.stringify(Captains.for_hire(st, entry)) == JSON.stringify(rows))
	var later := _copy_of(st.to_dict())
	later.world_time += Captains.EPOCH_S
	var other := Captains.for_hire(later, entry)
	_check("hire: other names four hours on", other.size() == 3 and other[0]["name"] != rows[0]["name"],
			"%s / %s" % [rows[0]["name"], other[0]["name"] if not other.is_empty() else ""])

	var light := {}
	for r in rows:
		if r["licence"] == 0:
			light = r
	var credits := st.credits
	var why := Captains.hire(st, entry, light["key"] as String)
	_check("hire: a light captain is taken", why == "" and st.captains.size() == 1, why)
	_check("hire: one hour's wage is paid", credits - st.credits == light["wage"], "%d" % (credits - st.credits))
	var c := st.captains[0]
	_check("hire: he waits there without a ship", c["at"] == entry["id"] and c["ship"] == 0 and c["name"] == light["name"]
			and c["purse"] == Captains.PURSE_START)
	_check("hire: his name is no longer offered", Captains.for_hire(st, entry).size() == 2)
	var before := _state_text(st)
	_check("hire: the same key a second time is refused", Captains.hire(st, entry, light["key"] as String) != "")
	_check("hire: a refusal changes nothing", _state_text(st) == before)
	st.credits = 10
	var rest := Captains.for_hire(st, entry)
	_check("hire: no money, no captain", Captains.hire(st, entry, rest[0]["key"] as String) != "" and st.captains.size() == 1)

	# Licences by ring: freighters from ring 2, capital ships from ring 4.
	var st2 := _state()
	var seen := {}
	var wrong := ""
	for sys in st2.galaxy.systems.size():
		var info := st2.galaxy.get_system(sys)
		for e in SystemContent.describe(info, st2.galaxy).stations:
			if not Captains.hires_here(e) or Trade.refusal(st2, e) != "":
				continue
			var light_here := false
			for r in Captains.for_hire(st2, e):
				var k := r["licence"] as int
				light_here = light_here or k == 0
				seen[k] = true
				if (k == 1 and info.ring < 2) or (k == 2 and info.ring < 4):
					wrong += "%s ring %d licence %d; " % [e["id"], info.ring, k]
				if k > 0 and st2.rep(e["faction"] as String) < Captains.HIRE_REP[k] and r["why"] == "":
					wrong += "%s licence %d without standing; " % [e["id"], k]
			if not light_here:
				wrong += "%s has no light captain; " % e["id"]
	_check("hire: licences by ring and standing", wrong == "" and seen.has(0) and seen.has(1) and seen.has(2), wrong + str(seen.keys()))

	var free := _state()
	free.creative = true
	free.credits = 0
	var row := Captains.for_hire(free, entry)[0]
	_check("hire: creative costs nothing and asks no standing", row["wage"] == 0 and row["rep"] == 0
			and Captains.hire(free, entry, row["key"] as String) == "" and free.credits == 0)


# --- giving a ship ---------------------------------------------------------------------------

func _giving() -> void:
	var st := _state()
	var ship := _freighter(st)
	var light := _captain(st, 0)
	var before := _state_text(st)
	_check("ship: a light licence does not cover a freighter", Captains.assign(st, light, ship) != "" and _state_text(st) == before)
	var a := _captain(st, 1)
	var b := _captain(st, 1)
	_check("ship: no such ship", Captains.assign(st, a, 999) != "")
	_check("ship: a freighter captain takes it", Captains.assign(st, a, ship) == "" and Captains.find(st, a)["ship"] == ship)
	_check("ship: it is not given twice", Captains.assign(st, b, ship) != "")
	_check("ship: it rests on the list", Hangar.find(st, ship)["state"] == Hangar.HERE)
	_check("ship: taken from him again", Captains.assign(st, a, 0) == "" and Captains.find(st, a)["ship"] == 0)
	Captains.assign(st, a, ship)
	Hangar.take(st, Hangar.find(st, ship))  # he boards it (the same path as `Hangar.board`)
	_check("ship: the player who boards it takes it from him", Captains.find(st, a)["ship"] == 0 and Captains.of_ship(st, ship).is_empty())
	_check("dismiss: a captain without ship goes", Captains.dismiss(st, a) == "" and Captains.find(st, a).is_empty())
	_check("dismiss: nobody", Captains.dismiss(st, 999) == "No such captain")
	_check("purse: set", Captains.set_purse(st, b, 1234) == "" and Captains.find(st, b)["purse"] == 1234)
	_check("purse: never negative", Captains.set_purse(st, b, -1) != "" and Captains.find(st, b)["purse"] == 1234)


# --- orders and quotes -------------------------------------------------------------------------

func _orders() -> void:
	var st := _state()
	var id := _captain(st)
	_check("order: no ship, no order", Captains.order(st, id, {"kind": "guard"}) != "")
	Captains.assign(st, id, _freighter(st))
	var before := _state_text(st)
	var bad: Array[Dictionary] = [
		{"kind": "dance"},
		{"kind": "trade", "gates": 0},
		{"kind": "trade", "item": Economy.STEEL, "from": "s999_1", "to": "s998_1"},
		{"kind": "supply", "item": "nothing", "until": 100.0},
		{"kind": "supply", "item": Economy.STEEL, "until": 0.0},
		{"kind": "surplus", "item": "nothing", "above": 10.0},
		{"kind": "mine", "item": Economy.STEEL, "system": st.galaxy.home_id},
		{"kind": "mine", "item": Economy.IRIDIUM_ORE, "system": st.galaxy.home_id},
		{"kind": "mine", "item": Economy.IRON_ORE, "system": 99999},
	]
	for o in bad:
		var why := Captains.order(st, id, o)
		var q := Captains.quote(st, id, o)
		_check("order: refused %s" % JSON.stringify(o), why != "" and q["why"] != "", "%s / %s" % [why, q["why"]])
	_check("order: refusals and quotes change nothing", _state_text(st) == before)

	_check("order: a freighter without a mining laser does not mine", Captains.order(st, id,
			{"kind": "mine", "item": Economy.IRON_ORE, "system": st.galaxy.home_id}) == "The ship has no working mining laser")
	var digger := _miner(st)
	before = _state_text(st)
	var good: Array[Dictionary] = [
		{"kind": "trade", "gates": 2},
		{"kind": "supply", "item": Economy.STEEL, "until": 500.0},
		{"kind": "surplus", "item": Economy.STEEL, "above": 100.0},
		{"kind": "mine", "item": Economy.IRON_ORE, "system": st.galaxy.home_id},
		{"kind": "guard"},
		{"kind": "escort"},
	]
	for o in good:
		var q := Captains.quote(st, digger if o["kind"] == "mine" else id, o)
		_check("quote: %s" % o["kind"], q["why"] == "" and (q["text"] as String) != ""
				and (q["risk"] as String) in ["safe", "some pirates", "dangerous"], str(q))
	_check("quote: guard costs the wage", Captains.quote(st, id, {"kind": "guard"})["per_hour"] == -Captains.wage(Captains.find(st, id)))
	_check("quote: a trade run pays", (Captains.quote(st, id, {"kind": "trade", "gates": 2})["per_hour"] as int) > 0,
			str(Captains.quote(st, id, {"kind": "trade", "gates": 2})))
	_check("quote: changes nothing", _state_text(st) == before)


# --- a trade run -------------------------------------------------------------------------------

func _trade_run() -> void:
	var st := _state()
	var home := Station.new()
	var id := _crew(st)
	var c := Captains.find(st, id)
	_check("trade: the order is taken", Captains.order(st, id, {"kind": "trade", "gates": 2}) == "")
	_check("trade: the ship is out at once", _entry_of_captain(st, id)["state"] == Hangar.OUT)
	_check("trade: he cannot be given another ship while out", Captains.assign(st, id, 0) != "")
	_check("trade: he is not dismissed while out", Captains.dismiss(st, id) == "Out flying: call the ship back first")
	_pass(st, home, 1.0, 1.0)
	var leg := c["leg"] as Dictionary
	_check("trade: he is on his way", leg.has_all(["route", "hop", "enter", "leave", "from", "to", "roll"]), str(leg))
	var sys := (leg["route"] as Array)[leg["hop"] as int] as int
	var rows := Captains.in_system(st, sys)
	_check("trade: he is seen in the system of the hop", rows.size() == 1 and rows[0]["captain"] == id
			and rows[0]["ship"] == c["ship"] and rows[0]["prev_sys"] == -1 and rows[0]["station"] == leg["from"], str(rows))
	var run := c["run"] as Dictionary
	var item := run["item"] as String
	var buy := Trade.entry_of(st, run["from"] as String)
	var stock := Market.stock(st, buy, item)
	var credits := st.credits
	# Until the goods are bought.
	var guard := 0
	while _held(st, id, item) < 1.0 and guard < 3600:
		_pass(st, home, 1.0, 1.0)
		guard += 1
	var units := _held(st, id, item)
	_check("trade: the goods lie in his ship", units >= 1.0, str(c))
	_check("trade: they left the shelf", Market.stock(st, buy, item) < stock - 0.5 * units,
			"%s -> %s, %s bought" % [stock, Market.stock(st, buy, item), units])
	_check("trade: paid from the player's credits, at most the purse", st.credits < credits and credits - st.credits <= Captains.PURSE_START,
			"%d" % (credits - st.credits))
	_check("trade: the price of the place is in the book", is_equal_approx((st.price_seen[buy["id"]] as Dictionary)["t"] as float,
			(c["run"] as Dictionary)["bought_t"] as float))
	guard = 0
	while (c["runs"] as int) < 1 and guard < 3600 * 3:
		_pass(st, home, 1.0, 1.0)
		guard += 1
	_check("trade: the run ends", c["runs"] == 1, str(c))
	var line := (c["log"] as Array)[0] as Dictionary
	_check("trade: one line for the run", (c["log"] as Array).size() == 1 and (line["text"] as String).begins_with(c["name"] as String + ":")
			and (line["text"] as String).contains(" min"), str(line))
	_check("trade: the run earned", (line["cr"] as int) > 0 and st.credits - 100000 == line["cr"] and c["earned"] == line["cr"],
			"%s credits %d" % [line, st.credits])
	_check("trade: nothing of the player's books is touched", st.cost_basis.is_empty() and st.trade_log.is_empty())
	_pass(st, home, 3600.0, 60.0)
	_check("trade: he goes on", (c["runs"] as int) >= 2 and (c["log"] as Array).size() == c["runs"], "%d runs" % (c["runs"] as int))
	home.free()


func _held(st: GameState, id: int, item: String) -> float:
	var e := _entry_of_captain(st, id)
	return ((e.get("snap", {}) as Dictionary).get("goods", {}) as Dictionary).get(item, 0.0) as float


# --- wage ------------------------------------------------------------------------------------

func _wage() -> void:
	var st := _state()
	var home := Station.new()
	var id := _crew(st)
	var c := Captains.find(st, id)
	Captains.order(st, id, {"kind": "guard"})
	st.credits = 100
	_pass(st, home, 3700.0, 100.0)
	_check("wage: taken by the hour, what is missing is owed", st.credits == 0 and c["owed"] == Captains.wage(c) - 100,
			"%d credits, %d owed" % [st.credits, c["owed"]])
	_check("wage: he waits for it", c["wait"] == "Waits for wages", c["wait"])
	var owed := c["owed"] as int
	_pass(st, home, 3600.0, 100.0)
	_check("wage: nothing more is owed while he waits", c["owed"] == owed, str(c["owed"]))
	st.credits = 5000
	_pass(st, home, 400.0, 100.0)
	_check("wage: paid as soon as he can be", c["owed"] == 0 and st.credits == 5000 - owed and c["wait"] == "",
			"%d owed, %d credits, %s" % [c["owed"], st.credits, c["wait"]])
	home.free()


# --- what the check of 2026-12-31 found --------------------------------------------------------

## Goods of `item` in the hold that the captain brought aboard.
func _load_up(st: GameState, id: int, item: String, units: float) -> void:
	CaptainRuns._take_aboard(_entry_of_captain(st, id), Captains.find(st, id), item, units)


func _quotes_are_true() -> void:
	var st := _state()
	var home := Station.new()
	var id := _crew(st)
	var c := Captains.find(st, id)
	var item := Economy.STEEL
	var ctx := CaptainRuns.Ctx.new(st, home)
	var order := {"kind": "supply", "item": item, "until": 5000.0}
	var empty := CaptainRuns.estimate(ctx, c, order)
	var fills := CaptainRuns.room(_entry_of_captain(st, id), item)
	_load_up(st, id, item, fills)
	_check("quote: about the next run, not the full hold of this one", CaptainRuns.room(_entry_of_captain(st, id), item) < 1.0
			and CaptainRuns.estimate(ctx, c, order) == empty, str(empty))
	_check("quote: asking leaves the hold alone", CaptainRuns.carried(_entry_of_captain(st, id), c, item) == fills)
	home.storage[item] = 900.0
	var reached := CaptainRuns.estimate(ctx, c, {"kind": "supply", "item": item, "until": 100.0})
	_check("quote: a target that is reached brings no run", reached["per_hour"] == 0 and (reached["text"] as String).contains("already"), str(reached))
	home.storage[item] = 40.0
	var none := CaptainRuns.estimate(ctx, c, {"kind": "surplus", "item": item, "above": 200.0})
	_check("quote: nothing above the mark brings nothing", none["per_hour"] == 0 and (none["text"] as String).begins_with("Nothing above 200"), str(none))
	home.free()


func _called_back_and_moved() -> void:
	var st := _state()
	var home := Station.new()
	var id := _crew(st)
	var c := Captains.find(st, id)
	Captains.order(st, id, {"kind": "supply", "item": Economy.STEEL, "until": 5000.0})
	_pass(st, home, 20.0, 10.0)
	Captains.recall(st, id)
	_pass(st, home, 3600.0, 10.0)
	_check("recall: before the shop he was called back, he did not find it empty", ((c["log"] as Array)[0]["text"] as String).contains("called back"),
			str(c["log"]))
	# The player has the ship of a captain at rest brought to another dock: the captain goes with it and can be called home.
	var there := _outpost(st)
	st.credits = 100000
	_check("bring: the ship of a captain at rest", Hangar.bring(st, c["ship"] as int, Trade.system_of(there["id"] as String), there["id"] as String) == "")
	st.world_time += 36000.0
	Hangar.tick(st)
	_check("bring: the captain is where the ship is", c["at"] == there["id"] and Captains.recall(st, id) == "", str(c["at"]))
	_pass(st, home, 7200.0, 10.0)
	_check("bring: and comes home", c["at"] == "home" and _entry_of_captain(st, id)["state"] == Hangar.HERE, str(c["at"]))
	home.free()


func _free_in_creative() -> void:
	var st := _state()
	var id := _crew(st)
	var c := Captains.find(st, id)
	st.creative = true
	st.credits = 0
	c["run"] = {"n": 1, "kind": "trade", "t0": st.world_time, "hops": 2, "step": "sell", "item": Economy.STEEL, "from": "", "to": "home", "cost": 0,
		"income": 10000, "sold": 10.0}
	CaptainRuns.close_run(st, c, st.world_time + 3600.0)
	_check("creative: neither wage nor share", c["owed"] == 0 and c["earned"] == 10000, "%s owed, %s earned" % [c["owed"], c["earned"]])


## The home station was destroyed: nobody waits for ever with the player's ship.
func _home_gone() -> void:
	for kind: String in ["supply", "surplus", "guard", "recalled"]:
		var st := _state()
		var home := Station.new()
		var id := _crew(st)
		var c := Captains.find(st, id)
		home.storage[Economy.STEEL] = 500.0 if kind == "surplus" else 0.0
		var order := {"kind": kind if kind != "recalled" else "supply"}
		if kind != "guard":
			order["item"] = Economy.STEEL
			order["until" if kind != "surplus" else "above"] = 5000.0 if kind != "surplus" else 100.0
		var why := Captains.order(st, id, order)
		for k in 200:
			_pass(st, home, 10.0, 10.0)
			if kind == "guard" or not (c["held"] as Dictionary).is_empty():
				break
		if kind == "recalled":
			Captains.recall(st, id)
		home.free()
		var aboard := (c["held"] as Dictionary).duplicate()
		var ctx := CaptainRuns.Ctx.new(st, null)
		ctx.gone = true
		for k in 400:
			if (c["due"] as float) <= 0.0:
				break
			st.world_time = c["due"] as float
			CaptainRuns.step(ctx, c, st.world_time)
		var e := _entry_of_captain(st, id)
		_check("home gone, %s: the ship rests and is free" % kind, why == "" and Captains.is_idle(c) and e["state"] == Hangar.HERE, "%s %s" % [why, c])
		if kind == "supply" or kind == "recalled":
			_check("home gone, %s: the cargo stays aboard" % kind, not aboard.is_empty() and c["held"] == aboard, str(c["held"]))
		_check("home gone, %s: the captain can be let go" % kind, Captains.dismiss(st, id) == "")


# --- supply and surplus ------------------------------------------------------------------------

func _supply() -> void:
	var st := _state()
	var home := Station.new()
	home.storage[Economy.STEEL] = 50.0
	var id := _crew(st)
	var c := Captains.find(st, id)
	c["purse"] = 100000
	var why := Captains.order(st, id, {"kind": "supply", "item": Economy.STEEL, "until": 250.0})
	_check("supply: ordered", why == "", why)
	var news := _pass(st, home, 4.0 * 3600.0, 30.0)
	_check("supply: the storage holds what was asked", absf(home.amount(Economy.STEEL) - 250.0) < 0.5,
			"%s, %s" % [home.amount(Economy.STEEL), c])
	_check("supply: nothing is left over in his hold", _held(st, id, Economy.STEEL) < 0.5)
	_check("supply: paid", st.credits < 100000)
	_check("supply: done is reported and the order ends", (c["order"] as Dictionary).is_empty()
			and news.any(func(r: Dictionary) -> bool: return r["captain"] == id and (r["text"] as String).contains("250")), str(news))
	_check("supply: he rests at home with the ship", _entry_of_captain(st, id)["state"] == Hangar.HERE
			and _entry_of_captain(st, id)["station"] == "home" and c["at"] == "home", str(c))
	home.free()


func _surplus() -> void:
	var st := _state()
	var home := Station.new()
	home.storage[Economy.STEEL] = 400.0
	var id := _crew(st)
	var c := Captains.find(st, id)
	Captains.order(st, id, {"kind": "surplus", "item": Economy.STEEL, "above": 100.0})
	_pass(st, home, 1.0, 1.0)
	var aboard := _held(st, id, Economy.STEEL)
	_check("surplus: what he takes leaves the storage and lies in his ship", aboard > 0.0
			and absf(home.amount(Economy.STEEL) + aboard - 400.0) < 0.001, "%s + %s" % [home.amount(Economy.STEEL), aboard])
	var credits := st.credits
	_pass(st, home, 4.0 * 3600.0, 30.0)
	_check("surplus: the storage keeps what stays", absf(home.amount(Economy.STEEL) - 100.0) < 0.5, str(home.amount(Economy.STEEL)))
	_check("surplus: all of it is sold", _held(st, id, Economy.STEEL) < 0.5 and st.credits > credits,
			"%s aboard, %d Cr" % [_held(st, id, Economy.STEEL), st.credits - credits])
	_check("surplus: he waits at home for more", c["wait"] != "" and c["at"] == "home", str(c))
	home.free()


# --- mining ------------------------------------------------------------------------------------

func _mine() -> void:
	var st := _state()
	var home := Station.new()
	var id := _miner(st)
	var c := Captains.find(st, id)
	var why := Captains.order(st, id, {"kind": "mine", "item": Economy.IRON_ORE, "system": st.galaxy.home_id})
	_check("mine: ordered", why == "", why)
	var cap := (_entry_of_captain(st, id)["sheet"] as Dictionary)["ore_cap"] as float
	_pass(st, home, 3.0 * 3600.0, 10.0)
	var got := home.amount(Economy.IRON_ORE)
	_check("mine: ore arrives in the storage", got >= cap * 0.9 and (c["runs"] as int) >= 1, "%s of hold %s, %s" % [got, cap, c])
	var credits := st.credits
	_check("mine: only the wage is paid", credits < 100000)
	home.free()


# --- guard and escort --------------------------------------------------------------------------

func _guard_escort() -> void:
	var st := _state()
	var home := Station.new()
	var id := _crew(st)
	var c := Captains.find(st, id)
	_check("guard: none before the order", Captains.guards(st).is_empty())
	Captains.order(st, id, {"kind": "guard"})
	_pass(st, home, 2.0, 1.0)
	var rows := Captains.guards(st)
	_check("guard: counted", rows.size() == 1 and (rows[0]["hp"] as float) > 0.0 and rows[0]["class"] in ["freighter", "frigate"]
			and rows[0].has_all(["dps", "shield"]), str(rows))
	var here := Captains.in_system(st, st.galaxy.home_id)
	_check("guard: seen at home", here.size() == 1 and here[0]["kind"] == "guard" and here[0]["station"] == "home", str(here))
	var credits := st.credits
	_pass(st, home, 3600.0, 60.0)
	_check("guard: costs the wage", credits - st.credits == Captains.wage(c), "%d" % (credits - st.credits))
	var ship := c["ship"] as int
	Captains.guards_lost(st, [ship] as Array[int])
	var e := Hangar.find(st, ship)
	_check("guard: a lost one is lost on the list", e["state"] == Hangar.LOST and (e["fee"] as int) > 0 and c["ship"] == 0, str(e["state"]))
	var news := Captains.tick(st, home)
	_check("guard: and reported as a warning", news.any(func(r: Dictionary) -> bool: return r["level"] == WorldEvents.Level.WARN), str(news))

	var id2 := _crew(st, 5)
	var c2 := Captains.find(st, id2)
	Captains.order(st, id2, {"kind": "escort"})
	_pass(st, home, 2.0, 1.0)
	_check("escort: out with the player", _entry_of_captain(st, id2)["state"] == Hangar.OUT and (c2["leg"] as Dictionary).is_empty())
	var far := 0
	for sys: int in PriceBook.reach(st, st.galaxy.home_id, 2):
		if sys != st.galaxy.home_id and not SystemContent.describe(st.galaxy.get_system(sys), st.galaxy).stations.is_empty():
			far = sys
	st.current_system = far
	_pass(st, home, 1.0, 1.0)
	var there := Captains.in_system(st, far)
	_check("escort: jumps with him", there.size() == 1 and there[0]["kind"] == "escort" and Trade.system_of(c2["at"] as String) == far
			and _entry_of_captain(st, id2)["system"] == far, str(there) + str(c2["at"]))
	_check("escort: called back", Captains.recall(st, id2) == "")
	_pass(st, home, 3600.0, 10.0)
	var e2 := _entry_of_captain(st, id2)
	_check("escort: flies home and rests there", e2["state"] == Hangar.HERE and e2["station"] == "home" and c2["at"] == "home", str(c2))
	home.free()


# --- new orders, recall, the home away ----------------------------------------------------------

func _changes() -> void:
	var st := _state()
	var home := Station.new()
	var id := _crew(st)
	var c := Captains.find(st, id)
	Captains.order(st, id, {"kind": "trade", "gates": 2})
	_pass(st, home, 1.0, 1.0)
	var item := (c["run"] as Dictionary)["item"] as String
	var guard := 0
	while _held(st, id, item) < 1.0 and guard < 3600:
		_pass(st, home, 1.0, 1.0)
		guard += 1
	var credits := st.credits
	_check("recall: taken", Captains.recall(st, id) == "")
	_pass(st, home, 2.0 * 3600.0, 10.0)
	_check("recall: what he carried is sold first", _held(st, id, item) < 0.5 and st.credits > credits,
			"%s aboard, %d" % [_held(st, id, item), st.credits - credits])
	var e := _entry_of_captain(st, id)
	_check("recall: home and resting", c["at"] == "home" and e["state"] == Hangar.HERE and e["station"] == "home"
			and (c["order"] as Dictionary).is_empty() and (c["run"] as Dictionary).is_empty() and (c["leg"] as Dictionary).is_empty(), str(c))
	_check("recall: a second one says why not", Captains.recall(st, id) != "")

	# No order: he finishes the leg and stays in the dock there.
	Captains.order(st, id, {"kind": "trade", "gates": 2})
	_pass(st, home, 1.0, 1.0)
	var to := (c["leg"] as Dictionary).get("to", "") as String
	_check("no order: taken", Captains.order(st, id, {}) == "")
	_pass(st, home, 3600.0, 10.0)
	_check("no order: he stays where the leg ended", c["at"] == to and _entry_of_captain(st, id)["state"] == Hangar.HERE
			and _entry_of_captain(st, id)["station"] == to, "%s %s" % [to, c])
	home.free()

	# Without the home station nothing is taken and nothing lost.
	var away := _state()
	var id2 := _crew(away)
	var c2 := Captains.find(away, id2)
	Captains.order(away, id2, {"kind": "surplus", "item": Economy.STEEL, "above": 100.0})
	var before := away.credits
	_pass(away, null, 3600.0, 60.0)
	_check("no home at hand: he waits and nothing moves", c2["wait"] != "" and away.credits == before and _held(away, id2, Economy.STEEL) == 0.0, str(c2))

	# Sold goods stay whole when the storage is full: they stay aboard.
	var full := _state()
	var store := Station.new()
	var id3 := _crew(full)
	var c3 := Captains.find(full, id3)
	store.storage[Economy.STEEL] = 400.0
	Captains.order(full, id3, {"kind": "surplus", "item": Economy.STEEL, "above": 100.0})
	_pass(full, store, 1.0, 1.0)
	var carried := _held(full, id3, Economy.STEEL)
	Captains.recall(full, id3)
	_pass(full, store, 2.0 * 3600.0, 10.0)
	_check("recall on surplus: every unit is in the storage, aboard or sold", c3["at"] == "home"
			and (absf(store.amount(Economy.STEEL) + _held(full, id3, Economy.STEEL) + carried - 400.0) < 0.5
				or absf(store.amount(Economy.STEEL) + _held(full, id3, Economy.STEEL) - 400.0) < 0.5),
			"%s stored, %s aboard, %s taken" % [store.amount(Economy.STEEL), _held(full, id3, Economy.STEEL), carried])
	store.free()


# --- damage and danger --------------------------------------------------------------------------

## What keeps a captain from flying at a loss or getting stuck: the crew's loads, what was paid for a shelf, one hop per gate,
## a repair dearer than he may pay and cargo taken on the way.
func _judgement() -> void:
	var st := _state()
	var home := Station.new()
	var first := _crew(st)
	var second := _crew(st)
	var a := Captains.find(st, first)
	var b := Captains.find(st, second)
	Captains.order(st, first, {"kind": "trade", "gates": 2})
	_pass(st, home, 1.0, 1.0)
	var run := a["run"] as Dictionary
	var loads := CaptainRuns.booked(st, b)
	_check("crew: the load one is about to buy is off the shelf for the other, and on the one he sells at",
			is_equal_approx(loads.get("%s|%s" % [run["from"], run["item"]], 0.0) as float, -(run["units"] as float))
			and is_equal_approx(loads.get("%s|%s" % [run["to"], run["item"]], 0.0) as float, run["units"] as float), str(loads))
	_check("crew: his own load is not held against him", CaptainRuns.booked(st, a).is_empty())

	var leg := a["leg"] as Dictionary
	var sheet := _entry_of_captain(st, first)["sheet"] as Dictionary
	var route := leg["route"] as Array
	_check("time: a leg takes one hop per gate", is_equal_approx(CaptainRuns.stay_s(a, sheet, route.size()) * float(route.size()),
			CaptainRuns.hop_s(a, sheet) * float(maxi(route.size() - 1, 1))), str(route))

	var ctx := CaptainRuns.Ctx.new(st, home)
	var row := {}
	var sid := ""
	var item := ""
	for s in CaptainRuns.known(ctx):
		for r: Dictionary in s["rows"] as Array:
			var entry := Trade.entry_of(st, s["id"] as String)
			var site := Market.site_of(st, entry)
			if sid == "" and site != null and site.targets.has(r["item"]) and (r["stock"] as float) >= 2.0:
				sid = s["id"] as String
				item = r["item"] as String
				row = r
	var shelf := Trade.entry_of(st, sid)
	var info := st.galaxy.get_system(Trade.system_of(sid))
	var paid := ceili(Market.batch_total(st, shelf, info, item, 1.0, true))
	Market.apply(st, shelf, item, -1.0, OWNER)
	var after := CaptainRuns.row_of(CaptainRuns.Ctx.new(st, home), sid, item)
	_check("shelf: what was bought there pays no more back than it cost", (after["sell"] as int) <= paid
			and (row["sell"] as int) > 0, "%s paid, %s before, %s after" % [paid, row["sell"], after["sell"]])

	var rich := _state()
	var id := _crew(rich)
	var c := Captains.find(rich, id)
	var e := _entry_of_captain(rich, id)
	CaptainRisk._damage_ship(e, 0.3, Galaxy.make_rng(5))
	var price := rich.price(CaptainRisk.repair_price(e))
	c["purse"] = price - 1
	var credits := rich.credits
	Captains.order(rich, id, {"kind": "trade", "gates": 2})
	var news := _pass(rich, home, 1200.0, 10.0)
	_check("repair: dearer than his purse: he waits, nothing is spent", (c["wait"] as String).begins_with("Needs ")
			and rich.credits == credits and (c["leg"] as Dictionary).is_empty(), str(c))
	_check("repair: said once", news.size() == 1 and news[0]["level"] == WorldEvents.Level.WARN, str(news))
	c["purse"] = price
	_pass(rich, home, CaptainRuns.WAIT_S + 1.0, 10.0)
	_check("repair: with the purse raised he repairs and flies", CaptainRisk.repair_price(_entry_of_captain(rich, id)) == 0
			and rich.credits <= credits - price and not (c["run"] as Dictionary).is_empty(), str(c))

	var robbed := _state()
	id = _crew(robbed)
	c = Captains.find(robbed, id)
	Captains.order(robbed, id, {"kind": "trade", "gates": 2})
	var guard := 0
	while ((c["run"] as Dictionary).get("step", "") as String) != "sell" and guard < 3600:
		_pass(robbed, home, 1.0, 1.0)
		guard += 1
	var taken := (c["run"] as Dictionary)["item"] as String
	CaptainRisk._mark_robbed(c)
	CaptainRisk._strip(_entry_of_captain(robbed, id))
	c["held"] = {}
	while (c["runs"] as int) < 1 and guard < 3600 * 3:
		_pass(robbed, home, 1.0, 1.0)
		guard += 1
	var line := (c["log"] as Array)[-1] as Dictionary
	_check("robbed: the line of the run says so", (line["text"] as String).contains("%s lost to pirates" % Economy.item_name(taken))
			and (line["cr"] as int) < 0, str(line))
	home.free()


func _damage() -> void:
	var st := _state()
	var ship := _freighter(st)
	var snap := Hangar.find(st, ship)["snap"] as Dictionary
	var bad := ""
	for k in 40:
		var r := SaveGame.restore_snapshot(snap)
		var g := r["grid"] as VoxelGrid
		var hp0 := _hp_of(g)
		var count0 := g.count
		var modules0 := _kept(g)
		var frac := 0.1 + 0.25 * float(k) / 39.0
		CaptainRisk.damage(g, frac, Galaxy.make_rng(k))
		var lost := 1.0 - _hp_of(g) / hp0
		if absf(lost - frac) > 0.05:
			bad += "hp %.2f for %.2f; " % [lost, frac]
		if _kept(g) != modules0:
			bad += "a module or core was touched; "
		if _pieces(g) != 1:
			bad += "%d pieces; " % _pieces(g)
		if g.count >= count0:
			bad += "no block gone; "
	_check("damage: hit points and outer blocks go, the hull stays one, core and modules stay", bad == "", bad)


func _hp_of(g: VoxelGrid) -> float:
	var s := 0.0
	for i in g.cells.size():
		if g.cells[i] != 0:
			s += g.hp[i]
	return s


## The core and module cells of `g`, as one number.
func _kept(g: VoxelGrid) -> int:
	var n := 0
	for i in g.cells.size():
		var id: int = g.cells[i]
		if id != 0 and (id == Blocks.CORE or Modules.is_anchor(id) or Modules.is_filler(id)):
			n += i + 1
	return n


## Connected pieces of the filled cells.
func _pieces(g: VoxelGrid) -> int:
	var seen := {}
	var pieces := 0
	for i in g.cells.size():
		if g.cells[i] == 0 or seen.has(g.coords(i)):
			continue
		pieces += 1
		var queue: Array[Vector3i] = [g.coords(i)]
		seen[g.coords(i)] = true
		while not queue.is_empty():
			var c: Vector3i = queue.pop_back()
			for d: Vector3i in [Vector3i(1, 0, 0), Vector3i(-1, 0, 0), Vector3i(0, 1, 0), Vector3i(0, -1, 0), Vector3i(0, 0, 1), Vector3i(0, 0, -1)]:
				var n := c + d
				if g.inside(n.x, n.y, n.z) and g.get_at(n.x, n.y, n.z) != 0 and not seen.has(n):
					seen[n] = true
					queue.append(n)
	return pieces


func _danger() -> void:
	_check("danger: an unarmed slow ship 1.3, a well armed one 0.3", is_equal_approx(CaptainRisk.factor({"weapons": 0, "shield": 0.0, "accel": 8.0}), 1.3)
			and is_equal_approx(CaptainRisk.factor({"weapons": 8, "shield": 4000.0, "accel": 25.0}), 0.3))
	_check("danger: in words", CaptainRisk.word(0.005) == "safe" and CaptainRisk.word(0.02) == "some pirates" and CaptainRisk.word(0.2) == "dangerous")
	var count := {}
	for k in 10000:
		var o := CaptainRisk.outcome((float(k) + 0.5) / 10000.0, 0.0)
		count[o] = (count.get(o, 0) as int) + 1
	_check("danger: 45 got away, 33 damaged, 15 cargo, 7 lost of a hundred", count.get("away", 0) == 4500 and count.get("damaged", 0) == 3300
			and count.get("cargo", 0) == 1500 and count.get("lost", 0) == 700, str(count))

	Tuning.g().econ_risk_base = 0.6  # every other hop brings trouble
	var st := _state()
	var home := Station.new()
	var id := _crew(st)
	var c := Captains.find(st, id)
	var ship := c["ship"] as int
	c["purse"] = 1000000  # every repair can be paid
	Captains.order(st, id, {"kind": "trade", "gates": 2})
	var damaged := false
	var guard := 0
	var news: Array[Dictionary] = []
	while (c["ship"] as int) != 0 and guard < 6000:
		news.append_array(_pass(st, home, 30.0, 30.0))
		var sheet := Hangar.find(st, ship)["sheet"] as Dictionary
		damaged = damaged or (sheet["hp_share"] as float) < 0.99
		guard += 1
		st.credits = maxi(st.credits, 100000)
		if (c["order"] as Dictionary).is_empty() and (c["ship"] as int) != 0:
			Captains.order(st, id, {"kind": "trade", "gates": 2})
	_check("danger: the ship comes to harm", damaged)
	var e := Hangar.find(st, ship)
	_check("danger: and is lost in the end, on the list with its fee", e["state"] == Hangar.LOST and (e["fee"] as int) > 0
			and ((e["snap"] as Dictionary)["goods"] as Dictionary).is_empty(), str(e["state"]))
	_check("danger: the captain is home without ship", c["ship"] == 0 and c["at"] == "home" and (c["leg"] as Dictionary).is_empty()
			and (c["run"] as Dictionary).is_empty() and (c["order"] as Dictionary).is_empty(), str(c))
	_check("danger: the loss is a warning", news.any(func(r: Dictionary) -> bool:
		return r["level"] == WorldEvents.Level.WARN and (r["text"] as String).contains("lost")), str(news.size()))
	_check("danger: rebuilt and given out again", Hangar.rebuild(st, ship) == "")

	# A hop that was seen is settled by what happened to the ship, not rolled again.
	var seen := _state()
	var id2 := _crew(seen)
	var c2 := Captains.find(seen, id2)
	Captains.order(seen, id2, {"kind": "trade", "gates": 2})
	var n := 0
	while ((c2["leg"] as Dictionary).get("roll", "") as String) == "" and n < 6000:
		_pass(seen, home, 5.0, 5.0)
		n += 1
		if (c2["order"] as Dictionary).is_empty() and (c2["ship"] as int) != 0:
			Captains.order(seen, id2, {"kind": "trade", "gates": 2})
	_check("seen: an attack is rolled for a hop", (c2["leg"] as Dictionary).get("roll", "") == "attack", str(c2))
	if (c2["leg"] as Dictionary).get("roll", "") == "attack":
		var snap := (_entry_of_captain(seen, id2)["snap"] as Dictionary).duplicate(true)
		var hop := (c2["leg"] as Dictionary).duplicate(true)
		Captains.seen(seen, id2, snap)
		_check("seen: the attack is settled", (c2["leg"] as Dictionary)["roll"] == "")
		var ship2 := c2["ship"] as int
		_pass(seen, home, (hop["leave"] as float) - seen.world_time + 0.5, 1.0)
		_check("seen: nothing happens at the end of that hop", c2["ship"] == ship2
				and (Hangar.find(seen, ship2)["snap"] as Dictionary)["grid"] == snap["grid"])
		Captains.lost(seen, id2, "pirates")
		_check("lost: a ship destroyed in sight is lost", c2["ship"] == 0 and Hangar.find(seen, ship2)["state"] == Hangar.LOST)
	Tuning.g().econ_risk_base = 0.0
	home.free()


# --- the same future ----------------------------------------------------------------------------

## Six hours with three captains: in one jump, in seconds, and saved and loaded at twenty random moments.
func _same_future() -> void:
	Tuning.g().econ_risk_base = 0.02
	var start := _state()
	var store := Station.new()
	store.storage[Economy.STEEL] = 600.0
	var ids: Array[int] = [_crew(start, 3), _crew(start, 4), _miner(start)]
	start.credits = 100000
	Captains.order(start, ids[0], {"kind": "trade", "gates": 2})
	Captains.order(start, ids[1], {"kind": "surplus", "item": Economy.STEEL, "above": 100.0})
	Captains.order(start, ids[2], {"kind": "mine", "item": Economy.IRON_ORE, "system": start.galaxy.home_id})
	var saved := JSON.stringify(start.to_dict())
	var storage := store.storage.duplicate()
	var span := 6.0 * 3600.0

	var one := _copy_of(JSON.parse_string(saved) as Dictionary)
	_pass(one, store, span, span)
	var want := _future(one, store)

	store.storage = storage.duplicate()
	var many := _copy_of(JSON.parse_string(saved) as Dictionary)
	_pass(many, store, span, 1.0)
	var got := _future(many, store)
	_check("same future: one jump of six hours is many small steps", got == want, _diff(want, got))

	store.storage = storage.duplicate()
	var rng := Galaxy.make_rng(12345)
	var cuts: Array[float] = []
	for k in 20:
		cuts.append(rng.randf_range(1.0, span - 1.0))
	cuts.sort()
	var st := _copy_of(JSON.parse_string(saved) as Dictionary)
	var at := 0.0
	var phases := {}
	for cut in cuts:
		_pass(st, store, cut - at, 7.0)
		at = cut
		for c in st.captains:
			phases[(c["run"] as Dictionary).get("step", "idle")] = true
		st = _copy_of(st.to_dict())
	_pass(st, store, span - at, 7.0)
	var again := _future(st, store)
	_check("same future: saved and loaded at twenty moments", again == want, _diff(want, again))
	print("phases saved in: ", phases.keys())
	_check("same future: something happened", (one.captains[0]["runs"] as int) >= 5 and one.credits != 100000, "%d runs" % (one.captains[0]["runs"] as int))
	store.free()
	Tuning.g().econ_risk_base = 0.0


## What must be equal: credits, shelves, the crew with its logs, the ships and the storage.
func _future(st: GameState, store: Station) -> String:
	var d := JSON.parse_string(JSON.stringify(st.to_dict())) as Dictionary
	var crew := JSON.parse_string(JSON.stringify(d.get("captains", []))) as Array
	var ships: Array = []
	for e in st.hangar:
		ships.append([e["id"], e["state"], e["system"], e["station"], (e["snap"] as Dictionary).get("goods"), (e["sheet"] as Dictionary).get("blocks")])
	# The save writes a float with 15 digits: what the market keeps as an average price differs in the last one after a load.
	var digits := RegEx.create_from_string("(\\.\\d{9})\\d+")
	var shelves := digits.sub(JSON.stringify([st.market, st.sim.to_dict().get("econ")]), "$1", true)
	return JSON.stringify({"credits": st.credits, "shelves": shelves.md5_text(), "crew": crew, "ships": ships, "storage": store.storage})


func _diff(a: String, b: String) -> String:
	var k := 0
	while k < mini(a.length(), b.length()) and a[k] == b[k]:
		k += 1
	return "differ at %d: %s | %s" % [k, a.substr(maxi(k - 80, 0), 200), b.substr(maxi(k - 80, 0), 200)]
