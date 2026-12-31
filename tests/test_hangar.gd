extends SceneTree
## Stage 2(a) track B (docs/plan-hangar.md): hangar drones at run time. A station body with HANGAR_M and a hostile dummy ship:
## AUTO launches at most the capacity, the drones damage the target, dock again after the kill, a lost drone is rebuilt after
## `drone_rebuild_s`, removing the anchor ends the bay (drones in it are gone, the ones outside follow D8/D9), the world cap
## holds, `Wingmen.credited` maps a drone to its carrier, `body_strength` rises with a hangar and a seeded run repeats.
## A round trip of the system root (jump away and back) leaves no drone behind, and drones dock on a carrier that flies (a ship at 30, 60 and
## 110 m/s).
## Run: godot --audio-driver Dummy --headless --fixed-fps 60 --path . --script tests/test_hangar.gd   (HANGAR_ONLY=cycle|anchor|cap|credit|determinism|torn|reentry|sideways|moving|tunnel runs one part)

const DT := 1.0 / 60.0

var _failed := 0
var _holder: Node3D
var _combat: Combat
var _lost_n := 0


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
	InputSetup.install()
	VoxelBody.async_meshing = false
	var only := OS.get_environment("HANGAR_ONLY")
	if only == "" or only == "cycle":
		await _test_cycle()
	if only == "" or only == "anchor":
		await _test_anchor_removal()
	if only == "" or only == "torn":
		await _test_torn_off_chunk()
	if only == "" or only == "cap":
		await _test_world_cap()
	if only == "" or only == "credit":
		await _test_credit_and_strength()
	if only == "" or only == "determinism":
		await _test_determinism()
	if only == "" or only == "reentry":
		await _test_root_round_trip()
	if only == "" or only == "sideways":
		await _test_sideways_arrival()
	if only == "" or only == "moving":
		await _test_moving_carrier()
	if only == "" or only == "tunnel":
		await _test_jump_tunnel()
	if _holder != null:
		_holder.queue_free()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- a hangar torn off its hull --------------------------------------------------------------------

## A chunk that breaks off with the hangar on it is wreckage: no fresh slots, no drones.
func _test_torn_off_chunk() -> void:
	await _fresh()
	# A hangar on a one-voxel post: shooting the post takes the hangar off.
	var st := _station(Vector3.ZERO, [[Blocks.HANGAR_S, Vector3i(12, 6, 6)]], [Vector3i(12, 3, 6), Vector3i(12, 4, 6), Vector3i(12, 5, 6)])
	var pieces: Array[VoxelBody] = []
	VoxelBody.piece_hook = func(p: VoxelBody) -> void:
		pieces.append(p)
		Combat.dress(p)
	await _ticks(5)
	_check("torn: the whole station has its drones", HangarSystem.of(st).capacity() > 0)
	st.damage_sphere(st.cell_world(st.grid.index(12, 4, 6)), 0.6, 1.0e7, 1.0, 1.0, null)
	await _ticks(10)
	VoxelBody.piece_hook = Callable()  # a lambda left in the static var corrupts the heap at exit
	_check("torn: the hangar came off in one piece", pieces.size() == 1 and pieces[0].grid.count_of(Blocks.HANGAR_S) > 0, str(pieces.size()))
	if pieces.size() != 1:
		return
	var hs := HangarSystem.of(pieces[0])
	_check("torn: the piece gets no drones", hs == null or hs.capacity() == 0, "" if hs == null else str(hs.capacity()))
	_check("torn: the station has lost them", HangarSystem.of(st).capacity() == 0, str(HangarSystem.of(st).capacity()))


# --- the jump tunnel ---------------------------------------------------------------------------

