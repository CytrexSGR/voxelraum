class_name Commands
extends Node
## The one entry point for state changes by seats (Main child "Commands", docs/plan-mp-stage1.md 3.3, rule MP2).
## `submit` checks the command, the seat, the argument schema, pause, gates, the rate limit, then the command's own
## validate and execute; it answers with a `CmdResult` and emits `executed`. Commands run synchronously inside `submit`,
## so they apply in host tick order. The host validates everything (MP3): a seat only proposes.

signal executed(seat_id: String, cmd: String, args: Dictionary, result: CmdResult, origin: String)

const ORIGINS: Array[String] = ["ui", "seat", "rule", "system"]
const LEVELS: Array[String] = ["L1", "meta", "query"]
## "ints" (added by 1.3b for build.place's ids/rots/paints, docs/decisions.md): a list of at most MAX_CELLS integers,
## `min`/`max` apply to every element.
## "dict" (added by 1.6 for set_rule, docs/decisions.md): a plain JSON object, at most MAX_DICT_JSON characters as JSON.
const ARG_TYPES: Array[String] = ["int", "float", "string", "bool", "vec3", "id", "station", "enum", "cells", "ints", "dict"]
const RECENT_MAX := 256
const MAX_CELLS := 4096
const UI_LIST_MAX := 262144
const MAX_STRING := 256
const MAX_STATION_ID := 64
const MAX_DICT_JSON := 2048

var main: Main

var _cmds: Dictionary = {}       # name -> {"spec": Dictionary, "validate": Callable, "execute": Callable}
var _gates: Array = []           # [gate_id, Callable, every_origin] in add order
var _buckets: Dictionary = {}    # seat id -> {"tokens": float, "t": float}
var _recent: Array[Dictionary] = []


static func of(m: Main) -> Commands:
	return m.mp_node("Commands") as Commands


func setup(m: Main) -> void:
	main = m
	var seats := Seats.of(m)
	if seats != null:
		seats.seat_removed.connect(func(id: String) -> void: _buckets.erase(id))
	CoreCommands.install(self, m)
	if ResourceLoader.exists("res://src/mp/ui_commands.gd"):
		(load("res://src/mp/ui_commands.gd") as GDScript).call("install", self, m)   # 1.3b: trade, missions, modes, build
	ItemCommands.install(self, m)
	ShipCommands.install(self, m)
	OutpostCommands.install(self, m)
	WorkCommands.install(self, m)
	ExchangeCommands.install(self, m)
	AdriftHull.install(self, m)
	WarlordCommands.install(self, m)
	CrewCommands.install(self, m)
	if ResourceLoader.exists("res://src/station/factory_commands.gd"):   # E5, next to 1.3b's line
		(load("res://src/station/factory_commands.gd") as GDScript).call("install", self, m)
	if ResourceLoader.exists("res://src/trade/port_commands.gd"):   # E4
		(load("res://src/trade/port_commands.gd") as GDScript).call("install", self, m)


## `spec` = {"level": "L1"|"meta"|"query", "summary": "<English, one line>", "args": {<arg>: {"type", "required", "values",
## "min", "max"}}, "rate": "intent"|"free"}. `validate(seat, args)` returns null (fine) or a failing CmdResult;
## `execute(seat, args)` returns a CmdResult (null counts as `internal`). Both may be left invalid (no validate).
func register(cmd: String, spec: Dictionary, validate: Callable, execute: Callable) -> void:
	var err := _spec_error(spec)
	if err != "" or cmd == "" or not execute.is_valid():
		push_error("Commands.register(%s): %s" % [cmd, err if err != "" else "needs a name and an execute callable"])
		return
	_cmds[cmd] = {"spec": spec.duplicate(true), "validate": validate, "execute": execute}


func has_command(cmd: String) -> bool:
	return _cmds.has(cmd)


## Gates run in add order: gate(seat, cmd, args, origin) -> CmdResult (null = pass). For origins "seat" and "rule"; with
## `every_origin` for "ui" too (the world's gate), so that only the game's own "system" calls pass it by. A gate may
## narrow `args` (the normalised copy that validate and execute get).
func add_gate(gate_id: String, gate: Callable, every_origin := false) -> void:
	for g: Array in _gates:
		if g[0] == gate_id:
			g[1] = gate
			g[2] = every_origin
			return
	_gates.append([gate_id, gate, every_origin])


