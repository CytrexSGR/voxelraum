class_name HullIndex
## Where the cells of a grid are, in blocks of `BLOCK`³ with tight bounds, the blocks listed per cube of `CUBE`³ cells:
## "is a cell within this reach" and "from where on is this ray clear" without walking the grid cell by cell
## (`Main.hull_near`, docking). Pure to build, so a composer makes it on its worker and hands it over as grid meta.

const BLOCK := 4
const CUBE := 16
const META := "hull_index"

## Six per block: lowest and highest occupied cell.
var _blocks := PackedInt32Array()
## Six per cube, and the numbers of its blocks.
var _cubes := PackedInt32Array()
var _members: Array[PackedInt32Array] = []
## `VoxelGrid.count` at the build, and the grid and `VoxelBody.shape_rev` it was taken for.
var count := 0
var grid_id := 0
var rev := 0


## The index of `body` as its shape is now.
static func of(body: VoxelBody) -> HullIndex:
	var idx: HullIndex = body.get_meta(META) if body.has_meta(META) else null
	if idx == null and body.grid.has_meta(META):
		# made along with the grid, good while nothing was added or lost since
		idx = body.grid.get_meta(META)
		body.grid.remove_meta(META)
		idx.rev = body.shape_rev
		if idx.count != body.grid.count:
			idx = null
	if idx == null or idx.rev != body.shape_rev or idx.grid_id != body.grid.get_instance_id():
		idx = build(body.grid)
		idx.rev = body.shape_rev
	body.set_meta(META, idx)
	return idx


static func build(g: VoxelGrid) -> HullIndex:
	var idx := HullIndex.new()
	idx.count = g.count
	idx.grid_id = g.get_instance_id()
	var cells := g.cells
	var nx := (g.sx + BLOCK - 1) / BLOCK
	var ny := (g.sy + BLOCK - 1) / BLOCK
	var at := {}
	var blocks := idx._blocks
	for z in g.sz:
		for y in g.sy:
			var start := g.index(0, y, z)
			# most rows of a station are empty
			if cells.slice(start, start + g.sx).count(0) == g.sx:
				continue
			for x0 in range(0, g.sx, BLOCK):
				# the row runs on in the padded array, so the four bytes are always there to read
				if cells.decode_u32(start + x0) == 0:
					continue
				var key := x0 / BLOCK + nx * (y / BLOCK + ny * (z / BLOCK))
				for x in range(x0, mini(x0 + BLOCK, g.sx)):
					if cells[start + x] == 0:
						continue
					var b: int = at.get(key, -1)
					if b < 0:
						b = blocks.size()
						at[key] = b
						blocks.append_array(PackedInt32Array([x, y, z, x, y, z]))
					else:
						blocks[b] = mini(blocks[b], x)
						blocks[b + 1] = mini(blocks[b + 1], y)
						blocks[b + 3] = maxi(blocks[b + 3], x)
						blocks[b + 4] = maxi(blocks[b + 4], y)
						blocks[b + 5] = z
	idx._blocks = blocks
	idx._group()
	return idx


func _group() -> void:
	var at := {}
	for b in range(0, _blocks.size(), 6):
		var key := Vector3i(_blocks[b] / CUBE, _blocks[b + 1] / CUBE, _blocks[b + 2] / CUBE)
		var c: int = at.get(key, -1)
		if c < 0:
			c = _members.size()
			at[key] = c
			_members.append(PackedInt32Array())
			_cubes.append_array(_blocks.slice(b, b + 6))
		else:
			for k in 3:
				_cubes[c * 6 + k] = mini(_cubes[c * 6 + k], _blocks[b + k])
				_cubes[c * 6 + 3 + k] = maxi(_cubes[c * 6 + 3 + k], _blocks[b + 3 + k])
		_members[c].append(b)


## True while a cell of `g` (the grid this was built from) lies within `sqrt(r2)` cells of the cell `c`, measured from
## cell to cell in whole steps.
func near(g: VoxelGrid, c: Vector3i, r2: float) -> bool:
	var cells := g.cells
	for n in _members.size():
		var q := n * 6
		var dx := maxi(maxi(_cubes[q] - c.x, c.x - _cubes[q + 3]), 0)
		var dy := maxi(maxi(_cubes[q + 1] - c.y, c.y - _cubes[q + 4]), 0)
		var dz := maxi(maxi(_cubes[q + 2] - c.z, c.z - _cubes[q + 5]), 0)
		if dx * dx + dy * dy + dz * dz > r2:
			continue
		for b in _members[n]:
			var x0 := _blocks[b]
			var y0 := _blocks[b + 1]
			var z0 := _blocks[b + 2]
			var x1 := _blocks[b + 3]
			var y1 := _blocks[b + 4]
			var z1 := _blocks[b + 5]
			dx = maxi(maxi(x0 - c.x, c.x - x1), 0)
			dy = maxi(maxi(y0 - c.y, c.y - y1), 0)
			dz = maxi(maxi(z0 - c.z, c.z - z1), 0)
			if dx * dx + dy * dy + dz * dz > r2:
				continue
			var fx := maxi(c.x - x0, x1 - c.x)
			var fy := maxi(c.y - y0, y1 - c.y)
			var fz := maxi(c.z - z0, z1 - c.z)
			# the whole box is in reach, and a tight box holds a cell
			if fx * fx + fy * fy + fz * fz <= r2:
				return true
			for z in range(z0, z1 + 1):
				for y in range(y0, y1 + 1):
					for x in range(x0, x1 + 1):
						var e := Vector3i(x - c.x, y - c.y, z - c.z)
						if e.length_squared() <= r2 and cells[g.index(x, y, z)] != 0:
							return true
	return false


## The farthest distance along the ray from `o` in direction `d` (cell units, cell centres at whole numbers, `d` of
## length 1) at which a cell may still be within `reach`; 0 when none is. Beyond it the ray is clear for good.
func last_touch(o: Vector3, d: Vector3, reach: float) -> float:
	var best := 0.0
	for n in _members.size():
		if _upper(_cubes, n * 6, o, d, reach) <= best:
			continue
		for b in _members[n]:
			best = maxf(best, _upper(_blocks, b, o, d, reach))
	return best


## Where the ray leaves the sphere around box `q` of `boxes` grown by `reach`, -1 when it never enters it.
static func _upper(boxes: PackedInt32Array, q: int, o: Vector3, d: Vector3, reach: float) -> float:
	var lo := Vector3(boxes[q], boxes[q + 1], boxes[q + 2])
	var hi := Vector3(boxes[q + 3], boxes[q + 4], boxes[q + 5])
	var to := (lo + hi) * 0.5 - o
	var r := reach + (hi - lo).length() * 0.5
	var along := to.dot(d)
	var off2 := to.length_squared() - along * along
	if off2 > r * r:
		return -1.0
	return along + sqrt(r * r - off2)
