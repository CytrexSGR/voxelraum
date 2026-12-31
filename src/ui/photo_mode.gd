class_name PhotoMode
extends Node
## Looking instead of flying (actions "watch" and "photo_mode"). WATCH orbits the picked ship or station, else the own one,
## with a caption; PHOTO shows the same without any text and can roll, change the lens, pause and save a picture. Both are
## view state only: the ship flies on with hands off (a UiModal lock) and nothing in the simulation reads the camera.
## A child of the `PlayerController`, so it needs nothing from `Main`; in a bare test scene it does nothing.

enum View { OFF, WATCH, PHOTO }

## A press on one of these ends watching and reaches the ship. Boost is not among them: it is Shift, which goes with the
## watch key to the next target, and boosts nothing without a thrust key.
const FLIGHT_KEYS: Array[StringName] = [&"thrust_forward", &"thrust_back", &"thrust_up", &"thrust_down", &"strafe_left",
	&"strafe_right", &"roll_left", &"roll_right", &"brake"]
## Closest and furthest camera distance: metres, and per metre of the body's longest side.
const NEAR_M := 4.0
const NEAR_PER_SIDE := 0.3
const FAR_M := 400.0
const FAR_PER_SIDE := 3.0
const START_M := 12.0
const START_PER_SIDE := 1.1
const FOV_MIN := 15.0
const FOV_MAX := 110.0
const FOV_STEP := 1.12
const ROLL_SPEED := 1.2
const STICK_PX_S := 900.0
const MESSAGE_S := 5.0
const HELP_S := 6.0

var view := View.OFF
## Folder of the pictures; tests change it.
var pictures_dir := ""
## Returns the frame as an Image, null when there is none; tests hand in their own.
var grab: Callable = _grab_frame

var _m: Main
var _target: VoxelBody
var _player: Ship
var _system := -1
var _hp_lost := 0.0
var _shield := 0.0
var _shield_cap := 0.0
var _paused := false
var _drag := false
var _message := ""
var _message_t := 0.0
var _help_t := 0.0
var _cam_mode := Node.PROCESS_MODE_INHERIT
## What photo mode hid or stopped and puts back: [object, property, value before].
var _undo: Array[Array] = []
## The build view as it was, empty outside build mode.
var _build_view: Dictionary = {}
var _menu_was_open := false
var _layer: CanvasLayer
var _title: Label
var _details: Label
var _activity: Label
var _hint: Label


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	pictures_dir = OS.get_system_dir(OS.SYSTEM_DIR_PICTURES).path_join("voxelraum") + "/"
	var n := get_parent()
	while n != null and not n is Main:
		n = n.get_parent()
	_m = n as Main
	_build_caption()
	set_process(false)


func _exit_tree() -> void:
	# A load or a new game frees the scene under the view: only what outlives the scene is put back.
	if view == View.OFF:
		return
	view = View.OFF
	if _paused:
		get_tree().paused = false
	UiModal.close(self)


## The caption: what is watched, then class and faction, then what it is doing (empty when it does not say).
func caption_lines() -> PackedStringArray:
	return PackedStringArray([_title.text, _details.text, _activity.text])


## The last line said about a picture, "" once it has faded.
func message() -> String:
	return _message


# --- start and end ---------------------------------------------------------------------------

func _may_start() -> bool:
	return _m != null and not _m.observer and _m.autoplay_dir == "" and not InspectorBoot.watching and not StartScreen.title_open \
			and not get_tree().paused and is_instance_valid(_m.player) and _m.player.alive and is_instance_valid(_m.cam) \
			and _m.jump.state == JumpController.State.IDLE and not UiModal.typing(self)


