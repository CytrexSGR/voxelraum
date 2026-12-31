class_name SystemScan
extends RefCounted
## One snapshot of everything the system map and the minimap show (docs/plan-map.md step 4). Main holds a single instance:
## the radar (8 Hz) and the map (5 Hz) read the same array. No tree walks: gates, stations, ships, wrecks come from the
## lists the systems already keep, loot from the group "loot", fields from the cluster of `system.rocks` (cached per system).
##
## Item: {kind (MapMath.K_*), key, ref (WeakRef or null), pos (Vector3), heading (Vector2, plane), name, sub, faction,
## stance (MapMath.Stance), col, mission (bool), mission_label, next (bool), lane (GalaxyMap.LaneStyle, gates), radius (m, fields),
## height (m above the player)}. Ships and loot are listed within the sensor range only (rule MP9); stations, gates, wrecks and
## fields always (they never move and the player knows them).

const MAX_ITEMS := 256
const MAX_SHIPS := 96
const NEXT_GATE_PERIOD_S := 0.5
## Ships and crates are reused between gathers (their static fields are built once); one that was not seen for this many
## gathers is dropped from the cache.
const CACHE_KEEP := 2

## Bits of `pk_flag`.
const F_NEXT := 1
const F_MISSION := 2
const F_HOSTILE := 4   ## a hostile ship

## The snapshot's hot fields as packed arrays, in item order, built at every gather: the radar reads these per frame instead of
## six dictionary lookups per item. `pk_prio`: 0 = keep (hostile ship, route gate, mission), 1 = gate, station, wreck, 2 = the rest.
var pk_pos := PackedVector3Array()
var pk_head := PackedVector3Array()   ## the heading as a world vector (x, 0, z)
var pk_col := PackedColorArray()
var pk_kind := PackedByteArray()
var pk_flag := PackedByteArray()
var pk_prio := PackedByteArray()

## Set to force the next `items` call to rescan.
var dirty := true
## Microseconds of the last gather and their sum, with the number of gathers (the measurement tool reads them).
var last_us := 0
var total_us := 0
var gathers := 0
var next_gate_id := ""
## How many times the route search ran (tests: callers with their own clocks used to send each other back in time).
var next_refreshes := 0

var _items: Array[Dictionary] = []
var _at := -1000.0
var _system := -1
var _field_key := ""
var _fields: Array[Dictionary] = []
var _next_at := -1000.0
## Instance id -> the item of a ship or a crate, updated in place at every gather (no dictionary built per ship per gather).
var _live_cache := {}
var _key_index := {}   # item key -> index in _items


## The one clock of the scan: the game's world time, the same for the radar, the map and the HUD. Their own frame clocks ran
## apart (the radar and the map count from when they were created), so alternating calls kept sending each other back in time
## and every call refreshed.
static func clock(m: Main) -> float:
	return m.state.world_time if m != null and m.state != null else 0.0


## Next gate on the route, refreshed twice a second (the route search is not free). "" = no route or no gate.
func next_gate(m: Main) -> String:
	var now := clock(m)
	if now >= _next_at or now < _next_at - NEXT_GATE_PERIOD_S:
		_next_at = now + NEXT_GATE_PERIOD_S
		next_refreshes += 1
		var g := m.next_gate()
		next_gate_id = g.gate_id if g != null else ""
	return next_gate_id


## The snapshot, refreshed at most every `period` seconds of the shared clock (and on a system change or `dirty`). The same
## array comes back until then.
func items(m: Main, period := 0.125) -> Array[Dictionary]:
	if m == null or m.state == null or m.system == null or not is_instance_valid(m.player):
		return _items
	var now := clock(m)
	var sys := m.state.current_system
	if not dirty and sys == _system and now >= _at and now - _at < period:
		return _items
	dirty = false
	_at = now
	_system = sys
	var t0 := Time.get_ticks_usec()
	_items = _gather(m)
	_pack()
	last_us = Time.get_ticks_usec() - t0
	total_us += last_us
	gathers += 1
	return _items


