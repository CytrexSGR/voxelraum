extends SceneTree
## Build by steps, axes and faces (docs/plan-build-step.md): the pure logic of BuildCursor. Camera-relative axes, the stepped
## position and its bounds, the sized box, the flat face and the axis locks. No Main, no scene tree.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_build_cursor.gd

const R := Vector3i.RIGHT
const L := Vector3i.LEFT
const U := Vector3i.UP
const D := Vector3i.DOWN
const B := Vector3i.BACK     # +Z
const F := Vector3i.FORWARD  # -Z

var _failed := 0


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	await process_frame
	_axes()
	_position_and_bounds()
	_steps_and_advance()
	_mouse_reference()
	_size_box()
	_face_region()
	_locks()
	_projection()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


static func _body() -> VoxelBody:
	var b := VoxelBody.new()
	b.grid = VoxelGrid.new(10, 8, 12)
	b.voxel_size = 0.5
	b.origin_offset = Vector3(-2.0, 1.0, 3.0)
	return b


static func _cam(yaw_deg: float, pitch: float) -> Basis:
	return Basis(Vector3.UP, deg_to_rad(yaw_deg)) * Basis(Vector3.RIGHT, -pitch)


func _axes() -> void:
	# yaw = 10 + 45 k degrees: [right, away] for a level body
	var want: Array = [[R, F], [F, L], [F, L], [L, B], [L, B], [B, R], [B, R], [R, F]]
	var bad := ""
	for pitch: float in [1.2, 0.35, -0.6]:
		for k in 8:
			var got := BuildCursor.axes(Basis.IDENTITY, _cam(10.0 + 45.0 * k, pitch))
			var w: Array = want[k]
			if got[0] != w[0] or got[1] != U or got[2] != w[1]:
				bad += "yaw %d pitch %.2f: %s; " % [10 + 45 * k, pitch, got]
	_check("axes: 8 yaws x 3 pitches", bad == "", bad)
	var down := BuildCursor.axes(Basis.IDENTITY, _cam(10.0, PI / 2.0))
	_check("axes: straight down, away is the top of the screen", down[0] == R and down[1] == U and down[2] == F, str(down))
	var up := BuildCursor.axes(Basis.IDENTITY, _cam(10.0, -PI / 2.0))
	_check("axes: straight up, away by the camera's up", up[0] == R and up[1] == U and up[2] == B, str(up))
	var steep := BuildCursor.axes(Basis.IDENTITY, _cam(10.0, -1.5))
	_check("axes: the orbit's steepest pitch counts as straight", steep[2] == B, str(steep))
	# rolled a quarter turn about Z: grid x points to the world's up, grid y to the left
	var roll := BuildCursor.axes(Basis(Vector3.BACK, PI / 2.0), _cam(10.0, 0.35))
	_check("axes: body rolled a quarter turn", roll[0] == D and roll[1] == R and roll[2] == F, str(roll))
	var tilt := Basis(Vector3(1, 0, 1).normalized(), 0.4) * Basis(Vector3.UP, PI)
	var t := BuildCursor.axes(tilt.scaled(Vector3.ONE * 0.5), _cam(10.0, 0.35))
	_check("axes: tilted, turned and scaled body", t[0] == L and t[1] == U and t[2] == B, str(t))


func _position_and_bounds() -> void:
	var b := _body()
	var c := Vector3i(3, 2, 5)
	var m := BuildCursor.cell_to_metres(b, c)
	_check("position: cell centre in body-local metres", m.is_equal_approx(Vector3(-0.25, 2.25, 5.75)), str(m))
	_check("position: and back", BuildCursor.metres_to_cell(b, m) == c)
	_check("bounds: clamped to the grid plus 24", BuildCursor.clamp_cell(b.grid, Vector3i(-99, 99, 36)) == Vector3i(-24, 31, 35),
		str(BuildCursor.clamp_cell(b.grid, Vector3i(-99, 99, 36))))
	var cur := BuildCursor.new()
	cur.start(b, c, Vector2(100, 100))
	_check("position: start steps the ghost at the cell", cur.stepped and cur.cell(b) == c)
	# the grid grows: every index shifts, origin_offset moves back, the ghost stays where it is
	b.grid = b.grid.grown(Vector3i(4, 0, 2), Vector3i(14, 8, 14))
	b.origin_offset -= Vector3(4, 0, 2) * b.voxel_size
	_check("position: survives grid growth", cur.cell(b) == c + Vector3i(4, 0, 2), str(cur.cell(b)))
	cur.start(b, Vector3i(500, 0, 0), Vector2.ZERO)
	_check("bounds: start is clamped", cur.cell(b) == Vector3i(37, 0, 0), str(cur.cell(b)))
	b.free()


