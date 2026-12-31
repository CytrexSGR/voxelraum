extends SceneTree
## Landmark stations and the sky per system. Run: godot --audio-driver Dummy --headless --path . --script tests/test_landmark.gd

const BUILDERS: PackedStringArray = ["shipwrights", "cranefolk", "salvagers", "lumen"]
const FarLod := preload("res://src/look/far_lod.gd")
const Calib := preload("res://tests/timing_calib.gd")
## Station ids, kinds and positions of campaign 1 as they were before landmarks (saves may be docked there).
const BEFORE := {
	1: [["s1_0", 0, Vector3(-1385.25, -107.25, -1866.59)], ["s1_1", 1, Vector3(-415.32, 58.33, 658.74)], ["s1_2", 2, Vector3(-508.82, 152.36, -2240.63)], ["s1_3", 2, Vector3(-2318.8, 79.7, -1533.07)], ["s1_4", 4, Vector3(10.39, -228.41, 1620.07)]],
	3: [["s3_0", 0, Vector3(1350.97, -67.45, -269.16)], ["s3_1", 1, Vector3(-2245.6, -177.3, 1784.44)], ["s3_2", 2, Vector3(1630.44, -166.73, -2143.11)], ["s3_3", 4, Vector3(115.05, -32.78, -1552.99)], ["s3_4", 4, Vector3(144.89, 38.45, 1708.49)]],
	23: [["s23_0", 2, Vector3(-2426.63, 143.81, -950.31)], ["s23_1", 1, Vector3(2621.67, -94.97, -713.51)], ["s23_2", 0, Vector3(-1369.46, -214.73, -2145.82)]],
	124: [["s124_0", 2, Vector3(-183.8, 229.07, -2802.84)], ["s124_1", 1, Vector3(-1606.66, -199.33, -2298.97)], ["s124_2", 0, Vector3(810.82, 25.62, -1094.08)], ["s124_3", 4, Vector3(2328.46, -237.38, 1410.98)]],
}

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
	_check("landmarks are on by default", Tuning.g().landmark_stations)
	VoxelBody.async_meshing = false
	StationComposer.warm_up()
	_test_compose()
	_test_layout()
	await _test_station()
	await _test_main_thread()
	_test_sky()
	_check("a landmark is a bigger map symbol", SystemMap.station_icon_size({"landmark": true}) >= 1.5 * SystemMap.station_icon_size({}))
	print("landmark: %d failed" % _failed)
	quit(1 if _failed > 0 else 0)


## Number of 6-connected pieces of solid cells.
func _pieces(g: VoxelGrid) -> int:
	var seen := PackedByteArray()
	seen.resize(g.cells.size())
	var n := 0
	var stack := PackedInt32Array()
	for i in g.cells.size():
		if g.cells[i] == 0 or seen[i] != 0:
			continue
		n += 1
		seen[i] = 1
		stack.append(i)
		while not stack.is_empty():
			var c := stack[stack.size() - 1]
			stack.resize(stack.size() - 1)
			for d in g.nb:
				var j := c + d
				if g.cells[j] != 0 and seen[j] == 0:
					seen[j] = 1
					stack.append(j)
	return n


