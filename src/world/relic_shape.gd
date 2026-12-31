class_name RelicShape
extends RefCounted
## The five relics as grids of large blocks (docs/plan-sandbox-9-signals.md), with the three spots at which each tells its
## story and the three log lines. Dead things: no lamps but the Choir's dim core, holes in the plating, ribs behind them.
## The same for every save.
##
## Drawn with the `Draft` of `WorkShape`, in cells around the middle, y up. Each relic is one body. Plating is unpainted: in
## the player's kit that is a plain cold grey, which is what the body should wear.

const COUNT := 5
const ARK := 0
const YARD := 1
const CHOIR := 2
const ANVIL := 3
const GATE := 4
## The kit whose unpainted plating is the relics' grey.
const KIT := 1
## What each relic says, in the order of its spots.
const LINES: Array = [
	["Boat racks stripped in good order. The last four boats never left. Their hatches are latched from outside.",
			"The keel did not fail in one blow. Someone welded this crack eleven times, and dated every weld.",
			"The garden lamps were turned off by hand, row by row. The seed vault under the dome is open and empty."],
	["Shift board, last entry: the rock moved a hand's width again. Nobody asked for leave.",
			"The cranes stopped mid lift; later one came down. Somebody's lunch tin is still clamped to the other gantry rail.",
			"Hull twelve, plated to the midships frame. Chalked beside it: finish her first, then we go."],
	["The survey boat still holds its line. Its log, day 40: we have stopped arguing about what this is.",
			"Each pillar answers on its own note. The crew gave them names. Only eleven are written down.",
			"The light in the middle has not dimmed in any record. The last entry reads: it was waiting before us."],
	["Gun crews slept at their mounts for a week. The bunks beside the rails are still made.",
			"The rock was seen nineteen hours out. The order to leave was sent at hour eighteen.",
			"One door in the cut is barred from inside. Scratched on it: tell them the guns never stopped."],
	["Builder's mark on the ring: gate one, of one. Under it, in another hand: so far.",
			"The far side was not blown off. The bolts were drawn, one by one, from this side.",
			"The dial is still set. Beside it, a photograph and a note: if it opens, we went."],
]
## Small ribs per relic, [a cell of a piece that nothing holds, a cell beside it that stands]: without them the piece is
## drawn and then left out.
const RIBS: Array = [
	[[Vector3i(20, -9, -14), Vector3i(20, -8, -15)], [Vector3i(-27, -15, -3), Vector3i(-27, -15, -5)],
		[Vector3i(17, 2, -17), Vector3i(17, 2, -15)], [Vector3i(-31, -6, -10), Vector3i(-31, -6, -8)],
		[Vector3i(-22, -12, 22), Vector3i(-22, -14, 22)], [Vector3i(-23, -12, 23), Vector3i(-23, -14, 22)],
		[Vector3i(67, 24, 0), Vector3i(68, 23, 0)], [Vector3i(17, 7, -15), Vector3i(17, 6, -16)],
		[Vector3i(14, 4, -17), Vector3i(14, 4, -15)], [Vector3i(-26, -5, -7), Vector3i(-25, -5, -8)],
		[Vector3i(-25, -22, 15), Vector3i(-26, -22, 16)]],
	[],
	[[Vector3i(-8, -6, 7), Vector3i(-8, -7, 6)], [Vector3i(-6, -7, -9), Vector3i(-6, -8, -8)],
		[Vector3i(27, -2, -47), Vector3i(27, -3, -48)], [Vector3i(2, 5, 54), Vector3i(2, 4, 55)],
		[Vector3i(54, -6, -3), Vector3i(55, -6, -4)], [Vector3i(-28, -8, 46), Vector3i(-28, -9, 47)],
		[Vector3i(-47, 0, 28), Vector3i(-48, -1, 28)]],
	[[Vector3i(29, -26, -12), Vector3i(28, -27, -12)], [Vector3i(24, 28, 3), Vector3i(24, 28, 1)],
		[Vector3i(-13, -22, 14), Vector3i(-13, -21, 13)], [Vector3i(36, 1, 7), Vector3i(36, 1, 5)]],
	[[Vector3i(-77, -7, -10), Vector3i(-76, -6, -10)], [Vector3i(-56, 54, -10), Vector3i(-54, 54, -10)],
		[Vector3i(-55, 53, -10), Vector3i(-54, 52, -10)], [Vector3i(23, 68, 0), Vector3i(23, 66, 0)],
		[Vector3i(-56, 45, 0), Vector3i(-54, 46, 0)], [Vector3i(-72, 22, 0), Vector3i(-71, 23, 0)],
		[Vector3i(-63, -41, 0), Vector3i(-64, -40, 0)], [Vector3i(22, -71, 0), Vector3i(21, -72, 0)]],
]
const SALT := 0x2E11C5
const STAGE := WorkShape.FRAME
const DARK := WorkShape.DARK
const YELLOW := WorkShape.YELLOW
## The Anvil: where the cut runs, the foot the halves turn about, and how far each leans out.
const ANVIL_CUT := 2.0
const ANVIL_FOOT := -26.0
const ANVIL_LEAN := 16.0
## Its turrets: [side, seat on the half, way out of the face, way of the barrels, their length, what bends them].
const ANVIL_GUNS: Array = [
	[-1, Vector3(-19, 40, 0), Vector3.UP, Vector3(-1, 0.45, 0.15), 22.0, Vector3.ZERO],
	[1, Vector3(19, 40, 0), Vector3.UP, Vector3(1, 0.3, -0.2), 21.0, Vector3(0, 0.8, 0.3)],
	[-1, Vector3(-27, 20, -8), Vector3.LEFT, Vector3(-1, 0, -0.1), 20.0, Vector3.ZERO],
	[-1, Vector3(-27, -4, 8), Vector3.LEFT, Vector3(-1, 0.05, 0.1), 19.0, Vector3(0, -0.9, 0)],
	[1, Vector3(27, 20, 8), Vector3.RIGHT, Vector3(1, 0, 0.1), 20.0, Vector3.ZERO],
	[1, Vector3(27, -4, -8), Vector3.RIGHT, Vector3(1, 0, -0.1), 19.0, Vector3.ZERO],
	[-1, Vector3(-19, 22, 17), Vector3.BACK, Vector3(-0.5, 0.1, 1), 17.0, Vector3.ZERO],
	[1, Vector3(18, 5, 17), Vector3.BACK, Vector3(0.5, 0, 1), 17.0, Vector3(0.4, -0.7, 0)],
	[-1, Vector3(-18, 5, -17), Vector3.FORWARD, Vector3(-0.5, 0, -1), 16.0, Vector3.ZERO],
	[1, Vector3(19, 22, -17), Vector3.FORWARD, Vector3(0.5, 0.1, -1), 17.0, Vector3.ZERO],
]
## The crane of the yard that came down: its bridge, from end to end across the hull.
const FALLEN_FROM := Vector3(2, 10, -15)
const FALLEN_TO := Vector3(38, -5, 16)
## How far a spot stands from the nearest steel, in cells: the ship (40 m) fits with room to spare.
const SPOT_CELLS := 12.5
const FACES: Array[Vector3i] = [Vector3i.LEFT, Vector3i.RIGHT, Vector3i.DOWN, Vector3i.UP, Vector3i.FORWARD, Vector3i.BACK]
## Half the ways over an edge; the others are these seen from the far cell.
const EDGES: Array[Vector3i] = [Vector3i(1, 1, 0), Vector3i(1, -1, 0), Vector3i(1, 0, 1), Vector3i(1, 0, -1), Vector3i(0, 1, 1),
		Vector3i(0, 1, -1)]

class Relic:
	extends WorkShape.Plan
	## Three points in metres from the middle of the grid, in the order of the log lines; the third is the heart.
	var spots: Array[Vector3] = []


static var _plans: Dictionary = {}


## The plan of a relic, made once. Safe on a worker as long as nobody asks for the same one at the same time.
static func plan(index: int) -> Relic:
	if not _plans.has(index):
		_plans[index] = _make(index)
	return _plans[index] as Relic


static func _make(index: int) -> Relic:
	var anchors: Array[Array] = []
	var d := _draw(index, anchors)
	var flat := WorkShape._finish("relic_%d" % index, d, Vector3.INF)
	var out := Relic.new()
	out.kind = flat.kind
	out.grid = flat.grid
	out.order = flat.order
	out.stage_end = flat.stage_end
	out.radius_m = flat.radius_m
	var lo := Vector3i.MAX
	for p: Vector3i in d.cells:
		lo = lo.min(p)
	var g := out.grid
	var mid := Vector3(lo) + Vector3(g.sx, g.sy, g.sz) * 0.5
	var near := _buckets(d)
	for a: Array in anchors:
		var at := _spot(near, a[0] as Vector3, (a[1] as Vector3).normalized())
		out.spots.append((at - mid) * WorkShape.VOXEL_M)
	return out


## The drawing; `anchors` receives for each spot [a point on the part it belongs to, the way out from there].
static func _draw(index: int, anchors: Array[Array] = []) -> WorkShape.Draft:
	var d := WorkShape.Draft.new()
	var rng := Galaxy.make_rng(Galaxy.mix(SALT, index))
	var noise := FastNoiseLite.new()
	noise.seed = int(rng.randi() & 0x7FFFFFF)
	noise.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	noise.frequency = 0.065
	match index:
		ARK:
			_ark(d, rng, noise, anchors)
		YARD:
			_yard(d, rng, noise, anchors)
		CHOIR:
			_choir(d, rng, noise, anchors)
		ANVIL:
			_anvil(d, rng, noise, anchors)
		GATE:
			_gate(d, rng, noise, anchors)
	for rib: Array in RIBS[index]:
		_rib(d, rib[0] as Vector3i, rib[1] as Vector3i)
	return d


