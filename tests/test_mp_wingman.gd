extends SceneTree
## Multiplayer stage 1, package 1.9: wingman ship and handover of the owner's ship (docs/plan-mp-stage1.md 1.9, 3.10).
## Times are game time: physics ticks / 60 (MP4).
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_mp_wingman.gd
## WM_SEEDS=6,7 measures wingman_raid on other seeds, without a verdict.
## WM_ONLY=a,b runs only the named tests (spawn_wingman wingman_raid wingman_jump wingman_death_respawn handover
## handover_flag watch captain handover_refused_docked observer_off save_clean credit).

const HZ := 60
const TOKEN_WING := "test-token-wing-0123456789-abcdefgh"
const TOKEN_PILOT := "test-token-pilot-0123456789-abcdefg"
const WING := "agent:wing"
const TOKEN_WING2 := "test-token-wing2-0123456789-abcdefg"
const WING2 := "agent:wing2"
const PILOT := "agent:pilot"

var _failed := 0
var _main: Main
var _port: SeatPort
var _wm: Wingmen
var _ap: Autopilots
var _cmds: Commands
var _scratch := ""
var _tokens_path := ""
var _clients: Array[MpPortClient] = []


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _want(name: String) -> bool:
	var only := OS.get_environment("WM_ONLY")
	return only == "" or only.split(",").has(name)


func _run() -> void:
	await process_frame
	InputSetup.install()
	_scratch = OS.get_user_data_dir().path_join("mp_wingman_saves")
	DirAccess.make_dir_recursive_absolute(_scratch)
	_tokens_path = _scratch.path_join("tokens.json")
	var f := FileAccess.open(_tokens_path, FileAccess.WRITE)
	f.store_string(JSON.stringify({"seats": [
		{"token": TOKEN_WING, "seat": WING, "kind": "agent", "name": "Wing", "role": "wingman"},
		{"token": TOKEN_PILOT, "seat": PILOT, "kind": "agent", "name": "Pilot", "role": "pilot"},
		{"token": TOKEN_WING2, "seat": WING2, "kind": "agent", "name": "Wing2", "role": "wingman"}]}))
	f.close()
	if _want("spawn_wingman"):
		await _boot(1, "home")
		await _t_spawn_wingman()
		await _unboot()
	if _want("wingman_miner"):
		var usual := Tuning.g().mp_wingman_class
		Tuning.g().mp_wingman_class = "miner"
		await _boot(1, "mine_sell")
		await _t_wingman_miner()
		await _unboot()
		Tuning.g().mp_wingman_class = usual
	if _want("wingman_raid"):
		await _t_wingman_raid()
	if _want("wingman_jump"):
		await _boot(1, "mine_sell")
		await _t_wingman_jump()
		await _unboot()
	if _want("wingman_death_respawn"):
		await _boot(1, "home")
		await _t_wingman_death_respawn()
		await _unboot()
	if _want("credit"):
		await _boot(1, "home")
		await _t_credit()
		await _unboot()
	if _want("handover"):
		await _boot(1, "mine_sell")
		await _t_handover()
		await _unboot()
	if _want("handover_hits"):
		await _boot(1, "mine_sell")
		await _t_handover_hits()
		await _unboot()
	if _want("handover_flag"):
		await _boot(1, "mine_sell")
		await _t_handover_flag()
		await _unboot()
	if _want("watch"):
		await _boot(1, "mine_sell")
		await _t_watch()
		await _unboot()
	if _want("captain"):
		await _boot(1, "mine_sell")
		await _t_captain()
		await _unboot()
	if _want("handover_refused_docked"):
		await _boot(1, "home")
		await _t_handover_refused()
		await _unboot()
	if _want("save_clean"):
		await _boot(1, "home")
		await _t_save_clean()
		await _unboot()
	if _want("observer_off"):
		Main.observer = true
		await _boot(1, "home")
		await _t_observer_off()
		await _unboot()
		Main.observer = false
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers -------------------------------------------------------------------------------------

func _boot(seed_value: int, scenario: String) -> void:
	_main = await MpBoot.boot(self, seed_value, scenario, _scratch)
	_port = SeatPort.of(_main)
	_wm = Wingmen.of(_main)
	_ap = Autopilots.of(_main)
	_cmds = Commands.of(_main)
	if not Main.observer:
		var err := _port.start(0, false, _tokens_path)
		_check("setup: the port opens", err == OK, "error %d" % err)


func _unboot() -> void:
	for c in _clients:
		c.peer.close()
	_clients.clear()
	if _port != null and is_instance_valid(_port):
		_port.stop()
	await MpBoot.free_main(_main)
	Input.action_release("thrust_forward")


func _connect(token: String) -> MpPortClient:
	var c := MpPortClient.new()
	c.connect_to(_port.port())
	_clients.append(c)
	var w := await c.hello(token)
	if w.get("type", "") != "welcome":
		push_warning("hello failed: %s" % str(w))
	return c


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _id(b: Node) -> int:
	return NetIds.of(_main).id_of(b)


func _press_f6() -> void:
	var ev := InputEventAction.new()
	ev.action = &"agent_handover"
	ev.pressed = true
	Input.parse_input_event(ev)
	await _frames(2)


