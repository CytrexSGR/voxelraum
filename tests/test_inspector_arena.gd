extends SceneTree
## Inspector Arena page (docs/plan-day-inspector.md, package I3): presets, validation, balance-cell fidelity against the
## gate, live fights (rerun = same setup, not same outcome), player ship, teams, and the page on the inspector stage.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_inspector_arena.gd
## Prints PASS / FAIL lines, INFO lines with the measured numbers and `failed: N`.

var _failed := 0
var _holder_host: ArenaHost


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run()


func _frames(n: int) -> void:
	for i in n:
		await physics_frame
	await process_frame


func _run() -> void:
	await process_frame
	if OS.get_environment("XDG_DATA_HOME") == "":
		print("FAIL setup: XDG_DATA_HOME must point at a scratch dir (the page boots on the stage and reads saves)")
		quit(1)
		return
	InputSetup.install()
	VoxelBody.async_meshing = false
	Fleet.warm_up()
	StationComposer.warm_up()
	_holder_host = ArenaHost.on_holder(root)
	_test_validate()
	_test_presets()
	await _test_bench()
	await _test_live_rerun()
	await _test_live_sanity()
	await _test_player_ship()
	await _test_teams()
	await _test_station_fight()
	await _test_page()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- validation and presets --------------------------------------------------------------------------------

func _live_setup(af: String, ac: String, an: int, bf: String, bc: String, bn: int, seed_value := 1, station := "") -> Dictionary:
	return ArenaSetup.make(ArenaSetup.side(af, ac, an), ArenaSetup.side(bf, bc, bn), seed_value, station)


func _test_validate() -> void:
	var v := ArenaSetup.validate(_live_setup("lumen", "frigate", 1, "pirates", "fighter", 1))
	_check("validate rejects a lumen frigate", v != "" and v.to_lower().contains("lumen") and v.to_lower().contains("frigate"), v)
	print("INFO validate lumen frigate: ", v)
	v = ArenaSetup.validate(_live_setup("shipwrights", "fighter", 1, "pirates", "fighter", 1))
	_check("validate rejects a shipwrights fighter", v != "", v)
	v = ArenaSetup.validate(_live_setup("cranefolk", "capital", 1, "pirates", "fighter", 1))
	_check("validate rejects a cranefolk capital", v != "", v)
	v = ArenaSetup.validate(_live_setup("pirates", "corvette", 1, "lumen", "corvette", 1, 1, "trade_post"))
	_check("validate rejects a lumen trade post", v != "" and v.to_lower().contains("trade post"), v)
	print("INFO validate lumen trade post: ", v)
	_check("validate accepts a lumen outpost", ArenaSetup.validate(_live_setup("pirates", "corvette", 1, "lumen", "corvette", 1, 1, "outpost")) == "")
	_check("validate accepts the pirate nest", ArenaSetup.validate(_live_setup("shipwrights", "corvette", 1, "pirates", "corvette", 1, 1, "nest")) == "")
	_check("validate rejects count 0 without a player ship", ArenaSetup.validate(_live_setup("pirates", "corvette", 0, "pirates", "corvette", 1)) != "")
	_check("validate rejects count 9", ArenaSetup.validate(_live_setup("pirates", "corvette", 9, "pirates", "corvette", 1)) != "")
	var far := _live_setup("pirates", "corvette", 1, "pirates", "corvette", 1)
	far["distance_m"] = 1500.0
	_check("validate rejects distance 1500", ArenaSetup.validate(far) != "")
	far["distance_m"] = 100.0
	_check("validate rejects distance 100", ArenaSetup.validate(far) != "")
	var cap := ArenaSetup.bench("shipwrights", "capital", "shipwrights", "capital")
	_check("validate accepts a bench cell without the faction check", ArenaSetup.validate(cap) == "")
	var bench_odd := ArenaSetup.bench("pirates", "capital", "player", "player")
	_check("validate accepts the gate's pirate capital row in bench mode", ArenaSetup.validate(bench_odd) == "")
	var rt := ArenaSetup.from_args(ArenaSetup.to_args(_live_setup("pirates", "corvette", 3, "shipwrights", "frigate", 1, 7, "trade_post")))
	_check("setup round-trips through page_args", (rt["seed"] as int) == 7 and (rt["at_station"] as String) == "trade_post" and ((rt["a"] as Dictionary)["count"] as int) == 3, str(rt))