## The cells between `a` and `b`, one way at a time, in what `a` is made of.
static func _rib(d: WorkShape.Draft, a: Vector3i, b: Vector3i) -> void:
	var v := d.cells[a] as int
	var at := a
	for axis in 3:
		while at[axis] != b[axis]:
			at[axis] += signi(b[axis] - at[axis])
			d.put(at, STAGE, v & 0xFF, (v >> 8) & 0xFF)


# --- spots ----------------------------------------------------------------------------------------

## Cell middles by blocks of 8 cells, for the distance to the steel.
static func _buckets(d: WorkShape.Draft) -> Dictionary:
	var out := {}
	for p: Vector3i in d.cells:
		var key := Vector3i((Vector3(p) / 8.0).floor())
		if not out.has(key):
			out[key] = []
		(out[key] as Array).append(Vector3(p) + Vector3.ONE * 0.5)
	return out


## Distance in cells to the nearest cell, no further than 16.
static func _steel(near: Dictionary, at: Vector3) -> float:
	var best := 256.0
	var mid := Vector3i((at / 8.0).floor())
	for z in range(-2, 3):
		for y in range(-2, 3):
			for x in range(-2, 3):
				var key := mid + Vector3i(x, y, z)
				if not near.has(key):
					continue
				var corner := Vector3(key) * 8.0
				if at.distance_squared_to(at.clamp(corner, corner + Vector3.ONE * 8.0)) >= best:
					continue
				for c: Vector3 in near[key]:
					best = minf(best, at.distance_squared_to(c))
	return sqrt(best)


## Comes in along `out` towards `anchor` and stops SPOT_CELLS from the steel: everything behind is free.
static func _spot(near: Dictionary, anchor: Vector3, out: Vector3) -> Vector3:
	var t := 16.0
	while _steel(near, anchor + out * t) < 16.0:
		t += 8.0
	while true:
		var gap := _steel(near, anchor + out * t) - SPOT_CELLS
		if gap <= 0.0:
			break
		t -= maxf(gap, 0.25)
		if t < -60.0:
			break
	return anchor + out * t


# --- pieces ---------------------------------------------------------------------------------------

static func _put(d: WorkShape.Draft, at: Vector3, id: int = Blocks.HULL, paint: int = 0) -> void:
	d.put(Vector3i(at.floor()), STAGE, id, paint)


## Changes what is drawn there; nothing where nothing is.
static func _mark(d: WorkShape.Draft, at: Vector3, id: int, paint: int = 0) -> void:
	var p := Vector3i(at.floor())
	if d.cells.has(p):
		d.set_cell(p, STAGE, id, paint)


static func _bar(d: WorkShape.Draft, a: Vector3, b: Vector3, w: int = 1, id: int = Blocks.HULL, paint: int = 0) -> void:
	d.line(a, b, STAGE, paint, w, id)


static func _ring(d: WorkShape.Draft, pts: PackedVector3Array, w: int = 1, id: int = Blocks.HULL, paint: int = 0) -> void:
	for k in pts.size():
		_bar(d, pts[k], pts[(k + 1) % pts.size()], w, id, paint)


## Plating between four corners (a, b along one edge, c, e along the other, in order), torn where the noise is above
## `tear` and darker in patches.
static func _quad(d: WorkShape.Draft, noise: FastNoiseLite, a: Vector3, b: Vector3, c: Vector3, e: Vector3,
		tear: float = 0.42, id: int = Blocks.HULL, paint: int = 0) -> void:
	var nu := ceili(maxf(a.distance_to(b), e.distance_to(c)) * 1.35) + 1
	var nv := ceili(maxf(a.distance_to(e), b.distance_to(c)) * 1.35) + 1
	for j in nv + 1:
		var l := a.lerp(e, float(j) / nv)
		var r := b.lerp(c, float(j) / nv)
		for i in nu + 1:
			var p := l.lerp(r, float(i) / nu)
			if noise.get_noise_3dv(p) > tear:
				continue
			_put(d, p, _plate(noise, p, id), paint)


## Plate blocks of a few cells, now and then a heavier one.
static func _plate(noise: FastNoiseLite, p: Vector3, id: int) -> int:
	if id == Blocks.HULL and noise.get_noise_3dv(Vector3((p / 5.0).floor()) * 37.0) > 0.45:
		return Blocks.ARMOR
	return id


## The six faces of a solid with eight corners: 0..3 the near end going round, 4..7 the far end in the same order.
static func _hexa(d: WorkShape.Draft, noise: FastNoiseLite, c: Array[Vector3], tear: float = 0.42, id: int = Blocks.HULL,
		paint: int = 0) -> void:
	for f: Array in [[0, 1, 2, 3], [4, 5, 6, 7], [0, 1, 5, 4], [1, 2, 6, 5], [2, 3, 7, 6], [3, 0, 4, 7]]:
		_quad(d, noise, c[f[0] as int], c[f[1] as int], c[f[2] as int], c[f[3] as int], tear, id, paint)


## The eight corners of a box.
static func _box_corners(lo: Vector3, hi: Vector3) -> Array[Vector3]:
	return [Vector3(lo.x, lo.y, lo.z), Vector3(hi.x, lo.y, lo.z), Vector3(hi.x, hi.y, lo.z), Vector3(lo.x, hi.y, lo.z),
			Vector3(lo.x, lo.y, hi.z), Vector3(hi.x, lo.y, hi.z), Vector3(hi.x, hi.y, hi.z), Vector3(lo.x, hi.y, hi.z)]


## A small craft of `size` cells, the measure for everything else: hull, a dark glass nose, two engine blocks aft.
static func _boat(d: WorkShape.Draft, at: Vector3, size: Vector3i = Vector3i(6, 2, 3), paint: int = 0) -> void:
	d.box(at, size, STAGE, Blocks.HULL, paint)
	var a := WorkShape.Draft.corner(at, size)
	for z in size.z:
		d.set_cell(a + Vector3i(size.x - 1, size.y - 1, z), STAGE, Blocks.GLASS)
	for z: int in [0, size.z - 1]:
		d.put(a + Vector3i(-1, 0, z), STAGE, Blocks.ARMOR, DARK)


## A rock: a lumpy shell around `at`, radii `r`.
static func _rock(d: WorkShape.Draft, noise: FastNoiseLite, at: Vector3, r: Vector3, rough: float = 0.45) -> void:
	var big := maxf(r.x, maxf(r.y, r.z))
	var rows := ceili(PI * big * 1.7)
	for j in rows + 1:
		var lat := PI * j / rows - PI * 0.5
		var n := maxi(ceili(TAU * big * cos(lat) * 1.7), 1)
		for i in n:
			var lon := TAU * i / n
			var u := Vector3(cos(lat) * cos(lon), sin(lat), cos(lat) * sin(lon))
			# broad lumps, and facets stepped on them
			var k := 1.0 + rough * noise.get_noise_3dv(u * 17.0 + at) + rough * 0.3 * noise.get_noise_3dv(u * 45.0)
			var p := u * r * k
			var id := Blocks.IRON if noise.get_noise_3dv(u * 50.0 - at) > 0.45 else Blocks.ROCK
			_put(d, at + p, id)


## One great rock out of several lumps (`balls`: [middle, radii]): only its skin, a cell thick, and what was drawn inside
## it is swallowed.
static func _mass(d: WorkShape.Draft, noise: FastNoiseLite, balls: Array, rough: float = 0.3) -> void:
	var inside := {}
	for ball: Array in balls:
		var at := ball[0] as Vector3
		var r := ball[1] as Vector3
		var from := Vector3i((at - r * (1.0 + rough)).floor())
		var to := Vector3i((at + r * (1.0 + rough)).floor())
		for z in range(from.z, to.z + 1):
			for y in range(from.y, to.y + 1):
				for x in range(from.x, to.x + 1):
					var p := Vector3i(x, y, z)
					var q := (Vector3(p) + Vector3.ONE * 0.5 - at) / r
					var far := q.length()
					if far > 1.0 + rough or inside.has(p):
						continue
					if far > 1.0 - rough:
						var u := q / far
						# broad lumps, and facets stepped on them
						if far > 1.0 + rough * (noise.get_noise_3dv(u * 17.0 + at) + 0.4 * noise.get_noise_3dv(u * 45.0)):
							continue
					inside[p] = true
	# the skin is what lies open over a face
	var skin := {}
	for p: Vector3i in inside:
		for o: Vector3i in FACES:
			if not inside.has(p + o):
				skin[p] = true
				break
	# where two of it meet over an edge only, one cell more: so it hangs together by its faces
	for p: Vector3i in skin.keys():
		for o: Vector3i in EDGES:
			if not skin.has(p + o):
				continue
			var first := p + (Vector3i(o.x, 0, 0) if o.x != 0 else Vector3i(0, o.y, 0))
			var second := p + o - (first - p)
			if not skin.has(first) and not skin.has(second):
				if inside.has(first):
					skin[first] = true
				elif inside.has(second):
					skin[second] = true
	for p: Vector3i in inside:
		if not skin.has(p):
			d.cells.erase(p)
			continue
		var id := Blocks.IRON if noise.get_noise_3dv(Vector3(p) * 2.3) > 0.45 else Blocks.ROCK
		d.set_cell(p, STAGE, id)


# --- the long ark ---------------------------------------------------------------------------------

