extends SceneTree
## K1 kinetic projectiles (docs/plan-combat-2.md): travel time, no tunnelling, pierce line and knock-off
## split, impulse, shields (fake bubble), teams, cap, spread, shooter velocity, PD/flak fuse, rendering, step time.
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_kinetic.gd

const TimingCalib := preload("res://tests/timing_calib.gd")
const DT := 1.0 / 60.0

var _failed := 0
var _holder: Node3D
var _cb: Combat


## Test double of a bubble: a sphere that soaks KINETIC at x0.5 and passes the overflow on when it breaks.
class FakeShield extends ShieldSystem:
	var cap := 100.0
	var radius := 20.0

	func is_up() -> bool:
		return cap > 0.0

	func contains(world_p: Vector3) -> bool:
		return body != null and world_p.distance_to(body.global_position) < radius

	func absorb(amount: float, _dtype: int, _world_pos: Vector3) -> float:
		var take := amount * 0.5
		if take <= cap:
			cap -= take
			return 0.0
		var left := (take - cap) / 0.5
		cap = 0.0
		return left

	func query(from: Vector3, to: Vector3, _team: int) -> Dictionary:
		if not is_up() or body == null:
			return {}
		var t := CombatMath.segment_ellipsoid(from, to, body.global_position, Basis.IDENTITY, Vector3(radius, radius, radius))
		if t < 0.0:
			return {}
		return {"shield": self, "t": t, "pos": from.lerp(to, t)}


## Test double of the missile pool: fixed missiles, records damage.
class FakeMissiles extends MissilePool:
	var items: Dictionary = {}   # id -> [pos, vel]
	var damaged: Array = []

	func hostile(_team: int, origin: Vector3, range_m: float) -> PackedInt32Array:
		var out := PackedInt32Array()
		for k: Variant in items.keys():
			if ((items[k] as Array)[0] as Vector3).distance_to(origin) <= range_m:
				out.append(k as int)
		return out

	func has(id: int) -> bool:
		return items.has(id)

	func pos(id: int) -> Vector3:
		return (items[id] as Array)[0] as Vector3

	func vel(id: int) -> Vector3:
		return (items[id] as Array)[1] as Vector3

	func damage(id: int, amount: float) -> void:
		damaged.append([id, amount])

	func count() -> int:
		return items.size()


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
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder
	_cb = Combat.new()
	_holder.add_child(_cb)
	await _test_travel_time()
	await _test_no_tunnelling()
	await _test_rail_line_and_split()
	await _test_impulse()
	await _test_shield()
	await _test_teams()
	await _test_own_debris()
	await _test_shield_vs_ships()
	_test_cap()
	await _test_shooter_and_spread()
	await _test_vs_ships()
	_test_fuse()
	_test_rendering()
	await _test_step_budget()
	_holder.queue_free()
	VoxelBody.async_meshing = true
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers -----------------------------------------------------------------------------------

func _box_grid(sx: int, sy: int, sz: int, id := Blocks.HULL) -> VoxelGrid:
	var g := VoxelGrid.new(sx, sy, sz)
	for z in sz:
		for y in sy:
			for x in sx:
				g.set_at(x, y, z, id)
	return g


## A dynamic body (no gravity in this project) with its grid centre at `centre`.
func _body_at(g: VoxelGrid, centre: Vector3, vs := 1.0) -> VoxelBody:
	var b := VoxelBody.new()
	b.setup(g, vs, false)
	_holder.add_child(b)
	b.global_position = centre - (b.origin_offset + Vector3(g.sx, g.sy, g.sz) * 0.5 * vs)
	return b


func _settle() -> void:
	for k in 3:
		await physics_frame


func _ship_at(centre: Vector3, team: int) -> Ship:
	var s := Ship.new()
	_holder.add_child(s)
	s.setup_ship(Blueprints.pirate(), team)
	s.global_position = centre - (s.com_world() - s.global_position)
	return s


func _free(nodes: Array) -> void:
	for n: Variant in nodes:
		if is_instance_valid(n):
			(n as Node).queue_free()


func _cannon() -> WeaponDef:
	return Weapons.get_def("cannon_s")


