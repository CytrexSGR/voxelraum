extends SceneTree
## Ways past the great works (docs/plan-sandbox-6-works.md): the autopilot comes home from 3 km out with a work 1.3 km from
## the dock on the straight line, round each of the four finished shapes, and gets out of and into a work where one ball
## round it would close the way. Times are game time: physics ticks / 60.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_work_ways.gd

const HZ := 60
const OUT_M := 3000.0
const WORK_M := 1300.0

var _failed := 0
var _main: Main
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


## AW_ONLY=a,b runs only the named parts.
func _want(name: String) -> bool:
	var only := OS.get_environment("AW_ONLY")
	return only == "" or only.split(",").has(name)


func _run() -> void:
	await process_frame
	var scratch := OS.get_user_data_dir().path_join("work_ways_saves")
	DirAccess.make_dir_recursive_absolute(scratch)
	_main = await MpBoot.boot(self, 1, "home", scratch)
	_main.raid.process_mode = Node.PROCESS_MODE_DISABLED
	# One side of the station for each shape, so that each is met from another side.
	var sides := {"yard": Vector3(0.1, 0.05, 1.0), "exchange": Vector3(1.0, 0.2, 0.1), "array": Vector3(-0.1, 0.1, -1.0),
		"gate": Vector3(-1.0, -0.1, 0.2)}
	for kind: String in GreatWorks.KINDS:
		if _want(kind):
			await _round(kind, (sides[kind] as Vector3).normalized())
	for kind: String in GreatWorks.KINDS:
		if _want("in_" + kind):
			await _out_of(kind)
			await _into(kind)
	if _want("cost"):
		for kind: String in GreatWorks.KINDS:
			await _cost(kind)
	if _want("traffic"):
		for kind: String in ["yard", "exchange"]:
			await _patrol(kind)
			await _shuttle(kind)
	if _want("orders"):
		for kind: String in ["exchange", "array"]:
			for who: String in ["follow", "attack", "mine", "raider"]:
				await _past(kind, who)
	await MpBoot.free_main(_main)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- the world -------------------------------------------------------------------------------

## A finished work of `kind` alone at `pos`, its site built and solid.
func _stand(kind: String, pos: Vector3) -> WorkSite:
	_main.state.works.clear()
	await physics_frame
	await process_frame
	_main.state.works.append({"id": "w%d" % (_n + 1), "kind": kind, "system": _main.state.current_system, "pos": GridCodec.vec_out(pos),
		"yaw": 0.0, "stage": GreatWorks.STAGES, "goods": {}, "weld": 0, "t": 0, "to": "", "done": true})
	var id := "w%d" % (_n + 1)
	var cells := _main.works.plan(kind).order.size()
	for _i in 3000:
		await process_frame
		var site := _main.works.site(id)
		if site != null and site.settled(cells):
			break
	await physics_frame
	return _main.works.site(id)


## The world boxes of everything solid in `site`.
func _boxes(site: WorkSite) -> Array[AABB]:
	var out: Array[AABB] = []
	for shape: CollisionShape3D in site.find_children("*", "CollisionShape3D", true, false):
		var box := shape.shape as BoxShape3D
		if box != null:
			out.append(shape.global_transform * AABB(-box.size * 0.5, box.size))
	return out


static func _clear_m(boxes: Array[AABB], p: Vector3) -> float:
	var best := INF
	for b in boxes:
		best = minf(best, p.distance_to(p.clamp(b.position, b.end)))
	return best


func _ship(at: Vector3, face: Vector3) -> PlayerSession:
	_n += 1
	var id := "agent:w%d" % _n
	var seat := _main.seats.add_seat(id, PlayerSession.Kind.AGENT, "Way %d" % _n)
	var up := Vector3.UP if absf((face - at).normalized().y) < 0.95 else Vector3.RIGHT
	var ship := _main.spawn_ship_here(Blueprints.player(), 0, Transform3D(Basis.looking_at(face - at, up), at))
	_main.seats.set_ship(id, ship)
	return seat


