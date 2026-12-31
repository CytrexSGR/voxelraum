class_name BuildGhost
extends Node3D
## Preview of what a build tool is about to do (docs/plan-build-2.md, P2): a single block, a clip (module, paste), a
## scaled box (fill, clear, copy) or a set of cells, green when the action is allowed and red when it is not, plus a
## bounding-box outline. Mount anchors get their real mount meshes from `MeshSlots`. Eight slots: the first ghost and up to
## seven mirror images (three planes). Besides the slots: the hovered face, the outline of what a removal takes and the three
## axis lines through the Place ghost's cell (docs/plan-build-step.md).
## With the look on (docs/plan-look.md) the same calls draw a hologram: textured, with corner brackets, gliding to the next
## cell, the size above a box, blue for allowed and the same red, amber and orange as without it.

const Feel := preload("res://src/look/feel_params.gd")
const GhostSkin := preload("res://src/fx/build/ghost_skin.gd")
const COL_OK := Color(0.25, 1.0, 0.45)
const COL_BAD := Color(1.0, 0.28, 0.22)
const COL_HOVER := Color(1.0, 1.0, 1.0)
## A paste that places some of the clip and leaves some out (a module whose space is taken, an island, a locked block).
const COL_PARTIAL := Color(1.0, 0.78, 0.2)
## Box clear (Shift+drag) is orange-red so deleting never looks like filling.
const COL_CLEAR := Color(1.0, 0.5, 0.1)
## The amber frame is drawn as solid bars (a line is one pixel wide and vanishes against the station's yellow and orange hazard
## markings): bar thickness in cells, and the dark rim around it that keeps it readable on any background.
const FRAME_BAR := 0.12
const FRAME_RIM := 0.07
const COL_FRAME_RIM := Color(0.12, 0.06, 0.0)
## The amber fill is stronger than green or red (alpha), so it stays a tint on a yellow wall.
const PART_ALPHA_BOOST := 0.2
## A locked axis line.
const COL_LOCKED := Color(0.55, 0.55, 0.58)
## Half length of an axis line, cells.
const AXIS_HALF := 1.5
const SLOTS := 8
const _CACHE_MAX := 24
## Glide tracks: one per slot and one for the axis lines.
const _AXES_TRACK := SLOTS

## The single-block ghosts of each slot (cube and its edges), the outline of the hovered block and of its face.
var cubes: Array[MeshInstance3D] = []
var cube_lines: Array[MeshInstance3D] = []
var hover_lines: MeshInstance3D
var _standing_key: Array[Vector3i] = []  # the blocks `_standing_mesh` outlines
var _standing_mesh: ArrayMesh
var hover_face: MeshInstance3D
## Body-local centre of the cell a box drag started at, INF without one: the wave of a fill starts there.
var drag_from := Vector3.INF

var _cells: Array[MeshInstance3D] = []
var _boxes: Array[MeshInstance3D] = []
var _lines: Array[MeshInstance3D] = []
var _frames: Array[MeshInstance3D] = []
var _frame_cache: Dictionary = {}
var _frame_amber: StandardMaterial3D
var _frame_rim: StandardMaterial3D
var _mounts: Array[Node3D] = []
var _mount_pool: Array[Array] = []
## clip instance id -> {"clip": VoxelClip (keeps the id alive), "mesh": ArrayMesh or null}
var _mesh_cache: Dictionary = {}
var _mat_ok: StandardMaterial3D
var _mat_bad: StandardMaterial3D
var _faint_ok: StandardMaterial3D
var _faint_bad: StandardMaterial3D
var _mount_ok: StandardMaterial3D
var _mat_part: StandardMaterial3D
var _faint_part: StandardMaterial3D
var _mount_part: StandardMaterial3D
var _line_part: StandardMaterial3D
var _mount_bad: StandardMaterial3D
var _mat_clear: StandardMaterial3D
var _line_clear: StandardMaterial3D
var _line_ok: StandardMaterial3D
var _line_bad: StandardMaterial3D
var _t := 0.0
var _removal_lines: MeshInstance3D
var _removal_key: Array = []
var _removal_fill_key: Array = []
var _axes: Array[MeshInstance3D] = []
## The plain look's 1 px lines of the axes and their materials; with the look on the skin draws bars instead.
var _axis_lines: Array[ArrayMesh] = []
var _axis_mats: Array[StandardMaterial3D] = []
var _axis_colours: Array[Color] = [COL_LOCKED, COL_LOCKED, COL_LOCKED]
var _cell_mesh: ArrayMesh
var _cell_mesh_key := 0
var _unit_box: BoxMesh
var _quad: ArrayMesh
var _edge_cube: ArrayMesh
var _cube_mats: Array[StandardMaterial3D] = []
var _cube_line_mats: Array[StandardMaterial3D] = []
var _hover_mat: StandardMaterial3D
var _face_mat: StandardMaterial3D
var _skin: GhostSkin
var _brackets: Array[MeshInstance3D] = []
var _removal_fill: MeshInstance3D
var _label: Label3D
var _dt := 0.0
var _deny_until := -1.0
var _settle_at := -10.0
var _glide_at := PackedVector3Array()
var _glide_size := PackedVector3Array()
var _glide_frame := PackedInt64Array()
## For tests: the cells outlined for removal (empty when none) and whether the axis lines show.
var removal: Array[Vector3i] = []
var axes_shown := false
## For tests and logs: what slot 0 shows right now ("", "clip", "box" or "cells") and whether it is green.
var shown := ""
var shown_ok := true
## Slot 0 shows an amber clip (green or red otherwise).
var shown_partial := false
## For tests: whether slot 0 shows the thick amber frame.
var shown_frame := false


