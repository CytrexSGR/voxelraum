extends SceneTree
## Loads every .gd under src/, tests/ and tools/ so the parser reports errors (strict typing
## warnings are errors, see project.godot). Exit code 1 if any script fails to load.


const SELF := "res://tools/check_scripts.gd"


func _initialize() -> void:
	var failed: int = 0
	var count: int = 0
	for dir: String in ["res://src", "res://tests", "res://tools"]:
		for path: String in _collect(dir):
			if path == SELF:
				continue   # reloading the running script (CACHE_MODE_IGNORE) crashes the engine; it is parsed by running
			count += 1
			var res: Resource = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
			if res == null:
				failed += 1
				print("CHECK FAIL ", path)
	print("CHECK scripts=", count, " failed=", failed)
	quit(1 if failed > 0 else 0)


func _collect(dir: String) -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	for f: String in DirAccess.get_files_at(dir):
		if f.ends_with(".gd"):
			out.append(dir.path_join(f))
	for d: String in DirAccess.get_directories_at(dir):
		out.append_array(_collect(dir.path_join(d)))
	return out
