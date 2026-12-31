class_name Modules
## Large functional modules live in the grid as ordinary cells: one anchor (function id + orientation in
## `VoxelGrid.rot`) plus filler cells (docs/plan-build-2.md, decision 1). This file is the single place
## that knows footprints, orientations and how to find a module again from one of its cells.
##
## Orientation = face normal (6) x yaw (4) = 24 signed permutation matrices with det +1,
## rot = face * 4 + yaw, basis = R_face * Ry(yaw). Local +Y = face normal, local -Z = front. Index 0 =
## identity, `from_face(Vector3i.UP, 0) == 0`. Footprints are x-symmetric (odd width centred on the
## anchor), so a mirror across the body's x axis maps a module to a module (`mirror_x`).

const NONE := Vector3i(-1, -1, -1)
const ORIENT_COUNT := 24
## Strength of a module in units; missing = 1. `units` sums these over anchors.
const POWER := {Blocks.REFINERY: 2, Blocks.ASSEMBLER: 1, Blocks.STORAGE: 4, Blocks.SHIPYARD: 1,
	Blocks.TURRET: 1, Blocks.LASER_M: 1, Blocks.THRUSTER_M: 6, Blocks.CARGO_M: 12,
	Blocks.THRUSTER_L: 18, Blocks.CARGO_L: 45, Blocks.JUMP_DRIVE: 1,
	# Combat 2: M weapons count 1 turret unit (the default), L weapons 3; shields count in SHIELD_M units.
	Blocks.LASER_L: 3, Blocks.RAIL_L: 3, Blocks.TORPEDO_L: 3, Blocks.SHIELD_M: 1, Blocks.SHIELD_L: 4,
	# Economy (docs/plan-economy.md, Decision 8): the greenhouse is the big one, the other new modules count 1.
	Blocks.GREENHOUSE: 2,
	# Stage 2(a): hangars (docs/plan-hangar.md, track F).
	Blocks.HANGAR_S: 2, Blocks.HANGAR_M: 6,
	# Outposts (docs/plan-sandbox-5-outposts.md): the mining rig counts 1.
	Blocks.MINING_RIG: 1}
## Module anchor -> the legacy single-cell id it replaces (same family in `units` and `anchors`).
const FAMILY := {Blocks.LASER_M: Blocks.LASER, Blocks.THRUSTER_M: Blocks.THRUSTER, Blocks.CARGO_M: Blocks.CARGO,
	Blocks.THRUSTER_L: Blocks.THRUSTER, Blocks.CARGO_L: Blocks.CARGO}
## Combat 2: anchors that count in the family of another anchor (`units`, `anchors`): every M and L weapon belongs
## to the TURRET family, SHIELD_L to SHIELD_M. Kept apart from FAMILY on purpose: callers read `FAMILY.values()`
## as "the legacy single-cell ids" (clip rotation, station composer), and TURRET / SHIELD_M anchors keep their rot.
const FAMILY_ALSO := {Blocks.CANNON_M: Blocks.TURRET, Blocks.MISSILE_M: Blocks.TURRET, Blocks.FLAK_M: Blocks.TURRET,
	Blocks.LASER_L: Blocks.TURRET, Blocks.RAIL_L: Blocks.TURRET, Blocks.TORPEDO_L: Blocks.TURRET,
	Blocks.SHIELD_L: Blocks.SHIELD_M,
	Blocks.HANGAR_M: Blocks.HANGAR_S}

const _FACES: Array[Vector3i] = [Vector3i.UP, Vector3i.DOWN, Vector3i.RIGHT, Vector3i.LEFT, Vector3i.BACK, Vector3i.FORWARD]
## Module anchors that carry a function (without the legacy single cells).
const _ANCHORS: Array[int] = [Blocks.TURRET, Blocks.REFINERY, Blocks.ASSEMBLER, Blocks.STORAGE, Blocks.SHIPYARD,
	Blocks.LASER_M, Blocks.THRUSTER_M, Blocks.CARGO_M, Blocks.JUMP_DRIVE, Blocks.THRUSTER_L, Blocks.CARGO_L,
	Blocks.CANNON_S, Blocks.MISSILE_S, Blocks.PD_S, Blocks.CANNON_M, Blocks.MISSILE_M, Blocks.FLAK_M,
	Blocks.LASER_L, Blocks.RAIL_L, Blocks.TORPEDO_L, Blocks.SHIELD_M, Blocks.SHIELD_L,
	Blocks.FOUNDRY, Blocks.ELECTRONICS_FAB, Blocks.GREENHOUSE, Blocks.MUNITIONS_WORKS, Blocks.TRADE_PORT,
	Blocks.HANGAR_S, Blocks.HANGAR_M, Blocks.MINING_RIG]
