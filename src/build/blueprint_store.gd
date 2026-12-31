class_name BlueprintStore
extends RefCounted
## Blueprint files: a VoxelClip as JSON (`clip.to_dict()` plus "saved" unix time) under `user://blueprints/`,
## read-only examples under `res://data/blueprints/`. Nothing here throws on bad files: they are skipped
## in `list` and answer null from `load_clip` (docs/plan-build-2.md, P4).

const USER_DIR := "user://blueprints/"
const EXAMPLE_DIR := "res://data/blueprints/"
const EXT := ".vxbp"
const MAX_FILE_BYTES := 8 * 1024 * 1024
const MAX_SLUG := 40
## The classes of the starting designs (tools/make_start_designs.gd) in the order they are listed.
const CLASS_ORDER: Array[String] = ["fighter", "miner", "corvette", "tug", "freighter", "frigate", "cruiser", "capital"]

## Tests: user files go to this directory, examples are read from its `examples/` subfolder.
static var dir_override := ""

## World 1: a Callable returning Array[Dictionary] of `{"path": String, "faction": String, "name": String (optional)}`
## (see `owned_faction_blueprints`). `list` appends those files read-only, marked with their faction.
## BuildMode.set_state installs it. Unset = nothing extra.
static var extra_sources: Callable = Callable()

## "saved" outside this range is a hand-edited value and counts as 0 (unknown).
const MAX_SAVED := 4102444800  # 2100-01-01
const _BASE64 := "^[A-Za-z0-9+/]*={0,2}$"
## path|mtime|length -> {"cells", "size"}: `list()` decodes a file only the first time it changes. For read-only files the
## whole entry is kept too ("entry"), so they are not even read again.
static var _meta_cache: Dictionary = {}
static var _b64: RegEx = null


static func user_dir() -> String:
	return USER_DIR if dir_override == "" else _slashed(dir_override)


static func example_dir() -> String:
	return EXAMPLE_DIR if dir_override == "" else _slashed(dir_override) + "examples/"


static func _slashed(dir: String) -> String:
	return dir if dir.ends_with("/") else dir + "/"


## File-name stem: lowercase a-z 0-9 _ -, other characters become "_", runs collapsed, at most 40 characters,
## never empty.
static func slug(name: String) -> String:
	var out := ""
	for ch in name.to_lower():
		var ok := (ch >= "a" and ch <= "z") or (ch >= "0" and ch <= "9") or ch == "-" or ch == "_"
		var c: String = ch if ok else "_"
		if c == "_" and out.ends_with("_"):
			continue
		out += c
	out = out.lstrip("_").rstrip("_")
	if out.length() > MAX_SLUG:
		out = out.substr(0, MAX_SLUG).rstrip("_")
	return out if out != "" else "blueprint"


## Writes `clip` as `<slug(name)>.vxbp` into the user directory (overwrites). The clip itself is not changed.
static func save(clip: VoxelClip, name: String) -> Error:
	if clip == null or clip.count() == 0:
		return ERR_INVALID_DATA
	var dir := user_dir()
	var err := DirAccess.make_dir_recursive_absolute(dir)
	if err != OK:
		return err
	var d := clip.to_dict()
	d["name"] = name.strip_edges() if name.strip_edges() != "" else "Blueprint"
	d["saved"] = int(Time.get_unix_time_from_system())
	var f := FileAccess.open(dir.path_join(slug(name) + EXT), FileAccess.WRITE)
	if f == null:
		return FileAccess.get_open_error()
	f.store_string(JSON.stringify(d))
	f.close()
	return OK


## {"name", "path", "cells", "size", "saved", "example"}: user files newest first, then the examples: starting designs by
## class and name (they say "class", "length_m", "blocks" and the yard "level" too), then the rest by name.
## Unreadable files are left out.
static func list() -> Array[Dictionary]:
	var users := _scan(user_dir(), false)
	users.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if a["saved"] != b["saved"]:
			return (a["saved"] as int) > (b["saved"] as int)
		return (a["name"] as String) < (b["name"] as String))
	var examples := _scan(example_dir(), true)
	examples.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var ra := _rank(a)
		var rb := _rank(b)
		return ra < rb if ra != rb else (a["name"] as String) < (b["name"] as String))
	var out: Array[Dictionary] = []
	out.append_array(users)
	out.append_array(examples)
	out.append_array(_extras())
	return out