func remove_gate(gate_id: String) -> void:
	for i in _gates.size():
		if (_gates[i] as Array)[0] == gate_id:
			_gates.remove_at(i)
			return


func catalog() -> Array[Dictionary]:
	var names: Array = _cmds.keys()
	names.sort()
	var out: Array[Dictionary] = []
	for n: String in names:
		var spec := (_cmds[n] as Dictionary)["spec"] as Dictionary
		out.append({"name": n, "level": spec["level"], "summary": spec["summary"],
			"args": (spec.get("args", {}) as Dictionary).duplicate(true)})
	return out


## The last `n` submits, oldest first: {"tick", "seat", "cmd", "args", "result"}.
func recent(n := 50) -> Array[Dictionary]:
	var from := maxi(_recent.size() - maxi(n, 0), 0)
	return _recent.slice(from)


func submit(seat_id: String, cmd: String, args: Dictionary, origin := "seat") -> CmdResult:
	var norm := args
	if not ORIGINS.has(origin):
		return _done(seat_id, cmd, norm, CmdResult.fail("bad_args", "Unknown origin."), origin)
	if not _cmds.has(cmd):
		return _done(seat_id, cmd, norm, CmdResult.fail("unknown_command", "Unknown command."), origin)
	var seats := Seats.of(main)
	var seat: PlayerSession = seats.get_seat(seat_id) if seats != null else null
	if seat == null:
		return _done(seat_id, cmd, norm, CmdResult.fail("no_seat", "No such seat."), origin)
	var entry := _cmds[cmd] as Dictionary
	var spec := entry["spec"] as Dictionary
	norm = {}
	var err := _normalise(spec.get("args", {}) as Dictionary, args, norm, _list_cap(origin))
	if err != "":
		return _done(seat_id, cmd, args, CmdResult.fail("bad_args", err), origin)
	var miss := _unresolved_id(spec.get("args", {}) as Dictionary, norm)
	if miss != "":
		return _done(seat_id, cmd, norm, CmdResult.fail("invalid_target", miss), origin)
	if origin != "ui" and get_tree().paused:
		return _done(seat_id, cmd, norm, CmdResult.fail("paused", "The game is paused; try again."), origin)
	var checked := origin == "seat" or origin == "rule"
	for g: Array in _gates:
		var gc := g[1] as Callable
		if origin == "system" or not (checked or g[2] as bool) or not gc.is_valid():
			continue
		var gr: Variant = gc.call(seat, cmd, norm, origin)
		var gres := gr as CmdResult
		if gres != null and not gres.ok:
			return _done(seat_id, cmd, norm, gres, origin)
	if checked and spec.get("rate", "free") == "intent" and not _take_token(seat_id):
		return _done(seat_id, cmd, norm, CmdResult.fail("rate_limited", "Too many orders; slow down."), origin)
	var validate := entry["validate"] as Callable
	if validate.is_valid():
		var vr: Variant = validate.call(seat, norm)
		var vres := vr as CmdResult
		if vres != null and not vres.ok:
			return _done(seat_id, cmd, norm, vres, origin)
	var execute := entry["execute"] as Callable
	var er: Variant = execute.call(seat, norm) if execute.is_valid() else null
	var res := er as CmdResult
	if res == null:
		res = CmdResult.fail("internal", "The command failed inside the game.")
	return _done(seat_id, cmd, norm, res, origin)


func _done(seat_id: String, cmd: String, args: Dictionary, res: CmdResult, origin: String) -> CmdResult:
	res.host_tick = main.host_tick()
	_recent.append({"tick": res.host_tick, "seat": seat_id, "cmd": cmd, "args": _brief(args), "result": res.to_dict()})
	if _recent.size() > RECENT_MAX:
		_recent.pop_front()
	executed.emit(seat_id, cmd, args, res, origin)
	return res


## Copy of `args` for the log: long arrays (cells) become a size note, so 256 entries stay small.
static func _brief(args: Dictionary) -> Dictionary:
	var out := {}
	for k: Variant in args:
		var v: Variant = args[k]
		if v is Array and (v as Array).size() > 16:
			out[k] = "<%d entries>" % (v as Array).size()
		elif v is String and (v as String).length() > 64:
			out[k] = (v as String).substr(0, 64) + "..."
		else:
			out[k] = v
	return out


