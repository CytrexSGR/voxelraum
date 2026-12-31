extends SceneTree
## Stage 2(a) track D, subsystem hits (docs/plan-hangar.md): Subsystems.list / status / world_point / exposed, the watch that says
## when a subsystem is lost (once, with the shield gone), the choice (command and key logic) and what follows it: the guns' lead
## point inside the assist cone, the turrets' target and aim, the choice cleared when its subsystem is lost, NPCs untouched (D10).
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_subsystems.gd

const DT := 1.0 / 60.0

var _failed := 0
var _holder: Node3D
var _combat: Combat
var _proj: FakeProjectiles


## Records every shot and flies none of them.
class FakeProjectiles:
	extends ProjectilePool
	var shots: Array[Dictionary] = []

	func fire(def: WeaponDef, from: Vector3, vel: Vector3, team: int, shooter: VoxelBody, _scale: float) -> int:
		shots.append({"def": def.id, "from": from, "vel": vel, "team": team, "shooter": shooter})
		return shots.size() - 1

	func step(_delta: float) -> void:
		pass

	func of(def_id: String) -> Array[Dictionary]:
		var out: Array[Dictionary] = []
		for s in shots:
			if s["def"] == def_id:
				out.append(s)
		return out


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok == true:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run()


func _run() -> void:
	await process_frame
	InputSetup.install()
	VoxelBody.async_meshing = false
	await _fresh()
	_test_list_and_status()
	_test_exposed()
	_test_texts_and_rows()
	_test_command_registered()
	await _test_lost_once()
	await _test_world_point()
	await _test_choice_cycle()
	await _test_aim_and_npc()
	await _test_guns_assist()
	await _test_turrets()
	await _test_drone()
	await _test_choice_cleared()
	await _test_choice_waits()
	await _test_items_and_watch()
	await _test_wreck()
	await _test_nest()
	await _test_npc_pick()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- scene helpers -------------------------------------------------------------------------------

func _fresh() -> void:
	if _holder != null:
		_holder.queue_free()
		await physics_frame
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder
	_combat = Combat.new()
	_proj = FakeProjectiles.new()
	_combat.projectiles = _proj
	_holder.add_child(_combat)


func _ticks(n: int) -> void:
	for i in n:
		await physics_frame


## Hull ship 13 x 6 x `length` (two hull layers, core inside): a SHIELD_M anchor at (6, 2, 4) when `shield`, thrusters (legacy cells)
## on the rear face, and `cannons` CANNON_S on the roof along x. Frozen in place.
func _ship(team: int, pos: Vector3, shield: bool, thrusters: int, cannons: int, turret := false, length := 25) -> Ship:
	var g := VoxelGrid.new(13, 6, length)
	for z in length:
		for y in 2:
			for x in 13:
				g.set_at(x, y, z, Blocks.HULL)
	g.set_at(6, 1, 8, Blocks.CORE)
	if shield:
		assert(Modules.stamp(g, Vector3i(6, 2, 4), Blocks.SHIELD_M, 0), "shield stamp")
	for k in thrusters:
		g.set_at(3 + 3 * k, 0, length - 1, Blocks.THRUSTER)
	for k in cannons:
		assert(Modules.stamp(g, Vector3i(2 + 3 * k, 2, 14), Blocks.CANNON_S, 0), "cannon stamp")
	if turret:
		assert(Modules.stamp(g, Vector3i(8, 2, 14), Blocks.CANNON_M, 0), "turret stamp")
	var s := Ship.new()
	_holder.add_child(s)
	s.setup_ship({"grid": g, "voxel_size": 1.0, "cockpit": Vector3(6, 3, 8)}, team)
	s.global_transform = Transform3D(Basis.IDENTITY, pos)
	s.mode = Ship.Mode.COMBAT
	s.freeze = true
	s.reset_physics_interpolation()
	MountSystem.attach(s)
	Combat.dress(s)
	s.weapons.rescan()
	return s


func _first(b: VoxelBody, kind: int) -> int:
	for e in Subsystems.list(b):
		if (e["kind"] as int) == kind:
			return e["idx"] as int
	return -1


func _kinds_of(b: VoxelBody) -> Array[int]:
	var out: Array[int] = []
	for e in Subsystems.list(b):
		var k: int = e["kind"]
		if not out.has(k):
			out.append(k)
	return out


# --- list, status, exposed -----------------------------------------------------------------------

