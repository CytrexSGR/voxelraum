extends SceneTree
## Mining feedback (docs/plan-mining-feedback.md): flying ore chunks, the sum at the crosshair, the aim label, the unload
## note, and the frame cost. Run (scratch save folder, never the real one):
## XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_mining_feedback.gd

const TimingCalib := preload("res://tests/timing_calib.gd")
const DT := 1.0 / 60.0
const DIR := "/tmp/voxelraum_test_mining_feedback/"
const ROCK_AT := Vector3(0, 0, -30)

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
	StartScreen.shown = true
	_run.call_deferred()


func _run() -> void:
	await process_frame
	VoxelBody.async_meshing = false
	_holder = Node3D.new()
	_holder.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder
	await _test_chunks()
	await _test_flight()
	await _test_cockpit()
	await _test_flash()
	await _test_moved_bay()
	await _test_sums()
	await _test_unload()
	await _test_aim_and_beams()
	await _test_cost()
	_holder.queue_free()
	VoxelBody.debris_parent = null
	await process_frame
	await _test_main()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers ---------------------------------------------------------------------------------

func _ship(team := 0) -> Ship:
	var s := Ship.new()
	_holder.add_child(s)
	s.setup_ship(Blueprints.player(), team)
	s.freeze = true
	s.set_physics_process(false)
	return s


## A block of rock with its near face at z = ROCK_AT.z + 4.5, iron in the cells `ore` (grid cells of a 9x9x9 grid).
func _rock(ore: Array[Vector3i] = []) -> VoxelBody:
	var g := VoxelGrid.new(9, 9, 9)
	for z in 9:
		for y in 9:
			for x in 9:
				g.set_at(x, y, z, Blocks.ROCK)
	for c in ore:
		g.set_at(c.x, c.y, c.z, Blocks.IRON)
	var a := VoxelBody.new()
	_holder.add_child(a)
	a.global_position = ROCK_AT
	a.setup(g, 1.0, false)
	a.freeze = true
	return a


func _feedback(s: Ship) -> MiningFeedback:
	var f := MiningFeedback.new()
	_holder.add_child(f)
	f.setup(_holder, null, null, null)
	f.set_ship(s)
	f.set_process(false)
	f.stream.set_process(false)
	f.readout.set_process(false)
	f.readout.set_physics_process(false)
	return f


func _drop(nodes: Array) -> void:
	for n: Variant in nodes:
		if n is MiningFeedback:
			(n as MiningFeedback).readout.queue_free()
		(n as Node).queue_free()
	await process_frame
	await process_frame


func _texts(f: MiningFeedback) -> Array[String]:
	var out: Array[String] = []
	for l: Dictionary in f.readout.lines():
		out.append(l["text"] as String)
	return out


func _col(f: MiningFeedback, i: int) -> Color:
	return (f.readout.lines()[i] as Dictionary)["col"] as Color


# --- chunks ----------------------------------------------------------------------------------

func _test_chunks() -> void:
	var t := Tuning.g()
	var s := _ship()
	var f := _feedback(s)
	var hit := Vector3(0, 0, -25)
	for i in 10:
		s.ore_mined.emit(Blocks.IRON, hit, Vector3.BACK, true)
	_check("one chunk per unit", f.stream.count() == 10 and f.stream.units_in_flight() == 10, "%d / %d" % [f.stream.count(), f.stream.units_in_flight()])
	for i in 290:
		s.ore_mined.emit(Blocks.IRON if i % 3 != 0 else Blocks.CRYSTAL, hit, Vector3.BACK, true)
	_check("never more than the chunk cap", f.stream.count() == t.ore_chunk_max and t.ore_chunk_max == 96, str(f.stream.count()))
	_check("every unit rides a chunk", f.stream.units_in_flight() == 300, str(f.stream.units_in_flight()))
	var small := INF
	var big := 0.0
	var small_u := 999
	var big_u := 0
	for i in f.stream.count():
		var u := f.stream.chunk_units(i)
		if u < small_u:
			small_u = u
			small = f.stream.chunk_base_size(i)
		if u > big_u:
			big_u = u
			big = f.stream.chunk_base_size(i)
	_check("a shared chunk is larger", big_u > small_u and big > small, "%d units %.2f m, %d units %.2f m" % [small_u, small, big_u, big])
	var mesh_n := 0
	for c in f.stream.get_children():
		if c is MultiMeshInstance3D:
			mesh_n += 1
			var mm := c as MultiMeshInstance3D
			_check("no shadow", mm.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_OFF)
			_check("instance cap of the MultiMesh", mm.multimesh.instance_count == t.ore_chunk_max, str(mm.multimesh.instance_count))
	_check("two MultiMeshes (chunks, flashes), no other bodies", mesh_n == 2 and f.stream.get_child_count() == 2, str(f.stream.get_child_count()))
	_check("iron and crystal differ in colour", OreStream.colour(Blocks.IRON) != OreStream.colour(Blocks.CRYSTAL))
	var n0 := f.stream.count()
	s.ore_mined.emit(Blocks.IRON, hit, Vector3.BACK, false)
	_check("lost ore (hold full) makes no chunk", f.stream.count() == n0 and f.stream.units_in_flight() == 300)
	await _drop([f, s])


