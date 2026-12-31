extends Node3D
## The far level of one voxel body (owner's idea, 2026-12-23): where a voxel is smaller than a screen pixel the body is
## drawn as one mesh of blocks of 2x2x2 cells instead of its chunks, detail boxes and (further out) mounts. A coarse
## block is filled when at least a quarter of its cells are, with the block and paint of the majority, and is drawn with
## the body's own material. The grid, the colliders, damage and picking stay as they are. The mesh is built on a worker
## when the body first gets far, kept while the body is undamaged and rebuilt at a low rate when it is hit.
## A child of the body with its own tick: a body at rest has its tick off.

## Cells of a coarse block's eight that fill it.
const MIN_FILL := 2
## Coarse blocks whose position (x + y + z) divides by this show their lamps: about the glow of the near level.
const LAMP_EVERY := 4
## Smaller bodies are a handful of triangles anyway.
const MIN_CELLS := 400
## Goes far only this much beyond the switch distance and comes back below it, so nothing flickers at the edge.
const HYSTERESIS := 1.1
## Mounts stand out of the hull: they are left out only where a voxel is half a pixel.
const MOUNTS_AT := 2.0
const CHECK_TICKS := 6
## A damaged far body gets a new mesh at most this often (physics ticks).
const REFRESH_TICKS := 60
## A build waiting this long gets through although the tick's budget is spent.
const OVERDUE_TICKS := 60

## Height of the 3D picture in pixels; 0 = the window's. Headless has no pixels, so nothing is ever far there.
static var pixel_height := 0

var body: VoxelBody
var showing := false
var _mesh: MeshInstance3D = null   # made when first needed
var _built_rev := -1               # `body.shape_rev` of the mesh
var _built_tick := 0
var _task := -1
var _job_rev := 0
var _job_tick := 0                 # when it read the grid: its mesh is that old, however late it is taken
var _cut_rev := 0                  # `body.shape_rev` of the last split: older meshes still have the part that left
var _job: Array[Dictionary] = []   # the finished mesh data of the running job
var _wanted_since := -1
var _tick := 0
var _age_offset := 0


func _init(owner_body: VoxelBody = null) -> void:
	body = owner_body
	name = "FarLod"


func _ready() -> void:
	_tick = get_instance_id() % CHECK_TICKS  # spread the checks of a fleet over the ticks


func _physics_process(_delta: float) -> void:
	_tick += 1
	if _tick % CHECK_TICKS != 0 and _task < 0:
		return
	var cam := get_viewport().get_camera_3d()
	if cam != null:
		check(cam)


## The distance at which a voxel of `vs` metres covers one pixel of a picture `height` pixels high (`fov` vertical, deg).
static func switch_distance(vs: float, height: float, fov: float) -> float:
	return vs * height / (2.0 * tan(deg_to_rad(fov) * 0.5))


func mesh_node() -> MeshInstance3D:
	return _mesh


## Test hook: the mesh is `n` ticks older.
func age_ticks(n: int) -> void:
	_age_offset += n


## Decides from where `cam` is what to draw, and starts or takes a build.
func check(cam: Camera3D) -> void:
	var g := body.grid
	if g == null:
		return
	var height := _height()
	var size := Vector3(g.sx, g.sy, g.sz) * body.voxel_size
	var d := cam.global_position.distance_to(body.to_global(body.origin_offset + size * 0.5)) - size.length() * 0.5
	var ds := switch_distance(body.voxel_size, height, cam.fov)
	var far := height > 0.0 and g.count >= MIN_CELLS and d > ds * (1.0 if showing else HYSTERESIS)
	if far:
		_refresh()
	# A mesh of an old state is only good while it is fresh: it is the one the next rebuild replaces.
	var usable := _mesh != null and _mesh.mesh != null and _built_rev >= _cut_rev \
			and (showing or _built_rev == body.shape_rev or _ticks() - _built_tick < REFRESH_TICKS)
	_show(far and usable)
	if body.mounts != null and is_instance_valid(body.mounts):
		# The same hysteresis as the switch itself: further out to leave than to come back.
		body.mounts.far_hidden = showing and d > ds * MOUNTS_AT * (1.0 if body.mounts.far_hidden else HYSTERESIS)


## A part broke off and flies on as its own body: the far mesh would draw it a second time. The chunks are shown until
## a mesh without it is built, at most REFRESH_TICKS after the last one.
func on_split() -> void:
	_cut_rev = body.shape_rev
	_show(false)
	if body.mounts != null and is_instance_valid(body.mounts):
		body.mounts.far_hidden = false


## Drops the mesh and any running build (the body was set up again, or its look changed).
func reset() -> void:
	_wait()
	_job.clear()
	_built_rev = -1
	_cut_rev = 0
	_wanted_since = -1
	if _mesh != null:
		_mesh.free()
		_mesh = null
	showing = false


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE or what == NOTIFICATION_EXIT_TREE:
		_wait()


