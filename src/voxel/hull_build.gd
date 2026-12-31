class_name HullBuild
extends RefCounted
## The chunk meshes, detail and collider boxes of a hull as built, made ahead of the body that shows it (on a worker,
## `ShipPrep`). Bodies with the same hull (cells, paint, orientation, hit points, block size, kit and look) are handed the
## same one and show the same meshes until a hit dirties a chunk of theirs: `VoxelBody._apply` gives that chunk its own.

## Designs kept for the next equal one.
const CACHE := 48

static var _cache: Dictionary = {}  # key -> HullBuild, oldest first
static var _lock := Mutex.new()

## Per chunk (null and empty where it has nothing). `meshes` is filled by `finish`.
var meshes: Array[ArrayMesh] = []
var details: Array[Dictionary] = []
var boxes: Array[PackedInt32Array] = []
var origin := Vector3.ZERO
## Sum of the hit points of all cells: a new ship's hull baseline.
var hp_sum := 0.0
var _key: Array = []
var _arrays: Array[Array] = []  # per chunk the mesher's surface, until `finish` made a mesh of it
var _done := 0


## Drops the designs kept for the next equal ship, when a system is left or a game ends: their meshes (tens of MB after
## a battle) go with the last ship that shows them.
static func clear() -> void:
	_lock.lock()
	_cache.clear()
	_lock.unlock()


## The build of `g` with the body's default origin. `layers` is the `role_layer()` of kit `kit`, taken on the main thread.
## Safe on a worker after `Fleet.warm_up`.
static func of(g: VoxelGrid, vs: float, kit: int, layers: PackedInt32Array) -> HullBuild:
	var key: Array = [g.sx, g.sy, g.sz, vs, kit, Look.level, g.cells, g.shade, g.paint, g.rot, g.hp, PartModels.dir_override]
	_lock.lock()
	var hit := _cache.get(key) as HullBuild
	_lock.unlock()
	if hit != null:
		return hit
	var b := HullBuild.new()
	b._build(g, vs, layers)
	# Copies: the grid stays the body's and takes hits.
	b._key = [g.sx, g.sy, g.sz, vs, kit, Look.level, g.cells.duplicate(), g.shade.duplicate(), g.paint.duplicate(),
		g.rot.duplicate(), g.hp.duplicate(), PartModels.dir_override]
	_lock.lock()
	if _cache.size() >= CACHE:
		_cache.erase(_cache.keys()[0])
	_cache[b._key] = b
	_lock.unlock()
	return b


@warning_ignore("integer_division")
func _build(g: VoxelGrid, vs: float, layers: PackedInt32Array) -> void:
	var size := VoxelBody.CHUNK
	origin = -Vector3(g.sx, g.sy, g.sz) * 0.5 * vs
	# The body draws the modelled modules itself (`MountSystem`): their cells stay out of the block mesh.
	var hidden := PartModels.hidden_cells(g, PartModels.anchors_in(g))
	var ci := 0
	for cz in (g.sz + size - 1) / size:
		for cy in (g.sy + size - 1) / size:
			for cx in (g.sx + size - 1) / size:
				var at := Vector3i(cx, cy, cz) * size
				var snap := MeshSnap.take(g, at.x, at.y, at.z, mini(at.x + size, g.sx), mini(at.y + size, g.sy), mini(at.z + size, g.sz))
				snap.hide(g, hidden)
				var r := MeshJobs.compute(snap, ci, 0, 2, vs, origin, false, true, layers)
				var res: Dictionary = r["res"]
				_arrays.append(res.get("arrays", []) as Array)
				details.append(res.get("detail", {}) as Dictionary)
				boxes.append(r["boxes"] as PackedInt32Array)
				ci += 1
	meshes.resize(ci)
	var cells := g.cells
	var hp := g.hp
	for i in cells.size():
		if cells[i] != 0:
			hp_sum += hp[i]


## Makes the meshes (main thread only), at most for `budget_us` and at least one chunk a call. True when all are made.
func finish(budget_us := -1) -> bool:
	var t0 := Time.get_ticks_usec()
	while _done < _arrays.size():
		if not _arrays[_done].is_empty():
			var am := ArrayMesh.new()
			am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, _arrays[_done], [], {}, VoxelMesher.SURFACE_FLAGS)
			meshes[_done] = am
			_arrays[_done] = []
		_done += 1
		if budget_us >= 0 and Time.get_ticks_usec() - t0 >= budget_us:
			break
	return _done >= _arrays.size()


## True when this is what `body` would build of its grid right now.
func matches(body: VoxelBody) -> bool:
	var g := body.grid
	return body.voxel_size == _key[3] and body.faction == _key[4] and Look.level == _key[5] and body.origin_offset == origin \
		and g.sx == _key[0] and g.sy == _key[1] and g.sz == _key[2] and g.cells == _key[6] and g.shade == _key[7] \
		and g.paint == _key[8] and g.rot == _key[9] and g.hp == _key[10] \
		and PartModels.dir_override == _key[11]
