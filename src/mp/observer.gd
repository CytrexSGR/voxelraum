class_name Observer
extends Node
## What a seat sees (Main child "Observer", docs/plan-mp-stage1.md 3.5): the JSON observation v1 and the dense tier
## for scripted bots, the per-seat events, and the knowledge-filtered pull calls (map, catalog, market, missions).
## Everything about other ships goes through `Sensors` (MP9); ids are `NetIds` (MP7). Text written by players is only
## ever put under `untrusted` or in `notice` events, never in `summary`.

## A seat's new event: `event_added(seat_id, ev)`; ev is {"seq", "tick", "k", ...}.
signal event_added(seat_id: String, ev: Dictionary)

const VERSION := 1
const MAX_BYTES := 12288
const MAX_CONTACTS := 16
## Debris rows within MAX_CONTACTS: after a kill up to 80 pieces lie around, and they must not push a hostile ship out of the
## observation (the summary would then report no threat).
const MAX_DEBRIS_ROWS := 4
const MAX_ROCKS := 8
const MAX_EVENTS := 12
const MAX_ATTACKERS := 4
## An observation lists the events of the last 5 game seconds (a stateless window); `events_since` is the full feed.
const EVENT_WINDOW_TICKS := 300
const SUMMARY_MAX := 200
## Dense tier v1: header length and values per contact; kind codes.
const DENSE_HEADER := 18
const DENSE_PER_CONTACT := 9
const KIND_CODE := {"ship": 1, "station": 2, "rock": 3, "wreck": 4, "shuttle": 5, "debris": 6}
const HULL_LOW_ALERT := 0.3

var main: Main
var events: ObsEvents
## The economy part (E9): `station` / `base` blocks, economy events and alerts, `econ_*` pull calls.
var econ: ObsEcon
## Alerts other packages set for a seat (stuck, budget_warn): seat id -> {name: true}.
var _ext_alerts: Dictionary = {}
var _ore_cache: Dictionary = {}   # rock instance id -> ore item
var _guns_cache: Dictionary = {}  # body instance id -> [guns, valid until physics frame]
var _design_guns: Dictionary = {}  # design grid instance id -> guns


static func of(m: Main) -> Observer:
	return m.mp_node("Observer") as Observer


func setup(m: Main) -> void:
	main = m
	events = ObsEvents.new()
	events.added.connect(func(seat_id: String, ev: Dictionary) -> void: event_added.emit(seat_id, ev))
	events.setup(m)
	events.connect_autopilots(m.mp_node("Autopilots"))
	econ = ObsEcon.new()
	econ.setup(m, events)


func _physics_process(_delta: float) -> void:
	if events != null:
		events.tick()
	if econ != null:
		econ.tick()


## Per-seat events with `seq > since_seq`, ascending (a ring of 256 per seat).
func events_since(seat_id: String, since_seq: int) -> Array[Dictionary]:
	return events.since(seat_id, since_seq)


## Other packages add their event kinds here (rule_fired, budget, stuck, parked, said, handover).
func push_event(seat_id: String, kind: String, fields: Dictionary = {}) -> void:
	events.push(seat_id, kind, fields)


## Switches an alert name on or off for a seat ("stuck", "budget_warn").
func set_alert(seat_id: String, alert: String, on: bool) -> void:
	var a := _ext_alerts.get(seat_id, {}) as Dictionary
	if on:
		a[alert] = true
	else:
		a.erase(alert)
	_ext_alerts[seat_id] = a


# --- observation -------------------------------------------------------------------------------

func _seat(seat_id: String) -> PlayerSession:
	return main.seats.get_seat(seat_id) if main != null and main.seats != null else null


func _live(seat: PlayerSession) -> Ship:
	var s := seat.ship
	return s if s != null and is_instance_valid(s) and s.alive and s.is_inside_tree() else null


func _id_of(n: Node) -> int:
	var ids := NetIds.of(main)
	return ids.id_of(n) if ids != null and n != null and is_instance_valid(n) else 0


static func _r1(x: float) -> float:
	return snappedf(x, 0.1)


static func _r2(x: float) -> float:
	return snappedf(x, 0.01)


static func _vec1(v: Vector3) -> Array:
	return [_r1(v.x), _r1(v.y), _r1(v.z)]


static func _vec2(v: Vector3) -> Array:
	return [_r2(v.x), _r2(v.y), _r2(v.z)]


