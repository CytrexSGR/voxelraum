extends InspectorPage
## Lab page of the inspector (docs/plan-sandbox.md, Decision E): the economy lab in the inspector. The page owns one `LabWorld`
## (its own `GameState`, econ forced on) and steps it itself, whole sim ticks per frame, as many as the speed asks for and at most
## what fits in `STEP_BUDGET_US`; it never reads the wall clock for the world and never touches `ctx.main.state` (MP9). Run/Pause is
## the page's own, so `Engine.time_scale` and the tree pause do not matter (`process_mode ALWAYS`; MP4: the fixed sim tick is the
## only step). The knobs of `knobs.json` with `"control": true` become widgets; a change goes through `LabWorld.set_knob`, a
## `world` knob waits for Reset. `leave()` and `_exit_tree` close the world, so `Tuning` is as before. All text is English.

const SAMPLE_S := 600.0
## At most this much wall time per frame goes into stepping the world.
const STEP_BUDGET_US := 10000
## Per-frame wall-clock budget actually used; tests lift it so tick counts do not depend on the machine (2026-12-12:
## 708 instead of 715-721 ticks on the slower CI E-cores).
var step_budget_us: int = STEP_BUDGET_US
## Ticks that could not be stepped in a frame and are carried over, at most (so a slow frame cannot snowball).
const BACKLOG_MAX := 720.0
const RATE_WINDOW_S := 0.5
const SPEEDS: Array[Dictionary] = [
	{"label": "10 min/s", "game_s": 600.0},
	{"label": "1 h/s", "game_s": 3600.0},
	{"label": "Max", "game_s": 0.0}]
const SPEED_DEFAULT := 1
const MAX_CONTROLS := 8
## Metric ids of the pickers: a column of the collector, or "item.*.<c>" / "fac.*.<c>" (one line per item or faction, or the
## one picked in the filter).
const METRICS: Array[String] = ["short_share", "short_sites", "pi_median", "pi_mean", "pi_min", "crew_lt1_sites", "flight", "dispatched_h",
	"lost_units_h", "lost_share_day", "made_value_h", "full_lines", "spread_best",
	"item.*.stock_ratio", "item.*.low_share", "item.*.made_h", "item.*.used_h", "item.*.lost_h", "item.*.price_med", "item.*.full_lines",
	"fac.*.sites", "fac.*.short_sites", "fac.*.pi_mean", "fac.*.lost_units_h", "fac.*.power_ratio", "fac.*.resources", "fac.*.systems"]
const OVERVIEW: Array[String] = ["short_share", "pi_median", "item.*.stock_ratio", "flight", "lost_units_h", "spread_best"]
const PALETTE: Array[Color] = [Color(0.28, 0.86, 0.92), Color(1.0, 0.72, 0.28), Color(0.62, 0.86, 0.36), Color(0.95, 0.45, 0.55),
	Color(0.72, 0.58, 0.98), Color(0.95, 0.9, 0.4), Color(0.4, 0.62, 0.98), Color(0.9, 0.6, 0.35), Color(0.55, 0.9, 0.75), Color(0.85, 0.85, 0.9)]
const PIN_ALPHA := 0.5

## Test seam like `economy_page.gd`'s `state_override`: a ready world to use as the page's first world (it is closed by `leave()`).
var world_override: LabWorld
## Test seam: a `knobs` dictionary of the schema's shape to take the controls from instead of `knobs.json` (a widget per entry).
var schema_override: Dictionary = {}

var world: LabWorld
var scenario_id := "baseline"
var seed_value := 1
var running := false
var speed_index := SPEED_DEFAULT
## Control knob key -> its current value (what Reset and Save use).
var controls: Dictionary = {}

var _base: Dictionary = {}
var _defs: Dictionary = {}
var _control_keys: Array[String] = []
var _widgets: Dictionary = {}
var _syncing := false
var _acc := 0.0
var _last_us := 0
var _win_real := 0.0
var _win_h := 0.0
var _win_ticks := 0
var _rate_h := 0.0
var _tps := 0.0
var _rows_shown := -1
var _pinned: Dictionary = {}
var _pin_text := ""
var _entered := false

