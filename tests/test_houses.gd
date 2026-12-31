extends SceneTree
## Trading houses that send a buyer to his dock (docs/plan-sandbox-4-captains.md, lane C3): offers by seed, selling, the
## standing order at home and away, requests, the hull discount, the money limits, the save, the ship at the dock and the
## block in the Cargo tab.
## Run: godot --audio-driver Dummy --headless --fixed-fps 60 --path . --script tests/test_houses.gd

const DIR := "/tmp/voxelraum_test_houses/"
const HOUR := 3600.0

var _failed := 0
var _holder: Node3D
var _main: Main


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	StartScreen.shown = true
	_run.call_deferred()


func _run() -> void:
	_holder = Node3D.new()
	root.add_child(_holder)
	await process_frame
	_test_table()
	_test_offers()
	_test_sell()
	_test_rule()
	_test_rule_home_and_away()
	_test_request()
	_test_discount()
	_test_pump()
	_test_save()
	_test_creative()
	_test_balance()
	DirAccess.make_dir_recursive_absolute(DIR)
	SaveGame.dir_override = DIR
	await _test_ship_and_menu()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers ---------------------------------------------------------------------------------------

func _station(stock := {}) -> Station:
	var g := VoxelGrid.new(9, 3, 3)
	g.set_at(0, 0, 1, Blocks.CORE)
	for x in range(1, g.sx):
		g.set_at(x, 0, 1, Blocks.S_HULL)
	var s := Station.new()
	_holder.add_child(s)
	s.setup_station({"grid": g, "voxel_size": 1.0})
	s.storage.clear()
	for item: String in stock:
		s.storage[item] = float(stock[item] as int)
	return s


## Ticks a second at a time until a buyer is at the dock or `limit` seconds passed.
func _until_offer(st: GameState, home: Station, limit := 4.0 * HOUR) -> Dictionary:
	var end := st.world_time + limit
	while Houses.offer(st).is_empty() and st.world_time < end:
		st.world_time += 1.0
		Houses.tick(st, home)
	return Houses.offer(st)


func _name(st: GameState, id: String, standing: float) -> void:
	var list := st.houses.get("list", {}) as Dictionary
	list[id] = {"name": standing}
	st.houses["list"] = list


func _all_names(st: GameState, standing: float) -> void:
	for d in Houses.DEFS:
		_name(st, d["id"] as String, standing)


## An offer or a request as text, its time to a hundredth of a second (JSON keeps no more).
func _row(d: Dictionary) -> String:
	var out := d.duplicate()
	if out.has("until"):
		out["until"] = snappedf(out["until"] as float, 0.01)
	return var_to_str(out)


## Stations up to `gates` from home that trade `item`: [{"entry", "info"}].
func _shelves(st: GameState, item: String, gates: int) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for sys: int in PriceBook.reach(st, st.galaxy.home_id, gates):
		var info := st.galaxy.get_system(sys)
		for entry in SystemContent.describe(info, st.galaxy).stations:
			if Market.trades(entry, st).has(item) and Trade.refusal(st, entry) == "":
				out.append({"entry": entry, "info": info})
	return out


# --- the table -------------------------------------------------------------------------------------

func _test_table() -> void:
	var st := GameState.new_game(1)
	var all := Houses.all(st)
	_check("six named houses", all.size() == 6, str(all.size()))
	var factions := {}
	var free := 0
	var made := {}
	for id: int in Economy.RECIPES:
		for r: Dictionary in Economy.RECIPES[id]:
			for item: String in r["out"]:
				made[item] = true
	var tastes := true
	var start := 0
	for h in all:
		if (h["faction"] as String) == "":
			free += 1
		else:
			factions[h["faction"]] = true
		var wants := h["wants"] as Array
		tastes = tastes and wants.size() >= 4 and wants.size() <= 6 and wants.all(func(i: String) -> bool: return made.has(i))
		if wants.has(Economy.STEEL) or wants.has(Economy.PARTS):
			start += 1
	var trading := Factions.all().filter(func(f: FactionDef) -> bool: return not f.hostile)
	_check("one house per trading faction and two independent ones",
			trading.all(func(f: FactionDef) -> bool: return factions.has(f.id)) and factions.size() == 4 and free == 2,
			"%s %d" % [factions.keys(), free])
	_check("four to six goods each, all from factories", tastes)
	_check("steel and parts already have buyers", start >= 4, str(start))
	_check("nobody knows him at the start", all.all(func(h: Dictionary) -> bool: return (h["standing"] as int) == 0))
	_check("four words for the name", Houses.word(0) == "new" and Houses.word(25) == "a regular" and Houses.word(60) == "trusted"
			and Houses.word(100) == "family")


