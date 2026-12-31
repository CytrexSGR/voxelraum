class_name EditJournal
extends RefCounted
## Stage-1 multiplayer spike 1.1 (docs/plan-mp-stage1.md, 1.1-mirror): the host-side record of what changed in each
## VoxelBody, per physics tick and in host order (direction 4.4). One journal per recorded world, no statics (MP8).
## A body records into it while `body.journal == self`; with `journal == null` the body does nothing (one null check
## per entry point). The journal only reads game state, it never changes it.
##
## Stages inside one tick entry, in the order a mirror applies them: grow, placed, bands, anchor, erased, removed.
## An event of an earlier stage than the entry already holds opens a new entry with the same tick number, so the
## entries of a batch replay the exact call order (a mirror that applied "placed" after "removed" of a later flush
## would be wrong). Entries are Dictionaries with the keys of direction 4.4: `tick`, `removed`, `hp_band`
## (flat [index, band, ...]), `placed` (flat [index, id, rot, paint, ...]), `grow` ([mn, mx, shift]), `anchor`;
## and the optional keys this spike adds (decisions.md "Stage 1 mirror spike"): `erased` (cells taken out by
## remove_cell(s), no split search), `kept` (indices of `removed` that hold a cell again at flush time: a cell
## destroyed and re-placed inside one tick), `painted` (flat [index, paint, ...]).
## A batch is {body: NetId (0 when the journal has no `net_ids` or the body has none), key: local key of this journal,
## rev_from, rev_to, ticks: [entry...], splits: [{tick, ordinal, child: local key, child_id: NetId, lin_vel, ang_vel,
## cells, part_hash}...], crc? (only when asked for)}. Package 1.4: `rev` counts the ticks with edits per body (one per
## tick, however many entries the tick holds); batches of one body chain: `rev_from` is the `rev_to` of the batch before.

## A body broke into pieces: `parent_id` and `child_id` are NetIds, `rev` the parent's rev after this tick's edits, `part_hash`
## the hash of the part's cell indices (parent grid space, host order) a mirror compares with the part it derived.
signal split(parent_id: int, rev: int, tick: int, ordinal: int, child_id: int, lin_vel: Vector3, ang_vel: Vector3, cells: int, part_hash: int)

const ST_GROW := 0
const ST_PLACED := 1
const ST_BAND := 2
const ST_ANCHOR := 3
const ST_ERASED := 4
const ST_REMOVED := 5

## Where NetIds come from (the world's `NetIds`); null = ids stay 0 and batches are addressed by their local key only.
var net_ids: NetIds = null

var _tick := 0
var _next_key := 0
## instance id of the body -> record. The id is only a lookup key inside this object, never data that leaves it.
var _recs: Dictionary = {}
## local key -> record (the order of creation is the order of keys).
var _by_key: Dictionary = {}


class Rec:
	extends RefCounted
	var key := 0
	var body_id := 0
	var ticks: Array[Dictionary] = []
	var splits: Array[Dictionary] = []
	var cur: Dictionary = {}
	var stage := -1
	var anchor := -1
	var net_id := 0
	## The rev chain: `rev` now, `rev_taken` at the last `take`, `rev_tick` the tick that last bumped it.
	var rev := 0
	var rev_taken := 0
	var rev_tick := -1


func begin_tick(tick: int) -> void:
	_tick = tick


func tick() -> int:
	return _tick


## Starts recording `b` (called by the setter of `VoxelBody.journal`). Idempotent. The local key is the order of arrival.
func register(b: VoxelBody) -> int:
	var id := b.get_instance_id()
	var r := _recs.get(id) as Rec
	if r == null:
		r = Rec.new()
		r.key = _next_key
		_next_key += 1
		r.body_id = id
		r.anchor = b.anchor
		r.rev = b.rev
		r.rev_taken = b.rev
		r.net_id = _net_id_of(b)
		_recs[id] = r
		_by_key[r.key] = r
	return r.key


func _net_id_of(b: VoxelBody) -> int:
	return net_ids.id_of(b) if net_ids != null else 0


func key_of(b: VoxelBody) -> int:
	var r := _recs.get(b.get_instance_id()) as Rec
	return r.key if r != null else -1


