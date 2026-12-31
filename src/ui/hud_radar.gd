class_name HudRadar
extends Control
## The minimap (docs/plan-map.md step 6): a round radar at the top left of the HUD. It turns with the ship (forward is up),
## shows what `SystemScan` found within the range (1, 3 or 10 km), a short stem for the height above or below the ship's plane,
## and pins the gates that are out of range, the navigation target and the next route gate to its rim. Own node, so hud.gd stays
## small and the radar can be hidden and timed alone. Keys (read from Hud._unhandled_input): comma on/off, period range.
##
## Cost (polish 2026-12-15): the disc, grid and rings live on a child control that draws once; the per-frame `_draw` batches the
## ship triangles and their outlines into two calls, draws at most MAX_DRAWN items (hostiles, the route gate, the target and
## missions first, then the nearest), and takes its text from cached `TextLine`s instead of shaping strings every frame.

const R := 100.0
const PAD := 4.0
const CENTRE := Vector2(28.0 + 100.0, 16.0 + 100.0)   ## the disc spans x 28..228, y 16..216; the mission log starts 6 px below
const MAX_DRAWN := 48
const PREFS_PATH := "user://ui_prefs.cfg"
const LABEL_SHOWN_S := 1.5
const COL_DISC := Color(0.02, 0.04, 0.08, 0.58)
const COL_RIM := Color(0.5, 0.72, 0.95, 0.75)
const COL_GRID := Color(0.5, 0.72, 0.95, 0.16)
const COL_STEM := Color(1, 1, 1, 0.3)
const COL_TEXT := Color(0.85, 0.93, 1.0, 0.7)
const COL_OUTLINE := Color(0, 0, 0, 0.6)
const RIM_FONT := 11
const RANGE_FONT := 14
const SHIP_S := 3.5
## Own hangar drones (stage 2(a), docs/plan-hangar.md): a small bright diamond with a dark outline, a bit smaller than a ship triangle.
const DRONE_S := 3.0
const COL_DRONE := Color(0.55, 1.0, 0.75, 1.0)

## Microseconds of `_process` and `_draw` summed over all radars since start, and the frames drawn (measurement tool).
static var process_us := 0
static var draw_us := 0
static var frames := 0

var on := true
var range_i := 1
## Rim markers of the last draw: {key, kind, rim (px from the centre), nav (bool)}. For tests.
var last_rim: Array[Dictionary] = []
## The short names written on the rim in the last draw (tests).
var last_labels: Array[String] = []
## Items drawn in the last frame, and the farthest reach (centre distance plus glyph extent) of any glyph in px (tests: <= R).
var last_drawn := 0
var last_reach := 0.0
## Own drones drawn in the last frame (tests).
var last_drones := 0
var hud: Hud
var _font: Font
var _label_until := -1.0
var _t := 0.0
var _prefs_path := PREFS_PATH
var _lines := {}   # "size|text" -> TextLine
# Scratch arrays of one draw, kept between frames (no allocation per frame).
var _c_i := PackedInt32Array()
var _c_d := PackedFloat64Array()
var _c_prio := PackedByteArray()
var _tri := PackedVector2Array()
var _tri_col := PackedColorArray()
var _tri_outline := PackedVector2Array()
var _stem_lines := PackedVector2Array()
var _stem_dots := PackedVector2Array()
var _idx_empty := PackedInt32Array()
var _fields := PackedInt32Array()
var _range_tl: TextLine   # the range label's line, looked up again only when the range or its 'Radar' prefix changes
var _range_i := -1
var _range_shown := false
var _rim_gates := PackedInt32Array()
var _sz_tab := PackedFloat32Array()   # glyph size and extent per item kind
var _ext_tab := PackedFloat32Array()


## The static layer: disc, grid, rings, rim and the forward tick. Drawn once (it never changes), behind the radar's own draw.
class Backdrop extends Control:
	func _draw() -> void:
		var c := Vector2(R, R) + Vector2(PAD, PAD)
		draw_circle(c, R, COL_DISC)
		draw_line(c + Vector2(-R, 0), c + Vector2(R, 0), COL_GRID, 1.0)
		draw_line(c + Vector2(0, -R), c + Vector2(0, R), COL_GRID, 1.0)
		draw_arc(c, R * 0.5, 0.0, TAU, 48, COL_GRID, 1.0, true)
		draw_arc(c, R, 0.0, TAU, 72, COL_RIM, 2.0, true)
		# Forward tick at the top of the rim.
		draw_colored_polygon(PackedVector2Array([c + Vector2(0, -R - 3.0), c + Vector2(-4, -R + 5.0), c + Vector2(4, -R + 5.0)]), COL_RIM)