func _test_list_and_status() -> void:
	var bp := Blueprints.player()
	var s := Ship.new()
	_holder.add_child(s)
	s.setup_ship(bp, 0)
	Combat.dress(s)
	var kinds := _kinds_of(s)
	_check("list: the starter ship has thrusters, a shield generator, a weapon and the core",
		kinds.has(Subsystems.Kind.THRUSTER) and kinds.has(Subsystems.Kind.SHIELD) and kinds.has(Subsystems.Kind.WEAPON) and kinds.has(Subsystems.Kind.CORE), str(kinds))
	var ok := true
	var asc := true
	var last := -1
	for e in Subsystems.list(s):
		var i: int = e["idx"]
		asc = asc and i > last
		last = i
		var c := s.grid.coords(i)
		var want := s.origin_offset + (Vector3(c) + Vector3(0.5, 0.5, 0.5)) * s.voxel_size
		ok = ok and (e["local"] as Vector3).is_equal_approx(want) and absf((e["intact"] as float) - 1.0) < 1e-5
	_check("list: ascending by index, local = the anchor cell's centre, intact 1.0 on a fresh ship", ok and asc)
	var st := Subsystems.status(s)
	var all_ok := not st.is_empty()
	var order_ok := true
	var prev := -1
	for r in st:
		all_ok = all_ok and (r["state"] as int) == Subsystems.OK and (r["alive"] as int) == (r["total"] as int)
		order_ok = order_ok and Subsystems.TARGETABLE.find(r["kind"] as int) > prev
		prev = Subsystems.TARGETABLE.find(r["kind"] as int)
	_check("status: a fresh ship is OK in every kind, in the order thrusters, shields, weapons, hangar, jump drive", all_ok and order_ok, str(st))
	_check("status: the core is no row", not _kinds_of_status(st).has(Subsystems.Kind.CORE))
	var ex := Subsystems.exposed(s.grid)
	var ex_ok := not ex.is_empty()
	for k: int in ex:
		var p := ex[k] as Array
		ex_ok = ex_ok and (p[0] as int) <= (p[1] as int) and (p[1] as int) > 0
	_check("exposed: the starter ship gives [exposed, total] per kind, never above the total", ex_ok and not ex.has(Subsystems.Kind.CORE), str(ex))
	_check("kind_of: hangars and the jump drive are subsystems, hull is none",
		Subsystems.kind_of(Blocks.HANGAR_S) == Subsystems.Kind.HANGAR and Subsystems.kind_of(Blocks.HANGAR_M) == Subsystems.Kind.HANGAR
		and Subsystems.kind_of(Blocks.JUMP_DRIVE) == Subsystems.Kind.JUMP and Subsystems.kind_of(Blocks.HULL) == -1
		and Subsystems.kind_of(Blocks.PD_S) == Subsystems.Kind.WEAPON and Subsystems.kind_of(Blocks.THRUSTER_L) == Subsystems.Kind.THRUSTER)
	s.free()


func _kinds_of_status(st: Array[Dictionary]) -> Array[int]:
	var out: Array[int] = []
	for r in st:
		out.append(r["kind"] as int)
	return out


func _test_exposed() -> void:
	var bare := _box(false)
	var ex := Subsystems.exposed(bare)
	_check("exposed: a shield generator inside a bare hull box is exposed", ex.has(Subsystems.Kind.SHIELD) and ex[Subsystems.Kind.SHIELD] == [1, 1], str(ex))
	var armoured := _box(true)
	ex = Subsystems.exposed(armoured)
	_check("exposed: the same box under an armour shell is not", ex.has(Subsystems.Kind.SHIELD) and ex[Subsystems.Kind.SHIELD] == [0, 1], str(ex))
	# One window in the shell opens exactly one ray.
	armoured.set_at(4, 4, 8, Blocks.HULL, 128)
	ex = Subsystems.exposed(armoured)
	_check("exposed: a hull cell in the shell in line with the generator opens it", ex.has(Subsystems.Kind.SHIELD) and ex[Subsystems.Kind.SHIELD] == [1, 1], str(ex))
	# Titanium armour counts as armour too, a thruster at the rim of the shell is a second kind.
	var g := _box(true)
	g.set_at(2, 2, 0, Blocks.THRUSTER, 128)   # replaces a shell cell off the generator's axes: its own ray out the back is open
	ex = Subsystems.exposed(g)
	_check("exposed: a thruster in the shell is exposed, the generator behind it still is not",
		ex.has(Subsystems.Kind.THRUSTER) and ex[Subsystems.Kind.THRUSTER] == [1, 1] and ex[Subsystems.Kind.SHIELD] == [0, 1], str(ex))
	_check("exposed: a null grid is empty", Subsystems.exposed(null).is_empty())


