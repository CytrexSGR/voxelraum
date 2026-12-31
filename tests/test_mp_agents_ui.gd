extends SceneTree
## Multiplayer stage 1, package 1.11: SeatLog (ring + JSONL), the F7 agents panel and the inspector page "Agents"
## (docs/plan-mp-stage1.md 1.11).
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_mp_agents_ui.gd
## It clears `SeatLog.log_dir()`: it refuses to run without XDG_DATA_HOME (your own logs) unless `-- --log-dir=<path>` is given.

const TOKEN := "agents-ui-token-0123456789-abcdefgh"

var _failed := 0
var _main: Main
var _scratch := ""


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _wipe(dir: String) -> void:
	for d in DirAccess.get_directories_at(dir):
		_wipe(dir.path_join(d))
	for f in DirAccess.get_files_at(dir):
		DirAccess.remove_absolute(dir.path_join(f))
	DirAccess.remove_absolute(dir)


func _kinds(es: Array[Dictionary]) -> Array[String]:
	var out: Array[String] = []
	for e in es:
		out.append(str(e["k"]))
	return out


func _first(es: Array[Dictionary], kind: String) -> int:
	for i in es.size():
		if str(es[i]["k"]) == kind:
			return i
	return -1


func _find(n: Node, node_name: String) -> Node:
	if n.name == node_name:
		return n
	for c in n.get_children():
		var r := _find(c, node_name)
		if r != null:
			return r
	return null


func _find_button(n: Node, text: String) -> Button:
	if n is Button and (n as Button).text == text:
		return n as Button
	for c in n.get_children():
		var r := _find_button(c, text)
		if r != null:
			return r
	return null


