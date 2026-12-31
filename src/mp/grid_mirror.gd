class_name GridMirror
extends RefCounted
## Stage-1 multiplayer spike 1.1: the client-side copy of one VoxelBody, kept only from EditBatches (EditJournal).
## It holds what a client would hold: ids, orientation, paint and the 3-bit hit-point band per cell (as a
## representative hp in the grid's own `hp` array, so `extract`, `grown` and the split search work unchanged), the
## anchor and a hull estimate. Exact hp stays on the host (direction 4.4).

## Largest accepted gap between the hull estimate of the bands and the host's `hull_fraction()` (diff reports above).
const HULL_TOL := 0.05

var grid: VoxelGrid
var anchor := -1
## True for a Ship: `diff` also compares the hull estimate.
var is_ship := false
## Sum of the maximum hit points the hull fraction is measured against (the host's `initial_hp`).
var ref_hp := 0.0
## Split bindings of the last `apply`, parallel to the parts it returned: {"ordinal", "child": GridMirror or null}.
var split_log: Array[Dictionary] = []
## Largest |hull estimate - hull_fraction()| seen by `diff`.
var hull_err_max := 0.0
## Problems `apply` found in the batch itself (a grow whose shift is not what this mirror computes).
var errors: Array[String] = []


## The hit-point band of a stored hp, with the exact expression of `VoxelBody` damage.
static func band_of(hp: float, id: int) -> int:
	var max_hp: float = Blocks.HP[id]
	return clampi(int(floorf(4.0 * hp / max_hp)), 0, 4)


## The hp a mirror stores for `band` (band 4 = full; else the middle of the band, so `band_of` reads it back).
static func rep_hp(id: int, band: int) -> float:
	var max_hp: float = Blocks.HP[id]
	if band >= 4:
		return max_hp
	return (float(band) + 0.5) * max_hp * 0.25


static func from_body(b: VoxelBody) -> GridMirror:
	var m := GridMirror.new()
	m.grid = b.grid.copy()
	m.anchor = b.anchor
	var cells := m.grid.cells
	var hp := m.grid.hp
	var real := b.grid.hp
	for i in cells.size():
		var id := cells[i]
		if id != 0:
			hp[i] = rep_hp(id, band_of(real[i], id))
	m.grid.hp = hp
	var ship := b as Ship
	if ship != null:
		m.is_ship = true
		m.ref_hp = ship.initial_hp
	if m.ref_hp <= 0.0:
		m.ref_hp = m.hp_sum()
	return m


static func from_grid(g: VoxelGrid) -> GridMirror:
	var m := GridMirror.new()
	m.grid = g
	return m


func hp_sum() -> float:
	var s := 0.0
	var cells := grid.cells
	var hp := grid.hp
	for i in cells.size():
		if cells[i] != 0:
			s += hp[i]
	return s


## Applies one EditBatch and returns the split parts it derived (padded indices of the parent grid, in the order of
## the host's search); `split_log` says which of them became a mirror of their own (3 cells or more).
func apply(batch: Dictionary) -> Array[PackedInt32Array]:
	split_log.clear()
	var parts_out: Array[PackedInt32Array] = []
	for e: Dictionary in (batch["ticks"] as Array):
		if e.has("grow"):
			_grow(e["grow"] as Array)
		var edited := false
		if e.has("placed"):
			var l := e["placed"] as PackedInt32Array
			for k in range(0, l.size(), 4):
				var i := l[k]
				var id := l[k + 1]
				grid.set_index(i, id)
				grid.hp[i] = Blocks.HP[id]
				grid.rot[i] = l[k + 2]
				grid.paint[i] = l[k + 3]
			edited = true
		if e.has("painted"):
			var l := e["painted"] as PackedInt32Array
			for k in range(0, l.size(), 2):
				grid.paint[l[k]] = l[k + 1]
			edited = true
		if e.has("items"):
			for pair: Array in e["items"] as Array:
				var c := grid.coords(pair[0] as int)
				if (pair[1] as String) == "":
					grid.items.erase(c)
				else:
					grid.items[c] = pair[1]
		if e.has("hp_band"):
			var l := e["hp_band"] as PackedInt32Array
			for k in range(0, l.size(), 2):
				var i := l[k]
				var id := grid.cells[i]
				if id != 0:
					grid.hp[i] = rep_hp(id, l[k + 1])
		if e.has("anchor"):
			anchor = e["anchor"] as int
		if e.has("erased"):
			for i in (e["erased"] as PackedInt32Array):
				grid.set_index(i, 0)
				grid.hp[i] = 0.0
			edited = true
		if e.has("removed"):
			var removed := e["removed"] as PackedInt32Array
			var kept := {}
			for i in (e.get("kept", PackedInt32Array()) as PackedInt32Array):
				kept[i] = true
			for i in removed:
				if not kept.has(i):
					grid.set_index(i, 0)
					grid.hp[i] = 0.0
			var a := anchor if (anchor >= 0 and grid.cells[anchor] != 0) else -1
			var parts := grid.find_detached(removed, a)
			for ordinal in parts.size():
				var part := parts[ordinal]
				var ex := grid.extract(part)
				var pg := ex["grid"] as VoxelGrid
				var child: GridMirror = null
				if pg.count >= 3:
					child = GridMirror.from_grid(pg)
				split_log.append({"ordinal": ordinal, "child": child})
				parts_out.append(part)
	if is_ship:
		ref_hp = batch.get("ref_hp", ref_hp) as float
	return parts_out


