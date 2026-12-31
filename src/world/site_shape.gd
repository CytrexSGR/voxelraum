class_name SiteShape
extends RefCounted
## The four kinds of faction building sites as grids of large blocks (docs/plan-sandbox-8-sites.md), drawn and laid with the
## means of `WorkShape`: the same five stages, the same plan, the same for every save.
##
## Plating carries `HULL_PAINT` and collars `TRIM_PAINT`: stand-ins the site swaps for the colours of its faction. Every other
## paint is the shape's own (glow, ore, gardens, cranes).

const KINDS: Array[String] = ["foundry", "dockyard", "bastion", "habitat"]
const HULL_PAINT := 6
const TRIM_PAINT := 5

## Salt of the random choices.
const SALT := 0x51E54A9E
const FRAME := WorkShape.FRAME
const SKIN := WorkShape.SKIN
const MACHINE := WorkShape.MACHINE
const FITTING := WorkShape.FITTING
const LAMP := WorkShape.LAMP
const DARK := WorkShape.DARK
const YELLOW := WorkShape.YELLOW
const NAVY := WorkShape.NAVY
const WARM := 1
const AMBER := 2
const ORANGE := 3
const RED := 4
const CYAN := WorkShape.CYAN
const GREEN := 11
const LEAF := 12

static var _plans: Dictionary = {}


## The plan of a kind, made once. Safe on a worker as long as nobody asks for the same kind at the same time.
static func plan(kind: String) -> WorkShape.Plan:
	if not _plans.has(kind):
		_plans[kind] = _make(kind)
	return _plans[kind] as WorkShape.Plan


static func _make(kind: String) -> WorkShape.Plan:
	return WorkShape._finish(kind, _draw(kind), Vector3.INF)


static func _draw(kind: String) -> WorkShape.Draft:
	var d := WorkShape.Draft.new()
	var rng := Galaxy.make_rng(Galaxy.mix(SALT, KINDS.find(kind)))
	match kind:
		"foundry":
			_foundry(d, rng)
		"dockyard":
			_dockyard(d, rng)
		"bastion":
			_bastion(d)
		"habitat":
			_habitat(d, rng)
	return d


# --- pieces ---------------------------------------------------------------------------------------

## A beam of rectangular section from `a` to `b`, `half` wide and `tall` high to each side; `wall` cells thick, 0 is solid.
static func _beam(d: WorkShape.Draft, a: Vector3, b: Vector3, half: float, tall: float, stage: int, paint: int,
		wall: float = 1.0, id: int = Blocks.HULL) -> void:
	var along := (b - a).normalized()
	var side := along.cross(Vector3.UP if absf(along.y) < 0.9 else Vector3.RIGHT).normalized()
	var up := side.cross(along)
	var long := a.distance_to(b)
	var pad := Vector3.ONE * (maxf(half, tall) * 1.5 + 1.0)
	var lo := Vector3i((a.min(b) - pad).floor())
	var hi := Vector3i((a.max(b) + pad).ceil())
	for z in range(lo.z, hi.z):
		for y in range(lo.y, hi.y):
			for x in range(lo.x, hi.x):
				var p := Vector3(x + 0.5, y + 0.5, z + 0.5) - a
				var t := p.dot(along)
				var s := absf(p.dot(side))
				var u := absf(p.dot(up))
				if t < 0.0 or t > long or s > half or u > tall:
					continue
				if wall > 0.0 and s <= half - wall and u <= tall - wall and t >= wall and t <= long - wall:
					continue
				d.put(Vector3i(x, y, z), stage, id, paint)


## An eight-sided deck from `y0` to `y1`: cells between `r_in` and `r_out`, measured to the flats.
static func _octagon(d: WorkShape.Draft, r_in: float, r_out: float, y0: int, y1: int, stage: int, id: int, paint: int) -> void:
	var n := ceili(r_out)
	for z in range(-n, n):
		for x in range(-n, n):
			var ax := absf(x + 0.5)
			var az := absf(z + 0.5)
			var r := maxf(maxf(ax, az), (ax + az) * 0.7071)
			if r < r_in or r >= r_out:
				continue
			for y in range(y0, y1):
				d.put(Vector3i(x, y, z), stage, id, paint)


## A round dome of `r` cells over `centre` towards `up`: glass panes, ribs, and a garden on its floor.
static func _garden(d: WorkShape.Draft, rng: RandomNumberGenerator, centre: Vector3, up: Vector3, r: float) -> void:
	var n := ceili(r) + 1
	var mid := Vector3i(centre.floor())
	var u := up.cross(Vector3.BACK if absf(up.z) < 0.9 else Vector3.RIGHT).normalized()
	var v := up.cross(u)
	for z in range(-n, n + 1):
		for y in range(-n, n + 1):
			for x in range(-n, n + 1):
				var c := mid + Vector3i(x, y, z)
				var p := Vector3(c) + Vector3.ONE * 0.5 - centre
				var h := p.dot(up)
				var away := p.length()
				if h < -0.5 or away > r + 0.2:
					continue
				if h < 0.9:
					d.put(c, SKIN, Blocks.HULL, TRIM_PAINT if away > r - 1.3 else GREEN)
				elif away > r - 1.5:
					var rib := absf(p.dot(u)) < 0.8 or absf(p.dot(v)) < 0.8
					if rib:
						d.put(c, FITTING, Blocks.HULL, GREEN)
					elif h < r * 0.55:
						d.put(c, LAMP, Blocks.GREEN_GLASS)
	# trees of different heights under the glass, seen through the open crown
	for k in int(r * r * 0.5):
		var a := rng.randf() * TAU
		var rr := sqrt(rng.randf()) * (r - 2.0)
		var base := centre + (u * cos(a) + v * sin(a)) * rr + up
		var tall := 1.0 + rng.randf() * maxf(r - rr - 3.0, 0.0) * 0.6
		d.line(base, base + up * tall, MACHINE, LEAF if k % 3 == 0 else GREEN, 2 if k % 4 == 0 else 1)
		if k % 4 == 1:
			_lamp_on(d, base + up * (tall + 2.5), base, GREEN)


## Dark joints in the plating of the box from `a` to `b`: every `every` cells across `axis`.
static func _seams(d: WorkShape.Draft, a: Vector3i, b: Vector3i, axis: int, every: int, paint: int = DARK) -> void:
	for p: Vector3i in d.cells:
		if p.clamp(a, b) != p or posmod(p[axis], every) != 0:
			continue
		var v := d.cells[p] as int
		if (v >> 16) == SKIN and (v & 0xFF) != Blocks.GLASS:
			d.set_cell(p, SKIN, v & 0xFF, paint)


