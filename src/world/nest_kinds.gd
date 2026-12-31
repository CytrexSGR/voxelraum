class_name NestKinds
## What a pirate nest is: a den, a depot, a gun nest or a breakers' yard. Worked out from the nest's own seed and ring, so
## nothing of it is saved; the simulation counts every nest the same. Rings 0 and 1 have dens only.

enum Kind { DEN, DEPOT, GUNS, YARD }

const SALT := 0x4b494e44
const FROM_RING := 2
## Shares of the kinds from `FROM_RING` on, in the order of `Kind`.
const SHARES: Array[float] = [0.45, 0.2, 0.2, 0.15]
const NAMES: Array[String] = ["Pirate nest", "Pirate depot", "Pirate gun nest", "Breakers' yard"]
## Class of the hull in a yard: up to this ring the small ones, from `BIG_RING` on the large ones, cruisers from
## `CRUISER_RING` on. Each with the builders whose hull the pirates took.
const BIG_RING := 3
const CRUISER_RING := 5
const SMALL_HULLS: Array = [["fighter", "salvagers"], ["corvette", "salvagers"], ["miner", "salvagers"]]
const BIG_HULLS: Array = [["frigate", "shipwrights"], ["freighter", "cranefolk"]]
const CRUISER: Array = ["cruiser", "shipwrights"]
const HULL_SALT := 0x48594c4c


static func of(seed_value: int, ring: int) -> int:
	if ring < FROM_RING:
		return Kind.DEN
	var roll := Galaxy.make_rng(Galaxy.mix(seed_value, SALT)).randf()
	for k in SHARES.size():
		roll -= SHARES[k]
		if roll < 0.0:
			return k
	return Kind.DEN


## The kind a station entry carries (`SystemContent`, "nest"); a den without one.
static func of_entry(entry: Dictionary) -> int:
	return entry.get("nest", Kind.DEN) as int


## What a station is called on the target panel and the maps.
static func title(entry: Dictionary, kind: int, faction_id: String) -> String:
	var nest := of_entry(entry)
	if kind == NpcStation.Kind.NEST and nest != Kind.DEN:
		return NAMES[nest]
	return GalaxyMap.station_label(kind, faction_id)


## The hull that hangs in the yard `entry` of `ring` during this life of the nest: {"station", "class", "faction",
## "seed"}. The same for the same galaxy, yard and respawn time, so it survives a reload and another one hangs there
## after the nest is back.
static func hull_of(state: GameState, entry: Dictionary, ring: int) -> Dictionary:
	var id := entry.get("id", "") as String
	var life := int(state.destroyed_npc.get(id, 0.0) as float)
	var rng := Galaxy.make_rng(Galaxy.mix(Galaxy.mix(Galaxy.mix(state.galaxy.seed, hash(id)), life), HULL_SALT))
	var pool: Array = SMALL_HULLS.duplicate()
	if ring >= BIG_RING:
		pool = BIG_HULLS.duplicate()
		if ring >= CRUISER_RING:
			pool.append(CRUISER)
	var pick := pool[rng.randi() % pool.size()] as Array
	return {"station": id, "class": pick[0], "faction": pick[1], "seed": rng.randi()}
