class_name Plunder
## What can be taken from pirates: the hoard of a nest, which drifts free in crates when the nest's core is gone, and
## the cargo a shot pirate ship leaves. Static rules and the numbers for them; the crates are `LootContainer`s.

## Worth of a small nest's hoard in base credits (`Economy.BASE_PRICE`) per ring, the factor of a large one and the
## spread of both.
const NEST_CR := 1500.0
const LARGE_MULT := 2.5
const SPREAD := 0.15
## Most of the robbed goods (`EconSim.loot_value`) one hoard holds on top, in credits.
const LOOT_CAP := 10000.0
const KIT_CHANCE := 0.35
## Ring -> the dear module kits a hoard of that ring may hold.
const KITS := {
	4: ["kit_cannon_m", "kit_missile_m", "kit_flak_m", "kit_shield_m"],
	5: ["kit_laser_l", "kit_rail_l", "kit_torpedo_l", "kit_cargo_l"],
	6: ["kit_rail_l", "kit_torpedo_l", "kit_shield_l", "kit_thruster_l", "kit_jump"],
}
const HOARD_LIFE_S := 1800.0
const CRATE_UNITS := 120
const CRATES_MAX := 6
## Units of a whole hoard at most (worth moves from the cheap goods to the dearest), so six crates of `CRATE_UNITS`
## always carry it.
const HOARD_UNITS_MAX := 420.0
## What a depot holds on top: units of one good at most, worth about its hoard again, in two crates of its own.
const DEPOT_UNITS := 240
## Key prefix in `GameState.destroyed_npc` (saved with it): credits of a nest's `loot_value` that hoards have taken out.
const TAKEN := "plunder_taken:"
## Cargo of a shot pirate: worth per class in base credits, the chance of a crate (1 where none is named), the step per
## ring.
const CLASS_CR := {"fighter": 60.0, "corvette": 150.0, "frigate": 500.0, "cruiser": 1800.0, "capital": 6000.0}
const CLASS_CHANCE := {"fighter": 0.3, "corvette": 0.5}
const RING_STEP := 0.15
## Loot crates in one system; the oldest small one goes first.
const CRATE_CAP := 24
const SMALL := &"plunder_small"
## Items (`Items`): own random streams, so the goods of a hoard and of a shot pirate stay as they are.
const ITEM_SALT := 0x17e3
const DROP_SALT := 0xd209
## Purple in a large nest from this ring on, and its chance; the same for a relic core.
const PURPLE_RING := 5
const PURPLE_CHANCE := 0.25
const RELIC_CHANCE := 0.15
## Meta on a pirate of a system: its number there, the same after a reload.
const SLOT := &"drop_slot"
const SLOT_NEXT := &"drop_slot_next"
## Key prefix in `GameState.destroyed_npc`: how often the player's side shot the pirate of one slot, so a reload does not
## reroll its drop and the next one in that slot rolls anew.
const SHOT := "drops:"

static var _rng := RandomNumberGenerator.new()


## Goods pirates steal and need, the deep metals only where their ore is.
static func goods_for(ring: int) -> Array[String]:
	var out: Array[String] = [Economy.PARTS, Economy.ELECTRONICS, Economy.MUNITIONS, Economy.SUPPLIES, Economy.ALLOY, Economy.STEEL]
	var ores := SystemContent.ores_for_ring(ring)
	if ores.has(Blocks.TITANIUM_ORE):
		out.append(Economy.TITANIUM)
	if ores.has(Blocks.IRIDIUM_ORE):
		out.append(Economy.IRIDIUM)
	return out


static func _price(item: String) -> float:
	return Economy.BASE_PRICE[item] as float


static func _draw(list: Array[String], rng: RandomNumberGenerator) -> String:
	return list.pop_at(rng.randi() % list.size()) as String


