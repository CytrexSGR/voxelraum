class_name BeamCast
extends RefCounted
## Thick beams against the voxel grids of the world: a sphere of the beam's radius runs from `from` to `to` and the first
## solid cell it touches is the hit. The grid is the truth, so a beam meets what is there now, also while the colliders of
## a body are still being rebuilt. A body the sphere touches where it starts is passed over, all of it (a muzzle inside
## another ship's hull shoots past that ship), as is a body without collision layer 1 and one in `exclude`. Except a
## trimesh body (station, gate, rock) with the beam's centre in one of its cells: it has no inside to pass, it is hit at
## travel 0.
## The walk runs in `VoxelCore.cast_beams`, `cast_gd` is its twin (reference and fallback); several rays go in one call.

## Values per ray in the result of `cast_gd`: body index (-1: miss), padded cell index, t along the ray, point, normal.
const STRIDE := 9
## Values per body in `layout`: px, pxy, sx (0: no beam meets it), sy, sz, 1 when it stops a beam that starts inside.
const LAYOUT := 6

static var _registry: Dictionary = {}   # instance id -> VoxelBody inside a tree
static var _changes := 0   # counted up by `invalidate`
static var _seen := -1
static var _frame := -1
static var _world_id := 0
# The bodies of one world as the casts take them, rebuilt after a change and moved once per physics frame.
static var _bodies: Array = []   # untyped: a freed body never meets a typed variable
static var _cells: Array = []
static var _layout := PackedInt32Array()
static var _xforms: Array = []
static var _vs := PackedFloat32Array()
static var _offs := PackedVector3Array()
static var _local := PackedVector3Array()   # centre of the grid box, body space
static var _centres := PackedVector3Array()
static var _radii := PackedFloat32Array()
static var _ids := PackedInt64Array()


static func add(b: VoxelBody) -> void:
	_registry[b.get_instance_id()] = b
	_changes += 1


static func remove(b: VoxelBody) -> void:
	_registry.erase(b.get_instance_id())
	_changes += 1


## A body got another grid or other cell arrays, or a test moved one inside a physics frame.
static func invalidate() -> void:
	_changes += 1


## First contact of the beam as {position, normal, collider, cell}, or an empty dictionary on a miss. `cell` is the
## padded index in the collider's grid.
static func sweep(world: World3D, from: Vector3, to: Vector3, radius: float, exclude: Array[RID]) -> Dictionary:
	var ex := PackedInt64Array()
	for rid in exclude:
		ex.append(rid.get_id())
	var out := _cast(world, PackedVector3Array([from]), PackedVector3Array([to]), PackedFloat32Array([radius]), ex,
			PackedInt32Array([ex.size()]))
	return _hit(out, 0)


## `sweep` for several beams in one call: one result per ray, in order. `excludes` holds one Array[RID] per ray.
static func sweep_many(world: World3D, from: PackedVector3Array, to: PackedVector3Array, radius: PackedFloat32Array, excludes: Array) -> Array[Dictionary]:
	var ex := PackedInt64Array()
	var ex_end := PackedInt32Array()
	for list: Array[RID] in excludes:
		for rid in list:
			ex.append(rid.get_id())
		ex_end.append(ex.size())
	var out := _cast(world, from, to, radius, ex, ex_end)
	var hits: Array[Dictionary] = []
	for i in from.size():
		hits.append(_hit(out, i))
	return hits


static func _hit(out: PackedFloat64Array, ray: int) -> Dictionary:
	var at := ray * STRIDE
	var b := int(out[at])
	if b < 0:
		return {}
	return {"position": Vector3(out[at + 3], out[at + 4], out[at + 5]), "normal": Vector3(out[at + 6], out[at + 7], out[at + 8]),
			"collider": _bodies[b], "cell": int(out[at + 1])}


static func _cast(world: World3D, from: PackedVector3Array, to: PackedVector3Array, radius: PackedFloat32Array, ex: PackedInt64Array, ex_end: PackedInt32Array) -> PackedFloat64Array:
	_sync(world)
	if NativeCore.enabled():
		var out := NativeCore.cast_beams(_cells, _layout, _xforms, _vs, _offs, _centres, _radii, _ids, from, to, radius, ex, ex_end)
		if out.size() == from.size() * STRIDE:
			return out
	return cast_gd(_cells, _layout, _xforms, _vs, _offs, _centres, _radii, _ids, from, to, radius, ex, ex_end)


static func _sync(world: World3D) -> void:
	var frame := Engine.get_physics_frames()
	if _changes != _seen or world.get_instance_id() != _world_id:
		_seen = _changes
		_world_id = world.get_instance_id()
		_rebuild(world)
	elif frame != _frame:
		for i in _bodies.size():
			var b := _bodies[i] as VoxelBody
			var xf := b.global_transform
			_cells[i] = b.grid.cells
			_xforms[i] = xf
			_centres[i] = xf * _local[i]
			# Off layer 1 (a captured or vanished ship): no size, so no beam meets it.
			_layout[i * LAYOUT + 2] = b.grid.sx if b.collision_layer & 1 != 0 else 0
	_frame = frame


