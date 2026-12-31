class_name MeshSnap
extends RefCounted
## Private copy of the padded cells/hp/shade/paint/rot of one chunk region (plus the one-cell border), so a
## worker thread can mesh it while the main thread keeps damaging the grid. GDScript packed arrays
## are shared by reference (no copy-on-write across variables), so a real copy is required.
## Local inner coordinates: 0..w-1 etc.; `base` is the region origin in grid inner coordinates.

var cells := PackedByteArray()
var hp := PackedFloat32Array()
var shade := PackedByteArray()
var paint := PackedByteArray()
## Orientation of modules; on the blocks that come as large pieces the piece code (Pieces).
var rot := PackedByteArray()
var px := 0
var pxy := 0
var w := 0
var h := 0
var d := 0
var base := Vector3i.ZERO
## Which mesh to build of it: the form look's (Look.on() when the snapshot was taken) or the plain cubes.
var look := false
## Cells of the region and its border that the block mesh leaves out (local padded indices): modelled parts (PartModels).
var hidden := PackedInt32Array()


## Marks the cells of `grid_cells` (padded indices of `g`) that lie in the region or its border as hidden.
func hide(g: VoxelGrid, grid_cells: PackedInt32Array) -> void:
	for i in grid_cells:
		var c := g.coords(i) - base + Vector3i.ONE
		if c.x >= 0 and c.y >= 0 and c.z >= 0 and c.x < px and c.y < h + 2 and c.z < d + 2:
			hidden.append(c.x + px * c.y + pxy * c.z)


## The snapshot the block mesh is built of: hidden cells count as props (not solid, not drawn, no form detail against them).
## Collision is built of `self`. The arrays that stay the same are shared, the mesher only reads them.
func seen() -> MeshSnap:
	if hidden.is_empty():
		return self
	var s := MeshSnap.new()
	s.cells = cells.duplicate()
	for i in hidden:
		s.cells[i] = Blocks.PIPE
	s.hp = hp
	s.shade = shade
	s.paint = paint
	s.rot = rot
	s.px = px
	s.pxy = pxy
	s.w = w
	s.h = h
	s.d = d
	s.base = base
	s.look = look
	return s


## Copies the inner region [x0,x1) x [y0,y1) x [z0,z1) of `g` with its one-cell border (native when
## `NativeCore.enabled()`, same bytes as `take_gd`).
static func take(g: VoxelGrid, x0: int, y0: int, z0: int, x1: int, y1: int, z1: int) -> MeshSnap:
	var s := _take(g, x0, y0, z0, x1, y1, z1)
	s.look = Look.on()
	return s


static func _take(g: VoxelGrid, x0: int, y0: int, z0: int, x1: int, y1: int, z1: int) -> MeshSnap:
	if NativeCore.enabled():
		var r := NativeCore.take(g, x0, y0, z0, x1, y1, z1)
		if not r.is_empty():
			var n := MeshSnap.new()
			n.w = maxi(x1 - x0, 0)
			n.h = maxi(y1 - y0, 0)
			n.d = maxi(z1 - z0, 0)
			n.base = Vector3i(x0, y0, z0)
			n.px = n.w + 2
			n.pxy = n.px * (n.h + 2)
			n.cells = r["cells"] as PackedByteArray
			n.hp = r["hp"] as PackedFloat32Array
			n.shade = r["shade"] as PackedByteArray
			n.paint = r["paint"] as PackedByteArray
			n.rot = r["rot"] as PackedByteArray
			return n
	return take_gd(g, x0, y0, z0, x1, y1, z1)


## GDScript reference and fallback of `take`.
static func take_gd(g: VoxelGrid, x0: int, y0: int, z0: int, x1: int, y1: int, z1: int) -> MeshSnap:
	var s := MeshSnap.new()
	s.w = maxi(x1 - x0, 0)
	s.h = maxi(y1 - y0, 0)
	s.d = maxi(z1 - z0, 0)
	s.base = Vector3i(x0, y0, z0)
	s.px = s.w + 2
	s.pxy = s.px * (s.h + 2)
	var len := s.px
	for zz in s.d + 2:
		for yy in s.h + 2:
			var src := x0 + g.px * (y0 + yy) + g.pxy * (z0 + zz)
			s.cells.append_array(g.cells.slice(src, src + len))
			s.hp.append_array(g.hp.slice(src, src + len))
			s.shade.append_array(g.shade.slice(src, src + len))
			s.paint.append_array(g.paint.slice(src, src + len))
			s.rot.append_array(g.rot.slice(src, src + len))
	return s
