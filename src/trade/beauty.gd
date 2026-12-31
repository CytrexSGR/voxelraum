class_name Beauty
## Lumen beauty score of a grid, 0-100 (docs/plan-world-1.md, P4). Pure. Five parts, each capped:
## lit share 30, painted share 25, distinct paint colours 20 (3 each), props per 1000 cells 15, symmetry 10.
## Symmetry looks only at the decorated cells (lit, painted, props, ...): a plain hull has nothing to mirror
## and scores 0 there.

const LIT_FULL_SHARE := 0.04       # share of lit cells that earns the full 30
const PAINT_FULL_SHARE := 0.40     # share of painted cells that earns the full 25
const PROPS_FULL_PER_1000 := 10.0
const SYM_SAMPLE := 6000           # decorated cells compared per plane at most
const _PLAIN: Array[int] = [Blocks.HULL, Blocks.S_HULL, Blocks.ARMOR, Blocks.PLATE, Blocks.P_HULL, Blocks.P_ARMOR,
	Blocks.P_ACCENT, Blocks.ACCENT, Blocks.GLASS, Blocks.CORE]


static func is_lit(id: int) -> bool:
	return id == Blocks.LIGHT or id == Blocks.NEON


static func score(g: VoxelGrid) -> int:
	if g == null or g.count <= 0:
		return 0
	var cells := g.cells
	var paint := g.paint
	var lit := 0
	var painted := 0
	var props := 0
	var colours := PackedByteArray()
	colours.resize(16)
	var deco: Array[int] = []
	for i in cells.size():
		var id := cells[i]
		if id == 0:
			continue
		var p := paint[i]
		var d := false
		if is_lit(id):
			lit += 1
			d = true
		if p > 0:
			painted += 1
			colours[p & 15] = 1
			d = true
		if Blocks.SHAPE[id] == Blocks.SHAPE_PROP:
			props += 1
			d = true
		if not d and not _PLAIN.has(id):
			d = true
		if d:
			deco.append(i)
	var n := float(g.count)
	var pts := 0.0
	pts += 30.0 * minf(float(lit) / n / LIT_FULL_SHARE, 1.0)
	pts += 25.0 * minf(float(painted) / n / PAINT_FULL_SHARE, 1.0)
	pts += minf(3.0 * float(colours.count(1)), 20.0)
	pts += 15.0 * minf(float(props) / n * 1000.0 / PROPS_FULL_PER_1000, 1.0)
	pts += 10.0 * _symmetry(g, deco)
	return clampi(roundi(pts), 0, 100)


## Share (0..1) of decorated cells whose mirror image about the best x plane is the same block, over planes
## through the middle of the decorated extent and the two half-cell steps next to it.
static func _symmetry(g: VoxelGrid, deco: Array[int]) -> float:
	if deco.is_empty():
		return 0.0
	var mn := 1 << 20
	var mx := -(1 << 20)
	for i in deco:
		var x := (i % g.px) - 1
		mn = mini(mn, x)
		mx = maxi(mx, x)
	@warning_ignore("integer_division")
	var step := maxi(deco.size() / SYM_SAMPLE, 1)
	var best := 0.0
	# Plane sum s = x + mirror x; centre of the extent is mn + mx, try s - 1 .. s + 1.
	for s: int in [mn + mx - 1, mn + mx, mn + mx + 1]:
		var hit := 0
		var tot := 0
		var k := 0
		while k < deco.size():
			var i := deco[k]
			var x := (i % g.px) - 1
			var mx_x: int = s - x
			tot += 1
			if mx_x >= 0 and mx_x < g.sx:
				var j := i + (mx_x - x)
				if g.cells[j] == g.cells[i]:
					hit += 1
			k += step
		best = maxf(best, float(hit) / float(maxi(tot, 1)))
	return best
