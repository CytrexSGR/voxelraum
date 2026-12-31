extends SceneTree
## Stage 2(a) track F, the foundation commit (docs/plan-hangar.md): the hangar block ids and their tables, footprints and the
## launch lane in all 24 orientations, POWER / FAMILY_ALSO / mount_key / bay_mouth, economy rows and palettes, the Drones tuning
## knobs, data/combat/drones.json, the G and C actions, the signatures (HangarSystem, Drone, Subsystems, SubsystemWatch,
## Ship.target_sub) and that a hangar can be placed in build mode.
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_hangar_foundation.gd

const HANGARS: Array[int] = [Blocks.HANGAR_S, Blocks.HANGAR_M]
const NEW_IDS: Array[int] = [Blocks.HANGAR_S, Blocks.HANGAR_M, Blocks.HANGAR_SHELL]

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
	_run()


func _run() -> void:
	await process_frame
	InputSetup.install()
	VoxelBody.async_meshing = false
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder
	_test_tables()
	_test_footprints()
	_test_module_tables()
	_test_economy()
	_test_tuning_and_data()
	_test_input()
	await _test_stubs()
	await _test_build_placement()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- block tables ------------------------------------------------------------------------------

func _test_tables() -> void:
	var n := Blocks.COUNT
	_check("ids: HANGAR_S, HANGAR_M, HANGAR_SHELL come right after PORT_RING, the mining rig after them, COUNT is NEON + 27",
		Blocks.HANGAR_S == Blocks.PORT_RING + 1 and Blocks.HANGAR_M == Blocks.PORT_RING + 2
		and Blocks.HANGAR_SHELL == Blocks.PORT_RING + 3 and Blocks.MINING_RIG == Blocks.HANGAR_SHELL + 1 and Blocks.COUNT == Blocks.NEON + 27 and Blocks.COUNT == 73)
	_check("every hangar id has a row in every COUNT-sized table",
		Blocks.MASS.size() == n and Blocks.HP.size() == n and Blocks.CLASS.size() == n and Blocks.GLOW.size() == n
		and Blocks.SRGB.size() == n and Blocks.NAME.size() == n and Blocks.ROLE.size() == n and Blocks.SHAPE.size() == n
		and Blocks.PAINTABLE.size() == n, "COUNT=%d mass=%d hp=%d name=%d role=%d" % [n, Blocks.MASS.size(), Blocks.HP.size(),
			Blocks.NAME.size(), Blocks.ROLE.size()])
	var bad := ""
	for id in NEW_IDS:
		if Blocks.MASS[id] <= 0.0 or Blocks.HP[id] <= 0.0 or (Blocks.NAME[id] as String) == "" or Blocks.SRGB[id].a <= 0.0 \
				or Blocks.CLASS[id] != Blocks.CLASS_HULL or Blocks.SHAPE[id] != Blocks.SHAPE_CUBE \
				or Blocks.ROLE[id] < 0 or Blocks.ROLE[id] >= Roles.ROLE_COUNT:
			bad += " %d" % id
	_check("hangar ids: mass, hp, name, colour, hull class, cube shape, a valid role", bad == "", "bad:" + bad)
	_check("id_by_name finds the three ids",
		Blocks.id_by_name("HANGAR_S") == Blocks.HANGAR_S and Blocks.id_by_name("HANGAR_M") == Blocks.HANGAR_M
		and Blocks.id_by_name("HANGAR_SHELL") == Blocks.HANGAR_SHELL)
	_check("the hangar blocks take no paint and are no armour", not Blocks.PAINTABLE[Blocks.HANGAR_S]
		and not Blocks.PAINTABLE[Blocks.HANGAR_M] and not Blocks.PAINTABLE[Blocks.HANGAR_SHELL]
		and not Blocks.is_armor(Blocks.HANGAR_S) and not Blocks.is_armor(Blocks.HANGAR_SHELL))
	_check("earlier ids did not move", Blocks.LASER_M == 21 and Blocks.NEON == 46 and Blocks.PORT_RING == Blocks.NEON + 22,
		"%d %d %d" % [Blocks.LASER_M, Blocks.NEON, Blocks.PORT_RING])


# --- footprints and the launch lane ------------------------------------------------------------