## A lamp on the first thing drawn when coming in from `from` towards `to`.
static func _lamp_on(d: WorkShape.Draft, from: Vector3, to: Vector3, paint: int) -> void:
	var last := Vector3i(from.floor())
	for k in range(1, 61):
		var at := Vector3i(from.lerp(to, k / 60.0).floor())
		var step := at - last
		if step == Vector3i.ZERO:
			continue
		if d.cells.has(at):
			# walk the corner steps so the lamp ends up face to face with what it sits on
			for axis in 3:
				var q := last
				q[axis] += step[axis]
				if q == at:
					break
				if not d.cells.has(q):
					last = q
				else:
					break
			d.put(last, LAMP, Blocks.LIGHT, paint)
			return
		last = at


static func _beacon(d: WorkShape.Draft, at: Vector3, paint: int = 0) -> void:
	d.box(at, Vector3i(2, 2, 2), LAMP, Blocks.LIGHT, paint)


# --- the foundry ----------------------------------------------------------------------------------

## A smelting works along x: a long gabled hall with furnaces open to +z, a great crucible at its head, three unequal
## stacks at its tail, ore bunkers behind it with belts up into the roof, and an intake boom.
static func _foundry(d: WorkShape.Draft, rng: RandomNumberGenerator) -> void:
	const HW := 10   # half width of the hall
	const EAVE := 9
	const RIDGE := 16
	const X0 := -26
	const X1 := 24
	# keel
	d.truss(Vector3(-44, -10, 0), Vector3(34, -10, 0), 3.0, 11.0, FRAME)
	# portal frames of the hall
	for x in range(X0, X1 + 1, 10):
		for side: int in [-HW, HW - 1]:
			d.line(Vector3(x, -10, side), Vector3(x, EAVE, side), FRAME)
			d.line(Vector3(x, EAVE, side), Vector3(x, RIDGE, 0), FRAME)
		d.line(Vector3(x, -8, -HW), Vector3(x, -8, HW - 1), FRAME)
	for at: Vector2 in [Vector2(EAVE, -HW), Vector2(EAVE, HW - 1), Vector2(-8, -HW), Vector2(-8, HW - 1), Vector2(RIDGE, 0)]:
		d.line(Vector3(X0, at.x, at.y), Vector3(X1, at.x, at.y), FRAME)
	# walls, floor, gables and the roof in two pitches
	for x in range(X0, X1 + 2):
		for y in range(-8, EAVE + 1):
			for z: int in [-HW, HW]:
				d.put(Vector3i(x, y, z), SKIN, Blocks.HULL, HULL_PAINT)
		for z in range(-HW, HW + 1):
			if posmod(x, 5) < 2:
				d.put(Vector3i(x, -8, z), SKIN, Blocks.HULL, HULL_PAINT)
			var top := EAVE + roundi((RIDGE - EAVE) * (1.0 - absf(z) / HW))
			d.put(Vector3i(x, top, z), SKIN, Blocks.HULL, HULL_PAINT)
			if x == X0 or x == X1 + 1:
				for y in range(-8, top):
					d.put(Vector3i(x, y, z), SKIN, Blocks.HULL, HULL_PAINT)
	_seams(d, Vector3i(X0, -8, -HW), Vector3i(X1 + 1, RIDGE, HW), 0, 5)
	# eaves and ridge vents
	for z: int in [-HW - 1, HW + 1]:
		d.box(Vector3(-1, EAVE + 0.5, z), Vector3i(52, 2, 1), FITTING, Blocks.HULL, TRIM_PAINT)
	for x in range(X0 + 5, X1 - 2, 10):
		d.shell(Vector3(x, RIDGE + 2.0, 0), Vector3i(6, 4, 8), MACHINE, Blocks.HULL, DARK)
		d.box(Vector3(x, RIDGE + 4.5, 0), Vector3i(8, 1, 10), FITTING, Blocks.HULL, TRIM_PAINT)
		d.lamp(Vector3(x, RIDGE + 5, 4), ORANGE)
		d.lamp(Vector3(x, RIDGE + 5, -5), ORANGE)
	# the furnaces: an armoured porch with a deep glowing maw, four to the front
	for x0: int in [-24, -12, 0, 12]:  # the fourth stands short of the crucible
		_maw(d, x0, HW, 1, 11, 12)
	# two smaller ones low at the back
	for x0: int in [-20, -4]:
		_maw(d, x0, HW, -1, 9, 7)
	# the crucible at the head: a fat drum on the axis, its charge open to the front
	var head := Vector3(0, 2, 0)
	d.tube(head, 0, 9.4, 10.6, X1 + 2, 42.0, SKIN, Blocks.HULL, HULL_PAINT)
	for x: float in [29.0, 39.0]:
		d.tube(head, 0, 10.3, 12.2, x, x + 1.6, FITTING, Blocks.ARMOR, TRIM_PAINT)
	for k in 10:
		var a := TAU * k / 10.0
		var n := Vector3(0, sin(a), cos(a))
		_lamp_on(d, head + n * 16.0 + Vector3(34.5, 0, 0), head + Vector3(34.5, 0, 0), AMBER)
	d.tube(head, 0, 7.0, 10.6, 42.0, 45.0, SKIN, Blocks.ARMOR, DARK)
	d.tube(head, 0, 0.0, 9.6, 38.0, 39.0, MACHINE, Blocks.HULL, DARK)
	d.tube(head, 0, 0.0, 7.0, 39.0, 40.0, LAMP, Blocks.LIGHT, ORANGE)
	for z: float in [-9.0, 8.0]:
		d.line(Vector3(30, -10, z), Vector3(30, -3, z), FRAME, 0, 2)
		d.line(Vector3(30, -10, 0), Vector3(30, -10, z), FRAME, 0, 2)
	# the intake boom above the crucible, with its grab
	d.truss(Vector3(18, 17, 0), Vector3(48, 30, 0), 2.0, 5.0, MACHINE)
	d.line(Vector3(20, 14, 0), Vector3(20, 34, 0), MACHINE, 0, 2)
	d.line(Vector3(20, 34, 0), Vector3(46, 30, 0), MACHINE, DARK)
	d.box(Vector3(48, 29, 0), Vector3i(6, 5, 6), MACHINE, Blocks.HULL, YELLOW)
	WorkShape._claw(d, Vector3(48, 26, 0), 11.0)
	_beacon(d, Vector3(20, 35.5, 0), RED)
	# three stacks of unequal height at the tail, ducted into the hall
	for s: Array in [[-37.0, -5.0, 52.0, 5.0], [-33.0, 8.0, 36.0, 4.0], [-43.0, 6.0, 24.0, 3.2]]:
		_stack(d, Vector3(s[0] as float, 0, s[1] as float), s[2] as float, s[3] as float)
	d.line(Vector3(-37, 6, -5), Vector3(X0, 6, -5), MACHINE, DARK, 4)
	d.line(Vector3(-33, 1, 8), Vector3(X0, 1, 6), MACHINE, DARK, 2)
	d.line(Vector3(-43, -3, 6), Vector3(-37, -3, -5), MACHINE, DARK, 2)
	d.truss(Vector3(-37, 26, -5), Vector3(-33, 26, 8), 0.8, 5.0, MACHINE)
	# the tail house under the stacks
	d.shell(Vector3(-36, -6, 1), Vector3i(16, 8, 18), SKIN, Blocks.HULL, HULL_PAINT)
	_seams(d, Vector3i(-45, -10, -9), Vector3i(-27, -2, 11), 0, 4)
	d.box(Vector3(-36, -1, 1), Vector3i(20, 1, 2), FITTING, Blocks.HULL, TRIM_PAINT)
	for x in range(-44, -27, 3):
		d.lamp(Vector3(x, -6, 10), AMBER)
	# ore bunkers behind: hoppers with the ore heaped in them and a belt each up into the roof
	var feeds: Array[Array] = [[-13.0, 7.0], [4.0, 8.0], [19.0, 5.5]]
	for f: Array in feeds:
		var x := f[0] as float
		var r := f[1] as float
		var z := -HW - r - 4.0
		var at := Vector3(x, 0, z)
		d.truss(Vector3(x, -10, -HW), Vector3(x, -10, z), 1.6, 6.0, FRAME)
		d.truss(Vector3(x, -10, z), Vector3(x, -18, z), 1.6, 5.0, FRAME)
		for k in 4:
			var a := TAU * (k + 0.5) / 4.0
			var rim := at + Vector3(cos(a) * (r - 1.0), 0, sin(a) * (r - 1.0))
			d.line(rim + Vector3(0, -6, 0), rim + Vector3(0, 6, 0), FRAME)
			d.line(rim + Vector3(0, -6, 0), Vector3(x, -16, z), FRAME)
		d.tube(at, 1, r - 1.05, r, -5.0, 6.0, SKIN, Blocks.HULL, HULL_PAINT)
		for k in 6:
			d.tube(at, 1, maxf(r - 2.0 - k, 0.0), r - k, -6.0 - k, -5.0 - k, SKIN, Blocks.HULL, DARK)
		d.tube(at, 1, r - 0.6, r + 1.0, 4.0, 6.0, FITTING, Blocks.HULL, TRIM_PAINT)
		d.tube(at, 1, r - 0.6, r + 0.8, -4.0, -3.0, FITTING, Blocks.HULL, YELLOW)
		# the heap
		for k in 5:
			var out := r - 1.4 - k * 1.3
			d.tube(at + Vector3(rng.randf() - 0.5, 0, rng.randf() - 0.5), 1, maxf(out - 2.4, 0.0), out, 4.0 + k, 5.0 + k,
					MACHINE, Blocks.IRON)
		for k in 6:
			var a := TAU * k / 6.0
			var out := Vector3(cos(a), 0, sin(a))
			_lamp_on(d, at + out * (r + 4.0) + Vector3(0, 5, 0), at + Vector3(0, 5, 0), ORANGE)
		var from := at + Vector3(0, 8, 2)
		var to := Vector3(x + 4.0, RIDGE - 1.0, -4)
		d.truss(from, to, 1.2, 4.0, MACHINE)
		d.line(from + Vector3(0, 1, 0), to + Vector3(0, 1, 0), MACHINE, DARK, 2)
		d.box(from + Vector3(0, 2, -1), Vector3i(5, 4, 5), MACHINE, Blocks.HULL, YELLOW)
		d.lamp(from + Vector3(0, 4, 0), AMBER)
	d.truss(Vector3(-13, -2, -HW - 12), Vector3(20, -2, -HW - 10), 1.0, 6.0, MACHINE)
	# radiator fins under the tail, unequal
	for f: Array in [[-40.0, 20], [-33.0, 15], [-26.0, 10]]:
		var x := f[0] as float
		var drop := f[1] as int
		d.line(Vector3(x, -10, 0), Vector3(x, -12 - drop, 0), FRAME, 0, 2)
		d.box(Vector3(x, -13 - drop * 0.5, 0), Vector3i(1, drop, 14), FITTING, Blocks.PLATE, NAVY)
		for z: float in [-7.5, 7.5]:
			d.line(Vector3(x, -12, z), Vector3(x, -13 - drop, z), FITTING, TRIM_PAINT)
		d.line(Vector3(x, -12, -7), Vector3(x, -12, 7), FITTING, TRIM_PAINT)
		_beacon(d, Vector3(x, -14 - drop, 0), ORANGE)
	# tanks under the middle of the keel
	for x: float in [-6.0, 14.0]:
		d.tube(Vector3(x, -17, 0), 2, 3.3, 4.6, -9.0, 9.0, MACHINE, Blocks.HULL, 15)
		for end: float in [-9.0, 8.0]:
			d.tube(Vector3(x, -17, 0), 2, 0.0, 3.6, end, end + 1.0, MACHINE, Blocks.HULL, 15)
		d.tube(Vector3(x, -17, 0), 2, 4.0, 5.4, -2.0, 0.0, FITTING, Blocks.HULL, ORANGE)
		d.line(Vector3(x, -10, 0), Vector3(x, -13, 0), FRAME, 0, 3)


