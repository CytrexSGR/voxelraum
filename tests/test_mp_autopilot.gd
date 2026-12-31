extends SceneTree
## Multiplayer stage 1, package 1.5: Autopilots executes L1 intents for any seat ship (docs/plan-mp-stage1.md, 3.4).
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_mp_autopilot.gd
## Times are game time: physics ticks / 60 (MP4).

const HZ := 60

var _failed := 0
var _main: Main
var _ap: Autopilots
var _cmds: Commands
var _n := 0
var _events: Array[Dictionary] = []   # {"seat", "state", "id", "name", "reason"} of every intent_changed
var _scripted: Array[Callable] = []   # run before every physics step (a scripted leader)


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
	var scratch := OS.get_user_data_dir().path_join("mp_autopilot_saves")
	DirAccess.make_dir_recursive_absolute(scratch)
	physics_frame.connect(_on_physics)
	_main = await MpBoot.boot(self, 1, "home", scratch)
	_main.raid.process_mode = Node.PROCESS_MODE_DISABLED   # 20 game minutes: raids would shoot the station the tests dock at
	_hook()
	_test_catalog_and_validation()
	if _want("fly_to_point"):
		await _test_fly_to_point()
	if _want("fly_to_body"):
		await _test_fly_to_body()
	if _want("hold"):
		await _test_hold()
	if _want("follow_band"):
		await _test_follow_band()
	if _want("standing_flags"):
		await _test_standing_flags()
	if _want("replace_cancel"):
		await _test_replace_cancel()
	if _want("gone_target"):
		await _test_gone_target()
	if _want("obstacle"):
		await _test_obstacle()
	if _want("fly_past_station"):
		await _test_fly_past_station()
	if _want("local_driver"):
		await _test_local_driver()
	if _want("dock_home_and_undock"):
		await _test_dock_home_and_undock()
	await MpBoot.free_main(_main)
	_main = await MpBoot.boot(self, 1, "mine_sell", scratch)
	_hook()
	if _want("dock_npc"):
		await _test_dock_npc()
	await MpBoot.free_main(_main)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


## AP_ONLY=a,b runs only the named tests (iteration aid); empty runs all.
func _want(name: String) -> bool:
	var only := OS.get_environment("AP_ONLY")
	return only == "" or only.split(",").has(name)


func _hook() -> void:
	_ap = Autopilots.of(_main)
	_cmds = Commands.of(_main)
	_events.clear()
	_ap.intent_changed.connect(func(seat_id: String, it: Intent) -> void:
		_events.append({"seat": seat_id, "state": it.state, "id": it.id, "name": it.name, "reason": it.reason}))


func _on_physics() -> void:
	for c in _scripted:
		c.call()


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


## Physics ticks until `seat`'s intent `it` is no longer active, at most `max_ticks`; returns the ticks used.
func _until_done(it: Intent, max_ticks: int) -> int:
	var n := 0
	while it.is_active() and n < max_ticks:
		await physics_frame
		n += 1
	return n


## A clear spot in the home system, far from the station, the rocks and the player.
func _spot(i: int) -> Vector3:
	return _main.player.global_position + Vector3(9000.0 + 1500.0 * float(i), 600.0 * float(i % 3), -9000.0)


func _agent(at: Vector3, vel := Vector3.ZERO, basis := Basis.IDENTITY) -> PlayerSession:
	_n += 1
	var id := "agent:t%d" % _n
	var seat := _main.seats.add_seat(id, PlayerSession.Kind.AGENT, "Test %d" % _n)
	var ship := _main.spawn_ship_here(Blueprints.player(), 0, Transform3D(basis, at))
	ship.linear_velocity = vel
	_main.seats.set_ship(id, ship)
	return seat


func _release(seat: PlayerSession) -> void:
	var s := seat.ship
	_main.seats.remove_seat(seat.id)
	if s != null and is_instance_valid(s):
		s.queue_free()


func _submit(seat: PlayerSession, cmd: String, args: Dictionary) -> CmdResult:
	return _cmds.submit(seat.id, cmd, args, "system")


func _cur(seat: PlayerSession) -> Intent:
	return _ap.current(seat.id)


