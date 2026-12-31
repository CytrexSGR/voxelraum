extends RefCounted
## Surface of the blocks (docs/plan-look.md): edges with wear and dirt, metal, paint, glass, rock per tile role. Every knob is in this
## block; the maps (normal, cavity, paint mask) come baked from assets/look (surface_maps.gd).

const SurfaceMaps := preload("res://src/look/surface_maps.gd")

const KNOBS := {
	"bevel_strength": 1.0,
	"wear_width": 0.17,
	"wear_amount": 0.8,
	"dirt_width": 0.45,
	"dirt_amount": 1.0,
	"seam_width": 0.016,
	"normal_map_strength": 1.0,
	"window_energy": 0.8,
	"window_lit_share": 0.45,
	"canopy_coat": Color(0.62, 0.84, 0.92),
	"bare_metal": Color(0.66, 0.69, 0.73),
	"albedo_ceiling": 0.40,
}
## Window light on ships, relative to stations (a cockpit is dim).
const SHIP_WINDOW_ENERGY := 0.3

# Kinds of surface.gdshader.
const METAL := 0.0
const GLASS := 1.0
const ROCK := 2.0
const FIXTURE := 3.0
const MACHINE := 4.0

const STEEL := Color(0.91, 0.99, 1.08)
const GUN := Color(0.88, 0.97, 1.10)
const PLAIN := Color(1.0, 1.0, 1.0)

## Per role: [metal, roughness, albedo gain, tile contrast, kind, edge wear, seam, bevel width (voxels), tint, desaturation]
const DEFAULT_MAT := [0.65, 0.46, 1.25, 0.85, METAL, 0.8, 0.8, 0.085, STEEL, 0.6]
const ROLE_MAT := {
	Roles.HULL: [0.55, 0.43, 1.85, 0.55, METAL, 0.85, 0.9, 0.09, STEEL, 0.85],
	Roles.PLATE: [0.55, 0.46, 1.7, 0.7, METAL, 0.85, 0.8, 0.09, STEEL, 0.8],
	Roles.STATION_HULL: [0.5, 0.48, 1.6, 0.68, METAL, 0.9, 0.6, 0.08, GUN, 0.85],
	Roles.ARMOR: [0.5, 0.52, 2.6, 0.75, METAL, 0.9, 0.9, 0.11, GUN, 0.8],
	Roles.GLASS: [0.0, 0.05, 1.0, 1.0, GLASS, 0.0, 0.0, 0.08, PLAIN, 0.0],
	Roles.ACCENT: [0.55, 0.38, 1.5, 0.75, METAL, 1.0, 0.9, 0.09, STEEL, 0.7],
	Roles.LIGHT: [0.5, 0.35, 1.0, 1.0, FIXTURE, 0.5, 0.8, 0.10, PLAIN, 0.2],
	Roles.CORE: [0.75, 0.40, 1.2, 1.0, FIXTURE, 0.6, 0.8, 0.09, PLAIN, 0.3],
	Roles.PIPE: [0.8, 0.36, 1.3, 1.0, FIXTURE, 0.8, 0.6, 0.09, GUN, 0.6],
	Roles.CARGO: [0.45, 0.45, 1.3, 0.35, MACHINE, 0.9, 0.7, 0.10, STEEL, 0.6],
	Roles.CARGO_SHELL: [0.55, 0.45, 1.3, 0.5, MACHINE, 0.9, 0.7, 0.10, STEEL, 0.6],
	Roles.STORAGE: [0.45, 0.45, 1.3, 0.35, MACHINE, 0.9, 0.7, 0.10, STEEL, 0.6],
	Roles.REFINERY: [0.65, 0.42, 1.4, 1.0, MACHINE, 0.9, 0.7, 0.10, GUN, 0.6],
	Roles.REF_BAND: [0.6, 0.42, 1.3, 1.0, MACHINE, 0.8, 0.7, 0.10, GUN, 0.5],
	Roles.FABRICATOR: [0.6, 0.38, 1.3, 1.0, MACHINE, 0.8, 0.7, 0.10, STEEL, 0.5],
	Roles.SHIPYARD: [0.6, 0.42, 1.3, 1.0, MACHINE, 0.9, 0.7, 0.10, STEEL, 0.5],
	Roles.TURRET_SOCKET: [0.7, 0.4, 1.3, 1.0, MACHINE, 0.9, 0.7, 0.10, GUN, 0.6],
	Roles.ROCK: [0.0, 0.93, 1.0, 1.0, ROCK, 0.0, 0.0, 0.16, PLAIN, 0.0],
	Roles.ROCK_ALT: [0.0, 0.93, 1.0, 1.0, ROCK, 0.0, 0.0, 0.16, PLAIN, 0.0],
	Roles.IRON: [0.45, 0.5, 1.15, 1.0, ROCK, 0.0, 0.0, 0.14, PLAIN, 0.0],
	Roles.CRYSTAL_ORE: [0.2, 0.14, 1.1, 1.0, ROCK, 0.0, 0.0, 0.14, PLAIN, 0.0],
	Roles.SCORCHED: [0.3, 0.7, 1.0, 1.0, ROCK, 0.0, 0.0, 0.12, PLAIN, 0.0],
	Roles.MOLTEN: [0.0, 0.6, 1.0, 1.0, ROCK, 0.0, 0.0, 0.12, PLAIN, 0.0],
	Roles.TITANIUM_ORE: [0.6, 0.35, 1.2, 1.0, ROCK, 0.0, 0.0, 0.14, PLAIN, 0.0],
	Roles.IRIDIUM_ORE: [0.7, 0.28, 1.2, 1.0, ROCK, 0.0, 0.0, 0.14, PLAIN, 0.0],
}

