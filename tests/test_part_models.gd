extends SceneTree
## Modelled parts (docs/plan-models.md): a module with a model file is drawn from it in the shared MultiMeshes, its cells leave the
## block mesh but keep their collision, the moving parts aim like before, the far mesh takes over, and without a file nothing changes.
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_part_models.gd

const DIR := "user://test_part_models/"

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
	_run()


func _run() -> void:
	VoxelBody.async_meshing = false
	_holder = Node3D.new()
	root.add_child(_holder)
	DirAccess.make_dir_recursive_absolute(DIR)
	_clear_dir()
	PartModels.dir_override = DIR
	_test_without_files()
	_test_rows()
	_write_model("turret_m", ["base", "yaw", "pitch", "far"])
	_write_model("refinery", ["base"])
	_write_model("thruster_m", ["base"])
	_write_model("hangar_s", ["base", "door_l", "door_r"])
	_write_model("cargo_m", ["base"], PartModels.CHANNELS)
	_write_model("trade_port", ["base"])
	_write_model("greenhouse", ["base"])
	_write_model("cannon_m", ["base", "yaw", "pitch"])
	_write_model("prop_pipe", ["base"])
	PartModels.clear_cache()
	_test_mesh_data()
	_test_drawn_from_model()
	_test_kit_change()
	await _test_cells_leave_the_block_mesh()
	_test_aim_and_muzzle()
	_test_hangar_and_engine()
	_test_module_dies()
	_test_refinery()
	_test_static_modules()
	_test_swap_on_the_socket()
	_test_props()
	await _test_far()
	await _test_split_piece()
	_test_growth()
	await _test_crumbling_wreck()
	await _test_far_npc_ship()
	_test_ghost()
	await _test_icons()
	_test_inspector_stage()
	_clear_dir()
	DirAccess.remove_absolute(DIR)
	PartModels.dir_override = ""
	PartModels.clear_cache()
	_holder.queue_free()
	VoxelBody.async_meshing = true
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _clear_dir() -> void:
	for f in DirAccess.get_files_at(DIR):
		DirAccess.remove_absolute(DIR + f)


## A GLB with one box per name; three surfaces per box would be overkill, so the material cycles hull, paint, glow.
func _write_model(file: String, parts: Array[String], mats: Array[String] = ["hull", "paint", "glow"]) -> void:
	var scene := Node3D.new()
	for i in parts.size():
		var mesh := ArrayMesh.new()
		for k in mats.size():
			var box := BoxMesh.new()
			box.size = Vector3(0.2, 0.2, 0.2)
			var arrays := box.surface_get_arrays(0)
			var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
			for v in verts.size():
				verts[v] += Vector3(0.3 * float(k - 1), 0.1, 0.0)
			arrays[Mesh.ARRAY_VERTEX] = verts
			mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
			var mat := StandardMaterial3D.new()
			mat.resource_name = mats[k]
			mat.albedo_color = Color(0.8, 0.8, 0.8)
			mesh.surface_set_material(k, mat)
		var mi := MeshInstance3D.new()
		mi.name = parts[i]
		mi.mesh = mesh
		scene.add_child(mi)
		mi.owner = scene
	var doc := GLTFDocument.new()
	var state := GLTFState.new()
	var err := doc.append_from_scene(scene, state)
	if err == OK:
		err = doc.write_to_filesystem(state, DIR + file + ".glb")
	scene.free()
	_check("wrote test model " + file, err == OK, error_string(err))


func _body(id: int, vs := 0.5, faction := FactionKits.PLAYER, trimesh := false) -> VoxelBody:
	var g := VoxelGrid.new(12, 12, 12)
	for z in 12:
		for x in 12:
			g.set_at(x, 0, z, Blocks.HULL)
	Modules.stamp(g, Vector3i(5, 1, 5), id, 0)
	var b := VoxelBody.new()
	_holder.add_child(b)
	b.faction = faction
	b.setup(g, vs, trimesh)
	return b


func _anchor(b: VoxelBody) -> int:
	return b.grid.index(5, 1, 5)


## Highest vertex of the block mesh in cell layers above the grid origin.
func _mesh_top(b: VoxelBody) -> float:
	var top := -INF
	for mi in b.chunk_meshes():
		if mi.mesh == null:
			continue
		var verts: PackedVector3Array = mi.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
		for v in verts:
			top = maxf(top, (v.y - b.origin_offset.y) / b.voxel_size)
	return top


