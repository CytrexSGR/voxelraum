extends SceneTree
## S11 player-economy safety (docs/plan-sandbox-track.md row S11, layer B9): no closed loop over mission rewards (1.3-1.5 x base
## price x ring factor, `mission_board.gd` deliver / resupply / supply) plus trade can make unbounded profit, and prices stay inside the clamp.
## Everything is deterministic: a fixed seed, a real `GameState` with the economy on, the economy stepped like the bench (sim tick, then
## the econ tick), and a scripted greedy trader in the style of bot-v1 that every decision picks the plan with the best expected
## credits per game second out of: a trade leg, a goods mission (accept at the giver, buy at the cheapest station, hand in), a haul.
## Numbers (measured, see decisions.md 2026-12-13 S11) set the band; the structural checks do not depend on them.
## Run: tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_econ_loop.gd
##      [-- --hours=<h> --seed=<n> --report --arm=<name> --set=<knob>:<value>]   (defaults: the gate values; --report prints the per-hour credits;
##      `--arm=v3` applies the overrides of `data/lab/knobs.json` arms.v3, `--set` one more knob, both before the first world is made, so the same bot plays the
##      economy-on defaults: `-- --arm=v3 --set=econ_sink_tau_h:0.25`)
## The bot sizes a trade leg by what it can PAY: the batch total along the stock curve (spread plus price walk) must fit the purse. Sizing by the spot price
## alone (units = credits / spot) made Trade.buy refuse the leg and the bot ban the station for an hour (b1-income, docs/plan-income.md), which looked like an
## economy that pays a poor player a third of a rich one.

const SEED := 7
## Game hours the gate run plays. The laptop measurement of the decisions entry used 24 (`-- --hours=24`).
var hours := 8.0
const HOP_S := 240.0
const DOCK_S := 60.0
const REACH := 3
const CAP := 100.0
## A trader's purse at the start of the loop runs: enough for one goods mission (the 500-credit new-game start cannot buy one).
const POOR_CREDITS := 5000
## Mission kinds a goods trader can do (no combat, no scan).
const GOODS_KINDS: Array[String] = ["deliver", "resupply", "supply"]
## Reward factor per kind (mission_board.gd:293, :500, :537).
const REWARD_F := {"deliver": 1.5, "resupply": 1.4, "supply": 1.3}
## Bounds the loop run asserts, set from the 24 h laptop measurement (decisions.md 2026-12-13 S11: honest bot 15.2k cr/h with a
## per-hour maximum of 32k; the drain trader of that time made 9.5k cr/h over 8 h, today it finds no job to fill): about 1.6 x the measured rate, a regression pin and no design target.
## `CAPITAL_MAX` is the largest allowed ratio of a rich bot's rate to a poor one's (profit must come from the cargo hold and the
## board, not from the purse). It stays 1.5: the 3.5 an earlier switch-on branch needed hid a test-bot sizing defect (see above), not an economy that
## favours capital. The second half of a run earns more than the first (the economy drifts away from its warm start, X1/X3
## are red): that ratio is printed, not gated.
const MAX_CR_PER_H := 25000.0
const MAX_DRAIN_CR_PER_H := 15000.0
## The drain trader tries its sites this often.
const DRAIN_STEP_S := 600.0
const CAPITAL_MAX := 1.5