## The hoard of the nest `entry` in system `info` as it is now: item -> units, parts with tiers and their materials
## included, by the kind of the nest (`NestKinds`). The same for the same galaxy seed, station and life of the nest (the respawn time in `destroyed_npc`), so it
## can be asked before the attack and survives a reload; only what the nest robbed since adds to its goods.
static func hoard(state: GameState, info: SystemInfo, entry: Dictionary) -> Dictionary:
	var id := entry.get("id", "") as String
	var rng := Galaxy.make_rng(Galaxy.mix(Galaxy.mix(state.galaxy.seed, hash(id)), int(state.destroyed_npc.get(id, 0.0) as float)))
	var ring := maxi(info.ring, 1)
	var worth := NEST_CR * ring * (LARGE_MULT if (entry.get("size", 0) as int) >= 1 else 1.0)
	worth *= rng.randf_range(1.0 - SPREAD, 1.0 + SPREAD)
	worth += robbed(state, info, entry)
	var kit := ""
	if info.ring >= 4 and rng.randf() < KIT_CHANCE:
		var kits := KITS[mini(info.ring, 6)] as Array
		kit = kits[rng.randi() % kits.size()] as String
	# One dear good is always among them, so a rich hoard stays within its crates.
	var rest := goods_for(info.ring)
	var dear: Array[String] = [Economy.ALLOY, Economy.ELECTRONICS]
	var picked: Array[String] = [_draw(dear, rng)]
	rest.erase(picked[0])
	for i in rng.randi_range(2, 4):
		picked.append(_draw(rest, rng))
	var weights: Array[float] = []
	var sum := 0.0
	for item in picked:
		weights.append(rng.randf_range(0.6, 1.4))
		sum += weights[-1]
	var out := {}
	for i in picked.size():
		out[picked[i]] = maxf(roundf(worth * weights[i] / sum / _price(picked[i])), 1.0)
	_compact(out)
	if NestKinds.of_entry(entry) == NestKinds.Kind.DEPOT:
		var more := _depot_extra(info.ring, worth)
		for item: String in more:
			out[item] = (out.get(item, 0.0) as float) + (more[item] as float)
	if kit != "":
		out[kit] = 1.0
	out.merge(_hoard_items(state, info, entry))
	return out


## A depot's own store: one good worth `worth`, the cheapest of which `DEPOT_UNITS` units are enough.
static func _depot_extra(ring: int, worth: float) -> Dictionary:
	var goods := goods_for(ring)
	goods.sort_custom(func(a: String, b: String) -> bool: return _price(a) < _price(b))
	var pick := Economy.ELECTRONICS
	for item in goods:
		if _price(item) * DEPOT_UNITS >= worth:
			pick = item
			break
	return {pick: minf(roundf(worth / _price(pick)), DEPOT_UNITS)}


## One item per started two rings, yellow, from ring 3 one of them red, in a large nest deep out maybe one purple (each a
## tier higher in a gun nest, up to what the ring drops); pirate tech and maybe a relic core. The region is the one of the system's founder, so a change of owner does not move it.
static func _hoard_items(state: GameState, info: SystemInfo, entry: Dictionary) -> Dictionary:
	var id := entry.get("id", "") as String
	var life := int(state.destroyed_npc.get(id, 0.0) as float)
	var rng := Galaxy.make_rng(Galaxy.mix(Galaxy.mix(Galaxy.mix(state.galaxy.seed, hash(id)), life), ITEM_SALT))
	var ring := maxi(info.ring, 1)
	var tiers: Array[int] = []
	for i in ceili(ring / 2.0):
		tiers.append(2)
	if ring >= 3:
		tiers[0] = 3
	if (entry.get("size", 0) as int) >= 1 and ring >= PURPLE_RING and rng.randf() < PURPLE_CHANCE:
		tiers[1] = 4
	var better := NestKinds.of_entry(entry) == NestKinds.Kind.GUNS
	var cap := Items.max_drop_tier(ring)
	var out := {}
	for tier in tiers:
		var pool := Items.pool(info.founder, ring, "drop", mini(tier + 1, maxi(cap, tier)) if better else tier)
		if pool.is_empty():
			pool = Items.pool(info.founder, ring, "drop", tier)
		if pool.is_empty():
			continue
		var item := pool[rng.randi() % pool.size()]
		out[item] = (out.get(item, 0.0) as float) + 1.0
	out[Economy.PIRATE_TECH] = ring * 2.0
	if ring >= PURPLE_RING and rng.randf() < RELIC_CHANCE:
		out[Economy.RELIC_CORE] = 1.0
	return out


## True for parts with tiers and their materials: what takes hold room by its own volume and comes in whole pieces.
static func is_piece(key: String) -> bool:
	return Items.volume(key) > 0


## Worth of a load in credits.
static func worth(goods: Dictionary) -> float:
	var sum := 0.0
	for key: String in goods:
		var each := float(Items.value_cr(key))
		if each <= 0.0:
			var kit: Variant = Economy.KIT_ITEMS.find_key(key)
			each = float(Trade.kit_price(kit as int)) if kit != null else (Economy.BASE_PRICE.get(key, 0.0) as float)
		sum += each * (goods[key] as float)
	return sum


## The item of a load with the highest tier, then the highest value; "" without one.
static func best_item(goods: Dictionary) -> String:
	var best := ""
	var rank := -1
	for key: String in goods:
		var item := Items.parse(key)
		if item.is_empty():
			continue
		var r := (item["tier"] as int) * 10000000 + Items.value_cr(key)
		if r > rank:
			rank = r
			best = key
	return best


