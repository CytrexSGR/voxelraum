class_name Ship
extends VoxelBody
## A flyable voxel ship: thrust and torque from thruster voxels, lasers, cargo, death.
## Commands (cmd_*) are written by PlayerController or PirateAI; this class turns them into forces.

enum Mode { MINING, COMBAT }

signal died
## The player's main ship is out of action (`ejects`): reason "core", "thrusters", "hull" or "manual". Never `died`.
signal disabled(reason: String)
signal mode_switch_started(to_mode: int)
## A weapon of def `def_id` fired (Combat 2; the HUD and sound read it).
signal weapon_fired(def_id: String)
## A mining beam freed one unit of ore `block_id` at `pos` (surface normal `normal`). `stored`: it went into the hold, false =
## the beam stands on an ore cell the full hold cannot take; the cell stays. NPC ships mine through the same code; only the player's ship is listened to.
signal ore_mined(block_id: int, pos: Vector3, normal: Vector3, stored: bool)
## The beam cut `units` of the goods `item` out of a wreck into the hold.
signal salvaged(item: String, units: float, pos: Vector3, normal: Vector3)
## Something worth a note turned up in a wreck.
signal salvage_found(text: String)

var team := 0
## Escape shuttle (player base shuttle or NPC crew shuttle).
var is_escape := false
## A partner's dockyard stands in the system: repair is free. Set by `FactionSites.tick`.
var yard_free := false
## The player's main ship: a disabling blow emits `disabled` instead of `died` (Escape ejects the crew).
var ejects := false
## Factor on `Tuning.max_speed` (the base shuttle is slower; it never boosts).
var speed_mult := 1.0
var cmd_thrust := Vector3.ZERO
var cmd_target := Basis.IDENTITY
var cmd_has_target := false
var cmd_boost := false
var cmd_brake := false
var cmd_fire := false
## G2 (launchers): RMB / R3 for the player, PirateAI for NPCs (docs/plan-combat-2.md, decision 6).
var cmd_fire_secondary := false
## Hostile nearest the reticle (PlayerController / AI set it).
var soft_target: VoxelBody = null
## Stage 2(a): grid index of the subsystem anchor chosen on `Subsystems.focus`, -1 = none, aim at the centre. Only the
## player's ship sets it; track D reads it (docs/plan-hangar.md, D10).
var target_sub := -1
## The pirate nest the player picked, while it is in his reticle: `Subsystems.focus` puts it before the soft target.
var site_target: VoxelBody = null
## True when an NPC pilot set `target_sub`: its turrets then keep their own order of targets.
var sub_by_pilot := false
## `TurretSystem.Mode` of the ship's own auto weapons, player only.
var turret_mode := 0
## Manual weapon groups; created in `setup_ship`. K4 implements the logic.
var weapons: ShipWeapons = null
var aim_point := Vector3.ZERO
## How far past the aim depth a beam may reach. A cut beam that hit nothing finds the surface with a
## probe that retraces the aim sweep: from AIM_PROBE_BACK in front of the aim point, no wider than the
## aim sphere near the ship (40 m * tan 0.6 deg = 0.42 m), so its start is in free space.
const AIM_SLACK := 0.25
const AIM_PROBE_BACK := 2.0
const AIM_PROBE_R := 0.35
var mode: int = Mode.MINING
var mode_timer := 0.0
var alive := true
var dmg_scale := 1.0
var n_thrusters := 0
var _own_design := false  # the player's or a seat's own hull (`setup_ship`), not an NPC's
var _thrust_bonus := 0.0   # thruster units the fitted items add to (or take from) `n_thrusters`
var n_thrusters_initial := 0
## Rest muzzle of every laser in body-local space (legacy LASER cells and LASER_M mounts).
var lasers_local := PackedVector3Array()
## Per laser: padded grid index of its anchor cell (the MountSystem key) for a LASER_M, -1 for a legacy
## single-cell LASER. Runs parallel to `lasers_local`; rebuilt with it.
var laser_anchor := PackedInt32Array()
## Grid index per hand laser, plain ones too: where its item is.
var laser_cell := PackedInt32Array()
var n_lasers_initial := 0
var cargo_cap := 0.0
## Engine and hold factors of a player design with blocks other than 0.5 m, 1.0 on every other ship
## (docs/plan-block-size.md, rules 1 and 2). Set by `setup_ship` and nowhere else.
var drive_scale := 1.0
var torque_scale := 1.0
var cargo_scale := 1.0
## Longest side of the design in metres (the grid is larger: free cells around the hull).
var built_m := 0.0
var _built_mid := Vector3.ZERO   # body-local middle of the built box
var cargo: Dictionary = {}
var cargo_full := false
## Units of ore the mining beam ever put into the hold, whatever became of them since.
var ore_taken := 0.0
## Ore block id the mining beam keeps, 0 = every ore. Set by an autopilot order for one ore (`MineExec`): other ore it
## breaks on the way is lost, so it neither fills the hold nor stands between the beam and the wanted cells.
var only_ore := 0
## Units of goods the beam ever cut out of wrecks into the hold.
var salvage_taken := 0.0
## Room for mined ore (`cargo`), units: `Tuning.ore_hold_mult` x the goods hold. Ore he mines never takes the room of goods.
var ore_cap := 0.0
## Trade goods, bought ore and mission freight: item -> units, up to `cargo_cap`.
var goods: Dictionary = {}
## The hull as built, at full hit points: repair, rescue fee and save read it, the hull baselines come from it.
## Damage does not touch it; an edit changes only the cells it touched (`rebuild_stats`).
var design: VoxelGrid = null
## NPC: its ship class. Player: `ShipClasses.classify` of the hull length, set by `rebuild_stats`.
var class_id := ""
## NPC owner faction ("" = the player).
var faction_id := ""
var initial_count := 0
## Sum of the design's hit points; hull readouts use hp, so every hit moves the bar.
var initial_hp := 0.0
var cockpit_local := Vector3.ZERO
var beams: Array[Dictionary] = []
var thrust_level := 0.0
var last_hit_by: Node = null
var hit_flash := 0.0

## Mining and gun lasers a hull fires that is not of the player's design; his own follows its class (`max_lasers`).
const MAX_LASERS := 6
## The block size the numbers in `Tuning` are made for.
const BASE_VOXEL_M := 0.5
const RAM_COOLDOWN := 0.2
const DEATH_BLASTS := 5
const DEATH_SPAN := 1.2

