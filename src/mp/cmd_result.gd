class_name CmdResult
extends RefCounted
## The answer of `Commands.submit` (docs/plan-mp-stage1.md, 3.3). `to_dict()` is the JSON shape agents see.

const ERR_CODES: Array[String] = ["unknown_command", "bad_args", "no_seat", "no_ship", "not_allowed", "not_in_range",
	"not_docked", "invalid_target", "refused", "busy", "rate_limited", "parked", "paused", "internal"]

var ok := false
## "ok" or one of ERR_CODES. "refused" = the game said no; `reason` carries the game's own text.
var code := "internal"
## English, one sentence, shown to humans and agents.
var reason := ""
## `Main` host tick when executed.
var host_tick := 0
## Command-specific payload, JSON-safe: numbers, strings, bools, arrays, dictionaries.
var data: Dictionary = {}
## Estimated seconds until done (intents), -1 unknown.
var est_s := -1.0


static func success(payload := {}, estimate_s := -1.0) -> CmdResult:
	var r := CmdResult.new()
	r.ok = true
	r.code = "ok"
	r.data = payload
	r.est_s = estimate_s
	return r


static func fail(err_code: String, why: String) -> CmdResult:
	var r := CmdResult.new()
	r.code = err_code
	r.reason = why
	return r


func to_dict() -> Dictionary:
	return {"ok": ok, "code": code, "reason": reason, "tick": host_tick, "data": data, "est_s": est_s}
