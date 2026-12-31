class_name ReflexRules
extends RefCounted
## Reflex rules of a seat (docs/plan-mp-stage1.md 3.4/1.6): `set_rule {rule}`, `clear_rule {id}`, at most 8 per seat in
## `seat.rules` (frozen JSON). Every EVAL_EVERY physics ticks the conditions are read from `Observer.observe(seat)`
## (no other source). A condition that turns true starts the reaction time (`reaction_s` of the seat's aim profile, in
## ticks); when it has run out and the condition still held at the last reading, the action is submitted with origin
## "rule" (so it counts against the intent rate limit) and the observer gets `rule_fired {rule, cmd, ok, code}`. A rule
## fires once per episode: it re-arms when its condition has been false. A `once` rule is removed after firing.

const MAX_RULES := 8
const EVAL_EVERY := 6
const ID_MAX := 24
const WHEN_KEYS: Array[String] = ["shield_below", "hull_below", "hostile_within_m", "cargo_full", "under_fire"]
## Added to every refusal: a local model guessed at the shape ten times in a row and was parked for it (2026-12-24).
const SHAPE := " Shape: {\"id\": \"flee\", \"when\": {\"hull_below\": 0.4}, \"do\": {\"cmd\": \"flee\", \"args\": {}}}; one of shield_below, hull_below, hostile_within_m, cargo_full, under_fire in when."
const DO_EXTRA: Array[String] = ["fire_policy", "cancel_intent"]

var main: Main
var _ap: Autopilots
var _run: Dictionary = {}    # seat id -> {rule id -> {"pending": tick or -1, "latched": bool, "cond": bool}}
var _ticks := 0


func setup(m: Main, ap: Autopilots) -> void:
	main = m
	_ap = ap


func install(cmds: Commands) -> void:
	cmds.register("set_rule", {"level": "meta", "summary": "Set a reflex rule (at most 8): when a condition on the observation turns true, an order is given after your reaction time. rule = {id, when: {hull_below|shield_below: 0..1 or hostile_within_m: metres or under_fire|cargo_full: true}, do: {cmd, args}}.",
		"args": {"rule": {"type": "dict", "required": true}}}, Callable(), _x_set)
	cmds.register("clear_rule", {"level": "meta", "summary": "Clear a reflex rule by id ('*' clears all).",
		"args": {"id": {"type": "string", "required": true, "min": 1, "max": ID_MAX}}}, Callable(), _x_clear)


func forget(seat_id: String) -> void:
	_run.erase(seat_id)


# --- commands ---------------------------------------------------------------------------

func _x_set(seat: PlayerSession, args: Dictionary) -> CmdResult:
	var rule := args["rule"] as Dictionary
	var why := rule_error(rule)
	if why != "":
		return CmdResult.fail("bad_args", why + SHAPE)
	var id := rule["id"] as String
	var clean := {"id": id, "when": (rule["when"] as Dictionary).duplicate(true), "do": (rule["do"] as Dictionary).duplicate(true),
		"once": rule.get("once", false) as bool}
	if not (clean["do"] as Dictionary).has("args"):
		(clean["do"] as Dictionary)["args"] = {}
	for i in seat.rules.size():
		if (seat.rules[i]["id"] as String) == id:
			seat.rules[i] = clean
			_reset(seat.id, id)
			return CmdResult.success({"rules": seat.rules.size()})
	if seat.rules.size() >= MAX_RULES:
		return CmdResult.fail("refused", "At most %d rules per seat; clear one first." % MAX_RULES)
	seat.rules.append(clean)
	_reset(seat.id, id)
	return CmdResult.success({"rules": seat.rules.size()})


func _x_clear(seat: PlayerSession, args: Dictionary) -> CmdResult:
	var id := args["id"] as String
	var n := seat.rules.size()
	if id == "*":
		seat.rules.clear()
		_run.erase(seat.id)
	else:
		for i in seat.rules.size():
			if (seat.rules[i]["id"] as String) == id:
				seat.rules.remove_at(i)
				_reset(seat.id, id)
				break
	return CmdResult.success({"removed": n - seat.rules.size(), "rules": seat.rules.size()})


