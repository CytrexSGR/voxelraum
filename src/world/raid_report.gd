class_name RaidReport
extends RefCounted
## What a raid did to the home station, as plain data (plan Builder 1, P6). A report is one JSON-clean Dictionary, made by
## `RaidLog` (live: from signals and a grid snapshot; away: from the `RaidSim` result and the grid when the player is back).
## This file holds the pure parts: the grid diff, the loss by area, the repair price, the text and the round trip through a
## save. Fields:
##   "siege" (faction id of a faction siege, whose "raid_index" is its event id; "" for a pirate raid),
##   "v", "raid_index", "where" ("live" | "away"), "time" (game time at the end), "pending" (away raid not applied yet)
##   "force" {class: n}, "strength", "ships", "outcome" ("repelled" | "raided" | "station_lost" | "interrupted"), "win"
##   "seconds", "killed", "escaped", "survivors", "kills_player", "kills_other", "kills_exact" (false away: shared out)
##   "turrets" [{"cell": [x, y, z], "weapon", "kills", "lost"}]
##   "lost" {"total", "by_area" {area: cells}, "by_block" {block id: cells}}, "exact" (false: counted, not diffed)
##   "repair" {"cost" {item: units}, "cr"}: what rebuilding every lost cell costs (`Economy.cost_of` per cell: a lost anchor
##   pays its module once, fillers of that module are free; filler cells lost while their anchor still stands pay their share
##   of the anchor's cost, one footprint cell = 1/footprint of it, the split `build_mode` uses for refunds),
##   "stolen" {"blocks", "goods" {item: units}}, "text".
##   "fix", "fix_raw", "fix_n": the lost cells with what they held (id, orientation or piece code plus `PIECE_STOOD`, paint), packed (`fix_pack`), what the
##   repair button rebuilds (P6b, `RaidRepair`); "fix_n" is the number of cells still to rebuild, "repaired" how many the
##   button put back so far.

const VERSION := 1
const MAX_KEPT := 5
## Areas of the station, in the order the report lists them.
const AREAS: Array[String] = ["core", "turrets", "modules", "hull", "other"]
const AREA_NAME := {"core": "core", "turrets": "turrets", "modules": "modules", "hull": "hull", "other": "other"}
## Chunk of the byte compare in `diff`: equal chunks cost one memcmp, only different ones are walked cell by cell.
const CHUNK := 4096
## Compression of the grid snapshot and of the fix record (fast, and a station is mostly empty padding and equal bytes).
const PACK := FileAccess.COMPRESSION_ZSTD
## On the orientation byte of a fix record, above every piece code: a block of this cell's large piece outlived the raid.
## When none stands later, the player took the piece down and `RaidRepair` leaves it (docs/plan-parts.md, rule 9).
const PIECE_STOOD := 128

static var _area := PackedByteArray()


static func _ensure_areas() -> void:
	if not _area.is_empty():
		return
	_area.resize(256)
	_area.fill(AREAS.size() - 1)
	for id in Blocks.COUNT:
		_area[id] = _classify(id)


static func _classify(id: int) -> int:
	if id == Blocks.CORE:
		return 0
	if id == Blocks.TURRET or id == Blocks.TURRET_BASE or id == Blocks.HEAVY_BASE or Weapons.is_weapon(id):
		return 1
	if Modules.is_anchor(id) or Modules.is_filler(id):
		return 2
	if id != Blocks.AIR and Blocks.CLASS[id] == Blocks.CLASS_HULL:
		return 3
	return 4


## Area of block id `id`: "core", "turrets" (weapon anchors and their sockets), "modules" (every other module and filler),
## "hull" (hull-class blocks: hull, armour, glass, fittings), "other".
static func area_of(id: int) -> String:
	_ensure_areas()
	return AREAS[_area[id & 255]]


# --- grid diff ----------------------------------------------------------------------------------