## "Hoard: about 9 000 Cr, Red Cannon M"
static func hoard_line(goods: Dictionary) -> String:
	var line := "Hoard: about %s" % Hud.format_credits(maxi(roundi(worth(goods) / 500.0) * 500, 500))
	var best := best_item(goods)
	if best != "":
		var item := Items.parse(best)
		line += ", %s %s" % [Items.tier_name(item["tier"] as int), Items.base_name(item["base"] as String)]
	return line


## Moves worth from the cheap goods into the dearest one until the units fit `HOARD_UNITS_MAX`.
static func _compact(goods: Dictionary) -> void:
	var items: Array = goods.keys()
	items.sort_custom(func(a: String, b: String) -> bool: return _price(a) < _price(b))
	var top := items[-1] as String
	var over := -HOARD_UNITS_MAX
	for item: String in items:
		over += goods[item] as float
	for item: String in items:
		if over <= 0.0 or item == top:
			break
		var ratio := _price(item) / _price(top)
		if ratio >= 1.0:
			break
		var cut := minf(ceilf(over / (1.0 - ratio)), (goods[item] as float) - 1.0)
		var add := roundf(cut * ratio)
		goods[item] = (goods[item] as float) - cut
		goods[top] = (goods[top] as float) + add
		over -= cut - add


## Credits of robbed goods the next hoard of this nest holds (the running total is never touched: others read it).
static func robbed(state: GameState, info: SystemInfo, entry: Dictionary) -> float:
	if state.sim == null or state.sim.econ == null:
		return 0.0
	var total := state.sim.econ.loot_value.get(info.id, 0.0) as float
	return clampf(total - (state.destroyed_npc.get(TAKEN + (entry.get("id", "") as String), 0.0) as float), 0.0, LOOT_CAP)


## A hoard of three or more goods as at most `CRATES_MAX` crates of one or two goods.
static func split(goods: Dictionary) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var pieces: Array[String] = []
	for item: String in goods:
		if is_piece(item):   # dealt over the crates at the end
			pieces.append(item)
			continue
		var left := roundi(goods[item] as float)
		for k in range(ceili(float(left) / CRATE_UNITS), 0, -1):
			var part := ceili(float(left) / k)
			out.append({item: float(part)})
			left -= part
	var size := func(c: Dictionary) -> float:
		var n := 0.0
		for v: float in c.values():
			n += v
		return n
	while out.size() > CRATES_MAX:
		out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			return a.size() < b.size() or (a.size() == b.size() and (size.call(a) as float) < (size.call(b) as float)))
		var small := out.pop_at(0) as Dictionary
		var into := out[0]
		for item: String in small:
			into[item] = (into.get(item, 0.0) as float) + (small[item] as float)
	if out.is_empty() and not pieces.is_empty():
		out.append({})
	for i in pieces.size():
		out[i % out.size()][pieces[i]] = goods[pieces[i]] as float
	return out


## The crates the hoard of the nest `entry` drifts out in: `split`, and in a depot its own store as two crates more.
static func crates_of(state: GameState, info: SystemInfo, entry: Dictionary) -> Array[Dictionary]:
	var goods := hoard(state, info, entry)
	if NestKinds.of_entry(entry) != NestKinds.Kind.DEPOT:
		return split(goods)
	var plain := entry.duplicate()
	plain.erase("nest")
	var den := hoard(state, info, plain)
	var out := split(den)
	for item: String in goods:
		var more := (goods[item] as float) - (den.get(item, 0.0) as float)
		if more > 0.0:
			out.append({item: ceilf(more / 2.0)})
			out.append({item: floorf(more / 2.0)})
	return out


## The nest `st` lost its core: its hoard drifts free in crates around the wreck, under `host`. Returns how many.
## Call before the respawn time of the nest is written.
static func spill(state: GameState, info: SystemInfo, st: NpcStation, host: Node) -> int:
	var crates := crates_of(state, info, st.entry)
	var key := TAKEN + st.station_id
	var share := robbed(state, info, st.entry)
	if share > 0.0:
		state.destroyed_npc[key] = (state.destroyed_npc.get(key, 0.0) as float) + share
	var cells := Vector3(st.grid.sx, st.grid.sy, st.grid.sz) * st.voxel_size
	var centre := st.to_global(st.origin_offset + cells * 0.5)
	var rng := Galaxy.make_rng(Galaxy.mix(state.galaxy.seed, hash(st.station_id)))
	var turn := rng.randf() * TAU
	for i in crates.size():
		var a := turn + TAU * i / crates.size()
		var dir := Vector3(cos(a), rng.randf_range(-0.2, 0.2), sin(a)).normalized()
		# Half the grid is past the hull and its batteries; the debris flies on beyond the crates.
		var c := LootContainer.drop_many(host, centre + dir * (cells.x * 0.5 + rng.randf_range(10.0, 30.0)), crates[i], HOARD_LIFE_S)
		c.drift = dir * 2.0
	return crates.size()