func _test_presets() -> void:
	var consts := ArenaPresets.constants()
	_check("presets: the balance constant map loads", not consts.is_empty() and consts.has("WINDOWS") and consts.has("PIRATE_WINDOWS") and consts.has("KNOWN_GAPS") and consts.has("CLASSES"))
	var windows := ArenaPresets.windows()
	var cells := 0
	for a: String in windows:
		cells += (windows[a] as Dictionary).size()
	var ids := {}
	var bench := ArenaPresets.bench_presets()
	for p in bench:
		ids[p["id"]] = true
	var have := 0
	for a: String in windows:
		for t: String in (windows[a] as Dictionary):
			if ids.has("bench:%s>%s" % [a, t]):
				have += 1
	_check("presets: one bench preset per WINDOWS cell (%d cells)" % cells, cells > 0 and have == cells, "%d of %d" % [have, cells])
	var pw := ArenaPresets.pirate_windows()
	var prow := 0
	for c: String in pw:
		if ids.has("bench:pirate:%s" % c):
			prow += 1
	_check("presets: one bench preset per PIRATE_WINDOWS row (%d rows)" % pw.size(), prow == pw.size() and prow > 0, "%d of %d" % [prow, pw.size()])
	var info := 0
	for c in ArenaPresets.classes():
		if ids.has("bench:player>%s" % c):
			info += 1
	_check("presets: an information row 'Your ship vs <class>' per class", info == ArenaPresets.classes().size() and info > 0, str(info))
	var bad := ""
	for p in bench:
		var e := ArenaSetup.validate(p["setup"] as Dictionary)
		if e != "":
			bad += "%s: %s; " % [p["id"], e]
	_check("presets: every bench setup passes validate", bad == "", bad)
	var live := ArenaPresets.live_presets()
	_check("presets: six live presets", live.size() == 6, str(live.size()))
	bad = ""
	for p in live:
		var e := ArenaSetup.validate(p["setup"] as Dictionary)
		if e != "":
			bad += "%s: %s; " % [p["title"], e]
	_check("presets: EVERY live preset passes validate()", bad == "", bad)
	var w := ArenaPresets.window_of(ArenaSetup.bench("shipwrights", "corvette", "shipwrights", "corvette"))
	_check("presets: the corvette>corvette window is 15-25 s", w.size() == 2 and (w[0] as float) == 15.0 and (w[1] as float) == 25.0, str(w))
	_check("presets: a gap cell reports 'gap', an in-window time 'ok', a miss 'out'",
			(ArenaPresets.verdict(ArenaSetup.bench("shipwrights", "corvette", "shipwrights", "cruiser"), 100.0)["state"] as String) == "gap"
			and (ArenaPresets.verdict(ArenaSetup.bench("shipwrights", "corvette", "shipwrights", "corvette"), 20.0)["state"] as String) == "ok"
			and (ArenaPresets.verdict(ArenaSetup.bench("shipwrights", "corvette", "shipwrights", "corvette"), 40.0)["state"] as String) == "out")


# --- bench fidelity ------------------------------------------------------------------------------------------

func _bench_run(host: ArenaHost, setup: Dictionary, seed_value: int) -> Dictionary:
	var b := ArenaBench.new()
	root.add_child(b)
	var r := await b.run(host, setup, seed_value)
	b.queue_free()
	return r


