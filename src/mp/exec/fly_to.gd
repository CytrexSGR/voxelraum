class_name FlyToExec
extends IntentExecutor
## `fly_to {pos | body, arrive_speed = 0, stop_m = 30}`: fly to a point (or a body) and stop. Done within `stop_m` of
## the point at no more than `arrive_speed + 2` m/s. To a body the distance is the gap between it and the ship: from the
## body's surface to the ship's middle less half the ship's length (a capital ship is longer than a station is wide).
## It gets round rocks, stations, gate rings and great works on the way (`route`) and fails when it gets no closer (`stalled`);
## `go_dock` shares both. A work whose ball the way starts or ends in is passed by its real extent (`WorkWay.among`).

const DETOUR_CLEAR_M := 60.0
const STATION_CLEAR_M := 10.0   # beyond half the ship's length, round a station's bounding ball
const WAY_IN_M := 400.0         # how far out a way in between several of them is looked for, and its room to spare
const WAY_IN_CLEAR_M := 10.0
const STALL_S := 45.0           # game seconds without a new best distance before an order gives up
const STALL_STEP_M := 5.0
const STALL_REASON := "Got no closer for 45 s: the way is blocked or the target pulls away. Try from another side."


func validate(ctx: AutopilotCtx, args: Dictionary) -> CmdResult:
	if args.has("pos") == args.has("body"):
		return CmdResult.fail("bad_args", "Give either 'pos' or 'body'.")
	if args.has("body"):
		var b := ctx.body(args["body"] as int)
		if b == null:
			return CmdResult.fail("invalid_target", "No such body (ids change after a jump).")
		if b == ctx.ship:
			return CmdResult.fail("invalid_target", "That is your own ship.")
	return null


func start(ctx: AutopilotCtx, it: Intent) -> void:
	it.phase = "approach"
	it.scratch["start_m"] = maxf(_goal(ctx, it)["dist"] as float, 1.0)
	it.goal_dist_m = it.scratch["start_m"] as float


func tick(ctx: AutopilotCtx, it: Intent, delta: float) -> void:
	var g := _goal(ctx, it)
	if g.is_empty():
		it.state = Intent.State.FAILED
		it.reason = "target lost"
		return
	var ship := ctx.ship
	var stop_m := it.args.get("stop_m", 30.0) as float
	var arrive := it.args.get("arrive_speed", 0.0) as float
	var dist := g["dist"] as float
	it.goal_dist_m = dist
	it.progress = clampf(1.0 - dist / (it.scratch["start_m"] as float), 0.0, 1.0)
	if dist <= stop_m and ship.speed() <= arrive + 2.0:
		it.progress = 1.0
		it.state = Intent.State.DONE
		return
	if stalled(it, dist, delta):
		it.state = Intent.State.FAILED
		it.reason = STALL_REASON
		return
	var ignore: Array = []
	if g.has("body"):
		ignore.append(g["body"])
	var point := g["point"] as Vector3
	var via := route(ctx, ship.global_position, point, ignore)
	if via != point:
		# A rock or a station lies on the line: round it first, speed still bound by the stopping distance to the goal.
		var lim := detour_limit(ctx, dist, via)
		ctx.fly(via, lim, false, ignore)
	elif arrive <= 0.0:
		ctx.fly(point, ctx.cruise_mps, true, ignore)
	else:
		# Not stopping: the approach speed falls to `arrive` as the point nears.
		var room := maxf(dist - stop_m, 0.0)
		var lim := arrive + sqrt(2.0 * Steer.decel(ship) * 0.6 * room)
		ctx.fly(point, minf(ctx.cruise_mps, lim), false, ignore)
	var near := dist < stop_m * 3.0
	it.phase = "arrive" if near else "approach"


## Speed round a rock or a station: what can still be shed before the goal; a fast seat also slows for the waypoint,
## which it would otherwise pass wide.
static func detour_limit(ctx: AutopilotCtx, dist: float, via: Vector3) -> float:
	var brake := 2.0 * Steer.decel(ctx.ship) * 0.6
	var lim := minf(ctx.cruise_mps, sqrt(brake * dist) + 1.0)
	if ctx.cruise_mps > AutopilotCtx.CRUISE_MPS:
		lim = minf(lim, sqrt(brake * ctx.ship.global_position.distance_to(via)) + AutopilotCtx.CRUISE_MPS)
	return lim


## True once `dist` has set no new best for `STALL_S`.
static func stalled(it: Intent, dist: float, delta: float) -> bool:
	if dist < (it.scratch.get("best_m", INF) as float) - STALL_STEP_M:
		it.scratch["best_m"] = dist
		it.scratch["stall_s"] = 0.0
		return false
	it.scratch["stall_s"] = (it.scratch.get("stall_s", 0.0) as float) + delta
	return (it.scratch["stall_s"] as float) >= STALL_S


