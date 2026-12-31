class_name WorkShape
extends RefCounted
## The four great works as grids of large blocks (docs/plan-sandbox-6-works.md): what stands when a work is done and in which order
## its cells are laid, stage by stage. The same for every save.
##
## The shapes are drawn in cells around the middle of the work, y up, and a ship flies through the yard and the gate along z.
## Every cell belongs to one of five stages (frame, hull, machinery, fitting, light). Plating is unpainted, which in the
## owner's kit is his blue grey; teal collars and cyan lamps are his colours.

const KINDS: Array[String] = ["yard", "exchange", "array", "gate"]
const VOXEL_M := 4.0

## Salt of the random choices (container paints).
const SALT := 0x3057A9E5
const FRAME := 1
const SKIN := 2
const MACHINE := 3
const FITTING := 4
const LAMP := 5
const DARK := 14
const TEAL := 10
const CYAN := 9
const NAVY := 7
const YELLOW := 13
## Paints of the containers at the exchange.
const CARGO: Array[int] = [3, 4, 13, 11, 8, 6, 15, 10, 2, 5]

class Plan:
	extends RefCounted
	var kind := ""
	var grid: VoxelGrid
	var voxel_size := VOXEL_M
	## The cells of `grid` in the order they are laid.
	var order := PackedInt32Array()
	## How many cells of `order` stand after each of the five stages; the last number is all of them.
	var stage_end := PackedInt32Array()
	## Around the middle of the grid.
	var radius_m := 0.0
	## Gate only: where a ship flies through, in metres from the grid's corner.
	var mouth := Transform3D.IDENTITY


## A drawing in progress: cell -> block, paint and stage. A cell drawn twice belongs to the earlier stage (a girder stays
## a girder where a deck crosses it), within a stage what was drawn first stays; `set_cell` draws over anything.
class Draft:
	extends RefCounted
	var cells: Dictionary = {}  # Vector3i -> id | paint << 8 | stage << 16

	func put(p: Vector3i, stage: int, id: int = Blocks.HULL, paint: int = 0) -> void:
		if not cells.has(p) or stage < (cells[p] as int) >> 16:
			cells[p] = id | paint << 8 | stage << 16

	func set_cell(p: Vector3i, stage: int, id: int = Blocks.HULL, paint: int = 0) -> void:
		cells[p] = id | paint << 8 | stage << 16

	static func corner(centre: Vector3, size: Vector3i) -> Vector3i:
		return Vector3i((centre - Vector3(size) * 0.5 + Vector3.ONE * 0.501).floor())

	func box(centre: Vector3, size: Vector3i, stage: int, id: int = Blocks.HULL, paint: int = 0) -> void:
		var a := corner(centre, size)
		for z in size.z:
			for y in size.y:
				for x in size.x:
					put(a + Vector3i(x, y, z), stage, id, paint)

	## The six faces of a box, one cell thick.
	func shell(centre: Vector3, size: Vector3i, stage: int, id: int = Blocks.HULL, paint: int = 0) -> void:
		var a := corner(centre, size)
		for z in size.z:
			for y in size.y:
				for x in size.x:
					if x == 0 or y == 0 or z == 0 or x == size.x - 1 or y == size.y - 1 or z == size.z - 1:
						put(a + Vector3i(x, y, z), stage, id, paint)

	## A bar from `a` to `b` whose cells hang together by their faces, `w` cells thick.
	func line(a: Vector3, b: Vector3, stage: int, paint: int = 0, w: int = 1, id: int = Blocks.HULL) -> void:
		var n := ceili(a.distance_to(b) * 3.0) + 1
		var at := Vector3i((a + Vector3.ONE * 0.001).floor())
		_dab(at, w, stage, paint, id)
		for k in range(1, n + 1):
			var to := Vector3i((a.lerp(b, float(k) / float(n)) + Vector3.ONE * 0.001).floor())
			while at != to:
				for axis in 3:
					if at[axis] != to[axis]:
						at[axis] += signi(to[axis] - at[axis])
						break
				_dab(at, w, stage, paint, id)

	func _dab(p: Vector3i, w: int, stage: int, paint: int, id: int) -> void:
		var a := p - Vector3i.ONE * ((w - 1) / 2)
		for z in w:
			for y in w:
				for x in w:
					put(a + Vector3i(x, y, z), stage, id, paint)

	## A lattice beam from `a` to `b`: four chords `r` out from the axis, a ring and a diagonal per bay.
	func truss(a: Vector3, b: Vector3, r: float, bay: float, stage: int, paint: int = 0, w: int = 1) -> void:
		var along := (b - a).normalized()
		var side := along.cross(Vector3.UP if absf(along.y) < 0.9 else Vector3.RIGHT).normalized()
		var up := side.cross(along)
		var at: Array[Vector3] = [(side + up) * r, (-side + up) * r, (-side - up) * r, (side - up) * r]
		var bays := maxi(roundi(a.distance_to(b) / bay), 1)
		for k in 4:
			line(a + at[k], b + at[k], stage, paint, w)
		for s in bays + 1:
			var p := a.lerp(b, float(s) / float(bays))
			for k in 4:
				line(p + at[k], p + at[(k + 1) % 4], stage, paint)
			if s < bays:
				var q := a.lerp(b, float(s + 1) / float(bays))
				for k in 4:
					line(p + at[(k + s % 2) % 4], q + at[(k + 1 - s % 2) % 4], stage, paint)

	## Cells whose middle lies between `r_in` and `r_out` of the axis through `centre`, from `from` to `to` along it.
	func tube(centre: Vector3, axis: int, r_in: float, r_out: float, from: float, to: float, stage: int,
			id: int = Blocks.HULL, paint: int = 0) -> void:
		var u := (axis + 1) % 3
		var v := (axis + 2) % 3
		for w in range(floori(centre[axis] + from), ceili(centre[axis] + to)):
			for j in range(floori(centre[v] - r_out), ceili(centre[v] + r_out)):
				for i in range(floori(centre[u] - r_out), ceili(centre[u] + r_out)):
					var r := Vector2(i + 0.5 - centre[u], j + 0.5 - centre[v]).length()
					if r < r_in or r >= r_out:
						continue
					var p := Vector3i.ZERO
					p[axis] = w
					p[u] = i
					p[v] = j
					put(p, stage, id, paint)

	## A hollow drum standing on `axis`: its wall and its two decks.
	func drum(centre: Vector3, axis: int, r: float, from: float, to: float, stage: int, paint: int = 0) -> void:
		tube(centre, axis, r - 1.3, r, from, to, stage, Blocks.HULL, paint)
		tube(centre, axis, 0.0, r, from, from + 1.0, stage, Blocks.HULL, paint)
		tube(centre, axis, 0.0, r, to - 1.0, to, stage, Blocks.HULL, paint)

	## Glass at the last stage in the hull cells of the box from `a` to `b`, a post kept every `post` cells.
	func glaze(a: Vector3i, b: Vector3i, post: int = 4) -> void:
		for z in range(a.z, b.z + 1):
			for y in range(a.y, b.y + 1):
				for x in range(a.x, b.x + 1):
					var p := Vector3i(x, y, z)
					if cells.has(p) and ((cells[p] as int) >> 16) == SKIN and posmod(x + z, post) != 0:
						set_cell(p, LAMP, Blocks.GLASS)

	func lamp(p: Vector3, paint: int = 0) -> void:
		put(Vector3i(p.floor()), LAMP, Blocks.LIGHT, paint)


