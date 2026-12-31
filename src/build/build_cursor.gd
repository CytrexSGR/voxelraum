class_name BuildCursor
extends RefCounted
## State and math of building by steps, axes and faces (docs/plan-build-step.md rules 1-3, 5-7): the stepped ghost, the
## locked axes and the size of the block. No scene tree, no input: BuildMode feeds it bases, cells and rays.
## Positions are kept in body-local metres (like the mirror planes), so grid growth does not move them.
## "Grid space" is in cell units of the body's present grid, cell c spanning [c, c + 1].

## How far beyond the grid the ghost may go, cells.
const REACH := 24
## The cursor may wander this far from the last step before the mouse takes over, pixels.
const MOUSE_SLACK := 14.0
## Above this |cos| between view and the up axis the camera looks straight up or down (the orbit's steepest pitch is).
const STRAIGHT := 0.97
const _AXIS_NAMES := "XYZ"

var stepped := false
## Bit 0 = x, 1 = y, 2 = z of the body's grid.
var locks := 0
## Cells per body axis.
var size := Vector3i.ONE
## Blocks per side of the chosen large piece (docs/plan-parts.md): kept over blocks and build sessions, End leaves it.
var piece := 1
## Grid direction of the last step, zero before the first one.
var last_step := Vector3i.ZERO
var ref_cursor := Vector2.ZERO

var _pos := Vector3.ZERO
var _lock_pos := Vector3.ZERO


# --- rule 1: axes ----------------------------------------------------------------------------------

## [right, up, away] as grid directions of a body with basis `body_basis`, seen through a camera with basis `cam_basis`.
static func axes(body_basis: Basis, cam_basis: Basis, world_up := Vector3.UP) -> Array[Vector3i]:
	var grid_axes := body_basis.orthonormalized()
	var cam := cam_basis.orthonormalized()
	var forward := -cam.z
	var u := 0
	for a in range(1, 3):
		if absf(grid_axes[a].dot(world_up)) > absf(grid_axes[u].dot(world_up)):
			u = a
	var r := (u + 1) % 3
	var w := (u + 2) % 3
	if absf(grid_axes[w].dot(cam.x)) > absf(grid_axes[r].dot(cam.x)):
		var t := r
		r = w
		w = t
	var view := forward.dot(grid_axes[w])
	if absf(forward.dot(grid_axes[u])) > STRAIGHT or absf(view) < 0.05:
		view = cam.y.dot(grid_axes[w])
	return [_dir(r, grid_axes[r].dot(cam.x)), _dir(u, grid_axes[u].dot(world_up)), _dir(w, view)]


static func _dir(axis: int, sgn: float) -> Vector3i:
	var out := Vector3i.ZERO
	out[axis] = -1 if sgn < 0.0 else 1
	return out


# --- rules 2 and 3: the stepped ghost --------------------------------------------------------------

## Body-local metres of the centre of cell `c`.
static func cell_to_metres(body: VoxelBody, c: Vector3i) -> Vector3:
	return body.origin_offset + (Vector3(c) + Vector3(0.5, 0.5, 0.5)) * body.voxel_size


static func metres_to_cell(body: VoxelBody, p: Vector3) -> Vector3i:
	var g := (p - body.origin_offset) / body.voxel_size
	return Vector3i(floori(g.x), floori(g.y), floori(g.z))


static func clamp_cell(g: VoxelGrid, c: Vector3i) -> Vector3i:
	var lo := Vector3i.ONE * -REACH
	return c.clamp(lo, Vector3i(g.sx, g.sy, g.sz) - Vector3i.ONE - lo)


## The ghost's cell in the body's present grid.
func cell(body: VoxelBody) -> Vector3i:
	return metres_to_cell(body, _pos)


func _move_to(body: VoxelBody, c: Vector3i) -> void:
	_pos = cell_to_metres(body, clamp_cell(body.grid, c))