func _init() -> void:
	_mat_ok = _material(COL_OK, 0.38, false)
	_mat_bad = _material(COL_BAD, 0.38, false)
	_faint_ok = _material(COL_OK, 0.16, false)  # clips with a mount: the box stays faint so the mount shape reads
	_faint_bad = _material(COL_BAD, 0.16, false)
	_mount_ok = _mount_material(COL_OK)
	_mat_part = _material(COL_PARTIAL, 0.38, false)
	_faint_part = _material(COL_PARTIAL, 0.16, false)
	_mount_part = _mount_material(COL_PARTIAL)
	_line_part = _material(COL_PARTIAL, 1.0, true)
	_frame_amber = _material(COL_PARTIAL, 1.0, true)
	_frame_rim = _material(COL_FRAME_RIM, 1.0, true)
	_frame_rim.render_priority = 9
	_mount_bad = _mount_material(COL_BAD)
	_mat_clear = _material(COL_CLEAR, 0.38, false)
	_line_clear = _material(COL_CLEAR, 1.0, true)
	_line_ok = _material(COL_OK, 1.0, true)
	_line_bad = _material(COL_BAD, 1.0, true)
	_unit_box = BoxMesh.new()
	_unit_box.size = Vector3.ONE
	_quad = _line_quad()
	_edge_cube = _line_cube()
	for i in SLOTS:
		_cells.append(_instance(self))
		var bi := _instance(self)
		bi.mesh = _unit_box
		_boxes.append(bi)
		var li := _instance(self)
		li.mesh = _edge_cube
		_lines.append(li)
		_frames.append(_instance(self))
		var mr := Node3D.new()
		add_child(mr)
		_mounts.append(mr)
		_mount_pool.append([])
		_cube_mats.append(_material(COL_OK, 0.3, false))
		cubes.append(_instance(self))
		_cube_line_mats.append(_material(COL_OK, 1.0, true))
		var cl := _instance(self)
		cl.mesh = _edge_cube
		cl.material_override = _cube_line_mats[i]
		cube_lines.append(cl)
		_brackets.append(_instance(self))
	_hover_mat = _material(COL_HOVER, 0.55, false)
	hover_lines = _instance(self)
	_face_mat = _material(COL_HOVER, 1.0, true)
	hover_face = _instance(self)
	_removal_lines = _instance(self)
	_removal_lines.material_override = _line_clear
	_removal_fill = _instance(self)
	for a in 3:
		var ends := PackedVector3Array([Vector3.ZERO, Vector3.ZERO])
		ends[0][a] = -AXIS_HALF
		ends[1][a] = AXIS_HALF
		_axis_lines.append(_line_mesh(ends))
		_axis_mats.append(_material(COL_LOCKED, 1.0, true))
		_axes.append(_instance(self))
	_label = Label3D.new()
	_label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_label.no_depth_test = true
	_label.fixed_size = true
	_label.pixel_size = 0.0009
	_label.font_size = 42
	_label.outline_size = 10
	_label.render_priority = 20
	_label.outline_render_priority = 19
	_label.visible = false
	add_child(_label)
	_glide_at.resize(SLOTS + 1)
	_glide_size.resize(SLOTS + 1)
	_glide_frame.resize(SLOTS + 1)
	_glide_frame.fill(-10)
	add_to_group(&"look")


static func _instance(parent: Node) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.visible = false
	parent.add_child(mi)
	return mi


## Meshes and materials made for one level of the look do not fit another.
func look_changed() -> void:
	_skin = null
	_mesh_cache.clear()
	_cell_mesh_key = 0
	_removal_key = []
	_removal_fill_key = []
	hide_all()


func skin() -> GhostSkin:
	if _skin == null:
		_skin = GhostSkin.new()
	return _skin


## A refused click: the hologram shakes and shows red for a moment.
func deny() -> void:
	_deny_until = _t + Feel.DENY_TIME


## A block just went down, mostly under the pointer: the hologram's fill comes back slowly, its frame stays.
func settle() -> void:
	_settle_at = _t