func _events(seat_id: String, kind: String) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for e in Observer.of(_main).events.since(seat_id, 0):
		if e["k"] == kind:
			out.append(e)
	return out


## A pirate of `cls` at `at` under PirateAI; `provoked` false = it waits until somebody hits it.
func _pirate(cls: String, at: Vector3, seed_n: int, provoked: bool) -> Ship:
	var bp := Fleet.blueprint(cls, "pirates", seed_n)
	var s := Fleet.spawn(_main.system, bp, 1, "pirates", Transform3D(Basis.looking_at(Vector3.FORWARD, Vector3.UP), at))
	s.dmg_scale = Tuning.g().pirate_dmg_scale
	s.reset_physics_interpolation()
	_main.system.pirates().append(s)
	var a := PirateAI.new()
	_main.system.add_child(a)
	a.ship = s
	a.player = _main.player
	a.home = at
	a.level = 1
	a.aggressive = provoked
	a.provoked = provoked
	return s


func _ai_of(s: Ship) -> PirateAI:
	for n in _main.system.get_children():
		var a := n as PirateAI
		if a != null and a.ship == s:
			return a
	return null


func _kill_ship(v: Variant) -> void:
	if v != null and is_instance_valid(v):
		var s := v as Ship
		_main.system.pirates().erase(s)
		var a := _ai_of(s)
		if a != null:
			a.queue_free()
		s.queue_free()


## Moves the owner's ship out to open space (no station turrets, no rocks).
func _teleport_player(by: Vector3) -> void:
	var p := _main.player
	p.global_position = p.global_position + by
	p.linear_velocity = Vector3.ZERO
	p.angular_velocity = Vector3.ZERO
	p.reset_physics_interpolation()


# --- tests ---------------------------------------------------------------------------------------

func _t_spawn_wingman() -> void:
	var p := _main.player
	_check("spawn_wingman: no wingman before the hello", _wm.wingman_ship(WING) == null)
	var c := await _connect(TOKEN_WING)
	await _frames(3)
	var seat := _main.seats.get_seat(WING)
	var s := _wm.wingman_ship(WING)
	_check("spawn_wingman: the seat has a role wingman and a ship", seat != null and seat.role == "wingman" and s != null)
	if s == null:
		return
	var d := s.global_position.distance_to(p.global_position)
	_check("spawn_wingman: 60-80 m from the player", d >= 60.0 and d <= 80.0, "%.1f m" % d)
	_check("spawn_wingman: team 0, faction \"\", no eject", s.team == 0 and s.faction_id == "" and not s.ejects)
	_check("spawn_wingman: under main.system", s.get_parent() == _main.system, str(s.get_parent()))
	_check("spawn_wingman: has a NetId", _id(s) > 0, str(_id(s)))
	_check("spawn_wingman: seat.ship is it", seat.ship == s)
	_check("spawn_wingman: Seats.targets_for lists it (pirates can pick it)", _main.seats.seat_ships().has(s))
	_check("spawn_wingman: the owner's ship is not the wingman", _main.player != s and _main.seats.local_seat().ship == p)
	var marks := _wm.marks()
	_check("spawn_wingman: the HUD marker exists", marks.size() == 1 and (marks[0]["name"] as String) == "Wing", str(marks))
	_check("spawn_wingman: no takeover line while the owner drives", _wm.takeover_line() == "")
	var r := await c.request("command", {"name": "hold", "args": {}})
	var res := r.get("result", {}) as Dictionary
	_check("spawn_wingman: the agent can order its own ship", res.get("ok", false) == true, str(r))
	# Reconnect inside the linger keeps the same ship.
	c.peer.close()
	await _frames(10)
	var c2 := await _connect(TOKEN_WING)
	await _frames(2)
	_check("spawn_wingman: a reconnect keeps the ship", _wm.wingman_ship(WING) == s and seat.ship == s)
	# Two agents that both fly as wingmen started in the very same place, one ship inside the other.
	var other := await _connect(TOKEN_WING2)
	await _frames(3)
	var s2 := _wm.wingman_ship(WING2)
	_check("spawn_wingman: a second wingman has a place of its own", s2 != null and s2.global_position.distance_to(s.global_position) > 50.0,
		"%.1f m" % (s2.global_position.distance_to(s.global_position) if s2 != null else -1.0))
	other.peer.close()
	# Removal frees it (MP10).
	_main.seats.remove_seat(WING)
	await _frames(3)
	_check("spawn_wingman: freed with the seat", _wm.wingman_ship(WING) == null and not is_instance_valid(s))
	c2.peer.close()