## A copy of `d` that lives long and never spreads (budget and cap tests).
func _long(d: WeaponDef) -> WeaponDef:
	var c := d.duplicate() as WeaponDef
	c.lifetime_s = 100.0
	c.range_m = 1.0e6
	c.spread_deg = 0.0
	return c


# --- tests -------------------------------------------------------------------------------------

func _test_travel_time() -> void:
	var plate := _body_at(_box_grid(9, 9, 1), Vector3(0, 0, -300))
	await _settle()
	var hits: Array = []
	var tick := [0]
	var on_hit := func(_s: Node, t: VoxelBody, _l: int, _a: float, p: Vector3) -> void: hits.append([tick[0], t, p])
	_cb.hit_landed.connect(on_hit)
	var def := _cannon()
	def = def.duplicate() as WeaponDef
	def.spread_deg = 0.0
	var pool := _cb.projectiles
	pool.fire(def, Vector3.ZERO, Vector3(0, 0, -650), 0, null, 1.0)
	for k in 60:
		tick[0] = k + 1
		pool.step(DT)
		if not hits.is_empty():
			break
	_cb.hit_landed.disconnect(on_hit)
	var t_hit := float((hits[0] as Array)[0] as int) * DT if not hits.is_empty() else -1.0
	_check("650 m/s round at 300 m arrives after 0.46 s +- 1 tick", not hits.is_empty() and absf(t_hit - 0.4615) <= DT + 1e-4,
		"t %.4f hits %d" % [t_hit, hits.size()])
	_check("the round hit the plate face, and is gone", not hits.is_empty() and absf(((hits[0] as Array)[2] as Vector3).z + 300.0) < 1.5 and pool.count() == 0,
		"hits %s count %d" % [hits, pool.count()])
	# The same through the real physics loop (Combat steps the pool itself).
	var n_real := 0
	var seen := [false]
	var on2 := func(_s: Node, _t: VoxelBody, _l: int, _a: float, _p: Vector3) -> void: seen[0] = true
	_cb.hit_landed.connect(on2)
	_cb.fire_projectile(def, Vector3(3, 3, 0), Vector3(0, 0, -650), 0, null, 1.0)
	while not (seen[0] as bool) and n_real < 80:
		await physics_frame
		n_real += 1
	_cb.hit_landed.disconnect(on2)
	_check("the same through Combat's physics tick (26 to 30 ticks)", (seen[0] as bool) and n_real >= 26 and n_real <= 30, "ticks %d seen %s" % [n_real, seen])
	_free([plate])


func _test_no_tunnelling() -> void:
	var plate := _body_at(_box_grid(9, 9, 1), Vector3(0, 0, -500))
	await _settle()
	var pool := _cb.projectiles
	var hits := [0]
	var on_hit := func(_s: Node, _t: VoxelBody, _l: int, _a: float, _p: Vector3) -> void: hits[0] += 1
	_cb.hit_landed.connect(on_hit)
	var def := _cannon().duplicate() as WeaponDef
	def.spread_deg = 0.0
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var shots := 60
	for s in shots:
		# Start 20..120 m in front so the plate lies at a random point inside a 33 m step.
		var z0 := -500.0 + rng.randf_range(20.0, 120.0)
		var from := Vector3(rng.randf_range(-3.5, 3.5), rng.randf_range(-3.5, 3.5), z0)
		pool.fire(def, from, Vector3(0, 0, -2000), 0, null, 1.0)
		for k in 20:
			pool.step(DT)
			if pool.count() == 0:
				break
		pool.clear()
	_cb.hit_landed.disconnect(on_hit)
	_check("no tunnelling: %d of %d 2000 m/s rounds hit a 1-cell plate" % [hits[0], shots], (hits[0] as int) == shots, "hits %d" % hits[0])
	_free([plate])


