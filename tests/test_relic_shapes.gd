extends SceneTree
## The five relics: size, one body each, dead, their three spots and their log lines. Run:
## godot --audio-driver Dummy --headless --path . --script tests/test_relic_shapes.gd

const Calib := preload("res://tests/timing_calib.gd")
const SHIP_M := 40.0
const NAMES: Array[String] = ["ark", "yard", "choir", "anvil", "gate"]

var _failed := 0


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run()


func _run() -> void:
	await process_frame
	_test_lines()
	for i in RelicShape.COUNT:
		var name := NAMES[i]
		# the first build of each runs on a worker, as in the game
		var out: Array[RelicShape.Relic] = []
		var ms_out: Array[float] = []
		var task := WorkerThreadPool.add_task(func() -> void:
			var t0 := Time.get_ticks_usec()
			out.append(RelicShape.plan(i))
			ms_out.append(float(Time.get_ticks_usec() - t0) / 1000.0))
		WorkerThreadPool.wait_for_task_completion(task)
		var p := out[0]
		var g := p.grid
		var m := Vector3(g.sx, g.sy, g.sz) * p.voxel_size
		print("MEASURE ", name, " %.0f ms, cells %d, size %s m" % [ms_out[0], g.count, Vector3i(m)])
		_check("made in time " + name, ms_out[0] <= Calib.limit(400.0), "%.0f ms" % ms_out[0])
		_check("plan is made once " + name, RelicShape.plan(i) == p)
		_check("same every time " + name, _digest(p) == _digest(RelicShape._make(i)))
		_check("blocks of 4 m " + name, p.voxel_size == WorkShape.VOXEL_M)
		_check("9000 to 30000 cells " + name, g.count >= 9000 and g.count <= 30000, str(g.count))
		var longest := m[m.max_axis_index()]
		_check("350 to 700 m large " + name, longest >= 350.0 and longest <= 700.0, str(m))
		var drawn := RelicShape._draw(i).cells.size()
		print("MEASURE ", name, " lost %d of %d drawn" % [drawn - g.count, drawn])
		var share := 100 if i == RelicShape.ANVIL or i == RelicShape.YARD else 40
		_check("hardly anything drawn floats " + name, drawn - g.count <= drawn / share, "%d of %d" % [drawn - g.count, drawn])
		_check("one body " + name, _reached(g) == g.count, "%d of %d" % [_reached(g), g.count])
		_test_blocks(i, name, p)
		_test_spots(name, p)
		_test_features(i, name, p)
	print("relic shapes: failed=%d" % _failed)
	quit(1 if _failed > 0 else 0)


func _test_lines() -> void:
	_check("five relics", RelicShape.COUNT == 5 and RelicShape.LINES.size() == 5)
	for i in RelicShape.LINES.size():
		var lines: Array = RelicShape.LINES[i]
		_check("three lines " + NAMES[i], lines.size() == 3)
		for line: String in lines:
			_check("line short and plain " + NAMES[i], line.length() > 20 and line.length() <= 140
					and not line.contains("—") and not line.contains("–"), "%d %s" % [line.length(), line])
			var start := RegEx.create_from_string("(^|[.!?:] )A ")
			_check("no single A at a sentence start " + NAMES[i], start.search(line) == null, line)


func _digest(p: RelicShape.Relic) -> int:
	return hash([p.grid.sx, p.grid.sy, p.grid.sz, p.grid.cells, p.grid.paint, p.grid.shade, p.spots])


## Cells reached over faces from the first solid one.
func _reached(g: VoxelGrid) -> int:
	var seen := PackedByteArray()
	seen.resize(g.cells.size())
	var todo := PackedInt32Array()
	for i in g.cells.size():
		if g.cells[i] != 0:
			todo.append(i)
			seen[i] = 1
			break
	var n := 0
	while n < todo.size():
		var i := todo[n]
		n += 1
		for o in g.nb:
			var j := i + o
			if g.cells[j] != 0 and seen[j] == 0:
				seen[j] = 1
				todo.append(j)
	return todo.size()