var _pending_mode: int = Mode.MINING
var _ram_queue: Array[Dictionary] = []
var _ram_cd := 0.0
## True while docked: collisions with the hull do no damage (set by main).
var ram_immune := false
var _death_left := 0
var _death_t := 0.0
var _drive_frac := 0.0
var _last_v := Vector3.ZERO
var _last_contacts := 0
var _last_contact_pos := Vector3.ZERO
var _last_contact_obj: Object = null
var _rng := Rand.make()
## The hull sum of a prepared hull while `setup_ship` takes its baselines, else -1 (`_rebaseline` adds it up).
var _built_hp := -1.0
## Cells of the running edit, in current grid coordinates, until `rebuild_stats` takes them into the design.
var _edited: Array[Vector3i] = []
## True while the running edit is the player building.
var _placing := false
## Battle holes the player built into: cell (`c - _grown`) -> the design cell there before. Taking the block out
## again (`build.undo` is a plain removal) reopens the hole.
var _patched: Dictionary = {}
## Removals that took battle holes along: {"cells": {cell - _grown: [id, rot]}, "holes": {cell - _grown: design cell},
## "patched": the `_patched` entries of a removed piece}. With every removed cell back as it was (`build.undo`), both come back.
var _dropped: Array[Dictionary] = []
## Sum of all growth shifts.
var _grown := Vector3i.ZERO


func setup_ship(bp: Dictionary, team_id: int) -> void:
	team = team_id
	alive = true
	cargo.clear()
	goods.clear()
	cargo_full = false
	var g: VoxelGrid = bp["grid"]
	var vs: float = bp["voxel_size"]
	var own := bp.get("own_design", team_id == 0 and faction_id == "") as bool
	_own_design = own
	drive_scale = drive_scale_of(vs) if own else 1.0
	torque_scale = drive_scale * vs / BASE_VOXEL_M if own else 1.0
	cargo_scale = cargo_scale_of(vs) if own else 1.0
	# A fleet ship is built in its faction's look right away (`Fleet.spawn`), so it is meshed once.
	faction = bp.get("kit", FactionKits.PIRATE if team_id != 0 else FactionKits.PLAYER) as int
	# A loaded hull (`SaveGame.restore_ship`): pinned before the first setup, mounts and props are placed from it.
	if bp.has("origin_offset"):
		_offset_fixed = true
		origin_offset = bp["origin_offset"] as Vector3
	var built := bp.get("built") as HullBuild
	setup(g, vs, false, true, null, built)
	cockpit_local = origin_offset + (bp["cockpit"] as Vector3) * vs
	if not cells_edited.is_connected(rebuild_stats):
		cells_edited.connect(rebuild_stats)
	can_sleep = false
	continuous_cd = true
	contact_monitor = true
	max_contacts_reported = 4
	design = null
	_built_hp = built.hp_sum if built != null and built.matches(self) else -1.0
	rebuild_stats()
	_built_hp = -1.0
	update_mass()
	if weapons == null:
		weapons = ShipWeapons.new()
		weapons.name = "ShipWeapons"
		weapons.ship = self
		add_child(weapons)
	weapons.rescan()
	set_physics_process(true)
	HullSkin.attach_from(self, bp)   # a library hull keeps its skin, whoever flies it


## Takes the last edit into the design, then recomputes lasers, thrusters, cargo cap, mass and the hull baselines:
## damage stays damage. Runs at setup and after every edit (`cells_edited`).
func rebuild_stats() -> void:
	if design == null:
		design = grid.copy()
		_patched.clear()
		_dropped.clear()
	elif not _edited.is_empty():
		_sync_design()
	_edited.clear()
	_refresh_stats()
	_rebaseline()
	update_mass()
	if team == 0 and faction_id == "":
		var cls := ShipClasses.classify(length_m())
		class_id = cls.id if cls != null else ""


## A saved design (`SaveGame`): the hull loads as damaged as it was.
func load_design(d: VoxelGrid) -> void:
	if d.sx != grid.sx or d.sy != grid.sy or d.sz != grid.sz:
		return
	for i in d.cells.size():
		if d.cells[i] != 0:
			d.hp[i] = Blocks.HP[d.cells[i]]
	design = d
	_patched.clear()
	_dropped.clear()
	_rebaseline()


## Middle of the built ship in the world: what docking measures to. The body's origin stays where it was when a ship
## grows in one direction, so it can be far from the middle.
func centre_world() -> Vector3:
	return to_global(_built_mid)


func _rebaseline() -> void:
	initial_count = design.count
	if _built_hp >= 0.0:
		initial_hp = _built_hp
		hp_lost = 0.0
	else:
		initial_hp = 0.0
		var dhp := design.hp
		for k: int in dhp.size():
			if design.cells[k] != 0:
				initial_hp += dhp[k]
		var have := 0.0
		var ghp := grid.hp
		for k: int in ghp.size():
			if grid.cells[k] != 0:
				have += ghp[k]
		hp_lost = initial_hp - have if initial_hp - have > 0.001 else 0.0
	var box := ShieldSystem._grid_bounds(design)
	built_m = maxf(box.size.x, maxf(box.size.y, box.size.z)) * voxel_size
	_built_mid = origin_offset + box.get_center() * voxel_size
	n_thrusters_initial = Modules.units(design, Blocks.THRUSTER)
	n_lasers_initial = Modules.anchors(design, Blocks.LASER).size()


