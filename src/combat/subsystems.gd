class_name Subsystems
extends RefCounted
## The chosen-target view of a body: its thrusters, shield generators, weapons, hangars and jump drive as subsystems, where they are in
## the world, and which of them sit without armour in front (docs/plan-hangar.md, stage 2(a), track D). Track F landed the signatures.
##
## A subsystem is one anchor cell of a function block (a thruster of any size, SHIELD_M / SHIELD_L, every weapon def, a hangar, the jump
## drive, the core). It counts as lost when that cell is gone. The player picks one (`Ship.target_sub`, the `target_subsystem` key or
## command) on his target (`focus`: the hostile ship in the reticle or a picked pirate nest); large NPC warships pick one on his ship
## for a while (`npc_pick`). The game code computes the aim point from it (`aim_point`), the client only sends the choice (MP3).

enum Kind { CORE, THRUSTER, SHIELD, WEAPON, HANGAR, JUMP }

## What the key cycles over and the HUD lists, in this order. The core is a subsystem of the list but never a target.
const TARGETABLE: Array[int] = [Kind.THRUSTER, Kind.SHIELD, Kind.WEAPON, Kind.HANGAR, Kind.JUMP]
## `status` calls a kind DAMAGED while any of its members is lost or below this share of its hit points.
const DAMAGED_BELOW := 0.75
## States of `status`.
const OK := 0
const DAMAGED := 1
const LOST := 2

const _NAME_ONE: Array[String] = ["core", "thruster", "shield generator", "weapon", "hangar", "jump drive"]
const _NAME_MANY: Array[String] = ["cores", "thrusters", "shield generators", "weapons", "hangars", "jump drives"]
const _LABEL: Array[String] = ["Core", "Thrusters", "Shields", "Weapons", "Hangars", "Jump drive"]

## NPC classes that go for a system on the player's ship: for the last `NPC_PICK_S` seconds of every `NPC_CYCLE_S`, shield generators
## and thrusters first in turns.
const NPC_PICKERS: Array[String] = ["frigate", "cruiser", "capital"]
const NPC_CYCLE_S := 14.0
const NPC_PICK_S := 6.0

static var _kind_of_block := PackedInt32Array()


static func _ensure() -> void:
	if _kind_of_block.size() == Blocks.COUNT:
		return
	_kind_of_block.resize(Blocks.COUNT)
	_kind_of_block.fill(-1)
	_kind_of_block[Blocks.CORE] = Kind.CORE
	for id: int in [Blocks.THRUSTER, Blocks.THRUSTER_M, Blocks.THRUSTER_L]:
		_kind_of_block[id] = Kind.THRUSTER
	for id: int in Modules.SHIELDS:
		_kind_of_block[id] = Kind.SHIELD
	for id: int in Modules.HANGARS:
		_kind_of_block[id] = Kind.HANGAR
	_kind_of_block[Blocks.JUMP_DRIVE] = Kind.JUMP
	_kind_of_block[Blocks.LASER] = Kind.WEAPON
	for id in range(1, Blocks.COUNT):
		if Weapons.is_weapon(id):
			_kind_of_block[id] = Kind.WEAPON


## The `Kind` of block `id`, -1 for a block that is no subsystem.
static func kind_of(id: int) -> int:
	_ensure()
	return _kind_of_block[id] if id >= 0 and id < _kind_of_block.size() else -1


static func kind_name(kind: int, plural := false) -> String:
	var a := _NAME_MANY if plural else _NAME_ONE
	return a[kind] if kind >= 0 and kind < a.size() else "subsystem"


## Short capitalised label of a kind for the HUD ("Thrusters", "Shields").
static func kind_label(kind: int) -> String:
	return _LABEL[kind] if kind >= 0 and kind < _LABEL.size() else "Subsystem"


## Padded grid indices of every subsystem anchor in `g`, ascending.
static func anchor_indices(g: VoxelGrid) -> PackedInt32Array:
	_ensure()
	var out := PackedInt32Array()
	if g == null:
		return out
	for id in range(1, Blocks.COUNT):
		if _kind_of_block[id] < 0:
			continue
		var i := g.cells.find(id, 0)
		while i >= 0:
			out.append(i)
			i = g.cells.find(id, i + 1)
	out.sort()
	return out


static func _local_of(b: VoxelBody, i: int) -> Vector3:
	var c := b.grid.coords(i)
	return b.origin_offset + (Vector3(c) + Vector3(0.5, 0.5, 0.5)) * b.voxel_size


static func _intact_of(g: VoxelGrid, i: int) -> float:
	var id := g.cells[i]
	var f := clampf(g.hp[i] / Blocks.HP[id], 0.0, 1.0)
	if Modules.is_anchor(id):
		f *= Modules.intact_fraction(g, g.coords(i))
	return f


