extends SceneTree
## Inspector core (docs/plan-day-inspector.md I0): registry, stage host, camera, counted time, shields, observer Main,
## clone, entry from the game, shots, start-screen buttons, focus.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_inspector_core.gd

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
	_run()


func _run() -> void:
	await process_frame
	if OS.get_environment("XDG_DATA_HOME") == "":
		print("FAIL setup: XDG_DATA_HOME must point at a scratch dir (the test boots Main)")
		quit(1)
		return
	VoxelBody.async_meshing = false
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder
	_clean_saves()
	_test_registry()
	_test_shots()
	await _test_start_screen()
	await _test_stage()
	await _test_observer_main()
	await _test_entry_from_game()
	await _test_watch_close()
	_clean_saves()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _clean_saves() -> void:
	var d := DirAccess.open(SaveGame.dir())
	if d == null:
		return
	for f in d.get_files():
		d.remove(f)


func _saves_sig() -> String:
	var d := DirAccess.open(SaveGame.dir())
	var out := ""
	if d == null:
		return out
	var files := Array(d.get_files())
	files.sort()
	for f: String in files:
		out += "%s:%d:%d;" % [f, FileAccess.get_file_as_bytes(SaveGame.dir().path_join(f)).size(), FileAccess.get_modified_time(SaveGame.dir().path_join(f))]
	return out


func _frames(n: int) -> void:
	for i in n:
		await physics_frame
	await process_frame


func _free_scene(n: Node) -> void:
	if n != null and is_instance_valid(n):
		n.queue_free()
	if current_scene == n:
		current_scene = null
	await process_frame
	await process_frame


# --- registry --------------------------------------------------------------------------------

func _test_registry() -> void:
	var all := InspectorPages.all()
	var ids: Array[String] = []
	for e in all:
		ids.append(e["id"] as String)
	_check("registry: showroom, world, arena, agents, lab, economy are listed", ids == ["showroom", "world", "arena", "agents", "lab", "economy"], str(ids))
	var av := InspectorPages.available()
	for e in av:
		_check("registry: available page %s exists" % e["id"], ResourceLoader.exists(e["path"] as String))
	_check("registry: unknown id gives an empty entry", InspectorPages.get_entry("nope").is_empty())
	_check("registry: pick_page falls back", InspectorBoot.pick_page("nope") == (av[0]["id"] as String if not av.is_empty() else ""))
	_check("registry: hosts", InspectorPages.HOST_STAGE == 0 and InspectorPages.HOST_WORLD == 1)


# --- shots -----------------------------------------------------------------------------------

func _test_shots() -> void:
	var d := OS.get_environment("XDG_DATA_HOME").path_join("shots_test")
	DirAccess.make_dir_recursive_absolute(d)
	for f in DirAccess.get_files_at(d):
		DirAccess.remove_absolute(d.path_join(f))
	InspectorShots.dir_override = d
	_check("shots: dir_override is used", InspectorShots.dir() == d)
	_check("shots: save(null) returns empty", InspectorShots.save(null, "x") == "")
	var n := DirAccess.get_files_at(d).size()
	_check("shots: nothing written for null", n == 0, str(n))
	var img := Image.create(8, 8, false, Image.FORMAT_RGB8)
	var p := InspectorShots.save(img, "x")
	_check("shots: a real image is written", p != "" and FileAccess.file_exists(p) and p.get_file().begins_with("inspector_x_"), p)
	InspectorShots.dir_override = ""
	_check("shots: without an override it is a whole path", InspectorShots.dir().is_absolute_path(), InspectorShots.dir())


# --- start screen ----------------------------------------------------------------------------

func _find_button(n: Node, text: String) -> Button:
	if n is Button and (n as Button).text == text:
		return n as Button
	for c in n.get_children():
		var r := _find_button(c, text)
		if r != null:
			return r
	return null


func _test_start_screen() -> void:
	var s := StartScreen.new()
	root.add_child(s)
	await process_frame
	_check("start screen: title has an Inspector button", _find_button(s, "Inspector") != null)
	s.queue_free()
	await process_frame
	s = StartScreen.new()
	s.shipped = true
	root.add_child(s)
	await process_frame
	_check("start screen: an exported build has no Inspector button", _find_button(s, "Inspector") == null and _find_button(s, "Options") != null)
	s.queue_free()
	await process_frame
	paused = false
	StartScreen.title_open = false
	StartScreen.shown = true


