class_name ShipGen
extends RefCounted
## Procedural hulls for every class x faction (docs/plan-world-1.md, P7): the class `hull_grammar` gives the
## silhouette (dart, wedge, brick, spine, slab, hauler, drill, crane), the faction a style (smooth tapers and
## blue stripes, yellow lattice, rusty asymmetric lumps, dark neon, black-red spikes). Pure, deterministic per
## (class, faction, seed). `make` returns the bare hull (HULL, ARMOR, ACCENT, GLASS, LIGHT, hollow, nose at
## z = 0); `ShipFitter.fit` adds the function.

const PADZ := 14

const STYLES := {
	"shipwrights": {"chamfer": 1, "slim": 1.0, "stripe": true},
	"cranefolk": {"chamfer": 0, "slim": 1.0, "cages": true},
	"salvagers": {"chamfer": 0, "slim": 1.0, "lumps": true},
	"lumen": {"chamfer": 1, "slim": 0.8, "fins": true},
	"pirates": {"chamfer": 0, "slim": 1.0, "spikes": true},
}


## A voxel canvas with a 1-cell border: `a` holds block ids (0 = air), `keep` marks cells the hollowing leaves
## solid (engine bays).
class Canvas extends RefCounted:
	var w: int
	var h: int
	var l: int
	var cx: int
	var cy: int
	var a := PackedByteArray()
	var keep := PackedByteArray()
	var bx0: int
	var bx1 := -1
	var by0: int
	var by1 := -1
	var bz0: int
	var bz1 := -1

	func _init(w_: int, h_: int, l_: int) -> void:
		w = w_
		h = h_
		l = l_
		cx = w_ / 2
		cy = h_ / 2
		a.resize(w * h * l)
		keep.resize(w * h * l)
		bx0 = w
		by0 = h
		bz0 = l

	func idx(x: int, y: int, z: int) -> int:
		return (z * h + y) * w + x

	func ok(x: int, y: int, z: int) -> bool:
		return x >= 1 and y >= 1 and z >= 1 and x < w - 1 and y < h - 1 and z < l - 1

	func get_c(x: int, y: int, z: int) -> int:
		if not ok(x, y, z):
			return 0
		return a[idx(x, y, z)]

	func put(x: int, y: int, z: int, id: int, k: bool = false) -> void:
		if not ok(x, y, z):
			return
		var i := idx(x, y, z)
		a[i] = id
		if k:
			keep[i] = 1
		if id != 0:
			bx0 = mini(bx0, x)
			bx1 = maxi(bx1, x)
			by0 = mini(by0, y)
			by1 = maxi(by1, y)
			bz0 = mini(bz0, z)
			bz1 = maxi(bz1, z)

	## Mirrored pair at +-dx from the centre column.
	func put_m(dx: int, y: int, z: int, id: int, k: bool = false) -> void:
		put(cx + dx, y, z, id, k)
		if dx != 0:
			put(cx - dx, y, z, id, k)

	func box(xa: int, ya: int, za: int, xb: int, yb: int, zb: int, id: int, k: bool = false) -> void:
		for z in range(za, zb + 1):
			for y in range(ya, yb + 1):
				for x in range(xa, xb + 1):
					put(x, y, z, id, k)

	## Box at offsets dxa..dxb (>= 0) from the centre on both sides.
	func mbox(dxa: int, dxb: int, ya: int, yb: int, za: int, zb: int, id: int, k: bool = false) -> void:
		for z in range(za, zb + 1):
			for y in range(ya, yb + 1):
				for dx in range(dxa, dxb + 1):
					put_m(dx, y, z, id, k)

	## Open frame: the 12 edges of the box plus an X brace on every `step` cells along z.
	func frame(xa: int, ya: int, za: int, xb: int, yb: int, zb: int, id: int, step: int = 3) -> void:
		for z in range(za, zb + 1):
			var brace := (z - za) % step == 0 or z == zb
			for y in range(ya, yb + 1):
				for x in range(xa, xb + 1):
					var ex := int(x == xa or x == xb)
					var ey := int(y == ya or y == yb)
					if ex + ey >= 2:
						put(x, y, z, id)
					elif brace and (ex + ey >= 1):
						put(x, y, z, id)

	## Lofted hull: `keys` = flat [t, half_width, y_bottom, y_top, ...] (y relative to the centre row), linear
	## in z0..z1; `xoff` > 0 draws a mirrored pair centred at +-xoff; `chamfer` insets the top and bottom rows.
	func loft(z0: int, z1: int, keys: PackedFloat32Array, xoff: int, chamfer: int, id: int, k: bool = false) -> void:
		var n := keys.size() / 4
		for z in range(z0, z1 + 1):
			var t := 0.0 if z1 == z0 else float(z - z0) / float(z1 - z0)
			var s := 0
			while s < n - 2 and t > keys[(s + 1) * 4]:
				s += 1
			var ta := keys[s * 4]
			var tb := keys[(s + 1) * 4]
			var f := 0.0 if tb <= ta else clampf((t - ta) / (tb - ta), 0.0, 1.0)
			var hw := lerpf(keys[s * 4 + 1], keys[(s + 1) * 4 + 1], f)
			var yb := int(roundf(lerpf(keys[s * 4 + 2], keys[(s + 1) * 4 + 2], f)))
			var yt := int(roundf(lerpf(keys[s * 4 + 3], keys[(s + 1) * 4 + 3], f)))
			var hwi := int(roundf(hw))
			for y in range(cy + yb, cy + yt + 1):
				var edge := mini(y - (cy + yb), cy + yt - y)
				var inset := maxi(0, chamfer - edge)
				var hh := hwi - inset
				if hh < 0:
					continue
				for dx in range(-hh, hh + 1):
					put(cx + xoff + dx, y, z, id, k)
					if xoff > 0:
						put(cx - xoff + dx, y, z, id, k)

	## Highest solid y of a column, -1 if empty.
	func top_y(x: int, z: int) -> int:
		for y in range(h - 2, 0, -1):
			if a[idx(x, y, z)] != 0:
				return y
		return -1

	## Replaces the top cell of every column in the box by `id` (windows flush with the hull).
	func skin_top(xa: int, xb: int, za: int, zb: int, id: int) -> void:
		for z in range(za, zb + 1):
			for x in range(xa, xb + 1):
				if ok(x, 1, z):
					var y := top_y(x, z)
					if y > 0:
						a[idx(x, y, z)] = id

	## First solid x from the left at row (y, z); -1 if none.
	func left_edge(y: int, z: int) -> int:
		for x in range(1, cx + 1):
			if a[idx(x, y, z)] != 0:
				return x
		return -1


