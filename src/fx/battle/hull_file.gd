class_name HullFile
extends RefCounted
## Fine hulls of the battle (docs/plan-battle-film.md, part E): assets/battle/hulls/<name>.vxh, written by the hull tools from a model.
## File: "VXH1", u32 length of the header, header (JSON: name, kit, voxel_size, size, count, engines, muzzles), then gzip of
## int16 x, y, z (all x first), uint8 block, paint and shade, `count` each. Nose at z = 0, +y up.

const DIR := "res://assets/battle/hulls/"
const MAGIC := "VXH1"
const BYTES_PER_CELL := 9

static var _info: Dictionary[String, Dictionary] = {}


static func exists(name: String) -> bool:
	return FileAccess.file_exists(DIR + name + ".vxh")


## Header of the hull: "voxel_size", "kit" (faction name), "engines" [{"pos", "radius"}], "muzzles" [{"pos", "dir", "size"}] in cells.
static func info(name: String) -> Dictionary:
	if not _info.has(name):
		var f := _open(name)
		_info[name] = _header(f) if f != null else {}
	return _info[name]


static func load_grid(name: String) -> VoxelGrid:
	var path := DIR + name + ".vxh"
	var read := read_path(path)
	if read.is_empty():
		push_error("HullFile: no hull '%s', or it is damaged" % name)
		return null
	_info[name] = read["header"] as Dictionary
	return read["grid"] as VoxelGrid


## {"header", "grid"} of the hull file at `path` (the battle's and the fleet library's); {} when it is missing or damaged.
static func read_path(path: String) -> Dictionary:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null or f.get_buffer(4).get_string_from_ascii() != MAGIC:
		return {}
	var header_size := f.get_32()
	if header_size > f.get_length():
		return {}
	var h: Variant = JSON.parse_string(f.get_buffer(header_size).get_string_from_utf8())
	if not (h is Dictionary) or not (h as Dictionary).has("count") or not (h as Dictionary).has("size"):
		return {}
	var header := h as Dictionary
	var n := int(header["count"] as float)
	var size := header["size"] as Array
	var raw := f.get_buffer(f.get_length() - f.get_position()).decompress(n * BYTES_PER_CELL, FileAccess.COMPRESSION_GZIP)
	if raw.size() != n * BYTES_PER_CELL or size.size() != 3:
		return {}
	var g := VoxelGrid.new(int(size[0] as float), int(size[1] as float), int(size[2] as float))
	var ids := n * 6
	for i in n:
		g.set_at(raw.decode_s16(i * 2), raw.decode_s16((n + i) * 2), raw.decode_s16((n * 2 + i) * 2), raw[ids + i], raw[ids + n * 2 + i], 0,
				raw[ids + n + i])
	return {"header": header, "grid": g}


static func _open(name: String) -> FileAccess:
	var f := FileAccess.open(DIR + name + ".vxh", FileAccess.READ)
	if f == null or f.get_buffer(4).get_string_from_ascii() != MAGIC:
		push_error("HullFile: no hull '%s'" % name)
		return null
	return f


static func _header(f: FileAccess) -> Dictionary:
	return JSON.parse_string(f.get_buffer(f.get_32()).get_string_from_utf8()) as Dictionary