func _test_bench() -> void:
	var cell := ArenaSetup.bench("shipwrights", "corvette", "shipwrights", "corvette")
	var r1 := await _bench_run(_holder_host, cell, 1)
	var r2 := await _bench_run(_holder_host, cell, 1)
	print("INFO bench corvette>corvette seed 1 on a plain holder: ttk %.4f s (%d ticks), second run %.4f s (%d ticks)" % [r1["ttk"] as float, r1["ticks"] as int, r2["ttk"] as float, r2["ticks"] as int])
	_check("bench: corvette vs corvette seed 1 twice on the holder gives the same ttk", (r1["ttk"] as float) > 0.0 and (r1["ttk"] as float) == (r2["ttk"] as float), "%s vs %s" % [r1["ttk"], r2["ttk"]])
	_holder_host.dispose()
	# On the inspector stage, with CombatFx, Sfx and Fx running.
	var stage := await _make_stage("")
	var host := ArenaHost.on_stage(stage)
	var r3 := await _bench_run(host, cell, 1)
	print("INFO bench corvette>corvette seed 1 on the inspector stage: ttk %.4f s (%d ticks)" % [r3["ttk"] as float, r3["ticks"] as int])
	_check("bench: the stage (CombatFx, Sfx running) gives the same ttk as the holder", (r3["ttk"] as float) == (r1["ttk"] as float), "%s vs %s" % [r3["ttk"], r1["ttk"]])
	await _free_stage(stage)
	# Median of 5 like the gate's `_median` (seeds 1..5).
	var runs: Array[Dictionary] = []
	var times: Array[float] = []
	for k in 5:
		var r := await _bench_run(_holder_host, cell, 1 + k)
		runs.append(r)
		times.append(r["ttk"] as float)
	_holder_host.dispose()
	var med := ArenaBench.median(runs, ArenaBench.limit_for(cell))
	var w := ArenaPresets.window_of(cell)
	var gap := ArenaPresets.known_gaps().has("corvette>corvette")
	print("INFO bench corvette>corvette median of 5 (seeds 1-5): %.2f s, runs %s, window %s, known gap: %s" % [med, str(times), str(w), str(gap)])
	_check("bench: median of 5 lies in the corvette>corvette window (or the cell is a known gap)", gap or (med >= (w[0] as float) and med <= (w[1] as float)), "%.2f s" % med)
	# The engine scales the step delta with Engine.time_scale, so a bench at another speed is flagged, not passed off as the gate's number.
	Engine.time_scale = 2.0
	var rs := await _bench_run(_holder_host, cell, 1)
	Engine.time_scale = 1.0
	_holder_host.dispose()
	print("INFO bench corvette>corvette seed 1 at time_scale 2: ttk %.2f s, scaled %s (at 1x: %.2f s)" % [rs["ttk"] as float, str(rs["scaled"]), r1["ttk"] as float])
	_check("bench: a run at time_scale 2 is flagged as scaled, a run at 1x is not", (rs["scaled"] as bool) and not (r1["scaled"] as bool))


# --- live fights ------------------------------------------------------------------------------------------------

func _live_run(host: ArenaHost, setup: Dictionary) -> ArenaFight:
	var f := ArenaFight.new()
	root.add_child(f)
	await f.run(host, setup)
	return f


func _death_order(r: Dictionary) -> String:
	var out: Array[String] = []
	for d: Dictionary in (r["deaths"] as Array):
		out.append("%s@%.1fs by %s" % [d["ship"], d["t"] as float, d["by"]])
	return ", ".join(PackedStringArray(out))


func _test_live_rerun() -> void:
	var setup := _live_setup("salvagers", "fighter", 2, "pirates", "fighter", 2, 7)
	setup["limit_s"] = 60.0
	var f1 := await _live_run(_holder_host, setup)
	var r1 := f1.result
	var sig1 := f1.setup_signature()
	f1.queue_free()
	_holder_host.dispose()
	var f2 := await _live_run(_holder_host, setup)
	var r2 := f2.result
	var sig2 := f2.setup_signature()
	f2.queue_free()
	_holder_host.dispose()
	print("INFO live rerun run 1: winner %s, reason %s, end tick %d (%.1f s), deaths: %s" % [r1["winner"], r1["reason"], r1["end_tick"] as int, r1["end_s"] as float, _death_order(r1)])
	print("INFO live rerun run 2: winner %s, reason %s, end tick %d (%.1f s), deaths: %s" % [r2["winner"], r2["reason"], r2["end_tick"] as int, r2["end_s"] as float, _death_order(r2)])
	_check("live rerun: the same setup gives an equal setup_signature", sig1 != "" and sig1 == sig2, sig1.left(200) + " | " + sig2.left(200))
	_check("live rerun: both runs ended (not stuck)", (r1["end_tick"] as int) > 0 and (r2["end_tick"] as int) > 0)


