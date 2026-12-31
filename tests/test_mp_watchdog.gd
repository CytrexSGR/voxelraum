extends SceneTree
## Multiplayer stage 1, package 1.13: SeatWatchdog (docs/plan-mp-stage1.md, 3.7, 4/1.13): stuck detection, safe orders,
## parking, the "parked" gate and the seat-port budget op. Times are game time: physics ticks / 60 (MP4).
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_mp_watchdog.gd
## WD_ONLY=a,b runs only the named tests (slot fly_to_unreachable follow_unreachable wingman_follow idle shared_credits status_poll default_600
## fail_streak park_unpark budget_op refusals refusals_real k8_replay).
## S14 (docs/plan-sandbox-track.md): `refusals*` and `k8_replay` cover the refused-command watchdog; the replay feeds the commands of the
## K8 soak of 2026-12-07 (tests/fixtures/k8_soak_commands.jsonl, the first 150 commands of the real log) through `Commands.executed`.
## `mp_stuck_game_s` is lowered to 60 (20 where the test only needs the count) to keep the run short; `default_600`
## runs at the shipped value. The tests `stall` and `fail_test` are two executors registered here: one never gets
## anywhere, one fails at once (a real failing go_dock needs a station that vanishes; the watchdog counts by name).

const HZ := 60
const CHECK := 60   # the watchdog looks every 60 ticks
const TOKEN := "test-token-budget-0123456789-abcd"
const SEAT := "agent:budget"

var _failed := 0
var _main: Main
var _ap: Autopilots
var _cmds: Commands
var _wd: SeatWatchdog
var _n := 0
var _stuck: Array[Dictionary] = []     # {"seat", "info", "tick"}
var _parked: Array[Dictionary] = []    # {"seat", "reason"}
var _executed: Array[Dictionary] = []  # {"seat", "cmd", "origin", "ok"}
var _saved_game_s := 600.0
var _port: SeatPort


class StallExec extends IntentExecutor:
	func start(_ctx: AutopilotCtx, it: Intent) -> void:
		it.phase = "stalled"
		it.goal_dist_m = 1000.0

	func tick(_ctx: AutopilotCtx, it: Intent, _delta: float) -> void:
		it.goal_dist_m = 1000.0


class FailExec extends IntentExecutor:
	func tick(_ctx: AutopilotCtx, it: Intent, _delta: float) -> void:
		it.state = Intent.State.FAILED
		it.reason = "never works"


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _want(name: String) -> bool:
	var only := OS.get_environment("WD_ONLY")
	return only == "" or only.split(",").has(name)


func _run() -> void:
	await process_frame
	InputSetup.install()
	var scratch := OS.get_user_data_dir().path_join("mp_watchdog_saves")
	DirAccess.make_dir_recursive_absolute(scratch)
	var tokens := scratch.path_join("tokens.json")
	var f := FileAccess.open(tokens, FileAccess.WRITE)
	f.store_string(JSON.stringify({"seats": [{"token": TOKEN, "seat": SEAT, "kind": "agent", "name": "Budget", "role": "pilot"}]}))
	f.close()
	_saved_game_s = Tuning.g().mp_stuck_game_s
	_main = await MpBoot.boot(self, 1, "home", scratch)
	_hook()
	_check("setup: the watchdog node exists and the parked gate is installed", _wd != null and _cmds != null)
	if _want("slot"):
		_test_slot()
	# Both want the station whole. Follow first: after other orders in the same process the ship has slipped to its goal
	# 10 m behind the marker inside the hull.
	if _want("follow_unreachable"):
		await _test_follow_unreachable()
		await _reboot()
	if _want("fly_to_unreachable"):
		await _test_fly_to_unreachable()
	if _want("wingman_follow"):
		await _test_wingman_follow()
	if _want("idle"):
		await _test_idle()
	if _want("fail_streak"):
		await _test_fail_streak()
	if _want("park_unpark"):
		await _test_park_unpark()
	if _want("shared_credits"):
		await _test_shared_credits()
	if _want("status_poll"):
		await _test_status_poll()
	if _want("budget_op"):
		await _test_budget_op(tokens)
	if _want("default_600"):
		await _test_default_600()
	if _want("refusals"):
		await _test_refusals()
	if _want("refusals_real"):
		await _test_refusals_real()
	if _want("shipless"):
		await _test_shipless()
	if _want("k8_replay"):
		await _test_k8_replay()
	Tuning.g().mp_stuck_game_s = _saved_game_s
	await MpBoot.free_main(_main)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _reboot() -> void:
	await MpBoot.free_main(_main)
	_main = await MpBoot.boot(self, 1, "home", OS.get_user_data_dir().path_join("mp_watchdog_saves"))
	_hook()


