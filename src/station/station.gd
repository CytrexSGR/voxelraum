class_name Station
extends VoxelBody
## The player's station: a static voxel body with one shared storage (every block of the station
## uses it), a factory that turns ore into goods per `Economy.RECIPES`, and automatic unloading.
## See docs/plan-station.md.

signal destroyed
## A module's state, the layout of the producer modules or a factory setting changed (batch rhythm, never per frame).
signal factory_changed

var team := 0
## item -> amount (float), see Economy.ITEMS.
var storage: Dictionary = {}
var shipyard_level := 1
## Creative mode (Main sets it before `setup_station`): every cost can be paid and nothing is taken or given back.
var free_build := false
## Factory settings of the base (docs/plan-economy.md, Decision 8), saved with the station.
## Anchors (grid cells) of switched-off producer modules: Vector3i -> true. A switched-off module neither eats nor makes.
var factory_off: Dictionary = {}
## Reserve floor per item that no factory may consume below: item -> float. An item without an entry uses the floor
## of the recipe (`"keep"`), so the default is today's behaviour.
var factory_keep: Dictionary = {}
## The benches that make parts with tiers; saved with the factory, runs on while the player is away.
var workshop := Workshop.new(self)
## Bumped whenever the producer anchors change (refresh_counts): FactoryFx lays its lamps out again on a new value.
var layout_rev := 0
var fx: FactoryFx
var rig_fx: RigFx
## What one mining rig digs here: storage item -> units an hour ({} = nothing, `MiningRig`).
var rig_field: Dictionary = {}
## Anchors (grid cells) of the mining rigs, in grid index order.
var rig_cells: Array[Vector3i] = []

## Creative mode only, empty in a campaign: the station as built, cell in the stable frame (`BuildUndo.offset_of`) ->
## Vector3i(id, rot, paint). Building changes it, damage and theft never do: "Repair everything" puts it back.
var design: Dictionary = {}
## Holes that left the design with a removed piece: {"cells": {stable cell: [id, rot]}, "holes": {stable cell: design value}}.
## With every removed block back as it was (`build.undo`), the holes come back too.
var _dropped: Array[Dictionary] = []

var _anchors: Dictionary = {}  # producer block id -> Array[Vector3i] of anchor cells, in grid index order
var _fx_sig := ""
var _layout_sig := ""
var _last_origin := Vector3.ZERO  # origin_offset at the last refresh: a change means the grid grew toward negative
var _origin_known := false
var _notify_accum := 0.0
var _counts: Dictionary = {}  # function id -> units (Modules.units: anchors x power)
var _slots: Dictionary = {}  # factory block id -> Array[Dictionary] of running batches
var _rotate: Dictionary = {}  # factory block id -> recipe index tried first
var _reserved: Dictionary = {}  # item -> output of running batches, counted against capacity
var _alive := true
## The lasting world (docs/plan-server.md): item -> units where the factory stops; empty outside a world (`HomeGuard`).
var ceiling: Dictionary = {}


func setup_station(bp: Dictionary) -> void:
	team = 0
	_alive = true
	var g: VoxelGrid = bp["grid"]
	var vs: float = bp.get("voxel_size", 1.0)
	faction = FactionKits.PLAYER
	setup(g, vs, true)
	storage.clear()
	for item: String in Economy.ITEMS:
		storage[item] = 0.0
	for item: String in Economy.START_STOCK:
		storage[item] = Economy.START_STOCK[item]
	_slots.clear()
	_rotate.clear()
	_reserved.clear()
	factory_off.clear()
	factory_keep.clear()
	workshop.clear()
	_origin_known = false
	_layout_sig = ""
	for id in Economy.producers():
		_slots[id] = [] as Array[Dictionary]
		_rotate[id] = 0
	shipyard_level = Economy.SHIPYARD_MAX_LEVEL if free_build else 1
	if fx == null:
		fx = FactoryFx.new()
		fx.name = "FactoryFx"
		add_child(fx)
		fx.bind(self)
	if rig_fx == null:
		rig_fx = RigFx.new()
		rig_fx.name = "RigFx"
		add_child(rig_fx)
		rig_fx.bind(self)
	refresh_counts()
	_alive = anchor >= 0   # a saved wreck loads without a core: it stays a wreck
	if has_signal("cells_edited") and not is_connected("cells_edited", refresh_counts):
		connect("cells_edited", refresh_counts)
	set_physics_process(true)