## Corner points of all trimesh shapes of a body.
func _trimesh_points(b: VoxelBody) -> int:
	var n := 0
	for o in b.get_shape_owners():
		for i in b.shape_owner_get_shape_count(o):
			var shape := b.shape_owner_get_shape(o, i) as ConcavePolygonShape3D
			if shape != null:
				n += shape.get_faces().size()
	return n


func _shape_count(b: VoxelBody) -> int:
	var n := 0
	for o in b.get_shape_owners():
		n += b.shape_owner_get_shape_count(o)
	return n


func _test_without_files() -> void:
	PartModels.clear_cache()
	var b := _body(Blocks.TURRET)
	var ms := MountSystem.attach(b)
	_check("no file: today's parts are drawn", ms.part_count("turret_base") == 1 and ms.part_count("turret_barrel") == 1)
	_check("no file: the socket cells are in the block mesh", is_equal_approx(_mesh_top(b), 2.0), str(_mesh_top(b)))
	_check("no file: nothing is hidden", ms.hidden_cells().is_empty())
	var r := _body(Blocks.REFINERY)
	var rs := MountSystem.attach(r)
	_check("no file: a refinery is no mount", rs.part_count("model%d/base" % Blocks.REFINERY) == 0)
	b.free()
	r.free()


func _test_mesh_data() -> void:
	var model := PartModels.get_model(Blocks.TURRET)
	_check("the turret has a model", model != null)
	if model == null:
		return
	var mesh := model.mesh_of("model%d/base" % Blocks.TURRET) as ArrayMesh
	_check("its materials are merged into one surface", mesh.get_surface_count() == 1, str(mesh.get_surface_count()))
	var arrays := mesh.surface_get_arrays(0)
	var colours: PackedColorArray = arrays[Mesh.ARRAY_COLOR]
	var channels := {}
	for c in colours:
		channels[roundi(c.a * PartModels.CHANNEL_STEPS)] = true
	_check("the material names become channels (hull, paint, glow)", channels.keys().size() == 3 and channels.has(1)
		and channels.has(2) and channels.has(3), str(channels.keys()))
	var cargo := PartModels.get_model(Blocks.CARGO_M).mesh_of("model%d/base" % Blocks.CARGO_M) as ArrayMesh
	var all := {}
	for c: Color in cargo.surface_get_arrays(0)[Mesh.ARRAY_COLOR] as PackedColorArray:
		var channel := c.a * PartModels.CHANNEL_STEPS
		all[roundi(channel) if absf(channel - roundf(channel)) < 0.1 else -1] = true
	_check("all seven channels survive the vertex colour", all.size() == 7 and (all.keys().min() as int) == 0 and (all.keys().max() as int) == 6
		and PartModels.CHANNELS.slice(4) == ["hazard", "mark", "glass"], str(all.keys()))
	var green: Color = PartModels.material(Blocks.GREENHOUSE, FactionKits.PLAYER).get_shader_parameter("behind_colour")
	_check("a green light stands behind the greenhouse glass, none behind a turret", green.g > green.r and green.g > 0.0
		and (PartModels.material(Blocks.TURRET, FactionKits.PLAYER).get_shader_parameter("behind_colour") as Color).get_luminance() == 0.0)
	var tone := Color(0.8, 0.8, 0.8).srgb_to_linear().r
	_check("the material colour is the tone", absf(colours[0].r - tone) < 0.01, "%f %f" % [colours[0].r, tone])
	var custom: PackedFloat32Array = arrays[Mesh.ARRAY_CUSTOM0]
	var near_edge := 0
	for d in custom:
		near_edge += 1 if d > 0.5 and d < 1.05 else 0
	_check("sharp edges carry their distance for the wear", near_edge > 0, str(custom.size()))


