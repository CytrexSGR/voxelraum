class_name HullMarket
## Hulls for sale at yards and trade posts (docs/plan-sandbox-3-ships.md, lane H2). Offers are seeded by station and epoch (two
## hours of world time): the same for everybody who asks, nothing is stored but what was bought (`GameState.hulls_sold`).
##
## Hulls come from the generators of the NPC fleet in the player's block size, fitted but not armed further. One is made on a
## worker the first time it is asked for, so `offers` lists what is ready (`pending` counts the rest) and never waits.

const EPOCH_S := 7200.0
const SALT := 0x48554c4c
## Hulls kept made, oldest dropped first.
const CACHE_MAX := 32
## Most that the allied discount and a house's name take off a hull price together.
const MAX_DISCOUNT := 0.15
## Seeds tried until the fitted hull passes the rules for a player ship.
const TRIES := 4
## Salvagers sell used hulls in these rings; the others sell new ones at their yards.
const USED_FACTION := "salvagers"
const USED_RINGS := Vector2i(1, 3)
const USED_CLASSES: Array[String] = ["fighter", "corvette", "miner"]
const NEW_CLASSES := {"cranefolk": ["miner", "freighter", "tug"], "shipwrights": ["frigate", "cruiser", "capital"]}
## Standing with the seller a class asks for; a class not named asks for none.
const NEEDS := {"freighter": 25, "tug": 25, "frigate": 25, "cruiser": 60, "capital": 60}
## A class the fleet builds of larger blocks is made this much longer (m) than its shortest at most.
const LENGTH_SPAN_M := 12.0
const CARGO_MIN_UNITS := 12
## What a warship carried when it left the yard, a used one what is left of it: enough to meet a pirate of its class. The tiers above grey are his to add.
## "thrusters" are units: a hull whose thrusters are gone is lost, and those of the class' rule go in seconds.
const ARMS := {
	"corvette": {"turrets": ["cannon_m", "laser_m"], "shields": 1, "thrusters": 18},
	"frigate": {"turrets": ["cannon_m", "laser_m", "cannon_m", "laser_m"], "shields": 2, "thrusters": 54},
	"cruiser": {"turrets": ["laser_l", "rail_l", "cannon_m", "laser_m", "cannon_m", "laser_m", "flak_m", "missile_m"], "shields": 3,
		"thrusters": 72},
	"capital": {"turrets": ["laser_l", "rail_l", "laser_l", "rail_l", "cannon_m", "laser_m", "cannon_m", "laser_m", "flak_m", "missile_m"],
		"shields": 4, "thrusters": 126},
}
## Share of its blocks a captured hull has left.
const CAPTURED_SHARES := Vector2(0.4, 0.6)
const NAMES: Array[String] = ["Auk", "Barnacle", "Bittern", "Blue Heron", "Borealis", "Brass Finch", "Cinder", "Cormorant",
	"Dawn Runner", "Dusty Mae", "Egret", "Ember", "Far Lantern", "Firefly", "Fulmar", "Gannet", "Glint", "Good Intent",
	"Greylag", "Halcyon", "Harrier", "Iron Lily", "Jackdaw", "Kestrel", "Lark", "Little Otter", "Long Haul", "Lodestar",
	"Magpie", "Marigold", "Merlin", "Mule", "Nightjar", "North Wind", "Old Reliable", "Osprey", "Patience", "Petrel",
	"Pilgrim", "Plover", "Quiet Tom", "Rook", "Sable", "Sandpiper", "Second Chance", "Shrike", "Skua", "Slow Bess",
	"Sparrow", "Starling", "Stoat", "Swift", "Teal", "Thistle", "Tin Star", "Wagtail", "Wayfarer", "White Moth", "Wren",
	"Yellowhammer"]

## Stands in for `Hangar.store` when set (tests).
static var store_hook := Callable()
## key and seed -> {"grid", "design", "voxel_size", "cockpit", "bill_full", "value", "sheet"}
static var _cache := {}
## key and seed -> the worker making it
static var _jobs := {}


## Whether this station sells hulls at all.
static func open(entry: Dictionary) -> bool:
	return not _classes(entry).is_empty()


