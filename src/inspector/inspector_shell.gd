class_name InspectorShell
extends CanvasLayer
## The UI of the inspector for both hosts (docs/plan-day-inspector.md, Layout): top bar, page panel on the left, info
## panel and camera box on the right, status line at the bottom, exit dialog. Works by mouse alone; every key also
## has a button. Raw keys are ignored while a text field has the keyboard.

const TOP_H := 48.0
const STATUS_H := 28.0
const LEFT_W := 400.0
const RIGHT_W := 360.0
const GAP := 6.0
const CLICK_PX := 4.0
const INFO_INTERVAL := 0.25
const KEYS_TEXT := "{thrust_forward}{strafe_left}{thrust_back}{strafe_right} fly  {roll_left}/{roll_right} turn  {inspector_up}/{inspector_down} up/down  Shift/Ctrl fast/slow  right drag: look  wheel: speed/zoom  click: select  double click: focus  F: focus  Space: pause  , .: slower/faster  N: step  F2: screenshot  Esc: deselect or exit  {inspector}: exit menu"
const TOGGLES := [["labels", "Labels"], ["shields", "Shields"], ["ranges", "Ranges"], ["targets", "Targets"]]

var ctx: InspectorContext
## False once the watch overlay closes: the game gets its mouse back (`UiModal.close`) and the shell, freed a frame later,
## must not take it away again.
var frees_mouse_on_exit := true
## Active page or null.
var page: InspectorPage
var page_panel: VBoxContainer
var overlay: InspectorOverlay
var lines: InspectorLines
var toggles := {"labels": true, "shields": false, "ranges": false, "targets": false, "panels_in_shots": false}

var _root: Control
var _top: PanelContainer
var _left: PanelContainer
var _right: VBoxContainer
var _info_panel: PanelContainer
var _cam_panel: PanelContainer
var _status_panel: PanelContainer
var _status: Label
var _readout: Label
var _pause_btn: Button
var _tabs: Dictionary = {}          # page id -> Button
var _toggle_btns: Dictionary = {}   # toggle name -> CheckButton
var _info_box: VBoxContainer
var _info_sig := ""
var _sel_buttons: Array[Button] = []
var _held: Dictionary = {}
var _dialog: Control
var _info_acc := 0.0
var _press_pos := Vector2.ZERO
var _pressing := false
var _page_id := ""
var _begun := false


func _ready() -> void:
	layer = 30
	process_mode = Node.PROCESS_MODE_ALWAYS
	_build()


func _exit_tree() -> void:
	if page != null and is_instance_valid(page):
		page.leave()
	if InspectorBoot.shell == self:
		InspectorBoot.shell = null
	ShieldSystem.always_visible = false
	if frees_mouse_on_exit:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


# --- construction ------------------------------------------------------------------------------------------

func _panel(parent: Node) -> PanelContainer:
	var p := InspectorUi.panel()
	p.mouse_filter = Control.MOUSE_FILTER_STOP
	parent.add_child(p)
	return p


