extends SceneTree
## `fly_to` and `go_dock` get round stations and rocks, give up when they get no closer, and survive a removed rock.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_mp_route.gd

const HOME_ROCKS: Array[Vector3] = [Vector3(110, 15, -300), Vector3(-140, 30, -60), Vector3(200, -30, -120)]
const SIDES: Array[Vector3] = [Vector3.RIGHT, Vector3.LEFT, Vector3.UP, Vector3.BACK, Vector3.FORWARD]

var _failed := 0
var _main: Main
var _ap: Autopilots
var _cmds: Commands
var _n := 0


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
	var scratch := OS.get_user_data_dir().path_join("mp_route_saves")
	DirAccess.make_dir_recursive_absolute(scratch)
	await _boot("home", scratch)
	await _test_through_home()
	await _gate()
	await _test_dock_behind_rocks()
	await _test_no_way()
	await _test_turning_back()
	await _test_capital_to_the_station()
	await _test_capital_docks_past_rocks()
	await _test_removed_rock()
	await MpBoot.free_main(_main)
	await _boot("mine_sell", scratch)
	await _test_through_trader()
	_test_market_refusal()
	await MpBoot.free_main(_main)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _boot(scenario: String, scratch: String) -> void:
	_main = await MpBoot.boot(self, 1, scenario, scratch)
	_ap = Autopilots.of(_main)
	_cmds = Commands.of(_main)
	if _main.raid != null:
		_main.raid.peaceful = true


# --- helpers ------------------------------------------------------------------------------

## An agent seat whose ship has its middle at `mid`.
func _agent(mid: Vector3) -> PlayerSession:
	_n += 1
	var id := "agent:r%d" % _n
	var seat := _main.seats.add_seat(id, PlayerSession.Kind.AGENT, "R%d" % _n)
	var ship := _main.spawn_ship_here(Blueprints.player(), 0, Transform3D(Basis.IDENTITY, mid))
	_main.seats.set_ship(id, ship)
	ship.global_position += mid - ship.centre_world()
	ship.reset_physics_interpolation()
	return seat


func _release(seat: PlayerSession) -> void:
	var s := seat.ship
	_main.seats.remove_seat(seat.id)
	if s != null and is_instance_valid(s):
		s.get_parent().remove_child(s)
		s.queue_free()


## Physics ticks until the seat's order ends, at most `secs` game seconds. Returns the intent.
func _fly(seat: PlayerSession, cmd: String, args: Dictionary, secs: float) -> Intent:
	var r := _cmds.submit(seat.id, cmd, args, "system")
	if not r.ok:
		_check("%s accepted" % cmd, false, r.reason)
		return null
	var it := _ap.current(seat.id)
	var n := 0
	while it.is_active() and n < int(secs * 60.0):
		await physics_frame
		n += 1
	return it


func _state(it: Intent) -> String:
	return "none" if it == null else "%s %s" % [Intent.STATE_NAMES[it.state], it.reason]


## A ship beside the station `body` (docked there when `dock` is set), sent to the far side of it.
func _through(sid: String, body: VoxelBody, side: Vector3, dock: bool) -> Dictionary:
	var c := body.com_world()
	var seat := _agent(Vector3(20000, 20000, 20000))
	var ship := seat.ship as Ship
	await physics_frame
	var at_m := GoDockExec._standoff(ship, body, -side) if dock else AutopilotCtx.dock_range_of(body, ship) + 150.0
	ship.global_position += c - side * at_m - ship.centre_world()
	ship.linear_velocity = Vector3.ZERO
	ship.reset_physics_interpolation()
	await physics_frame
	await physics_frame
	if dock:
		var d := _cmds.submit(seat.id, "dock", {"station": sid}, "system")
		if not d.ok:
			_check("dock %s from %s" % [sid, side], false, d.reason)
	var goal := c + side * 600.0
	var it: Intent = await _fly(seat, "fly_to", {"pos": [goal.x, goal.y, goal.z], "stop_m": 100.0}, 60.0)
	var out := {"state": _state(it), "done": it != null and it.state == Intent.State.DONE, "hp": ship.hp_lost}
	_release(seat)
	await physics_frame
	return out


