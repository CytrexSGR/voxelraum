class_name VoxelBody
extends RigidBody3D
## A voxel grid with mesh, collider and mass. Ships, asteroids and debris are all VoxelBody.
## Damage removes cells; the tick splits off disconnected parts as new bodies.

## After place_cell/remove_cell changed something (grid, mass and stats are already updated).
signal cells_edited
## Once per physics tick in which damage removed cells (after splitting and the mass update).
signal voxels_changed

const CHUNK := 16
const DetailLayer := preload("res://src/look/detail_layer.gd")
const Surface := preload("res://src/look/surface.gd")
const FarLod := preload("res://src/look/far_lod.gd")
## Size of `glow_by_layer` in voxel.gdshader (must match it); TileLibrary.LAYER_COUNT must stay below.
const GLOW_SLOTS := 160
## A grid that has to grow gets at least this many extra cells on the growing side.
const GROW_MARGIN := 8

## New pieces are added here (set by main).
static var debris_parent: Node
## Optional: func(world_pos: Vector3, block_id: int, body: VoxelBody)
static var fx_hook: Callable
## Optional: func(piece: VoxelBody), called after a piece was spawned.
static var piece_hook: Callable

## False: chunk jobs run on the main thread inside the tick (deterministic, for tests).
static var async_meshing := true
## Chunk jobs dispatched and not yet applied, over all bodies (read by the perf probe).
static var jobs_in_flight := 0

static var _materials: Dictionary = {}
## True while a body runs its chunk work inside `_physics_process` (split pieces set up there included).
static var _in_tick := false
## `damage_sphere` multiplier table of the last (hull, rock) pair: the common call repeats it every tick.
static var _sm_hull := -1.0
static var _sm_rock := -1.0
static var _sm_arr := PackedFloat64Array()
static var _max_hp := PackedFloat64Array(Blocks.HP)  # packed for the damage loop


## True while `kind` still has budget in this physics tick (all bodies share it).
static func _budget_left(kind: int, budget_ms: float) -> bool:
	var tick := Engine.get_physics_frames()
	if tick != _spent_tick:
		_spent_tick = tick
		_spent.fill(0.0)
	return _spent[kind] < budget_ms


static func _charge(kind: int, t0_us: int) -> void:
	_spent[kind] += float(Time.get_ticks_usec() - t0_us) * 0.001

var grid: VoxelGrid
var voxel_size := 1.0
## Local position of grid corner (0,0,0).
var origin_offset := Vector3.ZERO
## True: frozen static body with concave chunk colliders.
var use_trimesh := false
## Padded index of a cell that must stay with this body, or -1.
var anchor := -1:
	set(value):
		anchor = value
		if journal != null and not _anchor_quiet:  # mp journal
			journal.on_anchor(self, value)
var is_debris := false
## Hull robustness: every hit (sphere damage, kinetic channel) is divided by it. 1 = the block table, NPC ships get
## their class value from data/combat/loadouts.json (`Fleet.spawn`), so a small hull is not one shot from the core.
var toughness := 1.0
## Force and torque added to the body in this physics step (`Ship._integrate_forces`, the bounds spring of `Main`): Jolt
## forgets them when the body leaves the space for a collider swap, so `_enter_space` adds them again. Whoever calls
## `apply_force` or `apply_torque` on a VoxelBody records it here.
var step_force := Vector3.ZERO
var step_torque := Vector3.ZERO
## Factor on the capacity and regeneration of this body's shield generators (NPC class value, `Fleet.spawn`).
var shield_scale := 1.0
## Which FactionKits entry styles this body (Ship/Station set theirs; split pieces inherit it).
var faction := FactionKits.WORLD:
	set(value):
		if value == faction:
			return
		faction = value
		if mounts != null and is_instance_valid(mounts):
			mounts.restyle()
		# Chunk meshes carry the kit's tile layers: a body that already has meshes is remeshed.
		if grid != null and not _dirty.is_empty():
			_mark_region_dirty(Vector3i.ZERO, Vector3i(grid.sx, grid.sy, grid.sz), 1)
			_refresh_processing()  # a settled body has its tick off: wake it so the remesh runs
## Switches the body to another faction kit and remeshes it (World 1: gates, NPC stations and ships
## take their controlling faction's look).
func set_faction(kit_id: int) -> void:
	faction = kit_id
	if grid != null:
		_mark_region_dirty(Vector3i.ZERO, Vector3i(grid.sx, grid.sy, grid.sz), 1)
		_refresh_processing()


## Mount meshes of this body, set by MountSystem.attach.
var mounts: MountSystem = null
## Shield bubble of this body (Combat 2), set by ShieldSystem.attach; null until then.
var shield: ShieldSystem = null
## Hit points lost so far: damage taken plus cells that broke off (for hull readouts).
var hp_lost := 0.0
## For pieces: the body they broke off from (may be freed; check is_instance_valid).
var source_body: VoxelBody = null
## Seconds since setup.
var age := 0.0
## True: every damage entry removes nothing (the base shuttle). Projectiles still collide.
var invulnerable := false
## True: `_split_off` removes detached cells from the grid instead of spawning piece bodies (wrecks crumble).
var drop_detached := false
## True: parts cut loose stay on the body, so only what is shot away is lost (mp/duel.gd: no ship is cut apart).
var holds_together := false
## Main-thread time per physics tick for adding chunk colliders (ms); the rest waits for the next tick.
## At least one collider is applied per tick.
static var collider_budget_ms := 2.0
## Main-thread time per physics tick for swapping chunk meshes (ms); at least one per tick.
static var mesh_budget_ms := 2.0
## Main-thread time per physics tick for snapshotting dirty chunks and starting their jobs (ms); at
## least one per tick. Chunks left over stay dirty.
static var dispatch_budget_ms := 1.5

## Budget bookkeeping shared by all bodies of one physics tick: [dispatch, mesh apply, collider] ms spent.
static var _spent := PackedFloat64Array([0.0, 0.0, 0.0])
static var _spent_tick := -1
enum Budget { DISPATCH, MESH, COLLIDER }

# --- mp journal hook ---------------------------------------------------------------------
# Stage-1 multiplayer spike 1.1 (docs/plan-mp-stage1.md). `journal` null = nothing is recorded and every call site
# below costs one null check. A journal only reads state; no gameplay value depends on it (MP6: the call sites
# sit inside the existing entry points, marked `# mp journal`). Pieces split off a recorded body inherit it.
var journal: EditJournal = null:
	set(value):
		journal = value
		if value != null:
			value.register(self)
## +1 per physics tick in which this body's cells or bands changed, counted by the journal that records it (stays 0
## while `journal` is null). The version a stage-2 stream is chained on (`EditJournal.take`: rev_from, rev_to).
var rev := 0
## The host stream of this body's split pieces (spin and push direction), drawn on the first split: `Rand.make()`, MP5.
var _split_rng: RandomNumberGenerator = null
## True while `ensure_bounds` shifts the anchor: the grow op carries that shift, no anchor event is wanted.
var _anchor_quiet := false


## Hit points of every cell back to full (repair at a shipyard). The one place outside damage that changes hp, so the
## journal sees the bands go back to 4.
func restore_hp_full() -> void:
	var g := grid
	for i in g.cells.size():
		var id := g.cells[i]
		if id == 0:
			continue
		var full: float = Blocks.HP[id]
		if journal != null and int(floorf(4.0 * g.hp[i] / full)) != 4:  # mp journal
			journal.on_band(self, i, 4)
		g.hp[i] = full
# --- end mp journal hook -----------------------------------------------------------------

