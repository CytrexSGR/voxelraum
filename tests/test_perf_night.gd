extends SceneTree
const TimingCalib := preload("res://tests/timing_calib.gd")
## Night perf package N3: shield bounds on build edits and the segment test of the bubbles, native against the
## GDScript twins, plus the timings the decisions.md table quotes.
## Run: tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_perf_night.gd
## Options: --big (a 3.4M cell grid for the rescan timing; default 1.0M).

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
	await process_frame
	await _run()


func _run() -> void:
	VoxelBody.async_meshing = false
	InputSetup.install()
	_holder = Node3D.new()
	root.add_child(_holder)
	_holder.add_child(Combat.new())
	if NativeCore.available():
		_test_bounds_equal()
		_test_first_hit_equal()
	else:
		print("SKIP native equality: library not loaded")
	_test_hostile_state()
	_test_rescan_time(OS.get_cmdline_user_args().has("--big"))
	_test_first_hit_time()
	_holder.queue_free()
	VoxelBody.async_meshing = true
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _bounds_twin(g: VoxelGrid) -> bool:
	var a := ShieldSystem._grid_bounds_gd(g)
	var r: Variant = NativeCore.grid_bounds(g)
	if r == null:
		return false
	return a == ShieldSystem._bounds_aabb(r as PackedInt32Array)


func _test_bounds_equal() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	var ok := true
	var empty := VoxelGrid.new(9, 5, 7)
	ok = ok and _bounds_twin(empty)
	_check("bounds: empty grid is an empty box on both paths", ok and ShieldSystem._grid_bounds_gd(empty).size.x == 0.0)
	var g1 := VoxelGrid.new(9, 5, 7)
	g1.set_at(8, 4, 6, Blocks.HULL)
	var g0 := VoxelGrid.new(9, 5, 7)
	g0.set_at(0, 0, 0, Blocks.HULL)
	_check("bounds: single corner cells", _bounds_twin(g1) and _bounds_twin(g0))
	var all_ok := true
	for k in 40:
		var g := VoxelGrid.new(rng.randi_range(1, 30), rng.randi_range(1, 20), rng.randi_range(1, 25))
		for j in rng.randi_range(0, 60):
			g.set_at(rng.randi_range(0, g.sx - 1), rng.randi_range(0, g.sy - 1), rng.randi_range(0, g.sz - 1), Blocks.HULL)
		all_ok = all_ok and _bounds_twin(g)
	_check("bounds: 40 random grids, native equals GDScript", all_ok)


func _test_first_hit_equal() -> void:
	var bodies: Array[Ship] = []
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	for i in 12:
		var g := VoxelGrid.new(14, 6, 8)
		Modules.stamp(g, Vector3i(3, 1, 3), Blocks.SHIELD_M, 0)
		for z in 8:
			for y in 6:
				for x in 14:
					if g.get_at(x, y, z) == 0:
						g.set_at(x, y, z, Blocks.HULL)
		var b := Ship.new()
		_holder.add_child(b)
		b.setup_ship({"grid": g, "voxel_size": 1.0, "cockpit": Vector3(7, 3, 4)}, i % 3)
		b.global_position = Vector3(rng.randf_range(-60, 60), rng.randf_range(-30, 30), rng.randf_range(-60, 60))
		b.rotation = Vector3(rng.randf_range(0, TAU), rng.randf_range(0, TAU), rng.randf_range(0, TAU))
		Combat.dress(b)
		b.freeze = true
		bodies.append(b)
	var diffs := 0
	var hits := 0
	var worst := 0.0
	for k in 3000:
		var f := Vector3(rng.randf_range(-90, 90), rng.randf_range(-50, 50), rng.randf_range(-90, 90))
		var to := f + Vector3(rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1)).normalized() * rng.randf_range(2.0, 120.0)
		if k % 2 == 0:   # half of the segments cross a random bubble
			var tb := bodies[rng.randi() % bodies.size()]
			f = tb.global_position + Vector3(rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1)).normalized() * 30.0
			to = tb.global_position + Vector3(rng.randf_range(-6, 6), rng.randf_range(-4, 4), rng.randf_range(-6, 6))
		var team := rng.randi_range(-1, 2)
		ShieldSystem.refresh_all()
		NativeCore.set_enabled(true)
		var a := ShieldSystem.first_hit(f, to, team)
		ShieldSystem.refresh_all()
		NativeCore.set_enabled(false)
		var b := ShieldSystem.first_hit(f, to, team)
		NativeCore.set_enabled(true)
		if a.is_empty() != b.is_empty():
			diffs += 1
		elif not a.is_empty():
			hits += 1
			if a["shield"] != b["shield"]:
				diffs += 1
			worst = maxf(worst, absf((a["t"] as float) - (b["t"] as float)))
	_check("first_hit: native equals GDScript on 3000 random segments (%d hits, worst dt %.9f)" % [hits, worst], diffs == 0 and worst < 1e-6 and hits > 150, "diffs %d hits %d worst %f" % [diffs, hits, worst])
	for b in bodies:
		b.free()