func _build() -> void:
	_root = Control.new()
	_root.name = "Root"
	_root.set_anchors_preset(Control.PRESET_FULL_RECT)
	_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_root)

	overlay = InspectorOverlay.new()
	overlay.name = "Overlay"
	overlay.ctx = ctx
	overlay.labels_on = _tog("labels")
	overlay.covered = _panel_rects
	_root.add_child(overlay)

	# top bar
	_top = _panel(_root)
	_top.name = "TopBar"
	_top.anchor_right = 1.0
	_top.offset_bottom = TOP_H
	var bar := HBoxContainer.new()
	bar.add_theme_constant_override("separation", 3)   # all of it has to fit 1920 px
	_top.add_child(bar)
	for e in InspectorPages.available():
		var id := e["id"] as String
		if InspectorBoot.watching and not InspectorBoot.WATCH_PAGES.has(id):
			continue
		var tb := InspectorUi.button(e["title"] as String, open_page.bind(id))
		_tabs[id] = tb
		bar.add_child(tb)
	if not _tabs.is_empty():
		bar.add_child(VSeparator.new())
	_pause_btn = InspectorUi.button("Pause", toggle_pause)
	bar.add_child(_pause_btn)
	bar.add_child(InspectorUi.button("Step", func() -> void: step()))
	for sp in InspectorTime.SPEEDS:
		bar.add_child(InspectorUi.button(String.num(sp) + "x", set_speed.bind(sp)))
	_readout = InspectorUi.label("")
	_readout.autowrap_mode = TextServer.AUTOWRAP_OFF
	_readout.custom_minimum_size.x = 200.0
	_readout.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	bar.add_child(_readout)
	bar.add_child(VSeparator.new())
	for t: Array in TOGGLES:
		var name := t[0] as String
		var cb := InspectorUi.toggle(t[1] as String, _tog(name), func(on: bool) -> void: set_toggle(name, on))
		_toggle_btns[name] = cb
		bar.add_child(cb)
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bar.add_child(spacer)
	bar.add_child(InspectorUi.button("Screenshot", func() -> void: screenshot()))
	bar.add_child(InspectorUi.button("Keys", show_keys))
	bar.add_child(InspectorUi.button("Exit", show_exit_dialog))

	# left page panel
	_left = _panel(_root)
	_left.name = "PagePanel"
	_left.anchor_bottom = 1.0
	_left.offset_left = GAP
	_left.offset_right = GAP + LEFT_W
	_left.offset_top = TOP_H + GAP
	_left.offset_bottom = -(STATUS_H + GAP * 2.0)
	var sc := ScrollContainer.new()
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_left.add_child(sc)
	page_panel = VBoxContainer.new()
	page_panel.name = "PageBox"
	page_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	page_panel.add_theme_constant_override("separation", 6)
	sc.add_child(page_panel)

	# right column
	_right = VBoxContainer.new()
	_right.name = "RightColumn"
	_right.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_right.anchor_left = 1.0
	_right.anchor_right = 1.0
	_right.anchor_bottom = 1.0
	_right.offset_left = -(RIGHT_W + GAP)
	_right.offset_right = -GAP
	_right.offset_top = TOP_H + GAP
	_right.offset_bottom = -(STATUS_H + GAP * 2.0)
	_right.add_theme_constant_override("separation", GAP)
	_root.add_child(_right)
	_info_panel = _panel(_right)
	_info_panel.name = "InfoPanel"
	var iv := VBoxContainer.new()
	iv.add_theme_constant_override("separation", 6)
	_info_panel.add_child(iv)
	iv.add_child(InspectorUi.heading("Selection"))
	_info_box = VBoxContainer.new()
	_info_box.add_theme_constant_override("separation", 2)
	iv.add_child(_info_box)
	var sb: Array = [InspectorUi.button("Focus (F)", focus_selection), InspectorUi.button("Orbit", orbit_selection),
			InspectorUi.button("Deselect", func() -> void: ctx.select(null))]
	for b: Variant in sb:
		_sel_buttons.append(b as Button)
	iv.add_child(InspectorUi.row(sb))
	_cam_panel = _panel(_right)
	_cam_panel.name = "CameraBox"
	_right.move_child(_cam_panel, 0) # on top: its buttons keep their place when the Selection panel changes height
	var cv := VBoxContainer.new()
	cv.add_theme_constant_override("separation", 6)
	_cam_panel.add_child(cv)
	cv.add_child(InspectorUi.heading("Camera"))
	cv.add_child(InspectorUi.row([_hold("Forward", Vector3(0, 0, -1)), _hold("Back", Vector3(0, 0, 1))]))
	cv.add_child(InspectorUi.row([_hold("Left", Vector3(-1, 0, 0)), _hold("Right", Vector3(1, 0, 0))]))
	cv.add_child(InspectorUi.row([_hold("Up", Vector3(0, 1, 0)), _hold("Down", Vector3(0, -1, 0))]))
	cv.add_child(InspectorUi.row([InspectorUi.button("Faster", func() -> void: ctx.cam.faster()),
			InspectorUi.button("Slower", func() -> void: ctx.cam.slower()),
			InspectorUi.button("Reset view", func() -> void: ctx.cam.reset_view())]))

	# status line
	_status_panel = _panel(_root)
	_status_panel.name = "StatusLine"
	_status_panel.anchor_top = 1.0
	_status_panel.anchor_bottom = 1.0
	_status_panel.anchor_right = 1.0
	_status_panel.offset_top = -(STATUS_H + GAP)
	_status_panel.offset_bottom = -GAP
	_status_panel.offset_left = GAP
	_status_panel.offset_right = -GAP
	_status_panel.add_theme_stylebox_override("panel", _thin_style())
	_status = Label.new()
	_status.add_theme_font_size_override("font_size", 15)
	_status.add_theme_color_override("font_color", InspectorUi.TEXT)
	_status.clip_text = true
	_status_panel.add_child(_status)
	refresh_info()