## Token bucket per seat in game time (`state.world_time`): `mp_intents_per_s` refill, `mp_intent_burst` capacity.
func _take_token(seat_id: String) -> bool:
	var t := Tuning.g()
	var now := main.state.world_time
	var burst := float(t.mp_intent_burst)
	var b: Dictionary = _buckets.get(seat_id, {"tokens": burst, "t": now})
	var tokens := minf(burst, (b["tokens"] as float) + maxf(now - (b["t"] as float), 0.0) * t.mp_intents_per_s)
	var ok := tokens >= 1.0 - 1.0e-6   # float noise of `world_time` differences must not cost a token
	if ok:
		tokens = maxf(tokens - 1.0, 0.0)
	_buckets[seat_id] = {"tokens": tokens, "t": now}
	return ok


# --- schema ----------------------------------------------------------------------------

static func _spec_error(spec: Dictionary) -> String:
	if not LEVELS.has(spec.get("level", "")) or not spec.get("summary", "") is String or spec.get("summary", "") == "":
		return "spec needs a level (L1|meta|query) and a summary"
	if not ["free", "intent"].has(spec.get("rate", "free")):
		return "rate must be free or intent"
	var a: Variant = spec.get("args", {})
	if not a is Dictionary:
		return "args must be a dictionary"
	for k: Variant in (a as Dictionary):
		var d: Variant = (a as Dictionary)[k]
		if not k is String or not d is Dictionary or not ARG_TYPES.has((d as Dictionary).get("type", "")):
			return "bad arg spec for %s" % str(k)
		if (d as Dictionary)["type"] == "enum" and not (d as Dictionary).get("values", null) is Array:
			return "enum arg %s needs values" % str(k)
	return ""


## Checks `args` against `spec_args`; writes the cleaned copy (integral floats as int, ints as float, vec3 and cells
## as plain arrays) to `out`. Returns "" when fine, else the English reason.
static func _normalise(spec_args: Dictionary, args: Dictionary, out: Dictionary, cap := MAX_CELLS) -> String:
	for k: Variant in args:
		if typeof(k) != TYPE_STRING:
			return "Argument names must be strings."
		if not spec_args.has(k):
			return "Unknown argument '%s'." % (k as String).left(40)
	for key: String in spec_args:
		var a := spec_args[key] as Dictionary
		if not args.has(key):
			if a.get("required", false) as bool:
				return "Missing argument '%s'." % key
			continue
		var v: Variant = args[key]
		var res := _norm_value(a, v, cap)
		if res[0] != "":
			return "Argument '%s': %s" % [key, res[0]]
		out[key] = res[1]
	return ""


