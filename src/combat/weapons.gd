class_name Weapons
## Registry of the weapons and shield generators (docs/plan-combat-2.md, decision 2): every .tres in `DIR`
## (or `dir_override`) is a WeaponDef, every one in `SHIELD_DIR` (or `shield_dir_override`) a ShieldDef.
## Stats read through `stat` include the Tuning key of the two legacy lasers and the faction flavour
## (data/combat/flavour.json, at most +-10 % per family and faction).

const DIR := "res://data/combat/weapons/"
const SHIELD_DIR := "res://data/combat/shields/"
const FLAVOUR_PATH := "res://data/combat/flavour.json"
## Tests point these at a folder with an extra def; the next call reloads when the folder changed.
static var dir_override := ""
static var shield_dir_override := ""

## Families a flavour row may name, and the stats it may scale.
const FLAVOUR_FAMILIES: Array[String] = ["laser", "kinetic", "missile", "pd", "shield"]
const FLAVOUR_STATS: Array[String] = ["amount", "rate", "range_m", "speed", "radius", "reload_s", "salvo_gap_s",
	"lifetime_s", "lock_s", "regen", "capacity", "delay_s", "collapse_s"]

static var _defs: Array[WeaponDef] = []
static var _by_block: Dictionary = {}
static var _loaded_dir := "<unloaded>"
static var _shields: Array[ShieldDef] = []
static var _shield_by_block: Dictionary = {}
static var _loaded_shield_dir := "<unloaded>"
static var _flavour: Dictionary = {}
static var _flavour_loaded := false
static var _kit_faction: Dictionary = {}
static var _fitted: Dictionary = {}   # item id -> copy of its weapon's def with the item's numbers


static func _norm(dir: String) -> String:
	return dir if dir.ends_with("/") else dir + "/"


static func _load() -> void:
	var dir := _norm(dir_override if dir_override != "" else DIR)
	if _loaded_dir == dir:
		return
	_loaded_dir = dir
	_fitted.clear()
	_defs.clear()
	_by_block.clear()
	for f in Factions.list_tres(dir):
		var d := load(dir + f) as WeaponDef
		if d != null and d.id != "":
			_defs.append(d)
	_defs.sort_custom(func(a: WeaponDef, b: WeaponDef) -> bool: return a.id < b.id)
	for d in _defs:
		var bid := Blocks.id_by_name(d.block_name)
		if bid > 0 and not _by_block.has(bid):
			_by_block[bid] = d
	# The legacy single-cell LASER is the S laser as before.
	var s_laser := get_def("laser_s")
	if s_laser != null:
		_by_block[Blocks.LASER] = s_laser


static func _load_shields() -> void:
	var dir := _norm(shield_dir_override if shield_dir_override != "" else SHIELD_DIR)
	if _loaded_shield_dir == dir:
		return
	_loaded_shield_dir = dir
	_shields.clear()
	_shield_by_block.clear()
	for f in Factions.list_tres(dir):
		var d := load(dir + f) as ShieldDef
		if d != null and d.id != "":
			_shields.append(d)
	_shields.sort_custom(func(a: ShieldDef, b: ShieldDef) -> bool: return a.id < b.id)
	for d in _shields:
		var bid := Blocks.id_by_name(d.block_name)
		if bid > 0:
			_shield_by_block[bid] = d


## Every weapon, sorted by id.
static func all() -> Array[WeaponDef]:
	_load()
	return _defs.duplicate()


static func get_def(id: String) -> WeaponDef:
	_load()
	for d in _defs:
		if d.id == id:
			return d
	return null


## The def of a weapon block (the legacy LASER gives laser_s); null for non-weapons.
static func for_block(block_id: int) -> WeaponDef:
	_load()
	return _by_block.get(block_id, null) as WeaponDef


static func is_weapon(block_id: int) -> bool:
	return for_block(block_id) != null