## Straight through the opening of a gate ring: the ring is no obstacle on that line, and the ship touches nothing.
func _gate() -> void:
	var g := _main.system.gates()[0]
	var axis := g.global_transform.basis.z.normalized()
	var seat := _agent(Vector3(20000, 20000, 20000))
	var ship := seat.ship as Ship
	await physics_frame
	ship.global_position += g.entry_point() - ship.centre_world()
	ship.linear_velocity = Vector3.ZERO
	ship.reset_physics_interpolation()
	await physics_frame
	var goal := g.global_position + axis * 250.0
	var r := _cmds.submit(seat.id, "fly_to", {"pos": [goal.x, goal.y, goal.z], "stop_m": 30.0}, "system")
	var it := _ap.current(seat.id)
	var through := false
	var prev := ship.centre_world()
	var n := 0
	while r.ok and it.is_active() and n < 3600:
		await physics_frame
		n += 1
		through = through or g.passes(prev, ship.centre_world())
		prev = ship.centre_world()
	_check("gate: fly_to goes through the ring, not round it", through and it.state == Intent.State.DONE and ship.hp_lost < 1.0,
			"%s through %s hp_lost %.0f after %d ticks" % [_state(it), through, ship.hp_lost, n])
	_release(seat)
	await physics_frame


func _through_all(sid: String, body: VoxelBody, label: String) -> void:
	for dock: bool in [true, false]:
		var bad: Array[String] = []
		for side: Vector3 in SIDES:
			var r: Dictionary = await _through(sid, body, side, dock)
			if not (r["done"] as bool) or (r["hp"] as float) > 1.0:
				bad.append("%s: %s hp_lost=%.0f" % [side, r["state"], r["hp"]])
		_check("%s: fly_to through it %s arrives without a scratch" % [label, "from the dock" if dock else "from open space"],
				bad.is_empty(), "%d/%d bad: %s" % [bad.size(), SIDES.size(), "; ".join(bad)])


# --- tests --------------------------------------------------------------------------------

func _test_through_home() -> void:
	await _through_all("home", _main.station, "home station")


func _test_through_trader() -> void:
	var st: NpcStation = null
	for s in _main.system.npc_stations():
		if s.kind != NpcStation.Kind.WRECK and s.kind != NpcStation.Kind.NEST:
			st = s
			break
	_check("trader: there is a station", st != null)
	if st != null:
		await _through_all(st.station_id, st, "npc station")


func _test_dock_behind_rocks() -> void:
	var home := _main.station.com_world()
	var bad: Array[String] = []
	for rock: Vector3 in HOME_ROCKS:
		var seat := _agent(rock + (rock - home).normalized() * 200.0)
		await physics_frame
		var it: Intent = await _fly(seat, "go_dock", {"station": "home"}, 90.0)
		var ship := seat.ship as Ship
		if it == null or it.state != Intent.State.DONE or seat.docked_at != "home" or ship.hp_lost > 1.0:
			bad.append("rock %s: %s docked='%s' hp_lost=%.0f" % [rock, _state(it), seat.docked_at, ship.hp_lost])
		_release(seat)
		await physics_frame
	_check("go_dock: from behind a home rock it docks without a scratch", bad.is_empty(), "; ".join(bad))


## A goal inside the hull can never be reached: the order says so instead of staying active for ever.
func _test_no_way() -> void:
	var c := _main.station.com_world()
	var seat := _agent(c + Vector3(0, 0, 250))
	await physics_frame
	var it: Intent = await _fly(seat, "fly_to", {"pos": [c.x, c.y, c.z], "stop_m": 5.0}, 90.0)
	_check("fly_to: a goal it cannot reach fails and says it gets no closer",
			it != null and it.state == Intent.State.FAILED and it.reason.contains("closer"), _state(it))
	_release(seat)
	await physics_frame


## A heavy ship flying away from the goal needs longer than the stall time to stop and come back: that is progress.
func _test_turning_back() -> void:
	var seat := _agent(Vector3(20000, 0, 0))
	var small := seat.ship as Ship
	var ship := _main.spawn_ship_here(Fleet.blueprint("capital", "player", 1), 0, Transform3D(Basis.IDENTITY, Vector3(20000, 500, 0)))
	_main.seats.set_ship(seat.id, ship)
	small.get_parent().remove_child(small)
	small.queue_free()
	await physics_frame
	await physics_frame
	ship.linear_velocity = Vector3(0, 0, -40)
	var goal := ship.global_position + Vector3(0, 0, 600)
	var it: Intent = await _fly(seat, "fly_to", {"pos": [goal.x, goal.y, goal.z], "stop_m": 100.0}, 300.0)
	_check("fly_to: a heavy ship that first has to stop and turn back still arrives",
			it != null and it.state == Intent.State.DONE, "%s, %.0f m short" % [_state(it), ship.global_position.distance_to(goal)])
	_release(seat)
	await physics_frame


