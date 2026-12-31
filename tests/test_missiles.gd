extends SceneTree
## Combat 2 K2: missiles and explosions (docs/plan-combat-2.md, decision 5, acceptance A4).
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_missiles.gd

const TimingCalib := preload("res://tests/timing_calib.gd")
const DT := 1.0 / 60.0

var _failed := 0
var _holder: Node3D
var _cb: Combat
var _booms: Array[Dictionary] = []
var _pops: Array[Dictionary] = []
var _landed: Array[Dictionary] = []


## Stand-in for K3's bubble: always up, contains everything, lets `leave` of every blast through.
class FakeShield extends ShieldSystem:
	var leave := 0.0
	var absorbed := 0.0
	var last_type := -1

	func is_up() -> bool:
		return true

	func contains(_world_p: Vector3) -> bool:
		return true

	func absorb(amount: float, dtype: int, _world_pos: Vector3) -> float:
		last_type = dtype
		absorbed += amount - minf(leave, amount)
		return minf(leave, amount)


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run()


func _run() -> void:
	await process_frame
	VoxelBody.async_meshing = false
	InputSetup.install()
	await _test_crossing()
	await _test_friendly_pass()
	await _test_plate()
	await _test_acquire()
	await _test_acquire_in_game()
	await _test_seeker_loss()
	await _test_explosion_matrix()
	await _test_shield_drain()
	await _test_real_shield()
	await _test_invulnerable()
	await _test_salvo_on_bubble()
	await _test_interception()
	await _test_caps()
	await _test_queue()
	await _test_queue_freed_hint()
	await _test_view_interpolation()
	await _test_step_time()
	VoxelBody.async_meshing = true
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers -----------------------------------------------------------------------------------

func _fresh() -> void:
	if _holder != null:
		_holder.queue_free()
		await physics_frame
	_holder = Node3D.new()
	root.add_child(_holder)
	_cb = Combat.new()
	_holder.add_child(_cb)
	_booms.clear()
	_pops.clear()
	_landed.clear()
	_cb.exploded.connect(func(p: Vector3, r: float) -> void: _booms.append({"pos": p, "radius": r}))
	_cb.missile_destroyed.connect(func(p: Vector3, i: bool, t: int, s: VoxelBody) -> void: _pops.append({"pos": p, "intercepted": i, "team": t, "source": s}))
	_cb.hit_landed.connect(func(_s: Node, _t: VoxelBody, layer: int, amount: float, p: Vector3) -> void: _landed.append({"layer": layer, "amount": amount, "pos": p}))


func _grid(sx: int, sy: int, sz: int, id: int) -> VoxelGrid:
	var g := VoxelGrid.new(sx, sy, sz)
	for z in sz:
		for y in sy:
			for x in sx:
				g.set_at(x, y, z, id)
	return g


func _box(g: VoxelGrid, at: Vector3, vel := Vector3.ZERO, frozen := false) -> VoxelBody:
	var b := VoxelBody.new()
	b.setup(g, 1.0, false)
	_holder.add_child(b)
	b.global_position = at
	b.linear_velocity = vel
	if frozen:
		b.freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
		b.freeze = true
	return b


func _hp_sum(b: VoxelBody) -> float:
	var s := 0.0
	for v in b.grid.hp:
		s += v
	return s


func _def(id: String) -> WeaponDef:
	return (Weapons.get_def(id) as WeaponDef).duplicate() as WeaponDef


func _ticks(n: int) -> void:
	for k in n:
		await physics_frame


# --- tests -------------------------------------------------------------------------------------