## Modules that reach far above their anchor. `find_anchor` looks them up by their anchors, so that its box search
## does not grow for every other cell of every hull.
const _TALL: Array[int] = [Blocks.MINING_RIG]
const _LEGACY: Array[int] = [Blocks.LASER, Blocks.THRUSTER, Blocks.CARGO]
const _FILLERS: Array[int] = [Blocks.TURRET_BASE, Blocks.REF_SHELL, Blocks.REF_BAND, Blocks.FAB_SHELL,
	Blocks.STORE_SHELL, Blocks.YARD_FRAME, Blocks.THRUSTER_RING, Blocks.CARGO_SHELL, Blocks.JUMP_COIL,
	Blocks.HEAVY_BASE, Blocks.SHIELD_COIL, Blocks.FOUNDRY_SHELL, Blocks.GREEN_GLASS, Blocks.PORT_RING,
	Blocks.HANGAR_SHELL]
## Combat 2 weapon anchors by socket size (S 1x1x1 gimbal, M 3x1x3 of TURRET_BASE, L 5x1x5 of HEAVY_BASE).
## All anchors of one size share a footprint, so `swap_anchor` changes the weapon on a socket in place.
const WEAPONS_S: Array[int] = [Blocks.LASER_M, Blocks.CANNON_S, Blocks.MISSILE_S, Blocks.PD_S]
const WEAPONS_M: Array[int] = [Blocks.TURRET, Blocks.CANNON_M, Blocks.MISSILE_M, Blocks.FLAK_M]
const WEAPONS_L: Array[int] = [Blocks.LASER_L, Blocks.RAIL_L, Blocks.TORPEDO_L]
const SHIELDS: Array[int] = [Blocks.SHIELD_M, Blocks.SHIELD_L]
## Stage 2(a): the hangar anchors. HANGAR_S 3x2x3 and HANGAR_M 5x3x5 of HANGAR_SHELL; the launch lane is the clearance box of 3 x 3 x 3
## cells right above the footprint along local +Y (`bay_mouth` is the centre of the top face it opens on).
const HANGARS: Array[int] = [Blocks.HANGAR_S, Blocks.HANGAR_M]

static var _bases: Array[Basis] = []
static var _by_key: Dictionary = {}
static var _fp_off: Dictionary = {}   # anchor id -> Array[Vector3i] (rotation 0, anchor first)
static var _fp_ids: Dictionary = {}   # anchor id -> PackedByteArray
static var _fp_cache: Dictionary = {} # id * 32 + rot -> Array[Vector3i]
static var _clearance: Dictionary = {}
static var _max_extent := 0
static var _near_extent := 0   # without the tall modules: the box `find_anchor` searches


# --- orientations -----------------------------------------------------------------------

static func _ry(q: int) -> Basis:
	var b := Basis.IDENTITY
	var turn := Basis(Vector3(0, 0, -1), Vector3(0, 1, 0), Vector3(1, 0, 0))  # x -> -z, z -> x
	for k in posmod(q, 4):
		b = turn * b
	return b


static func _basis_key(b: Basis) -> int:
	var k := 0
	for c in 3:
		var col := b[c]
		for a in 3:
			k = k * 3 + (roundi(col[a]) + 1)
	return k


static func _ensure() -> void:
	if not _bases.is_empty():
		return
	var face_basis: Array[Basis] = [
		Basis.IDENTITY,
		Basis(Vector3(1, 0, 0), Vector3(0, -1, 0), Vector3(0, 0, -1)),   # DOWN: y -> -y
		Basis(Vector3(0, -1, 0), Vector3(1, 0, 0), Vector3(0, 0, 1)),    # +X: y -> x
		Basis(Vector3(0, 1, 0), Vector3(-1, 0, 0), Vector3(0, 0, 1)),    # -X: y -> -x
		Basis(Vector3(1, 0, 0), Vector3(0, 0, 1), Vector3(0, -1, 0)),    # +Z: y -> z
		Basis(Vector3(1, 0, 0), Vector3(0, 0, -1), Vector3(0, 1, 0)),    # -Z: y -> -z
	]
	for f in 6:
		for yaw in 4:
			var b := face_basis[f] * _ry(yaw)
			_by_key[_basis_key(b)] = _bases.size()
			_bases.append(b)
	_build_footprints()


