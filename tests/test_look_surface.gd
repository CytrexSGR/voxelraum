extends SceneTree
## Surface of the look: the baked maps belong to the tiles they are named after, hull and kit meshes share one material, and
## built meshes carry their edges.
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_look_surface.gd

const Surface := preload("res://src/look/surface.gd")
const SurfaceMaps := preload("res://src/look/surface_maps.gd")
const Bake := preload("res://tools/bake_look_maps.gd")
const REBAKE := "run: tools/slot_godot.sh --headless --path . --script tools/bake_look_maps.gd"
## Mean difference per channel (of 255) the block compression may cost.
const TOLERANCE := 3.0
const SIZE_LIMIT := 15_000_000

var _failed := 0


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	PartModels.dir_override = "res://no_models/"  # checks the drawing without model files; test_part_models has the models
	_run()


func _run() -> void:
	var maps := SurfaceMaps.read(SurfaceMaps.PATH)
	_check("baked maps load", not maps.is_empty(), "%s is missing or of another version; %s" % [SurfaceMaps.PATH, REBAKE])
	if maps.is_empty():
		quit(1)
		return
	_check("maps stay below 15 MB", FileAccess.get_file_as_bytes(SurfaceMaps.PATH).size() < SIZE_LIMIT)
	_check("tiles unchanged since the bake", (maps["hash"] as PackedByteArray) == SurfaceMaps.source_hash(),
			"a tile in assets/tiles differs from the one the maps were baked from; %s" % REBAKE)
	var normal: Array = maps["normal"]
	var surface: Array = maps["surface"]
	_check("one normal and one surface map per tile layer",
			normal.size() == TileLibrary.LAYER_COUNT and surface.size() == TileLibrary.LAYER_COUNT, "%d, %d" % [normal.size(), surface.size()])
	for layer: int in [0, TileLibrary.WORLD_LAYERS + Roles.HULL, TileLibrary.WORLD_LAYERS + Roles.STORAGE, TileLibrary.LAYER_COUNT - 1]:
		var fresh := Bake.derive(layer)
		var worst := maxf(_difference(normal[layer] as Image, fresh[0]), _difference(surface[layer] as Image, fresh[1]))
		_check("layer %s matches a fresh derivation" % TileLibrary.tile_key(layer), worst < TOLERANCE,
				"mean difference %.1f of 255; %s" % [worst, REBAKE])
	var noise := maps["noise"] as Image
	_check("noise texture matches a fresh one", noise.get_data() == Bake.noise_image().get_data(), REBAKE)
	# A shader that does not compile has no uniforms; this needs no graphics card.
	for path: String in ["res://src/look/surface.gdshader", "res://src/look/surface_kit.gdshader", "res://src/style/kit_mesh.gdshader"]:
		_check("%s compiles" % path.get_file(), not (load(path) as Shader).get_shader_uniform_list().is_empty())
	_materials()
	_edges()
	await _props()
	quit(1 if _failed > 0 else 0)


## Mean absolute difference of the top level of a stored (compressed) map against the fresh RG8 one, in 1/255.
func _difference(stored: Image, fresh: Image) -> float:
	var a := stored.duplicate() as Image
	a.decompress()
	a.clear_mipmaps()
	a.convert(Image.FORMAT_RG8)
	var b := fresh.duplicate() as Image
	b.clear_mipmaps()
	var x := a.get_data()
	var y := b.get_data()
	if x.size() != y.size():
		return INF
	var sum := 0
	for i in x.size():
		sum += absi(x[i] - y[i])
	return float(sum) / float(x.size())


