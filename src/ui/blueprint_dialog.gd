class_name BlueprintDialog
extends Control
## Blueprint library (L in build mode): saved and example blueprints with size, cells and cost, Load
## (puts the clip on the paste clipboard), Delete (user files, confirmed here), and saving the clipboard
## or the whole station/ship under a name. Build input is locked while it is open; Esc closes it.
## The logic (open, select_path, load_selected, save_*, request_delete/confirm_delete) works without
## input so tests drive it directly.

signal closed

const COL_GOOD := Color(0.5, 1.0, 0.6)
const COL_BAD := Color(1.0, 0.45, 0.35)
const COL_DIM := Color(0.85, 0.93, 1.0, 0.65)
## Clips with more cells in their bounding box than this are costed lazily (measured: 60 ms at 90x30x90).
const LAZY_VOLUME := 200000

var build: BuildMode
var selected_path := ""
var delete_pending := false
## "path|what" of an existing file a save would overwrite; only the same save (same file, same content kind)
## repeated confirms it.
var replace_pending := ""
var name_edit: LineEdit

var _tree: Tree
var _cost_label: Label
var _status: Label
var _btn_load: Button
var _btn_delete: Button
var _confirm_row: HBoxContainer
var _confirm_label: Label
var _btn_save_clip: Button
var _btn_save_all: Button
var _entries: Array[Dictionary] = []
var _keys_hint: Label
var _muted: Dictionary = {}  # action -> key events taken out of the InputMap while open
var _cost_cache: Dictionary = {}  # path + "|" + saved -> cost text
var _sheet_label: Label
var _sheet_cache: Dictionary = {}  # path|saved|cells -> design sheet text (DesignSheet.lines joined by newline)


func _ready() -> void:
	visible = false
	mouse_filter = Control.MOUSE_FILTER_STOP
	process_mode = Node.PROCESS_MODE_ALWAYS
	_build_ui()
	_fit()
	get_viewport().size_changed.connect(_fit)


func _fit() -> void:
	position = Vector2.ZERO
	size = get_viewport_rect().size
	var k := clampf(size.y / 1080.0, 1.0, 2.0)
	var th := Theme.new()
	th.default_font_size = roundi(18.0 * k)
	theme = th
	var panel := get_node_or_null("Panel") as Control
	if panel != null:
		panel.custom_minimum_size = Vector2(minf(1060.0 * k, size.x - 40.0), minf(940.0 * k, size.y - 40.0))
		panel.size = panel.custom_minimum_size
		panel.position = (size - panel.size) * 0.5


