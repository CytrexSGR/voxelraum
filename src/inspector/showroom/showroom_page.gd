class_name ShowroomPage
extends InspectorPage
## The Showroom page of the inspector (docs/plan-day-inspector.md, I1): a catalog of every ship class of every faction,
## every station kind, gates, wrecks and the player's own ships; lineups side by side with a size ruler, turntable, lights,
## seed and hull-source variants and a before/after compare. Everything spawns on the stage frozen, nothing fires.

const SPAWN_TEAM := 2
const MAX_PINS := 4
## More items than this go into rows of ShowroomLayout.GRID_COLUMNS instead of one line.
const GRID_FROM := 12
const THUMB := Vector2i(112, 63)
const PRESET_KEYS: Array[String] = ["faction_classes", "class_everywhere", "faction_stations", "nests_wrecks", "every_station", "player_classes"]
const BLOCK_ROWS: Array = [
	["Turrets", [Blocks.TURRET]],
	["Lasers M", [Blocks.LASER_M, Blocks.LASER]],
	["Weapons M", [Blocks.CANNON_M, Blocks.MISSILE_M, Blocks.FLAK_M]],
	["Weapons L", [Blocks.LASER_L, Blocks.RAIL_L, Blocks.TORPEDO_L]],
	["Shield generators", [Blocks.SHIELD_M, Blocks.SHIELD_L]],
	["Thrusters", [Blocks.THRUSTER, Blocks.THRUSTER_M, Blocks.THRUSTER_L]],
	["Cargo", [Blocks.CARGO, Blocks.CARGO_M, Blocks.CARGO_L]],
	["Jump drive", [Blocks.JUMP_DRIVE]],
	["Mining rig", [Blocks.MINING_RIG]],
]


class Batch:
	extends RefCounted
	var mutex := Mutex.new()
	var bps: Array[Dictionary] = []
	var task_ids: PackedInt64Array = PackedInt64Array()
	var done := 0


signal lineup_ready

## Persisted per page (InspectorBoot.page_args["showroom"]).
var sel_id := ""
var seed_value := 1
var procedural := false
var rotate_on := false
var rotate_speed := 20.0
var studio_light := true
var ship_lights := true
var ruler_on := true
var pins: Array[Dictionary] = []

## What is on the stage: {"job", "body", "bp", "centre", "size"}.
var shown: Array[Dictionary] = []
var jobs_now: Array[Dictionary] = []
var ruler: ShowroomRuler
var labels: ShowroomLabels
var width_now := 0.0
var progress_text := ""

var _gen := 0
var _lay := {}
var _depth := 0.0
var _is_grid := false
var _batches: Array[Batch] = []
var _tree: Tree
var _filter: LineEdit
var _progress: Label
var _seed_label: Label
var _speed_label: Label
var _pin_row: HFlowContainer
var _opt_fac_classes: OptionButton
var _opt_class: OptionButton
var _opt_fac_stations: OptionButton
var _opt_var: OptionButton
var _btn_fac_classes: Button
var _btn_class: Button
var _btn_fac_stations: Button
var _fac_ship_ids: Array[String] = []
var _fac_station_ids: Array[String] = []
var _class_ids: Array[String] = []
var _yaw := 0.0
var _last_us := 0
var _compare: CanvasLayer
var _pin_sel := -1
var _core_labels_before := true


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS


# --- panel -------------------------------------------------------------------------------------------------

