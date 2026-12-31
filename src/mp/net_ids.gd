class_name NetIds
extends Node
## Stable ids for voxel bodies (Main child "NetIds", docs/plan-mp-stage1.md 3.3, rule MP7). u16 range 1..65535, given to
## every VoxelBody that enters the tree under Main, released when it leaves, reused only after `REUSE_TICKS` physics
## ticks. Ids are valid within one system visit: a jump takes the old system's bodies out of the tree (their ids are
## released), the new system's bodies get fresh ids. Saved nowhere; agents re-read ids after a load or a jump.

const MAX_ID := 65535
const REUSE_TICKS := 600

var main: Main
## Measuring hook (tests): when on, the `node_added` handler adds its time and call count below.
var profile := false
var profile_usec := 0
var profile_calls := 0

var _by_id: Dictionary = {}          # int -> VoxelBody
var _id_of: Dictionary = {}          # VoxelBody -> int
var _next := 1                       # fresh ids first; recycled ones only when this range is used up
var _released: Array[Vector2i] = []  # FIFO of (id, tick released)
var _clock := 0                      # physics ticks of this world
var _warned := false


static func of(m: Main) -> NetIds:
	return m.mp_node("NetIds") as NetIds


func setup(m: Main) -> void:
	main = m
	var stack: Array[Node] = [m]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		var b := n as VoxelBody
		if b != null:
			_register(b)
		var kids := n.get_children()
		kids.reverse()   # pop_back then visits in tree order
		for k in kids:
			stack.append(k)
	get_tree().node_added.connect(_on_node_added)


func _physics_process(_delta: float) -> void:
	_clock += 1


## 0 when `b` is not registered (not a body, outside the tree, or no id was left).
func id_of(b: Node) -> int:
	if b == null:
		return 0
	return _id_of.get(b, 0) as int


## Null when the id is unknown, released or its body is gone.
func body(id: int) -> VoxelBody:
	var v: Variant = _by_id.get(id, null)
	if v == null or not is_instance_valid(v):
		return null
	var b := v as VoxelBody
	if b == null or not b.is_inside_tree():
		return null
	return b


func all_ids() -> PackedInt32Array:
	var out := PackedInt32Array()
	for k: int in _by_id:
		out.append(k)
	out.sort()
	return out


func _on_node_added(n: Node) -> void:
	var t0 := Time.get_ticks_usec() if profile else 0
	var b := n as VoxelBody
	if b != null and main.is_ancestor_of(b):
		_register(b)
	if profile:
		profile_usec += Time.get_ticks_usec() - t0
		profile_calls += 1


func _register(b: VoxelBody) -> void:
	if _id_of.has(b):
		return
	var id := _alloc()
	if id == 0:
		if not _warned:
			_warned = true
			push_warning("NetIds: no free id (65535 bodies alive or released less than %d ticks ago)" % REUSE_TICKS)
		return
	_by_id[id] = b
	_id_of[b] = id
	b.tree_exiting.connect(_release.bind(b), CONNECT_ONE_SHOT)


func _release(b: VoxelBody) -> void:
	var id := _id_of.get(b, 0) as int
	if id == 0:
		return
	_id_of.erase(b)
	_by_id.erase(id)
	_released.append(Vector2i(id, _clock))


func _alloc() -> int:
	if _next <= MAX_ID:
		_next += 1
		return _next - 1
	if not _released.is_empty() and _clock - _released[0].y >= REUSE_TICKS:
		return _released.pop_front().x
	return 0