## Starts the design: from what `design_fields` wrote into a save, else from what stands now.
func keep_design(saved := {}) -> void:
	design.clear()
	_dropped.clear()
	var f := RaidReport.fix_unpack(saved)
	if not f.is_empty():
		var at := f["cells"] as PackedInt32Array
		var ids := f["ids"] as PackedByteArray
		var rots := f["rots"] as PackedByteArray
		var paints := f["paints"] as PackedByteArray
		for k in ids.size():
			design[Vector3i(at[k * 3], at[k * 3 + 1], at[k * 3 + 2])] = Vector3i(ids[k], rots[k], paints[k])
		return
	var off := BuildUndo.offset_of(self)
	for i in grid.cells.size():
		if grid.cells[i] != 0:
			design[grid.coords(i) + off] = Vector3i(grid.cells[i], grid.rot[i], grid.paint[i])


## The builder changed `cells` (stable frame): the design takes what stands there now.
func design_edited(cells: Array[Vector3i]) -> void:
	if design.is_empty():
		return
	var off := BuildUndo.offset_of(self)
	var cut := {}  # [low, id, size] of the large pieces blocks were taken from -> {cell: [id, rot] it had}
	var painted := {}  # [low, id, size] of the large pieces with a standing block among `cells` -> its paint
	for s in cells:
		var c := s - off
		var id := grid.get_at(c.x, c.y, c.z)
		if id != 0:
			var i := grid.index(c.x, c.y, c.z)
			design[s] = Vector3i(id, grid.rot[i], grid.paint[i])
			var k := Pieces.code_at(grid, c)
			if k != 0:
				painted[[s - Pieces.offset_of(k), id, Pieces.size_of(k)]] = grid.paint[i]
			continue
		var was := design.get(s, Vector3i.ZERO) as Vector3i
		design.erase(s)
		if Pieces.takes(was.x) and was.y != 0:
			var taken := cut.get_or_add([s - Pieces.offset_of(was.y), was.x, Pieces.size_of(was.y)], {}) as Dictionary
			taken[s] = [was.x, was.y]
		# A module he takes down takes the sockets along that were already shot off it.
		if Modules.is_anchor(was.x):
			for o in Modules.footprint(was.x, was.y):
				if Modules.is_filler((design.get(s + o, Vector3i.ZERO) as Vector3i).x):
					design.erase(s + o)
	_restore_dropped()
	for piece: Array in cut:
		var holes := _forget_razed(piece[0] as Vector3i, piece[1] as int, piece[2] as int)
		if not holes.is_empty():
			_dropped.append({"cells": cut[piece], "holes": holes})
	for piece: Array in painted:
		_paint_design(piece[0] as Vector3i, piece[1] as int, piece[2] as int, painted[piece] as int)


## With the last block of a large piece the builder takes down, its destroyed blocks leave the design too
## (docs/plan-parts.md, rule 9). `low` is its low corner in the stable frame. Returns what left, as in the design.
func _forget_razed(low: Vector3i, id: int, n: int) -> Dictionary:
	var out := {}
	if Pieces.stands(grid, low - BuildUndo.offset_of(self), id, n):
		return out
	var cube := Pieces.cube(low, n)
	var codes := Pieces.codes(n)
	for k in cube.size():
		var v := design.get(cube[k], Vector3i.ZERO) as Vector3i
		if v.x == id and v.y == codes[k]:
			out[cube[k]] = v
			design.erase(cube[k])
	return out


## The holes of a removed piece come back when the blocks that were taken stand again (undo), as `Ship._restore_dropped`.
func _restore_dropped() -> void:
	var off := BuildUndo.offset_of(self)
	for n in range(_dropped.size() - 1, -1, -1):
		var cells := _dropped[n]["cells"] as Dictionary
		var back := true
		for s: Vector3i in cells:
			var c := s - off
			var was := cells[s] as Array
			if grid.get_at(c.x, c.y, c.z) != (was[0] as int) or grid.rot[grid.index(c.x, c.y, c.z)] != (was[1] as int):
				back = false
				break
		if not back:
			continue
		var holes := _dropped[n]["holes"] as Dictionary
		for s: Vector3i in holes:
			var c := s - off
			if grid.get_at(c.x, c.y, c.z) == 0:
				design[s] = holes[s]
		_dropped.remove_at(n)


