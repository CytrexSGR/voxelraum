class_name UndockOutExec
extends IntentExecutor
## `undock_out`: leave the dock (the `undock` command) and fly straight away from the station until the ship is 150 m
## beyond its dock range. Fails when the seat is not docked or `undock` is refused.

const CLEAR_M := 150.0


func validate(ctx: AutopilotCtx, _args: Dictionary) -> CmdResult:
	if _dock_id(ctx) == "":
		return CmdResult.fail("not_docked", "You are not docked.")
	return null


func start(ctx: AutopilotCtx, it: Intent) -> void:
	it.phase = "undocking"
	it.scratch["station"] = _dock_id(ctx)
	it.scratch["sent"] = false
	it.goal_dist_m = CLEAR_M


func tick(ctx: AutopilotCtx, it: Intent, _delta: float) -> void:
	var s := ctx.ship
	if not (it.scratch["sent"] as bool):
		it.scratch["sent"] = true
		var res := Commands.of(ctx.main).submit(ctx.seat.id, "undock", {}, "system")
		if not res.ok:
			it.state = Intent.State.FAILED
			it.reason = res.reason
			return
		it.phase = "leaving"
	var body := ctx.station_body(it.scratch["station"] as String)
	if body == null:
		it.state = Intent.State.DONE   # the station is gone: nothing left to clear
		return
	var c := body.com_world()
	var need := AutopilotCtx.dock_range_of(body, s) + CLEAR_M
	var away := s.centre_world() - c
	var dist := away.length()
	away = away.normalized() if dist > 1e-3 else Vector3.BACK
	it.goal_dist_m = maxf(need - dist, 0.0)
	it.progress = clampf(dist / need, 0.0, 1.0)
	if dist >= need:
		it.progress = 1.0
		it.state = Intent.State.DONE
		return
	Steer.fly(s, ctx.steer, c + away * (need + 60.0), AutopilotCtx.CRUISE_MPS, false)


## "home" or the NPC station id the seat is docked at ("" when it is not).
static func _dock_id(ctx: AutopilotCtx) -> String:
	if ctx.seat.docked_at != "":
		return ctx.seat.docked_at
	return ctx.main.docked_at if ctx.ship == ctx.main.player else ""
