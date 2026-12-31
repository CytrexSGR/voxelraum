extends SceneTree
## Native voxel core vs the GDScript originals: every output array must be bit-identical.
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_native_core.gd [-- --seeds=300]
## Without the library (bin/*.so missing) the equality part is skipped (SKIP, exit 0) and the fallback part runs.
## VOXELRAUM_NATIVE=0 in the environment starts the game code with the native path off; this test switches the
## flag itself and does not care.

var _failed := 0
var _checks := 0
var _seeds := 300
var _rng := RandomNumberGenerator.new()
var _cmp_count := 0
var _chunks_cmp := 0


func _check(name: String, ok: bool, reason := "") -> void:
	_checks += 1
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--seeds="):
			_seeds = int(a.substr(8))
	_run()


func _run() -> void:
	_test_load()
	if NativeCore.available():
		_test_random_grids()
		_test_edge_cases()
		_test_real_workloads()
		_test_dispatch_flag()
		_test_bad_input()
		_test_take()
		_test_find_detached()
		_test_damage_cells()
		await _test_damage_body()
		_test_cast_beams()
		_test_turret_candidates()
		await _test_threads()
		await _test_body_pipeline()
	else:
		print("SKIP native equality: library not loaded (build it with tools/build_native.sh); fallback must still work")
		_test_fallback_only()
	print("failed: ", _failed, " of ", _checks, " checks, ", _cmp_count, " comparisons")
	quit(1 if _failed > 0 else 0)


# --- comparison ----------------------------------------------------------------------------

func _bytes_of(v: Variant) -> PackedByteArray:
	if v is PackedVector3Array:
		return (v as PackedVector3Array).to_byte_array()
	if v is PackedColorArray:
		return (v as PackedColorArray).to_byte_array()
	if v is PackedVector2Array:
		return (v as PackedVector2Array).to_byte_array()
	if v is PackedFloat32Array:
		return (v as PackedFloat32Array).to_byte_array()
	if v is PackedInt32Array:
		return (v as PackedInt32Array).to_byte_array()
	return PackedByteArray()


## "" when both results are the same down to the bit pattern (-0.0 differs from 0.0), else the reason.
func _diff_build(a: Dictionary, b: Dictionary) -> String:
	_cmp_count += 1
	if a.is_empty() or b.is_empty():
		return "" if (a.is_empty() and b.is_empty()) else "one empty (gd %d keys, native %d keys)" % [a.size(), b.size()]
	if a.keys() != b.keys():
		return "keys %s vs %s" % [a.keys(), b.keys()]
	var aa: Array = a["arrays"]
	var ba: Array = b["arrays"]
	if aa.size() != ba.size():
		return "arrays size %d vs %d" % [aa.size(), ba.size()]
	for k in aa.size():
		var x: Variant = aa[k]
		var y: Variant = ba[k]
		if typeof(x) != typeof(y):
			return "slot %d type %d vs %d" % [k, typeof(x), typeof(y)]
		if x != null:
			var xb := _bytes_of(x)
			var yb := _bytes_of(y)
			if xb.size() != yb.size():
				return "slot %d size %d vs %d bytes" % [k, xb.size(), yb.size()]
			if xb != yb:
				return "slot %d bytes differ (first at %d)" % [k, _first_diff(xb, yb)]
	var fa := _bytes_of(a["faces"])
	var fb := _bytes_of(b["faces"])
	if typeof(a["faces"]) != typeof(b["faces"]) or fa != fb:
		return "faces differ (%d vs %d bytes)" % [fa.size(), fb.size()]
	return ""


func _first_diff(a: PackedByteArray, b: PackedByteArray) -> int:
	for i in mini(a.size(), b.size()):
		if a[i] != b[i]:
			return i
	return -1


## Compares one snapshot through all three entry points, native against GDScript.
## Returns the number of failures it printed.
func _compare_snap(label: String, s: MeshSnap, vs: float, off: Vector3, role_layer: PackedInt32Array) -> int:
	var bad := 0
	_chunks_cmp += 1
	var rl := role_layer
	if rl.is_empty():
		rl = FactionKits.get_kit(FactionKits.PLAYER).role_layer()
	for want_faces: bool in [false, true]:
		var gd := VoxelMesher.build_snap_gd(s, vs, off, want_faces, rl)
		var nat := NativeCore.build_snap(s, vs, off, want_faces, rl)
		var d := _diff_build(gd, nat)
		if d != "":
			bad += 1
			_check("%s build_snap faces=%s" % [label, want_faces], false, d)
	var cg := VoxelMesher.collision_faces_snap_gd(s, vs, off)
	var cn := NativeCore.collision_faces_snap(s, vs, off)
	_cmp_count += 1
	if cg.to_byte_array() != cn.to_byte_array():
		bad += 1
		_check("%s collision_faces_snap" % label, false, "gd %d verts, native %d verts, first diff byte %d" % [cg.size(), cn.size(), _first_diff(cg.to_byte_array(), cn.to_byte_array())])
	var bg := VoxelMesher.boxes_snap_gd(s)
	var bn := NativeCore.boxes_snap(s)
	_cmp_count += 1
	if bg != bn:
		bad += 1
		_check("%s boxes_snap" % label, false, "gd %d ints, native %d ints" % [bg.size(), bn.size()])
	return bad


# --- fixtures --------------------------------------------------------------------------------