## A capital ship (longer than the home station) sent to the station as a body stops short of its hull.
func _test_capital_to_the_station() -> void:
	var c := _main.station.com_world()
	var bad: Array[String] = []
	var sides: Array[Vector3] = [Vector3.RIGHT, Vector3.LEFT, Vector3.UP, Vector3.BACK]   # FORWARD spawns it into a rock
	for side: Vector3 in sides:
		var seat := _agent(Vector3(20000, 0, 0))
		var small := seat.ship as Ship
		var ship := _main.spawn_ship_here(Fleet.blueprint("capital", "player", 1), 0, Transform3D(Basis.IDENTITY, c + side * 300.0))
		_main.seats.set_ship(seat.id, ship)
		small.get_parent().remove_child(small)
		small.queue_free()
		ship.global_position += c + side * 300.0 - ship.centre_world()
		ship.reset_physics_interpolation()
		await physics_frame
		await physics_frame
		var it: Intent = await _fly(seat, "fly_to", {"body": NetIds.of(_main).id_of(_main.station), "stop_m": 50.0,
				"arrive_speed": 10.0}, 150.0)
		if it == null or it.state != Intent.State.DONE or ship.hp_lost > 1.0:
			bad.append("%s: %s hp_lost=%.0f" % [side, _state(it), ship.hp_lost])
		_release(seat)
		await physics_frame
	_check("fly_to: a capital ship sent to the home station arrives without a scratch", bad.is_empty(),
			"%d/%d bad: %s" % [bad.size(), sides.size(), "; ".join(bad)])


## A capital ship is wider than the berth a small ship needs round a rock: the approaches that snagged it on the way in.
func _test_capital_docks_past_rocks() -> void:
	var c := _main.station.com_world()
	var bad: Array[String] = []
	for off: Vector3 in [Vector3(-946, 0, -1164), Vector3(-1349, 0, -656), Vector3(-211, -13, -82), Vector3(-636, 0, -636)]:
		var seat := _agent(Vector3(20000, 0, 0))
		var small := seat.ship as Ship
		var ship := _main.spawn_ship_here(Fleet.blueprint("capital", "player", 2), 0, Transform3D(Basis.IDENTITY, c + off))
		_main.seats.set_ship(seat.id, ship)
		small.get_parent().remove_child(small)
		small.queue_free()
		ship.global_position += c + off - ship.centre_world()
		ship.reset_physics_interpolation()
		await physics_frame
		await physics_frame
		var it: Intent = await _fly(seat, "go_dock", {"station": "home"}, 240.0)
		if it == null or it.state != Intent.State.DONE or ship.hp_lost > 1.0:
			bad.append("%s: %s hp_lost=%.0f" % [off, _state(it), ship.hp_lost])
		_release(seat)
		await physics_frame
	_check("go_dock: a capital ship gets past the home rocks without a scratch", bad.is_empty(), "; ".join(bad))


func _test_removed_rock() -> void:
	# The first of the list: every walk over the rocks meets it.
	(_main.system.rocks[0] as VoxelBody).queue_free()
	await physics_frame
	await physics_frame
	var from := Vector3(900, 100, 900)
	var goal := Vector3(1500, 100, 900)
	var seat := _agent(from)
	await physics_frame
	var it: Intent = await _fly(seat, "fly_to", {"pos": [goal.x, goal.y, goal.z], "stop_m": 100.0}, 40.0)
	var ship := seat.ship as Ship
	_check("removed rock: fly_to still arrives", it != null and it.state == Intent.State.DONE,
			"%s, %.0f m short" % [_state(it), ship.global_position.distance_to(goal)])
	_release(seat)
	await physics_frame
	var s := _main.spawn_ship_here(Blueprints.player(), 0, Transform3D(Basis.IDENTITY, from))
	var pilot := NpcPilot.new()
	s.add_child(pilot)
	pilot.setup(s, NpcPilot.Mode.MINING, _main.system, 7)
	_check("removed rock: a miner still picks a rock", pilot.rock != null and is_instance_valid(pilot.rock), str(pilot.rock))
	s.get_parent().remove_child(s)
	s.queue_free()
	await physics_frame


func _test_market_refusal() -> void:
	var seat := _agent(Vector3(20000, 20000, 20000))
	for cmd: String in ["go_sell", "go_buy"]:
		var r := _cmds.submit(seat.id, cmd, {"item": Economy.STEEL, "station": "home"}, "system")
		_check("%s at home says there is no market there" % cmd, not r.ok and r.reason.contains("home station has no market"), r.reason)
	_release(seat)