## Dead: known blocks and paints, no props, no lamps but the Choir's dim core, no core and no turret.
func _test_blocks(index: int, name: String, p: RelicShape.Relic) -> void:
	var g := p.grid
	var bad := 0
	var lamps := 0
	var far_lamps := 0
	var mid := Vector3(g.sx, g.sy, g.sz) * 0.5
	for i in g.cells.size():
		var id := g.cells[i]
		if id == 0:
			continue
		if id >= Blocks.COUNT or Blocks.is_prop(id) or g.paint[i] > 15 or id == Blocks.CORE or id == Blocks.TURRET:
			bad += 1
		if id == Blocks.LIGHT or id in [Blocks.NEON, Blocks.GREEN_GLASS, Blocks.ACCENT]:
			lamps += 1
			var at := Vector3(g.coords(i)) + Vector3.ONE * 0.5 - mid
			far_lamps += 1 if Vector2(at.x, at.z).length() > 20.0 or absf(at.y) > 30.0 else 0
	_check("colour ids valid " + name, bad == 0, str(bad))
	if index == 2:
		_check("a dim core, still lit " + name, lamps >= 20 and lamps <= 600 and far_lamps == 0, "%d %d" % [lamps, far_lamps])
	else:
		_check("dead, no lamps " + name, lamps == 0, str(lamps))


## Three spots, each 40 to 60 m from the nearest steel, apart from each other, with a straight way in for a ship.
func _test_spots(name: String, p: RelicShape.Relic) -> void:
	var g := p.grid
	var mid := Vector3(g.sx, g.sy, g.sz) * 0.5
	var steel := PackedVector3Array()
	for i in g.cells.size():
		if g.cells[i] != 0:
			steel.append((Vector3(g.coords(i)) + Vector3.ONE * 0.5 - mid) * p.voxel_size)
	_check("three spots " + name, p.spots.size() == 3, str(p.spots.size()))
	for k in p.spots.size():
		var at := p.spots[k]
		var near := INF
		for c in steel:
			near = minf(near, c.distance_to(at))
		var way := Vector3.ZERO
		for n in 200:
			var y := 1.0 - 2.0 * (n + 0.5) / 200.0
			var a := n * 2.39996323
			var dir := Vector3(cos(a) * sqrt(1.0 - y * y), y, sin(a) * sqrt(1.0 - y * y))
			if _clear(steel, at, dir):
				way = dir
				break
		print("MEASURE ", name, " spot ", k + 1, " ", Vector3i(at), " steel %.0f m" % near)
		_check("spot %d off the steel %s" % [k + 1, name], near >= SHIP_M + 2.0 and near <= 60.0, "%.1f" % near)
		_check("spot %d free from outside %s" % [k + 1, name], way != Vector3.ZERO)
		for other in k:
			_check("spots %d %d apart %s" % [other + 1, k + 1, name], at.distance_to(p.spots[other]) > 130.0,
					str(at.distance_to(p.spots[other])))


## No steel within the ship's radius of the ray from `at` along `dir` (half a block's corner added).
func _clear(steel: PackedVector3Array, at: Vector3, dir: Vector3) -> bool:
	var room := (SHIP_M + 2.0) * (SHIP_M + 2.0)
	for c in steel:
		var rel := c - at
		var t := maxf(rel.dot(dir), 0.0)
		if (rel - dir * t).length_squared() < room:
			return false
	return true


## What the lines and the eye look for must not fall to the pieces left out for floating.
func _test_features(index: int, name: String, p: RelicShape.Relic) -> void:
	var d := RelicShape._draw(index)
	var lo := Vector3i.MAX
	for c: Vector3i in d.cells:
		lo = lo.min(c)
	var solid := func(c: Vector3i) -> bool:
		var q := c - lo
		return p.grid.cells[p.grid.index(q.x, q.y, q.z)] != 0
	var lost := 0
	for c: Vector3i in d.cells:
		if ((d.cells[c] as int) >> 8) & 0xFF == 15 and not solid.call(c):
			lost += 1
	_check("no boat or mark is left out " + name, lost == 0, "%d cells" % lost)
	if index == RelicShape.ANVIL:
		_test_anvil(name, d, solid)
	if index == RelicShape.YARD:
		_test_yard(name, d, solid)
	if index == RelicShape.GATE:
		# the builder's stroke: nothing may stand in front of the plate that carries it
		var a := deg_to_rad(256.0)
		var mark := Vector3i(Vector3(cos(a) * 66.0, sin(a) * 66.0, 8.0).floor())
		var before := 0
		for y in range(-3, 4):
			for x in range(-3, 4):
				before += 1 if d.cells.has(mark + Vector3i(x, y, 1)) else 0
		_check("the builder's mark is not covered " + name, before == 0, "%d cells" % before)