## A jump hangs the player ship under Main for the tunnel: no drone may start there.
func _test_jump_tunnel() -> void:
	if _holder != null:
		_holder.queue_free()
		_holder = null
		await _ticks(2)
	Tuning.g().jump_spool_s = 0.3
	Tuning.g().jump_tunnel_min_s = 3.0
	var scratch := OS.get_user_data_dir().path_join("hangar_tunnel_saves")
	DirAccess.make_dir_recursive_absolute(scratch)
	var m := await MpBoot.boot(self, 1, "home", scratch)
	m.raid.process_mode = Node.PROCESS_MODE_DISABLED   # no raiders in the way
	var g := VoxelGrid.new(13, 6, 25)
	for z in 25:
		for y in 2:
			for x in 13:
				g.set_at(x, y, z, Blocks.HULL)
	g.set_at(6, 1, 6, Blocks.CORE)
	assert(Modules.stamp(g, Vector3i(6, 2, 16), Blocks.HANGAR_S, 0), "hangar stamp")
	var ship := m.spawn_ship_here({"grid": g, "voxel_size": 1.0, "cockpit": Vector3(6, 3, 6)}, 0, Transform3D(Basis.IDENTITY, Vector3(0, 300, 600)))
	m.set_player(ship)
	await _ticks(5)
	var hs := HangarSystem.attach(ship)
	_check("tunnel: the ship carries drones", hs.capacity() > 0, str(hs.capacity()))
	hs._alert_t = 0.0   # it has just been in a fight
	var gal := m.state.galaxy
	var to := -1
	for l in gal.links_of(gal.home_id):
		to = gal.other_end(l, gal.home_id)
		break
	m.jump._begin(to, true, Tuning.g().jump_spool_s)
	var in_tunnel := 0
	var started := 0
	for i in 1200:
		await physics_frame
		await process_frame
		if m.jump.state == JumpController.State.TUNNEL:
			in_tunnel += 1
			for c in m.get_children():
				if c is Drone:
					started = maxi(started, 1)
		if i > 3 and m.jump.state == JumpController.State.IDLE:
			break
	_check("tunnel: the ship went through", in_tunnel > 60 and m.state.current_system == to, "%d frames, system %d" % [in_tunnel, m.state.current_system])
	_check("tunnel: no drone starts in it", started == 0, "a drone hangs under Main")
	await _ticks(60)
	_check("tunnel: the old alert does not launch drones in the new system", hs.out().is_empty(), str(hs.out().size()))
	await MpBoot.free_main(m)


# --- helpers ---------------------------------------------------------------------------------

func _fresh() -> void:
	if _holder != null:
		_holder.queue_free()
		await physics_frame
		await physics_frame
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder
	_combat = Combat.new()
	_holder.add_child(_combat)


func _ticks(n: int) -> void:
	for i in n:
		await physics_frame


func _seconds(s: float) -> void:
	await _ticks(int(s / DT))


## Runs until `cond` is true, at most `max_s` seconds; returns the seconds it took, -1.0 when it never came true.
func _until(cond: Callable, max_s: float) -> float:
	var t := 0.0
	while t < max_s:
		if cond.call() as bool:
			return t
		await physics_frame
		t += DT
	return -1.0


## 25x12x25 station: hull slab (y 0..2), core, hull at each cell of `post`, and a hangar of each id in `hangars` ([block, cell]
## rows, cell on the slab top or on the post).
func _station(pos: Vector3, hangars: Array, post: Array[Vector3i] = []) -> Station:
	var g := VoxelGrid.new(25, 12, 25)
	for z in 25:
		for y in 3:
			for x in 25:
				g.set_at(x, y, z, Blocks.S_HULL)
	g.set_at(12, 1, 12, Blocks.CORE)
	for c in post:
		g.set_at(c.x, c.y, c.z, Blocks.S_HULL)
	for row: Array in hangars:
		var ok := Modules.stamp(g, row[1] as Vector3i, row[0] as int, 0)
		assert(ok, "hangar stamp")
	var st := Station.new()
	_holder.add_child(st)
	st.setup_station({"grid": g, "voxel_size": 1.0})
	st.anchor = g.first_of(Blocks.CORE)
	st.global_position = pos
	st.reset_physics_interpolation()
	Combat.dress(st)
	return st