## A copy of the grid of `body` for `diff` and for the repair ({} for no body): cells, orientations and paint, packed in one
## zstd blob (the starter station, 56 x 32 x 45 padded to 92 684 cells per plane, is 278 KB raw and 2 KB packed, 0.15 ms).
## Fields: "blob", "n" (cells per plane), "sx", "sy", "sz", "origin" (body.origin_offset), "off" (the shift to the stable frame
## of `BuildUndo`), "bytes" (size of the blob).
static func snapshot(body: VoxelBody) -> Dictionary:
	if body == null or not is_instance_valid(body) or body.grid == null:
		return {}
	var g := body.grid
	var raw := g.cells.duplicate()
	raw.append_array(g.rot)
	raw.append_array(g.paint)
	var blob := raw.compress(PACK)
	return {"blob": blob, "n": g.cells.size(), "sx": g.sx, "sy": g.sy, "sz": g.sz, "origin": body.origin_offset,
			"off": BuildUndo.offset_of(body), "bytes": blob.size(), "items": g.items.duplicate(),
			"taken": body.items_taken.size()}


## The three planes of a snapshot: {"cells", "rot", "paint"}.
static func planes(snap: Dictionary) -> Dictionary:
	var n := snap["n"] as int
	var raw := (snap["blob"] as PackedByteArray).decompress(n * 3, PACK)
	return {"cells": raw.slice(0, n), "rot": raw.slice(n, n * 2), "paint": raw.slice(n * 2, n * 3)}


## Cells of the snapshot that are empty in `body` now: {"exact", "idx" (padded grid indices), "ids" (their block ids, same order), "stood" (1 per lost cell of a large piece of which a block still stands),
## "counts" {id: n}, "part" {anchor id: n}}: "part" counts the lost filler cells whose module anchor still stands, by anchor id
## (they pay a share of the anchor in `price`; a filler lost with its anchor is free). A body that is gone lost everything. A grid that changed its size or origin (the body grew) cannot be
## compared cell by cell: "exact" is false, "idx" and "ids" are empty and "counts" is the per-id loss of the cell counts.
static func diff(snap: Dictionary, body: VoxelBody) -> Dictionary:
	var out := {"exact": true, "idx": PackedInt32Array(), "ids": PackedByteArray(), "counts": {}, "part": {}, "part_of": PackedByteArray(),
			"stood": PackedByteArray()}
	if snap.is_empty():
		return out
	var pl := planes(snap)
	var before := pl["cells"] as PackedByteArray
	var alive := body != null and is_instance_valid(body) and body.grid != null
	var after := PackedByteArray()
	if alive:
		var g := body.grid
		var same := g.sx == (snap["sx"] as int) and g.sy == (snap["sy"] as int) and g.sz == (snap["sz"] as int) \
				and body.origin_offset.is_equal_approx(snap["origin"] as Vector3) and g.cells.size() == before.size()
		if not same:
			out["exact"] = false
			out["counts"] = _count_diff(before, g.cells)
			return out
		after = g.cells
	else:
		after.resize(before.size())
	var idx := PackedInt32Array()
	var ids := PackedByteArray()
	var part_of := PackedByteArray()
	var stood := PackedByteArray()
	var seen := {}  # [low, id, size] -> 1 while a block of that piece stands
	var rot := pl["rot"] as PackedByteArray
	var counts := {}
	var part := {}
	var shell: VoxelGrid = null
	var n := before.size()
	var a := 0
	while a < n:
		var b := mini(a + CHUNK, n)
		if before.slice(a, b) != after.slice(a, b):
			for i in range(a, b):
				var o := before[i]
				if o != 0 and after[i] == 0:
					idx.append(i)
					ids.append(o)
					counts[o] = (counts.get(o, 0) as int) + 1
					var pid := 0
					if alive and Modules.is_filler(o):
						if shell == null:
							shell = _shell(snap, pl)
						pid = _standing_anchor(shell, i, after)
					part_of.append(pid)
					var up := 0
					if alive and rot[i] != 0 and Pieces.takes(o):
						var key := [body.grid.coords(i) - Pieces.offset_of(rot[i]), o, Pieces.size_of(rot[i])]
						if not seen.has(key):
							seen[key] = 1 if Pieces.stands(body.grid, key[0] as Vector3i, o, key[2] as int) else 0
						up = seen[key] as int
					stood.append(up)
					if pid != 0:
						part[pid] = (part.get(pid, 0) as int) + 1
		a = b
	out["idx"] = idx
	out["ids"] = ids
	out["items"] = _lost_items(snap, body if alive else null, idx)
	out["counts"] = counts
	out["part"] = part
	out["part_of"] = part_of
	out["stood"] = stood
	return out


