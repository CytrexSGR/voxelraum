extends SceneTree
## Base shuttle, forced ejection, rebuild at a dock, wrecks, save (docs/plan-day-shuttle.md, S1a). Real Main scene,
## headless. Run (scratch save folder, never the real one):
## XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_escape.gd
## Optional: -- --only=eject | forced | invulnerable | rescue | away | wreck | save | off | cost

const TimingCalib := preload("res://tests/timing_calib.gd")
const DIR := "/tmp/voxelraum_test_escape/"

var _failed := 0
var _main: Main
var _notes: Array[String] = []
## The new ship's ore at the moment of the rebuild notice (before a dock unloads it).
var _rebuilt_cargo: Dictionary = {}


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
	if only == "" or only == "eject":
		await _test_eject_reasons()
		await _test_no_thruster_design()
		await _test_manual_refusals()
	if only == "" or only == "forced":
		await _test_forced_docked()
		await _test_forced_build()
		await _test_forced_tunnel()
	if only == "" or only == "invulnerable":
		await _test_invulnerable_untargeted()
	if only == "" or only == "rescue":
		await _test_dock_rescue()
		await _test_fee_cap_and_cargo_lost()
		await _test_build_refused()
	if only == "" or only == "away":
		await _test_away()
	if only == "" or only == "wreck":
		await _test_wreck_dissolve()
		await _test_wreck_cap()
	if only == "" or only == "save":
		await _test_save_load()
		_test_old_save()
	if only == "" or only == "off":
		await _test_escape_off()
	if only == "" or only == "cost":
		await _test_wreck_cost()
	await _end()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers ---------------------------------------------------------------------------------

