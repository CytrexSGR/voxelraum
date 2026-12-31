class_name PropRenderer
extends Node3D
## Draws the prop cells (PIPE, GIRDER, ANTENNA, PANEL, BOOM, NEON) of one body as meshes (docs/plan-build-2.md, P6):
## one MultiMeshInstance3D per prop kind present, transform from the cell centre and `Modules.basis(rot)`,
## instance colour = paint (unpainted = the kit colour of the role), rebuilt only on the body's signals.
## A prop with a model (`PartModels.PROPS`) is drawn from it: the part material, the paint in the instance's custom data.
## Props have no collision; the cube mesher skips them once P3 (SHAPE_PROP) is merged, until then a prop
## cell is drawn as a cube and as a mesh.

## [block id, mesh key, role] per kind.
const KINDS: Array = [
	[Blocks.PIPE, "prop_pipe", Roles.PIPE],
	[Blocks.GIRDER, "prop_girder", Roles.GIRDER],
	[Blocks.ANTENNA, "prop_antenna", Roles.ANTENNA],
	[Blocks.PANEL, "prop_panel", Roles.PANEL],
	[Blocks.BOOM, "prop_boom", Roles.GIRDER],
	[Blocks.NEON, "prop_neon", Roles.LIGHT],
]
const _GLOW_SHADER := """
shader_type spatial;
uniform float energy = 2.5;
uniform vec3 unpainted : source_color = vec3(0.35, 0.9, 1.0);
void fragment() {
	// instance alpha: 1 = painted (emit the paint colour), 0 = unpainted (emit the kit colour)
	ALBEDO = vec3(0.03);
	EMISSION = mix(unpainted, COLOR.rgb, step(0.5, COLOR.a)) * energy;
}
"""
static var _glow_shader: Shader = null

var body: VoxelBody
## Milliseconds the last `rebuild` took (for the measurement).
var last_rebuild_ms := 0.0

var _mmis: Dictionary = {}      # block id -> MultiMeshInstance3D
var _srcs: Dictionary = {}      # block id -> source Mesh (to notice a swapped GLB)
var _base_colour: Dictionary = {}  # block id -> Color (linear), colour of an unpainted instance
var _buffers: Dictionary = {}   # block id -> PackedFloat32Array last handed to the MultiMesh (16 floats per instance)
var _faction_built := -1
var _look := Look.level  # the level the instances are drawn for


static func attach(b: VoxelBody) -> PropRenderer:
	PropMeshes.ensure_registered()
	for c in b.get_children():
		if c is PropRenderer:
			return c as PropRenderer
	var pr := PropRenderer.new()
	pr.name = "PropRenderer"
	pr.body = b
	pr.add_to_group(Look.GROUP)
	b.add_child(pr)
	b.cells_edited.connect(pr.rebuild)
	b.voxels_changed.connect(pr._on_damage)
	pr.rebuild()
	return pr


## A damage tick: only a lost prop (or a new faction, which has its own meshes) is a reason to build them again.
func _on_damage() -> void:
	var ids: Array[int] = []
	for kind: Array in KINDS:
		ids.append(kind[0] as int)
	if body.faction != _faction_built or body.lost_any(ids):
		rebuild()


## A switch of the look while out of the tree reaches no group.
func _enter_tree() -> void:
	if _look != Look.level:
		look_changed()


## The two levels draw props with different materials.
func look_changed() -> void:
	_look = Look.level
	_faction_built = -1
	rebuild()


## Number of prop instances of block `id` (0 when none).
func instance_count(id: int) -> int:
	var mmi := _mmis.get(id, null) as MultiMeshInstance3D
	return 0 if mmi == null else mmi.multimesh.instance_count


func total_instances() -> int:
	var n := 0
	for id: int in _mmis.keys():
		n += instance_count(id)
	return n


## The instance buffer last handed to the MultiMesh of block `id`: per instance 12 floats of transform
## (rows x y z of basis columns + origin) and 4 of colour; alpha 1 = painted. (Headless dummy rendering
## keeps no MultiMesh data, so tests read it here.)
func buffer_of(id: int) -> PackedFloat32Array:
	return _buffers.get(id, PackedFloat32Array()) as PackedFloat32Array


func instance_of(id: int) -> MultiMeshInstance3D:
	return _mmis.get(id, null) as MultiMeshInstance3D