## Text safe to send: no control characters, at most `n` characters.
static func clean(text: String, n := 60) -> String:
	var out := ""
	for i in mini(text.length(), n):
		var c := text.unicode_at(i)
		out += " " if c < 32 or c == 127 else text.substr(i, 1)
	return out


func _cargo_of(s: Ship) -> Dictionary:
	var out := {}
	for k: Variant in s.cargo:
		var item := Economy.ORE_ITEM.get(k, str(k)) as String
		out[item] = _r1((out.get(item, 0.0) as float) + (s.cargo[k] as float))
	return out


func _goods_of(s: Ship) -> Dictionary:
	var out := {}
	for k: Variant in s.goods:
		out[str(k)] = _r1(s.goods[k] as float)
	return out


func _shield_state(s: Ship) -> String:
	var sh := s.shield
	if sh == null or not is_instance_valid(sh) or sh.state == ShieldSystem.State.NONE:
		return "none"
	return "up" if sh.state == ShieldSystem.State.UP else "down"


func _class_name_of(s: Ship) -> String:
	var def := ShipClasses.get_def(s.class_id)
	return def.display_name if def != null else "Ship"


func _fire_policy(seat_id: String) -> String:
	var ap := main.mp_node("Autopilots")
	if ap != null and ap.has_method("fire_policy_of"):
		var v: Variant = ap.call("fire_policy_of", seat_id)
		if v is String:
			return v as String
	return "return"


func _self_dict(seat: PlayerSession, s: Ship) -> Dictionary:
	var sh := s.shield
	var docked: Variant = seat.docked_at if seat.docked_at != "" else null
	var d := {"id": _id_of(s), "class": s.class_id if s.class_id != "" else "custom",
		"hull": _r2(s.hull_fraction()), "shield": _r2(sh.fraction()) if sh != null and is_instance_valid(sh) else 0.0,
		"shield_state": _shield_state(s), "cargo": _cargo_of(s), "goods": _goods_of(s),
		"cargo_cap": _r1(s.cargo_cap), "cargo_free": _r1(s.goods_room()),
		"ore_cap": _r1(s.ore_cap), "ore_free": _r1(s.ore_room()),
		"credits": seat.record.credits() if seat.record != null else 0,
		"pos": _vec1(s.global_position), "vel": _vec1(s.linear_velocity), "fwd": _vec2(s.forward()),
		"speed": _r1(s.speed()), "mode": "combat" if s.mode == Ship.Mode.COMBAT else "mining",
		"docked_at": docked, "turret_mode": (TurretSystem.Mode.keys()[clampi(s.turret_mode, 0, TurretSystem.Mode.size() - 1)] as String).to_lower(),
		"fire_policy": _fire_policy(seat.id), "alive": s.alive, "in_shuttle": s.is_escape,
		# [left, designed], as the HUD counts them.
		"thrusters": [s.n_thrusters, s.n_thrusters_initial], "weapons": [_guns_of(s), _guns_designed(s)]}
	# Stage 2(a): the key exists only on a ship with a hangar, so the observation of every other ship stays as it was.
	var hg := _hangar_dict(s)
	if not hg.is_empty():
		d["hangar"] = hg
	return d


## `self.hangar`: {"mode": "auto"|"defend"|"dock", "hangars": anchors, "capacity": drones the hangars hold, "docked", "out"}; {} without a hangar.
func _hangar_dict(s: Ship) -> Dictionary:
	var n := Modules.anchors(s.grid, Blocks.HANGAR_S).size()
	if n == 0:
		return {}
	var hs := HangarSystem.of(s)
	if hs == null:
		return {"mode": "auto", "hangars": n, "capacity": 0, "docked": 0, "out": 0}
	return {"mode": UiCommands.hangar_mode_name(hs.mode), "hangars": n, "capacity": hs.capacity(), "docked": hs.docked(), "out": hs.out().size()}


func _name_of(s: Ship) -> String:
	var def := ShipClasses.get_def(s.class_id)
	var cls := def.display_name if def != null else "Ship"
	if Hud.is_pirate_ship(s):
		return "Pirate " + cls
	if s.faction_id != "" and s.faction_id != "pirates":
		return "%s %s" % [GalaxyMap.faction_name(s.faction_id), cls]
	return cls


