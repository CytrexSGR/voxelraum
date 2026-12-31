class_name IntentExecutor
extends RefCounted
## One subclass per intent name (docs/plan-mp-stage1.md, 3.4). An executor object is shared by every seat: all of its
## memory lives on the `Intent` (`scratch`), none in the executor. It writes the ship's `cmd_*` through `Steer`
## (never `PlayerController.auto`) and the intent's `state`/`phase`/`progress`/`goal_dist_m`/`on_station`.


## null = fine, else the failing CmdResult. Runs before the intent starts; `args` is the normalised command argument
## dictionary (vec3 as an array, ids as ints) or, from a direct `Autopilots.start`, whatever the caller built.
func validate(_ctx: AutopilotCtx, _args: Dictionary) -> CmdResult:
	return null


## The intent was accepted: set `phase`, `standing`, remembered targets.
func start(_ctx: AutopilotCtx, _it: Intent) -> void:
	pass


## Every physics tick while the intent is active; may end it by setting `it.state` to DONE or FAILED (and `reason`).
func tick(_ctx: AutopilotCtx, _it: Intent, _delta: float) -> void:
	pass


## The intent ended or was replaced: leave `cmd_*` neutral (thrust 0, fire off). Autopilots holds the ship afterwards.
func stop(ctx: AutopilotCtx, _it: Intent) -> void:
	var s := ctx.ship
	if s == null or not is_instance_valid(s):
		return
	s.cmd_thrust = Vector3.ZERO
	s.cmd_boost = false
	s.cmd_fire = false
	s.cmd_fire_secondary = false