func _start(to: View) -> bool:
	if not _may_start():
		return false
	var building := _m.build != null and _m.build.active
	var menu := UiModal.is_open() and UiModal.top() == _m.station_menu
	if to == View.WATCH and (building or UiModal.is_open()):
		return false
	if UiModal.is_open() and not menu:
		return false
	var body := _m.build.target if building and is_instance_valid(_m.build.target) else _default_target()
	if menu:
		_m.station_menu.close()
	_menu_was_open = menu
	_build_view = {}
	if building:
		var c := _m.cam
		_build_view = {"target": c.orbit_target, "anchor": c._orbit_anchor, "yaw": c.orbit_yaw, "pitch": c.orbit_pitch,
			"dist": c.orbit_dist, "roll": c.orbit_roll, "focus": c.orbit_focus}
		_hide_build()
	view = to
	_player = _m.player
	_system = _m.state.current_system
	_paused = false
	_drag = false
	_message = ""
	_message_t = 0.0
	_help_t = HELP_S
	_note_health()
	UiModal.open(self)
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	_m.hud.set_shown(false)
	if to == View.PHOTO:
		_hide_labels()
	_cam_mode = _m.cam.process_mode
	_m.cam.process_mode = Node.PROCESS_MODE_ALWAYS
	_orbit(body)
	_layer.visible = true
	set_process(true)
	_refresh()
	return true


## Back to flight or build mode. `asked`: the player ended it, so the station menu it closed comes back.
func stop(asked := false) -> void:
	if view == View.OFF:
		return
	view = View.OFF
	set_process(false)
	_layer.visible = false
	if _paused:
		get_tree().paused = false
		_paused = false
	UiModal.close(self)
	if UiModal.is_open():
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE   # another screen came up meanwhile and keeps the lock
	for u: Array in _undo:
		if is_instance_valid(u[0]):
			(u[0] as Object).set(u[1] as StringName, u[2])
	_undo.clear()
	_m.hud.set_shown(true)
	var c := _m.cam
	c.process_mode = _cam_mode
	var built: Variant = _build_view.get("target")
	if _m.build.active and built != null and is_instance_valid(built):
		c.orbit_begin(built as VoxelBody)
		c._orbit_anchor = _build_view["anchor"] as Vector3
		c.orbit_yaw = _build_view["yaw"] as float
		c.orbit_pitch = _build_view["pitch"] as float
		c.orbit_dist = _build_view["dist"] as float
		c.orbit_roll = _build_view["roll"] as float
		c.orbit_focus = _build_view["focus"] as Vector3
	else:
		c.orbit_end()
		c.orbit_follow = false
		c.orbit_fov = 0.0
	_target = null
	if asked and _menu_was_open and _m.docked_at != "" and not UiModal.is_open():
		_m.station_menu.open_for(_m.docked_at)


## From watching into photo mode, on the same target.
func _to_photo() -> void:
	view = View.PHOTO
	_help_t = HELP_S
	_hide_labels()
	_refresh()


func _swap(o: Object, property: StringName, value: Variant) -> void:
	_undo.append([o, property, o.get(property)])
	o.set(property, value)


## The build view without its ghost, planes, grid and mood; build mode itself stands still meanwhile.
func _hide_build() -> void:
	var b := _m.build
	_swap(b, &"process_mode", Node.PROCESS_MODE_DISABLED)
	if b._ghost != null:
		b._ghost.hide_all()
	for pv in b._plane_views:
		pv.visible = false
	BuildMode._fade(_m.player, false)
	BuildMode._fade(_m.station, false)
	var feel := _m.get_node_or_null("BuildFeel")
	if feel == null:
		return
	_swap(feel, &"process_mode", Node.PROCESS_MODE_DISABLED)
	if feel is Node3D:
		_swap(feel, &"visible", false)
	for l: Node in feel.find_children("*", "CanvasLayer", true, false):
		_swap(l, &"visible", false)


## Texts that float in the world (gate names, the build cursor's).
func _hide_labels() -> void:
	for l: Node in _m.find_children("*", "Label3D", true, false):
		if (l as Label3D).visible:
			_swap(l, &"visible", false)


# --- what is looked at -----------------------------------------------------------------------

## The picked ship or station; without one the own station while docked there, else the own ship.
func _default_target() -> VoxelBody:
	var nav := _m.nav
	if nav.valid(_m.state.current_system):
		var b := nav.node() as VoxelBody
		if b != null and b.is_inside_tree() and b.grid != null:
			return b
	if _m.docked_at == "home" and is_instance_valid(_m.station) and _m.station.is_inside_tree():
		return _m.station
	return _m.player