## One entry per subsystem anchor still standing: {kind: int, idx: int (grid index of the anchor), local: Vector3 (body-local metres,
## the anchor cell's centre), intact: float 0..1 (its hit points times the share of its footprint that is left)}, ascending by idx.
static func list(b: VoxelBody) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if b == null or not is_instance_valid(b) or b.grid == null:
		return out
	var g := b.grid
	for i in _anchors_of(b):
		out.append({"kind": _kind_of_block[g.cells[i]], "idx": i, "local": _local_of(b, i), "intact": _intact_of(g, i)})
	return out


## The anchors of `b`: the ones its watch keeps (no walk through the grid, so a list of a cruiser or a landmark station costs
## next to nothing), else a scan.
static func _anchors_of(b: VoxelBody) -> PackedInt32Array:
	var w := SubsystemWatch.of(b)
	return w.anchors() if w != null and w.watching() else anchor_indices(b.grid)


## The body the choice of `ship` is made on: the pirate nest he picked while it is in the reticle (`Ship.site_target`, a nest dies
## with its core), else the living ship in the reticle; null for none and for a wreck.
static func focus(ship: Ship) -> VoxelBody:
	if ship == null or not is_instance_valid(ship):
		return null
	if is_instance_valid(ship.site_target) and ship.site_target.grid != null and ship.site_target.anchor >= 0:
		return ship.site_target
	if not is_instance_valid(ship.soft_target) or ship.soft_target.grid == null:
		return null
	var t := ship.soft_target as Ship
	return t if t != null and t.alive else null


## True when `idx` is the anchor cell of a subsystem of `b` that can be chosen as a target (not the core).
static func is_choice(b: VoxelBody, idx: int) -> bool:
	if b == null or not is_instance_valid(b) or b.grid == null or idx < 0 or idx >= b.grid.cells.size():
		return false
	var k := kind_of(b.grid.cells[idx])
	return k >= 0 and k != Kind.CORE


## World position of the subsystem anchored at grid index `idx` (follows the body's rotation). A cell that is gone or no subsystem
## gives the body's centre of mass.
static func world_point(b: VoxelBody, idx: int) -> Vector3:
	if b == null or not is_instance_valid(b):
		return Vector3.ZERO
	if b.grid == null or idx < 0 or idx >= b.grid.cells.size() or kind_of(b.grid.cells[idx]) < 0:
		return b.com_world()
	return b.to_global(_local_of(b, idx))


## The anchor `shooter` goes for on `target`: the chosen subsystem (`Ship.target_sub`) when `target` is the shooter's `focus` and that
## anchor still stands, else -1. A drone goes for what the player on its carrier chose.
static func choice_for(shooter: Object, target: VoxelBody) -> int:
	var s := shooter as Ship
	var drone := shooter as Drone
	if drone != null:
		s = drone.carrier as Ship if is_instance_valid(drone.carrier) else null
		if s != null and s.sub_by_pilot:
			return -1
	if s == null or s.target_sub < 0 or not is_instance_valid(target) or target != focus(s) or not is_choice(target, s.target_sub):
		return -1
	return s.target_sub


## Where `shooter` aims at `target`: its choice (`choice_for`), else the target's centre of mass.
static func aim_point(shooter: Object, target: VoxelBody) -> Vector3:
	var i := choice_for(shooter, target)
	return world_point(target, i) if i >= 0 else target.com_world()


## The standing anchor of `kind` on `b` nearest to `from`, -1 for none.
static func nearest_of(b: VoxelBody, kind: int, from: Vector3) -> int:
	var best := -1
	var best_d := INF
	for e in list(b):
		if (e["kind"] as int) != kind:
			continue
		var d := from.distance_squared_to(b.to_global(e["local"] as Vector3))
		if d < best_d:
			best_d = d
			best = e["idx"] as int
	return best


## Per kind of `TARGETABLE` that the body ever had: {kind, total (at the baseline of its watch, never less than what stands), alive,
## intact (the lowest of the standing ones, 1.0 when none), state (OK, DAMAGED, LOST), anchors (their grid indices)}.
static func status(b: VoxelBody) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if b == null or not is_instance_valid(b) or b.grid == null:
		return out
	var w := SubsystemWatch.of(b)
	var alive := {}
	var low := {}
	var idxs := {}
	for e in list(b):
		var k: int = e["kind"]
		alive[k] = (alive.get(k, 0) as int) + 1
		low[k] = minf(low.get(k, 1.0) as float, e["intact"] as float)
		if not idxs.has(k):
			idxs[k] = PackedInt32Array()
		(idxs[k] as PackedInt32Array).append(e["idx"] as int)
	for k in TARGETABLE:
		var n: int = alive.get(k, 0)
		var total := maxi(n, w.total(k) if w != null else 0)
		if total <= 0:
			continue
		var st := OK
		if n == 0:
			st = LOST
		elif n < total or (low[k] as float) < DAMAGED_BELOW:
			st = DAMAGED
		out.append({"kind": k, "total": total, "alive": n, "intact": low.get(k, 1.0), "state": st,
				"anchors": idxs.get(k, PackedInt32Array())})
	return out