func _test_drawn_from_model() -> void:
	var a := _body(Blocks.TURRET)
	var b := _body(Blocks.TURRET)
	b.position = Vector3(20.0, 0.0, 0.0)
	var ma := MountSystem.attach(a)
	var mb := MountSystem.attach(b)
	var base := "model%d/base" % Blocks.TURRET
	_check("the model replaces today's parts", ma.part_count(base) == 1 and ma.part_count("model%d/yaw" % Blocks.TURRET) == 1
		and ma.part_count("model%d/pitch" % Blocks.TURRET) == 1 and ma.part_count("turret_base") == 0
		and ma.part_count("turret_barrel") == 0)
	_check("two bodies share one MultiMesh", ma.part_multimesh(base) != null and ma.part_multimesh(base) == mb.part_multimesh(base)
		and ma.part_multimesh(base).instance_count == 2)
	_check("the turret still counts as a turret", ma.count("turret") == 1 and ma.anchors_of("turret").size() == 1)
	_check("the model material is the model shader", (ma.part_mesh(base).surface_get_material(0) as ShaderMaterial).shader.resource_path
		== "res://src/look/part_model.gdshader")
	var p := _body(Blocks.TURRET, 0.5, FactionKits.PIRATE)
	var mp := MountSystem.attach(p)
	var colour_a: Color = (ma.part_mesh(base).surface_get_material(0) as ShaderMaterial).get_shader_parameter("paint_colour")
	var colour_p: Color = (mp.part_mesh(base).surface_get_material(0) as ShaderMaterial).get_shader_parameter("paint_colour")
	_check("each faction paints in its accent", colour_a == FactionKits.get_kit(FactionKits.PLAYER).accent
		and colour_p == FactionKits.get_kit(FactionKits.PIRATE).accent)
	a.free()
	b.free()
	p.free()


## A body that changes its kit (build mode style, a system changing hands, a fleet ship right after its setup) takes its
## parts along at once, the modelled ones and today's, by either way of setting it.
func _test_kit_change() -> void:
	var b := _body(Blocks.TURRET)
	var l := _body(Blocks.LASER_M)  # no file: today's parts
	MountSystem.attach(l)
	for kit: int in [FactionKits.PIRATE, FactionKits.PLAYER]:
		if kit == FactionKits.PIRATE:
			b.set_faction(kit)
			l.set_faction(kit)
		else:
			b.faction = kit
			l.faction = kit
		var base := "model%d/base" % Blocks.TURRET
		var drawn := b.mounts.part_mesh(base).surface_get_material(0)
		_check("kit %d: the model wears it" % kit, drawn == PartModels.material(Blocks.TURRET, kit))
		var src := MeshSlots.get_mesh("laser_base", kit)
		_check("kit %d: today's part wears it" % kit, l.mounts.part_mesh("laser_base").surface_get_material(0)
			== MountSystem.part_material(src, 0, "laser", kit))
		_check("kit %d: and each is drawn once" % kit, b.mounts.part_count(base) == 1 and b.mounts.part_multimesh(base).instance_count == 1
			and l.mounts.part_count("laser_base") == 1)
	b.free()
	l.free()


func _test_cells_leave_the_block_mesh() -> void:
	var b := _body(Blocks.TURRET)
	_check("a new body has its mounts from the start", b.mounts != null and b.mounts.part_count("model%d/base" % Blocks.TURRET) == 1)
	_check("modelled cells are not in its first block mesh", is_equal_approx(_mesh_top(b), 1.0), str(_mesh_top(b)))
	var built := b.chunk_meshes().map(func(mi: MeshInstance3D) -> Mesh: return mi.mesh)
	var ms := MountSystem.attach(b)
	for i in 5:
		await physics_frame
	_check("and it is meshed once: attaching and the next ticks build nothing again",
		b.chunk_meshes().map(func(mi: MeshInstance3D) -> Mesh: return mi.mesh) == built)
	_check("all nine socket cells are hidden", ms.hidden_cells().size() == 9, str(ms.hidden_cells().size()))
	PartModels.dir_override = DIR + "none/"
	var plain := _body(Blocks.TURRET)
	PartModels.dir_override = DIR
	_check("collision stays as with blocks", _shape_count(b) == _shape_count(plain) and b.grid.count == plain.grid.count,
		"%d %d" % [_shape_count(b), _shape_count(plain)])
	for look: bool in [false, true]:
		var g := VoxelGrid.new(8, 8, 8)
		Modules.stamp(g, Vector3i(4, 1, 4), Blocks.TURRET, 0)
		var snap := MeshSnap.take(g, 0, 0, 0, 8, 8, 8)
		snap.look = look
		snap.hide(g, PartModels.hidden_cells(g, PackedInt32Array([g.index(4, 1, 4)])))
		var layers := FactionKits.get_kit(FactionKits.PLAYER).role_layer()
		var r := MeshJobs.compute(snap, 0, 0, 2, 0.5, Vector3.ZERO, true, false, layers)
		var faces: PackedVector3Array = r.get("faces", PackedVector3Array())
		_check("only modelled cells: no visible mesh, but trimesh collision (look %s)" % str(look),
			(r["res"] as Dictionary).is_empty() and faces.size() > 0, "%s %d" % [str((r["res"] as Dictionary).keys()), faces.size()])
	var t := _body(Blocks.TURRET, 0.5, FactionKits.PLAYER, true)
	PartModels.dir_override = DIR + "none/"
	var t_plain := _body(Blocks.TURRET, 0.5, FactionKits.PLAYER, true)
	PartModels.dir_override = DIR
	t.flush_meshing()
	t_plain.flush_meshing()
	_check("a trimesh body collides as with blocks", _trimesh_points(t) == _trimesh_points(t_plain) and _trimesh_points(t) > 0,
		"%d %d" % [_trimesh_points(t), _trimesh_points(t_plain)])
	b.free()
	plain.free()
	t.free()
	t_plain.free()


