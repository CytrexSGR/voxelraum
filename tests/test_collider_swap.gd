extends SceneTree
## The collider swap of a ticking body happens outside the physics space (`VoxelBody._leave_space`). What the player
## sees must not change: drive, contacts, collision exceptions, sleeping and frozen bodies, areas.
## Run: godot --headless --fixed-fps 60 --path . --script tests/test_collider_swap.gd

var _failed := 0
var _world: Node3D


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
	Rand.seed_all(5)
	_world = Node3D.new()
	root.add_child(_world)
	VoxelBody.debris_parent = _world
	await _test_drive()
	await _test_outside_the_tick()
	await _test_ram_and_exception()
	await _test_ram_into_gone()
	await _test_dock_contact()
	await _test_sleeping_frozen_area()
	await _test_main_spawns_built()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _steps(n: int) -> void:
	for i in n:
		await physics_frame
	await process_frame


func _ship(pos: Vector3) -> Ship:
	var s := Fleet.spawn(_world, Fleet.blueprint("corvette", "shipwrights", 700), 0, "shipwrights", Transform3D(Basis(), pos))
	s.can_sleep = false
	s.ram_immune = true
	return s


## Marks every chunk of `b` for a new collider with unchanged cells: the next tick swaps identical boxes.
func _dirty_all(b: VoxelBody) -> void:
	b._mark_region_dirty(Vector3i.ZERO, Vector3i(b.grid.sx, b.grid.sy, b.grid.sz), 2)
	b.set_physics_process(true)


func _boxes(b: VoxelBody) -> int:
	return b.get_shape_owners().size()


func _clear() -> void:
	for c in _world.get_children():
		c.queue_free()
	await _steps(3)


func _test_drive() -> void:
	VoxelBody.async_meshing = false
	var ships: Array[Ship] = [_ship(Vector3.ZERO), _ship(Vector3(500, 0, 0))]
	await _steps(3)
	var boxes := _boxes(ships[1])
	for s in ships:
		s.cmd_thrust = Vector3(0.3, 0.2, 1.0)
		s.cmd_has_target = true
		s.cmd_target = Basis(Vector3.UP, 1.2) * Basis(Vector3.RIGHT, 0.4)
	for i in 60:
		_dirty_all(ships[1])
		await physics_frame
	await process_frame
	var a := ships[0]
	var b := ships[1]
	_check("swapped colliders are all there", _boxes(b) == boxes, "%d of %d" % [_boxes(b), boxes])
	_check("the drive still moves the ship", a.linear_velocity.length() > 3.0 and a.angular_velocity.length() > 0.05,
			"v=%s w=%s" % [a.linear_velocity, a.angular_velocity])
	_check("a ship swapping every step flies as an untouched one (velocity)",
			a.linear_velocity.distance_to(b.linear_velocity) < 0.001, "%s vs %s" % [a.linear_velocity, b.linear_velocity])
	_check("a ship swapping every step flies as an untouched one (spin)",
			a.angular_velocity.distance_to(b.angular_velocity) < 0.001, "%s vs %s" % [a.angular_velocity, b.angular_velocity])
	_check("a ship swapping every step flies as an untouched one (place)",
			a.position.distance_to(b.position - Vector3(500, 0, 0)) < 0.001, "%s vs %s" % [a.position, b.position])
	await _clear()


## `flush_meshing` from after the step (the path of `Main.detach_home`, the inspector, a look switch): a body taken out
## of the space there is never synced again, so this path must leave it in.
func _test_outside_the_tick() -> void:
	VoxelBody.async_meshing = false
	var a := _ship(Vector3.ZERO)
	var b := _ship(Vector3(0, 0, -(a.grid.sz * a.voxel_size + 0.3)))
	await _steps(3)
	var z0 := a.position.z
	var contacts := 0
	for i in 60:
		await process_frame
		_dirty_all(a)
		a.flush_meshing()
		a.set_physics_process(true)
		a.linear_velocity = Vector3(0, 0, -2)
		b.linear_velocity = Vector3(0, 0, -1)
		await physics_frame
		if a._last_contacts > 0:
			contacts += 1
	_check("flush_meshing every step keeps the body moving", a.position.z < z0 - 0.8, "moved %.2f" % (a.position.z - z0))
	_check("flush_meshing every step keeps the contact", contacts > 30, "contact steps %d" % contacts)
	await _clear()


func _test_ram_and_exception() -> void:
	VoxelBody.async_meshing = false
	for exception: bool in [false, true]:
		var a := _ship(Vector3.ZERO)
		var len_m := a.grid.sz * a.voxel_size
		var b := _ship(Vector3(0, 0, -(len_m + 6.0)))
		a.ram_immune = false
		b.ram_immune = false
		await _steps(3)
		if exception:
			a.add_collision_exception_with(b)
			b.add_collision_exception_with(a)
		var cells := a.grid.count + b.grid.count
		a.linear_velocity = Vector3(0, 0, -20)
		b.linear_velocity = Vector3(0, 0, 20)
		var contacts := 0
		for i in 60:
			_dirty_all(a)
			_dirty_all(b)
			await physics_frame
			if a._last_contacts > 0:
				contacts += 1
		await process_frame
		var lost := cells - a.grid.count - b.grid.count
		if exception:
			_check("a collision exception survives the swaps", contacts == 0 and lost == 0 and a.position.z < b.position.z,
					"contacts %d, cells lost %d, a.z %.1f b.z %.1f" % [contacts, lost, a.position.z, b.position.z])
		else:
			_check("ramming while swapping still costs cells and does not pass through",
					contacts > 0 and lost > 0 and a.position.z > b.position.z, "contacts %d, cells lost %d, a.z %.1f b.z %.1f" % [contacts, lost, a.position.z, b.position.z])
		await _clear()


