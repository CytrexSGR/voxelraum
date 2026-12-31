class_name Factions
## Registry of the factions: every .tres in `DIR` (or `dir_override` for tests), sorted by id.
## A new faction is a new file (plus its kit file); nothing in code lists them.

const DIR := "res://data/world/factions/"
## Tests point this at a folder with an extra faction; call `reload()` BEFORE setting it. NOTE: a typed static call `Factions.reload()` resolves to the engine's native Script.reload(), which resets ALL static vars (including `dir_override`), not to the function below; the function only runs via `script.call("reload")`. Both clear the cache, so always reload first, then set `dir_override`.
static var dir_override := ""

static var _defs: Array[FactionDef] = []
static var _loaded := false


static func _dir() -> String:
	return dir_override if dir_override != "" else DIR


## Resource file names of `dir` (remap suffix removed in exports).
static func list_tres(dir: String) -> PackedStringArray:
	var out := PackedStringArray()
	var names: PackedStringArray
	if dir.begins_with("res://"):
		names = ResourceLoader.list_directory(dir)
	else:
		names = DirAccess.get_files_at(dir)
	for f in names:
		var n := f.trim_suffix(".remap")
		if n.ends_with(".tres") and not out.has(n):
			out.append(n)
	out.sort()
	return out


static func _load() -> void:
	if _loaded:
		return
	_loaded = true
	_defs.clear()
	var dir := _dir()
	if not dir.ends_with("/"):
		dir += "/"
	for f in list_tres(dir):
		var d := load(dir + f) as FactionDef
		if d != null and d.id != "":
			_defs.append(d)
	_defs.sort_custom(func(a: FactionDef, b: FactionDef) -> bool: return a.id < b.id)


## Every faction incl. pirates, sorted by id.
static func all() -> Array[FactionDef]:
	_load()
	return _defs.duplicate()


## The faction of `id`, null when unknown.
static func get_def(id: String) -> FactionDef:
	_load()
	for d in _defs:
		if d.id == id:
			return d
	return null


## The factions the player can trade and build with (not hostile).
static func builders() -> Array[FactionDef]:
	_load()
	var out: Array[FactionDef] = []
	for d in _defs:
		if not d.hostile:
			out.append(d)
	return out


## The pirates (first hostile faction).
static func pirates() -> FactionDef:
	_load()
	for d in _defs:
		if d.hostile:
			return d
	return null


## Forgets the loaded files (after `dir_override` changed).
static func reload() -> void:
	_loaded = false
	_defs.clear()
