class_name OptionsScreen
extends CanvasLayer
## The options of the title and pause screen: sound, mouse, camera, picture and keys, mouse operated; Esc goes back.
## Looks like `SpawnMenu`, whose button and label helpers it uses. What it sets is kept by `Settings`.

signal closed

const LEFT_W := 560.0
const KEYS_W := 800.0
const H := 1040.0
const NAME_W := 190.0
const KEY_NAME_W := 200.0
const KEY_W := 160.0
## A click elsewhere ends the wait for these; only they take the left mouse button.
const TAKES_LEFT: Array[String] = ["fire", "fire_secondary"]
const MODIFIERS: Array[int] = [KEY_SHIFT, KEY_CTRL, KEY_ALT, KEY_META]

## Null when the screen is shown without a game behind it (tests).
var main: Main

var _group := "Fly"
var _grid: GridContainer
var _tabs: Array[Button] = []
var _key_buttons: Dictionary = {}   # action -> its button
var _status: Label
var _swap: HBoxContainer
var _waiting := ""   ## the action that waits for its new key
var _modifier := 0   ## a Shift / Ctrl / Alt held while waiting: it is the new key when it is let go alone
var _new_code := 0   ## the key asked for, while the swap question is open
var _preview: AudioStreamPlayer


## The same way out as closing the window: the game saves and quits.
static func quit_game(tree: SceneTree) -> void:
	tree.root.propagate_notification(Node.NOTIFICATION_WM_CLOSE_REQUEST)
	tree.quit()


func _ready() -> void:
	layer = 21
	process_mode = Node.PROCESS_MODE_ALWAYS
	var dim := ColorRect.new()
	dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	dim.color = Color(0.0, 0.01, 0.02, 0.5)
	add_child(dim)
	var centre := CenterContainer.new()
	centre.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(centre)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 16)
	centre.add_child(row)
	_build_left(_panel(row, LEFT_W))
	_build_keys(_panel(row, KEYS_W))
	_preview = AudioStreamPlayer.new()
	if main != null:
		_preview.stream = main.sfx.streams["ore"] as AudioStream
	add_child(_preview)
	_show_group(_group)


func _panel(parent: Control, width: float) -> VBoxContainer:
	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(width, H)
	var back := StyleBoxFlat.new()
	back.bg_color = Color(0.04, 0.06, 0.09, 0.96)
	back.set_content_margin_all(18.0)
	back.set_corner_radius_all(4)
	panel.add_theme_stylebox_override("panel", back)
	parent.add_child(panel)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 8)
	panel.add_child(v)
	return v


func _title(parent: Control, text: String, size := 22) -> void:
	var l := SpawnMenu._label(text, 0.0, StartScreen.ACCENT)
	l.add_theme_font_size_override("font_size", size)
	parent.add_child(l)


# --- sound, mouse, camera, picture ---------------------------------------------------------------

func _build_left(v: VBoxContainer) -> void:
	_title(v, "Options", 34)
	_title(v, "Sound")
	for bus in Settings.BUSES:
		_slider(v, "Master" if bus == Settings.MASTER else String(bus), Settings.volume(bus), 0.0, 1.0, 0.01,
				func(x: float) -> String: return "%d %%" % roundi(x * 100.0),
				func(x: float) -> void:
					Settings.set_volume(bus, x)
					_play_preview(bus))
		if bus == Settings.MUSIC and Music.files(Music.music_dir).is_empty():
			v.add_child(SpawnMenu._label("The game has no music yet.", 0.0, StationMenu.COL_DIM))
	_title(v, "Mouse")
	_slider(v, "Sensitivity", Settings.mouse_scale, Settings.SENS_MIN, Settings.SENS_MAX, 0.05,
			func(x: float) -> String: return "%.2f x" % x, Settings.set_mouse_scale)
	_check_box(v, "Invert up / down", Settings.invert_y, Settings.set_invert_y)
	_title(v, "Camera")
	_slider(v, "Field of view", Tuning.g().fov, Settings.FOV_MIN, Settings.FOV_MAX, 1.0,
			func(x: float) -> String: return "%d deg" % roundi(x), _set_fov)
	_title(v, "Picture")
	var graphics := SpawnMenu._btn("Graphics: " + Look.NAMES[Look.level], func() -> void: pass)
	graphics.pressed.connect(func() -> void:
		Look.set_level((Look.level + 1) % Look.NAMES.size(), get_tree())
		graphics.text = "Graphics: " + Look.NAMES[Look.level])
	v.add_child(graphics)
	var window := SpawnMenu._btn("Full screen" if Settings.is_fullscreen() else "Window", func() -> void: pass)
	window.pressed.connect(func() -> void:
		var full := window.text == "Window"
		window.text = "Full screen" if full else "Window"
		Settings.set_fullscreen(full))
	v.add_child(window)
	_check_box(v, "Vertical sync", Settings.vsync(), Settings.set_vsync)
	_title(v, "Game")
	var raids := SpawnMenu._btn("Pirate raids: " + _raid_name(), func() -> void: pass)
	raids.name = "Raids"
	raids.pressed.connect(func() -> void:
		Settings.set_raid_pace(Settings.RAID_PACES[(Settings.RAID_PACES.find(Settings.raid_pace) + 1) % Settings.RAID_PACES.size()])
		raids.text = "Pirate raids: " + _raid_name())
	v.add_child(raids)
	var gap := Control.new()
	gap.size_flags_vertical = Control.SIZE_EXPAND_FILL
	v.add_child(gap)
	v.add_child(SpawnMenu._btn("Back", closed.emit))
	v.add_child(SpawnMenu._btn("Quit game", func() -> void: OptionsScreen.quit_game(get_tree())))