## The items that were on lost cells, {padded index: id}. One taken off by hand since the snapshot is not lost.
@warning_ignore("integer_division")
static func _lost_items(snap: Dictionary, body: VoxelBody, idx: PackedInt32Array) -> Dictionary:
	var out := {}
	var items := snap.get("items", {}) as Dictionary
	if items.is_empty():
		return out
	var px := (snap["sx"] as int) + 2
	var py := (snap["sy"] as int) + 2
	var taken := {}
	if body != null:
		for k in range(snap["taken"] as int, body.items_taken.size()):
			taken[body.items_taken[k]] = true
	for i in idx:
		var c := Vector3i(i % px - 1, (i / px) % py - 1, i / (px * py) - 1)
		if items.has(c) and not taken.has(c + (snap["off"] as Vector3i)):
			out[i] = items[c]
	return out


## The snapshot as a grid `Modules.find_anchor` can walk (cells and orientations only).
static func _shell(snap: Dictionary, pl: Dictionary) -> VoxelGrid:
	var g := VoxelGrid.new(snap["sx"] as int, snap["sy"] as int, snap["sz"] as int)
	g.cells = pl["cells"] as PackedByteArray
	g.rot = pl["rot"] as PackedByteArray
	return g


## Block id of the anchor of the module that filler cell `i` (padded index) belonged to in `shell`, when that anchor is
## still there in `after`; 0 when the anchor is gone too (or there was none).
static func _standing_anchor(shell: VoxelGrid, i: int, after: PackedByteArray) -> int:
	var an := Modules.find_anchor(shell, shell.coords(i))
	if an == Modules.NONE:
		return 0
	var ai := shell.index(an.x, an.y, an.z)
	return shell.cells[ai] if after[ai] == shell.cells[ai] else 0


static func _count_diff(before: PackedByteArray, after: PackedByteArray) -> Dictionary:
	var counts := {}
	for id in range(1, Blocks.COUNT):
		var d := before.count(id) - after.count(id)
		if d > 0:
			counts[id] = d
	return counts


# --- fix record (what the repair button rebuilds) ------------------------------------------------

## What of the lost cells of `d` (a `diff` of `snap`) a repair needs, as the report fields {"fix", "fix_raw", "fix_n"}: per
## cell the position in the stable frame of `BuildUndo` (so grid growth after the raid does not move it), the block id, the
## orientation and the paint. `picks` (with `subset`) are indices into d["idx"]: the cells that belong to this report when
## several raids were applied together. Empty fields for a diff that is not exact (the grid changed size) or a station that is gone.
@warning_ignore("integer_division")
static func fix_fields(snap: Dictionary, d: Dictionary, picks := PackedInt32Array(), subset := false) -> Dictionary:
	var none := {"fix": "", "fix_raw": 0, "fix_n": 0}
	if snap.is_empty() or not (d["exact"] as bool):
		return none
	var idx := d["idx"] as PackedInt32Array
	var ids := d["ids"] as PackedByteArray
	var count := picks.size() if subset else idx.size()
	if count == 0:
		return none
	var pl := planes(snap)
	var rot := pl["rot"] as PackedByteArray
	var paint := pl["paint"] as PackedByteArray
	var px := (snap["sx"] as int) + 2
	var py := (snap["sy"] as int) + 2
	var pxy := px * py
	var off := snap["off"] as Vector3i
	var cells := PackedInt32Array()
	cells.resize(count * 3)
	var f_ids := PackedByteArray()
	var f_rots := PackedByteArray()
	var f_paints := PackedByteArray()
	var stood := d["stood"] as PackedByteArray
	f_ids.resize(count)
	f_rots.resize(count)
	f_paints.resize(count)
	for j in count:
		var k := picks[j] if subset else j
		var i := idx[k]
		cells[j * 3] = i % px - 1 + off.x
		cells[j * 3 + 1] = (i / px) % py - 1 + off.y
		cells[j * 3 + 2] = i / pxy - 1 + off.z
		f_ids[j] = ids[k]
		f_rots[j] = rot[i] | (PIECE_STOOD if stood[k] != 0 else 0)
		f_paints[j] = paint[i]
	var out := fix_pack(cells, f_ids, f_rots, f_paints)
	var lost_items := d.get("items", {}) as Dictionary
	var items: Array = []
	for j in count:
		var i := idx[picks[j] if subset else j]
		if lost_items.has(i):
			items.append([cells[j * 3], cells[j * 3 + 1], cells[j * 3 + 2], lost_items[i]])
	if not items.is_empty():
		out["fix_items"] = items
	return out


