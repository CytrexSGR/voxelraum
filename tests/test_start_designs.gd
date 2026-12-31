extends SceneTree
## The starting designs of the library (tools/make_start_designs.gd): twelve read-only ships by class. Each passes the rules
## of a player ship, his yard builds it from its bill, and the built ship flies every way and turns. The library and the
## Yard page list them by class below his own designs.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_start_designs.gd

## Classes in the order the lists show them, with how many there are.
const WANT := {"fighter": 2, "miner": 1, "corvette": 2, "tug": 1, "freighter": 2, "frigate": 2, "cruiser": 1, "capital": 1}
## Classes that no clip of 0.5 m blocks holds.
const BLOCKS_M := {"cruiser": 1.0, "capital": 2.0}

var _failed := 0
var _m: Main
var _yard: YardJobs
var _station: Station


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _run() -> void:
	await process_frame
	var scratch := OS.get_user_data_dir().path_join("start_designs")
	DirAccess.make_dir_recursive_absolute(scratch)
	BlueprintStore.dir_override = ""
	if DirAccess.dir_exists_absolute(BlueprintStore.USER_DIR):
		for f in DirAccess.get_files_at(BlueprintStore.USER_DIR):
			DirAccess.remove_absolute(BlueprintStore.USER_DIR + f)
	var rows := _starters()
	_test_list(rows)
	_m = await MpBoot.boot(self, 1, "home", scratch)
	_yard = _m.yard
	_station = _m.station
	_station.set_physics_process(false)  # the tests drive the work themselves
	await _test_library(rows)
	_test_yard_page(rows)
	for e in rows:
		await _test_design(e)
	await MpBoot.free_main(_m)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _starters() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for e in BlueprintStore.list():
		if e.has("class"):
			out.append(e)
	return out


func _test_list(rows: Array[Dictionary]) -> void:
	_check("list: twelve starting designs", rows.size() == 12, str(rows.size()))
	var order: Array[String] = []
	var names := {}
	var bytes := 0
	for e in rows:
		order.append(e["class"] as String)
		names[e["name"]] = true
		bytes += FileAccess.get_file_as_bytes(e["path"] as String).size()
		_check("list: %s is a read-only example with a short name" % e["name"], (e["example"] as bool) and (e["name"] as String).contains(", ")
				and (e["name"] as String).length() <= 30 and BlueprintStore.remove(e["path"] as String) == ERR_UNAUTHORIZED)
	var want: Array[String] = []
	for c: String in WANT:
		for i in WANT[c] as int:
			want.append(c)
	_check("list: by class, in the order of the yard levels", order == want, str(order))
	_check("list: no name twice", names.size() == rows.size())
	_check("list: small on disk (under 150 kB)", bytes < 150000, str(bytes))


func _test_library(rows: Array[Dictionary]) -> void:
	var own := VoxelClip.from_dict(BlueprintStore.load_clip(rows[0]["path"] as String).to_dict())
	BlueprintStore.save(own, "Mine")
	var dlg := BlueprintDialog.new()
	root.add_child(dlg)
	await process_frame
	dlg.refresh()
	var texts: Array[String] = []
	var saved := {}
	for it: TreeItem in dlg._tree.get_root().get_children():
		texts.append(it.get_text(0))
		saved[it.get_text(0)] = it.get_text(4)
	_check("library: his own design first", texts.size() > 1 and texts[0] == "Mine", str(texts))
	_check("library: then a heading by class", texts.size() > 1 and texts[1] == "Starting designs: Fighter", str(texts))
	var headings := texts.filter(func(t: String) -> bool: return t.begins_with("Starting designs: "))
	_check("library: one heading per class", headings.size() == WANT.size(), str(headings))
	var first := rows[0]
	_check("library: length and yard level", (saved.get("%s  (example)" % first["name"], "") as String) == "%d m, yard level 1" % roundi(first["length_m"] as float),
			str(saved))
	dlg.select_path(first["path"] as String)
	_check("library: a starting design is picked", dlg.selected_path == (first["path"] as String) and dlg.selected_cost_text() != "")
	dlg.queue_free()
	BlueprintStore.remove(BlueprintStore.user_dir() + "mine.vxbp")