## Writes the edited cells into the design. A cell the player removes leaves it, together with what the removal takes
## away for good: the destroyed cells of its module, and holes no longer connected to the core (repair must not
## build floating cells).
func _sync_design() -> void:
	design = design.copy()  # `ShipRepair` still reads the one from before
	if _placing:
		_restore_dropped()
	var taken := {}  # the removed cells as they were, for `_dropped`
	var gone := {}  # index -> true: cells the removal takes out, all found before the design changes
	var painted := {}  # [low, id, size] of the large pieces with a standing block in the edit -> its paint
	for c in _edited:
		var i := design.index(c.x, c.y, c.z)
		if grid.cells[i] != 0:
			if _placing and design.cells[i] != 0:
				_patched[c - _grown] = _design_cell(i)
			_write_design(i, PackedByteArray([grid.cells[i], grid.rot[i], grid.paint[i], grid.shade[i]]))
			if _placing and not grid.items.has(c):
				design.items.erase(c)
			var k := Pieces.code_at(grid, c)
			if k != 0:
				painted[[c - Pieces.offset_of(k), int(grid.cells[i]), Pieces.size_of(k)]] = int(grid.paint[i])
		elif design.cells[i] != 0:
			taken[c - _grown] = [design.cells[i], design.rot[i]]
			gone[i] = true
			var at := Modules.find_anchor(design, c)
			if at != Modules.NONE:
				for m in Modules.module_cells(design, at):
					var j := design.index(m.x, m.y, m.z)
					if grid.cells[j] == 0:
						gone[j] = true
	for piece: Array in painted:
		_paint_design(piece[0] as Vector3i, piece[1] as int, piece[2] as int, painted[piece] as int)
	var patched := _take_razed(gone)
	var removed := PackedInt32Array()
	var holes := {}  # destroyed cells the removal takes along
	var items := design.items.duplicate()  # for the items of those holes (a standing part's item left with `take_item`)
	for j: int in gone:
		var key := design.coords(j) - _grown
		if not taken.has(key):
			holes[key] = _design_cell(j)
		if _patched.has(key):  # a block built into a hole gives the hole back
			_write_design(j, _patched[key] as PackedByteArray)
			_patched.erase(key)
		else:
			_write_design(j, PackedByteArray([0, 0, 0, 0]))
			removed.append(j)
	var core := design.first_of(Blocks.CORE)
	if core >= 0 and not removed.is_empty():
		for part in design.find_detached(removed, core):
			for j in part:
				if grid.cells[j] == 0:
					holes[design.coords(j) - _grown] = _design_cell(j)
					_write_design(j, PackedByteArray([0, 0, 0, 0]))
	if not holes.is_empty() or not patched.is_empty():
		var hole_items := {}
		for key: Vector3i in holes:
			if items.has(key + _grown):
				hole_items[key] = items[key + _grown]
		_dropped.append({"cells": taken, "holes": holes, "patched": patched, "items": hole_items})


## With the last block of a large piece the builder takes down, its destroyed blocks leave the design too: repair builds
## no crumbs of a piece he removed (docs/plan-parts.md, rule 9). Adds those cells to `gone` and returns the `_patched`
## entries it takes away.
func _take_razed(gone: Dictionary) -> Dictionary:
	var patched := {}
	var seen := {}  # [low, id, size] of the pieces already looked at
	for c in _edited:
		var k := Pieces.code_at(design, c)
		if k == 0 or grid.get_at(c.x, c.y, c.z) != 0:
			continue
		var low := c - Pieces.offset_of(k)
		var id := design.get_at(c.x, c.y, c.z)
		var key := [low, id, Pieces.size_of(k)]
		if seen.has(key):
			continue
		seen[key] = true
		if Pieces.stands(grid, low, id, Pieces.size_of(k)):
			continue
		for q in Pieces.cells(design, c):
			gone[design.index(q.x, q.y, q.z)] = true
		# A block built into one of its holes gives no hole back any more.
		for at: Vector3i in _patched.keys():
			var was := _patched[at] as PackedByteArray
			if was[0] == id and Pieces.takes(id) and Pieces.size_of(was[1]) == Pieces.size_of(k) \
					and at + _grown - Pieces.offset_of(was[1]) == low:
				patched[at] = was
				_patched.erase(at)
	return patched


func _restore_dropped() -> void:
	for n in range(_dropped.size() - 1, -1, -1):
		var cells := _dropped[n]["cells"] as Dictionary
		var back := true
		for key: Vector3i in cells:
			var c := key + _grown
			var was := cells[key] as Array
			if grid.get_at(c.x, c.y, c.z) != (was[0] as int) or grid.rot[grid.index(c.x, c.y, c.z)] != (was[1] as int):
				back = false
				break
		if not back:
			continue
		var holes := _dropped[n]["holes"] as Dictionary
		for key: Vector3i in holes:
			var c := key + _grown
			var i := design.index(c.x, c.y, c.z)
			if grid.cells[i] == 0 or cells.has(key):
				_write_design(i, holes[key] as PackedByteArray)
				var held := _dropped[n]["items"] as Dictionary
				if held.has(key):
					design.items[c] = held[key]
		var patched := _dropped[n]["patched"] as Dictionary
		for key: Vector3i in patched:
			var c := key + _grown
			var i := design.index(c.x, c.y, c.z)
			if grid.cells[i] == 0:
				_write_design(i, patched[key] as PackedByteArray)
			else:
				_patched[key] = patched[key]
		_dropped.remove_at(n)


## A large piece has one colour (rule 2): its destroyed blocks take it too, also one a single block stands in, so repair
## brings no second one. `low` is its low corner in grid cells.
func _paint_design(low: Vector3i, id: int, n: int, paint: int) -> void:
	var cube := Pieces.cube(low, n)
	var codes := Pieces.codes(n)
	for k in cube.size():
		var q := cube[k]
		if not design.inside(q.x, q.y, q.z):
			continue
		var j := design.index(q.x, q.y, q.z)
		if design.cells[j] == id and design.rot[j] == codes[k]:
			design.paint[j] = paint
		var under := _patched.get(q - _grown, PackedByteArray()) as PackedByteArray
		if not under.is_empty() and under[0] == id and under[1] == codes[k]:
			under[2] = paint
			_patched[q - _grown] = under


## One design cell as [id, rot, paint, shade].
func _design_cell(i: int) -> PackedByteArray:
	return PackedByteArray([design.cells[i], design.rot[i], design.paint[i], design.shade[i]])


func _write_design(i: int, v: PackedByteArray) -> void:
	var id := v[0]
	design.set_index(i, id)
	design.hp[i] = Blocks.HP[id] if id != 0 else 0.0
	if id != 0:
		design.rot[i] = v[1]
		design.paint[i] = v[2]
		design.shade[i] = v[3]


# --- edits: which cells the running edit changes -----------------------------------------

## The design has the items of the parts as built: fitting and taking off go into it, damage does not.
func fit_item(at: Vector3i, id: String) -> String:
	var why := super(at, id)
	if why == "" and design != null:
		design.items[at] = id
	return why


func take_item(at: Vector3i) -> String:
	var id := super(at)
	if id != "" and design != null:
		design.items.erase(at)
	return id