var _layer: CanvasLayer
var _readout: Label
var _note: Label
var _run_btn: Button
var _speed_btns: Array[Button] = []
var _scenario_opt: OptionButton
var _seed_spin: SpinBox
var _save_box: VBoxContainer
var _save_name: LineEdit
var _pin_label: Label
var _item_opt: OptionButton
var _fac_opt: OptionButton
var _item_filter := ""
var _fac_filter := ""
var _charts: Array[LabChart] = []
var _pickers: Array[OptionButton] = []
var _metric: Array[String] = []


func _init() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS


func _exit_tree() -> void:
	_close_world()


# --- construction ------------------------------------------------------------------------------------------

func build_ui(panel: VBoxContainer) -> void:
	_base = _tuning_now()
	_read_defs()
	panel.add_child(InspectorUi.heading("Lab"))
	panel.add_child(InspectorUi.label("A separate world with its own economy. Your game is not touched."))
	panel.add_child(InspectorUi.label("Scenario"))
	_scenario_opt = InspectorUi.option(PackedStringArray(), -1, _on_scenario_picked)
	panel.add_child(_scenario_opt)
	_fill_scenarios()
	panel.add_child(InspectorUi.label("Seed (applies on Reset)"))
	_seed_spin = InspectorUi.spin(1, 999999, 1, seed_value, func(v: float) -> void: seed_value = roundi(v))
	panel.add_child(_seed_spin)
	panel.add_child(HSeparator.new())
	panel.add_child(InspectorUi.heading("Knobs"))
	_load_controls_from(_resolved_scenario())
	for key in _control_keys:
		panel.add_child(_control_row(key))
	if _control_keys.is_empty():
		panel.add_child(InspectorUi.label("No control knobs in knobs.json."))
	panel.add_child(HSeparator.new())
	panel.add_child(InspectorUi.heading("Run"))
	_run_btn = InspectorUi.button("Run", _toggle_run)
	var reset_btn := InspectorUi.button("Reset", reset)
	panel.add_child(InspectorUi.row([_run_btn, reset_btn]))
	var group := ButtonGroup.new()
	var sp_row: Array = []
	for i in SPEEDS.size():
		var b := InspectorUi.button(SPEEDS[i]["label"] as String, set_speed.bind(i))
		b.toggle_mode = true
		b.button_group = group
		b.button_pressed = i == speed_index
		_speed_btns.append(b)
		sp_row.append(b)
	panel.add_child(InspectorUi.label("Speed"))
	panel.add_child(InspectorUi.row(sp_row))
	panel.add_child(HSeparator.new())
	_pin_label = InspectorUi.label("No curves pinned.")
	panel.add_child(_pin_label)
	panel.add_child(InspectorUi.row([InspectorUi.button("Pin curves", pin), InspectorUi.button("Unpin", unpin)]))
	panel.add_child(InspectorUi.button("Save as scenario", _open_save))
	_save_box = VBoxContainer.new()
	_save_box.visible = false
	_save_box.add_theme_constant_override("separation", 6)
	_save_box.add_child(InspectorUi.label("Saves the current knob values as overrides from hour 0, also the ones you changed while the world was running. Events stay as in the scenario."))
	_save_name = LineEdit.new()
	_save_name.placeholder_text = "id: lower case letters, digits, _"
	_save_name.add_theme_font_size_override("font_size", InspectorUi.FONT)
	_save_box.add_child(_save_name)
	_save_box.add_child(InspectorUi.row([InspectorUi.button("Save", _do_save), InspectorUi.button("Cancel", func() -> void: _save_box.visible = false)]))
	panel.add_child(_save_box)
	_note = InspectorUi.label("")
	_note.add_theme_color_override("font_color", InspectorUi.DIM)
	panel.add_child(_note)
	_build_centre()


