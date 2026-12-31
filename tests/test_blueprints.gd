extends SceneTree
## Blueprint store and library dialog (docs/plan-build-2.md, P4, acceptance A5).
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_blueprints.gd

var _failed := 0
var _dir := ""


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	await process_frame
	_dir = ProjectSettings.globalize_path("user://") + "test_blueprints_%d/" % Time.get_ticks_usec()
	BlueprintStore.dir_override = _dir
	_run()


func _sample_clip() -> VoxelClip:
	var g := VoxelGrid.new(14, 8, 14)
	for x in range(1, 9):
		for z in range(1, 9):
			g.set_at(x, 1, z, Blocks.S_HULL, 128, 0, 3 if x == 2 else 0)
	Modules.stamp(g, Vector3i(4, 2, 4), Blocks.TURRET, Modules.from_face(Vector3i.UP, 1), 0)
	g.set_at(7, 2, 7, Blocks.PIPE, 128, 5, 9)
	return VoxelClip.from_region(g, Vector3i(1, 1, 1), Vector3i(9, 4, 9))


func _write(name: String, text: String) -> String:
	DirAccess.make_dir_recursive_absolute(_dir)
	var path := _dir + name
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(text)
	f.close()
	return path


func _run() -> void:
	VoxelBody.async_meshing = false
	_test_slug()
	_test_round_trip()
	_test_rejects()
	_test_examples_and_remove()
	await _test_dialog()
	await _test_damaged_ship()
	# clean up
	for f in DirAccess.get_files_at(_dir):
		DirAccess.remove_absolute(_dir + f)
	for f in DirAccess.get_files_at(_dir + "examples/"):
		DirAccess.remove_absolute(_dir + "examples/" + f)
	DirAccess.remove_absolute(_dir + "examples")
	DirAccess.remove_absolute(_dir)
	BlueprintStore.dir_override = ""
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _test_slug() -> void:
	_check("slug lowercases and maps spaces", BlueprintStore.slug("My Station 2") == "my_station_2", BlueprintStore.slug("My Station 2"))
	_check("slug keeps - and _", BlueprintStore.slug("a-b_c") == "a-b_c")
	_check("slug strips path tricks", BlueprintStore.slug("../../etc/passwd") == "etc_passwd", BlueprintStore.slug("../../etc/passwd"))
	_check("slug never empty", BlueprintStore.slug("") == "blueprint" and BlueprintStore.slug("???") == "blueprint")
	_check("slug umlauts become _", BlueprintStore.slug("Büro") == "b_ro", BlueprintStore.slug("Büro"))
	var long := BlueprintStore.slug("x".repeat(100))
	_check("slug max 40", long.length() == 40, str(long.length()))


func _test_round_trip() -> void:
	var clip := _sample_clip()
	_check("sample clip has cells", clip != null and clip.count() > 70, str(clip.count() if clip else -1))
	_check("save returns OK", BlueprintStore.save(clip, "Test Wing") == OK)
	var l := BlueprintStore.list()
	_check("list has the file", l.size() == 1 and (l[0]["name"] as String) == "Test Wing" and not (l[0]["example"] as bool), str(l))
	_check("list cells and size", (l[0]["cells"] as int) == clip.count() and (l[0]["size"] as Vector3i) == clip.size, str(l[0]))
	_check("list path in dir", (l[0]["path"] as String) == _dir + "test_wing" + BlueprintStore.EXT, str(l[0]["path"]))
	var back := BlueprintStore.load_clip(l[0]["path"] as String)
	_check("load returns a clip", back != null)
	if back != null:
		_check("round trip ids rots paints name", back.ids == clip.ids and back.rots == clip.rots and back.paints == clip.paints
			and back.size == clip.size and back.name == "Test Wing", back.name)
	_check("save does not rename the source clip", clip.name == "")
	# overwrite and ordering newest first
	BlueprintStore.save(clip, "Test Wing")
	_check("same name overwrites", BlueprintStore.list().size() == 1)
	var older := _write("older.vxbp", JSON.stringify(_with_saved(clip, "Older", 100)))
	var newer := _write("newer.vxbp", JSON.stringify(_with_saved(clip, "Newer", 4000000000)))
	var names: Array[String] = []
	for e in BlueprintStore.list():
		names.append(e["name"] as String)
	_check("user files newest first", names == ["Newer", "Test Wing", "Older"], str(names))
	DirAccess.remove_absolute(older)
	DirAccess.remove_absolute(newer)
	_check("empty clip is not saved", BlueprintStore.save(VoxelClip.new(), "nothing") == ERR_INVALID_DATA)


