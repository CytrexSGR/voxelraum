extends SceneTree
## K2 turret target selection: the spatial index and the PD pick give the same answers as the plain scans they
## replaced. Run: tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_targeting_index.gd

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
	_test_grid_near()
	_test_pd_pick()
	_test_missile_snapshot()
	_test_pd_candidates_native()
	await _test_live_hostiles()
	await _test_battles()
	await _test_hit_routing()
	await _test_pd_rhythm()
	await _test_shield_list()
	_test_missile_hostile_order()
	print("failed: %d" % _failed)
	quit(1 if _failed > 0 else 0)


## `TargetIndex.near` = brute force over every entry, ascending order, for scattered and clustered sets and for radii
## from a few metres to the whole map.
func _test_grid_near() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	var bad := 0
	var queries := 0
	for n: int in [0, 1, 7, 40, 300]:
		for spread: float in [30.0, 900.0, 6000.0]:
			var p := PackedVector3Array()
			var t := PackedInt32Array()
			for i in n:
				p.append(Vector3(rng.randf_range(-spread, spread), rng.randf_range(-spread, spread) * 0.3, rng.randf_range(-spread, spread)))
				t.append(i % 3)
			var ti := TargetIndex.new()
			ti.build(p, t)
			for q in 25:
				var c := Vector3(rng.randf_range(-spread, spread), 0.0, rng.randf_range(-spread, spread))
				var r: float = [5.0, 120.0, 400.0, 1500.0, 20000.0][q % 5]
				var want := PackedInt32Array()
				for i in n:
					if c.distance_squared_to(p[i]) <= r * r:
						want.append(i)
				queries += 1
				if ti.near(c, r) != want:
					bad += 1
	_check("TargetIndex.near equals the brute force scan (%d queries)" % queries, bad == 0 and queries > 100, "bad %d" % bad)


## The original PD loop, kept here as the reference: scan every candidate in list order.
func _pick_ref(from: Vector3, rng: float, pos: PackedVector3Array, times: PackedFloat32Array, ids: PackedInt32Array, claimed: Dictionary) -> int:
	var best := -1
	var best_key := INF
	for j in ids.size():
		var tj := times[j]
		if tj >= best_key or from.distance_to(pos[j]) > rng:
			continue
		var key := tj + float(claimed.get(ids[j], 0) as int) * 1000.0
		if key < best_key:
			best_key = key
			best = j
	return best


func _test_pd_pick() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	var bad := 0
	var picks := 0
	var none := 0
	for round in 400:
		var n := rng.randi_range(0, 60)
		var pos := PackedVector3Array()
		var times := PackedFloat32Array()
		var ids := PackedInt32Array()
		for j in n:
			pos.append(Vector3(rng.randf_range(-300, 300), rng.randf_range(-100, 100), rng.randf_range(-300, 300)))
			# Coarse times on a third of the rounds so equal and near-equal keys occur.
			times.append(float(rng.randi_range(1, 30)) * 0.5 if round % 3 == 0 else rng.randf_range(0.2, 25.0))
			ids.append(1000 + j * 7)
		var claimed := {}
		for j in n:
			if rng.randf() < 0.3:
				claimed[ids[j]] = rng.randi_range(1, 3)
		var order := TurretSystem.pd_order(times)
		var sorted_ok := order.size() == n
		for i in range(1, order.size()):
			if times[order[i]] < times[order[i - 1]] - TurretSystem.PD_TIME_Q:
				sorted_ok = false
		if not sorted_ok:
			bad += 1
		for q in 6:
			var from := Vector3(rng.randf_range(-150, 150), 0.0, rng.randf_range(-150, 150))
			var reach: float = [40.0, 150.0, 400.0][q % 3]
			var want := _pick_ref(from, reach, pos, times, ids, claimed)
			var got := TurretSystem.pd_pick(from, reach, pos, times, ids, order, claimed)
			picks += 1
			if want < 0:
				none += 1
			if got != want:
				bad += 1
	_check("TurretSystem.pd_pick equals the full scan (%d picks, %d empty)" % [picks, none], bad == 0 and picks > 1000 and none > 20, "bad %d" % bad)


