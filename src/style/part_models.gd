class_name PartModels
## Modules drawn as one finished 3D model instead of blocks (docs/plan-models.md). One table: anchor id -> model file, pivots and
## colour channels. The cells stay in the grid (placing, turning, cost, mass, collision, picking); only the drawing changes. An
## anchor without a row, or whose file is not there, is drawn as before. `MountSystem` draws the parts, instanced like all mounts.

const Surface := preload("res://src/look/surface.gd")
const DIR := "res://assets/models/"
## Design voxel size (metres) of every model and of the offsets in `TABLE`.
const DESIGN_VS := 0.5
## Camera distance to the body's hull (metres) past which a model shows its "far" mesh, and the slack of the switch.
const FAR_M := 120.0
const FAR_SLACK_M := 10.0
## Start of every part key of a model ("model16/yaw").
const PREFIX := "model"
## Material names in the GLB (prefix) in the order of the channels the shader reads from COLOR.a (channel / CHANNEL_STEPS;
## vertex colours are stored in 8 bits).
const CHANNELS: Array[String] = ["metal", "hull", "paint", "glow", "hazard", "mark", "glass"]
const CHANNEL_STEPS := 8.0
## Per anchor id. `file`: <DIR><file>.glb. `glow`: the role whose function colour the "glow" channel shines in. `budget`:
## triangles of the near objects together and of "far". `behind`: the light that shines dimly through the "glass" channel.
## Pivots, muzzles and bay mouths are not here: they are Modules.mount_pivots, muzzle and bay_mouth (`origin_of`).
const TABLE := {
	Blocks.LASER_M: {"file": "laser_m", "glow": Roles.WEAPON, "budget": Vector2i(250, 30)},
	Blocks.CANNON_S: {"file": "cannon_s", "glow": Roles.WEAPON, "budget": Vector2i(250, 30)},
	Blocks.MISSILE_S: {"file": "missile_s", "glow": Roles.CORE, "budget": Vector2i(250, 30)},
	Blocks.PD_S: {"file": "pd_s", "glow": Roles.WEAPON, "budget": Vector2i(250, 30)},
	Blocks.TURRET: {"file": "turret_m", "glow": Roles.WEAPON, "budget": Vector2i(900, 60)},
	Blocks.CANNON_M: {"file": "cannon_m", "glow": Roles.WEAPON, "budget": Vector2i(700, 60)},
	Blocks.MISSILE_M: {"file": "missile_m", "glow": Roles.CORE, "budget": Vector2i(700, 60)},
	Blocks.FLAK_M: {"file": "flak_m", "glow": Roles.WEAPON, "budget": Vector2i(700, 60)},
	Blocks.LASER_L: {"file": "laser_l", "glow": Roles.WEAPON, "budget": Vector2i(1500, 100)},
	Blocks.RAIL_L: {"file": "rail_l", "glow": Roles.FABRICATOR, "budget": Vector2i(1500, 100)},
	Blocks.TORPEDO_L: {"file": "torpedo_l", "glow": Roles.CORE, "budget": Vector2i(1500, 100)},
	Blocks.THRUSTER_M: {"file": "thruster_m", "glow": Roles.THRUSTER, "budget": Vector2i(500, 60)},
	Blocks.THRUSTER_L: {"file": "thruster_l", "glow": Roles.THRUSTER, "budget": Vector2i(900, 90)},
	Blocks.SHIELD_M: {"file": "shield_m", "glow": Roles.FABRICATOR, "budget": Vector2i(700, 60)},
	Blocks.SHIELD_L: {"file": "shield_l", "glow": Roles.FABRICATOR, "budget": Vector2i(1400, 120)},
	Blocks.HANGAR_S: {"file": "hangar_s", "glow": Roles.SHIPYARD, "budget": Vector2i(700, 60)},
	Blocks.HANGAR_M: {"file": "hangar_m", "glow": Roles.SHIPYARD, "budget": Vector2i(1200, 100)},
	Blocks.JUMP_DRIVE: {"file": "jump_drive", "glow": Roles.FABRICATOR, "budget": Vector2i(900, 80)},
	Blocks.CARGO_M: {"file": "cargo_m", "glow": Roles.LIGHT, "budget": Vector2i(500, 50)},
	Blocks.CARGO_L: {"file": "cargo_l", "glow": Roles.LIGHT, "budget": Vector2i(900, 80)},
	Blocks.STORAGE: {"file": "storage", "glow": Roles.LIGHT, "budget": Vector2i(700, 60)},
	Blocks.REFINERY: {"file": "refinery", "glow": Roles.REF_BAND, "budget": Vector2i(1500, 150)},
	Blocks.FOUNDRY: {"file": "foundry", "glow": Roles.REF_BAND, "budget": Vector2i(1200, 120)},
	Blocks.ASSEMBLER: {"file": "assembler", "glow": Roles.FABRICATOR, "budget": Vector2i(1200, 120)},
	Blocks.ELECTRONICS_FAB: {"file": "electronics_fab", "glow": Roles.FABRICATOR, "budget": Vector2i(1200, 120)},
	Blocks.MUNITIONS_WORKS: {"file": "munitions_works", "glow": Roles.CORE, "budget": Vector2i(1200, 120)},
	Blocks.GREENHOUSE: {"file": "greenhouse", "glow": Roles.LIGHT, "behind": Color(0.20, 0.55, 0.22),
		"budget": Vector2i(1500, 120)},
	Blocks.TRADE_PORT: {"file": "trade_port", "glow": Roles.LIGHT, "budget": Vector2i(2000, 200)},
	Blocks.SHIPYARD: {"file": "shipyard", "glow": Roles.LIGHT, "budget": Vector2i(1500, 150)},
}
## The small props (docs/plan-models.md, props): block id -> file and triangle budget (there is one mesh, near and far). One
## object "base" in the frame of its cell; `PropRenderer` places them.
const PROPS := {
	Blocks.PIPE: {"file": "prop_pipe", "budget": 80},
	Blocks.GIRDER: {"file": "prop_girder", "budget": 60},
	Blocks.ANTENNA: {"file": "prop_antenna", "budget": 100},
	Blocks.PANEL: {"file": "prop_panel", "budget": 30},
	Blocks.BOOM: {"file": "prop_boom", "budget": 40},
	Blocks.NEON: {"file": "prop_neon", "budget": 20},
}
## Mesh objects a GLB may hold besides "far", in the order of the mount's transforms.
const _NEAR: Array[String] = ["base", "yaw", "pitch", "door_l", "door_r"]


