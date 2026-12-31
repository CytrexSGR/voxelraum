class_name Blueprints
extends RefCounted
## Ship blueprints built from code. Nose at z = 0, +y up, mirrored about the centre column.
## Each returns {"grid": VoxelGrid, "voxel_size": 0.5, "cockpit": Vector3 (voxel coordinates)}.


## Panel shading: blocks of 3 voxels share one value (100..156), mirrored left/right.
@warning_ignore("integer_division")
static func _shade(dx: int, y: int, z: int) -> int:
	var h := ((dx / 3) * 73856093) ^ ((y / 3) * 19349663) ^ ((z / 3) * 83492791)
	return 100 + (h & 0xffff) % 57


## Sets the cell at +dx and -dx from the centre column.
static func _put(g: VoxelGrid, dx: int, y: int, z: int, id: int, shade_value: int = -1) -> void:
	var c := (g.sx - 1) / 2
	var s := shade_value if shade_value >= 0 else _shade(absi(dx), y, z)
	g.set_at(c + dx, y, z, id, s)
	g.set_at(c - dx, y, z, id, s)


static func _top_y(g: VoxelGrid, dx: int, z: int) -> int:
	var c := (g.sx - 1) / 2
	for y: int in range(g.sy - 1, -1, -1):
		if g.get_at(c + dx, y, z) != Blocks.AIR:
			return y
	return -1


static func _c(g: VoxelGrid, dx: int, y: int, z: int) -> int:
	return g.get_at((g.sx - 1) / 2 + dx, y, z)