static var _plans: Dictionary = {}

## The plan of a kind, made once. Safe on a worker as long as nobody asks for the same kind at the same time.
static func plan(kind: String) -> Plan:
	if not _plans.has(kind):
		_plans[kind] = _make(kind)
	return _plans[kind] as Plan


static func _make(kind: String) -> Plan:
	var d := Draft.new()
	var rng := Galaxy.make_rng(Galaxy.mix(SALT, KINDS.find(kind)))
	var mouth := Vector3.INF
	match kind:
		"yard":
			_yard(d)
		"exchange":
			_exchange(d, rng)
		"array":
			_array(d)
		"gate":
			_gate(d)
			mouth = Vector3.ZERO
	return _finish(kind, d, mouth)


## The drawing as a grid, and the order it is laid in.
static func _finish(kind: String, d: Draft, mouth: Vector3) -> Plan:
	var lo := Vector3i.MAX
	var hi := Vector3i.MIN
	for p: Vector3i in d.cells:
		lo = lo.min(p)
		hi = hi.max(p)
	var size := hi - lo + Vector3i.ONE
	var g := VoxelGrid.new(size.x, size.y, size.z)
	var stage_of := PackedByteArray()
	stage_of.resize(g.cells.size())
	for p: Vector3i in d.cells:
		var v := d.cells[p] as int
		var at := p - lo
		# plates of a few cells, each a little lighter or darker
		var patch := Vector3i((Vector3(p) / 3.0).floor())
		var shade := 114 + posmod(patch.x * 73856093 ^ patch.y * 19349663 ^ patch.z * 83492791, 29)
		g.set_at(at.x, at.y, at.z, v & 0xFF, shade, 0, (v >> 8) & 0xFF)
		stage_of[g.index(at.x, at.y, at.z)] = v >> 16
	var out := Plan.new()
	out.kind = kind
	out.grid = g
	_lay(out, stage_of)
	if mouth != Vector3.INF:
		out.mouth = Transform3D(Basis.IDENTITY, (mouth - Vector3(lo)) * VOXEL_M)
	return out


## Fills `order` and `stage_end`: per stage the cells that touch what stands, the one nearest the middle first. A cell that
## nothing holds yet waits for the stage that brings its support; one that nothing ever holds is left out.
static func _lay(out: Plan, stage_of: PackedByteArray) -> void:
	var g := out.grid
	var mid := Vector3(g.sx, g.sy, g.sz) * 0.5
	var reach := PackedInt32Array()  # whole cells from the middle
	reach.resize(g.cells.size())
	var far := 0.0
	var first := -1
	var first_d := INF
	for i in g.cells.size():
		if g.cells[i] == 0:
			continue
		var away := (Vector3(g.coords(i)) + Vector3(0.5, 0.5, 0.5)).distance_to(mid)
		reach[i] = int(away)
		far = maxf(far, away)
		if stage_of[i] == FRAME and away < first_d:
			first = i
			first_d = away
	var seen := PackedByteArray()
	seen.resize(g.cells.size())
	var waiting: Array[Array] = []  # per stage: cells next to standing ones that belong to a later stage
	for s in LAMP + 1:
		waiting.append([])
	seen[first] = 1
	waiting[FRAME].append(first)
	var rings: Array[Array] = []  # per distance from the middle: cells ready to be laid
	for r in int(far) + 1:
		rings.append([])
	var taken := PackedInt32Array()
	taken.resize(rings.size())
	for stage in range(FRAME, LAMP + 1):
		var cur := rings.size()
		for i: int in waiting[stage]:
			rings[reach[i]].append(i)
			cur = mini(cur, reach[i])
		while cur < rings.size():
			if taken[cur] >= rings[cur].size():
				cur += 1
				continue
			var i := rings[cur][taken[cur]] as int
			taken[cur] += 1
			out.order.append(i)
			for o in g.nb:
				var j := i + o
				if g.cells[j] == 0 or seen[j] != 0:
					continue
				seen[j] = 1
				if stage_of[j] > stage:
					waiting[stage_of[j]].append(j)
				else:
					rings[reach[j]].append(j)
					cur = mini(cur, reach[j])
		out.stage_end.append(out.order.size())
	if out.order.size() < g.count:
		for i in g.cells.size():
			if g.cells[i] != 0 and seen[i] == 0:
				g.set_index(i, 0)
	var last := 0
	for i in out.order:
		last = maxi(last, reach[i])
	# a whole cell more than the farthest middle: its corner and what was rounded off
	out.radius_m = (last + 1.9) * VOXEL_M