var _failed := 0
var _report := false
var _holder: Node3D
var _state: GameState
var _board: MissionBoard
var _events: WorldEvents
var _ship: Ship
var _stations_cache: Dictionary = {}
var _t := 0.0
var _ctx_defence: Dictionary = {}
var _rep: Dictionary = {}
var _was_econ := false
var _was_cargo := false
var _legs: Array[Dictionary] = []
var _price_min_ratio := INF
var _price_max_ratio := 0.0
var _price_checks := 0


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
	var seed_v := SEED
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--hours="):
			hours = a.substr(8).to_float()
		elif a.begins_with("--seed="):
			seed_v = a.substr(7).to_int()
		elif a == "--report":
			_report = true
		elif a.begins_with("--arm="):
			var arm := ((LabKnobs.schema().get("arms", {}) as Dictionary).get(a.substr(6), {}) as Dictionary)
			if arm.is_empty():
				print("FAIL arm ", a.substr(6), " is not in data/lab/knobs.json")
				quit(1)
				return
			var ra := LabKnobs.apply({"tuning": arm.get("tuning", {})})
			if ra.has("error"):
				print("FAIL arm error ", ra["error"])
				quit(1)
				return
			print("  arm ", a.substr(6), " applied")
		elif a.begins_with("--set="):
			var kv := a.substr(6).split(":")
			if kv.size() != 2:
				print("FAIL --set wants knob:value, got ", a)
				quit(1)
				return
			var val: Variant = (kv[1] == "true") if (kv[1] == "true" or kv[1] == "false") else kv[1].to_float()
			var rs := LabKnobs.apply({"tuning": {kv[0]: val}})
			if rs.has("error"):
				print("FAIL --set error ", rs["error"])
				quit(1)
				return
			print("  set ", kv[0], " = ", val)
	var tu := Tuning.g()
	_was_econ = tu.econ_enabled
	_was_cargo = tu.unlimited_hold
	tu.econ_enabled = true
	tu.unlimited_hold = false
	_test_price_envelope(seed_v)
	_test_reward_envelope(seed_v)
	_test_loop_probe(seed_v)
	_test_bot(seed_v)
	tu.econ_enabled = _was_econ
	tu.unlimited_hold = _was_cargo
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- world ---------------------------------------------------------------------------------------------------------

func _boot(seed_v: int, credits: int) -> void:
	_stations_cache.clear()
	_legs.clear()
	_t = 0.0
	if _holder != null:
		_holder.queue_free()
	_holder = Node3D.new()
	root.add_child(_holder)
	_state = GameState.new_game(seed_v)
	_state.credits = credits
	_state.world_time = 0.0
	_events = WorldEvents.new()
	if _board != null:
		_board.queue_free()
	_board = MissionBoard.new()
	root.add_child(_board)
	_board.bind(_state, _events)
	var g := VoxelGrid.new(16, 8, 12)
	for z in 12:
		for x in 16:
			g.set_at(x, 0, z, Blocks.S_HULL)
	g.set_at(0, 0, 0, Blocks.CORE)
	_ship = Ship.new()
	_holder.add_child(_ship)
	_ship.setup_ship({"grid": g, "voxel_size": 0.5, "cockpit": Vector3(1, 3, 1)}, 0)
	_ship.cargo_cap = CAP
	_board.ship_override = _ship
	_ctx_defence = SimBench.home_defence(5, false)
	_rep.clear()
	for d in Factions.all():
		if not d.hostile:
			_rep[d.id] = _state.rep(d.id)


## Steps the sim and the economy to world time `to`, in sim ticks (the bench loop: advance, then the econ tick half a tick later).
func _advance(to: float) -> void:
	var tick := Tuning.g().sim_tick_s
	while _t + tick <= to + 0.0001:
		_t += tick
		_state.world_time = _t
		var ctx := {"home_defence": _ctx_defence, "home_external": false, "player_system": -1, "rep": _rep.duplicate(), "pirate_level": 0}
		_state.sim.advance(_t, ctx)
		_state.sim.econ_tick({"now": _t + 0.5 * tick, "home_offers": {}})
	_state.world_time = to


func _stations(sid: int) -> Array[Dictionary]:
	if not _stations_cache.has(sid):
		var out: Array[Dictionary] = []
		for e in SystemContent.describe(_state.galaxy.get_system(sid), _state.galaxy).stations:
			out.append(e)
		_stations_cache[sid] = out
	return _stations_cache[sid] as Array[Dictionary]


func _traders(sid: int) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for e in _stations(sid):
		if Market.site_of(_state, e) != null or not Market.trades(e, _state).is_empty():
			out.append(e)
	return out


