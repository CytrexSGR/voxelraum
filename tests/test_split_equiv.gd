extends SceneTree
## S15 split-equivalence test (docs/plan-s15.md, step 1). The hull split (`VoxelBody._split_off`) is changed in S15 (native extract,
## deferred first build of big pieces, counting). This test pins what the split RESULTS are, from the code before the change:
## per scenario, per tick and body, a SHA-256 of the parent grid (cells, hp, shade, rot, paint, count, mass sums, mass, centre of
## mass, hp_lost, anchor), of the `find_detached` output (parts and their order, computed on a copy of the grid just before the
## tick that splits), and of every new piece at its creation (grid and mass sums, origin_offset, transform, linear and angular
## velocity, mass, centre of mass, freeze, trimesh, is_debris). After all mesh and collider jobs have drained (`flush_meshing`) it
## digests the chunk mesh surface arrays and the collider shapes per chunk of every body.
## NOT in the digest: physics positions and velocities AFTER the creation tick (a piece whose collider arrives some ticks later
## may touch the parent in other ticks; the parents are kinematic here so the cells they lose do not depend on it), and the order
## of the shape owners across chunks (only per chunk). "Byte identical" in S15 means this digest.
## Every scenario runs four times: async meshing off and on, native core off (GDScript reference) and on. All four must give the
## same lines, and they must equal tests/fixtures/split_equiv.json, recorded from the code before S15 (`-- --write-golden`; damage_400
## and wreck_crumble hit modules and were recorded again when modules began to break as a whole).
## Run: tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_split_equiv.gd [-- --write-golden] [--only=<name>]

const GOLDEN_PATH := "res://tests/fixtures/split_equiv.json"
const SCENARIOS: Array[String] = ["dumbbell", "anchor_small", "four_parts", "damage_400", "mining_300", "wreck_crumble"]
## (async meshing, native core). The first one is the reference: the oldest, simplest path.
const COMBOS: Array[Vector2i] = [Vector2i(0, 0), Vector2i(0, 1), Vector2i(1, 0), Vector2i(1, 1)]

var _failed := 0
var _holder: Node3D
var _lines: Array[String] = []
var _bodies: Array[VoxelBody] = []
var _labels: Dictionary = {}
var _last: Dictionary = {}
var _t := 0
var _npiece := 0
var _info := ""
var _tick_ms := PackedFloat64Array()
var _max_part := 0
var _parts_total := 0
var _split_ticks := 0
## Per piece at creation: (tick, cells, first build deferred). Deferred = no chunk mesh yet and chunks waiting or running (the async path).
var _first_builds: Array[Vector3i] = []


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	PartModels.dir_override = "res://no_models/"  # checks the drawing without model files; test_part_models has the models
	_run.call_deferred()


func _run() -> void:
	await process_frame
	InputSetup.install()
	var write := false
	var only := ""
	for a in OS.get_cmdline_user_args():
		if a == "--write-golden":
			write = true
		elif a.begins_with("--only="):
			only = a.substr(7)
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder
	VoxelBody.piece_hook = _on_piece
	var golden: Dictionary = {}
	if not write:
		var f := FileAccess.open(GOLDEN_PATH, FileAccess.READ)
		if f == null:
			print("FAIL golden missing: ", GOLDEN_PATH)
			quit(1)
			return
		golden = (JSON.parse_string(f.get_as_text()) as Dictionary).get("scenarios", {}) as Dictionary
	var out := {}
	var native_ok := NativeCore.available()
	if not native_ok:
		print("NOTE native core not loaded: the native combinations are skipped")
	for scn in SCENARIOS:
		if only != "" and only != scn:
			continue
		var ref: Array[String] = []
		for combo in COMBOS:
			if combo.y == 1 and not native_ok:
				continue
			VoxelBody.async_meshing = combo.x == 1
			NativeCore.set_enabled(combo.y == 1)
			var r := await _run_scenario(scn)
			var lines: Array[String] = []
			lines.assign(r["lines"] as Array)
			var tag := "%s async=%d native=%d" % [scn, combo.x, combo.y]
			print("INFO ", tag, " ", r["info"])
			_check_first_builds(tag, combo.x == 1)
			if ref.is_empty():
				ref = lines
				continue
			_check("%s: same digests as the reference (async=0 native=0)" % tag, lines == ref, _first_diff(ref, lines))
		if ref.is_empty():
			continue
		var digest := _sha(("\n".join(ref)).to_utf8_buffer())
		out[scn] = {"events": ref.size(), "digest": digest, "lines": ref}
		if not write:
			var g: Dictionary = golden.get(scn, {}) as Dictionary
			var glines: Array[String] = []
			glines.assign(g.get("lines", []) as Array)
			_check("%s: equals the golden of the code before S15 (%d events, digest %s)" % [scn, ref.size(), digest.substr(0, 12)], not glines.is_empty() and glines == ref, _first_diff(glines, ref))
	VoxelBody.piece_hook = Callable()
	NativeCore.set_enabled(true)
	VoxelBody.async_meshing = true
	if write:
		var header := "Recorded by tests/test_split_equiv.gd --write-golden from the code before S15, damage_400 and wreck_crumble again with modules breaking as a whole (async meshing off, native off). Per event: tick, body label (P parent, A asteroid, W wreck, pN piece), first 12 hex of a SHA-256. Physics positions after the creation tick are NOT part of it."
		var f := FileAccess.open(GOLDEN_PATH, FileAccess.WRITE)
		f.store_string(JSON.stringify({"header": header, "scenarios": out}, "\t"))
		f.close()
		print("wrote ", GOLDEN_PATH, " (", out.size(), " scenarios)")
	for n: Node in _holder.get_children():
		n.queue_free()
	for k in 5:
		await physics_frame
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


