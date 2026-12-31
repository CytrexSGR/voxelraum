extends SceneTree
## Stage 2(a) track A (docs/plan-hangar.md): the hangar in the build, its look and its sheet. Footprint and launch lane in all 24
## orientations through the build rules, the refusal text of a blocked lane, mirror_x placement, cost and refund, the design sheet
## lines (hangars, drones, exposed), the station panel line, copy and paste of a clip, the door meshes and how the mount system
## writes and opens them.
## Expected numbers are hand-computed from data/combat/drones.json (HANGAR_S holds 2 combat; HANGAR_M 4 combat and 2 interceptor)
## and the cost rows of the plan (S: steel 10, parts 6; M: steel 24, crystal 4, parts 12).
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_hangar_build.gd

const N := 44
const LO := 9    # the cube is cells 9..31 on every axis, the CORE sits in cell 20
const HI := 31
const LANE_TEXT := "Bay mouth blocked: keep 3 cells free above the hangar"
const HANGARS: Array[int] = [Blocks.HANGAR_S, Blocks.HANGAR_M]

var _failed := 0
var _holder: Node3D
var _station: Station
var _ship: Ship
var _build: BuildMode


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	PartModels.dir_override = "res://no_models/"  # checks the drawing without model files; test_part_models has the models
	_run.call_deferred()


func _run() -> void:
	await process_frame
	InputSetup.install()
	VoxelBody.async_meshing = false
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder
	_fresh()
	await physics_frame
	await physics_frame
	_orientations()
	_lane_text()
	_cost_and_refund()
	await _mirror()
	_sheet()
	_station_line()
	await _copy_paste()
	_meshes()
	await _mount_look()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- setup ---------------------------------------------------------------------------------------

## A solid cube of S_HULL with the CORE in the middle, like the symmetry test: planes through cell 20.5.
func _cube() -> Dictionary:
	var g := VoxelGrid.new(N, N, N)
	for x in range(LO, HI + 1):
		for y in range(LO, HI + 1):
			for z in range(LO, HI + 1):
				g.set_at(x, y, z, Blocks.S_HULL)
	g.set_at(20, 20, 20, Blocks.CORE)
	return {"grid": g, "voxel_size": 1.0}


func _fresh() -> void:
	for n in _holder.get_children():
		_holder.remove_child(n)
		n.queue_free()
	_station = Station.new()
	_holder.add_child(_station)
	_station.setup_station(_cube())
	_ship = Ship.new()
	_holder.add_child(_ship)
	_ship.setup_ship(Blueprints.player(), 0)
	_ship.global_position = Vector3(0, 0, 80)
	_build = BuildMode.new()
	_holder.add_child(_build)
	_build.setup(_station, _ship)
	_build.target = _station
	_stock(100000.0)


func _stock(v: float) -> void:
	for it in Economy.ITEMS:
		_station.storage[it] = v


func _in_cube(c: Vector3i) -> bool:
	return c.x >= LO and c.x <= HI and c.y >= LO and c.y <= HI and c.z >= LO and c.z <= HI


func _module_valid(anchor: Vector3i, id: int) -> bool:
	var g := _station.grid
	if g.get_at(anchor.x, anchor.y, anchor.z) != id:
		return false
	var rot := g.rot[g.index(anchor.x, anchor.y, anchor.z)]
	var fp := Modules.footprint(id, rot)
	var fids := Modules.footprint_ids(id)
	for k in fp.size():
		var c := anchor + fp[k]
		if g.get_at(c.x, c.y, c.z) != fids[k] or Modules.find_anchor(g, c) != anchor:
			return false
	return true


# --- footprint and lane in the build rules, 24 orientations ------------------------------------------

