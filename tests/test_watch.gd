extends SceneTree
## Watch and photo mode (`PhotoMode`) in the real Main scene: what the camera goes round, every reason it ends for, the HUD
## coming back, no key reaching the ship, and the pictures. An engine Logger counts every error line (must be 0). Run:
## godot --audio-driver Dummy --headless --path . --script tests/test_watch.gd

const DIR := "user://watch_pictures/"

var _failed := 0
var _log := ErrLog.new()
var _m: Main
var _pm: PhotoMode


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


func _frames(n: int) -> void:
	for _i in n:
		await process_frame


## A real key press and release, through the whole input path.
func _key(code: Key, shift := false, hold := false) -> void:
	for pressed: bool in [true, false]:
		if not pressed and hold:
			return
		var e := InputEventKey.new()
		e.physical_keycode = code
		e.keycode = code
		e.shift_pressed = shift
		e.pressed = pressed
		Input.parse_input_event(e)
		Input.flush_buffered_events()
		await _frames(1)


func _release(code: Key) -> void:
	var e := InputEventKey.new()
	e.physical_keycode = code
	e.keycode = code
	Input.parse_input_event(e)
	Input.flush_buffered_events()
	await _frames(1)


func _wheel(button: MouseButton, ctrl := false) -> void:
	var e := InputEventMouseButton.new()
	e.button_index = button
	e.ctrl_pressed = ctrl
	e.pressed = true
	root.push_input(e)
	await _frames(1)


func _hud_shown() -> bool:
	return (_m.hud.get_parent() as CanvasLayer).visible


func _spawn(at: Vector3, team: int) -> Ship:
	var s := Ship.new()
	_m.system.add_child(s)
	s.setup_ship(Blueprints.pirate(), team)
	s.global_position = at
	s.freeze = true
	s.reset_physics_interpolation()
	_m.system.pirates().append(s)
	return s


## Everything is as in plain flight again.
func _check_back(why: String) -> void:
	_check("%s: watching is over" % why, _pm.view == PhotoMode.View.OFF, str(_pm.view))
	_check("%s: the HUD is back" % why, _hud_shown())
	_check("%s: the camera follows the ship" % why, _m.cam.orbit_target == null or _m.build.active)
	_check("%s: the controls are back" % why, not _m.ctrl.locked and not UiModal.is_open())
	_check("%s: the tree runs" % why, not paused)


func _run() -> void:
	await process_frame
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
	var found := _m.ctrl.find_children("*", "PhotoMode", false, false)
	_check("the controller has the photo mode", found.size() == 1)
	if found.size() == 1:
		_pm = found[0] as PhotoMode
		await _test_keys()
		await _test_watch()
		await _test_reasons()
		await _test_photo()
		await _test_build()
	_check("0 error lines from the engine", _log.n == 0, "\n".join(_log.lines))
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _test_keys() -> void:
	_check("watch is F, photo mode F4", InputSetup.label("watch") == "F" and InputSetup.label("photo_mode") == "F4",
		InputSetup.label("watch") + " " + InputSetup.label("photo_mode"))
	for a: String in ["watch", "watch_next", "watch_prev", "photo_mode", "photo_shot", "photo_pause"]:
		_check("%s can be changed and clashes with nothing" % a,
			InputSetup.rebindable(a) and InputSetup.clash(a, InputSetup.primary(a)) == "", InputSetup.clash(a, InputSetup.primary(a)))


