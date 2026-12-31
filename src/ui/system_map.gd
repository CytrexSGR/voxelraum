class_name SystemMap
extends Control
## The map of the system the player is in (M), a full-screen UiModal made like the galaxy map (docs/plan-map.md step 5): the
## same view maths (`GalaxyMap.make_view`, `to_screen`, `to_world`, `fit_view`) in metres, the same zoom, pan and click feel,
## the same 360 px panel. Top-down, north = world -Z, so a ship that has not turned looks up. It shows what `SystemScan` found
## (stations, gates, asteroid fields, wrecks, loot always; ships within the sensor range) and sets the navigation target.

const PANEL_W := 360.0
const MIN_SCALE := 0.008   ## px per metre: about 120 km across a 1000 px map
const MAX_SCALE := 1.5
const ZOOM_STEP := 1.18
const CLICK_SLOP_PX := 5.0
const PICK_RADIUS_PX := 16.0
const SHIP_LABELS_FROM := 0.15   ## scale above which every ship is labelled
const FIELD_LABELS_FROM := 0.05
const HEIGHT_TICK_M := 150.0
const RING_M: Array[float] = [1000.0, 3000.0, 10000.0]
const REFRESH_S := 0.2
const LABEL_SHIP_SLACK_PX := 10.0   ## how far the ship may drift before the labels are laid out again

const COL_RING := Color(0.45, 0.6, 0.8, 0.2)
const COL_TEXT := Color(0.85, 0.93, 1.0, 0.95)
const COL_DIM := Color(0.85, 0.93, 1.0, 0.6)
const COL_SELECT := Color(1.0, 0.92, 0.5)
const KIND_NAMES: Array[String] = ["Ship", "Station", "Gate", "Wreck", "Cargo crate", "Asteroid field"]

var view: Dictionary = {"centre": Vector2.ZERO, "scale": 0.05, "size": Vector2(1280, 720)}
var selected_key := ""
var main: Main
var hovered := -1

var _t := 0.0
var _open_system := -1
var _pan := false
var _press_pos := Vector2.ZERO
var _press_moved := false
var _panel_t := 0.0
var _claimed: Array[Rect2] = []
var _font: Font
var _legend: Control
var _labels: Control
# What the label layer was last laid out for (any change redraws it).
var _lay_gen := -1
var _lay_centre := Vector2.INF
var _lay_scale := 0.0
var _lay_size := Vector2.ZERO
var _lay_sel := ""
var _lay_nav := ""
var _lay_me := Vector2.INF
var _lay_defer := false
var _lines := {}   # "size|text" -> TextLine (shaped once)
var _label_gen := -1
var _label_texts := {}   # item key -> label text, rebuilt when the snapshot changes
# Scratch of one draw, kept between frames.
var _scr := PackedVector2Array()
var _k_gate := PackedInt32Array()
var _k_station := PackedInt32Array()
var _k_wreck := PackedInt32Array()
var _k_loot := PackedInt32Array()
var _k_ship := PackedInt32Array()
var _over := PackedInt32Array()
var _tb := PackedVector2Array()
var _tb_col := PackedColorArray()
var _tb_outline := PackedVector2Array()
var _idx_empty := PackedInt32Array()
var _panel: PanelContainer
var _title: Label
var _info: Label
var _btn_target: Button
var _btn_fly: Button
var _btn_clear: Button
var _btn_centre: Button
var _btn_galaxy: Button
## Microseconds of the last `_draw` and their sum (tools/measure_map.gd, phase D).
var last_draw_us := 0
var draw_us_sum := 0
var draws := 0


## The legend and the key line never change while the map is open: a child control draws them once (and again when the window
## resizes), not once per frame.
class Legend extends Control:
	var map: SystemMap

	func _draw() -> void:
		if map != null:
			map._draw_legend(self)


## The item labels keep their own canvas item: the layout only changes when the snapshot, the view, the selection or the target
## changes (or the ship has moved a few px), so they are drawn then and not once per frame.
class Labels extends Control:
	var map: SystemMap

	func _draw() -> void:
		if map != null:
			map._draw_labels_layer(self)


