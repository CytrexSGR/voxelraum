class_name OreStream
extends Node3D
## Mined ore flying into the ship (docs/plan-mining-feedback.md, 1). Only a picture: one MultiMesh of glowing chunks, no
## physics, no shadow. A chunk jumps out of the rock and is pulled along a bent path to the ship's nearest cargo module (else
## the hull's centre); the end of the path moves with the ship, so a chunk always arrives. In the cockpit view the module is
## behind the camera: there the path ends low in front of the cockpit instead, where the player sees it go in.

signal arrived(block_id: int, units: int)

## The ship the chunks fly to; set through `MiningFeedback.set_ship`.
var ship: Ship:
	set(value):
		if value != ship:
			_watch(ship, false)
			ship = value
			_watch(ship, true)
			_forget_bays()
## Distance of the last chunk from its target the moment it arrived (m), for the test.
var last_arrival_miss := 0.0

var _mm: MultiMesh
var _cap := 0
var _n := 0
## Chunk state, the first `_n` entries are live.
var _id := PackedInt32Array()
var _units := PackedInt32Array()
var _age := PackedFloat32Array()
var _wait := PackedFloat32Array()
var _dur := PackedFloat32Array()
var _start := PackedVector3Array()
var _pop := PackedVector3Array()
var _bend := PackedVector3Array()
var _goal := PackedVector3Array()  ## target in ship-local coordinates
var _pos := PackedVector3Array()
var _flash := PackedFloat32Array()  ## seconds of the arrival flash left, < 0 = still flying
var _width := PackedFloat32Array()  ## `chunk_base_size`, kept: `advance` runs per chunk and frame
var _col := PackedColorArray()  ## ore colour times glow
var _left := false  ## the side the last chunk's path bent to
var _rng := RandomNumberGenerator.new()  ## its own stream: a picture must not shift any other draw
var _bays := PackedVector3Array()  ## cargo module centres in ship-local coordinates
var _bays_known := false
var _glow: MultiMesh  ## the flashes, rebuilt every `advance`
var _glows := 0


## The colour of an ore on chunks and in text: the block colour at full brightness.
static func colour(block_id: int) -> Color:
	var c: Color = Blocks.SRGB[block_id] if block_id >= 0 and block_id < Blocks.SRGB.size() else Color.WHITE
	var top := maxf(maxf(c.r, c.g), maxf(c.b, 0.01))
	return Color(c.r / top, c.g / top, c.b / top)


## The colour of a flash at full strength (linear): the ore's own, under clipping so that it does not turn white.
static func flash_colour(block_id: int) -> Color:
	return colour(block_id).srgb_to_linear()


## The chunk: a rough gem (an octahedron whose faces differ in brightness, so it reads as a solid thing unshaded) with a
## streak of `tail` widths behind it, towards -Z. Both take the instance colour.
static func _chunk_mesh(tail: float) -> ArrayMesh:
	var tips: Array[Vector3] = [Vector3(0.5, 0, 0), Vector3(-0.5, 0, 0), Vector3(0, 0.5, 0), Vector3(0, -0.5, 0),
		Vector3(0, 0, 0.5), Vector3(0, 0, -0.5)]
	var shades: Array[float] = [1.0, 0.45, 0.7, 0.3, 0.55, 0.9, 0.35, 0.65]
	var verts := PackedVector3Array()
	var cols := PackedColorArray()
	var face := 0
	for x in 2:
		for y in 2:
			for z in 2:
				var a := tips[x]
				var b := tips[2 + y]
				var c := tips[4 + z]
				if (b - a).cross(c - a).dot(a + b + c) > 0.0:  # Godot's front faces are clockwise
					var swap := b
					b = c
					c = swap
				verts.append_array(PackedVector3Array([a, b, c]))
				var k := shades[face]
				cols.append_array(PackedColorArray([Color(k, k, k), Color(k, k, k), Color(k, k, k)]))
				face += 1
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_COLOR] = cols
	var out := ArrayMesh.new()
	out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	# The streak: a thin cone that adds light and fades to nothing at its end.
	verts = PackedVector3Array()
	cols = PackedColorArray()
	var ring: Array[Vector3] = [Vector3(0.32, 0, -0.1), Vector3(0, 0.32, -0.1), Vector3(-0.32, 0, -0.1), Vector3(0, -0.32, -0.1)]
	for k in 4:
		verts.append_array(PackedVector3Array([ring[k], ring[(k + 1) % 4], Vector3(0, 0, -0.1 - tail)]))
		cols.append_array(PackedColorArray([Color(0.45, 0.45, 0.45), Color(0.45, 0.45, 0.45), Color.BLACK]))
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_COLOR] = cols
	out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var solid := StandardMaterial3D.new()
	solid.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	solid.vertex_color_use_as_albedo = true
	solid.disable_receive_shadows = true
	# Sorted after the additive beams (same depth test), so a chunk in a beam keeps its colour instead of washing out.
	solid.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	solid.render_priority = 2
	var streak := solid.duplicate() as StandardMaterial3D
	streak.render_priority = 1
	streak.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	streak.cull_mode = BaseMaterial3D.CULL_DISABLED
	out.surface_set_material(0, solid)
	out.surface_set_material(1, streak)
	return out