func _test_aim_and_muzzle() -> void:
	var b := _body(Blocks.TURRET)
	var ms := MountSystem.attach(b)
	var i := _anchor(b)
	var base := ms.drawn_transform(i, 0)
	var yaw := ms.drawn_transform(i, 1)
	var centre := b.origin_offset + Vector3(5.5, 1.5, 5.5) * 0.5
	_check("the base sits on the anchor cell, the yaw part on its pivot", base.origin.is_equal_approx(centre)
		and yaw.origin.is_equal_approx(centre + Vector3(0, 0.25, 0)), "%s %s" % [base.origin, yaw.origin])
	var muzzle := ms.muzzle_world(i)
	_check("the muzzle is where today's turret has it", muzzle.is_equal_approx(b.to_global(centre + Vector3(0, 0.8, -0.9))), str(muzzle))
	ms.set_aim(i, b.to_global(centre + Vector3(20.0, 0.8, 0.0)))
	for n in 180:
		ms.advance(1.0 / 60.0)
	_check("it aims", ms.aim_error_deg(i) < 1.0, str(ms.aim_error_deg(i)))
	_check("the base stands still, the yaw part turns", ms.drawn_transform(i, 0).is_equal_approx(base)
		and not ms.drawn_transform(i, 1).basis.is_equal_approx(yaw.basis))
	_check("the pitch part points at the target", (-ms.drawn_transform(i, 2).basis.z).normalized().dot(Vector3.RIGHT) > 0.99)
	b.free()


func _test_hangar_and_engine() -> void:
	var h := _body(Blocks.HANGAR_S)
	var mh := MountSystem.attach(h)
	var i := _anchor(h)
	var mouth := h.origin_offset + Vector3(5.5, 1.5, 5.5) * 0.5 + Vector3(0, 0.75, 0)
	_check("the bay mouth is where it was", mh.bay_mouth_world(i).is_equal_approx(h.to_global(mouth)), str(mh.bay_mouth_world(i)))
	var shut := mh.drawn_transform(i, 1)
	_check("the left leaf sits on its outer edge", shut.origin.is_equal_approx(mouth + Vector3(-0.5, 0, 0)), str(shut.origin))
	mh.set_bay_open(i, 1.0)
	_check("opening folds the leaf", mh.drawn_transform(i, 1).basis.x.length() < 0.1 * shut.basis.x.length())
	var t := _body(Blocks.THRUSTER_M)
	var mt := MountSystem.attach(t)
	mt.set_engine(0.5)
	var mm := mt.part_multimesh("model%d/base" % Blocks.THRUSTER_M)
	_check("a modelled thruster has the engine glow", mm != null and mm.use_custom_data and mt.drawn_engine() == 0.5)
	h.free()
	t.free()


func _test_module_dies() -> void:
	var b := _body(Blocks.TURRET)
	var ms := MountSystem.attach(b)
	var cell: Array[Vector3i] = [Vector3i(5, 1, 5)]
	b.remove_cells(cell)
	b.flush_meshing()
	_check("without its anchor the model is gone", ms.part_count("model%d/base" % Blocks.TURRET) == 0 and ms.count("turret") == 0)
	_check("and the rest of the socket shows as blocks again", is_equal_approx(_mesh_top(b), 2.0), str(_mesh_top(b)))
	b.free()


func _test_refinery() -> void:
	var b := _body(Blocks.REFINERY)
	var ms := MountSystem.attach(b)
	_check("a refinery is drawn from its model", ms.part_count("model%d/base" % Blocks.REFINERY) == 1)
	b.flush_meshing()
	_check("its 54 cells are hidden", ms.hidden_cells().size() == 54 and is_equal_approx(_mesh_top(b), 1.0))
	b.free()


