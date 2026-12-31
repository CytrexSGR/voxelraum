class_name EdgeHold
extends RefCounted
## Hysteresis for the HUD's edge arrows (docs/plan-builder-1.md P4). An arrow that points at a target off screen
## takes its direction from the target's offset from the screen centre. Directly behind the camera that offset
## is a few centimetres of noise, so the arrow used to jump between the top and the bottom edge or between
## left and right. Two rules keep it calm:
## 1. Inside `REAR_CONE_RAD` of dead astern the arrow keeps the direction it had (no direction yet: the raw one).
## 2. A sign of the screen direction only flips once the new component is larger than `DEAD`, so the arrow
##    stays on its side while the component hovers around zero.
## State is per key (gate id, station id ...) and forgotten after `FORGET_S` without a call.

## Half angle of the cone behind the camera in which the raw direction is not trusted (10 deg).
const REAR_CONE_RAD := 0.1745
## A unit-direction component below this does not flip the held sign.
const DEAD := 0.2
const FORGET_S := 1.0

var _state: Dictionary = {}  ## key -> {"d": Vector2 held unit direction, "t": float last call}


## Held screen direction for `key`. `raw` = unit direction from the screen centre to the target (screen y down),
## `rear_rad` = angle between the camera's backward axis and the direction to the target (PI when in front),
## `now` = seconds on any monotone clock.
func hold(key: String, raw: Vector2, rear_rad: float, now: float) -> Vector2:
	var prev := Vector2.ZERO
	var has_prev := false
	if _state.has(key):
		var e: Dictionary = _state[key]
		if now - (e["t"] as float) <= FORGET_S:
			prev = e["d"] as Vector2
			has_prev = true
	var d := raw
	if not d.is_finite() or d.length() < 0.001:
		d = prev if has_prev else Vector2.UP
	d = d.normalized()
	if has_prev:
		if rear_rad < REAR_CONE_RAD:
			d = prev
		else:
			d = _sticky(d, prev)
	_state[key] = {"d": d, "t": now}
	if _state.size() > 64:
		_prune(now)
	return d


## Which edge of the half-extent rectangle `half` the ray along `d` leaves it by: 0 left, 1 right, 2 top, 3 bottom.
static func edge_of(d: Vector2, half: Vector2) -> int:
	var kx := half.x / maxf(absf(d.x), 0.001)
	var ky := half.y / maxf(absf(d.y), 0.001)
	if kx < ky:
		return 0 if d.x < 0.0 else 1
	return 2 if d.y < 0.0 else 3


static func _sticky(d: Vector2, prev: Vector2) -> Vector2:
	var x := d.x
	var y := d.y
	if prev.x != 0.0 and signf(x) != signf(prev.x) and absf(x) < DEAD:
		x = signf(prev.x) * absf(x)
	if prev.y != 0.0 and signf(y) != signf(prev.y) and absf(y) < DEAD:
		y = signf(prev.y) * absf(y)
	var out := Vector2(x, y)
	return out.normalized() if out.length() > 0.001 else prev


func _prune(now: float) -> void:
	for k: String in _state.keys():
		if now - ((_state[k] as Dictionary)["t"] as float) > FORGET_S:
			_state.erase(k)