## S15 step 4: with async meshing the pieces of one split are built at once while their cells fit in `split_sync_cells` (in the order
## they are made), every later or bigger one gets its first build over the next ticks; without async meshing every piece is built at once.
func _check_first_builds(tag: String, async_on: bool) -> void:
	var budget := Tuning.g().split_sync_cells
	var deferred := 0
	var wrong := ""
	var tick := -1
	var left := 0
	for fb in _first_builds:
		if fb.x != tick:
			tick = fb.x
			left = budget
		var want_sync := not async_on or fb.y <= left
		if want_sync:
			left -= fb.y
		if fb.z == 1:
			deferred += 1
		if (fb.z == 0) != want_sync and wrong == "":
			wrong = "t%d piece of %d cells deferred=%d, wanted %s (budget %d)" % [fb.x, fb.y, fb.z, "built at once" if want_sync else "deferred", budget]
	_check("%s: first builds follow split_sync_cells (%d of %d pieces deferred)" % [tag, deferred, _first_builds.size()], wrong == "", wrong)
	if tag.begins_with("anchor_small"):
		_check("%s: the big piece takes the async path exactly when async meshing is on" % tag, deferred == (1 if async_on else 0), "deferred pieces: %d" % deferred)


func _first_diff(a: Array[String], b: Array[String]) -> String:
	for i in maxi(a.size(), b.size()):
		var x := a[i] if i < a.size() else "<none>"
		var y := b[i] if i < b.size() else "<none>"
		if x != y:
			return "line %d: expected '%s' got '%s' (%d vs %d lines)" % [i, x, y, a.size(), b.size()]
	return "equal"


# --- digests -------------------------------------------------------------------------------------------------------------

func _sha(bytes: PackedByteArray) -> String:
	var c := HashingContext.new()
	c.start(HashingContext.HASH_SHA256)
	c.update(bytes)
	return c.finish().hex_encode()


func _grid_hash(g: VoxelGrid) -> String:
	var c := HashingContext.new()
	c.start(HashingContext.HASH_SHA256)
	c.update(g.cells)
	c.update(g.hp.to_byte_array())
	c.update(g.shade)
	c.update(g.rot)
	c.update(g.paint)
	c.update(var_to_bytes([g.sx, g.sy, g.sz, g.count, g.m, g.mx, g.my, g.mz, g.mxx, g.myy, g.mzz]))
	return c.finish().hex_encode()


func _body_hash(b: VoxelBody) -> String:
	return _sha((_grid_hash(b.grid) + var_to_bytes([b.mass, b.center_of_mass, b.hp_lost, b.anchor]).hex_encode()).to_utf8_buffer())


