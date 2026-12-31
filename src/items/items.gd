class_name Items
## The item core (docs/design-items.md, section 0a): an item is a type "<base>:<tier>:<variant>", for example
## "cannon_m:3:long". No seed and no hidden value: two of the same type are the same thing and stack. The block is the
## socket, the item what sits on it; an anchor without one is the grey standard part. Where things can be had is the
## table `regions`, which shops, loot and crafting read on their own.

const RARITY_PATH := "res://data/items/rarity.json"
const VARIANT_PATH := "res://data/items/variants.json"
const TIERS := 5
## The only variant of a grey item.
const STANDARD := "standard"
## The variant of the parts that only the relics hold (`Signals`): purple, one base per family, in no list and no source.
const RELIC := "relic"

const SOURCES: Array[String] = ["shop", "drop", "wreck", "craft"]
const LOWER_IS_BETTER: Array[String] = ["reload_s", "lock_s", "delay_s", "collapse_s", "spread_deg", "mass"]
const STAT_NAME := {"amount": "damage", "rate": "fire rate", "speed": "shot speed", "spread_deg": "spread",
	"range_m": "range", "turn_deg": "turn rate", "beam_radius": "beam width", "pierce": "armor pierce",
	"reload_s": "reload time", "lock_s": "lock time", "missile_hp": "missile health", "missile_turn_deg": "missile turning",
	"prox_m": "fuse radius", "vs_ships": "damage to ships", "capacity": "shield capacity", "regen": "recharge rate",
	"delay_s": "recharge delay", "collapse_s": "collapse time", "thrust": "thrust", "accel": "acceleration", "mass": "mass",
	"max_speed": "top speed", "hp": "hit points", "units": "cargo space", "mining": "ore per second", "output": "energy output",
	"salvo": "salvo", "impulse": "impact"}

static var _rarity: Dictionary = {}
static var _variants: Dictionary = {}
static var _cache: Dictionary = {}


static func _read(path: String) -> Dictionary:
	var f := FileAccess.open(path, FileAccess.READ)
	if f != null:
		var parsed: Variant = JSON.parse_string(f.get_as_text())
		if parsed is Dictionary:
			return parsed as Dictionary
	push_error("Items: cannot read " + path)
	return {}


static func _data() -> Dictionary:
	if _rarity.is_empty():
		_rarity = _read(RARITY_PATH)
		_variants = _read(VARIANT_PATH)
	return _rarity


static func _tier(tier: int) -> Dictionary:
	return (_data()["tiers"] as Array)[clampi(tier, 0, TIERS - 1)] as Dictionary


static func _info(base: String) -> Dictionary:
	return (_data()["bases"] as Dictionary).get(base, {}) as Dictionary


static func _family(family: String) -> Dictionary:
	_data()
	return (_variants["families"] as Dictionary).get(family, {}) as Dictionary


static func _material(key: String) -> Dictionary:
	return (_data()["materials"] as Dictionary).get(key, {}) as Dictionary


# --- catalogue -----------------------------------------------------------------------------

## Every base an item can have, in table order.
static func bases() -> Array[String]:
	var out: Array[String] = []
	for b: String in _data()["bases"] as Dictionary:
		out.append(b)
	return out


## Bases that have a place in the data but no block yet (reactors): {base: {name, family}}.
static func later() -> Dictionary:
	return _data()["later"] as Dictionary


static func family_of(base: String) -> String:
	return _info(base).get("family", "") as String


static func base_name(base: String) -> String:
	return _info(base).get("name", base) as String


## The block an item of `base` sits on, 0 for an unknown base.
static func block_of(base: String) -> int:
	var n := _info(base).get("block", "") as String
	return Blocks.id_by_name(n) if n != "" else 0


## The block whose items `block_id` takes: the plain laser of the starter ship takes those of the small laser mount.
static func _slot_of(block_id: int) -> int:
	return Blocks.LASER_M if block_id == Blocks.LASER else block_id


## Every block that takes items, in table order.
static func blocks() -> Array[int]:
	var out: Array[int] = []
	for b in bases():
		var block := block_of(b)
		if block > 0 and not out.has(block):
			out.append(block)
			if block == Blocks.LASER_M:
				out.append(Blocks.LASER)
	return out


## Bases that fit block `block_id` (a laser block takes a gun laser or a mining laser).
static func bases_for_block(block_id: int) -> Array[String]:
	var out: Array[String] = []
	var slot := _slot_of(block_id)
	for b in bases():
		if block_of(b) == slot:
			out.append(b)
	return out


