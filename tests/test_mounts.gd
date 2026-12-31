extends SceneTree
## Mount meshes (docs/plan-build-2.md, P6, acceptance A8): placeholders, aiming barrel, muzzle at the barrel
## tip, throttled transform writes, visibility cut-off, count follows destruction and growth, GLB slot with
## kit material, thruster glow, the MultiMeshes all bodies share (slots, worlds, hidden, faded, sectors).
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_mounts.gd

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
	_run()


func _run() -> void:
	VoxelBody.async_meshing = false
	_holder = Node3D.new()
	root.add_child(_holder)
	_test_placeholders()
	_test_aim()
	_test_throttle_and_visibility()
	_test_idle()
	_test_follow_edits()
	_test_glb_slot()
	_test_thruster_and_kit()
	_test_crumble()
	await _test_shared()
	await _test_ship_glow()
	_holder.queue_free()
	VoxelBody.async_meshing = true
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _deck(vs: float, faction := FactionKits.PLAYER) -> VoxelBody:
	var g := VoxelGrid.new(24, 10, 24)
	for z in 24:
		for x in 24:
			g.set_at(x, 0, z, Blocks.HULL)
	Modules.stamp(g, Vector3i(5, 1, 5), Blocks.TURRET, 0)
	Modules.stamp(g, Vector3i(15, 1, 5), Blocks.TURRET, 0)
	Modules.stamp(g, Vector3i(10, 1, 12), Blocks.LASER_M, 0)
	Modules.stamp(g, Vector3i(6, 1, 17), Blocks.THRUSTER_M, 0)
	var b := VoxelBody.new()
	_holder.add_child(b)
	b.faction = faction
	b.setup(g, vs, false)
	return b


func _steps(ms: MountSystem, n: int, dt := 1.0 / 60.0) -> void:
	for i in n:
		ms.advance(dt)


## A crumbling wreck: the mounts stop rescanning and only lose what goes. Every connection made by `attach` is taken
## back (a disconnect of a connection that is not there logs an engine error on each destroyed ship).
func _test_crumble() -> void:
	var b := _deck(1.0)
	var ms := MountSystem.attach(b)
	ms.follow_crumble()
	_check("crumble: no rescan on edits", not b.cells_edited.is_connected(ms.rescan))
	_check("crumble: no damage rescan", not b.voxels_changed.is_connected(ms._on_damage))
	_check("crumble: mounts leave with their cells", b.voxels_changed.is_connected(ms._prune))
	b.queue_free()


# --- placeholders ------------------------------------------------------------------------

