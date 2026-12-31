class_name HeadsBridge
extends Node
## The file bridge between `FactionHeads` and its model process `agents/heads.py` (docs/plan-heads.md): the game writes
## `ask.json`, the process writes `answer.json`. Nothing here waits for the model; a missing or broken process only means
## that the rules decide. Made only when the heads are on.

const PERIOD_S := 0.5
const MAX_BYTES := 4096
const SCRIPT := "res://agents/heads.py"

var dir := "user://heads"
## Start the model process (tests turn it off).
var spawn := true
## () -> FactionHeads: the current game's heads, null for none.
var heads_of: Callable
var pid := -1

var _t := 0.0
var _written := ""


func _ready() -> void:
	DirAccess.make_dir_recursive_absolute(dir)
	for file: String in ["ask.json", "answer.json"]:
		DirAccess.remove_absolute(dir.path_join(file))
	if spawn:
		pid = OS.create_process("python3", [ProjectSettings.globalize_path(SCRIPT), "--dir", ProjectSettings.globalize_path(dir),
			"--parent", str(OS.get_process_id())])
		if pid <= 0:
			push_warning("Faction heads: could not start python3; the rules decide.")


func _exit_tree() -> void:
	if pid > 0 and OS.is_process_running(pid):
		OS.kill(pid)
	pid = -1


func _process(delta: float) -> void:
	_t += delta
	if _t >= PERIOD_S:
		_t = 0.0
		poll()


## One look: write a new question, take an answer.
func poll() -> void:
	if not heads_of.is_valid():
		return
	var heads := heads_of.call() as FactionHeads
	if heads == null:
		return
	var ask := heads.open_ask()
	if not ask.is_empty():
		var key := "%s|%s" % [str(ask["seq"]), str(ask["t"])]
		if key != _written and _write("ask.json", JSON.stringify(ask)):
			_written = key
	var path := dir.path_join("answer.json")
	if not FileAccess.file_exists(path):
		return
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return
	var text := f.get_as_text() if f.get_length() <= MAX_BYTES else ""
	f.close()
	DirAccess.remove_absolute(path)
	var json := JSON.new()
	if text != "" and json.parse(text) == OK and json.data is Dictionary:
		heads.answer(json.data as Dictionary)


func _write(file: String, text: String) -> bool:
	var tmp := dir.path_join(file + ".tmp")
	var f := FileAccess.open(tmp, FileAccess.WRITE)
	if f == null:
		return false
	f.store_string(text)
	f.close()
	return DirAccess.rename_absolute(tmp, dir.path_join(file)) == OK