## [{"key": String, "class", "name", "faction", "used": bool, "price": int, "rep": int, "sheet": Dictionary}], cheapest first.
## Each also carries its "seed". A hull still being made is left out until it is done.
static func offers(state: GameState, entry: Dictionary) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if state == null or not open(entry) or Trade.refusal(state, entry) != "":
		return out
	for slot in _slots(state, entry):
		if _sold(state, entry, slot["key"] as String):
			continue
		var rec := _record(slot, false)
		if rec.is_empty():
			continue
		var o := slot.duplicate()
		o["price"] = _price(state, slot, rec, Trade.system_of(entry["id"] as String))
		o["sheet"] = (rec["sheet"] as Dictionary).duplicate()
		out.append(o)
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if a["price"] != b["price"]:
			return (a["price"] as int) < (b["price"] as int)
		return (a["key"] as String) < (b["key"] as String))
	return out


## Hulls of this station that are still being made.
static func pending(state: GameState, entry: Dictionary) -> int:
	var n := 0
	if state != null and open(entry):
		for slot in _slots(state, entry):
			if _jobs.has(_cache_key(slot)) and not _sold(state, entry, slot["key"] as String):
				n += 1
	return n


## Waits for every hull that is being made.
static func settle() -> void:
	for k: String in _jobs.keys():
		_collect(k)


## {"grid", "design", "voxel_size", "cockpit", "own_design"} of an offer, built on demand. Waits for a hull that is not ready.
static func blueprint(offer: Dictionary) -> Dictionary:
	var rec := _record(offer, true)
	return {"grid": (rec["grid"] as VoxelGrid).copy(), "design": (rec["design"] as VoxelGrid).copy(),
		"voxel_size": rec["voxel_size"], "cockpit": rec["cockpit"], "own_design": true}


## {item: units} of the blocks of `g` as build mode gives them back: a plain block its cost, a module its cost times the share
## of its cells that is left. The core is never taken out.
static func material(g: VoxelGrid) -> Dictionary:
	var out := {}
	var member := {}  # cells paid for with their module's anchor
	var cells := g.cells
	var share := {}
	for i in cells.size():
		var id := cells[i]
		if id == 0 or not Modules.is_anchor(id):
			continue
		var parts := Modules.module_cells(g, g.coords(i))
		share[i] = float(parts.size()) / float(maxi(Modules.footprint_ids(id).size(), 1))
		for c in parts:
			member[g.index(c.x, c.y, c.z)] = true
	for i in cells.size():
		var id := cells[i]
		if id == 0 or id == Blocks.CORE or Modules.is_filler(id) or (member.has(i) and not share.has(i)):
			continue
		var cost := Economy.cost_of(id)
		var f := share.get(i, 1.0) as float
		for item: String in cost:
			out[item] = (out.get(item, 0.0) as float) + (cost[item] as float) * f
	return out


static func refusal(state: GameState, entry: Dictionary, key: String) -> String:
	if not open(entry):
		return "Not for sale here"
	var no := Trade.refusal(state, entry)
	if no != "":
		return no
	if _sold(state, entry, key):
		return "Already sold"
	var slot := _slot(state, entry, key)
	if slot.is_empty():
		return "That hull is no longer offered"
	var faction := entry["faction"] as String
	var need := slot["rep"] as int
	if need > 0 and not state.creative and state.rep(faction) < need:
		var def := Factions.get_def(faction)
		return "Needs standing %d with the %s" % [need, def.display_name]
	var rec := _record(slot, false)
	if rec.is_empty():
		return "That hull is still on its way, ask again in a moment"
	var price := _price(state, slot, rec, Trade.system_of(entry["id"] as String))
	if price > state.credits:
		return "Not enough credits (%d Cr)" % price
	if state.hangar.size() >= Hangar.MAX_SHIPS:
		return "Your list of ships is full"
	return ""


