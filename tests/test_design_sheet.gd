extends SceneTree
## DesignSheet.measure and the sheet panel of the blueprint library (docs/plan-builder-1.md, P3a).
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_design_sheet.gd
##
## Expected values are hand-computed, not read from the code under test: block counts per id come from the
## showcase blueprint files (data/blueprints/*.vxbp, counted cell by cell once), the arithmetic is done from the
## tables in src/voxel/blocks.gd (density, hit points), src/voxel/modules.gd (POWER: THRUSTER_M 6, CARGO_M 12),
## data/tuning.tres defaults (thrust 120 N per thruster unit, cargo 10 per unit, turret_dps 130, combat_dps 200)
## and the voxel size 0.5 m (the files do not record one). The ship grid Blueprints.player() is cross-checked
## against the grid's own mass and hit point accounts.

var _failed := 0


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _near(a: float, b: float, rel := 1e-6) -> bool:
	return absf(a - b) <= absf(b) * rel + 1e-9


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	await process_frame
	VoxelBody.async_meshing = false
	_test_showcase_clips()
	_test_player_grid()
	_test_shield_stack()
	_test_edges()
	_test_speed()
	await _test_dialog()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _clip(name: String) -> VoxelClip:
	return BlueprintStore.load_clip("res://data/blueprints/%s.vxbp" % name)


## One showcase: every number below was worked out by hand (see the header).
func _showcase(name: String, e: Dictionary) -> void:
	var clip := _clip(name)
	_check(name + ": file loads", clip != null)
	if clip == null:
		return
	var s := DesignSheet.measure(clip)
	_check(name + ": blocks", (s["blocks"] as int) == (e["blocks"] as int), str(s["blocks"]))
	_check(name + ": dimensions (cells)", (s["size_cells"] as Vector3i) == (e["cells"] as Vector3i), str(s["size_cells"]))
	var m := (e["cells"] as Vector3i)
	_check(name + ": dimensions (m, 0.5 m voxel assumed)", (s["size_m"] as Vector3).is_equal_approx(Vector3(m) * 0.5) and not (s["voxel_size_known"] as bool), str(s["size_m"]))
	_check(name + ": cargo units exact", (s["cargo_units"] as int) == (e["cargo_units"] as int), str(s["cargo_units"]))
	_check(name + ": cargo exact", _near(s["cargo"] as float, e["cargo"] as float), str(s["cargo"]))
	_check(name + ": hull HP within 1 %", _near(s["hp"] as float, e["hp"] as float, 0.01), "%s vs %s" % [s["hp"], e["hp"]])
	_check(name + ": hull HP exact", _near(s["hp"] as float, e["hp"] as float), str(s["hp"]))
	_check(name + ": mass", _near(s["mass"] as float, e["mass"] as float), str(s["mass"]))
	_check(name + ": thruster units", (s["thruster_units"] as int) == (e["thr"] as int), str(s["thruster_units"]))
	_check(name + ": thrust", _near(s["thrust"] as float, e["thrust"] as float), str(s["thrust"]))
	_check(name + ": thrust per mass", _near(s["accel"] as float, e["accel"] as float), str(s["accel"]))
	var t := s["turrets"] as Dictionary
	_check(name + ": turrets by size", (t["s"] as int) == (e["ts"] as int) and (t["m"] as int) == (e["tm"] as int) and (t["l"] as int) == 0 and (t["total"] as int) == (e["ts"] as int) + (e["tm"] as int), str(t))
	_check(name + ": weapon dps", _near(t["dps"] as float, e["dps"] as float), str(t["dps"]))
	var sh := s["shields"] as Dictionary
	_check(name + ": no shield", (sh["generators"] as int) == 0 and (sh["capacity"] as float) == 0.0, str(sh))
	_check(name + ": modules", (s["modules"] as Dictionary) == (e["modules"] as Dictionary), str(s["modules"]))
	_check(name + ": no core in a clip", (s["cores"] as int) == 0)