func _hook() -> void:
	_ap = Autopilots.of(_main)
	_cmds = Commands.of(_main)
	_wd = SeatWatchdog.of(_main)
	_port = SeatPort.of(_main)
	_wd.stuck.connect(func(seat_id: String, info: Dictionary) -> void:
		_stuck.append({"seat": seat_id, "info": info, "tick": _main.host_tick()}))
	_wd.parked.connect(func(seat_id: String, reason: String) -> void: _parked.append({"seat": seat_id, "reason": reason}))
	_cmds.executed.connect(func(seat_id: String, cmd: String, _a: Dictionary, r: CmdResult, origin: String) -> void:
		_executed.append({"seat": seat_id, "cmd": cmd, "origin": origin, "ok": r.ok, "code": r.code}))
	_ap.register_executor("stall", StallExec.new(), {"level": "L1", "rate": "intent", "summary": "Test: never gets anywhere.", "args": {}})
	_ap.register_executor("fail_test", FailExec.new(), {"level": "L1", "rate": "intent", "summary": "Test: fails at once.", "args": {}})


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _agent(at: Vector3, id := "") -> PlayerSession:
	_n += 1
	if id == "":
		id = "agent:w%d" % _n
	var seat := _main.seats.add_seat(id, PlayerSession.Kind.AGENT, "Test %d" % _n)
	var ship := _main.spawn_ship_here(Blueprints.player(), 0, Transform3D(Basis.IDENTITY, at))
	_main.seats.set_ship(id, ship)
	return seat


func _release(seat: PlayerSession) -> void:
	var s := seat.ship
	_main.seats.remove_seat(seat.id)
	if s != null and is_instance_valid(s):
		s.queue_free()


func _forget() -> void:
	_stuck.clear()
	_parked.clear()
	_executed.clear()


## A clear spot far from everything (as test_mp_autopilot does).
func _spot(i: int) -> Vector3:
	return _main.player.global_position + Vector3(9000.0 + 1500.0 * float(i), 600.0 * float(i % 3), -9000.0)


## Centre of the solid cell of the home station nearest its centre of mass: a point inside the hull.
func _hull_point() -> Vector3:
	var st := _main.station
	var best := -1
	var best_d := INF
	var com := st.com_world()
	for i in st.grid.cells.size():
		if st.grid.cells[i] != 0:
			var d := st.cell_world(i).distance_squared_to(com)
			if d < best_d:
				best_d = d
				best = i
	return st.cell_world(best)


func _submit(seat: PlayerSession, cmd: String, args: Dictionary, origin := "system") -> CmdResult:
	return _cmds.submit(seat.id, cmd, args, origin)


func _kinds(seat: PlayerSession) -> Array[String]:
	var out: Array[String] = []
	for e in Observer.of(_main).events_since(seat.id, 0):
		out.append(e["k"] as String)
	return out


## Physics ticks until the watchdog reports a stuck for `seat`, at most `max_ticks`; returns the ticks used, -1 = none.
func _until_stuck(seat: PlayerSession, max_ticks: int) -> int:
	var known := 0
	for s in _stuck:
		if s["seat"] == seat.id:
			known += 1
	for i in max_ticks:
		await physics_frame
		if i % 300 == 0 and OS.get_environment("WD_TRACE") != "":
			var it := _ap.current(seat.id)
			print("TR %.0f s intent=%s dist=%.0f on=%s alive=%s" % [float(i) / HZ, it.name if it != null else "-", it.goal_dist_m if it != null else -1.0, str(it.on_station if it != null else false), str(seat.ship != null and is_instance_valid(seat.ship) and seat.ship.alive)])
		var now := 0
		for s in _stuck:
			if s["seat"] == seat.id:
				now += 1
		if now > known:
			return i + 1
	return -1


