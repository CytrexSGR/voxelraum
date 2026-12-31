extends SceneTree
## The file bridge between the game and `agents/heads.py` (docs/plan-heads.md, H2), without a model.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --path . --script tests/test_heads_bridge.gd

const DIR := "user://heads_test"
var _failed := 0


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run()


func _write(file: String, text: String) -> void:
	var f := FileAccess.open(DIR.path_join(file), FileAccess.WRITE)
	f.store_string(text)
	f.close()


func _run() -> void:
	await process_frame
	var sim := FactionSim.fresh(Galaxy.generate(1, Factions.all()), Factions.all())
	sim.enable_heads()
	var ctx := {"home_external": true, "player_system": -1, "rep": {}, "pirate_level": 0, "home_defence": {"turrets": 0,
		"turret_cells": [] as Array[Vector3i], "unprotected_share": 1.0, "turret_eq": 0.0, "turret_eq_each": 0.0, "shield": 0.0}}
	while sim.heads.open_ask().is_empty() and sim.t < 7200.0:
		sim.tick(ctx)
	var bridge := HeadsBridge.new()
	bridge.dir = DIR
	bridge.spawn = false
	bridge.heads_of = func() -> FactionHeads: return sim.heads
	root.add_child(bridge)
	bridge.poll()
	var ask: Variant = JSON.parse_string(FileAccess.get_file_as_string(DIR.path_join("ask.json")))
	_check("the open question is written", ask is Dictionary and roundi((ask as Dictionary)["seq"] as float) == roundi(sim.heads.open_ask()["seq"] as float)
		and (ask as Dictionary).has("view") and (ask as Dictionary).has("system"))
	_check("no temp file is left", not FileAccess.file_exists(DIR.path_join("ask.json.tmp")))
	var dropped := func() -> int: return roundi((sim.heads.data["stats"] as Dictionary)["dropped"] as float)
	for text: String in ["not json", "[1,2]", "x".repeat(1024 * 1024), "{\"seq\":999,\"move\":1}"]:
		_write("answer.json", text)
		bridge.poll()
		_check("T4 rubbish (%d bytes) is eaten without effect" % text.length(), not FileAccess.file_exists(DIR.path_join("answer.json"))
			and not sim.heads.open_ask().is_empty())
	_check("only the wrong seq reached the sim", (dropped.call() as int) == 1, str(dropped.call()))
	_write("answer.json", JSON.stringify({"seq": sim.heads.open_ask()["seq"], "move": 1, "why": "", "say": ""}))
	bridge.poll()
	var fid := str(sim.heads.open_ask()["faction"])
	sim.tick(ctx)
	_check("a good answer reaches the sim", sim.heads.fresh(fid))
	# The real process: started with the switch, ended with the node.
	var real := HeadsBridge.new()
	real.dir = DIR
	real.heads_of = func() -> FactionHeads: return null
	root.add_child(real)
	var pid := real.pid
	await create_timer(1.0).timeout
	_check("the process runs", pid > 0 and OS.is_process_running(pid), str(pid))
	real.free()
	await create_timer(1.0).timeout
	_check("and ends with the node", not OS.is_process_running(pid))
	bridge.free()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)