func _random_grid(seed_value: int) -> VoxelGrid:
	_rng.seed = seed_value
	var sx := _rng.randi_range(1, 24)
	var sy := _rng.randi_range(1, 24)
	var sz := _rng.randi_range(1, 24)
	if seed_value % 7 == 0:
		sx = 16
		sy = 16
		sz = 16
	var g := VoxelGrid.new(sx, sy, sz)
	var densities := [0.0, 0.04, 0.3, 0.6, 0.9, 1.0]
	var dens: float = densities[seed_value % densities.size()]
	# id mode: 0 = any id, 1 = one id only (cube of a single block), 2 = two ids, 3 = cubes only (no props)
	var mode := seed_value % 4
	var only_a := _rng.randi_range(1, Blocks.COUNT - 1)
	var only_b := _rng.randi_range(1, Blocks.COUNT - 1)
	for z in sz:
		for y in sy:
			for x in sx:
				if _rng.randf() >= dens:
					continue
				var id := _rng.randi_range(1, Blocks.COUNT - 1)
				if mode == 1:
					id = only_a
				elif mode == 2:
					id = only_a if _rng.randf() < 0.5 else only_b
				elif mode == 3:
					id = _rng.randi_range(1, Blocks.PANEL - 4)
				var paint := _rng.randi_range(0, 15) if _rng.randf() < 0.5 else 0
				var rot := _rng.randi_range(0, Pieces.MAX_CODE if Pieces.takes(id) else Modules.ORIENT_COUNT - 1)
				g.set_at(x, y, z, id, _rng.randi_range(0, 255), rot, paint)
				var i := g.index(x, y, z)
				var r := _rng.randf()
				if r < 0.4:
					pass  # set_at already gave full hp
				elif r < 0.6:
					g.hp[i] = 0.0
				elif r < 0.9:
					g.hp[i] = _rng.randf() * Blocks.HP[id]
				else:
					g.hp[i] = Blocks.HP[id] * _rng.randf_range(1.0, 3.0)
	# Whole pieces on every third grid: random codes alone almost never put two cells of one piece side by side.
	if seed_value % 3 == 0:
		for k in _rng.randi_range(1, 12):
			var n := 2 if _rng.randf() < 0.6 else 4
			var low := Vector3i(_rng.randi_range(-1, sx - 1), _rng.randi_range(-1, sy - 1), _rng.randi_range(-1, sz - 1))
			_put_piece(g, low, Pieces.BLOCKS[_rng.randi_range(0, Pieces.BLOCKS.size() - 1)], n, 3 if k % 5 == 0 else 0)
	return g


## A large piece of block `id` with its low corner at `low`; what lies outside the grid is left out.
func _put_piece(g: VoxelGrid, low: Vector3i, id: int, n: int, paint := 0) -> void:
	var cells := Pieces.cube(low, n)
	var codes := Pieces.codes(n)
	for k in cells.size():
		var c := cells[k]
		if g.inside(c.x, c.y, c.z):
			g.set_at(c.x, c.y, c.z, id, (c.x * 31 + c.y * 17 + c.z * 5) % 256, codes[k], paint)


func _layers(variant: int) -> PackedInt32Array:
	match variant % 4:
		0:
			return PackedInt32Array()
		1:
			return FactionKits.get_kit(FactionKits.PLAYER).role_layer()
		2:
			return FactionKits.get_kit(FactionKits.PIRATE).role_layer()
	var rl := PackedInt32Array()
	rl.resize(Roles.ROLE_COUNT)
	for r in Roles.ROLE_COUNT:
		rl[r] = _rng.randi_range(0, 53)
	return rl


func _test_random_grids() -> void:
	var vss: Array[float] = [1.0, 0.5, 0.25, 0.3, 1.7, 2.0, 0.1]
	var bad := 0
	for sd in range(1, _seeds + 1):
		var g := _random_grid(sd)
		var rl := _layers(sd)
		var vs: float = vss[sd % vss.size()]
		var off := Vector3(_rng.randf_range(-20, 20), _rng.randf_range(-20, 20), _rng.randf_range(-20, 20))
		if sd % 5 == 0:
			off = -Vector3(g.sx, g.sy, g.sz) * 0.5 * vs
		# whole grid
		bad += _compare_snap("seed %d whole" % sd, MeshSnap.take(g, 0, 0, 0, g.sx, g.sy, g.sz), vs, off, rl)
		# a random sub-region: neighbours outside the region still cull and occlude
		var x0 := _rng.randi_range(0, g.sx - 1)
		var y0 := _rng.randi_range(0, g.sy - 1)
		var z0 := _rng.randi_range(0, g.sz - 1)
		var x1 := _rng.randi_range(x0 + 1, g.sx)
		var y1 := _rng.randi_range(y0 + 1, g.sy)
		var z1 := _rng.randi_range(z0 + 1, g.sz)
		bad += _compare_snap("seed %d region" % sd, MeshSnap.take(g, x0, y0, z0, x1, y1, z1), vs, off, rl)
		# large grid coordinates: float rounding of the vertices and the int64 hash wrap-around
		var snap := MeshSnap.take(g, 0, 0, 0, g.sx, g.sy, g.sz)
		var bases := [Vector3i(16, 32, 48), Vector3i(400, 380, 520), Vector3i(100000, -30, 70001), Vector3i(2147480000, 2000000000, 1900000000)]
		snap.base = bases[sd % bases.size()]
		bad += _compare_snap("seed %d base %s" % [sd, snap.base], snap, vs, off, rl)
		if bad > 12:
			print("too many failures, stopping the random part")
			break
	if bad == 0:
		_check("random grids: %d seeds, %d snapshots, native == GDScript (build_snap x2, collision faces, boxes)" % [_seeds, _chunks_cmp], true)


func _grid_of(sx: int, sy: int, sz: int, fill: Callable) -> VoxelGrid:
	var g := VoxelGrid.new(sx, sy, sz)
	for z in sz:
		for y in sy:
			for x in sx:
				var id: int = fill.call(x, y, z)
				if id != 0:
					g.set_at(x, y, z, id, (x * 31 + y * 17 + z * 5) % 256, 0, (x + y + z) % 16)
	return g