var _offset_fixed := false
var _ncx := 0
var _ncy := 0
var _ncz := 0
var _chunk_mesh: Array = []  # MeshInstance3D or null per chunk
var _detail: DetailLayer  # form look only, null until a chunk has detail
var far_lod: FarLod = null  # the far level, from the first setup on
## The fine painted picture of a library hull (`HullSkin.attach`), null for every other body.
var skin: HullSkin = null
## Counts up with every change of the grid that changes how the body looks.
var shape_rev := 0
var _look := Look.level  # the level the chunks are built for
var _chunk_owners: Array = []  # PackedInt32Array of shape owner ids per chunk
var _dirty := PackedByteArray()  # 0 clean, 1 mesh, 2 mesh + collider
var _dirty_any := false
var _modules: ModuleHealth  # null until a hit reaches a module, and again after an edit
var _removed := PackedInt32Array()
var _pending_removed := PackedInt32Array()  # carried over a grid growth
var _losing := PackedByteArray()  # a flag per block id that lost a cell since the last damage tick
var _lost := PackedByteArray()  # the same while that tick tells its listeners, empty at any other time
var _box_cache := {}
var _jobs := MeshJobs.new()
var _epoch := 0
var _task_ids := {}  # chunk index -> WorkerThreadPool task id
var _inflight := {}  # chunk index -> dirty level of the running job
## Finished chunk results whose collider is not in the physics world yet: chunk index -> job result.
## Adding a shape costs milliseconds (Jolt builds the mesh BVH), so a blast spreads it over ticks.
var _collider_queue := {}
## Finished jobs not yet applied to the scene (mesh apply is budgeted per tick as well).
var _ready_results: Array[Dictionary] = []


@warning_ignore("integer_division")
## `first_sync` false (with `async_meshing`): the first build of all chunks goes through the budgeted async path of
## `_rebuild_dirty(false)` instead of blocking this call (a big hull split piece, `Tuning.split_sync_cells`); the body has no
## meshes and no colliders until the jobs are applied, a few ticks later.
## `like` is a body that shows the same hull: its chunk meshes are shared instead of built again (`_take_over`).
## `built` is this hull built ahead of time (`_take_built`); ignored when the grid or the body differ from what it was made of.
func setup(g: VoxelGrid, vs: float, trimesh: bool, first_sync := true, like: VoxelBody = null, built: HullBuild = null) -> void:
	grid = g
	_look = Look.level
	voxel_size = vs
	use_trimesh = trimesh
	age = 0.0
	gravity_scale = 0.0
	linear_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
	angular_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
	linear_damp = 0.0
	angular_damp = 0.0
	center_of_mass_mode = RigidBody3D.CENTER_OF_MASS_MODE_CUSTOM
	collision_layer = 1
	collision_mask = 1
	if trimesh:
		freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
		freeze = true
	if not _offset_fixed and origin_offset == Vector3.ZERO:
		origin_offset = -Vector3(g.sx, g.sy, g.sz) * 0.5 * vs
	_offset_fixed = true
	BeamCast.invalidate()
	_box_cache.clear()
	_modules = null
	_cancel_jobs()
	_epoch += 1
	# Drop anything from an earlier setup.
	for mi: Variant in _chunk_mesh:
		if mi != null:
			(mi as MeshInstance3D).queue_free()
	if _detail != null:
		_detail.queue_free()
		_detail = null
	if far_lod == null:
		far_lod = FarLod.new(self)
		add_child(far_lod)
	far_lod.reset()
	if skin != null:
		skin.reset()
	for owners: Variant in _chunk_owners:
		for o in owners as PackedInt32Array:
			remove_shape_owner(o)
	_ncx = (g.sx + CHUNK - 1) / CHUNK
	_ncy = (g.sy + CHUNK - 1) / CHUNK
	_ncz = (g.sz + CHUNK - 1) / CHUNK
	var n := _ncx * _ncy * _ncz
	_chunk_mesh.clear()
	_chunk_mesh.resize(n)
	_chunk_owners.clear()
	for c in n:
		_chunk_owners.append(PackedInt32Array())
	_dirty.resize(n)
	_dirty.fill(2)
	_dirty_any = true
	_removed = _pending_removed
	_pending_removed = PackedInt32Array()
	# The mounts first, so that the first build leaves the modelled modules out: a body with one draws it from the start, and
	# mounts that are there already follow a grid that grew.
	if mounts != null:
		mounts.rescan()
	elif PartModels.has_module(g):
		MountSystem.attach(self)
	if like != null:
		_take_over(like)
	if built != null and not use_trimesh and built.matches(self):
		_take_built(built)
	_rebuild_dirty(first_sync)  # the first build is synchronous by default: nothing pops in
	update_mass()
	_refresh_processing()


func com_world() -> Vector3:
	return to_global(center_of_mass)


func cell_world(i: int) -> Vector3:
	var c := grid.coords(i)
	return to_global(origin_offset + (Vector3(c) + Vector3(0.5, 0.5, 0.5)) * voxel_size)


func chunk_meshes() -> Array[MeshInstance3D]:
	var out: Array[MeshInstance3D] = []
	for mi: Variant in _chunk_mesh:
		if mi != null:
			out.append(mi)
	return out


## Shows or hides the chunk meshes and detail boxes; `far_lod` draws its mesh instead of them, `skin` its finer ones.
func show_near(on: bool) -> void:
	var coarse := on and not _skinned()
	for mi in chunk_meshes():
		mi.visible = coarse
	if _detail != null:
		_detail.visible = coarse


func _skinned() -> bool:
	return skin != null and skin.showing


## Recomputes mass, centre of mass and inertia from the grid (plus `_extra_mass()`).
func update_mass() -> void:
	if grid.count == 0:
		return   # it goes this frame: what is left of the sums is rounding, and a middle made of it lies anywhere
	var k := voxel_size * voxel_size * voxel_size
	var gm := grid.m * k
	var extra := _extra_mass()
	mass = maxf(gm, 0.01) + extra
	center_of_mass = origin_offset + grid.com() * voxel_size
	var inertia_v := grid.inertia_diag() * k * voxel_size * voxel_size
	if extra > 0.0 and gm > 0.0:
		inertia_v *= mass / gm
	inertia = inertia_v


# --- editing ----------------------------------------------------------------------------

## The cell containing a world point (may lie outside the grid).
func world_to_cell(world_pos: Vector3) -> Vector3i:
	var p := (to_local(world_pos) - origin_offset) / voxel_size
	return Vector3i(floori(p.x), floori(p.y), floori(p.z))


func cell_center_world(c: Vector3i) -> Vector3:
	return to_global(origin_offset + (Vector3(c) + Vector3(0.5, 0.5, 0.5)) * voxel_size)


## Empty (or outside the grid) and sharing a face with a filled cell.
func can_place(c: Vector3i) -> bool:
	if grid.get_at(c.x, c.y, c.z) != 0:
		return false
	for d: Vector3i in [Vector3i.RIGHT, Vector3i.LEFT, Vector3i.UP, Vector3i.DOWN, Vector3i.BACK, Vector3i.FORWARD]:
		var n := c + d
		if grid.get_at(n.x, n.y, n.z) != 0:
			return true
	return false


## Sets a cell (grows the grid when it lies outside), remeshes, updates mass. False if `id` is air
## or the cell is taken. `shade_value` -1 = the block's default shade (`Blocks.default_shade`).
func place_cell(c: Vector3i, id: int, shade_value: int = -1) -> bool:
	if id == 0 or grid.get_at(c.x, c.y, c.z) != 0:
		return false
	var cc := c
	if not grid.inside(c.x, c.y, c.z):
		cc = _grow_for(c)
	grid.set_at(cc.x, cc.y, cc.z, id, shade_value if shade_value >= 0 else Blocks.default_shade(id))
	if journal != null:  # mp journal
		journal.on_placed(self, grid.index(cc.x, cc.y, cc.z), id, 0, 0)
	_mark_dirty(cc.x, cc.y, cc.z, 2)
	_finish_edit()
	return true


