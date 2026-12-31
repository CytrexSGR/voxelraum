class_name Fitting
## Which part carries which item, and the exchange (docs/plan-sandbox-2-items.md, lane B). `home` is the home station
## while the ship is docked there, else null: at home items come from and go to the storage, elsewhere the goods hold.
## The item leaves its source before it is on the part, and a refusal changes nothing.

## Order of `mounts`: by what the part does.
const RANKS := 4
const EPS := 0.0001


static func _rank(base: String) -> int:
	match Items.family_of(base):
		"shield":
			return 1
		"thruster":
			return 2
		"cargo":
			return 3
	return 0


## Every part of `body` that can carry an item: [{"cell": Vector3i, "block": int, "base_ids": Array[String], "item": String
## ("" = grey standard part), "label": String}], weapons first.
static func mounts(body: VoxelBody) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if body == null or body.grid == null:
		return out
	var g := body.grid
	var blocks := Items.blocks()
	# Stable within a rank: the base table's order, then the cell index.
	for rank in RANKS:
		for block in blocks:
			var bases := Items.bases_for_block(block)
			if _rank(bases[0]) != rank:
				continue
			var i := g.cells.find(block, 0)
			while i >= 0:
				var at := g.coords(i)
				var item := g.items.get(at, "") as String
				out.append({"cell": at, "block": block, "base_ids": bases, "item": item,
						"label": Items.base_name(bases[0])})
				i = g.cells.find(block, i + 1)
	return out


## The anchor cell of the part that cell `c` belongs to and that can carry an item, `Modules.NONE` for any other cell.
static func mount_at(body: VoxelBody, c: Vector3i) -> Vector3i:
	if body == null or body.grid == null or body.grid.get_at(c.x, c.y, c.z) == 0:
		return Modules.NONE
	var at := Modules.find_anchor(body.grid, c)
	if at == Modules.NONE or Items.bases_for_block(body.grid.get_at(at.x, at.y, at.z)).is_empty():
		return Modules.NONE
	return at


## Items in `source` ({key: units}, the goods of a hold or a storage) that go onto the part at `cell`, best first.
static func fitting(body: VoxelBody, cell: Vector3i, source: Dictionary) -> Array[String]:
	var out: Array[String] = []
	if body == null or body.grid == null:
		return out
	var on := body.grid.get_at(cell.x, cell.y, cell.z)
	for key: String in source:
		if (source[key] as float) >= 1.0 - EPS and Items.fits(key, on):
			out.append(key)
	out.sort_custom(func(a: String, b: String) -> bool:
		var ia := Items.parse(a)
		var ib := Items.parse(b)
		if ia["tier"] != ib["tier"]:
			return (ia["tier"] as int) > (ib["tier"] as int)
		var va := Items.composite(ia["base"] as String, Items.derive(a))
		var vb := Items.composite(ib["base"] as String, Items.derive(b))
		return a < b if is_equal_approx(va, vb) else va > vb)
	return out


## What can be fitted from where he is: the storage and the hold at home, the hold elsewhere, the storage alone for the
## station's own guns.
static func stock(body: VoxelBody, ship: Ship, home: Station) -> Dictionary:
	var out := {}
	var sources: Array[Dictionary] = []
	if home != null:
		sources.append(home.storage)
	if ship != null and body != home:
		sources.append(ship.goods)
	for source in sources:
		for key: String in source:
			out[key] = (out.get(key, 0.0) as float) + (source[key] as float)
	return out


## Puts item `id` from the storage (at home) or the hold on the part at `cell`; what was there goes back to where the new
## one came from. "" when done, else why nothing changed.
static func fit(body: VoxelBody, cell: Vector3i, id: String, ship: Ship, home: Station) -> String:
	var why := _refusal(body, cell, ship, home)
	if why != "":
		return why
	if not Items.is_item(id):
		return "Not an item"
	if not Items.fits(id, body.grid.get_at(cell.x, cell.y, cell.z)):
		return "Wrong part for this item"
	var old := body.grid.items.get(cell, "") as String
	if old == id:
		return "That item is fitted already"
	var from_storage := home != null and (body == home or home.amount(id) >= 1.0 - EPS)
	if from_storage:
		if home.amount(id) < 1.0 - EPS:
			return "Not in the storage"
	elif ship == null or (ship.goods.get(id, 0.0) as float) < 1.0 - EPS:
		return "Not in the storage or the hold" if home != null else "Not in your hold"
	elif old != "":
		var more := float(Items.volume(old) - Items.volume(id))
		if more > 0.0 and more > ship.goods_room() + EPS:
			return "No room in the hold for the fitted item"
	if from_storage:
		_from_storage(home, id)
	else:
		ship.take_hold(id, 1.0)
	body.take_item(cell)
	why = body.fit_item(cell, id)
	var back := old if why == "" else id
	if why != "" and old != "":
		body.fit_item(cell, old)
	if back != "":
		if from_storage:
			_to_storage(home, back)
		else:
			ship.give_back(back, 1.0)
	return why


