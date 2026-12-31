extends RefCounted
## Child godot processes for tests (tests/test_mp_host.gd, test_look_world_life.gd, test_soak_live.gd, test_new_ship.gd,
## test_quit_heap.gd).
## A test that starts a child with OS.execute_with_pipe and reads its stdout to the end must not read the exit code at once:
## the pipe closes when the child tears down, a moment BEFORE the parent can reap it, and OS.get_process_exit_code answers -1
## while the process still "runs". Alone that moment is microseconds; on a loaded machine (lab batches on the same cores) it is
## long enough to turn "tool exits 0" into "rc=-1". `finish()` waits for the real exit (OS.is_process_running polls waitpid)
## with a deadline that scales with VOXELRAUM_TIMING_SLACK, and only then reads the code.
## Usage: const ChildProc := preload("res://tests/child_proc.gd") ... var rc := ChildProc.finish(pid)

const TimingCalib := preload("res://tests/timing_calib.gd")

## Seconds a child may take from "stdout closed" to "reaped" on an idle machine. Generous: this is only a hang guard, a
## child that is merely slow is waited for; the wait ends the moment it exits.
const EXIT_WAIT_S := 30.0
const POLL_MS := 20


## Waits until `pid` has exited (poll, no busy loop), at most EXIT_WAIT_S x VOXELRAUM_TIMING_SLACK. Returns the exit code, or
## -1 when the child still runs at the deadline (it is killed then, so a hung child cannot outlive the test).
static func finish(pid: int, wait_s := EXIT_WAIT_S) -> int:
	var deadline := Time.get_ticks_msec() + int(wait_s * TimingCalib.slack() * 1000.0)
	while OS.is_process_running(pid):
		if Time.get_ticks_msec() > deadline:
			OS.kill(pid)
			return -1
		OS.delay_msec(POLL_MS)
	return OS.get_process_exit_code(pid)


## Reads the child's stdout (get_line blocks until the child prints, no polling) into `lines` until a line starts with
## `prefix` (returns it) or the pipe ends (returns ""). A pipe at its end returns "" at once, so 50 empty reads in a row end it.
## An empty `prefix` reads to the end of the pipe.
static func read_until(out: FileAccess, lines: Array[String], prefix := "") -> String:
	var empty := 0
	while empty < 50:
		var line := out.get_line()
		empty = empty + 1 if line == "" else 0
		lines.append(line)
		if prefix != "" and line.begins_with(prefix):
			return line
	return ""


## The lines of a child's output that make a run red, each with its "at:" line, "" for none: what tools/run_tests.sh looks
## for in a test's log (ERR_RE there). The gate reads only that log, so a test that starts a godot checks the child's itself.
static func script_errors(text: String) -> String:
	var rx := RegEx.create_from_string("(?m)^(?:(?:USER )?SCRIPT ERROR|(?:USER )?ERROR: .*Parse Error).*(?:\\n +at: .*)?")
	var found := PackedStringArray()
	for m in rx.search_all(text):
		found.append(m.get_string())
	return "\n".join(found)
