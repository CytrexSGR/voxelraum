class_name ShowroomLabels
extends CanvasLayer
## The item labels of a showroom lineup, drawn on the screen (not in the world): a fixed readable size at any distance,
## staggered by ShowroomLabelLayout so none covers another, each with a leader line to its item. A click on a label asks
## the page to zoom to that item. Lives below the inspector panels (layer 20 < 30), never takes clicks except on a label.

signal item_clicked(index: int)

const FONT := 14
const LINE_COL := Color(0.28, 0.86, 0.92, 0.7)

var _root: Control
var _lines: Control
var _boxes: Array[PanelContainer] = []
var _anchors_world: Array[Vector3] = []
var _boxes_world: Array[AABB] = []
var _sig := ""
## Screen rects of the labels from the last update (tests): index -> Rect2, empty Rect2 when hidden.
var rects: Array[Rect2] = []
var _leaders: Array[PackedVector2Array] = []


func _init() -> void:
	layer = 20
	name = "ShowroomLabels"
	_root = Control.new()
	_root.set_anchors_preset(Control.PRESET_FULL_RECT)
	_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_root)
	_lines = Control.new()
	_lines.set_anchors_preset(Control.PRESET_FULL_RECT)
	_lines.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_lines.draw.connect(_draw_lines)
	_root.add_child(_lines)


func count() -> int:
	return _boxes.size()


func text_of(i: int) -> String:
	return (_boxes[i].get_child(0) as Label).text


func texts() -> Array[String]:
	var out: Array[String] = []
	for i in _boxes.size():
		out.append(text_of(i))
	return out


func box(i: int) -> PanelContainer:
	return _boxes[i]


## Adds a label for an item whose top is at `top` (world).
func add_item(text: String, top: Vector3, box_world := AABB()) -> int:
	var pc := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.03, 0.05, 0.08, 0.72)
	sb.border_color = LINE_COL
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(3)
	sb.content_margin_left = 6.0
	sb.content_margin_right = 6.0
	sb.content_margin_top = 2.0
	sb.content_margin_bottom = 2.0
	pc.add_theme_stylebox_override("panel", sb)
	pc.mouse_filter = Control.MOUSE_FILTER_STOP
	pc.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	var idx := _boxes.size()
	pc.gui_input.connect(func(ev: InputEvent) -> void:
		var mb := ev as InputEventMouseButton
		if mb != null and mb.button_index == MOUSE_BUTTON_LEFT and mb.pressed:
			item_clicked.emit(idx))
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", FONT)
	l.add_theme_color_override("font_color", Color(0.95, 0.97, 1.0))
	l.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
	l.add_theme_constant_override("outline_size", 3)
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	pc.add_child(l)
	_root.add_child(pc)
	_boxes.append(pc)
	_anchors_world.append(top)
	_boxes_world.append(box_world)
	rects.append(Rect2())
	_leaders.append(PackedVector2Array())
	_sig = ""
	return idx


func clear() -> void:
	for b in _boxes:
		b.queue_free()
	_boxes.clear()
	_anchors_world.clear()
	_boxes_world.clear()
	rects.clear()
	_leaders.clear()
	_sig = ""
	_lines.queue_redraw()


## Lays the labels out for the camera as it is now, inside `area` (screen pixels). Cheap when nothing moved.
## `blocked` are screen rects no label may cover (the ruler numbers), `bar` the ruler bar, which labels keep off but leaders may cross.
func update_view(cam: Camera3D, area: Rect2, blocked: Array[Rect2] = [], force := false, bar: Array[Rect2] = []) -> void:
	if _boxes.is_empty() or cam == null or not cam.is_inside_tree():
		return
	var vps := cam.get_viewport().get_visible_rect().size
	var sig := "%s|%s|%s|%s|%s" % [str(cam.global_transform), str(area), str(vps), str(blocked), str(bar)]
	if sig == _sig and not force:
		return
	_sig = sig
	var vp := Rect2(Vector2.ZERO, vps)
	var vfov := deg_to_rad(cam.fov)
	var idx: Array[int] = []
	var anchors := PackedVector2Array()
	var sizes := PackedVector2Array()
	var obstacles: Array[Rect2] = []
	for i in _boxes.size():
		var w := _anchors_world[i]
		var pr := ShowroomLabelLayout.project(cam.global_transform, vfov, vps, w)
		var p := Vector2(pr.x, pr.y)
		if pr.z <= 0.01 or not vp.has_point(p):
			_boxes[i].visible = false
			rects[i] = Rect2()
			_leaders[i] = PackedVector2Array()
			continue
		_boxes[i].visible = true
		idx.append(i)
		anchors.append(p)
		sizes.append(_boxes[i].get_combined_minimum_size())
		obstacles.append(_screen_box(_boxes_world[i], cam.global_transform, vfov, vps, p))
	var placed := ShowroomLabelLayout.place(anchors, sizes, area, obstacles, blocked, bar)
	for k in idx.size():
		var i := idx[k]
		var r := placed[k]
		_boxes[i].position = r.position
		_boxes[i].size = r.size
		rects[i] = r
		_leaders[i] = PackedVector2Array([ShowroomLabelLayout.leader_from(r, anchors[k]), anchors[k]])
	_lines.queue_redraw()


static func _screen_box(b: AABB, xf: Transform3D, vfov: float, vp: Vector2, fallback: Vector2) -> Rect2:
	if b.size == Vector3.ZERO:
		return Rect2(fallback, Vector2.ZERO)
	var lo := Vector2(1.0e9, 1.0e9)
	var hi := Vector2(-1.0e9, -1.0e9)
	for k in 8:
		var q := ShowroomLabelLayout.project(xf, vfov, vp, b.get_endpoint(k))
		if q.z <= 0.01:
			return Rect2(fallback, Vector2.ZERO)
		lo = lo.min(Vector2(q.x, q.y))
		hi = hi.max(Vector2(q.x, q.y))
	return Rect2(lo, hi - lo)


func _draw_lines() -> void:
	for i in _boxes.size():
		if _boxes[i].visible and _leaders[i].size() == 2:
			_lines.draw_line(_leaders[i][0], _leaders[i][1], LINE_COL, 1.5, true)
			_lines.draw_circle(_leaders[i][1], 3.0, LINE_COL)