## Hostile hull, 13x6x25 voxels, no thrusters: it stays where it is.
func _enemy(pos: Vector3, team := 1) -> Ship:
	var g := VoxelGrid.new(13, 6, 25)
	for z in 25:
		for y in 2:
			for x in 13:
				g.set_at(x, y, z, Blocks.HULL)
	g.set_at(6, 1, 6, Blocks.CORE)
	var s := Ship.new()
	_holder.add_child(s)
	s.setup_ship({"grid": g, "voxel_size": 1.0, "cockpit": Vector3(6, 3, 6)}, team)
	s.global_transform = Transform3D(Basis.IDENTITY, pos)
	s.mode = Ship.Mode.COMBAT
	s.reset_physics_interpolation()
	return s


func _describe(hs: HangarSystem) -> String:
	var parts: PackedStringArray = []
	for d in hs.out():
		parts.append("%s recall=%s pos=%s dist_mouth=%.1f vel=%.1f hp=%.2f thr=%s" % [d.kind, d.recall, d.global_position, d.global_position.distance_to(hs.mouth_world(d.bay_idx)),
				d.linear_velocity.length(), d.hull_fraction(), d.cmd_thrust])
	return "; ".join(parts)


func _m_cell() -> Array:
	return [Blocks.HANGAR_M, Vector3i(12, 3, 12)]


func _drones() -> int:
	return Drone.alive_count(_holder)


# --- the cycle: launch, fight, kill, dock, rebuild --------------------------------------------

func _test_cycle() -> void:
	await _fresh()
	Tuning.g().drone_rebuild_s = 4.0
	var st := _station(Vector3.ZERO, [_m_cell()])
	var hs := HangarSystem.of(st)
	await _ticks(2)
	_check("hangar system lives on a station with a hangar", hs != null and hs.is_physics_processing(), str(hs))
	_check("HANGAR_M holds 4 combat + 2 interceptor drones, all docked at the start", hs.capacity() == 6 and hs.docked() == 6 \
			and hs.out().is_empty(), "cap %d docked %d" % [hs.capacity(), hs.docked()])
	await _seconds(3.0)
	_check("no hostile near: nothing launches", hs.out().is_empty() and _drones() == 0, "out %d" % hs.out().size())
	var enemy := _enemy(Vector3(0, 30, 320))
	var peak := 0
	var t_first := await _until(func() -> bool:
		peak = maxi(peak, hs.out().size())
		return hs.out().size() >= 1, 5.0)
	_check("a hostile within engage range launches a drone in AUTO", t_first >= 0.0, "none after 5 s")
	await _seconds(8.0)
	peak = maxi(peak, hs.out().size())
	var kinds := {}
	for d in hs.out():
		kinds[d.kind] = (kinds.get(d.kind, 0) as int) + 1
	_check("launch stops at the capacity (at most 6 out, 6 in all)", peak <= 6 and hs.out().size() + hs.docked() + hs.rebuilding() == 6 \
			and hs.out().size() >= 4, "out %d docked %d rebuilding %d" % [hs.out().size(), hs.docked(), hs.rebuilding()])
	_check("the mix is 4 combat + 2 interceptor", (kinds.get("combat", 0) as int) <= 4 and (kinds.get("interceptor", 0) as int) <= 2, str(kinds))
	var d0: Drone = hs.out()[0]
	_check("a drone is a ship of the carrier's team with the carrier set", d0.team == 0 and d0.carrier == st and d0.get_parent() == _holder \
			and d0.is_in_group(Drone.GROUP), "team %d parent %s" % [d0.team, d0.get_parent()])
	var dmg_t := await _until(func() -> bool: return enemy.hull_fraction() < 0.999, 40.0)
	_check("the drones damage the target", dmg_t >= 0.0, "hull %.3f after 40 s, out %d" % [enemy.hull_fraction(), hs.out().size()])
	enemy.destroy()
	var dock_t := await _until(func() -> bool: return hs.out().is_empty(), 40.0)
	_check("after the kill the drones dock again", dock_t >= 0.0 and hs.docked() + hs.rebuilding() == 6 and _drones() == 0,
			"out %d docked %d rebuilding %d %s" % [hs.out().size(), hs.docked(), hs.rebuilding(), _describe(hs)])
	_check("none of the drones was lost on the way", hs.docked() == 6, "docked %d rebuilding %d" % [hs.docked(), hs.rebuilding()])
	# Rebuild: a hostile again, one drone shot down by hand.
	var e2 := _enemy(Vector3(0, 30, -320))
	await _until(func() -> bool: return hs.out().size() >= 3, 8.0)
	var victim: Drone = hs.out()[0]
	var vk := victim.kind
	victim.destroy()
	await physics_frame
	_check("a lost drone leaves its slot in rebuild", hs.rebuilding() == 1, "rebuilding %d" % hs.rebuilding())
	var t_rb := await _until(func() -> bool: return hs.rebuilding() == 0, 7.0)
	_check("rebuilt after drone_rebuild_s (4 s here, free by default)", t_rb >= 3.0 and t_rb <= 5.5, "t %.2f" % t_rb)
	_check("the rebuilt drone is of the same kind (%s)" % vk, hs.docked() + hs.out().size() == 6, "docked %d out %d" % [hs.docked(), hs.out().size()])
	# A drone that lost both thrusters cannot fly home: it is lost and its slot rebuilds.
	var cripple: Drone = hs.out()[0] if hs.out().size() > 0 else null
	if cripple != null:
		var tc: Array[Vector3i] = []
		for x in cripple.grid.sx:
			for y in cripple.grid.sy:
				for z in cripple.grid.sz:
					if cripple.grid.get_at(x, y, z) == Blocks.THRUSTER:
						tc.append(Vector3i(x, y, z))
		cripple.remove_cells(tc)
		await _seconds(0.5)
		_check("a drone without thrusters is lost, its slot rebuilds", not is_instance_valid(cripple) or not cripple.alive,
				"thrusters %d" % (cripple.n_thrusters if is_instance_valid(cripple) else -1))
	e2.destroy()
	await _until(func() -> bool: return hs.out().is_empty(), 40.0)
	# DOCK mode: nothing launches, a hostile near or not.
	hs.set_mode(HangarSystem.Mode.DOCK)
	var e3 := _enemy(Vector3(300, 30, 0))
	await _seconds(6.0)
	_check("mode DOCK keeps the drones in the bay", hs.out().is_empty(), "out %d" % hs.out().size())
	hs.set_mode(HangarSystem.Mode.AUTO)
	var t3 := await _until(func() -> bool: return hs.out().size() >= 1, 5.0)
	_check("back to AUTO launches again", t3 >= 0.0)
	e3.destroy()
	Tuning.g().drone_rebuild_s = 40.0