# --- offers ----------------------------------------------------------------------------------------

## The calls of `hours` hours as text rows.
func _calls(seed_value: int, hours: float) -> Array:
	var st := GameState.new_game(seed_value)
	var home := _station({Economy.STEEL: 2000, Economy.PARTS: 500})
	var rows: Array = []
	var seen := 0
	while st.world_time < hours * HOUR:
		st.world_time += 5.0
		Houses.tick(st, home)
		var o := Houses.offer(st)
		if not o.is_empty() and (st.houses["seq"] as int) != seen:
			seen = st.houses["seq"] as int
			rows.append({"t": st.world_time, "house": o["house"], "item": o["item"], "units": o["units"], "price": o["price"],
				"until": o["until"]})
	home.queue_free()
	return rows


func _test_offers() -> void:
	var a := _calls(1, 8.0)
	_check("a buyer comes every 20 to 40 minutes", a.size() >= 10 and a.size() <= 24, str(a.size()))
	_check("same seed, same calls", var_to_str(a) == var_to_str(_calls(1, 8.0)))
	_check("another seed, other calls", var_to_str(a) != var_to_str(_calls(2, 8.0)))
	var st := GameState.new_game(1)
	var first := a[0] as Dictionary
	_check("the first one not before 20 minutes", (first["t"] as float) >= Houses.EVERY_MIN_S
			and (first["t"] as float) <= Houses.EVERY_MAX_S + 5.0, str(first["t"]))
	var ok := true
	var why := ""
	for k in a.size():
		var o := a[k] as Dictionary
		var wants: Array = []
		for d in Houses.DEFS:
			if d["id"] == o["house"]:
				wants = d["wants"] as Array
		var value := Houses.value(st, o["item"] as String)
		var share := float(o["price"] as int) / value
		if not wants.has(o["item"]) or share > 1.25 + 0.5 / value or share < 0.9 or (o["units"] as int) < 1 \
				or (o["units"] as int) > Houses.LOT_MAX or absf((o["until"] as float) - (o["t"] as float) - 360.0) > 5.0:
			ok = false
			why = str(o)
		if k > 0:
			var gap := (o["t"] as float) - ((a[k - 1] as Dictionary)["t"] as float)
			if gap < Houses.EVERY_MIN_S - 5.0:
				ok = false
				why = "gap %.0f" % gap
	_check("taste, price around the value, a limited lot, six minutes", ok, why)
	var empty := _station()
	var none := GameState.new_game(1)
	_check("no buyer for an empty storage", _until_offer(none, empty).is_empty() and not Houses.met(none))
	var hostile := GameState.new_game(1)
	var home := _station({Economy.STEEL: 2000, Economy.PARTS: 500})
	for f: String in hostile.reputation.keys():
		hostile.reputation[f] = -100
	var came := {}
	for k in 200:
		hostile.world_time += Houses.EVERY_MAX_S
		hostile.houses.erase("offer")
		Houses.tick(hostile, home)
		var o := hostile.houses.get("offer", {}) as Dictionary
		if not o.is_empty():
			came[o["house"]] = true
	_check("a house of a hostile faction stays away", came.keys().all(func(id: String) -> bool: return id in ["quill", "marrow"])
			and not came.is_empty(), str(came.keys()))
	home.queue_free()
	empty.queue_free()


# --- selling ---------------------------------------------------------------------------------------

