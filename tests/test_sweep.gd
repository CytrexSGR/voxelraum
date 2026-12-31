extends SceneTree
## `BeamCast` casts thick beams against the voxel grids. On bodies whose colliders are built it must find what one Jolt
## shape cast over the whole length finds; where the colliders lag behind the grid, the grid counts.
## Run: godot --headless --fixed-fps 60 --path . --script tests/test_sweep.gd

var _failed := 0
var _world: Node3D


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	_run()


func _run() -> void:
	await process_frame
	_world = Node3D.new()
	root.add_child(_world)
	await _test_against_jolt()
	await _test_shapes_of_a_hit()
	await _test_touching_at_the_start()
	await _test_inside_at_the_start()
	await _test_what_is_seen()
	await _test_grid_is_truth()
	await _test_moving_body()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _body(at: Vector3, sx: int, sy: int, sz: int, vs: float, trimesh: bool, fill: Callable) -> VoxelBody:
	var g := VoxelGrid.new(sx, sy, sz)
	for z in sz:
		for y in sy:
			for x in sx:
				var id: int = fill.call(x, y, z)
				if id != 0:
					g.set_at(x, y, z, id)
	var b := VoxelBody.new()
	b.async_meshing = false
	_world.add_child(b)
	b.position = at
	b.setup(g, vs, trimesh)
	b.freeze = true
	return b


func _solid(_x: int, _y: int, _z: int) -> int:
	return Blocks.HULL


func _clear() -> void:
	for c in _world.get_children():
		c.queue_free()
	for i in 2:
		await physics_frame


func _settle() -> void:
	for i in 3:
		await physics_frame


func _cast(from: Vector3, to: Vector3, radius: float, exclude: Array[RID] = []) -> Dictionary:
	return BeamCast.sweep(_world.get_world_3d(), from, to, radius, exclude)


## Whom the beam hits, null on a miss.
func _hits(from: Vector3, to: Vector3, radius: float, exclude: Array[RID] = []) -> Object:
	return _cast(from, to, radius, exclude).get("collider")


## One Jolt cast over the whole length, then the contact there.
func _jolt(from: Vector3, to: Vector3, radius: float) -> Dictionary:
	var space := _world.get_world_3d().direct_space_state
	var motion := to - from
	var shape := SphereShape3D.new()
	shape.radius = radius
	var p := PhysicsShapeQueryParameters3D.new()
	p.shape = shape
	p.collision_mask = 1
	p.transform = Transform3D(Basis.IDENTITY, from)
	p.motion = motion
	var fr := space.cast_motion(p)
	if fr[0] >= 1.0:
		return {}
	var centre := from + motion * fr[1]
	p.motion = Vector3.ZERO
	p.transform = Transform3D(Basis.IDENTITY, centre + motion.normalized() * 0.03)
	var info := space.get_rest_info(p)
	if info.is_empty():
		return {}
	return {"collider": instance_from_id(info["collider_id"] as int), "at": motion.length() * fr[1], "point": info["point"]}


## Distance along the beam at which the sphere of a BeamCast hit stood.
func _travel(hit: Dictionary, from: Vector3, to: Vector3, radius: float) -> float:
	var centre: Vector3 = (hit["position"] as Vector3) + (hit["normal"] as Vector3) * radius
	return (centre - from).dot((to - from).normalized())


