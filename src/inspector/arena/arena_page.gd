extends InspectorPage
## Arena page of the inspector (docs/plan-day-inspector.md, package I3): two sides fight on the stage. LIVE = both sides
## flown by NpcPilot (ArenaFight), BALANCE CELL = the gate's reference fight, deterministic (ArenaBench). The page only
## sets things up and shows numbers; the fight nodes are pausable children and run from their own _physics_process, so
## pause, step and the speed buttons of the inspector apply to them. The page itself runs in real time (UI only).

const BATCH_N := 5
const HISTORY_MAX := 10
const UI_INTERVAL := 0.1
const SIDE_COL := {"a": Color(0.5, 0.82, 1.0), "b": Color(1.0, 0.66, 0.4)}
const ERR_COL := Color(1.0, 0.4, 0.38)
const NOTE_VARIES := "Same ships and positions. The fight itself varies a little from run to run."
const NOTE_PLAYER := "Your ship is flown by the autopilot here; you fly differently."
const NOTE_SPEED := "Run 5 times takes a while at 1x. Set the speed to 8x or 16x first."
const NOTE_STEP := "Above 1x the engine simulates larger time steps, so a fight can end differently than at 1x."
const NOTE_BENCH := "Reference ships as in the balance gate: frozen, no autopilot, the attacker fires at a target 300 m away. One seed is one sample; the gate's number is the median of 5 seeds (Run 5 times). Balance cells run at 1x: at other speeds the engine scales the time step and the numbers would not match the gate."
const NOTE_SCALED := "The speed was not 1x during this run, so the time is not comparable with the gate. Run it again at 1x."
const FOLLOW_DIR := Vector3(0.9, 0.35, 0.25)

var _mode := ArenaSetup.MODE_LIVE
var _live_setup: Dictionary = {}
var _bench_setup: Dictionary = {}
var _setup: Dictionary = {}
var _last_setup: Dictionary = {}
var _history: Array = []
var _bench_state: Dictionary = {}   # preset id -> {"ttk", "state"}
var _follow := true

var _fight: ArenaFight
var _bench: ArenaBench
var _gen := 0
var _active := false
var _result: Dictionary = {}
var _batch: Array[Dictionary] = []
var _batch_total := 1
var _batch_index := 0
var _batch_done := false
var _totals := {"a": 0, "b": 0}
var _cam_last := Vector3.ZERO
var _cam_basis := Basis.IDENTITY
var _cam_set := false
var _ui_acc := 0.0

var _fac_ids: Array[String] = []
var _fac_names := PackedStringArray()
var _station_ids: Array[String] = []
var _presets: Array[Dictionary] = []
var _preset_btns: Dictionary = {}

var _mode_live: Button
var _mode_bench: Button
var _live_box: VBoxContainer
var _bench_box: VBoxContainer
var _bench_title: Label
var _bench_window: Label
var _side_w := {"a": {}, "b": {}}
var _station_opt: OptionButton
var _dist_spin: SpinBox
var _dist_row: Control
var _limit_spin: SpinBox
var _seed_spin: SpinBox
var _btn_start: Button
var _btn_rerun: Button
var _btn_new_seed: Button
var _btn_five: Button
var _btn_stop: Button
var _err: Label
var _note_live: VBoxContainer
var _follow_chk: CheckButton
var _readout: RichTextLabel
var _readout_sig := ""
var _preset_box: VBoxContainer
var _setup_body: VBoxContainer
var _hist_box: VBoxContainer


# --- InspectorPage -------------------------------------------------------------------------------------------

func build_ui(panel: VBoxContainer) -> void:
	_load_state()
	_fac_ids.clear()
	_fac_names = PackedStringArray()
	for d in Factions.all():
		_fac_ids.append(d.id)
		_fac_names.append(d.display_name)
	panel.add_child(InspectorUi.heading("Arena"))
	var grp := ButtonGroup.new()
	_mode_live = InspectorUi.button("Live fight", _set_mode.bind(ArenaSetup.MODE_LIVE))
	_mode_bench = InspectorUi.button("Balance cell", _set_mode.bind(ArenaSetup.MODE_BENCH))
	for bb: Button in [_mode_live, _mode_bench]:
		bb.toggle_mode = true
		bb.button_group = grp
	_mode_live.button_pressed = _mode == ArenaSetup.MODE_LIVE
	_mode_bench.button_pressed = _mode == ArenaSetup.MODE_BENCH
	panel.add_child(InspectorUi.row([_mode_live, _mode_bench]))

	_btn_start = InspectorUi.button("Start", _on_start)
	_btn_rerun = InspectorUi.button("Rerun same setup", rerun_same_setup)
	panel.add_child(InspectorUi.row([_btn_start, _btn_rerun]))
	_btn_new_seed = InspectorUi.button("New seed", _on_new_seed)
	_btn_five = InspectorUi.button("Run 5 times", run_five)
	_btn_stop = InspectorUi.button("Stop", stop_fight)
	panel.add_child(InspectorUi.row([_btn_new_seed, _btn_five, _btn_stop]))
	_err = InspectorUi.label("")
	_err.add_theme_color_override("font_color", ERR_COL)
	_err.visible = false
	panel.add_child(_err)
	_follow_chk = InspectorUi.toggle("Camera follows the fight", _follow, _on_follow)
	panel.add_child(_follow_chk)

	var rp := InspectorUi.panel()
	_readout = RichTextLabel.new()
	_readout.bbcode_enabled = true
	_readout.fit_content = true
	_readout.scroll_active = false
	_readout.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_readout.add_theme_font_size_override("normal_font_size", InspectorUi.FONT)
	_readout.add_theme_font_size_override("bold_font_size", InspectorUi.FONT)
	_readout.add_theme_color_override("default_color", InspectorUi.TEXT)
	rp.add_child(_readout)
	panel.add_child(rp)

	_note_live = VBoxContainer.new()
	_note_live.add_theme_constant_override("separation", 4)
	for t: String in [NOTE_VARIES, NOTE_PLAYER, NOTE_SPEED, NOTE_STEP]:
		var l := InspectorUi.label(t)
		l.add_theme_color_override("font_color", InspectorUi.DIM)
		_note_live.add_child(l)
	panel.add_child(_note_live)

	_preset_box = _section(panel, "Presets (click to load and start)", true)
	_setup_body = _section(panel, "Setup", true)
	_build_setup(_setup_body)
	_hist_box = _section(panel, "History (last %d)" % HISTORY_MAX, true)
	_build_presets()
	_build_history()
	_sync_ui()


