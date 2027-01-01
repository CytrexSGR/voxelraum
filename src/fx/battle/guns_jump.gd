extends "res://src/fx/battle/guns_effect.gd"
## A ship coming out of a jump: a rift tears open behind its place, the hull shoots out drawn long, snaps to its length
## with a short flash and a line of light running down it, glides the last stretch of its way slowing down, and cools from light into metal; a wake of thin
## lines hangs between the rift and the stern and fades. The stage may keep flying the node; stretch and glide are laid on
## top of whatever transform it writes. Big ships take the same share of a longer time, stretch less and glide further in
## proportion: they are heavy. Shares of `seconds`: rift 0..EMERGE, the ship 0.3..SNAP, then the rest.

const RIFT := preload("res://src/fx/battle/guns_rift.gdshader")
const HOT := preload("res://src/fx/battle/guns_hot.gdshader")
const EMERGE := 0.3
const SNAP := 0.48
const STRETCH := 7.0
const WAKE_LINES := 5

var node: Node3D = null
var length_m := 100.0
var colour := Color(0.4, 0.65, 1.0)
var seconds := 1.6
var age := 0.0

var _base := Transform3D.IDENTITY
var _written := Transform3D.IDENTITY
var _box := AABB()
var _rift: MeshInstance3D = null
var _rift_mat: ShaderMaterial = null
var _wake := PackedVector3Array()   # start of each wake line across the hull, shares of its box
var _hot: ShaderMaterial = null
var _dressed: Array[GeometryInstance3D] = []
var _before: Array[Material] = []
var _light: OmniLight3D = null
var _snapped := false
var _streaks_left := 0.0


func start(guns: BattleGuns) -> void:
	_base = node.global_transform
	_written = _base
	_box = BattleGuns.bounds_of(node)
	if _box.size == Vector3.ZERO:
		_box = AABB(Vector3(-0.12, -0.08, -0.5) * length_m, Vector3(0.24, 0.16, 1.0) * length_m)
	node.visible = false
	var quad := QuadMesh.new()
	quad.size = Vector2(2.0, 2.0)
	_rift = MeshInstance3D.new()
	_rift.mesh = quad
	_rift_mat = ShaderMaterial.new()
	_rift_mat.shader = RIFT
	_rift_mat.set_shader_parameter("colour", Vector3(colour.r, colour.g, colour.b))
	_rift_mat.set_shader_parameter("seed", guns.rng.randf() * 30.0)
	_rift_mat.set_shader_parameter("size", Vector2(length_m * 0.36, length_m * 0.62))
	_rift_mat.render_priority = 1
	_rift.material_override = _rift_mat
	_rift.top_level = true
	_rift.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_rift.custom_aabb = AABB(Vector3.ONE * -length_m, Vector3.ONE * length_m * 2.0)
	guns.add_child(_rift)
	for i in WAKE_LINES:
		_wake.append(Vector3(guns.rng.randf_range(-0.42, 0.42), guns.rng.randf_range(-0.42, 0.42), guns.rng.randf()))
	_hot = ShaderMaterial.new()
	_hot.shader = HOT
	_hot.set_shader_parameter("colour", Vector3(colour.r, colour.g, colour.b))
	_hot.render_priority = 1
	_light = guns.make_light(colour, length_m * 3.5)