func _threat(me: Ship, b: VoxelBody, dist: float, hostile: bool) -> String:
	if not hostile:
		return "none"
	var guns := _guns_of(b)
	if b is Ship:
		if guns == 0:
			return "low"
		if guns >= 4 and dist < 800.0:
			return "high"
		if guns >= 2 or dist < 1500.0:
			return "medium"
		return "low"
	var ns := b as NpcStation
	if (ns != null and ns.turret_total() > 0) or (b is Station and guns > 0):   # a hostile Station: a match base
		return "high" if dist < Tuning.g().scan_range * 8.0 else "medium"
	return "low"


## True when `b` looks like it points its nose at `me` (within 12 degrees, closer than the sensor range).
func _aims_at(me: Ship, b: VoxelBody, dist: float) -> bool:
	var s := b as Ship
	if s == null or not Sensors.is_hostile(me, s) or dist < 1.0:
		return false
	var to_me := (me.global_position - s.global_position) / dist
	return s.forward().dot(to_me) > 0.978


func _contact_row(me: Ship, b: VoxelBody) -> Dictionary:
	var id := _id_of(b)
	if id <= 0:
		return {}
	var pos := Sensors.pos_of(b)
	var off := pos - me.global_position
	var dist := off.length()
	var dir := off / dist if dist > 0.01 else Vector3.ZERO
	var rel_v := b.linear_velocity - me.linear_velocity
	var hostile := Sensors.is_hostile(me, b)
	var kind := Sensors.kind_of(b)
	var name := "Ship"
	var faction := ""
	var hull_est := 1.0
	var s := b as Ship
	var ns := b as NpcStation
	if s != null:
		name = _name_of(s)
		faction = s.faction_id
		hull_est = snappedf(s.hull_fraction(), 0.1)
		if s.is_escape:
			name = "Shuttle"
	elif ns != null:
		name = Trade.station_title(main.state, ns.entry) if not ns.entry.is_empty() else "Station"
		faction = ns.faction_id
		hull_est = snappedf(ns.hp_pool, 0.1)
	elif b is Station:
		var oid := _outpost_id(b)
		name = clean(main.state.home_title(), GameState.HOME_NAME_MAX) if oid == "" else _outpost_name(oid)
	elif kind == "wreck":
		name = "Wreck"
	elif kind == "debris":
		name = "Debris"
	var row := {"id": id, "kind": kind, "name": name, "faction": faction, "hostile": hostile, "dist": _r1(dist),
		"bearing": _vec2(dir), "closing": _r1(rel_v.dot(dir)), "hull_est": hull_est,
		"threat": _threat(me, b, dist, hostile), "targeting_me": _aims_at(me, b, dist)}
	row.merge(_base_facts(me, b), true)
	return row


## The id of his outpost `b`, "" for every other body.
func _outpost_id(b: VoxelBody) -> String:
	return main.outposts.id_of(b as Station) if b is Station and main.outposts != null else ""


func _outpost_name(oid: String) -> String:
	return clean(Outposts.entry(main.state, oid).get("name", "Outpost") as String, GameState.HOME_NAME_MAX)


## {item: units} of what is in store, goods with at least one unit.
static func _stored(st: Station) -> Dictionary:
	var out := {}
	for row in GalaxyMap.stored_top(st, Economy.ITEMS.size()):
		out[row[0]] = row[1]
	return out


## What the rows of a match base add or replace: {"name", "core_left"}; {} for every other body, and without a match.
func _base_facts(me: Ship, b: VoxelBody) -> Dictionary:
	var st := b as Station
	var siege := StationMatch.of(main) if st != null else null
	if siege == null:
		return {}
	var side := siege.bases().find(st)
	if side < 0:
		return {}
	return {"name": "Your station" if st.team == me.team else "Enemy station", "core_left": siege.core_left(side)}


func _contact_rows(me: Ship) -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	var debris_rows := 0
	for b in Sensors.contacts(me):
		if b.is_debris:
			if debris_rows >= MAX_DEBRIS_ROWS:
				continue
		var r := _contact_row(me, b)
		if not r.is_empty():
			if b.is_debris:
				debris_rows += 1
			rows.append(r)
			if rows.size() >= MAX_CONTACTS:
				break
	return rows


