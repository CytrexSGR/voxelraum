extends SceneTree
## Prints what the running project can load from res://. tools/export_game.sh runs it once on the project folder and once
## on the exported package (`--main-pack`, editor binary, script from outside the package) and compares the lines: a data
## file the export lost shows up as a smaller count, a developer folder or addon that slipped in as `dev ... present`.

const DEV_DIRS: Array[String] = ["tests", "tools", "docs", "agents", "native", "addons", "gdharness", "assets/source"]
const Maps := preload("res://src/look/surface_maps.gd")   # has no class_name


func _initialize() -> void:
	_say("tile_layers", str(TileLibrary.albedo().get_layers()) + "/" + str(TileLibrary.emission().get_layers()))
	var layers: Array[String] = []   # which layer every role of every sheet points at
	for sheet in TileLibrary.SHEETS:
		for role in Roles.FACTION_ROLES + TileLibrary.WORLD_LAYERS + TileLibrary.ORE_LAYERS:
			layers.append(str(TileLibrary.layer_of(sheet, role)))
	_say("tile_roles", ",".join(layers).md5_text())
	_say("surface_maps", "unreadable" if Maps.read(Maps.PATH).is_empty() else "ok")
	_say("factions", str(Factions.all().size()))
	_say("ship_classes", str(ShipClasses.all().size()))
	_say("weapons", str(Weapons.all().size()))
	_say("blueprints", str(BlueprintStore.list().size()))
	_say("fleet", str(FleetLibrary.load_index().size()))
	_say("faction_kits", str(FactionKits.all_ids().size()))
	var models := 0
	for id in PartModels.ids():
		if PartModels.get_model(id) != null:
			models += 1
	_say("part_models", str(models))
	_say("lab_scenarios", str(LabScenario.ids().size()))
	_say("data_files", str(_count("res://data")))
	_say("version", str(ProjectSettings.get_setting("application/config/version", "")))
	if OS.get_cmdline_user_args().has("--packed"):
		for dir in DEV_DIRS:
			if DirAccess.dir_exists_absolute("res://" + dir):
				print("PROBE dev ", dir, " present")
		for property: Dictionary in ProjectSettings.get_property_list():
			var setting: String = property["name"]
			if setting.begins_with("autoload/"):
				print("PROBE dev ", setting, " present")
	quit(0)


func _say(key: String, value: String) -> void:
	print("PROBE ", key, "=", value)


## Loadable data files below `dir`: exports rename text resources to "x.tres.remap" and imports to "x.import".
func _count(dir: String) -> int:
	var names: Dictionary[String, bool] = {}
	for f in DirAccess.get_files_at(dir):
		var n := f.trim_suffix(".remap").trim_suffix(".import")
		if not n.ends_with(".uid") and not n.ends_with(".md"):
			names[n] = true
	var out := names.size()
	for d in DirAccess.get_directories_at(dir):
		out += _count(dir.path_join(d))
	return out
