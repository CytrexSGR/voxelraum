class_name InputSetup
extends RefCounted
## Registers all InputMap actions: keyboard/mouse and gamepad side by side.

const DEADZONE := 0.2
## Godot has no signal for a changed keyboard layout: labels are asked again after this long.
const LABEL_TTL_MSEC := 1000
## Short forms where `OS.get_keycode_string` is long or the key has no printable character.
const KEY_SHORT := {KEY_ESCAPE: "Esc", KEY_PAGEUP: "PgUp", KEY_PAGEDOWN: "PgDn", KEY_DELETE: "Del", KEY_ENTER: "Enter",
	KEY_KP_ENTER: "Num Enter", KEY_CTRL: "Ctrl", KEY_SHIFT: "Shift", KEY_ALT: "Alt", KEY_SPACE: "Space"}
const MOUSE_SHORT := {MOUSE_BUTTON_LEFT: "LMB", MOUSE_BUTTON_RIGHT: "RMB", MOUSE_BUTTON_MIDDLE: "MMB",
	MOUSE_BUTTON_WHEEL_UP: "Wheel up", MOUSE_BUTTON_WHEEL_DOWN: "Wheel down"}

## Where a key is read: two actions may share a key only when these do not overlap.
const FLIGHT := 1
const BUILD := 2
const MAP := 4
## The free camera of the inspector (`InspectorCam`).
const INSPECT := 8
## Watch and photo mode (`PhotoMode`): the camera is away from the ship.
const WATCH := 16
const EVERYWHERE := FLIGHT | BUILD | MAP | INSPECT | WATCH
## Every action with a key, grouped, as the options screen and the F1 list show it: [action, text, where it is read].
## An "action" that starts with "=" is no action but a key that is read directly: the text after "=" names it.
const GROUPS: Array = [
	["Fly", [
		["=Mouse", "Aim", FLIGHT],
		["thrust_forward", "Thrust forward", FLIGHT | BUILD | INSPECT], ["thrust_back", "Thrust back", FLIGHT | BUILD | INSPECT],
		["strafe_left", "Strafe left", FLIGHT | BUILD | INSPECT], ["strafe_right", "Strafe right", FLIGHT | BUILD | INSPECT],
		["thrust_up", "Up", FLIGHT | BUILD], ["thrust_down", "Down", FLIGHT | BUILD],
		["roll_left", "Roll left", FLIGHT | INSPECT], ["roll_right", "Roll right", FLIGHT | INSPECT],
		["boost", "Boost", FLIGHT], ["brake", "Full brake", FLIGHT], ["free_look", "Free look", FLIGHT],
		["pick_target", "Pick target", FLIGHT],
		["toggle_view", "First / third person", FLIGHT], ["zoom_in", "Zoom in", FLIGHT], ["zoom_out", "Zoom out", FLIGHT],
		["eject", "Eject (hold)", FLIGHT], ["shuttle_home", "Shuttle home", FLIGHT], ["fly_there", "Fly there", FLIGHT],
	]],
	["Fight", [
		["fire", "Laser and guns", FLIGHT], ["fire_secondary", "Missiles", FLIGHT], ["toggle_mode", "Mining / combat", FLIGHT],
		["turret_mode", "Turret mode", FLIGHT], ["hangar_mode", "Drone mode", FLIGHT], ["raid_station", "Raid station (hold)", FLIGHT],
		["pay_toll", "Pay a warlord's toll", FLIGHT],
		["target_subsystem", "Aim at a subsystem", FLIGHT],
	]],
	["Build", [
		["build_toggle", "Build mode on / off", FLIGHT | BUILD], ["build_switch", "Station / ship", BUILD],
		["build_place", "Place", BUILD], ["build_remove", "Remove", BUILD], ["=1 to 9", "Pick a block", BUILD],
		["build_group_next", "Next block group", BUILD], ["build_tool_box", "Box tool", BUILD], ["build_tool_copy", "Copy tool", BUILD],
		["build_tool_paste", "Paste tool", BUILD], ["build_tool_paint", "Paint tool", BUILD], ["build_tool_replace", "Replace tool", BUILD], ["build_colour_next", "Next colour", BUILD],
		["build_flip", "Flip the copy", BUILD], ["build_tumble", "Tumble the copy", BUILD], ["build_radial", "x4 symmetry", BUILD],
		["build_library", "Blueprint library", BUILD], ["build_rotate_left", "Turn / roll left", BUILD],
		["build_rotate_right", "Turn / roll right", BUILD], ["build_depth_less", "Box less deep", BUILD],
		["build_depth_more", "Box deeper", BUILD], ["build_mirror", "Mirror x", BUILD], ["build_mirror_y", "Mirror y", BUILD],
		["build_mirror_z", "Mirror z", BUILD], ["build_focus", "Focus on cursor", BUILD], ["build_upgrade", "Upgrade shipyard", BUILD],
		["build_style_next", "Next style", BUILD], ["build_style_prev", "Previous style", BUILD], ["build_undo", "Undo", BUILD],
		["build_redo", "Redo", BUILD], ["build_step_left", "Step left", BUILD], ["build_step_right", "Step right", BUILD],
		["build_step_away", "Step away", BUILD], ["build_step_near", "Step closer", BUILD], ["build_step_up", "Step up", BUILD],
		["build_step_down", "Step down", BUILD], ["build_confirm", "Place at ghost", BUILD], ["build_delete", "Remove at ghost", BUILD],
		["build_face", "Match face", BUILD], ["build_size_reset", "Reset ghost size", BUILD],
		["build_piece", "Piece size", BUILD],
	]],
	["Screens", [
		["pause", "Pause / close", EVERYWHERE], ["help", "All keys", EVERYWHERE], ["galaxy_map", "Galaxy map", FLIGHT | MAP],
		["system_map", "System map", FLIGHT | MAP], ["map_switch", "Switch map", MAP], ["=F", "Galaxy map: fronts", MAP], ["=G", "Galaxy map: prices", MAP],
		["=Enter", "Map: set route", MAP], ["radar_toggle", "Radar on / off", FLIGHT], ["radar_range", "Radar range", FLIGHT],
		["station_menu", "Station menu", FLIGHT], ["leads", "Opportunities", FLIGHT], ["mission_log", "Missions", FLIGHT | BUILD], ["log_page", "Goals, chronicle and story", FLIGHT],
		["raid_report", "Raid report", FLIGHT | BUILD], ["faction_message", "Faction message", FLIGHT], ["spawn_menu", "Spawn menu (creative)", FLIGHT | BUILD],
		["agent_handover", "Autopilot on / off", FLIGHT], ["agents_panel", "Agents", FLIGHT | BUILD], ["world_board", "World board", FLIGHT],
		["watch", "Watch target / stop", FLIGHT], ["watch_next", "Watch: next", WATCH], ["watch_prev", "Watch: previous", WATCH],
		["photo_mode", "Photo mode", FLIGHT | BUILD], ["photo_shot", "Photo: save picture", WATCH], ["photo_pause", "Photo: pause", WATCH],
		["inspector", "Inspector", EVERYWHERE], ["inspector_up", "Inspector: up", INSPECT], ["inspector_down", "Inspector: down", INSPECT], ["hints_toggle", "Hints on / off", EVERYWHERE],
		["quick_save", "Quick save", FLIGHT | BUILD], ["quick_load", "Quick load", FLIGHT | BUILD],
		["restart", "Load last save", FLIGHT], ["fullscreen", "Full screen", EVERYWHERE], ["debug_info", "Frame rate", EVERYWHERE],
	]],
]
## Actions whose key is part of the design (Esc, the wheel, the mouse buttons of the build mode): shown, not changeable.
const FIXED: Array[String] = ["pause", "zoom_in", "zoom_out", "build_place", "build_remove"]

