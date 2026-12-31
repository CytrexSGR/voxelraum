class_name WorkSite
extends Node3D
## What a great work looks like and what ships run into (`GreatWorks`): the cells of its plan that stand, as `YardSite` shows
## a section, with sparks, a light and three work shuttles while a stage is welded. A picture with coarse boxes, not a
## `VoxelBody`: nothing here can be shot or mined. Meshes are built on a worker; a jump of many cells (he comes back after a
## long time, a save is loaded) is built there as a whole and appears over a few frames, never cell by cell on the main thread.
## With a ghost material it is the ghost of the finished thing (`WorkPlacer`): no box, no lamps.

## Cells per mesh chunk and edge.
const CHUNK := 16
## Cells put into the picture per frame at most.
const STEP_CELLS := 300
## More new cells than this at once are built on the worker.
const BULK_CELLS := 900
## Main thread time per frame for showing the chunks of such a build.
const APPLY_USEC := 2000
## Cells along the edge of a block of the collision boxes: an opening in a shape stays open down to this.
const SOLID := 4
## Blocks along the edge of a chunk (their bits fit one int).
const BLOCKS := 4
const LAMP_COL := Color(0.75, 0.9, 1.0)
## The corner lights of a place where nothing stands yet.
const MARK_COL := Color(1.0, 0.65, 0.2)
const LAMP_M := 2.0
const SHUTTLES := 3


## A build of many cells: the worker writes it, the main thread reads it when the task is done.
class Bulk:
	extends RefCounted
	var grid: VoxelGrid
	var count := 0
	var solid: Dictionary = {}   # chunk -> bit per block with a cell in it
	var chunks: Array[Array] = []   # [chunk, mesh arrays or []]
	var outer: Array[Vector3i] = []
	var lamps: Array[Vector3i] = []   # `outer` of the finished stages alone
	var stage := 0   # the finished stages `lamps` belongs to


var _plan: WorkShape.Plan
var _ghost_mat: Material
## True for a thing that is not being built: without lamps, sparks and shuttles.
var _bare := false
var _off := Vector3.ZERO
var _grid: VoxelGrid
var _shown := 0
var _stage := 0
var _welding := false
var _dirty: Dictionary = {}    # chunk -> true
var _solid: Dictionary = {}    # chunk -> bit per block with a cell in it
var _meshes: Dictionary = {}   # chunk -> MeshInstance3D
var _bodies: Dictionary = {}   # chunk -> StaticBody3D
var _built: Dictionary = {}    # chunk -> the blocks its body was built of
var _pending: Array[Array] = []
var _outer: Array[Vector3i] = []   # the outermost cells, -x +x -y +y -z +z
var _lamp_cells: Array[Vector3i] = []   # the lamps of `_lamp_of` finished stages
var _lamp_of := 0
var _lamp_stage := -1   # the stage the lamps in the picture show
var _results := MeshJobs.new()
var _task := -1
var _bulk: Bulk
var _lamps: MultiMeshInstance3D
var _light: OmniLight3D
var _sparks: GPUParticles3D
var _shuttles: Array[Node3D] = []
var _t := 0.0


func setup(plan: WorkShape.Plan, ghost: Material = null, bare := false) -> void:
	_plan = plan
	_ghost_mat = ghost
	_bare = bare or ghost != null
	var g := plan.grid
	_off = -Vector3(g.sx, g.sy, g.sz) * plan.voxel_size * 0.5
	if _bare:
		return
	_make_lamps()
	_make_weld()


## Where its middle is and which way it is turned.
func place(pos: Vector3, yaw: float) -> void:
	var to := Transform3D(Basis(Vector3.UP, yaw), pos)
	if not transform.is_equal_approx(to):
		transform = to
		reset_physics_interpolation()


## Each frame: `cells` of the plan's order stand, `stage` stages are finished, `welding` while the next one is welded.
func follow(cells: int, stage: int, welding: bool) -> void:
	_stage = stage
	_welding = welding
	_step(cells)
	if _bare:
		return
	_update_lamps()
	_update_weld()


func shown_cells() -> int:
	return _shown


## True once the picture shows `cells` and nothing is left to mesh.
func settled(cells: int) -> bool:
	return _shown == cells and _task < 0 and _pending.is_empty() and _dirty.is_empty()


