class_name Pieces
## Large building pieces (docs/plan-parts.md): 2x2x2 or 4x4x4 cells of one plain block that are placed, removed, painted and
## drawn as one. A piece has no record of its own: every cell carries in `VoxelGrid.rot` its place inside the piece, so the
## piece is found from any of its cells and splitting, growing, undo and saves need nothing extra.
## The code: 0 = single block, 1..8 = 1 + x + 2y + 4z in a 2x2x2, 9..72 = 9 + x + 4y + 16z in a 4x4x4.
## Any set of codes is a valid state: a piece that lost cells (shot, cut, split off) is the cells still standing.
## Pure functions, safe on worker threads.

const SIZES: Array[int] = [1, 2, 4]
const MAX_CODE := 72
## The blocks that come as large pieces. Modules, props and the anchor use `rot` for their orientation.
const BLOCKS: Array[int] = [Blocks.HULL, Blocks.S_HULL, Blocks.PLATE, Blocks.ARMOR, Blocks.ARMOR_T, Blocks.GLASS, Blocks.ACCENT, Blocks.LIGHT]
## Blocks one panel spans in the block's tile (a tile is 4 blocks): a piece shows one such panel over its whole side. 1 where
## the tile frames every block, 4 where it is one composition, one lamp of the light tile; glass stays 1, the shader draws the
## pane itself.
const TILE_CELLS := {Blocks.HULL: 1, Blocks.S_HULL: 2, Blocks.PLATE: 2, Blocks.ARMOR: 4, Blocks.ARMOR_T: 4, Blocks.GLASS: 1,
	Blocks.ACCENT: 2, Blocks.LIGHT: 4.0 / 3.0}


# --- the code ------------------------------------------------------------------------------------

static func takes(id: int) -> bool:
	return BLOCKS.has(id)


## `TILE_CELLS` as a mesher needs it, 0 for a block without pieces. The surface shader draws a window pane itself, from cell
## coordinates; the cube mesher (`cube`) has the tile alone, whose pane spans 2 blocks.
static func tile_cells(id: int, cube_mesher: bool) -> float:
	if not takes(id):
		return 0.0
	return 2.0 if cube_mesher and id == Blocks.GLASS else TILE_CELLS[id] as float


## Whether block `id` may carry `rot` (saves, blueprint files, commands): a piece code or an orientation.
static func allows(id: int, rot: int) -> bool:
	return rot <= MAX_CODE if takes(id) else rot < Modules.ORIENT_COUNT


## Cells per side of the piece a cell with `code` belongs to: 1, 2 or 4.
static func size_of(code_value: int) -> int:
	return 1 if code_value == 0 else (2 if code_value <= 8 else 4)


## The place of a cell with `code_value` inside its piece, from the low corner.
@warning_ignore("integer_division")
static func offset_of(code_value: int) -> Vector3i:
	if code_value == 0:
		return Vector3i.ZERO
	var n := size_of(code_value)
	var k := code_value - _first(n)
	return Vector3i(k % n, (k / n) % n, k / (n * n))


## The code of the cell `offset` from the low corner of a piece of `n` cells per side (0 for n = 1).
static func code(offset: Vector3i, n: int) -> int:
	return _first(n) + offset.x + n * (offset.y + n * offset.z)


static func _first(n: int) -> int:
	return 0 if n == 1 else (1 if n == 2 else 9)


## The cells of a piece with its low corner at `low`, x fastest, then y, then z.
static func cube(low: Vector3i, n: int) -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	for z in n:
		for y in n:
			for x in n:
				out.append(low + Vector3i(x, y, z))
	return out


## The codes of `cube(low, n)` in the same order.
static func codes(n: int) -> PackedByteArray:
	var out := PackedByteArray()
	for k in n * n * n:
		out.append(_first(n) + k)
	return out


## The code after a quarter turn about the vertical axis, as `VoxelClip.rotated_y` turns cells.
static func turned(code_value: int) -> int:
	var n := size_of(code_value)
	var o := offset_of(code_value)
	return code(Vector3i(o.z, o.y, n - 1 - o.x), n)


## The code after mirroring on the axes in `axes` (bit 0 = x, 1 = y, 2 = z), as `VoxelClip.mirrored` flips cells.
static func mirrored(code_value: int, axes: int) -> int:
	var n := size_of(code_value)
	var o := offset_of(code_value)
	for a in 3:
		if (axes & (1 << a)) != 0:
			o[a] = n - 1 - o[a]
	return code(o, n)


# --- pieces in a grid ------------------------------------------------------------------------------

## The piece code of cell `c`: 0 for air, a single block and every block that does not come as a piece.
static func code_at(g: VoxelGrid, c: Vector3i) -> int:
	return g.rot[g.index(c.x, c.y, c.z)] if takes(g.get_at(c.x, c.y, c.z)) else 0


## Low corner of the piece cell `c` belongs to (`c` itself for anything else). May lie outside the grid when a part split off.
static func low_of(g: VoxelGrid, c: Vector3i) -> Vector3i:
	return c - offset_of(code_at(g, c))


## The cells of the piece at `c` that still stand, in the order of `cube`; [c] for any other block, [] for air.
static func cells(g: VoxelGrid, c: Vector3i) -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	var id := g.get_at(c.x, c.y, c.z)
	if id == 0:
		return out
	var k := code_at(g, c)
	if k == 0:
		out.append(c)
		return out
	var n := size_of(k)
	var at := _first(n)
	for q in cube(c - offset_of(k), n):
		if g.get_at(q.x, q.y, q.z) == id and g.rot[g.index(q.x, q.y, q.z)] == at:
			out.append(q)
		at += 1
	return out


## Whether any block of the piece of block `id` with `n` cells per side and its low corner at `low` stands in `g`.
static func stands(g: VoxelGrid, low: Vector3i, id: int, n: int) -> bool:
	var at := _first(n)
	for q in cube(low, n):
		if g.get_at(q.x, q.y, q.z) == id and g.rot[g.index(q.x, q.y, q.z)] == at:
			return true
		at += 1
	return false


## `list` with the rest of every piece it touches, each cell once. Single blocks, modules and air stay as given.
static func whole(g: VoxelGrid, list: Array[Vector3i]) -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	var seen := {}
	for c in list:
		if seen.has(c):
			continue
		if code_at(g, c) == 0:
			seen[c] = true
			out.append(c)
			continue
		for q in cells(g, c):
			seen[q] = true
			out.append(q)
	return out