func build_ui(panel: VBoxContainer) -> void:
	_load_state()
	panel.add_child(InspectorUi.heading("Showroom"))
	_progress = InspectorUi.label("")
	_progress.add_theme_color_override("font_color", InspectorUi.ACCENT)
	panel.add_child(_progress)

	panel.add_child(InspectorUi.heading("Catalog"))
	_filter = LineEdit.new()
	_filter.placeholder_text = "Filter (name, faction, class)"
	_filter.clear_button_enabled = true
	_filter.add_theme_font_size_override("font_size", InspectorUi.FONT)
	_filter.custom_minimum_size.y = 32.0
	_filter.text_changed.connect(func(_t: String) -> void: _fill_tree())
	panel.add_child(_filter)
	_tree = Tree.new()
	_tree.custom_minimum_size.y = 300.0
	_tree.hide_root = true
	_tree.select_mode = Tree.SELECT_SINGLE
	_tree.add_theme_font_size_override("font_size", InspectorUi.FONT)
	_tree.item_selected.connect(_on_tree_selected)
	_tree.item_activated.connect(show_selected)
	panel.add_child(_tree)
	panel.add_child(InspectorUi.row([InspectorUi.button("Show", show_selected),
			InspectorUi.button("Add to lineup", add_selected), InspectorUi.button("Clear", clear_all)]))
	panel.add_child(InspectorUi.button("Frame lineup (click a label to zoom to its item)", frame_lineup))

	panel.add_child(InspectorUi.heading("Lineup presets"))
	_fac_ship_ids = ShowroomCatalog.ship_factions()
	_opt_fac_classes = InspectorUi.option(_faction_names(_fac_ship_ids), 0, func(_i: int) -> void: _refresh_preset_texts())
	_btn_fac_classes = InspectorUi.button("", func() -> void: run_preset("faction_classes", _sel_of(_opt_fac_classes, _fac_ship_ids)))
	panel.add_child(_opt_fac_classes)
	panel.add_child(_btn_fac_classes)
	var cls_names := PackedStringArray()
	for c in ShipClasses.all():
		_class_ids.append(c.id)
		cls_names.append(c.display_name)
	_opt_class = InspectorUi.option(cls_names, 1 if cls_names.size() > 1 else 0, func(_i: int) -> void: _refresh_preset_texts())
	_btn_class = InspectorUi.button("", func() -> void: run_preset("class_everywhere", _sel_of(_opt_class, _class_ids)))
	panel.add_child(_opt_class)
	panel.add_child(_btn_class)
	_fac_station_ids = ShowroomCatalog.station_factions()
	_opt_fac_stations = InspectorUi.option(_faction_names(_fac_station_ids), 0, func(_i: int) -> void: _refresh_preset_texts())
	_btn_fac_stations = InspectorUi.button("", func() -> void: run_preset("faction_stations", _sel_of(_opt_fac_stations, _fac_station_ids)))
	panel.add_child(_opt_fac_stations)
	panel.add_child(_btn_fac_stations)
	panel.add_child(InspectorUi.button("Every pirate nest and wreck", func() -> void: run_preset("nests_wrecks")))
	panel.add_child(InspectorUi.button("Every station kind side by side", func() -> void: run_preset("every_station")))
	panel.add_child(InspectorUi.button("Your ship next to every class", func() -> void: run_preset("player_classes")))
	_refresh_preset_texts()

	panel.add_child(InspectorUi.heading("Variant"))
	_seed_label = InspectorUi.label("")
	_seed_label.custom_minimum_size.x = 90.0
	panel.add_child(InspectorUi.row([InspectorUi.label("Seed"), InspectorUi.button("-", func() -> void: set_seed(seed_value - 1)),
			_seed_label, InspectorUi.button("+", func() -> void: set_seed(seed_value + 1)),
			InspectorUi.button("Random", func() -> void: set_seed(randi_range(1, 9999)))]))
	panel.add_child(InspectorUi.row([InspectorUi.label("Hull source (ships)"),
			InspectorUi.option(PackedStringArray(["Library", "Procedural"]), 1 if procedural else 0,
					func(i: int) -> void: set_procedural(i == 1))]))
	_refresh_seed_label()

	panel.add_child(InspectorUi.heading("Turntable"))
	panel.add_child(InspectorUi.toggle("Rotate", rotate_on, func(on: bool) -> void: set_rotate(on)))
	_speed_label = InspectorUi.label("")
	panel.add_child(_speed_label)
	var sl := HSlider.new()
	sl.min_value = 0.0
	sl.max_value = 90.0
	sl.step = 1.0
	sl.value = rotate_speed
	sl.custom_minimum_size.y = 24.0
	sl.focus_mode = Control.FOCUS_NONE
	sl.value_changed.connect(func(v: float) -> void: set_rotate_speed(v))
	panel.add_child(sl)
	_refresh_speed_label()

	panel.add_child(InspectorUi.heading("Lights and ruler"))
	panel.add_child(InspectorUi.toggle("Studio light", studio_light, func(on: bool) -> void: set_studio_light(on)))
	panel.add_child(InspectorUi.toggle("Ship lights", ship_lights, func(on: bool) -> void: set_ship_lights(on)))
	panel.add_child(InspectorUi.toggle("Ruler", ruler_on, func(on: bool) -> void: set_ruler(on)))

	panel.add_child(InspectorUi.heading("Compare"))
	panel.add_child(InspectorUi.label("Pin the view, change something (seed, hull source, lights), then compare."))
	panel.add_child(InspectorUi.row([InspectorUi.button("Pin this view", func() -> void: pin_view()),
			InspectorUi.button("Compare", open_compare), InspectorUi.button("Go to pinned camera", go_to_pin)]))
	_pin_row = HFlowContainer.new()
	_pin_row.add_theme_constant_override("h_separation", 4)
	_pin_row.add_theme_constant_override("v_separation", 4)
	panel.add_child(_pin_row)
	_opt_var = InspectorUi.option(PackedStringArray(["Seed A vs seed B", "Library vs Procedural"]), 0, Callable())
	panel.add_child(_opt_var)
	panel.add_child(InspectorUi.button("Side by side variants", func() -> void: side_by_side(_opt_var.selected)))
	_refresh_pins()
	_fill_tree()


func enter() -> void:
	if labels == null:
		labels = ShowroomLabels.new()
		labels.item_clicked.connect(zoom_to)
		add_child(labels)
	# The page puts its own labels over the items; the core overlay would print them twice.
	if ctx.shell != null and is_instance_valid(ctx.shell):
		_core_labels_before = ctx.shell.toggle("labels")
		ctx.shell.set_toggle("labels", false)
	var stage := ctx.stage
	if stage != null:
		stage.set_studio_light(studio_light)
		stage.set_ship_lights(ship_lights)
	ctx.say("Showroom: pick an item in the catalog and press Show, or use a lineup preset.")


func leave() -> void:
	_gen += 1
	_save_state()
	_close_compare()


func _faction_names(ids: Array[String]) -> PackedStringArray:
	var out := PackedStringArray()
	for id in ids:
		out.append(ShowroomCatalog.faction_name(id))
	return out


static func _sel_of(o: OptionButton, ids: Array[String]) -> String:
	return ids[o.selected] if o.selected >= 0 and o.selected < ids.size() else ""


func _refresh_preset_texts() -> void:
	_btn_fac_classes.text = "All classes of " + ShowroomCatalog.faction_name(_sel_of(_opt_fac_classes, _fac_ship_ids))
	_btn_class.text = "%s of every faction" % ShowroomCatalog.class_name_of(_sel_of(_opt_class, _class_ids))
	_btn_fac_stations.text = "All stations of " + ShowroomCatalog.faction_name(_sel_of(_opt_fac_stations, _fac_station_ids))


func _refresh_seed_label() -> void:
	if _seed_label != null:
		_seed_label.text = str(seed_value)


func _refresh_speed_label() -> void:
	if _speed_label != null:
		_speed_label.text = "Speed %d deg/s" % int(rotate_speed)


# --- catalog tree ------------------------------------------------------------------------------------------