static func _rebuild(world: World3D) -> void:
	_bodies = []
	_cells = []
	_layout = PackedInt32Array()
	_xforms = []
	_vs = PackedFloat32Array()
	_offs = PackedVector3Array()
	_local = PackedVector3Array()
	_centres = PackedVector3Array()
	_radii = PackedFloat32Array()
	_ids = PackedInt64Array()
	for b: VoxelBody in _registry.values():
		var g := b.grid
		if g == null or b.get_world_3d() != world:
			continue
		var half := Vector3(g.sx, g.sy, g.sz) * 0.5 * b.voxel_size
		var xf := b.global_transform
		_bodies.append(b)
		_cells.append(g.cells)
		_layout.append_array(PackedInt32Array([g.px, g.pxy, g.sx if b.collision_layer & 1 != 0 else 0, g.sy, g.sz,
				1 if b.use_trimesh else 0]))
		_xforms.append(xf)
		_vs.append(b.voxel_size)
		_offs.append(b.origin_offset)
		_local.append(b.origin_offset + half)
		_centres.append(xf * (b.origin_offset + half))
		_radii.append(half.length())
		_ids.append(b.get_rid().get_id())


# --- the walk (twin of VoxelCore::cast_beams) -------------------------------------------------

## Per ray STRIDE values: index of the body hit (-1: miss), padded cell index, t along the ray, contact point, normal.
## Bodies are given as in `_rebuild`; `ex` holds the rids each ray passes through, ray `i` up to `ex_end[i]`.
static func cast_gd(cells: Array, layout: PackedInt32Array, xforms: Array, vs: PackedFloat32Array, offs: PackedVector3Array, centres: PackedVector3Array, radii: PackedFloat32Array, ids: PackedInt64Array, from: PackedVector3Array, to: PackedVector3Array, radius: PackedFloat32Array, ex: PackedInt64Array, ex_end: PackedInt32Array) -> PackedFloat64Array:
	var out := PackedFloat64Array()
	out.resize(from.size() * STRIDE)
	var solid := VoxelMesher.solid_table()
	for ray in from.size():
		var o := ray * STRIDE
		out[o] = -1.0
		var f := from[ray]
		var e := to[ray]
		var dx: float = float(e.x) - f.x
		var dy: float = float(e.y) - f.y
		var dz: float = float(e.z) - f.z
		var len2 := dx * dx + dy * dy + dz * dz
		if len2 < 1e-8:
			continue
		var length := sqrt(len2)
		var rad := maxf(radius[ray], 0.01)
		var ex0 := ex_end[ray - 1] if ray > 0 else 0
		# Bodies whose bounding sphere the beam passes, nearest first.
		var order: Array[int] = []
		var entry := PackedFloat64Array()
		for b in cells.size():
			var c := centres[b]
			var cx: float = float(c.x) - f.x
			var cy: float = float(c.y) - f.y
			var cz: float = float(c.z) - f.z
			var reach: float = radii[b] + rad
			var along := (cx * dx + cy * dy + cz * dz) / length
			var side2 := cx * cx + cy * cy + cz * cz - along * along
			if side2 > reach * reach:
				continue
			var half := sqrt(reach * reach - maxf(side2, 0.0))
			if along + half < 0.0 or along - half > length:
				continue
			if ex.slice(ex0, ex_end[ray]).has(ids[b]):
				continue
			var t_in := (along - half) / length
			var at := order.size()
			while at > 0 and entry[at - 1] > t_in:
				at -= 1
			order.insert(at, b)
			entry.insert(at, t_in)
		var best := 2.0
		for k in order.size():
			if entry[k] >= best:
				break
			var b := order[k]
			var sx := layout[b * LAYOUT + 2]
			var sy := layout[b * LAYOUT + 3]
			var sz := layout[b * LAYOUT + 4]
			if sx <= 0 or sy <= 0 or sz <= 0:
				continue
			var xf := xforms[b] as Transform3D
			var bx := xf.basis.x
			var by := xf.basis.y
			var bz := xf.basis.z
			var org := xf.origin
			var size := float(vs[b])
			var off := offs[b]
			# Into the grid's cell space: the body's basis is a rotation, its inverse the transpose.
			var rx: float = float(f.x) - org.x
			var ry: float = float(f.y) - org.y
			var rz: float = float(f.z) - org.z
			var a := PackedFloat64Array([
				(rx * bx.x + ry * bx.y + rz * bx.z - off.x) / size,
				(rx * by.x + ry * by.y + rz * by.z - off.y) / size,
				(rx * bz.x + ry * bz.y + rz * bz.z - off.z) / size])
			var d := PackedFloat64Array([
				(dx * bx.x + dy * bx.y + dz * bx.z) / size,
				(dx * by.x + dy * by.y + dz * by.z) / size,
				(dx * bz.x + dy * bz.y + dz * bz.z) / size])
			var r := rad / size
			var g := cells[b] as PackedByteArray
			var px := layout[b * LAYOUT]
			var pxy := layout[b * LAYOUT + 1]
			var dims := PackedInt32Array([sx, sy, sz])
			var cell := PackedInt32Array([0, 0, 0])
			var t := 0.0
			# A body the sphere touches where it starts is passed over, all of it (but see the class comment).
			if layout[b * LAYOUT + 5] == 0 or not _centre_inside_gd(g, px, pxy, dims, solid, a, cell):
				if _starts_inside_gd(g, px, pxy, dims, solid, a, r):
					continue
				t = _walk_gd(g, px, pxy, dims, solid, a, d, r, best, cell)
			if t >= best:
				continue
			best = t
			var q := PackedFloat64Array([0.0, 0.0, 0.0])
			var n := PackedFloat64Array([0.0, 0.0, 0.0])
			var nn := 0.0
			for i in 3:
				var p := a[i] + d[i] * best
				q[i] = minf(maxf(p, float(cell[i])), float(cell[i]) + 1.0)
				n[i] = p - q[i]
				nn += n[i] * n[i]
			if nn <= 0.0:
				var back := sqrt(d[0] * d[0] + d[1] * d[1] + d[2] * d[2])
				for i in 3:
					n[i] = -d[i] / back
				nn = 1.0
			var s := sqrt(nn)
			out[o] = float(b)
			out[o + 1] = float((cell[0] + 1) + px * (cell[1] + 1) + pxy * (cell[2] + 1))
			out[o + 2] = best
			var lx := float(off.x) + q[0] * size
			var ly := float(off.y) + q[1] * size
			var lz := float(off.z) + q[2] * size
			out[o + 3] = float(org.x) + bx.x * lx + by.x * ly + bz.x * lz
			out[o + 4] = float(org.y) + bx.y * lx + by.y * ly + bz.y * lz
			out[o + 5] = float(org.z) + bx.z * lx + by.z * ly + bz.z * lz
			out[o + 6] = (bx.x * n[0] + by.x * n[1] + bz.x * n[2]) / s
			out[o + 7] = (bx.y * n[0] + by.y * n[1] + bz.y * n[2]) / s
			out[o + 8] = (bx.z * n[0] + by.z * n[1] + bz.z * n[2]) / s
	return out