## An open octagonal dock between two lattice rings, wide enough to lay a hull in: cranes reach in from the rings, a keel of
## workshops runs below, the control tower stands on the after ring.
static func _yard(d: Draft) -> void:
	const R := 42.0
	const Z := 24.0
	var corners: Array[Vector3] = []
	for k in 8:
		var a := TAU * (k + 0.5) / 8.0
		corners.append(Vector3(cos(a) * R, sin(a) * R, 0.0))
	for z: float in [-Z, Z]:
		var back := Vector3(0, 0, z)
		for k in 8:
			var a := corners[k] + back
			var b := corners[(k + 1) % 8] + back
			d.truss(a, b, 2.6, 8.0, FRAME, 0, 2)
			# the node at each corner: its cage, the housing, then its collar
			d.shell(a, Vector3i(6, 6, 6), FRAME)
			d.shell(a, Vector3i(9, 9, 9), SKIN)
			d.box(a, Vector3i(11, 11, 3), FITTING, Blocks.HULL, TEAL)
			# a teal sleeve round the middle of each girder
			var along := (b - a).normalized()
			var across := along.cross(Vector3.BACK)
			for s in 2:
				var m := a.lerp(b, 0.5) + along * (s - 0.5)
				for t: float in [-4.0, 4.0]:
					d.line(m + across * t + Vector3(0, 0, -4), m + across * t + Vector3(0, 0, 4), FITTING, TEAL)
					d.line(m - across * 4.0 + Vector3(0, 0, t), m + across * 4.0 + Vector3(0, 0, t), FITTING, TEAL)
			# a running light outside each corner
			d.box(a + (a - back).normalized() * 7.0, Vector3i(2, 2, 2), LAMP, Blocks.LIGHT)
			d.line((a - back).normalized() * (R + 4.0) + back, a + (a - back).normalized() * 6.0, LAMP, 0, 1, Blocks.LIGHT)
			# lamps along the inner chord, the ring one flies through
			var inward := -(a + b - back * 2.0).normalized()
			for s in range(1, 6):
				var p := a.lerp(b, s / 6.0) + inward * 4.2
				d.box(p, Vector3i(2, 2, 2), LAMP, Blocks.LIGHT)
				d.line(p, p - inward * 2.0, LAMP, 0, 1, Blocks.LIGHT)
	for k in 8:
		d.truss(corners[k] + Vector3(0, 0, -Z), corners[k] + Vector3(0, 0, Z), 1.8, 8.0, FRAME)
		var proud := corners[k].normalized()
		for z: float in [-12.0, 0.0, 12.0]:
			var p := corners[k] + Vector3(0, 0, z)
			d.box(p + proud * 4.0, Vector3i(2, 2, 2), LAMP, Blocks.LIGHT)
			d.line(p, p + proud * 4.0, LAMP, 0, 1, Blocks.LIGHT)
	# the keel below: a girder, three workshops, tanks under them, drive blocks aft
	var y := -R * cos(TAU / 16.0) - 6.0
	d.truss(Vector3(0, y, -46), Vector3(0, y, 46), 3.0, 8.0, FRAME, 0, 2)
	for z: float in [-Z, Z]:
		for x: float in [-9.0, 9.0]:
			d.line(Vector3(x, y, z), Vector3(x, y + 7.0, z), FRAME, 0, 2)
		d.line(Vector3(-16, y + 6.5, z), Vector3(16, y + 6.5, z), FRAME, 0, 2)
	for z: float in [-31.0, 0.0, 31.0]:
		var c := Vector3(0, y, z)
		d.shell(c, Vector3i(18, 10, 22), SKIN)
		d.box(c + Vector3(0, 5.5, 0), Vector3i(12, 1, 16), SKIN)
		for dz: float in [-7.0, 7.0]:
			d.box(c + Vector3(0, 0, dz), Vector3i(20, 12, 2), FITTING, Blocks.HULL, TEAL)
		var a := Vector3i(c.floor())
		for side: int in [-9, 8]:
			d.glaze(a + Vector3i(side, -1, -9), a + Vector3i(side, 1, 9))
		for x: float in [-4.5, 4.5]:
			d.tube(Vector3(x, y - 8.5, z), 2, 0.0, 4.0, -9.0, 9.0, MACHINE, Blocks.HULL, DARK)
			d.box(Vector3(x, y - 5.0, z), Vector3i(2, 2, 6), MACHINE)
			d.tube(Vector3(x, y - 8.5, z), 2, 3.0, 4.6, -1.0, 1.0, FITTING, Blocks.HULL, CYAN)
		# stock on the deck
		for x: float in [-4.0, 0.0, 4.0]:
			d.box(Vector3(x, y + 7.0, z - 3.0 + absf(x) * 0.5), Vector3i(3, 2, 8), FITTING, Blocks.HULL, DARK if x == 0.0 else 15)
	for x: float in [-6.0, 6.0]:
		d.tube(Vector3(x, y, 47), 2, 2.6, 4.2, 0.0, 7.0, MACHINE, Blocks.HULL, DARK)
		d.tube(Vector3(x, y, 47), 2, 0.0, 4.2, -1.0, 0.0, MACHINE)
		d.tube(Vector3(x, y, 47), 2, 0.0, 2.2, 0.0, 1.0, LAMP, Blocks.LIGHT)
	# radiator wings off the keel
	for side: float in [-1.0, 1.0]:
		for z: float in [-31.0, 31.0]:
			d.truss(Vector3(side * 9.0, y, z), Vector3(side * 40.0, y, z), 1.0, 6.0, MACHINE)
			for dz: float in [-6.0, 6.0]:
				d.box(Vector3(side * 27.0, y, z + dz), Vector3i(24, 1, 9), FITTING, Blocks.PLATE, NAVY)
				d.line(Vector3(side * 15.0, y, z + dz * 1.75), Vector3(side * 39.0, y, z + dz * 1.75), FITTING, 8)
			d.box(Vector3(side * 41.0, y, z), Vector3i(2, 3, 3), LAMP, Blocks.LIGHT)
	# the control tower on the after ring: a shaft that widens step by step to the cab, like a harbour tower
	var top := R * cos(TAU / 16.0)
	for x: float in [-5.0, 5.0]:
		d.line(Vector3(x, top, Z), Vector3(x * 0.4, top + 9.0, Z), FRAME, 0, 2)
	d.shell(Vector3(0, top + 5.0, Z), Vector3i(6, 12, 6), SKIN)
	var deck := top + 11.0
	d.box(Vector3(0, deck + 0.5, Z), Vector3i(10, 1, 10), SKIN)
	d.shell(Vector3(0, deck + 2.0, Z), Vector3i(14, 2, 12), SKIN)
	d.box(Vector3(0, deck + 3.5, Z), Vector3i(18, 1, 16), FITTING, Blocks.HULL, TEAL)
	d.shell(Vector3(0, deck + 6.0, Z), Vector3i(16, 4, 14), SKIN)
	var ca := Draft.corner(Vector3(0, deck + 6.0, Z), Vector3i(16, 4, 14))
	d.glaze(ca + Vector3i(0, 1, 0), ca + Vector3i(15, 2, 13), 5)
	d.box(Vector3(0, deck + 8.5, Z), Vector3i(20, 1, 18), SKIN, Blocks.HULL, DARK)
	d.box(Vector3(0, deck + 9.5, Z), Vector3i(8, 1, 8), SKIN)
	d.line(Vector3(0, deck + 10.0, Z), Vector3(0, deck + 14.0, Z), MACHINE)
	_dish(d, Vector3(5, deck + 11.0, Z), Vector3(0.3, 0.6, 0.75).normalized(), 4.0, 3.0, 4, 0, MACHINE)
	d.line(Vector3(-5, deck + 9.0, Z), Vector3(-5, deck + 13.0, Z), MACHINE)
	d.box(Vector3(0, deck + 15.0, Z), Vector3i(2, 2, 2), LAMP, Blocks.LIGHT)
	for x: float in [-9.5, 9.5]:
		for z: float in [-8.5, 8.5]:
			d.lamp(Vector3(x, deck + 9.5, Z + z))
	# cranes reaching in from the rings, each with its trolley and a claw on two cables
	for crane: Array in [[-1.0, 8.0, -Z, 22.0, 9.0], [1.0, -6.0, -Z, 26.0, 6.0], [-1.0, -10.0, Z, 30.0, 5.0],
			[1.0, 10.0, Z, 20.0, 12.0]]:
		var side := crane[0] as float
		var h := crane[1] as float
		var z := crane[2] as float
		var root := Vector3(side * R * cos(TAU / 16.0), h, z)
		var tip := Vector3(side * (R * cos(TAU / 16.0) - (crane[3] as float)), h, z)
		d.truss(root, tip, 2.0, 5.0, MACHINE, 0, 1)
		d.line(root + Vector3(0, 13.0 if h < 0.0 else -13.0, 0), tip.lerp(root, 0.3), MACHINE, 0, 2)
		d.box(tip + Vector3(0, -3.0, 0), Vector3i(6, 4, 6), MACHINE, Blocks.HULL, YELLOW)
		d.box(tip + Vector3(0, -3.0, 0), Vector3i(8, 1, 8), FITTING, Blocks.HULL, DARK)
		_claw(d, tip + Vector3(0, -5.0, 0), crane[4] as float)
		d.box(tip + Vector3(-side * 3.5, -3.0, 0), Vector3i(1, 2, 2), LAMP, Blocks.LIGHT, YELLOW)
	# two bridge cranes across the dock, above the way through
	var rail := corners[0].y
	for z: float in [-9.0, 9.0]:
		var reach := corners[0].x
		d.truss(Vector3(-reach, rail, z), Vector3(reach, rail, z), 1.2, 6.0, MACHINE)
		var tx := -14.0 if z < 0.0 else 18.0
		d.box(Vector3(tx, rail - 2.5, z), Vector3i(6, 3, 5), MACHINE, Blocks.HULL, YELLOW)
		_claw(d, Vector3(tx, rail - 4.0, z), 5.0)
		d.box(Vector3(tx + 3.5, rail - 2.5, z), Vector3i(1, 2, 2), LAMP, Blocks.LIGHT, YELLOW)