static func _index_of(b: Basis) -> int:
	return _by_key[_basis_key(b)] as int


## Exact integer basis of orientation `rot` (columns are the images of the local axes).
static func basis(rot: int) -> Basis:
	_ensure()
	return _bases[posmod(rot, ORIENT_COUNT)]


static func rotate(rot: int, v: Vector3i) -> Vector3i:
	var r := basis(rot) * Vector3(v)
	return Vector3i(roundi(r.x), roundi(r.y), roundi(r.z))


## basis(a) * basis(b): `b` first, then `a`.
static func compose(a: int, b: int) -> int:
	return _index_of(basis(a) * basis(b))


## Orientation with local +Y = `normal` and `yaw` quarter turns about it (0..3).
static func from_face(normal: Vector3i, yaw: int) -> int:
	var f := _FACES.find(normal)
	if f < 0:
		return 0
	return f * 4 + posmod(yaw, 4)


## Extra quarter turns about the body's +Y axis (paste): the result is Ry(q) * basis(rot).
static func yaw_turn(rot: int, quarter_turns: int) -> int:
	return _index_of(_ry(quarter_turns) * basis(rot))


## M R M with M = diag(-1, 1, 1): the orientation of the mirror image across the body's x axis.
static func mirror_x(rot: int) -> int:
	return mirrored(rot, 1)


## Orientation of the mirror image of a module across the body planes in `axes` (bit 0 = the plane normal to x, bit 1 = y,
## bit 2 = z; several bits = the reflections one after the other, so the image of a pair of planes is the half turn).
## One reflection F turns a module into its mirror image F R S, where S = diag(-1, 1, 1) is the module's own left-right
## symmetry (footprints and clearance are x-symmetric in the module's frame, see the header): the result is a proper
## rotation again, and `footprint(id, mirrored(rot, axes))` is the footprint mirrored across the same planes. An odd
## count of reflections needs that S, an even count does not (two reflections are a rotation already).
static func mirrored(rot: int, axes: int) -> int:
	var sc := Vector3.ONE
	var flips := 0
	for a in 3:
		if (axes & (1 << a)) != 0:
			sc[a] = -1.0
			flips += 1
	var b := Basis.from_scale(sc) * basis(rot)
	if flips % 2 == 1:
		b = b * Basis(Vector3(-1, 0, 0), Vector3(0, 1, 0), Vector3(0, 0, 1))
	return _index_of(b)


# --- classification ---------------------------------------------------------------------

## Function cell of a module, including the legacy single cells LASER, THRUSTER, CARGO.
static func is_anchor(id: int) -> bool:
	return _ANCHORS.has(id) or _LEGACY.has(id)


static func anchor_ids() -> Array[int]:
	return _ANCHORS


static func is_filler(id: int) -> bool:
	return _FILLERS.has(id)


# --- footprints -------------------------------------------------------------------------

static func _box(x0: int, x1: int, y0: int, y1: int, z0: int, z1: int) -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	for y in range(y0, y1 + 1):
		for z in range(z0, z1 + 1):
			for x in range(x0, x1 + 1):
				out.append(Vector3i(x, y, z))
	return out


## Fills `_fp_off`/`_fp_ids` for one anchor: `cells` = [[offset, id], ...] in any order, anchor first after.
static func _def(anchor: int, cells: Array) -> void:
	var offs: Array[Vector3i] = [Vector3i.ZERO]
	var ids := PackedByteArray([anchor])
	for e: Array in cells:
		var o: Vector3i = e[0]
		if o == Vector3i.ZERO:
			continue
		offs.append(o)
		ids.append(e[1] as int)
	_fp_off[anchor] = offs
	_fp_ids[anchor] = ids


static func _fill(box: Array[Vector3i], id: int) -> Array:
	var out := []
	for o in box:
		out.append([o, id])
	return out