## The packed arrays of the current snapshot (see `pk_pos`).
func _pack() -> void:
	var n := _items.size()
	pk_pos.resize(n)
	pk_head.resize(n)
	pk_col.resize(n)
	pk_kind.resize(n)
	pk_flag.resize(n)
	pk_prio.resize(n)
	_key_index.clear()
	for i in n:
		var it := _items[i]
		var kind := it["kind"] as int
		var flag := 0
		var is_next := it["next"] as bool
		var is_mission := it["mission"] as bool
		if is_next:
			flag |= F_NEXT
		if is_mission:
			flag |= F_MISSION
		var prio := 2
		if kind == MapMath.K_SHIP:
			if (it["stance"] as int) == MapMath.Stance.HOSTILE:
				flag |= F_HOSTILE
				prio = 0
		elif kind == MapMath.K_GATE or kind == MapMath.K_STATION or kind == MapMath.K_WRECK:
			prio = 1
		if is_next or is_mission:
			prio = 0
		var hw := it["heading"] as Vector2
		pk_pos[i] = it["pos"] as Vector3
		pk_head[i] = Vector3(hw.x, 0.0, hw.y)
		pk_col[i] = it["col"] as Color
		pk_kind[i] = kind
		pk_flag[i] = flag
		pk_prio[i] = prio
		_key_index[it["key"]] = i


## Index of the item with `key` in the current snapshot, -1 when there is none.
func index_of(key: String) -> int:
	return _key_index.get(key, -1) as int


## The snapshot as it is, without a refresh check (the radar's draw reads what its `_process` just refreshed).
func current() -> Array[Dictionary]:
	return _items