func _process(delta: float) -> void:
	_t += delta
	var a := 0.32 + 0.12 * sin(_t * 6.0)
	_mat_ok.albedo_color.a = a
	_mat_bad.albedo_color.a = a
	_mat_part.albedo_color.a = minf(a + PART_ALPHA_BOOST, 1.0)
	_mat_clear.albedo_color.a = a
	_dt = delta
	if _skin != null:
		_skin.animate(_t, lerpf(Feel.SETTLE_FROM, 1.0, clampf((_t - _settle_at) / Feel.SETTLE_TIME, 0.0, 1.0)))


## Mount meshes are lit and nearly opaque, so their shape (and with it the turn of a module) reads.
static func _mount_material(col: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.albedo_color = Color(col.r, col.g, col.b, 0.85)
	m.emission_enabled = true
	m.emission = col * 0.45
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	return m


static func _material(col: Color, alpha: float, on_top: bool) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	if on_top:
		m.no_depth_test = true
		m.render_priority = 10
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.albedo_color = Color(col.r, col.g, col.b, alpha)
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	return m


## The twelve edges of a box of `cells` cells (min corner at the origin, one unit per cell) as solid bars: surface 0 is the dark
## rim (slightly fatter), surface 1 the amber bar. Cached per size.
func _frame_mesh(cells: Vector3i) -> ArrayMesh:
	if _frame_cache.has(cells):
		return _frame_cache[cells] as ArrayMesh
	if _frame_cache.size() > _CACHE_MAX:
		_frame_cache.clear()
	var m := ArrayMesh.new()
	var sz := Vector3(cells)
	for surf in 2:
		var t := FRAME_BAR + (FRAME_RIM if surf == 0 else 0.0)
		var v := PackedVector3Array()
		var idx := PackedInt32Array()
		for axis in 3:
			for a in 2:
				for b in 2:
					# an edge along `axis`, at the min or max of the two other axes
					var lo := Vector3.ZERO
					var hi := Vector3.ZERO
					var oa := (axis + 1) % 3
					var ob := (axis + 2) % 3
					lo[axis] = -t * 0.5
					hi[axis] = sz[axis] + t * 0.5
					lo[oa] = (sz[oa] if a == 1 else 0.0) - t * 0.5
					hi[oa] = lo[oa] + t
					lo[ob] = (sz[ob] if b == 1 else 0.0) - t * 0.5
					hi[ob] = lo[ob] + t
					_add_bar(v, idx, lo, hi)
		var arr: Array = []
		arr.resize(Mesh.ARRAY_MAX)
		arr[Mesh.ARRAY_VERTEX] = v
		arr[Mesh.ARRAY_INDEX] = idx
		m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
		m.surface_set_material(surf, _frame_rim if surf == 0 else _frame_amber)
	_frame_cache[cells] = m
	return m


static func _add_bar(v: PackedVector3Array, idx: PackedInt32Array, lo: Vector3, hi: Vector3) -> void:
	var base := v.size()
	for i in 8:
		v.append(Vector3(hi.x if (i & 1) != 0 else lo.x, hi.y if (i & 2) != 0 else lo.y, hi.z if (i & 4) != 0 else lo.z))
	var quads: Array[PackedInt32Array] = [
		PackedInt32Array([0, 1, 3, 2]), PackedInt32Array([4, 6, 7, 5]), PackedInt32Array([0, 2, 6, 4]),
		PackedInt32Array([1, 5, 7, 3]), PackedInt32Array([0, 4, 5, 1]), PackedInt32Array([2, 3, 7, 6])]
	for q in quads:
		for k: int in [0, 1, 2, 0, 2, 3]:
			idx.append(base + q[k])


static func _line_cube() -> ArrayMesh:
	return _line_mesh(_cube_edges())


## Outline of the +Z face of a unit cube.
static func _line_quad() -> ArrayMesh:
	var h := 0.5
	return _line_mesh(PackedVector3Array([
		Vector3(-h, -h, h), Vector3(h, -h, h), Vector3(h, -h, h), Vector3(h, h, h),
		Vector3(h, h, h), Vector3(-h, h, h), Vector3(-h, h, h), Vector3(-h, -h, h)]))


## The twelve edges of a unit cube around the origin.
static func _cube_edges() -> PackedVector3Array:
	var v := PackedVector3Array()
	var h := 0.5
	for i in 4:
		var a := Vector3(h if (i & 1) != 0 else -h, h if (i & 2) != 0 else -h, -h)
		v.append(a)
		v.append(Vector3(a.x, a.y, h))
	for z: float in [-h, h]:
		v.append(Vector3(-h, -h, z))
		v.append(Vector3(h, -h, z))
		v.append(Vector3(-h, h, z))
		v.append(Vector3(h, h, z))
		v.append(Vector3(-h, -h, z))
		v.append(Vector3(-h, h, z))
		v.append(Vector3(h, -h, z))
		v.append(Vector3(h, h, z))
	return v


## Cache entry of `clip`: {"clip", "mesh" (ArrayMesh or null), "mounts" and "models" (Arrays of [Vector3i cell, id, rot]: mounts
## drawn from the placeholder parts, and modules and props drawn from their model)}.
## Meshing and the mount scan run once per clip instance, never per frame.
func _entry(clip: VoxelClip) -> Dictionary:
	var key := clip.get_instance_id()
	if _mesh_cache.has(key):
		return _mesh_cache[key] as Dictionary
	if _mesh_cache.size() >= _CACHE_MAX:
		_mesh_cache.clear()
	var g := clip.mesh_grid()
	var mounts: Array = []
	var models: Array = []
	var anchors := PackedInt32Array()  # of the modelled modules
	for i in clip.ids.size():
		var id := clip.ids[i]
		if id == 0:
			continue
		var module := PartModels.ids().has(id)
		var model := module or (PartModels.PROPS.has(id) and PartModels.get_prop(id) != null)
		if not model and Modules.mount_key(id) == "":
			continue
		var x := i % clip.size.x
		var y := (i / clip.size.x) % clip.size.y
		var z := i / (clip.size.x * clip.size.y)
		if module:
			anchors.append(g.index(x, y, z))
		(models if model else mounts).append([Vector3i(x, y, z), id, clip.rots[i]])
	# Meshed as a body does it: without the cells of the modelled modules.
	var snap := MeshSnap.take(g, 0, 0, 0, clip.size.x, clip.size.y, clip.size.z)
	snap.hide(g, PartModels.hidden_cells(g, anchors))
	var mesh: ArrayMesh = null
	var res := VoxelMesher.build_snap(snap.seen(), 1.0, Vector3.ZERO, false)
	if not res.is_empty():
		mesh = ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, res["arrays"] as Array, [], {}, VoxelMesher.SURFACE_FLAGS)
	var e := {"clip": clip, "mesh": mesh, "mounts": mounts, "models": models}
	_mesh_cache[key] = e
	return e