func _test_edge_cases() -> void:
	var bad := 0
	var ones: Array[Vector3] = [Vector3.ZERO, Vector3(0.5, -1.25, 3.0)]
	# empty grid, single cell, full 16^3, 1-thick slabs, checkerboard, isolated props, every block id alone
	var cases := {
		"empty 16": _grid_of(16, 16, 16, func(_x: int, _y: int, _z: int) -> int: return 0),
		"single cell": _grid_of(1, 1, 1, func(_x: int, _y: int, _z: int) -> int: return Blocks.HULL),
		"full 16": _grid_of(16, 16, 16, func(_x: int, _y: int, _z: int) -> int: return Blocks.S_HULL),
		"slab x": _grid_of(1, 16, 16, func(_x: int, _y: int, _z: int) -> int: return Blocks.ARMOR),
		"slab y": _grid_of(16, 1, 16, func(_x: int, _y: int, _z: int) -> int: return Blocks.ROCK),
		"line z": _grid_of(1, 1, 16, func(_x: int, _y: int, _z: int) -> int: return Blocks.GLASS),
		"checker": _grid_of(12, 12, 12, func(x: int, y: int, z: int) -> int: return Blocks.HULL if (x + y + z) % 2 == 0 else 0),
		"rock full (variant tiles)": _grid_of(20, 20, 20, func(_x: int, _y: int, _z: int) -> int: return Blocks.ROCK),
		"props among cubes": _grid_of(10, 10, 10, func(x: int, y: int, z: int) -> int: return Blocks.PIPE if (x * 3 + y + z) % 5 == 0 else Blocks.HULL),
		"props only": _grid_of(8, 8, 8, func(_x: int, _y: int, _z: int) -> int: return Blocks.PANEL),
		"hollow": _grid_of(16, 16, 16, func(x: int, y: int, z: int) -> int: return Blocks.HULL if (x == 0 or y == 0 or z == 0 or x == 15 or y == 15 or z == 15) else 0),
	}
	for id in range(1, Blocks.COUNT):
		var b := id
		cases["id %d alone (%s)" % [id, Blocks.NAME[id]]] = _grid_of(3, 3, 3, func(x: int, y: int, z: int) -> int: return b if (x == 1 and y == 1 and z == 1) else 0)
		cases["id %d full 5^3" % id] = _grid_of(5, 5, 5, func(_x: int, _y: int, _z: int) -> int: return b)
	for name: String in cases:
		var g: VoxelGrid = cases[name]
		for o in ones:
			for layers: PackedInt32Array in [PackedInt32Array(), FactionKits.get_kit(FactionKits.PIRATE).role_layer()]:
				bad += _compare_snap(name, MeshSnap.take(g, 0, 0, 0, g.sx, g.sy, g.sz), 1.0, o, layers as PackedInt32Array)
	# whole pieces of every piece block, seen from all sides, and one shot open
	for b: int in Pieces.BLOCKS:
		for n: int in [2, 4]:
			var pg := VoxelGrid.new(12, 10, 10)
			_put_piece(pg, Vector3i(1, 1, 1), b, n)
			_put_piece(pg, Vector3i(1 + n, 1, 1), b, n)
			_put_piece(pg, Vector3i(1 + 2 * n, 2, 1), b, 2, 4)
			bad += _compare_snap("pieces %s %d" % [Blocks.NAME[b], n], MeshSnap.take(pg, 0, 0, 0, pg.sx, pg.sy, pg.sz), 0.5, ones[1], PackedInt32Array())
			pg.set_index(pg.index(1, n, 1), 0)
			pg.hp[pg.index(2, n, 1)] = Blocks.HP[b] * 0.3
			bad += _compare_snap("pieces shot %s %d" % [Blocks.NAME[b], n], MeshSnap.take(pg, 0, 0, 0, pg.sx, pg.sy, pg.sz), 1.0, ones[0], PackedInt32Array())
	# degenerate regions: zero width in each axis
	var g2 := _grid_of(6, 6, 6, func(_x: int, _y: int, _z: int) -> int: return Blocks.HULL)
	bad += _compare_snap("zero width x", MeshSnap.take(g2, 3, 0, 0, 3, 6, 6), 1.0, Vector3.ZERO, PackedInt32Array())
	bad += _compare_snap("zero height", MeshSnap.take(g2, 0, 2, 0, 6, 2, 6), 1.0, Vector3.ZERO, PackedInt32Array())
	bad += _compare_snap("zero depth", MeshSnap.take(g2, 0, 0, 5, 6, 6, 5), 1.0, Vector3.ZERO, PackedInt32Array())
	# edge chunks of a grid that is not a multiple of 16
	var g3 := _random_grid(777)
	var big := _grid_of(37, 21, 19, func(x: int, y: int, z: int) -> int: return (Blocks.HULL + (x * 7 + y * 3 + z) % 12) if (x + y * 2 + z * 3) % 4 != 0 else 0)
	for cz in 2:
		for cy in 2:
			for cx in 3:
				var x0 := cx * 16
				var y0 := cy * 16
				var z0 := cz * 16
				bad += _compare_snap("edge chunk %d,%d,%d" % [cx, cy, cz], MeshSnap.take(big, x0, y0, z0, mini(x0 + 16, big.sx), mini(y0 + 16, big.sy), mini(z0 + 16, big.sz)), 0.5, Vector3(-9.25, -5.0, -4.5), PackedInt32Array())
	if g3 == null:
		bad += 1
	if bad == 0:
		_check("edge cases: empty, single cell, full, slabs, checker, props, every block id, pieces, zero regions, edge chunks", true)


func _dressed(a: int) -> VoxelGrid:
	var sy := a / 2
	var g := VoxelGrid.new(a, sy + 16, a)
	for z in a:
		for y in sy:
			for x in a:
				var shell := x == 0 or y == 0 or z == 0 or x == a - 1 or y == sy - 1 or z == a - 1
				var wall := (x % 6 == 0 or z % 6 == 0) and not (y % 6 == 3 and x % 2 == 0 and z % 2 == 0)
				if shell or (wall and y % 6 != 0):
					g.set_at(x, y, z, Blocks.S_HULL if (x + y + z) % 11 != 0 else Blocks.STORAGE, 100 + (x * 7 + y * 13 + z * 3) % 50, 0, (x / 4 + z / 4) % 3)
	var kinds: Array[int] = [Blocks.TURRET, Blocks.TURRET, Blocks.REFINERY, Blocks.ASSEMBLER, Blocks.STORAGE, Blocks.SHIPYARD, Blocks.LASER_M, Blocks.THRUSTER_M, Blocks.CARGO_M]
	var roof := sy
	var n := 0
	for id in kinds:
		Modules.stamp(g, Vector3i(4 + 6 * (n % 4), roof, 4 + 6 * (n / 4)), id, 0, n % 4)
		n += 1
	var prop_ids: Array[int] = [Blocks.PIPE, Blocks.GIRDER, Blocks.ANTENNA, Blocks.PANEL, Blocks.LIGHT]
	for k in 40:
		g.set_at(2 + k % 20, roof, 20 + k / 20, prop_ids[k % 5], 128, k % 24, k % 16)
	return g


