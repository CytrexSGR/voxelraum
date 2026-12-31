class_name YardSite
extends Node3D
## What a running job of the yard looks like (`YardJobs`): a ship's hull beside the station or in the dock of the ring yard,
## laid cell by cell in the job's order, or the ghost of a station section where it will stand. A picture, not a body: nothing here can be shot or mined; the box
## around a hull only keeps ships out. Meshes are built one chunk at a time on a worker, so a growing cruiser costs little.

## Cells per mesh chunk and edge.
const CHUNK := 16
## Cells put into or taken out of the picture per frame at most (a cruiser met half grown comes up over some frames).
const CELLS_PER_FRAME := 300
## Free room between the station and a hull beside it.
const GAP_M := 25.0
## Where a hull may stand, seen from the station, tried in this order: below first, traffic and docks are above and around.
const PLACES: Array[Vector3] = [Vector3(0, -1, 0), Vector3(1, -1, 0), Vector3(-1, -1, 0), Vector3(0, -1, 1), Vector3(0, -1, -1),
	Vector3(1, -1, 1), Vector3(-1, -1, -1)]
const GHOST_COL := Color(0.4, 0.8, 1.0, 0.3)
const WELD_COL := Color(1.0, 0.72, 0.35)

var _main: Main
var _job: Dictionary
var _plan: YardJobs.Plan
var _ship := false
## The picture holds the cells `_from`..`_to` of the plan's order: what is laid (ship) or still missing (section).
var _grid: VoxelGrid
var _from := 0
var _to := 0
var _lo := Vector3i.ZERO
var _hi := Vector3i.ZERO
var _dirty: Dictionary = {}    # chunk -> true
var _meshes: Dictionary = {}   # chunk -> MeshInstance3D
var _results := MeshJobs.new()
var _task := -1
var _ghost_mat: StandardMaterial3D
var _body: StaticBody3D
var _shape: CollisionShape3D
var _light: OmniLight3D
var _sparks: GPUParticles3D
var _welding := false
## Where the middle of a ship's hull is to stand (Transform3D), null for a place beside the station.
var _dock: Variant


func show_job(main: Main, job: Dictionary, plan: YardJobs.Plan, dock: Variant = null) -> void:
	_main = main
	if not is_same(job, _job) or plan != _plan or dock != _dock:
		_dock = dock
		_begin(job, plan)
	var done := int(job["done"] as float)
	var want_from := 0 if _ship else done
	var want_to := done if _ship else plan.order.size()
	var budget := CELLS_PER_FRAME
	while _to < want_to and budget > 0:
		_put(plan.order[_to], true)
		_to += 1
		budget -= 1
	while _from < want_from and _from < _to and budget > 0:
		_put(plan.order[_from], false)
		_from += 1
		budget -= 1
	_mesh_step()
	_place()
	_welding = job.get("missing", "") == "" and done < plan.order.size() and done > 0
	_update_weld(done)


func shows(job: Dictionary) -> bool:
	return is_same(job, _job)


## Blocks in the picture: laid ones of a ship, missing ones of a section.
func shown_blocks() -> int:
	return _to - _from


func welding() -> bool:
	return _welding


## World position of the middle of the finished hull or section.
func hull_centre() -> Vector3:
	var g := _plan.design
	return to_global(Vector3(g.sx, g.sy, g.sz) * _voxel() * 0.5)


func _voxel() -> float:
	return (_job["voxel_size"] as float) if _ship else _main.station.voxel_size


func _begin(job: Dictionary, plan: YardJobs.Plan) -> void:
	_wait_task()
	_results.take()
	for c in get_children():
		c.free()
	_meshes.clear()
	_dirty.clear()
	_job = job
	_plan = plan
	_ship = job["kind"] == "ship"
	var d := plan.design
	_grid = VoxelGrid.new(d.sx, d.sy, d.sz)
	_from = 0 if _ship else int(job["done"] as float)
	_to = _from
	_lo = Vector3i(d.sx, d.sy, d.sz)
	_hi = -Vector3i.ONE
	_body = null
	_shape = null
	_ghost_mat = null
	if _ship:
		_body = StaticBody3D.new()
		_body.collision_layer = 1
		_body.collision_mask = 0
		_shape = CollisionShape3D.new()
		_shape.shape = BoxShape3D.new()
		_shape.disabled = true
		_body.add_child(_shape)
		add_child(_body)
		var half := Vector3(d.sx, d.sy, d.sz) * _voxel() * 0.5
		var at := _dock as Transform3D if _dock != null else Transform3D(Basis.IDENTITY, _spot())
		global_transform = Transform3D(at.basis, at.origin - at.basis * half)
	else:
		_ghost_mat = StandardMaterial3D.new()
		_ghost_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_ghost_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		_ghost_mat.albedo_color = GHOST_COL
		_place()
	_make_weld()
	reset_physics_interpolation()


## A free place for the hull next to the station: the first of `PLACES` with no rock or ship in the way.
func _spot() -> Vector3:
	var st := _main.station
	var d := _plan.design
	var radius := 0.5 * Vector3(d.sx, d.sy, d.sz).length() * _voxel()
	var centre := st.com_world()
	var reach := 0.5 * Vector3(st.grid.sx, st.grid.sy, st.grid.sz).length() * st.voxel_size
	var dist := reach + radius + GAP_M
	var others := _main.find_children("*", "VoxelBody", true, false)
	for dir in PLACES:
		var at := centre + dir.normalized() * dist
		var clear := true
		for n in others:
			var b := n as VoxelBody
			if b == st or b.grid == null:
				continue
			var half := Vector3(b.grid.sx, b.grid.sy, b.grid.sz) * b.voxel_size * 0.5
			if b.to_global(b.origin_offset + half).distance_to(at) < half.length() + radius:
				clear = false
				break
		if clear:
			return at
	return centre + Vector3.DOWN * dist