func enter() -> void:
	_sync_ui()
	ctx.say("Arena: pick a preset or set up a fight and press Start.")


func leave() -> void:
	_gen += 1
	_active = false
	_free_nodes()
	_save()
	if ctx != null and ctx.stage != null and is_instance_valid(ctx.stage):
		ctx.stage.clear()


func info_rows(body: VoxelBody) -> Array[PackedStringArray]:
	var out: Array[PackedStringArray] = []
	if _fight == null or not is_instance_valid(_fight):
		return out
	var e := _fight.entry_of_body(body)
	if e.is_empty():
		return out
	var k := e["side"] as String
	out.append(PackedStringArray(["Side", "%s (%s)" % [k.to_upper(), _fac_name_of(_last_setup, k)]]))
	out.append(PackedStringArray(["Kills", str(e["kills"] as int)]))
	out.append(PackedStringArray(["Damage dealt", "%d" % roundi(e["dealt"] as float)]))
	if e["alive"] as bool:
		out.append(PackedStringArray(["Time alive", "%.1f s (still fighting)" % _fight.clock_s]))
	else:
		out.append(PackedStringArray(["Time alive", "%.1f s (died)" % (e["t_death"] as float)]))
	return out


# --- public API (buttons, tests, the look script) -----------------------------------------------------------

func start_preset(id: String) -> void:
	var p := ArenaPresets.by_id(id)
	if p.is_empty():
		return
	var s := (p["setup"] as Dictionary).duplicate(true)
	if (s["mode"] as String) != _mode:
		_set_mode(s["mode"] as String)
	_setup = s
	_store_setup()
	_sync_ui()
	start_setup(s)


func start_setup(setup: Dictionary, batch := false) -> void:
	var err := ArenaSetup.validate(setup)
	if err != "" or (ArenaSetup.is_bench(setup) and ArenaPresets.unavailable()):
		_show_error(err if err != "" else "Balance presets unavailable.")
		return
	_cancel()
	_gen += 1
	var gen := _gen
	_active = true
	_last_setup = setup.duplicate(true)
	_result = {}
	_batch.clear()
	_batch_done = false
	_batch_total = BATCH_N if batch else 1
	_batch_index = 0
	_totals = {"a": 0, "b": 0}
	_show_error("")
	if ArenaSetup.is_bench(setup):
		if ctx.shell != null and is_instance_valid(ctx.shell):
			ctx.shell.set_speed(1.0)
	else:
		_toggles_on()
	await _run_all(setup, gen)


func rerun_same_setup() -> void:
	if _last_setup.is_empty():
		return
	start_setup(_last_setup, _batch_total > 1)


func run_five() -> void:
	start_setup(_setup, true)


func stop_fight() -> void:
	if _fight != null and is_instance_valid(_fight):
		_fight.abort()
	if _bench != null and is_instance_valid(_bench):
		_bench.abort()


func current_fight() -> ArenaFight:
	return _fight if _fight != null and is_instance_valid(_fight) else null


func current_bench() -> ArenaBench:
	return _bench if _bench != null and is_instance_valid(_bench) else null


func is_active() -> bool:
	return _active


func batch_finished() -> bool:
	return _batch_done


## Folds the Presets and Setup sections (the look script shows the history this way).
func show_sections(presets: bool, setup: bool) -> void:
	_preset_box.visible = presets
	_setup_body.visible = setup


func history_size() -> int:
	return _history.size()


func set_follow(on: bool) -> void:
	_follow = on
	if _follow_chk != null:
		_follow_chk.set_pressed_no_signal(on)
	_cam_set = false


## The readout as plain text (what the panel shows).
func readout_text() -> String:
	var parts := PackedStringArray()
	for l in _readout_lines():
		parts.append(l["t"] as String)
	return "\n".join(parts)