func _test_yard_page(rows: Array[Dictionary]) -> void:
	_m.docked_at = "home"
	var own := BlueprintStore.load_clip(rows[0]["path"] as String)
	BlueprintStore.save(own, "Mine")
	var tab := ShipsTab.new()
	tab._main = _m
	tab._state = _m.state
	tab._view = {"cache": {}}
	var shown: Array = tab._designs(_yard, _station)
	_check("yard page: his own, then the starting designs", shown.size() == 13 and (shown[0]["name"] as String) == "Mine"
			and (shown[0]["group"] as String) == "" and (shown[1]["group"] as String) == "Starting designs: Fighter", str(shown.size()))
	# His own design is asked about on every refresh; the starting designs must add little to that.
	var mine := BlueprintStore.load_clip(BlueprintStore.user_dir() + "mine.vxbp").mesh_grid()
	var t := Time.get_ticks_usec()
	for i in 10:
		_yard.problem(mine, 0.5)
	var own_ms := (Time.get_ticks_usec() - t) / 10000.0
	t = Time.get_ticks_usec()
	for i in 10:
		tab._designs(_yard, _station)
	var each := (Time.get_ticks_usec() - t) / 10000.0
	print("MEASURE yard designs, refresh: %.2f ms, of it his own design %.2f ms" % [each, own_ms])
	_check("yard page: the starting designs add little to a refresh", each - own_ms < 4.0, "%.1f ms, own %.1f ms" % [each, own_ms])
	# Another tab, built at the next docking: the files are not measured again.
	tab._view = {"cache": {}}
	t = Time.get_ticks_usec()
	tab._designs(_yard, _station)
	each = (Time.get_ticks_usec() - t) / 1000.0
	print("MEASURE yard designs, next docking: %.2f ms" % each)
	_check("yard page: kept over dockings", each < 25.0, "%.1f ms" % each)
	tab.free()
	BlueprintStore.remove(BlueprintStore.user_dir() + "mine.vxbp")