static func _raid_name() -> String:
	return Settings.RAID_PACE_NAMES[maxi(Settings.RAID_PACES.find(Settings.raid_pace), 0)]


func _slider(parent: Control, text: String, value: float, low: float, high: float, step: float,
		shown: Callable, changed: Callable) -> void:
	var h := HBoxContainer.new()
	h.add_child(SpawnMenu._label(text, NAME_W, StationMenu.COL_DIM))
	var s := HSlider.new()
	s.name = text
	s.min_value = low
	s.max_value = high
	s.step = step
	s.value = value
	s.focus_mode = Control.FOCUS_NONE
	s.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	s.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	h.add_child(s)
	var out := SpawnMenu._label(shown.call(value) as String, 0.0, Color.WHITE)
	out.custom_minimum_size.x = 80.0
	out.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	h.add_child(out)
	s.value_changed.connect(func(x: float) -> void:
		out.text = shown.call(x) as String
		changed.call(x))
	parent.add_child(h)


func _check_box(parent: Control, text: String, on: bool, changed: Callable) -> void:
	var c := CheckButton.new()
	c.text = text
	c.focus_mode = Control.FOCUS_NONE
	c.button_pressed = on
	c.toggled.connect(changed)
	parent.add_child(c)


## Sounds of the game are silent while it is paused, so the screen plays one of its own.
func _play_preview(bus: StringName) -> void:
	if bus != Settings.MUSIC and _preview.stream != null and not _preview.playing:
		_preview.bus = bus
		_preview.play()


func _set_fov(v: float) -> void:
	Settings.set_fov(v)
	if main != null and main.jump != null:
		main.jump.set_base_fov(v)


# --- keys ----------------------------------------------------------------------------------------

func _build_keys(v: VBoxContainer) -> void:
	_title(v, "Keys", 34)
	var tabs := HBoxContainer.new()
	for g: Array in InputSetup.GROUPS:
		var b := SpawnMenu._btn(g[0] as String, _show_group.bind(g[0] as String))
		SpawnMenu._selectable(b)
		b.custom_minimum_size.x = 130.0
		_tabs.append(b)
		tabs.add_child(b)
	v.add_child(tabs)
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	v.add_child(scroll)
	_grid = GridContainer.new()
	_grid.columns = 4
	_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_grid.add_theme_constant_override("h_separation", 12)
	scroll.add_child(_grid)
	_status = SpawnMenu._label("", KEYS_W - 40.0, StationMenu.COL_GOOD)
	_status.custom_minimum_size.y = 52.0
	v.add_child(_status)
	_swap = HBoxContainer.new()
	_swap.add_child(SpawnMenu._btn("Swap", swap))
	_swap.add_child(SpawnMenu._btn("Cancel", cancel))
	for b: Button in _swap.get_children():
		b.custom_minimum_size.x = 160.0
	v.add_child(_swap)
	v.add_child(SpawnMenu._btn("Reset keys", func() -> void:
		cancel()
		InputSetup.reset_bindings()
		Settings.save_keys()
		_show_group(_group)
		_say("All keys reset", false)))
	v.add_child(SpawnMenu._label("Click a key to change it. Grey keys are fixed. Esc: back.", 0.0, StationMenu.COL_DIM))


func _show_group(group: String) -> void:
	_group = group
	_key_buttons.clear()
	for c in _grid.get_children():
		_grid.remove_child(c)
		c.queue_free()
	for b in _tabs:
		b.set_pressed_no_signal(b.text == group)
	for g: Array in InputSetup.GROUPS:
		if g[0] != group:
			continue
		for r: Array in g[1]:
			if InputSetup.listed(r[0] as String):
				_key_row(r[0] as String, r[1] as String)
	_swap.visible = false


