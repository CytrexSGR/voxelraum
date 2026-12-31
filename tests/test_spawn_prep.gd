extends SceneTree
## Ships prepared ahead of their spawn: a hull built on a worker (`HullBuild`) looks and collides like one built in the
## body, equal designs share their meshes until a hit, a fleet ship is meshed once, and a wave jumps in ship by ship.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_spawn_prep.gd

const TICK := 1.0 / 60.0

var _failed := 0
var _holder: Node3D


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _run() -> void:
	await process_frame
	InputSetup.install()
	Fleet.warm_up()
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder
	_test_warm_up_is_cheap()
	_test_same_ship()
	_test_shared_until_hit()
	_test_prep_on_worker()
	_test_warned_wave_is_meshed()
	_test_wave_jumps_in()
	_test_siege_jumps_in()
	await process_frame
	# A prep called off right before the game closes (a jump, then Esc and quit) must not take the exit down with it:
	# the run ends with its own code (no abort, rc 134).
	var late := ShipPrep.start(func() -> Array[Dictionary]:
		OS.delay_msec(300)
		return [] as Array[Dictionary])
	late.drop()
	late = null
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


## A blueprint with its hull built ahead.
static func _prepared(cls: String, faction: String, seed_value: int) -> Dictionary:
	var bp := Fleet.blueprint(cls, faction, seed_value)
	var kit := Fleet.kit_of(faction, 1)
	ShipPrep.hull(bp, kit, FactionKits.get_kit(kit).role_layer())
	return bp


func _spawn(bp: Dictionary, faction: String, at: Vector3) -> Ship:
	var each := bp.duplicate()
	each["grid"] = (bp["grid"] as VoxelGrid).copy()
	return Fleet.spawn(_holder, each, 1, faction, Transform3D(Basis.IDENTITY, at))


static func _mesh_of(s: Ship) -> Array:
	var out: Array = []
	for mi in s.chunk_meshes():
		if mi.mesh != null:
			var a := mi.mesh.surface_get_arrays(0)
			out.append([a[Mesh.ARRAY_VERTEX], a[Mesh.ARRAY_NORMAL], a[Mesh.ARRAY_COLOR], a[Mesh.ARRAY_TEX_UV]])
	return out


static func _boxes_of(s: Ship) -> Array:
	var out: Array = []
	for o in s.get_shape_owners():
		if s.shape_owner_get_owner(o) == s:
			var box := s.shape_owner_get_shape(o, 0) as BoxShape3D
			out.append([s.shape_owner_get_transform(o).origin, box.size])
	return out


## Every batch of ships warms up before it starts its worker: once the library is read, that may not cost a frame.
func _test_warm_up_is_cheap() -> void:
	var best := 1.0e9
	for k in 3:
		var t0 := Time.get_ticks_usec()
		Fleet.warm_up()
		best = minf(best, (Time.get_ticks_usec() - t0) * 0.001)
	_check("warm up: a warm library costs nothing", best < 5.0, "%.1f ms" % best)


func _test_same_ship() -> void:
	var plain := Fleet.blueprint("frigate", "shipwrights", 3)
	var ready := _prepared("frigate", "shipwrights", 3)
	var a := _spawn(plain, "shipwrights", Vector3.ZERO)
	var b := _spawn(ready, "shipwrights", Vector3(500, 0, 0))
	var ma := _mesh_of(a)
	_check("prepared: the meshes are those of a ship built in the body", not ma.is_empty() and ma == _mesh_of(b),
		"%d vs %d chunks" % [ma.size(), _mesh_of(b).size()])
	var made: Array[ArrayMesh] = (ready["built"] as HullBuild).meshes
	_check("prepared: and the prepared ones are shown", b.chunk_meshes().all(func(mi: MeshInstance3D) -> bool:
		return mi.mesh == null or made.has(mi.mesh as ArrayMesh)))
	var xa := _boxes_of(a)
	_check("prepared: the collider boxes too", not xa.is_empty() and xa == _boxes_of(b), "%d vs %d" % [xa.size(), _boxes_of(b).size()])
	_check("prepared: the hull baselines too", a.initial_count == b.initial_count and is_equal_approx(a.initial_hp, b.initial_hp)
		and a.hp_lost == 0.0 and b.hp_lost == 0.0, "%d/%.0f vs %d/%.0f" % [a.initial_count, a.initial_hp, b.initial_count, b.initial_hp])
	_check("prepared: the same faction kit", a.faction == b.faction and a.faction == Fleet.kit_of("shipwrights", 1))
	_check("a fleet ship is meshed once: nothing is dirty after the spawn",
		not a._dirty_any and not b._dirty_any and a._inflight.is_empty() and b._inflight.is_empty())
	a.free()
	b.free()


