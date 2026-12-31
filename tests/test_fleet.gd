extends SceneTree
const TimingCalib := preload("res://tests/timing_calib.gd")
## Fleet (docs/plan-world-1.md, P7, acceptance A10/A11/A13): library import with reasons, role mapping, the
## fitter on synthetic hulls, the procedural generator for every class x faction (shape, determinism, time),
## blueprint preference, NpcPilot trade run, traffic cap and reaction to hits.
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_fleet.gd

const FACTION_IDS: Array[String] = ["shipwrights", "cranefolk", "salvagers", "lumen", "pirates"]

var _failed := 0
var _holder: Holder
var _tmp := ""


class Holder extends Node3D:
	var player: Ship


class FakeSpace extends SystemSpace:
	pass


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	await process_frame
	_run()


func _run() -> void:
	VoxelBody.async_meshing = false
	_holder = Holder.new()
	root.add_child(_holder)
	_tmp = ProjectSettings.globalize_path("user://test_fleet_%d" % Time.get_ticks_msec())
	DirAccess.make_dir_recursive_absolute(_tmp)
	Fleet.warm_up()
	_test_import()
	_test_roles()
	_test_fitter()
	_test_gen()
	_test_gen_time()
	_test_blueprint_preference()
	_test_worker_cache()
	_test_spawn()
	await _test_pilot()
	await _test_pilot_physics()
	await _test_traffic()
	await _test_traffic_hop()
	_holder.queue_free()
	VoxelBody.async_meshing = true
	FleetLibrary.dir_override = ""
	FleetLibrary.reset()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers ----------------------------------------------------------------------------

static func _role_name(id: int) -> String:
	match id:
		Blocks.ARMOR:
			return "armor"
		Blocks.ACCENT:
			return "accent"
		Blocks.LIGHT:
			return "glow"
		Blocks.GLASS:
			return "window"
	return "hull"


static func _to_dict(g: VoxelGrid) -> Dictionary:
	var cells: Array = []
	for z in g.sz:
		for y in g.sy:
			for x in g.sx:
				var id := g.get_at(x, y, z)
				if id != 0:
					cells.append([x, y, z, _role_name(id)])
	return {"size": [g.sx, g.sy, g.sz], "cells": cells}


func _write_json(dir: String, stem: String, d: Dictionary) -> void:
	var f := FileAccess.open("%s/%s.json" % [dir, stem], FileAccess.WRITE)
	f.store_string(JSON.stringify(d))
	f.close()


static func _components(g: VoxelGrid) -> int:
	var seen := PackedByteArray()
	seen.resize(g.cells.size())
	var parts := 0
	for s in g.cells.size():
		if g.cells[s] == 0 or seen[s] != 0:
			continue
		parts += 1
		var q := PackedInt32Array([s])
		seen[s] = 1
		var head := 0
		while head < q.size():
			var i := q[head]
			head += 1
			for o in g.nb:
				var j := i + o
				if g.cells[j] != 0 and seen[j] == 0:
					seen[j] = 1
					q.append(j)
	return parts


## A closed hollow hull of the given shape: "box", "wedge" (narrow bow) or "tube" (open ends).
static func _synth(shape: String, cls: ShipClassDef) -> VoxelGrid:
	var l := int(roundf(cls.length_mid_m() / cls.voxel_size))
	var w := maxi(13, (l / 4) | 1)
	var h := maxi(10, l / 6)
	var g := VoxelGrid.new(w, h, l)
	var cx := (w - 1) / 2
	for z in l:
		var f := float(z) / float(l - 1)
		var hw := cx if shape != "wedge" else int(roundf(lerpf(float(cx) * 0.3, float(cx), minf(f * 1.6, 1.0))))
		for y in h:
			for x in range(cx - hw, cx + hw + 1):
				var edge := x == cx - hw or x == cx + hw or y == 0 or y == h - 1
				if shape != "tube":
					edge = edge or z == 0 or z == l - 1
				if edge:
					g.set_at(x, y, z, Blocks.HULL)
	return g


# --- import -------------------------------------------------------------------------------

func _import(src: String, dst: String) -> String:
	var out: Array = []
	var script := ProjectSettings.globalize_path("res://tools/import_fleet.py")
	OS.execute("python3", [script, src, "--dst", dst], out, true)
	return "".join(PackedStringArray(out as Array[String])) if not out.is_empty() else ""


