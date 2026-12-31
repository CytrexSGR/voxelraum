extends SceneTree
## Hardpoint caps (docs/design-items.md 3.0, 3.1) and the live numbers of build mode: the class of a hull, the caps per
## class, the refusal on every build path, the NPC fits, and the stat strip that build mode shows.
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_hardpoints.gd

var _failed := 0
var _holder: Node3D
var _station: Station
var _ship: Ship
var _build: BuildMode
var _state: GameState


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
	await process_frame
	InputSetup.install()
	VoxelBody.async_meshing = false
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder
	_test_caps_table()
	_test_hull_class()
	_test_refusal_text()
	_test_npc_fits()
	await _test_build_paths()
	_test_sheet_line()
	_test_live_numbers()
	_test_strip_text()
	_test_live_speed()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _caps(id: String) -> Array[int]:
	var d := ShipClasses.get_def(id)
	return [d.hp_s, d.hp_m, d.hp_l, d.shield_max]


func _test_caps_table() -> void:
	var want := {"fighter": [4, 0, 0, 1], "corvette": [6, 2, 0, 1], "frigate": [8, 4, 1, 2], "cruiser": [10, 8, 2, 3],
		"capital": [14, 14, 5, 4], "freighter": [4, 1, 0, 1], "miner": [3, 0, 0, 0], "tug": [2, 0, 0, 0]}
	for id: String in want:
		var got := _caps(id)
		var w := want[id] as Array
		_check("caps: " + id, got[0] == (w[0] as int) and got[1] == (w[1] as int) and got[2] == (w[2] as int) and got[3] == (w[3] as int), str(got))


func _class_of(length_m: float, cells: int) -> String:
	return ShipClasses.hull_class(length_m, cells).id


func _test_hull_class() -> void:
	_check("class: the 18 m starter is a fighter", _class_of(18.0, 1295) == "fighter", _class_of(18.0, 1295))
	_check("class: a 25 m needle stays a fighter", _class_of(25.0, 60) == "fighter")
	_check("class: 25 m with 1500 blocks is a corvette", _class_of(25.0, 1500) == "corvette")
	_check("class: 1499 blocks are too few", _class_of(25.0, 1499) == "fighter")
	_check("class: 40 m with 4000 blocks is a frigate", _class_of(40.0, 4000) == "frigate")
	_check("class: 40 m with 2000 blocks is a corvette", _class_of(40.0, 2000) == "corvette")
	_check("class: a fat short hull stays a fighter", _class_of(12.0, 9000) == "fighter")
	_check("class: 200 m with 30000 blocks is a capital", _class_of(200.0, 30000) == "capital")
	_check("class: 200 m with 13000 blocks is a cruiser", _class_of(200.0, 13000) == "cruiser")


func _refusal(length_m: float, cells: int, have: Dictionary, added: Dictionary, level := 5) -> String:
	return ShipClasses.hardpoint_refusal(length_m, cells, have, added, level)


func _test_refusal_text() -> void:
	var r := _refusal(18.0, 1600, {"s": 2}, {"m": 1})
	_check("text: no M on a fighter", r == "Fighter: no M weapons (0/0). Lengthen the hull to 19 m for a corvette.", r)
	r = _refusal(18.0, 1300, {}, {"m": 1})
	_check("text: blocks are named when they are short too", r == "Fighter: no M weapons (0/0). Lengthen the hull to 19 m and reach 1 500 blocks for a corvette.", r)
	r = _refusal(22.0, 1300, {}, {"m": 1})
	_check("text: only blocks short", r == "Fighter: no M weapons (0/0). Build 200 more blocks for a corvette.", r)
	r = _refusal(18.0, 1600, {"s": 4}, {"s": 1})
	_check("text: all S mounts used", r == "Fighter: no free S weapon mounts (4/4). Lengthen the hull to 19 m for a corvette.", r)
	r = _refusal(18.0, 1600, {"shield": 1}, {"shield": 1})
	_check("text: the second shield", r.begins_with("Fighter: no free shield mounts (1/1)."), r)
	_check("text: skips classes that hold no more", r.ends_with("Lengthen the hull to 38 m and reach 4 000 blocks for a frigate."), r)
	r = _refusal(18.0, 1600, {}, {"m": 1}, 1)
	_check("text: the shipyard level too", r.ends_with("for a corvette (shipyard level 2)."), r)
	r = _refusal(200.0, 40000, {"l": 5}, {"l": 1})
	_check("text: nothing bigger than a capital", r == "Capital: no free L weapon mounts (5/5).", r)
	_check("text: within the caps", _refusal(18.0, 1300, {"s": 2}, {"s": 2}) == "")
	_check("text: over a cap, nothing added of that kind", _refusal(18.0, 1300, {"m": 3}, {"s": 1}) == "")
	_check("text: no em dash", not r.contains("\u2014"))


