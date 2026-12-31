extends SceneTree
## A damage tick only reads again what it hit: the listeners of `voxels_changed` count again when one of their block kinds
## lost a cell (by a hit, a drop or a cut-off part) and leave their counts alone for plain hull. A sentinel written into a
## listener shows whether it read the grid again.
## Run: tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_lost_kinds.gd

const DT := 1.0 / 30.0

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
	VoxelBody.async_meshing = false
	_holder = Node3D.new()
	root.add_child(_holder)
	_test_paths()
	_test_mounts_props_turrets()
	_test_station()
	_test_ship_and_hangar()
	_test_shield()
	_holder.queue_free()
	VoxelBody.async_meshing = true
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


## A 16 x 16 hull floor with the core in one corner.
func _floor() -> VoxelGrid:
	var g := VoxelGrid.new(16, 8, 16)
	for z in 16:
		for x in 16:
			g.set_at(x, 0, z, Blocks.HULL)
	g.set_at(0, 0, 0, Blocks.CORE)
	return g


func _body(g: VoxelGrid) -> VoxelBody:
	var b := VoxelBody.new()
	_holder.add_child(b)
	b.setup(g, 1.0, false)
	return b


## Removes one cell the way damage does and runs the tick that reports it.
func _lose(b: VoxelBody, c: Vector3i) -> void:
	b.drop_cells(PackedInt32Array([b.grid.index(c.x, c.y, c.z)]))
	b._physics_process(DT)


# --- the three ways a cell goes in a damage tick ------------------------------------------------

func _test_paths() -> void:
	var g := _floor()
	for x: int in [3, 6, 9]:
		g.set_at(x, 1, 3, Blocks.ANTENNA)
	var b := _body(g)
	b.anchor = g.index(0, 0, 0)
	var seen: Array[bool] = []
	b.voxels_changed.connect(func() -> void:
		seen.append(b.lost_any([Blocks.ANTENNA]))
		seen.append(b.lost_any([Blocks.CORE])))
	_lose(b, Vector3i(3, 1, 3))
	_check("drop: the lost kind is reported, others are not", seen == [true, false], str(seen))
	seen.clear()
	b.damage_sphere(b.cell_center_world(Vector3i(6, 1, 3)), 0.6, 1.0e6, 1.0, 1.0)
	b._physics_process(DT)
	_check("sphere hit: the lost kind is reported, others are not", seen == [true, false], str(seen))
	seen.clear()
	b.damage_line(b.cell_center_world(Vector3i(9, 4, 3)), Vector3.DOWN, 1.0e6, Damage.Type.KINETIC, null, 1)
	b._physics_process(DT)
	_check("punch line: the lost kind is reported, others are not", seen == [true, false], str(seen))
	seen.clear()
	_lose(b, Vector3i(12, 0, 12))
	_check("plain hull: neither is reported", seen == [false, false], str(seen))
	_check("asked outside a damage tick: yes", b.lost_any([Blocks.CORE]))
	b.queue_free()


# --- mounts, props, turrets ---------------------------------------------------------------------

func _test_mounts_props_turrets() -> void:
	var g := _floor()
	# a turret on a one-cell neck: cutting the neck takes the whole turret away as a part
	g.set_at(8, 1, 8, Blocks.HULL)
	g.set_at(8, 2, 8, Blocks.HULL)
	Modules.stamp(g, Vector3i(8, 3, 8), Blocks.TURRET, 0, 0)
	g.set_at(2, 1, 2, Blocks.LASER_M)
	g.set_at(4, 1, 2, Blocks.ANTENNA)
	g.set_at(6, 1, 2, Blocks.GIRDER)
	var b := _body(g)
	b.anchor = g.index(0, 0, 0)
	var ms := MountSystem.attach(b)
	var pr := PropRenderer.attach(b)
	var ts := TurretSystem.new()
	ts.owner_body = b
	ts.team = 1
	b.add_child(ts)
	_check("set up: one turret, one laser, two prop kinds, one gun", ms.count("turret") == 1 and ms.count("laser") == 1
		and pr._buffers.size() == 2 and ts.turret_count() == 1,
		"turret %d laser %d props %d guns %d" % [ms.count("turret"), ms.count("laser"), pr._buffers.size(), ts.turret_count()])

	ms._counts["turret"] = 99
	pr._buffers.clear()
	ts.turrets_local = PackedVector3Array()
	_lose(b, Vector3i(12, 0, 12))
	_check("plain hull lost: the mounts are not read again", ms.count("turret") == 99, str(ms.count("turret")))
	_check("plain hull lost: the props are not built again", pr._buffers.is_empty(), str(pr._buffers.size()))
	_check("plain hull lost: the turrets are not read again, the next tick neither", ts.turret_count() == 0 and ts._last_count == b.grid.count,
		"guns %d count %d/%d" % [ts.turret_count(), ts._last_count, b.grid.count])

	_lose(b, Vector3i(4, 1, 2))
	_check("a prop lost: the props are built again", pr._buffers.size() == 1 and pr._buffers.has(Blocks.GIRDER), str(pr._buffers.keys()))
	_check("a prop lost: the mounts stay unread", ms.count("turret") == 99, str(ms.count("turret")))

	_lose(b, Vector3i(8, 2, 8))
	_check("the neck cut: the turret flew off with its part and the mounts know", ms.count("turret") == 0 and ms.count("laser") == 1,
		"turret %d laser %d" % [ms.count("turret"), ms.count("laser")])
	_check("the neck cut: the turret system knows", ts.turret_count() == 0 and ts._last_count == b.grid.count, str(ts.turret_count()))
	b.queue_free()


