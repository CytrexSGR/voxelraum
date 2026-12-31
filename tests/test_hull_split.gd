extends SceneTree
## Explains the "hull jump" seen in the combat 2 playtest (0.465 -> 0.049 in 1 s): the hull readout is the hit points
## still on the main body, so a piece that breaks off takes all its hit points with it in one tick. Run:
## godot --audio-driver Dummy --headless --fixed-fps 60 --path . --script tests/test_hull_split.gd

var _failed := 0
var _holder: Node3D


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run()


func _remaining_hp(s: Ship) -> float:
	var sum := 0.0
	for k: int in s.grid.hp.size():
		if s.grid.cells[k] != 0:
			sum += s.grid.hp[k]
	return sum


func _run() -> void:
	await process_frame
	InputSetup.install()
	VoxelBody.async_meshing = false
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder
	# Dumbbell: two 8 x 5 x 5 blocks joined by a single cell, the core in the left one.
	var g := VoxelGrid.new(17, 5, 5)
	for x in 17:
		for y in 5:
			for z in 5:
				if x < 8 or x > 8 or (y == 2 and z == 2):
					g.set_at(x, y, z, Blocks.HULL, 128)
	g.set_at(3, 2, 2, Blocks.CORE, 128)
	var ship := Ship.new()
	_holder.add_child(ship)
	ship.setup_ship({"grid": g, "voxel_size": 0.5, "cockpit": Vector3(3.5, 2.5, 2.5)}, 0)
	ship.can_sleep = false
	await physics_frame
	_check("fresh ship is at 100 %", is_equal_approx(ship.hull_fraction(), 1.0))
	var cut := Vector3i(8, 2, 2)
	_check("the bridge cell disconnects", ship.would_disconnect(cut))
	var h0 := ship.hull_fraction()
	var count0 := ship.grid.count
	ship.damage_sphere(ship.cell_center_world(cut), 0.1, 100000.0, 1.0, 1.0)
	var hull_direct := ship.hull_fraction()   # before the physics tick runs the split
	await physics_frame
	await physics_frame
	var h1 := ship.hull_fraction()
	var lost_cells := count0 - ship.grid.count
	var debris := 0
	for n: Node in _holder.get_children():
		if n is VoxelBody and n != ship:
			debris += 1
	print("HULLSPLIT hull %.3f -> direct %.3f -> after split %.3f, cells %d -> %d, debris pieces %d" % [h0, hull_direct, h1, count0, ship.grid.count, debris])
	_check("the cut removed more than the hit cells (a piece broke off)", lost_cells > 40 and debris > 0, "lost %d debris %d" % [lost_cells, debris])
	_check("the split is one jump on top of the direct damage", h1 < hull_direct - 0.02, "direct %.3f after %.3f" % [hull_direct, h1])
	_check("hull is exactly the hit points left on the main body", is_equal_approx(h1, _remaining_hp(ship) / ship.initial_hp), "hull %.4f vs %.4f" % [h1, _remaining_hp(ship) / ship.initial_hp])
	# Free the ships and the piece, and let the engine settle before quitting.
	for nn: Node in _holder.get_children():
		nn.queue_free()
	for k in 30:
		await physics_frame
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)
