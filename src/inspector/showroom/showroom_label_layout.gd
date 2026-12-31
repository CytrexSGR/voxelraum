class_name ShowroomLabelLayout
extends RefCounted
## Where the item labels of a lineup go on the screen (pure maths, no nodes). Every label has an anchor (the item's top on
## screen) and a size in pixels; the result is one rect per label, inside `area`, never overlapping another (staggered
## rows above the anchors, sideways or below only when the rows above are full). The page draws a leader line from each
## rect to its anchor.

const GAP := 18.0
const PAD := 4.0
const MAX_TIERS := 40


## Screen position (pixels) of world point `p` seen from the camera transform `xf` (vertical fov in radians, viewport `vp`).
## Own maths, so it is right in the same frame the camera was moved (Camera3D.unproject_position lags one frame).
## Returns Vector3(x, y, depth in metres); depth <= 0 means behind the camera.
static func project(xf: Transform3D, vfov: float, vp: Vector2, p: Vector3) -> Vector3:
	var l := xf.affine_inverse() * p
	var d := -l.z
	if d <= 0.01:
		return Vector3(0.0, 0.0, d)
	var t := tan(vfov * 0.5)
	var aspect := vp.x / maxf(vp.y, 1.0)
	return Vector3((l.x / d / (t * aspect) * 0.5 + 0.5) * vp.x, (0.5 - l.y / d / t * 0.5) * vp.y, d)


static func overlap(a: Rect2, b: Rect2, pad := PAD) -> bool:
	return a.grow(pad * 0.5).intersects(b.grow(pad * 0.5))


## Where the leader line of a label at `r` starts for an item anchored at `anchor` (the line runs to the anchor).
static func leader_from(r: Rect2, anchor: Vector2) -> Vector2:
	return Vector2(clampf(anchor.x, r.position.x, r.end.x), r.end.y if r.get_center().y < anchor.y else r.position.y)


## True when the segment a-b passes through rect `r` (Liang-Barsky clip).
static func segment_hits(a: Vector2, b: Vector2, r: Rect2) -> bool:
	var t0 := 0.0
	var t1 := 1.0
	var d := b - a
	var p := [-d.x, d.x, -d.y, d.y]
	var q := [a.x - r.position.x, r.end.x - a.x, a.y - r.position.y, r.end.y - a.y]
	for k in 4:
		var pk := p[k] as float
		var qk := q[k] as float
		if is_zero_approx(pk):
			if qk < 0.0:
				return false
		else:
			var t := qk / pk
			if pk < 0.0:
				t0 = maxf(t0, t)
			else:
				t1 = minf(t1, t)
			if t0 > t1:
				return false
	return true


## Rects in the order of `anchors`. Labels are placed from left to right, so a row stays in the order of the items.
## `obstacles` (optional, one screen rect per anchor: the item itself, the label's own one included) and `blocked` (screen
## rects no label may cover, e.g. the ruler numbers) are kept free while there is room; leader lines avoid other labels
## first, then the rest is relaxed step by step (leaders, then `bar`, then items, then blocked) so a rect is always found.
## `bar` (optional) are rects labels keep off but leader lines may cross (the ruler bar); a leader never crosses `blocked`.
static func place(anchors: PackedVector2Array, sizes: PackedVector2Array, area: Rect2, obstacles: Array[Rect2] = [], blocked: Array[Rect2] = [], bar: Array[Rect2] = []) -> Array[Rect2]:
	var out: Array[Rect2] = []
	out.resize(anchors.size())
	var order: Array[int] = []
	for i in anchors.size():
		order.append(i)
	order.sort_custom(func(a: int, b: int) -> bool:
		return anchors[a].x < anchors[b].x if anchors[a].x != anchors[b].x else a < b)
	var placed: Array[Rect2] = []
	var leaders: Array[PackedVector2Array] = []
	var none: Array[Rect2] = []
	var with_bar: Array[Rect2] = blocked + bar
	for i in order:
		var r := _best(anchors[i], sizes[i], area, placed, leaders, obstacles, with_bar, blocked, true)
		if r.size == Vector2.ZERO:
			r = _best(anchors[i], sizes[i], area, placed, leaders, obstacles, with_bar, blocked, false)
		if r.size == Vector2.ZERO:
			r = _best(anchors[i], sizes[i], area, placed, leaders, obstacles, blocked, blocked, false)
		if r.size == Vector2.ZERO:
			r = _best(anchors[i], sizes[i], area, placed, leaders, none, blocked, blocked, false)
		if r.size == Vector2.ZERO:
			r = _best(anchors[i], sizes[i], area, placed, leaders, none, none, none, false)
		out[i] = r
		placed.append(r)
		leaders.append(PackedVector2Array([leader_from(r, anchors[i]), anchors[i]]))
	return out


## The best free rect, or an empty Rect2 when `obstacles`/`blocked` were given and every candidate hits one (the caller relaxes).
## With no constraints left it returns the first rect in the area even when it overlaps (the dense-row last resort).
static func _best(anchor: Vector2, size: Vector2, area: Rect2, placed: Array[Rect2], leaders: Array[PackedVector2Array], obstacles: Array[Rect2], blocked: Array[Rect2], cross: Array[Rect2], use_leaders: bool) -> Rect2:
	var cands: Array[Dictionary] = []
	var step := size.y + PAD
	for k in MAX_TIERS:
		for side: float in [0.0, -1.0, 1.0, -2.0, 2.0]:
			var dx := side * (size.x * 0.55)
			# above the anchor, tier k; the same tiers below cost a little more
			cands.append({"cost": k * step + absf(dx) * 0.3, "dx": dx, "dy": -(GAP + k * step) - size.y})
			cands.append({"cost": k * step + absf(dx) * 0.3 + step * 0.7, "dx": dx, "dy": GAP + k * step})
	cands.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return (a["cost"] as float) < (b["cost"] as float))
	var fallback := Rect2()
	var have_fallback := false
	var constrained := not obstacles.is_empty() or not blocked.is_empty() or use_leaders
	for c in cands:
		var r := Rect2(Vector2(anchor.x - size.x * 0.5 + (c["dx"] as float), anchor.y + (c["dy"] as float)), size)
		r = _clamp_x(r, area)
		if r.position.y < area.position.y or r.end.y > area.end.y:
			continue
		if not have_fallback:
			fallback = r
			have_fallback = true
		var free := true
		for p in placed:
			if overlap(r, p):
				free = false
				break
		if free:
			for o in obstacles:
				if r.intersects(o):
					free = false
					break
		if free:
			for o in blocked:
				if r.intersects(o):
					free = false
					break
		if free and use_leaders:
			var mine := PackedVector2Array([leader_from(r, anchor), anchor])
			for o in cross:
				if segment_hits(mine[0], mine[1], o):
					free = false
					break
			for p in placed:
				if segment_hits(mine[0], mine[1], p):
					free = false
					break
			if free:
				for l in leaders:
					if segment_hits(l[0], l[1], r):
						free = false
						break
		if free:
			return r
	if constrained:
		return Rect2()
	if have_fallback:
		return fallback
	return Rect2(Vector2(clampf(anchor.x - size.x * 0.5, area.position.x, maxf(area.position.x, area.end.x - size.x)),
			clampf(anchor.y - size.y - GAP, area.position.y, maxf(area.position.y, area.end.y - size.y))), size)


static func _clamp_x(r: Rect2, area: Rect2) -> Rect2:
	var x := clampf(r.position.x, area.position.x, maxf(area.position.x, area.end.x - r.size.x))
	return Rect2(Vector2(x, r.position.y), r.size)
