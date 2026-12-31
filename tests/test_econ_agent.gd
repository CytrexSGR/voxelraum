extends SceneTree
## Economy for agents, package E9: the economy blocks of the observation (station, base, the events factory_waiting,
## order_filled, shipment_lost, supply_offer, the alerts factory_idle and port_order_stuck), the pull calls econ_station,
## econ_base, econ_known_prices, and a scripted agent (tools/agent_econ_probe.gd, no LLM) that trades and runs a foundry
## chain through the seat port in one game hour each.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_econ_agent.gd
## Optional: -- --only=<golden|wallhack|events|trade|chain|supplied>[,<more>]  and  -- --write-golden
## tools/run_tests.sh runs it as four shards in parallel (core = golden,wallhack,events; trade; chain; supplied): each hour of
## game time is 216 000 ticks, so one process doing all three hours was the long pole of the whole gate.
## (--write-golden rewrites tests/fixtures/obs_econ_seed1.json from the current game, then checks against it).

const Probe := preload("res://tools/agent_econ_probe.gd")
const GOLDEN := "res://tests/fixtures/obs_econ_seed1.json"
const SEED := 1

var _failed := 0
var _main: Main
var _scratch := ""
var _market_sys := -1
var _write_golden := false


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
	_scratch = OS.get_user_data_dir().path_join("econ_agent_saves")
	DirAccess.make_dir_recursive_absolute(_scratch)
	var only := ""   # "" = everything, else ",name,name," (a comma list of section names)
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--only="):
			only = "," + a.substr(7) + ","
		if a == "--write-golden":
			_write_golden = true
	# The market system next to home, the same one the chain loop uses.
	# S12: unboot puts back what boot found (the economy default or the VOXELRAUM_ECON override may be on, the raid timer is a knob), not fixed values.
	var tu := Tuning.g()
	var econ_was := tu.econ_enabled
	var raid_was := tu.raid_first_time
	tu.econ_enabled = not econ_was
	tu.raid_first_time = 321.0
	var m0 := await Probe.boot(self, SEED, -1, _scratch)
	_market_sys = Probe.market_next_to_home(m0)
	_check("setup: boot turns the economy on and the raids off", tu.econ_enabled and tu.raid_first_time > 1.0e8)
	await Probe.unboot(m0)
	_check("setup: unboot restores the previous economy switch and raid timer", tu.econ_enabled == (not econ_was) and tu.raid_first_time == 321.0,
			"%s %f" % [str(tu.econ_enabled), tu.raid_first_time])
	tu.econ_enabled = econ_was
	tu.raid_first_time = raid_was
	_check("setup: seed %d has a market system next to home" % SEED, _market_sys >= 0)
	if _market_sys >= 0:
		if only == "" or only.contains(",golden,"):
			await _boot()
			await _test_golden()
			await _free()
		if only == "" or only.contains(",wallhack,"):
			await _boot()
			await _test_wallhack()
			await _free()
			await _test_site_items()
		if only == "" or only.contains(",events,"):
			await _boot()
			await _test_events()
			await _free()
		if only == "" or only.contains(",trade,"):
			await _test_trade()
		if only == "" or only.contains(",chain,"):
			await _test_chain()
		if only == "" or only.contains(",supplied,"):
			await _test_chain_supplied()
	print("test_econ_agent: failed=", _failed)
	quit(1 if _failed > 0 else 0)


func _boot() -> void:
	_main = await Probe.boot(self, SEED, _market_sys, _scratch)
	_main.director.enabled = false


func _free() -> void:
	await Probe.unboot(_main)
	_main = null


func _f(v: Variant) -> float:
	if v is float:
		return v as float
	if v is int:
		var i := v as int
		return float(i)
	return 0.0


func _i(v: Variant) -> int:
	if v is int:
		return v as int
	if v is float:
		var f := v as float
		return int(f)
	return 0


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