## `point`, or a waypoint round what the straight line to it would run into: the bounding balls of rocks and stations
## (the ray of Steer.avoid only reacts at 40-220 m, too late for a heavy ship, and finds no way round). A goal inside a
## ball (a dock point, a spot beside a rock) is entered from its own side. `skip`: bodies that are the goal itself. Among the
## parts of a great work the way point is the one `WorkWay` gives, and the rest of this goes round what lies before it.
static func route(ctx: AutopilotCtx, pos: Vector3, point: Vector3, skip: Array) -> Vector3:
	var gap := _way_out(ctx, pos, point, skip)
	if gap != point:
		return gap
	var goal := point
	var sites := WorkWay.solid(ctx.main)
	if not sites.is_empty():
		if not skip.is_empty():   # the work of the gate he takes: the gate's own line leads through its mouth
			sites = sites.filter(func(w: WorkSite) -> bool: return not skip.has(w))
		goal = WorkWay.among(ctx.ship, sites, pos, point)
	var balls := _balls(ctx, skip, pos, goal)
	var aim := goal
	var round_goal: Array[Array] = []
	for ball in balls:
		if goal.distance_to(ball[0] as Vector3) < (ball[1] as float):
			round_goal.append(ball)
	if round_goal.size() > 1:
		aim = _way_in(pos, goal, round_goal, balls)
	elif round_goal.size() == 1:
		var c := round_goal[0][0] as Vector3
		var out := goal - c
		if out.length() > 1.0 and (pos - c).normalized().dot(out.normalized()) < 0.7:
			aim = c + out.normalized() * (round_goal[0][1] as float) * 1.2
	for turn in 3:   # the way round one ball may run into the next
		var length := pos.distance_to(aim)
		if length < 1.0:
			break
		var dir := (aim - pos) / length
		var first := -1
		var first_t := INF
		for i in balls.size():
			var c := balls[i][0] as Vector3
			var r := balls[i][1] as float
			if aim == goal and goal.distance_to(c) < r:
				continue
			var t := clampf((c - pos).dot(dir), 0.0, length)
			if t <= 0.0 or (pos + dir * t).distance_to(c) >= r:
				continue
			if pos.distance_to(c) < r:
				t = 0.0   # getting out of the ball the ship is in comes before rounding any other
			if t < first_t:
				first = i
				first_t = t
		if first < 0:
			break
		aim = _round(pos, aim, balls[first][0] as Vector3, balls[first][1] as float)
		if first_t == 0.0:
			break
	return aim


## `point`, or a spot outside the large station whose ball the ship is in: such a station is hollow (berths, rings), and neither
## the straight line nor the way out from its middle has to be free. The first direction in which no hull is left ahead:
## towards the goal, from the middle, out of the berth's mouth, along the station's axes.
static func _way_out(ctx: AutopilotCtx, pos: Vector3, point: Vector3, skip: Array) -> Vector3:
	for b in Sensors.stations_in_system(ctx.ship):
		if b.grid == null or not b.is_inside_tree() or skip.has(b) or not Main.is_landmark(b):
			continue
		var vs := b.voxel_size
		var r := AutopilotCtx.radius_of(b)
		var middle := b.global_transform * (b.origin_offset + Vector3(b.grid.sx, b.grid.sy, b.grid.sz) * vs * 0.5)
		var mid := ctx.ship.centre_world() if pos == ctx.ship.global_position else pos
		if mid.distance_to(middle) >= r or point.distance_to(middle) < r:
			continue
		var index := HullIndex.of(b)
		var turn := b.global_basis.orthonormalized()
		var o := (b.to_local(mid) - b.origin_offset) / vs - Vector3(0.5, 0.5, 0.5)
		var reach := (ctx.ship.built_m * 0.5 + 2.0) / vs
		var dirs: Array[Vector3] = [point - mid, mid - middle, turn * LandmarkComposer.BAY, turn.y, -turn.y, turn.x, -turn.x, -turn.z]
		for k in dirs.size():
			var d := dirs[k].normalized()
			if d.length_squared() < 0.5 or index.last_touch(o, (turn.inverse() * d).normalized(), reach) > 0.0:
				continue
			return point if k == 0 else pos + d * (2.0 * r)
	return point