func _test_sell() -> void:
	var st := GameState.new_game(1)
	var home := _station({Economy.STEEL: 2000, Economy.PARTS: 500})
	var out := {}
	_check("nothing to sell without a buyer", Houses.sell(st, home, 10.0, out) == "No buyer is here" and out.is_empty())
	var o := _until_offer(st, home)
	var item := o["item"] as String
	var price := o["price"] as int
	var have := home.amount(item)
	var cr := st.credits
	_check("the offer says what he has", (o["have"] as int) == floori(have))
	st.current_system = st.galaxy.home_id + 1
	_check("not from away", Houses.sell(st, home, 10.0, out) != "" and home.amount(item) == have and st.credits == cr)
	st.current_system = st.galaxy.home_id
	var why := Houses.sell(st, home, 10.0, out)
	_check("ten units leave the storage for credits", why == "" and home.amount(item) == have - 10.0
			and st.credits == cr + 10 * price and (out["units"] as int) == 10 and (out["cr"] as int) == 10 * price, "%s %s" % [why, out])
	_check("fewer left to buy", (Houses.offer(st)["units"] as int) == (o["units"] as int) - 10)
	_check("the name grows", Houses.name_of(st, o["house"] as String) > 0.0)
	why = Houses.sell(st, home, 1000000.0, out)
	_check("sell all stops at what the buyer wants", why == "" and home.amount(item) == have - float(o["units"] as int)
			and st.credits == cr + (o["units"] as int) * price, "%s %s" % [why, out])
	_check("he leaves early once everything is bought", Houses.offer(st).is_empty() and not Houses.buyer(st).is_empty())
	st.world_time += 1.0
	var reports := Houses.tick(st, home)
	_check("one line says what he paid", Houses.buyer(st).is_empty() and reports.size() == 1
			and (reports[0]["text"] as String).contains("It paid %d Cr" % ((o["units"] as int) * price)), str(reports))
	# A storage that was emptied meanwhile sells nothing.
	var second := _until_offer(st, home)
	home.storage[second["item"]] = 0.0
	cr = st.credits
	_check("nothing is sold out of an empty pile", Houses.sell(st, home, 10.0, out) != "" and st.credits == cr)
	_check("the offer ends after six minutes", not second.is_empty())
	st.world_time = second["until"] as float
	_check("no offer past its time", Houses.offer(st).is_empty())
	reports = Houses.tick(st, home)
	_check("he says he bought nothing", reports.size() == 1 and (reports[0]["text"] as String).contains("bought nothing"),
			str(reports))
	# The same credits in one lot or in ten make the same name.
	var one := Houses._named(0.0, 10000)
	var ten := 0.0
	for k in 10:
		ten = Houses._named(ten, 1000)
	_check("the name does not depend on the lot size", absf(one - ten) < 0.001 and one > 10.0, "%f %f" % [one, ten])
	_check("slower the higher it is", Houses._named(80.0, 5000) - 80.0 < Houses._named(0.0, 5000))
	home.queue_free()


# --- the standing order ----------------------------------------------------------------------------

func _test_rule() -> void:
	var st := GameState.new_game(1)
	var home := _station({Economy.STEEL: 2000, Economy.PARTS: 500})
	_check("no rule for what no house buys", Houses.set_rule(st, Economy.IRON_ORE, 10.0, 1) != "" and Houses.rules(st).is_empty())
	_check("a rule is kept", Houses.set_rule(st, Economy.STEEL, 1990.0, 1) == ""
			and (Houses.rules(st)[Economy.STEEL] as Dictionary) == {"above": 1990.0, "price": 1})
	Houses.set_rule(st, Economy.PARTS, 0.0, 100000)   # a price nobody pays
	var steel := false
	for k in 40:
		st.world_time += Houses.EVERY_MAX_S
		st.houses["next_t"] = st.world_time
		Houses.tick(st, home)
		var o := st.houses.get("offer", {}) as Dictionary
		steel = steel or (not o.is_empty() and o["item"] == Economy.STEEL and (o["sold"] as int) > 0)
		st.houses.erase("offer")
	_check("the rule sells what lies above it", steel and home.amount(Economy.STEEL) == 1990.0, str(home.amount(Economy.STEEL)))
	_check("and nothing below its price", home.amount(Economy.PARTS) == 500.0, str(home.amount(Economy.PARTS)))
	_check("above -1 ends it", Houses.set_rule(st, Economy.STEEL, -1.0, 0) == "" and not Houses.rules(st).has(Economy.STEEL))
	home.queue_free()


func _run_rule(away: bool, hours: float) -> Array:
	var st := GameState.new_game(1)
	var home := _station({Economy.STEEL: 100000, Economy.PARTS: 100000})
	Houses.set_rule(st, Economy.STEEL, 50.0, 1)
	Houses.set_rule(st, Economy.PARTS, 50.0, 1)
	Houses.tick(st, home)
	var cr := st.credits
	if away:
		st.world_time += hours * HOUR
		Houses.tick(st, home)
	else:
		while st.world_time < hours * HOUR:
			st.world_time += 1.0
			Houses.tick(st, home)
	var out := [st.credits - cr, home.amount(Economy.STEEL), home.amount(Economy.PARTS), st.houses["seq"], st.houses["next_t"],
		var_to_str(st.houses.get("list", {}))]
	home.queue_free()
	return out


