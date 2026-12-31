extends SceneTree
## Options screen and F1 list: every key action is in the grouped table, rebinding with clash and swap, the settings file
## (round trip, damaged, wrong types), sound buses, mouse, field of view, and the title and pause screens.
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_options.gd

const FILE := "user://test_options.cfg"

var _failed := 0


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _run() -> void:
	Settings.path = FILE
	DirAccess.remove_absolute(FILE)
	Settings.load_file()
	InputSetup.install()
	_test_table()
	_test_rebind()
	_test_file()
	_test_audio()
	await _test_screen()
	await _test_game()
	DirAccess.remove_absolute(FILE)
	print("test_options: ", "OK" if _failed == 0 else "%d FAILED" % _failed)
	quit(1 if _failed > 0 else 0)


func _test_table() -> void:
	var seen := {}
	var twice: Array[String] = []
	for g: Array in InputSetup.GROUPS:
		for r: Array in g[1]:
			if seen.has(r[0]):
				twice.append(r[0] as String)
			seen[r[0]] = true
	var missing: Array[String] = []
	var listed := ""
	for column in KeyHelp.columns():
		for r: Array in column:
			listed += "%s=%s\n" % [r[1], r[0]]
	var unlisted: Array[String] = []
	for action in InputMap.get_actions():
		if action.begins_with("ui_") or InputSetup.primary(action) == 0:
			continue
		if not seen.has(String(action)):
			missing.append(action)
		elif not listed.contains("%s=%s\n" % [InputSetup.row(action)[1], InputSetup.label(action)]):
			unlisted.append(action)
	_check("every action with a key is in the table", missing.is_empty(), str(missing))
	_check("no action twice", twice.is_empty(), str(twice))
	_check("F1 lists each with its key", unlisted.is_empty(), str(unlisted))
	var clashes: Array[String] = []
	for g: Array in InputSetup.GROUPS:
		for r: Array in g[1]:
			var a := r[0] as String
			if InputSetup.rebindable(a) and InputSetup.clash(a, InputSetup.primary(a)) != "":
				clashes.append("%s/%s" % [a, InputSetup.clash(a, InputSetup.primary(a))])
	_check("the default keys do not clash", clashes.is_empty(), str(clashes))
	# The canvas is 1920x1080 at 1280x720, 1920x1080 and 2560x1440 (stretch canvas_items, expand).
	var box := KeyHelp.box(Vector2(1920, 1080))
	_check("the F1 list fits the canvas", Rect2(0, 0, 1920, 1080).encloses(box), str(box))


func _test_rebind() -> void:
	_check("W is taken by thrust forward", InputSetup.clash("boost", KEY_W) == "thrust_forward", InputSetup.clash("boost", KEY_W))
	_check("Q in build mode does not clash with roll", InputSetup.clash("roll_left", KEY_Q) == "")
	_check("Esc is fixed", InputSetup.clash("boost", KEY_ESCAPE) == "pause")
	_check("1 to 9 are fixed in build mode", InputSetup.clash("build_face", KEY_3) == "=1 to 9")
	_check("the middle button pans the build view", InputSetup.clash("build_undo", -MOUSE_BUTTON_MIDDLE) == "=Middle drag pan"
			and InputSetup.clash("build_toggle", -MOUSE_BUTTON_MIDDLE) == "=Middle drag pan")
	_check("in flight the middle button only picks a target", InputSetup.clash("brake", -MOUSE_BUTTON_MIDDLE) == "pick_target")
	InputSetup.rebind("boost", KEY_J | KEY_MASK_SHIFT)
	_check("a new key is in the map", InputSetup.label("boost") == "Shift+J", InputSetup.label("boost"))
	_check("hints follow", InputSetup.expand("{boost} boost") == "Shift+J boost", InputSetup.expand("{boost} boost"))
	InputSetup.rebind("thrust_forward", KEY_I)
	var pad := InputMap.action_get_events("thrust_forward").any(func(e: InputEvent) -> bool: return e is InputEventJoypadMotion)
	_check("the gamepad axis stays", pad)
	_check("arrows are called Arrows", InputSetup.expand("{arrows}") == "Arrows", InputSetup.expand("{arrows}"))
	InputSetup.rebind("build_step_left", KEY_J)
	_check("changed step keys are named", InputSetup.expand("{arrows}") == "J/Right/Up/Down", InputSetup.expand("{arrows}"))
	_check("the numpad twin stays", InputMap.action_get_events("build_step_left").size() == 2)
	InputSetup.reset_bindings()
	_check("reset", InputSetup.label("boost") == "Shift" and InputSetup.label("thrust_forward") == "W" and InputSetup.bindings.is_empty())


