class_name SeatLog
extends Node
## What the agent seats did and said (Main child "SeatLog", docs/plan-mp-stage1.md 1.11). Listens to
## `Commands.executed`, `Autopilots.intent_changed`, `Observer.event_added` (stuck, parked, budget and every other seat
## event arrive this way), `SeatPort.seat_connected/seat_disconnected` and keeps per non-local seat a ring of 500 entries
## in memory plus a JSONL file `<log_dir>/<session-start>/<seat>.jsonl` (`:` of the seat id is written as `+`).
## A file rotates to `<seat>.1.jsonl` at 10 MB; at most 5 sessions stay on disk (older folders are deleted when a new
## session writes its first line). Nothing is written and no folder is made until a non-local seat produces an entry,
## and never in observer mode. Entries: {"tick", "t" (game seconds), "k": "intent|command|thought|event|budget", ...}.
## It only reads game state (MP9); consumers: the F7 panel, the inspector page "Agents", the agent-check metrics (1.12).

signal entry_added(seat_id: String, entry: Dictionary)

const RING := 500
const ROTATE_BYTES := 10 * 1024 * 1024
const KEEP_SESSIONS := 5
const DEFAULT_DIR := "user://agent_logs"
## Bytes read from the end of a file by `read_file` (a rotated 10 MB file stays cheap to open).
const TAIL_BYTES := 262144
## Observer events that are already logged in a better shape (intent, command, thought) or are too chatty for a timeline.
const SKIPPED_EVENTS: Array[String] = ["command", "said", "intent_started", "intent_phase", "intent_done", "intent_failed",
	"contact_new", "contact_lost", "hit_taken"]
const FIELD_ARRAY_MAX := 16
const FIELD_STRING_MAX := 520   # a thought (`say`, plan: up to 500 chars) must survive whole

var main: Main
## Test seam: rotation size in bytes.
var rotate_bytes := ROTATE_BYTES

var _rings: Dictionary = {}      # seat id -> Array[Dictionary]
var _files: Dictionary = {}      # seat id -> FileAccess
var _sizes: Dictionary = {}      # seat id -> bytes in the open file
var _session := ""               # folder name; "" until the first write
var _session_dir := ""           # absolute folder of the session
var _levels: Dictionary = {}     # command name -> level


static func of(m: Main) -> SeatLog:
	return m.mp_node("SeatLog") as SeatLog


## The folder the logs live in: the user arg `--log-dir=<path>` or `user://agent_logs`.
static func log_dir() -> String:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--log-dir=") and a.length() > 10:
			return a.substr(10)
	return DEFAULT_DIR


func setup(m: Main) -> void:
	main = m
	if Main.observer:
		return
	var cmds := Commands.of(m)
	if cmds != null:
		cmds.executed.connect(_on_executed)
	var ap := Autopilots.of(m)
	if ap != null:
		ap.intent_changed.connect(_on_intent_changed)
	var obs := Observer.of(m)
	if obs != null:
		obs.event_added.connect(_on_event_added)
	var port := SeatPort.of(m)
	if port != null:
		port.seat_connected.connect(_on_seat_connected)
		port.seat_disconnected.connect(_on_seat_disconnected)
	# The panel exists from the start but stays hidden until F7.
	var panel := AgentsPanel.new()
	panel.name = "AgentsPanel"
	add_child(panel)
	panel.setup(m, self)


func _exit_tree() -> void:
	close_files()


## The last `n` entries of `seat_id`, oldest first (empty for an unknown seat).
func entries(seat_id: String, n := 100) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var ring := _rings.get(seat_id, []) as Array
	for i in range(maxi(ring.size() - maxi(n, 0), 0), ring.size()):
		out.append(ring[i] as Dictionary)
	return out


## Seats that have at least one entry.
func seat_ids() -> PackedStringArray:
	return PackedStringArray(_rings.keys())


## Folder name of this process' session ("" while nothing has been written).
func session_name() -> String:
	return _session


## Absolute folder of this process' session ("" while nothing has been written).
func session_dir() -> String:
	return _session_dir


## Flushes and closes every open file (the next entry reopens it).
func close_files() -> void:
	_files.clear()
	_sizes.clear()