func place_cell(c: Vector3i, id: int, shade_value: int = -1) -> bool:
	if id != 0 and grid.get_at(c.x, c.y, c.z) == 0:
		_edited.append(c)
	_placing = true
	var ok := super(c, id, shade_value)
	_placing = false
	_edited.clear()
	return ok


func remove_cell(c: Vector3i) -> int:
	if grid.get_at(c.x, c.y, c.z) != 0:
		_edited.append(c)
	var id := super(c)
	_edited.clear()
	return id


func place_cells(cells: Array[Vector3i], ids: PackedByteArray, rots: PackedByteArray, paints: PackedByteArray) -> int:
	_placing = true
	var n := rebuild_cells(cells, ids, rots, paints)
	_placing = false
	return n


## `place_cells` for the shipyard: the cells come back from the design, the player built nothing.
func rebuild_cells(cells: Array[Vector3i], ids: PackedByteArray, rots: PackedByteArray, paints: PackedByteArray) -> int:
	for k in mini(cells.size(), ids.size()):
		var c := cells[k]
		if ids[k] != 0 and grid.get_at(c.x, c.y, c.z) == 0:
			_edited.append(c)
	var n := super.place_cells(cells, ids, rots, paints)
	_edited.clear()
	return n


func remove_cells(cells: Array[Vector3i]) -> PackedByteArray:
	for c in cells:
		if grid.get_at(c.x, c.y, c.z) != 0:
			_edited.append(c)
	var old := super(cells)
	_edited.clear()
	return old


func set_paint(cells: Array[Vector3i], paint_index: int) -> int:
	for c in cells:
		if grid.get_at(c.x, c.y, c.z) != 0:
			_edited.append(c)
	var n := super(cells, paint_index)
	_edited.clear()
	return n


## A growth moves the cell coordinates: the design and the pending cells move with the grid.
func ensure_bounds(mn: Vector3i, mx: Vector3i) -> Vector3i:
	var shift := super(mn, mx)
	_grown += shift
	var size := Vector3i(grid.sx, grid.sy, grid.sz)
	if design != null and (shift != Vector3i.ZERO or size != Vector3i(design.sx, design.sy, design.sz)):
		design = design.grown(shift, size)
		for k in _edited.size():
			_edited[k] += shift
	return shift


func toggle_mode() -> void:
	if mode_timer > 0.0 or not alive:
		return
	_pending_mode = Mode.COMBAT if mode == Mode.MINING else Mode.MINING
	mode_timer = Tuning.g().mode_switch_time
	mode_switch_started.emit(_pending_mode)


func hull_fraction() -> float:
	if grid == null:
		return 1.0
	if initial_hp > 0.0:
		return clampf(1.0 - hp_lost / initial_hp, 0.0, 1.0)
	if initial_count <= 0:
		return 1.0
	return clampf(float(grid.count) / float(initial_count), 0.0, 1.0)


## Everything aboard: mined ore plus goods.
func cargo_used() -> float:
	return ore_used() + goods_used()


## Mined ore aboard, against `ore_cap`.
func ore_used() -> float:
	var s := 0.0
	for k: Variant in cargo:
		s += cargo[k] as float
	return s


## Hold units one unit of `item` takes: an item or a material its volume (`Items`), everything else one.
static func unit_volume(item: String) -> float:
	var v := Items.volume(item)
	return float(v) if v > 0 else 1.0


## Items and materials move in whole units only.
static func is_counted(item: String) -> bool:
	return Items.volume(item) > 0


## Hold units taken by the goods and freight aboard, against `cargo_cap`.
func goods_used() -> float:
	var s := 0.0
	for k: String in goods:
		s += (goods[k] as float) * unit_volume(k)
	return s


## Hold units still free: that many units of goods fit (`units_room` for one item).
func goods_room() -> float:
	return maxf(cargo_cap - goods_used(), 0.0)


## Units of `item` that still fit, whole ones for an item or a material.
func units_room(item: String) -> float:
	if not is_counted(item):
		return goods_room()
	return floorf(goods_room() / unit_volume(item) + 0.0001)


## Units of ore the beam can still store.
func ore_room() -> float:
	return maxf(ore_cap - ore_used(), 0.0)


## Sets `cargo_full`: the ore hold has no room for one more unit (what stops the beam and tells the player to unload).
func note_full() -> void:
	cargo_full = ore_cap > 0.0 and ore_room() < 1.0 - 0.001


## True while an intact JUMP_DRIVE anchor is in the grid.
func has_jump_drive() -> bool:
	return grid != null and grid.first_of(Blocks.JUMP_DRIVE) >= 0


## Longest grid extent in metres.
func length_m() -> float:
	if grid == null:
		return 0.0
	return float(maxi(grid.sx, maxi(grid.sy, grid.sz))) * voxel_size


## Units of `item` in the hold: goods, or mined ore of that storage item.
func hold_units(item: String) -> float:
	var n := goods.get(item, 0.0) as float
	if Economy.ORE_BLOCK.has(item):
		n += cargo.get(Economy.ORE_BLOCK[item] as int, 0.0) as float
	return n


## Removes up to `units` of `item` (goods first, then ore); returns what was taken.
func take_hold(item: String, units: float) -> float:
	var left := maxf(units, 0.0)
	if is_counted(item):
		left = floorf(left + 0.0001)
	var taken := 0.0
	var g := goods.get(item, 0.0) as float
	if g > 0.0:
		var t := minf(g, left)
		if g - t <= 0.0001:
			goods.erase(item)
		else:
			goods[item] = g - t
		left -= t
		taken += t
	if left > 0.0 and Economy.ORE_BLOCK.has(item):
		var id := Economy.ORE_BLOCK[item] as int
		var o := cargo.get(id, 0.0) as float
		var t2 := minf(o, left)
		if t2 > 0.0:
			if o - t2 <= 0.0001:
				cargo.erase(id)
			else:
				cargo[id] = o - t2
			taken += t2
	if taken > 0.0:
		_hold_changed()
	return taken


## Adds up to `units` of `item` as goods, as far as `cargo_cap` allows; returns what fitted.
func put_goods(item: String, units: float) -> float:
	var put := minf(maxf(units, 0.0), units_room(item))
	if is_counted(item):
		put = floorf(put + 0.0001)
	if put <= 0.0:
		return 0.0
	goods[item] = (goods.get(item, 0.0) as float) + put
	_hold_changed()
	return put