func _test_shared_until_hit() -> void:
	var first := _prepared("corvette", "pirates", 5)
	var second := _prepared("corvette", "pirates", 5)   # another copy of the design: the same hull build
	_check("shared: equal designs get the same hull build", first["built"] == second["built"])
	_check("shared: another design gets its own", _prepared("corvette", "pirates", 6)["built"] != first["built"])
	var a := _spawn(first, "pirates", Vector3.ZERO)
	var b := _spawn(second, "pirates", Vector3(500, 0, 0))
	var ma := a.chunk_meshes()
	var mb := b.chunk_meshes()
	var same := ma.size() == mb.size() and not ma.is_empty()
	for k in mini(ma.size(), mb.size()):
		same = same and ma[k].mesh == mb[k].mesh
	_check("shared: both ships show the same mesh resources", same)
	var before := _mesh_of(b)
	var shapes := _boxes_of(b)
	var cell := a.grid.coords(a.grid.first_of(Blocks.P_HULL) if a.grid.first_of(Blocks.P_HULL) >= 0 else a.grid.first_of(Blocks.HULL))
	a.remove_cell(cell)
	a.flush_meshing()
	var parted := 0
	for k in ma.size():
		if a.chunk_meshes()[k].mesh != mb[k].mesh:
			parted += 1
	_check("shared: the hit ship gets meshes of its own for the chunks it touched", parted > 0 and parted < ma.size() + 1, "%d" % parted)
	_check("shared: the other ship keeps its picture and colliders", _mesh_of(b) == before and _boxes_of(b) == shapes)
	a.free()
	b.free()


func _test_prep_on_worker() -> void:
	var kit := Fleet.kit_of("lumen", 1)
	var layers := FactionKits.get_kit(kit).role_layer()
	var prep := ShipPrep.start(func() -> Array[Dictionary]:
		var bp := Fleet.blueprint("frigate", "lumen", 9)
		ShipPrep.hull(bp, kit, layers)
		return [bp])
	var frames := 0
	while not prep.ready(1000000) and frames < 2000:
		OS.delay_msec(2)
		frames += 1
	var got := prep.take()
	_check("prep: the worker hands over the blueprint with its hull", got.size() == 1 and (got[0] as Dictionary).get("built") is HullBuild, str(got.size()))
	# Ships called off (a jump) while their worker is busy: letting go of them must not wait for it.
	var slow := ShipPrep.start(func() -> Array[Dictionary]:
		OS.delay_msec(1500)
		return [] as Array[Dictionary])
	var t0 := Time.get_ticks_msec()
	slow.drop()
	slow = null
	var held := Time.get_ticks_msec() - t0
	_check("prep: dropping one does not wait for its worker", held < 700, "%d ms" % held)


func _make_director() -> RaidDirector:
	var g := VoxelGrid.new(15, 7, 15)
	for z in 15:
		for y in 7:
			for x in 15:
				g.set_at(x, y, z, Blocks.S_HULL)
	g.set_at(7, 3, 7, Blocks.CORE)
	var st := VoxelBody.new()
	_holder.add_child(st)
	st.setup(g, 1.0, true)
	st.anchor = g.first_of(Blocks.CORE)
	var d := RaidDirector.new()
	d.station = st
	d.world = _holder
	d.spawn_pos = Vector3(0, 0, 400)
	_holder.add_child(d)
	d.set_physics_process(false)   # the test drives it
	return d


func _drop(d: RaidDirector) -> void:
	for s in d.raiders() + d.attack_ships():
		s.free()
	d.station.free()
	d.free()


func _wave(d: RaidDirector, force: Dictionary) -> void:
	d.wave_force = force
	d.wave_index = d.raid_index
	d.phase = RaidDirector.Phase.WAVE
	d._spawn_wave()


## The warning is the time to get the wave ready: its hulls are built and meshed when it jumps in.
func _test_warned_wave_is_meshed() -> void:
	var d := _make_director()
	d._start_warning(60.0)
	var meshed := false
	var ticks := 0
	while not meshed and ticks < 3000:
		d._physics_process(TICK)
		OS.delay_msec(2)
		ticks += 1
		meshed = d._prep._task < 0 and d._prep._box[0].all(func(e: Dictionary) -> bool:
			var built := (e["bp"] as Dictionary)["built"] as HullBuild
			return built._done >= built._arrays.size())
	_check("warning: the wave's meshes are made before it arrives", meshed and d.phase == RaidDirector.Phase.WARNING,
		"%d ticks, phase %d" % [ticks, d.phase])
	_drop(d)