# --- tests ---------------------------------------------------------------------------------------

func _test_slot() -> void:
	_check("slot: SeatWatchdog is a Main child created from the MP slot", _wd != null and _wd.get_parent() == _main)
	_check("slot: the unpark API the agents panel looks for exists", _wd.has_method("unpark") and _wd.has_method("safe_orders"))


func _test_fly_to_unreachable() -> void:
	Tuning.g().mp_stuck_game_s = 60.0
	_forget()
	var seat := _agent(_main.station.com_world() + Vector3(3000.0, 200.0, 1500.0))
	var p := _hull_point()
	var r := _submit(seat, "fly_to", {"pos": [p.x, p.y, p.z], "stop_m": 5.0}, "seat")
	_check("fly_to_unreachable: accepted", r.ok, r.code + " " + r.reason)
	var order := _ap.current(seat.id)
	for i in 400 * HZ:
		await physics_frame
		if order.state != Intent.State.ACTIVE:
			break
	_check("fly_to_unreachable: the order gives up by itself and says why", order.state == Intent.State.FAILED
			and order.reason == FlyToExec.STALL_REASON, "state %d '%s'" % [order.state, order.reason])
	_check("fly_to_unreachable: before the seat counts as stuck", _stuck.is_empty(), str(_stuck))
	# An order that stays active and gets nowhere is still the watchdog's. A fresh seat: a new order alone does not restart the clock.
	_release(seat)
	seat = _agent(_main.station.com_world() + Vector3(-3000.0, 200.0, -1500.0))
	_forget()
	_check("fly_to_unreachable: stall accepted", _submit(seat, "stall", {}, "seat").ok)
	var t0 := _main.host_tick()
	var used := await _until_stuck(seat, 400 * HZ)
	var secs := float(used) / HZ
	print("MEASURE fly_to_unreachable: stuck after %.1f s game time (mp_stuck_game_s 60)" % secs)
	_check("fly_to_unreachable: stuck fires", used > 0)
	if used > 0:
		var info := _stuck[0]["info"] as Dictionary
		_check("fly_to_unreachable: not before one window has passed", secs >= 60.0, "%.1f s" % secs)
		_check("fly_to_unreachable: the event names the intent and a reason", info["intent"] == "stall" and str(info["reason"]).begins_with("no progress"), str(info))
		_check("fly_to_unreachable: the stuck event is in the seat's ring", _kinds(seat).has("stuck"), str(_kinds(seat)))
		var cur := _ap.current(seat.id)
		_check("fly_to_unreachable: safe orders ran (go_dock or hold)", cur != null and (cur.name == "go_dock" or cur.name == "hold"), str(cur.name if cur != null else "none"))
		var sys := 0
		var fire := false
		for e in _executed:
			if e["seat"] == seat.id and e["origin"] == "system":
				sys += 1
				fire = fire or e["cmd"] == "fire_policy"
		_check("fly_to_unreachable: safe orders carry origin system, fire_policy among them", sys >= 2 and fire, "%d" % sys)
		_check("fly_to_unreachable: fire policy is return", _ap.fire_policy_of(seat.id) == "return")
		_check("fly_to_unreachable: one stuck does not park", seat.parked == "")
	_check("fly_to_unreachable: t0 sanity", _main.host_tick() > t0)
	_release(seat)


func _test_follow_unreachable() -> void:
	Tuning.g().mp_stuck_game_s = 60.0
	_forget()
	var hull := _hull_point()
	var marker := _agent(hull + Vector3(0, 0, 0), "agent:marker")
	marker.ship.freeze = true
	marker.ship.global_position = hull
	var seat := _agent(_main.station.com_world() + Vector3(2500.0, 200.0, 1500.0))
	var r := _submit(seat, "follow", {"body": NetIds.of(_main).id_of(marker.ship), "range_m": 10.0}, "seat")
	_check("follow_unreachable: accepted", r.ok, r.code + " " + r.reason)
	var used := await _until_stuck(seat, 400 * HZ)
	print("MEASURE follow_unreachable: stuck after %.1f s game time" % (float(used) / HZ))
	var cur := _ap.current(seat.id)
	_check("follow_unreachable: stuck fires (standing, but off station)", used > 0, "intent %s, distance to the marker %.1f m" % [str(cur.to_dict() if cur != null else "none"), seat.ship.global_position.distance_to(marker.ship.global_position)])
	if used > 0:
		var info := _stuck[0]["info"] as Dictionary
		_check("follow_unreachable: intent follow", info["intent"] == "follow", str(info))
	_release(seat)
	_release(marker)