## The mesh of `clip` in cell units (one unit per cell, min corner at the origin); null when it shows
## nothing. Cached per clip instance, so rotated copies each mesh once.
func clip_mesh(clip: VoxelClip) -> ArrayMesh:
	return _entry(clip)["mesh"] as ArrayMesh


## Shows `clip` with its min corner at cell `origin` of `body`. `ok` green or red; `partial` (with `ok`) amber: part of it is left out.
func show_clip(body: VoxelBody, clip: VoxelClip, origin: Vector3i, ok: bool, slot := 0, partial := false) -> void:
	_clear_slot(slot)
	if body == null or clip == null:
		return
	var vs := body.voxel_size
	var b := body.global_transform.basis.orthonormalized()
	var corner := body.to_global(body.origin_offset + Vector3(origin) * vs)
	var mi := _cells[slot]
	mi.mesh = clip_mesh(clip)
	var has_mounts := not (_entry(clip)["mounts"] as Array).is_empty()
	if ok and partial:
		mi.material_override = _faint_part if has_mounts else _mat_part
	else:
		mi.material_override = (_faint_ok if has_mounts else _mat_ok) if ok else (_faint_bad if has_mounts else _mat_bad)
	mi.global_transform = Transform3D(b.scaled(Vector3.ONE * vs), corner)
	mi.visible = mi.mesh != null
	_outline(slot, body, origin, origin + clip.size - Vector3i.ONE, ok, false, partial)
	_show_mounts(slot, body, clip, origin, ok, partial)
	if Look.on():
		var state := _state(ok, partial)
		var size := Vector3(clip.size) * vs
		var centre := corner + b * (size * 0.5)
		var off := _offset(slot, body, centre, size)
		mi.material_override = skin().material(state, GhostSkin.Kind.FAINT if has_mounts else GhostSkin.Kind.CLIP)
		mi.global_position += off
		for n: MeshInstance3D in _mount_pool[slot]:
			n.material_override = skin().material(state, GhostSkin.Kind.MOUNT)
			n.global_position += off
		_frames[slot].global_position += off
		_lines[slot].visible = false
		_dress(slot, state, b, centre + off, size, vs)
	if slot == 0:
		shown = "clip"
		shown_ok = ok
		shown_partial = ok and partial


