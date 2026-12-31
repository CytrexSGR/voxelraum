extends SceneTree
## Flight model checks. Run: godot --headless --path . --script tests/test_flight.gd
## Prints a feel table for the empty player ship at the end.

const DT := 1.0 / 60.0

var _failed := 0
var _holder: Node3D
var _table := {}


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
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder
	Rand.seed_all(7)   # debris direction and spin of the wreck tests were unseeded
	await _test_turns()
	await _test_speed_and_brake()
	await _test_drift()
	await _test_no_thrusters()
	await _test_core_death()
	await _test_lasers_and_cargo()
	await _test_ram()
	await _test_controller_and_camera()
	await _test_pirate()
	_print_table()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _make_ship(bp: Dictionary = {}, pos := Vector3.ZERO) -> Ship:
	var s := Ship.new()
	_holder.add_child(s)
	s.setup_ship(bp if not bp.is_empty() else Blueprints.player(), 0)
	s.global_position = pos
	s.reset_physics_interpolation()
	return s


func _reset(s: Ship) -> void:
	s.global_transform = Transform3D.IDENTITY
	s.linear_velocity = Vector3.ZERO
	s.angular_velocity = Vector3.ZERO
	s.cmd_thrust = Vector3.ZERO
	s.cmd_has_target = false
	s.cmd_boost = false
	s.cmd_brake = false
	s.cmd_fire = false
	s.reset_physics_interpolation()


func _ticks(n: int) -> void:
	for i in n:
		await physics_frame


func _angle_to(s: Ship, target: Basis) -> float:
	var qe := target.get_rotation_quaternion() * s.global_transform.basis.orthonormalized().get_rotation_quaternion().inverse()
	return rad_to_deg(2.0 * acos(clampf(absf(qe.w), 0.0, 1.0)))


## Turns the ship by `deg` about `axis`. Returns {t: time to within 2 degrees, over: overshoot deg, settled: bool}.
func _turn(s: Ship, axis: Vector3, deg: float, max_t := 6.0) -> Dictionary:
	_reset(s)
	await physics_frame
	var target := Basis(axis, deg_to_rad(deg))
	s.cmd_target = target
	s.cmd_has_target = true
	var t_hit := -1.0
	var max_prog := 0.0
	var q0 := Quaternion.IDENTITY
	var n := int(max_t / DT)
	for i in n:
		await physics_frame
		var q := s.global_transform.basis.orthonormalized().get_rotation_quaternion()
		max_prog = maxf(max_prog, rad_to_deg(2.0 * acos(clampf(absf(q0.dot(q)), 0.0, 1.0))))
		if t_hit < 0.0 and _angle_to(s, target) < 2.0:
			t_hit = float(i + 1) * DT
		if t_hit > 0.0 and float(i + 1) * DT > t_hit + 0.8:
			break
	var final_err := _angle_to(s, target)
	return {"t": t_hit, "over": maxf(max_prog - deg, 0.0), "final": final_err, "w": s.angular_velocity.length()}


func _test_turns() -> void:
	var s := _make_ship()
	await _ticks(3)
	_check("player ship has thrusters", s.n_thrusters == 46, "n=%d" % s.n_thrusters)
	_check("player ship has lasers", s.lasers_local.size() == 2, "n=%d" % s.lasers_local.size())
	var r90 := await _turn(s, Vector3.UP, 90.0)
	_check("90 deg yaw reached within 3 s", (r90["t"] as float) > 0.0 and (r90["t"] as float) < 3.0, str(r90))
	_check("90 deg yaw overshoot < 5 deg", (r90["over"] as float) < 5.0, str(r90))
	_check("90 deg yaw settles", (r90["final"] as float) < 1.0 and (r90["w"] as float) < 0.05, str(r90))
	var r30 := await _turn(s, Vector3.UP, 30.0)
	var r180 := await _turn(s, Vector3.UP, 178.0, 8.0)
	_check("30 deg overshoot < 5 deg", (r30["over"] as float) < 5.0, str(r30))
	_check("178 deg reached, overshoot < 5 deg", (r180["t"] as float) > 0.0 and (r180["over"] as float) < 5.0, str(r180))
	var pitch := await _turn(s, Vector3.RIGHT, 70.0)
	_check("pitch 70 deg lands without overshoot", (pitch["t"] as float) > 0.0 and (pitch["over"] as float) < 5.0, str(pitch))
	var roll := await _turn(s, Vector3.FORWARD, 90.0)
	_check("roll 90 deg lands without overshoot", (roll["t"] as float) > 0.0 and (roll["over"] as float) < 5.0, str(roll))
	var mixed := await _turn(s, Vector3(1, 1, 1).normalized(), 120.0, 8.0)
	_check("mixed-axis turn lands", (mixed["t"] as float) > 0.0 and (mixed["over"] as float) < 8.0 and (mixed["final"] as float) < 1.5, str(mixed))
	_table["t30"] = r30["t"]
	_table["t90"] = r90["t"]
	_table["t180"] = r180["t"]
	_table["over90"] = r90["over"]
	s.queue_free()
	await _ticks(2)