func _test_compose() -> void:
	var shapes := {}
	for f in BUILDERS:
		for kind: int in [NpcStation.Kind.TRADE_POST, NpcStation.Kind.OUTPOST]:
			var t0 := Time.get_ticks_usec()
			var a := StationComposer.compose(kind, f, 77, StationComposer.LANDMARK)
			var ms := float(Time.get_ticks_usec() - t0) / 1000.0
			var tag := "%s kind %d" % [f, kind]
			print("MEASURE compose ", tag, " cells ", a.count, " size ", Vector3i(a.sx, a.sy, a.sz), " turrets ",
					Modules.anchors(a, Blocks.TURRET).size(), " %.0f ms" % ms)
			_check("cells " + tag, a.count >= 40000 and a.count <= 85000, str(a.count))
			var m := Vector3(a.sx - 4, a.sy - 4, a.sz - 4) * LandmarkComposer.VOXEL
			var longest := m[m.max_axis_index()]
			_check("length " + tag, longest >= 300.0 and longest <= 450.0, str(m))
			_check("a volume, not a line " + tag, m[m.min_axis_index()] >= 150.0, str(m))
			_check("one CORE " + tag, a.count_of(Blocks.CORE) == 1, str(a.count_of(Blocks.CORE)))
			_check("connected " + tag, _pieces(a) == 1, str(_pieces(a)))
			_check("lamps " + tag, a.count_of(Blocks.LIGHT) >= 60, str(a.count_of(Blocks.LIGHT)))
			# every cell drawn from a part model is a mount that moves and is written on its own: a few, not thousands
			var mounts := 0
			for id in Blocks.COUNT:
				if PartModels.get_model(id) != null:
					mounts += Modules.anchors(a, id).size()
			_check("few modelled parts " + tag, mounts <= 80, str(mounts))
			if kind == NpcStation.Kind.TRADE_POST:
				var b := StationComposer.compose(kind, f, 77, StationComposer.LANDMARK)
				_check("same bytes " + tag, a.cells == b.cells and a.rot == b.rot and a.paint == b.paint)
				var other := StationComposer.compose(kind, f, 78, StationComposer.LANDMARK)
				_check("seed changes it " + tag, other.cells != a.cells)
				shapes[f] = Vector2(a.sx, a.sy)
	var seen := {}
	for f: String in shapes:
		seen[Vector2i((shapes[f] as Vector2) / 6.0)] = true
	_check("factions differ in cross section", seen.size() >= 3, str(shapes))


func _test_layout() -> void:
	var gal := GameState.new_game(1).galaxy
	for sid: int in BEFORE:
		var d := SystemContent.describe(gal.get_system(sid), gal)
		var want: Array = BEFORE[sid]
		if d.stations.size() > want.size() and Salvage.is_hulk(d.stations[-1]):
			d.stations.pop_back()   # an old hulk stands behind the others and moves none of them
		var same := d.stations.size() == want.size()
		for k in mini(d.stations.size(), want.size()):
			var w: Array = want[k]
			same = same and d.stations[k]["id"] == w[0] and d.stations[k]["kind"] == w[1] \
					and (d.stations[k]["pos"] as Vector3).distance_to(w[2] as Vector3) < 0.1
		_check("ids and positions kept, system %d" % sid, same, str(d.stations))
	var bad_station := PackedStringArray()
	var bad_rock := PackedStringArray()
	var wrong := PackedStringArray()
	var n := 0
	for s in gal.systems:
		var d := SystemContent.describe(s, gal)
		var marks: Array[Dictionary] = []
		for e in d.stations:
			if e.get("landmark", false) as bool:
				marks.append(e)
		var wants := 1 if s.type == SystemInfo.Type.TRADE_HUB or s.type == SystemInfo.Type.FACTION_CORE else 0
		if marks.size() != wants:
			wrong.append("%d: %d" % [s.id, marks.size()])
		for m in marks:
			n += 1
			var axis := Basis(Vector3.UP, m["yaw"] as float).z * SystemContent.LANDMARK_HALF
			var p := m["pos"] as Vector3
			var clear := func(q: Vector3) -> float:
				return q.distance_to(Geometry3D.get_closest_point_to_segment(q, p - axis, p + axis))
			for e in d.stations:
				if e != m and (clear.call(e["pos"]) as float) < SystemContent.LANDMARK_WIDTH + 50.0:
					bad_station.append("%d %s %.0f" % [s.id, e["id"], clear.call(e["pos"])])
			for r in d.rocks:
				if (clear.call(r["pos"]) as float) < 70.0 + float(r["radius"] as int):
					bad_rock.append("%d %.0f" % [s.id, clear.call(r["pos"])])
			_check_once("arrival clear", (clear.call(d.arrival) as float) > SystemContent.LANDMARK_WIDTH + 100.0, str(s.id))
	_check("one landmark per hub and core", wrong.is_empty() and n > 10, str(n) + " " + str(wrong))
	_check("other stations keep clear of the landmark", bad_station.is_empty(), str(bad_station))
	_check("rocks keep clear of the landmark", bad_rock.is_empty(), str(bad_rock))


