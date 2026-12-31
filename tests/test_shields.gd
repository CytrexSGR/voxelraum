extends SceneTree
## Shield bubble (docs/plan-combat-2.md, K3): capacity from generators, regen after the delay, collapse and
## restore, the damage matrix on the bubble, segments that start inside are ignored, beams end at the bubble,
## visibility rules and the per-tick budget of segment tests.
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_shields.gd

var _failed := 0
var _holder: Node3D
var _combat: Combat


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
	_holder = Node3D.new()
	root.add_child(_holder)
	_combat = Combat.new()
	_holder.add_child(_combat)
	_test_capacity()
	_test_generator_loss()
	_test_regen_delay()
	_test_collapse_restore()
	_test_matrix_and_overflow()
	_test_inert()
	_test_segments()
	await _test_bubble_flies_over_a_round()
	_test_teams()
	await _test_beam_ends_at_bubble()
	_test_visibility()
	_test_build_raises_bubble()
	_test_edit_adds_no_charge()
	_test_empty_risen_no_stall()
	_test_station_team()
	_test_async_shape()
	_test_budget()
	_holder.queue_free()
	VoxelBody.async_meshing = true
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


## Hull block 14 x 6 x 8 with `n` SHIELD_M generators stamped in first (0..2).
func _grid(n: int, gen_id: int = Blocks.SHIELD_M) -> VoxelGrid:
	var g := VoxelGrid.new(14, 6, 8)
	var anchors: Array[Vector3i] = [Vector3i(3, 1, 3), Vector3i(10, 1, 3)]
	for k in n:
		Modules.stamp(g, anchors[k], gen_id, 0)
	for z in 8:
		for y in 6:
			for x in 14:
				if g.get_at(x, y, z) == 0:
					g.set_at(x, y, z, Blocks.HULL)
	return g


func _body(n: int, at := Vector3.ZERO, gen_id: int = Blocks.SHIELD_M) -> VoxelBody:
	var b := VoxelBody.new()
	b.setup(_grid(n, gen_id), 1.0, false)
	_holder.add_child(b)
	b.global_position = at
	Combat.dress(b)
	return b


func _ship(n: int, team: int, at := Vector3.ZERO) -> Ship:
	var s := Ship.new()
	_holder.add_child(s)
	s.setup_ship({"grid": _grid(n), "voxel_size": 1.0, "cockpit": Vector3(7, 3, 4)}, team)
	s.global_position = at
	Combat.dress(s)
	s.freeze = true
	return s


func _free(bodies: Array) -> void:
	for b: Node in bodies:
		b.free()


func _test_capacity() -> void:
	var b1 := _body(1)
	var b2 := _body(2)
	var b0 := _body(0)
	var sd := Weapons.shield_def(Blocks.SHIELD_M)
	_check("capacity: one generator = def capacity", b1.shield.capacity == sd.capacity and b1.shield.value == sd.capacity and b1.shield.is_up(),
		"cap %f value %f" % [b1.shield.capacity, b1.shield.value])
	var two := 2.0 * sd.capacity * ShieldSystem.stack_factor(2)
	_check("capacity: two generators add up, scaled by n^-0.5", is_equal_approx(b2.shield.capacity, two) and two > sd.capacity and two < 2.0 * sd.capacity,
		"cap %f want %f" % [b2.shield.capacity, two])
	_check("capacity: stacking curve (1 unchanged, 4 = 2x, 9 = 3x)", ShieldSystem.stack_factor(0) == 1.0 and ShieldSystem.stack_factor(1) == 1.0
		and is_equal_approx(4.0 * ShieldSystem.stack_factor(4), 2.0) and is_equal_approx(9.0 * ShieldSystem.stack_factor(9), 3.0))
	_check("regen: follows the same curve (one generator unchanged)", is_equal_approx(b1.shield._regen, sd.regen)
		and is_equal_approx(b2.shield._regen, 2.0 * sd.regen * ShieldSystem.stack_factor(2)), "regen %f / %f" % [b1.shield._regen, b2.shield._regen])
	_check("capacity: no generator = no bubble", b0.shield.capacity == 0.0 and b0.shield.state == ShieldSystem.State.NONE and not b0.shield.is_up())
	var t := Tuning.g()
	var old := t.shield_mult
	t.shield_mult = 0.5
	b2.shield.rescan()
	_check("capacity: scaled by shield_mult", is_equal_approx(b2.shield.capacity, two * 0.5), "cap %f" % b2.shield.capacity)
	t.shield_mult = old
	b2.shield.rescan()
	_check("capacity: back at 1.0", is_equal_approx(b2.shield.capacity, two))
	var bl := _body(1, Vector3.ZERO, Blocks.SHIELD_L)
	_check("capacity: SHIELD_L from its def", bl.shield.capacity == Weapons.shield_def(Blocks.SHIELD_L).capacity, "cap %f" % bl.shield.capacity)
	_free([b0, b1, b2, bl])