## Two cables from `top` down `drop` cells to a claw: its beam and two hooked jaws.
static func _claw(d: Draft, top: Vector3, drop: float) -> void:
	for x: float in [-1.5, 1.5]:
		d.line(top + Vector3(x, 0, 0), top + Vector3(x, -drop, 0), MACHINE, DARK)
	var at := top + Vector3(0, -drop, 0)
	d.box(at, Vector3i(7, 2, 3), MACHINE, Blocks.HULL, DARK)
	for x: float in [-3.5, 3.5]:
		d.line(at + Vector3(x, 0, 0), at + Vector3(x, -4.0, 0), MACHINE, YELLOW)
		d.line(at + Vector3(x, -4.0, 0), at + Vector3(x * 0.4, -4.0, 0), MACHINE, YELLOW)


## A stepped drum on a spine with a glazed hall in its middle, and docking arms hung with containers in every colour.
static func _exchange(d: Draft, rng: RandomNumberGenerator) -> void:
	const HALL := 24.0
	const TIP := 52.0
	d.tube(Vector3.ZERO, 1, 2.6, 4.4, -40.0, 42.0, FRAME)
	# the hall: two broad decks, the glass between them on posts
	for y: float in [-7.0, 6.0]:
		d.tube(Vector3.ZERO, 1, 0.0, HALL, y, y + 1.0, SKIN)
		d.tube(Vector3.ZERO, 1, HALL - 1.0, HALL + 2.0, y - 1.0, y + 2.0, FITTING, Blocks.HULL, TEAL)
	for k in 16:
		var a := TAU * k / 16.0
		var out := Vector3(cos(a), 0, sin(a))
		d.line(out * (HALL - 2.0) + Vector3(0, -6, 0), out * (HALL - 2.0) + Vector3(0, 6, 0), FRAME, 0, 2)
		d.line(out * 3.0 + Vector3(0, -6.5, 0), out * (HALL - 2.0) + Vector3(0, -6.5, 0), FRAME)
		d.line(out * 3.0 + Vector3(0, 6.5, 0), out * (HALL - 2.0) + Vector3(0, 6.5, 0), FRAME)
	# the hall is one window, lit from inside: two broad bands of warm panes between dark mullions
	for y in range(-6, 6):
		var row := absi(2 * y + 1) >= 3 and absi(2 * y + 1) <= 7
		for k in 144:
			var a := TAU * k / 144.0
			var at := Vector3i(floori(cos(a) * (HALL - 1.8)), y, floori(sin(a) * (HALL - 1.8)))
			var lit := row and k % 8 < 6
			d.put(at, LAMP, Blocks.LIGHT if lit else Blocks.GLASS, 1 if lit else 0)
	d.tube(Vector3.ZERO, 1, HALL - 3.6, HALL - 2.4, -6.0, 6.0, LAMP, Blocks.GLASS)
	# the steps above and below
	for step: Array in [[17.0, 7.0, 14.0], [11.0, 14.0, 22.0], [16.0, -15.0, -7.0], [9.0, -24.0, -15.0]]:
		var r := step[0] as float
		var from := step[1] as float
		var to := step[2] as float
		d.drum(Vector3.ZERO, 1, r, from, to, SKIN)
		var edge := to if from > 0.0 else from + 1.0
		d.tube(Vector3.ZERO, 1, r - 1.0, r + 1.0, edge - 1.0, edge, FITTING, Blocks.HULL, TEAL)
		var mid := floori((from + to) * 0.5)
		for k in int(r * 1.1):
			var a := TAU * k / floorf(r * 1.1)
			d.lamp(Vector3(cos(a) * (r + 0.3), mid, sin(a) * (r + 0.3)), 1)
	# the crown: a mast, a traffic halo and its antennas
	d.truss(Vector3(0, 22, 0), Vector3(0, 40, 0), 2.0, 6.0, FRAME)
	d.line(Vector3(0, 40, 0), Vector3(0, 56, 0), MACHINE, 0, 2)
	for k in 4:
		var a := TAU * k / 4.0
		d.line(Vector3(0, 34, 0), Vector3(cos(a) * 12.0, 34, sin(a) * 12.0), MACHINE)
	d.tube(Vector3.ZERO, 1, 11.0, 13.0, 33.0, 35.0, MACHINE, Blocks.HULL, TEAL)
	for k in 16:
		var a := TAU * k / 16.0
		d.lamp(Vector3(cos(a) * 13.3, 34, sin(a) * 13.3))
	for y: float in [45.0, 50.0]:
		var half := 10.0 if y == 45.0 else 6.0
		d.line(Vector3(-half, y, 0), Vector3(half, y, 0), MACHINE)
		d.line(Vector3(0, y, -half), Vector3(0, y, half), MACHINE)
		for x: float in [-half, half]:
			d.line(Vector3(x, y - 2.0, 0), Vector3(x, y + 2.0, 0), MACHINE)
			d.line(Vector3(0, y - 2.0, x), Vector3(0, y + 2.0, x), MACHINE)
			d.lamp(Vector3(x, y + 3.0, 0))
			d.lamp(Vector3(0, y + 3.0, x))
	d.box(Vector3(0, 57, 0), Vector3i(2, 2, 2), LAMP, Blocks.LIGHT)
	# the keel: tanks around the foot
	for k in 4:
		var a := TAU * (k + 0.5) / 4.0
		var at := Vector3(cos(a) * 8.0, 0, sin(a) * 8.0)
		d.tube(at, 1, 0.0, 4.6, -36.0, -25.0, MACHINE, Blocks.HULL, 15)
		d.tube(at, 1, 4.0, 5.4, -32.0, -30.0, FITTING, Blocks.HULL, 3)
		d.line(at + Vector3(0, -25, 0), Vector3(0, -23, 0), MACHINE, 0, 2)
	d.line(Vector3(0, -40, 0), Vector3(0, -52, 0), MACHINE, 0, 2)
	d.box(Vector3(0, -53, 0), Vector3i(2, 2, 2), LAMP, Blocks.LIGHT)
	# eight long arms at the hall's level, four short ones under the lower step
	for k in 8:
		var a := TAU * k / 8.0
		_arm(d, rng, Vector3(cos(a), 0, sin(a)), HALL - 2.0, TIP if k % 2 == 0 else TIP - 8.0, -6.0, 4 if k % 2 == 0 else 3)
	for k in 4:
		var a := TAU * (k + 0.5) / 4.0
		var out := Vector3(cos(a), 0, sin(a))
		d.line(out * 3.0 + Vector3(0, -20, 0), out * 9.0 + Vector3(0, -20, 0), FRAME, 0, 2)
		_arm(d, rng, out, 8.0, 34.0, -20.0, 2)
	# a cargo ring ties the long arms
	for k in 32:
		var a := TAU * k / 32.0
		var b := TAU * (k + 1) / 32.0
		d.line(Vector3(cos(a) * 37.0, -6, sin(a) * 37.0), Vector3(cos(b) * 37.0, -6, sin(b) * 37.0), MACHINE, DARK, 2)


