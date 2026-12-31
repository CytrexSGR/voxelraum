extends SceneTree
const TimingCalib := preload("res://tests/timing_calib.gd")
## World 1 foundation (docs/plan-world-1.md, W0): galaxy, system contents, factions, ship classes, game
## state, new block ids and modules, ship hold and jump drive, UiModal.
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_world_data.gd

var _failed := 0
var _holder: Node3D
var _factions: Array[FactionDef]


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
	_factions = Factions.all()
	_test_tables()
	_test_modules()
	_test_economy()
	_test_galaxy_shape()
	_test_lanes()
	_test_reachability()
	_test_routes()
	_test_timing()
	_test_defs()
	_test_save_roundtrip()
	_test_registries()
	_test_state()
	_test_kits()
	await _test_ship()
	_test_modal()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- blocks, roles, modules, economy -----------------------------------------------------

func _test_tables() -> void:
	var n := Blocks.COUNT
	_check("all per-id tables have COUNT entries",
		Blocks.MASS.size() == n and Blocks.HP.size() == n and Blocks.CLASS.size() == n and Blocks.SRGB.size() == n
		and Blocks.NAME.size() == n and Blocks.ROLE.size() == n and Blocks.SHAPE.size() == n
		and Blocks.PAINTABLE.size() == n and Blocks.GLOW.size() == n,
		"count %d mass %d hp %d class %d srgb %d name %d role %d shape %d paintable %d glow %d" % [n, Blocks.MASS.size(),
			Blocks.HP.size(), Blocks.CLASS.size(), Blocks.SRGB.size(), Blocks.NAME.size(), Blocks.ROLE.size(),
			Blocks.SHAPE.size(), Blocks.PAINTABLE.size(), Blocks.GLOW.size()])
	var ids: Array[int] = [Blocks.TITANIUM_ORE, Blocks.IRIDIUM_ORE, Blocks.JUMP_DRIVE, Blocks.JUMP_COIL, Blocks.THRUSTER_L,
		Blocks.CARGO_L, Blocks.ANCHOR, Blocks.BOOM, Blocks.NEON]
	var ok := true
	for id in ids:
		if id < 38 or id >= n or Blocks.NAME[id] == "" or Blocks.MASS[id] <= 0.0 or Blocks.HP[id] <= 0.0 \
				or Blocks.ROLE[id] < 0 or Blocks.ROLE[id] >= Roles.ROLE_COUNT:
			ok = false
	_check("new ids are appended and carry mass, hp, name and a valid role", ok)
	_check("plan HP: ores 40/55, JUMP_DRIVE 90, JUMP_COIL 50, ANCHOR 260 (above ARMOR)",
		Blocks.HP[Blocks.TITANIUM_ORE] == 40.0 and Blocks.HP[Blocks.IRIDIUM_ORE] == 55.0 and Blocks.HP[Blocks.JUMP_DRIVE] == 90.0
		and Blocks.HP[Blocks.JUMP_COIL] == 50.0 and Blocks.HP[Blocks.ANCHOR] == 260.0 and Blocks.HP[Blocks.ANCHOR] > Blocks.HP[Blocks.ARMOR])
	_check("plan MASS: ores 3.6/4.4, ANCHOR 4.0", Blocks.MASS[Blocks.TITANIUM_ORE] == 3.6 and Blocks.MASS[Blocks.IRIDIUM_ORE] == 4.4
		and Blocks.MASS[Blocks.ANCHOR] == 4.0)
	var kinds := {}
	for k: Array in PropRenderer.KINDS:
		kinds[k[0] as int] = true
	var unrendered := ""
	for id: int in Economy.SHIP_PALETTE + Economy.STATION_PALETTE:
		if Blocks.is_prop(id) and not kinds.has(id):
			unrendered += Blocks.NAME[id] + " "
	_check("every prop in a build palette has a PropRenderer kind", unrendered == "", unrendered)
	_check("the two new ores are ores", Blocks.is_ore(Blocks.TITANIUM_ORE) and Blocks.is_ore(Blocks.IRIDIUM_ORE))
	_check("id_by_name finds blocks, -1 otherwise", Blocks.id_by_name("THRUSTER_L") == Blocks.THRUSTER_L
		and Blocks.id_by_name("GIRDER") == Blocks.GIRDER and Blocks.id_by_name("NOPE") == -1
		and Blocks.id_by_name("COUNT") == -1)
	_check("BOOM and NEON are paintable props", Blocks.is_prop(Blocks.BOOM) and Blocks.is_prop(Blocks.NEON)
		and Blocks.PAINTABLE[Blocks.BOOM] and Blocks.PAINTABLE[Blocks.NEON])
	_check("roles for the ores exist", Roles.NAME.size() == Roles.ROLE_COUNT and Roles.NAME[Roles.TITANIUM_ORE] != ""
		and Roles.NAME[Roles.IRIDIUM_ORE] != "")
	var by_name_ok := true
	for k: String in Roles.ROLE_BY_NAME:
		if (Roles.ROLE_BY_NAME[k] as int) < 0 or (Roles.ROLE_BY_NAME[k] as int) >= Roles.ROLE_COUNT:
			by_name_ok = false
	_check("Roles.ROLE_BY_NAME maps the library roles", by_name_ok and Roles.ROLE_BY_NAME.size() == 5)


func _x_symmetric(id: int) -> bool:
	var offs := Modules.footprint(id, 0)
	var set := {}
	for o in offs:
		set[o] = true
	for o in offs:
		if not set.has(Vector3i(-o.x, o.y, o.z)):
			return false
	return true