func _raid_run(seed_n: int) -> Dictionary:
	await _boot(seed_n, "home")
	Rand.seed_all(seed_n)
	_teleport_player(Vector3(4000.0, 300.0, -4000.0))
	await _frames(2)
	await _connect(TOKEN_WING)
	await _frames(3)
	var seat := _main.seats.get_seat(WING)
	var wing := seat.ship
	var pc := _main.player.global_position
	var raiders: Array[Ship] = []
	for i in 2:
		raiders.append(_pirate("corvette", pc + Vector3(float(i) * 120.0 - 60.0, 40.0, -900.0), seed_n * 10 + i, true))
	var out := {"cleared": false, "alive": false, "ticks": 0}
	var n := 0
	var limit := 240 * HZ
	while n < limit:
		await physics_frame
		n += 1
		var live: Array[Ship] = []
		for r in raiders:
			if is_instance_valid(r) and r.alive:
				live.append(r)
		if live.is_empty():
			out["cleared"] = true
			break
		if wing == null or not is_instance_valid(wing) or not wing.alive:
			break
		var cur := _ap.current(WING)
		if cur == null or not cur.is_active():
			var rr := _cmds.submit(WING, "attack", {"body": _id(live[0]), "style": "standoff"}, "seat")
			if not rr.ok:
				print("  attack refused: ", rr.code, " ", rr.reason)
	out["alive"] = wing != null and is_instance_valid(wing) and wing.alive
	out["ticks"] = n
	out["hull"] = wing.hull_fraction() if out["alive"] else 0.0
	for r in raiders:
		_kill_ship(r)
	await _unboot()
	return out


func _t_wingman_raid() -> void:
	var won := 0
	var seeds := [1, 2, 3, 4, 5, 6, 7, 8]
	var asked := OS.get_environment("WM_SEEDS")
	if asked != "":
		seeds = Array(asked.split(",")).map(func(x: String) -> int: return int(x))
	var flown := 0
	for seed_n: int in seeds:
		if asked == "" and won >= 2:
			break   # the verdict stands
		flown += 1
		var res := await _raid_run(seed_n)
		print("MEASURE wingman_raid seed %d: %s" % [seed_n, str(res)])
		if res["cleared"] and res["alive"]:
			won += 1
	print("MEASURE wingman_raid: cleared with the wingman alive in %d of %d seeds" % [won, flown])
	if asked != "":
		return   # a measurement, no verdict
	# Measured over 72 seeds: 58 to 72 % won (2026-12-25, modules break as a whole: 21 of 34). "2 of 5" is red by chance in 4 to 11 %
	# of the runs at that rate, "2 of 8" in 1 %; a wingman that wins one raid in ten stays red in 8 of 10 runs.
	_check("wingman_raid: cleared with the wingman alive in >= 2 of 8 seeds", won >= 2, "%d of %d" % [won, flown])
	# Provoke: a quiet pirate far from the owner, hit only by the wingman, turns on the seat ships.
	await _boot(1, "home")
	_teleport_player(Vector3(4000.0, 300.0, -4000.0))
	await _frames(2)
	await _connect(TOKEN_WING)
	await _frames(3)
	var seat := _main.seats.get_seat(WING)
	var wing := seat.ship
	var q0 := _pirate("corvette", wing.global_position + Vector3(0, 0, -3000.0), 9, false)
	_check("wingman_raid: pirates may target the wingman (targets_for)", _main.seats.targets_for(q0).has(wing), str(_main.seats.targets_for(q0)))
	_kill_ship(q0)
	var q := _pirate("corvette", wing.global_position + wing.forward() * 700.0, 3, false)
	var ai := _ai_of(q)
	_check("wingman_raid: the quiet pirate starts unprovoked", ai != null and not ai.provoked)
	var rr := _cmds.submit(WING, "attack", {"body": _id(q), "style": "standoff"}, "seat")
	_check("wingman_raid: attack accepted", rr.ok, rr.code + " " + rr.reason)
	var n := 0
	while n < 60 * HZ and not ai.provoked:
		await physics_frame
		n += 1
	_check("wingman_raid: a raider hit only by the wingman becomes provoked", ai.provoked and q.last_hit_by == wing,
		"provoked %s, hit by %s after %d ticks" % [ai.provoked, str(q.last_hit_by), n])
	_kill_ship(q)
	await _unboot()