## The fields {"fix", "fix_raw", "fix_n"} for these cells (flat x, y, z in the stable frame, one id, rotation and paint each).
static func fix_pack(cells: PackedInt32Array, ids: PackedByteArray, rots: PackedByteArray, paints: PackedByteArray) -> Dictionary:
	var n := ids.size()
	if n == 0:
		return {"fix": "", "fix_raw": 0, "fix_n": 0}
	var raw := cells.to_byte_array()
	raw.append_array(ids)
	raw.append_array(rots)
	raw.append_array(paints)
	return {"fix": Marshalls.raw_to_base64(raw.compress(PACK)), "fix_raw": raw.size(), "fix_n": n}


## Counterpart of `fix_pack` for report `r`: {"cells" (flat, stable frame), "ids", "rots", "paints"}, {} when there is none or
## it does not decode.
static func fix_unpack(r: Dictionary) -> Dictionary:
	var text := str(r.get("fix", ""))
	var n := _i(r.get("fix_n"))
	var size := _i(r.get("fix_raw"))
	if text == "" or n <= 0 or size != n * 15:
		return {}
	var raw := Marshalls.base64_to_raw(text).decompress(size, PACK)
	if raw.size() != size:
		return {}
	return {"cells": raw.slice(0, n * 12).to_int32_array(), "ids": raw.slice(n * 12, n * 13), "rots": raw.slice(n * 13, n * 14),
			"paints": raw.slice(n * 14, n * 15)}


## Sets the fix fields of report `r`.
static func set_fix(r: Dictionary, fields: Dictionary) -> void:
	r["fix"] = fields["fix"]
	r["fix_raw"] = fields["fix_raw"]
	r["fix_n"] = fields["fix_n"]
	if fields.has("fix_items"):
		r["fix_items"] = fields["fix_items"]
	else:
		r.erase("fix_items")


## The items the repair list of `r` still owes, {stable cell: id}.
static func fix_items(r: Dictionary) -> Dictionary:
	var out := {}
	for e: Variant in r.get("fix_items", []) as Array:
		var l := e as Array
		if l.size() == 4 and Items.is_item(str(l[3])):
			out[Vector3i(_i(l[0]), _i(l[1]), _i(l[2]))] = str(l[3])
	return out


## Every item the reports still hold, by stable cell; the newest report wins.
static func held_items(reports: Array[Dictionary]) -> Dictionary:
	var out := {}
	for r in reports:
		out.merge(fix_items(r), true)
	return out


## The item at stable cell `at` is back or in the storage: no report hands it out again.
static func drop_item(reports: Array[Dictionary], at: Vector3i) -> void:
	for r in reports:
		if not r.has("fix_items"):
			continue
		r["fix_items"] = (r["fix_items"] as Array).filter(func(e: Variant) -> bool:
			var l := e as Array
			return Vector3i(_i(l[0]), _i(l[1]), _i(l[2])) != at)


# --- loss and price -----------------------------------------------------------------------------