## The faction heads are on in this process: only then is there a "faction_message" action (`Main` sets it before `install`).
static var heads := false
## This process plays a lasting world: only then is there a "world_board" action (`Main` sets it before `install`).
static var world := false
## action -> the player's key for it (see `code_of`); `install` puts it in place of the first key or mouse button.
static var bindings: Dictionary = {}
## action -> the key it has without `bindings`.
static var _defaults: Dictionary = {}
## action -> its first key or mouse event as installed (a dialog may take the keys out of the InputMap for a while).
static var _first: Dictionary = {}
static var _labels: Dictionary = {}
static var _labels_msec := 0
static var _layout: Dictionary = {}
static var _placeholder: RegEx


static func _key(code: Key) -> InputEventKey:
	var e := InputEventKey.new()
	e.physical_keycode = code
	return e


static func _mouse(button: MouseButton) -> InputEventMouseButton:
	var e := InputEventMouseButton.new()
	e.button_index = button
	return e


static func _pad(button: JoyButton) -> InputEventJoypadButton:
	var e := InputEventJoypadButton.new()
	e.button_index = button
	return e


static func _axis(axis: JoyAxis, value: float) -> InputEventJoypadMotion:
	var e := InputEventJoypadMotion.new()
	e.axis = axis
	e.axis_value = value
	return e


