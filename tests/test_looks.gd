extends SceneTree
## Look pipeline checks (P3). Run: godot --audio-driver Dummy --headless --path . --script tests/test_looks.gd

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


func _faces_of(res: Dictionary) -> int:
	if res.is_empty():
		return 0
	var verts := (res["arrays"] as Array)[Mesh.ARRAY_VERTEX] as PackedVector3Array
	return verts.size() / 4


func _layers_of(res: Dictionary) -> PackedInt32Array:
	var out := PackedInt32Array()
	if res.is_empty():
		return out
	var tex := (res["arrays"] as Array)[Mesh.ARRAY_CUSTOM0] as PackedFloat32Array
	for i in range(2, tex.size(), 3):
		var l := roundi(tex[i])
		if not out.has(l):
			out.append(l)
	return out


func _run() -> void:
	# 152 layers load, no missing tile.
	TileLibrary.missing.clear()
	var alb := TileLibrary.albedo()
	var emi := TileLibrary.emission()
	_check("152 layers in the albedo array", alb.get_layers() == 152 and TileLibrary.LAYER_COUNT == 152, str(alb.get_layers()))
	_check("152 layers in the emission array", emi.get_layers() == 152, str(emi.get_layers()))
	_check("no missing tile", TileLibrary.missing.is_empty(), str(TileLibrary.missing))
	_check("layer_of: world 0..5, player 6..29, pirate 30..53",
		TileLibrary.layer_of("player", Roles.HULL) == 6 + Roles.HULL
		and TileLibrary.layer_of("pirate", Roles.HULL) == 30 + Roles.HULL
		and TileLibrary.layer_of("world", Roles.ROCK) == 0
		and TileLibrary.layer_of("pirate", Roles.MOLTEN) == Roles.MOLTEN - Roles.FACTION_ROLES)

	# A prop cell gets no cube faces, the neighbour's face towards it exists.
	var prop := Blocks.NEON
	_check("last block id is a prop", Blocks.is_prop(prop))
	var g := VoxelGrid.new(3, 1, 1)
	g.set_at(0, 0, 0, Blocks.HULL)
	g.set_at(1, 0, 0, prop)
	var res := VoxelMesher.build(g, 0, 0, 0, 3, 1, 1, 1.0, Vector3.ZERO, false)
	var solo := VoxelGrid.new(3, 1, 1)
	solo.set_at(0, 0, 0, Blocks.HULL)
	var res_solo := VoxelMesher.build(solo, 0, 0, 0, 3, 1, 1, 1.0, Vector3.ZERO, false)
	_check("a hull next to a prop keeps all 6 faces (face towards the prop exists)", _faces_of(res) == 6 and _faces_of(res_solo) == 6, "%d / %d" % [_faces_of(res), _faces_of(res_solo)])
	var only_prop := VoxelGrid.new(3, 1, 1)
	only_prop.set_at(1, 0, 0, prop)
	_check("a prop cell alone has no cube faces", _faces_of(VoxelMesher.build(only_prop, 0, 0, 0, 3, 1, 1, 1.0, Vector3.ZERO, false)) == 0)
	var boxes := VoxelMesher.boxes_snap(MeshSnap.take(only_prop, 0, 0, 0, 3, 1, 1))
	_check("a prop has no collider box", boxes.is_empty(), str(boxes.size()))

	# A painted HULL face carries the palette colour; unpainted is white.
	var painted_idx := 3
	var pg := VoxelGrid.new(1, 1, 1)
	pg.set_at(0, 0, 0, Blocks.HULL, 128, 0, painted_idx)
	var pres := VoxelMesher.build(pg, 0, 0, 0, 1, 1, 1, 1.0, Vector3.ZERO, false)
	var pcols := (pres["arrays"] as Array)[Mesh.ARRAY_COLOR] as PackedColorArray
	var want := Blocks.paint_linear(painted_idx)
	var paint_ok := pcols.size() > 0
	for c in pcols:
		if absf(c.r - want.r) > 0.01 or absf(c.g - want.g) > 0.01 or absf(c.b - want.b) > 0.01:
			paint_ok = false
	_check("painted HULL face: COLOR.rgb == paint colour", paint_ok, str(pcols[0]) + " vs " + str(want))
	var ug := VoxelGrid.new(1, 1, 1)
	ug.set_at(0, 0, 0, Blocks.HULL)
	var ures := VoxelMesher.build(ug, 0, 0, 0, 1, 1, 1, 1.0, Vector3.ZERO, false)
	var ucols := (ures["arrays"] as Array)[Mesh.ARRAY_COLOR] as PackedColorArray
	var white := ucols.size() > 0
	for c in ucols:
		if c.r < 0.999 or c.g < 0.999 or c.b < 0.999:
			white = false
	_check("unpainted HULL face: COLOR.rgb is white", white)

	# The same HULL id meshes to different layers per faction.
	var pl := _layers_of(VoxelMesher.build(ug, 0, 0, 0, 1, 1, 1, 1.0, Vector3.ZERO, false, FactionKits.get_kit(FactionKits.PLAYER).role_layer()))
	var pi := _layers_of(VoxelMesher.build(ug, 0, 0, 0, 1, 1, 1, 1.0, Vector3.ZERO, false, FactionKits.get_kit(FactionKits.PIRATE).role_layer()))
	var def := _layers_of(ures)
	_check("PLAYER and PIRATE mesh HULL to different layers", pl.size() == 1 and pi.size() == 1 and pl[0] != pi[0], "%s vs %s" % [pl, pi])
	_check("empty role_layer means the player kit", def == pl, "%s vs %s" % [def, pl])

	# Material per faction: glow table and distinct materials.
	var bp := VoxelBody.new()
	bp.faction = FactionKits.PLAYER
	var br := VoxelBody.new()
	br.faction = FactionKits.PIRATE
	var mp := bp._get_material(1.0, FactionKits.PLAYER) as ShaderMaterial
	var mr := br._get_material(1.0, FactionKits.PIRATE) as ShaderMaterial
	_check("material per faction is distinct", mp != null and mr != null and mp != mr)
	var gl := mp.get_shader_parameter("glow_by_layer") as PackedVector3Array
	var wl := TileLibrary.layer_of("player", Roles.WEAPON)
	var wc := (Roles.GLOW_COLOUR[Roles.WEAPON] as Color).srgb_to_linear()
	_check("glow_by_layer holds the function colour of WEAPON", gl.size() == VoxelBody.GLOW_SLOTS and TileLibrary.LAYER_COUNT <= VoxelBody.GLOW_SLOTS and absf(gl[wl].x - wc.r) < 0.01 and absf(gl[wl].y - wc.g) < 0.01, str(gl[wl]))
	bp.free()
	br.free()

	# A faction change on a settled body (processing off) must wake it so the remesh runs.
	var wg := VoxelGrid.new(3, 3, 3)
	for z in 3:
		for y in 3:
			for x in 3:
				wg.set_at(x, y, z, Blocks.HULL, 128)
	var wb := VoxelBody.new()
	root.add_child(wb)
	wb.faction = FactionKits.PLAYER
	wb.setup(wg, 1.0, false)
	wb.freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
	wb.freeze = true
	wb.flush_meshing()
	wb.set_physics_process(false)
	wb.faction = FactionKits.PIRATE
	_check("faction change wakes a settled body", wb.is_physics_processing() and wb._dirty_any,
		"processing %s dirty %s" % [wb.is_physics_processing(), wb._dirty_any])
	wb.flush_meshing()
	_check("flush after the faction change leaves it clean", not wb._dirty_any)
	wb.free()

	print("failed: ", _failed)
	quit(_failed)