var _once := {}


func _check_once(name: String, ok: bool, reason: String) -> void:
	if not ok and not _once.has(name):
		_once[name] = true
		_check(name, false, reason)


func _test_station() -> void:
	var holder := Node3D.new()
	root.add_child(holder)
	VoxelBody.debris_parent = holder
	var gal := GameState.new_game(1).galaxy
	var e: Dictionary = {}
	for x in SystemContent.describe(gal.get_system(124), gal).stations:
		if x.get("landmark", false):
			e = x
	_check("core station is the landmark", (e.get("kind", -1) as int) == NpcStation.Kind.OUTPOST, str(e))
	if e.is_empty():
		return
	var g := StationComposer.compose(e["kind"] as int, e["faction"] as String, e["seed"] as int, NpcStation.compose_size(e))
	var st := NpcStation.new()
	holder.add_child(st)
	var t0 := Time.get_ticks_usec()
	st.setup_npc(e, g)
	print("MEASURE setup (all chunks at once, headless) %.0f ms" % (float(Time.get_ticks_usec() - t0) / 1000.0))
	_check("cells of 2 m", st.voxel_size == LandmarkComposer.VOXEL, str(st.voxel_size))
	var half := 0.5 * Vector3(g.sx, g.sy, g.sz).length() * st.voxel_size
	_check("dock range reaches past the hull", st.dock_range() >= half + Tuning.g().dock_range - 0.1, "%.0f %.0f" % [st.dock_range(), half])
	_check_reserve(st, e)
	_test_hull_near(st)
	_test_docking(st, holder)
	await process_frame   # the dressing
	var lights := st.get_node_or_null("Beacons") as StationBeacons
	_check("beacons on the station", lights != null and lights.count() >= 30, str(lights.count() if lights != null else -1))
	var post := {"id": "p", "kind": 0, "faction": "shipwrights", "pos": Vector3(3000, 0, 0), "yaw": 0.0, "seed": 5, "size": 0}
	_check("a normal post keeps its size", NpcStation.compose_size(post) == 0)
	var small := NpcStation.new()
	holder.add_child(small)
	small.setup_npc(post, StationComposer.compose(0, "shipwrights", 5, 0))
	_check("a normal post keeps its dock range", small.dock_range() < 130.0, str(small.dock_range()))
	_report_cost("landmark", st)
	_report_cost("trade post", small)
	holder.queue_free()
	await process_frame


## Entering costs the main thread little more than at a normal outpost: the grid comes from the worker, the chunks over
## the next frames, and the dressing one frame after the hull.
func _test_main_thread() -> void:
	var holder := Node3D.new()
	root.add_child(holder)
	VoxelBody.debris_parent = holder
	VoxelBody.async_meshing = true
	var cost := [INF, INF]   # least of three: normal outpost, landmark
	for turn in 3:
		for big in 2:
			var e := {"id": "t", "kind": NpcStation.Kind.OUTPOST, "faction": "salvagers", "pos": Vector3.ZERO, "yaw": 0.0, "seed": 77, "size": 1}
			if big == 1:
				e["landmark"] = true
			var g := StationComposer.compose(NpcStation.Kind.OUTPOST, "salvagers", 77, NpcStation.compose_size(e))
			NpcStation.apply_floor(e, g)   # the worker does this after composing
			var st := NpcStation.new()
			holder.add_child(st)
			var t0 := Time.get_ticks_usec()
			st.setup_npc(e, g)
			cost[big] = minf(cost[big] as float, float(Time.get_ticks_usec() - t0) / 1000.0)
			if big == 1:
				_check_once("dressing waits a frame", st.get_node_or_null("Beacons") == null, "beacons there at once")
				for i in 3:
					await process_frame
				_check_once("dressing follows", st.get_node_or_null("Beacons") != null and st.get_node_or_null("PropRenderer") != null, "not attached")
			st.queue_free()
			await process_frame
	VoxelBody.async_meshing = false
	print("MEASURE main thread setup_npc: outpost %.0f ms, landmark %.0f ms" % [cost[0], cost[1]])
	_check("entering costs little more than a normal outpost", (cost[1] as float) - (cost[0] as float) <= Calib.limit(50.0), str(cost))
	holder.queue_free()
	await process_frame