# --- flight ----------------------------------------------------------------------------------

func _test_flight() -> void:
	var t := Tuning.g()
	var s := _ship()
	var cargo := Modules.anchors(s.grid, Blocks.CARGO)
	_check("the player blueprint has a cargo module", not cargo.is_empty())
	for dt: float in [DT, 1.0 / 7.0]:
		s.global_transform = Transform3D.IDENTITY
		var f := _feedback(s)
		var arrived := [0, 0]   # chunks, units
		var miss := [0.0]
		f.stream.arrived.connect(func(_id: int, units: int) -> void:
			arrived[0] += 1
			arrived[1] += units
			miss[0] = maxf(miss[0] as float, f.stream.last_arrival_miss))
		for i in 40:
			s.ore_mined.emit(Blocks.IRON, Vector3(randf_range(-3, 3), randf_range(-3, 3), -60), Vector3.BACK, true)
		var time := 0.0
		var target_off := 0.0
		var first := -1.0
		var earliest := INF
		var latest := 0.0
		while f.stream.count() > 0 and time < 3.0:
			s.global_position += Vector3(150.0, 40.0, -20.0).normalized() * 150.0 * dt
			s.global_basis = s.global_basis.rotated(Vector3.UP, 1.5 * dt).rotated(Vector3.RIGHT, 0.7 * dt).orthonormalized()
			var before := arrived[0] as int
			f.stream.advance(dt)
			time += dt
			if arrived[0] as int > before:
				if first < 0.0:
					first = time
				earliest = minf(earliest, time)
				latest = time
			for i in f.stream.count():
				var tw := f.stream.chunk_target(i)
				var best := INF
				for a in cargo:
					best = minf(best, tw.distance_to(s.cell_world(a)))
				target_off = maxf(target_off, best)
		var label := "dt %.3f: " % dt
		_check(label + "all 40 chunks arrive", arrived == [40, 40] and f.stream.count() == 0, str(arrived))
		_check(label + "the last one within 1.6 s", latest <= t.ore_arrive_max_s + dt + 0.001 and t.ore_arrive_max_s <= 1.6, "%.3f s" % latest)
		_check(label + "a chunk ends on the moving ship", (miss[0] as float) < 0.05, "%.3f m" % (miss[0] as float))
		# Modules of the player blueprint are up to 3 cells wide: the module centre is near its anchor cell.
		_check(label + "the target is a cargo module of the ship", target_off < 3.0, "%.2f m" % target_off)
		if dt == DT:
			_check("a stream, not a rope: arrivals spread over 0.2 s or more", latest - earliest >= 0.2 and first >= t.ore_flight_min_s - dt, "%.2f .. %.2f s" % [earliest, latest])
		await _drop([f])

	# The path jumps out of the rock and bends: not on the straight line to the ship.
	s.global_transform = Transform3D.IDENTITY
	var f2 := _feedback(s)
	var from := Vector3(0, 0, -60)
	for i in 20:
		s.ore_mined.emit(Blocks.IRON, from, Vector3.BACK, true)
	for i in 30:
		f2.stream.advance(DT)
	var off := 0.0
	for i in f2.stream.count():
		var line := f2.stream.chunk_target(i) - from
		off = maxf(off, (f2.stream.chunk_position(i) - from).cross(line.normalized()).length())
	_check("curved paths", off > 1.0, "%.2f m off the straight line" % off)

	# Ship lost: the chunks go.
	s.alive = false
	f2.stream.advance(DT)
	_check("the loss of the ship clears the chunks", f2.stream.count() == 0)
	s.alive = true

	# A ship without a cargo module: the hull's centre.
	for a in Modules.anchors(s.grid, Blocks.CARGO):
		var g := s.grid
		for c in Modules.module_cells(g, g.coords(a)):
			g.set_at(c.x, c.y, c.z, Blocks.HULL)
		var ac := g.coords(a)
		g.set_at(ac.x, ac.y, ac.z, Blocks.HULL)
	s.rebuild_stats()
	_check("cargo modules gone", Modules.anchors(s.grid, Blocks.CARGO).is_empty())
	var f3 := _feedback(s)
	s.ore_mined.emit(Blocks.IRON, from, Vector3.BACK, true)
	f3.stream.advance(DT)
	_check("without a cargo module the hull centre is the target", f3.stream.chunk_target(0).distance_to(s.com_world()) < 1.0, str(f3.stream.chunk_target(0)))
	# Switching ships (eject into the shuttle) clears too.
	var other := _ship()
	f3.set_ship(other)
	_check("another ship clears the chunks", f3.stream.count() == 0)
	s.ore_mined.emit(Blocks.IRON, from, Vector3.BACK, true)
	_check("the old ship is no longer heard", f3.stream.count() == 0 and _texts(f3).is_empty())
	await _drop([f2, f3, s, other])