static func _build_footprints() -> void:
	_def(Blocks.TURRET, _fill(_box(-1, 1, 0, 0, -1, 1), Blocks.TURRET_BASE))
	var ref := _fill(_box(-1, 1, 0, 5, -1, 1), Blocks.REF_SHELL)
	for e: Array in ref:
		var o: Vector3i = e[0]
		if (o.y == 2 or o.y == 4) and not (o.x == 0 and o.z == 0):
			e[1] = Blocks.REF_BAND
	_def(Blocks.REFINERY, ref)
	_def(Blocks.ASSEMBLER, _fill(_box(-1, 1, 0, 2, -1, 1), Blocks.FAB_SHELL))
	_def(Blocks.STORAGE, _fill(_box(-1, 1, 0, 1, -1, 1), Blocks.STORE_SHELL))
	var yard := _fill(_box(-2, 2, 0, 0, -2, 2), Blocks.YARD_FRAME)
	for cx: int in [-2, 2]:
		for cz: int in [-2, 2]:
			yard.append([Vector3i(cx, 1, cz), Blocks.YARD_FRAME])
			yard.append([Vector3i(cx, 2, cz), Blocks.LIGHT])
	_def(Blocks.SHIPYARD, yard)
	_def(Blocks.LASER_M, [])
	_def(Blocks.THRUSTER_M, _fill(_box(-1, 1, 0, 0, -1, 1), Blocks.THRUSTER_RING))
	_def(Blocks.CARGO_M, _fill(_box(-1, 1, 0, 1, -1, 1), Blocks.CARGO_SHELL))
	# World 1: Shipwrights' large modules and the jump drive (docs/plan-world-1.md, data model).
	_def(Blocks.THRUSTER_L, _fill(_box(-2, 2, 0, 0, -2, 2), Blocks.THRUSTER_RING))
	_def(Blocks.CARGO_L, _fill(_box(-2, 2, 0, 2, -2, 2), Blocks.CARGO_SHELL))
	_def(Blocks.JUMP_DRIVE, _fill(_box(-1, 1, 0, 1, -1, 1), Blocks.JUMP_COIL))
	for id in _LEGACY:
		_def(id, [])
	# Combat 2 (docs/plan-combat-2.md, decision 2): sockets per size, shield generators.
	for id: int in [Blocks.CANNON_S, Blocks.MISSILE_S, Blocks.PD_S]:
		_def(id, [])
		_clearance[id] = _box(0, 0, 1, 2, 0, 0)
	for id: int in [Blocks.CANNON_M, Blocks.MISSILE_M, Blocks.FLAK_M]:
		_def(id, _fill(_box(-1, 1, 0, 0, -1, 1), Blocks.TURRET_BASE))
		_clearance[id] = _box(-1, 1, 1, 3, -1, 1)
	for id: int in WEAPONS_L:
		_def(id, _fill(_box(-2, 2, 0, 0, -2, 2), Blocks.HEAVY_BASE))
		_clearance[id] = _box(-2, 2, 1, 4, -2, 2)
	_def(Blocks.SHIELD_M, _fill(_box(-1, 1, 0, 1, -1, 1), Blocks.SHIELD_COIL))
	_def(Blocks.SHIELD_L, _fill(_box(-2, 2, 0, 2, -2, 2), Blocks.SHIELD_COIL))
	# Economy (docs/plan-economy.md, Decision 8): footprints of the production modules and the trade port, dressed with
	# the fillers that exist (no new block ids): a glowing crucible band, light racks, a framed glass roof, hazard
	# stripes, a ring with lights. The cell offsets are the ones E0 froze.
	var foundry := _fill(_box(-1, 1, 0, 3, -1, 1), Blocks.FOUNDRY_SHELL)
	for e: Array in foundry:
		var o: Vector3i = e[0]
		if o.y == 2 and not (o.x == 0 and o.z == 0):
			e[1] = Blocks.REF_BAND
	_def(Blocks.FOUNDRY, foundry)
	var fab := _fill(_box(-1, 1, 0, 2, -1, 1), Blocks.FAB_SHELL)
	for e: Array in fab:
		var o: Vector3i = e[0]
		if o.y == 2 and absi(o.x) == 1 and absi(o.z) == 1:
			e[1] = Blocks.LIGHT
	_def(Blocks.ELECTRONICS_FAB, fab)
	var green := _fill(_box(-2, 2, 0, 1, -2, 2), Blocks.GREEN_GLASS)
	for e: Array in green:
		var o: Vector3i = e[0]
		if o.y == 1 and (absi(o.x) == 2 or absi(o.z) == 2):
			e[1] = Blocks.STORE_SHELL
	_def(Blocks.GREENHOUSE, green)
	var works := _fill(_box(-1, 1, 0, 2, -1, 1), Blocks.FAB_SHELL)
	for e: Array in works:
		var o: Vector3i = e[0]
		if o.y == 1 and (o.x + o.z) % 2 == 0 and not (o.x == 0 and o.z == 0):
			e[1] = Blocks.TURRET_BASE
	_def(Blocks.MUNITIONS_WORKS, works)
	var port := _fill(_box(-2, 2, 0, 2, -2, 2), Blocks.PORT_RING)
	for e: Array in port:
		var o: Vector3i = e[0]
		if o.y == 2 and absi(o.x) == 2 and absi(o.z) == 2:
			e[1] = Blocks.LIGHT
	_def(Blocks.TRADE_PORT, port)
	# Stage 2(a): hangars. The footprint is the whole hull of the bay; the launch lane is three cells of free space above it.
	_def(Blocks.HANGAR_S, _fill(_box(-1, 1, 0, 1, -1, 1), Blocks.HANGAR_SHELL))
	_def(Blocks.HANGAR_M, _fill(_box(-2, 2, 0, 2, -2, 2), Blocks.HANGAR_SHELL))
	# The mining rig: a derrick. Four legs on a 5 x 5 plate, a deck, a narrow mast around the drill column, and four
	# arms under the top that hold the drill heads out past the frame.
	var rig := _fill(_box(-2, 2, 0, 0, -2, 2), Blocks.YARD_FRAME)
	for y in range(1, 4):
		for cx: int in [-2, 2]:
			for cz: int in [-2, 2]:
				rig.append([Vector3i(cx, y, cz), Blocks.YARD_FRAME])
	for x in range(-1, 2):
		for z: int in [-2, 2]:
			rig.append([Vector3i(x, 3, z), Blocks.REF_BAND])
			rig.append([Vector3i(z, 3, x), Blocks.REF_BAND])
	for y in range(3, 8):
		for cx: int in [-1, 1]:
			for cz: int in [-1, 1]:
				rig.append([Vector3i(cx, y, cz), Blocks.YARD_FRAME])
	for y in range(1, 8):   # the cap closes it at 8: no cell twice, or the rig would stand in its own way
		rig.append([Vector3i(0, y, 0), Blocks.THRUSTER_RING if y % 2 == 1 else Blocks.REF_BAND])
	for x in range(-1, 2):
		for z in range(-1, 2):
			rig.append([Vector3i(x, 8, z), Blocks.REF_BAND])
	for d: Vector3i in [Vector3i(1, 0, 0), Vector3i(-1, 0, 0), Vector3i(0, 0, 1), Vector3i(0, 0, -1)]:
		for k in range(1, 4):
			rig.append([d * k + Vector3i(0, 6, 0), Blocks.YARD_FRAME])
		for y: int in [4, 5]:
			rig.append([d * 3 + Vector3i(0, y, 0), Blocks.THRUSTER_RING])
	for cx: int in [-2, 2]:
		for cz: int in [-2, 2]:
			rig.append([Vector3i(cx, 4, cz), Blocks.LIGHT])
	rig.append([Vector3i(0, 9, 0), Blocks.LIGHT])
	_def(Blocks.MINING_RIG, rig)
	_clearance[Blocks.HANGAR_S] = _box(-1, 1, 2, 4, -1, 1)
	_clearance[Blocks.HANGAR_M] = _box(-1, 1, 3, 5, -1, 1)
	_clearance[Blocks.TURRET] = _box(-1, 1, 1, 3, -1, 1)
	_clearance[Blocks.LASER_M] = _box(0, 0, 1, 2, 0, 0)
	_clearance[Blocks.THRUSTER_M] = _box(-1, 1, 1, 2, -1, 1)
	_clearance[Blocks.THRUSTER_L] = _box(-2, 2, 1, 3, -2, 2)
	_max_extent = 0
	_near_extent = 0
	for id: int in _fp_off:
		for o: Vector3i in _fp_off[id]:
			var far := maxi(absi(o.x), maxi(absi(o.y), absi(o.z)))
			_max_extent = maxi(_max_extent, far)
			if not _TALL.has(id):
				_near_extent = maxi(_near_extent, far)