## Shows the inclusive cell box [a, b] of `body` as one scaled box. The hologram draws cell lines every `lines` cells:
## the edges of the pieces it is made of.
func show_box(body: VoxelBody, a: Vector3i, b: Vector3i, ok: bool, slot := 0, clearing := false, lines := 1) -> void:
	_clear_slot(slot)
	if body == null:
		return
	var mn := a.min(b)
	var mx := a.max(b)
	var vs := body.voxel_size
	var bas := body.global_transform.basis.orthonormalized()
	var size := Vector3(mx - mn + Vector3i.ONE) * vs
	var centre := body.to_global(body.origin_offset + (Vector3(mn) + Vector3(mx - mn + Vector3i.ONE) * 0.5) * vs)
	var bi := _boxes[slot]
	bi.material_override = (_mat_clear if clearing else _mat_ok) if ok else _mat_bad
	bi.global_transform = Transform3D(bas.scaled_local(size * 1.005), centre)
	bi.visible = true
	_outline(slot, body, mn, mx, ok, clearing)
	if Look.on():
		var state := _state(ok, false, clearing)
		var off := _offset(slot, body, centre, size)
		var mat := skin().material(state, GhostSkin.Kind.BOX)
		mat.set_shader_parameter("cell", vs * lines)
		bi.material_override = mat
		bi.global_position += off
		_lines[slot].material_override = skin().line_material(state)
		_lines[slot].global_position += off
		_dress(slot, state, bas, centre + off, size, vs)
		var span := mx - mn + Vector3i.ONE
		_show_size(slot, state, span, span.x * span.y * span.z, centre + off, vs)
	if slot == 0:
		shown = "box"
		shown_ok = ok
		shown_partial = false


## Exactly the cells `cells` of `body` as one mesh, for a set that is not a box. `key` names the set: the mesh is built
## again only when it changes.
func show_cells(body: VoxelBody, cells: Array[Vector3i], ok: bool, key: int) -> void:
	_clear_slot(0)
	if body == null or cells.is_empty():
		return
	var mn := cells[0]
	var mx := cells[0]
	for c in cells:
		mn = mn.min(c)
		mx = mx.max(c)
	if _cell_mesh_key != key:
		_cell_mesh_key = key
		_cell_mesh = _surface_of(cells, mn)
	var vs := body.voxel_size
	var mi := _cells[0]
	mi.mesh = _cell_mesh
	mi.material_override = _mat_ok if ok else _mat_bad
	mi.global_transform = Transform3D(body.global_transform.basis.orthonormalized().scaled(Vector3.ONE * vs), body.to_global(body.origin_offset + Vector3(mn) * vs))
	mi.visible = true
	_outline(0, body, mn, mx, ok)
	if Look.on():
		var state := _state(ok)
		var bas := body.global_transform.basis.orthonormalized()
		var span := mx - mn + Vector3i.ONE
		var size := Vector3(span) * vs
		var centre := mi.global_position + bas * (size * 0.5)
		var off := _offset(0, body, centre, size)
		mi.material_override = skin().material(state, GhostSkin.Kind.CELLS)
		mi.global_position += off
		_lines[0].visible = false
		_dress(0, state, bas, centre + off, size, vs)
		_show_size(0, state, span, cells.size(), centre + off, vs)
	shown = "cells"
	shown_ok = ok
	shown_partial = false


## The faces of `cells` that have no neighbour in the set, one unit per cell with `origin` at zero.
static func _surface_of(cells: Array[Vector3i], origin: Vector3i) -> ArrayMesh:
	var held := {}
	for c in cells:
		held[c] = true
	var v := PackedVector3Array()
	for c in cells:
		var centre := Vector3(c - origin) + Vector3(0.5, 0.5, 0.5)
		for a in 3:
			for s: int in [-1, 1]:
				var n := c
				n[a] += s
				if held.has(n):
					continue
				var u := Vector3.ZERO
				var w := Vector3.ZERO
				var face := centre
				face[a] += 0.505 * s
				u[(a + 1) % 3] = 0.5
				w[(a + 2) % 3] = -0.5 * s  # clockwise seen from outside on both sides, or the holo shader culls the face
				v.append_array(PackedVector3Array([face - u - w, face + u - w, face + u + w, face - u - w, face + u + w, face - u + w]))
	var arr: Array = []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = v
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return mesh


## Outlines what a removal would take: every cell of `cells`, a complete large piece among them as one cube.
func show_removal(body: VoxelBody, cells: Array[Vector3i]) -> void:
	if body == null or cells.is_empty():
		return
	var key: Array = [body.get_instance_id(), body.origin_offset, cells]
	if _removal_key != key:
		_removal_key = key.duplicate(true)
		var v := PackedVector3Array()
		var cube := _cube_edges()
		var held := {}
		for c in cells:
			held[c] = true
		var drawn := {}
		for c in cells:
			if drawn.has(c):
				continue
			var low := c
			var n := 1
			var code := Pieces.code_at(body.grid, c)
			if code != 0:
				var piece := Pieces.cells(body.grid, c)
				var side := Pieces.size_of(code)
				if piece.size() == side * side * side and piece.all(func(q: Vector3i) -> bool: return held.has(q)):
					low = c - Pieces.offset_of(code)
					n = side
					for q in piece:
						drawn[q] = true
			for p in cube:
				v.append(p * (float(n) + 0.04) + Vector3(low) + Vector3.ONE * (float(n) * 0.5))
		_removal_lines.mesh = _line_mesh(v)
	removal = cells.duplicate()
	_removal_lines.global_transform = Transform3D(body.global_transform.basis.orthonormalized().scaled(Vector3.ONE * body.voxel_size),
		body.to_global(body.origin_offset))
	_removal_lines.visible = true
	if Look.on():
		if _removal_fill_key != _removal_key:
			_removal_fill_key = _removal_key
			_removal_fill.mesh = _surface_of(cells, Vector3i.ZERO)
		_removal_fill.material_override = skin().material(GhostSkin.State.CLEAR, GhostSkin.Kind.CELLS)
		_removal_fill.global_transform = _removal_lines.global_transform
		_removal_fill.visible = true


