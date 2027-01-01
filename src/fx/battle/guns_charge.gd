class_name GunsCharge
extends "res://src/fx/battle/guns_effect.gd"
## The Maw's charge (`BattleGuns.maw_charge`): motes and streaks spiral into the throat, a ball of plasma grows there,
## lightning reaches for the jaws and the glow lights the mouth. After `seconds` it holds until `stop` or the beam's end.

const MOTES := preload("res://src/fx/battle/guns_charge.gdshader")
const ORB := preload("res://src/fx/battle/guns_orb.gdshader")
const STREAM := preload("res://src/fx/battle/guns_stream.gdshader")
const COUNT := 1000

var node: Node3D = null
var local := Vector3.ZERO
var axis := Vector3.FORWARD
var radius := 20.0
var seconds := 4.0
var colour := Color(1.0, 0.17, 0.015)
var age := 0.0
## Seconds after which it ends by itself, below 0 = only by `stop`.
var end_at := -1.0

var _motes: MultiMeshInstance3D = null
var _motes_mat: ShaderMaterial = null
var _orb: MeshInstance3D = null
var _orb_mat: ShaderMaterial = null
var _arms: MeshInstance3D = null
var _arms_mesh: ImmediateMesh = null
var _arms_mat: ShaderMaterial = null
var _lights: Array[OmniLight3D] = []


func start(guns: BattleGuns, quad: Mesh) -> void:
	_motes = MultiMeshInstance3D.new()
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = quad
	mm.instance_count = COUNT
	for i in COUNT:
		mm.set_instance_transform(i, Transform3D.IDENTITY)
	_motes.multimesh = mm
	_motes_mat = ShaderMaterial.new()
	_motes_mat.shader = MOTES
	_motes_mat.set_shader_parameter("colour", Vector3(colour.r, colour.g, colour.b))
	_motes_mat.set_shader_parameter("reach", radius * 9.0)
	_motes_mat.set_shader_parameter("mouth", radius)
	_motes_mat.render_priority = 2
	_motes.material_override = _motes_mat
	_motes.top_level = true
	_motes.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_motes.custom_aabb = AABB(Vector3.ONE * radius * -14.0, Vector3.ONE * radius * 28.0)
	guns.add_child(_motes)
	_orb = MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = Vector3.ONE * 3.6
	_orb.mesh = box
	_orb_mat = ShaderMaterial.new()
	_orb_mat.shader = ORB
	_orb_mat.set_shader_parameter("colour", Vector3(colour.r, colour.g, colour.b))
	_orb_mat.render_priority = 1
	_orb.material_override = _orb_mat
	_orb.top_level = true
	_orb.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	guns.add_child(_orb)
	_arms_mesh = ImmediateMesh.new()
	_arms = MeshInstance3D.new()
	_arms.mesh = _arms_mesh
	_arms_mat = ShaderMaterial.new()
	_arms_mat.shader = STREAM
	_arms_mat.render_priority = 2
	_arms.material_override = _arms_mat
	_arms.top_level = true
	_arms.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_arms.custom_aabb = AABB(Vector3.ONE * radius * -8.0, Vector3.ONE * radius * 16.0)
	guns.add_child(_arms)
	_lights.append(guns.make_light(colour, radius * 14.0))
	_lights.append(guns.make_light(colour, radius * 5.0))


## Fades out over `after` seconds from now on.
func stop(after := 0.2) -> void:
	end_at = age + after


func step(guns: BattleGuns, dt: float) -> bool:
	age += dt
	if node == null or not is_instance_valid(node) or (end_at >= 0.0 and age >= end_at):
		drop()
		return false
	var p := clampf(age / maxf(seconds, 0.01), 0.0, 1.0)
	var fade := 1.0 if end_at < 0.0 else clampf((end_at - age) / 0.6, 0.0, 1.0)
	var at := node.to_global(local)
	var rot := node.global_basis.orthonormalized()
	var out := (rot * axis).normalized()
	_motes.global_transform = Transform3D(rot, at)
	_motes_mat.set_shader_parameter("axis", axis.normalized())
	_motes_mat.set_shader_parameter("progress", p)
	_motes_mat.set_shader_parameter("fx_time", guns.clock)
	_motes_mat.set_shader_parameter("strength", fade * (1.0 if end_at < 0.0 else 0.4))
	# the last moments the ball trembles and shrinks a little before it lets go
	var shake := 1.0 + 0.05 * sin(age * 47.0) * smoothstep(0.7, 1.0, p)
	var r := radius * (0.16 + 0.84 * pow(p, 1.4)) * shake * (0.4 + 0.6 * fade)
	_orb.global_transform = Transform3D(Basis.IDENTITY.scaled(Vector3.ONE * r), at)
	_orb_mat.set_shader_parameter("progress", p)
	_orb_mat.set_shader_parameter("strength", smoothstep(0.0, 0.08, p) * fade)
	_orb_mat.set_shader_parameter("fx_time", guns.clock)
	guns.glow(at, colour, (0.02 + 0.06 * p * p) * fade, r * 3.6, 4, 1.0, 8, age * 0.25)
	_streams(guns, at, rot, r, p, fade)
	_arcs(guns, at, out, r, p, fade)
	_lights[0].global_position = at + out * radius * 0.8
	_lights[0].light_energy = BattleGuns.light_energy((0.4 + 3.6 * p * p) * fade * shake, _lights[0].omni_range)
	_lights[1].global_position = at
	_lights[1].light_energy = BattleGuns.light_energy((0.5 + 2.0 * p) * fade, _lights[1].omni_range)
	return true


