extends SceneTree
## E4 players and the flow (docs/plan-economy.md "E4 Players and the flow"): the trade port's home dispatch in `EconSim`,
## `EconLive.occupied`, live shipment freighters, staged losses, kill credit and escort rep, supply missions, `port.*`
## commands, the base save round trip and the bench scenario P.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_econ_flow.gd

const TICK_S := 10.0

var _failed := 0
var _scratch := "user://e4-scratch"


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	StartScreen.shown = true
	_run.call_deferred()


func _run() -> void:
	await process_frame
	_test_set_orders()
	_test_home_sell()
	_test_home_buy()
	_test_home_buy_not_twice()
	_test_home_limits()
	_test_home_save_round_trip()
	await _test_live()
	await _test_two_systems()
	await _test_leave_mid_hop()
	await _test_staged_loss()
	await _test_safe_roll_and_rep()
	await _test_ambush_beaten_off()
	await _test_leave_after_ambush()
	await _test_buy_into_full_storage()
	await _test_kill_credit()
	await _test_home_offers_and_pickups()
	await _test_commands_and_tab()
	await _test_save_orders()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers ------------------------------------------------------------------------------------------

func _sim(seed_value: int) -> FactionSim:
	return FactionSim.fresh(Galaxy.generate(seed_value, Factions.all()), Factions.all())


func _now(k: int) -> float:
	return float(k + 1) * TICK_S + 0.5 * TICK_S


func _offer(sim: FactionSim, rows: Dictionary, credits := -1.0) -> Dictionary:
	var o := {"sys": sim.galaxy.home_id, "rows": rows}
	if credits >= 0.0:
		o["credits"] = credits
	return {"home": o}


## Steps ticks [from, to) with `offers` only at tick `from`; collects every pickup entry of base "home".
func _run_ticks(sim: FactionSim, from: int, to: int, offers: Dictionary) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for k in range(from, to):
		var r := sim.econ.step(sim, {"now": _now(k), "home_offers": offers if k == from else {}})
		for e: Dictionary in (r["pickups"] as Dictionary).get("home", []) as Array:
			out.append(e)
	return out


## Puts 150 units above target into every producer of `item` (a fresh economy sits at target, nothing is spare).
func _overstock(e: EconSim, item: String) -> void:
	for sid: int in e._producers[item] as Array[int]:
		((e.site_state[sid] as Dictionary)["stock"] as Dictionary)[item] = (e.sites[sid] as EconSiteDef).targets[item] as float + 150.0


## Empties `item` at every site that needs it (a sell row only goes to a site below its target).
func _drain(e: EconSim, item: String) -> void:
	for sid: int in e.sites:
		if (e._needs[sid] as Array[String]).has(item):
			((e.site_state[sid] as Dictionary)["stock"] as Dictionary)[item] = 0.0


func _item_wanted(sim: FactionSim) -> String:
	# an item some site near home eats (the first in ITEMS order that a site eats)
	for it in Economy.ITEMS:
		for sid: int in sim.econ.sites:
			if sid != sim.galaxy.home_id and (sim.econ.sites[sid] as EconSiteDef).eaten_rate(it) > 0.0:
				return it
	return ""


# --- tests ----------------------------------------------------------------------------------------------

func _test_set_orders() -> void:
	var sim := _sim(1)
	var e := sim.econ
	e.set_orders("home", {Economy.STEEL: {"side": "sell", "units": 5.0, "price": 3}, "nonsense": {"side": "sell", "units": 1.0, "price": 0},
		Economy.PARTS: {"side": "hold", "units": 1.0, "price": 0}, Economy.ALLOY: {"side": "buy", "units": -4.0, "price": -2}})
	var o := e.orders.get("home", {}) as Dictionary
	_check("set_orders keeps valid rows only", o.size() == 2 and o.has(Economy.STEEL) and o.has(Economy.ALLOY), str(o))
	_check("set_orders clamps units and price at 0", (o[Economy.ALLOY] as Dictionary)["units"] == 0.0 and (o[Economy.ALLOY] as Dictionary)["price"] == 0, str(o))
	e.set_orders("home", {})
	_check("set_orders with no rows erases the base", not e.orders.has("home"))