func _points(bp: Dictionary) -> Dictionary:
	var s := DesignSheet.measure_grid(bp["grid"] as VoxelGrid, bp["voxel_size"] as float)
	return DesignSheet.hardpoints(s["counts"] as Dictionary)


func _fits(p: Dictionary, cls: ShipClassDef) -> bool:
	return (p["s"] as int) <= cls.hp_s and (p["m"] as int) <= cls.hp_m and (p["l"] as int) <= cls.hp_l and (p["shield"] as int) <= cls.shield_max


func _test_npc_fits() -> void:
	var p := _points(Blueprints.player())
	_check("starter: passes the fighter caps", _fits(p, ShipClasses.get_def("fighter")), str(p))
	for cls in ShipClasses.all():
		var bad: Array[String] = []
		for f: String in ["", "cranefolk", "lumen", "pirates", "salvagers", "shipwrights"]:
			for seed_value: int in [1, 2, 3, 4, 5]:
				var got := _points(Fleet.blueprint(cls.id, f, seed_value))
				if not _fits(got, cls):
					bad.append("%s/%d %s" % [f, seed_value, got])
		_check("npc: every %s fit is within the caps" % cls.id, bad.is_empty(), ", ".join(bad))


# --- build mode -------------------------------------------------------------------------------

func _fresh(creative := false) -> void:
	for n in _holder.get_children():
		n.queue_free()
	_state = GameState.new_creative(1) if creative else GameState.new_game(1)
	_station = Station.new()
	_station.free_build = true   # money is not what is tested here
	_holder.add_child(_station)
	_station.setup_station(Blueprints.station())
	_station.shipyard_level = Economy.SHIPYARD_MAX_LEVEL
	_ship = Ship.new()
	_holder.add_child(_ship)
	_ship.global_position = Vector3(0, 0, 90)
	_ship.setup_ship(Blueprints.player(), 0)
	_ship.global_position = Vector3(0, 0, 90)
	_build = BuildMode.new()
	_holder.add_child(_build)
	_build.setup(_station, _ship)
	_build.set_state(_state)
	_build.target = _ship


## Places `n` of block `id` anywhere on the ship (the first spots that take it). Returns the reason of the first refusal
## that is not about the spot, "" when all went in.
func _mount(id: int, n: int) -> String:
	var placed := 0
	var g := _ship.grid
	for y in range(g.sy, -1, -1):
		for z in g.sz:
			for x in g.sx:
				if placed >= n:
					return ""
				var c := Vector3i(x, y, z)
				if _ship.grid.get_at(c.x, c.y, c.z) != 0 or not _ship.can_place(c):
					continue
				var rot := _build.module_rot(Vector3i.UP)
				if _build.check_module_space(c, id, rot) != "":
					continue
				var why := _build.check_module(c, id, rot)
				if why != "":
					return why
				if _build.place_module(c, id, rot) == 0:
					return _build.message
				placed += 1
				g = _ship.grid
	return "" if placed >= n else "no spot"