## Rebuilds the instances of every prop kind from the grid.
func rebuild() -> void:
	if body == null or body.grid == null:
		return
	var t0 := Time.get_ticks_usec()
	if _faction_built != body.faction:
		for id: int in _mmis.keys():
			(_mmis[id] as Node).queue_free()
		_mmis.clear()
		_srcs.clear()
		_faction_built = body.faction
	var g := body.grid
	var vs := body.voxel_size
	var sc := Vector3(vs, vs, vs)
	for kind: Array in KINDS:
		var id: int = kind[0]
		var n := g.count_of(id)
		if n == 0:
			var old := _mmis.get(id, null) as Node
			if old != null:
				old.queue_free()
				_mmis.erase(id)
			_buffers.erase(id)
			continue
		var mmi := _ensure(id, kind[1] as String, kind[2] as int, n)
		if mmi == null:
			continue
		var bs_scale := sc / PartModels.DESIGN_VS if PartModels.get_prop(id) != null else sc
		var buf := PackedFloat32Array()
		buf.resize(n * 16)
		var base: Color = _base_colour[id]
		var k := 0
		var i := g.cells.find(id, 0)
		while i >= 0 and k < n:
			var c := g.coords(i)
			var bs := Modules.basis(g.rot[i]).scaled_local(bs_scale)
			var o := body.origin_offset + (Vector3(c) + Vector3(0.5, 0.5, 0.5)) * vs
			var painted := g.paint[i] != 0
			var col := Blocks.paint_linear(g.paint[i]) if painted else base
			var j := k * 16
			buf[j] = bs.x.x
			buf[j + 1] = bs.y.x
			buf[j + 2] = bs.z.x
			buf[j + 3] = o.x
			buf[j + 4] = bs.x.y
			buf[j + 5] = bs.y.y
			buf[j + 6] = bs.z.y
			buf[j + 7] = o.y
			buf[j + 8] = bs.x.z
			buf[j + 9] = bs.y.z
			buf[j + 10] = bs.z.z
			buf[j + 11] = o.z
			buf[j + 12] = col.r
			buf[j + 13] = col.g
			buf[j + 14] = col.b
			buf[j + 15] = 1.0 if painted else 0.0
			k += 1
			i = g.cells.find(id, i + 1)
		mmi.multimesh.buffer = buf
		_buffers[id] = buf
	last_rebuild_ms = float(Time.get_ticks_usec() - t0) * 0.001


func _ensure(id: int, key: String, role: int, n: int) -> MultiMeshInstance3D:
	var model := PartModels.get_prop(id)
	var src: Mesh = model if model != null else MeshSlots.get_mesh(key, body.faction)
	var mmi := _mmis.get(id, null) as MultiMeshInstance3D
	if mmi != null and _srcs.get(id, null) != src:
		mmi.queue_free()
		mmi = null
		_mmis.erase(id)
	if src == null:
		return null
	if mmi == null:
		mmi = MultiMeshInstance3D.new()
		mmi.name = key
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		var dup := src.duplicate() as Mesh
		if model != null:
			mm.use_custom_data = true  # an instance colour would multiply the tone in the vertex colour
			dup.surface_set_material(0, PartModels.prop_material(id, body.faction))
			_base_colour[id] = Color(0, 0, 0)
		else:
			mm.use_colors = true
			_base_colour[id] = _apply_materials(dup, src, role)
		mm.mesh = dup
		mmi.multimesh = mm
		mmi.visibility_range_end = Tuning.g().prop_visibility_end
		add_child(mmi)
		_mmis[id] = mmi
		_srcs[id] = src
	if mmi.multimesh.instance_count != n:
		mmi.multimesh.instance_count = n
	return mmi


## Kit materials per surface; returns the colour (linear) of an unpainted instance. Metal surfaces take the
## instance colour as albedo (paint), glow surfaces as emission.
func _apply_materials(dup: Mesh, src: Mesh, role: int) -> Color:
	var kit := FactionKits.get_kit(body.faction)
	var unpainted := Color.WHITE
	for s in src.get_surface_count():
		var sname := ""
		if src is ArrayMesh:
			sname = (src as ArrayMesh).surface_get_name(s).to_lower()
		var mat: Material
		if sname.contains("glow"):
			mat = _glow_material(kit)
		elif sname.contains("accent"):
			mat = kit.prop_material(Roles.ACCENT, Roles.WARNING) if Look.on() else _paint_material(kit, Roles.WARNING, false)
		else:
			# own StandardMaterial3D: paint needs vertex colour, which no kit.mesh_material (a ShaderMaterial
			# after P3) is guaranteed to read; never emissive, only the glow surface lights up
			var base_c := kit.secondary if role == Roles.GIRDER else kit.base
			var sm := _paint_material(kit, base_c, true)
			unpainted = sm.albedo_color.srgb_to_linear()
			sm.albedo_color = Color.WHITE
			mat = kit.prop_material(role) if Look.on() else sm
		dup.surface_set_material(s, mat)
	return unpainted


## Matt kit metal in `c` (sRGB); `vertex_paint` switches the instance colour on as albedo.
func _paint_material(kit: FactionKit, c: Color, vertex_paint: bool) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.roughness = kit.roughness
	m.metallic_specular = kit.specular
	m.albedo_color = Color(c.r * kit.albedo_gain * kit.tint.r, c.g * kit.albedo_gain * kit.tint.g,
		c.b * kit.albedo_gain * kit.tint.b) if vertex_paint else c
	m.vertex_color_use_as_albedo = vertex_paint
	return m


func _glow_material(kit: FactionKit) -> Material:
	if _glow_shader == null:
		_glow_shader = Shader.new()
		_glow_shader.code = _GLOW_SHADER
	var m := ShaderMaterial.new()
	m.shader = _glow_shader
	m.set_shader_parameter("energy", kit.emission_energy)
	m.set_shader_parameter("unpainted", kit.emissive)
	return m