# --- station ------------------------------------------------------------------------------------

func _test_station() -> void:
	var g := _floor()
	Modules.stamp(g, Vector3i(5, 1, 5), Blocks.STORAGE, 0, 0)
	g.set_at(11, 1, 11, Blocks.STORAGE)
	var st := Station.new()
	_holder.add_child(st)
	st.setup_station({"grid": g, "voxel_size": 1.0})
	var units := st.block_count(Blocks.STORAGE)
	_check("set up: the storage is counted", units > 0, str(units))
	st._counts[Blocks.STORAGE] = 99
	_lose(st, Vector3i(12, 0, 12))
	_check("station, plain hull lost: nothing is counted again", st.block_count(Blocks.STORAGE) == 99, str(st.block_count(Blocks.STORAGE)))
	_lose(st, Vector3i(11, 1, 11))
	_check("station, a storage cell lost: counted again", st.block_count(Blocks.STORAGE) == units - (Modules.POWER.get(Blocks.STORAGE, 1) as int),
		"%d, before %d" % [st.block_count(Blocks.STORAGE), units])
	st.queue_free()


# --- ship ---------------------------------------------------------------------------------------

func _test_ship_and_hangar() -> void:
	var g := _floor()
	for x: int in [2, 4]:
		g.set_at(x, 1, 14, Blocks.THRUSTER)
		g.set_at(x, 1, 10, Blocks.CARGO)
	Modules.stamp(g, Vector3i(9, 1, 5), Blocks.HANGAR_S, 0, 0)
	var s := Ship.new()
	_holder.add_child(s)
	s.setup_ship({"grid": g, "voxel_size": 1.0, "cockpit": Vector3(1, 3, 1)}, 1)
	var hs := HangarSystem.attach(s)
	var thrusters := s.n_thrusters
	hs._dirty = false
	s.n_thrusters = 99
	_lose(s, Vector3i(12, 0, 12))
	_check("ship, plain hull lost: the stats stay", s.n_thrusters == 99, str(s.n_thrusters))
	_check("ship, plain hull lost: the hangar is left alone", not hs._dirty)
	_lose(s, Vector3i(4, 1, 14))
	_check("ship, a thruster lost: counted again", s.n_thrusters == thrusters - 1, "%d, before %d" % [s.n_thrusters, thrusters])
	var hangar := Modules.anchors(s.grid, Blocks.HANGAR_S)
	_check("set up: the ship has a hangar", hangar.size() == 1, str(hangar.size()))
	if hangar.size() == 1:
		_lose(s, s.grid.coords(hangar[0]))
		_check("ship, the hangar lost: it is read again", hs._dirty)
	s.queue_free()


# --- shield -------------------------------------------------------------------------------------

func _test_shield() -> void:
	var g := _floor()
	g.set_at(7, 1, 7, Blocks.SHIELD_M)
	var b := _body(g)
	b.anchor = g.index(0, 0, 0)
	ShieldSystem.attach(b)
	var cap := b.shield.capacity
	_check("set up: the generator gives a shield", cap > 0.0, str(cap))
	b.shield.capacity = 999.0
	_lose(b, Vector3i(12, 0, 12))
	_check("shield, plain hull lost: the stats stay", is_equal_approx(b.shield.capacity, 999.0), str(b.shield.capacity))
	_check("shield, plain hull lost: the bubble follows the hull", b.shield._shape_dirty)
	_lose(b, Vector3i(7, 1, 7))
	_check("shield, the generator lost: no capacity", b.shield.capacity == 0.0, str(b.shield.capacity))
	b.queue_free()
