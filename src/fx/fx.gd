class_name Fx
extends Node3D
## Particle bursts, space dust and beam helpers. Everything is generated in code.

const POOL := 24
const SPARK_POOL := 16
const GLOW_SLOTS := 4

var _pool: Array[CPUParticles3D] = []
var _next := 0
var _cube_mesh: BoxMesh
var _cube_mat: StandardMaterial3D
var _shrink: Curve
var _sparks: Array[CPUParticles3D] = []
var _next_spark := 0
var _spark_mat: StandardMaterial3D
var _flash: OmniLight3D
var _flash_e := 0.0
var _glow: Array[MeshInstance3D] = []
var _glow_mat: Array[StandardMaterial3D] = []
var _glow_a: PackedFloat32Array = PackedFloat32Array()
var _glow_size: PackedFloat32Array = PackedFloat32Array()


func _ready() -> void:
	_cube_mesh = BoxMesh.new()
	_cube_mesh.size = Vector3(0.28, 0.28, 0.28)
	_cube_mat = StandardMaterial3D.new()
	_cube_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_cube_mat.vertex_color_use_as_albedo = true
	_cube_mesh.material = _cube_mat
	_shrink = Curve.new()
	_shrink.add_point(Vector2(0.0, 1.0))
	_shrink.add_point(Vector2(1.0, 0.0))
	for i in POOL:
		var p := CPUParticles3D.new()
		p.top_level = true
		p.emitting = false
		p.one_shot = true
		p.explosiveness = 1.0
		p.local_coords = false
		p.lifetime = 0.8
		p.randomness = 0.4
		p.mesh = _cube_mesh
		p.direction = Vector3.UP
		p.spread = 180.0
		p.gravity = Vector3.ZERO
		p.damping_min = 1.5
		p.damping_max = 3.5
		p.scale_amount_min = 0.5
		p.scale_amount_max = 1.3
		p.scale_amount_curve = _shrink
		p.visibility_aabb = AABB(Vector3(-60, -60, -60), Vector3(120, 120, 120))
		# Hidden until its first burst: a CPUParticles3D that never emitted may draw its uninitialised
		# instance buffer, which shows as long streaks across the whole sky.
		p.visible = false
		add_child(p)
		_pool.append(p)
	_build_impact()


## Short burst of small cubes at a world position.
func burst(world_pos: Vector3, color: Color, amount := 10, speed := 6.0) -> void:
	if _pool.is_empty():
		return
	var p := _pool[_next]
	_next = (_next + 1) % _pool.size()
	p.emitting = false
	p.amount = maxi(amount, 1)
	p.initial_velocity_min = speed * 0.4
	p.initial_velocity_max = speed
	p.color = color
	p.global_position = world_pos
	p.restart()
	p.visible = true
	p.emitting = true


## Space dust: world-space particles around the camera, so speed is visible.
func make_dust(camera: Camera3D) -> void:
	var d := CPUParticles3D.new()
	d.local_coords = false
	d.amount = 700
	d.lifetime = 6.0
	d.preprocess = 6.0
	d.explosiveness = 0.0
	d.emission_shape = CPUParticles3D.EMISSION_SHAPE_BOX
	d.emission_box_extents = Vector3(60, 60, 60)  # half extents: a 120 m box
	d.direction = Vector3.ZERO
	d.spread = 0.0
	d.initial_velocity_min = 0.0
	d.initial_velocity_max = 0.0
	d.gravity = Vector3.ZERO
	d.visibility_aabb = AABB(Vector3(-130, -130, -130), Vector3(260, 260, 260))
	d.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var quad := QuadMesh.new()
	quad.size = Vector2(0.045, 0.045)
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	mat.albedo_color = Color(0.45, 0.5, 0.62, 1.0)
	mat.distance_fade_mode = BaseMaterial3D.DISTANCE_FADE_PIXEL_ALPHA
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.distance_fade_min_distance = 3.0
	mat.distance_fade_max_distance = 12.0
	quad.material = mat
	d.mesh = quad
	d.scale_amount_min = 0.5
	d.scale_amount_max = 1.5
	camera.add_child(d)
	d.emitting = true


## Additive unshaded material for beams.
static func beam_material(color: Color) -> Material:
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.albedo_color = color
	m.disable_receive_shadows = true
	return m


## Unit box, spans from..to once placed with place_beam.
static func make_beam() -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3.ONE
	mi.mesh = bm
	mi.material_override = beam_material(Color(0.4, 0.9, 1.0, 0.85))
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return mi