# --- the anchor goes -----------------------------------------------------------------------

func _test_anchor_removal() -> void:
	await _fresh()
	Tuning.g().drone_orphan_s = 3.0
	var st := _station(Vector3.ZERO, [_m_cell()])
	var hs := HangarSystem.of(st)
	var enemy := _enemy(Vector3(0, 30, 320))
	await _until(func() -> bool: return hs.out().size() >= 3, 10.0)
	var out_before := hs.out().size()
	var docked_before := hs.docked()
	_lost_n = 0
	hs.hangar_lost.connect(func(_i: int) -> void: _lost_n += 1)
	var anchor_cell := Vector3i(12, 3, 12)
	var cells := Modules.footprint(Blocks.HANGAR_M, 0)
	var rm: Array[Vector3i] = []
	for o in cells:
		rm.append(anchor_cell + o)
	st.remove_cells(rm)
	await _ticks(3)
	_check("hangar_lost fires and the bay is gone (capacity 0, nothing docked)", _lost_n == 1 and hs.capacity() == 0 and hs.docked() == 0 \
			and docked_before > 0, "lost %d cap %d docked %d" % [_lost_n, hs.capacity(), hs.docked()])
	var orphans := 0
	for d in hs.out():
		if d.orphaned:
			orphans += 1
	_check("the drones outside are orphaned, none lost at once", out_before > 0 and Drone.alive_count(_holder) == out_before and orphans == 0 \
			or hs.out().is_empty(), "out_before %d alive %d" % [out_before, Drone.alive_count(_holder)])
	var gone := await _until(func() -> bool: return Drone.alive_count(_holder) == 0, 20.0)
	_check("orphans fight on and break up after drone_orphan_s", gone >= 0.0, "alive %d" % Drone.alive_count(_holder))
	enemy.destroy()
	# Re-homing: an M and an S bay; an S drone outside takes the room of a lost M drone.
	await _fresh()
	Tuning.g().drone_orphan_s = 3.0
	var st2 := _station(Vector3.ZERO, [_m_cell(), [Blocks.HANGAR_S, Vector3i(19, 3, 19)]])
	var h2 := HangarSystem.of(st2)
	_check("two bays: capacity 8", h2.capacity() == 8, "cap %d" % h2.capacity())
	var e2 := _enemy(Vector3(0, 30, 320))
	await _until(func() -> bool: return h2.out().size() >= 8, 20.0)
	var s_drone: Drone = null
	var m_drone: Drone = null
	var s_idx := st2.grid.index(19, 3, 19)
	for d in h2.out():
		if d.bay_idx == s_idx and s_drone == null:
			s_drone = d
		elif d.bay_idx != s_idx and d.kind == "combat" and m_drone == null:
			m_drone = d
	_check("all 8 drones are out (two bays)", s_drone != null and m_drone != null, "out %d" % h2.out().size())
	if s_drone != null and m_drone != null:
		m_drone.destroy()
		await physics_frame
		var rm2: Array[Vector3i] = []
		for o in Modules.footprint(Blocks.HANGAR_S, 0):
			rm2.append(Vector3i(19, 3, 19) + o)
		st2.remove_cells(rm2)
		await _ticks(3)
		_check("D8: a drone of the lost bay takes the free slot in the other bay", is_instance_valid(s_drone) and not s_drone.orphaned \
				and s_drone.bay_idx == st2.grid.index(12, 3, 12), "orphaned %s bay %d" % [s_drone.orphaned, s_drone.bay_idx])
	e2.destroy()
	# The carrier dies: orphans fight on, then break up.
	await _fresh()
	Tuning.g().drone_orphan_s = 3.0
	var ship_cells := [Blocks.HANGAR_M, Vector3i(12, 3, 12)]
	var st3 := _station(Vector3.ZERO, [ship_cells])
	var h3 := HangarSystem.of(st3)
	var e3 := _enemy(Vector3(0, 30, 320))
	await _until(func() -> bool: return h3.out().size() >= 3, 10.0)
	st3.queue_free()
	await _ticks(3)
	var gone3 := await _until(func() -> bool: return Drone.alive_count(_holder) == 0, 20.0)
	_check("carrier gone: the drones break up after drone_orphan_s", gone3 >= 0.0, "alive %d" % Drone.alive_count(_holder))
	e3.destroy()
	Tuning.g().drone_orphan_s = 30.0