func _test_footprints() -> void:
	var ok_s := Modules.footprint(Blocks.HANGAR_S, 0).size() == 18 and Modules.footprint_ids(Blocks.HANGAR_S).size() == 18
	var ok_m := Modules.footprint(Blocks.HANGAR_M, 0).size() == 75 and Modules.footprint_ids(Blocks.HANGAR_M).size() == 75
	_check("HANGAR_S is 3x2x3 (18 cells), HANGAR_M is 5x3x5 (75 cells)", ok_s and ok_m)
	var fill_ok := true
	for id in HANGARS:
		var ids := Modules.footprint_ids(id)
		fill_ok = fill_ok and ids[0] == id and Modules.footprint(id, 0)[0] == Vector3i.ZERO
		for k in range(1, ids.size()):
			fill_ok = fill_ok and ids[k] == Blocks.HANGAR_SHELL
	_check("anchor first, every other cell is HANGAR_SHELL", fill_ok)
	var box_s := _bounds(Modules.footprint(Blocks.HANGAR_S, 0))
	var box_m := _bounds(Modules.footprint(Blocks.HANGAR_M, 0))
	_check("rot 0 extents: S x -1..1 y 0..1 z -1..1, M x -2..2 y 0..2 z -2..2",
		box_s == [Vector3i(-1, 0, -1), Vector3i(1, 1, 1)] and box_m == [Vector3i(-2, 0, -2), Vector3i(2, 2, 2)], str(box_s) + str(box_m))
	var lane_ok := true
	var disjoint := true
	var follows := true
	var mirror_ok := true
	var lane_n := true
	var why := ""
	for id in HANGARS:
		var top := 1 if id == Blocks.HANGAR_S else 2
		for rot in Modules.ORIENT_COUNT:
			var lane := Modules.clearance(id, rot)
			var fp := Modules.footprint(id, rot)
			lane_n = lane_n and lane.size() == 27
			var up := Modules.rotate(rot, Vector3i.UP)
			for o in lane:
				if fp.has(o):
					disjoint = false
			# The lane is three cells deep along the local +Y axis, starting right above the footprint, and 3 x 3 wide.
			var lb := _local_bounds(lane, rot)
			if lb != [Vector3i(-1, top + 1, -1), Vector3i(1, top + 3, 1)]:
				lane_ok = false
				why = "id %d rot %d: %s" % [id, rot, str(lb)]
			var fb := _local_bounds(fp, rot)
			var local_top: int = (fb[1] as Vector3i).y
			follows = follows and local_top == top and up == Modules.rotate(rot, Vector3i(0, 1, 0))
			# Mirror across the body's x axis: footprint and lane mirror with it.
			var mr := Modules.mirror_x(rot)
			for o in Modules.footprint(id, mr):
				if not fp.has(Vector3i(-o.x, o.y, o.z)):
					mirror_ok = false
			for o in Modules.clearance(id, mr):
				if not lane.has(Vector3i(-o.x, o.y, o.z)):
					mirror_ok = false
	_check("launch lane: 27 cells in all 24 orientations", lane_n)
	_check("launch lane: 3 cells above the footprint along local +Y, 3x3 wide, in all 24 orientations", lane_ok, why)
	_check("launch lane and footprint never overlap", disjoint)
	_check("footprint top follows the module's +Y in all 24 orientations", follows)
	_check("mirror_x maps footprint and lane to their mirror image (all 24 orientations)", mirror_ok)


## [min, max] of a set of offsets.
func _bounds(offs: Array[Vector3i]) -> Array:
	var mn := offs[0]
	var mx := offs[0]
	for o in offs:
		mn = mn.min(o)
		mx = mx.max(o)
	return [mn, mx]


## Bounds of the offsets taken back into the module's own frame (undo the orientation).
func _local_bounds(offs: Array[Vector3i], rot: int) -> Array:
	var inv := Modules.basis(rot).inverse()
	var out: Array[Vector3i] = []
	for o in offs:
		var v := inv * Vector3(o)
		out.append(Vector3i(roundi(v.x), roundi(v.y), roundi(v.z)))
	return _bounds(out)


# --- module tables -----------------------------------------------------------------------------