func _test_rail_line_and_split() -> void:
	var rail := Weapons.get_def("rail_l").duplicate() as WeaponDef
	rail.spread_deg = 0.0
	# Two 5x5x5 blobs joined by a 1-cell neck of length 4 along x.
	var g := VoxelGrid.new(14, 5, 5)
	for z in 5:
		for y in 5:
			for x in 5:
				g.set_at(x, y, z, Blocks.HULL)
				g.set_at(x + 9, y, z, Blocks.HULL)
	for x in range(5, 9):
		g.set_at(x, 2, 2, Blocks.HULL)
	var body := _body_at(g, Vector3(0, 0, -400))
	await _settle()
	var n0 := g.count
	var centre_y := body.to_global(body.origin_offset + Vector3(0, 2.5, 2.5)).y
	var centre_z := body.to_global(body.origin_offset + Vector3(0, 2.5, 2.5)).z
	var x_face := body.to_global(body.origin_offset).x
	var pool := _cb.projectiles
	pool.fire(rail, Vector3(x_face - 100.0, centre_y, centre_z), Vector3(2000, 0, 0), 0, null, 1.0)
	for k in 10:
		pool.step(DT)
	var pieces_before := 1
	await _settle()
	var bodies := 0
	for c in _holder.get_children():
		if c is VoxelBody and (c as VoxelBody).grid != null and (c as VoxelBody).grid.count > 0:
			bodies += 1
	var corridor_open := true
	for x in range(5, 9):
		if g.get_at(x, 2, 2) != 0:
			corridor_open = false
	_check("rail: a line through the thin neck is removed", corridor_open and g.count < n0, "count %d of %d" % [g.count, n0])
	_check("rail: the thin-necked body splits into two", bodies >= pieces_before + 1, "bodies %d" % bodies)
	_free([body])
	for c in _holder.get_children():
		if c is VoxelBody:
			c.queue_free()
	await physics_frame
	# Cap of the line: a 40-long bar loses at most kinetic_dda_max_cells in a line (plus the entry sphere).
	var bar_g := _box_grid(40, 5, 5)
	var bar := _body_at(bar_g, Vector3(0, 0, -400))
	await _settle()
	var c0 := bar_g.count
	var bx := bar.to_global(bar.origin_offset).x
	var bc := bar.to_global(bar.origin_offset + Vector3(0, 2.5, 2.5))
	pool.fire(rail, Vector3(bx - 100.0, bc.y, bc.z), Vector3(2000, 0, 0), 0, null, 1.0)
	for k in 10:
		pool.step(DT)
	var lost := c0 - bar_g.count
	var far_intact := bar_g.get_at(36, 2, 2) == Blocks.HULL
	_check("rail: the line stops at %d cells (lost %d incl. the entry sphere), far end intact" % [Tuning.g().kinetic_dda_max_cells, lost],
		lost >= 20 and lost <= Tuning.g().kinetic_dda_max_cells + 14 and far_intact, "lost %d far_intact %s" % [lost, far_intact])
	_free([bar])
	await physics_frame


func _test_impulse() -> void:
	var g := _box_grid(11, 11, 11)
	var body := _body_at(g, Vector3(0, 0, -200))
	await _settle()
	var mass := body.mass
	var def := _cannon().duplicate() as WeaponDef
	def.spread_deg = 0.0
	var v0 := body.linear_velocity
	var pool := _cb.projectiles
	pool.fire(def, Vector3(0, 0, 0), Vector3(0, 0, -650), 0, null, 1.0)
	for k in 40:
		pool.step(DT)
		if pool.count() == 0:
			break
	await physics_frame
	var dv := (body.linear_velocity - v0).length()
	var expect := def.impulse * Tuning.g().kinetic_impulse_mult / mass
	_check("impulse changes the target's velocity by impulse/mass +- 5 %", expect > 0.0 and absf(dv - expect) <= 0.05 * expect,
		"dv %.4f expected %.4f (mass %.1f)" % [dv, expect, mass])
	_free([body])
	await physics_frame