## Min and max of the clamp: the mid price of `item` in `info` at any stock, with and without a shortage.
func _mid_bounds(info: SystemInfo, item: String) -> Vector2:
	var base := Economy.BASE_PRICE.get(item, 0.0) as float
	var ring_f := 1.0 + 0.15 * maxf(0.0, float((Economy.ORE_RING.get(item, 0) as int) - info.ring))
	var lo := base * ring_f * 0.6
	var hi := base * ring_f * 1.6 * Market.SHORTAGE_FACTOR
	if info.type == SystemInfo.Type.MINING_BELT and Market._ORES.has(item):
		lo *= 0.85
		hi *= 0.85
	return Vector2(lo, hi)


# --- prices stay inside the clamp ----------------------------------------------------------------------------------

func _test_price_envelope(seed_v: int) -> void:
	_boot(seed_v, 100000)
	var econ := _state.sim.econ
	var half := Tuning.g().market_spread * 0.5
	var n := 0
	var bad := 0
	var worst := ""
	for info in _state.galaxy.systems:
		for e in _traders(info.id):
			var site := Market.site_of(_state, e)
			for item in Market.trades(e, _state):
				var b := _mid_bounds(info, item)
				var target := Market._target_of(_state, e, item)
				for mult: float in [0.0, 0.1, 0.5, 1.0, 3.0, 50.0]:
					if site != null and site.targets.has(item) and not Tuning.g().econ_legacy_price_items.has(item):
						((econ.site_state[site.sid] as Dictionary)["stock"] as Dictionary)[item] = target * mult
					else:
						_state.market[e["id"] as String] = {"t": _state.world_time, "stock": {item: target * mult}}
					var mid := Market.mid_price(_state, e, info, item)
					var buy := Market.buy_price(_state, e, info, item)
					var sell := Market.sell_price(_state, e, info, item)
					n += 1
					var ok := mid >= b.x * 0.999 and mid <= b.y * 1.001
					# buy = mid x (1 + half - standing) x war factor (<= 1.2), rounded up; sell = mid x (1 - half + standing), rounded down.
					ok = ok and float(buy) <= mid * (1.0 + half) * Market.WAR_BUY_FACTOR + 1.0 and float(sell) <= mid * (1.0 - half + 0.10) + 0.001
					ok = ok and sell <= buy and buy >= 1
					if not ok:
						bad += 1
						if worst == "":
							worst = "%s %s x%.1f mid %.2f in [%.2f, %.2f] buy %d sell %d" % [e["id"], item, mult, mid, b.x, b.y, buy, sell]
					_price_min_ratio = minf(_price_min_ratio, mid / maxf(b.x, 1.0e-9))
					_price_max_ratio = maxf(_price_max_ratio, mid / maxf(b.y, 1.0e-9))
	print("  price envelope: %d (station, item, stock) points, %d outside; mid/lo min %.3f, mid/hi max %.3f" % [n, bad, _price_min_ratio, _price_max_ratio])
	_check("prices: %d points over every station and six stock levels stay inside the clamp (mid 0.6..1.6 x base x ring, shortage 1.5, spread, war 1.2)" % n, n > 100 and bad == 0, worst)


## Rewards are 1.3-1.5 x the buy price, so they sit under the same envelope times the factor.
func _test_reward_envelope(seed_v: int) -> void:
	_boot(seed_v, 100000)
	var econ := _state.sim.econ
	# Push every held item of every site to its lowest stock (highest price) so the rewards are at their ceiling.
	for sid: int in econ.sites:
		var st := (econ.site_state[sid] as Dictionary)["stock"] as Dictionary
		for it: String in st:
			st[it] = 0.0
	var n := 0
	var bad := 0
	var worst := ""
	var best_ratio := 0.0
	for ep in 3:
		_state.world_time = float(ep) * Tuning.g().mission_refresh_s
		for info in _state.galaxy.systems:
			for e in _stations(info.id):
				for o in _board.offers(e["id"] as String):
					var kind := o["kind"] as String
					if not GOODS_KINDS.has(kind):
						continue
					n += 1
					var item := o["item"] as String
					var units := o["units"] as float
					var dinfo := _state.galaxy.get_system(o["system"] as int) if kind != "deliver" else info
					var hi := _mid_bounds(dinfo, item).y * (1.0 + Tuning.g().market_spread * 0.5) * Market.WAR_BUY_FACTOR
					var cap_cr := (REWARD_F[kind] as float) * hi * units + 1.0
					best_ratio = maxf(best_ratio, float(o["reward_cr"] as int) / cap_cr)
					if float(o["reward_cr"] as int) > cap_cr:
						bad += 1
						if worst == "":
							worst = "%s %s %s %d cr for %.0f units, cap %.0f" % [o["uid"], kind, item, o["reward_cr"] as int, units, cap_cr]
	print("  reward envelope: %d goods offers (3 epochs, every stock at 0), %d above 1.3-1.5 x the price ceiling; highest reward / cap %.3f" % [n, bad, best_ratio])
	_check("rewards: %d goods offers stay under factor x the price ceiling x units" % n, n > 0 and bad == 0, worst)