func _test_build_paths() -> void:
	_fresh()
	await physics_frame
	_check("build: two more S weapons fit a fighter", _mount(Blocks.CANNON_S, 2) == "", _build.message)
	var why := _mount(Blocks.CANNON_S, 1)
	_check("build: the fifth S is refused with the reason", why.begins_with("Fighter: no free S weapon mounts (4/4)."), why)
	why = _mount(Blocks.TURRET, 1)
	_check("build: no M on a fighter", why.begins_with("Fighter: no M weapons (0/0)."), why)
	why = _mount(Blocks.LASER_L, 1)
	_check("build: no L on a fighter", why.begins_with("Fighter: no L weapons (0/0)."), why)
	why = _mount(Blocks.SHIELD_M, 1)
	_check("build: the second shield is refused", why.begins_with("Fighter: no free shield mounts (1/1)."), why)
	_check("build: hull still goes on", _mount(Blocks.HULL, 1) == "", _build.message)

	# The host path (a seat's batch) asks the same.
	_fresh()
	await physics_frame
	var at := _spot(Blocks.TURRET)
	var rot := _build.module_rot(Vector3i.UP)
	var cells: Array[Vector3i] = []
	for o in Modules.footprint(Blocks.TURRET, rot):
		cells.append(at + o)
	var ids := PackedByteArray(Modules.footprint_ids(Blocks.TURRET))
	var rots := PackedByteArray()
	rots.resize(cells.size())
	rots[0] = rot
	var before := _ship.grid.count
	var res := _build.cmd_place("ship", cells, ids, rots, PackedByteArray())
	_check("host: build.place is refused with the reason", not res.ok and res.reason.begins_with("Fighter: no M weapons"), res.reason)
	_check("host: nothing was built", _ship.grid.count == before)

	# Paste and blueprint import: refused with the reason, nothing stripped.
	var clip := VoxelClip.new()
	var g := VoxelGrid.new(3, 2, 3)
	for x in 3:
		for z in 3:
			g.set_at(x, 0, z, Blocks.HULL)
	g.set_at(1, 1, 1, Blocks.SHIELD_M if Modules.footprint_ids(Blocks.SHIELD_M).size() == 1 else Blocks.CANNON_S)
	for x in 3:
		g.set_at(x, 1, 0, Blocks.CANNON_S)
	clip = VoxelClip.from_region(g, Vector3i.ZERO, Vector3i(2, 1, 2))
	var origin := _paste_spot(clip)
	_check("paste: a spot for the clip", origin != Vector3i(-999, 0, 0))
	before = _ship.grid.count
	var preview := _build._paste_preview(clip, origin)
	_check("paste: the ghost is red and says why", preview == BuildMode.Preview.BAD and _build._paste_why.begins_with("Fighter: "), _build._paste_why)
	var n := _build.paste_at(origin, clip)
	_check("paste: refused whole, nothing stripped", n == 0 and _ship.grid.count == before and _build.message.begins_with("Fighter: "), "%d %s" % [n, _build.message])

	# Undo of a removal and patching a destroyed gun put back what was there.
	_fresh()
	await physics_frame
	var gun := _ship.grid.coords(Modules.anchors(_ship.grid, Blocks.LASER)[0])
	var gun_id := _ship.grid.get_at(gun.x, gun.y, gun.z)
	_mount(Blocks.CANNON_S, 2)
	gun = _ship.grid.coords(Modules.anchors(_ship.grid, Blocks.LASER)[0])
	_ship.remove_cells([gun] as Array[Vector3i])
	_check("patch: the check counts what the design holds", _build._hardpoint_why([gun] as Array[Vector3i], PackedByteArray([gun_id])) == "",
		_build._hardpoint_why([gun] as Array[Vector3i], PackedByteArray([gun_id])))

	# A ship over a cap keeps what it has; only further weapons are refused.
	_fresh(true)
	await physics_frame
	_check("creative: M weapons on a fighter", _mount(Blocks.TURRET, 1) == "", _build.message)
	_state.creative = false
	var turret := _ship.grid.coords(Modules.anchors(_ship.grid, Blocks.TURRET)[0])
	var gone := _build.cmd_remove("ship", Modules.module_cells(_ship.grid, turret))
	var back := _build.cmd_undo("ship")
	_check("over the cap: undo brings a removed one back", gone.ok and back.ok and _ship.grid.count_of(Blocks.TURRET) == 1, "%s %s" % [gone.reason, back.reason])
	_check("over the cap: hull still goes on", _mount(Blocks.HULL, 1) == "", _build.message)
	why = _mount(Blocks.TURRET, 1)
	_check("over the cap: no further M", why.begins_with("Fighter: no M weapons (1/0)."), why)
	_check("over the cap: it stays", _ship.grid.count_of(Blocks.TURRET) == 1)
	_fresh(true)
	await physics_frame
	_check("creative: no caps at all", _mount(Blocks.CANNON_S, 6) == "" and _mount(Blocks.SHIELD_M, 1) == "", _build.message)