## A large piece has one colour (rule 2): its destroyed blocks take it too, so repair brings no second one.
func _paint_design(low: Vector3i, id: int, n: int, paint: int) -> void:
	var cube := Pieces.cube(low, n)
	var codes := Pieces.codes(n)
	for k in cube.size():
		var v := design.get(cube[k], Vector3i.ZERO) as Vector3i
		if v.x == id and v.y == codes[k]:
			design[cube[k]] = Vector3i(id, v.y, paint)


## Creative "Repair everything": the core cells of the design come back (no repair plan builds a core), and a wreck
## runs again.
func restore_core() -> void:
	var off := BuildUndo.offset_of(self)
	var cells: Array[Vector3i] = []
	var rots := PackedByteArray()
	var paints := PackedByteArray()
	for s: Vector3i in design:
		var v := design[s] as Vector3i
		if v.x == Blocks.CORE:
			cells.append(s - off)
			rots.append(v.y)
			paints.append(v.z)
	var ids := PackedByteArray()
	ids.resize(cells.size())
	ids.fill(Blocks.CORE)
	place_cells(cells, ids, rots, paints)
	_alive = anchor >= 0


## The design packed like the repair list of a raid report (`RaidReport.fix_pack`).
func design_fields() -> Dictionary:
	var cells := PackedInt32Array()
	var ids := PackedByteArray()
	var rots := PackedByteArray()
	var paints := PackedByteArray()
	for s: Vector3i in design:
		var v := design[s] as Vector3i
		cells.append_array(PackedInt32Array([s.x, s.y, s.z]))
		ids.append(v.x)
		rots.append(v.y)
		paints.append(v.z)
	return RaidReport.fix_pack(cells, ids, rots, paints)


## Recounts the function anchors that matter, in units (a module counts `Modules.POWER` times; its
## filler cells count for nothing). Cheap enough to run after every voxel change. A producer module that is switched
## off counts for nothing. With `refund` the inputs of batches that stop because of that go back to the storage
## (switching off), else they are lost (the module was shot or removed).
func refresh_counts(refund := false) -> void:
	_counts.clear()
	_follow_grid_shift()
	var off_before := factory_off.size()
	var live: Dictionary = {}
	for id in Economy.producers():
		var list: Array[Vector3i] = []
		if grid.count_of(id) > 0:
			for i in Modules.anchors(grid, id):
				list.append(grid.coords(i))
		_anchors[id] = list
		var units := 0
		for c in list:
			live[c] = true
			if not factory_off.has(c):
				units += Modules.POWER.get(id, 1) as int
		_counts[id] = units
	if off_before > 0:
		for c: Vector3i in factory_off.keys():
			if not live.has(c):
				factory_off.erase(c)
	for id: int in [Blocks.STORAGE, Blocks.SHIPYARD, Blocks.TURRET, Blocks.MINING_RIG]:
		_counts[id] = Modules.units(grid, id)
	rig_cells.clear()
	if grid.count_of(Blocks.MINING_RIG) > 0:
		for i in Modules.anchors(grid, Blocks.MINING_RIG):
			rig_cells.append(grid.coords(i))
	anchor = grid.first_of(Blocks.CORE)
	# Running batches above the new block count are dropped (their inputs are lost).
	for id in Economy.producers():
		var slots: Array[Dictionary] = _slots[id]
		while slots.size() > block_count(id):
			var b: Dictionary = slots.pop_back()
			_release(b)
			if refund:
				var r := _recipe(id, b["r"] as int)
				for item: String in r["in"]:
					_add_capped(item, r["in"][item] as float)
	var sig := ""
	for id in Economy.producers():
		for c: Vector3i in _anchors[id]:
			sig += "%d:%d,%d,%d%s;" % [id, c.x, c.y, c.z, "x" if factory_off.has(c) else ""]
	for c in rig_cells:
		sig += "rig:%d,%d,%d;" % [c.x, c.y, c.z]
	if sig != _layout_sig:  # plain hull edits change no module: no relayout, no signal
		_layout_sig = sig
		layout_rev += 1
		factory_changed.emit()