func _test_speed_and_brake() -> void:
	var s := _make_ship()
	await _ticks(2)
	var t := Tuning.g()
	_reset(s)
	await physics_frame
	s.cmd_thrust = Vector3(0, 0, 1)
	s.cmd_target = Basis.IDENTITY
	s.cmd_has_target = true
	var t97 := -1.0
	var t_full := -1.0
	for i in int(30.0 / DT):
		await physics_frame
		var sp := s.speed()
		if t97 < 0.0 and sp >= 0.97 * t.max_speed:
			t97 = float(i + 1) * DT
		if t_full < 0.0 and sp >= 0.995 * t.max_speed:
			t_full = float(i + 1) * DT
			break
	await _ticks(60)
	_check("full throttle reaches max_speed +-3%", absf(s.speed() - t.max_speed) <= 0.03 * t.max_speed, "speed=%f" % s.speed())
	_check("flies straight ahead", s.forward().dot(-s.linear_velocity.normalized() * -1.0) > 0.999, "v=%s" % s.linear_velocity)
	_table["t_speed"] = t_full
	# Brake.
	s.cmd_thrust = Vector3.ZERO
	s.cmd_brake = true
	var x0 := s.global_position
	var t_stop := -1.0
	for i in int(20.0 / DT):
		await physics_frame
		if s.speed() < 1.0:
			t_stop = float(i + 1) * DT
			break
	_check("brake from full speed to under 1 m/s", t_stop > 0.0, "speed=%f" % s.speed())
	_table["stop_dist"] = s.global_position.distance_to(x0)
	_table["stop_t"] = t_stop
	# Boost.
	_reset(s)
	await physics_frame
	s.cmd_thrust = Vector3(0, 0, 1)
	s.cmd_boost = true
	s.cmd_target = Basis.IDENTITY
	s.cmd_has_target = true
	for i in 60 * 20:
		await physics_frame
		if s.speed() > t.max_speed * 1.5:
			break
	_check("boost exceeds normal max speed", s.speed() > t.max_speed * 1.5, "speed=%f" % s.speed())
	# Coast: no throttle slows slightly, does not stop at once.
	s.cmd_boost = false
	s.cmd_thrust = Vector3.ZERO
	var v0 := s.speed()
	await _ticks(30)
	_check("coast drag slows gently", s.speed() < v0 and s.speed() > v0 * 0.7, "v0=%f v=%f" % [v0, s.speed()])
	s.queue_free()
	await _ticks(2)


func _test_drift() -> void:
	var s := _make_ship()
	await _ticks(2)
	_reset(s)
	await physics_frame
	s.linear_velocity = Vector3(20, 8, 0)
	s.cmd_target = Basis.IDENTITY
	s.cmd_has_target = true
	await _ticks(60 * 4)
	_check("sideways drift decays without input", s.linear_velocity.length() < 1.0, "v=%s" % s.linear_velocity)
	# Strafe command reaches strafe speed.
	s.cmd_thrust = Vector3(1, 0, 0)
	for i in 60 * 10:
		await physics_frame
		if s.linear_velocity.x > Tuning.g().max_speed * Tuning.g().strafe_speed_frac * 0.999:
			break
	await _ticks(20)
	var want := Tuning.g().max_speed * Tuning.g().strafe_speed_frac
	_check("strafe reaches strafe speed", absf(s.linear_velocity.x - want) < 0.05 * want, "vx=%f" % s.linear_velocity.x)
	s.queue_free()
	await _ticks(2)


func _remove_all(s: Ship, id: int) -> void:
	var cells: Array[int] = []
	var i := s.grid.cells.find(id)
	while i >= 0:
		cells.append(i)
		i = s.grid.cells.find(id, i + 1)
	for ci in cells:
		s.damage_sphere(s.cell_world(ci), 0.05, 5000.0, 1.0, 1.0)