# --- the trader --------------------------------------------------------------------------------------------------

## Time to go from system `a` to a station in system `b`: hops x HOP_S plus a dock stop. -1 when not within reach.
func _eta(near: Dictionary, b: int) -> float:
	if not near.has(b):
		return -1.0
	return float(near[b] as int) * HOP_S + DOCK_S


func _dock(entry: Dictionary) -> void:
	_events.undocked.emit(_board._docked)
	_events.docked.emit(entry["id"] as String)


## One plan: {"kind": "trade"|"mission", "score": credits per second, "profit": expected credits, "time": s, ...}.
func _plan_best(pos: int) -> Dictionary:
	var near := _board.reach(pos, REACH)
	var sids: Array[int] = []
	for k: int in near.keys():
		sids.append(k)
	sids.sort()
	# Spot prices: station -> item -> [buy, sell, stock].
	var spot: Array[Dictionary] = []
	for sid in sids:
		var info := _state.galaxy.get_system(sid)
		for e in _traders(sid):
			if Trade.refusal(_state, e) != "":
				continue
			var rows := {}
			for it in Market.trades(e, _state):
				rows[it] = [float(Market.buy_price(_state, e, info, it)), float(Market.sell_price(_state, e, info, it)), Market.stock(_state, e, it)]
			spot.append({"entry": e, "sid": sid, "rows": rows})
	var best := {}
	var best_score := 0.0
	# Trade legs: per item the best (buy, sell) pair by spot margin.
	for it in Economy.ITEMS:
		for s in spot:
			var sr := (s["rows"] as Dictionary).get(it, []) as Array
			if sr.is_empty() or (sr[2] as float) < 5.0 or (_banned.get((s["entry"] as Dictionary)["id"] as String + it, 0.0) as float) > _t:
				continue
			for t in spot:
				if t == s:
					continue
				var tr_ := (t["rows"] as Dictionary).get(it, []) as Array
				if tr_.is_empty():
					continue
				var units := minf(CAP, minf(floorf(sr[2] as float * 0.9), floorf(float(_state.credits) / maxf(sr[0] as float, 1.0))))
				if units < 5.0:
					continue
				var time := _eta(near, s["sid"] as int) + float(absi((near[s["sid"] as int] as int) - (near[t["sid"] as int] as int))) * HOP_S + DOCK_S
				# Real batch totals for the candidate only.
				var cost := Market.batch_total(_state, s["entry"] as Dictionary, _state.galaxy.get_system(s["sid"] as int), it, units, true)
				# The purse must pay the batch total (spread plus price walk), not units x spot: shrink until it does (at most 8 rounds).
				var rounds := 0
				while ceilf(cost) > float(_state.credits) and units >= 5.0 and rounds < 8:
					units = floorf(units * float(_state.credits) / ceilf(cost) * 0.98)
					cost = Market.batch_total(_state, s["entry"] as Dictionary, _state.galaxy.get_system(s["sid"] as int), it, units, true)
					rounds += 1
				if units < 5.0 or ceilf(cost) > float(_state.credits):
					continue
				var gain := Market.batch_total(_state, t["entry"] as Dictionary, _state.galaxy.get_system(t["sid"] as int), it, units, false)
				var score := (floorf(gain) - ceilf(cost)) / maxf(time, 1.0)
				if score > best_score:
					best_score = score
					best = {"kind": "trade", "item": it, "units": units, "s": s["entry"], "t": t["entry"], "profit": floorf(gain) - ceilf(cost), "time": time, "score": score}
	# Missions: goods kinds and haul, accepted at the giver.
	var taken_active := {}
	for m in _state.missions:
		taken_active[m["uid"]] = true
	if _state.missions.size() < Tuning.g().missions_max_active:
		for sid in sids:
			for e in _stations(sid):
				for o in _board.offers(e["id"] as String):
					var kind := o["kind"] as String
					if taken_active.has(o.get("uid", "")):
						continue
					if kind == "haul":
						var dest := Trade.entry_of(_state, o["station"] as String)
						if dest.is_empty() or not near.has(Trade.system_of(o["station"] as String)):
							continue
						var tm := _eta(near, sid) + float(absi((near[sid] as int) - (near[Trade.system_of(o["station"] as String)] as int))) * HOP_S + DOCK_S
						var sc := float(o["reward_cr"] as int) / maxf(tm, 1.0)
						if sc > best_score and (o["units"] as float) <= CAP:
							best_score = sc
							best = {"kind": "mission", "offer": o, "giver": e, "buy": {}, "profit": float(o["reward_cr"] as int), "time": tm, "score": sc}
					elif GOODS_KINDS.has(kind):
						var item := o["item"] as String
						var units := o["units"] as float
						if units > CAP:
							continue
						var dsid := o["system"] as int if kind != "deliver" else sid
						if not near.has(dsid):
							continue
						# Cheapest buy station for the item within reach (spot buy x units, plus the slice rise as 5 %).
						var pick := {}
						var pick_cost := INF
						for s in spot:
							var sr2 := (s["rows"] as Dictionary).get(item, []) as Array
							if sr2.is_empty() or (sr2[2] as float) < units + 1.0:
								continue
							var c := (sr2[0] as float) * units * 1.05
							if c < pick_cost:
								pick_cost = c
								pick = s
						if pick.is_empty() or pick_cost > float(_state.credits):
							continue
						var profit := float(o["reward_cr"] as int) - pick_cost
						var d1 := absi((near[sid] as int) - (near[pick["sid"] as int] as int))
						var d2 := absi((near[pick["sid"] as int] as int) - (near[dsid] as int))
						var tm2 := _eta(near, sid) + float(d1 + d2) * HOP_S + 2.0 * DOCK_S
						var sc2 := profit / maxf(tm2, 1.0)
						if sc2 > best_score:
							best_score = sc2
							best = {"kind": "mission", "offer": o, "giver": e, "buy": pick, "profit": profit, "time": tm2, "score": sc2}
	return best