static func _style(faction_id: String) -> Dictionary:
	return STYLES.get(faction_id, {"chamfer": 1, "slim": 1.0}) as Dictionary


static func _hash(x: int, y: int, z: int, salt: int) -> int:
	var h := (x * 73856093) ^ (y * 19349663) ^ (z * 83492791) ^ (salt * 2654435761)
	return (h ^ (h >> 13)) & 0x7fffffff


static func _key_list(vals: Array) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	for v: float in vals:
		out.append(v)
	return out


## Bare hull of `cls` for `faction_id`: length within the class range, cells within `npc_cells_max`.
static func make(cls: ShipClassDef, faction_id: String, seed_value: int) -> VoxelGrid:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value * 7919 + cls.id.hash() * 31 + faction_id.hash()
	var lo := cls.length_min_m / cls.voxel_size
	var hi := cls.length_max_m / cls.voxel_size
	var target := lerpf(lo, hi, rng.randf_range(0.2, 0.7))
	var salt := rng.randi()
	var best: VoxelGrid = null
	for attempt in 5:
		var g := _build(cls, faction_id, int(roundf(target)), salt)
		var len_m := float(g.sz) * cls.voxel_size
		var fits := len_m >= cls.length_min_m and len_m <= cls.length_max_m and g.count <= cls.npc_cells_max
		best = g
		if fits:
			break
		var ratio := 1.0
		if len_m < cls.length_min_m:
			ratio = (cls.length_min_m + 0.5) / maxf(len_m, 1.0)
		elif len_m > cls.length_max_m:
			ratio = (cls.length_max_m - 0.5) / len_m
		if g.count > cls.npc_cells_max:
			ratio = minf(ratio, 0.93)
		target *= ratio
	return best