func _states_of(seat: PlayerSession) -> Array[String]:
	var out: Array[String] = []
	for e in _events:
		if e["seat"] == seat.id:
			out.append("%d:%s" % [e["id"], Intent.STATE_NAMES[e["state"] as int]])
	return out


func _test_catalog_and_validation() -> void:
	for c: String in ["fly_to", "follow", "hold", "go_dock", "undock_out", "cancel_intent"]:
		_check("catalog: %s registered" % c, _cmds.has_command(c))
	var seat := _agent(_spot(0))
	var r := _submit(seat, "fly_to", {})
	_check("validate: fly_to needs pos or body", not r.ok and r.code == "bad_args", r.code)
	r = _submit(seat, "fly_to", {"pos": [1, 2, 3], "body": 5})
	_check("validate: fly_to rejects both", not r.ok and (r.code == "bad_args" or r.code == "invalid_target"), r.code)
	r = _submit(seat, "go_dock", {"station": "nowhere"})
	_check("validate: go_dock unknown station", not r.ok and r.code == "invalid_target", r.code)
	r = _submit(seat, "undock_out", {})
	_check("validate: undock_out when not docked", not r.ok and r.code == "not_docked", r.code)
	r = _submit(seat, "follow", {"body": NetIds.of(_main).id_of(seat.ship)})
	_check("validate: follow itself", not r.ok and r.code == "invalid_target", r.code)
	r = _submit(seat, "follow", {})
	_check("validate: follow the owner's ship works", r.ok, r.code + " " + r.reason)
	_check("validate: result carries the intent", r.ok and (r.data["intent"] as Dictionary)["name"] == "follow" and (r.data["intent"] as Dictionary)["state"] == "active")
	_check("validate: seat.intent mirrors it", seat.intent.get("name", "") == "follow")
	_check("validate: drives() while active", _ap.drives(seat.ship))
	var noship := _main.seats.add_seat("agent:noship", PlayerSession.Kind.AGENT, "No ship")
	r = _submit(noship, "hold", {})
	_check("validate: no ship", not r.ok and r.code == "no_ship", r.code)
	_main.seats.remove_seat("agent:noship")
	_ap.cancel(seat.id)
	_check("cancel: not driving afterwards", not _ap.drives(seat.ship) and _cur(seat) == null)
	_release(seat)


func _test_fly_to_point() -> void:
	var from := _spot(1)
	var seat := _agent(from)
	var to := from + Vector3(0, 0, 2000)
	var r := _submit(seat, "fly_to", {"pos": [to.x, to.y, to.z]})
	_check("fly_to_point: accepted with an estimate", r.ok and r.est_s > 0.0, r.code)
	var it := _cur(seat)
	var ticks := await _until_done(it, 90 * HZ)
	var d := seat.ship.global_position.distance_to(to)
	print("MEASURE fly_to_point: %.1f s, %.1f m off, %.2f m/s" % [float(ticks) / HZ, d, seat.ship.speed()])
	_check("fly_to_point: done", it.state == Intent.State.DONE, "%s %s" % [Intent.STATE_NAMES[it.state], it.reason])
	_check("fly_to_point: within 30 m", d <= 30.0, str(d))
	_check("fly_to_point: at most 2 m/s", seat.ship.speed() <= 2.0, str(seat.ship.speed()))
	_check("fly_to_point: within 90 s", ticks < 90 * HZ, str(ticks))
	_check("fly_to_point: intent_done event", _states_of(seat) == ["%d:active" % it.id, "%d:done" % it.id] or _states_of(seat).has("%d:done" % it.id), str(_states_of(seat)))
	_check("fly_to_point: seat.intent shows done", seat.intent.get("state", "") == "done" and seat.intent.get("progress", 0.0) == 1.0, str(seat.intent))
	await _frames(HZ * 3)
	_check("fly_to_point: holds afterwards", seat.ship.speed() < 2.0 and seat.ship.cmd_brake)
	_release(seat)


