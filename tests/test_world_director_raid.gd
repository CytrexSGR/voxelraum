extends SceneTree
## F4: the real RaidDirector next to a real WorldDirector in a real Main. Pirate home raids keep today's timing and wave
## numbers with the director running (same RAID_WARNING / RAID_WAVE signals on the same physics frames as with
## `sim_enabled = false`) and the director records each raid phase once.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --path . --script tests/test_world_director_raid.gd

## Counts what the director reports about home raids.
class CountSim extends FactionSim:
	var notes: Array[String] = []

	func note_home_raid(raid_index: int, size: int, phase: String, _result: Dictionary) -> Array[Dictionary]:
		notes.append("%s:%d:%d" % [phase, raid_index, size])
		return [] as Array[Dictionary]

const FRAMES := 420

var _failed := 0


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	StartScreen.shown = true
	_run.call_deferred()


func _run() -> void:
	await process_frame
	Settings.boot(false)
	Settings.raid_pace = "often"
	var t := Tuning.g()
	t.raid_first_time = 2.0
	t.raid_warn_time = 1.0
	t.raid_interval = 2.0
	var off := await _boot_and_run(false)
	var on := await _boot_and_run(true)
	var lines_off: Array = off["lines"]
	var lines_on: Array = on["lines"]
	_check("the raid director warned and spawned a wave in the window", lines_off.size() >= 2, str(lines_off))
	_check("with the director running: same RAID_WARNING / RAID_WAVE lines on the same frames as without it",
			lines_on == lines_off, "%s vs %s" % [lines_on, lines_off])
	_check("the director was really running in the second game", on["director_enabled"] == true)
	var notes: Array = on["notes"]
	var warns := 0
	for n: String in notes:
		if n.begins_with("warn:"):
			warns += 1
	_check("each warned raid is recorded exactly once", warns == (lines_on.filter(func(l: String) -> bool: return l.begins_with("W")).size()),
			str(notes))
	var waves := lines_on.filter(func(l: String) -> bool: return l.begins_with("V 0")).size()
	_check("raid 0 spawned its wave in the window", waves == 1, str(lines_on))
	_check("the wave of raid 0 is recorded exactly once", notes.count("live:0:%d" % RaidDirector.wave_size(0)) == 1, str(notes))
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _boot_and_run(sim_on: bool) -> Dictionary:
	Tuning.g().sim_enabled = sim_on
	var m := (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(m)
	await physics_frame
	await physics_frame
	var csim := CountSim.new()
	var real := m.state.sim
	csim.galaxy = real.galaxy
	csim.seed = real.seed
	csim.factions = real.factions
	csim.records = real.records
	csim.relations = real.relations
	m.state.sim = csim
	m.director.sim = csim
	var lines: Array = []
	var start := Engine.get_physics_frames()
	m.raid.warning_started.connect(func(i: int, n: int, _s: float) -> void:
		lines.append("W %d %d @%d" % [i, n, Engine.get_physics_frames() - start]))
	m.raid.wave_spawned.connect(func(i: int, ships: Array[Ship]) -> void:
		lines.append("V %d %d @%d" % [i, ships.size(), Engine.get_physics_frames() - start]))
	for i in FRAMES:
		await physics_frame
	var out := {"lines": lines, "notes": csim.notes, "director_enabled": m.director.enabled}
	m.queue_free()
	await process_frame
	await process_frame
	return out