## {"total", "by_area" {area: n}, "by_block" {id as string: n}} of a count per block id. Areas without losses are absent.
static func loss(counts: Dictionary) -> Dictionary:
	var by_area := {}
	var by_block := {}
	var total := 0
	for k: Variant in counts:
		var id := k as int
		var n := counts[k] as int
		total += n
		var a := area_of(id)
		by_area[a] = (by_area.get(a, 0) as int) + n
		by_block[str(id)] = n
	return {"total": total, "by_area": by_area, "by_block": by_block}


## Price of rebuilding `counts` (a count per block id) plus `part` (lost filler cells of modules whose anchor stands, per anchor
## id: each costs 1/footprint of the anchor): {"cost" {item: units}, "cr": value at base prices}.
static func price(counts: Dictionary, part := {}) -> Dictionary:
	var cost := {}
	for k: Variant in counts:
		var c := Economy.cost_of(k as int)
		var n := float(counts[k] as int)
		for item: String in c:
			cost[item] = (cost.get(item, 0.0) as float) + (c[item] as float) * n
	for k: Variant in part:
		var c := Economy.cost_of(k as int)
		var share := float(part[k] as int) / float(maxi(Modules.footprint_ids(k as int).size(), 1))
		for item: String in c:
			cost[item] = (cost.get(item, 0.0) as float) + (c[item] as float) * share
	return {"cost": cost, "cr": Economy.value_cr(cost)}


## A fresh report (all counters zero) for raid `index`.
static func empty(where: String, index: int, force: Dictionary) -> Dictionary:
	var r := {"v": VERSION, "raid_index": index, "siege": "", "where": where, "time": 0.0, "pending": false,
		"force": force.duplicate(), "strength": RaidBudget.strength(force), "ships": RaidBudget.ships(force),
		"outcome": "repelled", "win": true, "seconds": 0.0, "killed": 0, "escaped": 0, "survivors": 0,
		"kills_player": 0, "kills_other": 0, "kills_exact": where == "live", "turrets": [] as Array,
		"exact": true, "stolen": {"blocks": 0, "goods": {}}, "text": "", "fix": "", "fix_raw": 0, "fix_n": 0, "repaired": 0}
	set_loss(r, {}, true)
	return r


## Writes the losses of `counts` and their repair price into `r` (`part`: see `price`).
static func set_loss(r: Dictionary, counts: Dictionary, exact: bool, part := {}) -> void:
	r["lost"] = loss(counts)
	r["repair"] = price(counts, part)
	r["exact"] = exact


# --- text ---------------------------------------------------------------------------------------

static func _plural(n: int, word: String) -> String:
	return "%d %s%s" % [n, word, "" if n == 1 else "s"]


static func outcome_text(outcome: String) -> String:
	match outcome:
		"repelled":
			return "repelled"
		"raided":
			return "raided"
		"station_lost":
			return "station destroyed"
		"interrupted":
			return "interrupted"
	return outcome


## "Raid 3", or "Cranefolk Combine siege" for a faction siege.
static func title(r: Dictionary) -> String:
	var fid := str(r.get("siege", ""))
	if fid == "":
		return "Raid %d" % ((r["raid_index"] as int) + 1)
	var def := Factions.get_def(fid)
	return "%s siege" % (def.display_name if def != null else fid.capitalize())


## Who came. A siege names every class of its ships, without the pirate strength number.
static func force_text(r: Dictionary) -> String:
	var force := r["force"] as Dictionary
	if force.is_empty():
		return "no ships"
	if str(r.get("siege", "")) == "":
		return RaidBudget.text(force)
	var order: Array[String] = []
	order.assign(RaidBudget.HEAVY)
	for k: Variant in force:
		if not order.has(str(k)):
			order.append(str(k))
	var parts: Array[String] = []
	for c in order:
		var n := force.get(c, 0) as int
		if n > 0:
			parts.append(_plural(n, c))
	return " + ".join(parts)


