class_name LabKnobs
extends RefCounted
## Knob overrides of the economy lab (docs/plan-sandbox.md, Decision A). `data/lab/knobs.json` is the single gate: a key that is
## not in it (the coupling knobs, `econ_enabled`, the non-economy members of the Tuning group) is an error, never a no-op.
## Stateless (MP8): no static var; the schema is parsed on every call. Nothing here saves anything; overrides live in the process
## until `restore`.
## over = {"tuning": {key: value}, "faction_roles": {faction id: [role tokens]}}.

const PATH := "res://data/lab/knobs.json"
## Role tokens of `data/world/econ/roles.json` / `FactionDef.econ_roles`.
const ROLE_TOKENS: Array[String] = ["alloy", "electronics", "munitions", "salvage", "yard_x2", "gallery_supplies", "gallery_electronics"]
const FORBIDDEN := {
	"econ_enabled": "the lab forces it on in its own world",
	"econ_income_weight": "income coupling is not a lab knob",
	"econ_pi_ref": "income coupling is not a lab knob",
	"econ_loot_income": "income coupling is not a lab knob",
}
const SECTIONS: Array[String] = ["tuning", "faction_roles"]


## The parsed `knobs.json` ({} when unreadable).
static func schema() -> Dictionary:
	var txt := FileAccess.get_file_as_string(PATH)
	var d: Variant = JSON.parse_string(txt)
	return d as Dictionary if d is Dictionary else {}


static func _knobs() -> Dictionary:
	return schema().get("knobs", {}) as Dictionary


## Where a knob takes effect: "live", "build", "cache" or "world"; "" when it is not a lab knob.
static func applies_of(key: String) -> String:
	if key == "faction_roles":
		return (schema().get("faction_roles", {}) as Dictionary).get("applies", "world") as String
	var k := _knobs().get(key, {}) as Dictionary
	return k.get("applies", "") as String


## Errors of `over` as strings; empty = valid.
static func validate(over: Dictionary) -> PackedStringArray:
	var errs := PackedStringArray()
	for key: Variant in over:
		if not SECTIONS.has(str(key)):
			errs.append("unknown section '%s' (tuning, faction_roles)" % str(key))
	var knobs := _knobs()
	if knobs.is_empty():
		errs.append("knob schema %s is missing or empty" % PATH)
		return errs
	var tun: Variant = over.get("tuning", {})
	if not tun is Dictionary:
		errs.append("tuning must be an object")
	else:
		var tu := Tuning.g()
		for key: Variant in tun as Dictionary:
			var k := str(key)
			var v: Variant = (tun as Dictionary)[key]
			if FORBIDDEN.has(k):
				errs.append("knob '%s' is not allowed: %s" % [k, FORBIDDEN[k]])
				continue
			if not knobs.has(k):
				errs.append("unknown knob '%s'" % k)
				continue
			var cur: Variant = tu.get(k)
			if cur == null:
				errs.append("knob '%s' is in the schema but not on Tuning" % k)
				continue
			errs.append_array(_check_value(k, v, knobs[k] as Dictionary, typeof(cur)))
	var roles: Variant = over.get("faction_roles", {})
	if not roles is Dictionary:
		errs.append("faction_roles must be an object")
	else:
		for fid: Variant in roles as Dictionary:
			var f := str(fid)
			var def := Factions.get_def(f)
			if def == null or def.hostile:
				errs.append("faction_roles: unknown or non-territorial faction '%s'" % f)
				continue
			var list: Variant = (roles as Dictionary)[fid]
			if not list is Array and not list is PackedStringArray:
				errs.append("faction_roles.%s must be a list of role tokens" % f)
				continue
			var seen := {}
			for tok: Variant in _as_list(list):
				var t := str(tok)
				if not tok is String or not ROLE_TOKENS.has(t):
					errs.append("faction_roles.%s: unknown role '%s'" % [f, t])
				elif seen.has(t):
					errs.append("faction_roles.%s: role '%s' twice" % [f, t])
				seen[t] = true
	return errs