## The player's ship resting against a frozen hull (docking): contact every step, no drifting through.
## What was rammed can be shot to pieces and freed before the damage is dealt: the ship still takes its share.
func _test_ram_into_gone() -> void:
	var a := _ship(Vector3.ZERO)
	a.ram_immune = false
	await _steps(3)
	var gone := Node3D.new()
	var cells := a.grid.count
	a._ram_queue.append({"pos": a.cell_world(a.grid.first_of(Blocks.CORE)), "dv": 80.0, "other": gone})
	gone.free()
	a._apply_ram()
	_check("ramming something that is gone still costs cells", a.grid.count < cells, "%d of %d cells" % [a.grid.count, cells])
	await _clear()


func _test_dock_contact() -> void:
	VoxelBody.async_meshing = false
	var station := VoxelBody.new()
	var g := VoxelGrid.new(20, 20, 4)
	for z in 4:
		for y in 20:
			for x in 20:
				g.set_at(x, y, z, Blocks.HULL)
	_world.add_child(station)
	station.setup(g, 1.0, true)
	var p := _ship(Vector3.ZERO)
	var half := p.grid.sz * p.voxel_size * 0.5
	station.position = Vector3(0, 0, -(half + 2.2))
	await _steps(3)
	var xf := station.global_transform
	var contacts := 0
	var last_z := 0.0
	for i in 120:
		_dirty_all(p)
		_dirty_all(station)
		p.linear_velocity = Vector3(0, 0, -0.5)
		await physics_frame
		if i >= 60:
			if p._last_contacts > 0:
				contacts += 1
			last_z = p.position.z
	await process_frame
	_check("docked ship keeps its contact while both swap", contacts > 50, "contact steps %d of 60" % contacts)
	_check("docked ship does not sink into the station", last_z > station.position.z + 2.0, "z %.2f, station %.2f" % [last_z, station.position.z])
	_check("frozen station stays frozen and in place", station.freeze and station.global_transform.is_equal_approx(xf), str(station.global_position))
	var q := PhysicsRayQueryParameters3D.create(Vector3(8, 8, -30), Vector3(8, 8, 30))
	var hit := _world.get_world_3d().direct_space_state.intersect_ray(q)
	_check("frozen trimesh still answers a ray", not hit.is_empty() and (hit["collider"] as Object) == station, str(hit))
	await _clear()


func _test_sleeping_frozen_area() -> void:
	VoxelBody.async_meshing = false
	var b := VoxelBody.new()
	var g := VoxelGrid.new(4, 4, 4)
	for z in 4:
		for y in 4:
			for x in 4:
				g.set_at(x, y, z, Blocks.HULL)
	_world.add_child(b)
	b.setup(g, 1.0, false)
	var area := Area3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(10, 10, 10)
	cs.shape = box
	area.add_child(cs)
	_world.add_child(area)
	await _steps(5)
	b.sleeping = true
	await _steps(3)
	var slept := b.sleeping
	_dirty_all(b)
	await _steps(3)
	_check("a sleeping body is woken by new colliders, as by a live shape change", slept and not b.sleeping, "slept %s, sleeping %s" % [slept, b.sleeping])
	_check("an area still holds the body after a swap", area.get_overlapping_bodies().has(b), str(area.get_overlapping_bodies()))
	var q := PhysicsRayQueryParameters3D.create(Vector3(0, 20, 0), Vector3(0, -20, 0))
	var hit := _world.get_world_3d().direct_space_state.intersect_ray(q)
	_check("a swapped sleeping body answers a ray", not hit.is_empty() and (hit["collider"] as Object) == b, str(hit))
	b.sleeping = false
	b.linear_velocity = Vector3(1, 0, 0)
	b.angular_velocity = Vector3(0, 0.5, 0)
	await _steps(2)
	var x0 := b.position.x
	_dirty_all(b)
	await _steps(30)
	_check("an awake body keeps its motion over a swap", b.position.x > x0 + 0.4 and b.linear_velocity.is_equal_approx(Vector3(1, 0, 0))
			and b.angular_velocity.is_equal_approx(Vector3(0, 0.5, 0)), "x %.2f v %s w %s" % [b.position.x - x0, b.linear_velocity, b.angular_velocity])
	await _clear()


## Main builds a ship before it enters the tree, so Jolt builds its compound shape once (a big saved ship loaded
## over a second slower the other way round).
func _test_main_spawns_built() -> void:
	var m := Main.new()
	m._world = _world
	var on_entry: Array[int] = []
	var note := func(n: Node) -> void:
		if n is Ship:
			on_entry.append(_boxes(n as Ship))
	_world.child_entered_tree.connect(note)
	var s := m._spawn_ship(Blueprints.player(), 0, Transform3D(Basis(), Vector3(3, 4, 5)))
	_world.child_entered_tree.disconnect(note)
	_check("Main spawns a ship with its colliders built", on_entry.size() == 1 and on_entry[0] > 0, str(on_entry))
	_check("the spawned ship stands where asked", s.global_position.is_equal_approx(Vector3(3, 4, 5)), str(s.global_position))
	m.free()
	await _clear()