## Whether item `id` goes onto a part of block `block_id`.
static func fits(id: String, block_id: int) -> bool:
	return is_item(id) and block_id > 0 and block_of(parse(id)["base"] as String) == _slot_of(block_id)


## The weapon def behind `base`, null for components.
static func weapon_def(base: String) -> WeaponDef:
	var id := _info(base).get("def", "") as String
	return Weapons.get_def(id) if id != "" else null


# --- types ---------------------------------------------------------------------------------

## The variants `base` comes in above grey, in table order. A variant whose gain would do nothing on this weapon (a
## shorter lock without a lock, one more missile on a torpedo) is not made.
static func variants(base: String) -> Array[String]:
	var out: Array[String] = []
	var all := _family(family_of(base)).get("variants", {}) as Dictionary
	for v: String in all:
		var useful := false
		for key: String in (all[v] as Dictionary)["gain"] as Dictionary:
			useful = useful or _applies(base, key)
		if useful:
			out.append(v)
	return out


## Whether stat `key` of `base` can be changed: a weapon without spread, lock or pierce has nothing to scale, and only
## S and M launchers take more missiles.
static func _applies(base: String, key: String) -> bool:
	if key == "salvo":
		return _info(base).get("size", "") != "L"
	var def := weapon_def(base)
	if def == null:
		return true
	var v: Variant = def.get(key)
	return v == null or (v as float) > 0.0


## {gain, price} of a variant of `base`; the relic's stands apart from those that are made.
static func _variant_row(base: String, variant: String) -> Dictionary:
	var family := _family(family_of(base))
	return (family[RELIC] if variant == RELIC else (family["variants"] as Dictionary)[variant]) as Dictionary


static func _has_relic(base: String) -> bool:
	return (_family(family_of(base)).get(RELIC, {}) as Dictionary).get("base", "") == base


## "" when there is no such type.
static func make_id(base: String, tier: int, variant: String = STANDARD) -> String:
	if _info(base).is_empty() or tier < 0 or tier >= TIERS:
		return ""
	if variant == RELIC:
		if tier != TIERS - 1 or not _has_relic(base):
			return ""
	elif (variant != STANDARD) if tier == 0 else not variants(base).has(variant):
		return ""
	return "%s:%d:%s" % [base, tier, variant]


## {base, tier, variant}, {} for anything that is not the id of a type.
static func parse(id: String) -> Dictionary:
	var parts := id.split(":")
	if parts.size() != 3 or not parts[1].is_valid_int():
		return {}
	var tier := parts[1].to_int()
	if make_id(parts[0], tier, parts[2]) != id:
		return {}
	return {"base": parts[0], "tier": tier, "variant": parts[2]}


static func is_item(id: String) -> bool:
	return not parse(id).is_empty()


## The yellow variant `faction` sells of `base`, "" when it sells none.
static func faction_variant(base: String, faction: String) -> String:
	_data()
	return ((_variants["faction_yellow"] as Dictionary).get(faction, {}) as Dictionary).get(base, "") as String


## What purple adds to `base`: {name, text, fields {key: factor}, add {key: amount}, later}, {} when its family has
## none. A `later` signature needs a state of its own: it is data only and said nowhere.
static func signature(base: String) -> Dictionary:
	var sig := _family(family_of(base)).get("signature", {}) as Dictionary
	if sig.is_empty():
		return {}
	var add := sig.get("add", {}) as Dictionary
	for key: String in add:
		if not _applies(base, key):
			return {}
	return {"name": sig["name"], "text": sig["text"], "fields": sig.get("fields", {}), "add": add,
		"later": sig.get("later", false)}


# --- numbers -------------------------------------------------------------------------------

static func lower_is_better(key: String) -> bool:
	return LOWER_IS_BETTER.has(key)


static func _scale(mod: ItemMod, key: String, factor: float) -> void:
	mod.factors[key] = mod.mult(key) * factor


