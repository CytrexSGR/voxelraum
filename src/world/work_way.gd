class_name WorkWay
## Ways past the great works (`GreatWorks`), the factions' building sites (`FactionSites`) and the relics (`SignalSites`) for
## ships. A way that only passes one goes round its ball; a way that starts or ends among its parts goes by its real extent,
## asked of the physics space: straight where that is free, else by a door outside the ball from which it is. The way points
## of traffic are moved out of the balls. Without a work all of it is the target itself.

## Kept beyond half the ship's length from the parts of a work, and from its ball.
const PARTS_M := 14.0
const BALL_M := 30.0
## A door lies this far outside the ball.
const DOOR_OUT_M := 30.0
## How far ahead on the line through a door a ship steers, so that it stays on it.
const LEAD_M := 40.0
## A captain's berth: this far in front of what his way in would hit, and apart from the next one's (radians).
const BERTH_M := 45.0
const BERTH_FAN := 0.22


## The way point for `ship` to `target`: round the works that lie between, never into one. For traffic.
static func aside(ship: Ship, target: Vector3) -> Vector3:
	var sites := _sites(ship)
	if sites.is_empty():
		return target
	var room := ship.built_m * 0.5 + BALL_M
	return _round_balls(sites, ship.global_position, _pushed(sites, target, room), room, true)


## The heading point of a ship that attacks `target`: round the works between them. A target among the parts of a work is
## flown at as it is.
static func past(ship: Ship, target: Vector3) -> Vector3:
	var room := ship.built_m * 0.5 + BALL_M
	var sites := _sites(ship).filter(func(s: WorkSite) -> bool: return target.distance_to(s.global_position) >= s.radius() + room)
	return target if sites.is_empty() else _round_balls(sites, ship.global_position, target, room, true)


## `point`, or the nearest spot outside every work's ball when it lies in one. A way point moved like this can be reached.
static func out_of(ship: Ship, point: Vector3) -> Vector3:
	var sites := _sites(ship)
	return point if sites.is_empty() else _pushed(sites, point, ship.built_m * 0.5 + BALL_M)


## The way point for `ship` to a `point` it has to reach, among the parts of a work too.
static func way(ship: Ship, point: Vector3) -> Vector3:
	var sites := _sites(ship)
	if sites.is_empty():
		return point
	var pos := ship.global_position
	var room := ship.built_m * 0.5 + BALL_M
	var goal := among(ship, sites, pos, point)
	return _round_balls(sites, pos, goal, room, false)


## The part of a way that goes by the real extent: `point` itself unless the way starts or ends in a work's ball and the
## straight line is not free, then a spot on the way in or out. What is left to go round, `goes_round` tells.
static func among(ship: Ship, sites: Array[WorkSite], pos: Vector3, point: Vector3) -> Vector3:
	var room := ship.built_m * 0.5 + BALL_M
	var thick := ship.built_m * 0.5 + PARTS_M
	for site in sites:
		var c := site.global_position
		var r := site.radius() + room
		var goal_in := point.distance_to(c) < r
		var ship_in := pos.distance_to(c) < r
		if not goal_in and not ship_in:
			continue
		if open(ship, pos, point, thick):
			return point
		if goal_in:
			var door := _door(ship, site, point, pos, r, thick)
			if door != Vector3.INF:
				var on := Geometry3D.get_closest_point_to_segment(pos, door, point)
				if pos.distance_to(on) < PARTS_M:
					return on.move_toward(point, LEAD_M)
				if not ship_in:
					return door
		if ship_in:
			var out := _door(ship, site, pos, point, r, thick)
			return point if out == Vector3.INF else out
	return point


## True when the ball of `site` is one to go round on the way from `pos` to `point`: neither lies in it.
static func goes_round(site: WorkSite, pos: Vector3, point: Vector3, room: float) -> bool:
	var r := site.radius() + room
	return pos.distance_to(site.global_position) >= r and point.distance_to(site.global_position) >= r


## True when a ball of `thick` m comes from `a` to `b` without touching anything solid.
static func open(ship: Ship, a: Vector3, b: Vector3, thick: float) -> bool:
	var ball := SphereShape3D.new()
	ball.radius = thick
	var q := PhysicsShapeQueryParameters3D.new()
	q.shape = ball
	q.transform = Transform3D(Basis.IDENTITY, a)
	q.motion = b - a
	q.collision_mask = 1
	q.exclude = [ship.get_rid()]
	return ship.get_world_3d().direct_space_state.cast_motion(q)[0] >= 1.0