func _test_live_sanity() -> void:
	var setup := _live_setup("shipwrights", "frigate", 1, "pirates", "fighter", 1, 3)
	var f := await _live_run(_holder_host, setup)
	var r := f.result
	print("INFO live sanity frigate vs pirate fighter: winner %s, reason %s, %.1f s, damage a %.0f b %.0f, deaths: %s" % [r["winner"], r["reason"], r["end_s"] as float, (r["damage"] as Dictionary)["a"] as float, (r["damage"] as Dictionary)["b"] as float, _death_order(r)])
	_check("live sanity: 1 frigate vs 1 pirate fighter ends with a winner before the limit", (r["reason"] as String) != "time out" and ((r["winner"] as String) == "a" or (r["winner"] as String) == "b"), str(r["winner"]) + " " + str(r["reason"]))
	var winner := r["winner"] as String
	_check("live sanity: damage dealt by the winner is > 0", winner != "" and winner != "none" and ((r["damage"] as Dictionary).get(winner, 0.0) as float) > 0.0, str(r["damage"]))
	var dead_ships := 0
	var listed_ok := true
	for e in f.entries:
		var s := e["ship"] as Ship
		var is_dead := not is_instance_valid(s) or not s.alive
		if is_dead:
			dead_ships += 1
		var in_list := false
		for d: Dictionary in (r["deaths"] as Array):
			if d["ship"] == e["label"]:
				in_list = true
		if is_dead != in_list:
			listed_ok = false
	_check("live sanity: the deaths list matches the dead ships", listed_ok and dead_ships == (r["deaths"] as Array).size(), "%d dead, %d listed" % [dead_ships, (r["deaths"] as Array).size()])
	_check("live sanity: survivors add up", ((r["survivors"] as Dictionary)["a"] as int) + ((r["survivors"] as Dictionary)["b"] as int) + (r["deaths"] as Array).size() == 2)
	f.queue_free()
	_holder_host.dispose()


func _test_player_ship() -> void:
	var p: Dictionary = ArenaPresets.by_id("live:player")
	var f := ArenaFight.new()
	root.add_child(f)
	f.run(_holder_host, p["setup"] as Dictionary)   # not awaited: look at the state right after the build
	await f.built
	var player: Ship = null
	var pirate: Ship = null
	for e in f.entries:
		if e["player"] as bool:
			player = e["ship"] as Ship
		elif (e["side"] as String) == "b":
			pirate = e["ship"] as Ship
	_check("player ship: the starter ship is on side A", player != null and pirate != null)
	if player != null and pirate != null:
		var t := Tuning.g()
		_check("player ship: dmg_scale 1, toughness 1, shield_scale 1", player.dmg_scale == 1.0 and player.toughness == 1.0 and player.shield_scale == 1.0, "%s %s %s" % [player.dmg_scale, player.toughness, player.shield_scale])
		_check("player ship: the pirate corvette fights on pirate_dmg_scale (%.2f)" % t.pirate_dmg_scale, is_equal_approx(pirate.dmg_scale, t.pirate_dmg_scale), str(pirate.dmg_scale))
		_check("player ship: teams are 0 and 1", player.team == 0 and pirate.team == 1, "%d %d" % [player.team, pirate.team])
		_check("player ship: the starter ship has its shield", player.shield != null and player.shield.capacity > 0.0)
		# The one that hit last may be freed by the time the damage is read: that damage is "unknown".
		for e in f.entries:
			if e["ship"] != player:
				continue
			var gone := Node.new()
			player.last_hit_by = gone
			gone.free()
			e["hull"] = (e["hull"] as float) + 10.0
			var before := f.damage["unknown"] as float
			f._sample(e)
			_check("player ship: damage from a freed source counts as unknown", (f.damage["unknown"] as float) - before >= 10.0,
					"%.1f -> %.1f" % [before, f.damage["unknown"]])
	f.abort()
	await _frames(2)
	f.queue_free()
	_holder_host.dispose()