func _test_shield() -> void:
	var def := _cannon().duplicate() as WeaponDef
	def.spread_deg = 0.0
	var pool := _cb.projectiles
	var old_query := pool.shield_query
	var results: Array = []
	for cap: float in [1000.0, 10.0, -1.0]:
		var g := _box_grid(9, 9, 9, Blocks.ARMOR_T)
		var body := _body_at(g, Vector3(0, 0, -150))
		await _settle()
		var fake: FakeShield = null
		if cap >= 0.0:
			fake = FakeShield.new()
			fake.body = body
			fake.cap = cap
			body.shield = fake
			pool.shield_query = fake.query
		else:
			pool.shield_query = old_query
		var hp0 := g.hp.duplicate()
		pool.fire(def, Vector3.ZERO, Vector3(0, 0, -650), 0, null, 1.0)
		for k in 40:
			pool.step(DT)
			if pool.count() == 0:
				break
		var lost := 0.0
		for i in g.hp.size():
			lost += hp0[i] - g.hp[i]
		results.append([lost, fake.cap if fake != null else -1.0, pool.count()])
		if fake != null:
			fake.free()
		body.shield = null
		_free([body])
		await physics_frame
	pool.shield_query = old_query
	var soaked := results[0] as Array
	var broken := results[1] as Array
	var bare := results[2] as Array
	_check("shield stops a round: hull untouched, capacity drops by amount x 0.5", is_zero_approx(soaked[0] as float) and absf((soaked[1] as float) - 970.0) < 1e-3 and (soaked[2] as int) == 0,
		"%s" % [soaked])
	_check("a breaking shield passes the overflow: hull hurt, less than a bare hit", (broken[0] as float) > 0.0 and (broken[0] as float) < (bare[0] as float) and is_zero_approx(broken[1] as float),
		"broken %s bare %s" % [broken, bare])


func _test_teams() -> void:
	var def := _cannon().duplicate() as WeaponDef
	def.spread_deg = 0.0
	var pool := _cb.projectiles
	var friend := _ship_at(Vector3(0, 0, -150), 1)
	var foe_plate := _body_at(_box_grid(9, 9, 1), Vector3(0, 0, -300))
	await _settle()
	var hp0 := friend.grid.hp.duplicate()
	var foe_hp0 := foe_plate.grid.hp.duplicate()
	pool.fire(def, Vector3.ZERO, Vector3(0, 0, -650), 1, null, 1.0)
	for k in 60:
		pool.step(DT)
		if pool.count() == 0:
			break
	_check("same team takes no damage", friend.grid.hp == hp0)
	_check("a round passes a friendly ship and hits the enemy behind it", foe_plate.grid.hp != foe_hp0, "enemy untouched")
	pool.fire(def, Vector3.ZERO, Vector3(0, 0, -650), 0, null, 1.0)
	for k in 60:
		pool.step(DT)
		if pool.count() == 0:
			break
	_check("another team's round hurts the ship", friend.grid.hp != hp0)
	_free([friend, foe_plate])
	await physics_frame


## A non-ship shooter (station turret): its own torn-off pieces in front must not eat the round.
func _test_own_debris() -> void:
	var def := _cannon().duplicate() as WeaponDef
	def.spread_deg = 0.0
	var pool := _cb.projectiles
	var shooter := _body_at(_box_grid(3, 3, 3), Vector3(0, 0, 0))
	var debris := _body_at(_box_grid(5, 5, 1), Vector3(0, 0, -20))
	debris.source_body = shooter
	var foe := _body_at(_box_grid(9, 9, 1), Vector3(0, 0, -60))
	await _settle()
	var d0 := debris.grid.hp.duplicate()
	var f0 := foe.grid.hp.duplicate()
	pool.fire(def, Vector3(0, 0, -3), Vector3(0, 0, -650), -1, shooter, 1.0)
	for k in 40:
		pool.step(DT)
		if pool.count() == 0:
			break
	_check("shooter's own debris is passed through", debris.grid.hp == d0)
	_check("the hostile behind own debris is hit", foe.grid.hp != f0, "foe untouched")
	_free([shooter, debris, foe])
	await physics_frame


