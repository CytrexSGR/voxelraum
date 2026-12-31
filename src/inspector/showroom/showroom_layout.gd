class_name ShowroomLayout
extends RefCounted
## Where the items of a lineup stand (pure maths, no nodes). An item is {"size": Vector3 (metres x, y, z), "length": float}
## (`length` is the sort key; default size.z). Items stand side by side along +X from x = 0, sorted by length, bottoms on
## y = 0, nose to -Z (the ships' own forward), all centred on z = 0. The footprint of an item along X is the diagonal of
## its x/z box, so a turntable never makes neighbours touch. Gap = 0.3 x the larger of the two footprints, at least 4 m.

const GAP_FACTOR := 0.3
const GAP_MIN := 4.0
const GRID_COLUMNS := 6


static func footprint(item: Dictionary) -> float:
	var s := item.get("size", Vector3.ONE) as Vector3
	return Vector2(s.x, s.z).length()


static func length_of(item: Dictionary) -> float:
	return item.get("length", (item.get("size", Vector3.ONE) as Vector3).z) as float


static func gap_between(a: Dictionary, b: Dictionary) -> float:
	return maxf(GAP_FACTOR * maxf(footprint(a), footprint(b)), GAP_MIN)


## Indices of `items` sorted by length, then by index (stable).
static func order(items: Array[Dictionary]) -> Array[int]:
	var idx: Array[int] = []
	for i in items.size():
		idx.append(i)
	idx.sort_custom(func(a: int, b: int) -> bool:
		var la := length_of(items[a])
		var lb := length_of(items[b])
		return la < lb if la != lb else a < b)
	return idx


## One row. Returns {"slots": Array[Dictionary] (in the order of `items`: {"index", "x0", "x1", "centre": Vector3,
## "transform": Transform3D}), "width": float, "depth": float (largest footprint)}.
static func lineup(items: Array[Dictionary]) -> Dictionary:
	var slots: Array[Dictionary] = []
	slots.resize(items.size())
	var x := 0.0
	var prev := -1
	var depth := 0.0
	for i in order(items):
		var it := items[i]
		var w := footprint(it)
		if prev >= 0:
			x += gap_between(items[prev], it)
		slots[i] = _slot(i, it, x, x + w, 0.0)
		depth = maxf(depth, w)
		x += w
		prev = i
	return {"slots": slots, "width": x, "depth": depth}


## Rows of `columns` items (sorted by length, row after row, rows behind each other along -Z).
static func grid(items: Array[Dictionary], columns := GRID_COLUMNS) -> Dictionary:
	var slots: Array[Dictionary] = []
	slots.resize(items.size())
	var ord := order(items)
	var cols := maxi(columns, 1)
	var width := 0.0
	var z := 0.0
	var row_depth := 0.0
	var row_start := 0
	while row_start < ord.size():
		var x := 0.0
		var prev := -1
		row_depth = 0.0
		var end := mini(row_start + cols, ord.size())
		for k in range(row_start, end):
			var it := items[ord[k]]
			var w := footprint(it)
			if prev >= 0:
				x += gap_between(items[prev], it)
			slots[ord[k]] = _slot(ord[k], it, x, x + w, z)
			row_depth = maxf(row_depth, w)
			x += w
			prev = ord[k]
		width = maxf(width, x)
		z -= row_depth * 1.3 + GAP_MIN
		row_start = end
	return {"slots": slots, "width": width, "depth": absf(z)}


static func _slot(index: int, item: Dictionary, x0: float, x1: float, z: float) -> Dictionary:
	var s := item.get("size", Vector3.ONE) as Vector3
	var c := Vector3((x0 + x1) * 0.5, s.y * 0.5, z)
	return {"index": index, "x0": x0, "x1": x1, "centre": c, "transform": Transform3D(Basis.IDENTITY, c)}


## Total width = sum of footprints + gaps (what `lineup` returns as "width"); for the test.
static func expected_width(items: Array[Dictionary]) -> float:
	var w := 0.0
	var prev := -1
	for i in order(items):
		if prev >= 0:
			w += gap_between(items[prev], items[i])
		w += footprint(items[i])
		prev = i
	return w
