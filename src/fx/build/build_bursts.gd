extends Node3D
## Weld sparks (one MultiMesh of streaks, moved here), flash lights and square shock rings.

const Feel := preload("res://src/look/feel_params.gd")
const GLOW := preload("res://src/fx/build/glow.gdshader")
const RING := preload("res://src/fx/build/ring.gdshader")
const CAP := 768
const LIGHTS := 4
const RINGS := 6
## The light of a weld.
const _WARM := Color(1.0, 0.68, 0.34)

var _mm: MultiMesh
var _pos := PackedVector3Array()
var _vel := PackedVector3Array()
var _age := PackedFloat32Array()
var _life := PackedFloat32Array()
var _size := PackedFloat32Array()
var _kind := PackedInt32Array()   # 0 spark, 1 chip (a small cube of a removed block)
var _col: Array[Color] = []
var _next := 0
## Slots in use, counted from the front. Only these are drawn, so at rest nothing is.
var _live := 0:
	set(v):
		_live = v
		_mm.visible_instance_count = v
var _lights: Array[OmniLight3D] = []
var _light_t := PackedFloat32Array()
var _light_e := PackedFloat32Array()
var _next_light := 0
var _rings: Array[MeshInstance3D] = []
var _ring_t := PackedFloat32Array()
var _next_ring := 0
var rng := RandomNumberGenerator.new()


func _ready() -> void:
	top_level = true
	rng.seed = 20261222
	_mm = MultiMesh.new()
	_mm.transform_format = MultiMesh.TRANSFORM_3D
	_mm.use_colors = true
	var bm := BoxMesh.new()
	bm.size = Vector3.ONE
	_mm.mesh = bm
	_mm.instance_count = CAP
	_mm.visible_instance_count = 0
	_pos.resize(CAP)
	_vel.resize(CAP)
	_age.resize(CAP)
	_life.resize(CAP)
	_size.resize(CAP)
	_kind.resize(CAP)
	_col.resize(CAP)
	var zero := Transform3D(Basis.from_scale(Vector3.ZERO), Vector3.ZERO)
	for i in CAP:
		_life[i] = 0.0
		_age[i] = 1.0
		_mm.set_instance_transform(i, zero)
	var mi := MultiMeshInstance3D.new()
	mi.multimesh = _mm
	var m := ShaderMaterial.new()
	m.shader = GLOW
	mi.material_override = m
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.custom_aabb = AABB(Vector3(-4000, -4000, -4000), Vector3(8000, 8000, 8000))
	add_child(mi)
	for i in LIGHTS:
		var l := OmniLight3D.new()
		l.omni_range = Feel.FLASH_RANGE
		l.light_energy = 0.0
		l.shadow_enabled = false
		l.visible = false
		add_child(l)
		_lights.append(l)
		_light_t.append(0.0)
		_light_e.append(0.0)
	var quad := QuadMesh.new()
	quad.size = Vector2(5.0, 5.0)
	for i in RINGS:
		var r := MeshInstance3D.new()
		r.mesh = quad
		var rm := ShaderMaterial.new()
		rm.shader = RING
		r.material_override = rm
		r.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		r.visible = false
		add_child(r)
		_rings.append(r)
		_ring_t.append(1.0)


func _emit(pos: Vector3, vel: Vector3, life: float, size: float, col: Color, kind: int, delay: float) -> void:
	var i := _next
	_next = (_next + 1) % CAP
	_pos[i] = pos
	_vel[i] = vel
	_age[i] = -delay
	_life[i] = life
	_size[i] = size
	_col[i] = col
	_kind[i] = kind
	_live = maxi(_live, i + 1)


## Sparks off the seam where the new block meets the surface: mostly along it, a little away.
func seam_sparks(centre: Vector3, normal: Vector3, cell: float, count: int, delay: float) -> void:
	var t1 := normal.cross(Vector3.UP if absf(normal.y) < 0.8 else Vector3.RIGHT).normalized()
	var t2 := normal.cross(t1)
	for k in count:
		var a := rng.randf() * TAU
		var dir := t1 * cos(a) + t2 * sin(a)
		var m := maxf(absf(cos(a)), absf(sin(a)))
		var from := centre + dir * (cell * 0.52 / m) - normal * cell * 0.46
		var vel := (dir + normal * rng.randf_range(0.15, 0.9)).normalized() * Feel.SPARK_SPEED * rng.randf_range(0.35, 1.25)
		_emit(from, vel, Feel.SPARK_LIFE * rng.randf_range(0.5, 1.2), rng.randf_range(0.016, 0.030), Color(7.0, 3.9, 1.2), 0, delay + rng.randf() * 0.05)


