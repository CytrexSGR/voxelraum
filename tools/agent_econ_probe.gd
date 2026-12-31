class_name AgentEconProbe
extends SceneTree
## Package E9, the agent check of the economy (docs/plan-economy.md Decision 14): scripted agents that play the economy
## through the seat port only (no LLM): `trade` buys at a producer and sells at a consumer, `chain` feeds the base foundry
## from a market and sells the alloy. Both loops use commands, observations and the pull calls `econ_station`, `econ_base`
## and `econ_prices` (known prices); the probe reads the game's own state only to judge (credits, foundry states).
## `tests/test_econ_agent.gd` calls the same statics and asserts.
##
##   XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tools/agent_econ_probe.gd \
##       -- --mode=trade|chain|supplied|both [--seed=1] [--hours=1.0] [--verbose] [--arm=NAME] [--set=knob:value]
##
## `--arm=NAME` applies the tuning of data/lab/knobs.json arms[NAME] and `--set=knob:value` one knob, both before any boot (income plan step 7: the
## chain and the trade agent on main defaults and on the v3 arm with the price knob). The chain run prints `PRICES` lines (titanium, steel and alloy
## at the market system's site: stock, price) at 0, 30 and 60 minutes.
##
## Output: one `REPORT <mode> key=value ...` line per mode with profit_per_h, idle_share and commands_per_h (1.12 reads it).
## The world: the owner has been on the route before (`EconView.note_system` for both ends), starts in space, and hands
## his ship to the agent seat (1.9 handover). The agent flies through the gates itself (`fly_to` on the gate), docks with
## `go_dock`, and trades with `buy`/`sell`/`move_cargo`; stage 1 has no other way to cross a gate (`jump` is the owner's).

const TOKEN := "econ-agent-token-0123456789-abcdef"
const SEAT := "agent:econ"
const STEP_FRAMES := 60
const HOUR_S := 3600.0
## Speed (m/s) at which the agent flies through a gate ring: it must not stop in front of it.
const GATE_ARRIVE_SPEED := 40.0
## Within this distance of the gate centre the agent flies on through it along its heading.
const GATE_THROUGH_M := 120.0
const IDLE_RETRY_S := 120.0
const AWAIT_ALLOY_S := 150.0


# --- command line ----------------------------------------------------------------------------------------------

func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_main.call_deferred()


func _main() -> void:
	await process_frame
	var mode := "both"
	var seed_value := 1
	var hours := 1.0
	var verbose := false
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--mode="):
			mode = a.substr(7)
		elif a.begins_with("--seed="):
			seed_value = a.substr(7).to_int()
		elif a.begins_with("--hours="):
			hours = a.substr(8).to_float()
		elif a == "--verbose":
			verbose = true
		elif a.begins_with("--arm=") or a.begins_with("--set="):
			if not apply_knob_arg(a):
				quit(1)
				return
	var scratch := OS.get_user_data_dir().path_join("agent_econ_probe")
	DirAccess.make_dir_recursive_absolute(scratch)
	var fail := 0
	if mode == "trade" or mode == "both":
		var r := await run_trade(self, seed_value, hours, scratch, verbose)
		print(report_line("trade", r))
		fail += 0 if (r["error"] as String) == "" else 1
	if mode == "chain" or mode == "both":
		var r := await run_chain(self, seed_value, hours, scratch, verbose)
		print(report_line("chain", r))
		fail += 0 if (r["error"] as String) == "" else 1
	if mode == "supplied" or mode == "both":
		var r := await run_chain(self, seed_value, hours, scratch, verbose, true)
		print(report_line("chain_supplied", r))
		fail += 0 if (r["error"] as String) == "" else 1
	quit(fail)


## `--arm=NAME` (tuning of data/lab/knobs.json arms[NAME]) or `--set=knob:value`, applied through LabKnobs before any boot. False and a message on a bad one.
static func apply_knob_arg(a: String) -> bool:
	var tuning: Dictionary = {}
	if a.begins_with("--arm="):
		var arm := ((LabKnobs.schema().get("arms", {}) as Dictionary).get(a.substr(6), {}) as Dictionary)
		if arm.is_empty():
			print("FAIL arm ", a.substr(6), " is not in data/lab/knobs.json")
			return false
		tuning = arm.get("tuning", {}) as Dictionary
	else:
		var kv := a.substr(6).split(":")
		if kv.size() != 2:
			print("FAIL --set wants knob:value, got ", a)
			return false
		tuning = {kv[0]: (kv[1] == "true") if (kv[1] == "true" or kv[1] == "false") else kv[1].to_float()}
	var r := LabKnobs.apply({"tuning": tuning})
	if r.has("error"):
		print("FAIL ", a, ": ", r["error"])
		return false
	print("  applied ", a)
	return true


