extends SceneTree
const TimingCalib := preload("res://tests/timing_calib.gd")
## Voxel core checks. Run: godot --headless --path . --script tests/test_voxel.gd

var _failed := 0


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _bar(n: int, id: int = Blocks.HULL) -> VoxelGrid:
	var g := VoxelGrid.new(n, 1, 1)
	for x in n:
		g.set_at(x, 0, 0, id)
	return g


func _cube(n: int) -> VoxelGrid:
	var g := VoxelGrid.new(n, n, n)
	for z in n:
		for y in n:
			for x in n:
				g.set_at(x, y, z, Blocks.ROCK)
	return g


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run()


func _run() -> void:
	_test_grid_logic()
	_test_mesher()
	_test_boxes()
	_test_mass()
	await _test_body()
	await _test_trimesh()
	await _test_async_meshing()
	await _test_editing()
	await _test_ship_editing()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _test_grid_logic() -> void:
	# Bar cut in the middle: one detached part of the right size.
	var g := _bar(10)
	var removed := PackedInt32Array()
	for x: int in [4, 5]:
		var i := g.index(x, 0, 0)
		g.set_index(i, 0)
		removed.append(i)
	var parts := g.find_detached(removed, -1)
	_check("bar cut gives one detached part", parts.size() == 1, "parts=%d" % parts.size())
	_check("detached part has 4 cells", parts.size() == 1 and parts[0].size() == 4, "")

	# Surface voxel of a solid cube: nothing detaches.
	var c := _cube(5)
	var ri := c.index(2, 2, 4)
	c.set_index(ri, 0)
	var p2 := c.find_detached(PackedInt32Array([ri]), -1)
	_check("cube surface voxel detaches nothing", p2.is_empty(), "parts=%d" % p2.size())

	# Anchor in the smaller half keeps that half.
	var h := _bar(10)
	var rem := PackedInt32Array()
	for x: int in [6, 7]:
		var j := h.index(x, 0, 0)
		h.set_index(j, 0)
		rem.append(j)
	var anchor := h.index(9, 0, 0)  # anchor in the 2-cell right half, left half is 6 cells
	var p3 := h.find_detached(rem, anchor)
	var total := 0
	for p in p3:
		total += p.size()
	_check("anchor in smaller half keeps it", p3.size() == 1 and total == 6, "parts=%d total=%d" % [p3.size(), total])
	var in_part := false
	for p in p3:
		if p.has(anchor):
			in_part = true
	_check("anchor cell not in detached part", not in_part, "")


