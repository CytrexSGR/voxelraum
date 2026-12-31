class_name ShuttleAids
extends RefCounted
## Pure helpers for what the player sees in the base shuttle (docs/plan-builder-1.md, P5): the 3 s prediction line,
## the wreck countdown and the texts about the cargo. No nodes, so tests call them directly.

## Seconds the prediction line looks ahead.
const PREDICT_S := 3.0
## Points of the line including its start (one per half second).
const PREDICT_POINTS := 7


## World positions of the line `pos + vel * t` for t = 0 .. `seconds`, `n` points (n >= 2). It assumes the speed
## stays as it is: the shuttle is slow to turn and to stop, so this is what the player has to steer against.
static func predict_points(pos: Vector3, vel: Vector3, seconds := PREDICT_S, n := PREDICT_POINTS) -> PackedVector3Array:
	var out := PackedVector3Array()
	var count := maxi(n, 2)
	for i in count:
		out.append(pos + vel * (seconds * float(i) / float(count - 1)))
	return out


## "9:41" for 581 s; negative or NaN counts as 0:00.
static func format_clock(seconds: float) -> String:
	var s := maxi(ceili(seconds) if seconds == seconds else 0, 0)
	return "%d:%02d" % [floori(float(s) / 60.0), s % 60]


## Marker text over the player's wreck: "Wreck 9:41" while it lasts, "Wreck dissolving" once it crumbles.
static func wreck_label(life_left: float, crumbling: bool) -> String:
	if crumbling:
		return "Wreck dissolving"
	return "Wreck  " + format_clock(life_left)


## The note at the eject: the hold stays in the wreck and comes back at the rebuild while the wreck lasts.
static func cargo_note(wreck_life_s: float) -> String:
	return "Cargo stays in the wreck: rebuild within %s to get it back." % format_clock(wreck_life_s)


## Persistent line in the shuttle panel. `units` = cargo in the wreck, `left` = seconds until it crumbles
## (< 0 when there is no wreck any more).
static func cargo_line(units: float, left: float, crumbling: bool) -> String:
	if left < 0.0:
		return "Wreck gone: cargo lost" if units > 0.0 else ""
	if units <= 0.0:
		return ""
	if crumbling:
		return "Cargo in the wreck: dissolving"
	return "Cargo in the wreck: %d units, %s left" % [roundi(units), format_clock(left)]