func _load_clip(file: String) -> VoxelClip:
	var f := FileAccess.open("res://data/blueprints/%s.vxbp" % file, FileAccess.READ)
	if f == null:
		return null
	return VoxelClip.from_dict(JSON.parse_string(f.get_as_text()) as Dictionary)


func _test_real_workloads() -> void:
	var work := {}
	var st := Blueprints.station()
	work["starter_station"] = [st["grid"], st["voxel_size"]]
	var pl := Blueprints.player()
	work["starter_ship"] = [pl["grid"], pl["voxel_size"]]
	var pi := Blueprints.pirate()
	work["pirate_ship"] = [pi["grid"], pi["voxel_size"]]
	var found := 0
	for name: String in ["bastion_ring", "pylon_battery", "frigate", "scout"]:
		var clip := _load_clip(name)
		if clip == null:
			continue
		found += 1
		work["bp_" + name] = [clip.mesh_grid(), 0.5 if (name == "frigate" or name == "scout") else 1.0]
	_check("all four showcase blueprints found", found == 4, "found %d" % found)
	work["dressed_48"] = [_dressed(48), 1.0]
	var total := 0
	var bad := 0
	for name: String in work:
		var g: VoxelGrid = (work[name] as Array)[0]
		var vs: float = (work[name] as Array)[1]
		var off := -Vector3(g.sx, g.sy, g.sz) * 0.5 * vs
		var n := 0
		for kit: int in [FactionKits.PLAYER, FactionKits.PIRATE]:
			var layers := FactionKits.get_kit(kit).role_layer()
			for cz in (g.sz + 15) / 16:
				for cy in (g.sy + 15) / 16:
					for cx in (g.sx + 15) / 16:
						var x0 := cx * 16
						var y0 := cy * 16
						var z0 := cz * 16
						var s := MeshSnap.take(g, x0, y0, z0, mini(x0 + 16, g.sx), mini(y0 + 16, g.sy), mini(z0 + 16, g.sz))
						bad += _compare_snap("%s chunk %d,%d,%d" % [name, cx, cy, cz], s, vs, off, layers)
						n += 1
		total += n
		print("  ", name, ": ", n, " chunk snapshots compared (", g.count, " cells)")
	_check("real stations, ships and blueprints: %d chunk snapshots, native == GDScript" % total, bad == 0, "%d mismatches" % bad)


# --- flag, fallback, bad input -----------------------------------------------------------------

func _test_dispatch_flag() -> void:
	var g := _dressed(32)
	var s := MeshSnap.take(g, 0, 0, 0, 16, 16, 16)
	var layers := FactionKits.get_kit(FactionKits.PLAYER).role_layer()
	var was := NativeCore.enabled()
	NativeCore.count_calls = true
	NativeCore.set_enabled(true)
	NativeCore.calls = 0
	var on_res := VoxelMesher.build_snap(s, 1.0, Vector3.ZERO, true, layers)
	VoxelMesher.collision_faces_snap(s, 1.0, Vector3.ZERO)
	VoxelMesher.boxes_snap(s)
	var job_on := MeshJobs.compute(s, 3, 1, 2, 1.0, Vector3.ZERO, true, true, layers)
	_check("flag on: VoxelMesher and MeshJobs use the native path", NativeCore.calls == 6 and NativeCore.enabled(), "calls=%d" % NativeCore.calls)
	NativeCore.set_enabled(false)
	NativeCore.calls = 0
	var off_res := VoxelMesher.build_snap(s, 1.0, Vector3.ZERO, true, layers)
	VoxelMesher.collision_faces_snap(s, 1.0, Vector3.ZERO)
	VoxelMesher.boxes_snap(s)
	var job_off := MeshJobs.compute(s, 3, 1, 2, 1.0, Vector3.ZERO, true, true, layers)
	_check("flag off: GDScript path, no native call", NativeCore.calls == 0 and not NativeCore.enabled(), "calls=%d" % NativeCore.calls)
	_check("flag off == flag on (build_snap)", _diff_build(on_res, off_res) == "")
	_check("flag off == flag on (MeshJobs.compute res, boxes)", _diff_build(job_on["res"] as Dictionary, job_off["res"] as Dictionary) == "" and (job_on["boxes"] as PackedInt32Array) == (job_off["boxes"] as PackedInt32Array) and (job_on["ci"] as int) == (job_off["ci"] as int) and (job_on["epoch"] as int) == (job_off["epoch"] as int) and (job_on["level"] as int) == (job_off["level"] as int))
	_check("Tuning.native_core follows set_enabled", Tuning.g().native_core == false)
	NativeCore.set_enabled(true)
	_check("Tuning.native_core follows set_enabled (on)", Tuning.g().native_core == true)
	NativeCore.count_calls = false
	NativeCore.set_enabled(was)


func _test_bad_input() -> void:
	var g := _dressed(24)
	var s := MeshSnap.take(g, 0, 0, 0, 16, 16, 16)
	var short := PackedInt32Array([0, 1, 2])
	var r := NativeCore.build_snap(s, 1.0, Vector3.ZERO, false, short)
	_check("role_layer too short: native reports an error instead of reading past the table", r.has("error"), str(r.keys()))
	var broken := MeshSnap.take(g, 0, 0, 0, 16, 16, 16)
	broken.cells = broken.cells.slice(0, 100)
	var r2 := NativeCore.build_snap(broken, 1.0, Vector3.ZERO, false, FactionKits.get_kit(FactionKits.PLAYER).role_layer())
	_check("truncated snapshot: native reports an error, no crash", r2.has("error"), str(r2.keys()))
	_check("truncated snapshot: collision faces and boxes empty, no crash", NativeCore.collision_faces_snap(broken, 1.0, Vector3.ZERO).is_empty() and NativeCore.boxes_snap(broken).is_empty())
	var was := NativeCore.enabled()
	NativeCore.set_enabled(true)
	var layers := FactionKits.get_kit(FactionKits.PLAYER).role_layer()
	var viaw := VoxelMesher.build_snap(s, 1.0, Vector3.ZERO, false, layers)
	_check("wrapper with good input returns arrays", viaw.has("arrays"))
	NativeCore.set_enabled(was)