## A section stands in the station's cells, which move in the grid as the station grows.
func _place() -> void:
	if _ship:
		return
	var st := _main.station
	var a := _job["cell"] as Array
	var cell := Vector3i(int(a[0] as float), int(a[1] as float), int(a[2] as float)) - BuildUndo.offset_of(st)
	global_transform = st.global_transform * Transform3D(Basis.IDENTITY, st.origin_offset + Vector3(cell) * st.voxel_size)


# --- the picture ---------------------------------------------------------------------------------

func _put(i: int, add: bool) -> void:
	var d := _plan.design
	var c := d.coords(i)
	if add:
		_grid.set_at(c.x, c.y, c.z, d.cells[i], d.shade[i], d.rot[i], d.paint[i])
		_lo = _lo.min(c)
		_hi = _hi.max(c)
	else:
		_grid.set_at(c.x, c.y, c.z, 0)
	_mark(c)
	if not add:   # a cell that goes bares faces of its neighbours, also across a chunk border
		for dir in YardJobs._DIRS:
			var n := c + dir
			if _grid.get_at(n.x, n.y, n.z) != 0:
				_mark(n)


func _mark(c: Vector3i) -> void:
	_dirty[c / CHUNK] = true


## At most one finished chunk goes to the scene and one new job to the workers per frame.
func _mesh_step() -> void:
	if _task >= 0:
		if not WorkerThreadPool.is_task_completed(_task):
			return
		_wait_task()
		for r in _results.take():
			_apply(r)
		return
	if _dirty.is_empty():
		return
	var key: Vector3i = _dirty.keys()[0]
	_dirty.erase(key)
	var lo := key * CHUNK
	var snap := MeshSnap.take(_grid, lo.x, lo.y, lo.z, mini(lo.x + CHUNK, _grid.sx), mini(lo.y + CHUNK, _grid.sy), mini(lo.z + CHUNK, _grid.sz))
	Blocks.color(0)  # fills the lazy colour table before a worker reads it
	var ci := key.x + 1024 * (key.y + 1024 * key.z)
	var layers := FactionKits.get_kit(int(_job["style"] as float)).role_layer()
	_task = WorkerThreadPool.add_task(MeshJobs.run.bind(_results, snap, ci, 0, 1, _voxel(), Vector3.ZERO, false, false, layers))


func _apply(r: Dictionary) -> void:
	var ci := r["ci"] as int
	var res := r["res"] as Dictionary
	var mi := _meshes.get(ci) as MeshInstance3D
	if res.is_empty():
		if mi != null:
			mi.mesh = null
		return
	if mi == null:
		mi = MeshInstance3D.new()
		mi.material_override = _ghost_mat if not _ship else VoxelBody._get_material(_voxel(), int(_job["style"] as float))
		if not _ship:
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(mi)
		_meshes[ci] = mi
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, res["arrays"] as Array, [], {}, VoxelMesher.SURFACE_FLAGS)
	mi.mesh = mesh


func _wait_task() -> void:
	if _task >= 0:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1


func _exit_tree() -> void:
	_wait_task()


# --- welding -------------------------------------------------------------------------------------

func _make_weld() -> void:
	_light = weld_light()
	add_child(_light)
	_sparks = weld_sparks()
	add_child(_sparks)


## The work light of a welding spot, off.
static func weld_light() -> OmniLight3D:
	var light := OmniLight3D.new()
	light.light_color = WELD_COL
	light.omni_range = 14.0
	light.visible = false
	return light


## The sparks of a welding spot, not yet emitting (`WorkSite` welds with the same, larger).
static func weld_sparks() -> GPUParticles3D:
	var sparks := GPUParticles3D.new()
	sparks.amount = 48
	sparks.lifetime = 0.6
	sparks.emitting = false
	sparks.local_coords = false
	var move := ParticleProcessMaterial.new()
	move.direction = Vector3.UP
	move.spread = 180.0
	move.initial_velocity_min = 2.0
	move.initial_velocity_max = 7.0
	move.gravity = Vector3.ZERO
	move.scale_min = 0.4
	move.scale_max = 1.0
	sparks.process_material = move
	var draw := StandardMaterial3D.new()
	draw.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	draw.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	draw.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	draw.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	draw.billboard_keep_scale = true
	draw.albedo_color = Color(WELD_COL.r * 2.0, WELD_COL.g * 2.0, WELD_COL.b * 2.0)
	var quad := QuadMesh.new()
	quad.size = Vector2(0.16, 0.16)
	quad.material = draw
	sparks.draw_pass_1 = quad
	return sparks


## Sparks and the work light sit at the block laid last; the box follows the hull as it grows.
func _update_weld(done: int) -> void:
	var vs := _voxel()
	if _shape != null and _hi.x >= 0:
		var size := Vector3(_hi - _lo + Vector3i.ONE) * vs
		var box := _shape.shape as BoxShape3D
		if not box.size.is_equal_approx(size):
			box.size = size
		_shape.position = Vector3(_lo + _hi + Vector3i.ONE) * vs * 0.5
		_shape.disabled = false
	_light.visible = _welding
	_sparks.emitting = _welding
	if not _welding:
		return
	var at := (Vector3(_plan.design.coords(_plan.order[done - 1])) + Vector3(0.5, 1.2, 0.5)) * vs
	_sparks.position = at
	_light.position = at + Vector3(0, 1.5, 0)
	_light.light_energy = 1.6 + randf() * 1.2