## 9 x 9 x 9 hull with a SHIELD_M anchor at (4, 4, 4); with `shell` the outer layer is ARMOR_T.
func _box(shell: bool) -> VoxelGrid:
	var g := VoxelGrid.new(9, 9, 9)
	for z in 9:
		for y in 9:
			for x in 9:
				var rim := x == 0 or y == 0 or z == 0 or x == 8 or y == 8 or z == 8
				g.set_at(x, y, z, Blocks.ARMOR_T if shell and rim else Blocks.HULL)
	for o in Modules.footprint(Blocks.SHIELD_M, 0):
		var c := Vector3i(4, 4, 4) + o
		g.set_at(c.x, c.y, c.z, 0, 0)
	assert(Modules.stamp(g, Vector3i(4, 4, 4), Blocks.SHIELD_M, 0), "box stamp")
	return g


func _test_texts_and_rows() -> void:
	_check("text: own ship", Notifications.own_text(Subsystems.Kind.THRUSTER, 2, 6) == "Your thrusters: 2 of 6 lost", Notifications.own_text(Subsystems.Kind.THRUSTER, 2, 6))
	_check("text: target, one and several",
		Notifications.target_text(Subsystems.Kind.SHIELD, 1) == "Target: shield generator destroyed"
		and Notifications.target_text(Subsystems.Kind.THRUSTER, 3) == "Target: 3 thrusters destroyed")
	var lost := Hud.subsystem_row({"kind": Subsystems.Kind.HANGAR, "total": 1, "alive": 0, "state": Subsystems.LOST}, -1)
	var hurt := Hud.subsystem_row({"kind": Subsystems.Kind.THRUSTER, "total": 6, "alive": 4, "state": Subsystems.DAMAGED}, Subsystems.Kind.THRUSTER)
	var fine := Hud.subsystem_row({"kind": Subsystems.Kind.SHIELD, "total": 2, "alive": 2, "state": Subsystems.OK}, Subsystems.Kind.THRUSTER)
	_check("rows: LOST, DAMAGED with the chosen mark, OK",
		(lost["right"] as String) == "0 / 1  LOST" and (hurt["right"] as String) == "4 / 6  DAMAGED" and (hurt["left"] as String) == "> Thrusters"
		and (fine["right"] as String) == "2 / 2  OK" and (fine["left"] as String) == "  Shields", str([lost, hurt, fine]))


func _test_command_registered() -> void:
	var cmds := Commands.new()
	UiCommands.install(cmds, null)
	_check("command: target_subsystem is registered with the idx argument", cmds.has_command("target_subsystem"))
	var spec := {}
	for e in cmds.catalog():
		if e["name"] == "target_subsystem":
			spec = e
	_check("command: it is an L1 command with a summary", spec.get("level", "") == "L1" and (spec.get("summary", "") as String) != "", str(spec))
	cmds.free()


# --- the watch -----------------------------------------------------------------------------------