func _test_rule_home_and_away() -> void:
	var at_home := _run_rule(false, 6.0)
	var away := _run_rule(true, 6.0)
	_check("many small steps and one long one sell the same", var_to_str(at_home) == var_to_str(away), "%s %s" % [at_home, away])
	_check("and they did sell", (away[0] as int) > 0)
	var st := GameState.new_game(1)
	var home := _station({Economy.STEEL: 2000, Economy.PARTS: 500})
	Houses.tick(st, home)
	var cr := st.credits
	st.world_time += 10.0 * HOUR
	var reports := Houses.tick(st, home)
	var here := Houses.offer(st)
	_check("without a rule nothing is sold while he is away", st.credits == cr and home.amount(Economy.STEEL) == 2000.0
			and home.amount(Economy.PARTS) == 500.0 and reports.size() <= 1 and (reports.is_empty() or not here.is_empty()), str(reports))
	Houses.set_rule(st, Economy.STEEL, 0.0, 1)
	Houses.set_rule(st, Economy.PARTS, 0.0, 1)
	st.houses.erase("offer")
	st.world_time += 10.0 * HOUR
	reports = Houses.tick(st, home)
	_check("one line for all that was sold meanwhile", st.credits > cr and reports.any(func(r: Dictionary) -> bool:
		return (r["text"] as String).begins_with("While you were away")), str(reports))
	_check("no tick without a station", Houses.tick(st, null).is_empty())
	home.queue_free()


# --- requests --------------------------------------------------------------------------------------

func _until_request(st: GameState, home: Station) -> Dictionary:
	for k in 300:
		if not Houses.request(st).is_empty():
			break
		st.world_time += Houses.EVERY_MAX_S
		st.houses.erase("offer")
		# Seen at once: the call is due now.
		st.houses["next_t"] = st.world_time
		Houses.tick(st, home)
	return Houses.request(st)


func _test_request() -> void:
	var st := GameState.new_game(1)
	var home := _station({Economy.STEEL: 2000, Economy.PARTS: 500})
	var out := {}
	_check("nothing asked for at the start", Houses.deliver(st, home, 5.0, out) == "Nobody asks for anything")
	_check("no request below name 25", _until_request(st, home).is_empty())
	_all_names(st, 30.0)
	var r := _until_request(st, home)
	_check("from 25 a house leaves a request", not r.is_empty() and absf((r["until"] as float) - st.world_time - 3600.0) < 1.0, str(r))
	var item := r["item"] as String
	var value := Houses.value(st, item)
	_check("at more than the value, at most 1.4 times", (r["price"] as int) >= roundi(value)
			and (r["price"] as int) <= roundi(value * 1.4), "%s value %f" % [r, value])
	_check("and no offer with it", Houses.offer(st).is_empty())
	var id := r["house"] as String
	var had := Houses.name_of(st, id)
	var cr := st.credits
	var have := home.amount(item)
	_check("part of it is paid at once", Houses.deliver(st, home, 3.0, out) == "" and st.credits == cr + 3 * (r["price"] as int)
			and home.amount(item) == have - 3.0 and (Houses.request(st)["given"] as int) == 3, str(out))
	var why := Houses.deliver(st, home, 1000000.0, out)
	_check("the rest closes it", why == "" and Houses.request(st).is_empty() and (out["done"] as bool)
			and st.credits == cr + (r["units"] as int) * (r["price"] as int) and home.amount(item) == have - float(r["units"] as int),
			"%s %s" % [why, out])
	_check("and wins name", Houses.name_of(st, id) > had)
	# Missed: it costs a little, never more than it would have won.
	r = _until_request(st, home)
	id = r["house"] as String
	had = Houses.name_of(st, id)
	cr = st.credits
	have = home.amount(r["item"] as String)
	st.houses["next_t"] = INF
	st.world_time += 3601.0
	var reports := Houses.tick(st, home)
	var won := Houses._named(had, (r["units"] as int) * (r["price"] as int)) - had
	var lost := had - Houses.name_of(st, id)
	_check("a missed one costs a little of the name", lost > 0.0 and lost <= Houses.MISS_COST + 0.001 and lost <= won + 0.001
			and st.credits == cr and home.amount(r["item"] as String) == have and Houses.request(st).is_empty()
			and reports.any(func(row: Dictionary) -> bool: return (row["text"] as String).contains("stopped waiting")),
			"lost %f won %f %s" % [lost, won, reports])
	home.queue_free()