## The flash: a soft round light facing the camera, added on top of what is there (the hull it goes into included).
static func _glow_mesh() -> QuadMesh:
	var fade := Gradient.new()
	fade.offsets = PackedFloat32Array([0.0, 0.35, 1.0])
	fade.colors = PackedColorArray([Color.WHITE, Color(1, 1, 1, 0.55), Color(1, 1, 1, 0)])
	var tex := GradientTexture2D.new()
	tex.gradient = fade
	tex.width = 64
	tex.height = 64
	tex.fill = GradientTexture2D.FILL_RADIAL
	tex.fill_from = Vector2(0.5, 0.5)
	tex.fill_to = Vector2(1.0, 0.5)
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	mat.billboard_keep_scale = true
	mat.albedo_texture = tex
	mat.vertex_color_use_as_albedo = true
	mat.no_depth_test = true
	mat.disable_receive_shadows = true
	mat.render_priority = 3
	var out := QuadMesh.new()
	out.material = mat
	return out


func _init() -> void:
	physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	process_priority = 1  # after the camera has moved: the cockpit path ends in front of it


func _ready() -> void:
	_cap = maxi(Tuning.g().ore_chunk_max, 1)
	_id.resize(_cap)
	_units.resize(_cap)
	_age.resize(_cap)
	_wait.resize(_cap)
	_dur.resize(_cap)
	_start.resize(_cap)
	_pop.resize(_cap)
	_bend.resize(_cap)
	_goal.resize(_cap)
	_pos.resize(_cap)
	_flash.resize(_cap)
	_width.resize(_cap)
	_col.resize(_cap)
	_mm = _multimesh(_chunk_mesh(Tuning.g().ore_tail))
	_glow = _multimesh(_glow_mesh())


func _multimesh(mesh: Mesh) -> MultiMesh:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.mesh = mesh
	mm.instance_count = _cap
	mm.visible_instance_count = 0
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mmi.top_level = true
	# Chunks move every frame: one fixed box around any system instead of recomputing bounds.
	mmi.custom_aabb = AABB(Vector3.ONE * -100000.0, Vector3.ONE * 200000.0)
	add_child(mmi)
	return mm


func count() -> int:
	return _n


func units_in_flight() -> int:
	var total := 0
	for i in _n:
		if _flash[i] < 0.0:
			total += _units[i]
	return total


func chunk_units(i: int) -> int:
	return _units[i]


## Width of chunk `i` in the world before the camera limits (m): grows with the units riding on it.
func chunk_base_size(i: int) -> float:
	return Tuning.g().ore_chunk_size * pow(float(_units[i]), 0.3)


func chunk_position(i: int) -> Vector3:
	return _pos[i]


## True once chunk `i` has gone in and only its flash is left.
func chunk_flashing(i: int) -> bool:
	return _flash[i] >= 0.0


## Where chunk `i` is heading now.
func chunk_target(i: int) -> Vector3:
	var cam := _camera()
	return _cockpit_goal(cam) if _in_cockpit(cam) else _ship_xf() * _goal[i]


func _in_cockpit(cam: Camera3D) -> bool:
	var sc := cam as ShipCamera
	return sc != null and not sc.third and sc.ship == ship and sc.orbit_target == null


## The end of every path in the cockpit view: straight below the crosshair, a few metres ahead, above the ship's nose.
func _cockpit_goal(cam: Camera3D) -> Vector3:
	var t := Tuning.g()
	var deep := t.ore_cockpit_depth_m
	var down := deep * tan(deg_to_rad(cam.fov) * 0.5) * t.ore_cockpit_down
	var basis := cam.global_basis
	return _ship_xf() * ship.cockpit_local - basis.z * deep - basis.y * down


func clear() -> void:
	_n = 0
	_glows = 0
	if _mm != null:
		_mm.visible_instance_count = 0
		_glow.visible_instance_count = 0