# --- running -------------------------------------------------------------------------------------------------

func _cancel() -> void:
	_gen += 1
	_active = false
	stop_fight()
	_free_nodes()


func _free_nodes() -> void:
	if _fight != null and is_instance_valid(_fight):
		_fight.queue_free()
	if _bench != null and is_instance_valid(_bench):
		_bench.queue_free()
	_fight = null
	_bench = null


func _run_all(setup: Dictionary, gen: int) -> void:
	var base := setup["seed"] as int
	var bench := ArenaSetup.is_bench(setup)
	for i in _batch_total:
		var s := setup.duplicate(true)
		s["seed"] = base + i
		_batch_index = i
		var r := await _run_once(s, gen)
		if gen != _gen:
			return
		var stopped := (r.get("aborted", false) as bool) or (r.get("reason", "") as String) == "stopped"
		if _batch_total == 1:
			_result = r
			_active = false
			_finish_single(setup, r, stopped, bench)
			return
		if stopped:
			_batch.append(r)
			_active = false
			_batch_done = true
			_push_history(setup, "Stopped after %d of %d runs" % [_batch.size() - 1, BATCH_N], true)
			return
		_batch.append(r)
	_active = false
	_batch_done = true
	_finish_batch(setup, bench)


func _run_once(s: Dictionary, gen: int) -> Dictionary:
	var host := ArenaHost.on_stage(ctx.stage)
	if ArenaSetup.is_bench(s):
		var b := ArenaBench.new()
		b.name = "Bench"
		add_child(b)
		_bench = b
		_fight = null
		_frame_bench()
		return await b.run(host, s, s["seed"] as int)
	var f := ArenaFight.new()
	f.name = "Fight"
	add_child(f)
	_fight = f
	_bench = null
	f.built.connect(_on_built.bind(f, gen), CONNECT_ONE_SHOT)
	var r := await f.run(host, s)
	if gen == _gen:
		_totals = {"a": f.total_count("a"), "b": f.total_count("b")}
	return r


func _on_built(f: ArenaFight, gen: int) -> void:
	if gen != _gen or f != _fight:
		return
	_toggles_on()
	_cam_set = false
	_place_camera(0.0, true)


func _toggles_on() -> void:
	if ctx.shell != null and is_instance_valid(ctx.shell):
		ctx.shell.set_toggle("targets", true)
		ctx.shell.set_toggle("labels", true)


func _frame_bench() -> void:
	var eye := Vector3(300, 90, -150)
	ctx.cam.look_from(eye, Vector3(0, 0, -150))
	_cam_last = ctx.cam.global_position
	_cam_set = false
	_toggles_on()


func _place_camera(delta: float, snap: bool) -> void:
	var f := _fight
	if f == null or not is_instance_valid(f):
		return
	var fp := f.focus_point()
	var at := fp["at"] as Vector3
	var dist := clampf((fp["radius"] as float) * 1.3 + 90.0, 140.0, 1800.0)
	var want := at + FOLLOW_DIR.normalized() * dist
	var eye := want if (snap or not _cam_set) else _cam_last.lerp(want, 1.0 - exp(-2.0 * delta))
	ctx.cam.look_from(eye, at)
	_cam_last = ctx.cam.global_position
	_cam_basis = ctx.cam.global_basis
	_cam_set = true


func _follow_camera(delta: float) -> void:
	if not _follow or _fight == null or not is_instance_valid(_fight) or not _fight.running:
		return
	var cam := ctx.cam
	if _cam_set and (cam.mode == InspectorCam.Mode.ORBIT or cam.global_position.distance_to(_cam_last) > 1.0 \
			or not cam.global_basis.is_equal_approx(_cam_basis)):
		set_follow(false)   # the user took the camera
		return
	_place_camera(delta, false)


func _finish_single(setup: Dictionary, r: Dictionary, stopped: bool, bench: bool) -> void:
	var outcome := ""
	if bench:
		var ttk := r["ttk"] as float
		if stopped:
			outcome = "Stopped"
		elif r.get("scaled", false) as bool:
			outcome = "Speed not 1x, not comparable"
		else:
			var v := ArenaPresets.verdict(setup, ttk)
			outcome = ("%.1f s, " % ttk if ttk >= 0.0 else "not broken, ") + (v["text"] as String).split(" (")[0].to_lower()
			_remember_bench(setup, ttk, v["state"] as String)
	else:
		outcome = _live_outcome(r)
	_push_history(setup, outcome, false)


func _finish_batch(setup: Dictionary, bench: bool) -> void:
	var outcome := ""
	if bench and _any_scaled():
		outcome = "Speed not 1x, not comparable"
	elif bench:
		var med := ArenaBench.median(_batch, _batch[0]["limit_s"] as float)
		var v := ArenaPresets.verdict(setup, med)
		_remember_bench(setup, med, v["state"] as String)
		outcome = "Median of 5: %s, %s" % ["%.1f s" % med if med >= 0.0 else "not broken", (v["text"] as String).split(" (")[0].to_lower()]
	else:
		var w := _wins()
		outcome = "5 runs: A %d, B %d, no result %d" % [w[0], w[1], w[2]]
	_push_history(setup, outcome, true)


