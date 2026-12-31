class_name SystemContent
## Turns a SystemInfo into a SystemDef: gates, rocks, stations, pirates, traffic (docs/plan-world-1.md,
## SystemDef). Pure and deterministic: the same info and galaxy always give the same def, and it takes
## well under a millisecond. Nothing here makes nodes or grids.

## Sum of radius^3 of a system's rocks (their grids finish inside the gate charge).
const ROCK_BUDGET := 60000
## From this ring on a pirate nest is large.
const LARGE_NEST_RING := 4
## "<faction>/<blueprint>" sections wrecks are made of; P3 makes a file for each.
const WRECK_SECTIONS: PackedStringArray = [
	"shipwrights/hull_section", "shipwrights/engine_block", "cranefolk/truss_span", "cranefolk/anchor_pylon",
	"salvagers/patch_hulk", "salvagers/drive_wreck", "lumen/gallery_arc",
]
## Content keeps this far from the arrival point (m).
const ARRIVAL_CLEAR := 400.0
## Stations are at least this far apart (m).
const STATION_SPACING := 250.0
## Gates of one system are at least this far apart in angle.
const GATE_MIN_ANGLE := PI / 3.0
## A landmark station reaches this far along its long axis and this far around it (m).
const LANDMARK_HALF := 230.0
const LANDMARK_WIDTH := 175.0
const ROCK_MIN_R := 5
const ROCK_GAP := 12.0
const TRIES := 24


static func station_id(system_id: int, k: int) -> String:
	return "s%d_%d" % [system_id, k]


## Ore fractions of rock cells in `ring` (block id -> fraction).
static func ores_for_ring(ring: int) -> Dictionary:
	var o := {Blocks.IRON: 0.11, Blocks.CRYSTAL: 0.02 if ring == 0 else 0.025}
	if ring >= 5:
		o[Blocks.TITANIUM_ORE] = 0.06
		o[Blocks.IRIDIUM_ORE] = 0.02
	elif ring >= 3:
		o[Blocks.TITANIUM_ORE] = 0.05
		if ring >= 4:
			o[Blocks.IRIDIUM_ORE] = 0.01
	elif ring == 2:
		o[Blocks.TITANIUM_ORE] = 0.03
	return o


static func describe(info: SystemInfo, galaxy: Galaxy) -> SystemDef:
	var t := Tuning.g()
	var d := SystemDef.new()
	d.info = info
	var rng := Galaxy.make_rng(Galaxy.mix(info.seed, 100))
	var home := info.type == SystemInfo.Type.HOME
	# Arrival and sky.
	if home:
		d.arrival = Main.PLAYER_START
	else:
		var a := rng.randf() * TAU
		var r := rng.randf_range(800.0, 1400.0)
		d.arrival = Vector3(cos(a) * r, rng.randf_range(-100.0, 100.0), sin(a) * r)
		d.arrival_basis = Basis.looking_at(-d.arrival.normalized(), Vector3.UP)
		d.sun_dir = Vector3(rng.randf_range(-1.0, 1.0), rng.randf_range(-0.5, 0.5), rng.randf_range(-1.0, 1.0)).normalized()
		d.sun_colour = Color.from_hsv(rng.randf_range(0.03, 0.16), rng.randf_range(0.05, 0.4), 1.0)
		d.sky_tint = Color(1, 1, 1).lerp(d.sun_colour, 0.2)
		d.nebula = rng.randf_range(0.6, 1.0) if info.type == SystemInfo.Type.EMPTY else rng.randf_range(0.0, 0.3)
		d.nebula_colour = Color.from_hsv(rng.randf(), rng.randf_range(0.3, 0.7), rng.randf_range(0.3, 0.6))
	_gates(d, info, galaxy, rng, t)
	d.pirates = {"level": 0, "classes": PackedStringArray(), "patrols": 0, "patrol_size": 1, "guards": 0,
		"at": Vector3.ZERO, "gate_ambush": 0, "ambush_gate": ""}
	d.traffic = {"freighters": 0, "miners": 0, "tugs": 0, "patrols": [] as Array[Dictionary]}
	if home:
		_home_traffic(d, info, galaxy)
		return d
	var taken_pos: Array[Vector3] = [d.arrival]
	var taken_r := PackedFloat32Array([ARRIVAL_CLEAR])
	_stations(d, info, rng, t, taken_pos, taken_r)
	_rocks(d, info, rng, t, taken_pos, taken_r)
	_clear_landmarks(d)
	_pirates(d, info, rng)
	_traffic(d, info)
	_hulk(d, info, t, taken_pos, taken_r)
	return d


