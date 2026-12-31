class_name LabScenario
extends RefCounted
## Scenarios of the economy lab (docs/plan-sandbox.md, Decision B): `data/lab/scenarios/*.json` (repo, read only) and
## `user://lab/scenarios/*.json` (the Lab page's "Save"; a repo id wins on a clash). Stateless (MP8), no randomness (MP5).
## `resolve` flattens one level of `base`; `resolve_where` turns a seed-independent selector into system ids of one galaxy.

const REPO_DIR := "res://data/lab/scenarios/"
const USER_DIR := "user://lab/scenarios/"
const TOP_KEYS: Array[String] = ["schema", "id", "title", "description", "base", "seeds", "hours", "overrides", "events"]
const EVENT_KEYS: Array[String] = ["id", "at_h", "until_h", "type", "a", "b", "where", "mult", "item", "units_h"]
const TYPES: Array[String] = ["war", "pirates", "blockade", "player_sell", "raid_route"]
const WHERE_KEYS: Array[String] = ["ring", "faction", "near_home", "systems", "system"]
const DEFAULT_SEEDS: Array[int] = [1, 2, 3, 4, 5, 6, 7, 8]
const DEFAULT_HOURS := 168.0
## The shortest pre-event window recovery needs (hours); an event with an end must start at or after it.
const MIN_START_WITH_END_H := 6.0


static func _valid_id(id: String) -> bool:
	if id.is_empty() or id.length() > 48:
		return false
	for i in id.length():
		var c := id.unicode_at(i)
		if not ((c >= 97 and c <= 122) or (c >= 48 and c <= 57) or c == 95):
			return false
	return true


static func _files(dir: String) -> PackedStringArray:
	var out := PackedStringArray()
	if not DirAccess.dir_exists_absolute(dir):
		return out
	for f in DirAccess.get_files_at(dir):
		if f.ends_with(".json"):
			out.append(f.get_basename())
	return out


## Repo ids, then user ids that do not clash, each group sorted.
static func ids() -> PackedStringArray:
	var repo := _files(REPO_DIR)
	repo.sort()
	var out := repo.duplicate()
	var user := _files(USER_DIR)
	user.sort()
	for u in user:
		if not repo.has(u):
			out.append(u)
	return out


static func is_repo(id: String) -> bool:
	return FileAccess.file_exists(REPO_DIR + id + ".json")


## The file's dictionary, {} when the id is unknown or the file is not an object.
static func load_raw(id: String) -> Dictionary:
	if not _valid_id(id):
		return {}
	var path := REPO_DIR + id + ".json"
	if not FileAccess.file_exists(path):
		path = USER_DIR + id + ".json"
		if not FileAccess.file_exists(path):
			return {}
	var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	return d as Dictionary if d is Dictionary else {}


## `{"d": raw-or-flat, "errors": [...]}`: the dictionary with its one-level base folded in (child wins, events appended, base
## events first), `base` set to "default" and every default filled.
static func _flatten(d: Dictionary) -> Dictionary:
	var errs := PackedStringArray()
	var base_id := d.get("base", "default") as String if d.get("base", "default") is String else ""
	var parent := {}
	if base_id == "":
		errs.append("base must be a scenario id or \"default\"")
	elif base_id != "default":
		parent = load_raw(base_id)
		if parent.is_empty():
			errs.append("base '%s' does not exist" % base_id)
		elif (parent.get("base", "default") as String if parent.get("base", "default") is String else "?") != "default":
			errs.append("base '%s' has a base of its own (one level only)" % base_id)
			parent = {}
	var out := {"schema": 1, "id": d.get("id", ""), "title": d.get("title", d.get("id", "")), "description": d.get("description", ""),
		"base": "default"}
	out["seeds"] = d.get("seeds", parent.get("seeds", DEFAULT_SEEDS))
	out["hours"] = d.get("hours", parent.get("hours", DEFAULT_HOURS))
	var tun := {}
	var roles := {}
	for src: Dictionary in [parent.get("overrides", {}) as Dictionary if parent.get("overrides", {}) is Dictionary else {},
			d.get("overrides", {}) as Dictionary if d.get("overrides", {}) is Dictionary else {}]:
		var t: Variant = src.get("tuning", {})
		var r: Variant = src.get("faction_roles", {})
		if t is Dictionary:
			tun.merge(t as Dictionary, true)
		if r is Dictionary:
			roles.merge(r as Dictionary, true)
	out["overrides"] = {"tuning": tun, "faction_roles": roles}
	var evs: Array = []
	for src: Variant in [parent.get("events", []), d.get("events", [])]:
		if src is Array:
			evs.append_array((src as Array).duplicate(true))
	out["events"] = evs
	return {"d": out, "errors": errs}