func _test_mesher() -> void:
	var g := VoxelGrid.new(1, 1, 1)
	g.set_at(0, 0, 0, Blocks.HULL)
	var r := VoxelMesher.build(g, 0, 0, 0, 1, 1, 1, 1.0, Vector3.ZERO, true)
	var quads: int = (r["arrays"][Mesh.ARRAY_VERTEX] as PackedVector3Array).size() / 4
	_check("single voxel has 6 quads", quads == 6, "quads=%d" % quads)

	var b := _bar(2)
	var rb := VoxelMesher.build(b, 0, 0, 0, 2, 1, 1, 1.0, Vector3.ZERO, true)
	var qb: int = (rb["arrays"][Mesh.ARRAY_VERTEX] as PackedVector3Array).size() / 4
	_check("2x1x1 bar has 10 quads", qb == 10, "quads=%d" % qb)

	_check("empty region gives {}", VoxelMesher.build(VoxelGrid.new(2, 2, 2), 0, 0, 0, 2, 2, 2, 1.0, Vector3.ZERO, false).is_empty())

	# Winding: Godot front faces are clockwise, so the right-handed normal points inwards.
	var v: PackedVector3Array = r["arrays"][Mesh.ARRAY_VERTEX]
	var nrm: PackedVector3Array = r["arrays"][Mesh.ARRAY_NORMAL]
	var idx: PackedInt32Array = r["arrays"][Mesh.ARRAY_INDEX]
	var wind_ok := true
	for t in range(0, idx.size(), 3):
		var a := v[idx[t]]
		var cr := (v[idx[t + 1]] - a).cross(v[idx[t + 2]] - a)
		if cr.dot(nrm[idx[t]]) >= 0.0:
			wind_ok = false
	_check("triangles wind clockwise seen from outside", wind_ok)
	var f: PackedVector3Array = r["faces"]
	_check("faces soup has 12 triangles", f.size() == 36, "size=%d" % f.size())

	# AO: a voxel on a floor has darker vertices on its bottom-side corners than its top face (brightness is COLOR.a, COLOR.rgb is the paint colour).
	var ao := VoxelGrid.new(3, 2, 1)
	for x in 3:
		ao.set_at(x, 0, 0, Blocks.HULL)
	ao.set_at(1, 1, 0, Blocks.HULL)
	var ra := VoxelMesher.build(ao, 0, 0, 0, 3, 2, 1, 1.0, Vector3.ZERO, false)
	var cols: PackedColorArray = ra["arrays"][Mesh.ARRAY_COLOR]
	var lo := 10.0
	var hi := 0.0
	for c in cols:
		lo = minf(lo, c.a)
		hi = maxf(hi, c.a)
	_check("AO darkens some vertices", lo < hi * 0.95, "lo=%f hi=%f" % [lo, hi])

	# Timing: one full 16^3 chunk of noisy solid.
	var ng := VoxelGrid.new(16, 16, 16)
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	for z in 16:
		for y in 16:
			for x in 16:
				if rng.randf() < 0.6:
					ng.set_at(x, y, z, Blocks.ROCK, rng.randi_range(100, 156))
	VoxelMesher.build(ng, 0, 0, 0, 16, 16, 16, 1.0, Vector3.ZERO, false)  # warm up
	var best := 1e9
	for k in 5:
		var t0 := Time.get_ticks_usec()
		VoxelMesher.build(ng, 0, 0, 0, 16, 16, 16, 1.0, Vector3.ZERO, false)
		best = minf(best, float(Time.get_ticks_usec() - t0) / 1000.0)
	print("mesh 16^3 noisy (60 percent fill): %.2f ms" % best)
	_check("mesh time under 15 ms", best < TimingCalib.limit(15.0), "%.2f ms" % best)
	var sg := _cube(16)
	var t1 := Time.get_ticks_usec()
	VoxelMesher.build(sg, 0, 0, 0, 16, 16, 16, 1.0, Vector3.ZERO, true)
	print("mesh 16^3 solid cube with faces: %.2f ms" % (float(Time.get_ticks_usec() - t1) / 1000.0))


func _test_boxes() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	var g := VoxelGrid.new(12, 9, 10)
	for z in 10:
		for y in 9:
			for x in 12:
				if rng.randf() < 0.7:
					g.set_at(x, y, z, Blocks.HULL)
	var bx := VoxelMesher.boxes(g, 0, 0, 0, 12, 9, 10)
	var vol := 0
	var mark := PackedByteArray()
	mark.resize(12 * 9 * 10)
	var overlap := false
	var on_air := false
	for b in range(0, bx.size(), 6):
		vol += bx[b + 3] * bx[b + 4] * bx[b + 5]
		for z in range(bx[b + 2], bx[b + 2] + bx[b + 5]):
			for y in range(bx[b + 1], bx[b + 1] + bx[b + 4]):
				for x in range(bx[b], bx[b] + bx[b + 3]):
					var li := x + 12 * (y + 9 * z)
					if mark[li] != 0:
						overlap = true
					mark[li] = 1
					if g.get_at(x, y, z) == 0:
						on_air = true
	_check("boxes volume equals cell count", vol == g.count, "vol=%d count=%d" % [vol, g.count])
	_check("boxes do not overlap or cover air", not overlap and not on_air)
	var solid := VoxelMesher.boxes(_cube(8), 0, 0, 0, 8, 8, 8)
	_check("solid cube is one box", solid.size() == 6, "boxes=%d" % (solid.size() / 6))
	var sub := VoxelMesher.boxes(_cube(8), 2, 2, 2, 5, 6, 4)
	_check("sub-region boxes", sub.size() == 6 and sub[3] == 3 and sub[4] == 4 and sub[5] == 2, str(sub))