## One furnace mouth in the wall at `z = side * hw`, `wide` x `tall` cells from x0, standing proud of the hall.
static func _maw(d: WorkShape.Draft, x0: int, hw: int, side: int, wide: int, tall: int) -> void:
	var y0 := -7
	var deep := 5 if side > 0 else 3
	# cut the wall open
	for x in range(x0 + 1, x0 + wide - 1):
		for y in range(y0 + 1, y0 + tall - 1):
			d.cells.erase(Vector3i(x, y, side * hw))
	for x in range(x0, x0 + wide):
		for y in range(y0, y0 + tall):
			var rim := x == x0 or x == x0 + wide - 1 or y == y0 or y == y0 + tall - 1
			var back := Vector3i(x, y, side * (hw - 3))
			d.put(back, SKIN, Blocks.HULL, DARK)
			for k in range(-2, deep):
				if rim:
					d.put(Vector3i(x, y, side * (hw + k)), SKIN, Blocks.ARMOR, DARK)
			if rim:
				d.put(Vector3i(x, y, side * (hw + deep)), FITTING, Blocks.ARMOR, TRIM_PAINT)
				continue
			# the melt: bright low in the maw, broken by the charging bars
			var h := y - y0
			if h <= tall * 0.72 and (x - x0) % 4 != 0:
				d.put(Vector3i(x, y, side * (hw - 2)), LAMP, Blocks.LIGHT, ORANGE if h > 3 else AMBER)
			if (x - x0) % 4 == 0:
				d.put(Vector3i(x, y, side * (hw - 2)), MACHINE, Blocks.HULL, DARK)
	# the slag tongue in front
	d.box(Vector3(x0 + wide * 0.5, y0 - 0.5, side * (hw + deep + 1.5)), Vector3i(wide - 4, 1, 4), MACHINE, Blocks.HULL, DARK)
	for x in range(x0 + 3, x0 + wide - 3, 2):
		d.lamp(Vector3(x, y0, side * (hw + deep + 3)), ORANGE)
	# a hood over the mouth
	d.box(Vector3(x0 + wide * 0.5, y0 + tall + 0.5, side * (hw + deep * 0.5)), Vector3i(wide, 1, deep), MACHINE, Blocks.HULL, HULL_PAINT)


