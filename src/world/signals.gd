class_name Signals
## Signals and relics (docs/plan-sandbox-9-signals.md): what comes and goes in the systems, the five places that exist once,
## the chart pieces and the rumours. Everything that is there comes from the galaxy seed, the system and the world time, so
## nothing is drawn from the simulation; `GameState.finds` keeps only what the player did and knows, optional in a save:
## {"done": {signal id: t}, "part": {signal id: what is left}, "pieces": {relic: 0..3}, "relics": {relic: t found},
## "read": {relic: one bit per spot read}, "rumours": {system: signal id}, "sold": {station id: epoch},
## "open": {relic: goods of its crates still out there}, "lore": {line id: t} (`Lore`)}. Keys are strings, numbers may
## come back as floats. What stands there in space is `SignalSites`'; in a match it asks for nothing.

const KINDS := ["cache", "derelict", "distress", "rock", "box"]
## World seconds of an epoch, and how long a signal is there from its start on.
const EPOCH_S := 10800
const STAYS_MIN := Vector2i(100, 170)
## Ring -> the share of systems that hold one in an epoch.
const CHANCE: Array[float] = [0.0, 0.30, 0.30, 0.40, 0.40, 0.50, 0.50]
const TRAP_SHARE := 0.25
## Metres from the arrival point.
const SIGNAL_M := Vector2(1500.0, 3500.0)
const RELIC_M := Vector2(2000.0, 4000.0)
const RELIC_RINGS := 3
const SPOTS := 3
const PIECES := 3
const RUMOUR_HOPS := 4
## Per ring of the signal named.
const RUMOUR_CR := 200
const PIECE_CR := 1500
const PIECE_SHARE := 0.2
const SALT := 0x51647
const CACHE_MAX := 4096
## Metres round a relic's middle that its parts reach, rounded up (`RelicShape`, which is not built for the rules).
const RELIC_REACH_M := 380.0

const RELICS: Array[Dictionary] = [   # what they say stands beside their shapes: `RelicShape.LINES`
	{"name": "The Long Ark", "part": "shield_l:4:relic"},
	{"name": "The Drowned Yard", "part": "cargo_l:4:relic"},
	{"name": "The Choir", "part": "laser_l:4:relic"},
	{"name": "The Anvil", "part": "rail_l:4:relic"},
	{"name": "The First Gate", "part": "thruster_l:4:relic"},
]

## How many system defs were built for places; the tests count it.
static var described := 0
## Galaxy seed -> [{"system", "pos", "yaw"}] of the five relics.
static var _relics_of: Dictionary = {}
## "seed:system:epoch:what is in the way" -> the signal's place, Vector3.INF for none.
static var _places: Dictionary = {}
## "seed:relic:what is his there" -> where a relic stands that had to give way to him.
static var _moved: Dictionary = {}


static func forget() -> void:
	_relics_of.clear()
	_places.clear()
	_moved.clear()


# --- signals -------------------------------------------------------------------------------------

## Seconds by which the epochs of `system` are ahead, so that not all change at once.
static func shift_of(galaxy: Galaxy, system: int) -> int:
	return posmod(Galaxy.mix(Galaxy.mix(galaxy.seed, SALT), system), EPOCH_S)


static func epoch_of(state: GameState, system: int) -> int:
	return floori((state.world_time + shift_of(state.galaxy, system)) / EPOCH_S)


## The signal in `system` now, {} for none: {"id", "system", "kind", "ring", "pos": Vector3, "seed", "until": world time,
## "trap": bool}.
static func at(state: GameState, system: int) -> Dictionary:
	prune(state)
	var out := _roll(state, system)
	if out.is_empty():
		return out
	var held := left(state, out["id"] as String)
	# Once something stood there it stays where it was (`SignalSites`), whatever was built since.
	var pos := GridCodec.vec_from(held["pos"], Vector3.INF) if held.has("pos") else _place(state, system, out["seed"] as int)
	if pos == Vector3.INF:
		return {}
	out["pos"] = pos
	return out