func _mesh_hash(b: VoxelBody) -> String:
	var c := HashingContext.new()
	c.start(HashingContext.HASH_SHA256)
	for ci in b._chunk_mesh.size():
		var mi: Variant = b._chunk_mesh[ci]
		if mi == null:
			c.update(var_to_bytes([ci, "none"]))
			continue
		var mesh := (mi as MeshInstance3D).mesh as ArrayMesh
		if mesh == null or mesh.get_surface_count() == 0:
			c.update(var_to_bytes([ci, "empty"]))
			continue
		c.update(var_to_bytes([ci, mesh.surface_get_arrays(0)]))
	return c.finish().hex_encode()


func _collider_hash(b: VoxelBody) -> String:
	var c := HashingContext.new()
	c.start(HashingContext.HASH_SHA256)
	for ci in b._chunk_owners.size():
		var owners: PackedInt32Array = b._chunk_owners[ci]
		for o in owners:
			var sh := b.shape_owner_get_shape(o, 0)
			if sh is BoxShape3D:
				c.update(var_to_bytes([ci, "box", (sh as BoxShape3D).size, b.shape_owner_get_transform(o)]))
			elif sh is ConcavePolygonShape3D:
				c.update(var_to_bytes([ci, "faces", (sh as ConcavePolygonShape3D).get_faces()]))
	return c.finish().hex_encode()


# --- scenario plumbing -----------------------------------------------------------------------------------------------------

func _run_scenario(scn: String) -> Dictionary:
	Rand.seed_all(20261214)
	_lines.clear()
	_bodies.clear()
	_labels.clear()
	_last.clear()
	_tick_ms = PackedFloat64Array()
	_t = 0
	_npiece = 0
	_info = ""
	_max_part = 0
	_parts_total = 0
	_split_ticks = 0
	_first_builds.clear()
	await call("_scn_" + scn)
	_drain()
	var worst := 0.0
	var worst_t := 0
	for k in _tick_ms.size():
		if _tick_ms[k] > worst:
			worst = _tick_ms[k]
			worst_t = k
	var info := "ticks=%d pieces=%d split_ticks=%d max_part=%d slowest_tick=%d (%.2f ms) %s" % [_t, _npiece, _split_ticks, _max_part, worst_t, worst, _info]
	for bv: Variant in _bodies:
		if is_instance_valid(bv):
			(bv as VoxelBody).queue_free()
	for k in 3:
		await physics_frame
	return {"lines": _lines.duplicate(), "info": info}


func _track(b: VoxelBody, label: String) -> void:
	_bodies.append(b)
	_labels[b.get_instance_id()] = label


func _on_piece(piece: VoxelBody) -> void:
	_npiece += 1
	var label := "p%d" % _npiece
	_track(piece, label)
	var h := _sha((_grid_hash(piece.grid) + var_to_bytes([piece.origin_offset, piece.global_transform, piece.linear_velocity, piece.angular_velocity, piece.mass, piece.center_of_mass, piece.freeze, piece.use_trimesh, piece.is_debris, piece.faction, piece.toughness, piece.voxel_size]).hex_encode()).to_utf8_buffer())
	_lines.append("t%d new %s n=%d %s" % [_t, label, piece.grid.count, h.substr(0, 12)])
	var deferred := piece.chunk_meshes().is_empty() and (piece._dirty_any or not piece._inflight.is_empty())
	_first_builds.append(Vector3i(_t, piece.grid.count, 1 if deferred else 0))


func _log_bodies() -> void:
	for bv: Variant in _bodies:
		if not is_instance_valid(bv):
			continue
		var b := bv as VoxelBody
		if b.grid == null:
			continue
		var label: String = _labels[b.get_instance_id()]
		var h := _body_hash(b).substr(0, 12)
		if _last.get(label, "") != h:
			_last[label] = h
			_lines.append("t%d %s n=%d %s" % [_t, label, b.grid.count, h])


## Before the tick that splits `b`: what `find_detached` says about the pending removals (on a copy of the grid).
func _peek_split(b: VoxelBody) -> void:
	var rem := b._removed.duplicate()
	if rem.is_empty():
		return
	var a := b.anchor if (b.anchor >= 0 and b.grid.cells[b.anchor] != 0) else -1
	var parts := b.grid.copy().find_detached(rem, a)
	var sizes := PackedInt32Array()
	for p in parts:
		sizes.append(p.size())
		_max_part = maxi(_max_part, p.size())
	if not parts.is_empty():
		_split_ticks += 1
		_parts_total += parts.size()
	_lines.append("t%d fd %s removed=%d sizes=%s %s" % [_t, str(_labels[b.get_instance_id()]), rem.size(), str(sizes), _sha(var_to_bytes(parts)).substr(0, 12)])


