extends RefCounted
## What BuildGhost draws with while the look is on: hologram materials and the meshes of blocks, corner brackets and the face
## frame. Everything is built on first use; BuildGhost drops the whole skin when the look changes.

const Feel := preload("res://src/look/feel_params.gd")
const HOLO := preload("res://src/fx/build/holo.gdshader")
const AXIS := preload("res://src/fx/build/axis.gdshader")

enum State { OK, BAD, PARTIAL, CLEAR }
## BLOCK: one block mesh centred on its cell. CLIP: a mesh in cell units from its min corner. FAINT: the same for a clip
## with mounts. BOX: a scaled unit box. CELLS: the surface of a set of cells. MOUNT: a module's mount mesh.
enum Kind { BLOCK, CLIP, FAINT, BOX, CELLS, MOUNT }

const TINT: Array[Color] = [Feel.GHOST_OK, Feel.GHOST_BAD, Feel.GHOST_PARTIAL, Feel.GHOST_CLEAR]
const _FILL_ALPHA: Array[float] = [0.66, 0.66, 0.30, 0.22, 0.30, 0.60]
const _CACHE_MAX := 48

var _holo: Dictionary = {}
var _solid: Array[StandardMaterial3D] = []
var _lines: Array[StandardMaterial3D] = []
var _rim: StandardMaterial3D
var _blocks: Dictionary = {}
var _brackets: Dictionary = {}
var _faces: Dictionary = {}
var _axis_meshes: Array[ArrayMesh] = []
var _axis_materials: Array[ShaderMaterial] = []


func material(state: State, kind: Kind) -> ShaderMaterial:
	var key := state * 8 + kind
	if _holo.has(key):
		return _holo[key] as ShaderMaterial
	var m := ShaderMaterial.new()
	m.shader = HOLO
	m.set_shader_parameter("albedo_tex", TileLibrary.albedo())
	m.set_shader_parameter("emit_tex", TileLibrary.emission())
	m.set_shader_parameter("voxels_per_tile", Tuning.g().tile_voxels_ship)
	m.set_shader_parameter("tint", TINT[state])
	m.set_shader_parameter("intensity", Feel.GHOST_INTENSITY)
	m.set_shader_parameter("fill_alpha", _FILL_ALPHA[kind])
	m.set_shader_parameter("textured", kind == Kind.BLOCK or kind == Kind.CLIP or kind == Kind.FAINT)
	m.set_shader_parameter("box_mode", kind == Kind.BOX)
	m.set_shader_parameter("edges", kind != Kind.MOUNT)
	m.set_shader_parameter("cell_offset", 0.5 if kind == Kind.BLOCK else 0.0)
	m.render_priority = 2
	_holo[key] = m
	return m


## The thin outline of a box, drawn over everything, so its far edges show through the hull.
func line_material(state: State) -> StandardMaterial3D:
	if _lines.is_empty():
		for c in TINT:
			_lines.append(BuildGhost._material(c, 1.0, true))
	return _lines[state]


## The bar of grid axis `axis`: two pieces in cell units from the ghost's cell to `half` out, its own cell left free.
## Each corner carries the axis in its normal and its side in UV.x; the shader makes the width.
func axis_mesh(axis: int, half: float) -> ArrayMesh:
	while _axis_meshes.size() < 3:
		var dir := Vector3.ZERO
		dir[_axis_meshes.size()] = 1.0
		var v := PackedVector3Array()
		var n := PackedVector3Array()
		var uv := PackedVector2Array()
		var idx := PackedInt32Array()
		for piece: Vector2 in [Vector2(-half, -0.55), Vector2(0.55, half)]:
			var base := v.size()
			for i in 4:
				v.append(dir * (piece.x if i < 2 else piece.y))
				n.append(dir)
				uv.append(Vector2(-1.0 if i % 2 == 0 else 1.0, 0.0))
			idx.append_array(PackedInt32Array([base, base + 1, base + 2, base + 1, base + 3, base + 2]))
		var arr: Array = []
		arr.resize(Mesh.ARRAY_MAX)
		arr[Mesh.ARRAY_VERTEX] = v
		arr[Mesh.ARRAY_NORMAL] = n
		arr[Mesh.ARRAY_TEX_UV] = uv
		arr[Mesh.ARRAY_INDEX] = idx
		var mesh := ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
		_axis_meshes.append(mesh)
	return _axis_meshes[axis]


func axis_material(axis: int, colour: Color) -> ShaderMaterial:
	while _axis_materials.size() < 3:
		var m := ShaderMaterial.new()
		m.shader = AXIS
		m.render_priority = 1   # under the hologram
		_axis_materials.append(m)
	_axis_materials[axis].set_shader_parameter("tint", colour)
	return _axis_materials[axis]


func animate(now: float, presence: float) -> void:
	for m: ShaderMaterial in _holo.values():
		m.set_shader_parameter("now", now)
		m.set_shader_parameter("presence", presence)