func _test_fly_to_body() -> void:
	var from := _spot(2)
	var seat := _agent(from)
	var rock := _main.spawn_ship_here(Blueprints.player(), 0, Transform3D(Basis.IDENTITY, from + Vector3(1500, 100, 0)))
	rock.alive = true
	rock.cmd_brake = false
	var id := NetIds.of(_main).id_of(rock)
	var r := _submit(seat, "fly_to", {"body": id})
	_check("fly_to_body: accepted", r.ok, r.code + " " + r.reason)
	rock.linear_velocity = Vector3(2.0, 0, 0)   # drifts (the thrusterless test hull has no drag worth the name)
	var it := _cur(seat)
	var ticks := await _until_done(it, 120 * HZ)
	var surface := seat.ship.global_position.distance_to(rock.com_world()) - AutopilotCtx.radius_of(rock)
	print("MEASURE fly_to_body: %.1f s, %.1f m from the hull" % [float(ticks) / HZ, surface])
	_check("fly_to_body: done", it.state == Intent.State.DONE, "%s %s" % [Intent.STATE_NAMES[it.state], it.reason])
	_check("fly_to_body: within 30 m of the body", surface <= 30.0, str(surface))
	_check("fly_to_body: no hull loss", seat.ship.hull_fraction() >= 0.999, str(seat.ship.hull_fraction()))
	_release(seat)
	rock.queue_free()


func _test_hold() -> void:
	var b := Basis.IDENTITY
	var seat := _agent(_spot(3), -b.z * 60.0, b)
	var r := _submit(seat, "hold", {})
	_check("hold: accepted", r.ok, r.code)
	var it := _cur(seat)
	var n := 0
	while seat.ship.speed() >= 1.0 and n < 15 * HZ:
		await physics_frame
		n += 1
	_check("hold: below 1 m/s within 15 s", seat.ship.speed() < 1.0, "%.2f after %.1f s" % [seat.ship.speed(), float(n) / HZ])
	_check("hold: standing, on_station", it.standing and it.on_station and it.is_active(), "%s %s" % [it.standing, it.on_station])
	var p0 := seat.ship.global_position
	await _frames(30 * HZ)
	var drift := seat.ship.global_position.distance_to(p0)
	_check("hold: drift under 5 m over 30 s", drift < 5.0, str(drift))
	_check("hold: still active", it.is_active())
	_release(seat)


## A leader (scripted, not an intent) flying a zig-zag of about 3 km at 30 m/s.
func _leader_zigzag(lead: Ship, o: Vector3) -> Callable:
	var wps: Array[Vector3] = []
	for i in 8:
		wps.append(o + Vector3(300.0 if i % 2 == 0 else -300.0, 0, -420.0 * float(i + 1)))
	var st := SteerState.new()
	var idx: Array[int] = [0]
	return func() -> void:
		if not is_instance_valid(lead):
			return
		while idx[0] < wps.size() - 1 and lead.global_position.distance_to(wps[idx[0]]) < 40.0:
			idx[0] += 1
		Steer.fly(lead, st, wps[idx[0]], 30.0, false)


func _test_follow_band() -> void:
	var o := _spot(4)
	var lead := _agent(o, Vector3.ZERO, Basis.IDENTITY)
	var fol := _agent(o + Vector3(0, 0, 90), Vector3.ZERO, Basis.IDENTITY)
	var script := _leader_zigzag(lead.ship, o)
	_scripted.append(script)
	var lid := NetIds.of(_main).id_of(lead.ship)
	var r := _submit(fol, "follow", {"body": lid})
	_check("follow_band: accepted", r.ok, r.code + " " + r.reason)
	var it := _cur(fol)
	var inside := 0
	var min_d := INF
	var ticks := 120 * HZ
	for i in ticks:
		await physics_frame
		var d := fol.ship.global_position.distance_to(lead.ship.global_position)
		min_d = minf(min_d, d)
		if i % 30 == 0 and OS.get_environment("AP_TRACE") != "":
			print("TR %.1f d=%.0f lv=%.1f fv=%.1f al=%.2f" % [float(i) / HZ, d, lead.ship.speed(), fol.ship.speed(), (-fol.ship.global_transform.basis.z).dot((lead.ship.global_position - fol.ship.global_position).normalized())])
		if d >= 50.0 and d <= 130.0:
			inside += 1
	var frac := float(inside) / float(ticks)
	print("MEASURE follow_band: %.1f %% of %d ticks in 50-130 m, min %.1f m" % [frac * 100.0, ticks, min_d])
	_check("follow_band: at least 85 % in 50-130 m", frac >= 0.85, "%.3f" % frac)
	_check("follow_band: no collision", min_d > 25.0 and fol.ship.hull_fraction() >= 0.999 and lead.ship.hull_fraction() >= 0.999, "min %.1f" % min_d)
	_check("follow_band: still following", it.is_active() and it.standing)
	_scripted.erase(script)
	_ap.cancel(fol.id)
	_release(fol)
	_release(lead)