func _test_import() -> void:
	var src := _tmp + "/src"
	var dst := _tmp + "/dst"
	DirAccess.make_dir_recursive_absolute(src)
	var frigate := ShipClasses.get_def("frigate")
	var hull := ShipGen.make(frigate, "shipwrights", 3)
	_write_json(src, "shipwrights_frigate", _to_dict(hull))
	var bad_role := _to_dict(hull)
	(bad_role["cells"] as Array).append([0, 0, 0, "bogus"])
	_write_json(src, "cranefolk_frigate", bad_role)
	var split := _to_dict(hull)
	split["size"] = [hull.sx + 30, hull.sy, hull.sz]
	for z in 6:
		for y in 6:
			for x in 6:
				(split["cells"] as Array).append([hull.sx + 10 + x, y, z + 10, "hull"])
	_write_json(src, "salvagers_frigate", split)
	var full: Array = []
	for z in hull.sz:
		for y in hull.sy:
			for x in hull.sx:
				full.append([x, y, z, "hull"])
	_write_json(src, "lumen_frigate", {"size": [hull.sx, hull.sy, hull.sz], "cells": full})
	var fighter_hull := ShipGen.make(ShipClasses.get_def("fighter"), "pirates", 3)
	_write_json(src, "pirates_frigate", _to_dict(fighter_hull))
	var report := _import(src, dst)
	var idx_text := FileAccess.get_file_as_string(dst + "/index.json")
	var idx := JSON.parse_string(idx_text) as Array
	var names: Array[String] = []
	for e: Variant in idx:
		names.append((e as Dictionary).get("file", "") as String)
	_check("import accepts the valid synthetic frigate", names == ["shipwrights_frigate.json"],
		"index %s / report %s" % [names, report])
	_check("import rejects unknown role with reason", report.contains("cranefolk_frigate.json") and report.contains("unknown role"), report)
	_check("import rejects disconnected parts with reason", report.contains("disconnected"), report)
	_check("import rejects oversize with reason", report.contains("oversize"), report)
	_check("import rejects wrong length with reason", report.contains("wrong length"), report)
	_check("import copies only the valid file", FileAccess.file_exists(dst + "/shipwrights_frigate.json")
		and not FileAccess.file_exists(dst + "/lumen_frigate.json"))
	# The shipped library: the two keeps are there and load.
	FleetLibrary.dir_override = ""
	FleetLibrary.reset()
	var cr := FleetLibrary.entries("cruiser", "pirates")
	_check("library has the pirates cruiser first", not cr.is_empty() and (cr[0]["file"] as String) == "pirates_cruiser.json")
	var lg := FleetLibrary.load_grid(cr[0]) if not cr.is_empty() else null
	_check("library grid loads, cells match the index", lg != null and lg.count == (cr[0]["cells"] as int),
		"%s" % [lg.count if lg != null else -1])
	var shared := FleetLibrary.load_grid(cr[0]) if not cr.is_empty() else null
	_check("load_grid hands out copies", lg != null and shared != null and lg != shared and lg.cells == shared.cells)


# --- roles ---------------------------------------------------------------------------------

func _test_roles() -> void:
	var want := {"hull": Blocks.HULL, "armor": Blocks.ARMOR, "accent": Blocks.ACCENT, "glow": Blocks.LIGHT,
		"window": Blocks.GLASS, "engine": Blocks.ARMOR}
	var ok := true
	for k: String in want:
		ok = ok and FleetLibrary.block_of_role(k) == (want[k] as int)
	_check("role names map to blocks", ok)
	var by_name := true
	for k: String in Roles.ROLE_BY_NAME:
		by_name = by_name and FleetLibrary.block_of_role(Roles.ROLE_BY_NAME[k] as int) == FleetLibrary.block_of_role(k)
	_check("role indices map like their names", by_name)


# --- fitter ---------------------------------------------------------------------------------

func _mirror_ok(g: VoxelGrid, id: int) -> bool:
	for i in Modules.anchors(g, id):
		var c := g.coords(i)
		var mx := g.sx - 1 - c.x
		if mx == c.x:
			continue
		var found := false
		for j in Modules.anchors(g, id):
			var d := g.coords(j)
			if d == Vector3i(mx, c.y, c.z):
				found = true
				break
		if not found:
			return false
	return true