## Three short lines through cell `c` along the body's grid axes, each in its colour of `colours`.
func show_axes(body: VoxelBody, c: Vector3i, colours: Array[Color]) -> void:
	var xf := Transform3D(body.global_transform.basis.orthonormalized().scaled(Vector3.ONE * body.voxel_size), body.cell_center_world(c))
	if Look.on():
		xf.origin += _offset(_AXES_TRACK, body, xf.origin, Vector3.ONE * body.voxel_size)
	for a in 3:
		_axis_colours[a] = colours[a]
		if Look.on():
			_axes[a].mesh = skin().axis_mesh(a, AXIS_HALF)
			_axes[a].material_override = skin().axis_material(a, colours[a])
		else:
			_axis_mats[a].albedo_color = colours[a]
			_axes[a].mesh = _axis_lines[a]
			_axes[a].material_override = _axis_mats[a]
		_axes[a].global_transform = xf
		_axes[a].visible = true
	axes_shown = true


func axis_colour(axis: int) -> Color:
	return _axis_colours[axis]


## One block of `id` in cell `cell` (the Place tool's single block and its mirror images).
func show_block(body: VoxelBody, cell: Vector3i, ok: bool, slot: int, id: int) -> void:
	_clear_slot(slot)
	var vs := body.voxel_size
	var bas := body.global_transform.basis.orthonormalized()
	var at := body.cell_center_world(cell)
	var cube := cubes[slot]
	if Look.on():
		var state := _state(ok)
		at += _offset(slot, body, at, Vector3.ONE * vs)
		cube.mesh = skin().block_mesh(id, body.faction)
		cube.material_override = skin().material(state, GhostSkin.Kind.BLOCK)
		cube.global_transform = Transform3D(bas.scaled(Vector3.ONE * vs * 1.004), at)
		cube.visible = true
		_dress(slot, state, bas, at, Vector3.ONE * vs, vs)
		return
	var col := COL_OK if ok else COL_BAD
	var xf := Transform3D(bas.scaled(Vector3.ONE * vs * 1.02), at)
	_cube_mats[slot].albedo_color = Color(col.r, col.g, col.b, 0.34 + 0.16 * sin(_t * 6.0))
	cube.mesh = _unit_box
	cube.material_override = _cube_mats[slot]
	cube.global_transform = xf
	cube.visible = true
	_cube_line_mats[slot].albedo_color = col
	cube_lines[slot].global_transform = xf
	cube_lines[slot].visible = true


## The face of `cell` towards `normal`: where the new block will stand.
func show_face(body: VoxelBody, cell: Vector3i, normal: Vector3i, ok: bool) -> void:
	var vs := body.voxel_size
	var bas := body.global_transform.basis.orthonormalized()
	var z := Vector3(normal)
	var x := Vector3.UP if normal.y == 0 else Vector3.RIGHT
	var turn := bas * Basis(x, z.cross(x), z).scaled(Vector3.ONE * vs)
	hover_face.global_transform = Transform3D(turn, body.cell_center_world(cell) + bas * z * (0.505 * vs))
	hover_face.mesh = skin().face_mesh(_state(ok)) if Look.on() else _quad
	hover_face.material_override = null if Look.on() else _face_mat
	hover_face.visible = true


## The edges of what the cursor is on: the block, or its whole large piece (`one`, Shift: the block). The hologram marks
## the face alone, so there only a piece is outlined, and the block Shift would cut out of it.
func show_hover(body: VoxelBody, cell: Vector3i, one := false) -> void:
	if not one and _cut_piece(body.grid, cell):
		_outline_standing(body, cell, skin().line_material(GhostSkin.State.OK) if Look.on() else _hover_mat)
		return
	if Look.on():
		if Pieces.code_at(body.grid, cell) != 0:
			_bracket_hover(body, cell, one, GhostSkin.State.OK)
		return
	var code := 0 if one else Pieces.code_at(body.grid, cell)
	hover_lines.mesh = _edge_cube
	hover_lines.material_override = _hover_mat
	hover_lines.global_transform = Transform3D(body.global_transform.basis.orthonormalized()
		.scaled(Vector3.ONE * body.voxel_size * (float(Pieces.size_of(code)) + 0.04)), _cube_centre(body, cell, code))
	hover_lines.visible = true