## True while the sparks fly.
func welding() -> bool:
	return not _bare and _light.visible


## The box of the finished work in the world.
func bounds() -> AABB:
	return global_transform * AABB(_off, -_off * 2.0)


func radius() -> float:
	return _plan.radius_m


# --- the picture ---------------------------------------------------------------------------------

func _step(cells: int) -> void:
	if _task >= 0:
		if not WorkerThreadPool.is_task_completed(_task):
			return
		_wait_task()
		if _bulk != null:
			_take_bulk()
		else:
			for r in _results.take():
				var res := r["res"] as Dictionary
				_show_chunk(_key_of(r["ci"] as int), [] if res.is_empty() else res["arrays"] as Array)
		return
	if not _pending.is_empty():
		var t0 := Time.get_ticks_usec()
		while not _pending.is_empty() and Time.get_ticks_usec() - t0 < APPLY_USEC:
			var row: Array = _pending.pop_back()
			_show_chunk(row[0] as Vector3i, row[1] as Array)
		return
	if _grid == null or cells < _shown or cells - _shown > BULK_CELLS:
		_start_bulk(cells)
		return
	var budget := STEP_CELLS
	while _shown < cells and budget > 0:
		_put(_grid, _plan, _plan.order[_shown], _solid, _outer, _dirty)
		_shown += 1
		budget -= 1
	_mesh_step()


func _start_bulk(cells: int) -> void:
	_bulk = Bulk.new()
	_bulk.count = cells
	_bulk.stage = _stage
	_dirty.clear()
	var done := _plan.stage_end[_stage - 1] if _stage > 0 else 0
	Blocks.color(0)  # fills the lazy colour table before a worker reads it
	_task = WorkerThreadPool.add_task(WorkSite._build.bind(_bulk, _plan, mini(done, cells), _off,
			FactionKits.get_kit(FactionKits.PLAYER).role_layer()))


## On a worker: the grid with the first `out.count` cells of the plan and every chunk's mesh.
static func _build(out: Bulk, plan: WorkShape.Plan, done: int, off: Vector3, layers: PackedInt32Array) -> void:
	var src := plan.grid
	out.grid = VoxelGrid.new(src.sx, src.sy, src.sz)
	var dirty := {}
	for k in out.count:
		_put(out.grid, plan, plan.order[k], out.solid, out.outer, dirty)
		if k == done - 1:
			out.lamps = out.outer.duplicate()
	for key: Vector3i in out.solid:
		var lo := key * CHUNK
		var snap := MeshSnap.take(out.grid, lo.x, lo.y, lo.z, mini(lo.x + CHUNK, src.sx), mini(lo.y + CHUNK, src.sy), mini(lo.z + CHUNK, src.sz))
		var res := VoxelMesher.build_snap(snap, plan.voxel_size, off, false, layers)
		out.chunks.append([key, [] if res.is_empty() else res["arrays"] as Array])


static func _put(grid: VoxelGrid, plan: WorkShape.Plan, i: int, solid_of: Dictionary, outer: Array[Vector3i], dirty: Dictionary) -> void:
	var src := plan.grid
	var c := src.coords(i)
	grid.set_at(c.x, c.y, c.z, src.cells[i], src.shade[i], src.rot[i], src.paint[i])
	var key := c / CHUNK
	dirty[key] = true
	var block := (c - key * CHUNK) / SOLID
	solid_of[key] = (solid_of.get(key, 0) as int) | (1 << (block.x + BLOCKS * (block.y + BLOCKS * block.z)))
	if outer.is_empty():
		for k in 6:
			outer.append(c)
		return
	for axis in 3:
		if c[axis] < outer[axis * 2][axis]:
			outer[axis * 2] = c
		if c[axis] > outer[axis * 2 + 1][axis]:
			outer[axis * 2 + 1] = c


func _take_bulk() -> void:
	_grid = _bulk.grid
	_shown = _bulk.count
	_solid = _bulk.solid
	_outer = _bulk.outer
	_lamp_cells = _bulk.lamps
	_lamp_of = _bulk.stage
	_lamp_stage = -1
	_pending = _bulk.chunks
	_bulk = null
	for key: Vector3i in _meshes.keys():
		if not _solid.has(key):
			(_meshes[key] as MeshInstance3D).queue_free()
			_meshes.erase(key)
	for key: Vector3i in _bodies.keys():
		if not _solid.has(key):
			(_bodies[key] as StaticBody3D).queue_free()
			_bodies.erase(key)
			_built.erase(key)


