class_name MapMath
extends RefCounted
## Pure helpers of the system map and the HUD minimap (docs/plan-map.md). Static, no scene: every function is unit-tested in
## tests/test_map.gd. Top-down view, north = world -Z, so "up on the screen" is "forward" for a ship that has not turned.

## Icon kinds (`draw_icon`, `SystemScan` items). Order = pick priority (lower wins a tie within 2 px).
enum { K_SHIP, K_STATION, K_GATE, K_WRECK, K_LOOT, K_FIELD, K_MISSION, K_NAV, K_NEXT, K_PLAYER }

enum Stance { OWN, FRIENDLY, NEUTRAL, HOSTILE }

## Radar ranges in metres, cycled with the period key.
const RANGES_M: Array[float] = [1000.0, 3000.0, 10000.0]
## Items beyond the range are pinned to the rim at this fraction of the radius.
const RIM_FRAC := 0.94
## Longest height stem in px.
const STEM_MAX := 18.0
const FIELD_LINK_M := 600.0
const TIE_PX := 2.0

const COL_OWN := Color(0.45, 0.7, 1.0)
const COL_NEUTRAL := Color(0.7, 0.72, 0.76)
const COL_NAV := Color(0.4, 1.0, 1.0)
const COL_MISSION := Color(1.0, 0.78, 0.25)
const COL_LOOT := Color(1.0, 0.82, 0.3)
const COL_WRECK := Color(0.8, 0.65, 0.45)
const COL_FIELD := Color(0.62, 0.58, 0.5, 0.22)


# --- projection -------------------------------------------------------------------------------

## World position on the map plane: x right, y = world z (so -Z, the way a fresh ship looks, is up on the screen).
static func plane(p: Vector3) -> Vector2:
	return Vector2(p.x, p.z)


## `p` in the ship's frame: forward is -Z, up is +Y, right is +X.
static func radar_local(ship_basis: Basis, ship_pos: Vector3, p: Vector3) -> Vector3:
	return ship_basis.orthonormalized().inverse() * (p - ship_pos)


## Radar position of a ship-frame point. `p` is the PLANAR point in px from the centre (forward = up) and is what gets drawn,
## `inside` says the point is within the range in 3D (`in_range`), `rim` is the planar direction pinned to `RIM_FRAC` of the radius
## (a zero planar offset, e.g. straight above, gives straight up), `stem` is the height in px (negative = above the plane, drawn
## upward), clamped to `STEM_MAX`.
static func to_radar(local: Vector3, range_m: float, radius_px: float) -> Dictionary:
	var k := radius_px / maxf(range_m, 1.0)
	var p := Vector2(local.x, local.z) * k
	var rim_r := radius_px * RIM_FRAC
	var rim := Vector2.UP * rim_r if p.length() < 0.0001 else p.normalized() * rim_r
	return {"p": p, "inside": in_range(local, range_m), "rim": rim,
			"stem": clampf(-local.y * k, -STEM_MAX, STEM_MAX)}


## True when the ship-frame point lies within `range_m` in 3D. The planar distance is never larger, so an item that is in
## range also draws inside the disc; one far above or below the plane is out of range although its planar offset is small.
static func in_range(local: Vector3, range_m: float) -> bool:
	return local.length_squared() <= range_m * range_m


## Radius in px of the circle that holds the whole glyph `draw_icon` draws for `kind` at size `s` (strokes included). `next` adds
## the route ring of a gate, `mission` the brackets.
static func icon_extent(kind: int, s: float, next := false, mission := false) -> float:
	var e := s
	match kind:
		K_STATION:
			e = (s + 1.0) * 1.4143
		K_GATE:
			e = s + 2.0
		K_SHIP:
			e = s * 1.4 + 1.0
		K_WRECK:
			e = s * 1.4143 + 1.0
		K_LOOT:
			e = s * 0.8
		K_FIELD:
			e = s
		K_MISSION:
			e = s * 1.6 * 1.4143 + 1.0
		K_NAV:
			e = s * 1.3 + 1.0
		K_NEXT:
			e = s + 3.5 + 0.75
		K_PLAYER:
			e = s * 1.5 + 1.0
	if next:
		e = maxf(e, s + 3.5 + 0.75)
	if mission:
		e = maxf(e, 1.6 * 3.5 * 1.4143 + 1.0)
	return e


