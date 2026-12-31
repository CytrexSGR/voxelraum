extends SceneTree
## Writes TileLibrary.BAKED from assets/tiles, for the package of an exported game: tools/export_game.sh runs it on its
## staged copy of the project. Run: godot --headless --path <project> --script <this file> (an editor binary).


func _initialize() -> void:
	var err := TileLibrary.bake(TileLibrary.BAKED)
	if err != OK:
		push_error("bake_tile_arrays: failed (%s)" % error_string(err))
		quit(1)
		return
	print("BAKE tile arrays: %d layers, %d without a tile of their own" % [TileLibrary.LAYER_COUNT, TileLibrary.missing.size()])
	quit(0)