func _test_home_sell() -> void:
	var sim := _sim(1)
	var e := sim.econ
	var start_stock := 0.0
	var item := Economy.STEEL
	_drain(e, item)
	var pk := _run_ticks(sim, 0, 1, _offer(sim, {item: {"side": "sell", "units": 60.0, "price": 0}}))
	_check("sell row dispatches one shipment of the base at once", pk.size() == 1 and (pk[0]["units"] as float) < 0.0 and pk[0]["credits"] == 0, str(pk))
	var s: Dictionary = {}
	for x in e.shipments:
		if x.get("base", "") == "home":
			s = x
	_check("the shipment is a home shipment (base, side, owner, route from the base system)", not s.is_empty() and s["side"] == "sell" and s["owner"] == "home" and (s["route"] as Array[int])[0] == sim.galaxy.home_id, str(s))
	_check("pickup names the shipment", not s.is_empty() and pk[0]["shipment"] == s["id"])
	var later := _run_ticks(sim, 1, 400, {})
	var paid := 0
	for p in later:
		paid += p["credits"] as int
	_check("goods paid once on arrival (credits > 0, one pickup, no units)", later.size() == 1 and paid > 0 and later[0]["units"] == 0.0 and later[0]["shipment"] == s.get("id", -1), str(later))
	var led := e.ledger()[item] as Dictionary
	_check("sell is booked as traded", (led["traded"] as float) >= 1.0, str(led))


func _test_home_buy() -> void:
	var sim := _sim(1)
	var e := sim.econ
	var item := Economy.STEEL
	_overstock(e, item)
	var rich := _run_ticks(sim, 0, 1, _offer(sim, {item: {"side": "buy", "units": 30.0, "price": 0}}, 1.0e6))
	var spent := 0
	for p in rich:
		spent += p["credits"] as int
	_check("buy row is charged at dispatch (negative credits, no units)", rich.size() == 1 and spent < 0 and rich[0]["units"] == 0.0, str(rich))
	var later := _run_ticks(sim, 1, 400, {})
	var got := 0.0
	for p in later:
		got += p["units"] as float
	_check("goods arrive in the base once, no second charge", later.size() == 1 and got > 0.0 and later[0]["credits"] == 0, str(later))
	var poor := _sim(1)
	_overstock(poor.econ, item)
	var none := _run_ticks(poor, 0, 1, _offer(poor, {item: {"side": "buy", "units": 30.0, "price": 0}}, 0.0))
	_check("a base without credits buys nothing", none.is_empty(), str(none))
	var short := _sim(1)
	_overstock(short.econ, item)
	_drain(short.econ, item)
	var wait := _run_ticks(short, 0, 1, _offer(short, {item: {"side": "buy", "units": 30.0, "price": 0}}, 1.0e6))
	_check("the port buys no surplus while a site still lacks the item", wait.is_empty(), str(wait))


## The offer is rebuilt from the storage alone: what is already flying home must not be ordered again.
func _test_home_buy_not_twice() -> void:
	var sim := _sim(1)
	var e := sim.econ
	var item := _item_wanted(sim)
	_overstock(e, item)
	var offer := _offer(sim, {item: {"side": "buy", "units": 30.0, "price": 0}}, 1.0e6)
	var first := _run_ticks(sim, 0, 1, offer)
	var again := _run_ticks(sim, 1, 2, offer)
	var flying := 0.0
	for x in e.shipments:
		if str(x.get("base", "")) == "home" and x["item"] == item:
			flying += x["units"] as float
	_check("a buy order in flight is not dispatched again", first.size() == 1 and again.is_empty() and flying <= 30.0, "%d %d flying=%.0f" % [first.size(), again.size(), flying])
	_overstock(e, item)
	e._outbound.clear()   # the nearest producers may have no free freighter left, which is not the point here
	var more := _run_ticks(sim, 2, 3, _offer(sim, {item: {"side": "buy", "units": 30.0 + flying, "price": 0}}, 1.0e6))
	_check("and what the order asks for beyond that still goes out", more.size() == 1, str(more))


func _test_home_limits() -> void:
	var sim := _sim(1)
	var item := Economy.STEEL
	_drain(sim.econ, item)
	var none := _run_ticks(sim, 0, 1, _offer(sim, {item: {"side": "sell", "units": 60.0, "price": 100000}}))
	_check("a min price above the market sells nothing", none.is_empty(), str(none))
	var sim2 := _sim(1)
	var rows := {}
	for it in Economy.ITEMS:
		_drain(sim2.econ, it)
		rows[it] = {"side": "sell", "units": 90.0, "price": 0}
	var many := _run_ticks(sim2, 0, 1, _offer(sim2, rows))
	var open := 0
	for x in sim2.econ.shipments:
		if x.get("base", "") == "home":
			open += 1
	_check("at most HOME_OPEN_MAX shipments of one base are open", open <= EconSim.HOME_OPEN_MAX and open >= 1, "open=%d pk=%d" % [open, many.size()])
	var sim3 := _sim(1)
	_drain(sim3.econ, item)
	var r1 := _run_ticks(sim3, 0, 1, _offer(sim3, {item: {"side": "sell", "units": 0.4, "price": 0}}))
	_check("below the load floor nothing dispatches", r1.is_empty())