static func leaf_text(e: Dictionary) -> String:
	match e["kind"] as String:
		"ship":
			var c := ShipClasses.get_def(e["class"] as String)
			return "%s  (%d-%d m)" % [ShowroomCatalog.class_name_of(e["class"] as String), int(c.length_min_m), int(c.length_max_m)] if c != null else e["title"] as String
		"station":
			if (e["variant"] as int) == NpcStation.Kind.NEST:
				return "Pirate nest"
			return "%s (%s)" % [ShowroomCatalog.KIND_TITLES[e["variant"] as int], "large" if (e["size"] as int) == 1 else "small"]
		"gate":
			return ShowroomCatalog.GATE_STATES[e["variant"] as int].capitalize()
		"wreck":
			return (e["title"] as String).trim_prefix("Wreck: ")
	return e["title"] as String


func _matches(e: Dictionary, f: String) -> bool:
	if f == "":
		return true
	var hay := ("%s %s %s %s" % [e["title"], e["faction"], e["class"], e["group"]]).to_lower()
	for w in f.split(" ", false):
		if not hay.contains(w):
			return false
	return true


func _fill_tree() -> void:
	if _tree == null:
		return
	_tree.clear()
	var root := _tree.create_item()
	var f := _filter.text.strip_edges().to_lower() if _filter != null else ""
	var all := ShowroomCatalog.entries()
	for g in ShowroomCatalog.GROUPS:
		var gi: TreeItem = null
		var sub := {}
		for e in all:
			if (e["group"] as String) != g or not _matches(e, f):
				continue
			if gi == null:
				gi = _tree.create_item(root)
				gi.set_text(0, g)
				gi.set_selectable(0, false)
				gi.set_custom_color(0, InspectorUi.ACCENT)
				gi.collapsed = f == "" and g != "Ships"
			var parent := gi
			var fac := e["faction"] as String
			if g in ["Ships", "Stations", "Gates"]:
				if not sub.has(fac):
					var si := _tree.create_item(gi)
					si.set_text(0, ShowroomCatalog.faction_name(fac))
					si.set_selectable(0, false)
					si.set_custom_color(0, InspectorUi.TEXT)
					si.collapsed = f == "" and not (g == "Ships" and fac == "shipwrights")
					sub[fac] = si
				parent = sub[fac] as TreeItem
			var it := _tree.create_item(parent)
			it.set_text(0, e["title"] as String if g == "Player" else leaf_text(e))
			it.set_metadata(0, e["id"] as String)
			if (e["id"] as String) == sel_id:
				it.select(0)
				_open_parents(it)


func _open_parents(it: TreeItem) -> void:
	var p := it.get_parent()
	while p != null:
		p.collapsed = false
		p = p.get_parent()


func _on_tree_selected() -> void:
	var it := _tree.get_selected()
	if it == null:
		return
	var id := it.get_metadata(0) as String
	if id != "":
		sel_id = id
		_save_state()


## Selects `id` in the catalog tree (tests and presets use it).
func select_entry(id: String) -> void:
	sel_id = id
	_fill_tree()
	_save_state()


func _selected_entry() -> Dictionary:
	var e := ShowroomCatalog.find(sel_id)
	if e.is_empty():
		ctx.say("Pick an item in the catalog first.")
	return e


# --- actions -----------------------------------------------------------------------------------------------

func show_selected() -> void:
	var e := _selected_entry()
	if e.is_empty():
		return
	await show_entries([e], true)


func add_selected() -> void:
	var e := _selected_entry()
	if e.is_empty():
		return
	var jobs := jobs_now.duplicate()
	jobs.append(make_job(e))
	await show_jobs(jobs, false)


func clear_all() -> void:
	_gen += 1
	await _clear_stage()
	jobs_now.clear()
	_set_progress("")
	ctx.say("Stage cleared.")


## A job = what to build: the catalog entry, a seed offset on the page seed, a forced hull source (-1 page setting,
## 0 library, 1 procedural) and a tag shown in the label. The tag may hold "{seed}" (the seed the body was really built
## with) and "{src}" ("Library" or "Procedural": the hull source it really got); see `job_tag`.
static func make_job(e: Dictionary, seed_offset := 0, force := -1, tag := "") -> Dictionary:
	return {"entry": e, "seed_offset": seed_offset, "force": force, "tag": tag}


## The label tag of a job after the build: placeholders filled from what the body really is, never from the request.
static func job_tag(tag: String, seed_used: int, source: String) -> String:
	var src := "Library" if source.begins_with("library:") else "Procedural"
	return tag.replace("{seed}", str(seed_used)).replace("{src}", src)


func show_entries(entries: Array[Dictionary], focus_single := true) -> void:
	var jobs: Array[Dictionary] = []
	for e in entries:
		jobs.append(make_job(e))
	await show_jobs(jobs, focus_single)


## Presets by key: "faction_classes" (arg faction), "class_everywhere" (arg class), "faction_stations" (arg faction),
## "nests_wrecks", "every_station", "player_classes".
func run_preset(key: String, arg := "") -> void:
	var list: Array[Dictionary] = []
	match key:
		"faction_classes":
			list = ShowroomCatalog.preset_faction_classes(arg)
		"class_everywhere":
			list = ShowroomCatalog.preset_class_everywhere(arg)
		"faction_stations":
			list = ShowroomCatalog.preset_faction_stations(arg)
		"nests_wrecks":
			list = ShowroomCatalog.preset_nests_and_wrecks()
		"every_station":
			list = ShowroomCatalog.preset_every_station()
		"player_classes":
			list = ShowroomCatalog.preset_player_vs_classes()
	if list.is_empty():
		ctx.say("Nothing to show for this preset.")
		return
	await show_entries(list, false)


