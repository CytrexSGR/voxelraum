extends SceneTree
## NPC crew shuttles, NPC wrecks, ship rescue, kill reputation (docs/plan-day-shuttle.md, S1b). Real Main scene away
## from home, headless. Run (scratch save folder, never the real one):
## XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_escape_npc.gd
## Optional: -- --only=flee | pirate | cap | timeout | rescue | rep | untargeted | cost

const TimingCalib := preload("res://tests/timing_calib.gd")
const DIR := "/tmp/voxelraum_test_escape_npc/"

var _failed := 0
var _main: Main
var _notes: Array[String] = []
var _destroyed := 0
var _pirate_killed := 0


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
	DirAccess.make_dir_recursive_absolute(DIR)
	SaveGame.dir_override = DIR
	var only := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--only="):
			only = a.substr(7)
	if only == "" or only == "flee":
		await _test_flee()
	if only == "" or only == "pirate":
		await _test_pirate_nest()
		await _test_pirate_gate()
	if only == "" or only == "cap":
		await _test_caps()
	if only == "" or only == "timeout":
		await _test_timeout()
	if only == "" or only == "rescue":
		await _test_rescue()
		await _test_rescuer_lost()
	if only == "" or only == "rep":
		await _test_kill_rep()
	if only == "" or only == "untargeted":
		await _test_untargeted()
	if only == "" or only == "cost":
		await _test_cost()
	await _end()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers ---------------------------------------------------------------------------------

