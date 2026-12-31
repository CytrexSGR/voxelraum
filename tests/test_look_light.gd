extends SceneTree
const TimingCalib := preload("res://tests/timing_calib.gd")
## Light of the look (docs/plan-look.md, lane L): the environment after a jump and the way home, switching the level in both
## directions, the dock light, and the lamps of `LightManager` (window lights follow edits, budget, hysteresis, rebuild cost).
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_look_light.gd

var _failed := 0
var _holder: Node3D
var _cam: Camera3D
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
	Look.boot()
	VoxelBody.async_meshing = false
	_holder = Node3D.new()
	root.add_child(_holder)
	_cam = Camera3D.new()
	_holder.add_child(_cam)
	_cam.current = true
	_test_studio()
	_test_windows()
	_test_budget()
	_test_station_cost()
	_test_settings()
	Look.set_level(Look.Level.PLAIN, self)
	_holder.queue_free()
	await process_frame
	await _test_world()
	VoxelBody.async_meshing = true
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- the environment ---------------------------------------------------------------------

## Every value the rig writes, for comparing one state with another.
func _snapshot(r: LightRig) -> Dictionary:
	var s := {}
	for p in LightRig.ENV_PROPS:
		s["env." + p] = r.env.get(p)
	for p: String in ["fog_enabled", "fog_light_color", "fog_density", "ambient_light_color"]:
		if p != "fog_light_color" and p != "fog_density" or r.env.fog_enabled:
			s["env." + p] = r.env.get(p)
	for i in 7:
		s["env.glow_level%d" % i] = r.env.get_glow_level(i)
	s["sky.radiance_size"] = r.env.sky.radiance_size
	s["sky.process_mode"] = r.env.sky.process_mode
	var sm := r.env.sky.sky_material as ShaderMaterial
	for p: String in ["sun_dir", "sun_color", "nebula_strength", "nebula_color_a", "nebula_color_b", "rig_light", "haze", "rig_lobe_a",
			"rig_lobe_b"]:
		s["sky." + p] = sm.get_shader_parameter(p)
	for l: DirectionalLight3D in [r.sun, r.rim]:
		for p in LightRig.SUN_PROPS:
			s["%s.%s" % [l.name, p]] = l.get(p)
		s[l.name + ".energy"] = l.light_energy
		s[l.name + ".colour"] = l.light_color
		s[l.name + ".basis"] = l.basis
	var lights := 0
	for c in r.get_children():
		if c is DirectionalLight3D and not c.is_queued_for_deletion():
			lights += 1
	s["directional lights"] = lights
	return s


func _difference(a: Dictionary, b: Dictionary) -> String:
	var out := PackedStringArray()
	for k: String in a:
		if not b.has(k) or not _same(a[k], b[k]):
			out.append("%s %s -> %s" % [k, a[k], b.get(k)])
	for k: String in b:
		if not a.has(k):
			out.append("%s only after" % k)
	return ", ".join(out)


func _same(a: Variant, b: Variant) -> bool:
	if typeof(a) != typeof(b):
		return false
	if a is float:
		return is_equal_approx(a as float, b as float)
	if a is Basis:
		return (a as Basis).is_equal_approx(b as Basis)
	if a is Vector3:
		return (a as Vector3).is_equal_approx(b as Vector3)
	if a is Color:
		return (a as Color).is_equal_approx(b as Color)
	return a == b


