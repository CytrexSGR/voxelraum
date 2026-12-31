extends SceneTree
const TimingCalib := preload("res://tests/timing_calib.gd")
## NPC stations, gates and wrecks (P3). Run: godot --audio-driver Dummy --headless --path . --script tests/test_npc_station.gd

const KINDS: Array[int] = [0, 1, 2]
const BUILDERS: PackedStringArray = ["shipwrights", "cranefolk", "salvagers", "lumen"]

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
	_run()


## Number of 6-connected pieces of solid cells.
func _pieces(g: VoxelGrid) -> int:
	var seen := PackedByteArray()
	seen.resize(g.cells.size())
	var n := 0
	var stack := PackedInt32Array()
	for i in g.cells.size():
		if g.cells[i] == 0 or seen[i] != 0:
			continue
		n += 1
		seen[i] = 1
		stack.append(i)
		while not stack.is_empty():
			var c := stack[stack.size() - 1]
			stack.resize(stack.size() - 1)
			var p := g.coords(c)
			for d: Vector3i in [Vector3i(1, 0, 0), Vector3i(-1, 0, 0), Vector3i(0, 1, 0), Vector3i(0, -1, 0), Vector3i(0, 0, 1), Vector3i(0, 0, -1)]:
				var q := p + d
				if q.x < 0 or q.y < 0 or q.z < 0 or q.x >= g.sx or q.y >= g.sy or q.z >= g.sz:
					continue
				var j := g.index(q.x, q.y, q.z)
				if g.cells[j] != 0 and seen[j] == 0:
					seen[j] = 1
					stack.append(j)
	return n


func _npc(kind: int, faction: String, seed_value: int, size: int, id := "t") -> NpcStation:
	var g := StationComposer.compose(kind, faction, seed_value, size)
	var s := NpcStation.new()
	_holder.add_child(s)
	s.setup_npc({"id": id, "kind": kind, "faction": faction, "pos": Vector3(0, 0, 0), "yaw": 0.0, "seed": seed_value, "size": size}, g)
	return s


