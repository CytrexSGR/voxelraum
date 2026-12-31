extends SceneTree

const TimingCalib := preload("res://tests/timing_calib.gd")
var failed := 0


func check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		failed += 1
		print("FAIL ", name, ": ", reason)


## Number of cells reached by a flood fill from the first filled cell.
func connected_count(g: VoxelGrid) -> int:
	var start := -1
	for i in g.cells.size():
		if g.cells[i] != 0:
			start = i
			break
	if start < 0:
		return 0
	var seen := PackedByteArray()
	seen.resize(g.cells.size())
	var q := PackedInt32Array([start])
	seen[start] = 1
	var h := 0
	while h < q.size():
		var i := q[h]
		h += 1
		for o in g.nb:
			var j := i + o
			if g.cells[j] != 0 and seen[j] == 0:
				seen[j] = 1
				q.append(j)
	return q.size()


func symmetric(g: VoxelGrid) -> bool:
	for z in g.sz:
		for y in g.sy:
			for x in g.sx:
				if g.get_at(x, y, z) != g.get_at(g.sx - 1 - x, y, z):
					return false
	return true


## Laser needs a free line of sight towards -Z in its x,y column.
func laser_lines_free(g: VoxelGrid) -> bool:
	for z in g.sz:
		for y in g.sy:
			for x in g.sx:
				if g.get_at(x, y, z) == Blocks.LASER:
					for zz in z:
						if g.get_at(x, y, zz) != Blocks.AIR:
							return false
	return true