## One unit of ore `block_id` freed at `pos` on a surface with `normal`.
func spawn(block_id: int, pos: Vector3, normal: Vector3) -> void:
	if not _ship_ok() or _mm == null:
		return
	if _n >= _cap:
		_share(block_id)
		return
	var t := Tuning.g()
	var i := _n
	_n += 1
	var jitter := Vector3(_rng.randf_range(-1.0, 1.0), _rng.randf_range(-1.0, 1.0), _rng.randf_range(-1.0, 1.0))
	var from := pos + normal * 0.3 + jitter * 0.45
	var out := (normal + jitter * 0.8).normalized()
	var goal := _bay_for(pos)
	var xf := _ship_xf()
	var to := xf * goal - from
	# Sideways in the ship's own frame, left and right in turn: across the screen for the camera behind it.
	_left = not _left
	var side := (xf.basis.x * (-1.0 if _left else 1.0) + xf.basis.y * _rng.randf_range(-0.2, 0.7)).slide(to.normalized())
	side = side.normalized() if side.length_squared() > 1e-6 else Vector3.ZERO
	var max_wait := maxf(t.ore_start_spread_s, 0.0)
	var wait := _rng.randf_range(0.0, max_wait)
	_id[i] = block_id
	_units[i] = 1
	_age[i] = 0.0
	_wait[i] = wait
	_dur[i] = minf(_rng.randf_range(t.ore_flight_min_s, maxf(t.ore_flight_max_s, t.ore_flight_min_s)), t.ore_arrive_max_s - wait)
	_start[i] = from
	_pop[i] = out * t.ore_pop_m * _rng.randf_range(0.6, 1.4)
	_bend[i] = side * minf(to.length() * t.ore_curve, t.ore_curve_max_m) * _rng.randf_range(0.55, 1.15)
	_goal[i] = goal
	_pos[i] = from
	_flash[i] = -1.0
	var c := colour(block_id).srgb_to_linear()  # instance colours are taken as linear
	var glow := t.ore_chunk_glow
	_col[i] = Color(c.r * glow, c.g * glow, c.b * glow)
	_width[i] = t.ore_chunk_size
	_mm.set_instance_transform(i, Transform3D(Basis.from_scale(Vector3.ONE * 0.01), from))  # sized on the next `advance`
	_mm.set_instance_color(i, _col[i].lerp(Color.WHITE * glow, 0.3))
	_mm.visible_instance_count = _n


## No slot left: the unit rides on the youngest chunk of its ore, else on the youngest chunk.
func _share(block_id: int) -> void:
	var best := -1
	var best_age := INF
	var any := -1
	var any_age := INF
	for i in _n:
		if _flash[i] >= 0.0:
			continue
		if _age[i] < any_age:
			any = i
			any_age = _age[i]
		if _id[i] == block_id and _age[i] < best_age:
			best = i
			best_age = _age[i]
	var k := best if best >= 0 else any
	if k >= 0:
		_units[k] += 1
		_width[k] = chunk_base_size(k)


func _process(delta: float) -> void:
	advance(delta)


## Moves every chunk by `delta` seconds. One flat loop: it runs per chunk and frame, a call or a lookup more costs.
func advance(delta: float) -> void:
	if _n == 0:
		return
	if not _ship_ok():
		clear()
		return
	var t := Tuning.g()
	var xf := _ship_xf()
	var cam := _camera()
	var eye := cam.global_position if cam != null else Vector3.ZERO
	var min_angle := t.ore_chunk_min_angle if cam != null else 0.0
	var max_angle := t.ore_chunk_max_angle if cam != null else 1e6
	var drift := ship.linear_velocity
	var dt := maxf(delta, 0.001)
	var accel := t.ore_accel
	var latest := t.ore_arrive_max_s
	var stretch := (t.ore_chunk_stretch - 1.0) / 90.0  # full length at 90 m/s past the ship
	var cockpit := _in_cockpit(cam)
	var ahead := _cockpit_goal(cam) if cockpit else Vector3.ZERO
	_glows = 0
	var i := 0
	while i < _n:
		var goal := ahead if cockpit else xf * _goal[i]
		if _flash[i] >= 0.0:
			_flash[i] -= delta
			if _flash[i] < 0.0:
				_remove(i)
				continue
			_pos[i] = goal
			_draw_flash(i, cam)
			i += 1
			continue
		var age := _age[i] + delta
		_age[i] = age
		var u := (age - _wait[i]) / _dur[i]
		if u >= 1.0 or age >= latest:
			_pos[i] = goal
			_flash[i] = t.ore_flash_s
			arrived.emit(_id[i], _units[i])
			_draw_flash(i, cam)
			i += 1
			continue
		u = maxf(u, 0.0)
		var hop := minf(u * 3.0, 1.0)
		var pull := pow(u, accel)
		var p := (_start[i] + _pop[i] * (hop * (2.0 - hop))).lerp(goal, pull) + _bend[i] * sin(PI * u)
		# Flight direction as seen from the ship, which carries the camera: its own speed is not part of the streak.
		var v := (p - _pos[i]) / dt - drift * pull
		_pos[i] = p
		var dist := eye.distance_to(p)
		var w := clampf(_width[i], dist * min_angle, dist * max_angle + 0.02)
		var speed := v.length()
		var b: Basis
		if speed > 1.0:
			b = Basis.looking_at(v, Vector3.UP, true).scaled_local(Vector3(w, w, w * (1.0 + stretch * minf(speed, 90.0))))
		else:  # at rest: the streak points away from the camera, out of sight
			b = Basis.looking_at(eye - p, Vector3.UP, true).scaled_local(Vector3(w, w, w))
		_mm.set_instance_transform(i, Transform3D(b, p))
		# White-hot for the first moment out of the rock.
		_mm.set_instance_color(i, _col[i] if u > 0.17 else _col[i].lerp(Color.WHITE * t.ore_chunk_glow, (1.0 - u * 6.0) * 0.3))
		i += 1
	_mm.visible_instance_count = _n
	_glow.visible_instance_count = _glows