func _with_saved(clip: VoxelClip, nm: String, saved: int) -> Dictionary:
	var d := clip.to_dict()
	d["name"] = nm
	d["saved"] = saved
	return d


func _test_rejects() -> void:
	var clip := _sample_clip()
	# hostile "saved": clamped to 0 (sorts last, no garbage date); bad base64 is skipped without an engine error
	var hs := _write("hostile_saved.vxbp", JSON.stringify(_with_saved(clip, "Hostile", 9000000000000000000)))
	var found := BlueprintStore.list().filter(func(e: Dictionary) -> bool: return e["name"] == "Hostile")
	_check("huge saved is clamped to 0", found.size() == 1 and (found[0]["saved"] as int) == 0, str(found))
	_check("clamped time still formats", BlueprintDialog._local_time(9000000000000000000).length() == 16)
	DirAccess.remove_absolute(hs)
	var bd := clip.to_dict()
	bd["data"] = "not*base64!!"
	var pb := _write("bad_b64.vxbp", JSON.stringify(bd))
	_check("bad base64 -> null", BlueprintStore.load_clip(pb) == null)
	_check("bad base64 is not listed", BlueprintStore.list().filter(func(e: Dictionary) -> bool: return e["path"] == pb).is_empty())
	DirAccess.remove_absolute(pb)
	var before := BlueprintStore.list().size()
	var p1 := _write("bad_json.vxbp", "{ this is not json")
	_check("corrupt JSON -> null", BlueprintStore.load_clip(p1) == null)
	var p2 := _write("bad_array.vxbp", "[1, 2, 3]")
	_check("non-object JSON -> null", BlueprintStore.load_clip(p2) == null)
	var d := clip.to_dict()
	d["version"] = VoxelClip.VERSION + 1
	var p3 := _write("bad_version.vxbp", JSON.stringify(d))
	_check("wrong version -> null", BlueprintStore.load_clip(p3) == null)
	var u := clip.rotated_y(0)
	u.ids[u.ids.find(Blocks.S_HULL)] = Blocks.COUNT
	var p4 := _write("bad_id.vxbp", JSON.stringify(u.to_dict()))
	_check("unknown block id -> null", BlueprintStore.load_clip(p4) == null)
	var o := clip.to_dict()
	o["size"] = [VoxelClip.MAX_DIM + 1, 2, 2]
	var p5 := _write("oversize.vxbp", JSON.stringify(o))
	_check("oversize -> null", BlueprintStore.load_clip(p5) == null)
	var t := clip.to_dict()
	t["data"] = (t["data"] as String).substr(0, 20)
	var p6 := _write("truncated.vxbp", JSON.stringify(t))
	_check("truncated data -> null", BlueprintStore.load_clip(p6) == null)
	_check("missing file -> null", BlueprintStore.load_clip(_dir + "nope.vxbp") == null)
	_check("list skips the broken files", BlueprintStore.list().size() == before, str(BlueprintStore.list().size()))
	for p: String in [p1, p2, p3, p4, p5, p6]:
		DirAccess.remove_absolute(p)


func _test_examples_and_remove() -> void:
	var clip := _sample_clip()
	DirAccess.make_dir_recursive_absolute(_dir + "examples/")
	var ex_path := _dir + "examples/demo.vxbp"
	var d := clip.to_dict()
	d["name"] = "Demo"
	var f := FileAccess.open(ex_path, FileAccess.WRITE)
	f.store_string(JSON.stringify(d))
	f.close()
	var l := BlueprintStore.list()
	var last: Dictionary = l[l.size() - 1]
	_check("examples come after user files and are flagged", (last["example"] as bool) and (last["name"] as String) == "Demo", str(last))
	_check("example loads", BlueprintStore.load_clip(ex_path) != null)
	_check("remove refuses an example", BlueprintStore.remove(ex_path) == ERR_UNAUTHORIZED and FileAccess.file_exists(ex_path))
	_check("remove refuses a path outside", BlueprintStore.remove("res://project.godot") == ERR_UNAUTHORIZED)
	_check("remove refuses traversal", BlueprintStore.remove(_dir + "../x.vxbp") == ERR_UNAUTHORIZED)
	var user_path := _dir + "test_wing" + BlueprintStore.EXT
	DirAccess.remove_absolute(ex_path)
	_check("remove deletes a user file", BlueprintStore.remove(user_path) == OK and not FileAccess.file_exists(user_path))
	_check("remove of a missing file reports it", BlueprintStore.remove(user_path) == ERR_FILE_NOT_FOUND)


