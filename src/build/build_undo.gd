class_name BuildUndo
extends RefCounted
## Undo and redo of build edits (docs/plan-builder-1.md, P1). One history per build target ("ship" / "station"),
## kept by `BuildMode`. Every edit that goes through `build.place` / `build.remove` / `build.paint` leaves one `Entry`;
## `build.undo` / `build.redo` are commands of their own (the host re-validates and runs the same body operations,
## so the edit journal and mirrors see an undo like any other edit). This class only holds the data.
##
## Cells are stored in a frame that survives grid growth: `stable = cell + offset_of(body)`. A grow shifts every cell
## and moves `origin_offset` the other way, so `cell + floor(origin_offset / voxel_size)` stays put.
## Money: an entry keeps the exact storage change of its forward action (`delta`: item -> signed amount), so an undo
## gives back what the edit took and a redo takes it again, whatever the prices are by then. A refund that did not fit
## counts as what arrived.

enum Op { PLACE, REMOVE, PAINT, SWAP }

## Steps kept per target (the plan asks for at least 50).
const MAX_STEPS := 100
## Cells kept per target over all steps; the oldest steps go first. 50 box fills of the cap (8192) fit.
const MAX_CELLS := 600000


class Entry:
	extends RefCounted
	var op := Op.PLACE
	## Flat x, y, z per cell in the stable frame.
	var cells := PackedInt32Array()
	## PLACE / REMOVE: what the cells hold (ids, rotations, paints). PAINT: `paints` = before, `paints_after` = after.
	## SWAP (Replace): `ids`, `rots`, `paints` = before, the `_after` arrays = after.
	var ids := PackedByteArray()
	var rots := PackedByteArray()
	var paints := PackedByteArray()
	var paints_after := PackedByteArray()
	var ids_after := PackedByteArray()
	var rots_after := PackedByteArray()
	## Storage change of the forward action (PLACE: minus the price, REMOVE: plus the refund), item -> float.
	var delta: Dictionary = {}
	## Items the step took off the parts it removed, stable cell -> item id; putting the parts back fits them again.
	var items: Dictionary = {}
	## The ship's hold paid (and gets paid back), not the station's storage.
	var from_hold := false
	## Instance id of the station whose storage paid or got the blocks back (0: the hold). No other station may.
	var site := 0
	var label := ""

	@warning_ignore("integer_division")
	func count() -> int:
		return cells.size() / 3


class History:
	extends RefCounted
	## Instance id of the body the entries belong to; another body (new ship, loaded station) drops the history.
	var body_id := 0
	var undo: Array[Entry] = []
	var redo: Array[Entry] = []

	func clear() -> void:
		undo.clear()
		redo.clear()

	func cell_total() -> int:
		var n := 0
		for e in undo:
			n += e.count()
		for e in redo:
			n += e.count()
		return n


var _kinds: Dictionary = {}


## The shift between a body's grid coordinates and the stable frame.
static func offset_of(body: VoxelBody) -> Vector3i:
	var o := body.origin_offset / body.voxel_size
	return Vector3i(floori(o.x + 0.001), floori(o.y + 0.001), floori(o.z + 0.001))


static func pack(cells: Array[Vector3i], off: Vector3i) -> PackedInt32Array:
	var out := PackedInt32Array()
	out.resize(cells.size() * 3)
	for k in cells.size():
		var s := cells[k] + off
		out[k * 3] = s.x
		out[k * 3 + 1] = s.y
		out[k * 3 + 2] = s.z
	return out


## The entry's cells in the grid coordinates `body` has now.
static func unpack(e: Entry, off: Vector3i) -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	var n := e.count()
	out.resize(n)
	for k in n:
		out[k] = Vector3i(e.cells[k * 3], e.cells[k * 3 + 1], e.cells[k * 3 + 2]) - off
	return out


## The history of `kind` for `body`; bound to the body on first use, emptied when another body shows up.
func history(kind: String, body: VoxelBody) -> History:
	var h := _kinds.get(kind) as History
	var bid := body.get_instance_id() if is_instance_valid(body) else 0
	if h == null:
		h = History.new()
		_kinds[kind] = h
	if h.body_id != bid:
		h.clear()
		h.body_id = bid
	return h


## A new edit: it goes on top of the undo steps and ends the redo line.
func record(kind: String, body: VoxelBody, e: Entry) -> void:
	var h := history(kind, body)
	h.redo.clear()
	h.undo.append(e)
	while h.undo.size() > MAX_STEPS or (h.undo.size() > 1 and h.cell_total() > MAX_CELLS):
		h.undo.pop_front()


## History is not reliable any more (an edit that did not match its own record): start over.
func reset(kind: String) -> void:
	var h := _kinds.get(kind) as History
	if h != null:
		h.clear()


func undo_count(kind: String, body: VoxelBody) -> int:
	return history(kind, body).undo.size() if is_instance_valid(body) else 0


func redo_count(kind: String, body: VoxelBody) -> int:
	return history(kind, body).redo.size() if is_instance_valid(body) else 0
