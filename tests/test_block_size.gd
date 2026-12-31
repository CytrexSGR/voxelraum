extends SceneTree
## Block size per ship, lane A (docs/plan-block-size.md, rules 1 to 6): drive and cargo scale of the player's designs,
## chase camera, docking distance, creative length limit, save and rescue. Flight is measured by flying.
## Run (scratch data folder, never the real one):
## XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_block_size.gd

const DIR := "user://test_block_size/"

var _failed := 0
var _holder: Node3D
var _main: Main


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
	InputSetup.install()
	DirAccess.make_dir_recursive_absolute(DIR)
	SaveGame.dir_override = DIR
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder
	var unlimited := Tuning.g().unlimited_hold
	Tuning.g().unlimited_hold = false   # the hold scale shows only with limited holds
	await _test_scales()
	await _test_flown()
	_test_sheet()
	await _test_camera()
	_test_long_ship()
	await _test_creative()
	await _test_campaign()
	await _end()
	Tuning.g().unlimited_hold = unlimited
	SaveGame.dir_override = ""
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers ---------------------------------------------------------------------------------

## The start ship with blocks of `vs` metres.
func _bp(vs: float) -> Dictionary:
	var bp := Blueprints.player()
	bp["voxel_size"] = vs
	return bp


func _ship(vs: float, team := 0, pos := Vector3.ZERO) -> Ship:
	var s := Ship.new()
	s.setup_ship(_bp(vs), team)
	_holder.add_child(s)
	s.global_position = pos
	s.reset_physics_interpolation()
	return s


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _near(a: float, b: float, rel := 0.001) -> bool:
	return absf(a - b) <= absf(b) * rel + 1e-4