static func _is_rock(v: int) -> bool:
	return v & 0xFF == Blocks.ROCK or v & 0xFF == Blocks.IRON


## A block of a fortress, cleft from top to bottom, both halves leaning out, a great rock in the cut, guns all round.
func _test_anvil(name: String, d: WorkShape.Draft, solid: Callable) -> void:
	var lo := Vector3i.MAX
	var hi := Vector3i.MIN
	var rock_lo := Vector3i.MAX
	var rock_hi := Vector3i.MIN
	var in_cut := 0
	# the nearest hull on either side of the cut, low and high
	var left: Array[int] = [-999, -999]
	var right: Array[int] = [999, 999]
	for c: Vector3i in d.cells:
		if _is_rock(d.cells[c] as int):
			rock_lo = rock_lo.min(c)
			rock_hi = rock_hi.max(c)
			continue
		lo = lo.min(c)
		hi = hi.max(c)
		if c.x >= 1 and c.x <= 2 and c.y > -18:
			in_cut += 1
		for band in 2:
			var y := -18 if band == 0 else 22
			if c.y >= y and c.y < y + 4 and absi(c.z) <= 19:
				if c.x < 2:
					left[band] = maxi(left[band], c.x)
				else:
					right[band] = mini(right[band], c.x)
	var size := hi - lo
	var rock := rock_hi - rock_lo
	var low := right[0] - left[0]
	var high := right[1] - left[1]
	print("MEASURE ", name, " fortress %s cells, rock %s, cleft %d low %d high" % [size, rock, low, high])
	_check("broad and deep " + name, size.x >= 75 and size.y >= 50 and size.z >= 45, str(size))
	_check("cleft from top to bottom " + name, in_cut == 0, "%d cells" % in_cut)
	_check("the halves lean apart " + name, low <= 22 and high >= 28 and high >= low + 12, "%d %d" % [low, high])
	_check("a great rock " + name, rock.x >= 40 and rock.y >= 36 and rock.z >= 38, str(rock))
	var muzzles := RelicShape.anvil_muzzles()
	var guns := 0
	for m in muzzles:
		var c := Vector3i(m.floor())
		guns += 1 if d.cells.has(c) and solid.call(c) else 0
	_check("heavy guns, every barrel holds " + name, muzzles.size() >= 16 and guns == muzzles.size(), "%d of %d" % [guns, muzzles.size()])


## Dead cranes, one of them down across the hull, and the rock well round the ring.
func _test_yard(name: String, d: WorkShape.Draft, solid: Callable) -> void:
	var yellow := 0
	var sectors := {}
	for c: Vector3i in d.cells:
		var v := d.cells[c] as int
		if (v >> 8) & 0xFF == WorkShape.YELLOW and solid.call(c):
			yellow += 1
		var at := Vector3(c) + Vector3.ONE * 0.5
		var r := Vector2(at.x, at.y).length()
		if _is_rock(v) and r >= 48.0 and r <= 60.0:
			sectors[int(fposmod(rad_to_deg(atan2(at.y, at.x)), 360.0) / 5.0)] = true
	print("MEASURE ", name, " yellow %d cells, rock on the ring over %d degrees" % [yellow, sectors.size() * 5])
	_check("few worn yellow cells " + name, yellow >= 4 and yellow <= 60, str(yellow))
	_check("the rock swallows the ring " + name, sectors.size() * 5 >= 160, "%d" % (sectors.size() * 5))
	var down := 0
	for k in 9:
		var c := Vector3i(RelicShape.FALLEN_FROM.lerp(RelicShape.FALLEN_TO, k / 8.0).floor())
		var found := false
		for z in range(-3, 4):
			for y in range(-3, 4):
				var q := c + Vector3i(0, y, z)
				found = found or (d.cells.has(q) and solid.call(q))
		down += 1 if found else 0
	_check("one crane lies across the hull " + name, down == 9, "%d of 9" % down)