func _steps_and_advance() -> void:
	var b := _body()
	var cur := BuildCursor.new()
	cur.start(b, Vector3i(3, 2, 5), Vector2.ZERO)
	_check("step: moves one cell", cur.step(b, R, Vector2.ZERO) == "" and cur.cell(b) == Vector3i(4, 2, 5) and cur.last_step == R)
	for k in 60:
		cur.step(b, D, Vector2.ZERO)
	_check("step: stops at the bound", cur.cell(b) == Vector3i(4, -24, 5), str(cur.cell(b)))
	cur.start(b, Vector3i(3, 2, 5), Vector2.ZERO)
	cur.leave()
	_check("leave: not stepped, no last step", not cur.stepped and cur.last_step == Vector3i.ZERO)
	cur.size = Vector3i(3, 2, 4)
	cur.start(b, Vector3i(3, 2, 5), Vector2.ZERO)
	cur.advance(b, U)
	_check("advance: without a step, along the face normal by its size", cur.cell(b) == Vector3i(3, 4, 5), str(cur.cell(b)))
	cur.step(b, F, Vector2.ZERO)
	cur.advance(b, U)
	_check("advance: by its size in the direction of the last step", cur.cell(b) == Vector3i(3, 4, 0), str(cur.cell(b)))
	cur.toggle_lock(2, b, cur.cell(b))
	var why := cur.advance(b, U)
	_check("advance: not along a locked axis", why != "" and cur.cell(b) == Vector3i(3, 4, 0), why)
	b.free()


func _mouse_reference() -> void:
	var b := _body()
	var cur := BuildCursor.new()
	cur.start(b, Vector3i.ZERO, Vector2(100, 100))
	_check("mouse: 14 px is not movement", not cur.mouse_moved(Vector2(114, 100)))
	_check("mouse: more than 14 px is", cur.mouse_moved(Vector2(110, 111)))
	cur.step(b, R, Vector2(200, 100))
	_check("mouse: a step takes a new reference", not cur.mouse_moved(Vector2(200, 100)) and cur.mouse_moved(Vector2(100, 100)))
	cur.take_reference(Vector2(300, 300))
	_check("mouse: after orbit or pan a new reference", not cur.mouse_moved(Vector2(300, 300)))
	b.free()


func _size_box() -> void:
	var cur := BuildCursor.new()
	var at := Vector3i(5, 5, 5)
	_check("size: 1 x 1 x 1 is the cell", cur.size_box(at, U) == [at, at])
	cur.resize(0, 1, U)
	cur.resize(0, 1, U)
	cur.resize(1, 1, U)
	cur.resize(2, 1, U)
	_check("size: per body axis", cur.size == Vector3i(3, 2, 2), str(cur.size))
	var up := cur.size_box(at, U)
	_check("size: centred in the face plane, outward along the normal", up == [Vector3i(4, 5, 5), Vector3i(6, 6, 6)], str(up))
	var down := cur.size_box(at, D)
	_check("size: negative normal goes the other way", down == [Vector3i(4, 4, 5), Vector3i(6, 5, 6)], str(down))
	var side := cur.size_box(at, L)
	_check("size: the same size on a side face", side == [Vector3i(3, 5, 5), Vector3i(5, 6, 6)], str(side))
	for k in 9:
		cur.resize(0, -1, U)
	_check("size: at least 1", cur.size.x == 1, str(cur.size))
	for k in 99:
		cur.resize(0, 1, U)
		cur.resize(1, 1, U)
	var depth := Tuning.g().build_box_max_depth
	_check("size: capped by the box depth along the normal, BOX_REACH in the plane",
		cur.size.x == BuildMode.BOX_REACH and cur.size.y == depth, str(cur.size))
	var turned := cur.size_box(at, R)
	_check("size: a long side is cut when it becomes the normal", turned[1].x - turned[0].x + 1 == depth, str(turned))
	var b := _body()
	cur.toggle_lock(0, b, at)
	b.free()
	cur.reset()
	_check("size: reset gives 1 x 1 x 1 and free axes", cur.size == Vector3i.ONE and cur.locks == 0)