## One loaded model.
class Model extends RefCounted:
	var id := 0
	var row: Dictionary = {}
	var meshes: Dictionary = {}   # object name -> ArrayMesh
	var origins: Dictionary = {}  # object name -> its origin in the file (should be its pivot; tools/show_models.gd checks)
	var near: Array[String] = []  # part keys drawn close up
	var far: Array[String] = []   # and from afar (the near ones when there is no "far" object)

	func mesh_of(part_key: String) -> Mesh:
		return meshes[part_key.get_slice("/", 1)] as Mesh


## Tests and tools/show_models.gd: replaces DIR (with trailing slash) when not empty.
static var dir_override := ""

static var _models: Dictionary = {}     # "dir|id" -> Model or null
static var _ids: Dictionary = {}        # dir -> Array[int]
static var _materials: Dictionary = {}  # id * 32 + faction -> ShaderMaterial
static var _props: Dictionary = {}      # "dir|id" -> ArrayMesh or null
static var _prop_materials: Dictionary = {}  # id * 32 + faction -> ShaderMaterial


static func clear_cache() -> void:
	_models.clear()
	_ids.clear()
	_materials.clear()
	_props.clear()
	_prop_materials.clear()


static func _dir() -> String:
	return dir_override if dir_override != "" else DIR


## Anchor ids that have a model file.
static func ids() -> Array[int]:
	var dir := _dir()
	if not _ids.has(dir):
		var out: Array[int] = []
		for id: int in TABLE:
			if get_model(id) != null:
				out.append(id)
		_ids[dir] = out
	return _ids[dir] as Array[int]


## The model of anchor `id`; null without a row or a file.
static func get_model(id: int) -> Model:
	var ck := "%s|%d" % [_dir(), id]
	if not _models.has(ck):
		var model: Model = null
		if TABLE.has(id):
			model = _load(id, "%s%s.glb" % [_dir(), (TABLE[id] as Dictionary)["file"]])
		_models[ck] = model
	return _models[ck] as Model