func _exec(plan: Dictionary) -> void:
	var c0 := _state.credits
	var dist_extra := 0.0
	var kind := plan["kind"] as String
	var label := kind
	if kind == "trade":
		var s := plan["s"] as Dictionary
		var t := plan["t"] as Dictionary
		var item := plan["item"] as String
		var units := plan["units"] as float
		var sinfo := _state.galaxy.get_system(Trade.system_of(s["id"] as String))
		var tinfo := _state.galaxy.get_system(Trade.system_of(t["id"] as String))
		_advance(_t + _leg_s(Trade.system_of(s["id"] as String)))
		_dock(s)
		var paid := Trade.buy(_state, _ship, s, sinfo, item, units)
		label = "trade %s %.0f" % [item, units]
		if paid > 0:
			_advance(_t + _leg_s(Trade.system_of(t["id"] as String)))
			_dock(t)
			Trade.sell(_state, _ship, t, tinfo, item, _ship.hold_units(item))
		else:
			_banned[s["id"] as String + item] = _t + 3600.0   # a leg that bought nothing is not tried again for an hour
		if _ship.hold_units(item) > 0.0:
			_dumped += 1
			_ship.goods.clear()   # unsold rest: the pilot jettisons it, else the hold stays full and every later buy fails
		_price_audit(s, sinfo, item)
		_price_audit(t, tinfo, item)
	else:
		var o := plan["offer"] as Dictionary
		var g := plan["giver"] as Dictionary
		_advance(_t + _leg_s(Trade.system_of(g["id"] as String)))
		_dock(g)
		var why := _board.accept(o)
		label = "mission %s" % o["kind"]
		if why == "":
			var m := _state.missions[_state.missions.size() - 1]
			var pick := plan["buy"] as Dictionary
			if not pick.is_empty():
				var pe := pick["entry"] as Dictionary
				var pinfo := _state.galaxy.get_system(pick["sid"] as int)
				_advance(_t + _leg_s(pick["sid"] as int))
				_dock(pe)
				Trade.buy(_state, _ship, pe, pinfo, m["item"] as String, m["units"] as float)
				_price_audit(pe, pinfo, m["item"] as String)
			var dest_id := m["station"] as String
			_advance(_t + _leg_s(Trade.system_of(dest_id)))
			_events.undocked.emit(_board._docked)
			_events.docked.emit(dest_id)
			if (m["kind"] as String) != "haul":
				_board.deliver(m["id"] as int)
			# A mission that could not be completed is dropped (the freight leaves the hold), -2 reputation as in the game.
			if not _board.find(m["id"] as int).is_empty():
				_board.abandon(m["id"] as int)
				label += " (failed)"
	_legs.append({"t": _t, "cr": _state.credits - c0, "label": label, "expected": plan["profit"], "extra": dist_extra})


