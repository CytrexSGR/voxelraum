extends SceneTree
## Build 2 foundation checks (docs/plan-build-2.md, W0): orientations, modules in the grid, batch edits,
## clips, faction kits, mesh slots, mount stub, economy and input tables.
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_modules.gd

const MODULE_IDS: Array[int] = [Blocks.TURRET, Blocks.REFINERY, Blocks.ASSEMBLER, Blocks.STORAGE, Blocks.SHIPYARD,
	Blocks.LASER_M, Blocks.THRUSTER_M, Blocks.CARGO_M]
const CELLS := {Blocks.TURRET: 9, Blocks.REFINERY: 54, Blocks.ASSEMBLER: 27, Blocks.STORAGE: 18, Blocks.SHIPYARD: 33,
	Blocks.LASER_M: 1, Blocks.THRUSTER_M: 9, Blocks.CARGO_M: 18}

var _failed := 0
var _holder: Node3D
var _edited := 0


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
	_holder = Node3D.new()
	root.add_child(_holder)
	_test_tables()
	_test_orientations()
	_test_footprints()
	_test_stamp_and_find()
	_test_units_and_grid()
	_test_batch_edits()
	_test_clip()
	_test_kits_and_slots()
	_test_mounts()
	_test_economy_and_input()
	_holder.queue_free()
	VoxelBody.async_meshing = true
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _big_grid(n := 24) -> VoxelGrid:
	return VoxelGrid.new(n, n, n)


# --- tables ------------------------------------------------------------------------------

func _test_tables() -> void:
	var n := Blocks.COUNT
	_check("COUNT is 73 (47 + 14 Combat 2 ids + 8 economy ids + 3 hangar ids + the mining rig)", n == 73, str(n))
	_check("all per-id tables have COUNT entries",
		Blocks.MASS.size() == n and Blocks.HP.size() == n and Blocks.CLASS.size() == n and Blocks.GLOW.size() == n
		and Blocks.SRGB.size() == n and Blocks.NAME.size() == n
		and Blocks.ROLE.size() == n and Blocks.SHAPE.size() == n
		and Blocks.PAINTABLE.size() == n,
		"mass %d hp %d class %d glow %d srgb %d name %d role %d shape %d paintable %d" % [
			Blocks.MASS.size(), Blocks.HP.size(), Blocks.CLASS.size(), Blocks.GLOW.size(), Blocks.SRGB.size(),
			Blocks.NAME.size(), Blocks.ROLE.size(),
			Blocks.SHAPE.size(), Blocks.PAINTABLE.size()])
	var ok := true
	for id in n:
		if Blocks.ROLE[id] < 0 or Blocks.ROLE[id] >= Roles.ROLE_COUNT:
			ok = false
		if id > 0 and (Blocks.NAME[id] == "" or Blocks.MASS[id] <= 0.0 or Blocks.HP[id] <= 0.0):
			ok = false
	_check("every block id has a role, name, mass and hp", ok)
	_check("existing ids unchanged", Blocks.S_HULL == 20 and Blocks.LASER_M == 21 and Blocks.PANEL == 37)
	_check("role table sizes", Roles.NAME.size() == Roles.ROLE_COUNT and Roles.PANEL == Roles.FACTION_ROLES - 1
		and Roles.ROCK == Roles.FACTION_ROLES and Roles.MOLTEN == 29)
	_check("16 paint colours, [0] unpainted", Blocks.PAINT.size() == 16 and Blocks.PAINT[0] == Color(1, 1, 1))
	var lin := Blocks.paint_linear(2)
	_check("paint_linear is linear", absf(lin.r - Blocks.PAINT[2].srgb_to_linear().r) < 1e-5)
	_check("props are SHAPE_PROP, cubes are not", Blocks.is_prop(Blocks.PIPE) and Blocks.is_prop(Blocks.PANEL)
		and not Blocks.is_prop(Blocks.HULL) and not Blocks.is_prop(Blocks.LIGHT) and not Blocks.is_prop(0))
	_check("paintable: hull family, light, plate, props only", Blocks.PAINTABLE[Blocks.HULL] and Blocks.PAINTABLE[Blocks.S_HULL]
		and Blocks.PAINTABLE[Blocks.ARMOR] and Blocks.PAINTABLE[Blocks.ACCENT] and Blocks.PAINTABLE[Blocks.LIGHT]
		and Blocks.PAINTABLE[Blocks.PLATE] and Blocks.PAINTABLE[Blocks.ANTENNA] and not Blocks.PAINTABLE[Blocks.CORE]
		and not Blocks.PAINTABLE[Blocks.TURRET] and not Blocks.PAINTABLE[Blocks.ROCK])


# --- orientations ------------------------------------------------------------------------

func _test_orientations() -> void:
	var seen := {}
	var det_ok := true
	for r in Modules.ORIENT_COUNT:
		var b := Modules.basis(r)
		seen[str(b)] = true
		if not is_equal_approx(b.determinant(), 1.0):
			det_ok = false
		for a in 3:
			var col := b[a]
			var nz := 0
			for k in 3:
				if absf(col[k]) > 0.5:
					nz += 1
				if not (is_zero_approx(col[k]) or is_equal_approx(absf(col[k]), 1.0)):
					det_ok = false
			if nz != 1:
				det_ok = false
	_check("24 distinct bases", seen.size() == 24, str(seen.size()))
	_check("bases are signed permutations with det +1", det_ok)
	_check("index 0 is the identity", Modules.basis(0) == Basis.IDENTITY)
	_check("from_face(UP, 0) == 0", Modules.from_face(Vector3i.UP, 0) == 0)
	var faces_ok := true
	var faces: Array[Vector3i] = [Vector3i.UP, Vector3i.DOWN, Vector3i.RIGHT, Vector3i.LEFT, Vector3i.BACK, Vector3i.FORWARD]
	var all := {}
	for n in faces:
		for yaw in 4:
			var r := Modules.from_face(n, yaw)
			all[r] = true
			if Modules.rotate(r, Vector3i.UP) != n:
				faces_ok = false
	_check("from_face: local +Y is the face normal, 24 distinct", faces_ok and all.size() == 24)
	_check("yaw wraps", Modules.from_face(Vector3i.UP, 5) == Modules.from_face(Vector3i.UP, 1))
	var comp_ok := true
	var assoc_ok := true
	for a in Modules.ORIENT_COUNT:
		if Modules.compose(a, 0) != a or Modules.compose(0, a) != a:
			comp_ok = false
		for b in Modules.ORIENT_COUNT:
			var c := Modules.compose(a, b)
			if c < 0 or c >= 24 or Modules.basis(c) != Modules.basis(a) * Modules.basis(b):
				comp_ok = false
			if Modules.compose(Modules.compose(a, b), 5) != Modules.compose(a, Modules.compose(b, 5)):
				assoc_ok = false
	_check("compose is closed, identity neutral", comp_ok)
	_check("compose is associative", assoc_ok)
	var mir_ok := true
	var inv_ok := true
	var fixed := 0
	for r in Modules.ORIENT_COUNT:
		var m := Modules.mirror_x(r)
		if not is_equal_approx(Modules.basis(m).determinant(), 1.0):
			mir_ok = false
		if Modules.mirror_x(m) != r:
			inv_ok = false
		if m == r:
			fixed += 1
	_check("mirror_x has det +1", mir_ok)
	_check("mirror_x is an involution", inv_ok)
	_check("mirror_x keeps the yaw-0 up orientation", Modules.mirror_x(0) == 0)
	var yaw_ok := Modules.yaw_turn(0, 0) == 0 and Modules.yaw_turn(0, 4) == 0
	for r in Modules.ORIENT_COUNT:
		if Modules.yaw_turn(Modules.yaw_turn(r, 1), 3) != r:
			yaw_ok = false
		if Modules.rotate(Modules.yaw_turn(r, 1), Vector3i(1, 2, 3)) != Modules.rotate(Modules.yaw_turn(0, 1), Modules.rotate(r, Vector3i(1, 2, 3))):
			yaw_ok = false
	_check("yaw_turn: four turns are identity, turns about body +Y", yaw_ok)
	_check("yaw_turn(0, 1) turns +X to -Z (x -> -z, z -> x)", Modules.rotate(Modules.yaw_turn(0, 1), Vector3i.RIGHT) == Vector3i(0, 0, -1)
		and Modules.rotate(Modules.yaw_turn(0, 1), Vector3i.BACK) == Vector3i.RIGHT)