func _test_home_save_round_trip() -> void:
	var sim := _sim(1)
	_drain(sim.econ, Economy.STEEL)
	_run_ticks(sim, 0, 2, _offer(sim, {Economy.STEEL: {"side": "sell", "units": 60.0, "price": 0}}))
	var d := sim.econ.to_dict()
	var back := EconSim.from_dict(JSON.parse_string(JSON.stringify(d)) as Dictionary, sim.galaxy, sim.econ._owners, sim.econ.t)
	var homes := 0
	for x in back.shipments:
		if x.get("base", "") == "home":
			homes += 1
	_check("a home shipment survives the save (route end need not be a site)", homes == 1, "homes=%d" % homes)
	_check("round trip keeps the fingerprint", back.fingerprint() == sim.econ.fingerprint())


# --- live (MpBoot) ------------------------------------------------------------------------------------

func _boot() -> Main:
	Tuning.g().econ_enabled = true
	var m := await MpBoot.boot(self, 1, "home", _scratch)
	m.traffic.use_worker = false   # blueprints are built in the call, no thread to wait for
	m.director.enabled = false   # the test steps the economy and the live sync by hand
	return m


func _end(m: Main) -> void:
	await MpBoot.free_main(m)
	Tuning.g().econ_enabled = false


func _ship_at(m: Main, at: Vector3) -> Ship:
	return m.spawn_ship_here(Blueprints.player(), 1, Transform3D(Basis.IDENTITY, at))


## Two sites with a faction owner, neither the home system.
func _two_sites(m: Main) -> Array[int]:
	var e := m.state.sim.econ
	var out: Array[int] = []
	var ids: Array[int] = []
	for k: int in e.sites.keys():
		ids.append(k)
	ids.sort()
	for sid in ids:
		if sid != m.state.galaxy.home_id and Factions.get_def(e._owners.get(sid, "") as String) != null:
			out.append(sid)
			if out.size() == 2:
				break
	return out


## A shipment on hop 1 (in the home system) from site a to site b, entered a second ago, leaving in `leave_in` seconds.
func _synthetic(m: Main, roll: bool, leave_in: float, side := "") -> int:
	var e := m.state.sim.econ
	var two := _two_sites(m)
	var now := m.state.world_time
	var id := 9000 + e.shipments.size()
	var route: Array[int] = [two[0], m.state.galaxy.home_id, two[1]]
	var sh := {"id": id, "item": Economy.STEEL, "units": 40.0, "owner": e._owners[two[0]] as String, "from_sid": two[0], "to_sid": two[1],
		"route": route, "hop": 1, "enter": now - 1.0, "leave": now + leave_in, "in": true, "roll": roll}
	e._insert(sh)
	e._book(sh, 1.0)
	return id


func _has_shipment(m: Main, id: int) -> bool:
	for x in m.state.sim.econ.shipments:
		if (x["id"] as int) == id:
			return true
	return false


func _roll(e: EconSim, id: int) -> bool:
	for x in e.shipments:
		if (x["id"] as int) == id:
			return x["roll"] as bool
	return false


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _test_live() -> void:
	var m := await _boot()
	var home := m.state.galaxy.home_id
	var occ := EconLive.occupied(m)
	_check("occupied: the local seat holds the home system", occ.size() == 1 and (occ.get(home, PackedStringArray()) as PackedStringArray) == PackedStringArray(["local"]), str(occ))
	var bot := _ship_at(m, Vector3(300, 0, 0))
	m.seats.add_seat("agent:e4", PlayerSession.Kind.AGENT, "e4")
	m.seats.set_ship("agent:e4", bot)
	occ = EconLive.occupied(m)
	_check("occupied: a second seat joins the same system", occ.size() == 1 and (occ[home] as PackedStringArray).size() == 2, str(occ))
	var id := _synthetic(m, false, 60.0)
	var now := m.state.world_time
	m.traffic.sync_shipments(m.state.sim.econ, now, {})
	_check("freighter: none in an unoccupied system", m.traffic.shipment_ids().is_empty())
	m.director.sync_live(now)
	await _frames(30)
	_check("freighter: one slot per shipment in the occupied system", m.traffic.shipment_ids() == [id], str(m.traffic.shipment_ids()))
	var fs := m.traffic.shipment_ship(id)
	_check("freighter: the ship carries the shipment id", fs != null and fs.has_meta("shipment_id") and fs.get_meta("shipment_id") == id)
	m.director.sync_live(now + 0.6)
	_check("freighter: syncing again does not duplicate it", m.traffic.shipment_ids() == [id] and m.traffic.shipment_ship(id) == fs)
	var snapshot := m.state.sim.econ.fingerprint()
	m.director.sync_live(now + 1.2)
	_check("freighter: a safe hop leaves the economy untouched", m.state.sim.econ.fingerprint() == snapshot and _has_shipment(m, id))
	# Past the hop: the slot is retired, the sim still holds the shipment (no double arrival).
	m.traffic.sync_shipments(m.state.sim.econ, now + 400.0, EconLive.occupied(m))
	_check("freighter: retired when the hop is over", m.traffic.shipment_ids().is_empty())
	_check("freighter: the sim still owns the shipment", _has_shipment(m, id))
	await _end(m)