## The hull stays inside the room `SystemContent` keeps free around a landmark.
func _check_reserve(st: NpcStation, e: Dictionary) -> void:
	var axis := Basis(Vector3.UP, e["yaw"] as float).z * SystemContent.LANDMARK_HALF
	var p := e["pos"] as Vector3
	var worst := 0.0
	for i in st.grid.cells.size():
		if st.grid.cells[i] != 0:
			var q := st.cell_world(i)
			worst = maxf(worst, q.distance_to(Geometry3D.get_closest_point_to_segment(q, p - axis, p + axis)))
	print("MEASURE farthest cell from the reserved axis %.0f m" % worst)
	_check("the hull stays in its reserved room", worst <= SystemContent.LANDMARK_WIDTH, "%.0f" % worst)


## The plain loop `Main.hull_near` was, for comparison.
static func _plain_near(body: VoxelBody, pos: Vector3, radius: float) -> bool:
	var g := body.grid
	var c := body.world_to_cell(pos)
	var n := ceili(radius / body.voxel_size)
	var r2 := (radius / body.voxel_size) * (radius / body.voxel_size)
	for z in range(maxi(c.z - n, 0), mini(c.z + n, g.sz - 1) + 1):
		for y in range(maxi(c.y - n, 0), mini(c.y + n, g.sy - 1) + 1):
			for x in range(maxi(c.x - n, 0), mini(c.x + n, g.sx - 1) + 1):
				if g.get_at(x, y, z) != 0 and Vector3(x - c.x, y - c.y, z - c.z).length_squared() <= r2:
					return true
	return false


func _test_hull_near(st: NpcStation) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 9
	var half := 0.6 * Vector3(st.grid.sx, st.grid.sy, st.grid.sz) * st.voxel_size
	var wrong := PackedStringArray()
	var near := 0
	var total := 0
	var plain_us := 0
	var fast_us := 0
	for k in 126:
		var radius := rng.randf_range(2.0, 24.0) if k < 120 else 126.0
		var at := st.com_world() + st.global_basis * Vector3(rng.randf_range(-half.x, half.x),
				rng.randf_range(-half.y, half.y), rng.randf_range(-half.z, half.z))
		if k >= 123:
			# out where only the far edge of the reach still touches
			at = st.com_world() + (at - st.com_world()).normalized() * rng.randf_range(250.0, 330.0)
		var t0 := Time.get_ticks_usec()
		var want := _plain_near(st, at, radius)
		var t1 := Time.get_ticks_usec()
		var got := Main.hull_near(st, at, radius)
		var t2 := Time.get_ticks_usec()
		plain_us += t1 - t0
		fast_us += t2 - t1
		total += 1
		near += 1 if want else 0
		if want != got:
			wrong.append("%s r %.1f want %s" % [at, radius, want])
	print("MEASURE hull_near %d calls: plain loop %.1f ms, now %.1f ms" % [total, plain_us / 1000.0, fast_us / 1000.0])
	_check("hull_near answers as the plain loop", wrong.is_empty() and near > 15 and near < total - 15,
			"%d near of %d %s" % [near, total, wrong])


