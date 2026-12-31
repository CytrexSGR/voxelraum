class_name VoxelClip
extends RefCounted
## A box of cells (ids, orientations, paint) for copy, paste and blueprint files. Whole modules only:
## a module is kept when its anchor and every footprint cell lie in the box, else it is dropped.
## No faction: a pasted clip takes the target body's kit. docs/plan-build-2.md.

const VERSION := 1
const MAX_DIM := 96
## Blocks a clip never carries.
const _EXCLUDED: Array[int] = [Blocks.CORE, Blocks.ROCK, Blocks.IRON, Blocks.CRYSTAL]

var name := ""
## Voxel size (metres) of the body the clip was copied from; 0 = unknown (old blueprint files). A paste onto a
## body with another voxel size keeps the cells and says so.
var voxel_size := 0.0
## "ship" or "station", "" for a file that does not say (then 0.5 m blocks mean ship).
var kind := ""
var size := Vector3i.ZERO
## i = x + size.x * (y + size.y * z)
var ids := PackedByteArray()
var rots := PackedByteArray()
var paints := PackedByteArray()


func _index(c: Vector3i) -> int:
	return c.x + size.x * (c.y + size.y * c.z)


func _in_box(c: Vector3i) -> bool:
	return c.x >= 0 and c.y >= 0 and c.z >= 0 and c.x < size.x and c.y < size.y and c.z < size.z


static func _blank(sz: Vector3i) -> VoxelClip:
	var c := VoxelClip.new()
	c.size = sz
	var n := sz.x * sz.y * sz.z
	c.ids.resize(n)
	c.rots.resize(n)
	c.paints.resize(n)
	return c


## Copies the inclusive box [mn, mx] of `g`. Null when the box is empty or larger than MAX_DIM on an axis.
## Partial modules (anchor or any footprint cell missing or outside the box), orphan fillers, CORE, rock and
## ore are left out.
static func from_region(g: VoxelGrid, mn: Vector3i, mx: Vector3i) -> VoxelClip:
	var sz := mx - mn + Vector3i.ONE
	if sz.x <= 0 or sz.y <= 0 or sz.z <= 0 or sz.x > MAX_DIM or sz.y > MAX_DIM or sz.z > MAX_DIM:
		return null
	var clip := _blank(sz)
	var keep_module := {}  # index -> true: filler/member cells of complete modules
	var drop := {}         # index -> true: member cells of incomplete modules
	for z in range(mn.z, mx.z + 1):
		for y in range(mn.y, mx.y + 1):
			for x in range(mn.x, mx.x + 1):
				var id := g.get_at(x, y, z)
				if not Modules.is_anchor(id):
					continue
				var a := Vector3i(x, y, z)
				var offs := Modules.footprint(id, g.rot[g.index(x, y, z)])
				var fids := Modules.footprint_ids(id)
				var complete := true
				var members: Array[int] = []
				for k in offs.size():
					var c := a + offs[k]
					var inside := c.x >= mn.x and c.y >= mn.y and c.z >= mn.z and c.x <= mx.x and c.y <= mx.y and c.z <= mx.z
					if not inside or g.get_at(c.x, c.y, c.z) != fids[k]:
						complete = false
						if not inside:
							continue
					members.append(clip._index(c - mn))
				for mi in members:
					if complete:
						keep_module[mi] = true
					else:
						drop[mi] = true
				if not complete:
					drop[clip._index(a - mn)] = true
	for z in sz.z:
		for y in sz.y:
			for x in sz.x:
				var gc := mn + Vector3i(x, y, z)
				var id := g.get_at(gc.x, gc.y, gc.z)
				if id == 0 or _EXCLUDED.has(id):
					continue
				var i := x + sz.x * (y + sz.y * z)
				if drop.has(i):
					continue
				if (Modules.is_filler(id)) and not keep_module.has(i):
					continue
				var gi := g.index(gc.x, gc.y, gc.z)
				clip.ids[i] = id
				clip.rots[i] = g.rot[gi]
				clip.paints[i] = g.paint[gi]
	return clip


## Copy turned by `quarter_turns` x 90 degrees about the vertical axis (the same turn as
## `Modules.yaw_turn`): cell (x, y, z) goes to (z, y, size.x - 1 - x) per turn. Orientations follow.
func rotated_y(quarter_turns: int) -> VoxelClip:
	var cur := self
	for t in posmod(quarter_turns, 4):
		var out := VoxelClip._blank(Vector3i(cur.size.z, cur.size.y, cur.size.x))
		out.name = cur.name
		out.voxel_size = cur.voxel_size
		out.kind = cur.kind
		for z in cur.size.z:
			for y in cur.size.y:
				for x in cur.size.x:
					var i := x + cur.size.x * (y + cur.size.y * z)
					var id := cur.ids[i]
					if id == 0:
						continue
					var j := z + out.size.x * (y + out.size.y * (cur.size.x - 1 - x))
					out.ids[j] = id
					out.paints[j] = cur.paints[i]
					out.rots[j] = Pieces.turned(cur.rots[i]) if Pieces.takes(id) else (Modules.yaw_turn(cur.rots[i], 1) if _oriented(id) else 0)
		cur = out
	if cur == self:
		var same := VoxelClip._blank(size)
		same.name = name
		same.voxel_size = voxel_size
		same.kind = kind
		same.ids = ids.duplicate()
		same.rots = rots.duplicate()
		same.paints = paints.duplicate()
		return same
	return cur