## One docking arm from `from` to `to` cells out, at height `y`, with containers stacked `high` above and below it.
static func _arm(d: Draft, rng: RandomNumberGenerator, out: Vector3, from: float, to: float, y: float, high: int) -> void:
	var across := out.cross(Vector3.UP)
	var at := Vector3(0, y, 0)
	d.truss(at + out * from, at + out * to, 1.4, 6.0, FRAME)
	# containers in bays along the arm, both sides
	var r := maxf(from + 5.0, 30.0 if from > 12.0 else 18.0)
	while r + 7.0 < to - 3.0:
		for side: float in [-1.0, 1.0]:
			for level in high:
				if level > 0 and rng.randf() < 0.18:
					continue
				var paint := CARGO[rng.randi_range(0, CARGO.size() - 1)]
				var low := at + out * r + across * side * 4.2 + Vector3(0, level * 3.0 - 1.0, 0)
				for s in 7:
					var p := low + out * float(s)
					d.line(p - across * 1.2, p + across * 1.2, FITTING, paint, 1)
					d.line(p - across * 1.2 + Vector3.UP, p + across * 1.2 + Vector3.UP, FITTING, paint, 1)
				# its cradle
				d.line(low + out * 3.0, at + out * (r + 3.0) + Vector3(0, level * 3.0 - 1.0, 0), MACHINE, DARK)
		d.line(at + out * (r + 3.0) + Vector3(0, -1, 0), at + out * (r + 3.0) + Vector3(0, high * 3.0 - 2.0, 0), MACHINE, DARK)
		r += 9.0
	# the docking ring and the beacon at the tip
	var tip := at + out * to
	d.box(tip + out, Vector3i(5, 5, 5), SKIN)
	var face := tip + out * 4.0
	for k in 24:
		var a := TAU * k / 24.0
		var b := TAU * (k + 1) / 24.0
		d.line(face + (across * cos(a) + Vector3.UP * sin(a)) * 5.0, face + (across * cos(b) + Vector3.UP * sin(b)) * 5.0,
				MACHINE, TEAL)
	for k in 4:
		var a := TAU * (k + 0.5) / 4.0
		var spoke := (across * cos(a) + Vector3.UP * sin(a)) * 5.0
		d.line(tip + out * 2.0, face + spoke, MACHINE)
		d.line(face + spoke, face + spoke + out, LAMP, 0, 1, Blocks.LIGHT)
	d.line(tip + Vector3(0, 3, 0), tip + Vector3(0, 11, 0), MACHINE)
	d.box(tip + Vector3(0, 12, 0), Vector3i(2, 2, 2), LAMP, Blocks.LIGHT, YELLOW)


