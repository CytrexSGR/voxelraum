class_name Intent
extends RefCounted
## One standing order of a seat (docs/plan-mp-stage1.md, 3.4): what it is, how far it got, how it ended. Plain data;
## `Autopilots` owns it and the executor of its name writes `state`, `phase`, `progress`, `goal_dist_m` and
## `on_station`. `to_dict()` is the JSON shape agents and the inspector read.

enum State { ACTIVE, DONE, FAILED, CANCELLED }
const STATE_NAMES: Array[String] = ["active", "done", "failed", "cancelled"]

## Per Autopilots, increasing.
var id := 0
## The command name that started it.
var name := ""
var args: Dictionary = {}
var seat_id := ""
var state: int = State.ACTIVE
## Executor-specific English word ("approach", "mining", "docking", ...).
var phase := ""
## Why it failed or was cancelled.
var reason := ""
var started_tick := 0
## 0..1, or -1 when the intent has no measure.
var progress := -1.0
## Distance to the intent's goal, -1 when none (the watchdog, 1.13, reads it).
var goal_dist_m := -1.0
## True for orders that never finish by themselves (follow, hold, attack).
var standing := false
## Standing intents: true while the order is being kept (follow inside its band, hold below 2 m/s, ...); the executor
## writes it every tick and the watchdog counts it as progress.
var on_station := false
## Executor-private memory (target ids, start distance, flags). Never serialised.
var scratch: Dictionary = {}


func is_active() -> bool:
	return state == State.ACTIVE


func to_dict() -> Dictionary:
	return {"id": id, "name": name, "args": _json_safe(args) as Dictionary, "state": STATE_NAMES[state], "phase": phase,
		"reason": reason, "started_tick": started_tick, "progress": snappedf(progress, 0.001),
		"goal_dist_m": snappedf(goal_dist_m, 0.1), "standing": standing, "on_station": on_station}


## Vector3 becomes [x, y, z]; containers are copied; the rest passes (the dictionary must survive JSON).
static func _json_safe(v: Variant) -> Variant:
	if v is Vector3:
		var p := v as Vector3
		return [p.x, p.y, p.z]
	if v is Dictionary:
		var out := {}
		var d := v as Dictionary
		for k: Variant in d:
			out[k] = _json_safe(d[k])
		return out
	if v is Array:
		var arr: Array = []
		for e: Variant in (v as Array):
			arr.append(_json_safe(e))
		return arr
	return v