func _test_wingman_follow() -> void:
	Tuning.g().mp_stuck_game_s = 60.0
	_forget()
	var o := _spot(1)
	var lead := _agent(o, "agent:lead")
	var seat := _agent(o + Vector3(0, 0, 90))
	var r := _submit(seat, "follow", {"body": NetIds.of(_main).id_of(lead.ship)}, "seat")
	_check("wingman_follow: accepted", r.ok, r.code + " " + r.reason)
	await _frames(2 * 60 * HZ)
	var it := _ap.current(seat.id)
	_check("wingman_follow: no stuck in 2x mp_stuck_game_s while following", _stuck.is_empty(), str(_stuck))
	_check("wingman_follow: still following and on station", it != null and it.name == "follow" and it.on_station, str(it.to_dict() if it != null else {}))
	_release(seat)
	_release(lead)


func _test_idle() -> void:
	Tuning.g().mp_stuck_game_s = 60.0
	_forget()
	var seat := _agent(_spot(2))
	await _frames(2 * 60 * HZ)
	_check("idle: a seat without an intent is never stuck (2x mp_stuck_game_s)", _stuck.is_empty() and seat.parked == "", str(_stuck))
	_release(seat)


## Stage 1 seats share the owner's record: its balance moving (the owner plays, a second agent earns) must not reset a
## stuck seat's clock.
func _test_shared_credits() -> void:
	Tuning.g().mp_stuck_game_s = 60.0
	_forget()
	var seat := _agent(_spot(4))
	_check("shared_credits: stall accepted", _submit(seat, "stall", {}, "seat").ok)
	var used := -1
	for i in 6:
		_main.seats.record.add_credits(1)
		used = await _until_stuck(seat, 30 * HZ)
		if used > 0:
			break
	_check("shared_credits: stuck fires although the shared balance keeps changing", used > 0 or not _stuck.is_empty(), str(_stuck))
	_release(seat)


func _test_fail_streak() -> void:
	Tuning.g().mp_stuck_game_s = 600.0   # only the streak can trigger here
	_forget()
	var seat := _agent(_spot(3))
	for i in 4:
		_check("fail_streak: failing order %d accepted" % (i + 1), _submit(seat, "fail_test", {}, "seat").ok)
		await _frames(2)
	await _frames(CHECK)
	_check("fail_streak: 4 failures in a row are not stuck", _stuck.is_empty(), str(_stuck))
	_submit(seat, "fail_test", {}, "seat")
	await _frames(2)
	var used := await _until_stuck(seat, 2 * CHECK)
	_check("fail_streak: the 5th failure in a row is stuck within one check", used > 0)
	if used > 0:
		var info := _stuck[0]["info"] as Dictionary
		_check("fail_streak: reason names the intent", str(info["reason"]).begins_with("fail_test failed 5"), str(info))
	# A success between failures restarts the count.
	_forget()
	var s2 := _agent(_spot(4))
	for i in 3:
		_submit(s2, "fail_test", {})
		await _frames(2)
	var here := s2.ship.global_position
	_check("fail_streak: a short fly_to is accepted", _submit(s2, "fly_to", {"pos": [here.x + 3.0, here.y, here.z]}).ok)
	await _frames(10 * HZ)   # arrives (stop_m 30): DONE resets the streak
	for i in 3:
		_submit(s2, "fail_test", {})
		await _frames(2)
	await _frames(2 * CHECK)
	_check("fail_streak: 3 + success + 3 is not stuck", _stuck.is_empty(), str(_stuck))
	_release(seat)
	_release(s2)