# --- cockpit view, flash, moved modules --------------------------------------------------------

func _test_cockpit() -> void:
	var s := _ship()
	var f := _feedback(s)
	var cam := ShipCamera.new()
	_holder.add_child(cam)
	cam.ship = s
	cam.third = false
	cam.set_process(false)
	cam.make_current()
	s.global_transform = Transform3D.IDENTITY
	cam._process(DT)
	var view := root.get_visible_rect()
	var on := func(p: Vector3) -> bool: return not cam.is_position_behind(p) and view.has_point(cam.unproject_position(p))
	for dist: float in [30.0, 60.0]:
		f.stream.clear()
		for i in 30:
			s.ore_mined.emit(Blocks.IRON, Vector3(randf_range(-1, 1), randf_range(-1, 1), -dist), Vector3.BACK, true)
		var frames := 0
		var off := 0
		var flashes := 0
		var flashes_off := 0
		var lowest := 0.0
		for k in 120:
			s.global_position += Vector3(4.0, 1.0, -6.0) * DT  # drifting and turning a little while mining
			s.global_basis = s.global_basis.rotated(Vector3.UP, 0.05 * DT).orthonormalized()
			cam._process(DT)
			f.stream.advance(DT)
			for i in f.stream.count():
				var p := f.stream.chunk_position(i)
				if f.stream.chunk_flashing(i):
					flashes += 1
					flashes_off += 0 if on.call(p) else 1
					lowest = maxf(lowest, cam.unproject_position(p).y / view.size.y)
				else:
					frames += 1
					off += 0 if on.call(p) else 1
		var label := "cockpit %.0f m: " % dist
		_check(label + "the chunks stay on screen", frames > 0 and off == 0, "%d of %d flight frames off" % [off, frames])
		_check(label + "they go in on screen, low under the crosshair", flashes > 0 and flashes_off == 0 and lowest > 0.6 and lowest < 0.85, "%d of %d off, at %.2f of the height" % [flashes_off, flashes, lowest])
	# Third person keeps the cargo module.
	cam.third = true
	cam._process(DT)
	f.stream.clear()
	s.ore_mined.emit(Blocks.IRON, Vector3(0, 0, -40), Vector3.BACK, true)
	var best := INF
	for a in Modules.anchors(s.grid, Blocks.CARGO):
		best = minf(best, f.stream.chunk_target(0).distance_to(s.cell_world(a)))
	_check("third person: still into the cargo module", best < 3.0, "%.2f m" % best)
	await _drop([f, s, cam])


