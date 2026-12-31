class_name BlockIcons
extends SubViewport
## Small pictures of the blocks and modules in the build palette: the real mesh, material, mounts and props of the target's style
## and the chosen paint, rendered once per change into one sheet (one cell per block, no reading back). Nothing without a screen.

## Pixels per picture and pictures per row of the sheet.
const CELL := 80
const COLUMNS := 4
const ROWS := 4
## Part of a cell the longest side of a module fills.
const FILL := 0.6
## Frames the sheet is drawn after a change: shaders of a new material may take one or two.
const DRAWS := 4
## Main thread time a frame gives to building pictures; the rest wait (the first mount mesh of a session takes ten
## times a plain block, a whole page of weapons dozens of milliseconds).
const BUILD_USEC := 4000

var _slots: Dictionary = {}   # block id -> cell of the sheet
var _ids: Array[int] = []
var _style: Array = []   # kit, paint and look level the pictures are made for
var _next := 0   # first cell of the sheet still to build
var _bodies: Node3D
var _cam: Camera3D
var _draws := 0


func _init() -> void:
	size = Vector2i(COLUMNS, ROWS) * CELL
	own_world_3d = true
	transparent_bg = true
	msaa_3d = Viewport.MSAA_4X
	render_target_update_mode = SubViewport.UPDATE_DISABLED


func _ready() -> void:
	_bodies = Node3D.new()
	add_child(_bodies)
	_cam = Camera3D.new()
	_cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	_cam.size = float(ROWS)
	_cam.basis = Basis.from_euler(Vector3(deg_to_rad(-28.0), deg_to_rad(35.0), 0.0))
	_cam.position = _cam.basis.z * 20.0
	_cam.current = true
	add_child(_cam)
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0, 0, 0, 0)
	var sky := Sky.new()
	sky.sky_material = ProceduralSkyMaterial.new()
	sky.radiance_size = Sky.RADIANCE_SIZE_64
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.ambient_light_energy = 0.9
	env.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
	# The world's curve and sun, so that a paint colour in the list is the one on the block.
	env.tonemap_mode = Environment.TONE_MAPPER_AGX
	env.tonemap_white = LightRig.WHITE
	env.tonemap_agx_contrast = LightRig.AGX_CONTRAST
	_cam.environment = env
	var key := DirectionalLight3D.new()
	key.light_energy = LightRig.SUN_ENERGY
	key.basis = Basis.from_euler(Vector3(deg_to_rad(-48.0), deg_to_rad(-10.0), 0.0))
	add_child(key)


## Makes the sheet show `ids` in the style `kit` and colour `paint`; does nothing when it already does. A new style
## replaces the pictures one by one, so none of them blinks.
func show_blocks(ids: Array[int], kit: int, paint: int) -> void:
	if DisplayServer.get_name() == "headless" or not is_node_ready():
		return
	var style: Array = [kit, paint, Look.level]
	if ids == _ids and style == _style:
		return
	if ids != _ids:   # other blocks: none of the old pictures may stand under their names
		_ids = ids.duplicate()
		_slots.clear()
		for c in _bodies.get_children():
			_bodies.remove_child(c)
			c.queue_free()
	_style = style
	_next = 0
	_build()


func _build() -> void:
	var started := Time.get_ticks_usec()
	while _next < _count() and Time.get_ticks_usec() - started < BUILD_USEC:
		var i := _next
		_next += 1
		var at := Vector2(float(i % COLUMNS) + 0.5 - COLUMNS * 0.5, ROWS * 0.5 - float(i / COLUMNS) - 0.5)
		var holder := Node3D.new()
		holder.position = _cam.basis.x * at.x + _cam.basis.y * at.y
		if i < _bodies.get_child_count():
			var old := _bodies.get_child(i)
			_bodies.remove_child(old)
			old.queue_free()
		_bodies.add_child(holder)
		_bodies.move_child(holder, i)
		_fill(holder, _ids[i], _style[0] as int, _style[1] as int)
		_slots[_ids[i]] = i
	_draws = DRAWS
	render_target_update_mode = SubViewport.UPDATE_ALWAYS


func _count() -> int:
	return mini(_ids.size(), COLUMNS * ROWS)


func _process(_delta: float) -> void:
	if _next < _count():
		_build()
	elif _draws > 0:
		_draws -= 1
		if _draws == 0:
			render_target_update_mode = SubViewport.UPDATE_DISABLED


## Where the picture of `id` is on the sheet; no area when there is none.
func region(id: int) -> Rect2:
	if not _slots.has(id):
		return Rect2()
	var i := _slots[id] as int
	return Rect2(Vector2(i % COLUMNS, i / COLUMNS) * CELL, Vector2(CELL, CELL))


## One block or module as a body without physics, centred in `holder` and scaled to the cell.
static func _fill(holder: Node3D, id: int, kit: int, paint: int) -> void:
	var lo := Vector3i.ZERO
	var hi := Vector3i.ZERO
	for o in Modules.footprint(id, 0):
		lo = lo.min(o)
		hi = hi.max(o)
	var g := VoxelGrid.new(hi.x - lo.x + 1, hi.y - lo.y + 1, hi.z - lo.z + 1)
	if BuildMode.is_unit(id):
		Modules.stamp(g, -lo, id, 0, paint)
	else:
		g.set_at(0, 0, 0, id, 128, 0, paint)
	var body := VoxelBody.new()
	body.process_mode = Node.PROCESS_MODE_DISABLED   # leaves the physics world, nothing ticks
	body.faction = kit
	body.freeze = true
	holder.add_child(body)
	body.setup(g, 1.0, false)
	MountSystem.attach(body)
	PropRenderer.attach(body)
	var size_cells := Vector3(hi - lo + Vector3i.ONE)
	var tall := 1.0 if Modules.mount_key(id) != "" else 0.0   # the mount stands on top of the cells
	var scale_to := FILL / maxf(maxf(size_cells.x, size_cells.y + tall), size_cells.z)
	holder.scale = Vector3.ONE * scale_to
	body.position = -(body.origin_offset + (size_cells + Vector3(0.0, tall, 0.0)) * 0.5)