func _test_module_tables() -> void:
	_check("POWER: HANGAR_S 2, HANGAR_M 6", Modules.POWER[Blocks.HANGAR_S] == 2 and Modules.POWER[Blocks.HANGAR_M] == 6)
	_check("FAMILY_ALSO: HANGAR_M counts in the HANGAR_S family", Modules.FAMILY_ALSO[Blocks.HANGAR_M] == Blocks.HANGAR_S)
	_check("HANGARS lists both anchors", Modules.HANGARS == HANGARS)
	_check("both are module anchors, the shell is a filler",
		Modules.is_anchor(Blocks.HANGAR_S) and Modules.is_anchor(Blocks.HANGAR_M) and Modules.is_filler(Blocks.HANGAR_SHELL)
		and not Modules.is_anchor(Blocks.HANGAR_SHELL))
	_check("mount_key: hangar_s and hangar_m",
		Modules.mount_key(Blocks.HANGAR_S) == "hangar_s" and Modules.mount_key(Blocks.HANGAR_M) == "hangar_m")
	var mouth_ok := true
	for id in HANGARS:
		var top := 1.5 if id == Blocks.HANGAR_S else 2.5
		for rot in Modules.ORIENT_COUNT:
			var want := Modules.basis(rot) * Vector3(0, top, 0)
			mouth_ok = mouth_ok and Modules.bay_mouth(id, rot).is_equal_approx(want)
	_check("bay_mouth: centre of the open top face, rotated with the module (24 orientations)", mouth_ok)
	_check("bay_mouth of a block that is no hangar is zero", Modules.bay_mouth(Blocks.TURRET, 3) == Vector3.ZERO)
	var g := VoxelGrid.new(24, 12, 24)
	_check("stamp: S and M stand, find_anchor finds each from a shell cell",
		Modules.stamp(g, Vector3i(4, 1, 4), Blocks.HANGAR_S, 0) and Modules.stamp(g, Vector3i(14, 1, 14), Blocks.HANGAR_M, 0)
		and Modules.find_anchor(g, Vector3i(5, 2, 5)) == Vector3i(4, 1, 4)
		and Modules.find_anchor(g, Vector3i(16, 3, 12)) == Vector3i(14, 1, 14))
	_check("units: one S and one M give 2 + 6 = 8 in the HANGAR_S family; anchors lists both",
		Modules.units(g, Blocks.HANGAR_S) == 8 and Modules.anchors(g, Blocks.HANGAR_S).size() == 2)
	_check("intact_fraction 1.0 for a fresh hangar", is_equal_approx(Modules.intact_fraction(g, Vector3i(14, 1, 14)), 1.0))


# --- economy ------------------------------------------------------------------------------------

func _test_economy() -> void:
	_check("COST HANGAR_S {steel 10, parts 6}", Economy.cost_of(Blocks.HANGAR_S) == {Economy.STEEL: 10.0, Economy.PARTS: 6.0})
	_check("COST HANGAR_M {steel 24, crystal 4, parts 12}",
		Economy.cost_of(Blocks.HANGAR_M) == {Economy.STEEL: 24.0, Economy.CRYSTAL: 4.0, Economy.PARTS: 12.0})
	_check("buildable: the anchors yes, the shell no", Economy.buildable(Blocks.HANGAR_S) and Economy.buildable(Blocks.HANGAR_M)
		and not Economy.buildable(Blocks.HANGAR_SHELL))
	_check("SHIP_UNLOCK: HANGAR_S 3, HANGAR_M 4", Economy.SHIP_UNLOCK[Blocks.HANGAR_S] == 3 and Economy.SHIP_UNLOCK[Blocks.HANGAR_M] == 4)
	_check("ship palette: the hangars sit in the Modules group",
		(_group(Economy.SHIP_GROUPS, "Modules")).has(Blocks.HANGAR_S) and (_group(Economy.SHIP_GROUPS, "Modules")).has(Blocks.HANGAR_M))
	_check("station palette: the hangars sit in the Defense group",
		(_group(Economy.STATION_GROUPS, "Defense")).has(Blocks.HANGAR_S) and (_group(Economy.STATION_GROUPS, "Defense")).has(Blocks.HANGAR_M))
	_check("flat palettes are the groups concatenated and carry the hangars",
		Economy.SHIP_PALETTE == _concat(Economy.SHIP_GROUPS) and Economy.STATION_PALETTE == _concat(Economy.STATION_GROUPS)
		and Economy.SHIP_PALETTE.has(Blocks.HANGAR_M) and Economy.STATION_PALETTE.has(Blocks.HANGAR_S))


func _group(groups: Array[Dictionary], gname: String) -> Array:
	for gr in groups:
		if gr["name"] == gname:
			return gr["ids"] as Array
	return []


func _concat(groups: Array[Dictionary]) -> Array[int]:
	var out: Array[int] = []
	for gr in groups:
		for id: int in gr["ids"] as Array:
			out.append(id)
	return out


# --- tuning and data -----------------------------------------------------------------------------

