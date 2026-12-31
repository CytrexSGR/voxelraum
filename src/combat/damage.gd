class_name Damage
## The damage matrix (docs/plan-combat-2.md, decision 1): three damage types, three layers, one table.
## "Lasers break shields, cannons break armour, missiles wreck what is behind - and can be shot down."
## Each of BEAM, KINETIC and EXPLOSIVE is strong (x1.5) against exactly one of shield / armour / hull and
## weak (x0.5) against at most one. RAM is today's collision path: it passes through shields.

enum Type { BEAM, KINETIC, EXPLOSIVE, RAM }
enum Layer { SHIELD, ARMOR, HULL, ROCK }

## Rows = Type, columns = Layer. -1 in the rock column: the caller decides (`combat_vs_rock`, mining 1.0).
const MULT := [
	[1.5, 0.5, 1.0, -1.0],
	[0.5, 1.5, 1.0, 0.5],
	[1.0, 1.0, 1.5, 1.0],
	[0.0, 1.0, 1.0, 1.0],
]

static var _cache: Dictionary = {}


## Layer a cell of block `id` belongs to: ARMOR for `Blocks.ARMOR_IDS`, ROCK for CLASS_ROCK, else HULL.
static func layer_of(id: int) -> int:
	if Blocks.is_armor(id):
		return Layer.ARMOR
	if id > 0 and id < Blocks.COUNT and Blocks.CLASS[id] == Blocks.CLASS_ROCK:
		return Layer.ROCK
	return Layer.HULL


## Multiplier of damage type `dtype` against `layer`; the rock column's -1 entries become `rock_mult`.
static func mult(dtype: int, layer: int, rock_mult: float = 1.0) -> float:
	var m: float = ((MULT[dtype] as Array)[layer]) as float
	return rock_mult if m < 0.0 else m


## Multiplier per block id (air = 0) for `dtype`, cached per (dtype, rock_mult).
static func cell_mults(dtype: int, rock_mult: float) -> PackedFloat32Array:
	var key := "%d:%f" % [dtype, rock_mult]
	if _cache.has(key):
		return _cache[key] as PackedFloat32Array
	var out := PackedFloat32Array()
	out.resize(Blocks.COUNT)
	for id in range(1, Blocks.COUNT):
		out[id] = mult(dtype, layer_of(id), rock_mult)
	_cache[key] = out
	return out


## The same table as doubles, for the voxel loops (no float32 rounding of the caller's rock multiplier).
static func cell_mults64(dtype: int, rock_mult: float) -> PackedFloat64Array:
	var key := "d%d:%f" % [dtype, rock_mult]
	if _cache.has(key):
		return _cache[key] as PackedFloat64Array
	var out := PackedFloat64Array()
	out.resize(Blocks.COUNT)
	for id in range(1, Blocks.COUNT):
		out[id] = mult(dtype, layer_of(id), rock_mult)
	_cache[key] = out
	return out