## The shared hostile snapshot follows launches, kills and steps (never serves a stale list).
func _test_missile_snapshot() -> void:
	var pool := MissilePool.new()
	var def := Weapons.get_def("missile_s")
	var a := pool.launch(def, Vector3(10, 0, 0), Vector3.FORWARD, Vector3.ZERO, 1, null, null, 1.0)
	var s1 := pool.hostile_state(0, Vector3.ZERO, 500.0)
	var b := pool.launch(def, Vector3(20, 0, 0), Vector3.FORWARD, Vector3.ZERO, 1, null, null, 1.0)
	var s2 := pool.hostile_state(0, Vector3.ZERO, 500.0)
	pool.damage(a, 1.0e9)
	var s3 := pool.hostile_state(0, Vector3.ZERO, 500.0)
	var s4 := pool.hostile_state(1, Vector3.ZERO, 500.0)   # own team's missiles are not hostile
	_check("hostile_state snapshot follows launch and kill", a >= 0 and b >= 0 and (s1[0] as PackedInt32Array).size() == 1 and (s2[0] as PackedInt32Array).size() == 2 and (s3[0] as PackedInt32Array).size() == 1 and (s4[0] as PackedInt32Array).is_empty(),
			"sizes %d %d %d %d" % [(s1[0] as PackedInt32Array).size(), (s2[0] as PackedInt32Array).size(), (s3[0] as PackedInt32Array).size(), (s4[0] as PackedInt32Array).size()])


## `VoxelCore.pd_candidates` against its GDScript twin: the same candidates, the same float32 times (bit for bit), an
## order that is ascending in time, and the same PD pick from either order.
func _test_pd_candidates_native() -> void:
	if not NativeCore.available():
		print("SKIP native pd_candidates: library not loaded")
		return
	var rng := RandomNumberGenerator.new()
	rng.seed = 21
	var bad := 0
	var kept := 0
	var cases := 0
	for round in 300:
		var n := rng.randi_range(0, 70)
		var ids := PackedInt32Array()
		var ps := PackedVector3Array()
		var vs := PackedVector3Array()
		for j in n:
			ids.append((rng.randi_range(0, 4000) << 10) | j)
			ps.append(Vector3(rng.randf_range(-900, 900), rng.randf_range(-300, 300), rng.randf_range(-900, 900)))
			vs.append(Vector3(rng.randf_range(-250, 250), rng.randf_range(-80, 80), rng.randf_range(-250, 250)))
		var com := Vector3(rng.randf_range(-100, 100), rng.randf_range(-30, 30), rng.randf_range(-100, 100))
		var ov := Vector3(rng.randf_range(-40, 40), 0.0, rng.randf_range(-40, 40))
		var range_m: float = [300.0, 700.0, 1500.0][round % 3]
		var a := TurretSystem.pd_candidates_gd(ids, ps, vs, com, ov, range_m, 0.5)
		var b := NativeCore.pd_candidates(ids, ps, vs, com, ov, range_m, 0.5)
		cases += 1
		if b.size() != 5:
			bad += 1
			continue
		if a[0] != b[0] or a[1] != b[1] or a[2] != b[2] or a[3] != b[3]:
			bad += 1
			continue
		var times := b[3] as PackedFloat32Array
		var order := b[4] as PackedInt32Array
		kept += times.size()
		if order.size() != times.size():
			bad += 1
			continue
		for i in range(1, order.size()):
			if times[order[i]] < times[order[i - 1]]:
				bad += 1
		for q in 4:
			var from := com + Vector3(rng.randf_range(-20, 20), 5.0, rng.randf_range(-20, 20))
			var claimed := {}
			for j in rng.randi_range(0, 3):
				claimed[(b[0] as PackedInt32Array)[rng.randi_range(0, maxi(times.size() - 1, 0))] if times.size() > 0 else 0] = 1
			var p_gd := TurretSystem.pd_pick(from, 400.0, a[1] as PackedVector3Array, a[3] as PackedFloat32Array, a[0] as PackedInt32Array, a[4] as PackedInt32Array, claimed)
			var p_nat := TurretSystem.pd_pick(from, 400.0, b[1] as PackedVector3Array, times, b[0] as PackedInt32Array, order, claimed)
			if p_gd != p_nat:
				bad += 1
	_check("VoxelCore.pd_candidates equals its GDScript twin (%d cases, %d candidates kept)" % [cases, kept], bad == 0 and kept > 500, "bad %d kept %d" % [bad, kept])