## A goal inside several balls at once (a dock point between the station and a rock): in from the side of one may lead
## through the middle of the other. `point` when the straight line comes no nearer to any of them than the goal itself
## is, else a spot outside all balls from which it does not: the nearest one along the directions between them.
static func _way_in(pos: Vector3, point: Vector3, round_goal: Array[Array], balls: Array[Array]) -> Vector3:
	var straight := true
	var sum := Vector3.ZERO
	for ball in round_goal:
		var c := ball[0] as Vector3
		var near := Geometry3D.get_closest_point_to_segment(c, pos, point)
		straight = straight and near.distance_to(c) >= point.distance_to(c) * 0.95
		sum += (point - c).normalized()
	if straight:
		return point
	var first := (point - (round_goal[0][0] as Vector3)).normalized()
	var side := first.cross(Vector3.UP if absf(first.y) < 0.9 else Vector3.RIGHT).normalized()
	var dirs: Array[Vector3] = [sum.normalized()]
	for k in 8:
		dirs.append(side.rotated(first, TAU * k / 8.0) if first.length() > 0.5 else Vector3.UP)
	var best := point
	var best_t := INF
	for d in dirs:
		if d.length() < 0.5 or round_goal.any(func(b: Array) -> bool: return d.dot((point - (b[0] as Vector3)).normalized()) < -0.2):
			continue
		var t := 0.0
		while t < minf(best_t, WAY_IN_M) and balls.any(func(b: Array) -> bool:
				return (point + d * t).distance_to(b[0] as Vector3) < (b[1] as float) + WAY_IN_CLEAR_M):
			t += 10.0
		if t < minf(best_t, WAY_IN_M):
			best_t = t
			best = point + d * t
	return best


## The next waypoint past the ball at `c`: straight out while inside it, else along its tangent on the goal's side.
static func _round(pos: Vector3, goal: Vector3, c: Vector3, r: float) -> Vector3:
	var d := pos.distance_to(c)
	var out := (pos - c) / d if d > 0.01 else Vector3.UP
	if d < r:
		return pos + out * (r - d + 40.0)
	var side := (goal - c) - out * (goal - c).dot(out)
	if side.length_squared() < 1.0:
		side = out.cross(Vector3.UP)
		if side.length_squared() < 1e-6:
			side = out.cross(Vector3.RIGHT)
	var a := asin(minf(r * 1.1 / d, 1.0))
	return pos + (side.normalized() * sin(a) - out * cos(a)) * maxf(d * cos(a), 40.0)


## [centre, radius to stay out of] of every rock, station, great work and gate ring of the system. A ring whose opening the straight line
## from `pos` to `point` goes through is no obstacle: that is how a ship takes a gate.
static func _balls(ctx: AutopilotCtx, skip: Array, pos: Vector3, point: Vector3) -> Array[Array]:
	var out: Array[Array] = []
	for r: Variant in ctx.main.system.rocks:
		if not is_instance_valid(r):
			continue   # mined out and freed; casting it would be a script error
		var b := r as VoxelBody
		if b != null and b.is_inside_tree() and not skip.has(b):
			out.append([b.com_world(), AutopilotCtx.radius_of(b) + maxf(DETOUR_CLEAR_M, ctx.ship.built_m * 0.5 + STATION_CLEAR_M)])
	for b in Sensors.stations_in_system(ctx.ship):   # in a match its two bases, else the home station and the NPC ones
		if b.grid == null or not b.is_inside_tree() or b.is_queued_for_deletion() or skip.has(b):
			continue
		var middle := b.global_transform * (b.origin_offset + Vector3(b.grid.sx, b.grid.sy, b.grid.sz) * b.voxel_size * 0.5)
		out.append([middle, AutopilotCtx.radius_of(b) + ctx.ship.built_m * 0.5 + STATION_CLEAR_M])
	# A great work or a faction's site that stands, finished or not, is as solid as a station.
	var room := ctx.ship.built_m * 0.5 + WorkWay.BALL_M
	for site in WorkWay.solid(ctx.main):
		if not skip.has(site) and WorkWay.goes_round(site, pos, point, room):
			out.append([site.global_position, site.radius() + room])
	for g: Gate in ctx.main.system.gates():
		if is_instance_valid(g) and g.is_inside_tree() and not skip.has(g) and not g.passes(pos, point):
			# The ring is flat: its outer radius holds it.
			out.append([g.global_position, g.grid.sx * g.voxel_size * 0.5 + ctx.ship.built_m * 0.5 + STATION_CLEAR_M])
	return out


## {"point": where to steer, "dist": the distance that counts, "body": the target body or absent}; {} when the body is gone.
func _goal(ctx: AutopilotCtx, it: Intent) -> Dictionary:
	var pos := ctx.ship.global_position
	if it.args.has("pos"):
		var p := AutopilotCtx.vec(it.args["pos"])
		return {"point": p, "dist": pos.distance_to(p)}
	var b := ctx.body(it.args["body"] as int)
	if b == null or not b.is_inside_tree():
		return {}
	var c := b.com_world()
	var r := AutopilotCtx.radius_of(b)
	var mid := ctx.ship.centre_world()
	var half := ctx.ship.built_m * 0.5
	var away := mid - c
	away = away.normalized() if away.length_squared() > 1e-6 else Vector3.BACK
	var stop_m := it.args.get("stop_m", 30.0) as float
	# Steer at a point on our side of the hull, never into it.
	var point := c + away * (r + half + stop_m * 0.5) + pos - mid
	return {"point": point, "dist": maxf(mid.distance_to(c) - r - half, 0.0), "body": b}
