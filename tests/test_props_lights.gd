extends SceneTree
const TimingCalib := preload("res://tests/timing_calib.gd")
## Props and lights on the hull (docs/plan-build-2.md, P6, acceptance A12): prop instance counts follow
## placement, removal and damage; props are meshes with paint as instance colour; LIGHT blocks are
## clustered and never more than `light_omni_max` real OmniLight3Ds sit on the nearest clusters.
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_props_lights.gd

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
	PartModels.dir_override = "res://no_models/"  # checks the drawing without model files; test_part_models has the models
	await process_frame
	await _run()


func _run() -> void:
	VoxelBody.async_meshing = false
	_holder = Node3D.new()
	root.add_child(_holder)
	await _test_props()
	_test_prop_look()
	_test_lights()
	_test_light_follow_and_edits()
	_holder.queue_free()
	VoxelBody.async_meshing = true
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _body(g: VoxelGrid, vs := 1.0, faction := FactionKits.PLAYER) -> VoxelBody:
	var b := VoxelBody.new()
	_holder.add_child(b)
	b.faction = faction
	b.setup(g, vs, false)
	return b


func _plate(w: int, h: int, d: int) -> VoxelGrid:
	var g := VoxelGrid.new(w, h, d)
	for z in d:
		for x in w:
			g.set_at(x, 0, z, Blocks.HULL)
	return g


func _place(b: VoxelBody, cells: Array[Vector3i], id: int, rot := 0, paint := 0) -> void:
	var ids := PackedByteArray()
	var rots := PackedByteArray()
	var paints := PackedByteArray()
	for c in cells:
		ids.append(id)
		rots.append(rot)
		paints.append(paint)
	b.place_cells(cells, ids, rots, paints)


# --- props -------------------------------------------------------------------------------

func _test_props() -> void:
	var b := _body(_plate(16, 6, 16), 1.0)
	var pr := PropRenderer.attach(b)
	_check("attach is idempotent", PropRenderer.attach(b) == pr and pr.get_parent() == b)
	_check("no props, no instances", pr.total_instances() == 0 and pr.instance_of(Blocks.PIPE) == null)
	var pipes: Array[Vector3i] = []
	for i in 10:
		pipes.append(Vector3i(2 + i, 1, 2))
	_place(b, pipes, Blocks.PIPE)
	var ants: Array[Vector3i] = [Vector3i(3, 1, 8), Vector3i(5, 1, 8), Vector3i(7, 1, 8)]
	_place(b, ants, Blocks.ANTENNA)
	_check("instance counts follow placement", pr.instance_count(Blocks.PIPE) == 10 and pr.instance_count(Blocks.ANTENNA) == 3
		and pr.instance_count(Blocks.GIRDER) == 0 and pr.total_instances() == 13,
		"pipe %d antenna %d" % [pr.instance_count(Blocks.PIPE), pr.instance_count(Blocks.ANTENNA)])
	_check("one MultiMeshInstance3D per kind present", pr.instance_of(Blocks.PIPE) != null and pr.instance_of(Blocks.ANTENNA) != null
		and pr.instance_of(Blocks.PANEL) == null)
	_check("props fade out at prop_visibility_end", pr.instance_of(Blocks.PIPE).visibility_range_end == Tuning.g().prop_visibility_end)
	b.remove_cell(Vector3i(4, 1, 2) + Vector3i(0, 0, 0))
	_check("instance counts follow removal", pr.instance_count(Blocks.PIPE) == 9, str(pr.instance_count(Blocks.PIPE)))
	# damage: a blast over the antennas
	var centre := b.cell_center_world(Vector3i(5, 1, 8))
	b.damage_sphere(centre, 2.6, 100000.0, 1.0, 1.0)
	await physics_frame
	await physics_frame
	await physics_frame
	_check("instance counts follow damage", pr.instance_count(Blocks.ANTENNA) < 3 and pr.instance_count(Blocks.PIPE) == 9,
		"antenna %d" % pr.instance_count(Blocks.ANTENNA))
	# grow: place beyond the grid keeps the transforms right
	var far: Array[Vector3i] = [Vector3i(-4, 1, 3)]
	_place(b, far, Blocks.GIRDER)
	_check("a growth keeps counts and adds the new kind", pr.instance_count(Blocks.GIRDER) == 1 and pr.instance_count(Blocks.PIPE) == 9)
	var buf := pr.buffer_of(Blocks.GIRDER)
	var o := Vector3(buf[3], buf[7], buf[11])
	var expect := b.to_local(b.cell_center_world(b.world_to_cell(b.to_global(o))))
	_check("transform sits at the cell centre after the growth", o.distance_to(expect) < 1e-4 and b.cell_center_world(b.world_to_cell(b.to_global(o))).distance_to(b.to_global(o)) < 1e-4)
	var bn: Array[Vector3i] = [Vector3i(2, 1, 12), Vector3i(3, 1, 12)]
	_place(b, bn, Blocks.BOOM)
	var nn: Array[Vector3i] = [Vector3i(8, 1, 12)]
	_place(b, nn, Blocks.NEON)
	_check("BOOM and NEON get instances", pr.instance_count(Blocks.BOOM) == 2 and pr.instance_count(Blocks.NEON) == 1,
		"boom %d neon %d" % [pr.instance_count(Blocks.BOOM), pr.instance_count(Blocks.NEON)])
	b.queue_free()


