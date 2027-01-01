class_name FactionKit
extends Resource
## One faction's look: palette, material parameters, style sheet name, mesh set (docs/plan-build-2.md,
## decision 3). Data lives in data/factions/<name>.tres; `FactionKits.get_kit` loads them.

@export var id := 0
@export var display_name := ""
## "player" -> assets/tiles/player_r?c?.png; empty = use the base kit's tiles.
@export var sheet := ""
## Palette, sRGB.
@export var base := Color()
@export var secondary := Color()
@export var accent := Color()
@export var emissive := Color()
@export var light_colour := Color()
@export var albedo_gain := 1.0
## Extra albedo gain on big bodies (voxel size >= 1: stations, gates), for kits whose station tiles are very dark.
@export var big_gain := 1.0
@export var tint := Color(1, 1, 1)
@export var roughness := 0.75
@export var specular := 0.35
@export var emission_energy := 2.5
## MeshSlots prefix: res://assets/meshes/<mesh_set>/<key>.glb.
@export var mesh_set := ""
## How worn the paint of the fine skin of this kit's ships looks (voxel_skin.gdshader): 0 = factory lacquer, 1 = muted,
## speckled scrap paint. Picture only.
@export var skin_weather := 0.0
## OKLab distance for the palette check (tests/test_style.gd).
@export var palette_tolerance := 0.09

## Emission energy the kit values are relative to (Tuning.look_emission_energy default).
const REFERENCE_ENERGY := 2.5


const Surface := preload("res://src/look/surface.gd")

var _materials: Dictionary = {}
var _prop_materials: Dictionary = {}
var _role_layer := PackedInt32Array()


## Colours a tile of this faction may use: base, secondary, accent, emissive, the fixed weapon warning
## colour and neutral black/grey.
func palette() -> Array[Color]:
	return [base, secondary, accent, emissive, Roles.WARNING, Color(0.03, 0.03, 0.03), Color(0.5, 0.5, 0.5)]


## Texture2DArray layer per role (ROLE_COUNT entries) over the layer array of `TileLibrary` (`TileLibrary.LAYER_COUNT` layers): this kit's
## sheet for faction roles (player sheet where it has no tile), the world sheet for rock and ore.
func role_layer() -> PackedInt32Array:
	if _role_layer.is_empty():
		_role_layer.resize(Roles.ROLE_COUNT)
		for r in Roles.ROLE_COUNT:
			_role_layer[r] = TileLibrary.layer_of(sheet, r)
	return _role_layer


## Glow colour (linear RGB) per tile layer (TileLibrary.LAYER_COUNT entries): functional glow from
## `Roles.GLOW_COLOUR`, decorative glow (`Roles.KIT_GLOW`) in this kit's `emissive`, black elsewhere.
## The voxel shader multiplies it with the tile's greyscale emission mask.
func glow_layers() -> PackedVector3Array:
	var out := PackedVector3Array()
	out.resize(TileLibrary.LAYER_COUNT)
	for layer in TileLibrary.LAYER_COUNT:
		var c := glow_colour(TileLibrary.role_of_layer(layer))
		out[layer] = Vector3(c.r, c.g, c.b)
	return out


## Glow colour (linear) of `role` in this kit; black when the role does not glow.
func glow_colour(role: int) -> Color:
	if Roles.GLOW_COLOUR.has(role):
		return (Roles.GLOW_COLOUR[role] as Color).srgb_to_linear()
	if Roles.KIT_GLOW.has(role):
		return emissive.srgb_to_linear()
	return Color(0, 0, 0)


## Material for meshes (mounts, props, imported GLBs) of `role`: the triplanar kit shader samples this kit's
## tile of the role in object space (same texel density as the hull), tinted like the hull material, with
## the role's glow mask lit in the function colour. Thruster roles glow with the `engine` instance
## parameter (MultiMeshInstance3D.set_instance_shader_parameter). Cached per role.
func mesh_material(role: int) -> Material:
	if _materials.has(role):
		return _materials[role] as Material
	var m := _kit_material(role)
	_surface(m, role)
	_materials[role] = m
	return m


## The look's material for a prop of `role`: the instance colour is the player's paint (alpha 1 = painted);
## `paint` with alpha 1 paints it in that colour instead (hazard bands). Only with the look on.
func prop_material(role: int, paint := Color(0, 0, 0, 0)) -> ShaderMaterial:
	var key := "%d|%s" % [role, paint.to_html()]
	if _prop_materials.has(key):
		return _prop_materials[key] as ShaderMaterial
	var m := _kit_material(role)
	m.shader = load("res://src/look/surface_kit.gdshader") as Shader
	Surface.dress_mesh(m, role, self)
	m.set_shader_parameter("paintable", paint.a < 0.5)
	m.set_shader_parameter("fixed_paint", paint)
	_prop_materials[key] = m
	return m


## Roughness this kit's finish adds to the role's in the look's surface (Surface.ROLE_MAT).
func roughness_offset() -> float:
	return (roughness - 0.75) * 0.4


func _kit_material(role: int) -> ShaderMaterial:
	var t := Tuning.g()
	var m := ShaderMaterial.new()
	m.set_shader_parameter("albedo_tex", TileLibrary.albedo())
	m.set_shader_parameter("emit_tex", TileLibrary.emission())
	m.set_shader_parameter("albedo_layer", float(role_layer()[role]))
	m.set_shader_parameter("tile_m", t.tile_voxels_ship * 0.5)
	var tn := t.ship_tint
	m.set_shader_parameter("albedo_tint", Vector3(tint.r * tn.r, tint.g * tn.g, tint.b * tn.b) * albedo_gain * t.look_albedo_gain)
	var glow := glow_colour(role)
	m.set_shader_parameter("glow_colour", Vector3(glow.r, glow.g, glow.b))
	m.set_shader_parameter("emission_energy", t.look_emission_energy * emission_energy / REFERENCE_ENERGY)
	var engine_role := role == Roles.THRUSTER or role == Roles.THRUSTER_RING
	m.set_shader_parameter("glow_floor", 1.0 if engine_role else 0.0)
	m.set_shader_parameter("glow_const", 0.25 if engine_role else 1.0)
	m.set_shader_parameter("glow_engine", 0.75 if engine_role else 0.0)
	return m


## Shader and surface parameters of a mesh material at the current look level.
func _surface(m: ShaderMaterial, role: int) -> void:
	if Look.on():
		m.shader = load("res://src/look/surface_kit.gdshader") as Shader
		Surface.dress_mesh(m, role, self)
	else:
		m.shader = load("res://src/style/kit_mesh.gdshader") as Shader
		m.set_shader_parameter("roughness_value", roughness)
		m.set_shader_parameter("specular_value", specular)


func refresh_materials() -> void:
	for role: int in _materials:
		_surface(_materials[role] as ShaderMaterial, role)
