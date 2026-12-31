extends SceneTree
## Regression: pooled or never-emitted particle nodes and MultiMeshes must not draw uninitialised buffers
## (long coloured streaks across the sky at game start, 2026-12-06). Real Main scene, headless. Run:
## godot --audio-driver Dummy --headless --path . --script tests/test_fx_pools.gd

var _failed := 0
var _seen_emitting: Dictionary = {}   # instance id -> true once a particle node was seen emitting


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	StartScreen.shown = true
	_run.call_deferred()


func _particles(n: Node, out: Array[Node]) -> void:
	if n is CPUParticles3D or n is GPUParticles3D:
		out.append(n)
	for c in n.get_children():
		_particles(c, out)


func _multimeshes(n: Node, out: Array[MultiMeshInstance3D]) -> void:
	if n is MultiMeshInstance3D:
		out.append(n as MultiMeshInstance3D)
	for c in n.get_children():
		_multimeshes(c, out)


func _poll() -> void:
	var all: Array[Node] = []
	_particles(root, all)
	for p in all:
		if (p is CPUParticles3D and (p as CPUParticles3D).emitting) or (p is GPUParticles3D and (p as GPUParticles3D).emitting):
			_seen_emitting[p.get_instance_id()] = true


func _run() -> void:
	await process_frame
	var main := (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(main)
	for i in 30:
		await process_frame
		_poll()
	for i in 10:
		await physics_frame
		_poll()
	_run_checks(main.fx)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _run_checks(fx: Fx) -> void:
	_poll()
	# 1. Every particle node that never emitted is not visible in the tree.
	var all: Array[Node] = []
	_particles(root, all)
	var bad: Array[String] = []
	for p in all:
		var vis := (p as Node3D).is_visible_in_tree()
		if vis and not _seen_emitting.has(p.get_instance_id()):
			bad.append(str(p.get_path()))
	_check("found particle nodes in the booted game", all.size() > 0)
	_check("no never-emitted particle node is visible (%d nodes)" % all.size(), bad.is_empty(),
			"%d visible: %s" % [bad.size(), ", ".join(bad.slice(0, 5))])
	# 2. No MultiMesh shows more instances than were written.
	var mmis: Array[MultiMeshInstance3D] = []
	_multimeshes(root, mmis)
	var over: Array[String] = []
	for mmi in mmis:
		var mm := mmi.multimesh
		if mm == null:
			continue
		if mm.visible_instance_count > mm.instance_count:
			over.append("%s visible %d > count %d" % [mmi.get_path(), mm.visible_instance_count, mm.instance_count])
		elif mm.visible_instance_count == -1 and mm.instance_count > 0:
			# All instances show: the owner must have written all of them. PropRenderer keeps its buffer
			# (16 floats per instance).
			var par := mmi.get_parent()
			if par is PropRenderer:
				var pr := par as PropRenderer
				var written := 0
				for id: int in range(0, 512):
					if pr.instance_of(id) == mmi:
						written = pr.buffer_of(id).size() / 16
				if written < mm.instance_count:
					over.append("%s shows %d, only %d written" % [mmi.get_path(), mm.instance_count, written])
			else:
				over.append("%s shows all %d instances with no known writer" % [mmi.get_path(), mm.instance_count])
	_check("no MultiMesh shows unwritten instances (%d instances checked)" % mmis.size(), over.is_empty(), "; ".join(over))
	# 3. Fx.burst / Fx.spark make the node visible and emit.
	var before: Array[Node] = []
	_particles(fx, before)
	# Miners and ships near the station may have thrown sparks already: those nodes are in use.
	_check("Fx pool nodes start hidden", before.size() > 0 and before.all(func(n: Node) -> bool:
			return not (n as Node3D).visible or _seen_emitting.has(n.get_instance_id())), "visible pool node(s) before the first emit")
	fx.burst(Vector3(0, 500, 0), Color(1, 0.5, 0.2), 12, 5.0)
	var burst_node := _find_at(fx, Vector3(0, 500, 0))
	_check("burst: node found at the position", burst_node != null)
	if burst_node != null:
		_check("burst: node visible and emitting", burst_node.visible and burst_node.emitting)
	fx.spark(Vector3(0, 600, 0), Vector3.UP, true, 8, 5.0)
	var spark_node := _find_at(fx, Vector3(0, 600, 0))
	_check("spark: node found at the position", spark_node != null)
	if spark_node != null:
		_check("spark: node visible and emitting", spark_node.visible and spark_node.emitting)


func _find_at(fx: Node, pos: Vector3) -> CPUParticles3D:
	for c in fx.get_children():
		if c is CPUParticles3D and (c as CPUParticles3D).global_position.is_equal_approx(pos):
			return c as CPUParticles3D
	return null