## The next choice after `current` for a shooter at `from`: the next kind of `TARGETABLE` (after the one `current` belongs to) that has
## a standing subsystem on `b`, and of that kind the anchor nearest to `from`. Past the last kind it gives -1 (no choice), and from -1
## it starts at the first. -1 too when `b` has no targetable subsystem.
static func next_choice(b: VoxelBody, current: int, from: Vector3) -> int:
	var cur_pos := -1
	if current >= 0 and b != null and is_instance_valid(b) and b.grid != null and current < b.grid.cells.size():
		cur_pos = TARGETABLE.find(kind_of(b.grid.cells[current]))
	for p in range(cur_pos + 1, TARGETABLE.size()):
		var i := nearest_of(b, TARGETABLE[p], from)
		if i >= 0:
			return i
	return -1


## Applies a `target_subsystem` argument ("next", "none" or an anchor index as text) to the player's `ship`; returns the new
## `target_sub` or null with `why` set. The choice is made on `focus`.
static func choose(ship: Ship, arg: String, why: Array[String]) -> Variant:
	var t := focus(ship)
	if arg == "none":
		ship.target_sub = -1
		return -1
	if t == null:
		why.append("No target in the reticle.")
		return null
	if arg == "next":
		ship.target_sub = next_choice(t, ship.target_sub, ship.com_world())
		return ship.target_sub
	if not arg.is_valid_int():
		why.append("The index must be a number, \"next\" or \"none\".")
		return null
	var i := arg.to_int()
	if not is_choice(t, i):
		why.append("The target has no such subsystem.")
		return null
	ship.target_sub = i
	return i


## A large NPC warship `shooter` picks its aim on `target` (the player's ship; null drops the pick) at `t` seconds of its fight:
## for a part of the time the nearest shield generator or thruster, else none.
static func npc_pick(shooter: Ship, target: Ship, t: float) -> void:
	if target == null or not NPC_PICKERS.has(shooter.class_id) or fmod(t, NPC_CYCLE_S) < NPC_CYCLE_S - NPC_PICK_S:
		if shooter.sub_by_pilot:
			shooter.target_sub = -1
		return
	var kinds: Array[int] = [Kind.SHIELD, Kind.THRUSTER]
	if int(t / NPC_CYCLE_S) % 2 == 1:
		kinds.reverse()
	# The pick holds while it stands: nearest of a kind is asked only when there is none.
	if shooter.sub_by_pilot and is_choice(target, shooter.target_sub) and kinds.has(kind_of(target.grid.cells[shooter.target_sub])):
		return
	shooter.sub_by_pilot = true
	shooter.target_sub = -1
	for k in kinds:
		shooter.target_sub = nearest_of(target, k, shooter.com_world())
		if shooter.target_sub >= 0:
			return


## Kind -> [exposed, total] for the subsystems of a grid (the kinds of `TARGETABLE` that it has). A subsystem is exposed when a ray
## from its anchor cell along one of the six axes leaves the grid without passing an armour cell; hull, the module's own cells and
## air do not stop a ray. The design sheet hides its "Exposed" line on an empty result.
static func exposed(g: VoxelGrid) -> Dictionary:
	var out := {}
	if g == null:
		return out
	_ensure()
	for i in anchor_indices(g):
		var k := _kind_of_block[g.cells[i]]
		if k == Kind.CORE:
			continue
		if not out.has(k):
			out[k] = [0, 0]
		(out[k] as Array)[1] += 1
		if _ray_open(g, i):
			(out[k] as Array)[0] += 1
	return out


static func _ray_open(g: VoxelGrid, i: int) -> bool:
	var c := g.coords(i)
	var steps: Array[int] = [g.sx - 1 - c.x, c.x, g.sy - 1 - c.y, c.y, g.sz - 1 - c.z, c.z]
	for d in 6:
		var step := g.nb[d]
		var at := i
		var clear := true
		for _s in steps[d]:
			at += step
			if Blocks.is_armor(g.cells[at]):
				clear = false
				break
		if clear:
			return true
	return false