## Enters the stepped ghost at `from` (locked axes keep their coordinate).
func start(body: VoxelBody, from: Vector3i, cursor: Vector2) -> void:
	stepped = true
	_move_to(body, apply_locks(body, from))
	take_reference(cursor)


## One cell along the grid direction `dir`. "" when done, else why not.
func step(body: VoxelBody, dir: Vector3i, cursor: Vector2) -> String:
	take_reference(cursor)
	var a := dir.abs().max_axis_index()
	if is_locked(a):
		return _locked_text(a)
	last_step = dir
	_move_to(body, cell(body) + dir)
	return ""


## Rule 4: on by the block's own size in the direction of the last step (none yet: along `normal`), counted in pieces of
## `n` blocks. "" or why not.
func advance(body: VoxelBody, normal: Vector3i, n := 1) -> String:
	var dir := last_step if last_step != Vector3i.ZERO else normal
	if dir == Vector3i.ZERO:
		return ""
	var a := dir.abs().max_axis_index()
	if is_locked(a):
		return _locked_text(a)
	_move_to(body, cell(body) + dir * mini(size[a], side_limit(a, normal, n)) * n)
	return ""


func take_reference(cursor: Vector2) -> void:
	ref_cursor = cursor


func mouse_moved(cursor: Vector2) -> bool:
	return cursor.distance_to(ref_cursor) > MOUSE_SLACK


## Back to the mouse. Locks and size stay.
func leave() -> void:
	stepped = false
	last_step = Vector3i.ZERO


# --- rule 5: size ----------------------------------------------------------------------------------

## The longest side along `axis` for a face with `normal`, counted in pieces of `n` blocks.
static func side_limit(axis: int, normal: Vector3i, n := 1) -> int:
	@warning_ignore("integer_division")
	return (Tuning.g().build_box_max_depth if normal[axis] != 0 else BuildMode.BOX_REACH) / n


## Grows (`delta` > 0) or shrinks the block along a body axis.
func resize(axis: int, delta: int, normal: Vector3i, n := 1) -> void:
	size[axis] = clampi(size[axis] + delta, 1, side_limit(axis, normal, n))


## [min, max] inclusive cells of the sized block at `anchor`: centred in the face plane (an even side reaches one further
## in the positive grid direction), outward from `anchor` along `normal`. With `n` above 1 the size counts pieces.
func size_box(anchor: Vector3i, normal: Vector3i, n := 1) -> Array[Vector3i]:
	return size_box_from(BuildPieces.centred(anchor, normal, n), normal, n)


## The same grown from the first piece, whose low corner is `first`.
func size_box_from(first: Vector3i, normal: Vector3i, n: int) -> Array[Vector3i]:
	var mn := first
	var mx := first
	for a in 3:
		var k := mini(size[a], side_limit(a, normal, n))
		if normal[a] < 0:
			mn[a] = first[a] - (k - 1) * n
		elif normal[a] == 0:
			@warning_ignore("integer_division")
			mn[a] = first[a] - (k - 1) / 2 * n
		mx[a] = mn[a] + k * n - 1
	return [mn, mx]


## End: size 1 x 1 x 1 and all axes free.
func reset() -> void:
	size = Vector3i.ONE
	locks = 0


# --- rule 6: match face ----------------------------------------------------------------------------

## A filled cell that is neither a module's nor a prop.
static func is_plain(g: VoxelGrid, c: Vector3i) -> bool:
	var id := g.get_at(c.x, c.y, c.z)
	if id == 0 or Modules.is_filler(id) or BuildMode.is_unit(id):
		return false
	return id != Blocks.LIGHT or Modules.find_anchor(g, c) == Modules.NONE