func _test_modules() -> void:
	for id: int in [Blocks.JUMP_DRIVE, Blocks.THRUSTER_L, Blocks.CARGO_L]:
		var g := VoxelGrid.new(12, 8, 12)
		_check("%s footprint is x-symmetric" % Blocks.NAME[id], _x_symmetric(id))
		_check("%s stamps" % Blocks.NAME[id], Modules.stamp(g, Vector3i(6, 2, 6), id, 0))
		_check("%s is an anchor" % Blocks.NAME[id], Modules.is_anchor(id))
	var gt := VoxelGrid.new(12, 8, 12)
	Modules.stamp(gt, Vector3i(6, 2, 6), Blocks.THRUSTER_L, 0)
	_check("THRUSTER_L adds 18 thruster units", Modules.units(gt, Blocks.THRUSTER) == 18, str(Modules.units(gt, Blocks.THRUSTER)))
	var gc := VoxelGrid.new(12, 8, 12)
	Modules.stamp(gc, Vector3i(6, 2, 6), Blocks.CARGO_L, 0)
	_check("CARGO_L adds 45 cargo units", Modules.units(gc, Blocks.CARGO) == 45, str(Modules.units(gc, Blocks.CARGO)))
	_check("JUMP_COIL is a filler", Modules.is_filler(Blocks.JUMP_COIL))
	_check("THRUSTER_L has a mount key", Modules.mount_key(Blocks.THRUSTER_L) == "thruster_l")


func _test_economy() -> void:
	_check("kit items exist for modules", Economy.kit_item(Blocks.TURRET) == "kit_turret"
		and Economy.kit_item(Blocks.JUMP_DRIVE) == "kit_jump" and Economy.kit_item(Blocks.HULL) == "")
	_check("item_name falls back to the id", Economy.item_name(Economy.TITANIUM) == "Titanium"
		and Economy.item_name("kit_turret") == "Turret kit" and Economy.item_name("zzz") == "zzz")
	_check("value_cr sums base prices", is_equal_approx(Economy.value_cr({Economy.STEEL: 10.0, Economy.PARTS: 2.0}), 10.0 * 12.0 + 2.0 * 60.0))
	_check("costs exist for the new blocks", Economy.cost_of(Blocks.JUMP_DRIVE).has(Economy.IRIDIUM)
		and Economy.cost_of(Blocks.ANCHOR).has(Economy.TITANIUM) and Economy.cost_of(Blocks.NEON).has(Economy.CRYSTAL))
	_check("ore items map to ore blocks", Economy.ORE_BLOCK[Economy.TITANIUM_ORE] == Blocks.TITANIUM_ORE
		and Economy.ORE_ITEM[Blocks.IRIDIUM_ORE] == Economy.IRIDIUM_ORE)
	var refine := false
	for r: Dictionary in Economy.RECIPES[Blocks.REFINERY]:
		if (r["out"] as Dictionary).has(Economy.TITANIUM):
			refine = true
	_check("the refinery makes titanium", refine)
	_check("start credits", Economy.START_CREDITS == 500)


# --- galaxy -------------------------------------------------------------------------------

func _test_galaxy_shape() -> void:
	var g := Galaxy.generate(1, _factions)
	var g2 := Galaxy.generate(1, _factions)
	_check("same seed gives the same fingerprint", g.fingerprint() == g2.fingerprint())
	_check("a different seed differs", Galaxy.generate(2, _factions).fingerprint() != g.fingerprint())
	var fps := {}
	for s in 10:
		fps[Galaxy.generate(s, _factions).fingerprint()] = true
	_check("ten seeds give ten galaxies", fps.size() == 10)
	_check("127 systems", g.systems.size() == 127, str(g.systems.size()))
	var per_ring := PackedInt32Array([0, 0, 0, 0, 0, 0, 0])
	var homes := 0
	var names := {}
	for s in g.systems:
		per_ring[s.ring] += 1
		if s.type == SystemInfo.Type.HOME:
			homes += 1
		names[s.name] = true
	_check("ring counts 1/6/12/18/24/30/36", per_ring == PackedInt32Array([1, 6, 12, 18, 24, 30, 36]), str(per_ring))
	_check("exactly one HOME, in ring 0", homes == 1 and g.get_system(g.home_id).type == SystemInfo.Type.HOME and g.home_id == 0)
	_check("system names are unique", names.size() == 127, str(names.size()))
	var ring_ok := true
	for s in g.systems:
		if s.ring > 0 and absf(s.pos.length() - 10.0 * float(s.ring)) > 1.51:
			ring_ok = false
	_check("systems lie on their ring radius (+-1.5 ly)", ring_ok)
	var shapes_ok := true
	for seed_value in 20:
		var gg := Galaxy.generate(seed_value, _factions)
		var core_rings := {"salvagers": 1, "cranefolk": 3, "shipwrights": 6}
		for f: String in core_rings:
			var c := gg.core_of(f)
			if c < 0 or gg.get_system(c).ring != core_rings[f]:
				shapes_ok = false
		if gg.core_of("lumen") != -1 or gg.core_of("pirates") != -1:
			shapes_ok = false
		for ring in range(1, 7):
			var gal := false
			var belts := 0
			var trade := 0
			for k in 6 * ring:
				var s := gg.systems[Galaxy.ring_start(ring) + k]
				if s.gallery:
					gal = true
					if s.type == SystemInfo.Type.PIRATE_NEST:
						shapes_ok = false
				if s.type == SystemInfo.Type.MINING_BELT:
					belts += 1
				if s.type == SystemInfo.Type.TRADE_HUB:
					trade += 1
			if not gal:
				shapes_ok = false
			if ring == 1 and (belts < 2 or trade < 1):
				shapes_ok = false
	_check("cores of Salvagers/Cranefolk/Shipwrights in rings 1/3/6, no Lumen core, a gallery in every ring, ring-1 rules (seeds 0..19)", shapes_ok)
	var nests_rim := 0
	var rim_n := 0
	var nests_core := 0
	var core_n := 0
	for seed_value in 50:
		var gg := Galaxy.generate(seed_value, _factions)
		for s in gg.systems:
			if s.ring >= 1 and s.ring <= 2:
				rim_n += 1
				if s.type == SystemInfo.Type.PIRATE_NEST:
					nests_rim += 1
			elif s.ring >= 5:
				core_n += 1
				if s.type == SystemInfo.Type.PIRATE_NEST:
					nests_core += 1
	var f_rim := float(nests_rim) / float(rim_n)
	var f_core := float(nests_core) / float(core_n)
	print("nest share rim %.3f core %.3f" % [f_rim, f_core])
	_check("nests are more frequent in rings 1-2 than 5-6 (seeds 0..49)", f_rim > f_core)
	var ctrl_ok := true
	for s in g.systems:
		if s.type == SystemInfo.Type.PIRATE_NEST and s.faction != "pirates":
			ctrl_ok = false
		if s.type == SystemInfo.Type.FACTION_CORE and (s.faction == "" or s.faction == "pirates"):
			ctrl_ok = false
		if s.type == SystemInfo.Type.HOME and s.faction != "":
			ctrl_ok = false
		if s.faction != "" and s.faction != "pirates" and Factions.get_def(s.faction) == null:
			ctrl_ok = false
	_check("controlling factions are valid", ctrl_ok)
	_check("Names are deterministic", Names.system_name(5) == Names.system_name(5) and Names.system_name(5) != "")


