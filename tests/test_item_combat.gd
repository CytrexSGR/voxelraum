extends SceneTree
## Combat reads items (docs/design-items.md, section 5.3): turrets, launchers, the hand lasers, shields, thrust and the
## strength estimate use the numbers of the item on the part. Damage is read from `Combat.hit_landed` in a small arena.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_item_combat.gd

const DT := 1.0 / 60.0
const TOUGH := 1.0e4   # hit points of the target's cells as a multiple of the block's: no hole is ever bored

var _failed := 0
var _holder: Node3D
var _combat: Combat
var _hits: Array = []   # [tick, amount] of the shooter under test
var _shooter: VoxelBody
var _tick := 0


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


## Within 2 %.
func _near(name: String, got: float, want: float) -> void:
	var close := absf(got - want) <= 0.02 * absf(want)
	_check(name + (" (got %.3f, want %.3f)" % [got, want] if close else ""), close, "got %.4f, want %.4f" % [got, want])


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _run() -> void:
	await process_frame
	InputSetup.install()
	VoxelBody.async_meshing = false
	_test_defs()
	_test_slots()
	_test_strength()
	await _test_shield()
	await _test_thrust()
	await _test_mount_turn()
	await _test_turret_beam()
	await _test_turret_cannon()
	await _test_hand_laser()
	await _test_mining()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers -------------------------------------------------------------------------------------------

func _arena() -> void:
	Rand.seed_all(7)
	_holder = Node3D.new()
	root.add_child(_holder)
	_combat = Combat.new()
	_holder.add_child(_combat)
	_combat.hit_landed.connect(_on_hit)
	_hits.clear()
	_tick = 0


func _on_hit(source: Node, _target: VoxelBody, _layer: int, amount: float, _pos: Vector3) -> void:
	if source == _shooter:
		_hits.append([_tick, amount])


func _clear() -> void:
	_holder.free()
	_shooter = null
	await physics_frame


func _wait(ticks: int) -> void:
	for i in ticks:
		await physics_frame
		_tick += 1


func _total() -> float:
	var out := 0.0
	for h: Array in _hits:
		out += h[1] as float
	return out


## A hull plate with a core and one module on top at (4, 1, 4).
func _platform_grid(id: int) -> VoxelGrid:
	var g := VoxelGrid.new(9, 9, 9)
	for z in 9:
		for x in 9:
			g.set_at(x, 0, z, Blocks.HULL)
	g.set_at(4, 0, 4, Blocks.CORE)
	Modules.stamp(g, Vector3i(4, 1, 4), id, 0)
	return g


func _platform(id: int, item := "") -> VoxelBody:
	var g := _platform_grid(id)
	if item != "":
		g.items[Vector3i(4, 1, 4)] = item
	var b := VoxelBody.new()
	_holder.add_child(b)
	b.freeze = true
	b.setup(g, 0.5, true)
	b.anchor = g.first_of(Blocks.CORE)
	return b


func _turrets(b: VoxelBody) -> TurretSystem:
	MountSystem.attach(b)
	var ts := TurretSystem.new()
	ts.owner_body = b
	ts.team = 0
	b.add_child(ts)
	ts.rescan()
	return ts


## A solid block of heavy armour that fights for team 1, `dist` metres ahead and a little above the shooter.
func _target(dist: float) -> Ship:
	var g := VoxelGrid.new(15, 15, 9)
	for z in 9:
		for y in 15:
			for x in 15:
				g.set_at(x, y, z, Blocks.ARMOR_T)
	g.set_at(7, 7, 7, Blocks.CORE)
	g.set_at(7, 7, 8, Blocks.THRUSTER)
	var s := Fleet.spawn(_holder, _bp(g), 1, "shipwrights", Transform3D(Basis.IDENTITY, Vector3(0.0, 0.0, -dist)))
	s.freeze = true
	s.turret_mode = TurretSystem.Mode.HOLD
	for i in s.grid.hp.size():
		s.grid.hp[i] *= TOUGH
	s.global_position += Vector3(0.0, 4.0, 0.0) - (s.com_world() - Vector3(0.0, 0.0, s.com_world().z))
	s.reset_physics_interpolation()
	return s