func _any_scaled() -> bool:
	for r in _batch:
		if r.get("scaled", false) as bool:
			return true
	return false


func _live_outcome(r: Dictionary) -> String:
	match r["winner"] as String:
		"a":
			return "A wins in %.0f s" % (r["end_s"] as float)
		"b":
			return "B wins in %.0f s" % (r["end_s"] as float)
		"draw":
			return "Draw at %.0f s" % (r["end_s"] as float)
	return "Stopped at %.0f s" % (r["end_s"] as float) if (r["reason"] as String) == "stopped" else "Time out"


func _wins() -> Array[int]:
	var a := 0
	var b := 0
	var none := 0
	for r in _batch:
		match r.get("winner", "none") as String:
			"a":
				a += 1
			"b":
				b += 1
			_:
				none += 1
	return [a, b, none]


func _remember_bench(setup: Dictionary, ttk: float, state: String) -> void:
	var id := _preset_id_of(setup)
	if id == "":
		return
	_bench_state[id] = {"ttk": ttk, "state": state}
	_tint_preset(id)
	_save()


func _preset_id_of(setup: Dictionary) -> String:
	if not ArenaSetup.is_bench(setup):
		return ""
	var a := setup["a"] as Dictionary
	var b := setup["b"] as Dictionary
	for p in ArenaPresets.bench_presets():
		var ps := p["setup"] as Dictionary
		var pa := ps["a"] as Dictionary
		var pb := ps["b"] as Dictionary
		if pa["faction"] == a["faction"] and pa["class"] == a["class"] and pb["faction"] == b["faction"] and pb["class"] == b["class"]:
			return p["id"] as String
	return ""


# --- readout ------------------------------------------------------------------------------------------------

func _ln(out: Array[Dictionary], text: String, col := InspectorUi.TEXT) -> void:
	out.append({"t": text, "c": col})


func _readout_lines() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if _last_setup.is_empty():
		_ln(out, "Nothing running. Pick a preset or press Start.", InspectorUi.DIM)
		return out
	if ArenaSetup.is_bench(_last_setup):
		_bench_lines(out)
	else:
		_live_lines(out)
	if _batch_done and _batch_total > 1:
		_ln(out, "")
		_batch_lines(out)
	return out


func _run_tag() -> String:
	return "   (run %d of %d, seed %d)" % [_batch_index + 1, _batch_total, (_last_setup["seed"] as int) + _batch_index] if _batch_total > 1 else ""


func _live_lines(out: Array[Dictionary]) -> void:
	var f := _fight
	if f == null or not is_instance_valid(f):
		_ln(out, "Building the fight ...", InspectorUi.DIM)
		return
	var snap := f.snapshot()
	_ln(out, "Clock %.1f s of %d s%s" % [snap["clock"] as float, roundi(f.limit_s), _run_tag()], InspectorUi.ACCENT)
	for k: String in ["a", "b"]:
		var d := snap[k] as Dictionary
		_ln(out, "Side %s: %s" % [k.to_upper(), _side_title(_last_setup, k)], SIDE_COL[k] as Color)
		var sh := d["shield"] as float
		var line := "  ships alive %d/%d, hull %d %%, shield %s" % [d["alive"] as int, d["total"] as int, roundi((d["hull"] as float) * 100.0), "%d %%" % roundi(sh * 100.0) if sh >= 0.0 else "none"]
		if d.has("station"):
			line += ", station %d %%" % roundi((d["station"] as float) * 100.0)
		_ln(out, line)
		_ln(out, "  damage dealt %d, kills %d" % [roundi(d["damage"] as float), d["kills"] as int])
	if f.running:
		_ln(out, "")
		_ln(out, "Who targets whom", InspectorUi.ACCENT)
		var lines := f.target_lines()
		for i in mini(lines.size(), 14):
			_ln(out, "  " + lines[i])
		if lines.size() > 14:
			_ln(out, "  ... and %d more" % (lines.size() - 14), InspectorUi.DIM)
	if f.done:
		_ln(out, "")
		_result_lines(out, f.result)


func _result_lines(out: Array[Dictionary], r: Dictionary) -> void:
	var secs := r["end_s"] as float
	var win := r["winner"] as String
	var reason := r["reason"] as String
	var st := _last_setup.get("at_station", "") as String
	var head := ""
	var col := InspectorUi.TEXT
	match win:
		"a", "b":
			var o := "b" if win == "a" else "a"
			head = "Result: Side %s wins, all of side %s destroyed%s, after %.1f s." % [win.to_upper(), o.to_upper(), " and the station down" if (win == "a" and st != "") else "", secs]
			col = SIDE_COL[win] as Color
		"draw":
			head = "Result: draw, both sides wiped out at %.1f s." % secs
		_:
			head = "Result: stopped at %.1f s." % secs if reason == "stopped" else "Result: no winner, %s after %.1f s." % [reason, secs]
			col = InspectorUi.DIM
	_ln(out, head, col)
	var deaths := r["deaths"] as Array
	if not deaths.is_empty():
		_ln(out, "Deaths", InspectorUi.ACCENT)
		for i in mini(deaths.size(), 12):
			var d := deaths[i] as Dictionary
			var by := d["by"] as String
			_ln(out, "  %s at %.1f s (%s)" % [d["ship"] as String, d["t"] as float, "by side " + by.to_upper() if by in ["a", "b"] else "cause unknown"])
		if deaths.size() > 12:
			_ln(out, "  ... and %d more" % (deaths.size() - 12), InspectorUi.DIM)
	var ttk := r["ttk"] as Dictionary
	var ta := ttk["a"] as float
	var tb := ttk["b"] as float
	_ln(out, "Time to kill: side A wiped out side B in %s; side B wiped out side A in %s." % ["%.1f s" % ta if ta >= 0.0 else "never", "%.1f s" % tb if tb >= 0.0 else "never"])
	var dm := r["damage"] as Dictionary
	_ln(out, "Damage: A %d, B %d%s." % [roundi(dm["a"] as float), roundi(dm["b"] as float), ", not attributed %d" % roundi(dm["unknown"] as float) if (dm["unknown"] as float) >= 1.0 else ""], InspectorUi.DIM)