## Adds an entry for `seat_id` (tests and later packages may call it; the seat must exist and not be local).
func add(seat_id: String, kind: String, fields := {}) -> void:
	if main == null or Main.observer or not _tracked(seat_id):
		return
	var tick := main.host_tick()
	var e := {"tick": tick, "t": snappedf(float(tick) / float(Engine.physics_ticks_per_second), 0.01), "k": kind}
	var safe := _safe(fields) as Dictionary
	for key: String in safe:
		if not e.has(key):
			e[key] = safe[key]
	var ring := _rings.get(seat_id, []) as Array
	ring.append(e)
	if ring.size() > RING:
		ring.pop_front()
	_rings[seat_id] = ring
	_write(seat_id, e)
	entry_added.emit(seat_id, e)


# --- sources ------------------------------------------------------------------------------------

func _on_executed(seat_id: String, cmd: String, args: Dictionary, result: CmdResult, origin: String) -> void:
	if cmd == "say" or _level_of(cmd) == "query":
		return   # `say` is logged as the thought the `said` event carries; queries are polling noise
	var f := {"cmd": cmd, "args": args, "ok": result.ok, "code": result.code, "origin": origin}
	if result.reason != "":
		f["reason"] = result.reason
	add(seat_id, "command", f)


func _on_intent_changed(seat_id: String, it: Intent) -> void:
	add(seat_id, "intent", {"intent": it.name, "id": it.id, "state": Intent.STATE_NAMES[it.state], "phase": it.phase,
		"progress": it.progress, "reason": it.reason})


func _on_event_added(seat_id: String, ev: Dictionary) -> void:
	var kind := str(ev.get("k", ""))
	if kind == "said":
		var words := {"text": str(ev.get("text", ""))}
		if ev.get("loud", false) as bool:
			words["loud"] = true
		add(seat_id, "thought", words)
	elif kind == "budget":
		var f := ev.duplicate()
		for drop: String in ["k", "tick"]:
			f.erase(drop)
		f["ev"] = "budget"
		add(seat_id, "budget", f)
	elif not SKIPPED_EVENTS.has(kind):
		var f2 := ev.duplicate()
		for drop2: String in ["k", "tick"]:
			f2.erase(drop2)
		f2["ev"] = kind
		add(seat_id, "event", f2)


func _on_seat_connected(seat: PlayerSession) -> void:
	add(seat.id, "event", {"ev": "connected", "role": seat.role})


func _on_seat_disconnected(seat_id: String, reason: String) -> void:
	add(seat_id, "event", {"ev": "disconnected", "reason": reason})


# --- helpers ------------------------------------------------------------------------------------

func _tracked(seat_id: String) -> bool:
	if main == null or main.seats == null or seat_id == "local":
		return false
	var seat := main.seats.get_seat(seat_id)
	return seat != null and not seat.is_local()


func _level_of(cmd: String) -> String:
	if not _levels.has(cmd):
		var cmds := Commands.of(main)
		if cmds != null:
			for row in cmds.catalog():
				_levels[row["name"] as String] = row["level"] as String
	return _levels.get(cmd, "") as String


## JSON-safe copy with long arrays and strings shortened (a 4096-cell edit must not become a log line).
static func _safe(v: Variant) -> Variant:
	if v is String and (v as String).length() > FIELD_STRING_MAX:
		return (v as String).substr(0, FIELD_STRING_MAX) + "..."
	if v is Array and (v as Array).size() > FIELD_ARRAY_MAX:
		return "<%d entries>" % (v as Array).size()
	if v is Dictionary:
		var out := {}
		var d := v as Dictionary
		for k: Variant in d:
			out[str(k)] = _safe(d[k])
		return out
	if v is Array:
		var arr: Array = []
		for e: Variant in (v as Array):
			arr.append(_safe(e))
		return arr
	return Observer.json_safe(v)


## File name of a seat inside a session folder: `agent:claude-1` -> `agent+claude-1.jsonl` (`+` is not a seat id
## character, so two seats never share a file).
static func file_name(seat_id: String) -> String:
	return seat_id.replace(":", "+") + ".jsonl"


static func seat_of_file(fname: String) -> String:
	return fname.get_basename().replace("+", ":")


static func _abs(path: String) -> String:
	return ProjectSettings.globalize_path(path) if path.begins_with("user://") else path


static func _is_session_name(n: String) -> bool:
	var re := RegEx.new()
	re.compile("^\\d{4}-\\d{2}-\\d{2}_\\d{2}-\\d{2}-\\d{2}(-\\d+)?$")
	return re.search(n) != null


