class_name StartScreen
extends CanvasLayer
## Short title screen over the paused, dimmed world. Click or Space starts; shown once per launch
## (R restarts straight into the game). The same overlay is the pause screen (Esc).

static var shown := false
## True while the title screen (not the pause overlay) is up: nothing may be saved over the stored game then.
static var title_open := false

var paused_mode := false
## An exported build. It has no Inspector button: that is a tool of the project.
var shipped := OS.has_feature("template")

const ACCENT := Color(0.28, 0.86, 0.92)
const TEXT := Color(0.86, 0.9, 0.94)
const MAKERS := "by Infinimind Creations and Cypher"
const PREVIOUS_CREATIVE_SLOT := "before_new_creative"

var _hint: Label
var _t := 0.0
var _root: Control
var _options: OptionsScreen
## The save that Space / a click on empty ground continues ("" = none, they start the game that is already built).
var _mouse_before := Input.MOUSE_MODE_CAPTURED
var _continue_path := ""


static func wanted() -> bool:
	return not shown


static func make_pause() -> StartScreen:
	var s := StartScreen.new()
	s.paused_mode = true
	return s


func _ready() -> void:
	if not paused_mode:
		shown = true
		title_open = true
	layer = 20
	process_mode = Node.PROCESS_MODE_ALWAYS
	get_tree().paused = true
	_mouse_before = Input.mouse_mode
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	_build()


func _build() -> void:
	_continue_path = ""
	var root := Control.new()
	_root = root
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(root)

	var dim := ColorRect.new()
	dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	dim.color = Color(0.0, 0.01, 0.02, 0.62)
	dim.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(dim)

	var box := VBoxContainer.new()
	box.set_anchors_preset(Control.PRESET_CENTER)
	box.grow_horizontal = Control.GROW_DIRECTION_BOTH
	box.grow_vertical = Control.GROW_DIRECTION_BOTH
	box.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_theme_constant_override("separation", 14)
	root.add_child(box)

	box.add_child(_label("PAUSE" if paused_mode else "VOXELRAUM", 96, ACCENT))
	if not paused_mode:
		box.add_child(_label("Mine. Build. Survive.", 26, TEXT.darkened(0.15)))
	var gap := Control.new()
	gap.custom_minimum_size = Vector2(0, 36)
	box.add_child(gap)
	var match_on := _in_match()
	box.add_child(_label(InputSetup.expand("Mouse aim  ·  {fire} %s  ·  {thrust_forward} {strafe_left} {thrust_back} {strafe_right} fly  ·  {boost} boost" % ("fire" if match_on else "laser")), 22, TEXT))
	box.add_child(_label(InputSetup.expand("{toggle_mode} mining / combat  ·  {toggle_view} view  ·  {restart} %s  ·  {help} all keys" % ("leave the match" if match_on else "load last save") + ("  ·  {inspector} inspector" if paused_mode and not match_on else "")), 22, TEXT))
	var gap2 := Control.new()
	gap2.custom_minimum_size = Vector2(0, 30)
	box.add_child(gap2)
	_add_save_buttons(box)
	var hint := InputSetup.expand("Press {pause}, click or Space to resume")
	if not paused_mode:
		hint = "Click or press Space to continue" if _continue_path != "" else "Click or press Space to start"
	_hint = _label(hint, 30, ACCENT)
	box.add_child(_hint)
	if not paused_mode:
		var makers := _label(MAKERS, 18, TEXT.darkened(0.35))
		makers.name = "Makers"
		root.add_child(makers)
		makers.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM, Control.PRESET_MODE_MINSIZE, 18)


## A match runs or ran in this Main: nothing of it is saved and the inspector takes no copy (docs/plan-match.md).
func _in_match() -> bool:
	var m := get_parent() as Main
	return paused_mode and m != null and m.has_meta(StationMatch.LATCH)


