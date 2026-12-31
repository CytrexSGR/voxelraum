extends SceneTree
## Orientation and HUD fixes (docs/plan-builder-1.md P4): edge-arrow hysteresis, wrong-side gate message and entry
## marker, ring wedge guard, one "Leaving system" text, label fitting, inspector table header, soft target
## panel without a live target. Run:
## godot --audio-driver Dummy --headless --path . --script tests/test_orientation.gd
## Optional: -- --only=edge | labels | hud | gate | wedge

var _failed := 0
var _main: Main
const HALF := Vector2(900.0, 480.0)  ## 1920x1080 screen minus the 60 px edge margin, as half extents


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
	if only == "" or only == "edge":
		_test_edge_sweep()
	if only == "" or only == "labels":
		_test_labels_and_table()
	if only == "" or only == "hud" or only == "gate" or only == "wedge":
		await _boot()
		if only == "" or only == "hud":
			await _test_hud()
		if only == "" or only == "gate":
			await _test_wrong_side()
		if only == "" or only == "wedge":
			await _test_wedge()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _boot() -> void:
	Tuning.g().gate_charge_s = 0.2
	Tuning.g().jump_tunnel_min_s = 0.3
	_main = (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(_main)
	await physics_frame
	await physics_frame


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


# --- edge arrows ---------------------------------------------------------------------

## A target 180 degrees behind the camera, swept from the left (-90) to the right (+90) in 1 degree steps. Its
## vertical offset flips sign every step (a ship that pitches a little). Returns the edge of every step.
func _sweep(held: bool, noise: float) -> Array[int]:
	var hold := EdgeHold.new()
	var edges: Array[int] = []
	for i in 181:
		var a := deg_to_rad(float(i) - 90.0)
		var local := Vector3(sin(a) * 100.0, noise * (1.0 if i % 2 == 0 else -1.0) * 100.0, cos(a) * 100.0)
		var raw := Vector2(local.x, -local.y).normalized()
		var rear := Vector3(0.0, 0.0, 1.0).angle_to(local)
		var d := hold.hold("t", raw, rear, float(i) * 0.016) if held else raw
		edges.append(EdgeHold.edge_of(d, HALF))
	return edges


func _flips(edges: Array[int]) -> int:
	var n := 0
	for i in range(1, edges.size()):
		if edges[i] != edges[i - 1]:
			n += 1
	return n


func _test_edge_sweep() -> void:
	for noise: float in [0.0, 0.01, 0.03, 0.08]:
		var raw_flips := _flips(_sweep(false, noise))
		var held_flips := _flips(_sweep(true, noise))
		print("MEASURE edge sweep 180 deg behind, 1 deg steps, vertical noise ", noise, ": raw flips ", raw_flips, ", held flips ", held_flips)
		_check("sweep flips at most twice (noise %.2f)" % noise, held_flips <= 2, "held %d raw %d" % [held_flips, raw_flips])
	_check("unheld arrow does flip often with noise (the bug)", _flips(_sweep(false, 0.03)) > 4, str(_flips(_sweep(false, 0.03))))
	# A target in front, off screen to the right and slightly above: no hold applies, the raw direction is used.
	var hold := EdgeHold.new()
	var d := hold.hold("f", Vector2(0.98, -0.2).normalized(), PI, 0.0)
	_check("front target keeps its raw direction", d.is_equal_approx(Vector2(0.98, -0.2).normalized()), str(d))
	# A held key is forgotten after a pause: the arrow starts from the raw direction again.
	hold.hold("g", Vector2(-1.0, 0.0), 0.0, 0.0)
	var d2 := hold.hold("g", Vector2(1.0, 0.0), 0.0, 5.0)
	_check("held direction is forgotten after FORGET_S", d2.x > 0.9, str(d2))
	# Two keys do not share state.
	var h2 := EdgeHold.new()
	h2.hold("a", Vector2(-1.0, 0.0), 0.0, 0.0)
	var db := h2.hold("b", Vector2(1.0, 0.0), 0.0, 0.0)
	_check("keys are independent", db.x > 0.9, str(db))


# --- labels, table header, soft target -------------------------------------------------

func _test_labels_and_table() -> void:
	_check("label near the left edge moves in", is_equal_approx(Hud.fit_label_x(60.0, 400.0, 1920.0), 204.0), str(Hud.fit_label_x(60.0, 400.0, 1920.0)))
	_check("label near the right edge moves in", is_equal_approx(Hud.fit_label_x(1900.0, 400.0, 1920.0), 1716.0), str(Hud.fit_label_x(1900.0, 400.0, 1920.0)))
	_check("label in the middle stays", is_equal_approx(Hud.fit_label_x(960.0, 400.0, 1920.0), 960.0))
	_check("label wider than the view is centred", is_equal_approx(Hud.fit_label_x(60.0, 5000.0, 1920.0), 960.0), str(Hud.fit_label_x(60.0, 5000.0, 1920.0)))
	var t := InspectorUi.table(PackedStringArray(["Site", "Stock", "Target"]), [PackedStringArray(["a", "1", "2"])] as Array[PackedStringArray])
	var wrapped := 0
	for i in 3:
		if (t.get_child(i) as Label).autowrap_mode != TextServer.AUTOWRAP_OFF:
			wrapped += 1
	_check("table header labels do not wrap", wrapped == 0, "%d wrap" % wrapped)
	t.free()


func _test_hud() -> void:
	var m := _main
	var hud := m.hud
	# One "Leaving system" text: the HUD's own line, no second centre message.
	var far := Tuning.g().system_soft_bound + 700.0
	m.player.global_position = Vector3(far, 0.0, 0.0)
	m.player.linear_velocity = Vector3.ZERO
	await _frames(10)
	var line := Hud.bound_text(m.player.global_position.length())
	_check("leaving line is the HUD's", line.begins_with("Leaving system"), line)
	_check("no second centre message with the leaving text", not hud._warn_text.begins_with("Leaving system"), hud._warn_text)
	m.player.global_position = Vector3(100.0, 0.0, 0.0)
	await _frames(2)
	# A freed soft target is no target and raises nothing.
	var raider := Ship.new()
	m.system.add_child(raider)
	raider.setup_ship(Blueprints.pirate(), 1)
	m.player.soft_target = raider
	raider.free()
	await _frames(3)
	var pt := hud.panel_target()
	_check("panel target ignores a freed soft target", pt == null or is_instance_valid(pt))
	_check("lock check on a freed soft target is false", not hud._lock_ready())


# --- wrong side, wedge -------------------------------------------------------------------

func _open_gate() -> Gate:
	var gal := _main.state.galaxy
	for l in gal.links_of(gal.home_id):
		if not gal.lane_open(l, _main.state):
			continue
		for g in _main.system.gates():
			if g.link_id == gal.links.find(l):
				return g
	return null


func _test_wrong_side() -> void:
	var m := _main
	var g := _open_gate()
	_check("an open home gate exists", g != null)
	if g == null:
		return
	var axis := g.global_transform.basis.z.normalized()
	var notes: Array[String] = []
	m.events.notify.connect(func(text: String, _l: int, _s: String) -> void: notes.append(text))
	_check("entry side is the front", g.on_entry_side(g.global_position - axis * 50.0) and not g.on_entry_side(g.global_position + axis * 50.0))
	_check("entry point is 150 m in front", g.entry_point().distance_to(g.global_position - axis * 150.0) < 0.01)
	# From the back through the ring to the front. The ship first jumps beside the ring, so the teleport itself
	# does not cross the opening.
	var side := axis.cross(Vector3.UP).normalized()
	if side.length() < 0.5:
		side = axis.cross(Vector3.RIGHT).normalized()
	m.player.global_position = g.global_position + axis * 20.0 + side * g.ring_radius() * 4.0
	m.player.linear_velocity = Vector3.ZERO
	await _frames(3)
	m.player.global_position = g.global_position + axis * 20.0
	await _frames(3)
	m.player.global_position = g.global_position - axis * 10.0
	await _frames(3)
	_check("wrong side: no travel", m.jump.state == JumpController.State.IDLE, str(m.jump.state))
	var said := false
	for n in notes:
		if n.begins_with("This gate only opens from the other side"):
			said = true
	_check("wrong side: message sent", said, str(notes))
	_check("wrong side: HUD shows it", m.hud._warn_text.begins_with("This gate only opens"), m.hud._warn_text)
	_check("wrong side: entry marked", m.jump.wrong_side_gate == g.gate_id and m.jump.wrong_side_until > m.state.world_time)
	_check("wrong side: pass recorded", m.jump.ring_passes >= 1, str(m.jump.ring_passes))
	# Then around to the entry point and through from the front: it travels.
	m.player.global_position = g.entry_point()
	m.player.linear_velocity = Vector3.ZERO
	await _frames(3)
	m.player.global_position = g.global_position + axis * 10.0
	await _frames(3)
	_check("from the front the gate still travels", m.jump.state != JumpController.State.IDLE, str(m.jump.state))
	for i in 2400:
		await physics_frame
		if m.jump.state == JumpController.State.IDLE and i > 3:
			break
	_check("travel finished", m.jump.state == JumpController.State.IDLE)


func _test_wedge() -> void:
	var m := _main
	# Back home (the wrong-side test may have left the system).
	if m.state.current_system != m.state.galaxy.home_id:
		m.queue_free()
		await process_frame
		await process_frame
		await _boot()
		m = _main
	var g := _open_gate()
	for i in 300:
		if g != null and g.is_inside_tree() and g.global_position.length() > 1.0:
			break
		await physics_frame
		g = _open_gate()
	if g == null:
		_check("an open home gate exists", false)
		return
	var axis := g.global_transform.basis.z.normalized()
	var side := axis.cross(Vector3.UP).normalized()
	if side.length() < 0.5:
		side = axis.cross(Vector3.RIGHT).normalized()
	# Control: 24 passes through the opening from the back (no travel) at different offsets and speeds never trip the guard.
	m.jump.wedge_clamps = 0
	m.jump.ring_passes = 0
	var rng := RandomNumberGenerator.new()
	rng.seed = 4242
	for i in 24:
		var off := side * rng.randf_range(-0.55, 0.55) * g.ring_radius()
		# Back to the start without crossing the opening: out sideways, round, then in line.
		m.player.global_position = g.global_position - axis * 20.0 + side * g.ring_radius() * 4.0
		await _frames(1)
		m.player.global_position = g.global_position + axis * 60.0 + side * g.ring_radius() * 4.0
		await _frames(1)
		m.player.global_position = g.global_position + off + axis * 60.0
		await _frames(1)
		var n := 0
		var v := -axis * rng.randf_range(40.0, 120.0)
		while n < 300 and (g.ring_frame(m.player.global_position)["axial"] as float) > -20.0:
			m.player.linear_velocity = v  # the flight damping would stop the ship before the ring
			await physics_frame
			n += 1
	print("MEASURE ring passes ", m.jump.ring_passes, ", wedge clamps ", m.jump.wedge_clamps)
	_check("20+ ring passes recorded with 0 clamps", m.jump.ring_passes >= 20 and m.jump.wedge_clamps == 0, "%d passes, %d clamps" % [m.jump.ring_passes, m.jump.wedge_clamps])
	# The guard: a ship parked inside the ring body is freed within 3 s.
	m = _main
	m.player.global_position = g.global_position + side * (g.ring_radius() + 3.0) + axis * 1.0
	m.player.linear_velocity = Vector3.ZERO
	m.player.angular_velocity = Vector3.ZERO
	_check("test point is inside the ring body", g.in_ring_body(m.player.global_position, JumpController.WEDGE_SLACK_M),
			"player %s gate %s frame %s radius %s" % [m.player.global_position, g.global_position, g.ring_frame(m.player.global_position), g.ring_radius()])
	var t0 := Time.get_ticks_msec()
	var freed_at := -1.0
	var frames := 0
	while frames < 240:
		await physics_frame
		frames += 1
		if not g.in_ring_body(m.player.global_position, JumpController.WEDGE_SLACK_M):
			freed_at = float(frames) / float(Engine.physics_ticks_per_second)
			break
	print("MEASURE wedge freed after ", freed_at, " s (", frames, " physics frames, ", Time.get_ticks_msec() - t0, " ms wall), clamps ", m.jump.wedge_clamps)
	_check("wedged ship is free within 3 s", freed_at >= 0.0 and freed_at <= 3.0, str(freed_at))
	_check("guard moved it exactly once", m.jump.wedge_clamps == 1, str(m.jump.wedge_clamps))
	_check("freed ship is on the entry side and at rest", g.on_entry_side(m.player.global_position) and m.player.linear_velocity.length() < 1.0)
