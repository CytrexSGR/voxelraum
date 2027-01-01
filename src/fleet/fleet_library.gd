class_name FleetLibrary
extends RefCounted
## The voxel ship library (data/world/fleet/index.json + one file per ship). JSON files (tools/import_fleet.py) hold the
## shape only: roles map to blocks and the faction kit gives the colour. VXH1 files (.vxh, tools/hulls/recipes_fleet.py)
## hold blocks, paint and shade: a dressed hull of one faction. Function is fitted by `ShipFitter` in both cases.
## Caches are filled by `warm_up()` on the main thread; reads from workers afterwards are safe.

const DIR := "res://data/world/fleet/"
## Role name -> block. The first five are `Roles.ROLE_BY_NAME`; "engine" (nozzle housing) becomes armour.
const BLOCK_BY_ROLE := {"hull": Blocks.HULL, "armor": Blocks.ARMOR, "accent": Blocks.ACCENT, "glow": Blocks.LIGHT,
	"window": Blocks.GLASS, "engine": Blocks.ARMOR}
## Roles enum value (an int in a file) -> block, others read as hull.
const BLOCK_BY_ROLE_INDEX := {Roles.HULL: Blocks.HULL, Roles.ARMOR: Blocks.ARMOR, Roles.ACCENT: Blocks.ACCENT,
	Roles.LIGHT: Blocks.LIGHT, Roles.GLASS: Blocks.GLASS}

## Tests point this at a temp folder (a `user://` or absolute path with an index.json).
static var dir_override := ""

static var _index: Array[Dictionary] = []
static var _loaded := false
static var _grids: Dictionary = {}   # file -> VoxelGrid (template, never handed out)


static func _dir() -> String:
	var d := dir_override if dir_override != "" else DIR
	return d if d.ends_with("/") else d + "/"


## Forgets the caches (tests that change `dir_override`).
static func reset() -> void:
	_index = []
	_loaded = false
	_grids = {}
	SkinSource.clear()


static func load_index() -> Array[Dictionary]:
	if _loaded:
		return _index
	_loaded = true
	_index = []
	var f := FileAccess.open(_dir() + "index.json", FileAccess.READ)
	if f == null:
		return _index
	var parsed: Variant = JSON.parse_string(f.get_as_text())
	if parsed is Array:
		for e: Variant in parsed as Array:
			if e is Dictionary and (e as Dictionary).has("file"):
				_index.append(e as Dictionary)
	return _index


## Entries of `class_id` fielded by `faction_id`: faction-specific first, then "any".
static func entries(class_id: String, faction_id: String) -> Array[Dictionary]:
	var own: Array[Dictionary] = []
	var any: Array[Dictionary] = []
	for e in load_index():
		if (e.get("class", "") as String) != class_id:
			continue
		var facs := e.get("factions", []) as Array
		if facs.has(faction_id):
			own.append(e)
		elif facs.has("any"):
			any.append(e)
	own.append_array(any)
	return own


## The pool `blueprint` draws from: the faction's own entries when it has any, else the "any" entries.
static func preferred(class_id: String, faction_id: String) -> Array[Dictionary]:
	var own: Array[Dictionary] = []
	var any: Array[Dictionary] = []
	for e in load_index():
		if (e.get("class", "") as String) != class_id:
			continue
		var facs := e.get("factions", []) as Array
		if facs.has(faction_id):
			own.append(e)
		elif facs.has("any"):
			any.append(e)
	return own if not own.is_empty() else any


## Loads every library grid on the calling thread.
static func warm_up() -> void:
	for e in load_index():
		_template(e)   # no copy: every batch of ships warms up in a frame
		skin_of(e)


## The fine painted skin of the entry ("skin": a file next to the hull), null when it has none.
static func skin_of(entry: Dictionary) -> SkinSource:
	var skin := entry.get("skin", "") as String
	if skin == "":
		return null
	return SkinSource.of(_dir() + skin, _dir() + (entry.get("file", "") as String))


## The skin of the library entry that names it (saves hold the file name, never a path); null when none does.
static func skin_named(skin: String) -> SkinSource:
	for e in load_index():
		if skin != "" and (e.get("skin", "") as String) == skin:
			return skin_of(e)
	return null


## A fresh copy of the entry's grid (cells as blocks, nose at z = 0); null when the file is missing, unreadable
## or holds no cell (the caller falls back to the generator). The ship is not modified in the cache.
static func load_grid(entry: Dictionary) -> VoxelGrid:
	var t := _template(entry)
	if t == null:
		return null
	return t.grown(Vector3i.ZERO, Vector3i(t.sx, t.sy, t.sz))


## The entry's grid as read from its file, kept for the next one; null when there is none. Never changed.
static func _template(entry: Dictionary) -> VoxelGrid:
	var file := entry.get("file", "") as String
	if not _grids.has(file):
		_grids[file] = _read(_dir() + file)
	return _grids[file] as VoxelGrid


static func _read(path: String) -> VoxelGrid:
	if path.ends_with(".vxh"):
		var read := HullFile.read_path(path)
		var coloured := read.get("grid") as VoxelGrid
		return coloured if coloured != null and coloured.count > 0 else null
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return null
	var parsed: Variant = JSON.parse_string(f.get_as_text())
	if not (parsed is Dictionary):
		return null
	var g := grid_from_dict(parsed as Dictionary)
	return g if g.count > 0 else null


## `{"size": [sx, sy, sz], "cells": [[x, y, z, role], ...]}` -> grid. Unknown roles read as hull, cells outside
## the size are skipped.
static func grid_from_dict(d: Dictionary) -> VoxelGrid:
	var size := d.get("size", [1, 1, 1]) as Array
	var g := VoxelGrid.new(maxi(size[0] as int, 1), maxi(size[1] as int, 1), maxi(size[2] as int, 1))
	for c: Variant in d.get("cells", []) as Array:
		var a := c as Array
		if a.size() < 4:
			continue
		g.set_at(a[0] as int, a[1] as int, a[2] as int, block_of_role(a[3]), _shade(a[0] as int, a[1] as int, a[2] as int))
	return g


## Block of a role value: a name ("hull") or a Roles index.
static func block_of_role(role: Variant) -> int:
	if role is String:
		return BLOCK_BY_ROLE.get(role as String, Blocks.HULL) as int
	if role is int or role is float:
		return BLOCK_BY_ROLE_INDEX.get(int(role as float), Blocks.HULL) as int
	return Blocks.HULL


## Panel shading like `Blueprints._shade`: 3-cell blocks share a value, mirrored about the x centre.
@warning_ignore("integer_division")
static func _shade(x: int, y: int, z: int) -> int:
	var h := ((x / 3) * 73856093) ^ ((y / 3) * 19349663) ^ ((z / 3) * 83492791)
	return 100 + (h & 0xffff) % 57
