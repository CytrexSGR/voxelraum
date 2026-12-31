## The detail instances of one VoxelBody (form look): the chunk mesher lists them per chunk, one MultiMeshInstance3D per kind and
## sector of chunks draws them. A rebuilt chunk only rewrites buffers, and as children the nodes follow, hide, leave the tree
## and die with the body.
extends Node3D

const FormMeshes := preload("res://src/look/form_meshes.gd")

## Chunks per sector side: few draw calls, and a station is still culled in parts.
const SECTOR := 4
## Floats per instance in the mesher's buffers: 12 transform, 4 colour, 4 custom.
const STRIDE := 20
## Voxels a detail may reach out of its sector (masts).
const REACH_OUT := 2.0

var _vs: float
var _origin: Vector3
var _side: float  # sector side in metres
var _chunks := {}  # chunk coords -> the mesher's detail (kind -> PackedFloat32Array)
var _nodes := {}  # Vector4i(sector, kind) -> MultiMeshInstance3D
var _dirty := {}  # Vector4i(sector, kind) -> true
var _materials: Array[ShaderMaterial] = []  # [greebles, decals]
var _hull: ShaderMaterial
var _level := -1


## `chunk_cells` = cells per chunk side; `origin` = the body's `origin_offset` (a grid growth makes a new layer).
func _init(vs: float, origin: Vector3, chunk_cells: int) -> void:
	name = "Detail"
	_vs = vs
	_origin = origin
	_side = float(SECTOR * chunk_cells) * vs


## Takes the detail of one chunk (empty removes it), styled for the hull material and faction kit of the body. The nodes are
## written once per frame, whatever number of chunks arrived (`flush`).
func set_chunk(at: Vector3i, detail: Dictionary, hull: ShaderMaterial, kit_id: int) -> void:
	if not detail.is_empty() and (hull != _hull or Look.level != _level):
		_hull = hull
		_level = Look.level
		_materials = FormMeshes.materials(hull, kit_id, _vs)
		for key: Vector4i in _nodes:
			_style(_nodes[key] as MultiMeshInstance3D, key.w)
	var old: Dictionary = _chunks.get(at, {})
	if old.is_empty() and detail.is_empty():
		return
	@warning_ignore("integer_division")
	var sector := Vector3i(at.x / SECTOR, at.y / SECTOR, at.z / SECTOR)
	for kind: int in old:
		if not detail.has(kind):
			_mark(sector, kind)
	for kind: int in detail:
		if not old.has(kind) or old[kind] != detail[kind]:
			_mark(sector, kind)
	if detail.is_empty():
		_chunks.erase(at)
	else:
		_chunks[at] = detail


## The detail of one chunk as it was set (empty: none).
func chunk(at: Vector3i) -> Dictionary:
	return _chunks.get(at, {})


## Writes the changed buffers now (otherwise at the end of the frame).
func flush() -> void:
	if _dirty.is_empty():
		return
	var pt := PerfProbe.begin()
	for key: Vector4i in _dirty:
		_write(key)
	_dirty.clear()
	PerfProbe.add(PerfProbe.Slot.REMESH, pt)


func _mark(sector: Vector3i, kind: int) -> void:
	if _dirty.is_empty():
		flush.call_deferred()
	_dirty[Vector4i(sector.x, sector.y, sector.z, kind)] = true


func _write(key: Vector4i) -> void:
	var first := Vector3i(key.x, key.y, key.z) * SECTOR
	var buf := PackedFloat32Array()
	for z in SECTOR:
		for y in SECTOR:
			for x in SECTOR:
				var detail: Dictionary = _chunks.get(first + Vector3i(x, y, z), {})
				if detail.has(key.w):
					buf.append_array(detail[key.w] as PackedFloat32Array)
	var mmi := _nodes.get(key) as MultiMeshInstance3D
	if buf.is_empty():
		if mmi != null:
			_nodes.erase(key)
			mmi.free()
		return
	if mmi == null:
		mmi = _make_node(key)
	var mm := mmi.multimesh
	@warning_ignore("integer_division")
	var count := buf.size() / STRIDE
	# Room to spare, so a few more or fewer instances do not allocate a new buffer on the graphics card.
	if count > mm.instance_count or mm.instance_count > count * 4 + 8:
		@warning_ignore("integer_division")
		mm.instance_count = count + count / 4 + 4
	buf.resize(mm.instance_count * STRIDE)
	mm.buffer = buf
	mm.visible_instance_count = count


func _make_node(key: Vector4i) -> MultiMeshInstance3D:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.use_custom_data = true
	mm.mesh = FormMeshes.mesh(key.w)
	mm.custom_aabb = AABB(_origin + Vector3(key.x, key.y, key.z) * _side, Vector3.ONE * _side).grow(REACH_OUT * _vs)
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	# Entering the tree turns interpolation of the buffer on: instances would slide into each other's places after an edit.
	# The node itself stays interpolated like the chunk meshes.
	mmi.tree_entered.connect(RenderingServer.multimesh_set_physics_interpolated.bind(mm.get_rid(), false))
	add_child(mmi)
	_nodes[key] = mmi
	_style(mmi, key.w)
	return mmi


func _style(mmi: MultiMeshInstance3D, kind: int) -> void:
	mmi.material_override = _materials[1] if FormMeshes.is_decal(kind) else _materials[0]
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if FormMeshes.casts_shadow(kind) else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# Past this even the nearest instance of the sector is beyond the kind's distance (the shader cuts each one).
	mmi.visibility_range_end = FormMeshes.cut_distance(kind, _vs) + mmi.multimesh.custom_aabb.size.length() * 0.5