## Same keys, same strings and bools, numbers within `tol`.
func _same(a: Variant, b: Variant, path: String, tol: float, out: Array[String]) -> void:
	if (a is float or a is int) and (b is float or b is int):
		if absf((a as float) - (b as float)) > tol:
			out.append("%s: %s vs %s" % [path, str(a), str(b)])
		return
	if a is Dictionary and b is Dictionary:
		var da := a as Dictionary
		var db := b as Dictionary
		for k: Variant in da:
			if not db.has(k):
				out.append("%s.%s: missing in golden" % [path, str(k)])
			else:
				_same(da[k], db[k], path + "." + str(k), tol, out)
		for k: Variant in db:
			if not da.has(k):
				out.append("%s.%s: missing in game" % [path, str(k)])
		return
	if a is Array and b is Array:
		var aa := a as Array
		var ab := b as Array
		if aa.size() != ab.size():
			out.append("%s: size %d vs %d" % [path, aa.size(), ab.size()])
			return
		for i in aa.size():
			_same(aa[i], ab[i], "%s[%d]" % [path, i], tol, out)
		return
	if typeof(a) != typeof(b) or a != b:
		out.append("%s: %s vs %s" % [path, str(a), str(b)])


## The first market station of the start system (its sid, as the observation names it).
func _market_station() -> String:
	var info := _main.state.galaxy.get_system(_market_sys)
	for e in SystemContent.describe(info, _main.state.galaxy).stations:
		if Market.site_of(_main.state, e) != null:
			return str(e["id"])
	return ""


func _obs() -> Observer:
	return Observer.of(_main)


# --- golden ---------------------------------------------------------------------------------------------

func _test_golden() -> void:
	var m := _main
	Probe.build_chain(m)
	var sid := _market_station()
	_check("golden: a market station is there", sid != "")
	m.seats.set_docked("local", sid)
	await _frames(120)
	var obs := _obs().observe("local")
	var round_trip: Variant = JSON.parse_string(JSON.stringify(obs))
	_check("golden: v stays 1 and the observation is JSON-safe", obs["v"] == 1 and round_trip is Dictionary)
	var live := {"station": (round_trip as Dictionary).get("station"), "base": (round_trip as Dictionary).get("base")}
	_check("golden: station and base blocks are present", live["station"] is Dictionary and live["base"] is Dictionary, str(live.keys()))
	if _write_golden:
		var f := FileAccess.open(ProjectSettings.globalize_path(GOLDEN), FileAccess.WRITE)
		f.store_string(JSON.stringify(live, "\t", true))
		f.close()
		print("golden: wrote ", GOLDEN)
	var gold: Variant = JSON.parse_string(FileAccess.get_file_as_string(GOLDEN))
	_check("golden: fixture present", gold is Dictionary)
	if gold is Dictionary:
		var diffs: Array[String] = []
		_same(live, gold, "obs", 0.101, diffs)
		_check("golden: matches obs_econ_seed1.json field by field", diffs.is_empty(), "\n  ".join(diffs.slice(0, 12)))
	if live["station"] is Dictionary:
		var st := live["station"] as Dictionary
		_check("golden: station block fields", st.has("id") and st.has("rows") and st["live"] == true and (st["rows"] as Array).size() > 0, str(st.keys()))
	if live["base"] is Dictionary:
		var b := live["base"] as Dictionary
		var kinds: Array[String] = []
		for f: Variant in b["factories"] as Array:
			kinds.append(str((f as Dictionary)["kind"]))
		_check("golden: base block lists the foundry and the port", kinds.has("foundry") and b.has("port"), str(b))
	_check("golden: item ids are German", _german_keys((live["base"] as Dictionary).get("storage", {}) as Dictionary))


func _german_keys(d: Dictionary) -> bool:
	for k: Variant in d:
		if not (str(k) in Economy.ITEMS):
			return false
	return true


# --- wallhack -------------------------------------------------------------------------------------------