func _test_crossing() -> void:
	await _fresh()
	var tgt := _box(_grid(10, 10, 10, Blocks.HULL), Vector3(-150, 0, -600), Vector3(100, 0, 0))
	await _ticks(2)
	var hp0 := _hp_sum(tgt)
	var def := Weapons.get_def("missile_s")
	var dir := (tgt.global_position - Vector3.ZERO).normalized()
	var id := _cb.launch_missile(def, Vector3.ZERO, dir, Vector3.ZERO, 0, null, tgt, 1.0)
	_check("launch returns an id and counts", id >= 0 and _cb.missile_count() == 1)
	var view := _cb.missiles._view
	_check("the engine does not interpolate the missile view once more", view != null and not view.is_physics_interpolated()
		and view.multimeshes.size() == 3)
	var n := 0
	while _booms.is_empty() and n < 480:
		await physics_frame
		n += 1
	var d := INF
	if not _booms.is_empty():
		d = (_booms[0]["pos"] as Vector3).distance_to(tgt.com_world())
	_check("missile hits a target crossing at 100 m/s from 600 m", not _booms.is_empty() and d < 9.0 and _hp_sum(tgt) < hp0,
		"ticks %d blast distance to centre %.1f hp %.0f -> %.0f" % [n, d, hp0, _hp_sum(tgt)])
	print("  flight %.2f s, detonated %.1f m from the target centre" % [float(n) * DT, d])
	_check("missile is gone after the hit", _cb.missile_count() == 0 and _cb.missile_pos(id) == Vector3.ZERO)


func _test_friendly_pass() -> void:
	await _fresh()
	var friend := Ship.new()
	_holder.add_child(friend)
	friend.setup_ship(Blueprints.pirate(), 0)
	friend.global_position = Vector3(0, 0, -100)
	friend.freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
	friend.freeze = true
	var tgt := _box(_grid(10, 10, 10, Blocks.HULL), Vector3(0, 0, -300), Vector3.ZERO, true)
	await _ticks(2)
	var fhp := _hp_sum(friend)
	_cb.launch_missile(Weapons.get_def("missile_s"), Vector3(0, 0, 0), Vector3(0, 0, -1), Vector3.ZERO, 0, null, tgt, 1.0)
	var n := 0
	while _booms.is_empty() and n < 360:
		await physics_frame
		n += 1
	var z := 0.0
	if not _booms.is_empty():
		z = (_booms[0]["pos"] as Vector3).z
	_check("a missile flies through a friendly ship and blows on the hostile one", not _booms.is_empty() and z < -290.0 and is_equal_approx(_hp_sum(friend), fhp),
		"blast z %.1f friend hp %.0f -> %.0f" % [z, fhp, _hp_sum(friend)])


func _test_plate() -> void:
	await _fresh()
	var plate := _box(_grid(12, 12, 1, Blocks.HULL), Vector3(0, 0, -100), Vector3.ZERO, true)
	await _ticks(2)
	var hp0 := _hp_sum(plate)
	_cb.launch_missile(Weapons.get_def("missile_s"), Vector3.ZERO, Vector3(0, 0, -1), Vector3.ZERO, 0, null, null, 1.0)
	var n := 0
	while _booms.is_empty() and n < 240:
		await physics_frame
		n += 1
	_check("a missile does not tunnel through a 1-cell plate", not _booms.is_empty() and absf((_booms[0]["pos"] as Vector3).z + 100.0) < 3.0 and _hp_sum(plate) < hp0,
		"booms %d at %s" % [_booms.size(), _booms[0]["pos"] if not _booms.is_empty() else "-"])