func _boot(gs: GameState = null) -> Main:
	await _end()
	Main.boot_state = gs if gs != null else GameState.new_game(1)
	_main = (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(_main)
	current_scene = _main
	await physics_frame
	await physics_frame
	await physics_frame
	_notes.clear()
	_rebuilt_cargo = {}
	if _main.events != null:
		_main.events.notify.connect(func(t: String, _l: int, _a: String) -> void:
			_notes.append(t)
			if t.contains("rebuilt") and is_instance_valid(_main.player):
				_rebuilt_cargo = _main.player.cargo.duplicate())
	return _main


func _end() -> void:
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


func _cells(s: VoxelBody, id: int) -> PackedInt32Array:
	var out := PackedInt32Array()
	for i in s.grid.cells.size():
		if s.grid.cells[i] == id:
			out.append(i)
	return out


func _wait_active(m: Main, max_frames: int) -> bool:
	for i in max_frames:
		if m.escape.active():
			return true
		await physics_frame
	return m.escape.active()


## Moves the player next to the home station, slow, and waits until the dock is entered.
func _to_home_dock(m: Main) -> void:
	m.player.global_position = m.station.com_world() + Vector3(0, 0, m.station.dock_range() * 0.5)
	m.player.linear_velocity = Vector3.ZERO
	m.player.angular_velocity = Vector3.ZERO
	m.player.reset_physics_interpolation()


func _has_note(part: String) -> bool:
	for n in _notes:
		if n.contains(part):
			return true
	return false


# --- 1, 2: the reasons ----------------------------------------------------------------------------

func _test_eject_reasons() -> void:
	# thrusters
	var m := await _boot()
	var p := m.player
	var died: Array[int] = []
	var reasons: Array[String] = []
	p.died.connect(func() -> void: died.append(1))
	p.disabled.connect(func(r: String) -> void: reasons.append(r))
	p.cargo = {Blocks.IRON: 6.5}
	p.goods = {"steel": 3.0}
	var core_count := _cells(p, Blocks.CORE).size()
	_check("player ejects with escape on", p.ejects and m.escape != null)
	p.drop_cells(_cells(p, Blocks.THRUSTER))
	var ok := await _wait_active(m, 20)
	var sh := m.player
	_check("thrusters: shuttle is the player", ok and sh != p and sh.is_escape and sh.invulnerable)
	_check("thrusters: reason", reasons == ["thrusters"], str(reasons))
	_check("thrusters: ctrl, cam, hud, panel, save, map, menu bound", m.ctrl.ship == sh and m.cam.ship == sh and m.hud.ship == sh
			and m.station_panel.ship == sh and m.save.ship == sh and m.galaxy_map.player == sh and m.station_menu.ship == sh)
	_check("thrusters: raid knows the shuttle", m.raid.player == sh)
	_check("thrusters: shuttle is under the system, in the tree", sh.get_parent() == m.system and sh.is_inside_tree())
	var w := m.escape.player_wreck()
	_check("thrusters: player wreck with the old cargo", w != null and w.player_wreck and is_equal_approx(w.cargo.get(Blocks.IRON, 0.0) as float, 6.5)
			and is_equal_approx(w.goods.get("steel", 0.0) as float, 3.0), str(w.cargo if w != null else {}))
	_check("thrusters: wreck is under the system", w != null and w.get_parent() == m.system)
	_check("thrusters: state.escape is set", not m.state.escape.is_empty() and m.state.escape.has("shuttle"))
	_check("thrusters: the shuttle has cores and thrusters", _cells(sh, Blocks.CORE).size() == 2 and _cells(sh, Blocks.THRUSTER).size() == 4 and core_count > 0)
	_check("thrusters: old ship is hidden at once", not p.visible and p.collision_layer == 0)
	await _frames(130)
	_check("thrusters: old ship freed within 2 s", not is_instance_valid(p))
	_check("thrusters: never died", died.is_empty())
	_check("thrusters: notice", _has_note("base shuttle launched"), str(_notes))

	# core
	m = await _boot()
	p = m.player
	reasons.clear()
	p.disabled.connect(func(r: String) -> void: reasons.append(r))
	p.drop_cells(_cells(p, Blocks.CORE))
	ok = await _wait_active(m, 20)
	_check("core: shuttle", ok and reasons == ["core"], str(reasons))

	# hull: the core and the thrusters stay, the hull fraction falls to the line
	m = await _boot()
	p = m.player
	reasons.clear()
	p.disabled.connect(func(r: String) -> void: reasons.append(r))
	p.hp_lost = p.initial_hp * 0.9
	var arm := _cells(p, Blocks.ARMOR)
	p.drop_cells(PackedInt32Array([arm[0]]))
	ok = await _wait_active(m, 20)
	_check("hull: shuttle", ok and reasons == ["hull"], str(reasons))

	# above the line: nothing happens
	m = await _boot()
	p = m.player
	p.hp_lost = p.initial_hp * 0.5
	arm = _cells(p, Blocks.ARMOR)
	p.drop_cells(PackedInt32Array([arm[0]]))
	await _frames(10)
	_check("hull: 50 % is not disabled", not m.escape.active() and m.player == p and p.alive)

	# manual
	m = await _boot()
	p = m.player
	reasons.clear()
	p.disabled.connect(func(r: String) -> void: reasons.append(r))
	_check("manual: request accepted", m.escape.request_eject("manual"))
	await _frames(2)
	_check("manual: shuttle", m.escape.active() and m.player.is_escape)
	_check("manual: notice", _has_note("Base shuttle launched"), str(_notes))


func _test_no_thruster_design() -> void:
	var m := await _boot()
	var p := m.player
	var thr: Array[Vector3i] = []
	for i in _cells(p, Blocks.THRUSTER):
		thr.append(p.grid.coords(i))
	p.remove_cells(thr)
	await _frames(3)
	_check("no_thruster_design: a design without thrusters stays", p.n_thrusters_initial == 0 and p.alive and not m.escape.active(),
			"initial %d alive %s" % [p.n_thrusters_initial, str(p.alive)])
	var arm := _cells(p, Blocks.ARMOR)
	p.drop_cells(PackedInt32Array([arm[0]]))
	await _frames(10)
	_check("no_thruster_design: losing a cell does not disable it", p.alive and m.player == p and not m.escape.active())


func _test_manual_refusals() -> void:
	var m := await _boot()
	var p := m.player
	# docked
	_to_home_dock(m)
	await _frames(4)
	_check("refusals: docked at home", m.docked_at == "home", m.docked_at)
	_check("refusals: docked", not m.escape.request_eject("manual") and not m.escape.active() and m.player == p)
	_check("refusals: docked notice", _has_note("docked"), str(_notes))
	# build mode (needs the dock)
	_check("refusals: build mode opens", m.build.enter())
	_check("refusals: build mode", not m.escape.request_eject("manual") and not m.escape.active())
	m.build.leave()
	# away from the dock
	p.global_position = Vector3(0, 0, 400)
	p.linear_velocity = Vector3.ZERO
	await _frames(4)
	_check("refusals: free again", m.docked_at == "")
	# jump tunnel
	m.jump.state = JumpController.State.TUNNEL
	_check("refusals: tunnel", not m.escape.request_eject("manual") and not m.escape.active())
	m.jump.state = JumpController.State.IDLE
	# modal
	var modal := Control.new()
	m.add_child(modal)
	UiModal.open(modal)
	_check("refusals: modal open", not m.escape.request_eject("manual") and not m.escape.active())
	UiModal.close(modal)
	modal.queue_free()
	# text focus
	var le := LineEdit.new()
	m.add_child(le)
	le.grab_focus()
	await _frames(2)
	_check("refusals: text focus", not m.escape.request_eject("manual") and not m.escape.active())
	le.queue_free()
	await _frames(2)
	# in the shuttle
	_check("refusals: free state ejects", m.escape.request_eject("manual"))
	await _frames(2)
	_check("refusals: in the shuttle", m.escape.active() and not m.escape.request_eject("manual"))


# --- 5: forced cases ---------------------------------------------------------------------------------

func _test_forced_docked() -> void:
	var m := await _boot()
	var p := m.player
	m.state.credits = 100000
	_to_home_dock(m)
	await _frames(4)
	var design_count := p.design.count
	p.cargo = {Blocks.IRON: 40.0}
	p.drop_cells(_cells(p, Blocks.THRUSTER))
	var fee := ShipRepair.quote(p)["credits"] as int
	await _frames(6)
	_check("forced_docked: no shuttle", not m.escape.active() and m.escape.shuttle == null)
	_check("forced_docked: a rebuilt ship flies", m.player != p and not m.player.is_escape and m.player.alive and m.player.ejects)
	_check("forced_docked: design restored", m.player.grid.count == design_count, "%d / %d" % [m.player.grid.count, design_count])
	_check("forced_docked: fee charged", fee > 0 and m.state.credits == 100000 - fee, "%d (fee %d)" % [m.state.credits, fee])
	# The dock unloads ore in the physics ticks before the loss: most of the 40.0 must still be on board.
	var got := _rebuilt_cargo.get(Blocks.IRON, 0.0) as float
	_check("forced_docked: cargo carried over", got > 25.0 and got <= 40.0, "%s of 40.0" % str(_rebuilt_cargo))
	_check("forced_docked: notice", _has_note("Ship lost at the dock"), str(_notes))
	_check("forced_docked: no wreck left", m.escape.player_wreck() == null and m.state.escape.is_empty())


func _test_forced_build() -> void:
	var m := await _boot()
	var p := m.player
	m.state.credits = 100000
	_to_home_dock(m)
	await _frames(4)
	_check("forced_build: build opens", m.build.enter())
	p.drop_cells(_cells(p, Blocks.THRUSTER))
	await _frames(6)
	_check("forced_build: build mode left", not m.build.active)
	_check("forced_build: ship rebuilt at the dock", m.player != p and m.player.alive and not m.player.is_escape and not m.escape.active())
	_check("forced_build: HUD bound to the new ship", m.hud.ship == m.player and m.build.player == m.player)


func _test_forced_tunnel() -> void:
	var m := await _boot()
	var p := m.player
	m.jump.state = JumpController.State.TUNNEL
	p.drop_cells(_cells(p, Blocks.THRUSTER))
	await _frames(6)
	_check("forced_tunnel: waits", m.escape.pending_reason() == "thrusters" and not m.escape.active() and m.player == p)
	_check("forced_tunnel: HUD shows no death", m.hud._player_dead_at < 0.0)
	m.jump.state = JumpController.State.IDLE
	var ok := await _wait_active(m, 10)
	_check("forced_tunnel: shuttle after the tunnel", ok and m.escape.pending_reason() == "")


# --- 6, 7: invulnerable and not targeted -------------------------------------------------------------------

func _test_invulnerable_untargeted() -> void:
	var m := await _boot()
	m.escape.request_eject("manual")
	await _frames(3)
	var sh := m.player
	_check("invulnerable: in the shuttle", m.escape.active())
	# Away from the wreck, the station and the rocks.
	sh.global_position = Vector3(3000, 0, 3000)
	sh.linear_velocity = Vector3.ZERO
	sh.reset_physics_interpolation()
	var n0 := sh.grid.count
	var pos := sh.global_position
	var a := sh.damage_typed(pos, 5.0, 100000.0, 0)
	var b := sh.damage_sphere(pos, 5.0, 100000.0, 1.0, 1.0)
	var c := sh.damage_line(pos + Vector3(0, 0, 30), Vector3(0, 0, -1), 100000.0, 0, null, 100)
	await _frames(3)
	_check("invulnerable: damage entries remove nothing", a.is_empty() and b.is_empty() and sh.grid.count == n0 and (c["cells"] as int) == 0,
			"count %d/%d" % [sh.grid.count, n0])
	# A hostile pirate AI beside it for a long time (the NpcPilot case follows below).
	var pirate := m.spawn_ship_here(Blueprints.pirate(), 1, Transform3D(Basis.IDENTITY, pos + Vector3(0, 0, -120)))
	pirate.team = 1
	var ai := PirateAI.new()
	m.system.add_child(ai)
	ai.ship = pirate
	ai.player = sh
	ai.home = pirate.global_position
	await _frames(60 * 10)
	_check("untargeted: the pirate AI does not attack the shuttle", ai.state != PirateAI.State.ATTACK and ai.target != sh,
			"state %d" % ai.state)
	_check("untargeted: no cell lost in 10 s", sh.grid.count == n0)
	_check("untargeted: targetable filter", not Escape.targetable(sh) and Escape.targetable(pirate))
	# Provoked on top: still no chase
	pirate.last_hit_by = sh
	await _frames(60 * 10)
	_check("untargeted: provoked pirate does not chase", ai.target != sh and sh.grid.count == n0)
	# A pirate NpcPilot 150 m away: it keeps its side (pirate team, weakened damage scale), but never engages.
	var nbp := Fleet.blueprint("corvette", "pirates", 77)
	var nship := Fleet.spawn(m.system, nbp, 1, "pirates", Transform3D(Basis.IDENTITY, pos + Vector3(150, 0, 0)))
	var npil := NpcPilot.new()
	nship.add_child(npil)
	npil.setup(nship, NpcPilot.Mode.PATROL, null, 9)
	npil.player = sh
	await _frames(60 * 4)
	var cnt := sh.grid.count
	_check("untargeted: pirate NpcPilot is hostile but does not engage the shuttle", npil.hostile_to_player() and not npil.engaged and not nship.cmd_fire,
			"hostile %s engaged %s" % [str(npil.hostile_to_player()), str(npil.engaged)])
	_check("untargeted: the pirate NpcPilot keeps the weakened damage scale in the window",
			is_equal_approx(nship.dmg_scale, Tuning.g().pirate_dmg_scale), "dmg_scale %.2f" % nship.dmg_scale)
	_check("untargeted: no cell lost to the pirate NpcPilot", cnt == n0)
	nship.queue_free()
	# Ram: the shuttle drives into a rock at speed
	sh.linear_velocity = Vector3(0, 0, -60)
	await _frames(60 * 40)
	_check("invulnerable: alive and whole after 60 s next to a pirate", sh.alive and sh.grid.count == n0 and m.player == sh,
			"alive %s count %d/%d" % [str(sh.alive), sh.grid.count, n0])


# --- 8, 9: the rebuild --------------------------------------------------------------------------------------

func _test_dock_rescue() -> void:
	var m := await _boot()
	var p := m.player
	m.state.credits = 100000
	# A damaged design: the rebuilt ship must still have full hit points.
	var some := _cells(p, Blocks.ARMOR)
	p.design.hp[some[0]] = 1.0
	var design_count := p.design.count
	p.cargo = {Blocks.IRON: 6.5}
	p.drop_cells(_cells(p, Blocks.THRUSTER))
	await _wait_active(m, 20)
	var fee := m.escape.rescue_fee()
	_check("dock_rescue: fee quoted", fee > 0, str(fee))
	var sh := m.player
	_to_home_dock(m)
	await _frames(8)
	var np := m.player
	_check("dock_rescue: rebuilt", np != sh and not np.is_escape and np.alive and np.ejects and not m.escape.active())
	_check("dock_rescue: cell count is the design's", np.grid.count == design_count, "%d / %d" % [np.grid.count, design_count])
	var all_full := true
	for i in np.grid.cells.size():
		if np.grid.cells[i] != 0 and not is_equal_approx(np.grid.hp[i], Blocks.HP[np.grid.cells[i]]):
			all_full = false
	_check("dock_rescue: every cell has full hp", all_full)
	_check("dock_rescue: credits down by the fee", m.state.credits == 100000 - fee, "%d (fee %d)" % [m.state.credits, fee])
	var want := minf(6.5, np.cargo_cap)
	_check("dock_rescue: cargo back (up to the hold)", is_equal_approx(_rebuilt_cargo.get(Blocks.IRON, 0.0) as float, want) and want > 0.0, "%s want %s" % [str(_rebuilt_cargo), str(want)])
	_check("dock_rescue: wreck gone", m.escape.player_wreck() == null)
	_check("dock_rescue: state.escape empty", m.state.escape.is_empty())
	_check("dock_rescue: everything bound to the new ship", m.ctrl.ship == np and m.cam.ship == np and m.hud.ship == np and m.save.ship == np
			and m.galaxy_map.player == np and m.build.player == np)
	_check("dock_rescue: notice", _has_note("Rescued at home station") and _has_note("cargo recovered"), str(_notes))
	await _frames(130)
	_check("dock_rescue: the shuttle is freed", not is_instance_valid(sh))
	# The next disable launches the shuttle again.
	np.global_position = Vector3(0, 0, 500)
	np.linear_velocity = Vector3.ZERO
	await _frames(4)
	np.drop_cells(_cells(np, Blocks.THRUSTER))
	var ok := await _wait_active(m, 20)
	_check("dock_rescue: the shuttle comes back next time", ok)


func _test_fee_cap_and_cargo_lost() -> void:
	var m := await _boot()
	var p := m.player
	m.state.credits = 100000
	p.cargo = {Blocks.IRON: 6.5}
	p.drop_cells(_cells(p, Blocks.THRUSTER))
	await _wait_active(m, 20)
	var fee := m.escape.rescue_fee()
	m.state.credits = maxi(fee / 2, 1)
	_check("fee_cap: credits below the fee", m.state.credits < fee)
	# The wreck is gone (crumbled or the system changed): the cargo is lost.
	m.escape.player_wreck().queue_free()
	await _frames(3)
	var purse := m.state.credits
	_to_home_dock(m)
	await _frames(8)
	# Short of the fee: the purse stays, the ship waits on the list and he flies a starter (test_ship_hangar).
	_check("fee_cap: short of the fee, nothing is taken", m.state.credits == purse and m.state.hangar.size() == 1
			and (m.state.hangar[0]["state"] as String) == Hangar.LOST and (m.state.hangar[0]["fee"] as int) == fee, str(m.state.credits))
	_check("dock_rescue_cargo_lost: no cargo", not m.escape.active() and m.player.cargo_used() == 0.0)
	_check("dock_rescue_cargo_lost: notice", _has_note("cargo lost"), str(_notes))


func _test_build_refused() -> void:
	var m := await _boot()
	m.escape.request_eject("manual")
	await _frames(3)
	_check("build_refused: in the shuttle", m.escape.active())
	# Same frame as the teleport: the dock event would turn the shuttle into the ship on the next tick.
	m.player.global_position = m.station.com_world() + Vector3(0, 0, m.station.dock_range() * 0.5)
	_check("build_refused: can_enter is false", not m.build.can_enter())
	_check("build_refused: enter is refused", not m.build.enter() and not m.build.active)


# --- 10: away ------------------------------------------------------------------------------------------------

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


func _test_away() -> void:
	var gs := GameState.new_game(1)
	var post := _find_post(gs)
	_check("away: a friendly post exists", not post.is_empty())
	if post.is_empty():
		return
	var entry := post["entry"] as Dictionary
	gs.current_system = post["system"] as int
	gs.visit(gs.current_system)
	gs.credits = 100000
	var m := await _boot(gs)
	await _frames(4)
	_check("away: booted away", m.system != m.home_root and m.player.get_parent() == m.system)
	var p := m.player
	var design_count := p.design.count
	m.escape.request_eject("manual")
	await _frames(3)
	var sh := m.player
	var w := m.escape.player_wreck()
	_check("away: shuttle and wreck under the system node", m.escape.active() and sh.get_parent() == m.system and sh.is_inside_tree()
			and w != null and w.get_parent() == m.system and w.is_inside_tree())
	var d := m.escape.nearest_dock()
	_check("away: nearest dock is a friendly post", str(d.get("id", "")) != "" and str(d.get("id", "")) != "home" and (d.get("dist", 0.0) as float) > 0.0, str(d) + " entry " + str(entry.get("id", "")))
	var st := m.npc_station_by_id(entry["id"] as String)
	_check("away: station found", st != null)
	if st == null:
		return
	sh.global_position = st.global_position + Vector3(0, 0, st.dock_range() * 0.8)
	sh.linear_velocity = Vector3.ZERO
	await _frames(8)
	var np := m.player
	_check("away: rebuilt at the post", np != sh and not np.is_escape and not m.escape.active(), "docked %s" % m.docked_at)
	_check("away: rebuilt ship under the system node and in the tree", np.get_parent() == m.system and np.is_inside_tree())
	_check("away: design restored", np.grid.count == design_count)
	_check("away: cargo notice names the station", _has_note("Rescued at"), str(_notes))
	# Hostile: no rescue
	var gs2 := GameState.new_game(1)
	gs2.current_system = post["system"] as int
	gs2.visit(gs2.current_system)
	gs2.reputation[entry.get("faction", "") as String] = GameState.REP_MIN
	var m2 := await _boot(gs2)
	await _frames(4)
	m2.escape.request_eject("manual")
	await _frames(3)
	var sh2 := m2.player
	var st2 := m2.npc_station_by_id(entry["id"] as String)
	_check("hostile_dock: the post is hostile for the test", gs2.standing(entry.get("faction", "") as String) == GameState.Standing.HOSTILE)
	_check("hostile_dock: it is no rebuild dock", str(m2.escape.nearest_dock().get("id", "")) != (entry["id"] as String), str(m2.escape.nearest_dock()))
	if st2 != null:
		sh2.global_position = st2.global_position + Vector3(0, 0, st2.dock_range() * 0.8)
		sh2.linear_velocity = Vector3.ZERO
		await _frames(10)
		_check("hostile_dock: no rescue", m2.escape.active() and m2.player == sh2, "docked %s" % m2.docked_at)
		_check("hostile_dock: notice", _has_note("Hostile station: no rescue"), str(_notes))


# --- 12: wrecks ----------------------------------------------------------------------------------------------

func _test_wreck_dissolve() -> void:
	var m := await _boot()
	var t := Tuning.g()
	var life0 := t.wreck_life_s
	var crumble0 := t.wreck_crumble_s
	t.wreck_crumble_s = 2.0
	var bp := Blueprints.pirate()
	var s := m.spawn_ship_here(bp, 1, Transform3D(Basis.IDENTITY, Vector3(2000, 0, 2000)))
	var debris0 := m.debris_count()
	var w := Wreck.from_ship(s, 1.0, m.system)
	var n0 := w.grid.count
	_check("wreck_dissolve: a copy of the grid", n0 == s.grid.count and n0 > 0)
	await _frames(70)
	_check("wreck_dissolve: crumbling after life", w.crumbling)
	await _frames(60)
	var left := w.grid.count if is_instance_valid(w) else 0   # a slow start of the timer may have freed it already
	_check("wreck_dissolve: fewer cells while crumbling", left < n0, "%d / %d" % [left, n0])
	await _frames(200)
	_check("wreck_dissolve: freed by 4 s", not is_instance_valid(w) or w.is_queued_for_deletion())
	_check("wreck_dissolve: no debris pieces", m.debris_count() == debris0, "%d / %d" % [m.debris_count(), debris0])
	t.wreck_life_s = life0
	t.wreck_crumble_s = crumble0


func _test_wreck_cap() -> void:
	var m := await _boot()
	m.escape.request_eject("manual")
	await _frames(3)
	var pw := m.escape.player_wreck()
	var proto := m.spawn_ship_here(Blueprints.shuttle(), 1, Transform3D(Basis.IDENTITY, Vector3(2500, 0, 2500)))
	var list: Array[Wreck] = []
	for i in 9:
		var w := Wreck.from_ship(proto, 600.0, m.system)
		w.global_position = m.player.global_position + Vector3(0, 0, -200.0 - 100.0 * i)
		list.append(w)
		m.escape.add_wreck(w)
	var cap := Tuning.g().wrecks_max
	_check("wreck_cap: the farthest NPC wrecks crumble", list.slice(cap).all(func(w: Wreck) -> bool: return w.crumbling))
	_check("wreck_cap: the nearest are kept", list.slice(0, cap).all(func(w: Wreck) -> bool: return not w.crumbling))
	_check("wreck_cap: the player wreck is untouched", pw != null and not pw.crumbling and is_instance_valid(pw))


# --- 13: save ------------------------------------------------------------------------------------------------

func _test_save_load() -> void:
	var m := await _boot()
	var p := m.player
	m.state.credits = 77777
	p.cargo = {Blocks.IRON: 6.5}
	var design_count := p.design.count
	p.drop_cells(_cells(p, Blocks.THRUSTER))
	await _wait_active(m, 20)
	var fee := m.escape.rescue_fee()
	_check("save: written in the shuttle", m.save.write("quick") == OK, SaveGame.last_error)
	_check("save: autosave is not blocked in the shuttle", m.save.blocked_reason() == "", m.save.blocked_reason())
	var gs := SaveGame.read(SaveGame.path_of("quick"))
	_check("save: file reads back", gs != null and not gs.escape.is_empty(), SaveGame.last_error)
	if gs == null:
		return
	var m2 := await _boot(gs)
	await _frames(6)
	_check("save: the shuttle is the player after the load", m2.escape.active() and m2.player.is_escape and m2.player.alive)
	_check("save: nothing else of the ship block hit the shuttle", m2.player.cargo_used() == 0.0 and m2.save.ship == m2.player)
	var w := m2.escape.player_wreck()
	_check("save: wreck cargo equal", w != null and is_equal_approx(w.cargo.get(Blocks.IRON, 0.0) as float, 6.5), str(w.cargo if w != null else {}))
	_check("save: fee kept", m2.escape.rescue_fee() == fee, "%d / %d" % [m2.escape.rescue_fee(), fee])
	_to_home_dock(m2)
	await _frames(8)
	_check("save: dock rescue gives the design back", not m2.escape.active() and not m2.player.is_escape and m2.player.grid.count == design_count,
			"%d / %d" % [m2.player.grid.count, design_count])
	var want := minf(6.5, m2.player.cargo_cap)
	_check("save: cargo recovered from the loaded wreck", is_equal_approx(_rebuilt_cargo.get(Blocks.IRON, 0.0) as float, want), "%s want %s" % [str(_rebuilt_cargo), str(want)])
	_check("save: fee charged after the load", m2.state.credits == 77777 - fee, "%d (fee %d)" % [m2.state.credits, fee])
	_check("save: the next save is a normal ship save", m2.save.write("quick") == OK and SaveGame.read(SaveGame.path_of("quick")).escape.is_empty())


func _test_old_save() -> void:
	var d := GameState.new_game(1).to_dict()
	d.erase("escape")
	_check("old_save: shape ok without escape", GameState.check_shape(d) == "", GameState.check_shape(d))
	var gs := GameState.from_dict(d)
	_check("old_save: escape is {}", gs.escape.is_empty())


# --- 14: off -------------------------------------------------------------------------------------------------

func _test_escape_off() -> void:
	var t := Tuning.g()
	t.escape_enabled = false
	var m := await _boot()
	var p := m.player
	var died: Array[int] = []
	p.died.connect(func() -> void: died.append(1))
	_check("escape_off: no Escape node, no ejects", m.escape == null and not p.ejects)
	p.drop_cells(_cells(p, Blocks.CORE))
	await _frames(10)
	_check("escape_off: core loss is the old death", died.size() == 1 and not p.alive and m.player == p, str(died))
	_check("escape_off: death text path", m.hud._player_dead_at >= 0.0)
	t.escape_enabled = true


# --- 15: cost -----------------------------------------------------------------------------------------------

func _median(a: Array[float]) -> float:
	var b := a.duplicate()
	b.sort()
	return b[b.size() / 2]


func _test_wreck_cost() -> void:
	var m := await _boot()
	var cap := Fleet.blueprint("capital", "shipwrights", 1)
	var ship := m.spawn_ship_here(cap, 1, Transform3D(Basis.IDENTITY, Vector3(3000, 0, -3000)))
	await _frames(5)
	var wm := 1e9
	var pm := 1e9
	var cw: Wreck = null
	# Budget (plan): wreck 8 ms, player 3 ms. Idle PC measures 5.5 and 2.3 ms. The guard is the budget itself, scaled by the
	# load factor of the round (TimingCalib, REF_MS fixed to the real idle time of its workload: the earlier 7.4 ms was
	# measured under load and kept the factor at 1.0 up to a 1.76x slowdown). A miss prints a WARN with both numbers.
	var wl := 8.0
	var pl := 3.0
	var wr := 1e9  # best median relative to its limit (<= 1 passes)
	var pr := 1e9
	for round_i in 3:  # timing noise on a loaded runner: the best round counts
		var wt: Array[float] = []
		for i in 5:
			var t0 := Time.get_ticks_usec()
			var w := Wreck.from_ship(ship, 600.0, m.system)
			wt.append(float(Time.get_ticks_usec() - t0) / 1000.0)
			w.queue_free()
			await _frames(2)
		var pt: Array[float] = []
		for i in 5:
			var t0 := Time.get_ticks_usec()
			Blueprints.player()
			pt.append(float(Time.get_ticks_usec() - t0) / 1000.0)
		var f := TimingCalib.factor()  # same process, right after the samples: how much slower than an idle PC is it now
		wm = minf(wm, _median(wt))
		pm = minf(pm, _median(pt))
		wr = minf(wr, _median(wt) / (wl * f))
		pr = minf(pr, _median(pt) / (pl * f))
		print("COST round %d wreck=%s player=%.2f load factor %.2f" % [round_i, str(wt), _median(pt), f])
		if wr <= 1.0 and pr <= 1.0:
			break
	cw = Wreck.from_ship(ship, 600.0, m.system)
	_check("wreck_cost: copy is exact", cw.grid.count == ship.grid.count and cw.grid.cells == ship.grid.cells and cw.grid.hp == ship.grid.hp
			and is_equal_approx(cw.grid.m, ship.grid.m) and cw.grid.com().is_equal_approx(ship.grid.com()))
	cw.queue_free()
	print("COST wreck_from_ship capital cells=%d best_median_ms=%.2f | Blueprints.player best_median_ms=%.2f" % [ship.grid.count, wm, pm])
	if wm > 8.0 or pm > 3.0:
		print("WARN wreck_cost: over the budget (wreck %.2f ms > 8 or player %.2f ms > 3); rerun alone" % [wm, pm])
	_check("wreck_cost: capital wreck <= 8 ms budget (load-scaled)", wr <= 1.0, "%.2f ms (%.2f x the load-scaled limit)" % [wm, wr])
	_check("wreck_cost: Blueprints.player() <= 3 ms budget (load-scaled)", pr <= 1.0, "%.2f ms (%.2f x the load-scaled limit)" % [pm, pr])