## Two occupied systems (a fake `occupied` result): each system's own Traffic keeps the freighter of the shipment whose hop is
## in that system and none of the other's.
func _test_two_systems() -> void:
	var m := await _boot()
	var e := m.state.sim.econ
	var home := m.state.galaxy.home_id
	var two := _two_sites(m)
	var id_a := _synthetic(m, false, 60.0)   # hop 1 in the home system
	var now := m.state.world_time
	var other := two[1]
	var route_b: Array[int] = [two[0], other, home]
	var sh := {"id": id_a + 1, "item": Economy.IRON_ORE, "units": 30.0, "owner": e._owners[two[0]] as String, "from_sid": two[0], "to_sid": home,
		"route": route_b, "hop": 1, "enter": now - 1.0, "leave": now + 60.0, "in": true, "roll": false}
	e._insert(sh)
	e._book(sh, 1.0)
	var def2 := SystemDef.new()
	def2.info = m.state.galaxy.get_system(other)
	var tr2 := Traffic.new()
	tr2.use_worker = false
	m.add_child(tr2)
	tr2.populate(m.system, def2, m.state)
	var occ := {home: PackedStringArray(["local"]), other: PackedStringArray(["agent:e4"])}
	m.traffic.sync_shipments(e, now, occ)
	tr2.sync_shipments(e, now, occ)
	await _frames(30)
	_check("two systems: the home system keeps its own freighter only", m.traffic.shipment_ids() == [id_a], str(m.traffic.shipment_ids()))
	_check("two systems: the other system keeps its own freighter only", tr2.shipment_ids() == [id_a + 1], str(tr2.shipment_ids()))
	_check("two systems: each freighter carries its shipment id", m.traffic.shipment_ship(id_a) != null and tr2.shipment_ship(id_a + 1) != null)
	tr2.sync_shipments(e, now, {home: PackedStringArray(["local"])})
	_check("two systems: a system that is no longer occupied drops its freighter", tr2.shipment_ids().is_empty() and m.traffic.shipment_ids() == [id_a])
	tr2.queue_free()
	await _end(m)


## The seat leaves in the middle of a hop: the freighter goes, the sim keeps the one shipment untouched (no second arrival, no
## spare or loss event), and coming back within the same hop gives one freighter again, not two.
func _test_leave_mid_hop() -> void:
	var m := await _boot()
	var e := m.state.sim.econ
	var home := m.state.galaxy.home_id
	var id := _synthetic(m, false, 60.0)
	var now := m.state.world_time
	var occ := EconLive.occupied(m)
	m.traffic.sync_shipments(e, now, occ)
	await _frames(30)
	_check("leave: the freighter flies while occupied", m.traffic.shipment_ids() == [id])
	var before := e.fingerprint()
	var n_before := e.shipments.size()
	var ev := m.traffic.sync_shipments(e, now + 5.0, {})
	_check("leave: the freighter is gone once the system is empty", m.traffic.shipment_ids().is_empty() and ev.is_empty(), str(ev))
	_check("leave: the sim still holds exactly that one shipment, untouched", e.fingerprint() == before and e.shipments.size() == n_before and _has_shipment(m, id))
	ev = m.traffic.sync_shipments(e, now + 10.0, {})
	_check("leave: syncing an empty system again emits nothing", ev.is_empty())
	var back := m.traffic.sync_shipments(e, now + 20.0, occ)
	await _frames(30)
	_check("leave: coming back in the same hop gives one freighter", m.traffic.shipment_ids() == [id] and back.is_empty(), str(m.traffic.shipment_ids()))
	var count := 0
	for x in e.shipments:
		if (x["id"] as int) == id:
			count += 1
	_check("leave: still one shipment in the sim (no double arrival)", count == 1 and e.fingerprint() == before)
	_check("leave: home system id is unchanged", m.state.galaxy.home_id == home)
	await _end(m)


func _test_staged_loss() -> void:
	var m := await _boot()
	var e := m.state.sim.econ
	var id := _synthetic(m, true, 60.0)
	var now := m.state.world_time
	m.director.sync_live(now)
	await _frames(30)
	var fs := m.traffic.shipment_ship(id)
	var amb := m.traffic.ambush_ships(id)
	_check("staged loss: a pair of pirates is spawned", fs != null and amb.size() == Traffic.AMBUSH_PAIR, "%d" % amb.size())
	var ok := not amb.is_empty()
	for a in amb:
		ok = ok and a.faction_id == "pirates"
	_check("staged loss: the ambushers are pirates", ok)
	_check("staged loss: nothing is decided before the freighter dies", _has_shipment(m, id))
	if fs != null:
		fs.destroy()
	await _frames(3)
	_check("staged loss: the freighter's death loses the shipment once", not _has_shipment(m, id) and e._pending_losses.size() == 1
			and e._pending_losses[0]["cause"] == "pirates", str(e._pending_losses))
	await _end(m)