## One `PRICES` line: stock and site price of the foundry's inputs and its product at the market system's site, and the number of wars running.
static func print_prices(m: Main, sid: int, minute: int, seed_value: int) -> void:
	var econ := m.state.sim.econ
	var parts: PackedStringArray = []
	for item: String in [Economy.TITANIUM, Economy.STEEL, Economy.ALLOY]:
		parts.append("%s stock %.0f price %.1f" % [item, econ.stock(sid, item), econ.site_price(sid, item)])
	print("PRICES seed=%d t=%dmin system=%d wars=%d | %s" % [seed_value, minute, sid, m.state.sim.wars().size(), " | ".join(parts)])


## JSON gives floats, the game ints: these read either (strict typing forbids float(Variant)).
static func nf(v: Variant) -> float:
	if v is float:
		return v as float
	if v is int:
		return (v as int) * 1.0
	return 0.0


static func ni(v: Variant) -> int:
	if v is int:
		return v as int
	if v is float:
		return roundi(v as float)
	return 0


static func report_line(mode: String, r: Dictionary) -> String:
	var keys: Array = ["scope", "route", "item", "units", "profit", "profit_per_h", "idle_share", "idle_share_after_first", "alloy_made",
		"commands", "commands_per_h", "by_name", "profit_mtm", "refusals", "refusal_events", "supplied", "game_s", "wall_s", "legs", "error"]
	var out := "REPORT %s" % mode
	for k: String in keys:
		if r.has(k):
			var v: Variant = r[k]
			out += " %s=%s" % [k, ("%.3f" % (v as float)) if v is float else str(v)]
	return out


# --- the scripted agent (the only thing that talks to the game; everything it knows came over the port) -------------------

class Agent extends RefCounted:
	var c: MpPortClient
	var commands := 0
	var refusals: Array[String] = []
	var by_name: Dictionary = {}
	var reissue_notes := 0
	var seen_seq := 0
	var events: Array[Dictionary] = []
	var verbose := false
	var log_lines: Array[String] = []
	## The agent's clock: game seconds from the last observation (`t`). Control decisions read this, not the game state.
	var now := 0.0

	static func nf(v: Variant) -> float:
		if v is float:
			return v as float
		if v is int:
			return (v as int) * 1.0
		return 0.0

	static func ni(v: Variant) -> int:
		if v is int:
			return v as int
		if v is float:
			return roundi(v as float)
		return 0

	var _last_ms := 0

	## The port limits messages per WALL second (`mp_port_msgs_per_s`), and a headless game runs several times faster than
	## real time: the agent waits frames (the game keeps running) until its next message is within the limit.
	func pace() -> void:
		while Time.get_ticks_msec() - _last_ms < 70:
			await (Engine.get_main_loop() as SceneTree).process_frame
		_last_ms = Time.get_ticks_msec()

	func note(text: String) -> void:
		log_lines.append(text)
		if verbose:
			print("AGENT ", text)

	func cmd(name: String, args: Dictionary) -> Dictionary:
		commands += 1
		by_name[name] = (by_name.get(name, 0) as int) + 1
		await pace()
		var r := await c.request("command", {"name": name, "args": args})
		var res := r.get("result", {"ok": false, "code": str(r.get("type", "no_reply")), "reason": str(r.get("reason", ""))}) as Dictionary
		if not (res.get("ok", false) as bool):
			refusals.append("%s:%s" % [name, str(res.get("code", ""))])
		return res

	func obs() -> Dictionary:
		await pace()
		var r := await c.request("observe")
		var o := r.get("obs", {}) as Dictionary
		now = nf(o.get("t", now))
		for ev: Variant in o.get("events", []) as Array:
			var d := ev as Dictionary
			var s := ni(d.get("seq", 0))
			if s > seen_seq:
				seen_seq = s
				events.append(d)
		return o

	func pull(op: String, fields: Dictionary = {}) -> Dictionary:
		await pace()
		var r := await c.request(op, fields)
		return r.get("data", {}) as Dictionary

	func events_of(kind: String) -> Array[Dictionary]:
		var out: Array[Dictionary] = []
		for e in events:
			if e.get("k", "") == kind:
				out.append(e)
		return out

	## Issues `name` with `args` unless the same intent is already running.
	func ensure_intent(o: Dictionary, name: String, args: Dictionary) -> void:
		var it: Variant = o.get("intent")
		if it is Dictionary:
			var d := it as Dictionary
			if d.get("name", "") == name and d.get("state", "") == "active" and _same_args(d.get("args", {}) as Dictionary, args):
				return
		if verbose and reissue_notes < 4:
			reissue_notes += 1
			note("reissue %s %s have=%s" % [name, str(args), str(it)])
		var res := await cmd(name, args)
		if not (res.get("ok", false) as bool):
			note("intent %s refused: %s %s" % [name, str(res.get("code", "")), str(res.get("reason", ""))])

	static func _same_args(have: Dictionary, want: Dictionary) -> bool:
		for k: String in want:
			if not have.has(k) or str(have[k]) != str(want[k]):
				# JSON numbers come back as floats: compare numerically
				if have.has(k) and (have[k] is float or have[k] is int) and (want[k] is float or want[k] is int) \
						and is_equal_approx(nf(have[k] as Variant), nf(want[k] as Variant)):
					continue
				return false
		return true