## A 6 x 1 x 6 plate of hull on layer y = 2.
static func _plate() -> VoxelGrid:
	var g := VoxelGrid.new(8, 6, 8)
	for x in range(1, 7):
		for z in range(1, 7):
			g.set_at(x, 2, z, Blocks.S_HULL)
	return g


func _face_region() -> void:
	var g := _plate()
	var r := BuildCursor.face_region(g, Vector3i(1, 2, 1), U, 100)
	var cells: Array = r["cells"]
	_check("face: the whole flat face", cells.size() == 36 and not (r["over"] as bool), str(r))
	# a wall on the plate splits it: cells under the wall have nothing empty in front
	for x in range(1, 7):
		g.set_at(x, 3, 3, Blocks.S_HULL)
	cells = BuildCursor.face_region(g, Vector3i(1, 2, 1), U, 100)["cells"]
	_check("face: stops where the front is not empty", cells.size() == 12, str(cells.size()))
	_check("face: nothing from a covered cell", (BuildCursor.face_region(g, Vector3i(1, 2, 3), U, 100)["cells"] as Array).is_empty())
	g = _plate()
	g.set_at(2, 2, 1, 0)
	g.set_at(1, 2, 2, 0)
	cells = BuildCursor.face_region(g, Vector3i(1, 2, 1), U, 100)["cells"]
	_check("face: a diagonal neighbour does not touch", cells == [Vector3i(1, 2, 1)], str(cells))
	g = _plate()
	g.set_at(3, 2, 3, Blocks.TURRET_BASE)
	g.set_at(4, 2, 3, Blocks.TURRET)
	g.set_at(5, 2, 3, Blocks.ANTENNA)
	cells = BuildCursor.face_region(g, Vector3i(1, 2, 1), U, 100)["cells"]
	_check("face: module cells and props are left out", cells.size() == 33, str(cells.size()))
	g = _plate()
	r = BuildCursor.face_region(g, Vector3i(1, 2, 1), U, 36)
	_check("face: exactly the cap is not over", (r["cells"] as Array).size() == 36 and not (r["over"] as bool))
	r = BuildCursor.face_region(g, Vector3i(1, 2, 1), U, 10)
	_check("face: over the cap stops there", (r["cells"] as Array).size() == 10 and r["over"] as bool, str((r["cells"] as Array).size()))
	r = BuildCursor.face_region(g, Vector3i(1, 2, 1), L, 100)
	_check("face: a side face", (r["cells"] as Array).size() == 6, str(r))