# --- the discount ----------------------------------------------------------------------------------

func _test_discount() -> void:
	var st := GameState.new_game(1)
	_name(st, "tovar", 59.0)
	_check("no discount below 60", Houses.discount(st, "shipwrights") == 0.0)
	_name(st, "tovar", 60.0)
	_check("from 60 a discount", Houses.discount(st, "shipwrights") > 0.0)
	_name(st, "tovar", 100.0)
	_check("at most 10 percent", is_equal_approx(Houses.discount(st, "shipwrights"), 0.1))
	_check("only at its faction", Houses.discount(st, "cranefolk") == 0.0 and Houses.discount(st, "") == 0.0)
	var slot := {"used": false, "faction": "shipwrights"}
	var rec := {"value": 10000.0}
	var f := Tuning.g().hull_new_factor * 10000.0
	_check("the hull price takes it", absi(HullMarket._price(st, slot, rec) - ceili(f * 0.9)) <= 1,
			str(HullMarket._price(st, slot, rec)))
	st.reputation["shipwrights"] = 90
	_check("with the allied discount never more than 15 percent", absi(HullMarket._price(st, slot, rec) - ceili(f * 0.85)) <= 1,
			str(HullMarket._price(st, slot, rec)))
	_name(st, "tovar", 0.0)
	_check("the allied discount alone as before", absi(HullMarket._price(st, slot, rec)
			- ceili(f * (1.0 - Tuning.g().hull_allied_discount))) <= 1)
	_name(st, "brakk", 100.0)
	_check("used hulls too", absi(HullMarket._price(st, {"used": true, "faction": "salvagers"}, rec)
			- ceili(10000.0 * Tuning.g().hull_used_factor * 0.9)) <= 1)


# --- no pump ---------------------------------------------------------------------------------------

func _test_pump() -> void:
	var goods: Array[String] = [Economy.STEEL, Economy.PARTS, Economy.ALLOY, Economy.CRYSTAL, Economy.SUPPLIES,
		Economy.MUNITIONS, Economy.ELECTRONICS, Economy.TITANIUM, Economy.IRIDIUM]
	var worst := 0.0
	var at := ""
	var most_units := 0
	for seed_value: int in [1, 2, 3, 4]:
		var st := GameState.new_game(seed_value)
		var stock := {}
		for item in goods:
			stock[item] = 100000
		var home := _station(stock)
		_all_names(st, 100.0)
		for k in 120:
			st.world_time += Houses.EVERY_MAX_S
			st.houses.erase("offer")
			st.houses.erase("request")
			st.houses["next_t"] = st.world_time
			Houses.tick(st, home)
			var o := Houses.offer(st)
			var price := 0
			var item := ""
			if not o.is_empty():
				price = o["price"] as int
				item = o["item"] as String
				most_units = maxi(most_units, o["units"] as int)
			elif not Houses.request(st).is_empty():
				price = Houses.request(st)["price"] as int
				item = Houses.request(st)["item"] as String
				most_units = maxi(most_units, Houses.request(st)["units"] as int)
			if item == "":
				continue
			for row in _shelves(st, item, 1):
				var share := float(price) / float(Market.buy_price(st, row["entry"] as Dictionary, row["info"] as SystemInfo, item))
				if share > worst:
					worst = share
					at = "%s %d seed %d" % [item, price, seed_value]
		home.queue_free()
	_check("nothing bought next door earns more than 1.35 times", worst > 0.0 and worst <= 1.35, "%f %s" % [worst, at])
	_check("a visit takes a limited lot", most_units > 0 and most_units <= Houses.LOT_MAX, str(most_units))
	# A shelf that is glutted next door pulls the price down, and what he paid there holds after the shelf has recovered.
	var st := GameState.new_game(1)
	var home := _station({Economy.PARTS: 100000})
	var rows := _shelves(st, Economy.PARTS, 1)
	var entry := rows[0]["entry"] as Dictionary
	var site := Market._held_site(st, entry, Economy.PARTS)
	var shelf: Dictionary = ((st.sim.econ.site_state[site.sid] as Dictionary)["stock"] as Dictionary) if site != null else {}
	var normal := shelf.get(Economy.PARTS, 0.0) as float
	shelf[Economy.PARTS] = 100000.0
	var cheap := Market.buy_price(st, entry, rows[0]["info"] as SystemInfo, Economy.PARTS)
	st.houses["next_t"] = st.world_time
	Houses.tick(st, home)
	var glut := Houses.offer(st)
	_check("a glut next door lowers what the house pays", site != null and not glut.is_empty()
			and (glut["price"] as int) <= floori(1.35 * cheap), "%s cheap %d" % [glut, cheap])
	Market.apply(st, entry, Economy.PARTS, -100.0)
	shelf[Economy.PARTS] = normal
	var paid := (st.market[Market.BOUGHT_KEY] as Dictionary)[Market._shelf_key(st, entry, Economy.PARTS)]["p"] as float
	st.houses.erase("offer")
	st.world_time += 1.0
	st.houses["next_t"] = st.world_time
	Houses.tick(st, home)
	var later := Houses.offer(st)
	_check("goods bought cheap there stay bounded", not later.is_empty() and (later["price"] as int) <= floori(1.35 * paid),
			"%s paid %f" % [later, paid])
	home.queue_free()