## vs_ships also scales what a ship's bubble takes (the voxel path already did).
func _test_shield_vs_ships() -> void:
	var def := Weapons.get_def("pd_s").duplicate() as WeaponDef
	def.spread_deg = 0.0
	def.prox_m = 0.0
	var pool := _cb.projectiles
	var old_query := pool.shield_query
	var ship := _ship_at(Vector3(0, 0, -150), 1)
	await _settle()
	var fake := FakeShield.new()
	fake.body = ship
	fake.cap = 1000.0
	fake.radius = 40.0
	ship.shield = fake
	pool.shield_query = fake.query
	pool.fire(def, Vector3.ZERO, Vector3(0, 0, -650), 0, null, 1.0)
	for k in 40:
		pool.step(DT)
		if pool.count() == 0:
			break
	var expect := 1000.0 - def.amount * def.vs_ships * 0.5
	_check("vs_ships scales a ship's bubble too", absf(fake.cap - expect) < 1e-3, "cap %.2f expected %.2f" % [fake.cap, expect])
	pool.shield_query = old_query
	ship.shield = null
	fake.free()
	_free([ship])
	await physics_frame


func _test_cap() -> void:
	var pool := ProjectilePool.new()
	var def := _long(_cannon())
	var cap := Tuning.g().proj_max
	var ids: Array[int] = []
	for k in cap:
		ids.append(pool.fire(def, Vector3(k, 0, 0), Vector3(0, 0, -650), 0, null, 1.0))
	_check("pool holds %d shots at the cap" % cap, pool.count() == cap)
	var extra := pool.fire(def, Vector3(0, 50, 0), Vector3(0, 0, -650), 0, null, 1.0)
	_check("the %dst shot recycles the oldest" % (cap + 1), pool.count() == cap and not pool.has(ids[0]) and pool.has(ids[1]) and pool.has(extra),
		"count %d first alive %s" % [pool.count(), pool.has(ids[0])])
	# Per shooter: recycling takes the shooter's own oldest shot first.
	var pool2 := ProjectilePool.new()
	var mine := VoxelBody.new()
	mine.setup(_box_grid(2, 2, 2), 1.0, false)
	_holder.add_child(mine)
	var first_other := pool2.fire(def, Vector3.ZERO, Vector3(0, 0, -650), 0, null, 1.0)
	var first_mine := pool2.fire(def, Vector3.ZERO, Vector3(0, 0, -650), 0, mine, 1.0)
	for k in cap - 2:
		pool2.fire(def, Vector3.ZERO, Vector3(0, 0, -650), 0, null, 1.0)
	pool2.fire(def, Vector3.ZERO, Vector3(0, 0, -650), 0, mine, 1.0)
	_check("over the cap the shooter's oldest goes first", pool2.count() == cap and not pool2.has(first_mine) and pool2.has(first_other),
		"count %d" % pool2.count())
	mine.queue_free()
	# Life: a shot disappears after its lifetime.
	var pool3 := ProjectilePool.new()
	var d3 := _cannon().duplicate() as WeaponDef
	d3.spread_deg = 0.0
	pool3.fire(d3, Vector3(0, 900, 0), Vector3(0, 0, -650), 0, null, 1.0)
	var ticks := 0
	while pool3.count() > 0 and ticks < 200:
		pool3.step(DT)
		ticks += 1
	_check("a shot expires after min(lifetime, range / speed)", ticks >= 45 and ticks <= 50, "ticks %d" % ticks)