func _test_flash() -> void:
	var s := _ship()
	var f := _feedback(s)
	s.ore_mined.emit(Blocks.IRON, Vector3(0, 0, -40), Vector3.BACK, true)
	s.ore_mined.emit(Blocks.CRYSTAL, Vector3(0, 0, -40), Vector3.BACK, true)
	for k in 120:
		f.stream.advance(DT)
		if (f.stream.count() > 0 and f.stream.chunk_flashing(0)) or (f.stream.count() > 1 and f.stream.chunk_flashing(1)):  # arrival times vary
			break
	var glow := f.stream.get_child(1) as MultiMeshInstance3D
	var mm := glow.multimesh
	var mat := mm.mesh.surface_get_material(0) as StandardMaterial3D
	_check("a flash per arriving chunk", mm.visible_instance_count >= 1, str(mm.visible_instance_count))
	_check("the flash is a soft additive billboard", mat.blend_mode == BaseMaterial3D.BLEND_MODE_ADD and mat.billboard_mode != BaseMaterial3D.BILLBOARD_DISABLED and mat.albedo_texture is GradientTexture2D)
	for id: int in [Blocks.IRON, Blocks.CRYSTAL]:  # headless keeps no instance colours: the colour the flash is given
		var c := OreStream.flash_colour(id)
		_check("the flash keeps the ore colour below clipping", maxf(c.r, maxf(c.g, c.b)) <= 1.0 and maxf(c.r, maxf(c.g, c.b)) - minf(c.r, minf(c.g, c.b)) > 0.3, str(c))
	for k in 180:   # the second chunk may still be on its way
		f.stream.advance(DT)
		if mm.visible_instance_count == 0 and f.stream.count() == 0:
			break
	_check("and it goes out", mm.visible_instance_count == 0 and f.stream.count() == 0, "%d flashes, %d chunks" % [mm.visible_instance_count, f.stream.count()])
	await _drop([f, s])


func _test_moved_bay() -> void:
	var s := _ship()
	var f := _feedback(s)
	var hit := Vector3(0, 0, -40)
	s.ore_mined.emit(Blocks.IRON, hit, Vector3.BACK, true)
	# Move every cargo cell up through the build calls: as many blocks out as in.
	var g := s.grid
	var cells: Array[Vector3i] = []
	for a in Modules.anchors(g, Blocks.CARGO):
		var mc := Modules.module_cells(g, g.coords(a))
		if mc.is_empty():
			mc = [g.coords(a)]
		cells.append_array(mc)
	var ids := PackedByteArray()
	var rots := PackedByteArray()
	var paints := PackedByteArray()
	var dst: Array[Vector3i] = []
	for c in cells:
		ids.append(g.get_at(c.x, c.y, c.z))
		rots.append(0)
		paints.append(0)
		dst.append(c + Vector3i(0, 9, 0))
	var count := g.count
	s.remove_cells(cells)
	s.place_cells(dst, ids, rots, paints)
	_check("modules moved, same number of blocks", s.grid.count == count, "%d -> %d" % [count, s.grid.count])
	f.stream.clear()
	s.ore_mined.emit(Blocks.IRON, hit, Vector3.BACK, true)
	var best := INF
	for a in Modules.anchors(s.grid, Blocks.CARGO):
		best = minf(best, f.stream.chunk_target(0).distance_to(s.cell_world(a)))
	_check("the chunks follow the moved cargo module", best < 3.0, "%.2f m" % best)
	await _drop([f, s])


# --- sum at the crosshair, sound, cargo line, clearing ----------------------------------------

