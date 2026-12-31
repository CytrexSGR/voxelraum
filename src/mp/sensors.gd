class_name Sensors
extends RefCounted
## What a ship can see (docs/plan-mp-stage1.md 3.5, rule MP9): one filter for the HUD markers and for every seat's
## observation. Static, no state. Range is the HUD's marker range for other ships (`Tuning.npc_ship_visible_m`);
## `Tuning.mp_sensor_range_m` is the fallback when that is not set. Rocks are listed by `rocks()`, not by `contacts()`,
## so a field of asteroids never crowds ships out of the nearest-16 cut of an observation.


const ROCK_RANGE_M := 3000.0


## Metres within which `ship` sees other ships, stations, wrecks and debris.
static func range_of(_ship: Variant) -> float:
	var t := Tuning.g()
	return t.npc_ship_visible_m if t.npc_ship_visible_m > 0.0 else t.mp_sensor_range_m


## Metres within which `ship` lists rocks: never less than ROCK_RANGE_M, so the 3 km of the mine intent (plan 1.6) is seen.
static func rock_range_of(ship: Variant) -> float:
	return maxf(range_of(ship), ROCK_RANGE_M)


## The Main a node lives under, null for a node outside any game (holder tests).
static func main_of(n: Node) -> Main:
	var p: Node = n
	while p != null:
		var m := p as Main
		if m != null:
			return m
		p = p.get_parent()
	return null


## The SystemSpace a node lives under, null outside any.
static func system_of(n: Node) -> SystemSpace:
	var p: Node = n
	while p != null:
		var sp := p as SystemSpace
		if sp != null:
			return sp
		p = p.get_parent()
	return null


## World position used for distances: the ship's origin (as the HUD measures), the centre of mass for other bodies.
static func pos_of(b: VoxelBody) -> Vector3:
	if b is Ship or b.grid == null:
		return b.global_position
	return b.com_world()


## The ships the HUD draws markers for: `SystemSpace.ships()` in its order, alive, not `skip_a`/`skip_b`, within
## `range_m` of `from`. The HUD passes the camera position. A wingman has a marker of its own and gets no second one.
static func hud_ships(m: Main, from: Vector3, skip_a: Variant, skip_b: Variant, range_m: float) -> Array[Ship]:
	var out: Array[Ship] = []
	if m == null or m.system == null:
		return out
	var wingmen := Wingmen.of(m)
	for s in m.system.ships():
		if not s.alive or s == skip_a or s == skip_b or from.distance_to(s.global_position) > range_m:
			continue
		if wingmen != null and wingmen.is_wingman_ship(s):
			continue
		out.append(s)
	return out


## Every live ship of the ship's system that exists for a seat's eyes: `SystemSpace.ships()` without `me`. Not filtered
## by range.
static func ships_in_system(me: Ship) -> Array[Ship]:
	var out: Array[Ship] = []
	var m := main_of(me)
	if m == null or m.system == null or system_of(me) != m.system:
		return out
	for s in m.system.ships():
		if s != me and s.alive:
			out.append(s)
	return out


## Stations of the ship's system: the home station when it is in the tree here (in a match the two bases instead), his
## outpost here, and the NPC stations (wrecks too).
static func stations_in_system(me: Ship) -> Array[VoxelBody]:
	var out: Array[VoxelBody] = []
	var m := main_of(me)
	if m == null or m.system == null:
		return out
	var root := system_of(me)
	var siege := StationMatch.of(m)
	if siege != null:
		for b in siege.bases():
			if is_instance_valid(b) and b.is_inside_tree() and system_of(b) == root:
				out.append(b)
	elif is_instance_valid(m.station) and m.station.is_inside_tree() and system_of(m.station) == root:
		out.append(m.station)
	if siege == null and m.outposts != null:
		var own: Station = m.outposts.here()
		if own != null and system_of(own) == root:
			out.append(own)
	for ns in m.system.npc_stations():
		if is_instance_valid(ns) and ns.is_inside_tree() and system_of(ns) == root:
			out.append(ns)
	return out