## The plain look is exactly the values the game had before the rig.
func _plain_values(r: LightRig, shadow_distance: float) -> String:
	var t := Tuning.g()
	var e := r.env
	var want := {
		"ambient source": [e.ambient_light_source, Environment.AMBIENT_SOURCE_COLOR],
		"ambient energy": [e.ambient_light_energy, t.ambient_energy],
		"ambient colour": [e.ambient_light_color, t.ambient_color],
		"tonemap": [e.tonemap_mode, Environment.TONE_MAPPER_ACES],
		"exposure": [e.tonemap_exposure, t.tonemap_exposure],
		"white": [e.tonemap_white, t.tonemap_white],
		"glow": [e.glow_enabled, true],
		"glow intensity": [e.glow_intensity, t.glow_intensity],
		"glow bloom": [e.glow_bloom, t.glow_bloom],
		"glow threshold": [e.glow_hdr_threshold, t.glow_hdr_threshold],
		"ssao": [e.ssao_enabled, false],
		"ssil": [e.ssil_enabled, false],
		"adjustment": [e.adjustment_enabled, false],
		"fog": [e.fog_enabled, false],
		"sun energy": [r.sun.light_energy, t.sun_energy],
		"sun colour": [r.sun.light_color, t.sun_color],
		"sun rotation": [r.sun.rotation_degrees, LightRig.HOME_SUN_DEG],
		"sun size": [r.sun.light_angular_distance, 0.0],
		"sun shadow": [r.sun.shadow_enabled, true],
		"shadow splits": [r.sun.directional_shadow_mode, DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS],
		"shadow distance": [r.sun.directional_shadow_max_distance, shadow_distance],
		"rim energy": [r.rim.light_energy, t.rim_energy],
		"rim colour": [r.rim.light_color, t.rim_color],
		"rim rotation": [r.rim.rotation_degrees, Vector3(25, 140, 0)],
		"sky rig": [(e.sky.sky_material as ShaderMaterial).get_shader_parameter("rig_light"), false],
		"sky nebula": [(e.sky.sky_material as ShaderMaterial).get_shader_parameter("nebula_strength"), null],
	}
	var out := PackedStringArray()
	for k: String in want:
		var pair: Array = want[k]
		var same: bool = _same(pair[0], pair[1]) if typeof(pair[0]) == typeof(pair[1]) else pair[0] == pair[1]
		if pair[0] is Vector3:
			same = (pair[0] as Vector3).distance_to(pair[1] as Vector3) < 1e-3
		if not same:
			out.append("%s is %s, not %s" % [k, pair[0], pair[1]])
	return ", ".join(out)


func _test_studio() -> void:
	Look.set_level(Look.Level.PLAIN, self)
	var r := LightRig.new(600.0)
	_holder.add_child(r)
	_check("inspector rig: plain values", _plain_values(r, 600.0) == "", _plain_values(r, 600.0))
	var plain := _snapshot(r)
	r.set_studio_light(false)
	_check("studio light off (plain)", r.sun.light_energy == 0.0 and r.rim.light_energy == 0.0)
	r.set_studio_light(true)
	_check("studio light back (plain)", _difference(plain, _snapshot(r)) == "", _difference(plain, _snapshot(r)))
	Look.set_level(Look.Level.FULL, self)
	r.apply()
	_check("look: ambient and reflections from the sky", r.env.ambient_light_source == Environment.AMBIENT_SOURCE_SKY
		and r.env.reflected_light_source == Environment.REFLECTION_SOURCE_SKY)
	var lit := r.env.ambient_light_energy
	r.set_studio_light(false)
	_check("studio light off (look) also dims the sky light", r.sun.light_energy == 0.0 and r.rim.light_energy == 0.0
		and r.env.ambient_light_energy < lit * 0.2, "%f of %f" % [r.env.ambient_light_energy, lit])
	r.set_studio_light(true)
	Look.set_level(Look.Level.PLAIN, self)
	r.apply()
	_check("inspector rig: nothing left after FULL", _difference(plain, _snapshot(r)) == "", _difference(plain, _snapshot(r)))
	_holder.remove_child(r)
	r.queue_free()


# --- lamps -------------------------------------------------------------------------------

func _body(g: VoxelGrid) -> VoxelBody:
	var b := VoxelBody.new()
	_holder.add_child(b)
	b.faction = FactionKits.PLAYER
	b.setup(g, 1.0, false)
	return b


func _plate(w: int, h: int, d: int) -> VoxelGrid:
	var g := VoxelGrid.new(w, h, d)
	for z in d:
		for x in w:
			g.set_at(x, 0, z, Blocks.HULL)
	return g


func _manager(b: VoxelBody) -> LightManager:
	var lm := LightManager.new()
	_holder.add_child(lm)
	lm.track(b)
	return lm


func _omnis(lm: LightManager) -> int:
	var n := 0
	for c in lm.get_children():
		if c is OmniLight3D and not c.is_queued_for_deletion():
			n += 1
	return n


func _shadowed(lm: LightManager) -> int:
	var n := 0
	for l in lm.active_lights():
		if l.shadow_enabled:
			n += 1
	return n