func _test_standing_flags() -> void:
	var o := _spot(5)
	var lead := _agent(o)
	var fol := _agent(o + Vector3(0, 0, 2000))
	var r := _submit(fol, "follow", {"body": NetIds.of(_main).id_of(lead.ship), "range_m": 80.0})
	_check("standing_flags: accepted", r.ok, r.code)
	var it := _cur(fol)
	await _frames(HZ)
	_check("standing_flags: standing, not on station at 2 km", it.standing and not it.on_station and it.goal_dist_m > 1500.0, "%s %s %.0f" % [it.standing, it.on_station, it.goal_dist_m])
	var n := 0
	while not it.on_station and n < 120 * HZ:
		await physics_frame
		n += 1
	_check("standing_flags: on_station after arriving", it.on_station and it.phase == "station", "%.1f s, %s" % [float(n) / HZ, it.phase])
	var d := fol.ship.global_position.distance_to(lead.ship.global_position)
	_check("standing_flags: inside 50-130 % of range", d >= 40.0 and d <= 104.0, str(d))
	_check("standing_flags: to_dict carries both", it.to_dict()["standing"] == true and it.to_dict()["on_station"] == true)
	lead.ship.global_position += Vector3(0, 0, 2000)   # the leader is gone far away: not on station any more
	await _frames(2)
	_check("standing_flags: off station when the leader is 2 km away", not it.on_station)
	_ap.cancel(fol.id)
	_release(fol)
	_release(lead)


func _test_replace_cancel() -> void:
	var o := _spot(6)
	var seat := _agent(o)
	_events.clear()
	var r1 := _submit(seat, "fly_to", {"pos": [o.x, o.y, o.z - 3000.0]})
	var it1 := _cur(seat)
	await _frames(2 * HZ)
	var r2 := _submit(seat, "hold", {})
	var it2 := _cur(seat)
	_check("replace_cancel: both accepted", r1.ok and r2.ok)
	_check("replace_cancel: first cancelled, then second started", _states_of(seat) == ["%d:active" % it1.id, "%d:cancelled" % it1.id, "%d:active" % it2.id], str(_states_of(seat)))
	_check("replace_cancel: ids increase", it2.id > it1.id and it1.state == Intent.State.CANCELLED and it1.reason.contains("replaced"))
	await _frames(2 * HZ)
	var rc := _submit(seat, "cancel_intent", {})
	_check("replace_cancel: cancel_intent ok", rc.ok and _cur(seat) == null and it2.state == Intent.State.CANCELLED, rc.code)
	_check("replace_cancel: seat.intent shows cancelled", seat.intent.get("state", "") == "cancelled", str(seat.intent))
	var n := 0
	while seat.ship.speed() >= 1.0 and n < 15 * HZ:
		await physics_frame
		n += 1
	_check("replace_cancel: the ship holds after cancel", seat.ship.speed() < 1.0, str(seat.ship.speed()))
	_check("replace_cancel: cancel without an intent is fine", _submit(seat, "cancel_intent", {}).ok)
	_release(seat)


func _test_gone_target() -> void:
	var o := _spot(7)
	var seat := _agent(o)
	var tgt := _agent(o + Vector3(0, 0, 400))
	var r := _submit(seat, "follow", {"body": NetIds.of(_main).id_of(tgt.ship)})
	var it := _cur(seat)
	_check("gone_target: accepted", r.ok, r.code)
	await _frames(HZ)
	var ship := tgt.ship
	_main.seats.remove_seat(tgt.id)
	ship.free()
	await _frames(3)
	_check("gone_target: failed with target lost", it.state == Intent.State.FAILED and it.reason == "target lost", "%s %s" % [Intent.STATE_NAMES[it.state], it.reason])
	_check("gone_target: event failed", _states_of(seat).has("%d:failed" % it.id), str(_states_of(seat)))
	_check("gone_target: not current any more", _cur(seat) == null)
	_release(seat)