# --- footprints --------------------------------------------------------------------------

func _test_footprints() -> void:
	var sym_ok := true
	var count_ok := true
	var up_ok := true
	var anchor_first := true
	var ids_ok := true
	for id in MODULE_IDS:
		var offs := Modules.footprint(id, 0)
		var ids := Modules.footprint_ids(id)
		if offs.size() != (CELLS[id] as int) or ids.size() != offs.size():
			count_ok = false
		if offs[0] != Vector3i.ZERO or ids[0] != id:
			anchor_first = false
		var lookup := {}
		for k in offs.size():
			lookup[offs[k]] = ids[k]
			if offs[k].y < 0:
				up_ok = false
		if lookup.size() != offs.size():
			count_ok = false
		for o: Vector3i in lookup:
			var mo := Vector3i(-o.x, o.y, o.z)
			if not lookup.has(mo) or lookup[mo] != lookup[o]:
				sym_ok = false
		for r in Modules.ORIENT_COUNT:
			var fr := Modules.footprint(id, r)
			if fr.size() != offs.size() or fr[0] != Vector3i.ZERO:
				ids_ok = false
			var dist := {}
			for o in fr:
				dist[o] = true
			if dist.size() != offs.size():
				ids_ok = false
	_check("footprint cell counts match the plan", count_ok)
	_check("every footprint is x-symmetric (cells and ids)", sym_ok)
	_check("footprint offsets have y >= 0 (stand on a face)", up_ok)
	_check("anchor first, at the origin, with the function id", anchor_first)
	_check("footprints stay distinct and anchor-first under all 24 rotations", ids_ok)
	var ref_ids := Modules.footprint_ids(Blocks.REFINERY)
	_check("refinery has two band rings of 8", ref_ids.count(Blocks.REF_BAND) == 16 and ref_ids.count(Blocks.REF_SHELL) == 37)
	var yard_ids := Modules.footprint_ids(Blocks.SHIPYARD)
	_check("shipyard: 4 LIGHT tops, 24 floor + 4 pillar frame cells", yard_ids.count(Blocks.LIGHT) == 4 and yard_ids.count(Blocks.YARD_FRAME) == 28)
	_check("legacy cells are 1-cell modules", Modules.footprint(Blocks.LASER, 0).size() == 1 and Modules.is_anchor(Blocks.CARGO)
		and Modules.is_anchor(Blocks.THRUSTER) and Modules.is_anchor(Blocks.LASER))
	_check("anchors and fillers are disjoint", not Modules.is_filler(Blocks.TURRET) and Modules.is_filler(Blocks.TURRET_BASE)
		and not Modules.is_anchor(Blocks.TURRET_BASE) and not Modules.is_anchor(Blocks.HULL) and not Modules.is_filler(Blocks.LIGHT))
	_check("clearance: turret 27 above, laser 2 above, thruster 18, others none",
		Modules.clearance(Blocks.TURRET, 0).size() == 27 and Modules.clearance(Blocks.LASER_M, 0).size() == 2
		and Modules.clearance(Blocks.THRUSTER_M, 0).size() == 18 and Modules.clearance(Blocks.REFINERY, 0).is_empty())
	var down := Modules.from_face(Vector3i.DOWN, 0)
	_check("clearance follows the orientation", Modules.clearance(Blocks.LASER_M, down)[0] == Vector3i.DOWN)
	_check("mount keys", Modules.mount_key(Blocks.TURRET) == "turret" and Modules.mount_key(Blocks.LASER_M) == "laser"
		and Modules.mount_key(Blocks.THRUSTER_M) == "thruster" and Modules.mount_key(Blocks.HULL) == "")
	var piv := Modules.mount_pivots(Blocks.TURRET)
	_check("turret pivots: base on the socket top, barrel +1.1", piv.size() == 2 and piv[0] == Vector3(0, 0.5, 0) and is_equal_approx(piv[1].y, 1.1))
	_check("legacy laser rest muzzle (0, 0, -0.5)", Modules.muzzle(Blocks.LASER, 0) == Vector3(0, 0, -0.5))
	_check("muzzle turns with the orientation", Modules.muzzle(Blocks.TURRET, down).y < 0.0 and Modules.muzzle(Blocks.TURRET, 0).y > 0.0)
	_check("max_extent covers the mining rig's derrick", Modules.max_extent() == 9, str(Modules.max_extent()))
	# Mirror: the mirrored module is the module at the mirrored anchor with M R M.
	var mirror_ok := true
	for id in MODULE_IDS:
		for r in Modules.ORIENT_COUNT:
			var g := _big_grid(16)
			var g2 := _big_grid(16)
			var a := Vector3i(8, 7, 8)
			Modules.stamp(g, a, id, r)
			var ma := Vector3i(15 - a.x, a.y, a.z)
			Modules.stamp(g2, ma, id, Modules.mirror_x(r))
			if g.count != g2.count:
				mirror_ok = false
			var offs := Modules.footprint(id, r)
			for o in offs:
				var c := a + o
				if g.get_at(c.x, c.y, c.z) != g2.get_at(15 - c.x, c.y, c.z):
					mirror_ok = false
			if g2.rot[g2.index(ma.x, ma.y, ma.z)] != Modules.mirror_x(r):
				mirror_ok = false
	_check("mirror of a module = module at the mirror cell with M R M (all modules, all rotations)", mirror_ok)


# --- stamp, find_anchor, units -----------------------------------------------------------