func _t_wingman_jump() -> void:
	var p := _main.player
	var gal := _main.state.galaxy
	await _connect(TOKEN_WING)
	await _frames(3)
	var old := _wm.wingman_ship(WING)
	_check("wingman_jump: a wingman before the jump", old != null)
	# a jump drive, as test_travel stamps one
	var placed := false
	for z in p.grid.sz:
		for y in p.grid.sy:
			for x in p.grid.sx:
				if not placed and p.grid.get_at(x, y, z) == Blocks.AIR:
					p.grid.set_at(x, y, z, Blocks.JUMP_DRIVE)
					placed = true
	var target := gal.home_id
	_main.state.visit(target)
	_main.state.jump_cooldown_until = 0.0
	var why := _main.jump.can_jump(target)
	_check("wingman_jump: the jump is possible", why == "", why)
	if why != "":
		return
	var from_id := _main.state.current_system
	old.cargo = {Blocks.IRON: 6.0}
	old.goods = {Economy.STEEL: 3.0}
	var done: Array[int] = [-1]
	_main.jump.travel_finished.connect(func(_id_n: int) -> void: done[0] = _main.host_tick())
	_main.jump.start_jump(target)
	var n := 0
	while done[0] < 0 and n < 90 * HZ:
		await physics_frame
		n += 1
	_check("wingman_jump: the jump finished", done[0] >= 0, "%d ticks" % n)
	if done[0] < 0:
		return
	var tick0: int = done[0]
	var s: Ship = null
	while _main.host_tick() - tick0 <= 2 * HZ:
		s = _wm.wingman_ship(WING)
		if s != null and s != old and s.is_inside_tree():
			break
		await physics_frame
	var dt := float(_main.host_tick() - tick0) / HZ
	_check("wingman_jump: a new wingman within 2 s of travel_finished", s != null and s != old and dt <= 2.0, "%.2f s" % dt)
	if s != null:
		var d := s.global_position.distance_to(_main.player.global_position)
		_check("wingman_jump: next to the owner in the new system", d >= 55.0 and d <= 85.0 and s.get_parent() == _main.system,
			"%.1f m, parent %s" % [d, str(s.get_parent())])
		_check("wingman_jump: new NetId and the seat points at it", _id(s) > 0 and _main.seats.get_seat(WING).ship == s)
		_check("wingman_jump: still exactly one wingman", _count_wingmen() == 1, str(_count_wingmen()))
		_check("wingman_jump: the hold comes along", s.cargo == {Blocks.IRON: 6.0} and s.goods == {Economy.STEEL: 3.0},
			"%s %s" % [str(s.cargo), str(s.goods)])
		# The way back: now the old system (and the ship in it) is not kept.
		_main.state.visit(from_id)
		_main.state.jump_cooldown_until = 0.0
		s.cargo = {Blocks.IRON: 2.0}
		s.goods = {Economy.STEEL: 1.0}
		done[0] = -1
		_check("wingman_jump: the way back is possible", _main.jump.start_jump(from_id), _main.jump.can_jump(from_id))
		n = 0
		while done[0] < 0 and n < 90 * HZ:
			await physics_frame
			n += 1
		await _frames(2 * HZ)
		var back := _wm.wingman_ship(WING)
		_check("wingman_jump: the hold comes back too", back != null and back != s and back.cargo == {Blocks.IRON: 2.0}
			and back.goods == {Economy.STEEL: 1.0}, "none" if back == null else "%s %s" % [str(back.cargo), str(back.goods)])


func _count_wingmen() -> int:
	var n := 0
	for s in _main.seats.seat_ships():
		if s != _main.player and is_instance_valid(s):
			n += 1
	return n


func _t_wingman_death_respawn() -> void:
	await _connect(TOKEN_WING)
	await _frames(3)
	var seat := _main.seats.get_seat(WING)
	var s := _wm.wingman_ship(WING)
	_check("wingman_death_respawn: a wingman", s != null)
	if s == null:
		return
	var t0 := _main.host_tick()
	s.destroy()
	await _frames(2)
	_check("wingman_death_respawn: the seat got ship_lost", _events(WING, "ship_lost").size() == 1, str(_events(WING, "ship_lost").size()))
	_check("wingman_death_respawn: the seat has no ship meanwhile", seat.ship == null and _wm.wingman_ship(WING) == null)
	var respawn := Tuning.g().mp_wingman_respawn_s
	await _frames(int((respawn - 1.0) * HZ))
	_check("wingman_death_respawn: not before %d s" % int(respawn), _wm.wingman_ship(WING) == null)
	var n := 0
	while _wm.wingman_ship(WING) == null and n < 4 * HZ:
		await physics_frame
		n += 1
	var dt := float(_main.host_tick() - t0) / HZ
	var s2 := _wm.wingman_ship(WING)
	print("MEASURE wingman_death_respawn: respawned after %.2f s (setting %.0f s)" % [dt, respawn])
	_check("wingman_death_respawn: respawned at %d s" % int(respawn), s2 != null and s2 != s and dt >= respawn and dt <= respawn + 1.0, "%.2f s" % dt)
	_check("wingman_death_respawn: the seat flies the new one", s2 != null and seat.ship == s2 and s2.alive)
	if s2 == null:
		return
	# Shot down to the bare core it is lost as well, or the seat would keep a wreck that is never replaced.
	s2.hp_lost = s2.initial_hp * 0.99
	s2._on_voxels_changed()
	await _frames(2)
	_check("wingman_death_respawn: a bare core counts as lost", (not is_instance_valid(s2) or not s2.alive) and _wm.wingman_ship(WING) == null)