func _test_obstacle() -> void:
	var best: VoxelBody = null
	var most := 0
	for r: Variant in _main.system.rocks:
		var b := r as VoxelBody
		if b != null and is_instance_valid(b) and b.grid != null and b.grid.count > most:
			most = b.grid.count
			best = b
	_check("obstacle: a rock exists", best != null)
	if best == null:
		return
	var c := best.com_world()
	var rad := AutopilotCtx.radius_of(best)
	var dir := Vector3(0.6, 0.1, 0.8).normalized()
	var start := c + dir * (rad + 500.0)
	var goal := c - dir * (rad + 500.0)
	var seat := _agent(start, Vector3.ZERO, Basis.looking_at(-dir, Vector3.UP))
	var r := _submit(seat, "fly_to", {"pos": [goal.x, goal.y, goal.z]})
	_check("obstacle: accepted", r.ok, r.code)
	var it := _cur(seat)
	var ticks := await _until_done(it, 150 * HZ)
	print("MEASURE obstacle: rock radius %.0f m, %.1f s, hull %.3f, %s" % [rad, float(ticks) / HZ, seat.ship.hull_fraction(), Intent.STATE_NAMES[it.state]])
	_check("obstacle: no hull loss", seat.ship.hull_fraction() >= 0.999, str(seat.ship.hull_fraction()))
	_check("obstacle: arrived on the far side", it.state == Intent.State.DONE and seat.ship.global_position.distance_to(goal) <= 30.0, "%s %.0f m" % [Intent.STATE_NAMES[it.state], seat.ship.global_position.distance_to(goal)])
	_release(seat)


## A ship beside the home station with the station between it and its goal (a gate seen from the mining rocks): the ray
## of Steer.avoid alone circled the station for minutes or ran into it (seen in a trial run of an agent player, 2026-12-25).
func _test_fly_past_station() -> void:
	# About the station alone. The home traffic is built on a worker, so where it flies depends on the PC: on one it brushed
	# the ship in one case of 23.
	_main.traffic.process_mode = Node.PROCESS_MODE_DISABLED
	_main.traffic.clear()
	var c := _main.station.com_world()
	var lost := PackedStringArray()
	var cases := 0
	for g in _main.system.gates():
		var dir: Vector3 = (g.global_position - c).normalized()
		var lat := dir.cross(Vector3.UP).normalized()
		for dist: float in [110.0, 180.0, 280.0]:
			for side: float in [-25.0, 0.0, 25.0]:
				var at := c - dir * dist + lat * side
				if not _room_at(at, 25.0):   # a spot inside a rock: the hull would start wedged
					continue
				cases += 1
				var goal := c + dir * 1500.0
				var seat := _agent(at, Vector3.ZERO, Basis.looking_at(-dir, Vector3.UP))
				var hull0 := seat.ship.hull_fraction()
				var r := _submit(seat, "fly_to", {"pos": [goal.x, goal.y, goal.z]})
				var it := _cur(seat)
				var ticks := await _until_done(it, 75 * HZ) if r.ok else 0
				var left := seat.ship.global_position.distance_to(goal)
				var hull := seat.ship.hull_fraction()
				if not r.ok or it.state != Intent.State.DONE or hull < hull0 - 0.0005:
					var by: Variant = seat.ship.last_hit_by   # who hurt it: null after a bump
					lost.append("gate %d behind %.0f side %.0f: %.0f m left after %.0f s, hull %.3f, hit by %s" % [g.link_id, dist, side, left,
							float(ticks) / HZ, hull, (by as Node).name if is_instance_valid(by) else &"nobody"])
				_release(seat)
				await _frames(2)
	print("MEASURE fly_past_station: %d of %d failed" % [lost.size(), cases])
	_check("fly_past_station: arrives beyond the home station unhurt", cases > 0 and lost.is_empty(), "; ".join(lost))
	_main.traffic.process_mode = Node.PROCESS_MODE_INHERIT