func _make_station() -> VoxelBody:
	var g := VoxelGrid.new(25, 14, 25)
	for z in 25:
		for y in range(3, 9):
			for x in 25:
				g.set_at(x, y, z, Blocks.S_HULL)
	g.set_at(12, 6, 12, Blocks.CORE)
	var kinds: Array[int] = [Blocks.TURRET, Blocks.CANNON_M, Blocks.MISSILE_M, Blocks.FLAK_M]
	var k := 0
	for z: int in [3, 11, 19]:
		for x: int in [3, 9, 15, 21]:
			Modules.stamp(g, Vector3i(x, 9, z), kinds[k % 4], 0)
			k += 1
	var b := VoxelBody.new()
	_holder.add_child(b)
	b.setup(g, 1.0, true)
	b.anchor = g.first_of(Blocks.CORE)
	b.reset_physics_interpolation()
	MountSystem.attach(b)
	Combat.dress(b)
	var ts := TurretSystem.new()
	ts.owner_body = b
	ts.team = 0
	b.add_child(ts)
	ts.rescan()
	return b


## A real turret system among ships near and far: its hostile list holds every hostile ship that any of its
## weapons could reach, in child order, and none that is friendly or dead.
func _test_live_hostiles() -> void:
	_holder = Node3D.new()
	root.add_child(_holder)
	_holder.add_child(Combat.new())
	var station := _make_station()
	station.global_position = Vector3.ZERO
	var spots: Array[Array] = [[1, 120.0], [1, 300.0], [0, 200.0], [1, 900.0], [1, 3000.0], [1, 250.0], [1, 12000.0], [1, 60.0]]
	var ships: Array[Ship] = []
	for i in spots.size():
		var team: int = spots[i][0]
		var dist: float = spots[i][1]
		var bp := Fleet.blueprint("fighter", "shipwrights", 1)
		var a := TAU * float(i) / float(spots.size())
		var s := Fleet.spawn(_holder, bp, team, "shipwrights", Transform3D(Basis.IDENTITY, Vector3(cos(a), 0.1, sin(a)) * dist))
		s.freeze = true
		ships.append(s)
	await physics_frame
	await physics_frame
	var ts: TurretSystem = null
	for c in station.get_children():
		if c is TurretSystem:
			ts = c as TurretSystem
	var listed := {}
	var differ := 0
	for k in ts.turret_count():
		var def := ts.def_of(k)
		var cand := ts._candidates(def, ts.muzzle_world(k), ts._range_of(k, def))
		if cand != _candidates_ref(ts, k, _holder):
			differ += 1
		for s in cand:
			listed[s] = true
	var friendly := 0
	for s: Ship in listed:
		if s.team != 1:
			friendly += 1
	_check("turret candidates of a live station are the plain scan's, no friend among them (%d ships listed)" % listed.size(),
			differ == 0 and friendly == 0 and listed.size() >= 3 and not listed.has(ships[6]), "differ %d friendly %d" % [differ, friendly])
	var picks_before := 0
	for k in ts.turret_count():
		if ts.target_of(k) != null:
			picks_before += 1
	for i in 30:
		await physics_frame
	var locked := 0
	for k in ts.turret_count():
		if ts.target_of(k) != null:
			locked += 1
	_check("turrets of the live station lock targets through the index (%d locked)" % locked, locked > 0, "no turret has a target after 30 ticks")


# --- the shared list against the plain scans (random battles) -------------------------------------------------

## Three team mixes: a duel, a three-way free-for-all, and an installed relation in which two of three teams are allied.
const MIXES: Array = [[0, 1, 0, 1], [0, 1, 2, 2], [0, 2, 3, 3]]


static func _allied_0_2(a: int, b: int) -> bool:
	if a == b:
		return false
	return not ((a == 0 and b == 2) or (a == 2 and b == 0))


## The scan a battle pilot did before the list: every Ship child of the root in child order, then the player.
func _pilot_ref(p: NpcPilot, root_: Node) -> VoxelBody:
	var all: Array[Ship] = []
	for n in root_.get_children():
		var s := n as Ship
		if s != null and s != p.ship and s.alive and s.grid != null and Escape.targetable(s):
			all.append(s)
	var pl := p.player
	if pl != null and is_instance_valid(pl) and pl.alive and not all.has(pl) and Escape.targetable(pl):
		all.append(pl)
	var centre := p.ship.global_position
	var reach := NpcPilot.DEFEND_RADIUS_M if p.mode == NpcPilot.Mode.DEFEND else NpcPilot.ASSAULT_SCAN_M
	var best: VoxelBody = null
	var best_d := reach * reach
	for s in all:
		if not Teams.hostile(p.ship.team, s.team):
			continue
		var d := centre.distance_squared_to(s.global_position)
		if d < best_d:
			best_d = d
			best = s
	return best