# --- stage host ------------------------------------------------------------------------------

func _test_stage() -> void:
	Main.observer = false
	InspectorBoot.page = ""
	var stage := (load(InspectorBoot.STAGE_SCENE) as PackedScene).instantiate() as InspectorStage
	root.add_child(stage)
	current_scene = stage
	await _frames(4)
	var shell := stage.get_node_or_null("InspectorShell") as InspectorShell
	_check("stage: the shell exists", shell != null)
	_check("stage: a camera is current", stage.get_node_or_null("InspectorCam") != null and (stage.get_node("InspectorCam") as Camera3D).current)
	if InspectorPages.available().is_empty():
		_check("stage: empty registry shows the placeholder", shell != null and shell.page == null)
	var ctx := shell.ctx
	_check("stage: ctx is the stage host", ctx.host == InspectorPages.HOST_STAGE and ctx.stage == stage)

	var ship := stage.spawn_class("corvette", "shipwrights", 5, 0, Transform3D(Basis.IDENTITY, Vector3.ZERO))
	_check("stage: spawn_class makes a ship", ship != null and ship.alive and ship.get_parent() == stage.bodies)
	var st := stage.spawn_station(NpcStation.Kind.TRADE_POST, "shipwrights", 3, 1, Transform3D(Basis.IDENTITY, Vector3(0, 0, -400)))
	_check("stage: spawn_station makes a station", st != null and st.get_parent() == stage.bodies)
	await _frames(3)
	_check("stage: ctx.bodies lists both", ctx.bodies().has(ship) and ctx.bodies().has(st), str(ctx.bodies().size()))

	# picking
	var cam := ctx.cam
	var ext := InspectorStage.extent(ship)
	cam.look_from(Vector3(0, ext * 0.2, ext * 3.0), ship.global_position)
	await _frames(2)
	var vp := root.get_visible_rect().size
	var hit := InspectorPick.at_screen(cam, vp * 0.5)
	_check("stage: picking the ship at the screen centre", hit == ship, str(hit))
	var miss := InspectorPick.at_screen(cam, Vector2(2, 2))
	_check("stage: picking empty sky returns null", miss == null, str(miss))
	ctx.select(ship)
	_check("stage: select sets the selection", ctx.selection == ship)

	# rebound keys: the camera flies and the exit menu opens with the player's keys, as the help line says
	InputSetup.rebind("thrust_forward", KEY_I)
	InputSetup.rebind("inspector", KEY_J)
	# the camera flies by the wall clock, so how far it gets in a few frames says how fast the machine is (seen: 0.35 m)
	var by_i := await _moved(cam, KEY_I)
	var by_w := await _moved(cam, KEY_W)
	_check("keys: I flies after rebinding", by_i > 0.01, "%.4f m" % by_i)
	_check("keys: W no longer flies", by_w < 0.01, "%.4f m" % by_w)
	await _test_turn_keys(cam, ship)
	await _tap(KEY_J)
	_check("keys: the rebound Inspector key opens the exit menu", shell._dialog != null)
	await _tap(KEY_J)
	_check("keys: and closes it", shell._dialog == null)
	InputSetup.reset_bindings()
	await _tap(KEY_F12)
	_check("keys: F12 again after a reset", shell._dialog != null)
	shell.hide_exit_dialog()
	cam.look_from(Vector3(0, ext * 0.2, ext * 3.0), ship.global_position)
	await _frames(2)

	# info rows
	var rows := InspectorInfo.rows(ship, ctx)
	var keys: Array[String] = []
	for r in rows:
		keys.append(r[0])
	_check("stage: info rows have Name, Faction, Hull, Weapons", keys.has("Name") and keys.has("Faction") and keys.has("Hull") and keys.has("Weapons"), str(keys))
	var fac := ""
	for r in rows:
		if r[0] == "Faction":
			fac = r[1]
	_check("stage: faction row names the shipwrights", fac.to_lower().contains("shipwright"), fac)
	var srows := InspectorInfo.rows(st, ctx)
	var skeys: Array[String] = []
	for r in srows:
		skeys.append(r[0])
	_check("stage: station info rows exist", skeys.has("Name") and skeys.has("Kind"), str(skeys))

	shell.set_toggle("ranges", true)
	await _frames(4)
	shell.lines.rebuild()
	_check("overlays: ranges draw vertices for the selection", shell.lines != null and shell.lines.last_vertex_count > 0, str(shell.lines.last_vertex_count if shell.lines != null else -1))
	shell.set_toggle("labels", true)   # the Showroom page (the default page) switches the core labels off
	await _frames(4)
	_check("overlays: labels are created", shell.overlay != null and shell.overlay.visible_labels() > 0, str(shell.overlay.visible_labels() if shell.overlay != null else -1))
	shell.set_toggle("ranges", false)
	shell.lines.rebuild()
	_check("overlays: ranges off draws nothing", shell.lines.last_vertex_count == 0)

	_test_camera(cam, ship)
	await _test_time(stage)
	await _test_shields(stage, ctx, ship)
	_test_focus(shell)

	await _free_scene(stage)
	InspectorTime.reset()
	_check("stage: leaving resets shield visibility and time", not ShieldSystem.always_visible and Engine.time_scale == 1.0 and not paused)