func _test_lost_once() -> void:
	await _fresh()
	var e := _ship(1, Vector3(0, 0, -100), true, 3, 1)
	var w := SubsystemWatch.of(e)
	var events: Array[Dictionary] = []
	w.lost.connect(func(b: VoxelBody, kind: int, idx: int, at: Vector3) -> void: events.append({"b": b, "kind": kind, "idx": idx, "at": at}))
	var sh := e.shield
	var cap := sh.capacity
	var idx := _first(e, Subsystems.Kind.SHIELD)
	var stand := Subsystems.world_point(e, idx)
	e.damage_typed(stand, 0.5, 100000.0, Damage.Type.BEAM)
	await _ticks(3)
	_check("watch: the shield anchor shot away fires lost exactly once, with its kind and place",
		events.size() == 1 and events[0]["kind"] == Subsystems.Kind.SHIELD and events[0]["idx"] == idx and (events[0]["at"] as Vector3).distance_to(stand) < 0.01 and events[0]["b"] == e,
		str(events))
	_check("watch: the shield capacity is 0 and the bubble is gone", cap > 0.0 and sh.capacity == 0.0, "cap %f of %f" % [sh.capacity, cap])
	await _ticks(3)
	_check("watch: no second event for the same subsystem", events.size() == 1, str(events.size()))
	var st := Subsystems.status(e)
	var shield_row := {}
	var thr_row := {}
	for r in st:
		if (r["kind"] as int) == Subsystems.Kind.SHIELD:
			shield_row = r
		elif (r["kind"] as int) == Subsystems.Kind.THRUSTER:
			thr_row = r
	_check("status: the shield row is LOST 0 of 1, the thrusters still OK", (shield_row.get("state", -1) as int) == Subsystems.LOST and shield_row["total"] == 1 and shield_row["alive"] == 0
		and (thr_row.get("state", -1) as int) == Subsystems.OK, str(st))
	# Two thrusters in one blow: two events, one burst.
	var t1 := Subsystems.list(e).filter(func(x: Dictionary) -> bool: return x["kind"] == Subsystems.Kind.THRUSTER)
	for x: Dictionary in t1.slice(0, 2):
		e.damage_typed(e.to_global(x["local"] as Vector3), 0.5, 100000.0, Damage.Type.BEAM)
	await _ticks(3)
	_check("watch: two thrusters lost give two more events", events.size() == 3 and events[1]["kind"] == Subsystems.Kind.THRUSTER and events[2]["kind"] == Subsystems.Kind.THRUSTER, str(events.size()))
	_check("status: thrusters 1 of 3 are DAMAGED", _row(e, Subsystems.Kind.THRUSTER).get("state", -1) == Subsystems.DAMAGED and _row(e, Subsystems.Kind.THRUSTER).get("alive", -1) == 1)
	# A build edit is no loss.
	var n := events.size()
	var rest := Subsystems.list(e).filter(func(x: Dictionary) -> bool: return x["kind"] == Subsystems.Kind.WEAPON)
	var c := e.grid.coords(rest[0]["idx"] as int)
	e.remove_cell(c)
	await _ticks(3)
	_check("watch: a cell the builder removes is no lost subsystem", events.size() == n and w.total(Subsystems.Kind.WEAPON) == 0, str(events.size()))
	e.free()


func _row(b: VoxelBody, kind: int) -> Dictionary:
	for r in Subsystems.status(b):
		if (r["kind"] as int) == kind:
			return r
	return {}


func _test_world_point() -> void:
	await _fresh()
	var e := _ship(1, Vector3(10, 5, -80), true, 2, 0)
	var idx := _first(e, Subsystems.Kind.THRUSTER)
	var before := Subsystems.world_point(e, idx)
	var c := e.grid.coords(idx)
	var local := e.origin_offset + (Vector3(c) + Vector3(0.5, 0.5, 0.5)) * e.voxel_size
	_check("world_point: the anchor cell centre in world space", before.distance_to(e.to_global(local)) < 1e-4, str(before))
	e.global_transform = Transform3D(Basis(Vector3.UP, deg_to_rad(90.0)), e.global_position)
	var after := Subsystems.world_point(e, idx)
	_check("world_point: follows the body's rotation", after.distance_to(e.to_global(local)) < 1e-4 and after.distance_to(before) > 5.0, "%s -> %s" % [before, after])
	_check("world_point: a cell that is no subsystem gives the centre of mass", Subsystems.world_point(e, 0).distance_to(e.com_world()) < 1e-4)
	e.free()


# --- the choice ----------------------------------------------------------------------------------

