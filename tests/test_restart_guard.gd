extends SceneTree
## Nothing is lost by accident (docs/plan-fix-wave-1.md B1, B2): R asks before it loads over a living game,
## "New game" asks before it starts over and keeps the newest save aside.
## Run: godot --audio-driver Dummy --headless --fixed-fps 60 --path . --script tests/test_restart_guard.gd

const DIR := "user://test_restart_saves/"

var _failed := 0
var _told: Array[String] = []


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run()


func _run() -> void:
	await process_frame
	VoxelBody.async_meshing = false
	SaveGame.dir_override = DIR
	_clean_dir()
	await _test_r_asks()
	await _test_r_at_once()
	await _test_r_in_build_mode()
	await _test_r_without_save()
	await _test_new_game()
	await _test_previous_of_each_kind()
	await _test_quick_button()
	_clean_dir()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _clean_dir() -> void:
	var s := DirAccess.open(DIR)
	if s != null:
		for f in s.get_files():
			s.remove(f)


func _abs_slot(slot: String) -> String:
	return ProjectSettings.globalize_path(SaveGame.path_of(slot))


## A booted game (`title` = with the title screen up); toasts are collected in `_told`.
func _boot(state: GameState, title := false) -> Main:
	StartScreen.shown = not title
	Main.boot_state = state
	var m := (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(m)
	current_scene = m
	await process_frame
	await process_frame
	_told.clear()
	m.events.notify.connect(func(text: String, _level: int, _action: String) -> void: _told.append(text))
	return m


## The scene that stands now (after a reload, once its save was applied).
func _next_scene(old: Variant) -> Main:
	var waited := 0
	while (current_scene == null or current_scene == old or not (current_scene as Main).save.boot_applied) and waited < 30:
		await process_frame
		waited += 1
	return current_scene as Main


func _unboot() -> void:
	if current_scene != null:
		current_scene.queue_free()
	await process_frame
	current_scene = null
	await process_frame
	paused = false
	Main.boot_state = null
	StartScreen.shown = true


func _press_r() -> void:
	Input.action_press("restart")
	await process_frame
	await process_frame
	Input.action_release("restart")
	await process_frame


func _frames(n: int) -> void:
	for i in n:
		await process_frame


func _reloaded(m: Variant) -> bool:
	await _frames(4)
	return not is_instance_valid(m) or current_scene != m


func _saved_game(credits: int) -> Main:
	_clean_dir()
	var s := GameState.new_game(777)
	s.credits = credits
	var m := await _boot(s)
	m.save.write("auto")
	return m


# --- B1 ----------------------------------------------------------------------

func _test_r_asks() -> void:
	var m := await _saved_game(111)
	OS.execute("touch", ["-d", "7 minutes ago", _abs_slot("auto")])
	m.state.credits = 222
	await _press_r()
	_check("r: the first press loads nothing", not await _reloaded(m))
	_check("r: it says what a second press does",
			_told == (["Press R again to load the last save (7 min old)"] as Array[String]), str(_told))
	await _frames(500)
	_told.clear()
	await _press_r()
	_check("r: a press after 8 s only asks again", not await _reloaded(m) and _told.size() == 1, str(_told))
	await _frames(60)
	await _press_r()
	_check("r: a second press inside 8 s loads", await _reloaded(m))
	var m2 := await _next_scene(m)
	_check("r: the saved game is back", m2 != null and m2.state.credits == 111)
	await _unboot()


func _test_r_at_once() -> void:
	var m := await _saved_game(111)
	m.player.alive = false
	await _press_r()
	_check("r: with the ship destroyed it loads at once", await _reloaded(m))
	await _unboot()

	m = await _saved_game(111)
	m.home_keeper.lost = true
	_told.clear()
	await _press_r()
	_check("r: with the station lost it asks first, the game goes on", not await _reloaded(m) and _told.size() == 1, str(_told))
	await _unboot()


func _test_r_in_build_mode() -> void:
	var m := await _saved_game(111)
	m.player.global_position = m.station.global_position + Vector3(0, 25, 0)
	m.player.linear_velocity = Vector3.ZERO
	_check("r: build mode opens", m.build.enter())
	_told.clear()
	await _press_r()
	await _press_r()
	_check("r: in build mode it does nothing", not await _reloaded(m) and _told.is_empty() and m.build.active, str(_told))
	await _unboot()


func _test_r_without_save() -> void:
	_clean_dir()
	var m := await _boot(GameState.new_game(777))
	await _press_r()
	_check("r: without a save it says it starts over",
			not await _reloaded(m) and _told == (["Press R again to start over"] as Array[String]), str(_told))
	await _press_r()
	_check("r: and the second press does", await _reloaded(m))
	var m2 := await _next_scene(m)
	_check("r: the same campaign again", m2 != null and m2.state.galaxy.seed == 777)
	await _unboot()


# --- B2 ----------------------------------------------------------------------

func _title_button(m: Main, text: String) -> Button:
	for c: Node in m.get_children():
		if c is StartScreen:
			for b: Node in c.find_children("*", "Button", true, false):
				if (b as Button).text == text:
					return b as Button
	return null


## "Load quick save" stands on the title only when it offers something "Continue" does not.
func _test_quick_button() -> void:
	var m := await _saved_game(111)
	m.save.write("quick")
	await _unboot()
	OS.execute("touch", ["-d", "7 minutes ago", _abs_slot("quick")])
	m = await _boot(null, true)
	_check("quick: an older one of the same game is not offered", _title_button(m, "Load quick save") == null)
	await _unboot()

	_clean_dir()
	m = await _boot(GameState.new_game(777))
	m.save.write("quick")
	await _unboot()
	m = await _boot(null, true)
	_check("quick: not offered when Continue loads it", _title_button(m, "Load quick save") == null)
	await _unboot()

	_clean_dir()
	m = await _boot(GameState.new_game(222))
	m.save.write("quick")
	await _unboot()
	OS.execute("touch", ["-d", "7 minutes ago", _abs_slot("quick")])
	m = await _boot(GameState.new_game(777))
	m.save.write("auto")
	await _unboot()
	m = await _boot(null, true)
	_check("quick: another game is offered", _title_button(m, "Load quick save") != null)
	await _unboot()


## A campaign set aside by "New game" survives a later "New creative world": each kind has its own previous slot.
func _test_previous_of_each_kind() -> void:
	_clean_dir()
	var m := await _boot(GameState.new_creative(222))
	m.save.write("creative")
	await _unboot()
	var s := GameState.new_game(777)
	s.credits = 111
	m = await _boot(s)
	m.save.write("auto")
	await _unboot()

	m = await _boot(null, true)
	_title_button(m, "New game").pressed.emit()
	_title_button(m, "Yes, new game").pressed.emit()
	await _next_scene(m)
	await _unboot()
	m = await _boot(null, true)
	_title_button(m, "New creative world").pressed.emit()
	_title_button(m, "Yes, new world").pressed.emit()
	await _next_scene(m)
	await _unboot()

	var kept := SaveGame.read(SaveGame.path_of("before_new_game"))
	_check("previous: the campaign survives a new creative world", kept != null and not kept.creative and kept.credits == 111,
			"%s %s" % [SaveGame.last_error, "" if kept == null else "creative=%s credits=%d" % [kept.creative, kept.credits]])
	m = await _boot(null, true)
	var prev := _title_button(m, "Load previous game")
	var prev_creative := _title_button(m, "Load previous creative world")
	_check("previous: the title offers both", prev != null and prev_creative != null)
	if prev_creative != null:
		prev_creative.pressed.emit()
		var m2 := await _next_scene(m)
		_check("previous: the creative one loads the creative world", m2 != null and m2.state.creative and m2.state.galaxy.seed == 222)
	await _unboot()


func _test_new_game() -> void:
	_clean_dir()
	var m := await _boot(null, true)
	_check("new game: no 'Load previous game' without a kept save", _title_button(m, "Load previous game") == null)
	_title_button(m, "New game").pressed.emit()
	_check("new game: without a save it starts at once", await _reloaded(m))
	await _next_scene(m)
	await _unboot()

	m = await _saved_game(4444)
	var stored := FileAccess.get_file_as_string(SaveGame.path_of("auto"))
	await _unboot()
	m = await _boot(null, true)
	_title_button(m, "New game").pressed.emit()
	_check("new game: with a save it asks first", not await _reloaded(m) and _title_button(m, "New game") == null
			and _title_button(m, "Yes, new game") != null and _title_button(m, "Back") != null)
	_title_button(m, "Back").pressed.emit()
	await _frames(2)
	_check("new game: Back puts the button back", _title_button(m, "New game") != null
			and _title_button(m, "Yes, new game") == null and not FileAccess.file_exists(SaveGame.path_of("before_new_game")))
	# An older copy is overwritten.
	var f := FileAccess.open(SaveGame.path_of("before_new_game"), FileAccess.WRITE)
	f.store_string("older copy")
	f.close()
	_title_button(m, "New game").pressed.emit()
	_title_button(m, "Yes, new game").pressed.emit()
	_check("new game: yes starts over", await _reloaded(m))
	var m2 := await _next_scene(m)
	_check("new game: a fresh campaign", m2 != null and m2.state.credits != 4444)
	_check("new game: the newest save is kept aside",
			FileAccess.get_file_as_string(SaveGame.path_of("before_new_game")) == stored)
	m2.save.write("auto")
	await _unboot()

	m = await _boot(null, true)
	var prev := _title_button(m, "Load previous game")
	_check("new game: the title offers the previous game", prev != null)
	if prev != null:
		prev.pressed.emit()
		var m3 := await _next_scene(m)
		_check("new game: and it loads", m3 != null and m3.state.credits == 4444)
	await _unboot()

	# A damaged main file: the copy is taken from the .bak, so that it loads.
	m = await _saved_game(5555)
	m.save.write("auto")
	await _unboot()
	f = FileAccess.open(SaveGame.path_of("auto"), FileAccess.WRITE)
	f.store_string("{ broken")
	f.close()
	_check("new game: keeping a damaged save works", SaveGame.keep_before_new_game() == OK)
	var kept := SaveGame.read(SaveGame.path_of("before_new_game"))
	_check("new game: the kept copy is the readable one", kept != null and kept.credits == 5555, SaveGame.last_error)