func _ready() -> void:
	_font = ThemeDB.fallback_font
	_labels = Labels.new()
	(_labels as Labels).map = self
	_labels.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_labels)
	_legend = Legend.new()
	(_legend as Legend).map = self
	_legend.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_legend)
	visible = false
	position = Vector2.ZERO
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_build_panel()
	_fit()
	if get_viewport() != null:
		get_viewport().size_changed.connect(_fit)
	set_process(false)


func _exit_tree() -> void:
	UiModal.close(self)


func _fit() -> void:
	size = get_viewport_rect().size
	if _legend != null:
		_legend.position = Vector2.ZERO
		_legend.size = size
		_legend.queue_redraw()
	if _labels != null:
		_labels.position = Vector2.ZERO
		_labels.size = size
		_lay_gen = -1
	view["size"] = Vector2(maxf(size.x - PANEL_W - 24.0, 200.0), size.y)
	if _panel != null:
		_panel.position = Vector2(size.x - PANEL_W - 14.0, 14.0)
		_panel.size = Vector2(PANEL_W, size.y - 28.0)


func _build_panel() -> void:
	_panel = PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.05, 0.07, 0.11, 0.92)
	sb.border_color = Color(0.4, 0.55, 0.75, 0.5)
	sb.set_border_width_all(1)
	sb.set_content_margin_all(14)
	_panel.add_theme_stylebox_override("panel", sb)
	add_child(_panel)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 8)
	_panel.add_child(box)
	_title = Label.new()
	_title.add_theme_font_size_override("font_size", 26)
	_title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(_title)
	_info = Label.new()
	_info.add_theme_font_size_override("font_size", 16)
	_info.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_info.size_flags_vertical = Control.SIZE_EXPAND_FILL
	box.add_child(_info)
	_btn_target = _button(InputSetup.expand("Set as target ({ui_accept})"), set_target_selected)
	_btn_fly = _button("Fly there", fly_there)
	_btn_clear = _button("Clear target", clear_target)
	_btn_centre = _button("Centre on ship", centre_on_ship)
	_btn_galaxy = _button("", switch_to_galaxy)
	box.add_child(_btn_target)
	box.add_child(_btn_fly)
	box.add_child(_btn_clear)
	box.add_child(_btn_centre)
	box.add_child(_btn_galaxy)


