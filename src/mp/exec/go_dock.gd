class_name GoDockExec
extends IntentExecutor
## `go_dock {station}`: fly to a station ("home" or an NPC station id) and dock through the `dock` command (so the
## seat's `docked_at`, the settling and the local events happen exactly as for a human). Done when `dock` succeeded and
## the ship has come to rest there: one that is still fast drifts out of the range again, and its menu closes. Fails when the station is gone or the game refuses the dock. The goal is a point on the ship's own side of the
## station, just outside its hull and inside the dock range; where a rock leaves no room for the ship there, the
## nearest side of the station that does. Rocks and stations on the way are flown round, and an order
## that gets no closer fails (`FlyToExec.route`, `FlyToExec.stalled`).

const REST_MPS := 2.0
const SLOW_MPS := 20.0
const REST_S := 10.0   # game seconds after docking in which it has to come to rest; then it is done anyway


func validate(ctx: AutopilotCtx, args: Dictionary) -> CmdResult:
	var body := ctx.station_body(args["station"] as String)
	if body == null:
		return CmdResult.fail("invalid_target", "No such station here.")
	var npc := body as NpcStation
	if npc != null and npc.kind == NpcStation.Kind.WRECK:   # it would wait in front of it for ever
		return CmdResult.fail("refused", "A wreck has no dock. Stay within %d m of it to scan it" % int(Tuning.g().scan_range))
	if npc != null and Trade.refusal(ctx.main.state, npc.entry) != "":
		return CmdResult.fail("refused", "Docking refused")
	return null


func start(ctx: AutopilotCtx, it: Intent) -> void:
	it.phase = "approach"
	var body := ctx.station_body(it.args["station"] as String)
	if body == null:
		return
	var c := body.com_world()
	var dir := ctx.ship.centre_world() - c
	dir = dir.normalized() if dir.length_squared() > 1e-4 else Vector3.BACK
	# A ship coming from anywhere ahead of a landmark goes to the mouth of its berth; from astern it stays on its side.
	if Main.is_landmark(body) and dir.dot(body.global_basis * LandmarkComposer.BAY) > 0.4:
		dir = body.global_basis * LandmarkComposer.BAY
	it.scratch["dir"] = _berth(ctx, body, dir)
	it.scratch["dist"] = _standoff(ctx.ship, body, it.scratch["dir"] as Vector3)
	it.scratch["start_m"] = maxf(ctx.ship.global_position.distance_to(_point(ctx, body, it)), 1.0)
	it.goal_dist_m = it.scratch["start_m"] as float


func tick(ctx: AutopilotCtx, it: Intent, delta: float) -> void:
	var id := it.args["station"] as String
	var body := ctx.station_body(id)
	if body == null:
		it.state = Intent.State.FAILED
		it.reason = "target lost"
		return
	var s := ctx.ship
	var docked := it.scratch.has("rest_s") and ctx.seat.docked_at == id
	if docked:
		it.scratch["rest_s"] = (it.scratch["rest_s"] as float) + delta
		if s.speed() <= REST_MPS or (it.scratch["rest_s"] as float) >= REST_S:
			it.progress = 1.0
			it.goal_dist_m = 0.0
			it.state = Intent.State.DONE
			return
	elif AutopilotCtx.in_dock(body, s):
		it.phase = "docking"
		var cmds := Commands.of(ctx.main)
		var res := cmds.submit(ctx.seat.id, "dock", {"station": id}, "system")
		if res.ok:
			if s.speed() <= REST_MPS:
				it.progress = 1.0
				it.goal_dist_m = 0.0
				it.state = Intent.State.DONE
				return
			it.scratch["rest_s"] = it.scratch.get("rest_s", 0.0) as float
		elif res.code != "not_in_range":
			it.state = Intent.State.FAILED
			it.reason = res.reason
			return
	var point := _point(ctx, body, it)
	var dist := s.global_position.distance_to(point)
	it.goal_dist_m = dist
	it.progress = clampf(1.0 - dist / (it.scratch["start_m"] as float), 0.0, 0.99)
	if FlyToExec.stalled(it, dist, delta):
		it.state = Intent.State.FAILED
		it.reason = FlyToExec.STALL_REASON
		return
	if docked and s.speed() <= SLOW_MPS:   # slow enough to stop where it is
		s.cmd_thrust = Vector3.ZERO
		s.cmd_boost = false
		s.cmd_brake = true
		return
	var via := FlyToExec.route(ctx, s.global_position, point, [])
	if via != point:
		ctx.fly(via, FlyToExec.detour_limit(ctx, dist, via), false)
	else:
		ctx.fly(point, ctx.cruise_mps, true, [body])


## Where the ship's origin has to go so that its middle, which docking measures, stands `dist` out along `dir`.
func _point(ctx: AutopilotCtx, body: VoxelBody, it: Intent) -> Vector3:
	var mid := body.com_world() + (it.scratch["dir"] as Vector3) * (it.scratch["dist"] as float)
	return mid + ctx.ship.global_position - ctx.ship.centre_world()


## The direction from the station closest to `toward` in which the ship fits at its standoff without a rock in it,
## `toward` when there is none. A capital ship is longer than the gap between the home station and the next rock.
static func _berth(ctx: AutopilotCtx, body: VoxelBody, toward: Vector3) -> Vector3:
	var c := body.com_world()
	var side := toward.cross(Vector3.UP if absf(toward.y) < 0.9 else Vector3.RIGHT).normalized()
	for tilt in range(0, 181, 20):
		for spin in (1 if tilt == 0 or tilt == 180 else 8):
			var d := toward.rotated(side.rotated(toward, TAU * spin / 8.0), deg_to_rad(tilt))
			if _clear_of_rocks(ctx, c + d * _standoff(ctx.ship, body, d)):
				return d
	return toward


static func _clear_of_rocks(ctx: AutopilotCtx, at: Vector3) -> bool:
	for r: Variant in ctx.main.system.rocks:
		if not is_instance_valid(r):
			continue
		var b := r as VoxelBody
		if b != null and b.is_inside_tree() \
				and at.distance_to(b.com_world()) < AutopilotCtx.radius_of(b) + ctx.ship.built_m * 0.5 + FlyToExec.STATION_CLEAR_M:
			return false
	return true


## Distance from the station centre along `dir` where the ship clears the hull, kept inside 95 % of the dock range.
static func _standoff(ship: Ship, body: VoxelBody, dir: Vector3) -> float:
	var c := body.com_world()
	var limit := AutopilotCtx.dock_range_of(body, ship) * 0.95
	var need := ship.built_m * 0.5 + Main.DOCK_CLEARANCE
	if Main.is_landmark(body):
		return clampf(Main.clear_beyond(body, dir, need) + 2.0, 4.0, limit)
	var d := 4.0
	while d < limit and Main.hull_near(body, c + dir * d, need):
		d += 4.0
	return minf(d, limit)