## The mesh of prop block `id`; null without a row or a file.
static func get_prop(id: int) -> ArrayMesh:
	var ck := "%s|%d" % [_dir(), id]
	if not _props.has(ck):
		var mesh: ArrayMesh = null
		if PROPS.has(id):
			var path := "%s%s.glb" % [_dir(), (PROPS[id] as Dictionary)["file"]]
			var scene := MeshSlots.load_scene(path)
			if scene != null:
				var mi := scene.find_child("base", true, false) as MeshInstance3D
				if mi != null and mi.mesh != null:
					mesh = _bake(mi.mesh, mi.transform.basis)
				else:
					push_warning("PartModels: %s: no object base" % path)
				scene.free()
		_props[ck] = mesh
	return _props[ck] as ArrayMesh


## Where the origin of object `part` of anchor `id` belongs, in design metres from the anchor cell centre (module's frame):
## the yaw and pitch pivots, the outer edges of a hangar's bay, else the cell centre.
static func origin_of(id: int, part: String) -> Vector3:
	var pivots := Modules.mount_pivots(id)
	match part:
		"yaw":
			return pivots[0] * DESIGN_VS
		"pitch":
			return (pivots[0] + pivots[1]) * DESIGN_VS
		"door_l", "door_r":
			var side := -1.0 if part == "door_l" else 1.0
			return Modules.bay_mouth(id, 0) * DESIGN_VS + Vector3(side * door_x(id), 0.0, 0.0)
	return Vector3.ZERO


## Half width of a hangar's opening in design metres (the doors fold at its edges); 0 for everything else.
static func door_x(id: int) -> float:
	var key := Modules.mount_key(id)
	return MountMeshes.hangar_dims(key)[0] * DESIGN_VS if MountSystem.HANGAR_KEYS.has(key) else 0.0


## True when the grid holds a module that is drawn from a model.
static func has_module(g: VoxelGrid) -> bool:
	for id in ids():
		if g.cells.has(id):
			return true
	return false


## Padded indices of the anchors in `g` that are drawn from a model (a search of the grid: once per hull, not per tick).
static func anchors_in(g: VoxelGrid) -> PackedInt32Array:
	var out := PackedInt32Array()
	for id in ids():
		var i := g.cells.find(id)
		while i >= 0:
			out.append(i)
			i = g.cells.find(id, i + 1)
	return out


## Grid cells (padded indices) of the modelled modules anchored at `anchors`: the block mesh leaves them out. A cell that no
## longer holds what the module put there (destroyed, replaced) is not hidden, nor is a lamp (LIGHT), which keeps shining as a
## block. The caller knows the anchors (it draws their models), so no search of the grid runs here.
static func hidden_cells(g: VoxelGrid, anchors: PackedInt32Array) -> PackedInt32Array:
	var out := PackedInt32Array()
	for a in anchors:
		var id := g.cells[a]
		if get_model(id) == null:
			continue  # the anchor went since the caller looked
		var fill := Modules.footprint_ids(id)
		var offs := Modules.footprint(id, g.rot[a])
		var at := g.coords(a)
		for k in offs.size():
			var c := at + offs[k]
			if fill[k] != Blocks.LIGHT and g.inside(c.x, c.y, c.z) and g.cells[g.index(c.x, c.y, c.z)] == fill[k]:
				out.append(g.index(c.x, c.y, c.z))
	return out


static func _load(id: int, path: String) -> Model:
	var scene := MeshSlots.load_scene(path)
	if scene == null:
		return null
	var model := Model.new()
	model.id = id
	model.row = TABLE[id]
	for n in scene.find_children("*", "MeshInstance3D", true, false):
		var mi := n as MeshInstance3D
		var name := String(mi.name).to_lower()
		if mi.mesh == null or not (name == "far" or _NEAR.has(name)):
			push_warning("PartModels: %s: object %s is not drawn" % [path, mi.name])
			continue
		var xf := mi.transform
		var up := mi.get_parent()
		while up != scene:
			xf = (up as Node3D).transform * xf
			up = up.get_parent()
		model.meshes[name] = _bake(mi.mesh, xf.basis)
		model.origins[name] = xf.origin
	scene.free()
	for name in _NEAR:
		if model.meshes.has(name):
			model.near.append("%s%d/%s" % [PREFIX, id, name])
	if model.meshes.has("far"):
		model.far.append("%s%d/far" % [PREFIX, id])
	else:
		model.far = model.near
	return model if not model.near.is_empty() else null