func _connected(g: Galaxy) -> bool:
	var seen := {0: true}
	var stack: Array[int] = [0]
	while not stack.is_empty():
		var u: int = stack.pop_back()
		for l in g.links_of(u):
			var v := g.other_end(l, u)
			if not seen.has(v):
				seen[v] = true
				stack.append(v)
	return seen.size() == g.systems.size()


func _test_lanes() -> void:
	var ok_conn := true
	var ok_deg := true
	var ok_home := true
	var ok_inward := true
	var ok_gates := true
	var ok_dist := true
	var ok_pair := true
	var ok_ids := true
	var ok_strict := true
	var max_deg := 0
	var min_gate_deg := 360.0
	for seed_value in 200:
		var g := Galaxy.generate(seed_value, _factions)
		if not _connected(g):
			ok_conn = false
		if g.links_of(g.home_id).size() != 3:
			ok_home = false
		for s in g.systems:
			var ls := g.links_of(s.id)
			max_deg = maxi(max_deg, ls.size())
			if ls.size() < 1 or ls.size() > 4:
				ok_deg = false
			if s.ring >= 1:
				var inward := false
				for l in ls:
					var o := g.get_system(g.other_end(l, s.id))
					if o.ring == s.ring - 1:
						inward = true
					# Ring-1 systems that do not touch home hang on a home-linked neighbour.
					if s.ring == 1 and o.ring == 1:
						for l2 in g.links_of(o.id):
							if g.other_end(l2, o.id) == g.home_id:
								inward = true
				if not inward:
					ok_inward = false
				# Strict rule from ring 2 on: a lane to the ring below. Ring 1 may hang on a home-linked neighbour.
				if s.ring >= 2:
					var strict := false
					for l in ls:
						if g.get_system(g.other_end(l, s.id)).ring == s.ring - 1:
							strict = true
					if not strict:
						ok_strict = false
		if seed_value >= 60:
			continue
		for i in g.links.size():
			if (g.links[i]["id"] as int) != i:
				ok_ids = false
		var def_map := {}
		for s in g.systems:
			var d := SystemContent.describe(s, g)
			def_map[s.id] = d
			if d.gates.size() != g.links_of(s.id).size() or d.gates.size() < 1 or d.gates.size() > 4:
				ok_gates = false
			var angles: Array[float] = []
			for gate in d.gates:
				var pos := gate["pos"] as Vector3
				var dist := pos.length()
				if dist < 3500.0 - 0.01 or dist > 5000.0 + 0.01:
					ok_dist = false
				angles.append(atan2(pos.z, pos.x))
			for i in angles.size():
				for j in range(i + 1, angles.size()):
					var gap := rad_to_deg(absf(angle_difference(angles[i], angles[j])))
					min_gate_deg = minf(min_gate_deg, gap)
					if gap < 60.0 - 0.115:
						ok_gates = false
		for l in g.links:
			var a := def_map[l["a"] as int] as SystemDef
			var b := def_map[l["b"] as int] as SystemDef
			var ga: Dictionary = {}
			var gb: Dictionary = {}
			for e in a.gates:
				if (e["link"] as int) == (l["id"] as int):
					ga = e
			for e in b.gates:
				if (e["link"] as int) == (l["id"] as int):
					gb = e
			if ga.is_empty() or gb.is_empty() or (ga["to"] as int) != (l["b"] as int) or (gb["to"] as int) != (l["a"] as int) \
					or ga["id"] != Galaxy.gate_id(l["id"] as int, l["a"] as int) or ga["faction"] != gb["faction"]:
				ok_pair = false
	_check("lanes: graph connected (seeds 0..199)", ok_conn)
	_check("lanes: degree 1-4 (max %d, seeds 0..199)" % max_deg, ok_deg)
	_check("lanes: home degree 3 (seeds 0..199)", ok_home)
	_check("lanes: ring 1 touches home or hangs on a home-linked ring-1 neighbour (seeds 0..199)", ok_inward)
	_check("lanes: every system from ring 2 on has a lane to the ring below (seeds 0..199)", ok_strict)
	_check("lanes: link ids are indices", ok_ids)
	_check("gates: one per lane end, >= 60 degrees apart, seeds 0..59 (min gap %.2f)" % min_gate_deg, ok_gates)
	_check("gates: 3500-5000 m out", ok_dist)
	_check("gates: both ends of a link reference each other", ok_pair)


