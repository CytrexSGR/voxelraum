class_name ClassPower
## What one ship of a class is worth in the faction simulation (docs/plan-faction-sim.md decision 2): hp and dps in
## RaidSim units (one pirate = 1600 hp, 40 dps = power 1.0), cost in faction credits, and the defence of NPC stations
## (turrets, turret strength, shield) per faction, kind and size. Data: `data/world/sim/class_power.json` (written by
## `tools/make_class_power.gd`, F3 measures, F7 adopts) and `station_defence.json` (`tools/make_station_defence.gd`).

const PATH := "res://data/world/sim/class_power.json"
const DEFENCE_PATH := "res://data/world/sim/station_defence.json"
## An independent system's stations defend with at least this many light turrets (laser_m units each) per station in the
## sim, so a small trade post is not free loot (N5: the composed small independent posts carry 0 turrets; raids on them
## were won 96 % of the time). Applied on top of `station_defence.json`, which stays the measured composition; owned
## systems keep the table as F7 balanced it.
const INDEPENDENT_MIN_TURRETS := 6.0
const OWNED_MIN_TURRETS := 1.0
## The per-station turret floor of a system owned by `owner_id` ("" independent). One source for the sim
## (`RaidSim`, `FactionSim`) and for the live station (`NpcStation.apply_floor`), so a raid agrees in both.
static func min_turrets_for(owner_id: String) -> float:
	return INDEPENDENT_MIN_TURRETS if owner_id == "" else OWNED_MIN_TURRETS


## Class id of one RaidSim pirate (`{"raider": n}` forces of home raids).
const RAIDER := "raider"

static var _power: Dictionary = {}
static var _defence: Dictionary = {}
static var _loaded := false
static var _warned: Dictionary = {}


static func _load() -> void:
	if _loaded:
		return
	_loaded = true
	_power = _read(PATH)
	_defence = _read(DEFENCE_PATH)


static func _read(path: String) -> Dictionary:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		push_warning("ClassPower: %s is missing" % path)
		return {}
	var v: Variant = JSON.parse_string(f.get_as_text())
	return v as Dictionary if v is Dictionary else {}


## Forgets the loaded tables (tests that rewrite the files).
static func reload() -> void:
	_loaded = false
	_power = {}
	_defence = {}
	_warned = {}


static func _raider() -> Dictionary:
	_load()
	var r: Variant = _power.get(RAIDER)
	return r as Dictionary if r is Dictionary else {"hp": 1600.0, "dps": 40.0}


## {"hp", "dps", "cost", "power"} of `class_id` for `faction_id` (faction multipliers applied); an unknown class is
## all zeros.
static func row(class_id: String, faction_id: String) -> Dictionary:
	_load()
	var rd := _raider()
	var rhp := maxf(rd.get("hp", 1600.0) as float, 1.0)
	var rdps := maxf(rd.get("dps", 40.0) as float, 0.001)
	var hp := 0.0
	var dps := 0.0
	var cost := 0.0
	if class_id == RAIDER:
		hp = rhp
		dps = rdps
		cost = rd.get("cost", 100.0) as float
	else:
		var classes: Variant = _power.get("classes")
		var c: Variant = (classes as Dictionary).get(class_id) if classes is Dictionary else null
		if not (c is Dictionary):
			return {"hp": 0.0, "dps": 0.0, "cost": 0.0, "power": 0.0}
		hp = (c as Dictionary).get("hp", 0.0) as float
		dps = (c as Dictionary).get("dps", 0.0) as float
		cost = (c as Dictionary).get("cost", 0.0) as float
		var fm: Variant = _power.get("faction_mult")
		if fm is Dictionary and (fm as Dictionary).get(faction_id) is Dictionary:
			var m := (fm as Dictionary)[faction_id] as Dictionary
			hp *= m.get("hp", 1.0) as float
			dps *= m.get("dps", 1.0) as float
	return {"hp": hp, "dps": dps, "cost": cost, "power": sqrt(maxf(hp / rhp, 0.0) * maxf(dps / rdps, 0.0))}


## A RaidSim attacker group of `count` ships of `class_id`: per-ship hp and dps (dps grows with the pirate `level`
## the same way `RaidSim.pirate_group` does).
static func group(class_id: String, faction_id: String, count: int, level := 0) -> Dictionary:
	var r := row(class_id, faction_id)
	return {"class": class_id, "count": count, "hp": r["hp"],
		"dps": (r["dps"] as float) * (1.0 + Tuning.g().pirate_level_dmg * float(level))}