func _orbit(body: VoxelBody) -> void:
	_target = body
	var side := ShipCamera.built_extent(body)
	var near_m := maxf(NEAR_M, side * NEAR_PER_SIDE)
	_m.cam.orbit_watch(body, near_m, maxf(FAR_M, side * FAR_PER_SIDE), maxf(START_M, side * START_PER_SIDE))


## Everything to go through with the arrows: the own ship and what the radar knows of ships and stations, nearest to the own
## ship first. So watching shows nothing the player could not have picked.
func _targets() -> Array[VoxelBody]:
	var out: Array[VoxelBody] = [_m.player]
	_m.scan.dirty = true
	for it in _m.scan.items(_m):
		var kind := it["kind"] as int
		if kind != MapMath.K_SHIP and kind != MapMath.K_STATION:
			continue
		var ref := it["ref"] as WeakRef
		var b := ref.get_ref() as VoxelBody if ref != null else null
		if b != null and b != _m.player and not b is Drone and b.is_inside_tree() and b.grid != null:
			out.append(b)
	var from := _m.player.global_position
	out.sort_custom(func(a: VoxelBody, b: VoxelBody) -> bool:
		return from.distance_squared_to(Sensors.pos_of(a)) < from.distance_squared_to(Sensors.pos_of(b)))
	return out


func _cycle(step: int) -> void:
	var list := _targets()
	var i := list.find(_target)
	var fov := _m.cam.orbit_fov
	_orbit(list[posmod(i + step, list.size())] if i >= 0 else list[0])
	_m.cam.orbit_fov = fov
	_refresh()


func _target_there() -> bool:
	if not is_instance_valid(_target) or _target.is_queued_for_deletion() or not _target.is_inside_tree() or _target.grid == null:
		return false
	var s := _target as Ship
	if s != null and not s.alive:
		return false
	return not (_target is Station and not (_target as Station).is_alive())


# --- per frame -------------------------------------------------------------------------------

func _note_health() -> void:
	var p := _m.player
	_hp_lost = p.hp_lost
	_shield = p.shield.value if p.shield != null else 0.0
	_shield_cap = p.shield.capacity if p.shield != null else 0.0


## Hull or shield lost something since the last look.
func _was_hit() -> bool:
	var p := _m.player
	var hit := p.hp_lost > _hp_lost or (p.shield != null and p.shield.capacity == _shield_cap and p.shield.value < _shield)
	_note_health()
	return hit


func _process(delta: float) -> void:
	if get_tree().paused and not _paused:
		return   # the pause screen lies over the view
	if not is_instance_valid(_player) or _m.player != _player or not _player.alive or StartScreen.title_open \
			or _m.jump.state != JumpController.State.IDLE or _m.state.current_system != _system or not _target_there() \
			or _was_hit() or UiModal.top() != self:
		stop()
		return
	var stick := Vector2(Input.get_axis("aim_left", "aim_right"), Input.get_axis("aim_up", "aim_down"))
	if stick != Vector2.ZERO:
		_m.cam.orbit_rotate(stick * STICK_PX_S * delta)
	if view == View.PHOTO:
		var roll := Input.get_axis("roll_left", "roll_right")
		if roll != 0.0:
			_m.cam.orbit_turn(roll * ROLL_SPEED * delta, _m.cam.orbit_from_behind())
	_message_t -= delta
	if _message_t <= 0.0:
		_message = ""
	_help_t -= delta
	_refresh()


# --- input -----------------------------------------------------------------------------------

func _unhandled_input(event: InputEvent) -> void:
	if view != View.OFF or event.is_echo():
		return
	var to := View.OFF
	if event.is_action_pressed("watch"):
		to = View.WATCH
	elif event.is_action_pressed("photo_mode"):
		to = View.PHOTO
	if to != View.OFF and _start(to):
		get_viewport().set_input_as_handled()