## A stack from the keel up to `top`, hollow, banded, with a glow in its throat.
static func _stack(d: WorkShape.Draft, at: Vector3, top: float, r: float) -> void:
	d.line(Vector3(at.x, -10, 0), Vector3(at.x, -10, at.z), FRAME, 0, 2)
	for k in 4:
		var a := TAU * k / 4.0
		var off := Vector3(cos(a), 0, sin(a)) * (r - 0.8)
		d.line(at + off + Vector3(0, -10, 0), at + off + Vector3(0, top, 0), FRAME)
	d.tube(at, 1, r - 1.05, r, -2.0, top, SKIN, Blocks.HULL, HULL_PAINT)
	var y := 12.0
	while y < top - 6.0:
		d.tube(at, 1, r - 0.3, r + 1.0, y, y + 2.0, FITTING, Blocks.HULL, TRIM_PAINT)
		y += 11.0
	d.tube(at, 1, r - 0.6, r + 1.4, top - 3.0, top, FITTING, Blocks.ARMOR, DARK)
	d.tube(at, 1, 0.0, r - 1.0, top - 3.0, top - 2.0, MACHINE, Blocks.HULL, DARK)
	d.tube(at, 1, 0.0, r - 1.4, top - 2.0, top - 1.0, LAMP, Blocks.LIGHT, ORANGE)
	for k in 4:
		var a := TAU * (k + 0.5) / 4.0
		d.lamp(at + Vector3(cos(a) * (r + 1.0), top, sin(a) * (r + 1.0)), RED)


# --- the dockyard ---------------------------------------------------------------------------------

## Half the beam of the hull on the slip at `x`: blunt aft, a long pointed bow.
static func _beam_at(x: float) -> float:
	if x < -26.0:
		return 11.0
	if x < 4.0:
		return 14.0
	return maxf(14.0 * (1.0 - (x - 4.0) / 40.0), 1.5)


## A ribcage of five open claws along x with a half-built hull in it: plated in primer aft, bare frames forward. Two gantries
## run over the open top, two unequal workshop towers stand at the after end.
static func _dockyard(d: WorkShape.Draft, rng: RandomNumberGenerator) -> void:
	const R := 24.0
	const OPEN := 56.0   # degrees from level at which a rib ends
	const RIBS: Array[float] = [-38.0, -19.0, 0.0, 19.0, 38.0]
	const FROM := 180.0 - OPEN
	for k in RIBS.size():
		var x := RIBS[k]
		var steps := 12
		for s in steps:
			var a := deg_to_rad(lerpf(FROM, 360.0 + OPEN, float(s) / steps))
			var b := deg_to_rad(lerpf(FROM, 360.0 + OPEN, float(s + 1) / steps))
			var na := Vector3(0, sin(a), cos(a))
			var nb := Vector3(0, sin(b), cos(b))
			var pa := Vector3(x, 0, 0) + na * R
			var pb := Vector3(x, 0, 0) + nb * R
			d.line(pa, pb, FRAME, 0, 2)
			# the armoured back of the rib, standing off it in steps
			if s % 3 != 0:
				d.line(pa + na * 2.0, pb + nb * 2.0, SKIN, HULL_PAINT, 2)
				d.line(pa + na * 3.6, pb + nb * 3.6, FITTING, TRIM_PAINT)
			else:
				d.line(pa + na * 1.5, pb + nb * 1.5, SKIN, HULL_PAINT)
			d.lamp(pa - na * 1.6, CYAN if k % 2 == 0 else WARM)
		# each end hooks in over the slip
		for end: float in [FROM, 360.0 + OPEN]:
			var a := deg_to_rad(end)
			var n := Vector3(0, sin(a), cos(a))
			var p := Vector3(x, 0, 0) + n * R
			var tip := p + Vector3(0, 9.0, -signf(n.z) * 7.0)
			d.line(p, tip, FRAME, 0, 2)
			d.box(p + n * 1.0, Vector3i(4, 4, 4), FITTING, Blocks.HULL, TRIM_PAINT)
			d.box(tip, Vector3i(4, 2, 2), FITTING, Blocks.HULL, TRIM_PAINT)
			_beacon(d, tip + Vector3(0, 2.5, 0), RED)
	for deg: float in [210.0, 270.0, 330.0]:
		var a := deg_to_rad(deg)
		var off := Vector3(0, sin(a), cos(a)) * (R + 1.0)
		d.truss(Vector3(-40, 0, 0) + off, Vector3(40, 0, 0) + off, 1.2, 9.5, FRAME)
	# the stores slung under the cage
	d.line(Vector3(-40, -32, 0), Vector3(40, -32, 0), FRAME, 0, 2)
	for x in RIBS:
		d.line(Vector3(x, -32, 0), Vector3(x, -R, 0), FRAME, 0, 2)
	for x: float in [-20.0, 16.0]:
		d.shell(Vector3(x, -32, 0), Vector3i(12, 7, 12), SKIN, Blocks.HULL, HULL_PAINT)
		d.box(Vector3(x, -32, 0), Vector3i(3, 9, 14), FITTING, Blocks.HULL, TRIM_PAINT)
		for z: float in [-6.5, 6.0]:
			for dx: float in [-4.0, -2.0, 2.0, 4.0]:
				d.lamp(Vector3(x + dx, -31, z), WARM)
	_slip(d, rng)
	# cradles: the hull is held from the ribs
	for x: float in [-19.0, 0.0, 19.0]:
		var half := _beam_at(x)
		for side: float in [-1.0, 1.0]:
			d.line(Vector3(x, -3, side * (half - 1.0)), Vector3(x, -3, side * (R + 1.0)), FRAME, DARK, 2)
			d.box(Vector3(x, -3, side * (half + 1.5)), Vector3i(3, 4, 2), MACHINE, Blocks.HULL, YELLOW)
		d.line(Vector3(x, -8, 0), Vector3(x, -R - 1.0, 0), FRAME, DARK, 2)
	# rails along the ends of the ribs, two gantries with their grabs
	var up := R * sin(deg_to_rad(OPEN))
	var across := R * cos(deg_to_rad(OPEN))
	for side: float in [-1.0, 1.0]:
		d.line(Vector3(-40, up, side * across), Vector3(40, up, side * across), MACHINE, DARK)
	for g: Array in [[-9.0, -5.0, 6.0], [28.0, 4.0, 13.0]]:
		var x := g[0] as float
		var at := g[1] as float
		var deck := up + 7.0
		for side: float in [-1.0, 1.0]:
			d.box(Vector3(x, up + 3.0, side * across), Vector3i(5, 7, 4), MACHINE, Blocks.HULL, YELLOW)
			_beacon(d, Vector3(x, deck + 2.5, side * (across + 4.0)), AMBER)
		d.truss(Vector3(x, deck, -across - 4.0), Vector3(x, deck, across + 4.0), 1.6, 5.0, MACHINE, YELLOW)
		d.box(Vector3(x, deck - 3.0, at), Vector3i(6, 4, 6), MACHINE, Blocks.HULL, YELLOW)
		WorkShape._claw(d, Vector3(x, deck - 5.0, at), g[2] as float)
	# a plate on its way in, in the forward grab
	d.box(Vector3(28, up - 11.0, 4), Vector3i(10, 1, 7), FITTING, Blocks.HULL, ORANGE)
	# the workshop towers at the after end, one tall, one squat
	_tower(d, Vector3(-34, 0, R + 14.0), [[-20.0, -6.0, 13, 10], [-6.0, 14.0, 10, 8], [14.0, 27.0, 8, 7], [27.0, 32.0, 11, 10]])
	_tower(d, Vector3(-26, 0, -R - 13.0), [[-24.0, -12.0, 18, 8], [-12.0, 2.0, 12, 8], [2.0, 8.0, 7, 5]])
	for y: float in [-12.0, 4.0]:
		d.truss(Vector3(-36, y, R + 9.0), Vector3(-38, y, R - 4.0), 1.4, 5.0, FRAME)
		d.truss(Vector3(-22, y - 6.0, -R - 9.0), Vector3(-19, y - 6.0, -R + 4.0), 1.4, 5.0, FRAME)
	d.line(Vector3(-34, 32, R + 14.0), Vector3(-34, 39, R + 14.0), MACHINE, 0, 2)
	_beacon(d, Vector3(-34, 40, R + 14.0), RED)
	WorkShape._dish(d, Vector3(-26, 13, -R - 13.0), Vector3(0.2, 0.7, -0.7).normalized(), 5.0, 4.0, 4, 0, MACHINE)
	d.line(Vector3(-26, 8, -R - 13.0), Vector3(-26, 13, -R - 13.0), MACHINE, 0, 2)