func _release(seat: PlayerSession) -> void:
	var s := seat.ship
	_main.seats.remove_seat(seat.id)
	if s != null and is_instance_valid(s):
		s.queue_free()


## Flies the intent out, watching how close the ship's middle comes to the work: {"state", "reason", "s", "clear_m", "hurt"}.
func _fly(seat: PlayerSession, cmd: String, args: Dictionary, boxes: Array[AABB]) -> Dictionary:
	var hull := seat.ship.hull_fraction()
	var res := Commands.of(_main).submit(seat.id, cmd, args, "system")
	if not res.ok:
		return {"state": -1, "reason": res.reason, "s": 0.0, "clear_m": 0.0, "hurt": 0.0}
	var it := Autopilots.of(_main).current(seat.id)
	var clear := INF
	var ticks := 0
	while it.is_active() and ticks < 240 * HZ:
		await physics_frame
		ticks += 1
		if ticks % 4 == 0:
			clear = minf(clear, _clear_m(boxes, seat.ship.centre_world()))
	return {"state": it.state, "reason": it.reason, "s": float(ticks) / HZ, "clear_m": clear,
		"hurt": hull - seat.ship.hull_fraction()}


## The ship's middle stays further from the work than half its length, and nothing was rammed.
func _judge(name: String, seat: PlayerSession, r: Dictionary, within_s: float) -> void:
	var half := seat.ship.built_m * 0.5
	print("MEASURE %s: %.1f s, closest %.0f m to the hull of the work (ship half %.0f m), hurt %.4f" % [name, r["s"], r["clear_m"], half,
		r["hurt"]])
	_check("%s: arrives" % name, r["state"] == Intent.State.DONE, "%s %s" % [r["state"], r["reason"]])
	_check("%s: within %d s" % [name, roundi(within_s)], (r["s"] as float) < within_s, str(r["s"]))
	_check("%s: keeps clear" % name, (r["clear_m"] as float) > half, str(r["clear_m"]))
	_check("%s: no damage" % name, (r["hurt"] as float) <= 0.0005, str(r["hurt"]))


# --- the runs ----------------------------------------------------------------------------------

## 3 km out, the work on the straight line 1.3 km from the dock.
func _round(kind: String, side: Vector3) -> void:
	var home := _main.station.com_world()
	var site := await _stand(kind, home + side * WORK_M)
	_check("%s: its site is solid" % kind, site != null and not _boxes(site).is_empty())
	var seat := _ship(home + side * OUT_M, home)
	var r := await _fly(seat, "go_dock", {"station": "home"}, _boxes(site))
	_judge("%s round to the dock" % kind, seat, r, 120.0)
	_check("%s round: docked" % kind, seat.docked_at == "home", seat.docked_at)
	_release(seat)


## A place inside the ball round `site` with `room` metres free about it, the nearest to its middle.
func _free_spot(site: WorkSite, room: float) -> Vector3:
	var boxes := _boxes(site)
	var c := site.global_position
	var best := Vector3.INF
	var step := 24.0
	var n := floori(site.radius() * 0.6 / step)
	for x in range(-n, n + 1):
		for y in range(-n, n + 1):
			for z in range(-n, n + 1):
				var p := c + Vector3(x, y, z) * step
				if (best == Vector3.INF or p.distance_to(c) < best.distance_to(c)) and _clear_m(boxes, p) > room:
					best = p
	return best


## Engaged from among its parts: the way home leads out of the work.
func _out_of(kind: String) -> void:
	var home := _main.station.com_world()
	var side := Vector3(0.1, 0.05, 1.0).normalized()
	var site := await _stand(kind, home + side * WORK_M)
	var at := _free_spot(site, 40.0)
	_check("%s: there is room inside its ball" % kind, at != Vector3.INF and at.distance_to(site.global_position) < site.radius(), str(at))
	var seat := _ship(at, home)
	var r := await _fly(seat, "go_dock", {"station": "home"}, _boxes(site))
	_judge("%s out of it to the dock" % kind, seat, r, 120.0)
	_release(seat)


