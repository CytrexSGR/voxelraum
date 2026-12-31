extends SceneTree
## B1 dg1 (B): the first raids of a NEW game against the real starting station, default settings. The playtest of 2026-12-13
## saw "8 raiders kill the core": that raid was forced by the script (`wave_force = {raider: 8}`), a real game reaches 8 ships only
## at the budget cap (6 game hours and more). This test pins what a fresh player meets: the grace budget for the first 900 s, one
## raider per raid, and a base that pays nothing for the starter kit.
## Default run: the sizing, then the first raid played in the real scene with an idle invulnerable player (2 runs): it fails on a lost
## core or a raid that is still running after 300 s. `-- --only=fast` or `--only=live [--runs=N] [--seed0=S]` runs one part alone
## (stress: N runs from seed S). The live part was out of the default run while about 1 run in 50 had a raider that hung on a rock
## 260 m out and chewed the station for minutes; PirateAI's unstick watchdog (B1 dg2, decisions.md) ended that.
## `--only=grace`: a new game leaves him alone until his first sale or upgrade, 15 minutes at the latest (`FirstGrace`).
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_raid_first.gd

var _failed := 0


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
	Settings.boot(false)
	Settings.raid_pace = "often"
	var only := ""
	var runs := 2
	var seed0 := 1
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--only="):
			only = a.substr(7)
		elif a.begins_with("--runs="):
			runs = a.substr(7).to_int()
		elif a.begins_with("--seed0="):
			seed0 = a.substr(8).to_int()
	SaveGame.dir_override = OS.get_user_data_dir().path_join("raid_first_saves") + "/"
	DirAccess.make_dir_recursive_absolute(SaveGame.dir_override)
	if only == "" or only == "fast":
		await _test_sizing()
	if only == "" or only == "grace":
		await _test_grace()
	if only == "" or only == "live":
		for i in runs:
			await _test_live(seed0 + i)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _boot(seed_value: int) -> Main:
	StartScreen.shown = true
	Main.boot_state = GameState.new_game(seed_value)
	var m := (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(m)
	current_scene = m
	await physics_frame
	await physics_frame
	return m


func _free(m: Main) -> void:
	current_scene = null
	m.free()
	Main.boot_state = null
	await process_frame


func _test_sizing() -> void:
	var t := Tuning.g()
	var m := await _boot(1)
	var worth := RaidBudget.worth(m.station)
	_check("the starter station is about worth_free: a fresh base pays nothing extra (%.0f cr)" % worth, absf(worth - t.raid_worth_free) < 5000.0, str(worth))
	_check("the starter station has 5 turrets", m.turrets.turret_count() == 5, str(m.turrets.turret_count()))
	_check("the first raid warns at 240 s, inside the grace", m.raid.first_time == t.raid_first_time and m.raid.time_left <= t.raid_first_time and t.raid_first_time < t.raid_grace_s)
	var plan := m.raid.plan_wave()
	_check("the first raid of a new game is exactly one raider (budget 1.0)", plan == {ClassPower.RAIDER: 1} and is_equal_approx(m.raid.wave_budget, 1.0), "%s budget %.2f" % [str(plan), m.raid.wave_budget])
	# The first three raids come at about 265, 505 and 745 s (warning + wave, 180 s of calm): all inside the 900 s grace.
	var times: Array[float] = [265.0, 505.0, 745.0, 899.0]
	for gt in times:
		var f := RaidBudget.plan(RaidBudget.budget(gt, worth))
		_check("a raid at game time %.0f s is one raider" % gt, RaidBudget.ships(f) == 1 and is_equal_approx(RaidBudget.strength(f), 1.0), str(f))
	# The first raid after the grace stays small, and the player has had a quarter of an hour to build.
	var after := RaidBudget.plan(RaidBudget.budget(960.0, worth))
	_check("the first raid after the grace is at most 2 raiders (%s)" % RaidBudget.text(after), RaidBudget.ships(after) <= 2 and RaidBudget.strength(after) <= 2.0)
	# 8 ships only at the cap: a budget of at least 8 needs more than 4 game hours of the formula; the cap itself is 10.
	var hours_to_8 := (8.0 - t.raid_budget_start) / t.raid_budget_per_h
	_check("8 raiders need a budget of 8: %.1f game hours (never in the first hour)" % hours_to_8, hours_to_8 > 4.0, str(hours_to_8))
	var early := RaidBudget.plan(RaidBudget.budget(3600.0, worth))
	_check("after one game hour the plan is still under 4 ships (%s)" % RaidBudget.text(early), RaidBudget.ships(early) < 4)
	await _free(m)


## `state` as the main scene, or with null the first launch: no state handed in and the title screen up.
func _boot_state(state: GameState, title := false) -> Main:
	StartScreen.shown = not title
	Main.boot_state = state
	var m := (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(m)
	current_scene = m
	await _ticks(2)
	return m


func _ticks(n: int) -> void:
	for i in n:
		await physics_frame


## With half a second left on the calm: does a warning come?
func _comes(m: Main) -> bool:
	m.raid.time_left = 0.5
	await _ticks(60)
	return m.raid.phase != RaidDirector.Phase.CALM


func _test_grace() -> void:
	var t := Tuning.g()
	var m := await _boot_state(FirstGrace.new_game(1))
	_check("grace: a new game is held", FirstGrace.holds(m) and m.raid.held)
	await _ticks(120)
	_check("grace: the countdown does not fall below the first calm", is_equal_approx(m.raid.time_left, t.raid_first_time), str(m.raid.time_left))
	_check("grace: no raid while it holds", not await _comes(m), "phase %d" % m.raid.phase)
	m.state.trade_log.append({"t": 0.0, "station": "s1_0", "item": "steel", "units": -5.0, "credits": 10})
	await _ticks(3)
	_check("grace: a purchase does not end it", m.raid.held)
	m.state.trade_log.append({"t": 0.0, "station": "s1_0", "item": "steel", "units": 5.0, "credits": 10})
	await _ticks(3)
	_check("grace: the first sale ends it", not m.raid.held and not FirstGrace.holds(m))
	m.state.trade_log.clear()
	await _ticks(3)
	_check("grace: and it stays ended", not FirstGrace.holds(m) and await _comes(m))
	await _free(m)

	m = await _boot_state(FirstGrace.new_game(1))
	m.station.shipyard_level = 2
	await _ticks(3)
	_check("grace: the first upgrade ends it", not m.raid.held)
	await _free(m)

	m = await _boot_state(FirstGrace.new_game(1))
	m.state.play_time = FirstGrace.SECONDS - 1.0
	await _ticks(3)
	_check("grace: still held just before 15 minutes", m.raid.held)
	m.state.play_time = FirstGrace.SECONDS
	await _ticks(3)
	_check("grace: over at 15 minutes", not m.raid.held and FirstGrace.SECONDS == 900.0)
	await _free(m)

	m = await _boot_state(null, true)
	_check("grace: the game of the first launch is held too", FirstGrace.holds(m))
	paused = false
	await _free(m)

	var made := FirstGrace.new_game(3)
	_check("grace: it is saved with the game", GameState.from_dict(made.to_dict()).counters.has(FirstGrace.KEY))
	_check("grace: creative games have none", not FirstGrace.new_game(3, true).counters.has(FirstGrace.KEY) and FirstGrace.new_game(3, true).creative)
	_check("grace: a game made elsewhere has none", not GameState.new_game(3).counters.has(FirstGrace.KEY))
	m = await _boot(1)
	_check("grace: without it the raids are as ever", not m.raid.held and await _comes(m))
	await _free(m)


func _test_live(seed_value: int) -> void:
	var m := await _boot(seed_value)
	m.player.invulnerable = true
	var cells0 := m.station.grid.count
	var frames := 0
	while m.raid.raid_index < 1 and m.raid.phase != RaidDirector.Phase.LOST and frames < 60 * 700:
		await physics_frame
		frames += 1
	var secs := float(frames) / 60.0
	_check("live seed %d: the first raid ended (%.0f s from the start, 240 s to the warning)" % [seed_value, secs], m.raid.raid_index >= 1, "phase %d after %.0f s" % [m.raid.phase, secs])
	_check("live seed %d: the core stands (cells %d of %d)" % [seed_value, m.station.grid.count, cells0], m.raid.phase != RaidDirector.Phase.LOST and RaidDirector.body_alive(m.station))
	await _free(m)