## "Save whole ship" on a shot-up ship saves the ship as built and says so: a blueprint does not keep shot holes.
func _test_damaged_ship() -> void:
	var holder := Node3D.new()
	root.add_child(holder)
	VoxelBody.debris_parent = holder
	var ship := Ship.new()
	holder.add_child(ship)
	ship.setup_ship(Blueprints.player(), 0)
	var build := BuildMode.new()
	holder.add_child(build)
	build.player = ship
	build.target = ship
	var dlg := BlueprintDialog.new()
	dlg.build = build
	holder.add_child(dlg)
	await process_frame
	dlg.open()
	_check("damaged ship: whole save before the hit", dlg.save_all("Probe whole") == OK)
	var whole := _cells_of("Probe whole")
	_check("damaged ship: an intact ship says nothing about damage", not dlg._status.text.contains("shot away"), dlg._status.text)
	# Shoot blocks off the far end.
	var g := ship.grid
	var last := Vector3i(-1, -1, -1)
	for z in g.sz:
		for y in g.sy:
			for x in g.sx:
				if g.get_at(x, y, z) != 0:
					last = Vector3i(x, y, z)
	ship.damage_sphere(ship.cell_center_world(last), 1.5, 1.0e6, 1.0, 1.0)
	var lost := ship.design.count - ship.grid.count
	_check("damaged ship: the hit removed blocks", lost > 0, str(lost))
	_check("damaged ship: whole save after the hit", dlg.save_all("Probe shot") == OK)
	_check("damaged ship: the blueprint holds the ship as built", _cells_of("Probe shot") == whole, "%d, built %d" % [_cells_of("Probe shot"), whole])
	_check("damaged ship: the status names the shot-away blocks", dlg._status.text.contains("%d shot-away" % lost), dlg._status.text)
	for nm: String in ["probe_whole", "probe_shot"]:
		DirAccess.remove_absolute(_dir + nm + BlueprintStore.EXT)
	holder.queue_free()
	await process_frame


func _cells_of(nm: String) -> int:
	for e: Dictionary in BlueprintStore.list():
		if (e["name"] as String) == nm:
			return e["cells"] as int
	return -1