## Offsets (body axes, relative to the anchor) of the cells of module `id` in orientation `rot`; the
## anchor comes first. A non-module id gives just the origin.
static func footprint(id: int, rot: int) -> Array[Vector3i]:
	_ensure()
	var r := posmod(rot, ORIENT_COUNT)
	var key := id * 32 + r
	if _fp_cache.has(key):
		return (_fp_cache[key] as Array[Vector3i]).duplicate()
	var out: Array[Vector3i] = []
	if _fp_off.has(id):
		for o: Vector3i in _fp_off[id]:
			out.append(rotate(r, o))
	else:
		out.append(Vector3i.ZERO)
	_fp_cache[key] = out
	return out.duplicate()


## Block id of each footprint cell, same order as `footprint` (independent of rotation).
static func footprint_ids(id: int) -> PackedByteArray:
	_ensure()
	if _fp_ids.has(id):
		return _fp_ids[id] as PackedByteArray
	return PackedByteArray([id])


## Cells that must be empty to place the module (mount space), body axes relative to the anchor.
static func clearance(id: int, rot: int) -> Array[Vector3i]:
	_ensure()
	var out: Array[Vector3i] = []
	if _clearance.has(id):
		for o: Vector3i in _clearance[id]:
			out.append(rotate(rot, o))
	return out