func side_by_side(mode: int) -> void:
	var e := ShowroomCatalog.find(sel_id)
	if e.is_empty() or (e["kind"] as String) != "ship":
		ctx.say("Side by side variants needs a ship selected in the catalog.")
		return
	var jobs: Array[Dictionary] = []
	if mode == 0:
		jobs.append(make_job(e, 0, -1, "seed {seed}"))
		jobs.append(make_job(e, 1, -1, "seed {seed}"))
	else:
		if FleetLibrary.preferred(e["class"] as String, e["faction"] as String).is_empty():
			ctx.say("No library hull for this class and faction: nothing to compare with the procedural one.")
			return
		jobs.append(make_job(e, 0, 0, "hull: {src}"))
		jobs.append(make_job(e, 0, 1, "hull: {src}"))
	await show_jobs(jobs, false)


func set_seed(v: int) -> void:
	seed_value = clampi(v, 1, 9999)
	_refresh_seed_label()
	_save_state()
	if not jobs_now.is_empty():
		await show_jobs(jobs_now, false)


func set_procedural(on: bool) -> void:
	procedural = on
	_save_state()
	if not jobs_now.is_empty():
		await show_jobs(jobs_now, false)


func set_rotate(on: bool) -> void:
	rotate_on = on
	_save_state()


func set_rotate_speed(v: float) -> void:
	rotate_speed = clampf(v, 0.0, 90.0)
	_refresh_speed_label()
	_save_state()


func set_studio_light(on: bool) -> void:
	studio_light = on
	if ctx.stage != null:
		ctx.stage.set_studio_light(on)
	_save_state()


func set_ship_lights(on: bool) -> void:
	ship_lights = on
	if ctx.stage != null:
		ctx.stage.set_ship_lights(on)
	_save_state()


func set_ruler(on: bool) -> void:
	ruler_on = on
	if ruler != null and is_instance_valid(ruler):
		ruler.visible = on
	_save_state()


# --- building a lineup -------------------------------------------------------------------------------------

func _set_progress(text: String) -> void:
	progress_text = text
	if _progress != null:
		_progress.text = text
	if text != "":
		ctx.say(text)


func _clear_stage() -> void:
	ctx.select(null)
	if ctx.cam.mode == InspectorCam.Mode.ORBIT:
		ctx.cam.free_fly()   # the orbit target is about to leave the tree
	shown.clear()
	if labels != null:
		labels.clear()
	if ruler != null and is_instance_valid(ruler):
		ruler.queue_free()
	ruler = null
	ctx.stage.clear()
	await get_tree().physics_frame
	await get_tree().physics_frame


func _is_procedural(job: Dictionary) -> bool:
	var f := job.get("force", -1) as int
	return procedural if f < 0 else f == 1


## Builds `jobs` (at most LINEUP_CAP) on a worker, then places one body per frame. A newer call supersedes this one.
func show_jobs(jobs: Array[Dictionary], focus_single := true) -> void:
	_gen += 1
	var gen := _gen
	var list: Array[Dictionary] = []
	for j in jobs:
		if list.size() < ShowroomCatalog.LINEUP_CAP:
			list.append(j)
	if jobs.size() > list.size():
		ctx.say("A lineup holds at most %d items; the rest was left out." % ShowroomCatalog.LINEUP_CAP)
	jobs_now = list
	await _clear_stage()
	if gen != _gen:
		return
	var n := list.size()
	var batch := Batch.new()
	_batches.append(batch)
	batch.bps.resize(n)
	for i in n:
		var j := list[i]
		var sv := seed_value + (j["seed_offset"] as int)
		var proc := _is_procedural(j)
		var entry := j["entry"] as Dictionary
		batch.task_ids.append(WorkerThreadPool.add_task(_work.bind(batch, i, entry, sv, proc)))
	_set_progress("Building 0 / %d" % n)
	while true:
		batch.mutex.lock()
		var d := batch.done
		batch.mutex.unlock()
		_set_progress("Building %d / %d" % [d, n])
		if d >= n:
			break
		await get_tree().process_frame
		if gen != _gen:
			return
	_join(batch)
	# Layout from the real sizes.
	var items: Array[Dictionary] = []
	for i in n:
		var bp := batch.bps[i]
		var sz := ShowroomCatalog.size_of(bp)
		var kind := (list[i]["entry"] as Dictionary)["kind"] as String
		var length := sz.z if kind == "ship" or kind == "player_ship" else maxf(sz.x, sz.z)
		items.append({"size": sz, "length": length})
	var is_grid := n > GRID_FROM
	var lay := ShowroomLayout.grid(items) if is_grid else ShowroomLayout.lineup(items)
	var slots := lay["slots"] as Array[Dictionary]
	width_now = lay["width"] as float
	var depth := lay["depth"] as float
	# The camera looks from +Z; rows stand behind the first row along -Z, so the bar goes in front of row one.
	var front := _front_depth(items) * 0.5 + 3.0
	ruler = ShowroomRuler.new()
	ruler.name = "Ruler"
	ctx.stage.add_child(ruler)
	ruler.build(width_now, front)
	ruler.visible = ruler_on
	for i in n:
		_set_progress("Placing %d / %d" % [i + 1, n])
		var slot := slots[i]
		var b := _spawn(list[i], batch.bps[i], Transform3D(Basis.IDENTITY, slot["centre"] as Vector3))
		if b == null:
			continue
		var j := list[i]
		var sz2 := items[i]["size"] as Vector3
		var title := (j["entry"] as Dictionary)["title"] as String
		var seed_used := seed_value + (j["seed_offset"] as int)
		var tag := job_tag(j["tag"] as String, seed_used, batch.bps[i].get("source", "") as String)
		var meta := {"job": j, "bp": _bp_meta(batch.bps[i]), "seed": seed_used, "title": title, "length": items[i]["length"], "blocks": b.grid.count}
		b.set_meta("showroom", meta)
		shown.append({"job": j, "body": b, "centre": slot["centre"], "size": sz2})
		var fp := ShowroomLayout.footprint(items[i])
		var l2 := "%.0f m   %d blocks" % [items[i]["length"] as float, b.grid.count]
		labels.add_item("%s\n%s%s" % [title, l2, ("\n" + tag) if tag != "" else ""], Vector3((slot["centre"] as Vector3).x, sz2.y, (slot["centre"] as Vector3).z),
				AABB((slot["centre"] as Vector3) - Vector3(fp, sz2.y, fp) * 0.5, Vector3(fp, sz2.y, fp)))
		await get_tree().process_frame
		if gen != _gen:
			return
	_yaw = 0.0
	_lay = lay
	_depth = depth
	_is_grid = is_grid
	_frame(lay, depth, is_grid, focus_single and shown.size() == 1)
	_set_progress("")
	ctx.say("%d item%s on the stage, lineup %.0f m wide." % [shown.size(), "" if shown.size() == 1 else "s", width_now])
	lineup_ready.emit()


