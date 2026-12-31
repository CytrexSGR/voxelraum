class_name Teams
## Team ids and the hostility predicate (docs/plan-faction-sim.md decision 8). Team 0 is the player side (and every
## independent or unowned ship), 1 the pirates, builder factions follow from 2 in `Factions.builders()` order.
## `hostile` is `a != b` until the world director installs the relation function; every "is this hostile" site of
## the combat code asks here, so nothing changes while nothing is installed.

const PLAYER := 0
const PIRATES := 1
const FIRST_FACTION := 2
## Player sides that fight each other (mp/duel.gd): each on a number of its own from here, hostile to every other team.
const FIRST_SIDE := 100

static var _fn := Callable()


## "" -> PLAYER, "pirates" -> PIRATES, builder -> 2 + index in `Factions.builders()`, anything else PLAYER.
static func of_faction(faction_id: String) -> int:
	if faction_id == "":
		return PLAYER
	var def := Factions.get_def(faction_id)
	if def == null:
		return PLAYER
	if def.hostile:
		return PIRATES
	var i := 0
	for b in Factions.builders():
		if b.id == faction_id:
			return FIRST_FACTION + i
		i += 1
	return PLAYER


## Inverse of `of_faction`; PLAYER -> "" (the player side has no faction), unknown teams -> "".
static func faction_of(team: int) -> String:
	if team == PIRATES:
		var p := Factions.pirates()
		return p.id if p != null else "pirates"
	if team >= FIRST_FACTION:
		var b := Factions.builders()
		if team - FIRST_FACTION < b.size():
			return b[team - FIRST_FACTION].id
	return ""


## True when `a` and `b` are two different player sides: the only case in which one seat's ship may attack another's.
static func rival_sides(a: int, b: int) -> bool:
	return a >= FIRST_SIDE and b >= FIRST_SIDE and a != b


static func hostile(a: int, b: int) -> bool:
	if _fn.is_valid():
		return _fn.call(a, b) as bool
	return a != b


## `fn(a: int, b: int) -> bool`, set by WorldDirector.
static func install(fn: Callable) -> void:
	_fn = fn


static func installed() -> bool:
	return _fn.is_valid()


static func reset() -> void:
	_fn = Callable()