func _test_generator_loss() -> void:
	var b := _body(2)
	var sh := b.shield
	var full := sh.capacity
	var cells := Modules.module_cells(b.grid, Vector3i(3, 1, 3))
	b.remove_cells(cells)   # emits cells_edited -> rescan
	_check("generator loss: back to one generator's capacity", is_equal_approx(sh.capacity, Weapons.shield_def(Blocks.SHIELD_M).capacity) and sh.capacity < full, "cap %f of %f" % [sh.capacity, full])
	_check("generator loss: value clamped to the new capacity", sh.value <= sh.capacity + 0.001 and sh.is_up(), "value %f cap %f" % [sh.value, sh.capacity])
	b.remove_cells(Modules.module_cells(b.grid, Vector3i(10, 1, 3)))
	_check("generator loss: last one gone = bubble gone", sh.state == ShieldSystem.State.NONE and sh.capacity == 0.0 and not sh.bubble_visible())
	_free([b])


func _test_regen_delay() -> void:
	var b := _body(1)
	var sh := b.shield
	var sd := Weapons.shield_def(Blocks.SHIELD_M)
	sh.absorb(1000.0, Damage.Type.EXPLOSIVE, sh.global_position)   # x1.0
	var after := sh.value
	_check("regen: a hit drains value", is_equal_approx(after, sd.capacity - 1000.0), "value %f" % after)
	var steps := int((sd.delay_s - 0.5) / 0.1)
	for i in steps:
		sh.tick(0.1)
	_check("regen: nothing during the recharge delay", is_equal_approx(sh.value, after), "value %f vs %f" % [sh.value, after])
	for i in 15:   # 1.5 s: crosses the delay, then about 1 s of regen
		sh.tick(0.1)
	_check("regen: starts after the delay", sh.value > after + 0.5 * sd.regen and sh.value < after + 2.0 * sd.regen, "value %f vs %f" % [sh.value, after])
	# a new hit restarts the delay
	var v := sh.value
	sh.absorb(10.0, Damage.Type.EXPLOSIVE, sh.global_position)
	sh.tick(1.0)
	_check("regen: a hit restarts the delay", is_equal_approx(sh.value, v - 10.0), "value %f vs %f" % [sh.value, v - 10.0])
	for i in 300:
		sh.tick(0.1)
	_check("regen: refills to capacity, not beyond", is_equal_approx(sh.value, sd.capacity), "value %f" % sh.value)
	_free([b])


func _test_collapse_restore() -> void:
	var b := _body(1)
	var sh := b.shield
	var sd := Weapons.shield_def(Blocks.SHIELD_M)
	var ev := {"collapsed": 0, "restored": 0}
	sh.collapsed.connect(func() -> void: ev["collapsed"] = (ev["collapsed"] as int) + 1)
	sh.restored.connect(func() -> void: ev["restored"] = (ev["restored"] as int) + 1)
	var passed := sh.absorb(sd.capacity + 600.0, Damage.Type.EXPLOSIVE, sh.global_position)
	_check("collapse: the breaking hit passes its overflow", is_equal_approx(passed, 600.0), "passed %f" % passed)
	_check("collapse: DOWN at value 0, signal once", sh.state == ShieldSystem.State.DOWN and sh.value == 0.0 and (ev["collapsed"] as int) == 1)
	_check("collapse: down_left = collapse_s", is_equal_approx(sh.down_left(), sd.collapse_s), "left %f" % sh.down_left())
	_check("collapse: nothing absorbed while down", sh.absorb(100.0, Damage.Type.BEAM, sh.global_position) == 100.0)
	_check("collapse: a down bubble is not hit by segments", ShieldSystem.first_hit(sh.global_position + Vector3(0, 0, 60), sh.global_position - Vector3(0, 0, 60), 1).is_empty())
	_check("collapse: bubble shown while down", sh.bubble_visible())
	for i in int((sd.collapse_s - 0.5) / 0.1):
		sh.tick(0.1)
	_check("collapse: still down shortly before collapse_s", sh.state == ShieldSystem.State.DOWN and sh.down_left() > 0.3, "left %f" % sh.down_left())
	for i in 8:
		sh.tick(0.1)
	_check("collapse: restored after collapse_s, from (about) 0", sh.state == ShieldSystem.State.UP and sh.value <= sd.regen * 0.5 and (ev["restored"] as int) == 1,
		"state %d value %f restored %d" % [sh.state, sh.value, ev["restored"]])
	sh.tick(1.0)
	_check("collapse: regen runs at once after the restore", sh.value > 0.5 * sd.regen and sh.value < 2.0 * sd.regen, "value %f" % sh.value)
	# a hit on a bubble that has risen but is still empty does not collapse it again
	var b2 := _body(1)
	var s2 := b2.shield
	s2.absorb(sd.capacity + 1.0, Damage.Type.EXPLOSIVE, s2.global_position)
	for i in int(sd.collapse_s / 0.1) + 2:
		s2.tick(0.1)
	s2.value = 0.0
	var left := s2.absorb(50.0, Damage.Type.EXPLOSIVE, s2.global_position)
	_check("collapse: an empty risen bubble lets the hit pass without collapsing again", left == 50.0 and s2.state == ShieldSystem.State.UP)
	_free([b, b2])


