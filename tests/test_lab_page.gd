extends SceneTree
## Economy lab L4 (docs/plan-sandbox.md, Decision E): the inspector Lab page without Main and without a renderer. LabChart.layout,
## stepping by whole ticks (same econ_hash as a headless LabWorld), the control widgets and their knobs, `leave()` restoring
## `Tuning`, "Save as scenario" replaying to the same hash. Guards interfaces, not numbers.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_lab_page.gd

const TimingCalib := preload("res://tests/timing_calib.gd")
const SEED := 1
const SAVED_ID := "lab_page_test"

var _failed := 0


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	StartScreen.shown = true
	_run.call_deferred()


func _run() -> void:
	await process_frame
	var t0 := Time.get_ticks_msec()
	_test_chart_layout()
	_test_slider_helper()
	print("  chart, slider ", Time.get_ticks_msec() - t0, " ms")
	t0 = Time.get_ticks_msec()
	_test_stepping_and_real_controls()
	print("  stepping, real controls ", Time.get_ticks_msec() - t0, " ms")
	t0 = Time.get_ticks_msec()
	_test_widgets_save_replay()
	_test_bool_control()
	print("  widgets, save, replay ", Time.get_ticks_msec() - t0, " ms")
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _page() -> InspectorPage:
	return (load("res://src/inspector/lab/lab_page.gd") as GDScript).new() as InspectorPage


func _hash(w: LabWorld) -> String:
	return "%016x" % w.state.sim.econ.fingerprint()


func _tuning() -> Dictionary:
	return LabKnobs.resolved()["tuning"] as Dictionary


# --- chart ------------------------------------------------------------------------------------------------

func _test_chart_layout() -> void:
	var xs := PackedFloat32Array([0.0, 1.0, 2.0, 3.0])
	var line := PackedFloat32Array([0.0, 10.0, 20.0, 30.0])
	var lines: Array[PackedFloat32Array] = [line]
	var size_px := Vector2(352, 174)
	var lay := LabChart.layout(xs, lines, size_px)
	var plot := lay["plot"] as Rect2
	var pl := (lay["polylines"] as Array[PackedVector2Array])[0]
	_check("chart: x range is the data range", lay["x_min"] == 0.0 and lay["x_max"] == 3.0, str(lay))
	_check("chart: y range holds the data with air", (lay["y_min"] as float) < 0.0 and (lay["y_max"] as float) > 30.0 and (lay["y_max"] as float) < 33.0, str(lay))
	_check("chart: one point per sample", pl.size() == 4, str(pl.size()))
	_check("chart: first point on the left edge, last on the right edge", is_equal_approx(pl[0].x, plot.position.x) and is_equal_approx(pl[3].x, plot.end.x), str(pl))
	_check("chart: larger value is higher on screen", pl[3].y < pl[0].y and pl[1].y > pl[2].y, str(pl))
	_check("chart: points stay inside the plot", plot.grow(0.01).has_point(pl[0]) and plot.grow(0.01).has_point(pl[3]), str(pl))
	var yt := lay["y_ticks"] as PackedFloat32Array
	_check("chart: y ticks are round and inside the range", yt.size() >= 2 and yt[0] >= (lay["y_min"] as float) and yt[yt.size() - 1] <= (lay["y_max"] as float) and is_equal_approx(fposmod(yt[0], 10.0), 0.0), str(yt))
	var xt := lay["x_ticks"] as PackedFloat32Array
	_check("chart: x ticks inside the range", xt.size() >= 2 and xt[0] >= 0.0 and xt[xt.size() - 1] <= 3.0, str(xt))
	_check("chart: same input, same layout", LabChart.layout(xs, lines, size_px) == lay)
	# empty, flat, NaN, shorter line, thinning
	var empty := LabChart.layout(PackedFloat32Array(), [] as Array[PackedFloat32Array], size_px)
	_check("chart: empty data gives a 0..1 plot and no polyline", empty["x_max"] == 1.0 and (empty["polylines"] as Array).is_empty())
	var flat_l: Array[PackedFloat32Array] = [PackedFloat32Array([2.0, 2.0, 2.0])]
	var flat := LabChart.layout(PackedFloat32Array([0.0, 1.0, 2.0]), flat_l, size_px)
	_check("chart: a flat line gets a window around its value", (flat["y_min"] as float) < 2.0 and (flat["y_max"] as float) > 2.0, str(flat))
	var nan_l: Array[PackedFloat32Array] = [PackedFloat32Array([1.0, NAN, 3.0])]
	var nl := LabChart.layout(PackedFloat32Array([0.0, 1.0, 2.0]), nan_l, size_px)
	_check("chart: NaN does not poison the range", not is_nan(nl["y_min"] as float) and (nl["y_max"] as float) >= 3.0, str(nl))
	var two: Array[PackedFloat32Array] = [line, PackedFloat32Array([5.0, 6.0])]
	var tl := LabChart.layout(xs, two, size_px)
	_check("chart: a shorter line uses the first xs", (tl["polylines"] as Array[PackedVector2Array])[1].size() == 2)
	var big_xs := PackedFloat32Array()
	var big_y := PackedFloat32Array()
	for i in 5000:
		big_xs.append(float(i))
		big_y.append(float(i % 7))
	var big: Array[PackedFloat32Array] = [big_y]
	var bl := LabChart.layout(big_xs, big, size_px)
	var bp := (bl["polylines"] as Array[PackedVector2Array])[0]
	_check("chart: a long line is thinned to about the plot width, last point kept", bp.size() <= int(plot.size.x) + 2 and bp.size() > 50 and is_equal_approx(bp[bp.size() - 1].x, plot.end.x), str(bp.size()))
	var chart := LabChart.new()
	chart.size = size_px
	chart.set_data(xs, lines, [Color.WHITE] as Array[Color])
	_check("chart: set_data fills the stored layout", (chart.current_layout()["polylines"] as Array).size() == 1)
	chart.free()