## S14: a ship the wingman destroys counts as the owner's kill (missions, the faction's kill pause); a stranger's does not.
func _t_credit() -> void:
	await _connect(TOKEN_WING)
	await _frames(3)
	var wing := _wm.wingman_ship(WING)
	var p := _main.player
	_check("credit: a wingman exists", wing != null)
	if wing == null:
		return
	_check("credit: a wingman kill is credited to the owner's ship", Wingmen.credited(_main, wing, p) == p)
	_check("credit: the owner's own kill stays his", Wingmen.credited(_main, p, p) == p)
	var stranger := _pirate("corvette", p.global_position + Vector3(0, 0, -4000.0), 5, false)
	_check("credit: a stranger's kill is not credited", Wingmen.credited(_main, stranger, p) == stranger)
	_check("credit: no killer stays none", Wingmen.credited(_main, null, p) == null)
	_check("credit: without a Main nothing is mapped", Wingmen.credited(null, wing, p) == wing)
	var victim := _pirate("corvette", p.global_position + Vector3(0, 0, -3000.0), 6, false)
	var sys := _main.state.current_system
	var m := {"id": 77, "kind": "defend", "giver": "x", "faction": "", "title": "", "system": sys, "station": "", "link": -1,
		"item": "", "units": 0.0, "kills": 5, "spec": {"attacker": "pirates"}, "score": 0, "progress": 0.0, "reward_cr": 0,
		"reward_rep": 0, "event": -1, "until": 1.0e12}
	_main.state.missions.append(m)
	_main.events.ship_destroyed.emit(sys, victim, stranger)
	_check("credit: a defend mission does not move on a stranger's kill", (m["progress"] as float) == 0.0, str(m["progress"]))
	_main.events.ship_destroyed.emit(sys, victim, wing)
	_check("credit: a defend mission counts the wingman's kill", (m["progress"] as float) == 1.0, str(m["progress"]))
	_main.events.ship_destroyed.emit(sys, victim, p)
	_check("credit: and still the owner's own", (m["progress"] as float) == 2.0, str(m["progress"]))
	_main.state.missions.erase(m)
	# The faction's kill pause (WorldDirector) starts for a wingman kill as for the owner's.
	var v2 := _pirate("corvette", p.global_position + Vector3(0, 0, -2500.0), 7, false)
	v2.faction_id = "credit_test_faction"
	_main.events.ship_destroyed.emit(sys, v2, stranger)
	_check("credit: no kill pause for a stranger's kill", not _main.director._last_kill.has("credit_test_faction"))
	_main.events.ship_destroyed.emit(sys, v2, wing)
	_check("credit: kill pause for the wingman's kill", _main.director._last_kill.has("credit_test_faction"))
	_kill_ship(stranger)
	_kill_ship(victim)
	_kill_ship(v2)


func _rock_near_player() -> VoxelBody:
	var best: VoxelBody = null
	var best_d := INF
	for r in Sensors.rocks(_main.player):
		if MineExec.ore_cell(r, _main.player.global_position) < 0:
			continue
		var d := Sensors.pos_of(r).distance_to(_main.player.global_position)
		if d < best_d:
			best = r
			best_d = d
	return best


## The inspector key while an agent flies: the inspector looks at this very game, no key takes the helm, and it closes again.
func _t_watch() -> void:
	var p := _main.player
	await _connect(TOKEN_PILOT)
	await _frames(3)
	await _press_f6()
	_check("watch: the pilot flies", _wm.driving_seat() == PILOT)
	_cmds.submit(PILOT, "say", {"text": "Digging here.", "loud": false}, "seat")
	await _press(&"inspector")
	var sh := InspectorBoot.shell
	_check("watch: the inspector opened on the same game", InspectorBoot.watching and sh != null and sh.ctx.main == _main and not Main.observer)
	if sh == null:
		return
	var hud_layer := _main.hud.get_parent() as CanvasLayer
	await _frames(10)
	_check("watch: free camera instead of the cockpit", sh.ctx.cam.current and not _main.cam.current and not hud_layer.visible)
	_check("watch: the camera follows the ship", sh.ctx.cam.mode == InspectorCam.Mode.ORBIT and sh.ctx.cam.target == p and sh.ctx.selection == p)
	_check("watch: only the live page is offered", sh._tabs.keys() == ["agents"], str(sh._tabs.keys()))
	var cap := sh.get_node("WatchCaption") as WatchCaption
	_check("watch: the caption shows what the agent said", cap._said.text == "Pilot: Digging here.", cap._said.text)
	Input.action_press("thrust_forward")
	await _frames(6)
	Input.action_release("thrust_forward")
	await _press_f6()
	_check("watch: neither a flight key nor F6 takes the helm", _wm.driving_seat() == PILOT)
	var m := _cmds.submit(PILOT, "mine", {"until_cargo": 20.0}, "seat")
	_check("watch: the agent goes on playing", m.ok, m.code + " " + m.reason)
	await _press(&"inspector")
	await _frames(3)
	_check("watch: closed again", not InspectorBoot.watching and not is_instance_valid(sh) and _main.cam.current and hud_layer.visible and not UiModal.is_open())
	_check("watch: same ship, same pilot, nothing saved or rebooted", _main.player == p and _wm.driving_seat() == PILOT and InspectorBoot.return_state == null)