## The block ids `refresh_counts` reads: a tick that lost none of them changes nothing it counts.
static func _counted_ids() -> Array[int]:
	var out: Array[int] = [Blocks.CORE]
	var families := Economy.producers()
	families.append_array([Blocks.STORAGE, Blocks.SHIPYARD, Blocks.TURRET, Blocks.MINING_RIG])
	for family in families:
		out.append_array(Modules.family_ids(family))
	return out


## Grid growth toward negative shifts every cell coordinate (VoxelBody.ensure_bounds moves origin_offset by the
## shift): the switched-off keys follow, so a player's setting survives building beyond the edge.
func _follow_grid_shift() -> void:
	if _origin_known and voxel_size > 0.0:
		var d := (_last_origin - origin_offset) / voxel_size
		var shift := Vector3i(roundi(d.x), roundi(d.y), roundi(d.z))
		if shift != Vector3i.ZERO and not factory_off.is_empty():
			var moved: Dictionary = {}
			for c: Vector3i in factory_off:
				moved[c + shift] = true
			factory_off = moved
	_last_origin = origin_offset
	_origin_known = true


## Units of function `id` (REFINERY ... TURRET): anchors x `Modules.POWER`.
func block_count(id: int) -> int:
	return _counts.get(id, 0) as int


func capacity() -> float:
	if Tuning.g().unlimited_storage:
		return Tuning.UNLIMITED
	return Economy.STORAGE_BASE + Economy.STORAGE_PER_BLOCK * float(block_count(Blocks.STORAGE))


func amount(item: String) -> float:
	return storage.get(item, 0.0) as float


## Units of `item` that still fit on its pile. The capacity of a pile counts hold units, so an item or a material takes
## its volume of it and moves whole.
func room(item: String) -> float:
	var free := maxf(capacity() - amount(item) * Ship.unit_volume(item), 0.0)
	return floorf(free / Ship.unit_volume(item) + 0.0001) if Ship.is_counted(item) else free


## Takes `frac` of every pile (a raid's tribute) and returns what left, {item: units}. Items and materials go whole.
func take_share(frac: float) -> Dictionary:
	var out := {}
	if frac <= 0.0:
		return out
	for item: String in storage.keys():
		var had := amount(item)
		var left := had - floorf(had * frac + 0.0001) if Ship.is_counted(item) else had * (1.0 - frac)
		if had - left > 0.0:
			storage[item] = left
			out[item] = had - left
	return out


## The units of `item` a purchase can draw on: the stock, or no limit when building is free.
func available(item: String) -> float:
	return INF if free_build else amount(item)


func can_afford(cost: Dictionary) -> bool:
	return free_build or _stocked(cost)


func pay(cost: Dictionary) -> bool:
	if free_build:
		return true
	if not _stocked(cost):
		return false
	_take(cost)
	return true


func refund(cost: Dictionary) -> void:
	if free_build:
		return
	for item: String in cost:
		_add_capped(item, cost[item] as float)


## Puts `units` on the pile up to the capacity. A pile that already is over it keeps what it has.
func _add_capped(item: String, units: float) -> void:
	var have := amount(item)
	if Ship.is_counted(item):
		storage[item] = have + units  # an item or a material that comes back is never cut off
		return
	storage[item] = minf(have + units, maxf(capacity(), have))


func _stocked(cost: Dictionary) -> bool:
	for item: String in cost:
		if amount(item) < (cost[item] as float) - 0.0001:
			return false
	return true


func _take(cost: Dictionary) -> void:
	for item: String in cost:
		storage[item] = maxf(amount(item) - (cost[item] as float), 0.0)


func has_shipyard() -> bool:
	return block_count(Blocks.SHIPYARD) > 0


## What a ship longer than 18 m adds to a dock range, home and NPC stations alike: the range is measured to its centre
## (docs/plan-block-size.md, rule 6).
static func dock_extra(ship: Ship) -> float:
	return maxf(ship.built_m * 0.5 - 9.0, 0.0) if ship != null else 0.0


func dock_range(ship: Ship = null) -> float:
	return Tuning.g().dock_range + dock_extra(ship)


func in_dock_range(ship: Ship) -> bool:
	return com_world().distance_to(ship.centre_world()) <= dock_range(ship)