## From ring 3 on a few systems hold an old hulk: a dead capital ship among rocks, in half the cases with pirates by it.
## Its own random stream and the last station of the system, so nothing else moves.
static func _hulk(d: SystemDef, info: SystemInfo, t: Tuning, taken_pos: Array[Vector3], taken_r: PackedFloat32Array) -> void:
	if info.ring < 3 or info.type == SystemInfo.Type.PIRATE_NEST:
		return
	var rng := Galaxy.make_rng(Galaxy.mix(info.seed, 1300))
	if rng.randf() >= t.hulk_chance + t.hulk_chance_per_ring * float(info.ring - 3):
		return
	var classes := PackedStringArray(["cruiser"] if info.ring < 5 else ["cruiser", "capital"])
	var maker := "shipwrights" if rng.randf() < 0.5 else "cranefolk"
	var section := "%s%s/%s" % [Salvage.HULK_PREFIX, classes[rng.randi() % classes.size()], maker]
	var p := _add_station(d, info, rng, t, taken_pos, taken_r, NpcStation.Kind.WRECK, maker, 0, section)
	if p == Vector3.INF:
		return
	d.stations[-1]["guards"] = rng.randi_range(1, 2) if rng.randf() < t.hulk_guard_chance else 0
	for _i in rng.randi_range(4, 7):
		var at := Vector3(rng.randf_range(-1.0, 1.0), rng.randf_range(-0.3, 0.3), rng.randf_range(-1.0, 1.0)).normalized()
		_add_rock(d, info, rng, t, taken_pos, taken_r, rng.randi_range(ROCK_MIN_R, 9), _scaled_ores(info.ring, 1.0),
			p + at * rng.randf_range(90.0, 180.0), 30.0)


# --- gates -------------------------------------------------------------------------------------

static func _gates(d: SystemDef, info: SystemInfo, galaxy: Galaxy, rng: RandomNumberGenerator, t: Tuning) -> void:
	var ls := galaxy.links_of(info.id)
	var n := ls.size()
	if n == 0:
		return
	# Directions towards the neighbours in the galaxy plane, sorted by angle and pushed 60 degrees apart.
	var order: Array[Array] = []
	for i in n:
		var to := galaxy.other_end(ls[i], info.id)
		var dir := galaxy.get_system(to).pos - info.pos
		order.append([atan2(dir.y, dir.x), i])
	order.sort_custom(func(x: Array, y: Array) -> bool: return (x[0] as float) < (y[0] as float))
	var ang := PackedFloat32Array()
	for o in order:
		ang.append(o[0] as float)
	var want := GATE_MIN_ANGLE + 0.0005
	for _pass in 200:
		var ok := true
		for i in n:
			var j := (i + 1) % n
			var gap := ang[j] - ang[i]
			if j == 0:
				gap += TAU
			if n > 1 and gap < want:
				var push := (want - gap) * 0.5 + 0.0001
				ang[i] -= push
				ang[j] += push
				ok = false
		if ok:
			break
	var entries: Array[Dictionary] = []
	entries.resize(n)
	for k in n:
		var i := order[k][1] as int
		var l := ls[i]
		var to := galaxy.other_end(l, info.id)
		var lo := galaxy.get_system(mini(info.id, to))
		var hi := galaxy.get_system(maxi(info.id, to))
		var kit_owner := lo.faction if lo.faction != "" and lo.faction != "pirates" else (hi.faction if hi.faction != "pirates" else "")
		if kit_owner == "" and (lo.faction == "pirates" or hi.faction == "pirates"):
			kit_owner = "pirates"  # lane between pirate space and nobody: pirate frame
		var radius := rng.randf_range(t.gate_distance_m.x, t.gate_distance_m.y)
		var y := rng.randf_range(-80.0, 80.0)
		var h := sqrt(maxf(radius * radius - y * y, 0.0))
		var pos := Vector3(cos(ang[k]) * h, y, sin(ang[k]) * h)
		entries[i] = {"id": Galaxy.gate_id(l["id"] as int, info.id), "link": l["id"] as int, "to": to, "pos": pos,
			"basis": Basis.looking_at(-pos.normalized(), Vector3.UP), "faction": kit_owner,
			"seed": Galaxy.mix(galaxy.seed, 5000 + (l["id"] as int))}
	d.gates = entries