func _test_stamp_and_find() -> void:
	var g := _big_grid()
	var a := Vector3i(10, 8, 10)
	_check("stamp turret", Modules.stamp(g, a, Blocks.TURRET, 0) and g.count == 9)
	_check("anchor id and rot written, fillers rot 0", g.get_at(a.x, a.y, a.z) == Blocks.TURRET and g.get_at(11, 8, 10) == Blocks.TURRET_BASE)
	var snapshot := g.cells.duplicate()
	var cnt := g.count
	var m0 := g.m
	_check("stamp refuses an overlap and changes nothing", not Modules.stamp(g, a + Vector3i(1, 0, 1), Blocks.ASSEMBLER, 0)
		and g.cells == snapshot and g.count == cnt and is_equal_approx(g.m, m0))
	_check("stamp refuses outside the grid and changes nothing", not Modules.stamp(g, Vector3i(0, 0, 0), Blocks.REFINERY, 0)
		and not Modules.stamp(g, Vector3i(23, 23, 23), Blocks.TURRET, 0) and g.cells == snapshot and g.count == cnt)
	var all_ok := true
	var after_ok := true
	var plain_ok := true
	var rot_ok := true
	for id in MODULE_IDS:
		for r in Modules.ORIENT_COUNT:
			var gg := _big_grid(16)
			var anc := Vector3i(8, 8, 8)
			if not Modules.stamp(gg, anc, id, r):
				all_ok = false
				continue
			if gg.rot[gg.index(anc.x, anc.y, anc.z)] != r:
				rot_ok = false
			var offs := Modules.footprint(id, r)
			var ids := Modules.footprint_ids(id)
			for k in offs.size():
				var c := anc + offs[k]
				if ids[k] == Blocks.LIGHT:
					if Modules.find_anchor(gg, c) != anc:
						plain_ok = false
					continue
				if Modules.find_anchor(gg, c) != anc:
					all_ok = false
			if Modules.module_cells(gg, anc).size() != offs.size() or not is_equal_approx(Modules.intact_fraction(gg, anc), 1.0):
				all_ok = false
			# the anchor dies: the fillers are orphans
			gg.set_index(gg.index(anc.x, anc.y, anc.z), 0)
			for k in range(1, offs.size()):
				var c2 := anc + offs[k]
				if Modules.find_anchor(gg, c2) != Modules.NONE:
					after_ok = false
	_check("stamp works in all 24 orientations for every module", all_ok)
	_check("anchor rot stored", rot_ok)
	_check("find_anchor from every filler and the anchor itself", all_ok)
	_check("find_anchor is NONE after the anchor dies (orphans)", after_ok)
	_check("find_anchor resolves LIGHT pillar tops to the shipyard", plain_ok)
	var hg := _big_grid()
	hg.set_at(5, 5, 5, Blocks.HULL)
	_check("find_anchor: plain cell and air are NONE", Modules.find_anchor(hg, Vector3i(5, 5, 5)) == Modules.NONE
		and Modules.find_anchor(hg, Vector3i(6, 5, 5)) == Modules.NONE)
	var lg := _big_grid()
	lg.set_at(12, 4, 12, Blocks.LIGHT)
	_check("find_anchor: a lone LIGHT is plain", Modules.find_anchor(lg, Vector3i(12, 4, 12)) == Modules.NONE)
	var fp := Modules.footprint(Blocks.TURRET, 0)
	fp.append(Vector3i(9, 9, 9))
	_check("footprint returns a copy", Modules.footprint(Blocks.TURRET, 0).size() == 9)
	# a damaged module
	var dg := _big_grid()
	Modules.stamp(dg, Vector3i(10, 4, 10), Blocks.TURRET, 0)
	dg.set_index(dg.index(11, 4, 10), 0)
	dg.set_index(dg.index(9, 4, 9), 0)
	_check("intact_fraction counts the cells still present", is_equal_approx(Modules.intact_fraction(dg, Vector3i(10, 4, 10)), 7.0 / 9.0)
		and Modules.module_cells(dg, Vector3i(10, 4, 10)).size() == 7)
	_check("find_anchor still works from the remaining fillers", Modules.find_anchor(dg, Vector3i(10, 4, 11)) == Vector3i(10, 4, 10))
	# paint goes on paintable cells only
	var pg := _big_grid()
	Modules.stamp(pg, Vector3i(10, 4, 10), Blocks.SHIPYARD, 0, 7)
	_check("stamp paints the paintable cells (LIGHT) and leaves the rest",
		pg.paint[pg.index(8, 6, 8)] == 7 and pg.get_at(8, 6, 8) == Blocks.LIGHT and pg.paint[pg.index(10, 4, 10)] == 0)


func _test_units_and_grid() -> void:
	var g := _big_grid(30)
	g.set_at(0, 0, 0, Blocks.LASER)
	g.set_at(1, 0, 0, Blocks.LASER)
	Modules.stamp(g, Vector3i(10, 2, 10), Blocks.LASER_M, 0)
	Modules.stamp(g, Vector3i(14, 2, 10), Blocks.LASER_M, 0)
	g.set_at(0, 5, 0, Blocks.THRUSTER)
	Modules.stamp(g, Vector3i(20, 2, 20), Blocks.THRUSTER_M, 0)
	for x in 5:
		g.set_at(x, 9, 0, Blocks.CARGO)
	Modules.stamp(g, Vector3i(4, 2, 20), Blocks.CARGO_M, 0)
	Modules.stamp(g, Vector3i(20, 12, 10), Blocks.REFINERY, 0)
	Modules.stamp(g, Vector3i(4, 12, 4), Blocks.STORAGE, 0)
	Modules.stamp(g, Vector3i(10, 12, 20), Blocks.TURRET, 0)
	_check("units LASER: legacy + modules", Modules.units(g, Blocks.LASER) == 4, str(Modules.units(g, Blocks.LASER)))
	_check("units THRUSTER: 1 legacy + 1 module x 6", Modules.units(g, Blocks.THRUSTER) == 7, str(Modules.units(g, Blocks.THRUSTER)))
	_check("units CARGO: 5 legacy + 1 module x 12", Modules.units(g, Blocks.CARGO) == 17, str(Modules.units(g, Blocks.CARGO)))
	_check("units REFINERY 2, STORAGE 4, TURRET 1", Modules.units(g, Blocks.REFINERY) == 2 and Modules.units(g, Blocks.STORAGE) == 4
		and Modules.units(g, Blocks.TURRET) == 1 and Modules.units(g, Blocks.SHIPYARD) == 0)
	_check("count_of counts anchors only", g.count_of(Blocks.LASER_M) == 2 and g.count_of(Blocks.TURRET) == 1 and g.count_of(Blocks.REFINERY) == 1)
	var an := Modules.anchors(g, Blocks.LASER)
	var sorted_ok := an.size() == 4
	for i in range(1, an.size()):
		if an[i] <= an[i - 1]:
			sorted_ok = false
	_check("anchors: legacy and module cells, sorted padded indices", sorted_ok and g.cells[an[0]] != 0 and g.coords(an[0]) == Vector3i(0, 0, 0))
	_check("anchors of TURRET", Modules.anchors(g, Blocks.TURRET).size() == 1)

	# rot and paint survive grown() and extract(); set_index(0) clears them.
	var s := VoxelGrid.new(6, 6, 6)
	s.set_at(1, 1, 1, Blocks.PLATE, 100, 5, 9)
	s.set_at(2, 1, 1, Blocks.HULL, 128, 0, 3)
	s.set_at(3, 1, 1, Blocks.ANTENNA, 128, 17, 12)
	var gr := s.grown(Vector3i(2, 3, 4), Vector3i(12, 12, 12))
	_check("grown keeps rot and paint", gr.rot[gr.index(3, 4, 5)] == 5 and gr.paint[gr.index(3, 4, 5)] == 9
		and gr.paint[gr.index(4, 4, 5)] == 3 and gr.rot[gr.index(5, 4, 5)] == 17 and gr.paint[gr.index(5, 4, 5)] == 12
		and gr.shade[gr.index(3, 4, 5)] == 100)
	var idx := PackedInt32Array([s.index(1, 1, 1), s.index(3, 1, 1)])
	var ex := s.extract(idx)
	var eg: VoxelGrid = ex["grid"]
	_check("extract keeps rot and paint and clears the source", eg.rot[eg.index(0, 0, 0)] == 5 and eg.paint[eg.index(0, 0, 0)] == 9
		and eg.rot[eg.index(2, 0, 0)] == 17 and eg.paint[eg.index(2, 0, 0)] == 12
		and s.rot[idx[0]] == 0 and s.paint[idx[0]] == 0 and s.paint[s.index(2, 1, 1)] == 3)
	var ci := s.index(2, 1, 1)
	s.set_index(ci, 0)
	_check("set_index(i, 0) clears rot and paint", s.paint[ci] == 0 and s.rot[ci] == 0)
	var snap := MeshSnap.take(gr, 0, 0, 0, 12, 12, 12)
	_check("MeshSnap copies paint", snap.paint.size() == snap.cells.size() and snap.paint[(3 + 1) + snap.px * (4 + 1) + snap.px * (snap.h + 2) * (5 + 1)] == 9)