var _at := 0   ## the system the trader is in
var _banned := {}   ## station id + item -> game time until which the trader skips that buy
var _dumped := 0


## Seconds to fly to system `sid` from where the trader is (hops x HOP_S + a dock stop); moves the trader there.
func _leg_s(sid: int) -> float:
	var d := _board.reach(_at, 8)
	var hops: int = d.get(sid, 0) as int
	_at = sid
	return float(hops) * HOP_S + DOCK_S


## Every price the trader meets lies inside the clamp (checked at the moment of the deal).
func _price_audit(entry: Dictionary, info: SystemInfo, item: String) -> void:
	var b := _mid_bounds(info, item)
	var mid := Market.mid_price(_state, entry, info, item)
	_price_checks += 1
	if mid < b.x * 0.999 or mid > b.y * 1.001:
		_check("price audit %s %s mid %.2f inside [%.2f, %.2f]" % [entry["id"], item, mid, b.x, b.y], false)


## Plays `h` game hours; returns {"cr_per_h", "first", "second", "per_hour": Array[float], "legs", "missions", "trades"}.
func _play(seed_v: int, credits: int, h: float) -> Dictionary:
	_boot(seed_v, credits)
	_at = _state.galaxy.home_id
	_price_checks = 0
	_banned.clear()
	_dumped = 0
	var end := h * 3600.0
	var c_start := _state.credits
	var per_hour: Array[float] = []
	var c_mark := c_start
	var next_mark := 3600.0
	var idle := 0
	while _t < end:
		var plan := _plan_best(_at)
		if plan.is_empty():
			idle += 1
			_advance(_t + 600.0)
		else:
			_exec(plan)
		while _t >= next_mark and next_mark <= end:
			per_hour.append(float(_state.credits - c_mark))
			c_mark = _state.credits
			next_mark += 3600.0
	var half := maxi(per_hour.size() / 2, 1)
	var first := 0.0
	var second := 0.0
	for i in per_hour.size():
		if i < half:
			first += per_hour[i]
		else:
			second += per_hour[i]
	var missions := 0
	var trades := 0
	for l in _legs:
		if (l["label"] as String).begins_with("mission"):
			missions += 1
		else:
			trades += 1
	var total := float(_state.credits - c_start)
	return {"cr_per_h": total / h, "first": first / float(half), "second": second / float(maxi(per_hour.size() - half, 1)), "per_hour": per_hour,
		"legs": _legs.size(), "missions": missions, "trades": trades, "idle": idle, "total": total}


