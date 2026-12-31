class_name FactionKits
## Registry of the faction kits: world (rock and ore), player, pirate, plus every other kit file in
## data/factions/ by its `id` (shipwrights 3, cranefolk 4, salvagers 5, lumen 6).

const WORLD := 0
const PLAYER := 1
const PIRATE := 2
## Number of built-in kits (ids 0-2); further kits come from the folder, see `all_ids`.
const COUNT := 3
const DIR := "res://data/factions/"
const PATHS: Array[String] = [
	"res://data/factions/world.tres", "res://data/factions/player.tres", "res://data/factions/pirate.tres",
]

static var _kits: Dictionary = {}   # id -> FactionKit
static var _ids: Array[int] = []


static func _load_all() -> void:
	if not _kits.is_empty():
		return
	for p in PATHS:
		var k := load(p) as FactionKit
		_kits[k.id] = k
	var files := PackedStringArray()
	for f in ResourceLoader.list_directory(DIR):
		var name := f.trim_suffix("/")
		# Exported projects list the remapped name; strip it to the plain .tres path.
		name = name.trim_suffix(".remap")
		if name.ends_with(".tres") and not PATHS.has(DIR + name):
			files.append(name)
	files.sort()
	for f in files:
		var k := load(DIR + f) as FactionKit
		if k != null and not _kits.has(k.id):
			_kits[k.id] = k
	var ids: Array[int] = []
	for id: int in _kits.keys():
		ids.append(id)
	ids.sort()
	_ids = ids


## The kit of `id`; unknown ids give the world kit. Loaded once.
static func get_kit(id: int) -> FactionKit:
	_load_all()
	if _kits.has(id):
		return _kits[id] as FactionKit
	return _kits[WORLD] as FactionKit


## Every kit id, ascending (built-ins first, then the folder's kits).
static func all_ids() -> Array[int]:
	_load_all()
	return _ids.duplicate()


## Kit id whose file is named `name` (the kit's `display_name` lower-cased), -1 when none.
static func id_by_name(name: String) -> int:
	_load_all()
	for id in _ids:
		if (_kits[id] as FactionKit).display_name.to_lower() == name.to_lower():
			return id
	return -1


## After a switch of the look: the mesh materials (mounts, props) take the surface of the level, in place.
static func refresh_materials() -> void:
	for id: int in _kits:
		(_kits[id] as FactionKit).refresh_materials()
