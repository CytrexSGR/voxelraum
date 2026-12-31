class_name Look
extends RefCounted
## The look of the game and its one switch (docs/plan-look.md). PLAIN is the plain cube look (the old one, and always the one of a
## headless run), REDUCED leaves out what costs the graphics card most, FULL is everything. Game logic never reads the level:
## grid, damage, mass, colliders, picking and saves are the same in all three.

enum Level { PLAIN, REDUCED, FULL }

const NAMES: Array[String] = ["Simple", "Reduced", "Full"]
const PATH := "user://settings.cfg"
## Nodes in this group get `look_changed()` after a switch (Main does the world, its own children do nothing by themselves).
const GROUP := &"look"

## Read from worker threads: only `boot` and `set_level` write it, on the main thread. A mesh job keeps the value of its snapshot
## (`MeshSnap.look`), so a switch while jobs run never mixes two mesh formats in one result.
static var level := Level.PLAIN
static var _booted := false


## Reads the level once per process: `--graphics=plain|reduced|full` after `--`, else VOXELRAUM_LOOK, else PLAIN without a screen,
## else the stored setting (FULL when there is none).
static func boot() -> void:
	if _booted:
		return
	_booted = true
	level = _wanted()


static func on() -> bool:
	return level != Level.PLAIN


static func full() -> bool:
	return level == Level.FULL


## Switches at run time and remembers it. The materials change in place, bodies and environment through `look_changed`.
static func set_level(to: int, tree: SceneTree) -> void:
	_booted = true
	if to == level:
		return
	level = to as Level
	var cfg := ConfigFile.new()
	cfg.load(PATH)
	cfg.set_value("graphics", "look", to)
	cfg.save(PATH)
	VoxelBody.refresh_materials()
	FactionKits.refresh_materials()
	tree.call_group(GROUP, "look_changed")


static func _wanted() -> Level:
	var name := OS.get_environment("VOXELRAUM_LOOK")
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--graphics="):
			name = a.substr("--graphics=".length())
	match name:
		"plain":
			return Level.PLAIN
		"reduced":
			return Level.REDUCED
		"full":
			return Level.FULL
	if DisplayServer.get_name() == "headless":
		return Level.PLAIN
	return stored(PATH)


## The level in the settings file at `path`; FULL when there is none, it does not parse or holds no number.
static func stored(path: String) -> Level:
	var cfg := ConfigFile.new()
	if cfg.load(path) != OK:
		return Level.FULL
	var v: Variant = cfg.get_value("graphics", "look", Level.FULL)
	return clampi(v as int, Level.PLAIN, Level.FULL) as Level if v is int else Level.FULL