static func _build(cls: ShipClassDef, faction_id: String, length: int, salt: int) -> VoxelGrid:
	var st := _style(faction_id)
	var ch := st.get("chamfer", 1) as int
	var sw := st.get("slim", 1.0) as float
	var l := maxi(length, 16)
	var span := int(float(l) * 0.5) + 10
	var cw := 2 * mini(span, 36) + 1
	var c := Canvas.new(cw, 34 + int(l * 0.12), l + PADZ + 14)
	match cls.hull_grammar:
		"dart": _dart(c, l, sw, ch)
		"wedge": _wedge(c, l, sw, ch)
		"brick": _brick(c, l, sw, ch)
		"spine": _spine(c, l, sw, ch)
		"slab": _slab(c, l, sw, ch)
		"hauler": _hauler(c, l, sw, ch)
		"drill": _drill(c, l, sw, ch)
		"crane": _crane(c, l, sw, ch)
		_: _brick(c, l, sw, ch)
	_hollow(c)
	_apply_style(c, st, l, salt)
	_paint(c, faction_id, l, salt)
	return _to_grid(c, salt)


# --- grammars: z = PADZ is the nose, PADZ + l - 1 the stern -----------------------------------------

static func _w(v: float, sw: float) -> int:
	return maxi(1, int(roundf(v * sw)))


## Fighter: slim fuselage with a canopy, swept delta wings and tail fins.
static func _dart(c: Canvas, l: int, sw: float, ch: int) -> void:
	var z0 := PADZ
	var z1 := PADZ + l - 1
	c.loft(z0, z1 - 4, _key_list([0.0, 0.0, -1.0, 1.0, 0.4, 2.0, -3.0, 2.0, 1.0, 3.0, -3.0, 2.0]), 0, ch, Blocks.HULL)
	c.box(c.cx - 3, c.cy - 3, z1 - 3, c.cx + 3, c.cy + 2, z1, Blocks.HULL, true)
	var span := _w(9.0, sw) + 2
	for dx in range(3, span + 1):
		var za := z0 + int(float(l) * 0.38) + (dx - 3) * 2
		var zb := z0 + int(float(l) * 0.86)
		if za >= zb:
			break
		for z in range(za, zb + 1):
			c.put_m(dx, c.cy - 1, z, Blocks.HULL)
			c.put_m(dx, c.cy, z, Blocks.HULL)
	c.mbox(2, 2, c.cy + 3, c.cy + 5, z1 - 8, z1 - 3, Blocks.HULL)
	c.skin_top(c.cx - 1, c.cx + 1, z0 + int(float(l) * 0.2), z0 + int(float(l) * 0.32), Blocks.GLASS)