func _write(seat_id: String, e: Dictionary) -> void:
	if not _ensure_session():
		return
	var f := _files.get(seat_id) as FileAccess
	if f == null:
		var path := _session_dir.path_join(file_name(seat_id))
		f = FileAccess.open(path, FileAccess.READ_WRITE if FileAccess.file_exists(path) else FileAccess.WRITE)
		if f == null:
			push_warning("seatlog: cannot write %s (error %d)" % [path, FileAccess.get_open_error()])
			return
		f.seek_end()
		_files[seat_id] = f
		_sizes[seat_id] = f.get_position()
	var line := JSON.stringify(e)
	f.store_line(line)
	f.flush()
	var size := (_sizes.get(seat_id, 0) as int) + line.to_utf8_buffer().size() + 1
	_sizes[seat_id] = size
	if size >= rotate_bytes:
		_rotate(seat_id)


func _rotate(seat_id: String) -> void:
	_files.erase(seat_id)   # closes the file
	_sizes.erase(seat_id)
	var cur := _session_dir.path_join(file_name(seat_id))
	var old := cur.get_basename() + ".1.jsonl"
	if FileAccess.file_exists(old):
		DirAccess.remove_absolute(old)
	DirAccess.rename_absolute(cur, old)


## Makes the session folder on the first write and prunes the old ones. False when the folder cannot be made.
func _ensure_session() -> bool:
	if _session_dir != "":
		return true
	var base := _abs(log_dir())
	var err := DirAccess.make_dir_recursive_absolute(base)
	if err != OK:
		push_warning("seatlog: cannot make %s (error %d)" % [base, err])
		return false
	var stamp := Time.get_datetime_string_from_system(false).replace("T", "_").replace(":", "-")
	var folder := stamp
	var n := 2
	while DirAccess.dir_exists_absolute(base.path_join(folder)):
		folder = "%s-%d" % [stamp, n]
		n += 1
	if DirAccess.make_dir_recursive_absolute(base.path_join(folder)) != OK:
		return false
	_session = folder
	_session_dir = base.path_join(folder)
	_prune(base)
	return true


## Deletes the oldest session folders beyond `KEEP_SESSIONS` (only folders named like a session; the current one stays).
func _prune(base: String) -> void:
	var names := list_sessions(base)   # newest first
	for i in range(KEEP_SESSIONS, names.size()):
		if names[i] == _session:
			continue
		var dir := base.path_join(names[i])
		for f in DirAccess.get_files_at(dir):
			DirAccess.remove_absolute(dir.path_join(f))
		DirAccess.remove_absolute(dir)


# --- readers (the inspector page, tests, 1.12) -------------------------------------------------

## Session folder names under `dir` ("" = `log_dir()`), newest first.
static func list_sessions(dir := "") -> PackedStringArray:
	var base := _abs(dir if dir != "" else log_dir())
	var names: Array[String] = []
	if not DirAccess.dir_exists_absolute(base):
		return PackedStringArray()   # no agent seat wrote yet: not an error
	for d in DirAccess.get_directories_at(base):
		if _is_session_name(d):
			names.append(d)
	names.sort()
	names.reverse()
	return PackedStringArray(names)


## Seat ids that have a log file in `session` (current files only, not the rotated `.1`).
static func list_seats(session: String, dir := "") -> PackedStringArray:
	var base := _abs(dir if dir != "" else log_dir()).path_join(session)
	var out := PackedStringArray()
	if not DirAccess.dir_exists_absolute(base):
		return out
	for f in DirAccess.get_files_at(base):
		if f.ends_with(".jsonl") and not f.ends_with(".1.jsonl"):
			out.append(seat_of_file(f))
	out.sort()
	return out


## The last `n` parsable lines of the JSONL file at `path`, oldest first.
static func read_file(path: String, n := 200) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return out
	var size := f.get_length()
	if size > TAIL_BYTES:
		f.seek(size - TAIL_BYTES)
		f.get_line()   # a partial line
	while not f.eof_reached():
		var line := f.get_line()
		if line == "":
			continue
		var v: Variant = JSON.parse_string(line)
		if v is Dictionary:
			out.append(v as Dictionary)
	return out.slice(maxi(out.size() - maxi(n, 0), 0))


## `read_file` for `seat_id` inside `session`.
static func read_seat(session: String, seat_id: String, n := 200, dir := "") -> Array[Dictionary]:
	var base := _abs(dir if dir != "" else log_dir())
	return read_file(base.path_join(session).path_join(file_name(seat_id)), n)