## Random beams at a field of turned bodies, boxes and hollow ones, box colliders and trimesh ones.
func _test_against_jolt() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var bodies: Array[VoxelBody] = []
	for i in 40:
		var vs: float = [1.0, 0.5, 2.0][i % 3]
		var sx := rng.randi_range(3, 14)
		var sy := rng.randi_range(3, 14)
		var sz := rng.randi_range(3, 14)
		var keep := rng.randf_range(0.3, 1.0)
		var fill := func(_x: int, _y: int, _z: int) -> int: return Blocks.HULL if rng.randf() < keep else 0
		var at := Vector3(rng.randf_range(-80, 80), rng.randf_range(-80, 80), rng.randf_range(-80, 80))
		var b := _body(at, sx, sy, sz, vs, i % 4 == 0, fill)
		b.rotation = Vector3(rng.randf_range(0, TAU), rng.randf_range(0, TAU), rng.randf_range(0, TAU))
		bodies.append(b)
	await _settle()
	var radii: Array[float] = [0.3, 1.3, 2.2]
	var shots := 1500
	var hits := 0
	var same := 0
	var grazes := 0
	var inside := 0
	var wrong := 0
	var first := ""
	for i in shots:
		var from := Vector3(rng.randf_range(-120, 120), rng.randf_range(-120, 120), rng.randf_range(-120, 120))
		var aim := bodies[rng.randi_range(0, bodies.size() - 1)].position + Vector3(rng.randf_range(-6, 6), rng.randf_range(-6, 6), rng.randf_range(-6, 6))
		var to := from + (aim - from).normalized() * rng.randf_range(30.0, 450.0)
		var radius := radii[i % radii.size()]
		var a := _jolt(from, to, radius)
		var b := _cast(from, to, radius)
		if not b.is_empty():
			hits += 1
		var ok := a.is_empty() and b.is_empty()
		if not a.is_empty() and not b.is_empty() and a["collider"] == b["collider"]:
			ok = absf((a["at"] as float) - _travel(b, from, to, radius)) < 0.25
		if ok:
			same += 1
			continue
		# Unlike Jolt by design: a centre that starts in a cell of a trimesh body stops the beam, with no triangle touched.
		if _starts_in_trimesh(b, from):
			inside += 1
			continue
		# A beam that only brushes something: a hair thinner and a hair thicker disagree about it.
		var thin := _cast(from, to, maxf(radius - 0.15, 0.05))
		var thick := _cast(from, to, radius + 0.15)
		var steady: bool = thin.is_empty() == thick.is_empty() and (thin.is_empty() or (thin["collider"] == thick["collider"]
				and absf(_travel(thin, from, to, maxf(radius - 0.15, 0.05)) - _travel(thick, from, to, radius + 0.15)) < 1.0))
		if not steady:
			grazes += 1
			continue
		wrong += 1
		if first == "":
			first = "shot %d r %.1f from %s to %s: jolt %s, grid %s" % [i, radius, from, to, a, b]
	_check("beams through 40 voxel bodies find what Jolt finds (%d shots, %d hits, %d same, %d brushes, %d from inside)" % [shots, hits, same, grazes, inside],
			wrong == 0 and grazes < shots / 50 and inside < shots / 100, "%d differ, %d brushes, %d from inside, first %s" % [wrong, grazes, inside, first])
	_check("the beams do hit and miss", hits > 200 and hits < shots - 200, "%d of %d hit" % [hits, shots])
	await _clear()


## A hit at travel 0 on a trimesh body in whose filled cell the beam starts.
func _starts_in_trimesh(hit: Dictionary, from: Vector3) -> bool:
	if hit.is_empty() or not (hit["position"] as Vector3).is_equal_approx(from):
		return false
	var body := hit["collider"] as VoxelBody
	var c := body.world_to_cell(from)
	return body.use_trimesh and body.grid.get_at(c.x, c.y, c.z) != 0