## "turret", "laser", "thruster", "thruster_l", the Combat 2 weapon keys (`cannon_s` ... `torpedo_l`) and
## "shield_emitter" for mount anchors, else "".
static func mount_key(id: int) -> String:
	match id:
		Blocks.CANNON_S:
			return "cannon_s"
		Blocks.MISSILE_S:
			return "missile_s"
		Blocks.PD_S:
			return "pd_s"
		Blocks.CANNON_M:
			return "cannon_m"
		Blocks.MISSILE_M:
			return "missile_m"
		Blocks.FLAK_M:
			return "flak_m"
		Blocks.LASER_L:
			return "laser_l"
		Blocks.RAIL_L:
			return "rail_l"
		Blocks.TORPEDO_L:
			return "torpedo_l"
		Blocks.SHIELD_M, Blocks.SHIELD_L:
			return "shield_emitter"
		Blocks.TURRET:
			return "turret"
		Blocks.LASER_M:
			return "laser"
		Blocks.THRUSTER_M:
			return "thruster"
		Blocks.THRUSTER_L:
			return "thruster_l"
		Blocks.HANGAR_S:
			return "hangar_s"
		Blocks.HANGAR_M:
			return "hangar_m"
	return ""


## [base pivot, barrel pivot] in local voxels (local axes, +Y up, before the orientation is applied):
## the base pivot from the anchor cell centre (on the socket top), the barrel pivot as an offset above the
## base pivot. Static mounts (thruster) have a zero barrel offset. Non-mounts give two zero vectors.
static func mount_pivots(id: int) -> Array[Vector3]:
	match id:
		Blocks.TURRET, Blocks.CANNON_M, Blocks.MISSILE_M, Blocks.FLAK_M:
			return [Vector3(0, 0.5, 0), Vector3(0, 1.1, 0)]
		Blocks.LASER_M, Blocks.CANNON_S, Blocks.MISSILE_S, Blocks.PD_S:
			return [Vector3(0, 0.5, 0), Vector3(0, 0.35, 0)]
		Blocks.LASER_L, Blocks.RAIL_L, Blocks.TORPEDO_L:
			return [Vector3(0, 0.5, 0), Vector3(0, 1.8, 0)]
		Blocks.SHIELD_M:
			return [Vector3(0, 1.5, 0), Vector3.ZERO]   # emitter on the top face of the 2-high module
		Blocks.SHIELD_L:
			return [Vector3(0, 2.5, 0), Vector3.ZERO]
		Blocks.THRUSTER_M, Blocks.THRUSTER_L:
			return [Vector3(0, 0.5, 0), Vector3.ZERO]
	return [Vector3.ZERO, Vector3.ZERO]