## The host gave the helm for good (`--handover`): this agent may jump and build, one that borrowed the ship with F6 may not.
func _t_captain() -> void:
	await _connect(TOKEN_PILOT)
	await _frames(3)
	await _press_f6()
	var gate := _main.system.gates()[0]
	var no := _cmds.submit(PILOT, "jump", {"gate": gate.gate_id}, "seat")
	_check("captain: a borrowed ship does not jump", no.code == "not_allowed", no.code)
	var peace := Fleet.spawn(_main.system, Fleet.blueprint("corvette", "cranefolk", 1), Teams.of_faction("cranefolk"), "cranefolk",
		Transform3D(Basis.IDENTITY, _main.player.global_position + Vector3(0, 0, -900)))
	await _frames(2)
	var target := {"body": _id(peace)}
	var calm := _cmds.submit(PILOT, "attack", target, "seat")
	_check("captain: a borrowed ship starts no war", calm.code == "invalid_target", calm.code + " " + calm.reason)
	_wm.auto_handover_seat = PILOT
	var war := _cmds.submit(PILOT, "attack", target, "seat")
	_check("captain: may attack a ship at peace", war.ok, war.code + " " + war.reason)
	_cmds.submit(PILOT, "cancel_intent", {}, "seat")
	peace.queue_free()
	var far := _cmds.submit(PILOT, "jump", {"gate": gate.gate_id}, "seat")
	_check("captain: not from across the system", far.code == "refused" and far.reason.contains("fly to it first"), far.code + " " + far.reason)
	_main.player.global_position = gate.global_position + gate.global_basis.z * 300.0
	_main.player.reset_physics_interpolation()
	await _frames(2)
	var from := _main.state.current_system
	await _press(&"inspector")
	var ok := _cmds.submit(PILOT, "jump", {"gate": gate.gate_id}, "seat")
	_check("captain: jumps through the gate", ok.ok, ok.code + " " + ok.reason)
	var n := 0
	while (_main.state.current_system == from or _main.jump.state != JumpController.State.IDLE) and n < 90 * HZ:
		await physics_frame
		n += 1
	_check("captain: arrived and still flying", _main.state.current_system != from and _wm.driving_seat() == PILOT, "after %.1f s, driver '%s'" % [float(n) / HZ, _wm.driving_seat()])
	var cam := InspectorBoot.shell.ctx.cam
	_check("captain: the inspector went along through the gate", InspectorBoot.watching and cam.current and cam.target == _main.player
		and cam.global_position.distance_to(_main.player.global_position) < 200.0, "%.0f m" % cam.global_position.distance_to(_main.player.global_position))
	var hud_layer := _main.hud.get_parent() as CanvasLayer
	_check("captain: the cockpit stays hidden meanwhile", not hud_layer.visible and not _main.cam.current)


func _press(action: StringName) -> void:
	var ev := InputEventAction.new()
	ev.action = action
	ev.pressed = true
	Input.parse_input_event(ev)
	await _frames(2)


func _t_handover() -> void:
	var p := _main.player
	var ctrl := _main.ctrl
	await _connect(TOKEN_PILOT)
	await _frames(3)
	var seat := _main.seats.get_seat(PILOT)
	_check("handover: the pilot seat has no ship of its own", seat != null and seat.role == "pilot" and seat.ship == null)
	_check("handover: the owner drives at first", ctrl.driver == "" and _wm.driving_seat() == "")
	var changes: Array[String] = []
	_wm.handover_changed.connect(func(id: String, on: bool) -> void: changes.append("%s:%s" % [id, on]))
	# Without a handover the agent may not fly the owner's ship.
	var rock := _rock_near_player()
	_check("handover: a rock with ore is near", rock != null)
	if rock == null:
		return
	var no := _cmds.submit(PILOT, "mine", {"until_cargo": 20.0}, "seat")
	_check("handover: no intents before the handover (the pilot seat has no ship)", not no.ok and no.code == "no_ship", no.code)
	await _press_f6()
	_check("handover: F6 hands the ship to the pilot seat", ctrl.driver == PILOT and _wm.driving_seat() == PILOT, ctrl.driver)
	_check("handover: seat.driving_local and the ship is the owner's", seat.driving_local and seat.ship == p)
	_check("handover: the local seat keeps the ship", _main.seats.local_seat().ship == p)
	_check("handover: the takeover line names the agent", _wm.takeover_line() == "Agent Pilot is flying. Press F6 or any flight key to take over.", _wm.takeover_line())
	_check("handover: the agent heard handover on", _events(PILOT, "handover").size() == 1 and _events(PILOT, "handover")[0]["on"] == true)
	_check("handover: handover_changed on", changes == ["%s:true" % PILOT], str(changes))
	var ore0 := MineExec.ore_units(p)
	var m := _cmds.submit(PILOT, "mine", {"until_cargo": 20.0}, "seat")
	_check("handover: mine accepted on the owner's ship", m.ok, m.code + " " + m.reason)
	var it := _ap.current(PILOT)
	var n := 0
	while it != null and it.is_active() and n < 300 * HZ and MineExec.ore_units(p) < 5.0:
		await physics_frame
		n += 1
	var ore1 := MineExec.ore_units(p)
	print("MEASURE handover: ore %.1f -> %.1f after %.1f s of mining on the owner's ship" % [ore0, ore1, float(n) / HZ])
	_check("handover: ore rises on the local ship", ore1 > ore0 + 1.0, "%.1f -> %.1f" % [ore0, ore1])
	_check("handover: the controller stayed the agent's", ctrl.driver == PILOT)
	# Eject, jump and build stay with the owner.
	var ej := _cmds.submit(PILOT, "eject", {}, "seat")
	_check("handover: eject by the agent -> not_allowed", not ej.ok and ej.code == "not_allowed", ej.code)
	# The owner touches a flight key.
	var intent_before := _ap.current(PILOT)
	_check("handover: an intent is running before the takeover", intent_before != null and intent_before.is_active() or ore1 >= 20.0)
	Input.action_press("thrust_forward")
	var k := 0
	while ctrl.driver != "" and k < 6:
		await physics_frame
		k += 1
	print("MEASURE handover: driver cleared %d ticks after the press" % k)
	_check("handover: a thrust press takes the ship back (within 2 ticks of the press)", ctrl.driver == "" and k <= 2, "driver '%s' after %d" % [ctrl.driver, k])
	_check("handover: the agent's intent is gone in the same tick", _ap.current(PILOT) == null)
	_check("handover: driving_local off, seat ship null", not seat.driving_local and seat.ship == null and _wm.driving_seat() == "")
	var ang := rad_to_deg(ctrl.aim.get_rotation_quaternion().angle_to(p.global_basis.get_rotation_quaternion()))
	# The agent may still be turning the ship: allow what one tick of its angular velocity covers.
	var slack := rad_to_deg(p.angular_velocity.length()) / 60.0
	_check("handover: ctrl.aim within 0.5 degrees (+ one tick of turn) of the ship basis", ang <= 0.5 + slack, "%.3f deg, slack %.3f" % [ang, slack])
	await _frames(2)
	_check("handover: the next tick's cmd_thrust is the human input", p.cmd_thrust.length() > 0.1, str(p.cmd_thrust))
	Input.action_release("thrust_forward")
	_check("handover: the agent heard handover off and the notice",
		_events(PILOT, "handover").size() == 2 and _events(PILOT, "handover")[1]["on"] == false
		and _events(PILOT, "notice").filter(func(e: Dictionary) -> bool: return e["text"] == "Owner took control").size() == 1,
		str(_events(PILOT, "handover")) + str(_events(PILOT, "notice")))
	_check("handover: handover_changed off", changes == ["%s:true" % PILOT, "%s:false" % PILOT], str(changes))
	_check("handover: no takeover line afterwards", _wm.takeover_line() == "")
	await _frames(5)
	# F6 again hands it over, F6 once more takes it back.
	await _press_f6()
	_check("handover: F6 hands over again", ctrl.driver == PILOT, ctrl.driver)
	await _press_f6()
	_check("handover: F6 while driven takes it back", ctrl.driver == "" and not seat.driving_local, ctrl.driver)
	# A disconnect takes it back as well.
	await _press_f6()
	_check("handover: handed over a third time", ctrl.driver == PILOT)
	_clients[0].peer.close()
	n = 0
	while ctrl.driver != "" and n < 120:
		await physics_frame
		n += 1
	_check("handover: the seat disconnecting takes it back", ctrl.driver == "" and _wm.driving_seat() == "", "driver '%s' after %d ticks" % [ctrl.driver, n])