func _test_choice_cycle() -> void:
	await _fresh()
	var p := _ship(0, Vector3.ZERO, false, 2, 1)
	var e := _ship(1, Vector3(0, 0, -200), true, 3, 2)
	var no_target := UiCommands.target_subsystem(p, "next")
	_check("command: next without a target is refused as invalid_target", not no_target.ok and no_target.code == "invalid_target", no_target.code)
	p.soft_target = e
	var seen: Array[int] = []
	for i in 5:
		var r := UiCommands.target_subsystem(p, "next")
		if not r.ok:
			seen.append(-99)
			break
		seen.append(Subsystems.kind_of(e.grid.cells[p.target_sub]) if p.target_sub >= 0 else -1)
	var K := Subsystems.Kind
	_check("command: next walks thrusters, shields, weapons, then none, then thrusters again", seen == [K.THRUSTER, K.SHIELD, K.WEAPON, -1, K.THRUSTER], str(seen))
	var thr := p.target_sub
	var nearest := -1
	var nd := INF
	for x in Subsystems.list(e):
		if (x["kind"] as int) == K.THRUSTER:
			var d := p.com_world().distance_squared_to(e.to_global(x["local"] as Vector3))
			if d < nd:
				nd = d
				nearest = x["idx"] as int
	_check("command: of a kind the anchor nearest to the shooter is chosen", thr == nearest, "%d vs %d" % [thr, nearest])
	var r2 := UiCommands.target_subsystem(p, "none")
	_check("command: none clears the choice", r2.ok and p.target_sub == -1)
	var sidx := _first(e, K.SHIELD)
	var r3 := UiCommands.target_subsystem(p, str(sidx))
	_check("command: an anchor index of the target is taken", r3.ok and p.target_sub == sidx and r3.data["kind"] == "shield generator", str(r3.data))
	var r4 := UiCommands.target_subsystem(p, "0")
	_check("command: an index that is no subsystem of the target is refused and keeps the choice", not r4.ok and r4.code == "invalid_target" and p.target_sub == sidx, r4.code)
	var r5 := UiCommands.target_subsystem(p, "banana")
	_check("command: nonsense is refused", not r5.ok and r5.code == "invalid_target")
	var core := _first(e, K.CORE)
	var r6 := UiCommands.target_subsystem(p, str(core))
	_check("command: the core is no choice", not r6.ok and p.target_sub == sidx, str(r6.code))
	p.free()
	e.free()


func _test_aim_and_npc() -> void:
	await _fresh()
	var p := _ship(0, Vector3.ZERO, false, 1, 1)
	var e := _ship(1, Vector3(0, 0, -200), true, 3, 0)
	var other := _ship(1, Vector3(50, 0, -200), true, 1, 0)
	var tidx := _first(e, Subsystems.Kind.THRUSTER)
	p.soft_target = e
	_check("aim_point: no choice is the centre of mass, exactly as before", Subsystems.aim_point(p, e) == e.com_world())
	p.target_sub = tidx
	_check("aim_point: the chosen subsystem when the target is the soft target", Subsystems.aim_point(p, e).distance_to(Subsystems.world_point(e, tidx)) < 1e-4)
	_check("aim_point: another target keeps the centre", Subsystems.aim_point(p, other) == other.com_world())
	_check("aim_point: a station or a null shooter keeps the centre", Subsystems.aim_point(null, e) == e.com_world() and Subsystems.aim_point(_holder, e) == e.com_world())
	e.soft_target = p
	_check("D10: an NPC never chooses, it aims at the centre", e.target_sub == -1 and Subsystems.aim_point(e, p) == p.com_world())
	e.target_sub = _first(p, Subsystems.Kind.THRUSTER)
	e.soft_target = p
	p.target_sub = -1
	_check("aim_point: a chosen anchor that is gone falls back to the centre", Subsystems.aim_point(p, e) == e.com_world())
	p.free()
	e.free()
	other.free()


func _test_guns_assist() -> void:
	await _fresh()
	var p := _ship(0, Vector3.ZERO, false, 1, 2)
	var e := _ship(1, Vector3(0, 0, -300), true, 3, 0)
	p.cmd_has_target = true
	p.soft_target = e
	p.aim_point = e.com_world()   # the reticle on the target
	var w := p.weapons
	var com := w._gun_aim_point()
	_check("guns: without a choice the lead point is at the centre of mass (no motion)", com.distance_to(e.com_world()) < 0.01, str(com))
	var tidx := _first(e, Subsystems.Kind.THRUSTER)
	p.target_sub = tidx
	var sub := Subsystems.world_point(e, tidx)
	var aimed := w._gun_aim_point()
	_check("guns: inside the assist cone the lead point is the chosen subsystem", aimed.distance_to(sub) < 0.01 and aimed.distance_to(com) > 3.0, "%s sub %s com %s" % [aimed, sub, com])
	_check("guns: the lead pip follows it (lead_point)", w.lead_point(e).distance_to(sub) < 0.01)
	_check("lasers: they converge on it too", w.beam_aim_point().distance_to(sub) < 0.01)
	var mis := Combat.current.missiles
	var id := Combat.current.launch_missile(Weapons.get_def("missile_s"), p.com_world() + Vector3(0, 0, -20), Vector3.FORWARD, Vector3.ZERO, p.team, p, e, 1.0)
	_check("missiles: they home on it", id >= 0 and mis._sub[id & ((1 << MissilePool.SLOT_BITS) - 1)] == tidx, str(id))
	var o := p.com_world()
	var assist := deg_to_rad(Tuning.g().gimbal_assist_deg)
	p.aim_point = o + Vector3(300.0 * tan(assist * 3.0), 0, -300.0)   # the reticle far outside the cone
	_check("guns: outside the assist cone the reticle point stays", w._gun_aim_point().distance_to(p.aim_point) < 0.01
			and w.beam_aim_point() == p.aim_point)
	p.free()
	e.free()


