class_name GridCodec
extends RefCounted
## Voxel grids and bodies as JSON-safe dictionaries. Every array (cells, shade, rot, paint, hp) is stored as
## "<raw bytes>:<compressed bytes>:<base64(zstd)>" so a truncated or damaged string is detected before it is
## decompressed. Decoding validates sizes and block ids and recomputes count and mass sums.

const MAX_DIM := 1024
const MAX_CELLS := 64000000
const FIELDS: Array[String] = ["cells", "shade", "rot", "paint", "hp"]


static func _pack(raw: PackedByteArray) -> String:
	var comp := raw.compress(FileAccess.COMPRESSION_ZSTD)
	return "%d:%d:%s" % [raw.size(), comp.size(), Marshalls.raw_to_base64(comp)]


## Raw bytes of a packed field, empty when the string is damaged or its size is not `expect`.
static func _unpack(s: Variant, expect: int) -> PackedByteArray:
	if not (s is String):
		return PackedByteArray()
	var text := s as String
	var p1 := text.find(":")
	var p2 := text.find(":", p1 + 1)
	if p1 < 1 or p2 < p1 + 2:
		return PackedByteArray()
	var raw_n := text.substr(0, p1).to_int()
	var comp_n := text.substr(p1 + 1, p2 - p1 - 1).to_int()
	if raw_n != expect or comp_n <= 0:
		return PackedByteArray()
	var comp := Marshalls.base64_to_raw(text.substr(p2 + 1))
	if comp.size() != comp_n:
		return PackedByteArray()
	var raw := comp.decompress(raw_n, FileAccess.COMPRESSION_ZSTD)
	if raw.size() != raw_n:
		return PackedByteArray()
	return raw


static func encode(g: VoxelGrid) -> Dictionary:
	var out := {"size": [g.sx, g.sy, g.sz], "cells": _pack(g.cells), "shade": _pack(g.shade), "rot": _pack(g.rot),
		"paint": _pack(g.paint), "hp": _pack(g.hp.to_byte_array())}
	if not g.items.is_empty():  # no field without items: such a grid encodes as it always did
		out["items"] = _items_out(g.items)
	return out


## [x, y, z, id] per item, in cell order (the same items give the same text).
static func _items_out(items: Dictionary) -> Array:
	var cells := items.keys()
	cells.sort()
	var out: Array = []
	for c: Vector3i in cells:
		out.append([c.x, c.y, c.z, items[c]])
	return out


## The saved items that still fit the block at their cell; the rest is left out (the part is then plain).
static func _items_in(v: Variant, g: VoxelGrid) -> void:
	if not v is Array:
		return
	for e: Variant in v as Array:
		if not e is Array or (e as Array).size() != 4:
			continue
		var l := e as Array
		var c := Vector3i(vec_from([l[0], l[1], l[2]]))
		var id := str(l[3])
		if Items.fits(id, g.get_at(c.x, c.y, c.z)):
			g.items[c] = id


