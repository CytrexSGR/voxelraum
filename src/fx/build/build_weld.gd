extends MultiMeshInstance3D
## The light over the cells of one edit: one instance per cell, their places in a texture, so an edit of thousands of cells
## costs no script loop. A child of the edited body, in its space; BuildFeel frees it after `life` seconds.

const Feel := preload("res://src/look/feel_params.gd")
const WELD := preload("res://src/fx/build/weld.gdshader")
const DISSOLVE := preload("res://src/fx/build/dissolve.gdshader")
const _ROW := 256

enum Mode { PLACE, REMOVE, PAINT }

static var _colours: ImageTexture
static var _shapes: ImageTexture

var life := 0.0
## Whether it shows blocks leaving, and the body-local room of its cells: BuildFeel ends a wave the next edit overtakes.
var removal := false
var bounds := AABB()
var _age := 0.0
var _mat := ShaderMaterial.new()


## `centres` are body-local, the wave starts at `from` and takes `per_cell` seconds per cell, at most `wave` in all.
## `grow` (body axes) is the way the front runs over a cell, `colour` the new paint. `meshes` caches one instance set per size.
## A removal takes the `ids` and `paints` of the blocks that left, in the order of `centres`. `rots` are their piece codes:
## the blocks of a large piece are lit and break up as one.
func start(mode: Mode, centres: PackedVector3Array, cell: float, from: Vector3, per_cell: float, wave: float, grow: Vector3,
		colour: Color, meshes: Dictionary, ids := PackedByteArray(), paints := PackedByteArray(),
		rots := PackedByteArray()) -> void:
	var n := centres.size()
	multimesh = _instances(nearest_po2(n), meshes)
	removal = mode == Mode.REMOVE
	_mat.shader = DISSOLVE if removal else WELD
	var width := mini(n, _ROW)
	var height := (n + _ROW - 1) / _ROW
	_mat.set_shader_parameter("cells", _texture(centres.to_byte_array(), width, height, Image.FORMAT_RGBF, 12))
	_mat.set_shader_parameter("rots", _texture(rots.duplicate(), width, height, Image.FORMAT_R8, 1))
	_mat.set_shader_parameter("shapes", _shape_table())
	_mat.set_shader_parameter("count", n)
	_mat.set_shader_parameter("cell", cell)
	_mat.set_shader_parameter("from", from)
	_mat.set_shader_parameter("per_cell", per_cell)
	_mat.set_shader_parameter("wave_max", wave)
	if mode == Mode.REMOVE:
		_mat.set_shader_parameter("ids", _texture(ids.duplicate(), width, height, Image.FORMAT_R8, 1))
		_mat.set_shader_parameter("paints", _texture(paints.duplicate(), width, height, Image.FORMAT_R8, 1))
		_mat.set_shader_parameter("colours", _colour_table())
		_mat.set_shader_parameter("remove_time", Feel.REMOVE_TIME)
		life = wave + Feel.REMOVE_TIME
	else:
		_mat.set_shader_parameter("holo", Feel.GHOST_OK)
		var painting := mode == Mode.PAINT
		var fill := Feel.PAINT_TIME if painting else Feel.FILL_TIME
		var cool := Feel.COOL_TIME * (0.5 if painting else 1.0)
		_mat.set_shader_parameter("painting", painting)
		_mat.set_shader_parameter("paint", colour)
		_mat.set_shader_parameter("fill_time", fill)
		_mat.set_shader_parameter("cool_time", cool)
		_mat.set_shader_parameter("pop_scale", Feel.POP_SCALE)
		_mat.set_shader_parameter("grow", grow)
		_mat.set_shader_parameter("gain", clampf(sqrt(float(Feel.FULL_GLOW_CELLS) / float(n)), 0.35, 1.0))
		life = wave + fill + cool
	material_override = _mat
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	custom_aabb = AABB(Vector3.ONE * -1000.0, Vector3.ONE * 2000.0)


static func _texture(bytes: PackedByteArray, width: int, height: int, format: Image.Format, stride: int) -> ImageTexture:
	bytes.resize(width * height * stride)
	return ImageTexture.create_from_image(Image.create_from_data(width, height, false, format, bytes))


## The colour of every block id (row 0) and every paint (row 1), made once.
static func _colour_table() -> ImageTexture:
	if _colours == null:
		var img := Image.create_empty(256, 2, false, Image.FORMAT_RGBF)
		for id in Blocks.COUNT:
			img.set_pixel(id, 0, Blocks.color(id))
		for p in Blocks.PAINT.size():
			img.set_pixel(p, 1, Blocks.paint_linear(p))
		_colours = ImageTexture.create_from_image(img)
	return _colours


## By piece code: where the block sits from the middle of its piece, in blocks (RGB), and the blocks per side (A). Made once.
static func _shape_table() -> ImageTexture:
	if _shapes == null:
		var img := Image.create_empty(Pieces.MAX_CODE + 1, 1, false, Image.FORMAT_RGBAF)
		for code in Pieces.MAX_CODE + 1:
			var side := Pieces.size_of(code)
			var at := Vector3(Pieces.offset_of(code)) - Vector3.ONE * (float(side - 1) * 0.5)
			img.set_pixel(code, 0, Color(at.x, at.y, at.z, float(side)))
		_shapes = ImageTexture.create_from_image(img)
	return _shapes


## False once it has played out.
func advance(delta: float) -> bool:
	_age += delta
	_mat.set_shader_parameter("age", _age)
	return _age < life


static func _instances(size: int, meshes: Dictionary) -> MultiMesh:
	if meshes.has(size):
		return meshes[size] as MultiMesh
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	var box := BoxMesh.new()
	box.size = Vector3.ONE
	mm.mesh = box
	mm.instance_count = size
	# every instance stays where the body is, the shader moves it to its cell
	var identity := PackedFloat32Array([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0])
	while identity.size() < size * 12:
		identity.append_array(identity)
	identity.resize(size * 12)
	mm.buffer = identity
	meshes[size] = mm
	return mm