func _gather(m: Main) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var st := m.state
	var me := m.player
	var from := me.global_position
	var sensor := Sensors.range_of(me)
	var next_id := next_gate(m)
	var gates_list: Array[Gate] = []
	# Gates
	for go: Variant in m.system.all_gates():
		if not is_instance_valid(go):
			continue
		var g := go as Gate
		gates_list.append(g)
		var to_sys := st.galaxy.get_system(g.to_system)
		var style := GalaxyMap.LaneStyle.OPEN
		var note := ""
		var l := st.galaxy.lane(g.link_id, st)
		if not l.is_empty():
			style = GalaxyMap.lane_style(l, st)
		match style:
			GalaxyMap.LaneStyle.LOCKED:
				note = "locked"
			GalaxyMap.LaneStyle.DAMAGED:
				note = "damaged"
		var is_next := g.gate_id == next_id
		var col := Hud.COL_ROUTE if is_next and style == GalaxyMap.LaneStyle.OPEN else Hud.lane_colour(style)
		out.append({"kind": MapMath.K_GATE, "key": g.gate_id, "ref": weakref(g), "pos": g.global_position, "heading": Vector2.ZERO,
			"name": to_sys.name if to_sys != null else "Gate", "sub": "Gate" if note == "" else "Gate (%s)" % note,
			"faction": g.faction_id, "stance": MapMath.Stance.NEUTRAL, "col": col, "mission": false, "mission_label": "",
			"next": is_next, "lane": style, "radius": 0.0, "height": g.global_position.y - from.y})
	# Stations (the home station and his outposts are the player's own)
	var hostile_station := {}
	for so in Sensors.stations_in_system(me):
		var pos := Sensors.pos_of(so)
		var ns := so as NpcStation
		if ns == null:
			var game := StationMatch.of(m)
			if game != null:
				out.append(_match_base(game, so as Station, pos, pos.y - from.y))
				continue
			var oid: String = m.outposts.id_of(so as Station) if m.outposts != null else ""
			if oid != "":
				out.append({"kind": MapMath.K_STATION, "key": oid, "ref": weakref(so), "pos": pos, "heading": Vector2.ZERO,
					"name": Outposts.entry(st, oid).get("name", "Outpost"), "sub": "Your outpost", "faction": "", "stance": MapMath.Stance.OWN,
					"col": MapMath.COL_OWN, "mission": false, "mission_label": "", "next": false, "lane": 0, "radius": 0.0,
					"height": pos.y - from.y})
				continue
			out.append({"kind": MapMath.K_STATION, "key": "home", "ref": weakref(so), "pos": pos, "heading": Vector2.ZERO,
				"name": st.home_title(), "sub": "Your station", "faction": "", "stance": MapMath.Stance.OWN, "col": MapMath.COL_OWN,
				"mission": false, "mission_label": "", "next": false, "lane": 0, "radius": 0.0, "height": pos.y - from.y})
			continue
		var wreck := ns.kind == NpcStation.Kind.WRECK
		var hostile := ns.faction_id == "pirates" or Sensors.is_hostile(me, ns)
		var stance := MapMath.stance(false, hostile, st.standing(ns.faction_id) if ns.faction_id != "" else GameState.Standing.NEUTRAL)
		var col := MapMath.stance_colour(stance)
		if ns.faction_id != "" and not hostile:
			col = GalaxyMap.faction_colour(ns.faction_id)
		var scanned := st.scanned.has(ns.station_id)
		var sub := GalaxyMap.faction_name(ns.faction_id) if ns.faction_id != "" else "Independent"
		if not wreck and ns.hp_pool < Hud.CONDITION_SHOWN_BELOW:
			sub += "  " + Hud.condition_text(ns.hp_pool)
		if wreck:
			col = MapMath.COL_WRECK if not scanned else Color(0.5, 1.0, 0.6)
			sub = "Scanned" if scanned else "Not scanned"
		var hulk := Salvage.label_of(st, ns.entry)
		if hulk != "":
			sub = "Fly close to see what it is" if Salvage.unknown_signal(st, ns.entry) else "Cut it up for material"
		hostile_station[ns.station_id] = hostile
		out.append({"kind": MapMath.K_WRECK if wreck else MapMath.K_STATION, "key": ns.station_id, "ref": weakref(ns), "pos": pos,
			"heading": Vector2.ZERO, "name": hulk if hulk != "" else Trade.name_of_station(st, ns.entry, ns.kind, ns.faction_id), "sub": sub,
			"faction": ns.faction_id, "stance": stance, "col": col, "mission": false, "mission_label": "", "next": false,
			"lane": 0, "radius": 0.0, "height": pos.y - from.y, "scanned": scanned, "wreck_section": wreck and hulk == "",
			"landmark": ns.entry.get("landmark", false) as bool})
	out.append_array(WorkHud.map_items(m, from))
	out.append_array(SiteInfo.map_items(m, from))
	out.append_array(SignalInfo.map_items(m, from))
	# Shuttle wrecks of a lost ship
	if m.escape != null:
		for w in m.escape.wrecks():
			if is_instance_valid(w) and w.is_inside_tree():
				var wp := w.com_world()
				out.append({"kind": MapMath.K_WRECK, "key": "wreck:%d" % w.get_instance_id(), "ref": weakref(w), "pos": wp,
					"heading": Vector2.ZERO, "name": "Wreck", "sub": "Wreck", "faction": "", "stance": MapMath.Stance.NEUTRAL,
					"col": MapMath.COL_WRECK, "mission": false, "mission_label": "", "next": false, "lane": 0, "radius": 0.0,
					"height": wp.y - from.y})
	# Fields
	for f in _field_list(m):
		var c := f["centre"] as Vector3
		out.append({"kind": MapMath.K_FIELD, "key": f["key"], "ref": null, "pos": c, "heading": Vector2.ZERO,
			"name": "Asteroid field", "sub": f["sub"], "faction": "", "stance": MapMath.Stance.NEUTRAL,
			"col": MapMath.COL_FIELD, "mission": false, "mission_label": "", "next": false, "lane": 0,
			"radius": f["radius"] as float, "height": c.y - from.y})
	# Missions: flag stations, gates and unscanned wrecks
	for mk in MapMath.mission_marks(st, gates_list):
		var kind := mk["kind"] as String
		for it in out:
			var hit := false
			match kind:
				"station":
					hit = (it["kind"] as int) == MapMath.K_STATION and it["key"] == mk["id"]
				"gate":
					hit = (it["kind"] as int) == MapMath.K_GATE and it["key"] == mk["id"]
				"scan":
					hit = (it["kind"] as int) == MapMath.K_WRECK and it.get("wreck_section", false) as bool and not (it.get("scanned", false) as bool)
			if hit:
				it["mission"] = true
				it["mission_label"] = mk["label"]
	var gen := gathers   # the cache's generation: an entry not touched this gather is stale
	# Loot (group "loot": LootContainer.drop adds it), within the sensor range
	if m.is_inside_tree():
		var root := Sensors.system_of(me)
		for lo: Variant in m.get_tree().get_nodes_in_group("loot"):
			var lc := lo as LootContainer
			if lc == null or not is_instance_valid(lc) or lc.is_queued_for_deletion() or not lc.is_inside_tree():
				continue
			var lp := lc.global_position
			if lp.distance_to(from) > sensor or Sensors.system_of(lc) != root:
				continue
			var lid := lc.get_instance_id()
			var li: Dictionary = _live_cache.get(lid, {})
			if li.is_empty():
				li = {"kind": MapMath.K_LOOT, "key": "loot:%d" % lid, "ref": weakref(lc), "pos": lp,
					"heading": Vector2.ZERO, "name": "Cargo crate", "sub": "", "faction": "",
					"stance": MapMath.Stance.NEUTRAL, "col": MapMath.COL_LOOT, "mission": false, "mission_label": "", "next": false,
					"lane": 0, "radius": 0.0, "height": 0.0, "gen": gen}
				_live_cache[lid] = li
			li["sub"] = "%d units" % roundi(lc.total())   # a crate's content changes only when it is looted: cheap, six at most
			li["pos"] = lp
			li["height"] = lp.y - from.y
			li["gen"] = gen
			out.append(li)
	# Ships within the sensor range, nearest first (packed keys: the native sort, no lambda)
	var own := {}
	if m.seats != null:
		for s in m.seats.seat_ships():
			if not Teams.rival_sides(me.team, s.team):   # the other side of a duel or a match is no ship of yours
				own[s] = true
	if m.escape != null and is_instance_valid(m.escape.shuttle):
		own[m.escape.shuttle] = true
	if m.crew != null:
		for s in m.crew.ships():
			own[s] = true
	var pool: Array[Ship] = []
	var skeys := PackedInt64Array()
	_collect_ships(m, me, from, sensor, pool, skeys)
	skeys.sort()
	var live := m.live != null and m.live.is_active()
	var standings := {}   # faction -> standing, looked up once per gather
	var no_own := own.is_empty()
	var team_hostile_cache := {}   # team -> Teams.hostile(player's team, team), once per gather
	for j in mini(skeys.size(), MAX_SHIPS):
		if out.size() >= MAX_ITEMS:
			break
		var s := pool[int(skeys[j] % 4096)]
		var sid := s.get_instance_id()
		var it: Dictionary = _live_cache.get(sid, {})
		if it.is_empty() or it["faction"] != s.faction_id or it["cls"] != s.class_id:
			var cls := ShipClasses.get_def(s.class_id)
			var pirate := Hud.is_pirate_ship(s) or s == m.pirate
			it = {"kind": MapMath.K_SHIP, "key": "ship:%d" % sid, "ref": weakref(s), "pos": Vector3.ZERO, "heading": Vector2.UP,
				"name": ("Shuttle" if s.is_escape else (cls.display_name if cls != null else "Ship")),
				"sub": "", "fname": "Pirate" if pirate else GalaxyMap.faction_name(s.faction_id), "faction": s.faction_id,
				"cls": s.class_id, "stance": -1, "col": Color.WHITE, "mission": false, "mission_label": "",
				"next": false, "lane": 0, "radius": 0.0, "height": 0.0, "gen": gen}
			_live_cache[sid] = it
		var fid := s.faction_id
		var standing := GameState.Standing.NEUTRAL
		if fid != "":
			if standings.has(fid):
				standing = standings[fid] as int
			else:
				standing = st.standing(fid)
				standings[fid] = standing
		var tm := s.team
		var team_hostile: bool
		if team_hostile_cache.has(tm):
			team_hostile = team_hostile_cache[tm] as bool
		else:
			team_hostile = Teams.hostile(me.team, tm)
			team_hostile_cache[tm] = team_hostile
		var stance := MapMath.stance(not no_own and own.has(s), fid == "pirates" or team_hostile or s == m.pirate, standing)
		if it["stance"] != stance:
			it["stance"] = stance
			it["col"] = MapMath.stance_colour(stance)
		if live:
			var side := m.live.side_of(s)
			it["sub"] = (it["fname"] as String) + ("  " + side if side != "" else "")
		elif it["sub"] != it["fname"]:
			it["sub"] = it["fname"]
		var gt := s.global_transform
		var sp := gt.origin
		var hx := -gt.basis.z.x
		var hy := -gt.basis.z.z
		var hl := sqrt(hx * hx + hy * hy)
		it["pos"] = sp
		it["heading"] = Vector2(hx / hl, hy / hl) if hl > 0.001 else Vector2.UP
		it["height"] = sp.y - from.y
		it["gen"] = gen
		out.append(it)
	# Forget what was not seen for a while (a ship or a crate that is gone).
	if gen % 16 == 0:
		for k: int in _live_cache.keys():
			if gen - ((_live_cache[k] as Dictionary)["gen"] as int) > CACHE_KEEP:
				_live_cache.erase(k)
	return out