func _build_centre() -> void:
	_layer = CanvasLayer.new()
	_layer.name = "LabCharts"
	_layer.layer = 20
	add_child(_layer)
	var root := Control.new()
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_layer.add_child(root)
	var area := InspectorUi.panel()
	area.mouse_filter = Control.MOUSE_FILTER_STOP
	area.anchor_right = 1.0
	area.anchor_bottom = 1.0
	area.offset_left = InspectorShell.GAP * 2.0 + InspectorShell.LEFT_W
	area.offset_top = InspectorShell.TOP_H + InspectorShell.GAP
	area.offset_right = -(InspectorShell.RIGHT_W + InspectorShell.GAP * 2.0)
	area.offset_bottom = -(InspectorShell.STATUS_H + InspectorShell.GAP * 2.0)
	root.add_child(area)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 6)
	area.add_child(vb)
	_readout = InspectorUi.label("")
	_readout.autowrap_mode = TextServer.AUTOWRAP_OFF
	vb.add_child(_readout)
	_item_opt = InspectorUi.option(PackedStringArray(["all items"]), 0, func(i: int) -> void:
		_item_filter = "" if i <= 0 else _item_opt.get_item_text(i)
		_refresh_charts(true))
	_fac_opt = InspectorUi.option(PackedStringArray(["all factions"]), 0, func(i: int) -> void:
		_fac_filter = "" if i <= 0 else _fac_opt.get_item_text(i)
		_refresh_charts(true))
	vb.add_child(InspectorUi.row([_item_opt, _fac_opt]))
	var grid := GridContainer.new()
	grid.columns = 3
	grid.size_flags_vertical = Control.SIZE_EXPAND_FILL
	grid.add_theme_constant_override("h_separation", 6)
	grid.add_theme_constant_override("v_separation", 6)
	vb.add_child(grid)
	var labels := PackedStringArray()
	for m in METRICS:
		labels.append(_metric_label(m))
	for i in OVERVIEW.size():
		var cell := VBoxContainer.new()
		cell.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		cell.size_flags_vertical = Control.SIZE_EXPAND_FILL
		var idx := i
		var pick := InspectorUi.option(labels, METRICS.find(OVERVIEW[i]), func(sel: int) -> void:
			_metric[idx] = METRICS[sel]
			_refresh_charts(true))
		var chart := LabChart.new()
		cell.add_child(pick)
		cell.add_child(chart)
		grid.add_child(cell)
		_charts.append(chart)
		_pickers.append(pick)
		_metric.append(OVERVIEW[i])


func _fill_scenarios() -> void:
	var ids := LabScenario.ids()
	_scenario_opt.clear()
	for id in ids:
		_scenario_opt.add_item(id)
	var at := ids.find(scenario_id)
	if at < 0 and not ids.is_empty():
		at = 0
		scenario_id = ids[0]
	_scenario_opt.select(at)


func _read_defs() -> void:
	_defs = {}
	_control_keys = []
	var knobs: Dictionary = schema_override if not schema_override.is_empty() else (LabKnobs.schema().get("knobs", {}) as Dictionary)
	for k: Variant in knobs:
		var def := knobs[k] as Dictionary
		if def.get("control", false) as bool and _control_keys.size() < MAX_CONTROLS:
			_defs[str(k)] = def
			_control_keys.append(str(k))


func _tuning_now() -> Dictionary:
	return (LabKnobs.resolved()["tuning"] as Dictionary).duplicate()


func _control_row(key: String) -> Control:
	var def := _defs[key] as Dictionary
	var vb := VBoxContainer.new()
	vb.name = "Control_" + key
	vb.add_theme_constant_override("separation", 2)
	var title := key.trim_prefix("econ_").replace("_", " ")
	var applies := LabKnobs.applies_of(key)
	if applies == "world":
		title += "  (applies on Reset)"
	var cur: Variant = controls.get(key)
	var w: Control
	if (def.get("type", "") as String) == "bool":
		var cb := CheckBox.new()
		cb.text = title
		cb.button_pressed = cur is bool and (cur as bool)
		cb.focus_mode = Control.FOCUS_NONE
		cb.add_theme_font_size_override("font_size", InspectorUi.FONT)
		cb.add_theme_color_override("font_color", InspectorUi.TEXT)
		cb.toggled.connect(func(on: bool) -> void: _on_control(key, on))
		w = cb
		vb.add_child(cb)
	elif def.has("choices"):
		var items := PackedStringArray()
		var sel := -1
		var choices := def["choices"] as Array
		for i in choices.size():
			items.append(str(choices[i]))
			if is_equal_approx(_as_float(choices[i]), _as_float(cur)):
				sel = i
		var opt := InspectorUi.option(items, sel, func(i: int) -> void: _on_control(key, choices[i]))
		w = opt
		vb.add_child(InspectorUi.label(title))
		vb.add_child(opt)
	else:
		var sl := InspectorUi.slider(_as_float(def.get("min", 0.0)), _as_float(def.get("max", 1.0)), _as_float(def.get("step", 0.01)),
			_as_float(cur), func(v: float) -> void: _on_control(key, v))
		w = sl
		vb.add_child(InspectorUi.label(title))
		vb.add_child(sl)
	_widgets[key] = w
	return vb