## The hull goes onto the list of his ships at this station (`Hangar.store`), with its debt when it is used.
static func buy(state: GameState, entry: Dictionary, key: String) -> String:
	var why := refusal(state, entry, key)
	if why != "":
		return why
	var slot := _slot(state, entry, key)
	var rec := _record(slot, true)
	var station := entry["id"] as String
	var system := Trade.system_of(station)
	var price := _price(state, slot, rec, system)
	var style := Fleet.kit_of(entry["faction"] as String, 0)
	var debt := {}
	if slot["used"] as bool:
		var full := rec["bill_full"] as Dictionary
		for item: String in full:
			debt[item] = (full[item] as float) * Tuning.g().hull_used_debt
	var snap := _snapshot(rec, style)
	var name := _free_name(state, slot["name"] as String)
	var id := 0
	if store_hook.is_valid():
		id = store_hook.call(state, snap, name, system, station, style, debt) as int
	else:
		id = Hangar.store(state, snap, name, system, station, style, debt)
	if id == 0:
		return "Your list of ships is full"
	state.credits -= price
	_mark_sold(state, station, key)
	Trade._settled(state, entry, "hull", -1.0, price)
	return ""


## The record of a hull that was not bought but taken (`AdriftHull`): used, 40 to 60 % of it left, from `spec`
## ({"station", "class", "faction", "seed"}, `NestKinds.hull_of`). {} while a worker is at it and `wait` is false.
static func captured(spec: Dictionary, wait: bool) -> Dictionary:
	return _record({"key": "taken:%s" % spec["station"], "class": spec["class"], "faction": spec["faction"], "seed": spec["seed"],
		"used": true, "shares": CAPTURED_SHARES, "kit": Fleet.kit_of(spec["faction"] as String, 0)}, wait)


## {"snap", "name", "style", "debt"} of a captured hull for his list of ships: with the debt of a used hull.
static func captured_entry(state: GameState, spec: Dictionary) -> Dictionary:
	var rec := captured(spec, true)
	var style := Fleet.kit_of(spec["faction"] as String, 0)
	var debt := {}
	var full := rec["bill_full"] as Dictionary
	for item: String in full:
		debt[item] = (full[item] as float) * Tuning.g().hull_used_debt
	return {"snap": _snapshot(rec, style), "style": style, "debt": debt,
		"name": _free_name(state, NAMES[absi(spec["seed"] as int) % NAMES.size()])}


# --- what is on offer ------------------------------------------------------------------------------

## The classes this station sells; empty where no hulls are sold (hostile factions, nests, wrecks, home).
static func _classes(entry: Dictionary) -> Array[String]:
	var out: Array[String] = []
	var faction := entry.get("faction", "") as String
	var def := Factions.get_def(faction) if faction != "" else null
	var system := Trade.system_of(entry.get("id", "") as String)
	if def == null or def.hostile or system < 0:
		return out
	var kind := entry.get("kind", -1) as int
	var ring := 0
	while ring + 1 < Galaxy.RING_COUNT and system >= Galaxy.ring_start(ring + 1):
		ring += 1
	if faction == USED_FACTION:
		if (kind == NpcStation.Kind.SHIPYARD or kind == NpcStation.Kind.TRADE_POST) and ring >= USED_RINGS.x and ring <= USED_RINGS.y:
			out.assign(USED_CLASSES)
	elif NEW_CLASSES.has(faction) and kind == NpcStation.Kind.SHIPYARD:
		for c: String in NEW_CLASSES[faction]:
			if c != "capital" or ring >= Tuning.g().hull_capital_ring:
				out.append(c)
	return out


static func _epoch(state: GameState) -> int:
	return int(floorf(state.world_time / EPOCH_S))


## Three or four offers of this epoch without their hulls: every class of the yard once, then any.
static func _slots(state: GameState, entry: Dictionary) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var classes := _classes(entry)
	if classes.is_empty():
		return out
	var station := entry["id"] as String
	var epoch := _epoch(state)
	var faction := entry["faction"] as String
	var rng := Galaxy.make_rng(Galaxy.mix(Galaxy.mix(Galaxy.mix(SALT, station.hash()), entry.get("seed", 0) as int), epoch))
	var names := {}
	for k in 3 + rng.randi_range(0, 1):
		var pick := rng.randi_range(0, classes.size() - 1)
		var cls := classes[k] if k < classes.size() else classes[pick]
		var at := rng.randi_range(0, NAMES.size() - 1)
		while names.has(at):
			at = (at + 1) % NAMES.size()
		names[at] = true
		out.append({"key": "%s:%d:%d" % [station, epoch, k], "class": cls, "name": NAMES[at], "faction": faction,
			"used": faction == USED_FACTION, "rep": NEEDS.get(cls, 0) as int, "seed": rng.randi()})
	return out