func _test_wallhack() -> void:
	var m := _main
	var obs := _obs()
	var gal := m.state.galaxy
	# A system the seat never saw: no station of it is known, and the prices never name it.
	var far := -1
	var far_station := ""
	var covered := MarketReport.covered(m.state, Tuning.g().market_report_gates)
	for info in gal.systems:
		if far >= 0 or covered.has(info.id) or gal.route(_market_sys, info.id, m.state).size() <= 3:
			continue
		for e in SystemContent.describe(info, gal).stations:
			if Market.site_of(m.state, e) != null:
				far = info.id
				far_station = str(e["id"])
				break
	_check("wallhack: a far system with a market station exists", far >= 0)
	var r := obs.econ_station("local", far_station)
	_check("wallhack: econ_station of an unvisited system is unknown", r["known"] == false and not r.has("rows"), str(r))
	var seen_far := false
	for item: String in Economy.ITEMS:
		var p := obs.econ_known_prices("local", item)
		for row_key: String in ["buy_at", "sell_at"]:
			for row: Variant in p[row_key] as Array:
				if (row as Dictionary).get("system", -1) == far:
					seen_far = true
	_check("wallhack: econ_known_prices never names the unvisited system", not seen_far)
	# The market report brings the prices around the seat and its home without a visit: known, but not live.
	await _frames(300)
	var reported := ""
	for sys in covered:
		if sys == _market_sys or m.state.visited.has(sys):
			continue
		for e in SystemContent.describe(gal.get_system(sys), gal).stations:
			if reported == "" and Market.site_of(m.state, e) != null and Trade.refusal(m.state, e) == "":
				reported = str(e["id"])
	_check("wallhack: an unvisited system within the report's reach has a market station", reported != "")
	var rr := obs.econ_station("local", reported)
	_check("wallhack: a reported station is known and not live", rr["known"] == true and rr["live"] == false, str(rr))
	var named := false
	var shaped := true
	for item: String in Economy.ITEMS:
		var p := obs.econ_known_prices("local", item)
		for row_key: String in ["buy_at", "sell_at"]:
			for row: Variant in p[row_key] as Array:
				var d := row as Dictionary
				shaped = shaped and d.has_all(["station", "system", "price", "stock", "state", "age_s", "gates"])
				named = named or d["station"] == reported
	_check("wallhack: econ_known_prices names the reported station", named)
	_check("prices: every row carries station, system, price, stock, state, age_s and gates", shaped)
	var best := obs.econ_best_runs("local")
	var runs := best.get("runs", []) as Array
	var want := PriceBook.runs(EconView.of(m), "local", m.state.current_system, m.seats.local_seat().ship.goods_room(), m.state.credits, 5)
	_check("runs: econ_best_runs answers PriceBook.runs for the seat's ship", best.get("known", false) == true
		and not runs.is_empty() and runs.size() <= 5 and runs.size() == want.size()
		and (runs[0] as Dictionary)["sell_station"] == want[0]["sell_station"], str(best))
	_check("runs: an unknown seat gets an error", obs.econ_best_runs("agent:nobody").get("error", "") == "no_seat")
	# Prices become known only after the seat has been in the system.
	var near := obs.econ_station("local", _market_station())
	_check("wallhack: the station the seat flies in is known and live", near["known"] == true and near["live"] == true, str(near))
	# A seat of another owner is not a member of home: no base block, econ_base unknown, no factory alerts.
	var other := m.seats.add_seat("agent:stranger", PlayerSession.Kind.AGENT, "stranger")
	other.owner_id = "stranger"
	Probe.build_chain(m)
	await _frames(40)
	var eb := obs.econ_base("agent:stranger", "home")
	_check("wallhack: econ_base is unknown to a non-member", eb["known"] == false and not eb.has("storage"), str(eb))
	var ob := obs.observe("agent:stranger")
	_check("wallhack: a non-member observation has no base block", not ob.has("base"), str(ob.keys()))
	_check("wallhack: a non-member gets no factory alerts", not (ob["alerts"] as Array).has("factory_idle") and not (ob["alerts"] as Array).has("port_order_stuck"))
	var own := obs.econ_base("local", "home")
	_check("wallhack: the owner reads the base", own["known"] == true and own.has("factories"), str(own))
	_check("workshop: no queue, no key", not own.has("workshop"), str(own.keys()))
	m.station.workshop.jobs.append({"id": "shield_m:0:standard", "left_s": 3.5, "total_s": 20.0})
	var queue := obs.econ_base("local", "home").get("workshop", []) as Array
	_check("workshop: the owner reads the queue", queue.size() == 1 and (queue[0] as Dictionary)["left_s"] == 4, str(queue))
	m.station.workshop.jobs.clear()
	var nobody := obs.econ_station("agent:nobody", _market_station())
	_check("wallhack: an unknown seat gets an error", nobody.get("error", "") == "no_seat", str(nobody))