## Positions of the lights that are on, rounded, sorted.
func _places(lm: LightManager) -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	for l in lm.active_lights():
		out.append(Vector3i((l.global_position * 10.0).round()))
	out.sort()
	return out


func _test_windows() -> void:
	Look.set_level(Look.Level.FULL, self)
	_cam.global_position = Vector3(0, 8, -12)
	var g := _plate(24, 6, 8)
	var b := _body(g)
	var lm := _manager(b)
	_check("a bare hull has no lamps", lm.candidate_count() == 0, str(lm.candidate_count()))
	var cells: Array[Vector3i] = [Vector3i(2, 1, 3), Vector3i(3, 1, 3)]
	var ids := PackedByteArray([Blocks.GLASS, Blocks.GLASS])
	var none := PackedByteArray([0, 0])
	b.place_cells(cells, ids, none, none)
	_check("placed windows give one light", lm.candidate_count() == 1, str(lm.candidate_count()))
	lm.reassign()
	var lights := lm.active_lights()
	var spec: Array = LightRig.WINDOW_LIGHTS[Blocks.GLASS]
	_check("it has the window colour and range", lights.size() == 1 and lights[0].light_color.is_equal_approx(spec[0] as Color)
		and is_equal_approx(lights[0].omni_range, spec[2] as float), str(lights.size()))
	if lights.size() == 1:
		var at := lights[0].global_position
		var cell := b.world_to_cell(at)
		_check("the light sits outside the glass", b.grid.get_at(cell.x, cell.y, cell.z) == Blocks.AIR
			and at.distance_to(b.cell_center_world(cells[0])) < 3.0, "%s in cell %s" % [at, cell])
		_check("it fades in", lights[0].light_energy == 0.0)
		for i in 30:
			lm._process(0.05)
		_check("to its full energy", is_equal_approx(lights[0].light_energy, spec[1] as float), str(lights[0].light_energy))
	b.remove_cells(cells)
	lm.reassign()
	_check("the window light dies with its window", lm.candidate_count() == 0 and lm.active_lights().is_empty(),
		"%d candidates, %d lights" % [lm.candidate_count(), lm.active_lights().size()])
	b.place_cells(cells, ids, none, none)
	lm.reassign()
	b.damage_sphere(b.cell_center_world(cells[0]), 2.5, 100000.0, 1.0, 1.0)
	b._physics_process(0.016)
	lm.reassign()
	_check("and when the window is shot away", b.grid.count_of(Blocks.GLASS) == 0 and lm.active_lights().is_empty(),
		"%d glass, %d lights" % [b.grid.count_of(Blocks.GLASS), lm.active_lights().size()])
	# a window walled in on all sides shines nowhere
	var buried := _plate(8, 8, 8)
	for z in range(2, 5):
		for y in range(1, 4):
			for x in range(2, 5):
				buried.set_at(x, y, z, Blocks.HULL)
	buried.set_at(3, 2, 3, Blocks.GLASS)
	b.setup(buried, 1.0, false)
	_check("a new grid is read again, a walled in window stays dark", lm.candidate_count() == 0, str(lm.candidate_count()))
	b.setup(_plate(8, 4, 8), 1.0, false)
	var one: Array[Vector3i] = [Vector3i(3, 1, 3)]
	for id: int in LightRig.WINDOW_LIGHTS:
		b.place_cells(one, PackedByteArray([id]), PackedByteArray([0]), PackedByteArray([0]))
		_check("block %d lights up" % id, lm.candidate_count() == 1, str(lm.candidate_count()))
		b.remove_cells(one)
	b.place_cells(one, PackedByteArray([Blocks.GLASS]), PackedByteArray([0]), PackedByteArray([0]))
	lm.reassign()
	Look.set_level(Look.Level.PLAIN, self)
	lm.reassign()
	_check("plain: no window lights and no light left behind", lm.candidate_count() == 0 and lm.active_lights().is_empty()
		and _omnis(lm) == Tuning.g().light_omni_max, "%d candidates, %d omnis" % [lm.candidate_count(), _omnis(lm)])
	Look.set_level(Look.Level.REDUCED, self)
	lm.reassign()
	_check("and back on", lm.active_lights().size() == 1 and _omnis(lm) == LightRig.LIGHT_BUDGET_REDUCED, str(_omnis(lm)))
	_holder.remove_child(lm)
	lm.queue_free()
	_holder.remove_child(b)
	b.queue_free()