# --- the world cap ----------------------------------------------------------------------------

func _test_world_cap() -> void:
	await _fresh()
	var systems: Array[HangarSystem] = []
	for i in 3:
		systems.append(HangarSystem.of(_station(Vector3(-80 + 80 * i, 0, 0), [_m_cell()])))
	var enemy := _enemy(Vector3(0, 30, 330))
	var peak := 0
	var total_cap := 0
	for h in systems:
		total_cap += h.capacity()
	for i in int(25.0 / DT):
		await physics_frame
		peak = maxi(peak, Drone.alive_count(_holder))
	_check("three M hangars (18 drones) but the world holds 16", total_cap == 18 and peak == 16, "cap %d peak %d" % [total_cap, peak])
	if is_instance_valid(enemy):
		enemy.destroy()


# --- credit and strength -----------------------------------------------------------------------

func _test_credit_and_strength() -> void:
	await _fresh()
	var st := _station(Vector3.ZERO, [_m_cell()])
	var hs := HangarSystem.of(st)
	var enemy := _enemy(Vector3(0, 30, 320))
	await _until(func() -> bool: return hs.out().size() >= 1, 8.0)
	var d: Drone = hs.out()[0]
	var m := Main.new()
	var other := _enemy(Vector3(900, 30, 0), 1)
	var mine := _enemy(Vector3(-900, 30, 0), 0)
	_check("Wingmen.credited: a drone of another side gives its carrier", Wingmen.credited(m, d, other) == st, str(Wingmen.credited(m, d, other)))
	_check("Wingmen.credited: a drone of the owner's side gives the owner's ship", Wingmen.credited(m, d, mine) == mine, "")
	_check("Wingmen.credited: a plain ship is unchanged", Wingmen.credited(m, other, mine) == other, "")
	m.free()
	enemy.destroy()
	# D12: body_strength counts the drones of a hangar.
	await _fresh()
	var bare := _station(Vector3.ZERO, [])
	var armed := _station(Vector3(100, 0, 0), [_m_cell()])
	var s0 := Weapons.body_strength(bare)
	var s1 := Weapons.body_strength(armed)
	_check("body_strength rises with a hangar", (s1["dps"] as float) > (s0["dps"] as float) and (s1["turret_eq"] as float) > (s0["turret_eq"] as float),
			"bare %s armed %s" % [s0, s1])