## The mesh of one block of `id` on a body of faction `kit`, centred on the cell, in cell units.
func block_mesh(id: int, kit: int) -> Mesh:
	var key := id * 64 + kit
	if _blocks.has(key):
		return _blocks[key] as Mesh
	var g := VoxelGrid.new(1, 1, 1)
	g.set_at(0, 0, 0, id, 128)
	var res := VoxelMesher.build(g, 0, 0, 0, 1, 1, 1, 1.0, -Vector3.ONE * 0.5, false, FactionKits.get_kit(kit).role_layer())
	var mesh: Mesh
	if res.is_empty():   # props have no cube faces
		var box := BoxMesh.new()
		box.size = Vector3.ONE * 0.6
		mesh = box
	else:
		var am := ArrayMesh.new()
		am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, res["arrays"] as Array, [], {}, VoxelMesher.SURFACE_FLAGS)
		mesh = am
	_blocks[key] = mesh
	return mesh


## Corner brackets of a centred box of `size` metres on a grid of `cell` metres: three bars at each corner, a box larger
## than one cell also gets thin edges. Surface 0 is the dark rim around the bars of surface 1, the thin edges have none.
func bracket_mesh(size: Vector3, cell: float, state: State) -> ArrayMesh:
	var key := [Vector3i((size * 100.0).round()), state]
	if _brackets.has(key):
		return _brackets[key] as ArrayMesh
	if _brackets.size() >= _CACHE_MAX:
		_brackets.clear()
	var h := size * 0.5
	var t := Feel.BRACKET_THICK * cell
	var big := maxf(size.x, maxf(size.y, size.z)) > cell * 1.5
	var bars: Array[AABB] = []
	for i in 8:
		var corner := Vector3(h.x if (i & 1) != 0 else -h.x, h.y if (i & 2) != 0 else -h.y, h.z if (i & 4) != 0 else -h.z)
		for axis in 3:
			var length := Feel.BRACKET_LEN * cell * (1.8 if size[axis] > cell * 1.5 else 1.0)
			var lo := corner - Vector3.ONE * t * 0.5
			var span := Vector3.ONE * t
			lo[axis] = corner[axis] - t * 0.5 - (length if corner[axis] > 0.0 else 0.0)
			span[axis] = length + t
			bars.append(AABB(lo, span))
	var rimmed := bars.size()
	if big:
		var thin := t * 0.3
		for axis in 3:
			for j in 4:
				var lo := -h
				var a := (axis + 1) % 3
				var b := (axis + 2) % 3
				lo[a] = (h[a] if (j & 1) != 0 else -h[a]) - thin * 0.5
				lo[b] = (h[b] if (j & 2) != 0 else -h[b]) - thin * 0.5
				var span := Vector3.ONE * thin
				span[axis] = size[axis]
				bars.append(AABB(lo, span))
	var m := _rimmed(bars, Feel.BRACKET_RIM * cell, state, rimmed)
	_brackets[key] = m
	return m


## A square frame on the face a block will stand on, in cell units in the plane z = 0.
func face_mesh(state: State) -> ArrayMesh:
	if _faces.has(state):
		return _faces[state] as ArrayMesh
	var h := 0.47
	var t := 0.03
	var bars: Array[AABB] = []
	for s: float in [-h, h]:
		bars.append(AABB(Vector3(-h - t * 0.5, s - t * 0.5, 0.0), Vector3(2.0 * h + t, t, 0.012)))
		bars.append(AABB(Vector3(s - t * 0.5, -h - t * 0.5, 0.0), Vector3(t, 2.0 * h + t, 0.012)))
	var m := _rimmed(bars, 0.01, state, bars.size())
	_faces[state] = m
	return m


## The first `outlined` bars get the rim.
func _rimmed(bars: Array[AABB], rim: float, state: State, outlined: int) -> ArrayMesh:
	if _solid.is_empty():
		for c in TINT:
			var s := BuildGhost._material(c, 1.0, false)
			s.albedo_color = Color(c.r * Feel.BRACKET_ENERGY, c.g * Feel.BRACKET_ENERGY, c.b * Feel.BRACKET_ENERGY, 1.0)
			s.transparency = BaseMaterial3D.TRANSPARENCY_DISABLED
			_solid.append(s)
		_rim = BuildGhost._material(Color(0.01, 0.02, 0.03), 1.0, false)
		_rim.transparency = BaseMaterial3D.TRANSPARENCY_DISABLED
		_rim.cull_mode = BaseMaterial3D.CULL_FRONT   # only the far side of the fatter bar: an outline around the bright one
	var m := ArrayMesh.new()
	for surf in 2:
		var v := PackedVector3Array()
		var idx := PackedInt32Array()
		var grow := Vector3.ONE * (rim if surf == 0 else 0.0)
		for b: AABB in bars.slice(0, outlined if surf == 0 else bars.size()):
			BuildGhost._add_bar(v, idx, b.position - grow, b.end + grow)
		m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, _arrays(v, idx))
		m.surface_set_material(surf, _rim if surf == 0 else _solid[state])
	return m


static func _arrays(v: PackedVector3Array, idx: PackedInt32Array) -> Array:
	var arr: Array = []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = v
	arr[Mesh.ARRAY_INDEX] = idx
	return arr