## While the view is away every key, button and mouse move ends here, before the ship, the screens or build mode.
func _input(event: InputEvent) -> void:
	if view == View.OFF or StartScreen.title_open or (get_tree().paused and not _paused):
		return
	if event is InputEventMouseMotion:
		var rel := (event as InputEventMouseMotion).relative
		if _drag:
			_m.cam.orbit_pan_screen(rel, get_viewport().get_visible_rect().size.y)
		else:
			_m.cam.orbit_rotate(rel)
		get_viewport().set_input_as_handled()
		return
	var mb := event as InputEventMouseButton
	if mb != null and mb.button_index == MOUSE_BUTTON_RIGHT:
		_drag = mb.pressed and view == View.PHOTO
	if event.is_action("fullscreen") or not (event is InputEventKey or event is InputEventMouseButton
			or event is InputEventJoypadButton or event is InputEventJoypadMotion):
		return
	if not event.is_pressed():
		return   # releases go on, so nothing stays held elsewhere
	if view == View.WATCH:
		for a in FLIGHT_KEYS:
			if event.is_action_pressed(a):
				stop(true)
				return
	get_viewport().set_input_as_handled()
	if event.is_echo():
		return
	_act(event)


func _act(event: InputEvent) -> void:
	if event.is_action_pressed("pause"):
		stop(true)
	elif event.is_action_pressed("photo_mode"):
		if view == View.WATCH:
			_to_photo()
		else:
			stop(true)
	elif event.is_action_pressed("watch") and view == View.WATCH:
		var k := event as InputEventKey
		if k != null and k.shift_pressed:
			_cycle(1)
		else:
			stop(true)
	elif event.is_action_pressed("watch_next"):
		_cycle(1)
	elif event.is_action_pressed("watch_prev"):
		_cycle(-1)
	elif event.is_action_pressed("zoom_in"):
		_wheel(1, event)
	elif event.is_action_pressed("zoom_out"):
		_wheel(-1, event)
	elif view == View.PHOTO and event.is_action_pressed("photo_shot"):
		save_picture()
	elif view == View.PHOTO and event.is_action_pressed("photo_pause"):
		_toggle_pause()


## Positive step zooms in; with Ctrl in photo mode it narrows the lens instead.
func _wheel(step: int, event: InputEvent) -> void:
	var mods := event as InputEventWithModifiers
	if view == View.PHOTO and mods != null and mods.ctrl_pressed:
		var from := _m.cam.orbit_fov if _m.cam.orbit_fov > 0.0 else Tuning.g().fov
		_m.cam.orbit_fov = clampf(from * pow(FOV_STEP, float(-step)), FOV_MIN, FOV_MAX)
	else:
		_m.cam.orbit_zoom(step)


## Nobody else may be playing on: then photo mode can stop the world.
func _alone() -> bool:
	if _m.seats == null:
		return true
	for s in _m.seats.all():
		if s != _m.local_seat() and s.connected:
			return false
	return true


func _toggle_pause() -> void:
	if not _paused and not _alone():
		_say("No pause while others play")
		return
	_paused = not _paused
	get_tree().paused = _paused


# --- picture ---------------------------------------------------------------------------------

## Saves the view without any text as a PNG in `pictures_dir` and says where. "" when it could not be saved.
func save_picture() -> String:
	_layer.visible = false
	var img: Image = await grab.call()
	_layer.visible = view != View.OFF
	if img == null or DirAccess.make_dir_recursive_absolute(pictures_dir) != OK:
		_say("Picture not saved")
		return ""
	var stamp := Time.get_datetime_string_from_system(false, true).replace(" ", "_").replace(":", "-")
	var path := pictures_dir.path_join("voxelraum_%s.png" % stamp)
	var i := 2
	while FileAccess.file_exists(path):
		path = pictures_dir.path_join("voxelraum_%s_%d.png" % [stamp, i])
		i += 1
	if img.save_png(path) != OK:
		_say("Picture not saved")
		return ""
	_say("Saved %s" % ProjectSettings.globalize_path(path))
	return path


func _grab_frame() -> Image:
	if DisplayServer.get_name() == "headless":
		return null
	await RenderingServer.frame_post_draw
	return get_viewport().get_texture().get_image()