func drop() -> void:
	if _motes != null and is_instance_valid(_motes):
		_motes.queue_free()
	_motes = null
	if _orb != null and is_instance_valid(_orb):
		_orb.queue_free()
	_orb = null
	if _arms != null and is_instance_valid(_arms):
		_arms.queue_free()
	_arms = null
	for l in _lights:
		if is_instance_valid(l):
			l.queue_free()
	_lights.clear()


## The light being drawn in: five soft arms on the path the motes ride (see the mote shader), with swells running
## down them into the ball.
func _streams(guns: BattleGuns, at: Vector3, rot: Basis, r: float, p: float, fade: float) -> void:
	var ax := axis.normalized()
	var e1 := ax.cross(Vector3.UP if absf(ax.y) < 0.95 else Vector3.RIGHT).normalized()
	var e2 := ax.cross(e1)
	const PIECES := 64
	_arms_mesh.clear_surfaces()
	for k in 5:
		var arm := float(k) * TAU / 5.0 + guns.clock * 0.6
		var dir := (ax * 0.55 + e1 * cos(arm) + e2 * sin(arm)).normalized()
		var points := PackedVector3Array()
		for i in PIECES + 1:
			var f := float(i) / float(PIECES)
			var d := radius * 0.85 + radius * 5.5 * (1.0 - pow(f, 1.6))
			# f runs from the far end (0) into the ball (1)
			points.append(rot * dir.rotated(ax, f * f * 3.5) * maxf(d, r * 0.8))
		_arms_mesh.surface_begin(Mesh.PRIMITIVE_TRIANGLE_STRIP)
		for i in PIECES + 1:
			var f := float(i) / float(PIECES)
			var tangent := points[mini(i + 1, PIECES)] - points[maxi(i - 1, 0)]
			var w := radius * (0.09 + 0.36 * (1.0 - f) * (1.0 - f) + 0.14 * f) * (0.4 + 0.6 * p)
			var swell := 0.5 + 0.5 * sin(f * 17.0 - age * 11.0 + float(k) * 2.1)
			var bright := smoothstep(0.0, 0.5, f) * (1.0 - smoothstep(0.85, 1.0, f) * 0.6) * (0.07 + 0.36 * swell * swell * swell)
			var c := colour.lerp(Color(1.0, 0.6, 0.2), f * f)
			c.a = clampf(bright * p * fade, 0.0, 1.0)
			for side: float in [-1.0, 1.0]:
				_arms_mesh.surface_set_color(c)
				_arms_mesh.surface_set_normal(tangent.normalized())
				_arms_mesh.surface_set_uv(Vector2(side, w))
				_arms_mesh.surface_set_uv2(Vector2(1.0 - f, float(k)))
				_arms_mesh.surface_add_vertex(points[i])
		_arms_mesh.surface_end()
	_arms.global_position = at
	_arms_mat.set_shader_parameter("fx_time", guns.clock)


## Lightning from the ball to points around it (the teeth), new 24 times a second.
func _arcs(guns: BattleGuns, at: Vector3, out: Vector3, r: float, p: float, fade: float) -> void:
	var jit := RandomNumberGenerator.new()
	var frame := int(age * 24.0)
	var n := int(p * p * 9.0)
	for i in n:
		jit.seed = hash(Vector2i(frame, i))
		if jit.randf() < 0.35:
			continue
		var d := Vector3(jit.randf_range(-1.0, 1.0), jit.randf_range(-1.0, 1.0), jit.randf_range(-1.0, 1.0)).normalized()
		d = (d - out * d.dot(out) * 0.7).normalized()
		var end := at + d * radius * jit.randf_range(1.2, 2.4)
		var prev := at + d * r * 0.7
		for k in range(1, 9):
			var f := float(k) / 8.0
			var q := (at + d * r * 0.7).lerp(end, f)
			q += Vector3(jit.randf_range(-1.0, 1.0), jit.randf_range(-1.0, 1.0), jit.randf_range(-1.0, 1.0)) * radius * 0.2 * sin(f * PI)
			var w := radius * 0.032 * (1.0 - f * 0.7)
			guns.live_ribbon(prev, q, w, w, colour.lerp(Color(1.0, 0.55, 0.15), 0.3), 1.2 * fade * p, 0.55)
			prev = q