# --- placement helpers -------------------------------------------------------------------------

## A free spot inside the content radius for a body of `radius`, or Vector3.INF after TRIES misses.
static func _spot(rng: RandomNumberGenerator, t: Tuning, taken_pos: Array[Vector3], taken_r: PackedFloat32Array,
		radius: float, gap: float, around := Vector3.INF, spread := 0.0) -> Vector3:
	var limit := t.system_content_radius
	for _i in TRIES:
		var p: Vector3
		if around == Vector3.INF:
			var a := rng.randf() * TAU
			var r := sqrt(rng.randf()) * (limit - radius)
			p = Vector3(cos(a) * r, rng.randf_range(-250.0, 250.0), sin(a) * r)
		else:
			var a2 := rng.randf() * TAU
			var r2 := sqrt(rng.randf()) * spread
			p = around + Vector3(cos(a2) * r2, rng.randf_range(-100.0, 100.0), sin(a2) * r2)
		if p.length() > limit:
			continue
		var free := true
		for k in taken_pos.size():
			if p.distance_to(taken_pos[k]) < taken_r[k] + radius + gap:
				free = false
				break
		if free:
			return p
	return Vector3.INF


static func _add_station(d: SystemDef, info: SystemInfo, rng: RandomNumberGenerator, t: Tuning, taken_pos: Array[Vector3],
		taken_r: PackedFloat32Array, kind: int, faction: String, size: int, section := "") -> Vector3:
	var radius := 125.0
	var p := _spot(rng, t, taken_pos, taken_r, radius, 0.0)
	if p == Vector3.INF:
		return p
	taken_pos.append(p)
	taken_r.append(radius)
	var k := d.stations.size()
	d.stations.append({"id": station_id(info.id, k), "kind": kind, "faction": faction, "pos": p,
		"yaw": rng.randf() * TAU, "seed": Galaxy.mix(info.seed, 300 + k), "size": size, "section": section})
	return p


## The station the system is known by, built 400-600 m long.
static func _add_landmark(d: SystemDef, info: SystemInfo, rng: RandomNumberGenerator, t: Tuning, taken_pos: Array[Vector3],
		taken_r: PackedFloat32Array, kind: int, faction: String, size: int) -> void:
	if _add_station(d, info, rng, t, taken_pos, taken_r, kind, faction, size) != Vector3.INF and t.landmark_stations:
		d.stations.back()["landmark"] = true


# --- stations ----------------------------------------------------------------------------------

static func _stations(d: SystemDef, info: SystemInfo, rng: RandomNumberGenerator, t: Tuning,
		taken_pos: Array[Vector3], taken_r: PackedFloat32Array) -> void:
	var K := NpcStation.Kind
	# Layout (which stations, wrecks) follows the founder, the kit and the owner field the current owner
	# (docs/plan-faction-sim.md decision 3), so station ids and positions stay put when a system changes hands.
	var f := info.founder
	var own := info.faction
	match info.type:
		SystemInfo.Type.MINING_BELT:
			if rng.randf() < 0.4:
				_add_station(d, info, rng, t, taken_pos, taken_r, K.TRADE_POST, own, 0)
		SystemInfo.Type.PIRATE_NEST:
			# Deep nests are the large ones: about twice the hull and the turrets, a far bigger hoard (`Plunder`).
			if _add_station(d, info, rng, t, taken_pos, taken_r, K.NEST, "pirates", 1 if info.ring >= LARGE_NEST_RING else 0) != Vector3.INF:
				# What kind of nest (`NestKinds`), by its own seed: no draw of the system's stream.
				d.stations.back()["nest"] = NestKinds.of(d.stations.back()["seed"] as int, info.ring)
		SystemInfo.Type.TRADE_HUB:
			_add_landmark(d, info, rng, t, taken_pos, taken_r, K.TRADE_POST, own, 0)
			_add_station(d, info, rng, t, taken_pos, taken_r, K.SHIPYARD, own, 0)
			if f != "":
				_add_station(d, info, rng, t, taken_pos, taken_r, K.OUTPOST, own, 0)
		SystemInfo.Type.FACTION_CORE:
			_add_landmark(d, info, rng, t, taken_pos, taken_r, K.OUTPOST, own, 1)
			_add_station(d, info, rng, t, taken_pos, taken_r, K.SHIPYARD, own, 0)
			_add_station(d, info, rng, t, taken_pos, taken_r, K.TRADE_POST, own, 0)
	if info.gallery and info.type != SystemInfo.Type.PIRATE_NEST:
		_add_station(d, info, rng, t, taken_pos, taken_r, K.OUTPOST, "lumen", 0)
	# Wrecks: rim systems often, deeper rings rarely, more where the Salvagers rule.
	var p_wreck := 0.4 if info.ring <= 2 else 0.15
	if f == "salvagers":
		p_wreck += 0.25
	var wrecks := 0
	if rng.randf() < p_wreck:
		wrecks = 1
		if info.ring <= 2 and rng.randf() < 0.15 / 0.4:
			wrecks = 2
	for _w in wrecks:
		var section := WRECK_SECTIONS[rng.randi() % WRECK_SECTIONS.size()]
		_add_station(d, info, rng, t, taken_pos, taken_r, K.WRECK, section.get_slice("/", 0), 0, section)