func note_salvaged(item: String, units: float, pos: Vector3, normal: Vector3) -> void:
	salvage_taken += units
	salvaged.emit(item, units, pos, normal)


## Takes `item` back aboard even over the cap (a refund or a returned hand-in: stock is never thrown away).
func give_back(item: String, units: float) -> void:
	if units <= 0.0:
		return
	goods[item] = (goods.get(item, 0.0) as float) + units
	_hold_changed()


## Replaces the whole hold (a ship that takes over another one's load).
func load_hold(ore: Dictionary, freight: Dictionary) -> void:
	cargo = ore.duplicate()
	goods = freight.duplicate()
	_hold_changed()


func _hold_changed() -> void:
	update_mass()
	note_full()


func speed() -> float:
	return linear_velocity.length()


func forward() -> Vector3:
	return -global_transform.basis.z


func _needs_tick() -> bool:
	return true


func _extra_mass() -> float:
	return ore_used() * Tuning.g().ore_unit_mass + goods_used() * Tuning.g().goods_unit_mass


## A part with an item that changes its mass ("light", "large") weighs that much less or more.
func update_mass() -> void:
	super()
	if grid == null or grid.items.is_empty():
		return
	var delta := DesignSheet.item_mass(grid) * voxel_size * voxel_size * voxel_size
	if delta == 0.0:
		return
	var before := mass
	mass = maxf(before + delta, 0.01)
	inertia *= mass / before


# --- stats and death ---------------------------------------------------------------------

func _refresh_stats() -> void:
	n_thrusters = Modules.units(grid, Blocks.THRUSTER)
	_thrust_bonus = 0.0
	var cargo_bonus := 0.0  # cargo units the fitted items add to (or take from) the holds
	for c: Vector3i in grid.items:
		var block := grid.get_at(c.x, c.y, c.z)
		var power := float(Modules.POWER.get(block, 1) as int)
		if Modules.family_ids(Blocks.THRUSTER).has(block):
			_thrust_bonus += power * (Items.derive(grid.items[c] as String).mult("thrust") - 1.0)
		elif Modules.family_ids(Blocks.CARGO).has(block):
			cargo_bonus += power * (Items.derive(grid.items[c] as String).mult("units") - 1.0)
	cargo_cap = Tuning.UNLIMITED if Tuning.g().unlimited_hold \
			else (float(Modules.units(grid, Blocks.CARGO)) + cargo_bonus) * Tuning.g().cargo_per_block * cargo_scale
	ore_cap = Tuning.UNLIMITED if Tuning.g().unlimited_hold else cargo_cap * Tuning.g().ore_hold_mult
	var lp := PackedVector3Array()
	var la := PackedInt32Array()
	laser_cell = laser_order(grid)
	for i in laser_cell:
		var c := grid.coords(i)
		var centre := origin_offset + (Vector3(c) + Vector3(0.5, 0.5, 0.5)) * voxel_size
		var id := grid.cells[i]
		# Legacy LASER: rest muzzle half a cell in front; LASER_M: the mount's barrel tip.
		lp.append(centre + Modules.muzzle(id, grid.rot[i]) * voxel_size)
		la.append(-1 if id == Blocks.LASER else i)
	lasers_local = lp
	laser_anchor = la
	anchor = grid.first_of(Blocks.CORE)
	note_full()


## Mining lasers a hull of the player's design fires: by the class its length and its blocks give it.
static func lasers_for(length_m: float, cells: int) -> int:
	var cls := ShipClasses.hull_class(length_m, cells)
	return cls.laser_cap if cls != null else MAX_LASERS


## Lasers of this ship that fire. The design counts, so damage does not take a beam from a hull that still has it.
func max_lasers() -> int:
	if not _own_design or grid == null:
		return MAX_LASERS
	return lasers_for(length_m(), (design if design != null else grid).count)


## Grid indices of the hand lasers in the order they fire: with more than the hull can feed, those with a part come first.
static func laser_order(g: VoxelGrid) -> PackedInt32Array:
	var all := Modules.anchors(g, Blocks.LASER)
	if g.items.is_empty():
		return all
	var fitted := PackedInt32Array()
	var plain := PackedInt32Array()
	for i in all:
		if g.items.has(g.coords(i)):
			fitted.append(i)
		else:
			plain.append(i)
	fitted.append_array(plain)
	return fitted


## The numbers of the item on hand laser `k` for one of the two modes: a mining laser's item counts while mining, a gun
## laser's in combat. `ItemMod.NONE` for none.
func laser_mod(k: int, mining: bool) -> ItemMod:
	return laser_mod_at(grid, laser_cell[k], mining)


static func laser_mod_at(g: VoxelGrid, idx: int, mining: bool) -> ItemMod:
	if g.items.is_empty():
		return ItemMod.NONE
	var id := g.items.get(g.coords(idx), "") as String
	if id == "" or (Items.family_of(Items.parse(id)["base"] as String) == "mining") != mining:
		return ItemMod.NONE
	return Items.derive(id)


## Muzzle of laser `k` in world space: the mount's barrel tip when a MountSystem tracks it, else the rest
## muzzle (legacy single-cell lasers, bodies without mounts).
func laser_muzzle_world(k: int) -> Vector3:
	var idx := laser_anchor[k]
	if idx >= 0 and mounts != null and is_instance_valid(mounts):
		return mounts.muzzle_world(idx)
	return to_global(lasers_local[k])


func _on_voxels_changed() -> void:
	# What `_refresh_stats` reads: a tick that lost none of it (plain hull) leaves the numbers as they are.
	var stat_ids: Array[int] = [Blocks.CORE]
	for family: int in [Blocks.THRUSTER, Blocks.CARGO, Blocks.LASER]:
		stat_ids.append_array(Modules.family_ids(family))
	if lost_any(stat_ids):
		_refresh_stats()
	if ejects:
		if alive and not (is_escape and invulnerable):
			var reason := ""
			if anchor < 0:
				reason = "core"
			elif n_thrusters_initial > 0 and n_thrusters == 0:
				reason = "thrusters"
			elif hull_fraction() <= Tuning.g().player_disable_hull:
				reason = "hull"
			if reason != "":
				alive = false
				cmd_fire = false
				disabled.emit(reason)
		return
	# Own side without an escape shuttle (a wingman): the limit of the player's ship, or it would live on as a bare core.
	var limit := Tuning.g().enemy_break_hull if team != 0 else Tuning.g().player_disable_hull
	if alive and (anchor < 0 or hull_fraction() <= limit):
		alive = false
		cmd_fire = false
		_death_left = DEATH_BLASTS
		_death_t = 0.0
		died.emit()