## The hostile list a turret system had before: the root's children within reach of the body, in child order.
func _hostiles_ref(ts: TurretSystem, root_: Node) -> Array[Ship]:
	var max_range := 0.0
	for k in ts.turret_count():
		max_range = maxf(max_range, ts._range_of(k, ts.def_of(k)))
	var r := ts._reach_m + max_range + TurretSystem.NEAR_SLACK_M
	var out: Array[Ship] = []
	for n in root_.get_children():
		var s := n as Ship
		if s == null or not s.alive or s.grid == null or not s.is_inside_tree():
			continue
		if ts.owner_body.global_position.distance_squared_to(s.com_world()) > r * r:
			continue
		if Teams.hostile(s.team, ts.team) and Escape.targetable(s):
			out.append(s)
	return out


## Lower is better: distance over range, an attacker -0.5, lasers like shields up (-0.3), cannons like them down
## (-0.3), missiles the largest ship (up to -0.4).
func _score_ref(ts: TurretSystem, def: WeaponDef, s: Ship, dist: float, rng: float) -> float:
	var sc := dist / maxf(rng, 1.0)
	if ts.attacked_recently(s):
		sc -= 0.5
	var up := s.shield != null and is_instance_valid(s.shield) and s.shield.is_up()
	match def.family:
		"laser":
			if up:
				sc -= 0.3
		"kinetic":
			if not up:
				sc -= 0.3
		"missile":
			sc -= 0.4 * clampf(s.length_m() / 80.0, 0.0, 1.0)
	return sc


## The candidates of turret `k` as a plain scan lists them: by score, equal scores in child order.
func _candidates_ref(ts: TurretSystem, k: int, root_: Node) -> Array[Ship]:
	var def := ts.def_of(k)
	var rng := ts._range_of(k, def)
	var from := ts.muzzle_world(k)
	var cand: Array[Ship] = []
	var scores := PackedFloat64Array()
	for s in _hostiles_ref(ts, root_):
		var dist := from.distance_to(s.com_world())
		if dist <= rng and ts._ship_ok(def, s):
			var v := _score_ref(ts, def, s, dist, rng)
			var at := cand.size()
			while at > 0 and scores[at - 1] > v:
				at -= 1
			cand.insert(at, s)
			scores.insert(at, v)
	return cand


## The turret choice as it was: the first candidate with a clear line.
func _retarget_ref(ts: TurretSystem, k: int, root_: Node) -> Ship:
	var def := ts.def_of(k)
	var rng := ts._range_of(k, def)
	var from := ts.muzzle_world(k)
	var world := ts.owner_body.get_world_3d()
	for s in _candidates_ref(ts, k, root_):
		if not ts._in_arc(s.com_world(), k):
			continue
		if def.family == "missile":
			return s
		var dir := (s.com_world() - from).normalized()
		var hit := ts._sweep(world, from, from + dir * rng, ts._line_radius(def), ts._self_exclude())
		if not hit.is_empty() and ts._is_part_of(hit["collider"] as Object, s):
			return s
	return null


func _acquire_ref(root_: Node, p: Vector3, hd: Vector3, team: int, range_m: float) -> VoxelBody:
	var best: VoxelBody = null
	var best_d := range_m
	for n in root_.get_children():
		var s := n as Ship
		if s == null or not s.alive or not Teams.hostile(s.team, team) or s.grid == null or not s.is_inside_tree() or not Escape.targetable(s):
			continue
		var r := s.com_world() - p
		var d := r.length()
		if d > best_d or d < 1.0:
			continue
		if hd.dot(r / d) < MissilePool._COS_CONE:
			continue
		best_d = d
		best = s
	return best


var _cmp_pilot := 0
var _cmp_turret := 0
var _cmp_acquire := 0
var _picked := 0