## Removes a cell without splitting anything off. Returns the old id (0 if it was empty).
func remove_cell(c: Vector3i) -> int:
	var id := grid.get_at(c.x, c.y, c.z)
	if id == 0:
		return 0
	var i := grid.index(c.x, c.y, c.z)
	grid.set_index(i, 0)
	grid.hp[i] = 0.0
	if i == anchor:
		anchor = -1
	if journal != null:  # mp journal
		journal.on_removed(self, PackedInt32Array([i]), false)
	_mark_dirty(c.x, c.y, c.z, 2)
	_finish_edit()
	return id


## Places many cells at once: one growth (cells in pre-growth coordinates), occupied cells and air ids
## skipped, one mass update, one `cells_edited`. `rots` and `paints` run parallel to `cells` (missing
## entries mean 0). Connectivity is the caller's job. Returns the number of cells placed.
func place_cells(cells: Array[Vector3i], ids: PackedByteArray, rots: PackedByteArray, paints: PackedByteArray) -> int:
	if cells.is_empty():
		return 0
	var mn := Vector3i(1 << 20, 1 << 20, 1 << 20)
	var mx := Vector3i(-(1 << 20), -(1 << 20), -(1 << 20))
	var any := false
	for k in cells.size():
		if k < ids.size() and ids[k] != 0:
			mn = mn.min(cells[k])
			mx = mx.max(cells[k])
			any = true
	if not any:
		return 0
	var shift := ensure_bounds(mn, mx)
	var placed := 0
	var pmn := Vector3i(1 << 20, 1 << 20, 1 << 20)
	var pmx := Vector3i(-(1 << 20), -(1 << 20), -(1 << 20))
	for k in cells.size():
		if k >= ids.size() or ids[k] == 0:
			continue
		var c := cells[k] + shift
		if grid.get_at(c.x, c.y, c.z) != 0:
			continue
		var r := rots[k] if k < rots.size() else 0
		var p := paints[k] if k < paints.size() else 0
		grid.set_at(c.x, c.y, c.z, ids[k], Blocks.default_shade(ids[k]), r, p)
		if journal != null:  # mp journal
			journal.on_placed(self, grid.index(c.x, c.y, c.z), ids[k], r, p)
		pmn = pmn.min(c)
		pmx = pmx.max(c)
		placed += 1
	if placed > 0:
		_mark_region_dirty(pmn, pmx, 2)
		_finish_edit()
	return placed


## Removes many cells at once (never splits anything off): one `cells_edited`. Returns the old id of each
## listed cell (0 where it was empty or listed twice). The anchor cell may go; `anchor` is then -1.
func remove_cells(cells: Array[Vector3i]) -> PackedByteArray:
	var old := PackedByteArray()
	var mn := Vector3i(1 << 20, 1 << 20, 1 << 20)
	var mx := Vector3i(-(1 << 20), -(1 << 20), -(1 << 20))
	var removed := 0
	var gone := PackedInt32Array()  # mp journal
	for c in cells:
		var id := grid.get_at(c.x, c.y, c.z)
		old.append(id)
		if id == 0:
			continue
		var i := grid.index(c.x, c.y, c.z)
		grid.set_index(i, 0)
		grid.hp[i] = 0.0
		if i == anchor:
			anchor = -1
		if journal != null:  # mp journal
			gone.append(i)
		mn = mn.min(c)
		mx = mx.max(c)
		removed += 1
	if journal != null:  # mp journal
		journal.on_removed(self, gone, false)
	if removed > 0:
		_mark_region_dirty(mn, mx, 2)
		_finish_edit()
	return old


## Paints the paintable cells of `cells` with colour `paint_index` (0 = unpainted, 0..15). Remesh level 1,
## one `cells_edited`. Returns the number of cells painted.
func set_paint(cells: Array[Vector3i], paint_index: int) -> int:
	var p := clampi(paint_index, 0, Blocks.PAINT.size() - 1)
	var n := 0
	for c in cells:
		var id := grid.get_at(c.x, c.y, c.z)
		if id == 0 or not Blocks.PAINTABLE[id]:
			continue
		grid.paint[grid.index(c.x, c.y, c.z)] = p
		if journal != null:  # mp journal
			journal.on_paint(self, grid.index(c.x, c.y, c.z), p)
		_mark_dirty(c.x, c.y, c.z, 1)
		n += 1
	if n > 0:
		set_physics_process(true)
		cells_edited.emit()
	return n


## True if removing `c` would split the body or remove the anchor.
func would_disconnect(c: Vector3i) -> bool:
	var one: Array[Vector3i] = [c]
	return would_disconnect_cells(one)


## True if removing all of `cells` together would split the body or remove the anchor. The grid is left
## untouched (ids, hit points, orientation and paint are restored).
func would_disconnect_cells(cells: Array[Vector3i]) -> bool:
	var idx := PackedInt32Array()
	var saved_id := PackedByteArray()
	var saved_hp := PackedFloat32Array()
	var saved_rot := PackedByteArray()
	var saved_paint := PackedByteArray()
	var saved_items := grid.items.duplicate()
	var hits_anchor := false
	for c in cells:
		var id := grid.get_at(c.x, c.y, c.z)
		if id == 0:
			continue
		var i := grid.index(c.x, c.y, c.z)
		if i == anchor:
			hits_anchor = true
		idx.append(i)
		saved_id.append(id)
		saved_hp.append(grid.hp[i])
		saved_rot.append(grid.rot[i])
		saved_paint.append(grid.paint[i])
		grid.set_index(i, 0)  # a repeated cell reads as air the second time and is skipped
	var result := hits_anchor
	if not idx.is_empty() and not hits_anchor:
		var parts := grid.find_detached(idx, anchor)
		if anchor < 0:
			# Without an anchor a part that ran dry may be the whole body (a small connected body).
			var in_parts := 0
			for part in parts:
				in_parts += part.size()
			result = in_parts > 0 and in_parts < grid.count
		else:
			result = not parts.is_empty()
	for k in idx.size():
		var i := idx[k]
		grid.set_index(i, saved_id[k])
		grid.hp[i] = saved_hp[k]
		grid.rot[i] = saved_rot[k]
		grid.paint[i] = saved_paint[k]
	grid.items = saved_items
	return result


# --- items ------------------------------------------------------------------------------

## Stable cells (`BuildUndo.offset_of`) items were taken from by hand, in order: a raid report must not hand such an item
## back a second time.
var items_taken: Array[Vector3i] = []


## Puts item `id` on the part whose anchor cell is `at`. "" when it did, else why not.
func fit_item(at: Vector3i, id: String) -> String:
	if not Items.is_item(id):
		return "Not an item"
	var on := grid.get_at(at.x, at.y, at.z)
	if on == 0 or Modules.is_filler(on):
		return "No part to fit it to here"
	if not Items.fits(id, on):
		return "Wrong part for this item"
	if grid.items.has(at):
		return "That part already has an item"
	grid.items[at] = id
	_item_changed(at, id)
	return ""


## Takes the item off the part at `at` and returns its id, "" when it has none. Whoever removes a part by hand calls
## this first; the caller owns the item afterwards.
func take_item(at: Vector3i) -> String:
	var id := grid.items.get(at, "") as String
	if id == "":
		return ""
	grid.items.erase(at)
	items_taken.append(at + BuildUndo.offset_of(self))
	_item_changed(at, "")
	return id


func _item_changed(at: Vector3i, id: String) -> void:
	if journal != null:  # mp journal
		journal.on_item(self, grid.index(at.x, at.y, at.z), id)
	set_physics_process(true)
	cells_edited.emit()


func _finish_edit() -> void:
	_modules = null
	update_mass()
	_refresh_processing()
	set_physics_process(true)
	cells_edited.emit()


## Re-creates the grid large enough for `c`. Existing cells keep their body-local position
## (origin_offset moves with the shift). Returns `c` in the new grid's coordinates.
func _grow_for(c: Vector3i) -> Vector3i:
	return c + ensure_bounds(c, c)