## The widget of a control knob (tests drive them).
func control_widget(key: String) -> Control:
	return _widgets.get(key) as Control


func control_keys() -> Array[String]:
	return _control_keys


# --- life cycle --------------------------------------------------------------------------------------------

func enter() -> void:
	_last_us = Time.get_ticks_usec()
	if world_override != null:
		world = world_override
		seed_value = world.seed_value
		_load_controls_from(world.scenario)
		var id := str(world.scenario.get("id", scenario_id))
		if LabScenario.ids().has(id):
			scenario_id = id
			_fill_scenarios()
		if _seed_spin != null:
			_seed_spin.set_value_no_signal(seed_value)
		_after_world()
	else:
		reset()
	_entered = true


func leave() -> void:
	_close_world()
	running = false
	if _layer != null and is_instance_valid(_layer):
		_layer.queue_free()
		_layer = null


func _close_world() -> void:
	if world != null:
		world.close()
	if world_override != null:
		world_override.close()


# --- run, speed, reset -------------------------------------------------------------------------------------

func _toggle_run() -> void:
	set_running(not running)


func set_running(on: bool) -> void:
	running = on and world != null and world.error == ""
	if _run_btn != null:
		_run_btn.text = "Pause" if running else "Run"
	_win_real = 0.0
	_win_h = 0.0
	_win_ticks = 0


func set_speed(i: int) -> void:
	speed_index = clampi(i, 0, SPEEDS.size() - 1)
	_acc = 0.0
	for k in _speed_btns.size():
		_speed_btns[k].set_pressed_no_signal(k == speed_index)


func _process(_delta: float) -> void:
	var now := Time.get_ticks_usec()
	var dt := minf(float(now - _last_us) / 1.0e6, 0.25)
	_last_us = now
	advance_frame(dt)


## One frame of the page: `real_dt` real seconds (the page's own clock, not the engine's). Steps whole ticks, as many as the
## speed asks for, stopping at `STEP_BUDGET_US` of wall time (the rest is carried to the next frame, up to `BACKLOG_MAX`).
## Returns the ticks stepped. Public so tests can drive frames without a clock.
func advance_frame(real_dt: float) -> int:
	var n := 0
	if running and world != null and world.error == "":
		var game_s: float = SPEEDS[speed_index]["game_s"]
		var want := 1 << 30
		if game_s > 0.0:
			_acc += game_s * real_dt / world.tick_s
			want = floori(_acc)
			_acc -= float(want)
		var t0 := Time.get_ticks_usec()
		var h0 := world.hours()
		var end_h := _as_float(world.scenario.get("hours", 168.0))
		while n < want and Time.get_ticks_usec() - t0 < step_budget_us:
			world.step_ticks(1)
			n += 1
			if world.hours() >= end_h:
				break
		if game_s > 0.0:
			_acc = minf(_acc + float(want - n), BACKLOG_MAX)
		_win_real += real_dt
		_win_h += world.hours() - h0
		_win_ticks += n
		if world.hours() >= end_h:
			set_running(false)
			_set_note("End of the scenario (%s h)." % String.num(end_h, 0))
	if _win_real >= RATE_WINDOW_S:
		_rate_h = _win_h / _win_real
		_tps = float(_win_ticks) / _win_real
		_win_real = 0.0
		_win_h = 0.0
		_win_ticks = 0
	_update_readout()
	_refresh_charts(false)
	return n


## Game hours per real second over the last window (0 while paused).
func rate_h_per_s() -> float:
	return _rate_h if running else 0.0


func ticks_per_s() -> float:
	return _tps if running else 0.0


## Closes the world and builds a fresh one from the picked scenario, the seed and the current control values.
func reset() -> void:
	set_running(false)
	_close_world()
	world_override = null
	world = null
	var sc := _scenario_with_controls()
	if sc.has("errors"):
		_set_note("Scenario: " + "; ".join(PackedStringArray(sc["errors"] as Array)))
		_after_world()
		return
	world = LabWorld.create(sc, seed_value, SAMPLE_S)
	if world.error != "":
		_set_note("World not built: " + world.error)
	else:
		_set_note("World built (seed %d)." % seed_value)
	_acc = 0.0
	_after_world()