# --- camera ----------------------------------------------------------------------------------

func _test_camera(cam: InspectorCam, ship: Ship) -> void:
	cam.look_from(Vector3(0, 0, 200), Vector3.ZERO)
	_check("camera: look_from looks down -Z", (-cam.global_basis.z).dot(Vector3(0, 0, -1)) > 0.999, str(-cam.global_basis.z))
	var p0 := cam.global_position
	cam.speed = 10.0
	cam.fly(Vector3(0, 0, -1), 0.5)
	_check("camera: fly forward moves speed*dt", absf(p0.distance_to(cam.global_position) - 5.0) < 0.01, str(p0.distance_to(cam.global_position)))
	_check("camera: hold_dir is part of the API", cam.hold_dir == Vector3.ZERO)
	cam.focus(ship)
	_check("camera: focus orbits the ship", cam.mode == InspectorCam.Mode.ORBIT and cam.target == ship)
	var d0 := cam.distance()
	_check("camera: focus distance is about 2.2 extents", absf(d0 - InspectorStage.extent(ship) * 2.2) < 0.5 and absf(cam.global_position.distance_to(ship.com_world()) - d0) < 0.5,
			"%s vs %s" % [d0, cam.global_position.distance_to(ship.com_world())])
	cam.zoom(1.0)
	_check("camera: zoom in shortens the distance", cam.distance() < d0)
	var pos1 := cam.global_position
	cam.orbit_rotate(Vector2(100, 0))
	_check("camera: orbit keeps the distance, moves the eye", absf(cam.global_position.distance_to(ship.com_world()) - cam.distance()) < 0.5 and cam.global_position.distance_to(pos1) > 0.1)
	cam.fly(Vector3(1, 0, 0), 0.1)
	_check("camera: fly leaves ORBIT for FREE", cam.mode == InspectorCam.Mode.FREE)
	var sp := cam.speed
	cam.faster()
	_check("camera: faster raises the speed", cam.speed > sp)
	cam.slower()
	cam.reset_view()


# --- time ------------------------------------------------------------------------------------

func _test_time(stage: Node) -> void:
	paused = false
	await _frames(3)
	var t0 := InspectorTime.ticks()
	await _frames(5)
	_check("time: ticks advance while running", InspectorTime.ticks() > t0, "%d -> %d" % [t0, InspectorTime.ticks()])
	paused = true
	var p0 := InspectorTime.ticks()
	await _frames(5)
	_check("time: ticks stand still while paused", InspectorTime.ticks() == p0)
	await InspectorTime.step(self, 1)
	_check("time: step(1) is exactly +1", InspectorTime.ticks() == p0 + 1 and paused, "%d vs %d" % [InspectorTime.ticks(), p0 + 1])
	var p1 := InspectorTime.ticks()
	await InspectorTime.step(self, 3)
	_check("time: step(3) is exactly +3", InspectorTime.ticks() == p1 + 3 and paused, "%d vs %d" % [InspectorTime.ticks(), p1 + 3])
	InspectorTime.set_speed(4.0)
	_check("time: set_speed", InspectorTime.speed() == 4.0 and Engine.max_physics_steps_per_frame >= 8)
	paused = false
	for sp: float in [4.0, 0.5]:
		InspectorTime.set_speed(sp)
		await _frames(2)
		var w0 := InspectorTime.world_seconds()
		var k0 := InspectorTime.ticks()
		await _frames(30)
		var dw := InspectorTime.world_seconds() - w0
		var dk := InspectorTime.ticks() - k0
		var want := float(dk) / float(Engine.physics_ticks_per_second) * sp
		_check("time: world seconds follow time_scale at %sx (tick delta is scaled)" % sp, dk > 0 and absf(dw - want) < want * 0.02 + 0.001, "dw %.4f want %.4f ticks %d" % [dw, want, dk])
	InspectorTime.reset()
	_check("time: reset gives 1x unpaused", Engine.time_scale == 1.0 and not paused)
	stage.get_class()