func _test_showcase_clips() -> void:
	# frigate: 1708 cells in 15x17x41. HP 95887 = 507 HULL x 30 + 723 ARMOR x 85 + 53 ACCENT x 30 + 35 GLASS x 14
	#   + 2 TURRET x 70 + 6 LASER_M x 110 + 3 THRUSTER_M x 40 + 2 CARGO_M x 22 + 16 TURRET_BASE x 70
	#   + 24 THRUSTER_RING x 40 + 34 CARGO_SHELL x 22 + 2 LIGHT x 14 + 294 PLATE x 45 + 2 GIRDER x 20
	#   + 3 ANTENNA x 8 + 2 PANEL x 14.
	#   Mass 551.2875 t = 4410.3 density x 0.125 m^3. Thruster units 3 x 6 = 18 (2160 N), cargo units 2 x 12 = 24 (240).
	#   Weapons: 6 LASER_M (S, 200) + 2 TURRET (M, 130) = 1460 dmg/s.
	_showcase("frigate", {"blocks": 1708, "cells": Vector3i(15, 17, 41), "cargo_units": 24, "cargo": 240.0, "hp": 95887.0,
		"mass": 551.2875, "thr": 18, "thrust": 2160.0, "accel": 2160.0 / 551.2875, "ts": 6, "tm": 2, "dps": 1460.0,
		"modules": {Blocks.TURRET: 2, Blocks.LASER_M: 6, Blocks.THRUSTER_M: 3, Blocks.CARGO_M: 2}})
	# scout: 456 cells in 11x8x23, HP 15610, mass 119.6875 t, 2 THRUSTER_M = 12 units = 1440 N, no cargo,
	#   2 LASER_M + 1 TURRET = 530 dmg/s.
	_showcase("scout", {"blocks": 456, "cells": Vector3i(11, 8, 23), "cargo_units": 0, "cargo": 0.0, "hp": 15610.0,
		"mass": 119.6875, "thr": 12, "thrust": 1440.0, "accel": 1440.0 / 119.6875, "ts": 2, "tm": 1, "dps": 530.0,
		"modules": {Blocks.TURRET: 1, Blocks.LASER_M: 2, Blocks.THRUSTER_M: 2}})
	# pylon_battery: a station part, 1245 cells in 21x16x21, HP 61340, mass 351.1375 t, no thrusters (accel 0),
	#   16 TURRET = 2080 dmg/s, one refinery.
	_showcase("pylon_battery", {"blocks": 1245, "cells": Vector3i(21, 16, 21), "cargo_units": 0, "cargo": 0.0, "hp": 61340.0,
		"mass": 351.1375, "thr": 0, "thrust": 0.0, "accel": 0.0, "ts": 0, "tm": 16, "dps": 2080.0,
		"modules": {Blocks.REFINERY: 1, Blocks.TURRET: 16}})