# --- the site's own items: agents see the market the player sees -----------------------------------------

## A station of a market system whose site sells an item beyond the station's background rows, as
## {"sys", "sid", "item"}; {} when the world has none. `ore` restricts it to ores.
func _site_only(st: GameState, ore: bool) -> Dictionary:
	for info in st.galaxy.systems:
		for e in SystemContent.describe(info, st.galaxy).stations:
			if Market.site_of(st, e) == null or Trade.refusal(st, e) != "":
				continue
			var plain := Market.trades(e)
			for it in Market.trades(e, st):
				if not plain.has(it) and Economy.ORE_ITEM.values().has(it) == ore:
					return {"sys": info.id, "sid": str(e["id"]), "item": it}
	return {}


func _test_site_items() -> void:
	var tu := Tuning.g()
	var was := tu.econ_enabled
	tu.econ_enabled = true
	var st := GameState.new_game(SEED)
	var goods := _site_only(st, false)
	var ores := _site_only(st, true)
	tu.econ_enabled = was
	_check("site items: the seed has a station that trades a good and one that trades an ore only through its site",
		not goods.is_empty() and not ores.is_empty(), "%s %s" % [goods, ores])
	for pick: Dictionary in [goods, ores]:
		if pick.is_empty():
			continue
		var m := await Probe.boot(self, SEED, pick["sys"] as int, _scratch)
		m.director.enabled = false
		var sid := pick["sid"] as String
		var item := pick["item"] as String
		var ns := m.npc_station_by_id(sid)
		m.seats.set_docked("local", sid)
		var rows := Observer.of(m).market("local", sid)
		var listed := false
		for r: Dictionary in rows.get("prices", []) as Array:
			listed = listed or r["item"] == item
		_check("site items: market lists %s" % item, listed, str(rows))
		var ctx := AutopilotCtx.new()
		ctx.main = m
		ctx.seat = m.seats.get_seat("local")
		ctx.ship = ctx.seat.ship
		var it := Intent.new()
		it.args = {"item": item}
		for x: GoSellExec in [GoSellExec.new(), GoBuyExec.new()]:
			_check("site items: %s takes the station for %s" % [x._cmd(), item], x._qualifies(ctx, ns, [item], it))
		ctx.ship.put_goods(item, 3.0)
		_check("site items: go_sell counts %s aboard as sellable there" % item, GoSellExec.new()._sellable_units(ctx, ns, [item]) >= 3.0)
		if Economy.ORE_ITEM.values().has(item):
			var block := -1
			for b: int in Economy.ORE_ITEM:
				if Economy.ORE_ITEM[b] == item:
					block = b
			_check("site items: mine knows the station takes %s" % item, MineExec._ores_of(m.state, ns).has(block))
		await Probe.unboot(m)


# --- events and alerts ----------------------------------------------------------------------------------

