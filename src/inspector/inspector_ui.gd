class_name InspectorUi
extends RefCounted
## Static builders for the inspector widgets: one look (dark translucent panels, accent colour of the start screen).
## Every button made here has focus_mode NONE, so Space never re-fires a button that was clicked.

const ACCENT := Color(0.28, 0.86, 0.92)
const TEXT := Color(0.86, 0.9, 0.94)
const DIM := Color(0.62, 0.68, 0.74)
const PANEL_BG := Color(0.03, 0.05, 0.08, 0.84)
const FONT := 16
const FONT_HEAD := 18


static func panel_style() -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = PANEL_BG
	sb.border_color = Color(ACCENT, 0.35)
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(4)
	sb.content_margin_left = 10
	sb.content_margin_right = 10
	sb.content_margin_top = 8
	sb.content_margin_bottom = 8
	return sb


static func panel() -> PanelContainer:
	var p := PanelContainer.new()
	p.add_theme_stylebox_override("panel", panel_style())
	return p


static func _button_style(bg: Color, border: Color) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_color = border
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(3)
	sb.content_margin_left = 10
	sb.content_margin_right = 10
	sb.content_margin_top = 4
	sb.content_margin_bottom = 4
	return sb


## Applies the inspector look to a Button, CheckButton or OptionButton.
static func style_button(b: BaseButton) -> void:
	b.focus_mode = Control.FOCUS_NONE
	b.custom_minimum_size.y = 32.0
	b.add_theme_font_size_override("font_size", FONT)
	b.add_theme_color_override("font_color", TEXT)
	b.add_theme_color_override("font_hover_color", Color.WHITE)
	b.add_theme_color_override("font_pressed_color", ACCENT)
	b.add_theme_color_override("font_disabled_color", DIM.darkened(0.3))
	if b is CheckButton:
		return
	b.add_theme_stylebox_override("normal", _button_style(Color(0.1, 0.15, 0.2, 0.9), Color(ACCENT, 0.3)))
	b.add_theme_stylebox_override("hover", _button_style(Color(0.14, 0.22, 0.3, 0.95), ACCENT))
	b.add_theme_stylebox_override("pressed", _button_style(Color(0.1, 0.3, 0.36, 1.0), ACCENT))
	b.add_theme_stylebox_override("disabled", _button_style(Color(0.08, 0.1, 0.12, 0.7), Color(DIM, 0.2)))


static func heading(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", FONT_HEAD)
	l.add_theme_color_override("font_color", ACCENT)
	return l


static func label(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.add_theme_font_size_override("font_size", FONT)
	l.add_theme_color_override("font_color", TEXT)
	return l


static func button(text: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = text
	style_button(b)
	if cb.is_valid():
		b.pressed.connect(cb)
	return b


## A check button; `cb` gets the new state.
static func toggle(text: String, on: bool, cb: Callable) -> CheckButton:
	var b := CheckButton.new()
	b.text = text
	b.button_pressed = on
	style_button(b)
	if cb.is_valid():
		b.toggled.connect(cb)
	return b


## A drop-down; `cb` gets the selected index.
static func option(items: PackedStringArray, selected: int, cb: Callable) -> OptionButton:
	var o := OptionButton.new()
	for it in items:
		o.add_item(it)
	if selected >= 0 and selected < items.size():
		o.select(selected)
	style_button(o)
	o.get_popup().add_theme_font_size_override("font_size", FONT)
	if cb.is_valid():
		o.item_selected.connect(cb)
	return o


## A number field; `cb` gets the new value.
static func spin(min_v: float, max_v: float, step: float, value: float, cb: Callable) -> SpinBox:
	var s := SpinBox.new()
	s.min_value = min_v
	s.max_value = max_v
	s.step = step
	s.value = value
	s.custom_minimum_size.y = 32.0
	s.get_line_edit().add_theme_font_size_override("font_size", FONT)
	if cb.is_valid():
		s.value_changed.connect(cb)
	return s


## A horizontal slider whose value is written into a label drawn over its top right corner; `cb` gets the new value.
## The decimals shown follow `step` (0.001 -> 3). Focus NONE, so the keys keep steering the camera.
static func slider(min_v: float, max_v: float, step: float, value: float, cb: Callable) -> HSlider:
	var s := HSlider.new()
	s.min_value = min_v
	s.max_value = max_v
	s.step = step
	s.focus_mode = Control.FOCUS_NONE
	s.custom_minimum_size.y = 40.0
	s.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var decimals := 0
	if step > 0.0:
		while decimals < 6 and absf(step * pow(10.0, decimals) - roundf(step * pow(10.0, decimals))) > 1.0e-6:
			decimals += 1
	var fmt := "%." + str(decimals) + "f"
	var l := Label.new()
	l.name = "ValueLabel"
	l.set_anchors_preset(Control.PRESET_FULL_RECT)
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	l.vertical_alignment = VERTICAL_ALIGNMENT_TOP
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	l.add_theme_font_size_override("font_size", FONT - 2)
	l.add_theme_color_override("font_color", ACCENT)
	s.add_child(l)
	s.value = value
	l.text = fmt % s.value
	s.value_changed.connect(func(v: float) -> void:
		l.text = fmt % v
		if cb.is_valid():
			cb.call(v))
	return s


## Children side by side, each expanding.
static func row(children: Array) -> HBoxContainer:
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 6)
	for c: Variant in children:
		var n := c as Control
		if n == null:
			continue
		n.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		h.add_child(n)
	return h


## A grid with a header row and one row per entry of `rows`.
static func table(headers: PackedStringArray, rows: Array[PackedStringArray]) -> GridContainer:
	var g := GridContainer.new()
	g.columns = maxi(headers.size(), 1)
	g.add_theme_constant_override("h_separation", 14)
	g.add_theme_constant_override("v_separation", 3)
	for h in headers:
		var l := label(h)
		l.autowrap_mode = TextServer.AUTOWRAP_OFF  # a wrapping header breaks letter by letter in a narrow column
		l.add_theme_color_override("font_color", ACCENT)
		g.add_child(l)
	for r in rows:
		for i in g.columns:
			var l := label(r[i] if i < r.size() else "")
			l.autowrap_mode = TextServer.AUTOWRAP_OFF
			g.add_child(l)
	return g


## A small square of colour `c`.
static func colour_chip(c: Color) -> ColorRect:
	var r := ColorRect.new()
	r.color = c
	r.custom_minimum_size = Vector2(18, 18)
	return r
