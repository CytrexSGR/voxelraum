extends SceneTree
## S15 step 2: B7 counts hull splits (a tick in which a split made a piece body), not every tick in which a body lost cells.
## Run: tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_perf_probe_split.gd

var _failed := 0
var _holder: Node3D


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _split(snap: Dictionary) -> Dictionary:
	return snap["split"] as Dictionary


func _body(g: VoxelGrid, vs: float) -> VoxelBody:
	var b := VoxelBody.new()
	b.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
	b.freeze = true
	b.setup(g, vs, false)
	_holder.add_child(b)
	return b


func _run() -> void:
	await process_frame
	InputSetup.install()
	VoxelBody.async_meshing = false
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder
	await _test_check_only()
	await _test_dumbbell()
	await _test_wreck_drops()
	PerfProbe.live_stop()
	for n: Node in _holder.get_children():
		n.queue_free()
	for k in 5:
		await physics_frame
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


## (1) Three or more cells go and nothing separates: a check, no split tick.
func _test_check_only() -> void:
	var g := VoxelGrid.new(9, 9, 9)
	for x in 9:
		for y in 9:
			for z in 9:
				g.set_at(x, y, z, Blocks.HULL, 128)
	var b := _body(g, 0.5)
	await physics_frame
	PerfProbe.live_start()
	await physics_frame
	var destroyed := b.damage_sphere(b.cell_world(g.index(0, 0, 0)), 0.53, 100000.0, 1.0, 1.0)
	await physics_frame
	await physics_frame
	await physics_frame
	var sp := _split(PerfProbe.live_snapshot())
	_check("check: the sphere took 3 or more cells (%d)" % destroyed.size(), destroyed.size() >= 3)
	_check("check: one removal tick is one check", sp["checks"] == 1, str(sp))
	_check("check: no split tick", sp["count"] == 0 and sp["pieces"] == 0 and sp["drops"] == 0, str(sp))
	_check("check: max_ms stays 0", is_zero_approx(sp["max_ms"] as float), str(sp["max_ms"]))
	b.queue_free()
	await physics_frame


## (2) The dumbbell cut makes one piece: one split tick with an inclusive cost.
func _test_dumbbell() -> void:
	var g := VoxelGrid.new(17, 5, 5)
	for x in 17:
		for y in 5:
			for z in 5:
				if x < 8 or x > 8 or (y == 2 and z == 2):
					g.set_at(x, y, z, Blocks.HULL, 128)
	g.set_at(3, 2, 2, Blocks.CORE, 128)
	var b := _body(g, 0.5)
	b.anchor = g.first_of(Blocks.CORE)
	await physics_frame
	PerfProbe.live_start()
	await physics_frame
	b.damage_sphere(b.cell_world(g.index(8, 2, 2)), 0.1, 100000.0, 1.0, 1.0)
	await physics_frame
	await physics_frame
	await physics_frame
	var sp := _split(PerfProbe.live_snapshot())
	_check("dumbbell: one split tick", sp["count"] == 1, str(sp))
	_check("dumbbell: one piece, one check, no drop", sp["pieces"] == 1 and sp["checks"] == 1 and sp["drops"] == 0, str(sp))
	_check("dumbbell: inclusive split cost above 0", (sp["max_ms"] as float) > 0.0, str(sp["max_ms"]))
	_check("dumbbell: tick_max_ms is at least the split cost", (sp["tick_max_ms"] as float) >= (sp["max_ms"] as float), str(sp))
	var log := sp["log"] as Array
	_check("dumbbell: the log names parts, pieces and the biggest part", log.size() == 1 and (log[0] as Dictionary)["parts"] == 1 and (log[0] as Dictionary)["pieces"] == 1 and (log[0] as Dictionary)["cells_max"] == 200, str(log))
	b.queue_free()
	for n: Node in _holder.get_children():
		n.queue_free()
	await physics_frame


## (3) A wreck that crumbles drops detached parts: drops, never a split tick.
func _test_wreck_drops() -> void:
	var bp := Blueprints.player()
	var ship := Ship.new()
	_holder.add_child(ship)
	ship.setup_ship(bp, 0)
	await physics_frame
	var w := Wreck.from_ship(ship, 100.0, _holder)
	ship.queue_free()
	w.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
	w.freeze = true
	PerfProbe.live_start()
	w.crumble_now()
	var n := 0
	while is_instance_valid(w) and not w.is_queued_for_deletion() and w.grid.count > 0 and n < 800:
		await physics_frame
		n += 1
		if (_split(PerfProbe.live_snapshot())["drops"] as int) >= 1:
			break
	var sp := _split(PerfProbe.live_snapshot())
	_check("wreck: a crumble tick dropped parts (drops %d after %d ticks)" % [sp["drops"], n], (sp["drops"] as int) >= 1, str(sp))
	_check("wreck: no split tick and no piece", sp["count"] == 0 and sp["pieces"] == 0, str(sp))
	_check("wreck: the crumble ticks were checks", (sp["checks"] as int) >= (sp["drops"] as int), str(sp))