## The player-side ship with one module on a bar of hull; `item` on it.
func _gun_ship(id: int, item := "") -> Ship:
	var g := _platform_grid(id)
	g.set_at(4, 0, 8, Blocks.THRUSTER)
	if item != "":
		g.items[Vector3i(4, 1, 4)] = item
	var s := Fleet.spawn(_holder, _bp(g), 0, "player", Transform3D.IDENTITY)
	s.freeze = true
	return s


func _bp(g: VoxelGrid) -> Dictionary:
	return {"grid": g, "voxel_size": 0.5, "cockpit": Vector3(4.0, 2.0, 2.0)}


# --- defs ----------------------------------------------------------------------------------------------

func _test_defs() -> void:
	var g := _platform_grid(Blocks.CANNON_M)
	var i := g.index(4, 1, 4)
	var base := Weapons.for_block(Blocks.CANNON_M)
	_check("without an item the anchor has the block's def itself", Weapons.for_anchor(g, i) == base)
	var id := Items.make_id("cannon_m", 4, "heavy")
	g.items[Vector3i(4, 1, 4)] = id
	var d := Weapons.for_anchor(g, i)
	var mod := Items.derive(id)
	_check("with one a def of its own, one per item", d != base and d == Weapons.for_anchor(g, i) and d.id == base.id)
	_near("heavy purple cannon: pierce", d.pierce, base.pierce * mod.mult("pierce"))
	_near("heavy purple cannon: impulse (Breach)", d.impulse, base.impulse * 1.5)
	_near("heavy purple cannon: damage", Weapons.stat(d, "amount", 0), Weapons.stat(base, "amount", 0) * mod.mult("amount"))
	_check("the block's def is left alone", base.pierce == Weapons.get_def("cannon_m").pierce and base != d)
	var lg := _platform_grid(Blocks.MISSILE_M)
	var swarm := Items.make_id("missile_m", 4, "swarm")
	lg.items[Vector3i(4, 1, 4)] = swarm
	var md := Weapons.for_anchor(lg, i)
	var mb := Weapons.for_block(Blocks.MISSILE_M)
	_check("purple swarm launcher: more missiles", md.salvo == mb.salvo + int(Items.derive(swarm).add("salvo")) and md.salvo > mb.salvo)
	_near("and each weaker", md.amount, mb.amount * Items.derive(swarm).mult("amount"))
	var far := Items.make_id("missile_m", 1, "long")
	lg.items[Vector3i(4, 1, 4)] = far
	md = Weapons.for_anchor(lg, i)
	_near("long launcher: the missile flies as much longer as it reaches", md.lifetime_s, mb.lifetime_s * Items.derive(far).mult("range_m"))
	var mine := _platform_grid(Blocks.LASER_M)
	mine.items[Vector3i(4, 1, 4)] = Items.make_id("mining_laser", 2, "deep")
	_check("a mining laser is no better gun", Weapons.for_anchor(mine, i) == Weapons.for_block(Blocks.LASER_M))


func _test_slots() -> void:
	_arena()
	var id := Items.make_id("cannon_s", 3, "long")
	var s := _gun_ship(Blocks.CANNON_S, id)
	var mod := Items.derive(id)
	var base := Weapons.for_block(Blocks.CANNON_S)
	_near("a gun slot reaches as far as its item", s.weapons.max_range(1), base.range_m * mod.mult("range_m"))
	s.weapons.tick(DT)
	var lid := Items.make_id("missile_s", 3, "quick")
	var m := _gun_ship(Blocks.MISSILE_S, lid)
	m.weapons.rescan()
	_near("a quick launcher locks faster", m.weapons._lock_s, Weapons.for_block(Blocks.MISSILE_S).lock_s * Items.derive(lid).mult("lock_s"))
	_holder.free()


func _test_strength() -> void:
	_arena()
	var plain := _platform(Blocks.TURRET)
	var id := Items.make_id("laser_m", 4, "focus")
	var fitted := _platform(Blocks.TURRET, id)
	var a := Weapons.body_strength(plain)
	var b := Weapons.body_strength(fitted)
	_near("body strength counts the item's dps", b["dps"] as float, (a["dps"] as float) * Items.derive(id).mult("amount"))
	_near("and its turret value", b["turret_eq"] as float, (a["turret_eq"] as float) * Items.derive(id).mult("amount"))
	var sid := Items.make_id("shield_m", 2, "deep")
	a = Weapons.body_strength(_platform(Blocks.SHIELD_M))
	b = Weapons.body_strength(_platform(Blocks.SHIELD_M, sid))
	_near("body strength counts the item's shield", b["shield"] as float, (a["shield"] as float) * Items.derive(sid).mult("capacity"))
	_holder.free()