## `at` without the place: cheap, no system is built for it.
static func _roll(state: GameState, system: int) -> Dictionary:
	if not state.shared.is_empty() or system == state.galaxy.home_id or system < 0 or system >= state.galaxy.systems.size():
		return {}
	var ring := state.galaxy.get_system(system).ring
	var epoch := epoch_of(state, system)
	var rng := Galaxy.make_rng(Galaxy.mix(Galaxy.mix(Galaxy.mix(state.galaxy.seed, SALT + 1), system), epoch))
	if rng.randf() >= CHANCE[clampi(ring, 0, CHANCE.size() - 1)]:
		return {}
	var until := float(epoch * EPOCH_S - shift_of(state.galaxy, system) + rng.randi_range(STAYS_MIN.x, STAYS_MIN.y) * 60)
	if state.world_time >= until:
		return {}
	var id := "g%d_%d" % [system, epoch]
	if (state.finds.get("done", {}) as Dictionary).has(id):
		return {}
	var kind := KINDS[rng.randi() % KINDS.size()] as String
	# Drawn always, so that the pace moves nothing else.
	var other := rng.randi() % (KINDS.size() - 1)
	var trap := rng.randf() < TRAP_SHARE
	if kind == "distress" and (Settings.raid_pace == "off" or Settings.raid_pace == "call"):
		kind = KINDS.filter(func(k: String) -> bool: return k != "distress")[other] as String
	return {"id": id, "system": system, "kind": kind, "ring": ring, "seed": rng.randi(), "until": until,
			"trap": trap and kind == "distress"}


## A free spot for the signal, clear of what stands there for good and of what he and the factions built.
static func _place(state: GameState, system: int, signal_seed: int) -> Vector3:
	var own := _own_things(state, system)
	var others: Array[Vector3] = []
	for site in FactionSites.list(state) + FactionSites.finished(state):
		if (site["system"] as int) == system:
			others.append(site["pos"] as Vector3)
	var relic := _relic_row(state.galaxy, system)
	if relic >= 0:
		others.append(_relic_pos(state, relic))
	var taken: Array[Vector3] = others.duplicate()
	for e in own:
		taken.append(e["pos"] as Vector3)
	var key := "%d:%d:%d:%s" % [state.galaxy.seed, system, signal_seed, str(taken)]
	if not _places.has(key):
		if _places.size() >= CACHE_MAX:
			_places.clear()
		_places[key] = _free_spot(_describe(state.galaxy, system), Galaxy.make_rng(signal_seed), SIGNAL_M, own, others)
	return _places[key] as Vector3


## His outposts and great works in `system`, each with its "pos".
static func _own_things(state: GameState, system: int) -> Array[Dictionary]:
	var out := Outposts.entries_in(state, system)
	for w in state.works:
		if (w["system"] as int) == system:
			out.append({"pos": GridCodec.vec_from(w["pos"])})
	return out


static func _describe(galaxy: Galaxy, system: int) -> SystemDef:
	described += 1
	return SystemContent.describe(galaxy.get_system(system), galaxy)


## `FactionSites._spot` round the arrival point: `within` metres from it, Vector3.INF when none was found.
static func _free_spot(def: SystemDef, rng: RandomNumberGenerator, within: Vector2, own: Array[Dictionary],
		others: Array[Vector3]) -> Vector3:
	var lanes := FactionSites.lanes_of(def)
	for i in FactionSites.SPOT_TRIES:
		var angle := rng.randf() * TAU
		var d := rng.randf_range(within.x + 1.0, within.y - 1.0)
		var y := rng.randf_range(-150.0, 150.0)
		var h := sqrt(d * d - y * y)
		var pos := def.arrival + Vector3(cos(angle) * h, y, sin(angle) * h)
		if FactionSites._free(pos, def, lanes, own, others):
			return pos
	return Vector3.INF


## Used up: gone for this epoch.
static func finish(state: GameState, id: String) -> void:
	_put(state, "done", id, state.world_time)
	(state.finds.get("part", {}) as Dictionary).erase(id)
	prune(state)


## Half done: `left` is what is still there, JSON-safe.
static func keep(state: GameState, id: String, left_over: Dictionary) -> void:
	_put(state, "part", id, left_over.duplicate(true))
	prune(state)


static func left(state: GameState, id: String) -> Dictionary:
	return ((state.finds.get("part", {}) as Dictionary).get(id, {}) as Dictionary).duplicate(true)


## Drops what belongs to an epoch that is over.
static func prune(state: GameState) -> void:
	for key: String in ["done", "part", "rumours"]:
		if not state.finds.has(key):
			continue
		var rows := state.finds[key] as Dictionary
		for k: String in rows.keys():
			var id := rows[k] as String if key == "rumours" else k
			var system := id.substr(1).get_slice("_", 0).to_int()
			if system < 0 or system >= state.galaxy.systems.size() or id.get_slice("_", 1).to_int() < epoch_of(state, system):
				rows.erase(k)
		if rows.is_empty():
			state.finds.erase(key)