## A tower of set-back storeys on a core: rows of [from, to, length, depth].
static func _tower(d: WorkShape.Draft, at: Vector3, storeys: Array) -> void:
	var foot := (storeys[0] as Array)[0] as float
	var head := (storeys.back() as Array)[1] as float
	d.line(at + Vector3(0, foot, 0), at + Vector3(0, head, 0), FRAME, 0, 2)
	for s: Array in storeys:
		var from := s[0] as float
		var to := s[1] as float
		var size := Vector3i(s[2] as int, int(to - from), s[3] as int)
		var mid := at + Vector3(0, (from + to) * 0.5, 0)
		d.shell(mid, size, SKIN, Blocks.HULL, HULL_PAINT)
		d.box(at + Vector3(0, to - 0.5, 0), size * Vector3i(1, 0, 1) + Vector3i(2, 1, 2), FITTING, Blocks.HULL, TRIM_PAINT)
		var a := WorkShape.Draft.corner(mid, size)
		_seams(d, a, a + size - Vector3i.ONE, 0, 4)
		_seams(d, a, a + size - Vector3i.ONE, 1, 6, TRIM_PAINT)
		for y in range(a.y + 2, a.y + size.y - 2, 4):
			for x in range(a.x + 1, a.x + size.x - 1):
				if posmod(x, 4) > 1:
					d.set_cell(Vector3i(x, y, a.z), LAMP, Blocks.LIGHT, WARM)
					d.set_cell(Vector3i(x, y, a.z + size.z - 1), LAMP, Blocks.LIGHT, WARM)


## The ship on the slip: keel, frames and stringers the whole length; plates and drives aft, ragged where work goes on.
static func _slip(d: WorkShape.Draft, rng: RandomNumberGenerator) -> void:
	const AFT := -34
	const BOW := 44
	const Y := -3.0
	# the section: deck, shoulder, chine, bottom as fractions of the half beam
	const SECTION: Array[Vector2] = [Vector2(0.0, 10.0), Vector2(0.55, 8.0), Vector2(1.0, 1.0), Vector2(0.75, -6.0),
			Vector2(0.0, -9.0), Vector2(-0.75, -6.0), Vector2(-1.0, 1.0), Vector2(-0.55, 8.0)]
	d.line(Vector3(AFT, Y - 9.0, 0), Vector3(BOW, Y - 1.0, 0), FRAME, 0, 2)
	d.line(Vector3(AFT, Y + 10.0, 0), Vector3(BOW, Y, 0), SKIN, 0, 2)
	for x in range(AFT, BOW + 1):
		var half := _beam_at(x)
		var rise := clampf((x - 4.0) / 40.0, 0.0, 1.0)
		var next := _beam_at(x + 1.0)
		var next_rise := clampf((x - 3.0) / 40.0, 0.0, 1.0)
		var frame := (x - AFT) % 6 == 0
		for k in SECTION.size():
			var p := Vector3(x, Y + lerpf(SECTION[k].y, -0.5, rise * 0.85), SECTION[k].x * half)
			var j := (k + 1) % SECTION.size()
			var q := Vector3(x, Y + lerpf(SECTION[j].y, -0.5, rise * 0.85), SECTION[j].x * half)
			if x < BOW:
				d.line(p, Vector3(x + 1, Y + lerpf(SECTION[k].y, -0.5, next_rise * 0.85), SECTION[k].x * next), SKIN, 15)
			if frame:
				d.line(p, q, SKIN, DARK)
			# the plating, stopping at a different frame on every strake
			var edge: float = [8.0, 2.0, 14.0, 20.0, 18.0, 12.0, -4.0, -10.0][k]
			if x <= edge + (rng.randi_range(0, 1) * 2):
				d.line(p, q, MACHINE, 15 if k == 2 or k == 5 else (DARK if (x - AFT) % 9 == 3 else ORANGE))
	# bulkheads inside the finished half
	for x: int in [AFT, -20, -6]:
		var half := _beam_at(x)
		d.box(Vector3(x + 0.5, Y, 0), Vector3i(1, 11, int(half * 1.5)), MACHINE, Blocks.HULL, DARK)
	# the bridge and the drives
	d.shell(Vector3(-18, Y + 13.0, 0), Vector3i(12, 5, 10), MACHINE, Blocks.HULL, 15)
	d.shell(Vector3(-20, Y + 17.0, 0), Vector3i(6, 3, 6), FITTING, Blocks.HULL, TRIM_PAINT)
	for z: float in [-5.5, 5.5]:
		var c := Vector3(0, Y - 1.0, z)
		d.tube(c, 0, 3.4, 5.0, AFT - 7.0, AFT, MACHINE, Blocks.HULL, DARK)
		d.tube(c, 0, 0.0, 4.0, AFT - 1.0, AFT, MACHINE, Blocks.HULL, DARK)
	# welders at the edge of the plating
	for w: Vector2 in [Vector2(9, 0), Vector2(3, 40), Vector2(15, 90), Vector2(20, 140), Vector2(12, 200), Vector2(-3, 270),
			Vector2(-9, 320), Vector2(24, 60), Vector2(18, 300)]:
		var n := Vector3(0, cos(deg_to_rad(w.y)), sin(deg_to_rad(w.y)))
		_lamp_on(d, Vector3(w.x + 0.5, Y, 0.5) + n * 18.0, Vector3(w.x + 0.5, Y, 0.5), CYAN)