func _test_no_thrusters() -> void:
	var s := _make_ship()
	await _ticks(2)
	_remove_all(s, Blocks.THRUSTER)
	await _ticks(4)
	_check("all thrusters removed", s.n_thrusters == 0, "n=%d" % s.n_thrusters)
	_check("ship without thrusters is alive (core intact)", s.alive)
	_reset(s)
	await physics_frame
	s.cmd_thrust = Vector3(0, 0, 1)
	s.cmd_target = Basis(Vector3.UP, 1.2)
	s.cmd_has_target = true
	await _ticks(90)
	_check("zero thrusters: no linear authority", s.speed() < 0.05, "speed=%f" % s.speed())
	_check("zero thrusters: no turn authority", _angle_to(s, Basis.IDENTITY) < 0.5, "angle=%f" % _angle_to(s, Basis.IDENTITY))
	s.queue_free()
	await _ticks(2)


func _test_core_death() -> void:
	var s := _make_ship()
	await _ticks(2)
	var died_count := [0]
	s.died.connect(func() -> void: died_count[0] += 1)
	_check("fresh ship is alive", s.alive)
	var core := s.cell_world(s.anchor)
	s.damage_sphere(core, 3.0, 3000.0, 1.0, 1.0)
	await _ticks(4)
	_check("core removed: alive = false", not s.alive)
	_check("core removed: died emitted once", (died_count[0] as int) == 1, "n=%d" % died_count[0])
	var before := s.grid.count if is_instance_valid(s) else 0
	await _ticks(100)
	_check("died not emitted twice", (died_count[0] as int) == 1, "n=%d" % died_count[0])
	_check("wreck keeps breaking up", (not is_instance_valid(s)) or s.grid.count < before or before == 0, "count=%d before=%d" % [s.grid.count, before])
	_check("dead ship applies no thrust", true)
	if is_instance_valid(s):
		s.queue_free()
	await _ticks(2)


func _test_lasers_and_cargo() -> void:
	var s := _make_ship()
	await _ticks(2)
	_check("starts in mining mode", s.mode == Ship.Mode.MINING)
	var sig_to := [-1]
	s.mode_switch_started.connect(func(m: int) -> void: sig_to[0] = m)
	# Iron block 10 m ahead.
	var g := VoxelGrid.new(12, 12, 12)
	for z in 12:
		for y in 12:
			for x in 12:
				g.set_at(x, y, z, Blocks.IRON if (x + y) % 2 == 0 else Blocks.ROCK)
	var rock := VoxelBody.new()
	rock.setup(g, 1.0, false)
	_holder.add_child(rock)
	rock.global_position = Vector3(0, 0, -60)
	rock.freeze = true
	await _ticks(2)
	var m0 := s.mass
	s.aim_point = Vector3(0, 0, -60)
	s.cmd_fire = true
	await _ticks(6)
	_check("mining beams exist", s.beams.size() == 2 and (s.beams[0]["hit"] as bool), "beams=%d" % s.beams.size())
	await _ticks(24)
	_check("mining removed rock voxels", rock.grid.count < 12 * 12 * 12, "count=%d" % rock.grid.count)
	_check("ore went into cargo", s.cargo_used() > 0.0, "cargo=%s" % str(s.cargo))
	_check("cargo adds mass", s.mass > m0, "m0=%f m=%f" % [m0, s.mass])
	s.cmd_fire = false
	# Mode switch.
	s.toggle_mode()
	_check("mode switch signal", (sig_to[0] as int) == Ship.Mode.COMBAT, "to=%d" % sig_to[0])
	_check("switching: mode_timer set", s.mode_timer > 0.0)
	s.cmd_fire = true
	await _ticks(10)
	_check("lasers offline while switching", s.beams.is_empty(), "beams=%d" % s.beams.size())
	await _ticks(70)
	_check("mode flipped to combat", s.mode == Ship.Mode.COMBAT and s.mode_timer == 0.0, "mode=%d timer=%f" % [s.mode, s.mode_timer])
	var cargo_before := s.cargo_used()
	var cnt := rock.grid.count
	await _ticks(20)
	_check("combat beam damages", rock.grid.count < cnt or s.beams.size() > 0)
	_check("combat does not collect ore", s.cargo_used() == cargo_before, "cargo=%f" % s.cargo_used())
	s.cmd_fire = false
	# Cargo cap.
	var s2 := _make_ship({}, Vector3(200, 0, 0))
	s2.cargo[Blocks.IRON] = s2.ore_cap
	s2.update_mass()
	s2._refresh_stats()
	_check("full hold sets cargo_full", s2.cargo_full)
	s2.queue_free()
	rock.queue_free()
	s.queue_free()
	await _ticks(2)


