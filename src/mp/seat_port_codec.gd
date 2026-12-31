class_name SeatPortCodec
extends RefCounted
## Seat port protocol v1, the pure part (docs/plan-mp-stage1.md 3.6): a text frame becomes {"ok": true, "op", "id",
## "fields"} or {"ok": false, "code", "reason", "id"}; replies are encoded here. No scene tree, no game state: every
## byte from outside passes `parse` before anything else looks at it (fuzz-tested, tests/test_mp_seatport_fuzz.gd).

const PROTO := 1
const MAX_FRAME_BYTES := 65536
const MAX_DEPTH := 8
const MAX_ARRAY := 4096
const MAX_STRING := 4096
const MAX_SAY := 500
const MAX_WAIT_S := 120.0
const MAX_SUB_HZ := 5.0
const MAX_NAME := 64
const MAX_STATION := 64
const MAX_EVENT_KINDS := 64
const OPS: Array[String] = ["hello", "observe", "observe_dense", "command", "wait_for", "map", "catalog", "missions",
	"market", "say", "subscribe", "budget", "ping", "bye", "econ_station", "econ_base", "econ_prices",
	"econ_best_runs"]
const BUDGET_STATES: Array[String] = ["ok", "warn", "exhausted"]
const BUDGET_WINDOWS: Array[String] = ["hour", "session"]


## Parses one frame. `byte_len` is the size on the wire (a text frame is checked before it is decoded).
static func parse(text: String, byte_len := -1) -> Dictionary:
	var n := byte_len if byte_len >= 0 else text.to_utf8_buffer().size()
	if n > MAX_FRAME_BYTES:
		return _err("too_big", "Frame is larger than %d bytes." % MAX_FRAME_BYTES)
	var json := JSON.new()
	if json.parse(text) != OK:
		return _err("bad_frame", "Not valid JSON.")
	var root: Variant = json.data
	if typeof(root) != TYPE_DICTIONARY:
		return _err("bad_frame", "The frame must be a JSON object.")
	var shape := _shape_error(root, 1)
	if shape != "":
		return _err("bad_frame", shape)
	var d := root as Dictionary
	var id := 0
	if d.has("id"):
		var idv: Variant = _as_int(d["id"])
		if idv == null or (idv as int) < 0 or (idv as int) > 2147483647:
			return _err("bad_frame", "id must be a non-negative integer.")
		id = idv as int
	if typeof(d.get("op")) != TYPE_STRING:
		return _err("bad_frame", "op must be a string.", id)
	var op := d["op"] as String
	if not OPS.has(op):
		return _err("bad_op", "Unknown op.", id)
	var fields := {}
	var why := _fields(op, d, fields)
	if why != "":
		return _err("bad_frame", why, id)
	return {"ok": true, "op": op, "id": id, "fields": fields}


## {"type": type, "id": id (omitted when < 0), ...fields}; `type` and `id` of the fields never win.
static func encode(type: String, id: int, fields := {}) -> String:
	var out := {}
	for k: Variant in fields:
		out[k] = fields[k]
	out["type"] = type
	if id >= 0:
		out["id"] = id
	return JSON.stringify(out)


static func encode_error(id: int, code: String, reason: String) -> String:
	return encode("error", id, {"code": code, "reason": reason})


## True when `text` is a reply this codec could have produced (the fuzz test uses it): an object with a string type.
static func is_valid_reply(text: String) -> bool:
	var v: Variant = JSON.parse_string(text)
	if typeof(v) != TYPE_DICTIONARY:
		return false
	var d := v as Dictionary
	if typeof(d.get("type")) != TYPE_STRING:
		return false
	if d["type"] == "error":
		return typeof(d.get("code")) == TYPE_STRING and typeof(d.get("reason")) == TYPE_STRING
	return true


static func _err(code: String, reason: String, id := -1) -> Dictionary:
	return {"ok": false, "code": code, "reason": reason, "id": id}


## Depth, array size and string length of the whole tree; "" = fine.
static func _shape_error(v: Variant, depth: int) -> String:
	match typeof(v):
		TYPE_STRING:
			if (v as String).length() > MAX_STRING:
				return "A string is longer than %d characters." % MAX_STRING
		TYPE_FLOAT:
			if not is_finite(v as float):
				return "Numbers must be finite."
		TYPE_ARRAY:
			if depth > MAX_DEPTH:
				return "Nesting deeper than %d levels." % MAX_DEPTH
			var a := v as Array
			if a.size() > MAX_ARRAY:
				return "An array has more than %d entries." % MAX_ARRAY
			for e: Variant in a:
				var r := _shape_error(e, depth + 1)
				if r != "":
					return r
		TYPE_DICTIONARY:
			if depth > MAX_DEPTH:
				return "Nesting deeper than %d levels." % MAX_DEPTH
			var d := v as Dictionary
			if d.size() > MAX_ARRAY:
				return "An object has more than %d keys." % MAX_ARRAY
			for k: Variant in d:
				if typeof(k) != TYPE_STRING or (k as String).length() > MAX_STRING:
					return "Bad object key."
				var r := _shape_error(d[k], depth + 1)
				if r != "":
					return r
	return ""