func _test_safe_roll_and_rep() -> void:
	var m := await _boot()
	var e := m.state.sim.econ
	var id := _synthetic(m, true, 20.0)
	var now := m.state.world_time
	m.director.sync_live(now)
	await _frames(30)
	var fs := m.traffic.shipment_ship(id)
	_check("spare: a freighter with a loss roll is staged", fs != null and m.traffic.ambush_ships(id).size() == Traffic.AMBUSH_PAIR)
	var rep0 := m.seats.record.rep("pirates")
	var fac := (e._owners[_two_sites(m)[0]]) as String
	var before := m.seats.record.rep(fac)
	# An ambusher is damaged by the local seat: it counts as engaged.
	var amb := m.traffic.ambush_ships(id)
	if not amb.is_empty():
		amb[0].last_hit_by = m.player
		m.traffic._engage_t = 0.0
		var slot := m.traffic._ship_slots[id] as Dictionary
		(slot["engaged"] as Dictionary)["local"] = true
	m.director.sync_live(now + 17.0)   # leave - 2.5 s is 17.5 s: not yet
	_check("spare: not before leave - 2.5 s", _roll(e, id))
	m.director.sync_live(now + 18.0)
	_check("spare: the roll is cleared at leave - 2.5 s", not _roll(e, id))
	m.director.sync_live(now + 18.6)
	_check("spare: and it stays cleared", _has_shipment(m, id) and not _roll(e, id))
	# The hop ends with the freighter alive: reputation for the engaged owner, once.
	m.director.sync_live(now + 400.0)
	_check("escort rep: +rep_escort_hop with the freighter's faction for the engaged owner",
			m.seats.record.rep(fac) == mini(before + Tuning.g().rep_escort_hop, GameState.REP_MAX), "%d -> %d" % [before, m.seats.record.rep(fac)])
	m.director.sync_live(now + 401.0)
	_check("escort rep: not a second time", m.seats.record.rep(fac) == mini(before + Tuning.g().rep_escort_hop, GameState.REP_MAX))
	_check("escort rep: other factions are untouched", m.seats.record.rep("pirates") == rep0)
	await _end(m)


## Both ambushers shot down: the freighter is safe at once, also when the player leaves long before it departs.
func _test_ambush_beaten_off() -> void:
	var m := await _boot()
	var e := m.state.sim.econ
	var id := _synthetic(m, true, 600.0)
	var now := m.state.world_time
	m.director.sync_live(now)
	await _frames(30)
	var amb := m.traffic.ambush_ships(id)
	_check("beaten off: a pair is staged", amb.size() == Traffic.AMBUSH_PAIR, "%d" % amb.size())
	if amb.size() == Traffic.AMBUSH_PAIR:
		amb[0].destroy()
		await _frames(3)
		_check("beaten off: one ambusher left, the roll still stands", _roll(e, id))
		amb[1].destroy()
		await _frames(3)
		_check("beaten off: all ambushers dead, the shipment is spared", _has_shipment(m, id) and not _roll(e, id))
	await _end(m)


## The player leaves in the middle of a hop: the escort reputation is earned once the ambush he fought is over, not
## while the ambushers still fly.
func _test_leave_after_ambush() -> void:
	for beaten: bool in [true, false]:
		var tag := "leave after ambush" if beaten else "leave during ambush"
		var m := await _boot()
		var e := m.state.sim.econ
		var id := _synthetic(m, true, 600.0)
		var fac := (e._owners[_two_sites(m)[0]]) as String
		var before := m.seats.record.rep(fac)
		var now := m.state.world_time
		m.director.sync_live(now)
		await _frames(30)
		var amb := m.traffic.ambush_ships(id)
		_check(tag + ": a pair is staged", amb.size() == Traffic.AMBUSH_PAIR, "%d" % amb.size())
		if amb.size() != Traffic.AMBUSH_PAIR:
			await _end(m)
			continue
		((m.traffic._ship_slots[id] as Dictionary)["engaged"] as Dictionary)["local"] = true
		if beaten:
			for a in amb:
				a.destroy()
			await _frames(3)
		m.director.sync_live(now + 1.0)
		m.traffic.clear()   # what a jump does: Traffic.populate of the next system drops every slot
		m.director.sync_live(now + 2.0)
		var want := mini(before + Tuning.g().rep_escort_hop, GameState.REP_MAX) if beaten else before
		_check(tag + (": the escort reputation is his" if beaten else ": no reputation"), m.seats.record.rep(fac) == want,
				"%d -> %d, want %d" % [before, m.seats.record.rep(fac), want])
		# Back in the same hop and to its end: nothing is paid twice.
		await _frames(30)
		m.director.sync_live(now + 700.0)
		_check(tag + ": and no second time", m.seats.record.rep(fac) == want, "%d, want %d" % [m.seats.record.rep(fac), want])
		await _end(m)