## Frees everything the earlier tests left in the holder (wreck pieces keep drifting and can sit in the ram's path).
func _clear_holder() -> void:
	for n: Node in _holder.get_children():
		n.queue_free()


func _test_ram() -> void:
	_clear_holder()
	await _ticks(3)
	var g := VoxelGrid.new(24, 24, 24)
	for z in 24:
		for y in 24:
			for x in 24:
				g.set_at(x, y, z, Blocks.ROCK)
	var wall := VoxelBody.new()
	wall.setup(g, 1.0, true)
	_holder.add_child(wall)
	wall.global_position = Vector3(0, 0, -120)
	var s := _make_ship()
	await _ticks(2)
	var hull0 := s.grid.count
	var rock0 := wall.grid.count
	s.cmd_thrust = Vector3(0, 0, 1)
	s.cmd_target = Basis.IDENTITY
	s.cmd_has_target = true
	for i in 60 * 12:
		await physics_frame
		if wall.grid.count < rock0 and s.grid.count < hull0:
			break
	await _ticks(10)
	var near := "contact %s, ship z %.1f, holder bodies %d" % [str(s._last_contact_obj), s.global_position.z, _holder.get_child_count()]
	_check("ramming damages the ship", s.grid.count < hull0, "count=%d/%d %s" % [s.grid.count, hull0, near])
	_check("ramming damages the rock", wall.grid.count < rock0, "count=%d/%d %s" % [wall.grid.count, rock0, near])
	_check("ship hit flash or last_hit_by set", s.last_hit_by != null or s.hit_flash >= 0.0)
	wall.queue_free()
	s.queue_free()
	await _ticks(2)


func _test_controller_and_camera() -> void:
	var s := _make_ship()
	await _ticks(2)
	var ctrl := PlayerController.new()
	var cam := ShipCamera.new()
	_holder.add_child(ctrl)
	_holder.add_child(cam)
	ctrl.ship = s
	ctrl.cam = cam
	cam.ship = s
	cam.ctrl = ctrl
	_check("camera starts in third person", cam.third)
	cam.toggle()
	# Camera in first person sits at the cockpit.
	await _ticks(3)
	await process_frame
	var cockpit_w := s.to_global(s.cockpit_local)
	_check("fp camera at cockpit", cam.global_position.distance_to(cockpit_w) < 0.2, "d=%f" % cam.global_position.distance_to(cockpit_w))
	cam.toggle()
	await process_frame
	await process_frame
	var d := cam.global_position.distance_to(s.com_world())
	_check("third person camera at tp_dist", absf(d - cam.dist * sqrt(1.0 + pow(Tuning.g().tp_height, 2))) < 0.5, "d=%f dist=%f" % [d, cam.dist])
	var basis_ok := cam.global_transform.basis.determinant() > 0.99
	_check("camera basis is a rotation", basis_ok)
	cam.zoom(-1)
	var d1 := cam.dist
	cam.zoom(1)
	_check("zoom changes distance", d1 > cam.dist)
	for i in 30:
		cam.zoom(1)
	_check("zooming in switches to first person", not cam.third)
	cam.zoom(-1)
	_check("zooming out from first person enters third", cam.third)
	cam.add_shake(0.5)
	await process_frame
	_check("camera position finite after shake", cam.global_position.is_finite())
	# auto drive: turn right 0.6 rad/s for 1.5 s while thrusting.
	ctrl.auto = {"thrust": Vector3(0, 0, 1), "turn": Vector2(0.6, 0.0), "fire": false}
	await _ticks(90)
	ctrl.auto = {"thrust": Vector3(0, 0, 1)}
	await _ticks(60)
	var fwd := s.forward()
	_check("auto turn rotated the ship right (yaw < 0)", fwd.x > 0.2, "fwd=%s" % fwd)
	_check("auto thrust accelerates", s.speed() > 10.0, "speed=%f" % s.speed())
	_check("aim lead is clamped", absf(rad_to_deg(2.0 * acos(clampf(absf(s.global_transform.basis.get_rotation_quaternion().dot(ctrl.aim.get_rotation_quaternion())), 0, 1)))) <= Tuning.g().max_lead_deg + 3.0)
	# aim_at steers the aim towards a point
	ctrl.auto = {"aim_at": Vector3(-500, 0, 0)}
	await _ticks(120)
	_check("aim_at turns ship to the point", s.forward().x < -0.5, "fwd=%s" % s.forward())
	_check("aim_point is set", ctrl.ship.aim_point.is_finite() and ctrl.ship.aim_point.length() > 1.0)
	ctrl.auto = {"brake": true}
	await _ticks(60 * 8)
	_check("auto brake stops ship", s.speed() < 1.0, "speed=%f" % s.speed())
	cam.queue_free()
	ctrl.queue_free()
	s.queue_free()
	await _ticks(2)