## "" when `rule` has the frozen shape, else the English reason.
func rule_error(rule: Dictionary) -> String:
	var id: Variant = rule.get("id", null)
	if not id is String or (id as String).length() < 1 or (id as String).length() > ID_MAX:
		return "A rule needs an id of 1 to %d characters." % ID_MAX
	for k: Variant in rule:
		if not ["id", "when", "do", "once"].has(k):
			return "Unknown rule field '%s'." % str(k).left(30)
	if rule.has("once") and not rule["once"] is bool:
		return "'once' must be true or false."
	var when: Variant = rule.get("when", null)
	if not when is Dictionary or (when as Dictionary).size() != 1:
		return "'when' needs exactly one condition."
	var key := str((when as Dictionary).keys()[0])
	if not WHEN_KEYS.has(key):
		return "Unknown condition. Use one of %s." % str(WHEN_KEYS)
	var v: Variant = (when as Dictionary)[key]
	match key:
		"shield_below", "hull_below":
			if (typeof(v) != TYPE_FLOAT and typeof(v) != TYPE_INT) or _num(v) < 0.0 or _num(v) > 1.0:
				return "%s must be a number from 0 to 1." % key
		"hostile_within_m":
			if (typeof(v) != TYPE_FLOAT and typeof(v) != TYPE_INT) or _num(v) <= 0.0 or _num(v) > 50000.0:
				return "hostile_within_m must be a distance in metres above 0."
		_:
			if v != true:
				return "%s must be true." % key
	var act: Variant = rule.get("do", null)
	if not act is Dictionary or not (act as Dictionary).get("cmd", null) is String:
		return "'do' needs a cmd."
	var cmd := (act as Dictionary)["cmd"] as String
	if not _ap.has_intent(cmd) and not DO_EXTRA.has(cmd):
		return "A rule can start an intent, fire_policy or cancel_intent, not '%s'." % cmd.left(30)
	var a: Variant = (act as Dictionary).get("args", {})
	if not a is Dictionary:
		return "'do.args' must be an object."
	return ""


func _reset(seat_id: String, rule_id: String) -> void:
	var per := _run.get(seat_id, {}) as Dictionary
	per.erase(rule_id)


# --- evaluation -------------------------------------------------------------------------

## Called once per physics tick by Autopilots, after the intents.
func tick() -> void:
	_ticks += 1
	var sd := Seats.of(main)
	var obs_node := Observer.of(main)
	if sd == null or obs_node == null:
		return
	var due := _ticks % EVAL_EVERY == 0
	for seat in sd.all():
		if seat.rules.is_empty() or seat.ship == null or not is_instance_valid(seat.ship) or not seat.ship.alive:
			continue
		var per := _run.get(seat.id, {}) as Dictionary
		_run[seat.id] = per
		var obs: Dictionary = {}
		if due:
			obs = obs_node.observe(seat.id)
		for rule: Dictionary in seat.rules.duplicate():
			_step(seat, rule, per, obs, due)


func _step(seat: PlayerSession, rule: Dictionary, per: Dictionary, obs: Dictionary, due: bool) -> void:
	var id := rule["id"] as String
	var st := per.get(id, {"pending": -1, "latched": false, "cond": false}) as Dictionary
	per[id] = st
	var now := main.host_tick()
	if due:
		var cond := holds(rule["when"] as Dictionary, obs)
		st["cond"] = cond
		if not cond:
			st["pending"] = -1
			st["latched"] = false
		elif not (st["latched"] as bool) and (st["pending"] as int) < 0:
			st["pending"] = now
	var p := st["pending"] as int
	if p < 0 or not (st["cond"] as bool):
		return
	var delay := _ap.ctx_of(seat).aim.reaction_ticks()
	if now - p < delay:
		return
	st["pending"] = -1
	st["latched"] = true
	_fire(seat, rule)


func _fire(seat: PlayerSession, rule: Dictionary) -> void:
	var act := rule["do"] as Dictionary
	var cmd := act["cmd"] as String
	var cmds := Commands.of(main)
	var res := cmds.submit(seat.id, cmd, (act.get("args", {}) as Dictionary).duplicate(true), "rule")
	var ob := Observer.of(main)
	if ob != null:
		ob.push_event(seat.id, "rule_fired", {"rule": rule["id"], "cmd": cmd, "ok": res.ok, "code": res.code})
	if rule.get("once", false) as bool:
		for i in seat.rules.size():
			if (seat.rules[i]["id"] as String) == (rule["id"] as String):
				seat.rules.remove_at(i)
				break
		_reset(seat.id, rule["id"] as String)


## True when `when` (one condition) holds in the observation `obs` (3.5).
static func holds(when: Dictionary, obs: Dictionary) -> bool:
	var selfd: Variant = obs.get("self", null)
	if not selfd is Dictionary:
		return false
	var sd := selfd as Dictionary
	var key := str(when.keys()[0])
	var v: Variant = when[key]
	match key:
		"shield_below":
			return (sd["shield_state"] as String) != "none" and (sd["shield"] as float) < _num(v)
		"hull_below":
			return (sd["hull"] as float) < _num(v)
		"hostile_within_m":
			for c: Variant in (obs.get("contacts", []) as Array):
				var row := c as Dictionary
				if (row["hostile"] as bool) and (row["dist"] as float) <= _num(v) and ["ship", "station"].has(row["kind"]):
					return true
			return false
		"cargo_full":
			return (obs.get("alerts", []) as Array).has("cargo_full")
		"under_fire":
			return (obs.get("alerts", []) as Array).has("under_fire")
	return false


static func _num(v: Variant) -> float:
	var f: float = v
	return f