## The scenario as a fully explicit dictionary; `{"errors": [...]}` when the id is unknown, the base is wrong or `validate`
## finds anything. Accepts an id or a dictionary (an experiment arm or a Lab page edit).
static func resolve(id_or_dict: Variant) -> Dictionary:
	var raw: Dictionary
	if id_or_dict is String:
		raw = load_raw(id_or_dict as String)
		if raw.is_empty():
			return {"errors": ["unknown scenario '%s'" % (id_or_dict as String)]}
		if not raw.has("id"):
			raw["id"] = id_or_dict
	elif id_or_dict is Dictionary:
		raw = (id_or_dict as Dictionary).duplicate(true)
	else:
		return {"errors": ["a scenario is an id or an object"]}
	var errs := validate(raw)
	if not errs.is_empty():
		return {"errors": Array(errs)}
	return _flatten(raw)["d"] as Dictionary


## Errors as strings; empty = valid. `galaxy` (optional) also checks that fixed system ids exist. A scenario with a `base` is
## checked as flattened (seeds and hours may come from the base).
static func validate(d: Dictionary, galaxy: Galaxy = null) -> PackedStringArray:
	var errs := PackedStringArray()
	for key: Variant in d:
		if not TOP_KEYS.has(str(key)):
			errs.append("unknown key '%s'" % str(key))
	if d.get("schema", 1) != 1 and d.get("schema", 1) != 1.0:
		errs.append("schema must be 1")
	var id: Variant = d.get("id", "")
	if not id is String or not _valid_id(id as String):
		errs.append("id must be lower-case letters, digits and _ (got '%s')" % str(id))
	var fl := _flatten(d)
	errs.append_array(fl["errors"] as PackedStringArray)
	var flat := fl["d"] as Dictionary
	# seeds, hours
	var seeds: Variant = flat["seeds"]
	var seed_n := 0
	if not seeds is Array or (seeds as Array).is_empty():
		errs.append("seeds must be a non-empty list of integers")
	else:
		var seen := {}
		for s: Variant in seeds as Array:
			if not (s is float or s is int) or _num(s) != floorf(_num(s)):
				errs.append("seed '%s' is not an integer" % str(s))
			elif seen.has(_int(s)):
				errs.append("seed %d twice" % _int(s))
			seen[_int(s) if (s is float or s is int) else 0] = true
		seed_n = (seeds as Array).size()
	var hours := 0.0
	if not (flat["hours"] is float or flat["hours"] is int) or _num(flat["hours"]) <= 0.0:
		errs.append("hours must be a positive number")
	else:
		hours = _num(flat["hours"])
	# knob overrides (own and base, as flattened)
	var ov := flat["overrides"] as Dictionary
	var own_ov: Variant = d.get("overrides", {})
	if own_ov is Dictionary:
		for key: Variant in own_ov as Dictionary:
			if not LabKnobs.SECTIONS.has(str(key)):
				errs.append("overrides: unknown section '%s'" % str(key))
	elif d.has("overrides"):
		errs.append("overrides must be an object")
	for e in LabKnobs.validate(ov):
		errs.append("overrides: " + e)
	# events
	var evs := flat["events"] as Array
	var ev_ids := {}
	for ev_v: Variant in evs:
		if not ev_v is Dictionary:
			errs.append("event is not an object")
			continue
		errs.append_array(_validate_event(ev_v as Dictionary, hours, seed_n, galaxy, ev_ids))
	return errs


