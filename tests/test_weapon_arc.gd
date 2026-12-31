extends SceneTree
## Aim limits of the weapons (docs/plan-models.md, aim limits): no barrel tips into its own base, and nothing aims, picks a
## target or counts as ready to fire outside the arc of its mount.
## Run: godot --audio-driver Dummy --headless --fixed-fps 60 --path . --script tests/test_weapon_arc.gd

var _failed := 0
var _holder: Node3D


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	await process_frame
	await _run()


func _run() -> void:
	VoxelBody.async_meshing = false
	InputSetup.install()
	_test_barrel_clears_base()
	_check("M turrets reach 30 degrees down: a raider under the station stays in reach of more than one of them",
		(MountSystem.LIMITS["turret"] as Array)[0] as float <= -30.0, str(MountSystem.LIMITS["turret"]))
	_test_mount_arc()
	await _test_turret_picks_inside_arc()
	_test_pd_pick_skips()
	await _test_hand_laser_on_every_face()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


## The limit of every weapon, against the envelope its model has to keep: with the barrel at the limit, its underside stays
## above the part of the yaw piece it passes over.
func _test_barrel_clears_base() -> void:
	var sizes := {"S": Modules.WEAPONS_S, "M": Modules.WEAPONS_M, "L": Modules.WEAPONS_L}
	for size: String in sizes:
		var env: Array = MountSystem.BARREL_ENVELOPE[size]
		var deck: float = env[0]
		var half: float = env[1]
		var reach: float = env[2]
		for id: int in sizes[size] as Array[int]:
			var key := Modules.mount_key(id)
			var down := -deg_to_rad((MountSystem.LIMITS[key] as Array)[0] as float)
			var pivot_h := Modules.mount_pivots(id)[1].y * 0.5
			var length := -Modules.muzzle(id, 0).z * 0.5
			var t := minf(length, reach / cos(down))
			var under := pivot_h - t * sin(down) - half / cos(down)
			_check("%s: the barrel clears its own base at %.0f degrees down" % [key, rad_to_deg(down)], under >= deck - 0.005,
				"underside %.3f m over the pivot, the base reaches %.3f m" % [under, deck])
			# beyond the base radius only the module's own top is under the barrel: its tip stays over that too
			var tip := pivot_h - length * sin(down) - half * cos(down)
			_check("%s: and its tip stays over the module's top" % key, tip >= -0.005, "%.3f m" % tip)


## A body of one hull plate with a module on top, in the holder at `at`.
func _platform(id: int, at := Vector3.ZERO) -> VoxelBody:
	var g := VoxelGrid.new(9, 9, 9)
	for z in 9:
		for x in 9:
			g.set_at(x, 0, z, Blocks.HULL)
	g.set_at(4, 0, 4, Blocks.CORE)
	Modules.stamp(g, Vector3i(4, 1, 4), id, 0)
	var b := VoxelBody.new()
	_holder.add_child(b)
	b.freeze = true
	b.setup(g, 0.5, true)
	b.anchor = g.first_of(Blocks.CORE)
	b.global_position = at
	b.reset_physics_interpolation()
	return b


## The point `dist` metres from the mount's barrel pivot at `pitch_deg`, ahead of it (body axes, module unturned).
func _at_pitch(ms: MountSystem, b: VoxelBody, i: int, pitch_deg: float, dist := 100.0) -> Vector3:
	var centre := b.origin_offset + (Vector3(b.grid.coords(i)) + Vector3(0.5, 0.5, 0.5)) * b.voxel_size
	var pivots := Modules.mount_pivots(b.grid.cells[i])
	var pivot := centre + (pivots[0] + pivots[1]) * b.voxel_size
	var a := deg_to_rad(pitch_deg)
	return b.to_global(pivot + Vector3(0.0, sin(a), -cos(a)) * dist)


func _test_mount_arc() -> void:
	_holder = Node3D.new()
	root.add_child(_holder)
	for id: int in [Blocks.TURRET, Blocks.CANNON_S, Blocks.RAIL_L]:
		var b := _platform(id)
		var ms := MountSystem.attach(b)
		var i := b.grid.index(4, 1, 4)
		var key := Modules.mount_key(id)
		var lim: float = (MountSystem.LIMITS[key] as Array)[0]
		var low := _at_pitch(ms, b, i, lim - 3.0)
		var fine := _at_pitch(ms, b, i, lim + 3.0)
		_check("%s: just under the limit is outside the arc, just over it inside" % key, not ms.in_arc(i, low) and ms.in_arc(i, fine))
		ms.set_aim(i, low)
		for n in 200:
			ms.advance(1.0 / 60.0)
		var muzzle := ms.muzzle_world(i)
		var pivot := _at_pitch(ms, b, i, 0.0, 0.0)
		var pitch := rad_to_deg(asin((muzzle - pivot).normalized().y))
		_check("%s: the barrel stops at the limit" % key, absf(pitch - lim) < 0.5, "%.1f, limit %.1f" % [pitch, lim])
		_check("%s: and does not count as aligned there" % key, ms.aim_error_deg(i) >= 90.0, str(ms.aim_error_deg(i)))
		ms.set_aim(i, fine)
		for n in 200:
			ms.advance(1.0 / 60.0)
		_check("%s: inside the arc it lines up" % key, ms.aim_error_deg(i) < 1.0, str(ms.aim_error_deg(i)))
		b.free()
	_holder.free()