## The body of a local key, or null when it has been freed.
func body_of(key: int) -> VoxelBody:
	var r := _by_key.get(key) as Rec
	if r == null or not is_instance_id_valid(r.body_id):
		return null
	return instance_from_id(r.body_id) as VoxelBody


## Local keys with something to take (entries or splits), in key order.
func pending_keys() -> PackedInt32Array:
	var out := PackedInt32Array()
	for k: int in _by_key:
		var r := _by_key[k] as Rec
		if not r.ticks.is_empty() or not r.splits.is_empty():
			out.append(k)
	return out


## Drops the record of a body that is gone and drained (long runs would otherwise keep one record per dead piece).
func forget(key: int) -> void:
	var r := _by_key.get(key) as Rec
	if r == null:
		return
	_by_key.erase(key)
	_recs.erase(r.body_id)


func all_keys() -> PackedInt32Array:
	var out := PackedInt32Array()
	for k: int in _by_key:
		out.append(k)
	return out


## The entry events of `stage` go into: the current one, or a new one when the tick changed or the entry already
## holds a later stage.
func _entry(b: VoxelBody, stage: int, force_new := false) -> Dictionary:
	register(b)
	var r := _recs[b.get_instance_id()] as Rec
	if r.rev_tick != _tick:
		r.rev_tick = _tick
		r.rev += 1
		b.rev = r.rev
	if r.net_id == 0:
		r.net_id = _net_id_of(b)
	if r.cur.is_empty() or (r.cur["tick"] as int) != _tick or stage < r.stage or force_new:
		r.cur = {"tick": _tick}
		r.ticks.append(r.cur)
		r.stage = stage
	else:
		r.stage = maxi(r.stage, stage)
	return r.cur


## The tick's `_removed` list at the flush, unsorted, in host order (the split search seeds from it in this order).
## `split` false: cells taken out by remove_cell(s), which never split anything off.
func on_removed(b: VoxelBody, idx: PackedInt32Array, split: bool = true) -> void:
	if idx.is_empty():
		return
	# Every flush is its own split search: two flushes never share an entry.
	var e := _entry(b, ST_REMOVED if split else ST_ERASED, split)
	if split:
		e["removed"] = idx.duplicate()
		# A cell destroyed and then placed again before the flush is not gone: the mirror must keep it.
		var kept := PackedInt32Array()
		var cells := b.grid.cells
		for i in idx:
			if cells[i] != 0:
				kept.append(i)
		if not kept.is_empty():
			var kl := e.get("kept", PackedInt32Array()) as PackedInt32Array
			kl.append_array(kept)
			e["kept"] = kl
	else:
		var list := e.get("erased", PackedInt32Array()) as PackedInt32Array
		list.append_array(idx)
		e["erased"] = list


## A cell crossed into another hit-point band (0..4, `int(floor(4 * hp / max))`).
func on_band(b: VoxelBody, idx: int, band: int) -> void:
	var e := _entry(b, ST_BAND)
	var list := e.get("hp_band", PackedInt32Array()) as PackedInt32Array
	list.append(idx)
	list.append(band)
	e["hp_band"] = list


func on_placed(b: VoxelBody, idx: int, id: int, rot: int, paint: int) -> void:
	var e := _entry(b, ST_PLACED)
	var list := e.get("placed", PackedInt32Array()) as PackedInt32Array
	list.append(idx)
	list.append(id)
	list.append(rot)
	list.append(paint)
	e["placed"] = list


## An item was put on (`id`) or taken off ("") the part at cell `idx`: in "items" as [idx, id] pairs, applied after
## the placed cells of the entry.
func on_item(b: VoxelBody, idx: int, id: String) -> void:
	var e := _entry(b, ST_PLACED)
	var list := e.get("items", []) as Array
	list.append([idx, id])
	e["items"] = list


func on_paint(b: VoxelBody, idx: int, paint: int) -> void:
	var e := _entry(b, ST_PLACED)
	var list := e.get("painted", PackedInt32Array()) as PackedInt32Array
	list.append(idx)
	list.append(paint)
	e["painted"] = list