## Breaks the ship like a lethal blow: death blasts and `died` (NPC life support ran out, tests).
func destroy() -> void:
	if not alive:
		return
	alive = false
	cmd_fire = false
	_death_left = DEATH_BLASTS
	_death_t = 0.0
	died.emit()


func _on_damaged(_amount: float, source: Node) -> void:
	hit_flash = 1.0
	if source != null and is_instance_valid(source):
		last_hit_by = source


func _death_blasts(delta: float) -> void:
	_death_t += delta
	var due := int(_death_t / (DEATH_SPAN / float(DEATH_BLASTS))) + 1
	while _death_left > 0 and (DEATH_BLASTS - _death_left) < due:
		_death_left -= 1
		if grid.count == 0:
			_death_left = 0
			break
		for attempt in 60:
			var x := _rng.randi_range(0, grid.sx - 1)
			var y := _rng.randi_range(0, grid.sy - 1)
			var z := _rng.randi_range(0, grid.sz - 1)
			if grid.get_at(x, y, z) != Blocks.AIR:
				var p := to_global(origin_offset + (Vector3(x, y, z) + Vector3(0.5, 0.5, 0.5)) * voxel_size)
				damage_sphere(p, 1.5, 400.0, 1.0, 1.0, null)
				break


# --- flight ------------------------------------------------------------------------------

## A bigger engine block pushes more (`Tuning.block_drive_exp`), a bigger hold block holds its volume.
static func drive_scale_of(vs: float) -> float:
	return pow(vs / BASE_VOXEL_M, Tuning.g().block_drive_exp)


static func cargo_scale_of(vs: float) -> float:
	return pow(vs / BASE_VOXEL_M, 3.0)


## Force of `units` thruster units at `scale`; the design sheet uses it for a design that is no ship yet.
static func thrust_of(units: float, scale: float) -> float:
	return units * Tuning.g().thrust_per_thruster * scale


## What the intact thrusters can push with. Everything that works out acceleration or braking asks this.
func thrust_max() -> float:
	return thrust_of(n_thrusters + _thrust_bonus, drive_scale)


func torque_max() -> float:
	return float(n_thrusters) * Tuning.g().torque_per_thruster * torque_scale


func _axis_force(c: float, vel: float, vmax: float, cap: float, assist_cap: float, m: float, dt: float) -> float:
	if absf(c) > 0.01:
		return clampf((c * vmax - vel) * m / dt, -cap, cap)
	return clampf(-vel * m / dt, -assist_cap, assist_cap)


func _integrate_forces(state: PhysicsDirectBodyState3D) -> void:
	_drive_frac = 0.0
	_collect_contacts(state)
	if not alive or n_thrusters <= 0 or grid == null:
		return
	var t := Tuning.g()
	var dt := state.step
	if dt <= 0.0:
		return
	var b := state.transform.basis.orthonormalized()
	var inv := b.inverse()
	var v := inv * state.linear_velocity
	var m := mass
	var f_max := thrust_max()
	var t_max := torque_max()
	var c := Vector3(clampf(cmd_thrust.x, -1.0, 1.0), clampf(cmd_thrust.y, -1.0, 1.0), clampf(cmd_thrust.z, -1.0, 1.0))

	# Forward axis (+ = ahead = -Z local).
	var vf := -v.z
	var ff := 0.0
	var side_cap := f_max * t.strafe_frac
	var side_v := t.max_speed * speed_mult * t.strafe_speed_frac
	var assist_cap := side_cap * t.assist_strength
	var fr := 0.0
	var fu := 0.0
	if cmd_brake:
		var bc := f_max * t.brake_frac
		ff = clampf(-vf * m / dt, -bc, bc)
		fr = clampf(-v.x * m / dt, -bc, bc)
		fu = clampf(-v.y * m / dt, -bc, bc)
	else:
		if absf(c.z) > 0.01:
			var boosting := cmd_boost and c.z > 0.0 and not is_escape
			var vmax := t.max_speed * speed_mult
			var cap_pos := f_max
			var cap_neg := f_max
			if boosting:
				vmax *= t.boost_speed_mult
				cap_pos *= t.boost_thrust_mult
			if c.z < 0.0:
				vmax *= t.reverse_frac
				cap_neg *= t.reverse_frac
			ff = clampf((c.z * vmax - vf) * m / dt, -cap_neg, cap_pos)
		else:
			ff = -vf * m * t.coast_drag
		fr = _axis_force(c.x, v.x, side_v, side_cap, assist_cap, m, dt)
		fu = _axis_force(c.y, v.y, side_v, side_cap, assist_cap, m, dt)
	var f_local := Vector3(fr, fu, -ff)
	state.apply_central_force(b * f_local)
	step_force = b * f_local

	# Attitude.
	var w_l := inv * state.angular_velocity
	var tq := Vector3.ZERO
	var e := Vector3.ZERO
	if cmd_has_target:
		e = _attitude_error(b, inv)
	var turn_rate := deg_to_rad(t.max_turn_rate_deg)
	var roll_rate := deg_to_rad(t.max_roll_rate_deg)
	for i in 3:
		var w_des := 0.0
		if cmd_has_target:
			var ei := e[i]
			var rate := roll_rate if i == 2 else turn_rate
			var a_max := t_max / maxf(inertia[i], 0.001)
			var mag := absf(ei)
			w_des = signf(ei) * minf(minf(rate, 0.85 * sqrt(2.0 * a_max * mag)), t.turn_p * mag)
		tq[i] = clampf(0.7 * (w_des - w_l[i]) * inertia[i] / dt, -t_max, t_max)
	state.apply_torque(b * tq)
	step_torque = b * tq
	_drive_frac = clampf(maxf(f_local.length() / f_max, 0.5 * tq.length() / t_max), 0.0, 1.0)