## `cols` x `rows` LIGHT blocks `spacing` metres apart: one cluster each.
func _light_deck(cols: int, rows: int, spacing: int) -> VoxelBody:
	var g := _plate(cols * spacing + 2, 3, rows * spacing + 2)
	for r in rows:
		for c in cols:
			g.set_at(1 + c * spacing, 1, 1 + r * spacing, Blocks.LIGHT)
	return _body(g)


func _test_budget() -> void:
	Look.set_level(Look.Level.FULL, self)
	var b := _light_deck(10, 8, 8)
	_cam.global_position = Vector3(-30.3, 6.1, -11.7)
	var lm := _manager(b)
	_check("80 lamps", lm.candidate_count() == 80, str(lm.candidate_count()))
	lm.reassign()
	_check("FULL budget", lm.active_lights().size() == LightRig.LIGHT_BUDGET_FULL and _omnis(lm) == LightRig.LIGHT_BUDGET_FULL,
		"%d lights, %d omnis" % [lm.active_lights().size(), _omnis(lm)])
	_check("FULL: %d of them throw shadows" % LightRig.LIGHT_SHADOWS, _shadowed(lm) == LightRig.LIGHT_SHADOWS, str(_shadowed(lm)))
	var nearest := true
	var lit_max := 0.0
	var shadow_max := 0.0
	for l in lm.active_lights():
		lit_max = maxf(lit_max, l.global_position.distance_to(_cam.global_position))
		if l.shadow_enabled:
			shadow_max = maxf(shadow_max, l.global_position.distance_to(_cam.global_position))
	for l in lm.active_lights():
		nearest = nearest and (l.shadow_enabled or l.global_position.distance_to(_cam.global_position) >= shadow_max - 1e-3)
	_check("the shadows go to the nearest", nearest, "%f of %f" % [shadow_max, lit_max])
	# the camera flies across: never more lights than the budget, and they end up where it is
	_cam.global_position = Vector3(30.0, 6.0, 30.0)
	var most := 0
	for i in 40:
		lm.reassign()
		lm._process(0.05)
		most = maxi(most, lm.active_lights().size())
	var fresh := _manager(b)
	fresh.reassign()
	_check("never more than the budget while moving", most <= LightRig.LIGHT_BUDGET_FULL and _shadowed(lm) <= LightRig.LIGHT_SHADOWS,
		"%d lights, %d shadows" % [most, _shadowed(lm)])
	var same := 0
	var want := _places(fresh)
	for p in _places(lm):
		if want.has(p):
			same += 1
	_check("after the flight the lights are on the lamps near the camera", same >= LightRig.LIGHT_BUDGET_FULL - 6, str(same))
	_holder.remove_child(fresh)
	fresh.queue_free()

	# hysteresis: the first small step that would change a fresh choice leaves the held one alone
	_cam.global_position = Vector3(-30.3, 6.1, -11.7)
	var held := _manager(b)
	held.reassign()
	var before := _places(held)
	var moved := false
	var kept := false
	for i in range(1, 60):
		_cam.global_position += Vector3(0.25, 0.0, 0.1)
		var probe := _manager(b)
		probe.reassign()
		moved = _places(probe) != before
		_holder.remove_child(probe)
		probe.queue_free()
		held.reassign()
		if moved:
			kept = _places(held) == before
			break
	_check("a light keeps its place while another is only just nearer", moved and kept, "moved %s kept %s" % [moved, kept])
	_holder.remove_child(held)
	held.queue_free()

	Look.set_level(Look.Level.REDUCED, self)
	lm.reassign()
	_check("REDUCED budget, no lamp shadows", lm.active_lights().size() == LightRig.LIGHT_BUDGET_REDUCED and _shadowed(lm) == 0
		and _omnis(lm) == LightRig.LIGHT_BUDGET_REDUCED, "%d lights, %d shadows" % [lm.active_lights().size(), _shadowed(lm)])
	Look.set_level(Look.Level.PLAIN, self)
	lm.reassign()
	_check("plain budget", lm.active_lights().size() == Tuning.g().light_omni_max and _shadowed(lm) == 0
		and _omnis(lm) == Tuning.g().light_omni_max, str(_omnis(lm)))
	_cam.global_position = Vector3(2000, 0, 0)
	Look.set_level(Look.Level.FULL, self)
	lm.reassign()
	_check("no lamp burns beyond its reach", lm.active_lights().is_empty(), str(lm.active_lights().size()))
	_holder.remove_child(lm)
	lm.queue_free()
	_holder.remove_child(b)
	b.queue_free()