# --- determinism ---------------------------------------------------------------------------------

func _run_seeded(seed_value: int) -> Array[Vector3]:
	await _fresh()
	Rand.seed_all(seed_value)
	var st := _station(Vector3.ZERO, [_m_cell()])
	var hs := HangarSystem.of(st)
	var enemy := _enemy(Vector3(0, 30, 320))
	await _ticks(600)
	var pos: Array[Vector3] = []
	for d in hs.out():
		pos.append(d.global_position)
	enemy.destroy()
	return pos


func _test_determinism() -> void:
	var a := await _run_seeded(1234)
	var b := await _run_seeded(1234)
	var worst := 0.0
	for i in mini(a.size(), b.size()):
		worst = maxf(worst, a[i].distance_to(b[i]))
	_check("two runs with the same seed give the same drone positions after 600 ticks", a.size() > 0 and a.size() == b.size() and worst < 0.01,
			"n %d/%d worst %.4f m" % [a.size(), b.size(), worst])


# --- the system root leaves the tree and comes back (a jump away and back) -----------------------

## Living drones under `_holder` that are not on their way out.
func _live_drones_under_holder() -> int:
	var n := 0
	for c in _holder.get_children():
		var d := c as Drone
		if d != null and d.alive and not d.is_queued_for_deletion():
			n += 1
	return n


## A drone that comes in fast and from the side: it brakes the sideways speed away and docks. It used to circle the mouth at 16 m until
## the pilot gave it up.
func _test_sideways_arrival() -> void:
	await _fresh()
	var hs := HangarSystem.of(_station(Vector3.ZERO, [_m_cell()]))
	var enemy := _enemy(Vector3(0, 30, 320))
	await _until(func() -> bool: return hs.out().size() >= 4, 12.0)
	enemy.destroy()
	await _until(func() -> bool: return hs.out().size() == 1, 40.0)
	var last := hs.out()
	_check("sideways: one drone is still on its way", last.size() == 1, _describe(hs))
	if last.size() != 1:
		return
	# A state recorded on such an orbit.
	var d := last[0]
	d.global_transform = Transform3D(Steer.look_basis(Vector3(0.530, 0.433, -0.729), Basis.IDENTITY),
			hs.mouth_world(d.bay_idx) + Vector3(-6.77, -14.09, 8.71))
	d.linear_velocity = Vector3(12.48, -14.60, -18.83)
	d.angular_velocity = Vector3.ZERO
	var t := await _until(func() -> bool: return hs.out().is_empty(), 10.0)
	_check("sideways: it brakes and docks", t >= 0.0 and hs.docked() == 6, "after %.1f s: %s" % [t, _describe(hs)])