func _test_events() -> void:
	var m := _main
	var obs := _obs()
	var ev: Array[Dictionary] = []
	obs.event_added.connect(func(seat_id: String, e: Dictionary) -> void:
		if seat_id == "local":
			ev.append(e))
	# factory_waiting: a foundry with nothing to work on says what it misses; after ten minutes the alert is on.
	Probe.build_chain(m)
	await _frames(40)
	var waiting := _of_kind(ev, "factory_waiting")
	_check("events: factory_waiting names the missing item", waiting.size() >= 1 and str(waiting[0].get("item", "")) != "" and waiting[0].has("anchor"), str(ev))
	var calm := obs.observe("local")
	_check("events: no factory_idle alert at the start", not (calm["alerts"] as Array).has("factory_idle"))
	m.state.world_time += 700.0
	await _frames(40)
	var late := obs.observe("local")
	_check("events: factory_idle alert after ten minutes of waiting", (late["alerts"] as Array).has("factory_idle"), str(late["alerts"]))
	# port_order_stuck: a sell order with a surplus nobody takes for an hour.
	var e := Market.econ_of(m.state)
	_check("events: the economy is on", e != null)
	if e != null:
		(e.orders as Dictionary)["home"] = {Economy.ALLOY: {"side": "sell", "units": 0.0, "price": 1}}
		m.station.storage[Economy.ALLOY] = 40.0
		await _frames(40)
		var before := obs.observe("local")
		_check("events: no port_order_stuck at the start of an order", not (before["alerts"] as Array).has("port_order_stuck"), str(before["alerts"]))
		m.state.world_time += 3700.0
		await _frames(40)
		var stuck := obs.observe("local")
		_check("events: port_order_stuck after an hour without a fill", (stuck["alerts"] as Array).has("port_order_stuck"), str(stuck["alerts"]))
	# order_filled: a sell dispatch and its arrival pay out; the event carries units and credits.
	var n_before := _of_kind(ev, "order_filled").size()
	m.home_keeper.pickups_applied.emit("home", [{"item": Economy.ALLOY, "units": -10.0, "credits": 0, "shipment": 77}])
	m.home_keeper.pickups_applied.emit("home", [{"item": Economy.ALLOY, "units": 0.0, "credits": 1150, "shipment": 77}])
	await _frames(3)
	var filled := _of_kind(ev, "order_filled")
	_check("events: order_filled arrives once with units and credits", filled.size() == n_before + 1
		and filled[filled.size() - 1].get("credits", 0) == 1150 and absf(_f(filled[filled.size() - 1].get("units", 0.0)) - 10.0) < 0.2
		and filled[filled.size() - 1].get("item", "") == Economy.ALLOY, str(filled))
	# A buy order: the dispatch row charges (negative credits), the event still carries the amount as a positive number.
	m.home_keeper.pickups_applied.emit("home", [{"item": Economy.STEEL, "units": 0.0, "credits": -300, "shipment": 78}])
	m.home_keeper.pickups_applied.emit("home", [{"item": Economy.STEEL, "units": 20.0, "credits": 0, "shipment": 78}])
	await _frames(3)
	var bought := _of_kind(ev, "order_filled")
	_check("events: a buy order_filled has positive credits and side buy", bought.size() == filled.size() + 1
		and bought[bought.size() - 1].get("credits", 0) == 300 and bought[bought.size() - 1].get("side", "") == "buy", str(bought))
	# shipment_lost: the owner of the base hears it, with the cause.
	m.events.shipment_lost.emit(5, m.state.galaxy.home_id, Economy.ALLOY, 12.0, "raid", "home")
	await _frames(3)
	var lost := _of_kind(ev, "shipment_lost")
	_check("events: shipment_lost carries item, units, system and cause", lost.size() == 1 and lost[0].get("cause", "") == "raid"
		and lost[0].get("item", "") == Economy.ALLOY and str(lost[0].get("system", "")) != "", str(lost))
	# supply_offer: once per offer, when the seat docks where a supply is asked for.
	# Empty every shelf of every site: the sites turn short, and the faction stations ask for supplies.
	if e != null:
		for sid: int in e.sites.keys():
			var stock_d := ((e.site_state[sid] as Dictionary)["stock"]) as Dictionary
			for item: String in stock_d.keys():
				stock_d[item] = 0.0
	var found := _find_supply_station()
	_check("events: with empty shelves some station asks for a supply", found != "")
	if found != "":
		m.seats.set_docked("local", "")
		var n0 := _of_kind(ev, "supply_offer").size()
		m.seats.set_docked("local", found)
		await _frames(3)
		var offers := _of_kind(ev, "supply_offer")
		_check("events: supply_offer arrives when docking where a supply is asked for", offers.size() > n0 and offers[offers.size() - 1].has("uid")
			and offers[offers.size() - 1].has("item") and offers[offers.size() - 1].has("units"), str(offers))
		m.seats.set_docked("local", "")
		m.seats.set_docked("local", found)
		await _frames(3)
		_check("events: the same offer is not announced twice", _of_kind(ev, "supply_offer").size() == offers.size())