func _test_dialog() -> void:
	InputSetup.install()
	var holder := Node.new()
	root.add_child(holder)
	var build := BuildMode.new()
	holder.add_child(build)
	var body := VoxelBody.new()
	holder.add_child(body)
	var g := VoxelGrid.new(12, 6, 12)
	for x in range(1, 7):
		for z in range(1, 7):
			g.set_at(x, 1, z, Blocks.S_HULL)
	g.set_at(2, 2, 2, Blocks.ARMOR, 128, 0, 4)
	body.setup(g, 1.0, false)
	build.target = body
	var dlg := BlueprintDialog.new()
	dlg.build = build
	holder.add_child(dlg)
	await process_frame
	_check("dialog starts closed", not dlg.visible and not build.input_locked)
	dlg.open()
	_check("open locks build input", dlg.visible and build.input_locked)
	_check("save clipboard without clipboard is refused", dlg.save_clipboard("x") != OK)
	_check("save whole body works", dlg.save_all("Whole Thing") == OK)
	var l := BlueprintStore.list()
	_check("whole body listed", l.size() == 1 and (l[0]["name"] as String) == "Whole Thing" and (l[0]["cells"] as int) == 37, str(l))
	var saved_clip := BlueprintStore.load_clip(l[0]["path"] as String)
	_check("save_all records the body's voxel size", saved_clip != null and is_equal_approx(saved_clip.voxel_size, body.voxel_size) and body.voxel_size > 0.0, str(saved_clip.voxel_size if saved_clip else -1.0))
	_check("whole body is cropped to its cells", (l[0]["size"] as Vector3i) == Vector3i(6, 2, 6), str(l[0]["size"]))
	_check("second save under the same file asks first", dlg.save_all("Whole  Thing!") == ERR_ALREADY_EXISTS and dlg.replace_pending != "")
	_check("repeating it replaces", dlg.save_all("Whole  Thing!") == OK and dlg.replace_pending == "" and BlueprintStore.list().size() == 1)
	var other := dlg.save_all("Whole Thing")
	_check("replace confirmation is per file, a fresh save asks again", other == ERR_ALREADY_EXISTS)
	dlg.replace_pending = ""
	dlg.save_all("Whole Thing")
	_check("saved time is shown in local time", BlueprintDialog._local_time(0).length() == 16)
	build.clipboard = _sample_clip()
	_check("save clipboard works", dlg.save_clipboard("Sample") == OK and BlueprintStore.list().size() == 2)
	_check("clipboard save under a new name", dlg.save_clipboard("Mix") == OK)
	_check("clipboard save again asks", dlg.save_clipboard("Mix") == ERR_ALREADY_EXISTS)
	_check("whole save under the same name asks again, it is other content", dlg.save_all("Mix") == ERR_ALREADY_EXISTS)
	_check("whole save repeated replaces", dlg.save_all("Mix") == OK and (BlueprintStore.list().filter(func(e: Dictionary) -> bool: return e["name"] == "Mix")[0]["cells"] as int) == 37)
	DirAccess.remove_absolute(_dir + "mix" + BlueprintStore.EXT)
	dlg.refresh()
	_check("dialog lists both", dlg.entry_count() == 2, str(dlg.entry_count()))
	var sample_path := _dir + "sample" + BlueprintStore.EXT
	dlg.select_path(sample_path)
	_check("select sets path", dlg.selected_path == sample_path)
	_check("cost text shown for the selection", dlg.selected_cost_text() != "", dlg.selected_cost_text())
	_check("load puts the clip on the clipboard", dlg.load_selected() and build.clipboard != null and build.clipboard.name == "Sample"
		and build.tool == BuildMode.Tool.PASTE)
	_check("load closes the dialog", not dlg.visible and not build.input_locked)
	dlg.open()
	dlg.select_path(sample_path)
	dlg.request_delete()
	_check("delete needs confirmation", dlg.delete_pending and FileAccess.file_exists(sample_path))
	dlg.cancel_delete()
	_check("cancel keeps the file", not dlg.delete_pending and FileAccess.file_exists(sample_path))
	dlg.request_delete()
	_check("confirm deletes", dlg.confirm_delete() and not FileAccess.file_exists(sample_path) and dlg.entry_count() == 1)
	var ex_dir := _dir + "examples/"
	DirAccess.make_dir_recursive_absolute(ex_dir)
	var d := _sample_clip().to_dict()
	d["name"] = "Ex"
	var f := FileAccess.open(ex_dir + "ex.vxbp", FileAccess.WRITE)
	f.store_string(JSON.stringify(d))
	f.close()
	dlg.refresh()
	dlg.select_path(ex_dir + "ex.vxbp")
	dlg.request_delete()
	_check("examples cannot be deleted from the dialog", not dlg.delete_pending and FileAccess.file_exists(ex_dir + "ex.vxbp"))
	var esc := InputEventAction.new()
	esc.action = "pause"
	esc.pressed = true
	dlg._input(esc)
	_check("Esc closes the dialog", not dlg.visible and not build.input_locked)
	await _test_typing_and_panel(holder, build, dlg)
	holder.queue_free()
	await process_frame


func _key_event(code: Key, pressed: bool) -> InputEventKey:
	var ev := InputEventKey.new()
	ev.keycode = code
	ev.physical_keycode = code
	ev.pressed = pressed
	return ev