## Where drones leave and enter a hangar: the centre of the open top face of the module, body axes, voxels from the anchor cell
## centre (so `basis(rot) * (0, 1.5, 0)` for the small one and `(0, 2.5, 0)` for the medium one). The launch direction is
## `basis(rot) * Vector3.UP`. Anything that is no hangar gives zero.
static func bay_mouth(id: int, rot: int) -> Vector3:
	match id:
		Blocks.HANGAR_S:
			return basis(rot) * Vector3(0, 1.5, 0)
		Blocks.HANGAR_M:
			return basis(rot) * Vector3(0, 2.5, 0)
	return Vector3.ZERO


## Rest muzzle (barrel along local -Z) in body axes, voxels from the anchor cell centre. Legacy LASER:
## (0, 0, -0.5) as before; modules without a gun: zero.
static func muzzle(id: int, rot: int) -> Vector3:
	var local := Vector3.ZERO
	match id:
		Blocks.TURRET, Blocks.CANNON_M, Blocks.MISSILE_M, Blocks.FLAK_M:
			local = Vector3(0, 0.5 + 1.1, -1.8)
		Blocks.LASER_M, Blocks.CANNON_S, Blocks.MISSILE_S, Blocks.PD_S:
			local = Vector3(0, 0.5 + 0.35, -0.6)
		Blocks.LASER_L, Blocks.RAIL_L, Blocks.TORPEDO_L:
			local = Vector3(0, 0.5 + 1.8, -3.0)
		Blocks.LASER:
			local = Vector3(0, 0, -0.5)
	return basis(rot) * local


## Largest offset (in cells, any axis) of any footprint: how far from a cell its anchor can lie.
static func max_extent() -> int:
	_ensure()
	return _max_extent


# --- grid operations --------------------------------------------------------------------

## Writes the module with its anchor at `anchor`. Refuses (false, nothing written) when a footprint cell
## lies outside the grid or is not empty. Fillers keep rot 0; paint goes on paintable cells.
static func stamp(g: VoxelGrid, anchor: Vector3i, id: int, rot: int, paint: int = 0) -> bool:
	var offs := footprint(id, rot)
	for o in offs:
		var c := anchor + o
		if not g.inside(c.x, c.y, c.z) or g.cells[g.index(c.x, c.y, c.z)] != 0:
			return false
	var ids := footprint_ids(id)
	for k in offs.size():
		var c := anchor + offs[k]
		var cid := ids[k]
		g.set_at(c.x, c.y, c.z, cid, Blocks.default_shade(cid), rot if k == 0 else 0, paint if Blocks.PAINTABLE[cid] else 0)
	return true


## The anchor of the module that cell `c` belongs to: `c` itself for an anchor, the matching anchor for a
## filler or a LIGHT pillar top that is a footprint member, NONE for plain cells, air and orphans (fillers
## whose anchor is gone). A LIGHT cell outside every footprint is plain.
static func find_anchor(g: VoxelGrid, c: Vector3i) -> Vector3i:
	var id := g.get_at(c.x, c.y, c.z)
	if id == 0:
		return NONE
	if is_anchor(id):
		return c
	if not is_filler(id) and id != Blocks.LIGHT:
		return NONE
	if Pieces.code_at(g, c) != 0:
		return NONE  # a large light piece, no module's lamp
	_ensure()
	var cells := g.cells
	for tall in _TALL:
		var at := cells.find(tall)
		while at >= 0:
			var a := g.coords(at)
			var k := footprint(tall, g.rot[at]).find(c - a)
			if k >= 0 and footprint_ids(tall)[k] == id:
				return a
			at = cells.find(tall, at + 1)
	var r := _near_extent
	for z in range(maxi(c.z - r, 0), mini(c.z + r, g.sz - 1) + 1):
		for y in range(maxi(c.y - r, 0), mini(c.y + r, g.sy - 1) + 1):
			var i := g.index(maxi(c.x - r, 0), y, z) - 1
			for x in range(maxi(c.x - r, 0), mini(c.x + r, g.sx - 1) + 1):
				i += 1
				var aid := cells[i]
				if aid == 0 or not _ANCHORS.has(aid):
					continue
				var offs := footprint(aid, g.rot[i])
				var ids := footprint_ids(aid)
				var d := c - Vector3i(x, y, z)
				for k in offs.size():
					if offs[k] == d and ids[k] == id:
						return Vector3i(x, y, z)
	return NONE


