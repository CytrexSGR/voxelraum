class_name ShipPrep
extends RefCounted
## Blueprints made on a worker ahead of their spawn, with their hulls built (`HullBuild`): the main thread only makes the
## meshes, a few per frame, and puts the bodies together. `take` waits for the worker when the ship is due first.

## Main-thread time per frame for the meshes of a prepared hull.
const MESH_BUDGET_US := 4000

## Called off while their worker was still busy: kept until it is done, so that nobody waits for it in a frame.
static var _left: Array[ShipPrep] = []

var _task := -1
var _box: Array[Array] = []  # filled by the worker: its list of blueprints


## `work` returns the blueprints (or entries holding one) and runs on a worker: it may only call what is safe there, and
## takes what it needs of the main thread's state along. `Fleet.warm_up` first.
static func start(work: Callable) -> ShipPrep:
	for i in range(_left.size() - 1, -1, -1):
		if _left[i].done():
			_left.remove_at(i)
	var p := ShipPrep.new()
	var box := p._box
	p._task = WorkerThreadPool.add_task(func() -> void: box.append(work.call()))
	return p


## Builds the hull of blueprint `bp` for kit `kit` (`layers`: its `role_layer()`) into `bp["built"]`. Safe on a worker.
static func hull(bp: Dictionary, kit: int, layers: PackedInt32Array) -> void:
	bp["built"] = HullBuild.of(bp["grid"] as VoxelGrid, bp["voxel_size"] as float, kit, layers)


## Makes some more of the meshes of `bp`'s prepared hull, if it has one. True when nothing is left to do.
static func meshed(bp: Dictionary, budget_us := MESH_BUDGET_US) -> bool:
	var built := bp.get("built") as HullBuild
	return built == null or built.finish(budget_us)


## True when the worker is done and the meshes are made; does up to `budget_us` of the meshes while it asks.
func ready(budget_us := MESH_BUDGET_US) -> bool:
	if not done():
		return false
	var t0 := Time.get_ticks_usec()
	for e: Variant in _box[0]:
		var left := budget_us - (Time.get_ticks_usec() - t0)
		var d := e as Dictionary
		if left <= 0 or not meshed((d["bp"] if d.has("bp") else d) as Dictionary, left):
			return false
	return true


## True when the worker has finished (and is put away).
func done() -> bool:
	if _task >= 0 and WorkerThreadPool.is_task_completed(_task):
		_wait()
	return _task < 0


## Nobody wants the ships any more. Letting go of a prep waits for its worker; this does not (main thread).
func drop() -> void:
	if done() or _left.has(self):
		return
	_left.append(self)
	var root := (Engine.get_main_loop() as SceneTree).root
	if not root.tree_exiting.is_connected(ShipPrep._reap):
		root.tree_exiting.connect(ShipPrep._reap)


## The game closes: what is still left is waited for now. A static variable is emptied after the thread pool is gone,
## and waiting for a task then crashes the exit.
static func _reap() -> void:
	for p in _left:
		p._wait()
	_left.clear()


## The list `work` returned; waits for it. Meshes not made yet are made by the body that takes its hull.
func take() -> Array:
	_wait()
	return _box[0]


func _wait() -> void:
	if _task >= 0:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and _task >= 0:
		WorkerThreadPool.wait_for_task_completion(_task)