# --- save ------------------------------------------------------------------------------------------

func _test_save() -> void:
	var st := GameState.new_game(1)
	_check("an old save has no houses", GameState.from_dict(st.to_dict()).houses.is_empty() and Houses.offer(st).is_empty())
	var home := _station({Economy.STEEL: 2000, Economy.PARTS: 500})
	Houses.set_rule(st, Economy.CRYSTAL, 5.0, 3)
	_all_names(st, 40.0)
	_until_request(st, home)
	st.houses["next_t"] = st.world_time + 1.0
	var o := _until_offer(st, home)
	var out := {}
	Houses.sell(st, home, 5.0, out)
	var back := GameState.from_dict(JSON.parse_string(JSON.stringify(st.to_dict())) as Dictionary)
	_check("offer, request, rules and names come back", not o.is_empty()
			and var_to_str(Houses.offer(back)) == var_to_str(Houses.offer(st))
			and var_to_str(Houses.request(back)) == var_to_str(Houses.request(st))
			and Houses.rules(back).has(Economy.CRYSTAL) and Houses.all(back) == Houses.all(st),
			"%s / %s" % [Houses.offer(back), Houses.offer(st)])
	var twin := _station({Economy.STEEL: 2000, Economy.PARTS: 500})
	twin.storage = home.storage.duplicate()
	for k in 3 * 360:
		st.world_time += 10.0
		back.world_time += 10.0
		Houses.tick(st, home)
		Houses.tick(back, twin)
	_check("and both go on the same way", (st.houses["seq"] as int) == (back.houses["seq"] as int)
			and _row(Houses.offer(back)) == _row(Houses.offer(st)) and _row(Houses.request(back)) == _row(Houses.request(st))
			and st.credits == back.credits, "%s / %s" % [back.houses, st.houses])
	home.queue_free()
	twin.queue_free()


func _test_creative() -> void:
	var st := GameState.new_creative(1)
	st.credits = 0
	var home := _station({Economy.STEEL: 2000, Economy.PARTS: 500})
	var o := _until_offer(st, home)
	var out := {}
	_check("in creative a buyer comes and pays, no credits needed", not o.is_empty() and Houses.sell(st, home, 1.0, out) == ""
			and st.credits == (o["price"] as int))
	home.queue_free()


# --- balance ---------------------------------------------------------------------------------------