## Wrecks, debris pieces and the like in the ship's system (no ships, no stations, no rocks).
static func loose_bodies(me: Ship) -> Array[VoxelBody]:
	var out: Array[VoxelBody] = []
	var m := main_of(me)
	if m == null:
		return out
	var root := system_of(me)
	if m.escape != null:
		for w in m.escape.wrecks():
			if is_instance_valid(w) and w.is_inside_tree() and system_of(w) == root:
				out.append(w)
	# Debris hangs under Main's own debris node, not under a SystemSpace, and Main clears it on every system change:
	# whatever is in its list is in this system.
	for b in m.debris_bodies():
		if not (b is Ship) and b.is_inside_tree():
			out.append(b)
	return out


## Bodies `ship` sees, nearest first: ships, stations, wrecks and debris within `range_of(ship)`. Rocks: `rocks()`.
static func contacts(ship: Ship) -> Array[VoxelBody]:
	var out: Array[VoxelBody] = []
	if ship == null or not is_instance_valid(ship) or not ship.is_inside_tree():
		return out
	var r := range_of(ship)
	var from := ship.global_position
	var scored: Array[Array] = []
	var pools: Array = [ships_in_system(ship), stations_in_system(ship), loose_bodies(ship)]
	for pool: Array in pools:
		for bo: Variant in pool:
			var b := bo as VoxelBody
			var d := from.distance_to(pos_of(b))
			if d <= r:
				scored.append([d, b])
	scored.sort_custom(func(a: Array, b: Array) -> bool: return (a[0] as float) < (b[0] as float))
	for e in scored:
		out.append(e[1] as VoxelBody)
	return out


## Rock bodies of the ship's system within `rock_range_of(ship)`, nearest first.
static func rocks(ship: Ship) -> Array[VoxelBody]:
	var out: Array[VoxelBody] = []
	if ship == null or not is_instance_valid(ship) or not ship.is_inside_tree():
		return out
	var m := main_of(ship)
	if m == null or m.system == null:
		return out
	var root := system_of(ship)
	var r := rock_range_of(ship)
	var from := ship.global_position
	var scored: Array[Array] = []
	for ro: Variant in m.system.rocks:
		if not is_instance_valid(ro):
			continue
		var b := ro as VoxelBody
		if b == null or not b.is_inside_tree() or b.is_queued_for_deletion() or system_of(b) != root:
			continue
		var d := from.distance_to(pos_of(b))
		if d <= r:
			scored.append([d, b])
	scored.sort_custom(func(a: Array, b: Array) -> bool: return (a[0] as float) < (b[0] as float))
	for e in scored:
		out.append(e[1] as VoxelBody)
	return out


## True when `ship` sees `body` now: both alive in the tree of one system, within range.
static func can_see(ship: Ship, body: Node) -> bool:
	if ship == null or body == null or not is_instance_valid(ship) or not is_instance_valid(body) or ship == body:
		return false
	var vb := body as VoxelBody
	if vb == null or not ship.is_inside_tree() or not vb.is_inside_tree() or vb.is_queued_for_deletion():
		return false
	if system_of(ship) != system_of(vb):
		return false
	return ship.global_position.distance_to(pos_of(vb)) <= range_of(ship)


## True when `body` is an enemy of `from`: a hostile team or the pirates (ships), a hostile station, the base of a
## rival side (only a match has those: the home station is team 0).
static func is_hostile(from: Ship, body: VoxelBody) -> bool:
	if from == null or body == null:
		return false
	var s := body as Ship
	if s != null:
		return s.faction_id == "pirates" or Teams.hostile(from.team, s.team)
	var ns := body as NpcStation
	if ns != null:
		return ns.team >= 0 and Teams.hostile(from.team, ns.team)
	var st := body as Station
	return st != null and Teams.rival_sides(from.team, st.team)


## Wire kind of a body: "ship", "shuttle", "station", "wreck", "rock" or "debris".
static func kind_of(b: VoxelBody) -> String:
	var s := b as Ship
	if s != null:
		return "shuttle" if s.is_escape else "ship"
	var ns := b as NpcStation
	if ns != null:
		return "wreck" if ns.kind == NpcStation.Kind.WRECK else "station"
	if b is Station:
		return "station"
	if b is Wreck:
		return "wreck"
	if b.is_debris:
		return "debris"
	return "rock" if not (b is Ship) and b.get_parent() is SystemSpace and (b.get_parent() as SystemSpace).rocks.has(b) else "debris"
