class_name InspectorOverlay
extends Control
## Screen-space overlay of the inspector: name and hull labels over the bodies (Labels toggle) and four corner brackets
## around the selection. Points behind the camera are skipped.

const LABEL_RANGE_M := 6000.0
const MAX_LABELS := 60

var ctx: InspectorContext
var labels_on := true
var covered := Callable()   ## () -> Array[Rect2], the panels over the overlay: no label there

var _pool: Array[Label] = []
var _sel_rect := Rect2()
var _sel_ok := false
var _acc := 0.0


func _ready() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	process_mode = Node.PROCESS_MODE_ALWAYS


func _process(delta: float) -> void:
	_acc += delta
	if _acc < 0.033:
		return
	_acc = 0.0
	_update_labels()
	_update_selection()
	queue_redraw()


## Number of labels currently shown (tests).
func visible_labels() -> int:
	var n := 0
	for l in _pool:
		if l.visible:
			n += 1
	return n


func _cam() -> Camera3D:
	return ctx.cam if ctx != null and ctx.cam != null and is_instance_valid(ctx.cam) else null


func _update_labels() -> void:
	var cam := _cam()
	var shown := 0
	if labels_on and cam != null:
		var cands: Array[Dictionary] = []
		var cp := cam.global_position
		for b in ctx.bodies():
			if b.grid == null:
				continue
			var p := b.com_world()
			var d := cp.distance_to(p)
			if d > LABEL_RANGE_M or cam.is_position_behind(p):
				continue
			cands.append({"b": b, "p": p, "d": d})
		var sel := ctx.selection
		cands.sort_custom(func(a: Dictionary, c: Dictionary) -> bool:
			if (a["b"] == sel) != (c["b"] == sel):
				return a["b"] == sel
			return (a["d"] as float) < (c["d"] as float))
		var vp := get_viewport_rect().size
		for c in cands:
			if shown >= MAX_LABELS:
				break
			var sp := cam.unproject_position(c["p"] as Vector3)
			if sp.x < -50.0 or sp.y < -20.0 or sp.x > vp.x + 50.0 or sp.y > vp.y + 20.0:
				continue
			var l := _label(shown)
			l.text = _text_of(c["b"] as VoxelBody)
			l.reset_size()
			l.position = sp + Vector2(-l.size.x * 0.5, -34.0)
			l.visible = true
			l.modulate = Color(1, 1, 1, 1) if c["b"] == ctx.selection else Color(1, 1, 1, 0.82)
			shown += 1
	for i in range(shown, _pool.size()):
		_pool[i].visible = false
	var rects: Array[Rect2] = []
	for i in shown:
		rects.append(Rect2(_pool[i].position, _pool[i].size))
	var panels: Array[Rect2] = []
	if covered.is_valid():
		panels = covered.call()
	var keep := clear_labels(rects, panels)
	for i in shown:
		_pool[i].visible = keep[i]


## Which of the labels at `rects`, the most important first, stay: none under a panel or on one already kept.
static func clear_labels(rects: Array[Rect2], panels: Array[Rect2]) -> Array[bool]:
	var taken := panels.duplicate()
	var out: Array[bool] = []
	for r in rects:
		var free := not taken.any(func(t: Rect2) -> bool: return t.intersects(r))
		if free:
			taken.append(r)
		out.append(free)
	return out


func _text_of(b: VoxelBody) -> String:
	var t := InspectorInfo.name_of(b)
	if b is Ship:
		t += "  %d %%" % roundi((b as Ship).hull_fraction() * 100.0)
	elif b is NpcStation:
		t += "  %d %%" % roundi((b as NpcStation).hp_pool * 100.0)
	return t


func _label(i: int) -> Label:
	while _pool.size() <= i:
		var l := Label.new()
		l.add_theme_font_size_override("font_size", 15)
		l.add_theme_color_override("font_color", InspectorUi.TEXT)
		l.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
		l.add_theme_constant_override("outline_size", 5)
		l.mouse_filter = Control.MOUSE_FILTER_IGNORE
		l.visible = false
		add_child(l)
		_pool.append(l)
	return _pool[i]


func _update_selection() -> void:
	_sel_ok = false
	var cam := _cam()
	var b := ctx.selection if ctx != null else null
	if cam == null or b == null or not is_instance_valid(b) or b.grid == null:
		return
	var g := b.grid
	var lo := b.origin_offset
	var hi := b.origin_offset + Vector3(g.sx, g.sy, g.sz) * b.voxel_size
	var mn := Vector2(INF, INF)
	var mx := Vector2(-INF, -INF)
	var any := false
	for ix in 2:
		for iy in 2:
			for iz in 2:
				var local := Vector3(hi.x if ix == 1 else lo.x, hi.y if iy == 1 else lo.y, hi.z if iz == 1 else lo.z)
				var w := b.to_global(local)
				if cam.is_position_behind(w):
					continue
				var s := cam.unproject_position(w)
				mn = mn.min(s)
				mx = mx.max(s)
				any = true
	if not any:
		return
	_sel_rect = Rect2(mn - Vector2(6, 6), (mx - mn) + Vector2(12, 12))
	_sel_ok = true


func _draw() -> void:
	if not _sel_ok:
		return
	var r := _sel_rect
	var arm := clampf(minf(r.size.x, r.size.y) * 0.25, 10.0, 40.0)
	var c := InspectorUi.ACCENT
	var w := 2.0
	var tl := r.position
	var tr := Vector2(r.end.x, r.position.y)
	var bl := Vector2(r.position.x, r.end.y)
	var br := r.end
	for corner: Array in [[tl, Vector2(1, 0), Vector2(0, 1)], [tr, Vector2(-1, 0), Vector2(0, 1)],
			[bl, Vector2(1, 0), Vector2(0, -1)], [br, Vector2(-1, 0), Vector2(0, -1)]]:
		var p := corner[0] as Vector2
		draw_line(p, p + (corner[1] as Vector2) * arm, c, w)
		draw_line(p, p + (corner[2] as Vector2) * arm, c, w)