## The ore a rock is mostly made of, read from its own cells (so it holds at home, where the rocks are not built from
## a system def, and when a rock is added or removed), "" when it holds none (any more). Cached per rock: counting the cells of
## a big rock is not free, so a rock that is being mined is counted again at most every two seconds.
func _rock_ore(_system: SystemSpace, rock: VoxelBody) -> String:
	var key := rock.get_instance_id()
	var tick := main.host_tick()
	var cells := rock.grid.count if rock.grid != null else 0
	if _ore_cache.has(key):
		var seen := _ore_cache[key] as Array   # [ore, cells, tick]
		if (seen[1] as int) == cells or tick - (seen[2] as int) < 2 * Engine.physics_ticks_per_second:
			return seen[0] as String
	var best := ""
	if rock.grid != null:
		var best_n := 0
		for block: int in Economy.ORE_ITEM:
			var n := rock.grid.count_of(block)
			if n > best_n:
				best_n = n
				best = Economy.ORE_ITEM[block] as String
	if _ore_cache.size() > 256:
		_ore_cache.clear()
	_ore_cache[key] = [best, cells, tick]
	return best


## Guns of a body, cached for a second: counting every block id of a big hull is the dearest part of a contact row.
func _guns_of(b: VoxelBody) -> int:
	var key := b.get_instance_id()
	var frame := Engine.get_physics_frames()
	var e: Variant = _guns_cache.get(key)
	if e is Array:
		var until: int = (e as Array)[1]
		if until > frame:
			return (e as Array)[0] as int
	var n := Hud.weapon_count(b)
	if _guns_cache.size() > 256:
		_guns_cache.clear()
	_guns_cache[key] = [n, frame + 60]
	return n


func _guns_designed(s: Ship) -> int:
	if s.design == null:
		return _guns_of(s)
	var key := s.design.get_instance_id()
	if not _design_guns.has(key):
		if _design_guns.size() > 64:
			_design_guns.clear()
		_design_guns[key] = Hud.weapon_count_of(s.design)
	return _design_guns[key] as int


## Who aims at the ship now or hit it lately: {"id", "name", "faction", "dist", "aims", "hit_ago_s", "dmg"}, those who
## hit first. Of a source the sensors do not reach only the hit is known: {"id": 0, "hit_ago_s", "dmg"}.
func _attackers(seat: PlayerSession, me: Ship, rows: Array[Dictionary]) -> Array:
	var hitters := events.hitters(seat.id)
	var out: Array = []
	var listed := {}
	var ids := NetIds.of(main)
	var now := main.host_tick()
	for from: int in hitters:
		var row := {"id": 0}
		if from > 0:
			var b := ids.body(from) if ids != null else null
			if b == null or not is_instance_valid(b) or not b.is_inside_tree():
				continue
			if Sensors.can_see(me, b):
				var c := _contact_row(me, b)
				row = {"id": from, "name": c["name"], "faction": c["faction"], "dist": c["dist"], "aims": c["targeting_me"]}
				listed[from] = true
		row["hit_ago_s"] = roundi(float(now - (hitters[from]["tick"] as int)) / float(Engine.physics_ticks_per_second))
		row["dmg"] = _r1(hitters[from]["dmg"] as float)
		out.append(row)
	for c in rows:
		if (c["targeting_me"] as bool) and not listed.has(c["id"]):
			out.append({"id": c["id"], "name": c["name"], "faction": c["faction"], "dist": c["dist"], "aims": true})
	return out.slice(0, MAX_ATTACKERS)