func _test_shield() -> void:
	_arena()
	var id := Items.make_id("shield_m", 3, "quick")
	var mod := Items.derive(id)
	var a := ShieldSystem.attach(_platform(Blocks.SHIELD_M))
	var fb := _platform(Blocks.SHIELD_M)
	var b := ShieldSystem.attach(fb)
	fb.fit_item(Vector3i(4, 1, 4), id)
	_near("shield capacity of the item", b.capacity, a.capacity * mod.mult("capacity"))
	_near("shield regen of the item", b._regen, a._regen * mod.mult("regen"))
	_near("shield delay of the item", b._delay, a._delay * mod.mult("delay_s"))
	await _clear()


func _test_thrust() -> void:
	_arena()
	var id := Items.make_id("thruster_m", 3, "sprint")
	var g := _platform_grid(Blocks.THRUSTER_M)
	var s := Fleet.spawn(_holder, _bp(g), 0, "player", Transform3D.IDENTITY)
	var before := s.thrust_max()
	s.fit_item(Vector3i(4, 1, 4), id)
	_near("thrust of the item", s.thrust_max(), before * Items.derive(id).mult("thrust"))
	s.take_item(Vector3i(4, 1, 4))
	_check("taken off, the thrust is the block's again", s.thrust_max() == before)
	await _clear()


## A swift laser turns its barrel faster.
func _test_mount_turn() -> void:
	_arena()
	var id := Items.make_id("laser_m", 3, "swift")
	var yaws: Array[float] = []
	for item: String in ["", id]:
		var b := _platform(Blocks.TURRET, item)
		var ms := MountSystem.attach(b)
		var i := b.grid.index(4, 1, 4)
		ms.set_aim(i, Vector3(100.0, 2.0, 0.0))
		ms.advance(0.05)
		yaws.append(absf(ms.turn_deg(i).x))
		b.free()
	_near("turn rate of the item", yaws[1], yaws[0] * Items.derive(id).mult("turn_deg"))
	await _clear()


# --- arena ---------------------------------------------------------------------------------------------

## Damage a medium turret with `item` does to the armour block at `dist` in three seconds.
func _beam_damage(item: String, dist: float) -> float:
	_arena()
	var b := _platform(Blocks.TURRET, item)
	_shooter = b
	_turrets(b)
	_target(dist)
	await _wait(120)   # scan and turn onto it
	_hits.clear()
	await _wait(180)
	var out := _total()
	await _clear()
	return out


func _test_turret_beam() -> void:
	var id := Items.make_id("laser_m", 1, "long")
	var mod := Items.derive(id)
	var t := Tuning.g()
	var near: float = t.turret_range * 0.5
	var grey := await _beam_damage("", near)
	var green := await _beam_damage(id, near)
	var def := Weapons.for_block(Blocks.TURRET)
	_near("grey medium laser: nominal damage", grey, Weapons.stat(def, "amount", 0) * 3.0)
	_near("green long laser: derived damage", green, Weapons.stat(def, "amount", 0) * mod.mult("amount") * 3.0)
	# Between the grey reach and the long one (the target's face is 2 m in front of its middle).
	var far: float = t.turret_range * (1.0 + mod.mult("range_m")) * 0.5 + 2.0
	_check("grey does not reach past its range", await _beam_damage("", far) == 0.0)
	_check("the long laser does", await _beam_damage(id, far) > 0.0)


## [damage per hit, seconds between hits] of a medium cannon turret with `item`.
func _cannon_rate(item: String) -> Array[float]:
	_arena()
	var b := _platform(Blocks.CANNON_M, item)
	_shooter = b
	_turrets(b)
	_target(120.0)
	await _wait(150)
	_hits.clear()
	await _wait(900)
	var out: Array[float] = [0.0, 0.0]
	if _hits.size() > 2:
		out[0] = _total() / _hits.size()
		out[1] = ((_hits[-1][0] as int) - (_hits[0][0] as int)) * DT / (_hits.size() - 1)
	await _clear()
	return out