# --- the bastion ----------------------------------------------------------------------------------

## A squat eight-sided keep in steps, six gun arms reaching out of it and a slab of shield between each two. Red slits are
## nearly all the light there is.
static func _bastion(d: WorkShape.Draft) -> void:
	const ARMS := 6
	# the mast through the keep, and its spokes
	d.truss(Vector3(0, -34, 0), Vector3(0, 30, 0), 3.0, 8.0, FRAME)
	d.line(Vector3(0, -34, 0), Vector3(0, 28, 0), FRAME, 0, 2)
	# the keep in steps: decks [radius, from, to]
	for s: Array in [[19.0, -6, 7], [14.0, 7, 13], [9.0, 13, 19], [14.0, -12, -6], [8.0, -18, -12]]:
		var r := s[0] as float
		var y0 := s[1] as int
		var y1 := s[2] as int
		var outer := y1 - 1 if y0 >= 0 or r > 20.0 else y0
		_octagon(d, r - 1.15, r, y0, y1, SKIN, Blocks.ARMOR, HULL_PAINT)
		_octagon(d, 3.0, r, outer, outer + 1, SKIN, Blocks.ARMOR, HULL_PAINT)
		if r > 20.0:
			_octagon(d, 3.0, r, y0, y0 + 1, SKIN, Blocks.ARMOR, HULL_PAINT)
		# the lip of each step, proud of the wall
		_octagon(d, r - 0.5, r + 1.0, outer, outer + 1, FITTING, Blocks.ARMOR, TRIM_PAINT)
		for k in 8:
			var a := TAU * (k + 0.5) / 8.0
			var at := Vector3(cos(a), 0, sin(a)) * (r / cos(PI / 8.0) - 1.0)
			d.line(at + Vector3(0, y0, 0), at + Vector3(0, y1 - 1, 0), FRAME, 0, 2)
			d.line(Vector3(0, y0, 0), at + Vector3(0, y0, 0), FRAME)
	for p: Vector3i in d.cells:
		var v := d.cells[p] as int
		# joints in the armour
		if (v >> 16) == SKIN and (posmod(p.x, 7) == 0 or posmod(p.z, 7) == 0 or p.y == 1):
			d.set_cell(p, SKIN, Blocks.ARMOR, DARK)
	# firing slits on the faces
	for k in 8:
		var a := TAU * k / 8.0
		var n := Vector3(cos(a), 0, sin(a))
		var side := Vector3(-n.z, 0, n.x)
		for s: Array in [[19.4, 3], [14.4, 9], [14.4, -10]]:
			var at := n * (s[0] as float) + Vector3(0, s[1] as int, 0)
			for t in range(-3, 4):
				d.lamp(at + side * t, RED)
	# the gun arms
	for k in ARMS:
		var a := TAU * k / ARMS
		var n := Vector3(cos(a), 0, sin(a))
		var side := Vector3(-n.z, 0, n.x)
		d.line(n * 11.0 + Vector3(0, 1, 0), n * 36.0 + Vector3(0, 1, 0), FRAME, 0, 2)
		_beam(d, n * 18.0 + Vector3(0, 1, 0), n * 29.0 + Vector3(0, 1, 0), 3.2, 3.0, SKIN, HULL_PAINT, 1.0, Blocks.ARMOR)
		# the gun house
		_beam(d, n * 28.0 + Vector3(0, 1.5, 0), n * 37.0 + Vector3(0, 1.5, 0), 4.6, 3.8, MACHINE, HULL_PAINT, 1.0, Blocks.ARMOR)
		_beam(d, n * 29.0 + Vector3(0, 6.0, 0), n * 34.0 + Vector3(0, 6.0, 0), 3.0, 1.6, FITTING, DARK, 1.0, Blocks.ARMOR)
		_beam(d, n * 33.0 + Vector3(0, 1.5, 0), n * 34.6 + Vector3(0, 1.5, 0), 6.0, 5.0, FITTING, TRIM_PAINT, 1.2)
		for s: float in [-2.4, 2.4]:
			var root := n * 36.0 + side * s + Vector3(0, 1.5, 0)
			_beam(d, root, root + n * 14.0, 1.3, 1.3, MACHINE, 15, 0.0)
			_beam(d, root + n * 4.0, root + n * 6.0, 2.3, 2.3, FITTING, TRIM_PAINT, 0.0)
			_beam(d, root + n * 8.0, root + n * 9.6, 2.3, 2.3, FITTING, DARK, 0.0)
			_beam(d, root + n * 12.0, root + n * 15.0, 1.9, 1.9, FITTING, DARK, 0.0)
			d.lamp(root + n * 15.2, RED)
		_lamp_on(d, n * 33.0 + Vector3(0.5, 14, 0.5), n * 33.0 + Vector3(0.5, 0, 0.5), RED)
		# braces from below
		d.line(n * 10.0 + Vector3(0, -15, 0), n * 29.0 + Vector3(0, -2, 0), FRAME, 0, 2)
	# the ring of shields, one between each two arms
	for k in ARMS:
		var a := TAU * (k + 0.5) / ARMS
		var n := Vector3(cos(a), 0, sin(a))
		_shield(d, a)
		for y: float in [-9.0, 10.0]:
			d.line(n * 12.0 + Vector3(0, y * 0.5, 0), n * 35.0 + Vector3(0, y, 0), FRAME, 0, 2)
	for k in ARMS * 4:
		var a := TAU * k / (ARMS * 4)
		var b := TAU * (k + 1) / (ARMS * 4)
		d.line(Vector3(cos(a), 0, sin(a)) * 29.0 + Vector3(0, -3, 0), Vector3(cos(b), 0, sin(b)) * 29.0 + Vector3(0, -3, 0),
				FRAME, 0, 2)
	# the citadel on top and the spike below
	_octagon(d, 5.0, 6.6, 20, 25, MACHINE, Blocks.ARMOR, HULL_PAINT)
	_octagon(d, 0.0, 8.0, 25, 26, FITTING, Blocks.ARMOR, TRIM_PAINT)
	_octagon(d, 0.0, 4.0, 26, 29, FITTING, Blocks.ARMOR, DARK)
	for p: Vector2 in [Vector2(3, 3), Vector2(-4, 2), Vector2(1, -4)]:
		d.line(Vector3(p.x, 28, p.y), Vector3(p.x, 34.0 + absf(p.x), p.y), MACHINE, DARK)
		d.lamp(Vector3(p.x, 35.0 + absf(p.x), p.y), RED)
	for s: Array in [[6.0, -26, -19], [3.5, -33, -26]]:
		_octagon(d, 0.0, s[0] as float, s[1] as int, s[2] as int, MACHINE, Blocks.ARMOR, DARK)
		_octagon(d, 0.0, (s[0] as float) + 1.4, s[1] as int, (s[1] as int) + 1, FITTING, Blocks.ARMOR, TRIM_PAINT)
	d.line(Vector3(0, -26, 0), Vector3(0, -34, 0), MACHINE, DARK, 2)
	_beacon(d, Vector3(0, -35, 0), RED)