## Makes the grid cover the inclusive box [mn, mx] (inner coordinates) with one growth. Returns the shift
## to add to older coordinates (zero when the box is already inside, nothing happens then). Existing cells
## keep their body-local position. Does not emit `cells_edited`.
func ensure_bounds(mn: Vector3i, mx: Vector3i) -> Vector3i:
	if grid.inside(mn.x, mn.y, mn.z) and grid.inside(mx.x, mx.y, mx.z):
		return Vector3i.ZERO
	var shift := Vector3i.ZERO
	var size := Vector3i(grid.sx, grid.sy, grid.sz)
	for a in 3:
		if mn[a] < 0:
			shift[a] = maxi(GROW_MARGIN, -mn[a])
			size[a] += shift[a]
		if mx[a] + shift[a] >= size[a]:
			size[a] = maxi(size[a] + GROW_MARGIN, mx[a] + shift[a] + GROW_MARGIN)
	var g := grid.grown(shift, size)
	if anchor >= 0:
		var ac := grid.coords(anchor) + shift
		_anchor_quiet = true  # mp journal
		anchor = g.index(ac.x, ac.y, ac.z)
		_anchor_quiet = false  # mp journal
	if journal != null:  # mp journal
		journal.on_grow(self, mn, mx, shift)
		journal.note_anchor(self)
	var keep_age := age
	var keep_removed := _removed.duplicate()
	origin_offset -= Vector3(shift) * voxel_size
	if skin != null:
		skin.offset -= shift
	_flush_removed_into(keep_removed, shift, g)
	setup(g, voxel_size, use_trimesh)
	age = keep_age
	return shift


## Pending removals (indices of the old grid) are carried over to the new one.
func _flush_removed_into(old_removed: PackedInt32Array, shift: Vector3i, g: VoxelGrid) -> void:
	var out := PackedInt32Array()
	for i in old_removed:
		var rc := grid.coords(i) + shift
		out.append(g.index(rc.x, rc.y, rc.z))
	_pending_removed = out


# --- virtuals ---------------------------------------------------------------------------

## Whether a listener of `voxels_changed` that reads the block ids `ids` has to read the grid again. Only the damage
## tick knows what went; asked at any other time the answer is yes (an edit can have added anything).
func lost_any(ids: Array[int]) -> bool:
	if _lost.is_empty():
		return true
	for id in ids:
		if _lost[id] != 0:
			return true
	return false


func _note_lost(id: int) -> void:
	if _losing.is_empty():
		_losing.resize(Blocks.COUNT)
	_losing[id] = 1


func _on_damaged(_amount: float, _source: Node) -> void:
	pass


func _on_voxels_changed() -> void:
	pass


func _needs_tick() -> bool:
	return false


func _extra_mass() -> float:
	return 0.0


# --- damage -----------------------------------------------------------------------------

## Voxel-space sphere damage. Returns the block ids of cells destroyed by this call. `mult_hull` applies to
## every CLASS_HULL cell, `mult_rock` to rock (the typed damage matrix lives in `damage_typed`).
func damage_sphere(world_pos: Vector3, radius: float, amount: float, mult_hull: float, mult_rock: float, source: Node = null) -> PackedByteArray:
	if _sm_hull != mult_hull or _sm_rock != mult_rock or _sm_arr.is_empty():
		_sm_hull = mult_hull
		_sm_rock = mult_rock
		_sm_arr.resize(Blocks.COUNT)
		for id in Blocks.COUNT:
			_sm_arr[id] = mult_hull if Blocks.CLASS[id] == Blocks.CLASS_HULL else mult_rock
	return _damage_sphere_mults(world_pos, radius, amount, _sm_arr, source)


## Sphere damage by the damage matrix (`Damage`): each cell takes `amount` x falloff x the multiplier of its
## layer (armour, hull, rock) for `dtype`. `rock_mult` < 0 = 1.0 for the BEAM rock column. Shields are not
## handled here (`Combat.apply_hit` does that first). Returns the ids of the destroyed cells.
func damage_typed(world_pos: Vector3, radius: float, amount: float, dtype: int, source: Node = null, rock_mult: float = -1.0) -> PackedByteArray:
	var rm := rock_mult if rock_mult >= 0.0 else 1.0
	return _damage_sphere_mults(world_pos, radius, amount, Damage.cell_mults64(dtype, rm), source)


## The part shared by `damage_sphere` and `damage_typed`: `mults` holds the multiplier per block id. The cells the hit
## reaches are computed in the native core (or its twin below); what follows from them happens here, cell by cell.
func _damage_sphere_mults(world_pos: Vector3, radius: float, amount: float, mults: PackedFloat64Array, source: Node) -> PackedByteArray:
	var destroyed := PackedByteArray()
	if invulnerable or grid == null or grid.count == 0:
		return destroyed
	amount /= toughness
	var vs := voxel_size
	var r := maxf(radius / vs, 0.9)
	var c := (to_local(world_pos) - origin_offset) / vs
	var out := PackedFloat64Array()
	if NativeCore.enabled():
		out = NativeCore.damage_cells(grid, c, r, amount, mults, _max_hp, hp_lost)
	if out.is_empty():
		out = _damage_cells_gd(c, r, amount, mults)
	if out.size() == 1:
		return destroyed
	hp_lost = out[0]
	var cells := grid.cells
	var hp := grid.hp
	var fx_calls := 0
	var fx_ok := fx_hook.is_valid()
	for k in range(1, out.size(), 2):
		var i := int(absf(out[k]))
		var h := out[k + 1]
		if ModuleHealth.PART[cells[i]] != 0:
			var a := _module_at(i)
			if a >= 0:  # a module takes the hit as a whole, not cell by cell
				hp_lost -= hp[i] - maxf(h, 0.0)  # paid by `_pay_modules`
				_modules.blast(a, i, hp[i] - h)
				continue
		if h <= 0.0:
			var id := cells[i]
			destroyed.append(id)
			var at := grid.coords(i)
			if fx_ok and fx_calls < 6:
				fx_calls += 1
				fx_hook.call(to_global(origin_offset + (Vector3(at) + Vector3(0.5, 0.5, 0.5)) * vs), id, self)
			hp[i] = 0.0
			grid.set_index(i, 0)
			_removed.append(i)
			_note_lost(id)
			_mark_dirty(at.x, at.y, at.z, 2)
		else:
			if journal != null:  # mp journal: the band of the stored (float32) hp
				var max_hp := _max_hp[cells[i]]
				var old_level := int(floorf(4.0 * hp[i] / max_hp))
				hp[i] = h
				var nb := int(floorf(4.0 * hp[i] / max_hp))
				if nb != old_level:
					journal.on_band(self, i, clampi(nb, 0, 4))
			else:
				hp[i] = h
			if out[k] < 0.0:  # the crack band changed: a new look
				var at := grid.coords(i)
				_mark_dirty(at.x, at.y, at.z, 1)
	if _modules != null:
		_pay_modules(destroyed)
	_on_damaged(amount, source)
	set_physics_process(true)
	return destroyed