static func _rank(e: Dictionary) -> int:
	var at := CLASS_ORDER.find(str(e.get("class", "")))
	return at if at >= 0 else CLASS_ORDER.size()


## The heading a listed entry stands under: its class for a starting design, one for the other examples, "" for his own and
## for designs of a faction.
static func heading_of(e: Dictionary) -> String:
	if not e.has("class"):
		return "Other examples" if (e.get("example", false) as bool) and not e.has("faction") else ""
	return "Starting designs: %s" % ShipClasses.get_def(e["class"] as String).display_name


## Faction blueprints from `extra_sources`: read-only like examples, with a "faction" display name, sorted
## by faction and name. A source that returns garbage or lists unreadable files adds nothing.
static func _extras() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if not extra_sources.is_valid():
		return out
	var got: Variant = extra_sources.call()
	if not (got is Array):
		return out
	for v: Variant in got as Array:
		if not (v is Dictionary):
			continue
		var src := v as Dictionary
		var path := str(src.get("path", ""))
		if path == "":
			continue
		var e := _entry_of(path, true)
		if e.is_empty():
			continue
		e["faction"] = str(src.get("faction", ""))
		if str(src.get("name", "")) != "":
			e["name"] = str(src["name"])
		out.append(e)
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if a["faction"] != b["faction"]:
			return (a["faction"] as String) < (b["faction"] as String)
		return (a["name"] as String) < (b["name"] as String))
	return out


## The blueprints `gs` owns (bought at a shipyard or outpost) as `extra_sources` entries: for every
## "blueprint" unlock row of a faction whose `ref` is in `gs.owned_blueprints` (as "ref" or "faction/ref"),
## the file `<blueprint_dir><ref>.vxbp`. `factions` defaults to the registry.
static func owned_faction_blueprints(gs: GameState, factions: Array[FactionDef] = []) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if gs == null:
		return out
	var fs := factions if not factions.is_empty() else Factions.all()
	var seen := {}
	for f in fs:
		if f.blueprint_dir == "":
			continue
		var refs: Array[String] = []
		# Bought: "blueprint" unlock rows, owned as "ref" or "faction/ref".
		for row in f.unlocks:
			if (row["kind"] as String) == "blueprint":
				var ref := row["ref"] as String
				if gs.owned_blueprints.has(ref) or gs.owned_blueprints.has(f.id + "/" + ref):
					refs.append(ref)
		# Recovered from wreck scans: any owned "faction/name" entry (no unlock row needed).
		for owned in gs.owned_blueprints:
			if owned.begins_with(f.id + "/") and not refs.has(owned.substr(f.id.length() + 1)):
				refs.append(owned.substr(f.id.length() + 1))
		for ref in refs:
			var path := _slashed(f.blueprint_dir) + ref + EXT
			if seen.has(path):
				continue
			seen[path] = true
			out.append({"path": path, "faction": f.display_name, "name": ref})
	return out


static func _scan(dir: String, example: bool) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if not DirAccess.dir_exists_absolute(dir):
		return out
	for file in DirAccess.get_files_at(dir):
		if not file.ends_with(EXT):
			continue
		var e := _entry_of(dir.path_join(file), example)
		if not e.is_empty():
			out.append(e)
	return out