## Corvette: a wedge widening to the stern, small bridge tower, flank blades.
static func _wedge(c: Canvas, l: int, sw: float, ch: int) -> void:
	var z0 := PADZ
	var z1 := PADZ + l - 1
	var hw := float(_w(8.0, sw))
	c.loft(z0, z1 - 6, _key_list([0.0, 0.0, -2.0, 1.0, 0.35, hw * 0.5, -3.0, 3.0, 0.8, hw, -3.0, 3.0, 1.0, hw, -3.0, 3.0]), 0, ch, Blocks.HULL)
	c.box(c.cx - 6, c.cy - 3, z1 - 5, c.cx + 6, c.cy + 3, z1, Blocks.HULL, true)
	var tz := z0 + int(float(l) * 0.55)
	_tower(c, tz, tz + 4, 1, c.cy + 4, c.cy + 6)
	c.mbox(int(hw) + 1, int(hw) + 3, c.cy - 1, c.cy + 1, z0 + int(float(l) * 0.55), z1 - 8, Blocks.HULL)
	c.skin_top(c.cx - 1, c.cx + 1, z0 + int(float(l) * 0.2), z0 + int(float(l) * 0.28), Blocks.GLASS)


## Frigate: box hull with a blunt bow, a tower amidships aft and ribbed flanks.
static func _brick(c: Canvas, l: int, sw: float, ch: int) -> void:
	var z0 := PADZ
	var z1 := PADZ + l - 1
	var hw := float(_w(7.0, sw))
	c.loft(z0, z1 - 7, _key_list([0.0, 2.0, -2.0, 2.0, 0.25, hw, -4.0, 4.0, 1.0, hw, -4.0, 4.0]), 0, ch, Blocks.HULL)
	c.box(c.cx - 7, c.cy - 3, z1 - 6, c.cx + 7, c.cy + 3, z1, Blocks.HULL, true)
	var tz := z0 + int(float(l) * 0.58)
	_tower(c, tz, tz + 7, 2, c.cy + 5, c.cy + 10)
	var rz := z0 + int(float(l) * 0.28)
	while rz < z1 - 12:
		c.mbox(int(hw) + 1, int(hw) + 1, c.cy - 2, c.cy + 2, rz, rz + 3, Blocks.ARMOR)
		rz += 8
	# (N4's forked flank blades and mast are gone again: the extra armour cells changed the fitter's mounts and moved
	# the frigate matrix cells by up to 4x, see decisions.md N7 integration)
	c.skin_top(c.cx - 1, c.cx + 1, z0 + int(float(l) * 0.1), z0 + int(float(l) * 0.17), Blocks.GLASS)


## Cruiser: a slim bow spine, a thick keel body, ribs, a stern bay and a tall tower.
static func _spine(c: Canvas, l: int, sw: float, ch: int) -> void:
	var z0 := PADZ
	var z1 := PADZ + l - 1
	var kb := float(_w(6.0, sw))
	c.loft(z0, z0 + int(float(l) * 0.3), _key_list([0.0, 0.0, -1.0, 1.0, 0.5, 3.0, -3.0, 3.0, 1.0, kb, -4.0, 4.0]), 0, ch, Blocks.HULL)
	c.loft(z0 + int(float(l) * 0.3), z1 - 10, _key_list([0.0, kb, -4.0, 4.0, 1.0, kb, -4.0, 4.0]), 0, ch, Blocks.HULL)
	c.box(c.cx - 8, c.cy - 5, z1 - 9, c.cx + 8, c.cy + 5, z1, Blocks.HULL, true)
	var rz := z0 + int(float(l) * 0.32)
	while rz < z1 - 22:
		c.mbox(int(kb) + 1, int(kb) + 5, c.cy - 2, c.cy + 2, rz, rz + 6, Blocks.HULL)
		c.mbox(int(kb) + 1, int(kb) + 5, c.cy - 2, c.cy - 2, rz + 7, rz + 8, Blocks.ARMOR)
		rz += 13
	var tz := z0 + int(float(l) * 0.74)
	_tower(c, tz, tz + 7, 2, c.cy + 5, c.cy + 11)
	c.skin_top(c.cx - 1, c.cx + 1, z0 + int(float(l) * 0.08), z0 + int(float(l) * 0.13), Blocks.GLASS)