## True when `a` (cells) lies in a solid cell; that cell into `hit`.
static func _centre_inside_gd(g: PackedByteArray, px: int, pxy: int, dims: PackedInt32Array, solid: PackedByteArray, a: PackedFloat64Array, hit: PackedInt32Array) -> bool:
	var c := PackedInt32Array([0, 0, 0])
	for i in 3:
		c[i] = floori(a[i])
		if c[i] < 0 or c[i] >= dims[i]:
			return false
	if solid[g[(c[0] + 1) + px * (c[1] + 1) + pxy * (c[2] + 1)]] == 0:
		return false
	for i in 3:
		hit[i] = c[i]
	return true


## True when the sphere at `a` (cells) reaches into a solid cell.
static func _starts_inside_gd(g: PackedByteArray, px: int, pxy: int, dims: PackedInt32Array, solid: PackedByteArray, a: PackedFloat64Array, r: float) -> bool:
	var lo := PackedInt32Array([0, 0, 0])
	var hi := PackedInt32Array([0, 0, 0])
	for i in 3:
		lo[i] = maxi(floori(a[i] - r), 0)
		hi[i] = mini(floori(a[i] + r), dims[i] - 1)
		if lo[i] > hi[i]:
			return false
	for z in range(lo[2], hi[2] + 1):
		for y in range(lo[1], hi[1] + 1):
			for x in range(lo[0], hi[0] + 1):
				if solid[g[(x + 1) + px * (y + 1) + pxy * (z + 1)]] == 0:
					continue
				var cx := a[0] - minf(maxf(a[0], float(x)), float(x) + 1.0)
				var cy := a[1] - minf(maxf(a[1], float(y)), float(y) + 1.0)
				var cz := a[2] - minf(maxf(a[2], float(z)), float(z) + 1.0)
				if cx * cx + cy * cy + cz * cz < r * r:
					return true
	return false