## The disc's square in canvas units (the HUD base canvas keeps its 1080 height and grows in width: the corner stays put).
static func rect(_view: Vector2) -> Rect2:
	return Rect2(CENTRE - Vector2(R, R), Vector2(R, R) * 2.0)


## Right edge of the disc: the help box starts 16 px right of it.
static func right_edge() -> float:
	return CENTRE.x + R


## Where an own drone at `local` (the ship's frame, metres) sits on the disc, px from the centre: the planar offset times `k`,
## pulled in so the whole glyph stays inside a disc of radius `r`.
static func drone_point(local: Vector3, k: float, r: float) -> Vector2:
	return MapMath.fit_glyph(Vector2(local.x, local.z) * k, DRONE_S + 1.0, r)


static func range_m(i: int) -> float:
	return MapMath.RANGES_M[clampi(i, 0, MapMath.RANGES_M.size() - 1)]


static func read_prefs(path: String) -> Dictionary:
	var out := {"on": true, "range_i": 1}
	var cf := ConfigFile.new()
	if cf.load(path) != OK:
		return out
	out["on"] = cf.get_value("radar", "on", true) as bool
	out["range_i"] = clampi(cf.get_value("radar", "range_i", 1) as int, 0, MapMath.RANGES_M.size() - 1)
	return out


static func write_prefs(path: String, p_on: bool, p_range_i: int) -> void:
	var cf := ConfigFile.new()
	cf.load(path)   # keeps other sections; a missing file is fine
	cf.set_value("radar", "on", p_on)
	cf.set_value("radar", "range_i", p_range_i)
	cf.save(path)


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_font = ThemeDB.fallback_font
	for kind in 10:
		var sz := 4.5 if kind == MapMath.K_GATE else (3.5 if kind == MapMath.K_STATION or kind == MapMath.K_SHIP else 3.0)
		_sz_tab.append(sz)
		_ext_tab.append(MapMath.icon_extent(kind, sz))
	position = rect(Vector2.ZERO).position - Vector2(PAD, PAD)
	size = Vector2(R, R) * 2.0 + Vector2(PAD, PAD) * 2.0
	var bd := Backdrop.new()
	bd.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bd.show_behind_parent = true
	bd.position = Vector2.ZERO
	bd.size = size
	add_child(bd)
	if hud == null:
		hud = get_parent() as Hud
	use_prefs(PREFS_PATH)
	visible = false


## Reads on/range from `path` and writes there on every change.
func use_prefs(path: String) -> void:
	_prefs_path = path
	var p := read_prefs(path)
	on = p["on"] as bool
	range_i = p["range_i"] as int


func toggle() -> void:
	on = not on
	_save()


func cycle_range() -> void:
	range_i = MapMath.next_range(range_i)
	_label_until = _t + LABEL_SHOWN_S
	_save()


func _save() -> void:
	write_prefs(_prefs_path, on, range_i)


## The radar's keys. Returns true when it used the event. Not in a modal, build mode or a text field (comma and period are the
## build mirror planes there).
func handle_key(event: InputEvent) -> bool:
	if hud != null and hud.build_mode or UiModal.is_open() or UiModal.typing(self) or Main.observer or StartScreen.title_open:
		return false
	if event.is_action_pressed("radar_toggle"):
		toggle()
		return true
	if event.is_action_pressed("radar_range") and on:
		cycle_range()
		return true
	return false


func _main() -> Main:
	return hud._main() if hud != null else null


## True when the radar should be on screen now.
func wanted() -> bool:
	if not on or hud == null or not is_instance_valid(hud.ship) or not hud.ship.alive or hud.build_mode:
		return false
	if UiModal.is_open() or StartScreen.title_open or Main.observer or hud.cam == null:
		return false
	var m := _main()
	return m != null and m.system != null and m.state != null and (m.jump == null or m.jump.state != JumpController.State.TUNNEL)