## Capital: a broad slab with a tapering bow, a command tower and a wide engine bay.
static func _slab(c: Canvas, l: int, sw: float, ch: int) -> void:
	var z0 := PADZ
	var z1 := PADZ + l - 1
	var hw := float(_w(16.0, sw))
	c.loft(z0, z1 - 12, _key_list([0.0, 3.0, -3.0, 3.0, 0.2, hw * 0.75, -4.0, 4.0, 1.0, hw, -5.0, 5.0]), 0, ch + 1, Blocks.HULL)
	c.box(c.cx - 14, c.cy - 6, z1 - 11, c.cx + 14, c.cy + 6, z1, Blocks.HULL, true)
	var tz := z0 + int(float(l) * 0.6)
	_tower(c, tz, tz + 11, 5, c.cy + 6, c.cy + 14)
	c.mbox(int(hw) - 1, int(hw), c.cy - 1, c.cy + 1, z0 + int(float(l) * 0.3), z1 - 14, Blocks.ARMOR)
	c.skin_top(c.cx - 2, c.cx + 2, z0 + int(float(l) * 0.1), z0 + int(float(l) * 0.15), Blocks.GLASS)


## Freighter: a cab, a central spine and two rows of container boxes, a stern bay.
static func _hauler(c: Canvas, l: int, sw: float, ch: int) -> void:
	var z0 := PADZ
	var z1 := PADZ + l - 1
	var cab := maxi(6, int(float(l) * 0.16))
	c.loft(z0, z0 + cab, _key_list([0.0, 1.0, -2.0, 2.0, 1.0, 3.0, -3.0, 3.0]), 0, ch, Blocks.HULL)
	c.box(c.cx - 2, c.cy - 3, z0 + cab, c.cx + 2, c.cy + 4, z1 - 7, Blocks.HULL)
	c.box(c.cx - 4, c.cy - 3, z1 - 6, c.cx + 4, c.cy + 3, z1, Blocks.HULL, true)
	var z := z0 + cab + 1
	var cw := 8
	while z + cw < z1 - 7:
		c.mbox(3, 9, c.cy - 3, c.cy + 3, z, z + cw - 1, Blocks.HULL)
		z += cw + 1
	c.skin_top(c.cx - 1, c.cx + 1, z0 + 2, z0 + 5, Blocks.GLASS)


## Miner: two drill arms ending in banded bits, a squat cabin, a stern bay.
static func _drill(c: Canvas, l: int, sw: float, ch: int) -> void:
	var z0 := PADZ
	var z1 := PADZ + l - 1
	var cz := z0 + int(float(l) * 0.38)
	c.loft(cz, z1 - 6, _key_list([0.0, 4.0, -3.0, 3.0, 1.0, float(_w(6.0, sw)), -4.0, 4.0]), 0, ch, Blocks.HULL)
	c.box(c.cx - 5, c.cy - 3, z1 - 5, c.cx + 5, c.cy + 3, z1, Blocks.HULL, true)
	c.mbox(3, 5, c.cy - 1, c.cy + 1, z0 + 8, cz + 2, Blocks.HULL)
	for z in range(z0, z0 + 8):
		var r := 1 if z > z0 + 3 else 0
		var id := Blocks.ARMOR if (z % 2) == 0 else Blocks.ACCENT
		for dy in range(-r, r + 1):
			for dx in range(4 - r, 4 + r + 1):
				c.put_m(dx, c.cy + dy, z, id)
	c.skin_top(c.cx - 2, c.cx + 2, cz + 2, cz + 5, Blocks.GLASS)