## No rock and no ship within `room` m of `at`: one that stands there would be brushed at the start.
func _room_at(at: Vector3, room: float) -> bool:
	for s in _main.system.ships():
		if s.com_world().distance_to(at) - AutopilotCtx.radius_of(s) < room:
			return false
	for r: Variant in _main.system.rocks:
		var b := r as VoxelBody
		if b != null and is_instance_valid(b) and b.com_world().distance_to(at) - AutopilotCtx.radius_of(b) < room:
			return false
	return true


## A point inside the system bound, 1 km or more from every rock and from the stations.
func _clear_spot_inside_bound() -> Vector3:
	var best := Vector3(-3000, 300, 3000)
	var best_clear := -1.0
	for i in 12:
		var a := TAU * float(i) / 12.0
		var p := Vector3(cos(a) * 3500.0, 200.0 * float(i % 3), sin(a) * 3500.0)
		var clear := p.distance_to(_main.station.com_world()) if _main.station != null else 1e9
		for r: Variant in _main.system.rocks:
			var b := r as VoxelBody
			if b != null and is_instance_valid(b):
				clear = minf(clear, b.com_world().distance_to(p) - AutopilotCtx.radius_of(b))
		if clear > best_clear:
			best_clear = clear
			best = p
	return best


func _test_local_driver() -> void:
	var seat := _main.local_seat()
	var ship := _main.player
	# The player's ship is pushed back by the system bound (7000 m, Main._update_bounds): stay well inside it.
	var o := _clear_spot_inside_bound()
	ship.global_position = o
	ship.linear_velocity = Vector3.ZERO
	await _frames(3)
	var to := o + Vector3(0, 0, 400)
	var r := _ap.start(seat, "fly_to", {"pos": to})
	_check("local_driver: not_allowed without a driver", not r.ok and r.code == "not_allowed" and r.reason.contains("Hand over"), "%s %s" % [r.code, r.reason])
	r = _submit(seat, "fly_to", {"pos": [to.x, to.y, to.z]})
	_check("local_driver: command refused too", not r.ok and r.code == "not_allowed", r.code)
	_main.ctrl.set_driver(seat.id)
	r = _submit(seat, "fly_to", {"pos": [to.x, to.y, to.z]})
	_check("local_driver: runs after set_driver", r.ok, r.code + " " + r.reason)
	var it := _cur(seat)
	var thrusting := 0
	var targeted := 0
	for i in 300:
		await physics_frame
		if not it.is_active():
			break
		targeted += 1 if ship.cmd_has_target else 0
		thrusting += 1 if ship.cmd_thrust.z > 0.0 else 0
	_check("local_driver: cmd_* are the executor's every tick", thrusting >= 30 and targeted >= 250, "thrust %d, target %d" % [thrusting, targeted])
	var ticks := await _until_done(it, 60 * HZ)
	_check("local_driver: done", it.state == Intent.State.DONE, "%s %s after %d" % [Intent.STATE_NAMES[it.state], it.reason, ticks])
	var n := 0
	while ship.speed() >= 1.0 and n < 15 * HZ:
		await physics_frame
		n += 1
	_check("local_driver: holds after the intent", ship.speed() < 1.0, str(ship.speed()))
	_check("local_driver: controller is not released", _main.ctrl.driver == seat.id)
	# The owner takes the ship back while an intent runs: the intent ends, nothing fights the human.
	r = _submit(seat, "fly_to", {"pos": [to.x, to.y, to.z + 3000.0]})
	var it2 := _cur(seat)
	await _frames(HZ)
	_main.ctrl.set_driver("")
	await _frames(2)
	_check("local_driver: taking back ends the intent", it2.state == Intent.State.CANCELLED and it2.reason == "control taken back", "%s %s" % [Intent.STATE_NAMES[it2.state], it2.reason])
	await _frames(HZ)
	_check("local_driver: nothing holds the human's ship", not _ap.drives(ship) and _cur(seat) == null)
	ship.global_position = Vector3(0, 0, 0)