## A colony ship 600 m long, broken in two: an eight-cornered hull with decks behind the break, ribs that stand bare, the
## keel that still holds the halves, boat racks along both flanks, engines aft and a dark garden dome over the bow.
static func _ark(d: WorkShape.Draft, rng: RandomNumberGenerator, noise: FastNoiseLite, anchors: Array[Array]) -> void:
	var fore := Transform3D(Basis.IDENTITY, Vector3(3, 0, 0))
	var aft := Transform3D(Basis(Vector3.UP, deg_to_rad(13.0)), Vector3(-10, -9, 3))
	# the dome first: its floor cuts the hull
	var dome := fore * Vector3(52, 13, 0)
	_ark_dome(d, rng, noise, fore, 17.0)
	_ark_half(d, rng, noise, fore, 8.0, 66.0, -1.0)
	_ark_half(d, rng, noise, aft, -66.0, -9.0, 1.0)
	# the prow: a blunt wedge under the dome
	var nose: Array[Vector3] = []
	for c in _box_corners(Vector3(66, -8, -10), Vector3(75, 7, 10)):
		if c.x > 70.0:
			c = Vector3(c.x, c.y * 0.35 - 2.0, c.z * 0.3)
		nose.append(fore * c)
	_hexa(d, noise, nose, 0.5, Blocks.ARMOR)
	# the stern: engine house and four bells
	var house: Array[Vector3] = []
	for c in _box_corners(Vector3(-73, -12, -15), Vector3(-65, 12, 15)):
		house.append(aft * c)
	_hexa(d, noise, house, 0.45, Blocks.ARMOR)
	for off: Vector2 in [Vector2(7, 8), Vector2(7, -8), Vector2(-7, 8), Vector2(-7, -8)]:
		for k in 11:
			var r := 3.5 + k * 0.38
			var x := -73.0 - k
			var n := ceili(TAU * r * 2.0)
			for i in n:
				var a := TAU * i / n
				_put(d, aft * Vector3(x, off.x + sin(a) * r, off.y + cos(a) * r), Blocks.ARMOR if k in [0, 5, 10] else Blocks.HULL,
						DARK if k > 8 else 0)
		_bar(d, aft * Vector3(-73, off.x, off.y), aft * Vector3(-77, off.x, off.y), 2, Blocks.ARMOR, DARK)
		_bar(d, aft * Vector3(-76, off.x - 4, off.y), aft * Vector3(-76, off.x + 4, off.y), 1, Blocks.HULL, DARK)
		_bar(d, aft * Vector3(-76, off.x, off.y - 4), aft * Vector3(-76, off.x, off.y + 4), 1, Blocks.HULL, DARK)
	# the keel holds: bent, and patched over and over where it cracked
	var keel: Array[Vector3] = [aft * Vector3(-10, -17, 0), Vector3(-3, -24, 1), Vector3(4, -18, 0), fore * Vector3(9, -17, 0)]
	for k in keel.size() - 1:
		_bar(d, keel[k], keel[k + 1], 2, Blocks.ARMOR)
	for k in 11:
		var p := keel[1].lerp(keel[2], k / 10.0)
		d.shell(p, Vector3i(1, 5, 5), STAGE, Blocks.HULL, DARK if k % 3 == 0 else 0)
	# torn cables across the gap, sagging
	for pair: Array in [[Vector3(-10, 8, 12), Vector3(9, 5, 14)], [Vector3(-10, 0, -14), Vector3(9, 9, -11)],
			[Vector3(-10, -10, 10), Vector3(9, -10, 6)]]:
		var a := aft * (pair[0] as Vector3)
		var b := fore * (pair[1] as Vector3)
		var m := a.lerp(b, 0.5) + Vector3(0, -5, 0)
		_bar(d, a, m, 1, Blocks.HULL, DARK)
		_bar(d, m, b, 1, Blocks.HULL, DARK)
	# pieces of deck plating still caught on the cables
	_boat(d, aft * Vector3(-52, 17, 0), Vector3i(5, 2, 3))
	_bar(d, aft * Vector3(-52, 14, 0), aft * Vector3(-52, 17, 0), 1, Blocks.HULL, DARK)
	anchors.append([aft * Vector3(-40, -2, 17), aft.basis * Vector3(-0.2, 0.1, 1.0)])
	anchors.append([Vector3(0, -16, 0), Vector3(0.05, 0.25, 1.0)])
	anchors.append([dome + Vector3(3, 2, 6), Vector3(0.35, 0.5, 0.8)])


## The radius of the hull at `x`: full amidships, drawn in towards bow and stern.
static func _ark_r(x: float) -> float:
	if x > 40.0:
		return 14.5 - (x - 40.0) * 0.17
	if x < -50.0:
		return 14.5 - (-50.0 - x) * 0.16
	return 14.5


## One eight-cornered point of the hull's section: `k` in 0..8 going round.
static func _ark_at(x: float, k: float, grow: float = 0.0) -> Vector3:
	var a := TAU * (k + 0.5) / 8.0
	var r := _ark_r(x) + grow
	return Vector3(x, sin(a) * r, cos(a) * r * 1.18)


## Plating, ribs, stringers, decks, windows and boat racks of one half from `x0` to `x1`; `broken` is the sign of the end
## at which it was torn off (-1: at x0, +1: at x1).
static func _ark_half(d: WorkShape.Draft, rng: RandomNumberGenerator, noise: FastNoiseLite, xf: Transform3D, x0: float,
		x1: float, broken: float) -> void:
	var torn := x0 if broken < 0.0 else x1
	var inward := -broken
	# plating: its edge at the break is ragged, strake by strake
	for face in 8:
		var n := 17
		for i in n:
			var k := face + float(i) / n
			var back := 3.0 + 22.0 * absf(noise.get_noise_1d(k * 37.0 + torn))
			var from := torn + inward * back if broken < 0.0 else x0
			var to := torn + inward * back if broken > 0.0 else x1
			var x := from
			while x <= to:
				var p := xf * _ark_at(x, k)
				var tear := noise.get_noise_3dv(p * 1.1)
				if tear < 0.36:
					_put(d, p, _plate(noise, p, Blocks.HULL), DARK if tear > 0.34 else 0)
				x += 0.7
	# a belt of armour every so often, standing proud
	var x := ceilf(x0 / 17.0) * 17.0
	while x <= x1:
		if absf(x - torn) > 16.0:
			var pts := PackedVector3Array()
			for k in 8:
				pts.append(xf * _ark_at(x, k, 1.4))
			_ring(d, pts, 1, Blocks.ARMOR)
		x += 17.0
	# ribs: two cells deep, bare at the break
	x = x0
	while x <= x1:
		for depth: float in [-0.9, -2.0]:
			var pts := PackedVector3Array()
			for k in 8:
				pts.append(xf * _ark_at(x, k, depth))
			for k in 8:
				# some ribs at the break lost their crown
				if absf(x - torn) < 5.0 and rng.randf() < 0.3:
					continue
				_bar(d, pts[k], pts[(k + 1) % 8], 1, Blocks.ARMOR, DARK if depth < -1.5 else 0)
		x += 6.0
	# stringers run on past the break, each torn at its own length
	for k in 8:
		var past := rng.randf_range(0.0, 7.0)
		var a := x0 - (past if broken < 0.0 else 0.0)
		var b := x1 + (past if broken > 0.0 else 0.0)
		_bar(d, xf * _ark_at(a, k, -1.0), xf * _ark_at(b, k, -1.0))
		_bar(d, xf * _ark_at(torn, k, -1.0), xf * _ark_at(torn - inward * past, k + rng.randf_range(-0.4, 0.4), rng.randf_range(-1.0, 3.0)))
	# decks, seen into from the break, and the bulkhead far in
	for y: float in [-6.0, 4.0]:
		var deep := rng.randf_range(16.0, 24.0)
		var half := _ark_r(torn) * 1.18 * (0.95 if y < 4.0 else 0.8)
		for z in range(int(-half), int(half) + 1):
			var ragged := 2.0 + 9.0 * absf(noise.get_noise_2d(z * 3.0, y * 5.0 + torn))
			var t := ragged
			while t < deep:
				var p := xf * Vector3(torn + inward * t, y, z + 0.5)
				if noise.get_noise_3dv(p * 0.9) < 0.3:
					_put(d, p, Blocks.HULL, DARK if posmod(int(t), 7) == 0 else 0)
				t += 0.8
		for z: float in [-9.0, 0.0, 9.0]:
			_bar(d, xf * Vector3(torn + inward * 8.0, y, z), xf * Vector3(torn + inward * 8.0, y + 6.0, z), 1, Blocks.ARMOR, DARK)
	var wall := torn + inward * 25.0
	for y in range(-12, 13):
		for z in range(-15, 16):
			if absf(y) + absf(z) / 1.18 < 18.0:
				if noise.get_noise_2d(y * 2.0, z * 2.0 + torn) < 0.25:
					_put(d, xf * Vector3(wall, y + 0.5, z + 0.5), Blocks.HULL, DARK)
	# rows of windows along both flanks: the measure of the thing
	for side: float in [-1.0, 1.0]:
		for y: float in [-3.5, 1.5, 4.5]:
			x = x0 + 4.0
			while x < x1 - 2.0:
				if posmod(int(x), 4) < 2:
					var flank := _ark_r(x) * 1.18 * cos(TAU / 16.0)
					for dz: float in [-0.5, 0.0, 0.5]:
						_mark(d, xf * Vector3(x, y, side * (flank + dz)), Blocks.GLASS)
				x += 1.0
	# boat racks under the windows: most are empty
	for side: float in [-1.0, 1.0]:
		var n := 0
		x = x0 + (18.0 if broken < 0.0 else 7.0)
		while x < x1 - (6.0 if broken < 0.0 else 16.0):
			var z := side * (_ark_r(x) * 1.18 + 2.0)
			for dx: float in [-3.0, 3.0]:
				_bar(d, xf * Vector3(x + dx, -5, z - side * 3.0), xf * Vector3(x + dx, -10, z + side * 1.5), 1, Blocks.ARMOR)
				_bar(d, xf * Vector3(x + dx, -10, z - side * 3.0), xf * Vector3(x + dx, -10, z + side * 1.5), 1, Blocks.ARMOR)
			_bar(d, xf * Vector3(x - 3, -10, z + side * 1.5), xf * Vector3(x + 3, -10, z + side * 1.5), 1, Blocks.HULL, DARK)
			# four boats never left
			if broken > 0.0 and side > 0.0 and n % 2 == 0 or broken < 0.0 and side < 0.0 and n == 1:
				_boat(d, xf * Vector3(x, -8, z), Vector3i(6, 3, 3), 15)
				_bar(d, xf * Vector3(x, -10, z), xf * Vector3(x, -8, z), 1, Blocks.ARMOR)
			n += 1
			x += 8.0
	# the keel under this half, and a broken mast above it
	_bar(d, xf * Vector3(x0 + 1.0, -17, 0), xf * Vector3(x1 - 1.0, -17, 0), 2, Blocks.ARMOR)
	x = x0 + 3.0
	while x < x1:
		_bar(d, xf * Vector3(x, -17, 0), xf * Vector3(x, -_ark_r(x) * 0.92, 5), 1, Blocks.ARMOR)
		_bar(d, xf * Vector3(x, -17, 0), xf * Vector3(x, -_ark_r(x) * 0.92, -5), 1, Blocks.ARMOR)
		x += 9.0
	var foot := (x0 + x1) * 0.5 - 4.0
	var top := foot + rng.randf_range(-6.0, 3.0)
	_bar(d, xf * Vector3(foot, 13, 0), xf * Vector3(foot, 28, 0), 2)
	for y: float in [20.0, 26.0]:
		_bar(d, xf * Vector3(foot, y, -6), xf * Vector3(foot, y, 6))
	_bar(d, xf * Vector3(foot, 28, 0), xf * Vector3(top, 30, 9), 1, Blocks.HULL, DARK)