func _test_turrets() -> void:
	await _fresh()
	var p := _ship(0, Vector3.ZERO, false, 1, 0, true)
	var ts := TurretSystem.new()
	ts.owner_body = p
	ts.team = 0
	p.add_child(ts)
	ts.rescan()
	var near := _ship(1, Vector3(0, 0, -150), true, 1, 0)
	var far := _ship(1, Vector3(40, 0, -300), true, 3, 0)
	var k := ts.weapon_ids.find("cannon_m")
	_check("turrets: the cannon turret is there", k >= 0, str(ts.weapon_ids))
	await _ticks(100)
	var s0 := _proj.of("cannon_m").size()
	_check("turrets: without a choice the nearest hostile is the target", ts.target_of(k) == near and s0 >= 1, "%s shots %d" % [ts.target_of(k), s0])
	p.soft_target = far
	p.target_sub = _first(far, Subsystems.Kind.THRUSTER)
	_proj.shots.clear()
	await _ticks(100)
	var shots := _proj.of("cannon_m")
	_check("turrets: with a chosen subsystem the turret takes the ship in the reticle", ts.target_of(k) == far and shots.size() >= 1, "%s shots %d" % [ts.target_of(k), shots.size()])
	if not shots.is_empty():
		var sh := shots[shots.size() - 1]
		var dir := (sh["vel"] as Vector3).normalized()
		var from := sh["from"] as Vector3
		var to_sub := (Subsystems.world_point(far, p.target_sub) - from).normalized()
		var to_com := (far.com_world() - from).normalized()
		_check("turrets: the shot flies at the subsystem, not at the centre", dir.angle_to(to_sub) < 0.002 and dir.angle_to(to_sub) < dir.angle_to(to_com),
			"sub %.4f com %.4f" % [dir.angle_to(to_sub), dir.angle_to(to_com)])
	p.free()
	near.free()
	far.free()


func _test_choice_cleared() -> void:
	await _fresh()
	var p := _ship(0, Vector3.ZERO, false, 1, 1)
	var e := _ship(1, Vector3(0, 0, -200), true, 2, 0)
	p.soft_target = e
	var sidx := _first(e, Subsystems.Kind.SHIELD)
	var tidx := _first(e, Subsystems.Kind.THRUSTER)
	p.target_sub = tidx
	e.damage_typed(Subsystems.world_point(e, sidx), 0.5, 100000.0, Damage.Type.BEAM)
	await _ticks(3)
	_check("choice: another subsystem lost leaves the choice alone", p.target_sub == tidx, str(p.target_sub))
	e.damage_typed(Subsystems.world_point(e, tidx), 0.5, 100000.0, Damage.Type.BEAM)
	await _ticks(3)
	_check("choice: goes on to the next of its kind when the chosen one is lost", p.target_sub != tidx
			and Hud.subsystem_kind_of(e, p.target_sub) == Subsystems.Kind.THRUSTER, str(p.target_sub))
	for i in 8:
		if p.target_sub >= 0:
			e.damage_typed(Subsystems.world_point(e, p.target_sub), 0.5, 100000.0, Damage.Type.BEAM)
			await _ticks(3)
	_check("choice: none after the last of its kind", p.target_sub == -1 and not _kinds_of(e).has(Subsystems.Kind.THRUSTER), str(p.target_sub))
	_check("choice: the soft target stays", p.soft_target == e)
	p.free()
	e.free()


