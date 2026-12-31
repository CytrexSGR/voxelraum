class_name Settings
extends RefCounted
## What the player chose in the options screen: sound, mouse, camera, window and keys. Kept in user://settings.cfg, apart
## from the saves (the graphics level of `Look` lives in the same file). Only what was chosen is stored; a missing, damaged
## or wrongly typed entry means the default.

const MASTER := &"Master"
const MUSIC := &"Music"
## Music sits under the game until he turns it up.
const MUSIC_DEFAULT := 0.8
const EFFECTS := &"Effects"
const BUSES: Array[StringName] = [MASTER, MUSIC, EFFECTS]
const SENS_MIN := 0.25
const SENS_MAX := 3.0
const FOV_MIN := 60.0
const FOV_MAX := 110.0

## Pirate raids of a campaign (`RaidDirector`): "often" (the default: the base is there to be defended, docs/vision.md) is
## every few minutes, "call" only from the pause screen.
const RAID_PACE_DEFAULT := "often"
const RAID_PACES: Array[String] = ["off", "call", "rare", "often"]
const RAID_PACE_NAMES: Array[String] = ["off", "when I call", "rare", "often"]

static var path := Look.PATH
static var raid_pace := RAID_PACE_DEFAULT
## Factor on `Tuning.mouse_sens`.
static var mouse_scale := 1.0
static var invert_y := false
static var _cfg := ConfigFile.new()
static var _booted := false


## Once per process, before the first picture. `video`: also set the window as stored (not in a scripted run).
static func boot(video := true) -> void:
	if _booted:
		return
	_booted = true
	load_file()
	if video:
		apply_video()


## Reads the file at `path` and applies sound, mouse, field of view and keys (the keys act from the next `InputSetup.install`).
static func load_file() -> void:
	_cfg = ConfigFile.new()
	if _cfg.load(path) != OK:
		_cfg = ConfigFile.new()   # a damaged file may be half read
	ensure_buses()
	for bus in BUSES:
		_apply_volume(bus)
	mouse_scale = _number("mouse", "sensitivity", 1.0, SENS_MIN, SENS_MAX)
	invert_y = _flag("mouse", "invert_y", false)
	var pace: Variant = _cfg.get_value("game", "raids", RAID_PACE_DEFAULT)
	raid_pace = pace as String if pace is String and RAID_PACES.has(pace as String) else RAID_PACE_DEFAULT
	if _cfg.has_section_key("camera", "fov"):
		Tuning.g().fov = _number("camera", "fov", Tuning.g().fov, FOV_MIN, FOV_MAX)
	InputSetup.bindings.clear()
	if _cfg.has_section("keys"):
		for action in _cfg.get_section_keys("keys"):
			var code: Variant = _cfg.get_value("keys", action)
			if code is int and InputSetup.rebindable(action) and InputSetup.valid_code(code as int):
				InputSetup.bindings[action] = code


## The game has one bus of its own; music and effects get theirs here.
static func ensure_buses() -> void:
	for bus in BUSES:
		if AudioServer.get_bus_index(bus) < 0:
			AudioServer.add_bus()
			AudioServer.set_bus_name(AudioServer.bus_count - 1, bus)


static func volume(bus: StringName) -> float:
	return _number("audio", bus.to_lower(), MUSIC_DEFAULT if bus == MUSIC else 1.0, 0.0, 1.0)


static func set_volume(bus: StringName, v: float) -> void:
	_put("audio", bus.to_lower(), v)
	_apply_volume(bus)


static func set_mouse_scale(v: float) -> void:
	mouse_scale = clampf(v, SENS_MIN, SENS_MAX)
	_put("mouse", "sensitivity", mouse_scale)


static func set_invert_y(on: bool) -> void:
	invert_y = on
	_put("mouse", "invert_y", on)


static func set_raid_pace(pace: String) -> void:
	raid_pace = pace if RAID_PACES.has(pace) else RAID_PACE_DEFAULT
	_put("game", "raids", raid_pace)


static func set_fov(v: float) -> void:
	Tuning.g().fov = clampf(v, FOV_MIN, FOV_MAX)
	_put("camera", "fov", Tuning.g().fov)


static func is_fullscreen() -> bool:
	return DisplayServer.window_get_mode() in [DisplayServer.WINDOW_MODE_FULLSCREEN, DisplayServer.WINDOW_MODE_EXCLUSIVE_FULLSCREEN]


static func set_fullscreen(on: bool) -> void:
	_put("video", "fullscreen", on)
	apply_video()


static func vsync() -> bool:
	return DisplayServer.window_get_vsync_mode() != DisplayServer.VSYNC_DISABLED


static func set_vsync(on: bool) -> void:
	_put("video", "vsync", on)
	apply_video()


## Sets the window as chosen; what was never chosen stays as the game was started.
static func apply_video() -> void:
	if _cfg.has_section_key("video", "fullscreen"):
		var full := _flag("video", "fullscreen", false)
		if full != is_fullscreen():
			DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_FULLSCREEN if full else DisplayServer.WINDOW_MODE_WINDOWED)
	if _cfg.has_section_key("video", "vsync"):
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_ENABLED if _flag("video", "vsync", true) else DisplayServer.VSYNC_DISABLED)


## Stores `InputSetup.bindings`.
static func save_keys() -> void:
	if _cfg.has_section("keys"):
		_cfg.erase_section("keys")
	for action: String in InputSetup.bindings:
		_cfg.set_value("keys", action, InputSetup.bindings[action])
	_save()


static func _apply_volume(bus: StringName) -> void:
	AudioServer.set_bus_volume_db(AudioServer.get_bus_index(bus), linear_to_db(maxf(volume(bus), 0.0001)))


static func _number(section: String, key: String, fallback: float, low: float, high: float) -> float:
	var v: Variant = _cfg.get_value(section, key, fallback)
	if not (v is float or v is int) or not is_finite(v as float):
		return fallback
	return clampf(v as float, low, high)


static func _flag(section: String, key: String, fallback: bool) -> bool:
	var v: Variant = _cfg.get_value(section, key, fallback)
	return v as bool if v is bool else fallback


static func _put(section: String, key: String, v: Variant) -> void:
	_cfg.set_value(section, key, v)
	_save()


static func _save() -> void:
	var out := ConfigFile.new()
	if out.load(path) != OK:
		out = ConfigFile.new()
	if out.has_section("keys"):
		out.erase_section("keys")
	for section in _cfg.get_sections():
		if section == "graphics":
			continue   # `Look` writes it
		for key in _cfg.get_section_keys(section):
			out.set_value(section, key, _cfg.get_value(section, key))
	out.save(path)