## A long mast with one great dish, a few small ones and antenna combs.
static func _array(d: Draft) -> void:
	d.truss(Vector3(0, -52, 0), Vector3(0, 52, 0), 3.0, 8.0, FRAME)
	d.tube(Vector3.ZERO, 1, 0.8, 2.2, -52.0, 52.0, SKIN)
	d.line(Vector3(0, 52, 0), Vector3(0, 59, 0), MACHINE, 0, 2)
	d.box(Vector3(0, 60, 0), Vector3i(2, 2, 2), LAMP, Blocks.LIGHT)
	# the great dish, looking a little upward, on a yoke in front of the mast
	var axis := Vector3(0, sin(deg_to_rad(24.0)), cos(deg_to_rad(24.0)))
	var vertex := Vector3(0, 2, 11)
	_dish(d, vertex, axis, 27.0, 19.0, 16, 0)
	for side: float in [-1.0, 1.0]:
		d.line(Vector3(0, -12.0, 2), vertex + Vector3(side * 8.0, -4.0, -1.0), FRAME, 0, 2)
		d.line(Vector3(0, 14.0, 2), vertex + Vector3(side * 8.0, 4.0, -1.0), FRAME, 0, 2)
	d.line(Vector3(0, 2, 0), vertex, FRAME, 0, 3)
	# the receiver house behind the yoke: a round drum with a band and a row of windows
	d.drum(Vector3(0, 2, 0), 2, 7.0, -10.0, -2.0, MACHINE)
	d.tube(Vector3(0, 2, 0), 2, 6.0, 8.0, -7.0, -5.0, FITTING, Blocks.HULL, TEAL)
	for k in 12:
		var a := TAU * k / 12.0
		d.lamp(Vector3(cos(a) * 7.3, 2.0 + sin(a) * 7.3, -8.5))
	# smaller dishes on long booms, above and below the great one
	for small: Array in [[Vector3(-30, 39, 0), Vector3(-0.3, 0.3, 0.9), 10.0], [Vector3(30, -32, 0), Vector3(0.5, 0.1, 0.85), 11.0],
			[Vector3(-24, -36, 0), Vector3(-0.7, -0.2, 0.7), 7.0], [Vector3(20, 43, 0), Vector3(0.4, 0.8, 0.45), 6.0]]:
		var at := small[0] as Vector3
		var look := (small[1] as Vector3).normalized()
		d.truss(Vector3(0, at.y, 0), at, 1.0, 5.0, MACHINE)
		d.line(at, at + look * 2.0, MACHINE, 0, 2)
		_dish(d, at + look * 2.0, look, small[2] as float, (small[2] as float) * 0.75, 8, 0)
	# antenna combs: a yard with tines that shorten towards its ends
	for comb: Array in [[55.0, 16.0, 6], [-44.0, 20.0, 7], [31.0, 14.0, 4]]:
		var y := comb[0] as float
		var half := comb[1] as float
		var tine := comb[2] as int
		var z := -4.0 if y == 31.0 else 0.0
		d.line(Vector3(0, y, 0), Vector3(0, y, z), MACHINE)
		d.line(Vector3(-half, y, z), Vector3(half, y, z), MACHINE, 0, 1)
		var x := -half
		while x <= half + 0.1:
			var long := roundf(lerpf(tine, 2.0, absf(x) / half))
			d.line(Vector3(x, y - long, z), Vector3(x, y + long, z), MACHINE)
			x += 3.5 if half < 15.0 else 4.0
		for end: float in [-half, half]:
			d.lamp(Vector3(end, y + 3.0, z))
	# the foot: the station house with its radiators
	d.drum(Vector3.ZERO, 1, 11.0, -60.0, -52.0, SKIN)
	d.tube(Vector3.ZERO, 1, 10.0, 12.5, -57.0, -55.0, FITTING, Blocks.HULL, TEAL)
	d.drum(Vector3.ZERO, 1, 7.0, -52.0, -48.0, SKIN)
	for k in 24:
		var a := TAU * k / 24.0
		d.lamp(Vector3(cos(a) * 11.3, -54, sin(a) * 11.3))
	for side: float in [-1.0, 1.0]:
		d.line(Vector3(side * 10.0, -58, 0), Vector3(side * 16.0, -58, 0), MACHINE, DARK, 2)
		d.box(Vector3(side * 25.0, -58, 0), Vector3i(20, 1, 14), FITTING, Blocks.PLATE, NAVY)
		for z: float in [-7.5, 7.5]:
			d.line(Vector3(side * 15.0, -58, z), Vector3(side * 34.0, -58, z), FITTING, 8)
	d.line(Vector3(0, -60, 0), Vector3(0, -61, 0), MACHINE, 0, 2)
	d.box(Vector3(0, -62, 0), Vector3i(2, 2, 2), LAMP, Blocks.LIGHT)
	# collars and a running light every few bays up the mast
	for y in range(-44, 52, 12):
		d.tube(Vector3.ZERO, 1, 2.2, 4.6, y, y + 1.0, FITTING, Blocks.HULL, TEAL)
		for side: float in [-4.6, 4.6]:
			d.lamp(Vector3(side, y, 0))
			d.lamp(Vector3(0, y, side))