func _nav(seat: PlayerSession, me: Ship) -> Dictionary:
	var st := main.state
	var info := st.galaxy.get_system(st.current_system)
	var stations: Array = []
	var from := me.global_position
	for b in Sensors.stations_in_system(me):
		var ns := b as NpcStation
		if ns != null and ns.kind == NpcStation.Kind.WRECK:
			continue
		var id := _id_of(b)
		if id <= 0:
			continue
		var d := from.distance_to(Sensors.pos_of(b))
		if ns != null:
			stations.append({"id": id, "sid": ns.station_id, "name": Trade.station_title(st, ns.entry),
				"kind": (NpcStation.Kind.keys()[ns.kind] as String).to_lower(), "faction": ns.faction_id,
				"hostile": Sensors.is_hostile(me, b), "dist": _r1(d), "services": Array(ns.services())})
		elif _outpost_id(b) != "":
			var oid := _outpost_id(b)
			var own := b as Station
			stations.append({"id": id, "sid": oid, "name": _outpost_name(oid), "kind": "outpost", "faction": "", "own": true,
				"hostile": false, "dist": _r1(d), "dock_m": _r1(own.dock_range(me)), "storage": _stored(own),
				"services": ["cargo", "build"]})
		else:
			var row := {"id": id, "sid": "home", "name": clean(main.state.home_title(), GameState.HOME_NAME_MAX), "kind": "home", "faction": "",
				"hostile": false, "dist": _r1(d), "services": ["cargo", "build"]}
			var base := _base_facts(me, b)
			if not base.is_empty():   # a match base: nobody docks there
				row.merge({"sid": "base", "kind": "base", "hostile": Sensors.is_hostile(me, b), "services": []}, true)
				row.merge(base, true)
			stations.append(row)
	stations.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return (a["dist"] as float) < (b["dist"] as float))
	var gates: Array = []
	if main.system != null:
		for g in main.system.all_gates():
			if not is_instance_valid(g) or not g.is_inside_tree():
				continue
			var id := _id_of(g)
			if id <= 0:
				continue
			var to_sys := st.galaxy.get_system(g.to_system)
			var open := true
			var lane := st.galaxy.lane(g.link_id, st)
			if not lane.is_empty():
				open = st.galaxy.lane_open(lane, st)
			gates.append({"id": id, "gid": g.gate_id, "to": to_sys.name if to_sys != null else "?", "to_id": g.to_system,
				"dist": _r1(from.distance_to(g.global_position)), "open": open})
	gates.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return (a["dist"] as float) < (b["dist"] as float))
	var rocks: Array = []
	if main.system != null:
		for r in Sensors.rocks(me):
			var id := _id_of(r)
			if id <= 0:
				continue
			var radius := 0.0
			if r.grid != null:
				radius = float(maxi(r.grid.sx, maxi(r.grid.sy, r.grid.sz))) * r.voxel_size * 0.5
			rocks.append({"id": id, "dist": _r1(from.distance_to(Sensors.pos_of(r))), "radius_m": _r1(radius),
				"ore": _rock_ore(main.system, r)})
			if rocks.size() >= MAX_ROCKS:
				break
	var out := {"system": info.name if info != null else "?", "system_id": st.current_system,
		"home": st.current_system == st.galaxy.home_id, "stations": stations, "gates": gates, "rocks": rocks}
	var works := _works(from)
	if not works.is_empty():   # only where there is one
		out["works"] = works
	return out


## The great works of the current system: what each still lacks, where it is and how far it reaches.
func _works(from: Vector3) -> Array:
	var out: Array = []
	for w in GreatWorks.all(main.state):
		if main.works == null or (w["system"] as int) != main.state.current_system:
			continue
		var at := GridCodec.vec_from(w["pos"])
		var missing := {}
		var lacks := GreatWorks.missing(w)
		for item: String in lacks:
			missing[item] = _r1(lacks[item] as float)
		out.append({"wid": w["id"], "kind": w["kind"], "name": GreatWorks.title(w), "stage": w["stage"], "weld_s": w["weld"],
			"missing": missing, "pos": _vec1(at), "radius_m": _r1(main.works.radius(w["kind"] as String)), "dist": _r1(from.distance_to(at))})
	return out


func _alerts(seat: PlayerSession, selfd: Variant) -> Array:
	var out: Array = []
	if selfd is Dictionary:
		var sd := selfd as Dictionary
		if events.under_fire(seat.id):
			out.append("under_fire")
		if (sd["shield_state"] as String) == "down":
			out.append("shield_down")
		if (sd["hull"] as float) < HULL_LOW_ALERT:
			out.append("hull_low")
		if (sd["ore_cap"] as float) > 0.0 and (sd["ore_free"] as float) < 1.0:
			out.append("cargo_full")
	if econ != null:
		for a in econ.alerts(seat):
			if not out.has(a):
				out.append(a)
	var ext := _ext_alerts.get(seat.id, {}) as Dictionary
	for a: String in ext:
		if not out.has(a):
			out.append(a)
	return out


func _summary(selfd: Variant, rows: Array[Dictionary]) -> String:
	if not selfd is Dictionary:
		return "No ship."
	var sd := selfd as Dictionary
	var cls := (sd["class"] as String).capitalize()
	var parts := "%s %d%% hull" % [cls, roundi((sd["hull"] as float) * 100.0)]
	if (sd["shield_state"] as String) != "none":
		parts += ", shield %d%%" % roundi((sd["shield"] as float) * 100.0)
	var hostile := 0
	var nearest: Dictionary = {}
	for r in rows:
		if (r["kind"] as String) == "ship" and (r["hostile"] as bool):
			hostile += 1
			if nearest.is_empty():
				nearest = r
	if hostile > 0:
		parts += ", %d hostile ship%s, nearest %d m %s" % [hostile, "" if hostile == 1 else "s", roundi(nearest["dist"] as float),
			"closing" if (nearest["closing"] as float) < -1.0 else "not closing"]
	var ore := 0.0
	for k: String in (sd["cargo"] as Dictionary):
		ore += sd["cargo"][k] as float
	if ore > 0.0:
		parts += "; %d ore aboard" % roundi(ore)
	if sd["docked_at"] != null:
		parts += "; docked"
	return (parts + ".").left(SUMMARY_MAX)