## The garden under glass: a dome wider than the hull, ribbed, most panes gone, dead trees on its floor.
static func _ark_dome(d: WorkShape.Draft, rng: RandomNumberGenerator, noise: FastNoiseLite, xf: Transform3D, r: float) -> void:
	var mid := Vector3(52, 13, 0)
	for j in 44:
		var lat := PI * 0.5 * j / 44.0
		var n := maxi(ceili(TAU * r * cos(lat) * 1.8), 1)
		for i in n:
			var lon := TAU * i / n
			var u := Vector3(cos(lat) * cos(lon), sin(lat), cos(lat) * sin(lon))
			var p := xf * (mid + u * r)
			var rib := fmod(lon + 0.01, TAU / 12.0) * cos(lat) * r < 1.6 or j % 14 < 2
			# one side of the dome is stove in: there one looks onto what grew
			var stove := u.dot(Vector3(0.35, 0.5, 0.8).normalized()) + 0.12 * noise.get_noise_3dv(p * 2.0)
			if stove > 0.8:
				continue
			if rib:
				_put(d, p, Blocks.ARMOR)
			elif stove < 0.62 and noise.get_noise_3dv(p * 1.4) < -0.1:
				_put(d, p, Blocks.GLASS)
	# the rim it sits on
	for k in 2:
		var n := ceili(TAU * (r + 2.0) * 1.5)
		for i in n:
			var a := TAU * i / n
			var u := Vector3(cos(a), 0, sin(a))
			_put(d, xf * (mid + u * (r + k * 0.8) + Vector3(0, -1, 0)), Blocks.ARMOR, DARK if k == 1 else 0)
			if k == 0 and i % 2 == 0:
				_put(d, xf * (mid + u * r + Vector3(0, -2, 0)), Blocks.HULL)
	# the floor, the paths across it, and what grew there
	for z in range(int(-r), int(r) + 1):
		for x in range(int(-r), int(r) + 1):
			if Vector2(x, z).length() < r:
				_put(d, xf * (mid + Vector3(x, -1.5, z)), Blocks.HULL, DARK if posmod(x, 8) > 1 and posmod(z, 8) > 1 else 0)
	for k in 26:
		var a := rng.randf() * TAU
		var rr := sqrt(rng.randf()) * (r - 4.0)
		var base := mid + Vector3(cos(a) * rr, -1, sin(a) * rr)
		var tall := rng.randf_range(3.0, 8.0)
		var tip := base + Vector3(rng.randf_range(-1, 1), tall, rng.randf_range(-1, 1))
		_bar(d, xf * base, xf * tip, 1, Blocks.HULL, 15)
		for b in 3:
			var from := base.lerp(tip, rng.randf_range(0.5, 1.0))
			_bar(d, xf * from, xf * (from + Vector3(rng.randf_range(-2.5, 2.5), rng.randf_range(0.5, 2.0), rng.randf_range(-2.5, 2.5))),
					1, Blocks.HULL, 15)
	# the trunk of the dome: it stands on the spine of the ship
	for a in 8:
		var u := Vector3(cos(TAU * a / 8.0), 0, sin(TAU * a / 8.0))
		_bar(d, xf * (mid + u * r * 0.9 + Vector3(0, -2, 0)), xf * (mid + u * 8.0 + Vector3(-2, -10, 0)), 2, Blocks.ARMOR)


# --- the drowned yard -----------------------------------------------------------------------------

## A ring yard that a rock has grown into: two rings of box girder, broken where the rock pushes, and on the slip inside
## them a hull half plated, two gantry cranes over it.
static func _yard(d: WorkShape.Draft, rng: RandomNumberGenerator, noise: FastNoiseLite, anchors: Array[Array]) -> void:
	const R := 54.0
	_yard_ring(d, rng, noise, R, -13.0, 3.0, 2.5, 62.0, 36.0)
	_yard_ring(d, rng, noise, R - 3.0, 17.0, 2.0, 2.0, 30.0, 62.0)
	for k in 9:
		var a := TAU * k / 9.0 + 0.2
		var u := Vector3(cos(a), sin(a), 0)
		if k == 1:
			# one brace gave way and hangs
			_bar(d, u * R + Vector3(0, 0, -13), u * (R - 9.0) + Vector3(0, -7, 4), 2, Blocks.ARMOR)
			continue
		_bar(d, u * R + Vector3(0, 0, -13), u * (R - 3.0) + Vector3(0, 0, 17), 2, Blocks.ARMOR)
		_bar(d, u * R + Vector3(0, 0, -13), u * (R - 3.0) + Vector3(0, 0, 2), 1)
	for step: Array in [[196.0, 3.0, 15.0], [316.0, 4.5, -12.0]]:
		var a := deg_to_rad(step[0] as float)
		var r := step[1] as float
		_rock(d, noise, Vector3(cos(a) * R, sin(a) * R, step[2] as float), Vector3(r, r * 0.8, r * 0.9), 0.6)
	_slip(d, rng, noise, R)
	# the rock: one great mass that has taken nearly half the ring into itself
	_mass(d, noise, [[Vector3(-31, -39, 0), Vector3(22.5, 19.5, 16.5)], [Vector3(-48, -11, -2), Vector3(10, 17.5, 10.5)],
			[Vector3(0, -49, 2), Vector3(20, 12, 12)], [Vector3(-46, 12, 1), Vector3(8, 10, 9)],
			[Vector3(23, -47, -5), Vector3(11, 9.5, 10.5)]], 0.14)
	anchors.append([Vector3(-30, -24, 14), Vector3(0.45, 0.35, 0.82)])
	anchors.append([Vector3(-16, 23, 0), Vector3(-0.15, 0.3, 0.95)])
	anchors.append([Vector3(20, -2, 8), Vector3(0.3, 0.1, 1.0)])


## A ring of box girder in the plane z = `z`, `hw` wide radially and `hz` deep to each side, missing `gap` degrees from
## `from`: chords, frames, a diagonal per bay, plating on part of it, windows and a walk with its rail.
static func _yard_ring(d: WorkShape.Draft, rng: RandomNumberGenerator, noise: FastNoiseLite, r: float, z: float, hw: float,
		hz: float, from: float, gap: float) -> void:
	var bays := int((360.0 - gap) / 7.0)
	var sect: Array[Vector2] = [Vector2(-hw, -hz), Vector2(hw, -hz), Vector2(hw, hz), Vector2(-hw, hz)]
	var at := func(deg: float, c: Vector2) -> Vector3:
		var a := deg_to_rad(deg)
		return Vector3(cos(a) * (r + c.x), sin(a) * (r + c.x), z + c.y)
	var step := (360.0 - gap) / bays
	for b in bays:
		var a0 := from + gap + step * b
		var a1 := a0 + step
		var end := b == 0 or b == bays - 1
		for k in 4:
			var p: Vector3 = at.call(a0, sect[k])
			var q: Vector3 = at.call(a1, sect[k])
			# at the broken ends the chords stop at different lengths
			if end and k % 2 == 0:
				_bar(d, p, p.lerp(q, 0.4), 2, Blocks.ARMOR)
			else:
				_bar(d, p, q, 1, Blocks.ARMOR)
			var p2: Vector3 = at.call(a0, sect[(k + 1) % 4])
			_bar(d, p, p2, 1)
			if hw > 2.5 or b % 2 == 0:
				_bar(d, p, at.call(a1, sect[(k + 1) % 4]) as Vector3, 1)
			# plating: in long runs, some sides of some bays gone
			if not end and noise.get_noise_2d(b * 9.0, k * 17.0 + z) < -0.5:
				_quad(d, noise, p, q, at.call(a1, sect[(k + 1) % 4]) as Vector3, p2, 0.3)
		if hw > 2.5:
			# windows on both faces, and the walk inside the ring with posts for its rail
			for s in 6:
				for side: float in [-hz, hz]:
					var w: Vector3 = at.call(a0 + step * s / 6.0, Vector2(1.5, side))
					if s % 3 != 0:
						_mark(d, w, Blocks.GLASS)
				if s % 3 == 0:
					_bar(d, at.call(a0 + step * s / 6.0, Vector2(-hw, hz)) as Vector3, at.call(a0 + step * s / 6.0, Vector2(-hw - 2.0, hz)) as Vector3,
							1, Blocks.HULL, DARK)
			_bar(d, at.call(a0, Vector2(-hw - 2.0, hz)) as Vector3, at.call(a1, Vector2(-hw - 2.0, hz)) as Vector3)
			if b % 13 == 3:
				var house: Vector3 = at.call(a0, Vector2(hw + 3.0, 0))
				d.shell(house, Vector3i(5, 5, 6), STAGE, Blocks.HULL)
				_bar(d, at.call(a0, Vector2(hw, 0)) as Vector3, house, 2, Blocks.ARMOR)
				_bar(d, house, house + house.normalized() * rng.randf_range(8.0, 14.0), 1, Blocks.HULL, DARK)