func _test_shooter_and_spread() -> void:
	var pool := _cb.projectiles
	var def := _long(_cannon())
	var shooter := VoxelBody.new()
	shooter.setup(_box_grid(9, 9, 9), 1.0, false)
	_holder.add_child(shooter)
	shooter.global_position = Vector3(0, 2000, 0)
	await _settle()
	shooter.linear_velocity = Vector3(0, 0, -100)
	var id := pool.fire(def, shooter.global_position, Vector3(0, 0, -650), 0, shooter, 1.0)
	_check("the shot inherits the shooter's velocity", pool.velocity_of(id).is_equal_approx(Vector3(0, 0, -750)), "v %s" % pool.velocity_of(id))
	var hp0 := shooter.grid.hp.duplicate()
	for k in 5:
		pool.step(DT)
	_check("a shot from inside its shooter does not hit it", shooter.grid.hp == hp0 and pool.has(id))
	pool.clear()
	shooter.linear_velocity = Vector3.ZERO
	var d2 := def.duplicate() as WeaponDef
	d2.spread_deg = 2.0
	pool.rng.seed = 5
	var worst := 0.0
	var spread_seen := 0.0
	for k in 300:
		var sid := pool.fire(d2, Vector3(0, 5000, 0), Vector3(0, 0, -650), 0, null, 1.0)
		var ang := rad_to_deg(pool.velocity_of(sid).angle_to(Vector3(0, 0, -650)))
		worst = maxf(worst, ang)
		spread_seen = maxf(spread_seen, ang)
		pool.clear()
	_check("spread stays inside the cone and is used", worst <= 2.0 + 1e-3 and spread_seen > 1.0, "worst %.3f deg" % worst)
	var d0 := def.duplicate() as WeaponDef
	d0.spread_deg = 0.0
	var sid0 := pool.fire(d0, Vector3(0, 5000, 0), Vector3(0, 0, -650), 0, null, 1.0)
	_check("no spread: exact aim", pool.velocity_of(sid0).is_equal_approx(Vector3(0, 0, -650)))
	pool.clear()
	_free([shooter])
	await physics_frame


func _test_vs_ships() -> void:
	var pd := Weapons.get_def("pd_s").duplicate() as WeaponDef
	pd.spread_deg = 0.0
	var pool := _cb.projectiles
	var amounts: Array[float] = []
	var on_hit := func(_s: Node, _t: VoxelBody, _l: int, a: float, _p: Vector3) -> void: amounts.append(a)
	_cb.hit_landed.connect(on_hit)
	var plain := _body_at(_box_grid(9, 9, 9), Vector3(0, 0, -100))
	var ship := _ship_at(Vector3(0, 0, -100), 1)
	plain.global_position = Vector3(400, 0, -100)
	ship.global_position = Vector3(0, 0, -100) - (ship.com_world() - ship.global_position)
	await _settle()
	pool.fire(pd, Vector3(400, 0, 0), Vector3(0, 0, -900), 0, null, 1.0)
	for k in 20:
		pool.step(DT)
	pool.fire(pd, Vector3(0, 0, 0), Vector3(0, 0, -900), 0, null, 1.0)
	for k in 20:
		pool.step(DT)
	_cb.hit_landed.disconnect(on_hit)
	_check("PD does x0.25 against ships, full against other bodies", amounts.size() == 2 and absf(amounts[0] - pd.amount) < 1e-3 and absf(amounts[1] - pd.amount * 0.25) < 1e-3,
		"amounts %s" % [amounts])
	_free([plain, ship])
	await physics_frame


func _test_fuse() -> void:
	var fake := FakeMissiles.new()
	var old := _cb.missiles
	_cb.missiles = fake
	var pool := _cb.projectiles
	pool.clear()
	var pd := Weapons.get_def("pd_s").duplicate() as WeaponDef
	pd.spread_deg = 0.0
	# A missile crossing 1.5 m beside the round's path: fuse, damage once.
	fake.items = {1: [Vector3(1.5, 0, -300), Vector3(0, 0, 200)]}
	pool.fire(pd, Vector3.ZERO, Vector3(0, 0, -900), 0, null, 1.0)
	for k in 30:
		pool.step(DT)
	_check("PD fuse: a close pass damages the missile once and the round is spent", fake.damaged.size() == 1 and ((fake.damaged[0] as Array)[0] as int) == 1
		and absf(((fake.damaged[0] as Array)[1] as float) - pd.amount) < 1e-3 and pool.count() == 0, "damaged %s count %d" % [fake.damaged, pool.count()])
	fake.damaged.clear()
	fake.items = {1: [Vector3(12.0, 0, -300), Vector3(0, 0, 200)]}
	pool.fire(pd, Vector3.ZERO, Vector3(0, 0, -900), 0, null, 1.0)
	for k in 30:
		pool.step(DT)
	_check("PD fuse: a miss by 12 m does nothing", fake.damaged.is_empty())
	fake.damaged.clear()
	pool.clear()
	var flak := Weapons.get_def("flak_m").duplicate() as WeaponDef
	flak.spread_deg = 0.0
	flak.range_m = 1.0e5
	fake.items = {1: [Vector3(3.0, 0, -300), Vector3(0, 0, 200)], 2: [Vector3(-2.0, 3.0, -300), Vector3(0, 0, 200)], 3: [Vector3(40.0, 0, -300), Vector3(0, 0, 200)]}
	var burst: Array = []
	var on_exp := func(p: Vector3, r: float) -> void: burst.append([p, r])
	_cb.exploded.connect(on_exp)
	pool.fire(flak, Vector3.ZERO, Vector3(0, 0, -700), 0, null, 1.0)
	for k in 30:
		pool.step(DT)
	_cb.exploded.disconnect(on_exp)
	var hit_ids: Array = []
	for d: Variant in fake.damaged:
		hit_ids.append((d as Array)[0])
	hit_ids.sort()
	_check("flak airburst: both missiles inside the burst take damage, the far one does not", hit_ids == [1, 2] and burst.size() == 1,
		"damaged %s bursts %d" % [hit_ids, burst.size()])
	_cb.missiles = old
	pool.clear()


