class_name SeatTokens
extends RefCounted
## Seats and tokens of the seat port (docs/plan-mp-stage1.md 3.6): `user://seatport.json` or the file of
## `--seat-tokens=<path>`. `{"seats": [{"token": "<>= 24 chars>", "seat": "agent:claude-1", "kind": "agent"|"bot",
## "name": "Claude", "role": "pilot"|"wingman"|"resident"|"deputy"|"guest"}]}`. A missing default file is created
## with one random token for `agent:claude-1` (role pilot); a missing custom file is an error (a harness writes its
## own). The file never leaves this machine and the tokens are never logged.

const DEFAULT_PATH := "user://seatport.json"
const MIN_TOKEN := 24
const DEFAULT_SEAT := "agent:claude-1"
## "resident", "deputy" and "guest" are the roles of the lasting world (`WorldGate`): no F6 handover and no wingman
## ship for them. Anything else is "pilot".
const ROLES: Array[String] = ["pilot", "wingman", "resident", "deputy", "guest"]

## Entries that passed validation: {"token", "seat", "kind", "name", "role"}.
var entries: Array[Dictionary] = []
var path := ""
var created := false
var error := ""


## `custom_path` "" = the default file (created when missing).
static func load_file(custom_path := "") -> SeatTokens:
	var t := SeatTokens.new()
	t.path = custom_path if custom_path != "" else DEFAULT_PATH
	if not FileAccess.file_exists(t.path):
		if custom_path != "":
			t.error = "Token file not found: %s" % t.path
			return t
		t._create_default()
		return t
	var text := FileAccess.get_file_as_string(t.path)
	var v: Variant = JSON.parse_string(text)
	if typeof(v) != TYPE_DICTIONARY or typeof((v as Dictionary).get("seats")) != TYPE_ARRAY:
		t.error = "Token file is not {\"seats\": [...]}: %s" % t.path
		return t
	for row: Variant in (v as Dictionary)["seats"] as Array:
		var e := t._entry(row)
		if not e.is_empty():
			t.entries.append(e)
	if t.entries.is_empty():
		t.error = "Token file holds no usable seat: %s" % t.path
	return t


## The seat entry whose token equals `token`, {} when none. Compares every entry without stopping early.
func find(token: String) -> Dictionary:
	var hit := {}
	for e in entries:
		if _same(e["token"] as String, token):
			hit = e
	return hit


## The absolute path for log lines (the file, not its content).
func global_path() -> String:
	return ProjectSettings.globalize_path(path) if path.begins_with("user://") else path


static func _same(a: String, b: String) -> bool:
	var x := a.to_utf8_buffer()
	var y := b.to_utf8_buffer()
	var diff := x.size() ^ y.size()
	for i in mini(x.size(), y.size()):
		diff |= int(x[i]) ^ int(y[i])
	return diff == 0


func _entry(row: Variant) -> Dictionary:
	if typeof(row) != TYPE_DICTIONARY:
		return {}
	var d := row as Dictionary
	var token: Variant = d.get("token")
	var seat: Variant = d.get("seat")
	if typeof(token) != TYPE_STRING or (token as String).length() < MIN_TOKEN:
		push_warning("seatport: a token shorter than %d characters was ignored." % MIN_TOKEN)
		return {}
	if typeof(seat) != TYPE_STRING or seat == "local" or not Seats._valid_id(seat as String):
		push_warning("seatport: an entry with a bad seat id was ignored.")
		return {}
	for e in entries:
		if e["seat"] == seat or e["token"] == token:
			push_warning("seatport: a duplicate seat or token was ignored.")
			return {}
	var kind := str(d.get("kind", "agent"))
	if kind != "agent" and kind != "bot":
		kind = "agent"
	var role := str(d.get("role", "pilot"))
	if not ROLES.has(role):
		role = "pilot"
	var nm := Observer.clean(str(d.get("name", seat)), 40)
	return {"token": token, "seat": seat, "kind": kind, "name": nm if nm != "" else seat, "role": role}


func _create_default() -> void:
	var tok := Crypto.new().generate_random_bytes(24).hex_encode()   # 48 hex chars; a secret, not a game roll (MP5 n/a)
	var row := {"token": tok, "seat": DEFAULT_SEAT, "kind": "agent", "name": "Claude", "role": "pilot"}
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		error = "Cannot write %s" % path
		return
	f.store_string(JSON.stringify({"seats": [row]}, "\t"))
	f.close()
	FileAccess.set_unix_permissions(path, FileAccess.UNIX_READ_OWNER | FileAccess.UNIX_WRITE_OWNER)
	entries.append(row)
	created = true
