extends SceneTree
## Multiplayer stage 1, package 1.8: the headless host (docs/plan-mp-stage1.md 3.11). Starts tools/mp_host.gd as a child
## godot process through tools/slot_godot.sh (headless, --fixed-fps 60, scenario mine_sell, 30 game seconds), talks to
## it with tools/seatport_client.py while it runs, and checks: exit 0, welcome, nav.home == false, a trade post at the
## current system (through `map`: a seat has no ship before package 1.9, so `nav.stations` is empty), the tree never
## paused. Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_mp_host.gd

const ChildProc := preload("res://tests/child_proc.gd")

const TOKEN := "host-token-0123456789-abcdefghij"

var _failed := 0


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _free_port() -> int:
	var s := TCPServer.new()
	s.listen(0, "127.0.0.1")
	var p := s.get_local_port()
	s.stop()
	return p


## Reads the child's stdout until a line starts with `prefix` (returns it) or the pipe ends (returns ""); tests/child_proc.gd.
func _read_until(out: FileAccess, lines: Array[String], prefix: String) -> String:
	return ChildProc.read_until(out, lines, prefix)


## Starts tools/slot_godot.sh with the child's stderr in a file. Only stdout is read through the pipe: a child that writes
## more than the pipe buffer (64 KB) to an unread stderr blocks forever on exit (engine leak warnings alone are ~31 KB;
## 2026-12-12 the gate timed out at rc 124 twice while the test passed alone). The file's path is in "err_file".
func _spawn(project: String, scratch: String, args: Array[String]) -> Dictionary:
	var err_file := scratch.path_join("child_stderr_%d.log" % Time.get_ticks_usec())
	var argv: Array[String] = ["-c", "exec \"$0\" \"$@\" 2>\"%s\"" % err_file, project.path_join("tools/slot_godot.sh")]
	argv.append_array(args)
	var child := OS.execute_with_pipe("bash", argv)
	if not child.is_empty():
		child["err_file"] = err_file
	return child


## A script error leaves the child running and its exit code clean, and its stderr is in a file the gate never reads.
func _check_child_errors(what: String, child: Dictionary, lines: Array[String]) -> void:
	var errors := ChildProc.script_errors("\n".join(lines) + "\n" + FileAccess.get_file_as_string(child["err_file"] as String))
	_check(what + ": no script error in the child's output", errors == "", errors)


