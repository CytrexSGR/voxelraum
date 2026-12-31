extends SceneTree
## Child of tests/test_quit_heap.gd, not a test of its own: boots the inspector stage with two hostile corvettes (their
## launchers fire, which builds the missile meshes), lets the fight run 60 physics frames and quits. Before the fix the
## process aborted at exit with rc 134 ("corrupted size vs. prev_size"): MissilePool registered lambdas in the static
## MeshSlots table.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/quit_heap_child.gd


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _run() -> void:
	await process_frame
	InputSetup.install()
	VoxelBody.async_meshing = false
	var stage := (load(InspectorBoot.STAGE_SCENE) as PackedScene).instantiate() as InspectorStage
	root.add_child(stage)
	current_scene = stage
	await _frames(5)
	stage.spawn_class("corvette", "pirates", 1, 1, Transform3D(Basis.IDENTITY, Vector3(-40, 0, 0)))
	stage.spawn_class("corvette", "shipwrights", 2, 0, Transform3D(Basis.IDENTITY, Vector3(40, 0, 0)))
	await _frames(60)
	# Do not read MissilePool or Combat here: touching those scripts changes the order the engine frees them in and
	# hides the corruption (measured: the same run quits clean with a print of Combat.current).
	quit(0)