## Where a captain's ship lies to unload at the work: before what the way in from `from` hits, each of `lane` beside the next.
static func berth(main: Main, work: Dictionary, from: Vector3, lane: int) -> Vector3:
	var c := GridCodec.vec_from(work["pos"])
	var r := FactionSites.SITE_R if work.has("site") else main.works.radius(work["kind"] as String)
	var out := from - c
	out = out.normalized() if out.length_squared() > 1.0 else Vector3.BACK
	out = out.rotated(Vector3.UP, float(lane % 5 - 2) * BERTH_FAN)
	var far := c + out * (r + BERTH_M)
	if main.system == null or not main.system.is_inside_tree():
		return far
	var hit := main.system.get_world_3d().direct_space_state.intersect_ray(PhysicsRayQueryParameters3D.create(far, c, 1))
	if hit.is_empty():
		return far   # the way in runs through a mouth of it, or it is not built yet
	return (hit["position"] as Vector3) + out * BERTH_M


## The nearest to `toward` of the spots outside the ball of `site` that a straight line reaches from `p`: along the way to
## `toward`, from the middle out, along the work's axes and between them. Vector3.INF when none is.
static func _door(ship: Ship, site: WorkSite, p: Vector3, toward: Vector3, r: float, thick: float) -> Vector3:
	var b := site.global_basis.orthonormalized()
	var c := site.global_position
	var doors: Array[Vector3] = []
	for d: Vector3 in [toward - p, p - c, b.z, -b.z, b.x, -b.x, b.y, -b.y, b.x + b.z, b.x - b.z, b.z - b.x, -b.x - b.z]:
		if d.length_squared() < 0.25:
			continue
		var n := d.normalized()
		var m := p - c
		var along := m.dot(n)
		var under := along * along - m.length_squared() + r * r
		if under < 0.0:
			continue   # already outside and heading away
		doors.append(p + n * (sqrt(under) - along + DOOR_OUT_M))
	doors.sort_custom(func(x: Vector3, y: Vector3) -> bool: return x.distance_squared_to(toward) < y.distance_squared_to(toward))
	for door in doors:
		if open(ship, p, door, thick):
			return door
	return Vector3.INF


## The way point past the balls that lie on the line to `goal`. `leave`: a ship that stands in one is led straight out.
static func _round_balls(sites: Array[WorkSite], pos: Vector3, goal: Vector3, room: float, leave: bool) -> Vector3:
	var aim := goal
	for turn in 2:   # the way round one may run into the next
		var hit: WorkSite = null
		for site in sites:
			var c := site.global_position
			if goes_round(site, pos, goal, room) or (leave and pos.distance_to(c) < site.radius() + room):
				if Geometry3D.get_closest_point_to_segment(c, pos, aim).distance_to(c) < site.radius() + room:
					hit = site
					break
		if hit == null:
			break
		aim = FlyToExec._round(pos, aim, hit.global_position, hit.radius() + room)
	return aim


static func _pushed(sites: Array[WorkSite], point: Vector3, room: float) -> Vector3:
	var out := point
	for site in sites:
		var c := site.global_position
		var r := site.radius() + room
		var d := out.distance_to(c)
		if d < r:
			out = c + ((out - c) / d if d > 0.01 else Vector3.UP) * (r + 1.0)
	return out


## His works, the factions' sites and the relic that stand in the current system.
static func solid(main: Main) -> Array[WorkSite]:
	var out: Array[WorkSite] = []
	if main.works != null and not main.state.works.is_empty():
		out = main.works.solid_sites()
	if main.sites != null:
		out.append_array(main.sites.solid_bodies())
	if main.signals != null:
		out.append_array(main.signals.solid_bodies())
	return out


## Those of the system `ship` flies in.
static func _sites(ship: Ship) -> Array[WorkSite]:
	var n: Node = ship.get_parent()
	while n != null and not n is Main:
		n = n.get_parent()
	var main := n as Main
	if main == null:
		return []
	return solid(main)