## `p` moved toward the centre until a glyph of extent `ext` around it lies wholly inside the disc of `radius_px` (the glyph
## would otherwise leak out of the rim: a gate's stem alone is up to 18 px). A point that fits is returned unchanged.
static func fit_glyph(p: Vector2, ext: float, radius_px: float) -> Vector2:
	var lim := maxf(radius_px - ext, 0.0)
	var l := p.length()
	return p if l <= lim else p * (lim / l)


## The polygon of a rim marker (a triangle pointing outward) around the rim point `rim` (px from the centre), `big` for the
## nav target and the next gate. Its tip stays inside the disc of `RIM_FRAC` plus a few px.
static func rim_marker(rim: Vector2, big: bool) -> PackedVector2Array:
	var d := rim.normalized() if rim.length() > 0.001 else Vector2.UP
	var perp := Vector2(-d.y, d.x)
	var tip := 5.0 if big else 3.5
	var back := 5.0 if big else 3.0
	var half := 6.5 if big else 4.0
	return PackedVector2Array([rim + d * tip, rim - d * back + perp * half, rim - d * back - perp * half])


## The rectangle (px from the centre) of a tiny label of `text_size` for the rim point `rim`: just inside the disc, then nudged
## toward the centre until all four corners lie within `radius_px`.
static func rim_label_rect(rim: Vector2, text_size: Vector2, radius_px: float) -> Rect2:
	var d := rim.normalized() if rim.length() > 0.001 else Vector2.UP
	var centre := rim - d * (maxf(text_size.x * absf(d.x), text_size.y * absf(d.y)) * 0.5 + 9.0)
	var r := Rect2(centre - text_size * 0.5, text_size)
	for _i in 24:
		var worst := maxf(maxf(r.position.length(), r.end.length()), maxf(Vector2(r.position.x, r.end.y).length(), Vector2(r.end.x, r.position.y).length()))
		if worst <= radius_px - 2.0:
			break
		r.position -= r.get_center().normalized() * 2.0
	return r


## `s` cut to `n` characters (a name of a gate or a target on a rim label).
static func short_name(s: String, n := 8) -> String:
	return s if s.length() <= n else s.substr(0, n)


## Which of the radar's candidates get drawn when there are more than `cap`: the lowest `prio` first (0 = keep: hostile ships, the
## route gate, the target, missions), then the nearest, `dist` in px (any unit) per candidate. Returns candidate indices, at
## most `cap`, order not significant. Packed integer keys and the native sort: no lambda.
static func select_drawn(dist: PackedFloat64Array, prio: PackedByteArray, cap: int) -> PackedInt32Array:
	var n := dist.size()
	var out := PackedInt32Array()
	if n <= cap:
		out.resize(n)
		for i in n:
			out[i] = i
		return out
	var keys := PackedInt64Array()
	keys.resize(n)
	for i in n:
		keys[i] = (mini(prio[i], 3) * 4194304 + mini(int(dist[i] * 16.0), 4194303)) * 4096 + mini(i, 4095)
	keys.sort()
	out.resize(cap)
	for j in cap:
		out[j] = int(keys[j] % 4096)
	return out


static func next_range(i: int) -> int:
	return (i + 1) % RANGES_M.size()


static func range_label(m: float) -> String:
	if m >= 1000.0:
		return "%d km" % roundi(m / 1000.0)
	return "%d m" % roundi(m)


# --- stance -----------------------------------------------------------------------------------

## Own wins, then hostile, then friendly or allied standing; anything else is neutral.
static func stance(is_own: bool, is_hostile: bool, standing: int) -> int:
	if is_own:
		return Stance.OWN
	if is_hostile:
		return Stance.HOSTILE
	if standing == GameState.Standing.FRIENDLY or standing == GameState.Standing.ALLIED:
		return Stance.FRIENDLY
	return Stance.NEUTRAL