func _test_fitter() -> void:
	var bad := PackedStringArray()
	for cls in ShipClasses.all():
		for shape: String in ["box", "wedge", "tube"]:
			var hull := _synth(shape, cls)
			var r := ShipFitter.fit(hull, cls, 5)
			var g := r["grid"] as VoxelGrid
			var report := r["report"] as Array
			var tag := "%s/%s" % [cls.id, shape]
			if g.count_of(Blocks.CORE) < 1:
				bad.append(tag + " no core")
				continue
			var start := g.first_of(Blocks.CORE)
			var seen := ShipFitter._flood_solid(g, PackedInt32Array([start]))
			var floating := 0
			for i in g.cells.size():
				if g.cells[i] != 0 and seen[i] == 0:
					floating += 1
			if floating > 0:
				bad.append("%s %d cells not connected to the core" % [tag, floating])
			var rep_text := " ".join(PackedStringArray(report as Array[String]))
			if Modules.units(g, Blocks.THRUSTER) < cls.thruster_units_min and not rep_text.contains("thrusters"):
				bad.append(tag + " thruster shortfall without report")
			if g.count_of(Blocks.TURRET) < cls.turrets and not rep_text.contains("turrets"):
				bad.append(tag + " turret shortfall without report")
			if Modules.units(g, Blocks.CARGO) < cls.cargo_units and not rep_text.contains("cargo"):
				bad.append(tag + " cargo shortfall without report")
			if rep_text.contains("clearance"):
				bad.append(tag + " " + rep_text)
			if shape != "tube":
				for id: int in [Blocks.TURRET, Blocks.LASER_M, Blocks.THRUSTER_M, Blocks.THRUSTER_L]:
					if not _mirror_ok(g, id):
						bad.append("%s %s not mirrored" % [tag, Blocks.NAME[id]])
			var again := ShipFitter.fit(hull, cls, 5)
			var g2 := again["grid"] as VoxelGrid
			if g2.cells != g.cells or g2.rot != g.rot:
				bad.append(tag + " not deterministic")
			if cls.jump_drive and shape == "box" and g.count_of(Blocks.JUMP_DRIVE) < 1:
				bad.append(tag + " no jump drive")
	_check("fitter on box, wedge and tube hulls of every class", bad.is_empty(), "\n".join(bad))
	var box := _synth("box", ShipClasses.get_def("frigate"))
	var before := box.cells.duplicate()
	ShipFitter.fit(box, ShipClasses.get_def("frigate"), 1)
	_check("fitter leaves its input untouched", box.cells == before)


# --- generator -------------------------------------------------------------------------------

func _test_gen() -> void:
	var bad := PackedStringArray()
	var pairs := 0
	for cls in ShipClasses.all():
		for fid in cls.factions:
			pairs += 1
			var g := ShipGen.make(cls, fid, 7)
			var tag := "%s/%s" % [cls.id, fid]
			var len_m := float(g.sz) * cls.voxel_size
			if len_m < cls.length_min_m or len_m > cls.length_max_m:
				bad.append("%s length %.1f m outside %.0f-%.0f" % [tag, len_m, cls.length_min_m, cls.length_max_m])
			if g.count > cls.npc_cells_max:
				bad.append("%s %d cells > %d" % [tag, g.count, cls.npc_cells_max])
			if _components(g) != 1:
				bad.append("%s %d parts" % [tag, _components(g)])
			var g2 := ShipGen.make(cls, fid, 7)
			if g2.cells != g.cells or g2.paint != g.paint:
				bad.append(tag + " not deterministic")
			if cls.military:
				var c := ShipClasses.classify(len_m)
				if c == null or c.id != cls.id:
					bad.append("%s classifies as %s" % [tag, c.id if c != null else "none"])
			var other := ShipGen.make(cls, fid, 8)
			if other.cells == g.cells and cls.id != "tug":
				bad.append(tag + " seed does not change the hull")
	_check("ShipGen: %d class x faction hulls: length, budget, connected, deterministic, classify" % pairs,
		bad.is_empty(), "\n".join(bad))
	# The whole pipeline: generator + fitter give a finished ship with nothing missing.
	var miss := PackedStringArray()
	for cls in ShipClasses.all():
		for fid in cls.factions:
			var bp := Fleet.blueprint(cls.id, fid, 11)
			var rep := bp.get("report", []) as Array
			if bp.get("source", "") == "procedural" and not rep.is_empty():
				miss.append("%s/%s %s" % [cls.id, fid, rep])
			var u := bp.get("units", {}) as Dictionary
			if bp.get("source", "") == "procedural" and ((u.get("thruster", 0) as int) < cls.thruster_units_min
					or (u.get("turrets", 0) as int) < cls.turrets or (u.get("cargo", 0) as int) < cls.cargo_units
					or (u.get("lasers", 0) as int) < cls.lasers + cls.mining_lasers):
				miss.append("%s/%s units %s" % [cls.id, fid, u])
	_check("procedural ships come out complete (report empty, units at the class minimums)", miss.is_empty(), "\n".join(miss))


