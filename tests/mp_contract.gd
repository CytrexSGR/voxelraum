class_name MpContract
extends RefCounted
## Contract-test helpers every command package reuses (docs/plan-mp-stage1.md, 1.3a): one call that checks the code a
## command answers with, and a schema fuzzer that sends malformed argument dictionaries.


## Submits `cmd` from `seat` (origin "seat") and prints a FAIL line when the answer's code is not `code`.
static func expect(_t: SceneTree, cmds: Commands, seat: String, cmd: String, args: Dictionary, code: String) -> bool:
	var r := cmds.submit(seat, cmd, args, "seat")
	if r.code != code:
		print("FAIL contract %s %s: want %s, got %s (%s)" % [seat, cmd, code, r.code, r.reason])
		return false
	return true


## Sends `n` malformed argument dictionaries for `cmd` as seat "local" and returns how many did NOT answer `bad_args`.
## Every dictionary carries at least one definite defect: an unknown key, a wrong type, a missing required argument,
## a value outside min/max or outside the enum. 0 is the pass mark.
static func fuzz_args(cmds: Commands, cmd: String, n: int) -> int:
	var spec: Dictionary = {}
	for e in cmds.catalog():
		if e["name"] == cmd:
			spec = e["args"] as Dictionary
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(cmd)
	var names: Array = spec.keys()
	var wrong := 0
	for i in n:
		var args: Dictionary = {}
		# A mostly valid-looking base, then exactly one defect picked at random.
		for k: String in names:
			if rng.randf() < 0.5:
				args[k] = _good(spec[k] as Dictionary, rng)
		var kind := rng.randi_range(0, 4)
		match kind:
			0:
				args["zz_unknown_%d" % rng.randi_range(0, 9)] = rng.randi()
			1:
				if names.is_empty():
					args[""] = 1
				else:
					var k := names[rng.randi_range(0, names.size() - 1)] as String
					args[k] = _bad_type(spec[k] as Dictionary, rng)
			2:
				var req: Array[String] = []
				for k: String in names:
					if (spec[k] as Dictionary).get("required", false) as bool:
						req.append(k)
				if req.is_empty():
					args[1] = "x"   # a non-string key
				else:
					for k: String in names:
						if not req.has(k):
							continue
						args[k] = _good(spec[k] as Dictionary, rng)
					args.erase(req[rng.randi_range(0, req.size() - 1)])
			3:
				var k2 := _ranged_arg(spec, rng)
				if k2 == "":
					args["zz_unknown"] = [1, 2]
				else:
					args[k2] = _out_of_range(spec[k2] as Dictionary, rng)
			_:
				args["zz_unknown"] = {"a": [1, 2]}
				if not names.is_empty():
					var k3 := names[rng.randi_range(0, names.size() - 1)] as String
					args[k3] = _bad_type(spec[k3] as Dictionary, rng)
		if cmds.submit("local", cmd, args, "seat").code != "bad_args":
			wrong += 1
	return wrong


static func _ranged_arg(spec: Dictionary, rng: RandomNumberGenerator) -> String:
	var ks: Array[String] = []
	for k: String in spec:
		var a := spec[k] as Dictionary
		if (a.has("min") or a.has("max") or a.get("type", "") == "enum") and a["type"] in ["int", "float", "enum"]:
			ks.append(k)
	return "" if ks.is_empty() else ks[rng.randi_range(0, ks.size() - 1)]


static func _good(a: Dictionary, rng: RandomNumberGenerator) -> Variant:
	match a["type"] as String:
		"int", "id":
			return clampi(1, _i(a.get("min", 1)), _i(a.get("max", 1)))
		"float":
			return clampf(1.0, _f(a.get("min", 1.0)), _f(a.get("max", 1.0)))
		"string", "station":
			return "home"
		"bool":
			return rng.randf() < 0.5
		"vec3":
			return [0.0, 1.0, 2.0]
		"enum":
			var v := a["values"] as Array
			return v[0]
		"cells":
			return [[0, 0, 0]]
		"ints":
			return [clampi(1, _i(a.get("min", 1)), _i(a.get("max", 1)))]
		"dict":
			return {}
	return 0


static func _bad_type(a: Dictionary, rng: RandomNumberGenerator) -> Variant:
	var pool: Array = [null, "x", true, [], {}, Vector3.ONE, [1, 2], [[1]], 1.5, -1, NAN, INF]
	var t := a["type"] as String
	var ok: Array = []
	for v: Variant in pool:
		if not _fits(t, v):
			ok.append(v)
	return ok[rng.randi_range(0, ok.size() - 1)]


## True when `v` could be a valid value of type `t` (so the fuzzer must not use it as the "wrong type").
static func _fits(t: String, v: Variant) -> bool:
	match t:
		"int", "id":
			return typeof(v) == TYPE_INT or (typeof(v) == TYPE_FLOAT and is_finite(v as float) and v == floorf(v as float))
		"float":
			return (typeof(v) == TYPE_INT or typeof(v) == TYPE_FLOAT) and is_finite(_f(v))
		"string", "station", "enum":
			return typeof(v) == TYPE_STRING
		"bool":
			return typeof(v) == TYPE_BOOL
		"vec3":
			return typeof(v) == TYPE_VECTOR3
		"cells":
			return v is Array and (v as Array).is_empty()
		"dict":
			return v is Dictionary
		"ints":
			if not v is Array:
				return false
			for e: Variant in (v as Array):
				if typeof(e) != TYPE_INT:
					return false
			return true
	return false


static func _out_of_range(a: Dictionary, rng: RandomNumberGenerator) -> Variant:
	match a["type"] as String:
		"enum":
			return "zz_not_a_value_%d" % rng.randi_range(0, 99)
		"float":
			if a.has("max"):
				return _f(a["max"]) + 1.0 + rng.randf()
			return _f(a["min"]) - 1.0 - rng.randf()
		_:
			if a.has("max"):
				return _i(a["max"]) + 1 + rng.randi_range(0, 9)
			return _i(a["min"]) - 1 - rng.randi_range(0, 9)


static func _f(v: Variant) -> float:
	var f: float = v
	return f


static func _i(v: Variant) -> int:
	var i: int = v
	return i