## Continue / New game / Creative mode / Load quick save / Load previous game on the title screen, Save and the seed line in
## the pause overlay (and in a creative game its two buttons). A match has neither Save nor Inspector.
func _add_save_buttons(box: VBoxContainer) -> void:
	var m := get_parent() as Main
	if paused_mode:
		if m != null and m.state != null:
			var mode := "  ·  Creative" if m.state.creative else ""
			if _in_match():
				mode += "  ·  Match, not saved"
			box.add_child(_label("Seed %s%s" % [str(m.state.galaxy.seed), mode], 22, TEXT.darkened(0.2)))
		if m != null and m.save != null and not _in_match():
			box.add_child(_button("Save", func() -> void: m.save.quick_save()))
			if SaveGame.newest_of(m.state.creative) != "":
				box.add_child(_button("Load last save", func() -> void:
					get_tree().paused = false
					m.save.restart()))
		if m != null and m.state != null and (m.state.creative or m.raid.pace == "call"):
			var raid := _button("Call a raid", func() -> void:
				m.raid.call_raid()
				start())
			raid.disabled = not m.raid.can_call_raid()
			box.add_child(raid)
		if m != null and m.state != null and m.state.creative:
			box.add_child(_button("Repair everything", func() -> void:
				start()
				m.raid.repair_everything()))
		if m != null and not _in_match() and not shipped:
			box.add_child(_button("Inspector", func() -> void:
				get_tree().paused = false
				InspectorBoot.open_from_game(m)
				queue_free()))
		box.add_child(_options_row())
		return
	var newest := SaveGame.newest()
	if newest != "":
		var info := SaveGame.peek(newest)
		if info.get("ok", false) as bool:
			var mins := int((info["play_time"] as float) / 60.0)
			_continue_path = newest
			var mode := "Creative, " if info["creative"] else ""
			box.add_child(_button("Continue  -  %s%s, %d h %02d min" % [mode, info["system"], mins / 60, mins % 60],
					func() -> void: _load(newest)))
	box.add_child(_new_game_slot("New game", false))
	var creative := SaveGame.newest_of(true)
	if creative != "" and SaveGame.peek(creative).get("ok", false) as bool:
		box.add_child(_button("Creative mode", func() -> void: _load(creative)))
		box.add_child(_new_game_slot("New creative world", true))
	else:
		box.add_child(_button("Creative mode", func() -> void: _new_game(true)))
	if FileAccess.file_exists(world_script()):
		var lasting := _button("Lasting world", _open_world)
		lasting.tooltip_text = "This world stays when you leave: neighbours mine and guard beside you, raids come only when somebody calls them."
		box.add_child(lasting)
	if not shipped:
		box.add_child(_button("Inspector", func() -> void: InspectorBoot.open_from_start(get_tree())))
	box.add_child(_options_row())
	var quick := SaveGame.path_of("quick")
	if FileAccess.file_exists(ProjectSettings.globalize_path(quick)) and quick_save_apart(quick, _continue_path):
		box.add_child(_button("Load quick save", func() -> void: _load(quick)))
	for kept: Array in [[SaveGame.PREVIOUS_SLOT, "Load previous game"], [PREVIOUS_CREATIVE_SLOT, "Load previous creative world"]]:
		var path := SaveGame.path_of(kept[0] as String)
		if FileAccess.file_exists(ProjectSettings.globalize_path(path)):
			box.add_child(_button(kept[1] as String, _load.bind(path)))


## Whether the quick save offers something "Continue" (the save at `cont`) does not: another game. Continue takes the
## newest save, so a quick save of the same game beside it is never the newer one; in flight it still loads.
static func quick_save_apart(quick: String, cont: String) -> bool:
	if cont == "":
		return true
	if quick == cont:
		return false
	var a := SaveGame.peek(quick)
	var b := SaveGame.peek(cont)
	return not (a["ok"] as bool) or a["seed"] != b["seed"] or a["creative"] != b["creative"]


## Keeps the newest save of that kind aside before a new game overwrites it. A creative world has a slot of its own: the
## one slot of `SaveGame.keep_before_new_game` would let a new creative world replace the campaign kept there.
static func keep_previous(creative: bool) -> Error:
	if not creative:
		return SaveGame.keep_before_new_game()
	var newest := SaveGame.newest_of(true)
	if newest == "":
		return OK
	var src := ProjectSettings.globalize_path(newest)
	SaveGame.read(newest)
	if SaveGame.last_from_backup:
		src += ".bak"   # the main file is damaged: keep the copy that loads
	var dst := ProjectSettings.globalize_path(SaveGame.path_of(PREVIOUS_CREATIVE_SLOT))
	var err := DirAccess.copy_absolute(src, dst + ".tmp")
	if err == OK:
		err = DirAccess.rename_absolute(dst + ".tmp", dst)
	if err != OK:
		DirAccess.remove_absolute(dst + ".tmp")
	return err


## The start script of the lasting world (docs/plan-server.md): a host of its own with its own data folder. Only a game
## that runs from the project folder on Linux has it. A build has no project folder: its res:// globalises to a path relative
## to the working folder, so without this a script lying there would be offered and run.
static func world_script(shipped := OS.has_feature("template")) -> String:
	return ProjectSettings.globalize_path("res://tools/world_play.sh") if OS.get_name() == "Linux" and not shipped else ""