## The def of the weapon anchored at padded index `idx`: the block's, or the one of the item fitted there.
static func for_anchor(g: VoxelGrid, idx: int) -> WeaponDef:
	var d := for_block(g.cells[idx])
	if d == null or g.items.is_empty():
		return d
	return fitted(d, g.items.get(g.coords(idx), "") as String)


## `d` with the item `id` in it, one shared copy per item, so the pools and the fire control read the item's numbers like
## any other def's. `d` itself when the item does nothing to this weapon (none, grey, a mining laser, another weapon).
static func fitted(d: WeaponDef, id: String) -> WeaponDef:
	if id == "":
		return d
	var hit := _fitted.get(id) as WeaponDef
	if hit != null and hit.id == d.id:
		return hit
	var mod := Items.derive(id)
	if mod == ItemMod.NONE:
		return d
	var base := Items.parse(id)["base"] as String
	var own := Items.weapon_def(base)
	if own == null or own.id != d.id or Items.family_of(base) == "mining":
		return d
	var out := d.duplicate() as WeaponDef
	for key: String in mod.factors:
		if key in out:
			out.set(key, (out.get(key) as float) * mod.mult(key))
	out.salvo += roundi(mod.add("salvo"))
	out.amount_mult = mod.mult("amount")
	out.range_mult = mod.mult("range_m")
	# A shot or missile that reaches further has to live as long as the way takes.
	out.lifetime_s *= out.range_mult
	_fitted[id] = out
	return out


## Every shield generator def, sorted by id.
static func shields() -> Array[ShieldDef]:
	_load_shields()
	return _shields.duplicate()


static func shield_def(block_id: int) -> ShieldDef:
	_load_shields()
	return _shield_by_block.get(block_id, null) as ShieldDef


## Faction id ("pirates") whose kit is `kit_id`, "" when none (player, world).
static func faction_of_kit(kit_id: int) -> String:
	if _kit_faction.is_empty():
		for f in Factions.all():
			if f.kit != null:
				_kit_faction[f.kit.id] = f.id
		_kit_faction[-1] = ""
	return _kit_faction.get(kit_id, "") as String


## data/combat/flavour.json: {faction id: {family: {stat: mult}}}.
static func flavour() -> Dictionary:
	if not _flavour_loaded:
		_flavour_loaded = true
		var f := FileAccess.open(FLAVOUR_PATH, FileAccess.READ)
		if f != null:
			var parsed: Variant = JSON.parse_string(f.get_as_text())
			if parsed is Dictionary:
				_flavour = parsed as Dictionary
	return _flavour


## Multiplier the faction of kit `kit_id` puts on `stat` of `family` (1.0 when it has none).
static func flavour_mult(family: String, stat_key: String, kit_id: int) -> float:
	var fac := faction_of_kit(kit_id)
	if fac == "":
		return 1.0
	var row: Variant = flavour().get(fac, null)
	if not (row is Dictionary):
		return 1.0
	var fam: Variant = (row as Dictionary).get(family, null)
	if not (fam is Dictionary):
		return 1.0
	return (fam as Dictionary).get(stat_key, 1.0) as float


## Stat `key` (a WeaponDef property name) of `def` for a body of kit `kit_id`: `amount` of a def with a
## `tuning_key` follows Tuning, `amount` is scaled by `weapon_dmg_mult`, the faction flavour on top and the fitted
## item's `mod` after it (docs/design-items.md; NONE changes nothing).
static func stat(def: WeaponDef, key: String, kit_id: int, mod: ItemMod = ItemMod.NONE) -> float:
	var base: float = def.get(key) as float
	if key == "amount":
		if def.tuning_key != "":
			base = (Tuning.g().get(def.tuning_key) as float) * def.amount_mult
		base *= Tuning.g().weapon_dmg_mult
	return base * flavour_mult(def.family, key, kit_id) * mod.mult(key)


