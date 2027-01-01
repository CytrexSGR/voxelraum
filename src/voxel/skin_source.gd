class_name SkinSource
extends RefCounted
## The fine painted skin of one library hull (`<hull>.skin`, written by tools/hulls/recipes_fleet.py): for coarse cells of the
## hull, N x N x N fine cells (block, paint, shade). A block with an owner offset lies in an empty coarse cell and belongs to a
## solid neighbour: it shows while that owner stands. Read only after `of`, so workers may compose from it.
##
## File: "VXS1", u32 length of the header, header (JSON: fine, blocks), then gzip of int16 x, y, z (all x first), int8 owner
## offset x, y, z, then blocks * N^3 ids, paints and shades (cell order x + N * (y + N * z)).

const MAGIC := "VXS1"

static var _cache: Dictionary = {}  # path -> SkinSource or null

var path := ""
## Fine cells per coarse cell edge.
var n := 2
## The coarse library grid the skin was made for. A cell that was painted anew since keeps its fine shape in that colour.
var base: VoxelGrid

var _block: Dictionary = {}  # key of a coarse cell -> block number
var _owner := PackedInt32Array()  # per block: 3 offsets
var _ids := PackedByteArray()
var _paint := PackedByteArray()
var _shade := PackedByteArray()


## The skin at `skin_path` for the hull file `hull_path`, loaded once; null when either does not load.
static func of(skin_path: String, hull_path: String) -> SkinSource:
	if not _cache.has(skin_path):
		_cache[skin_path] = _read(skin_path, hull_path)
	return _cache[skin_path] as SkinSource


static func clear() -> void:
	_cache.clear()


static func _key(x: int, y: int, z: int) -> int:
	return (x + 512) | ((y + 512) << 11) | ((z + 512) << 22)


static func _read(skin_path: String, hull_path: String) -> SkinSource:
	var hull := HullFile.read_path(hull_path)
	var f := FileAccess.open(skin_path, FileAccess.READ)
	if hull.is_empty() or f == null or f.get_buffer(4).get_string_from_ascii() != MAGIC:
		return null
	var json := JSON.new()  # a damaged header is no engine error: the coarse hull shows
	if json.parse(f.get_buffer(f.get_32()).get_string_from_utf8()) != OK or not (json.data is Dictionary):
		return null
	var h := json.data as Dictionary
	var count := int(h.get("blocks", 0) as float)
	var fine := int(h.get("fine", 0) as float)
	if count <= 0 or fine < 2 or fine > 4:
		return null
	var cube := fine * fine * fine
	var size := count * (9 + 3 * cube)
	var raw := f.get_buffer(f.get_length() - f.get_position()).decompress(size, FileAccess.COMPRESSION_GZIP)
	if raw.size() != size:
		return null
	var s := SkinSource.new()
	s.path = skin_path
	s.n = fine
	s.base = hull["grid"] as VoxelGrid
	s._owner.resize(count * 3)
	for i in count:
		s._block[_key(raw.decode_s16(i * 2), raw.decode_s16((count + i) * 2), raw.decode_s16((count * 2 + i) * 2))] = i
		for a in 3:
			s._owner[i * 3 + a] = raw.decode_s8(count * 6 + count * a + i)
	var at := count * 9
	s._ids = raw.slice(at, at + count * cube)
	s._paint = raw.slice(at + count * cube, at + 2 * count * cube)
	s._shade = raw.slice(at + 2 * count * cube, at + 3 * count * cube)
	return s


## The fine grid of the coarse region of `snap` (its inner cells and the one-cell border), whose first border cell is coarse
## cell `first` of the skin's hull. `snap` holds the body's cells; those in `snap.hidden` are drawn by a mount model instead.
## The result's inner cell (0, 0, 0) is the first fine cell of the border.
func compose(snap: MeshSnap, first: Vector3i) -> VoxelGrid:
	var w := snap.w + 2
	var h := snap.h + 2
	var d := snap.d + 2
	var g := VoxelGrid.new(w * n, h * n, d * n)
	var cells := snap.cells
	var gone := PackedByteArray()
	gone.resize(cells.size())
	for i in snap.hidden:
		gone[i] = 1
	var cube := n * n * n
	var rows := n * n
	var max_hp := Blocks.HP
	var paintable := Blocks.PAINTABLE
	# Locals: the source is shared by every worker, and each member read would count its references up and down.
	var block := _block
	var owner := _owner
	var ids := _ids
	var paints := _paint
	var shades := _shade
	for z in d:
		for y in h:
			for x in w:
				var i := x + snap.px * y + snap.pxy * z
				var id := cells[i]
				if gone[i] != 0:
					continue
				var c := first + Vector3i(x, y, z)
				var b := block.get(_key(c.x, c.y, c.z), -1) as int
				var from := -1
				var repaint := -1   # his own colour on a cell the picture was made for
				var tone := 128
				var colour := 0
				var health := 1.0
				if id != 0:
					health = snap.hp[i] / (max_hp[id] as float)
					# The template's picture holds while the coarse cell is the one it was made for.
					if b >= 0 and owner[b * 3] == 0 and owner[b * 3 + 1] == 0 and owner[b * 3 + 2] == 0 and base.get_at(c.x, c.y, c.z) == id:
						from = b * cube
						if snap.paint[i] != base.paint[base.index(c.x, c.y, c.z)]:
							repaint = snap.paint[i]
					else:
						tone = snap.shade[i]
						colour = snap.paint[i]
				else:
					if b < 0:
						continue
					var ox := owner[b * 3]
					var oy := owner[b * 3 + 1]
					var oz := owner[b * 3 + 2]
					if ox == 0 and oy == 0 and oz == 0:
						continue
					var qx := x + ox
					var qy := y + oy
					var qz := z + oz
					if qx < 0 or qy < 0 or qz < 0 or qx >= w or qy >= h or qz >= d:
						continue
					var q := qx + snap.px * qy + snap.pxy * qz
					if cells[q] == 0:
						continue
					health = snap.hp[q] / (max_hp[cells[q]] as float)
					from = b * cube
					var o := c + Vector3i(ox, oy, oz)
					if base.get_at(o.x, o.y, o.z) == cells[q] and snap.paint[q] != base.paint[base.index(o.x, o.y, o.z)]:
						repaint = snap.paint[q]
				var at := g.index(x * n, y * n, z * n)
				for k in cube:
					var t := at + k % n + g.px * ((k / n) % n) + g.pxy * (k / rows)
					var fid := id
					if from >= 0:
						fid = ids[from + k]
						if fid == 0:
							continue
						colour = repaint if repaint >= 0 and paintable[fid] else paints[from + k]
						tone = shades[from + k]
					g.cells[t] = fid
					g.paint[t] = colour
					g.shade[t] = tone
					g.hp[t] = (max_hp[fid] as float) * health
	return g