## Goods bought for home that find no room on arrival are paid back for the share that does not fit.
func _test_buy_into_full_storage() -> void:
	var m := await _boot()
	var e := m.state.sim.econ
	var st := m.station
	st._counts[Blocks.TRADE_PORT] = 1
	var item := Economy.STEEL
	_overstock(e, item)
	st.storage[item] = 0.0
	st.set_factory_keep(item, 0.0)
	e.set_orders("home", {item: {"side": "buy", "units": 30.0, "price": 0}})
	m.seats.record.add_credits(1000000)
	var rich := m.seats.record.credits()
	m.director._econ_tick(_now(0))
	var price := rich - m.seats.record.credits()
	var bought := 0.0
	for x in e.shipments:
		if str(x.get("base", "")) == "home":
			bought += x["units"] as float
	_check("full storage: a load is bought and paid", price > 0 and bought > 10.0, "%d for %.0f" % [price, bought])
	st.storage[item] = st.capacity() - 10.0
	for k in range(1, 400):
		m.director._econ_tick(_now(k))
	var back := m.seats.record.credits() - (rich - price)
	var want := roundi(float(price) * (bought - 10.0) / maxf(bought, 1.0))
	_check("full storage: what fits is stored", absf(st.amount(item) - st.capacity()) < 0.01, "%.1f of %.1f" % [st.amount(item), st.capacity()])
	_check("full storage: the rest is paid back", absi(back - want) <= 1, "refund %d, want %d of %d" % [back, want, price])
	await _end(m)


func _test_kill_credit() -> void:
	var m := await _boot()
	var e := m.state.sim.econ
	var id := _synthetic(m, false, 60.0)
	var now := m.state.world_time
	m.director.sync_live(now)
	await _frames(30)
	var fs := m.traffic.shipment_ship(id)
	if fs == null:
		_check("kill: a freighter exists", false)
		await _end(m)
		return
	var fac := fs.faction_id
	var rep0 := m.seats.record.rep(fac)
	fs.last_hit_by = m.player
	fs.destroy()
	await _frames(3)
	_check("kill: the shipment is lost as a player loss", not _has_shipment(m, id) and e._pending_losses.size() == 1 and e._pending_losses[0]["cause"] == "player", str(e._pending_losses))
	_check("kill: reputation -rep_freighter_kill, once", fac == "" or m.seats.record.rep(fac) == maxi(rep0 - Tuning.g().rep_freighter_kill, GameState.REP_MIN), "%d -> %d" % [rep0, m.seats.record.rep(fac)])
	var crates := 0
	var worth := 0.0
	for n in m.get_tree().root.find_children("*", "LootContainer", true, false):
		crates += 1
		worth += (n as LootContainer).total()
	_check("kill: the cargo drops as a crate worth the loot share", crates == 1 and absf(worth - 40.0 * Tuning.g().econ_player_loot_share) < 0.01, "%d crates, %f" % [crates, worth])
	_check("kill: the crate lasts LIFETIME_S", crates == 1 and absf((m.get_tree().root.find_children("*", "LootContainer", true, false)[0] as LootContainer).life_left - LootContainer.LIFETIME_S) < 5.0)
	await _end(m)