static func _check_value(key: String, v: Variant, spec: Dictionary, prop_type: int) -> PackedStringArray:
	var errs := PackedStringArray()
	if (spec.get("type", "") as String) == "bool":
		if not v is bool:
			errs.append("knob '%s' wants true or false" % key)
		return errs
	if not (v is float or v is int):
		errs.append("knob '%s' wants a number, got %s" % [key, type_string(typeof(v))])
		return errs
	var x := _num(v)
	if is_nan(x) or is_inf(x):
		errs.append("knob '%s' is not a finite number" % key)
		return errs
	if prop_type == TYPE_INT and x != floorf(x):
		errs.append("knob '%s' is a whole number, got %s" % [key, str(v)])
		return errs
	if spec.has("choices"):
		var ok := false
		for c: Variant in spec["choices"] as Array:
			ok = ok or _num(c) == x
		if not ok:
			errs.append("knob '%s': %s is not one of %s" % [key, str(v), str(spec["choices"])])
		return errs
	var lo := spec.get("min", -INF) as float
	var hi := spec.get("max", INF) as float
	if x < lo or x > hi:
		errs.append("knob '%s': %s is outside %s..%s" % [key, str(v), str(lo), str(hi)])
	return errs


## Every schema knob as it stands now, plus the faction roles of every territorial faction.
static func resolved() -> Dictionary:
	var tu := Tuning.g()
	var t := {}
	for key: String in _knobs():
		t[key] = tu.get(key)
	var roles := {}
	for d in Factions.all():
		if not d.hostile:
			roles[d.id] = Array(d.econ_roles)
	return {"tuning": t, "faction_roles": roles}


## Sets the overrides on `Tuning.g()` and on the faction defs' `econ_roles`. Returns the snapshot `restore` takes (every schema
## knob, `econ_enabled`, and every faction's roles, as they were); `{"error": [...]}` and no change when `validate` fails.
static func apply(over: Dictionary) -> Dictionary:
	var errs := validate(over)
	if not errs.is_empty():
		return {"error": Array(errs)}
	var tu := Tuning.g()
	var snap := resolved()
	(snap["tuning"] as Dictionary)["econ_enabled"] = tu.econ_enabled
	var tun := over.get("tuning", {}) as Dictionary
	for key: Variant in tun:
		var k := str(key)
		var cur: Variant = tu.get(k)
		var v: Variant = tun[key]
		match typeof(cur):
			TYPE_INT:
				tu.set(k, _int(v))
			TYPE_FLOAT:
				tu.set(k, _num(v))
			_:
				tu.set(k, v)
	var roles := over.get("faction_roles", {}) as Dictionary
	for fid: Variant in roles:
		var def := Factions.get_def(str(fid))
		if def != null:
			def.econ_roles = PackedStringArray(_as_list(roles[fid]))
	return snap


## Puts every value of a snapshot back, exactly (also `econ_enabled`).
static func restore(snapshot: Dictionary) -> void:
	var tu := Tuning.g()
	var tun := snapshot.get("tuning", {}) as Dictionary
	for key: Variant in tun:
		tu.set(str(key), tun[key])
	var roles := snapshot.get("faction_roles", {}) as Dictionary
	for fid: Variant in roles:
		var def := Factions.get_def(str(fid))
		if def != null:
			def.econ_roles = PackedStringArray(_as_list(roles[fid]))


## 16 hex digits over the sorted keys and values of a `resolved()` dictionary (numbers by value, so 24 and 24.0 agree; role
## lists as sets).
static func digest(resolved_knobs: Dictionary) -> String:
	var h := 0x1AB5
	for sec: String in SECTIONS:
		h = Galaxy.mix(h, sec.hash())
		var d := resolved_knobs.get(sec, {}) as Dictionary
		var keys: Array = d.keys()
		keys.sort()
		for key: Variant in keys:
			h = Galaxy.mix(h, str(key).hash())
			h = Galaxy.mix(h, _canon(d[key]).hash())
	return "%016x" % h


static func _as_list(v: Variant) -> Array:
	if v is PackedStringArray:
		return Array(v as PackedStringArray)
	return v as Array if v is Array else []


static func _canon(v: Variant) -> String:
	if v is bool:
		return "b1" if v else "b0"
	if v is float or v is int:
		return "n" + String.num(_num(v), 9)
	if v is Array or v is PackedStringArray:
		var parts: Array[String] = []
		for e: Variant in _as_list(v):
			parts.append(str(e))
		parts.sort()
		return "[" + ",".join(parts) + "]"
	return "s" + str(v)


static func _num(v: Variant) -> float:
	if v is float:
		return v as float
	if v is int:
		return float(v as int)
	return 0.0


static func _int(v: Variant) -> int:
	return roundi(_num(v))