## Every pilot, every turret and a set of missile seekers against the plain scans, all inside one physics step.
func _compare(pilots: Array[NpcPilot], systems: Array[TurretSystem], pool: MissilePool, rng: RandomNumberGenerator, teams: Array[int]) -> Array[int]:
	var bad: Array[int] = [0, 0, 0]
	for p in pilots:
		if not is_instance_valid(p) or not p.ship.alive:
			continue
		var want := _pilot_ref(p, _holder)
		var got := p._pick_battle_target()
		_cmp_pilot += 1
		if want != null:
			_picked += 1
		if got != want:
			bad[0] += 1
	for ts in systems:
		if not is_instance_valid(ts) or not ts.owner_body.is_inside_tree():
			continue
		for k in ts.turret_count():
			var def := ts.def_of(k)
			if ts._candidates(def, ts.muzzle_world(k), ts._range_of(k, def)) != _candidates_ref(ts, k, _holder):
				bad[1] += 1
			var want := _retarget_ref(ts, k, _holder)
			ts._retarget(k, ts.def_of(k))
			_cmp_turret += 1
			if want != null:
				_picked += 1
			if ts.target_of(k) != want:
				bad[1] += 1
	for q in 40:
		var from := Vector3(rng.randf_range(-700, 700), rng.randf_range(-60, 60), rng.randf_range(-700, 700))
		var hd := Vector3(rng.randf_range(-1, 1), rng.randf_range(-0.2, 0.2), rng.randf_range(-1, 1)).normalized()
		var team: int = teams[rng.randi_range(0, teams.size() - 1)]
		var range_m: float = [150.0, 600.0, 2500.0][q % 3]
		var want := _acquire_ref(_holder, from, hd, team, range_m)
		_cmp_acquire += 1
		if pool._acquire(from, hd, team, range_m) != want:
			bad[2] += 1
	return bad


func _spawn(cls: String, team: int, seed_value: int, at: Vector3) -> Ship:
	var bp := Fleet.blueprint(cls, "shipwrights", seed_value)
	var s := Fleet.spawn(_holder, bp, team, "shipwrights", Transform3D(Basis.IDENTITY, at))
	s.freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
	s.freeze = true
	var ts := s.get_node_or_null("TurretSystem") as TurretSystem
	if ts != null:
		ts.process_mode = Node.PROCESS_MODE_DISABLED
	return s


func _fly(s: Ship, m: NpcPilot.Mode) -> NpcPilot:
	var p := NpcPilot.new()
	s.add_child(p)
	p.process_mode = Node.PROCESS_MODE_DISABLED
	p.setup(s, NpcPilot.Mode.PATROL, null, 3)
	p.join_battle(m, null)
	p._armed_cached = true
	return p


func _systems_of() -> Array[TurretSystem]:
	var out: Array[TurretSystem] = []
	for n in _holder.get_children():
		for c in n.get_children():
			if c is TurretSystem:
				out.append(c as TurretSystem)
	return out


