extends Node3D
## Small construction drones: they idle near the work, fly to the newest blocks, weld with a
## short beam and drift back. Plain meshes built here; the flight is a critically damped spring.

const Feel := preload("res://src/look/feel_params.gd")
const GLOW := preload("res://src/fx/build/glow.gdshader")

class Welder:
	extends RefCounted
	var node: Node3D
	var beam: MeshInstance3D
	var tip: MeshInstance3D
	var vel := Vector3.ZERO
	var goal := Vector3.ZERO
	var look := Vector3.ZERO
	var weld_at := Vector3.ZERO
	var weld_axis := Vector3.RIGHT
	var start := -100.0   # welding from
	var reach := 0.0      # the torch only lights this close to the goal, so no beam crosses the scene
	var until := -100.0   # welding until
	var phase := 0.0

var _drones: Array[Welder] = []
var _light: OmniLight3D
var _anchor := Vector3.ZERO
var _up := Vector3.UP
var _placed := false
## Weld points that want a spark this frame: [position, outward].
var spark_requests: Array[PackedVector3Array] = []
var _spark_t := 0.0


func _ready() -> void:
	top_level = true
	var metal := _mat(Color(0.55, 0.57, 0.62), 0.8, 0.35, Color(0.05, 0.06, 0.08))
	var paint := _mat(Color(0.95, 0.62, 0.08), 0.3, 0.45, Color(0.16, 0.09, 0.0))
	var dark := _mat(Color(0.10, 0.11, 0.13), 0.6, 0.5, Color.BLACK)
	var cyan := _mat(Color.BLACK, 0.0, 1.0, Color(0.25, 0.85, 1.0) * 2.2)
	var red := _mat(Color.BLACK, 0.0, 1.0, Color(1.0, 0.35, 0.08) * 2.5)
	for i in Feel.DRONES:
		var d := Welder.new()
		d.phase = TAU * float(i) / float(Feel.DRONES)
		d.node = Node3D.new()
		add_child(d.node)
		var body := Node3D.new()
		body.scale = Vector3.ONE * Feel.DRONE_SCALE
		d.node.add_child(body)
		# The nose looks along -Z.
		_box(body, Vector3(0.22, 0.12, 0.30), Vector3.ZERO, metal)
		_box(body, Vector3(0.17, 0.05, 0.22), Vector3(0.0, 0.08, 0.02), paint)
		_box(body, Vector3(0.10, 0.07, 0.05), Vector3(0.0, -0.01, -0.165), dark)
		_box(body, Vector3(0.055, 0.035, 0.012), Vector3(0.0, -0.005, -0.196), cyan)
		for sx: float in [-1.0, 1.0]:
			_box(body, Vector3(0.11, 0.025, 0.05), Vector3(sx * 0.15, 0.0, 0.05), dark)
			_box(body, Vector3(0.075, 0.085, 0.22), Vector3(sx * 0.215, 0.0, 0.05), paint)
			_box(body, Vector3(0.05, 0.055, 0.015), Vector3(sx * 0.215, 0.0, 0.167), cyan)
			# welding arms
			_box(body, Vector3(0.022, 0.022, 0.17), Vector3(sx * 0.07, -0.075, -0.17), metal)
			_box(body, Vector3(0.028, 0.028, 0.03), Vector3(sx * 0.07, -0.075, -0.27), dark)
		_box(body, Vector3(0.012, 0.11, 0.012), Vector3(0.06, 0.15, 0.08), dark)
		_box(body, Vector3(0.03, 0.03, 0.03), Vector3(0.06, 0.21, 0.08), red)
		d.beam = _glow_box(Feel.BEAM_COLOUR, 1.8)
		add_child(d.beam)
		d.tip = _glow_box(Color(1.0, 0.85, 0.6), 4.0)
		add_child(d.tip)
		_drones.append(d)
	_light = OmniLight3D.new()
	_light.light_color = Color(1.0, 0.66, 0.3)
	_light.omni_range = 4.5
	_light.light_energy = 0.0
	_light.shadow_enabled = false
	add_child(_light)


static func _mat(albedo: Color, metallic: float, rough: float, emit: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = albedo
	m.metallic = metallic
	m.roughness = rough
	m.emission_enabled = emit != Color.BLACK
	m.emission = emit
	return m


static func _box(parent: Node3D, size: Vector3, at: Vector3, mat: Material) -> void:
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = size
	mi.mesh = bm
	mi.material_override = mat
	mi.position = at
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi)


static func _glow_box(col: Color, energy: float) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3.ONE
	mi.mesh = bm
	var m := ShaderMaterial.new()
	m.shader = GLOW
	m.set_shader_parameter("tint", col)
	m.set_shader_parameter("energy", energy)
	mi.material_override = m
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.visible = false
	return mi