func _test_slider_helper() -> void:
	var got: Array = []
	var s := InspectorUi.slider(0.0, 0.1, 0.001, 0.02, func(v: float) -> void: got.append(v))
	root.add_child(s)
	var l := s.get_node("ValueLabel") as Label
	_check("slider: focus none, range, label shows the value with the step's decimals", s.focus_mode == Control.FOCUS_NONE and s.max_value == 0.1 and l.text == "0.020", l.text)
	s.value = 0.05
	_check("slider: callback and label follow", got == [0.05] and l.text == "0.050", "%s %s" % [str(got), l.text])
	s.free()


# --- stepping and the real controls ----------------------------------------------------------------------------

func _test_stepping_and_real_controls() -> void:
	var before := _tuning()
	var enabled0 := Tuning.g().econ_enabled
	var sc := LabScenario.resolve("baseline")
	var w1 := LabWorld.create(sc, SEED)
	_check("page: world built", w1.error == "", w1.error)
	var page := _page()
	page.set("world_override", w1)
	var panel := VBoxContainer.new()
	root.add_child(panel)   # Range emits value_changed only inside the tree
	page.build_ui(panel)
	page.enter()
	_check("page: uses the override world", page.get("world") == w1)
	_check("page: no more than 8 controls, the two control knobs of knobs.json are there", (page.call("control_keys") as Array[String]).size() <= 8 \
		and (page.call("control_keys") as Array[String]).has("econ_need_h") and (page.call("control_keys") as Array[String]).has("econ_risk_base"))
	_check("page: six charts", (page.call("charts") as Array).size() == 6)
	# Run, speed 1 h/s, N frames: whole ticks, independent of Engine.time_scale and the tree pause
	var tick_s := w1.tick_s
	page.call("set_speed", 1)
	page.call("set_running", true)
	page.set("step_budget_us", 1 << 40)   # count ticks, not the machine's speed; the budget path is checked under "max" below
	Engine.time_scale = 5.0
	paused = true
	var ticks := 0
	for f in 120:
		ticks += page.call("advance_frame", 1.0 / 60.0) as int
	Engine.time_scale = 1.0
	paused = false
	page.set("step_budget_us", page.get("STEP_BUDGET_US"))
	_check("step: 120 frames of 1/60 s at 1 h/s are about 720 whole ticks", ticks >= 715 and ticks <= 721, str(ticks))
	_check("step: the world advanced by exactly those ticks", is_equal_approx(w1.t, float(ticks) * tick_s), "%s vs %d" % [str(w1.t), ticks])
	_check("step: the collector sampled (every 600 s)", w1.collector.rows() >= 2, str(w1.collector.rows()))
	var w2 := LabWorld.create(sc, SEED)
	w2.step_ticks(ticks)
	_check("step: econ_hash equals a headless LabWorld at the same game time", _hash(w1) == _hash(w2), "%s vs %s" % [_hash(w1), _hash(w2)])
	w2.close()
	# Max: stops at the frame budget
	page.call("set_speed", 2)
	var t0 := Time.get_ticks_usec()
	var n := page.call("advance_frame", 1.0 / 60.0) as int
	var ms := float(Time.get_ticks_usec() - t0) / 1000.0
	_check("max: at least one tick, stops near the 10 ms budget", n >= 1 and ms < TimingCalib.limit(60.0), "%d ticks in %.1f ms" % [n, ms])
	print("  max speed: %d ticks in %.1f ms" % [n, ms])
	page.call("set_running", false)
	var t_paused := w1.t
	page.call("advance_frame", 1.0)
	_check("pause: no tick while paused", w1.t == t_paused)
	_check("readout: names the lab world", (page.call("readout_text") as String).contains("econ ON (lab world)"))
	# the real controls
	var risk := page.call("control_widget", "econ_risk_base") as HSlider
	var need := page.call("control_widget", "econ_need_h") as HSlider
	_check("controls: sliders with focus none", risk != null and need != null and risk.focus_mode == Control.FOCUS_NONE and need.focus_mode == Control.FOCUS_NONE)
	risk.value = 0.03
	need.value = 18.0
	_check("controls: a slider sets its knob in Tuning", is_equal_approx(Tuning.g().econ_risk_base, 0.03) and is_equal_approx(Tuning.g().econ_need_h, 18.0), "%s %s" % [str(Tuning.g().econ_risk_base), str(Tuning.g().econ_need_h)])
	_check("controls: the page remembers the values", is_equal_approx((page.get("controls") as Dictionary)["econ_risk_base"] as float, 0.03))
	var w_before := _hash(w1)
	page.call("set_running", true)
	page.call("set_speed", 1)
	page.call("advance_frame", 1.0 / 60.0)
	page.call("set_running", false)
	_check("controls: the world still steps after a knob change", _hash(w1) != w_before)
	# pin
	page.call("pin")
	_check("pin: one overlay is kept", page.call("has_pin") as bool)
	page.call("unpin")
	_check("pin: unpin clears it", not (page.call("has_pin") as bool))
	page.call("leave")
	var after := _tuning()
	_check("leave: Tuning is exactly as before", after == before and Tuning.g().econ_enabled == enabled0, "enabled %s" % str(Tuning.g().econ_enabled))
	page.free()
	panel.free()