func _of_kind(ev: Array[Dictionary], kind: String) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for e in ev:
		if e.get("k", "") == kind:
			out.append(e)
	return out


## A station anywhere that has a supply offer now (the first by id), "" when there is none.
func _find_supply_station() -> String:
	var gal := _main.state.galaxy
	for info in gal.systems:
		for e in SystemContent.describe(info, gal).stations:
			var sid := str(e["id"])
			for o: Dictionary in _main.missions.offers(sid):
				if (o.get("kind", "") as String) == "supply":
					return sid
	return ""


# --- the scripted agent ---------------------------------------------------------------------------------

func _test_trade() -> void:
	var r := await Probe.run_trade(self, SEED, 1.0, _scratch)
	print(Probe.report_line("trade", r))
	_check("trade: the loop ran without an error", str(r.get("error", "")) == "", str(r.get("error", "")))
	# The loop stops at the first free phase after the hour, so a leg in flight finishes first (the probe cuts off at 1.5 h). With the
	# L6 economy defaults (seed 1) the game seconds read 3643.8 and 3718.9 on the branch and 3600.2 on main (docs/decisions.md L6):
	# the overshoot is a leg length, not load. The bound is the hour to the hour plus the longest plausible leg end (300 s).
	var gs := _f(r.get("game_s", 0.0))
	_check("trade: one game hour (the hour, then the leg in flight finishes: 3600 to 3900 s)", gs >= 3599.0 and gs < 3900.0, str(r.get("game_s", 0.0)))
	_check("trade: profit over the hour is positive", _i(r.get("profit", 0)) > 0, str(r.get("profit", 0)))
	_check("trade: commands only through the seat port, at a human pace (< 600 per hour)", _i(r.get("commands", 0)) > 0 and _i(r.get("commands", 0)) < 600, str(r.get("commands", 0)))
	_check("trade: the route crosses a gate by flying the handed-over ship", str(r.get("scope", "")).begins_with("cross-gate"), str(r.get("scope", "")))


func _test_chain() -> void:
	var r := await Probe.run_chain(self, SEED, 1.0, _scratch)
	print(Probe.report_line("chain", r))
	_check("chain: the loop ran without an error", str(r.get("error", "")) == "", str(r.get("error", "")))
	_check("chain: one game hour", absf(_f(r.get("game_s", 0.0)) - 3600.0) < 60.0, str(r.get("game_s", 0.0)))
	_check("chain: the foundry made alloy", _f(r.get("alloy_made", 0.0)) >= 1.0, str(r.get("alloy_made", 0.0)))
	_check("chain: profit over the hour is positive", _i(r.get("profit", 0)) > 0, str(r.get("profit", 0)))
	# No idle-share bound here: with the plain shelves (about 12 titanium a station) the foundry cannot be fed, whatever the agent
	# does; the bound lives in the supplied scene below.
	_check("chain: the provoked refusal comes back as a command event (ok=false)", str(r.get("refusal_events", "")).contains("sell:not_docked"), str(r.get("refusal_events", "")))


## The scene in which the foundry can be fed (a supplier keeps the source shelf full): the agent must keep it running.
func _test_chain_supplied() -> void:
	var r := await Probe.run_chain(self, SEED, 1.0, _scratch, false, true)
	print(Probe.report_line("chain_supplied", r))
	_check("chain supplied: the loop ran without an error", str(r.get("error", "")) == "", str(r.get("error", "")))
	_check("chain supplied: one game hour", absf(_f(r.get("game_s", 0.0)) - 3600.0) < 60.0, str(r.get("game_s", 0.0)))
	_check("chain supplied: the foundry idle share is under 20 %", _f(r.get("idle_share", 1.0)) < 0.20, str(r.get("idle_share", 1.0)))
	_check("chain supplied: the foundry made at least 400 alloy in the hour", _f(r.get("alloy_made", 0.0)) >= 400.0, str(r.get("alloy_made", 0.0)))
	_check("chain supplied: commands at a human pace (< 600 per hour)", _i(r.get("commands", 0)) > 0 and _i(r.get("commands", 0)) < 600, str(r.get("commands", 0)))