func _build_ui() -> void:
	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.55)
	dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(dim)
	var panel := PanelContainer.new()
	panel.name = "Panel"
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.04, 0.06, 0.09, 0.97)
	sb.border_color = Color(0.35, 0.9, 1.0, 0.45)
	sb.set_border_width_all(1)
	sb.set_content_margin_all(16)
	panel.add_theme_stylebox_override("panel", sb)
	add_child(panel)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 8)
	panel.add_child(box)
	var title := Label.new()
	title.text = "Blueprint library"
	title.add_theme_color_override("font_color", Color(0.35, 0.9, 1.0))
	box.add_child(title)
	_tree = Tree.new()
	_tree.columns = 5
	_tree.column_titles_visible = true
	_tree.hide_root = true
	_tree.select_mode = Tree.SELECT_ROW
	_tree.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var heads: Array[String] = ["Name", "Size", "Cells", "Cost", "Saved"]
	for i in heads.size():
		_tree.set_column_title(i, heads[i])
	_tree.set_column_expand(0, true)
	_tree.set_column_expand_ratio(0, 6)
	_tree.set_column_custom_minimum_width(0, 300)
	_tree.set_column_title_alignment(1, HORIZONTAL_ALIGNMENT_CENTER)
	_tree.set_column_title_alignment(2, HORIZONTAL_ALIGNMENT_CENTER)
	_tree.set_column_expand(3, true)
	_tree.set_column_expand_ratio(3, 4)
	_tree.set_column_custom_minimum_width(3, 320)
	for i: int in [1, 2, 4]:
		_tree.set_column_expand(i, true)
		_tree.set_column_expand_ratio(i, 1 if i != 4 else 2)
	_tree.set_column_custom_minimum_width(1, 90)
	_tree.set_column_custom_minimum_width(2, 65)
	_tree.set_column_custom_minimum_width(4, 165)
	_tree.item_selected.connect(_on_item_selected)
	_tree.item_activated.connect(func() -> void: load_selected())
	box.add_child(_tree)
	_cost_label = Label.new()
	_cost_label.add_theme_color_override("font_color", COL_DIM)
	box.add_child(_cost_label)
	_sheet_label = Label.new()
	_sheet_label.add_theme_color_override("font_color", COL_DIM)
	_sheet_label.add_theme_font_size_override("font_size", 15)
	box.add_child(_sheet_label)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	box.add_child(row)
	_btn_load = Button.new()
	_btn_load.text = "Load (to paste)"
	_btn_load.pressed.connect(func() -> void: load_selected())
	row.add_child(_btn_load)
	_btn_delete = Button.new()
	_btn_delete.text = "Delete"
	_btn_delete.pressed.connect(request_delete)
	row.add_child(_btn_delete)
	_confirm_row = HBoxContainer.new()
	_confirm_row.add_theme_constant_override("separation", 8)
	_confirm_row.visible = false
	row.add_child(_confirm_row)
	_confirm_label = Label.new()
	_confirm_label.add_theme_color_override("font_color", COL_BAD)
	_confirm_row.add_child(_confirm_label)
	var yes := Button.new()
	yes.text = "Yes, delete"
	yes.pressed.connect(func() -> void: confirm_delete())
	_confirm_row.add_child(yes)
	var no := Button.new()
	no.text = "Cancel"
	no.pressed.connect(cancel_delete)
	_confirm_row.add_child(no)
	box.add_child(HSeparator.new())
	var save_row := HBoxContainer.new()
	save_row.add_theme_constant_override("separation", 8)
	box.add_child(save_row)
	name_edit = LineEdit.new()
	name_edit.placeholder_text = "My blueprint"
	name_edit.max_length = 60
	name_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_edit.text_submitted.connect(_on_name_submitted)
	name_edit.text_changed.connect(func(_t: String) -> void: replace_pending = "")
	save_row.add_child(name_edit)
	_btn_save_clip = Button.new()
	_btn_save_clip.text = "Save clipboard"
	_btn_save_clip.pressed.connect(func() -> void: save_clipboard(name_edit.text))
	save_row.add_child(_btn_save_clip)
	_btn_save_all = Button.new()
	_btn_save_all.pressed.connect(func() -> void: save_all(name_edit.text))
	save_row.add_child(_btn_save_all)
	_status = Label.new()
	box.add_child(_status)
	_keys_hint = Label.new()
	_keys_hint.add_theme_color_override("font_color", COL_DIM)
	box.add_child(_keys_hint)


# --- state -------------------------------------------------------------------------------------

func open() -> void:
	if not is_inside_tree():
		return
	_fit()
	visible = true
	delete_pending = false
	replace_pending = ""
	_keys_hint.text = InputSetup.expand("{pause}: close.  Loaded blueprints are pasted with {build_tool_paste} ({build_rotate_left}/{build_rotate_right} turn, left click places).")
	_mute_keys()
	if is_instance_valid(build):
		build.input_locked = true
	_btn_save_all.text = "Save whole " + ("ship" if is_instance_valid(build) and build.target_is_ship() else "station")
	# The field opens empty, so typed text is the whole name. The offered one (the clipboard's, else the last typed) is a
	# hint and is what an empty field saves under.
	var offered := build.clipboard.name if is_instance_valid(build) and build.clipboard != null else ""
	if offered == "":
		offered = name_edit.text.strip_edges()
	if offered != "":
		name_edit.placeholder_text = offered
	name_edit.text = ""
	_set_status("", true)
	refresh()
	_focus_name()
	_focus_name.call_deferred()   # again after the layout pass: the first grab can lose against the button that opened the dialog


## The name field gets the keyboard.
func _focus_name() -> void:
	if not visible or not is_inside_tree() or name_edit.has_focus():
		return
	name_edit.grab_focus()


func close() -> void:
	if not visible:
		return
	visible = false
	delete_pending = false
	_restore_keys()
	if is_instance_valid(build):
		build.input_locked = false
	var f := get_viewport().gui_get_focus_owner() if is_inside_tree() else null
	if f != null:
		f.release_focus()
	closed.emit()


func _exit_tree() -> void:
	_restore_keys()
	if visible and is_instance_valid(build):
		build.input_locked = false


func _process(_delta: float) -> void:
	# A pause screen over the library (focus loss) gets the real keys: the options screen reads and rebinds them.
	if visible:
		if get_tree().paused:
			_restore_keys()
		else:
			_mute_keys()   # nothing to do while they are muted
	if visible and is_instance_valid(build) and not build.active and not build.input_locked:
		visible = false  # build mode ended without us (the lock is already gone)
		_restore_keys()
	elif visible and is_instance_valid(build) and not build.active:
		close()