# --- shields ---------------------------------------------------------------------------------

func _test_shields(stage: InspectorStage, ctx: InspectorContext, ship: Ship) -> void:
	var list := get_nodes_in_group("shield_systems")
	var live: Array[ShieldSystem] = []
	for n in list:
		var s := n as ShieldSystem
		if s != null and s.state != ShieldSystem.State.NONE and stage.is_ancestor_of(s):
			live.append(s)
	_check("shields: the corvette has a shield system in the group", live.size() > 0, str(list.size()))
	ShieldSystem.set_always_visible(self, true)
	await _frames(2)
	var all_vis := not live.is_empty()
	for s in live:
		if s.state == ShieldSystem.State.UP and not s._mesh.visible:
			all_vis = false
	_check("shields: set_always_visible shows every UP bubble", all_vis and ShieldSystem.always_visible)
	var up: ShieldSystem = null
	for s in live:
		if s.state == ShieldSystem.State.UP:
			up = s
	if up != null:
		up._vis_left = ShieldSystem.FADE_S
		up._apply_visibility()
		var glow_hit: float = up._mat.get_shader_parameter("glow")
		up._vis_left = 0.0
		up._apply_visibility()
		var glow_idle: float = up._mat.get_shader_parameter("glow")
		_check("shields: overlay on, a hit flashes brighter than the steady glow", glow_hit > glow_idle + 0.1, "%.2f vs %.2f" % [glow_hit, glow_idle])
	ShieldSystem.set_always_visible(self, false)
	_check("shields: and switches back", not ShieldSystem.always_visible)
	ctx.select(null)
	ship.get_class()


func _send(k: Key, pressed: bool) -> void:
	var e := InputEventKey.new()
	e.physical_keycode = k
	e.keycode = k
	e.pressed = pressed
	Input.parse_input_event(e)
	Input.flush_buffered_events()


func _tap(k: Key) -> void:
	_send(k, true)
	_send(k, false)
	await _frames(2)


## How far the camera gets while `k` is held for a few frames.
## The camera flies in real time and a fast machine draws six frames in next to nothing: hold the key for 0.1 s of real time.
func _moved(cam: InspectorCam, k: Key) -> float:
	var from := cam.global_position
	var t0 := Time.get_ticks_msec()
	_send(k, true)
	await _frames(6)
	while Time.get_ticks_msec() - t0 < 100:
		await _frames(1)
	_send(k, false)
	await _frames(2)
	return cam.global_position.distance_to(from)


## Q/E turn, inspector_up/_down (Y/X on a German keyboard) go straight up and down, whatever the camera looks at.
func _test_turn_keys(cam: InspectorCam, ship: Ship) -> void:
	cam.look_from(Vector3(0, 200, 200), Vector3.ZERO)
	var p0 := cam.global_position
	var right := cam.global_basis.x
	await _moved(cam, KEY_Q)
	_check("keys: Q turns the view left", (-cam.global_basis.z).dot(right) < -0.01, str(-cam.global_basis.z))
	cam.look_from(p0, Vector3.ZERO)
	await _moved(cam, KEY_E)
	_check("keys: E turns the view right", (-cam.global_basis.z).dot(right) > 0.01, str(-cam.global_basis.z))
	_check("keys: turning keeps the place", cam.global_position.is_equal_approx(p0), str(cam.global_position))
	await _moved(cam, KEY_Z)
	var up := cam.global_position - p0
	_check("keys: Y (physical Z) goes straight up", up.y > 0.01 and Vector2(up.x, up.z).length() < 0.001, str(up))
	cam.look_from(p0, Vector3.ZERO)
	await _moved(cam, KEY_X)
	var down := cam.global_position - p0
	_check("keys: X goes straight down", down.y < -0.01 and Vector2(down.x, down.z).length() < 0.001, str(down))
	cam.focus(ship)
	var dist := cam.distance()
	right = cam.global_basis.x
	await _moved(cam, KEY_E)
	_check("keys: E goes round a followed ship and keeps it", cam.mode == InspectorCam.Mode.ORBIT and cam.target == ship
			and absf(cam.global_position.distance_to(ship.com_world()) - dist) < 0.5 and (-cam.global_basis.z).dot(right) > 0.01,
			"%s %s" % [cam.mode, -cam.global_basis.z])
	cam.free_fly()