## A day at a station that makes 60 parts and 60 steel an hour, everything sold to the houses that can be, against the same
## units at the best market within two gates, an hour's make at a time.
func _day(seed_value: int, standing: float) -> Dictionary:
	var st := GameState.new_game(seed_value)
	var home := _station()
	_all_names(st, standing)
	var goods: Array[String] = [Economy.PARTS, Economy.STEEL]
	var made := {Economy.PARTS: 0.0, Economy.STEEL: 0.0}
	var sold := {Economy.PARTS: 0.0, Economy.STEEL: 0.0}
	var cr := {Economy.PARTS: 0, Economy.STEEL: 0}
	var requests := 0
	var visits := 0
	var seen := 0
	for minute in 24 * 60:
		st.world_time += 60.0
		for item in goods:
			home.storage[item] = home.amount(item) + 1.0
			made[item] = (made[item] as float) + 1.0
		Houses.tick(st, home)
		if (st.houses.get("seq", 0) as int) != seen:
			seen = st.houses["seq"] as int
			visits += 1
		var out := {}
		var o := Houses.offer(st)
		if not o.is_empty() and Houses.sell(st, home, 1000000.0, out) == "":
			sold[o["item"]] = (sold[o["item"]] as float) + float(out["units"] as int)
			cr[o["item"]] = (cr[o["item"]] as int) + (out["cr"] as int)
		var r := Houses.request(st)
		if not r.is_empty() and Houses.deliver(st, home, 1000000.0, out) == "":
			requests += 1 if (out["done"] as bool) else 0
			sold[r["item"]] = (sold[r["item"]] as float) + float(out["units"] as int)
			cr[r["item"]] = (cr[r["item"]] as int) + (out["cr"] as int)
	var houses := 0
	var market := 0.0
	var given := true
	for item in goods:
		houses += cr[item] as int
		given = given and is_equal_approx((made[item] as float) - home.amount(item), sold[item] as float)
		var best := 0.0
		var lot := 60.0
		for row in _shelves(st, item, 2):
			best = maxf(best, Market.batch_total(st, row["entry"] as Dictionary, row["info"] as SystemInfo, item, lot, false) / lot)
		market += best * (sold[item] as float)
	home.queue_free()
	return {"houses": houses, "market": market, "given": given, "visits": visits, "requests": requests, "sold": sold}


func _test_balance() -> void:
	var worst := 0.0
	var given := true
	var income := true
	for seed_value: int in [1, 2, 3, 4]:
		for standing: float in [0.0, 100.0]:
			var d := _day(seed_value, standing)
			var share := float(d["houses"] as int) / maxf(d["market"] as float, 1.0)
			print("  day seed %d name %d: houses %d Cr, same units at the market %d Cr (%.2f x), sold %s of 1440 each, %d calls, %d requests filled"
					% [seed_value, int(standing), d["houses"], roundi(d["market"] as float), share, d["sold"], d["visits"], d["requests"]])
			worst = maxf(worst, share)
			given = given and (d["given"] as bool)
			income = income and (d["houses"] as int) > 20000
	_check("over a day the houses pay at most 25 percent above the best market", worst > 0.0 and worst <= 1.25, "%f" % worst)
	_check("and only for what left the storage", given)
	_check("enough to be worth it", income)


# --- the ship at the dock and the Cargo tab ---------------------------------------------------------

func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _nodes(n: Node, out: Array[Node]) -> Array[Node]:
	out.append(n)
	for c in n.get_children():
		if not c.is_queued_for_deletion():
			_nodes(c, out)
	return out


func _texts() -> String:
	var out: Array[String] = []
	for n in _nodes(_main.station_menu._body, [] as Array[Node]):
		if n is Label:
			out.append((n as Label).text)
		elif n is Button:
			out.append("[%s]" % (n as Button).text)
	return "\n".join(out)


func _button(text: String) -> Button:
	for n in _nodes(_main.station_menu._body, [] as Array[Node]):
		if n is Button and (n as Button).text == text:
			return n as Button
	return null


func _buyer_ship() -> Ship:
	for s in _main.traffic.ships():
		var p := s.get_node_or_null("NpcPilot") as NpcPilot
		if p != null and p.house != "":
			return s
	return null