## Every orientation of both hangars is set against the +x face of the cube, footprint touching it. The lane then points
## wherever the orientation says; it reaches into the cube exactly when some lane cell is a cube cell, and the build rule must say so.
func _orientations() -> void:
	var bad := ""
	var refused := 0
	var allowed := 0
	for id in HANGARS:
		for rot in Modules.ORIENT_COUNT:
			var offs := Modules.footprint(id, rot)
			var min_x := 1000
			for o in offs:
				min_x = mini(min_x, o.x)
			var anchor := Vector3i(HI + 1 - min_x, 20, 20)
			var lane_in_cube := false
			for o in Modules.clearance(id, rot):
				if _in_cube(anchor + o):
					lane_in_cube = true
			var foot_ok := true
			for o in offs:
				if _in_cube(anchor + o):
					foot_ok = false
			var why := _build.check_module_space(anchor, id, rot)
			var want := "" if not lane_in_cube else LANE_TEXT
			if not foot_ok:
				bad += " (setup id %d rot %d)" % [id, rot]
			elif why != want:
				bad += " id %d rot %d: '%s' want '%s'" % [id, rot, why, want]
			elif lane_in_cube:
				refused += 1
			else:
				allowed += 1
	_check("build rules: footprint and lane agree with the orientation for all 24 rotations of both hangars", bad == "", bad)
	_check("build rules: some orientations stand and some are refused (lane into the hull)", refused > 0 and allowed > 0,
		"%d refused, %d allowed" % [refused, allowed])


func _lane_text() -> void:
	var g := _station.grid
	var top := HI + 1   # first free layer above the cube top
	var s_at := Vector3i(20, top, 20)
	var ok_free := _build.check_module_space(s_at, Blocks.HANGAR_S, 0) == "" and _build.check_module_space(s_at, Blocks.HANGAR_M, 0) == ""
	_check("lane: a hangar on the top face with a free lane stands", ok_free)
	# a block in the last lane cell of each size (S lane y +2..+4, M lane y +3..+5 above the anchor)
	g.set_at(20, top + 4, 21, Blocks.S_HULL)
	var why_s := _build.check_module_space(s_at, Blocks.HANGAR_S, 0)
	g.set_at(20, top + 4, 21, Blocks.AIR)
	g.set_at(19, top + 5, 20, Blocks.S_HULL)
	var why_m := _build.check_module_space(s_at, Blocks.HANGAR_M, 0)
	g.set_at(19, top + 5, 20, Blocks.AIR)
	_check("lane: a block in the third lane cell refuses with the bay mouth text (S and M)", why_s == LANE_TEXT and why_m == LANE_TEXT,
		"'%s' / '%s'" % [why_s, why_m])
	g.set_at(20, top + 3, 20, Blocks.S_HULL)
	var n0 := g.count
	var money0 := _station.amount(Economy.STEEL)
	var placed := _build.place_module(s_at, Blocks.HANGAR_S, 0)
	_check("lane: place_module refuses, says the text, places and charges nothing",
		placed == 0 and _build.message == LANE_TEXT and g.count == n0 and absf(_station.amount(Economy.STEEL) - money0) < 1e-6,
		"%d placed, message '%s'" % [placed, _build.message])
	g.set_at(20, top + 3, 20, Blocks.AIR)
	_check("lane: the ghost reason of a blocked hangar is the same text",
		(_build.check_module(s_at, Blocks.HANGAR_S, 0) == "") and BuildMode.lane_text(Blocks.HANGAR_M) == LANE_TEXT)
	_check("lane: a turret keeps 'No room above'", BuildMode.lane_text(Blocks.TURRET) == "No room above")
	_check("lane: the cells above the footprint, not the footprint, are the lane (a block beside the lane is fine)",
		_lane_side_block_ok(s_at))


func _lane_side_block_ok(anchor: Vector3i) -> bool:
	var g := _station.grid
	g.set_at(anchor.x + 2, anchor.y + 3, anchor.z, Blocks.S_HULL)   # just outside the 3x3 lane
	var why := _build.check_module_space(anchor, Blocks.HANGAR_S, 0)
	g.set_at(anchor.x + 2, anchor.y + 3, anchor.z, Blocks.AIR)
	return why == ""


# --- cost and refund -------------------------------------------------------------------------------------