func _boot(gs: GameState) -> Main:
	await _end()
	Main.boot_state = gs
	_main = (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(_main)
	current_scene = _main
	await physics_frame
	await physics_frame
	await physics_frame
	_notes.clear()
	_destroyed = 0
	_pirate_killed = 0
	_main.traffic.use_worker = false
	_main.events.notify.connect(func(t: String, _l: int, _a: String) -> void: _notes.append(t))
	_main.events.ship_destroyed.connect(func(_s: int, _sh: Ship, _k: Node) -> void: _destroyed += 1)
	_main.events.pirate_killed.connect(func(_s: int, _sh: Ship) -> void: _pirate_killed += 1)
	return _main


var _scan0 := -1.0


## No rescuer is sent while the test watches a plain escape.
func _no_rescue() -> void:
	if _scan0 < 0.0:
		_scan0 = Tuning.g().rescue_scan_s
	Tuning.g().rescue_scan_s = 1.0e9


func _end() -> void:
	if _scan0 >= 0.0:
		Tuning.g().rescue_scan_s = _scan0
		_scan0 = -1.0
	if _main != null and is_instance_valid(_main):
		_main.queue_free()
		await process_frame
		await process_frame
	_main = null
	current_scene = null
	Main.boot_state = null
	UiModal.reset()


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _has_note(part: String) -> bool:
	for n in _notes:
		if n.contains(part):
			return true
	return false


## An away system (not home) with a friendly faction trade post: {"system", "entry"}. Seed 1 galaxy.
func _find_post(gs: GameState) -> Dictionary:
	var g := gs.galaxy
	for s in g.systems:
		if s.id == g.home_id:
			continue
		for e in SystemContent.describe(s, g).stations:
			var k := e["kind"] as int
			var f := e.get("faction", "") as String
			if (k == NpcStation.Kind.TRADE_POST or k == NpcStation.Kind.SHIPYARD or k == NpcStation.Kind.OUTPOST) and f != "" and f != "pirates" \
					and gs.standing(f) != GameState.Standing.HOSTILE:
				return {"system": s.id, "entry": e}
	return {}


## An away system with (`nest` true) or without a pirate nest, with at least one gate.
func _find_system(gs: GameState, nest: bool) -> int:
	var g := gs.galaxy
	for s in g.systems:
		if s.id == g.home_id:
			continue
		var d := SystemContent.describe(s, g)
		var has_nest := false
		for e in d.stations:
			if (e["kind"] as int) == NpcStation.Kind.NEST:
				has_nest = true
		if has_nest == nest and not d.gates.is_empty():
			return s.id
	return -1


func _boot_system(system_id: int) -> Main:
	var gs := GameState.new_game(1)
	gs.current_system = system_id
	gs.visit(system_id)
	var m := await _boot(gs)
	await _frames(4)
	return m


## A ship of `faction` (class `cls`) in the system at `pos`, wired like Traffic wires its ships.
func _ship(m: Main, cls: String, faction: String, pos: Vector3) -> Ship:
	var team := Teams.of_faction(faction) if Teams.installed() and faction != "" else 0
	if faction == "pirates":
		team = 1
	var s := Fleet.spawn(m.system, Fleet.blueprint(cls, faction, 5), team, faction, Transform3D(Basis.IDENTITY, pos))
	s.died.connect(m._on_ship_died.bind(s))
	return s


## The first live NPC shuttle (null when none).
func _shuttle(m: Main) -> Ship:
	var l := m.escape.npc_shuttles()
	return l[0] if not l.is_empty() else null


func _pilot(s: Ship) -> NpcPilot:
	return s.get_node_or_null("NpcPilot") as NpcPilot


## Steps up to `max_frames` until the shuttle is gone (escaped, picked up or freed); true when it is.
func _wait_gone(sh: Ship, max_frames: int) -> bool:
	var id := sh.get_instance_id()
	for i in max_frames:
		var o := instance_from_id(id) as Ship
		if o == null or o.is_queued_for_deletion():
			return true
		await physics_frame
	var o2 := instance_from_id(id) as Ship
	return o2 == null or o2.is_queued_for_deletion()


## Steps until `p` is in RESCUE mode (a rescuer was sent); true when it is.
func _wait_rescue(p: NpcPilot, max_frames: int) -> bool:
	for i in max_frames:
		if p.mode == NpcPilot.Mode.RESCUE:
			return true
		await physics_frame
	return p.mode == NpcPilot.Mode.RESCUE


func _far_from_player(m: Main) -> void:
	m.player.global_position = Vector3(6000, 0, 6000)
	m.player.linear_velocity = Vector3.ZERO
	m.player.reset_physics_interpolation()


# --- tests -----------------------------------------------------------------------------------------

func _test_flee() -> void:
	var gs := GameState.new_game(1)
	var post := _find_post(gs)
	_check("flee: a friendly post exists", not post.is_empty())
	if post.is_empty():
		return
	var entry := post["entry"] as Dictionary
	var f := entry.get("faction", "") as String
	var m := await _boot_system(post["system"] as int)
	_no_rescue()
	_far_from_player(m)
	var st := m.npc_station_by_id(entry["id"] as String)
	_check("flee: station found", st != null)
	if st == null:
		return
	var ship := _ship(m, "corvette", f, st.global_position + Vector3(700, 0, 0))
	var n_ships := m.escape.wrecks().size()
	ship.destroy()
	await _frames(2)
	var sh := _shuttle(m)
	_check("flee: a shuttle came out", sh != null)
	_check("flee: the hull became a wreck", m.escape.wrecks().size() == n_ships + 1)
	_check("flee: the old ship is hidden at once", not ship.visible and ship.collision_layer == 0)
	_check("flee: the destroyed event came once, no pirate kill", _destroyed == 1 and _pirate_killed == 0, "%d/%d" % [_destroyed, _pirate_killed])
	if sh == null:
		return
	_check("flee: the shuttle is a shuttle of that faction, not invulnerable", sh.is_escape and not sh.invulnerable and sh.faction_id == f and sh.get_parent() == m.system)
	var p := _pilot(sh)
	_check("flee: pilot flies to a station of its faction", p.mode == NpcPilot.Mode.ESCAPE and p.station != null and p.station.faction_id == f and p.station.kind != NpcStation.Kind.WRECK)
	await _frames(130)
	_check("flee: the old ship is freed", not is_instance_valid(ship))
	var goal := p.station
	var d0 := sh.global_position.distance_to(goal.global_position)
	var gone := await _wait_gone(sh, 60 * 120)
	_check("flee: the shuttle reaches the station within 120 s", gone, "start distance %.0f" % d0)
	_check("flee: it is gone and counted out", m.escape.npc_shuttles().is_empty())
	_check("flee: an escape is no kill", _destroyed == 1 and _pirate_killed == 0)


func _test_pirate_nest() -> void:
	var gs := GameState.new_game(1)
	var sid := _find_system(gs, true)
	_check("pirate_nest: a system with a nest exists", sid >= 0)
	if sid < 0:
		return
	var m := await _boot_system(sid)
	_no_rescue()
	_far_from_player(m)
	var nest: NpcStation = null
	for st in m.system.npc_stations():
		if st.kind == NpcStation.Kind.NEST:
			nest = st
	_check("pirate_nest: nest in the tree", nest != null)
	if nest == null:
		return
	var ship := _ship(m, "corvette", "pirates", nest.global_position + Vector3(700, 0, 0))
	ship.destroy()
	await _frames(2)
	var sh := _shuttle(m)
	_check("pirate_nest: shuttle", sh != null)
	if sh == null:
		return
	var p := _pilot(sh)
	_check("pirate_nest: it heads for the nest", p.mode == NpcPilot.Mode.ESCAPE and p.station == nest)
	var gone := await _wait_gone(sh, 60 * 120)
	_check("pirate_nest: it reaches the nest within 120 s", gone)
	_check("pirate_nest: a pirate shuttle never earns reputation or a notice", not _has_note("Escape shuttle killed"))


func _test_pirate_gate() -> void:
	var gs := GameState.new_game(1)
	var sid := _find_system(gs, false)
	_check("pirate_gate: a system without a nest exists", sid >= 0)
	if sid < 0:
		return
	var m := await _boot_system(sid)
	_no_rescue()
	_far_from_player(m)
	var g := m.system.gates()[0]
	var ship := _ship(m, "corvette", "pirates", g.global_position + Vector3(0, 0, 500))
	ship.destroy()
	await _frames(2)
	var sh := _shuttle(m)
	_check("pirate_gate: shuttle", sh != null)
	if sh == null:
		return
	var p := _pilot(sh)
	_check("pirate_gate: no nest, so it heads for a gate", p.mode == NpcPilot.Mode.ESCAPE and p.station == null and p.exit_gate != null)
	var gone := await _wait_gone(sh, 60 * 150)
	_check("pirate_gate: it leaves through the gate within 150 s", gone)


func _test_caps() -> void:
	var gs := GameState.new_game(1)
	var sid := _find_system(gs, false)
	var m := await _boot_system(sid)
	_far_from_player(m)
	var t := Tuning.g()
	var max0 := t.npc_shuttles_max
	var wmax0 := t.wrecks_max
	t.npc_shuttles_max = 2
	var ships: Array[Ship] = []
	for i in 4:
		ships.append(_ship(m, "corvette", "pirates", Vector3(-3000 + i * 300, 0, -3000)))
	for s in ships:
		s.destroy()
	await _frames(3)
	_check("npc_shuttle_cap: two shuttles, no more", m.escape.npc_shuttles().size() == 2, str(m.escape.npc_shuttles().size()))
	_check("npc_shuttle_cap: the third and fourth ship just broke (no wreck, not hidden)", m.escape.wrecks().size() == 2 and ships[3].visible, str(m.escape.wrecks().size()))
	# Wrecks: the oldest crumbles past the cap.
	t.npc_shuttles_max = 99
	t.wrecks_max = 3
	for sh in m.escape.npc_shuttles():
		sh.queue_free()
	await _frames(2)
	var more: Array[Ship] = []
	for i in 5:
		more.append(_ship(m, "corvette", "pirates", Vector3(-3000 + i * 300, 0, -2400)))
	for s in more:
		s.destroy()
	await _frames(3)
	var ws := m.escape.wrecks()
	var crumbling := 0
	for w in ws:
		if w.crumbling:
			crumbling += 1
	var alive_w := ws.size() - crumbling
	_check("npc_wreck_cap: at most wrecks_max wrecks stand", alive_w <= 3 and crumbling >= 1, "standing %d crumbling %d" % [alive_w, crumbling])
	_check("npc_wreck_cap: the farthest is the one crumbling", _farthest(m, ws).crumbling)
	t.npc_shuttles_max = max0
	t.wrecks_max = wmax0


func _farthest(m: Main, ws: Array[Wreck]) -> Wreck:
	var best := ws[0]
	for w in ws:
		if w.global_position.distance_to(m.player.global_position) > best.global_position.distance_to(m.player.global_position):
			best = w
	return best


func _test_timeout() -> void:
	var gs := GameState.new_game(1)
	var m := await _boot_system(_find_system(gs, false))
	_far_from_player(m)
	var t := Tuning.g()
	var life0 := t.npc_shuttle_life_s
	t.npc_shuttle_life_s = 3.0
	var ship := _ship(m, "corvette", "pirates", Vector3(-3000, 0, -3000))
	ship.destroy()
	await _frames(2)
	var sh := _shuttle(m)
	_check("npc_shuttle_timeout: shuttle", sh != null)
	if sh == null:
		t.npc_shuttle_life_s = life0
		return
	await _frames(60 * 2)
	_check("npc_shuttle_timeout: alive before its time", sh.alive)
	await _frames(60 * 1 + 30)
	_check("npc_shuttle_timeout: dead after its time", (not is_instance_valid(sh) or not sh.alive) and m.escape.npc_shuttles().is_empty())
	await _frames(130)
	_check("npc_shuttle_timeout: freed", not is_instance_valid(sh))
	_check("npc_shuttle_timeout: no second kill event, no ship hull left to eject again", _destroyed == 1 and _pirate_killed == 1 and m.escape.wrecks().size() == 1, "%d/%d/%d" % [_destroyed, _pirate_killed, m.escape.wrecks().size()])
	t.npc_shuttle_life_s = life0


## A slot like Traffic's, around a hand-built ship, so `rescue_candidates` sees it.
func _slot(m: Main, s: Ship, mode: int, f: String) -> NpcPilot:
	var p := NpcPilot.new()
	p.name = "NpcPilot"
	s.add_child(p)
	p.setup(s, mode, m.system, 11)
	m.traffic._slots.append({"class": "corvette", "faction": f, "mode": mode, "at": 0.0, "ship": s, "pilot": p, "slot": 90,
			"hit": false, "battle": false, "round": 0})
	return p


func _test_rescue() -> void:
	var gs := GameState.new_game(1)
	var post := _find_post(gs)
	if post.is_empty():
		_check("npc_ship_rescue: a post exists", false)
		return
	var entry := post["entry"] as Dictionary
	var f := entry.get("faction", "") as String
	var m := await _boot_system(post["system"] as int)
	_far_from_player(m)
	var st := m.npc_station_by_id(entry["id"] as String)
	var base := st.global_position + Vector3(0, 0, 3000)
	var rescuer := _ship(m, "corvette", f, base)
	var rp := _slot(m, rescuer, NpcPilot.Mode.PATROL, f)
	var broken := _ship(m, "corvette", f, base + Vector3(800, 0, 0))
	broken.destroy()
	await _frames(2)
	var sh := _shuttle(m)
	_check("npc_ship_rescue: shuttle", sh != null)
	if sh == null:
		return
	var sp := _pilot(sh)
	var called := await _wait_rescue(rp, 60 * 4)
	_check("npc_ship_rescue: the same-faction ship within 1 km is called", called and rp.rescue_target == sh and sp.rescued_by == rp)
	var picked := await _wait_gone(sh, 60 * 60)
	_check("npc_ship_rescue: picked up within 60 s", picked and m.escape.npc_shuttles().is_empty())
	await _frames(3)
	_check("npc_ship_rescue: the rescuer is back on its route", rp.mode == NpcPilot.Mode.PATROL and rp.phase == NpcPilot.Phase.PATROL and rescuer.alive and rp.rescue_target == null,
			"mode %d phase %d" % [rp.mode, rp.phase])
	var p0 := rescuer.global_position
	await _frames(120)
	_check("npc_ship_rescue: and flies it", rescuer.global_position.distance_to(p0) > 5.0)
	_check("npc_ship_rescue: no kill, no reputation change", _pirate_killed == 0 and not _has_note("Escape shuttle killed"))


func _test_rescuer_lost() -> void:
	var gs := GameState.new_game(1)
	var post := _find_post(gs)
	if post.is_empty():
		return
	var entry := post["entry"] as Dictionary
	var f := entry.get("faction", "") as String
	var m := await _boot_system(post["system"] as int)
	_far_from_player(m)
	var st := m.npc_station_by_id(entry["id"] as String)
	var base := st.global_position + Vector3(0, 0, 3500)
	var rescuer := _ship(m, "corvette", f, base)
	var rp := _slot(m, rescuer, NpcPilot.Mode.PATROL, f)
	var broken := _ship(m, "corvette", f, base + Vector3(1500, 0, 0))
	broken.destroy()
	await _frames(2)
	var sh := _shuttle(m)
	if sh == null:
		_check("rescuer_lost: shuttle", false)
		return
	var sp := _pilot(sh)
	await _wait_rescue(rp, 60 * 4)
	_check("rescuer_lost: the shuttle holds still while it has a rescuer", sp.rescued_by == rp)
	await _frames(60 * 3)
	var v := sh.linear_velocity.length()
	_check("rescuer_lost: it is slow while it waits", v < 4.0, "speed %.1f" % v)
	rescuer.queue_free()
	await _frames(3)
	_check("rescuer_lost: the shuttle is free again and still escapes", sp.mode == NpcPilot.Mode.ESCAPE and sp.rescued_by == null or not is_instance_valid(sp.rescued_by))
	var d0 := sh.global_position.distance_to(st.global_position)
	await _frames(60 * 10)
	var d1 := sh.global_position.distance_to(st.global_position)
	_check("rescuer_lost: it flies on to the station", d1 < d0 - 50.0 and sp.mode == NpcPilot.Mode.ESCAPE and sh.alive, "%.0f -> %.0f" % [d0, d1])


func _test_kill_rep() -> void:
	var gs := GameState.new_game(1)
	var post := _find_post(gs)
	if post.is_empty():
		return
	var entry := post["entry"] as Dictionary
	var f := entry.get("faction", "") as String
	var m := await _boot_system(post["system"] as int)
	_far_from_player(m)
	var ship := _ship(m, "corvette", f, Vector3(-3000, 0, -3000))
	ship.destroy()
	await _frames(2)
	var sh := _shuttle(m)
	_check("kill_shuttle_rep: shuttle", sh != null)
	if sh == null:
		return
	var rep0 := m.state.rep(f)
	var d0 := _destroyed
	var pk0 := _pirate_killed
	sh.last_hit_by = m.player
	sh.destroy()
	await _frames(2)
	_check("kill_shuttle_rep: reputation -8", m.state.rep(f) == rep0 + Tuning.g().rep_kill_escape and Tuning.g().rep_kill_escape == -8, "%d -> %d" % [rep0, m.state.rep(f)])
	_check("kill_shuttle_rep: notice", _has_note("Escape shuttle killed"), str(_notes))
	_check("kill_shuttle_rep: no ship_destroyed, no pirate_killed", _destroyed == d0 and _pirate_killed == pk0)
	_check("kill_shuttle_rep: the faction's kill pause starts", m.director != null and m.director._last_kill.has(f))
	await _frames(130)
	_check("kill_shuttle_rep: the dead shuttle is freed", not is_instance_valid(sh))
	# A pirate shuttle killed by the player: no reputation, no notice.
	_notes.clear()
	var pship := _ship(m, "corvette", "pirates", Vector3(-3000, 0, -2500))
	pship.destroy()
	await _frames(2)
	var psh := _shuttle(m)
	if psh != null:
		psh.last_hit_by = m.player
		psh.destroy()
		await _frames(2)
	_check("kill_shuttle_rep: a pirate shuttle costs nothing", not _has_note("Escape shuttle killed"))


func _test_untargeted() -> void:
	var gs := GameState.new_game(1)
	var post := _find_post(gs)
	if post.is_empty():
		return
	var entry := post["entry"] as Dictionary
	var f := entry.get("faction", "") as String
	var m := await _boot_system(post["system"] as int)
	var t := Tuning.g()
	# Everything far from the station and the rocks.
	var o := Vector3(-4000, 0, -4000)
	var p := m.player
	p.global_position = o
	p.linear_velocity = Vector3.ZERO
	p.global_basis = Basis.IDENTITY
	p.reset_physics_interpolation()
	var ship := _ship(m, "corvette", f, o + Vector3(0, 0, -150))
	ship.destroy()
	await _frames(2)
	var sh := _shuttle(m)
	_check("npc_shuttle_untargeted: shuttle", sh != null)
	if sh == null:
		return
	var sp := _pilot(sh)
	sp.queue_free()
	sh.cmd_thrust = Vector3.ZERO
	sh.linear_velocity = Vector3.ZERO
	sh.global_position = o + Vector3(0, 0, -120)
	sh.reset_physics_interpolation()
	_check("npc_shuttle_untargeted: the filter", not Escape.targetable(sh))
	# A pirate AI whose player is... the real player: it must not pick the shuttle either, and a battle NpcPilot skips it.
	var hostile := _ship(m, "corvette", "pirates", o + Vector3(200, 0, -120))
	var hp := NpcPilot.new()
	hostile.add_child(hp)
	hp.setup(hostile, NpcPilot.Mode.PATROL, m.system, 3)
	hp.join_battle(NpcPilot.Mode.ASSAULT, null)
	var cands := hp._battle_candidates()
	_check("npc_shuttle_untargeted: a battle pilot does not list it", not cands.has(sh))
	_check("npc_shuttle_untargeted: nor pick it", hp._pick_battle_target() != sh)
	# A turret ship of the pirates beside it.
	var ts := hostile.get_node_or_null("TurretSystem") as TurretSystem
	if ts != null:
		var listed := false
		for k in ts.turret_count():
			var def := ts.def_of(k)
			listed = listed or ts._candidates(def, ts.muzzle_world(k), ts._range_of(k, def)).has(sh)
		_check("npc_shuttle_untargeted: a turret does not list it", not listed)
	hostile.queue_free()
	await _frames(2)
	# Manual fire of the player still hits it (the controller is off: this test sets the commands).
	m.ctrl.process_mode = Node.PROCESS_MODE_DISABLED
	if p.mode != Ship.Mode.COMBAT:
		p.toggle_mode()
		await _frames(60 * 4)
	var n0 := sh.grid.count
	var hull0 := sh.hull_fraction()
	var tgt := sh.com_world()
	p.cmd_target = Basis.looking_at((tgt - p.global_position).normalized(), Vector3.UP)
	p.cmd_has_target = true
	p.aim_point = tgt
	var hit := false
	for i in 60 * 6:
		p.cmd_fire = true
		p.aim_point = sh.com_world()
		await physics_frame
		if not sh.alive or sh.grid.count < n0 or sh.hull_fraction() < hull0:
			hit = true
			break
	p.cmd_fire = false
	_check("npc_shuttle_untargeted: the player's manual fire hits it", hit, "mode %d count %d/%d" % [p.mode, sh.grid.count, n0])
	t.escape_enabled = true


func _test_cost() -> void:
	var gs := GameState.new_game(1)
	var m := await _boot_system(_find_system(gs, false))
	_far_from_player(m)
	for cls: String in ["corvette", "capital"]:
		var times: Array[float] = []
		for k in 5:
			var s := _ship(m, cls, "pirates", Vector3(-3000 + k * 500, 0, -3000 + (0 if cls == "corvette" else 800)))
			s.alive = true
			await physics_frame
			var t0 := Time.get_ticks_usec()
			s.destroy()
			times.append(float(Time.get_ticks_usec() - t0) / 1000.0)
			await _frames(2)
			for sh in m.escape.npc_shuttles():
				sh.queue_free()
			m.escape.npc_shuttles()
		times.sort()
		print("EJECT_MS ", cls, " median ", "%.2f" % times[2], " all ", times)
		_check("cost: %s ejection under 30 ms (median of 5)" % cls, times[2] < TimingCalib.limit(30.0), "%.2f" % times[2])