func _materials() -> void:
	var kit := FactionKits.get_kit(FactionKits.PLAYER)
	var mesh := kit.mesh_material(Roles.HULL) as ShaderMaterial
	_check("plain kit meshes use the plain shader", mesh.shader.resource_path == "res://src/style/kit_mesh.gdshader")
	Look.level = Look.Level.FULL
	var hull := VoxelBody._get_material(1.0, FactionKits.PLAYER)
	FactionKits.refresh_materials()
	_check("the hull material of the look has the baked maps", hull.get_shader_parameter("normal_tex") is Texture2DArray
			and (hull.get_shader_parameter("surface_tex") as Texture2DArray).get_layers() == TileLibrary.LAYER_COUNT
			and hull.get_shader_parameter("noise_tex") is Texture2D)
	_check("kit meshes switch to the look's shader", mesh.shader.resource_path == "res://src/look/surface_kit.gdshader"
			and (mesh.get_shader_parameter("normal_tex") as Texture2DArray) == (hull.get_shader_parameter("normal_tex") as Texture2DArray))
	var layer := TileLibrary.layer_of(kit.sheet, Roles.HULL)
	_check("hull and mesh take the same numbers of a role and a kit",
			(mesh.get_shader_parameter("role_surf") as Vector4) == (hull.get_shader_parameter("mat_surf") as PackedVector4Array)[layer]
			and (mesh.get_shader_parameter("roughness_offset") as float) == (hull.get_shader_parameter("roughness_offset") as float))
	var stripe := kit.prop_material(Roles.ACCENT, Roles.WARNING)
	_check("prop materials take the instance paint or a fixed one", kit.prop_material(Roles.PIPE).get_shader_parameter("paintable") as bool
			and not stripe.get_shader_parameter("paintable") as bool and stripe == kit.prop_material(Roles.ACCENT, Roles.WARNING)
			and stripe != kit.mesh_material(Roles.ACCENT))
	Look.level = Look.Level.PLAIN
	VoxelBody.refresh_materials()
	FactionKits.refresh_materials()
	_check("plain goes back to the plain shaders", hull.shader.resource_path == "res://src/voxel/voxel.gdshader"
			and mesh.shader.resource_path == "res://src/style/kit_mesh.gdshader")


## A body's props swap their materials when the look is switched.
func _props() -> void:
	var g := VoxelGrid.new(3, 3, 3)
	g.set_at(1, 0, 1, Blocks.HULL, 128)
	g.set_at(1, 1, 1, Blocks.PIPE, 128, Modules.from_face(Vector3i.UP, 0))
	var s := Station.new()
	root.add_child(s)
	s.setup_station({"grid": g, "voxel_size": 1.0})
	var props := PropRenderer.attach(s)
	await process_frame   # groups only know a node once it is in the tree
	var material := func() -> Material: return props.instance_of(Blocks.PIPE).multimesh.mesh.surface_get_material(0)
	var plain := material.call() as Material
	Look.level = Look.Level.FULL
	call_group(Look.GROUP, "look_changed")
	var look := material.call() as Material
	Look.level = Look.Level.PLAIN
	call_group(Look.GROUP, "look_changed")
	_check("props take the look's material and give it back", plain is StandardMaterial3D and look is ShaderMaterial
			and material.call() is StandardMaterial3D, "%s %s %s" % [plain, look, material.call()])
	s.queue_free()
	await process_frame


## CUSTOM0 of a built mesh: distance plus 1 to each sharp edge of the face, far (above 10) for the others.
func _edges() -> void:
	var box := MountMeshes.Builder.new()
	box.box("metal", Vector3.ZERO, Vector3(0.4, 0.6, 1.0))
	var on_edge := 0
	var smallest := INF
	var custom := _custom(box.commit())
	for i in range(0, custom.size(), 4):
		var near := 0
		for k in 4:
			near += 1 if is_equal_approx(custom[i + k], 1.0) else 0
			smallest = minf(smallest, custom[i + k])
		on_edge += 1 if near == 2 else 0
	_check("every corner of a box lies on two sharp edges", custom.size() == 36 * 4 and on_edge == 36 and smallest >= 1.0 - 1e-5,
			"%d floats, %d corners" % [custom.size(), on_edge])
	var round_side := MountMeshes.Builder.new()
	round_side.frustum("metal", Vector3.ZERO, 0.5, 0.5, 1.0, 16, "y", false)
	custom = _custom(round_side.commit())
	var rims := 0
	for i in range(0, custom.size(), 4):
		for k in 4:
			rims += 1 if custom[i + k] < 10.0 else 0
	_check("a round side has its two rims as edges and none along it", rims == 16 * 6 * 2, str(rims))
	PropMeshes.ensure_registered()
	MountMeshes.ensure_registered()
	var all := true
	for key: String in MountMeshes.KEYS + PropMeshes.KEYS:
		var m := MeshSlots.get_mesh(key, FactionKits.PLAYER) as ArrayMesh
		for i in m.get_surface_count():
			all = all and (m.surface_get_arrays(i)[Mesh.ARRAY_CUSTOM0] as PackedFloat32Array).size() \
					== 4 * (m.surface_get_arrays(i)[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
	_check("mount and prop meshes carry the edge data", all)


func _custom(m: ArrayMesh) -> PackedFloat32Array:
	return m.surface_get_arrays(0)[Mesh.ARRAY_CUSTOM0] as PackedFloat32Array