## Marks what Delete would take while the ghost is somewhere else.
func show_under(body: VoxelBody, cell: Vector3i, one := false) -> void:
	if not Look.on():
		show_hover(body, cell, one)
		return
	if not one and _cut_piece(body.grid, cell):
		_outline_standing(body, cell, skin().line_material(GhostSkin.State.CLEAR))
		return
	_bracket_hover(body, cell, one, GhostSkin.State.CLEAR)


func _bracket_hover(body: VoxelBody, cell: Vector3i, one: bool, state: GhostSkin.State) -> void:
	var vs := body.voxel_size
	var code := 0 if one else Pieces.code_at(body.grid, cell)
	hover_lines.mesh = skin().bracket_mesh(Vector3.ONE * vs * (float(Pieces.size_of(code)) + 0.04), vs, state)
	hover_lines.material_override = null
	hover_lines.global_transform = Transform3D(body.global_transform.basis.orthonormalized(), _cube_centre(body, cell, code))
	hover_lines.visible = true


## Whether the piece at `cell` has lost blocks: the full cube would then take in what a right click leaves standing.
static func _cut_piece(g: VoxelGrid, cell: Vector3i) -> bool:
	var code := Pieces.code_at(g, cell)
	var n := Pieces.size_of(code)
	return code != 0 and Pieces.cells(g, cell).size() < n * n * n


## The hover outline of a cut piece: one cube per block that still stands. The mesh is built again only when they change.
func _outline_standing(body: VoxelBody, cell: Vector3i, mat: Material) -> void:
	var cells := Pieces.cells(body.grid, cell)
	if _standing_key != cells:
		_standing_key = cells
		var v := PackedVector3Array()
		var cube := _cube_edges()
		for c in cells:
			for p in cube:
				v.append(p * 1.04 + Vector3(c) + Vector3.ONE * 0.5)
		_standing_mesh = _line_mesh(v)
	hover_lines.mesh = _standing_mesh
	hover_lines.material_override = mat
	hover_lines.global_transform = Transform3D(body.global_transform.basis.orthonormalized().scaled(Vector3.ONE * body.voxel_size),
		body.to_global(body.origin_offset))
	hover_lines.visible = true


## World centre of the cube `cell` stands for with the piece code `code` (0: the cell itself).
static func _cube_centre(body: VoxelBody, cell: Vector3i, code: int) -> Vector3:
	var low := cell - Pieces.offset_of(code)
	return (body.cell_center_world(low) + body.cell_center_world(low + Vector3i.ONE * (Pieces.size_of(code) - 1))) * 0.5


func hide_all() -> void:
	for i in SLOTS:
		_clear_slot(i)
	shown = ""
	removal = []
	drag_from = Vector3.INF
	hover_lines.visible = false
	hover_face.visible = false
	_removal_lines.visible = false
	_removal_fill.visible = false
	for a in _axes:
		a.visible = false
	axes_shown = false


static func _line_mesh(vertices: PackedVector3Array) -> ArrayMesh:
	var arr: Array = []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = vertices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_LINES, arr)
	return mesh


func is_showing() -> bool:
	return shown != ""


func _state(ok: bool, partial := false, clearing := false) -> GhostSkin.State:
	if not ok or _t < _deny_until:
		return GhostSkin.State.BAD
	if partial:
		return GhostSkin.State.PARTIAL
	return GhostSkin.State.CLEAR if clearing else GhostSkin.State.OK


## How far behind `centre` (world) the hologram of track `track` still is: it slides to a new cell of the same size in
## body space, jumps when it was away, changed size or moves far. A refused click adds the shake.
func _offset(track: int, body: VoxelBody, centre: Vector3, size: Vector3) -> Vector3:
	var to := body.to_local(centre)
	var frame := Engine.get_process_frames()
	var at := _glide_at[track]
	if frame - _glide_frame[track] > 1 or _glide_size[track] != size or at.distance_to(to) > body.voxel_size * Feel.GHOST_SNAP:
		at = to
	at = at.lerp(to, 1.0 - exp(-_dt * Feel.GHOST_GLIDE))
	_glide_at[track] = at
	_glide_size[track] = size
	_glide_frame[track] = frame
	var off := body.global_transform.basis.orthonormalized() * (at - to)
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	if _t < _deny_until and cam != null:
		off += cam.global_basis.x * sin(_t * 95.0) * 0.09 * body.voxel_size * (_deny_until - _t) / Feel.DENY_TIME
	return off