func _thin_style() -> StyleBoxFlat:
	var sb := InspectorUi.panel_style()
	sb.content_margin_top = 2
	sb.content_margin_bottom = 2
	return sb


func _hold(text: String, dir: Vector3) -> Button:
	var b := InspectorUi.button(text, Callable())
	b.button_down.connect(func() -> void:
		_held[b] = dir
		_apply_held())
	b.button_up.connect(func() -> void:
		_held.erase(b)
		_apply_held())
	return b


func _apply_held() -> void:
	var sum := Vector3.ZERO
	for k: Variant in _held:
		sum += _held[k] as Vector3
	if ctx != null and ctx.cam != null:
		ctx.cam.hold_dir = sum


# --- start and pages ---------------------------------------------------------------------------------------

## Called deferred by `InspectorBoot.attach` once the host finished its own `_ready`.
func begin(page_id: String) -> void:
	if _begun:
		return
	_begun = true
	_frame_camera()
	if page_id == "":
		_no_pages()
	else:
		await _swap_page(page_id)
	show_keys()


## Starting pose of the camera for the host; remembered for "Reset view".
func _frame_camera() -> void:
	var cam := ctx.cam
	if InspectorBoot.watching and Duel.of(ctx.main) == null:   # a duel: WatchCaption frames both ships
		cam.global_transform = ctx.main.cam.global_transform   # from where the player just looked
		ctx.select(ctx.main.player)
		cam.focus(ctx.main.player)
	elif ctx.host == InspectorPages.HOST_WORLD and ctx.main != null and is_instance_valid(ctx.main.station) and ctx.main.is_home():
		var c := ctx.main.station.global_position
		cam.look_from(c + Vector3(90, 50, 130), c)
	else:
		cam.look_from(Vector3(40, 28, 80), Vector3(0, 0, -40))
	cam.remember_start()


func _no_pages() -> void:
	page_panel.add_child(InspectorUi.heading("Pages"))
	page_panel.add_child(InspectorUi.label("No pages installed yet"))


## Same host: swap the page in place; other host: scene change through InspectorBoot.
func open_page(id: String) -> void:
	var e := InspectorPages.get_entry(id)
	if e.is_empty():
		return
	if (e["host"] as int) != ctx.host:
		InspectorBoot.page_args["_last"] = id
		InspectorBoot.open_page(get_tree(), id)
		return
	await _swap_page(id)