func _test_sums() -> void:
	var t := Tuning.g()
	var s := _ship()
	var events := WorldEvents.new()
	_holder.add_child(events)
	var f := MiningFeedback.new()
	_holder.add_child(f)
	f.setup(_holder, null, events, null)
	f.set_ship(s)
	f.set_process(false)
	f.stream.set_process(false)
	f.readout.set_process(false)
	f.readout.set_physics_process(false)
	var stored := [0]
	f.stored.connect(func() -> void: stored[0] += 1)
	var hit := Vector3(0, 0, -40)
	for i in 3:
		s.ore_mined.emit(Blocks.IRON, hit, Vector3.BACK, true)
	s.ore_mined.emit(Blocks.CRYSTAL, hit, Vector3.BACK, true)
	_check("one line per ore", _texts(f) == ["+3 Iron ore", "+1 Crystal ore"], str(_texts(f)))
	_check("in the ore's colour", _col(f, 0) == OreStream.colour(Blocks.IRON) and _col(f, 1) == OreStream.colour(Blocks.CRYSTAL))
	_check("every stored unit is reported", stored == [4], str(stored))
	f.readout.advance(1.0)
	s.ore_mined.emit(Blocks.IRON, hit, Vector3.BACK, true)
	_check("summed over the running stream", _texts(f)[0] == "+4 Iron ore", str(_texts(f)))
	f.readout.advance(t.mine_sum_hold_s - 0.05)
	_check("Iron holds 1.2 s after its last unit", _texts(f).has("+4 Iron ore") and (f.readout.lines()[0]["alpha"] as float) > 0.99 and t.mine_sum_hold_s == 1.2, str(f.readout.lines()))
	f.readout.advance(0.05 + t.mine_sum_fade_s * 0.5)
	_check("then fades", _texts(f) == ["+4 Iron ore"] and (f.readout.lines()[0]["alpha"] as float) < 0.9, str(f.readout.lines()))
	f.readout.advance(t.mine_sum_fade_s)
	_check("and is gone", _texts(f).is_empty(), str(_texts(f)))
	s.ore_mined.emit(Blocks.IRON, hit, Vector3.BACK, true)
	_check("a new stream starts at one", _texts(f) == ["+1 Iron ore"], str(_texts(f)))

	s.ore_mined.emit(Blocks.IRON, hit, Vector3.BACK, false)
	_check("a full hold says so instead of +n", _texts(f) == ["Ore hold full"], str(_texts(f)))
	_check("lost ore is not reported as stored", stored == [6], str(stored))

	# Sound and the cargo line: on arrival, not at the hit; at most every 0.12 s.
	f.clear()
	_check("clear empties lines and chunks", _texts(f).is_empty() and f.stream.count() == 0)
	var base := Color(0.85, 0.93, 1.0, 0.95)
	f.sounds = 0
	for i in 60:
		s.ore_mined.emit(Blocks.IRON, hit, Vector3.BACK, true)
	_check("silent at the hit", f.sounds == 0 and f.readout.cargo_colour(base) == base)
	var lit := false
	var time := 0.0
	var first_sound := -1.0
	while f.stream.count() > 0 and time < 2.0:
		f.advance(DT)
		f.stream.advance(DT)
		f.readout.advance(DT)
		time += DT
		if f.sounds > 0 and first_sound < 0.0:
			first_sound = time
		if f.readout.cargo_colour(base) != base:
			lit = true
	_check("the sound plays on arrival", first_sound >= t.ore_flight_min_s - DT, "%.2f s" % first_sound)
	_check("at most every 0.12 s", f.sounds >= 1 and f.sounds <= int((time - first_sound) / t.mine_sound_gap_s) + 1 and t.mine_sound_gap_s == 0.12, "%d sounds in %.2f s" % [f.sounds, time - first_sound])
	_check("the cargo line lights up", lit)
	f.readout.advance(1.0)
	_check("and goes back", f.readout.cargo_colour(base) == base)

	# Jump and docking clear.
	for i in 5:
		s.ore_mined.emit(Blocks.IRON, hit, Vector3.BACK, true)
	events.system_left.emit(1)
	_check("a jump clears", f.stream.count() == 0 and _texts(f).is_empty())
	for i in 5:
		s.ore_mined.emit(Blocks.IRON, hit, Vector3.BACK, true)
	events.docked.emit("home")
	_check("docking clears", f.stream.count() == 0 and _texts(f).is_empty())
	await _drop([f, s, events])