## A landmark is much longer than the room its spot was drawn with. Every spot stays as it is (saves dock there): the
## long axis is turned away from the arrival point and the other stations, and rocks in the way are pushed out sideways.
static func _clear_landmarks(d: SystemDef) -> void:
	for m in d.stations:
		if not (m.get("landmark", false) as bool):
			continue
		var p := m["pos"] as Vector3
		var best_room := -1.0
		for k in 36:
			var yaw := fposmod((m["yaw"] as float) + float(k) * PI / 36.0, TAU)
			var axis := Basis(Vector3.UP, yaw).z * LANDMARK_HALF
			var room := _off_axis(d.arrival, p, axis).length()
			for e in d.stations:
				if e != m:
					room = minf(room, _off_axis(e["pos"] as Vector3, p, axis).length())
			# the drawn yaw wins when it has room enough
			if room > best_room + 1.0:
				best_room = room
				m["yaw"] = yaw
			if best_room >= 250.0:
				break
		var half := Basis(Vector3.UP, m["yaw"] as float).z * LANDMARK_HALF
		for r in d.rocks:
			var at := r["pos"] as Vector3
			var need := LANDMARK_WIDTH + float(r["radius"] as int) + ROCK_GAP
			var off := _off_axis(at, p, half)
			if off.length() < need:
				var out := off.normalized() if off.length_squared() > 1e-4 else Vector3.UP
				r["pos"] = at - off + out * need


## From the nearest point of the segment `p` +- `half` to `q`.
static func _off_axis(q: Vector3, p: Vector3, half: Vector3) -> Vector3:
	return q - Geometry3D.get_closest_point_to_segment(q, p - half, p + half)


# --- rocks -------------------------------------------------------------------------------------

static func _scaled_ores(ring: int, factor: float) -> Dictionary:
	var o := ores_for_ring(ring)
	if factor != 1.0:
		for k: int in o.keys():
			o[k] = (o[k] as float) * factor
	return o


static func _add_rock(d: SystemDef, info: SystemInfo, rng: RandomNumberGenerator, t: Tuning, taken_pos: Array[Vector3],
		taken_r: PackedFloat32Array, radius: int, ores: Dictionary, around := Vector3.INF, spread := 0.0) -> void:
	var p := _spot(rng, t, taken_pos, taken_r, float(radius), ROCK_GAP, around, spread)
	if p == Vector3.INF:
		return
	taken_pos.append(p)
	taken_r.append(float(radius))
	d.rocks.append({"pos": p, "radius": radius, "seed": Galaxy.mix(info.seed, 600 + d.rocks.size()), "ores": ores,
		"static": radius >= 14})