func _swap_page(id: String) -> void:
	var e := InspectorPages.get_entry(id)
	if e.is_empty():
		return
	if page != null and is_instance_valid(page):
		page.leave()
		page.queue_free()
		page = null
	for c in page_panel.get_children():
		page_panel.remove_child(c)
		c.queue_free()
	if not InspectorBoot.watching:
		ctx.select(null)
	var scr := load(e["path"] as String) as GDScript
	var p := scr.new() as InspectorPage if scr != null else null
	if p == null:
		page_panel.add_child(InspectorUi.label("Page %s cannot be loaded" % id))
		return
	_page_id = id
	InspectorBoot.page_args["_last"] = id
	p.name = "Page_" + id
	p.ctx = ctx
	add_child(p)
	page = p
	p.build_ui(page_panel)
	for k: String in _tabs:
		_style_tab(_tabs[k] as Button, k == id)
	await p.enter()


func _style_tab(b: Button, active: bool) -> void:
	if active:
		var sb := StyleBoxFlat.new()
		sb.bg_color = Color(InspectorUi.ACCENT, 0.35)
		sb.border_color = InspectorUi.ACCENT
		sb.set_border_width_all(2)
		sb.set_corner_radius_all(3)
		sb.content_margin_left = 10
		sb.content_margin_right = 10
		b.add_theme_stylebox_override("normal", sb)
		b.add_theme_color_override("font_color", Color.WHITE)
	else:
		InspectorUi.style_button(b)


# --- status, toggles, time ---------------------------------------------------------------------------------

func status(text: String) -> void:
	if _status != null:
		_status.text = text


func show_keys() -> void:
	status(InputSetup.expand(KEYS_TEXT))
	var t := get_tree().create_timer(10.0, true, false, true)
	t.timeout.connect(func() -> void:
		if _status != null and _status.text == InputSetup.expand(KEYS_TEXT):
			_status.text = "")


func set_toggle(name: String, on: bool) -> void:
	toggles[name] = on
	var cb := _toggle_btns.get(name) as CheckButton
	if cb != null and cb.button_pressed != on:
		cb.set_pressed_no_signal(on)
	match name:
		"labels":
			overlay.labels_on = on
		"shields":
			ShieldSystem.set_always_visible(get_tree(), on)
		"ranges":
			if lines != null:
				lines.ranges_on = on
		"targets":
			if lines != null:
				lines.targets_on = on


func toggle(name: String) -> bool:
	set_toggle(name, not _tog(name))
	return _tog(name)


func _tog(name: String) -> bool:
	return toggles.get(name, false) as bool


func toggle_pause() -> void:
	InspectorTime.set_paused(get_tree(), not get_tree().paused)


func step() -> void:
	await InspectorTime.step(get_tree(), 1)


func set_speed(x: float) -> void:
	InspectorTime.set_speed(x)


func _speed_step(dir: int) -> void:
	var cur := 0
	for i in InspectorTime.SPEEDS.size():
		if absf(InspectorTime.SPEEDS[i] - Engine.time_scale) < 0.001:
			cur = i
	InspectorTime.set_speed(InspectorTime.SPEEDS[clampi(cur + dir, 0, InspectorTime.SPEEDS.size() - 1)])


func _process(delta: float) -> void:
	if lines == null and ctx != null and ctx.cam != null and ctx.cam.get_parent() != null:
		lines = InspectorLines.new()
		lines.name = "InspectorLines"
		lines.ctx = ctx
		lines.ranges_on = _tog("ranges")
		lines.targets_on = _tog("targets")
		ctx.cam.get_parent().add_child(lines)
	var paused := get_tree().paused
	_pause_btn.text = "Play" if paused else "Pause"
	_readout.text = "paused" if paused else "speed %sx (measured %.1fx)" % [String.num(Engine.time_scale), InspectorTime.measured()]
	ctx.cam.keys_enabled = not _typing()
	_info_acc += delta
	if _info_acc >= INFO_INTERVAL:
		_info_acc = 0.0
		refresh_info()


# --- selection and info ------------------------------------------------------------------------------------

func focus_selection() -> void:
	if ctx.selection != null and is_instance_valid(ctx.selection):
		ctx.cam.focus(ctx.selection)