## Tug: a small cabin, a wide engine bay and two girder booms with a gantry at the tip.
static func _crane(c: Canvas, l: int, sw: float, ch: int) -> void:
	var z0 := PADZ
	var z1 := PADZ + l - 1
	var cz := z0 + int(float(l) * 0.36)
	c.loft(cz, z1 - 7, _key_list([0.0, 3.0, -3.0, 3.0, 1.0, 4.0, -3.0, 3.0]), 0, ch, Blocks.HULL)
	c.box(c.cx - 8, c.cy - 4, z1 - 6, c.cx + 8, c.cy + 4, z1, Blocks.HULL, true)
	var bz := cz + 2
	c.frame(c.cx + 4, c.cy - 1, z0, c.cx + 6, c.cy + 1, bz, Blocks.ACCENT)
	c.frame(c.cx - 6, c.cy - 1, z0, c.cx - 4, c.cy + 1, bz, Blocks.ACCENT)
	c.frame(c.cx - 6, c.cy - 1, z0, c.cx + 6, c.cy + 1, z0 + 2, Blocks.ACCENT, 2)
	c.frame(c.cx - 1, c.cy + 4, cz + 4, c.cx + 1, c.cy + 9, cz + 7, Blocks.ACCENT)
	c.skin_top(c.cx - 1, c.cx + 1, cz + 1, cz + 3, Blocks.GLASS)


## Tower box with a window row on its perimeter.
static func _tower(c: Canvas, za: int, zb: int, hw: int, ya: int, yb: int) -> void:
	c.box(c.cx - hw, ya, za, c.cx + hw, yb, zb, Blocks.HULL)
	var wy := yb - 1
	for z in range(za, zb + 1):
		for x in range(c.cx - hw, c.cx + hw + 1):
			if z == za or z == zb or x == c.cx - hw or x == c.cx + hw:
				c.put(x, wy, z, Blocks.GLASS)


# --- faction style ---------------------------------------------------------------------------------

## Girder belts: every 7th z-slice gets a one-cell collar of ACCENT around the hull outline (outside cells
## next to the shell in x and y only, the top stays flat for turrets).
static func _belts(c: Canvas, l: int) -> void:
	var z := c.bz0 + int(float(l) * 0.2)
	var end := c.bz1 - int(float(l) * 0.2)
	while z < end:
		var add: Array[Vector3i] = []
		for y in range(c.by0, c.by1 + 1):
			for x in range(c.bx0, c.bx1 + 1):
				if c.get_c(x, y, z) == 0:
					continue
				for o: Vector2i in [Vector2i(-1, 0), Vector2i(1, 0), Vector2i(0, -1)]:
					if c.get_c(x + o.x, y + o.y, z) == 0:
						add.append(Vector3i(x + o.x, y + o.y, z))
		for p in add:
			c.put(p.x, p.y, p.z, Blocks.ACCENT)
		z += 7