## The grid grew: `mn`/`mx` is the box that was asked for (inner coordinates of the old grid), `shift` what every older
## coordinate moved by. Comes before the cells that needed the room.
func on_grow(b: VoxelBody, mn: Vector3i, mx: Vector3i, shift: Vector3i) -> void:
	var e := _entry(b, ST_GROW)
	e["grow"] = [mn, mx, shift]


## The anchor changed (not by a grow: the grow op carries its own shift). Repeats of the known value are dropped.
func on_anchor(b: VoxelBody, anchor: int) -> void:
	register(b)
	var r := _recs[b.get_instance_id()] as Rec
	if r.anchor == anchor:
		return
	r.anchor = anchor
	var e := _entry(b, ST_ANCHOR)
	e["anchor"] = anchor


## After a grow the shifted anchor is the new known value (the mirror shifts its own anchor the same way).
func note_anchor(b: VoxelBody) -> void:
	register(b)
	(_recs[b.get_instance_id()] as Rec).anchor = b.anchor


## Part `part_ordinal` of the split search became `child`. The child records into this journal from now on.
## Call after the child's velocities are set: the event carries them. `part` = the part's cell indices in the parent's grid.
func on_split(parent: VoxelBody, part_ordinal: int, child: VoxelBody, part := PackedInt32Array()) -> void:
	register(parent)
	var ck := register(child)
	var r := _recs[parent.get_instance_id()] as Rec
	var cr := _by_key[ck] as Rec
	if cr.net_id == 0:
		cr.net_id = _net_id_of(child)
	var cells := child.grid.count if child.grid != null else 0
	var ph := hash(part) & 0xFFFFFFFF
	r.splits.append({"tick": _tick, "ordinal": part_ordinal, "child": ck, "child_id": cr.net_id, "lin_vel": child.linear_velocity,
			"ang_vel": child.angular_velocity, "cells": cells, "part_hash": ph})
	split.emit(r.net_id, r.rev, _tick, part_ordinal, cr.net_id, child.linear_velocity, child.angular_velocity, cells, ph)


## EditBatch of everything recorded for `b` since the last take (direction 4.4); empty ticks when nothing happened.
## `with_crc`: also the `crc_of` the body's grid has now (take after the tick's physics step, when no removal is pending).
func take(b: VoxelBody, with_crc := false) -> Dictionary:
	return take_key(key_of(b), with_crc)


func take_key(key: int, with_crc := false) -> Dictionary:
	var r := _by_key.get(key) as Rec
	if r == null:
		return {"body": 0, "key": key, "rev_from": 0, "rev_to": 0, "ticks": [], "splits": []}
	var out := {"body": r.net_id, "key": r.key, "rev_from": r.rev_taken, "rev_to": r.rev, "ticks": r.ticks, "splits": r.splits}
	var ship := body_of(key) as Ship
	if ship != null:
		out["ref_hp"] = ship.initial_hp   # a build edit moves the hull baseline with the design
	if with_crc:
		var live := body_of(key)
		if live != null and live.grid != null:
			out["crc"] = crc_of(live)
	r.rev_taken = r.rev
	r.ticks = []
	r.splits = []
	r.cur = {}
	r.stage = -1
	return out


# --- crc --------------------------------------------------------------------------------

## The 256-entry table of CRC-32 (IEEE), built per call (about 2000 steps, cheap against the cells it is used on; no static state).
static func _table() -> PackedInt32Array:
	var t := PackedInt32Array()
	t.resize(256)
	for n in 256:
		var c := n
		for _k in 8:
			c = (0xEDB88320 ^ (c >> 1)) if (c & 1) != 0 else (c >> 1)
		t[n] = c
	return t


## CRC-32 (IEEE) of a byte array, as an unsigned 32-bit int.
static func crc32(bytes: PackedByteArray) -> int:
	var t := _table()
	var c := 0xFFFFFFFF
	for i in bytes.size():
		c = (t[(c ^ bytes[i]) & 0xFF] & 0xFFFFFFFF) ^ (c >> 8)
	return (c ^ 0xFFFFFFFF) & 0xFFFFFFFF