func _test_turret_cannon() -> void:
	var id := Items.make_id("cannon_m", 4, "heavy")
	var mod := Items.derive(id)
	var def := Weapons.for_block(Blocks.CANNON_M)
	var grey := await _cannon_rate("")
	var heavy := await _cannon_rate(id)
	_near("purple heavy cannon: damage per shot", heavy[0], Weapons.stat(def, "amount", 0) * mod.mult("amount"))
	_near("purple heavy cannon: seconds between shots", heavy[1], 1.0 / (Weapons.stat(def, "rate", 0) * mod.mult("rate")))
	var want := Weapons.dps(def, 0) * mod.mult("amount") * mod.mult("rate")
	_near("purple heavy cannon: derived damage per second", heavy[0] / maxf(heavy[1], 0.001), want)
	_near("grey medium cannon: nominal damage per second", grey[0] / maxf(grey[1], 0.001), Weapons.dps(def, 0))


## [damage in one second, cells touched] of the hand laser with `item` firing at the armour block at `dist`.
func _hand(item: String, mode: int, dist: float) -> Array[float]:
	_arena()
	var s := _gun_ship(Blocks.LASER_M, item)
	_shooter = s
	s.mode = mode as Ship.Mode
	var t := _target(dist)
	s.aim_point = t.com_world()
	s.cmd_fire = true
	await _wait(60)
	_hits.clear()
	await _wait(60)
	var touched := 0
	for i in t.grid.cells.size():
		if t.grid.cells[i] == Blocks.ARMOR_T and t.grid.hp[i] < Blocks.HP[Blocks.ARMOR_T] * TOUGH:
			touched += 1
	var out: Array[float] = [_total(), float(touched)]
	await _clear()
	return out


func _test_hand_laser() -> void:
	var id := Items.make_id("laser_s", 1, "long")
	var mod := Items.derive(id)
	var t := Tuning.g()
	var grey := await _hand("", Ship.Mode.COMBAT, 100.0)
	var green := await _hand(id, Ship.Mode.COMBAT, 100.0)
	_check("the grey hand laser hits", grey[0] > 0.0)
	_near("green long hand laser: derived damage", green[0], grey[0] * mod.mult("amount"))
	var far: float = t.combat_range * (1.0 + mod.mult("range_m")) * 0.5 + 2.0
	_check("grey hand laser stops at its range", (await _hand("", Ship.Mode.COMBAT, far))[0] == 0.0)
	_check("the long one reaches on", (await _hand(id, Ship.Mode.COMBAT, far))[0] > 0.0)
	var miner := Items.make_id("mining_laser", 3, "deep")
	_check("a mining laser changes nothing in combat", (await _hand(miner, Ship.Mode.COMBAT, 100.0))[0] == grey[0])


func _test_mining() -> void:
	var t := Tuning.g()
	var deep := Items.make_id("mining_laser", 3, "deep")
	var grey := await _hand("", Ship.Mode.MINING, 40.0)
	var got := await _hand(deep, Ship.Mode.MINING, 40.0)
	_check("the grey mining beam hits", grey[0] > 0.0)
	_near("deep mining laser: rate", got[0], grey[0] * Items.derive(deep).mult("mining"))
	var gun := Items.make_id("laser_s", 3, "focus")
	_check("a gun laser item changes nothing while mining", (await _hand(gun, Ship.Mode.MINING, 40.0))[0] == grey[0])
	var long := Items.make_id("mining_laser", 3, "long")
	var far: float = t.mining_range * (1.0 + Items.derive(long).mult("range_m")) * 0.5 + 2.0
	_check("grey mining beam stops at its range", (await _hand("", Ship.Mode.MINING, far))[0] == 0.0)
	_check("the long one reaches on", (await _hand(long, Ship.Mode.MINING, far))[0] > 0.0)
	var wide := Items.make_id("mining_laser", 4, "wide")
	var w := await _hand(wide, Ship.Mode.MINING, 40.0)
	_check("a wide mining beam cuts a wider hole", w[1] > grey[1], "%d cells, grey %d" % [int(w[1]), int(grey[1])])
