extends SceneTree
## Builder 1, P5: the base shuttle flies home by itself (go_dock through the local seat), a flight key takes the
## controls back at once, the eject says what happens to the cargo, the wreck has a countdown, the prediction line.
## Real Main scene, headless. Run (scratch save folder, never the real one):
## XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_shuttle_home.gd
## Optional: -- --only=pure | home | takeover | refusals | marker
## Times are game time: physics ticks / 60.

const DIR := "/tmp/voxelraum_test_shuttle_home/"
const HZ := 60
## Plan P5: eject 1.4 km out, dock within 90 game seconds.
const FAR_M := 1400.0
const BUDGET_S := 90.0

var _failed := 0
var _main: Main
var _notes: Array[String] = []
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
	if only == "" or only == "pure":
		_test_pure()
		_test_layout()
	if only == "" or only == "home":
		await _test_fly_home()
	if only == "" or only == "takeover":
		await _test_takeover()
	if only == "" or only == "refusals":
		await _test_refusals()
	if only == "" or only == "marker":
		await _test_marker()
	await _end()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers ---------------------------------------------------------------------------------

func _boot() -> Main:
	await _end()
	Main.boot_state = GameState.new_game(1)
	_main = (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(_main)
	current_scene = _main
	await physics_frame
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
	if InputMap.has_action("thrust_forward"):
		Input.action_release("thrust_forward")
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


## The player is ejected `dist` metres from the home station with `cargo` aboard; returns when the shuttle flies.
func _eject_far(m: Main, dist: float, cargo: Dictionary) -> void:
	var p := m.player
	m.state.credits = 100000
	p.cargo = cargo.duplicate()
	p.global_position = m.station.com_world() + Vector3(0, 0, dist)
	p.linear_velocity = Vector3.ZERO
	p.angular_velocity = Vector3.ZERO
	p.reset_physics_interpolation()
	await _frames(3)
	m.escape.request_eject("manual")
	for i in 30:
		if m.escape.active():
			break
		await physics_frame
	await _frames(130)   # past the launch burst and the no-collide window


# --- tests -----------------------------------------------------------------------------------

func _test_pure() -> void:
	var pts := ShuttleAids.predict_points(Vector3(10, 0, 0), Vector3(0, 0, -20))
	_check("pure: prediction has 7 points", pts.size() == 7, str(pts.size()))
	_check("pure: starts at the ship", pts[0].is_equal_approx(Vector3(10, 0, 0)))
	_check("pure: ends 3 s ahead", pts[6].is_equal_approx(Vector3(10, 0, -60)), str(pts[6]))
	_check("pure: even steps", pts[3].is_equal_approx(Vector3(10, 0, -30)), str(pts[3]))
	_check("pure: at rest it is one spot", ShuttleAids.predict_points(Vector3.ONE, Vector3.ZERO)[6].is_equal_approx(Vector3.ONE))
	_check("pure: clock 581 s", ShuttleAids.format_clock(581.0) == "9:41", ShuttleAids.format_clock(581.0))
	_check("pure: clock rounds up", ShuttleAids.format_clock(580.2) == "9:41", ShuttleAids.format_clock(580.2))
	_check("pure: clock below zero", ShuttleAids.format_clock(-3.0) == "0:00")
	_check("pure: wreck label", ShuttleAids.wreck_label(125.0, false) == "Wreck  2:05")
	_check("pure: wreck label crumbling", ShuttleAids.wreck_label(0.0, true).contains("dissolving"))
	_check("pure: cargo note names the wreck and the time", ShuttleAids.cargo_note(600.0).contains("wreck") and ShuttleAids.cargo_note(600.0).contains("10:00"))
	_check("pure: cargo line with cargo", ShuttleAids.cargo_line(6.5, 300.0, false).contains("5:00"))
	_check("pure: cargo line without cargo is empty", ShuttleAids.cargo_line(0.0, 300.0, false) == "")
	_check("pure: cargo line after the wreck is gone", ShuttleAids.cargo_line(6.5, -1.0, false).contains("lost"))


func _test_layout() -> void:
	# The home line sits in the left column: no other HUD row of the shuttle within 22 px, nothing at the top
	# where the route (MARGIN + 38), raid (+ 60) and battle (+ 84) lines are.
	for h: float in [720.0, 1080.0, 1440.0]:
		var y := Hud.home_note_y(h)
		for up: float in Hud.left_column_rows_up():
			_check("layout: home line clear of the row %d up at %d px" % [int(up), int(h)], absf(y - (h - up)) >= 22.0, "%.1f" % absf(y - (h - up)))
		_check("layout: home line is not at the top at %d px" % int(h), y > Hud.MARGIN + 200.0, "%.1f" % y)


func _test_fly_home() -> void:
	var m := await _boot()
	var ejected := {Blocks.IRON: 6.5}
	await _eject_far(m, FAR_M, ejected)
	var sh := m.player
	_check("home: the shuttle flies", m.escape.active() and sh.is_escape)
	var dist0 := sh.global_position.distance_to(m.station.com_world())
	_check("home: ejected about 1.4 km out", dist0 > FAR_M - 100.0, "%.0f m" % dist0)
	_check("home: the note names the cargo", _has_note("Cargo stays in the wreck"), str(_notes))
	var r := m.escape.fly_home()
	_check("home: fly_home accepted", r.ok, r.reason)
	_check("home: homing, driven by the local seat", m.escape.homing() and m.ctrl.driver == "local")
	_check("home: an intent runs", Autopilots.of(m).current("local") != null and Autopilots.of(m).current("local").name == "go_dock")
	var ticks := 0
	var limit := int(BUDGET_S * HZ)
	while ticks < limit and m.escape.active():
		await physics_frame
		ticks += 1
	var secs := float(ticks) / float(HZ)
	print("MEASURE home: ", "%.0f" % dist0, " m, docked and rebuilt after ", "%.1f" % secs, " s game time")
	_check("home: rebuilt within 90 game seconds", not m.escape.active() and secs < BUDGET_S, "%.1f s" % secs)
	var np := m.player
	_check("home: the player's ship again", np != sh and not np.is_escape and np.ejects)
	_check("home: control is the human's again", m.ctrl.driver == "" and not m.escape.homing())
	_check("home: no intent left", Autopilots.of(m).current("local") == null)
	_check("home: docked at home, seat and Main agree", m.docked_at == "home" and m.seats.local_seat().docked_at == "home", "%s / %s" % [m.docked_at, m.seats.local_seat().docked_at])
	var want := minf(ejected[Blocks.IRON] as float, np.cargo_cap)
	var got := _rebuilt_cargo.get(Blocks.IRON, 0.0) as float
	_check("home: recovered cargo equals ejected cargo", want > 0.0 and is_equal_approx(got, want), "%s vs %s" % [str(got), str(want)])
	_check("home: notice says recovered", _has_note("cargo recovered"), str(_notes))


func _test_takeover() -> void:
	var m := await _boot()
	await _eject_far(m, FAR_M, {})
	var r := m.escape.fly_home()
	_check("takeover: homing", r.ok and m.escape.homing())
	await _frames(90)
	var sh := m.player
	var v0 := sh.linear_velocity.length()
	_check("takeover: the autopilot is flying", v0 > 3.0, "%.1f m/s" % v0)
	Input.action_press("thrust_forward")
	await physics_frame
	await physics_frame
	_check("takeover: a flight key ends it within 2 ticks", not m.escape.homing() and m.ctrl.driver == "", "driver '%s'" % m.ctrl.driver)
	_check("takeover: the intent is cancelled", Autopilots.of(m).current("local") == null)
	_check("takeover: still the shuttle, no dock", m.escape.active() and m.player == sh)
	_check("takeover: notice", _has_note("control") or _has_note("Control"), str(_notes))
	Input.action_release("thrust_forward")
	await _frames(30)
	_check("takeover: the human steers again", m.ctrl.driver == "" and not m.escape.homing())


func _test_refusals() -> void:
	var m := await _boot()
	var r := m.escape.fly_home()
	_check("refusals: not in the main ship", not r.ok and not m.escape.homing(), r.reason)
	_check("refusals: no driver left behind", m.ctrl.driver == "")
	await _eject_far(m, 300.0, {})
	r = m.escape.fly_home()
	_check("refusals: ok in the shuttle", r.ok)
	var again := m.escape.fly_home()
	_check("refusals: a second press restarts or is refused, never two drivers", m.ctrl.driver == "local" or m.ctrl.driver == "", again.reason)
	# A hostile-only system: nothing to fly to.
	m.escape.stop_home("test")
	_check("refusals: stop_home frees the controls", m.ctrl.driver == "" and not m.escape.homing())
	# The seat check of the autopilot: an agent's seat still gets no shuttle.
	var agent := m.seats.add_seat("agent-x", PlayerSession.Kind.AGENT, "Agent X")
	if agent != null:
		agent.ship = m.player
		var ar := Autopilots.of(m).start(agent, "hold", {})
		_check("refusals: a foreign seat cannot order the shuttle", not ar.ok, ar.reason)


func _test_marker() -> void:
	var m := await _boot()
	await _eject_far(m, 200.0, {Blocks.IRON: 4.0})
	var w := m.escape.player_wreck()
	_check("marker: the wreck is known", w != null)
	var left := m.escape.wreck_left()
	var life := Tuning.g().wreck_life_s
	_check("marker: countdown near the full life", left > life - 10.0 and left <= life, "%.1f s" % left)
	var l0 := m.escape.wreck_left()
	await _frames(120)
	var l1 := m.escape.wreck_left()
	_check("marker: counts down 2 s per 120 ticks", absf((l0 - l1) - 2.0) < 0.1, "%.3f" % (l0 - l1))
	_check("marker: cargo units kept", is_equal_approx(m.escape.wreck_cargo(), 4.0), str(m.escape.wreck_cargo()))
	_check("marker: cargo line", m.escape.cargo_line().contains("4 units"), m.escape.cargo_line())
	w.life_left = 0.5
	await _frames(60)
	_check("marker: dissolving label", ShuttleAids.wreck_label(w.life_left, w.crumbling).contains("dissolving"))
	m.escape.player_wreck().queue_free()
	await _frames(3)
	_check("marker: no wreck, no countdown", m.escape.wreck_left() < 0.0)
	_check("marker: cargo lost line", m.escape.cargo_line().contains("lost"), m.escape.cargo_line())