func _test_acquire() -> void:
	await _fresh()
	var s := Ship.new()
	_holder.add_child(s)
	s.setup_ship(Blueprints.pirate(), 1)
	s.global_position = Vector3(10, 0, -300)
	s.freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
	s.freeze = true
	await _ticks(2)
	var hp0 := _hp_sum(s)
	var id := _cb.launch_missile(Weapons.get_def("missile_s"), Vector3.ZERO, Vector3(0, 0, -1), Vector3.ZERO, 0, null, null, 1.0)
	await _ticks(20)
	var got := _cb.missiles.target_of(id)
	_check("an unlocked missile acquires a hostile ship in its cone", got == _cb.missiles.ids.id_of(s), "target id %d" % got)
	var n := 0
	while _booms.is_empty() and n < 400:
		await physics_frame
		n += 1
	_check("... and hits it", not _booms.is_empty() and _hp_sum(s) < hp0, "booms %d" % _booms.size())
	# A ship of the missile's own team is never acquired.
	await _fresh()
	var f := Ship.new()
	_holder.add_child(f)
	f.setup_ship(Blueprints.pirate(), 0)
	f.global_position = Vector3(0, 0, -300)
	f.freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
	f.freeze = true
	await _ticks(2)
	var id2 := _cb.launch_missile(Weapons.get_def("missile_s"), Vector3(0, 0, -20), Vector3(0, 0, -1), Vector3.ZERO, 0, null, null, 1.0)
	await _ticks(20)
	_check("a friendly ship is not acquired", _cb.missiles.target_of(id2) == 0)