func _gen_ms(cls_id: String, faction: String) -> float:
	var cls := ShipClasses.get_def(cls_id)
	var best := INF
	for k in 3:
		var t0 := Time.get_ticks_usec()
		ShipGen.make(cls, faction, 20 + k)
		best = minf(best, float(Time.get_ticks_usec() - t0) / 1000.0)
	return best


func _test_gen_time() -> void:
	var res: Array[float] = [0.0, 0.0]
	var th := Thread.new()
	th.start(func() -> void:
		res[0] = _gen_ms("fighter", "lumen")
		res[1] = _gen_ms("capital", "shipwrights"))
	th.wait_to_finish()
	print("gen time on a worker: fighter %.1f ms, capital %.1f ms" % [res[0], res[1]])
	_check("fighter hull in <= 40 ms on a worker", res[0] <= TimingCalib.limit(40.0), "%.1f ms" % res[0])
	_check("capital hull in <= 250 ms on a worker", res[1] <= TimingCalib.limit(250.0), "%.1f ms" % res[1])


# --- blueprint preference ---------------------------------------------------------------------

func _test_blueprint_preference() -> void:
	var dir := _tmp + "/lib"
	DirAccess.make_dir_recursive_absolute(dir)
	var frigate := ShipClasses.get_def("frigate")
	_write_json(dir, "pirates_frigate", _to_dict(ShipGen.make(frigate, "pirates", 1)))
	_write_json(dir, "any_frigate", _to_dict(ShipGen.make(frigate, "shipwrights", 2)))
	var index: Array = [
		{"file": "pirates_frigate.json", "name": "p", "class": "frigate", "factions": ["pirates"], "length_m": 50.0, "cells": 1, "mirrored": true},
		{"file": "any_frigate.json", "name": "a", "class": "frigate", "factions": ["any"], "length_m": 50.0, "cells": 1, "mirrored": true},
	]
	var f := FileAccess.open(dir + "/index.json", FileAccess.WRITE)
	f.store_string(JSON.stringify(index))
	f.close()
	FleetLibrary.dir_override = dir
	FleetLibrary.reset()
	var own := Fleet.blueprint("frigate", "pirates", 4)
	var any := Fleet.blueprint("frigate", "cranefolk", 4)
	var none := Fleet.blueprint("corvette", "pirates", 4)
	_check("blueprint prefers the faction's own library file", (own["source"] as String) == "library:pirates_frigate.json", own["source"] as String)
	_check("blueprint falls back to an 'any' file", (any["source"] as String) == "library:any_frigate.json", any["source"] as String)
	_check("blueprint without a library file is procedural", (none["source"] as String) == "procedural", none["source"] as String)
	_check("blueprint carries class, voxel size and a fitted core", (own["class"] as String) == "frigate"
		and (own["voxel_size"] as float) == frigate.voxel_size and (own["grid"] as VoxelGrid).count_of(Blocks.CORE) >= 1)
	var again := Fleet.blueprint("frigate", "pirates", 4)
	_check("blueprint is deterministic per seed", (again["grid"] as VoxelGrid).cells == (own["grid"] as VoxelGrid).cells)
	# A faction with its own AND an "any" entry always gets its own, whatever the seed.
	var own_n := 0
	var any_n := 0
	for sd in 12:
		var src := Fleet.blueprint("frigate", "pirates", sd)["source"] as String
		if src == "library:pirates_frigate.json":
			own_n += 1
		elif src == "library:any_frigate.json":
			any_n += 1
	_check("blueprint takes the faction's own entry for every seed (own+any present)", own_n == 12 and any_n == 0,
		"own %d any %d" % [own_n, any_n])
	var mixed := {}
	for sd in 12:
		mixed[Fleet.blueprint("frigate", "lumen", sd)["source"] as String] = true
	_check("a faction without own entries gets the 'any' file", mixed.size() == 1 and mixed.has("library:any_frigate.json"), str(mixed.keys()))
	# A missing, garbled or empty file falls back to the generator, never to a ship with no cells.
	_write_json(dir, "empty_ship", {"size": [4, 4, 4], "cells": []})
	var bf := FileAccess.open(dir + "/garbled.json", FileAccess.WRITE)
	bf.store_string("{not json")
	bf.close()
	var bad: Array = []
	for fname: String in ["gone.json", "garbled.json", "empty_ship.json"]:
		bad.append({"file": fname, "name": fname, "class": "corvette", "factions": ["any"], "length_m": 20.0, "cells": 1, "mirrored": true})
	var f2 := FileAccess.open(dir + "/index.json", FileAccess.WRITE)
	f2.store_string(JSON.stringify(bad))
	f2.close()
	FleetLibrary.reset()
	var all_ok := true
	var why := ""
	for sd in 3:
		var bp := Fleet.blueprint("corvette", "lumen", sd)
		var cells := (bp["grid"] as VoxelGrid).count
		if (bp["source"] as String) != "procedural" or cells < 50:
			all_ok = false
			why += " seed %d: %s cells %d;" % [sd, bp["source"] as String, cells]
	_check("missing, garbled and empty library files fall back to the procedural hull", all_ok, why)
	_check("load_grid is null for a missing file", FleetLibrary.load_grid(bad[0] as Dictionary) == null)
	FleetLibrary.dir_override = ""
	FleetLibrary.reset()