static var _normal: Texture2DArray
static var _surface: Texture2DArray
static var _noise: ImageTexture
static var _shader: Shader


## Turns the plain voxel material `m` of (voxel size, kit) into the machined-metal one.
static func dress(m: ShaderMaterial, vs: float, kit_id: int) -> void:
	if _shader == null:
		_shader = load("res://src/look/surface.gdshader") as Shader
	var kit := FactionKits.get_kit(kit_id)
	m.shader = _shader
	set_maps(m)
	m.set_shader_parameter("voxel_size", vs)
	var ship := vs < 0.9
	m.set_shader_parameter("canopy", ship)
	m.set_shader_parameter("big", vs >= 0.99)
	_set_knobs(m, kit)
	if ship:
		m.set_shader_parameter("window_energy", (KNOBS["window_energy"] as float) * SHIP_WINDOW_ENERGY)
	var surf := PackedVector4Array()
	var edge := PackedVector4Array()
	var tint := PackedVector4Array()
	surf.resize(VoxelBody.GLOW_SLOTS)
	edge.resize(VoxelBody.GLOW_SLOTS)
	tint.resize(VoxelBody.GLOW_SLOTS)
	for layer in TileLibrary.LAYER_COUNT:
		var role := TileLibrary.role_of_layer(layer)
		surf[layer] = _surf_of(role)
		edge[layer] = _edge_of(role)
		tint[layer] = _tint_of(role)
	m.set_shader_parameter("mat_surf", surf)
	m.set_shader_parameter("mat_edge", edge)
	m.set_shader_parameter("mat_tint", tint)


## The same surface for a kit mesh of `role` (surface_kit.gdshader): turrets, pipes and thrusters are of one material with the hull.
static func dress_mesh(m: ShaderMaterial, role: int, kit: FactionKit) -> void:
	set_maps(m)
	_set_knobs(m, kit)
	m.set_shader_parameter("role_surf", _surf_of(role))
	m.set_shader_parameter("role_edge", _edge_of(role))
	m.set_shader_parameter("role_tint", _tint_of(role))
	m.set_shader_parameter("lift", 1.0 if role == Roles.ANTENNA or role == Roles.GIRDER else 0.0)


static func _set_knobs(m: ShaderMaterial, kit: FactionKit) -> void:
	m.set_shader_parameter("roughness_offset", kit.roughness_offset())
	for k: String in KNOBS:
		m.set_shader_parameter(k, KNOBS[k])


static func _surf_of(role: int) -> Vector4:
	var p: Array = ROLE_MAT.get(role, DEFAULT_MAT)
	return Vector4(p[0] as float, p[1] as float, p[2] as float, p[3] as float)


static func _edge_of(role: int) -> Vector4:
	var p: Array = ROLE_MAT.get(role, DEFAULT_MAT)
	return Vector4(p[4] as float, p[5] as float, p[6] as float, p[7] as float)


static func _tint_of(role: int) -> Vector4:
	var p: Array = ROLE_MAT.get(role, DEFAULT_MAT)
	var c := p[8] as Color
	return Vector4(c.r, c.g, c.b, p[9] as float)


## Hands the baked maps to a material (samplers normal_tex, surface_tex, noise_tex); the first call loads them.
static func set_maps(m: ShaderMaterial) -> void:
	if _noise == null:
		_load_maps()
	m.set_shader_parameter("normal_tex", _normal)
	m.set_shader_parameter("surface_tex", _surface)
	m.set_shader_parameter("noise_tex", _noise)


static func _load_maps() -> void:
	var maps := SurfaceMaps.read(SurfaceMaps.PATH)
	if maps.is_empty():
		push_error("Surface: no baked maps at %s (tools/bake_look_maps.gd)" % SurfaceMaps.PATH)
		return
	var normal: Array[Image] = []
	normal.assign(maps["normal"] as Array)
	var surface: Array[Image] = []
	surface.assign(maps["surface"] as Array)
	_normal = Texture2DArray.new()
	_normal.create_from_images(normal)
	_surface = Texture2DArray.new()
	_surface.create_from_images(surface)
	_noise = ImageTexture.create_from_image(maps["noise"] as Image)