func _cost_and_refund() -> void:
	_fresh()
	var g := _station.grid
	var top := HI + 1
	var s0 := _station.amount(Economy.STEEL)
	var c0 := _station.amount(Economy.CRYSTAL)
	var p0 := _station.amount(Economy.PARTS)
	var placed := _build.place_module(Vector3i(14, top, 14), Blocks.HANGAR_S, 0)
	_check("cost: HANGAR_S takes 10 steel and 6 parts, nothing else",
		placed == 18 and absf(_station.amount(Economy.STEEL) - (s0 - 10.0)) < 1e-6 and absf(_station.amount(Economy.PARTS) - (p0 - 6.0)) < 1e-6
		and absf(_station.amount(Economy.CRYSTAL) - c0) < 1e-6, "%d placed" % placed)
	var placed_m := _build.place_module(Vector3i(24, top, 24), Blocks.HANGAR_M, 0)
	_check("cost: HANGAR_M takes 24 steel, 4 crystal and 12 parts",
		placed_m == 75 and absf(_station.amount(Economy.STEEL) - (s0 - 34.0)) < 1e-6 and absf(_station.amount(Economy.CRYSTAL) - (c0 - 4.0)) < 1e-6
		and absf(_station.amount(Economy.PARTS) - (p0 - 18.0)) < 1e-6, "%d placed" % placed_m)
	var removed := _build.remove_module_at(Vector3i(14, top, 14))
	_check("refund: removing the small hangar takes all 18 cells out and gives its cost back",
		removed == 18 and g.count_of(Blocks.HANGAR_S) == 0 and absf(_station.amount(Economy.STEEL) - (s0 - 24.0)) < 1e-6
		and absf(_station.amount(Economy.PARTS) - (p0 - 12.0)) < 1e-6,
		"%d removed, steel %f parts %f" % [removed, _station.amount(Economy.STEEL), _station.amount(Economy.PARTS)])
	var removed_m := _build.remove_module_at(Vector3i(26, top + 1, 26))   # a shell cell of the medium hangar
	_check("refund: a shell cell removes the whole medium hangar and refunds all of it",
		removed_m == 75 and g.count_of(Blocks.HANGAR_SHELL) == 0 and absf(_station.amount(Economy.STEEL) - s0) < 1e-6
		and absf(_station.amount(Economy.CRYSTAL) - c0) < 1e-6 and absf(_station.amount(Economy.PARTS) - p0) < 1e-6,
		"%d removed, steel %f crystal %f" % [removed_m, _station.amount(Economy.STEEL), _station.amount(Economy.CRYSTAL)])


# --- mirror_x --------------------------------------------------------------------------------------------

func _mirror() -> void:
	_fresh()
	await physics_frame
	var g := _station.grid
	var top := HI + 1
	_build.toggle_mirror_axis(0)
	var rot := Modules.yaw_turn(0, 1)
	var anchor := Vector3i(26, top, 20)
	var mirror_anchor := Vector3i(40 - 26, top, 20)   # the plane runs through the core cell: x -> 40 - x
	var n := _build.place_module(anchor, Blocks.HANGAR_S, rot)
	_check("mirror_x: one call places both hangars (36 cells)", n == 36 and g.count_of(Blocks.HANGAR_S) == 2, str(n))
	_check("mirror_x: both are whole modules", _module_valid(anchor, Blocks.HANGAR_S) and _module_valid(mirror_anchor, Blocks.HANGAR_S))
	var r2 := g.rot[g.index(mirror_anchor.x, mirror_anchor.y, mirror_anchor.z)]
	_check("mirror_x: the copy has the mirrored orientation", r2 == Modules.mirrored(rot, 1), "%d vs %d" % [r2, Modules.mirrored(rot, 1)])
	var lanes_ok := true
	for o in Modules.clearance(Blocks.HANGAR_S, rot):
		var c := anchor + o
		var cm := Vector3i(40 - c.x, c.y, c.z)
		if g.get_at(c.x, c.y, c.z) != 0 or g.get_at(cm.x, cm.y, cm.z) != 0:
			lanes_ok = false
	_check("mirror_x: both lanes are empty", lanes_ok)
	_check("mirror_x: ONE undo step takes both", _build.undo_steps() == 1 and _build.step_history(false) and g.count_of(Blocks.HANGAR_S) == 0)
	# the copy's lane is blocked: the partner is left out, the original still stands
	var lane_cell := Vector3i(40 - anchor.x, top + 3, 20)
	g.set_at(lane_cell.x, lane_cell.y, lane_cell.z, Blocks.S_HULL)
	var n2 := _build.place_module(anchor, Blocks.HANGAR_S, 0)
	g.set_at(lane_cell.x, lane_cell.y, lane_cell.z, Blocks.AIR)
	_check("mirror_x: a blocked lane at the copy leaves the copy out", n2 == 18 and g.count_of(Blocks.HANGAR_S) == 1, "%d placed" % n2)
	_build.toggle_mirror_axis(0)