static func _put(state: GameState, key: String, k: String, value: Variant) -> void:
	(state.finds.get_or_add(key, {}) as Dictionary)[k] = value


static func _value(state: GameState, key: String, k: String, fallback: Variant) -> Variant:
	return (state.finds.get(key, {}) as Dictionary).get(k, fallback)


# --- relics --------------------------------------------------------------------------------------

## The five places, by the galaxy's seed alone: nothing he or anybody does moves them.
static func _relic_places(galaxy: Galaxy) -> Array:
	if _relics_of.has(galaxy.seed):
		return _relics_of[galaxy.seed] as Array
	var lairs := Warlords._lairs(galaxy)
	var may: Array[int] = []
	for s in galaxy.systems:
		if s.ring >= RELIC_RINGS and s.id != galaxy.home_id and not lairs.has(s.id):
			may.append(s.id)
	var rng := Galaxy.make_rng(Galaxy.mix(galaxy.seed, SALT + 2))
	var out: Array = []
	var shut := {}   # taken, or next to one that is
	for i in Warlords._order(Galaxy.mix(galaxy.seed, SALT + 3), may.size()):
		var system := may[i]
		if out.size() == RELICS.size():
			break
		if shut.has(system):
			continue
		var none: Array[Dictionary] = []
		var pos := _free_spot(_describe(galaxy, system), rng, RELIC_M, none, [])
		if pos == Vector3.INF:
			continue
		out.append({"system": system, "pos": pos, "yaw": snappedf(rng.randf_range(-PI, PI), 0.001)})
		shut[system] = true
		for l in galaxy.links_of(system):
			shut[galaxy.other_end(l, system)] = true
	_relics_of[galaxy.seed] = out
	return out


## Where relic `i` stands: its place by the seed, or, when something of his stands there already (an old save), the next
## free spot by the same rule, as far from his as from a station.
static func _relic_pos(state: GameState, i: int) -> Vector3:
	var p := _relic_places(state.galaxy)[i] as Dictionary
	var system := p["system"] as int
	var mine: Array[Vector3] = []
	for e in _own_things(state, system):
		mine.append(e["pos"] as Vector3)
	if _clear_of(p["pos"] as Vector3, mine):
		return p["pos"] as Vector3
	var key := "%d:%d:%s" % [state.galaxy.seed, i, str(mine)]
	if not _moved.has(key):
		var def := _describe(state.galaxy, system)
		var lanes := FactionSites.lanes_of(def)
		var rng := Galaxy.make_rng(Galaxy.mix(Galaxy.mix(state.galaxy.seed, SALT + 5), i))
		var none: Array[Dictionary] = []
		var out := p["pos"] as Vector3
		for attempt in FactionSites.SPOT_TRIES:
			var pos := _free_spot(def, rng, RELIC_M, none, [])
			if pos != Vector3.INF and _clear_of(pos, mine):
				out = pos
				break
		_moved[key] = out
	return _moved[key] as Vector3


static func _clear_of(pos: Vector3, mine: Array[Vector3]) -> bool:
	for at in mine:
		if pos.distance_to(at) < FactionSites.STATION_M:
			return false
	return true


## True when something of `radius` metres cannot go to `pos` because a relic stands there.
static func in_the_way(state: GameState, system: int, pos: Vector3, radius: float) -> bool:
	var r := relic_at(state, system)
	return not r.is_empty() and pos.distance_to(r["pos"] as Vector3) < maxf(FactionSites.STATION_M, RELIC_REACH_M + radius)


## The systems that hold a relic: no building site is started in them.
static func relic_systems(galaxy: Galaxy) -> Array[int]:
	var out: Array[int] = []
	for p: Dictionary in _relic_places(galaxy):
		out.append(p["system"] as int)
	return out


static func _relic_row(galaxy: Galaxy, system: int) -> int:
	return relic_systems(galaxy).find(system)


