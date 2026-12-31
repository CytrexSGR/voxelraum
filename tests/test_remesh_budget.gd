extends SceneTree
## The chunk budgets of a physics tick (`VoxelBody.dispatch_budget_ms` and its two siblings) bound what a body does beyond
## its first chunk. That first chunk goes through for every body whatever the others spent, so a hit moves the colliders and
## a broken-off piece appears as fast in a big battle as alone.
## Run: godot --headless --fixed-fps 60 --path . --script tests/test_remesh_budget.gd

## Bodies ahead in the tree that change every tick and so keep every budget spent.
const BUSY := 8

var _failed := 0
var _world: Node3D
var _piece: VoxelBody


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
	Rand.seed_all(11)
	_world = Node3D.new()
	root.add_child(_world)
	VoxelBody.debris_parent = _world
	VoxelBody.piece_hook = func(p: VoxelBody) -> void:
		_piece = p
	await _test_one_per_body()
	await _test_hit_collider()
	await _test_broken_off_piece()
	await _test_flush_with_spent_budget()
	VoxelBody.piece_hook = Callable()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


## One physics tick. The chunk jobs of the one before are waited for, so the machine's load changes no count.
func _tick() -> void:
	for c in _world.get_children():
		(c as VoxelBody)._wait_tasks()
	await physics_frame
	await process_frame


## A hull block of `n` chunks in a row, built and at rest.
func _block(n: int, at: Vector3) -> VoxelBody:
	var g := VoxelGrid.new(VoxelBody.CHUNK * n, 6, 6)
	for x in g.sx:
		for y in g.sy:
			for z in g.sz:
				g.set_at(x, y, z, 1)
	var b := VoxelBody.new()
	b.can_sleep = false
	_world.add_child(b)
	b.position = at
	b.setup(g, 1.0, false)
	return b


func _busy_bodies() -> Array[VoxelBody]:
	var out: Array[VoxelBody] = []
	for i in BUSY:
		out.append(_block(1, Vector3(0, 40 * (i + 1), 0)))
	return out


## Changes one cell in the middle of chunk `k` (the look only, level 1).
func _dirty(b: VoxelBody, k: int) -> void:
	b._mark_dirty(VoxelBody.CHUNK * k + 8, 3, 3, 1)
	b.set_physics_process(true)


func _budgets(ms: float) -> void:
	VoxelBody.dispatch_budget_ms = ms
	VoxelBody.mesh_budget_ms = ms
	VoxelBody.collider_budget_ms = ms


func _clear() -> void:
	_budgets(2.0)
	for c in _world.get_children():
		c.queue_free()
	for i in 2:
		await _tick()


## Whether a ray from above meets `b` at the height of its top face over the grid cell (x, ., z).
func _top_hit(b: VoxelBody, x: int, z: int) -> bool:
	var top := b.cell_center_world(Vector3i(x, b.grid.sy - 1, z))
	var q := PhysicsRayQueryParameters3D.create(top + Vector3(0, 5, 0), top)
	var h := _world.get_world_3d().direct_space_state.intersect_ray(q)
	return not h.is_empty() and h["collider"] == b


func _test_one_per_body() -> void:
	var bodies := _busy_bodies()
	await _tick()
	_budgets(0.0001)
	for b in bodies:
		_dirty(b, 0)
	await physics_frame
	await process_frame
	_check("a spent budget still lets every body start a chunk", VoxelBody.jobs_in_flight == BUSY,
		"%d of %d jobs" % [VoxelBody.jobs_in_flight, BUSY])
	await _clear()


## Ticks until the box of a removed cell is gone from the physics world, the body last in the tree.
func _ticks_until_hole(budget_ms: float) -> int:
	var busy := _busy_bodies()
	var target := _block(1, Vector3(100, 0, 0))
	for i in 3:
		await _tick()
	_budgets(budget_ms)
	for b in busy:
		b.remove_cell(Vector3i(2, 5, 2))
	target.remove_cell(Vector3i(8, 5, 3))
	var after := -1
	for i in 30:
		for k in busy.size():
			busy[k].remove_cell(Vector3i(3 + i % 12, 5, i / 12))
		await _tick()
		if not _top_hit(target, 8, 3):
			after = i + 1
			break
	await _clear()
	return after


func _test_hit_collider() -> void:
	var alone := await _ticks_until_hole(1000.0)
	var loaded := await _ticks_until_hole(0.0001)
	_check("a removed cell leaves the physics world as soon when others spend the budgets", alone > 0 and loaded == alone,
		"%d ticks with free budgets, %d with spent ones" % [alone, loaded])


func _test_broken_off_piece() -> void:
	var busy := _busy_bodies()
	var hull := _block(10, Vector3(100, 0, 0))
	for i in 3:
		await _tick()
	_budgets(0.0001)
	var plane := PackedInt32Array()
	for y in hull.grid.sy:
		for z in hull.grid.sz:
			plane.append(hull.grid.index(64, y, z))
	_piece = null
	hull.drop_cells(plane)
	var first := -1
	var all := -1
	var chunks := 4  # 64 cells long
	for i in 30:
		for b in busy:
			_dirty(b, 0)
		await _tick()
		if _piece == null:
			continue
		var meshed := _piece.chunk_meshes().size()
		if meshed > 0 and first < 0:
			first = i + 1
		if meshed == chunks and _top_hit(_piece, 2, 2) and _top_hit(_piece, 61, 2):
			all = i + 1
			break
	# One chunk per tick, as for a body alone with spent budgets: the split tick, its jobs, then the collider.
	_check("a broken-off piece shows its first chunk at once when others spend the budgets", first > 0 and first <= 3, "after %d" % first)
	_check("and is whole, mesh and collider, a tick per chunk later", all > 0 and all <= chunks + 3, "after %d, %d chunks" % [all, chunks])
	await _clear()


## `flush_meshing` runs inside one tick: a spent budget must not stop it.
func _test_flush_with_spent_budget() -> void:
	var a := _block(4, Vector3.ZERO)
	var b := _block(4, Vector3(0, 40, 0))
	await _tick()
	_budgets(0.0)
	for k in 4:
		_dirty(a, k)
		_dirty(b, k)
	a.flush_meshing()
	b.flush_meshing()
	var clean := func(v: VoxelBody) -> bool: return not v._dirty_any and v._inflight.is_empty() and v._ready_results.is_empty()
	_check("flush_meshing finishes without any budget", (clean.call(a) as bool) and (clean.call(b) as bool))
	await _clear()