func _untrusted(seat: PlayerSession, rows: Array[Dictionary]) -> Array:
	var out: Array = []
	if seat.display_name != "":
		out.append({"field": "seat.name", "from": seat.id, "text": clean(seat.display_name), "untrusted": true})
	if main.seats != null:
		for other in main.seats.all():
			if other.id == seat.id or other.ship == null or not is_instance_valid(other.ship):
				continue
			var oid := _id_of(other.ship)
			for r in rows:
				if (r["id"] as int) == oid and other.display_name != "":
					out.append({"field": "contacts.%d.pilot" % oid, "from": other.id, "text": clean(other.display_name),
						"untrusted": true})
	return out


## The observation v1 of a seat (docs/plan-mp-stage1.md 3.5). {"v": 1, "error": "no_seat"} for an unknown seat.
func observe(seat_id: String) -> Dictionary:
	var seat := _seat(seat_id)
	if seat == null:
		return {"v": VERSION, "error": "no_seat"}
	var ship := _live(seat)
	var selfd: Variant = null
	var rows: Array[Dictionary] = []
	var nav: Dictionary = {}
	if ship != null:
		selfd = _self_dict(seat, ship)
		rows = _contact_rows(ship)
		nav = _nav(seat, ship)
	else:
		nav = {"system": "", "system_id": main.state.current_system, "home": false, "stations": [], "gates": [], "rocks": []}
	var obs := {"v": VERSION, "t": _r1(main.state.world_time), "tick": main.host_tick(), "paused": get_tree().paused,
		"seat": {"id": seat.id, "kind": (PlayerSession.Kind.keys()[seat.kind] as String).to_lower(),
			"name": clean(seat.display_name), "parked": seat.parked},
		"self": selfd, "intent": seat.intent, "driving_local": seat.driving_local,
		"missions_allowed": CoreCommands.owner_acts(main, seat), "rules": seat.rules,
		"contacts": rows, "nav": nav, "events": events.recent(seat.id, EVENT_WINDOW_TICKS, MAX_EVENTS),
		"alerts": _alerts(seat, selfd), "summary": _summary(selfd, rows), "untrusted": _untrusted(seat, rows)}
	if ship != null:
		var attackers := _attackers(seat, ship, rows)
		if not attackers.is_empty():
			obs["attackers"] = attackers
	_econ_blocks(seat, obs)
	_trim(obs)
	return obs


## Adds the optional economy blocks `station` (docked at an NPC station with a market) and `base` (members of the base).
func _econ_blocks(seat: PlayerSession, obs: Dictionary) -> void:
	if econ == null or not EconView.of(main).enabled():
		return
	var st: Variant = econ.observation_station(seat)
	if st != null:
		obs["station"] = st
	var b := econ.base_block(seat)
	if not b.is_empty():
		obs["base"] = b


## Pull calls of the economy (E9), seat id first: see `ObsEcon`.
func econ_station(seat_id: String, station_id: String) -> Dictionary:
	var seat := _seat(seat_id)
	if seat == null:
		return {"v": VERSION, "error": "no_seat"}
	return econ.econ_station(seat, station_id)


func econ_base(seat_id: String, base_id: String) -> Dictionary:
	var seat := _seat(seat_id)
	if seat == null:
		return {"v": VERSION, "error": "no_seat"}
	return econ.econ_base(seat, base_id)


func econ_known_prices(seat_id: String, item: String) -> Dictionary:
	var seat := _seat(seat_id)
	if seat == null:
		return {"v": VERSION, "error": "no_seat"}
	return econ.econ_known_prices(seat, item)


func econ_best_runs(seat_id: String, limit := ObsEcon.BEST_RUNS) -> Dictionary:
	var seat := _seat(seat_id)
	if seat == null:
		return {"v": VERSION, "error": "no_seat"}
	return econ.econ_best_runs(seat, limit)