# --- MeshSnap.take and VoxelGrid.find_detached ------------------------------------------------

func _same_snap(a: MeshSnap, b: MeshSnap) -> String:
	if a.w != b.w or a.h != b.h or a.d != b.d or a.base != b.base or a.px != b.px or a.pxy != b.pxy:
		return "dims"
	if a.cells != b.cells:
		return "cells"
	if a.hp.to_byte_array() != b.hp.to_byte_array():
		return "hp"
	if a.shade != b.shade:
		return "shade"
	if a.paint != b.paint:
		return "paint"
	if a.rot != b.rot:
		return "rot"
	return ""


func _test_take() -> void:
	var bad := 0
	var n := 0
	var first := ""
	var was := NativeCore.enabled()
	NativeCore.set_enabled(true)
	for sd in _seeds:
		var g := _random_grid(sd + 90000)
		# regions as the chunker uses them (padded coordinates, inner cell range), including the edge chunks
		for k in 4:
			var x0 := _rng.randi_range(1, g.sx)
			var y0 := _rng.randi_range(1, g.sy)
			var z0 := _rng.randi_range(1, g.sz)
			var x1 := mini(x0 + _rng.randi_range(1, 16), g.sx + 1)
			var y1 := mini(y0 + _rng.randi_range(1, 16), g.sy + 1)
			var z1 := mini(z0 + _rng.randi_range(1, 16), g.sz + 1)
			if k == 0:
				x0 = 1
				y0 = 1
				z0 = 1
			if k == 1:
				x1 = g.sx + 1
				y1 = g.sy + 1
				z1 = g.sz + 1
			var gd := MeshSnap.take_gd(g, x0, y0, z0, x1, y1, z1)
			var nat := MeshSnap.take(g, x0, y0, z0, x1, y1, z1)
			var why := _same_snap(nat, gd)
			n += 1
			_cmp_count += 1
			if why != "":
				bad += 1
				if first == "":
					first = "seed %d region %s..%s: %s" % [sd, Vector3i(x0, y0, z0), Vector3i(x1, y1, z1), why]
	_check("take: native == GDScript on %d random regions" % n, bad == 0, first)
	# bad input: region outside the arrays is refused by the native side
	var g2 := VoxelGrid.new(8, 8, 8)
	var refused := NativeCore.take(g2, 0, 0, 0, 40, 40, 40)
	_check("take: region outside the grid is refused (empty result)", refused.is_empty())
	NativeCore.set_enabled(was)


func _carve(g: VoxelGrid, per: float) -> PackedInt32Array:
	var idx := PackedInt32Array()
	for z in g.sz:
		for y in g.sy:
			for x in g.sx:
				var i := g.index(x, y, z)
				if g.cells[i] != 0 and _rng.randf() < per:
					idx.append(i)
	for i in idx:
		g.set_index(i, 0)
	return idx


func _same_parts(a: Array[PackedInt32Array], b: Array[PackedInt32Array]) -> bool:
	if a.size() != b.size():
		return false
	for k in a.size():
		if a[k] != b[k]:
			return false
	return true


func _test_find_detached() -> void:
	var bad := 0
	var n := 0
	var nonempty := 0
	var first := ""
	var was := NativeCore.enabled()
	NativeCore.set_enabled(true)
	for sd in _seeds:
		var g := _random_grid(sd + 120000)
		if g.count == 0:
			continue
		# several rounds on the same grid: the label scratch is reused between calls
		for rnd in 4:
			var per: float = [0.02, 0.08, 0.25, 0.5][rnd]
			var removed := _carve(g, per)
			if removed.is_empty():
				continue
			var anchor := -1
			var mode := (sd + rnd) % 3
			if mode == 1:
				for i in range(g.cells.size() - 1, -1, -1):
					if g.cells[i] != 0:
						anchor = i
						break
			elif mode == 2:
				var pick := _rng.randi_range(0, g.cells.size() - 1)
				for d in g.cells.size():
					var i := (pick + d) % g.cells.size()
					if g.cells[i] != 0:
						anchor = i
						break
			var nat := g.find_detached(removed, anchor)
			var gd := g.find_detached_gd(removed, anchor)
			n += 1
			_cmp_count += 1
			if not gd.is_empty():
				nonempty += 1
			if not _same_parts(nat, gd):
				bad += 1
				if first == "":
					first = "seed %d round %d anchor %d: native %d parts, GDScript %d parts" % [sd, rnd, anchor, nat.size(), gd.size()]
	_check("find_detached: native == GDScript on %d random removals (same parts, same order)" % n, bad == 0, first)
	_check("find_detached: the random cases split something often enough to mean it", nonempty > 20, "nonempty=%d" % nonempty)

	# Rare branch: the anchor sits in the small part, the big body is split off instead.
	var g3 := _grid_of(14, 6, 6, func(x: int, y: int, z: int) -> int:
		if x < 3 and y < 3 and z < 3:
			return 1  # small block holding the anchor
		if x == 3 and y == 1 and z == 1:
			return 1  # one-cell bridge
		if x >= 4:
			return 1  # big body
		return 0)
	var bridge := PackedInt32Array([g3.index(3, 1, 1)])
	g3.set_index(bridge[0], 0)
	var anchor3 := g3.index(1, 1, 1)
	var nat3 := g3.find_detached(bridge, anchor3)
	var gd3 := g3.find_detached_gd(bridge, anchor3)
	_check("find_detached: anchor in the small part (rare branch) == GDScript", _same_parts(nat3, gd3) and gd3.size() == 1, "native %d, gd %d" % [nat3.size(), gd3.size()])
	_check("find_detached: rare branch splits off the big body, keeps the anchor part", gd3.size() == 1 and gd3[0].size() == 10 * 6 * 6)
	var g4 := _grid_of(5, 5, 5, func(x: int, y: int, z: int) -> int:
		return 1 if x != 2 else 0)
	_check("find_detached: empty removal list gives no parts", g4.find_detached(PackedInt32Array(), -1).is_empty())
	NativeCore.set_enabled(was)