## The module orientation index (`Modules.basis`) that is `quarter_turns` x 90 degrees about grid axis `axis`
## (0 = x, 1 = y, 2 = z). About y it is the turn of `rotated_y`.
static func axis_turn(axis: int, quarter_turns: int) -> int:
	var dir: Vector3 = [Vector3.RIGHT, Vector3.UP, Vector3.BACK][axis]
	var want := Basis(dir, float(posmod(quarter_turns, 4)) * PI * 0.5)
	for o in Modules.ORIENT_COUNT:
		if Modules.basis(o).is_equal_approx(want):
			return o
	return 0


## Copy turned by `quarter_turns` x 90 degrees about grid axis `axis`.
func rotated(axis: int, quarter_turns: int) -> VoxelClip:
	return turned(VoxelClip.axis_turn(axis, quarter_turns))


## Copy turned as a whole by module orientation `orient` (any of the 24): cells, large pieces, modules and props go along,
## and the box is moved back so its low corner is at zero.
func turned(orient: int) -> VoxelClip:
	var last := Modules.rotate(orient, size - Vector3i.ONE)
	var low := last.min(Vector3i.ZERO)
	var out := VoxelClip._blank(last.abs() + Vector3i.ONE)
	out.name = name
	out.voxel_size = voxel_size
	out.kind = kind
	for z in size.z:
		for y in size.y:
			for x in size.x:
				var i := x + size.x * (y + size.y * z)
				var id := ids[i]
				if id == 0:
					continue
				var j := out._index(Modules.rotate(orient, Vector3i(x, y, z)) - low)
				out.ids[j] = id
				out.paints[j] = paints[i]
				if Pieces.takes(id):
					var n := Pieces.size_of(rots[i])
					var far := Modules.rotate(orient, Vector3i.ONE * (n - 1)).min(Vector3i.ZERO)
					out.rots[j] = Pieces.code(Modules.rotate(orient, Pieces.offset_of(rots[i])) - far, n)
				elif _oriented(id):
					out.rots[j] = Modules.compose(orient, rots[i])
	return out


## A ship (flies as one), not a part of a station.
func is_ship() -> bool:
	return kind == "ship" if kind != "" else absf(voxel_size - 0.5) < 0.01


## Mirror image across the planes in `axes` (bit 0 = x, 1 = y, 2 = z; see `Modules.mirrored`): cell (x, y, z) goes to
## (size.x - 1 - x, ...) on every flipped axis, orientations follow. The box keeps its size, so the image of a clip pasted
## with its min corner at `o` has its min corner at the mirror image of the pasted box's min corner.
func mirrored(axes: int) -> VoxelClip:
	var out := VoxelClip._blank(size)
	out.name = name
	out.voxel_size = voxel_size
	out.kind = kind
	for z in size.z:
		for y in size.y:
			for x in size.x:
				var i := x + size.x * (y + size.y * z)
				var id := ids[i]
				if id == 0:
					continue
				var tx := size.x - 1 - x if (axes & 1) != 0 else x
				var ty := size.y - 1 - y if (axes & 2) != 0 else y
				var tz := size.z - 1 - z if (axes & 4) != 0 else z
				var j := tx + size.x * (ty + size.y * tz)
				out.ids[j] = id
				out.paints[j] = paints[i]
				out.rots[j] = Pieces.mirrored(rots[i], axes) if Pieces.takes(id) else (Modules.mirrored(rots[i], axes) if _oriented(id) else 0)
	return out


## Whether `rots` of a block of `id` is an orientation: module anchors and props.
static func _oriented(id: int) -> bool:
	return (Modules.is_anchor(id) and not Modules.FAMILY.values().has(id)) or Blocks.is_prop(id)


## Non-air cells.
func count() -> int:
	return ids.size() - ids.count(0)


## Which cells belong to a module (anchor plus its footprint cells incl. LIGHT on the shipyard).
func _owned() -> PackedByteArray:
	var owned := PackedByteArray()
	owned.resize(ids.size())
	for z in size.z:
		for y in size.y:
			for x in size.x:
				var i := x + size.x * (y + size.y * z)
				var id := ids[i]
				if not Modules.is_anchor(id):
					continue
				for o in Modules.footprint(id, rots[i]):
					var c := Vector3i(x, y, z) + o
					if _in_box(c):
						owned[_index(c)] = 1
	return owned