func _key_row(action: String, text: String) -> void:
	var l := SpawnMenu._label(text, 0.0, Color.WHITE)
	l.custom_minimum_size.x = KEY_NAME_W
	l.clip_text = true
	_grid.add_child(l)
	var b := SpawnMenu._btn(action.substr(1) if action.begins_with("=") else InputSetup.label(action), listen.bind(action))
	b.custom_minimum_size = Vector2(KEY_W, 32.0)
	b.disabled = not InputSetup.rebindable(action)
	_grid.add_child(b)
	_key_buttons[action] = b


## The action's button in the shown group, null when it is in another one.
func key_button(action: String) -> Button:
	return _key_buttons.get(action) as Button


func status_text() -> String:
	return _status.text


## Waits for the new key of `action`.
func listen(action: String) -> void:
	cancel()
	_waiting = action
	var b := key_button(action)
	if b != null:
		b.text = "press a key"
	_say("%s: press the new key. Esc cancels." % _name(action), false)


func cancel() -> void:
	var b := key_button(_waiting)
	if b != null:
		b.text = InputSetup.label(_waiting)
	_waiting = ""
	_modifier = 0
	_swap.visible = false
	_say("", false)


func _name(action: String) -> String:
	if action.begins_with("="):
		var listed := InputSetup.row(action)
		return action.substr(1) if listed.is_empty() else listed[1] as String
	var text := InputSetup.row(action)[1] as String
	return "%s (build)" % text if action.begins_with("build_") and action != "build_toggle" else text


func _say(text: String, bad: bool) -> void:
	_status.text = text
	_status.modulate = StationMenu.COL_BAD if bad else StationMenu.COL_GOOD


## The new key (`InputSetup.code_of`) for the waiting action.
func _take(code: int) -> void:
	var action := _waiting
	var key := InputSetup.code_label(code)
	var others := InputSetup.clashes(action, code)
	var fixed := ""
	var names: PackedStringArray = []
	for other in others:
		names.append(_name(other))
		if not InputSetup.rebindable(other) or InputSetup.primary(other) != code:
			fixed = _name(other)
	if code == InputSetup.primary(action):
		cancel()
	elif others.is_empty():
		cancel()
		_apply(action, code)
		_say("%s is now %s" % [_name(action), key], false)
	elif fixed == "":
		_new_code = code
		_modifier = 0
		_swap.visible = true
		_say("%s is used by %s. Swap the keys?" % [key, " and ".join(names)], true)
	else:
		cancel()
		_say("%s is taken: %s. That key is fixed." % [key, fixed], true)


## Answers the clash question: the new action takes the key, the ones that had it get its old one.
func swap() -> void:
	var action := _waiting
	var others := InputSetup.clashes(action, _new_code)
	var old := InputSetup.primary(action)
	cancel()
	_apply(action, _new_code)
	for other in others:
		_apply(other, old)
	# The old key may meet a third action where one of the others is read.
	var third := ""
	for other in others:
		for c in InputSetup.clashes(other, old):
			if not others.has(c):
				third = c
	if third == "":
		_say("Keys swapped", false)
	else:
		_say("Keys swapped. %s is also used by %s: change one of them." % [InputSetup.code_label(old), _name(third)], true)


func _apply(action: String, code: int) -> void:
	InputSetup.rebind(action, code)
	Settings.save_keys()
	for a: String in _key_buttons:
		if not a.begins_with("="):
			(_key_buttons[a] as Button).text = InputSetup.label(a)


func _input(event: InputEvent) -> void:
	if event.is_action_pressed("pause"):
		get_viewport().set_input_as_handled()
		if _waiting != "":
			cancel()
		else:
			closed.emit()
		return
	if _waiting == "" or _swap.visible:
		return
	var k := event as InputEventKey
	var mb := event as InputEventMouseButton
	if k != null:
		get_viewport().set_input_as_handled()
		var key := int(k.physical_keycode if k.physical_keycode != KEY_NONE else k.keycode)
		if k.pressed and not k.echo:
			if MODIFIERS.has(key):
				_modifier = key
			else:
				_take(key | (int(k.get_modifiers_mask()) & (KEY_MASK_SHIFT | KEY_MASK_CTRL | KEY_MASK_ALT)))
		elif not k.pressed and key == _modifier:
			_take(key)
	elif mb != null and mb.pressed:
		if mb.button_index == MOUSE_BUTTON_LEFT and not TAKES_LEFT.has(_waiting):
			cancel()
		elif InputSetup.valid_code(-mb.button_index):
			get_viewport().set_input_as_handled()
			_take(-mb.button_index)