## A patrol whose ring runs through a work, one of its points inside it: round it, and on to the next point.
func _patrol(kind: String) -> void:
	var home := _main.station.com_world()
	var side := Vector3(0.1, 0.05, 1.0).normalized()
	var at := home + side * WORK_M
	var site := await _stand(kind, at)
	var across := side.cross(Vector3.UP).normalized()
	var boxes := _boxes(site)
	var ship := _main.spawn_ship_here(Blueprints.player(), 0, Transform3D(Basis.looking_at(across, Vector3.UP), at - across * 900.0))
	var pilot := NpcPilot.new()
	pilot.ship = ship
	pilot.space = _main.system as SystemSpace
	pilot.mode = NpcPilot.Mode.PATROL
	pilot.phase = NpcPilot.Phase.PATROL
	# Over it, the middle of it, and back to where it set out.
	var ring: Array[Vector3] = [at + across * 900.0, at, at - across * 900.0]
	pilot.route = ring
	ship.add_child(pilot)
	var clear := INF
	var ticks := 0
	while pilot._patrol_i < 3 and ticks < 150 * HZ:
		await physics_frame
		ticks += 1
		if ticks % 4 == 0:
			clear = minf(clear, _clear_m(boxes, ship.centre_world()))
	var half := ship.built_m * 0.5
	print("MEASURE %s patrol through it: %.1f s for %d points, closest %.0f m" % [kind, float(ticks) / HZ, pilot._patrol_i, clear])
	_check("%s: a patrol gets round its whole ring" % kind, pilot._patrol_i >= 3, str(pilot._patrol_i))
	_check("%s: and stays out of the work" % kind, clear > half, str(clear))
	ship.queue_free()


## A shuttle comes home to the dock with the work on its way.
func _shuttle(kind: String) -> void:
	var home := _main.station.com_world()
	var side := Vector3(0.1, 0.05, 1.0).normalized()
	var site := await _stand(kind, home + side * WORK_M)
	var boxes := _boxes(site)
	var ship := _main.spawn_ship_here(Blueprints.player(), 0, Transform3D(Basis.looking_at(-side, Vector3.UP), home + side * 2400.0))
	var pilot := ShipmentFreighter.new()
	pilot.ship = ship
	pilot.dock = _main.station
	ship.add_child(pilot)
	var clear := INF
	var ticks := 0
	while pilot.phase != ShipmentFreighter.Phase.HOLD and ticks < 150 * HZ:
		await physics_frame
		ticks += 1
		if ticks % 4 == 0:
			clear = minf(clear, _clear_m(boxes, ship.centre_world()))
	var half := ship.built_m * 0.5
	print("MEASURE %s shuttle past it: %.1f s, closest %.0f m" % [kind, float(ticks) / HZ, clear])
	_check("%s: a shuttle reaches the dock" % kind, pilot.phase == ShipmentFreighter.Phase.HOLD, str(pilot.phase))
	_check("%s: and stays out of the work" % kind, clear > half, str(clear))
	ship.queue_free()


## What asking for the way costs a ship in one frame, at its worst: from among the parts to outside and the other way round.
func _cost(kind: String) -> void:
	var home := _main.station.com_world()
	var side := Vector3(0.1, 0.05, 1.0).normalized()
	var site := await _stand(kind, home + side * WORK_M)
	var at := _free_spot(site, 40.0)
	var seat := _ship(at, home)
	await physics_frame
	var worst := 0.0
	var sum := 0.0
	var calls := 0
	var outside := site.global_position + Vector3(900.0, 100.0, 100.0)
	for pair: Array in [[at, home], [outside, at], [at, outside]]:
		seat.ship.global_position = pair[0] as Vector3
		for _i in 20:
			var t := Time.get_ticks_usec()
			WorkWay.way(seat.ship, pair[1] as Vector3)
			var ms := float(Time.get_ticks_usec() - t) / 1000.0
			worst = maxf(worst, ms)
			sum += ms
			calls += 1
	print("MEASURE %s way: mean %.3f ms, worst %.3f ms over %d calls" % [kind, sum / calls, worst, calls])
	_check("%s: asking for the way fits a frame" % kind, sum / calls < 1.0, str(sum / calls))
	_release(seat)