## Waits for the worker tasks of `batch` (all of them are short) and forgets it.
func _join(batch: Batch) -> void:
	for id in batch.task_ids:
		WorkerThreadPool.wait_for_task_completion(id)
	batch.task_ids.clear()
	_batches.erase(batch)


func _exit_tree() -> void:
	# A page that is freed (or the app quitting) mid-build must not leave workers running on freed data.
	for b: Batch in _batches.duplicate():
		_join(b)


func _front_depth(items: Array[Dictionary]) -> float:
	var d := 0.0
	for it in items:
		d = maxf(d, ShowroomLayout.footprint(it))
	return d


func _work(batch: Batch, i: int, entry: Dictionary, sv: int, proc: bool) -> void:
	var bp := ShowroomCatalog.blueprint(entry, sv, proc)
	batch.mutex.lock()
	batch.bps[i] = bp
	batch.done += 1
	batch.mutex.unlock()


static func _bp_meta(bp: Dictionary) -> Dictionary:
	return {"source": bp.get("source", "-"), "report": bp.get("report", []), "loadout_report": bp.get("loadout_report", [])}


func _spawn(job: Dictionary, bp: Dictionary, xf: Transform3D) -> VoxelBody:
	var e := job["entry"] as Dictionary
	var stage := ctx.stage
	var faction := e["faction"] as String
	match e["kind"] as String:
		"ship":
			var s := stage.spawn_ship(bp, SPAWN_TEAM, faction, xf)
			_freeze_ship(s)
			return s
		"player_ship":
			var s2 := stage.spawn_ship(bp, 0, "", xf)
			_freeze_ship(s2)
			return s2
		"station", "wreck":
			var kind := e["variant"] as int
			var st := NpcStation.new()
			stage.bodies.add_child(st)
			st.setup_npc({"id": "showroom", "kind": kind, "faction": faction, "pos": Vector3.ZERO, "yaw": 0.0,
					"seed": seed_value + (job["seed_offset"] as int), "size": e["size"] as int}, bp["grid"] as VoxelGrid)
			st.freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
			st.freeze = true
			st.global_transform = xf
			st.reset_physics_interpolation()
			st.flush_meshing()
			stage.lights.track(st)
			return st
		"gate":
			var g := Gate.new()
			stage.bodies.add_child(g)
			g.setup_gate({"id": "showroom", "link": 1, "to": 2, "pos": Vector3.ZERO, "basis": Basis.IDENTITY, "faction": faction,
					"seed": seed_value}, bp["grid"] as VoxelGrid)
			g.freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
			g.freeze = true
			var state := e["variant"] as int
			g.set_lane_state(state, "Needs standing 20" if state == 1 else "")
			g.global_transform = xf
			g.reset_physics_interpolation()
			g.flush_meshing()
			stage.lights.track(g)
			return g
		"player_station":
			return stage.spawn_static(bp["grid"] as VoxelGrid, bp["voxel_size"] as float, "", xf)
	return null


static func _freeze_ship(s: Ship) -> void:
	s.freeze = true
	s.can_sleep = false
	s.turret_mode = TurretSystem.Mode.HOLD
	s.reset_physics_interpolation()


## Camera: a lineup is framed from the side-front, a single item is orbited.
func _frame(lay: Dictionary, depth: float, is_grid: bool, single: bool) -> void:
	if shown.is_empty():
		return
	var cam := ctx.cam
	if single:
		var b := shown[0]["body"] as VoxelBody
		var ext := InspectorStage.extent(b)
		var c := shown[0]["centre"] as Vector3
		cam.look_from(c + Vector3(-0.35, 0.25, -1.0).normalized() * ext * 2.4, c)
		cam.focus(b)
		ctx.select(b)
		return
	var w := lay["width"] as float
	var tall := 0.0
	for s in shown:
		tall = maxf(tall, (s["size"] as Vector3).y)
	var vfov := deg_to_rad(cam.fov)
	# Seen from +z the +x axis runs to the right: smallest item left, ruler 0 m left (front row is z = 0).
	var dir := Vector3(-0.2, 0.30, 1.0).normalized()
	if is_grid:
		dir = Vector3(-0.2, 0.85, 1.0).normalized()
	var centre := Vector3(w * 0.5, tall * 0.35, 0.0)
	if is_grid:
		centre.z = -depth * 0.5 + _front_depth_of_shown() * 0.5
	# Fit the lineup (items and ruler) into the free area right of the panels, leaving room above for the label rows
	# and below for the ruler numbers; the camera moves along its view until the screen box matches, then pans.
	var area := free_rect()
	var target := Rect2(area.position + Vector2(60.0, 110.0), area.size - Vector2(100.0, 110.0 + 50.0))
	var vp := get_viewport().get_visible_rect().size
	var dist := maxf(w * 0.8, 20.0)
	for _i in 12:
		var bb := _bounds_from(_look_xf(centre + dir * dist, centre), vfov, vp, w)
		if bb.size.x <= 0.0:
			break
		var k := clampf(maxf(bb.size.x / target.size.x, bb.size.y / target.size.y), 0.25, 4.0)
		var off := bb.get_center() - target.get_center()
		var px_m := 2.0 * dist * tan(vfov * 0.5) / maxf(vp.y, 1.0)
		var basis := _look_xf(centre + dir * dist, centre).basis
		centre += basis.x * off.x * px_m - basis.y * off.y * px_m
		dist = maxf(dist * k, 5.0)
		if absf(k - 1.0) < 0.01 and off.length() < 3.0:
			break
	cam.look_from(centre + dir * dist, centre)