func _test_park_unpark() -> void:
	Tuning.g().mp_stuck_game_s = 20.0
	_forget()
	var seat := _agent(_spot(5))
	for round in 3:
		_check("park_unpark: stall order %d accepted" % (round + 1), _submit(seat, "stall", {}, "seat").ok, str(seat.parked))
		var used := await _until_stuck(seat, 120 * HZ)
		_check("park_unpark: stuck %d fires" % (round + 1), used > 0)
		await _frames(2)
	_check("park_unpark: three stuck within an hour park the seat", seat.parked == "stuck", seat.parked)
	_check("park_unpark: signal parked came once with reason stuck", _parked.size() == 1 and _parked[0]["reason"] == "stuck", str(_parked))
	var kinds := _kinds(seat)
	_check("park_unpark: events stuck and parked are in the ring", kinds.count("stuck") == 3 and kinds.has("parked"), str(kinds))
	var r := _submit(seat, "hold", {}, "seat")
	_check("park_unpark: a command from the seat gets parked", not r.ok and r.code == "parked", r.code)
	r = _submit(seat, "stall", {}, "seat")
	_check("park_unpark: an intent from the seat gets parked", not r.ok and r.code == "parked", r.code)
	r = _submit(seat, "status", {}, "seat")
	_check("park_unpark: status still works", r.ok, r.code)
	r = _submit(seat, "catalog", {}, "seat") if _cmds.has_command("catalog") else CmdResult.success()
	_check("park_unpark: catalog still works", r.ok, r.code)
	_check("park_unpark: the observation still works", not Observer.of(_main).observe(seat.id).is_empty())
	r = _submit(seat, "hold", {}, "system")
	_check("park_unpark: origin system passes the gate", r.ok, r.code)
	var parked_ticks := _main.host_tick()
	await _frames(2 * CHECK)
	_check("park_unpark: a parked seat raises no further stuck", _stuck.size() == 3, str(_stuck.size()))
	_wd.unpark(seat.id)
	_check("park_unpark: unpark clears the park", seat.parked == "")
	r = _submit(seat, "stall", {}, "seat")
	_check("park_unpark: the seat can act again", r.ok, r.code)
	_wd.unpark(seat.id)
	_check("park_unpark: unpark of an active seat is harmless", seat.parked == "")
	_check("park_unpark: tick sanity", _main.host_tick() > parked_ticks)
	_release(seat)


func _test_budget_op(tokens: String) -> void:
	_forget()
	var seat := _agent(_spot(6))
	_submit(seat, "stall", {}, "seat")
	var r := _wd.on_budget(seat, {"state": "warn", "used": 800, "limit": 1000, "window": "hour"})
	_check("budget_op: warn is ok and does not park", r["ok"] == true and seat.parked == "")
	_check("budget_op: warn pushes a budget event", _kinds(seat).has("budget"), str(_kinds(seat)))
	var ev := Observer.of(_main).events_since(seat.id, 0)
	_check("budget_op: the event carries state, used and limit", ev.size() > 0 and ev[ev.size() - 1].get("state", "") == "warn" and ev[ev.size() - 1].get("used", 0) == 800, str(ev))
	_check("budget_op: warn leaves the intent alone", _ap.current(seat.id) != null and _ap.current(seat.id).name == "stall")
	_wd.on_budget(seat, {"state": "exhausted", "used": 1000, "limit": 1000, "window": "hour"})
	_check("budget_op: exhausted parks with reason budget", seat.parked == "budget", seat.parked)
	var cur := _ap.current(seat.id)
	_check("budget_op: exhausted ran safe orders (go_dock or hold)", cur != null and (cur.name == "go_dock" or cur.name == "hold"), str(cur.name if cur != null else "none"))
	_check("budget_op: parked signal says budget", _parked.size() == 1 and _parked[0]["reason"] == "budget", str(_parked))
	var cr := _submit(seat, "hold", {}, "seat")
	_check("budget_op: a parked seat gets parked", not cr.ok and cr.code == "parked", cr.code)
	_wd.on_budget(seat, {"state": "ok", "used": 0, "limit": 1000, "window": "hour"})
	_check("budget_op: ok un-parks a budget park", seat.parked == "", seat.parked)
	_check("budget_op: the seat can act again", _submit(seat, "hold", {}, "seat").ok)
	# A stuck park is not lifted by a budget ok.
	seat.parked = "stuck"
	_wd.on_budget(seat, {"state": "ok", "used": 0, "limit": 1000, "window": "hour"})
	_check("budget_op: ok does not lift a stuck park", seat.parked == "stuck", seat.parked)
	seat.parked = ""
	_release(seat)
	# Through the seat port, as the bridge sends it.
	var err := _port.start(0, false, tokens)
	_check("budget_op: the port opens", err == OK, str(err))
	var c := MpPortClient.new()
	c.connect_to(_port.port())
	var w := await c.hello(TOKEN)
	_check("budget_op: hello", w.get("type", "") == "welcome", str(w))
	var rep := await c.request("budget", {"state": "exhausted", "used": 5, "limit": 5, "window": "session"})
	var res := rep.get("result", {}) as Dictionary
	_check("budget_op: port reply is ok", rep.get("type", "") == "result" and res.get("ok", false) == true, str(rep))
	var ps := _main.seats.get_seat(SEAT)
	_check("budget_op: over the port the seat is parked for budget", ps != null and ps.parked == "budget", str(ps.parked if ps != null else "no seat"))
	rep = await c.request("budget", {"state": "ok", "used": 0, "limit": 5, "window": "session"})
	_check("budget_op: over the port ok lifts it", ps != null and ps.parked == "", str(ps.parked if ps != null else ""))
	c.peer.close()
	_port.stop()