## The mod of a type, cached per id; grey and anything that is no item give `ItemMod.NONE`. The tier lifts the main
## stat of the family, the variant adds its gain and takes its price, which a higher tier softens.
static func derive(id: String) -> ItemMod:
	var hit := _cache.get(id) as ItemMod
	if hit != null:
		return hit
	var item := parse(id)
	if item.is_empty() or item["tier"] == 0:
		return ItemMod.NONE
	var base := item["base"] as String
	var tier := item["tier"] as int
	var family := _family(family_of(base))
	var variant := _variant_row(base, item["variant"] as String)
	var mod := ItemMod.new()
	_scale(mod, family["main"] as String, _tier(tier)["main"] as float)
	var gain := variant["gain"] as Dictionary
	for key: String in gain:
		if not _applies(base, key):
			continue
		if key == "salvo":
			mod.adds[key] = mod.add(key) + (gain[key] as float)
		else:
			_scale(mod, key, 1.0 + (gain[key] as float))
	var price := variant["price"] as Dictionary
	for key: String in price:
		if _applies(base, key):
			_scale(mod, key, 1.0 + (price[key] as float) * (_tier(tier)["drawback"] as float))
	var sig := signature(base) if tier == TIERS - 1 else {}
	if not sig.is_empty() and not (sig["later"] as bool):
		for key: String in sig["fields"] as Dictionary:
			_scale(mod, key, (sig["fields"] as Dictionary)[key] as float)
		for key: String in sig["add"] as Dictionary:
			mod.adds[key] = mod.add(key) + ((sig["add"] as Dictionary)[key] as float)
	_cache[id] = mod
	return mod


## What the tier caps measure: effective dps of a weapon, shield capacity weighted with its recharge, thrust, cargo
## space or ore per second, as a factor on grey.
static func composite(base: String, mod: ItemMod) -> float:
	var out := 1.0
	var weights := _family(family_of(base)).get("composite", {}) as Dictionary
	for key: String in weights:
		out *= pow(mod.mult(key), weights[key] as float)
	var def := weapon_def(base)
	if def != null and def.salvo > 0:
		out *= (def.salvo + mod.add("salvo")) / def.salvo
	return out


# --- names and text ------------------------------------------------------------------------

static func tier_name(tier: int) -> String:
	return _tier(tier)["name"] as String


static func tier_color(tier: int) -> Color:
	return Color(_tier(tier)["color"] as String)


## Pips beside the colour, so the order reads without it: 0 (grey) to 4 (purple).
static func pips(tier: int) -> int:
	return clampi(tier, 0, TIERS - 1)


## "Yellow ••"
static func tier_label(tier: int) -> String:
	var n := pips(tier)
	return tier_name(tier) if n == 0 else "%s %s" % [tier_name(tier), "•".repeat(n)]


## "Red Cannon M, Breach"
## "Red Cannon M, long"
static func title(id: String) -> String:
	var item := parse(id)
	if item.is_empty():
		return id
	var out := "%s %s" % [tier_name(item["tier"] as int), base_name(item["base"] as String)]
	var variant := item["variant"] as String
	return out if variant == STANDARD else "%s, %s" % [out, variant]


## The display name of anything that can lie in a hold: goods, kits, scan data, mission cargo, materials and items.
static func name_of(key: String) -> String:
	if is_item(key):
		return title(key)
	var own := _material(key).get("name", "") as String
	if own != "":
		return own
	return Economy.ITEM_NAME.get(key, Economy.KIT_NAME.get(key, key)) as String


static func _percent(factor: float) -> String:
	return "%+d %%" % roundi((factor - 1.0) * 100.0)


## Tooltip lines: the tier, then the gain and the price of the variant as written, then a purple signature. Gain and
## price are said apart from the tier, so the price is never hidden behind it.
static func lines(id: String) -> Array[String]:
	var out: Array[String] = []
	var item := parse(id)
	if item.is_empty() or item["tier"] == 0:
		out.append("No bonus")
		return out
	var base := item["base"] as String
	var tier := item["tier"] as int
	var family := _family(family_of(base))
	var variant := _variant_row(base, item["variant"] as String)
	out.append("%s %s from tier" % [_percent(_tier(tier)["main"] as float), STAT_NAME[family["main"]] as String])
	for side: String in ["gain", "price"]:
		var softer := 1.0 if side == "gain" else _tier(tier)["drawback"] as float
		var row := variant[side] as Dictionary
		for key: String in row:
			if not _applies(base, key):
				continue
			var label := STAT_NAME.get(key, key) as String
			if key == "salvo":
				out.append("%+d %s" % [roundi(row[key] as float), label])
			else:
				out.append("%s %s" % [_percent(1.0 + (row[key] as float) * softer), label])
	var sig := signature(base) if tier == TIERS - 1 else {}
	if not sig.is_empty() and not (sig["later"] as bool):
		out.append(sig["text"] as String)
	return out