static func _add(action: String, events: Array) -> void:
	for i in events.size():
		var first := code_of(events[i] as InputEvent)
		if first != 0:
			_defaults[action] = first
			if bindings.has(action):
				events[i] = event_of(bindings[action] as int)
			break
	if InputMap.has_action(action):
		InputMap.erase_action(action)
	InputMap.add_action(action, DEADZONE)
	for e: InputEvent in events:
		InputMap.action_add_event(action, e)
		if not _first.has(action) and (e is InputEventKey or e is InputEventMouseButton):
			_first[action] = e


## A key or mouse button as one number: the physical key with its modifier masks, or minus the button. 0: neither.
static func code_of(e: InputEvent) -> int:
	var mb := e as InputEventMouseButton
	if mb != null:
		return -mb.button_index
	var k := e as InputEventKey
	if k == null:
		return 0
	return int(k.physical_keycode) | (KEY_MASK_SHIFT if k.shift_pressed else 0) | (KEY_MASK_CTRL if k.ctrl_pressed else 0) \
			| (KEY_MASK_ALT if k.alt_pressed else 0)


static func event_of(code: int) -> InputEvent:
	if code < 0:
		return _mouse((-code) as MouseButton)
	var e := _key((code & KEY_CODE_MASK) as Key)
	e.shift_pressed = (code & KEY_MASK_SHIFT) != 0
	e.ctrl_pressed = (code & KEY_MASK_CTRL) != 0
	e.alt_pressed = (code & KEY_MASK_ALT) != 0
	return e


## True for a number a settings file may give an action.
static func valid_code(code: int) -> bool:
	if code < 0:
		return -code in [MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT, MOUSE_BUTTON_MIDDLE, MOUSE_BUTTON_XBUTTON1, MOUSE_BUTTON_XBUTTON2]
	var key := code & KEY_CODE_MASK
	return key != 0 and key != KEY_ESCAPE


## The GROUPS row of an action, empty when it has none.
static func row(action: String) -> Array:
	for g: Array in GROUPS:
		for r: Array in g[1]:
			if r[0] == action:
				return r
	return []


## False for a row of `GROUPS` whose action this game does not have: the key lists leave it out.
static func listed(action: String) -> bool:
	if action == "world_board":
		return world
	if action == "leads":
		return not world   # no page of opportunities in the lasting world
	if action.begins_with("inspector") and OS.has_feature("template"):
		return false   # a tool of the project, an exported build has none
	return heads or action != "faction_message"


static func rebindable(action: String) -> bool:
	return not action.begins_with("=") and not row(action).is_empty() and not FIXED.has(action)


## The number of the action's first key or mouse button.
static func primary(action: String) -> int:
	return code_of(_first_event(action))