## Miner-fighter, light grey with teal accents. 23 x 9 x 36.
static func player() -> Dictionary:
	var g := VoxelGrid.new(23, 9, 36)

	# Fuselage: tapered, nose at z = 0, thrusters on the rear plane.
	for z in 35:
		var t := minf(z / 16.0, 1.0)
		var hw := 0.6 + 3.0 * pow(t, 0.75)
		var hh := 0.6 + 1.9 * pow(t, 0.8)
		if z > 27:
			hw -= (z - 27) * 0.1
		var cy := 3.7 + 0.3 * t
		for dx in 6:
			for y in 9:
				var ex := dx / hw
				var ey := (y - cy) / hh
				if ex * ex + ey * ey <= 1.0:
					_put(g, dx, y, z, Blocks.ARMOR if z <= 5 else Blocks.HULL)

	# Swept delta wings, thin, armoured leading edge.
	for dx: int in range(3, 12):
		var le := 13.0 + 0.95 * (dx - 3)
		var te := 29.0 - 0.9 * (dx - 3)
		var zs := int(ceilf(le))
		for z: int in range(zs, int(te) + 1):
			var edge := z == zs or dx == 11
			_put(g, dx, 3, z, Blocks.ARMOR if edge else Blocks.HULL)
			if dx <= 5:
				_put(g, dx, 4, z, Blocks.ARMOR if z == zs else Blocks.HULL)

	# Engine nacelles with intake nose.
	for z: int in range(19, 36):
		var r := 1.9 if z >= 24 else 0.8 + 1.1 * (z - 19) / 5.0
		for ddx: int in range(-3, 4):
			for y in 9:
				if ddx * ddx + (y - 3) * (y - 3) <= r * r:
					_put(g, 7 + ddx, y, z, Blocks.ARMOR if z <= 21 else Blocks.HULL)

	# Twin tail fins on the nacelles.
	for z: int in range(27, 35):
		var h := 1 + int((z - 27) * 0.3)
		var base := _top_y(g, 7, z) + 1
		for k in h:
			_put(g, 7, base + k, z, Blocks.ACCENT if k == h - 1 else Blocks.HULL)

	# Cargo belly keel, 5 x 9.
	for dx: int in range(-2, 3):
		for z: int in range(19, 28):
			_put(g, dx, 1, z, Blocks.CARGO)

	# Teal stripes along the top of fuselage and nacelles.
	for z: int in range(4, 32):
		for dx: int in [2, 7]:
			var y := _top_y(g, dx, z)
			if y >= 0 and _c(g, dx, y, z) == Blocks.HULL:
				_put(g, dx, y, z, Blocks.ACCENT)
	# Teal tip lines on the wings.
	for dx: int in range(5, 11):
		var z := int(ceilf(13.0 + 0.95 * (dx - 3))) + 3
		if _c(g, dx, 3, z) == Blocks.HULL and dx > 8:
			_put(g, dx, 3, z, Blocks.ACCENT)
		elif _c(g, dx, 4, z) == Blocks.HULL:
			_put(g, dx, 4, z, Blocks.ACCENT)

	# Glass canopy on top near the front.
	for z: int in range(7, 16):
		for dx: int in range(-2, 3):
			for y: int in range(5, 9):
				var ex := dx / 2.4
				var ey := (y - 6.0) / 1.6
				var ez := (z - 11.0) / 4.6
				if ex * ex + ey * ey + ez * ez <= 1.0:
					_put(g, dx, y, z, Blocks.GLASS)

	# Core cluster 3 x 2 x 2.
	for dx: int in range(-1, 2):
		for y: int in range(3, 5):
			for z: int in range(16, 18):
				g.set_at(11 + dx, y, z, Blocks.CORE, 128)

	# One medium shield generator inside the fuselage behind the core (B1, docs/plan-day-balance.md): only HULL and
	# ARMOR cells are carved for it, so the silhouette and every CORE / THRUSTER / LASER / CARGO cell stay.
	var shield_anchor := Vector3i(11, 3, 21)
	for o in Modules.footprint(Blocks.SHIELD_M, 0):
		var sc := shield_anchor + o
		if g.inside(sc.x, sc.y, sc.z):
			g.set_at(sc.x, sc.y, sc.z, 0, 0)
	Modules.stamp(g, shield_anchor, Blocks.SHIELD_M, 0)

	# Lasers at the wing roots, leading edge, nothing in front of them.
	var lz := int(ceilf(13.0 + 0.95 * 2))
	_put(g, 5, 3, lz, Blocks.LASER, 128)

	# Thrusters on the rear faces: nacelles (z 34..35) and fuselage (z 34).
	for ddx: int in range(-2, 3):
		for y in 9:
			var d2 := ddx * ddx + (y - 3) * (y - 3)
			if d2 <= 3.61:
				_put(g, 7 + ddx, y, 35, Blocks.THRUSTER, 128)
			if d2 <= 1.96:
				_put(g, 7 + ddx, y, 34, Blocks.THRUSTER, 128)
	for dx: int in range(-3, 4):
		for y: int in range(1, 7):
			var e := (dx / 3.0) * (dx / 3.0) + ((y - 3.6) / 1.9) * ((y - 3.6) / 1.9)
			if e <= 1.0 and _c(g, dx, y, 34) != Blocks.AIR:
				_put(g, dx, y, 34, Blocks.THRUSTER, 128)

	return {"grid": g, "voxel_size": 0.5, "cockpit": Vector3(11.5, 7.4, 5.5)}


## Base shuttle (Escape): 9 x 5 x 11 cells (4.5 x 2.5 x 5.5 m), one connected craft: a tapered fuselage with a glass
## canopy sitting in the roof (no cell floats), two stub wings with accent tips, two cores amidships and four thrusters
## that stand out of the rear face as nozzles. No weapons, cargo or jump drive. Nose at z = 0. Exactly 2 CORE and
## 4 THRUSTER cells (tests/test_escape.gd counts them); the body is solid so the cores stay connected.
static func shuttle() -> Dictionary:
	var g := VoxelGrid.new(9, 5, 11)
	# Fuselage z 0..9: an ellipse that widens over the first five rows, armoured nose.
	for z in 10:
		var t := minf(z / 5.0, 1.0)
		var hw := 1.0 + 1.9 * t
		var hh := 1.0 + 1.3 * t
		for dx in 5:
			for y in 5:
				var ex := dx / hw
				var ey := (y - 2.0) / hh
				if ex * ex + ey * ey <= 1.0:
					_put(g, dx, y, z, Blocks.ARMOR if z < 2 else Blocks.HULL)
	# Stub wings at the rear, rooted in the fuselage flank; the tips carry the accent colour.
	for z: int in range(6, 10):
		_put(g, 3, 2, z, Blocks.HULL)
		_put(g, 4, 2, z, Blocks.ACCENT if z >= 7 else Blocks.HULL)
	# Canopy: a glass bubble in the roof, forward. The lower layer replaces roof cells, the upper layer sits on it.
	for z: int in range(2, 6):
		for dx: int in range(-1, 2):
			var y := _top_y(g, dx, z)
			if y >= 3:
				_put(g, dx, y, z, Blocks.GLASS, 128)
	for z: int in range(3, 5):
		for dx: int in range(-1, 2):
			if _c(g, dx, 3, z) == Blocks.GLASS:
				_put(g, dx, 4, z, Blocks.GLASS, 128)
	# Accent stripe along the roof behind the canopy.
	for z: int in range(6, 10):
		var y := _top_y(g, 0, z)
		if y >= 0:
			_put(g, 0, y, z, Blocks.ACCENT)
	# Two cores amidships, on the centre line.
	g.set_at(4, 2, 5, Blocks.CORE, 128)
	g.set_at(4, 2, 6, Blocks.CORE, 128)
	# Four thrusters, one cell behind the rear face, so they read as nozzles.
	for y: int in [1, 3]:
		_put(g, 1, y, 10, Blocks.THRUSTER, 128)
	return {"grid": g, "voxel_size": 0.5, "cockpit": Vector3(4.5, 3.4, 3.0)}