## The slip across the yard: two rails held from the ring, the hull on its chocks, two gantries over it.
static func _slip(d: WorkShape.Draft, rng: RandomNumberGenerator, noise: FastNoiseLite, r: float) -> void:
	for z: float in [-9.0, 9.0]:
		_bar(d, Vector3(-48, -16, z), Vector3(50, -16, z), 2, Blocks.ARMOR)
		for x: float in [-40.0, -16.0, 12.0, 40.0]:
			_bar(d, Vector3(x, -16, z), Vector3(x * 1.08, -sqrt(r * r - x * x * 1.1664), -13), 1, Blocks.ARMOR)
	var x := -44.0
	while x <= 44.0:
		_bar(d, Vector3(x, -16, -9), Vector3(x, -16, 9), 1, Blocks.HULL, DARK)
		x += 6.0
	# the hull: plated aft, bare frames forward
	var half := func(px: float) -> Vector2:
		var t := clampf((px - 4.0) / 32.0, 0.0, 1.0)
		return Vector2(maxf(9.0 * (1.0 - t * t), 1.0), maxf(11.0 * (1.0 - t), 1.0))
	var frames: Array[PackedVector3Array] = []
	for k in 13:
		var px := -34.0 + k * 5.8
		var h: Vector2 = half.call(px)
		var pts := PackedVector3Array([Vector3(px, -h.x * 0.4 - 3.0, -h.y), Vector3(px, h.x * 0.6 - 3.0, -h.y),
				Vector3(px, h.x - 3.0, -h.y * 0.45), Vector3(px, h.x - 3.0, h.y * 0.45), Vector3(px, h.x * 0.6 - 3.0, h.y),
				Vector3(px, -h.x * 0.4 - 3.0, h.y), Vector3(px, -h.x - 3.0, h.y * 0.35), Vector3(px, -h.x - 3.0, -h.y * 0.35)])
		frames.append(pts)
		_ring(d, pts, 1, Blocks.ARMOR)
		_bar(d, pts[7], Vector3(px, -16, -9), 1, Blocks.HULL, DARK)
		_bar(d, pts[6], Vector3(px, -16, 9), 1, Blocks.HULL, DARK)
	for k in frames.size() - 1:
		for e in 8:
			var a := frames[k][e]
			var b := frames[k + 1][e]
			_bar(d, a, b)
			var plated := k < 5 or k < 8 and noise.get_noise_2d(k * 11.0, e * 13.0) < 0.0
			if plated:
				_quad(d, noise, a, b, frames[k + 1][(e + 1) % 8], frames[k][(e + 1) % 8], 0.2)
	for k in 22:
		_mark(d, Vector3(-32 + k * 1.5 + (k / 3) * 1.5, -2, 11), Blocks.GLASS)
	d.shell(Vector3(-22, 9, 0), Vector3i(10, 6, 9), STAGE, Blocks.HULL)
	for z in range(-3, 4):
		_mark(d, Vector3(-17.5, 10, z), Blocks.GLASS)
	_bar(d, Vector3(-22, 12, 0), Vector3(-24, 18, 0), 1, Blocks.HULL, DARK)
	_crane(d, r, rng.randf_range(10.0, 16.0))
	_fallen_crane(d)
	for tug: Vector3 in [Vector3(38, 16, 8), Vector3(25, 27.5, -6), Vector3(-30, 26, -4)]:
		_boat(d, tug, Vector3i(5, 2, 3), 15 if tug.x > 0.0 else 0)
		_bar(d, tug, Vector3(tug.x, tug.y, -13) * Vector3(1.0, 1.0, 1.0), 1, Blocks.HULL, DARK)
		var rim := Vector2(tug.x, tug.y).normalized() * r
		_bar(d, Vector3(tug.x, tug.y, -13), Vector3(rim.x, rim.y, -13), 1, Blocks.HULL, DARK)


## The gantry that still stands, its load half up: dead grey steel with a few worn patches of its old yellow.
static func _crane(d: WorkShape.Draft, r: float, rail: float) -> void:
	const GX := -6.0
	const DECK := 22.0
	const TZ := 2.0
	for z: float in [-15.0, 15.0]:
		d.truss(Vector3(GX, -16, z), Vector3(GX, DECK, z), 1.5, 5.0, STAGE)
		_bar(d, Vector3(GX, -16, z), Vector3(GX, -16, z * 0.6), 2, Blocks.ARMOR)
		for y in range(-14, int(DECK), 2):
			_put(d, Vector3(GX + 2.0, y, z), Blocks.HULL, DARK)
			_put(d, Vector3(GX + 2.0, y + 1.0, z), Blocks.HULL, DARK)
	d.truss(Vector3(GX, DECK, -17), Vector3(GX, DECK, 17), 1.8, 4.0, STAGE)
	d.box(Vector3(GX, DECK - 3.0, TZ), Vector3i(5, 3, 5), STAGE, Blocks.HULL)
	for dz: float in [-2.0, 2.0]:
		_bar(d, Vector3(GX, DECK - 4.0, TZ + dz), Vector3(GX, DECK - 10.0, TZ + dz), 1, Blocks.HULL, DARK)
	d.box(Vector3(GX, DECK - 10.5, TZ), Vector3i(8, 1, 7), STAGE, Blocks.ARMOR)
	# what is left of the paint
	for z: float in [-12.0, -11.0, 8.0]:
		for x: float in [-2.0, -1.0, 1.0]:
			for y: float in [1.0, 2.0]:
				_mark(d, Vector3(GX + x, DECK + y, z), Blocks.HULL, YELLOW)
	for x in range(-2, 3):
		_mark(d, Vector3(GX + x, DECK - 3.0, TZ + 2.0), Blocks.HULL, YELLOW)
	# the rails of the gantry to the ring
	_bar(d, Vector3(GX, DECK, -17), Vector3(GX, DECK + rail, -15), 1, Blocks.ARMOR)
	_bar(d, Vector3(GX, DECK, -17), Vector3(GX * 1.4, sqrt(r * r - GX * GX * 1.96), -13), 2, Blocks.ARMOR)


## The other one is down: two stumps on the rails, the bridge slewed across the hull, its legs snapped off it.
static func _fallen_crane(d: WorkShape.Draft) -> void:
	const GX := 24.0
	for z: float in [-15.0, 15.0]:
		d.truss(Vector3(GX, -16, z), Vector3(GX, -8.0 if z < 0.0 else -5.0, z), 1.5, 5.0, STAGE)
		_bar(d, Vector3(GX, -16, z), Vector3(GX, -16, z * 0.6), 2, Blocks.ARMOR)
		_bar(d, Vector3(GX, -8.0 if z < 0.0 else -5.0, z), Vector3(GX + 4.0, -1, z * 1.15), 1, Blocks.HULL, DARK)
	d.truss(FALLEN_FROM, FALLEN_TO, 2.6, 5.0, STAGE)
	# one leg still on it, up into the empty, the other down over the far rail
	d.truss(FALLEN_FROM, Vector3(17, 33, -19), 1.6, 5.0, STAGE)
	_bar(d, Vector3(17, 33, -19), Vector3(22, 36, -16), 1, Blocks.HULL, DARK)
	d.truss(FALLEN_TO, Vector3(46, -20, 8), 1.5, 5.0, STAGE)
	_bar(d, FALLEN_TO, Vector3(40, -16, 9), 2, Blocks.ARMOR)
	# the trolley slid to the low side, its cables and its load over the edge
	var at := FALLEN_FROM.lerp(FALLEN_TO, 0.68) + Vector3(0, 3, 0)
	d.box(at, Vector3i(6, 4, 6), STAGE, Blocks.HULL, DARK)
	_bar(d, at, at + Vector3(5, -16, 9), 1, Blocks.HULL, DARK)
	d.box(at + Vector3(5, -17, 9), Vector3i(8, 2, 7), STAGE, Blocks.ARMOR)
	for k in 6:
		var p := FALLEN_FROM.lerp(FALLEN_TO, 0.2 + k * 0.012)
		for dy: float in [2.0, 3.0]:
			_mark(d, p + Vector3(0, dy, 0), Blocks.HULL, YELLOW)


