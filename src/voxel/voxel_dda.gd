class_name VoxelDDA
## Amanatides-Woo grid traversal (docs/plan-combat-2.md, decision 5): the cells a ray passes, in order.


## Padded grid indices of the cells a ray crosses, nearest first. `from_cell` is in grid cell units (cell
## (x, y, z) spans x..x+1, ...), `dir` need not be normalised. A start outside the grid is clipped to where
## the ray enters. `solid_only`: air cells and prop cells (no collision) are skipped and `max_cells` counts the
## cells returned; otherwise every cell inside the grid counts. Cells touched only along an edge or corner of
## zero length may or may not be listed; the order of exact ties is x, then y, then z.
static func walk(g: VoxelGrid, from_cell: Vector3, dir: Vector3, max_cells: int, solid_only := true) -> PackedInt32Array:
	var out := PackedInt32Array()
	var len2 := dir.length_squared()
	if max_cells <= 0 or len2 < 1e-18 or g == null:
		return out
	var d := dir / sqrt(len2)
	var size := Vector3(g.sx, g.sy, g.sz)
	var p := from_cell
	# Clip the start into the grid box (slab test).
	var t0 := 0.0
	var t1 := INF
	for a in 3:
		if absf(d[a]) < 1e-12:
			if p[a] < 0.0 or p[a] >= size[a]:
				return out
		else:
			var ta := (0.0 - p[a]) / d[a]
			var tb := (size[a] - p[a]) / d[a]
			t0 = maxf(t0, minf(ta, tb))
			t1 = minf(t1, maxf(ta, tb))
	if t0 > t1:
		return out
	p += d * t0
	var cx := clampi(floori(p.x), 0, g.sx - 1)
	var cy := clampi(floori(p.y), 0, g.sy - 1)
	var cz := clampi(floori(p.z), 0, g.sz - 1)
	var step := Vector3i(1 if d.x > 0.0 else -1, 1 if d.y > 0.0 else -1, 1 if d.z > 0.0 else -1)
	var tmax := Vector3(INF, INF, INF)
	var tdelta := Vector3(INF, INF, INF)
	var cell := Vector3i(cx, cy, cz)
	for a in 3:
		if absf(d[a]) >= 1e-12:
			var edge := float(cell[a] + (1 if step[a] > 0 else 0))
			tmax[a] = (edge - p[a]) / d[a]
			tdelta[a] = absf(1.0 / d[a])
	var cells := g.cells
	var counted := 0
	var steps_left := g.sx + g.sy + g.sz + 3
	while steps_left > 0:
		steps_left -= 1
		var i := g.index(cell.x, cell.y, cell.z)
		var id := cells[i]
		if solid_only:
			if id != 0 and Blocks.SHAPE[id] != Blocks.SHAPE_PROP:
				out.append(i)
				if out.size() >= max_cells:
					return out
		else:
			out.append(i)
			counted += 1
			if counted >= max_cells:
				return out
		# Advance along the axis whose boundary comes first.
		var axis := 0
		if tmax.y < tmax.x:
			axis = 1
		if tmax.z < tmax[axis]:
			axis = 2
		if tmax[axis] == INF:
			break
		cell[axis] += step[axis]
		tmax[axis] += tdelta[axis]
		if cell.x < 0 or cell.y < 0 or cell.z < 0 or cell.x >= g.sx or cell.y >= g.sy or cell.z >= g.sz:
			break
	return out