func _locks() -> void:
	var b := _body()
	var cur := BuildCursor.new()
	cur.start(b, Vector3i(3, 2, 5), Vector2.ZERO)
	_check("lock: toggles on", cur.toggle_lock(1, b, cur.cell(b)) and cur.is_locked(1) and cur.locks == 2)
	var why := cur.step(b, D, Vector2.ZERO)
	_check("lock: a step along it does nothing and names the axis", why.contains("Y") and cur.cell(b) == Vector3i(3, 2, 5), why)
	_check("lock: the refused step is not the last step", cur.last_step == Vector3i.ZERO)
	_check("lock: other axes still step", cur.step(b, R, Vector2.ZERO) == "" and cur.cell(b) == Vector3i(4, 2, 5))
	_check("lock: keeps its coordinate", cur.apply_locks(b, Vector3i(7, 7, 7)) == Vector3i(7, 2, 7))
	cur.leave()
	cur.start(b, Vector3i(1, 6, 1), Vector2.ZERO)
	_check("lock: holds for a new start", cur.cell(b) == Vector3i(1, 2, 1), str(cur.cell(b)))
	b.grid = b.grid.grown(Vector3i(0, 4, 0), Vector3i(10, 12, 12))
	b.origin_offset -= Vector3(0, 4, 0) * b.voxel_size
	_check("lock: survives grid growth", cur.apply_locks(b, Vector3i.ZERO) == Vector3i(0, 6, 0), str(cur.apply_locks(b, Vector3i.ZERO)))
	_check("lock: toggles off", not cur.toggle_lock(1, b, cur.cell(b)) and cur.locks == 0)
	b.free()


static func _hit(r: Dictionary) -> Vector3i:
	return r.get("cell", Vector3i.MIN) as Vector3i


func _projection() -> void:
	var at := Vector3i(3, 2, 5)
	var o := Vector3(20.0, 12.0, 5.5)
	var aim := (Vector3(8.5, 2.5, 5.5) - o).normalized()
	# one free axis (x): y and z locked
	var r := BuildCursor.ray_on_free(o, aim, at, 2 | 4)
	_check("projection: one free axis, the nearest point of the line", _hit(r) == Vector3i(8, 2, 5), str(r))
	r = BuildCursor.ray_on_free(o, (Vector3(8.5, 2.5, 7.5) - o).normalized() * 3.0, at, 2 | 4)
	_check("projection: a ray that misses the line, any length of direction", _hit(r).y == 2 and _hit(r).z == 5
		and absi(_hit(r).x - 8) <= 1, str(r))
	_check("projection: ray parallel to the line", BuildCursor.ray_on_free(o, Vector3.RIGHT, at, 2 | 4).is_empty())
	_check("projection: line behind the camera", BuildCursor.ray_on_free(o, -aim, at, 2 | 4).is_empty())
	# two free axes (x, z): y locked
	aim = (Vector3(1.5, 2.5, 9.5) - o).normalized()
	r = BuildCursor.ray_on_free(o, aim, at, 2)
	_check("projection: two free axes, the crossing of the plane", _hit(r) == Vector3i(1, 2, 9), str(r))
	_check("projection: ray parallel to the plane", BuildCursor.ray_on_free(o, Vector3(1, 0, 1), at, 2).is_empty())
	_check("projection: plane behind the camera", BuildCursor.ray_on_free(o, -aim, at, 2).is_empty())
	_check("projection: three free axes are left to picking", BuildCursor.ray_on_free(o, aim, at, 0).is_empty())
	_check("projection: all locked, the ghost stands still", _hit(BuildCursor.ray_on_free(o, aim, at, 7)) == at)
	var b := _body()
	var cur := BuildCursor.new()
	cur.toggle_lock(1, b, at)
	r = cur.mouse_cell(b, o, Vector3(500.0, -9.5, 0.0))
	_check("projection: the mouse cell is clamped to the bounds", _hit(r) == Vector3i(33, 2, 5), str(r))
	var xf := Transform3D(Basis(Vector3(1, 2, 3).normalized(), 0.8), Vector3(4, -7, 2))
	var from_g := Vector3(20.0, 12.0, 5.5)
	var to_g := Vector3(1.5, 2.5, 9.5)
	var from_w := xf * (b.origin_offset + from_g * b.voxel_size)
	var to_w := xf * (b.origin_offset + to_g * b.voxel_size)
	var ray := BuildCursor.to_grid_ray(xf, b, from_w, (to_w - from_w).normalized())
	_check("projection: world ray into grid space of a turned body", ray[0].is_equal_approx(from_g)
		and ray[1].normalized().is_equal_approx((to_g - from_g).normalized()), str(ray))
	b.free()