func _test_reachability() -> void:
	var rim_ok := true
	var salv_ok := true
	var crane_ok := true
	var ship_ok := true
	var locked_seen := 0
	var damaged_seen := 0
	var tree_damaged := false
	var band_locked := 0
	var conn_ok := true
	var deg_ok := true
	var unlock_ok := true
	for seed_value in 200:
		var g := Galaxy.generate(seed_value, _factions)
		var reach := g.open_reach()
		var in_reach := {}
		for r in reach:
			in_reach[r] = true
		for s in g.systems:
			if s.ring >= 1 and s.ring <= 2 and not in_reach.has(s.id):
				rim_ok = false
		if not in_reach.has(g.core_of("salvagers")):
			salv_ok = false
		var c_hub := false
		var s_hub := false
		for s in g.systems:
			if s.type == SystemInfo.Type.TRADE_HUB and in_reach.has(s.id):
				if s.faction == "cranefolk":
					c_hub = true
				if s.faction == "shipwrights":
					s_hub = true
			var n := g.links_of(s.id).size()
			if n < 1 or n > 4:
				deg_ok = false
		if not c_hub:
			crane_ok = false
		if not s_hub:
			ship_ok = false
		if not _connected(g):
			conn_ok = false
		for l in g.links:
			var st := l["state"] as int
			if st == Galaxy.Lane.LOCKED:
				locked_seen += 1
				if (l["rep"] as int) <= 0 or Factions.get_def(l["faction"] as String) == null:
					unlock_ok = false
				if g.get_system(l["a"] as int).ring >= 5 and g.get_system(l["b"] as int).ring >= 5:
					band_locked += 1
			elif st == Galaxy.Lane.DAMAGED:
				damaged_seen += 1
				if l["tree"] as bool:
					tree_damaged = true
				if l["faction"] != "cranefolk" and l["faction"] != "salvagers":
					unlock_ok = false
	_check("seeds 0..199: home reaches rings 1-2 over open lanes", rim_ok)
	_check("seeds 0..199: home reaches the Salvagers' core over open lanes", salv_ok)
	_check("seeds 0..199: home reaches a Cranefolk station over open lanes", crane_ok)
	_check("seeds 0..199: home reaches a Shipwrights station over open lanes", ship_ok)
	_check("seeds 0..199: connected, degree 1-4", conn_ok and deg_ok)
	_check("locked lanes name a faction and a rep, damaged lanes are repairable and never tree lanes",
		unlock_ok and not tree_damaged and locked_seen > 0 and damaged_seen > 0 and band_locked > 0,
		"locked %d damaged %d band %d" % [locked_seen, damaged_seen, band_locked])


func _test_routes() -> void:
	var g := Galaxy.generate(3, _factions)
	var st := GameState.new()
	st.galaxy = g
	var cr := g.core_of("cranefolk")
	var sw := g.core_of("shipwrights")
	var p0 := g.route(g.home_id, cr, st)
	_check("route to a locked core is empty without reputation", p0.is_empty())
	st.add_rep("cranefolk", 10)
	var p1 := g.route(g.home_id, cr, st)
	_check("route to the Cranefolk core opens at rep 10", p1.size() >= 2 and p1[0] == g.home_id and p1[p1.size() - 1] == cr)
	var all_open := true
	for i in range(p1.size() - 1):
		var found := false
		for l in g.links_of(p1[i]):
			if g.other_end(l, p1[i]) == p1[i + 1] and g.lane_open(l, st):
				found = true
		if not found:
			all_open = false
	_check("route runs only through open lanes", all_open)
	_check("route home to home is [home]", g.route(0, 0, st) == PackedInt32Array([0]))
	_check("route to the Shipwrights core needs rep 20", g.route(g.home_id, sw, st).is_empty())
	st.add_rep("shipwrights", 20)
	var p2 := g.route(g.home_id, sw, st)
	_check("route to the Shipwrights core exists at rep 20", p2.size() >= 2, str(p2))
	# A repaired lane changes a route.
	var damaged: Dictionary = {}
	var gd: Galaxy
	var seed_found := -1
	for seed_value in 200:
		var gg := Galaxy.generate(seed_value, _factions)
		for l in gg.links:
			if (l["state"] as int) == Galaxy.Lane.DAMAGED:
				var s0 := GameState.new()
				s0.galaxy = gg
				var a := gg.route(l["a"] as int, l["b"] as int, s0)
				s0.repaired_links[l["id"] as int] = true
				var b := gg.route(l["a"] as int, l["b"] as int, s0)
				if b.size() == 2 and a.size() != 2:
					damaged = l
					gd = gg
					seed_found = seed_value
					break
		if not damaged.is_empty():
			break
	_check("repairing a damaged lane shortens a route (seed %d)" % seed_found, not damaged.is_empty() and gd != null)
	_check("in_range excludes the system itself", not g.in_range(10, 25.0).has(10) and g.in_range(10, 25.0).size() > 0)
	var known := g.known(PackedInt32Array([0]))
	_check("known = visited plus lane neighbours", known.size() == 4 and known.has(0), str(known))


func _median(a: Array[float]) -> float:
	a.sort()
	return a[a.size() / 2]


func _test_timing() -> void:
	var gen_ms: Array[float] = []
	for i in 20:
		var t0 := Time.get_ticks_usec()
		Galaxy.generate(i, _factions)
		gen_ms.append(float(Time.get_ticks_usec() - t0) / 1000.0)
	var g := Galaxy.generate(1, _factions)
	var desc_ms: Array[float] = []
	for i in 20:
		var s := g.systems[1 + i * 6]
		var t0 := Time.get_ticks_usec()
		SystemContent.describe(s, g)
		desc_ms.append(float(Time.get_ticks_usec() - t0) / 1000.0)
	var gm := _median(gen_ms)
	var dm := _median(desc_ms)
	print("TIMING generate median %.2f ms, describe median %.3f ms" % [gm, dm])
	_check("generate median <= 8 ms", gm <= TimingCalib.limit(8.0), "%.2f" % gm)
	_check("describe median <= 1 ms", dm <= TimingCalib.limit(1.0), "%.3f" % dm)


# --- system contents ----------------------------------------------------------------------