# --- sheet -----------------------------------------------------------------------------------------------

## A plate with two small and one medium hangar, copied as a clip (modules whole).
func _sheet_grid() -> VoxelGrid:
	var g := VoxelGrid.new(40, 12, 14)
	for x in 40:
		for z in 14:
			g.set_at(x, 0, z, Blocks.S_HULL)
	Modules.stamp(g, Vector3i(3, 1, 3), Blocks.HANGAR_S, 0)
	Modules.stamp(g, Vector3i(8, 1, 3), Blocks.HANGAR_S, 0)
	Modules.stamp(g, Vector3i(16, 1, 5), Blocks.HANGAR_M, 0)
	return g


func _sheet() -> void:
	var g := _sheet_grid()
	var clip := VoxelClip.from_region(g, Vector3i(0, 0, 0), Vector3i(39, 11, 13))
	clip.voxel_size = 1.0
	var s := DesignSheet.measure(clip)
	var hg := s["hangars"] as Dictionary
	_check("sheet: 3 hangars, 10 drones (2 + 2 + 6), 8 combat and 2 interceptor",
		(hg["count"] as int) == 3 and (hg["drones"] as int) == 10 and ((hg["by_kind"] as Dictionary).get("combat", 0) as int) == 8
		and ((hg["by_kind"] as Dictionary).get("interceptor", 0) as int) == 2, str(hg))
	_check("sheet: the same numbers from the live grid", (DesignSheet.measure_grid(g, 1.0)["hangars"] as Dictionary) == hg)
	var lines := DesignSheet.lines(s)
	_check("sheet line: 'Hangars 3 · Drones 10 (8 combat, 2 interceptor)'",
		lines.has("Hangars 3 · Drones 10 (8 combat, 2 interceptor)"), "\n".join(lines))
	var mods_line := ""
	for l in lines:
		if l.begins_with("Modules:"):
			mods_line = l
	_check("sheet line: the hangars are not listed twice under Modules", not mods_line.contains("angar"), mods_line)
	_check("sheet: DesignSheet.drone_capacity(grid) is 10", DesignSheet.drone_capacity(g) == 10)
	var plain := VoxelGrid.new(4, 4, 4)
	plain.set_at(1, 1, 1, Blocks.S_HULL)
	var ps := DesignSheet.measure_grid(plain, 1.0)
	var plain_lines := DesignSheet.lines(ps)
	var has_h := false
	for l in plain_lines:
		if l.begins_with("Hangars") or l.begins_with("Exposed"):
			has_h = true
	_check("sheet: a design without hangars shows no hangar or exposed line",
		not has_h and ((ps["hangars"] as Dictionary)["count"] as int) == 0 and (ps["exposed"] as Dictionary).is_empty())
	# the exposed line from D's function (shape: Kind -> [exposed, total]); the stub gives {} and the line stays hidden
	var ex := {Subsystems.Kind.HANGAR: [0, 1], Subsystems.Kind.THRUSTER: [3, 6], Subsystems.Kind.SHIELD: [1, 2]}
	_check("sheet line: 'Exposed: shield 1/2, thrusters 3/6, hangar 0/1' in a fixed order",
		DesignSheet.exposed_line(ex) == "Exposed: shield 1/2, thrusters 3/6, hangar 0/1", DesignSheet.exposed_line(ex))
	_check("sheet line: an empty result and a kind with no subsystem give no line",
		DesignSheet.exposed_line({}) == "" and DesignSheet.exposed_line({Subsystems.Kind.JUMP: [0, 0]}) == "")
	var s2 := s.duplicate()
	s2["exposed"] = ex
	var lines2 := DesignSheet.lines(s2)
	_check("sheet: the exposed line is part of lines() when the sheet carries it", lines2.has("Exposed: shield 1/2, thrusters 3/6, hangar 0/1"),
		"\n".join(lines2))
	_check("build panel: the hangar rows say what they hold and what to keep free",
		BuildPanel.row_detail(Blocks.HANGAR_S) == "Drones 2 combat - keep 3 cells free above"
		and BuildPanel.row_detail(Blocks.HANGAR_M) == "Drones 4 combat, 2 interceptor - keep 3 cells free above",
		BuildPanel.row_detail(Blocks.HANGAR_M))