func _test_far() -> void:
	var b := _body(Blocks.TURRET)
	var ms := MountSystem.attach(b)
	var cam := Camera3D.new()
	_holder.add_child(cam)
	cam.current = true
	cam.position = Vector3(0, 0, PartModels.FAR_M + 100.0)
	await process_frame
	await process_frame
	var base := "model%d/base" % Blocks.TURRET
	var far := "model%d/far" % Blocks.TURRET
	_check("far away only the far mesh is drawn", ms.part_count(far) == 1 and ms.part_count(base) == 0
		and ms.part_count("model%d/yaw" % Blocks.TURRET) == 0)
	cam.position = Vector3(0, 0, 10.0)
	await process_frame
	await process_frame
	_check("close again the full model is back", ms.part_count(base) == 1 and ms.part_count(far) == 0)
	cam.free()
	b.free()


## Every module of the game has a row; what a row does not say (pivots, muzzle, bay mouth) comes from Modules.
func _test_rows() -> void:
	var missing: Array[int] = []
	var files := {}
	var modelled := 0
	for id: int in Modules._ANCHORS:
		if id == Blocks.MINING_RIG:
			continue  # built of cells, without a model (docs/plan-sandbox-5-outposts.md)
		modelled += 1
		if not PartModels.TABLE.has(id):
			missing.append(id)
			continue
		var row: Dictionary = PartModels.TABLE[id]
		var budget: Vector2i = row["budget"]
		files[row["file"]] = true
		if not (budget.x > budget.y and budget.y > 0):
			missing.append(id)
	_check("every anchor has a row with a file and a triangle budget", missing.is_empty(), str(missing))
	_check("and a file of its own", files.size() == PartModels.TABLE.size() and files.size() == modelled, str(files.size()))
	var shield := PartModels.origin_of(Blocks.SHIELD_L, "yaw")
	var rail := PartModels.origin_of(Blocks.RAIL_L, "pitch")
	_check("pivots are the ones of the module", shield.is_equal_approx(Vector3(0, 1.25, 0)) and rail.is_equal_approx(Vector3(0, 1.15, 0)),
		"%s %s" % [shield, rail])
	var left := PartModels.origin_of(Blocks.HANGAR_M, "door_l")
	_check("a door leaf has its origin at the edge of the bay", left.is_equal_approx(Vector3(-0.9, 1.25, 0)), str(left))


## Modules without a mount stand on their anchor cell, drawn and instanced like the rest; real lamps keep their cell.
func _test_static_modules() -> void:
	var a := _body(Blocks.CARGO_M)
	var b := _body(Blocks.CARGO_M)
	var ma := MountSystem.attach(a)
	var mb := MountSystem.attach(b)
	var part := "model%d/base" % Blocks.CARGO_M
	var centre := a.origin_offset + Vector3(5.5, 1.5, 5.5) * 0.5
	_check("a cargo module is drawn from its model", ma.part_count(part) == 1 and ma.part_multimesh(part) == mb.part_multimesh(part)
		and ma.drawn_transform(_anchor(a), 0).origin.is_equal_approx(centre))
	a.flush_meshing()
	_check("and not as blocks", is_equal_approx(_mesh_top(a), 1.0), str(_mesh_top(a)))
	var port := _body(Blocks.TRADE_PORT)
	var mp := MountSystem.attach(port)
	port.flush_meshing()
	var hidden := mp.hidden_cells()
	var lamps := 0
	for i in hidden:
		lamps += 1 if port.grid.cells[i] == Blocks.LIGHT else 0
	_check("the lamps of a trade port stay blocks, the rest is the model", mp.part_count("model%d/base" % Blocks.TRADE_PORT) == 1
		and hidden.size() == 5 * 3 * 5 - 4 and lamps == 0 and is_equal_approx(_mesh_top(port), 4.0), "%d %d %s" % [hidden.size(), lamps, _mesh_top(port)])
	a.free()
	b.free()
	port.free()