func _test_home_offers_and_pickups() -> void:
	var m := await _boot()
	var e := m.state.sim.econ
	var st := m.station
	_check("offers: none without orders", m.director.home_offers().is_empty())
	e.set_orders("home", {Economy.STEEL: {"side": "sell", "units": 20.0, "price": 0}})
	_check("offers: none without a trade port", m.director.home_offers().is_empty())
	st._counts[Blocks.TRADE_PORT] = 1
	st.storage[Economy.STEEL] = 100.0
	st.set_factory_keep(Economy.STEEL, 0.0)
	var o := m.director.home_offers()
	var row: Dictionary = ((o.get("home", {}) as Dictionary).get("rows", {}) as Dictionary).get(Economy.STEEL, {})
	_check("offers: a sell row offers the storage above the level", row.get("side") == "sell" and absf((row["units"] as float) - 80.0) < 0.01, str(o))
	_check("offers: the offer names the home system and the wallet", (o["home"] as Dictionary)["sys"] == m.state.galaxy.home_id and (o["home"] as Dictionary).has("credits"))
	st.set_factory_keep(Economy.STEEL, 50.0)
	row = (((m.director.home_offers()["home"] as Dictionary)["rows"]) as Dictionary)[Economy.STEEL]
	_check("offers: the keep floor wins over a lower level", absf((row["units"] as float) - 50.0) < 0.01, str(row))
	e.set_orders("home", {Economy.CRYSTAL: {"side": "buy", "units": 30.0, "price": 0}})
	st.storage[Economy.CRYSTAL] = 10.0
	row = (((m.director.home_offers()["home"] as Dictionary)["rows"]) as Dictionary)[Economy.CRYSTAL]
	_check("offers: a buy row asks for the gap to the level", row["side"] == "buy" and absf((row["units"] as float) - 20.0) < 0.01, str(row))
	# Pickups: attached station.
	var st0 := st.amount(Economy.STEEL)
	var cr0 := m.seats.record.credits()
	var r := m.home_keeper.apply_pickups("home", [{"item": Economy.STEEL, "units": -30.0, "credits": 0, "shipment": 1}, {"item": Economy.STEEL, "units": 0.0, "credits": 250, "shipment": 1}])
	_check("pickups: storage down and credits up, once", absf(st.amount(Economy.STEEL) - (st0 - 30.0)) < 0.01 and m.seats.record.credits() == cr0 + 250
			and absf((r["units"] as float) + 30.0) < 0.01 and r["credits"] == 250, str(r))
	_check("pickups: storage never goes below 0", m.home_keeper.apply_pickups("home", [{"item": Economy.STEEL, "units": -1.0e6, "credits": 0, "shipment": 2}])["units"] != 0.0 and st.amount(Economy.STEEL) == 0.0)
	_check("pickups: another base is ignored", (m.home_keeper.apply_pickups("elsewhere", [{"item": Economy.STEEL, "units": 5.0, "credits": 5, "shipment": 3}])["credits"] as int) == 0 and st.amount(Economy.STEEL) == 0.0)
	# Pickups while the player is away: the keeper's own station.
	m.home_keeper.station = st
	m.station = null
	var cr1 := m.seats.record.credits()
	var r2 := m.home_keeper.apply_pickups("home", [{"item": Economy.CRYSTAL, "units": 7.0, "credits": 0, "shipment": 4}, {"item": Economy.CRYSTAL, "units": 0.0, "credits": -40, "shipment": 4}])
	m.station = st
	_check("pickups: applied to the kept station while away", absf(st.amount(Economy.CRYSTAL) - 17.0) < 0.01 and m.seats.record.credits() == cr1 - 40, str(r2))
	# Notifications: a loss goes to the audience only.
	var heard: Array[String] = []
	m.events.notify.connect(func(t: String, _l: int, _a: String) -> void: heard.append(t))
	var loss := {"id": 5, "sid": 1, "item": Economy.STEEL, "units": 12.0, "cause": "pirates", "base_id": "home"}
	m.director._notify_loss(loss)
	_check("notify: the owner of the base hears of its loss", heard.size() == 1 and heard[0].begins_with("Shipment lost"), str(heard))
	heard.clear()
	m.director._notify_loss({"id": 6, "sid": 1, "item": Economy.STEEL, "units": 12.0, "cause": "pirates", "base_id": "agent:someone"})
	_check("notify: a loss of somebody else's base is not announced", heard.is_empty(), str(heard))
	await _end(m)