## Drops the farthest contacts and rocks until the JSON fits `MAX_BYTES` (nearest first stays).
func _trim(obs: Dictionary) -> void:
	var rows := obs["contacts"] as Array
	var rocks := (obs["nav"] as Dictionary)["rocks"] as Array
	if rows.size() < 9 and rocks.size() < 5 and (obs["events"] as Array).size() < 9:
		return   # far below the cap: skip measuring
	while JSON.stringify(obs).length() > MAX_BYTES and (not rows.is_empty() or not rocks.is_empty()):
		if rows.size() >= rocks.size():
			rows.pop_back()
		else:
			rocks.pop_back()


## Dense tier v1: [v, tick, hull, shield, cargo_used, cargo_cap, credits, pos x3, vel x3, fwd x3, docked, n] then 9
## per contact: id, kind code, hostile, dist, bearing x3, closing, hull_est. Length 18 + 9 * n.
func observe_dense(seat_id: String) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	var seat := _seat(seat_id)
	var ship := _live(seat) if seat != null else null
	var rows: Array[Dictionary] = _contact_rows(ship) if ship != null else ([] as Array[Dictionary])
	out.append(float(VERSION))
	out.append(float(main.host_tick()))
	if ship == null:
		for _i in DENSE_HEADER - 3:
			out.append(0.0)
		out.append(0.0)
		return out
	var sh := ship.shield
	out.append(snappedf(ship.hull_fraction(), 0.01))
	out.append(snappedf(sh.fraction(), 0.01) if sh != null and is_instance_valid(sh) else 0.0)
	out.append(ship.goods_used())
	out.append(ship.cargo_cap)
	out.append(float(seat.record.credits()) if seat.record != null else 0.0)
	var vecs: Array[Vector3] = [ship.global_position, ship.linear_velocity, ship.forward()]
	for vv in vecs:
		out.append(vv.x)
		out.append(vv.y)
		out.append(vv.z)
	out.append(1.0 if seat.docked_at != "" else 0.0)
	out.append(float(rows.size()))
	for r in rows:
		out.append(float(r["id"] as int))
		out.append(float(KIND_CODE.get(r["kind"], 0) as int))
		out.append(1.0 if (r["hostile"] as bool) else 0.0)
		out.append(r["dist"] as float)
		for c: float in (r["bearing"] as Array):
			out.append(c)
		out.append(r["closing"] as float)
		out.append(r["hull_est"] as float)
	return out


# --- pull calls --------------------------------------------------------------------------------

## The systems the owner's galaxy map shows (visited and their lane neighbours) with name, ring, owner faction, whether
## visited, the known gates and the route. Stations only for visited systems. With a deep array also the systems in its
## reach, with their stations, and its contacts.
func map(seat_id: String) -> Dictionary:
	var seat := _seat(seat_id)
	if seat == null:
		return {"v": VERSION, "error": "no_seat"}
	var st := main.state
	var gal := st.galaxy
	var known := {}
	for id in GalaxyMap.known_systems(st):
		known[id] = true
	var visited := {}
	for id in st.visited:
		visited[id] = true
	var systems: Array = []
	var reach := DeepArray.reach(st)
	var shown: Array = reach.keys().filter(func(sys: int) -> bool: return not known.has(sys))
	shown.sort()
	for id: int in Array(GalaxyMap.known_systems(st)) + shown:
		var info := gal.get_system(id)
		if info == null:
			continue
		var row := {"id": id, "name": info.name, "ring": info.ring, "faction": info.faction,
			"visited": visited.has(id), "current": id == st.current_system, "home": id == gal.home_id}
		var gates: Array = []
		for l in gal.lanes_for(id, st):
			if not GalaxyMap.lane_visible(l, visited, known):
				continue
			var o := gal.other_end(l, id)
			gates.append({"to": o, "to_name": gal.get_system(o).name, "open": gal.lane_open(l, st)})
		row["gates"] = gates
		if visited.has(id) or reach.has(id):
			var stations: Array = []
			for e in SystemContent.describe(info, gal).stations:
				var kind := e["kind"] as int
				stations.append({"sid": e["id"] as String, "kind": (NpcStation.Kind.keys()[kind] as String).to_lower(),
					"faction": e.get("faction", "") as String})
			row["stations"] = stations
		var own: Array = []
		for e in Outposts.entries_in(st, id):
			var body: Station = main.outposts.body(e["id"] as String) if main.outposts != null else null
			if body != null:
				own.append({"sid": e["id"], "name": _outpost_name(e["id"] as String), "storage": _stored(body)})
		if not own.is_empty():
			row["outposts"] = own
		systems.append(row)
	var route: Array = []
	if st.route_target >= 0 and st.route_target != st.current_system:
		for id in gal.route(st.current_system, st.route_target, st):
			route.append(id)
	var out := {"v": VERSION, "current": st.current_system, "route_target": st.route_target, "route": route, "systems": systems}
	if not reach.is_empty():
		out["contacts"] = DeepArray.contacts(st, main)
	return out