func _test_watch() -> void:
	var here := _m.player.global_position
	_m.nav.clear()
	await _key(KEY_F)
	_check("nothing picked: the own ship is watched", _pm.view == PhotoMode.View.WATCH and _m.cam.orbit_target == _m.player
		or _m.docked_at == "home" and _m.cam.orbit_target == _m.station, str(_m.cam.orbit_target))
	_check("watching hides the HUD", not _hud_shown())
	_check("watching locks the controls", _m.ctrl.locked)
	await _key(KEY_F)
	await _frames(40)
	_check_back("the same key")
	# Far out, so nothing else stands in the way.
	_m.player.global_position = here + Vector3(0, 6000, 0)
	_m.player.linear_velocity = Vector3.ZERO
	var base := _m.player.global_position
	var a := _spawn(base + Vector3(0, 0, -300), Teams.PIRATES)
	var b := _spawn(base + Vector3(0, 0, -600), Teams.PIRATES)
	a.team = _m.player.team
	b.team = _m.player.team
	_m.nav.set_node(MapMath.K_SHIP, "ship:%d" % b.get_instance_id(), b, "Pirate", _m.state.current_system)
	await _key(KEY_F)
	await _frames(40)
	_check("the picked ship is watched", _m.cam.orbit_target == b, str(_m.cam.orbit_target))
	_check("the camera stands by it", _m.cam.global_position.distance_to(b.com_world()) < 100.0,
		str(_m.cam.global_position.distance_to(b.com_world())))
	_check("the player's ship stays where it is", _m.player.global_position.distance_to(base) < 1.0)
	_check("the aim point does not come from the watch camera", _m.player.aim_point.distance_to(base) < 2100.0
		and (_m.player.aim_point - base).normalized().dot(-_m.ctrl.aim.z) > 0.9, str(_m.player.aim_point - base))
	var cap := _pm.caption_lines()
	_check("the caption names it and its faction", cap.size() >= 2 and cap[0] == "Independent ship" and cap[1].contains("Independent"), str(cap))
	b.position += Vector3(50, 0, 0)
	await _frames(3)
	_check("the camera rides along", _m.cam.global_position.distance_to(b.com_world()) < 100.0)
	for i in 60:
		await _wheel(MOUSE_BUTTON_WHEEL_DOWN)
	await _frames(3)
	_check("the wheel goes out far enough for a 600 m station", _m.cam.orbit_dist >= 400.0, str(_m.cam.orbit_dist))
	for i in 60:
		await _wheel(MOUSE_BUTTON_WHEEL_UP)
	_check("and in close", _m.cam.orbit_dist <= 12.0, str(_m.cam.orbit_dist))
	await _key(KEY_RIGHT)
	var second := _m.cam.orbit_target
	_check("an arrow goes to another ship or station", second != b and second != null, str(second))
	await _key(KEY_LEFT)
	_check("the other arrow goes back", _m.cam.orbit_target == b, str(_m.cam.orbit_target))
	await _key(KEY_F, true)
	_check("shift and the watch key go on too", _pm.view == PhotoMode.View.WATCH and _m.cam.orbit_target == second,
		str(_m.cam.orbit_target))
	# Keys that are not for flying stay with the watch.
	var mode := _m.player.mode
	await _key(KEY_TAB)
	await _key(KEY_J)
	await _key(KEY_B)
	await _key(KEY_SHIFT)
	await _frames(3)
	_check("other keys reach neither ship nor screens", _m.player.mode == mode and _m.player.mode_timer <= 0.0
		and not _m.galaxy_map.visible and not _m.build.active and _pm.view == PhotoMode.View.WATCH)
	await _key(KEY_W, false, true)
	await _frames(3)
	_check_back("a flight key")
	_check("and the key flies the ship", _m.player.cmd_thrust.z > 0.5, str(_m.player.cmd_thrust))
	await _release(KEY_W)
	_m.player.linear_velocity = Vector3.ZERO
	await _key(KEY_F)
	await _key(KEY_ESCAPE)
	await _frames(3)
	_check_back("Esc")
	for s: Ship in [a, b]:
		_m.system.pirates().erase(s)
		s.queue_free()
	await _frames(3)