func _test_default_600() -> void:
	Tuning.g().mp_stuck_game_s = _saved_game_s
	_check("default_600: the shipped value is 600", is_equal_approx(_saved_game_s, 600.0), str(_saved_game_s))
	_forget()
	var seat := _agent(_spot(7))
	await _frames(CHECK * 2)
	var t0 := _main.host_tick()
	_submit(seat, "stall", {}, "seat")
	var used := await _until_stuck(seat, 700 * HZ)
	var secs := float(_stuck[0]["tick"] as int - t0) / HZ if used > 0 else -1.0
	print("MEASURE default_600: stuck %.1f s of game time after the order (mp_stuck_game_s 600)" % secs)
	_check("default_600: stuck within [600, 662] s after the order", secs >= 600.0 and secs <= 662.0, "%.1f" % secs)
	_release(seat)


## A seat that only polls `status` (it carries the shared balance as `credits`) is still stuck.
func _test_status_poll() -> void:
	Tuning.g().mp_stuck_game_s = 60.0
	_forget()
	var seat := _agent(_spot(4))
	_check("status_poll: stall accepted", _submit(seat, "stall", {}, "seat").ok)
	var used := -1
	for i in 12:
		_check("status_poll: status answers", _submit(seat, "status", {}, "seat").ok)
		used = await _until_stuck(seat, 10 * HZ)
		if used > 0:
			break
	_check("status_poll: stuck fires although the agent polls status every 10 s", used > 0, str(_stuck))
	_release(seat)


# --- S14: refused commands in a row -----------------------------------------------------------------

## One command result as the command layer announces it (`Commands.executed`), origin "seat".
func _feed(seat: PlayerSession, cmd: String, code: String, origin := "seat") -> void:
	var r := CmdResult.success() if code == "ok" else CmdResult.fail(code, "test %s" % code)
	_cmds.executed.emit(seat.id, cmd, {}, r, origin)