## Rotation vector (axis * angle) from the current to the wanted orientation, in body space.
func _attitude_error(b: Basis, inv: Basis) -> Vector3:
	var qt := cmd_target.orthonormalized().get_rotation_quaternion()
	var qc := b.get_rotation_quaternion()
	var qe := qt * qc.inverse()
	var sgn := -1.0 if qe.w < 0.0 else 1.0
	var w := clampf(qe.w * sgn, -1.0, 1.0)
	var s := sqrt(maxf(1.0 - w * w, 0.0))
	if s < 1e-6:
		return Vector3.ZERO
	var ang := 2.0 * acos(w)
	var axis := Vector3(qe.x, qe.y, qe.z) * sgn / s
	return inv * (axis * ang)


## Jolt reports tiny contact impulses for fast impacts, so the speed change between two steps
## (while a contact exists) is the measure of a collision.
func _collect_contacts(state: PhysicsDirectBodyState3D) -> void:
	var n := state.get_contact_count()
	var v := state.linear_velocity
	var dv := (_last_v - v).length()
	var had_contact := n > 0 or _last_contacts > 0
	if n > 0:
		_last_contact_pos = state.get_contact_local_position(0)
		_last_contact_obj = state.get_contact_collider_object(0)
	_last_v = v
	_last_contacts = n
	if had_contact and dv > Tuning.g().ram_min_dv:
		_ram_queue.append({"pos": _last_contact_pos, "dv": dv, "other": _last_contact_obj})


func _apply_ram() -> void:
	if _ram_queue.is_empty():
		return
	if _ram_cd > 0.0 or ram_immune:
		_ram_queue.clear()
		return
	var best: Dictionary = _ram_queue[0]
	for q in _ram_queue:
		if q["dv"] > best["dv"]:
			best = q
	_ram_queue.clear()
	_ram_cd = RAM_COOLDOWN
	var t := Tuning.g()
	var amount := ((best["dv"] as float) - t.ram_min_dv) * t.ram_damage
	var pos: Vector3 = best["pos"]
	var other: Variant = best["other"]   # may be freed by now: a typed Object would stop here
	var other_node: Node = other as Node if is_instance_valid(other) else null
	damage_sphere(pos, t.ram_radius, amount, 1.0, 1.0, other_node)
	if other_node is VoxelBody:
		(other_node as VoxelBody).damage_sphere(pos, t.ram_radius, amount, 1.0, 1.0, self)


# --- tick --------------------------------------------------------------------------------

func _physics_process(delta: float) -> void:
	if grid == null:
		return
	hit_flash = maxf(hit_flash - delta * 2.5, 0.0)
	_ram_cd -= delta
	if mode_timer > 0.0:
		mode_timer -= delta
		if mode_timer <= 0.0:
			mode_timer = 0.0
			mode = _pending_mode
	thrust_level = lerpf(thrust_level, _drive_frac, 1.0 - exp(-6.0 * delta))
	_apply_ram()
	if not alive and _death_left > 0:
		_death_blasts(delta)
	beams.clear()
	if alive and cmd_fire and mode_timer <= 0.0:
		_fire_lasers(delta)
	elif alive:
		_aim_lasers_idle()
	if alive and weapons != null:
		weapons.tick(delta)
	super._physics_process(delta)


func _fire_lasers(delta: float) -> void:
	if not is_inside_tree():
		return
	var t := Tuning.g()
	var mining := mode == Mode.MINING
	var dps := t.mining_dps if mining else t.combat_dps
	var radius := t.mining_radius if mining else t.combat_radius
	var rng := t.mining_range if mining else t.combat_range
	var beam_r := t.mining_beam_radius if mining else t.combat_beam_radius
	# Mining beams keep today's feel through the typed path: hull takes `mining_vs_hull` of the damage and
	# rock the full amount, so rock_mult = 1 / mining_vs_hull on the scaled amount. Combat beams: hull 1.0,
	# rock `combat_vs_rock`; armour takes 0.5 and bubbles 1.5 from the matrix either way.
	var amount_scale := t.mining_vs_hull if mining else 1.0
	var rock_mult := 1.0 / maxf(t.mining_vs_hull, 1e-4) if mining else t.combat_vs_rock
	var combat := Combat.current
	var world := get_world_3d()
	var fwd := forward()
	var aim := aim_point if mining or weapons == null else weapons.beam_aim_point()
	var cone := deg_to_rad(t.laser_cone_deg)
	var changed_cargo := false
	# A mining beam on a full ore hold leaves ore cells standing, so nothing is destroyed for nothing.
	var keep_ore := mining and ore_room() < 1.0 - 0.001
	var exclude: Array[RID] = [get_rid()]
	# All beams are aimed first and cast in one call; then each takes its effect in turn.
	var froms := PackedVector3Array()
	var tos := PackedVector3Array()
	var radii := PackedFloat32Array()
	var excludes: Array = []
	# Per cast beam: what the item on its laser changes (damage per second, reach, bite radius).
	var beam_dps := PackedFloat32Array()
	var beam_rng := PackedFloat32Array()
	var beam_bite := PackedFloat32Array()
	for k in mini(lasers_local.size(), max_lasers()):
		var mod := laser_mod(k, mining)
		var k_rng := rng * mod.mult("range_m")
		var from := laser_muzzle_world(k)
		var dir := aim - from
		if dir.length_squared() < 1e-6:
			dir = fwd
		else:
			dir = dir.normalized()
		var ang := fwd.angle_to(dir)
		if ang > cone:
			dir = fwd.slerp(dir, cone / ang).normalized()
		_aim_mount(k, from + dir * k_rng)
		if laser_anchor[k] >= 0 and mounts != null and is_instance_valid(mounts) and not mounts.in_arc(laser_anchor[k], from + dir * k_rng):
			continue   # the mounted laser cannot tip or turn that far: no beam
		var to := from + dir * k_rng
		# Beams converge on the aim point. When it sits on a surface, no beam may run deeper than it:
		# close up a beam otherwise slips into a pit, along an edge or (cone-limited) straight past it,
		# and the pair draws an X. Cut the beam at the aim depth; if it found nothing by then, it hits
		# the surface at the aim point.
		var depth := (aim - from).dot(fwd)
		if from.distance_to(aim) < k_rng and depth > 0.0:
			to = from + dir * minf((depth + AIM_SLACK) / maxf(dir.dot(fwd), 0.2), k_rng)
		froms.append(from)
		tos.append(to)
		beam_dps.append(dps * mod.mult("mining" if mining else "amount"))
		beam_rng.append(k_rng)
		beam_bite.append(radius * mod.mult("beam_radius"))
		radii.append(beam_r * mod.mult("beam_radius"))
		excludes.append(exclude)
	var hulls := BeamCast.sweep_many(world, froms, tos, radii, excludes)
	for k in froms.size():
		var from := froms[k]
		var from_local := to_local(from)
		var to := tos[k]
		var dir := (to - from).normalized()
		var depth := (aim - from).dot(fwd)
		var on_surface := from.distance_to(aim) < beam_rng[k] and depth > 0.0
		var hit := hulls[k]
		if combat != null:
			hit = combat.shield_clip(hit, from, to, team)
		if hit.is_empty() and on_surface:
			var probe_from := aim - fwd * AIM_PROBE_BACK
			var probe_to := aim + fwd * AIM_SLACK
			if combat != null:
				hit = combat.resolve_beam(world, probe_from, probe_to, AIM_PROBE_R, exclude, team)
			else:
				hit = BeamCast.sweep(world, probe_from, probe_to, AIM_PROBE_R, exclude)
			if hit.is_empty():
				# Surface just burnt away: end the beam at the aim depth, where the pair meets.
				to = from + dir * minf(depth / maxf(dir.dot(fwd), 0.2), beam_rng[k])
		if hit.is_empty():
			beams.append({"from": from_local, "to": to, "hit": false})
			continue
		var p: Vector3 = hit["position"]
		var col: Object = hit["collider"]
		beams.append({"from": from_local, "to": p, "hit": true, "target": col, "normal": hit["normal"]})
		if col is VoxelBody:
			var body := col as VoxelBody
			var n: Vector3 = hit["normal"]
			var salvage := Salvage.of(body) if mining else null
			if salvage != null:
				# A mining laser item cuts a wreck as much faster and wider as it mines.
				if not salvage.cut(self, body, p - n * 0.3 * body.voxel_size, n, beam_bite[k], t.salvage_dps * delta * dmg_scale * beam_dps[k] / maxf(dps, 0.001)):
					ore_mined.emit(Blocks.HULL, p, n, false)  # the "hold full" note; nothing is cut
				continue
			var amount := beam_dps[k] * delta * dmg_scale * amount_scale
			var destroyed: PackedByteArray
			if keep_ore and _is_rock(body):
				destroyed = _cut_around_ore(body, p, n, amount, beam_bite[k], rock_mult)
			elif combat != null:
				destroyed = combat.apply_hit(body, p - n * 0.3 * body.voxel_size, n, Damage.Type.BEAM, amount, beam_bite[k], self, team, from, rock_mult)
			elif Combat.team_of(body) != team:
				destroyed = body.damage_typed(p - n * 0.3 * body.voxel_size, beam_bite[k], amount, Damage.Type.BEAM, self, rock_mult)
			if mining and destroyed.size() > 0:
				for id in destroyed:
					if Blocks.is_ore(id) and (only_ore == 0 or id == only_ore):
						# What the beam breaks arrives: the last hit may fill the hold a little over its size.
						cargo[id] = (cargo.get(id, 0.0) as float) + 1.0
						ore_taken += 1.0
						changed_cargo = true
						ore_mined.emit(id, p, n, true)
	if changed_cargo:
		update_mass()
		note_full()