static func force_power(force: Dictionary, faction_id: String) -> float:
	var p := 0.0
	for k: Variant in force:
		p += float(force[k] as float) * (row(str(k), faction_id)["power"] as float)
	return p


## A force (class -> count) of about `power`: within 15 % when the class powers allow it, built only from `classes`
## (the classes the faction has in its pool). Deterministic in `seed_value`; {} for a request of 0 or no class.
static func pick_force(faction_id: String, power: float, classes: PackedStringArray, seed_value: int) -> Dictionary:
	var usable: Array[String] = []
	for c in classes:
		if (row(c, faction_id)["power"] as float) > 0.0:
			usable.append(c)
	usable.sort()
	if power <= 0.0 or usable.is_empty():
		return {}
	var rng := Galaxy.make_rng(Galaxy.mix(seed_value, 77))
	var best: Dictionary = {}
	var best_err := INF
	for _attempt in 64:
		var force := {}
		var total := 0.0
		for _step in 200:
			var fits: Array[String] = []
			for c in usable:
				if total + (row(c, faction_id)["power"] as float) <= power * 1.15:
					fits.append(c)
			if fits.is_empty() or absf(total - power) <= power * 0.05:
				break
			var pick := fits[rng.randi() % fits.size()]
			force[pick] = (force.get(pick, 0) as int) + 1
			total += row(pick, faction_id)["power"] as float
		if force.is_empty():
			# The request is below the smallest class: one smallest ship is the closest force.
			var small := usable[0]
			for c in usable:
				if (row(c, faction_id)["power"] as float) < (row(small, faction_id)["power"] as float):
					small = c
			force = {small: 1}
			total = row(small, faction_id)["power"] as float
		var err := absf(total - power) / power
		if err < best_err:
			best_err = err
			best = force
		if err <= 0.15:
			break
	return best


## {"turrets": float, "turret_eq": float, "shield": float} of one NPC station from `station_defence.json` (the
## median of its composed grids). A missing row is {0, 0, 0} and prints a warning once.
static func station_defence(kind: int, large: bool, faction_id: String) -> Dictionary:
	_load()
	var names := NpcStation.Kind.keys()
	var kname := str(names[kind]) if kind >= 0 and kind < names.size() else str(kind)
	var st: Variant = _defence.get("stations")
	var row_v: Variant = null
	if st is Dictionary and (st as Dictionary).get(faction_id) is Dictionary:
		var fk := (st as Dictionary)[faction_id] as Dictionary
		if fk.get(kname) is Dictionary:
			row_v = (fk[kname] as Dictionary).get("1" if large else "0")
	if not (row_v is Dictionary):
		var key := "%s|%s|%d" % [faction_id, kname, 1 if large else 0]
		if not _warned.has(key) and kname != "WRECK":
			_warned[key] = true
			print("ClassPower: no station defence row for ", key)
		return {"turrets": 0.0, "turret_eq": 0.0, "shield": 0.0}
	var r := row_v as Dictionary
	return {"turrets": r.get("turrets", 0.0) as float, "turret_eq": r.get("turret_eq", 0.0) as float,
		"shield": r.get("shield", 0.0) as float}


## The summed defence of every station of `def` in `faction_id`'s kit (the layout comes from the founder, the kit
## from the owner), in `RaidSim.defence_of` shape at station_hp 1.0. Wrecks defend nothing, a nest is always
## pirate. `min_turrets` raises every station (nests excluded) to at least that many turrets (independent systems).
static func system_defence(def: SystemDef, faction_id: String, min_turrets := 0.0) -> Dictionary:
	var turrets := 0.0
	var eq := 0.0
	var shield := 0.0
	for s in def.stations:
		var kind := s["kind"] as int
		if kind == NpcStation.Kind.WRECK:
			continue
		var f := "pirates" if kind == NpcStation.Kind.NEST else faction_id
		# A deep nest is built larger to be flown at; for the war of the factions it counts as the same nest as ever.
		var d := station_defence(kind, (s["size"] as int) >= 1 and kind != NpcStation.Kind.NEST, f)
		var st_turrets := d["turrets"] as float
		var st_eq := d["turret_eq"] as float
		if kind != NpcStation.Kind.NEST and st_turrets < min_turrets:
			st_eq += min_turrets - st_turrets
			st_turrets = min_turrets
		turrets += st_turrets
		eq += st_eq
		shield += d["shield"] as float
	var n := roundi(turrets)
	return {"turrets": n, "turret_cells": [] as Array[Vector3i], "unprotected_share": 1.0, "turret_eq": eq,
		"turret_eq_each": eq / maxf(float(n), 1.0), "shield": shield}