func _test_refusals() -> void:
	var n := SeatWatchdog.REFUSAL_STREAK
	_check("refusals: the streak limit is 10 (plan S14)", n == 10, str(n))
	_forget()
	var seat := _agent(_spot(8))
	for i in n - 1:
		_feed(seat, "mine", "invalid_target")
	_check("refusals: %d refused in a row do not park" % (n - 1), seat.parked == "", seat.parked)
	# An accepted action restarts the count.
	_feed(seat, "go_sell", "ok")
	for i in n - 1:
		_feed(seat, "mine", "invalid_target")
	_check("refusals: 9 + an accepted action + 9 do not park", seat.parked == "", seat.parked)
	# Queries, `say` and `status` do not restart it; the host's own and paused/rate-limited answers are no refusals.
	_feed(seat, "status", "ok")
	_feed(seat, "say", "ok")
	_feed(seat, "mine", "paused")
	_feed(seat, "mine", "rate_limited")
	_feed(seat, "mine", "internal")
	for i in 3 * n:
		_feed(seat, "follow", "no_ship")   # a wingman between death and respawn: a state, no mistake
	_feed(seat, "mine", "invalid_target", "system")
	_check("refusals: queries, paused, rate_limited, internal, no_ship and system origin neither count nor reset", seat.parked == "", seat.parked)
	_feed(seat, "mine", "invalid_target")   # the 10th of the streak (the 9 from before the queries count on)
	_check("refusals: the 10th refusal parks at once (not at the next check)", seat.parked == "stuck", seat.parked)
	await _frames(2)
	var kinds := _kinds(seat)
	_check("refusals: stuck event, parked event, alerts", kinds.has("stuck") and kinds.has("parked"), str(kinds))
	var info: Dictionary = {}
	for e in Observer.of(_main).events_since(seat.id, 0):
		if e["k"] == "stuck":
			info = e
	_check("refusals: the stuck mark names the refusals", str(info.get("reason", "")).contains("refused 10 times"), str(info))
	_check("refusals: signal parked came once with reason stuck", _parked.size() == 1 and _parked[0]["reason"] == "stuck", str(_parked))
	_check("refusals: signal stuck came once", _stuck.size() == 1, str(_stuck))
	# More refusals after the park are not counted again.
	for i in 12:
		_feed(seat, "mine", "invalid_target")
	await _frames(2)
	_check("refusals: no second stuck mark while parked", _stuck.size() == 1, str(_stuck.size()))
	_wd.unpark(seat.id)
	for i in n - 1:
		_feed(seat, "mine", "invalid_target")
	_check("refusals: unpark starts the count again", seat.parked == "", seat.parked)
	_release(seat)


## `no_ship` is free only for the respawn gap: a seat that stays shipless is parked (the stuck timer cannot see it, it has
## no intent), and a seat that gets its ship back is not.
func _test_shipless() -> void:
	var t := Tuning.g()
	var saved := t.mp_wingman_respawn_s
	t.mp_wingman_respawn_s = 5.0   # grace = 5 + SHIPLESS_MARGIN_S game seconds
	var grace := t.mp_wingman_respawn_s + SeatWatchdog.SHIPLESS_MARGIN_S
	_forget()
	# A wingman in a respawn gap: asks once per game second for the grace, is not parked, gets its ship, is fine.
	var seat := _agent(_spot(12))
	_main.seats.set_ship(seat.id, null)
	for i in int(grace):
		_feed(seat, "follow", "no_ship")
		await _frames(HZ)
	_check("shipless: no_ship inside the respawn gap does not park", seat.parked == "", seat.parked)
	var ship := _main.spawn_ship_here(Blueprints.player(), 0, Transform3D(Basis.IDENTITY, _spot(12)))
	_main.seats.set_ship(seat.id, ship)
	_feed(seat, "follow", "ok")
	_main.seats.set_ship(seat.id, null)
	for i in 3 * SeatWatchdog.REFUSAL_STREAK:
		_feed(seat, "follow", "no_ship")
	_check("shipless: a new gap after the ship came back starts a new grace", seat.parked == "", seat.parked)
	_release(seat)
	# A seat that stays shipless for good: parked with a stuck mark after the grace and 10 more answers.
	_forget()
	var seat2 := _agent(_spot(13))
	_main.seats.set_ship(seat2.id, null)
	var sent := 0
	var secs := 0
	while seat2.parked == "" and secs < 3 * int(grace) + 3 * SeatWatchdog.REFUSAL_STREAK:
		_feed(seat2, "hold", "no_ship")
		sent += 1
		secs += 1
		await _frames(HZ)
	print("MEASURE shipless: parked after %d no_ship answers over %d game s (grace %.0f s)" % [sent, secs, grace])
	_check("shipless: a permanently shipless seat is parked", seat2.parked == "stuck", seat2.parked)
	_check("shipless: not before the grace is over", secs > int(grace), str(secs))
	_check("shipless: no more than the grace plus %d answers" % SeatWatchdog.REFUSAL_STREAK,
		sent <= int(grace) + SeatWatchdog.REFUSAL_STREAK + 1, str(sent))
	await _frames(2)
	_check("shipless: the stuck mark is set", _stuck.size() == 1 and _kinds(seat2).has("stuck"), str(_stuck))
	_release(seat2)
	t.mp_wingman_respawn_s = saved