## Where the drones wait: beside `at` (world), `up` = the normal of the face the builder looks at.
func set_anchor(at: Vector3, up: Vector3, snap := false) -> void:
	_anchor = at
	_up = up
	if snap or not _placed:
		_placed = true
		for d in _drones:
			d.node.global_position = _idle_pos(d, 0.0)
			d.vel = Vector3.ZERO
			d.look = at


## Sends a drone to each of up to DRONES of the given cells (world centres), after its block has formed.
func weld(cells: Array[Vector3], delays: PackedFloat32Array, now: float, cell: float, cam: Camera3D) -> void:
	var n := cells.size()
	if n == 0:
		return
	var right := cam.global_basis.x
	var view := cam.global_basis.z
	for i in _drones.size():
		var d := _drones[i]
		# Left, right and above, always on the camera's side of the block so they are seen.
		var side: Vector3 = [-right, right, _up][i % 3]
		# Each takes the outermost new block on its side.
		var k := 0
		var best := -INF
		for j in n:
			var v := cells[j].dot(side + view * 0.6 + _up * 0.6)
			if v > best:
				best = v
				k = j
		var c := cells[k]
		var out: Vector3 = (side * (1.0 if i < 2 else 0.35) + _up * (0.55 if i < 2 else 0.9) + view * 0.45).normalized()
		d.goal = c + out * cell * (1.9 + 0.15 * float(i))
		var face := (side * 0.8 + view * 0.35 + _up * 0.45).normalized()
		var m := maxf(absf(face.x), maxf(absf(face.y), absf(face.z)))
		d.weld_at = c + face * (cell * 0.53 / m)
		d.weld_axis = face.cross(_up).normalized()
		if d.weld_axis.length_squared() < 0.5:
			d.weld_axis = right
		d.look = c
		d.start = now + delays[k] + 0.07 + 0.05 * float(i)
		d.until = d.start + Feel.DRONE_WELD_TIME
		d.reach = cell * 1.5
		_anchor = c


func _idle_pos(d: Welder, now: float) -> Vector3:
	var a := d.phase + now * 0.35
	var side := _up.cross(Vector3.RIGHT if absf(_up.x) < 0.8 else Vector3.FORWARD).normalized()
	var other := _up.cross(side)
	return _anchor + (side * cos(a) + other * sin(a)) * 4.5 + _up * (2.6 + 0.25 * sin(now * 1.7 + d.phase * 3.0))


func update(now: float, delta: float) -> void:
	spark_requests.clear()
	_spark_t += delta
	var burst := _spark_t > 0.05
	if burst:
		_spark_t = 0.0
	var light_at := Vector3.ZERO
	var lit := 0
	for d in _drones:
		var busy := now < d.until
		var goal := d.goal if busy else _idle_pos(d, now)
		var w := Feel.DRONE_SPRING * (1.0 if busy else 0.4)
		var x := d.node.global_position - goal
		var tmp := (d.vel + x * w) * delta
		var e := exp(-w * delta)
		d.vel = (d.vel - tmp * w) * e
		var pos := goal + (x + tmp) * e
		d.node.global_position = pos
		var to := (d.look if busy else _anchor) - pos
		if to.length_squared() > 0.01 and absf(to.normalized().dot(_up)) < 0.98:
			var want := Basis.looking_at(to.normalized(), _up)
			d.node.global_basis = d.node.global_basis.slerp(want, minf(delta * 12.0, 1.0)).orthonormalized()
		var welding := now >= d.start and busy and x.length() < d.reach
		d.beam.visible = welding
		d.tip.visible = welding
		if welding:
			var f := (now - d.start) / maxf(d.until - d.start, 0.01)
			# The torch runs along the seam and jitters.
			var at := d.weld_at + d.weld_axis * (sin(f * 9.0 + d.phase) * 0.30)
			var from := d.node.global_position + d.node.global_basis * (Vector3(0.0, -0.075, -0.28) * Feel.DRONE_SCALE)
			var flick := 0.6 + 0.4 * absf(sin(now * 61.0 + d.phase * 7.0))
			Fx.place_beam(d.beam, from, at, 0.016 * flick)
			d.tip.global_transform = Transform3D(Basis(Vector3(1, 1, 0).normalized(), 0.8).scaled(Vector3.ONE * 0.05 * flick), at)
			light_at += at + (at - d.look).normalized() * 0.3
			lit += 1
			if burst:
				spark_requests.append(PackedVector3Array([at, (at - d.look).normalized()]))
	if lit > 0:
		_light.global_position = light_at / float(lit)
		_light.light_energy = 1.3 * (0.6 + 0.4 * absf(sin(now * 47.0)))
	else:
		_light.light_energy = 0.0


## Puts the torches out; the drones drift back.
func stop() -> void:
	for d in _drones:
		d.until = -100.0
		d.beam.visible = false
		d.tip.visible = false
	_light.light_energy = 0.0


func hide_all() -> void:
	visible = false
	_placed = false
	stop()