## "Bare frame" of creative mode: a small craft that flies and mines at every block size, plain hull around to build on
## from any side. 9 x 5 x 14; the laser hangs under the nose so the cockpit on top looks out.
static func frame() -> Dictionary:
	var g := VoxelGrid.new(9, 5, 14)
	for z: int in range(0, 13):
		var hw := mini(z / 2, 2) if z > 1 else 1
		for dx: int in range(0, hw + 1):
			if z < 2:
				_put(g, dx, 2, z, Blocks.ARMOR)
				continue
			for y: int in range(1, 4):
				_put(g, dx, y, z, Blocks.HULL)
	for z: int in range(8, 13):
		_put(g, 3, 2, z, Blocks.HULL)
	_put(g, 4, 2, 12, Blocks.LIGHT, 128)
	for z: int in range(3, 6):
		_put(g, 1, 4, z, Blocks.GLASS, 128)
		_put(g, 0, 4, z, Blocks.GLASS, 128)
	for dx: int in range(-1, 2):
		for z: int in range(6, 8):
			g.set_at(4 + dx, 2, z, Blocks.CORE, 128)
	_carve_stamp(g, Vector3i(4, 1, 10), Blocks.CARGO_M, _turn(Vector3.UP, Vector3.FORWARD))
	_carve_stamp(g, Vector3i(4, 2, 13), Blocks.THRUSTER_M, _turn(Vector3.BACK, Vector3.DOWN))
	_carve_stamp(g, Vector3i(4, 0, 3), Blocks.LASER_M, _turn(Vector3.DOWN, Vector3.FORWARD))
	return {"grid": g, "voxel_size": 0.5, "cockpit": Vector3(4.5, 4.5, 4.5)}


## The orientation that turns a module's up to `up` and its front to `front`.
static func _turn(up: Vector3, front: Vector3) -> int:
	for r in Modules.ORIENT_COUNT:
		var b := Modules.basis(r)
		if (b * Vector3.UP).is_equal_approx(up) and (b * Vector3.FORWARD).is_equal_approx(front):
			return r
	return 0


## Stamps a module into the hull, clearing its cells first.
static func _carve_stamp(g: VoxelGrid, at: Vector3i, id: int, rot: int) -> void:
	for o in Modules.footprint(id, rot):
		g.set_at(at.x + o.x, at.y + o.y, at.z + o.z, 0, 0)
	Modules.stamp(g, at, id, rot)