static func _slot(state: GameState, entry: Dictionary, key: String) -> Dictionary:
	for slot in _slots(state, entry):
		if slot["key"] == key:
			return slot
	return {}


static func _price(state: GameState, slot: Dictionary, rec: Dictionary, system := -1) -> int:
	var t := Tuning.g()
	var v := (rec["value"] as float) * FactionSites.hull_factor(state, system)
	var faction := slot["faction"] as String
	# A good name with the faction's trading house takes something off; with the allied discount never more than the cap.
	var off := Houses.discount(state, faction)
	if slot["used"] as bool:
		return state.price(ceili(v * t.hull_used_factor * (1.0 - minf(off, MAX_DISCOUNT))))
	if state.rep(faction) >= GameState.ALLIED_FROM:
		off += t.hull_allied_discount
	return state.price(ceili(v * t.hull_new_factor * (1.0 - minf(off, MAX_DISCOUNT))))


static func _sold(state: GameState, entry: Dictionary, key: String) -> bool:
	var rec := state.hulls_sold.get(entry.get("id", ""), {}) as Dictionary
	return not rec.is_empty() and int(rec.get("epoch", -1) as float) == _epoch(state) and (rec.get("keys", []) as Array).has(key)


static func _mark_sold(state: GameState, station: String, key: String) -> void:
	var now := _epoch(state)
	for id: String in state.hulls_sold.keys():
		if int((state.hulls_sold[id] as Dictionary).get("epoch", -1) as float) != now:
			state.hulls_sold.erase(id)
	var rec := state.hulls_sold.get(station, {"epoch": now, "keys": []}) as Dictionary
	(rec["keys"] as Array).append(key)
	state.hulls_sold[station] = rec


static func _free_name(state: GameState, wanted: String) -> String:
	var taken := {}
	for e in state.hangar:
		taken[e.get("name", "")] = true
	var at := maxi(NAMES.find(wanted), 0)
	for k in NAMES.size():
		var name := NAMES[(at + k) % NAMES.size()]
		if not taken.has(name):
			return name
	return wanted


## The ship as `SaveGame._ship_snapshot` writes one that lies still and empty.
static func _snapshot(rec: Dictionary, kit: int) -> Dictionary:
	var g := rec["grid"] as VoxelGrid
	var vs := rec["voxel_size"] as float
	return {"grid": GridCodec.encode(g), "voxel_size": vs, "origin_offset": GridCodec.vec_out(-Vector3(g.sx, g.sy, g.sz) * 0.5 * vs),
		"xform": GridCodec.xform_to_array(Transform3D.IDENTITY), "faction": kit,
		"cockpit": GridCodec.vec_out(rec["cockpit"] as Vector3), "cargo": {}, "goods": {}, "mode": Ship.Mode.MINING, "team": 0,
		"design": GridCodec.encode(rec["design"] as VoxelGrid), "system_version": SystemDef.VERSION}


# --- the hulls -------------------------------------------------------------------------------------

static func _cache_key(slot: Dictionary) -> String:
	return "%s|%d" % [slot["key"], slot["seed"]]


## The made hull of a slot; {} while a worker is at it and `wait` is false.
static func _record(slot: Dictionary, wait: bool) -> Dictionary:
	var k := _cache_key(slot)
	if _cache.has(k):
		var held := _cache[k] as Dictionary
		_cache.erase(k)  # in again at the end: what is looked at stays
		_cache[k] = held
		return held
	if not _jobs.has(k):
		_start(slot, k)
	if not wait and not (_jobs[k] as ShipPrep).done():
		return {}
	return _collect(k)


