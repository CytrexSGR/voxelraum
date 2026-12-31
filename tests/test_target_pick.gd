extends SceneTree
## The middle mouse button picks what the player looks at as his target (`TargetPick`): the choice between candidates as pure
## numbers, then the key in the real Main scene. An engine Logger counts every error line (must be 0). Run:
## godot --audio-driver Dummy --headless --path . --script tests/test_target_pick.gd

var _failed := 0
var _log := ErrLog.new()
var _m: Main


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


func _action(action: String, pressed := true) -> void:
	var e := InputEventAction.new()
	e.action = action
	e.pressed = pressed
	root.push_input(e)


func _frames(n: int) -> void:
	for _i in n:
		await process_frame


func _test_label() -> void:
	var it := {"kind": MapMath.K_SHIP, "name": "Freighter", "fname": "Cranefolk"}
	_check("label: a ship says whose it is", TargetPick.label_of(it) == "Cranefolk Freighter")
	it["name"] = "Ship"
	_check("label: a ship without a class", TargetPick.label_of(it) == "Cranefolk")
	_check("label: a station keeps its name", TargetPick.label_of({"kind": MapMath.K_STATION, "name": "Trade post"}) == "Trade post")


func _item(pos: Vector3, size: float, rank: int, exact := false) -> Dictionary:
	return {"pos": pos, "size": size, "rank": rank, "exact": exact}