func _run() -> void:
	await process_frame
	_check("child_proc: an error line is found, the same words inside a line are not", ChildProc.script_errors(
		"PASS no SCRIPT ERROR here\nSCRIPT ERROR: boom\n   at: f (res://a.gd:1)\n") == "SCRIPT ERROR: boom\n   at: f (res://a.gd:1)")
	var project := ProjectSettings.globalize_path("res://").trim_suffix("/")
	var scratch := OS.get_user_data_dir().path_join("mp_host_scratch")
	DirAccess.make_dir_recursive_absolute(scratch.path_join("xdg"))
	var tokens := scratch.path_join("t.json")
	var f := FileAccess.open(tokens, FileAccess.WRITE)
	f.store_string(JSON.stringify({"seats": [{"token": TOKEN, "seat": "agent:host", "kind": "agent", "name": "Hosted", "role": "pilot"}]}))
	f.close()
	var port := _free_port()
	OS.set_environment("XDG_DATA_HOME", scratch.path_join("xdg"))   # the child never sees the owner's saves
	var child := _spawn(project, scratch, [
		"--headless", "--fixed-fps", "60", "--path", project, "--script", "tools/mp_host.gd", "--",
		"--scenario=mine_sell", "--seat-tokens=" + tokens, "--seatport-port=%d" % port, "--quit-after=30"])
	_check("host: the child process started", not child.is_empty() and (child["pid"] as int) > 0)
	if child.is_empty():
		quit(1)
		return
	var out := child["stdio"] as FileAccess
	var lines: Array[String] = []
	var ready := _read_until(out, lines, "MP_HOST ready")
	_check("host: it printed ready with the port and the token file", ready.contains("port=%d" % port) and ready.contains(tokens), ready)
	var py: Array = []
	var rc_py := OS.execute("python3", [project.path_join("tools/seatport_client.py"), "--port", str(port), "--token-file", tokens,
		"observe", "map", "command={'name': 'status'}", "ping"], py, true)
	var replies: Array[Dictionary] = []
	for line: String in (py[0] as String).split("\n", false):
		var v: Variant = JSON.parse_string(line)
		if typeof(v) == TYPE_DICTIONARY:
			replies.append(v as Dictionary)
	_check("client: tools/seatport_client.py exits 0 with five replies", rc_py == 0 and replies.size() == 5, "rc %d, %d replies: %s" % [rc_py, replies.size(), str(py)])
	if replies.size() == 5:
		_check("client: welcome for the token's seat", replies[0].get("type") == "welcome" and (replies[0].get("seat") as Dictionary).get("id") == "agent:host")
		var obs := replies[1].get("obs", {}) as Dictionary
		var nav := obs.get("nav", {}) as Dictionary
		_check("client: observation v1 with nav.home == false", obs.get("v") == 1.0 and nav.get("home") == false, str(nav))
		var kinds: Array[String] = []
		for st: Dictionary in ((replies[2].get("systems", []) as Array).filter(func(s: Dictionary) -> bool: return s.get("current") == true)[0] as Dictionary).get("stations", []):
			kinds.append(st.get("kind", "") as String)
		_check("client: the current system of mine_sell has a trade post (map)", kinds.has("trade_post"), str(kinds))
		_check("client: command status ok, pong", (replies[3].get("result", {}) as Dictionary).get("ok") == true and replies[4].get("type") == "pong")
	# the rest of the child's output until it ends
	_read_until(out, lines, "")   # to the end of the pipe
	var done := ""
	for l in lines:
		if l.begins_with("MP_HOST done"):
			done = l
	var pid := child["pid"] as int
	var rc := ChildProc.finish(pid)   # waits for the real exit: the pipe closes before the child can be reaped (rc -1 under load)
	_check("host: the child exited 0 after 30 game seconds", rc == 0 and done.contains("ticks=1800"), "rc %d, %s" % [rc, done])
	_check("host: the tree was never paused", done.contains("paused_seen=false"), done)
	_check_child_errors("host", child, lines)
	_check_raid_flag(project, scratch, tokens)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


## Package 1.12: `--raid-at=<s>` reaches the raid timer (printed as `MP_HOST raid_at=`), and the `done` line carries the
## task facts `ore_sold=` and `waves_cleared=` (the harness of agents/k8_run.py reads them). The `sold` and
## `wave_cleared` lines need a seat that sells or a cleared wave; they are covered by the bot-v1 dry runs of T1 and T2.
func _check_raid_flag(project: String, scratch: String, tokens: String) -> void:
	var child := _spawn(project, scratch, [
		"--headless", "--fixed-fps", "60", "--path", project, "--script", "tools/mp_host.gd", "--",
		"--scenario=raid", "--raid-at=7", "--seat-tokens=" + tokens, "--seatport-port=%d" % _free_port(), "--quit-after=5"])
	_check("raid flag: the child process started", not child.is_empty() and (child["pid"] as int) > 0)
	if child.is_empty():
		return
	var lines: Array[String] = []
	_read_until(child["stdio"] as FileAccess, lines, "")
	ChildProc.finish(child["pid"] as int)   # its stderr is complete once it has exited
	_check_child_errors("raid flag", child, lines)
	var raid_line := ""
	var done := ""
	for l in lines:
		if l.begins_with("MP_HOST raid_at="):
			raid_line = l
		elif l.begins_with("MP_HOST done"):
			done = l
	_check("raid flag: --raid-at=7 is printed as raid_at=7.0", raid_line == "MP_HOST raid_at=7.0", raid_line)
	_check("raid flag: the done line carries ore_sold and waves_cleared", done.contains("ore_sold=0.0") and done.contains("waves_cleared=0"), done)