## Fitting on a worker must not grow the module caches (warm_up touched every anchor in every orientation).
func _test_worker_cache() -> void:
	var before := Modules._fp_cache.size()
	var th := Thread.new()
	th.start(func() -> void:
		Fleet.blueprint("corvette", "lumen", 11)
		Fleet.blueprint("capital", "pirates", 12)
		Fleet.blueprint("freighter", "cranefolk", 13))
	th.wait_to_finish()
	_check("a blueprint on a worker does not write the module caches", Modules._fp_cache.size() == before,
		"%d -> %d" % [before, Modules._fp_cache.size()])


# --- spawn ----------------------------------------------------------------------------------------

func _test_spawn() -> void:
	var bp := Fleet.blueprint("corvette", "lumen", 3)
	var s := Fleet.spawn(_holder, bp, 1, "lumen", Transform3D.IDENTITY)
	var def := Factions.get_def("lumen")
	_check("spawn applies the faction kit and class", def != null and s.faction == def.kit.id and s.class_id == "corvette"
		and s.faction_id == "lumen", "faction %d class %s" % [s.faction, s.class_id])
	_check("spawn adds a TurretSystem for a ship with turrets", s.get_node_or_null("TurretSystem") != null
		and (s.get_node("TurretSystem") as TurretSystem).turret_count() == 2)
	var fb := Fleet.spawn(_holder, Fleet.blueprint("fighter", "pirates", 3), 1, "pirates", Transform3D.IDENTITY)
	_check("a ship without turrets gets no TurretSystem", fb.get_node_or_null("TurretSystem") == null)
	s.queue_free()
	fb.queue_free()


# --- pilot -----------------------------------------------------------------------------------------

func _space_with(stations: Array[NpcStation], gates: Array[Gate]) -> FakeSpace:
	var sp := FakeSpace.new()
	sp._stations = stations
	sp._gates = gates
	_holder.add_child(sp)
	return sp