func _test_wave_jumps_in() -> void:
	var d := _make_director()
	var spawned: Array = []
	var cleared: Array = []
	var singles: Array = []
	d.wave_spawned.connect(func(_i: int, ships: Array[Ship]) -> void: spawned.append(ships.size()))
	d.wave_cleared.connect(func(i: int) -> void: cleared.append(i))
	d.raider_spawned.connect(func(s: Ship, _ai: PirateAI) -> void: singles.append(s.global_position))
	_wave(d, {ClassPower.RAIDER: 4, "corvette": 2})
	_check("jump in: the first ship is there at once, the others are on the way", d.raiders().size() == 1 and d.arriving() == 5,
		"%d there, %d coming" % [d.raiders().size(), d.arriving()])
	d.raiders()[0].alive = false
	d._physics_process(TICK)
	_check("jump in: the wave is not cleared while ships are on the way", cleared.is_empty() and d.phase == RaidDirector.Phase.WAVE)
	var last := d.raiders().size()
	var burst := 0
	var ticks := 1
	while d.arriving() > 0 and ticks < 300:
		d._physics_process(TICK)
		ticks += 1
		burst = maxi(burst, d.raiders().size() - last)
		last = d.raiders().size()
	_check("jump in: ship by ship", burst == 1, "%d in one tick" % burst)
	_check("jump in: all there after one to two seconds", d.arriving() == 0 and ticks * TICK >= 0.9 and ticks * TICK <= 2.0, "%.2f s" % [ticks * TICK])
	_check("jump in: wave_spawned once, with the whole wave", spawned == [6], str(spawned))
	var places := {}
	for p: Vector3 in singles:
		places[p] = true
	_check("jump in: every ship at its own place of the line", singles.size() == 6 and places.size() == 6, str(singles))
	_drop(d)
	# Leaving in the middle of a wave: the ships still coming count like the ones that are there.
	d = _make_director()
	var log := RaidLog.new()
	_holder.add_child(log)
	log.bind(d)
	_wave(d, {ClassPower.RAIDER: 3, "corvette": 1})
	var n := d.dismiss_raiders()
	# The report is open from the first ship on: damage and kills of the jump in belong to it.
	log.live_interrupted(n)
	_check("jump in: the raid report covers the ships on the way", log.reports.size() == 1
		and log.newest().get("ships") == 4 and log.newest().get("survivors") == 4, str(log.newest()))
	log.free()
	_check("jump in: dismissing counts the ships on the way", n == 4 and d.dismissed_force == {ClassPower.RAIDER: 3, "corvette": 1},
		"%d, %s" % [n, str(d.dismissed_force)])
	for i in 200:
		d._physics_process(TICK)
	_check("jump in: and none of them arrives later", d.arriving() == 0 and d.raiders().is_empty())
	_drop(d)


func _test_siege_jumps_in() -> void:
	var d := _make_director()
	var spawned: Array = []
	d.attack_spawned.connect(func(_a: Dictionary, ships: Array[Ship]) -> void: spawned.append(ships.size()))
	var singles: Array = []
	d.besieger_spawned.connect(func(sh: Ship) -> void: singles.append(sh))
	d._attack = {"faction": "cranefolk", "force": {"fighter": 3}, "event": 1, "seed": 4}
	d.attack_phase = RaidDirector.AttackPhase.WAVE
	d._spawn_siege()
	_check("siege jump in: one at once", d.attack_ships().size() == 1 and d.arriving() == 2 and spawned.is_empty(),
		"%d there, %d coming" % [d.attack_ships().size(), d.arriving()])
	_check("siege jump in: each ship is announced as it arrives", singles.size() == 1, str(singles.size()))
	var left := d.dismiss_attack()
	_check("siege jump in: dismissing counts the ships on the way", left == {"fighter": 3} and d.arriving() == 0, str(left))
	d._spawn_siege()
	for i in 200:
		d._physics_process(TICK)
	_check("siege jump in: all there, signalled once", d.attack_ships().size() == 3 and spawned == [3], "%d, %s" % [d.attack_ships().size(), str(spawned)])
	_drop(d)
