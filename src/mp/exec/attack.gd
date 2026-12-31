class_name AttackExec
extends IntentExecutor
## `attack {body, style = "standoff"}`: COMBAT mode, keep a distance (standoff: 70 % of the longest gun range, close:
## 150 m), face the target and fire with the lead of the guns and the seat's aim error and reaction time. The order
## counts as "fire at will" on its target whatever the fire policy says. Standing; `on_station` while the target is
## alive and within twice the weapon range. Done when the target is dead or gone ("freed"). In a match an enemy ship
## the side no longer sees is not followed: the ship flies to where it was seen last and the order fails.
## Backing off and strafing slide past stations and rocks (`_keep_clear`); the longer flights are Steer's, which avoids obstacles.

const CLOSE_M := 150.0
const STANDOFF_FRAC := 0.7
const STRAFE_PERIOD_TICKS := 480
const STRAFE_THRUST := 0.5
const BRAKE_MPS2 := 0.5
const MAX_CLOSE_MPS := 30.0
const MAX_BACK_MPS := 12.0
## Arrived at the last sight of a lost contact.
const LOST_AT_M := 150.0
## Clearance beyond the bounding balls of the station or rock and of the own ship's half length.
const STATION_CLEAR_M := 30.0
const ROCK_CLEAR_M := 15.0
const SLIDE_MPS := 12.0


func validate(ctx: AutopilotCtx, args: Dictionary) -> CmdResult:
	var t := ctx.body(args["body"] as int)
	var base := t as Station   # a player's station: only that of a rival side, which only a match has
	if t == null or not (t is Ship or t is NpcStation or (base != null and Teams.rival_sides(ctx.ship.team, base.team))):
		return CmdResult.fail("invalid_target", "That body cannot be attacked.")
	if t == ctx.ship:
		return CmdResult.fail("invalid_target", "A ship cannot attack itself.")
	# Never the owner's ship, never a seat of the same side, never a friendly station: an agent that follows untrusted
	# text (MP3) must not be steered into shooting its own side. Seats on two different player sides are enemies.
	var ts := t as Ship
	var of_seat := ts != null and ctx.main.seats != null and ctx.main.seats.seat_of_ship(ts) != null
	var rival := ts != null and Teams.rival_sides(ctx.ship.team, ts.team)   # in a match the owner can be a rival
	if not rival and (t == ctx.main.player or of_seat):
		return CmdResult.fail("invalid_target", "That ship belongs to a player.")
	var ns := t as NpcStation
	if ns != null and ns.kind != NpcStation.Kind.NEST:   # the order would never end
		return CmdResult.fail("refused", "Stations of the factions cannot be damaged, only pirate nests. Attack ships")
	# The captain of a game of its own may start a war, a wingman or a borrowed helm may not.
	if base == null and not Sensors.is_hostile(ctx.ship, t) and not CoreCommands.is_captain(ctx.main, ctx.seat):
		return CmdResult.fail("invalid_target", "That target is not hostile.")
	if ts != null and not SideView.in_sight(ctx.main, ctx.seat.id, ts):
		return CmdResult.fail("refused", "That ship is not in sight. Fly to where you saw it last.")
	return null


func start(ctx: AutopilotCtx, it: Intent) -> void:
	it.phase = "approach"
	it.standing = true
	var t := ctx.body(it.args["body"] as int)
	it.scratch["target"] = t
	it.scratch["last"] = t.com_world()   # in sight: `validate` saw to it
	it.scratch["since"] = ctx.main.host_tick()


func tick(ctx: AutopilotCtx, it: Intent, delta: float) -> void:
	var t := FirePolicy.live(it.scratch.get("target", null))
	var ts := t as Ship
	if t == null or not is_instance_valid(t) or not t.is_inside_tree() or t.is_queued_for_deletion() \
			or (ts != null and not ts.alive):
		it.reason = "Target destroyed or gone."
		it.state = Intent.State.DONE
		return
	if ts != null and not SideView.in_sight(ctx.main, ctx.seat.id, ts):
		_search(ctx, it)
		return
	var s := ctx.ship
	FirePolicy.ensure_mode(ctx, "combat")
	var pos := s.global_position
	var tpos := t.com_world()
	it.scratch["last"] = tpos
	var dist := pos.distance_to(tpos)
	var reach := FirePolicy.weapon_range(s)
	it.goal_dist_m = dist
	it.on_station = dist <= reach * 2.0
	it.phase = "engaged" if dist <= reach else "approach"
	var frac := STANDOFF_FRAC
	var siege := StationMatch.of(ctx.main) if t is Station else null
	if siege != null:
		frac = siege.opts["standoff_frac"] as float
	var want := CLOSE_M if (it.args.get("style", "standoff") as String) == "close" else reach * frac
	var dir := (tpos - pos) / maxf(dist, 1e-3)
	var rel := (s.linear_velocity - t.linear_velocity).dot(dir)   # > 0: closing
	var err := dist - want
	# Speed that can still be stopped at the standoff distance (the hulls accelerate about 1 m/s^2): approach on
	# a braking curve, back off the same way when too close.
	var v_want := signf(err) * sqrt(2.0 * BRAKE_MPS2 * absf(err))
	v_want = clampf(v_want, -MAX_BACK_MPS, MAX_CLOSE_MPS)
	it.scratch["goal"] = tpos - dir * want
	var thrust := Vector3.ZERO
	thrust.z = clampf((v_want - rel) * 0.5, -1.0, 1.0)
	if dist < want * 1.5:
		var phase_ticks := (ctx.main.host_tick() - (it.scratch["since"] as int)) % STRAFE_PERIOD_TICKS
		thrust.x = STRAFE_THRUST if phase_ticks < STRAFE_PERIOD_TICKS / 2 else -STRAFE_THRUST
	if dist > want * 3.0:
		# Far: fly toward the standoff point (avoid rocks on the line); the nose follows the heading.
		ctx.fly_past(tpos - dir * want * 2.0, AutopilotCtx.CRUISE_MPS * 1.5, true, [t])
	else:
		s.cmd_thrust = thrust
		s.cmd_brake = false
		s.cmd_boost = false
		_keep_clear(ctx, it, ts, thrust.z > 0.0)
	var reacted := ctx.main.host_tick() - (it.scratch["since"] as int) >= ctx.aim.reaction_ticks()
	FirePolicy.engage(ctx, t, delta, reacted)
	if dist <= want * 3.0:
		Steer.face(s, s.aim_point)