## The checksum a mirror compares with the host (direction 4.4): grid size, ids, orientation, paint and the 3-bit band
## of every cell (not the exact hp).
static func crc_of_grid(g: VoxelGrid) -> int:
	var buf := PackedByteArray()
	buf.resize(12)
	buf.encode_s32(0, g.sx)
	buf.encode_s32(4, g.sy)
	buf.encode_s32(8, g.sz)
	buf.append_array(g.cells)
	buf.append_array(g.rot)
	buf.append_array(g.paint)
	var cells := g.cells
	var hp := g.hp
	var bands := PackedByteArray()
	bands.resize(cells.size())
	for i in cells.size():
		var id := cells[i]
		if id != 0:
			bands[i] = GridMirror.band_of(hp[i], id)
	buf.append_array(bands)
	if not g.items.is_empty():
		buf.append_array(var_to_bytes(GridCodec._items_out(g.items)))
	return crc32(buf)


static func crc_of(b: VoxelBody) -> int:
	return crc_of_grid(b.grid)


# --- size -------------------------------------------------------------------------------------

static func _vlen(v: int) -> int:
	var n := 1
	while v >= 128:
		v >>= 7
		n += 1
	return n


static func _zlen(v: int) -> int:
	return _vlen((v << 1) ^ (v >> 63))


## Bytes of the batch in the varint layout of direction 4.4, without zstd: body u16, entry count, per entry the tick
## (delta against the entry before), a flag byte, then every present section as count + items (indices absolute
## varints, bands as (index << 3 | band), placed as index + id + rot + paint bytes, grow as six zigzag varints, anchor
## zigzag), then the split bindings (ordinal, child id u16, tick delta, two vec3 float32). Plus the rev chain (rev_from,
## rev_to - rev_from as varints) and 4 bytes when a crc is present.
static func encoded_size(batch: Dictionary) -> int:
	var n := 2
	n += _vlen(batch.get("rev_from", 0) as int) + _vlen(maxi((batch.get("rev_to", 0) as int) - (batch.get("rev_from", 0) as int), 0))
	if batch.has("crc"):
		n += 4
	var ticks := batch["ticks"] as Array
	n += _vlen(ticks.size())
	var prev := 0
	for t: Dictionary in ticks:
		var tk := t["tick"] as int
		n += _vlen(maxi(tk - prev, 0)) + 1
		prev = tk
		if t.has("removed"):
			var l := t["removed"] as PackedInt32Array
			n += _vlen(l.size())
			for i in l:
				n += _vlen(i)
		if t.has("kept"):
			var l := t["kept"] as PackedInt32Array
			n += _vlen(l.size())
			for i in l:
				n += _vlen(i)
		if t.has("erased"):
			var l := t["erased"] as PackedInt32Array
			n += _vlen(l.size())
			for i in l:
				n += _vlen(i)
		if t.has("hp_band"):
			var l := t["hp_band"] as PackedInt32Array
			n += _vlen(l.size() / 2)
			for k in range(0, l.size(), 2):
				n += _vlen((l[k] << 3) | l[k + 1])
		if t.has("placed"):
			var l := t["placed"] as PackedInt32Array
			n += _vlen(l.size() / 4)
			for k in range(0, l.size(), 4):
				n += _vlen(l[k]) + 3
		if t.has("items"):
			var l := t["items"] as Array
			n += _vlen(l.size())
			for pair: Array in l:
				n += _vlen(pair[0] as int) + 1 + (pair[1] as String).length()
		if t.has("painted"):
			var l := t["painted"] as PackedInt32Array
			n += _vlen(l.size() / 2)
			for k in range(0, l.size(), 2):
				n += _vlen(l[k]) + 1
		if t.has("grow"):
			var gr := t["grow"] as Array
			for k in 3:
				var v := gr[k] as Vector3i
				n += _zlen(v.x) + _zlen(v.y) + _zlen(v.z)
		if t.has("anchor"):
			n += _zlen(t["anchor"] as int)
	var splits := batch.get("splits", []) as Array
	n += _vlen(splits.size())
	for s: Dictionary in splits:
		n += _vlen(s["ordinal"] as int) + 2 + 1
		if s.has("lin_vel"):
			n += 24   # two vec3 of float32
	return n