## An int from a JSON number that has no fraction (JSON numbers arrive as floats); null otherwise.
static func _as_int(v: Variant) -> Variant:
	if typeof(v) == TYPE_INT:
		return v
	if typeof(v) == TYPE_FLOAT:
		var f := v as float
		if is_finite(f) and absf(f) < 9.0e15 and f == floorf(f):
			return int(f)
	return null


static func _num(v: Variant) -> Variant:
	if typeof(v) == TYPE_INT:
		return float(v as int)
	if typeof(v) == TYPE_FLOAT:
		return v
	return null


## Checks the fields of `op` and copies the normalised ones into `out`; "" = fine, else the reason.
static func _fields(op: String, d: Dictionary, out: Dictionary) -> String:
	match op:
		"hello":
			if _as_int(d.get("v")) != PROTO:
				return "hello needs v: 1."
			if typeof(d.get("token")) != TYPE_STRING or (d["token"] as String).is_empty():
				return "hello needs a token string."
			out["token"] = d["token"]
			var cl: Variant = d.get("client", "")
			if typeof(cl) != TYPE_STRING:
				return "client must be a string."
			out["client"] = (cl as String).substr(0, MAX_NAME)
		"command":
			if typeof(d.get("name")) != TYPE_STRING or (d["name"] as String).is_empty() \
					or (d["name"] as String).length() > MAX_NAME:
				return "command needs a name string."
			out["name"] = d["name"]
			var args: Variant = d.get("args", {})
			if typeof(args) != TYPE_DICTIONARY:
				return "args must be an object."
			out["args"] = args
		"wait_for":
			var kinds: Variant = d.get("events", [])
			if typeof(kinds) != TYPE_ARRAY or (kinds as Array).size() > MAX_EVENT_KINDS:
				return "events must be a list of event kinds."
			var ks: Array[String] = []
			for k: Variant in kinds as Array:
				if typeof(k) != TYPE_STRING or (k as String).length() > MAX_NAME:
					return "events must be a list of event kinds."
				ks.append(k as String)
			out["events"] = ks
			var secs: Variant = _num(d.get("seconds", 10.0))
			if secs == null:
				return "seconds must be a number."
			out["seconds"] = clampf(secs as float, 0.0, MAX_WAIT_S)
			var since: Variant = _as_int(d.get("since_seq", 0))
			if since == null:
				return "since_seq must be an integer."
			out["since_seq"] = maxi(since as int, 0)
		"market":
			if typeof(d.get("station")) != TYPE_STRING or (d["station"] as String).is_empty() \
					or (d["station"] as String).length() > MAX_STATION:
				return "market needs a station id."
			out["station"] = d["station"]
		"econ_station", "econ_base":
			var key := "station" if op == "econ_station" else "base"
			if typeof(d.get(key)) != TYPE_STRING or (d[key] as String).is_empty() or (d[key] as String).length() > MAX_STATION:
				return "%s needs a %s id." % [op, key]
			out[key] = d[key]
		"econ_prices":
			if typeof(d.get("item")) != TYPE_STRING or (d["item"] as String).is_empty() or (d["item"] as String).length() > MAX_NAME:
				return "econ_prices needs an item."
			out["item"] = d["item"]
		"say":
			if typeof(d.get("text")) != TYPE_STRING or (d["text"] as String).length() > MAX_SAY:
				return "say needs a text of at most %d characters." % MAX_SAY
			out["text"] = d["text"]
			var loud: Variant = d.get("loud", false)
			if typeof(loud) != TYPE_BOOL:
				return "loud must be a boolean."
			out["loud"] = loud
		"subscribe":
			var hz: Variant = _num(d.get("hz"))
			if hz == null:
				return "subscribe needs hz."
			out["hz"] = clampf(hz as float, 0.0, MAX_SUB_HZ)
		"budget":
			if typeof(d.get("state")) != TYPE_STRING or not BUDGET_STATES.has(d["state"] as String):
				return "budget state must be ok, warn or exhausted."
			out["state"] = d["state"]
			var used: Variant = _as_int(d.get("used", 0))
			var limit: Variant = _as_int(d.get("limit", 0))
			if used == null or limit == null:
				return "used and limit must be integers."
			out["used"] = used
			out["limit"] = limit
			var w: Variant = d.get("window", "session")
			if typeof(w) != TYPE_STRING or not BUDGET_WINDOWS.has(w as String):
				return "window must be hour or session."
			out["window"] = w
	return ""