func _run() -> void:
	await process_frame
	_test_best()
	_test_label()
	OS.add_logger(_log)
	UiModal.reset()
	_m = (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(_m)
	await _frames(2)
	for c: Node in _m.get_children():
		if c is StartScreen:
			c.queue_free()
	paused = false
	await _frames(3)
	await _test_station(_m)
	await _test_ships(_m)
	await _test_rock(_m)
	await _test_blocked(_m)
	_check("0 error lines from the engine", _log.n == 0, "\n".join(_log.lines))
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _test_best() -> void:
	var fwd := Vector3.FORWARD
	var station := _item(Vector3(0, 0, -500), 40.0, 1)
	var ship := _item(Vector3(10, 0, -300), 5.0, 0)
	var rock := _item(Vector3(0, 0, -200), 10.0, 2, true)
	_check("best: nothing there", TargetPick.best([], Vector3.ZERO, fwd) == -1)
	_check("best: a thing behind is not picked", TargetPick.best([_item(Vector3(0, 0, 500), 40.0, 1)], Vector3.ZERO, fwd) == -1)
	_check("best: a station is hit at its rim", TargetPick.best([station], Vector3.ZERO, Vector3(38, 0, -500).normalized()) == 0)
	_check("best: 3 degrees beside its rim still counts, 6 do not",
		TargetPick.best([station], Vector3.ZERO, fwd.rotated(Vector3.UP, deg_to_rad(7.5))) == 0
		and TargetPick.best([station], Vector3.ZERO, fwd.rotated(Vector3.UP, deg_to_rad(10.6))) == -1)
	_check("best: a ship in front of the station wins when aimed at",
		TargetPick.best([station, ship], Vector3.ZERO, Vector3(10, 0, -300).normalized()) == 1)
	_check("best: the station wins beside the ship",
		TargetPick.best([station, ship], Vector3.ZERO, Vector3(-30, 0, -500).normalized()) == 0)
	_check("best: a rock needs the reticle on it", TargetPick.best([rock], Vector3.ZERO, fwd) == 0
		and TargetPick.best([rock], Vector3.ZERO, fwd.rotated(Vector3.UP, deg_to_rad(4.0))) == -1)
	_check("best: the nearer of two rocks in line",
		TargetPick.best([_item(Vector3(0, 0, -900), 20.0, 2, true), rock], Vector3.ZERO, fwd) == 1)
	_check("best: the rock under the reticle beats a gate beside it",
		TargetPick.best([_item(Vector3(150, 0, -3000), 0.0, 1), rock], Vector3.ZERO, fwd) == 1)


## Turns the ship and the reticle towards `at`. Returns once the camera stands behind the ship again.
func _look_at(m: Main, at: Vector3) -> void:
	for _i in 4:
		var dir := (at - m.cam.global_position).normalized()
		var up := Vector3.RIGHT if absf(dir.dot(Vector3.UP)) > 0.95 else Vector3.UP
		var b := Basis.looking_at(dir, up)
		m.player.global_basis = b
		m.player.angular_velocity = Vector3.ZERO
		m.player.reset_physics_interpolation()
		m.ctrl.aim = b
		await _frames(12)


func _click(m: Main) -> void:
	_action("pick_target")
	_action("pick_target", false)
	await _frames(2)


func _test_station(m: Main) -> void:
	_check("the middle button is the pick key", InputSetup.label("pick_target") == "MMB" and InputSetup.label("free_look") == "Alt")
	m.player.global_position = m.station.com_world() + Vector3(0, 60, 420)
	m.player.linear_velocity = Vector3.ZERO
	await _look_at(m, m.station.com_world())
	await _click(m)
	_check("the home station is the target", m.nav.is_set() and m.nav.key == "home", m.nav.key)
	await _click(m)
	_check("a second click on it drops the target", not m.nav.is_set(), m.nav.key)
	await _click(m)
	await _look_at(m, m.cam.global_position + Vector3(0, 1000, 0))
	var before := m.nav.key
	await _click(m)
	_check("a click into empty space keeps the target", before == "home" and m.nav.key == before, m.nav.key)
	m.nav.clear()


func _spawn(m: Main, at: Vector3, team: int) -> Ship:
	var s := Ship.new()
	m.system.add_child(s)
	s.setup_ship(Blueprints.pirate(), team)
	s.global_position = at
	s.freeze = true
	s.reset_physics_interpolation()
	return s


func _test_ships(m: Main) -> void:
	# Far out, so nothing else stands in the way.
	var base := m.player.global_position + Vector3(0, 6000, 0)
	m.player.global_position = base
	m.player.linear_velocity = Vector3.ZERO
	var near := _spawn(m, base + Vector3(0, 0, -500), Teams.PIRATES)
	var side := _spawn(m, base + Vector3(45, 0, -500), Teams.PIRATES)
	var friend := _spawn(m, base + Vector3(0, 400, -500), m.player.team)
	for s: Ship in [near, side, friend]:
		m.system.pirates().append(s)
	await _look_at(m, side.global_position)
	await _click(m)
	_check("the ship under the reticle is the target", m.nav.node() == side, "%s" % m.nav.label)
	await _look_at(m, near.global_position)
	await create_timer(0.4).timeout
	_check("the picked hostile stays the combat target in the cone", m.player.soft_target == side, str(m.player.soft_target))
	m.nav.clear()
	await create_timer(0.4).timeout
	_check("without a pick the one under the reticle is", m.player.soft_target == near, str(m.player.soft_target))
	await _look_at(m, friend.global_position)
	await _click(m)
	await create_timer(0.4).timeout
	_check("a friendly ship can be picked", m.nav.node() == friend, m.nav.label)
	_check("it is no combat target, its panel shows", m.player.soft_target != friend and m.hud.panel_target() == friend)
	friend.alive = false
	_check("a dead ship is no target", not m.nav.valid(m.state.current_system))
	m.nav.clear()
	for s: Ship in [near, side, friend]:
		m.system.pirates().erase(s)
		s.queue_free()
	await _frames(3)


func _test_rock(m: Main) -> void:
	var rock: VoxelBody = null
	for ro: Variant in m.system.rocks:
		if is_instance_valid(ro):
			rock = ro as VoxelBody
			break
	_check("there is a rock", rock != null)
	if rock == null:
		return
	m.player.global_position = Sensors.pos_of(rock) + Vector3(0, 0, TargetPick.size_of(rock) + 60.0)
	m.player.linear_velocity = Vector3.ZERO
	await _look_at(m, Sensors.pos_of(rock))
	await _click(m)
	_check("the rock under the reticle is the target", m.nav.node() == rock and m.nav.label == "Asteroid", "%s %s" % [m.nav.key, m.nav.label])


func _test_blocked(m: Main) -> void:
	var key := m.nav.key
	m.system_map.open()
	await _frames(1)
	await _click(m)
	_check("no pick while a map is open", m.nav.key == key)
	m.system_map.close()
	await _frames(1)
	m.nav.clear()
