class_name AimProfile
extends RefCounted
## How well an autopilot aims (docs/plan-mp-stage1.md, 3.4). `perfect()` has no error and no delay (tests, 1.5);
## `skilled_human()` reads the tuning fields `mp_aim_error_deg` and `mp_reaction_s` and is what agent and bot seats use.
## The error is a slowly wandering offset (as the NPC pilots have), drawn from a per-profile stream `Rand.make()` (MP5).

## Cone (degrees) the aim point wanders in around the true lead point.
var aim_error_deg := 0.0
## Seconds a reaction (a rule, a new target) takes; counted in physics ticks by the user.
var reaction_s := 0.0

var _rng: RandomNumberGenerator
var _err := Vector3.ZERO
var _err_goal := Vector3.ZERO
var _err_t := 0.0


static func perfect() -> AimProfile:
	return AimProfile.new()


static func skilled_human() -> AimProfile:
	var p := AimProfile.new()
	var t := Tuning.g()
	p.aim_error_deg = t.mp_aim_error_deg
	p.reaction_s = t.mp_reaction_s
	p._rng = Rand.make()
	return p


## `reaction_s` in physics ticks (MP4: game time is counted in ticks, never wall clock).
func reaction_ticks() -> int:
	return roundi(reaction_s * float(Engine.physics_ticks_per_second))


## `point` (the true lead point) moved by the wandering aim error as seen from `from`. The error grows with the
## distance (a cone), so close targets are hit more often than far ones. Perfect profiles return `point` unchanged.
func aim_at(from: Vector3, point: Vector3, delta: float) -> Vector3:
	if _rng == null or aim_error_deg <= 0.0:
		return point
	_err_t -= delta
	if _err_t <= 0.0:
		_err_t = _rng.randf_range(0.8, 1.6)
		_err_goal = Vector3(_rng.randf_range(-1.0, 1.0), _rng.randf_range(-1.0, 1.0), _rng.randf_range(-1.0, 1.0))
		if _err_goal.length() > 1.0:
			_err_goal = _err_goal.normalized()
	_err = _err.lerp(_err_goal, 1.0 - exp(-1.5 * delta))
	return point + _err * from.distance_to(point) * tan(deg_to_rad(aim_error_deg))