## A drone fires as often with a part chosen as without, and at that part.
func _test_drone() -> void:
	await _fresh()
	var p := _ship(0, Vector3.ZERO, false, 1, 0)
	var e := _ship(1, Vector3(0, 0, -300), false, 4, 0, false, 90)
	e.global_transform = Transform3D(Basis(Vector3.UP, PI / 2.0), Vector3(0, 0, -300))
	e.reset_physics_interpolation()
	p.soft_target = e
	var tidx := _first(e, Subsystems.Kind.THRUSTER)
	var fired: Array[int] = []
	var off := INF
	for idx: int in [-1, tidx]:
		p.target_sub = idx
		_proj.shots.clear()
		var d := Drone.spawn(_holder, p, "combat", Transform3D(Basis.IDENTITY, Vector3(0, 10, -180)), Vector3.ZERO)
		var nose := 0.0
		for i in 10:
			await _ticks(60)
			nose += rad_to_deg((-d.global_transform.basis.z).angle_to(Subsystems.world_point(e, tidx) - d.global_position)) / 10.0
		fired.append(_proj.shots.size())
		if idx >= 0:
			var part := Subsystems.world_point(e, idx)
			_check("drone: it goes for what its carrier's player chose", Subsystems.choice_for(d, e) == idx)
			_check("drone: its nose points at the part", nose < Tuning.g().pirate_fire_angle_deg, "%.1f deg" % nose)
			var sum := 0.0
			for sh in _proj.shots:
				var from := sh["from"] as Vector3
				var dir := (sh["vel"] as Vector3).normalized()
				sum += (from + dir * (part - from).dot(dir)).distance_to(part)
			off = sum / maxf(_proj.shots.size(), 1.0)
			p.sub_by_pilot = true
			_check("drone: not for what a pilot chose", Subsystems.choice_for(d, e) == -1)
			p.sub_by_pilot = false
		d.free()
	_check("drone: a chosen part does not silence it", fired[0] >= 10 and fired[1] * 2 >= fired[0], str(fired))
	_check("drone: its shots pass the part, not the middle", off < 12.0, "%.1f m of %.1f" % [off, Subsystems.world_point(e, tidx).distance_to(e.com_world())])
	p.free()
	e.free()


## The choice is kept for a while when the reticle slips off the target.
func _test_choice_waits() -> void:
	await _fresh()
	var p := _ship(0, Vector3.ZERO, false, 1, 1)
	var pc := PlayerController.new()
	_holder.add_child(pc)
	pc.ship = p
	var e := _ship(1, Vector3(0, 0, -300), true, 2, 0)
	await _ticks(30)
	var tidx := _first(e, Subsystems.Kind.THRUSTER)
	p.target_sub = tidx
	e.global_position = Vector3(300, 0, -300)
	await _ticks(30)
	_check("choice: off while the target is out of the reticle", p.soft_target == null and p.target_sub == -1, str(p.target_sub))
	e.global_position = Vector3(0, 0, -300)
	await _ticks(30)
	_check("choice: back with the target", p.soft_target == e and p.target_sub == tidx, str(p.target_sub))
	e.global_position = Vector3(300, 0, -300)
	await _ticks(int(PlayerController.SUB_WAIT_S * 80.0))   # the search runs every seventh frame, not every sixth
	e.global_position = Vector3(0, 0, -300)
	await _ticks(30)
	_check("choice: forgotten after a while", p.soft_target == e and p.target_sub == -1, str(p.target_sub))
	pc.free()
	p.free()
	e.free()


# --- today's code: items on mounts, wrecks, pirate nests, large NPCs ------------------------------

func _test_items_and_watch() -> void:
	await _fresh()
	var e := _ship(1, Vector3(0, 0, -200), true, 2, 1)
	var widx := _first(e, Subsystems.Kind.WEAPON)
	var cannon := Items.bases_for_block(Blocks.CANNON_S)[0]
	e.grid.items[e.grid.coords(widx)] = Items.make_id(cannon, 3)
	_check("items: a weapon with a part is the same anchor", _first(e, Subsystems.Kind.WEAPON) == widx and Subsystems.is_choice(e, widx))
	var scanned := Subsystems.anchor_indices(e.grid)
	_check("list: the watch's anchors are those of a scan", SubsystemWatch.of(e).anchors() == scanned and Subsystems.list(e).size() == scanned.size())
	e.damage_typed(Subsystems.world_point(e, widx), 0.5, 100000.0, Damage.Type.BEAM)
	await _ticks(3)
	_check("list: a lost anchor leaves the list", SubsystemWatch.of(e).anchors() == Subsystems.anchor_indices(e.grid)
		and not SubsystemWatch.of(e).anchors().has(widx) and _row(e, Subsystems.Kind.WEAPON).get("state", -1) == Subsystems.LOST)
	e.free()