## Rows for two items of the same base ([] otherwise): {key, label, a, b (factors, or the amounts added), text_a,
## text_b, better}, where `better` is 1 when `a` wins, -1 when `b` does and 0 when they are equal.
static func compare(a: String, b: String) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var base := parse(a).get("base", "") as String
	if base == "" or base != (parse(b).get("base", "") as String):
		return out
	var ma := derive(a)
	var mb := derive(b)
	var keys: Array[String] = [_family(family_of(base))["main"] as String]
	for mod: ItemMod in [ma, mb]:
		for key: String in mod.factors.keys() + mod.adds.keys():
			if not keys.has(key):
				keys.append(key)
	for key in keys:
		var added := ma.adds.has(key) or mb.adds.has(key)
		var fa := ma.add(key) if added else ma.mult(key)
		var fb := mb.add(key) if added else mb.mult(key)
		var better := 0 if is_equal_approx(fa, fb) else (1 if (fa < fb) == lower_is_better(key) else -1)
		out.append({"key": key, "label": STAT_NAME.get(key, key) as String, "a": fa, "b": fb,
			"text_a": "%+d" % roundi(fa) if added else _percent(fa), "text_b": "%+d" % roundi(fb) if added else _percent(fb),
			"better": better})
	return out


# --- price, volume and making --------------------------------------------------------------

## Base value in credits of an item (the kit price of the block times the tier) or of a material, else 0.
static func value_cr(key: String) -> int:
	var item := parse(key)
	if item.is_empty():
		return _material(key).get("value", 0) as int
	return roundi(Trade.kit_price(block_of(item["base"] as String)) * (_tier(item["tier"] as int)["value"] as float))


## Hold units one loose item or material takes, else 0.
static func volume(key: String) -> int:
	var item := parse(key)
	if item.is_empty():
		return _material(key).get("volume", 0) as int
	return _info(item["base"] as String).get("volume", 0) as int


## Goods and materials for making `id` in a workshop, {key: amount}: what the grey part costs to place, plus what the
## tier asks, scaled by the size of the base. {} for anything that is no item.
static func bill(id: String) -> Dictionary:
	var item := parse(id)
	if item.is_empty():
		return {}
	var base := item["base"] as String
	var out := Economy.cost_of(block_of(base)).duplicate()
	var scale := (_data()["bill_scale"] as Dictionary)[_info(base)["size"]] as float
	var extra := _tier(item["tier"] as int)["bill"] as Dictionary
	for key: String in extra:
		out[key] = (out.get(key, 0.0) as float) + ceilf((extra[key] as float) * scale - 0.0001)
	return out


## What taking `id` apart gives back: half of its bill, rounded down.
static func scrap(id: String) -> Dictionary:
	var out := {}
	var full := bill(id)
	for key: String in full:
		var half := floorf((full[key] as float) * 0.5)
		if half > 0.0:
			out[key] = half
	return out


# --- drops ---------------------------------------------------------------------------------

## {chance, weights per tier, extra rolls} of a killed class ("fighter" .. "capital", "nest_boss").
static func drop_row(row: String) -> Dictionary:
	return (_data()["drops"] as Dictionary).get(row, {}) as Dictionary


## The row a kill of `class_id` uses in `ring`: one up from ring 3, two from ring 5, capital at most.
static func row_for(class_id: String, ring: int) -> String:
	var ladder := _data()["drop_ladder"] as Array
	var at := ladder.find(class_id)
	if at < 0:
		return class_id
	for r: float in _data()["drop_shift_rings"] as Array:
		if ring >= int(r):
			at += 1
	return ladder[mini(at, ladder.size() - 1)] as String


## Highest tier that drops in `ring`.
static func max_drop_tier(ring: int) -> int:
	for tier in range(TIERS - 1, 0, -1):
		if _source_allows(tier, ring, "drop"):
			return tier
	return 0


## Tier of one drop from `row`. With a `ring` it never goes above what that ring gives.
static func drop_tier(rng: RandomNumberGenerator, row: String, ring := -1) -> int:
	var weights := drop_row(row).get("weights", []) as Array
	var total := 0.0
	for w: float in weights:
		total += w
	var x := rng.randf() * total
	var tier := 0
	for i in weights.size():
		x -= weights[i] as float
		if x < 0.0:
			tier = i
			break
	return tier if ring < 0 else mini(tier, max_drop_tier(ring))