static func _apply_style(c: Canvas, st: Dictionary, l: int, salt: int) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = salt
	var z0 := c.bz0
	var z1 := c.bz1
	var cy := c.cy
	if st.get("spikes", false) as bool:
		var k := 3 if l >= 60 else 2
		var z := z0 + int(float(l) * 0.15)
		while z < z0 + int(float(l) * 0.8):
			var xa := c.left_edge(cy, z)
			if xa > 0:
				for i in range(1, k + 1):
					c.put_m(c.cx - xa + i, cy, z, Blocks.ACCENT)
			z += 6
		var nose := 2 + l / 20
		for i in range(1, nose + 1):
			if c.get_c(c.cx, cy, z0) != 0:
				c.put(c.cx, cy, z0 - i, Blocks.ACCENT)
	if st.get("fins", false) as bool and l >= 40:
		var fz0 := z1 - 12
		var fe := c.left_edge(cy, z1 - 12)
		var x := maxi((c.cx - fe) / 2, 2) if fe > 0 else 3
		for z in range(fz0, z1 - 2):
			var ty := c.top_y(c.cx - x, z)
			if ty < 1:
				continue
			var rise := 4 - (z - fz0) / 3 if l >= 80 else 3 - (z - fz0) / 5
			for i in range(1, rise + 1):
				c.put_m(x, ty + i, z, Blocks.LIGHT if i == rise else Blocks.HULL)
	if st.get("cages", false) as bool and l >= 24:
		_belts(c, l)
	if st.get("cages", false) as bool and l >= 36:
		var cz := z0 + int(float(l) * 0.25)
		var n := 0
		while cz < z1 - 14 and n < 3:
			var xa := c.left_edge(cy, cz + 2)
			if xa > 0:
				var dxo := c.cx - xa + 1
				c.frame(c.cx + dxo, cy - 2, cz, c.cx + dxo + 1, cy + 2, cz + 5, Blocks.ACCENT)
				c.frame(c.cx - dxo - 1, cy - 2, cz, c.cx - dxo, cy + 2, cz + 5, Blocks.ACCENT)
			cz += int(float(l) * 0.22)
			n += 1
	if st.get("lumps", false) as bool:
		var n := 3 + l / 25
		for i in n:
			var z := z0 + int(float(l) * rng.randf_range(0.12, 0.8))
			var y := cy - rng.randi_range(1, 3)
			var side := -1 if rng.randf() < 0.5 else 1
			var xa := c.left_edge(y, z)
			if xa < 0:
				continue
			var w := rng.randi_range(2, 4)
			var hh := rng.randi_range(1, 2)
			var len := rng.randi_range(3, 6)
			var id := Blocks.ARMOR if rng.randf() < 0.6 else Blocks.ACCENT
			var xo := c.cx - xa
			for dz in len:
				for dy in range(0, hh + 1):
					for dw in range(1, w + 1):
						c.put(c.cx + side * (xo + dw), y - dy, z + dz, id)


# --- hollow, paint, grid ----------------------------------------------------------------------------

## Clears the cells whose 26 neighbours are all solid (the shell stays 6-connected and closed on slopes);
## `keep` cells stay.
static func _hollow(c: Canvas) -> void:
	var offs := PackedInt32Array()
	for dz in range(-1, 2):
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				if dx != 0 or dy != 0 or dz != 0:
					offs.append((dz * c.h + dy) * c.w + dx)
	var clear := PackedInt32Array()
	for z in range(maxi(c.bz0, 1), mini(c.bz1, c.l - 2) + 1):
		for y in range(maxi(c.by0, 1), mini(c.by1, c.h - 2) + 1):
			var row := c.idx(0, y, z)
			for x in range(maxi(c.bx0, 1), mini(c.bx1, c.w - 2) + 1):
				var i := row + x
				if c.a[i] == 0 or c.keep[i] != 0:
					continue
				var all := true
				for o in offs:
					if c.a[i + o] == 0:
						all = false
						break
				if all:
					clear.append(i)
	for i in clear:
		c.a[i] = 0


static func _empty_nb(c: Canvas, i: int) -> int:
	var sy := c.w
	var sz := c.w * c.h
	return int(c.a[i - 1] == 0) + int(c.a[i + 1] == 0) + int(c.a[i - sy] == 0) + int(c.a[i + sy] == 0) \
		+ int(c.a[i - sz] == 0) + int(c.a[i + sz] == 0)