func _bench_lines(out: Array[Dictionary]) -> void:
	var s := _last_setup
	_ln(out, "Balance cell: %s" % ArenaSetup.describe(s), InspectorUi.ACCENT)
	var w := ArenaPresets.window_of(s)
	_ln(out, "Window: " + ArenaPresets.fmt_window(w))
	var b := _bench
	if b != null and is_instance_valid(b) and b.running:
		_ln(out, "Clock %.1f s of %d s%s" % [b.clock(), roundi(b.limit_s), _run_tag()], InspectorUi.ACCENT)
		return
	if _batch_total == 1 and not _result.is_empty():
		var ttk := _result["ttk"] as float
		if _result["aborted"] as bool:
			_ln(out, "Stopped.", InspectorUi.DIM)
			return
		if _result.get("scaled", false) as bool:
			_ln(out, NOTE_SCALED, ArenaPresets.verdict_colour("gap"))
			return
		var v := ArenaPresets.verdict(s, ttk)
		_ln(out, "Time to kill: %s (seed %d, limit %d s)" % ["%.2f s" % ttk if ttk >= 0.0 else "not broken", _result["seed"] as int, roundi(_result["limit_s"] as float)])
		_ln(out, "Target hull left %d %%" % roundi((_result["hull"] as float) * 100.0), InspectorUi.DIM)
		_ln(out, v["text"] as String, ArenaPresets.verdict_colour(v["state"] as String))
		_ln(out, "One seed is one sample. Run 5 times gives the median the gate uses.", InspectorUi.DIM)
	elif _active:
		_ln(out, "Building the cell ...", InspectorUi.DIM)


func _batch_lines(out: Array[Dictionary]) -> void:
	var s := _last_setup
	var base := s["seed"] as int
	var n := _batch.size()
	if ArenaSetup.is_bench(s):
		if _any_scaled():
			_ln(out, "Run 5 times: median of seeds %d to %d" % [base, base + n - 1], InspectorUi.ACCENT)
			_ln(out, NOTE_SCALED, ArenaPresets.verdict_colour("gap"))
			return
		var lim := _batch[0]["limit_s"] as float
		var med := ArenaBench.median(_batch, lim)
		var v := ArenaPresets.verdict(s, med)
		var ts := PackedStringArray()
		for r in _batch:
			ts.append("%.2f" % (r["ttk"] as float) if (r["ttk"] as float) >= 0.0 else "miss")
		_ln(out, "Run 5 times: median of seeds %d to %d" % [base, base + n - 1], InspectorUi.ACCENT)
		_ln(out, "Median time to kill: %s" % ("%.2f s" % med if med >= 0.0 else "not broken"))
		_ln(out, v["text"] as String, ArenaPresets.verdict_colour(v["state"] as String))
		_ln(out, "Runs: " + ", ".join(ts), InspectorUi.DIM)
		return
	var w := _wins()
	_ln(out, "Run 5 times: seeds %d to %d, same setup" % [base, base + n - 1], InspectorUi.ACCENT)
	_ln(out, "Wins: side A %d, side B %d, no result %d" % [w[0], w[1], w[2]])
	var ends: Array[float] = []
	var da: Array[float] = []
	var db: Array[float] = []
	for r in _batch:
		if (r["winner"] as String) in ["a", "b", "draw"]:
			ends.append(r["end_s"] as float)
		var sv := r["survivors"] as Dictionary
		da.append(float((_totals["a"] as int) - (sv["a"] as int)))
		db.append(float((_totals["b"] as int) - (sv["b"] as int)))
	_ln(out, "Median end time %s. Median ships lost: side A %s, side B %s." % [_med_text(ends, " s"), _med_text(da, ""), _med_text(db, "")])
	for i in n:
		var r := _batch[i]
		_ln(out, "  seed %d: %s" % [base + i, _live_outcome(r)], InspectorUi.DIM)


func _med_text(vals: Array[float], unit: String) -> String:
	if vals.is_empty():
		return "none"
	var v := vals.duplicate()
	v.sort()
	return "%.1f%s" % [v[v.size() / 2] as float, unit] if unit != "" else "%d" % roundi(v[v.size() / 2] as float)