## GDScript reference and fallback of `VoxelCore.damage_cells`: every solid cell whose centre lies within `r` of `c` (both
## in cells) takes amount x falloff x mults[id]. Returns [hp_lost after the hit, then per cell in loop order: its padded
## index (negated when its crack band changes), its new hp (<= 0: destroyed)].
func _damage_cells_gd(c: Vector3, r: float, amount: float, mults: PackedFloat64Array) -> PackedFloat64Array:
	var out := PackedFloat64Array([0.0])
	var lost := hp_lost
	var xa := maxi(int(floorf(c.x - r)), 0)
	var xb := mini(int(ceilf(c.x + r)), grid.sx - 1)
	var ya := maxi(int(floorf(c.y - r)), 0)
	var yb := mini(int(ceilf(c.y + r)), grid.sy - 1)
	var za := maxi(int(floorf(c.z - r)), 0)
	var zb := mini(int(ceilf(c.z + r)), grid.sz - 1)
	var cells := grid.cells
	var hp := grid.hp
	var r2 := r * r
	for z in range(za, zb + 1):
		for y in range(ya, yb + 1):
			var i := grid.index(xa, y, z) - 1
			for x in range(xa, xb + 1):
				i += 1
				var id := cells[i]
				if id == 0:
					continue
				var dx := float(x) + 0.5 - c.x
				var dy := float(y) + 0.5 - c.y
				var dz := float(z) + 0.5 - c.z
				var d2 := dx * dx + dy * dy + dz * dz
				if d2 > r2:
					continue
				var d := sqrt(d2)
				var max_hp := _max_hp[id]
				var h := hp[i] - amount * (1.0 - 0.6 * d / r) * mults[id]
				lost += hp[i] - maxf(h, 0.0)
				var banded := h > 0.0 and floorf(4.0 * h / max_hp) != floorf(4.0 * hp[i] / max_hp)
				out.append(-i if banded else i)
				out.append(h)
	out[0] = lost
	return out


## Removes the cells at padded grid `indices` without fx or damage (the wreck crumble); the split search and
## the remesh run in the next physics tick like after damage. Honours `drop_detached`.
func drop_cells(indices: PackedInt32Array) -> int:
	if grid == null:
		return 0
	var n := 0
	for i in indices:
		if grid.cells[i] == 0:
			continue
		var a := _module_at(i)
		if a >= 0:
			n += _break_module(a, false).size()
			continue
		var c := grid.coords(i)
		hp_lost += grid.hp[i]
		grid.hp[i] = 0.0
		_note_lost(grid.cells[i])
		grid.set_index(i, 0)
		_removed.append(i)
		_mark_dirty(c.x, c.y, c.z, 2)
		n += 1
	if n > 0:
		set_physics_process(true)
	return n


## The anchor of the module cell `i` belongs to, -1 for a plain cell.
func _module_at(i: int) -> int:
	if ModuleHealth.PART[grid.cells[i]] == 0:
		return -1
	if _modules == null:
		_modules = ModuleHealth.new(grid)
	return _modules.anchor_of(i)


## Takes what the running hit dealt to modules from them: every cell of one shows the share that is left, and at zero the
## whole module goes at once. The ids of the cells that went are added to `destroyed`.
func _pay_modules(destroyed: PackedByteArray) -> void:
	var hp := grid.hp
	for a: int in _modules.reached():
		var share := _modules.take(grid, a)
		if share == 0.0:
			destroyed.append_array(_break_module(a, true))
			continue
		for i in _modules.cells(a):
			var id := grid.cells[i]
			if id == 0:
				continue
			var full := _max_hp[id]
			var before := hp[i]
			hp[i] = full * share
			hp_lost += before - hp[i]
			var band := int(floorf(4.0 * hp[i] / full))
			if band != int(floorf(4.0 * before / full)):
				if journal != null:  # mp journal
					journal.on_band(self, i, clampi(band, 0, 4))
				var at := grid.coords(i)
				_mark_dirty(at.x, at.y, at.z, 1)


## Every cell of the module at `a` goes now, with one break effect (the anchor's id, at its middle) if `fx`. Returns
## the ids of the cells.
func _break_module(a: int, fx: bool) -> PackedByteArray:
	var ids := PackedByteArray()
	var anchor_id := grid.cells[a]
	var middle := Vector3.ZERO
	var hp := grid.hp
	for i in _modules.cells(a):
		var id := grid.cells[i]
		if id == 0:
			continue
		var at := grid.coords(i)
		middle += Vector3(at) + Vector3(0.5, 0.5, 0.5)
		ids.append(id)
		hp_lost += hp[i]
		hp[i] = 0.0
		grid.set_index(i, 0)
		_removed.append(i)
		_note_lost(id)
		_mark_dirty(at.x, at.y, at.z, 2)
	if fx and fx_hook.is_valid() and not ids.is_empty():
		fx_hook.call(to_global(origin_offset + middle / ids.size() * voxel_size), anchor_id, self)
	return ids


## Kinetic punch line: walks the grid from `world_from` along `dir` (VoxelDDA, at most `max_cells` solid
## cells) and spends `budget` (nominal damage) on the cells in order; a cell takes min(budget, hp / mult)
## of it, so a removed cell costs what its hit points are worth against `dtype`. A module cell takes the full cell's worth
## into its module (`ModuleHealth`), as far as the module still needs it. Stops when the budget is
## spent. A line of removed cells through a thin neck lets the split code part the body.
## Returns {"destroyed": PackedByteArray, "left": float budget, "cells": int touched, "exit": Vector3 world}.
func damage_line(world_from: Vector3, dir: Vector3, budget: float, dtype: int, source: Node = null, max_cells: int = 24) -> Dictionary:
	var destroyed := PackedByteArray()
	var result := {"destroyed": destroyed, "left": budget, "cells": 0, "exit": world_from}
	if invulnerable or grid == null or grid.count == 0 or budget <= 0.0 or dir.length_squared() < 1e-12:
		return result
	var vs := voxel_size
	var c0 := (to_local(world_from) - origin_offset) / vs
	var ld := (global_transform.basis.orthonormalized().inverse() * dir).normalized()
	var walk := VoxelDDA.walk(grid, c0, ld, max_cells)
	if walk.is_empty():
		return result
	var mults := Damage.cell_mults64(dtype, 1.0)
	var hp := grid.hp
	var fx_ok := fx_hook.is_valid()
	var fx_calls := 0
	var left := budget
	var touched := 0
	var last := -1
	for i in walk:
		if left <= 1e-6:
			break
		var id := grid.cells[i]
		var mult := mults[id]
		if mult <= 1e-6:
			continue
		var a := _module_at(i)
		if a >= 0:
			var use := minf(left, minf(Blocks.HP[id], _modules.rest(grid, a, i)) * toughness / mult)
			_modules.line(a, i, use * mult / toughness)
			left -= use
			touched += 1
			last = i
			continue
		var cc := grid.coords(i)
		var max_hp: float = Blocks.HP[id]
		var need := hp[i] * toughness / mult
		var spend := minf(left, need)
		var old_level := int(floorf(4.0 * hp[i] / max_hp))
		var h := hp[i] - spend * mult / toughness
		left -= spend
		touched += 1
		last = i
		hp_lost += hp[i] - maxf(h, 0.0)
		if spend >= need - 1e-9:
			destroyed.append(id)
			if fx_ok and fx_calls < 6:
				fx_calls += 1
				fx_hook.call(to_global(origin_offset + (Vector3(cc) + Vector3(0.5, 0.5, 0.5)) * vs), id, self)
			hp[i] = 0.0
			grid.set_index(i, 0)
			_removed.append(i)
			_note_lost(id)
			_mark_dirty(cc.x, cc.y, cc.z, 2)
		else:
			hp[i] = h
			if journal != null:  # mp journal: the band of the stored (float32) hp
				var nb := int(floorf(4.0 * hp[i] / max_hp))
				if nb != old_level:
					journal.on_band(self, i, clampi(nb, 0, 4))
			if int(floorf(4.0 * h / max_hp)) != old_level:
				_mark_dirty(cc.x, cc.y, cc.z, 1)
	if _modules != null:
		_pay_modules(destroyed)
	result["destroyed"] = destroyed
	result["left"] = left
	result["cells"] = touched
	if last >= 0:
		# Far face of the last cell touched: where the line leaves it.
		var lc := grid.coords(last)
		var t_out := INF
		for a in 3:
			if absf(ld[a]) > 1e-12:
				var edge := float(lc[a] + (1 if ld[a] > 0.0 else 0))
				t_out = minf(t_out, (edge - c0[a]) / ld[a])
		if t_out < INF:
			result["exit"] = to_global(origin_offset + (c0 + ld * t_out) * vs)
		_on_damaged(budget - left, source)
		set_physics_process(true)
	return result