## At most one new job to the workers per frame.
func _mesh_step() -> void:
	if _task >= 0 or _dirty.is_empty():
		return
	var key: Vector3i = _dirty.keys()[0]
	_dirty.erase(key)
	var lo := key * CHUNK
	var snap := MeshSnap.take(_grid, lo.x, lo.y, lo.z, mini(lo.x + CHUNK, _grid.sx), mini(lo.y + CHUNK, _grid.sy), mini(lo.z + CHUNK, _grid.sz))
	Blocks.color(0)
	_task = WorkerThreadPool.add_task(MeshJobs.run.bind(_results, snap, key.x + 1024 * (key.y + 1024 * key.z), 0, 1, _plan.voxel_size, _off,
			false, false, FactionKits.get_kit(FactionKits.PLAYER).role_layer()))


@warning_ignore("integer_division")
static func _key_of(ci: int) -> Vector3i:
	return Vector3i(ci % 1024, (ci / 1024) % 1024, ci / (1024 * 1024))


func _show_chunk(key: Vector3i, arrays: Array) -> void:
	var mi := _meshes.get(key) as MeshInstance3D
	if not arrays.is_empty():
		if mi == null:
			mi = MeshInstance3D.new()
			mi.material_override = _ghost_mat if _ghost_mat != null else VoxelBody._get_material(_plan.voxel_size, FactionKits.PLAYER)
			if _ghost_mat != null:
				mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			add_child(mi)
			_meshes[key] = mi
		var mesh := ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, VoxelMesher.SURFACE_FLAGS)
		mi.mesh = mesh
	elif mi != null:
		mi.mesh = null
	if _ghost_mat != null or not _solid.has(key) or (_built.get(key, 0) as int) == (_solid[key] as int):
		return
	var old := _bodies.get(key) as StaticBody3D
	if old != null:
		old.queue_free()
	_built[key] = _solid[key]
	_bodies[key] = _solid_body(key, _solid[key] as int)
	add_child(_bodies[key] as StaticBody3D)


## The boxes of one chunk, merged from its occupied blocks. A body of its own, filled before it enters the space: the
## physics server rebuilds the shape of a body that is in the space for every box added to it.
func _solid_body(key: Vector3i, mask: int) -> StaticBody3D:
	var blocks := VoxelGrid.new(BLOCKS, BLOCKS, BLOCKS)
	for k in BLOCKS * BLOCKS * BLOCKS:
		if mask & (1 << k) != 0:
			@warning_ignore("integer_division")
			blocks.set_at(k % BLOCKS, (k / BLOCKS) % BLOCKS, k / (BLOCKS * BLOCKS), Blocks.HULL)
	var boxes := VoxelMesher.boxes_snap(MeshSnap.take(blocks, 0, 0, 0, BLOCKS, BLOCKS, BLOCKS))
	var body := StaticBody3D.new()
	body.collision_layer = 1
	body.collision_mask = 0
	var side := _plan.voxel_size * SOLID
	var corner := _off + Vector3(key * CHUNK) * _plan.voxel_size
	for b in range(0, boxes.size(), 6):
		var size := Vector3(boxes[b + 3], boxes[b + 4], boxes[b + 5]) * side
		var shape := CollisionShape3D.new()
		var box := BoxShape3D.new()
		box.size = size
		shape.shape = box
		shape.position = corner + Vector3(boxes[b], boxes[b + 1], boxes[b + 2]) * side + size * 0.5
		body.add_child(shape)
	return body


func _wait_task() -> void:
	if _task >= 0:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1


## A build or a chunk still on its way is taken on a later frame, also when the site left the tree; freed, it is waited for.
func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		_wait_task()


# --- lamps and welding ----------------------------------------------------------------------------

