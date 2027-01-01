extends "res://src/fx/battle/guns_effect.gd"
## A light ribbon behind a node (`BattleGuns.trail`), fading with age. It ends with the node.

var node: Node3D = null
var colour := Color(0.3, 0.6, 1.0)
var width := 1.0
var seconds := 0.8
var offset := Vector3.ZERO

var _last := Vector3.ZERO
var _last_t := -1.0


func step(guns: BattleGuns, _dt: float) -> bool:
	if node == null or not is_instance_valid(node) or not node.is_inside_tree():
		return false
	if not node.is_visible_in_tree():
		_last_t = -1.0
		return true
	var p := node.to_global(offset)
	var moved := p.distance_to(_last)
	if _last_t < 0.0 or moved > maxf(width * 60.0, 250.0):
		_last = p
		_last_t = guns.clock
		return true
	if moved >= maxf(width * 1.5, 1.0):
		guns.ribbon(_last, p, _last_t, guns.clock, width, colour, 0.7, seconds, 0.25)
		_last = p
		_last_t = guns.clock
	elif moved > 0.01:
		guns.live_ribbon(_last, p, width, width, colour, 0.7, 0.25)
	return true