## The contact is lost: guns off, to the last sight, and there the order ends.
func _search(ctx: AutopilotCtx, it: Intent) -> void:
	var s := ctx.ship
	FirePolicy.cease(s)
	var last := it.scratch["last"] as Vector3
	it.phase = "lost_contact"
	it.on_station = false
	it.goal_dist_m = s.global_position.distance_to(last)
	if it.goal_dist_m <= LOST_AT_M:
		it.reason = "Contact lost where the ship was seen last."
		it.state = Intent.State.FAILED
		return
	ctx.fly_past(last, AutopilotCtx.CRUISE_MPS * 1.5, true, [])


## Nothing that stands still is flown into: the velocity the commands ask for loses what points at a station or rock
## faster than the ship could still stop, and slides past instead. `target`: a ship attacked (no obstacle here).
## `closing`: the way in minds stations only; braking for rocks on it made the scripted matches a minute longer.
func _keep_clear(ctx: AutopilotCtx, it: Intent, target: Ship, closing: bool) -> void:
	var s := ctx.ship
	var t := Tuning.g()
	var basis := s.global_transform.basis.orthonormalized()
	var vmax := t.max_speed * s.speed_mult
	var side_v := vmax * t.strafe_speed_frac
	var c := s.cmd_thrust
	var want := basis * Vector3(c.x * side_v, c.y * side_v, -c.z * vmax * (1.0 if c.z > 0.0 else t.reverse_frac))
	if s.cmd_brake:
		want = Vector3.ZERO
	var pos := s.com_world()
	var half := s.built_m * 0.5
	var balls: Array[Array] = []
	for b in Sensors.stations_in_system(s):
		balls.append([b.com_world(), AutopilotCtx.radius_of(b) + half + STATION_CLEAR_M])
	for r: Variant in ([] if closing else ctx.main.system.rocks):
		if is_instance_valid(r) and r != target and (r as VoxelBody).is_inside_tree():
			balls.append([(r as VoxelBody).com_world(), AutopilotCtx.radius_of(r as VoxelBody) + half + ROCK_CLEAR_M])
	var bound := false
	var brake := false
	for ball in balls:
		var to := (ball[0] as Vector3) - pos
		var d := to.length()
		var gap := d - (ball[1] as float)
		if d < 0.01 or gap > 150.0:
			continue
		var n := to / d
		var allowed := sqrt(2.0 * Steer.decel(s) * 0.6 * maxf(gap, 0.0))
		if gap < 0.0:
			allowed = maxf(gap * 0.5, -SLIDE_MPS * 0.5)
		# Too close, but not on the way in: out of it instead of braking, which would hold the ship there for good.
		brake = brake or s.linear_velocity.dot(n) > maxf(allowed, 0.0) + 3.0
		var excess := want.dot(n) - allowed
		if excess <= 0.0:
			continue
		bound = true
		want -= n * excess
		var along := want - n * want.dot(n)
		if along.length() < 3.0:
			# Head on: past it on one side, kept for this order.
			var hint := it.scratch.get("slide", basis.x) as Vector3
			it.scratch["slide"] = hint
			along = hint - n * hint.dot(n)
		want += along.normalized() * minf(excess, SLIDE_MPS)
	if brake:
		s.cmd_brake = true
		s.cmd_boost = false
		return
	if not bound:
		return
	var local := basis.inverse() * want
	var ahead := -local.z
	s.cmd_thrust = Vector3(clampf(local.x / side_v, -1.0, 1.0), clampf(local.y / side_v, -1.0, 1.0),
		clampf(ahead / (vmax if ahead > 0.0 else vmax * t.reverse_frac), -1.0, 1.0))
	s.cmd_brake = false
	s.cmd_boost = false
