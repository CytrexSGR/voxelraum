class_name VoxelGrid
extends RefCounted
## Dense voxel grid with a one-cell air border, so neighbour lookups never need bounds checks.
## Public coordinates are inner coordinates (0..s-1); `index()` maps them into the padded arrays.

var sx: int
var sy: int
var sz: int
var px: int
var py: int
var pz: int
var pxy: int
var cells: PackedByteArray
var hp: PackedFloat32Array
## Per-voxel brightness variation (128 = neutral), survives splitting.
var shade: PackedByteArray
## Per padded cell: the orientation 0..23 of an anchor or prop (Modules), the place 0..72 of a plain block in its large piece
## (Pieces), else 0.
var rot: PackedByteArray
## Paint colour index 0..15 per padded cell (0 = unpainted). See Blocks.PAINT.
var paint: PackedByteArray
## Items on parts: anchor cell (inner coordinates) -> type id (`Items`). Sparse, empty for a grid without items. It goes
## wherever `rot` and `paint` go (not into clips and blueprints); an entry goes with its cell. A path that forgets it
## makes a part grey, it can never make a second item.
var items: Dictionary = {}
var count := 0
var nb: PackedInt32Array

# Mass sums in voxel units (density * voxel-centre coordinates). VoxelBody scales them.
var m := 0.0
var mx := 0.0
var my := 0.0
var mz := 0.0
var mxx := 0.0
var myy := 0.0
var mzz := 0.0

var _label: PackedInt32Array
var _label_base := 1


func _init(x: int, y: int, z: int) -> void:
	sx = x
	sy = y
	sz = z
	px = x + 2
	py = y + 2
	pz = z + 2
	pxy = px * py
	cells.resize(pxy * pz)
	hp.resize(pxy * pz)
	shade.resize(pxy * pz)
	shade.fill(128)
	rot.resize(pxy * pz)
	paint.resize(pxy * pz)
	nb = PackedInt32Array([1, -1, px, -px, pxy, -pxy])


func index(x: int, y: int, z: int) -> int:
	return (x + 1) + px * (y + 1) + pxy * (z + 1)


@warning_ignore("integer_division")
func coords(i: int) -> Vector3i:
	return Vector3i(i % px - 1, (i / px) % py - 1, i / pxy - 1)


func inside(x: int, y: int, z: int) -> bool:
	return x >= 0 and y >= 0 and z >= 0 and x < sx and y < sy and z < sz


func get_at(x: int, y: int, z: int) -> int:
	if not inside(x, y, z):
		return 0
	return cells[index(x, y, z)]


func set_at(x: int, y: int, z: int, id: int, shade_value: int = 128, rot_value: int = 0, paint_value: int = 0) -> void:
	if not inside(x, y, z):
		return
	var i := index(x, y, z)
	set_index(i, id)
	shade[i] = shade_value
	if id != 0:
		rot[i] = rot_value
		paint[i] = paint_value


func set_index(i: int, id: int) -> void:
	var old := cells[i]
	if old == id:
		return
	if not items.is_empty():
		items.erase(coords(i))
	if id == 0:
		rot[i] = 0
		paint[i] = 0
	if old != 0:
		_account(i, old, -1.0)
		count -= 1
	cells[i] = id
	if id != 0:
		_account(i, id, 1.0)
		count += 1
		hp[i] = Blocks.HP[id]


@warning_ignore("integer_division")
func _account(i: int, id: int, sgn: float) -> void:
	var w := Blocks.MASS[id] * sgn
	var x := float(i % px) - 0.5
	var y := float((i / px) % py) - 0.5
	var z := float(i / pxy) - 0.5
	m += w
	mx += w * x
	my += w * y
	mz += w * z
	mxx += w * x * x
	myy += w * y * y
	mzz += w * z * z


## Centre of mass in voxel coordinates.
func com() -> Vector3:
	if m <= 0.0:
		return Vector3(sx, sy, sz) * 0.5
	return Vector3(mx, my, mz) / m


