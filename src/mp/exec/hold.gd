class_name HoldExec
extends IntentExecutor
## `hold`: brake to a standstill and keep the heading. Standing; `on_station` below 2 m/s.


func start(ctx: AutopilotCtx, it: Intent) -> void:
	it.phase = "braking"
	it.standing = true
	it.scratch["heading"] = ctx.ship.global_transform.basis.orthonormalized()


func tick(ctx: AutopilotCtx, it: Intent, _delta: float) -> void:
	var s := ctx.ship
	s.cmd_target = it.scratch["heading"] as Basis
	s.cmd_has_target = true
	Steer.hold(s)
	s.cmd_fire = false
	it.on_station = s.speed() < 2.0
	it.phase = "holding" if it.on_station else "braking"