func _test_wreck() -> void:
	await _fresh()
	var p := _ship(0, Vector3.ZERO, false, 1, 1)
	var e := _ship(1, Vector3(0, 0, -200), true, 2, 0)
	p.soft_target = e
	p.target_sub = _first(e, Subsystems.Kind.THRUSTER)
	e.alive = false
	_check("wreck: a dead ship is no focus, the aim goes back to the centre", Subsystems.focus(p) == null and Subsystems.aim_point(p, e) == e.com_world())
	var r := UiCommands.target_subsystem(p, "next")
	_check("wreck: next is refused", not r.ok and r.code == "invalid_target")
	p.free()
	e.free()


func _test_nest() -> void:
	await _fresh()
	var p := _ship(0, Vector3.ZERO, false, 1, 2)
	var drone := _ship(1, Vector3(20, 0, -100), false, 1, 0)
	var entry := {"id": "nest_test", "kind": NpcStation.Kind.NEST, "faction": "pirates", "pos": Vector3(0, 0, -600), "seed": 5, "size": 0}
	var ns := NpcStation.new()
	_holder.add_child(ns)
	ns.setup_npc(entry, StationComposer.compose(NpcStation.Kind.NEST, "pirates", 5, 0))
	await _ticks(2)
	var kinds := _kinds_of(ns)
	_check("nest: it has guns and a hangar to pick, and its core", kinds.has(Subsystems.Kind.WEAPON) and kinds.has(Subsystems.Kind.HANGAR) and kinds.has(Subsystems.Kind.CORE), str(kinds))
	p.soft_target = drone
	p.site_target = ns
	_check("nest: the picked nest in the reticle goes before a ship", Subsystems.focus(p) == ns)
	var seen: Array[int] = []
	for i in 6:
		UiCommands.target_subsystem(p, "next")
		if p.target_sub < 0:
			break
		seen.append(Subsystems.kind_of(ns.grid.cells[p.target_sub]))
	_check("nest: next walks its kinds, never the core", seen.has(Subsystems.Kind.WEAPON) and seen.has(Subsystems.Kind.HANGAR) and not seen.has(Subsystems.Kind.CORE), str(seen))
	var widx := _first(ns, Subsystems.Kind.WEAPON)
	p.target_sub = widx
	var sub := Subsystems.world_point(ns, widx)
	p.cmd_has_target = true
	p.aim_point = sub
	_check("nest: the guns' lead point is the chosen subsystem, not the soft target", p.weapons._gun_aim_point().distance_to(sub) < 0.01)
	_check("nest: the drone in the reticle keeps its centre", Subsystems.aim_point(p, drone) == drone.com_world())
	ns.damage_typed(sub, 0.5, 1000000.0, Damage.Type.BEAM)
	await _ticks(3)
	_check("nest: a turret shot away is DAMAGED or LOST in its row and the choice goes on to the next gun",
		p.target_sub != widx and Subsystems.is_choice(ns, p.target_sub) and (_row(ns, Subsystems.Kind.WEAPON).get("state", Subsystems.OK) as int) != Subsystems.OK, str(_row(ns, Subsystems.Kind.WEAPON)))
	p.free()
	drone.free()
	ns.free()


func _test_npc_pick() -> void:
	await _fresh()
	var p := _ship(0, Vector3.ZERO, true, 2, 1)
	var e := _ship(1, Vector3(0, 0, -200), false, 1, 1)
	var on := Subsystems.NPC_CYCLE_S - 0.5
	e.class_id = "corvette"
	Subsystems.npc_pick(e, p, on)
	_check("npc: a small ship keeps to the centre", e.target_sub == -1)
	e.class_id = "frigate"
	Subsystems.npc_pick(e, p, 1.0)
	_check("npc: a large one starts at the centre", e.target_sub == -1)
	Subsystems.npc_pick(e, p, on)
	_check("npc: then it goes for the shield generator", e.sub_by_pilot and Hud.subsystem_kind_of(p, e.target_sub) == Subsystems.Kind.SHIELD)
	e.soft_target = p
	_check("npc: and its aim point is there", Subsystems.aim_point(e, p).distance_to(Subsystems.world_point(p, e.target_sub)) < 1e-4)
	Subsystems.npc_pick(e, p, Subsystems.NPC_CYCLE_S + 1.0)
	_check("npc: back to the centre after its time", e.target_sub == -1)
	Subsystems.npc_pick(e, p, on + Subsystems.NPC_CYCLE_S)
	_check("npc: the next round it goes for the thrusters", Hud.subsystem_kind_of(p, e.target_sub) == Subsystems.Kind.THRUSTER)
	Subsystems.npc_pick(e, null, on)
	_check("npc: another target drops the pick", e.target_sub == -1)
	p.free()
	e.free()