## Takes the item off the part at `cell`: into the storage at home, else into the hold. "" when done, else why not.
static func take(body: VoxelBody, cell: Vector3i, ship: Ship, home: Station) -> String:
	var why := _refusal(body, cell, ship, home)
	if why != "":
		return why
	var id := body.grid.items.get(cell, "") as String
	if id == "":
		return "Nothing fitted there"
	if home == null and float(Items.volume(id)) > ship.goods_room() + EPS:
		return "No room in the hold"
	body.take_item(cell)
	if home != null:
		_to_storage(home, id)
	else:
		ship.give_back(id, 1.0)
	return ""


static func _refusal(body: VoxelBody, cell: Vector3i, ship: Ship, home: Station) -> String:
	if body == null or body.grid == null:
		return "No part there"
	if body != ship and body != home:
		return "Dock at your station for that"
	if mount_at(body, cell) != cell:
		return "No part to fit it to here"
	return ""


# --- moving one unit -----------------------------------------------------------------------

## One `id` into the purse that build mode uses: the station's storage (never capped: an item is not thrown away), or the
## ship's hold while the station is out of reach.
static func stow(purse: BuildPurse, id: String, station: Station, ship: Ship) -> void:
	if purse.is_hold():
		ship.give_back(id, 1.0)
	else:
		_to_storage(station, id)


## Takes one `id` out of that purse again; false when it is not there.
static func unstow(purse: BuildPurse, id: String, station: Station, ship: Ship) -> bool:
	if purse.amount(id) < 1.0 - EPS:
		return false
	if purse.from_ship(id):
		ship.take_hold(id, 1.0)
	else:
		_from_storage(station, id)
	return true


## Every item of `body` into the purse; returns {cell: id} of what left.
static func strip(body: VoxelBody, purse: BuildPurse, station: Station, ship: Ship) -> Dictionary:
	var out := {}
	for c: Vector3i in body.grid.items.keys():
		var id := body.take_item(c)
		if id != "":
			stow(purse, id, station, ship)
			out[c] = id
	return out


static func _to_storage(st: Station, id: String) -> void:
	st.storage[id] = st.amount(id) + 1.0


static func _from_storage(st: Station, id: String) -> void:
	var left := st.amount(id) - 1.0
	if left <= EPS:
		st.storage.erase(id)
	else:
		st.storage[id] = left


# --- numbers -------------------------------------------------------------------------------

## The numbers of the design sheet as fitted: {"dps", "mining", "shield", "shield_regen", "thrust", "goods_cap", "ore_cap", "mass"}.
static func numbers(body: VoxelBody) -> Dictionary:
	var out := {"dps": 0.0, "mining": 0.0, "shield": 0.0, "shield_regen": 0.0, "thrust": 0.0, "goods_cap": 0.0,
			"ore_cap": 0.0, "mass": 0.0}
	if body == null or body.grid == null:
		return out
	var g := body.grid
	var t := Tuning.g()
	var ship := body as Ship
	var kit := body.faction
	var dps := DesignSheet.item_dps(g, kit)
	for block: int in Blocks.NAME.size():
		var d := Weapons.for_block(block)
		if d != null and g.count_of(block) > 0:
			dps += Weapons.dps(d, kit) * float(g.count_of(block))
	out["dps"] = dps
	var cap := 0.0
	var reg := 0.0
	var gens := 0
	for sd in Weapons.shields():
		var n := g.count_of(Blocks.id_by_name(sd.block_name))
		gens += n
		cap += float(n) * sd.capacity * Weapons.flavour_mult("shield", "capacity", kit) * t.shield_mult
		reg += float(n) * sd.regen * Weapons.flavour_mult("shield", "regen", kit) * t.shield_mult
	var add := DesignSheet.item_shield(g, kit)
	var stack := ShieldSystem.stack_factor(gens) * body.shield_scale
	out["shield"] = (cap + add.x) * stack
	out["shield_regen"] = (reg + add.y) * stack
	out["mass"] = (g.m + DesignSheet.item_mass(g)) * body.voxel_size * body.voxel_size * body.voxel_size
	if ship == null:
		return out
	out["thrust"] = Ship.thrust_of(float(Modules.units(g, Blocks.THRUSTER)) + DesignSheet.item_units(g, Blocks.THRUSTER, "thrust"),
			ship.drive_scale)
	var hold := (float(Modules.units(g, Blocks.CARGO)) + DesignSheet.item_units(g, Blocks.CARGO, "units")) \
			* t.cargo_per_block * ship.cargo_scale
	out["goods_cap"] = Tuning.UNLIMITED if t.unlimited_hold else hold
	out["ore_cap"] = Tuning.UNLIMITED if t.unlimited_hold else hold * t.ore_hold_mult
	# The first `max_lasers` fire: with more, the rest adds neither mining nor damage.
	var lasers := Ship.laser_order(g)
	var firing := ship.max_lasers()
	var mining := 0.0
	for k in lasers.size():
		if k < firing:
			mining += t.mining_dps * Ship.laser_mod_at(g, lasers[k], true).mult("mining")
			continue
		var d := Weapons.for_block(g.cells[lasers[k]])
		if d != null:
			out["dps"] = (out["dps"] as float) - Weapons.dps(Weapons.fitted(d, g.items.get(g.coords(lasers[k]), "") as String), kit)
	out["mining"] = mining
	return out