## Nominal damage per second of one weapon against a plain target (beams: the beam, shots: amount x rate,
## launchers: a salvo per reload cycle).
static func dps(def: WeaponDef, kit_id: int, mod: ItemMod = ItemMod.NONE) -> float:
	var amount := stat(def, "amount", kit_id, mod)
	if def.speed <= 0.0:
		return amount
	if def.reload_s > 0.0:
		var cycle := stat(def, "reload_s", kit_id, mod) + def.salvo_gap_s * float(maxi(def.salvo - 1, 0))
		return amount * float(def.salvo) / maxf(cycle, 0.01)
	return amount * stat(def, "rate", kit_id, mod)


const _FAMILY_NAME := {"laser": "Laser", "kinetic": "Kinetic", "missile": "Missile", "pd": "Point defense"}


## One stats line for the build panel: "Kinetic M - 100 dmg/s - 600 m - strong vs armor, weak vs shields".
static func describe(def: WeaponDef, mod: ItemMod = ItemMod.NONE) -> String:
	var fam := _FAMILY_NAME.get(def.family, def.family.capitalize()) as String
	var tail := ""
	if def.family == "pd":
		tail = "shoots down missiles and fighters"
	else:
		match def.dtype:
			Damage.Type.BEAM:
				tail = "strong vs shields, weak vs armor"
			Damage.Type.KINETIC:
				tail = "strong vs armor, weak vs shields"
			Damage.Type.EXPLOSIVE:
				tail = "strong vs hull"
	return "%s %s - %d dmg/s - %d m - %s" % [fam, def.size, roundi(dps(def, 0, mod)), roundi(def.range_m * mod.mult("range_m")), tail]


## What a body can bring to a fight: {"dps": all weapon anchors, "turret_eq": the auto weapons (M, L, PD)
## in units of one laser_m, "shield": capacity of its generators x `shield_mult`}. Intact anchors only.
static func body_strength(b: VoxelBody) -> Dictionary:
	var out := {"dps": 0.0, "turret_eq": 0.0, "shield": 0.0}
	if b == null or b.grid == null:
		return out
	var g := b.grid
	var ref := dps(get_def("laser_m"), b.faction) if get_def("laser_m") != null else Tuning.g().turret_dps
	var total := 0.0
	var teq := 0.0
	_load()
	for k: Variant in _by_block.keys():
		var bid := k as int
		var n := g.count_of(bid)
		if n == 0:
			continue
		var d := _by_block[bid] as WeaponDef
		var w := dps(d, b.faction) * float(n)
		total += w
		if d.size != "S" or d.family == "pd":
			teq += w / maxf(ref, 0.01)
	# What the items on the weapons add to (or take from) their blocks' numbers.
	for c: Vector3i in g.items:
		var d := for_block(g.get_at(c.x, c.y, c.z))
		if d == null:
			continue
		var gain := dps(fitted(d, g.items[c] as String), b.faction) - dps(d, b.faction)
		total += gain
		if d.size != "S" or d.family == "pd":
			teq += gain / maxf(ref, 0.01)
	# Stage 2(a) D12: the drones the hangars of the body hold fight for it (a full bay; an away raid has no flying drones to count).
	if g.count_of(Blocks.HANGAR_S) + g.count_of(Blocks.HANGAR_M) > 0:
		for i in Modules.anchors(g, Blocks.HANGAR_S):
			for kind in Drone.mix(Modules.mount_key(g.cells[i])):
				var dd := get_def(Drone.weapon_id(kind))
				if dd == null:
					continue
				var dw := dps(dd, b.faction)
				total += dw
				if dd.size != "S" or dd.family == "pd":
					teq += dw / maxf(ref, 0.01)
	var cap := 0.0
	for sd in shields():
		var bid := Blocks.id_by_name(sd.block_name)
		cap += sd.capacity * float(g.count_of(bid))
	for c: Vector3i in g.items:
		var sd := shield_def(g.get_at(c.x, c.y, c.z))
		if sd != null:
			cap += sd.capacity * (Items.derive(g.items[c] as String).mult("capacity") - 1.0)
	out["dps"] = total
	out["turret_eq"] = teq
	out["shield"] = cap * Tuning.g().shield_mult
	return out