func _test_bot(seed_v: int) -> void:
	var poor := _play(seed_v, POOR_CREDITS, hours)
	print("  bot (start %d cr, %.0f h): %.0f cr/h, first half %.0f/h, second half %.0f/h, %d legs (%d trades, %d missions, %d idle), unsold rest dumped %d times, price audits %d" % [
		POOR_CREDITS, hours, poor["cr_per_h"] as float, poor["first"] as float, poor["second"] as float, poor["legs"] as int, poor["trades"] as int,
		poor["missions"] as int, poor["idle"] as int, _dumped, _price_checks])
	if _report:
		print("  per hour: ", poor["per_hour"])
		for l in _legs:
			print("   t=%.0f %s %+d cr (expected %.0f)" % [l["t"] as float, l["label"] as String, l["cr"] as int, l["expected"] as float])
	_check("bot: it traded (legs > 0)", (poor["legs"] as int) > 0)
	_check("bot: credits per game hour %.0f under the ceiling %.0f" % [poor["cr_per_h"] as float, MAX_CR_PER_H], (poor["cr_per_h"] as float) <= MAX_CR_PER_H)
	var rich := _play(seed_v, 1000000, hours)
	print("  bot (start 1000000 cr): %.0f cr/h, %d legs (%d trades, %d missions)" % [rich["cr_per_h"] as float, rich["legs"] as int, rich["trades"] as int, rich["missions"] as int])
	_check("bot: a rich bot (%.0f/h) earns at most %.1f x the poor one (%.0f/h): the profit does not come from capital" % [rich["cr_per_h"] as float, CAPITAL_MAX, poor["cr_per_h"] as float],
		(rich["cr_per_h"] as float) <= maxf(CAPITAL_MAX * (poor["cr_per_h"] as float), 300.0))
	_check("bot: the same seed twice gives the same credits (deterministic)", _play(seed_v, POOR_CREDITS, minf(hours, 2.0))["total"] == _play(seed_v, POOR_CREDITS, minf(hours, 2.0))["total"])


# --- the explicit loop ------------------------------------------------------------------------------------------

## The loop the plan names: drain a site's item by buying it out (price up), take the supply mission its shortage would raise, hand in
## the units already in the hold, and sell what is left back at the same post.
## Returns {} when the site does not offer the loop, else {"net", "paid", "uid", "units", "reward"}.
func _drain_once(sid: int, item: String, givers: Array[Dictionary]) -> Dictionary:
	var econ := _state.sim.econ
	var traders := _traders(sid)
	if traders.is_empty():
		return {}
	var entry := traders[0]
	var info := _state.galaxy.get_system(sid)
	var units_out := minf(econ.stock(sid, item), CAP)
	if units_out < 20.0:
		return {}
	_ship.goods.clear()
	var c0 := _state.credits
	var paid := Trade.buy(_state, _ship, entry, info, item, units_out)
	if paid <= 0:
		return {}
	var offer := {}
	var giver := {}
	for e in givers:
		for o in _board.sim_offers(e):
			if (o["kind"] as String) == "supply" and (o["system"] as int) == sid and (o["item"] as String) == item:
				offer = o
				giver = e
		if not offer.is_empty():
			break
	if offer.is_empty() or (offer["units"] as float) > units_out or _board.accept(offer) != "":
		Trade.sell(_state, _ship, entry, info, item, _ship.hold_units(item))
		return {}
	var m := _state.missions[_state.missions.size() - 1]
	_events.docked.emit(m["station"] as String)
	_board.deliver(m["id"] as int)
	Trade.sell(_state, _ship, entry, info, item, _ship.hold_units(item))
	return {"net": float(_state.credits - c0), "paid": paid, "uid": offer["uid"], "units": offer["units"], "reward": offer["reward_cr"], "giver": giver}