## [error, cleaned value].
static func _norm_value(a: Dictionary, v: Variant, cap := MAX_CELLS) -> Array:
	var t := a["type"] as String
	var lo: Variant = a.get("min", null)
	var hi: Variant = a.get("max", null)
	match t:
		"int", "id":
			var i: Variant = _as_int(v)
			if i == null:
				return ["must be an integer.", null]
			var n := i as int
			if t == "id" and (n < 1 or n > NetIds.MAX_ID):
				return ["must be an id from 1 to %d." % NetIds.MAX_ID, null]
			return [_range_error(float(n), lo, hi), n]
		"float":
			if (typeof(v) != TYPE_INT and typeof(v) != TYPE_FLOAT) or not is_finite(_f(v)):
				return ["must be a finite number.", null]
			return [_range_error(_f(v), lo, hi), _f(v)]
		"string":
			if typeof(v) != TYPE_STRING:
				return ["must be a string.", null]
			var s := v as String
			if s.length() > MAX_STRING:
				return ["is longer than %d characters." % MAX_STRING, null]
			return [_range_error(float(s.length()), lo, hi), s]
		"bool":
			if typeof(v) != TYPE_BOOL:
				return ["must be true or false.", null]
			return ["", v]
		"enum":
			if (typeof(v) != TYPE_STRING and typeof(v) != TYPE_INT) or not (a["values"] as Array).has(v):
				return ["must be one of %s." % str(a["values"]), null]
			return ["", v]
		"station":
			if typeof(v) != TYPE_STRING:
				return ["must be a station id string.", null]
			var sid := v as String
			if sid.length() < 1 or sid.length() > MAX_STATION_ID:
				return ["must be 1 to %d characters." % MAX_STATION_ID, null]
			for i in sid.length():
				var c := sid.unicode_at(i)
				if c < 33 or c > 126:
					return ["has characters a station id cannot have.", null]
			return ["", sid]
		"vec3":
			var comps: Array = []
			if v is Vector3:
				comps = [(v as Vector3).x, (v as Vector3).y, (v as Vector3).z]
			elif v is Array and (v as Array).size() == 3:
				comps = v as Array
			else:
				return ["must be [x, y, z].", null]
			var clean: Array = []
			for c: Variant in comps:
				if (typeof(c) != TYPE_INT and typeof(c) != TYPE_FLOAT) or not is_finite(_f(c)):
					return ["must be three finite numbers.", null]
				var re := _range_error(_f(c), lo, hi)
				if re != "":
					return [re, null]
				clean.append(_f(c))
			return ["", clean]
		"ints":
			if not v is Array:
				return ["must be a list of integers.", null]
			var ia := v as Array
			if ia.size() > cap:
				return ["has more than %d entries." % cap, null]
			var ints: Array = []
			for e: Variant in ia:
				var ei: Variant = _as_int(e)
				if ei == null:
					return ["entries must be integers.", null]
				var er := _range_error(float(ei as int), lo, hi)
				if er != "":
					return [er, null]
				ints.append(ei as int)
			return ["", ints]
		"dict":
			if not v is Dictionary:
				return ["must be an object.", null]
			var js := JSON.stringify(v)
			if js.length() > MAX_DICT_JSON:
				return ["is longer than %d characters." % MAX_DICT_JSON, null]
			var back: Variant = JSON.parse_string(js)
			if not back is Dictionary:
				return ["must be a plain JSON object.", null]
			return ["", back]
		"cells":
			if not v is Array:
				return ["must be a list of [x, y, z] cells.", null]
			var arr := v as Array
			if arr.size() > cap:
				return ["has more than %d cells." % cap, null]
			var cells: Array = []
			for cell: Variant in arr:
				if not cell is Array or (cell as Array).size() != 3:
					return ["cells must be [x, y, z].", null]
				var one: Array = []
				for c: Variant in (cell as Array):
					var ci: Variant = _as_int(c)
					if ci == null:
						return ["cell coordinates must be integers.", null]
					one.append(ci as int)
				cells.append(one)
			return ["", cells]
	return ["has an unknown type.", null]


## Longest `cells`/`ints` list: MAX_CELLS from seats and rules (untrusted); the local UI and the system send whole
## build-mode boxes (up to BuildMode.BOX_WALK_MAX, whose own limits then apply), so a menu action never fails on the
## schema (1.3b).
static func _list_cap(origin: String) -> int:
	return UI_LIST_MAX if origin == "ui" or origin == "system" else MAX_CELLS


static func _f(v: Variant) -> float:
	var f: float = v
	return f


## An int, or an integral finite float as int, else null.
static func _as_int(v: Variant) -> Variant:
	if typeof(v) == TYPE_INT:
		return v
	if typeof(v) == TYPE_FLOAT:
		var f := v as float
		if is_finite(f) and f == floorf(f) and absf(f) < 9.0e15:
			return int(f)
	return null


static func _range_error(x: float, lo: Variant, hi: Variant) -> String:
	if lo != null and x < _f(lo):
		return "must be at least %s." % str(lo)
	if hi != null and x > _f(hi):
		return "must be at most %s." % str(hi)
	return ""


## "" when every `id` argument resolves to a live body, else the reason.
func _unresolved_id(spec_args: Dictionary, norm: Dictionary) -> String:
	var ids := NetIds.of(main)
	for key: String in norm:
		if (spec_args[key] as Dictionary)["type"] == "id":
			if ids == null or ids.body(norm[key] as int) == null:
				return "Argument '%s': no such body (ids change after a jump and with every duel round: take the newest)." % key
	return ""