static func stance_colour(s: int) -> Color:
	match s:
		Stance.OWN:
			return COL_OWN
		Stance.FRIENDLY:
			return Hud.COL_ALLY
		Stance.HOSTILE:
			return Hud.COL_ENEMY
	return COL_NEUTRAL


static func stance_name(s: int) -> String:
	return ["Own", "Friendly", "Neutral", "Hostile"][clampi(s, 0, 3)] as String


# --- fields -----------------------------------------------------------------------------------

## Greedy single linkage: points closer than `link_m` to any member share a field. Each entry is {centre, radius (max distance
## from the centre + 40 m), n, first (the index of its first point)}, the biggest field first.
static func cluster(points: Array[Vector3], link_m := FIELD_LINK_M) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var n := points.size()
	var done := PackedByteArray()
	done.resize(n)
	for i in n:
		if done[i] == 1:
			continue
		var members: Array[int] = [i]
		done[i] = 1
		var k := 0
		while k < members.size():
			var a := points[members[k]]
			k += 1
			for j in n:
				if done[j] == 0 and a.distance_to(points[j]) <= link_m:
					done[j] = 1
					members.append(j)
		var c := Vector3.ZERO
		for idx in members:
			c += points[idx]
		c /= float(members.size())
		var r := 0.0
		for idx in members:
			r = maxf(r, c.distance_to(points[idx]))
		out.append({"centre": c, "radius": r + 40.0, "n": members.size(), "first": i})
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return (a["n"] as int) > (b["n"] as int))
	return out


# --- picking ----------------------------------------------------------------------------------

## Lower = wins a tie.
static func _prio(kind: int) -> int:
	match kind:
		K_SHIP:
			return 0
		K_STATION:
			return 1
		K_GATE:
			return 2
		K_WRECK:
			return 3
		K_LOOT:
			return 4
	return 5


## Index of the item nearest to `screen_pos` within `radius_px`, -1 for none. Items are SystemScan dictionaries ({kind, pos,
## radius}). A tie within `TIE_PX` goes to ship > station > gate > wreck > loot. A field is hit only when nothing else was,
## and by its scaled radius instead of the pick radius. `v` is a GalaxyMap view (px per metre).
static func pick(items: Array[Dictionary], v: Dictionary, screen_pos: Vector2, radius_px: float) -> int:
	var best := -1
	var best_d := 0.0
	for i in items.size():
		var it := items[i]
		var kind := it["kind"] as int
		if kind == K_FIELD:
			continue
		var d := GalaxyMap.to_screen(plane(it["pos"] as Vector3), v).distance_to(screen_pos)
		if d > radius_px:
			continue
		if best < 0 or d < best_d - TIE_PX or (absf(d - best_d) <= TIE_PX and _prio(kind) < _prio(items[best]["kind"] as int)):
			best = i
			best_d = d
	if best >= 0:
		return best
	var sc := v["scale"] as float
	var best_f := INF
	for i in items.size():
		var it := items[i]
		if (it["kind"] as int) != K_FIELD:
			continue
		var d := GalaxyMap.to_screen(plane(it["pos"] as Vector3), v).distance_to(screen_pos)
		if d <= maxf((it.get("radius", 0.0) as float) * sc, radius_px) and d < best_f:
			best_f = d
			best = i
	return best


# --- missions ---------------------------------------------------------------------------------

## Targets of the active missions inside the current system: {kind "station" | "gate" | "scan", id, label}. "station" is a station
## id (haul, deliver, escort, resupply, supply), "gate" a gate id (repair_gate on a link of this system), "scan" has no id (every
## unscanned wreck counts). The label is the mission log line.
static func mission_marks(st: GameState, gates: Array[Gate]) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if st == null:
		return out
	for m in st.missions:
		if (m.get("system", -1) as int) != st.current_system:
			continue
		var kind := m.get("kind", "") as String
		var label := MissionLog.line(m, st.galaxy)
		match kind:
			"haul", "deliver", "escort", "resupply", "supply":
				var sid := m.get("station", "") as String
				if sid != "":
					out.append({"kind": "station", "id": sid, "label": label})
			"repair_gate":
				var link := m.get("link", -1) as int
				for g in gates:
					if is_instance_valid(g) and g.link_id == link:
						out.append({"kind": "gate", "id": g.gate_id, "label": label})
			"scan":
				out.append({"kind": "scan", "id": "", "label": label})
	return out