## Starts the lasting world in its own window and ends this game.
func _open_world() -> void:
	OS.set_environment("GODOT", OS.get_executable_path())
	if OS.create_process("bash", [world_script()]) > 0:
		OptionsScreen.quit_game(get_tree())


## Options and Quit game side by side, in the room of one button.
func _options_row() -> HBoxContainer:
	var h := HBoxContainer.new()
	h.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	h.add_theme_constant_override("separation", 12)
	for b: Button in [_button("Options", open_options), _button("Quit game", OptionsScreen.quit_game.bind(get_tree()))]:
		b.custom_minimum_size.x = 204.0
		h.add_child(b)
	return h


func open_options() -> void:
	_root.visible = false
	_options = OptionsScreen.new()
	_options.main = get_parent() as Main
	_options.closed.connect(_close_options)
	add_child(_options)


## Built anew: the texts on this screen name keys that may have changed.
func _close_options() -> void:
	_options.queue_free()
	_options = null
	remove_child(_root)
	_root.queue_free()
	_build()


func _new_game_slot(text: String, creative: bool) -> VBoxContainer:
	var slot := VBoxContainer.new()
	slot.add_theme_constant_override("separation", 14)
	_offer_new_game(slot, text, creative)
	return slot


func _offer_new_game(slot: VBoxContainer, text: String, creative: bool) -> void:
	_clear(slot)
	slot.add_child(_button(text, func() -> void:
		if SaveGame.newest_of(creative) == "":
			_new_game(creative)
		else:
			_ask_new_game(slot, text, creative)))


## With a save of that kind on disk the button turns into the question, in place.
func _ask_new_game(slot: VBoxContainer, text: String, creative: bool) -> void:
	_clear(slot)
	slot.add_child(_label("Really start over?", 26, TEXT))
	slot.add_child(_button("Yes, new world" if creative else "Yes, new game", func() -> void:
		if keep_previous(creative) == OK:
			_new_game(creative)
		else:
			_hint.text = "Cannot keep a copy of your save: no new game started"))
	slot.add_child(_button("Back", func() -> void: _offer_new_game(slot, text, creative)))


func _clear(slot: VBoxContainer) -> void:
	for c: Node in slot.get_children():
		slot.remove_child(c)
		c.queue_free()


func _button(text: String, action: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(420, 48)
	b.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	b.add_theme_font_size_override("font_size", 24)
	if action.is_valid():
		b.pressed.connect(action)
	return b


func _load(path: String) -> void:
	var st := SaveGame.read(path)
	if st == null:
		_hint.text = "Cannot load: " + SaveGame.last_error
		return
	Main.boot_state = st
	SaveGame.boot_notice = SaveGame.BACKUP_NOTICE if SaveGame.last_from_backup else ""
	_reload()


func _new_game(creative := false) -> void:
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	var seed_value := rng.randi() & 0x7FFFFFFF
	Main.boot_state = FirstGrace.new_game(seed_value, creative)
	_reload()


func _reload() -> void:
	get_tree().paused = false
	get_tree().reload_current_scene()


func _label(text: String, size: int, col: Color) -> Label:
	var l := Label.new()
	l.text = text
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", col)
	l.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.7))
	l.add_theme_constant_override("shadow_offset_x", 2)
	l.add_theme_constant_override("shadow_offset_y", 2)
	return l


func _process(delta: float) -> void:
	_t += delta
	_hint.modulate.a = 0.55 + 0.45 * sin(_t * 3.0)


func _input(event: InputEvent) -> void:
	if _options != null:
		return
	if event.is_action_pressed("help"):
		get_viewport().set_input_as_handled()
		open_options()
		return
	var go := false
	if event is InputEventMouseButton and (event as InputEventMouseButton).pressed:
		go = not (get_viewport().gui_get_hovered_control() is Button)
	elif event is InputEventKey and (event as InputEventKey).pressed and (event as InputEventKey).keycode in [KEY_SPACE, KEY_ENTER]:
		go = true
	elif paused_mode and event.is_action_pressed("pause"):
		go = true
	if go:
		get_viewport().set_input_as_handled()
		if not paused_mode and _continue_path != "":
			_load(_continue_path)
		else:
			start()


func _exit_tree() -> void:
	if not paused_mode:
		title_open = false


func start() -> void:
	if not paused_mode:
		title_open = false
	get_tree().paused = false
	# A pause that came over a map, a menu or build mode (focus loss) gives the mouse back as it found it.
	var m := get_parent() as Main
	var keep := paused_mode and (UiModal.is_open() or (m != null and m.build != null and m.build.active))
	Input.mouse_mode = _mouse_before if keep else Input.MOUSE_MODE_CAPTURED
	queue_free()