## One surface from all of the object's: the tone of each material (times the vertex colour) in COLOR.rgb, its channel in
## COLOR.a, the edge distances of the look's wear in CUSTOM0. Vertices stay around the object's origin (its pivot).
static func _bake(mesh: Mesh, basis: Basis) -> ArrayMesh:
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var colours := PackedColorArray()
	var turn := basis.orthonormalized()
	for s in mesh.get_surface_count():
		var arrays := mesh.surface_get_arrays(s)
		var v: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var n: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
		var vc := PackedColorArray()
		if arrays[Mesh.ARRAY_COLOR] != null:
			vc = arrays[Mesh.ARRAY_COLOR]
		var order := PackedInt32Array()
		if arrays[Mesh.ARRAY_INDEX] != null:
			order = arrays[Mesh.ARRAY_INDEX]
		else:
			order = PackedInt32Array(range(v.size()))
		var mat := mesh.surface_get_material(s) as BaseMaterial3D
		var channel := 0
		var tone := Color(1, 1, 1)
		if mat != null:
			tone = mat.albedo_color.srgb_to_linear()
			for c in CHANNELS.size():
				if mat.resource_name.to_lower().begins_with(CHANNELS[c]):
					channel = c
		for i in order:
			verts.append(basis * v[i])
			normals.append(turn * n[i])
			var col := tone if vc.is_empty() else tone * vc[i]
			col.a = float(channel) / CHANNEL_STEPS
			colours.append(col)
	var out_arrays := []
	out_arrays.resize(Mesh.ARRAY_MAX)
	out_arrays[Mesh.ARRAY_VERTEX] = verts
	out_arrays[Mesh.ARRAY_NORMAL] = normals
	out_arrays[Mesh.ARRAY_COLOR] = colours
	out_arrays[Mesh.ARRAY_CUSTOM0] = MountMeshes.Builder.edge_custom(verts)
	var out := ArrayMesh.new()
	out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, out_arrays, [], {}, Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT)
	return out


## The material of anchor `id`'s model for kit `faction`.
static func material(id: int, faction: int) -> ShaderMaterial:
	var ck := id * 32 + faction
	if not _materials.has(ck):
		var row: Dictionary = TABLE[id]
		var kit := FactionKits.get_kit(faction)
		var m := _material(kit, row["glow"] as int, Modules.mount_key(id).begins_with("thruster"))
		m.set_shader_parameter("behind_colour", row.get("behind", Color.BLACK) as Color)
		_materials[ck] = m
	return _materials[ck] as ShaderMaterial


## The material of prop block `id`: the "paint" and "glow" channels take the instance's paint. Unpainted, the paint channel is
## the kit's hull colour (its secondary one on girders and booms) and the glow the kit's light.
static func prop_material(id: int, faction: int) -> ShaderMaterial:
	var ck := id * 32 + faction
	if not _prop_materials.has(ck):
		var kit := FactionKits.get_kit(faction)
		var m := _material(kit, Roles.LIGHT, false)
		m.set_shader_parameter("paint_colour", kit.secondary if id == Blocks.GIRDER or id == Blocks.BOOM else kit.base)
		m.set_shader_parameter("instance_paint", 1.0)
		_prop_materials[ck] = m
	return _prop_materials[ck] as ShaderMaterial


static func _material(kit: FactionKit, role: int, engine: bool) -> ShaderMaterial:
	var t := Tuning.g()
	var m := ShaderMaterial.new()
	m.shader = load("res://src/look/part_model.gdshader") as Shader
	# The "hull" channel is the kit's own hull plate, as the blocks beside the part wear it, at twice their texel density.
	Surface.dress_mesh(m, Roles.HULL, kit)
	var tint := kit.tint * t.ship_tint
	m.set_shader_parameter("albedo_tex", TileLibrary.albedo())
	m.set_shader_parameter("albedo_layer", float(kit.role_layer()[Roles.HULL]))
	m.set_shader_parameter("albedo_tint", Vector3(tint.r, tint.g, tint.b) * kit.albedo_gain * t.look_albedo_gain)
	m.set_shader_parameter("tile_m", t.tile_voxels_ship * 0.25)
	m.set_shader_parameter("hazard_colour", Roles.WARNING)
	m.set_shader_parameter("paint_colour", kit.accent)
	m.set_shader_parameter("glow_colour", Roles.GLOW_COLOUR.get(role, kit.emissive) as Color)
	var energy := t.look_emission_energy * kit.emission_energy / FactionKit.REFERENCE_ENERGY
	m.set_shader_parameter("emission_energy", kit.emission_energy if engine else clampf(1.6 * energy / 2.5, 0.8, 2.0))
	m.set_shader_parameter("glow_engine", 1.0 if engine else 0.0)
	return m