func _write(text: String) -> void:
	var f := FileAccess.open(FILE, FileAccess.WRITE)
	f.store_string(text)
	f.close()


func _test_file() -> void:
	Settings.set_volume(Settings.EFFECTS, 0.5)
	Settings.set_mouse_scale(1.5)
	Settings.set_invert_y(true)
	Settings.set_fov(90.0)
	InputSetup.rebind("boost", KEY_J)
	Settings.save_keys()
	Settings.mouse_scale = 1.0
	Settings.invert_y = false
	InputSetup.bindings.clear()
	Tuning.g().fov = 75.0
	Settings.load_file()
	InputSetup.install()
	_check("read back", is_equal_approx(Settings.volume(Settings.EFFECTS), 0.5) and is_equal_approx(Settings.mouse_scale, 1.5)
			and Settings.invert_y and is_equal_approx(Tuning.g().fov, 90.0) and InputSetup.label("boost") == "J",
			"%s %s %s %s %s" % [Settings.volume(Settings.EFFECTS), Settings.mouse_scale, Settings.invert_y, Tuning.g().fov, InputSetup.label("boost")])
	InputSetup.reset_bindings()
	Settings.save_keys()
	Settings.load_file()
	_check("reset keys are forgotten in the file", InputSetup.bindings.is_empty())
	var cfg := ConfigFile.new()
	cfg.load(FILE)
	cfg.set_value("graphics", "look", 1)
	cfg.save(FILE)
	Settings.set_invert_y(false)
	_check("saving keeps the graphics level", Look.stored(FILE) == Look.Level.REDUCED)
	_write("[audio\nmaster=\"")
	Tuning.g().fov = 75.0
	Settings.load_file()
	InputSetup.install()
	_check("a damaged file means defaults", Settings.volume(Settings.MASTER) == 1.0 and Settings.mouse_scale == 1.0
			and not Settings.invert_y and Tuning.g().fov == 75.0 and InputSetup.label("boost") == "Shift")
	_write("[audio]\nmaster=\"loud\"\n[mouse]\nsensitivity=nan\ninvert_y=3\n[keys]\nboost=\"J\"\npause=74\nbrake=0\nfoo=74\n")
	Settings.load_file()
	InputSetup.install()
	_check("wrong types mean defaults", Settings.volume(Settings.MASTER) == 1.0 and Settings.mouse_scale == 1.0
			and not Settings.invert_y and InputSetup.bindings.is_empty(), str(InputSetup.bindings))
	DirAccess.remove_absolute(FILE)
	Settings.load_file()


func _test_audio() -> void:
	var sfx := Sfx.new()
	root.add_child(sfx)
	var wrong := 0
	for c in sfx.get_children():
		if (c is AudioStreamPlayer and (c as AudioStreamPlayer).bus != Settings.EFFECTS) \
				or (c is AudioStreamPlayer3D and (c as AudioStreamPlayer3D).bus != Settings.EFFECTS):
			wrong += 1
	_check("every game sound plays on Effects", wrong == 0 and sfx.get_child_count() > 0, str(wrong))
	Settings.set_volume(Settings.EFFECTS, 0.5)
	var db := AudioServer.get_bus_volume_db(AudioServer.get_bus_index(Settings.EFFECTS))
	_check("the effects volume is on the bus", absf(db - linear_to_db(0.5)) < 0.01, str(db))
	Settings.set_volume(Settings.EFFECTS, 1.0)
	sfx.free()


func _press(s: OptionsScreen, key: Key, pressed := true, shift := false) -> void:
	var e := InputEventKey.new()
	e.physical_keycode = key
	e.keycode = key
	e.pressed = pressed
	e.shift_pressed = shift
	s._input(e)


func _click(s: OptionsScreen, button: MouseButton) -> void:
	var e := InputEventMouseButton.new()
	e.button_index = button
	e.pressed = true
	s._input(e)