static func _rocks(d: SystemDef, info: SystemInfo, rng: RandomNumberGenerator, t: Tuning,
		taken_pos: Array[Vector3], taken_r: PackedFloat32Array) -> void:
	var ring := info.ring
	match info.type:
		SystemInfo.Type.MINING_BELT:
			var richer := 1.2 if ring >= 3 else 1.0
			for _f in rng.randi_range(1, 2):
				var centre := _spot(rng, t, taken_pos, taken_r, 350.0, 0.0)
				if centre == Vector3.INF:
					continue
				for _i in rng.randi_range(8, 18):
					var r := ROCK_MIN_R + 1 + int(16.0 * pow(rng.randf(), 2.0))
					_add_rock(d, info, rng, t, taken_pos, taken_r, r, _scaled_ores(ring, richer), centre, 350.0)
		SystemInfo.Type.PIRATE_NEST:
			var centre := Vector3.ZERO
			if not d.stations.is_empty():
				centre = d.stations[0]["pos"] as Vector3
			for _i in rng.randi_range(6, 10):
				var r := ROCK_MIN_R + 1 + int(14.0 * pow(rng.randf(), 2.0))
				_add_rock(d, info, rng, t, taken_pos, taken_r, r, _scaled_ores(ring, 1.0), centre, 450.0)
		SystemInfo.Type.TRADE_HUB:
			for _i in rng.randi_range(3, 6):
				_add_rock(d, info, rng, t, taken_pos, taken_r, rng.randi_range(6, 14), _scaled_ores(ring, 1.0))
		SystemInfo.Type.FACTION_CORE:
			for _i in rng.randi_range(4, 8):
				_add_rock(d, info, rng, t, taken_pos, taken_r, rng.randi_range(6, 16), _scaled_ores(ring, 1.0))
		SystemInfo.Type.EMPTY:
			for _i in rng.randi_range(2, 5):
				_add_rock(d, info, rng, t, taken_pos, taken_r, rng.randi_range(8, 18), _scaled_ores(ring, 1.5))
	_fit_budget(d)


## Shrinks the rocks (cube-root scale) until the sum of radius^3 fits `ROCK_BUDGET`.
static func _fit_budget(d: SystemDef) -> void:
	var total := 0
	for r in d.rocks:
		var rad := r["radius"] as int
		total += rad * rad * rad
	if total <= ROCK_BUDGET:
		return
	var k := pow(float(ROCK_BUDGET) / float(total), 1.0 / 3.0)
	for r in d.rocks:
		r["radius"] = maxi(ROCK_MIN_R, floori(float(r["radius"] as int) * k))
		r["static"] = (r["radius"] as int) >= 14


# --- pirates and traffic -----------------------------------------------------------------------

## Patrol class after an owner change: the founder's class when the owner lists it, else the owner's military
## class closest in power (`ClassPower`), never a neutral ship (decision 3). Same owner or no owner: unchanged.
static func _owner_class(cls: String, founder: String, owner: String) -> String:
	if owner == "" or owner == founder:
		return cls
	var def := ShipClasses.get_def(cls)
	if def != null and def.factions.has(owner):
		return cls
	var want := ClassPower.row(cls, founder if founder != "" else owner)["power"] as float
	var best := cls
	var best_gap := INF
	for c in ShipClasses.all():
		if not c.military or not c.factions.has(owner):
			continue
		var gap := absf(ClassPower.row(c.id, owner)["power"] as float - want)
		if gap < best_gap:
			best_gap = gap
			best = c.id
	return best