func _test_prop_look() -> void:
	var b := _body(_plate(10, 6, 10), 0.5)
	var pr := PropRenderer.attach(b)
	var rot := Modules.from_face(Vector3i.RIGHT, 1)
	var c: Array[Vector3i] = [Vector3i(3, 1, 3)]
	_place(b, c, Blocks.PIPE, rot, 0)
	_place(b, [Vector3i(5, 1, 3)] as Array[Vector3i], Blocks.PIPE, 0, 3)
	_place(b, [Vector3i(7, 1, 3)] as Array[Vector3i], Blocks.ANTENNA, 0, 0)
	var buf := pr.buffer_of(Blocks.PIPE)
	_check("two pipes in one buffer", buf.size() == 32)
	var bs := Basis(Vector3(buf[0], buf[4], buf[8]), Vector3(buf[1], buf[5], buf[9]), Vector3(buf[2], buf[6], buf[10]))
	var want := Modules.basis(rot)
	var close := true
	for ax in 3:
		close = close and (bs[ax] / 0.5).distance_to(want[ax]) < 1e-4
	_check("instance basis is Modules.basis(rot) scaled by the voxel size", close, str(bs))
	_check("unpainted instance: kit colour, alpha 0", buf[15] == 0.0)
	_check("painted instance: paint colour in linear, alpha 1", buf[31] == 1.0
		and absf(buf[28] - Blocks.paint_linear(3).r) < 1e-5 and absf(buf[29] - Blocks.paint_linear(3).g) < 1e-5)
	var kit := FactionKits.get_kit(FactionKits.PLAYER)
	var kc := Color(kit.base.r * kit.albedo_gain * kit.tint.r, 0, 0).srgb_to_linear()
	_check("unpainted colour is the kit base colour", absf(buf[12] - kc.r) < 1e-4, str(buf[12]))
	# props are not cubes
	var pm := pr.instance_of(Blocks.PIPE).multimesh.mesh
	var ab := pm.get_aabb()
	_check("a pipe is a slim mesh along Z, not a cube", ab.size.z > 0.95 and ab.size.x < 0.6 and ab.size.y < 0.6, str(ab.size))
	var am := pr.instance_of(Blocks.ANTENNA).multimesh.mesh
	var has_glow := false
	var src := MeshSlots.get_mesh("prop_antenna", FactionKits.PLAYER) as ArrayMesh
	for s in am.get_surface_count():
		if src.surface_get_name(s) == "glow" and am.surface_get_material(s) is ShaderMaterial:
			has_glow = true
	_check("antenna tip glows (emission shader)", has_glow)
	_check("paint reaches the metal through vertex colour", (pm.surface_get_material(0) as StandardMaterial3D).vertex_color_use_as_albedo)
	var metal_dark := true
	for s in am.get_surface_count():
		if src.surface_get_name(s) != "glow":
			var sm := am.surface_get_material(s) as StandardMaterial3D
			metal_dark = metal_dark and sm != null and not sm.emission_enabled
	_check("only the antenna tip glows, mast and dish do not", metal_dark)
	# same id, another faction: other base colour
	var pb := _body(_plate(10, 6, 10), 0.5, FactionKits.PIRATE)
	var ppr := PropRenderer.attach(pb)
	_place(pb, c, Blocks.PIPE, 0, 0)
	var pbuf := ppr.buffer_of(Blocks.PIPE)
	_check("the pirate kit colours the same prop differently", absf(pbuf[12] - buf[12]) > 0.05, "%f vs %f" % [pbuf[12], buf[12]])
	# rebuild cost with many props
	var many: Array[Vector3i] = []
	for z in 8:
		for x in 10:
			many.append(Vector3i(x, 2, z))
	var big := _body(_plate(10, 6, 10), 0.5)
	var bpr := PropRenderer.attach(big)
	_place(big, many, Blocks.GIRDER)
	bpr.rebuild()
	print("INFO rebuild of %d props: %.3f ms" % [bpr.total_instances(), bpr.last_rebuild_ms])
	_check("prop rebuild stays cheap (<= 2 ms for 80 props)", bpr.last_rebuild_ms <= TimingCalib.limit(2.0), str(bpr.last_rebuild_ms))
	b.queue_free()
	pb.queue_free()
	big.queue_free()