func _test_screen() -> void:
	var s := OptionsScreen.new()
	root.add_child(s)
	var closed := [0]
	s.closed.connect(func() -> void: closed[0] += 1)
	await process_frame
	s.listen("boost")
	_press(s, KEY_SEMICOLON)
	_check("click, press: done", InputSetup.label("boost") == ";" and s.key_button("boost").text == ";", s.key_button("boost").text)
	s.listen("boost")
	_press(s, KEY_ESCAPE)
	_check("Esc cancels the wait, not the screen", InputSetup.label("boost") == ";" and s.key_button("boost").text == ";" and (closed[0] as int) == 0)
	s.listen("boost")
	_press(s, KEY_W)
	_check("a clash names the other action", s.status_text().contains("Thrust forward"), s.status_text())
	_check("nothing changes before the answer", InputSetup.label("boost") == ";" and InputSetup.label("thrust_forward") == "W")
	s.swap()
	_check("swap", InputSetup.label("boost") == "W" and InputSetup.label("thrust_forward") == ";",
			"%s %s" % [InputSetup.label("boost"), InputSetup.label("thrust_forward")])
	s.listen("brake")
	_press(s, KEY_SHIFT, true, true)
	_press(s, KEY_SHIFT, false)
	_check("a modifier alone", InputSetup.label("brake") == "Shift", InputSetup.label("brake"))
	s.listen("brake")
	_press(s, KEY_SHIFT, true, true)
	_press(s, KEY_H, true, true)
	_check("Shift with a key", InputSetup.label("brake") == "Shift+H", InputSetup.label("brake"))
	s.listen("brake")
	_click(s, MOUSE_BUTTON_LEFT)
	_check("a left click elsewhere ends the wait", InputSetup.label("brake") == "Shift+H")
	s.listen("brake")
	_click(s, MOUSE_BUTTON_XBUTTON1)
	_check("a side button", InputSetup.primary("brake") == -MOUSE_BUTTON_XBUTTON1)
	var cfg := ConfigFile.new()
	cfg.load(FILE)
	_check("stored at once", (cfg.get_value("keys", "boost", 0) as int) == KEY_W)
	_press(s, KEY_ESCAPE)
	_check("Esc goes back", (closed[0] as int) == 1)
	s.listen("build_undo")
	_click(s, MOUSE_BUTTON_MIDDLE)
	_check("the middle button is refused for a build key", InputSetup.label("build_undo") == "Z"
			and s.status_text() == "MMB is taken: Middle drag pan. That key is fixed.", s.status_text())
	InputSetup.reset_bindings()
	# M is Mirror x while building and System map in flight: a flight and build key clashes with both.
	s.listen("thrust_forward")
	_press(s, KEY_M)
	_check("a clash with two actions names both", s.status_text().contains("Mirror x") and s.status_text().contains("System map"),
			s.status_text())
	s.swap()
	_check("swap frees the key from both", InputSetup.label("thrust_forward") == "M" and InputSetup.label("build_mirror") == "W"
			and InputSetup.label("system_map") == "W",
			"%s %s %s" % [InputSetup.label("thrust_forward"), InputSetup.label("build_mirror"), InputSetup.label("system_map")])
	s.free()
	InputSetup.reset_bindings()
	Settings.save_keys()


func _buttons(n: Node) -> Dictionary:
	var out := {}
	for c in n.find_children("*", "Button", true, false):
		if not c.is_queued_for_deletion() and (c as Button).is_visible_in_tree():
			out[(c as Button).text] = c
	return out


func _labels(n: Node) -> String:
	var out := ""
	for c in n.find_children("*", "Label", true, false):
		if (c as Label).is_visible_in_tree():
			out += (c as Label).text + "\n"
	return out


func _key(key: Key) -> void:
	var e := InputEventKey.new()
	e.physical_keycode = key
	e.keycode = key
	e.pressed = true
	Input.parse_input_event(e)
	Input.flush_buffered_events()
	var up := e.duplicate() as InputEventKey
	up.pressed = false
	Input.parse_input_event(up)
	Input.flush_buffered_events()