## In range and slow enough for the cargo to flow.
func is_docked(ship: Ship) -> bool:
	return is_alive() and ship.alive and in_dock_range(ship) and ship.speed() <= Tuning.g().dock_max_speed


func is_alive() -> bool:
	return _alive and grid != null and anchor >= 0 and not is_queued_for_deletion()


## Moves cargo into storage at `Tuning.unload_rate` units per second. Returns the units moved.
func unload(ship: Ship, delta: float) -> float:
	var budget := Tuning.g().unload_rate * delta
	var moved := 0.0
	for id: int in ship.cargo.keys():
		if budget <= 0.0:
			break
		var item: String = Economy.ORE_ITEM.get(id, "")
		if item == "":
			continue
		var have: float = ship.cargo[id]
		var room := maxf(capacity() - amount(item) - (_reserved.get(item, 0.0) as float), 0.0)
		var n := minf(minf(have, budget), room)
		if n <= 0.0:
			continue
		storage[item] = amount(item) + n
		budget -= n
		moved += n
		if have - n <= 0.0001:
			ship.cargo.erase(id)
		else:
			ship.cargo[id] = have - n
	if moved > 0.0:
		ship.note_full()
		ship.update_mass()
	return moved


## True when the hold has ore the station cannot take (storage of that item is full).
func storage_blocks(ship: Ship) -> bool:
	for id: int in ship.cargo:
		var item: String = Economy.ORE_ITEM.get(id, "")
		if item != "" and capacity() - amount(item) - (_reserved.get(item, 0.0) as float) <= 0.0001:
			return true
	return false


## Net units per minute per item from the batches running right now (output minus input).
func production_rates() -> Dictionary:
	var rates: Dictionary = {}
	for id in Economy.producers():
		var slots: Array[Dictionary] = _slots[id]
		for b in slots:
			var r: Dictionary = _recipe(id, b["r"] as int)
			var t: float = r["time"]
			for item: String in r["out"]:
				rates[item] = (rates.get(item, 0.0) as float) + (r["out"][item] as float) * 60.0 / t
			for item: String in r["in"]:
				rates[item] = (rates.get(item, 0.0) as float) - (r["in"][item] as float) * 60.0 / t
	return rates


# --- factory ------------------------------------------------------------------------------

func _recipe(id: int, idx: int) -> Dictionary:
	var list: Array = Economy.RECIPES[id]
	return list[idx]


func _release(b: Dictionary) -> void:
	var r := _recipe(b["id"] as int, b["r"] as int)
	for item: String in r["out"]:
		_reserved[item] = maxf((_reserved.get(item, 0.0) as float) - (r["out"][item] as float), 0.0)


func _outputs_fit(r: Dictionary) -> bool:
	for item: String in r["out"]:
		var after := amount(item) + (_reserved.get(item, 0.0) as float) + (r["out"][item] as float)
		if after > minf(capacity(), ceiling.get(item, INF) as float) + 0.0001:
			return false
	return true


## The floor of `item` for recipe `r`: the base's setting when there is one, else the recipe's own `keep`.
func keep_floor(item: String, r: Dictionary = {}) -> float:
	if factory_keep.has(item):
		return factory_keep[item] as float
	return ((r.get("keep", {}) as Dictionary).get(item, 0.0)) as float


## The floor shown for `item`: the base's setting, else the highest `keep` any recipe has for it (0 = none).
func reserve_of(item: String) -> float:
	if factory_keep.has(item):
		return factory_keep[item] as float
	var best := 0.0
	for id in Economy.producers():
		for r: Dictionary in Economy.recipes_of(id):
			best = maxf(best, ((r.get("keep", {}) as Dictionary).get(item, 0.0)) as float)
	return best


func _inputs_ready(r: Dictionary) -> bool:
	return _missing_input(r) == ""


## First input of `r` the storage cannot give without going below its floor, "" when all are there.
func _missing_input(r: Dictionary) -> String:
	for item: String in r["in"]:
		if amount(item) - (r["in"][item] as float) < keep_floor(item, r) - 0.0001:
			return item
	return ""