# --- batch edits on a body ---------------------------------------------------------------

func _on_edited() -> void:
	_edited += 1


func _body(g: VoxelGrid, vs := 1.0) -> VoxelBody:
	var b := VoxelBody.new()
	_holder.add_child(b)
	b.setup(g, vs, false)
	return b


func _test_batch_edits() -> void:
	var g := VoxelGrid.new(10, 6, 10)
	for z in 10:
		for x in 10:
			g.set_at(x, 0, z, Blocks.HULL)
	var b := _body(g)
	_check("body defaults to the world faction", b.faction == FactionKits.WORLD and b.mounts == null)
	# 500 cells beyond the +x edge: one growth, one signal, world positions kept.
	var cells: Array[Vector3i] = []
	var ids := PackedByteArray()
	var rots := PackedByteArray()
	var paints := PackedByteArray()
	for z in 10:
		for y in range(1, 6):
			for x in range(10, 20):
				cells.append(Vector3i(x, y, z))
				ids.append(Blocks.HULL)
				rots.append(0)
				paints.append(y)
	var keep := Vector3i(3, 0, 3)
	var keep_world := b.cell_center_world(keep)
	var probe := Vector3i(12, 3, 4)
	var probe_world := b.cell_center_world(probe)
	_edited = 0
	b.cells_edited.connect(_on_edited)
	var placed := b.place_cells(cells, ids, rots, paints)
	_check("place_cells placed all 500", placed == 500 and b.grid.count == 100 + 500, "placed %d count %d" % [placed, b.grid.count])
	_check("place_cells emits cells_edited once", _edited == 1, str(_edited))
	_check("the grid grew", b.grid.sx > 10)
	var kc := b.world_to_cell(keep_world)
	_check("existing cells keep their world position across the growth", b.grid.get_at(kc.x, kc.y, kc.z) == Blocks.HULL)
	var pc := b.world_to_cell(probe_world)
	_check("new cells land at their world position, with paint", b.grid.get_at(pc.x, pc.y, pc.z) == Blocks.HULL
		and b.grid.paint[b.grid.index(pc.x, pc.y, pc.z)] == 3)
	_check("mass follows", absf(b.grid.m - 600.0 * Blocks.MASS[Blocks.HULL]) < 0.01)
	# occupied cells are skipped; nothing placed, no signal
	_edited = 0
	var inside: Array[Vector3i] = [b.world_to_cell(keep_world)]
	var none := b.place_cells(inside, PackedByteArray([Blocks.HULL]), PackedByteArray([0]), PackedByteArray([0]))
	_check("occupied cells are skipped, no signal", none == 0 and _edited == 0, "placed %d, signals %d" % [none, _edited])

	# rot goes with module cells
	var mg := VoxelGrid.new(8, 8, 8)
	for x in 8:
		mg.set_at(x, 0, 0, Blocks.HULL)
	var mb := _body(mg)
	var one: Array[Vector3i] = [Vector3i(2, 1, 0)]
	mb.place_cells(one, PackedByteArray([Blocks.ANTENNA]), PackedByteArray([9]), PackedByteArray([4]))
	var mc := mb.world_to_cell(mb.cell_center_world(Vector3i(2, 1, 0)))
	_check("place_cells without growth keeps rot and paint", mb.grid.rot[mb.grid.index(2, 1, 0)] == 9 and mb.grid.paint[mb.grid.index(2, 1, 0)] == 4 and mc == Vector3i(2, 1, 0))

	# remove_cells
	var rm: Array[Vector3i] = [Vector3i(2, 1, 0), Vector3i(2, 1, 0), Vector3i(5, 5, 5), Vector3i(1, 0, 0)]
	var count_before := mb.grid.count
	_edited = 0
	mb.cells_edited.connect(_on_edited)
	var old := mb.remove_cells(rm)
	_check("remove_cells returns old ids (0 for empty or repeated)", old == PackedByteArray([Blocks.ANTENNA, 0, 0, Blocks.HULL]), str(old))
	_check("remove_cells: one signal, cells gone, rot and paint cleared", _edited == 1 and mb.grid.count == count_before - 2
		and mb.grid.rot[mb.grid.index(2, 1, 0)] == 0 and mb.grid.paint[mb.grid.index(2, 1, 0)] == 0)

	# set_paint
	var pg := VoxelGrid.new(6, 2, 6)
	pg.set_at(0, 0, 0, Blocks.CORE)
	for x in range(1, 6):
		pg.set_at(x, 0, 0, Blocks.HULL)
	var pb := _body(pg)
	pb.cells_edited.connect(_on_edited)
	_edited = 0
	var pcells: Array[Vector3i] = [Vector3i(0, 0, 0), Vector3i(1, 0, 0), Vector3i(2, 0, 0), Vector3i(0, 1, 1)]
	var painted := pb.set_paint(pcells, 5)
	_check("set_paint paints paintable cells only, one signal", painted == 2 and _edited == 1
		and pb.grid.paint[pb.grid.index(1, 0, 0)] == 5 and pb.grid.paint[pb.grid.index(0, 0, 0)] == 0, "painted %d" % painted)
	_check("set_paint clamps the index", pb.set_paint(pcells, 99) == 2 and pb.grid.paint[pb.grid.index(1, 0, 0)] == 15)

	# would_disconnect_cells: a line with an anchor on the left; a bridge pair.
	var lg := VoxelGrid.new(9, 1, 1)
	for x in 9:
		lg.set_at(x, 0, 0, Blocks.HULL, 128, 0, 2)
	lg.rot[lg.index(5, 0, 0)] = 7
	var line := _body(lg)
	line.anchor = lg.index(0, 0, 0)
	var hp_before := lg.hp.duplicate()
	var rot_before := lg.rot.duplicate()
	var paint_before := lg.paint.duplicate()
	var bridge: Array[Vector3i] = [Vector3i(3, 0, 0), Vector3i(4, 0, 0)]
	var tip: Array[Vector3i] = [Vector3i(8, 0, 0), Vector3i(7, 0, 0)]
	var anchor_cell: Array[Vector3i] = [Vector3i(0, 0, 0), Vector3i(1, 0, 0)]
	var empty_cells: Array[Vector3i] = [Vector3i(0, 0, 5)]
	_check("would_disconnect_cells true for a bridge pair", line.would_disconnect_cells(bridge))
	_check("would_disconnect_cells false for the tip", not line.would_disconnect_cells(tip))
	_check("would_disconnect_cells true when the anchor is in the list", line.would_disconnect_cells(anchor_cell))
	_check("would_disconnect_cells false for air", not line.would_disconnect_cells(empty_cells))
	_check("would_disconnect_cells leaves ids, hp, rot, paint and mass untouched", lg.count == 9 and lg.hp == hp_before
		and lg.rot == rot_before and lg.paint == paint_before and absf(lg.m - 9.0 * Blocks.MASS[Blocks.HULL]) < 0.001)
	var single_rot := Vector3i(5, 0, 0)
	_check("would_disconnect on one cell keeps rot", line.would_disconnect(single_rot) and lg.rot[lg.index(5, 0, 0)] == 7)
	# a ring: one removed cell never splits it, two opposite cells do
	var rg := VoxelGrid.new(3, 1, 3)
	for z in 3:
		for x in 3:
			if x != 1 or z != 1:
				rg.set_at(x, 0, z, Blocks.HULL)
	var ring := _body(rg)
	ring.anchor = rg.index(0, 0, 0)
	var rpair: Array[Vector3i] = [Vector3i(1, 0, 0), Vector3i(1, 0, 2)]
	var rone: Array[Vector3i] = [Vector3i(1, 0, 0)]
	_check("a ring minus one cell stays whole, minus two opposite cells splits", not ring.would_disconnect_cells(rone) and ring.would_disconnect_cells(rpair))

	# ensure_bounds
	var eg := VoxelGrid.new(4, 4, 4)
	eg.set_at(1, 1, 1, Blocks.HULL)
	var eb := _body(eg)
	var inside_shift := eb.ensure_bounds(Vector3i(0, 0, 0), Vector3i(3, 3, 3))
	_check("ensure_bounds inside: zero shift, no growth", inside_shift == Vector3i.ZERO and eb.grid.sx == 4)
	var w1 := eb.cell_center_world(Vector3i(1, 1, 1))
	var shift := eb.ensure_bounds(Vector3i(-3, 0, 0), Vector3i(9, 2, 2))
	var c1 := eb.world_to_cell(w1)
	_check("ensure_bounds: one growth, shift reported, cells keep their position", shift.x >= 3 and eb.grid.sx >= 9 + shift.x + 1
		and eb.grid.get_at(c1.x, c1.y, c1.z) == Blocks.HULL and c1 == Vector3i(1, 1, 1) + shift, "shift %s c1 %s size %d" % [shift, c1, eb.grid.sx])

	# pieces inherit the faction; voxels_changed once per tick with damage
	var sg := VoxelGrid.new(15, 1, 1)
	for x in 15:
		sg.set_at(x, 0, 0, Blocks.HULL)
	var sb := _body(sg)
	sb.faction = FactionKits.PIRATE
	sb.anchor = sg.index(0, 0, 0)
	var changed_n := [0]
	sb.voxels_changed.connect(func() -> void: changed_n[0] = (changed_n[0] as int) + 1)
	sb.damage_sphere(sb.cell_center_world(Vector3i(7, 0, 0)), 0.6, 500.0, 1.0, 1.0)
	sb._physics_process(1.0 / 30.0)
	var pieces := 0
	var all_pirate := true
	for ch in _holder.get_children():
		if ch is VoxelBody and (ch as VoxelBody).source_body == sb:
			pieces += 1
			if (ch as VoxelBody).faction != FactionKits.PIRATE:
				all_pirate = false
	_check("split piece inherits the faction", pieces >= 1 and all_pirate, "pieces %d" % pieces)
	_check("voxels_changed emitted once for the tick", (changed_n[0] as int) == 1, str(changed_n[0]))


