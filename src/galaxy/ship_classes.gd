class_name ShipClasses
## Registry of the ship classes: every .tres in `DIR` (or `dir_override`), sorted by length.

const DIR := "res://data/world/ship_classes/"
## Tests point this at a folder with an extra class; call `reload()` BEFORE setting it. NOTE: a typed static call `ShipClasses.reload()` resolves to the engine's native Script.reload(), which resets ALL static vars (including `dir_override`), not to the function below; the function only runs via `script.call("reload")`. Both clear the cache, so always reload first, then set `dir_override`.
static var dir_override := ""

static var _defs: Array[ShipClassDef] = []
static var _loaded := false


static func _load() -> void:
	if _loaded:
		return
	_loaded = true
	_defs.clear()
	var dir := dir_override if dir_override != "" else DIR
	if not dir.ends_with("/"):
		dir += "/"
	for f in Factions.list_tres(dir):
		var d := load(dir + f) as ShipClassDef
		if d != null and d.id != "":
			_defs.append(d)
	_defs.sort_custom(func(a: ShipClassDef, b: ShipClassDef) -> bool:
		if a.length_min_m != b.length_min_m:
			return a.length_min_m < b.length_min_m
		return a.id < b.id)


static func reload() -> void:
	_loaded = false
	_defs.clear()


## Every class, shortest first.
static func all() -> Array[ShipClassDef]:
	_load()
	return _defs.duplicate()


static func get_def(id: String) -> ShipClassDef:
	_load()
	for d in _defs:
		if d.id == id:
			return d
	return null


## Classes `faction_id` fields for `role`. "" = independents: civilian classes with that role.
static func for_faction(faction_id: String, role: String) -> Array[ShipClassDef]:
	_load()
	var out: Array[ShipClassDef] = []
	for d in _defs:
		if not d.sim_roles.has(role):
			continue
		if faction_id == "":
			if not d.military:
				out.append(d)
		elif d.factions.has(faction_id):
			out.append(d)
	return out


## Military class of a hull `length_m` long; boundaries lie midway between the classes' length ranges,
## so the 18 m starter counts as fighter.
static func classify(length_m: float) -> ShipClassDef:
	_load()
	var best: ShipClassDef = null
	for d in _defs:
		if not d.military:
			continue
		if best == null:
			best = d
			continue
		var boundary := 0.5 * (best.length_mid_m() + d.length_mid_m())
		if length_m >= boundary:
			best = d
		else:
			break
	return best


## The largest military class a shipyard of `level` allows the player.
static func max_for_level(level: int) -> ShipClassDef:
	_load()
	var best: ShipClassDef = null
	for d in _defs:
		if d.military and d.player_level <= level and d.player_level > 0:
			best = d
	return best


# --- hardpoints (docs/design-items.md 3.0, 3.1) ---------------------------------------------------

## Kinds a class caps, in the order a refusal names them: weapon socket sizes, then shield generators.
const HARDPOINTS: Array[String] = ["s", "m", "l", "shield"]


## The class that counts for hardpoints: the length class, held back to what the block count carries, so that a long
## thin needle does not buy big mounts. A military class asks for the player budget of the class before it.
static func hull_class(length_m: float, cells: int) -> ShipClassDef:
	var by_length := classify(length_m)
	var best: ShipClassDef = null
	var prev: ShipClassDef = null
	for d in _defs:
		if not d.military:
			continue
		if prev != null and cells < prev.player_budget:
			break
		best = d
		prev = d
		if d == by_length:
			break
	return best


static func hardpoint_cap(cls: ShipClassDef, kind: String) -> int:
	match kind:
		"s":
			return cls.hp_s
		"m":
			return cls.hp_m
		"l":
			return cls.hp_l
		"shield":
			return cls.shield_max
	return 0


## Why a hull `length_m` long with `cells` blocks cannot take `added` on top of `have` ("" = it can). Both count by
## `HARDPOINTS` kind. Only a kind that grows is refused, so a ship over a cap keeps what it has. `shipyard_level` is
## for the way out the text names; `lift` of those levels come from the ring yard, the text names what the yard itself needs.
static func hardpoint_refusal(length_m: float, cells: int, have: Dictionary, added: Dictionary, shipyard_level: int, lift := 0) -> String:
	var cls := hull_class(length_m, cells)
	if cls == null:
		return ""
	for kind in HARDPOINTS:
		var more := added.get(kind, 0) as int
		var old := have.get(kind, 0) as int
		var cap := hardpoint_cap(cls, kind)
		if more <= 0 or old + more <= cap:
			continue
		var what := "shield" if kind == "shield" else kind.to_upper() + " weapon"
		var text: String
		if cap == 0:
			text = "%s: no %ss (%d/0)." % [cls.display_name, what, old]
		else:
			text = "%s: no free %s mounts (%d/%d)." % [cls.display_name, what, old, cap]
		return text + _way_up(cls, kind, old + more, length_m, cells, shipyard_level, lift)
	return ""


## " Lengthen the hull to 19 m for a corvette.": what it takes to reach the first military class after `cls` that
## holds `need` of `kind`; "" when none does.
static func _way_up(cls: ShipClassDef, kind: String, need: int, length_m: float, cells: int, shipyard_level: int, lift: int) -> String:
	var prev: ShipClassDef = null
	var past := false
	for d in _defs:
		if not d.military:
			continue
		if past and hardpoint_cap(d, kind) >= need:
			var steps: Array[String] = []
			var boundary := 0.5 * (prev.length_mid_m() + d.length_mid_m())
			if length_m < boundary:
				steps.append("lengthen the hull to %d m" % ceili(boundary))
			if cells < prev.player_budget:
				if steps.is_empty():
					steps.append("build %s more blocks" % BuildMode._thousands(prev.player_budget - cells))
				else:
					steps.append("reach %s blocks" % BuildMode._thousands(prev.player_budget))
			if steps.is_empty():
				return ""
			var way := " and ".join(steps)
			var yard := " (shipyard level %d)" % (d.player_level - lift) if d.player_level > shipyard_level else ""
			return " %s%s for a %s%s." % [way.left(1).to_upper(), way.substr(1), d.display_name.to_lower(), yard]
		past = past or d == cls
		prev = d
	return ""