func orbit_selection() -> void:
	if ctx.selection != null and is_instance_valid(ctx.selection):
		ctx.cam.orbit(ctx.selection)


## Rebuilds the info rows when the selection or a value changed.
func refresh_info() -> void:
	if _info_box == null:
		return
	var b := ctx.selection
	if b != null and not is_instance_valid(b):
		ctx.selection = null
		b = null
		ctx.selection_changed.emit(null)
	var rows: Array[PackedStringArray] = []
	if b != null:
		rows = InspectorInfo.rows(b, ctx)
		if page != null and is_instance_valid(page):
			rows.append_array(page.info_rows(b))
	var sig := "|".join(PackedStringArray(rows.map(func(r: PackedStringArray) -> String: return "=".join(r))))
	if b != null:
		sig += "#" + str(b.get_instance_id())
	if sig == _info_sig:
		return
	_info_sig = sig
	for c in _info_box.get_children():
		_info_box.remove_child(c)
		c.queue_free()
	if b == null:
		_info_box.add_child(InspectorUi.label("Nothing selected. Click a ship or station in the view."))
	else:
		var g := GridContainer.new()
		g.columns = 2
		g.add_theme_constant_override("h_separation", 10)
		g.add_theme_constant_override("v_separation", 2)
		for r in rows:
			var k := InspectorUi.label(r[0])
			k.add_theme_color_override("font_color", InspectorUi.DIM)
			k.custom_minimum_size.x = 92.0
			k.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
			g.add_child(k)
			var v := InspectorUi.label(r[1] if r.size() > 1 else "")
			v.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			g.add_child(v)
		_info_box.add_child(g)
	for sbn in _sel_buttons:
		sbn.disabled = b == null


# --- input -------------------------------------------------------------------------------------------------

## True while a text field has the keyboard (shortcuts must not fire then).
func _typing() -> bool:
	var f := get_viewport().gui_get_focus_owner() if is_inside_tree() else null
	if f == null:
		return false
	return f is LineEdit or f is TextEdit or (f.get_parent() is SpinBox)


func _over_ui(pos: Vector2) -> bool:
	for r in _panel_rects():
		if r.has_point(pos):
			return true
	return false


## Screen rectangles of the panels that are up.
func _panel_rects() -> Array[Rect2]:
	var out: Array[Rect2] = []
	for c: Control in [_top, _left, _info_panel, _cam_panel, _status_panel, _dialog]:
		if c != null and is_instance_valid(c) and c.is_visible_in_tree():
			out.append(c.get_global_rect())
	return out


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("inspector") and not _typing():   # the key that opened the inspector, as bound
		_handle_key(KEY_F12)
		get_viewport().set_input_as_handled()
		return
	if event is InputEventKey:
		var k := event as InputEventKey
		if not k.pressed or k.echo or _typing():
			return
		if _handle_key(k.keycode):
			get_viewport().set_input_as_handled()
		return
	var mb := event as InputEventMouseButton
	if mb != null and mb.button_index == MOUSE_BUTTON_LEFT and _dialog == null:
		if mb.pressed:
			_pressing = not _over_ui(mb.position)
			_press_pos = mb.position
			if _pressing and mb.double_click:
				_pressing = false
				click(mb.position, true)
		elif _pressing:
			_pressing = false
			if mb.position.distance_to(_press_pos) <= CLICK_PX:
				click(mb.position, false)


## What a left click at `pos` does: select the body under it, nothing deselects, a double click also focuses.
func click(pos: Vector2, double := false) -> void:
	var b := InspectorPick.at_screen(ctx.cam, pos)
	ctx.select(b)
	if b != null and double:
		ctx.cam.focus(b)