func _side_title(setup: Dictionary, k: String) -> String:
	var sd := setup[k] as Dictionary
	var parts: Array[String] = []
	if sd.get("player_ship", false) as bool:
		parts.append("your ship")
	var n := sd.get("count", 1) as int
	if n > 0:
		parts.append("%d %s %s" % [n, ArenaSetup.faction_name(sd["faction"] as String), ArenaSetup.class_name_of(sd["class"] as String).to_lower()])
	var t := " + ".join(parts)
	var at := setup.get("at_station", "") as String
	if k == "b" and at != "":
		t += " at a " + ArenaSetup.station_name(at).to_lower()
	return t


func _fac_name_of(setup: Dictionary, k: String) -> String:
	if setup.is_empty():
		return ""
	return ArenaSetup.faction_name((setup[k] as Dictionary)["faction"] as String)


func _refresh_readout() -> void:
	if _readout == null:
		return
	var lines := _readout_lines()
	var bb := PackedStringArray()
	for l in lines:
		bb.append("[color=#%s]%s[/color]" % [(l["c"] as Color).to_html(false), l["t"] as String])
	var txt := "\n".join(bb)
	if txt != _readout_sig:
		_readout_sig = txt
		_readout.text = txt


# --- ui ------------------------------------------------------------------------------------------------------

func _process(delta: float) -> void:
	_follow_camera(delta)
	_ui_acc += delta
	if _ui_acc < UI_INTERVAL:
		return
	_ui_acc = 0.0
	_refresh_readout()
	_update_buttons()


func _section(panel: VBoxContainer, title: String, open: bool) -> VBoxContainer:
	var body := VBoxContainer.new()
	body.add_theme_constant_override("separation", 6)
	body.visible = open
	var b := InspectorUi.button(("[-] " if open else "[+] ") + title, Callable())
	b.alignment = HORIZONTAL_ALIGNMENT_LEFT
	b.pressed.connect(func() -> void:
		body.visible = not body.visible
		b.text = ("[-] " if body.visible else "[+] ") + title)
	panel.add_child(b)
	panel.add_child(body)
	return body


func _build_setup(body: VBoxContainer) -> void:
	_live_box = VBoxContainer.new()
	_live_box.add_theme_constant_override("separation", 6)
	for k: String in ["a", "b"]:
		_live_box.add_child(_side_box(k))
	_station_opt = InspectorUi.option(PackedStringArray(["None"]), 0, _on_station)
	_live_box.add_child(InspectorUi.row([InspectorUi.label("At a station"), _station_opt]))
	_dist_spin = InspectorUi.spin(ArenaSetup.DIST_MIN, ArenaSetup.DIST_MAX, 10.0, ArenaSetup.DIST_DEFAULT, _on_dist)
	_dist_spin.suffix = "m"
	_dist_row = InspectorUi.row([InspectorUi.label("Distance"), _dist_spin])
	_live_box.add_child(_dist_row)
	_limit_spin = InspectorUi.spin(30, 1800, 10, ArenaSetup.LIMIT_DEFAULT, _on_limit)
	_limit_spin.suffix = "s"
	_live_box.add_child(InspectorUi.row([InspectorUi.label("Time limit"), _limit_spin]))
	body.add_child(_live_box)
	_bench_box = VBoxContainer.new()
	_bench_box.add_theme_constant_override("separation", 6)
	_bench_title = InspectorUi.label("")
	_bench_title.add_theme_color_override("font_color", InspectorUi.ACCENT)
	_bench_window = InspectorUi.label("")
	var nb := InspectorUi.label(NOTE_BENCH)
	nb.add_theme_color_override("font_color", InspectorUi.DIM)
	_bench_box.add_child(_bench_title)
	_bench_box.add_child(_bench_window)
	_bench_box.add_child(nb)
	body.add_child(_bench_box)
	_seed_spin = InspectorUi.spin(1, 999999, 1, 1, _on_seed)
	body.add_child(InspectorUi.row([InspectorUi.label("Seed"), _seed_spin, InspectorUi.button("Random", _on_random_seed)]))


func _side_box(k: String) -> Control:
	var pc := InspectorUi.panel()
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 4)
	pc.add_child(v)
	var h := InspectorUi.heading("Side " + k.to_upper())
	h.add_theme_color_override("font_color", SIDE_COL[k] as Color)
	v.add_child(h)
	var w := _side_w[k] as Dictionary
	w["fac"] = InspectorUi.option(_fac_names, 0, _on_faction.bind(k))
	w["cls"] = InspectorUi.option(PackedStringArray(), -1, _on_class.bind(k))
	w["count"] = InspectorUi.spin(0, ArenaSetup.COUNT_MAX, 1, 1, _on_count.bind(k))
	w["player"] = InspectorUi.toggle("Add your ship", false, _on_player.bind(k))
	v.add_child(InspectorUi.row([InspectorUi.label("Faction"), w["fac"] as Control]))
	v.add_child(InspectorUi.row([InspectorUi.label("Class"), w["cls"] as Control]))
	v.add_child(InspectorUi.row([InspectorUi.label("Ships"), w["count"] as Control]))
	v.add_child(w["player"] as Control)
	return pc