# --- station panel -----------------------------------------------------------------------------------------

func _station_line() -> void:
	var g := VoxelGrid.new(12, 6, 12)
	for x in 12:
		for z in 12:
			g.set_at(x, 0, z, Blocks.S_HULL)
	var body := VoxelBody.new()
	_holder.add_child(body)
	body.setup(g, 1.0, false)
	_check("station panel: no weapons, no shield, no hangar is still 'Defense: none'", StationPanel.defense_line(body) == "Defense: none")
	Modules.stamp(g, Vector3i(2, 1, 2), Blocks.HANGAR_M, 0)
	_check("station panel: a hangar alone shows the drones it holds", StationPanel.defense_line(body) == "Defense: Drones 6", StationPanel.defense_line(body))
	g.set_at(9, 1, 9, Blocks.SHIELD_L)
	var stren := Weapons.body_strength(body)
	var line := StationPanel.defense_line(body)
	var want := "Defense: 0 turrets (%d dmg/s), shield %d · Drones 6" % [roundi(stren["dps"] as float), roundi(stren["shield"] as float)]
	_check("station panel: with a shield the drones follow after a middle dot", line == want, "%s | %s" % [line, want])
	body.queue_free()


# --- copy and paste --------------------------------------------------------------------------------------

func _copy_paste() -> void:
	_fresh()
	await physics_frame
	var g := _station.grid
	var top := HI + 1
	_build.fill_box(Vector3i(12, top, 12), Vector3i(18, top, 18), Blocks.S_HULL)
	var rot := Modules.yaw_turn(0, 1)
	var src := Vector3i(15, top + 1, 15)
	var placed := _build.place_module(src, Blocks.HANGAR_S, rot)
	_check("paste setup: a hangar on a plate on top of the cube", placed == 18, str(placed))
	var clip := _build.copy_box(Vector3i(12, top, 12), Vector3i(18, top + 4, 18))
	_check("copy: the clip carries one HANGAR_S anchor and its 17 shell cells",
		clip != null and clip.ids.count(Blocks.HANGAR_S) == 1 and clip.ids.count(Blocks.HANGAR_SHELL) == 17)
	if clip == null:
		return
	var rots_ok := false
	for i in clip.ids.size():
		if clip.ids[i] == Blocks.HANGAR_S:
			rots_ok = clip.rots[i] == rot
	_check("copy: the clip keeps the orientation of the anchor", rots_ok)
	_build.fill_box(Vector3i(22, top, 12), Vector3i(28, top, 18), Blocks.S_HULL)
	var n := _build.paste_at(Vector3i(22, top, 12), clip)
	var dst := Vector3i(25, top + 1, 15)
	_check("paste: a second, whole hangar with the same orientation stands on the new plate",
		n > 0 and g.count_of(Blocks.HANGAR_S) == 2 and _module_valid(dst, Blocks.HANGAR_S)
		and g.rot[g.index(dst.x, dst.y, dst.z)] == rot, "%d cells, %d anchors" % [n, g.count_of(Blocks.HANGAR_S)])
	var turned := clip.rotated_y(1)
	var anchors_turned := 0
	for i in turned.ids.size():
		if turned.ids[i] == Blocks.HANGAR_S:
			anchors_turned += 1
	_check("paste: a clip turned a quarter keeps its hangar", anchors_turned == 1 and turned.ids.count(Blocks.HANGAR_SHELL) == 17)
	# blueprint round trip: the sheet of the pasted body says two hangars
	_check("paste: the grid's sheet now counts two hangars and 4 drones",
		((DesignSheet.measure_grid(g, 1.0)["hangars"] as Dictionary)["count"] as int) == 2 and DesignSheet.drone_capacity(g) == 4)