## The player ship, as a live grid: 1295 cells, 23x7x36 (y 1..7), mass 2602.6 density x 0.125 = 325.325 t,
## HP 43741, 46 THRUSTER cells = 5520 N, 45 CARGO cells = 90, 2 LASER = 400 dmg/s, one SHIELD_M = 2000 / 80 per s.
func _test_player_grid() -> void:
	var bp := Blueprints.player()
	var g := bp["grid"] as VoxelGrid
	var s := DesignSheet.measure_grid(g, bp["voxel_size"] as float)
	_check("player: blocks", (s["blocks"] as int) == 1295, str(s["blocks"]))
	_check("player: dimensions", (s["size_cells"] as Vector3i) == Vector3i(23, 7, 36) and (s["size_m"] as Vector3).is_equal_approx(Vector3(11.5, 3.5, 18.0)), str(s["size_cells"]))
	_check("player: voxel size known", (s["voxel_size_known"] as bool) and _near(s["voxel_size"] as float, 0.5))
	_check("player: hull HP", _near(s["hp"] as float, 43741.0), str(s["hp"]))
	_check("player: HP equals the grid's own sum", _near(s["hp"] as float, _hp_sum(g)), "%s vs %s" % [s["hp"], _hp_sum(g)])
	_check("player: mass", _near(s["mass"] as float, 325.325), str(s["mass"]))
	_check("player: mass equals the grid's own account", _near(s["mass"] as float, g.m * 0.125), "%s vs %s" % [s["mass"], g.m * 0.125])
	_check("player: thrust 46 x 120 N", (s["thruster_units"] as int) == 46 and _near(s["thrust"] as float, 5520.0), str(s["thrust"]))
	_check("player: thrust per mass", _near(s["accel"] as float, 5520.0 / 325.325), str(s["accel"]))
	_check("player: cargo 45 units, 450", (s["cargo_units"] as int) == 45 and _near(s["cargo"] as float, 450.0), str(s["cargo"]))
	_check("player: 2 lasers, 400 dmg/s", ((s["turrets"] as Dictionary)["s"] as int) == 2 and _near((s["turrets"] as Dictionary)["dps"] as float, 400.0), str(s["turrets"]))
	var sh := s["shields"] as Dictionary
	_check("player: one medium shield 2000 / 80", (sh["generators"] as int) == 1 and _near(sh["capacity"] as float, 2000.0) and _near(sh["regen"] as float, 80.0), str(sh))
	_check("player: 12 core cells", (s["cores"] as int) == 12, str(s["cores"]))
	_check("player: modules are the shield, the legacy cells are cells not modules", (s["modules"] as Dictionary).has(Blocks.SHIELD_M), str(s["modules"]))
	# The ship's own stats agree on what a thruster unit and a cargo unit are.
	_check("player: thruster units as Modules.units", (s["thruster_units"] as int) == Modules.units(g, Blocks.THRUSTER))
	_check("player: cargo units as Modules.units", (s["cargo_units"] as int) == Modules.units(g, Blocks.CARGO))


func _hp_sum(g: VoxelGrid) -> float:
	var total := 0.0
	for z in g.sz:
		for y in g.sy:
			for x in g.sx:
				if g.get_at(x, y, z) != 0:
					total += g.hp[g.index(x, y, z)]
	return total


## Four medium generators: 4 x 2000 x 4^-0.5 = 4000 capacity and 4 x 80 x 0.5 = 160 per second (ShieldSystem rule).
## One large generator: 4000 and 250.
func _test_shield_stack() -> void:
	var g := VoxelGrid.new(20, 6, 6)
	for k in 4:
		_check("shield stamp %d" % k, Modules.stamp(g, Vector3i(1 + k * 4, 1, 1), Blocks.SHIELD_M, 0))
	var s := DesignSheet.measure_grid(g, 0.5)
	var sh := s["shields"] as Dictionary
	_check("four generators: capacity 4000, regen 160", (sh["generators"] as int) == 4 and _near(sh["capacity"] as float, 4000.0) and _near(sh["regen"] as float, 160.0), str(sh))
	_check("four generators are four modules", ((s["modules"] as Dictionary)[Blocks.SHIELD_M] as int) == 4, str(s["modules"]))
	var one_l := VoxelGrid.new(8, 8, 8)
	Modules.stamp(one_l, Vector3i(2, 1, 2), Blocks.SHIELD_L, 0)
	var sl := DesignSheet.measure_grid(one_l, 0.5)["shields"] as Dictionary
	_check("one large generator: 4000 / 250", _near(sl["capacity"] as float, 4000.0) and _near(sl["regen"] as float, 250.0), str(sl))


func _test_edges() -> void:
	_check("null clip gives an empty sheet", DesignSheet.measure(null).is_empty())
	_check("null grid gives an empty sheet", DesignSheet.measure_grid(null, 0.5).is_empty())
	var blank := VoxelClip.from_region(VoxelGrid.new(4, 4, 4), Vector3i.ZERO, Vector3i(3, 3, 3))
	var s := DesignSheet.measure(blank)
	_check("empty clip: no blocks, no box, no lines", (s["blocks"] as int) == 0 and (s["size_cells"] as Vector3i) == Vector3i.ZERO and DesignSheet.lines(s).is_empty(), str(s))
	_check("empty clip: zero mass does not divide by zero", is_finite(s["accel"] as float) and (s["accel"] as float) == 0.0)
	var clip := _clip("frigate")
	clip.voxel_size = 1.0
	var big := DesignSheet.measure(clip)
	_check("a clip that names its voxel size is used", (big["voxel_size_known"] as bool) and _near(big["mass"] as float, 551.2875 * 8.0) and _near((big["size_m"] as Vector3).x, 15.0), str(big["mass"]))
	var text := "\n".join(DesignSheet.lines(DesignSheet.measure(_clip("scout"))))
	_check("lines name size, HP, thrust, weapons", text.contains("456 blocks") and text.contains("15610 HP") and text.contains("1440 N") and text.contains("3 (S 2, M 1, L 0)"), text)