## A course to a spot among its parts, from a side.
func _into(kind: String) -> void:
	var home := _main.station.com_world()
	var side := Vector3(0.1, 0.05, 1.0).normalized()
	var site := await _stand(kind, home + side * WORK_M)
	var at := _free_spot(site, 40.0)
	var from := site.global_position + Vector3(900.0, 100.0, 100.0)
	var seat := _ship(from, at)
	var r := await _fly(seat, "fly_to", {"pos": [at.x, at.y, at.z]}, _boxes(site))
	_judge("%s from the side into it" % kind, seat, r, 90.0)
	_release(seat)


## The orders without a route of their own, and a raider: what they go for lies 900 m behind the work, they come from 900 m
## before it.
func _past(kind: String, who: String) -> void:
	var home := _main.station.com_world()
	var side := Vector3(0.1, 0.05, 1.0).normalized()
	var across := side.cross(Vector3.UP).normalized()
	var at := home + side * WORK_M
	var rock: VoxelBody = null
	if who == "mine":   # the rock furthest out on that side: the work goes before it
		for r: VoxelBody in _main.system.rocks:
			if MineExec.ore_cell(r, home) >= 0 and (rock == null or r.com_world().dot(side) > rock.com_world().dot(side)):
				rock = r
		across = (rock.com_world() - home).normalized()
		at = rock.com_world() + across * 900.0
	var site := await _stand(kind, at)
	var boxes := _boxes(site)
	var from := at + across * 900.0
	var goal := at - across * 900.0
	var seat: PlayerSession = null
	var ship: Ship
	var target: VoxelBody = rock
	var bp := Fleet.blueprint("frigate" if who == "raider" else "freighter", "cranefolk", 3)
	if who == "raider":
		var ai := _main.system.add_pirate(bp, Transform3D(Basis.looking_at(-across, Vector3.UP), from), from, "patrol")
		ai.aggressive = true
		ship = ai.ship
	else:
		seat = _ship(from, goal)
		ship = seat.ship
	var foe: PirateAI = null
	if who == "attack":
		foe = _main.system.add_pirate(bp, Transform3D(Basis.IDENTITY, goal), goal, "patrol")
		foe.process_mode = Node.PROCESS_MODE_DISABLED
		foe.ship.toughness = 1000.0
		target = foe.ship
	elif who != "mine":
		_main.player.global_position = goal
		_main.player.linear_velocity = Vector3.ZERO
		_main.player.toughness = 1000.0
		target = _main.player
	await physics_frame
	if seat != null:
		var args := {"until_cargo": 5.0} if who == "mine" else {}
		args["rock" if who == "mine" else "body"] = NetIds.of(_main).id_of(target)
		var res := Commands.of(_main).submit(seat.id, who, args, "system")
		_check("%s %s: the order is taken" % [kind, who], res.ok, res.reason)
	var hull := ship.hull_fraction()
	var clear := INF
	var ticks := 0
	# Who shoots need not come close: it is enough that the work lies behind.
	var shoots := seat == null or foe != null
	while ticks < 150 * HZ and ((ship.global_position - at).dot(across) > -site.radius() if shoots
			else ship.global_position.distance_to(target.com_world()) > 250.0):
		await physics_frame
		ticks += 1
		if ticks % 4 == 0:
			clear = minf(clear, _clear_m(boxes, ship.centre_world()))
	print("MEASURE %s past it, %s: %.1f s, closest %.0f m (ship half %.0f m), hurt %.4f" % [kind, who, float(ticks) / HZ, clear,
		ship.built_m * 0.5, hull - ship.hull_fraction()])
	_check("%s %s: gets past the work" % [kind, who], ticks < 150 * HZ, "%.0f m left" % ship.global_position.distance_to(target.com_world()))
	_check("%s %s: and stays out of it" % [kind, who], clear > ship.built_m * 0.5, str(clear))
	if foe != null:
		foe.ship.queue_free()
	if seat != null:
		_release(seat)
	else:
		ship.queue_free()
	await physics_frame