## What else reads `code` where `action` is read: an action, "=text" for a key that is read directly, "" for nothing.
static func clash(action: String, code: int) -> String:
	var all := clashes(action, code)
	return all[0] if not all.is_empty() else ""


## All of `clash`: one key may serve two actions that are never read together (M: "Mirror x" and "System map"), and an
## action read in both places meets both. A fixed key stands alone.
static func clashes(action: String, code: int) -> Array[String]:
	if code == 0:
		return []   # no key at all; pad-only events have the same 0
	var where := row(action)[2] as int
	var key := code & KEY_CODE_MASK if code > 0 else 0
	if key == KEY_ESCAPE:
		return ["pause"]
	if where & BUILD and code == -MOUSE_BUTTON_MIDDLE:
		return ["=Middle drag pan"]   # read directly by the build mode, like the fixed keys
	if where & BUILD and key >= KEY_1 and key <= KEY_9:
		return ["=1 to 9"]
	if where & MAP and key == KEY_F:
		return ["=F"]
	if where & MAP and key == KEY_G:
		return ["=G"]   # the price layer of the galaxy map
	if where & MAP and (key == KEY_ENTER or key == KEY_KP_ENTER):
		return ["=Enter"]
	var found: Array[String] = []
	for g: Array in GROUPS:
		for r: Array in g[1]:
			var other := r[0] as String
			if other == action or not InputMap.has_action(other) or (r[2] as int) & where == 0:
				continue
			for e in InputMap.action_get_events(other):
				if code_of(e) == code:
					found.append(other)
					break
	return found


## Gives `action` the key `code` and installs the actions anew.
static func rebind(action: String, code: int) -> void:
	if code == (_defaults.get(action, 0) as int):
		bindings.erase(action)
	else:
		bindings[action] = code
	install()


static func reset_bindings() -> void:
	bindings.clear()
	install()


## What the key of the action's first keyboard or mouse event is called on the present keyboard layout ("Y" for
## build_undo on a German keyboard, "Shift+Y", "PgUp", "LMB"); headless or unknown: the physical name. "" without one.
static func label(action: String) -> String:
	var now := Time.get_ticks_msec()
	if now - _labels_msec > LABEL_TTL_MSEC:
		_labels.clear()
		_labels_msec = now
	if not _labels.has(action):
		_labels[action] = _event_label(_first_event(action))
	return _labels[action] as String


## `text` with every "{action}" replaced by the label of that action.
static func expand(text: String) -> String:
	if _placeholder == null:
		_placeholder = RegEx.create_from_string("\\{([a-z0-9_]+)\\}")
	var out := ""
	var from := 0
	for m in _placeholder.search_all(text):
		var name := m.get_string(1)
		out += text.substr(from, m.get_start() - from) + (_step_keys() if name == "arrows" else label(name))
		from = m.get_end()
	return out + text.substr(from)


## "{arrows}" in a text: the four step keys of the build mode, "Arrows" while they are the arrow keys.
static func _step_keys() -> String:
	var keys := PackedStringArray()
	for a: String in ["build_step_left", "build_step_right", "build_step_away", "build_step_near"]:
		keys.append(label(a))
	return "Arrows" if "/".join(keys) == "Left/Right/Up/Down" else "/".join(keys)


## The name of one key number (see `code_of`) on the present layout.
static func code_label(code: int) -> String:
	return _event_label(event_of(code))


## For tests: physical key -> label instead of asking the DisplayServer; {} asks it again.
static func set_layout(map: Dictionary) -> void:
	_layout = map
	_labels.clear()


static func _first_event(action: String) -> InputEvent:
	if InputMap.has_action(action):
		for e in InputMap.action_get_events(action):
			if e is InputEventKey or e is InputEventMouseButton:
				return e
	return _first.get(action) as InputEvent


