extends MultiMeshInstance3D
## Many instances of one effect mesh in one draw. `add` writes into a ring (effects the shader moves by itself from
## their start time); `begin`, `push` and `finish` rewrite the whole set each step (effects that follow nodes).

var material: ShaderMaterial = null
var capacity := 0
var used := 0

var _next := 0


func setup(cap: int, mesh: Mesh, mat: Material) -> void:
	capacity = cap
	material = mat as ShaderMaterial
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.use_custom_data = true
	mm.mesh = mesh
	mm.instance_count = cap
	mm.visible_instance_count = 0
	multimesh = mm
	material_override = mat
	top_level = true
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	# the instances are placed by their shaders: the box of the node must never cull them
	custom_aabb = AABB(Vector3.ONE * -100000.0, Vector3.ONE * 200000.0)


func add(xf: Transform3D, colour: Color, custom: Color) -> void:
	_write(_next, xf, colour, custom)
	_next = (_next + 1) % capacity
	if used < capacity:
		used += 1
		multimesh.visible_instance_count = used


func begin() -> void:
	used = 0


func push(xf: Transform3D, colour: Color, custom: Color) -> void:
	if used >= capacity:
		return
	_write(used, xf, colour, custom)
	used += 1


func finish() -> void:
	multimesh.visible_instance_count = used


func clear() -> void:
	used = 0
	_next = 0
	multimesh.visible_instance_count = 0


func set_time(t: float) -> void:
	if material != null:
		material.set_shader_parameter("fx_time", t)


func _write(i: int, xf: Transform3D, colour: Color, custom: Color) -> void:
	multimesh.set_instance_transform(i, xf)
	multimesh.set_instance_color(i, colour)
	multimesh.set_instance_custom_data(i, custom)