static func _look_xf(eye: Vector3, at: Vector3) -> Transform3D:
	var fwd := (at - eye).normalized()
	var up := Vector3.UP if absf(fwd.dot(Vector3.UP)) < 0.999 else Vector3.FORWARD
	return Transform3D(Basis.looking_at(fwd, up), eye)


## The box on the screen (pixels) that holds every item and the ruler bar, for the camera as it is now.
func screen_bounds() -> Rect2:
	return _bounds_from(ctx.cam.global_transform, deg_to_rad(ctx.cam.fov), get_viewport().get_visible_rect().size, width_now)


## The same for camera transform `xf`; empty when something is behind the camera.
func _bounds_from(xf: Transform3D, vfov: float, vp: Vector2, width: float) -> Rect2:
	var lo := Vector2(1.0e9, 1.0e9)
	var hi := Vector2(-1.0e9, -1.0e9)
	var pts: Array[Vector3] = []
	for s in shown:
		var c := s["centre"] as Vector3
		var sz := s["size"] as Vector3
		var r := Vector2(sz.x, sz.z).length() * 0.5
		for sx: float in [-1.0, 1.0]:
			for sy: float in [-1.0, 1.0]:
				for sz2: float in [-1.0, 1.0]:
					pts.append(c + Vector3(sx * r, sy * sz.y * 0.5, sz2 * r))
	if ruler != null:
		pts.append(Vector3(0.0, 0.0, ruler.z))
		pts.append(Vector3(width, 0.0, ruler.z))
	for p in pts:
		var q := ShowroomLabelLayout.project(xf, vfov, vp, p)
		if q.z <= 0.01:
			return Rect2()
		lo = lo.min(Vector2(q.x, q.y))
		hi = hi.max(Vector2(q.x, q.y))
	return Rect2(lo, hi - lo)


## The part of the screen not covered by the inspector panels (pixels). The edges are the panels as they are drawn (a panel
## can be wider than its constant when its content needs it); the constants only stand in when there is no shell.
func free_rect() -> Rect2:
	var vp := get_viewport().get_visible_rect().size
	var x0 := InspectorShell.GAP * 2.0 + InspectorShell.LEFT_W
	var x1 := vp.x - InspectorShell.RIGHT_W - InspectorShell.GAP * 2.0
	var y0 := InspectorShell.TOP_H + InspectorShell.GAP
	var y1 := vp.y - InspectorShell.STATUS_H - InspectorShell.GAP * 2.0
	var lp := _shell_panel("PagePanel")
	if lp != null:
		x0 = maxf(x0, lp.get_global_rect().end.x + InspectorShell.GAP)
	var rp := _shell_panel("RightColumn")
	if rp != null:
		x1 = minf(x1, rp.get_global_rect().position.x - InspectorShell.GAP)
	if x1 - x0 < 240.0 or y1 - y0 < 160.0:
		return Rect2(Vector2.ZERO, vp)
	return Rect2(Vector2(x0, y0), Vector2(x1 - x0, y1 - y0))


func _shell_panel(node_name: String) -> Control:
	if ctx == null or ctx.shell == null or not is_instance_valid(ctx.shell) or not ctx.shell.visible:
		return null
	return ctx.shell.find_child(node_name, true, false) as Control


## Screen rects (pixels) of the ruler's metre numbers that are shown (the ruler hides numbers that would touch another one), a
## little generous: the item labels keep off them.
func ruler_number_rects() -> Array[Rect2]:
	if ruler == null or not is_instance_valid(ruler) or not ruler.visible or ctx == null or ctx.cam == null:
		return []
	return ruler.update_view(ctx.cam.global_transform, deg_to_rad(ctx.cam.fov), get_viewport().get_visible_rect().size)


## Screen rects (pixels) along the ruler bar: item labels keep off them, leader lines may cross.
func ruler_bar_rects() -> Array[Rect2]:
	if ruler == null or not is_instance_valid(ruler) or not ruler.visible or ctx == null or ctx.cam == null:
		return []
	return ruler.bar_rects(ctx.cam.global_transform, deg_to_rad(ctx.cam.fov), get_viewport().get_visible_rect().size)


## Back to the overview of the whole lineup.
func frame_lineup() -> void:
	if shown.is_empty():
		return
	ctx.cam.free_fly()
	ctx.select(null)
	_frame(_lay, _depth, _is_grid, false)


## Zooms the camera to item `i` of the lineup (a click on its label) and selects it.
func zoom_to(i: int) -> void:
	if i < 0 or i >= shown.size():
		return
	var b := shown[i]["body"] as VoxelBody
	if b == null or not is_instance_valid(b):
		return
	ctx.cam.focus(b)
	ctx.select(b)


func _front_depth_of_shown() -> float:
	var d := 0.0
	for s in shown:
		var sz := s["size"] as Vector3
		d = maxf(d, Vector2(sz.x, sz.z).length())
	return d


# --- turntable ---------------------------------------------------------------------------------------------