# --- lights ------------------------------------------------------------------------------

func _light_deck(cols: int, rows: int, spacing: int) -> VoxelBody:
	var g := VoxelGrid.new(cols * spacing + 2, 3, rows * spacing + 2)
	for z in rows * spacing + 2:
		for x in cols * spacing + 2:
			g.set_at(x, 0, z, Blocks.HULL)
	for r in rows:
		for c in cols:
			g.set_at(1 + c * spacing, 1, 1 + r * spacing, Blocks.LIGHT)
	return _body(g, 1.0)


func _test_lights() -> void:
	var cap := Tuning.g().light_omni_max
	var b := _light_deck(8, 5, 8)   # 40 LIGHT cells, 8 m apart, clusters are 6 m: 40 clusters
	var cam := Camera3D.new()
	root.add_child(cam)
	cam.global_position = Vector3(-17.3, 4.1, 9.7)
	cam.current = true
	var lm := LightManager.new()
	root.add_child(lm)
	lm.track(b)
	_check("40 LIGHT cells 8 m apart are 40 clusters", lm.candidate_count() == 40, str(lm.candidate_count()))
	lm.reassign()
	var lights := lm.active_lights()
	_check("40 light clusters keep <= light_omni_max lights", lights.size() == cap and cap == 12, str(lights.size()))
	var cells: Array[Vector3] = []
	var g := b.grid
	var i := g.cells.find(Blocks.LIGHT, 0)
	while i >= 0:
		cells.append(b.cell_center_world(g.coords(i)))
		i = g.cells.find(Blocks.LIGHT, i + 1)
	cells.sort_custom(func(a: Vector3, c: Vector3) -> bool: return a.distance_squared_to(cam.global_position) < c.distance_squared_to(cam.global_position))
	var nearest: Array[Vector3] = []
	for k in cap:
		nearest.append(cells[k])
	var on_nearest := true
	for l in lights:
		var hit := false
		for p in nearest:
			if l.global_position.distance_to(p) < 1e-3:
				hit = true
		on_nearest = on_nearest and hit
	_check("the lights sit on the nearest clusters", on_nearest)
	var props_ok := true
	for l in lights:
		props_ok = props_ok and not l.shadow_enabled and is_equal_approx(l.omni_range, Tuning.g().light_omni_range) \
			and is_equal_approx(l.light_energy, Tuning.g().light_omni_energy)
	_check("lights have no shadows and the tuned range/energy", props_ok)
	_check("unpainted lights use the kit light colour", lights[0].light_color.is_equal_approx(FactionKits.get_kit(FactionKits.PLAYER).light_colour))
	# move the camera: the set changes, the cap holds
	cam.global_position = Vector3(30.0, 3.0, 20.0)
	for k in 5:
		lm.reassign()
		_check("cap holds after reassign %d" % k, lm.active_lights().size() == cap)
	var pool_size := 0
	for ch in lm.get_children():
		if ch is OmniLight3D:
			pool_size += 1
	_check("the pool never grows past the cap", pool_size == cap, str(pool_size))
	var cells2: Array[Vector3] = cells.duplicate()
	cells2.sort_custom(func(a: Vector3, c: Vector3) -> bool: return a.distance_squared_to(cam.global_position) < c.distance_squared_to(cam.global_position))
	var ok2 := true
	for l in lm.active_lights():
		var hit := false
		for k in cap:
			if l.global_position.distance_to(cells2[k]) < 1e-3:
				hit = true
		ok2 = ok2 and hit
	_check("after the camera moved the lights are on the new nearest clusters", ok2)
	print("INFO light reassign (40 clusters): %.3f ms" % lm.last_reassign_ms)
	_check("light reassign <= 0.3 ms", lm.last_reassign_ms <= TimingCalib.limit(0.3), str(lm.last_reassign_ms))
	lm.queue_free()
	cam.queue_free()
	b.queue_free()


