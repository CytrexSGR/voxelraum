extends SceneTree
## The shapes of the four great works and the order they are laid in. Run:
## godot --audio-driver Dummy --headless --path . --script tests/test_work_shapes.gd

const Calib := preload("res://tests/timing_calib.gd")
const LAMPS: Array[int] = [Blocks.LIGHT, Blocks.ACCENT, Blocks.NEON]
## Lit cells as a share of all cells, about what the landmark stations keep.
const LAMP_SHARE := 0.035
## Half the width of the way a ship flies through a gate or a yard, in metres.
const WAY_M := 30.0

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
	var shapes := {}
	for kind in WorkShape.KINDS:
		var t0 := Time.get_ticks_usec()
		var p := WorkShape._make(kind)
		var ms := float(Time.get_ticks_usec() - t0) / 1000.0
		_check("made in time " + kind, ms <= Calib.limit(1500.0), "%.0f ms" % ms)
		var again := WorkShape._make(kind)
		_check("same every time " + kind, _digest(p) == _digest(again))
		print("MEASURE ", kind, " %.0f ms, digest %d" % [ms, _digest(p)])
		_test_size(kind, p)
		_test_order(kind, p)
		_test_lamps(kind, p)
		shapes[kind] = p
	_check("four different shapes", _sizes_differ(shapes))
	_test_gate(shapes["gate"] as WorkShape.Plan)
	_test_yard(shapes["yard"] as WorkShape.Plan)
	_test_exchange(shapes["exchange"] as WorkShape.Plan)
	_check("plan is made once", WorkShape.plan("yard") == WorkShape.plan("yard"))
	print("work shapes: failed=%d" % _failed)
	quit(1 if _failed > 0 else 0)


func _digest(p: WorkShape.Plan) -> int:
	return hash([p.grid.sx, p.grid.sy, p.grid.sz, p.grid.cells, p.grid.paint, p.grid.shade, p.grid.rot, p.order,
			p.stage_end, p.radius_m, p.mouth])


func _sizes_differ(shapes: Dictionary) -> bool:
	var seen := {}
	for k: String in shapes:
		var g := (shapes[k] as WorkShape.Plan).grid
		seen[Vector3i(g.sx, g.sy, g.sz)] = true
	return seen.size() == shapes.size()


func _test_size(kind: String, p: WorkShape.Plan) -> void:
	var g := p.grid
	var m := Vector3(g.sx, g.sy, g.sz) * p.voxel_size
	var longest := m[m.max_axis_index()]
	var lit := 0
	for id in LAMPS:
		lit += g.count_of(id)
	print("MEASURE ", kind, " cells ", g.count, " size ", Vector3i(m), " lit %.2f %%" % (100.0 * lit / maxi(g.count, 1)),
			" glass ", g.count_of(Blocks.GLASS), " radius %.0f" % p.radius_m)
	_check("blocks of 4 m " + kind, p.voxel_size == WorkShape.VOXEL_M and p.kind == kind, str(p.voxel_size))
	_check("250 to 500 m across " + kind, longest >= 250.0 and longest <= 500.0, str(m))
	_check("15000 to 60000 cells " + kind, g.count >= 15000 and g.count <= 60000, str(g.count))
	var mid := Vector3(g.sx, g.sy, g.sz) * 0.5
	var far := 0.0
	for i in g.cells.size():
		if g.cells[i] != 0:
			far = maxf(far, (Vector3(g.coords(i)) + Vector3(0.5, 0.5, 0.5)).distance_to(mid) * p.voxel_size)
	_check("radius covers the cells " + kind, p.radius_m >= far and p.radius_m <= far + 2.0 * p.voxel_size,
			"%.0f %.0f" % [p.radius_m, far])


## Every solid cell once, five stages, and nothing is ever laid in the air: the work is one piece at every step.
func _test_order(kind: String, p: WorkShape.Plan) -> void:
	var g := p.grid
	var ends := p.stage_end
	var rising := ends.size() == 5 and ends[0] > 0
	for s in range(1, ends.size()):
		rising = rising and ends[s] > ends[s - 1]
	_check("five stages that each add something " + kind, rising and ends[ends.size() - 1] == g.count, str(ends))
	# a frame worth seeing: the first stage is more than a stub
	_check("the frame stands in the first stage " + kind, ends.size() == 5 and ends[0] >= g.count / 10, str(ends))
	_check("order has every cell " + kind, p.order.size() == g.count, "%d %d" % [p.order.size(), g.count])
	var standing := PackedByteArray()
	standing.resize(g.cells.size())
	var floating := 0
	var bad := 0
	for n in p.order.size():
		var i := p.order[n]
		if g.cells[i] == 0 or standing[i] != 0:
			bad += 1
			continue
		if n > 0:
			var touches := false
			for d in g.nb:
				touches = touches or standing[i + d] != 0
			floating += 0 if touches else 1
		standing[i] = 1
	_check("each solid cell once " + kind, bad == 0, str(bad))
	_check("every cell touches what stands " + kind, floating == 0, str(floating))
	if ends.size() != 5:
		return
	for s in 5:
		var from := 0 if s == 0 else ends[s - 1]
		var third := (ends[s] - from) / 3
		if third < 30:
			continue
		var near := _mean_out(p, from, from + third)
		var far := _mean_out(p, ends[s] - third, ends[s])
		_check("stage %d grows outward %s" % [s + 1, kind], near < far, "%.0f m then %.0f m" % [near, far])