## Corner brackets around a box of `size` metres centred at `centre`.
func _dress(slot: int, state: GhostSkin.State, bas: Basis, centre: Vector3, size: Vector3, vs: float) -> void:
	var br := _brackets[slot]
	br.mesh = skin().bracket_mesh(size + Vector3.ONE * vs * 0.07, vs, state)
	br.global_transform = Transform3D(bas, centre)
	br.visible = true


func _show_size(slot: int, state: GhostSkin.State, span: Vector3i, count: int, centre: Vector3, vs: float) -> void:
	if slot != 0 or span == Vector3i.ONE:
		return
	_label.text = "%d x %d x %d  =  %d" % [span.x, span.y, span.z, count]
	_label.modulate = GhostSkin.TINT[state]
	_label.global_position = centre + Vector3.UP * (float(span.y) * 0.5 + 0.8) * vs
	_label.visible = true


func _clear_slot(slot: int) -> void:
	cubes[slot].visible = false
	cube_lines[slot].visible = false
	_brackets[slot].visible = false
	_cells[slot].visible = false
	_boxes[slot].visible = false
	_lines[slot].visible = false
	_frames[slot].visible = false
	for n: Node3D in _mount_pool[slot]:
		n.visible = false
	if slot == 0:
		shown = ""
		_label.visible = false


func _outline(slot: int, body: VoxelBody, mn: Vector3i, mx: Vector3i, ok: bool, clearing := false, partial := false) -> void:
	var vs := body.voxel_size
	var bas := body.global_transform.basis.orthonormalized()
	var span := Vector3(mx - mn + Vector3i.ONE) * vs
	var centre := body.to_global(body.origin_offset + (Vector3(mn) + Vector3(mx - mn + Vector3i.ONE) * 0.5) * vs)
	var li := _lines[slot]
	li.material_override = _line_part if ok and partial else ((_line_clear if clearing else _line_ok) if ok else _line_bad)
	li.global_transform = Transform3D(bas.scaled_local(span * 1.01), centre)
	li.visible = true
	var fi := _frames[slot]
	var framed := ok and partial
	fi.visible = framed
	if framed:
		fi.mesh = _frame_mesh(mx - mn + Vector3i.ONE)
		fi.global_transform = Transform3D(bas.scaled(Vector3.ONE * vs), body.to_global(body.origin_offset + Vector3(mn) * vs))
	if slot == 0:
		shown_frame = framed


func _show_mounts(slot: int, body: VoxelBody, clip: VoxelClip, origin: Vector3i, ok: bool, partial := false) -> void:
	var vs := body.voxel_size
	var bas := body.global_transform.basis.orthonormalized()
	var entry := _entry(clip)
	var parts: Array[Array] = []  # [Mesh, world Transform3D]
	for m: Array in entry["mounts"]:
		var cell: Vector3i = m[0]
		var id: int = m[1]
		var key := Modules.mount_key(id)
		var rot: int = m[2]
		var rb := bas * Modules.basis(rot)
		var pv := Modules.mount_pivots(id)
		var centre := body.to_global(body.origin_offset + (Vector3(origin + cell) + Vector3(0.5, 0.5, 0.5)) * vs)
		var base_pos := centre + rb * (pv[0] * vs)
		var names: Array[Array] = [[key + "_base", base_pos]]
		if key.begins_with("thruster"):
			names = [[key + "_nozzle", base_pos]]
		elif pv[1] != Vector3.ZERO:
			names.append([key + "_barrel", base_pos + rb * (pv[1] * vs)])
		for p: Array in names:
			parts.append([MeshSlots.get_mesh(p[0] as String, body.faction), Transform3D(rb, p[1] as Vector3)])
	for m: Array in entry["models"]:
		var cell: Vector3i = m[0]
		var id: int = m[1]
		var rot: int = m[2]
		var at := Transform3D(bas, body.to_global(body.origin_offset + (Vector3(origin + cell) + Vector3(0.5, 0.5, 0.5)) * vs))
		if PartModels.PROPS.has(id):
			var scaled := Modules.basis(rot).scaled_local(Vector3.ONE * vs / PartModels.DESIGN_VS)
			parts.append([PartModels.get_prop(id), at * Transform3D(scaled, Vector3.ZERO)])
			continue
		for p: Array in MountSystem.model_at_rest(id, rot, vs):
			parts.append([p[0], at * (p[1] as Transform3D)])
	var pool: Array = _mount_pool[slot]
	var used := 0
	for p: Array in parts:
		var mesh := p[0] as Mesh
		if mesh == null:
			continue
		var mi: MeshInstance3D
		if used < pool.size():
			mi = pool[used] as MeshInstance3D
		else:
			mi = MeshInstance3D.new()
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			_mounts[slot].add_child(mi)
			pool.append(mi)
		used += 1
		mi.mesh = mesh
		mi.material_override = _mount_part if ok and partial else (_mount_ok if ok else _mount_bad)
		mi.global_transform = p[1] as Transform3D
		mi.visible = true
