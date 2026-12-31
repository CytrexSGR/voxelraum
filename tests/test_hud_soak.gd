extends SceneTree
## HUD soak (docs/plan-builder-1.md P4, "0 error lines"): the real Main with its HUD drawing every frame (headless
## still draws it) while a script covers the paths that used to raise errors: a freed soft target and a freed
## pirate, the leaving-system warning, gates seen from both sides, a spin so every marker passes behind the
## camera. An engine Logger counts every error and script error line. Run:
## godot --audio-driver Dummy --headless --fixed-fps 60 --path . --script tests/test_hud_soak.gd [-- --ticks=18000]
## Default 3600 physics ticks (one game minute); the plan's measurement is `--ticks=18000` (five minutes).

var _failed := 0
var _main: Main
var _log := ErrLog.new()
var _ticks := 3600
var _draws := 0


## Counts engine errors and script errors (warnings are not counted).
class ErrLog extends Logger:
	var n := 0
	var lines: Array[String] = []
	var _mu := Mutex.new()

	func _log_error(function: String, file: String, line: int, code: String, rationale: String, _editor_notify: bool, error_type: int, bt: Array[ScriptBacktrace]) -> void:
		if error_type == Logger.ERROR_TYPE_WARNING:
			return
		_mu.lock()
		n += 1
		if lines.size() < 12:
			var where := ""
			if not bt.is_empty():
				where = " | " + bt[0].format().replace("\n", " / ")
			lines.append("%s:%d %s %s %s%s" % [file, line, function, code, rationale, where])
		_mu.unlock()


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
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
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--ticks="):
			_ticks = int(a.substr(8))
	OS.add_logger(_log)
	_main = (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(_main)
	await physics_frame
	await physics_frame
	_main.hud.draw.connect(func() -> void: _draws += 1)
	var m := _main
	var gate := _gate()
	var raider: Ship = null
	for t in _ticks:
		var seg := t % 1800
		if seg == 0:
			raider = Ship.new()
			m.system.add_child(raider)
			raider.setup_ship(Blueprints.pirate(), 1)
			raider.global_position = m.player.global_position + Vector3(0, 0, -250.0)
			m.pirate = raider
			m.hud.pirate = raider
			m.player.soft_target = raider
		elif seg == 300 and is_instance_valid(raider):
			raider.free()  # freed while the HUD and the player still point at it
		elif seg == 330:
			m.pirate = null
		elif seg == 600:
			m.player.global_position = Vector3(Tuning.g().system_soft_bound + 600.0, 0.0, 0.0)
			m.player.linear_velocity = Vector3.ZERO
		elif seg == 900:
			m.player.global_position = Vector3(300.0, 0.0, 300.0)
			m.player.linear_velocity = Vector3.ZERO
		elif seg == 1000 and gate != null and is_instance_valid(gate):
			await _place_at_gate(gate, 300.0)  # behind the ring (wrong side)
		elif seg == 1500 and gate != null and is_instance_valid(gate):
			await _place_at_gate(gate, -150.0)  # the entry point
		if seg >= 600 and seg < 1700:
			m.player.rotate_y(0.012)
		await physics_frame
	OS.remove_logger(_log)
	print("MEASURE hud soak: ", _ticks, " physics ticks, ", _draws, " HUD draws, ", _log.n, " error lines")
	for l in _log.lines:
		print("ERRLINE ", l)
	_check("0 error lines during the soak", _log.n == 0, "%d, first: %s" % [_log.n, _log.lines[0] if not _log.lines.is_empty() else ""])
	_check("HUD drew during the soak", _draws > _ticks / 4, str(_draws))
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


## Puts the player on the gate's axis at `axial` metres (negative = entry side) without crossing the opening on the
## way: out sideways on the old side, round the ring, then in line.
func _place_at_gate(g: Gate, axial: float) -> void:
	var axis := g.global_transform.basis.z.normalized()
	var side := axis.cross(Vector3.UP).normalized()
	var out := side * g.ring_radius() * 4.0
	var m := _main
	m.player.linear_velocity = Vector3.ZERO
	m.player.global_position = g.global_position - axis * 300.0 + out
	await physics_frame
	m.player.global_position = g.global_position + axis * axial + out
	await physics_frame
	m.player.global_position = g.global_position + axis * axial


func _gate() -> Gate:
	for g in _main.system.gates():
		if g.global_position.length() > 1.0:
			return g
	return null