# --- door meshes -----------------------------------------------------------------------------------------

func _meshes() -> void:
	MountMeshes.ensure_registered()
	var ok := true
	var why := ""
	for key in MountMeshes.HANGAR_KEYS:
		for part: String in ["_frame", "_door_l", "_door_r"]:
			var m := MeshSlots.get_mesh(key + part, FactionKits.PLAYER) as ArrayMesh
			if m == null or m.get_surface_count() < 1:
				ok = false
				why += " %s%s: none" % [key, part]
				continue
			var names: Array[String] = []
			for s in m.get_surface_count():
				names.append(m.surface_get_name(s))
			if not names.has("metal") or not names.has("glow"):
				ok = false
				why += " %s%s: surfaces %s" % [key, part, names]
	_check("meshes: frame and both doors of S and M exist with a metal and a glow surface", ok, why)
	var fs := MeshSlots.get_mesh("hangar_s_frame", FactionKits.PLAYER).get_aabb()
	var fm := MeshSlots.get_mesh("hangar_m_frame", FactionKits.PLAYER).get_aabb()
	_check("meshes: the frames cover the 3 m and 5 m top faces and stay low",
		absf(fs.size.x - 3.0) < 0.01 and absf(fs.size.z - 3.0) < 0.01 and absf(fm.size.x - 5.0) < 0.01 and absf(fm.size.z - 5.0) < 0.01
		and fs.end.y < 0.25 and fm.end.y < 0.3, "%s %s" % [fs, fm])
	var lane_clear := true
	var coplanar := ""
	for key in MountMeshes.HANGAR_KEYS:
		for part: String in ["_frame", "_door_l", "_door_r"]:
			var m := MeshSlots.get_mesh(key + part, FactionKits.PLAYER) as ArrayMesh
			for s in m.get_surface_count():
				for v in (m.surface_get_arrays(s)[Mesh.ARRAY_VERTEX] as PackedVector3Array):
					if absf(v.y) < 0.005:
						coplanar = "%s%s vertex at y %f" % [key, part, v.y]
					if v.y > 0.5:
						lane_clear = false
	_check("meshes: no vertex lies in the plane of the voxel top face (no z-fighting) and nothing rises into the lane",
		coplanar == "" and lane_clear, coplanar)
	var ll := MeshSlots.get_mesh("hangar_s_door_l", FactionKits.PLAYER).get_aabb()
	var lr := MeshSlots.get_mesh("hangar_s_door_r", FactionKits.PLAYER).get_aabb()
	_check("meshes: a leaf's origin is its outer edge, the left reaches to +X, the right to -X, short of the middle",
		ll.position.x > -0.001 and ll.end.x < 1.0 and lr.end.x < 0.001 and lr.position.x > -1.0, "%s %s" % [ll, lr])


# --- the mount system draws and opens them ------------------------------------------------------------------