func tick_factory(delta: float) -> void:
	for id in Economy.producers():
		var slots: Array[Dictionary] = _slots[id]
		# Finish batches.
		var i := 0
		while i < slots.size():
			var b := slots[i]
			b["left"] = (b["left"] as float) - delta
			if (b["left"] as float) <= 0.0:
				var r := _recipe(id, b["r"] as int)
				_release(b)
				for item: String in r["out"]:
					_add_capped(item, r["out"][item] as float)
				slots.remove_at(i)
			else:
				i += 1
		# Start batches on free blocks, recipes in rotating order so none starves another.
		var n := block_count(id)
		var list: Array = Economy.RECIPES[id]
		var guard := 0
		while slots.size() < n and guard < list.size():
			guard += 1
			var start := _rotate[id] as int
			var started := false
			for k in list.size():
				var idx := (start + k) % list.size()
				var r := _recipe(id, idx)
				if _inputs_ready(r) and _outputs_fit(r):
					_take(r["in"] as Dictionary)  # real stock, also when building is free
					for item: String in r["out"]:
						_reserved[item] = (_reserved.get(item, 0.0) as float) + (r["out"][item] as float)
					slots.append({"id": id, "r": idx, "left": r["time"]})
					_rotate[id] = (idx + 1) % list.size()
					started = true
					break
			if not started:
				break
			guard = 0
	if _alive and not rig_field.is_empty():
		MiningRig.dig(self, delta)
	_notify_accum += delta
	if _notify_accum >= 0.1:  # state lamps need no more than 10 Hz
		_notify_accum = 0.0
		_notify_if_changed()


## The field its mining rigs dig: the ores of the system it stands in.
func set_rig_field(info: SystemInfo) -> void:
	rig_field = MiningRig.split_of(info)


# --- factory state, settings (docs/plan-economy.md, Decision 8) ----------------------------------------

## The producer block id whose anchor is `cell`, -1 when there is none.
func producer_at(cell: Vector3i) -> int:
	for id in Economy.producers():
		if (_anchors.get(id, []) as Array).has(cell):
			return id
	return -1


## Anchor cells of the producer modules of block `id`, in grid index order.
func producer_anchors(id: int) -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	out.append_array(_anchors.get(id, []) as Array[Vector3i])
	return out


## Every producer module as `module_state` dictionaries, in `Economy.producers()` order, then grid order.
func module_states() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for id in Economy.producers():
		out.append_array(_states_of(id))
	return out


## State of the producer module anchored at grid cell `cell`: {"anchor": Vector3i, "kind": "refinery"|..., "block": id,
## "state": "running"|"waiting"|"full"|"off", "missing": item the module waits for ("" unless waiting),
## "rate_h": output units per hour right now (0 unless running), "cap_h": units per hour when it runs, "recipe": the
## main output item of the running batch (else of the recipe it is stuck on)}. {} when no producer sits there.
func module_state(cell: Vector3i) -> Dictionary:
	var id := producer_at(cell)
	if id < 0:
		return {}
	for st in _states_of(id):
		if (st["anchor"] as Vector3i) == cell:
			return st
	return {}


static func kind_of(id: int) -> String:
	return Blocks.NAME[id].to_lower().replace(" ", "_")


## Main output item of a recipe (the first one it lists).
static func main_output(r: Dictionary) -> String:
	for item: String in r["out"]:
		return item
	return ""


func _states_of(id: int) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var list: Array = _anchors.get(id, [])
	if list.is_empty():
		return out
	var slots: Array[Dictionary] = _slots[id]
	var power := Modules.POWER.get(id, 1) as int
	var idle := _idle_reason(id)
	var recipes := Economy.recipes_of(id)
	var first_out := ""
	var cap_h := 0.0
	if not recipes.is_empty():
		var r0 := recipes[0] as Dictionary
		first_out = main_output(r0)
		cap_h = 3600.0 * power * ((r0["out"] as Dictionary)[first_out] as float) / (r0["time"] as float)
	var unit := 0   # first unit of the next enabled anchor inside the shared pool of batches
	for c: Vector3i in list:
		var st := {"anchor": c, "kind": kind_of(id), "block": id, "state": "off", "missing": "", "rate_h": 0.0,
			"cap_h": cap_h, "recipe": first_out}
		if not factory_off.has(c):
			if unit < slots.size():
				st["state"] = "running"
				var rate := 0.0
				for k in range(unit, mini(unit + power, slots.size())):
					var r := _recipe(id, slots[k]["r"] as int)
					rate += 3600.0 * ((r["out"] as Dictionary)[main_output(r)] as float) / (r["time"] as float)
					if k == unit:
						st["recipe"] = main_output(r)
				st["rate_h"] = rate
			else:
				st["state"] = idle["state"]
				st["missing"] = idle["missing"]
				st["recipe"] = idle["recipe"]
			unit += power
		out.append(st)
	return out