func _test_pilot() -> void:
	var st := NpcStation.new()
	_holder.add_child(st)
	st.global_position = Vector3(0, 0, -1500)
	var gate_a := Gate.new()
	_holder.add_child(gate_a)
	gate_a.global_position = Vector3(0, 0, 1600)
	var gate_b := Gate.new()
	_holder.add_child(gate_b)
	gate_b.global_position = Vector3(1800, 0, -200)
	gate_b.rotate_y(PI * 0.5)
	var sp := _space_with([st], [gate_a, gate_b])
	var bp := Fleet.blueprint("freighter", "shipwrights", 2)
	var s := Fleet.spawn(sp, bp, 0, "shipwrights", gate_a.exit_transform())
	s.freeze = true
	var pilot := NpcPilot.new()
	s.add_child(pilot)
	pilot.arrival_gate = gate_a
	pilot.setup(s, NpcPilot.Mode.TRADE, sp, 9)
	var gone: Array[bool] = [false]
	pilot.departed.connect(func(_p: NpcPilot) -> void: gone[0] = true)
	var saw_wait := false
	var docked_ok := false
	var dt := 0.1
	var steps := 0
	while not gone[0] and steps < 30000:
		pilot.think(dt)
		if pilot.phase == NpcPilot.Phase.WAIT:
			saw_wait = true
			docked_ok = s.global_position.distance_to(st.global_position) <= st.dock_range()
		if s.cmd_has_target:
			s.global_transform = Transform3D(s.cmd_target, s.global_position)
			s.global_position += -s.cmd_target.z * 60.0 * s.cmd_thrust.z * dt
		steps += 1
	_check("trade pilot docks within dock range, waits, then leaves through a gate", gone[0] and saw_wait and docked_ok
		and pilot.exit_gate != gate_a, "gone %s wait %s docked %s steps %d" % [gone[0], saw_wait, docked_ok, steps])
	_check("trade pilot waited 20-40 s", pilot.wait_s >= 20.0 and pilot.wait_s <= 40.0)
	# Flee: away from the threat, then out of a gate.
	var s2 := Fleet.spawn(sp, Fleet.blueprint("freighter", "", 5), 0, "", Transform3D(Basis.IDENTITY, Vector3(0, 0, -600)))
	s2.freeze = true
	var p2 := NpcPilot.new()
	s2.add_child(p2)
	p2.setup(s2, NpcPilot.Mode.TRADE, sp, 3)
	p2.flee_from(st)
	var d0 := s2.global_position.distance_to(st.global_position)
	for i in 100:
		p2.think(dt)
		s2.global_transform = Transform3D(s2.cmd_target, s2.global_position)
		s2.global_position += -s2.cmd_target.z * 60.0 * s2.cmd_thrust.z * dt
	_check("a fleeing pilot moves away from the threat", s2.global_position.distance_to(st.global_position) > d0 + 50.0)
	# Construct: a tug orbits its station and stays.
	var s3 := Fleet.spawn(sp, Fleet.blueprint("tug", "cranefolk", 5), 0, "cranefolk", Transform3D(Basis.IDENTITY, Vector3(0, 0, -1300)))
	s3.freeze = true
	var p3 := NpcPilot.new()
	s3.add_child(p3)
	p3.setup(s3, NpcPilot.Mode.CONSTRUCT, sp, 1)
	var max_d := 0.0
	for i in 3000:
		p3.think(dt)
		s3.global_transform = Transform3D(s3.cmd_target, s3.global_position)
		s3.global_position += -s3.cmd_target.z * 40.0 * s3.cmd_thrust.z * dt
		max_d = maxf(max_d, s3.global_position.distance_to(st.global_position))
	_check("construct pilot orbits its station without leaving", p3.phase == NpcPilot.Phase.ORBIT
		and s3.global_position.distance_to(st.global_position) < 400.0, "phase %d d %.0f" % [p3.phase, s3.global_position.distance_to(st.global_position)])
	sp.queue_free()
	await process_frame


