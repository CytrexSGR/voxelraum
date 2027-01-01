extends SceneTree
## What an exported game needs from the project (tools/export_game.sh): the version, the presets' exclusions, the native
## libraries of both platforms, the baked tile arrays, and no developer-only process or button in a build.
## Run: tools/slot_godot.sh --headless --path . --script tests/test_export.gd

var _failed := 0


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	var version := str(ProjectSettings.get_setting("application/config/version", ""))
	_check("config/version is major.minor.patch", version.split(".").size() == 3, "'%s'" % version)
	var icon := str(ProjectSettings.get_setting("application/config/icon", ""))
	_check("config/icon exists", icon != "" and ResourceLoader.exists(icon), "'%s'" % icon)
	_test_presets()
	_test_native_libraries()
	_test_tile_bake()
	_test_build_guards()
	quit(1 if _failed > 0 else 0)


func _test_presets() -> void:
	var cfg := ConfigFile.new()
	_check("export_presets.cfg loads", cfg.load("res://export_presets.cfg") == OK)
	var names: Array[String] = []
	for section in cfg.get_sections():
		if section.ends_with(".options"):
			continue
		names.append(str(cfg.get_value(section, "name", "")))
		var excluded := str(cfg.get_value(section, "exclude_filter", ""))
		for dir: String in ["tests", "docs", "agents", "tools", "addons", "gdharness", "native"]:
			_check("%s leaves out %s" % [section, dir], (dir + "/*") in excluded, excluded)
		for pattern: String in ["*.json", "*.vxbp", "*.bin", "data/world/fleet/*.vxh", "data/world/fleet/*.skin"]:
			_check("%s packs %s" % [section, pattern], pattern in str(cfg.get_value(section, "include_filter", "")))
		for key in cfg.get_section_keys(section + ".options"):
			var secret := key.contains("password") or key.contains("encryption") or key.contains("identity")
			_check("%s holds no secret in %s" % [section, key], not secret or str(cfg.get_value(section + ".options", key)) == "")
	_check("presets Linux and Windows", names == ["Linux", "Windows"], str(names))


func _test_native_libraries() -> void:
	var cfg := ConfigFile.new()
	_check("voxelcore.gdextension loads", cfg.load("res://bin/voxelcore.gdextension") == OK)
	for key: String in ["linux.x86_64", "windows.x86_64"]:
		var path := str(cfg.get_value("libraries", key, ""))
		_check("native library for %s is in the tree" % key, path != "" and FileAccess.file_exists(path), "'%s'" % path)


## A release template cannot compress images (Image.compress is editor only): a build loads the tile arrays baked by the
## export instead of the PNG tiles. The bake must hold exactly what the project builds from the tiles.
func _test_tile_bake() -> void:
	var path := "user://tile_arrays_test.bin"
	_check("tile arrays bake", TileLibrary.bake(path) == OK)
	var fresh := TileLibrary.images_from_tiles()
	var baked := TileLibrary.read_baked(path)
	_check("baked file reads back", not baked.is_empty())
	if baked.is_empty():
		return
	for key: String in ["albedo", "emission"]:
		var want: Array[Image] = fresh[key]
		var got: Array[Image] = baked[key]
		var differ := 0
		for layer in mini(want.size(), got.size()):
			if want[layer].get_format() != got[layer].get_format() or want[layer].get_size() != got[layer].get_size() \
					or want[layer].get_data() != got[layer].get_data():
				differ += 1
		_check("baked %s equals the tiles" % key, got.size() == TileLibrary.LAYER_COUNT and want.size() == got.size() and differ == 0,
			"%d layers, %d differ" % [got.size(), differ])
	var has := fresh["has"] as PackedByteArray
	_check("baked file knows which tiles exist", (baked["has"] as PackedByteArray) == has and has.count(1) > 100)
	_check("a damaged file reads as nothing", TileLibrary.read_baked("res://project.godot").is_empty())
	DirAccess.remove_absolute(path)


## In a build (feature "template") there is no project folder: nothing may start a script from the working folder.
func _test_build_guards() -> void:
	_check("no lasting-world script in a build", StartScreen.world_script(true) == "", StartScreen.world_script(true))
	_check("no faction-head process in a build", not HeadsPlayer.wanted(true))
	_check("lasting world still known from the project folder",
		OS.get_name() != "Linux" or FileAccess.file_exists(StartScreen.world_script()), StartScreen.world_script())