func _test_tuning_and_data() -> void:
	var t := Tuning.g()
	_check("Drones knobs: defaults D1, D8, D9",
		is_equal_approx(t.drone_rebuild_s, 40.0) and t.drone_rebuild_cost.is_empty() and is_equal_approx(t.drone_orphan_s, 30.0)
		and t.drone_cap_world == 16 and is_equal_approx(t.drone_leash_m, 900.0) and is_equal_approx(t.drone_engage_m, 700.0)
		and is_equal_approx(t.drone_speed_mult, 1.3))
	_check("Drones knobs: D11 raid_carrier_from 3, npc_hangars 1", t.raid_carrier_from == 3 and t.npc_hangars == 1)
	var f := FileAccess.open("res://data/combat/drones.json", FileAccess.READ)
	_check("data/combat/drones.json exists", f != null)
	if f == null:
		return
	var d: Variant = JSON.parse_string(f.get_as_text())
	_check("drones.json parses to a dictionary with kinds and hangars", d is Dictionary and (d as Dictionary).has("kinds") and (d as Dictionary).has("hangars"))
	if not (d is Dictionary):
		return
	var kinds := (d as Dictionary)["kinds"] as Dictionary
	var hangars := (d as Dictionary)["hangars"] as Dictionary
	_check("D4: two kinds, combat (cannon_s) and interceptor (pd_s)",
		kinds.size() == 2 and ((kinds["combat"] as Dictionary)["weapon"] as String) == "cannon_s"
		and ((kinds["interceptor"] as Dictionary)["weapon"] as String) == "pd_s")
	var weapons_ok := true
	for k: String in kinds:
		var wid := (kinds[k] as Dictionary)["weapon"] as String
		weapons_ok = weapons_ok and Weapons.get_def(wid) != null
	_check("every drone kind names a weapon def that exists", weapons_ok)
	var mix_ok := true
	for k: String in hangars:
		for kind: String in hangars[k] as Dictionary:
			mix_ok = mix_ok and kinds.has(kind)
	_check("D5: HANGAR_S holds 2 combat; HANGAR_M 4 combat and 2 interceptors; every mix names a kind",
		mix_ok and hangars.size() == 2 and _mix(hangars["hangar_s"] as Dictionary) == "combat:2"
		and _mix(hangars["hangar_m"] as Dictionary) == "combat:4 interceptor:2")
	var keys_ok := true
	for id in HANGARS:
		keys_ok = keys_ok and hangars.has(Modules.mount_key(id))
	_check("the mix keys are the mount keys", keys_ok)


## "combat:4 interceptor:2" (JSON numbers are floats, so compare them as text of ints).
func _mix(m: Dictionary) -> String:
	var keys: Array = m.keys()
	keys.sort()
	var parts: Array[String] = []
	for k: String in keys:
		parts.append("%s:%d" % [k, roundi(m[k] as float)])
	return " ".join(parts)


# --- input ---------------------------------------------------------------------------------------

func _test_input() -> void:
	_check("actions hangar_mode (G) and target_subsystem (C) exist and are bound",
		_has_key("hangar_mode", KEY_G) and _has_key("target_subsystem", KEY_C))
	_check("the build tools keep G and C", _has_key("build_tool_box", KEY_G) and _has_key("build_tool_copy", KEY_C))


func _has_key(action: String, code: Key) -> bool:
	if not InputMap.has_action(action):
		return false
	for e in InputMap.action_get_events(action):
		var k := e as InputEventKey
		if k != null and k.physical_keycode == code:
			return true
	return false


# --- stubs ---------------------------------------------------------------------------------------

