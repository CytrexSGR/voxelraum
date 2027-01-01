class_name HullSkin
extends Node3D
## The fine painted skin of a body (`SkinSource`), shown instead of its coarse chunk meshes when the camera is close enough to
## see the difference. Picture only: cells, hit points, mass, colliders, picking and saves stay those of the coarse grid. A
## coarse cell that goes takes its fine cells with it, a cracked one cracks them.
##
## Meshes are built on workers and shared by content while a body shows them: ships with the same hull show the same meshes,
## a hit gives the chunk it changed a mesh of its own. Until a new mesh is ready the old one stays.

const FarLod := preload("res://src/look/far_lod.gd")
## Coarse cells per mesh edge (`VoxelBody.CHUNK`: the skin draws as many meshes as the hull does).
const REGION := VoxelBody.CHUNK
## Dead entries are dropped from the table when it grows past this.
const SWEEP := 512
## The skin is left only this much beyond the distance it comes at.
const HYSTERESIS := 1.15
## Frames between two looks at the distance (the bodies take turns).
const LOOK_EVERY := 6

## Factor on the distance the skin is shown at (the benchmark sets it high: skins at every distance).
static var range_scale := 1.0
## False: no body shows its skin (the benchmark's "before").
static var enabled := true
## Main-thread time per frame for starting and taking chunk jobs (ms); at least one of each.
static var budget_ms := 1.0

## Smaller broken-off pieces show their coarse cells: nobody looks that closely at a splinter.
const PIECE_CELLS_MIN := 60

## The skin's own mesh format: the plain mesher's merged faces (false: the form look's, which costs about ten times the
## vertices on cells this small).
static var flat := true

static var _meshes: Dictionary = {}  # content key -> WeakRef of an Entry
static var _pending: Array[Entry] = []  # entries with a running task: held until it is waited for
static var _sweep_at := SWEEP
static var _materials: Dictionary = {}
static var _spent_us := 0
static var _spent_frame := -1
## Main-thread time of all skins since the start (us), read by the benchmark.
static var total_us := 0


class Entry:
	var mesh: ArrayMesh
	var arrays: Array = []
	var task := -1
	var done := false

	## Frees the task when it is through (or waits for it). False while it runs.
	func join(wait := false) -> bool:
		if task >= 0:
			if not wait and not WorkerThreadPool.is_task_completed(task):
				return false
			WorkerThreadPool.wait_for_task_completion(task)
			task = -1
		return true

	## True when `mesh` is what it will be (main thread).
	func take(wait := false) -> bool:
		if done:
			return true
		if not join(wait):
			return false
		if not arrays.is_empty():
			mesh = ArrayMesh.new()
			mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, VoxelMesher.SURFACE_FLAGS)
			arrays = []
		done = true
		return true


var body: VoxelBody
var source: SkinSource
## Coarse cell of the skin's hull that is the body's cell (0, 0, 0).
var offset := Vector3i.ZERO
var showing := false

var _inst: Array[MeshInstance3D] = []
var _shown: Array[Entry] = []  # keeps the shown meshes shared
var _want: Array[Entry] = []
var _dirty := PackedByteArray()
var _have := PackedByteArray()
var _missing := 0
var _open := 0  # chunks dirty or waiting for their mesh
var _is_near := false
var _turn := 0
var _nc := Vector3i.ZERO
var _glow := -1.0


static func attach(to: VoxelBody, src: SkinSource, at: Vector3i) -> HullSkin:
	if src == null or to == null:
		return null
	var s := HullSkin.new()
	s.name = "HullSkin"
	s.body = to
	s.source = src
	s.offset = at
	s.visible = false
	s._turn = s.get_instance_id() % LOOK_EVERY
	to.skin = s
	to.add_child(s)
	s.reset()
	return s


## What restores the skin of `body`: {"skin": file name, "skin_at": [x, y, z]}, {} when it has none. Saves, listed
## ships and blueprints carry this, never skin cells.
static func record(body: VoxelBody) -> Dictionary:
	if body == null or body.skin == null:
		return {}
	var at := body.skin.offset
	return {"skin": body.skin.source.path.get_file(), "skin_at": [at.x, at.y, at.z]}


## The two keys of `record` as `data` (a snapshot or a blueprint) holds them, {} when it names no file.
static func named_in(data: Dictionary) -> Dictionary:
	return {"skin": data["skin"], "skin_at": data.get("skin_at", [0, 0, 0])} if data.get("skin") is String else {}