@warning_ignore("integer_division")
func _mount_look() -> void:
	# 24 small hangars, one per orientation, spaced out on a flat plate (no connection needed for the look)
	var g := VoxelGrid.new(60, 12, 60)
	for x in 60:
		for z in 60:
			g.set_at(x, 0, z, Blocks.S_HULL)
	var spots: Array[Vector3i] = []
	for rot in Modules.ORIENT_COUNT:
		var a := Vector3i(5 + (rot % 6) * 9, 4, 5 + (rot / 6) * 9)
		spots.append(a)
		Modules.stamp(g, a, Blocks.HANGAR_S, rot)
	Modules.stamp(g, Vector3i(55, 4, 55), Blocks.HANGAR_M, 0)
	var b := VoxelBody.new()
	_holder.add_child(b)
	b.setup(g, 0.5, false)
	var ms := MountSystem.attach(b)
	_check("mount: 24 small and 1 medium hangar are tracked", ms.count("hangar_s") == 24 and ms.count("hangar_m") == 1,
		"%d %d" % [ms.count("hangar_s"), ms.count("hangar_m")])
	var inst_ok := ms.part_count("hangar_s_frame") == 24 and ms.part_count("hangar_s_door_l") == 24 \
		and ms.part_count("hangar_s_door_r") == 24 and ms.part_count("hangar_m_frame") == 1
	_check("mount: frame and both door instances exist", inst_ok)
	var bad := ""
	for rot in Modules.ORIENT_COUNT:
		var idx := g.index(spots[rot].x, spots[rot].y, spots[rot].z)
		var basis := Modules.basis(rot)
		var centre := b.origin_offset + (Vector3(spots[rot]) + Vector3(0.5, 0.5, 0.5)) * 0.5
		var mouth := centre + basis * Vector3(0, 1.5, 0) * 0.5
		var xf := ms.drawn_transform(idx, 0)
		var up := xf.basis.y.normalized()
		if not xf.origin.is_equal_approx(mouth) or not up.is_equal_approx(basis * Vector3.UP):
			bad += " rot %d: %s vs %s" % [rot, xf.origin, mouth]
		if not ms.bay_mouth_world(idx).is_equal_approx(b.to_global(mouth)):
			bad += " rot %d: mouth_world" % rot
		# the leaves sit on the opening's outer edges: half-opening 1.0 m of design size, 0.5 scale
		var l := ms.drawn_transform(idx, 1)
		var r := ms.drawn_transform(idx, 2)
		var span := (r.origin - l.origin).length()
		if absf(span - 2.0 * 1.0 * 0.5) > 1e-4:
			bad += " rot %d: leaf span %f" % [rot, span]
	_check("mount: the frame sits on the bay mouth, +Y out of the face, in all 24 orientations; the leaves one opening apart", bad == "", bad)
	var idx0 := g.index(spots[0].x, spots[0].y, spots[0].z)
	var closed := ms.drawn_transform(idx0, 1).basis.get_scale().x
	_check("mount: the doors start closed", ms.bay_open(idx0) == 0.0 and absf(closed - 0.5) < 1e-4, "%f scale %f" % [ms.bay_open(idx0), closed])
	ms.open_bay(idx0, 1.0)
	_check("mount: open_bay switches the physics tick on", ms.is_physics_processing())
	ms.advance(0.25)
	var half := ms.bay_open(idx0)
	_check("mount: a quarter second of fold is half open (0.5 s fold)", absf(half - 0.5) < 1e-4, str(half))
	ms.advance(0.3)
	var wide := ms.drawn_transform(idx0, 1).basis.get_scale().x
	_check("mount: fully open, the leaf is folded to the rim (scale 0.06 of 0.5)", ms.bay_open(idx0) == 1.0 and absf(wide - 0.5 * MountSystem.DOOR_FOLDED) < 1e-4,
		"%f %f" % [ms.bay_open(idx0), wide])
	var other := g.index(spots[1].x, spots[1].y, spots[1].z)
	_check("mount: another hangar's door stays shut", ms.bay_open(other) == 0.0)
	ms.advance(0.5)   # the hold of 1.0 s runs out during these steps
	ms.advance(0.5)
	ms.advance(0.3)
	_check("mount: after the hold the door closes again", ms.bay_open(idx0) < 1.0, str(ms.bay_open(idx0)))
	for i in 4:
		ms.advance(0.2)
	_check("mount: closed again and the physics tick goes off again", ms.bay_open(idx0) == 0.0 and not ms.is_physics_processing(),
		"%f %s" % [ms.bay_open(idx0), ms.is_physics_processing()])
	ms.set_bay_open(idx0, 1.0)
	ms.advance(5.0)
	_check("mount: set_bay_open holds a door open (no hold, no animation)", ms.bay_open(idx0) == 1.0)
	ms.set_bay_open(idx0, 0.0)
	var turret_idx := -1
	ms.open_bay(turret_idx)
	_check("mount: open_bay on an index that is no hangar does nothing", not ms.is_physics_processing())
	# a rescan after an edit keeps the door where it was
	ms.set_bay_open(idx0, 0.7)
	ms.rescan()
	_check("mount: a rescan keeps the door state", absf(ms.bay_open(idx0) - 0.7) < 1e-6, str(ms.bay_open(idx0)))
	b.queue_free()