## {"id": "relic_<i>", "index", "name", "system", "ring", "pos", "yaw", "part": item id, "lines": Array[String],
## "charted": bool, "found": bool, "read": int}, in the order of the index. None in the lasting world.
static func relics(state: GameState) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if not state.shared.is_empty():
		return out
	var places := _relic_places(state.galaxy)
	for i in places.size():
		var p := places[i] as Dictionary
		var lines: Array[String] = []
		lines.assign(RelicShape.LINES[i] as Array)
		var k := str(i)
		out.append({"id": "relic_%d" % i, "index": i, "name": RELICS[i]["name"], "system": p["system"],
				"ring": state.galaxy.get_system(p["system"] as int).ring, "pos": _relic_pos(state, i), "yaw": p["yaw"],
				"part": RELICS[i]["part"], "lines": lines, "charted": int(_value(state, "pieces", k, 0) as float) >= PIECES,
				"found": (state.finds.get("relics", {}) as Dictionary).has(k), "read": int(_value(state, "read", k, 0) as float)})
	return out


static func relic_at(state: GameState, system: int) -> Dictionary:
	for r in relics(state):
		if (r["system"] as int) == system:
			return r
	return {}


## The relic a piece would belong to now: the nearest by gates that is neither found nor charted, {} for none.
static func _next_relic(state: GameState) -> Dictionary:
	var hops := GalaxyMap.hops_from(state.galaxy, state.current_system, state.galaxy.systems.size())
	var best := {}
	for r in relics(state):
		if r["charted"] as bool or r["found"] as bool:
			continue
		if best.is_empty() or (hops.get(r["system"], 999) as int) < (hops.get(best["system"], 999) as int):
			best = r
	return best


## One piece more: {"relic": index, "pieces": n, "charted": bool}; {} when none is left to chart.
static func add_piece(state: GameState) -> Dictionary:
	var r := _next_relic(state)
	if r.is_empty():
		return {}
	var k := str(r["index"])
	var n := int(_value(state, "pieces", k, 0) as float) + 1
	_put(state, "pieces", k, n)
	return {"relic": r["index"], "pieces": n, "charted": n >= PIECES}


## He read spot `spot` of relic `index`, in any order; true when it was the last one, which finds the relic.
static func read_spot(state: GameState, index: int, spot: int) -> bool:
	if not state.shared.is_empty() or index < 0 or index >= RELICS.size() or spot < 0 or spot >= SPOTS:
		return false
	var k := str(index)
	var read := int(_value(state, "read", k, 0) as float)
	if read & (1 << spot) != 0:
		return false
	read |= 1 << spot
	_put(state, "read", k, read)
	if read != (1 << SPOTS) - 1:
		return false
	_put(state, "relics", k, state.world_time)
	return true


## The spot of relic `index` he read last: its crates are there.
static func heart(state: GameState, index: int) -> int:
	return clampi(int(_value(state, "heart", str(index), SPOTS - 1) as float), 0, SPOTS - 1)


static func set_heart(state: GameState, index: int, spot: int) -> void:
	_put(state, "heart", str(index), spot)


## The crates of relic `index` that are still out there: one Dictionary of goods each, {} for one he emptied.
static func open_of(state: GameState, index: int) -> Array:
	return (_value(state, "open", str(index), []) as Array).duplicate(true)


## Keeps them; nothing is kept once all are empty.
static func set_open(state: GameState, index: int, crates: Array) -> void:
	if crates.any(func(goods: Dictionary) -> bool: return not goods.is_empty()):
		_put(state, "open", str(index), crates.duplicate(true))
		return
	(state.finds.get("open", {}) as Dictionary).erase(str(index))
	if (state.finds.get("open", {}) as Dictionary).is_empty():
		state.finds.erase("open")


# --- rumours -------------------------------------------------------------------------------------

## What this outpost has to tell in this epoch: {"kind": "signal" | "piece", "price", "system" (-1 for a piece), "left_s",
## "id" of the signal}, {} for none or sold.
static func rumour(state: GameState, station_entry: Dictionary) -> Dictionary:
	if not state.shared.is_empty() or (station_entry.get("kind", -1) as int) != NpcStation.Kind.OUTPOST:
		return {}
	var id := station_entry["id"] as String
	var here := Trade.system_of(id)
	if here < 0:
		return {}
	var epoch := epoch_of(state, here)
	if int(_value(state, "sold", id, -1) as float) == epoch:
		return {}
	var rng := Galaxy.make_rng(Galaxy.mix(Galaxy.mix(Galaxy.mix(state.galaxy.seed, SALT + 4), id.hash()), epoch))
	if rng.randf() < PIECE_SHARE and not _next_relic(state).is_empty():
		return {"kind": "piece", "price": PIECE_CR, "system": -1,
				"left_s": float((epoch + 1) * EPOCH_S - shift_of(state.galaxy, here)) - state.world_time}
	var near := GalaxyMap.hops_from(state.galaxy, here, RUMOUR_HOPS)
	var systems: Array = near.keys()
	systems.erase(here)
	systems.sort()
	while not systems.is_empty():
		var system := systems.pop_at(rng.randi() % systems.size()) as int
		var sig := at(state, system)
		# One he has marked already is nothing to sell him, whoever told it.
		if not sig.is_empty() and _value(state, "rumours", str(system), "") != sig["id"]:
			return {"kind": "signal", "price": RUMOUR_CR * (sig["ring"] as int), "system": system,
					"left_s": (sig["until"] as float) - state.world_time, "id": sig["id"]}
	return {}