func _test_swap_on_the_socket() -> void:
	var b := _body(Blocks.TURRET)
	var ms := MountSystem.attach(b)
	var turret := "model%d/pitch" % Blocks.TURRET
	var cannon := "model%d/pitch" % Blocks.CANNON_M
	Modules.swap_anchor(b.grid, Vector3i(5, 1, 5), Blocks.CANNON_M)
	b.cells_edited.emit()
	_check("a swapped weapon shows its own model", ms.part_count(cannon) == 1 and ms.part_count(turret) == 0
		and ms.count("cannon_m") == 1 and ms.count("turret") == 0 and ms.hidden_cells().size() == 9)
	Modules.swap_anchor(b.grid, Vector3i(5, 1, 5), Blocks.FLAK_M)
	b.cells_edited.emit()
	b.flush_meshing()
	_check("swapped for one without a file it is drawn as before", ms.part_count("flak_m_base") == 1 and ms.part_count(cannon) == 0
		and ms.hidden_cells().is_empty() and is_equal_approx(_mesh_top(b), 2.0), str(_mesh_top(b)))
	b.free()


## A prop with a model is drawn from it: scaled from the 0.5 m frame, the paint in the instance's custom data.
func _test_props() -> void:
	var g := VoxelGrid.new(8, 8, 8)
	g.set_at(1, 1, 1, Blocks.PIPE)
	g.set_at(2, 1, 1, Blocks.PIPE)
	g.set_at(4, 1, 1, Blocks.GIRDER)
	g.paint[g.index(2, 1, 1)] = 3
	var b := VoxelBody.new()
	_holder.add_child(b)
	b.setup(g, 1.0, false)
	var pr := PropRenderer.attach(b)
	var mm := pr.instance_of(Blocks.PIPE).multimesh
	var mat := mm.mesh.surface_get_material(0) as ShaderMaterial
	_check("a modelled prop takes the part material", mat != null and mat.shader.resource_path == "res://src/look/part_model.gdshader"
		and (mat.get_shader_parameter("instance_paint") as float) == 1.0)
	var buf := pr.buffer_of(Blocks.PIPE)
	_check("scaled from the 0.5 m frame", is_equal_approx(Vector3(buf[0], buf[4], buf[8]).length(), 2.0), str(buf.slice(0, 12)))
	var paint := Blocks.paint_linear(3)
	_check("the paint travels in the custom data, with its flag", mm.use_custom_data and not mm.use_colors and buf[15] == 0.0
		and buf[31] == 1.0 and is_equal_approx(buf[28], paint.r) and is_equal_approx(buf[29], paint.g), str(buf.slice(28, 32)))
	var girder := pr.instance_of(Blocks.GIRDER).multimesh
	_check("a prop without a file stays as it was", girder.use_colors and not girder.use_custom_data
		and is_equal_approx(Vector3(pr.buffer_of(Blocks.GIRDER)[0], 0, 0).x, 1.0))
	b.free()


## A piece that breaks off draws its modules like the body it came from, without anyone dressing it.
func _test_split_piece() -> void:
	var g := VoxelGrid.new(16, 12, 12)
	for x in 7:
		for z in 12:
			for y in 2:
				g.set_at(x, y, z, Blocks.HULL)
	g.set_at(7, 0, 6, Blocks.HULL)  # the neck
	for x in range(8, 14):
		for z in range(3, 9):
			g.set_at(x, 0, z, Blocks.HULL)
	Modules.stamp(g, Vector3i(10, 1, 5), Blocks.REFINERY, 0)
	var b := VoxelBody.new()
	_holder.add_child(b)
	b.setup(g, 0.5, false)
	b.anchor = g.index(0, 0, 0)
	var pieces: Array[VoxelBody] = []
	b.piece_hook = func(p: VoxelBody) -> void: pieces.append(p)
	b.drop_cells(PackedInt32Array([g.index(7, 0, 6)]))
	for i in 5:
		await physics_frame
	var p: VoxelBody = pieces[0] if not pieces.is_empty() else null
	_check("a split piece draws its module from the model", p != null and p.mounts != null
		and p.mounts.part_count("model%d/base" % Blocks.REFINERY) == 1)
	_check("and has no blocks under it", p != null and is_equal_approx(_mesh_top(p), 1.0), "" if p == null else str(_mesh_top(p)))
	_check("the body it left draws it no longer", b.mounts.part_count("model%d/base" % Blocks.REFINERY) == 0)
	b.free()
	if p != null:
		p.free()


## A grid that grows moves every index: the modules stay hidden where they are.
func _test_growth() -> void:
	var b := _body(Blocks.REFINERY)
	b.place_cell(Vector3i(40, 0, 5), Blocks.HULL)  # chunks away: only the growth builds the module's chunk
	b.flush_meshing()
	_check("after the grid grew the module is still a model and no blocks", b.mounts.hidden_cells().size() == 54
		and is_equal_approx(_mesh_top(b), 1.0) and b.mounts.part_count("model%d/base" % Blocks.REFINERY) == 1,
		"%d %s" % [b.mounts.hidden_cells().size(), _mesh_top(b)])
	b.free()