## "Raid 3 (away): 3 raiders, repelled. 1 turret and 14 blocks lost, repair 30 Steel."
static func summary(r: Dictionary) -> String:
	var lost := r["lost"] as Dictionary
	var turrets_lost := 0
	for t: Variant in r["turrets"] as Array:
		if (t as Dictionary)["lost"] as bool:
			turrets_lost += 1
	var head := "%s (%s): %s, %s." % [title(r), r["where"] as String, force_text(r), outcome_text(r["outcome"] as String)]
	if r["pending"] as bool:
		return head + " Damage is applied when you are back."
	if r["outcome"] == "station_lost":
		return head
	var tail := "%s and %s lost" % [_plural(turrets_lost, "turret"), _plural(lost["total"] as int, "block")]
	var cost := Economy.cost_text((r["repair"] as Dictionary)["cost"] as Dictionary)
	if cost != "":
		tail += ", repair %s" % cost
	var st := r["stolen"] as Dictionary
	if (st["blocks"] as int) > 0:
		tail += ", %s stolen" % _plural(st["blocks"] as int, "block")
	return "%s %s." % [head, tail]


## "hull 10, turrets 4" (areas by size, empty: "none").
static func area_text(lost: Dictionary) -> String:
	var by_area := lost["by_area"] as Dictionary
	var parts: Array[String] = []
	for a in AREAS:
		if by_area.has(a):
			parts.append("%s %d" % [AREA_NAME[a] as String, by_area[a] as int])
	return ", ".join(parts) if not parts.is_empty() else "none"




## One line per weapon, the one with the most kills first: "  Laser M x4: 3 kills, 1 LOST".
static func turret_lines(turrets: Array) -> PackedStringArray:
	var sums := {}   # weapon id -> [turrets, kills, lost]
	for t: Variant in turrets:
		var td := t as Dictionary
		var e := sums.get_or_add(td["weapon"] as String, [0, 0, 0]) as Array
		e[0] = (e[0] as int) + 1
		e[1] = (e[1] as int) + (td["kills"] as int)
		e[2] = (e[2] as int) + (1 if (td["lost"] as bool) else 0)
	var ids: Array = sums.keys()
	ids.sort_custom(func(a: String, b: String) -> bool:
		var ka := (sums[a] as Array)[1] as int
		var kb := (sums[b] as Array)[1] as int
		return ka > kb if ka != kb else a < b)
	var out := PackedStringArray()
	for id: String in ids:
		var e := sums[id] as Array
		var def := Weapons.get_def(id)
		out.append("  %s%s: %s%s" % [def.display_name if def != null else id, " x%d" % (e[0] as int) if (e[0] as int) > 1 else "",
				_plural(e[1] as int, "kill"), ", %d LOST" % (e[2] as int) if (e[2] as int) > 0 else ""])
	return out


## The lines of the report panel, one report in detail.
static func lines(r: Dictionary) -> PackedStringArray:
	var out := PackedStringArray()
	out.append("%s, %s: %s" % [title(r), r["where"] as String, outcome_text(r["outcome"] as String).to_upper()])
	out.append("Came: %s" % force_text(r))
	var fought := "Destroyed %d of %d" % [r["killed"] as int, r["ships"] as int]
	if (r["escaped"] as int) > 0:
		fought += ", %d escaped" % (r["escaped"] as int)
	if (r["survivors"] as int) > 0:
		fought += ", %d left" % (r["survivors"] as int)
	if (r["seconds"] as float) > 0.0:
		fought += " in %d s" % roundi(r["seconds"] as float)
	out.append(fought)
	if r["pending"] as bool:
		out.append("The damage is applied when you are back home.")
	var turrets := r["turrets"] as Array
	if not turrets.is_empty():
		var exact_kills := r["kills_exact"] as bool
		out.append("Turret kills%s:" % ["" if exact_kills else " (shared out, you were away)"])
		out.append_array(turret_lines(turrets))
	if (r["kills_player"] as int) > 0:
		out.append("You shot down %d" % (r["kills_player"] as int))
	if not (r["pending"] as bool):
		var lost := r["lost"] as Dictionary
		var diffed := r["exact"] as bool
		out.append("Blocks lost: %d (%s)%s" % [lost["total"] as int, area_text(lost), "" if diffed else "  (counted, not diffed)"])
		var rep := r["repair"] as Dictionary
		var cost := Economy.cost_text(rep["cost"] as Dictionary)
		out.append("Repair: %s" % ("%s (%d cr)" % [cost, roundi(rep["cr"] as float)] if cost != "" else "nothing"))
		if (r.get("repaired", 0) as int) > 0:
			out.append("Rebuilt with Repair: %s, still to rebuild: %d" % [_plural(r["repaired"] as int, "block"), r.get("fix_n", 0) as int])
	var st := r["stolen"] as Dictionary
	var goods := Economy.cost_text(st["goods"] as Dictionary)
	if (st["blocks"] as int) > 0 or goods != "":
		var s := "Stolen: %s" % _plural(st["blocks"] as int, "block")
		if goods != "":
			s += ", %s" % goods
		out.append(s)
	return out