## `Commands.catalog()` plus the item and ore tables (German ids, English names).
func catalog(seat_id: String) -> Dictionary:
	if _seat(seat_id) == null:
		return {"v": VERSION, "error": "no_seat"}
	var cmds := Commands.of(main)
	var names := {}
	for item in Economy.ITEMS:
		names[item] = Economy.ITEM_NAME.get(item, item)
	for k: String in [Economy.FREIGHT, Economy.SCAN_DATA]:
		names[k] = Economy.ITEM_NAME.get(k, k)
	var ores: Array = []
	for block: int in Economy.ORE_ITEM:
		ores.append(Economy.ORE_ITEM[block])
	return {"v": VERSION, "commands": cmds.catalog() if cmds != null else [], "items": names, "ores": ores}


## Prices and stock of NPC station `station_id` when the seat's ship is docked there or the station is within sensor
## range, else {"known": false}.
func market(seat_id: String, station_id: String) -> Dictionary:
	var seat := _seat(seat_id)
	var ship := _live(seat) if seat != null else null
	if ship == null or main.system == null:
		return {"known": false}
	var ns := main.npc_station_by_id(station_id)
	if ns == null or not is_instance_valid(ns) or ns.entry.is_empty():
		return {"known": false}
	if seat.docked_at != station_id and not Sensors.can_see(ship, ns):
		return {"known": false}
	var st := main.state
	var info := st.galaxy.get_system(st.current_system)
	var rows: Array = []
	for item in Market.trades(ns.entry, st):
		rows.append({"item": item, "name": Economy.ITEM_NAME.get(item, item),
			"you_pay": Market.buy_price(st, ns.entry, info, item), "you_get": Market.sell_price(st, ns.entry, info, item),
			"stock": snappedf(Market.stock(st, ns.entry, item), 0.1)})
	return {"known": true, "station": station_id, "name": Trade.station_title(st, ns.entry), "faction": ns.faction_id,
		"refused": Trade.refusal(st, ns.entry) != "", "prices": rows}


## Accepted missions of the record plus the offers of the station the seat is docked at (what the station menu shows);
## no offers for a seat that may not take missions.
func missions(seat_id: String) -> Dictionary:
	var seat := _seat(seat_id)
	if seat == null:
		return {"v": VERSION, "error": "no_seat"}
	var allowed := CoreCommands.owner_acts(main, seat)
	var offers: Array = []
	if allowed and seat.docked_at != "" and seat.docked_at != "home" and main.missions != null:
		for o in main.missions.offers(seat.docked_at):
			offers.append(json_safe(o))
	var accepted: Array = []
	for m in main.state.missions:
		accepted.append(json_safe(m))
	return {"v": VERSION, "allowed": allowed, "accepted": accepted, "offers": offers}


## A copy of `v` that JSON.stringify and the seat port can carry: vectors as arrays, packed arrays as arrays, keys as
## strings, other objects dropped.
static func json_safe(v: Variant) -> Variant:
	match typeof(v):
		TYPE_NIL, TYPE_BOOL, TYPE_INT, TYPE_STRING:
			return v
		TYPE_FLOAT:
			return snappedf(v as float, 0.001)
		TYPE_VECTOR3:
			var a := v as Vector3
			return [snappedf(a.x, 0.1), snappedf(a.y, 0.1), snappedf(a.z, 0.1)]
		TYPE_VECTOR2:
			var b := v as Vector2
			return [snappedf(b.x, 0.1), snappedf(b.y, 0.1)]
		TYPE_STRING_NAME:
			return str(v)
		TYPE_DICTIONARY:
			var out := {}
			var d := v as Dictionary
			for k: Variant in d:
				out[str(k)] = json_safe(d[k])
			return out
		TYPE_ARRAY, TYPE_PACKED_INT32_ARRAY, TYPE_PACKED_FLOAT32_ARRAY, TYPE_PACKED_STRING_ARRAY, TYPE_PACKED_INT64_ARRAY, TYPE_PACKED_FLOAT64_ARRAY:
			var arr: Array = []
			for e: Variant in v:
				arr.append(json_safe(e))
			return arr
	return null