## A dish of `r` cells with its focus `f` out from the vertex along `axis`: bowl, rim, ribs on the back, feed on struts.
static func _dish(d: Draft, vertex: Vector3, axis: Vector3, r: float, f: float, ribs: int, paint: int, stage: int = 0) -> void:
	var u := axis.cross(Vector3.UP if absf(axis.y) < 0.9 else Vector3.RIGHT).normalized()
	var v := u.cross(axis)
	var depth := r * r / (4.0 * f)
	# rings of samples close enough together that the cells hang together by their faces
	var rings := ceili(r * 2.2)
	var last: Array[Vector3] = []
	var around := ceili(TAU * r * 2.2)
	for k in rings + 1:
		var rr := r * float(k) / float(rings)
		var row: Array[Vector3] = []
		for s in around:
			var a := TAU * s / around
			var p := vertex + axis * (rr * rr / (4.0 * f)) + (u * cos(a) + v * sin(a)) * rr
			row.append(p)
			var q := Vector3i(p.floor())
			d.put(q, stage if stage > 0 else SKIN, Blocks.HULL, paint)
			d.put(Vector3i((p - axis * 0.6).floor()), stage if stage > 0 else SKIN, Blocks.HULL, paint)
		last = row
	for s in around:
		d.line(last[s], last[(s + 1) % around], stage if stage > 0 else FRAME, TEAL, 2 if r > 20.0 else 1)
	for k in ribs:
		var a := TAU * k / ribs
		var dir := u * cos(a) + v * sin(a)
		var prev := vertex - axis * 2.0
		for s in range(1, 7):
			var rr := r * s / 6.0
			var next := vertex + axis * (rr * rr / (4.0 * f) - 2.0 * (1.0 - s / 6.0) - 1.0) + dir * rr
			d.line(prev, next, stage if stage > 0 else FRAME)
			prev = next
		d.line(prev, vertex + axis * depth + dir * r, stage if stage > 0 else FRAME)
	d.line(vertex - axis * 2.0, vertex, stage if stage > 0 else FRAME, 0, 2)
	# the feed at the focus on a tripod, one leg up
	var focus := vertex + axis * f
	var reach := r * 0.7
	for k in 3:
		var a := TAU * k / 3.0 + PI * 0.5
		d.line(vertex + axis * (reach * reach / (4.0 * f)) + (u * cos(a) + v * sin(a)) * reach, focus, maxi(stage, MACHINE))
	var big := 3 if r > 20.0 else 2
	d.box(focus, Vector3i(big, big, big), maxi(stage, MACHINE), Blocks.HULL, TEAL)
	d.line(focus, focus + axis * (big + 1.0), maxi(stage, MACHINE))
	if r > 20.0:
		d.box(focus + axis * (big + 2.0), Vector3i(2, 2, 2), LAMP, Blocks.LIGHT)
		# lamps standing out of the rim, seen from the front and from behind
		for k in 16:
			var a := TAU * (k + 0.5) / 16.0
			var out := u * cos(a) + v * sin(a)
			d.box(vertex + axis * depth + out * (r + 1.5), Vector3i(2, 2, 2), LAMP, Blocks.LIGHT)
			d.line(vertex + axis * depth + out * r, vertex + axis * depth + out * (r + 1.5), LAMP, 0, 1, Blocks.LIGHT)