# --- where ---------------------------------------------------------------------------------

## The "where" table: {bases, factions ([] = every region), rings [from, to]}. It holds for shops, drops and wrecks;
## which tiers a source gives from which ring is `source_rings`. Crafting is bound to no region.
static func regions() -> Array:
	return _data()["where"] as Array


static func band(ring: int) -> String:
	return "rim" if ring <= 2 else ("middle" if ring <= 4 else "outer")


static func _source_allows(tier: int, ring: int, source: String) -> bool:
	var row := (_data()["source_rings"] as Array)[clampi(tier, 0, TIERS - 1)] as Dictionary
	return row.has(source) and ring >= (row[source] as int)


## Whether the type `id` can be had from `source` in a system of `faction` ("" = nobody's) in `ring`. A yard sells
## yellow only in the variant of its faction; the standing that asks for is the shop's to check.
static func available(id: String, faction: String, ring: int, source: String) -> bool:
	var item := parse(id)
	if item.is_empty() or item["variant"] == RELIC or not _source_allows(item["tier"] as int, ring, source):
		return false
	if source == "craft":
		return true
	var base := item["base"] as String
	if source == "shop" and item["tier"] == 2 and faction_variant(base, faction) != item["variant"]:
		return false
	for rule: Dictionary in regions():
		var rings := rule["rings"] as Array
		var factions := rule["factions"] as Array
		if (rule["bases"] as Array).has(base) and (factions.is_empty() or factions.has(faction)) \
				and ring >= (rings[0] as int) and ring <= (rings[1] as int):
			return true
	return false


## Every type of `tier` a region offers from `source`: the list a shop or a loot roll picks from.
static func pool(faction: String, ring: int, source: String, tier: int) -> Array[String]:
	var out: Array[String] = []
	for b in bases():
		var all := variants(b)
		if tier == 0:
			all.assign([STANDARD])
		for v in all:
			var id := make_id(b, tier, v)
			if available(id, faction, ring, source):
				out.append(id)
	return out


static func _faction_names(ids: Array) -> String:
	var names: Array[String] = []
	for id: String in ids:
		var f := Factions.get_def(id)
		names.append(f.display_name if f != null else id.capitalize())
	return " and ".join(names)


static func _ring_text(from: int, to: int, last: int) -> String:
	if to < last:
		return " in ring %d" % from if from == to else " in rings %d to %d" % [from, to]
	return " from ring %d" % from if from > 0 else ""


## Readable lines for a tooltip: "Sold by Shipwrights from ring 4".
static func sources(id: String) -> Array[String]:
	var out: Array[String] = []
	var item := parse(id)
	if item.is_empty():
		return out
	var base := item["base"] as String
	var tier := item["tier"] as int
	if item["variant"] == RELIC:
		out.append("Found at a relic, nowhere else")
		return out
	var verbs := {"shop": "Sold", "drop": "Dropped", "wreck": "Found in wrecks"}
	var row := (_data()["source_rings"] as Array)[tier] as Dictionary
	for rule: Dictionary in regions():
		if not (rule["bases"] as Array).has(base):
			continue
		var rings := rule["rings"] as Array
		for source: String in verbs:
			if not row.has(source):
				continue
			var from := maxi(rings[0] as int, row[source] as int)
			var to := rings[1] as int
			if from > to:
				continue
			var factions := rule["factions"] as Array
			var standing := ""
			if source == "shop" and tier == 2:
				factions = _sellers(base, item["variant"] as String, factions)
				if factions.is_empty():
					continue
				standing = " at friendly standing"
			var who := ""
			if not factions.is_empty():
				who = (" of " if source == "wreck" else " by ") + _faction_names(factions)
			var tail := who + standing + _ring_text(from, to, Galaxy.RING_COUNT - 1)
			out.append("%s%s" % [verbs[source], tail if tail != "" else " everywhere"])
	if row.has("craft"):
		out.append(_tier(tier)["made"] as String)
	return out


## The factions among `among` ([] = all) that sell `variant` of `base` in yellow.
static func _sellers(base: String, variant: String, among: Array) -> Array:
	var out: Array = []
	for f in Factions.all():
		if (among.is_empty() or among.has(f.id)) and faction_variant(base, f.id) == variant:
			out.append(f.id)
	return out