func _watch_ship(at: Vector3) -> Ship:
	var s := _spawn(at, _m.player.team)
	_m.nav.set_node(MapMath.K_SHIP, "ship:%d" % s.get_instance_id(), s, "Ship", _m.state.current_system)
	await _key(KEY_F)
	await _frames(3)
	_check("watching the new ship", _m.cam.orbit_target == s, str(_m.cam.orbit_target))
	return s


func _drop(s: Ship) -> void:
	_m.system.pirates().erase(s)
	if is_instance_valid(s):
		s.queue_free()
	await _frames(3)


func _test_reasons() -> void:
	var at := _m.player.global_position + Vector3(0, 0, -400)
	var s := await _watch_ship(at)
	_m.player.hp_lost += 5.0
	await _frames(3)
	_check_back("his ship is hit")
	await _drop(s)
	s = await _watch_ship(at)
	s.alive = false
	await _frames(3)
	_check_back("the target dies")
	await _drop(s)
	s = await _watch_ship(at)
	_m.system.pirates().erase(s)
	s.queue_free()
	await _frames(3)
	_check_back("the target leaves")
	s = await _watch_ship(at)
	var other := Node.new()
	root.add_child(other)
	UiModal.open(other)
	await _frames(3)
	_check("another screen: watching is over, its lock stays", _pm.view == PhotoMode.View.OFF and _hud_shown() and _m.ctrl.locked)
	UiModal.close(other)
	other.queue_free()
	await _frames(1)
	_check_back("the screen closed")
	await _drop(s)


func _test_photo() -> void:
	var s := _spawn(_m.player.global_position + Vector3(0, 0, -400), _m.player.team)
	_m.nav.clear()
	await _key(KEY_F4)
	await _frames(40)
	_check("photo mode goes round the own ship", _pm.view == PhotoMode.View.PHOTO and _m.cam.orbit_target == _m.player,
		str(_m.cam.orbit_target))
	_check("photo mode hides the HUD", not _hud_shown())
	var fov := _m.cam.fov
	var dist := _m.cam.orbit_dist
	for i in 4:
		await _wheel(MOUSE_BUTTON_WHEEL_UP, true)
	await _frames(20)
	_check("ctrl and wheel change the lens, not the distance", _m.cam.fov < fov - 5.0 and is_equal_approx(_m.cam.orbit_dist, dist),
		"%s -> %s" % [fov, _m.cam.fov])
	var roll := _m.cam.orbit_roll
	await _key(KEY_Q, false, true)
	await _frames(10)
	await _release(KEY_Q)
	_check("Q rolls the view and keeps photo mode", _m.cam.orbit_roll != roll and _pm.view == PhotoMode.View.PHOTO)
	var rmb := InputEventMouseButton.new()
	rmb.button_index = MOUSE_BUTTON_RIGHT
	rmb.pressed = true
	root.push_input(rmb)
	var mm := InputEventMouseMotion.new()
	mm.relative = Vector2(200, 80)
	root.push_input(mm)
	await _frames(1)
	rmb = rmb.duplicate() as InputEventMouseButton
	rmb.pressed = false
	root.push_input(rmb)
	_check("a right drag moves the focus", _m.cam.orbit_focus.length() > 0.5, str(_m.cam.orbit_focus))
	await _key(KEY_W, false, true)
	await _frames(3)
	_check("flight keys do not fly in photo mode", _pm.view == PhotoMode.View.PHOTO and _m.player.cmd_thrust == Vector3.ZERO)
	await _release(KEY_W)
	await _key(KEY_P)
	_check("P pauses in single player", paused and _pm.view == PhotoMode.View.PHOTO)
	var before := _m.cam.global_position
	await _wheel(MOUSE_BUTTON_WHEEL_DOWN)
	await _frames(3)
	_check("the camera still moves while paused", _m.cam.global_position.distance_to(before) > 0.1)
	await _key(KEY_P)
	_check("P runs on", not paused)
	# The picture: a headless run has no frame buffer, the grab is handed in.
	_pm.pictures_dir = DIR
	_pm.grab = func() -> Image: return Image.create_empty(64, 36, false, Image.FORMAT_RGB8)
	var path := await _pm.save_picture()
	var path2 := await _pm.save_picture()
	_check("a picture is written and its place said", path != "" and FileAccess.file_exists(path) and _pm.message().contains("watch_pictures"),
		path + " / " + _pm.message())
	_check("a second picture does not overwrite the first", path2 != path and FileAccess.file_exists(path2), path2)
	for p: String in [path, path2]:
		DirAccess.remove_absolute(p)
	_pm.grab = func() -> Image: return null
	_check("a picture that cannot be taken says so", await _pm.save_picture() == "" and _pm.message().contains("not"), _pm.message())
	await _key(KEY_P)
	await _key(KEY_F4)
	await _frames(40)
	_check_back("the photo key, out of the pause")
	await _key(KEY_F)
	await _key(KEY_F4)
	_check("from watching, the photo key opens photo mode", _pm.view == PhotoMode.View.PHOTO)
	await _key(KEY_ESCAPE)
	await _frames(3)
	_check_back("Esc in photo mode")
	await _drop(s)