## While the agent flies the owner's ship, what hits it (and what loses it) is the agent's business too.
func _t_handover_hits() -> void:
	var p := _main.player
	_teleport_player(Vector3(0, 3000, 0))
	await _connect(TOKEN_PILOT)
	await _frames(3)
	var events := Observer.of(_main).events
	await _press_f6()
	_check("handover_hits: the pilot flies the ship", _wm.driving_seat() == PILOT, _main.ctrl.driver)
	_check("handover_hits: seat_of_ship names the seat that flies", _main.seats.seat_of_ship(p) == _main.seats.get_seat(PILOT))
	var src := _pirate("fighter", p.global_position + Vector3(0, 0, -900), 3, false)
	await _frames(2)
	var hits0 := _events(PILOT, "hit_taken").size()
	_main.combat.apply_hit(p, p.global_position, Vector3.UP, 0, 5.0, 0.5, src, 1, src.global_position)
	await _frames(ObsEvents.HIT_WINDOW_TICKS + 3)
	_check("handover_hits: the pilot hears hit_taken", _events(PILOT, "hit_taken").size() > hits0, str(_events(PILOT, "hit_taken")))
	_check("handover_hits: the pilot hears under_fire", _events(PILOT, "under_fire").size() == 1)
	_check("handover_hits: the pilot is under fire", events.under_fire(PILOT))
	_check("handover_hits: the attacker is named to the pilot", events.hitters(PILOT).has(_id(src)), str(events.hitters(PILOT)))
	var memory := _ap._fire._hits.get(PILOT, {}) as Dictionary
	_check("handover_hits: the pilot's fire policy remembers who hit", memory.has(src), str(_ap._fire._hits.keys()))
	# Only the observer listens from here: the real listeners would eject the owner and end the handover.
	for sig: Signal in [p.disabled, p.died]:
		for con: Dictionary in sig.get_connections():
			var c := con["callable"] as Callable
			var o := c.get_object()
			if not (o is ObsEvents or o is ObsEvents.ShipHooks):
				sig.disconnect(c)
	p.disabled.emit("test")
	_check("handover_hits: the pilot hears disabled", _events(PILOT, "disabled").size() == 1, str(_events(PILOT, "disabled").size()))
	p.died.emit()
	_check("handover_hits: the pilot hears ship_lost", _events(PILOT, "ship_lost").size() == 1, str(_events(PILOT, "ship_lost").size()))
	_check("handover_hits: the owner's seat still hears disabled and ship_lost", _events("local", "disabled").size() == 1
			and _events("local", "ship_lost").size() == 1)
	_wm.take_back("test")
	p.disabled.emit("test")
	p.died.emit()
	_check("handover_hits: after take_back the pilot hears no more of the ship",
			_events(PILOT, "disabled").size() == 1 and _events(PILOT, "ship_lost").size() == 1)
	_check("handover_hits: after take_back the owner's seat still does",
			_events("local", "disabled").size() == 2 and _events("local", "ship_lost").size() == 2)
	_kill_ship(src)