func _test_battles() -> void:
	var total: Array[int] = [0, 0, 0]
	var died_bad := 0
	var born_bad := 0
	var turned_bad := 0
	_cmp_pilot = 0
	_cmp_turret = 0
	_cmp_acquire = 0
	_picked = 0
	for m in MIXES.size():
		var teams: Array[int] = []
		teams.assign(MIXES[m] as Array)
		if m == 2:
			Teams.install(_allied_0_2)
		for seed_value: int in [3, 17]:
			if _holder != null:
				_holder.queue_free()
				await physics_frame
			_holder = Node3D.new()
			root.add_child(_holder)
			_holder.add_child(Combat.new())
			var rng := RandomNumberGenerator.new()
			rng.seed = seed_value * 31 + m
			var station := _make_station()
			station.global_position = Vector3(0, -80, 0)
			var sts := station.get_node("TurretSystem") as TurretSystem if station.has_node("TurretSystem") else null
			for c in station.get_children():
				if c is TurretSystem:
					sts = c as TurretSystem
			sts.team = teams[1]
			sts.process_mode = Node.PROCESS_MODE_DISABLED
			var ships: Array[Ship] = []
			var pilots: Array[NpcPilot] = []
			for i in 26:
				var cls: String = ["fighter", "fighter", "corvette", "frigate"][i % 4]
				var at := Vector3(rng.randf_range(-700, 700), rng.randf_range(-40, 90), rng.randf_range(-700, 700))
				var s := _spawn(cls, teams[i % teams.size()], 1 + i % 3, at)
				ships.append(s)
				pilots.append(_fly(s, NpcPilot.Mode.ASSAULT if i % 3 != 0 else NpcPilot.Mode.DEFEND))
			# A tie for one pilot: two hostiles at exactly the same distance, the earlier child wins.
			var hub := _spawn("fighter", teams[0], 1, Vector3(0, 400, 0))
			ships.append(hub)
			pilots.append(_fly(hub, NpcPilot.Mode.ASSAULT))
			ships.append(_spawn("fighter", teams[1], 1, Vector3(90, 400, 0)))
			ships.append(_spawn("fighter", teams[1], 1, Vector3(-90, 400, 0)))
			# The player stands outside the root's children and is looked at last.
			var player := Ship.new()
			root.add_child(player)
			player.setup_ship(Blueprints.pirate(), teams[0])
			player.freeze = true
			player.global_position = Vector3(120, 30, -60)
			for p in pilots:
				p.player = player
			await physics_frame
			await physics_frame
			var systems := _systems_of()
			var ts_attack := 0
			for ts in systems:
				for s in ships:
					if rng.randf() < 0.1 and Teams.hostile(s.team, ts.team):
						ts._attackers[s] = ts._clock
						ts_attack += 1
			# Some bubbles are down and some systems only defend, so both filters of the choice are met.
			for i in ships.size():
				if i % 3 == 0 and ships[i].shield != null:
					ships[i].shield.state = ShieldSystem.State.DOWN
			for i in systems.size():
				if i % 3 == 1:
					systems[i].mode = TurretSystem.Mode.DEFEND
			var pool := MissilePool.new()
			pool.candidate_root = _holder
			var b := _compare(pilots, systems, pool, rng, teams)
			for j in 3:
				total[j] += b[j]
			# Ships that die in this step, after the list has been built: destroyed ones and one freed outright.
			for i: int in [1, 4, 9, 12, 18]:
				ships[i].destroy()
			var gone := ships[20]
			ships.remove_at(20)
			pilots.remove_at(20)
			gone.free()
			b = _compare(pilots, _systems_of(), pool, rng, teams)
			died_bad += b[0] + b[1] + b[2]
			# Ships spawned in this step, close to the others.
			for i in 4:
				var s := _spawn("fighter" if i < 2 else "corvette", teams[(i + 1) % teams.size()], 2, ships[2 + i * 3].global_position + Vector3(25, 20, 10))
				ships.append(s)
				pilots.append(_fly(s, NpcPilot.Mode.ASSAULT))
				pilots[pilots.size() - 1].player = player
			b = _compare(pilots, _systems_of(), pool, rng, teams)
			born_bad += b[0] + b[1] + b[2]
			# A ship that changes sides in this step.
			if not Teams.installed():
				for i: int in [2, 7, 13]:
					pilots[i]._set_team(teams[(teams.find(ships[i].team) + 1) % teams.size()])
				b = _compare(pilots, _systems_of(), pool, rng, teams)
				turned_bad += b[0] + b[1] + b[2]
			player.free()
		Teams.reset()
	_check("random battles: pilots pick what the plain scan picks (%d picks over 3 team mixes)" % _cmp_pilot, total[0] == 0 and _cmp_pilot > 300, "bad %d" % total[0])
	_check("random battles: turret lists and choices equal the plain scan (%d choices)" % _cmp_turret, total[1] == 0 and _cmp_turret > 300, "bad %d" % total[1])
	_check("random battles: missile seekers acquire what the plain scan acquires (%d)" % _cmp_acquire, total[2] == 0 and _picked > 300, "bad %d picked %d" % [total[2], _picked])
	_check("ships that die in this step are dropped like in the plain scan", died_bad == 0, "bad %d" % died_bad)
	_check("ships spawned in this step are seen like in the plain scan", born_bad == 0, "bad %d" % born_bad)
	_check("ships that change sides in this step are seen like in the plain scan", turned_bad == 0, "bad %d" % turned_bad)
	_holder.queue_free()
	_holder = null
	await physics_frame


# --- hits reach only the turret systems that guard the body ---------------------------------------------------

func _fresh_world() -> Combat:
	if _holder != null:
		_holder.queue_free()
		await physics_frame
	_holder = Node3D.new()
	root.add_child(_holder)
	var c := Combat.new()
	_holder.add_child(c)
	return c


func _ts_of(b: Node) -> TurretSystem:
	for c in b.get_children():
		if c is TurretSystem:
			return c as TurretSystem
	return null