## The real path: ten refused `mine` orders through `Commands.submit`; after that a well-formed order is answered by the
## parked gate (a malformed one is still `bad_args`/`invalid_target`: `Commands.submit` checks arguments before the gates).
func _test_refusals_real() -> void:
	_forget()
	var seat := _agent(_spot(9))
	var codes: Array[String] = []
	for i in 10:
		var r := _submit(seat, "mine", {"rock": 4000}, "seat")
		codes.append(r.code)
	for i in 2:
		codes.append(_submit(seat, "hold", {}, "seat").code)
	print("MEASURE refusals_real: codes %s" % str(codes))
	_check("refusals_real: the first 10 are invalid_target", codes.slice(0, 10).all(func(c: String) -> bool: return c == "invalid_target"), str(codes))
	_check("refusals_real: the 11th is refused by the parked gate", codes[10] == "parked" and codes[11] == "parked", str(codes))
	_check("refusals_real: the seat is parked as stuck", seat.parked == "stuck", seat.parked)
	await _frames(2)
	var sys_cmds := _executed.filter(func(e: Dictionary) -> bool: return e["seat"] == seat.id and e["origin"] == "system")
	_check("refusals_real: safe orders were sent (origin system)", sys_cmds.size() >= 2, str(sys_cmds))
	_check("refusals_real: a parked seat still reads status", _submit(seat, "status", {}, "seat").ok)
	_release(seat)


## The K8 soak of 2026-12-07: the local model repeated `mine` on a depleted rock 911 times and nothing parked it.
## Replay of the first 150 commands of that log: the seat must be parked at the 10th refusal of the first long streak.
func _test_k8_replay() -> void:
	_forget()
	var seat := _agent(_spot(10))
	var rows := _fixture_rows()
	_check("k8_replay: the fixture has 150 commands", rows.size() == 150, str(rows.size()))
	var streak := 0
	var parked_after := -1
	var refused_total := 0
	var first_streak_start := -1
	var streak_at_park := 0
	for i in rows.size():
		var r := rows[i]
		if seat.parked == "":
			_cmds.executed.emit(seat.id, r["cmd"] as String, r["args"] as Dictionary, _result_of(r), "seat")
			if r["ok"] as bool:
				streak = 0
			else:
				streak += 1
				refused_total += 1
				if streak == 1:
					first_streak_start = i
			if seat.parked != "" and parked_after < 0:
				parked_after = i
				streak_at_park = streak
	print("MEASURE k8_replay: parked at command %d of the log (streak started at %d), %d refusals in the whole replay, refusals in the streak at the park: %d" % [parked_after, first_streak_start, refused_total, streak_at_park])
	_check("k8_replay: the seat is parked", seat.parked == "stuck", seat.parked)
	_check("k8_replay: parked after <= 10 refusals in a row (plan S14 green)", streak_at_park >= 1 and streak_at_park <= 10, str(streak_at_park))
	_check("k8_replay: parked inside the first 15-refusal streak, not later", parked_after >= 0 and parked_after < 32 + 15, str(parked_after))
	_check("k8_replay: nothing parked before that streak (shorter streaks of 1 and 2 are fine)", first_streak_start >= 0 and parked_after >= 32, "%d / %d" % [parked_after, first_streak_start])
	await _frames(2)
	_check("k8_replay: the stuck mark is set (event and signal)", _stuck.size() == 1 and _kinds(seat).has("stuck"), str(_stuck))
	_release(seat)
	# The later, shorter streaks of the log (4, 2, 9 refusals, each ended by an accepted order) do not park a seat.
	var seat2 := _agent(_spot(11))
	for i in range(47, 75):
		var r := rows[i]
		_cmds.executed.emit(seat2.id, r["cmd"] as String, r["args"] as Dictionary, _result_of(r), "seat")
	_check("k8_replay: the streaks of 4, 2 and 9 (commands 47-74) do not park", seat2.parked == "", seat2.parked)
	_release(seat2)


func _result_of(r: Dictionary) -> CmdResult:
	var ok := r["ok"] as bool
	return CmdResult.success() if ok else CmdResult.fail(r["code"] as String, r.get("reason", "") as String)


func _fixture_rows() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for line in FileAccess.get_file_as_string("res://tests/fixtures/k8_soak_commands.jsonl").split("\n", false):
		var v: Variant = JSON.parse_string(line)
		if v is Dictionary:
			out.append(v as Dictionary)
	return out