func _wait() -> void:
	if _task >= 0:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1


func _ticks() -> int:
	return Engine.get_physics_frames() + _age_offset


func _height() -> float:
	if pixel_height > 0 or DisplayServer.get_name() == "headless":
		return float(pixel_height)
	var vp := get_viewport()
	var sub := vp as SubViewport
	var h := sub.size.y if sub != null else get_window().size.y
	return float(h) * vp.scaling_3d_scale


func _show(on: bool) -> void:
	if on:
		# Engine glow is set per instance on the chunks (ship.gd); the far mesh takes it over.
		for mi in body.chunk_meshes():
			var glow: Variant = mi.get_instance_shader_parameter(&"engine")
			if glow != null:
				_mesh.set_instance_shader_parameter(&"engine", glow)
			break
	if on == showing:
		return
	showing = on
	if _mesh != null:
		_mesh.visible = on
	body.show_near(not on)


## Takes a finished build and starts one when the mesh is missing or old.
func _refresh() -> void:
	if _task >= 0:
		if not WorkerThreadPool.is_task_completed(_task) or not _may(VoxelBody.Budget.MESH, VoxelBody.mesh_budget_ms):
			return
		_wait()
		_take()
		return
	if _built_rev == body.shape_rev:
		return
	# The first mesh, or one for a body coming from near, is wanted at once. A shown one waits its turn, and so does one
	# that still has a piece that broke off: a crumbling body loses one every few ticks.
	var cut := _built_rev >= 0 and _built_rev < _cut_rev
	if (showing or cut) and _ticks() - _built_tick < REFRESH_TICKS:
		return
	if _wanted_since < 0:
		_wanted_since = _ticks()
	if VoxelBody.async_meshing and not _may(VoxelBody.Budget.DISPATCH, VoxelBody.dispatch_budget_ms):
		return
	var t0 := Time.get_ticks_usec()
	var g := body.grid
	_job_rev = body.shape_rev
	_job_tick = _ticks()
	_job.clear()
	Blocks.color(0)  # fills the lazy colour table before any worker reads it
	var job := build.bind(_job, g.cells.duplicate(), g.hp.duplicate(), g.shade.duplicate(), g.paint.duplicate(),
			Vector3i(g.sx, g.sy, g.sz), body.voxel_size, body.origin_offset, FactionKits.get_kit(body.faction).role_layer())
	if not VoxelBody.async_meshing:
		job.call()
		_take()
		return
	_task = WorkerThreadPool.add_task(job)
	VoxelBody._charge(VoxelBody.Budget.DISPATCH, t0)


## True while the tick's shared chunk budget of `kind` has room, or this build has waited long enough.
func _may(kind: int, budget_ms: float) -> bool:
	return VoxelBody._budget_left(kind, budget_ms) or (_wanted_since >= 0 and _ticks() - _wanted_since >= OVERDUE_TICKS)


func _take() -> void:
	var t0 := Time.get_ticks_usec()
	_built_rev = _job_rev
	_built_tick = _job_tick
	_wanted_since = -1
	if _mesh == null:
		_mesh = MeshInstance3D.new()
		_mesh.visible = showing
		add_child(_mesh)
	var am: ArrayMesh = null
	if not _job[0].is_empty():
		am = ArrayMesh.new()
		am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, _job[0]["arrays"] as Array, [], {}, VoxelMesher.SURFACE_FLAGS)
	_mesh.mesh = am
	_mesh.material_override = VoxelBody._get_material(body.voxel_size, body.faction)
	_job.clear()
	VoxelBody._charge(VoxelBody.Budget.MESH, t0)


## The far mesh of a grid of `dims` cells (padded arrays as in VoxelGrid), appended to `out` as the mesher's result.
## Runs on a worker: reads its arguments only. The plain cube mesher meshes the coarse blocks; the texture coordinates
## go back to voxels of the body (the tiles keep their size) and CUSTOM1 gives the machined-block shader faces without
## edges, with the mesher's ambient occlusion.
static func build(out: Array[Dictionary], cells: PackedByteArray, hp: PackedFloat32Array, shade: PackedByteArray,
		paint: PackedByteArray, dims: Vector3i, vs: float, off: Vector3, role_layer: PackedInt32Array) -> void:
	var r := merge(cells, hp, shade, paint, dims)
	var half := r["dims"] as Vector3i
	var s := MeshSnap.new()
	s.w = half.x
	s.h = half.y
	s.d = half.z
	s.px = half.x + 2
	s.pxy = s.px * (half.y + 2)
	s.cells = r["cells"] as PackedByteArray
	s.hp = r["hp"] as PackedFloat32Array
	s.shade = r["shade"] as PackedByteArray
	s.paint = r["paint"] as PackedByteArray
	s.rot.resize(s.cells.size())   # coarse blocks are plain cubes, no large pieces
	var res := VoxelMesher.build_snap(s, vs * 2.0, off, false, role_layer)
	if not res.is_empty():
		var arrays := res["arrays"] as Array
		var tex := arrays[Mesh.ARRAY_CUSTOM0] as PackedFloat32Array
		var cols := arrays[Mesh.ARRAY_COLOR] as PackedColorArray
		var edge := PackedFloat32Array()
		edge.resize(cols.size() * 4)
		for q in cols.size() / 4:
			var v := q * 4
			var top := maxf(maxf(cols[v].a, cols[v + 1].a), maxf(cols[v + 2].a, cols[v + 3].a))
			for k in 4:
				var i := v + k
				tex[i * 3] *= 2.0
				tex[i * 3 + 1] *= 2.0
				# Corner order of the mesher: (0,0) (1,0) (1,1) (0,1).
				edge[i * 4] = 1.0 if k == 1 or k == 2 else 0.0
				edge[i * 4 + 1] = 1.0 if k >= 2 else 0.0
				edge[i * 4 + 3] = cols[i].a / top if top > 0.0 else 1.0
		arrays[Mesh.ARRAY_CUSTOM0] = tex
		arrays[Mesh.ARRAY_CUSTOM1] = edge
	out.append(res)