func _test_mass() -> void:
	var g := VoxelGrid.new(4, 2, 2)
	for z in 2:
		for y in 2:
			for x in 4:
				g.set_at(x, y, z, Blocks.HULL)  # 2.0 t/m^3
	var body := VoxelBody.new()
	body.setup(g, 0.5, false)
	_check("mass of known box", is_equal_approx(body.mass, 16.0 * 2.0 * 0.125), "mass=%f" % body.mass)
	var want_com := body.origin_offset + Vector3(2, 1, 1) * 0.5
	_check("centre of mass of known box", body.center_of_mass.distance_to(want_com) < 1e-4, "com=%s want=%s" % [body.center_of_mass, want_com])
	_check("origin_offset centres the grid", body.origin_offset.is_equal_approx(-Vector3(4, 2, 2) * 0.25), str(body.origin_offset))
	# Solid box inertia: m/12 * (b^2 + c^2), box 2 x 1 x 1 m, 4 t.
	var m := body.mass
	_check("inertia of known box", absf(body.inertia.x - m / 12.0 * (1.0 + 1.0)) < 1e-3 and absf(body.inertia.y - m / 12.0 * (4.0 + 1.0)) < 1e-3, str(body.inertia))
	body.free()


func _test_body() -> void:
	await process_frame
	var holder := Node3D.new()
	root.add_child(holder)
	VoxelBody.debris_parent = holder
	var fx_calls := [0]
	VoxelBody.fx_hook = func(_p: Vector3, _id: int, _b: VoxelBody) -> void: fx_calls[0] += 1
	var pieces := []
	VoxelBody.piece_hook = func(p: VoxelBody) -> void: pieces.append(p)

	var body := VoxelBody.new()
	body.setup(_bar(10), 1.0, false)
	holder.add_child(body)
	body.global_position = Vector3(3, 0, 0)
	_check("bar body has box shapes", body.get_shape_owners().size() == 1, "owners=%d" % body.get_shape_owners().size())
	_check("bar body has one chunk mesh", body.chunk_meshes().size() == 1)
	var mid := body.cell_world(body.grid.index(4, 0, 0)) + Vector3(0.5, 0, 0)
	var destroyed := body.damage_sphere(mid, 0.1, 100.0, 1.0, 1.0)
	_check("damage_sphere destroys 2 cells", destroyed.size() == 2, "destroyed=%d" % destroyed.size())
	_check("fx_hook called per destroyed cell", (fx_calls[0] as int) == 2, "calls=%d" % fx_calls[0])
	for k in 4:
		await physics_frame
	var bodies: Array[VoxelBody] = []
	for ch in holder.get_children():
		if ch is VoxelBody:
			bodies.append(ch)
	var sum := 0
	for b in bodies:
		sum += b.grid.count
	_check("cut bar ends as two bodies", bodies.size() == 2, "bodies=%d" % bodies.size())
	_check("cell counts add up", sum == 8, "sum=%d" % sum)
	_check("piece_hook called once", pieces.size() == 1, "n=%d" % pieces.size())
	if pieces.size() == 1:
		var pc: VoxelBody = pieces[0]
		_check("piece is debris with position of parent", pc.is_debris and pc.global_position.distance_to(body.global_position) < 0.5, str(pc.global_position))
		_check("piece moves away", pc.linear_velocity.length() > 0.5, str(pc.linear_velocity))
		_check("piece has collider and mesh", pc.get_shape_owners().size() == 1 and pc.chunk_meshes().size() == 1)
	_check("body stopped ticking when idle", not body.is_physics_processing())

	# Damage shading marks mesh dirty without removing cells.
	var shaded := VoxelBody.new()
	shaded.setup(_cube(4), 1.0, false)
	holder.add_child(shaded)
	var pre := (shaded.chunk_meshes()[0].mesh as ArrayMesh).surface_get_arrays(0)[Mesh.ARRAY_COLOR] as PackedColorArray
	var kill := shaded.damage_sphere(shaded.to_global(Vector3(0, 0, 0)), 3.0, 8.0, 1.0, 1.0)
	_check("light damage destroys nothing", kill.size() == 0, "destroyed=%d" % kill.size())
	await physics_frame
	shaded.flush_meshing()
	var post := (shaded.chunk_meshes()[0].mesh as ArrayMesh).surface_get_arrays(0)[Mesh.ARRAY_COLOR] as PackedColorArray
	_check("damage darkens the mesh", post[0].a < pre[0].a, "pre=%f post=%f" % [pre[0].a, post[0].a])

	# Whole body destroyed frees itself.
	var tiny := VoxelBody.new()
	tiny.setup(_bar(2), 1.0, false)
	holder.add_child(tiny)
	tiny.damage_sphere(tiny.global_position, 3.0, 500.0, 1.0, 1.0)
	for k in 3:
		await physics_frame
	_check("empty body frees itself", not is_instance_valid(tiny) or tiny.is_queued_for_deletion())

	VoxelBody.fx_hook = Callable()
	VoxelBody.piece_hook = Callable()
	holder.queue_free()
	await process_frame


