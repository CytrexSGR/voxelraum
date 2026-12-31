class_name LabChart
extends Control
## One curve chart of the Lab page (docs/plan-sandbox.md, Decision E): a title, a few lines over game hours, axes with round
## ticks. `set_data` stores the series and calls `queue_redraw`; nothing is rebuilt per update. `layout` is the pure part (value
## range, ticks, polyline points in pixels) so a test can check it without a renderer.

const PAD_L := 52.0
const PAD_R := 10.0
const PAD_T := 24.0
const PAD_B := 20.0
const FONT_S := 13
const GRID := Color(1, 1, 1, 0.10)

var title := ""
var _xs := PackedFloat32Array()
var _lines: Array[PackedFloat32Array] = []
var _colours: Array[Color] = []
var _names := PackedStringArray()
var _layout: Dictionary = {}


func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	custom_minimum_size = Vector2(240, 150)
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	resized.connect(_relayout)


## `lines[i]` belongs to `xs[0 .. lines[i].size())`; a line may be shorter than `xs` (a pinned overlay of a shorter run).
func set_data(xs: PackedFloat32Array, lines: Array[PackedFloat32Array], colours: Array[Color]) -> void:
	_xs = xs
	_lines = lines
	_colours = colours
	_relayout()


## Title and one legend name per line (extra names are ignored, missing ones are blank).
func set_labels(title_in: String, names: PackedStringArray) -> void:
	title = title_in
	_names = names
	queue_redraw()


func current_layout() -> Dictionary:
	return _layout


func _relayout() -> void:
	_layout = layout(_xs, _lines, size)
	queue_redraw()


## Pure. `{"plot": Rect2, "x_min", "x_max", "y_min", "y_max", "x_ticks": PackedFloat32Array, "y_ticks": PackedFloat32Array,
## "polylines": Array[PackedVector2Array]}` for a control of `size_px`. The plot area is the control minus the paddings; y
## runs over the finite values with 5 % air (a flat line gets a window around its value); a line of more points than the plot
## has pixels is thinned by a stride, its last point stays. Empty input gives an empty plot over 0..1.
static func layout(xs: PackedFloat32Array, lines: Array[PackedFloat32Array], size_px: Vector2) -> Dictionary:
	var plot := Rect2(PAD_L, PAD_T, maxf(size_px.x - PAD_L - PAD_R, 1.0), maxf(size_px.y - PAD_T - PAD_B, 1.0))
	var x_min := INF
	var x_max := -INF
	var y_min := INF
	var y_max := -INF
	for line in lines:
		var n := mini(xs.size(), line.size())
		for i in n:
			var y := line[i]
			if is_nan(y) or is_inf(y):
				continue
			x_min = minf(x_min, xs[i])
			x_max = maxf(x_max, xs[i])
			y_min = minf(y_min, y)
			y_max = maxf(y_max, y)
	if x_min > x_max:
		x_min = 0.0
		x_max = 1.0
		y_min = 0.0
		y_max = 1.0
	if x_max - x_min < 1.0e-6:
		x_max = x_min + 1.0
	if y_max - y_min < 1.0e-9:
		var air := maxf(absf(y_min) * 0.05, 0.5)
		y_min -= air
		y_max += air
	else:
		var air := (y_max - y_min) * 0.05
		y_min -= air
		y_max += air
	var polylines: Array[PackedVector2Array] = []
	for line in lines:
		var n := mini(xs.size(), line.size())
		var pts := PackedVector2Array()
		var stride := maxi(1, ceili(float(n) / maxf(plot.size.x, 1.0)))
		var i := 0
		while i < n:
			pts.append(_point(xs[i], line[i], plot, x_min, x_max, y_min, y_max))
			if i + stride >= n and i != n - 1:
				i = n - 1
			else:
				i += stride
		polylines.append(pts)
	return {"plot": plot, "x_min": x_min, "x_max": x_max, "y_min": y_min, "y_max": y_max,
		"x_ticks": ticks(x_min, x_max, maxi(2, int(plot.size.x / 90.0))),
		"y_ticks": ticks(y_min, y_max, maxi(2, int(plot.size.y / 40.0))),
		"polylines": polylines}