func _tick() -> void:
	var t0 := Time.get_ticks_usec()
	await physics_frame
	_tick_ms.append(float(Time.get_ticks_usec() - t0) * 0.001)
	_t += 1
	_log_bodies()


func _drain() -> void:
	for bv: Variant in _bodies.duplicate():
		if not is_instance_valid(bv):
			continue
		var b := bv as VoxelBody
		if b.grid == null or b.is_queued_for_deletion():
			continue
		b.flush_meshing()
		var label: String = _labels[b.get_instance_id()]
		_lines.append("drain %s mesh %s" % [label, _mesh_hash(b).substr(0, 12)])
		_lines.append("drain %s collider %s" % [label, _collider_hash(b).substr(0, 12)])


## A kinematic body (frozen: nothing pushes it, so what it loses does not depend on contacts with its own pieces).
func _make_body(g: VoxelGrid, vs: float, label: String, anchored: bool) -> VoxelBody:
	var b := VoxelBody.new()
	b.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
	b.freeze = true
	b.setup(g, vs, false)
	_holder.add_child(b)
	b.reset_physics_interpolation()
	if anchored:
		b.anchor = g.first_of(Blocks.CORE)
	_track(b, label)
	return b


func _hull_block(g: VoxelGrid, a: Vector3i, b: Vector3i) -> void:
	for x in range(a.x, b.x + 1):
		for y in range(a.y, b.y + 1):
			for z in range(a.z, b.z + 1):
				g.set_at(x, y, z, Blocks.HULL, 128)


# --- scenarios ------------------------------------------------------------------------------------------------------------------

## (a) The 17x5x5 dumbbell of test_hull_split, a real Ship, cut at the bridge cell.
func _scn_dumbbell() -> void:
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
	ship.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
	ship.freeze = true
	_track(ship, "P")
	await _tick()
	ship.damage_sphere(ship.cell_world(g.index(8, 2, 2)), 0.1, 100000.0, 1.0, 1.0)
	_peek_split(ship)
	for k in 4:
		await _tick()


## (b) The anchor is the small part: the ring around the core is cut, the core keeps a few cells and the whole fortress becomes
## one big piece (the measured 14 ms case of the night 2026-12-14).
func _scn_anchor_small() -> void:
	var g := LiveSoak.fortress_grid("fortress80")
	var core := g.coords(g.first_of(Blocks.CORE))
	var body := _make_body(g, 1.0, "P", true)
	await _tick()
	var ring := PackedInt32Array()
	for dx in range(-1, 2):
		for dz in range(-1, 2):
			if maxi(absi(dx), absi(dz)) != 1:
				continue
			for y in range(core.y - 1, core.y + 2):
				var i := g.index(core.x + dx, y, core.z + dz)
				if g.cells[i] != 0:
					ring.append(i)
	body.drop_cells(ring)
	_peek_split(body)
	await _tick()
	for k in 3:
		await _tick()
	_check("anchor_small: the big remainder separated (one part over 2000 cells, got %d)" % _max_part, _max_part > 2000)
	_info = "ring=%d cells, parent keeps %d" % [ring.size(), body.grid.count]


## (c) Four necks cut in one tick free four parts, one of them over 500 cells.
func _scn_four_parts() -> void:
	var g := VoxelGrid.new(28, 21, 22)
	_hull_block(g, Vector3i(12, 8, 8), Vector3i(21, 14, 14))         # centre, 490
	_hull_block(g, Vector3i(0, 4, 6), Vector3i(10, 12, 11))          # left arm, 594
	_hull_block(g, Vector3i(23, 9, 9), Vector3i(27, 13, 13))         # right arm, 125
	_hull_block(g, Vector3i(14, 16, 9), Vector3i(18, 20, 13))        # top arm, 125
	_hull_block(g, Vector3i(13, 8, 16), Vector3i(19, 14, 21))        # front arm, 294
	var necks: Array[Vector3i] = [Vector3i(11, 10, 11), Vector3i(22, 11, 11), Vector3i(16, 15, 11), Vector3i(16, 11, 15)]
	for n in necks:
		g.set_at(n.x, n.y, n.z, Blocks.HULL, 128)
	g.set_at(16, 11, 11, Blocks.CORE, 128)
	var body := _make_body(g, 0.5, "P", true)
	await _tick()
	var idx := PackedInt32Array()
	for n in necks:
		idx.append(g.index(n.x, n.y, n.z))
	body.drop_cells(idx)
	_peek_split(body)
	for k in 4:
		await _tick()
	_check("four_parts: more than one part freed in one tick (got %d pieces)" % _npiece, _npiece >= 3, str(_npiece))