static func _event_label(e: InputEvent) -> String:
	var mb := e as InputEventMouseButton
	if mb != null:
		return MOUSE_SHORT.get(mb.button_index, "Mouse %d" % mb.button_index) as String
	var k := e as InputEventKey
	if k == null:
		return ""
	# The built-in ui_* actions carry a keycode, which already is the layout's.
	var code := _on_layout(k.physical_keycode) if k.physical_keycode != KEY_NONE else k.keycode
	var mods := ("Ctrl+" if k.ctrl_pressed else "") + ("Alt+" if k.alt_pressed else "") + ("Shift+" if k.shift_pressed else "")
	return mods + _key_name(code)


static func _on_layout(physical: Key) -> Key:
	if not _layout.is_empty():
		return _layout.get(physical, physical) as Key
	# Godot 4.7.2 on X11 looks the comma key up as the numpad's decimal key and answers "." (measured on us and de).
	if DisplayServer.get_name() == "headless" or physical == KEY_COMMA:
		return physical
	var printed := DisplayServer.keyboard_get_label_from_physical(physical)
	return printed if printed != KEY_NONE else physical


static func _key_name(code: Key) -> String:
	if KEY_SHORT.has(code):
		return KEY_SHORT[code] as String
	if code > KEY_SPACE and code < KEY_SPECIAL:
		return String.chr(code).to_upper()
	return OS.get_keycode_string(code)