## Diagonal inertia about the centre of mass, in voxel units (density * voxel^2).
func inertia_diag() -> Vector3:
	if m <= 0.0:
		return Vector3.ONE
	var c := com()
	var ixx := (myy + mzz) - m * (c.y * c.y + c.z * c.z) + m / 6.0
	var iyy := (mxx + mzz) - m * (c.x * c.x + c.z * c.z) + m / 6.0
	var izz := (mxx + myy) - m * (c.x * c.x + c.y * c.y) + m / 6.0
	return Vector3(maxf(ixx, 0.01), maxf(iyy, 0.01), maxf(izz, 0.01))


func first_of(id: int) -> int:
	return cells.find(id)


func count_of(id: int) -> int:
	return cells.count(id)


## After cells were removed: which parts are no longer connected to the rest?
## Grows a search from every neighbour of the removed cells in turn. A search that runs dry
## has found a complete, separated part; the last search still running is the main body and
## is never fully walked. Cost follows the size of the small parts, not of the whole body.
## `anchor` (padded index or -1) names a cell that must stay with the main body (ship core).
func find_detached(removed: PackedInt32Array, anchor: int) -> Array[PackedInt32Array]:
	if NativeCore.enabled():
		var r: Variant = NativeCore.find_detached(self, removed, anchor)
		if r is Array:
			var native_out: Array[PackedInt32Array] = []
			native_out.assign(r as Array)
			return native_out
	return find_detached_gd(removed, anchor)


## GDScript reference and fallback of `find_detached`. Output order is part of the contract (the native one
## reproduces it exactly).
func find_detached_gd(removed: PackedInt32Array, anchor: int) -> Array[PackedInt32Array]:
	var out: Array[PackedInt32Array] = []
	if count == 0:
		return out
	if _label.size() != cells.size():
		_label.resize(cells.size())
		_label.fill(0)
		_label_base = 1
	elif _label_base > 1000000000:
		_label.fill(0)
		_label_base = 1
	var base := _label_base
	var seeds := PackedInt32Array()
	for r in removed:
		for o in nb:
			var j := r + o
			if cells[j] != 0 and _label[j] < base:
				_label[j] = base + seeds.size()
				seeds.append(j)
	var n := seeds.size()
	_label_base = base + n + 1
	if n <= 1:
		return out

	var parent := PackedInt32Array()
	parent.resize(n)
	var heads := PackedInt32Array()
	heads.resize(n)
	var state := PackedByteArray()  # 0 running, 1 ran dry (separated), 2 merged
	state.resize(n)
	var queues: Array[PackedInt32Array] = []
	var members: Array[PackedInt32Array] = []
	for g in n:
		parent[g] = g
		queues.append(PackedInt32Array([seeds[g]]))
		members.append(PackedInt32Array([seeds[g]]))

	var live := n
	while live > 1:
		for g in n:
			if live <= 1:
				break
			if state[g] != 0:
				continue
			var q := queues[g]
			var mem := members[g]
			var head := heads[g]
			var lab := base + g
			var steps := 0
			while head < q.size() and steps < 48:
				var i := q[head]
				head += 1
				steps += 1
				for o in nb:
					var j := i + o
					if cells[j] == 0:
						continue
					var lj := _label[j]
					if lj < base:
						_label[j] = lab
						q.append(j)
						mem.append(j)
					elif lj != lab:
						var other := lj - base
						while parent[other] != other:
							other = parent[other]
						if other != g:
							parent[other] = g
							var oq := queues[other]
							for k in range(heads[other], oq.size()):
								q.append(oq[k])
							mem.append_array(members[other])
							queues[other] = PackedInt32Array()
							members[other] = PackedInt32Array()
							if state[other] == 0:
								live -= 1
							state[other] = 2
			heads[g] = head
			queues[g] = q
			members[g] = mem
			if head >= q.size():
				state[g] = 1
				live -= 1

	var anchor_group := -1
	if anchor >= 0 and cells[anchor] != 0 and _label[anchor] >= base:
		var ag := _label[anchor] - base
		while parent[ag] != ag:
			ag = parent[ag]
		if state[ag] == 1:
			anchor_group = ag
	if anchor_group < 0:
		for g in n:
			if state[g] == 1:
				out.append(members[g])
		return out

	# Rare: the part holding the anchor is the small one. Keep it, split off everything else.
	var keep := _label_base
	_label_base += 1
	for i in members[anchor_group]:
		_label[i] = keep
	for start in cells.size():
		if cells[start] == 0 or _label[start] >= keep:
			continue
		var lab2 := _label_base
		_label_base += 1
		var comp := PackedInt32Array([start])
		_label[start] = lab2
		var h := 0
		while h < comp.size():
			var i2 := comp[h]
			h += 1
			for o in nb:
				var j2 := i2 + o
				if cells[j2] != 0 and _label[j2] < keep:
					_label[j2] = lab2
					comp.append(j2)
		out.append(comp)
	return out


