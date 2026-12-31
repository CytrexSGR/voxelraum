extends SceneTree
## Key labels (docs/plan-build-step.md F6): `InputSetup.label` gives what the present layout prints, the new build step
## actions exist with their numpad twins, and no on-screen string under src/ui types out a layout dependent key.
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_key_labels.gd

## Physical key -> label of a German keyboard, as far as it differs from US for the keys the game uses.
const GERMAN := {KEY_Z: KEY_Y, KEY_Y: KEY_Z, KEY_BRACKETLEFT: 0xDC, KEY_BRACKETRIGHT: KEY_PLUS}
## Strings that name a key which is matched by its printed letter (keycode), not by a physical action.
## A fixed key of the map, and socket sizes that are no keys.
const ALLOWED: Array[String] = ["Fronts: %s (F)", "Weapons S %s  M %s  L %s   Shields %s"]

var _failed := 0


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	InputSetup.install()
	_test_us()
	_test_german()
	_test_step_actions()
	_test_muted()
	_test_hints()
	_test_source()
	print("test_key_labels: ", "OK" if _failed == 0 else "%d FAILED" % _failed)
	quit(1 if _failed > 0 else 0)


func _expect(want: Dictionary, layout: String) -> void:
	for action: String in want:
		var got := InputSetup.label(action)
		_check("%s label of %s" % [layout, action], got == (want[action] as String), "'%s', wanted '%s'" % [got, want[action]])


func _test_us() -> void:
	InputSetup.set_layout({})   # headless: the physical names
	_expect({"build_undo": "Z", "build_redo": "Shift+Z", "build_style_next": "Y", "build_depth_less": "[",
			"build_depth_more": "]", "build_mirror_y": ",", "build_mirror_z": ".", "build_place": "LMB", "build_remove": "RMB",
			"free_look": "Alt", "pause": "Esc", "boost": "Shift", "thrust_down": "Ctrl", "thrust_up": "Space", "toggle_mode": "Tab",
			"eject": "Backspace", "shuttle_home": "Home", "agents_panel": "F7", "build_step_left": "Left",
			"build_step_right": "Right", "build_step_away": "Up", "build_step_near": "Down", "build_step_up": "PgUp",
			"build_step_down": "PgDn", "build_confirm": "Enter", "build_delete": "Del", "build_face": "X",
			"build_size_reset": "End", "ui_accept": "Enter", "no_such_action": ""}, "US")


func _test_german() -> void:
	InputSetup.set_layout(GERMAN)
	_expect({"build_undo": "Y", "build_redo": "Shift+Y", "build_style_next": "Z", "turret_mode": "Y",
			"build_depth_less": "Ü", "build_depth_more": "+", "build_mirror": "M", "build_step_up": "PgUp", "build_place": "LMB"},
			"German")
	_check("expand fills the placeholders", InputSetup.expand("{build_undo} undo   [{build_depth_less}]") == "Y undo   [Ü]",
			InputSetup.expand("{build_undo} undo   [{build_depth_less}]"))
	InputSetup.set_layout({})
	_check("a new layout replaces the cached labels", InputSetup.label("build_undo") == "Z", InputSetup.label("build_undo"))


func _test_step_actions() -> void:
	var want := {"build_step_left": [KEY_LEFT, KEY_KP_4], "build_step_right": [KEY_RIGHT, KEY_KP_6],
			"build_step_away": [KEY_UP, KEY_KP_8], "build_step_near": [KEY_DOWN, KEY_KP_2],
			"build_step_up": [KEY_PAGEUP, KEY_KP_9], "build_step_down": [KEY_PAGEDOWN, KEY_KP_3],
			"build_confirm": [KEY_ENTER, KEY_KP_ENTER], "build_delete": [KEY_DELETE], "build_face": [KEY_X],
			"build_size_reset": [KEY_END]}
	for action: String in want:
		var got: Array = []
		if InputMap.has_action(action):
			for e in InputMap.action_get_events(action):
				got.append((e as InputEventKey).physical_keycode)
		_check("keys of " + action, got == (want[action] as Array), str(got))


## The blueprint dialog takes the keys out of the InputMap while it is open; its hints still name them.
func _test_muted() -> void:
	InputSetup.set_layout(GERMAN)
	InputMap.action_erase_events("build_undo")
	_check("an emptied action keeps its label", InputSetup.label("build_undo") == "Y", InputSetup.label("build_undo"))
	InputSetup.install()


func _test_hints() -> void:
	InputSetup.set_layout(GERMAN)
	_check("toast key hint", Notifications.key_hint("build_undo") == "[Y]", Notifications.key_hint("build_undo"))
	var help := InputSetup.expand("\n".join(BuildPanel.HELP))
	_check("build help names Y for undo", help.contains("Y undo"), help)
	var box := InputSetup.expand(BuildPanel.TOOL_HINT[BuildMode.Tool.BOX] as String)
	_check("the box hint names Ü and + for the depth", box.contains("Ü and + set the depth"), box)
	var all := "\n".join(BuildPanel.HELP) + "\n".join(Hud.HELP_LINES)
	for t: Variant in BuildPanel.TOOL_HINT.values():
		all += "\n" + (t as String)
	_check("no placeholder is left after expanding", not InputSetup.expand(all).contains("{"), InputSetup.expand(all))
	for t in BuildPanel.TOOLS:
		_check("tool %s names an action" % t["label"], InputMap.has_action(t["action"] as String), str(t))
	InputSetup.set_layout({})


## A string under src/ui must not type out a letter or punctuation key that an action uses: it would be the US one.
func _test_source() -> void:
	var letters := ""
	for action in InputMap.get_actions():
		if action.begins_with("ui_"):
			continue
		var l := InputSetup.label(action).trim_prefix("Shift+")
		if l.length() == 1 and l >= "A" and l <= "Z" and not letters.contains(l):
			letters += l
	# A lone capital of an action, "WASD", or the bracket and comma / period pairs.
	var rx := RegEx.create_from_string("(?<![A-Za-z0-9_{\\\\'-])[%s](?![A-Za-z0-9_}'-])|WASD|\\[ \\]|\\[ and \\]|(?<![A-Za-z])[,.] [,.](?![A-Za-z])" % letters)
	var bad: Array[String] = []
	var seen := 0
	for f in DirAccess.get_files_at("res://src/ui"):
		if not f.ends_with(".gd"):
			continue
		var line_no := 0
		for line in FileAccess.get_file_as_string("res://src/ui/" + f).split("\n"):
			line_no += 1
			for s in _strings(line):
				seen += 1
				if not ALLOWED.has(s) and rx.search(s) != null:
					bad.append("%s:%d \"%s\"" % [f, line_no, s])
	_check("the scan reads the strings of src/ui", seen > 500, str(seen))
	_check("no typed out key letter in src/ui", bad.is_empty(), "\n  " + "\n  ".join(bad))


## The contents of the "..." literals of one line; a comment ends it.
func _strings(line: String) -> Array[String]:
	var out: Array[String] = []
	var cur := ""
	var inside := false
	var i := 0
	while i < line.length():
		var c := line[i]
		if inside:
			if c == "\\":
				cur += line.substr(i, 2)
				i += 1
			elif c == "\"":
				out.append(cur)
				cur = ""
				inside = false
			else:
				cur += c
		elif c == "\"":
			inside = true
		elif c == "#":
			break
		i += 1
	return out