## The grid, or null on bad data (damaged strings, wrong sizes, block ids >= Blocks.COUNT, orientation or
## paint out of range; a block that comes as a large piece may carry a piece code). Count and mass sums are recomputed from the cells.
static func decode(d: Dictionary) -> VoxelGrid:
	var size: Variant = d.get("size")
	if not (size is Array) or (size as Array).size() != 3:
		return null
	var dims: Array[int] = []
	for v: Variant in size as Array:
		if not (v is float or v is int):
			return null
		@warning_ignore("unsafe_call_argument")
		dims.append(int(v))
	if dims.min() < 1 or dims.max() > MAX_DIM or dims[0] * dims[1] * dims[2] > MAX_CELLS:
		return null
	var g := VoxelGrid.new(dims[0], dims[1], dims[2])
	var n := g.cells.size()
	var cells := _unpack(d.get("cells"), n)
	var shade := _unpack(d.get("shade"), n)
	var rot := _unpack(d.get("rot"), n)
	var paint := _unpack(d.get("paint"), n)
	var hp_bytes := _unpack(d.get("hp"), n * 4)
	if cells.is_empty() or shade.is_empty() or rot.is_empty() or paint.is_empty() or hp_bytes.is_empty():
		return null
	for id in range(Blocks.COUNT, 256):
		if cells.find(id) >= 0:
			return null
	# Past the orientations only piece codes exist, and only on the blocks that come as pieces.
	for v in range(Modules.ORIENT_COUNT, 256):
		var at := rot.find(v)
		while at >= 0:
			if not Pieces.allows(cells[at], v):
				return null
			at = rot.find(v, at + 1)
	for v in range(Blocks.PAINT.size(), 256):
		if paint.find(v) >= 0:
			return null
	g.cells = cells
	g.shade = shade
	g.rot = rot
	g.paint = paint
	g.hp = hp_bytes.to_float32_array()
	g.count = 0
	for id in range(1, Blocks.COUNT):
		var i := cells.find(id)
		while i >= 0:
			g._account(i, id, 1.0)
			g.count += 1
			i = cells.find(id, i + 1)
	_items_in(d.get("items"), g)
	return g


static func vec_out(v: Vector3) -> Array:
	return _vec(v)


static func _vec(v: Vector3) -> Array:
	return [v.x, v.y, v.z]


static func vec_from(a: Variant, fallback := Vector3.ZERO) -> Vector3:
	if a is Array and (a as Array).size() == 3:
		var l := a as Array
		@warning_ignore("unsafe_call_argument")
		return Vector3(float(l[0]), float(l[1]), float(l[2]))
	return fallback


static func xform_to_array(t: Transform3D) -> Array:
	var b := t.basis
	return [b.x.x, b.x.y, b.x.z, b.y.x, b.y.y, b.y.z, b.z.x, b.z.y, b.z.z, t.origin.x, t.origin.y, t.origin.z]


static func xform_from(a: Variant) -> Transform3D:
	if a is Array and (a as Array).size() == 12:
		var l := a as Array
		var f: Array[float] = []
		for v: Variant in l:
			@warning_ignore("unsafe_call_argument")
			f.append(float(v))
		return Transform3D(Basis(Vector3(f[0], f[1], f[2]), Vector3(f[3], f[4], f[5]), Vector3(f[6], f[7], f[8])),
			Vector3(f[9], f[10], f[11]))
	return Transform3D.IDENTITY


static func body_snapshot(b: VoxelBody) -> Dictionary:
	var xf := b.global_transform if b.is_inside_tree() else b.transform
	return {"grid": encode(b.grid), "voxel_size": b.voxel_size, "origin_offset": _vec(b.origin_offset),
		"xform": xform_to_array(xf), "faction": b.faction}


## Decodes the grid of `snap` and prepares `b` for `b.setup` / `setup_ship` / `setup_station`: the saved origin
## offset is kept (the setup would centre a fresh one), the transform and the kit are set. Null on bad data.
static func prepare_body(b: VoxelBody, snap: Dictionary) -> VoxelGrid:
	var g := decode(snap.get("grid", {}) as Dictionary)
	if g == null:
		return null
	b._offset_fixed = true
	b.origin_offset = vec_from(snap.get("origin_offset"))
	var xf := xform_from(snap.get("xform"))
	if b.is_inside_tree():
		b.global_transform = xf
	else:
		b.transform = xf
	return g


## Rebuilds `b` from a snapshot (plain bodies). Ships and stations go through `SaveGame.apply_ship/apply_station`.
static func apply_body(b: VoxelBody, snap: Dictionary, trimesh: bool) -> bool:
	var g := prepare_body(b, snap)
	if g == null:
		return false
	@warning_ignore("unsafe_call_argument")
	b.setup(g, float(snap.get("voxel_size", 1.0)), trimesh)
	@warning_ignore("unsafe_call_argument")
	b.faction = int(snap.get("faction", FactionKits.WORLD))
	if b.is_inside_tree():
		b.reset_physics_interpolation()
	return true