# --- unload note -----------------------------------------------------------------------------

func _test_unload() -> void:
	var t := Tuning.g()
	_check("unload text", MiningFeedback.unload_text({Economy.CRYSTAL_ORE: 15.0, Economy.IRON_ORE: 43.0}) == "Unloaded: 43 Iron ore, 15 Crystal ore",
		MiningFeedback.unload_text({Economy.CRYSTAL_ORE: 15.0, Economy.IRON_ORE: 43.0}))
	_check("nothing to say for nothing", MiningFeedback.unload_text({}) == "" and MiningFeedback.unload_text({Economy.IRON_ORE: 0.2}) == "")

	var st := Station.new()
	_holder.add_child(st)
	st.setup_station(Blueprints.station())
	var s := _ship()
	s.cargo = {Blocks.IRON: 43.0, Blocks.CRYSTAL: 15.0}
	var events := WorldEvents.new()
	_holder.add_child(events)
	var panel := StationPanel.new()
	_holder.add_child(panel)
	panel.set_process(false)
	var f := MiningFeedback.new()
	_holder.add_child(f)
	f.setup(_holder, null, events, panel)
	f.set_ship(s)
	f.set_process(false)
	var notes: Array[String] = []
	events.notify.connect(func(text: String, _l: int, _a: String) -> void: notes.append(text))
	for i in 600:
		if s.cargo_used() > 0.0:
			var before := s.cargo.duplicate()
			st.unload(s, DT)
			f.note_unloaded(before, s.cargo)
			_check_silent(notes, s)
		f.advance(DT)
	_check("one note when the unload ends", notes == ["Unloaded: 43 Iron ore, 15 Crystal ore"], str(notes))
	_check("the station panel lines light up", panel.lit.has(Economy.IRON_ORE) and panel.lit.has(Economy.CRYSTAL_ORE) and panel.lit.size() == 2, str(panel.lit))
	_check("the light holds for a while", (panel.lit.get(Economy.IRON_ORE, 0.0) as float) > 0.0 and t.unload_light_s > 0.5)

	# Undocking ends it at once.
	notes.clear()
	s.cargo = {Blocks.IRON: 40.0}
	var before := s.cargo.duplicate()
	st.unload(s, 10.0 / Tuning.g().unload_rate)
	f.note_unloaded(before, s.cargo)
	events.undocked.emit("home")
	_check("leaving the dock ends the unload", notes == ["Unloaded: 10 Iron ore"], str(notes))
	f.advance(t.unload_note_gap_s + 1.0)
	_check("and it is said once", notes.size() == 1, str(notes))
	await _drop([f, s, st, events, panel])


func _check_silent(notes: Array[String], s: Ship) -> void:
	if not notes.is_empty() and s.cargo_used() > 0.0:
		_check("no note while still unloading", false, str(notes))


# --- aim label and the real beams ------------------------------------------------------------

func _aim(s: Ship, point: Vector3) -> void:
	s.aim_point = point