static func install() -> void:
	_first.clear()
	_labels.clear()
	_add("thrust_forward", [_key(KEY_W), _axis(JOY_AXIS_LEFT_Y, -1.0)])
	_add("thrust_back", [_key(KEY_S), _axis(JOY_AXIS_LEFT_Y, 1.0)])
	_add("strafe_left", [_key(KEY_A), _axis(JOY_AXIS_LEFT_X, -1.0)])
	_add("strafe_right", [_key(KEY_D), _axis(JOY_AXIS_LEFT_X, 1.0)])
	_add("thrust_up", [_key(KEY_SPACE), _axis(JOY_AXIS_TRIGGER_RIGHT, 1.0)])
	_add("thrust_down", [_key(KEY_CTRL), _axis(JOY_AXIS_TRIGGER_LEFT, 1.0)])
	_add("roll_left", [_key(KEY_Q), _pad(JOY_BUTTON_LEFT_SHOULDER)])
	_add("roll_right", [_key(KEY_E), _pad(JOY_BUTTON_RIGHT_SHOULDER)])
	_add("boost", [_key(KEY_SHIFT), _pad(JOY_BUTTON_LEFT_STICK)])
	_add("brake", [_key(KEY_X), _pad(JOY_BUTTON_B)])
	_add("fire", [_mouse(MOUSE_BUTTON_LEFT), _pad(JOY_BUTTON_A)])
	_add("fire_secondary", [_mouse(MOUSE_BUTTON_RIGHT), _pad(JOY_BUTTON_RIGHT_STICK)])
	_add("eject", [_key(KEY_BACKSPACE)])
	_add("shuttle_home", [_key(KEY_HOME)])
	_add("fly_there", [_key(KEY_N)])
	_add("toggle_mode", [_key(KEY_TAB), _pad(JOY_BUTTON_BACK)])
	_add("toggle_view", [_key(KEY_V), _pad(JOY_BUTTON_Y)])
	_add("free_look", [_key(KEY_ALT), _pad(JOY_BUTTON_X)])
	_add("pick_target", [_mouse(MOUSE_BUTTON_MIDDLE)])
	_add("raid_station", [_key(KEY_P)])
	_add("zoom_in", [_mouse(MOUSE_BUTTON_WHEEL_UP)])
	_add("zoom_out", [_mouse(MOUSE_BUTTON_WHEEL_DOWN)])
	_add("aim_left", [_axis(JOY_AXIS_RIGHT_X, -1.0)])
	_add("aim_right", [_axis(JOY_AXIS_RIGHT_X, 1.0)])
	_add("aim_up", [_axis(JOY_AXIS_RIGHT_Y, -1.0)])
	_add("aim_down", [_axis(JOY_AXIS_RIGHT_Y, 1.0)])
	_add("restart", [_key(KEY_R)])
	_add("build_piece", [_key(KEY_R)])   # build mode only; R in flight stays "restart"
	_add("help", [_key(KEY_F1)])
	_add("spawn_menu", [_key(KEY_F2)])
	_add("hints_toggle", [_key(KEY_H)])
	_add("debug_info", [_key(KEY_F3)])
	_add("fullscreen", [_key(KEY_F11)])
	_add("pause", [_key(KEY_ESCAPE)])
	_add("build_toggle", [_key(KEY_B)])
	_add("build_switch", [_key(KEY_TAB)])
	_add("build_mirror", [_key(KEY_M)])
	# Station symmetry (docs/plan-builder-1.md P2): M, comma and period are neighbours on the keyboard, x, y and z.
	_add("build_mirror_y", [_key(KEY_COMMA)])
	_add("build_mirror_z", [_key(KEY_PERIOD)])
	_add("build_upgrade", [_key(KEY_U)])
	_add("build_focus", [_key(KEY_F)])
	_add("build_place", [_mouse(MOUSE_BUTTON_LEFT)])
	_add("build_remove", [_mouse(MOUSE_BUTTON_RIGHT)])
	# Build 2 (build mode only; Q/E are roll in flight, which is off while building)
	_add("build_rotate_left", [_key(KEY_Q)])
	_add("build_rotate_right", [_key(KEY_E)])
	_add("build_tool_box", [_key(KEY_G)])
	_add("build_tool_copy", [_key(KEY_C)])
	_add("build_tool_paste", [_key(KEY_P)])
	_add("build_tool_paint", [_key(KEY_K)])
	_add("build_tool_replace", [_key(KEY_T)])   # build mode only; T in flight stays "station_menu"
	_add("build_flip", [_key(KEY_V)])           # build mode only; V in flight stays "toggle_view"
	_add("build_tumble", [_key(KEY_J)])         # Shift: the other axis; J in flight stays "galaxy_map"
	_add("build_radial", [_key(KEY_SLASH)])
	_add("build_colour_next", [_key(KEY_N)])
	_add("build_depth_less", [_key(KEY_BRACKETLEFT)])
	_add("build_depth_more", [_key(KEY_BRACKETRIGHT)])
	_add("build_group_next", [_key(KEY_0)])
	_add("build_library", [_key(KEY_L)])
	# World 1 (docs/plan-world-1.md, controls)
	_add("galaxy_map", [_key(KEY_J), _pad(JOY_BUTTON_DPAD_UP)])
	_add("station_menu", [_key(KEY_T), _pad(JOY_BUTTON_DPAD_RIGHT)])
	_add("mission_log", [_key(KEY_O), _pad(JOY_BUTTON_DPAD_LEFT)])
	_add("log_page", [_key(KEY_L)])
	# Opportunities (docs/plan-sandbox-10-leads.md), flight only. G is the hangar drones in flight; this physical key ("Z" on a
	# German keyboard, beside T) is only read in build mode otherwise (build_style_next).
	_add("leads", [_key(KEY_Y)])
	_add("raid_report", [_key(KEY_I)])
	if heads:
		_add("faction_message", [_key(KEY_U)])
	elif InputMap.has_action("faction_message"):
		InputMap.erase_action("faction_message")
	_add("turret_mode", [_key(KEY_Z), _pad(JOY_BUTTON_DPAD_DOWN)])
	_add("pay_toll", [_key(KEY_K)])   # main reads it only outside build mode, where K is the paint tool
	_add("quick_save", [_key(KEY_F5)])
	_add("quick_load", [_key(KEY_F9)])
	_add("inspector", [_key(KEY_F12)])
	# Looking instead of flying (`PhotoMode`). The arrows, Enter and P are also build and map keys, which are not read then.
	_add("watch", [_key(KEY_F)])
	_add("watch_next", [_key(KEY_RIGHT), _key(KEY_DOWN)])
	_add("watch_prev", [_key(KEY_LEFT), _key(KEY_UP)])
	_add("photo_mode", [_key(KEY_F4)])
	_add("photo_shot", [_key(KEY_ENTER), _key(KEY_KP_ENTER)])
	_add("photo_pause", [_key(KEY_P)])
	# Y moves up and X moves down on a German keyboard. Physical keys: the one labelled Y there is KEY_Z.
	_add("inspector_up", [_key(KEY_Z)])
	_add("inspector_down", [_key(KEY_X)])
	# Multiplayer stage 1 (docs/plan-mp-stage1.md 1.9): F6 hands the ship to an agent pilot / takes it back, F7 the agents panel
	_add("agent_handover", [_key(KEY_F6)])
	_add("agents_panel", [_key(KEY_F7)])
	if world:   # the lasting world (docs/plan-server.md): a normal game keeps F8 free and its key list as it was
		_add("world_board", [_key(KEY_F8)])
	elif InputMap.has_action("world_board"):
		InputMap.erase_action("world_board")
	_add("build_style_next", [_key(KEY_Y)])
	var prev := _key(KEY_Y)
	prev.shift_pressed = true
	_add("build_style_prev", [prev])
	# Build undo/redo (docs/plan-builder-1.md P1). Not Ctrl+Z: Ctrl is "pan down" in build mode (thrust_down), so a
	# Ctrl chord would also move the camera. Z / Shift+Z are free there (turret_mode, also Z, is a flight key and the
	# controller is off while building).
	_add("build_undo", [_key(KEY_Z)])
	var redo := _key(KEY_Z)
	redo.shift_pressed = true
	_add("build_redo", [redo])
	# Build by steps (docs/plan-build-step.md), build mode only; Shift and Alt are read in the handler. Where these keys are
	# also read: X is brake (a flight key, the controller is off while building). Arrows, Enter, numpad Enter and the page keys are
	# the built-in ui_* actions: the maps and dialogs read them only while they are open, but a focused button or list takes them
	# before `_unhandled_input`. Delete, End and the numpad keys are read nowhere else.
	_add("build_step_left", [_key(KEY_LEFT), _key(KEY_KP_4)])
	_add("build_step_right", [_key(KEY_RIGHT), _key(KEY_KP_6)])
	_add("build_step_away", [_key(KEY_UP), _key(KEY_KP_8)])
	_add("build_step_near", [_key(KEY_DOWN), _key(KEY_KP_2)])
	_add("build_step_up", [_key(KEY_PAGEUP), _key(KEY_KP_9)])
	_add("build_step_down", [_key(KEY_PAGEDOWN), _key(KEY_KP_3)])
	_add("build_confirm", [_key(KEY_ENTER), _key(KEY_KP_ENTER)])
	_add("build_delete", [_key(KEY_DELETE)])
	_add("build_face", [_key(KEY_X)])
	_add("build_size_reset", [_key(KEY_END)])
	# System map and minimap (docs/plan-map.md). M, comma, period and Tab are also build-mode keys (build_mirror, build_mirror_y,
	# build_mirror_z, build_switch): every reader checks `not main._build_owns_escape()` and `not UiModal.typing(self)`.
	# map_switch (Tab, pad Y) is read only inside the two maps, where the controller is locked, so it cannot clash with
	# toggle_mode or toggle_view. The pad has no open button: every pad button is used in flight (the system map is reached from
	# the galaxy map with Y).
	_add("system_map", [_key(KEY_M)])
	_add("map_switch", [_key(KEY_TAB), _pad(JOY_BUTTON_Y)])
	_add("radar_toggle", [_key(KEY_COMMA)])
	_add("radar_range", [_key(KEY_PERIOD)])
	# Stage 2(a) (docs/plan-hangar.md): G cycles the hangar mode, C cycles the target's subsystem. Both are flight keys; in build mode
	# G and C are build_tool_box and build_tool_copy, and the controller is off there. The pad has no free button left.
	_add("hangar_mode", [_key(KEY_G)])
	_add("target_subsystem", [_key(KEY_C)])
