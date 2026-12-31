extends SceneTree
## S15 step 3: VoxelCore.extract (native) equals VoxelGrid.extract_gd bit for bit: the new grid (arrays, strides, count,
## mass sums), the parent after the extraction (arrays, count, mass sums), min/max. Random cell sets (compact blobs, scattered
## cells, a single cell, the whole grid, input order shuffled) on random grids; invalid input falls back to the GDScript.
## Run: tools/slot_godot.sh --headless --path . --script tests/test_extract_native.gd

var _failed := 0
var _checks := 0


func _check(name: String, ok: Variant, reason := "") -> void:
	_checks += 1
	if not (ok as bool):
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _grid(rng: RandomNumberGenerator, sx: int, sy: int, sz: int) -> VoxelGrid:
	var g := VoxelGrid.new(sx, sy, sz)
	for z in sz:
		for y in sy:
			for x in sx:
				if rng.randf() < 0.7:
					g.set_at(x, y, z, 1 + rng.randi() % (Blocks.COUNT - 1), rng.randi() % 256, rng.randi() % 24, rng.randi() % 16)
	return g


func _pick(rng: RandomNumberGenerator, g: VoxelGrid, mode: int) -> PackedInt32Array:
	var occ := PackedInt32Array()
	for i in g.cells.size():
		if g.cells[i] != 0:
			occ.append(i)
	var out := PackedInt32Array()
	if mode == 0:
		out.append(occ[rng.randi() % occ.size()])
	elif mode == 1:
		out = occ.duplicate()
	elif mode == 2:
		for i in occ:
			if rng.randf() < 0.3:
				out.append(i)
	else:
		var c := g.coords(occ[rng.randi() % occ.size()])
		for i in occ:
			if (g.coords(i) - c).length() < 3.5:
				out.append(i)
	if mode != 3:
		for k in range(out.size() - 1, 0, -1):
			var j := rng.randi() % (k + 1)
			var t := out[k]
			out[k] = out[j]
			out[j] = t
	return out


func _same(tag: String, a: VoxelGrid, b: VoxelGrid) -> void:
	_check(tag + " strides", a.sx == b.sx and a.sy == b.sy and a.sz == b.sz and a.px == b.px and a.py == b.py and a.pz == b.pz and a.pxy == b.pxy and a.nb == b.nb, "strides differ")
	_check(tag + " arrays", a.cells == b.cells and a.hp == b.hp and a.shade == b.shade and a.rot == b.rot and a.paint == b.paint, "arrays differ")
	_check(tag + " count", a.count == b.count, "%d vs %d" % [a.count, b.count])
	var sa := [a.m, a.mx, a.my, a.mz, a.mxx, a.myy, a.mzz]
	var sb := [b.m, b.mx, b.my, b.mz, b.mxx, b.myy, b.mzz]
	for k in 7:
		_check(tag + " sum %d" % k, var_to_bytes(sa[k]) == var_to_bytes(sb[k]), str(sa[k]) + " vs " + str(sb[k]))


func _run() -> void:
	await process_frame
	_check("native core available", NativeCore.enabled(), "no native core: this test needs the library")
	var rng := RandomNumberGenerator.new()
	rng.seed = 20261214
	var shapes := [Vector3i(6, 5, 4), Vector3i(13, 9, 11), Vector3i(24, 16, 20), Vector3i(3, 3, 3)]
	var cases := 0
	for sh: Vector3i in shapes:
		for mode in 4:
			for rep in 3:
				var g := _grid(rng, sh.x, sh.y, sh.z)
				var idx := _pick(rng, g, mode)
				var ref := g.copy()
				var nat := g.copy()
				var before := NativeCore.calls
				NativeCore.count_calls = true
				var rn := nat.extract(idx)
				NativeCore.count_calls = false
				var native_used := NativeCore.calls - before
				var rr := ref.extract_gd(idx)
				var tag := "%s mode %d rep %d" % [sh, mode, rep]
				_check(tag + " native used", native_used == 1, "native calls %d" % native_used)
				_check(tag + " min max", rn["min"] == rr["min"] and rn["max"] == rr["max"], "bounds differ")
				_same(tag + " piece", rn["grid"] as VoxelGrid, rr["grid"] as VoxelGrid)
				_same(tag + " parent", nat, ref)
				cases += 1
	# invalid input: native refuses, VoxelGrid.extract falls back to the GDScript (no native result)
	var g2 := _grid(rng, 5, 5, 5)
	_check("empty list refused", NativeCore.extract(g2, PackedInt32Array()) == null, "native accepted an empty list")
	_check("index out of range refused", NativeCore.extract(g2, PackedInt32Array([g2.cells.size()])) == null, "native accepted an index past the array")
	_check("negative index refused", NativeCore.extract(g2, PackedInt32Array([-1])) == null, "native accepted a negative index")
	print("cases: ", cases, ", checks: ", _checks)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)