func _test_hit_routing() -> void:
	var c := await _fresh_world()
	var a := _make_station()
	a.global_position = Vector3.ZERO
	var b := _make_station()
	b.global_position = Vector3(3000, 0, 0)
	var src := _spawn("fighter", 1, 1, Vector3(0, 0, 5000))
	var other := _spawn("fighter", 1, 2, Vector3(0, 0, 5200))
	var friend := _spawn("fighter", 0, 2, Vector3(0, 0, 5400))
	await physics_frame
	await physics_frame
	var ta := _ts_of(a)
	var tb := _ts_of(b)
	c.hit_landed.emit(src, a, Damage.Layer.HULL, 1.0, Vector3.ZERO)
	_check("a hit on the guarded body is remembered by its turrets only", ta.attacked_recently(src) and not tb.attacked_recently(src))
	var chunk := VoxelBody.new()
	chunk.source_body = b
	_holder.add_child(chunk)
	c.hit_landed.emit(other, chunk, Damage.Layer.HULL, 1.0, Vector3.ZERO)
	_check("a hit on a chunk of the body counts for the body's turrets", tb.attacked_recently(other) and not ta.attacked_recently(other))
	c.hit_landed.emit(friend, a, Damage.Layer.HULL, 1.0, Vector3.ZERO)
	_check("a friendly hit is no attack", not ta.attacked_recently(friend))
	var n := c.hit_landed.get_connections().size()
	_check("one connection to hit_landed for all turret systems", n == 1, "%d connections" % n)
	a.queue_free()
	await physics_frame
	await physics_frame
	c.hit_landed.emit(friend, b, Damage.Layer.HULL, 1.0, Vector3.ZERO)
	c.hit_landed.emit(src, b, Damage.Layer.HULL, 1.0, Vector3.ZERO)
	_check("hits are still routed after another system was freed", tb.attacked_recently(src))


# --- point defence at 15 Hz ------------------------------------------------------------------------------------

func _flak_station(at: Vector3) -> TurretSystem:
	var g := VoxelGrid.new(9, 8, 9)
	for z in 9:
		for y in range(2, 5):
			for x in 9:
				g.set_at(x, y, z, Blocks.S_HULL)
	g.set_at(4, 3, 4, Blocks.CORE)
	Modules.stamp(g, Vector3i(3, 5, 3), Blocks.FLAK_M, 0)
	var b := VoxelBody.new()
	_holder.add_child(b)
	b.setup(g, 1.0, true)
	b.anchor = g.first_of(Blocks.CORE)
	b.global_position = at
	b.reset_physics_interpolation()
	var ts := TurretSystem.new()
	ts.owner_body = b
	ts.team = 0
	b.add_child(ts)
	ts.rescan()
	return ts


## A hostile missile far enough to still fly for a while, inside flak reach, heading for `ts`.
func _incoming(c: Combat, ts: TurretSystem, offset: Vector3) -> int:
	var from := ts.owner_body.com_world() + offset
	return c.launch_missile(Weapons.get_def("missile_s"), from, (ts.owner_body.com_world() - from).normalized(), Vector3.ZERO, 1, null, null, 1.0)


func _test_pd_rhythm() -> void:
	var latencies: Array[int] = []
	for offset in 4:
		var c := await _fresh_world()
		var ts := _flak_station(Vector3.ZERO)
		for i in 10 + offset:
			await physics_frame
		var id := _incoming(c, ts, Vector3(0, 30, 220))
		var ticks := 0
		while ts.missile_target_of(0) != id and ticks < 20:
			await physics_frame
			ticks += 1
		latencies.append(ticks)
	var lo: int = latencies.min()
	var hi: int = latencies.max()
	_check("point defence takes a new missile within 100 ms (6 ticks)", hi <= 6, str(latencies))
	_check("point defence scans at its own rhythm, not every step", hi >= 3 and lo <= 2, str(latencies))
	# Two systems next to each other scan in different steps.
	var c2 := await _fresh_world()
	var one := _flak_station(Vector3.ZERO)
	var two := _flak_station(Vector3(60, 0, 0))
	for i in 12:
		await physics_frame
	var id1 := _incoming(c2, one, Vector3(0, 30, 200))
	var t1 := -1
	var t2 := -1
	for i in 12:
		await physics_frame
		if t1 < 0 and one.missile_target_of(0) == id1:
			t1 = i
		if t2 < 0 and two.missile_target_of(0) == id1:
			t2 = i
	_check("two point defence systems are staggered", t1 >= 0 and t2 >= 0 and t1 != t2, "%d %d" % [t1, t2])
	# The held missile dies: the next one is taken at once, without waiting for the next scan.
	var c3 := await _fresh_world()
	var ts3 := _flak_station(Vector3.ZERO)
	await physics_frame
	var m1 := _incoming(c3, ts3, Vector3(0, 30, 160))
	var m2 := _incoming(c3, ts3, Vector3(0, 30, 230))
	for i in 8:
		await physics_frame
	var held := ts3.missile_target_of(0)
	c3.damage_missile(held, 1.0e9)
	await physics_frame
	await process_frame
	var next := ts3.missile_target_of(0)
	_check("when the held missile dies the turret takes the next one in the same step", held == m1 and next == m2, "held %d next %d (%d %d)" % [held, next, m1, m2])