## Writes the crates that drift in `space` (system `id`), and a hull adrift there (`AdriftHull`), into `state.crates`, so
## that a reload or a trip home does not eat them. Their time runs on in world time.
static func keep_crates(state: GameState, id: int, space: Node) -> void:
	var rows: Array = []
	if space != null and is_instance_valid(space):
		for n: Node in space.find_children("*", "LootContainer", true, false):
			var c := n as LootContainer
			if c.is_queued_for_deletion() or c.total() <= 0.0 or c.life_left <= 0.0 or c.has_meta(SignalSites.CRATE):
				continue   # a signal's or a relic's crate is kept by `SignalSites`, in `GameState.finds`
			var at := c.global_position if c.is_inside_tree() else c.position
			rows.append({"pos": [at.x, at.y, at.z], "goods": c.goods.duplicate(), "until": state.world_time + c.life_left,
					"small": c.has_meta(SMALL)})
		for n: Node in space.find_children("*", "AdriftHull", true, false):
			var h := n as AdriftHull
			if not h.is_queued_for_deletion() and not h.moored and h.until > state.world_time:
				var xform := h.global_transform if h.is_inside_tree() else h.transform
				rows.append({"hull": h.spec.duplicate(), "xform": GridCodec.xform_to_array(xform), "until": h.until})
	if rows.is_empty():
		state.crates.erase(str(id))
	else:
		state.crates[str(id)] = rows


## Puts the crates and the hull of system `id` back under `space` and takes them off the record (`keep_crates` writes it
## anew). Returns how many.
static func put_back_crates(state: GameState, id: int, space: Node) -> int:
	var n := 0
	for v: Variant in state.crates.get(str(id), []) as Array:
		var row := v as Dictionary
		var left := (row.get("until", 0.0) as float) - state.world_time
		if row.has("hull"):
			if left > 0.0 and space is SystemSpace:
				var spec := (row["hull"] as Dictionary).duplicate()
				spec["seed"] = int(spec["seed"] as float)   # a save brings every number back as a float
				AdriftHull.spawn(space, (space as SystemSpace).main, spec, GridCodec.xform_from(row.get("xform"))).cast_off(row["until"] as float)
				n += 1
			continue
		var pos := row.get("pos", []) as Array
		if left <= 0.0 or pos.size() != 3:
			continue
		var c := LootContainer.drop_many(space, Vector3(pos[0] as float, pos[1] as float, pos[2] as float), row.get("goods", {}) as Dictionary, left)
		c.life_left = left   # a rare crate got its longer life when it was dropped, not once more at every load
		if row.get("small", false) as bool:
			c.set_meta(SMALL, true)
		n += 1
	state.crates.erase(str(id))
	return n


## What a shot pirate of `class_id` leaves in `ring`: item -> units, {} for no crate.
static func cargo_of(class_id: String, ring: int, rng: RandomNumberGenerator) -> Dictionary:
	var cls := class_id if CLASS_CR.has(class_id) else "fighter"
	if rng.randf() >= (CLASS_CHANCE.get(cls, 1.0) as float):
		return {}
	var worth := (CLASS_CR[cls] as float) * (1.0 + RING_STEP * ring)
	var kinds := 1 if worth < 400.0 else 2
	var share := worth / kinds
	# Goods of which the share is at least one unit and not more than a crate full.
	var fit := goods_for(ring).filter(func(item: String) -> bool:
		return _price(item) <= share * 1.2 and share / _price(item) <= CRATE_UNITS)
	var out := {}
	for i in kinds:
		var item := _draw(fit, rng)
		out[item] = maxf(roundf(share / _price(item)), 1.0)
	return out


