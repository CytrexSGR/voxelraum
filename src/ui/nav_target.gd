class_name NavTarget
extends RefCounted
## The navigation target of the player (docs/plan-map.md step 3): a station, gate, wreck, ship, loot crate or a point
## (asteroid field) he picked on the system map or with the middle mouse button (`TargetPick`). Local UI state: not a Command, not saved, nothing in the simulation reads
## it. The HUD draws a marker with an edge arrow, the radar pins it to its rim. `Ship.soft_target` is the combat target and a
## different thing.

var kind := -1
## station id, gate id, "field:<n>", or the instance id of a node as a string.
var key := ""
var label := ""
var system_id := -1
var fixed := Vector3.ZERO
## An errand on a rock target: the ore item to mine there ("" = none) and what to tell him when the mining is done.
## Every new target clears both; the setter of the errand fills them afterwards.
var ore := ""
var after := ""
var _node: WeakRef = null
var _live := false


## Targets a node; the position follows it.
func set_node(p_kind: int, p_key: String, node: Node, p_label: String, p_system: int) -> void:
	kind = p_kind
	key = p_key
	label = p_label
	system_id = p_system
	_node = weakref(node)
	_live = true
	fixed = Vector3.ZERO
	ore = ""
	after = ""


## Targets a fixed point (an asteroid field).
func set_point(p_kind: int, p_key: String, pos: Vector3, p_label: String, p_system: int) -> void:
	kind = p_kind
	key = p_key
	label = p_label
	system_id = p_system
	_node = null
	_live = true
	fixed = pos
	ore = ""
	after = ""


func clear() -> void:
	kind = -1
	key = ""
	label = ""
	system_id = -1
	fixed = Vector3.ZERO
	_node = null
	_live = false
	ore = ""
	after = ""


func is_set() -> bool:
	return _live


## The live node, null for a point target or a node that is gone.
func node() -> Node:
	if _node == null:
		return null
	var n := _node.get_ref() as Node
	if n == null or not is_instance_valid(n) or n.is_queued_for_deletion():
		return null
	return n


## World position: the node's centre of mass (VoxelBody) or origin, else the fixed point.
func pos() -> Vector3:
	if not _live:
		return Vector3.ZERO
	if _node != null:
		var n := node()
		if n == null:
			return fixed
		var vb := n as VoxelBody
		if vb != null and vb.grid != null and not (vb is Ship):
			fixed = vb.com_world()
		elif n is Node3D:
			fixed = (n as Node3D).global_position
	return fixed


## False when empty, in another system than `current_system`, or when the node is gone.
func valid(current_system: int) -> bool:
	if not _live or system_id != current_system:
		return false
	if _node != null:
		var n := node()
		if n == null or (n is Ship and not (n as Ship).alive):
			return false
	return true