func _process(_delta: float) -> void:
	if labels != null and not shown.is_empty():
		labels.update_view(ctx.cam, free_rect(), ruler_number_rects(), false, ruler_bar_rects())
	var now := Time.get_ticks_usec()
	var dt := minf(float(now - _last_us) / 1.0e6, 0.25) if _last_us > 0 else 0.0
	_last_us = now
	if not rotate_on or rotate_speed <= 0.0 or shown.is_empty():
		return
	_yaw = fposmod(_yaw + deg_to_rad(rotate_speed) * dt, TAU)
	for s in shown:
		var b := s["body"] as VoxelBody
		if b == null or not is_instance_valid(b):
			continue
		b.global_transform = Transform3D(Basis(Vector3.UP, _yaw), s["centre"] as Vector3)
		b.reset_physics_interpolation()


## The current turntable angle in radians (tests).
func yaw() -> float:
	return _yaw


# --- info rows ---------------------------------------------------------------------------------------------

func info_rows(body: VoxelBody) -> Array[PackedStringArray]:
	var rows: Array[PackedStringArray] = []
	if body == null or not is_instance_valid(body) or not body.has_meta("showroom"):
		return rows
	var m := body.get_meta("showroom") as Dictionary
	var bp := m["bp"] as Dictionary
	var job := m["job"] as Dictionary
	rows.append(PackedStringArray(["Showroom item", m["title"] as String]))
	var src := bp["source"] as String
	var want := ""
	var kind := (job["entry"] as Dictionary)["kind"] as String
	if kind == "ship":
		want = " (asked: %s)" % ("Procedural" if _is_procedural(job) else "Library")
	rows.append(PackedStringArray(["Source", src.replace("library:", "library file ") + want]))
	rows.append(PackedStringArray(["Seed", str(m["seed"])]))
	rows.append(PackedStringArray(["Length m", "%.1f" % (m["length"] as float)]))
	rows.append(PackedStringArray(["Blocks", str(body.grid.count) if body.grid != null else "-"]))
	rows.append(PackedStringArray(["Mass t", "%.1f" % (body.mass / 1000.0)]))
	if body.grid != null:
		for r: Array in BLOCK_ROWS:
			var n := 0
			for id: int in (r[1] as Array):
				n += body.grid.count_of(id)
			if n > 0:
				rows.append(PackedStringArray([r[0] as String, str(n)]))
	if kind == "ship":
		rows.append(PackedStringArray(["Fitter", _report_line(bp["report"] as Array, "all modules placed")]))
		rows.append(PackedStringArray(["Loadout", _report_line(bp["loadout_report"] as Array, "no notes")]))
	return rows


static func _report_line(lines: Array, empty: String) -> String:
	if lines.is_empty():
		return empty
	var first := str(lines[0])
	return first if lines.size() == 1 else "%s (+%d more)" % [first, lines.size() - 1]


# --- compare -----------------------------------------------------------------------------------------------

func _stamp_label(seed_v: int, proc: bool) -> String:
	var t := Time.get_datetime_dict_from_system()
	return "Pinned %02d:%02d seed %d %s" % [t["hour"], t["minute"], seed_v, "Procedural" if proc else "Library"]


## Stores the frame (panels hidden) and the camera pose; keeps the last MAX_PINS. Returns the pin index or -1.
func pin_view() -> int:
	var shell := ctx.shell
	var hide := shell != null and is_instance_valid(shell)
	if hide:
		shell.visible = false
	await get_tree().process_frame
	var img: Image = null
	# Headless never draws: frame_post_draw would not come.
	if DisplayServer.get_name() != "headless":
		await RenderingServer.frame_post_draw
		var tex := get_viewport().get_texture()
		if tex != null:
			img = tex.get_image()
	if hide:
		shell.visible = true
	if img == null or img.is_empty():
		ctx.say("Cannot pin: no image (headless run).")
		return -1
	return add_pin(img)


## Adds a pin from an image (also used by the look tool); returns its index.
func add_pin(img: Image) -> int:
	var pin := {"image": img, "cam": ctx.cam.global_transform, "label": _stamp_label(seed_value, procedural),
			"seed": seed_value, "procedural": procedural}
	pins.append(pin)
	while pins.size() > MAX_PINS:
		pins.pop_front()
	_pin_sel = pins.size() - 1
	_save_state()
	_refresh_pins()
	ctx.say("Pinned: " + (pin["label"] as String))
	return _pin_sel


func _refresh_pins() -> void:
	if _pin_row == null:
		return
	for c in _pin_row.get_children():
		_pin_row.remove_child(c)
		c.queue_free()
	for i in pins.size():
		var im := (pins[i]["image"] as Image).duplicate() as Image
		im.resize(THUMB.x, THUMB.y, Image.INTERPOLATE_BILINEAR)
		var b := Button.new()
		b.icon = ImageTexture.create_from_image(im)
		b.expand_icon = false
		b.focus_mode = Control.FOCUS_NONE
		b.toggle_mode = true
		b.button_pressed = i == _pin_sel
		b.tooltip_text = pins[i]["label"] as String
		b.pressed.connect(func() -> void:
			_pin_sel = i
			_refresh_pins())
		_pin_row.add_child(b)
	if pins.is_empty():
		var none := InspectorUi.label("No pins yet.")
		none.autowrap_mode = TextServer.AUTOWRAP_OFF
		_pin_row.add_child(none)


## Restores the camera of the selected pin (the last one by default).
func go_to_pin() -> void:
	if pins.is_empty():
		ctx.say("Pin a view first.")
		return
	var p := pins[clampi(_pin_sel, 0, pins.size() - 1)]
	var t := p["cam"] as Transform3D
	ctx.cam.look_from(t.origin, t.origin - t.basis.z * 10.0)
	ctx.cam.global_transform = t
	ctx.say("Camera restored: " + (p["label"] as String))