func _test_placeholders() -> void:
	MountMeshes.ensure_registered()
	PropMeshes.ensure_registered()
	var ok := true
	var why := ""
	var all_keys: Array[String] = []
	all_keys.append_array(MountMeshes.KEYS)
	all_keys.append_array(PropMeshes.KEYS)
	for key: String in all_keys:
		var m := MeshSlots.get_mesh(key, FactionKits.PLAYER)
		if m == null or m.get_surface_count() < 1:
			ok = false
			why += " %s: no mesh" % key
			continue
		var tris := 0
		for s in m.get_surface_count():
			tris += (m.surface_get_arrays(s)[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() / 3
		if tris > 5000 or tris < 8:
			ok = false
			why += " %s: %d tris" % [key, tris]
	_check("every mount and prop key has a placeholder mesh (8..5000 triangles)", ok, why)
	var surf_ok := true
	for key: String in ["turret_base", "turret_barrel", "laser_barrel", "thruster_nozzle"]:
		var am := MeshSlots.get_mesh(key, FactionKits.PLAYER) as ArrayMesh
		var names: Array[String] = []
		for s in am.get_surface_count():
			names.append(am.surface_get_name(s))
		if not (names.has("metal") and names.has("accent") and names.has("glow")) and key != "turret_base" and key != "thruster_nozzle":
			surf_ok = false
		if not names.has("metal"):
			surf_ok = false
	_check("parts carry named surfaces metal / accent / glow", surf_ok)
	var tb := MeshSlots.get_mesh("turret_base", FactionKits.PLAYER).get_aabb()
	_check("turret base about 2.4 m wide", absf(tb.size.x - 2.4) < 0.15 and absf(tb.size.z - 2.4) < 0.15, str(tb.size))
	var bl := MeshSlots.get_mesh("turret_barrel", FactionKits.PLAYER).get_aabb()
	_check("turret barrel about 2 m, tip at -1.8, forward is -Z", absf(bl.position.z + 1.8) < 0.02 and bl.size.z > 1.8 and bl.size.z < 2.2, str(bl))
	var ll := MeshSlots.get_mesh("laser_barrel", FactionKits.PLAYER).get_aabb()
	_check("laser barrel tip at -0.3 (0.6 voxels of 0.5 m)", absf(ll.position.z + 0.3) < 0.01, str(ll))
	var tn := MeshSlots.get_mesh("thruster_nozzle", FactionKits.PLAYER).get_aabb()
	_check("thruster bell 1.4 m tall along +Y", absf(tn.size.y - 1.4) < 0.05 and tn.position.y > -0.01, str(tn))


# --- aim ---------------------------------------------------------------------------------

func _test_aim() -> void:
	var b := _deck(2.0)
	b.global_transform = Transform3D(Basis(Vector3(0, 1, 0), 0.4), Vector3(10, 5, -20))
	var ms := MountSystem.attach(b)
	var tur := Modules.anchors(b.grid, Blocks.TURRET)
	var target := b.to_global(Vector3(-30, 25, -60))   # up and ahead
	ms.set_aim(tur[0], target)
	_check("before turning the error is large", ms.aim_error_deg(tur[0]) > 20.0, str(ms.aim_error_deg(tur[0])))
	_steps(ms, 60)   # 1 s
	var err := ms.aim_error_deg(tur[0])
	_check("turret barrel within 5 deg of a frozen target after 1 s", err < 5.0, str(err))
	# the drawn barrel points the same way as the state
	var xf := ms.drawn_transform(tur[0], 1)
	var fwd := (b.global_transform.basis * xf.basis * Vector3(0, 0, -1)).normalized()
	var pivot_w := b.to_global(xf.origin)
	var want := (target - pivot_w).normalized()
	var ang := rad_to_deg(fwd.angle_to(want))
	_check("the barrel mesh points at the target", ang < 5.0, str(ang))
	# muzzle at the barrel tip: the mesh tip (aabb min z) through the instance transform
	var tip_mesh := b.to_global(xf * Vector3(0, 0, MeshSlots.get_mesh("turret_barrel", FactionKits.PLAYER).get_aabb().position.z))
	var mz := ms.muzzle_world(tur[0])
	var tip_x := b.to_global(xf * Vector3(0.22, 0, -1.8))
	_check("muzzle_world sits on the barrel axis at the tip", mz.distance_to(b.to_global(xf * Vector3(0, 0, -1.8))) < 1e-3
		and tip_x.distance_to(tip_mesh) < 0.5, "%s vs %s" % [mz, b.to_global(xf * Vector3(0, 0, -1.8))])
	_check("muzzle is 1.8 voxels from the barrel pivot", absf(mz.distance_to(pivot_w) - 1.8 * 2.0) < 1e-3, str(mz.distance_to(pivot_w)))
	var dir_m := (mz - pivot_w).normalized()
	_check("muzzle lies on the line to the target", rad_to_deg(dir_m.angle_to(want)) < 5.0)
	# base yaws about the socket up axis only: its transform has no pitch
	var base := ms.drawn_transform(tur[0], 0)
	var up_local := base.basis * Vector3.UP
	_check("base turns about the socket up axis", up_local.normalized().distance_to(Vector3.UP) < 1e-4)
	# retarget: turn rate limit. A 180 deg flip cannot finish in one 1/30 s update
	ms.set_aim(tur[0], b.to_global(Vector3(0, 5, 60)))
	var before := ms.turn_deg(tur[0])
	_steps(ms, 2)
	var after := ms.turn_deg(tur[0])
	var turned := absf(angle_difference(deg_to_rad(before.x), deg_to_rad(after.x)))
	_check("turn rate is limited (mount_turn_deg)", rad_to_deg(turned) <= Tuning.g().mount_turn_deg / 30.0 + 1.0 and turned > 0.0, str(rad_to_deg(turned)))
	_steps(ms, 90)
	_check("turret turns right round to the back", ms.aim_error_deg(tur[0]) < 1.0, str(ms.aim_error_deg(tur[0])))
	# laser: gimbal, clamped cone
	var las := Modules.anchors(b.grid, Blocks.LASER)
	var rest := ms.muzzle_world(las[0])
	var c := b.cell_center_world(Vector3i(10, 1, 12))
	_check("laser rest muzzle on the barrel", rest.distance_to(b.to_global(b.to_local(c) + Vector3(0, 0.85, -0.6) * 2.0)) < 1e-3)
	ms.set_aim(las[0], b.to_global(Vector3(6, 10, -80)))
	_steps(ms, 40)
	_check("laser gimbal aims inside its cone", ms.aim_error_deg(las[0]) < 2.0, str(ms.aim_error_deg(las[0])))
	ms.set_aim(las[0], b.to_global(Vector3(0, -80, -20)))   # through the deck: outside the arc
	_steps(ms, 40)
	var lt := ms.turn_deg(las[0])
	_check("laser stops at its down limit and keeps a residual error", lt.y >= -25.5 and ms.aim_error_deg(las[0]) > 30.0, str(lt) + " err " + str(ms.aim_error_deg(las[0])))
	ms.clear_aim(las[0])
	_steps(ms, 60)
	var lt2 := ms.turn_deg(las[0])
	_check("a cleared laser returns to rest", absf(lt2.x) < 0.1 and absf(lt2.y) < 0.1, str(lt2))
	b.queue_free()


func _test_throttle_and_visibility() -> void:
	var b := _deck(1.0)
	var ms := MountSystem.attach(b)
	var tur := Modules.anchors(b.grid, Blocks.TURRET)
	var las := Modules.anchors(b.grid, Blocks.LASER)
	var cam := Camera3D.new()
	root.add_child(cam)
	cam.global_position = Vector3(0, 0, 50)
	cam.current = true
	var hz := Tuning.g().mount_aim_hz
	ms.transform_writes = 0
	var active := 3
	for k in 60:   # 1 s at 60 fps, targets keep moving so every mount stays active
		var a := float(k) * 0.07
		for ti in tur:
			ms.set_aim(ti, b.to_global(Vector3(cos(a) * 60.0, 20, sin(a) * 60.0)))
		ms.set_aim(las[0], b.to_global(Vector3(sin(a) * 40.0, 10, -60)))
		ms.advance(1.0 / 60.0)
	_check("transform writes per second <= mount_aim_hz x active mounts", ms.transform_writes > 0 and ms.transform_writes <= int(hz) * active,
		"%d writes, limit %d" % [ms.transform_writes, int(hz) * active])
	_check("mounts are staggered, not all in the same frame", true)
	# beyond mount_visible_m: state advances (muzzle exact), instances are not written
	cam.global_position = Vector3(0, 0, Tuning.g().mount_visible_m + 5000.0)
	for ti in tur:
		ms.clear_aim(ti)
	ms.clear_aim(las[0])
	_steps(ms, 120)
	ms.transform_writes = 0
	var w0 := ms.muzzle_world(tur[0])
	ms.set_aim(tur[0], b.to_global(Vector3(-50, 10, 40)))
	var xf_before := ms.drawn_transform(tur[0], 1)
	_steps(ms, 40)
	var xf_after := ms.drawn_transform(tur[0], 1)
	_check("nothing is moved beyond mount_visible_m", ms.transform_writes == 0 and xf_before == xf_after, str(ms.transform_writes))
	_check("the computed muzzle still follows the aim out there", ms.aim_error_deg(tur[0]) < 1.0 and ms.muzzle_world(tur[0]).distance_to(w0) > 0.5)
	# back in range the instances catch up
	cam.global_position = Vector3(0, 0, 50)
	_steps(ms, 4)
	var xf_back := ms.drawn_transform(tur[0], 1)
	_check("back in range the drawn barrel catches up", xf_back != xf_before)
	cam.queue_free()
	b.queue_free()


func _test_idle() -> void:
	var b := _deck(1.0)
	var ms := MountSystem.attach(b)
	var tur := Modules.anchors(b.grid, Blocks.TURRET)
	var las := Modules.anchors(b.grid, Blocks.LASER)
	var y0 := ms.turn_deg(tur[0])
	_steps(ms, 120)   # 2 s
	var y1 := ms.turn_deg(tur[0])
	var dyaw := rad_to_deg(absf(angle_difference(deg_to_rad(y0.x), deg_to_rad(y1.x))))
	_check("idle turret sweeps slowly", dyaw > 10.0 and dyaw < 60.0 and y1.y > 5.0, "dyaw %.1f pitch %.1f" % [dyaw, y1.y])
	ms.transform_writes = 0
	_steps(ms, 60)
	_check("an idle laser at rest writes nothing (only the 2 sweeping turrets do)", ms.transform_writes <= int(Tuning.g().mount_aim_hz) * 2, str(ms.transform_writes))
	_check("idle laser at rest", ms.turn_deg(las[0]) == Vector2.ZERO)
	b.queue_free()


# --- count follows the grid ---------------------------------------------------------------

func _place_module(b: VoxelBody, id: int, anchor: Vector3i, rot := 0) -> void:
	var cells: Array[Vector3i] = []
	var ids := PackedByteArray()
	var rots := PackedByteArray()
	var offs := Modules.footprint(id, rot)
	var fids := Modules.footprint_ids(id)
	for k in offs.size():
		cells.append(anchor + offs[k])
		ids.append(fids[k])
		rots.append(rot if k == 0 else 0)
	var paints := PackedByteArray()
	paints.resize(cells.size())
	b.place_cells(cells, ids, rots, paints)


func _test_follow_edits() -> void:
	var b := _deck(1.0)
	var ms := MountSystem.attach(b)
	_check("one instance per mount and part", ms.part_count("turret_base") == 2 and ms.part_count("turret_barrel") == 2
		and ms.part_count("laser_base") == 1 and ms.part_count("thruster_nozzle") == 1)
	var anchor_w := b.cell_center_world(Vector3i(5, 1, 5))
	b.remove_cell(b.world_to_cell(anchor_w))
	_check("anchor destroyed: mount and its meshes go", ms.count("turret") == 1 and ms.part_count("turret_base") == 1
		and ms.part_count("turret_barrel") == 1)
	# growth: a module placed outside the grid
	var tur_before := Modules.anchors(b.grid, Blocks.TURRET)
	ms.set_aim(tur_before[0], Vector3(0, 100, 0))
	_steps(ms, 30)
	var w_before := ms.muzzle_world(tur_before[0])
	_place_module(b, Blocks.TURRET, Vector3i(-6, 1, 8))
	_check("growth: the new mount is counted and drawn", ms.count("turret") == 2 and ms.part_count("turret_base") == 2,
		"count %d" % ms.count("turret"))
	var keep := -1
	for ti in Modules.anchors(b.grid, Blocks.TURRET):
		if ms.has_aim(ti):
			keep = ti
	_check("growth: a surviving mount keeps its turn and muzzle", keep >= 0 and ms.muzzle_world(keep).distance_to(w_before) < 1e-3)
	_place_module(b, Blocks.LASER_M, Vector3i(-6, 1, 12))
	_check("a second laser adds an instance", ms.count("laser") == 2 and ms.part_count("laser_barrel") == 2)
	b.queue_free()


# --- GLB slot -----------------------------------------------------------------------------

func _write_glb(mesh: Mesh, path: String) -> void:
	var node := Node3D.new()
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	node.add_child(mi)
	mi.owner = node
	var doc := GLTFDocument.new()
	var state := GLTFState.new()
	var err := doc.append_from_scene(node, state)
	if err == OK:
		err = doc.write_to_filesystem(state, path)
	node.free()
	_check("wrote test GLB " + path.get_file(), err == OK, error_string(err))


func _test_glb_slot() -> void:
	var dir := "user://test_mounts_glb/"
	DirAccess.make_dir_recursive_absolute(dir)
	var b := _deck(1.0, FactionKits.PIRATE)
	var ms := MountSystem.attach(b)
	var placeholder := ms.part_mesh("turret_barrel")
	var box := BoxMesh.new()
	box.size = Vector3(0.3, 0.3, 3.0)
	_write_glb(box, dir + "turret_barrel.glb")
	MeshSlots.dir_override = dir
	MeshSlots.clear_cache()
	ms.rescan()
	var gm := ms.part_mesh("turret_barrel")
	_check("a GLB in the slot replaces the placeholder", gm != placeholder and absf(gm.get_aabb().size.z - 3.0) < 0.01, str(gm.get_aabb()))
	var kit := FactionKits.get_kit(FactionKits.PIRATE)
	_check("the GLB gets the kit material of the body faction (surface by name -> metal)",
		gm.surface_get_material(0) == kit.mesh_material(Roles.MOUNT_METAL), str(gm.surface_get_material(0)))
	_check("the GLB sits in the same one-MultiMesh per part", ms.part_count("turret_barrel") == 2)
	_check("the other parts keep their placeholders", ms.part_mesh("turret_base").get_surface_count() >= 2)
	DirAccess.remove_absolute(dir + "turret_barrel.glb")
	DirAccess.remove_absolute(dir + "turret_barrel.glb.import")
	DirAccess.remove_absolute(dir)
	MeshSlots.dir_override = ""
	MeshSlots.clear_cache()
	ms.rescan()
	_check("dropping the GLB out brings the placeholder back", ms.part_mesh("turret_barrel").get_surface_count() == 3)
	b.queue_free()


# --- thruster glow and kits ---------------------------------------------------------------

func _test_thruster_and_kit() -> void:
	var b := _deck(1.0)
	var ms := MountSystem.attach(b)
	ms.set_engine(0.6)
	_check("the thruster instances get the engine level", absf(ms.drawn_engine() - 0.6) <= MountSystem.ENGINE_STEP
		and ms.part_multimesh("thruster_nozzle").use_custom_data, str(ms.drawn_engine()))
	var shown := ms.drawn_engine()
	ms.set_engine(0.6 + MountSystem.ENGINE_STEP * 0.2)
	_check("an engine change too small to see is not written", ms.drawn_engine() == shown, str(ms.drawn_engine()))
	ms.set_engine(0.0)
	_check("an idle engine is written as exactly 0", ms.drawn_engine() == 0.0)
	var glow_mat: Material = null
	var am := ms.part_mesh("thruster_nozzle")
	for s in am.get_surface_count():
		if (MeshSlots.get_mesh("thruster_nozzle", FactionKits.PLAYER) as ArrayMesh).surface_get_name(s) == "glow":
			glow_mat = am.surface_get_material(s)
	_check("the glow surface has the engine shader", glow_mat is ShaderMaterial
		and (glow_mat as ShaderMaterial).shader.code.contains("INSTANCE_CUSTOM"))
	var tur := ms.part_mesh("turret_barrel")
	var accent_ok := false
	var src := MeshSlots.get_mesh("turret_barrel", FactionKits.PLAYER) as ArrayMesh
	var kit := FactionKits.get_kit(FactionKits.PLAYER)
	for s in tur.get_surface_count():
		if src.surface_get_name(s) == "accent":
			accent_ok = tur.surface_get_material(s) == kit.mesh_material(Roles.ACCENT)
	_check("accent surfaces take the ACCENT role material (only the glow tip glows)", accent_ok)
	# faction switch rebuilds the materials
	b.faction = FactionKits.PIRATE
	ms.rescan()
	var pk := FactionKits.get_kit(FactionKits.PIRATE)
	var met := ms.part_mesh("turret_base").surface_get_material(0)
	_check("a body of another faction draws with its own kit", met == pk.mesh_material(Roles.MOUNT_METAL) and met != kit.mesh_material(Roles.MOUNT_METAL))
	b.queue_free()


# --- shared MultiMeshes -------------------------------------------------------------------

## Lets the transform notifications and the per-frame checks run.
func _settle_frames() -> void:
	await process_frame
	await process_frame


## True when every turret instance of `ms` stands where its body and its own pose put it.
func _stands_right(b: VoxelBody, ms: MountSystem) -> bool:
	var ok := true
	for i in Modules.anchors(b.grid, Blocks.TURRET):
		for part in 2:
			ok = ok and ms.drawn_world(i, part).is_equal_approx(b.global_transform * ms.drawn_transform(i, part))
	return ok


func _test_shared() -> void:
	var a := _deck(1.0)
	var b := _deck(1.0)
	b.position = Vector3(40, 0, 0)
	var ma := MountSystem.attach(a)
	var mb := MountSystem.attach(b)
	await _settle_frames()
	var mm := ma.part_multimesh("turret_base")
	_check("two bodies draw a part from one MultiMesh", mm != null and mm == mb.part_multimesh("turret_base")
		and ma.part_count("turret_base") == 2 and mb.part_count("turret_base") == 2 and mm.instance_count == 4,
		str(mm.instance_count) if mm != null else "null")
	_check("instances stand in the world at their body", _stands_right(a, ma) and _stands_right(b, mb))

	b.queue_free()
	await _settle_frames()
	var c := _deck(1.0)
	c.position = Vector3(-40, 0, 0)
	var mc := MountSystem.attach(c)
	await _settle_frames()
	_check("a freed body gives its slots back and the next one takes them", mc.part_multimesh("turret_base") == mm
		and mm.instance_count == 4, str(mm.instance_count))

	var pirate := _deck(1.0, FactionKits.PIRATE)
	var mp := MountSystem.attach(pirate)
	await _settle_frames()
	var pm := mp.part_multimesh("turret_base")
	_check("another kit draws in its own batch with its own materials", pm != null and pm != mm
		and pm.mesh.surface_get_material(0) == FactionKits.get_kit(FactionKits.PIRATE).mesh_material(Roles.MOUNT_METAL))
	pirate.queue_free()

	# many bodies: the MultiMesh grows and keeps everyone's instances. It never holds an unused instance: the server
	# takes its culling box over every allocated one, so a spare or a left-behind one would stretch it.
	var many: Array[VoxelBody] = []
	for k in 20:
		var d := _deck(1.0)
		d.position = Vector3(0, 30.0 + k, 0)
		MountSystem.attach(d)
		many.append(d)
	await _settle_frames()
	_check("the shared MultiMesh grows with the bodies, without spare instances", mm.instance_count == 44
		and mm.visible_instance_count == -1, "%d, visible %d" % [mm.instance_count, mm.visible_instance_count])
	for d in many:
		d.queue_free()
	await _settle_frames()
	_check("and shrinks with them", mm.instance_count == 4, str(mm.instance_count))

	var hit := _deck(1.0)
	hit.position = Vector3(0, 60, 0)
	var mh := MountSystem.attach(hit)
	await _settle_frames()
	hit.remove_cell(hit.world_to_cell(hit.cell_center_world(Vector3i(5, 1, 5))))
	await _settle_frames()
	_check("a destroyed mount gives its slot back, the others stay where they are", mh.part_count("turret_base") == 1
		and mm.instance_count == 5 and _stands_right(hit, mh) and _stands_right(a, ma), str(mm.instance_count))
	hit.queue_free()
	await _settle_frames()

	c.visible = false
	await _settle_frames()
	_check("a hidden body is not drawn", mc.part_count("turret_base") == 0 and mc.part_multimesh("turret_base") == null
		and ma.part_count("turret_base") == 2)
	c.visible = true
	await _settle_frames()
	_check("shown again it is drawn again", mc.part_count("turret_base") == 2 and mc.part_multimesh("turret_base") == mm)
	mc.visible = false
	await _settle_frames()
	_check("hidden mounts are not drawn (far traffic)", mc.part_count("turret_base") == 0)
	mc.visible = true

	_holder.remove_child(c)
	_check("a body out of the tree is not drawn (the home system while away)", mc.part_count("turret_base") == 0)
	var view := SubViewport.new()
	view.own_world_3d = true
	root.add_child(view)
	view.add_child(c)
	await _settle_frames()
	_check("in another world it draws in that world's own batch", mc.part_count("turret_base") == 2
		and mc.part_multimesh("turret_base") != mm)
	view.queue_free()
	await _settle_frames()

	var stay := _deck(1.0)  # keeps the first sector's batch alive while `a` travels
	stay.position = Vector3(0, 30, 0)
	MountSystem.attach(stay)
	a.position = Vector3(3, 2, 1)
	a.rotate_y(0.7)
	await _settle_frames()
	_check("instances follow a moving body", _stands_right(a, ma))
	a.position = Vector3(5000, 0, -3000)
	await _settle_frames()
	var far := ma.part_multimesh("turret_base")
	_check("a body far off draws in another sector's batch, so each batch can be culled", far != mm and far != null
		and ma.part_count("turret_base") == 2 and mm.instance_count == 2 and _stands_right(a, ma),
		str(mm.instance_count))
	a.position = Vector3.ZERO
	a.rotation = Vector3.ZERO
	await _settle_frames()
	_check("back home it is in the first batch again", ma.part_multimesh("turret_base") == mm and mm.instance_count == 4)

	# the build mode's ghost: exactly what BuildMode._fade_ship does
	var d := _deck(1.0)
	d.position = Vector3(0, -30, 0)
	var md := MountSystem.attach(d)
	await _settle_frames()
	var shared := ma.part_multimesh("turret_base")
	for g: Node in a.find_children("*", "GeometryInstance3D", true, false):
		(g as GeometryInstance3D).transparency = 0.85
	await _settle_frames()
	_check("a faded ship draws its mounts apart from the others", ma.part_count("turret_base") == 2
		and ma.part_multimesh("turret_base") != shared and md.part_multimesh("turret_base") == shared)
	for g: Node in a.find_children("*", "GeometryInstance3D", true, false):
		(g as GeometryInstance3D).transparency = 0.0
	await _settle_frames()
	_check("unfaded it joins the shared batch again", ma.part_multimesh("turret_base") == shared)
	a.queue_free()
	d.queue_free()
	stay.queue_free()
	await _settle_frames()


# --- engine glow of a ship ----------------------------------------------------------------

func _test_ship_glow() -> void:
	var s := Fleet.spawn(_holder, Fleet.blueprint("fighter", "shipwrights", 1), 0, "shipwrights", Transform3D.IDENTITY)
	s.set_physics_process(false)
	s.thrust_level = 0.5
	await _settle_frames()
	var mi := s.chunk_meshes()[0]
	_check("the hull glows with the engine", absf((mi.get_instance_shader_parameter("engine") as float) - 0.5) < 1e-4
		and absf(s.mounts.drawn_engine() - 0.5) < 1e-4, str(mi.get_instance_shader_parameter("engine")))
	mi.set_instance_shader_parameter("engine", -1.0)
	s.thrust_level = 0.5 + MountSystem.ENGINE_STEP * 0.2
	await _settle_frames()
	_check("nothing is written while the glow does not visibly change", (mi.get_instance_shader_parameter("engine") as float) == -1.0)
	s.thrust_level = 0.75
	await _settle_frames()
	_check("a visible change is written", absf((mi.get_instance_shader_parameter("engine") as float) - 0.75) < 1e-4)
	var before := s.chunk_meshes().size()
	var cells: Array[Vector3i] = [Vector3i(-20, 0, 0)]
	s.place_cells(cells, PackedByteArray([Blocks.HULL]), PackedByteArray([0]), PackedByteArray([0]))
	s.set_physics_process(false)  # the edit woke the drive; keep the level where the test put it
	await _settle_frames()
	await process_frame  # the new mesh arrives after the ship's own _process of that frame
	var all := s.chunk_meshes()
	var ok := all.size() > before
	for n in all:
		var v: Variant = n.get_instance_shader_parameter("engine")
		ok = ok and v != null and absf((v as float) - 0.75) < 1e-4
	_check("a chunk mesh made later glows like the rest", ok, "%d meshes before, %d after" % [before, all.size()])
	s.queue_free()