func _button(text: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.focus_mode = Control.FOCUS_NONE
	b.pressed.connect(cb)
	return b


func _main() -> Main:
	if main != null and is_instance_valid(main):
		return main
	var n := get_parent()
	while n != null and not (n is Main):
		n = n.get_parent()
	main = n as Main
	return main


# --- open and close ------------------------------------------------------------------------

func is_open() -> bool:
	return visible


## True when the map can open now: a system, a ship, no jump under way.
func can_open() -> bool:
	var m := _main()
	if m == null or m.state == null or m.system == null or not is_instance_valid(m.player):
		return false
	return m.jump == null or m.jump.state == JumpController.State.IDLE


func toggle() -> void:
	if visible:
		close()
		return
	if UiModal.is_open():
		return   # another modal is on top: the map would open invisibly behind it
	if can_open():
		open()


func open() -> void:
	var m := _main()
	if not can_open():
		return
	_open_system = m.state.current_system
	selected_key = ""
	_btn_galaxy.text = InputSetup.expand("Galaxy map ({galaxy_map} / {map_switch})")
	m.scan.dirty = true
	_fit()
	fit_all()
	visible = true
	mouse_filter = Control.MOUSE_FILTER_STOP
	UiModal.open(self)
	set_process(true)
	_refresh_panel()
	queue_redraw()


func close() -> void:
	if not visible:
		return
	visible = false
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_pan = false
	set_process(false)
	UiModal.close(self)


## Opens the galaxy map first and closes this one second: the UiModal stack never empties in between, so the mouse and the
## ship controller do not flicker.
func switch_to_galaxy() -> void:
	var m := _main()
	if m == null or m.galaxy_map == null:
		return
	m.galaxy_map.open()
	close()


## The whole system in view: gates, stations, fields and the ship.
func fit_all() -> void:
	var m := _main()
	if m == null:
		return
	var pts: Array[Vector2] = [MapMath.plane(m.player.global_position)]
	for it in m.scan.items(m, REFRESH_S):
		var kind := it["kind"] as int
		if kind == MapMath.K_GATE or kind == MapMath.K_STATION or kind == MapMath.K_FIELD:
			pts.append(MapMath.plane(it["pos"] as Vector3))
	view = GalaxyMap.fit_view(pts, view["size"] as Vector2, 70.0, 0.4, MIN_SCALE)


func centre_on_ship() -> void:
	var m := _main()
	if m != null and is_instance_valid(m.player):
		view["centre"] = MapMath.plane(m.player.global_position)
		queue_redraw()


# --- selection and target --------------------------------------------------------------------

## Redraws the label layer when what it shows may have changed since it was drawn.
func _check_label_layer(m: Main) -> void:
	if _labels == null or not is_instance_valid(m.player):
		return
	var g0 := m.scan.gathers
	_items()   # runs the gather here, so the generation below is the current one
	var gathered := m.scan.gathers != g0
	var sc := view["scale"] as float
	var centre := view["centre"] as Vector2
	var area := view["size"] as Vector2
	var nav_key := m.nav.key if m.nav != null and m.nav.valid(m.state.current_system) else ""
	var me_p := GalaxyMap.to_screen(MapMath.plane(m.player.global_position), view)
	if (_lay_gen == m.scan.gathers and _lay_scale == sc and _lay_centre == centre and _lay_size == area
			and _lay_sel == selected_key and _lay_nav == nav_key and me_p.distance_to(_lay_me) <= LABEL_SHIP_SLACK_PX):
		if _lay_defer:
			_lay_defer = false
			_labels.queue_redraw()
		return
	_lay_gen = m.scan.gathers
	_lay_scale = sc
	_lay_centre = centre
	_lay_size = area
	_lay_sel = selected_key
	_lay_nav = nav_key
	_lay_me = me_p
	if gathered:
		_lay_defer = true   # the gather and the label layout do not share a frame (one frame late is not visible)
		return
	_lay_defer = false
	_labels.queue_redraw()


func _items() -> Array[Dictionary]:
	var m := _main()
	return m.scan.items(m, REFRESH_S) if m != null else ([] as Array[Dictionary])


## The selected item of the current snapshot, {} when nothing is selected or it is gone.
func selected_item() -> Dictionary:
	if selected_key == "":
		return {}
	for it in _items():
		if it["key"] == selected_key:
			return it
	return {}


## Selects the item under `screen_pos` (LMB). Returns its index in the snapshot, -1 when nothing.
func click_at(screen_pos: Vector2) -> int:
	var items := _items()
	var i := MapMath.pick(items, view, screen_pos, PICK_RADIUS_PX)
	selected_key = items[i]["key"] as String if i >= 0 else ""
	_refresh_panel()
	queue_redraw()
	return i


## The screen position of the item `key`, Vector2(-1, -1) when it is not listed (tests click through this).
func screen_pos_of(key: String) -> Vector2:
	for it in _items():
		if it["key"] == key:
			return GalaxyMap.to_screen(MapMath.plane(it["pos"] as Vector3), view)
	return Vector2(-1, -1)


func set_target_selected() -> bool:
	var it := selected_item()
	var m := _main()
	if it.is_empty() or m == null:
		return false
	var kind := it["kind"] as int
	var label := it["name"] as String
	var sys := m.state.current_system
	var ref := it["ref"] as WeakRef
	var node: Node = ref.get_ref() as Node if ref != null else null
	if node != null and is_instance_valid(node):
		m.nav.set_node(kind, it["key"] as String, node, label, sys)
	else:
		m.nav.set_point(kind, it["key"] as String, it["pos"] as Vector3, label, sys)
	_refresh_panel()
	queue_redraw()
	return true


## The selected item becomes the target (else the one already set) and the autopilot flies there.
func fly_there() -> void:
	var m := _main()
	if m == null or Helm.of(m) == null or (not set_target_selected() and not m.nav.is_set()):
		return
	close()
	Helm.of(m).fly_there()


func clear_target() -> void:
	var m := _main()
	if m != null:
		m.nav.clear()
	_refresh_panel()
	queue_redraw()


# --- input ----------------------------------------------------------------------------------

func _unhandled_input(event: InputEvent) -> void:
	if not visible or UiModal.top() != self:
		return
	if event.is_action_pressed("pause"):
		close()
		get_viewport().set_input_as_handled()
	elif event.is_action_pressed("ui_accept"):
		set_target_selected()
		get_viewport().set_input_as_handled()
	elif event.is_action_pressed("system_map") and not event.is_echo():
		close()
		get_viewport().set_input_as_handled()
	elif (event.is_action_pressed("galaxy_map") or event.is_action_pressed("map_switch")) and not event.is_echo():
		switch_to_galaxy()
		get_viewport().set_input_as_handled()


func _gui_input(event: InputEvent) -> void:
	var mb := event as InputEventMouseButton
	if mb != null:
		match mb.button_index:
			MOUSE_BUTTON_WHEEL_UP:
				_zoom_at(mb.position, ZOOM_STEP)
			MOUSE_BUTTON_WHEEL_DOWN:
				_zoom_at(mb.position, 1.0 / ZOOM_STEP)
			MOUSE_BUTTON_LEFT:
				if mb.pressed:
					_press_pos = mb.position
					_press_moved = false
				elif not _press_moved:
					click_at(mb.position)
			MOUSE_BUTTON_RIGHT, MOUSE_BUTTON_MIDDLE:
				_pan = mb.pressed
		accept_event()
		return
	var mm := event as InputEventMouseMotion
	if mm != null:
		if _pan:
			view["centre"] = (view["centre"] as Vector2) - mm.relative / (view["scale"] as float)
			queue_redraw()
		elif (mm.button_mask & MOUSE_BUTTON_MASK_LEFT) != 0 and mm.position.distance_to(_press_pos) > CLICK_SLOP_PX:
			_press_moved = true
			view["centre"] = (view["centre"] as Vector2) - mm.relative / (view["scale"] as float)
			queue_redraw()
		else:
			var i := MapMath.pick(_items(), view, mm.position, PICK_RADIUS_PX)
			if i != hovered:
				hovered = i
				queue_redraw()
		accept_event()


func _zoom_at(screen_pos: Vector2, factor: float) -> void:
	var before := GalaxyMap.to_world(screen_pos, view)
	view["scale"] = clampf((view["scale"] as float) * factor, MIN_SCALE, MAX_SCALE)
	var after := GalaxyMap.to_world(screen_pos, view)
	view["centre"] = (view["centre"] as Vector2) + (before - after)
	queue_redraw()


func _process(delta: float) -> void:
	_t += delta
	_panel_t += delta
	var m := _main()
	if m == null or m.state == null:
		return
	# A jump under way, or another system: the map has nothing to show any more.
	if (m.jump != null and m.jump.state != JumpController.State.IDLE) or m.state.current_system != _open_system:
		close()
		return
	if _panel_t >= 0.5:
		_panel_t = 0.0
		_refresh_panel()
	_check_label_layer(m)
	queue_redraw()


# --- panel ---------------------------------------------------------------------------------

func _refresh_panel() -> void:
	var m := _main()
	if m == null or _title == null:
		return
	var it := selected_item()
	var has_nav := m.nav != null and m.nav.is_set()
	_btn_clear.disabled = not has_nav
	_btn_target.disabled = it.is_empty()
	_btn_fly.disabled = it.is_empty() and not has_nav
	if it.is_empty():
		var info := m.state.galaxy.get_system(m.state.current_system)
		_title.text = info.name if info != null else "System"
		var lines := PackedStringArray(["Click a station, gate, ship or asteroid field.", "", "Wheel: zoom   RMB drag: pan"])
		if has_nav:
			lines.append("")
			lines.append("Target: %s" % m.nav.label)
		_info.text = "\n".join(lines)
		return
	_title.text = it["name"] as String
	_info.text = "\n".join(item_lines(it, m))


## The panel lines of an item.
func item_lines(it: Dictionary, m: Main) -> PackedStringArray:
	var out := PackedStringArray()
	var kind := it["kind"] as int
	var kind_name := KIND_NAMES[clampi(kind, 0, KIND_NAMES.size() - 1)] if kind < KIND_NAMES.size() else "Object"
	kind_name = it.get("kind_name", kind_name) as String
	out.append(kind_name)
	var sub := it["sub"] as String
	if sub != "" and sub != kind_name and not it.has("lines"):
		out.append(sub)
	var fac := it["faction"] as String
	if fac != "" and kind != MapMath.K_GATE:
		out.append("Faction: %s" % GalaxyMap.faction_name(fac))
	if (kind == MapMath.K_SHIP or kind == MapMath.K_STATION) and not it.has("signal"):
		out.append("Stance: %s" % MapMath.stance_name(it["stance"] as int))
	if is_instance_valid(m.player):
		var pos := it["pos"] as Vector3
		var ref := it["ref"] as WeakRef
		if ref != null:
			var n := ref.get_ref() as Node3D
			if n != null and is_instance_valid(n) and not (n is VoxelBody and not (n is Ship)):
				pos = n.global_position
		out.append("Distance: %s" % _dist(m.player.global_position.distance_to(pos)))
		out.append("Height: %+d m" % roundi(pos.y - m.player.global_position.y))
	if kind == MapMath.K_GATE:
		out.append("Lane: %s" % ["open", "locked", "damaged"][clampi(it["lane"] as int, 0, 2)])
		if it["next"] as bool:
			out.append("On your route")
	if it.has("lines"):   # a building site or a signal says its own
		out.append("")
		out.append_array(it["lines"] as PackedStringArray)
	if it["mission"] as bool:
		out.append("")
		out.append("Mission: %s" % (it["mission_label"] as String))
	if m.nav != null and m.nav.is_set() and m.nav.key == (it["key"] as String):
		out.append("")
		out.append("This is your target")
	out.append("")
	out.append(InputSetup.expand("{fly_there}: fly there"))
	return out


static func _dist(dist_m: float) -> String:
	return Hud.StationMarker.format_distance(dist_m)


# --- drawing -------------------------------------------------------------------------------

## A cached shaped line of text (shaping happens once per text, not once per frame).
func _line(text: String, fsize: int) -> TextLine:
	var key := "%d|%s" % [fsize, text]
	var tl := _lines.get(key) as TextLine
	if tl == null:
		if _lines.size() > 400:
			_lines.clear()
		tl = TextLine.new()
		tl.add_string(text, _font, fsize)
		_lines[key] = tl
	return tl


func _text(ci: CanvasItem, pos: Vector2, s: String, col: Color, fsize := 14, align := HORIZONTAL_ALIGNMENT_LEFT, width := -1.0) -> void:
	_font.draw_string(ci.get_canvas_item(), pos + Vector2(1, 1), s, align, width, fsize, Color(0, 0, 0, 0.75))
	_font.draw_string(ci.get_canvas_item(), pos, s, align, width, fsize, col)


## `s` with its outline from the line cache, the top left at `pos`.
func _cached_text(ci: CanvasItem, pos: Vector2, s: String, col: Color, fsize: int) -> void:
	var tl := _line(s, fsize)
	tl.draw_outline(ci.get_canvas_item(), pos, 2, Color(0, 0, 0, 0.75))
	tl.draw(ci.get_canvas_item(), pos, col)


## Draws `s` centred above `p` unless it would sit on a label drawn before; the first labels win.
func _label(ci: CanvasItem, p: Vector2, s: String, col: Color, fsize := 13, below := false) -> void:
	var tl := _line(s, fsize)
	var ts := tl.get_size()
	var y := p.y + (22.0 if below else -14.0) - tl.get_line_ascent()
	var r := Rect2(p.x - ts.x * 0.5 - 2.0, y - 1.0, ts.x + 4.0, ts.y + 2.0)
	for c in _claimed:
		if c.intersects(r):
			return
	_claimed.append(r)
	_cached_text(ci, Vector2(p.x - ts.x * 0.5, y), s, col, fsize)


func _draw() -> void:
	if not visible:
		return
	var t0 := Time.get_ticks_usec()
	var m := _main()
	if m == null or m.state == null or not is_instance_valid(m.player):
		return
	var sc := view["scale"] as float
	var area := view["size"] as Vector2
	var centre := view["centre"] as Vector2
	var half := area * 0.5
	draw_rect(Rect2(Vector2.ZERO, size), GalaxyMap.COL_BACKDROP)
	var me := m.player.global_position
	var me_p := GalaxyMap.to_screen(MapMath.plane(me), view)
	# Range rings around the ship.
	for r in RING_M:
		var rp := r * sc
		if rp >= 18.0 and rp < 6.0 * maxf(area.x, area.y):
			draw_arc(me_p, rp, 0.0, TAU, 72, COL_RING, 1.0, true)
			_cached_text(self, me_p + Vector2(4.0, -rp - 3.0 - 12.0), MapMath.range_label(r), Color(0.6, 0.75, 0.95, 0.5), 12)
	var items := _items()
	var n := items.size()
	var sel := selected_key
	var nav_key := m.nav.key if m.nav != null and m.nav.valid(m.state.current_system) else ""
	# One pass: the screen position of every item, which of them are on screen, and in which draw list they go.
	_scr.resize(n)
	_k_gate.clear()
	_k_station.clear()
	_k_wreck.clear()
	_k_loot.clear()
	_k_ship.clear()
	_over.clear()
	var lo := Vector2(-20.0, -20.0)
	var hi := area + Vector2(20.0, 20.0)
	for i in n:
		var it := items[i]
		var pos := it["pos"] as Vector3
		var p := half + (Vector2(pos.x, pos.z) - centre) * sc
		_scr[i] = p
		var kind := it["kind"] as int
		if kind == MapMath.K_FIELD:
			var fr := maxf((it["radius"] as float) * sc, 6.0)
			draw_circle(p, fr, it["col"] as Color)   # fields lie below everything: drawn first, in the snapshot order
			continue
		if p.x < lo.x or p.y < lo.y or p.x > hi.x or p.y > hi.y:
			continue
		match kind:
			MapMath.K_GATE:
				_k_gate.append(i)
			MapMath.K_STATION:
				_k_station.append(i)
			MapMath.K_WRECK:
				_k_wreck.append(i)
			MapMath.K_LOOT:
				_k_loot.append(i)
			MapMath.K_SHIP:
				_k_ship.append(i)
		if (it["mission"] as bool) or (nav_key != "" and it["key"] == nav_key) or (sel != "" and it["key"] == sel):
			_over.append(i)
	# The route: a line from the ship to the next gate.
	for i in _k_gate:
		if items[i]["next"] as bool:
			draw_line(me_p, _scr[i], Color(Hud.COL_ROUTE, 0.5), 2.0, true)
	# Icons, kinds in the draw order of the plan: gates, stations, wrecks and loot, ships (ships and height ticks in one batch).
	_tb.resize(0)
	_tb_col.resize(0)
	_tb_outline.resize(0)
	for lst: PackedInt32Array in [_k_gate, _k_station, _k_wreck, _k_loot]:
		for i in lst:
			_draw_item(items[i], _scr[i])
	for i in _k_ship:
		_batch_ship(items[i], _scr[i])
	_flush_batch()
	# Mission brackets, the nav diamond, selection.
	for i in _over:
		var it := items[i]
		var p := _scr[i]
		if it["mission"] as bool:
			MapMath.draw_icon(self, MapMath.K_MISSION, p, MapMath.COL_MISSION, 7.0)
		if nav_key != "" and it["key"] == nav_key:
			MapMath.draw_icon(self, MapMath.K_NAV, p, MapMath.COL_NAV, 9.0)
		if sel != "" and it["key"] == sel:
			draw_arc(p, 14.0, 0.0, TAU, 28, COL_SELECT, 2.0, true)
	# The player. A lost ship of a match is parked out of the way: it is nowhere.
	if m.player.alive or StationMatch.of(m) == null:
		var heading := MapMath.plane(-m.player.global_transform.basis.z)
		MapMath.draw_icon(self, MapMath.K_PLAYER, me_p, MapMath.COL_OWN.lightened(0.35), 8.0, heading)
		_cached_text(self, me_p + Vector2(-_line("You", 14).get_size().x * 0.5, 28.0 - 14.0), "You", MapMath.COL_OWN.lightened(0.35), 14)
	last_draw_us = Time.get_ticks_usec() - t0
	draw_us_sum += last_draw_us
	draws += 1


## A landmark station stands out from the others.
static func station_icon_size(it: Dictionary) -> float:
	return 10.0 if (it.get("landmark", false) as bool) else 6.0


func _draw_item(it: Dictionary, p: Vector2) -> void:
	var kind := it["kind"] as int
	var col := it["col"] as Color
	match kind:
		MapMath.K_STATION:
			if it.has("signal"):
				_draw_signal(p, col)
			else:
				MapMath.draw_icon(self, kind, p, col, station_icon_size(it))
		MapMath.K_GATE:
			MapMath.draw_icon(self, kind, p, col, 8.0)
			if it["next"] as bool:
				MapMath.draw_icon(self, MapMath.K_NEXT, p, Hud.COL_ROUTE, 8.0)
		_:
			MapMath.draw_icon(self, kind, p, col, 5.0)
	_height_tick(it, p, col, kind)


## A hollow diamond with a dot: something that is not known as a place of anybody's.
func _draw_signal(p: Vector2, col: Color) -> void:
	var r := 9.0
	var pts := PackedVector2Array([p + Vector2(0, -r), p + Vector2(r, 0), p + Vector2(0, r), p + Vector2(-r, 0),
			p + Vector2(0, -r)])
	draw_polyline(pts, Color(0, 0, 0, 0.7), 4.0, true)
	draw_polyline(pts, col, 2.0, true)
	draw_circle(p, 2.5, col)


## The small triangle beside an icon that is more than HEIGHT_TICK_M above or below the ship (into the triangle batch).
func _height_tick(it: Dictionary, p: Vector2, col: Color, kind: int) -> void:
	var h := it["height"] as float
	if absf(h) > HEIGHT_TICK_M and kind != MapMath.K_FIELD:
		var d := -1.0 if h > 0.0 else 1.0
		var o := p + Vector2(11.0, 0.0)
		var c2 := Color(col, 0.85)
		_tb.append(o + Vector2(0, -4.0 * d))
		_tb.append(o + Vector2(-3.5, 2.0 * d))
		_tb.append(o + Vector2(3.5, 2.0 * d))
		_tb_col.append(c2)
		_tb_col.append(c2)
		_tb_col.append(c2)


## A ship triangle (same shape as MapMath.draw_icon K_SHIP at size 6) into the batch, with its outline.
func _batch_ship(it: Dictionary, p: Vector2) -> void:
	var col := it["col"] as Color
	var h := it["heading"] as Vector2
	var perp := Vector2(-h.y, h.x)
	var tip := p + h * 8.4
	var back := p - h * 5.4
	var b1 := back + perp * 5.4
	var b2 := back - perp * 5.4
	_tb.append(tip)
	_tb.append(b1)
	_tb.append(b2)
	_tb_col.append(col)
	_tb_col.append(col)
	_tb_col.append(col)
	_tb_outline.append(tip)
	_tb_outline.append(b1)
	_tb_outline.append(b1)
	_tb_outline.append(b2)
	_tb_outline.append(b2)
	_tb_outline.append(tip)
	_height_tick(it, p, col, MapMath.K_SHIP)


func _flush_batch() -> void:
	if _tb.is_empty():
		return
	RenderingServer.canvas_item_add_triangle_array(get_canvas_item(), _idx_empty, _tb, _tb_col)
	if not _tb_outline.is_empty():
		draw_multiline(_tb_outline, Color(0, 0, 0, 0.6), 1.0)


## The label layer (the Labels child's `_draw`): labels in the order of importance, so the first win the space. Its time counts
## into `draw_us_sum` like the map's own.
func _draw_labels_layer(ci: CanvasItem) -> void:
	var t0 := Time.get_ticks_usec()
	var m := _main()
	if m == null or m.state == null or not is_instance_valid(m.player):
		return
	var items := _items()
	if _label_gen != m.scan.gathers:
		_label_gen = m.scan.gathers
		_label_texts.clear()
	var sc := view["scale"] as float
	var area := view["size"] as Vector2
	var centre := view["centre"] as Vector2
	var half := area * 0.5
	var me_p := GalaxyMap.to_screen(MapMath.plane(m.player.global_position), view)
	_claimed.clear()
	_claimed.append(Rect2(me_p + Vector2(-20, 14), Vector2(40, 18)).grow(LABEL_SHIP_SLACK_PX))
	_scr.resize(items.size())
	var on_screen := PackedInt32Array()
	for i in items.size():
		var pos := items[i]["pos"] as Vector3
		var p := half + (Vector2(pos.x, pos.z) - centre) * sc
		_scr[i] = p
		if p.x < 0.0 or p.y < 0.0 or p.x > area.x or p.y > area.y:
			continue
		on_screen.append(i)
	# Selected, then missions and the route gate, then gates, stations, wrecks, fields; ships last (and only zoomed in).
	for pass_i in 6:
		if pass_i == 5 and sc < SHIP_LABELS_FROM:
			continue   # no ship or crate label at this zoom: skip the pass altogether
		if pass_i == 4 and sc < FIELD_LABELS_FROM:
			continue
		for i in on_screen:
			var it := items[i]
			var kind := it["kind"] as int
			var is_sel: bool = selected_key != "" and it["key"] == selected_key
			var mission := it["mission"] as bool
			var take := false
			match pass_i:
				0:
					take = is_sel
				1:
					take = (mission or it["next"] as bool) and not is_sel
				2:
					take = kind == MapMath.K_GATE and not is_sel and not mission and not (it["next"] as bool)
				3:
					take = (kind == MapMath.K_STATION or kind == MapMath.K_WRECK) and not is_sel and not mission
				4:
					take = kind == MapMath.K_FIELD and not is_sel
				5:
					take = (kind == MapMath.K_SHIP or kind == MapMath.K_LOOT) and not is_sel
			if not take:
				continue
			var p := _scr[i]
			var col := (it["col"] as Color).lightened(0.25)
			if kind == MapMath.K_FIELD:
				col = Color(0.8, 0.76, 0.66, 0.8)
				p += Vector2(0, -(it["radius"] as float) * sc + 14.0)
			_label(ci, p, _label_text(it), col, 14 if is_sel else 13)
	draw_us_sum += Time.get_ticks_usec() - t0


func _label_text(it: Dictionary) -> String:
	var key := it["key"] as String
	var cached := _label_texts.get(key, "") as String
	if cached != "":
		return cached
	var kind := it["kind"] as int
	var s := it["name"] as String
	match kind:
		MapMath.K_GATE:
			s = ("> " if (it["next"] as bool) else "") + s
			var sub := it["sub"] as String
			if sub.contains("("):
				s += " " + sub.substr(sub.find("("))
		MapMath.K_STATION:
			var sub2 := it["sub"] as String
			if sub2.contains("  "):
				s += " (" + sub2.get_slice("  ", 1) + ")"
		MapMath.K_FIELD:
			s = "%s (%s)" % [s, (it["sub"] as String).get_slice(" ", 0)]
	_label_texts[key] = s
	return s


## The legend and the key line (the Legend child draws it once).
func _draw_legend(ci: CanvasItem) -> void:
	var x := 22.0
	var y := size.y - 118.0
	ci.draw_rect(Rect2(x - 10, y - 24, 230, 126), Color(0, 0, 0, 0.4))
	_text(ci, Vector2(x, y - 6), "Legend", COL_DIM, 14)
	for s in 4:
		y += 20.0
		MapMath.draw_icon(ci, MapMath.K_SHIP, Vector2(x + 6, y - 5), MapMath.stance_colour(s), 4.5)
		_text(ci, Vector2(x + 22, y), ["Own", "Friendly", "Neutral", "Hostile"][s] as String, COL_TEXT, 14)
	y += 20.0
	MapMath.draw_icon(ci, MapMath.K_MISSION, Vector2(x + 6, y - 5), MapMath.COL_MISSION, 3.5)
	_text(ci, Vector2(x + 22, y), "Mission target", COL_TEXT, 14)
	_text(ci, Vector2((view["size"] as Vector2).x * 0.5 - 330, size.y - 14),
			InputSetup.expand("LMB select   RMB drag: pan   Wheel: zoom   {ui_accept}: set target   {system_map} / {pause}: close   {galaxy_map} / {map_switch}: galaxy map"), COL_DIM, 14,
			HORIZONTAL_ALIGNMENT_CENTER, 660.0)
