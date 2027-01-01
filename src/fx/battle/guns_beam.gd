class_name GunsBeam
extends "res://src/fx/battle/guns_effect.gd"
## A running beam (`BattleGuns.beam` and `maw_beam`). The stage may move the ends (`from_local`, `to_pos`) or `stop` it.

const SHADER := preload("res://src/fx/battle/guns_beam.gdshader")
const RING := preload("res://src/fx/battle/guns_ring.gdshader")
## Seconds of the thin pilot beam before the Maw's beam opens.
const MAW_PILOT_S := 0.22
const MAW_OPEN_S := 0.22
const MAW_RINGS := 6
const MAW_STRANDS := 3

var from_node: Node3D = null
var from_local := Vector3.ZERO
var to_node: Node3D = null
var to_pos := Vector3.ZERO
var seconds := 1.0
var age := 0.0
var colour := Color(0.3, 0.6, 1.0)
var deep := Color(0.1, 0.2, 1.0)
## Radii in metres at full strength.
var core_r := 0.5
var sheath_r := 1.6
var glow_r := 5.0
var maw := false
var seed_value := 0.0
## The two ends as drawn last step.
var a := Vector3.ZERO
var b := Vector3.ZERO

var _box: MeshInstance3D = null
var _mat: ShaderMaterial = null
var _lights: Array[OmniLight3D] = []
var _rings: Array[MeshInstance3D] = []
var _ring_mats: Array[ShaderMaterial] = []
var _spark_debt := 0.0
var _land_t := 0.0


func start(guns: BattleGuns) -> void:
	_box = MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3.ONE
	_box.mesh = bm
	_mat = ShaderMaterial.new()
	_mat.shader = SHADER
	_mat.set_shader_parameter("colour", Vector3(colour.r, colour.g, colour.b))
	_mat.set_shader_parameter("deep", Vector3(deep.r, deep.g, deep.b))
	_mat.set_shader_parameter("seed", seed_value)
	_mat.set_shader_parameter("flow", core_r * 110.0 if maw else core_r * 260.0)
	_mat.set_shader_parameter("tip", 1.0)
	var hot := Color(1.0, 0.86, 0.68) if maw else colour.lerp(Color.WHITE, 0.8)
	_mat.set_shader_parameter("hot", Vector3(hot.r, hot.g, hot.b))
	_mat.set_shader_parameter("glow_gain", 0.3 if maw else 0.3)
	_mat.set_shader_parameter("sheath_gain", 1.1 if maw else 0.85)
	_mat.set_shader_parameter("core_base", 2.6 if maw else 1.8)
	_mat.set_shader_parameter("maw", 1.0 if maw else 0.0)
	_mat.render_priority = 2
	_box.material_override = _mat
	_box.top_level = true
	_box.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_box.visible = false
	guns.add_child(_box)
	var n := 6 if maw else 3
	for i in n:
		var range_m := core_r * 42.0 if maw else maxf(core_r * 70.0, 22.0)
		_lights.append(guns.make_light(colour, range_m))
	if maw:
		var quad := QuadMesh.new()
		quad.size = Vector2(2.0, 2.0)
		for i in MAW_RINGS:
			var mi := MeshInstance3D.new()
			mi.mesh = quad
			var m := ShaderMaterial.new()
			m.shader = RING
			m.set_shader_parameter("colour", Vector3(colour.r, colour.g, colour.b))
			m.set_shader_parameter("seed", float(i) * 3.7)
			m.render_priority = 3
			mi.material_override = m
			mi.top_level = true
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			mi.visible = false
			guns.add_child(mi)
			_rings.append(mi)
			_ring_mats.append(m)


## Lets it die over the next few frames.
func stop() -> void:
	seconds = minf(seconds, age + _release())