func _test_aim_and_beams() -> void:
	var t := Tuning.g()
	# Near face of the rock at z = -25.5; iron two cells deep on the axis.
	var rock := _rock([Vector3i(4, 4, 8), Vector3i(4, 4, 7), Vector3i(3, 4, 8), Vector3i(4, 3, 8)])
	var s := _ship()
	s.global_transform = Transform3D.IDENTITY
	var f := _feedback(s)
	await physics_frame
	await physics_frame
	var face := rock.cell_center_world(Vector3i(4, 4, 8)) + Vector3(0, 0, 0.5)
	_aim(s, face)
	_check("ore under the beam", MiningReadout.aim_ore(s) == Blocks.IRON, str(MiningReadout.aim_ore(s)))
	_aim(s, face + Vector3(1.0, 0, 0))
	_check("ore in the cell next to the aimed one", MiningReadout.aim_ore(s) == Blocks.IRON, str(MiningReadout.aim_ore(s)))
	_aim(s, face + Vector3(-3.5, 3.5, 0))
	_check("rock without ore nearby", MiningReadout.aim_ore(s) == 0, str(MiningReadout.aim_ore(s)))
	_aim(s, Vector3(80, 0, -30))
	_check("nothing when the beam misses", MiningReadout.aim_ore(s) == -1, str(MiningReadout.aim_ore(s)))
	_aim(s, face)
	s.mode = Ship.Mode.COMBAT
	_check("nothing in combat mode", MiningReadout.aim_ore(s) == -1)
	s.mode = Ship.Mode.MINING
	var was := t.mining_range
	t.mining_range = 10.0
	_check("nothing out of range", MiningReadout.aim_ore(s) == -1)
	s.cmd_fire = true
	for i in 12:
		f.readout._physics_process(DT)
	var note := f.readout.aim_text()
	_check("firing at a rock out of range says so, with the distance and the reach", note.begins_with("Out of range")
			and note.contains("%d m" % roundi(s.laser_muzzle_world(0).distance_to(face))) and note.contains("10 m"), note)
	s.cmd_fire = false
	for i in 12:
		f.readout._physics_process(DT)
	_check("not firing: no out-of-range note", f.readout.aim_text() == "", f.readout.aim_text())
	t.mining_range = was

	f.readout.lookups = 0
	for i in 60:
		f.readout._physics_process(DT)
	_check("at most 8 lookups a second", f.readout.lookups >= 4 and f.readout.lookups <= 8, str(f.readout.lookups))
	_check("the label names the ore in its colour", f.readout.aim_text() == "Iron ore" and f.readout.aim_colour() == OreStream.colour(Blocks.IRON), f.readout.aim_text())
	_aim(s, face + Vector3(-3.5, 3.5, 0))
	for i in 12:
		f.readout._physics_process(DT)
	_check("the ore name holds over a short gap", f.readout.aim_text() == "Iron ore", f.readout.aim_text())
	for i in 40:
		f.readout._physics_process(DT)
	_check("Rock in grey", f.readout.aim_text() == "Rock" and f.readout.aim_colour() == MiningReadout.COL_ROCK, f.readout.aim_text())
	_aim(s, Vector3(80, 0, -30))
	for i in 10:
		f.readout._physics_process(DT)
	_check("no label without a rock", f.readout.aim_text() == "", f.readout.aim_text())

	# A ship freed under the readout (no set_ship): no error, no label.
	var doomed := _ship()
	doomed.global_transform = Transform3D(Basis.IDENTITY, Vector3(0, -60, 0))
	await physics_frame
	await physics_frame
	doomed.aim_point = face
	f.readout.ship = doomed
	for i in 10:
		f.readout._physics_process(DT)
	doomed.aim_point = face
	doomed.free()
	for i in 40:
		f.readout._physics_process(DT)
	_check("a freed ship leaves no label", f.readout.aim_text() == "", f.readout.aim_text())
	f.readout.ship = s

	# NPC ships mine through the same code: nothing is shown for them.
	var npc := _ship(0)
	npc.global_transform = Transform3D.IDENTITY
	s.global_transform = Transform3D(Basis.IDENTITY, Vector3(0, 60, 0))
	await physics_frame
	await physics_frame
	npc.aim_point = face
	for i in 60:
		npc.beams.clear()
		npc._fire_lasers(DT)
		await physics_frame
		if npc.cargo_used() >= 1.0:
			break
	_check("the npc mines ore", npc.cargo_used() >= 1.0, str(npc.cargo))
	_check("npc mining shows nothing", f.stream.count() == 0 and _texts(f).is_empty(), "%d chunks %s" % [f.stream.count(), _texts(f)])
	npc.queue_free()
	await process_frame

	# The player's beam on ore: chunks at the hit point, the sum in step with the hold.
	var rock2 := rock
	rock2.queue_free()
	await process_frame
	rock = _rock([Vector3i(4, 4, 8), Vector3i(4, 4, 7), Vector3i(3, 4, 8), Vector3i(4, 3, 8), Vector3i(5, 4, 8), Vector3i(4, 5, 8)])
	s.global_transform = Transform3D.IDENTITY
	await physics_frame
	await physics_frame
	s.aim_point = rock.cell_center_world(Vector3i(4, 4, 8)) + Vector3(0, 0, 0.5)
	var held := s.cargo_used()
	for i in 60:
		s.beams.clear()
		s._fire_lasers(DT)
		await physics_frame
		if s.cargo_used() >= held + 1.0:
			break
	var got := roundi(s.cargo_used() - held)
	_check("the beam frees ore into the hold at once", got >= 1, str(s.cargo))
	_check("a chunk per freed unit", f.stream.units_in_flight() == got, "%d units, %d in flight" % [got, f.stream.units_in_flight()])
	_check("starting at the hit point", f.stream.count() > 0 and f.stream.chunk_position(0).distance_to(s.aim_point) < 3.0, str(s.aim_point))
	_check("and summed beside the crosshair", _texts(f) == ["+%d Iron ore" % got], str(_texts(f)))
	await _drop([f, s, rock])