## The tree of the real game: Combat under Main, the ships under Main's system node.
func _test_acquire_in_game() -> void:
	if _holder != null:
		_holder.queue_free()
		_holder = null
		await physics_frame
	StartScreen.shown = true
	SaveGame.dir_override = "/tmp/voxelraum_test_missiles/"
	Main.boot_state = GameState.new_game(1)
	var game := (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(game)
	current_scene = game
	await _ticks(4)
	var at := game.player.global_position + Vector3(0, 600, -900)
	var s := game.spawn_ship_here(Blueprints.pirate(), Teams.PIRATES, Transform3D(Basis.IDENTITY, at))
	s.freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
	s.freeze = true
	await _ticks(2)
	var id := game.combat.launch_missile(Weapons.get_def("missile_s"), at + Vector3(10, 0, 300), Vector3(0, 0, -1), Vector3.ZERO, 0, null, null, 1.0)
	await _ticks(20)
	var got := game.combat.missiles.target_of(id)
	_check("in the real tree an unlocked missile acquires a hostile ship", got == game.combat.missiles.ids.id_of(s), "target id %d" % got)
	game.queue_free()
	await process_frame
	await process_frame
	VoxelBody.async_meshing = false


func _test_seeker_loss() -> void:
	await _fresh()
	var tgt := _box(_grid(8, 8, 8, Blocks.HULL), Vector3(0, 0, -400), Vector3(500, 0, 0))
	await _ticks(2)
	var def := _def("missile_s")
	def.missile_turn_deg = 8.0
	def.lifetime_s = 20.0
	var id := _cb.launch_missile(def, Vector3.ZERO, Vector3(0, 0, -1), Vector3.ZERO, 0, null, tgt, 1.0)
	_check("locked missile starts with its target", _cb.missiles.target_of(id) == _cb.missiles.ids.id_of(tgt))
	var n := 0
	while not _cb.missiles.is_lost(id) and n < 240 and _cb.missile_count() > 0:
		await physics_frame
		n += 1
	_check("a target that breaks the seeker cone is lost", _cb.missiles.is_lost(id) and _cb.missiles.target_of(id) == 0, "ticks %d" % n)
	var d0 := _cb.missile_vel(id).normalized()
	var sp0 := _cb.missile_vel(id).length()
	await _ticks(30)
	var d1 := _cb.missile_vel(id).normalized()
	_check("a lost missile flies straight", d0.angle_to(d1) < deg_to_rad(0.5) and _cb.missile_vel(id).length() >= sp0 - 0.01,
		"turned %.2f deg" % rad_to_deg(d0.angle_to(d1)))
	_check("... and does not damage the target", _booms.is_empty())


func _test_explosion_matrix() -> void:
	await _fresh()
	var g := VoxelGrid.new(10, 5, 5)
	for z in 5:
		for y in 5:
			for x in 10:
				g.set_at(x, y, z, Blocks.HULL if x < 5 else Blocks.ARMOR)
	var tgt := _box(g, Vector3(0, 0, -50), Vector3.ZERO, true)
	await _ticks(2)
	var hp0 := tgt.grid.hp.duplicate()
	var c := tgt.to_global(tgt.origin_offset + Vector3(5.0, 2.5, 2.5))
	_cb.explode(c, 3.0, 20.0, 0, null)
	var hull_loss: float = hp0[g.index(4, 2, 2)] - tgt.grid.hp[g.index(4, 2, 2)]
	var armor_loss: float = hp0[g.index(5, 2, 2)] - tgt.grid.hp[g.index(5, 2, 2)]
	_check("explosion: hull takes 1.5x, armour 1.0x of the same blast", armor_loss > 0.5 and absf(hull_loss / armor_loss - 1.5) < 0.02,
		"hull %.2f armour %.2f ratio %.3f" % [hull_loss, armor_loss, hull_loss / maxf(armor_loss, 1e-6)])
	_check("explosion: cells outside the radius are untouched", tgt.grid.hp[g.index(0, 2, 2)] == hp0[g.index(0, 2, 2)] and tgt.grid.hp[g.index(9, 2, 2)] == hp0[g.index(9, 2, 2)])
	_check("explosion: a blast is announced once", _booms.size() == 1 and is_equal_approx(_booms[0]["radius"] as float, 3.0))
	# Same team: nothing.
	var before := tgt.grid.hp.duplicate()
	var s := Ship.new()
	_holder.add_child(s)
	s.setup_ship(Blueprints.pirate(), 0)
	s.global_position = Vector3(300, 0, 0)
	s.freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
	s.freeze = true
	await _ticks(2)
	var sh0 := _hp_sum(s)
	_cb.explode(s.com_world(), 4.0, 300.0, 0, null)
	_check("explosion: own team takes no damage", is_equal_approx(_hp_sum(s), sh0) and tgt.grid.hp == before)
	_cb.explode(s.com_world(), 4.0, 300.0, 1, null)
	_check("explosion: the other team does", _hp_sum(s) < sh0)
	# Impulse on a free body.
	var free_b := _box(_grid(6, 6, 6, Blocks.HULL), Vector3(0, 100, 0))
	await _ticks(2)
	var m := free_b.mass
	_cb.explode(free_b.com_world() + Vector3(0, -4, 0), 3.0, 300.0, 0, null)
	await physics_frame
	var dv := free_b.linear_velocity
	var want := 300.0 * MissilePool.EXPLOSION_IMPULSE / m
	_check("explosion: pushes a free body away by impulse / mass", dv.y > 0.0 and absf(dv.y - want) < want * 0.05, "dv %s want %.3f mass %.0f" % [dv, want, m])


func _test_shield_drain() -> void:
	await _fresh()
	var tgt := _box(_grid(8, 8, 8, Blocks.HULL), Vector3(0, 0, -50))
	await _ticks(2)
	var fake := FakeShield.new()
	fake.body = tgt
	ShieldSystem.all.append(fake)
	var hp0 := tgt.grid.hp.duplicate()
	_cb.explode(tgt.com_world(), 4.0, 400.0, 0, null)
	_check("explosion on a bubble drains only the shield", fake.absorbed == 400.0 and fake.last_type == Damage.Type.EXPLOSIVE and tgt.grid.hp == hp0,
		"absorbed %.0f type %d" % [fake.absorbed, fake.last_type])
	_check("... as a SHIELD hit", _landed.size() == 1 and (_landed[0]["layer"] as int) == Damage.Layer.SHIELD)
	fake.leave = 100.0
	_landed.clear()
	_cb.explode(tgt.com_world(), 4.0, 400.0, 0, null)
	_check("a breaking blast passes the overflow to the hull", fake.absorbed == 700.0 and tgt.grid.hp != hp0, "absorbed %.0f" % fake.absorbed)
	ShieldSystem.all.erase(fake)
	fake.free()


## With K3 merged: a real bubble on a body. Skipped while ShieldSystem is the C0 stub.
func _test_real_shield() -> void:
	await _fresh()
	var g := _grid(14, 8, 14, Blocks.HULL)
	# stamp refuses occupied cells: carve the footprint out of the solid grid first
	for o in Modules.footprint(Blocks.SHIELD_M, 0):
		var c := Vector3i(6, 2, 6) + o
		g.set_at(c.x, c.y, c.z, 0)
	var ok := Modules.stamp(g, Vector3i(6, 2, 6), Blocks.SHIELD_M, 0)
	var tgt := _box(g, Vector3(0, 0, -150), Vector3.ZERO, true)
	var sh := ShieldSystem.attach(tgt)
	sh.rescan()
	await _ticks(3)
	if not ok or not sh.is_up():
		print("SKIP real shield (ShieldSystem is still the C0 stub, K3 not merged)")
		return
	var hp0 := _hp_sum(tgt)
	var v0 := sh.value
	_cb.launch_missile(Weapons.get_def("missile_s"), Vector3.ZERO, Vector3(0, 0, -1), Vector3.ZERO, 0, null, tgt, 1.0)
	var n := 0
	while _booms.is_empty() and n < 360:
		await physics_frame
		n += 1
	_check("real bubble: a missile bursts on it, drains the shield, spares the hull", not _booms.is_empty() and sh.value < v0 and is_equal_approx(_hp_sum(tgt), hp0),
		"shield %.0f -> %.0f hull %.0f -> %.0f" % [v0, sh.value, hp0, _hp_sum(tgt)])


## NPC stations (except a nest) and gates take no blast damage, though `damage_typed` skips `damage_sphere`.
func _test_invulnerable() -> void:
	await _fresh()
	var kinds: Array[int] = [NpcStation.Kind.TRADE_POST, NpcStation.Kind.SHIPYARD, NpcStation.Kind.NEST]
	var hp: Array[float] = []
	var sts: Array[NpcStation] = []
	var i := 0
	for k in kinds:
		var g := StationComposer.compose(k, "lumen" if k != NpcStation.Kind.NEST else "pirates", 5, 0)
		var s := NpcStation.new()
		_holder.add_child(s)
		s.setup_npc({"id": "t%d" % i, "kind": k, "faction": "lumen" if k != NpcStation.Kind.NEST else "pirates", "pos": Vector3(i * 600, 0, 0), "yaw": 0.0, "seed": 5, "size": 0}, g)
		sts.append(s)
		hp.append(_hp_sum(s))
		i += 1
	var gg := StationComposer.compose_gate("lumen", 11, false)
	var gate := Gate.new()
	_holder.add_child(gate)
	gate.setup_gate({"id": "g", "link": 1, "to": 2, "pos": Vector3(0, 0, 900), "basis": Basis.IDENTITY, "faction": "lumen", "seed": 11}, gg)
	var ghp := _hp_sum(gate)
	await _ticks(2)
	for s in sts:
		_cb.explode(s.com_world(), 6.0, 4000.0, 0, null)
	_cb.explode(gate.com_world(), 6.0, 4000.0, 0, null)
	await _ticks(2)
	_check("a blast leaves a trade post unharmed", is_equal_approx(_hp_sum(sts[0]), hp[0]))
	_check("a blast leaves a shipyard unharmed", is_equal_approx(_hp_sum(sts[1]), hp[1]))
	_check("a blast leaves a gate unharmed", is_equal_approx(_hp_sum(gate), ghp))
	_check("a nest still takes the blast", _hp_sum(sts[2]) < hp[2], "%.0f -> %.0f" % [hp[2], _hp_sum(sts[2])])


## Same-tick salvo on a real bubble: blasts over the per-tick cap queue with their bubble hint, none is lost.
func _test_salvo_on_bubble() -> void:
	await _fresh()
	var g := _grid(14, 8, 14, Blocks.HULL)
	for o in Modules.footprint(Blocks.SHIELD_M, 0):
		var c := Vector3i(6, 2, 6) + o
		g.set_at(c.x, c.y, c.z, 0)
	var ok := Modules.stamp(g, Vector3i(6, 2, 6), Blocks.SHIELD_M, 0)
	var tgt := _box(g, Vector3(0, 0, -150), Vector3.ZERO, true)
	var sh := ShieldSystem.attach(tgt)
	sh.rescan()
	await _ticks(3)
	if not ok or not sh.is_up():
		print("SKIP salvo on bubble (ShieldSystem is still the C0 stub, K3 not merged)")
		return
	var def := _def("missile_s")
	var per := def.amount * 0.1 * Tuning.g().weapon_dmg_mult   # scale 0.1: the salvo stays well under the capacity
	var v0 := sh.value
	var hp0 := _hp_sum(tgt)
	var n_missiles := Tuning.g().explosions_per_tick + 4
	for k in n_missiles:
		_cb.launch_missile(def, Vector3(0, 0, 0), Vector3(0, 0, -1), Vector3.ZERO, 0, null, tgt, 0.1)
	var n := 0
	while _booms.size() < n_missiles and n < 480:
		await physics_frame
		n += 1
	_check("every missile of a same-tick salvo drains the bubble", _booms.size() == n_missiles and absf((v0 - sh.value) - per * float(n_missiles)) < 1.0 and is_equal_approx(_hp_sum(tgt), hp0),
		"booms %d drain %.0f of %.0f hull %.0f -> %.0f" % [_booms.size(), v0 - sh.value, per * float(n_missiles), hp0, _hp_sum(tgt)])


func _test_interception() -> void:
	await _fresh()
	var far := _box(_grid(8, 8, 8, Blocks.HULL), Vector3(0, 0, -300), Vector3.ZERO, true)
	var far2 := _box(_grid(8, 8, 8, Blocks.HULL), Vector3(0, 0, -2000), Vector3.ZERO, true)
	await _ticks(2)
	var def := Weapons.get_def("missile_s")
	var a := _cb.launch_missile(def, Vector3(0, 0, 0), Vector3(0, 0, -1), Vector3.ZERO, 0, null, far, 1.0)
	var b := _cb.launch_missile(def, Vector3(5, 0, 0), Vector3(0, 0, -1), Vector3.ZERO, 1, null, far2, 1.0)
	var hs := _cb.hostile_missiles(0, Vector3.ZERO, 1000.0)
	_check("hostile_missiles lists only other teams' missiles", hs.size() == 1 and hs[0] == b)
	_check("hostile_missiles honours the range", _cb.hostile_missiles(0, Vector3(0, 0, 5000), 100.0).is_empty())
	_check("missiles_targeting counts only those inside the warning distance", _cb.missiles_targeting(far) == 1 and _cb.missiles_targeting(far2) == 0
		and _cb.missiles.targeting_within(far2, INF) == 1)
	_check("a launched missile id is never 0", a > 0 and b > 0, "%d %d" % [a, b])
	var hp0 := _hp_sum(far)
	_cb.damage_missile(a, 10.0)
	_check("a damaged missile survives below its hit points", _cb.missile_count() == 2 and _cb.missiles.hp(a) > 19.0 and _cb.missiles.hp(a) < 21.0)
	_cb.damage_missile(a, 25.0)
	_check("damage_missile past hp pops it without damage", _cb.missile_count() == 1 and _booms.is_empty() and _pops.size() == 1
		and (_pops[0]["intercepted"] as bool) and is_equal_approx(_hp_sum(far), hp0))
	_check("a pop carries the owner team (source null: launched without a shooter)", (_pops[0]["team"] as int) == 0 and _pops[0]["source"] == null)
	_check("a stale id is ignored", _cb.missile_pos(a) == Vector3.ZERO and _cb.missile_vel(a) == Vector3.ZERO)
	var c := _cb.launch_missile(def, Vector3(0, 0, 0), Vector3(0, 0, -1), Vector3.ZERO, 0, null, far, 1.0)
	_check("a reused slot gets a new id", c != a)
	_cb.damage_missile(a, 1000.0)
	_check("the old id cannot kill the new missile", _cb.missile_count() == 2 and _cb.missiles.hp(c) > 29.0)
	# lifetime: a missile that outlives its fuel fizzles without a blast
	var short := _def("missile_s")
	short.lifetime_s = 0.25
	_cb.launch_missile(short, Vector3(0, 400, 0), Vector3(0, 1, 0), Vector3.ZERO, 0, null, null, 1.0)
	var before := _pops.size()
	await _ticks(30)
	_check("an expired missile fizzles without exploding", _pops.size() == before + 1 and not (_pops[before]["intercepted"] as bool) and _booms.is_empty())
	# The owner travels with the pop: team and the shooting body (far2 fires as team 1).
	var before2 := _pops.size()
	_cb.launch_missile(short, Vector3(0, 400, 0), Vector3(0, 1, 0), Vector3.ZERO, 1, far2, null, 1.0)
	await _ticks(30)
	_check("an expired missile reports its owner", _pops.size() == before2 + 1 and (_pops[before2]["team"] as int) == 1 and (_pops[before2]["source"] as VoxelBody) == far2,
		"pops %d" % (_pops.size() - before2))


func _test_caps() -> void:
	await _fresh()
	var shooters: Array[VoxelBody] = []
	for k in 5:
		shooters.append(_box(_grid(2, 2, 2, Blocks.HULL), Vector3(float(k) * 20.0, 500, 0), Vector3.ZERO, true))
	var def := Weapons.get_def("missile_s")
	var t := Tuning.g()
	var ok_body := true
	for k in t.missile_per_body_max:
		ok_body = ok_body and _cb.launch_missile(def, shooters[0].global_position, Vector3.UP, Vector3.ZERO, 0, shooters[0], null, 1.0) >= 0
	var over := _cb.launch_missile(def, shooters[0].global_position, Vector3.UP, Vector3.ZERO, 0, shooters[0], null, 1.0)
	_check("per-body cap: the launcher waits at %d" % t.missile_per_body_max, ok_body and over == -1 and _cb.missile_count() == t.missile_per_body_max)
	var total_ok := true
	for s in range(1, 4):
		for k in t.missile_per_body_max:
			total_ok = total_ok and _cb.launch_missile(def, shooters[s].global_position, Vector3.UP, Vector3.ZERO, 0, shooters[s], null, 1.0) >= 0
	var over2 := _cb.launch_missile(def, shooters[4].global_position, Vector3.UP, Vector3.ZERO, 0, shooters[4], null, 1.0)
	_check("total cap: the %dth missile is refused" % (t.missile_max + 1), total_ok and _cb.missile_count() == t.missile_max and over2 == -1,
		"count %d over2 %d" % [_cb.missile_count(), over2])
	# a free slot after a pop lets the next launcher through
	var ids := _cb.hostile_missiles(1, shooters[0].global_position, 10000.0)
	_cb.damage_missile(ids[0], 1000.0)
	_check("a freed slot is usable again", _cb.launch_missile(def, shooters[4].global_position, Vector3.UP, Vector3.ZERO, 0, shooters[4], null, 1.0) >= 0)


func _test_queue() -> void:
	await _fresh()
	await _ticks(1)
	var per := Tuning.g().explosions_per_tick
	for k in per + 2:
		_cb.explode(Vector3(float(k) * 100.0, 0, 5000), 2.0, 10.0, 0, null)
	_check("explosions_per_tick: %d resolve now, the rest queues" % per, _booms.size() == per, "booms %d" % _booms.size())
	await _ticks(2)   # the quota is spent for this frame (step shares it), so the queue drains a frame later
	_check("... and the queue drains on a following tick", _booms.size() == per + 2, "booms %d" % _booms.size())


func _test_queue_freed_hint() -> void:
	await _fresh()
	await _ticks(1)
	var per := Tuning.g().explosions_per_tick
	var hint := ShieldSystem.new()
	_holder.add_child(hint)
	for k in per + 2:
		_cb.missiles._blast(Vector3(float(k) * 100.0, 0, 5000), 2.0, 10.0, 0, 0, hint)
	hint.free()   # the bubble's owner vanishes while blasts wait in the queue
	await _ticks(2)
	_check("queued blasts with a freed bubble hint still resolve (no cast error)", _booms.size() == per + 2, "booms %d" % _booms.size())
	# per-tick cap counts blasts other nodes resolved earlier in the same frame
	await _ticks(1)
	var before := _booms.size()
	for k in per:
		_cb.explode(Vector3(float(k) * 100.0, 0, 6000), 2.0, 10.0, 0, null)
	_cb.missiles.step(DT)   # same frame: must not reset the quota
	_cb.explode(Vector3(0, 0, 7000), 2.0, 10.0, 0, null)
	_check("explosions_per_tick is a hard cap across step in one frame", _booms.size() == before + per, "booms +%d" % (_booms.size() - before))


## The view writes its own interpolated places every drawn frame; interpolated once more by the engine, a new
## missile flashed across the whole screen for a frame.
func _test_view_interpolation() -> void:
	await _fresh()
	var shooter := _box(_grid(2, 2, 2, Blocks.HULL), Vector3(0, 500, 0), Vector3.ZERO, true)
	_cb.launch_missile(Weapons.get_def("missile_s"), shooter.global_position, Vector3.UP, Vector3.ZERO, 0, shooter, null, 1.0)
	var drawn := _cb.get_node("MissileView").find_children("*", "MultiMeshInstance3D", false, false)
	_check("missile meshes are not interpolated a second time",
		drawn.size() == 3 and drawn.all(func(n: Node) -> bool: return n.physics_interpolation_mode == Node.PHYSICS_INTERPOLATION_MODE_OFF),
		"%d meshes" % drawn.size())


func _test_step_time() -> void:
	await _fresh()
	var far := _box(_grid(8, 8, 8, Blocks.HULL), Vector3(0, 0, -20000), Vector3.ZERO, true)
	var shooters: Array[VoxelBody] = []
	for k in 4:
		shooters.append(_box(_grid(2, 2, 2, Blocks.HULL), Vector3(float(k) * 30.0, 800, 0), Vector3.ZERO, true))
	var cruiser := Ship.new()
	_holder.add_child(cruiser)
	cruiser.setup_ship(Blueprints.pirate(), 1)
	cruiser.global_position = Vector3(0, -3000, 0)
	cruiser.freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
	cruiser.freeze = true
	await _ticks(3)
	var def := _def("missile_s")
	def.lifetime_s = 100.0
	var n := 0
	for k in 48:
		var shooter := shooters[k % 4]
		var tg: VoxelBody = far if k % 2 == 0 else null
		var dir := Vector3(sin(float(k)), 0.0, -cos(float(k) * 0.3)).normalized()
		if _cb.launch_missile(def, shooter.global_position, dir, Vector3.ZERO, 0, shooter, tg, 1.0) >= 0:
			n += 1
	var times: Array[float] = []
	for tick in 120:
		var t0 := Time.get_ticks_usec()
		_cb.missiles.step(DT)
		times.append(float(Time.get_ticks_usec() - t0) / 1000.0)
	times.sort()
	var p50 := times[times.size() / 2]
	var p95 := times[int(float(times.size()) * 0.95)]
	print("STEP48 missiles %d in flight: p50 %.3f ms  p95 %.3f ms  max %.3f ms  (budget 0.4)" % [_cb.missile_count(), p50, p95, times[times.size() - 1]])
	_check("48 missiles are in flight for the step-time run", n == 48 and _cb.missile_count() == 48, "n %d count %d" % [n, _cb.missile_count()])
	_check("48 missiles step well inside the 0.4 ms budget (x2.5 slack for a shared box)", p95 < TimingCalib.limit(1.0), "p95 %.3f ms" % p95)