func _test_defs() -> void:
	var t := Tuning.g()
	var content_ok := true
	var spacing_ok := true
	var budget_ok := true
	var ores_ok := true
	var ids_ok := true
	var wreck_ok := true
	var traffic_ok := true
	var pirates_ok := true
	var arrival_ok := true
	var det_ok := true
	var types_seen := {}
	var stations_seen := 0
	var wrecks_seen := 0
	var ambush_seen := 0
	for seed_value: int in [1, 2, 3, 4, 5]:
		var g := Galaxy.generate(seed_value, _factions)
		for s in g.systems:
			var d := SystemContent.describe(s, g)
			var d2 := SystemContent.describe(s, g)
			if str(d.rocks) != str(d2.rocks) or str(d.stations) != str(d2.stations) or str(d.gates) != str(d2.gates):
				det_ok = false
			types_seen[s.type] = true
			var ids := {}
			var bodies: Array[Vector3] = []
			for r in d.rocks:
				var p := r["pos"] as Vector3
				if p.length() > t.system_content_radius + 0.01:
					content_ok = false
				if p.distance_to(d.arrival) < 400.0:
					arrival_ok = false
				bodies.append(p)
				var allowed := SystemContent.ores_for_ring(s.ring)
				for k: int in r["ores"]:
					if not allowed.has(k):
						ores_ok = false
			var rr := 0
			for r in d.rocks:
				rr += (r["radius"] as int) * (r["radius"] as int) * (r["radius"] as int)
			# The few small rocks around an old hulk come on top.
			var hulk := not d.stations.is_empty() and Salvage.is_hulk(d.stations[-1])
			if rr > SystemContent.ROCK_BUDGET + (7 * 9 * 9 * 9 if hulk else 0):
				budget_ok = false
			for i in d.stations.size():
				var e := d.stations[i]
				stations_seen += 1
				var p := e["pos"] as Vector3
				if p.length() > t.system_content_radius + 0.01 or p.distance_to(d.arrival) < 400.0:
					content_ok = false
				if ids.has(e["id"]):
					ids_ok = false
				ids[e["id"]] = true
				if e["id"] != SystemContent.station_id(s.id, i):
					ids_ok = false
				for j in range(i + 1, d.stations.size()):
					if p.distance_to(d.stations[j]["pos"] as Vector3) < 250.0:
						spacing_ok = false
				if (e["kind"] as int) == NpcStation.Kind.WRECK:
					wrecks_seen += 1
					var section := e["section"] as String
					if Salvage.is_hulk(e):
						if ShipClasses.get_def(section.get_slice("/", 1)) == null or Factions.get_def(section.get_slice("/", 2)) == null:
							wreck_ok = false
					elif not SystemContent.WRECK_SECTIONS.has(section) or Factions.get_def(section.get_slice("/", 0)) == null:
						wreck_ok = false
				if s.type == SystemInfo.Type.HOME:
					content_ok = false
			var tr := d.traffic
			var count := (tr["freighters"] as int) + (tr["miners"] as int) + (tr["tugs"] as int)
			for pt: Dictionary in tr["patrols"]:
				count += pt["count"] as int
			if count > t.traffic_max:
				traffic_ok = false
			var pi := d.pirates
			if s.type != SystemInfo.Type.HOME:
				var cls := pi["classes"] as PackedStringArray
				var want_big := "cruiser" if s.ring >= 5 else ("frigate" if s.ring >= 3 else "corvette")
				if s.ring == 1:
					# B1: ring 1 fields fighters only, and its gate holds at most one ship.
					if cls != PackedStringArray(["fighter"]) or (pi["gate_ambush"] as int) > 1:
						pirates_ok = false
				elif not cls.has(want_big):
					pirates_ok = false
				if (pi["level"] as int) != s.ring:
					pirates_ok = false
				if s.ring <= 2 and cls.has("frigate"):
					pirates_ok = false
				if (pi["gate_ambush"] as int) > 0:
					ambush_seen += 1
					if s.ring > 3 or s.ring < 1:
						pirates_ok = false
					var found := false
					for e in d.gates:
						if e["id"] == pi["ambush_gate"]:
							found = true
					if not found:
						pirates_ok = false
			elif (pi["level"] as int) != 0 or (pi["patrols"] as int) != 0:
				pirates_ok = false
			if s.type == SystemInfo.Type.PIRATE_NEST:
				var has_nest := false
				for e in d.stations:
					if (e["kind"] as int) == NpcStation.Kind.NEST:
						has_nest = true
				if not has_nest or (pi["guards"] as int) < 2:
					pirates_ok = false
			if s.type == SystemInfo.Type.HOME and (not d.arrival.is_equal_approx(Main.PLAYER_START) or d.rocks.size() > 0):
				arrival_ok = false
	_check("describe is deterministic", det_ok)
	_check("content lies inside 3000 m and 400 m clear of the arrival, home has none", content_ok and arrival_ok)
	_check("stations are >= 250 m apart", spacing_ok)
	_check("rock budget holds", budget_ok)
	_check("rock ores follow the ring", ores_ok)
	_check("station ids are unique and follow station_id", ids_ok)
	_check("wreck sections are valid (%d wrecks in %d stations)" % [wrecks_seen, stations_seen], wreck_ok and wrecks_seen > 0)
	_check("traffic stays within traffic_max", traffic_ok)
	_check("pirate level and classes follow the ring, ambushes sit at a gate (%d seen)" % ambush_seen, pirates_ok and ambush_seen > 0)
	_check("all system types appear", types_seen.size() == 6, str(types_seen.keys()))
	var o0 := SystemContent.ores_for_ring(0)
	var o2 := SystemContent.ores_for_ring(2)
	var o4 := SystemContent.ores_for_ring(4)
	var o6 := SystemContent.ores_for_ring(6)
	_check("ores_for_ring: iron+crystal at home, titanium from ring 2, iridium from ring 4",
		not o0.has(Blocks.TITANIUM_ORE) and o2.has(Blocks.TITANIUM_ORE) and not o2.has(Blocks.IRIDIUM_ORE)
		and o4.has(Blocks.IRIDIUM_ORE) and is_equal_approx(o6[Blocks.IRIDIUM_ORE] as float, 0.02)
		and is_equal_approx(o6[Blocks.TITANIUM_ORE] as float, 0.06))


