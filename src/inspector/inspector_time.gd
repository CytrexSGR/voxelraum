class_name InspectorTime
extends RefCounted
## Time control of the inspector: Engine.time_scale, pause and a counted step (docs/plan-day-inspector.md decision 5).

const SPEEDS: Array[float] = [0.25, 0.5, 1.0, 2.0, 4.0, 8.0, 16.0]

static var _ticks := 0
static var _world := 0.0 ## world seconds run (sum of scaled tick deltas)
static var _counter: Node
static var _meas_t0 := 0
static var _meas_last := 1.0
static var _meas_w_prev := 0.0


## Pausable node that counts physics ticks; `ticks()` reads it. Created once per scene by `attach`.
class TickCounter extends Node:
	func _ready() -> void:
		process_mode = Node.PROCESS_MODE_PAUSABLE

	func _physics_process(delta: float) -> void:
		InspectorTime._ticks += 1
		InspectorTime._world += delta


static func attach(host: Node) -> void:
	if _counter != null and is_instance_valid(_counter) and _counter.get_parent() == host:
		return
	_counter = TickCounter.new()
	_counter.name = "InspectorTickCounter"
	host.add_child(_counter)
	_meas_t0 = Time.get_ticks_usec()
	_meas_w_prev = _world
	_meas_last = Engine.time_scale


## Physics ticks run (unpaused) since the inspector opened.
static func ticks() -> int:
	return _ticks


## World seconds run (unpaused) since the inspector opened: the sum of the scaled tick deltas.
static func world_seconds() -> float:
	return _world


static func set_speed(x: float) -> void:
	Engine.time_scale = x
	Engine.max_physics_steps_per_frame = maxi(8, ceili(x) + 2)


static func speed() -> float:
	return Engine.time_scale


## World seconds per real second over about the last second (summed tick deltas, which Engine.time_scale scales, over real time).
static func measured() -> float:
	var now := Time.get_ticks_usec()
	var dt := float(now - _meas_t0) / 1.0e6
	if dt >= 1.0:
		_meas_last = (_world - _meas_w_prev) / dt
		_meas_t0 = now
		_meas_w_prev = _world
	return _meas_last


static func set_paused(tree: SceneTree, on: bool) -> void:
	tree.paused = on


static func paused(tree: SceneTree) -> bool:
	return tree.paused


## Advances exactly `n` physics ticks, then pauses. Counted, not "await N physics_frame": that loses a tick.
static func step(tree: SceneTree, n := 1) -> void:
	var start := _ticks
	tree.paused = false
	var frames := 0
	while _ticks < start + n and frames < n + 8:
		await tree.physics_frame
		frames += 1
	if _ticks < start + n:
		push_warning("InspectorTime.step: %d of %d ticks ran" % [_ticks - start, n])
	tree.paused = true


## 1x, default step limit, unpaused. Called on every exit and by Main when it is not an observer.
static func reset() -> void:
	Engine.time_scale = 1.0
	Engine.max_physics_steps_per_frame = 8
	var t := Engine.get_main_loop() as SceneTree
	if t != null:
		t.paused = false
