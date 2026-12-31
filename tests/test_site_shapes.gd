extends SceneTree
## The shapes of the four faction building sites and the order they are laid in. Run:
## godot --audio-driver Dummy --headless --path . --script tests/test_site_shapes.gd

const Calib := preload("res://tests/timing_calib.gd")
## The four great works as they were before the sites borrowed their means: same cells, same order. A deliberate change to a
## great work changes its number here.
const WORKS := {"yard": 2007607151, "exchange": 1507131482, "array": 732295622, "gate": 1165949763}
const LIT: Array[int] = [Blocks.LIGHT, Blocks.GLASS, Blocks.GREEN_GLASS, Blocks.NEON]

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
	_check("four kinds", SiteShape.KINDS == ["foundry", "dockyard", "bastion", "habitat"], str(SiteShape.KINDS))
	var sizes := {}
	for kind in SiteShape.KINDS:
		var t0 := Time.get_ticks_usec()
		var p := SiteShape._make(kind)
		var ms := float(Time.get_ticks_usec() - t0) / 1000.0
		var g := p.grid
		print("MEASURE ", kind, " %.0f ms, cells %d, size %s" % [ms, g.count, Vector3i(g.sx, g.sy, g.sz) * int(p.voxel_size)])
		_check("made in time " + kind, ms <= Calib.limit(1000.0), "%.0f ms" % ms)
		_check("same every time " + kind, _digest(p) == _digest(SiteShape._make(kind)))
		sizes[Vector3i(g.sx, g.sy, g.sz)] = true
		_test_size(kind, p)
		_test_order(kind, p)
		_test_light(kind, p)
	_check("four different shapes", sizes.size() == 4, str(sizes.keys()))
	_check("plan is made once", SiteShape.plan("bastion") == SiteShape.plan("bastion"))
	for kind: String in WORKS:
		var got := _digest(WorkShape._make(kind))
		_check("great work unchanged " + kind, got == (WORKS[kind] as int), str(got))
	print("site shapes: failed=%d" % _failed)
	quit(1 if _failed > 0 else 0)


func _digest(p: WorkShape.Plan) -> int:
	return hash([p.grid.sx, p.grid.sy, p.grid.sz, p.grid.cells, p.grid.paint, p.grid.shade, p.grid.rot, p.order,
			p.stage_end, p.radius_m, p.mouth])


func _test_size(kind: String, p: WorkShape.Plan) -> void:
	var g := p.grid
	var m := Vector3(g.sx, g.sy, g.sz) * p.voxel_size
	var longest := m[m.max_axis_index()]
	_check("blocks of 4 m " + kind, p.voxel_size == WorkShape.VOXEL_M and p.kind == kind, str(p.voxel_size))
	_check("260 to 420 m across " + kind, longest >= 260.0 and longest <= 420.0, str(m))
	_check("9000 to 25000 cells " + kind, g.count >= 9000 and g.count <= 25000, str(g.count))
	# laying drops whatever it cannot reach, so a part drawn loose shows as a missing cell
	var drawn := SiteShape._draw(kind).cells.size()
	_check("nothing drawn floats " + kind, g.count == drawn, "%d laid of %d" % [g.count, drawn])
	var hull := 0
	var trim := 0
	for i in g.cells.size():
		if g.cells[i] != 0:
			hull += 1 if g.paint[i] == SiteShape.HULL_PAINT else 0
			trim += 1 if g.paint[i] == SiteShape.TRIM_PAINT else 0
	_check("room for the faction's colours " + kind, hull >= g.count / 10 and trim >= g.count / 100, "%d %d" % [hull, trim])


## Every solid cell once, five stages, and nothing is ever laid in the air: the site is one piece at every step.
func _test_order(kind: String, p: WorkShape.Plan) -> void:
	var g := p.grid
	var ends := p.stage_end
	var rising := ends.size() == 5 and ends[0] > 0
	for s in range(1, ends.size()):
		rising = rising and ends[s] > ends[s - 1]
	_check("five stages that each add something " + kind, rising and ends[ends.size() - 1] == g.count, str(ends))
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


## Lamps and windows come with the last stage, and never in a colour the faction would replace.
func _test_light(kind: String, p: WorkShape.Plan) -> void:
	var g := p.grid
	var early := 0
	var swapped := 0
	for n in p.order.size():
		var i := p.order[n]
		if not g.cells[i] in LIT:
			continue
		early += 1 if p.stage_end.size() == 5 and n < p.stage_end[3] else 0
		swapped += 1 if g.paint[i] == SiteShape.HULL_PAINT or g.paint[i] == SiteShape.TRIM_PAINT else 0
	_check("lamps " + kind, g.count_of(Blocks.LIGHT) >= 100, str(g.count_of(Blocks.LIGHT)))
	_check("no light before the last stage " + kind, early == 0, str(early))
	_check("glow keeps its own colour " + kind, swapped == 0, str(swapped))
	_check("no core, no turrets " + kind, g.count_of(Blocks.CORE) == 0 and g.count_of(Blocks.TURRET) == 0)