func _test_shapes_of_a_hit() -> void:
	var b := _body(Vector3(100, 0, 0), 10, 10, 10, 1.0, false, _solid)
	await _settle()
	var hit := _cast(Vector3.ZERO, Vector3(200, 0.0, 0.0), 1.3)
	_check("a straight hit names the body", not hit.is_empty() and (hit["collider"] as Object) == b, str(hit))
	if hit.is_empty():
		await _clear()
		return
	_check("the point lies on the face", absf((hit["position"] as Vector3).x - 95.0) < 0.001, str(hit["position"]))
	_check("the normal points back", (hit["normal"] as Vector3).distance_to(Vector3(-1, 0, 0)) < 0.001, str(hit["normal"]))
	_check("the cell is a solid one of the face", b.grid.cells[hit["cell"] as int] != 0 and b.grid.coords(hit["cell"] as int).x == 0,
			str(b.grid.coords(hit["cell"] as int)))
	_check("a beam that stops short misses", _cast(Vector3.ZERO, Vector3(93.6, 0, 0), 1.3).is_empty())
	_check("one that just reaches hits", not _cast(Vector3.ZERO, Vector3(93.8, 0, 0), 1.3).is_empty())
	# The thickness: 1.3 m beside the hull still touches, further out it does not.
	_check("a thick beam grazes the edge", not _cast(Vector3(0, 6.2, 0), Vector3(200, 6.2, 0), 1.3).is_empty())
	_check("and passes a little further out", _cast(Vector3(0, 6.35, 0), Vector3(200, 6.35, 0), 1.3).is_empty())
	_check("a zero beam hits nothing", _cast(Vector3.ZERO, Vector3.ZERO, 1.3).is_empty())
	await _clear()


## A body the sphere touches where it starts is ignored, all of it, as Jolt's cast_motion does.
func _test_touching_at_the_start() -> void:
	var touching := _body(Vector3.ZERO, 204, 4, 4, 1.0, false,
			func(x: int, _y: int, _z: int) -> int: return Blocks.HULL if x < 4 or x >= 200 else 0)
	touching.position = Vector3(touching.grid.sx * 0.5 - 2.0, 0, 0)
	var behind := _body(Vector3(300, 0, 0), 10, 10, 10, 1.0, false, _solid)
	await _settle()
	var from := Vector3(2.5, 0, 0)
	var to := Vector3(600, 0, 0)
	var hit := _cast(from, to, 1.0)
	_check("a body touched at the start is passed over further along", not hit.is_empty() and (hit["collider"] as Object) == behind, str(hit))
	var none: Array[RID] = [behind.get_rid()]
	_check("with nothing else on the beam it misses", _cast(from, to, 1.0, none).is_empty())
	_check("the caller's exclude list is left alone", none.size() == 1, str(none.size()))
	await _clear()


## A trimesh body (station, gate, rock) has no inside for a box to pass over: a beam that starts with its centre in one
## of its cells is stopped there. A sphere that only reaches into it, and a ship's boxes, are passed over as before.
func _test_inside_at_the_start() -> void:
	var rock := _body(Vector3.ZERO, 10, 10, 10, 1.0, true, _solid)
	var behind := _body(Vector3(50, 0, 0), 10, 10, 10, 1.0, false, _solid)
	await _settle()
	var to := Vector3(100, 0, 0)
	var from := Vector3(0.3, 0.2, 0.1)
	var hit := _cast(from, to, 0.5)
	_check("centre inside a rock: it is hit", (hit.get("collider") as Object) == rock, str(hit))
	_check("centre inside a rock: at travel 0", not hit.is_empty() and (hit["position"] as Vector3).is_equal_approx(from)
			and (hit["normal"] as Vector3).is_equal_approx((from - to).normalized()), str(hit))
	_check("a sphere that only reaches into the rock passes it", _hits(Vector3(5.3, 0.2, 0.1), to, 0.5) == behind,
			str(_cast(Vector3(5.3, 0.2, 0.1), to, 0.5)))
	_check("centre inside a ship's boxes: passed over", _hits(Vector3(50.3, 0.2, 0.1), to, 0.5) == null)
	await _clear()