static func _start(slot: Dictionary, k: String) -> void:
	# The tables a worker reads are made here, on the main thread.
	Fleet.warm_up()
	ShipClasses.all()
	Weapons.shields()
	Tuning.g()
	var root := (Engine.get_main_loop() as SceneTree).root
	if not root.tree_exiting.is_connected(HullMarket._reap):
		root.tree_exiting.connect(HullMarket._reap)
	var made := _make.bind(_player_class(slot["class"] as String), slot["faction"] as String, slot["seed"] as int,
			slot["used"] as bool, slot.get("shares", Vector2.ZERO) as Vector2)
	if slot.has("kit"):   # one that is shown in the world: its meshes are worked out as well
		var kit := slot["kit"] as int
		var layers := FactionKits.get_kit(kit).role_layer()
		_jobs[k] = ShipPrep.start(func() -> Array:
			var recs := made.call() as Array
			ShipPrep.hull(recs[0] as Dictionary, kit, layers)
			return recs)
		return
	_jobs[k] = ShipPrep.start(made)


static func _collect(k: String) -> Dictionary:
	var rec := (_jobs[k] as ShipPrep).take()[0] as Dictionary
	_jobs.erase(k)
	_cache[k] = rec
	while _cache.size() > CACHE_MAX:
		_cache.erase(_cache.keys()[0])
	return rec


static func _reap() -> void:
	settle()
	_cache.clear()


## The class as the player builds it: his block size, his block budget, always a cargo bay, a warship with mounts and
## thrusters for its `ARMS`. A class of larger blocks stays near its shortest length, else it would not fit the budget.
static func _player_class(id: String) -> ShipClassDef:
	var cls := ShipClasses.get_def(id).duplicate() as ShipClassDef
	if cls.voxel_size > Ship.BASE_VOXEL_M:
		cls.voxel_size = Ship.BASE_VOXEL_M
		cls.length_max_m = cls.length_min_m + LENGTH_SPAN_M
		cls.npc_cells_max = cls.player_budget
	cls.npc_cells_max = mini(cls.npc_cells_max, cls.player_budget)
	cls.cargo_units = maxi(cls.cargo_units, CARGO_MIN_UNITS)
	if ARMS.has(id):
		cls.turrets = (ARMS[id]["turrets"] as Array).size()
		cls.thruster_units_min = ARMS[id]["thrusters"] as int
	return cls


## Worker: fits a hull, wears it when it is used and works out what the market shows of it. Returns [record].
static func _make(cls: ShipClassDef, faction: String, seed_value: int, used: bool, shares := Vector2.ZERO) -> Array:
	var fit := {}
	for attempt in TRIES:
		var s := seed_value + attempt * 7919
		var hull := ShipGen.make(cls, faction, s)
		ShipGen.running_lights(hull, cls.id)
		fit = ShipFitter.fit(hull, cls, s)
		if _sound(fit["grid"] as VoxelGrid, cls):
			break
	var design := fit["grid"] as VoxelGrid
	if ARMS.has(cls.id):
		design = _armed(design, cls)
	var cockpit := fit["cockpit"] as Vector3
	var grid := design.copy()
	if used:
		grid = _wear(grid, cockpit, Galaxy.make_rng(Galaxy.mix(SALT, seed_value)), shares)
	var value := Economy.value_cr(material(grid))
	return [{"grid": grid, "design": design, "voxel_size": cls.voxel_size, "cockpit": cockpit, "bill_full": material(design),
		"value": value, "sheet": _sheet(grid, design, cls, value)}]


## `g` with the arms of its class. A hull too light for the mounts of its class gets a thicker skin inside.
static func _armed(g: VoxelGrid, cls: ShipClassDef) -> VoxelGrid:
	var out := g.grown(Vector3i.ZERO, Vector3i(g.sx, g.sy, g.sz))
	var row := ARMS[cls.id] as Dictionary
	var report: Array[String] = []
	var turrets: Array[String] = []
	turrets.assign(row["turrets"] as Array)
	Loadouts._add_shields(out, row["shields"] as int, 0, report)
	_thicken(out, _least_blocks(cls))
	Loadouts._arm_turrets(out, turrets, report)
	return out