func _test_trimesh() -> void:
	await process_frame
	var holder := Node3D.new()
	root.add_child(holder)
	VoxelBody.debris_parent = holder
	var big := VoxelBody.new()
	big.setup(_cube(20), 1.0, true)  # 20^3 = 2 x 2 x 2 chunks
	holder.add_child(big)
	_check("trimesh body is frozen static", big.freeze and big.freeze_mode == RigidBody3D.FREEZE_MODE_STATIC)
	_check("trimesh: one collider per chunk", big.get_shape_owners().size() == 8, "owners=%d" % big.get_shape_owners().size())
	_check("trimesh: 8 chunk meshes", big.chunk_meshes().size() == 8)
	await physics_frame
	# Cut off a corner block (3x3x3 floating cell group would need a gap): carve a shell around it.
	var before := big.grid.count
	var hole := big.to_global(big.origin_offset + Vector3(10, 10, 10))
	big.damage_sphere(hole, 2.0, 1000.0, 1.0, 1.0)
	for k in 3:
		await physics_frame
	_check("trimesh body lost cells", big.grid.count < before, "count=%d" % big.grid.count)
	_check("trimesh colliders rebuilt", big.get_shape_owners().size() >= 8)
	holder.queue_free()
	await process_frame


func _vertex_count(b: VoxelBody) -> int:
	var n := 0
	for mi in b.chunk_meshes():
		if mi.mesh != null:
			var arr: Array = (mi.mesh as ArrayMesh).surface_get_arrays(0)
			n += (arr[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
	return n


## Sum of the triangle areas and of the signed triangle normals (cross products) of a triangle soup.
func _soup_area(f: PackedVector3Array) -> Vector4:
	var area := 0.0
	var sum := Vector3.ZERO
	for t in range(0, f.size(), 3):
		var cr := (f[t + 1] - f[t]).cross(f[t + 2] - f[t])
		area += cr.length() * 0.5
		sum += cr * 0.5
	return Vector4(area, sum.x, sum.y, sum.z)


func _test_collision_faces() -> void:
	# Merged collision rectangles cover exactly the surface of the per-face soup, same orientation.
	var g := VoxelGrid.new(20, 18, 20)
	var rng := RandomNumberGenerator.new()
	rng.seed = 77
	for z in 20:
		for y in 18:
			for x in 20:
				if (x == 0 or y == 0 or z == 0 or x == 19 or y == 17 or z == 19) or ((x % 6 == 0 or z % 6 == 0) and y % 6 != 0) or rng.randf() < 0.08:
					g.set_at(x, y, z, Blocks.HULL if rng.randf() < 0.8 else Blocks.ARMOR)
	var snap := MeshSnap.take(g, 3, 2, 1, 19, 16, 18)
	var off := Vector3(1.5, -2.0, 0.25)
	var plain: PackedVector3Array = VoxelMesher.build_snap(snap, 0.5, off, true)["faces"]
	var merged := VoxelMesher.collision_faces_snap(snap, 0.5, off)
	var pa := _soup_area(plain)
	var ma := _soup_area(merged)
	_check("merged collision faces: same area and orientation", absf(pa.x - ma.x) < 0.001 and Vector3(pa.y - ma.y, pa.z - ma.z, pa.w - ma.w).length() < 0.001, "plain=%s merged=%s" % [str(pa), str(ma)])
	_check("merged collision faces: fewer triangles", merged.size() < plain.size() / 2, "plain=%d merged=%d" % [plain.size() / 3, merged.size() / 3])
	var flat := VoxelGrid.new(12, 3, 12)
	for z in 12:
		for x in 12:
			flat.set_at(x, 1, z, Blocks.HULL)
	var fm := VoxelMesher.collision_faces_snap(MeshSnap.take(flat, 0, 0, 0, 12, 3, 12), 1.0, Vector3.ZERO)
	_check("flat 12x12 plate merges to 6 rectangles", fm.size() == 6 * 6, "tris=%d" % [fm.size() / 3])


func _test_async_meshing() -> void:
	# GDScript packed arrays are shared by reference, so the snapshot must be a real copy.
	var g := _cube(6)
	var snap := MeshSnap.take(g, 0, 0, 0, 6, 6, 6)
	var ref := VoxelMesher.build_snap(snap, 1.0, Vector3.ZERO, true)
	g.set_at(3, 3, 3, Blocks.AIR)
	g.hp[g.index(2, 2, 2)] = 1.0
	var again := VoxelMesher.build_snap(snap, 1.0, Vector3.ZERO, true)
	_check("snapshot is independent of later grid writes", (ref["faces"] as PackedVector3Array).size() == (again["faces"] as PackedVector3Array).size() and snap.cells[snap.px * 4 + snap.pxy * 4 + 4] != 0)
	# Region snapshot with offset matches the grid-based call.
	var c := _cube(20)
	var direct := VoxelMesher.build(c, 16, 0, 0, 20, 16, 16, 1.0, Vector3.ZERO, true)
	var via := VoxelMesher.build_snap(MeshSnap.take(c, 16, 0, 0, 20, 16, 16), 1.0, Vector3.ZERO, true)
	var da: Array = direct["arrays"]
	var va: Array = via["arrays"]
	_check("offset snapshot mesh identical", (direct["faces"] as PackedVector3Array) == (via["faces"] as PackedVector3Array) and (da[Mesh.ARRAY_COLOR] as PackedColorArray) == (va[Mesh.ARRAY_COLOR] as PackedColorArray))

	_test_collision_faces()

	await process_frame
	var holder := Node3D.new()
	root.add_child(holder)
	VoxelBody.debris_parent = holder
	VoxelBody.async_meshing = true
	var big := VoxelBody.new()
	holder.add_child(big)
	big.setup(_cube(20), 1.0, true)
	var v0 := _vertex_count(big)
	big.damage_sphere(big.to_global(big.origin_offset + Vector3(10, 10, 10)), 3.0, 1000.0, 1.0, 1.0)
	big.flush_meshing()
	var v1 := _vertex_count(big)
	_check("async: mesh reflects the hole after flush", v1 > v0 and VoxelBody.jobs_in_flight == 0, "v0=%d v1=%d jobs=%d" % [v0, v1, VoxelBody.jobs_in_flight])
	_check("async: colliders present after flush", big.get_shape_owners().size() >= 8)

	# Ship-like dynamic body: boxes match the grid after flush.
	var dyn := VoxelBody.new()
	holder.add_child(dyn)
	dyn.setup(_cube(8), 1.0, false)
	dyn.damage_sphere(dyn.to_global(dyn.origin_offset + Vector3(4, 4, 4)), 1.5, 1000.0, 1.0, 1.0)
	dyn.flush_meshing()
	var covered := 0
	for o in dyn.get_shape_owners():
		for sh in dyn.shape_owner_get_shape_count(o):
			var bs := dyn.shape_owner_get_shape(o, sh) as BoxShape3D
			covered += int(roundf(bs.size.x * bs.size.y * bs.size.z))
	_check("async: dynamic colliders cover exactly the remaining cells", covered == dyn.grid.count, "covered=%d count=%d" % [covered, dyn.grid.count])

	# Free bodies with jobs in flight.
	for k in 4:
		var b := VoxelBody.new()
		holder.add_child(b)
		b.setup(_cube(24), 1.0, k % 2 == 0)
		b.damage_sphere(b.to_global(b.origin_offset + Vector3(12, 12, 12)), 6.0, 1000.0, 1.0, 1.0)
		b._rebuild_dirty()
		b.free()
	await process_frame
	await process_frame
	_check("freeing bodies with jobs in flight leaves no jobs", VoxelBody.jobs_in_flight == 0, "jobs=%d" % VoxelBody.jobs_in_flight)

	# Sync mode keeps working.
	VoxelBody.async_meshing = false
	var sb := VoxelBody.new()
	holder.add_child(sb)
	sb.setup(_cube(20), 1.0, true)
	var s0 := _vertex_count(sb)
	sb.damage_sphere(sb.to_global(sb.origin_offset + Vector3(10, 10, 10)), 3.0, 1000.0, 1.0, 1.0)
	await physics_frame
	await physics_frame
	_check("sync mode meshes in the tick", _vertex_count(sb) > s0)
	VoxelBody.async_meshing = true
	holder.queue_free()
	await process_frame


func _close(a: Vector3, b: Vector3) -> bool:
	return a.distance_to(b) < 0.001


func _test_editing() -> void:
	VoxelBody.async_meshing = false
	var holder := Node3D.new()
	root.add_child(holder)
	var b := VoxelBody.new()
	holder.add_child(b)
	b.transform = Transform3D(Basis(Vector3.UP, 0.7), Vector3(10, 5, -3))
	var g := VoxelGrid.new(10, 1, 1)
	for x in 10:
		g.set_at(x, 0, 0, Blocks.HULL)
	b.setup(g, 1.0, false)
	b.anchor = g.index(0, 0, 0)
	var edits: Array[int] = [0]
	b.cells_edited.connect(func() -> void: edits[0] += 1)

	# Coordinates round trip.
	var c := Vector3i(3, 0, 0)
	_check("world_to_cell inverts cell_center_world", b.world_to_cell(b.cell_center_world(c)) == c)
	_check("world_to_cell outside the grid", b.world_to_cell(b.cell_center_world(Vector3i(-3, 4, 12))) == Vector3i(-3, 4, 12))

	# can_place: face adjacency only.
	_check("can_place next to a cell", b.can_place(Vector3i(3, 1, 0)))
	_check("can_place outside, adjacent", b.can_place(Vector3i(10, 0, 0)))
	_check("can_place refuses a filled cell", not b.can_place(Vector3i(3, 0, 0)))
	_check("can_place refuses a diagonal", not b.can_place(Vector3i(3, 1, 1)))
	_check("can_place refuses far away", not b.can_place(Vector3i(30, 0, 0)))

	# Place inside the grid.
	var m0 := b.mass
	_check("place inside", b.place_cell(Vector3i(4, 0, 1), Blocks.ARMOR) and b.grid.get_at(4, 0, 1) == Blocks.ARMOR)
	_check("place on a filled cell fails", not b.place_cell(Vector3i(4, 0, 1), Blocks.HULL))
	_check("mass grows with a placed cell", b.mass > m0, "m0=%f m=%f" % [m0, b.mass])
	_check("cells_edited fired once per change", edits[0] == 1, "edits=%d" % edits[0])

	# Place outside: growth keeps world positions and the anchor.
	var probes: Dictionary[int, Vector3] = {}
	for x: int in [0, 4, 9]:
		probes[x] = b.cell_center_world(Vector3i(x, 0, 0))
	var armor_w := b.cell_center_world(Vector3i(4, 0, 1))
	var xf := b.global_transform
	var new_w := b.cell_center_world(Vector3i(-1, 0, 0))
	var count0 := b.grid.count
	var anchor_w := b.cell_world(b.anchor)
	_check("place outside (negative side)", b.place_cell(Vector3i(-1, 0, 0), Blocks.HULL))
	_check("growth margin >= 8 on the growing side", b.grid.sx >= 18 and b.grid.sy == 1 and b.grid.sz == 9, "%d %d %d" % [b.grid.sx, b.grid.sy, b.grid.sz])
	_check("transform untouched by growth", b.global_transform.is_equal_approx(xf))
	_check("cell count after growth", b.grid.count == count0 + 1, "count=%d" % b.grid.count)
	var ok := true
	for x: int in probes:
		var cc := b.world_to_cell(probes[x])
		ok = ok and b.grid.get_at(cc.x, cc.y, cc.z) == Blocks.HULL and _close(b.cell_center_world(cc), probes[x])
	_check("old cells keep their world position", ok)
	var ac := b.world_to_cell(armor_w)
	_check("armor cell keeps id and position", b.grid.get_at(ac.x, ac.y, ac.z) == Blocks.ARMOR)
	_check("anchor re-indexed", b.anchor >= 0 and _close(b.cell_world(b.anchor), anchor_w) and b.grid.cells[b.anchor] == Blocks.HULL)
	var added := b.world_to_cell(new_w)
	_check("new cell sits where it was asked", added.x >= 0 and b.grid.get_at(added.x, added.y, added.z) == Blocks.HULL)
	# Grow on the far side and in y too.
	var far_w := b.cell_center_world(Vector3i(20, 3, 0))
	var far_c := b.world_to_cell(far_w)
	_check("grow on the far side", b.place_cell(far_c, Blocks.HULL) and b.grid.sx >= 28)
	b.flush_meshing()
	var covered := 0
	for o in b.get_shape_owners():
		for sh in b.shape_owner_get_shape_count(o):
			var bs := b.shape_owner_get_shape(o, sh) as BoxShape3D
			covered += int(roundf(bs.size.x * bs.size.y * bs.size.z))
	_check("colliders cover the grid after growth", covered == b.grid.count, "covered=%d count=%d" % [covered, b.grid.count])
	_check("mesh exists after growth", _vertex_count(b) > 0)

	# Remove.
	var cx := b.world_to_cell(probes[9])
	var m1 := b.mass
	_check("remove returns the old id", b.remove_cell(cx) == Blocks.HULL)
	_check("remove an empty cell returns 0", b.remove_cell(cx) == 0)
	_check("mass shrinks on remove", b.mass < m1)
	_check("removed cell is empty", b.grid.get_at(cx.x, cx.y, cx.z) == 0)

	# would_disconnect: line of cells, anchor on the left end.
	var line := VoxelBody.new()
	holder.add_child(line)
	var lg := VoxelGrid.new(7, 1, 1)
	for x in 7:
		lg.set_at(x, 0, 0, Blocks.HULL)
	line.setup(lg, 1.0, false)
	line.anchor = lg.index(0, 0, 0)
	var hp_before := lg.hp[lg.index(3, 0, 0)]
	_check("bridge cell disconnects", line.would_disconnect(Vector3i(3, 0, 0)))
	_check("end cell does not disconnect", not line.would_disconnect(Vector3i(6, 0, 0)))
	_check("anchor cell disconnects", line.would_disconnect(Vector3i(0, 0, 0)))
	_check("empty cell does not disconnect", not line.would_disconnect(Vector3i(0, 0, 5)))
	_check("would_disconnect leaves the grid untouched", lg.count == 7 and lg.hp[lg.index(3, 0, 0)] == hp_before and absf(lg.m - 7.0 * Blocks.MASS[Blocks.HULL]) < 0.001)
	# A ring has no bridge.
	var rg := VoxelGrid.new(3, 1, 3)
	for z in 3:
		for x in 3:
			if x != 1 or z != 1:
				rg.set_at(x, 0, z, Blocks.HULL)
	var ring := VoxelBody.new()
	holder.add_child(ring)
	ring.setup(rg, 1.0, false)
	_check("ring cell does not disconnect (no anchor)", not ring.would_disconnect(Vector3i(1, 0, 0)))
	_check("ring corner does not disconnect", not ring.would_disconnect(Vector3i(0, 0, 0)))
	# Without an anchor a bridge still splits.
	var nb := VoxelBody.new()
	holder.add_child(nb)
	var ng := VoxelGrid.new(5, 1, 1)
	for x in 5:
		ng.set_at(x, 0, 0, Blocks.HULL)
	nb.setup(ng, 1.0, false)
	_check("bridge splits an anchorless body", nb.would_disconnect(Vector3i(2, 0, 0)))
	holder.queue_free()
	await process_frame
	VoxelBody.async_meshing = true


func _test_ship_editing() -> void:
	VoxelBody.async_meshing = false
	var holder := Node3D.new()
	root.add_child(holder)
	var g := VoxelGrid.new(5, 3, 8)
	for z in 8:
		for x in 5:
			g.set_at(x, 1, z, Blocks.HULL)
	g.set_at(2, 1, 4, Blocks.CORE)
	g.set_at(2, 1, 7, Blocks.THRUSTER)
	g.set_at(1, 1, 0, Blocks.LASER)
	var ship := Ship.new()
	holder.add_child(ship)
	ship.setup_ship({"grid": g, "voxel_size": 1.0, "cockpit": Vector3(2.5, 1.5, 1.5)}, 0)
	var lasers0 := ship.lasers_local.size()
	var thr0 := ship.n_thrusters
	var m0 := ship.mass
	var com0 := ship.center_of_mass
	_check("ship starts with 1 laser, 1 thruster", lasers0 == 1 and thr0 == 1, "l=%d t=%d" % [lasers0, thr0])

	# Damage, then edit: the damage stays on the hull bar.
	ship.damage_sphere(ship.cell_center_world(Vector3i(2, 1, 6)), 1.5, 30.0, 1.0, 1.0)
	_check("ship hurt before editing", ship.hull_fraction() < 1.0, "hull=%f" % ship.hull_fraction())
	ship.update_mass()  # the damage above only reaches the mass in the next tick
	m0 = ship.mass
	com0 = ship.center_of_mass
	var cw := ship.cell_center_world(Vector3i(3, 2, 0))
	var lc := ship.world_to_cell(cw)
	_check("laser placed on the ship", ship.place_cell(lc, Blocks.LASER))
	_check("added laser counts", ship.lasers_local.size() == lasers0 + 1, "n=%d" % ship.lasers_local.size())
	_check("damage stays after editing", ship.hull_fraction() < 1.0, "hull=%f" % ship.hull_fraction())
	_check("initial lasers follow the edit", ship.n_lasers_initial == lasers0 + 1)
	_check("mass grew", ship.mass > m0, "m0=%f m=%f" % [m0, ship.mass])
	_check("centre of mass moved", not ship.center_of_mass.is_equal_approx(com0))

	# Thruster and cargo outside the old grid (growth), stats follow.
	var tc := ship.world_to_cell(ship.cell_center_world(Vector3i(2, 1, 8)))
	_check("thruster placed with growth", ship.place_cell(tc, Blocks.THRUSTER) and ship.n_thrusters == thr0 + 1 and ship.n_thrusters_initial == thr0 + 1)
	Tuning.g().unlimited_hold = false  # the capacity growth itself is under test
	ship.rebuild_stats()
	var cargo0 := ship.cargo_cap
	var cc := ship.world_to_cell(ship.cell_center_world(Vector3i(5, 1, 3)))
	ship.place_cell(cc, Blocks.CARGO)
	_check("cargo capacity grows", ship.cargo_cap > cargo0)
	_check("ship core anchor survived growth", ship.anchor >= 0 and ship.grid.cells[ship.anchor] == Blocks.CORE)

	# The added laser fires from its own position.
	ship.aim_point = ship.to_global(Vector3(0, 0, -50))
	ship.cmd_fire = true
	ship.beams.clear()
	ship._fire_lasers(0.016)
	var from_new := false
	var want := ship.origin_offset + (Vector3(ship.world_to_cell(cw)) + Vector3(0.5, 0.5, 0.5)) * ship.voxel_size + Vector3(0, 0, -0.5)
	for bm in ship.beams:
		if (bm["from"] as Vector3).distance_to(want) < 0.01:
			from_new = true
	_check("beams include one from the added laser", from_new and ship.beams.size() == 2, "beams=%d" % ship.beams.size())

	# Removing the laser again.
	ship.remove_cell(ship.world_to_cell(cw))
	_check("laser removed, count back", ship.lasers_local.size() == lasers0)
	holder.queue_free()
	await process_frame
	VoxelBody.async_meshing = true