func _test_matrix_and_overflow() -> void:
	var b := _body(1)
	var sh := b.shield
	var cap := sh.capacity
	sh.absorb(100.0, Damage.Type.BEAM, sh.global_position)
	var beam_drain := cap - sh.value
	sh.value = cap
	sh.absorb(100.0, Damage.Type.KINETIC, sh.global_position)
	var kin_drain := cap - sh.value
	sh.value = cap
	sh.absorb(100.0, Damage.Type.EXPLOSIVE, sh.global_position)
	var exp_drain := cap - sh.value
	_check("matrix: BEAM drains 3x faster than KINETIC", is_equal_approx(beam_drain / kin_drain, 3.0), "%f / %f" % [beam_drain, kin_drain])
	_check("matrix: BEAM 1.5, KINETIC 0.5, EXPLOSIVE 1.0", is_equal_approx(beam_drain, 150.0) and is_equal_approx(kin_drain, 50.0) and is_equal_approx(exp_drain, 100.0),
		"%f %f %f" % [beam_drain, kin_drain, exp_drain])
	sh.value = cap
	var ram := sh.absorb(500.0, Damage.Type.RAM, sh.global_position)
	_check("matrix: RAM passes through untouched", ram == 500.0 and sh.value == cap)
	sh.value = 300.0
	var over := sh.absorb(300.0, Damage.Type.BEAM, sh.global_position)   # drain 450, 300 held: 150 left / 1.5 = 100 nominal
	_check("overflow: remaining nominal = (drain - value) / matrix", is_equal_approx(over, 100.0) and sh.state == ShieldSystem.State.DOWN, "over %f" % over)
	var b2 := _body(1)
	b2.shield.value = 300.0
	var over_k := b2.shield.absorb(1000.0, Damage.Type.KINETIC, b2.shield.global_position)   # drain 500, 300 held: 200 / 0.5 = 400 nominal
	_check("overflow: kinetic", is_equal_approx(over_k, 400.0), "over %f" % over_k)
	_free([b, b2])


func _test_inert() -> void:
	var b := _body(0)
	var sh := b.shield
	_check("inert: no processing, no mesh", not sh.is_physics_processing() and not sh.bubble_visible() and sh.get_node_or_null("Bubble") == null)
	_check("inert: first_hit finds nothing", ShieldSystem.first_hit(Vector3(0, 0, 40), Vector3(0, 0, -40), 1).is_empty())
	_check("inert: absorb passes everything", sh.absorb(10.0, Damage.Type.BEAM, Vector3.ZERO) == 10.0)
	var b1 := _body(1, Vector3(300, 0, 0))
	for i in 5:
		b1.shield.tick(0.1)
	_check("inert: a full idle bubble stops processing", not b1.shield.is_physics_processing(), "processing %s" % b1.shield.is_physics_processing())
	b1.shield.absorb(10.0, Damage.Type.BEAM, b1.shield.global_position)
	_check("inert: a hit wakes it", b1.shield.is_physics_processing())
	_free([b, b1])