## Raider: dark red, central pod, two forward prongs, swept wing. 25 x 9 x 30.
static func pirate() -> Dictionary:
	var g := VoxelGrid.new(25, 9, 30)

	# Central pod: ellipsoid with a flattened tail, so the rear can carry thrusters.
	for z in 30:
		var ez := absf(z - 19.5) / 10.0
		var k := 1.0 - pow(ez, 6.0)
		if k <= 0.0:
			continue
		for dx in 5:
			for y in 9:
				var ex := dx / 3.6
				var ey := (y - 4.0) / 3.0
				if ex * ex + ey * ey <= k:
					_put(g, dx, y, z, Blocks.P_ARMOR if z < 14 else Blocks.P_HULL)
	# Nose spike.
	for z: int in range(5, 10):
		_put(g, 0, 4, z, Blocks.P_ARMOR)
	_put(g, 0, 4, 4, Blocks.P_ACCENT)

	# Forward prongs, flaring outward to the front, lasers on the tips.
	for z in 18:
		var t := z / 17.0
		var dxc := 9.0 - 4.0 * t
		var r := 1.25 + 0.8 * t
		var cy := 3.6 + 0.4 * t
		for dx: int in range(2, 12):
			for y in 9:
				var a := dx - dxc
				var b := y - cy
				if a * a + b * b <= r * r:
					_put(g, dx, y, z, Blocks.P_ARMOR if z < 8 else Blocks.P_HULL)
	# Lasers on the prong tips: nothing in front of them.
	for dx: int in [9]:
		_put(g, dx, 3, 0, Blocks.LASER, 128)
		_put(g, dx, 4, 0, Blocks.LASER, 128)

	# Blades rising from the prongs.
	for z: int in range(8, 15):
		var t := z / 17.0
		var dxc := int(roundf(9.0 - 4.0 * t))
		var h := 3 - absi(z - 11) / 2
		for k in h:
			_put(g, dxc, 5 + k, z, Blocks.P_ARMOR)
		_put(g, dxc, 4 + h, z, Blocks.P_ACCENT)

	# Connecting wing, swept forward, trailing edge cut back.
	for dx: int in range(3, 13):
		var le := 22.0 - (dx - 3) * 1.3
		var te := 29.0 - (dx - 3) * 0.6
		for z: int in range(int(ceilf(le)), int(te) + 1):
			var edge := z == int(ceilf(le)) or dx >= 11
			if _c(g, dx, 4, z) == Blocks.AIR:
				_put(g, dx, 4, z, Blocks.P_ARMOR if edge else Blocks.P_HULL)
			if dx <= 7 and _c(g, dx, 3, z) == Blocks.AIR:
				_put(g, dx, 3, z, Blocks.P_HULL)
	# Red glow line along the wing.
	for dx: int in range(8, 12):
		var z := int(ceilf(22.0 - (dx - 3) * 1.3)) + 2
		_put(g, dx, 4, z, Blocks.P_ACCENT)
	# Wing tip spikes pointing back.
	for k in 5:
		_put(g, 12, 4, 20 + k, Blocks.P_ARMOR)
	_put(g, 12, 4, 25, Blocks.P_ACCENT)

	# Dorsal fin.
	for z: int in range(21, 29):
		_put(g, 0, 7, z, Blocks.P_ARMOR)
		if z >= 23:
			_put(g, 0, 8, z, Blocks.P_ARMOR if z < 28 else Blocks.P_ACCENT)

	# Dark cockpit slit.
	for z: int in range(12, 16):
		for dx: int in range(-1, 2):
			g.set_at(12 + dx, 6, z, Blocks.GLASS, 128)

	# Core cluster 3 x 2 x 2.
	for dx: int in range(-1, 2):
		for y: int in range(3, 5):
			for z: int in range(18, 20):
				g.set_at(12 + dx, y, z, Blocks.CORE, 128)

	# Outboard engines behind the wing.
	for dx: int in range(6, 8):
		for y: int in range(3, 5):
			for z: int in range(26, 30):
				_put(g, dx, y, z, Blocks.P_HULL if z < 29 else Blocks.THRUSTER, 128)
	# Rear thrusters of the pod: the last two exposed layers.
	for z: int in range(24, 30):
		for dx: int in range(-4, 5):
			for y in 9:
				if _c(g, dx, y, z) in [Blocks.P_HULL, Blocks.P_ARMOR] and absi(dx) <= 4 \
						and _c(g, dx, y, z + 1) == Blocks.AIR and z >= 27:
					_put(g, dx, y, z, Blocks.THRUSTER, 128)

	return {"grid": g, "voxel_size": 0.5, "cockpit": Vector3(12.5, 8.4, 13.5)}


