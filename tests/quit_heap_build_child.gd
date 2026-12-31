extends SceneTree
## Child of tests/test_quit_heap.gd, not a test of its own: installs the owned-blueprint source of build mode
## (BuildMode.set_state fills the static BlueprintStore.extra_sources) and quits. Before the fix the source was a lambda,
## and the process aborted at exit with rc 134 (heap corruption: the lambda holds the script that the engine frees
## before the static table), in a minimal script, not in the full game.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/quit_heap_build_child.gd


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _run() -> void:
	await process_frame
	var bm := BuildMode.new()
	bm.set_state(GameState.new_game(1))
	root.add_child(bm)
	await process_frame
	BlueprintStore.extra_sources.call()
	# Do not read BlueprintStore or BuildMode after this point: touching those scripts changes the free order.
	quit(0)