# --- the choir ------------------------------------------------------------------------------------

## Twelve pillars in a ring round a dim core. Each a pipe of its own length with its mouth cut towards the middle, leaning
## in at the top; thin rings below hold them. No door anywhere.
static func _choir(d: WorkShape.Draft, rng: RandomNumberGenerator, noise: FastNoiseLite, anchors: Array[Array]) -> void:
	const R := 58.0
	const TOPS: Array[float] = [62.0, 47.0, 55.0, 40.0, 66.0, 50.0, 58.0, 44.0, 64.0, 36.0, 54.0, 46.0]
	for k in 12:
		var a := TAU * k / 12.0
		var out := Vector3(cos(a), 0, sin(a))
		var side := Vector3(-sin(a), 0, cos(a))
		var top := TOPS[k]
		var foot := -28.0 - (66.0 - top) * 0.55
		var mouth := -8.0 + (66.0 - top) * 0.5
		var y := foot
		while y <= top:
			var up := maxf(y, 0.0) / 66.0
			var centre := out * (R - 17.0 * up * up) + Vector3(0, y, 0)
			# drawn to a point at both ends
			var w := 3.2 * minf(1.0, minf((top - y) / 22.0, (y - foot) / 16.0)) + 0.6
			var t := w * 0.72
			var n := ceili(w * 2.2) + 1
			for i in n + 1:
				var s := lerpf(-w, w, float(i) / n)
				# the outer face with its flute, the inner face with its mouth
				var flute := 1.2 if absf(s) < 1.0 and w > 2.0 else 0.0
				_put(d, centre + side * s + out * (t - flute), Blocks.HULL, 0)
				var lip := y - mouth
				var cut := absf(s) < w - 1.0 and lip > 0.0 and lip < 13.0 - absf(s) * 2.0
				if not cut:
					_put(d, centre + side * s - out * t, Blocks.ARMOR if absf(s) > w - 1.0 else Blocks.HULL, 0)
				elif lip < 1.0:
					_put(d, centre + side * s - out * (t + 1.0), Blocks.ARMOR, 0)
				_put(d, centre + side * w + out * lerpf(-t, t, float(i) / n), Blocks.ARMOR if fposmod(y, 14.0) < 2.0 else Blocks.HULL)
				_put(d, centre - side * w + out * lerpf(-t, t, float(i) / n), Blocks.ARMOR if fposmod(y, 14.0) < 2.0 else Blocks.HULL)
			y += 0.7
		# collars: thin steps, the only thing a person could have stood on
		for cy: float in [mouth - 3.0, mouth + 16.0]:
			var centre := out * (R - 17.0 * pow(maxf(cy, 0.0) / 66.0, 2.0)) + Vector3(0, cy, 0)
			var pts := PackedVector3Array([centre + out * 5.0 + side * 6.0, centre - out * 5.0 + side * 6.0,
					centre - out * 5.0 - side * 6.0, centre + out * 5.0 - side * 6.0])
			_ring(d, pts, 1, Blocks.ARMOR, DARK)
			for p in pts:
				_bar(d, p, centre + (p - centre) * 0.6, 1, Blocks.ARMOR, DARK)
		# the needle on top
		var high := out * (R - 17.0 * pow(top / 66.0, 2.0)) + Vector3(0, top, 0)
		_bar(d, high + Vector3(0, -2, 0), high + Vector3(0, 9, 0) - out * 4.0, 1, Blocks.ARMOR, DARK)
	# the rings that hold them
	for ring: Array in [[-22.0, R, 2], [-27.0, R - 4.0, 1]]:
		var pts := PackedVector3Array()
		for k in 48:
			var a := TAU * k / 48.0
			pts.append(Vector3(cos(a) * (ring[1] as float), ring[0] as float, sin(a) * (ring[1] as float)))
		_ring(d, pts, ring[2] as int, Blocks.ARMOR)
	for k in 24:
		var a := TAU * k / 24.0
		var u := Vector3(cos(a), 0, sin(a))
		_bar(d, u * R + Vector3(0, -22, 0), u * (R - 4.0) + Vector3(0, -27, 0), 1, Blocks.HULL, DARK)
	# the core: a faceted shell with narrow slits, a lit ball inside, held from below by six spokes
	for k in 6:
		var a := TAU * (k + 0.5) / 6.0
		var u := Vector3(cos(a), 0, sin(a))
		_bar(d, u * (R - 1.0) + Vector3(0, -22, 0), u * 9.0 + Vector3(0, -10, 0), 1, Blocks.ARMOR)
	for j in 60:
		var lat := PI * (j + 0.5) / 60.0 - PI * 0.5
		var n := maxi(ceili(TAU * 12.0 * cos(lat) * 1.3), 1)
		for i in n:
			var lon := TAU * i / n
			var u := Vector3(cos(lat) * cos(lon), sin(lat), cos(lat) * sin(lon))
			var slit := fposmod(lon, TAU / 12.0) < TAU / 30.0 and absf(lat) < 1.0
			if not slit:
				_put(d, u * 12.0, Blocks.ARMOR if fposmod(lon, TAU / 12.0) > TAU / 17.0 else Blocks.HULL, DARK if absf(lat) < 0.07 else 0)
	# the light behind: a dark ball with lit seams
	for j in 40:
		var lat := PI * (j + 0.5) / 40.0 - PI * 0.5
		var n := maxi(ceili(TAU * 8.0 * cos(lat) * 1.3), 1)
		for i in n:
			var lon := TAU * i / n
			var u := Vector3(cos(lat) * cos(lon), sin(lat), cos(lat) * sin(lon))
			var lit := absf(lat) < 1.0 and fposmod(lon, TAU / 12.0) < TAU / 26.0
			_put(d, u * 8.0, Blocks.LIGHT if lit else Blocks.HULL, 10 if lit else DARK)
	for axis: Vector3 in [Vector3.RIGHT, Vector3.UP, Vector3.BACK]:
		_bar(d, axis * -12.0, axis * -8.0, 1, Blocks.ARMOR)
		_bar(d, axis * 8.0, axis * 12.0, 1, Blocks.ARMOR)
	_bar(d, Vector3(0, -13, 0), Vector3(0, -34, 0), 2, Blocks.ARMOR)
	_bar(d, Vector3(0, 13, 0), Vector3(0, 27, 0), 1, Blocks.ARMOR, DARK)
	# the survey boat on its mooring, outside the first pillar
	var boat := Vector3(73, -4 + rng.randf(), 8)
	_boat(d, boat, Vector3i(8, 3, 4), 15)
	_bar(d, boat + Vector3(0, 2, 0), boat + Vector3(0, 6, 0), 1, Blocks.HULL, DARK)
	_bar(d, boat + Vector3(-3, 0, -1), Vector3(60, -10, 0), 1, Blocks.HULL, DARK)
	anchors.append([boat, Vector3(1.0, 0.25, 0.5)])
	anchors.append([Vector3(cos(TAU * 4 / 12.0) * 55.0, -2, sin(TAU * 4 / 12.0) * 55.0),
			Vector3(0.95, 0.3, -0.2)])
	anchors.append([Vector3(0, 0, 0), Vector3(0.45, 0.8, 0.25)])


# --- the anvil ------------------------------------------------------------------------------------

## A fortress of one block, split from the roof to the foot by the rock that still sits in the cut. The halves have gone
## over to both sides; bent spars at the foot are all that holds them. The floors show in both walls of the cleft.
static func _anvil(d: WorkShape.Draft, rng: RandomNumberGenerator, noise: FastNoiseLite, anchors: Array[Array]) -> void:
	const CUT := ANVIL_CUT
	var sides: Array[Transform3D] = [_anvil_half(-1.0), _anvil_half(1.0)]
	# the barred door low in the cut, in a notch of the front; before the floors, so that nothing crosses it
	var left := sides[0]
	var door := Vector3(CUT - 8.0, -13, 15)
	_door(d, left, door)
	for half in 2:
		_anvil_block(d, noise, sides[half], -1.0 if half == 0 else 1.0)
	# guns on every whole face, none left near the cut but their seats
	for g: Array in ANVIL_GUNS:
		_turret(d, noise, sides[0 if (g[0] as int) < 0 else 1], g)
	for seat: Array in [[1, Vector3(10, -9, 17), 1.0], [-1, Vector3(-10, 28, 17), 1.0], [1, Vector3(10, 28, -17), -1.0]]:
		_stump(d, noise, sides[0 if (seat[0] as int) < 0 else 1], float(seat[0] as int), seat[1] as Vector3, seat[2] as float)
	# the spars: what did not part
	for k in 4:
		var z := -13.5 + k * 9.0
		var from := sides[0] * Vector3(CUT - 9.0, ANVIL_FOOT + 1.0, z)
		var to := sides[1] * Vector3(CUT + 9.0, ANVIL_FOOT + 1.0, z)
		var kink := Vector3(CUT + rng.randf_range(-4.0, 4.0), ANVIL_FOOT - rng.randf_range(5.0, 10.0), z + rng.randf_range(-4.0, 4.0))
		_bar(d, from, kink, 3, Blocks.ARMOR)
		_bar(d, kink, to, 3, Blocks.ARMOR)
	# the rock in the cut, deep in both walls
	var rock := Vector3(CUT, 7, 1)
	_mass(d, noise, [[rock, Vector3(19.5, 16.5, 18)], [rock + Vector3(-3, 16, -4), Vector3(9, 9, 10)],
			[rock + Vector3(4, -14, 3), Vector3(8, 10, 9)]])
	for k in 5:
		var dir := Vector3(rng.randf_range(-0.5, 0.5), rng.randf_range(0.3, 1.0), rng.randf_range(-1.0, 1.0)).normalized()
		for n in 5:
			_rock(d, noise, rock + dir * (15.0 + n * 2.0), Vector3.ONE * (2.8 - n * 0.4), 0.2)
	anchors.append([left * Vector3(CUT - 21.0, 43, 0), Vector3(0.1, 0.55, 1.0)])
	anchors.append([rock, Vector3(0.1, 0.45, 1.0)])
	anchors.append([left * door, Vector3(0.05, 0.0, 1.0)])