## The trade run again with the real flight model: the freighter is a dynamic body (about 0.3 m/s^2 of thrust
## and brake), the pilot has to plan its stopping distance. Physics time runs 16x so the ~5 min trip is seconds.
func _test_pilot_physics() -> void:
	var st := NpcStation.new()
	_holder.add_child(st)
	st.global_position = Vector3(0, 0, -700)
	var gate_a := Gate.new()
	_holder.add_child(gate_a)
	gate_a.global_position = Vector3(0, 0, 200)
	var gate_b := Gate.new()
	_holder.add_child(gate_b)
	gate_b.global_position = Vector3(900, 0, -200)
	gate_b.rotate_y(PI * 0.5)
	var sp := _space_with([st], [gate_a, gate_b])
	var bp := Fleet.blueprint("freighter", "shipwrights", 2)
	var s := Fleet.spawn(sp, bp, 0, "shipwrights", gate_a.exit_transform())
	var pilot := NpcPilot.new()
	s.add_child(pilot)
	pilot.arrival_gate = gate_a
	pilot.setup(s, NpcPilot.Mode.TRADE, sp, 9)
	var gone: Array[bool] = [false]
	pilot.departed.connect(func(_p: NpcPilot) -> void: gone[0] = true)
	var old_scale := Engine.time_scale
	var old_steps := Engine.max_physics_steps_per_frame
	var old_tps := Engine.physics_ticks_per_second
	# 960 ticks/s x time scale 16 = a physics step of 1/60 s simulated, 16 times faster than the clock.
	Engine.physics_ticks_per_second = 960
	Engine.time_scale = 16.0
	Engine.max_physics_steps_per_frame = 64
	var start_tick := Engine.get_physics_frames()
	var wait_speed := -1.0
	var wait_dock_d := -1.0
	var max_wait_d := 0.0
	var wait_end := Vector3.ZERO
	var phase_prev := pilot.phase
	var ticks := 0
	while not gone[0] and ticks < 60 * 900:  # 15 simulated minutes
		await physics_frame
		ticks = Engine.get_physics_frames() - start_tick
		if pilot.phase == NpcPilot.Phase.WAIT:
			var d := s.global_position.distance_to(st.global_position)
			if phase_prev != NpcPilot.Phase.WAIT:
				wait_speed = s.speed()
				wait_dock_d = s.global_position.distance_to(pilot.dock_point)
			max_wait_d = maxf(max_wait_d, d)
			wait_end = s.global_position
		phase_prev = pilot.phase
	Engine.time_scale = old_scale
	Engine.max_physics_steps_per_frame = old_steps
	Engine.physics_ticks_per_second = old_tps
	var cls := "%s mass %.0f thrusters %d" % [bp["class"] as String, s.mass, s.n_thrusters]
	print("pilot physics: ", cls, " sim %.0f s, WAIT start speed %.1f m/s, %.0f m from the dock point, max %.0f m from the station" % [
		float(ticks) / 60.0, wait_speed, wait_dock_d, max_wait_d])
	_check("real-physics trade pilot arrives at the dock point slowly (<= 6 m/s, <= 20 m off)",
		wait_speed >= 0.0 and wait_speed <= 6.0 and wait_dock_d <= 20.0, "speed %.1f off %.0f m" % [wait_speed, wait_dock_d])
	_check("real-physics trade pilot stays within dock range while waiting", max_wait_d > 0.0 and max_wait_d <= st.dock_range(),
		"max %.0f m (range %.0f)" % [max_wait_d, st.dock_range()])
	_check("real-physics trade pilot leaves through a gate", gone[0] and pilot.exit_gate != gate_a,
		"gone %s after %.0f s" % [gone[0], float(ticks) / 60.0])
	sp.queue_free()
	await process_frame


# --- traffic ---------------------------------------------------------------------------------------