# --- drawing ----------------------------------------------------------------------------------

## One icon on `ci` (called from its _draw), centred at `p`, size `s` px (a field: its radius). `heading` is the screen
## direction of a ship (zero = pointing up). Same shapes on the map and the radar.
static func draw_icon(ci: CanvasItem, kind: int, p: Vector2, col: Color, s: float, heading := Vector2.ZERO) -> void:
	match kind:
		K_STATION:
			ci.draw_rect(Rect2(p - Vector2(s + 1.0, s + 1.0), Vector2(s * 2.0 + 2.0, s * 2.0 + 2.0)), Color(0, 0, 0, 0.8))
			ci.draw_rect(Rect2(p - Vector2(s, s), Vector2(s * 2.0, s * 2.0)), col)
		K_GATE:
			ci.draw_arc(p, s, 0.0, TAU, 20, Color(0, 0, 0, 0.7), 4.0, true)
			ci.draw_arc(p, s, 0.0, TAU, 20, col, 2.0, true)
		K_SHIP:
			var h := heading.normalized() if heading.length() > 0.001 else Vector2.UP
			var perp := Vector2(-h.y, h.x)
			var tri := PackedVector2Array([p + h * s * 1.4, p - h * s * 0.9 + perp * s * 0.9, p - h * s * 0.9 - perp * s * 0.9])
			ci.draw_colored_polygon(tri, col)
			ci.draw_polyline(PackedVector2Array([tri[0], tri[1], tri[2], tri[0]]), Color(0, 0, 0, 0.6), 1.0)
		K_WRECK:
			ci.draw_line(p + Vector2(-s, -s), p + Vector2(s, s), col, 2.0)
			ci.draw_line(p + Vector2(-s, s), p + Vector2(s, -s), col, 2.0)
		K_LOOT:
			var r := s * 0.8
			ci.draw_colored_polygon(PackedVector2Array([p + Vector2(0, -r), p + Vector2(r, 0), p + Vector2(0, r), p + Vector2(-r, 0)]), col)
		K_FIELD:
			ci.draw_circle(p, s, col)
		K_MISSION:
			var q := s * 1.6
			var l := q * 0.55
			for sx: float in [-1.0, 1.0]:
				for sy: float in [-1.0, 1.0]:
					var c := p + Vector2(sx * q, sy * q)
					ci.draw_line(c, c - Vector2(sx * l, 0), col, 2.0)
					ci.draw_line(c, c - Vector2(0, sy * l), col, 2.0)
		K_NAV:
			var r2 := s * 1.3
			ci.draw_polyline(PackedVector2Array([p + Vector2(0, -r2), p + Vector2(r2, 0), p + Vector2(0, r2), p + Vector2(-r2, 0), p + Vector2(0, -r2)]), col, 2.0, true)
		K_NEXT:
			ci.draw_arc(p, s, 0.0, TAU, 20, col, 2.0, true)
			ci.draw_arc(p, s + 3.5, 0.0, TAU, 24, col, 1.5, true)
		K_PLAYER:
			var h2 := heading.normalized() if heading.length() > 0.001 else Vector2.UP
			var perp2 := Vector2(-h2.y, h2.x)
			var tip := p + h2 * s * 1.5
			var wing_l := p - h2 * s + perp2 * s * 1.0
			var wing_r := p - h2 * s - perp2 * s * 1.0
			var notch := p - h2 * s * 0.35
			ci.draw_colored_polygon(PackedVector2Array([tip, wing_r, notch, wing_l]), col)
			ci.draw_polyline(PackedVector2Array([tip, wing_r, notch, wing_l, tip]), Color(0, 0, 0, 0.7), 1.0)