func _build_presets() -> void:
	for c in _preset_box.get_children():
		_preset_box.remove_child(c)
		c.queue_free()
	_preset_btns.clear()
	if _mode == ArenaSetup.MODE_LIVE:
		_presets = ArenaPresets.live_presets()
	else:
		_presets = ArenaPresets.bench_presets()
		if ArenaPresets.unavailable():
			_preset_box.add_child(InspectorUi.label("Balance presets unavailable"))
			return
	var group := ""
	for p in _presets:
		if (p["group"] as String) != group and _mode == ArenaSetup.MODE_BENCH:
			group = p["group"] as String
			var gl := InspectorUi.label(group)
			gl.add_theme_color_override("font_color", InspectorUi.ACCENT)
			_preset_box.add_child(gl)
		var id := p["id"] as String
		var b := InspectorUi.button(p["title"] as String, start_preset.bind(id))
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		if _mode == ArenaSetup.MODE_LIVE:
			b.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			b.custom_minimum_size.y = 56.0
		_preset_box.add_child(b)
		_preset_btns[id] = b
		_tint_preset(id)


func _tint_preset(id: String) -> void:
	var b := _preset_btns.get(id) as Button
	var st := _bench_state.get(id, {}) as Dictionary
	if b == null or st.is_empty():
		return
	var ttk := st["ttk"] as float
	var col := ArenaPresets.verdict_colour(st["state"] as String)
	for k: String in ["font_color", "font_hover_color", "font_pressed_color"]:
		b.add_theme_color_override(k, col)
	var p := ArenaPresets.by_id(id)
	var title := p["title"] as String if not p.is_empty() else id
	b.text = "%s: %s" % [title, "%.1f s" % ttk if ttk >= 0.0 else "not broken"]


func _build_history() -> void:
	for c in _hist_box.get_children():
		_hist_box.remove_child(c)
		c.queue_free()
	if _history.is_empty():
		var none := InspectorUi.label("No fights yet.")
		none.add_theme_color_override("font_color", InspectorUi.DIM)
		_hist_box.add_child(none)
		return
	for i in _history.size():
		var h := _history[i] as Dictionary
		var hs := h["setup"] as Dictionary
		var pc := InspectorUi.panel()
		var v := VBoxContainer.new()
		pc.add_child(v)
		v.add_child(InspectorUi.label(ArenaSetup.describe(hs)))
		var o := InspectorUi.label(("Run 5 times: " if (h.get("batch", false) as bool) else "") + (h["outcome"] as String))
		o.add_theme_color_override("font_color", InspectorUi.DIM)
		v.add_child(o)
		v.add_child(InspectorUi.button("Run again", _run_again.bind(i)))
		_hist_box.add_child(pc)


func _run_again(i: int) -> void:
	if i < 0 or i >= _history.size():
		return
	var h := _history[i] as Dictionary
	var s := ArenaSetup.from_args(h["setup"] as Dictionary)
	if (s["mode"] as String) != _mode:
		_set_mode(s["mode"] as String)
	_setup = s
	_store_setup()
	_sync_ui()
	start_setup(s, h.get("batch", false) as bool)


func _push_history(setup: Dictionary, outcome: String, batch: bool) -> void:
	_history.push_front({"setup": ArenaSetup.to_args(setup), "outcome": outcome, "batch": batch})
	while _history.size() > HISTORY_MAX:
		_history.pop_back()
	_save()
	if _hist_box != null:
		_build_history()


func _show_error(text: String) -> void:
	if _err != null:
		_err.text = text
		_err.visible = text != ""


func _update_buttons() -> void:
	if _btn_start == null:
		return
	var err := ArenaSetup.validate(_setup)
	var bad := err != "" or (_mode == ArenaSetup.MODE_BENCH and ArenaPresets.unavailable())
	_btn_start.disabled = bad
	_btn_new_seed.disabled = bad
	_btn_five.disabled = bad
	_btn_rerun.disabled = _last_setup.is_empty()
	_btn_stop.disabled = not _active
	# The validation message sits under the buttons.
	_show_error(err if err != "" else ("Balance presets unavailable." if bad else ""))


func _sync_ui() -> void:
	if _mode_live == null:
		return
	var live := _mode == ArenaSetup.MODE_LIVE
	_live_box.visible = live
	_bench_box.visible = not live
	_note_live.visible = live
	_mode_live.set_pressed_no_signal(live)
	_mode_bench.set_pressed_no_signal(not live)
	_seed_spin.set_value_no_signal((_setup["seed"] as int) if not _setup.is_empty() else 1)
	if live:
		_dist_spin.set_value_no_signal(_setup["distance_m"] as float)
		_limit_spin.set_value_no_signal(_setup["limit_s"] as float)
		for k: String in ["a", "b"]:
			_sync_side(k)
		_sync_station()
	else:
		_bench_title.text = ArenaSetup.describe(_setup)
		_bench_window.text = "Window: " + ArenaPresets.fmt_window(ArenaPresets.window_of(_setup))
	_update_buttons()