func _test_dock_home_and_undock() -> void:
	var st := _main.station
	_check("dock_home: home station exists", st != null and is_instance_valid(st))
	var c := st.com_world()
	var from := c + Vector3(0.3, 0.1, 1.0).normalized() * 1500.0
	var seat := _agent(from, Vector3.ZERO, Basis.looking_at(c - from, Vector3.UP))
	var hull0 := seat.ship.hull_fraction()
	var r := _submit(seat, "go_dock", {"station": "home"})
	_check("dock_home: accepted", r.ok, r.code + " " + r.reason)
	var it := _cur(seat)
	var ticks := await _until_done(it, 120 * HZ)
	print("MEASURE go_dock home: %.1f s, hull %.3f" % [float(ticks) / HZ, seat.ship.hull_fraction()])
	_check("dock_home: done", it.state == Intent.State.DONE, "%s %s" % [Intent.STATE_NAMES[it.state], it.reason])
	_check("dock_home: docked_at home", seat.docked_at == "home", seat.docked_at)
	_check("dock_home: at rest when it reports done", seat.ship.speed() <= 3.0, "%.1f m/s" % seat.ship.speed())
	for _i in 4 * HZ:
		await physics_frame
	_check("dock_home: still docked 4 s later", seat.docked_at == "home", seat.docked_at)
	_check("dock_home: within 120 s", ticks < 120 * HZ, str(ticks))
	_check("dock_home: no ram damage", seat.ship.hull_fraction() >= hull0 - 0.0005, "%.4f -> %.4f" % [hull0, seat.ship.hull_fraction()])
	# undock_out from the dock just reached
	_events.clear()
	var r2 := _submit(seat, "undock_out", {})
	_check("undock_out: accepted", r2.ok, r2.code + " " + r2.reason)
	var u := _cur(seat)
	var t2 := await _until_done(u, 30 * HZ)
	var dist := seat.ship.global_position.distance_to(c)
	var need := AutopilotCtx.dock_range_of(st, seat.ship) + 150.0
	print("MEASURE undock_out: %.1f s, %.0f m from the centre (need %.0f)" % [float(t2) / HZ, dist, need])
	_check("undock_out: done within 30 s", u.state == Intent.State.DONE and t2 < 30 * HZ, "%s %s %d" % [Intent.STATE_NAMES[u.state], u.reason, t2])
	_check("undock_out: 150 m clear of the dock range", dist >= need, "%.0f < %.0f" % [dist, need])
	_check("undock_out: no longer docked", seat.docked_at == "", seat.docked_at)
	_release(seat)


func _test_dock_npc() -> void:
	var found := MpScenario.find_mine_sell(_main.state)
	var sid := found.get("station_id", "") as String
	_check("dock_npc: scenario has a station", sid != "", str(found))
	if sid == "":
		return
	var st := _main.npc_station_by_id(sid)
	var c := st.com_world()
	var from := c + Vector3(0.2, 0.1, 1.0).normalized() * 1500.0
	var seat := _agent(from, Vector3.ZERO, Basis.looking_at(c - from, Vector3.UP))
	var hull0 := seat.ship.hull_fraction()
	var was := st.kind
	st.kind = NpcStation.Kind.WRECK
	var w := _submit(seat, "go_dock", {"station": sid})
	st.kind = was
	_check("dock_npc: a wreck has no dock", not w.ok and w.code == "refused" and w.reason.contains("scan"), w.code + " " + w.reason)
	var r := _submit(seat, "go_dock", {"station": sid})
	_check("dock_npc: accepted", r.ok, r.code + " " + r.reason)
	var it := _cur(seat)
	var ticks := await _until_done(it, 120 * HZ)
	print("MEASURE go_dock npc: %.1f s, hull %.3f" % [float(ticks) / HZ, seat.ship.hull_fraction()])
	_check("dock_npc: done", it.state == Intent.State.DONE, "%s %s" % [Intent.STATE_NAMES[it.state], it.reason])
	_check("dock_npc: docked_at the station", seat.docked_at == sid, seat.docked_at)
	_check("dock_npc: at rest when it reports done", seat.ship.speed() <= 3.0, "%.1f m/s" % seat.ship.speed())
	for _i in 4 * HZ:
		await physics_frame
	_check("dock_npc: still docked 4 s later", seat.docked_at == sid, seat.docked_at)
	_check("dock_npc: within 120 s", ticks < 120 * HZ, str(ticks))
	_check("dock_npc: no ram damage", seat.ship.hull_fraction() >= hull0 - 0.0005, "%.4f -> %.4f" % [hull0, seat.ship.hull_fraction()])
	_release(seat)