## The largest station: the rebuild after an edit is spread over frames.
func _test_station_cost() -> void:
	Look.set_level(Look.Level.FULL, self)
	var g := StationComposer.compose(0, "concord", 7, 1)
	var b := _body(g)
	_cam.global_position = b.to_global(Vector3(0, 30, 60))
	var lm := _manager(b)
	var frames := 0
	while frames < 200 and (frames == 0 or lm._scan != null or not lm._dirty.is_empty()):
		lm._process(0.016)
		frames += 1
	var n := lm.candidate_count()
	var times := PackedFloat64Array()
	for i in 20:
		lm.reassign()
		times.append(lm.last_reassign_ms)
	times.sort()
	print("INFO station %d cells: %d candidates, %d frames, longest slice %.3f ms, assign %.3f ms" % [g.count, n, frames,
		lm.max_scan_ms, times[10]])
	_check("a big station has lamps", n > 0)
	_check("a rebuild slice stays about 1 ms", lm.max_scan_ms <= TimingCalib.limit(1.5), str(lm.max_scan_ms))
	_check("an assignment stays under 1 ms", times[10] <= TimingCalib.limit(1.0), str(times[10]))
	_holder.remove_child(lm)
	lm.queue_free()
	_holder.remove_child(b)
	b.queue_free()


# --- in the world ------------------------------------------------------------------------

func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _jump(to: int) -> bool:
	_main.state.jump_cooldown_until = 0.0
	if not _main.jump.start_jump(to):
		print("cannot jump: ", _main.jump.can_jump(to))
		return false
	for i in 2400:
		await physics_frame
		if i > 3 and _main.jump.state == JumpController.State.IDLE:
			break
	return _main.state.current_system == to