## Where a half stands: turned out about the foot of the cut.
static func _anvil_half(side: float) -> Transform3D:
	var pivot := Vector3(ANVIL_CUT, ANVIL_FOOT, 0)
	var turn := Basis(Vector3.BACK, deg_to_rad(-ANVIL_LEAN * side))
	return Transform3D(turn, pivot - turn * pivot + Vector3(side, 0, 0))


## The barrel ends of the turrets, in cells, for those who check that each still hangs on the fortress.
static func anvil_muzzles() -> Array[Vector3]:
	var out: Array[Vector3] = []
	for g: Array in ANVIL_GUNS:
		var xf := _anvil_half(float(g[0] as int))
		for barrel in _barrels(g):
			out.append(xf * barrel[2] + Vector3.ONE * 0.001)
	return out


## The two barrels of a turret as [root, where it bends, muzzle], on the half.
static func _barrels(g: Array) -> Array[PackedVector3Array]:
	var n := g[2] as Vector3
	var f := (g[3] as Vector3).normalized()
	var long := g[4] as float
	var across := n.cross(f).normalized() * 2.5
	var bent := (f + (g[5] as Vector3)).normalized()
	var out: Array[PackedVector3Array] = []
	for k: float in [-1.0, 1.0]:
		var root := (g[1] as Vector3) + n * 3.0 + across * k
		var elbow := root + f * (4.0 + long * 0.6)
		out.append(PackedVector3Array([root, elbow, elbow + bent * long * 0.4]))
	return out


## A heavy turret on its ring, twin barrels out of it.
static func _turret(d: WorkShape.Draft, noise: FastNoiseLite, xf: Transform3D, g: Array) -> void:
	var at := g[1] as Vector3
	var n := g[2] as Vector3
	var u := Vector3.RIGHT if absf(n.x) < 0.5 else Vector3.BACK
	var v := n.cross(u).normalized()
	var corners: Array[Vector3] = []
	for up: Array in [[0.0, 4.5], [5.0, 3.0]]:
		for q: Vector2 in [Vector2(-1, -1), Vector2(1, -1), Vector2(1, 1), Vector2(-1, 1)]:
			corners.append(xf * (at + n * (up[0] as float) + (u * q.x + v * q.y) * (up[1] as float)))
	_hexa(d, noise, corners, 0.9, Blocks.ARMOR)
	for barrel in _barrels(g):
		_bar(d, xf * barrel[0], xf * barrel[1], 2, Blocks.ARMOR)
		_bar(d, xf * barrel[1], xf * barrel[2], 2, Blocks.ARMOR)


## What a turret near the cut left behind: its ring on the face, torn open, and a barrel bent back.
static func _stump(d: WorkShape.Draft, noise: FastNoiseLite, xf: Transform3D, side: float, seat: Vector3, way: float) -> void:
	for k in 40:
		var a := TAU * k / 40.0
		for up in 3:
			var p := xf * (seat + Vector3(cos(a) * 4.0, sin(a) * 4.0, way * up))
			if up == 0 or noise.get_noise_3dv(p * 4.0) < -0.05 * up:
				_put(d, p, Blocks.ARMOR)
	_bar(d, xf * (seat - Vector3(4, 0, 0)), xf * (seat + Vector3(4, 0, 0)), 1, Blocks.ARMOR, DARK)
	_bar(d, xf * seat, xf * (seat + Vector3(-side * 4.0, 2, way * 6.0)), 2, Blocks.ARMOR)


static func _door(d: WorkShape.Draft, xf: Transform3D, door: Vector3) -> void:
	for y in range(-4, 5):
		for x in range(-4, 5):
			var frame := absi(x) > 2 or absi(y) > 3
			_put(d, xf * (door + Vector3(x, y, 0 if frame else -1)), Blocks.ARMOR if frame else Blocks.HULL, 0 if frame else YELLOW)
			_put(d, xf * (door + Vector3(x, y, -2)), Blocks.HULL, DARK)
	_bar(d, xf * (door + Vector3(-3, 0, 0)), xf * (door + Vector3(3, 0, 0)), 1, Blocks.ARMOR, DARK)
	# held from the floor under it and the front beside it
	_bar(d, xf * (door + Vector3(-4, -5, -1)), xf * (door + Vector3(-12, -5, -1)), 1, Blocks.ARMOR)
	_bar(d, xf * (door + Vector3(-4, 0, -1)), xf * (door + Vector3(-9, 0, 4)), 1, Blocks.ARMOR)


## One half: front, back, roof, keel and outer end in thick plate, a keep on the roof, belts and corner towers, floors
## behind the torn side.
static func _anvil_block(d: WorkShape.Draft, noise: FastNoiseLite, xf: Transform3D, side: float) -> void:
	const CUT := ANVIL_CUT
	const Y0 := ANVIL_FOOT
	const Y1 := 32.0
	const Z := 17.0
	const OUT := 27.0
	var out := side * OUT
	# how far from the cut the plate begins: its own ragged line, and the notch before the door
	var edge := func(y: float, pz: float) -> float:
		var back := 4.0 + 5.0 * absf(noise.get_noise_2d(y * 3.0, pz * 3.0 + side * 50.0))
		if side < 0.0 and pz > 0.0 and y > -19.0 and y < -7.0:
			back = 14.0
		return CUT + side * back
	var put := func(p: Vector3, tear: float) -> void:
		var q := xf * p
		if noise.get_noise_3dv(q * 1.1) < tear:
			_put(d, q, _plate(noise, q, Blocks.HULL))
	var y := Y0
	while y <= Y1:
		for pz: float in [-Z, Z]:
			var x: float = edge.call(y, pz)
			while x * side <= out * side:
				put.call(Vector3(x, y, pz), 0.14)
				x += side * 0.75
		var pz := -Z
		while pz <= Z:
			put.call(Vector3(out, y, pz), 0.15)
			pz += 0.75
		y += 0.75
	for face: float in [Y0, Y1]:
		var pz := -Z
		while pz <= Z:
			var x: float = edge.call(face, pz)
			while x * side <= out * side:
				put.call(Vector3(x, face, pz), 0.13)
				x += side * 0.75
			pz += 0.75
	# the towers at the corners, and the belts between them
	for pz: float in [-Z, Z]:
		_bar(d, xf * Vector3(out, Y0 - 2.0, pz), xf * Vector3(out, Y1 + 3.0, pz), 3, Blocks.ARMOR)
		_bar(d, xf * Vector3(CUT + side * 15.0, Y0, pz), xf * Vector3(CUT + side * 15.0, Y1 + 2.0, pz), 2, Blocks.ARMOR)
		for by: float in [Y0, 9.0, Y1]:
			var bz := pz + signf(pz)
			_bar(d, xf * Vector3(CUT + side * 8.0, by, bz), xf * Vector3(out, by, bz), 1, Blocks.ARMOR)
			_bar(d, xf * Vector3(out + side, by, 0), xf * Vector3(out + side, by, bz), 1, Blocks.ARMOR)
	# the keep
	var keep: Array[Vector3] = []
	for c in _box_corners(Vector3(11, Y1, -10), Vector3(25, Y1 + 8.0, 10)):
		keep.append(xf * Vector3(side * c.x, c.y, c.z))
	_hexa(d, noise, keep, 0.45, Blocks.ARMOR)
	# window rows on front and back: the measure
	for wy: float in [-16.0, -2.0, 21.0]:
		var x := 12.0
		while x < 24.0:
			if posmod(int(x), 5) < 3:
				for pz: float in [-Z, Z]:
					for dz: float in [-0.4, 0.0, 0.4]:
						_mark(d, xf * Vector3(CUT + side * x, wy, pz + dz), Blocks.GLASS)
			x += 1.0
	# floors and posts behind the torn side
	for floor_y: float in [-14.0, 3.0, 20.0]:
		var pz := -Z
		while pz <= Z:
			var t := 3.0 + 7.0 * absf(noise.get_noise_2d(floor_y * 5.0, pz * 4.0 + side * 9.0))
			while t < 9.0:
				_put(d, xf * Vector3(CUT + side * t, floor_y, pz), Blocks.HULL, DARK if t > 7.5 else 0)
				t += 0.8
			pz += 0.75
		for wz: float in [-11.0, -4.0, 4.0, 11.0]:
			_bar(d, xf * Vector3(CUT + side * 10.0, floor_y, wz), xf * Vector3(CUT + side * 10.0, minf(floor_y + 17.0, Y1), wz), 1, Blocks.ARMOR)


# --- the first gate -------------------------------------------------------------------------------