## A slab of armour standing on a circle round the keep at angle `a`: its corners cut, a second plate proud of the middle.
static func _shield(d: WorkShape.Draft, a: float) -> void:
	const R := 32.0
	const TALL := 11
	const HALF := 9.0   # half the chord
	var n := Vector3(cos(a), 0, sin(a))
	var side := Vector3(-n.z, 0, n.x)
	var mid := n * R
	var lo := Vector3i((mid - Vector3(1, 0, 1) * 15.0).floor())
	for z in range(lo.z, lo.z + 31):
		for x in range(lo.x, lo.x + 31):
			var p := Vector3(x + 0.5, 0, z + 0.5)
			var t := p.dot(side)
			if absf(t) > HALF:
				continue
			# the plate bends back towards the keep at its wings
			var depth := p.dot(n) - (R + 3.0 - t * t / 34.0)
			if depth < -0.8 or depth > 2.2:
				continue
			for y in range(-TALL, TALL + 1):
				var cut := absf(t) + absf(y)
				if cut > TALL + 6:
					continue
				var c := Vector3i(x, y, z)
				if absi(y) == 3 and depth < 0.0 and absf(t) > 2.0 and absf(t) < 6.0:
					d.put(Vector3i((Vector3(c) + Vector3(0.5, 0.5, 0.5) + n * 1.6).floor()), LAMP, Blocks.LIGHT, RED)
				if depth <= 0.8:
					var joint := absf(t) < 1.0 or absi(y) == 6
					var rim := absi(y) >= TALL - 1 or absf(t) > HALF - 1.5 or cut > TALL + 4
					d.put(c, SKIN, Blocks.ARMOR, DARK if joint else (TRIM_PAINT if rim else HULL_PAINT))
				elif absf(t) < HALF - 4.0 and absi(y) < TALL - 4 and absi(y) != 6 and cut < TALL + 1:
					d.put(c, FITTING, Blocks.ARMOR, DARK if absi(y) < 2 else HULL_PAINT)
	for y: int in [TALL + 1, -TALL - 1]:
		d.line(mid + n * 2.0 + Vector3(0, y - signi(y) * 2, 0), mid + n * 2.0 + Vector3(0, y + signi(y) * 3, 0), MACHINE, DARK, 2)
		_lamp_on(d, mid + n * 2.0 + Vector3(0.0, y + signi(y) * 9, 0.0), mid + n * 2.0 + Vector3(0.0, y, 0.0), RED)


# --- the habitat ----------------------------------------------------------------------------------

## A great wheel of homes standing upright on a spindle, a smaller one ahead of it, gardens under glass round both rims and
## a great one at the back of the hub.
static func _habitat(d: WorkShape.Draft, rng: RandomNumberGenerator) -> void:
	# the spindle
	d.truss(Vector3(0, 0, -30), Vector3(0, 0, 44), 3.0, 7.0, FRAME, 0, 2)
	_wheel(d, rng, -10.0, 36.0, 12, 6, 0.0)
	_wheel(d, rng, 30.0, 17.0, 8, 4, PI / 8.0)
	# the hub: stepped drums with rows of windows
	for s: Array in [[11.0, -18.0, -2.0], [8.0, -2.0, 8.0], [6.0, 24.0, 36.0]]:
		var r := s[0] as float
		var from := s[1] as float
		var to := s[2] as float
		d.drum(Vector3.ZERO, 2, r, from, to, SKIN, HULL_PAINT)
		d.tube(Vector3.ZERO, 2, r - 0.5, r + 1.0, from, from + 1.0, FITTING, Blocks.HULL, TRIM_PAINT)
		d.tube(Vector3.ZERO, 2, r - 0.5, r + 1.0, to - 1.0, to, FITTING, Blocks.HULL, TRIM_PAINT)
		var z := from + 3.0
		while z < to - 2.0:
			for k in int(r * 3.0):
				var a := TAU * k / floorf(r * 3.0)
				if k % 3 != 0:
					d.set_cell(Vector3i(Vector3(cos(a) * (r - 0.6), sin(a) * (r - 0.6), z).floor()), LAMP, Blocks.LIGHT, ORANGE)
			z += 4.0
	_garden(d, rng, Vector3(0, 0, -18), Vector3(0, 0, -1), 10.0)
	# terraced towers up and down from the hub
	for way: float in [1.0, -1.0]:
		var tall: Array = [[10, 8], [7, 8], [4, 5]] if way > 0.0 else [[9, 7], [5, 6]]
		var y := 10.0
		for s: Array in tall:
			var w := s[0] as int
			var h := s[1] as int
			var mid := Vector3(0, way * (y + h * 0.5), -10)
			d.shell(mid, Vector3i(w, h, w), SKIN, Blocks.HULL, HULL_PAINT)
			d.box(Vector3(0, way * (y + h - 0.5), -10), Vector3i(w + 2, 1, w + 2), FITTING, Blocks.HULL, GREEN)
			var a := WorkShape.Draft.corner(mid, Vector3i(w, h, w))
			for yy in range(a.y + 2, a.y + h - 1, 3):
				for i in range(1, w - 1):
					if i % 3 != 0:
						for c: Vector3i in [Vector3i(a.x + i, yy, a.z), Vector3i(a.x + i, yy, a.z + w - 1),
								Vector3i(a.x, yy, a.z + i), Vector3i(a.x + w - 1, yy, a.z + i)]:
							d.set_cell(c, LAMP, Blocks.LIGHT, AMBER)
			y += h
	# the dock and the mast ahead of the small wheel
	for way: Vector3 in [Vector3(4, 4, 0), Vector3(4, -4, 0)]:
		d.line(Vector3(0, 0, 43) - way, Vector3(0, 0, 43) + way, FRAME)
	d.line(Vector3(0, 0, 43), Vector3(0, 0, 56), MACHINE, 0, 2)
	d.tube(Vector3.ZERO, 2, 5.0, 6.6, 38.0, 40.0, MACHINE, Blocks.HULL, TRIM_PAINT)
	for k in 4:
		var a := TAU * k / 4.0
		var out := Vector3(cos(a), sin(a), 0)
		d.line(Vector3(0, 0, 39), out * 6.0 + Vector3(0, 0, 39), MACHINE)
		d.line(Vector3(0, 0, 50), out * 6.0 + Vector3(0, 0, 50), MACHINE)
		_lamp_on(d, out * 10.0 + Vector3(0, 0, 50), Vector3(0, 0, 50), CYAN)
	_beacon(d, Vector3(0, 0, 57), CYAN)