## Why a producer of block `id` that has no batch is idle: {"state": "waiting"|"full", "missing", "recipe"}. "full" when
## some recipe has its inputs but no room for the output, else "waiting" for the first recipe's first missing input.
func _idle_reason(id: int) -> Dictionary:
	var first := {"state": "waiting", "missing": "", "recipe": ""}
	var set_first := false
	for r: Dictionary in Economy.recipes_of(id):
		var miss := _missing_input(r)
		if miss == "":
			if not _outputs_fit(r):
				return {"state": "full", "missing": "", "recipe": main_output(r)}
			if not set_first:
				first = {"state": "waiting", "missing": "", "recipe": main_output(r)}
				set_first = true
		elif not set_first:
			first = {"state": "waiting", "missing": miss, "recipe": main_output(r)}
			set_first = true
	return first


func _notify_if_changed() -> void:
	var sig := ""
	for id in Economy.producers():
		for st in _states_of(id):
			sig += "%s%s%s;" % [(st["state"] as String).left(1), st["missing"], st["recipe"]]
	if sig != _fx_sig:
		_fx_sig = sig
		factory_changed.emit()


## Switches the producer module at `cell` on or off. False when no producer sits there.
func set_factory_enabled(cell: Vector3i, on: bool) -> bool:
	if producer_at(cell) < 0:
		return false
	if on == not factory_off.has(cell):
		return true
	if on:
		factory_off.erase(cell)
	else:
		factory_off[cell] = true
	refresh_counts(true)
	return true


## Sets the reserve floor of `item` (no factory consumes it below `units`).
func set_factory_keep(item: String, units: float) -> void:
	factory_keep[item] = maxf(units, 0.0)
	factory_changed.emit()


## The settings as save data (JSON-safe).
func factory_snapshot() -> Dictionary:
	var off: Array = []
	for c: Vector3i in factory_off:
		off.append([c.x, c.y, c.z])
	off.sort()
	var out := {"off": off, "keep": factory_keep.duplicate()}
	var bench := workshop.to_dict()
	if not bench.is_empty():
		out["workshop"] = bench
	return out


## Restores `factory_snapshot` data (missing or malformed parts are skipped); call `refresh_counts` afterwards.
func apply_factory(d: Dictionary) -> void:
	factory_off.clear()
	factory_keep.clear()
	workshop.from_dict(d.get("workshop", {}) as Dictionary if d.get("workshop") is Dictionary else {})
	var off: Variant = d.get("off", [])
	if off is Array:
		for e: Variant in off as Array:
			if e is Array and (e as Array).size() == 3:
				var a := e as Array
				factory_off[Vector3i(roundi(a[0] as float), roundi(a[1] as float), roundi(a[2] as float))] = true
	var keep: Variant = d.get("keep", {})
	if keep is Dictionary:
		for item: Variant in keep as Dictionary:
			var v: Variant = (keep as Dictionary)[item]
			if item is String and (v is float or v is int):
				factory_keep[item] = maxf(v as float, 0.0)


# --- body hooks ---------------------------------------------------------------------------

func _needs_tick() -> bool:
	return true


func _physics_process(delta: float) -> void:
	if grid == null:
		return
	super._physics_process(delta)
	if is_queued_for_deletion() or grid == null:
		return
	if _alive:
		tick_factory(delta)
		workshop.tick(delta)
		# The yard works while he is in this system; an absence is caught up by HomeKeeper.
		var m := get_tree().current_scene as Main
		if m != null and m.station == self and m.yard != null:
			m.yard.work(delta)


func _on_voxels_changed() -> void:
	if lost_any(_counted_ids()):
		refresh_counts()
	if _alive and anchor < 0:
		_alive = false
		destroyed.emit()