## The ships of the current system within the sensor range, as parallel arrays: `pool` the ship, `skeys` a sortable key
## (distance in 1/16 m, then the index in `pool`). `SystemSpace.ships()` without `me` and the dead: the same ships as
## `Sensors.ships_in_system`.
## A base of a running match; with nobody at this screen flying a side, both are neutral.
static func _match_base(game: StationMatch, base: Station, pos: Vector3, height: float) -> Dictionary:
	var side := game.bases().find(base)
	var mine := game.side_of("local")
	var stance := MapMath.Stance.NEUTRAL if mine < 0 else (MapMath.Stance.OWN if side == mine else MapMath.Stance.HOSTILE)
	var label := "Station" if mine < 0 else ("Your station" if side == mine else "Enemy station")
	return {"kind": MapMath.K_STATION, "key": "match_base_%d" % side, "ref": weakref(base), "pos": pos, "heading": Vector2.ZERO,
		"name": label, "sub": "Match", "faction": "", "stance": stance, "col": MapMath.stance_colour(stance),
		"mission": false, "mission_label": "", "next": false, "lane": 0, "radius": 0.0, "height": height}


func _collect_ships(m: Main, me: Ship, from: Vector3, sensor: float, pool: Array[Ship], skeys: PackedInt64Array) -> void:
	var lim := sensor * sensor
	for s in m.system.ships():
		if s == me or not s.alive:
			continue
		var d2 := from.distance_squared_to(s.global_position)
		if d2 > lim or pool.size() >= 4095:
			continue
		skeys.append(int(sqrt(d2) * 16.0) * 4096 + pool.size())
		pool.append(s)


## The asteroid fields of the current system, recomputed when the system or the rock count changes. A field's key comes from
## the instance id of its first rock, so it stays the same when other items appear or vanish (it used to be the item's
## position in the snapshot, which shifted with every new wreck).
func _field_list(m: Main) -> Array[Dictionary]:
	var key := "%d/%d" % [m.state.current_system, m.system.rocks.size()]
	if key == _field_key:
		return _fields
	_field_key = key
	var pts: Array[Vector3] = []
	var ids := PackedInt64Array()
	for ro: Variant in m.system.rocks:
		if not is_instance_valid(ro):
			continue
		var b := ro as VoxelBody
		if b == null or not b.is_inside_tree() or b.is_queued_for_deletion():
			continue
		pts.append(Sensors.pos_of(b))
		ids.append(b.get_instance_id())
	_fields = MapMath.cluster(pts)
	for f in _fields:
		f["key"] = "field:%d" % ids[f["first"] as int]
		f["sub"] = "%d rocks" % (f["n"] as int)
	return _fields