## Moves the listed cells into a new, tightly fitting grid, their items with them. Returns {grid, min, max}.
func extract(indices: PackedInt32Array) -> Dictionary:
	var moved := {}  # cell here -> item of the cells that leave
	if not items.is_empty():
		for i in indices:
			var c := coords(i)
			if items.has(c):
				moved[c] = items[c]
				items.erase(c)
	var out := {}
	if NativeCore.enabled():
		var r: Variant = NativeCore.extract(self, indices)
		if r is Dictionary:
			out = r as Dictionary
	if out.is_empty():
		out = extract_gd(indices)
	for c: Vector3i in moved:
		(out["grid"] as VoxelGrid).items[c - (out["min"] as Vector3i)] = moved[c]
	return out


## GDScript reference and fallback of `extract`; the native one reproduces its loop order and mass sums exactly.
func extract_gd(indices: PackedInt32Array) -> Dictionary:
	var mn := Vector3i(1 << 20, 1 << 20, 1 << 20)
	var mxv := Vector3i(-1, -1, -1)
	for i in indices:
		var c := coords(i)
		mn = mn.min(c)
		mxv = mxv.max(c)
	var size := mxv - mn + Vector3i.ONE
	var g := VoxelGrid.new(size.x, size.y, size.z)
	for i in indices:
		var c := coords(i) - mn
		var j := g.index(c.x, c.y, c.z)
		var id := cells[i]
		g.cells[j] = id
		g.hp[j] = hp[i]
		g.shade[j] = shade[i]
		g.rot[j] = rot[i]
		g.paint[j] = paint[i]
		g._account(j, id, 1.0)
		g.count += 1
		_account(i, id, -1.0)
		cells[i] = 0
		rot[i] = 0
		paint[i] = 0
		count -= 1
	return {"grid": g, "min": mn, "max": mxv}


## An exact copy (arrays are copy-on-write: no per-cell work, unlike `grown`).
func copy() -> VoxelGrid:
	var g := VoxelGrid.new(0, 0, 0)
	g.sx = sx
	g.sy = sy
	g.sz = sz
	g.px = px
	g.py = py
	g.pz = pz
	g.pxy = pxy
	g.nb = nb.duplicate()
	g.cells = cells.duplicate()
	g.hp = hp.duplicate()
	g.shade = shade.duplicate()
	g.rot = rot.duplicate()
	g.paint = paint.duplicate()
	g.items = items.duplicate()
	g.count = count
	g.m = m
	g.mx = mx
	g.my = my
	g.mz = mz
	g.mxx = mxx
	g.myy = myy
	g.mzz = mzz
	return g


## Copy in a larger grid of `new_size`; every cell moves by `shift` (inner coordinates).
## Keeps ids, hit points, shade, rot and paint. Mass sums are rebuilt for the new coordinates.
func grown(shift: Vector3i, new_size: Vector3i) -> VoxelGrid:
	var g := VoxelGrid.new(new_size.x, new_size.y, new_size.z)
	for z in sz:
		for y in sy:
			var i := index(0, y, z)
			var j := g.index(shift.x, y + shift.y, z + shift.z)
			for x in sx:
				var id := cells[i + x]
				if id != 0:
					g.set_index(j + x, id)
					g.hp[j + x] = hp[i + x]
					g.shade[j + x] = shade[i + x]
					g.rot[j + x] = rot[i + x]
					g.paint[j + x] = paint[i + x]
	for c: Vector3i in items:
		g.items[c + shift] = items[c]
	return g