func _test_fallback_only() -> void:
	_check("no library: NativeCore.enabled() is false", not NativeCore.enabled())
	var g := _dressed(24)
	var s := MeshSnap.take(g, 0, 0, 0, 16, 16, 16)
	var r := VoxelMesher.build_snap(s, 1.0, Vector3.ZERO, true)
	_check("no library: meshing still works", r.has("arrays") and not (r["faces"] as PackedVector3Array).is_empty())
	_check("no library: boxes and collision faces still work", not VoxelMesher.boxes_snap(s).is_empty() and not VoxelMesher.collision_faces_snap(s, 1.0, Vector3.ZERO).is_empty())


# --- threads and the real pipeline -----------------------------------------------------------

var _thread_results: Array[String] = []
var _thread_mutex := Mutex.new()


func _thread_job(snaps: Array, refs: Array, vs: float, off: Vector3, layers: PackedInt32Array, idx: int) -> void:
	var bad := ""
	for round in 6:
		for k in snaps.size():
			var j := (k + idx * 3 + round) % snaps.size()
			var res := MeshJobs.compute(snaps[j] as MeshSnap, j, 1, 2, vs, off, true, true, layers)
			var ref: Dictionary = refs[j]
			var d := _diff_build(res["res"] as Dictionary, ref["res"] as Dictionary)
			if d != "" or (res["boxes"] as PackedInt32Array) != (ref["boxes"] as PackedInt32Array):
				bad = "task %d snapshot %d: %s" % [idx, j, d if d != "" else "boxes"]
	_thread_mutex.lock()
	_thread_results.append(bad)
	_thread_mutex.unlock()


func _test_threads() -> void:
	var g := _dressed(48)
	var vs := 0.5
	var off := Vector3(-3.5, 1.25, 7.0)
	var layers := FactionKits.get_kit(FactionKits.PIRATE).role_layer()
	var snaps: Array = []
	var refs: Array = []
	for cz in 3:
		for cy in 2:
			for cx in 3:
				var s := MeshSnap.take(g, cx * 16, cy * 16, cz * 16, mini(cx * 16 + 16, g.sx), mini(cy * 16 + 16, g.sy), mini(cz * 16 + 16, g.sz))
				snaps.append(s)
				var res := VoxelMesher.build_snap_gd(s, vs, off, false, layers)
				if not res.is_empty():
					res["faces"] = VoxelMesher.collision_faces_snap_gd(s, vs, off)
				refs.append({"res": res, "boxes": VoxelMesher.boxes_snap_gd(s)})
	var was := NativeCore.enabled()
	NativeCore.set_enabled(true)
	var n := 48
	var tasks := PackedInt64Array()
	for idx in n:
		tasks.append(WorkerThreadPool.add_task(_thread_job.bind(snaps, refs, vs, off, layers, idx)))
	for t in tasks:
		WorkerThreadPool.wait_for_task_completion(t)
	var bad := 0
	for r in _thread_results:
		if r != "":
			bad += 1
			print("  ", r)
	_check("%d WorkerThreadPool tasks x %d snapshots x 6 rounds in parallel, native == GDScript" % [n, snaps.size()], _thread_results.size() == n and bad == 0, "%d results, %d bad" % [_thread_results.size(), bad])
	NativeCore.set_enabled(was)
	await process_frame


func _meshes_of(body: VoxelBody) -> Array:
	var out: Array = []
	for c in body.get_children():
		if c is MeshInstance3D and (c as MeshInstance3D).mesh != null:
			var m := (c as MeshInstance3D).mesh
			var arr := m.surface_get_arrays(0)
			var h := PackedByteArray()
			h.append_array(_bytes_of(arr[Mesh.ARRAY_VERTEX]))
			h.append_array(_bytes_of(arr[Mesh.ARRAY_COLOR]))
			h.append_array(_bytes_of(arr[Mesh.ARRAY_CUSTOM0]))
			h.append_array(_bytes_of(arr[Mesh.ARRAY_INDEX]))
			var hc := HashingContext.new()
			hc.start(HashingContext.HASH_SHA256)
			hc.update(h)
			out.append([(c as MeshInstance3D).position, h.size(), hc.finish().hex_encode()])
	return out


# --- the cell loop of sphere damage -------------------------------------------------------------

## A body over `g` without setup: the damage loop reads only the grid and `hp_lost`.
func _bare_body(g: VoxelGrid) -> VoxelBody:
	var b := VoxelBody.new()
	b.grid = g
	return b


func _test_damage_cells() -> void:
	var bad := 0
	var cells := 0
	var killed := 0
	var banded := 0
	var first := ""
	var max_hp := PackedFloat64Array(Blocks.HP)
	for sd in _seeds:
		var g := _random_grid(sd + 240000)
		var b := _bare_body(g)
		var mults := PackedFloat64Array()
		mults.resize(Blocks.COUNT)
		for id in Blocks.COUNT:
			mults[id] = _rng.randf_range(0.0, 2.0)
		for k in 8:
			var size := Vector3(g.sx, g.sy, g.sz)
			var c := Vector3(_rng.randf_range(-3.0, size.x + 3.0), _rng.randf_range(-3.0, size.y + 3.0), _rng.randf_range(-3.0, size.z + 3.0))
			if k == 0:  # on a cell centre with a whole radius: cells exactly on the sphere
				c = Vector3(g.sx >> 1, g.sy >> 1, g.sz >> 1) + Vector3(0.5, 0.5, 0.5)
			var r := 3.0 if k == 0 else _rng.randf_range(0.9, 9.0)
			var amount := _rng.randf_range(0.1, 300.0)
			b.hp_lost = _rng.randf_range(0.0, 1e6)
			var nat := NativeCore.damage_cells(g, c, r, amount, mults, max_hp, b.hp_lost)
			var gd := b._damage_cells_gd(c, r, amount, mults)
			_cmp_count += 1
			if nat.to_byte_array() != gd.to_byte_array():
				bad += 1
				if first == "":
					first = "seed %d hit %d: native %d values, GDScript %d" % [sd, k, nat.size(), gd.size()]
			for i in range(1, gd.size(), 2):
				cells += 1
				killed += 1 if gd[i + 1] <= 0.0 else 0
				banded += 1 if gd[i] < 0.0 else 0
		b.free()
	_check("damage_cells: native == GDScript byte for byte on %d random hits" % (_seeds * 8), bad == 0, first)
	_check("damage_cells: the hits destroy, crack and only scratch", killed > 1000 and banded > 1000 and cells > killed + banded + 1000,
		"%d cells, %d destroyed, %d cracked" % [cells, killed, banded])
	var out_of_table := PackedFloat64Array([1.0])
	_check("damage_cells: a grid with an id beyond the table is refused", NativeCore.damage_cells(
		_grid_of(2, 2, 2, func(_x: int, _y: int, _z: int) -> int: return 3), Vector3.ONE, 2.0, 1.0, out_of_table, max_hp, 0.0).is_empty())


