extends SceneTree
## Regression: the process must quit cleanly after the inspector stage ran a fight with missiles (two hostile ships,
## sync meshing). Cause was heap corruption at exit: MissilePool._ensure_meshes registered lambdas in the static
## MeshSlots table; the engine frees the script before that table, and a lambda holds a reference to its script
## (rc 134, "corrupted size vs. prev_size in fastbins" / "double free or corruption"). No process exit code is masked:
## each run must end with rc 0.
## Starts each child of CHILDREN (tests/quit_heap_child.gd, tests/quit_heap_build_child.gd) RUNS times, one after the other, with a scratch XDG_DATA_HOME.
## The children run WITHOUT tools/slot_godot.sh, directly with this process' own binary: this test already holds a slot, and a child
## that waited for a second slot deadlocks the gate when every slot is held by such a parent (N1). The children inherit the
## parent's CPU pinning and memory scope (systemd scope / taskset), one at a time, so the shared-slot limits still hold.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_quit_heap.gd
## Prints PASS / FAIL lines and `failed: N`.

const ChildProc := preload("res://tests/child_proc.gd")
const RUNS := 10
const CHILDREN := {
	"a missile fight": "tests/quit_heap_child.gd",
	"build mode's blueprint source": "tests/quit_heap_build_child.gd",
}

var _failed := 0


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	await process_frame
	var proj := ProjectSettings.globalize_path("res://").trim_suffix("/")
	var scratch := OS.get_environment("XDG_DATA_HOME")
	if scratch == "":
		scratch = OS.get_user_data_dir().path_join("quit_heap")
	for what: String in CHILDREN:
		var bad := PackedInt32Array()
		var rcs := PackedInt32Array()
		var errors := ""
		for i in RUNS:
			var out: Array = []
			var xdg := "%s/quit_heap_%d" % [scratch, i]
			DirAccess.make_dir_recursive_absolute(xdg)
			var rc := OS.execute("env", ["XDG_DATA_HOME=" + xdg, OS.get_executable_path(), "--audio-driver", "Dummy", "--headless", "--fixed-fps", "60", "--path", proj, "--script", CHILDREN[what]], out, true)
			rcs.append(rc)
			var text := "\n".join(PackedStringArray(out))
			errors += ChildProc.script_errors(text)
			if rc != 0:
				bad.append(i)
				print("INFO run ", i, " rc=", rc, " tail: ", text.right(300).replace("\n", " | "))
		print("INFO rcs (", what, "): ", rcs)
		_check("%d quits after %s end with rc 0" % [RUNS, what], bad.is_empty(), "runs with rc != 0: %s" % str(bad))
		_check("%s: no script error in a child's output" % what, errors == "", errors.left(600))
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)