func _test_teams() -> void:
	var setup := _live_setup("pirates", "fighter", 1, "pirates", "fighter", 1, 5)
	setup["limit_s"] = 60.0
	var f := ArenaFight.new()
	root.add_child(f)
	f.run(_holder_host, setup)
	await f.built
	var ta := (f.entries[0]["ship"] as Ship).team
	var tb := (f.entries[1]["ship"] as Ship).team
	_check("teams: the same faction on both sides gets two different teams", ta != tb, "%d %d" % [ta, tb])
	await f.finished
	var r := f.result
	var dmg := ((r["damage"] as Dictionary)["a"] as float) + ((r["damage"] as Dictionary)["b"] as float)
	print("INFO teams pirates vs pirates: winner %s, %.1f s, damage a %.0f b %.0f" % [r["winner"], r["end_s"] as float, (r["damage"] as Dictionary)["a"] as float, (r["damage"] as Dictionary)["b"] as float])
	_check("teams: they actually fight (damage > 0 within 60 s)", dmg > 0.0, str(r["damage"]))
	f.queue_free()
	_holder_host.dispose()


func _test_station_fight() -> void:
	var p: Dictionary = ArenaPresets.by_id("live:raid")
	var f := ArenaFight.new()
	root.add_child(f)
	f.run(_holder_host, p["setup"] as Dictionary)
	await f.built
	_check("station: the raid preset spawns the trade post", f.station != null and f.station.kind == NpcStation.Kind.TRADE_POST)
	_check("station: it belongs to side B's team", f.station != null and f.station.team == f.team_b, "%s vs %d" % [str(f.station.team if f.station != null else -9), f.team_b])
	for i in 600:
		await physics_frame
	var snap := f.snapshot()
	var b := snap["b"] as Dictionary
	print("INFO raid after 10 s: A alive %d/%d, B alive %d/%d, station %.2f, targets: %s" % [(snap["a"] as Dictionary)["alive"] as int, (snap["a"] as Dictionary)["total"] as int, b["alive"] as int, b["total"] as int, b.get("station", -1.0) as float, str(f.target_lines())])
	_check("station: the readout has a station entry", b.has("station"))
	f.abort()
	await _frames(2)
	f.queue_free()
	_holder_host.dispose()


# --- the page on the stage ----------------------------------------------------------------------------------

func _make_stage(page_id: String) -> InspectorStage:
	Main.observer = false
	InspectorBoot.page = page_id
	var stage := (load(InspectorBoot.STAGE_SCENE) as PackedScene).instantiate() as InspectorStage
	root.add_child(stage)
	current_scene = stage
	await _frames(4)
	return stage


func _free_stage(stage: InspectorStage) -> void:
	InspectorTime.reset()
	if is_instance_valid(stage):
		stage.queue_free()
	if current_scene == stage:
		current_scene = null
	await process_frame
	await process_frame


func _test_page() -> void:
	var stage := await _make_stage("arena")
	var shell := stage.get_node_or_null("InspectorShell") as InspectorShell
	_check("page: the shell opens the arena page", shell != null and shell.page != null and shell.page.get_script() != null and (shell.page.get_script() as Script).resource_path.ends_with("arena/arena_page.gd"))
	if shell == null or shell.page == null:
		await _free_stage(stage)
		return
	var page := shell.page
	# The page API is duck-typed here so this test keeps parsing while the page changes.
	page.call("start_preset", "live:balance")
	await _frames(6)
	var fight := page.call("current_fight") as ArenaFight
	_check("page: a preset starts a fight on the stage", fight != null and fight.running and fight.ships().size() == 5, str(fight))
	if fight != null:
		var sig1 := fight.setup_signature()
		# Step with the inspector's own counted step.
		shell.toggle_pause()
		var t0 := fight.tick
		await InspectorTime.step(self, 120)
		await _frames(1)
		_check("page: step(120) advances the fight by exactly 120 ticks", fight.tick - t0 == 120, "%d" % (fight.tick - t0))
		var text := page.call("readout_text") as String
		print("INFO page readout after 120 ticks:\n", text)
		_check("page: the readout shows both sides", text.contains("Side A") and text.contains("Side B"), text)
		_check("page: the readout shows who targets whom", text.contains("->"), text)
		page.call("rerun_same_setup")
		await _frames(6)
		var fight2 := page.call("current_fight") as ArenaFight
		_check("page: 'Rerun same setup' gives the same setup_signature", fight2 != null and fight2.setup_signature() == sig1, "")
		_check("page: the fight objects are different (a fresh run)", fight2 != fight)
		paused = false
		page.call("stop_fight")
	await _free_stage(stage)