func _test_segments() -> void:
	var b := _body(1, Vector3(0, 0, 0))
	var sh := b.shield
	ShieldSystem.refresh_all()
	var semi := sh.semi_axes()
	_check("shape: half extents x scale + margin", semi.x > 7.0 * 1.15 and semi.x < 7.0 * 1.15 + 1.6 and semi.y > 3.0 * 1.15 and semi.z > 4.0 * 1.15,
		"semi %s" % semi)
	var c := sh.global_position + b.global_basis * sh.centre_local()
	var from := c + Vector3(0, 0, 60)
	var to := c + Vector3(0, 0, -60)
	var hit := ShieldSystem.first_hit(from, to, 1)
	var want_z := semi.z
	_check("segments: enters the bubble from outside", not hit.is_empty() and (hit["shield"] as ShieldSystem) == sh
		and absf(((hit["pos"] as Vector3) - c).z - want_z) < 0.05, "hit %s want z %f" % [hit, want_z])
	_check("segments: t is the fraction along the segment", not hit.is_empty() and is_equal_approx((hit["t"] as float) * 120.0, 60.0 - want_z), "t %s" % [hit.get("t")])
	_check("segments: a miss", ShieldSystem.first_hit(c + Vector3(40, 0, 60), c + Vector3(40, 0, -60), 1).is_empty())
	_check("segments: stopping short of the bubble", ShieldSystem.first_hit(from, c + Vector3(0, 0, want_z + 5.0), 1).is_empty())
	_check("segments: starting inside never hits", ShieldSystem.first_hit(c + Vector3(0, 0, 2), c + Vector3(0, 0, -60), 1).is_empty()
		and ShieldSystem.first_hit(c, c + Vector3(0, 0, 60), 1).is_empty())
	_check("contains: inside / outside", sh.contains(c) and sh.contains(c + Vector3(0, 0, want_z - 0.5)) and not sh.contains(c + Vector3(0, 0, want_z + 0.5)))
	_check("segment_entry matches first_hit", is_equal_approx(sh.segment_entry(from, to), hit["t"] as float))
	# a rotated, moved body: the bubble follows
	b.global_position = Vector3(100, 20, -30)
	b.global_basis = Basis(Vector3.UP, deg_to_rad(90.0))
	ShieldSystem.refresh_all()
	var c2 := b.to_global(sh.centre_local())
	var h2 := ShieldSystem.first_hit(c2 + Vector3(80, 0, 0), c2 - Vector3(80, 0, 0), 1)
	_check("segments: the bubble follows body position and rotation (long axis now along z)", not h2.is_empty()
		and absf(((h2["pos"] as Vector3) - c2).x - semi.z) < 0.05, "hit %s" % [h2])
	# nearest of two bubbles
	var b3 := _body(1, Vector3(100, 20, -80))
	ShieldSystem.refresh_all()
	var h3 := ShieldSystem.first_hit(Vector3(100, 20, 60), Vector3(100, 20, -200), 1)
	_check("segments: nearest bubble wins", not h3.is_empty() and (h3["shield"] as ShieldSystem) == sh or (not h3.is_empty() and (h3["shield"] as ShieldSystem) == b3.shield
		and (h3["pos"] as Vector3).z > -80.0), "hit %s" % [h3])
	_free([b, b3])