# --- clips -------------------------------------------------------------------------------

func _test_clip() -> void:
	var g := _big_grid(30)
	g.set_at(2, 1, 2, Blocks.CORE)
	for x in range(1, 12):
		for z in range(1, 6):
			g.set_at(x, 0, z, Blocks.HULL, 128, 0, 0)
	g.set_at(3, 0, 3, Blocks.PLATE, 128, 0, 6)
	Modules.stamp(g, Vector3i(5, 1, 3), Blocks.TURRET, Modules.from_face(Vector3i.UP, 1), 0)
	g.set_at(9, 1, 2, Blocks.ANTENNA, 128, Modules.from_face(Vector3i.RIGHT, 2), 11)
	g.set_at(10, 1, 2, Blocks.ROCK)
	var clip := VoxelClip.from_region(g, Vector3i(1, 0, 1), Vector3i(11, 3, 5))
	_check("from_region: size and name", clip != null and clip.size == Vector3i(11, 4, 5), str(clip.size if clip != null else Vector3i.ZERO))
	# 11*5 hull-ish floor cells (one PLATE) + 9 turret + 1 antenna; CORE and ROCK are not in the box/clip
	_check("from_region: no CORE, rock or ore", clip.ids.count(Blocks.CORE) == 0 and clip.ids.count(Blocks.ROCK) == 0)
	_check("from_region: count", clip.count() == 55 + 9 + 1, str(clip.count()))
	_check("from_region: module intact, antenna keeps rot and paint", clip.ids.count(Blocks.TURRET_BASE) == 8 and clip.ids.count(Blocks.TURRET) == 1
		and clip.ids.count(Blocks.ANTENNA) == 1)
	# round trip through JSON text
	clip.name = "Test Bau"
	var text := JSON.stringify(clip.to_dict())
	var back := VoxelClip.from_dict(JSON.parse_string(text) as Dictionary)
	_check("clip round trip (JSON)", back != null and back.name == "Test Bau" and back.size == clip.size and back.ids == clip.ids
		and back.rots == clip.rots and back.paints == clip.paints)
	_check("to_dict carries version, name, size, data", clip.to_dict().has("version") and clip.to_dict().has("data") and (clip.to_dict()["size"] as Array).size() == 3)
	# rotation
	var r4 := clip.rotated_y(4)
	_check("rotated_y(4) equals the original", r4.size == clip.size and r4.ids == clip.ids and r4.rots == clip.rots and r4.paints == clip.paints)
	_check("rotated_y(0) is a copy", clip.rotated_y(0) != clip and clip.rotated_y(0).ids == clip.ids)
	var r1 := clip.rotated_y(1)
	_check("rotated_y swaps x and z", r1.size == Vector3i(clip.size.z, clip.size.y, clip.size.x))
	_check("rotated_y(-1) == rotated_y(3), and (1) then (3) is identity", clip.rotated_y(-1).ids == clip.rotated_y(3).ids
		and clip.rotated_y(1).rotated_y(3).ids == clip.ids and clip.rotated_y(1).rotated_y(3).rots == clip.rots)
	# L shape, hand computed: (x,y,z) -> (z, y, sx - 1 - x) with sx = 3
	var l := VoxelClip.new()
	l.size = Vector3i(3, 1, 2)
	l.ids.resize(6)
	l.rots.resize(6)
	l.paints.resize(6)
	for p: Vector3i in [Vector3i(0, 0, 0), Vector3i(1, 0, 0), Vector3i(2, 0, 0), Vector3i(0, 0, 1)]:
		l.ids[p.x + 3 * (p.y + 1 * p.z)] = Blocks.HULL
	var lr := l.rotated_y(1)
	var got := {}
	for z in lr.size.z:
		for x in lr.size.x:
			if lr.ids[x + lr.size.x * z] != 0:
				got[Vector3i(x, 0, z)] = true
	var want := {Vector3i(0, 0, 2): true, Vector3i(0, 0, 1): true, Vector3i(0, 0, 0): true, Vector3i(1, 0, 2): true}
	_check("rotated_y(1) of an L shape matches the hand-computed set", lr.size == Vector3i(2, 1, 3) and got == want, str(got.keys()))
	# the module turns rigidly: paste the rotated clip into a fresh grid and read it back as whole modules
	var tg := _big_grid(30)
	var cl_cells := r1.cells_at(Vector3i(4, 2, 4))
	var cc: Array[Vector3i] = cl_cells["cells"]
	var cids: PackedByteArray = cl_cells["ids"]
	var crots: PackedByteArray = cl_cells["rots"]
	var cpaints: PackedByteArray = cl_cells["paints"]
	for k in cc.size():
		tg.set_at(cc[k].x, cc[k].y, cc[k].z, cids[k], 128, crots[k], cpaints[k])
	var back2 := VoxelClip.from_region(tg, Vector3i(4, 2, 4), Vector3i(4, 2, 4) + r1.size - Vector3i.ONE)
	_check("rotated module is a whole module again (from_region keeps it)", back2 != null and back2.count() == r1.count() and back2.ids == r1.ids and back2.rots == r1.rots)
	var anchor_rot := 0
	for i in r1.ids.size():
		if r1.ids[i] == Blocks.TURRET:
			anchor_rot = r1.rots[i]
	_check("anchor rot becomes yaw_turn(rot, 1)", anchor_rot == Modules.yaw_turn(Modules.from_face(Vector3i.UP, 1), 1), str(anchor_rot))
	# partial modules are dropped
	var part := VoxelClip.from_region(g, Vector3i(1, 0, 1), Vector3i(5, 3, 5))  # turret needs x 4..6
	_check("partial module (box cuts it) is dropped entirely", part.ids.count(Blocks.TURRET) == 0 and part.ids.count(Blocks.TURRET_BASE) == 0)
	var dmg := _big_grid(30)
	Modules.stamp(dmg, Vector3i(5, 1, 3), Blocks.TURRET, 0)
	dmg.set_index(dmg.index(6, 1, 3), 0)
	var dc := VoxelClip.from_region(dmg, Vector3i(0, 0, 0), Vector3i(10, 5, 10))
	_check("a module with a missing filler is dropped", dc.count() == 0, str(dc.count()))
	var orphan := _big_grid(30)
	Modules.stamp(orphan, Vector3i(5, 1, 3), Blocks.TURRET, 0)
	orphan.set_index(orphan.index(5, 1, 3), 0)
	_check("orphan fillers are dropped", VoxelClip.from_region(orphan, Vector3i.ZERO, Vector3i(10, 5, 10)).count() == 0)
	_check("from_region over MAX_DIM is null", VoxelClip.from_region(g, Vector3i.ZERO, Vector3i(VoxelClip.MAX_DIM, 1, 1)) == null)
	# cost: anchors and plain blocks; fillers and shipyard LIGHT members free
	var cg := _big_grid(30)
	Modules.stamp(cg, Vector3i(5, 1, 5), Blocks.SHIPYARD, 0)
	var syc := VoxelClip.from_region(cg, Vector3i(0, 0, 0), Vector3i(10, 5, 10))
	_check("shipyard clip costs exactly the shipyard", syc.cost() == Economy.cost_of(Blocks.SHIPYARD), str(syc.cost()))
	cg.set_at(1, 1, 1, Blocks.HULL)
	cg.set_at(1, 1, 2, Blocks.HULL)
	var tc := VoxelClip.from_region(cg, Vector3i(0, 0, 0), Vector3i(10, 5, 10)).cost()
	_check("cost adds plain blocks", is_equal_approx(tc.get(Economy.STEEL, 0.0) as float, 22.0), str(tc))
	# paste_origin
	_check("paste_origin up: centred across, from c along the normal", VoxelClip.paste_origin(Vector3i(10, 5, 10), Vector3i.UP, Vector3i(3, 2, 3)) == Vector3i(9, 5, 9))
	_check("paste_origin negative normal ends at c", VoxelClip.paste_origin(Vector3i(10, 5, 10), Vector3i.LEFT, Vector3i(4, 3, 3)) == Vector3i(7, 4, 9))
	# bad input
	var good := clip.to_dict()
	var bad1 := good.duplicate()
	bad1["version"] = 2
	var bad2 := good.duplicate()
	bad2["size"] = [0, 4, 5]
	var bad3 := good.duplicate()
	bad3["size"] = [VoxelClip.MAX_DIM + 1, 4, 5]
	var bad4 := good.duplicate()
	bad4["size"] = [11, 4, 6]  # data too short for the size
	var bad5 := good.duplicate()
	bad5["data"] = "AAAAAAAAAAAA"
	var small := VoxelClip.new()
	small.size = Vector3i(2, 1, 1)
	small.ids = PackedByteArray([Blocks.COUNT, 0])
	small.rots = PackedByteArray([0, 0])
	small.paints = PackedByteArray([0, 0])
	var bad6 := small.to_dict()
	small.ids = PackedByteArray([Blocks.HULL, 0])
	small.rots = PackedByteArray([Pieces.MAX_CODE + 1, 0])
	var bad7 := small.to_dict()
	small.rots = PackedByteArray([0, 0])
	small.paints = PackedByteArray([16, 0])
	var bad8 := small.to_dict()
	_check("from_dict rejects wrong version", VoxelClip.from_dict(bad1) == null)
	_check("from_dict rejects zero and oversize dimensions", VoxelClip.from_dict(bad2) == null and VoxelClip.from_dict(bad3) == null)
	_check("from_dict rejects a wrong data length", VoxelClip.from_dict(bad4) == null)
	_check("from_dict rejects garbage data and empty dictionaries", VoxelClip.from_dict(bad5) == null and VoxelClip.from_dict({}) == null)
	_check("from_dict rejects unknown id, orientation and paint", VoxelClip.from_dict(bad6) == null and VoxelClip.from_dict(bad7) == null and VoxelClip.from_dict(bad8) == null)
	var mg := clip.mesh_grid()
	_check("mesh_grid has the clip's cells", mg.count == clip.count() and mg.sx == clip.size.x and mg.count_of(Blocks.TURRET) == 1)