## (d) 400 ticks of seeded sphere and line damage on a starter ship; whatever splits off, splits off.
func _scn_damage_400() -> void:
	var bp := Blueprints.player()
	var g: VoxelGrid = bp["grid"]
	var vs := bp["voxel_size"] as float
	var body := _make_body(g, vs, "P", true)
	var rng := RandomNumberGenerator.new()
	rng.seed = 424242
	await _tick()
	for k in 400:
		if not is_instance_valid(body) or body.grid.count < 40:
			break
		var x := rng.randi_range(0, g.sx - 1)
		var y := rng.randi_range(0, g.sy - 1)
		var z := rng.randi_range(0, g.sz - 1)
		var at := body.cell_world(g.index(x, y, z))
		if k % 4 == 3:
			var dir := Vector3(rng.randf_range(-1.0, 1.0), rng.randf_range(-1.0, 1.0), rng.randf_range(-1.0, 1.0))
			if dir.length_squared() < 0.01:
				dir = Vector3.FORWARD
			body.damage_line(at - dir.normalized() * 3.0, dir, rng.randf_range(80.0, 400.0), Damage.Type.KINETIC)
		else:
			body.damage_sphere(at, vs * rng.randf_range(0.9, 2.2), rng.randf_range(30.0, 160.0), 1.0, 1.0)
		_peek_split(body)
		await _tick()
	_info = "parent keeps %d cells" % body.grid.count


## (e) Mining-like: 1-3 cells per tick off the surface of an asteroid body.
func _scn_mining_300() -> void:
	var g := AsteroidGen.make(11, 90210)
	var body := _make_body(g, 1.0, "A", false)
	var rng := RandomNumberGenerator.new()
	rng.seed = 31337
	await _tick()
	for k in 300:
		var n := rng.randi_range(1, 3)
		var big := k % 40 == 39   # now and then a charge that cuts an island loose
		for j in n:
			for attempt in 60:
				var x := rng.randi_range(0, g.sx - 1)
				var y := rng.randi_range(0, g.sy - 1)
				var z := rng.randi_range(0, g.sz - 1)
				var i := g.index(x, y, z)
				if g.cells[i] == 0:
					continue
				var open := false
				for o in g.nb:
					if g.cells[i + o] == 0:
						open = true
						break
				if open:
					body.damage_sphere(body.cell_world(i), 3.2 if big else 0.9, 100000.0, 1.0, 1.0)
					break
		_peek_split(body)
		await _tick()
	_info = "asteroid keeps %d cells" % body.grid.count


## (f) A Wreck made from a damaged ship crumbles to nothing (drop_detached path, no piece bodies).
func _scn_wreck_crumble() -> void:
	var bp := Blueprints.player()
	var ship := Ship.new()
	_holder.add_child(ship)
	ship.setup_ship(bp, 0)
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	for k in 6:
		var i := ship.grid.index(rng.randi_range(0, ship.grid.sx - 1), rng.randi_range(0, ship.grid.sy - 1), rng.randi_range(0, ship.grid.sz - 1))
		ship.damage_sphere(ship.cell_world(i), 0.6, 90.0, 1.0, 1.0)
	ship.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
	ship.freeze = true
	await physics_frame
	var w := Wreck.from_ship(ship, 100.0, _holder)
	ship.queue_free()
	w.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
	w.freeze = true
	_track(w, "W")
	w.crumble_now()
	var before := _npiece
	var n := 0
	while is_instance_valid(w) and not w.is_queued_for_deletion() and w.grid.count > 0 and n < 800:
		await _tick()
		n += 1
	_check("wreck_crumble: the wreck crumbled away without a piece body (pieces %d)" % (_npiece - before), _npiece == before and (not is_instance_valid(w) or w.grid.count == 0), "left %d" % (w.grid.count if is_instance_valid(w) else 0))
	_info = "crumble ticks=%d" % n