## The skin `data` names, on `to`: "skin" is a `SkinSource` (`Fleet.blueprint`) or the file name of `record`. Null when
## there is none or its file is gone: the coarse hull shows.
static func attach_from(to: VoxelBody, data: Dictionary) -> HullSkin:
	var named: Variant = data.get("skin")
	var src: SkinSource = null
	if named is String:
		src = FleetLibrary.skin_named(named as String)
	elif named is SkinSource:
		src = named as SkinSource
	return attach(to, src, Vector3i(GridCodec.vec_from(data.get("skin_at")).round()))


static func clear() -> void:
	for e in _pending:
		e.join(true)
	_pending.clear()
	_meshes.clear()
	_materials.clear()
	_sweep_at = SWEEP


## Frees the tasks that are through, also those of bodies that went before their mesh was taken. Makes no mesh.
static func _reap() -> void:
	for i in range(_pending.size() - 1, -1, -1):
		if _pending[i].join():
			_pending.remove_at(i)


static func _sweep() -> void:
	for key: Variant in _meshes.keys():
		if (_meshes[key] as WeakRef).get_ref() == null:
			_meshes.erase(key)
	_sweep_at = _meshes.size() + SWEEP


static func _material(vs: float, kit: int) -> ShaderMaterial:
	var full := VoxelBody._get_material(vs, kit)
	if not flat or not Look.on():
		return full
	var key := roundi(vs * 1000.0) * 16 + kit
	var m := _materials.get(key) as ShaderMaterial
	if m == null:
		m = full.duplicate() as ShaderMaterial
		m.shader = load("res://src/voxel/voxel_skin.gdshader") as Shader
		m.set_shader_parameter("weather", FactionKits.get_kit(kit).skin_weather)
		_materials[key] = m
	return m


## The body's grid was set up again: every mesh is asked for anew.
func reset() -> void:
	for mi in _inst:
		if mi != null:
			mi.queue_free()
	_nc = Vector3i.ZERO
	var g := body.grid
	if g == null:
		return
	@warning_ignore("integer_division")
	_nc = Vector3i((g.sx + REGION - 1) / REGION, (g.sy + REGION - 1) / REGION, (g.sz + REGION - 1) / REGION)
	var n := _nc.x * _nc.y * _nc.z
	_inst.clear()
	_inst.resize(n)
	_shown.clear()
	_shown.resize(n)
	_want.clear()
	_want.resize(n)
	_dirty.resize(n)
	_dirty.fill(1)
	_have.resize(n)
	_have.fill(0)
	_missing = n
	_open = n
	_set_showing(false)


## The cells from `mn` to `mx` changed (body coordinates).
@warning_ignore("integer_division")
func touch(mn: Vector3i, mx: Vector3i) -> void:
	var a := (mn - Vector3i.ONE).max(Vector3i.ZERO) / REGION
	var b := (mx + Vector3i.ONE) / REGION
	for z in range(a.z, mini(b.z, _nc.z - 1) + 1):
		for y in range(a.y, mini(b.y, _nc.y - 1) + 1):
			for x in range(a.x, mini(b.x, _nc.x - 1) + 1):
				var ci := x + _nc.x * (y + _nc.y * z)
				if _dirty[ci] == 0:
					_dirty[ci] = 1
					_open += 1


func set_engine(glow: float) -> void:
	_glow = glow
	for mi in _inst:
		if mi != null:
			mi.set_instance_shader_parameter(&"engine", glow)


func meshes() -> Array[MeshInstance3D]:
	var out: Array[MeshInstance3D] = []
	for mi in _inst:
		if mi != null:
			out.append(mi)
	return out


## Builds and takes everything now and shows the skin (tests, pictures).
func flush() -> void:
	for ci in _dirty.size():
		if _dirty[ci] != 0:
			_ask(ci)
	for ci in _want.size():
		if _want[ci] != null:
			_want[ci].take(true)
			_apply(ci)
	_set_showing(_missing == 0)


func _process(_delta: float) -> void:
	if body.grid == null:
		return
	var t0 := Time.get_ticks_usec()
	_turn += 1
	if _turn >= LOOK_EVERY:
		_turn = 0
		_is_near = enabled and _near()
	if _is_near and _open > 0:
		_work()
	_set_showing(_is_near and _missing == 0 and not body.far_lod.showing)
	total_us += Time.get_ticks_usec() - t0