func _make_lamps() -> void:
	var ball := SphereMesh.new()
	ball.radius = LAMP_M
	ball.height = LAMP_M * 2.0
	ball.radial_segments = 8
	ball.rings = 4
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.vertex_color_use_as_albedo = true
	ball.material = mat
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.mesh = ball
	mm.instance_count = 8
	mm.visible_instance_count = 0
	_lamps = MultiMeshInstance3D.new()
	_lamps.multimesh = mm
	_lamps.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_lamps)


## Lamps only on finished stages; before the first one, lights at the corners of the place.
func _update_lamps() -> void:
	if _lamp_stage == _stage or _grid == null:
		return
	if _stage > 0 and _lamp_of != _stage:
		if _shown != _plan.stage_end[_stage - 1]:
			return   # the stage is still coming up
		_lamp_cells = _outer.duplicate()
		_lamp_of = _stage
	_lamp_stage = _stage
	var mm := _lamps.multimesh
	var vs := _plan.voxel_size
	if _stage == 0:
		for k in 8:
			var corner := Vector3(k & 1, (k >> 1) & 1, (k >> 2) & 1)
			mm.set_instance_transform(k, Transform3D(Basis.IDENTITY, _off - _off * 2.0 * corner))
			mm.set_instance_color(k, MARK_COL * 2.0)
		mm.visible_instance_count = 8
		return
	for k in _lamp_cells.size():
		var out := Vector3.ZERO
		@warning_ignore("integer_division")
		out[k / 2] = -1.0 if k % 2 == 0 else 1.0
		mm.set_instance_transform(k, Transform3D(Basis.IDENTITY, _off + (Vector3(_lamp_cells[k]) + Vector3.ONE * 0.5) * vs + out * (vs * 0.5 + LAMP_M)))
		mm.set_instance_color(k, LAMP_COL * 2.0)
	mm.visible_instance_count = _lamp_cells.size()


func _make_weld() -> void:
	_light = YardSite.weld_light()
	_light.omni_range = 60.0
	add_child(_light)
	_sparks = YardSite.weld_sparks()
	_sparks.amount = 128
	_sparks.visibility_aabb = AABB(Vector3.ONE * -40.0, Vector3.ONE * 80.0)
	var move := _sparks.process_material as ParticleProcessMaterial
	move.initial_velocity_min = 8.0
	move.initial_velocity_max = 26.0
	move.scale_min = 3.0
	move.scale_max = 8.0
	add_child(_sparks)
	var hull := StandardMaterial3D.new()
	hull.albedo_color = Color(0.55, 0.58, 0.62)
	var flame := StandardMaterial3D.new()
	flame.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	flame.albedo_color = Color(0.6, 1.2, 2.0)
	for k in SHUTTLES:
		var shuttle := MeshInstance3D.new()
		var box := BoxMesh.new()
		box.size = Vector3(3.0, 1.6, 5.0)
		box.material = hull
		shuttle.mesh = box
		var tail := MeshInstance3D.new()
		var glow := BoxMesh.new()
		glow.size = Vector3(1.8, 0.8, 0.4)
		glow.material = flame
		tail.mesh = glow
		tail.position = Vector3(0.0, 0.0, 2.7)
		shuttle.add_child(tail)
		shuttle.visible = false
		add_child(shuttle)
		_shuttles.append(shuttle)


## Sparks, light and shuttles sit at the block laid last.
func _update_weld() -> void:
	var on := _welding and _shown > 0
	_light.visible = on
	_sparks.emitting = on
	for s in _shuttles:
		s.visible = on
	if not on:
		return
	var at := _off + (Vector3(_plan.grid.coords(_plan.order[maxi(_shown - 1, 0)])) + Vector3(0.5, 1.3, 0.5)) * _plan.voxel_size
	_sparks.position = at
	_light.position = at + Vector3(0.0, 4.0, 0.0)
	_t += get_process_delta_time()
	_light.light_energy = 3.0 + sin(_t * 37.0) * sin(_t * 11.0)
	for k in _shuttles.size():
		var a := _t * (0.35 + 0.08 * k) + k * TAU / SHUTTLES
		var p := at + Vector3(cos(a) * (18.0 + 5.0 * k), 6.0 + sin(a * 1.7 + k) * 4.0, sin(a) * (18.0 + 5.0 * k))
		_shuttles[k].position = p
		_shuttles[k].basis = Basis.looking_at(Vector3(-sin(a), 0.0, cos(a)), Vector3.UP)