func _boot(gs: GameState) -> Main:
	await _end()
	Main.boot_state = gs
	_main = (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(_main)
	current_scene = _main
	await _frames(4)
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


## Gives the player the start ship with blocks of `vs` metres, at `at`, at rest.
func _swap(m: Main, vs: float, at: Vector3) -> Ship:
	var old := m.player
	var s := m.spawn_ship_here(_bp(vs), 0, Transform3D(Basis.IDENTITY, at))
	s.ejects = true
	m.set_player(s)
	old.get_parent().remove_child(old)
	old.queue_free()
	await _frames(2)
	return s


# --- rules 1, 2 --------------------------------------------------------------------------------

func _test_scales() -> void:
	var t := Tuning.g()
	for vs: float in [0.5, 1.0, 2.0]:
		var s := _ship(vs)
		var r := vs / 0.5
		_check("%s m: thrust x s^2.5" % vs, _near(s.thrust_max(), 46.0 * t.thrust_per_thruster * pow(r, 2.5)), str(s.thrust_max()))
		_check("%s m: torque x s^3.5" % vs, _near(s.torque_max(), 46.0 * t.torque_per_thruster * pow(r, 3.5)), str(s.torque_max()))
		_check("%s m: holds x s^3" % vs, _near(s.cargo_cap, 450.0 * pow(r, 3.0)), str(s.cargo_cap))
		_check("%s m: built length" % vs, _near(s.built_m, 36.0 * vs), str(s.built_m))
		var want_yaw: float = {0.5: 611.0, 1.0: 216.0, 2.0: 76.0}[vs]
		var yaw := rad_to_deg(s.torque_max() / s.inertia.y)
		_check("%s m: yaw acceleration about %d deg/s2" % [vs, roundi(want_yaw)], _near(yaw, want_yaw, 0.03), str(yaw))
		s.free()
	# NPC ships keep their numbers: a cruiser by its faction, a wingman although team 0 without a faction.
	var cruiser := Fleet.spawn(_holder, _bp(1.0), 1, "pirates", Transform3D(Basis.IDENTITY, Vector3(500, 0, 0)))
	var wingman := Fleet.spawn(_holder, _bp(1.0), 0, "", Transform3D(Basis.IDENTITY, Vector3(-500, 0, 0)))
	var mine_bp := _bp(1.0)
	mine_bp["own_design"] = true
	var mine := Fleet.spawn(_holder, mine_bp, 1, "pirates", Transform3D(Basis.IDENTITY, Vector3(0, 500, 0)))
	for s: Ship in [cruiser, wingman]:
		var who := "npc cruiser" if s == cruiser else "wingman"
		_check(who + ": drive unchanged", s.drive_scale == 1.0 and s.torque_scale == 1.0
				and _near(s.thrust_max(), float(s.n_thrusters) * t.thrust_per_thruster)
				and _near(s.torque_max(), float(s.n_thrusters) * t.torque_per_thruster), "%s %s" % [s.drive_scale, s.thrust_max()])
		_check(who + ": holds unchanged", s.cargo_scale == 1.0, str(s.cargo_scale))
		_check(who + ": brake estimate unchanged", _near(Steer.decel(s), float(s.n_thrusters) * t.thrust_per_thruster * t.brake_frac / s.mass), str(Steer.decel(s)))
	_check("own_design true scales an NPC-flown design", _near(mine.drive_scale, pow(2.0, 2.5)) and _near(mine.cargo_scale, 8.0), str(mine.drive_scale))
	var own := _ship(1.0)
	_check("the brake estimate asks the scaled thrust", _near(Steer.decel(own), own.thrust_max() * t.brake_frac / own.mass), str(Steer.decel(own)))
	own.free()
	cruiser.free()
	wingman.free()
	mine.free()
	await _frames(2)


func _test_flown() -> void:
	var vmax := Tuning.g().max_speed
	var want := {0.5: 6.5, 1.0: 9.0, 2.0: 13.0}
	for vs: float in [0.5, 1.0, 2.0]:
		var s := _ship(vs)
		await physics_frame
		var n := 0
		s.cmd_thrust = Vector3(0, 0, 1)
		while s.speed() < vmax * 0.995 and n < 60 * 30:
			await physics_frame
			n += 1
		var secs := float(n) / 60.0
		print("flown %s m: %.2f s to %.0f m/s" % [vs, secs, vmax])
		_check("%s m: top speed after about %s s" % [vs, want[vs]], absf(secs - (want[vs] as float)) < 0.8, "%.2f s" % secs)
		s.free()
		await physics_frame


func _test_sheet() -> void:
	for vs: float in [0.5, 2.0]:
		var s := _ship(vs)
		var sheet := DesignSheet.measure_grid(s.grid, vs, true)
		_check("sheet %s m: acceleration as the ship has it" % vs, _near(sheet["accel"] as float, s.thrust_max() / s.mass), "%s vs %s" % [sheet["accel"], s.thrust_max() / s.mass])
		_check("sheet %s m: cargo as the ship has it" % vs, _near(sheet["cargo"] as float, s.cargo_cap), "%s vs %s" % [sheet["cargo"], s.cargo_cap])
		s.free()


# --- rule 5 ------------------------------------------------------------------------------------

func _test_camera() -> void:
	var t := Tuning.g()
	var k := sqrt(1.0 + t.tp_height * t.tp_height)
	for vs: float in [0.5, 1.0, 2.0]:
		var s := _ship(vs)
		var cam := ShipCamera.new()
		_holder.add_child(cam)
		cam.ship = s
		await process_frame
		await process_frame
		var f := vs / 0.5
		var com := s.get_global_transform_interpolated() * s.center_of_mass
		var d := cam.global_position.distance_to(com)
		_check("camera %d m: chase distance x%d" % [roundi(36.0 * vs), roundi(f)], _near(d, t.tp_dist * f * k, 0.01), "%f" % d)
		_check("camera %d m: zoom step untouched" % roundi(36.0 * vs), cam.dist == t.tp_dist, str(cam.dist))
		cam.orbit_begin(s)
		_check("camera %d m: orbit start" % roundi(36.0 * vs), _near(cam.orbit_dist, 36.0 * vs * ShipCamera.ORBIT_START), str(cam.orbit_dist))
		for i in 80:
			cam.orbit_zoom(-1)
		_check("camera %d m: orbit farthest x%d" % [roundi(36.0 * vs), roundi(f)], _near(cam.orbit_dist, ShipCamera.ORBIT_DIST_MAX * f), str(cam.orbit_dist))
		cam.free()
		s.free()


# --- rule 4: a long thin ship --------------------------------------------------------------------

func _test_long_ship() -> void:
	var g := VoxelGrid.new(3, 3, 440)
	for z in 440:
		g.set_at(1, 1, z, Blocks.HULL)
	g.set_at(1, 1, 220, Blocks.CORE)
	g.set_at(1, 1, 439, Blocks.THRUSTER)
	var s := Ship.new()
	s.setup_ship({"grid": g, "voxel_size": 2.0, "cockpit": Vector3(1.5, 1.5, 10)}, 0)
	_holder.add_child(s)
	_check("440 cells at 2 m: built length 880 m", _near(s.built_m, 880.0), str(s.built_m))
	var t0 := Time.get_ticks_usec()
	s.ensure_bounds(Vector3i(-1, 1, 1), Vector3i(1, 1, 440))
	var grow := Time.get_ticks_usec() - t0
	var b := BuildMode.new()
	b.player = s
	t0 = Time.get_ticks_usec()
	var ext := b.ship_extent_m([])
	var box := Time.get_ticks_usec() - t0
	print("long ship: grow %.1f ms, extent %.1f ms" % [grow / 1000.0, box / 1000.0])
	_check("440 cells: growing and measuring stay fast", _near(ext, 880.0) and grow < 100000 and box < 50000, "%d %d %f" % [grow, box, ext])
	b.free()
	s.free()


# --- rules 4, 5, 6 and every way to a player ship ----------------------------------------------

func _test_creative() -> void:
	var m := await _boot(GameState.new_creative(777))
	var home := m.station.com_world()
	var far := home + Vector3(0, 0, 3000)
	for vs: float in [0.5, 1.0, 2.0]:
		await _swap(m, vs, far)
		_check("creative %s m: length limit 440 cells" % vs, _near(m.build.ship_length_limit(), 440.0 * vs), str(m.build.ship_length_limit()))
		_check("creative %s m: the refusal names that length" % vs, m.build.too_big_text().contains("(%d m, " % roundi(440.0 * vs)), m.build.too_big_text())
		_check("creative %s m: the class line names the block size" % vs, m.build.class_text().ends_with(", %s m blocks" % str(vs).trim_suffix(".0")), m.build.class_text())

	# Docking: 60 m plus half the length above 9 m, at home and at NPC stations.
	var s := m.player
	var want := Tuning.g().dock_range + 36.0 - 9.0
	_check("dock: 72 m ship, home range", _near(m.station.dock_range(s), want), str(m.station.dock_range(s)))
	_check("dock: without a ship the old range", m.station.dock_range() == Tuning.g().dock_range)
	var npc := NpcStation.new()
	_check("dock: NPC station adds the same", _near(npc.dock_range(s), want), str(npc.dock_range(s)))
	_check("dock: autopilot asks the same", _near(AutopilotCtx.dock_range_of(m.station, s), want) and _near(AutopilotCtx.dock_range_of(npc, s), want))
	npc.free()
	s.global_position = home + Vector3(0, 0, want - 2.0)
	s.linear_velocity = Vector3.ZERO
	s.reset_physics_interpolation()
	_check("dock: 72 m ship docks outside the old range", m.station.is_docked(s), str(s.global_position.distance_to(home)))
	_check("dock: build mode agrees", m.build.station_in_reach())
	await _frames(4)
	_check("dock: and stays docked after settling", m.docked_at == "home" and m.station.is_docked(m.player), "%s %f" % [m.docked_at, m.player.global_position.distance_to(home)])

	await _test_docking_centre(m)
	await _test_close_view(m)
	_check("contract: in creative the 2 m design flies, so it counts as it flies", _deliver(m, 2.0) == "", _deliver_text)
	_check("sheet: the library shows a creative design as it flies", _library_sheet(m).contains(DesignSheet.lines(DesignSheet.measure(_clip(2.0), true))[2]), _library_sheet(m))
	await _swap(m, 2.0, far)
	m.player.global_position = home + Vector3(0, 0, want - 8.0)
	m.player.linear_velocity = Vector3.ZERO
	m.player.reset_physics_interpolation()
	await _frames(4)

	# Save and load.
	_check("save: written", m.save.write("quick") == OK)
	var gs := SaveGame.read(SaveGame.path_of("quick"))
	_check("save: read", gs != null)
	m = await _boot(gs)
	var p := m.player
	_check("load: 2 m ship keeps drive and cargo scale", p.voxel_size == 2.0 and _near(p.drive_scale, 32.0) and _near(p.torque_scale, 128.0) and _near(p.cargo_scale, 64.0),
			"%s %s %s" % [p.voxel_size, p.drive_scale, p.cargo_scale])

	# Rescue: shuttle, then rebuilt at the home dock.
	p.global_position = home + Vector3(0, 0, 3000)
	p.reset_physics_interpolation()
	await _frames(4)
	m.escape.request_eject("manual")
	await _frames(3)
	var sh := m.player
	_check("rescue: in the shuttle, which is not scaled", sh.is_escape and sh.drive_scale == 1.0 and sh.cargo_scale == 1.0)
	sh.global_position = home + Vector3(0, 0, m.station.dock_range() * 0.5)
	sh.linear_velocity = Vector3.ZERO
	sh.reset_physics_interpolation()
	await _frames(10)
	var np := m.player
	_check("rescue: rebuilt with the same scales", not np.is_escape and np.voxel_size == 2.0 and _near(np.drive_scale, 32.0) and _near(np.cargo_scale, 64.0),
			"%s %s %s" % [np.is_escape, np.voxel_size, np.drive_scale])

	# Repair of battle damage.
	var killed := 0
	for i in np.grid.cells.size():
		if killed < 30 and np.grid.cells[i] == Blocks.HULL:
			np.grid.set_index(i, 0)
			np.grid.hp[i] = 0.0
			killed += 1
	np.hp_lost = 1000.0
	_check("repair: applied", ShipRepair.apply(m.state, np))
	await _frames(3)
	_check("repair: scales and length stay", _near(np.drive_scale, 32.0) and _near(np.cargo_cap, 450.0 * 64.0) and _near(np.built_m, 72.0),
			"%s %s %s" % [np.drive_scale, np.cargo_cap, np.built_m])


var _deliver_text := ""


## The start ship as a saved design with blocks of `vs` metres.
func _clip(vs: float) -> VoxelClip:
	var g := Blueprints.player()["grid"] as VoxelGrid
	var clip := VoxelClip.from_region(g, Vector3i.ZERO, Vector3i(g.sx - 1, g.sy - 1, g.sz - 1))
	clip.voxel_size = vs
	clip.kind = "ship"
	return clip


func _deliver(m: Main, vs: float) -> String:
	_deliver_text = Contracts.deliver(m.state, "cranefolk_freight", _clip(vs))
	return _deliver_text


## What the blueprint library says about the saved 2 m design.
func _library_sheet(m: Main) -> String:
	BlueprintStore.dir_override = DIR + "blueprints/"
	BlueprintStore.save(_clip(2.0), "Sheet probe")
	var dlg := BlueprintDialog.new()
	dlg.build = m.build
	_holder.add_child(dlg)
	dlg.open()
	dlg.select_path(BlueprintStore.user_dir() + BlueprintStore.slug("Sheet probe") + BlueprintStore.EXT)
	var text := dlg.selected_sheet_text()
	dlg.close()
	dlg.free()
	BlueprintStore.dir_override = ""
	return text


# --- rule 6: to the ship's centre ----------------------------------------------------------------

## A beam of 118 blocks forward: the body's origin stays where the old middle was, the ship does not.
func _test_docking_centre(m: Main) -> void:
	var s: Ship = await _swap(m, 0.5, m.station.com_world() + Vector3(0, 0, 3000))
	var g := s.grid
	var nose := Vector3i(0, 0, g.sz)
	for i in g.cells.size():
		if g.cells[i] != 0 and g.coords(i).z < nose.z:
			nose = g.coords(i)
	var cells: Array[Vector3i] = []
	for k in range(1, 119):
		cells.append(nose - Vector3i(0, 0, k))
	var shift := s.ensure_bounds(cells[-1], cells[-1])
	for k in cells.size():
		cells[k] += shift
	var ids := PackedByteArray()
	ids.resize(cells.size())
	ids.fill(Blocks.HULL)
	var zero := PackedByteArray()
	zero.resize(cells.size())
	s.place_cells(cells, ids, zero, zero)
	s.rebuild_stats()
	await _frames(2)
	var mid := s.origin_offset + ShieldSystem._grid_bounds(s.design).get_center() * s.voxel_size
	_check("centre: the ship knows its middle", s.centre_world().is_equal_approx(s.to_global(mid)) and s.centre_world().distance_to(s.global_position) > 20.0,
			"%s %s" % [s.centre_world(), s.global_position])

	var npc := NpcStation.new()
	_holder.add_child(npc)
	npc.global_position = m.station.com_world() + Vector3(0, 8000, 0)
	for st: Array in [["home", m.station.com_world(), m.station.dock_range(s)], ["npc", npc.global_position, npc.dock_range(s)]]:
		var range_m := st[2] as float
		# Nose first from +Z: the middle 2 m inside the range, the origin far outside of it.
		s.global_basis = Basis.IDENTITY
		s.global_position += (st[1] as Vector3) + Vector3(0, 0, range_m - 2.0) - s.centre_world()
		s.linear_velocity = Vector3.ZERO
		s.reset_physics_interpolation()
		var docked := m.station.is_docked(s) if st[0] == "home" else npc.is_docked(s)
		_check("centre: %s docks a long ship nose first" % st[0], docked and s.global_position.distance_to(st[1] as Vector3) > range_m,
				"middle %.0f, origin %.0f, range %.0f" % [s.centre_world().distance_to(st[1] as Vector3), s.global_position.distance_to(st[1] as Vector3), range_m])
	npc.free()

	# The autopilot flies the middle, not the origin, to its standoff point: tail-heavy ships end inside the range too.
	var exec := GoDockExec.new()
	var it := Intent.new()
	it.scratch["dir"] = Vector3.BACK
	it.scratch["dist"] = 40.0
	var ctx := AutopilotCtx.new()
	ctx.main = m
	ctx.seat = m.seats.local_seat()
	ctx.ship = s
	var goal := exec._point(ctx, m.station, it) + s.centre_world() - s.global_position
	_check("centre: the autopilot aims the middle", goal.distance_to(m.station.com_world() + Vector3.BACK * 40.0) < 0.1, str(goal))

	# Settling keeps a docked ship clear of the hull and inside the range.
	s.global_position += m.station.com_world() + Vector3(0, 0, 20.0) - s.centre_world()
	s.reset_physics_interpolation()
	m.settle_at_dock(m.station, s)
	await _frames(2)
	_check("centre: settled clear and still docked", not Main.hull_near(m.station, s.centre_world(), s.built_m * 0.5) and m.station.is_docked(s),
			"%.0f m, range %.0f" % [s.centre_world().distance_to(m.station.com_world()), m.station.dock_range(s)])


# --- close views ---------------------------------------------------------------------------------

## The build focus and the closest zoom are a number of blocks, not of metres.
func _test_close_view(m: Main) -> void:
	for vs: float in [0.5, 2.0]:
		var s: Ship = await _swap(m, vs, m.station.com_world() + Vector3(0, 0, 3000))
		var f := vs / 0.5
		_check("close %s m: build mode" % vs, m.build.enter())
		await _frames(2)
		var cell := 0
		while s.grid.cells[cell] == 0:
			cell += 1
		m.build.cursor = m.cam.unproject_position(s.cell_center_world(s.grid.coords(cell)))
		_check("close %s m: a block under the cursor" % vs, m.build.focus_cursor())
		for i in 40:
			await _frames(1)
		_check("close %s m: focus distance x%d" % [vs, roundi(f)], _near(m.cam.orbit_dist, BuildMode.FOCUS_DIST * f, 0.02), str(m.cam.orbit_dist))
		for i in 60:
			m.cam.orbit_zoom(1)
		_check("close %s m: nearest zoom x%d" % [vs, roundi(f)], _near(m.cam.orbit_dist, ShipCamera.ORBIT_DIST_MIN * f), str(m.cam.orbit_dist))
		m.build.leave()
		await _frames(2)


func _test_campaign() -> void:
	var m := await _boot(GameState.new_game(1))
	var mc := m.build.max_class()
	await _swap(m, 2.0, m.station.com_world() + Vector3(0, 0, 3000))
	_check("campaign: length limit stays the class's", m.build.ship_length_limit() == mc.length_max_m, str(m.build.ship_length_limit()))

	# A 2 m blueprint (one library folder for all modes) counts as before: no ship of this game flies it.
	var sheet := DesignSheet.measure(_clip(2.0))
	var units := sheet["thruster_units"] as int
	_check("campaign: the sheet keeps today's thrust", _near(sheet["accel"] as float, units * Tuning.g().thrust_per_thruster / (sheet["mass"] as float)), str(sheet["accel"]))
	_check("campaign: the sheet keeps today's holds", _near(sheet["cargo"] as float, (sheet["cargo_units"] as int) * Tuning.g().cargo_per_block), str(sheet["cargo"]))
	var credits := m.state.credits
	_check("campaign: the contract refuses it on acceleration", _deliver(m, 2.0).contains("Acceleration 0.") and m.state.credits == credits, _deliver_text)
	_check("campaign: the library shows the same", _library_sheet(m).contains(DesignSheet.lines(sheet)[2]), _library_sheet(m))