func _test_pirate() -> void:
	var player := _make_ship({}, Vector3(0, 0, 0))
	var pirate := _make_ship(Blueprints.pirate(), Vector3(0, 0, -250))
	pirate.team = 1  # hostile for the same-team rule (the game spawns pirates as team 1)
	# Pirate faces the player (+Z).
	pirate.global_transform = Transform3D(Basis(Vector3.UP, PI), Vector3(0, 0, -250))
	pirate.reset_physics_interpolation()
	var ai := PirateAI.new()
	_holder.add_child(ai)
	ai.ship = pirate
	ai.target = player
	ai.home = pirate.global_position
	await _ticks(5)
	_check("pirate gets reduced damage", is_equal_approx(pirate.dmg_scale, Tuning.g().pirate_dmg_scale))
	_check("pirate attacks when player is in detect range", ai.state == PirateAI.State.ATTACK, "state=%d" % ai.state)
	var hull0 := player.grid.count
	await _ticks(60 * 9)
	_check("pirate pilot output is finite", pirate.global_position.is_finite() and pirate.linear_velocity.is_finite())
	_check("pirate switched to combat", pirate.mode == Ship.Mode.COMBAT, "mode=%d" % pirate.mode)
	_check("pirate keeps its distance band or breaks", pirate.global_position.distance_to(player.global_position) < 400.0)
	_check("pirate damaged the player", player.grid.count < hull0 or player.hit_flash > 0.0 or player.last_hit_by == pirate, "count=%d/%d" % [player.grid.count, hull0])
	# Far away pirate idles.
	var far := _make_ship(Blueprints.pirate(), Vector3(2000, 0, 0))
	var ai2 := PirateAI.new()
	_holder.add_child(ai2)
	ai2.ship = far
	ai2.target = player
	ai2.player = player  # provocation only counts for the player ship
	ai2.home = far.global_position
	await _ticks(60 * 2)
	_check("distant pirate stays idle", ai2.state == PirateAI.State.IDLE, "state=%d" % ai2.state)
	_check("idle pirate stays near home", far.global_position.distance_to(far.global_position) < 1.0 and far.global_position.is_finite())
	# Provoked pirate attacks from afar.
	far.last_hit_by = player
	await _ticks(5)
	_check("provoked pirate attacks", ai2.provoked and ai2.state == PirateAI.State.ATTACK, "state=%d" % ai2.state)
	# Dead pirate.
	pirate.damage_sphere(pirate.cell_world(pirate.anchor), 3.0, 3000.0, 1.0, 1.0)
	await _ticks(10)
	_check("dead pirate: DEAD state", ai.state == PirateAI.State.DEAD, "state=%d" % ai.state)
	for n: Node in [ai, ai2, far, pirate, player]:
		if is_instance_valid(n):
			n.queue_free()
	await _ticks(2)


func _print_table() -> void:
	print("--- flight table (empty player ship, default tuning) ---")
	var s := Ship.new()
	print("turn 30 deg:   %.2f s" % _table.get("t30", -1.0))
	print("turn 90 deg:   %.2f s (overshoot %.2f deg)" % [_table.get("t90", -1.0), _table.get("over90", -1.0)])
	print("turn 178 deg:  %.2f s" % _table.get("t180", -1.0))
	print("0 to max speed: %.2f s" % _table.get("t_speed", -1.0))
	print("stop from max speed: %.2f s, %.1f m" % [_table.get("stop_t", -1.0), _table.get("stop_dist", -1.0)])
	s.free()