func _test_design(e: Dictionary) -> void:
	var called := e["name"] as String
	var id := e["class"] as String
	var cls := ShipClasses.get_def(id)
	var clip := BlueprintStore.load_clip(e["path"] as String)
	_check("%s: loads as a ship" % called, clip != null and clip.is_ship())
	if clip == null:
		return
	# The list takes both from the file without decoding it.
	_check("%s: listed as it is" % called, clip.count() == (e["cells"] as int) and clip.size == (e["size"] as Vector3i),
			"%d %s" % [clip.count(), clip.size])
	var vs := BLOCKS_M.get(id, Ship.BASE_VOXEL_M) as float
	var g := clip.mesh_grid()
	var sheet := DesignSheet.measure(clip)
	var size := sheet["size_m"] as Vector3
	var length := size[size.max_axis_index()]
	var lv := e["level"] as int
	_check("%s: block size" % called, is_equal_approx(clip.voxel_size, vs), str(clip.voxel_size))
	_check("%s: the list tells what it is" % called, is_equal_approx(e["length_m"] as float, length) and (e["blocks"] as int) == clip.count(),
			"%s %s / %s %s" % [e["length_m"], e["blocks"], length, clip.count()])
	_check("%s: of the yard level of its class" % called, lv >= 1 and lv <= cls.player_level, "%d, class %d" % [lv, cls.player_level])
	var weapons := DesignSheet.hardpoints(sheet["counts"] as Dictionary)
	_check("%s: hardpoints" % called, ShipClasses.hardpoint_refusal(length, clip.count(), {}, weapons, lv) == "",
			ShipClasses.hardpoint_refusal(length, clip.count(), {}, weapons, lv))
	var guns := (weapons["s"] as int) + (weapons["m"] as int) + (weapons["l"] as int)
	_check("%s: armed, not heavily" % called, guns >= 1 and guns <= 6, str(guns))
	_check("%s: cockpit, thrusters and a cargo bay" % called, g.count_of(Blocks.GLASS) > 0 and (sheet["thruster_units"] as int) > 0
			and Modules.units(g, Blocks.CARGO) > 0)
	var free := GameState.new_game(1)
	var locked: Array[String] = []
	for cell in g.cells:
		if cell != 0 and free.block_lock(cell) != "" and not locked.has(Blocks.NAME[cell]):
			locked.append(Blocks.NAME[cell])
	_check("%s: no block needs a faction" % called, locked.is_empty(), str(locked))

	# Built in his yard from the storage, at the level of the design.
	_station.shipyard_level = lv
	var why := _yard.problem(g, clip.voxel_size)
	_check("%s: the yard takes it" % called, why == "", why)
	var bill := YardJobs.bill(_with_core(g))
	for item: String in Economy.ITEMS:
		_station.storage[item] = bill.get(item, 0.0) as float
	_m.state.hangar.clear()
	why = _yard.start(e["path"] as String, 0, called)
	_check("%s: on the list" % called, why == "", why)
	_yard.work(1.0e9)
	_check("%s: built from its bill" % called, _m.state.hangar.size() == 1, "%d in the list, %d jobs" % [_m.state.hangar.size(), _yard.view().size()])
	if _m.state.hangar.is_empty():
		_m.state.yard.clear()
		return
	await _test_flight(called, _m.state.hangar[0]["id"] as int)


func _with_core(g: VoxelGrid) -> VoxelGrid:
	var out := g.copy()
	Spawner._add_core(out)
	return out


func _test_flight(called: String, id: int) -> void:
	var home := _m.station.com_world() + Vector3(0, 0, Tuning.g().dock_range * 0.4)
	_m.player.global_position = home
	_m.player.linear_velocity = Vector3.ZERO
	_m.docked_at = "home"
	var why := Hangar.board(_m, id)
	_check("%s: boarded" % called, why == "", why)
	if why != "":
		return
	var s := _m.player
	_m.ctrl.process_mode = Node.PROCESS_MODE_DISABLED
	s.global_position += Vector3(0, 3000, 0)
	s.linear_velocity = Vector3.ZERO
	s.angular_velocity = Vector3.ZERO
	s.cmd_has_target = false
	await _frames(2)
	var slow: Array[String] = []
	for dir: Vector3 in [Vector3.RIGHT, Vector3.LEFT, Vector3.UP, Vector3.DOWN, Vector3.BACK, Vector3.FORWARD]:
		s.linear_velocity = Vector3.ZERO
		s.cmd_thrust = dir
		await _frames(30)
		if s.linear_velocity.length() < 0.05:
			slow.append("%s %s" % [dir, s.linear_velocity])
	_check("%s: it flies every way" % called, slow.is_empty(), str(slow))
	s.cmd_thrust = Vector3.ZERO
	s.linear_velocity = Vector3.ZERO
	var was := s.global_basis
	s.cmd_target = was.rotated(Vector3.UP, 1.0).orthonormalized()
	s.cmd_has_target = true
	await _frames(60)
	print("MEASURE %s turns in 1 s: %.3f rad" % [called, was.z.angle_to(s.global_basis.z)])
	_check("%s: it turns" % called, was.z.angle_to(s.global_basis.z) > 0.01, "%.3f rad" % was.z.angle_to(s.global_basis.z))
	s.cmd_has_target = false
	s.angular_velocity = Vector3.ZERO
	s.global_position = home
	s.linear_velocity = Vector3.ZERO
	_m.ctrl.process_mode = Node.PROCESS_MODE_INHERIT