static func _pirates(d: SystemDef, info: SystemInfo, rng: RandomNumberGenerator) -> void:
	var ring := info.ring
	var classes := PackedStringArray(["fighter", "fighter", "corvette"])
	if ring == 1:
		classes = PackedStringArray(["fighter"])
	if ring >= 5:
		classes = PackedStringArray(["frigate", "cruiser"])
	elif ring >= 3:
		classes = PackedStringArray(["corvette", "frigate"])
	var patrols := 0
	var guards := 0
	var size := rng.randi_range(1, 2)
	match info.type:
		SystemInfo.Type.MINING_BELT:
			patrols = ceili(float(ring) / 2.0)
		SystemInfo.Type.PIRATE_NEST:
			guards = 2 + ring / 2
			patrols = 1
		SystemInfo.Type.EMPTY:
			patrols = 1 if ring >= 3 else 0
	if ring <= 2 and patrols > 0:
		patrols = ceili(float(patrols) * 1.5)
	# Where the pirates sit: the nest, else the first rock field, else somewhere in the system.
	var at := Vector3.ZERO
	if info.type == SystemInfo.Type.PIRATE_NEST and not d.stations.is_empty():
		at = d.stations[0]["pos"] as Vector3
	elif not d.rocks.is_empty():
		at = d.rocks[0]["pos"] as Vector3
	var ambush := 0
	var ambush_gate := ""
	if ring >= 1 and ring <= 3 and not d.gates.is_empty():
		var chance := 0.45 if ring == 1 else (0.4 if ring == 2 else 0.25)
		if rng.randf() < chance:
			ambush = rng.randi_range(1, 2)
			if ring == 1:
				ambush = 1  # B1: the first gate holds one ship (same draw as before, clamped)
			ambush_gate = d.gates[rng.randi() % d.gates.size()]["id"] as String
	d.pirates = {"level": ring, "classes": classes, "patrols": patrols, "patrol_size": size, "guards": guards,
		"at": at, "gate_ambush": ambush, "ambush_gate": ambush_gate}


## Life around the player's station: two miners at his rocks, a freighter on the lane past it and a patrol, flown by
## the factions next door (`Traffic` keeps them clear of the station and adds to them as the station grows).
static func _home_traffic(d: SystemDef, info: SystemInfo, galaxy: Galaxy) -> void:
	var friends := home_neighbours(info, galaxy)
	var patrol := ""
	for f in friends:
		if patrol == "" and ShipClasses.get_def("corvette").factions.has(f):
			patrol = f
	d.traffic = {"home": true, "freighters": 1, "miners": 2, "tugs": 0, "factions": friends,
		"patrols": [{"faction": patrol, "class": "corvette", "count": 1}] as Array[Dictionary]}


## Factions of the systems next to `info`, without pirates and other hostile ones; one hop further when none.
static func home_neighbours(info: SystemInfo, galaxy: Galaxy) -> Array[String]:
	var out: Array[String] = []
	var near: Array[int] = [info.id]
	for hop in 2:
		var next: Array[int] = []
		for id in near:
			for link in galaxy.links_of(id):
				var n := galaxy.get_system(galaxy.other_end(link, id))
				next.append(n.id)
				var def := Factions.get_def(n.faction) if n.faction != "" else null
				if def != null and not def.hostile and not out.has(n.faction):
					out.append(n.faction)
		if not out.is_empty():
			break
		near = next
	return out


static func _traffic(d: SystemDef, info: SystemInfo) -> void:
	var freighters := 0
	var miners := 0
	var tugs := 0
	var patrols: Array[Dictionary] = []
	var h := Galaxy.make_rng(Galaxy.mix(info.seed, 900))
	var f := info.founder   # counts and roles follow the founder, faction and class of the patrols the owner
	var own := info.faction
	match info.type:
		SystemInfo.Type.MINING_BELT:
			miners = h.randi_range(1, 3)
			for s in d.stations:
				if s["kind"] == NpcStation.Kind.TRADE_POST:
					freighters = 1
		SystemInfo.Type.TRADE_HUB:
			freighters = h.randi_range(2, 4)
			var cls := "corvette"
			if info.ring >= 3 and (f == "shipwrights" or f == "cranefolk"):
				cls = "frigate"
			patrols.append({"faction": own, "class": _owner_class(cls, f, own), "count": 1})
		SystemInfo.Type.FACTION_CORE:
			freighters = 2
			var cls2 := "frigate"
			if f == "salvagers":
				cls2 = "corvette"
			patrols.append({"faction": own, "class": _owner_class(cls2, f, own), "count": 2})
			if f == "shipwrights":
				patrols.append({"faction": own, "class": _owner_class("capital", f, own), "count": 1})
			if f == "cranefolk":
				tugs = 2
	# At most `traffic_max` ships: freighters give way first, then miners.
	var cap := Tuning.g().traffic_max
	var pat := 0
	for p in patrols:
		pat += p["count"] as int
	while freighters + miners + tugs + pat > cap and freighters > 0:
		freighters -= 1
	while freighters + miners + tugs + pat > cap and miners > 0:
		miners -= 1
	d.traffic = {"freighters": freighters, "miners": miners, "tugs": tugs, "patrols": patrols}
