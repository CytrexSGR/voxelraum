extends SceneTree
## The game window: losing focus pauses a game somebody plays at the keyboard, and the close button works on the
## pages the game hands over to.
## Run: tools/slot_godot.sh --headless --path . --script tests/test_window.gd

var _failed := 0


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	InputSetup.install()
	_run.call_deferred()


func _run() -> void:
	await process_frame
	VoxelBody.async_meshing = false
	SaveGame.dir_override = "user://test_window_saves/"
	await _test_focus_loss(GameState.new_game(777), "campaign")
	await _test_focus_loss(GameState.new_creative(777), "creative")
	await _test_library(GameState.new_creative(777))
	await _test_close_button()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _pauses(m: Main) -> Array[StartScreen]:
	var out: Array[StartScreen] = []
	for c in m.get_children():
		var s := c as StartScreen
		if s != null and not s.is_queued_for_deletion():
			out.append(s)
	return out


func _test_focus_loss(state: GameState, kind: String) -> void:
	StartScreen.shown = true
	Main.boot_state = state
	var m := (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(m)
	current_scene = m
	await process_frame
	await process_frame

	m.notification(Node.NOTIFICATION_APPLICATION_FOCUS_OUT)
	_check("%s: a headless or scripted run never pauses on focus loss" % kind, not paused and _pauses(m).is_empty())

	m.ctrl.set_driver("bot")
	m.pause_on_focus_loss()
	_check("%s: a ship an agent drives goes on" % kind, not paused and _pauses(m).is_empty())
	m.ctrl.set_driver("")

	m.seats.add_seat("bot", PlayerSession.Kind.BOT, "Bot")
	m.pause_on_focus_loss()
	_check("%s: with an agent seat the game goes on" % kind, not paused and _pauses(m).is_empty())
	m.seats.remove_seat("bot")

	m.ctrl.set_driver(Escape.HOME_SEAT)
	m.pause_on_focus_loss()
	_check("%s: the player's own flight home pauses like any flight" % kind, paused and _pauses(m).size() == 1)
	for s in _pauses(m):
		s.start()
		await process_frame
	m.ctrl.set_driver("")

	m.pause_on_focus_loss()
	m.pause_on_focus_loss()
	_check("%s: focus loss shows one pause screen" % kind, paused and _pauses(m).size() == 1, "%s %d" % [paused, _pauses(m).size()])
	for s in _pauses(m):
		s.start()
	_check("%s: and it resumes like any pause" % kind, not paused)

	m.queue_free()
	current_scene = null
	await process_frame
	await process_frame


## Keys rebound on the pause screen while the blueprint library lies under it: the library must not bring the old ones back.
func _test_library(state: GameState) -> void:
	StartScreen.shown = true
	Main.boot_state = state
	var m := (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(m)
	current_scene = m
	await process_frame
	await process_frame
	m.build.enter()
	m.build_panel.open_library()
	await process_frame
	var dialog := m.build_panel.dialog()
	_check("library: open, the build keys are muted", dialog.visible and _keys("build_toggle").is_empty(), str(_keys("build_toggle")))
	m.pause_on_focus_loss()
	await process_frame
	_check("library: under a pause screen the keys are back", _keys("build_toggle") == [KEY_B] and _keys("build_undo") == [KEY_Z],
			str(_keys("build_toggle")))
	var taken := InputSetup.clashes("build_toggle", KEY_Z)
	_check("library: so a clash is seen", taken.has("build_undo"), str(taken))
	InputSetup.rebind("build_toggle", KEY_SEMICOLON)
	await process_frame
	for s in _pauses(m):
		s.start()
	await process_frame
	await process_frame
	_check("library: back in it the keys are muted again", dialog.visible and _keys("build_toggle").is_empty(), str(_keys("build_toggle")))
	dialog.close()
	_check("library: closed, only the new key is bound", _keys("build_toggle") == [KEY_SEMICOLON], str(_keys("build_toggle")))
	InputSetup.reset_bindings()
	m.queue_free()
	current_scene = null
	await process_frame
	await process_frame
	Main.boot_state = null


func _keys(action: String) -> Array:
	var out := []
	for e in InputMap.action_get_events(action):
		if e is InputEventKey:
			out.append((e as InputEventKey).physical_keycode)
	return out


## SaveGame takes the close button over to save first. Once it is gone (the Inspector replaces the game scene) the
## window has to close by itself again.
func _test_close_button() -> void:
	var sg := SaveGame.new()
	root.add_child(sg)
	_check("close: the game saves before it quits", not auto_accept_quit)
	sg.queue_free()
	await process_frame
	await process_frame
	_check("close: without the game the button still closes the window", auto_accept_quit)