func _spot(id: int) -> Vector3i:
	var g := _ship.grid
	var rot := _build.module_rot(Vector3i.UP)
	for y in range(g.sy, -1, -1):
		for z in g.sz:
			for x in g.sx:
				var c := Vector3i(x, y, z)
				if _ship.grid.get_at(x, y, z) == 0 and _build.check_module_space(c, id, rot) == "":
					return c
	return Vector3i(-999, 0, 0)


func _paste_spot(clip: VoxelClip) -> Vector3i:
	var g := _ship.grid
	for y in range(g.sy, -1, -1):
		for z in g.sz:
			for x in g.sx:
				var c := Vector3i(x, y, z)
				var plan := _build._paste_plan(c, clip)
				if (plan["error"] as String) == "" and (plan["left_text"] as String) == "":
					return c
	return Vector3i(-999, 0, 0)


# --- sheet and strip --------------------------------------------------------------------------

func _test_sheet_line() -> void:
	var clip := VoxelClip.from_region(Blueprints.player()["grid"] as VoxelGrid, Vector3i.ZERO,
		Vector3i((Blueprints.player()["grid"] as VoxelGrid).sx - 1, (Blueprints.player()["grid"] as VoxelGrid).sy - 1, (Blueprints.player()["grid"] as VoxelGrid).sz - 1))
	clip.kind = "ship"
	var lines := DesignSheet.lines(DesignSheet.measure(clip))
	_check("sheet: hardpoints of a ship design", lines.has("Hardpoints (Fighter): S 2/4, M 0/0, L 0/0, shields 1/1"), str(lines))
	clip.kind = "station"
	var st := "\n".join(DesignSheet.lines(DesignSheet.measure(clip)))
	_check("sheet: none for a station design", not st.contains("Hardpoints"), st)


func _test_live_numbers() -> void:
	var bp := Blueprints.player()
	var g := bp["grid"] as VoxelGrid
	var s := DesignSheet.measure_grid(g, 0.5)
	var l := DesignSheet.live(g, 0.5)
	_check("live: mass as the sheet", absf((l["mass"] as float) - (s["mass"] as float)) < 0.01, "%s %s" % [l["mass"], s["mass"]])
	_check("live: thrusters and acceleration as the sheet", (l["thrusters"] as int) == (s["thruster_units"] as int) and absf((l["accel"] as float) - (s["accel"] as float)) < 0.01)
	var sh := s["shields"] as Dictionary
	_check("live: shield as the sheet", is_equal_approx(l["shield"] as float, sh["capacity"] as float))
	var p := DesignSheet.hardpoints(s["counts"] as Dictionary)
	_check("live: hardpoints as the sheet", (l["points"] as Dictionary) == p, str(l["points"]))
	_check("live: cargo as the sheet", is_equal_approx(l["goods"] as float, s["cargo"] as float))
	_check("live: ore hold is a multiple of the goods hold", is_equal_approx(l["ore"] as float, (l["goods"] as float) * Tuning.g().ore_hold_mult))
	_ship = Ship.new()
	_holder.add_child(_ship)
	_ship.setup_ship(bp, 0)
	var want := rad_to_deg(_ship.torque_max() / _ship.inertia.y)
	_check("live: turn rate is torque over inertia of the body", absf((l["turn"] as float) - want) < want * 0.001, "%s %s" % [l["turn"], want])

	# The block in hand: what one more would change.
	var after := DesignSheet.live_with(l, PackedByteArray([Blocks.ARMOR]))
	var dm := Blocks.MASS[Blocks.ARMOR] * 0.125
	_check("delta: mass of the block", is_equal_approx(after["mass"] as float, (l["mass"] as float) + dm))
	_check("delta: it slows the ship", (after["accel"] as float) < (l["accel"] as float))
	var tm := DesignSheet.live_with(l, PackedByteArray(Modules.footprint_ids(Blocks.THRUSTER_M)))
	_check("delta: an engine adds its units", (tm["thrusters"] as int) == (l["thrusters"] as int) + (Modules.POWER[Blocks.THRUSTER_M] as int))


func _texts(rows: Array) -> String:
	var out: Array[String] = []
	for r: Variant in rows:
		out.append((r as Array)[0] as String)
	return "\n".join(out)