func compare_open() -> bool:
	return _compare != null and is_instance_valid(_compare)


## Full-view split: the pinned image left of a draggable divider, the live view right of it.
func open_compare() -> void:
	if pins.is_empty():
		ctx.say("Pin a view first, then change something and press Compare.")
		return
	_close_compare()
	var p := pins[clampi(_pin_sel, 0, pins.size() - 1)]
	_compare = CanvasLayer.new()
	_compare.name = "CompareLayer"
	_compare.layer = 40
	_compare.process_mode = Node.PROCESS_MODE_ALWAYS
	add_child(_compare)
	var root := Control.new()
	root.name = "CompareRoot"
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_compare.add_child(root)
	var size := get_viewport().get_visible_rect().size
	var left := Control.new()
	left.name = "PinnedPane"
	left.clip_contents = true
	left.mouse_filter = Control.MOUSE_FILTER_IGNORE
	left.position = Vector2.ZERO
	left.size = Vector2(size.x * 0.5, size.y)
	root.add_child(left)
	var tr := TextureRect.new()
	tr.texture = ImageTexture.create_from_image(p["image"] as Image)
	tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	tr.stretch_mode = TextureRect.STRETCH_SCALE
	tr.size = size
	tr.mouse_filter = Control.MOUSE_FILTER_IGNORE
	left.add_child(tr)
	var div := ColorRect.new()
	div.name = "Divider"
	div.color = InspectorUi.ACCENT
	div.size = Vector2(6, size.y)
	div.position = Vector2(size.x * 0.5 - 3.0, 0)
	div.mouse_filter = Control.MOUSE_FILTER_STOP
	div.mouse_default_cursor_shape = Control.CURSOR_HSIZE
	root.add_child(div)
	var grip := Panel.new()
	grip.add_theme_stylebox_override("panel", InspectorUi.panel_style())
	grip.size = Vector2(26, 64)
	grip.position = Vector2(-10, size.y * 0.5 - 32)
	grip.mouse_filter = Control.MOUSE_FILTER_IGNORE
	div.add_child(grip)
	div.gui_input.connect(func(ev: InputEvent) -> void:
		var mb := ev as InputEventMouseButton
		if mb != null and mb.button_index == MOUSE_BUTTON_LEFT:
			div.set_meta("drag", mb.pressed)
		var mm := ev as InputEventMouseMotion
		if mm != null and div.get_meta("drag", false) as bool:
			set_divider(div.position.x + 3.0 + mm.relative.x))
	_side_label(root, p["label"] as String, true)
	_side_label(root, "Live  seed %d %s" % [seed_value, "Procedural" if procedural else "Library"], false)
	var close := InspectorUi.button("Close compare", close_compare)
	close.position = Vector2(size.x * 0.5 - 70.0, size.y - 52.0)
	close.size = Vector2(140, 36)
	close.name = "CloseCompare"
	root.add_child(close)
	if ctx.shell != null:
		ctx.shell.visible = false
	root.set_meta("div", div)
	root.set_meta("left", left)


func _side_label(root: Control, text: String, is_left: bool) -> void:
	var pc := InspectorUi.panel()
	pc.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var l := InspectorUi.label(text)
	l.autowrap_mode = TextServer.AUTOWRAP_OFF
	pc.add_child(l)
	pc.name = "LabelLeft" if is_left else "LabelRight"
	root.add_child(pc)
	var size := get_viewport().get_visible_rect().size
	pc.position = Vector2(16, 16) if is_left else Vector2(size.x - 16.0 - 280.0, 16)


## Moves the divider to screen x (clamped).
func set_divider(x: float) -> void:
	if not compare_open():
		return
	var root := _compare.get_node("CompareRoot") as Control
	var size := get_viewport().get_visible_rect().size
	var cx := clampf(x, 40.0, size.x - 40.0)
	(root.get_meta("left") as Control).size = Vector2(cx, size.y)
	(root.get_meta("div") as Control).position = Vector2(cx - 3.0, 0)


func close_compare() -> void:
	_close_compare()
	if ctx != null and ctx.shell != null and is_instance_valid(ctx.shell):
		ctx.shell.visible = true


func _close_compare() -> void:
	if _compare != null and is_instance_valid(_compare):
		_compare.queue_free()
	_compare = null


func _unhandled_key_input(event: InputEvent) -> void:
	var k := event as InputEventKey
	if k != null and k.pressed and k.keycode == KEY_ESCAPE and compare_open():
		close_compare()
		get_viewport().set_input_as_handled()


# --- persistence -------------------------------------------------------------------------------------------

func _args() -> Dictionary:
	var a := InspectorBoot.page_args.get("showroom", {}) as Dictionary
	InspectorBoot.page_args["showroom"] = a
	return a


func _load_state() -> void:
	var a := _args()
	sel_id = a.get("sel", sel_id) as String
	seed_value = a.get("seed", seed_value) as int
	procedural = a.get("procedural", procedural) as bool
	rotate_on = a.get("rotate", rotate_on) as bool
	rotate_speed = a.get("speed", rotate_speed) as float
	studio_light = a.get("studio", studio_light) as bool
	ship_lights = a.get("ship_lights", ship_lights) as bool
	ruler_on = a.get("ruler", ruler_on) as bool
	pins.clear()
	for p: Variant in a.get("pins", []) as Array:
		pins.append(p as Dictionary)
	_pin_sel = pins.size() - 1


func _save_state() -> void:
	var a := _args()
	a["sel"] = sel_id
	a["seed"] = seed_value
	a["procedural"] = procedural
	a["rotate"] = rotate_on
	a["speed"] = rotate_speed
	a["studio"] = studio_light
	a["ship_lights"] = ship_lights
	a["ruler"] = ruler_on
	a["pins"] = pins