## The list entry of one file, {} when it is unreadable.
static func _entry_of(path: String, example: bool) -> Dictionary:
	var key := "%s|%d|%d" % [path, FileAccess.get_modified_time(path), FileAccess.get_size(path)] if FileAccess.file_exists(path) else ""
	var meta: Dictionary = _meta_cache.get(key, {}) as Dictionary
	if example and meta.has("entry"):
		return (meta["entry"] as Dictionary).duplicate()
	var d := _read_dict(path)
	if d.is_empty():
		return {}
	if meta.is_empty() and example and CLASS_ORDER.has(str(d.get("class", ""))):
		meta = _stated_meta(d)   # a shipped starting design says it; its blocks are decoded when it is used
		if not meta.is_empty() and key != "":
			_meta_cache[key] = meta
	if meta.is_empty():
		var clip := _clip_of(d)
		if clip == null:
			return {}
		meta = {"cells": clip.count(), "size": clip.size}
		if key != "":
			_meta_cache[key] = meta
	var nm := str(d.get("name", ""))
	var out := {
		"name": nm if nm != "" else path.get_file().get_basename(), "path": path, "cells": meta["cells"],
		"size": meta["size"], "saved": _saved_of(d.get("saved", 0)), "example": example,
	}
	if example and CLASS_ORDER.has(str(d.get("class", ""))):
		out.merge({"class": str(d["class"]), "length_m": _number(d.get("length_m")), "blocks": int(_number(d.get("blocks"))),
			"level": int(_number(d.get("level")))})
	if example and key != "":
		meta["entry"] = out.duplicate()
	return out


## Block count and size as a starting design's file states them, {} when it does not.
static func _stated_meta(d: Dictionary) -> Dictionary:
	var size: Variant = d.get("size")
	var cells := int(_number(d.get("blocks")))
	if not (size is Array) or (size as Array).size() != 3 or cells <= 0:
		return {}
	var a := size as Array
	return {"cells": cells, "size": Vector3i(int(_number(a[0])), int(_number(a[1])), int(_number(a[2])))}


static func _number(v: Variant) -> float:
	return (v as float) if v is int or v is float else 0.0


## A "saved" unix time inside 0..MAX_SAVED, else 0.
static func _saved_of(v: Variant) -> int:
	var f := 0.0
	if v is int:
		f = float(v as int)
	elif v is float:
		f = v as float
	else:
		return 0
	return int(f) if f >= 0.0 and f <= float(MAX_SAVED) else 0


## The clip of a parsed file; null when the data is not clean base64 (checked first: a bad string makes the
## engine print an error) or `VoxelClip.from_dict` refuses it.
static func _clip_of(d: Dictionary) -> VoxelClip:
	var data: Variant = d.get("data", null)
	if not (data is String):
		return null
	if _b64 == null:
		_b64 = RegEx.create_from_string(_BASE64)
	var s := data as String
	if s.length() % 4 != 0 or _b64.search(s) == null:
		return null
	return VoxelClip.from_dict(d)


## The parsed JSON object of a file, {} on any problem. `warn` pushes the reason as a warning.
static func _read_dict(path: String, warn := false) -> Dictionary:
	if not FileAccess.file_exists(path):
		if warn:
			push_warning("Blueprint missing: " + path)
		return {}
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		if warn:
			push_warning("Blueprint not readable: " + path)
		return {}
	if f.get_length() > MAX_FILE_BYTES:
		if warn:
			push_warning("Blueprint too large: " + path)
		return {}
	var json := JSON.new()  # parse() reports errors as a code, parse_string() prints an engine error
	var parsed: Variant = json.data if json.parse(f.get_as_text()) == OK else null
	if not (parsed is Dictionary):
		if warn:
			push_warning("Blueprint is not valid JSON: " + path)
		return {}
	return parsed as Dictionary


## The clip in the file; null on any error (a warning says why), never a crash.
static func load_clip(path: String) -> VoxelClip:
	var d := _read_dict(path, true)
	if d.is_empty():
		return null
	var clip := _clip_of(d)
	if clip == null:
		push_warning("Blueprint rejected (version, size, data or unknown block): " + path)
		return null
	if clip.name == "":
		clip.name = path.get_file().get_basename()
	return clip


## Deletes a user file. Examples and anything outside the user directory are refused.
static func remove(path: String) -> Error:
	var dir := user_dir()
	if not path.begins_with(dir) or path.contains("..") or path.get_base_dir() + "/" != dir or not path.ends_with(EXT):
		return ERR_UNAUTHORIZED
	if not FileAccess.file_exists(path):
		return ERR_FILE_NOT_FOUND
	return DirAccess.remove_absolute(path)