## "" or why not. `shown` is the row he was shown: that one is sold, or none.
static func buy_rumour(state: GameState, station_entry: Dictionary, shown := {}) -> String:
	var row := rumour(state, station_entry)
	if not shown.is_empty():
		if shown["kind"] == "piece":
			if row.get("kind", "") != "piece":
				return "That is old news by now"
		else:
			var system_shown := shown["system"] as int
			var held := at(state, system_shown)
			var sold_here := int(_value(state, "sold", station_entry["id"] as String, -1) as float) \
					== epoch_of(state, Trade.system_of(station_entry["id"] as String))
			if sold_here or held.get("id", "") != shown["id"] or _value(state, "rumours", str(system_shown), "") == shown["id"]:
				return "That is old news by now"
			row = shown
	if row.is_empty():
		return "No rumour to hear"
	var price := state.price(row["price"] as int)
	if price > state.credits:
		return "Not enough credits (%d Cr)" % price
	state.credits -= price
	var id := station_entry["id"] as String
	_put(state, "sold", id, epoch_of(state, Trade.system_of(id)))
	if row["kind"] == "piece":
		add_piece(state)
	else:
		var system := row["system"] as int
		_put(state, "rumours", str(system), at(state, system)["id"])
	return ""


## system -> text, for the galaxy map: rumours that still hold, charted and found relics.
static func known(state: GameState) -> Dictionary:
	var out := {}
	if not state.shared.is_empty():
		return out
	prune(state)
	var rumours := state.finds.get("rumours", {}) as Dictionary
	for k: String in rumours:
		var sig := _roll(state, k.to_int())
		if sig.get("id", "") == rumours[k]:
			out[k.to_int()] = "Rumoured signal, %s left" % GalaxyMap.hours_minutes((sig["until"] as float) - state.world_time)
	for r in relics(state):
		if r["found"] as bool:
			out[r["system"]] = r["name"]
		elif r["charted"] as bool:
			out[r["system"]] = "Something old"
	return out


# --- save ----------------------------------------------------------------------------------------

## `finds` of a save: what has the wrong shape is left out, whole numbers are ints again.
static func loaded(v: Variant) -> Dictionary:
	var out := {}
	if not v is Dictionary:
		return out
	for key: String in ["done", "part", "pieces", "relics", "read", "rumours", "sold", "open", "heart", "lore"]:
		var rows: Variant = (v as Dictionary).get(key)
		if not rows is Dictionary:
			continue
		var kept := {}
		for k: Variant in rows as Dictionary:
			var name := str(k)
			var x: Variant = (rows as Dictionary)[k]
			var number := x is float or x is int
			var relic := name.is_valid_int() and name.to_int() >= 0 and name.to_int() < RELICS.size()
			match key:
				"done":
					if number:
						kept[name] = float(x as float)
				"part":
					if x is Dictionary:
						kept[name] = (x as Dictionary).duplicate(true)
				"pieces", "read":
					if number and relic:
						kept[name] = clampi(roundi(x as float), 0, PIECES if key == "pieces" else (1 << SPOTS) - 1)
				"heart":
					if number and relic:
						kept[name] = clampi(roundi(x as float), 0, SPOTS - 1)
				"relics":
					if number and relic:
						kept[name] = float(x as float)
				"rumours":
					if x is String and name.is_valid_int():
						kept[name] = x
				"sold":
					if number:
						kept[name] = roundi(x as float)
				"lore":
					if number and Lore.texts().has(name):
						kept[name] = float(x as float)
				"open":
					if x is Array and relic and (x as Array).all(func(g: Variant) -> bool: return g is Dictionary):
						kept[name] = (x as Array).duplicate(true)
		if not kept.is_empty():
			out[key] = kept
	return out