static func _point(x: float, y: float, plot: Rect2, x_min: float, x_max: float, y_min: float, y_max: float) -> Vector2:
	var fy := 0.5 if (is_nan(y) or is_inf(y)) else (y - y_min) / (y_max - y_min)
	return Vector2(plot.position.x + (x - x_min) / (x_max - x_min) * plot.size.x, plot.position.y + (1.0 - fy) * plot.size.y)


## Round tick values inside [lo, hi]: a step of 1, 2 or 5 times a power of ten, at most about `count` ticks.
static func ticks(lo: float, hi: float, count: int) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	var span := hi - lo
	if span <= 0.0 or count < 1:
		return out
	var raw := span / float(count)
	var mag := pow(10.0, floorf(log(raw) / log(10.0)))
	var step := mag
	for m: float in [1.0, 2.0, 5.0, 10.0]:
		step = m * mag
		if step >= raw:
			break
	var v := ceilf(lo / step - 1.0e-6) * step
	while v <= hi + step * 1.0e-6 and out.size() < 40:
		out.append(snappedf(v, step * 0.01))
		v += step
	return out


static func tick_text(v: float) -> String:
	var a := absf(v)
	if a >= 1000.0:
		return "%.0f" % v
	if a >= 10.0:
		return String.num(v, 1)
	if a >= 1.0:
		return String.num(v, 2)
	return String.num(v, 3)


func _draw() -> void:
	var font := get_theme_default_font()
	if font == null:
		return
	var lay := _layout if not _layout.is_empty() else layout(_xs, _lines, size)
	var plot := lay["plot"] as Rect2
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.03, 0.05, 0.08, 0.55))
	draw_string(font, Vector2(8, 16), title, HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_S + 1, InspectorUi.ACCENT)
	var lx := plot.end.x
	var legend_min := 8.0 + font.get_string_size(title, HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_S + 1).x + 14.0
	for i in mini(_names.size(), _colours.size()):
		var w := font.get_string_size(_names[i], HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_S - 1).x + 16.0
		lx -= w
		if lx < legend_min:
			break
		draw_rect(Rect2(lx, 8, 9, 9), _colours[i])
		draw_string(font, Vector2(lx + 12, 17), _names[i], HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_S - 1, InspectorUi.DIM)
	var x_min := lay["x_min"] as float
	var x_max := lay["x_max"] as float
	var y_min := lay["y_min"] as float
	var y_max := lay["y_max"] as float
	for v in lay["y_ticks"] as PackedFloat32Array:
		var y := plot.position.y + (1.0 - (v - y_min) / (y_max - y_min)) * plot.size.y
		draw_line(Vector2(plot.position.x, y), Vector2(plot.end.x, y), GRID)
		draw_string(font, Vector2(2, y + 4), tick_text(v), HORIZONTAL_ALIGNMENT_RIGHT, PAD_L - 6.0, FONT_S, InspectorUi.DIM)
	for v in lay["x_ticks"] as PackedFloat32Array:
		var x := plot.position.x + (v - x_min) / (x_max - x_min) * plot.size.x
		draw_line(Vector2(x, plot.position.y), Vector2(x, plot.end.y), GRID)
		draw_string(font, Vector2(x - 20, size.y - 4), "%s h" % tick_text(v), HORIZONTAL_ALIGNMENT_CENTER, 40.0, FONT_S, InspectorUi.DIM)
	draw_rect(plot, Color(InspectorUi.ACCENT, 0.3), false)
	var polys := lay["polylines"] as Array[PackedVector2Array]
	for i in polys.size():
		var pts := polys[i]
		var c := _colours[i] if i < _colours.size() else Color.WHITE
		if pts.size() >= 2:
			draw_polyline(pts, c, 1.6, true)
		elif pts.size() == 1:
			draw_circle(pts[0], 2.0, c)