## What the clip costs to place: anchors (whole module cost) and plain blocks; fillers and module members
## cost nothing on their own.
func cost() -> Dictionary:
	var total := {}
	var owned := _owned()
	for i in ids.size():
		var id := ids[i]
		if id == 0 or Modules.is_filler(id):
			continue
		if owned[i] != 0 and not Modules.is_anchor(id):
			continue
		var c := Economy.cost_of(id)
		for item: String in c:
			total[item] = (total.get(item, 0.0) as float) + (c[item] as float)
	return total


## The cells of the clip placed with its min corner at `origin`:
## {"cells": Array[Vector3i], "ids": PackedByteArray, "rots": PackedByteArray, "paints": PackedByteArray}
func cells_at(origin: Vector3i) -> Dictionary:
	var cells: Array[Vector3i] = []
	var oi := PackedByteArray()
	var orot := PackedByteArray()
	var op := PackedByteArray()
	for z in size.z:
		for y in size.y:
			for x in size.x:
				var i := x + size.x * (y + size.y * z)
				var id := ids[i]
				if id == 0:
					continue
				cells.append(origin + Vector3i(x, y, z))
				oi.append(id)
				orot.append(rots[i])
				op.append(paints[i])
	return {"cells": cells, "ids": oi, "rots": orot, "paints": op}


@warning_ignore("integer_division")
## Min corner of a box of `size` placed on the face of cell `c`: centred on `c` across the face, starting at
## `c` and going along `normal`.
static func paste_origin(c: Vector3i, normal: Vector3i, sz: Vector3i) -> Vector3i:
	var o := c
	for a in 3:
		if normal[a] > 0:
			o[a] = c[a]
		elif normal[a] < 0:
			o[a] = c[a] - sz[a] + 1
		else:
			o[a] = c[a] - sz[a] / 2
	return o


func to_dict() -> Dictionary:
	var raw := PackedByteArray()
	raw.append_array(ids)
	raw.append_array(rots)
	raw.append_array(paints)
	var packed := raw.compress(FileAccess.COMPRESSION_ZSTD)
	var d := {
		"version": VERSION, "name": name, "size": [size.x, size.y, size.z],
		"data": Marshalls.raw_to_base64(packed),
	}
	if voxel_size > 0.0:
		d["voxel"] = voxel_size
	if kind != "":
		d["kind"] = kind
	return d


## Null on a wrong version, bad size, bad data length or an unknown id/orientation/paint.
const _NOT_BUILDABLE: Array[int] = [Blocks.CORE, Blocks.ROCK, Blocks.IRON, Blocks.CRYSTAL]


static func from_dict(d: Dictionary) -> VoxelClip:
	var ver: Variant = d.get("version", null)
	if not (ver is int or ver is float) or (ver as float) != float(VERSION):
		return null
	var sa: Variant = d.get("size", null)
	if not (sa is Array) or (sa as Array).size() != 3:
		return null
	var dims: Array[int] = []
	for v: Variant in sa as Array:
		if not (v is int or v is float):
			return null
		var f: float = v
		if f != floorf(f) or f < 1.0 or f > float(MAX_DIM):
			return null
		dims.append(int(f))
	var sz := Vector3i(dims[0], dims[1], dims[2])
	var n := sz.x * sz.y * sz.z
	var ds: Variant = d.get("data", null)
	if not (ds is String):
		return null
	var packed := Marshalls.base64_to_raw(ds as String)
	if packed.is_empty():
		return null
	var raw := packed.decompress(n * 3, FileAccess.COMPRESSION_ZSTD)
	if raw.size() != n * 3:
		return null
	var c := _blank(sz)
	c.name = str(d.get("name", ""))
	var vx: Variant = d.get("voxel", null)  # absent in files saved before Build 2.1: unknown size, pastes anywhere
	if (vx is int or vx is float) and (vx as float) > 0.0 and (vx as float) < 100.0:
		c.voxel_size = vx as float
	var k := str(d.get("kind", ""))
	if k == "ship" or k == "station":
		c.kind = k
	c.ids = raw.slice(0, n)
	c.rots = raw.slice(n, 2 * n)
	c.paints = raw.slice(2 * n, 3 * n)
	for i in n:
		if c.ids[i] >= Blocks.COUNT or _NOT_BUILDABLE.has(c.ids[i]) or not Pieces.allows(c.ids[i], c.rots[i]) or c.paints[i] >= Blocks.PAINT.size():
			return null
	return c


## A grid with the clip's cells, for meshing a ghost.
func mesh_grid() -> VoxelGrid:
	var g := VoxelGrid.new(size.x, size.y, size.z)
	for z in size.z:
		for y in size.y:
			for x in size.x:
				var i := x + size.x * (y + size.y * z)
				if ids[i] != 0:
					g.set_at(x, y, z, ids[i], 128, rots[i], paints[i])
	return g