# --- world ---------------------------------------------------------------------------------------------------------------

## The Tuning values `boot` found, put back by `unboot` (S12: the economy default or the `VOXELRAUM_ECON` override may be on, so "off" is not the value to restore).
static var _prev: Dictionary = {}


## main.tscn booted in system `start_sys` (-1: home) with the economy on; saves go to `scratch`.
## `hauler`: the ship's hold has no limit, for a scenario that measures the factory and not the trips.
static func boot(tree: SceneTree, seed_value: int, start_sys: int, scratch: String, hauler := false) -> Main:
	if _prev.is_empty():
		_prev = {"econ_enabled": Tuning.g().econ_enabled, "raid_first_time": Tuning.g().raid_first_time,
			"unlimited_hold": Tuning.g().unlimited_hold}
	Tuning.g().unlimited_hold = hauler or (_prev["unlimited_hold"] as bool)
	Tuning.g().econ_enabled = true
	# No raids: a wave on the core would end the run through the agent's ship, not through the economy.
	Tuning.g().raid_first_time = 1.0e9
	StartScreen.shown = true
	var st := GameState.new_game(seed_value)
	if start_sys >= 0:
		st.current_system = start_sys
		st.visit(start_sys)
	Main.boot_state = st
	SaveGame.dir_override = scratch
	var m := (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	tree.root.add_child(m)
	tree.current_scene = m
	await tree.physics_frame
	await tree.physics_frame
	go_lean(m)
	return m


## A scripted agent has no screen: the HUD layer and the ship camera cost about a third of every headless tick (measured:
## 1.04 ms per tick with them, 0.68 without, and the scenarios run 216 000 ticks an hour), and nothing the seat port
## reads comes from either. They stay in the tree (the game's own wiring is untouched), only their per-frame work stops.
static func go_lean(m: Main) -> void:
	if is_instance_valid(m.hud):
		var layer := m.hud.get_parent() as CanvasLayer
		if layer != null:
			layer.visible = false
			layer.process_mode = Node.PROCESS_MODE_DISABLED
	if is_instance_valid(m.cam):
		m.cam.process_mode = Node.PROCESS_MODE_DISABLED


static func unboot(m: Main) -> void:
	await MpBoot.free_main(m)
	if not _prev.is_empty():
		Tuning.g().econ_enabled = _prev["econ_enabled"] as bool
		Tuning.g().raid_first_time = _prev["raid_first_time"] as float
		Tuning.g().unlimited_hold = _prev["unlimited_hold"] as bool
		_prev = {}


## The cheapest buy and the dearest sell of one item between two linked systems that hold a market each, best total profit
## of `budget` credits first. {} when no pair has a positive margin. The world is read only to choose where the scenario
## starts (the agent learns prices over the port).
static func find_route(m: Main, budget: int) -> Dictionary:
	var st := m.state
	var gal := st.galaxy
	var best := {}
	var best_profit := 0.0
	for l in gal.links:
		for pair: Array in [[l["a"] as int, l["b"] as int], [l["b"] as int, l["a"] as int]]:
			var sa := pair[0] as int
			var sb := pair[1] as int
			var ia := gal.get_system(sa)
			var ib := gal.get_system(sb)
			for x in SystemContent.describe(ia, gal).stations:
				if Market.site_of(st, x) == null:
					continue
				for y in SystemContent.describe(ib, gal).stations:
					if Market.site_of(st, y) == null:
						continue
					for it in Market.trades(x, st):
						if not Market.trades(y, st).has(it):
							continue
						var buy := Market.buy_price(st, x, ia, it)
						var sell := Market.sell_price(st, y, ib, it)
						var units := minf(Market.stock(st, x, it) * 0.9, floorf(nf(budget) / maxf(nf(buy), 1.0)))
						var profit := nf(sell - buy) * units
						if profit > best_profit + 0.001 or (absf(profit - best_profit) <= 0.001 and not best.is_empty() and sa < (best["from"] as int)):
							best_profit = profit
							best = {"from": sa, "to": sb, "item": it, "buy_station": x["id"], "sell_station": y["id"], "margin": sell - buy,
								"units": units, "profit_hint": profit}
	return best


## Opens the seat port with one pilot token, connects the agent and hands it the owner's ship (1.9). Returns the agent
## (null with `error` set in `info` when something refused).
static func connect_agent(tree: SceneTree, m: Main, scratch: String, verbose: bool, info: Dictionary) -> Agent:
	var path := scratch.path_join("tokens.json")
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(JSON.stringify({"seats": [{"token": TOKEN, "seat": SEAT, "kind": "agent", "name": "Econ", "role": "pilot"}]}))
	f.close()
	var port := SeatPort.of(m)
	var err := port.start(0, false, path)
	if err != OK:
		info["error"] = "port start error %d" % err
		return null
	var a := Agent.new()
	a.verbose = verbose
	a.c = MpPortClient.new()
	a.c.connect_to(port.port())
	var w := await a.c.hello(TOKEN)
	if w.get("type", "") != "welcome":
		info["error"] = "hello failed: %s" % str(w)
		return null
	for i in 3:
		await tree.physics_frame
	return a


static func hand_over(m: Main) -> CmdResult:
	return Wingmen.of(m).handover(SEAT)


## Foundry states of the base, as ground truth for the idle share: {"running", "waiting", "full", "off", "total"} seconds.
static func sample_foundry(m: Main, acc: Dictionary, dt: float) -> void:
	var st := m.station
	if st == null or not is_instance_valid(st):
		return
	for ms in st.module_states():
		if (ms["kind"] as String) != "foundry":
			continue
		var s := ms["state"] as String
		acc[s] = (acc.get(s, 0.0) as float) + dt
		acc["total"] = (acc.get("total", 0.0) as float) + dt
		if s == "running" and not acc.has("first_run_total"):
			acc["first_run_total"] = acc["total"]


static func idle_share(acc: Dictionary) -> float:
	var total := acc.get("total", 0.0) as float
	return 1.0 - (acc.get("running", 0.0) as float) / total if total > 0.0 else 1.0


static func idle_share_after_first(acc: Dictionary) -> float:
	var total := (acc.get("total", 0.0) as float) - (acc.get("first_run_total", 0.0) as float)
	if not acc.has("first_run_total") or total <= 0.0:
		return 1.0
	return 1.0 - ((acc.get("running", 0.0) as float) - (acc.get("run_before", 0.0) as float)) / total


# --- loop 1: trade route -------------------------------------------------------------------------------------------------

static func run_trade(tree: SceneTree, seed_value: int, hours: float, scratch: String, verbose := false) -> Dictionary:
	var t_wall := Time.get_ticks_msec()
	var out := {"scope": "in-system", "error": "", "commands": 0, "legs": 0}
	# Pass 1: find the route in the galaxy of this seed.
	var m0 := await boot(tree, seed_value, -1, scratch)
	var route := find_route(m0, Economy.START_CREDITS)
	await unboot(m0)
	if route.is_empty():
		out["error"] = "no route with a positive margin in this galaxy"
		return out
	var from_sys := route["from"] as int
	var to_sys := route["to"] as int
	out["route"] = "%d->%d" % [from_sys, to_sys]
	out["scope"] = "cross-gate (agent flies through the gate ring of the handed-over ship)"
	out["item"] = route["item"]
	var m := await boot(tree, seed_value, from_sys, scratch)
	m.director.enabled = true
	var view := EconView.of(m)
	view.note_system("local", from_sys)
	view.note_system("local", to_sys)
	m.state.visit(to_sys)
	var info := {}
	var a := await connect_agent(tree, m, scratch, verbose, info)
	if a == null:
		out["error"] = str(info.get("error", "agent"))
		await unboot(m)
		return out
	var ho := hand_over(m)
	if not ho.ok:
		out["error"] = "handover refused: %s" % ho.reason
		await unboot(m)
		return out
	var credits0 := m.seats.record.credits()
	var t0 := m.state.world_time
	var plan: Dictionary = {}
	var phase := "plan"
	var bought := 0.0
	var legs := 0
	var aboard_value := 0.0
	var idle_since := 0.0
	while true:
		var over := m.state.world_time - t0 >= hours * HOUR_S
		if over and ["plan", "go_buy", "buy", "idle"].has(phase):
			break
		if m.state.world_time - t0 >= hours * HOUR_S * 1.5:
			break   # a leg that does not end within half an hour more is cut off
		for i in STEP_FRAMES:
			await tree.physics_frame
		var o := await a.obs()
		var selfd: Variant = o.get("self")
		if not (selfd is Dictionary):
			out["error"] = "agent ship lost"
			break
		var sd := selfd as Dictionary
		var docked := str(sd.get("docked_at", "")) if sd.get("docked_at") != null else ""
		aboard_value = nf((sd.get("goods", {}) as Dictionary).get(str(plan.get("item", "")), 0.0)) * nf(plan.get("sell_price", 0))
		match phase:
			"plan":
				plan = await _plan_trade(a, sd, stations_of(m, [from_sys, to_sys]))
				if plan.is_empty():
					phase = "idle"
					idle_since = a.now
					a.note("no profitable known pair")
				else:
					phase = "go_buy"
					a.note("plan %s" % str(plan))
			"go_buy":
				if docked == str(plan["buy_station"]):
					phase = "buy"
				else:
					await _navigate(a, o, ni(plan["buy_system"]), str(plan["buy_station"]), docked)
			"buy":
				var price := ni(plan["buy_price"])
				var units := floorf(minf(nf(sd.get("credits", 0)) * 0.9 / maxf(nf(price), 1.0), minf(nf(plan["units"]), nf(sd.get("cargo_free", INF)))))
				var res := {}
				# The price climbs as the shelf empties, so a batch may cost more than the list price says: ask for less when refused.
				for attempt in 5:
					if units < 1.0:
						break
					res = await a.cmd("buy", {"item": plan["item"], "units": units})
					a.note("buy %s x%d -> %s %s" % [str(plan["item"]), ni(units), str(res.get("code", "")), str(res.get("reason", ""))])
					if res.get("ok", false) as bool:
						break
					units = floorf(units * 0.6)
				if res.get("ok", false) as bool:
					bought = nf((res.get("data", {}) as Dictionary).get("units", units))
					phase = "undock"
				else:
					phase = "idle"
					idle_since = a.now
			"undock":
				var res := await a.cmd("undock", {})
				if res.get("ok", false) as bool:
					phase = "go_sell"
			"go_sell":
				if docked == str(plan["sell_station"]):
					phase = "sell"
				else:
					await _navigate(a, o, ni(plan["sell_system"]), str(plan["sell_station"]), docked)
			"sell":
				var res := await a.cmd("sell", {"item": plan["item"], "units": bought})
				a.note("sell -> %s %s" % [str(res.get("code", "")), str((res.get("data", {}) as Dictionary))])
				legs += 1
				phase = "plan"
			"idle":
				# No pair pays now: wait where the ship is (docked after a sale) and look at the prices again later.
				if a.now - idle_since >= IDLE_RETRY_S:
					phase = "plan"
	var elapsed := maxf(m.state.world_time - t0, 1.0)
	var credits1 := m.seats.record.credits()
	out["units"] = bought
	out["legs"] = legs
	out["profit"] = credits1 - credits0
	out["game_s"] = elapsed
	out["profit_per_h"] = nf(credits1 - credits0) * HOUR_S / elapsed
	out["commands"] = a.commands
	out["commands_per_h"] = nf(a.commands) * HOUR_S / elapsed
	out["refusals"] = ",".join(a.refusals)
	out["by_name"] = str(a.by_name)
	out["agent_log"] = a.log_lines
	out["traded_events"] = a.events_of("traded").size()
	out["wall_s"] = nf(Time.get_ticks_msec() - t_wall) / 1000.0
	a.c.close()
	SeatPort.of(m).stop()
	await unboot(m)
	return out


## The stations of `systems` that trade with the player. The probe flies one gate at a time between fixed systems, and the market
## report names prices from further away too, so it plans with the stations on its route only.
static func stations_of(m: Main, systems: Array[int]) -> Array[String]:
	var out: Array[String] = []
	for sys in systems:
		for e in SystemContent.describe(m.state.galaxy.get_system(sys), m.state.galaxy).stations:
			if Market.site_of(m.state, e) != null and Trade.refusal(m.state, e) == "":
				out.append(str(e["id"]))
	return out


## The known station blocks of `stations`, read over the port.
static func _look(a: Agent, stations: Array[String]) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for sid in stations:
		var b := await a.pull("econ_station", {"station": sid})
		if b.get("known", false) as bool:
			out.append(b)
	return out


## {"best_buy", "best_sell"} of `item` among the station blocks `seen`, rows as in `econ_prices`, null without one.
static func _best_of(seen: Array[Dictionary], item: String) -> Dictionary:
	var out := {"best_buy": null, "best_sell": null}
	for b in seen:
		var sid := str(b["id"])
		for r: Variant in b["rows"] as Array:
			var row := r as Dictionary
			if str(row["item"]) != item:
				continue
			for side: String in ["buy", "sell"]:
				var key := "best_" + side
				var offer := {"station": sid, "system": Trade.system_of(sid), "price": row[side], "stock": row["stock"]}
				var held: Variant = out[key]
				if side == "buy" and nf(row["stock"]) < 1.0:
					continue
				var gain := 0.0 if held == null else nf(offer["price"]) - nf((held as Dictionary)["price"])
				if held == null or (gain < 0.0 if side == "buy" else gain > 0.0):
					out[key] = offer
	return out


## Reads the prices of the route's `stations` over the port and picks the pair with the best profit for the credits aboard.
static func _plan_trade(a: Agent, sd: Dictionary, stations: Array[String]) -> Dictionary:
	var best := {}
	var best_profit := 0.0
	var credits := nf(sd.get("credits", 0))
	var seen := await _look(a, stations)
	for item: String in Economy.ITEMS:
		var p := _best_of(seen, item)
		var b: Variant = p.get("best_buy")
		var s: Variant = p.get("best_sell")
		if not (b is Dictionary) or not (s is Dictionary):
			continue
		var bd := b as Dictionary
		var sdict := s as Dictionary
		var margin := nf(sdict["price"]) - nf(bd["price"])
		if margin <= 0.0 or str(bd["station"]) == str(sdict["station"]) or margin < 0.03 * nf(bd["price"]):
			continue
		# A batch moves the price along the shelf: at most a quarter of what either shelf holds, as far as the purse reaches.
		var units := floorf(minf(minf(nf(bd["stock"]), nf(sdict["stock"])) * 0.25, credits * 0.8 / maxf(nf(bd["price"]), 1.0)))
		if units < 1.0:
			continue
		var profit := margin * units
		if profit > best_profit:
			best_profit = profit
			best = {"item": item, "buy_station": str(bd["station"]), "buy_system": ni(bd["system"]), "buy_price": ni(bd["price"]),
				"sell_station": str(sdict["station"]), "sell_system": ni(sdict["system"]), "sell_price": ni(sdict["price"]),
				"units": units, "expected": profit}
	return best


## One navigation step toward station `station` of system `system`: through the gate that leads there, or `go_dock`.
static func _navigate(a: Agent, o: Dictionary, system: int, station: String, docked: String) -> void:
	var nav := o.get("nav", {}) as Dictionary
	var here := ni(nav.get("system_id", -1))
	if docked != "" and docked != station:
		var res := await a.cmd("undock", {})
		a.note("undock from %s -> %s" % [docked, str(res.get("code", ""))])
		return
	if here == system:
		await a.ensure_intent(o, "go_dock", {"station": station})
		return
	for g: Variant in nav.get("gates", []) as Array:
		var gd := g as Dictionary
		if ni(gd.get("to_id", -1)) == system and (gd.get("open", false) as bool):
			var sd := o.get("self", {}) as Dictionary
			if nf(gd.get("dist", 1.0e9)) < GATE_THROUGH_M:
				# At the ring: the autopilot stops within reach of the hull, so fly on along the heading, through the ring.
				var p := sd.get("pos", [0, 0, 0]) as Array
				var fwd := sd.get("fwd", [0, 0, 1]) as Array
				var ahead: Array = []
				for k in 3:
					ahead.append(nf(p[k] as Variant) + nf(fwd[k] as Variant) * GATE_THROUGH_M * 3.0)
				await a.ensure_intent(o, "fly_to", {"pos": ahead, "arrive_speed": GATE_ARRIVE_SPEED, "stop_m": 5.0})
			else:
				await a.ensure_intent(o, "fly_to", {"body": ni(gd["id"]), "arrive_speed": GATE_ARRIVE_SPEED, "stop_m": 8.0})
			return
	a.note("no open gate toward system %d from %d" % [system, here])


# --- loop 2: factory chain ----------------------------------------------------------------------------------------------

## Places a foundry and a trade port in the base grid (what the owner built before handing over) and returns the foundry
## anchor (-1,-1,-1 when no room).
static func build_chain(m: Main) -> Vector3i:
	var st := m.station
	var g := st.grid
	var anchors: Dictionary = {}
	for id: int in [Blocks.FOUNDRY, Blocks.TRADE_PORT]:
		var placed := false
		for y in range(0, g.sy):
			for z in range(0, g.sz):
				for x in range(0, g.sx):
					if Modules.stamp(g, Vector3i(x, y, z), id, 0):
						anchors[id] = Vector3i(x, y, z)
						placed = true
						break
				if placed:
					break
			if placed:
				break
		if not placed:
			return Vector3i(-1, -1, -1)
	st.refresh_counts()
	# The port block is not a factory, so refresh_counts does not count it; the economy tests set the count the same way.
	st._counts[Blocks.TRADE_PORT] = 1
	return anchors[Blocks.FOUNDRY] as Vector3i


## The lowest-numbered system next to home that has a market station (-1 when there is none).
static func market_next_to_home(m: Main) -> int:
	var gal := m.state.galaxy
	var found := -1
	for l in gal.links_of(gal.home_id):
		var o_end := gal.other_end(l, gal.home_id)
		for e in SystemContent.describe(gal.get_system(o_end), gal).stations:
			if Market.site_of(m.state, e) != null and (found < 0 or o_end < found):
				found = o_end
	return found


## `supplied`: the scenario in which the foundry CAN be fed. In the seed-1 galaxy a station shelf holds about 12 titanium
## (home system about 40), all 57 titanium stations together 1540 units, while the foundry takes 600 an hour: with the plain
## shelves the idle share says nothing about the agent. Supplied, a supplier keeps the source shelf full (`_restock` each time
## the agent arrives) and the agent has the credits and a hold for the foundry's needs of an hour.
static func run_chain(tree: SceneTree, seed_value: int, hours: float, scratch: String, verbose := false, supplied := false) -> Dictionary:
	var t_wall := Time.get_ticks_msec()
	var out := {"scope": "cross-gate (market system next to home, the agent flies the gate)", "error": "", "commands": 0, "legs": 0,
		"supplied": supplied}
	# Start in the first market neighbour of home.
	var m0 := await boot(tree, seed_value, -1, scratch)
	var gal0 := m0.state.galaxy
	var market_sys := market_next_to_home(m0)
	var home_id := gal0.home_id
	await unboot(m0)
	if market_sys < 0:
		out["error"] = "no market next to home"
		return out
	var m := await boot(tree, seed_value, market_sys, scratch, supplied)
	m.director.enabled = false
	var view := EconView.of(m)
	view.note_system("local", market_sys)
	var anchor := build_chain(m)
	if anchor.x < 0:
		out["error"] = "no room for foundry and port in the base grid"
		await unboot(m)
		return out
	m.state.credits = 200000 if supplied else 20000
	var info := {}
	var a := await connect_agent(tree, m, scratch, verbose, info)
	if a == null:
		out["error"] = str(info.get("error", "agent"))
		await unboot(m)
		return out
	var ho := hand_over(m)
	if not ho.ok:
		out["error"] = "handover refused: %s" % ho.reason
		await unboot(m)
		return out
	var credits0 := m.seats.record.credits()
	var t0 := m.state.world_time
	# A command the game must refuse (selling in open space): the refusal has to come back as a `command` event with ok=false.
	var provoked := await a.cmd("sell", {"item": Economy.TITANIUM, "units": 1.0})
	if provoked.get("ok", false) as bool:
		a.note("the provoked sell in space was not refused")
	var acc: Dictionary = {}
	var phase := "plan"
	var plan: Dictionary = {}
	var legs := 0
	var alloy_made := 0.0
	var sold_units := 0.0
	var port_set := false
	var idle_since := -1.0
	var last_source := ""
	var last_phase := ""
	var await_until := 0.0
	var expect_alloy := 0.0
	var next_shop_t := 0.0
	var price_marks: Array[int] = [0, 30, 60]
	while m.state.world_time - t0 < hours * HOUR_S:
		while not price_marks.is_empty() and m.state.world_time - t0 >= price_marks[0] * 60.0:
			print_prices(m, market_sys, price_marks.pop_front() as int, seed_value)
		var f0 := m.state.world_time
		for i in STEP_FRAMES:
			await tree.physics_frame
		sample_foundry(m, acc, m.state.world_time - f0)
		var o := await a.obs()
		var selfd: Variant = o.get("self")
		if not (selfd is Dictionary):
			out["error"] = "agent ship lost"
			break
		var sd := selfd as Dictionary
		var docked := str(sd.get("docked_at", "")) if sd.get("docked_at") != null else ""
		if phase != last_phase:
			a.note("t=%d phase %s sys=%d docked=%s" % [ni(m.state.world_time - t0), phase, ni((o.get("nav", {}) as Dictionary).get("system_id", -1)), docked])
			last_phase = phase
		match phase:
			"plan":
				plan = await _plan_chain(a, stations_of(m, [market_sys]))
				if plan.is_empty() and not last_source.is_empty():
					# The record of that shelf is from the day the agent left it empty: go and look again.
					plan = {"source": last_source}
				if plan.is_empty():
					a.note("no source station known")
					idle_since = a.now
					phase = "idle"
				else:
					phase = "go_source"
			"go_source":
				if docked == str(plan["source"]):
					last_source = docked
					phase = "shop"
				else:
					await _navigate(a, o, market_sys, str(plan["source"]), docked)
			"shop":
				# Sell the alloy aboard first (it came from the base), then buy titanium and steel for the foundry.
				var goods := sd.get("goods", {}) as Dictionary
				if supplied:
					_restock(m, market_sys, docked)
				if nf(goods.get(Economy.ALLOY, 0.0)) > 0.0:
					var rs := await a.cmd("sell", {"item": Economy.ALLOY, "units": 0.0})
					sold_units += nf((rs.get("data", {}) as Dictionary).get("units", 0.0))
					a.note("sell alloy -> %s" % str(rs.get("code", "")))
				var bs := await a.pull("econ_base", {"base": "home"})
				var have_steel := nf((bs.get("storage", {}) as Dictionary).get(Economy.STEEL, 0.0))
				var prices_t := await a.pull("econ_prices", {"item": Economy.TITANIUM})
				var prices_s := await a.pull("econ_prices", {"item": Economy.STEEL})
				var ti_row: Variant = prices_t.get("best_buy")
				var st_row: Variant = prices_s.get("best_buy")
				var credits := nf(sd.get("credits", 0))
				var ti_units := 0.0
				if ti_row is Dictionary:
					ti_units = floorf(minf(nf((ti_row as Dictionary)["stock"]) * 0.95, credits * 0.3 / maxf(nf((ti_row as Dictionary)["price"]), 1.0)))
				# One titanium goes with two steel: both have to fit into what the hold has free (the alloy above is sold by now).
				var room := nf(sd.get("cargo_free", 0.0)) + nf(goods.get(Economy.ALLOY, 0.0))
				var fits := (room + have_steel) / 3.0
				if 2.0 * fits < have_steel:
					fits = minf(room, have_steel * 0.5)
				ti_units = floorf(minf(ti_units, fits))
				if ti_units >= 1.0:
					var rt := await a.cmd("buy", {"item": Economy.TITANIUM, "units": ti_units})
					a.note("buy titanium x%d -> %s" % [ni(ti_units), str(rt.get("code", ""))])
				var steel_need := maxf(2.0 * ti_units - have_steel, 0.0)
				if steel_need >= 1.0 and st_row is Dictionary:
					var rs2 := await a.cmd("buy", {"item": Economy.STEEL, "units": minf(steel_need, floorf(nf((st_row as Dictionary)["stock"]) * 0.95))})
					a.note("buy steel -> %s" % str(rs2.get("code", "")))
				expect_alloy = ti_units + nf(goods.get(Economy.TITANIUM, 0.0))
				if ti_units < 1.0 and nf(goods.get(Economy.TITANIUM, 0.0)) < 1.0:
					# Empty shelf: wait docked and look again, the shelf refills with the site's production.
					next_shop_t = a.now + IDLE_RETRY_S
					phase = "wait_shelf"
				else:
					var ru := await a.cmd("undock", {})
					if ru.get("ok", false) as bool:
						phase = "go_home"
			"wait_shelf":
				if a.now >= next_shop_t:
					phase = "shop"
			"go_home":
				if docked == "home":
					phase = "deliver"
				else:
					await _navigate(a, o, home_id, "home", docked)
			"deliver":
				for item: String in [Economy.TITANIUM, Economy.STEEL]:
					var rm := await a.cmd("move_cargo", {"item": item, "units": 0.0, "to": "station"})
					a.note("move %s to station -> %s" % [item, str(rm.get("code", ""))])
				if not port_set:
					var rk := await a.cmd("factory.set_keep", {"base": "home", "item": Economy.ALLOY, "units": 0.0})
					a.note("set_keep -> %s" % str(rk.get("code", "")))
					port_set = true
				legs += 1
				await_until = a.now + AWAIT_ALLOY_S
				phase = "await_alloy"
			"await_alloy":
				# The foundry works while the agent waits docked; then the alloy goes aboard for the market.
				var bs2 := await a.pull("econ_base", {"base": "home"})
				var alloy := nf((bs2.get("storage", {}) as Dictionary).get(Economy.ALLOY, 0.0))
				if alloy >= expect_alloy or a.now >= await_until:
					if alloy >= 1.0:
						var rc := await a.cmd("move_cargo", {"item": Economy.ALLOY, "units": 0.0, "to": "ship"})
						a.note("alloy to ship x%d -> %s" % [ni(alloy), str(rc.get("code", ""))])
						alloy_made += alloy
					var ru2 := await a.cmd("undock", {})
					if ru2.get("ok", false) as bool:
						phase = "plan"
			"idle":
				# Nothing in stock anywhere the owner knows: wait for the shelves to refill, then look again.
				if docked != "home":
					await _navigate(a, o, home_id, "home", docked)
				elif a.now - idle_since >= IDLE_RETRY_S:
					phase = "plan"
		if phase == "idle" and idle_since < 0.0:
			idle_since = a.now
	var elapsed := maxf(m.state.world_time - t0, 1.0)
	var credits1 := m.seats.record.credits()
	alloy_made += m.station.amount(Economy.ALLOY)
	out["alloy_made"] = alloy_made
	out["legs"] = legs
	out["profit"] = credits1 - credits0
	out["game_s"] = elapsed
	out["profit_per_h"] = nf(credits1 - credits0) * HOUR_S / elapsed
	out["idle_share"] = idle_share(acc)
	out["idle_share_after_first"] = idle_share_after_first(acc)
	out["commands"] = a.commands
	out["commands_per_h"] = nf(a.commands) * HOUR_S / elapsed
	out["refusals"] = ",".join(a.refusals)
	var refusal_events: Array[String] = []
	for ev in a.events_of("command"):
		if not (ev.get("ok", true) as bool):
			refusal_events.append("%s:%s" % [str(ev.get("cmd", "")), str(ev.get("code", ""))])
	out["refusal_events"] = ",".join(refusal_events)
	out["agent_log"] = a.log_lines
	out["foundry"] = acc
	out["wall_s"] = nf(Time.get_ticks_msec() - t_wall) / 1000.0
	a.c.close()
	SeatPort.of(m).stop()
	await unboot(m)
	return out


## The supplier of the `supplied` scenario: tops the shelves of station `station_id` up to a level the foundry cannot empty in
## an hour (a scenario setting, the agent does not see it except through the shelf it finds).
static func _restock(m: Main, system: int, station_id: String) -> void:
	var gal := m.state.galaxy
	for e in SystemContent.describe(gal.get_system(system), gal).stations:
		if str(e["id"]) != station_id:
			continue
		for item: String in [Economy.TITANIUM, Economy.STEEL]:
			var want := 1500.0 if item == Economy.TITANIUM else 3000.0
			var have := Market.stock(m.state, e, item)
			if have < want:
				Market.apply(m.state, e, item, want - have)
		return


## The source station of the inputs: the one with the cheapest titanium in stock among those the owner knows.
static func _plan_chain(a: Agent, stations: Array[String]) -> Dictionary:
	var b: Variant = _best_of(await _look(a, stations), Economy.TITANIUM)["best_buy"]
	if not (b is Dictionary):
		return {}
	return {"source": str((b as Dictionary)["station"])}