func _test_rendering() -> void:
	var pool := _cb.projectiles
	pool.clear()
	var tracer := _long(_cannon())
	var slug := _long(Weapons.get_def("rail_l"))
	for k in 3:
		pool.fire(tracer, Vector3(k, 3000, 0), Vector3(0, 0, -650), 0, null, 1.0)
	for k in 2:
		pool.fire(slug, Vector3(k, 3100, 0), Vector3(0, 0, -2000), 0, null, 1.0)
	pool.render(1.0)
	var view := _cb.get_node_or_null("ProjectileView")
	var counts := {}
	if view != null:
		for c in view.get_children():
			counts[c.name] = ((c as MultiMeshInstance3D).multimesh).visible_instance_count
	_check("one MultiMesh per visual: 3 tracers, 2 slugs", view != null and (counts.get("tracer", -1) as int) == 3 and (counts.get("slug", -1) as int) == 2 and (counts.get("flak", -1) as int) == 0,
		"counts %s" % [counts])
	pool.clear()
	pool.render(1.0)
	_check("the instance count follows the pool", ((view.get_node("tracer") as MultiMeshInstance3D).multimesh).visible_instance_count == 0)


func _test_step_budget() -> void:
	var pool := _cb.projectiles
	pool.clear()
	# A few bodies near the lanes so rays have something to test against, shots that never reach them.
	var bodies: Array = []
	for k in 5:
		bodies.append(_body_at(_box_grid(9, 5, 9), Vector3(-400 + k * 200, 300, 0)))
	await _settle()
	var def := _long(_cannon())
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	var n := 250
	for k in n:
		var p := Vector3(rng.randf_range(-300, 300), rng.randf_range(-50, 50), rng.randf_range(-300, 300))
		var d := Vector3(rng.randf_range(-1, 1), rng.randf_range(-0.2, 0.2), rng.randf_range(-1, 1)).normalized()
		pool.fire(def, p, d * 650.0, 0, null, 1.0)
	var times: Array[float] = []
	for k in 90:
		pool.step(DT)
		times.append(float(pool.last_step_us) * 0.001)
	times = times.slice(5)
	times.sort()
	var mean := 0.0
	for t in times:
		mean += t
	mean /= float(times.size())
	var p95 := times[int(float(times.size()) * 0.95)]
	var r0 := Time.get_ticks_usec()
	for k in 30:
		pool.render(0.5)
	var render_ms := float(Time.get_ticks_usec() - r0) * 0.001 / 30.0
	print("BUDGET projectile step at %d in flight (empty lanes, shield query on): mean %.3f ms, p95 %.3f ms (budget 1.2); render %.3f ms" % [pool.count(), mean, p95, render_ms])
	_check("%d shots still in flight after the run" % n, pool.count() == n, "count %d" % pool.count())
	_check("step time at 250 in flight within the 1.2 ms budget (mean)", mean <= TimingCalib.limit(1.2), "mean %.3f ms (limit %.3f)" % [mean, TimingCalib.limit(1.2)])
	pool.clear()
	_free(bodies)
	await physics_frame
