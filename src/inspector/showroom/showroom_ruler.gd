class_name ShowroomRuler
extends Node3D
## The size ruler under a lineup: a thin bar from x = 0 to the total width on y = 0 with ticks and metre numbers.
## Metre numbers are billboards of constant screen size. The item labels live on the screen (ShowroomLabels).

const BAR_H := 0.25
const BAR_D := 0.6
const MAX_MARKS := 120
const COL := Color(0.28, 0.86, 0.92)
## Metre numbers hang this many font pixels below the bar (Label3D.offset), so they never sit on the line or on the items above it.
const NUM_DROP := 26.0
## Screen pixels per font pixel of the numbers (measured on the render: the 0 m number sits about 25 px below the bar at NUM_DROP 26).
const NUM_SCALE := 0.95

var width := 0.0
var z := 0.0
var _mat: StandardMaterial3D


## Tick positions for a bar of `width_m`: [{"x": metres, "label": "" or "50 m", "major": bool}]. Ticks every 10 m with a
## number every 50 m; very long bars step 50 m / 100 m, then 100 m / 500 m so the count stays under MAX_MARKS.
static func marks(width_m: float) -> Array[Dictionary]:
	var tick := 10.0
	var every := 50.0
	if width_m / tick > MAX_MARKS * 0.5 and width_m > 600.0:
		tick = 50.0
		every = 100.0
	if width_m / tick > MAX_MARKS * 0.5:
		tick = 100.0
		every = 500.0
	var out: Array[Dictionary] = []
	var n := int(floorf(width_m / tick))
	for i in n + 1:
		var x := tick * i
		var major := is_equal_approx(fmod(x, every), 0.0) or is_equal_approx(fmod(x, every), every)
		out.append({"x": x, "label": "%d m" % int(roundf(x)) if major else "", "major": major})
	return out


## Builds the bar, ticks and numbers for a lineup `width_m` wide whose front edge is at `front_z`.
func build(width_m: float, front_z: float) -> void:
	width = maxf(width_m, 1.0)
	z = front_z
	_mat = StandardMaterial3D.new()
	_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_mat.albedo_color = COL
	_bar(0.0, width, BAR_H, BAR_D, 0.0)
	for m in marks(width):
		var x := m["x"] as float
		var major := m["major"] as bool
		_bar(x - 0.15, x + 0.15, 1.6 if major else 0.8, 0.3, BAR_H * 0.5)
		if (m["label"] as String) != "":
			var l := _label(m["label"] as String, Vector3(x, 0.0, z), 15, COL)
			l.offset = Vector2(0.0, -NUM_DROP)
			l.set_meta("x", x)


## Which of the numbers (screen centres `centres`, widths `widths` in pixels, `prio` higher = more important) stay: a number
## that would touch a more important one that is kept is dropped. Pure maths, so the thinning is testable.
static func keep(centres: PackedVector2Array, widths: PackedFloat32Array, prio: PackedInt32Array, h := 28.0, pad := 6.0) -> Array[bool]:
	var out: Array[bool] = []
	out.resize(centres.size())
	out.fill(false)
	var order: Array[int] = []
	for i in centres.size():
		order.append(i)
	order.sort_custom(func(a: int, b: int) -> bool:
		return prio[a] > prio[b] if prio[a] != prio[b] else a < b)
	var kept: Array[Rect2] = []
	for i in order:
		var r := Rect2(centres[i] - Vector2(widths[i], h) * 0.5, Vector2(widths[i], h)).grow(pad * 0.5)
		var free := true
		for k in kept:
			if r.intersects(k):
				free = false
				break
		if free:
			kept.append(r)
			out[i] = true
	return out


## Importance of a number at `x` metres: 0 m first, then the rounder the better.
static func priority(x: float) -> int:
	if x < 0.5:
		return 100000
	for step: int in [1000, 500, 100]:
		if is_equal_approx(fmod(x, float(step)), 0.0):
			return step
	return 50 if is_equal_approx(fmod(x, 50.0), 0.0) else 10


## Shows only the numbers that do not touch another one on the screen (camera `xf`, vertical fov, viewport `vp`) and returns
## their screen rects (pixels, a little generous) for the item labels to keep off.
func update_view(xf: Transform3D, vfov: float, vp: Vector2) -> Array[Rect2]:
	var ls: Array[Label3D] = []
	var cs := PackedVector2Array()
	var ws := PackedFloat32Array()
	var ps := PackedInt32Array()
	for c in get_children():
		var l := c as Label3D
		if l == null:
			continue
		l.visible = true
		var q := ShowroomLabelLayout.project(xf, vfov, vp, l.position)
		if q.z <= 0.01:
			l.visible = false
			continue
		ls.append(l)
		cs.append(Vector2(q.x, q.y + NUM_DROP * NUM_SCALE))
		ws.append(l.text.length() * 11.0 + 14.0)
		ps.append(priority(l.get_meta("x", 0.0) as float))
	var out: Array[Rect2] = []
	var k := keep(cs, ws, ps)
	for i in ls.size():
		ls[i].visible = k[i]
		if k[i]:
			var sz := Vector2(ws[i], 28.0)
			out.append(Rect2(cs[i] - sz * 0.5, sz))
	return out


## Screen rects (pixels) along the bar, a strip every `step` px, for the item labels to keep off. Empty when the bar is behind the camera.
func bar_rects(xf: Transform3D, vfov: float, vp: Vector2, step := 28.0) -> Array[Rect2]:
	var a := ShowroomLabelLayout.project(xf, vfov, vp, Vector3(0.0, 0.0, z))
	var b := ShowroomLabelLayout.project(xf, vfov, vp, Vector3(width, 0.0, z))
	var out: Array[Rect2] = []
	if a.z <= 0.01 or b.z <= 0.01:
		return out
	var pa := Vector2(a.x, a.y)
	var pb := Vector2(b.x, b.y)
	var n := maxi(1, int(ceilf(pa.distance_to(pb) / step)))
	for i in n + 1:
		var c := pa.lerp(pb, float(i) / n)
		out.append(Rect2(c - Vector2(step * 0.5 + 2.0, 8.0), Vector2(step + 4.0, 16.0)))
	return out


func _bar(x0: float, x1: float, h: float, d: float, y0: float) -> void:
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3(x1 - x0, h, d)
	mi.mesh = bm
	mi.material_override = _mat
	mi.position = Vector3((x0 + x1) * 0.5, y0 + h * 0.5, z)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)


func _label(text: String, pos: Vector3, size: int, col: Color) -> Label3D:
	var l := Label3D.new()
	l.text = text
	l.position = pos
	l.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	l.fixed_size = true
	l.pixel_size = 0.0011
	l.font_size = size * 2
	l.outline_size = 8
	l.modulate = col
	l.no_depth_test = true
	l.shaded = false
	l.double_sided = true
	add_child(l)
	return l