# --- station ---------------------------------------------------------------------------------

const ST_SX := 56
const ST_SY := 32
const ST_SZ := 45
## Grid index of the station centre (hub, ring centre).
const ST_CX := 22
const ST_CY := 13
const ST_CZ := 22
const ST_RING_R := 16.0
## Paint palette indices used by the starter station (Blocks.PAINT).
const PAINT_AMBER := 2
const PAINT_SKY := 8


## Station cell at an offset from the centre; the shade varies per 3-cell panel.
static func _st(g: VoxelGrid, x: int, y: int, z: int, id: int, shade_value: int = -1) -> void:
	var s := shade_value if shade_value >= 0 else _shade(absi(x), y, z)
	g.set_at(ST_CX + x, ST_CY + y, ST_CZ + z, id, s)


## Painted station cell (ACCENT/LIGHT keep their own look; the paint colour replaces the tint).
static func _st_paint(g: VoxelGrid, x: int, y: int, z: int, id: int, paint_index: int) -> void:
	g.set_at(ST_CX + x, ST_CY + y, ST_CZ + z, id, 128, 0, paint_index)


## Stamps a whole module with its anchor at an offset from the centre. A refused stamp is a bug in this
## layout (a cell is taken or outside the grid), so it is reported loudly.
static func _st_module(g: VoxelGrid, x: int, y: int, z: int, id: int, rot: int = 0) -> void:
	if not Modules.stamp(g, Vector3i(ST_CX + x, ST_CY + y, ST_CZ + z), id, rot):
		push_error("Blueprints.station: cannot stamp %s at %d,%d,%d" % [Blocks.NAME[id], x, y, z])


static func _st_get(g: VoxelGrid, x: int, y: int, z: int) -> int:
	return g.get_at(ST_CX + x, ST_CY + y, ST_CZ + z)


## Box of cells from a to b inclusive (offsets from the centre).
static func _st_box(g: VoxelGrid, a: Vector3i, b: Vector3i, id: int) -> void:
	for x in range(mini(a.x, b.x), maxi(a.x, b.x) + 1):
		for y in range(mini(a.y, b.y), maxi(a.y, b.y) + 1):
			for z in range(mini(a.z, b.z), maxi(a.z, b.z) + 1):
				_st(g, x, y, z, id)


## Decor prop (PIPE, GIRDER, ANTENNA, PANEL) in a free cell, attached to the face of the solid cell behind it
## (`normal` points away from that cell, `yaw` = quarter turns about it). Refused (false) when the cell is
## taken, outside the grid, or has nothing solid to stand on; windows and other props carry no decor.
static func _st_prop(g: VoxelGrid, x: int, y: int, z: int, id: int, normal := Vector3i.UP, yaw := 0) -> bool:
	var gx := ST_CX + x
	var gy := ST_CY + y
	var gz := ST_CZ + z
	if not g.inside(gx, gy, gz) or g.get_at(gx, gy, gz) != Blocks.AIR:
		return false
	var sup := g.get_at(gx - normal.x, gy - normal.y, gz - normal.z)
	if sup == Blocks.AIR or sup == Blocks.GLASS or Blocks.is_prop(sup):
		return false
	g.set_at(gx, gy, gz, id, 128, Modules.from_face(normal, yaw))
	return true


## Yaw (0..3) about `normal` that turns the prop's local -Z (antenna dish, panel front) towards `dir`.
static func _st_yaw_towards(normal: Vector3i, dir: Vector3) -> int:
	var best := 0
	var best_dot := -2.0
	for q in 4:
		var d := Modules.basis(Modules.from_face(normal, q)) * Vector3.FORWARD
		if d.dot(dir) > best_dot:
			best_dot = d.dot(dir)
			best = q
	return best


## Yaw (0..3) that lays a pipe (local Z) along the world axis `axis` ("x" or "z").
static func _st_yaw_pipe(axis: String) -> int:
	for q in 4:
		var d := Modules.basis(Modules.from_face(Vector3i.UP, q)) * Vector3.BACK
		if (axis == "x" and absf(d.x) > 0.5) or (axis == "z" and absf(d.z) > 0.5):
			return q
	return 0