func _boot() -> void:
	Tuning.g().jump_tunnel_min_s = 0.3
	Tuning.g().jump_spool_s = 0.4
	Tuning.g().jump_drive_range_ly = 1000.0
	_main = (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(_main)
	await _frames(3)
	var p := _main.player
	p.grid.set_at(p.grid.sx / 2, p.grid.sy - 1, p.grid.sz / 2, Blocks.JUMP_DRIVE)


## The settings file a player (or a crash) may have left behind.
func _test_settings() -> void:
	var path := "user://settings_test.cfg"
	for c: Array in [["[graphics]\nlook=1\n", Look.Level.REDUCED], ["[graphics]\nlook=9\n", Look.Level.FULL], ["[graphics]\nlook=-3\n", Look.Level.PLAIN],
			["[graphics]\nlook=\"full\"\n", Look.Level.FULL], ["[graphics]\nlook=[1]\n", Look.Level.FULL], ["[radar]\non=true\n", Look.Level.FULL],
			["[graphics\nlook=0\n", Look.Level.FULL]]:
		var f := FileAccess.open(path, FileAccess.WRITE)
		f.store_string(c[0] as String)
		f.close()
		var got := Look.stored(path)
		_check("settings %s -> %s" % [(c[0] as String).c_escape(), Look.NAMES[c[1] as int]], got == c[1] as Look.Level, str(got))
	DirAccess.remove_absolute(path)
	_check("no settings file -> Full", Look.stored(path) == Look.Level.FULL)


func _test_world() -> void:
	await _boot()
	var rig := _main.light_rig
	_check("the game has plain values", _plain_values(rig, 350.0) == "", _plain_values(rig, 350.0))
	var plain_home := _snapshot(rig)
	Look.set_level(Look.Level.FULL, self)
	var full_home := _snapshot(rig)
	_check("switched on at run time", rig.env.tonemap_mode == Environment.TONE_MAPPER_AGX and rig.env.ssil_enabled
		and (full_home["directional lights"] as int) == 5, str(full_home["directional lights"]))
	Look.set_level(Look.Level.REDUCED, self)
	_check("reduced: no SSIL, two splits", not rig.env.ssil_enabled and rig.env.ssao_enabled
		and rig.sun.directional_shadow_mode == DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS)
	Look.set_level(Look.Level.PLAIN, self)
	_check("plain again: nothing left behind", _difference(plain_home, _snapshot(rig)) == "",
		_difference(plain_home, _snapshot(rig)))

	Look.set_level(Look.Level.FULL, self)
	_test_dock(rig)

	# to another system and home, with the look and plain
	var gal := _main.state.galaxy
	var other := -1
	for s in gal.systems:
		if s.id != gal.home_id:
			other = s.id
			break
	_main.state.visit(gal.home_id)
	_main.state.visit(other)
	full_home = _snapshot(rig)
	_check("jumped away", await _jump(other))
	var def := SystemContent.describe(gal.get_system(other), gal)
	var sm := rig.env.sky.sky_material as ShaderMaterial
	var own := SystemSky.of(def.info)
	var sun_colour := own["sun_colour"] as Color
	_check("away: the sun and sky of that system", rig.sun.light_color.is_equal_approx(sun_colour)
		and (sm.get_shader_parameter("sun_color") as Color).is_equal_approx(sun_colour)
		and is_equal_approx(sm.get_shader_parameter("nebula_strength") as float, own["nebula"] as float)
		and rig.sun.basis.z.is_equal_approx(sm.get_shader_parameter("sun_dir") as Vector3))
	_check("away: still lit by the sky", rig.env.ambient_light_source == Environment.AMBIENT_SOURCE_SKY
		and is_equal_approx(rig.env.ambient_light_energy, LightRig.AMBIENT_ENERGY))
	var away_look := _snapshot(rig)
	Look.set_level(Look.Level.PLAIN, self)
	_check("away, plain: today's values with that sun", rig.env.ambient_light_source == Environment.AMBIENT_SOURCE_COLOR
		and is_equal_approx(rig.sun.light_energy, Tuning.g().sun_energy) and rig.sun.light_color.is_equal_approx(sun_colour)
		and rig.env.ambient_light_color.is_equal_approx(Tuning.g().ambient_color.lerp(def.sky_tint, 0.3)))
	Look.set_level(Look.Level.FULL, self)
	_check("away: the same picture after switching off and on", _difference(away_look, _snapshot(rig)) == "",
		_difference(away_look, _snapshot(rig)))
	_check("jumped home", await _jump(gal.home_id))
	_check("home again: exactly the home light", _difference(full_home, _snapshot(rig)) == "",
		_difference(full_home, _snapshot(rig)))
	Look.set_level(Look.Level.PLAIN, self)
	_check("home again, plain: exactly the plain light", _difference(plain_home, _snapshot(rig)) == "",
		_difference(plain_home, _snapshot(rig)))
	_main.queue_free()
	await process_frame


func _test_dock(rig: LightRig) -> void:
	var ambient := rig.env.ambient_light_energy
	var sun := rig.sun.light_energy
	_main.build.active = true
	rig._process(LightRig.DOCK_FADE * 0.5)
	_check("the dock light fades in", is_equal_approx(rig.dock, 0.5) and rig.env.ambient_light_energy > ambient, str(rig.dock))
	rig._process(LightRig.DOCK_FADE)
	_check("to more fill and less sun", rig.dock == 1.0 and rig.env.ambient_light_energy > ambient and rig.sun.light_energy < sun
		and _lit_extras(rig) == 3, "%d lights" % _lit_extras(rig))
	_main.build.active = false
	rig._process(LightRig.DOCK_FADE * 0.5)
	_check("and out again", is_equal_approx(rig.dock, 0.5), str(rig.dock))
	rig._process(LightRig.DOCK_FADE)
	_check("leaving nothing on", rig.dock == 0.0 and is_equal_approx(rig.env.ambient_light_energy, ambient)
		and is_equal_approx(rig.sun.light_energy, sun) and _lit_extras(rig) == 1, "%d lights" % _lit_extras(rig))


## Lights of the rig beside sun and rim that shine.
func _lit_extras(rig: LightRig) -> int:
	var n := 0
	for c in rig.get_children():
		var l := c as DirectionalLight3D
		if l != null and l != rig.sun and l != rig.rim and l.visible and l.light_energy > 0.0 and not l.is_queued_for_deletion():
			n += 1
	return n