# --- cost ------------------------------------------------------------------------------------

func _test_cost() -> void:
	var s := _ship()
	var f := _feedback(s)
	var cam := Camera3D.new()
	_holder.add_child(cam)
	cam.global_position = Vector3(0, 6, 26)
	cam.current = true
	var samples: Array[float] = []
	for round_i in 40:
		f.stream.clear()
		for i in 96:
			s.ore_mined.emit(Blocks.IRON, Vector3(randf_range(-5, 5), randf_range(-5, 5), -60), Vector3.BACK, true)
		var frames := 30   # shorter than the shortest flight: all 96 stay in the air
		var t0 := Time.get_ticks_usec()
		for i in frames:
			f.stream.advance(DT)
		samples.append(float(Time.get_ticks_usec() - t0) / frames)
		if f.stream.count() != 96:
			_check("96 chunks in the air while measuring", false, str(f.stream.count()))
			break
	samples.sort()
	var med := samples[samples.size() / 2]
	print("COST ore stream, 96 chunks: median %.1f us per frame (best %.1f, worst %.1f)" % [med, samples[0], samples[-1]])
	_check("under 0.1 ms per frame with 96 chunks", med < TimingCalib.limit(100.0), "%.1f us" % med)
	await _drop([f, s, cam])


# --- wiring in the real Main scene -----------------------------------------------------------

func _test_main() -> void:
	DirAccess.make_dir_recursive_absolute(DIR)
	SaveGame.dir_override = DIR
	Main.boot_state = GameState.new_game(1)
	var main := (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(main)
	current_scene = main
	for i in 4:
		await physics_frame
	_check("main has the mining feedback", main.mining != null and main.mining.stream.ship == main.player and main.mining.readout.get_parent() == main.hud)
	_check("the player's ship is connected", main.player.ore_mined.is_connected(main.mining._on_ore))
	var npc_heard := false
	for n in main.system.npc_ships():
		npc_heard = npc_heard or n.ore_mined.is_connected(main.mining._on_ore)
	_check("no other ship is connected", not npc_heard)
	main.player.ore_mined.emit(Blocks.IRON, main.player.global_position + Vector3(0, 0, -40), Vector3.BACK, true)
	_check("a unit flies", main.mining.stream.count() == 1)
	main.events.system_left.emit(0)
	_check("jump clears in main", main.mining.stream.count() == 0)

	# Fly to the dock (placed there) with ore: the station takes it and one note says what.
	var p := main.player
	p.cargo = {Blocks.IRON: 43.0, Blocks.CRYSTAL: 15.0}
	p.update_mass()
	var notes: Array[String] = []
	main.events.notify.connect(func(text: String, _l: int, _a: String) -> void:
		if text.begins_with("Unloaded"):
			notes.append(text))
	p.global_position = main.station.com_world() + Vector3(0, 30, 30)
	p.linear_velocity = Vector3.ZERO
	p.reset_physics_interpolation()
	for i in 60 * 6:
		await physics_frame
		if not notes.is_empty():
			break
	await process_frame
	_check("unloading in main says what, once", notes == ["Unloaded: 43 Iron ore, 15 Crystal ore"], str(notes))
	_check("and lights the panel lines", main.station_panel.lit.size() == 2, str(main.station_panel.lit))
	main.queue_free()
	await process_frame
	await process_frame
	current_scene = null
	Main.boot_state = null