## Whether a fine cell is bigger than a pixel from where the camera is.
func _near() -> bool:
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return false
	var height := float(get_viewport().get_visible_rect().size.y)
	var sub := get_viewport() as SubViewport
	if sub == null:
		height = float(get_window().size.y)
	var g := body.grid
	var size := Vector3(g.sx, g.sy, g.sz) * body.voxel_size
	var d := cam.global_position.distance_to(body.to_global(body.origin_offset + size * 0.5)) - size.length() * 0.5
	var limit := FarLod.switch_distance(body.voxel_size / source.n, height, cam.fov) * range_scale
	return d < limit * (HYSTERESIS if showing else 1.0)


static func _budget() -> bool:
	var frame := Engine.get_process_frames()
	if frame != _spent_frame:
		_spent_frame = frame
		_spent_us = 0
		if not _pending.is_empty():
			_reap()
	return _spent_us < int(budget_ms * 1000.0)


func _work() -> void:
	for ci in _dirty.size():
		if _want[ci] != null:
			if _budget() and _want[ci].take():
				var t0 := Time.get_ticks_usec()
				_apply(ci)
				_spent_us += Time.get_ticks_usec() - t0
		elif _dirty[ci] != 0 and _budget():
			var t0 := Time.get_ticks_usec()
			_ask(ci)
			_spent_us += Time.get_ticks_usec() - t0


## Looks up or starts the mesh of chunk `ci` as the body is now.
@warning_ignore("integer_division")
func _ask(ci: int) -> void:
	_dirty[ci] = 0
	if _want[ci] != null:
		_open -= 1  # the older mesh on its way is not wanted any more
	var g := body.grid
	var at := Vector3i(ci % _nc.x, ci / _nc.x % _nc.y, ci / (_nc.x * _nc.y)) * REGION
	var to := (at + Vector3i.ONE * REGION).min(Vector3i(g.sx, g.sy, g.sz))
	var snap := MeshSnap.take(g, at.x, at.y, at.z, to.x, to.y, to.z)
	if body.mounts != null:
		snap.hide(g, body.mounts.hidden_cells())
	var first := offset + at - Vector3i.ONE
	var off := body.origin_offset + Vector3(at - Vector3i.ONE) * body.voxel_size
	var key: Array = [source.path, body.faction, Look.level, first, off, snap.w, snap.h, snap.d, snap.cells, snap.paint,
		snap.shade, snap.hp, snap.hidden]
	var ref := _meshes.get(key) as WeakRef
	var e := (ref.get_ref() if ref != null else null) as Entry
	if e == null:
		e = Entry.new()
		if _meshes.size() >= _sweep_at:
			_sweep()
		_meshes[key] = weakref(e)
		Blocks.color(0)  # the colour table before a worker reads it
		var job := _build.bind(e, source, snap, first, body.voxel_size, off, FactionKits.get_kit(body.faction).role_layer())
		if flat:
			snap.look = false
		if VoxelBody.async_meshing:
			_pending.append(e)
			e.task = WorkerThreadPool.add_task(job)
		else:
			job.call()
	_want[ci] = e


static func _build(e: Entry, src: SkinSource, snap: MeshSnap, first: Vector3i, vs: float, off: Vector3, role_layer: PackedInt32Array) -> void:
	var g := src.compose(snap, first)
	var n := src.n
	var fine := MeshSnap._take(g, n, n, n, g.sx - n, g.sy - n, g.sz - n)
	fine.look = snap.look
	var r := MeshJobs.compute(fine, 0, 0, 1, vs / n, off, false, false, role_layer)
	e.arrays = (r["res"] as Dictionary).get("arrays", []) as Array


func _apply(ci: int) -> void:
	var e := _want[ci]
	_want[ci] = null
	_open -= 1
	_shown[ci] = e
	var mi := _inst[ci]
	if e.mesh == null:
		if mi != null:
			mi.mesh = null
	else:
		if mi == null:
			mi = MeshInstance3D.new()
			add_child(mi)
			_inst[ci] = mi
			if _glow >= 0.0:
				mi.set_instance_shader_parameter(&"engine", _glow)
		mi.mesh = e.mesh
		mi.material_override = _material(body.voxel_size / source.n, body.faction)
	if _have[ci] == 0:
		_have[ci] = 1
		_missing -= 1


func _set_showing(on: bool) -> void:
	visible = on
	if on == showing:
		return
	showing = on
	body.show_near(not body.far_lod.showing)