@warning_ignore("integer_division")
func _mark_dirty(x: int, y: int, z: int, level: int) -> void:
	var cxa := maxi(x - 1, 0) / CHUNK
	var cxb := mini(x + 1, grid.sx - 1) / CHUNK
	var cya := maxi(y - 1, 0) / CHUNK
	var cyb := mini(y + 1, grid.sy - 1) / CHUNK
	var cza := maxi(z - 1, 0) / CHUNK
	var czb := mini(z + 1, grid.sz - 1) / CHUNK
	for cz in range(cza, czb + 1):
		for cy in range(cya, cyb + 1):
			for cx in range(cxa, cxb + 1):
				var ci := cx + _ncx * (cy + _ncy * cz)
				if _dirty[ci] < level:
					_dirty[ci] = level
	_dirty_any = true
	shape_rev += 1
	if skin != null:
		skin.touch(Vector3i(x, y, z), Vector3i(x, y, z))


## Meshes the cells from `mn` to `mx` anew (a modelled part went or came: MountSystem).
func redraw_cells(mn: Vector3i, mx: Vector3i) -> void:
	_mark_region_dirty(mn, mx, 1)
	_refresh_processing()  # a settled body has its tick off


@warning_ignore("integer_division")
func _mark_region_dirty(mn: Vector3i, mx: Vector3i, level: int) -> void:
	var cxa := maxi(mn.x - 1, 0) / CHUNK
	var cxb := mini(mx.x + 1, grid.sx - 1) / CHUNK
	var cya := maxi(mn.y - 1, 0) / CHUNK
	var cyb := mini(mx.y + 1, grid.sy - 1) / CHUNK
	var cza := maxi(mn.z - 1, 0) / CHUNK
	var czb := mini(mx.z + 1, grid.sz - 1) / CHUNK
	for cz in range(cza, czb + 1):
		for cy in range(cya, cyb + 1):
			for cx in range(cxa, cxb + 1):
				var ci := cx + _ncx * (cy + _ncy * cz)
				if _dirty[ci] < level:
					_dirty[ci] = level
	_dirty_any = true
	shape_rev += 1
	if skin != null:
		skin.touch(mn, mx)


# --- tick -------------------------------------------------------------------------------

func _physics_process(delta: float) -> void:
	if grid == null:
		return
	age += delta
	var changed := false
	_in_tick = true
	if not _inflight.is_empty() or not _ready_results.is_empty():
		_apply_results(mesh_budget_ms)
	if not _collider_queue.is_empty():
		_apply_colliders(collider_budget_ms)
	if _removed.size() > 0:
		changed = true
		var removed := _removed
		_removed = PackedInt32Array()
		if journal != null:  # mp journal
			journal.on_removed(self, removed)
		var pt := PerfProbe.begin()
		var pn := PerfProbe.nested_ms() if pt != 0 else 0.0
		var sr := _split_off(removed)
		if pt != 0:
			# The SPLIT slot stays exclusive (the check cost): piece setup inside the split is already counted as remesh/collider.
			var wall_ms := float(Time.get_ticks_usec() - pt) * 0.001
			PerfProbe._acc[PerfProbe.Slot.SPLIT] += wall_ms - (PerfProbe.nested_ms() - pn)
			# B7 counts split ticks (a piece body was made), with the inclusive cost; every removal tick is only a check.
			PerfProbe.note_check()
			if (sr["pieces"] as int) > 0:
				PerfProbe.note_split(wall_ms, sr["pieces"] as int, sr["parts"] as int, sr["cells_max"] as int)
			if (sr["dropped"] as int) > 0:
				PerfProbe.note_drop(sr["dropped"] as int)
	if _dirty_any:
		_rebuild_dirty()
	_in_tick = false
	step_force = Vector3.ZERO
	step_torque = Vector3.ZERO
	if changed:
		update_mass()
		_lost = _losing
		_losing = PackedByteArray()
		_on_voxels_changed()
		voxels_changed.emit()
		_lost = PackedByteArray()
		if grid.count == 0:
			queue_free()
			return
	if is_debris and grid.count < 8 and age >= Tuning.g().debris_small_life:
		queue_free()
		return
	_refresh_processing()


func _refresh_processing() -> void:
	var keep := _removed.size() > 0 or _dirty_any or not _inflight.is_empty() or not _ready_results.is_empty() or not _collider_queue.is_empty() or _needs_tick() or (is_debris and grid.count < 8)
	set_physics_process(keep)


## Looks for parts the removal of `removed` cut loose and makes piece bodies of them (or drops them, `drop_detached`).
## Returns {"parts": separated parts, "pieces": piece bodies made, "dropped": parts that made no body, "cells_max": biggest part}.
func _split_off(removed: PackedInt32Array) -> Dictionary:
	var a := anchor if (anchor >= 0 and grid.cells[anchor] != 0) else -1
	var parts: Array[PackedInt32Array] = []
	if not holds_together:
		parts = grid.find_detached(removed, a)
	var res := {"parts": parts.size(), "pieces": 0, "dropped": 0, "cells_max": 0}
	if parts.is_empty():
		return res
	var t := Tuning.g()
	var frozen := freeze
	var parent_com := com_world()
	var lv := linear_velocity
	var av := angular_velocity
	var xf := global_transform
	var vs := voxel_size
	var fx_ok := fx_hook.is_valid()
	var host: Node = debris_parent if (debris_parent != null and is_instance_valid(debris_parent)) else get_parent()
	var part_ordinal := -1  # mp journal
	var pieces := 0
	var dropped := 0
	var cells_max := 0
	# A piece is built in this call only while the cells of the pieces built so far stay within `split_sync_cells`; a bigger one
	# gets its first build over the next ticks (decided by count, never by time; without async meshing everything stays sync).
	var sync_left := t.split_sync_cells
	for part in parts:
		part_ordinal += 1  # mp journal
		cells_max = maxi(cells_max, part.size())
		var ghp := grid.hp
		for pi: int in part:
			hp_lost += ghp[pi]
			_note_lost(grid.cells[pi])
		var small_ids := PackedByteArray()
		if fx_ok and part.size() < 3:
			for i in part:
				small_ids.append(grid.cells[i])
		var ex := grid.extract(part)
		BeamCast.invalidate()  # extract may give this grid another cell array
		var mn: Vector3i = ex["min"]
		var mx: Vector3i = ex["max"]
		_mark_region_dirty(mn, mx, 2)
		var pg: VoxelGrid = ex["grid"]
		if drop_detached:
			if fx_ok and part.size() < 3:
				for k in part.size():
					fx_hook.call(cell_world(part[k]), small_ids[k], self)
			dropped += 1
			continue
		if pg.count < 3:
			if fx_ok:
				for k in part.size():
					fx_hook.call(cell_world(part[k]), small_ids[k], self)
			dropped += 1
			continue
		if host == null or not is_inside_tree():
			dropped += 1
			continue
		pieces += 1
		var piece := VoxelBody.new()
		piece.is_debris = true
		piece.faction = faction
		piece.toughness = toughness
		piece.source_body = self
		piece.voxel_size = vs
		piece.origin_offset = origin_offset + Vector3(mn) * vs
		piece._offset_fixed = true
		host.add_child(piece)
		piece.global_transform = xf
		var first_sync := not async_meshing or pg.count <= sync_left
		if first_sync:
			sync_left -= pg.count
		piece.setup(pg, vs, pg.count > 3000, first_sync)
		if skin != null and pg.count >= HullSkin.PIECE_CELLS_MIN:
			HullSkin.attach(piece, skin.source, skin.offset + mn)
		piece.reset_physics_interpolation()
		if journal != null:  # mp journal
			piece.journal = journal
		if not piece.freeze:
			if _split_rng == null:  # mp journal: the host stream of the split velocities (was Rand.cosmetic)
				_split_rng = Rand.make()
			var sr := _split_rng
			var pc := piece.com_world()
			var rel := pc - parent_com
			var dir := rel.normalized() if rel.length_squared() > 1e-8 else Vector3(sr.randf() - 0.5, sr.randf() - 0.5, sr.randf() - 0.5).normalized()
			var base_v := Vector3.ZERO if frozen else lv + av.cross(rel)
			piece.linear_velocity = base_v + dir * t.detach_push
			piece.angular_velocity = (Vector3.ZERO if frozen else av) + Vector3(sr.randf_range(-1.0, 1.0), sr.randf_range(-1.0, 1.0), sr.randf_range(-1.0, 1.0)) * 0.4
		if journal != null:  # mp journal: after the velocities, the event carries them
			journal.on_split(self, part_ordinal, piece, part)
		if piece_hook.is_valid():
			piece_hook.call(piece)
	if pieces > 0:
		far_lod.on_split()
	res["pieces"] = pieces
	res["dropped"] = dropped
	res["cells_max"] = cells_max
	return res