func _mean_out(p: WorkShape.Plan, from: int, to: int) -> float:
	var g := p.grid
	var mid := Vector3(g.sx, g.sy, g.sz) * 0.5
	var sum := 0.0
	for n in range(from, to):
		sum += (Vector3(g.coords(p.order[n])) + Vector3(0.5, 0.5, 0.5)).distance_to(mid)
	return sum * p.voxel_size / maxi(to - from, 1)


## Lamps and windows come with the last stage, and only as many as a landmark station carries.
func _test_lamps(kind: String, p: WorkShape.Plan) -> void:
	var g := p.grid
	var lit := 0
	for id in LAMPS:
		lit += g.count_of(id)
	_check("lamps " + kind, g.count_of(Blocks.LIGHT) >= 100, str(g.count_of(Blocks.LIGHT)))
	_check("lit within the budget " + kind, lit <= int(LAMP_SHARE * g.count), "%d of %d" % [lit, g.count])
	if p.stage_end.size() != 5:
		return
	var early := 0
	for n in p.stage_end[3]:
		var id := g.cells[p.order[n]]
		early += 1 if id == Blocks.LIGHT or id == Blocks.GLASS or id == Blocks.NEON else 0
	_check("no light before the last stage " + kind, early == 0, str(early))
	_check("no core, no turrets " + kind, g.count_of(Blocks.CORE) == 0 and g.count_of(Blocks.TURRET) == 0)


## True when nothing stands within `WAY_M` of the line through `at` (metres from the grid's corner) along z.
func _way_free(p: WorkShape.Plan, at: Vector3) -> bool:
	var g := p.grid
	var r := WAY_M / p.voxel_size
	var c := Vector2(at.x, at.y) / p.voxel_size
	for y in range(maxi(floori(c.y - r), 0), mini(ceili(c.y + r), g.sy - 1) + 1):
		for x in range(maxi(floori(c.x - r), 0), mini(ceili(c.x + r), g.sx - 1) + 1):
			if Vector2(x + 0.5, y + 0.5).distance_to(c) >= r:
				continue
			for z in g.sz:
				if g.get_at(x, y, z) != 0:
					return false
	return true


## Whether there is structure left and right of, above and below the line through `at`: a ring, not a gap beside a hull.
func _framed(p: WorkShape.Plan, at: Vector3) -> bool:
	var g := p.grid
	var c := Vector3i(at / p.voxel_size)
	var found := 0
	for d: Vector3i in [Vector3i.RIGHT, Vector3i.LEFT, Vector3i.UP, Vector3i.DOWN]:
		var hit := false
		for k in range(1, maxi(g.sx, g.sy)):
			var q := c + d * k
			for z in g.sz:
				hit = hit or g.get_at(q.x, q.y, z) != 0
			if hit:
				break
		found += 1 if hit else 0
	return found == 4


func _test_gate(p: WorkShape.Plan) -> void:
	var at := p.mouth.origin
	_check("mouth along z", p.mouth.basis.is_equal_approx(Basis.IDENTITY), str(p.mouth.basis))
	_check("60 m of mouth a ship flies through", _way_free(p, at) and _framed(p, at), str(at))
	var g := p.grid
	_check("mouth inside the grid", at.x > 0.0 and at.y > 0.0 and at.z > 0.0 and at.x < g.sx * p.voxel_size
			and at.y < g.sy * p.voxel_size and at.z < g.sz * p.voxel_size, str(at))


func _test_yard(p: WorkShape.Plan) -> void:
	var g := p.grid
	var found := Vector3.INF
	for y in range(8, g.sy - 8, 4):
		for x in range(8, g.sx - 8, 4):
			var at := Vector3(x, y, g.sz * 0.5) * p.voxel_size
			if found == Vector3.INF and _way_free(p, at) and _framed(p, at):
				found = at
	_check("a ship flies through the yard", found != Vector3.INF)


## The exchange is the colourful one: containers in many paints.
func _test_exchange(p: WorkShape.Plan) -> void:
	var paints := {}
	var g := p.grid
	for i in g.cells.size():
		if g.cells[i] != 0 and g.paint[i] != 0:
			paints[g.paint[i]] = (paints.get(g.paint[i], 0) as int) + 1
	var many := 0
	for k: int in paints:
		many += 1 if (paints[k] as int) >= 150 else 0
	_check("containers in many colours", many >= 6, str(paints))