## A body that only the hull material counts for: rock and loose pieces, not ships, stations or gates.
func _is_rock(body: VoxelBody) -> bool:
	return not (body is Ship or body is Station or body is NpcStation or body is Gate)


## The mining hit of a ship whose ore hold is full: the ore it cannot take is left, the rock around it still cut.
## A beam standing on ore reports it as not stored (the "hold full" message).
func _cut_around_ore(body: VoxelBody, p: Vector3, n: Vector3, amount: float, radius: float, rock_mult: float) -> PackedByteArray:
	var point := p - n * 0.3 * body.voxel_size
	var c := body.world_to_cell(point)
	var id := body.grid.get_at(c.x, c.y, c.z)
	if Blocks.is_ore(id):
		cargo_full = ore_cap > 0.0
		ore_mined.emit(id, p, n, false)
	if Combat.team_of(body) == team:
		return PackedByteArray()
	var mults := Damage.cell_mults64(Damage.Type.BEAM, rock_mult).duplicate()
	for i in mults.size():
		if Blocks.is_ore(i):
			mults[i] = 0.0
	var layer := Combat.current._layer_at(body, point, n) if Combat.current != null else 0
	var destroyed := body._damage_sphere_mults(point, radius, amount, mults, self)
	if Combat.current != null:
		Combat.current.hit_landed.emit(self, body, layer, amount, p)
	return destroyed


## Points the gimbal of laser `k` (LASER_M only) at `world_point`, which lies inside the laser cone.
func _aim_mount(k: int, world_point: Vector3) -> void:
	var idx := laser_anchor[k]
	if idx >= 0 and mounts != null and is_instance_valid(mounts):
		mounts.set_aim(idx, world_point)


## Keeps the laser mounts looking at the aim point (inside the cone) while the ship is not firing.
func _aim_lasers_idle() -> void:
	if mounts == null or not is_instance_valid(mounts) or not is_inside_tree():
		return
	var fwd := forward()
	var cone := deg_to_rad(Tuning.g().laser_cone_deg)
	for k in mini(lasers_local.size(), max_lasers()):
		if laser_anchor[k] < 0:
			continue
		var from := laser_muzzle_world(k)
		var dir := aim_point - from
		if dir.length_squared() < 1e-6:
			dir = fwd
		else:
			dir = dir.normalized()
		var ang := fwd.angle_to(dir)
		if ang > cone:
			dir = fwd.slerp(dir, cone / ang).normalized()
		_aim_mount(k, from + dir * 100.0)


var _glow_shown := -1.0  # engine glow as written to the meshes; -1: write it again


## The engine glow is written only when it changes by a visible step, and again when a mesh is added.
func _process(_delta: float) -> void:
	var glow := snappedf(thrust_level, MountSystem.ENGINE_STEP)
	if grid == null or glow == _glow_shown:
		return
	_glow_shown = glow
	if mounts != null and is_instance_valid(mounts):
		mounts.set_engine(glow)
	for mi in chunk_meshes():
		mi.set_instance_shader_parameter("engine", glow)
	if skin != null:
		skin.set_engine(glow)


func _notification(what: int) -> void:
	if what == NOTIFICATION_CHILD_ORDER_CHANGED:
		_glow_shown = -1.0