## `MissilePool.hostile_state` (the point-defence refresh) against `hostile`: same set, same positions and velocities.
func _test_hostile_state() -> void:
	var pool := MissilePool.new()
	var def := Weapons.get_def("missile_s")
	var rng := RandomNumberGenerator.new()
	rng.seed = 3
	var launched := 0
	for k in 40:
		var team := k % 3
		var id := pool.launch(def, Vector3(rng.randf_range(-500, 500), rng.randf_range(-500, 500), rng.randf_range(-500, 500)), Vector3(rng.randf_range(-1, 1), rng.randf_range(-1, 1), 1.0), Vector3(1, 2, 3), team, null, null, 1.0)
		if id >= 0:
			launched += 1
	var bad := 0
	var seen := 0
	for team in 3:
		for range_m: float in [200.0, 600.0, 5000.0]:
			var origin := Vector3(10, -20, 30)
			var want := pool.hostile(team, origin, range_m)
			var st := pool.hostile_state(team, origin, range_m)
			var ids := st[0] as PackedInt32Array
			var ps := st[1] as PackedVector3Array
			var vs := st[2] as PackedVector3Array
			if ids.size() != want.size() or ps.size() != ids.size() or vs.size() != ids.size():
				bad += 1
				continue
			var set := {}
			for id in want:
				set[id] = true
			for j in ids.size():
				if not set.has(ids[j]) or ps[j] != pool.pos(ids[j]) or vs[j] != pool.vel(ids[j]):
					bad += 1
			seen += ids.size()
	_check("hostile_state: set, positions and velocities equal hostile() on the real pool (%d launched, %d listed)" % [launched, seen], bad == 0 and launched > 20 and seen > 20, "bad %d launched %d seen %d" % [bad, launched, seen])


func _fill_body(sx: int, sy: int, sz: int) -> VoxelBody:
	var g := VoxelGrid.new(sx, sy, sz)
	var cells: Array[Vector3i] = []
	for z in range(4, sz - 4):
		for y in range(4, sy - 4):
			for x in range(4, sx - 4):
				if x == 4 or y == 4 or z == 4 or x == sx - 5 or y == sy - 5 or z == sz - 5:
					g.set_at(x, y, z, Blocks.HULL)
	Modules.stamp(g, Vector3i(8, 6, 8), Blocks.SHIELD_M, 0)
	var b := VoxelBody.new()
	b.setup(g, 0.5, false)
	_holder.add_child(b)
	Combat.dress(b)
	return b


func _test_rescan_time(big: bool) -> void:
	var dims := Vector3i(150, 80, 220) if big else Vector3i(100, 60, 160)
	var b := _fill_body(dims.x, dims.y, dims.z)
	var cells_total := dims.x * dims.y * dims.z
	var sh := b.shield
	var rows := []
	for native: bool in [false, true]:
		if native and not NativeCore.available():
			continue
		NativeCore.set_enabled(native)
		var ts: Array[float] = []
		for i in 7:
			var t0 := Time.get_ticks_usec()
			sh.rescan()
			ts.append(float(Time.get_ticks_usec() - t0) / 1000.0)
		ts.sort()
		rows.append(ts[ts.size() / 2])
		print("PERF shield rescan (%d cells, native %s): median %.3f ms, max %.3f ms" % [cells_total, str(native), ts[ts.size() / 2], ts[ts.size() - 1]])
	NativeCore.set_enabled(true)
	# A real build edit: one block placed at the hull, with the shield attached.
	var ts2: Array[float] = []
	for native: bool in [false, true]:
		NativeCore.set_enabled(native)
		var t0 := Time.get_ticks_usec()
		b.place_cells([Vector3i(20 + int(native), 10, 10)] as Array[Vector3i], PackedByteArray([Blocks.HULL]), PackedByteArray(), PackedByteArray())
		ts2.append(float(Time.get_ticks_usec() - t0) / 1000.0)
	NativeCore.set_enabled(true)
	print("PERF place_cells one block incl. shield rescan: GDScript %.3f ms, native %.3f ms" % [ts2[0], ts2[1]])
	if NativeCore.available():
		_check("rescan: native bounds under 5 ms on %d cells" % cells_total, (rows[1] as float) < TimingCalib.limit(5.0), "%f ms" % rows[1])
	b.free()


func _test_first_hit_time() -> void:
	var bodies: Array[VoxelBody] = []
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	for i in 20:
		var g := VoxelGrid.new(14, 6, 8)
		Modules.stamp(g, Vector3i(3, 1, 3), Blocks.SHIELD_M, 0)
		for z in 8:
			for y in 6:
				for x in 14:
					if g.get_at(x, y, z) == 0:
						g.set_at(x, y, z, Blocks.HULL)
		var b := VoxelBody.new()
		b.setup(g, 1.0, false)
		_holder.add_child(b)
		b.global_position = Vector3(float(i % 5) * 45.0, float(i / 5) * 30.0, 2000.0)
		Combat.dress(b)
		bodies.append(b)
	var froms := PackedVector3Array()
	var tos := PackedVector3Array()
	for k in 300:
		var f := Vector3(rng.randf_range(-40.0, 240.0), rng.randf_range(-40.0, 130.0), 2000.0 + rng.randf_range(-60.0, 60.0))
		var dir := Vector3(rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1)).normalized()
		if k % 2 == 0:
			var tb := bodies[rng.randi() % bodies.size()]
			f = tb.global_position + Vector3(rng.randf_range(-12, 12), rng.randf_range(-8, 8), rng.randf_range(-12, 12)).normalized() * 13.0
			dir = (tb.global_position - f).normalized()
		froms.append(f)
		tos.append(f + dir * 11.0)
	for native: bool in [false, true]:
		if native and not NativeCore.available():
			continue
		NativeCore.set_enabled(native)
		var times: Array[float] = []
		var hits := 0
		for rep in 30:
			ShieldSystem.refresh_all()
			var t0 := Time.get_ticks_usec()
			for k in 300:
				if not ShieldSystem.first_hit(froms[k], tos[k], 1).is_empty():
					hits += 1
			times.append(float(Time.get_ticks_usec() - t0) / 1000.0)
		times.sort()
		print("PERF shield segments (20 bodies x 300, native %s): p50 %.3f ms, p95 %.3f ms, hits %d" % [str(native), times[15], times[28], hits / 30])
	NativeCore.set_enabled(true)
	for b in bodies:
		b.free()