# --- chunks -----------------------------------------------------------------------------

## The chunks `src` is up to date with: its mesh and detail are the ones this body would build (a wreck of the ship that just
## died, at a quarter of the cost), so only the collision boxes are made here. The others stay dirty.
@warning_ignore("integer_division")
func _take_over(src: VoxelBody) -> void:
	if use_trimesh or src.voxel_size != voxel_size or src.origin_offset != origin_offset or src.faction != faction \
			or src._look != _look or src._chunk_mesh.size() != _chunk_mesh.size() or not src._ready_results.is_empty():
		return
	for ci in _chunk_mesh.size():
		if src._dirty[ci] != 0 or src._inflight.has(ci):
			continue
		_dirty[ci] = 0
		var at := Vector3i(ci % _ncx, ci / _ncx % _ncy, ci / (_ncx * _ncy))
		var from := src._chunk_mesh[ci] as MeshInstance3D
		if from != null and from.mesh != null:
			_chunk_node(ci).mesh = from.mesh
		if src._detail != null:
			_set_detail(at, src._detail.chunk(at))
		var c := at * CHUNK
		var snap := MeshSnap.take(grid, c.x, c.y, c.z, mini(c.x + CHUNK, grid.sx), mini(c.y + CHUNK, grid.sy), mini(c.z + CHUNK, grid.sz))
		var space := _leave_space()
		_apply_collider(ci, {"res": {}, "boxes": VoxelMesher.boxes_snap(snap)})
		_enter_space(space)


## The first build of a hull made ahead (`HullBuild`): its meshes are shown as they are, nothing is meshed here.
func _take_built(b: HullBuild) -> void:
	b.finish()
	var space := _leave_space()
	for ci in _chunk_mesh.size():
		_dirty[ci] = 0
		if b.meshes[ci] != null:
			_chunk_node(ci).mesh = b.meshes[ci]
		@warning_ignore("integer_division")
		var at := Vector3i(ci % _ncx, ci / _ncx % _ncy, ci / (_ncx * _ncy))
		_set_detail(at, b.details[ci])
		_apply_collider(ci, {"res": {}, "boxes": b.boxes[ci]})
	_enter_space(space)


## Dispatches every dirty chunk (one job per chunk at a time; a chunk dirtied while its job runs
## stays dirty and is dispatched again when the job returns). `sync` builds on the main thread.
func _rebuild_dirty(sync := false) -> void:
	_dirty_any = false
	var run_sync := sync or not async_meshing
	if not run_sync:
		Blocks.color(0)  # fills the lazy colour table before any worker reads it
	var started := 0
	var hidden := mounts.hidden_cells() if mounts != null else PackedInt32Array()
	for cz in _ncz:
		for cy in _ncy:
			for cx in _ncx:
				var ci := cx + _ncx * (cy + _ncy * cz)
				var level := _dirty[ci]
				if level == 0:
					continue
				if _inflight.has(ci):
					_dirty_any = true  # redispatch once the running job is applied
					continue
				if not run_sync and started > 0 and not _budget_left(Budget.DISPATCH, dispatch_budget_ms):
					_dirty_any = true  # over budget: the rest goes out next tick
					continue
				_dirty[ci] = 0
				started += 1
				var t0 := Time.get_ticks_usec()
				_dispatch(cx, cy, cz, ci, level, run_sync, hidden)
				if not run_sync:
					_charge(Budget.DISPATCH, t0)


func _dispatch(cx: int, cy: int, cz: int, ci: int, level: int, sync: bool, hidden: PackedInt32Array) -> void:
	var x0 := cx * CHUNK
	var y0 := cy * CHUNK
	var z0 := cz * CHUNK
	var pt := PerfProbe.begin()
	var snap := MeshSnap.take(grid, x0, y0, z0, mini(x0 + CHUNK, grid.sx), mini(y0 + CHUNK, grid.sy), mini(z0 + CHUNK, grid.sz))
	snap.hide(grid, hidden)
	var want_faces := level >= 2 and use_trimesh
	var want_boxes := level >= 2 and not use_trimesh
	var layers := FactionKits.get_kit(faction).role_layer()
	if sync:
		var r := MeshJobs.compute(snap, ci, _epoch, level, voxel_size, origin_offset, want_faces, want_boxes, layers)
		PerfProbe.add(PerfProbe.Slot.REMESH, pt)
		_apply(r)
		_apply_colliders(-1.0)
		return
	var task := WorkerThreadPool.add_task(MeshJobs.run.bind(_jobs, snap, ci, _epoch, level, voxel_size, origin_offset, want_faces, want_boxes, layers))
	_task_ids[ci] = task
	_inflight[ci] = level
	jobs_in_flight += 1
	PerfProbe.add(PerfProbe.Slot.REMESH, pt)


## Applies finished jobs to the scene (main thread only) until `budget_ms` is spent (at least one);
## negative: all of them. The rest stays in `_ready_results` for the next tick.
func _apply_results(budget_ms := -1.0) -> void:
	for r in _jobs.take():
		var ci: int = r["ci"]
		if _task_ids.has(ci):
			WorkerThreadPool.wait_for_task_completion(_task_ids[ci] as int)  # returns at once, frees the task
			_task_ids.erase(ci)
		if _inflight.has(ci):
			_inflight.erase(ci)
			jobs_in_flight -= 1
		_ready_results.append(r)
	var n := 0
	for r in _ready_results:
		if budget_ms >= 0.0 and n > 0 and not _budget_left(Budget.MESH, budget_ms):
			break
		n += 1
		if (r["epoch"] as int) == _epoch:
			var t0 := Time.get_ticks_usec()
			_apply(r)
			_charge(Budget.MESH, t0)
			PerfProbe.count(PerfProbe.Slot.WORKER, r["ms"] as float)
	_ready_results = _ready_results.slice(n)


## Waits for all running chunk jobs of this body and applies them, until the body is clean.
## For tests and anything that needs the meshes to match the grid right now.
func flush_meshing() -> void:
	while true:
		_wait_tasks()
		_apply_results()
		_apply_colliders(-1.0)
		if _inflight.is_empty() and not _dirty_any and _collider_queue.is_empty() and _ready_results.is_empty():
			break
		_rebuild_dirty()
	if _detail != null:
		_detail.flush()


## Waits for running jobs and throws their results away (free, re-setup).
func _wait_tasks() -> void:
	for ci: int in _task_ids.keys():
		WorkerThreadPool.wait_for_task_completion(_task_ids[ci] as int)
	_task_ids.clear()


func _cancel_jobs() -> void:
	_wait_tasks()
	for ci: int in _inflight.keys():
		jobs_in_flight -= 1
		if ci < _dirty.size():
			_dirty[ci] = maxi(_dirty[ci], _inflight[ci] as int)
			_dirty_any = true
	_task_ids.clear()
	_inflight.clear()
	_collider_queue.clear()
	_ready_results.clear()
	_jobs.take()