func step(guns: BattleGuns, dt: float) -> bool:
	age += dt
	if age >= seconds:
		drop()
		return false
	_read_ends()
	var span := b - a
	var length := span.length()
	if length < 0.5:
		_box.visible = false
		return true
	var dir := span / length
	var release := clampf((seconds - age) / _release(), 0.0, 1.0)
	var open := 1.0
	var power := 1.0
	if maw:
		var k := clampf((age - MAW_PILOT_S) / MAW_OPEN_S, 0.0, 1.0)
		var burst := sin(clampf((age - MAW_PILOT_S) / (MAW_OPEN_S * 3.0), 0.0, 1.0) * PI)
		open = 0.07 + 0.93 * (1.0 - pow(1.0 - k, 3.0)) + 0.22 * burst
		power = minf(age / 0.05, 1.0) * (1.0 + 0.5 * burst)
	else:
		var k := clampf(age / 0.07, 0.0, 1.0)
		open = 0.35 + 0.65 * k + 0.35 * sin(clampf(age / 0.22, 0.0, 1.0) * PI)
		power = 1.0 + 0.8 * (1.0 - clampf(age / 0.2, 0.0, 1.0))
	open *= 0.15 + 0.85 * pow(release, 0.7)
	power *= smoothstep(0.0, 0.5, release)
	var flick := 0.92 + 0.08 * sin(age * 93.0 + seed_value) * sin(age * 37.0)
	_place_box(dir, length, glow_r * open * 1.8)
	_mat.set_shader_parameter("a", a)
	_mat.set_shader_parameter("b", b)
	_mat.set_shader_parameter("core_r", core_r * open * flick)
	_mat.set_shader_parameter("sheath_r", sheath_r * open)
	_mat.set_shader_parameter("glow_r", glow_r * maxf(open, 0.3))
	_mat.set_shader_parameter("intensity", power)
	_mat.set_shader_parameter("fx_time", guns.clock)
	if maw:
		_dress_maw(guns, dt, dir, length, open, power, release)
	else:
		_dress_turret(guns, dt, dir, length, open, power)
	_land_t -= dt
	if _land_t <= 0.0:
		_land_t = 0.25
		guns.landed.emit(b, "maw" if maw else "beam")
	return true


func drop() -> void:
	if _box != null and is_instance_valid(_box):
		_box.queue_free()
	_box = null
	for l in _lights:
		if is_instance_valid(l):
			l.queue_free()
	_lights.clear()
	for r in _rings:
		if is_instance_valid(r):
			r.queue_free()
	_rings.clear()


func _release() -> float:
	return 0.7 if maw else 0.16


func _read_ends() -> void:
	if from_node != null and is_instance_valid(from_node):
		a = from_node.to_global(from_local)
	if to_node != null and is_instance_valid(to_node):
		b = to_node.to_global(to_pos)
	elif to_node == null:
		b = to_pos


func _place_box(dir: Vector3, length: float, radius: float) -> void:
	var up := Vector3.UP if absf(dir.y) < 0.95 else Vector3.RIGHT
	var x := up.cross(dir).normalized()
	var y := dir.cross(x)
	var size := radius * 2.0
	_box.global_transform = Transform3D(Basis(x * size, y * size, dir * (length + size)), (a + b) * 0.5)
	_box.visible = true


func _dress_turret(guns: BattleGuns, dt: float, dir: Vector3, length: float, open: float, power: float) -> void:
	var w := core_r * open
	var turn := sin(age * 7.0 + seed_value) * 0.15
	guns.glow(a + dir * w, colour, 0.5 * power, w * 7.0, 4, 1.5, 6, seed_value + turn)
	guns.glow(b - dir * w, colour, 0.7 * power, w * (13.0 + 2.5 * sin(age * 61.0)), 4, 1.6, 9, seed_value * 3.0 - age * 2.0)
	guns.glow(b - dir * w, Color(1.0, 0.75, 0.45), 0.8 * power, w * 3.6, 3, 2.5)
	_spark_debt += dt * 90.0
	while _spark_debt >= 1.0:
		_spark_debt -= 1.0
		var hot := colour.lerp(Color(1.0, 0.7, 0.35), 0.6)
		guns.sparks(b, -dir, 1, core_r * 55.0, hot, core_r * 0.35, 0.45, 0.0, 1.1)
		if guns.rng.randf() < 0.12:
			guns.smoke(b - dir * w, -dir * core_r * 6.0 + guns.random_dir() * core_r * 3.0, 1.2, core_r, 2.0,
					core_r, core_r * 5.0, 1.4, Color(1.0, 0.5, 0.2), 0.25, 0.8, 0.5)
	var lit := power * open
	_set_light(0, a + dir * core_r * 5.0, 2.2 * lit)
	_set_light(1, b - dir * core_r * 4.0, 3.5 * lit)
	_set_light(2, a + dir * length * 0.5, 1.4 * lit)


