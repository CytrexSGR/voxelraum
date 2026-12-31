extends SceneTree
## Gate travel, jump drive, system spaces, bounds, asteroid generator. Real Main scene, headless. Run:
## godot --audio-driver Dummy --headless --path . --script tests/test_travel.gd
## Optional: -- --only=gen | bounds | gate | locked | pirates | drive

var _failed := 0
var _main: Main
var _arrived: Array[Dictionary] = []


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	StartScreen.shown = true
	_run.call_deferred()


func _run() -> void:
	await process_frame
	var only := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--only="):
			only = a.substr(7)
	if only == "" or only == "gen":
		_test_generator()
	if only == "" or only == "bounds":
		await _boot()
		await _test_bounds()
	if only == "" or only == "gate":
		await _boot()
		await _test_gate_round_trip()
		var kept := _hull()
		await _boot()   # a new or a loaded game replaces the scene
		_check("hulls: dropped with the game", _hull() != kept)
	if only == "" or only == "locked":
		await _boot()
		await _test_locked_and_damaged()
	if only == "" or only == "pirates":
		await _boot()
		await _test_pirates()
	if only == "" or only == "drive":
		await _boot()
		await _test_drive()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _boot() -> void:
	if _main != null:
		_main.queue_free()
		await process_frame
		await process_frame
	Tuning.g().gate_charge_s = 0.2
	Tuning.g().jump_tunnel_min_s = 0.3
	Tuning.g().jump_spool_s = 0.4
	_main = (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(_main)
	await physics_frame
	await physics_frame
	_arrived.clear()
	_main.jump.travel_finished.connect(func(id: int) -> void:
		var sp := _main.system
		var gp := _main.player.global_position
		_arrived.append({"id": id, "pos": gp, "parent": _main.player.get_parent(), "space": sp}))


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _wait_idle(max_frames: int) -> bool:
	var i := 0
	while i < max_frames:
		await physics_frame
		i += 1
		if _main.jump.state == JumpController.State.IDLE and i > 3:
			return true
	return false


## A prepared hull of a design of this test: the cache hands the same one out until it is emptied.
func _hull() -> HullBuild:
	var g := VoxelGrid.new(3, 3, 3)
	g.set_at(1, 1, 1, Blocks.HULL)
	return HullBuild.of(g, 0.5, FactionKits.PLAYER, FactionKits.get_kit(FactionKits.PLAYER).role_layer())


func _hash_bytes(b: PackedByteArray) -> int:
	return hash(b)


# --- generator ---------------------------------------------------------------------

func _test_generator() -> void:
	# Baseline of `make` before the refactor (commit 9b5afe6): cells hash, shade hash, count.
	var base := {[6, 1]: [651680184, 2078492682, 476], [12, 7]: [3683931173, 1972333444, 3830],
		[20, 7]: [2941657555, 4062734126, 18044], [5, 200]: [4231436081, 736742463, 292]}
	for k: Array in base:
		var bg := AsteroidGen.make(k[0] as int, k[1] as int)
		var want: Array = base[k]
		_check("make byte-identical %s" % [k], hash(bg.cells) == (want[0] as int) and hash(bg.shade) == (want[1] as int) and bg.count == (want[2] as int))
	var a := AsteroidGen.make(14, 4242)
	var b := AsteroidGen.make(14, 4242)
	_check("make deterministic", _grid_hash(a) == _grid_hash(b))
	var ores1 := {Blocks.IRON: 0.3}
	var w1 := AsteroidGen.make_with(14, 4242, ores1)
	var w2 := AsteroidGen.make_with(14, 4242, ores1)
	_check("make_with deterministic", _grid_hash(w1) == _grid_hash(w2))
	var ores2 := {Blocks.TITANIUM_ORE: 0.2, Blocks.IRON: 0.1, Blocks.IRIDIUM_ORE: 0.1, Blocks.CRYSTAL: 0.05}
	var w3 := AsteroidGen.make_with(14, 4242, ores2)
	_check("make_with differs by ore dict", _grid_hash(w1) != _grid_hash(w3))
	_check("make_with titanium present", w3.count_of(Blocks.TITANIUM_ORE) > 0, "no titanium")
	_check("make_with iridium present", w3.count_of(Blocks.IRIDIUM_ORE) > 0, "no iridium")
	_check("make_with crystal present", w3.count_of(Blocks.CRYSTAL) > 0, "no crystal")
	_check("make_with iron present", w1.count_of(Blocks.IRON) > 0, "no iron")
	_check("make_with no titanium unasked", w1.count_of(Blocks.TITANIUM_ORE) == 0)
	_check("make unchanged by make_with", _grid_hash(AsteroidGen.make(14, 4242)) == _grid_hash(a))
	var d := SystemContent.describe(_gal().get_system(1), _gal())
	var r0: Dictionary = d.rocks[0]
	var g1 := AsteroidGen.make_with(r0["radius"] as int, r0["seed"] as int, r0["ores"] as Dictionary)
	var g2 := AsteroidGen.make_with(r0["radius"] as int, r0["seed"] as int, r0["ores"] as Dictionary)
	_check("same def same rock bytes", g1.cells == g2.cells)


func _gal() -> Galaxy:
	return GameState.new_game(1).galaxy


func _grid_hash(g: VoxelGrid) -> int:
	return hash(g.cells)


# --- bounds ------------------------------------------------------------------------

func _test_bounds() -> void:
	var t := Tuning.g()
	_check("bound zero inside", Main.bound_force(Vector3(t.system_hard_bound - 10.0, 0, 0), 2.0) == Vector3.ZERO)
	var pos := Vector3(t.system_hard_bound + 200.0, 0, 0)
	var f := Main.bound_force(pos, 2.0)
	_check("bound inward", f.x < 0.0 and absf(f.y) < 0.001, str(f))
	_check("bound magnitude", is_equal_approx(f.length(), t.bound_push_accel * 2.0 * 2.0), str(f.length()))
	var far := Main.bound_force(Vector3(t.system_hard_bound * 20.0, 0, 0), 1.0)
	_check("bound capped", is_equal_approx(far.length(), t.bound_push_accel * 4.0), str(far.length()))
	var p := _main.player
	p.global_position = Vector3(t.system_hard_bound + 200.0, 0, 0)
	p.linear_velocity = Vector3.ZERO
	await _frames(60)
	_check("player pushed inward", p.linear_velocity.x < -1.0, str(p.linear_velocity))


# --- gate round trip ---------------------------------------------------------------

func _open_neighbour() -> Dictionary:
	var gal := _main.state.galaxy
	var best := {}
	for l in gal.links_of(gal.home_id):
		if not gal.lane_open(l, _main.state):
			continue
		var other := gal.other_end(l, gal.home_id)
		var info := gal.get_system(other)
		if best.is_empty() or info.type == SystemInfo.Type.TRADE_HUB:
			best = l
			if info.type == SystemInfo.Type.TRADE_HUB:
				break
	return best


func _home_gate(link_id: int) -> Gate:
	for g in _main.system.gates():
		if g.link_id == link_id:
			return g
	return null


## Puts the player 20 m behind the ring, then 10 m in front of it along the gate axis (a crossing).
func _cross(g: Gate) -> void:
	var axis := g.global_transform.basis.z
	_main.player.global_position = g.global_position - axis * 20.0
	_main.player.linear_velocity = Vector3.ZERO
	await _frames(3)
	_main.player.global_position = g.global_position + axis * 10.0
	await _frames(2)


func _test_gate_round_trip() -> void:
	var m := _main
	var gal := m.state.galaxy
	var link := _open_neighbour()
	_check("open neighbour exists", not link.is_empty())
	if link.is_empty():
		return
	var other := gal.other_end(link, gal.home_id)
	var lid := gal.links.find(link)
	var hg := _home_gate(lid)
	_check("home has a gate for the link", hg != null)
	if hg == null:
		return
	_check("home gate far out", hg.global_position.length() > Tuning.g().system_soft_bound * 0.5, str(hg.global_position.length()))
	var home_root := m.home_root
	var cell_hash := _grid_hash(m.station.grid)
	var sentinel := "sentinel_test_item"
	m.station.storage[sentinel] = 7
	var lights0 := m._lights.candidate_count()
	var raider := Ship.new()
	home_root.add_child(raider)
	raider.setup_ship(Blueprints.pirate(), 1)
	m.pirate = raider
	m.hud.pirate = raider
	m.turrets.beams.append({"hit": false, "from": Vector3.ZERO, "to": Vector3.ONE})
	_check("home has its traffic", m.traffic.system_id() == gal.home_id, str(m.traffic.system_id()))
	var built := _hull()
	_check("hulls: kept while the system stands", _hull() == built)
	await _cross(hg)
	_check("charge started", m.jump.state != JumpController.State.IDLE and m.jump.target == other, str(m.jump.state))
	var ok := await _wait_idle(2400)
	_check("travel finished", ok and _arrived.size() == 1, "arrived=%d" % _arrived.size())
	if _arrived.size() != 1:
		return
	var a := _arrived[0]
	_check("current system updated", m.state.current_system == other)
	_check("visited updated", m.state.visited.has(other))
	_check("player under system", (a["parent"] as Node) == m.system and m.player.get_parent() == m.system)
	_check("system is not home root", m.system != home_root)
	_check("home detached while away", not home_root.is_inside_tree())
	_check("no raider reference survives the departure", m.pirate == null and m.hud.pirate == null)
	_check("leaving a live raider behind is no kill", m.hud._pirate_done_at < 0.0, "done_at %.2f" % m.hud._pirate_done_at)
	_check("turret beams cleared when leaving", m.turrets.beams.is_empty(), str(m.turrets.beams.size()))
	_check("hulls: dropped with the system left", _hull() != built)
	var old_phase := m.raid.phase
	m.raid.phase = RaidDirector.Phase.WARNING
	await _frames(3)
	_check("away: no frozen raid warning state", m.pirate_phase == Main.PiratePhase.WAITING, str(m.pirate_phase))
	m.raid.phase = old_phase
	raider.queue_free()
	var back_id := Galaxy.gate_id(lid, other)
	var paired: Gate = null
	for g in m.system.gates():
		if g.gate_id == back_id:
			paired = g
	_check("paired gate exists", paired != null)
	if paired != null:
		var want := paired.exit_transform().origin
		_check("arrival at paired exit", (a["pos"] as Vector3).distance_to(want) < 1.0, "%s vs %s" % [a["pos"], want])
		_check("exit velocity", m.player.linear_velocity.length() > 1.0)
		await _cross(paired)
		var ok2 := await _wait_idle(2400)
		_check("return finished", ok2 and _arrived.size() == 2)
		_check("home back", m.state.current_system == gal.home_id and m.system == home_root and home_root.is_inside_tree())
		_check("home traffic is back after the return", m.traffic.system_id() == gal.home_id, "traffic flies system %d" % m.traffic.system_id())
		_check("home lights tracked again after the return", lights0 > 0 and m._lights.candidate_count() >= lights0, "%d -> %d" % [lights0, m._lights.candidate_count()])
		_check("station hash identical", _grid_hash(m.station.grid) == cell_hash)
		_check("sentinel item kept", (m.station.storage.get(sentinel, 0) as int) == 7)
		await _frames(2)
		var q := PhysicsRayQueryParameters3D.create(m.player.global_position, m.station.global_position)
		var hit := m.player.get_world_3d().direct_space_state.intersect_ray(q)
		_check("home colliders answer", not hit.is_empty())
		var r := Ship.new()
		m.home_root.add_child(r)
		r.setup_ship(Blueprints.pirate(), 1)
		r.global_transform = Transform3D(Basis.IDENTITY, m.station.global_position + Vector3(0, 0, -120))
		r.mode = Ship.Mode.COMBAT
		r.can_sleep = false
		r.reset_physics_interpolation()
		await _frames(240)
		_check("turret damages a raider after the return", r.hull_fraction() < 0.95, "hull %.3f" % r.hull_fraction())
	else:
		return


# --- locked / damaged --------------------------------------------------------------

func _test_locked_and_damaged() -> void:
	var m := _main
	var gal := m.state.galaxy
	var link := _open_neighbour()
	if link.is_empty():
		_check("open neighbour exists", false)
		return
	var lid := gal.links.find(link)
	var hg := _home_gate(lid)
	link["state"] = Galaxy.Lane.LOCKED
	link["faction"] = "cranefolk"
	link["rep"] = 10
	var reason := m.jump.lane_block(hg)
	_check("locked reason", reason == "Locked: Cranefolk reputation 10 (you: 0)", reason)
	var notes: Array[String] = []
	m.events.notify.connect(func(text: String, _l: int, _s: String) -> void: notes.append(text))
	m.jump.apply_lane_state(hg)
	_check("gate label set", hg.label == reason, hg.label)
	await _cross(hg)
	_check("locked: no charge", m.jump.state == JumpController.State.IDLE)
	_check("locked: notified", notes.has(reason), str(notes))
	var axis := hg.global_transform.basis.z
	_check("locked: bounced in front", (m.player.global_position - hg.global_position).dot(axis) < 0.0)
	m.state.add_rep("cranefolk", 10)
	_check("locked: open after rep", m.jump.lane_block(hg) == "", m.jump.lane_block(hg))
	link["state"] = Galaxy.Lane.DAMAGED
	var r2 := m.jump.lane_block(hg)
	_check("damaged reason", r2 == "Damaged: repair mission needed", r2)
	m.state.repaired_links[lid] = true
	_check("damaged: open after repair", m.jump.lane_block(hg) == "", m.jump.lane_block(hg))
	m.jump.apply_lane_state(hg)
	await _cross(hg)
	_check("repaired gate charges", m.jump.state != JumpController.State.IDLE)
	await _wait_idle(2400)


# --- pirates, nest -----------------------------------------------------------------

func _find_system(t: int) -> SystemInfo:
	for s in _main.state.galaxy.systems:
		if s.type == t and s.id != _main.state.galaxy.home_id:
			return s
	return null


func _build_space(info: SystemInfo) -> SystemSpace:
	var gal := _main.state.galaxy
	var d := SystemContent.describe(info, gal)
	var sp := SystemSpace.new()
	sp.main = _main
	sp.plan_build(d)
	while not sp.step(INF, true):
		pass
	return sp


func _test_pirates() -> void:
	var m := _main
	var info := _find_system(SystemInfo.Type.PIRATE_NEST)
	_check("nest system exists", info != null)
	if info == null:
		return
	var sp := _build_space(info)
	m.add_child(sp)
	_check("space built", sp.is_built())
	_check("ambush count matches def", sp.pirates_by_role("ambush").size() == (sp.def.pirates["gate_ambush"] as int), "%d" % sp.pirates_by_role("ambush").size())
	_check("nest guards", sp.pirates_by_role("guard").size() > 0, "none")
	_check("npc_ships has pirates", sp.npc_ships().size() >= sp.pirates().size())
	_check("nest station present", sp.npc_stations().size() > 0)
	# a system whose def carries an ambush: the pirates sit at the exit of that gate
	var amb_sp: SystemSpace = null
	for s in m.state.galaxy.systems:
		if s.id == m.state.galaxy.home_id or s.ring < 1 or s.ring > 3:
			continue
		var dd := SystemContent.describe(s, m.state.galaxy)
		if (dd.pirates["gate_ambush"] as int) > 0:
			amb_sp = _build_space(s)
			break
	_check("a system with ambush found", amb_sp != null)
	if amb_sp != null:
		var ambs := amb_sp.pirates_by_role("ambush")
		_check("ambush pirates spawned", ambs.size() == (amb_sp.def.pirates["gate_ambush"] as int), str(ambs.size()))
		var gid := amb_sp.def.pirates["ambush_gate"] as String
		var ge: Dictionary = {}
		for e in amb_sp.def.gates:
			if (e["id"] as String) == gid:
				ge = e
		var exit_pos := (ge["pos"] as Vector3) - (ge["basis"] as Basis).z * SystemSpace.GATE_EXIT_AHEAD
		var near := true
		for a in ambs:
			if a.position.distance_to(exit_pos) > 100.0:
				near = false
		_check("ambush sits at the gate exit", near)
		amb_sp.free()
	var killed: Array[int] = []
	m.events.pirate_killed.connect(func(sid: int, _s: Ship) -> void: killed.append(sid))
	var victim := sp.pirates()[0]
	m.state.current_system = info.id
	victim.damage_sphere(victim.global_position, 60.0, 100000.0, 1.0, 1.0, null)
	await _frames(5)
	_check("pirate_killed emitted", killed.size() >= 1 and killed[0] == info.id, str(killed))
	# nest
	var nest: NpcStation = null
	for st in sp.npc_stations():
		nest = st
		break
	if nest != null:
		var credits := m.state.credits
		nest.destroyed.emit()
		_check("nest sets destroyed_npc", m.state.destroyed_npc.has(nest.station_id))
		_check("nest pays credits", m.state.credits == credits + 1000 * maxi(info.ring, 1), "%d -> %d" % [credits, m.state.credits])
		var sp2 := _build_space(info)
		_check("rebuild skips the nest", sp2.npc_stations().size() < sp.npc_stations().size(), "%d vs %d" % [sp2.npc_stations().size(), sp.npc_stations().size()])
		sp2.free()
	m.remove_child(sp)
	sp.free()


# --- jump drive --------------------------------------------------------------------

func _test_drive() -> void:
	var m := _main
	var st := m.state
	var gal := st.galaxy
	var j := m.jump
	var p := m.player
	_check("no drive", j.can_jump(1) == "No jump drive", j.can_jump(1))
	# stamp a drive somewhere inside the hull
	var placed := false
	for z in p.grid.sz:
		for y in p.grid.sy:
			for x in p.grid.sx:
				if not placed and p.grid.get_at(x, y, z) == Blocks.AIR:
					p.grid.set_at(x, y, z, Blocks.JUMP_DRIVE)
					placed = true
	_check("drive stamped", p.has_jump_drive())
	var near := _open_neighbour()
	var other := gal.other_end(near, gal.home_id)
	_check("not visited", j.can_jump(other) == "Not visited yet", j.can_jump(other))
	st.visit(gal.home_id)
	_check("already here", j.can_jump(gal.home_id) == "You are already here", j.can_jump(gal.home_id))
	st.visit(other)
	var far := -1
	for s in gal.systems:
		if gal.distance_ly(gal.home_id, s.id) > Tuning.g().jump_drive_range_ly:
			far = s.id
			break
	if far >= 0:
		st.visit(far)
		var r := j.can_jump(far)
		_check("out of range", r.begins_with("Out of range ("), r)
	_check("jump allowed", j.can_jump(other) == "", j.can_jump(other))
	_check("start_jump", j.start_jump(other))
	await _frames(5)
	_check("drive spool is the SPOOL state", str(JumpController.State.find_key(j.state)) == "SPOOL", str(j.state))
	var left := j.charge_left()
	_check("charge_left near spool", left > 0.0 and left <= Tuning.g().jump_spool_s, str(left))
	var fov_kicked := Tuning.g().fov
	j._exit_tree()   # what a scene reload during the spool does
	_check("scene reload mid-spool restores the FOV", Tuning.g().fov < fov_kicked or is_equal_approx(fov_kicked, j._fov_base), "%f" % Tuning.g().fov)
	_check("FOV is the base after reload", is_equal_approx(Tuning.g().fov, j._fov_base), "%f vs %f" % [Tuning.g().fov, j._fov_base])
	j.cancel()
	_check("cancel returns to idle", j.state == JumpController.State.IDLE)
	_check("cancel leaves target clean", j.target == -1)
	_check("start again", j.start_jump(other))
	var ok := await _wait_idle(2400)
	_check("jump arrived", ok and _arrived.size() == 1 and st.current_system == other, "arrived=%d" % _arrived.size())
	if _arrived.size() == 1:
		var def := SystemContent.describe(gal.get_system(other), gal)
		_check("arrival at def.arrival", (_arrived[0]["pos"] as Vector3).distance_to(def.arrival) < 1.0, str(_arrived[0]["pos"]))
		_check("cooldown set", st.jump_cooldown_until > st.world_time)
		# the drive must survive the swap
		_check("drive kept", p.has_jump_drive())
		var cd := j.can_jump(gal.home_id)
		_check("cooling down", cd.begins_with("Drive cooling down ("), cd)