func _run() -> void:
	await process_frame
	VoxelBody.async_meshing = false
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder

	# --- determinism, windows, structure -------------------------------------------------
	for f in BUILDERS:
		for kind in KINDS:
			for size in 2:
				var t0 := Time.get_ticks_usec()
				var a := StationComposer.compose(kind, f, 77, size)
				var ms := float(Time.get_ticks_usec() - t0) / 1000.0
				var b := StationComposer.compose(kind, f, 77, size)
				var tag := "%s kind %d size %d" % [f, kind, size]
				_check("same bytes " + tag, a.cells == b.cells and a.rot == b.rot)
				_check("cells in window " + tag, a.count >= StationComposer.MIN_CELLS[size] and a.count <= StationComposer.MAX_CELLS[size], str(a.count))
				_check("one CORE " + tag, a.count_of(Blocks.CORE) == 1, str(a.count_of(Blocks.CORE)))
				_check("connected " + tag, _pieces(a) == 1, str(_pieces(a)))
				_check("compose time " + tag, ms <= TimingCalib.limit((60.0 if size == 0 else 150.0) * 2.5), "%.1f ms" % ms)
	for size in 2:
		var n1 := StationComposer.compose(3, "pirates", 5, size)
		var n2 := StationComposer.compose(3, "pirates", 5, size)
		_check("nest same bytes size %d" % size, n1.cells == n2.cells)
		_check("nest in window size %d" % size, n1.count >= StationComposer.MIN_CELLS[size] and n1.count <= StationComposer.MAX_CELLS[size], str(n1.count))
		_check("nest one CORE size %d" % size, n1.count_of(Blocks.CORE) == 1)
		_check("nest connected size %d" % size, _pieces(n1) == 1, str(_pieces(n1)))
		_check("nest has turrets size %d" % size, Modules.anchors(n1, Blocks.TURRET).size() >= 4, str(Modules.anchors(n1, Blocks.TURRET).size()))

	# the battery budget must hold for every seed, not one lucky one (review N4: 3 of 40 large nests had no turret)
	for size in 2:
		var weak := 0
		var out := 0
		for sd in range(1, 41):
			var nn := StationComposer.compose(3, "pirates", sd, size)
			if Modules.anchors(nn, Blocks.TURRET).size() < 4:
				weak += 1
			if nn.count < StationComposer.MIN_CELLS[size] or nn.count > StationComposer.MAX_CELLS[size]:
				out += 1
		_check("nest seeds 1-40 all have >= 4 turrets size %d" % size, weak == 0, "%d weak" % weak)
		_check("nest seeds 1-40 all in window size %d" % size, out == 0, "%d outside" % out)

	# anchors keep their footprint
	var ga := StationComposer.compose(1, "shipwrights", 9, 1)
	var broken := 0
	for fam: int in [Blocks.TURRET, Blocks.STORAGE, Blocks.SHIPYARD, Blocks.REFINERY, Blocks.ASSEMBLER]:
		for i in Modules.anchors(ga, fam):
			var c := ga.coords(i)
			var ids := Modules.footprint_ids(fam)
			var fp := Modules.footprint(fam, ga.rot[i])
			for k in fp.size():
				var q := c + fp[k]
				if ga.get_at(q.x, q.y, q.z) != ids[k]:
					broken += 1
	_check("anchor footprints intact", broken == 0, str(broken))

	# worker thread gives the same bytes
	var ref := StationComposer.compose(0, "cranefolk", 31, 0)
	var box: Array = [null]
	var th := Thread.new()
	th.start(func() -> void: box[0] = StationComposer.compose(0, "cranefolk", 31, 0))
	th.wait_to_finish()
	var wg: VoxelGrid = box[0]
	_check("worker thread same bytes", wg != null and wg.cells == ref.cells)

	# --- kit, invulnerability, services ----------------------------------------------------
	var tp := _npc(0, "lumen", 3, 0, "tp")
	_check("kit id on the body", tp.faction == 6, str(tp.faction))
	_check("kit shipwrights", _npc(1, "shipwrights", 3, 0).faction == 3)
	_check("kit cranefolk", _npc(2, "cranefolk", 3, 0).faction == 4)
	_check("kit salvagers", _npc(0, "salvagers", 3, 0).faction == 5)
	_check("core cell marked", tp.anchor >= 0 and tp.grid.cells[tp.anchor] == Blocks.CORE)
	var before := tp.grid.count
	tp.damage_sphere(tp.global_position, 40.0, 1e6, 1.0, 1.0)
	_check("trade post invulnerable", tp.grid.count == before)
	var sy := _npc(1, "shipwrights", 4, 0)
	before = sy.grid.count
	sy.damage_sphere(sy.global_position, 40.0, 1e6, 1.0, 1.0)
	_check("shipyard invulnerable", sy.grid.count == before)
	_check("dock range above base", tp.dock_range() > Tuning.g().dock_range)
	_check("services trade post", Array(tp.services()) == ["trade"], str(tp.services()))
	_check("services shipyard", Array(sy.services()) == ["repair", "kits", "blueprints", "trade"], str(sy.services()))
	var op := _npc(2, "cranefolk", 5, 0)
	_check("services outpost small", Array(op.services()) == ["missions", "blueprints"], str(op.services()))
	var opl := _npc(2, "cranefolk", 5, 1)
	_check("services outpost large", Array(opl.services()) == ["missions", "blueprints", "trade"], str(opl.services()))

	# --- nest -------------------------------------------------------------------------------
	var nest := _npc(3, "pirates", 8, 0, "nest")
	_check("nest services none", nest.services().is_empty())
	_check("nest has a turret system", nest.turrets != null and nest.turrets.team == 1)
	await process_frame
	_check("nest turrets counted", nest.turrets.turret_count() >= 4, str(nest.turrets.turret_count()))
	var fired: Array[int] = [0]
	nest.destroyed.connect(func() -> void: fired[0] += 1)
	var tn0 := nest.turrets.turret_count()
	var tl := nest.turrets.turrets_local.duplicate()
	for lp in tl:
		nest.damage_sphere(nest.to_global(lp), 5.0, 1e6, 1.0, 1.0)
	for i in 6:
		await physics_frame
	nest.turrets.rescan()
	_check("nest loses turrets", nest.turrets.turret_count() < tn0, "%d -> %d" % [tn0, nest.turrets.turret_count()])
	_check("nest not destroyed while the core lives", fired[0] == 0)
	var core_world := nest.to_global(nest.origin_offset + Vector3(nest.grid.coords(nest.anchor)) + Vector3(0.5, 0.5, 0.5))
	nest.damage_sphere(core_world, 4.0, 1e6, 1.0, 1.0)
	for i in 12:
		await physics_frame
	_check("nest emits destroyed once", fired[0] == 1, str(fired[0]))

	# --- variety: the seed changes the layout, wrecks keep most of their section ---------------
	for f in BUILDERS:
		for kind in KINDS:
			for size in 2:
				var seen := {}
				for sd in 12:
					seen[hash(StationComposer.compose(kind, f, sd, size).cells)] = true
				_check("layout depends on the seed %s kind %d size %d" % [f, kind, size], seen.size() >= 8, str(seen.size()))
	for sec: String in ["cranefolk/truss_span", "cranefolk/anchor_pylon", "lumen/gallery_arc", "salvagers/drive_wreck", "shipwrights/hull_section"]:
		var tot := StationComposer._clip_cells(StationComposer._clip(sec))
		var worst := 1.0
		for sd in 10:
			worst = minf(worst, float(StationComposer.compose_wreck(sec, sd).count) / float(tot))
		_check("wreck keeps >= 65 %% of " + sec, worst >= 0.65, str(worst))

	# --- wreck scan ---------------------------------------------------------------------------
	var gs := GameState.new()
	var ev := WorldEvents.new()
	_holder.add_child(ev)
	var scanned_ids: Array[String] = []
	ev.wreck_scanned.connect(func(id: String) -> void: scanned_ids.append(id))
	var ship := Ship.new()
	_holder.add_child(ship)
	ship.setup_ship(Blueprints.player(), 0)
	ship.cargo_cap = 50.0
	var w := _npc(4, "salvagers", 6, 0, "w1")
	w.scanner = ship
	w.state = gs
	w.events = ev
	_check("wreck has no services", w.services().is_empty())
	_check("wreck no core", w.grid.count_of(Blocks.CORE) == 0)
	_check("wreck connected", _pieces(w.grid) == 1, str(_pieces(w.grid)))
	ship.global_position = w.global_position + Vector3(Tuning.g().scan_range + 40.0, 0, 0)
	for i in 30:
		w.tick_scan(0.1)
	_check("no progress out of range", w.scan_progress() == 0.0)
	ship.global_position = w.global_position + Vector3(Tuning.g().scan_range * 0.5, 0, 0)
	w.tick_scan(Tuning.g().scan_time_s * 0.5)
	_check("progress grows in range", absf(w.scan_progress() - 0.5) < 0.01, str(w.scan_progress()))
	for i in 100:
		w.tick_scan(0.1)
	_check("scan completes", w.scan_progress() >= 1.0)
	_check("scan data stored once", is_equal_approx(ship.goods.get(Economy.SCAN_DATA, 0.0) as float, 1.0), str(ship.goods))
	_check("state scanned", gs.scanned.has("w1") and gs.scans_unsold.has("w1"))
	_check("event once", scanned_ids == ["w1"], str(scanned_ids))
	for i in 100:
		w.tick_scan(0.1)
	_check("no second scan", is_equal_approx(ship.goods.get(Economy.SCAN_DATA, 0.0) as float, 1.0) and scanned_ids.size() == 1)
	# a dead ship scans nothing
	var ship3 := Ship.new()
	_holder.add_child(ship3)
	ship3.setup_ship(Blueprints.player(), 0)
	ship3.cargo_cap = 50.0
	var w3 := _npc(4, "salvagers", 8, 0, "w3")
	w3.scanner = ship3
	w3.state = gs
	w3.events = ev
	ship3.global_position = w3.global_position
	ship3.alive = false
	for i in 200:
		w3.tick_scan(0.1)
	_check("dead ship does not scan", w3.scan_progress() == 0.0 and not gs.scanned.has("w3"))
	# full hold
	var ship2 := Ship.new()
	_holder.add_child(ship2)
	ship2.setup_ship(Blueprints.player(), 0)
	ship2.cargo_cap = 5.0
	ship2.put_goods(Economy.FREIGHT, 5.0)
	var w2 := _npc(4, "salvagers", 7, 0, "w2")
	w2.scanner = ship2
	w2.state = gs
	w2.events = ev
	ship2.global_position = w2.global_position
	for i in 100:
		w2.tick_scan(0.1)
	_check("full hold keeps progress", w2.scan_progress() >= 0.99 and not gs.scanned.has("w2"), str(w2.scan_progress()))
	ship2.goods.clear()
	w2.tick_scan(0.1)
	_check("scan finishes once there is room", gs.scanned.has("w2"))

	# --- gates ----------------------------------------------------------------------------------
	for f: String in ["shipwrights", "cranefolk", "salvagers", "lumen", "pirates", ""]:
		var t0 := Time.get_ticks_usec()
		var gg := StationComposer.compose_gate(f, 11, false)
		var ms := float(Time.get_ticks_usec() - t0) / 1000.0
		var g2 := StationComposer.compose_gate(f, 11, false)
		_check("gate same bytes '%s'" % f, gg.cells == g2.cells)
		_check("gate compose time '%s'" % f, ms <= TimingCalib.limit(80.0 * 2.5), "%.1f ms" % ms)
		var gate := Gate.new()
		_holder.add_child(gate)
		gate.setup_gate({"id": "g", "link": 1, "to": 2, "pos": Vector3(1000, 0, 0), "basis": Basis.IDENTITY, "faction": f, "seed": 11}, gg)
		_check("gate opening >= 70 m '%s'" % f, gate.ring_radius() * 2.0 >= 70.0, str(gate.ring_radius()))
		var c := gate.global_position
		var r := gate.ring_radius()
		_check("passes through centre '%s'" % f, gate.passes(c + Vector3(0, 0, 20), c + Vector3(0, 0, -20)))
		_check("passes reversed '%s'" % f, gate.passes(c + Vector3(0, 0, -20), c + Vector3(0, 0, 20)))
		_check("passes inside 0.9 r '%s'" % f, gate.passes(c + Vector3(r * 0.8, 0, 20), c + Vector3(r * 0.8, 0, -20)))
		_check("misses outside the ring '%s'" % f, not gate.passes(c + Vector3(r * 1.2, 0, 20), c + Vector3(r * 1.2, 0, -20)))
		_check("parallel to the ring does not pass '%s'" % f, not gate.passes(c + Vector3(-10, 0, 5), c + Vector3(10, 0, 5)))
		_check("same side does not pass '%s'" % f, not gate.passes(c + Vector3(0, 0, 20), c + Vector3(0, 0, 5)))
		var ex := gate.exit_transform()
		_check("exit 120 m in front '%s'" % f, absf(ex.origin.distance_to(c) - 120.0) < 0.01)
		_check("exit outside the grid '%s'" % f, ex.origin.distance_to(c) > Vector3(gg.sx, gg.sy, gg.sz).length() * 0.5, str(Vector3(gg.sx, gg.sy, gg.sz)))
		var cnt := gate.grid.count
		gate.damage_sphere(c, 80.0, 1e6, 1.0, 1.0)
		_check("gate invulnerable '%s'" % f, gate.grid.count == cnt)
		gate.set_lane_state(1, "Needs standing 20")
		_check("locked label '%s'" % f, gate.get_node("Label") is Label3D and (gate.get_node("Label") as Label3D).visible)
		gate.set_lane_state(0, "")
		_check("open shows film '%s'" % f, (gate.get_node("Film") as MeshInstance3D).visible)
		gate.set_lane_state(2, "")
		_check("damaged hides film '%s'" % f, not (gate.get_node("Film") as MeshInstance3D).visible)
	var dg := StationComposer.compose_gate("cranefolk", 11, true)
	var og := StationComposer.compose_gate("cranefolk", 11, false)
	_check("damaged gate has fewer cells", dg.count < og.count, "%d vs %d" % [dg.count, og.count])
	var dgate := Gate.new()
	_holder.add_child(dgate)
	dgate.setup_gate({"id": "d", "link": 1, "to": 2, "pos": Vector3.ZERO, "basis": Basis.IDENTITY, "faction": "cranefolk", "seed": 11}, dg)
	_check("damaged gate still wide", dgate.ring_radius() * 2.0 >= 70.0, str(dgate.ring_radius()))
	var kit_ok := Gate.kit_of("lumen") == 6 and Gate.kit_of("") == 1 and Gate.kit_of("pirates") == 2
	_check("gate kit ids", kit_ok)

	# --- sections and blueprints --------------------------------------------------------------
	var files := 0
	for f: String in ["shipwrights", "cranefolk", "salvagers", "lumen", "pirates", "player"]:
		var d := DirAccess.open("res://data/world/blueprints/" + f)
		_check("blueprint dir " + f, d != null)
		if d == null:
			continue
		for fn in d.get_files():
			if fn.ends_with(".vxbp"):
				files += 1
				var clip := BlueprintStore.load_clip("res://data/world/blueprints/%s/%s" % [f, fn])
				_check("loads %s/%s" % [f, fn], clip != null and clip.count() > 0)
	_check("blueprint count", files >= 40, str(files))
	for s in SystemContent.WRECK_SECTIONS:
		var wg2 := StationComposer.compose_wreck(s, 3)
		_check("wreck section " + s, wg2 != null and wg2.count > 100, str(wg2.count if wg2 != null else -1))

	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)