## t of the first solid cell the sphere touches along a + d t before `best` (that cell into `hit`), else `best`. The cells
## are walked in layers across the axis the beam mostly runs along, each layer only where the beam is while it can touch it.
static func _walk_gd(g: PackedByteArray, px: int, pxy: int, dims: PackedInt32Array, solid: PackedByteArray, a: PackedFloat64Array, d: PackedFloat64Array, r: float, best: float, hit: PackedInt32Array) -> float:
	var c0 := 0.0
	var c1 := 1.0
	for i in 3:
		var lo := -r
		var hi := float(dims[i]) + r
		if d[i] == 0.0:
			if a[i] < lo or a[i] > hi:
				return best
			continue
		var t_lo := (lo - a[i]) / d[i]
		var t_hi := (hi - a[i]) / d[i]
		c0 = maxf(c0, minf(t_lo, t_hi))
		c1 = minf(c1, maxf(t_lo, t_hi))
	if c0 > c1:
		return best
	var m := 0
	if absf(d[1]) > absf(d[m]):
		m = 1
	if absf(d[2]) > absf(d[m]):
		m = 2
	var u := (m + 1) % 3
	var v := (m + 2) % 3
	var m0 := a[m] + d[m] * c0
	var m1 := a[m] + d[m] * c1
	var first := maxi(ceili(minf(m0, m1) - r) - 1, 0)
	var last := mini(floori(maxf(m0, m1) + r), dims[m] - 1)
	var step := 1 if d[m] >= 0.0 else -1
	var k := first if step > 0 else last
	var c := PackedInt32Array([0, 0, 0])
	for _n in last - first + 1:
		var layer := k
		k += step
		var s0 := (float(layer) - r - a[m]) / d[m]
		var s1 := (float(layer) + 1.0 + r - a[m]) / d[m]
		var ta := maxf(c0, minf(s0, s1))
		var tb := minf(c1, maxf(s0, s1))
		if ta >= best:
			break
		if ta > tb:
			continue
		var u0 := a[u] + d[u] * ta
		var u1 := a[u] + d[u] * tb
		var v0 := a[v] + d[v] * ta
		var v1 := a[v] + d[v] * tb
		var ua := maxi(ceili(minf(u0, u1) - r) - 1, 0)
		var ub := mini(floori(maxf(u0, u1) + r), dims[u] - 1)
		var va := maxi(ceili(minf(v0, v1) - r) - 1, 0)
		var vb := mini(floori(maxf(v0, v1) + r), dims[v] - 1)
		c[m] = layer
		for cv in range(va, vb + 1):
			c[v] = cv
			for cu in range(ua, ub + 1):
				c[u] = cu
				if solid[g[(c[0] + 1) + px * (c[1] + 1) + pxy * (c[2] + 1)]] == 0:
					continue
				var t := _sphere_cube_toi(a, d, c, r, best)
				if t < best:
					best = t
					hit[0] = c[0]
					hit[1] = c[1]
					hit[2] = c[2]
	return best


## Smallest t in [0,1] at which a sphere of radius `r` at a + d t touches the unit cube at `lo`, 2 when it does not before
## `limit`. The sphere is clear of the cube at t = 0. The squared distance of a moving point to a box is convex and
## quadratic between the crossings of the face planes, so the pieces are solved in order.
static func _sphere_cube_toi(a: PackedFloat64Array, d: PackedFloat64Array, lo: PackedInt32Array, r: float, limit: float) -> float:
	var bp := PackedFloat64Array([0.0])
	for i in 3:
		if d[i] == 0.0:
			continue
		for face in 2:
			var t := (float(lo[i] + face) - a[i]) / d[i]
			if t > 0.0 and t < 1.0:
				var at := bp.size()
				while bp[at - 1] > t:
					at -= 1
				bp.insert(at, t)
	bp.append(1.0)
	for k in bp.size() - 1:
		var t0 := bp[k]
		var t1 := bp[k + 1]
		if t0 >= limit:
			break
		var mid := (t0 + t1) * 0.5
		var qa := 0.0
		var qb := 0.0
		var qc := -r * r
		for i in 3:
			var p := a[i] + d[i] * mid
			var c := 0.0
			var e := 0.0
			if p < float(lo[i]):
				c = float(lo[i]) - a[i]
				e = -d[i]
			elif p > float(lo[i]) + 1.0:
				c = a[i] - (float(lo[i]) + 1.0)
				e = d[i]
			else:
				continue
			qa += e * e
			qb += c * e
			qc += c * c
		if qa == 0.0:
			if qc <= 0.0:
				return t0
			continue
		var disc := qb * qb - qa * qc
		if disc < 0.0:
			continue
		var t := (-qb - sqrt(disc)) / qa
		if t > t1:
			continue
		if t >= t0:
			return t
		if qa * t0 * t0 + 2.0 * qb * t0 + qc <= 0.0:
			return t0
	return 2.0