## Starter station decor: antennas, pipe runs, girders and panels, in the player kit. Pure looks, no gameplay
## cell is touched; every prop goes only where a free cell has solid hull behind it.
static func _st_decor(g: VoxelGrid) -> void:
	# Antennas along the ring top, dishes turned outwards.
	for k in 8:
		var a := (float(k) + 0.5) * TAU / 8.0
		var out := Vector3(cos(a), 0.0, sin(a))
		var x := roundi(ST_RING_R * out.x)
		var z := roundi(ST_RING_R * out.z)
		_st_prop(g, x, 2, z, Blocks.ANTENNA, Vector3i.UP, _st_yaw_towards(Vector3i.UP, out))
	# Antennas on the processing deck and on the dock gantry posts.
	for sx: int in [-1, 1]:
		for sz: int in [-1, 1]:
			_st_prop(g, 3 * sx, 7, 2 * sz, Blocks.ANTENNA, Vector3i.UP, _st_yaw_towards(Vector3i.UP, Vector3(sx, 0, sz)))
			_st_prop(g, 28, 5, 7 * sz, Blocks.ANTENNA, Vector3i.UP, _st_yaw_towards(Vector3i.UP, Vector3(1, 0, sz)))
	# Pipe runs along the four spokes, on one flank of the top line, and across the dock gantry roof.
	var px := _st_yaw_pipe("x")
	for a in range(7, 15):
		_st_prop(g, a, 2, -1, Blocks.PIPE, Vector3i.UP, px)
		_st_prop(g, -a, 2, 1, Blocks.PIPE, Vector3i.UP, px)
		_st_prop(g, 1, 2, a, Blocks.PIPE)
		_st_prop(g, -1, 2, -a, Blocks.PIPE)
	for x in range(18, 28):
		_st_prop(g, x, 5, -6, Blocks.PIPE, Vector3i.UP, px)
		_st_prop(g, x, 5, 6, Blocks.PIPE, Vector3i.UP, px)
	# Girders: outer corners of the storage pods and the gantry roof between the turrets and shipyards.
	for sx: int in [-1, 1]:
		for sz: int in [-1, 1]:
			_st_prop(g, 13 * sx + sx, 3, 13 * sz + sz, Blocks.GIRDER)
			_st_prop(g, 13 * sx + sx, 3, 13 * sz - sz, Blocks.GIRDER)
	for x: int in [20, 23]:
		for sz: int in [-1, 1]:
			_st_prop(g, x, 5, 7 * sz, Blocks.GIRDER)
	# Panels: pod tops, the deck, and plates on the ring flank.
	for sx: int in [-1, 1]:
		for sz: int in [-1, 1]:
			_st_prop(g, 13 * sx, 3, 13 * sz, Blocks.PANEL)
	for sx: int in [-1, 1]:
		_st_prop(g, 2 * sx, 7, 0, Blocks.PANEL, Vector3i.UP, _st_yaw_towards(Vector3i.UP, Vector3(sx, 0, 0)))
	for deg: int in [20, 65, 115, 160, 200, 245, 295, 340]:
		var d := Vector3(cos(deg_to_rad(float(deg))), 0.0, sin(deg_to_rad(float(deg))))
		var n := Vector3i(signi(roundi(d.x)), 0, 0) if absf(d.x) > absf(d.z) else Vector3i(0, 0, signi(roundi(d.z)))
		var r := 21.0
		while r > 14.0:
			var placed := _st_prop(g, roundi(r * d.x), 0, roundi(r * d.z), Blocks.PANEL, n)
			if placed:
				break
			r -= 0.25