func _sync_side(k: String) -> void:
	var sd := _setup[k] as Dictionary
	var w := _side_w[k] as Dictionary
	var fac := sd["faction"] as String
	var fo := w["fac"] as OptionButton
	fo.select(maxi(_fac_ids.find(fac), 0))
	var classes := ArenaSetup.classes_of(fac)
	var co := w["cls"] as OptionButton
	co.clear()
	for c in classes:
		co.add_item(ArenaSetup.class_name_of(c))
	var ci := classes.find(sd["class"] as String)
	if ci < 0 and classes.size() > 0:
		ci = 0
		sd["class"] = classes[0]
	co.select(ci)
	(w["count"] as SpinBox).set_value_no_signal(sd["count"] as int)
	(w["player"] as CheckButton).set_pressed_no_signal(sd["player_ship"] as bool)


func _sync_station() -> void:
	var bf := (_setup["b"] as Dictionary)["faction"] as String
	var ids := ArenaSetup.stations_of(bf)
	_station_ids.clear()
	var items := PackedStringArray(["None"])
	for id in ids:
		_station_ids.append(id)
		items.append(ArenaSetup.station_name(id))
	_station_opt.clear()
	for it in items:
		_station_opt.add_item(it)
	var at := _setup["at_station"] as String
	var idx := _station_ids.find(at) + 1
	if at != "" and idx == 0:
		_setup["at_station"] = ""
	_station_opt.select(idx)


func _on_faction(idx: int, k: String) -> void:
	var sd := _setup[k] as Dictionary
	sd["faction"] = _fac_ids[idx]
	var classes := ArenaSetup.classes_of(_fac_ids[idx])
	if not (sd["class"] as String in classes) and classes.size() > 0:
		sd["class"] = classes[0]
	_edited()


func _on_class(idx: int, k: String) -> void:
	var classes := ArenaSetup.classes_of((_setup[k] as Dictionary)["faction"] as String)
	if idx >= 0 and idx < classes.size():
		(_setup[k] as Dictionary)["class"] = classes[idx]
	_edited()


func _on_count(v: float, k: String) -> void:
	(_setup[k] as Dictionary)["count"] = roundi(v)
	_edited()


func _on_player(on: bool, k: String) -> void:
	(_setup[k] as Dictionary)["player_ship"] = on
	_edited()


func _on_station(idx: int) -> void:
	_setup["at_station"] = _station_ids[idx - 1] if idx > 0 and idx - 1 < _station_ids.size() else ""
	_edited()


func _on_dist(v: float) -> void:
	_setup["distance_m"] = v
	_edited()


func _on_limit(v: float) -> void:
	_setup["limit_s"] = v
	_edited()


func _on_seed(v: float) -> void:
	_setup["seed"] = roundi(v)
	_edited()


func _on_random_seed() -> void:
	_setup["seed"] = randi_range(1, 99999)
	_seed_spin.set_value_no_signal(_setup["seed"] as int)
	_edited()


func _on_new_seed() -> void:
	_on_random_seed()
	start_setup(_setup)


func _on_start() -> void:
	start_setup(_setup)


func _on_follow(on: bool) -> void:
	_follow = on
	_cam_set = false


func _edited() -> void:
	_store_setup()
	_sync_ui()


func _set_mode(m: String) -> void:
	if m == _mode and not _setup.is_empty():
		return
	_store_setup()
	_mode = m
	_setup = _live_setup if m == ArenaSetup.MODE_LIVE else _bench_setup
	_save()
	if _preset_box != null:
		_build_presets()
	_sync_ui()


func _store_setup() -> void:
	if _mode == ArenaSetup.MODE_LIVE:
		_live_setup = _setup
	else:
		_bench_setup = _setup
	_save()


# --- state in page_args ---------------------------------------------------------------------------------------

func _load_state() -> void:
	var st := InspectorBoot.page_args.get("arena", {}) as Dictionary
	_mode = st.get("mode", ArenaSetup.MODE_LIVE) as String
	_live_setup = ArenaSetup.from_args(st.get("live", {}) as Dictionary)
	if (_live_setup["mode"] as String) != ArenaSetup.MODE_LIVE:
		_live_setup = ArenaSetup.default_setup()
	var bs := st.get("bench", {}) as Dictionary
	_bench_setup = ArenaSetup.from_args(bs) if not bs.is_empty() else ArenaSetup.bench("shipwrights", "corvette", "shipwrights", "corvette")
	if (_bench_setup["mode"] as String) != ArenaSetup.MODE_BENCH:
		_bench_setup = ArenaSetup.bench("shipwrights", "corvette", "shipwrights", "corvette")
	_setup = _live_setup if _mode == ArenaSetup.MODE_LIVE else _bench_setup
	_history = (st.get("history", []) as Array).duplicate(true)
	_bench_state = (st.get("bench_state", {}) as Dictionary).duplicate(true)
	_follow = st.get("follow", true) as bool


func _save() -> void:
	InspectorBoot.page_args["arena"] = {"mode": _mode, "live": ArenaSetup.to_args(_live_setup), "bench": ArenaSetup.to_args(_bench_setup),
			"history": _history.duplicate(true), "bench_state": _bench_state.duplicate(true), "follow": _follow}
