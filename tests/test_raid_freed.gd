extends SceneTree
## A raider can leave the world before its entry leaves the director's list (the station falls, the system is torn down).
## Asking for the raiders then must skip it: a cast of a freed object is a script error and ends the function.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_raid_freed.gd

var _failed := 0


func _check(name: String, ok: bool, reason := "") -> void:
	print(("PASS " + name) if ok else ("FAIL %s: %s" % [name, reason]))
	_failed += 0 if ok else 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _run() -> void:
	await process_frame
	var director := RaidDirector.new()
	var gone := Ship.new()
	var here := Ship.new()
	var entries: Array[Dictionary] = [{"ship": gone, "ai": null, "class": 0}, {"ship": here, "ai": null, "class": 0}]
	director.set("_entries", entries)
	_check("both raiders are listed", director.raiders().size() == 2, str(director.raiders()))
	gone.free()
	var left := director.raiders()
	_check("a freed raider is skipped, the other one stays", left.size() == 1 and left[0] == here, str(left))
	here.free()
	director.free()
	print("failed: %d" % _failed)
	quit(1 if _failed > 0 else 0)
