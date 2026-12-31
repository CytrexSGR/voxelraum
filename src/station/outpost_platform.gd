class_name OutpostPlatform
extends RefCounted
## The small station a kit unfolds into: core, a slip to lie at, storage, two turrets with a clear sky, lamps and
## decks with room to build on. Built from blocks of the station palette only, so every block of it can be taken off
## and put back in build mode. Offsets below are from the core.

const VOXEL_M := 1.0
const SIZE := Vector3i(72, 40, 88)
const CORE_AT := Vector3i(36, 18, 40)

const PAINT_ORANGE := 3
const PAINT_NAVY := 7
const PAINT_DARK := 14


## {"grid", "voxel_size", "name"}, a new grid on every call: a spine with a slip fork ahead, storage behind and two flat
## wings to build on.
static func blueprint() -> Dictionary:
	var g := VoxelGrid.new(SIZE.x, SIZE.y, SIZE.z)
	_hub(g, 5, 4)
	_slip(g)
	_tail(g)
	_wings(g)
	_gun(g, 0, 5, 0)
	_gun(g, 0, -5, 0, true)
	return {"grid": g, "voxel_size": VOXEL_M, "name": "Outpost platform"}


static func _put(g: VoxelGrid, c: Vector3i, id: int, paint := 0) -> void:
	var p := CORE_AT + c
	if g.inside(p.x, p.y, p.z):
		g.set_at(p.x, p.y, p.z, id, Blocks.default_shade(id), 0, paint)


static func _box(g: VoxelGrid, a: Vector3i, b: Vector3i, id: int, paint := 0) -> void:
	for x in range(mini(a.x, b.x), maxi(a.x, b.x) + 1):
		for y in range(mini(a.y, b.y), maxi(a.y, b.y) + 1):
			for z in range(mini(a.z, b.z), maxi(a.z, b.z) + 1):
				_put(g, Vector3i(x, y, z), id, paint)


static func _module(g: VoxelGrid, c: Vector3i, id: int, rot := 0) -> void:
	if not Modules.stamp(g, CORE_AT + c, id, rot):
		push_error("OutpostPlatform: cannot stamp %s at %s" % [Blocks.NAME[id], c])


## The drum around the core: armoured edges, a glass belt and an orange band.
static func _hub(g: VoxelGrid, half: int, high: int) -> void:
	for x in range(-half, half + 1):
		for y in range(-high, high + 1):
			for z in range(-half, half + 1):
				var off := absi(x) + absi(z)
				if off > half + half / 2:
					continue   # cut corners
				var side := absi(x) == half or absi(z) == half or off == half + half / 2
				var cap := absi(y) == high
				if not side and not cap:
					continue
				var id := Blocks.PLATE
				var paint := 0
				if cap and side:
					id = Blocks.ARMOR
				elif side and y == 0:
					id = Blocks.GLASS
				elif side and absi(y) == 2:
					paint = PAINT_ORANGE
				elif cap:
					id = Blocks.S_HULL
				_put(g, Vector3i(x, y, z), id, paint)
	_put(g, Vector3i.ZERO, Blocks.CORE)
	# The core is held on all six sides.
	for y in range(-high + 1, high):
		if y != 0:
			_put(g, Vector3i(0, y, 0), Blocks.S_HULL)
	for k in range(1, half):
		for s: int in [-1, 1]:
			_put(g, Vector3i(k * s, 0, 0), Blocks.S_HULL)
			_put(g, Vector3i(0, 0, k * s), Blocks.S_HULL)


## A turret base with its lamp ring, on a deck at height `y` (below = -1: it hangs under it).
static func _gun(g: VoxelGrid, x: int, y: int, z: int, below := false) -> void:
	var up := -1 if below else 1
	_box(g, Vector3i(x - 2, y, z - 2), Vector3i(x + 2, y, z + 2), Blocks.ARMOR)
	_module(g, Vector3i(x, y + up, z), Blocks.TURRET, Modules.from_face(Vector3i(0, up, 0), 0))


## The slip: a deck ahead, two prongs with lamps.
static func _slip(g: VoxelGrid) -> void:
	for z in range(6, 27):
		for x in range(-3, 4):
			var edge := absi(x) == 3
			var stripe := z % 6 < 2
			_put(g, Vector3i(x, -2, z), Blocks.PLATE, PAINT_ORANGE if edge and stripe else (PAINT_DARK if x == 0 else 0))
	for s: int in [-1, 1]:
		_box(g, Vector3i(3 * s, -2, 27), Vector3i(5 * s, -2, 38), Blocks.PLATE)
		_box(g, Vector3i(5 * s, -1, 27), Vector3i(5 * s, -1, 38), Blocks.S_HULL)
		for z in range(8, 39, 6):
			var x := (5 if z > 26 else 3) * s
			_put(g, Vector3i(x, 0 if z > 26 else -1, z), Blocks.LIGHT)
		_put(g, Vector3i(4 * s, -2, 39), Blocks.ACCENT)


## The spine aft, the storage on a deck beside it.
static func _tail(g: VoxelGrid) -> void:
	_box(g, Vector3i(-1, -1, -30), Vector3i(1, 1, -6), Blocks.GIRDER)
	_box(g, Vector3i(-5, -2, -28), Vector3i(5, -2, -12), Blocks.PLATE)
	_module(g, Vector3i(-3, -1, -16), Blocks.STORAGE)
	_module(g, Vector3i(3, -1, -16), Blocks.STORAGE)
	_box(g, Vector3i(-3, -1, -33), Vector3i(3, 1, -31), Blocks.ARMOR)
	for s: int in [-1, 1]:
		_put(g, Vector3i(3 * s, 2, -31), Blocks.LIGHT)


## A boom each side and a thin deck at its end.
static func _wings(g: VoxelGrid) -> void:
	for s: int in [-1, 1]:
		_box(g, Vector3i(6 * s, 0, -1), Vector3i(15 * s, 0, 1), Blocks.GIRDER)
		for x in range(16, 31):
			for z in range(-10, 11):
				var rim := x == 30 or x == 16 or absi(z) == 10
				var line := z == 0 or x == 23
				_put(g, Vector3i(x * s, 0, z), Blocks.ARMOR if rim else Blocks.PLATE,
						PAINT_NAVY if not rim and not line and (x + z) % 2 == 0 else 0)
		for z: int in [-10, 10]:
			_put(g, Vector3i(30 * s, 1, z), Blocks.LIGHT)
			_put(g, Vector3i(16 * s, 1, z), Blocks.LIGHT)