## A wreck keeps its models while it crumbles; a module goes when its anchor cell does.
func _test_crumbling_wreck() -> void:
	var s := Ship.new()
	var g := VoxelGrid.new(12, 12, 12)
	for z in 12:
		for x in 12:
			g.set_at(x, 0, z, Blocks.HULL)
	Modules.stamp(g, Vector3i(2, 1, 2), Blocks.TURRET, 0)
	Modules.stamp(g, Vector3i(8, 1, 8), Blocks.TURRET, 0)
	s.setup_ship({"grid": g, "voxel_size": 0.5, "cockpit": Vector3(6, 1, 6)}, 1)
	_holder.add_child(s)
	var t := Tuning.g()
	var crumble0 := t.wreck_crumble_s
	t.wreck_crumble_s = 1000.0  # a cell a tick
	var w := Wreck.from_ship(s, 60.0, _holder)
	var base := "model%d/base" % Blocks.TURRET
	_check("a wreck draws the models", w.mounts.part_count(base) == 2 and is_equal_approx(_mesh_top(w), 1.0), str(_mesh_top(w)))
	s.free()
	w.crumble_now()
	# Only the cell dropped below goes: the random crumble takes whole modules and could reach the other turret first.
	w._next = w._order.size()
	_check("and keeps them when it starts to crumble", w.mounts != null and w.mounts.part_count(base) == 2)
	w.drop_cells(PackedInt32Array([w.grid.index(2, 1, 2)]))
	for i in 3:
		await physics_frame
	_check("a module whose anchor crumbled is gone", w.mounts != null and w.mounts.part_count(base) == 1,
		"" if w.mounts == null else str(w.mounts.part_count(base)))
	t.wreck_crumble_s = crumble0
	w.free()


## Beyond `npc_ship_visible_m` the traffic hides placeholder mounts; models stay, their cells are not in the block mesh.
func _test_far_npc_ship() -> void:
	var cam := Camera3D.new()
	_holder.add_child(cam)
	cam.current = true
	cam.position = Vector3(0, 0, Tuning.g().npc_ship_visible_m + 500.0)
	var traffic := Traffic.new()
	traffic.process_mode = Node.PROCESS_MODE_DISABLED
	_holder.add_child(traffic)
	var modelled := Ship.new()
	var g := VoxelGrid.new(12, 12, 12)
	for x in 12:
		g.set_at(x, 0, 5, Blocks.HULL)
	Modules.stamp(g, Vector3i(5, 1, 5), Blocks.TURRET, 0)
	modelled.setup_ship({"grid": g, "voxel_size": 0.5, "cockpit": Vector3(6, 1, 6)}, 1)
	_holder.add_child(modelled)
	traffic._slots.append({"ship": modelled})
	traffic._cull_mounts()
	_check("a far NPC ship keeps its models: no holes where its modules are", modelled.mounts.visible)
	modelled.free()
	traffic.free()
	cam.free()
	await process_frame


