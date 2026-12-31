class_name TargetIndex
extends RefCounted
## The candidate ships of one root node, listed at most once per physics frame (K2) and shared by turrets, battle
## pilots, missile seekers, drones and hangars instead of each walking every child of the root. Per asking team the
## hostile ones are picked out once (`hostile_to`); `near` cuts by distance through a uniform grid.
## Order is always the order of the root's children, so the candidate lists (and with them the tie behaviour of the
## target choice) are the same as a plain scan. A ship added to the root, or one that changes its team
## (`invalidate`), is listed by the next question of the same frame; a ship that died is still in it, so callers
## test the live ship. Positions are those of the build: callers cut by a radius with slack.

const CELL_M := 256.0
## Bits of `flags`: a turret may list the ship; it is small enough for point defence; its bubble is up.
const USABLE := 1
const SMALL := 2
const SHIELDED := 4

## Ships in child order (alive, with a grid, inside the tree), their centres of mass and teams at build time.
var ships: Array[Ship] = []
var pos := PackedVector3Array()
var team := PackedInt32Array()
## Per entry what the turrets' choice weighs besides the place (see `read_traits`).
var flags := PackedByteArray()
var length := PackedFloat64Array()

var _traits_read := false
var _cells: Dictionary = {}   # Vector3i -> PackedInt32Array of indices, ascending
var _hostile: Dictionary = {}   # asking team -> PackedInt32Array of indices, ascending
var _frame := -1
var _version := -1

static var _by_root: Dictionary = {}   # root instance id -> TargetIndex
static var _changes := 0   # counted up by `invalidate`


## The index of `root`'s ships for this physics frame (built on first use).
static func of(root: Node) -> TargetIndex:
	var id := root.get_instance_id()
	var ti: TargetIndex = _by_root.get(id)
	var fr := Engine.get_physics_frames()
	if ti == null:
		_prune()
		ti = TargetIndex.new()
		_by_root[id] = ti
		root.child_entered_tree.connect(ti._on_child_entered)
	if ti._frame != fr or ti._version != _changes:
		ti._frame = fr
		ti._version = _changes
		ti._rebuild(root)
	return ti


## A ship changed its team: every list is built again at its next question.
static func invalidate() -> void:
	_changes += 1


func _on_child_entered(n: Node) -> void:
	if n is Ship:
		_frame = -1


## Drops the entries of roots that no longer exist (a freed station or scene), so the table does not grow
## for the whole process. Runs only when a new root asks.
static func _prune() -> void:
	for k: int in _by_root.keys():
		if not is_instance_valid(instance_from_id(k)):
			_by_root.erase(k)


static func forget_all() -> void:
	_by_root.clear()


func _rebuild(root: Node) -> void:
	ships = []
	var p := PackedVector3Array()
	var t := PackedInt32Array()
	for n in root.get_children():
		var s := n as Ship
		if s != null and s.alive and s.grid != null and s.is_inside_tree():
			ships.append(s)
			p.append(s.com_world())
			t.append(s.team)
	build(p, t)


## Fills `flags` and `length` from the ships, once per build and only for those who ask: the values of the first
## question of the frame serve every turret of it.
func read_traits() -> void:
	if _traits_read:
		return
	_traits_read = true
	var small_m := Tuning.g().pd_fighter_len_m
	flags.resize(ships.size())
	length.resize(ships.size())
	for i in ships.size():
		var v: Variant = ships[i]
		var f := 0
		if is_instance_valid(v):
			var s := v as Ship
			if s.alive and s.grid != null and s.is_inside_tree() and Escape.targetable(s) and not s.has_meta(Warlords.TRUCE):
				length[i] = s.length_m()
				f = USABLE
				if s.class_id == "fighter" or length[i] < small_m:
					f |= SMALL
				var sh := s.shield
				if sh != null and is_instance_valid(sh) and sh.is_up():
					f |= SHIELDED
		flags[i] = f


## Fills positions and teams directly (also the entry point of the unit test) and builds the grid.
func build(p: PackedVector3Array, t: PackedInt32Array) -> void:
	pos = p
	team = t
	_cells = {}
	_hostile = {}
	_traits_read = false
	for i in pos.size():
		var key := _cell(pos[i])
		var a: PackedInt32Array = _cells.get(key, PackedInt32Array())
		a.append(i)
		_cells[key] = a


## Indices (ascending) of the ships hostile to team `me`: one verdict per team on the field (the rule can be a
## Callable), one list per asking team and build.
func hostile_to(me: int) -> PackedInt32Array:
	var c: Variant = _hostile.get(me)
	if c != null:
		return c as PackedInt32Array
	var out := PackedInt32Array()
	var verdict := {}
	for i in team.size():
		var h: Variant = verdict.get(team[i])
		if h == null:
			h = Teams.hostile(team[i], me)
			verdict[team[i]] = h
		if h as bool:
			out.append(i)
	_hostile[me] = out
	return out


static func _cell(v: Vector3) -> Vector3i:
	return Vector3i((v / CELL_M).floor())


## Indices (ascending) of the entries within `radius` of `centre` (plain distance, no team test).
func near(centre: Vector3, radius: float) -> PackedInt32Array:
	var out := PackedInt32Array()
	var n := pos.size()
	if n == 0:
		return out
	var lo := _cell(centre - Vector3.ONE * radius)
	var hi := _cell(centre + Vector3.ONE * radius)
	var span := (hi.x - lo.x + 1) * (hi.y - lo.y + 1) * (hi.z - lo.z + 1)
	var r2 := radius * radius
	if span >= _cells.size():
		# Most of the grid is inside the box anyway: one pass over everything keeps the order for free.
		for i in n:
			if centre.distance_squared_to(pos[i]) <= r2:
				out.append(i)
		return out
	for x in range(lo.x, hi.x + 1):
		for y in range(lo.y, hi.y + 1):
			for z in range(lo.z, hi.z + 1):
				var a: Variant = _cells.get(Vector3i(x, y, z))
				if a == null:
					continue
				for i in a as PackedInt32Array:
					if centre.distance_squared_to(pos[i]) <= r2:
						out.append(i)
	out.sort()
	return out