# --- widgets, save, replay -------------------------------------------------------------------------------------

func _test_widgets_save_replay() -> void:
	var before := _tuning()
	var schema := {
		"econ_risk_base": {"min": 0.0, "max": 0.1, "step": 0.001, "applies": "live", "control": true},
		"econ_margin": {"min": 1.0, "max": 1.6, "step": 0.01, "applies": "world", "control": true},
		"econ_stride": {"choices": [6, 12, 24, 48], "applies": "live", "control": true}}
	var page := _page()
	page.set("schema_override", schema)
	var panel := VBoxContainer.new()
	root.add_child(panel)   # Range emits value_changed only inside the tree
	page.build_ui(panel)
	page.enter()
	var w := page.get("world") as LabWorld
	_check("page: enter builds its own world (econ forced on)", w != null and w.error == "" and Tuning.g().econ_enabled, "world %s" % str(w))
	var opt := page.call("control_widget", "econ_stride") as OptionButton
	_check("option: an OptionButton with focus none, selection = current value", opt != null and opt.focus_mode == Control.FOCUS_NONE and opt.item_count == 4 and opt.selected == [6, 12, 24, 48].find(Tuning.g().econ_stride), str(opt.selected if opt != null else -1))
	opt.select(1)
	opt.item_selected.emit(1)
	_check("option: picking sets the knob", Tuning.g().econ_stride == 12 and (page.get("controls") as Dictionary)["econ_stride"] == 12, str(Tuning.g().econ_stride))
	var margin := page.call("control_widget", "econ_margin") as HSlider
	var margin0 := Tuning.g().econ_margin
	margin.value = 1.2
	_check("world knob: stored, not applied before Reset", Tuning.g().econ_margin == margin0 and is_equal_approx((page.get("controls") as Dictionary)["econ_margin"] as float, 1.2), str(Tuning.g().econ_margin))
	(page.call("control_widget", "econ_risk_base") as HSlider).value = 0.03
	page.call("reset")
	var w_b := page.get("world") as LabWorld
	_check("reset: a new world, the world knob applies now", w_b != w and w_b.error == "" and is_equal_approx(Tuning.g().econ_margin, 1.2) and is_equal_approx(Tuning.g().econ_risk_base, 0.03), "margin %s" % str(Tuning.g().econ_margin))
	# controls set before Run: run, save, replay
	page.call("set_speed", 1)
	page.call("set_running", true)
	var ticks := 0
	for f in 60:
		ticks += page.call("advance_frame", 1.0 / 60.0) as int
	page.call("set_running", false)
	var h_page := _hash(w_b)
	_check("save: a bad id is refused", (page.call("save_scenario", "Bad Id") as String) != "")
	var err := page.call("save_scenario", SAVED_ID) as String
	_check("save: the scenario is written", err == "", err)
	var raw := LabScenario.load_raw(SAVED_ID)
	_check("save: LabScenario.validate accepts it", not raw.is_empty() and LabScenario.validate(raw).is_empty(), str(LabScenario.validate(raw)))
	var ov := (raw.get("overrides", {}) as Dictionary).get("tuning", {}) as Dictionary
	_check("save: the control values are the overrides", is_equal_approx(ov.get("econ_risk_base", -1.0) as float, 0.03) and is_equal_approx(ov.get("econ_margin", -1.0) as float, 1.2) and ov.get("econ_stride", -1) == 12, str(ov))
	var sc := LabScenario.resolve(SAVED_ID)
	_check("save: it resolves", not sc.has("errors"), str(sc.get("errors", [])))
	var w_r := LabWorld.create(sc, SEED)
	_check("replay: the saved scenario builds a world", w_r.error == "", w_r.error)
	w_r.step_ticks(ticks)
	_check("replay: same econ_hash as the page's world after the same ticks", _hash(w_r) == h_page, "%s vs %s" % [_hash(w_r), h_page])
	w_r.close()
	DirAccess.remove_absolute(LabScenario.USER_DIR + SAVED_ID + ".json")
	page.call("leave")
	_check("leave: Tuning is exactly as before (widgets page)", _tuning() == before)
	page.free()
	panel.free()


func _test_bool_control() -> void:
	var page := _page()
	page.set("schema_override", {"econ_flag": {"type": "bool", "applies": "live", "control": true}})
	var panel := VBoxContainer.new()
	root.add_child(panel)   # Range emits value_changed only inside the tree
	page.build_ui(panel)
	page.set("world_override", LabWorld.create(LabScenario.resolve("baseline"), SEED))
	page.enter()
	var cb := page.call("control_widget", "econ_flag") as CheckBox
	_check("check box: a CheckBox with focus none", cb != null and cb.focus_mode == Control.FOCUS_NONE and not cb.button_pressed)
	cb.button_pressed = true
	_check("check box: toggling is remembered as a bool", (page.get("controls") as Dictionary).get("econ_flag") == true, str(page.get("controls")))
	page.call("leave")
	page.free()
	panel.free()