## The build mode's ghost: a module is its model, posed like on the body, and no blocks.
func _test_ghost() -> void:
	var ghost := BuildGhost.new()
	_holder.add_child(ghost)
	var builder := BuildMode.new()
	for row: Array in [[Blocks.TURRET, 0], [Blocks.TURRET, 9], [Blocks.HANGAR_S, 0], [Blocks.REFINERY, 3]]:
		var id: int = row[0]
		var rot: int = row[1]
		var g := VoxelGrid.new(16, 16, 16)
		var at := Vector3i(7, 7, 7)
		Modules.stamp(g, at, id, rot)
		var b := VoxelBody.new()
		_holder.add_child(b)
		b.setup(g, 0.5, false)
		b.position = Vector3(3.0, 1.0, -2.0)
		b.rotation = Vector3(0.0, 0.7, 0.0)
		b.force_update_transform()
		var unit := builder._unit_clip(id, rot)
		ghost.show_clip(b, unit["clip"] as VoxelClip, at + (unit["min"] as Vector3i), true)
		var shown: Array = (ghost._mount_pool[0] as Array).filter(func(n: MeshInstance3D) -> bool: return n.visible)
		var model := PartModels.get_model(id)
		var same := shown.size() == model.near.size()
		for part in model.near.size():
			if not same:
				break
			var mi := shown[part] as MeshInstance3D
			same = mi.mesh == model.mesh_of(model.near[part]) and mi.material_override != null \
				and mi.global_transform.is_equal_approx(b.global_transform * b.mounts.drawn_transform(g.index(at.x, at.y, at.z), part))
		_check("ghost of anchor %d at %d: the model, where the body would draw it" % [id, rot], same, str(shown.size()))
		var solid := ghost._cells[0]
		_check("ghost of anchor %d at %d: no blocks under it" % [id, rot], not solid.visible or solid.mesh == null)
		b.free()
	# a pasted piece of hull with a module keeps the hull's blocks
	var g := VoxelGrid.new(12, 12, 12)
	for x in range(2, 9):
		g.set_at(x, 0, 5, Blocks.HULL)
	Modules.stamp(g, Vector3i(5, 1, 5), Blocks.TURRET, 0)
	var b := VoxelBody.new()
	_holder.add_child(b)
	b.setup(g, 0.5, false)
	var clip := VoxelClip.from_region(g, Vector3i(2, 0, 4), Vector3i(8, 2, 6))
	var mesh := ghost.clip_mesh(clip)
	var top := -INF
	if mesh != null:
		for v: Vector3 in mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX] as PackedVector3Array:
			top = maxf(top, v.y)
	_check("a pasted block with a module: hull as blocks, the module not", is_equal_approx(top, 1.0), str(top))
	ghost.show_clip(b, clip, Vector3i(2, 0, 4), true)
	var pasted: Array = (ghost._mount_pool[0] as Array).filter(func(n: MeshInstance3D) -> bool: return n.visible)
	_check("and the module in it as its model", pasted.size() == PartModels.get_model(Blocks.TURRET).near.size()
		and (pasted[0] as MeshInstance3D).global_transform.is_equal_approx(
			b.global_transform * b.mounts.drawn_transform(g.index(5, 1, 5), 0)), str(pasted.size()))
	b.free()
	var p := VoxelGrid.new(4, 4, 4)
	var prop := builder._unit_clip(Blocks.PIPE, 0)
	var pb := VoxelBody.new()
	_holder.add_child(pb)
	pb.setup(p, 0.5, false)
	ghost.show_clip(pb, prop["clip"] as VoxelClip, Vector3i(1, 1, 1), true)
	var props: Array = (ghost._mount_pool[0] as Array).filter(func(n: MeshInstance3D) -> bool: return n.visible)
	_check("ghost of a prop with a model: the model, scaled like on the body", props.size() == 1
		and (props[0] as MeshInstance3D).mesh == PartModels.get_prop(Blocks.PIPE)
		and is_equal_approx((props[0] as MeshInstance3D).global_basis.x.length(), 1.0))
	pb.free()
	builder.free()
	ghost.free()


## The build panel's pictures: the model, no blocks under it, although nothing on them ever ticks.
func _test_icons() -> void:
	var holder := Node3D.new()
	_holder.add_child(holder)
	BlockIcons._fill(holder, Blocks.REFINERY, FactionKits.PLAYER, 0)
	var b := holder.get_child(0) as VoxelBody
	for i in 3:
		await physics_frame
	var blocks := 0
	for mi in b.chunk_meshes():
		blocks += 0 if mi.mesh == null else 1
	_check("an icon of a module is its model and no blocks", b.mounts.part_count("model%d/base" % Blocks.REFINERY) == 1 and blocks == 0,
		str(blocks))
	holder.free()


## The inspector's static bodies (the showroom's home station) show modules and props.
func _test_inspector_stage() -> void:
	var stage := InspectorStage.new()
	root.add_child(stage)
	var g := VoxelGrid.new(12, 12, 12)
	for x in 12:
		g.set_at(x, 0, 5, Blocks.HULL)
	Modules.stamp(g, Vector3i(5, 1, 5), Blocks.REFINERY, 0)
	g.set_at(0, 1, 5, Blocks.PIPE)
	var b := stage.spawn_static(g, 0.5, "", Transform3D.IDENTITY)
	var pr: PropRenderer = null
	for c in b.get_children():
		if c is PropRenderer:
			pr = c
	_check("a static body on the inspector stage draws the model and the prop", b.mounts != null
		and b.mounts.part_count("model%d/base" % Blocks.REFINERY) == 1 and pr != null and pr.instance_count(Blocks.PIPE) == 1)
	stage.free()