func check_ship(name: String, bp: Dictionary, lo: int, hi: int, thr_lo: int, thr_hi: int) -> void:
	var g: VoxelGrid = bp["grid"]
	check(name + " voxel_size", is_equal_approx(bp["voxel_size"] as float, 0.5))
	check(name + " filled count", g.count >= lo and g.count <= hi, "%d not in %d..%d" % [g.count, lo, hi])
	check(name + " symmetric", symmetric(g))
	check(name + " one body", connected_count(g) == g.count, "%d of %d reached" % [connected_count(g), g.count])
	check(name + " core 12", g.count_of(Blocks.CORE) == 12, str(g.count_of(Blocks.CORE)))
	check(name + " lasers >= 2", g.count_of(Blocks.LASER) >= 2, str(g.count_of(Blocks.LASER)))
	var th := g.count_of(Blocks.THRUSTER)
	check(name + " thrusters", th >= thr_lo and th <= thr_hi, "%d not in %d..%d" % [th, thr_lo, thr_hi])
	check(name + " laser line of sight", laser_lines_free(g))
	var c: Vector3 = bp["cockpit"]
	var cx := floori(c.x)
	var cy := floori(c.y)
	var cz := floori(c.z)
	check(name + " cockpit is air", g.get_at(cx, cy, cz) == Blocks.AIR and c.y < g.sy)
	var counts := {}
	for i in Blocks.COUNT:
		if i > 0 and g.count_of(i) > 0:
			counts[Blocks.NAME[i] + "#" + str(i)] = g.count_of(i)
	print("INFO ", name, " ", g.sx, "x", g.sy, "x", g.sz, " ", counts)


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	var player := Blueprints.player()
	check_ship("player", player, 900, 1300, 40, 60)
	var pg: VoxelGrid = player["grid"]
	check("player cargo ~45", pg.count_of(Blocks.CARGO) >= 40 and pg.count_of(Blocks.CARGO) <= 50)
	check("player size", pg.sx == 23 and pg.sy == 9 and pg.sz == 36)
	var pirate := Blueprints.pirate()
	check_ship("pirate", pirate, 700, 1400, 30, 45)
	var rg: VoxelGrid = pirate["grid"]
	check("pirate size", rg.sx == 25 and rg.sy == 9 and rg.sz == 30)
	check("pirate lasers at tips", rg.get_at(3, 3, 0) == Blocks.LASER and rg.get_at(21, 4, 0) == Blocks.LASER)

	for s: int in [1, 7, 12345]:
		var t0 := Time.get_ticks_usec()
		var a := AsteroidGen.make(20, s)
		var ms := (Time.get_ticks_usec() - t0) / 1000.0
		var iron := float(a.count_of(Blocks.IRON)) / a.count
		var cry := float(a.count_of(Blocks.CRYSTAL)) / a.count
		print("INFO asteroid seed %d: %d cells, iron %.3f crystal %.3f, %.0f ms" % [s, a.count, iron, cry, ms])
		check("asteroid %d time < 1500 ms" % s, ms < TimingCalib.limit(1500.0), "%.0f ms (limit %.0f)" % [ms, TimingCalib.limit(1500.0)])
		check("asteroid %d connected" % s, connected_count(a) == a.count)
		check("asteroid %d iron 8-14%%" % s, iron >= 0.08 and iron <= 0.14, "%.3f" % iron)
		check("asteroid %d crystal 1-3%%" % s, cry >= 0.01 and cry <= 0.03, "%.3f" % cry)
		check("asteroid %d size" % s, a.sx == 43 and a.count > 15000)
	var small := AsteroidGen.make(5, 3)
	check("asteroid radius 5 connected", small.count > 50 and connected_count(small) == small.count)

	InputSetup.install()
	InputSetup.install()
	var actions := ["thrust_forward", "thrust_back", "strafe_left", "strafe_right", "thrust_up", "thrust_down",
		"roll_left", "roll_right", "boost", "brake", "fire", "toggle_mode", "toggle_view", "free_look", "zoom_in",
		"zoom_out", "aim_left", "aim_right", "aim_up", "aim_down", "restart", "help", "debug_info", "fullscreen", "pause"]
	var ok := true
	for a: String in actions:
		if not InputMap.has_action(a) or InputMap.action_get_events(a).is_empty():
			ok = false
	check("input actions installed", ok)
	check("input no duplicates after reinstall", InputMap.action_get_events("fire").size() == 2)
	check("input deadzone", is_equal_approx(InputMap.action_get_deadzone("thrust_forward"), 0.2))

	Sfx.sound_dir = "user://no_sound_files/"   # the synthesis budget: every sound computed
	var sfx := Sfx.new()
	var t1 := Time.get_ticks_usec()
	root.add_child(sfx)
	await process_frame
	var synth_ms := (Time.get_ticks_usec() - t1) / 1000.0
	print("INFO sfx synthesis %.0f ms" % synth_ms)
	check("sfx synthesis < 400 ms", synth_ms < TimingCalib.limit(400.0), "%.0f ms" % synth_ms)
	var names := ["engine", "laser_mining", "laser_combat", "break", "hit", "switch", "explode", "ore"]
	var have := true
	for n: String in names:
		if not sfx.streams.has(n):
			have = false
	check("sfx has all sounds", have)
	check("sfx loops loop", (sfx.streams["engine"] as AudioStreamWAV).loop_mode == AudioStreamWAV.LOOP_FORWARD)
	sfx.play("hit")
	sfx.play_at("break", Vector3(1, 2, 3))
	sfx.set_loop("engine", 0.5, 1.2)
	check("sfx calls run", true)

	var fx := Fx.new()
	root.add_child(fx)
	await process_frame
	fx.burst(Vector3(0, 1, 2), Color.ORANGE, 12, 5.0)
	var cam := Camera3D.new()
	root.add_child(cam)
	fx.make_dust(cam)
	var beam := Fx.make_beam()
	fx.add_child(beam)
	Fx.place_beam(beam, Vector3(0, 0, 0), Vector3(0, 0, -10), 0.2)
	var bz := beam.global_transform
	check("beam spans from..to", bz.origin.is_equal_approx(Vector3(0, 0, -5)) and is_equal_approx(bz.basis.get_scale().z, 10.0))
	check("fx instantiates", fx.get_child_count() >= Fx.POOL)

	var sky := load("res://src/world/sky.gdshader")
	check("sky shader loads", sky is Shader and (sky as Shader).code.contains("shader_type sky"))

	await process_frame
	await process_frame
	sfx.free()
	fx.free()
	cam.free()
	await process_frame
	quit(1 if failed > 0 else 0)