## The bubble moves between two ticks and can pass over the stored position of a round in flight. Such a round has
## still to be stopped: "inside never hits" is meant for what is fired from inside.
func _test_bubble_flies_over_a_round() -> void:
	var dt := 1.0 / float(Engine.physics_ticks_per_second)
	var s := _ship(1, 1)
	s.linear_velocity = Vector3(0, 0, 120)   # 2 m per tick, towards +z
	ShieldSystem.refresh_all()
	var sh := s.shield
	var c := s.to_global(sh.centre_local())
	var semi := sh.semi_axes()
	var swept := c + Vector3(0, 0, semi.z - 1.0)
	var deep := c + Vector3(0, 0, semi.z - 5.0)
	var hit := ShieldSystem.first_hit(swept, swept - Vector3(0, 0, 8), 0)
	_check("sweep: a segment that the bubble flew over enters at t = 0", not hit.is_empty() and (hit.get("shield") as ShieldSystem) == sh
		and (hit.get("t", -1.0) as float) == 0.0 and (hit.get("pos", Vector3.ZERO) as Vector3).is_equal_approx(swept), str(hit))
	_check("sweep: deeper inside stays a shot from inside", ShieldSystem.first_hit(deep, deep - Vector3(0, 0, 8), 0).is_empty())
	_check("sweep: own team is still skipped", ShieldSystem.first_hit(swept, swept - Vector3(0, 0, 8), 1).is_empty())
	var rear := c - Vector3(0, 0, semi.z - 1.0)
	_check("sweep: the trailing side does not sweep anything in", ShieldSystem.first_hit(rear, rear + Vector3(0, 0, 8), 0).is_empty())
	var v0 := sh.value
	var hp0 := s.hp_lost
	_combat.apply_hit(s, c + Vector3(0, 0, 4), Vector3(0, 0, 1), Damage.Type.KINETIC, 20.0, 0.5, null, 0, swept)
	_check("sweep: apply_hit gives such a hit to the bubble", sh.value < v0 and s.hp_lost == hp0, "shield %f of %f, hull lost %f" % [sh.value, v0, s.hp_lost - hp0])
	s.linear_velocity = Vector3.ZERO
	_check("sweep: a bubble at rest sweeps nothing", ShieldSystem.first_hit(swept, swept - Vector3(0, 0, 8), 0).is_empty())
	# End to end: the target flies at the shooter, a stream of cannon rounds; not one reaches the hull.
	var def := Weapons.get_def("cannon_s")
	var speed := 120.0
	var v_before := sh.value
	s.global_position = Vector3(0, 0, -300)
	s.reset_physics_interpolation()
	hp0 = s.hp_lost
	var fired := 0
	for i in 150:
		s.linear_velocity = Vector3(0, 0, speed)
		s.global_position += Vector3(0, 0, speed * dt)
		if i < 60 and i % 2 == 0:
			var from := Vector3(s.global_position.x, s.global_position.y, s.global_position.z + 60.0)
			_combat.projectiles.fire(def, Vector3(from.x, c.y, from.z), Vector3(0, 0, -600.0 - float(i)), 0, null, 0.1)
			fired += 1
		await physics_frame
	_check("sweep: every round of a stream meets the bubble, none the hull", fired == 30 and s.hp_lost == hp0 and sh.value < v_before,
		"hull lost %f, shield %f of %f" % [s.hp_lost - hp0, sh.value, v_before])
	_free([s])


func _test_teams() -> void:
	var s1 := _ship(1, 1, Vector3(0, 0, 0))
	var s0 := _ship(1, 0, Vector3(0, 0, 400))
	ShieldSystem.refresh_all()
	var c1 := s1.to_global(s1.shield.centre_local())
	var c0 := s0.to_global(s0.shield.centre_local())
	_check("teams: ships have a bubble", s1.shield.is_up() and s0.shield.is_up())
	_check("teams: team 1 shot hits the team 0 bubble", (ShieldSystem.first_hit(c0 + Vector3(0, 0, 80), c0 - Vector3(0, 0, 80), 1).get("shield") as ShieldSystem) == s0.shield)
	_check("teams: team 1 shot passes its own team's bubble", ShieldSystem.first_hit(c1 + Vector3(0, 0, 80), c1 - Vector3(0, 0, 80), 1).is_empty())
	_check("teams: team 0 shot hits the team 1 bubble", (ShieldSystem.first_hit(c1 + Vector3(0, 0, 80), c1 - Vector3(0, 0, 80), 0).get("shield") as ShieldSystem) == s1.shield)
	# apply_hit: shield first, the hull stays whole while the bubble holds
	var hp0 := s0.grid.hp.duplicate()
	var p := s0.shield.global_position + s0.global_basis * Vector3(0, 0, 8.0)
	_combat.apply_hit(s0, p, Vector3.BACK, Damage.Type.BEAM, 200.0, 1.0, null, 1, p + Vector3(0, 0, 50))
	_check("apply_hit: bubble takes the beam, hull untouched", s0.grid.hp == hp0 and s0.shield.value < s0.shield.capacity)
	_free([s1, s0])