## A ship of `m`'s world died (`Main._on_ship_died`): a pirate the player's side shot leaves its cargo at `at`.
static func on_ship_died(m: Main, s: Ship, at: Vector3) -> LootContainer:
	if s == m.player or s is Drone or s.is_escape or s.has_meta(Spawner.TAG) or not Hud.is_pirate_ship(s):
		return null
	if Duel.of(m) != null or StationMatch.of(m) != null:
		return null
	if not is_instance_valid(s.last_hit_by) or not _players(m, s.last_hit_by):
		return null
	var cls := s.class_id
	if cls == "":   # a raider of the old blueprint has none: its hull length says it
		var def := ShipClasses.classify(s.length_m())
		cls = def.id if def != null else ""
	var info := m.state.galaxy.get_system(m.state.current_system)
	var goods := cargo_of(cls, info.ring, _rng)
	var items := {}
	if not m.state.creative:
		items = items_of(cls, info, _shot_seed(m, s))
		goods.merge(items)
	if goods.is_empty():
		return null
	var c := LootContainer.drop_many(s.get_parent(), at, goods)
	if items.is_empty():   # the cap never takes a crate with an item
		c.set_meta(SMALL, true)
	_cap(c)
	return c


## The parts a shot pirate of `class_id` leaves in `info`: id -> count, by the drop table of its class one or two rows up
## in the deeper rings. A rolled grey is nothing: the goods of the crate stand for it.
static func items_of(class_id: String, info: SystemInfo, seed_value: int) -> Dictionary:
	var rng := Galaxy.make_rng(seed_value)
	var row := Items.row_for(class_id if CLASS_CR.has(class_id) else "fighter", info.ring)
	var def := Items.drop_row(row)
	var out := {}
	if rng.randf() >= (def.get("chance", 0.0) as float):
		return out
	for i in 1 + (def.get("extra", 0) as int):
		var tier := Items.drop_tier(rng, row, info.ring)
		if tier == 0:
			continue
		var pool := Items.pool(info.founder, info.ring, "drop", tier)
		if pool.is_empty():
			continue
		var item := pool[rng.randi() % pool.size()]
		out[item] = (out.get(item, 0.0) as float) + 1.0
	return out


## Seed of the drop of `s`: the system, its wave or patrol and its number in it, and how often that one was shot.
static func _shot_seed(m: Main, s: Ship) -> int:
	var slot := _slot_of(m, s)
	var key := "%s%d:%s" % [SHOT, m.state.current_system, slot]
	var n := m.state.destroyed_npc.get(key, 0.0) as float
	m.state.destroyed_npc[key] = n + 1.0
	return Galaxy.mix(Galaxy.mix(Galaxy.mix(m.state.galaxy.seed, DROP_SALT), hash(key)), int(n))


## "raid<wave>:<i>", "siege:<i>", "system:<i>" (the order the pirates of the system were built in) or the class alone.
static func _slot_of(m: Main, s: Ship) -> String:
	if m.raid != null:
		for i in m.raid._entries.size():
			if is_same(m.raid._entries[i]["ship"], s):
				return "raid%d:%d" % [m.raid.raid_index, i]
		for i in m.raid._attack_entries.size():
			if is_same(m.raid._attack_entries[i]["ship"], s):
				return "siege:%d" % i
	if m.system != null:
		# All are numbered at the first death, before a freed ship leaves the list and moves the others up.
		var n := m.system.get_meta(SLOT_NEXT, 0) as int
		for p in m.system.pirates():
			if not p.has_meta(SLOT):
				p.set_meta(SLOT, n)
				n += 1
		m.system.set_meta(SLOT_NEXT, n)
		if s.has_meta(SLOT):
			return "system:%d" % (s.get_meta(SLOT) as int)
	return s.class_id


## A seat's ship, the player's station (its turrets fire as the station) or a drone of either.
static func _players(m: Main, by: Node) -> bool:
	var drone := by as Drone
	if drone != null:
		var carrier: Variant = drone.carrier
		return is_instance_valid(carrier) and _players(m, carrier as Node)
	if by is Station or by == m.player:
		return true
	return by is Ship and m.seats != null and m.seats.seat_of_ship(by as Ship) != null


## `_players`, or a ship that flies for the player: a captain's, a wingman's.
static func side_of_player(m: Main, by: Node) -> bool:
	if _players(m, by):
		return true
	var s := by as Ship
	if s == null:
		return false
	var w := Wingmen.of(m)
	return (m.crew != null and m.crew.ships().has(s)) or (w != null and w.is_wingman_ship(s))


static func _cap(new_crate: LootContainer) -> void:
	var system := Sensors.system_of(new_crate)
	var count := 0
	var oldest: LootContainer = null
	for n: Node in new_crate.get_tree().get_nodes_in_group("loot"):
		var c := n as LootContainer
		if c == null or c.is_queued_for_deletion() or Sensors.system_of(c) != system:
			continue
		count += 1
		if c.has_meta(SMALL) and (oldest == null or c.life_left < oldest.life_left):
			oldest = c
	if count > CRATE_CAP and oldest != null:
		oldest.queue_free()