## His gate: two heavy rings bound together, a pylon up, down and to each side, and a four-pointed star of light strung
## from tip to tip.
static func _gate(d: Draft) -> void:
	const IN := 27.0
	const OUT := 34.0
	const TIP := 55.0
	for z: float in [-7.0, 7.0]:
		var centre := Vector3(0, 0, z)
		for y in range(-OUT - 1, OUT + 1):
			for x in range(-OUT - 1, OUT + 1):
				var r := Vector2(x + 0.5, y + 0.5).length()
				if r < IN or r >= OUT:
					continue
				var a := fposmod(atan2(y + 0.5, x + 0.5), TAU / 24.0) * r
				for k in range(-3, 3):
					var edge_r := r < IN + 1.5 or r >= OUT - 1.5   # wide enough that a circle of cells hangs together
					var edge_z := k == -3 or k == 2
					if edge_r or edge_z:
						var frame := (edge_r and edge_z) or a < 1.4
						d.put(Vector3i(x, y, int(z) + k), FRAME if frame else SKIN)
		# the armour collar outside, teal, broken at every second frame
		for y in range(-OUT - 3, OUT + 3):
			for x in range(-OUT - 3, OUT + 3):
				var r := Vector2(x + 0.5, y + 0.5).length()
				if r >= OUT and r < OUT + 1.6 and fposmod(atan2(y + 0.5, x + 0.5), TAU / 24.0) > TAU / 96.0:
					for k in range(-2, 2):
						d.put(Vector3i(x, y, int(z) + k), FITTING, Blocks.HULL, TEAL)
		# a teal ring proud of the outer face
		d.tube(centre, 2, IN + 2.8, IN + 4.4, 3.0 if z > 0.0 else -4.0, 4.0 if z > 0.0 else -3.0, FITTING, Blocks.HULL, TEAL)
		# the light on the inner face
		d.tube(centre, 2, IN - 1.3, IN, 0.0, 1.0, LAMP, Blocks.LIGHT)
	# coils and ties between the rings
	for k in 16:
		var a := TAU * (k + 0.5) / 16.0
		var out := Vector3(cos(a), sin(a), 0)
		d.line(out * (OUT - 2.0) + Vector3(0, 0, -5), out * (OUT - 2.0) + Vector3(0, 0, 5), FRAME, 0, 2)
		d.box(out * (IN + 2.5), Vector3i(4, 4, 8), MACHINE, Blocks.HULL, DARK)
		d.box(out * (IN - 0.2), Vector3i(3, 3, 3), MACHINE, Blocks.HULL, CYAN if k % 2 == 0 else DARK)
	# the pylons: tapering, two ridges of light along each, a beacon at the tip
	var tips: Array[Vector3] = []
	for k in 4:
		var a := TAU * k / 4.0
		var out := Vector3(roundf(cos(a)), roundf(sin(a)), 0)
		var across := Vector3(-out.y, out.x, 0)
		var root := out * (OUT - 1.0)
		var tip := out * TIP
		tips.append(tip)
		for side: float in [-1.0, 1.0]:
			for face: float in [-1.0, 1.0]:
				d.line(root + across * side * 8.0 + Vector3(0, 0, face * 9.0), tip + across * side * 2.0 + Vector3(0, 0, face * 2.0),
						FRAME, 0, 2)
		var steps := 40
		for s in steps + 1:
			var t := float(s) / steps
			var p := root.lerp(tip, t)
			var wide := lerpf(8.0, 2.0, t)
			var deep := lerpf(9.0, 2.0, t)
			# skin over the two faces seen along the flight, the sides left open
			for face: float in [-1.0, 1.0]:
				var mid := p + Vector3(0, 0, face * deep)
				d.line(mid - across * wide, mid + across * wide, SKIN)
				if s % 14 == 7:
					d.line(mid - across * (wide + 1.0) + Vector3(0, 0, face), mid + across * (wide + 1.0) + Vector3(0, 0, face),
							FITTING, TEAL)
				if s % 3 == 1 and t < 0.92:
					d.line(mid, mid + Vector3(0, 0, face), LAMP, 0, 1, Blocks.LIGHT)
			if s % 9 == 0:
				d.line(p + Vector3(0, 0, -deep), p + Vector3(0, 0, deep), FRAME)
				d.line(p - across * wide + Vector3(0, 0, -deep), p + across * wide + Vector3(0, 0, -deep), FRAME)
				d.line(p - across * wide + Vector3(0, 0, deep), p + across * wide + Vector3(0, 0, deep), FRAME)
		d.shell(tip, Vector3i(6, 6, 6), FRAME)
		d.box(tip + out * 2.0, Vector3i(6, 6, 6), MACHINE, Blocks.HULL, DARK)
		d.line(tip + out * 4.0, tip + out * 5.0, MACHINE, 0, 2)
		d.box(tip + out * 6.0, Vector3i(2, 2, 2), LAMP, Blocks.LIGHT)
	# the frame of light: from each tip to the next, bowed in towards the rings
	for k in 4:
		var a := tips[k]
		var b := tips[(k + 1) % 4]
		var pull := (a + b) * 0.54
		var prev := a
		var lit := 0
		for n in range(1, 33):
			var t := n / 32.0
			var next := a.lerp(pull, t).lerp(pull.lerp(b, t), t)
			d.line(prev, next, FRAME, 0, 2)
			var inward := -((prev + next) * 0.5).normalized()
			if n % 4 != 0:
				d.line(prev + inward * 1.5, next + inward * 1.5, LAMP, 0, 1, Blocks.LIGHT)
				lit += 1
			prev = next