static func _validate_event(ev: Dictionary, hours: float, seed_n: int, galaxy: Galaxy, ev_ids: Dictionary) -> PackedStringArray:
	var errs := PackedStringArray()
	var id := str(ev.get("id", ""))
	var who := "event '%s'" % id
	if not ev.get("id", null) is String or id == "":
		errs.append("event without an id")
	elif ev_ids.has(id):
		errs.append("%s: id twice" % who)
	ev_ids[id] = true
	for key: Variant in ev:
		if not EVENT_KEYS.has(str(key)):
			errs.append("%s: unknown key '%s'" % [who, str(key)])
	var type := str(ev.get("type", ""))
	if not TYPES.has(type):
		errs.append("%s: unknown type '%s'" % [who, type])
		return errs
	var at_h := -1.0
	if not (ev.get("at_h", null) is float or ev.get("at_h", null) is int) or _num(ev["at_h"]) < 0.0:
		errs.append("%s: at_h must be a number >= 0" % who)
	else:
		at_h = _num(ev["at_h"])
		if hours > 0.0 and at_h > hours:
			errs.append("%s: at_h %s is after the run's %s h" % [who, str(at_h), str(hours)])
	if ev.has("until_h"):
		if not (ev["until_h"] is float or ev["until_h"] is int):
			errs.append("%s: until_h must be a number" % who)
		else:
			var until_h := _num(ev["until_h"])
			if at_h >= 0.0 and until_h <= at_h:
				errs.append("%s: until_h %s is not after at_h %s" % [who, str(until_h), str(at_h)])
			elif at_h >= 0.0 and at_h < MIN_START_WITH_END_H:
				errs.append("%s: an event with an end must start at hour %s or later (recovery needs a pre-event window)" % [who, str(MIN_START_WITH_END_H)])
	# type specific fields
	var allowed: Array[String] = []
	match type:
		"war":
			allowed = ["a", "b", "where"]
			var has_pair := ev.has("a") or ev.has("b")
			if has_pair and ev.has("where"):
				errs.append("%s: a war has a, b or where, not both" % who)
			elif has_pair:
				for k: String in ["a", "b"]:
					var def := Factions.get_def(str(ev.get(k, "")))
					if not ev.get(k, null) is String or def == null or def.hostile:
						errs.append("%s: %s '%s' is not a territorial faction" % [who, k, str(ev.get(k, ""))])
				if ev.get("a", "x") == ev.get("b", "y"):
					errs.append("%s: a war needs two different factions" % who)
			elif not ev.has("where"):
				errs.append("%s: a war needs a and b, or where" % who)
		"pirates":
			allowed = ["mult", "where"]
			if not (ev.get("mult", null) is float or ev.get("mult", null) is int) or _num(ev["mult"]) <= 0.0 or _num(ev["mult"]) > 20.0:
				errs.append("%s: mult must be a number in (0, 20]" % who)
		"blockade":
			allowed = ["where"]
			if not ev.has("where"):
				errs.append("%s: a blockade needs where" % who)
		"player_sell":
			allowed = ["item", "units_h", "where"]
			if not ev.has("where"):
				errs.append("%s: a player_sell needs where" % who)
			if not (ev.get("units_h", null) is float or ev.get("units_h", null) is int) or _num(ev["units_h"]) == 0.0:
				errs.append("%s: units_h must be a non-zero number (negative buys)" % who)
		"raid_route":
			allowed = ["item"]
			if not ev.has("item"):
				errs.append("%s: a raid_route needs item" % who)
	if type == "player_sell" or type == "raid_route":
		if not Economy.ITEMS.has(str(ev.get("item", ""))):
			errs.append("%s: unknown item '%s'" % [who, str(ev.get("item", ""))])
	for key: Variant in ev:
		var k := str(key)
		if EVENT_KEYS.has(k) and not ["id", "at_h", "until_h", "type"].has(k) and not allowed.has(k):
			errs.append("%s: key '%s' does not belong to type %s" % [who, k, type])
	if ev.has("where") and allowed.has("where"):
		errs.append_array(_validate_where(ev["where"], type, who, seed_n, galaxy))
	return errs