## (site, item, givers) triples the loop can be tried on: a site of a territorial owner, an item without a production line (so it is not
## blocked) and a target of 40 or more, and the traders of that owner within reach of the site (the stations that raise the offer).
func _drain_candidates(limit: int) -> Array[Dictionary]:
	var econ := _state.sim.econ
	var out: Array[Dictionary] = []
	var sids: Array[int] = []
	for k: int in econ.sites.keys():
		sids.append(k)
	sids.sort()
	for sid in sids:
		var site := econ.sites[sid] as EconSiteDef
		if site.owner == "" or _traders(sid).is_empty():
			continue
		var entry := _traders(sid)[0]
		var givers: Array[Dictionary] = []
		var near := _board.reach(sid, REACH)
		var ks: Array[int] = []
		for k: int in near.keys():
			ks.append(k)
		ks.sort()
		for k in ks:
			for e in _stations(k):
				if (e["faction"] as String) == site.owner and givers.size() < 3:
					givers.append(e)
		for item: String in site.targets:
			if Tuning.g().econ_legacy_price_items.has(item) or not Market.trades(entry, _state).has(item):
				continue
			if not site.line_of(item).is_empty() or (site.targets[item] as float) < 40.0:
				continue
			out.append({"sid": sid, "item": item, "givers": givers})
			break
		if out.size() >= limit:
			break
	return out


## A trader that runs every cycle it can every `DRAIN_STEP_S` for `h` game hours. A shelf it emptied itself must raise no job it can
## fill from the hold. Checks that a taken offer is gone at once (the uid
## mark holds), that one cycle stays under the offer's reward ceiling, and bounds the rate; the shortest gap between two cycles of one
## (site, item) is reported (the mark is per offering station, so another station of the owner can raise the same job).
func _test_loop_probe(seed_v: int) -> void:
	var drain := _play_drain(seed_v, hours)
	print("  drain trader (%.0f h, up to 12 sites tried every %.0f s): %.0f cr/h, %d cycles over %d (site, item) pairs, best cycle %+.0f cr, repeat of the taken uid refused %d of %d, shortest gap between two cycles of one (site, item) %.0f s" % [
		hours, DRAIN_STEP_S, drain["cr_per_h"] as float, drain["cycles"] as int, drain["pairs"] as int, drain["best_net"] as float, drain["refused"] as int, drain["cycles"] as int, drain["min_gap"] as float])
	_check("loop: draining a shelf raises no supply job the hold can fill (%d cycles)" % (drain["cycles"] as int), (drain["cycles"] as int) == 0)
	_check("loop: a taken offer is not offered again at once (the uid mark holds): %d of %d refused" % [drain["refused"] as int, drain["cycles"] as int], (drain["refused"] as int) == (drain["cycles"] as int))
	_check("loop: one cycle's net %+.0f cr stays under the offer's own reward ceiling (120 units x the price ceiling x 1.3)" % (drain["best_net"] as float), (drain["best_net"] as float) <= 1.3 * 120.0 * 55.0 * 1.6 * 1.5 * 1.12 * 1.2 * 1.15)
	_check("loop: the drain trader earns %.0f cr/h, under the ceiling %.0f" % [drain["cr_per_h"] as float, MAX_DRAIN_CR_PER_H], (drain["cr_per_h"] as float) <= MAX_DRAIN_CR_PER_H)


func _play_drain(seed_v: int, h: float) -> Dictionary:
	_boot(seed_v, 1000000)
	_at = _state.galaxy.home_id
	_advance(600.0)
	var cands := _drain_candidates(12)
	var last := {}
	var min_gap := INF
	var cycles := 0
	var refused := 0
	var best_net := -INF
	var c_start := _state.credits
	var end := h * 3600.0
	while _t < end:
		for c in cands:
			var key := "%d:%s" % [c["sid"] as int, c["item"] as String]
			var r := _drain_once(c["sid"] as int, c["item"] as String, c["givers"] as Array[Dictionary])
			if r.is_empty():
				continue
			if (r["net"] as float) <= 0.0:
				continue
			cycles += 1
			best_net = maxf(best_net, r["net"] as float)
			var again := false
			for e in c["givers"] as Array[Dictionary]:
				for o in _board.sim_offers(e):
					if o.get("uid", "") == r["uid"]:
						again = true
			if not again:
				refused += 1
			if last.has(key):
				min_gap = minf(min_gap, _t - (last[key] as float))
			last[key] = _t
		_advance(_t + DRAIN_STEP_S)
	return {"cr_per_h": float(_state.credits - c_start) / h, "cycles": cycles, "min_gap": min_gap, "refused": refused, "best_net": best_net, "pairs": last.size()}