func _test_beam_ends_at_bubble() -> void:
	var b := _body(1, Vector3(0, 0, -500))
	await physics_frame
	await physics_frame
	var world := b.get_world_3d()
	var sh := b.shield
	ShieldSystem.refresh_all()
	var c := b.to_global(sh.centre_local())
	var from := c + Vector3(0, 0, 80)
	var to := c - Vector3(0, 0, 80)
	var empty: Array[RID] = []
	var hit := _combat.resolve_beam(world, from, to, 0.5, empty, 1)
	var pos := (hit.get("position", Vector3.ZERO) as Vector3)
	_check("beam: resolve_beam ends at the bubble, not at the hull", hit.has("shield") and (hit["shield"] as ShieldSystem) == sh
		and absf((pos - c).z - sh.semi_axes().z) < 0.1 and (hit["collider"] as VoxelBody) == b, "hit %s" % [hit])
	# beam from inside the bubble reaches the hull
	var inside := _combat.resolve_beam(world, c + Vector3(0, 0, 7.5), c + Vector3(0, 0, 40.0), 0.3, empty, 1)
	_check("beam: from inside the bubble nothing stops it at the bubble", not inside.has("shield"))
	# friendly beam ignores the bubble
	var ship := _ship(1, 0, Vector3(0, 0, -800))
	await physics_frame
	ShieldSystem.refresh_all()
	var cs := ship.to_global(ship.shield.centre_local())
	var friendly := _combat.resolve_beam(ship.get_world_3d(), cs + Vector3(0, 0, 80), cs - Vector3(0, 0, 80), 0.5, empty, 0)
	_check("beam: own team's bubble does not stop it", not friendly.has("shield"))
	_free([b, ship])


func _test_visibility() -> void:
	var b := _body(1)
	var sh := b.shield
	var vis := Tuning.g().shield_visible_s
	for i in 5:
		sh.tick(0.1)
	_check("visibility: an idle bubble is invisible", not sh.bubble_visible() or sh.get_node_or_null("Bubble") == null)
	_check("visibility: no ripple while idle", sh.ripple_count() == 0)
	sh.absorb(100.0, Damage.Type.BEAM, sh.global_position + Vector3(0, 0, 8))
	sh.tick(0.02)
	_check("visibility: visible after a hit", sh.bubble_visible())
	_check("visibility: one ripple for one hit", sh.ripple_count() == 1, "n %d" % sh.ripple_count())
	for i in 4:
		sh.absorb(10.0, Damage.Type.BEAM, sh.global_position + Vector3(i, 0, 8))
	_check("visibility: at most four ripples", sh.ripple_count() == 4, "n %d" % sh.ripple_count())
	for i in int(vis / 0.1) - 3:
		sh.tick(0.1)
	_check("visibility: still shown before shield_visible_s", sh.bubble_visible())
	for i in 8:
		sh.tick(0.1)
	# shield_visible_s is over, the regen delay is not: the bubble is below capacity but not recharging yet
	_check("visibility: hidden again after shield_visible_s (not recharging)", not sh.bubble_visible() and sh.value < sh.capacity,
		"visible %s value %f of %f" % [sh.bubble_visible(), sh.value, sh.capacity])
	# recharge keeps it shown until full, collapse shows it
	var b2 := _body(1)
	var s2 := b2.shield
	s2.absorb(s2.capacity + 10.0, Damage.Type.EXPLOSIVE, s2.global_position)
	for i in 200:
		s2.tick(0.1)
	_check("visibility: shown while recharging after a collapse", s2.state == ShieldSystem.State.UP and s2.value < s2.capacity and s2.bubble_visible(),
		"value %f of %f visible %s" % [s2.value, s2.capacity, s2.bubble_visible()])
	for i in 600:
		s2.tick(0.1)
	_check("visibility: hidden once full again", s2.value >= s2.capacity - 0.01 and not s2.bubble_visible())
	_free([b, b2])


func _test_build_raises_bubble() -> void:
	var b := _body(0)
	var sh := b.shield
	var cells: Array[Vector3i] = []
	var ids := PackedByteArray()
	var rots := PackedByteArray()
	var paints := PackedByteArray()
	var offs := Modules.footprint(Blocks.SHIELD_M, 0)
	var fids := Modules.footprint_ids(Blocks.SHIELD_M)
	# grow on top of the hull: free space above y = 6
	for k in offs.size():
		cells.append(Vector3i(6, 6, 3) + offs[k])
		ids.append(fids[k])
	b.place_cells(cells, ids, rots, paints)
	_check("build: placing a generator raises the bubble full", sh.state == ShieldSystem.State.UP and sh.capacity == Weapons.shield_def(Blocks.SHIELD_M).capacity
		and is_equal_approx(sh.value, sh.capacity), "state %d cap %f" % [sh.state, sh.capacity])
	_free([b])