func _dress_maw(guns: BattleGuns, dt: float, dir: Vector3, length: float, open: float, power: float, release: float) -> void:
	var w := core_r * open
	var full := smoothstep(MAW_PILOT_S, MAW_PILOT_S + MAW_OPEN_S, age) * release
	# the muzzle: a star with long streaks
	guns.glow(a + dir * w * 1.5, colour, 0.26 * power * release, core_r * (3.0 + 2.6 * full) + 1.0, 4, 1.2, 12, seed_value + age * 0.35)
	guns.glow(a + dir * w, Color(1.0, 0.16, 0.008), 0.18 * power * release, core_r * (0.9 + 0.5 * full), 3, 2.0)
	guns.glow(b, colour, 0.7 * power * release, core_r * 9.0 * open + 2.0, 4, 1.0, 9, -age * 1.3)
	# strands of lightning winding round the beam
	var frame := int(age * 30.0)
	var jit := RandomNumberGenerator.new()
	var reach := minf(length, core_r * 90.0)
	var up := Vector3.UP if absf(dir.y) < 0.95 else Vector3.RIGHT
	var x := up.cross(dir).normalized()
	var y := dir.cross(x)
	for k in MAW_STRANDS:
		jit.seed = hash(Vector3i(frame, k, int(seed_value * 1000.0)))
		var prev := a + dir * core_r
		var n := 60
		for i in range(1, n + 1):
			var f := float(i) / float(n)
			var s := core_r + reach * f
			var ang := s / (core_r * 6.5) + float(k) * TAU / float(MAW_STRANDS) - age * 11.0
			var rad := sheath_r * open * (0.75 + 0.5 * jit.randf()) * smoothstep(0.0, 0.08, f)
			var p := a + dir * s + (x * cos(ang) + y * sin(ang)) * rad
			p += (x * jit.randf_range(-1.0, 1.0) + y * jit.randf_range(-1.0, 1.0)) * core_r * 0.35
			var fade := (1.0 - f) * full
			var thick := core_r * (0.14 + 0.12 * jit.randf()) * open
			var live := 0.3 + 1.4 * jit.randf() * jit.randf()  # arcs, not a wire: bright here, nearly gone there
			var mid := prev.lerp(p, 0.3 + 0.4 * jit.randf())
			mid += (x * jit.randf_range(-1.0, 1.0) + y * jit.randf_range(-1.0, 1.0)) * core_r * 0.55
			# broken: whole stretches of a strand are dark, what is left reads as arcs
			if Vector2i(frame + i / 5, k).x % 3 != 0 or jit.randf() < 0.2:
				for seg: PackedVector3Array in [PackedVector3Array([prev, mid]), PackedVector3Array([mid, p])]:
					guns.live_ribbon(seg[0], seg[1], thick * 0.4, thick * 0.4, colour.lerp(Color(1.0, 0.3, 0.04), 0.5), live * fade * power * 0.8, 0.5)
					guns.live_ribbon(seg[0], seg[1], thick * 2.6, thick * 2.6, colour, 0.16 * live * fade * power, 0.0)
			prev = p
	# rings of shock running out from the muzzle
	for i in _rings.size():
		var cycle := (age - MAW_PILOT_S) * 2.3 - float(i) / float(MAW_RINGS)
		var ring := _rings[i]
		if cycle < 0.0:
			ring.visible = false
			continue
		var t := fposmod(cycle, 1.0)
		var r := core_r * (2.4 + 7.0 * sqrt(t))
		var at := a + dir * (t * minf(length, core_r * 55.0))
		ring.global_transform = Transform3D(Basis(x * r, y * r, dir * r), at)
		ring.visible = true
		_ring_mats[i].set_shader_parameter("age", t)
		_ring_mats[i].set_shader_parameter("strength", full * 0.75)
	# the far end throws sparks and molten pieces
	_spark_debt += dt * 260.0 * full
	while _spark_debt >= 1.0:
		_spark_debt -= 1.0
		guns.sparks(b, -dir, 1, core_r * 22.0, Color(1.0, 0.55, 0.2), core_r * 0.09, 1.4, 0.0, 1.5)
		if guns.rng.randf() < 0.06:
			guns.smoke(b, -dir * core_r * 3.0 + guns.random_dir() * core_r * 4.0, 0.8, core_r * 0.4, 1.0,
					core_r * 0.6, core_r * 3.0, 3.0, Color(1.0, 0.45, 0.15), 0.3, 1.2, 0.55)
	var lit := power * open
	for i in 5:
		var s := core_r * (2.0 + float(i * i) * 6.0)
		_set_light(i, a + dir * minf(s, length) + y * core_r * 2.0, 3.0 * lit)
	_set_light(5, b - dir * core_r * 3.0, 5.0 * lit)


func _set_light(i: int, pos: Vector3, amount: float) -> void:
	var l := _lights[i]
	l.global_position = pos
	l.light_energy = BattleGuns.light_energy(amount, l.omni_range)