## Starter station: ring habitat with hub, four spokes, storage pods, processing deck with spire,
## three gun masts and a dock gantry. About 47 x 30 x 38 m at 1 m voxels. Centre cell = CORE.
## Function lives in stamped modules (docs/plan-build-2.md): one STORAGE (4 units), one REFINERY tower
## (2), one ASSEMBLER (1), two SHIPYARD frames on the dock (2) and five TURRET mounts with clear sky.
## Returns {"grid", "voxel_size": 1.0, "cockpit": Vector3.ZERO}.
static func station() -> Dictionary:
	var g := VoxelGrid.new(ST_SX, ST_SY, ST_SZ)
	var rr := ST_RING_R

	# Ring: 5 wide x 3 tall tube. Accent lights run along both top edges, windows on both flanks.
	for x in range(-20, 21):
		for z in range(-20, 21):
			var r := sqrt(float(x * x + z * z))
			var d := r - rr
			if absf(d) > 2.6:
				continue
			var seg := int(floorf((atan2(float(z), float(x)) + PI) / TAU * 48.0))
			for y in range(-1, 2):
				var id := Blocks.HULL
				if y != 0 and absf(d) > 1.6:
					id = Blocks.ACCENT if seg % 4 != 3 else Blocks.ARMOR
				elif y != 0 and absf(d) < 0.7:
					id = Blocks.ARMOR if seg % 6 < 3 else Blocks.HULL
				elif y == 0 and absf(d) > 1.6 and seg % 3 == 0:
					id = Blocks.GLASS
				elif y == -1:
					id = Blocks.S_HULL
				_st(g, x, y, z, id)

	# Hub: drum with an armoured rim, glass belt and two accent bands.
	for x in range(-7, 8):
		for z in range(-7, 8):
			var r := sqrt(float(x * x + z * z))
			if r > 6.6:
				continue
			var seg := int(floorf((atan2(float(z), float(x)) + PI) / TAU * 32.0))
			for y in range(-4, 5):
				var id := Blocks.HULL
				var edge := r > 5.6
				if edge and absi(y) == 4:
					id = Blocks.ARMOR
				elif edge and y == 0 and seg % 2 == 0:
					id = Blocks.GLASS
				elif edge and absi(y) == 2 and seg % 4 != 3:
					id = Blocks.ACCENT
				_st(g, x, y, z, id)

	# Four spokes from hub to ring, accent line along the top.
	for a in range(6, 16):
		for p in range(-1, 2):
			for y in range(-1, 2):
				var id := Blocks.HULL
				if p == 0 and y == 1 and a % 3 != 0:
					id = Blocks.ACCENT
				elif y != 0 and absi(p) == 1:
					id = Blocks.ARMOR if a % 4 == 0 else Blocks.HULL
				_st(g, a, y, p, id)
				_st(g, -a, y, p, id)
				_st(g, p, y, a, id)
				_st(g, p, y, -a, id)

	# Storage pods on the diagonals, overlapping the ring. One of them carries the STORAGE module on top.
	for sx: int in [-1, 1]:
		for sz: int in [-1, 1]:
			var cx: int = 13 * sx
			var cz: int = 13 * sz
			for dx in range(-1, 2):
				for dz in range(-1, 2):
					for y in range(-2, 3):
						var id := Blocks.HULL
						if absi(dx) == 1 and absi(dz) == 1 and absi(y) == 2:
							id = Blocks.ARMOR
						elif absi(y) == 2:
							id = Blocks.ARMOR
						elif y == 0 and (absi(dx) == 1) != (absi(dz) == 1):
							id = Blocks.ACCENT
						_st(g, cx + dx, y, cz + dz, id)
			if sx == -1 and sz == 1:
				_st_module(g, cx, 3, cz, Blocks.STORAGE)

	# Processing deck on top of the hub: a refinery tower and the assembler, beacon spire above.
	for x in range(-4, 5):
		for z in range(-4, 5):
			var r := sqrt(float(x * x + z * z))
			if r > 4.2:
				continue
			_st(g, x, 5, z, Blocks.ARMOR if r > 3.2 else Blocks.HULL)
			_st(g, x, 6, z, Blocks.HULL)
	_st_module(g, 0, 7, -3, Blocks.REFINERY)
	_st_module(g, 0, 7, 3, Blocks.ASSEMBLER)
	# Amber beacon lights on the deck.
	for k: int in [-1, 1]:
		_st_paint(g, -3, 7, k, Blocks.LIGHT, PAINT_AMBER)
		_st_paint(g, 3, 7, k, Blocks.LIGHT, PAINT_AMBER)
	_st_box(g, Vector3i(-1, 7, -1), Vector3i(1, 9, 1), Blocks.HULL)
	for y in range(10, 17):
		_st(g, 0, y, 0, Blocks.HULL)
	_st_paint(g, 0, 17, 0, Blocks.ACCENT, PAINT_AMBER)
	_st_paint(g, 0, 16, 0, Blocks.ACCENT, PAINT_AMBER)
	# Radar mast: two short arms at different heights and directions, accent tips.
	for k in range(-2, 3):
		_st(g, k, 12, 0, Blocks.ACCENT if absi(k) == 2 else Blocks.HULL)
		_st(g, 0, 14, k, Blocks.ACCENT if absi(k) == 2 else Blocks.HULL)
	# Lower spire.
	_st_box(g, Vector3i(-1, -7, -1), Vector3i(1, -5, 1), Blocks.HULL)
	for y in range(-12, -7):
		_st(g, 0, y, 0, Blocks.HULL)
	_st(g, 0, -12, 0, Blocks.ACCENT)
	_st(g, 0, -11, 0, Blocks.ACCENT)

	# Gun masts: a post with the TURRET module on top, nothing above it.
	for sz: int in [-1, 1]:
		var z: int = 16 * sz
		for dx in range(-1, 2):
			for dz in range(-1, 2):
				_st(g, dx, 2, z + dz, Blocks.ARMOR)
		_st(g, 0, 3, z, Blocks.HULL)
		_st(g, 0, 4, z, Blocks.HULL)
		_st(g, 1, 3, z, Blocks.ACCENT)
		_st(g, -1, 3, z, Blocks.ACCENT)
		_st_module(g, 0, 5, z, Blocks.TURRET)
	# Third mast on the -x side of the ring, opposite the dock.
	for dx in range(-1, 2):
		for dz in range(-1, 2):
			_st(g, -16 + dx, 2, dz, Blocks.ARMOR)
	_st(g, -16, 3, 0, Blocks.HULL)
	_st(g, -16, 4, 0, Blocks.HULL)
	_st(g, -16, 3, 1, Blocks.ACCENT)
	_st(g, -16, 3, -1, Blocks.ACCENT)
	_st_module(g, -16, 5, 0, Blocks.TURRET)

	# Dock gantry on the +x side: open box frame, two shipyard frames on the far top corners.
	var x0 := 17
	var x1 := 28
	var zw := 7
	var yh := 4
	for zs: int in [-1, 1]:
		var z: int = zw * zs
		for y in range(-yh, yh + 1):
			_st(g, x0, y, z, Blocks.HULL)
			_st(g, x1, y, z, Blocks.HULL)
		for x in range(x0, x1 + 1):
			var edge_id := Blocks.ACCENT if (x - x0) % 3 == 1 else Blocks.HULL
			_st(g, x, -yh, z, Blocks.HULL)
			_st(g, x, yh, z, edge_id)
			_st(g, x, 0, z, Blocks.ARMOR if x % 2 == 0 else Blocks.HULL)
	for z in range(-zw, zw + 1):
		_st(g, x1, yh, z, Blocks.ACCENT if absi(z) % 3 == 0 else Blocks.HULL)
		_st(g, x1, -yh, z, Blocks.HULL)
		_st(g, x0, -yh, z, Blocks.HULL)
	# Floor lattice with guide lights, so the bay reads as a landing pad.
	for x in range(x0, x1 + 1):
		for z in range(-zw + 1, zw):
			if absi(z) >= zw - 2 or absi(z) == 3:
				_st(g, x, -yh, z, Blocks.S_HULL)
			else:
				_st(g, x, -yh, z, Blocks.HULL)
		if x % 2 == 0:
			_st_paint(g, x, -yh, 0, Blocks.ACCENT, PAINT_SKY)
		else:
			_st(g, x, -yh, 0, Blocks.HULL)
	for zs: int in [-1, 1]:
		_st_module(g, x1 - 2, yh + 1, (zw - 2) * zs, Blocks.SHIPYARD)
		# Turrets on the near corners guard the dock.
		_st_module(g, x0, yh + 1, zw * zs, Blocks.TURRET)

	# Core in the middle of the hub.
	_st_box(g, Vector3i(-1, -1, -1), Vector3i(1, 1, 1), Blocks.CORE)
	_st_decor(g)
	return {"grid": g, "voxel_size": 1.0, "cockpit": Vector3.ZERO}