func _run() -> void:
	await process_frame
	if OS.get_environment("XDG_DATA_HOME") == "" and not SeatLog.log_dir().begins_with("/"):
		print("FAIL refusing to run: set XDG_DATA_HOME to a scratch dir (this test clears the agent logs)")
		quit(1)
		return
	_scratch = OS.get_user_data_dir().path_join("mp_agents_ui_saves")
	DirAccess.make_dir_recursive_absolute(_scratch)
	var base := ProjectSettings.globalize_path(SeatLog.log_dir()) if SeatLog.log_dir().begins_with("user://") else SeatLog.log_dir()
	_wipe(base)
	# Six old sessions: the first write of the new session must prune down to five.
	for i in 6:
		var old := base.path_join("2020-01-0%d_00-00-00" % (i + 1))
		DirAccess.make_dir_recursive_absolute(old)
		var f := FileAccess.open(old.path_join("agent+x.jsonl"), FileAccess.WRITE)
		f.store_line("{\"k\":\"event\"}")
		f.close()
	var tokens := _scratch.path_join("tokens.json")
	var tf := FileAccess.open(tokens, FileAccess.WRITE)
	tf.store_string(JSON.stringify({"seats": [{"token": TOKEN, "seat": "agent:t1", "kind": "agent", "name": "Tee", "role": "pilot"}]}))
	tf.close()
	_main = await MpBoot.boot(self, 1, "home", _scratch)
	var slog := SeatLog.of(_main)
	_check("setup: SeatLog is an MP node", slog != null)
	var panel := slog.get_node_or_null("AgentsPanel") as AgentsPanel
	_check("setup: AgentsPanel exists", panel != null)
	_check("setup: F7 is the action agents_panel", InputMap.has_action("agents_panel"))

	# Unchanged behaviour: no panel without F7, no files without a non-local seat.
	await _frames(30)
	_check("quiet: panel hidden by default", not panel.visible)
	_check("quiet: no session folder before an agent seat acts", slog.session_dir() == "" and SeatLog.list_sessions(base).size() == 6,
		str(SeatLog.list_sessions(base)))
	_check("quiet: log_dir() default or --log-dir", SeatLog.log_dir() != "")
	var local_cmds := Commands.of(_main)
	local_cmds.submit("local", "say", {"text": "owner thinking"}, "ui")
	_check("quiet: the local seat is not logged", slog.entries("local").is_empty() and slog.session_dir() == "")

	# An agent seat connects through the seat port, flies and speaks.
	var port := SeatPort.of(_main)
	_check("agent: port opens", port.start(0, false, tokens) == OK)
	var client := MpPortClient.new()
	_check("agent: client connects", client.connect_to(port.port()) == OK and await client.wait_open())
	var welcome := await client.hello(TOKEN)
	_check("agent: hello ok", str(welcome.get("type", "")) == "welcome", str(welcome))
	var seat := _main.seats.get_seat("agent:t1")
	var ship := _main.spawn_ship_here(Blueprints.player(), 0,
		Transform3D(Basis.IDENTITY, _main.player.global_position + Vector3(9000, 0, -9000)))
	_main.seats.set_ship("agent:t1", ship)
	var to := ship.global_position + Vector3(0, 0, 3000)
	var r := Commands.of(_main).submit("agent:t1", "fly_to", {"pos": [to.x, to.y, to.z]})
	_check("agent: fly_to accepted", r.ok, r.code + " " + r.reason)
	Commands.of(_main).submit("agent:t1", "say", {"text": "Heading for the far marker."})
	Commands.of(_main).submit("agent:t1", "fly_to", {})   # refused: no target
	await _frames(70)
	var es := slog.entries("agent:t1", 500)
	print("entries: ", _kinds(es))
	var ii := _first(es, "intent")
	var ci := _first(es, "command")
	var ti := _first(es, "thought")
	_check("log: connect event first", es.size() > 0 and str(es[0]["k"]) == "event" and str(es[0].get("ev", "")) == "connected", str(es.slice(0, 1)))
	_check("log: intent, command and thought entries exist", ii >= 0 and ci >= 0 and ti >= 0, str(_kinds(es)))
	_check("log: in order intent < command < thought", ii < ci and ci < ti, "%d %d %d" % [ii, ci, ti])
	_check("log: entries carry tick and t", es.all(func(e: Dictionary) -> bool: return e.has("tick") and e.has("t") and e.has("k")))
	_check("log: ticks never go backwards", _ticks_sorted(es))
	_check("log: the thought text is kept", str(es[ti].get("text", "")) == "Heading for the far marker.", str(es[ti]))
	_check("log: the intent entry names fly_to", str(es[ii].get("intent", "")) == "fly_to" and str(es[ii].get("state", "")) == "active", str(es[ii]))
	_check("log: the refused command has its code", es.any(func(e: Dictionary) -> bool: return str(e.get("k", "")) == "command" and str(e.get("code", "")) == "bad_args"), str(es))
	_check("log: say is a thought only, not also a command", not es.any(func(e: Dictionary) -> bool: return str(e.get("cmd", "")) == "say"))
	_check("log: entries(n) returns the tail", slog.entries("agent:t1", 2).size() == 2 and slog.entries("agent:t1", 2)[1] == es[es.size() - 1])
	_check("log: unknown seat has no entries", slog.entries("agent:nobody").is_empty())

	# JSONL on disk.
	var sessions := SeatLog.list_sessions(base)
	_check("jsonl: session folder exists, five kept", slog.session_name() != "" and sessions.size() == 5 and sessions.has(slog.session_name()), str(sessions))
	_check("jsonl: the oldest sessions were pruned", not sessions.has("2020-01-01_00-00-00") and not sessions.has("2020-01-02_00-00-00"), str(sessions))
	var path := slog.session_dir().path_join(SeatLog.file_name("agent:t1"))
	_check("jsonl: seat file exists", FileAccess.file_exists(path), path)
	var lines := FileAccess.get_file_as_string(path).strip_edges().split("\n")
	var parsed := 0
	for l in lines:
		if JSON.parse_string(l) is Dictionary:
			parsed += 1
	_check("jsonl: every line parses", parsed == lines.size() and parsed == es.size(), "%d/%d vs %d" % [parsed, lines.size(), es.size()])
	var from_disk := SeatLog.read_seat(slog.session_name(), "agent:t1", 500, base)
	_check("jsonl: read_seat gives the same kinds", _kinds(from_disk) == _kinds(es), str(_kinds(from_disk)))
	_check("jsonl: list_seats finds the seat", SeatLog.list_seats(slog.session_name(), base) == PackedStringArray(["agent:t1"]), str(SeatLog.list_seats(slog.session_name(), base)))

	# The F7 panel.
	var press := InputEventKey.new()
	press.physical_keycode = KEY_F7
	press.keycode = KEY_F7
	press.pressed = true
	Input.parse_input_event(press)
	await process_frame
	await process_frame
	_check("panel: F7 opens it", panel.visible, "visible=%s" % panel.visible)
	await process_frame
	var heading := _find(panel, AgentsPanel.node_key("Seat", "agent:t1"))
	_check("panel: lists the seat", heading != null and (heading as Label).text.contains("Tee"), str(heading))
	var intent_l := _find(panel, AgentsPanel.node_key("Intent", "agent:t1")) as Label
	_check("panel: shows the intent with its phase", intent_l != null and intent_l.text.contains("fly_to") and intent_l.text.contains(str(seat.intent.get("phase", "?"))), intent_l.text if intent_l != null else "none")
	var real_wd := _main.mp_node("SeatWatchdog")   # package 1.13 adds the real node; this test needs the slot empty first
	if real_wd != null:
		_main.remove_child(real_wd)
		real_wd.queue_free()
	_check("panel: no Unpark button without a watchdog", _find_button(panel, "Unpark") == null)
	seat.parked = "stuck"
	panel.toggle()
	panel.toggle()
	_check("panel: shows the parked flag", _has_label(panel, "PARKED (stuck)"))
	_check("panel: still no Unpark button without a watchdog", _find_button(panel, "Unpark") == null)
	var wd_script := GDScript.new()
	wd_script.source_code = "extends Node\nvar got := \"\"\nfunc unpark(id: String) -> void:\n\tgot = id\n"
	wd_script.reload()
	var wd := wd_script.new() as Node
	wd.name = "SeatWatchdog"
	_main.add_child(wd)
	panel.toggle()
	panel.toggle()
	var btn := _find_button(panel, "Unpark")
	_check("panel: Unpark appears with a watchdog", btn != null)
	if btn != null:
		btn.pressed.emit()
	_check("panel: Unpark calls the watchdog with the seat id", str(wd.get("got")) == "agent:t1", str(wd.get("got")))
	wd.queue_free()
	press.pressed = false
	panel.toggle()
	_check("panel: toggle closes it", not panel.visible)
	seat.parked = ""

	# The inspector page.
	var entry := InspectorPages.get_entry("agents")
	_check("page: registered for the World host", not entry.is_empty() and entry["host"] == InspectorPages.HOST_WORLD, str(entry))
	var page := (load("res://src/inspector/agents/agents_page.gd") as GDScript).new() as InspectorPage
	root.add_child(page)
	var vb := VBoxContainer.new()
	root.add_child(vb)
	page.build_ui(vb)
	page.set("dir_override", base)
	page.enter()
	await process_frame
	_check("page: lists the session", (page.call("sessions") as PackedStringArray).has(slog.session_name()))
	_check("page: lists the seat", (page.call("seats") as PackedStringArray).has("agent:t1"))
	var rows := page.call("timeline_rows") as Array[PackedStringArray]
	_check("page: timeline has rows", rows.size() > 3, str(rows.size()))
	await process_frame
	var table := _find(vb, "TimelineTable") as GridContainer
	_check("page: renders a table with 3 cells per row", table != null and table.get_child_count() == 3 * (rows.size() + 1),
		"%s vs %d" % [str(table.get_child_count()) if table != null else "no table", 3 * (rows.size() + 1)])
	page.call("set_filter", "event", false)
	page.call("set_filter", "command", false)
	page.call("set_filter", "thought", false)
	var only_intent := page.call("timeline_rows") as Array[PackedStringArray]
	_check("page: filter keeps only intent rows", only_intent.size() > 0 and only_intent.size() < rows.size() and only_intent.all(func(r: PackedStringArray) -> bool: return r[1] == "intent"), str(only_intent))
	_check("page: text of an intent row names the intent", only_intent[0][2].begins_with("fly_to"), only_intent[0][2])
	page.queue_free()
	vb.queue_free()

	# Rotation.
	slog.rotate_bytes = 600
	for i in 12:
		slog.add("agent:t1", "thought", {"text": "padding line number %d to fill the file" % i})
	var rotated := slog.session_dir().path_join(SeatLog.file_name("agent:t1").get_basename() + ".1.jsonl")
	_check("rotate: the .1 file exists", FileAccess.file_exists(rotated), rotated)
	_check("rotate: the live file is below the limit", FileAccess.open(path, FileAccess.READ).get_length() < 600 + 200)
	_check("rotate: the ring stays at its cap", slog.entries("agent:t1", 100000).size() <= SeatLog.RING)
	slog.rotate_bytes = SeatLog.ROTATE_BYTES
	for i in 520:
		slog.add("agent:t1", "event", {"ev": "filler"})
	_check("ring: 500 entries at most", slog.entries("agent:t1", 100000).size() == SeatLog.RING, str(slog.entries("agent:t1", 100000).size()))

	client.close()
	port.stop()
	await MpBoot.free_main(_main)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _ticks_sorted(es: Array[Dictionary]) -> bool:
	for i in range(1, es.size()):
		if (es[i]["tick"] as int) < (es[i - 1]["tick"] as int):
			return false
	return true


func _has_label(n: Node, text: String) -> bool:
	if n is Label and (n as Label).text.begins_with(text):
		return true
	for c in n.get_children():
		if _has_label(c, text):
			return true
	return false