static func place_beam(mi: MeshInstance3D, from: Vector3, to: Vector3, width: float) -> void:
	var dir := to - from
	var length := dir.length()
	if length < 0.001:
		mi.visible = false
		return
	var z := dir / length
	var up := Vector3.UP if absf(z.y) < 0.99 else Vector3.RIGHT
	var x := up.cross(z).normalized()
	var y := z.cross(x)
	var b := Basis(x * width, y * width, z * length)
	var t := Transform3D(b, (from + to) * 0.5)
	mi.visible = true
	if mi.is_inside_tree():
		mi.global_transform = t
	else:
		mi.transform = t


# --- beam impact ------------------------------------------------------------------------

func _build_impact() -> void:
	var cube := BoxMesh.new()
	cube.size = Vector3(0.1, 0.1, 0.1)
	_spark_mat = StandardMaterial3D.new()
	_spark_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_spark_mat.vertex_color_use_as_albedo = true
	cube.material = _spark_mat
	for i in SPARK_POOL:
		var p := CPUParticles3D.new()
		p.top_level = true
		p.emitting = false
		p.one_shot = true
		p.explosiveness = 1.0
		p.local_coords = false
		p.lifetime = 0.4
		p.randomness = 0.5
		p.mesh = cube
		p.spread = 55.0
		p.gravity = Vector3.ZERO
		p.damping_min = 4.0
		p.damping_max = 9.0
		p.scale_amount_min = 0.5
		p.scale_amount_max = 1.6
		p.scale_amount_curve = _shrink
		p.visibility_aabb = AABB(Vector3(-40, -40, -40), Vector3(80, 80, 80))
		p.visible = false   # see the burst pool: hidden until the first emit
		add_child(p)
		_sparks.append(p)
	_flash = OmniLight3D.new()
	_flash.light_color = Color(1.0, 0.7, 0.35)
	_flash.omni_range = 14.0
	_flash.shadow_enabled = false
	_flash.light_energy = 0.0
	_flash.top_level = true
	add_child(_flash)
	var sph := SphereMesh.new()
	sph.radius = 0.5
	sph.height = 1.0
	sph.radial_segments = 12
	sph.rings = 6
	for i in GLOW_SLOTS:
		var m := StandardMaterial3D.new()
		m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		m.disable_receive_shadows = true
		var mi := MeshInstance3D.new()
		mi.mesh = sph
		mi.material_override = m
		mi.top_level = true
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mi.visible = false
		add_child(mi)
		_glow.append(mi)
		_glow_mat.append(m)
		_glow_a.append(0.0)
		_glow_size.append(1.0)


## Spark burst thrown out of a surface. `strong` = a ship hull (bright, many), else rock (few, dull).
func spark(world_pos: Vector3, normal: Vector3, strong: bool, amount: int, speed: float) -> void:
	if _sparks.is_empty():
		return
	var p := _sparks[_next_spark]
	_next_spark = (_next_spark + 1) % _sparks.size()
	p.emitting = false
	p.amount = maxi(amount, 1)
	p.direction = normal if normal.length_squared() > 0.01 else Vector3.UP
	p.initial_velocity_min = speed * 0.35
	p.initial_velocity_max = speed
	var c := Color(3.0, 2.4, 1.2) if strong else Color(0.9, 0.8, 0.7)
	p.color = c
	p.global_position = world_pos
	p.restart()
	p.visible = true
	p.emitting = true


## Short light flash at the impact point (decays by itself).
func flash(world_pos: Vector3, energy: float) -> void:
	if energy <= 0.0:
		return
	_flash.global_position = world_pos
	_flash_e = maxf(_flash_e, energy)


## Molten spot on a hull: slot picks one of a few independent spots, size in metres.
func glow(slot: int, world_pos: Vector3, size: float) -> void:
	var i := clampi(slot, 0, GLOW_SLOTS - 1)
	_glow[i].global_position = world_pos
	_glow_a[i] = 1.0
	_glow_size[i] = size


## Call once per frame with the seconds the spot needs to fade out.
func update_impact(delta: float, glow_time: float) -> void:
	_flash_e = maxf(_flash_e - delta * 40.0, 0.0)
	_flash.light_energy = _flash_e
	for i in GLOW_SLOTS:
		var a := _glow_a[i]
		if a <= 0.0:
			_glow[i].visible = false
			continue
		a = maxf(a - delta / maxf(glow_time, 0.05), 0.0)
		_glow_a[i] = a
		var mi := _glow[i]
		mi.visible = a > 0.0
		var sz := _glow_size[i] * (0.6 + 0.4 * a)
		mi.scale = Vector3(sz, sz, sz)
		_glow_mat[i].albedo_color = Color(3.0, 1.2 + 0.8 * a, 0.35, 0.15 + 0.7 * a * a)