# --- shield bubble list ----------------------------------------------------------------------------------------

## The list of bubbles is rebuilt when its members change, not when a hull loses a cell.
func _test_shield_list() -> void:
	await _fresh_world()
	var s := _spawn("frigate", 1, 1, Vector3.ZERO)
	await physics_frame
	await physics_frame
	_check("the test frigate has a shield", s.shield != null and s.shield.is_up())
	var from := Vector3(0, 0, 400)
	var hit := ShieldSystem.first_hit(from, s.com_world(), 0)
	var built := ShieldSystem._list_frame
	s.voxels_changed.emit()
	_check("a hull cell lost leaves the bubble list alone", ShieldSystem._list_frame == built and not hit.is_empty(), "%d %d" % [built, ShieldSystem._list_frame])
	s.shield.absorb(1.0e9, Damage.Type.BEAM, s.com_world())
	_check("a collapse takes the bubble out in the same step", ShieldSystem.first_hit(from, s.com_world(), 0).is_empty())
	s.shield.state = ShieldSystem.State.UP
	s.shield.value = 0.0
	ShieldSystem.refresh_all()
	_check("an empty bubble is not in the list", ShieldSystem.first_hit(from, s.com_world(), 0).is_empty())
	s.shield.capacity = 0.0
	s.shield.rescan()   # a build edit or a hit adds no charge, a rescan from outside does
	_check("capacity regained on an empty bubble puts it back in the same step", not ShieldSystem.first_hit(from, s.com_world(), 0).is_empty(), "value %f" % s.shield.value)
	_holder.queue_free()
	_holder = null
	await physics_frame


# --- missiles hostile to a team, nearest first -----------------------------------------------------------------

func _test_missile_hostile_order() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 9
	var def := Weapons.get_def("missile_s")
	var pool := MissilePool.new()
	var live: Array[int] = []
	var at: Dictionary = {}
	var side: Dictionary = {}
	var bad := 0
	var found := 0
	for round in 200:
		var p := Vector3(rng.randf_range(-300, 300), 0.0, rng.randf_range(-300, 300)).snapped(Vector3.ONE * 50.0)
		var team := rng.randi_range(0, 2)
		var id := pool.launch(def, p, Vector3.FORWARD, Vector3.ZERO, team, null, null, 1.0)
		if id >= 0:
			live.append(id)
			at[id] = p
			side[id] = team
		if live.size() > 3 and rng.randf() < 0.4:
			var dead: int = live.pop_at(rng.randi_range(0, live.size() - 1))
			pool.damage(dead, 1.0e9)
		var origin := Vector3(rng.randf_range(-100, 100), 0.0, rng.randf_range(-100, 100)).snapped(Vector3.ONE * 50.0)
		var asking := rng.randi_range(0, 2)
		# Reference: slot order, then a stable sort by distance.
		var by_slot := live.duplicate()
		by_slot.sort_custom(func(x: int, y: int) -> bool: return (x & (MissilePool.MAX_SLOTS - 1)) < (y & (MissilePool.MAX_SLOTS - 1)))
		var want := PackedInt32Array()
		var dists: Array[float] = []
		for l: int in by_slot:
			var d2 := origin.distance_squared_to(at[l] as Vector3)
			if not Teams.hostile(side[l] as int, asking) or d2 > 250.0 * 250.0:
				continue
			var k := want.size()
			while k > 0 and dists[k - 1] > d2:
				k -= 1
			want.insert(k, l)
			dists.insert(k, d2)
		found += want.size()
		if pool.hostile(asking, origin, 250.0) != want:
			bad += 1
	_check("MissilePool.hostile: same missiles, nearest first, ties in slot order (%d entries)" % found, bad == 0 and found > 200, "bad %d found %d" % [bad, found])