## A Capital inside and against the station: the docking spot is outside, the way on out is free, and it is cheap.
func _test_docking(st: NpcStation, holder: Node3D) -> void:
	var f := st.faction_id
	var ship := Fleet.spawn(holder, Fleet.blueprint("capital", f, 1), 0, f, Transform3D.IDENTITY)
	ship.freeze = true
	var need := ship.built_m * 0.5 + Main.DOCK_CLEARANCE
	var com := st.com_world()
	var worst := 0.0
	var worst_dir := 0.0
	var bad := PackedStringArray()
	var starts: Array[Vector3] = [Vector3.ZERO, Vector3(0, 0, 90), Vector3(0, -20, 40), Vector3(150, 0, 0),
			Vector3(0, 0, -200), Vector3(0, 110, 0)]
	for from in starts:
		var p := com + st.global_basis * from
		ship.global_position += p - ship.centre_world()
		var t0 := Time.get_ticks_usec()
		var spot := Main.dock_spot(st, ship)
		worst = maxf(worst, float(Time.get_ticks_usec() - t0) / 1000.0)
		if spot.distance_to(com) > st.dock_range(ship) or Main.hull_near(st, spot, need) and spot != p:
			bad.append("%s -> %s" % [from, spot - com])
		var out := (spot - com).normalized()
		if spot != p:
			for d in range(0, 600, 20):
				if _plain_near(st, spot + out * float(d), need if d == 0 else 8.0):
					bad.append("%s: no way out at %d" % [from, d])
					break
		t0 = Time.get_ticks_usec()
		var dir := from.normalized() if from != Vector3.ZERO else Vector3.BACK
		var dist := GoDockExec._standoff(ship, st, st.global_basis * dir)
		worst_dir = maxf(worst_dir, float(Time.get_ticks_usec() - t0) / 1000.0)
		if Main.hull_near(st, com + st.global_basis * dir * dist, need):
			bad.append("standoff %s %.0f inside" % [dir, dist])
	print("MEASURE settle capital worst %.2f ms, go_dock standoff worst %.2f ms" % [worst, worst_dir])
	_check("docking spot outside with a free way out", bad.is_empty(), str(bad))
	_check("settling a capital is cheap", worst <= Calib.limit(10.0) and worst_dir <= Calib.limit(10.0),
			"%.1f %.1f ms" % [worst, worst_dir])
	ship.queue_free()


## Surfaces and triangles of the near chunks and of the far mesh.
func _report_cost(tag: String, st: NpcStation) -> void:
	var surfaces := 0
	var tris := 0
	for mi in st.chunk_meshes():
		if mi.mesh == null:
			continue
		for i in mi.mesh.get_surface_count():
			surfaces += 1
			tris += (mi.mesh as ArrayMesh).surface_get_array_index_len(i) / 3
	var g := st.grid
	var out: Array[Dictionary] = []
	FarLod.build(out, g.cells, g.hp, g.shade, g.paint, Vector3i(g.sx, g.sy, g.sz), st.voxel_size, st.origin_offset,
			FactionKits.get_kit(st.faction).role_layer())
	var far_tris := 0
	if not out[0].is_empty():
		var arrays := out[0]["arrays"] as Array
		far_tris = (arrays[Mesh.ARRAY_INDEX] as PackedInt32Array).size() / 3
	print("MEASURE cost ", tag, " cells ", g.count, " near surfaces ", surfaces, " near triangles ", tris,
			" far surfaces 1 far triangles ", far_tris)


func _test_sky() -> void:
	var gal := GameState.new_game(1).galaxy
	var seen := {}
	var by_faction := {}
	for s in gal.systems:
		if s.type == SystemInfo.Type.HOME:
			_check("home keeps its own sky", SystemSky.of(s).is_empty())
			continue
		var a := SystemSky.of(s)
		_check_once("sky same on return", a.hash() == SystemSky.of(s).hash(), str(s.id))
		seen[a.hash()] = true
		var lum := (a["nebula_a"] as Color).get_luminance() * (a["nebula"] as float)
		_check_once("space stays dark", lum < 0.4 and (a["panorama_gain"] as float) <= 3.5, "%d %.2f" % [s.id, lum])
		if s.founder != "" and s.founder != "pirates":
			(by_faction.get_or_add(s.founder, []) as Array).append((a["nebula_a"] as Color).h)
	_check("every system its own sky", seen.size() == gal.systems.size() - 1, str(seen.size()))
	for f: String in by_faction:
		var hues: Array = by_faction[f]
		var worst := 0.0
		for h: float in hues:
			var d := absf(h - (hues[0] as float))
			worst = maxf(worst, minf(d, 1.0 - d))
		_check("faction tint shared " + f, worst < 0.12, "%.2f" % worst)