## A gate ring 660 m across with one side gone: a heavy eight-cornered girder, five great clamps on its back, emitter teeth
## pointing at nothing, and at both ends the flanges from which the rest was unbolted.
static func _gate(d: WorkShape.Draft, rng: RandomNumberGenerator, noise: FastNoiseLite, anchors: Array[Array]) -> void:
	const R := 66.0
	const FROM := 58.0
	const TO := 306.0
	# section: (radial, z), eight corners
	var sect: Array[Vector2] = [Vector2(-5, -4), Vector2(-2, -7), Vector2(3, -7), Vector2(6, -3), Vector2(6, 3), Vector2(3, 7),
			Vector2(-2, 7), Vector2(-5, 4)]
	var at := func(deg: float, c: Vector2) -> Vector3:
		var a := deg_to_rad(deg)
		return Vector3(cos(a) * (R + c.x), sin(a) * (R + c.x), c.y)
	for e in 8:
		var a := sect[e]
		var b := sect[(e + 1) % 8]
		var n := ceili(a.distance_to(b) * 1.25)
		for i in n + 1:
			var c := a.lerp(b, float(i) / n)
			var deg := FROM
			while deg <= TO:
				var p: Vector3 = at.call(deg, c)
				var tear := noise.get_noise_3dv(p * 0.75) + 0.17
				# inner face: the slot of the drive runs all round
				var slot := e == 7 and i > n * 0.3 and i < n * 0.7
				if tear < 0.29 and not slot:
					_put(d, p, _plate(noise, p, Blocks.HULL), DARK if tear > 0.34 else 0)
				deg += 0.65
		var deg := FROM
		while deg < TO - 0.1:
			_bar(d, at.call(deg, a) as Vector3, at.call(minf(deg + 6.0, TO), a) as Vector3, 1, Blocks.ARMOR)
			deg += 6.0
	# frames inside, seen wherever plating is gone, and the conduit they carry
	var deg := FROM
	while deg <= TO:
		var pts := PackedVector3Array()
		for c in sect:
			pts.append(at.call(deg, c * 0.82) as Vector3)
		_ring(d, pts, 1, Blocks.ARMOR)
		_bar(d, pts[0], pts[4], 1, Blocks.ARMOR, DARK)
		_bar(d, pts[7], pts[3], 1, Blocks.ARMOR, DARK)
		if deg + 6.5 <= TO:
			_bar(d, at.call(deg, Vector2.ZERO) as Vector3, at.call(deg + 6.5, Vector2.ZERO) as Vector3, 3, Blocks.HULL, DARK)
		deg += 6.2
	# the clamps: great collars with a spur reaching outward, one spur broken short
	var clamps: Array[float] = [82.0, 131.0, 180.0, 229.0, 282.0]
	for k in clamps.size():
		var mid := clamps[k]
		for dz: float in [-1.0, 1.0]:
			var c: Array[Vector3] = []
			for q: Vector2 in [Vector2(-7, 6.5), Vector2(10, 6.5), Vector2(10, 10), Vector2(-7, 10)]:
				c.append(at.call(mid - (7.0 if q.x < 0.0 else 3.5), Vector2(q.x, q.y * dz)) as Vector3)
			for q: Vector2 in [Vector2(-7, 6.5), Vector2(10, 6.5), Vector2(10, 10), Vector2(-7, 10)]:
				c.append(at.call(mid + (7.0 if q.x < 0.0 else 3.5), Vector2(q.x, q.y * dz)) as Vector3)
			_hexa(d, noise, c, 0.5, Blocks.ARMOR)
			_bar(d, at.call(mid, Vector2(-6, 11.0 * dz)) as Vector3, at.call(mid, Vector2(10, 11.0 * dz)) as Vector3, 2, Blocks.HULL)
		for side: float in [-4.5, 4.5]:
			_quad(d, noise, at.call(mid + side, Vector2(7, -10)) as Vector3, at.call(mid + side, Vector2(12, -9)) as Vector3,
					at.call(mid + side, Vector2(12, 9)) as Vector3, at.call(mid + side, Vector2(7, 10)) as Vector3, 0.5)
		var long := 3.0 if k == 1 else 5.0
		for q: Vector2 in [Vector2(11, -6), Vector2(11, 6)]:
			_bar(d, at.call(mid - 3.5, q) as Vector3, at.call(mid, Vector2(12.0 + long, q.y * 0.2)) as Vector3, 2, Blocks.ARMOR)
			_bar(d, at.call(mid + 3.5, q) as Vector3, at.call(mid, Vector2(12.0 + long, q.y * 0.2)) as Vector3, 2, Blocks.ARMOR)
		if k != 1:
			var tip: Vector3 = at.call(mid, Vector2(17, 0))
			d.shell(tip, Vector3i(5, 5, 5), STAGE, Blocks.HULL, DARK)
	# the teeth: two rows of prongs that bent the space between them
	deg = FROM + 9.0
	var n := 0
	while deg < TO - 6.0:
		var long := 6.0 if n % 5 == 3 else 13.0
		for z: float in [-5.0, 5.0]:
			_bar(d, at.call(deg, Vector2(-5, z)) as Vector3, at.call(deg, Vector2(-5.0 - long, z * 0.7)) as Vector3, 2, Blocks.ARMOR)
			_bar(d, at.call(deg - 3.0, Vector2(-5, z)) as Vector3, at.call(deg, Vector2(-5.0 - long * 0.6, z * 0.82)) as Vector3, 1,
					Blocks.HULL, DARK)
		if n % 5 != 3:
			d.box(at.call(deg, Vector2(-18, 0)) as Vector3, Vector3i(3, 3, 9), STAGE, Blocks.HULL, 10)
			_bar(d, at.call(deg, Vector2(-18, -4)) as Vector3, at.call(deg, Vector2(-18, 4)) as Vector3)
		deg += 17.0
		n += 1
	# the two ends: clean flanges with their empty bolt holes, the cables left hanging
	for end: Array in [[FROM, -1.0], [TO, 1.0]]:
		var a := deg_to_rad(end[0] as float)
		var u := Vector3(cos(a), sin(a), 0)
		var fwd := Vector3(-sin(a), cos(a), 0) * (end[1] as float)
		for i in 39:
			for j in 41:
				var x := -9.0 + i * 0.5
				var z := -10.0 + j * 0.5
				var hole := posmod(int(x + 9.0), 5) < 2 and posmod(int(z + 10.0), 5) < 2 and (absf(z) > 6.0 or absf(x) > 5.0)
				if absf(x) + absf(z) < 18.0 and not hole:
					for layer: float in [0.0, 0.7]:
						_put(d, u * (R + x + 0.5) + Vector3(0, 0, z + 0.5) + fwd * layer,
								Blocks.ARMOR if absf(x) + absf(z) > 13.0 else Blocks.HULL, DARK if absf(x) < 3.0 and absf(z) < 4.0 else 0)
		for k in 6:
			var from := u * (R + rng.randf_range(-4, 4)) + Vector3(0, 0, rng.randf_range(-6, 6))
			var m := from + fwd * rng.randf_range(4.0, 10.0) + Vector3(0, -rng.randf_range(0.0, 5.0), 0)
			_bar(d, from, m, 1, Blocks.HULL, DARK)
			_bar(d, m, m + Vector3(rng.randf_range(-3, 3), -rng.randf_range(3.0, 9.0), rng.randf_range(-3, 3)), 1, Blocks.HULL, DARK)
	# walks, ladders and window rows: the measure
	deg = FROM + 3.0
	while deg < TO - 3.0:
		for z: float in [-7.0, 7.0]:
			if posmod(int(deg), 4) < 2:
				for x: float in [-0.5, 0.5, 1.5]:
					_mark(d, at.call(deg, Vector2(x, z - signf(z) * 0.3)) as Vector3, Blocks.GLASS)
		_put(d, at.call(deg, Vector2(8.5, 0)) as Vector3, Blocks.HULL, DARK)
		deg += 0.7
	deg = FROM + 3.0
	while deg < TO - 3.0:
		_bar(d, at.call(deg, Vector2(6, 0)) as Vector3, at.call(deg, Vector2(8.5, 0)) as Vector3, 1, Blocks.HULL, DARK)
		deg += 5.0
	# the builder's mark: a pale plate at the foot of the ring with one stroke on it
	var mark: Vector3 = at.call(256.0, Vector2(0, 8))
	d.box(mark, Vector3i(13, 9, 1), STAGE, Blocks.HULL, 15)
	for y in range(-3, 4):
		_mark(d, mark + Vector3(0, y, 0), Blocks.ARMOR, DARK)
	for x in range(-2, 0):
		_mark(d, mark + Vector3(x, 2, 0), Blocks.ARMOR, DARK)
	# behind the plate: two cells thick from one cell further in it would stand through the stroke
	_bar(d, mark + Vector3(0, 0, -2), mark + Vector3(0, 0, -3), 2)
	# the dial house on the inner side, and the tug still tied to it
	var house := Vector3(-R + 22.0, -2, 0)
	_bar(d, Vector3(-R + 4.0, -2, 0), house, 3, Blocks.ARMOR)
	d.box(house + Vector3(2, -4, 0), Vector3i(14, 1, 14), STAGE, Blocks.HULL)
	d.shell(house, Vector3i(8, 7, 10), STAGE, Blocks.HULL)
	for z in range(-3, 3):
		for y in range(0, 2):
			_mark(d, house + Vector3(3.5, y, z), Blocks.GLASS)
	d.tube(house + Vector3(2, 6, 0), 0, 2.0, 3.4, -0.5, 0.5, STAGE, Blocks.HULL, 13)
	_bar(d, house + Vector3(2, 3, 0), house + Vector3(2, 4, 0))
	var tug := house + Vector3(6, -10, 9)
	_boat(d, tug, Vector3i(7, 3, 3), 15)
	_bar(d, tug, house + Vector3(4, -4, 6), 1, Blocks.HULL, DARK)
	anchors.append([mark, Vector3(0.1, -0.15, 1.0)])
	anchors.append([at.call(FROM, Vector2.ZERO) as Vector3, Vector3(0.85, -0.5, 0.4)])
	anchors.append([house, Vector3(1.0, 0.15, 0.45)])