# --- kits and mesh slots -----------------------------------------------------------------

func _vec_is_colour(v: Variant, c: Color) -> bool:
	if not (v is Vector3):
		return false
	var vv := v as Vector3
	return absf(vv.x - c.r) < 0.001 and absf(vv.y - c.g) < 0.001 and absf(vv.z - c.b) < 0.001


func _test_kits_and_slots() -> void:
	var loaded := true
	for id in FactionKits.COUNT:
		var k := FactionKits.get_kit(id)
		if k == null or k.id != id or k.display_name == "" or k.sheet == "" or k.mesh_set == "":
			loaded = false
	_check("every kit loads with id, name, sheet and mesh set", loaded)
	_check("get_kit is cached and falls back to world", FactionKits.get_kit(1) == FactionKits.get_kit(1) and FactionKits.get_kit(99) == FactionKits.get_kit(FactionKits.WORLD))
	var p := FactionKits.get_kit(FactionKits.PLAYER)
	var r := FactionKits.get_kit(FactionKits.PIRATE)
	_check("player palette: steel grey, teal accent", p.base.is_equal_approx(Color(0.40, 0.40, 0.41)) and p.accent.is_equal_approx(Color(0.10, 0.56, 0.60))
		and p.emissive.is_equal_approx(Color(0.35, 0.90, 1.0)))
	_check("pirate palette: black, dark red, red", r.base.is_equal_approx(Color(0.08, 0.07, 0.08)) and r.accent.is_equal_approx(Color(0.85, 0.08, 0.06)) and is_equal_approx(r.roughness, 0.85))
	_check("kit palette lists its colours plus warning", p.palette().size() == 7 and p.palette().has(Roles.WARNING) and p.palette()[0] == p.base)
	var layers_ok := true
	var mats_ok := true
	for id in FactionKits.COUNT:
		var k := FactionKits.get_kit(id)
		var rl := k.role_layer()
		if rl.size() != Roles.ROLE_COUNT:
			layers_ok = false
		for v in rl:
			if v < 0 or v >= TileLibrary.LAYER_COUNT:
				layers_ok = false
		for role in Roles.ROLE_COUNT:
			if not (k.mesh_material(role) is Material) or k.mesh_material(role) != k.mesh_material(role):
				mats_ok = false
	_check("role_layer: ROLE_COUNT valid layers per kit", layers_ok)
	_check("pirate hull uses the pirate tile", r.role_layer()[Roles.HULL] == TileLibrary.layer_of("pirate", Roles.HULL) and p.role_layer()[Roles.HULL] == TileLibrary.layer_of("player", Roles.HULL) and r.role_layer()[Roles.HULL] != p.role_layer()[Roles.HULL])
	_check("mesh_material: a cached material per role", mats_ok)
	var glow := p.mesh_material(Roles.WEAPON) as ShaderMaterial
	_check("weapon material glows red by function", glow != null and _vec_is_colour(glow.get_shader_parameter("glow_colour"), (Roles.GLOW_COLOUR[Roles.WEAPON] as Color).srgb_to_linear()))

	# MeshSlots
	MeshSlots.clear_cache()
	MeshSlots.dir_override = "user://test_meshes_w0/"
	var shared := MeshSlots.dir_override
	DirAccess.make_dir_recursive_absolute(shared + "player")
	var box_small := BoxMesh.new()
	box_small.size = Vector3(1, 1, 1)
	var box_big := BoxMesh.new()
	box_big.size = Vector3(3, 3, 3)
	var made := ArrayMesh.new()
	MeshSlots.register("tp_builder", func() -> Mesh: return made)
	_check("fallback to the registered builder", MeshSlots.get_mesh("tp_builder", FactionKits.PLAYER) == made)
	_check("no GLB, no builder: null", MeshSlots.get_mesh("tp_unknown", FactionKits.PLAYER) == null)
	_write_glb(box_small, shared + "tp_glb.glb")
	MeshSlots.register("tp_glb", func() -> Mesh: return made)
	var m1 := MeshSlots.get_mesh("tp_glb", FactionKits.PLAYER)
	_check("a GLB in the slot replaces the builder", m1 != null and m1 != made and m1.get_aabb().size.is_equal_approx(Vector3(1, 1, 1)), str(m1.get_aabb().size if m1 != null else null))
	_check("meshes are cached", MeshSlots.get_mesh("tp_glb", FactionKits.PLAYER) == m1)
	_write_glb(box_big, shared + "player/tp_glb.glb")
	MeshSlots.clear_cache()
	var m2 := MeshSlots.get_mesh("tp_glb", FactionKits.PLAYER)
	var m3 := MeshSlots.get_mesh("tp_glb", FactionKits.PIRATE)
	_check("kit mesh set wins over the shared GLB", m2 != null and m2.get_aabb().size.is_equal_approx(Vector3(3, 3, 3)))
	_check("other kits fall back to the shared GLB", m3 != null and m3.get_aabb().size.is_equal_approx(Vector3(1, 1, 1)))
	_write_glb(box_small, shared + "tp_scaled.glb")
	var sf := FileAccess.open(shared + "tp_scaled.json", FileAccess.WRITE)
	sf.store_string('{"scale": 2.0, "offset": [0, 1, 0]}')
	sf.close()
	var m4 := MeshSlots.get_mesh("tp_scaled", FactionKits.WORLD)
	_check("sidecar json scales and offsets the mesh", m4 != null and m4.get_aabb().size.is_equal_approx(Vector3(2, 2, 2)) and m4.get_aabb().get_center().is_equal_approx(Vector3(0, 1, 0)),
		str(m4.get_aabb() if m4 != null else null))
	# surface roles by name
	var am := ArrayMesh.new()
	for sname: String in ["metal", "accent", "glow", "Glow_Throat"]:
		var arrays: Array = []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(0, 0, 0), Vector3(1, 0, 0), Vector3(0, 1, 0)])
		am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		am.surface_set_name(am.get_surface_count() - 1, sname)
	_check("surface_role: metal -> MOUNT_METAL, accent -> ACCENT, glow -> the function role",
		MeshSlots.surface_role(am, 0, Roles.THRUSTER) == Roles.MOUNT_METAL and MeshSlots.surface_role(am, 1, Roles.THRUSTER) == Roles.ACCENT
		and MeshSlots.surface_role(am, 2, Roles.THRUSTER) == Roles.THRUSTER and MeshSlots.surface_role(am, 3, Roles.WEAPON) == Roles.WEAPON)
	# clean up
	for f: String in ["tp_glb.glb", "tp_scaled.glb", "tp_scaled.json", "player/tp_glb.glb"]:
		DirAccess.remove_absolute(shared + f)
	DirAccess.remove_absolute(shared + "player")
	DirAccess.remove_absolute(shared)
	MeshSlots.dir_override = ""
	MeshSlots.unregister("tp_builder")
	MeshSlots.unregister("tp_glb")
	MeshSlots.clear_cache()