func _test_game() -> void:
	StartScreen.shown = true
	var m := (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(m)
	current_scene = m
	await physics_frame
	await physics_frame

	# Mouse: the same movement, twice as far with sensitivity 2, up and down the other way when inverted.
	var pitch := func() -> float:
		m.ctrl.aim = Basis.IDENTITY
		m.ctrl.set("_mouse", Vector2(0, 40))
		m.ctrl.set("_resync_t", 0.0)
		m.ctrl.call("_process", 1.0 / 60.0)
		return m.ctrl.aim.get_euler().x
	m.player.angular_velocity = Vector3.ZERO
	m.ctrl.set("_aim_inited", true)
	var one: float = pitch.call()
	Settings.set_mouse_scale(2.0)
	var two: float = pitch.call()
	Settings.set_invert_y(true)
	var inverted: float = pitch.call()
	_check("mouse sensitivity", absf(one) > 0.01 and absf(two - 2.0 * one) < 0.002, "%f %f" % [one, two])
	_check("invert up / down", absf(inverted + two) < 0.002, "%f %f" % [two, inverted])
	Settings.set_mouse_scale(1.0)
	Settings.set_invert_y(false)

	# F1: the full list, and the short box of the first seconds is over.
	_check("the short box at the start", m.hud.help_shown())
	_key(KEY_F1)
	await process_frame
	await process_frame
	var list := m.hud.find_children("*", "Control", false, false).filter(func(c: Node) -> bool: return c is KeyHelp)
	_check("F1 opens the full list", list.size() == 1 and (list[0] as KeyHelp).visible and not m.hud.help_shown())
	_key(KEY_F1)
	await process_frame
	await process_frame
	_check("F1 again: all help is gone, in the first 15 s too", not (list[0] as KeyHelp).visible and not m.hud.help_shown())

	# The pause screen says nothing over the key list: it is away while the game stands.
	_key(KEY_F1)
	await process_frame
	await process_frame
	paused = true
	await process_frame
	_check("paused, the key list is away", not (list[0] as KeyHelp).visible)
	paused = false
	await process_frame
	await process_frame
	_check("resumed, it is back", (list[0] as KeyHelp).visible)
	_key(KEY_F1)
	await process_frame
	await process_frame

	# Pause -> Options -> back.
	var pause := StartScreen.make_pause()
	m.add_child(pause)
	await process_frame
	var b := _buttons(pause)
	_check("pause: Options and Quit game, the graphics button moved", b.has("Options") and b.has("Quit game")
			and not str(b.keys()).contains("Graphics"), str(b.keys()))
	(b["Options"] as Button).pressed.emit()
	await process_frame
	var opts: Array[Node] = pause.find_children("*", "CanvasLayer", false, false)
	_check("the options screen opens", opts.size() == 1 and opts[0] is OptionsScreen)
	var screen := opts[0] as OptionsScreen
	b = _buttons(screen)
	_check("options: graphics, window, back, quit, reset", str(b.keys()).contains("Graphics: ") and (b.has("Window") or b.has("Full screen"))
			and b.has("Back") and b.has("Quit game") and b.has("Reset keys"), str(b.keys()))
	var fov := screen.find_child("Field of view", true, false) as HSlider
	fov.value = 100.0
	_check("field of view from the slider", is_equal_approx(Tuning.g().fov, 100.0))
	screen.listen("thrust_forward")
	_press(screen, KEY_APOSTROPHE)
	_press(screen, KEY_ENTER)
	_key(KEY_SPACE)
	_check("keys do not resume the game behind the options", paused and is_instance_valid(pause) and not pause.is_queued_for_deletion())
	_key(KEY_ESCAPE)
	await process_frame
	await process_frame
	_check("Esc: back to the pause screen", paused and is_instance_valid(pause) and pause.find_children("*", "CanvasLayer", false, false).is_empty())
	_check("the pause screen names the new key", _labels(pause).contains("' A S D fly"), _labels(pause))
	_key(KEY_ESCAPE)
	await process_frame
	_check("Esc again resumes", not paused)

	m.system_map.open()
	var maps := str(_buttons(m.system_map).keys())
	_check("a map button names the key", maps.contains("Galaxy map (J / Tab)"), maps)
	InputSetup.rebind("galaxy_map", KEY_SEMICOLON)
	m.system_map.close()
	m.system_map.open()
	_check("a map button follows a changed key", str(_buttons(m.system_map).keys()).contains("Galaxy map (; / Tab)"),
			str(_buttons(m.system_map).keys()))
	m.system_map.close()
	InputSetup.reset_bindings()
	Settings.save_keys()
	m.hud.hints.clear()
	m.hud.hints.set("_seen", {})
	m.hud.hints.show_once("x", "{boost} now")
	InputSetup.rebind("boost", KEY_SEMICOLON)
	await process_frame
	await process_frame
	_check("a queued hint names the key it has when shown", m.hud.hints.current_text() == "; now", m.hud.hints.current_text())
	InputSetup.reset_bindings()

	current_scene = null
	m.queue_free()
	await process_frame
	await process_frame
	UiModal.reset()