func _test_docked() -> void:
	var before := _m.player.global_position
	# The proximity check owns docking, so the ship has to be in the station's range.
	_m.player.global_position = _m.station.com_world() + Vector3.UP * _m.station.dock_range(_m.player) * 0.8
	_m.player.linear_velocity = Vector3.ZERO
	await _frames(10)
	_check("docked at home", _m.docked_at == "home", _m.docked_at)
	_m.station_menu.open_for(_m.docked_at)
	await _frames(2)
	await _key(KEY_F4)
	await _frames(3)
	_check("photo mode from the station menu closes it", _pm.view == PhotoMode.View.PHOTO and not _m.station_menu.visible
		and not _hud_shown())
	await _key(KEY_ESCAPE)
	await _frames(3)
	_check("and brings it back", _pm.view == PhotoMode.View.OFF and _m.station_menu.visible and _hud_shown()
		and UiModal.top() == _m.station_menu)
	_m.station_menu.close()
	await _frames(2)
	_check_back("the menu closed")
	_m.player.global_position = before
	_m.player.linear_velocity = Vector3.ZERO
	await _frames(10)


func _test_build() -> void:
	_m.player.global_position = _m.station.com_world() + Vector3(0, 40, 90)
	_m.player.linear_velocity = Vector3.ZERO
	await _frames(20)
	_m.nav.clear()
	await _test_docked()
	_check("build mode opens", _m.build.enter())
	await _frames(40)
	var body := _m.build.target
	var yaw := _m.cam.orbit_yaw
	var dist := _m.cam.orbit_dist
	var mouse := Input.mouse_mode
	await _key(KEY_F4)
	await _frames(20)
	_check("photo mode from build goes round what is built", _pm.view == PhotoMode.View.PHOTO and _m.cam.orbit_target == body)
	_check("no HUD, panel or build overlay", not _hud_shown() and _m.build.process_mode == Node.PROCESS_MODE_DISABLED)
	for i in 3:
		await _wheel(MOUSE_BUTTON_WHEEL_DOWN)
	await _key(KEY_B)
	_check("B does nothing in photo mode", _m.build.active and _pm.view == PhotoMode.View.PHOTO)
	await _key(KEY_ESCAPE)
	await _frames(3)
	_check("Esc goes back to build mode as it was", _pm.view == PhotoMode.View.OFF and _m.build.active and _hud_shown()
		and _m.cam.orbit_target == body and is_equal_approx(_m.cam.orbit_yaw, yaw) and is_equal_approx(_m.cam.orbit_dist, dist)
		and _m.build.process_mode != Node.PROCESS_MODE_DISABLED and Input.mouse_mode == mouse and not _m.ctrl.locked)
	_m.build.leave()
	await _frames(3)