## Everything a hit leaves behind on the body.
func _damage_state(b: VoxelBody) -> Array:
	var g := b.grid
	return [g.cells, g.hp.to_byte_array(), b.hp_lost, g.count, g.m, g.mx, g.my, g.mz, g.mxx, g.myy, g.mzz, b._removed, b._dirty]


func _test_damage_body() -> void:
	var was := NativeCore.enabled()
	var results := {}
	for on: bool in [true, false]:
		NativeCore.set_enabled(on)
		_rng.seed = 4711
		var st := Blueprints.station()
		var body := VoxelBody.new()
		root.add_child(body)
		body.setup(st["grid"] as VoxelGrid, st["voxel_size"] as float, true)
		await process_frame
		body.toughness = 1.3
		var log: Array = []
		var half := Vector3(body.grid.sx, body.grid.sy, body.grid.sz) * 0.5 * body.voxel_size
		for k in 400:
			var at := body.to_global(Vector3(_rng.randf_range(-half.x, half.x), _rng.randf_range(-half.y, half.y), _rng.randf_range(-half.z, half.z)))
			if k % 2 == 0:
				log.append(body.damage_typed(at, _rng.randf_range(0.5, 6.0), _rng.randf_range(1.0, 200.0), Damage.Type.BEAM, null, 0.7))
			else:
				log.append(body.damage_sphere(at, _rng.randf_range(0.5, 6.0), _rng.randf_range(1.0, 200.0), 1.0, 0.4))
		log.append_array(_damage_state(body))
		results[on] = log
		body.queue_free()
	NativeCore.set_enabled(was)
	var a: Array = results[true]
	var b: Array = results[false]
	var lost := 0
	for k in 400:
		lost += (a[k] as PackedByteArray).size()
	_check("400 hits on a station leave the same cells, hp, sums and dirty chunks, native and GDScript (%d destroyed)" % lost,
		a == b and lost > 100, "destroyed %d" % lost)


func _test_cast_beams() -> void:
	var solid_id := Blocks.HULL
	var total := 0
	var hits := 0
	var passed_over := 0
	var bad := 0
	var first := ""
	for round_i in maxi(_seeds / 10, 10):
		_rng.seed = 90000 + round_i
		var cells: Array = []
		var layout := PackedInt32Array()
		var xforms: Array = []
		var vs := PackedFloat32Array()
		var offs := PackedVector3Array()
		var centres := PackedVector3Array()
		var radii := PackedFloat32Array()
		var ids := PackedInt64Array()
		for b in _rng.randi_range(1, 8):
			var g := VoxelGrid.new(_rng.randi_range(1, 12), _rng.randi_range(1, 12), _rng.randi_range(1, 12))
			var keep := _rng.randf_range(0.05, 1.0)
			for z in g.sz:
				for y in g.sy:
					for x in g.sx:
						if _rng.randf() < keep:
							g.set_at(x, y, z, solid_id if _rng.randf() < 0.9 else _rng.randi_range(1, Blocks.COUNT - 1))
			var size: float = [0.5, 1.0, 2.0][_rng.randi() % 3]
			var off := -Vector3(g.sx, g.sy, g.sz) * 0.5 * size + Vector3(_rng.randf(), _rng.randf(), _rng.randf())
			var basis := Basis.from_euler(Vector3(_rng.randf() * TAU, _rng.randf() * TAU, _rng.randf() * TAU))
			if round_i % 4 == 0:
				basis = Basis.IDENTITY  # beams along the axes and faces exactly on whole numbers
			var xf := Transform3D(basis, Vector3(_rng.randf_range(-30, 30), _rng.randf_range(-30, 30), _rng.randf_range(-30, 30)).round())
			var half := Vector3(g.sx, g.sy, g.sz) * 0.5 * size
			cells.append(g.cells)
			layout.append_array(PackedInt32Array([g.px, g.pxy, g.sx, g.sy, g.sz, _rng.randi() % 2]))   # last: stops a beam from inside
			xforms.append(xf)
			vs.append(size)
			offs.append(off)
			centres.append(xf * (off + half))
			radii.append(half.length())
			ids.append(1000 + b)
		var from := PackedVector3Array()
		var to := PackedVector3Array()
		var radius := PackedFloat32Array()
		var ex := PackedInt64Array()
		var ex_end := PackedInt32Array()
		for i in 200:
			var f := Vector3(_rng.randf_range(-50, 50), _rng.randf_range(-50, 50), _rng.randf_range(-50, 50))
			var aim := centres[_rng.randi() % centres.size()] + Vector3(_rng.randf_range(-6, 6), _rng.randf_range(-6, 6), _rng.randf_range(-6, 6))
			var e := f + (aim - f) * _rng.randf_range(0.5, 2.0)
			if i % 7 == 0:  # along one axis
				e = f
				e[_rng.randi() % 3] += _rng.randf_range(-100, 100)
			if i % 11 == 0:
				f = f.round()
				e = e.round()
			if i % 5 == 0:  # starting inside a body
				f = centres[_rng.randi() % centres.size()] + Vector3(_rng.randf_range(-3, 3), _rng.randf_range(-3, 3), _rng.randf_range(-3, 3))
			from.append(f)
			to.append(e)
			radius.append([0.0, 0.3, 1.0, 1.3, 2.2][_rng.randi() % 5] as float)
			if i % 3 == 0:
				ex.append(1000 + _rng.randi() % ids.size())
			ex_end.append(ex.size())
		var gd := BeamCast.cast_gd(cells, layout, xforms, vs, offs, centres, radii, ids, from, to, radius, ex, ex_end)
		var nat := NativeCore.cast_beams(cells, layout, xforms, vs, offs, centres, radii, ids, from, to, radius, ex, ex_end)
		total += from.size()
		_cmp_count += 1
		for i in from.size():
			if gd[i * BeamCast.STRIDE] >= 0.0:
				hits += 1
			else:
				passed_over += 1
		if gd.to_byte_array() != nat.to_byte_array():
			bad += 1
			if first == "":
				first = "round %d: gd %d values, native %d, first diff byte %d" % [round_i, gd.size(), nat.size(), _first_diff(gd.to_byte_array(), nat.to_byte_array())]
	_check("cast_beams: native == GDScript byte for byte on %d rays (%d hits)" % [total, hits], bad == 0, "%d rounds differ, %s" % [bad, first])
	_check("cast_beams: the rays do hit and miss", hits > total / 10 and passed_over > total / 10, "%d hits, %d misses" % [hits, passed_over])
	_check("cast_beams: inconsistent input is refused", NativeCore.cast_beams([], PackedInt32Array([1]), [], PackedFloat32Array(),
			PackedVector3Array(), PackedVector3Array(), PackedFloat32Array(), PackedInt64Array(), PackedVector3Array(),
			PackedVector3Array(), PackedFloat32Array(), PackedInt64Array(), PackedInt32Array()).is_empty())