## Blocks from which a hull counts as `cls` when mounts are given out (`ShipClasses.hull_class`), with some to lose.
static func _least_blocks(cls: ShipClassDef) -> int:
	var below := 0
	for d in ShipClasses.all():
		if d.military and d.length_min_m < cls.length_min_m:
			below = maxi(below, d.player_budget)
	return mini(ceili(float(below) * 1.03), cls.player_budget)


## Fills the hollow of the hull with plain blocks, layer by layer from the skin inwards, until it has `goal` blocks.
static func _thicken(g: VoxelGrid, goal: int) -> void:
	var hollow := ShipFitter._interior(g)
	while g.count < goal:
		var layer := PackedInt32Array()
		for i in hollow.size():
			if hollow[i] == 0:
				continue
			for o in g.nb:
				if g.cells[i + o] != 0:
					layer.append(i)
					break
		if layer.is_empty():
			return
		for i in layer:
			if g.count >= goal:
				return
			var c := g.coords(i)
			g.set_at(c.x, c.y, c.z, Blocks.HULL)
			hollow[i] = 0


## The rules a ship of the player passes, and what every hull for sale has.
static func _sound(g: VoxelGrid, cls: ShipClassDef) -> bool:
	if g.first_of(Blocks.CORE) < 0 or Modules.units(g, Blocks.THRUSTER) < 1 or Modules.units(g, Blocks.CARGO) < 1 \
			or g.count > cls.player_budget:
		return false
	var box := ShieldSystem._grid_bounds(g).size
	var length := box[box.max_axis_index()] * cls.voxel_size
	var points := DesignSheet.live(g, cls.voxel_size)["points"] as Dictionary
	return length >= cls.length_min_m and length <= cls.length_max_m \
			and ShipClasses.hardpoint_refusal(length, g.count, {}, points, 5) == ""


static func _sheet(grid: VoxelGrid, design: VoxelGrid, cls: ShipClassDef, value: float) -> Dictionary:
	var vs := cls.voxel_size
	var live := DesignSheet.live(grid, vs, Ship.drive_scale_of(vs), 1.0, Ship.cargo_scale_of(vs))
	var points := live["points"] as Dictionary
	var box := ShieldSystem._grid_bounds(design).size
	var hp := 0.0
	var full := 0.0
	for i in design.cells.size():
		if design.cells[i] != 0:
			full += design.hp[i]
		if grid.cells[i] != 0:
			hp += grid.hp[i]
	return {"class": cls.id, "length_m": box[box.max_axis_index()] * vs, "blocks": grid.count, "blocks_full": design.count,
		"hp_share": hp / maxf(full, 1.0), "goods_cap": live["goods"], "ore_cap": live["ore"], "accel": live["accel"],
		"shield": live["shield"], "weapons": (points["s"] as int) + (points["m"] as int) + (points["l"] as int),
		"value_cr": roundi(value)}


# --- wear ------------------------------------------------------------------------------------------

## A used hull: holes in clusters down to a share of the blocks (between `shares`, by default those of a used hull for
## sale), and worn hit points. The core, the hull round the cockpit, a cargo bay and one thruster for every way thrusters
## face stay, and nothing hangs loose.
static func _wear(g: VoxelGrid, cockpit: Vector3, rng: RandomNumberGenerator, shares := Vector2.ZERO) -> VoxelGrid:
	if g.first_of(Blocks.CORE) < 0:
		return g
	var t := Tuning.g()
	var full := g.count
	var span := shares if shares != Vector2.ZERO else Vector2(t.hull_used_share_min, t.hull_used_share_max)
	var goal := roundi(float(full) * rng.randf_range(span.x + 0.03, span.y - 0.03))
	var least := ceili(float(full) * span.x)
	var keep := _kept(g, cockpit)
	for attempt in 300:
		if g.count <= goal:
			break
		var blob := _blob(g, keep, rng, rng.randi_range(8, maxi(12, full / 30)))
		if blob.is_empty():
			continue
		var trial := g.copy()
		for i in blob:
			trial.set_index(i, 0)
		if _prune(trial, keep) and trial.count >= least:
			g = trial
	for i in g.cells.size():
		var id := g.cells[i]
		if id != 0 and id != Blocks.CORE and rng.randf() < 0.45:
			g.hp[i] = Blocks.HP[id] * rng.randf_range(0.25, 0.9)
	return g