func _t_handover_flag() -> void:
	_wm.auto_handover_seat = PILOT
	_check("handover_flag: nobody drives before the pilot connects", _main.ctrl.driver == "")
	await _connect(TOKEN_PILOT)
	await _frames(3)
	_check("handover_flag: handed over on connect without any key", _main.ctrl.driver == PILOT and _wm.driving_seat() == PILOT, _main.ctrl.driver)
	_check("handover_flag: the answer was ok", _wm.auto_result != null and _wm.auto_result.ok)
	_wm.take_back("test")
	_check("handover_flag: take_back works", _main.ctrl.driver == "")


func _t_handover_refused() -> void:
	var seat_wing := _main.seats.add_seat("agent:w2", PlayerSession.Kind.AGENT, "W2")
	seat_wing.role = "wingman"
	seat_wing.connected = true
	var c := await _connect(TOKEN_PILOT)
	await _frames(3)
	var seat := _main.seats.get_seat(PILOT)
	var ctrl := _main.ctrl
	# docked
	_main.docked_at = "home"
	var r := _wm.handover(PILOT)
	_check("handover_refused_docked: refused while docked", not r.ok and r.code == "refused" and r.reason.contains("Undock"), "%s %s" % [r.code, r.reason])
	_check("handover_refused_docked: nothing changed", ctrl.driver == "" and not seat.driving_local and seat.ship == null)
	_check("handover_refused_docked: the agent got a notice", _events(PILOT, "notice").size() == 1, str(_events(PILOT, "notice")))
	_main.docked_at = ""
	# build mode
	_main.build.active = true
	var rb := _wm.handover(PILOT)
	_check("handover_refused_docked: refused in build mode", not rb.ok and rb.reason.contains("build"), rb.reason)
	_main.build.active = false
	# shuttle
	_main.player.is_escape = true
	var rs := _wm.handover(PILOT)
	_check("handover_refused_docked: refused in the shuttle", not rs.ok and rs.reason.contains("shuttle"), rs.reason)
	_main.player.is_escape = false
	# the wrong role
	var rw := _wm.handover("agent:w2")
	_check("handover_refused_docked: a wingman seat cannot take the helm", not rw.ok and rw.code == "not_allowed", rw.code)
	var ru := _wm.handover("agent:nobody")
	_check("handover_refused_docked: unknown seat", not ru.ok and ru.code == "no_seat", ru.code)
	# and then it works
	var ok := _wm.handover(PILOT)
	_check("handover_refused_docked: free sky -> ok", ok.ok, ok.reason)
	var again := _wm.handover(PILOT)
	_check("handover_refused_docked: a second handover is busy", not again.ok and again.code == "busy", again.code)
	_wm.take_back("test")
	c.peer.close()


func _t_save_clean() -> void:
	_main.save.write("before")
	var before := FileAccess.get_file_as_string(SaveGame.path_of("before"))
	await _connect(TOKEN_WING)
	await _frames(3)
	_check("save_clean: a wingman is in the world", _wm.wingman_ship(WING) != null)
	_main.save.autosave()
	var wrote := _main.save.write("withwing")
	_check("save_clean: the save was written", wrote == OK, SaveGame.last_error)
	var after := FileAccess.get_file_as_string(SaveGame.path_of("withwing"))
	var st := SaveGame.read(SaveGame.path_of("withwing"))
	_check("save_clean: the save reads back (round trip)", st != null, SaveGame.last_error)
	_check("save_clean: no seat id in the save", not after.contains("agent:"), "found")
	# Same size class as the save without a wingman: the fields are the old ones, nothing was added for 1.9.
	var keys_before := (JSON.parse_string(before) as Dictionary).keys()
	var keys_after := (JSON.parse_string(after) as Dictionary).keys()
	keys_before.sort()
	keys_after.sort()
	_check("save_clean: the same top-level fields as without a wingman", keys_before == keys_after, str(keys_after))
	_check("save_clean: the saved ship is the owner's", st != null and st.ship.size() == (SaveGame.read(SaveGame.path_of("before")).ship).size())


func _t_observer_off() -> void:
	_check("observer_off: the observer flag is on", Main.observer)
	var seat := _main.seats.add_seat(WING, PlayerSession.Kind.AGENT, "Wing")
	seat.role = "wingman"
	seat.connected = true
	_port.seat_connected.emit(seat)   # a connection cannot exist in observer mode; the signal is forced
	await _frames(5)
	_check("observer_off: no wingman spawns", _wm.wingman_ship(WING) == null and seat.ship == null and _count_wingmen() == 0)
	var pilot := _main.seats.add_seat(PILOT, PlayerSession.Kind.AGENT, "Pilot")
	pilot.role = "pilot"
	pilot.connected = true
	var r := _wm.handover(PILOT)
	_check("observer_off: no handover", not r.ok and _main.ctrl.driver == "", "%s %s" % [r.code, r.reason])


## Two wingmen that are to earn money fly miners (tools/mp_host.gd --wingman-class=miner): the frigate has no mining laser.
func _t_wingman_miner() -> void:
	await _connect(TOKEN_WING)
	await _frames(3)
	var s := _wm.wingman_ship(WING)
	_check("wingman_miner: a ship with mining lasers", s != null and s.lasers_local.size() > 0,
		str(s.lasers_local.size() if s != null else -1))
	var r := _cmds.submit(WING, "mine", {}, "seat")
	_check("wingman_miner: the mine order is taken", r.ok, "%s %s" % [r.code, r.reason])