func entry_count() -> int:
	return _entries.size()


func refresh() -> void:
	_entries = BlueprintStore.list()
	if _tree == null:
		return
	_tree.clear()
	var root := _tree.create_item()
	var keep: TreeItem = null
	var heading := ""
	for e in _entries:
		var under := BlueprintStore.heading_of(e)
		if under != "" and under != heading:
			heading = under
			_add_heading(root, under)
		var it := _tree.create_item(root)
		var path := e["path"] as String
		var nm := e["name"] as String
		var fac := str(e.get("faction", ""))
		var tag := "  (%s)" % fac if fac != "" else ("  (example)" if (e["example"] as bool) else "")
		it.set_text(0, nm + tag)
		it.set_tooltip_text(0, nm + tag)
		var sz := e["size"] as Vector3i
		it.set_text(1, "%dx%dx%d" % [sz.x, sz.y, sz.z])
		it.set_text(2, str(e["cells"]))
		# Starting designs are costed when picked only: twelve of them would slow the first opening.
		var picked := path == selected_path
		var starting := e.has("class")
		it.set_text(3, "(select to see)" if starting and not picked else _cost_text_of(e, picked))
		it.set_text_alignment(1, HORIZONTAL_ALIGNMENT_CENTER)
		it.set_text_alignment(2, HORIZONTAL_ALIGNMENT_CENTER)
		var saved := e["saved"] as int
		it.set_text(4, _local_time(saved) if saved > 0 else "")
		if starting:
			it.set_text(4, "%d m, yard level %d" % [roundi(e["length_m"] as float), e["level"] as int])
		it.set_metadata(0, path)
		if path == selected_path:
			keep = it
	if keep != null:
		keep.select(0)
	else:
		selected_path = ""
	_update_buttons()


## A line over a group of starting designs; it cannot be picked.
func _add_heading(root: TreeItem, text: String) -> void:
	var it := _tree.create_item(root)
	it.set_text(0, text)
	it.set_metadata(0, "")
	it.set_custom_color(0, COL_DIM)
	for column in _tree.columns:
		it.set_selectable(column, false)


## "YYYY-MM-DD HH:MM" in the player's time zone.
static func _local_time(unix: int) -> String:
	var bias: int = (Time.get_time_zone_from_system() as Dictionary).get("bias", 0)
	unix = clampi(unix, 0, BlueprintStore.MAX_SAVED)
	return Time.get_datetime_string_from_unix_time(unix + bias * 60, true).substr(0, 16)


## Cost text of an entry. `clip.cost()` walks every cell, so big blueprints are costed only when selected
## (`force`), the list shows "select to see" for them.
func _cost_text_of(e: Dictionary, force := true) -> String:
	var key := "%s|%d|%d" % [e["path"], e["saved"], e["cells"]]
	if not _cost_cache.has(key):
		var sz := e["size"] as Vector3i
		if not force and sz.x * sz.y * sz.z > LAZY_VOLUME:
			return "(select to see)"
		var clip := BlueprintStore.load_clip(e["path"] as String)
		_cost_cache[key] = Economy.cost_text(clip.cost()) if clip != null else "?"
	return _cost_cache[key] as String


## Design sheet text of the selected entry (DesignSheet.lines, one per line), "" when nothing is selected or the file
## cannot be read. Measured once per file version, only for the selected row.
func selected_sheet_text() -> String:
	var e := _entry_of(selected_path)
	if e.is_empty():
		return ""
	var key := "%s|%d|%d" % [e["path"], e["saved"], e["cells"]]
	if not _sheet_cache.has(key):
		var clip := BlueprintStore.load_clip(e["path"] as String)
		var flown := is_instance_valid(build) and DesignSheet.flies(build.state, clip)
		_sheet_cache[key] = "\n".join(DesignSheet.lines(DesignSheet.measure(clip, flown))) if clip != null else ""
	return _sheet_cache[key] as String


func _entry_of(path: String) -> Dictionary:
	for e in _entries:
		if e["path"] == path:
			return e
	return {}


func select_path(path: String) -> void:
	selected_path = path if not _entry_of(path).is_empty() else ""
	delete_pending = false
	if _tree != null:
		var root := _tree.get_root()
		if root != null:
			for it in root.get_children():
				if it.get_metadata(0) == selected_path and selected_path != "":
					it.select(0)
					_fill_cost_cell(it)
	_update_buttons()