func _after_world() -> void:
	_rows_shown = -1
	_fill_filters()
	_refresh_charts(true)
	_update_readout()


func _resolved_scenario() -> Dictionary:
	var sc := LabScenario.resolve(scenario_id)
	return sc if not sc.has("errors") else {}


func _scenario_with_controls() -> Dictionary:
	var sc := LabScenario.resolve(scenario_id)
	if sc.has("errors"):
		return sc
	var over := sc["overrides"] as Dictionary
	var tun := over["tuning"] as Dictionary
	for key in _control_keys:
		tun[key] = controls[key]
	return sc


func _on_scenario_picked(i: int) -> void:
	scenario_id = _scenario_opt.get_item_text(i)
	_load_controls_from(_resolved_scenario())
	reset()


## Control values = the scenario's override where it has one, else the value Tuning had when the page was built.
func _load_controls_from(sc: Dictionary) -> void:
	var tun := {}
	if not sc.is_empty():
		tun = (sc["overrides"] as Dictionary).get("tuning", {}) as Dictionary
	_syncing = true
	for key in _control_keys:
		var v: Variant = tun.get(key, _base.get(key))
		if v == null and (_defs[key] as Dictionary).get("type", "") == "bool":
			v = false
		controls[key] = v
		_sync_widget(key, v)
	_syncing = false


func _sync_widget(key: String, v: Variant) -> void:
	var w := _widgets.get(key) as Control
	if w == null:
		return
	if w is HSlider:
		(w as HSlider).value = _as_float(v)
	elif w is CheckBox:
		(w as CheckBox).set_pressed_no_signal(v is bool and (v as bool))
	elif w is OptionButton:
		var def := _defs[key] as Dictionary
		var choices := def["choices"] as Array
		for i in choices.size():
			if is_equal_approx(_as_float(choices[i]), _as_float(v)):
				(w as OptionButton).select(i)


# --- knob changes ------------------------------------------------------------------------------------------

func _on_control(key: String, v: Variant) -> void:
	if _syncing:
		return
	var val: Variant = _coerce(key, v)
	controls[key] = val
	if world == null or world.error != "":
		return
	if LabKnobs.applies_of(key) == "world":
		_set_note("'%s' applies on Reset." % key)
		return
	var err := world.set_knob(key, val)
	_set_note(err if err != "" else "%s = %s" % [key, str(val)])


## An int Tuning property takes whole numbers (the slider hands floats).
func _coerce(key: String, v: Variant) -> Variant:
	var cur: Variant = _base.get(key)
	if typeof(cur) == TYPE_INT and (v is float):
		return roundi(v as float)
	return v


# --- scenario save, pin ------------------------------------------------------------------------------------

func _open_save() -> void:
	_save_box.visible = true


func _do_save() -> void:
	var err := save_scenario(_save_name.text.strip_edges())
	if err == "":
		_save_box.visible = false
		_save_name.text = ""


## Writes the current scenario with the current control values as overrides (from hour 0) as a user scenario. "" = ok.
func save_scenario(id: String) -> String:
	var sc := _scenario_with_controls()
	if sc.has("errors"):
		_set_note("Not saved: " + "; ".join(PackedStringArray(sc["errors"] as Array)))
		return "scenario"
	var seeds := (sc["seeds"] as Array).duplicate()
	var has_seed := false
	for s: Variant in seeds:
		has_seed = has_seed or roundi(_as_float(s)) == seed_value
	if not has_seed:
		seeds.append(seed_value)
	sc["id"] = id
	sc["title"] = id
	sc["description"] = "Saved from the Lab page: %s with its knob values from hour 0." % scenario_id
	sc["seeds"] = seeds
	var err := LabScenario.save_user(sc)
	_set_note("Not saved: " + err if err != "" else "Saved scenario '%s'." % id)
	if err == "":
		_fill_scenarios()
	return err


## Keeps a copy of the current curves as the one compare overlay (replaces the previous one).
func pin() -> void:
	if world == null or world.collector == null:
		return
	_pinned = {}
	for c in world.collector.columns():
		_pinned[c] = world.collector.series(c)
	_pin_text = "%s, seed %d" % [scenario_id, seed_value]
	if _pin_label != null:
		_pin_label.text = "Pinned: " + _pin_text
	_refresh_charts(true)


func unpin() -> void:
	_pinned = {}
	_pin_text = ""
	if _pin_label != null:
		_pin_label.text = "No curves pinned."
	_refresh_charts(true)