func _exit_tree() -> void:
	_cancel_jobs()


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		_cancel_jobs()
	elif what == NOTIFICATION_ENTER_TREE:
		BeamCast.add(self)
		if _look != Look.level:
			look_changed()  # the look was switched while the body was out of the tree (the home system, while away)
	elif what == NOTIFICATION_EXIT_TREE:
		BeamCast.remove(self)


func _apply(r: Dictionary) -> void:
	var ci: int = r["ci"]
	var level: int = r["level"]
	var res: Dictionary = r["res"]
	var pt := PerfProbe.begin()
	if res.is_empty():
		var mi: MeshInstance3D = _chunk_mesh[ci]
		if mi != null:
			mi.mesh = null
	else:
		var am := ArrayMesh.new()
		am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, res["arrays"] as Array, [], {}, VoxelMesher.SURFACE_FLAGS)
		_chunk_node(ci).mesh = am
	@warning_ignore("integer_division")
	var at := Vector3i(ci % _ncx, ci / _ncx % _ncy, ci / (_ncx * _ncy))
	_set_detail(at, res.get("detail", {}) as Dictionary)
	PerfProbe.add(PerfProbe.Slot.REMESH, pt)
	PerfProbe.count(PerfProbe.Slot.CHUNKS)
	if level >= 2:
		_collider_queue[ci] = r


## The mesh instance of chunk `ci`, made on first use, with the body's current material.
func _chunk_node(ci: int) -> MeshInstance3D:
	var mi: MeshInstance3D = _chunk_mesh[ci]
	if mi == null:
		mi = MeshInstance3D.new()
		add_child(mi)
		mi.visible = not far_lod.showing and not _skinned()
		_chunk_mesh[ci] = mi
	mi.material_override = _get_material(voxel_size, faction)
	return mi


func _set_detail(at: Vector3i, detail: Dictionary) -> void:
	if _detail == null:
		if detail.is_empty():
			return
		_detail = DetailLayer.new(voxel_size, origin_offset, CHUNK)
		_detail.visible = not far_lod.showing and not _skinned()
		add_child(_detail)
	_detail.set_chunk(at, detail, _get_material(voxel_size, faction), faction)


## Adds the queued chunk colliders until `budget_ms` is spent (at least one); negative: all of them.
func _apply_colliders(budget_ms: float) -> void:
	if _collider_queue.is_empty():
		return
	var done: Array[int] = []
	var space := _leave_space()
	for ci: int in _collider_queue.keys():
		if budget_ms >= 0.0 and not done.is_empty() and not _budget_left(Budget.COLLIDER, budget_ms):
			break
		var t0 := Time.get_ticks_usec()
		_apply_collider(ci, _collider_queue[ci] as Dictionary)
		_charge(Budget.COLLIDER, t0)
		done.append(ci)
	_enter_space(space)
	for ci in done:
		_collider_queue.erase(ci)


## Jolt rebuilds the whole compound shape of a body in the physics space for every box added or removed, and only once
## for a body that enters it: colliders are swapped outside the space. Only inside a body tick: done after the physics
## step, the node would not be synced for that step, and every step (`flush_meshing` in a loop) never. Returns the
## space to give to `_enter_space`, invalid when the body stays in.
func _leave_space() -> RID:
	if not _in_tick or not is_inside_tree():
		return RID()
	var space := PhysicsServer3D.body_get_space(get_rid())
	PhysicsServer3D.body_set_space(get_rid(), RID())
	return space


## Back into the space. A live shape change wakes the body, so this does too.
func _enter_space(space: RID) -> void:
	if not space.is_valid():
		return
	PhysicsServer3D.body_set_space(get_rid(), space)
	sleeping = false
	if step_force != Vector3.ZERO:
		apply_central_force(step_force)
	if step_torque != Vector3.ZERO:
		apply_torque(step_torque)


func _apply_collider(ci: int, r: Dictionary) -> void:
	var res: Dictionary = r["res"]
	var pt := PerfProbe.begin()
	var owners: PackedInt32Array = _chunk_owners[ci]
	for o in owners:
		remove_shape_owner(o)
	owners = PackedInt32Array()
	if use_trimesh:
		var faces: PackedVector3Array = res.get("faces", r.get("faces", PackedVector3Array()))
		if faces.size() >= 3:
			var shape := ConcavePolygonShape3D.new()
			shape.backface_collision = true
			shape.set_faces(faces)
			var o := create_shape_owner(self)
			shape_owner_add_shape(o, shape)
			owners.append(o)
	else:
		var bx: PackedInt32Array = r["boxes"]
		var vs := voxel_size
		for b in range(0, bx.size(), 6):
			var sz := Vector3i(bx[b + 3], bx[b + 4], bx[b + 5])
			var shape: BoxShape3D = _box_cache.get(sz)
			if shape == null:
				shape = BoxShape3D.new()
				shape.size = Vector3(sz) * vs
				_box_cache[sz] = shape
			var o := create_shape_owner(self)
			shape_owner_add_shape(o, shape)
			var centre := Vector3(bx[b], bx[b + 1], bx[b + 2]) + Vector3(sz) * 0.5
			shape_owner_set_transform(o, Transform3D(Basis.IDENTITY, origin_offset + centre * vs))
			owners.append(o)
	_chunk_owners[ci] = owners
	PerfProbe.add(PerfProbe.Slot.COLLIDER, pt)


## One material per (voxel size, faction): the voxel size fixes how many voxels one tile spans (Tuning "Look"),
## the faction kit gives the grade, surface parameters and the glow colour of every tile layer.
static func _get_material(vs: float, kit_id: int = FactionKits.WORLD) -> ShaderMaterial:
	var key := roundi(vs * 1000.0) * 16 + kit_id
	var m: ShaderMaterial = _materials.get(key)
	if m == null:
		var t := Tuning.g()
		var kit := FactionKits.get_kit(kit_id)
		m = ShaderMaterial.new()
		m.shader = load("res://src/voxel/voxel.gdshader") as Shader
		m.set_shader_parameter("albedo_tex", TileLibrary.albedo())
		m.set_shader_parameter("emit_tex", TileLibrary.emission())
		m.set_shader_parameter("voxels_per_tile", t.tile_voxels_rock if vs >= 0.99 else t.tile_voxels_ship)
		m.set_shader_parameter("albedo_gain", t.look_albedo_gain * kit.albedo_gain * (kit.big_gain if vs >= 0.99 else 1.0))
		var tint := t.rock_tint if vs >= 0.99 else t.ship_tint
		m.set_shader_parameter("albedo_tint", Vector3(tint.r * kit.tint.r, tint.g * kit.tint.g, tint.b * kit.tint.b))
		m.set_shader_parameter("emission_energy", t.look_emission_energy * kit.emission_energy / FactionKit.REFERENCE_ENERGY)
		m.set_shader_parameter("paint_emission_gain", t.paint_emission_gain)
		m.set_shader_parameter("roughness_value", kit.roughness)
		m.set_shader_parameter("specular_value", kit.specular)
		var glow := kit.glow_layers()
		glow.resize(GLOW_SLOTS)
		m.set_shader_parameter("glow_by_layer", glow)
		_materials[key] = m
		if Look.on():
			Surface.dress(m, vs, kit_id)
	return m


## After a switch of the look: every voxel material gets the shader (and parameters) of the level, in place.
static func refresh_materials() -> void:
	for key: int in _materials:
		var m := _materials[key] as ShaderMaterial
		if Look.on():
			Surface.dress(m, float(key / 16) / 1000.0, key % 16)
		else:
			m.shader = load("res://src/voxel/voxel.gdshader") as Shader


## After a switch of the look: builds every chunk again and waits for it (the two levels have different mesh formats).
func look_changed() -> void:
	_look = Look.level
	if grid != null:
		set_faction(faction)
		flush_meshing()