## Typing "r" or "h" into the name field must not count as restart or hints toggle (they are polled).
func _test_typing_and_panel(holder: Node, build: BuildMode, dlg: BlueprintDialog) -> void:
	Input.use_accumulated_input = false  # events act at once, not at the next frame flush
	var had := build.clipboard
	build.clipboard = null
	dlg.name_edit.text = ""
	dlg.name_edit.placeholder_text = "My blueprint"  # as in a fresh dialog
	dlg.open()
	_check("name: the field opens empty with the default as a hint", dlg.name_edit.text == "" and dlg.name_edit.placeholder_text == "My blueprint",
			"%s | %s" % [dlg.name_edit.text, dlg.name_edit.placeholder_text])
	dlg.name_edit.deselect()  # a click into the field drops the selection
	dlg.name_edit.insert_text_at_caret("Depot")
	_check("name: typed text is the whole name", dlg.name_edit.text == "Depot", dlg.name_edit.text)
	dlg.close()
	dlg.open()
	_check("name: the next open offers it again without it being in the way", dlg.name_edit.text == "" and dlg.name_edit.placeholder_text == "Depot",
			"%s | %s" % [dlg.name_edit.text, dlg.name_edit.placeholder_text])
	dlg.save_all("")
	_check("name: saving an empty field takes the offered name", BlueprintStore.list().any(func(e: Dictionary) -> bool: return e["name"] == "Depot"),
			str(BlueprintStore.list()))
	dlg.replace_pending = ""
	build.clipboard = had
	_check("editing keys stay while open", InputMap.action_get_events("ui_text_backspace").size() >= 1 and InputMap.action_get_events("pause").size() >= 1)
	Input.parse_input_event(_key_event(KEY_R, true))
	_check("typing r does not trigger restart", not Input.is_action_just_pressed("restart") and not Input.is_action_pressed("restart"))
	Input.parse_input_event(_key_event(KEY_R, false))
	Input.parse_input_event(_key_event(KEY_H, true))
	_check("typing h does not trigger the hints toggle", not Input.is_action_just_pressed("hints_toggle"))
	Input.parse_input_event(_key_event(KEY_H, false))
	# Playtest 2026-12-13: letters typed with the name field out of focus reached the game (L toggled the library, R restarted).
	_check("open: the name field has the keyboard", dlg.name_edit.has_focus() and UiModal.typing(dlg))
	dlg.name_edit.release_focus()
	_check("no field has the keyboard now", not dlg.name_edit.has_focus() and not UiModal.typing(dlg))
	var lc := _key_event(KEY_L, true)
	lc.unicode = 108
	dlg._input(lc)
	_check("a letter with the focus lost goes back into the name field", dlg.name_edit.has_focus())
	var ctrl_a := _key_event(KEY_A, true)
	ctrl_a.unicode = 97
	ctrl_a.ctrl_pressed = true
	dlg.name_edit.release_focus()
	dlg._input(ctrl_a)
	_check("a Ctrl chord does not grab the field", not dlg.name_edit.has_focus())
	dlg.close()
	await process_frame
	# the game hotkeys do nothing while a text field has the keyboard, and act again when it has not
	var other := LineEdit.new()
	holder.add_child(other)
	await process_frame
	other.grab_focus()
	build.active = true
	build.input_locked = false
	var asked: Array[int] = [0]
	build.library_requested.connect(func() -> void: asked[0] += 1)
	var l_press := _key_event(KEY_L, true)
	build._unhandled_input(l_press)
	_check("L with a text field in focus does not open the library", asked[0] == 0 and UiModal.typing(build))
	other.release_focus()
	build._unhandled_input(l_press)
	_check("control: L without a text field opens the library", asked[0] == 1)
	build.active = false
	other.queue_free()
	_check("closing gives the keys back", InputMap.action_get_events("restart").size() >= 1)
	Input.parse_input_event(_key_event(KEY_R, true))
	_check("with the dialog closed r still counts", Input.is_action_just_pressed("restart"))
	Input.parse_input_event(_key_event(KEY_R, false))
	Input.use_accumulated_input = true
	# panel clicks
	var panel := BuildPanel.new()
	panel.build = build
	holder.add_child(panel)
	await process_frame
	build.clipboard = null
	build.tool = BuildMode.Tool.PLACE
	panel.click("tool", BuildMode.Tool.PASTE)
	_check("panel: paste without clipboard is refused", build.tool != BuildMode.Tool.PASTE and not build.message_good)
	panel.click("paint", 2)
	_check("panel: paint click sets the colour", build.paint_idx == 2)
	panel.click("paint", 999)
	_check("panel: paint index is clamped", build.paint_idx == Blocks.PAINT.size() - 1)
	panel.click("tool", BuildMode.Tool.BOX)
	_check("panel: tool click selects the tool", build.tool == BuildMode.Tool.BOX)
	_test_group_clicks(panel, build)
	panel.queue_free()
	await process_frame


## Group tabs and rows must select the block they show, on the real BuildMode (select() takes a flat index).
func _test_group_clicks(panel: BuildPanel, build: BuildMode) -> void:
	build.clipboard = null
	build.tool = BuildMode.Tool.PLACE
	var gs := build.groups()
	for g in gs.size():
		var ids := gs[g]["ids"] as Array
		panel.click("group", g)
		_check("panel: tab %d switches the group" % g, build.group_idx == g and build.selected_block() == (ids[0] as int))
		for r in ids.size():
			panel.click("row", r)
			_check("panel: group %d row %d selects its block" % [g, r], build.group_idx == g and build.selected_block() == (ids[r] as int))