## The same growth as `VoxelBody.ensure_bounds` (the box `mn`..`mx` asked for, in old inner coordinates).
func _grow(op: Array) -> void:
	var mn := op[0] as Vector3i
	var mx := op[1] as Vector3i
	var shift := Vector3i.ZERO
	var size := Vector3i(grid.sx, grid.sy, grid.sz)
	for a in 3:
		if mn[a] < 0:
			shift[a] = maxi(VoxelBody.GROW_MARGIN, -mn[a])
			size[a] += shift[a]
		if mx[a] + shift[a] >= size[a]:
			size[a] = maxi(size[a] + VoxelBody.GROW_MARGIN, mx[a] + shift[a] + VoxelBody.GROW_MARGIN)
	if shift != (op[2] as Vector3i):
		errors.append("grow shift %s, host %s" % [shift, op[2]])
	var g := grid.grown(shift, size)
	if anchor >= 0:
		var ac := grid.coords(anchor) + shift
		anchor = g.index(ac.x, ac.y, ac.z)
	grid = g


## "" when ids, orientation, paint, bands, anchor (and the hull estimate of a ship) all match `b`; else what differs.
## Cells that `b` destroyed but has not flushed yet (`_removed`) are still in the mirror by design and are skipped.
## `full` false: only the cheap checks (size, anchor, id/rot/paint arrays), no per-cell band walk.
func diff(b: VoxelBody, full := true) -> String:
	var g := b.grid
	if g == null:
		return "body has no grid"
	if g.sx != grid.sx or g.sy != grid.sy or g.sz != grid.sz:
		return "size %s vs %s" % [Vector3i(grid.sx, grid.sy, grid.sz), Vector3i(g.sx, g.sy, g.sz)]
	if b.anchor != anchor:
		return "anchor %d vs %d" % [anchor, b.anchor]
	var pending := b._removed
	var mc := grid.cells
	var mr := grid.rot
	var mp := grid.paint
	if not pending.is_empty():
		mc = mc.duplicate()
		mr = mr.duplicate()
		mp = mp.duplicate()
		for i in pending:
			mc[i] = 0
			mr[i] = 0
			mp[i] = 0
	if mc != g.cells:
		return "cells differ (%s)" % _first_diff(mc, g.cells)
	if mr != g.rot:
		return "rot differs (%s)" % _first_diff(mr, g.rot)
	if mp != g.paint:
		return "paint differs (%s)" % _first_diff(mp, g.paint)
	var mi := grid.items
	if not pending.is_empty():
		mi = mi.duplicate()
		for i in pending:
			mi.erase(grid.coords(i))
	if mi != g.items:
		return "items differ (%s vs %s)" % [mi, g.items]
	if not full:
		return ""
	var bad := 0
	var first := ""
	var hp_sum_m := 0.0
	var cells := g.cells
	var real_hp := g.hp
	var mh := grid.hp
	for i in cells.size():
		var id := cells[i]
		if id == 0:
			continue
		hp_sum_m += mh[i]
		if band_of(real_hp[i], id) != band_of(mh[i], id):
			bad += 1
			if first == "":
				first = "cell %d id %d band %d vs %d" % [i, id, band_of(mh[i], id), band_of(real_hp[i], id)]
	if bad > 0:
		return "%d bands differ, first: %s" % [bad, first]
	if is_ship and ref_hp > 0.0:
		var est := clampf(hp_sum_m / ref_hp, 0.0, 1.0)
		var err := absf(est - (b as Ship).hull_fraction())
		hull_err_max = maxf(hull_err_max, err)
		if err > HULL_TOL:
			return "hull estimate %.3f vs %.3f" % [est, (b as Ship).hull_fraction()]
	return ""


static func _first_diff(a: PackedByteArray, b: PackedByteArray) -> String:
	if a.size() != b.size():
		return "size %d vs %d" % [a.size(), b.size()]
	var n := 0
	var first := -1
	for i in a.size():
		if a[i] != b[i]:
			n += 1
			if first < 0:
				first = i
	return "%d cells, first at %d: %d vs %d" % [n, first, a[first], b[first]] if first >= 0 else "equal"