func _test_save_roundtrip() -> void:
	var g := Galaxy.generate(7, _factions)
	var text := JSON.stringify(g.to_dict())
	var parsed: Variant = JSON.parse_string(text)
	var g2 := Galaxy.from_dict(parsed as Dictionary)
	_check("to_dict / from_dict through JSON keeps the fingerprint", g2.fingerprint() == g.fingerprint())
	_check("a loaded galaxy routes like the original", g2.route(0, 20, null) == g.route(0, 20, null))
	var big := Galaxy.generate(9223372036854775, _factions)
	var big2 := Galaxy.from_dict(JSON.parse_string(JSON.stringify(big.to_dict())) as Dictionary)
	_check("large seeds survive JSON", big2.seed == big.seed and big2.fingerprint() == big.fingerprint())
	var st := GameState.new_game(5)
	st.add_rep("cranefolk", 12)
	st.repaired_links[3] = true
	st.credits = 777
	var st2 := GameState.from_dict(JSON.parse_string(JSON.stringify(st.to_dict())) as Dictionary)
	_check("GameState survives JSON (credits, reputation, repaired lanes, galaxy)", st2.credits == 777
		and st2.rep("cranefolk") == 12 and st2.repaired_links.has(3) and st2.galaxy.fingerprint() == st.galaxy.fingerprint()
		and st2.visited == st.visited)


# --- registries -------------------------------------------------------------------------

func _copy_dir(from: String, to: String) -> void:
	DirAccess.make_dir_recursive_absolute(to)
	for f in Factions.list_tres(from):
		var src := FileAccess.get_file_as_string(from + f)
		var out := FileAccess.open(to + f, FileAccess.WRITE)
		out.store_string(src)
		out.close()


func _remove_dir(path: String) -> void:
	for f in DirAccess.get_files_at(path):
		DirAccess.remove_absolute(path + f)
	DirAccess.remove_absolute(path)


func _test_registries() -> void:
	var fs := Factions.all()
	var ids: Array[String] = []
	for f in fs:
		ids.append(f.id)
	_check("Factions loads 5 sorted", ids == ["cranefolk", "lumen", "pirates", "salvagers", "shipwrights"], str(ids))
	_check("builders are the four non-hostile, pirates the hostile one", Factions.builders().size() == 4
		and Factions.pirates().id == "pirates" and Factions.pirates().hostile)
	var kit_ok := true
	var kit_ids := {"shipwrights": 3, "cranefolk": 4, "salvagers": 5, "lumen": 6, "pirates": 2}
	for f in fs:
		if f.kit == null or f.kit.id != kit_ids[f.id]:
			kit_ok = false
		if f.display_name == "" or f.description == "":
			kit_ok = false
	_check("each faction points at its kit (3 4 5 6, pirates 2) and has text", kit_ok)
	_check("Lumen is scattered, pirates are hostile", Factions.get_def("lumen").scattered and Factions.get_def("pirates").hostile
		and Factions.get_def("nobody") == null)
	_check("gate locks: Cranefolk 10, Shipwrights 20, Salvagers 0", Factions.get_def("cranefolk").gate_lock_rep == 10
		and Factions.get_def("shipwrights").gate_lock_rep == 20 and Factions.get_def("salvagers").gate_lock_rep == 0)

	# A sixth faction through a test-only folder.
	var tmp := "user://test_world_factions/"
	_copy_dir(Factions.DIR, tmp)
	var extra := FileAccess.get_file_as_string(Factions.DIR + "lumen.tres").replace('id = "lumen"', 'id = "aardvarks"')
	var fo := FileAccess.open(tmp + "aardvarks.tres", FileAccess.WRITE)
	fo.store_string(extra)
	fo.close()
	Factions.reload()
	Factions.dir_override = tmp
	var six := Factions.all()
	_check("a sixth faction in a test folder appears without code change", six.size() == 6 and six[0].id == "aardvarks",
		str(six.size()) + " " + str(DirAccess.get_files_at(tmp)))
	Factions.dir_override = ""
	Factions.reload()
	_remove_dir(tmp)
	_check("the registry is back to 5 after reload", Factions.all().size() == 5)

	# Ship classes.
	var cs := ShipClasses.all()
	var cids: Array[String] = []
	for c in cs:
		cids.append(c.id)
	_check("ShipClasses loads 8, shortest first", cs.size() == 8 and cids[0] == "fighter" and cids[cs.size() - 1] == "capital",
		str(cids))
	var sorted_ok := true
	for i in range(1, cs.size()):
		if cs[i].length_min_m < cs[i - 1].length_min_m:
			sorted_ok = false
	_check("classes are sorted by length_min_m", sorted_ok)
	var ctmp := "user://test_world_classes/"
	_copy_dir(ShipClasses.DIR, ctmp)
	var cextra := FileAccess.get_file_as_string(ShipClasses.DIR + "tug.tres").replace('id = "tug"', 'id = "barge"')
	var co := FileAccess.open(ctmp + "barge.tres", FileAccess.WRITE)
	co.store_string(cextra)
	co.close()
	ShipClasses.reload()
	ShipClasses.dir_override = ctmp
	_check("a ninth class via dir_override", ShipClasses.all().size() == 9 and ShipClasses.get_def("barge") != null)
	ShipClasses.dir_override = ""
	ShipClasses.reload()
	_remove_dir(ctmp)
	_check("classes are back to 8", ShipClasses.all().size() == 8)
	_check("classify(18) = fighter, classify(25) = corvette", ShipClasses.classify(18.0).id == "fighter"
		and ShipClasses.classify(25.0).id == "corvette" and ShipClasses.classify(12.0).id == "fighter")
	_check("classify at the larger classes", ShipClasses.classify(50.0).id == "frigate" and ShipClasses.classify(100.0).id == "cruiser"
		and ShipClasses.classify(185.0).id == "capital" and ShipClasses.classify(400.0).id == "capital")
	_check("classify never returns a civilian class", ShipClasses.classify(65.0).military and ShipClasses.classify(30.0).military)
	_check("max_for_level per level", ShipClasses.max_for_level(1).id == "fighter" and ShipClasses.max_for_level(2).id == "corvette"
		and ShipClasses.max_for_level(3).id == "frigate" and ShipClasses.max_for_level(4).id == "cruiser"
		and ShipClasses.max_for_level(5).id == "capital" and ShipClasses.max_for_level(0) == null)
	var cf_ok := true
	for c in cs:
		for f in c.factions:
			var fd := Factions.get_def(f)
			if fd == null or not fd.ship_classes.has(c.id):
				cf_ok = false
	for f in fs:
		for cid in f.ship_classes:
			var cd := ShipClasses.get_def(cid)
			if cd == null or not cd.factions.has(f.id):
				cf_ok = false
	_check("every class lists only existing factions and FactionDef.ship_classes matches", cf_ok)
	_check("for_faction: pirates raid with fighters, independents mine and trade",
		ShipClasses.for_faction("pirates", "raid").size() >= 3 and ShipClasses.for_faction("", "mining").size() == 1
		and ShipClasses.for_faction("cranefolk", "construct")[0].id == "tug")
	var table_ok := true
	var f1 := ShipClasses.get_def("fighter")
	var cap := ShipClasses.get_def("capital")
	var fr := ShipClasses.get_def("freighter")
	if f1.voxel_size != 0.5 or f1.player_budget != 1500 or cap.voxel_size != 2.0 or not cap.jump_drive \
			or cap.turrets != 14 or fr.military or fr.cargo_units != 90 or ShipClasses.get_def("miner").mining_lasers != 2:
		table_ok = false
	_check("class table values", table_ok)