## The flat face of plain blocks around `start` that looks along `normal`: {"cells": Array[Vector3i] (the filled cells,
## `start` first), "over": bool}. "over" = there are more than `cap`; the walk stops there with `cap` cells.
static func face_region(g: VoxelGrid, start_cell: Vector3i, normal: Vector3i, cap: int) -> Dictionary:
	var cells: Array[Vector3i] = []
	var seen := {start_cell: true}
	var queue: Array[Vector3i] = [start_cell]
	var head := 0
	var n := normal.abs().max_axis_index()
	while head < queue.size():
		var c := queue[head]
		head += 1
		var front := c + normal
		if not is_plain(g, c) or g.get_at(front.x, front.y, front.z) != 0:
			continue
		if cells.size() >= cap:
			return {"cells": cells, "over": true}
		cells.append(c)
		for a in 3:
			if a == n:
				continue
			for s: int in [-1, 1]:
				var next := c
				next[a] += s
				if not seen.has(next):
					seen[next] = true
					queue.append(next)
	return {"cells": cells, "over": false}


# --- rule 7: axis locks ----------------------------------------------------------------------------

func is_locked(axis: int) -> bool:
	return (locks & (1 << axis)) != 0


static func _locked_text(axis: int) -> String:
	return "%s axis is locked" % _AXIS_NAMES[axis]


## Locks or frees `axis`; a lock keeps the coordinate of `at`, the cell the ghost shows. Returns whether it is locked now.
func toggle_lock(axis: int, body: VoxelBody, at: Vector3i) -> bool:
	locks ^= 1 << axis
	if is_locked(axis):
		_lock_pos[axis] = cell_to_metres(body, at)[axis]
	return is_locked(axis)


## `c` with every locked coordinate put back.
func apply_locks(body: VoxelBody, c: Vector3i) -> Vector3i:
	var held := metres_to_cell(body, _lock_pos)
	var out := c
	for a in 3:
		if is_locked(a):
			out[a] = held[a]
	return out


## [origin, direction] of a world ray in the grid space of `body`, whose global transform is `xform`.
static func to_grid_ray(xform: Transform3D, body: VoxelBody, from: Vector3, dir: Vector3) -> Array[Vector3]:
	var o := (xform.affine_inverse() * from - body.origin_offset) / body.voxel_size
	return [o, xform.basis.inverse() * dir]


## The cell under a grid-space ray when only the axes outside `locked` are free, the others held at `through`:
## {"cell": Vector3i}. One free axis: the point of that line nearest to the ray; two: the ray's crossing of that plane;
## none: `through`. {} with all three free (pick as usual) and when the ray is parallel to the line or plane or
## points away from it.
static func ray_on_free(o: Vector3, d: Vector3, through: Vector3i, locked: int) -> Dictionary:
	var free: Array[int] = []
	var held: Array[int] = []
	for a in 3:
		if (locked & (1 << a)) != 0:
			held.append(a)
		else:
			free.append(a)
	if free.size() == 3:
		return {}
	if free.is_empty():
		return {"cell": through}
	var dn := d.normalized()
	var centre := Vector3(through) + Vector3(0.5, 0.5, 0.5)
	var p := centre
	if free.size() == 1:
		var f := free[0]
		var across := 1.0 - dn[f] * dn[f]
		if across < 1e-4:
			return {}
		var rel := centre - o
		var along := (dn[f] * dn.dot(rel) - rel[f]) / across
		if dn.dot(rel) + along * dn[f] < 0.0:
			return {}
		p[f] += along
	else:
		var k := held[0]
		if absf(dn[k]) < 1e-5:
			return {}
		var t := (centre[k] - o[k]) / dn[k]
		if t < 0.0:
			return {}
		p = o + dn * t
	var out := through
	for a in free:
		out[a] = floori(clampf(p[a], -1e6, 1e6))
	return {"cell": out}


## `ray_on_free` with this cursor's locks, clamped to the ghost's bounds.
func mouse_cell(body: VoxelBody, o: Vector3, d: Vector3) -> Dictionary:
	var r := ray_on_free(o, d, metres_to_cell(body, _lock_pos), locks)
	if r.is_empty():
		return r
	return {"cell": apply_locks(body, clamp_cell(body.grid, r["cell"] as Vector3i))}