## The whole module at cell `i`, or the cell alone.
static func _part(g: VoxelGrid, i: int) -> PackedInt32Array:
	var anchor := Modules.find_anchor(g, g.coords(i))
	if anchor == Modules.NONE:
		return PackedInt32Array([i])
	var out := PackedInt32Array()
	for c in Modules.module_cells(g, anchor):
		out.append(g.index(c.x, c.y, c.z))
	return out


## Cells that wear never takes: index -> true.
static func _kept(g: VoxelGrid, cockpit: Vector3) -> Dictionary:
	var keep := {}
	var add := func(i: int) -> void:
		for j in _part(g, i):
			keep[j] = true
	var core := g.first_of(Blocks.CORE)
	for i in g.cells.size():
		if g.cells[i] == Blocks.CORE:
			keep[i] = true
	var seat := Vector3i(cockpit.floor())
	for z in range(seat.z - 2, seat.z + 3):
		for y in range(seat.y - 2, seat.y + 3):
			for x in range(seat.x - 2, seat.x + 3):
				if g.get_at(x, y, z) != 0:
					add.call(g.index(x, y, z))
	var bays := Modules.anchors(g, Blocks.CARGO)
	if not bays.is_empty():
		add.call(bays[0])
	var faces := {}
	for i in Modules.anchors(g, Blocks.THRUSTER):
		if not faces.has(g.rot[i] / 4):
			faces[g.rot[i] / 4] = true
			add.call(i)
	# The cockpit can sit above the hull: what is kept must hang on the core, so the way to it is kept too.
	var from := {core: core}
	var queue := PackedInt32Array([core])
	var head := 0
	while head < queue.size():
		var i := queue[head]
		head += 1
		for o in g.nb:
			if g.cells[i + o] != 0 and not from.has(i + o):
				from[i + o] = i
				queue.append(i + o)
	for i: int in keep.keys():
		var k := i
		while from.has(k) and k != core:
			k = from[k] as int
			keep[k] = true
	return keep


## Up to `size` blocks in one lump starting at a surface cell, modules whole.
static func _blob(g: VoxelGrid, keep: Dictionary, rng: RandomNumberGenerator, size: int) -> PackedInt32Array:
	var out := PackedInt32Array()
	var start := -1
	for attempt in 400:
		var i := rng.randi_range(0, g.cells.size() - 1)
		if g.cells[i] == 0 or keep.has(i):
			continue
		for o in g.nb:
			if g.cells[i + o] == 0:
				start = i
				break
		if start >= 0:
			break
	if start < 0:
		return out
	var taken := {}
	var queue := PackedInt32Array([start])
	var head := 0
	while head < queue.size() and out.size() < size:
		var i := queue[head]
		head += 1
		if taken.has(i) or keep.has(i) or g.cells[i] == 0:
			continue
		var part := _part(g, i)
		var held := false
		for j in part:
			held = held or keep.has(j)
		if held:
			continue
		for j in part:
			if not taken.has(j):
				taken[j] = true
				out.append(j)
				for o in g.nb:
					queue.append(j + o)
	return out


## Takes what no longer hangs on the core, whole modules included. False when a kept cell would be among it.
static func _prune(g: VoxelGrid, keep: Dictionary) -> bool:
	var start := g.first_of(Blocks.CORE)
	var seen := PackedByteArray()
	seen.resize(g.cells.size())
	seen[start] = 1
	var queue := PackedInt32Array([start])
	var head := 0
	var nb := g.nb
	var cells := g.cells
	while head < queue.size():
		var i := queue[head]
		head += 1
		for o in nb:
			var j := i + o
			if cells[j] != 0 and seen[j] == 0:
				seen[j] = 1
				queue.append(j)
	for i in cells.size():
		if cells[i] != 0 and seen[i] == 0:
			if keep.has(i):
				return false
			g.set_index(i, 0)
	return true