func _write_glb(mesh: Mesh, path: String) -> void:
	var node := Node3D.new()
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	node.add_child(mi)
	mi.owner = node
	var doc := GLTFDocument.new()
	var state := GLTFState.new()
	var err := doc.append_from_scene(node, state)
	if err == OK:
		err = doc.write_to_filesystem(state, path)
	node.free()
	_check("wrote test GLB " + path.get_file(), err == OK, error_string(err))


# --- mount stub --------------------------------------------------------------------------

func _test_mounts() -> void:
	var g := VoxelGrid.new(20, 12, 20)
	for z in 20:
		for x in 20:
			g.set_at(x, 0, z, Blocks.S_HULL)
	Modules.stamp(g, Vector3i(5, 1, 5), Blocks.TURRET, 0)
	Modules.stamp(g, Vector3i(14, 1, 14), Blocks.TURRET, 0)
	Modules.stamp(g, Vector3i(10, 1, 10), Blocks.LASER_M, 0)
	Modules.stamp(g, Vector3i(15, 1, 5), Blocks.THRUSTER_M, 0)
	Modules.stamp(g, Vector3i(5, 1, 14), Blocks.REFINERY, 0)
	var b := _body(g, 2.0)
	var ms := MountSystem.attach(b)
	_check("attach sets body.mounts and is idempotent", b.mounts == ms and MountSystem.attach(b) == ms and ms.get_parent() == b)
	_check("mounts counted by key", ms.count("turret") == 2 and ms.count("laser") == 1 and ms.count("thruster") == 1 and ms.count("") == 0)
	var tur := Modules.anchors(g, Blocks.TURRET)
	_check("anchors_of matches Modules.anchors", ms.anchors_of("turret") == tur)
	var rest := ms.muzzle_world(tur[0])
	var c := b.cell_center_world(Vector3i(5, 1, 5))
	_check("muzzle_world is the rest muzzle", rest.distance_to(c + Vector3(0, 1.6, -1.8) * 2.0) < 1e-4, str(rest - c))
	ms.set_aim(tur[0], Vector3(100, 0, 0))
	_check("aim bookkeeping: set, read, clear", ms.has_aim(tur[0]) and (ms.aim_point(tur[0]) as Vector3) == Vector3(100, 0, 0))
	ms.clear_aim(tur[0])
	_check("clear_aim forgets the aim", not ms.has_aim(tur[0]))
	var thr := Modules.anchors(g, Blocks.THRUSTER)
	ms.set_aim(thr[0], Vector3.ONE)
	_check("set_aim ignored for static mounts", not ms.has_aim(thr[0]))
	_check("aim_error_deg stub is 0", ms.aim_error_deg(tur[0]) == 0.0)
	ms.set_engine(2.0)
	_check("set_engine clamps", ms.engine_level == 1.0)
	# growth: an aim survives by body-local position
	ms.set_aim(tur[1], Vector3(1, 2, 3))
	var w_before := ms.muzzle_world(tur[1])
	var filler_w := b.cell_center_world(Vector3i(6, 1, 5))
	var anchor_w := b.cell_center_world(Vector3i(5, 1, 5))
	var grow: Array[Vector3i] = [Vector3i(-3, 0, 0)]
	b.place_cells(grow, PackedByteArray([Blocks.S_HULL]), PackedByteArray([0]), PackedByteArray([0]))
	var tur2 := Modules.anchors(b.grid, Blocks.TURRET)
	var found := -1
	for ti in tur2:
		if ms.has_aim(ti) and (ms.aim_point(ti) as Vector3) == Vector3(1, 2, 3):
			found = ti
	_check("after a growth the index changes, the aim and the muzzle stay", tur2.size() == 2 and found >= 0 and found != tur[1]
		and ms.count("turret") == 2 and ms.muzzle_world(found).distance_to(w_before) < 1e-4, "found %d old %d" % [found, tur[1]])
	# destroying the anchor ends the mount, a filler does not
	b.remove_cell(b.world_to_cell(filler_w))
	_check("filler destroyed: mount stays", ms.count("turret") == 2)
	b.remove_cell(b.world_to_cell(anchor_w))
	_check("anchor destroyed: mount gone (rescan on cells_edited)", ms.count("turret") == 1 and ms.count("laser") == 1)
	# a body with every block id meshes without errors
	var ag := VoxelGrid.new(Blocks.COUNT, 2, 2)
	for id in range(1, Blocks.COUNT):
		ag.set_at(id, 0, 0, id, 128, 0, id % 16)
		ag.set_at(id, 1, 0, Blocks.HULL)
	var ab := _body(ag)
	ab.flush_meshing()
	_check("a body with every block id meshes", ab.chunk_meshes().size() >= 1)