## Colours the plain HULL cells by faction (explicit ids from the grammar stay).
static func _paint(c: Canvas, faction_id: String, l: int, salt: int) -> void:
	var z0 := c.bz0
	var cy := c.cy
	for z in range(c.bz0, c.bz1 + 1):
		var zf := float(z - z0) / float(maxi(l, 1))
		for y in range(c.by0, c.by1 + 1):
			var row := c.idx(0, y, z)
			for x in range(c.bx0, c.bx1 + 1):
				var i := row + x
				if c.a[i] != Blocks.HULL:
					continue
				var ne := _empty_nb(c, i)
				var side := c.a[i - 1] == 0 or c.a[i + 1] == 0
				var id := Blocks.HULL
				match faction_id:
					"shipwrights":
						if side and y == cy and zf > 0.12 and zf < 0.93:
							id = Blocks.ACCENT
						elif zf < 0.03 or zf > 0.9:
							id = Blocks.ARMOR
					"cranefolk":
						if ne >= 2:
							id = Blocks.ACCENT
					"salvagers":
						var hv := _hash(x / 3, y / 3, z / 3, salt) % 100
						if hv < 22:
							id = Blocks.ARMOR
						elif hv < 32:
							id = Blocks.ACCENT
					"lumen":
						if side and y == cy + 1 and zf > 0.08 and zf < 0.9:
							id = Blocks.LIGHT
						elif ne >= 2 and zf > 0.9:
							id = Blocks.LIGHT
						elif zf > 0.88:
							id = Blocks.ARMOR
					"pirates":
						var hp := _hash(x / 2, y / 2, z / 2, salt) % 100
						if ne >= 2:
							id = Blocks.ARMOR
						elif zf < 0.22 and hp < 40:
							id = Blocks.ACCENT
						elif hp < 12:
							id = Blocks.ACCENT
					_:
						if ne >= 2:
							id = Blocks.ARMOR
				c.a[i] = id


## Crops symmetrically in x, tight in y and z (nose at z = 0) and writes the cells with a position shade.
static func _to_grid(c: Canvas, salt: int) -> VoxelGrid:
	var he := maxi(c.cx - c.bx0, c.bx1 - c.cx)
	var sx := 2 * he + 1
	var sy := c.by1 - c.by0 + 1
	var sz := c.bz1 - c.bz0 + 1
	var g := VoxelGrid.new(sx, sy, sz)
	for z in sz:
		for y in sy:
			for x in sx:
				var id := c.get_c(c.cx - he + x, c.by0 + y, c.bz0 + z)
				if id == 0:
					continue
				var hsh := ((absi(x - he) / 3) * 73856093) ^ ((y / 3) * 19349663) ^ ((z / 3) * 83492791)
				g.set_at(x, y, z, id, 100 + (hsh & 0xffff) % 57)
	return g


## Running lights for the big classes, so their size and class read at a distance: LIGHT cells (they glow in the
## faction's emissive colour) along both flanks and the keel line, denser the bigger the class, plus a beacon on
## the highest cell. Only plain hull and armour cells are replaced. LIGHT is weaker and lighter than both (hp 14, mass 1.0
## against hull 30 / 2.0 and armour 85 / 3.2), so the flank cells lose a little structure and mass; every LIGHT cell is also a
## LightManager candidate (real lights stay capped by the pool).
static func running_lights(g: VoxelGrid, class_id: String) -> void:
	var step := {"frigate": 9, "cruiser": 7, "capital": 5}.get(class_id, 0) as int
	if step == 0:
		return
	var swap := PackedInt32Array()
	var plain := func(id: int) -> bool:
		return id == Blocks.HULL or id == Blocks.ARMOR
	for z in range(3, g.sz - 3, step):
		var xmin := -1
		var ymin := 0
		for x in g.sx / 2 + 1:
			for y in g.sy:
				if g.get_at(x, y, z) != 0:
					xmin = x
					ymin = y
					break
			if xmin >= 0:
				break
		if xmin < 0:
			continue
		for yy: int in [ymin, ymin + 1]:
			for xx: int in [xmin, g.sx - 1 - xmin]:
				if plain.call(g.get_at(xx, yy, z)):
					swap.append(g.index(xx, yy, z))
	var top := -1
	var topz := 0
	for z in range(g.sz / 3, g.sz - 3):
		for y in range(g.sy - 1, -1, -1):
			if g.get_at(g.sx / 2, y, z) != 0:
				if y > top:
					top = y
					topz = z
				break
	if top >= 0 and plain.call(g.get_at(g.sx / 2, top, topz)):
		swap.append(g.index(g.sx / 2, top, topz))
	for i in swap:
		g.set_index(i, Blocks.LIGHT)