func _colour_of(rows: Array, start: String) -> Color:
	for r: Variant in rows:
		if ((r as Array)[0] as String).begins_with(start):
			return (r as Array)[1] as Color
	return Color.BLACK


func _test_strip_text() -> void:
	var g := (Blueprints.player()["grid"] as VoxelGrid).copy()
	var l := DesignSheet.live(g, 0.5)
	var fighter := ShipClasses.get_def("fighter")
	var rows := BuildPanel.stat_rows(l, fighter, true)
	var t := _texts(rows)
	_check("strip: mass and acceleration", t.contains("Mass %.1f t" % (l["mass"] as float)) and t.contains("accel %.1f" % (l["accel"] as float)), t)
	_check("strip: turn rate", t.contains("Turn %d deg/s2" % roundi(l["turn"] as float)), t)
	_check("strip: weapons against the caps", t.contains("Weapons S 2/4  M 0/0  L 0/0"), t)
	_check("strip: shields against the cap", t.contains("Shields 1/1"), t)
	_check("strip: holds", t.contains("Goods hold") and t.contains("ore hold"), t)
	_check("strip: no beam line below the limit", not t.contains("Laser"), t)
	_check("strip: no thruster warning with engines", not t.contains("Thrusters 0"), t)
	_check("strip: no em dash", not t.contains("\u2014"), t)
	_check("strip: no caps in creative", _texts(BuildPanel.stat_rows(l, null, true)).contains("Weapons S 2  M 0  L 0"))
	for k in 18:
		g.set_at(k % 9 + 1, g.sy - 1, floori(float(k) / 9.0) + 1, Blocks.LASER_M)
	for i in Modules.anchors(g, Blocks.THRUSTER):
		g.set_index(i, Blocks.HULL)
	rows = BuildPanel.stat_rows(DesignSheet.live(g, 0.5), fighter, true)
	t = _texts(rows)
	_check("strip: how many beams fire", t.contains("Laser 6 of 20 fire"), t)
	_check("strip: no thrusters, in the warning colour", t.contains("Thrusters 0") and _colour_of(rows, "Thrusters 0") == BuildPanel.COL_PART, t)
	_check("strip: over a cap is red", _colour_of(rows, "Weapons") == BuildPanel.COL_BAD)
	var st := _texts(BuildPanel.stat_rows(DesignSheet.live(Blueprints.station()["grid"] as VoxelGrid, 1.0), null, false))
	_check("strip: a station has no flight numbers", st.contains("Mass") and not st.contains("accel") and not st.contains("Thrusters"), st)
	var same := BuildPanel.delta_text(l, DesignSheet.live_with(l, PackedByteArray([Blocks.HULL])), true)
	_check("delta: no acceleration that reads the same", not same.contains("acceleration"), same)
	var heap := PackedByteArray()
	heap.resize(64)
	heap.fill(Blocks.ARMOR)
	var held := DesignSheet.live_with(l, heap)
	var d := BuildPanel.delta_text(l, held, true)
	_check("delta: the line", d == "+%.1f t, acceleration %.1f to %.1f" % [(held["mass"] as float) - (l["mass"] as float), l["accel"], held["accel"]], d)


## The strip is worked out anew while he builds: a 60 000 block grid must not cost a frame.
func _test_live_speed() -> void:
	var g := VoxelGrid.new(42, 42, 42)
	var n := 0
	for z in range(1, 41):
		for y in range(1, 41):
			for x in range(1, 39):
				if n < 60000:
					g.set_at(x, y, z, Blocks.HULL)
					n += 1
	var best := INF
	for k in 5:
		var t0 := Time.get_ticks_usec()
		DesignSheet.live(g, 0.5)
		best = minf(best, float(Time.get_ticks_usec() - t0) / 1000.0)
	var t1 := Time.get_ticks_usec()
	DesignSheet.measure_grid(g, 0.5)
	var full := float(Time.get_ticks_usec() - t1) / 1000.0
	print("TIME live %.2f ms, measure_grid %.1f ms on %d blocks" % [best, full, g.count])
	_check("speed: the live numbers of 60 000 blocks under 4 ms", best < 4.0, "%.2f ms" % best)