# --- game state -----------------------------------------------------------------------------

func _test_state() -> void:
	var s := GameState.new_game(1)
	_check("new game: credits, home, visited", s.credits == 500 and s.current_system == s.galaxy.home_id
		and s.visited == PackedInt32Array([s.galaxy.home_id]))
	_check("start reputation is 0 for builders", s.rep("cranefolk") == 0 and s.rep("lumen") == 0)
	_check("pirates are fixed at -100", s.rep("pirates") == -100 and s.add_rep("pirates", 50) == -100 and s.rep("pirates") == -100)
	_check("reputation clamps", s.add_rep("cranefolk", 500) == 100 and s.add_rep("cranefolk", -500) == -100)
	s.add_rep("cranefolk", 100)
	_check("standing thresholds", s.standing("pirates") == GameState.Standing.HOSTILE
		and s.standing("lumen") == GameState.Standing.NEUTRAL)
	s.reputation["lumen"] = -26
	_check("hostile below -25", s.standing("lumen") == GameState.Standing.HOSTILE)
	s.reputation["lumen"] = 25
	_check("friendly from 25", s.standing("lumen") == GameState.Standing.FRIENDLY)
	s.reputation["lumen"] = 60
	_check("allied from 60", s.standing("lumen") == GameState.Standing.ALLIED)
	var n := GameState.new_game(1)
	_check("GIRDER is locked until Cranefolk 5", not n.unlocked_block(Blocks.GIRDER)
		and n.unlock_reason("block", "GIRDER") == "Cranefolk 5")
	n.add_rep("cranefolk", 5)
	_check("GIRDER unlocks at Cranefolk 5", n.unlocked_block(Blocks.GIRDER) and n.unlock_reason("block", "GIRDER") == "")
	_check("blocks without a row are free", n.unlocked_block(Blocks.HULL) and n.unlocked_block(Blocks.TURRET))
	_check("JUMP_DRIVE needs Shipwrights 30 (and shipyard level 5)", not n.unlocked_block(Blocks.JUMP_DRIVE)
		and n.unlock_reason("block", "JUMP_DRIVE") == "Shipwrights 30" and Economy.SHIP_UNLOCK[Blocks.JUMP_DRIVE] == 5)
	n.add_rep("shipwrights", 30)
	_check("JUMP_DRIVE unlocks at Shipwrights 30", n.unlocked_block(Blocks.JUMP_DRIVE))
	_check("Lumen paints are locked until rep 5", not n.unlocked_paint(5) and not n.unlocked_paint(6)
		and not n.unlocked_paint(12) and not n.unlocked_paint(9) and n.unlocked_paint(0) and n.unlocked_paint(3))
	n.add_rep("lumen", 5)
	_check("Lumen paints unlock at rep 5", n.unlocked_paint(5) and n.unlocked_paint(6) and n.unlocked_paint(12) and n.unlocked_paint(9))
	_check("unlock_reason text for kits and 'later'", n.unlock_reason("kit", "cranefolk") == "Cranefolk 20"
		and n.unlock_reason("later", "repair_drones") == "Coming later" and n.unlock_reason("kit", "nothing") == "")
	var kits := GameState.new_game(1).unlocked_kits()
	_check("only the player kit at the start", kits == PackedInt32Array([FactionKits.PLAYER]), str(kits))
	var m := GameState.new_game(1)
	m.add_rep("shipwrights", 14)
	_check("Shipwrights kit still locked at rep 14", not m.unlocked_kits().has(3))
	m.add_rep("shipwrights", 1)
	m.add_rep("salvagers", 15)
	m.add_rep("cranefolk", 19)
	var mk := m.unlocked_kits()
	_check("kits unlock by reputation", mk.has(3) and mk.has(5) and not mk.has(4) and not mk.has(6), str(mk))
	m.visit(4)
	m.visit(4)
	_check("visit adds once", m.visited.size() == 2)
	var rows_ok := true
	for f in Factions.all():
		for row in f.unlocks:
			if not ["kit", "blueprint", "block", "paint", "later"].has(row["kind"]):
				rows_ok = false
			if (row["kind"] as String) == "block" and Blocks.id_by_name(row["ref"] as String) < 0:
				rows_ok = false
			if (row["kind"] as String) == "kit" and FactionKits.id_by_name(row["ref"] as String) < 0:
				rows_ok = false
			if (row["kind"] as String) == "paint" and ((row["ref"] as String).to_int() < 1 or (row["ref"] as String).to_int() >= Blocks.PAINT.size()):
				rows_ok = false
			if not row.has("rep") or not row.has("price") or not row.has("ref"):
				rows_ok = false
	_check("every unlock row is well formed", rows_ok)