static func _validate_where(w: Variant, type: String, who: String, seed_n: int, galaxy: Galaxy) -> PackedStringArray:
	var errs := PackedStringArray()
	if w is String:
		if w != "all":
			errs.append("%s: where '%s' is not \"all\"" % [who, str(w)])
		elif type == "player_sell" or type == "war":
			errs.append("%s: where \"all\" does not fit type %s" % [who, type])
		return errs
	if not w is Dictionary or (w as Dictionary).size() != 1:
		errs.append("%s: where is \"all\" or an object with exactly one selector" % who)
		return errs
	var key := str((w as Dictionary).keys()[0])
	var v: Variant = (w as Dictionary)[key]
	if not WHERE_KEYS.has(key):
		errs.append("%s: unknown selector '%s'" % [who, key])
		return errs
	if type == "player_sell" and key != "near_home" and key != "system":
		errs.append("%s: a player_sell sells at near_home or at one fixed system" % who)
	if key == "near_home" and type != "player_sell":
		errs.append("%s: near_home is only for player_sell" % who)
	match key:
		"ring":
			if not (v is float or v is int) or _num(v) < 0.0 or _num(v) != floorf(_num(v)):
				errs.append("%s: ring must be a whole number >= 0" % who)
		"near_home":
			if not (v is float or v is int) or _num(v) < 1.0 or _num(v) != floorf(_num(v)):
				errs.append("%s: near_home must be a whole number >= 1" % who)
		"faction":
			var def := Factions.get_def(str(v))
			if not v is String or def == null or def.hostile:
				errs.append("%s: faction '%s' is not a territorial faction" % [who, str(v)])
		"system", "systems":
			var list: Array = []
			if key == "system":
				list = [v]
			elif v is Array:
				list = v as Array
			else:
				errs.append("%s: systems must be a list of ids" % who)
			if seed_n > 1:
				errs.append("%s: fixed system ids need a scenario with exactly one seed (the galaxy differs per seed)" % who)
			if list.is_empty() and v is Array:
				errs.append("%s: systems is empty" % who)
			for s: Variant in list:
				if not (s is float or s is int) or _num(s) != floorf(_num(s)):
					errs.append("%s: system id '%s' is not an integer" % [who, str(s)])
				elif galaxy != null and galaxy.get_system(_int(s)) == null:
					errs.append("%s: system %d does not exist" % [who, _int(s)])
	return errs


## The systems (and for a player_sell the station entry) one event applies to in this seed's world: {"systems": [ids], "entry":
## {...} (player_sell), "pairs": [[a, b], ...] (war)}; with `where` a war is every faction that owns a system there against every
## other territorial faction; `{"error": "..."}` when the selector is empty. Reads the economy's site
## table (`state.sim.econ`), so it works with `econ_enabled` off too.
static func resolve_where(ev: Dictionary, state: GameState) -> Dictionary:
	var g := state.galaxy
	var type := str(ev.get("type", ""))
	var item := str(ev.get("item", ""))
	var systems: Array[int] = []
	var w: Variant = ev.get("where", "all")
	if type == "war" and ev.has("a"):
		for s in g.systems:
			if s.faction == str(ev["a"]) or s.faction == str(ev["b"]):
				systems.append(s.id)
		var pair: Array = [str(ev["a"]), str(ev["b"])]
		pair.sort()
		return {"systems": systems, "pairs": [pair]}
	if type == "raid_route":
		var econ := state.sim.econ
		if econ != null:
			var sids: Array = econ.sites.keys()
			sids.sort()
			for sid: int in sids:
				if (econ.sites[sid] as EconSiteDef).targets.has(item):
					systems.append(sid)
		if systems.is_empty():
			return {"error": "no site holds '%s' in seed %d" % [item, g.seed]}
		return {"systems": systems}
	if w is String:
		for s in g.systems:
			systems.append(s.id)
	elif w is Dictionary:
		var key := str((w as Dictionary).keys()[0])
		var v: Variant = (w as Dictionary)[key]
		match key:
			"ring":
				for s in g.systems:
					if s.ring == _int(v):
						systems.append(s.id)
			"faction":
				for s in g.systems:
					if s.faction == str(v):
						systems.append(s.id)
			"system":
				if g.get_system(_int(v)) != null:
					systems.append(_int(v))
			"systems":
				for s: Variant in v as Array:
					if g.get_system(_int(s)) != null:
						systems.append(_int(s))
			"near_home":
				return _near_home(state, _int(v), item)
	if systems.is_empty():
		return {"error": "selector %s matches no system in seed %d" % [JSON.stringify(w), g.seed]}
	var out := {"systems": systems}
	if type == "war":
		# Every faction that owns a system there fights every other territorial faction (ring 1 is Salvager land alone, so
		# "every pair of owners" would be empty).
		var owners := {}
		for sid in systems:
			var o := g.get_system(sid).faction
			var def := Factions.get_def(o) if o != "" else null
			if def != null and not def.hostile:
				owners[o] = true
		var others: Array[String] = []
		for d in Factions.all():
			if not d.hostile:
				others.append(d.id)
		var seen_pairs := {}
		var pairs: Array = []
		var os: Array = owners.keys()
		os.sort()
		for o: String in os:
			for other in others:
				if other == o:
					continue
				var pair: Array = [o, other]
				pair.sort()
				var key := "%s|%s" % [pair[0], pair[1]]
				if not seen_pairs.has(key):
					seen_pairs[key] = true
					pairs.append(pair)
		pairs.sort()
		if pairs.is_empty():
			return {"error": "no faction owns a system in %s in seed %d" % [JSON.stringify(w), g.seed]}
		out["pairs"] = pairs
	elif type == "player_sell":
		return _near_home(state, 1, item, systems)
	return out