func _test_commands_and_tab() -> void:
	var m := await _boot()
	var e := m.state.sim.econ
	var cmds := Commands.of(m)
	var st := m.station
	_check("port: commands registered", cmds.has_command("port.set_order") and cmds.has_command("port.clear_order"))
	var set_args := {"base": "home", "item": Economy.STEEL, "side": "sell", "units": 30.0, "price": 5}
	var ok := MpContract.expect(self, cmds, "local", "port.set_order", set_args, "refused")
	_check("port: refused without a trade port", ok and not e.orders.has("home"))
	st._counts[Blocks.TRADE_PORT] = 1
	ok = MpContract.expect(self, cmds, "local", "port.set_order", set_args, "ok")
	_check("port: set_order writes the economy's order", ok and (e.orders["home"] as Dictionary)[Economy.STEEL] == {"side": "sell", "units": 30.0, "price": 5}, str(e.orders))
	var outsider := m.seats.add_seat("agent:zz", PlayerSession.Kind.AGENT, "zz")
	outsider.owner_id = "agent:someone_else"
	ok = MpContract.expect(self, cmds, "agent:zz", "port.set_order", set_args, "not_allowed")
	_check("port: a non-member is refused", ok)
	ok = MpContract.expect(self, cmds, "local", "port.set_order", {"base": "home", "item": "nope", "side": "sell", "units": 1.0, "price": 0}, "bad_args")
	_check("port: an unknown item is bad_args", ok)
	ok = MpContract.expect(self, cmds, "local", "port.set_order", {"base": "home", "item": Economy.STEEL, "side": "swap", "units": 1.0, "price": 0}, "bad_args")
	_check("port: an unknown side is bad_args", ok)
	ok = MpContract.expect(self, cmds, "local", "port.set_order", {"base": "home", "item": Economy.STEEL, "side": "sell", "units": -1.0, "price": 0}, "bad_args")
	_check("port: negative units are bad_args", ok)
	ok = MpContract.expect(self, cmds, "agent:zz", "port.clear_order", {"base": "home", "item": Economy.STEEL}, "not_allowed")
	_check("port: clear by a non-member is refused", ok and e.orders.has("home"))
	ok = MpContract.expect(self, cmds, "local", "port.clear_order", {"base": "home", "item": Economy.STEEL}, "ok")
	_check("port: clear_order removes it (and the base entry when empty)", ok and not e.orders.has("home"), str(e.orders))
	_check("port: fuzzed set_order args never crash", MpContract.fuzz_args(cmds, "port.set_order", 200) == 0)
	_check("port: fuzzed clear_order args never crash", MpContract.fuzz_args(cmds, "port.clear_order", 200) == 0)
	# The tab.
	_check("tab: the menu lists Port at home with a port", StationMenu.tabs_for({}, "home", true).has("Port") and not StationMenu.tabs_for({}, "home").has("Port"))
	_check("tab: available with port and economy", PortTab.available(m))
	var body := VBoxContainer.new()
	root.add_child(body)
	var tab := PortTab.build(body, st, m)
	var row := tab.get_node("Order_%s" % Economy.STEEL)
	var log: Array = []
	cmds.executed.connect(func(_seat: String, cmd: String, _args: Dictionary, res: CmdResult, origin: String) -> void: log.append([cmd, res.code, origin]))
	(row.get_node("Sell") as Button).pressed.emit()
	_check("tab: Sell submits port.set_order with origin ui", log.size() == 1 and log[0] == ["port.set_order", "ok", "ui"], str(log))
	_check("tab: and changes the economy's order", (e.orders["home"] as Dictionary)[Economy.STEEL]["side"] == "sell" and (e.orders["home"] as Dictionary)[Economy.STEEL]["units"] == PortTab.DEFAULT_UNITS)
	(row.get_node("UnitsPlus") as Button).pressed.emit()
	_check("tab: + raises the level one step", (e.orders["home"] as Dictionary)[Economy.STEEL]["units"] == PortTab.DEFAULT_UNITS + PortTab.UNITS_STEP)
	(row.get_node("Buy") as Button).pressed.emit()
	_check("tab: Buy flips the side and keeps the level", (e.orders["home"] as Dictionary)[Economy.STEEL]["side"] == "buy" and (e.orders["home"] as Dictionary)[Economy.STEEL]["units"] == PortTab.DEFAULT_UNITS + PortTab.UNITS_STEP)
	(row.get_node("PricePlus") as Button).pressed.emit()
	_check("tab: $+ raises the price limit", (e.orders["home"] as Dictionary)[Economy.STEEL]["price"] == PortTab.PRICE_STEP)
	_check("tab: the order label reads the order", PortTab.order_text((e.orders["home"] as Dictionary)[Economy.STEEL] as Dictionary).begins_with("Buy up to"), PortTab.order_text((e.orders["home"] as Dictionary)[Economy.STEEL] as Dictionary))
	(row.get_node("Clear") as Button).pressed.emit()
	_check("tab: Clear removes it", not e.orders.has("home") and log.back()[0] == "port.clear_order")
	_check("tab: the summary line", PortTab.summary(e) == "")
	Tuning.g().econ_enabled = false
	_check("tab: gone with the economy off", not PortTab.available(m))
	body.queue_free()
	await _end(m)


func _test_save_orders() -> void:
	var m := await _boot()
	var e := m.state.sim.econ
	e.set_orders("home", {Economy.STEEL: {"side": "sell", "units": 30.0, "price": 5}})
	var d := m.state.to_dict()
	var back := GameState.from_dict(JSON.parse_string(JSON.stringify(d)) as Dictionary)
	var orders: Dictionary = {}
	if back != null and back.sim != null:
		back.sim._bind_econ()
		orders = back.sim.econ.orders if back.sim.econ != null else {}
	_check("save: the orders of the base survive a JSON round trip", orders.has("home") and (orders["home"] as Dictionary)[Economy.STEEL]["side"] == "sell"
			and (orders["home"] as Dictionary)[Economy.STEEL]["price"] == 5, str(orders))
	await _end(m)