# --- focus -----------------------------------------------------------------------------------

func _all_buttons(n: Node, out: Array[BaseButton]) -> void:
	if n is BaseButton:
		out.append(n as BaseButton)
	for c in n.get_children():
		_all_buttons(c, out)


func _test_focus(shell: InspectorShell) -> void:
	var bs: Array[BaseButton] = []
	_all_buttons(shell, bs)
	var bad := 0
	for b in bs:
		if b.focus_mode != Control.FOCUS_NONE:
			bad += 1
	_check("focus: every shell button has FOCUS_NONE (%d buttons)" % bs.size(), bs.size() > 5 and bad == 0, "%d with focus" % bad)
	var b := InspectorUi.button("x", func() -> void: pass)
	var t := InspectorUi.toggle("t", false, func(_v: bool) -> void: pass)
	_check("focus: InspectorUi buttons and toggles", b.focus_mode == Control.FOCUS_NONE and t.focus_mode == Control.FOCUS_NONE)
	b.free()
	t.free()


# --- observer Main ---------------------------------------------------------------------------

func _boot_main(observer: bool, st: GameState) -> Main:
	Main.observer = observer
	Main.boot_state = st
	var m := (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(m)
	current_scene = m
	var waited := 0
	await process_frame
	while waited < 40 and not m.save.boot_applied:
		await physics_frame
		waited += 1
	await _frames(4)
	return m


func _test_observer_main() -> void:
	_clean_saves()
	var before := _saves_sig()
	var m := await _boot_main(true, GameState.new_game(1))
	_check("observer: Main.observer is set", Main.observer)
	_check("observer: no title screen", not StartScreen.title_open)
	_check("observer: InspectorShell exists", m.get_node_or_null("InspectorShell") != null)
	_check("observer: ctx is the world host", (m.get_node("InspectorShell") as InspectorShell).ctx.host == InspectorPages.HOST_WORLD)
	var dist := m.player.global_position.distance_to(m.station.global_position)
	_check("observer: player more than 10 km from the home station, alive", dist > 10000.0 and m.player.alive, str(dist))
	_check("observer: player frozen and invisible", m.player.freeze and not m.player.visible)
	_check("observer: write() is unavailable", m.save.write("auto") == ERR_UNAVAILABLE, SaveGame.last_error)
	_check("observer: blocked_reason is inspector", m.save.blocked_reason() == "inspector")
	m.save.autosave()
	m.save.quick_save()
	_check("observer: save files unchanged", _saves_sig() == before, _saves_sig())
	var t0 := m.state.world_time
	m.director.debug_advance(600.0)
	_check("observer: debug_advance(600) moves world_time by 600", absf(m.state.world_time - t0 - 600.0) < 0.001, str(m.state.world_time - t0))
	# World-host bodies: the home station is among them
	var ctx := (m.get_node("InspectorShell") as InspectorShell).ctx
	_check("observer: ctx.bodies has the home station", ctx.bodies().has(m.station))
	await _free_scene(m)
	Main.observer = false
	Main.boot_state = null
	InspectorTime.reset()

	# clone
	var a := GameState.new_game(7)
	a.world_time = 1234.5
	var b := SaveGame.clone_state(a)
	_check("clone: a different object", b != a)
	_check("clone: equal fingerprint", b.sim.fingerprint() == a.sim.fingerprint(), "%d vs %d" % [b.sim.fingerprint(), a.sim.fingerprint()])
	_check("clone: equal world_time and current_system", is_equal_approx(b.world_time, a.world_time) and b.current_system == a.current_system)


# --- watch overlay ---------------------------------------------------------------------------

## Closing the watch overlay goes back to flying: the shell must not free the mouse on its way out. (Headless has no mouse
## mode, so this checks what the shell will do, not the cursor.)
func _test_watch_close() -> void:
	_clean_saves()
	StartScreen.shown = true
	var m := await _boot_main(false, GameState.new_game(11))
	InspectorBoot.watch(m)
	await _frames(3)
	var sh := InspectorBoot.shell
	_check("watch: the open overlay would free the mouse", sh != null and (sh.get("frees_mouse_on_exit") == true) as bool)
	InspectorBoot.end_watch(m)
	_check("watch: closing it leaves the mouse to the game", sh != null and (sh.get("frees_mouse_on_exit") == false) as bool)
	await _frames(3)
	await _free_scene(m)
	Main.observer = false
	Main.boot_state = null
	InspectorTime.reset()


# --- entry from game -------------------------------------------------------------------------

func _test_entry_from_game() -> void:
	_clean_saves()
	StartScreen.shown = true
	var m := await _boot_main(false, GameState.new_game(11))
	m.state.world_time = 4321.0
	var wt := m.state.world_time
	var pz := StartScreen.make_pause()
	m.add_child(pz)
	await process_frame
	_check("start screen: pause overlay has an Inspector button", _find_button(pz, "Inspector") != null)
	pz.queue_free()
	paused = false
	await process_frame
	Wingmen.of(m).auto_handover_seat = "agent:pilot"   # what `tools/mp_host.gd --handover` sets
	InspectorBoot.open_from_game(m)
	_check("entry: autosave written", FileAccess.file_exists(SaveGame.path_of("auto")))
	_check("entry: entry_note is empty", InspectorBoot.entry_note == "", InspectorBoot.entry_note)
	_check("entry: return_state is set", InspectorBoot.return_state != null and is_equal_approx(InspectorBoot.return_state.world_time, wt))
	var waited := 0
	while (current_scene == null or current_scene == m or not (current_scene as Main).save.boot_applied) and waited < 60:
		await physics_frame
		waited += 1
	var o := current_scene as Main
	_check("entry: a new scene is up and is an observer", o != null and o != m and Main.observer and o.get_node_or_null("InspectorShell") != null)
	if o != null:
		await _frames(3)
		var sh := o.get_node("InspectorShell") as InspectorShell
		sh.show_exit_dialog()
		_check("entry: exit dialog offers Back to game", _find_button(sh, "Back to game") != null)
		_check("entry: and Start screen", _find_button(sh, "Start screen") != null)
		sh.hide_exit_dialog()
		await _frames(2)
		# A lasting world has no way to the title screen: what is started there would be saved into the world's folder.
		var back := InspectorBoot.return_state
		InspectorBoot.return_state = SharedWorld.new_state(1)
		sh.show_exit_dialog()
		_check("entry from a world: no Start screen", _find_button(sh, "Start screen") == null and _find_button(sh, "Back to game") != null)
		sh.hide_exit_dialog()
		InspectorBoot.return_state = back
		InspectorBoot.exit_to_game(self)
		waited = 0
		while (current_scene == null or current_scene == o or not (current_scene as Main).save.boot_applied) and waited < 60:
			await physics_frame
			waited += 1
		var g := current_scene as Main
		await _frames(3)
		_check("entry: exit_to_game boots a non-observer Main", g != null and g != o and not Main.observer)
		_check("entry: the host's handover seat survives the round trip", g != null and Wingmen.of(g).auto_handover_seat == "agent:pilot",
			str(Wingmen.of(g).auto_handover_seat) if g != null else "no scene")
		_check("entry: world_time equal", g != null and absf(g.state.world_time - wt) < 1.0, str(g.state.world_time if g != null else -1.0))
		await _free_scene(g)
		# Back to the title screen: a host seat remembered for this game does not go into the next one.
		InspectorBoot._handover_seat = "agent:pilot"
		InspectorBoot.exit_to_start(self)
		_check("entry: exit_to_start forgets the handover seat", InspectorBoot._handover_seat == "", InspectorBoot._handover_seat)
		await _frames(4)
		await _free_scene(current_scene)
	Main.observer = false
	Main.boot_state = null
	StartScreen.shown = true
	InspectorTime.reset()