## A turret leaves a ship below its arc alone, although nothing but the own hull is in the way, and takes it once it is above.
func _test_turret_picks_inside_arc() -> void:
	_holder = Node3D.new()
	root.add_child(_holder)
	_holder.add_child(Combat.new())
	var b := _platform(Blocks.TURRET)
	MountSystem.attach(b)
	var ts := TurretSystem.new()
	ts.owner_body = b
	ts.team = 0
	b.add_child(ts)
	ts.rescan()
	var foe := Fleet.spawn(_holder, Fleet.blueprint("fighter", "shipwrights", 1), 1, "shipwrights",
		Transform3D(Basis.IDENTITY, Vector3(0.0, -120.0, -120.0)))
	foe.freeze = true
	for i in 90:
		await physics_frame
	_check("a ship 45 degrees below is no target", ts.target_of(0) == null and ts.beams.is_empty(), str(ts.target_of(0)))
	foe.global_position = Vector3(0.0, 40.0, -150.0)
	foe.reset_physics_interpolation()
	for i in 90:
		await physics_frame
	_check("above, it is one", ts.target_of(0) == foe)
	foe.global_position = Vector3(0.0, -120.0, -120.0)
	foe.reset_physics_interpolation()
	await physics_frame
	await physics_frame
	_check("and is let go when it dives under the arc", ts.target_of(0) == null and ts.beams.is_empty(), str(ts.target_of(0)))
	_holder.free()


## Point defence passes over a missile its mount cannot point at and takes the next one.
func _test_pd_pick_skips() -> void:
	var pos := PackedVector3Array([Vector3(0, -50, -50), Vector3(0, 50, -50)])
	var times := PackedFloat32Array([1.0, 2.0])
	var ids := PackedInt32Array([7, 8])
	var order := TurretSystem.pd_order(times)
	var up := func(p: Vector3) -> bool: return p.y >= 0.0
	var got := TurretSystem.pd_pick(Vector3.ZERO, 200.0, pos, times, ids, order, {}, up)
	_check("pd_pick takes the nearest missile inside the arc", got == 1, str(got))
	_check("and the nearest of all without one", TurretSystem.pd_pick(Vector3.ZERO, 200.0, pos, times, ids, order, {}) == 0)


## A hand-fired laser placed on the nose, under, over or beside the hull fires all over its aim cone, at any turn. The player's
## laser has no target of its own: an arc narrower than the cone would leave it dead with nothing to show why. One on the
## stern stays silent, its barrel would have to point through its own hull.
func _test_hand_laser_on_every_face() -> void:
	_holder = Node3D.new()
	root.add_child(_holder)
	var cone := deg_to_rad(Tuning.g().laser_cone_deg)
	for face: Vector3i in [Vector3i.FORWARD, Vector3i.DOWN, Vector3i.UP, Vector3i.RIGHT, Vector3i.LEFT, Vector3i.BACK]:
		var dead: Array[String] = []
		for yaw in 4:
			var s := _ship_with_one_laser(face, yaw)
			await physics_frame
			var fwd := s.forward()
			var up := s.global_transform.basis.y
			var right := s.global_transform.basis.x
			var ways := {"ahead": fwd, "up": fwd.rotated(right, cone), "down": fwd.rotated(right, -cone),
				"left": fwd.rotated(up, cone), "right": fwd.rotated(up, -cone)}
			for way: String in ways:
				s.aim_point = s.laser_muzzle_world(0) + (ways[way] as Vector3) * 90.0
				s.cmd_fire = true
				await physics_frame
				await physics_frame
				if s.beams.is_empty():
					dead.append("yaw %d %s" % [yaw, way])
			s.free()
		if face == Vector3i.BACK:
			_check("a laser on the stern fires nowhere ahead", dead.size() == 20, "%d of 20 dead" % dead.size())
		else:
			_check("a laser on face %s fires all over its cone at every turn" % face, dead.is_empty(), str(dead))
	await _test_nose_laser_points_ahead()
	_holder.free()


## The player ship with its own lasers taken out and one medium laser on the outermost cell towards `face`.
func _ship_with_one_laser(face: Vector3i, yaw: int) -> Ship:
	var s := Fleet.spawn(_holder, Blueprints.player(), 0, "player", Transform3D.IDENTITY)
	s.freeze = true
	var old: Array[Vector3i] = []
	for i in Modules.anchors(s.grid, Blocks.LASER):
		old.append_array(Modules.module_cells(s.grid, s.grid.coords(i)))
	s.remove_cells(old)
	var best := Vector3i.ZERO
	var far := -1000000
	for i in s.grid.cells.size():
		if s.grid.cells[i] == 0:
			continue
		var c := s.grid.coords(i)
		var d := c.x * face.x + c.y * face.y + c.z * face.z
		if d > far:
			far = d
			best = c
	var at: Array[Vector3i] = [best + face]
	s.place_cells(at, PackedByteArray([Blocks.LASER_M]), PackedByteArray([Modules.from_face(face, yaw)]), PackedByteArray([0]))
	return s


## On the nose the barrel stands straight out of its face: it gets there and holds still, although every turn of the yoke
## points it the same way.
func _test_nose_laser_points_ahead() -> void:
	var s := _ship_with_one_laser(Vector3i.FORWARD, 0)
	await physics_frame
	var i := s.laser_anchor[0]
	var turns: Array[float] = []
	for n in 120:
		s.aim_point = s.laser_muzzle_world(0) + s.forward() * 90.0
		s.cmd_fire = true
		await physics_frame
		if n >= 60:
			turns.append(s.mounts.turn_deg(i).x)
	_check("a nose laser points its barrel ahead", s.mounts.aim_error_deg(i) < 1.0, str(s.mounts.aim_error_deg(i)))
	_check("and its yoke holds still", (turns.max() as float) - (turns.min() as float) < 1.0, "%.1f to %.1f degrees" % [turns.min(), turns.max()])
	s.free()
