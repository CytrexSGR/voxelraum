extends "res://src/fx/battle/guns_effect.gd"
## A missile: it leaves to one side, swings round onto its target and leaves a curling trail of smoke behind.

var from := Vector3.ZERO
var lead := Vector3.ZERO      # first control point
var bend := Vector3.ZERO      # second control point, relative to the target
var target_node: Node3D = null
var target_pos := Vector3.ZERO
var seconds := 2.0
var age := 0.0
var colour := Color(1.0, 0.6, 0.25)
var side_a := Vector3.RIGHT
var side_b := Vector3.UP
var wobble := 1.0
var phase := 0.0
var spacing := 0.8

var _prev := Vector3.ZERO
var _left := 0.0


func begin() -> void:
	_prev = from


func point(u: float) -> Vector3:
	var s := u * (0.3 + 0.7 * u)
	var end := target_pos
	var c2 := end + bend
	var t := 1.0 - s
	var p := from * t * t * t + lead * 3.0 * t * t * s + c2 * 3.0 * t * s * s + end * s * s * s
	var amp := wobble * sin(PI * s) * s
	var w := phase + u * seconds * 7.0
	return p + (side_a * cos(w) + side_b * sin(w * 1.21)) * amp


func step(guns: BattleGuns, dt: float) -> bool:
	age += dt
	if target_node != null and is_instance_valid(target_node):
		target_pos = target_node.global_position
	var u := clampf(age / seconds, 0.0, 1.0)
	var p := point(u)
	var move := p - _prev
	var dist := move.length()
	var dir := move / dist if dist > 0.001 else (target_pos - from).normalized()
	# the trail: puffs at even spacing, whatever the frame rate
	var at := spacing - _left
	while at <= dist:
		var q := _prev + dir * at
		var back := -dir * guns.rng.randf_range(1.0, 5.0) + guns.random_dir() * 0.9
		var born := -dt * (1.0 - at / maxf(dist, 0.001))
		# many thin puffs that lie well inside each other: few solid ones read as a string of beads
		guns.smoke(q + guns.random_dir() * 0.15, back, 1.6, guns.rng.randf_range(0.6, 2.4), guns.rng.randf_range(0.7, 1.8),
				1.5, guns.rng.randf_range(3.4, 5.4), guns.rng.randf_range(2.4, 3.6), colour, 0.72, 1.0, 0.2, born)
		at += spacing
	_left = fposmod(_left + dist, spacing)
	_prev = p
	var tail := p - dir * 1.6
	var flick := 0.85 + 0.3 * guns.rng.randf()
	guns.glow(tail, colour, 0.85 * flick, 2.6, 4, 1.0, 4, phase + age * 5.0)
	guns.live_streak(tail, -dir, 9.0 * flick, 0.75, colour, 1.5)
	guns.body(p, dir, 2.8, 0.34)
	if u >= 1.0:
		guns.impact(target_pos, -dir, colour, 7.0)
		guns.landed.emit(target_pos, "missile")
		guns.cue.emit("missile_hit", target_pos, 7.0, 0.0)
		return false
	return true