## One wheel at `z`, its middle ring at `r`: `parts` houses round the rim joined by a narrower gallery, `spokes` to the
## spindle. The big wheel carries gardens on every other house.
static func _wheel(d: WorkShape.Draft, rng: RandomNumberGenerator, z: float, r: float, parts: int, spokes: int, turn: float) -> void:
	var great := r > 30.0
	var deep := 4.0 if great else 3.0   # half the thickness along the spindle
	var high := 3.0 if great else 2.0   # half the thickness outward
	# two ring girders
	for s: float in [-1.0, 1.0]:
		var n := int(TAU * r / 4.0)
		for k in n:
			var a := TAU * k / n
			var b := TAU * (k + 1) / n
			d.line(Vector3(cos(a) * r, sin(a) * r, z + s * (deep - 1.0)), Vector3(cos(b) * r, sin(b) * r, z + s * (deep - 1.0)),
					FRAME)
	for k in spokes:
		var a := TAU * k / spokes + turn + PI / 2.0
		var out := Vector3(cos(a), sin(a), 0)
		d.truss(out * 5.0 + Vector3(0, 0, z), out * r + Vector3(0, 0, z), 1.8 if great else 1.2, 6.0, FRAME)
		# the lift in the spoke, lit
		d.line(out * 8.0 + Vector3(0, 0, z), out * (r - high) + Vector3(0, 0, z), SKIN, HULL_PAINT, 2)
		var step := 12.0
		while step < r - 6.0:
			d.lamp(out * step + Vector3(-out.y, out.x, 0) * 1.8 + Vector3(0, 0, z), AMBER)
			step += 4.0
		d.box(out * (r * 0.55) + Vector3(0, 0, z), Vector3i(5, 5, 5), FITTING, Blocks.HULL, TRIM_PAINT)
	var n := ceili(r + 8.0)
	for y in range(-n, n):
		for x in range(-n, n):
			var rr := Vector2(x + 0.5, y + 0.5).length()
			if absf(rr - r) > high + 2.0:
				continue
			# which house, and how far from its middle as a share of its sector
			var share := fposmod((atan2(y + 0.5, x + 0.5) - turn - PI / 2.0) / (TAU / parts) + 0.5, 1.0) - 0.5
			var house := absf(share) < 0.34
			var up := high + (1.0 if house else -1.0)
			var wide := deep - (0.0 if house else 2.0)
			var off := rr - r
			if absf(off) > up:
				continue
			for k in range(int(-wide), int(wide)):
				var edge_z := k == int(-wide) or k == int(wide) - 1
				var edge_r := off > up - 1.3 or off < -up + 1.3
				if not edge_z and not edge_r:
					continue
				var p := Vector3i(x, y, int(z) + k)
				var paint := HULL_PAINT
				if house and absf(share) > 0.29:
					paint = TRIM_PAINT
				elif not house:
					paint = 15 if great else HULL_PAINT
				elif edge_r and off > 0.0 and posmod(k, 3) == 0:
					paint = DARK
				d.put(p, SKIN, Blocks.HULL, paint)
				# warm windows: two bands on the faces, a row under the roof line inside the rim
				var row := edge_z and not edge_r and (off < -0.8 or off > 0.6) and absf(off) < up - 1.2
				var inner := edge_r and off < 0.0 and posmod(k, 3) == 1 and great
				if house and (row or inner) and absf(share) < 0.27 and posmod(int(share * 60.0), 3) == 0:
					d.set_cell(p, LAMP, Blocks.LIGHT, ORANGE if posmod(int(share * 20.0), 3) == 0 else AMBER)
				elif not house and edge_z and absf(off) < 0.6:
					d.set_cell(p, LAMP, Blocks.GLASS)
	for k in parts:
		var a := TAU * k / parts + turn + PI / 2.0
		var out := Vector3(cos(a), sin(a), 0)
		var roof := out * (r + high + 0.8) + Vector3(0, 0, z)
		if k % 2 == 0:
			_garden(d, rng, roof, out, 6.0 if great else 4.0)
		else:
			# set-back storeys instead of a dome
			var side := Vector3(-out.y, out.x, 0)
			_beam(d, roof - out * 0.5, roof + out * 2.5, deep - 1.5, deep - 1.0, SKIN, HULL_PAINT)
			_beam(d, roof + out * 2.0, roof + out * 4.0, deep - 3.0, deep - 2.5, FITTING, TRIM_PAINT, 0.0)
			d.line(roof + out * 3.0, roof + out * 9.0, MACHINE)
			_lamp_on(d, roof + out * 14.0, roof, RED)
			for t: float in [-1.0, 1.0]:
				d.lamp(roof + out * 1.5 + side * t * (deep - 1.3), AMBER)
