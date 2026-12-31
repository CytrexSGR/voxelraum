class_name FollowExec
extends IntentExecutor
## `follow {body = the owner's ship, range_m = 80}`: keep station behind a body. Standing; `on_station` inside
## 50-130 % of `range_m`; fails with "target lost" when the body is gone or dead. The goal point is `range_m` behind
## the target's velocity (its position when it drifts), led by half a second; the approach speed is the target's
## plus a share of the gap, so the follower neither lags nor rams. Closer than 40 % of the range it only brakes.
## In a match it fails with "contact lost" once the side no longer sees the enemy ship it follows.

const BACK_TAU_S := 1.0


func validate(ctx: AutopilotCtx, args: Dictionary) -> CmdResult:
	var t := _target_of(ctx, args)
	if t == null:
		if args.has("body"):
			return CmdResult.fail("invalid_target", "No such body (ids change after a jump).")
		return CmdResult.fail("invalid_target", "There is no ship of the owner to follow.")
	if t == ctx.ship:
		return CmdResult.fail("invalid_target", "A ship cannot follow itself.")
	var ts := t as Ship
	if ts != null and not SideView.in_sight(ctx.main, ctx.seat.id, ts):
		return CmdResult.fail("refused", "That ship is not in sight. Fly to where you saw it last.")
	return null


func start(_ctx: AutopilotCtx, it: Intent) -> void:
	it.phase = "approach"
	it.standing = true


func tick(ctx: AutopilotCtx, it: Intent, delta: float) -> void:
	var t := _target_of(ctx, it.args)
	var ts := t as Ship
	if t == null or not t.is_inside_tree() or (ts != null and not ts.alive):
		it.state = Intent.State.FAILED
		it.reason = "target lost"
		return
	if ts != null and not SideView.in_sight(ctx.main, ctx.seat.id, ts):
		it.state = Intent.State.FAILED
		it.reason = "contact lost"
		return
	var s := ctx.ship
	var range_m := it.args.get("range_m", 80.0) as float
	var pos := s.global_position
	var tp := t.global_position
	var tv := t.linear_velocity
	var d := pos.distance_to(tp)
	it.goal_dist_m = d
	it.on_station = d >= range_m * 0.5 and d <= range_m * 1.3
	it.phase = "station" if it.on_station else "approach"
	if d < range_m * 0.4:
		Steer.face(s, tp + tv)
		Steer.hold(s)
		return
	# Which side is "behind" follows the target's heading through a low-pass (BACK_TAU_S): when the target turns the
	# goal swings round on an arc instead of jumping to the other side of it, so the follower never has to U-turn.
	var back := it.scratch.get("back", Vector3.ZERO) as Vector3
	var want := back
	if tv.length() > 2.0:
		want = -tv.normalized()
	elif back == Vector3.ZERO:
		want = pos - tp
		want = want.normalized() if want.length_squared() > 1e-6 else -t.global_transform.basis.z
	if back == Vector3.ZERO:
		back = want
	else:
		var mixed := back.lerp(want, 1.0 - exp(-delta / BACK_TAU_S))
		back = mixed.normalized() if mixed.length_squared() > 1e-6 else want
	it.scratch["back"] = back
	var goal := tp + back * range_m + tv * 0.5
	var gd := pos.distance_to(goal)
	ctx.fly_past(goal, tv.length() + 0.4 * gd, false, [t])


## The followed ship: `body` as NetId, or (absent) the local player's ship. 
func _target_of(ctx: AutopilotCtx, args: Dictionary) -> VoxelBody:
	if args.has("body"):
		return ctx.body(args["body"] as int)
	var p := ctx.main.player
	return p if p != null and is_instance_valid(p) else null