func _handle_key(code: Key) -> bool:
	# An open galaxy map sits above the shell: Esc closes the map first, never the exit dialog behind it.
	if code == KEY_ESCAPE and _dialog == null and ctx != null and ctx.main != null and ctx.main.galaxy_map != null \
			and is_instance_valid(ctx.main.galaxy_map) and ctx.main.galaxy_map.is_open():
		ctx.main.galaxy_map.close()
		return true
	if _dialog != null:
		if code == KEY_ESCAPE or code == KEY_F12:
			hide_exit_dialog()
			return true
		return false
	match code:
		KEY_SPACE:
			toggle_pause()
		KEY_COMMA:
			_speed_step(-1)
		KEY_PERIOD:
			_speed_step(1)
		KEY_N:
			step()
		KEY_F:
			focus_selection()
		KEY_F2:
			screenshot()
		KEY_ESCAPE:
			if ctx.selection != null:
				ctx.select(null)
			else:
				show_exit_dialog()
		KEY_F12:
			show_exit_dialog()
		_:
			return false
	return true


# --- exit dialog -------------------------------------------------------------------------------------------

func show_exit_dialog() -> void:
	if InspectorBoot.watching:   # nothing was copied or saved: there is nothing to ask
		InspectorBoot.end_watch(ctx.main)
		return
	if _dialog != null:
		return
	_dialog = Control.new()
	_dialog.name = "ExitDialog"
	_dialog.set_anchors_preset(Control.PRESET_FULL_RECT)
	_dialog.mouse_filter = Control.MOUSE_FILTER_STOP
	_root.add_child(_dialog)
	var dim := ColorRect.new()
	dim.color = Color(0, 0.01, 0.02, 0.6)
	dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_dialog.add_child(dim)
	var c := CenterContainer.new()
	c.set_anchors_preset(Control.PRESET_FULL_RECT)
	c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_dialog.add_child(c)
	var p := InspectorUi.panel()
	p.mouse_filter = Control.MOUSE_FILTER_STOP
	c.add_child(p)
	var v := VBoxContainer.new()
	v.custom_minimum_size.x = 520.0
	v.add_theme_constant_override("separation", 10)
	p.add_child(v)
	v.add_child(InspectorUi.heading("Leave the inspector?"))
	var note := InspectorUi.label(exit_note())
	note.name = "ExitNote"
	v.add_child(note)
	if InspectorBoot.return_state != null:
		v.add_child(InspectorUi.button("Back to game", func() -> void: InspectorBoot.exit_to_game(get_tree())))
	# Not out of a lasting world: what is started on the title screen would be saved into the world's folder.
	if InspectorBoot.return_state == null or not InspectorBoot.return_state.shared.has("v"):
		v.add_child(InspectorUi.button("Start screen", func() -> void: InspectorBoot.exit_to_start(get_tree())))
	v.add_child(InspectorUi.button("Cancel", hide_exit_dialog))


## The line of the exit dialog: the save promise, or why the entry could not save.
static func exit_note() -> String:
	if InspectorBoot.entry_note != "":
		return InspectorBoot.entry_note
	if InspectorBoot.return_state != null:
		return "The inspector never saves. Your game was saved when you opened the inspector."
	return "The inspector never saves."


func hide_exit_dialog() -> void:
	if _dialog != null:
		_dialog.queue_free()
		_dialog = null


func dialog_open() -> bool:
	return _dialog != null


# --- screenshots -------------------------------------------------------------------------------------------

## Saves the 3D view (panels hidden unless "Panels in screenshots" is on). Returns the path, "" without an image.
func screenshot(tag := "") -> String:
	var hide := not _tog("panels_in_shots")
	if hide:
		visible = false
		await get_tree().process_frame
	await RenderingServer.frame_post_draw
	var img: Image = null
	var tex := get_viewport().get_texture()
	if tex != null:
		img = tex.get_image()
	visible = true
	var path := InspectorShots.save(img, tag if tag != "" else (_page_id if _page_id != "" else "view"))
	status("Screenshot saved: " + path if path != "" else "No screenshot: nothing to capture here")
	return path