func selected_cost_text() -> String:
	var e := _entry_of(selected_path)
	return "" if e.is_empty() else _cost_text_of(e)


func _on_item_selected() -> void:
	var it := _tree.get_selected()
	selected_path = it.get_metadata(0) as String if it != null else ""
	delete_pending = false
	_update_buttons()
	_fill_cost_cell(it)


## The selected row shows its real cost even when the list left it out as too big to compute.
func _fill_cost_cell(it: TreeItem) -> void:
	var e := _entry_of(selected_path)
	if it != null and not e.is_empty():
		it.set_text(3, _cost_text_of(e))


func _update_buttons() -> void:
	var e := _entry_of(selected_path)
	var has := not e.is_empty()
	_btn_load.disabled = not has
	_btn_delete.disabled = not has or (e["example"] as bool)
	_btn_delete.visible = not delete_pending
	_confirm_row.visible = delete_pending
	if delete_pending and has:
		_confirm_label.text = "Delete \"%s\"?" % e["name"]
	var can_clip := is_instance_valid(build) and build.clipboard != null
	_btn_save_clip.disabled = not can_clip
	_cost_label.text = "" if not has else "Cost to place: %s" % (selected_cost_text() if selected_cost_text() != "" else "free")
	_sheet_label.text = selected_sheet_text() if has else ""


func _set_status(text: String, good: bool) -> void:
	if _status == null:
		return
	_status.text = text
	_status.add_theme_color_override("font_color", COL_GOOD if good else COL_BAD)


# --- actions -----------------------------------------------------------------------------------

## Reads the selected file and makes it the paste clipboard (switches to PASTE), then closes.
func load_selected() -> bool:
	if selected_path == "" or not is_instance_valid(build):
		return false
	var clip := BlueprintStore.load_clip(selected_path)
	if clip == null:
		_set_status("Could not read this blueprint.", false)
		return false
	close()
	build.set_clipboard(clip)
	return true


func request_delete() -> void:
	var e := _entry_of(selected_path)
	if e.is_empty():
		return
	if e["example"] as bool:
		_set_status("Examples cannot be deleted.", false)
		return
	delete_pending = true
	_update_buttons()


func cancel_delete() -> void:
	delete_pending = false
	_update_buttons()


func confirm_delete() -> bool:
	if not delete_pending or selected_path == "":
		return false
	var nm := str(_entry_of(selected_path).get("name", ""))
	var err := BlueprintStore.remove(selected_path)
	delete_pending = false
	if err != OK:
		_set_status("Delete failed (%s)." % error_string(err), false)
		_update_buttons()
		return false
	selected_path = ""
	refresh()
	_set_status("Deleted \"%s\"." % nm, true)
	return true


func save_clipboard(name_text: String) -> Error:
	if not is_instance_valid(build) or build.clipboard == null:
		_set_status(InputSetup.expand("Clipboard is empty. Copy a box with {build_tool_copy} first."), false)
		return ERR_UNAVAILABLE
	return _save(build.clipboard, name_text, "", "clipboard")


## The whole station or ship, cropped to its occupied cells. A ship is saved as built: its design, so blocks shot away
## are in it (the status says how many). Without a design (station): what stands, whole modules only, damaged ones reported.
func save_all(name_text: String) -> Error:
	if not is_instance_valid(build):
		return ERR_UNAVAILABLE
	var b := build.target_bounds()
	if b.size() != 2:
		_set_status("Nothing to save.", false)
		return ERR_UNAVAILABLE
	var g := build.target.grid
	var shot := 0
	var design: VoxelGrid = build.player.design if build.target_is_ship() else null
	if design != null and design.cells.size() == g.cells.size():
		for i in design.cells.size():
			if design.cells[i] != 0 and g.cells[i] == 0:
				shot += 1
		g = design
	var mn := b[1]
	var mx := b[0]
	var eligible := 0
	for z in range(b[0].z, b[1].z + 1):
		for y in range(b[0].y, b[1].y + 1):
			for x in range(b[0].x, b[1].x + 1):
				var id := g.get_at(x, y, z)
				if id == 0 or id == Blocks.CORE or id == Blocks.ROCK or id == Blocks.IRON or id == Blocks.CRYSTAL:
					continue
				eligible += 1
				mn = Vector3i(mini(mn.x, x), mini(mn.y, y), mini(mn.z, z))
				mx = Vector3i(maxi(mx.x, x), maxi(mx.y, y), maxi(mx.z, z))
	if eligible == 0:
		_set_status("Nothing to save.", false)
		return ERR_UNAVAILABLE
	var clip := VoxelClip.from_region(g, mn, mx)
	if clip == null:
		_set_status("Too large: a blueprint is at most %d cells per side. Copy a part with %s instead." % [VoxelClip.MAX_DIM, InputSetup.label("build_tool_copy")], false)
		return ERR_INVALID_PARAMETER
	clip.voxel_size = build.target.voxel_size
	clip.kind = "ship" if build.target_is_ship() else "station"
	var left_out := eligible - clip.count()
	var note := "" if left_out <= 0 else " %d cells of damaged modules left out." % left_out
	if shot > 0:
		note += " Saved as built, %d shot-away block%s included." % [shot, "" if shot == 1 else "s"]
	return _save(clip, name_text, note, "all")