func step(guns: BattleGuns, dt: float) -> bool:
	if node == null or not is_instance_valid(node):
		drop()
		return false
	age += dt
	var u := age / seconds
	var cur := node.global_transform
	if not cur.is_equal_approx(_written):
		_base = cur
	var basis := _base.basis
	var scale_z := basis.z.length()
	var fwd := -basis.z / maxf(scale_z, 0.0001)
	var up := basis.y.normalized()
	var mid := _base * _box.get_center()
	var half := _box.size.z * 0.5 * scale_z
	var rift_at := mid - fwd * (half + length_m * 0.75)
	var heavy := smoothstep(25.0, 220.0, length_m)
	var glide := length_m * lerpf(0.12, 0.34, heavy)
	var settle := clampf((u - SNAP) / (1.08 - SNAP), 0.0, 1.0)
	var short_of := fwd * glide * pow(1.0 - settle, 2.4)  # how far the hull still is from its place

	# the rift: a slit that tears open, gapes while the hull comes through and closes
	var open := smoothstep(0.0, 0.26, u) * (1.0 - smoothstep(SNAP + 0.04, 0.92, u))
	var tear := 0.55 + 0.45 * smoothstep(0.1, EMERGE + 0.05, u)
	_rift.global_transform = Transform3D(Basis.IDENTITY, rift_at)
	_rift_mat.set_shader_parameter("up_dir", up)
	_rift_mat.set_shader_parameter("open", open * tear)
	_rift_mat.set_shader_parameter("glow", smoothstep(0.0, 0.05, u) * (0.75 + 0.7 * exp(-pow((u - EMERGE) / 0.04, 2.0))))
	_rift_mat.set_shader_parameter("fx_time", guns.clock)
	_rift.visible = open > 0.001
	if u < EMERGE + 0.05:
		guns.glow(rift_at, colour, 0.05 + 0.24 * pow(u / EMERGE, 3.0), length_m * (0.06 + 0.12 * u / EMERGE), 4, 0.5, 6, u * 3.0)

	# the hull
	var k := clampf((u - EMERGE) / (SNAP - EMERGE), 0.0, 1.0)
	if u >= EMERGE:
		node.visible = true
		var out := 1.0 - pow(1.0 - k, 2.2)
		var stretch := 1.0 + (lerpf(STRETCH, 3.2, heavy) - 1.0) * pow(1.0 - k, 2.0)
		if u > SNAP:
			# it squashes short once and settles
			var after := (u - SNAP) / 0.16
			stretch = 1.0 - lerpf(0.09, 0.03, heavy) * sin(clampf(after, 0.0, 1.0) * PI) * (1.0 - clampf(after, 0.0, 1.0) * 0.4)
		var nose_end := mid + fwd * half - fwd * glide
		var nose := rift_at.lerp(nose_end, out)
		var centre := nose - fwd * half * stretch
		var b2 := Basis(basis.x, basis.y, basis.z * stretch)
		var thin := 1.0 - 0.3 * pow(1.0 - k, 2.0)
		b2.x *= thin
		b2.y *= thin
		var t := Transform3D(b2, centre - b2 * _box.get_center())
		if u > SNAP + 0.18:
			t = _base
		if u >= SNAP:
			t.origin -= short_of
		node.global_transform = t
		_written = node.global_transform

		var heat := 1.0 if u < SNAP else pow(maxf(1.0 - (u - SNAP) / (1.0 - SNAP), 0.0), 3.4)
		if heat > 0.01:
			_dress()
			# once the hull has snapped to its length a line of light runs from bow to stern and leaves metal behind
			var run := clampf((u - SNAP) / lerpf(0.24, 0.34, heavy), 0.0, 1.0)
			_hot.set_shader_parameter("heat", heat)
			_hot.set_shader_parameter("nose", mid + fwd * half - short_of)
			_hot.set_shader_parameter("axis", fwd)
			_hot.set_shader_parameter("hull_length", half * 2.0)
			_hot.set_shader_parameter("sweep", -0.05 + 1.15 * run)
			_hot.set_shader_parameter("sweep_glow", (1.0 - smoothstep(0.75, 1.0, run)) if u >= SNAP else 0.0)
		else:
			_undress()

		# streaks of light along the hull while it is still drawn long
		if u < SNAP:
			_streaks_left += dt * 240.0
			var x := basis.x
			var y := basis.y
			while _streaks_left >= 1.0:
				_streaks_left -= 1.0
				var off := x * guns.rng.randf_range(_box.position.x, _box.end.x) * 1.2 \
						+ y * guns.rng.randf_range(_box.position.y, _box.end.y) * 1.2
				guns.streak(rift_at + off, fwd * length_m * 9.0, guns.rng.randf_range(0.02, 0.07), 0.0,
						length_m * guns.rng.randf_range(0.8, 2.0), 0.3, length_m * guns.rng.randf_range(0.002, 0.007), colour,
						guns.rng.randf_range(0.25, 0.8))

	# the wake: from the rift to the stern, there while the hull comes through and fading behind it
	var since := age - SNAP * seconds
	var wake := clampf((u - EMERGE) / 0.05, 0.0, 1.0) * exp(-maxf(since, 0.0) / lerpf(0.35, 0.7, heavy))
	if u >= EMERGE and wake > 0.02:
		var stern := _box.get_center()
		stern.z = _box.end.z - _box.size.z * 0.06
		var sx := basis.x.normalized() * _box.size.x
		var sy := up * _box.size.y
		var from := node.global_transform * stern if u >= SNAP else mid - fwd * half
		var core := rift_at - from
		if core.dot(fwd) < 0.0:
			guns.live_streak(from, core.normalized(), core.length(), length_m * 0.035, colour, 0.22 * wake)
		for w in _wake:
			var across := sx * w.x + sy * w.y
			var head := from + across
			var back := rift_at + across * 0.35 - head
			if back.dot(fwd) < 0.0:
				guns.live_streak(head, back.normalized(), back.length() * (0.55 + 0.45 * w.z), length_m * 0.0065, colour,
						(0.55 + 0.55 * w.z) * wake)

	# the snap: a short flash and light
	if u >= SNAP and not _snapped:
		_snapped = true
		var at := mid - fwd * glide
		guns.sprite(at, colour, 0.28, length_m * 0.34, 0.3, 1, 0.0, Vector3.ZERO, 0.45, 0.7, 6)
		guns.sprite(at - fwd * half, colour.lerp(Color.WHITE, 0.5), 0.4, length_m * 0.16, 0.18, 0)
		guns.sparks(at + fwd * half * 0.8, fwd, 46, length_m * 1.1, colour, length_m * 0.0022, 0.8, 0.0, 0.5)
		guns.landed.emit(at, "jump")
		guns.cue.emit("jump", at, length_m, 0.0)
	var lit := 1.8 * exp(-pow((u - SNAP) / 0.14, 2.0)) + 0.8 * smoothstep(0.0, EMERGE, u) * (1.0 - smoothstep(SNAP, 0.8, u))
	_light.global_position = mid.lerp(rift_at, 0.5)
	_light.light_energy = BattleGuns.light_energy(lit, _light.omni_range)

	if age >= seconds + 0.35:
		drop()
		return false
	return true


func drop() -> void:
	if node != null and is_instance_valid(node) and node.is_inside_tree():
		if node.global_transform.is_equal_approx(_written):
			node.global_transform = _base
		node.visible = true
	_undress()
	if _rift != null and is_instance_valid(_rift):
		_rift.queue_free()
	_rift = null
	if _light != null and is_instance_valid(_light):
		_light.queue_free()
	_light = null


func _dress() -> void:
	if not _dressed.is_empty():
		return
	var found: Array[Node] = node.find_children("*", "GeometryInstance3D", true, false)
	if node is GeometryInstance3D:
		found.append(node)
	for n in found:
		var g := n as GeometryInstance3D
		if g is MeshInstance3D or g is MultiMeshInstance3D:
			_dressed.append(g)
			_before.append(g.material_overlay)
			g.material_overlay = _hot


func _undress() -> void:
	for i in _dressed.size():
		if is_instance_valid(_dressed[i]):
			_dressed[i].material_overlay = _before[i]
	_dressed.clear()
	_before.clear()