func _test_light_follow_and_edits() -> void:
	var g := _plate(20, 4, 20)
	for x: int in [6, 7, 8]:   # centres -3.5 .. -1.5: inside one 6 m cube
		g.set_at(x, 1, 3, Blocks.LIGHT)      # one cluster
	g.set_at(15, 1, 15, Blocks.LIGHT, 128, 0, 2)  # painted, another cluster
	var b := _body(g, 1.0)
	var cam := Camera3D.new()
	root.add_child(cam)
	cam.global_position = Vector3(0, 10, 0)
	cam.current = true
	var lm := LightManager.new()
	root.add_child(lm)
	lm.track(b)
	_check("adjacent LIGHT cells share one candidate", lm.candidate_count() == 2, str(lm.candidate_count()))
	lm.reassign()
	var lights := lm.active_lights()
	_check("two clusters, two lights", lights.size() == 2)
	var painted: OmniLight3D = null
	for l in lights:
		if l.global_position.distance_to(b.cell_center_world(Vector3i(15, 1, 15))) < 1e-3:
			painted = l
	_check("a painted light takes the paint colour", painted != null and painted.light_color.is_equal_approx(Blocks.PAINT[2]))
	var centroid_ok := false
	for l in lights:
		if l.global_position.distance_to(b.cell_center_world(Vector3i(7, 1, 3))) < 1e-3:
			centroid_ok = true
	_check("a cluster light sits at the centroid of its cells", centroid_ok)
	# the body moves: the light follows
	b.global_position = Vector3(50, 0, 0)
	lm._process(0.016)
	var follow := false
	for l in lm.active_lights():
		if l.global_position.distance_to(b.cell_center_world(Vector3i(7, 1, 3))) < 1e-3:
			follow = true
	_check("lights follow their body", follow)
	# removing the LIGHT cells drops the candidate (rebuilt on the body signal)
	b.global_position = Vector3.ZERO
	var rm: Array[Vector3i] = [Vector3i(6, 1, 3), Vector3i(7, 1, 3), Vector3i(8, 1, 3)]
	b.remove_cells(rm)
	_check("removing the cells removes the candidate", lm.candidate_count() == 1, str(lm.candidate_count()))
	lm.reassign()
	_check("and its light goes out", lm.active_lights().size() == 1)
	# a freed body with an assigned light: no error, its light goes out, other lights keep working
	var g2 := _plate(6, 4, 6)
	g2.set_at(2, 1, 2, Blocks.LIGHT)
	var b2 := _body(g2, 1.0)
	lm.track(b2)
	lm.reassign()
	var n_before := lm.active_lights().size()
	b2.free()
	lm._process(0.016)
	lm._process(0.016)
	_check("freeing a lit body turns its light off", lm.active_lights().size() == n_before - 1, str(n_before))
	lm.reassign()
	_check("reassign survives a freed body", lm.active_lights().size() == 1 and lm.candidate_count() == 1)
	# light_omni_max = 0 switches the lights off without errors
	var old_max := Tuning.g().light_omni_max
	Tuning.g().light_omni_max = 0
	lm.reassign()
	_check("light_omni_max 0 means no lights", lm.active_lights().size() == 0)
	Tuning.g().light_omni_max = old_max
	# a freed body drops out
	b.queue_free()
	lm.queue_free()
	cam.queue_free()