func _test_ship_and_menu() -> void:
	Main.boot_state = GameState.new_game(1)
	_main = (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(_main)
	current_scene = _main
	_main.traffic.use_worker = false
	await _frames(10)
	var st := _main.state
	var home := _main.station
	_main.station_menu.open_for("home")
	await _frames(2)
	_check("no block before the first buyer", not _texts().contains("buyer"), _texts())
	_main.station_menu.close()
	for item: String in home.storage.keys():
		home.storage[item] = 0.0
	home.storage[Economy.STEEL] = 600.0
	st.houses["next_t"] = st.world_time
	await _frames(70)
	var o := Houses.offer(st)
	_check("the running game brings a buyer", not o.is_empty(), str(st.houses))
	var ship := _buyer_ship()
	_check("his ship is in the home system", ship != null)
	if ship == null or o.is_empty():
		return
	var name := o["name"] as String
	_check("its marker names the house", NpcPilot.activity_of(ship).begins_with(name), NpcPilot.activity_of(ship))
	for k in 60:
		if NpcPilot.activity_of(ship).contains("buying"):
			break
		await _frames(60)
	_check("it docks", NpcPilot.activity_of(ship).contains("buying"), NpcPilot.activity_of(ship))
	var gap := ship.global_position.distance_to(home.global_position)
	_check("and stays at the dock", gap < 120.0, str(gap))
	_main.station_menu.open_for("home")
	await _frames(2)
	var text := _texts()
	_check("the Cargo tab shows who buys what at which price", text.contains("Buyer at the dock") and text.contains(name)
			and text.contains("up to %d" % (o["units"] as int)) and text.contains("%d Cr" % (o["price"] as int))
			and text.contains("market") and text.contains("left"), text)
	var cr := st.credits
	var steel := home.amount(Economy.STEEL)
	_button("Sell 10").pressed.emit()
	await _frames(2)
	_check("Sell 10 goes through the command", st.credits == cr + 10 * (o["price"] as int) and home.amount(Economy.STEEL) == steel - 10.0,
			"%d %f" % [st.credits - cr, steel - home.amount(Economy.STEEL)])
	_check("the name shows under the block", _texts().contains("Known to %s: new" % name), _texts())
	var boxes := _nodes(_main.station_menu._body, [] as Array[Node])
	var check: CheckBox = null
	var spins: Array[SpinBox] = []
	for n in boxes:
		if n is CheckBox:
			check = n as CheckBox
		elif n is SpinBox:
			spins.append(n as SpinBox)
	_check("a rule line with a box and two numbers", check != null and spins.size() == 2)
	if check != null and spins.size() == 2:
		spins[0].value = 400.0
		spins[1].value = 5.0
		check.button_pressed = true
		await _frames(2)
		_check("ticking it sets the rule", (Houses.rules(st).get(Economy.STEEL, {}) as Dictionary) == {"above": 400.0, "price": 5},
				str(Houses.rules(st)))
		for n in _nodes(_main.station_menu._body, [] as Array[Node]):
			if n is SpinBox:
				(n as SpinBox).value = 450.0
				break
		_check("a changed number changes the rule", ((Houses.rules(st).get(Economy.STEEL, {}) as Dictionary).get("above", 0.0) as float) == 450.0,
				str(Houses.rules(st)))
		for n in _nodes(_main.station_menu._body, [] as Array[Node]):
			if n is CheckBox:
				(n as CheckBox).button_pressed = false
				break
		await _frames(2)
		_check("unticking ends it", Houses.rules(st).is_empty(), str(Houses.rules(st)))
	_button("Sell all").pressed.emit()
	await _frames(70)
	_check("the buyer goes once he has all", Houses.offer(st).is_empty() and Houses.buyer(st).is_empty())
	_check("and the block waits for the next", _texts().contains("Next buyer expected soon"), _texts())
	await _frames(30)
	ship = _buyer_ship()
	_check("his ship leaves", ship == null or NpcPilot.activity_of(ship).contains("leaving"),
			"" if ship == null else NpcPilot.activity_of(ship))
	# A buyer he shoots at breaks off the deal.
	_main.station_menu.close()
	home.storage[Economy.STEEL] = 600.0
	st.houses["next_t"] = st.world_time
	ship = null
	for k in 60:
		await _frames(30)
		ship = _buyer_ship()
		if ship != null and not Houses.offer(st).is_empty() and NpcPilot.activity_of(ship).contains("docking"):
			break
	_check("the next buyer flies in", ship != null and not Houses.offer(st).is_empty())
	if ship != null:
		ship.last_hit_by = _main.player
		await _frames(120)
		_check("a buyer he shoots at flees and buys nothing more", Houses.offer(st).is_empty() and Houses.buyer(st).is_empty()
				and NpcPilot.activity_of(ship) == "fleeing", "%s %s" % [Houses.offer(st), NpcPilot.activity_of(ship)])
	# A request, delivered from the tab.
	st.houses["request"] = {"house": "tovar", "name": "House Tovar", "item": Economy.STEEL, "units": 20, "given": 0, "price": 15,
		"until": st.world_time + 1800.0}
	_main.station_menu.open_for("home")
	await _frames(2)
	_check("the open request is shown", _texts().contains("House Tovar asks for 20 Steel") and _button("Deliver") != null, _texts())
	cr = st.credits
	_button("Deliver").pressed.emit()
	await _frames(2)
	_check("Deliver goes through the command", st.credits == cr + 300 and Houses.request(st).is_empty())
	# Nothing of this in the lasting world.
	st.shared = {"v": 1}
	_main.station_menu.open_for("home")
	await _frames(2)
	_check("not in the lasting world", not _texts().contains("buyer") and not _texts().contains("Known to"), _texts())
	st.shared = {}
	_main.queue_free()
	await process_frame