func _test_what_is_seen() -> void:
	var near := _body(Vector3(50, 0, 0), 6, 6, 6, 1.0, false, _solid)
	var far := _body(Vector3(100, 0, 0), 6, 6, 6, 1.0, true, _solid)
	await _settle()
	var to := Vector3(200, 0, 0)
	_check("the nearest body is hit", _hits(Vector3.ZERO, to, 0.5) == near)
	_check("an excluded one is passed", _hits(Vector3.ZERO, to, 0.5, [near.get_rid()] as Array[RID]) == far)
	near.collision_layer = 0
	await physics_frame
	await physics_frame
	_check("a body off layer 1 is not there", _hits(Vector3.ZERO, to, 0.5) == far)
	near.collision_layer = 1
	await physics_frame
	await physics_frame
	_check("and is there again on it", _hits(Vector3.ZERO, to, 0.5) == near)
	_world.remove_child(near)
	_check("a body taken out of the tree is not there", _hits(Vector3.ZERO, to, 0.5) == far)
	_world.add_child(near)
	_check("and back again", _hits(Vector3.ZERO, to, 0.5) == near)
	near.position = Vector3(50, 40, 0)
	await physics_frame
	await physics_frame
	_check("a moved body is found where it is", _hits(Vector3.ZERO, to, 0.5) == far)
	var many := BeamCast.sweep_many(_world.get_world_3d(), PackedVector3Array([Vector3.ZERO, Vector3(0, 40, 0), Vector3(0, -40, 0)]),
			PackedVector3Array([to, Vector3(200, 40, 0), Vector3(200, -40, 0)]), PackedFloat32Array([0.5, 0.5, 0.5]),
			[[far.get_rid()] as Array[RID], [] as Array[RID], [] as Array[RID]])
	_check("several beams in one call, each with its own exclusions", many.size() == 3 and many[0].is_empty()
			and (many[1].get("collider") as Object) == near and many[2].is_empty(), str(many))
	await _clear()


## The colliders of a damaged body lag the grid by a few steps: the beam follows the grid at once.
func _test_grid_is_truth() -> void:
	var wall := _body(Vector3(50, 0, 0), 3, 9, 9, 1.0, false, _solid)
	await _settle()
	var from := Vector3(0, 0, 0)
	var to := Vector3(200, 0, 0)
	var first := _cast(from, to, 0.3)
	_check("the wall is hit", not first.is_empty() and (first["collider"] as Object) == wall, str(first))
	var holes := PackedInt32Array()
	for x in 3:
		for y in range(3, 6):
			for z in range(3, 6):
				holes.append(wall.grid.index(x, y, z))
	wall.drop_cells(holes)
	_check("a hole shot in this step is open in this step", _cast(from, to, 0.3).is_empty(), str(_cast(from, to, 0.3)))
	wall.grid.set_at(1, 4, 4, Blocks.HULL)
	_check("a cell set in this step counts", not _cast(from, to, 0.3).is_empty())
	await _clear()
	# A piece that breaks off: the parent's cells are replaced by the split.
	var bar := _body(Vector3(50, 0, 0), 3, 21, 3, 1.0, false, _solid)
	bar.anchor = bar.grid.index(1, 0, 1)
	await _settle()
	var top := Vector3(0, 8, 0)
	_check("the bar is hit high up", _hits(top, top + to, 0.3) == bar)
	var cut := PackedInt32Array()
	for x in 3:
		for z in 3:
			cut.append(bar.grid.index(x, 10, z))
	bar.drop_cells(cut)
	bar.drop_detached = true
	await physics_frame
	await physics_frame
	_check("what broke off is gone", _cast(top, top + to, 0.3).is_empty(), str(_cast(top, top + to, 0.3)))
	await _clear()


## A cast between two physics steps (a readout in `_process`) must not leave the next step with where the bodies were.
func _test_moving_body() -> void:
	var b := _body(Vector3(100, 0, 0), 4, 4, 4, 1.0, false, _solid)
	b.freeze = false
	b.linear_velocity = Vector3(60, 0, 0)
	await _settle()
	var worst := 0.0
	for i in 10:
		await process_frame
		_cast(Vector3.ZERO, Vector3(400, 0, 0), 0.5)
		await physics_frame
		var hit := _cast(Vector3.ZERO, Vector3(400, 0, 0), 0.5)
		var face := b.global_position.x - 2.0
		worst = maxf(worst, absf((hit.get("position", Vector3.ZERO) as Vector3).x - face))
	_check("a moving body is found where this step has it", worst < 0.01, "%.3f m off" % worst)
	await _clear()