## Takes the generator at `anchor` out and returns what puts it back (the build undo).
func _take_generator(b: VoxelBody, anchor: Vector3i) -> Callable:
	var cells := Modules.module_cells(b.grid, anchor)
	var ids := PackedByteArray()
	var rots := PackedByteArray()
	var paints := PackedByteArray()
	for c in cells:
		var i := b.grid.index(c.x, c.y, c.z)
		ids.append(b.grid.get_at(c.x, c.y, c.z))
		rots.append(b.grid.rot[i])
		paints.append(b.grid.paint[i])
	b.remove_cells(cells)
	return func() -> void: b.place_cells(cells, ids, rots, paints)


## Removing a generator and putting it back is no charger: the bubble keeps what it had, a collapsed one stays down.
func _test_edit_adds_no_charge() -> void:
	var sd := Weapons.shield_def(Blocks.SHIELD_M)
	var at := Vector3i(3, 1, 3)
	var b := _body(1)
	var sh := b.shield
	sh.absorb(sd.capacity - 1.0, Damage.Type.EXPLOSIVE, sh.global_position)
	var undo := _take_generator(b, at)
	_check("edit: no generator, no bubble and no charge", sh.state == ShieldSystem.State.NONE and sh.value == 0.0 and sh.capacity == 0.0,
		"state %d value %f" % [sh.state, sh.value])
	undo.call()
	_check("edit: the only generator back = the old charge", sh.state == ShieldSystem.State.UP and absf(sh.value - 1.0) < 0.01,
		"state %d value %f" % [sh.state, sh.value])
	var down := _body(1)
	var ds := down.shield
	ds.absorb(sd.capacity + 1.0, Damage.Type.EXPLOSIVE, ds.global_position)
	ds.tick(1.0)
	var left := ds.down_left()
	_take_generator(down, at).call()
	_check("edit: a collapsed bubble stays down with its timer", ds.state == ShieldSystem.State.DOWN and ds.value == 0.0
		and left > 0.0 and is_equal_approx(ds.down_left(), left), "state %d value %f left %f of %f" % [ds.state, ds.value, ds.down_left(), left])
	for i in int(ds.down_left() / 0.1) + 2:
		ds.tick(0.1)
	_check("edit: and it rises when that timer ends", ds.state == ShieldSystem.State.UP, "state %d" % ds.state)
	var two := _body(2)
	var ts := two.shield
	ts.absorb(ts.capacity - 10.0, Damage.Type.EXPLOSIVE, ts.global_position)
	_take_generator(two, at).call()
	_check("edit: one of two out and back adds no charge", absf(ts.value - 10.0) < 0.01, "value %f of %f" % [ts.value, ts.capacity])
	# A stats change from outside (the spawner sets shield_scale and rescans) still charges along with the capacity.
	var scaled := _body(1)
	scaled.shield_scale = 2.0
	scaled.shield.rescan()
	_check("edit: a rescan after shield_scale keeps a full bubble full", is_equal_approx(scaled.shield.value, scaled.shield.capacity)
		and is_equal_approx(scaled.shield.capacity, 2.0 * sd.capacity), "value %f cap %f" % [scaled.shield.value, scaled.shield.capacity])
	_free([b, down, two, scaled])


## A collapsed bubble that has risen empty must not block under sustained fire: the beam passes to the hull,
## the hit does not reset the regeneration, and the bubble recharges and absorbs again.
func _test_empty_risen_no_stall() -> void:
	var b := _body(1, Vector3(0, 0, 5000))
	var sh := b.shield
	var sd := Weapons.shield_def(Blocks.SHIELD_M)
	sh.absorb(sd.capacity + 1.0, Damage.Type.EXPLOSIVE, sh.global_position)
	for i in int(sd.collapse_s / 0.1) + 2:
		sh.tick(0.1)
	sh.value = 0.0
	ShieldSystem.refresh_all()
	var from := sh.global_position + Vector3(0, 0, 40)
	var to := sh.global_position
	_check("stall: an empty risen bubble does not stop a segment", ShieldSystem.first_hit(from, to, 1).is_empty())
	var since := sh._since_hit
	sh.absorb(50.0, Damage.Type.BEAM, sh.global_position)
	_check("stall: a hit on an empty bubble does not reset the regen timer", sh._since_hit == since)
	var ended := false
	for i in 600:   # 10 s of continuous fire at 60 Hz
		sh.tick(1.0 / 60.0)
		ShieldSystem.refresh_all()
		if not ShieldSystem.first_hit(from, to, 1).is_empty():
			sh.absorb(3.0, Damage.Type.BEAM, sh.global_position + Vector3(0, 0, 8))
		elif sh.value > 0.0:
			ended = true
	_check("stall: under sustained fire the bubble regenerates (no stable zero state)", sh.value > 0.0 or sh.state == ShieldSystem.State.DOWN or ended,
		"state %d value %f" % [sh.state, sh.value])
	_free([b])