## Saves under `name_text`, an empty one under the offered name. An existing file is only replaced when the same save is repeated (the name field
## keeps its text, so a second Enter or click would otherwise overwrite silently; names such as "Wing A" and
## "Wing (A)" share one file).
func _save(clip: VoxelClip, name_text: String, note := "", what := "") -> Error:
	var nm := name_text.strip_edges()
	if nm == "":
		nm = name_edit.placeholder_text
	var path := BlueprintStore.user_dir() + BlueprintStore.slug(nm) + BlueprintStore.EXT
	var existed := FileAccess.file_exists(path)
	var token := path + "|" + what
	if existed and replace_pending != token:
		replace_pending = token
		var old_name := str(_entry_of(path).get("name", path.get_file().get_basename()))
		_set_status("\"%s\" already exists. Save again to replace it." % old_name, false)
		return ERR_ALREADY_EXISTS
	replace_pending = ""
	var err := BlueprintStore.save(clip, nm)
	if err != OK:
		_set_status("Save failed (%s)." % error_string(err), false)
		return err
	for k: String in _cost_cache.keys():  # same name within one second keeps the key, so drop the old cost
		if k.begins_with(path + "|"):
			_cost_cache.erase(k)
	for k: String in _sheet_cache.keys():
		if k.begins_with(path + "|"):
			_sheet_cache.erase(k)
	selected_path = path
	refresh()
	_set_status("%s \"%s\" (%d cells).%s" % ["Replaced" if existed else "Saved", nm, clip.count(), note], true)
	return OK


func _on_name_submitted(text: String) -> void:
	if is_instance_valid(build) and build.clipboard != null:
		save_clipboard(text)
	else:
		save_all(text)


func _input(event: InputEvent) -> void:
	if not visible:
		return
	if event.is_action_pressed("pause"):
		close()
		get_viewport().set_input_as_handled()
	elif event is InputEventKey and _is_text_key(event as InputEventKey) and _keyboard_is_lost():
		# A letter typed while no field has the keyboard (a click on empty space dropped the focus): it goes into the name field
		# (this runs before the GUI routes the event, so the grab catches this very key) and never reaches the game.
		name_edit.grab_focus()


## True for a key press that writes a character (no Ctrl, Alt or Meta).
static func _is_text_key(ke: InputEventKey) -> bool:
	return ke.pressed and ke.unicode >= 32 and not ke.ctrl_pressed and not ke.alt_pressed and not ke.meta_pressed


## No field, button or list has the keyboard, or only the list (which does not type).
func _keyboard_is_lost() -> bool:
	var f := get_viewport().gui_get_focus_owner() if is_inside_tree() else null
	return f == null or f is Tree


## While the dialog is open no keyboard action may fire: other scripts poll actions (R restart, H hints,
## WASD pan, ...) and `set_input_as_handled` does not stop polling, so typing "r" into the name field would
## reload the scene. The keys are taken out of the InputMap (Esc and the ui_* editing keys stay) and put back on close.
func _mute_keys() -> void:
	if not _muted.is_empty():
		return
	for a in InputMap.get_actions():
		if a == &"pause" or a.begins_with("ui_"):  # ui_* drive the LineEdit and the Tree
			continue
		var keys: Array[InputEvent] = []
		for ev in InputMap.action_get_events(a):
			if ev is InputEventKey:
				keys.append(ev)
		if keys.is_empty():
			continue
		_muted[a] = keys
		for ev in keys:
			InputMap.action_erase_event(a, ev)
		Input.action_release(a)  # a key held while opening must not stay pressed


func _restore_keys() -> void:
	for a: StringName in _muted:
		for ev: InputEvent in _muted[a]:
			if InputMap.has_action(a) and not InputMap.action_has_event(a, ev):
				InputMap.action_add_event(a, ev)
	_muted.clear()