func _test_body_pipeline() -> void:
	# The real VoxelBody path: setup meshes every chunk synchronously (MeshJobs.compute), then one cell is
	# destroyed and the async job path rebuilds the touched chunks. Same grid, native on and off.
	var results := {}
	for on: bool in [true, false]:
		NativeCore.set_enabled(on)
		var st := Blueprints.station()
		var body := VoxelBody.new()
		root.add_child(body)
		body.setup(st["grid"] as VoxelGrid, st["voxel_size"] as float, true)
		await process_frame
		var first := _meshes_of(body)
		var before_hp := body.grid.count
		# knock a hole into the grid and let the async path rebuild
		body.damage_sphere(body.global_position, 3.0, 400.0, 1.0, 1.0)
		for i in 40:
			await physics_frame
		body.flush_meshing()   # on a busy machine 40 ticks are not enough for the last job
		var second := _meshes_of(body)
		results[on] = [first, second, before_hp, body.grid.count]
		body.queue_free()
		await process_frame
	NativeCore.set_enabled(true)
	var a: Array = results[true]
	var b: Array = results[false]
	_check("VoxelBody setup: chunk meshes native == GDScript (%d meshes)" % (a[0] as Array).size(), (a[0] as Array).size() > 0 and (a[0] as Array) == (b[0] as Array), "mesh sets differ")
	_check("VoxelBody after damage (async jobs): native == GDScript, cells lost %d" % ((a[2] as int) - (a[3] as int)), (a[3] as int) == (b[3] as int) and (a[1] as Array) == (b[1] as Array) and (a[3] as int) < (a[2] as int), "native count %s gd %s" % [a[3], b[3]])


func _test_load() -> void:
	_check("NativeCore.available() is a bool and matches the class", NativeCore.available() == ClassDB.class_exists(&"VoxelCore"))
	if NativeCore.available():
		_check("native api version matches", (ClassDB.class_call_static(&"VoxelCore", &"api_version") as int) == NativeCore.API_VERSION)
		_check("native tables configured", ClassDB.class_call_static(&"VoxelCore", &"is_configured") as bool)


## Turret candidates: the native choice gives the list of the GDScript twin on random fleets, every weapon kind, with
## equal scores, ships at the reach and the range, and attackers.
func _test_turret_candidates() -> void:
	var bad := 0
	var listed := 0
	for round_i in _seeds * 4:
		_rng.seed = 120000 + round_i
		var n := _rng.randi_range(0, 60)
		var pos := PackedVector3Array()
		var flags := PackedByteArray()
		var length := PackedFloat64Array()
		var hostile := PackedInt32Array()
		var attacked := PackedInt32Array()
		var from := Vector3(_rng.randf_range(-20, 20), _rng.randf_range(-20, 20), _rng.randf_range(-20, 20))
		var centre := from + Vector3(_rng.randf_range(-9, 9), 0, _rng.randf_range(-9, 9))
		var rng_m: float = [100.0, 450.5, 900.0][_rng.randi() % 3]
		for i in n:
			# Every fourth ship repeats the one before it (equal scores), every fifth sits on the range.
			var p := from + Vector3(_rng.randf_range(-1200, 1200), _rng.randf_range(-100, 100), _rng.randf_range(-1200, 1200)) * _rng.randf()
			if i % 4 == 1:
				p = pos[i - 1]
			elif i % 5 == 0:
				p = from + Vector3(rng_m, 0, 0)
			pos.append(p)
			flags.append(_rng.randi() % 8)
			length.append(length[i - 1] if i % 4 == 1 else float(_rng.randi_range(1, 200)) * 0.5)
			if _rng.randf() < 0.8:
				hostile.append(i)
			if _rng.randf() < 0.15:
				attacked.append(i)
		for family in 5:
			for defend: bool in [false, true]:
				var reach := rng_m + _rng.randf_range(-50, 80)
				var want := TurretSystem.candidates_gd(pos, flags, length, hostile, attacked, centre, reach, from, rng_m, family, defend)
				var got: Variant = NativeCore.turret_candidates(pos, flags, length, hostile, attacked, centre, reach, from, rng_m, family, defend)
				_cmp_count += 1
				listed += want.size()
				if not (got is PackedInt32Array) or (got as PackedInt32Array) != want:
					bad += 1
	_check("turret candidates: native and GDScript list the same ships in the same order (%d listed)" % listed, bad == 0 and listed > 1000, "bad %d" % bad)
