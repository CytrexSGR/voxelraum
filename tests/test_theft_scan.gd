extends SceneTree
## The theft search: the native scan finds exactly what the GDScript one finds, in the same order, and the candidates
## stay farthest first with ties by index. A raid asks on a whole station, so it may not walk it in GDScript.
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_theft_scan.gd

var _failed := 0
var _checks := 0


func _check(name: String, ok: bool, reason := "") -> void:
	_checks += 1
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run()


func _station(seed_value: int) -> VoxelBody:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var g := VoxelGrid.new(rng.randi_range(9, 30), rng.randi_range(5, 18), rng.randi_range(9, 30))
	var ids := [Blocks.HULL, Blocks.HULL, Blocks.HULL, Blocks.ARMOR, Blocks.LIGHT]
	ids.append_array(Modules._FILLERS)
	ids.append_array([Blocks.REFINERY, Blocks.STORAGE])   # few turrets: their cover would guard everything
	for z in g.sz:
		for y in g.sy:
			for x in g.sx:
				if rng.randf() < 0.55:
					g.set_at(x, y, z, ids[rng.randi_range(0, ids.size() - 1)] as int)
	for k in 3:
		g.set_at(rng.randi() % g.sx, rng.randi() % g.sy, rng.randi() % g.sz, Blocks.ANCHOR)
		g.set_at(rng.randi() % g.sx, rng.randi() % g.sy, rng.randi() % g.sz, Blocks.TURRET)
	g.set_at(g.sx / 2, g.sy / 2, g.sz / 2, Blocks.CORE)
	var b := VoxelBody.new()
	b.grid = g
	return b


func _run() -> void:
	_check("the native library is loaded", NativeCore.available())
	var same := ""
	var order := ""
	var found := 0
	var kept := 0
	for seed_value in 40:
		var b := _station(seed_value)
		var g := b.grid
		var rng := RandomNumberGenerator.new()
		rng.seed = 1000 + seed_value
		var full := Vector3i(g.sx - 1, g.sy - 1, g.sz - 1)
		var windows := [[Vector3i.ZERO, full], [Vector3i(-7, -7, -7), full + Vector3i(9, 9, 9)],
			[Vector3i(rng.randi() % g.sx, rng.randi() % g.sy, rng.randi() % g.sz), full],
			[Vector3i(2, 2, 2), Vector3i(rng.randi() % g.sx, rng.randi() % g.sy, rng.randi() % g.sz)]]
		for w: Array in windows:
			var gd := Theft.scan_gd(b, w[0] as Vector3i, w[1] as Vector3i)
			NativeCore.count_calls = true
			NativeCore.calls = 0
			var nat := Theft.scan(b, w[0] as Vector3i, w[1] as Vector3i)
			var used := NativeCore.calls > 0
			NativeCore.count_calls = false
			if (NativeCore.enabled() and not used) or gd["free"] != nat["free"] or gd["protected"] != nat["protected"]:
				same = "seed %d window %s: native %s, gd %d/%d, native %d/%d" % [seed_value, w, used,
					(gd["free"] as Array).size(), gd["protected"], (nat["free"] as Array).size(), nat["protected"]]
			found += (gd["free"] as Array).size()
			kept += gd["protected"] as int
		# candidates: farthest from the core first, ties by index
		var from := Theft.core_cell(b)
		var want: Array = (Theft.scan_gd(b, Vector3i.ZERO, full)["free"] as Array[Vector3i]).duplicate()
		want.sort_custom(func(p: Vector3i, q: Vector3i) -> bool:
			var dp := (p - from).length_squared()
			var dq := (q - from).length_squared()
			return dp > dq if dp != dq else g.index(p.x, p.y, p.z) < g.index(q.x, q.y, q.z))
		if Theft.candidates(b, 25) != want.slice(0, 25):
			order = "seed %d: %s, want %s" % [seed_value, Theft.candidates(b, 5), want.slice(0, 5)]
		b.free()
	_check("there is something to find and something protected", found > 1000 and kept > 100, "%d free, %d protected" % [found, kept])
	_check("native scan equals the GDScript scan, windows included", same == "", same)
	_check("candidates: farthest first, ties by index", order == "", order)
	print("failed: ", _failed, " of ", _checks, " checks")
	quit(1 if _failed > 0 else 0)