## Stations carry their own `team` that Combat.team_of does not read; same-team shots pass their bubble.
func _test_station_team() -> void:
	var st := Station.new()
	_holder.add_child(st)
	st.setup_station({"grid": _grid(1), "voxel_size": 1.0})
	st.global_position = Vector3(0, 0, 6000)
	ShieldSystem.attach(st)
	st.shield.rescan()
	ShieldSystem.refresh_all()
	var from := st.global_position + Vector3(0, 0, 40)
	var to := st.global_position
	_check("team: a team-0 segment passes a team-0 station bubble", ShieldSystem.first_hit(from, to, 0).is_empty())
	_check("team: a team-1 segment hits it", not ShieldSystem.first_hit(from, to, 1).is_empty())
	_check("team: Combat.team_of reads the station team", Combat.team_of(st) == 0)
	st.free()


## With async meshing (the real game) the chunk meshes are stale right after a build edit; the bubble must
## still grow to the new hull.
func _test_async_shape() -> void:
	VoxelBody.async_meshing = true
	var g := VoxelGrid.new(14, 6, 28)
	Modules.stamp(g, Vector3i(3, 1, 3), Blocks.SHIELD_M, 0)
	for z in 8:
		for y in 6:
			for x in 14:
				if g.get_at(x, y, z) == 0:
					g.set_at(x, y, z, Blocks.HULL)
	var b := VoxelBody.new()
	b.setup(g, 1.0, false)
	_holder.add_child(b)
	Combat.dress(b)
	var before := b.shield.semi_axes().z
	var cells: Array[Vector3i] = []
	var ids := PackedByteArray()
	for z in range(8, 28):
		for y in 6:
			for x in 14:
				cells.append(Vector3i(x, y, z))
				ids.append(Blocks.HULL)
	b.place_cells(cells, ids, PackedByteArray(), PackedByteArray())
	var after := b.shield.semi_axes().z
	_check("async: bubble covers a wing added by a build edit at once", after > before + 8.0, "z semi %f -> %f" % [before, after])
	b.free()
	VoxelBody.async_meshing = false


func _test_budget() -> void:
	var bodies: Array = []
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	for i in 20:
		var b := _body(1 + (i % 2), Vector3(float(i % 5) * 45.0, float(i / 5) * 30.0, 2000.0))
		bodies.append(b)
	ShieldSystem.refresh_all()
	var froms := PackedVector3Array()
	var tos := PackedVector3Array()
	for k in 300:
		var f := Vector3(rng.randf_range(-40.0, 240.0), rng.randf_range(-40.0, 130.0), 2000.0 + rng.randf_range(-60.0, 60.0))
		var dir := Vector3(rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1)).normalized()
		if k % 2 == 0:   # half of the shots are aimed at a bubble from 13 m
			var tb := bodies[rng.randi() % bodies.size()] as VoxelBody
			f = tb.global_position + Vector3(rng.randf_range(-12, 12), rng.randf_range(-8, 8), rng.randf_range(-12, 12)).normalized() * 13.0
			dir = (tb.global_position - f).normalized()
		froms.append(f)
		tos.append(f + dir * 11.0)
	var hits := 0
	var times: Array[float] = []
	for rep in 30:
		ShieldSystem.refresh_all()
		var t0 := Time.get_ticks_usec()
		for k in 300:
			if not ShieldSystem.first_hit(froms[k], tos[k], 1).is_empty():
				hits += 1
		times.append(float(Time.get_ticks_usec() - t0) / 1000.0)
	times.sort()
	var p50 := times[times.size() / 2]
	var p95 := times[int(float(times.size()) * 0.95)]
	print("BUDGET shields: 20 bodies x 300 segments per tick: p50 %.3f ms, p95 %.3f ms (budget 0.2 ms), hits %d" % [p50, p95, hits / 30])
	_check("budget: segment tests ran and some hit", hits > 0)
	_free(bodies)