func _say(text: String) -> void:
	_message = text
	_message_t = MESSAGE_S
	_refresh()


# --- caption ---------------------------------------------------------------------------------

func _build_caption() -> void:
	_layer = CanvasLayer.new()
	_layer.layer = 11   # just above the HUD's
	_layer.visible = false
	add_child(_layer)
	var box := VBoxContainer.new()
	box.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM)
	box.grow_horizontal = Control.GROW_DIRECTION_BOTH
	box.grow_vertical = Control.GROW_DIRECTION_BEGIN
	box.offset_top = -28.0
	box.offset_bottom = -28.0
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_layer.add_child(box)
	_title = _line(box, 24, Hud.COL_TEXT)
	_details = _line(box, 18, Hud.COL_DIM)
	_activity = _line(box, 18, Hud.COL_TEXT)
	_hint = _line(box, 14, Hud.COL_DIM)


func _line(box: VBoxContainer, size: int, col: Color) -> Label:
	var l := Label.new()
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", col)
	l.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.7))
	box.add_child(l)
	return l


func _refresh() -> void:
	var title := ""
	var details := ""
	var activity := ""
	var hint := ""
	if view == View.WATCH and _target_there():
		var who := _describe(_target)
		title = who[0]
		details = who[1]
		activity = _activity_of(_target)
		# The HUD is away, its warnings are not.
		var warnings := _m.hud.warning_lines()
		if not warnings.is_empty():
			activity = "\n".join(warnings) if activity == "" else activity + "\n" + "\n".join(warnings)
		hint = InputSetup.expand("Mouse: look   Wheel: zoom   {watch_prev} / {watch_next}: others   {photo_mode}: photo   {watch}: back")
	elif view == View.PHOTO:
		title = _message
		if _paused:
			details = "Paused"
		if _help_t > 0.0:
			hint = InputSetup.expand("Right drag: move focus   Wheel: zoom   Ctrl+wheel: lens   {roll_left} / {roll_right}: roll   " \
					+ "{photo_shot}: save picture   {photo_pause}: pause   {photo_mode}: back")
	_title.text = title
	_details.text = details
	_activity.text = activity
	_hint.text = hint
	for l: Label in [_title, _details, _activity, _hint]:
		l.visible = l.text != ""


## [name, class and faction] of what is watched.
func _describe(body: VoxelBody) -> PackedStringArray:
	if body == _m.player:
		var mine := ShipClasses.get_def(_m.player.class_id)
		return PackedStringArray(["Your ship", _join(mine.display_name if mine != null else "", "Yours")])
	if body == _m.station:
		return PackedStringArray([_m.state.home_title(), _join("Station", "Yours")])
	var ns := body as NpcStation
	if ns != null:
		var whose := GalaxyMap.faction_name(ns.faction_id) if ns.faction_id != "" else "Independent"
		return PackedStringArray([Trade.name_of_station(_m.state, ns.entry, ns.kind, ns.faction_id), _join("Station", whose)])
	var s := body as Ship
	if s == null:
		return PackedStringArray(["", ""])
	var def := ShipClasses.get_def(s.class_id)
	var cls := "Shuttle" if s.is_escape else (def.display_name if def != null else "Ship")
	var fname := "Pirate" if Hud.is_pirate_ship(s) or s == _m.pirate else GalaxyMap.faction_name(s.faction_id)
	var name := TargetPick.label_of({"kind": MapMath.K_SHIP, "name": cls, "fname": fname})
	if def == null and name == fname:
		name = "%s ship" % fname
	var world := SharedWorld.of(_m)
	if world != null and world.ship_label(s) != "":
		name = world.ship_label(s)
	return PackedStringArray([name, _join(cls, fname)])


static func _join(a: String, b: String) -> String:
	return "   ".join(PackedStringArray([a, b].filter(func(t: String) -> bool: return t != "")))


## What the ship's pilot says it is doing, "" when there is no pilot or it cannot say.
static func _activity_of(body: VoxelBody) -> String:
	for c: Node in body.get_children():
		if c is NpcPilot and c.has_method("activity_text"):
			return str(c.call("activity_text"))
	return ""