## The `k`-th system by route hops from home, then light years, then id, with a station whose site holds `item`.
## `only` (optional) limits the candidates.
static func _near_home(state: GameState, k: int, item: String, only: Array[int] = []) -> Dictionary:
	var g := state.galaxy
	var econ := state.sim.econ
	if econ == null:
		return {"error": "the world has no economy"}
	var hops := {g.home_id: 0}
	var queue: Array[int] = [g.home_id]
	var head := 0
	while head < queue.size():
		var u := queue[head]
		head += 1
		for v in state.sim.adjacent(u):
			if not hops.has(v):
				hops[v] = (hops[u] as int) + 1
				queue.append(v)
	var cand: Array[int] = []
	for s in g.systems:
		if hops.has(s.id) and s.id != g.home_id and (only.is_empty() or only.has(s.id)):
			cand.append(s.id)
	cand.sort_custom(func(a: int, b: int) -> bool:
		var ha := hops[a] as int
		var hb := hops[b] as int
		if ha != hb:
			return ha < hb
		var da := g.distance_ly(g.home_id, a)
		var db := g.distance_ly(g.home_id, b)
		if da != db:
			return da < db
		return a < b)
	var found := 0
	for sid in cand:
		var site := econ.sites.get(sid) as EconSiteDef
		if site == null or not site.targets.has(item):
			continue
		for e in SystemContent.describe(g.get_system(sid), g).stations:
			if Market._trader(e):
				found += 1
				if found == k:
					return {"systems": [sid], "entry": e.duplicate()}
				break
	return {"error": "no market for '%s' as the %d. nearest to home in seed %d" % [item, k, g.seed]}


## Writes a user scenario to `user://lab/scenarios/<id>.json` after `validate`. "" = ok, else the error.
static func save_user(d: Dictionary) -> String:
	var id := str(d.get("id", ""))
	if not _valid_id(id):
		return "id must be lower-case letters, digits and _"
	if is_repo(id):
		return "'%s' is a shipped scenario; pick another id" % id
	var errs := validate(d)
	if not errs.is_empty():
		return errs[0]
	var err := DirAccess.make_dir_recursive_absolute(USER_DIR)
	if err != OK:
		return "cannot create %s (%s)" % [USER_DIR, error_string(err)]
	var f := FileAccess.open(USER_DIR + id + ".json", FileAccess.WRITE)
	if f == null:
		return "cannot write the scenario (%s)" % error_string(FileAccess.get_open_error())
	f.store_string(JSON.stringify(d, " ") + "\n")
	f.close()
	return ""


static func _num(v: Variant) -> float:
	if v is float:
		return v as float
	if v is int:
		return float(v as int)
	return 0.0


static func _int(v: Variant) -> int:
	return roundi(_num(v))