func has_pin() -> bool:
	return not _pinned.is_empty()


# --- charts ------------------------------------------------------------------------------------------------

func _fill_filters() -> void:
	var items := PackedStringArray(["all items"])
	var facs := PackedStringArray(["all factions"])
	if world != null and world.collector != null:
		for c in world.collector.columns():
			var p := c.split(".")
			if p.size() == 3 and p[0] == "item" and p[2] == "stock_ratio":
				items.append(p[1])
			elif p.size() == 3 and p[0] == "fac" and p[2] == "sites":
				facs.append(p[1])
	_item_filter = ""
	_fac_filter = ""
	if _item_opt == null:
		return
	_item_opt.clear()
	for s in items:
		_item_opt.add_item(s)
	_item_opt.select(0)
	_fac_opt.clear()
	for s in facs:
		_fac_opt.add_item(s)
	_fac_opt.select(0)


## The collector columns a metric id stands for under the current filters, with a legend name each.
func metric_columns(metric: String) -> Array[PackedStringArray]:
	var cols := PackedStringArray()
	var names := PackedStringArray()
	if world == null or world.collector == null:
		return [cols, names]
	var all := world.collector.columns()
	if not metric.contains("*"):
		if all.has(metric):
			cols.append(metric)
			names.append("live")
		return [cols, names]
	var p := metric.split(".")
	var filt := _item_filter if p[0] == "item" else _fac_filter
	for c in all:
		var q := c.split(".")
		if q.size() == 3 and q[0] == p[0] and q[2] == p[2] and (filt == "" or q[1] == filt):
			cols.append(c)
			names.append(q[1])
	return [cols, names]


func _metric_label(m: String) -> String:
	if m.contains("*"):
		var p := m.split(".")
		return "%s: %s" % [p[0], p[2].replace("_", " ")]
	return m.replace("_", " ")


func _refresh_charts(force: bool) -> void:
	if _charts.is_empty():
		return
	var rows := world.collector.rows() if world != null and world.collector != null else 0
	if not force and rows == _rows_shown:
		return
	_rows_shown = rows
	for i in _charts.size():
		var chart := _charts[i]
		var mc := metric_columns(_metric[i])
		var cols := mc[0]
		var xs := PackedFloat32Array()
		var lines: Array[PackedFloat32Array] = []
		var colours: Array[Color] = []
		if world != null and world.collector != null:
			xs = world.collector.series("t_h")
			for k in cols.size():
				lines.append(world.collector.series(cols[k]))
				colours.append(PALETTE[k % PALETTE.size()])
		var title := _metric_label(_metric[i])
		if not _pinned.is_empty():
			var px := _pinned["t_h"] as PackedFloat32Array
			if px.size() > xs.size():
				xs = px
			for k in cols.size():
				if _pinned.has(cols[k]):
					lines.append(_pinned[cols[k]] as PackedFloat32Array)
					colours.append(Color(PALETTE[k % PALETTE.size()].darkened(0.35), PIN_ALPHA))
			title += "  (+ pinned)"
		chart.set_data(xs, lines, colours)
		chart.set_labels(title, mc[1])


func _update_readout() -> void:
	if _readout == null:
		return
	if world == null or world.error != "":
		_readout.text = "No world. Press Reset.   econ ON (lab world)"
		return
	var h := world.hours()
	_readout.text = "t = %.1f h (day %d)   |   %.0f ticks/s   |   %.2f game h per real s   |   %s   |   econ ON (lab world)" % [
		h, floori(h / 24.0) + 1, ticks_per_s(), rate_h_per_s(), "running" if running else "paused"]


func readout_text() -> String:
	return _readout.text if _readout != null else ""


func charts() -> Array[LabChart]:
	return _charts


func set_metric(chart_index: int, metric: String) -> void:
	if chart_index < 0 or chart_index >= _metric.size() or not METRICS.has(metric):
		return
	_metric[chart_index] = metric
	_pickers[chart_index].select(METRICS.find(metric))
	_refresh_charts(true)


func _set_note(text: String) -> void:
	if _note != null:
		_note.text = text


static func _as_float(v: Variant) -> float:
	if v is float:
		return v as float
	if v is int:
		return float(v as int)
	if v is bool:
		return 1.0 if (v as bool) else 0.0
	return 0.0