func _process(delta: float) -> void:
	_t += delta
	var t0 := Time.get_ticks_usec()
	var want := wanted()
	if want != visible:
		visible = want
	if want:
		var m := _main()
		m.scan.items(m, 0.125)
		queue_redraw()
	process_us += Time.get_ticks_usec() - t0


## A cached shaped line of text (shaping happens once per text, not once per frame).
func _line(text: String, fsize: int) -> TextLine:
	var key := "%d|%s" % [fsize, text]
	var tl := _lines.get(key) as TextLine
	if tl == null:
		if _lines.size() > 64:
			_lines.clear()
		tl = TextLine.new()
		tl.add_string(text, _font, fsize)
		_lines[key] = tl
	return tl


func _text_at(tl: TextLine, pos: Vector2, col: Color) -> void:
	tl.draw_outline(get_canvas_item(), pos, 2, Color(0, 0, 0, 0.75))
	tl.draw(get_canvas_item(), pos, col)


func _draw() -> void:
	var t0 := Time.get_ticks_usec()
	last_rim.clear()
	last_labels.clear()
	last_drawn = 0
	last_drones = 0
	last_reach = 0.0
	var m := _main()
	if m == null or not is_instance_valid(hud.ship):
		return
	var ci := get_canvas_item()
	var c := Vector2(R, R) + Vector2(PAD, PAD)
	var rng := range_m(range_i)
	var k := R / rng
	var ship := hud.ship
	var inv := ship.global_transform.basis.orthonormalized().inverse()
	var at := ship.global_position
	var scan := m.scan
	var items := scan.current()
	var n := items.size()
	var sys := m.state.current_system
	var nav_key := m.nav.key if m.nav != null and m.nav.valid(sys) else ""
	var nav_i := scan.index_of(nav_key) if nav_key != "" else -1
	# Every item into the ship's frame in two native calls, the fields of the snapshot read from packed arrays.
	var locals: PackedVector3Array = Transform3D(inv, inv * -at) * scan.pk_pos
	var heads: PackedVector3Array = Transform3D(inv, Vector3.ZERO) * scan.pk_head
	var kinds := scan.pk_kind
	var flags := scan.pk_flag
	var cols := scan.pk_col
	var prios := scan.pk_prio
	var rng2 := rng * rng
	# Own hangar drones are drawn below as their own marker; the scan's ship triangle for them is skipped.
	var own_drones: Array[Drone] = []
	var hs := HangarSystem.of(ship)
	if hs != null:
		own_drones = hs.out()
	var skip := {}
	for d in own_drones:
		if is_instance_valid(d):
			skip[d.get_instance_id()] = true
	# Classify: what is in range (3D) is a candidate, gates out of range go to the rim, fields are discs.
	_c_i.resize(n)
	_c_d.resize(n)
	_c_prio.resize(n)
	var cn := 0
	_fields.clear()
	_rim_gates.clear()
	for i in n:
		var kind := kinds[i]
		if kind == MapMath.K_FIELD:
			_fields.append(i)
			continue
		var d2 := locals[i].length_squared()
		if d2 > rng2:
			if kind == MapMath.K_GATE and i != nav_i:
				_rim_gates.append(i)
			continue
		_c_i[cn] = i
		_c_d[cn] = sqrt(d2)
		_c_prio[cn] = 0 if i == nav_i else prios[i]
		cn += 1
	_c_i.resize(cn)
	_c_d.resize(cn)
	_c_prio.resize(cn)
	# Fields first, as faint discs scaled to the range, clipped by skipping those that lie wholly outside.
	for i in _fields:
		var it := items[i]
		var local := locals[i]
		var p := Vector2(local.x, local.z) * k
		var rr := clampf((it["radius"] as float) * k, 3.0, R)
		var pl := p.length()
		if pl - rr > R:
			continue
		if pl + rr > R:
			rr = maxf(R - pl, 3.0) if pl < R else 3.0
		if pl <= R:
			draw_circle(c + p, rr, cols[i])
	# At most MAX_DRAWN items: the keepers first, then the nearest.
	var pick := MapMath.select_drawn(_c_d, _c_prio, MAX_DRAWN)
	_tri.resize(MAX_DRAWN * 3)
	_tri_col.resize(MAX_DRAWN * 3)
	_tri_outline.resize(MAX_DRAWN * 6)
	var n_stem := 0
	var n_dot := 0
	var ships_n := 0
	_stem_lines.resize(MAX_DRAWN * 2)
	_stem_dots.resize(MAX_DRAWN * 2)
	for j in pick.size():
		var idx := _c_i[pick[j]]
		var local := locals[idx]
		var kind := kinds[idx]
		if not skip.is_empty() and kind == MapMath.K_SHIP:
			var wr := items[idx].get("ref") as WeakRef
			var ro: Object = wr.get_ref() if wr != null else null
			if ro != null and skip.has(ro.get_instance_id()):
				continue
		var fl := flags[idx]
		var p := Vector2(local.x, local.z) * k
		var stem := clampf(-local.y * k, -MapMath.STEM_MAX, MapMath.STEM_MAX)
		var is_gate_next := kind == MapMath.K_GATE and (fl & SystemScan.F_NEXT) != 0
		var is_mission := (fl & SystemScan.F_MISSION) != 0
		var sz := _sz_tab[kind]
		var ext := _ext_tab[kind]
		if is_gate_next or is_mission:
			ext = MapMath.icon_extent(kind, sz, is_gate_next, is_mission)
		var ip := Vector2(p.x, p.y + stem)
		var il := ip.length()
		var lim := R - ext
		if il > lim:
			ip *= lim / il
			il = lim
		last_reach = maxf(last_reach, il + ext)
		if absf(stem) > 2.0:
			_stem_lines[n_stem] = c + p
			_stem_lines[n_stem + 1] = c + ip
			n_stem += 2
			_stem_dots[n_dot] = c + p + Vector2(-1.2, 0)
			_stem_dots[n_dot + 1] = c + p + Vector2(1.2, 0)
			n_dot += 2
		var col := cols[idx]
		if kind == MapMath.K_SHIP:
			# The heading is in the world plane: turned into the ship's frame (forward up). Triangles go into one batch.
			var hv := heads[idx]
			var h := Vector2(hv.x, hv.z)
			var hlen := h.length()
			h = h / hlen if hlen > 0.001 else Vector2.UP
			var perp := Vector2(-h.y, h.x)
			var q := c + ip
			var tip := q + h * (SHIP_S * 1.4)
			var back := q - h * (SHIP_S * 0.9)
			var b1 := back + perp * (SHIP_S * 0.9)
			var b2 := back - perp * (SHIP_S * 0.9)
			var o := ships_n * 3
			_tri[o] = tip
			_tri[o + 1] = b1
			_tri[o + 2] = b2
			_tri_col[o] = col
			_tri_col[o + 1] = col
			_tri_col[o + 2] = col
			var oo := o * 2
			_tri_outline[oo] = tip
			_tri_outline[oo + 1] = b1
			_tri_outline[oo + 2] = b1
			_tri_outline[oo + 3] = b2
			_tri_outline[oo + 4] = b2
			_tri_outline[oo + 5] = tip
			ships_n += 1
		else:
			MapMath.draw_icon(self, kind, c + ip, col, sz)
			if is_gate_next:
				MapMath.draw_icon(self, MapMath.K_NEXT, c + ip, Hud.COL_ROUTE, sz)
		if is_mission:
			MapMath.draw_icon(self, MapMath.K_MISSION, c + ip, MapMath.COL_MISSION, SHIP_S)
		last_drawn += 1
	if n_stem > 0:
		_stem_lines.resize(n_stem)
		draw_multiline(_stem_lines, COL_STEM, 1.0)
		_stem_dots.resize(n_dot)
		draw_multiline(_stem_dots, COL_STEM, 2.4)
	if ships_n > 0:
		_tri.resize(ships_n * 3)
		_tri_col.resize(ships_n * 3)
		_tri_outline.resize(ships_n * 6)
		RenderingServer.canvas_item_add_triangle_array(ci, _idx_empty, _tri, _tri_col)
		draw_multiline(_tri_outline, COL_OUTLINE, 1.0)
	# Own drones: a small diamond each, those within the radar range.
	for d in own_drones:
		if not is_instance_valid(d) or not d.is_inside_tree():
			continue
		var dl := inv * (d.global_position - at)
		if dl.length_squared() > rng2:
			continue
		var dp := c + drone_point(dl, k, R)
		var dia := PackedVector2Array([dp + Vector2(0, -DRONE_S), dp + Vector2(DRONE_S, 0), dp + Vector2(0, DRONE_S), dp + Vector2(-DRONE_S, 0)])
		draw_colored_polygon(dia, COL_DRONE)
		draw_polyline(PackedVector2Array([dia[0], dia[1], dia[2], dia[3], dia[0]]), Color(0, 0, 0, 0.9), 1.4)
		last_drones += 1
		last_reach = maxf(last_reach, (dp - c).length() + DRONE_S)
	# Gates out of range sit on the rim; the route gate and the target are bigger and carry a short name.
	var next_j := -1
	for j in _rim_gates.size():
		var gi := _rim_gates[j]
		var it := items[gi]
		var rr := MapMath.to_radar(locals[gi], rng, R)
		if (flags[gi] & SystemScan.F_NEXT) != 0:
			next_j = gi
			continue
		_rim_marker(c, rr["rim"] as Vector2, (it["col"] as Color).lightened(0.15), false)
		last_rim.append({"key": it["key"], "kind": MapMath.K_GATE, "rim": rr["rim"], "nav": false})
	if next_j >= 0:
		var it := items[next_j]
		var rr := MapMath.to_radar(locals[next_j], rng, R)
		_rim_marker(c, rr["rim"] as Vector2, Hud.COL_ROUTE, true)
		_rim_label(c, rr["rim"] as Vector2, it["name"] as String, Hud.COL_ROUTE)
		last_rim.append({"key": it["key"], "kind": MapMath.K_NEXT, "rim": rr["rim"], "nav": false})
	# The navigation target: always drawn.
	if nav_key != "":
		var local := inv * (m.nav.pos() - at)
		var rr := MapMath.to_radar(local, rng, R)
		if rr["inside"] as bool:
			var ext := MapMath.icon_extent(MapMath.K_NAV, 3.5)
			var ip := MapMath.fit_glyph((rr["p"] as Vector2) + Vector2(0, rr["stem"] as float), ext, R)
			last_reach = maxf(last_reach, ip.length() + ext)
			MapMath.draw_icon(self, MapMath.K_NAV, c + ip, MapMath.COL_NAV, 3.5)
		else:
			_rim_marker(c, rr["rim"] as Vector2, MapMath.COL_NAV, true)
			_rim_label(c, rr["rim"] as Vector2, m.nav.label, MapMath.COL_NAV)
			last_rim.append({"key": m.nav.key, "kind": MapMath.K_NAV, "rim": rr["rim"], "nav": true})
	# The player at the centre.
	MapMath.draw_icon(self, MapMath.K_PLAYER, c, MapMath.COL_OWN.lightened(0.3), 3.5)
	var shown := _t < _label_until
	if _range_tl == null or _range_i != range_i or _range_shown != shown:
		_range_i = range_i
		_range_shown = shown
		_range_tl = _line(range_label_text(), RANGE_FONT)
	var lab := _range_tl
	var lpos := c + Vector2(-lab.get_size().x * 0.5, R - 8.0 - lab.get_line_ascent())
	_text_at(lab, lpos, Color(1, 1, 1, 0.95) if _t < _label_until else COL_TEXT)
	draw_us += Time.get_ticks_usec() - t0
	frames += 1


## "3 km", or "Radar 3 km" for a moment after the range changed.
func range_label_text() -> String:
	var s := MapMath.range_label(range_m(range_i))
	return "Radar " + s if _t < _label_until else s


## A rim marker: a triangle pointing outward, wholly inside the disc (`MapMath.rim_marker`).
func _rim_marker(c: Vector2, rim: Vector2, col: Color, big: bool) -> void:
	var pts := MapMath.rim_marker(rim, big)
	for i in pts.size():
		pts[i] += c
		last_reach = maxf(last_reach, (pts[i] - c).length())
	draw_colored_polygon(pts, col)
	draw_polyline(PackedVector2Array([pts[0], pts[1], pts[2], pts[0]]), COL_OUTLINE, 1.0)


## The short name of a rim marker, inside the disc next to it.
func _rim_label(c: Vector2, rim: Vector2, text: String, col: Color) -> void:
	var s := MapMath.short_name(text)
	var tl := _line(s, RIM_FONT)
	var r := MapMath.rim_label_rect(rim, tl.get_size(), R)
	_text_at(tl, c + r.position, col)
	last_labels.append(s)