func _test_traffic() -> void:
	var st := NpcStation.new()
	_holder.add_child(st)
	st.global_position = Vector3(0, 0, -900)
	var gate := Gate.new()
	_holder.add_child(gate)
	gate.global_position = Vector3(0, 0, 1200)
	var sp := _space_with([st], [gate])
	var def := SystemDef.new()
	def.info = SystemInfo.new()
	def.info.faction = "shipwrights"
	def.info.seed = 77
	def.traffic = {"freighters": 5, "miners": 3, "tugs": 2, "patrols": [{"faction": "shipwrights", "class": "corvette", "count": 2}]}
	var state := GameState.new()
	var tr := Traffic.new()
	tr.use_worker = false
	_holder.add_child(tr)
	tr.populate(sp, def, state)
	var cap := Tuning.g().traffic_max
	var peak := 0
	for i in 40:
		tr._process(1.5)
		peak = maxi(peak, tr.ships().size())
	_check("traffic fills up to traffic_max and never above", peak == cap and tr.ships().size() <= cap, "peak %d cap %d" % [peak, cap])
	# A ship leaves: its slot refills only after the respawn delay.
	var pilots: Array[NpcPilot] = []
	for s in tr.ships():
		var p := s.get_node_or_null("NpcPilot") as NpcPilot
		if p != null:
			pilots.append(p)
	var n0 := tr.ships().size()
	if not pilots.is_empty():
		pilots[0].departed.emit(pilots[0])
	_check("a departed ship leaves the traffic list", tr.ships().size() == n0 - 1, "%d -> %d" % [n0, tr.ships().size()])
	tr._process(Tuning.g().traffic_respawn_s * 0.5)
	_check("no respawn before traffic_respawn_s", tr.ships().size() == n0 - 1)
	tr._process(Tuning.g().traffic_respawn_s)
	_check("respawn after traffic_respawn_s, still within the cap", tr.ships().size() == n0 and tr.ships().size() <= cap,
		"%d of %d" % [tr.ships().size(), n0])
	# The player shoots a ship: reputation -5 once, the pilot flees.
	var player := Fleet.spawn(_holder, Fleet.blueprint("corvette", "", 1), 0, "", Transform3D(Basis.IDENTITY, Vector3(0, 0, 0)))
	_holder.player = player
	var victim: Ship = null
	for s in tr.ships():
		if (s.faction_id) == "shipwrights":
			victim = s
			break
	if victim != null:
		var rep0 := state.rep("shipwrights")
		victim.last_hit_by = player
		tr._watch_player()
		tr._watch_player()
		var vp := victim.get_node("NpcPilot") as NpcPilot
		_check("hitting a ship costs the faction 5 reputation, once, and the ship flees",
			state.rep("shipwrights") == rep0 - 5 and vp.phase == NpcPilot.Phase.FLEE,
			"rep %d -> %d phase %d" % [rep0, state.rep("shipwrights"), vp.phase])
	else:
		_check("a faction ship exists to be hit", false, "no shipwrights ship in traffic")
	tr.clear()
	_check("clear removes the traffic", tr.ships().is_empty())
	sp.queue_free()
	await process_frame


## A system jump frees the space and its ships; the traffic of the new system must still spawn (blueprints on a
## worker, slots holding freed ships, `populate` into a second space).
func _test_traffic_hop() -> void:
	var def := SystemDef.new()
	def.info = SystemInfo.new()
	def.info.faction = "lumen"
	def.info.seed = 31
	def.traffic = {"freighters": 3, "miners": 1, "tugs": 0, "patrols": [{"faction": "lumen", "class": "corvette", "count": 1}]}
	var tr := Traffic.new()
	_holder.add_child(tr)
	var old_scale := Engine.time_scale
	Engine.time_scale = 16.0
	var cap := Tuning.g().traffic_max
	var gate_a := Gate.new()
	_holder.add_child(gate_a)
	gate_a.global_position = Vector3(0, 0, 1200)
	var room_a := _space_with([], [gate_a])
	tr.populate(room_a, def, GameState.new())
	var n_a := 0
	var peak := 0
	for i in 600:
		await process_frame
		n_a = tr.ships().size()
		peak = maxi(peak, n_a)
		if n_a >= 4:
			break
	_check("worker blueprints: traffic of the first system spawns", n_a >= 2, "%d ships" % n_a)
	# The jump: the space and its ships are freed at once, the traffic node keeps the stale slots.
	for sh in tr.ships():
		sh.free()
	room_a.free()
	await process_frame
	_check("freed ships and space leave the traffic list without errors", tr.ships().is_empty())
	var gate_b := Gate.new()
	_holder.add_child(gate_b)
	gate_b.global_position = Vector3(0, 0, 1300)
	var room_b := _space_with([], [gate_b])
	tr.populate(room_b, def, GameState.new())
	var n_b := 0
	for i in 900:
		await process_frame
		n_b = tr.ships().size()
		peak = maxi(peak, n_b)
		if n_b >= 4:
			break
	Engine.time_scale = old_scale
	_check("traffic spawns in the new system after the jump", n_b >= 2, "%d ships in room B" % n_b)
	_check("worker traffic stays within traffic_max", peak <= cap, "peak %d cap %d" % [peak, cap])
	var in_b := true
	for sh in tr.ships():
		in_b = in_b and room_b.is_ancestor_of(sh)
	_check("the new ships live in the new space", in_b)
	tr.clear()
	room_b.queue_free()
	await process_frame