## Footprint cells of the module at `anchor` that are still present (matching id), anchor first.
static func module_cells(g: VoxelGrid, anchor: Vector3i) -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	var aid := g.get_at(anchor.x, anchor.y, anchor.z)
	if aid == 0:
		return out
	var offs := footprint(aid, g.rot[g.index(anchor.x, anchor.y, anchor.z)])
	var ids := footprint_ids(aid)
	for k in offs.size():
		var c := anchor + offs[k]
		# A light piece over a lost lamp is not the module's, as in `find_anchor`.
		if g.get_at(c.x, c.y, c.z) == ids[k] and Pieces.code_at(g, c) == 0:
			out.append(c)
	return out


## Share of the module's hit points still there (1.0 intact, 0.0 when `anchor` is not an anchor): damage takes them from
## all its cells alike (`ModuleHealth`), an edit takes cells away.
static func intact_fraction(g: VoxelGrid, anchor: Vector3i) -> float:
	var aid := g.get_at(anchor.x, anchor.y, anchor.z)
	if aid == 0:
		return 0.0
	var have := 0.0
	for c in module_cells(g, anchor):
		have += g.hp[g.index(c.x, c.y, c.z)]
	var full := 0.0
	for id in footprint_ids(aid):
		full += Blocks.HP[id]
	return have / full


## Replaces the module at `anchor` by `new_id` in place (a weapon on its socket, CARGO for SHIELD). Both
## must be module anchors with the same footprint offsets; refuses (false, nothing written) otherwise. The
## anchor id and the filler ids are rewritten; rotation, shade and paint (where the new id takes paint) stay,
## and every cell keeps its share of hit points. Cells of the old footprint that are already gone stay gone.
static func swap_anchor(g: VoxelGrid, anchor: Vector3i, new_id: int) -> bool:
	_ensure()
	var old_id := g.get_at(anchor.x, anchor.y, anchor.z)
	if old_id == 0 or not _ANCHORS.has(old_id) or not _ANCHORS.has(new_id):
		return false
	if old_id == new_id:
		return true
	var old_offs: Array[Vector3i] = _fp_off[old_id]
	var new_offs: Array[Vector3i] = _fp_off[new_id]
	if old_offs.size() != new_offs.size():
		return false
	var new_ids: PackedByteArray = _fp_ids[new_id]
	var old_ids: PackedByteArray = _fp_ids[old_id]
	var map := {}   # offset -> [old filler id, new filler id]
	for k in new_offs.size():
		map[new_offs[k]] = k
	for o in old_offs:
		if not map.has(o):
			return false
	var ai := g.index(anchor.x, anchor.y, anchor.z)
	var r := g.rot[ai]
	for k in old_offs.size():
		var c := anchor + rotate(r, old_offs[k])
		if g.get_at(c.x, c.y, c.z) != old_ids[k]:
			continue
		var nid := new_ids[map[old_offs[k]] as int]
		var i := g.index(c.x, c.y, c.z)
		if g.cells[i] == nid:
			continue
		var ratio := g.hp[i] / Blocks.HP[old_ids[k]]
		g.set_index(i, nid)
		g.hp[i] = Blocks.HP[nid] * ratio
		if not Blocks.PAINTABLE[nid]:
			g.paint[i] = 0
	return true


## Strength in units of everything in family `family` (a single-cell id such as LASER or REFINERY plus the
## module anchors that replace it): count x POWER.
static func units(g: VoxelGrid, family: int) -> int:
	var total := 0
	for id in family_ids(family):
		total += g.count_of(id) * (POWER.get(id, 1) as int)
	return total


## The block ids of `family`: the id itself and the module anchors that count for it.
static func family_ids(family: int) -> Array[int]:
	var ids: Array[int] = [family]
	for m: int in FAMILY:
		if FAMILY[m] == family:
			ids.append(m)
	for m: int in FAMILY_ALSO:
		if FAMILY_ALSO[m] == family:
			ids.append(m)
	return ids


## Padded indices of the anchors of `family` (same family rule as `units`).
static func anchors(g: VoxelGrid, family: int) -> PackedInt32Array:
	var out := PackedInt32Array()
	for id in family_ids(family):
		var i := g.cells.find(id, 0)
		while i >= 0:
			out.append(i)
			i = g.cells.find(id, i + 1)
	out.sort()
	return out