## Merges 2x2x2 cells into one: {"dims": half the size rounded up, "cells", "hp", "shade", "paint"} padded like a
## VoxelGrid's. Native when `NativeCore.enabled()`, same bytes as `merge_gd`.
static func merge(cells: PackedByteArray, hp: PackedFloat32Array, shade: PackedByteArray, paint: PackedByteArray, dims: Vector3i) -> Dictionary:
	if NativeCore.enabled():
		var r := NativeCore.merge_cells(cells, hp, shade, paint, dims)
		if not r.is_empty():
			return r
	return merge_gd(cells, hp, shade, paint, dims)


## GDScript reference and fallback of `merge`. Filled: at least MIN_FILL cubes (props do not count). Block: the most
## frequent id. Every LAMP_EVERY-th position takes a glowing cell (`Blocks.LAMPS`) instead when it has one, `LAMPS[0]`
## before the others, so that lights stay lit far away without the whole coarse block glowing for each. Paint: the most
## frequent of that block's; ties go to the first in x, y, z order. Shade of the block's first cell, hit points its mean.
static func merge_gd(cells: PackedByteArray, hp: PackedFloat32Array, shade: PackedByteArray, paint: PackedByteArray, dims: Vector3i) -> Dictionary:
	var half := (dims + Vector3i.ONE) / 2
	var gpx := dims.x + 2
	var gpxy := gpx * (dims.y + 2)
	var px := half.x + 2
	var pxy := px * (half.y + 2)
	var total := pxy * (half.z + 2)
	var o_cells := PackedByteArray()
	o_cells.resize(total)
	var o_hp := PackedFloat32Array()
	o_hp.resize(total)
	var o_shade := PackedByteArray()
	o_shade.resize(total)
	o_shade.fill(128)
	var o_paint := PackedByteArray()
	o_paint.resize(total)
	var solid := VoxelMesher.solid_table()
	var at := PackedInt32Array()
	for z in half.z:
		for y in half.y:
			for x in half.x:
				# The border is air, so an odd size needs no bounds check.
				var first := (2 * x + 1) + gpx * (2 * y + 1) + gpxy * (2 * z + 1)
				at.clear()
				for k in 8:
					var i := first + (k & 1) + gpx * ((k >> 1) & 1) + gpxy * (k >> 2)
					if solid[cells[i]] != 0:
						at.append(i)
				if at.size() < MIN_FILL:
					continue
				var id := 0
				if (x + y + z) % LAMP_EVERY == 0:
					var lit := PackedInt32Array()
					var first_lamp := false
					for i in at:
						if Blocks.LAMPS.has(cells[i]):
							lit.append(i)
							first_lamp = first_lamp or cells[i] == Blocks.LAMPS[0]
					if not lit.is_empty():
						id = Blocks.LAMPS[0] if first_lamp else _majority(cells, lit)
				if id == 0:
					id = _majority(cells, at)
				var of_id := PackedInt32Array()
				var sum := 0.0
				for i in at:
					if cells[i] == id:
						of_id.append(i)
						sum += hp[i]
				var o := (x + 1) + px * (y + 1) + pxy * (z + 1)
				o_cells[o] = id
				o_hp[o] = sum / float(of_id.size())
				o_shade[o] = shade[of_id[0]]
				o_paint[o] = _majority(paint, of_id)
	return {"dims": half, "cells": o_cells, "hp": o_hp, "shade": o_shade, "paint": o_paint}


## The most frequent value of `values` at the indices `at`; the first of them on a tie.
static func _majority(values: PackedByteArray, at: PackedInt32Array) -> int:
	var best := 0
	var best_n := 0
	for i in at:
		var v := values[i]
		var n := 0
		for j in at:
			if values[j] == v:
				n += 1
		if n > best_n:
			best_n = n
			best = v
	return best