func _test_kits() -> void:
	var ids := FactionKits.all_ids()
	_check("kits 0-6 load", ids == [0, 1, 2, 3, 4, 5, 6], str(ids))
	var pal_ok := true
	for id: int in [3, 4, 5, 6]:
		var k := FactionKits.get_kit(id)
		if k.id != id or k.display_name == "":
			pal_ok = false
	_check("kit files carry their ids", pal_ok)
	var sw := FactionKits.get_kit(3)
	_check("shipwrights palette", sw.base.is_equal_approx(Color(0.86, 0.89, 0.93)) and is_equal_approx(sw.specular, 0.5))
	_check("lumen emission energy 4", is_equal_approx(FactionKits.get_kit(6).emission_energy, 4.0))
	_check("unknown ids give the world kit", FactionKits.get_kit(99).id == FactionKits.WORLD)
	_check("built-in COUNT stays 3", FactionKits.COUNT == 3)


# --- ship hold, jump drive ----------------------------------------------------------------

func _new_holder() -> void:
	if _holder != null:
		_holder.queue_free()
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder


func _test_ship() -> void:
	Tuning.g().unlimited_hold = false
	_new_holder()
	var g := VoxelGrid.new(16, 8, 12)
	for z in 12:
		for x in 16:
			g.set_at(x, 0, z, Blocks.S_HULL)
	g.set_at(0, 0, 0, Blocks.CORE)
	var ok_drive := Modules.stamp(g, Vector3i(11, 1, 6), Blocks.JUMP_DRIVE, 0)
	var ok_cargo := Modules.stamp(g, Vector3i(4, 1, 6), Blocks.CARGO_L, 0)
	_check("test ship modules stamp", ok_drive and ok_cargo)
	var s := Ship.new()
	_holder.add_child(s)
	s.setup_ship({"grid": g, "voxel_size": 0.5, "cockpit": Vector3(1, 3, 1)}, 0)
	await physics_frame
	_check("has_jump_drive with an intact JUMP_DRIVE anchor", s.has_jump_drive())
	_check("length_m is the longest extent times the voxel size", is_equal_approx(s.length_m(), 8.0), str(s.length_m()))
	_check("design is a copy of the grid", s.design != null and s.design != s.grid and s.design.count == s.grid.count)
	_check("a 8 m ship is a fighter", s.class_id == "fighter", s.class_id)
	var cap := s.cargo_cap
	_check("cargo_cap comes from CARGO_L", cap > 0.0, str(cap))
	s.cargo[Blocks.IRON] = 2.0
	var put := s.put_goods(Economy.FREIGHT, 5.0)
	_check("goods count in cargo_used", put == 5.0 and is_equal_approx(s.cargo_used(), 7.0) and s.hold_units(Economy.FREIGHT) == 5.0)
	_check("hold_units reads mined ore", s.hold_units(Economy.IRON_ORE) == 2.0)
	var over := s.put_goods(Economy.PARTS, cap * 2.0)
	_check("put_goods respects the cap", is_equal_approx(s.goods_used(), cap) and is_equal_approx(over, cap - 5.0), "%f %f" % [s.goods_used(), over])
	_check("a full goods hold does not flag the ore hold", not s.cargo_full)
	_check("put_goods into a full hold stores nothing", s.put_goods(Economy.PARTS, 1.0) == 0.0)
	var took := s.take_hold(Economy.FREIGHT, 99.0)
	_check("take_hold returns what was there", took == 5.0 and s.hold_units(Economy.FREIGHT) == 0.0 and not s.goods.has(Economy.FREIGHT))
	var took_ore := s.take_hold(Economy.IRON_ORE, 1.0)
	_check("take_hold takes mined ore too", took_ore == 1.0 and s.hold_units(Economy.IRON_ORE) == 1.0)
	_check("a hold with room is not full", not s.cargo_full)
	var drive := Modules.anchors(g, Blocks.JUMP_DRIVE)
	s.remove_cell(s.grid.coords(drive[0]))
	_check("has_jump_drive is false after its anchor is destroyed", not s.has_jump_drive())
	s.queue_free()
	await physics_frame
	var pa := PirateAI.new()
	_check("PirateAI.level defaults to 0", pa.level == 0)
	pa.free()
	var body := VoxelBody.new()
	_holder.add_child(body)
	body.setup(VoxelGrid.new(4, 4, 4), 1.0, false)
	body.set_faction(FactionKits.get_kit(4).id)
	_check("VoxelBody.set_faction switches the kit", body.faction == 4)


# --- UiModal ------------------------------------------------------------------------------

func _test_modal() -> void:
	UiModal.reset()
	var ctrl := PlayerController.new()
	root.add_child(ctrl)
	UiModal.ctrl = ctrl
	var a := Control.new()
	var b := Control.new()
	root.add_child(a)
	root.add_child(b)
	_check("no modal at first", not UiModal.is_open() and UiModal.top() == null)
	UiModal.open(a)
	_check("first open: open, top, controller locked, mouse free", UiModal.is_open() and UiModal.top() == a and ctrl.locked
		and Input.mouse_mode == Input.MOUSE_MODE_VISIBLE)
	UiModal.open(b)
	_check("nesting: the second is on top", UiModal.top() == b)
	UiModal.open(b)
	UiModal.close(b)
	_check("closing the top reveals the first, still locked", UiModal.top() == a and ctrl.locked)
	UiModal.close(a)
	_check("last close restores the controller", not UiModal.is_open() and not ctrl.locked)
	UiModal.reset()
	# headless cannot hold MOUSE_MODE_CAPTURED, so only the visible case is observable here
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE  # build mode keeps the mouse visible
	UiModal.open(a)
	UiModal.close(a)
	_check("closing keeps the mouse visible when it was visible before (build mode)", Input.mouse_mode == Input.MOUSE_MODE_VISIBLE)
	UiModal.open(a)
	UiModal.open(b)
	b.free()
	_check("a freed modal drops off the stack", UiModal.top() == a)
	UiModal.reset()
	_check("reset clears the stack and unlocks", not UiModal.is_open() and not ctrl.locked)
	UiModal.ctrl = null
	a.free()
	ctrl.free()