# --- save ---------------------------------------------------------------------------------------

static func _i(v: Variant) -> int:
	if v is float:
		return roundi(v as float)
	return v as int if v is int else 0


static func _f(v: Variant) -> float:
	if v is int:
		return float(v as int)
	return v as float if v is float else 0.0


static func _ints(v: Variant) -> Dictionary:
	var out := {}
	if v is Dictionary:
		for k: Variant in v as Dictionary:
			out[str(k)] = _i((v as Dictionary)[k])
	return out


static func _floats(v: Variant) -> Dictionary:
	var out := {}
	if v is Dictionary:
		for k: Variant in v as Dictionary:
			out[str(k)] = _f((v as Dictionary)[k])
	return out


## `d` after a round trip through JSON (every number a float, missing keys) as a report with the types of `empty`; {} when `d`
## is no report.
static func normalize(d: Dictionary) -> Dictionary:
	if not d.has("raid_index") or not d.has("where") or not (d.get("force") is Dictionary):
		return {}
	var r := empty(str(d["where"]), _i(d["raid_index"]), _ints(d["force"]))
	r["siege"] = str(d.get("siege", ""))
	r["strength"] = _f(d.get("strength"))
	r["ships"] = _i(d.get("ships"))
	r["time"] = _f(d.get("time"))
	r["pending"] = d.get("pending", false) as bool
	r["outcome"] = str(d.get("outcome", "repelled"))
	r["win"] = d.get("win", true) as bool
	r["seconds"] = _f(d.get("seconds"))
	for k: String in ["killed", "escaped", "survivors", "kills_player", "kills_other"]:
		r[k] = _i(d.get(k))
	r["kills_exact"] = d.get("kills_exact", true) as bool
	var turrets: Array[Dictionary] = []
	for t: Variant in d.get("turrets", []) as Array:
		var td := t as Dictionary
		var c := td.get("cell", [0, 0, 0]) as Array
		turrets.append({"cell": [_i(c[0]), _i(c[1]), _i(c[2])], "weapon": str(td.get("weapon", "")), "kills": _i(td.get("kills")),
				"lost": td.get("lost", false) as bool})
	r["turrets"] = turrets
	var lost := d.get("lost", {}) as Dictionary
	r["lost"] = {"total": _i(lost.get("total")), "by_area": _ints(lost.get("by_area")), "by_block": _ints(lost.get("by_block"))}
	var rep := d.get("repair", {}) as Dictionary
	r["repair"] = {"cost": _floats(rep.get("cost")), "cr": _f(rep.get("cr"))}
	r["exact"] = d.get("exact", true) as bool
	var st := d.get("stolen", {}) as Dictionary
	r["stolen"] = {"blocks": _i(st.get("blocks")), "goods": _floats(st.get("goods"))}
	if d.has("stolen_req"):
		r["stolen_req"] = _i(d["stolen_req"])
	r["text"] = str(d.get("text", ""))
	r["fix"] = str(d.get("fix", ""))
	r["fix_raw"] = _i(d.get("fix_raw"))
	r["fix_n"] = _i(d.get("fix_n"))
	var held := fix_items(d)
	var items: Array = []
	for c: Vector3i in held:
		items.append([c.x, c.y, c.z, held[c]])
	if not items.is_empty():
		r["fix_items"] = items
	r["repaired"] = _i(d.get("repaired"))
	return r