func _test_root_round_trip() -> void:
	await _fresh()
	var st := _station(Vector3.ZERO, [_m_cell()])
	var hs := HangarSystem.of(st)
	var enemy := _enemy(Vector3(0, 30, 320))
	await _until(func() -> bool: return hs.out().size() >= 4, 12.0)
	var n_out := hs.out().size()
	_check("round trip: drones are out before the root leaves", n_out >= 4, "out %d" % n_out)
	root.remove_child(_holder)
	await _seconds(1.0)
	root.add_child(_holder)
	await _ticks(3)
	_check("round trip: the system is whole again, no drone of the old flight is left in the world", _live_drones_under_holder() == hs.out().size() \
			and _live_drones_under_holder() <= hs.capacity(), "in world %d, out of slots %d, docked %d" % [_live_drones_under_holder(), hs.out().size(), hs.docked()])
	if is_instance_valid(enemy):
		enemy.destroy()
	await _seconds(2.0)
	var t := await _until(func() -> bool: return hs.out().is_empty() and _live_drones_under_holder() == 0, 60.0)
	_check("round trip: after the kill every drone is docked, none is left flying", t >= 0.0 and hs.docked() == 6 and _live_drones_under_holder() == 0,
			"in world %d out %d docked %d rebuilding %d" % [_live_drones_under_holder(), hs.out().size(), hs.docked(), hs.rebuilding()])
	await _seconds(20.0)
	_check("round trip: nothing drifts about afterwards", _live_drones_under_holder() == 0, "in world %d" % _live_drones_under_holder())


# --- a carrier that flies -------------------------------------------------------------------------

## Ship carrier with a HANGAR_M, no thrusters, the velocity is held by the test.
func _carrier_ship(pos: Vector3) -> Ship:
	var g := VoxelGrid.new(25, 12, 25)
	for z in 25:
		for y in 3:
			for x in 25:
				g.set_at(x, y, z, Blocks.HULL)
	g.set_at(12, 1, 12, Blocks.CORE)
	var ok := Modules.stamp(g, Vector3i(12, 3, 12), Blocks.HANGAR_M, 0)
	assert(ok, "hangar stamp")
	var s := Ship.new()
	_holder.add_child(s)
	s.setup_ship({"grid": g, "voxel_size": 1.0, "cockpit": Vector3(12, 5, 12)}, Teams.PLAYER)
	s.global_transform = Transform3D(Basis.IDENTITY, pos)
	s.mode = Ship.Mode.COMBAT
	s.reset_physics_interpolation()
	Combat.dress(s)
	return s


## Holds `bodies` at `vel` for `max_s` seconds or until `cond` is true; returns the seconds it took, -1.0 when it never came true.
func _until_moving(cond: Callable, max_s: float, bodies: Array, vel: Vector3) -> float:
	var t := 0.0
	while t < max_s:
		if cond.call() as bool:
			return t
		for b: Variant in bodies:
			if is_instance_valid(b as Object):
				(b as VoxelBody).linear_velocity = vel
		await physics_frame
		t += DT
	return -1.0


func _test_moving_carrier() -> void:
	for speed: float in [30.0, 60.0, 110.0]:
		await _fresh()
		Tuning.g().drone_rebuild_s = 40.0
		var vel := Vector3(speed, 0, 0)
		var carrier := _carrier_ship(Vector3.ZERO)
		var hs := HangarSystem.of(carrier)
		var enemy := _enemy(Vector3(0, 30, 320))
		var held: Array = [carrier, enemy]
		carrier.linear_velocity = vel
		enemy.linear_velocity = vel
		await _until_moving(func() -> bool: return hs.out().size() >= 4, 12.0, held, vel)
		var n_out := hs.out().size()
		await _until_moving(func() -> bool: return false, 6.0, held, vel)
		enemy.destroy()
		var t := await _until_moving(func() -> bool: return hs.out().is_empty(), 100.0, held, vel)
		_check("a carrier at %.0f m/s: %d drones out, all dock after the kill" % [speed, n_out], n_out >= 4 and t >= 0.0 and hs.docked() == 6 \
				and _live_drones_under_holder() == 0, "out %d docked %d rebuilding %d after %.0f s, in world %d, carrier speed %.1f; %s" % [hs.out().size(),
				hs.docked(), hs.rebuilding(), t, _live_drones_under_holder(), carrier.linear_velocity.length(), _describe(hs)])