## Plan: under 20 ms for 3000 blocks. Best of five (a busy machine adds noise, the work itself does not change).
func _test_speed() -> void:
	var g := VoxelGrid.new(15, 15, 14)
	var ids: Array[int] = [Blocks.HULL, Blocks.ARMOR, Blocks.PLATE, Blocks.CARGO, Blocks.ACCENT]
	var k := 0
	for z in 14:
		for y in 15:
			for x in 15:
				g.set_at(x, y, z, ids[k % ids.size()])
				k += 1
	var clip := VoxelClip.from_region(g, Vector3i.ZERO, Vector3i(14, 14, 13))
	var n := clip.count()
	_check("speed: the test design has about 3000 blocks", n >= 3000 and n <= 3300, str(n))
	var best := 1e9
	for r in 5:
		var t0 := Time.get_ticks_usec()
		DesignSheet.measure(clip)
		best = minf(best, float(Time.get_ticks_usec() - t0) / 1000.0)
	print("MEASURE design sheet of %d blocks: best of 5 = %.2f ms" % [n, best])
	_check("speed: %d blocks under 20 ms" % n, best < 20.0, "%.2f ms" % best)
	var frig := _clip("frigate")
	var t1 := Time.get_ticks_usec()
	DesignSheet.measure(frig)
	print("MEASURE design sheet of frigate (%d blocks, %d cells box): %.2f ms" % [frig.count(), frig.ids.size(), float(Time.get_ticks_usec() - t1) / 1000.0])


func _test_dialog() -> void:
	var dir := ProjectSettings.globalize_path("user://") + "test_design_sheet_%d/" % Time.get_ticks_usec()
	DirAccess.make_dir_recursive_absolute(dir + "examples/")
	DirAccess.copy_absolute(ProjectSettings.globalize_path("res://data/blueprints/scout.vxbp"), dir + "examples/scout.vxbp")
	BlueprintStore.dir_override = dir
	InputSetup.install()
	var holder := Node.new()
	root.add_child(holder)
	var build := BuildMode.new()
	holder.add_child(build)
	var body := VoxelBody.new()
	holder.add_child(body)
	var g := VoxelGrid.new(6, 4, 6)
	g.set_at(1, 1, 1, Blocks.S_HULL)
	body.setup(g, 1.0, false)
	build.target = body
	var dlg := BlueprintDialog.new()
	dlg.build = build
	holder.add_child(dlg)
	await process_frame
	dlg.open()
	_check("dialog: nothing selected, no sheet", dlg.selected_sheet_text() == "")
	var path := dir + "examples/scout.vxbp"
	dlg.select_path(path)
	var text := dlg.selected_sheet_text()
	_check("dialog: the selected blueprint shows its sheet", text.contains("456 blocks") and text.contains("11x8x23") and text.contains("15610 HP"), text)
	var label := _find_label(dlg, "456 blocks")
	_check("dialog: the sheet is on screen in a label", label != null and label.text == text)
	dlg.select_path("")
	_check("dialog: clearing the selection clears the sheet", dlg.selected_sheet_text() == "" and _find_label(dlg, "456 blocks") == null)
	dlg.close()
	holder.queue_free()
	BlueprintStore.dir_override = ""
	DirAccess.remove_absolute(dir + "examples/scout.vxbp")
	DirAccess.remove_absolute(dir + "examples")
	DirAccess.remove_absolute(dir)


func _find_label(n: Node, needle: String) -> Label:
	if n is Label and (n as Label).text.contains(needle):
		return n as Label
	for c in n.get_children():
		var f := _find_label(c, needle)
		if f != null:
			return f
	return null