# --- economy and input -------------------------------------------------------------------

func _test_economy_and_input() -> void:
	var st: Array[int] = []
	for grp in Economy.STATION_GROUPS:
		st.append_array(grp["ids"] as Array[int])
	var sh: Array[int] = []
	for grp in Economy.SHIP_GROUPS:
		sh.append_array(grp["ids"] as Array[int])
	_check("flat palettes are the concatenated groups", st == Economy.STATION_PALETTE and sh == Economy.SHIP_PALETTE)
	_check("five groups each (Combat 2 adds Weapons and Defense), named", Economy.STATION_GROUPS.size() == 5 and Economy.SHIP_GROUPS.size() == 5
		and Economy.STATION_GROUPS[1]["name"] == "Modules" and Economy.STATION_GROUPS[2]["name"] == "Weapons"
		and Economy.SHIP_GROUPS[3]["name"] == "Defense")
	var all_priced := true
	for id in Economy.STATION_PALETTE + Economy.SHIP_PALETTE:
		if not Economy.buildable(id):
			all_priced = false
	_check("every palette block is priced", all_priced)
	var fill_free := true
	for id in Blocks.COUNT:
		if Modules.is_filler(id) and Economy.buildable(id):
			fill_free = false
	_check("fillers have no cost", fill_free)
	_check("legacy LASER, THRUSTER, CARGO keep a cost but leave the palettes", Economy.buildable(Blocks.LASER) and Economy.buildable(Blocks.THRUSTER) and Economy.buildable(Blocks.CARGO)
		and not Economy.SHIP_PALETTE.has(Blocks.LASER) and not Economy.SHIP_PALETTE.has(Blocks.THRUSTER) and not Economy.SHIP_PALETTE.has(Blocks.CARGO))
	_check("module costs from the plan", Economy.cost_of(Blocks.TURRET) == {Economy.STEEL: 6.0, Economy.CRYSTAL: 4.0, Economy.PARTS: 4.0}
		and Economy.cost_of(Blocks.CARGO_M) == {Economy.STEEL: 18.0} and Economy.cost_of(Blocks.ANTENNA) == {Economy.STEEL: 1.0, Economy.PARTS: 1.0}
		and Economy.cost_of(Blocks.LIGHT) == {Economy.STEEL: 1.0, Economy.CRYSTAL: 1.0})
	_check("ship unlock levels", Economy.SHIP_UNLOCK[Blocks.CARGO_M] == 1 and Economy.SHIP_UNLOCK[Blocks.THRUSTER_M] == 2
		and Economy.SHIP_UNLOCK[Blocks.LASER_M] == 3 and Economy.SHIP_UNLOCK[Blocks.TURRET] == 4 and Economy.SHIP_UNLOCK[Blocks.PLATE] == 1)
	var t := Tuning.g()
	_check("Build 2 tuning defaults", t.build_max_cells == 8192 and t.build_box_max_depth == 32 and t.mount_aim_hz == 30.0
		and t.mount_turn_deg == 540.0 and t.mount_fire_align_deg == 20.0 and t.mount_visible_m == 400.0 and t.prop_visibility_end == 260.0
		and t.light_omni_max == 12 and t.light_omni_range == 9.0 and t.light_omni_energy == 1.2 and t.light_cluster_m == 6.0
		and t.light_reassign_s == 0.5 and t.paint_emission_gain == 1.6)
	InputSetup.install()
	var actions: Array[String] = ["build_rotate_left", "build_rotate_right", "build_tool_box", "build_tool_copy", "build_tool_paste",
		"build_tool_paint", "build_colour_next", "build_depth_less", "build_depth_more", "build_group_next", "build_library"]
	var have := true
	for a in actions:
		if not InputMap.has_action(a) or InputMap.action_get_events(a).is_empty():
			have = false
	_check("Build 2 input actions exist with a binding", have)
	var bm := BuildMode.new()
	var seen_tools: Array[int] = []
	bm.tool_changed.connect(func(tl: int) -> void: seen_tools.append(tl))
	var clip := VoxelClip.new()
	bm.set_clipboard(clip)
	_check("BuildMode surface: set_clipboard switches to PASTE", bm.tool == BuildMode.Tool.PASTE and bm.clipboard == clip and seen_tools == [BuildMode.Tool.PASTE])
	bm.yaw = 1
	_check("BuildMode.module_rot uses the yaw", bm.module_rot(Vector3i.UP) == Modules.from_face(Vector3i.UP, 1) and bm.groups().size() == Economy.STATION_GROUPS.size())
	bm.free()