func _remove(i: int) -> void:
	_n -= 1
	if i == _n:
		return
	_id[i] = _id[_n]
	_units[i] = _units[_n]
	_age[i] = _age[_n]
	_wait[i] = _wait[_n]
	_dur[i] = _dur[_n]
	_start[i] = _start[_n]
	_pop[i] = _pop[_n]
	_bend[i] = _bend[_n]
	_goal[i] = _goal[_n]
	_pos[i] = _pos[_n]
	_flash[i] = _flash[_n]
	_width[i] = _width[_n]
	_col[i] = _col[_n]


## The flash where chunk `i` went in: a soft glow in the ore's colour, shrinking. The chunk itself is gone.
func _draw_flash(i: int, cam: Camera3D) -> void:
	var t := Tuning.g()
	var shown := _pos[i]
	var w := _width[i]
	if cam != null:
		var dist := cam.global_position.distance_to(shown)
		w = clampf(w, dist * t.ore_chunk_min_angle, dist * t.ore_chunk_max_angle + 0.02)
	var k := clampf(_flash[i] / maxf(t.ore_flash_s, 0.01), 0.0, 1.0)
	w *= t.ore_flash_scale * (0.4 + 0.6 * k)
	_mm.set_instance_transform(i, Transform3D(Basis.from_scale(Vector3.ONE * 0.0001), shown))
	_glow.set_instance_transform(_glows, Transform3D(Basis.from_scale(Vector3.ONE * w), shown))
	var c := flash_colour(_id[i])
	_glow.set_instance_color(_glows, Color(c.r, c.g, c.b, 0.35 + 0.65 * k))
	_glows += 1


func _ship_ok() -> bool:
	return is_instance_valid(ship) and ship.alive and ship.grid != null and ship.is_inside_tree()


func _ship_xf() -> Transform3D:
	if not is_instance_valid(ship):
		return Transform3D.IDENTITY
	return ship.get_global_transform_interpolated()


## Cargo modules can move without the block count changing (build mode): any edit or damage drops the cached targets.
func _watch(s: Ship, on: bool) -> void:
	if not is_instance_valid(s):
		return
	for sig: Signal in [s.cells_edited, s.voxels_changed]:
		if on and not sig.is_connected(_forget_bays):
			sig.connect(_forget_bays)
		elif not on and sig.is_connected(_forget_bays):
			sig.disconnect(_forget_bays)


func _forget_bays() -> void:
	_bays_known = false


func _camera() -> Camera3D:
	var vp := get_viewport()
	return vp.get_camera_3d() if vp != null else null


## Ship-local target for ore freed at `pos`: the nearest cargo module, else the hull's centre.
func _bay_for(pos: Vector3) -> Vector3:
	if not _bays_known:
		_bays_known = true
		_bays.clear()
		var g := ship.grid
		for a in Modules.anchors(g, Blocks.CARGO):
			var cells := Modules.module_cells(g, g.coords(a))
			if cells.is_empty():
				cells = [g.coords(a)]
			var sum := Vector3.ZERO
			for c in cells:
				sum += Vector3(c) + Vector3(0.5, 0.5, 0.5)
			_bays.append(ship.origin_offset + sum / cells.size() * ship.voxel_size)
	if _bays.is_empty():
		return ship.center_of_mass
	var local := ship.to_local(pos)
	var best := _bays[0]
	for bay in _bays:
		if bay.distance_squared_to(local) < best.distance_squared_to(local):
			best = bay
	return best