func _test_stubs() -> void:
	var s := Ship.new()
	_holder.add_child(s)
	s.setup_ship(Blueprints.player(), 0)
	await physics_frame
	_check("Ship.target_sub starts at -1", s.target_sub == -1)
	_check("HangarSystem enum Mode {AUTO, DEFEND, DOCK}", HangarSystem.Mode.AUTO == 0 and HangarSystem.Mode.DEFEND == 1 and HangarSystem.Mode.DOCK == 2)
	var hs := HangarSystem.attach(s)
	_check("HangarSystem.attach returns the node, of() finds it, a second attach returns the same one",
		hs != null and HangarSystem.of(s) == hs and HangarSystem.attach(s) == hs)
	_check("stub state: mode AUTO, capacity 0, nothing docked, nothing out",
		hs.mode == HangarSystem.Mode.AUTO and hs.capacity() == 0 and hs.docked() == 0 and hs.out().is_empty())
	hs.set_mode(HangarSystem.Mode.DOCK)
	_check("set_mode stores the mode", hs.mode == HangarSystem.Mode.DOCK)
	_check("stub is inert: no processing", not hs.is_processing() and not hs.is_physics_processing())
	_check("HangarSystem has the three signals", hs.has_signal("drone_launched") and hs.has_signal("drone_lost") and hs.has_signal("hangar_lost"))
	_check("HangarSystem.of on null and on a body without it is null", HangarSystem.of(null) == null)
	var sw := SubsystemWatch.attach(s)
	_check("SubsystemWatch.attach returns a node with the signal `lost`", sw != null and sw.has_signal("lost") and SubsystemWatch.attach(s) == sw)
	_check("Subsystems.Kind enum", Subsystems.Kind.CORE == 0 and Subsystems.Kind.THRUSTER == 1 and Subsystems.Kind.SHIELD == 2
		and Subsystems.Kind.WEAPON == 3 and Subsystems.Kind.HANGAR == 4 and Subsystems.Kind.JUMP == 5)
	_check("Subsystems: the starter ship lists its subsystems, a cell that is none gives the centre of mass",
		not Subsystems.list(s).is_empty() and Subsystems.world_point(s, 0).is_equal_approx(s.com_world()))
	var d := Drone.new()
	_check("Drone extends Ship and carries carrier and kind", d is Ship and d.carrier == null and d.kind == "")
	_check("Drone.blueprint stub returns a dictionary", Drone.blueprint("combat") is Dictionary)
	d.free()
	# Combat.dress hooks both onto a fresh body.
	var s2 := Ship.new()
	_holder.add_child(s2)
	s2.setup_ship(Blueprints.player(), 0)
	Combat.dress(s2)
	_check("Combat.dress attaches the hangar system and the subsystem watch",
		HangarSystem.of(s2) != null and s2.get_node_or_null("SubsystemWatch") != null)
	s.queue_free()
	s2.queue_free()


# --- build mode -----------------------------------------------------------------------------------

func _slab() -> Dictionary:
	var g := VoxelGrid.new(40, 12, 40)
	for x in range(4, 36):
		for z in range(4, 36):
			for y in 2:
				g.set_at(x, y, z, Blocks.S_HULL)
	g.set_at(20, 1, 20, Blocks.CORE)
	return {"grid": g, "voxel_size": 1.0}


func _test_build_placement() -> void:
	_station = Station.new()
	_holder.add_child(_station)
	_station.setup_station(_slab())
	_ship = Ship.new()
	_holder.add_child(_ship)
	_ship.setup_ship(Blueprints.player(), 0)
	_ship.global_position = Vector3(0, 0, 40)
	_build = BuildMode.new()
	_holder.add_child(_build)
	_build.setup(_station, _ship)
	_build.target = _station
	_station.storage[Economy.STEEL] = 150.0
	_station.storage[Economy.CRYSTAL] = 50.0
	_station.storage[Economy.PARTS] = 50.0
	await physics_frame
	var g := _station.grid
	var steel0 := _station.amount(Economy.STEEL)
	var n0 := g.count
	var placed := _build.place_module(Vector3i(14, 2, 12), Blocks.HANGAR_S, 0)
	_check("HANGAR_S placed in build mode: 18 cells, one anchor, cost 10 steel and 6 parts",
		placed == 18 and g.count == n0 + 18 and g.count_of(Blocks.HANGAR_S) == 1 and g.count_of(Blocks.HANGAR_SHELL) == 17
		and absf(_station.amount(Economy.STEEL) - (steel0 - 10.0)) < 0.001, "%d placed, steel %f" % [placed, _station.amount(Economy.STEEL)])
	var placed_m := _build.place_module(Vector3i(26, 2, 12), Blocks.HANGAR_M, 0)
	_check("HANGAR_M placed in build mode: 75 cells", placed_m == 75 and g.count_of(Blocks.HANGAR_M) == 1, str(placed_m))
	_check("a block in the lane refuses the next hangar with the bay mouth text (track A)",
		_blocked_lane_text() == "Bay mouth blocked: keep 3 cells free above the hangar")
	var refund0 := _station.amount(Economy.STEEL)
	var removed := _build.remove_module_at(Vector3i(14, 2, 12))
	_check("removing the hangar takes the whole module out and refunds its cost",
		removed == 18 and g.count_of(Blocks.HANGAR_S) == 0 and g.count_of(Blocks.HANGAR_SHELL) == 74
		and _station.amount(Economy.STEEL) > refund0, "%d removed" % removed)


func _blocked_lane_text() -> String:
	_station.grid.set_at(14, 5, 22, Blocks.S_HULL)   # inside the lane (y 4..6) of a HANGAR_S anchored at (14, 2, 22)
	var why := _build.check_module_space(Vector3i(14, 2, 22), Blocks.HANGAR_S, 0)
	_station.grid.set_at(14, 5, 22, Blocks.AIR)
	return why