func weld_sparks(at: Vector3, outward: Vector3, count: int) -> void:
	for k in count:
		var jit := Vector3(rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1))
		_emit(at, (outward + jit).normalized() * rng.randf_range(1.0, 3.2), rng.randf_range(0.18, 0.4), rng.randf_range(0.010, 0.018), Color(6.0, 3.4, 1.1), 0, 0.0)


## Small cubes that drift off a dissolving block.
func chips(centre: Vector3, cell: float, col: Color, count: int, delay: float) -> void:
	for k in count:
		var off := Vector3(rng.randf_range(-0.5, 0.5), rng.randf_range(-0.5, 0.5), rng.randf_range(-0.5, 0.5))
		# Dust in the block's colour, every third piece a fleck of light in it.
		var tint := col * 1.2 + Color(0.05, 0.05, 0.05) if k % 3 != 0 else col * 2.0 + Color(0.35, 0.35, 0.35)
		_emit(centre + off * cell, off.normalized() * rng.randf_range(0.6, 2.4), rng.randf_range(0.3, 0.6), rng.randf_range(0.05, 0.11) * cell, tint, 1, delay + rng.randf() * 0.12)


func flash(at: Vector3, energy: float, colour := _WARM) -> void:
	var i := _next_light
	_next_light = (_next_light + 1) % LIGHTS
	_lights[i].light_color = colour
	_lights[i].global_position = at
	_light_t[i] = 0.0
	_light_e[i] = energy


func ring(at: Vector3, normal: Vector3, cell: float, delay: float) -> void:
	var i := _next_ring
	_next_ring = (_next_ring + 1) % RINGS
	var x := normal.cross(Vector3.UP if absf(normal.y) < 0.8 else Vector3.RIGHT).normalized()
	_rings[i].global_transform = Transform3D(Basis(x, normal.cross(x), normal).scaled(Vector3.ONE * cell), at)
	_ring_t[i] = -delay


func update(delta: float) -> void:
	var zero := Transform3D(Basis.from_scale(Vector3.ZERO), Vector3.ZERO)
	var any := false
	for i in _live:
		if _age[i] >= _life[i]:
			continue
		_age[i] += delta
		var age := _age[i]
		if age >= _life[i] or age < 0.0:
			_mm.set_instance_transform(i, zero)
			any = any or age < 0.0
			continue
		any = true
		var f := age / _life[i]
		var v := _vel[i] * exp(-delta * (3.2 if _kind[i] == 0 else 2.0))
		_vel[i] = v
		_pos[i] += v * delta
		var s := _size[i] * (1.0 - f * f)
		var basis := Basis.from_scale(Vector3.ONE * s)
		if _kind[i] == 0 and v.length_squared() > 0.001:
			var z := v.normalized()
			var x := (Vector3.UP if absf(z.y) < 0.95 else Vector3.RIGHT).cross(z).normalized()
			basis = Basis(x * s, z.cross(x) * s, z * (s + v.length() * 0.045))
		else:
			basis = Basis(Vector3(0.6, 0.8, 0.0).normalized(), age * 7.0 + float(i)) * basis
		_mm.set_instance_transform(i, Transform3D(basis, _pos[i]))
		var c := _col[i]
		var cool := 1.0 - f
		if _kind[i] == 0:
			_mm.set_instance_color(i, Color(c.r * (0.35 + 0.65 * cool), c.g * cool * cool, c.b * cool * cool * cool, 1.0))
		else:
			_mm.set_instance_color(i, Color(c.r * cool, c.g * cool, c.b * cool, 1.0))
	if not any:
		_live = 0
	for i in LIGHTS:
		_light_t[i] += delta
		var a := 1.0 - _light_t[i] / 0.34
		_lights[i].visible = a > 0.0
		_lights[i].light_energy = _light_e[i] * a * a if a > 0.0 else 0.0
	for i in RINGS:
		_ring_t[i] += delta / Feel.RIPPLE_TIME
		var p := _ring_t[i]
		_rings[i].visible = p >= 0.0 and p < 1.0
		(_rings[i].material_override as ShaderMaterial).set_shader_parameter("progress", clampf(p, 0.0, 1.0))


func clear() -> void:
	for i in CAP:
		_age[i] = _life[i]
		_mm.set_instance_transform(i, Transform3D(Basis.from_scale(Vector3.ZERO), Vector3.ZERO))
	_live = 0
	for i in LIGHTS:
		_light_e[i] = 0.0
		_lights[i].visible = false
	for i in RINGS:
		_ring_t[i] = 2.0
		_rings[i].visible = false
