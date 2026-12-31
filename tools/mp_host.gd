extends SceneTree
## Headless host (docs/plan-mp-stage1.md 3.11): boots main.tscn as `current_scene` with the title screen off and a
## scenario state, opens the seat port, runs until `--quit-after`. The way K8 and the bots start a game; the owner starts
## his normal game with `--seatport`.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tools/mp_host.gd -- <flags>
## Flags: --seed=<n> (1)  --ship-class=<fighter..capital>  --war (every faction hostile)  --unpark (a stuck captain flies on after 8 s)  --scenario=home|mine_sell|raid (home)  --seatport  --seatport-lan  --seatport-port=<n>
##        --seat-tokens=<path>  --quit-after=<game s>  --handover=<seat id>  --raid-at=<game s>  --wingman-class=<ship class of wingman seats, frigate>  (later packages add theirs)
##        --watch  (with a window: sound on, and the inspector opens over the game as soon as the agent has the helm; F12 switches
##        between it and the cockpit)
##        --kill-wingman-every=<game s>  (S14 soak: destroys every live wingman ship that often, to measure the respawn)
##        --game-seconds=<n>  (a scored game: the clock starts at the first seat command)
## Prints `MP_HOST ready port=<n> tokens=<path>` once the port listens and `MP_HOST done ticks=<n> paused_seen=<bool> ...`.
## For the agent check (1.12) it also prints task facts as they happen: `MP_HOST sold ...` (ore sold by a seat),
## `MP_HOST wave_cleared ...` (with whether the player ship and every wingman are alive) and `MP_HOST station_lost`.
## Two seats against each other (mp/duel.gd): --duel=<seat a>,<seat b>  --duel-class=<ship class> (frigate)
## --duel-hull=<fraction that loses> (0.333)  --duel-rounds=<n> (3)  --duel-time=<round, game s> (240)
## --duel-toughness=<share of the game's own ship toughness> (0.1)
## --duel-ready=<game s> (90)  --duel-pause=<game s> (10)  --swap (the seats trade start positions). The host quits 5 s after the match, not with --watch.
## --log (on with --duel): one `MP_JSON {...}` line per order, per word said and per duel fact (agents/duel.py reads them).
## For the seat soak (S14, tools/soak_seats.py): `MP_HOST wingman_spawned|wingman_lost seat=<id> tick=<n>`,
## `MP_HOST wingman_killed seat=<id> tick=<n>` (the induced death), `MP_HOST stuck seat=<id> tick=<n> reason=<text>`,
## `MP_HOST parked seat=<id> tick=<n> reason=<stuck|budget>`.
## With `--game-seconds`: `MP_HOST world systems=<json names>` at the start, `MP_HOST game_start tick=<n> credits=<c>` at
## the first order of a seat, `MP_HOST credits tick=<n> credits=<c>` on every change, `MP_HOST game_over tick=<n>
## credits=<c>` once the game time is up (the game runs on until `--quit-after`; only this line counts).

var _main: Main
var _quit_ticks := -1
var _paused_seen := false
var _ore_sold := 0.0
var _waves_cleared := 0
var _kill_wingman_ticks := -1
var _game_ticks := -1   # --game-seconds in ticks
var _start_tick := -1   # the first order of a seat
var _credits := 0
var _game_over := false
var _log := false
var _duel: Duel
var _sample_tick := 0


func _initialize() -> void:
	AudioServer.set_bus_mute(0, not OS.get_cmdline_user_args().has("--watch"))
	_run.call_deferred()


func _run() -> void:
	var seed_value := 1
	var scenario := "home"
	var ship_class := ""
	var handover_seat := ""
	var raid_at := -1.0
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--seed=") and a.substr(7).is_valid_int():
			seed_value = a.substr(7).to_int()
		elif a.begins_with("--ship-class="):
			ship_class = a.substr(13)
		elif a.begins_with("--scenario="):
			scenario = a.substr(11)
		elif a.begins_with("--wingman-class="):
			Tuning.g().mp_wingman_class = a.substr(16)
		elif a.begins_with("--handover="):
			handover_seat = a.substr(11)
		elif a.begins_with("--raid-at=") and a.substr(10).is_valid_float():
			raid_at = a.substr(10).to_float()
		elif a.begins_with("--kill-wingman-every=") and a.substr(21).is_valid_float():
			_kill_wingman_ticks = ceili(a.substr(21).to_float() * Engine.physics_ticks_per_second)
		elif a.begins_with("--game-seconds=") and a.substr(15).is_valid_float():
			_game_ticks = ceili(a.substr(15).to_float() * Engine.physics_ticks_per_second)
		elif a.begins_with("--quit-after=") and a.substr(13).is_valid_float():
			_quit_ticks = ceili(a.substr(13).to_float() * Engine.physics_ticks_per_second)
	if not MpScenario.SCENARIOS.has(scenario):
		printerr("MP_HOST unknown scenario '%s' (home, mine_sell, raid)" % scenario)
		quit(2)
		return
	StartScreen.shown = true   # the title screen would pause the tree
	Main.boot_state = _make_state(seed_value, scenario)
	if OS.get_cmdline_user_args().has("--war"):
		MpScenario.war_with_all(Main.boot_state)
	if ship_class != "" and not MpScenario.give_ship(Main.boot_state, ship_class, seed_value):
		printerr("MP_HOST unknown ship class '%s'" % ship_class)
		quit(2)
		return
	_main = (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(_main)
	current_scene = _main
	await physics_frame
	await physics_frame
	var wm := Wingmen.of(_main)
	if handover_seat != "" and wm != null:
		wm.auto_handover_seat = handover_seat   # applied by Wingmen when that seat connects
		wm.handover_changed.connect(func(id: String, on: bool) -> void: print("MP_HOST handover seat=%s on=%s" % [id, str(on).to_lower()]))
		if OS.get_cmdline_user_args().has("--watch"):
			wm.handover_changed.connect(_open_watch, CONNECT_ONE_SHOT)
	if raid_at >= 0.0 and _main.raid != null and (scenario == "home" or scenario == "raid"):
		_main.raid.time_left = raid_at   # the warning starts when it runs out (RaidDirector, phase CALM)
		print("MP_HOST raid_at=%.1f" % raid_at)
	elif raid_at >= 0.0:
		printerr("MP_HOST --raid-at ignored: it applies to the home and raid scenarios only (scenario=%s)" % scenario)
	_watch_task_facts()
	_watch_seat_facts()
	_log = OS.get_cmdline_user_args().has("--log")
	if not _start_duel(seed_value):
		printerr("MP_HOST --duel needs two seat ids and a ship class: --duel=agent:a,agent:b [--duel-class=frigate]")
		quit(2)
		return
	if _log:
		_watch_talk()
	var port := SeatPort.of(_main)
	if port == null:
		printerr("MP_HOST the seat port node is missing")
		quit(2)
		return
	if not port.listening():
		var cfg := SeatPort.args_config()
		var err := port.start(cfg["port"] as int, cfg["lan"] as bool, cfg["tokens"] as String)
		if err != OK:
			printerr("MP_HOST the seat port could not start (error %d)" % err)
			quit(3)
			return
	_after_boot()
	print("MP_HOST ready port=%d tokens=%s" % [port.port(), port.tokens_path()])
	physics_frame.connect(_on_physics_frame)


## The state the world boots from, and the last step before the host says it is ready: tools/qa_host.gd overrides both.
func _make_state(seed_value: int, scenario: String) -> GameState:
	return MpScenario.new_state(seed_value, scenario)


func _after_boot() -> void:
	pass


## False when the duel flags are wrong; true also without a duel.
func _start_duel(seed_value: int) -> bool:
	var seats := PackedStringArray()
	var o := {"seed": seed_value}
	var keys := {"--duel-hull": "hull", "--duel-rounds": "rounds", "--duel-time": "round_s", "--duel-ready": "ready_s",
		"--duel-pause": "pause_s", "--duel-toughness": "toughness"}
	for a in OS.get_cmdline_user_args():
		var flag := a.get_slice("=", 0)
		var value := a.get_slice("=", 1) if a.contains("=") else ""
		if flag == "--duel":
			seats = value.split(",", false)
		elif flag == "--duel-class":
			o["class"] = value
		elif flag == "--swap":
			o["swap"] = true
		elif keys.has(flag) and value.is_valid_float():
			o[keys[flag]] = value.to_int() if flag == "--duel-rounds" else value.to_float()
	if seats.is_empty():
		return true
	if seats.size() != 2 or ShipClasses.get_def(o.get("class", "frigate") as String) == null:
		return false
	_log = true
	Engine.max_fps = 60
	_duel = Duel.start(_main, seats, o)
	_duel.round_started.connect(func(info: Dictionary) -> void: _say_fact("round_start", info))
	_duel.round_over.connect(func(info: Dictionary) -> void: _say_fact("round_over", info))
	_duel.match_over.connect(func(info: Dictionary) -> void:
		_say_fact("match_over", info)
		if not OS.get_cmdline_user_args().has("--watch"):   # a person looking on closes the window
			_quit_ticks = _main.host_tick() + 5 * Engine.physics_ticks_per_second)
	print("MP_HOST duel seats=%s class=%s" % [",".join(seats), _duel.opts["class"]])
	if OS.get_cmdline_user_args().has("--watch"):
		InspectorBoot.watch.call_deferred(_main)
	return true


func _say_fact(kind: String, fields: Dictionary) -> void:
	var row := fields.duplicate()
	row["k"] = kind
	row["t"] = snappedf(float(_main.host_tick()) / Engine.physics_ticks_per_second, 0.1)
	print("MP_JSON ", JSON.stringify(row))


## Every order with its answer and every word of a seat (the words are untrusted data).
func _watch_talk() -> void:
	Commands.of(_main).executed.connect(func(seat_id: String, cmd: String, args: Dictionary, result: CmdResult, origin: String) -> void:
		if origin == "ui" or cmd == "say":
			return
		for row in Commands.of(_main).catalog():
			if row["name"] == cmd and row["level"] == "query":
				return
		_say_fact("cmd", {"seat": seat_id, "cmd": cmd, "args": Observer.json_safe(args), "code": result.code,
			"reason": result.reason, "data": Observer.json_safe(result.data) if cmd in ["sell", "buy", "dock"] else {}}))
	Observer.of(_main).event_added.connect(func(seat_id: String, ev: Dictionary) -> void:
		var kind := ev.get("k", "") as String
		if kind == "said":
			_say_fact("said", {"seat": seat_id, "text": ev.get("text", "")})
		elif kind in ["heard", "intent_done", "intent_failed", "under_fire", "hull_low", "disabled", "stuck", "raid_warning"]:
			var row := (Observer.json_safe(ev) as Dictionary).duplicate()
			row.erase("k")
			row.erase("t")
			row["seat"] = seat_id
			row["event"] = kind
			_say_fact("event", row))


## Hull, position and purse of every seat, every 5 game s.
func _sample() -> void:
	var rows := {}
	for seat in Seats.of(_main).all():
		var s := seat.ship
		if seat.is_local() or s == null or not is_instance_valid(s):
			continue
		rows[seat.id] = {"hull": snappedf(s.hull_fraction(), 0.001), "pos": [roundi(s.global_position.x), roundi(s.global_position.y),
			roundi(s.global_position.z)], "cargo": snappedf(s.cargo_used(), 0.1), "docked": seat.docked_at}
	var fact := {"seats": rows, "credits": _main.state.credits}
	if _duel != null:
		fact["duel"] = _duel.state_of()
	_say_fact("sample", fact)


func _open_watch(_seat_id: String, _on: bool) -> void:
	InspectorBoot.watch.call_deferred(_main)


## Task facts for tools/k8_run.py: printed once, from the game's own signals (the host decides, MP3).
func _watch_task_facts() -> void:
	var cmds := Commands.of(_main)
	if cmds != null:
		cmds.executed.connect(_on_executed)
		if _game_ticks > 0:
			cmds.executed.connect(_start_game_clock)
	if _game_ticks > 0:
		_credits = _main.state.credits
		var names: Array[String] = []
		for s in _main.state.galaxy.systems:
			names.append(s.name)
		print("MP_HOST world systems=%s" % JSON.stringify(names))
	if _main.raid != null:
		_main.raid.wave_cleared.connect(_on_wave_cleared)
		_main.raid.station_lost.connect(func() -> void: print("MP_HOST station_lost tick=%d" % _main.host_tick()))


## Seat facts for the soak (S14): the host's own signals, one line each.
func _watch_seat_facts() -> void:
	var wm := Wingmen.of(_main)
	if wm != null:
		wm.wingman_spawned.connect(func(id: String) -> void: print("MP_HOST wingman_spawned seat=%s tick=%d" % [id, _main.host_tick()]))
		wm.wingman_lost.connect(func(id: String) -> void: print("MP_HOST wingman_lost seat=%s tick=%d" % [id, _main.host_tick()]))
	var wd := SeatWatchdog.of(_main)
	if wd != null:
		wd.stuck.connect(func(id: String, info: Dictionary) -> void:
			print("MP_HOST stuck seat=%s tick=%d reason=%s" % [id, _main.host_tick(), str(info.get("reason", "")).replace(" ", "_")]))
		wd.parked.connect(func(id: String, reason: String) -> void:
			print("MP_HOST parked seat=%s tick=%d reason=%s" % [id, _main.host_tick(), reason])
			# The captain of a game of its own: nobody is there to unpark it, so it gets a pause to think and flies on.
			if OS.get_cmdline_user_args().has("--unpark") and reason == "stuck":
				create_timer(8.0).timeout.connect(func() -> void: _unpark(id)))


func _unpark(id: String) -> void:
	SeatWatchdog.of(_main).unpark(id)
	var wm := Wingmen.of(_main)
	if wm.driving_seat() == "" and wm.auto_handover_seat == id:
		wm.handover(id)
	print("MP_HOST unparked seat=%s tick=%d driving=%s" % [id, _main.host_tick(), wm.driving_seat()])


## Destroys every live wingman ship (the induced death of the S14 soak); the respawn delay is read off the host lines.
func _kill_wingmen() -> void:
	var wm := Wingmen.of(_main)
	var seats := Seats.of(_main)
	if wm == null or seats == null:
		return
	for seat in seats.all():
		var s := wm.wingman_ship(seat.id)
		if s != null and s.alive:
			print("MP_HOST wingman_killed seat=%s tick=%d" % [seat.id, _main.host_tick()])
			s.destroy()


func _on_executed(seat_id: String, cmd: String, _args: Dictionary, result: CmdResult, _origin: String) -> void:
	if cmd != "sell" or not result.ok:
		return
	var item := str(result.data.get("item", ""))
	if not Economy.ORE_ITEM.values().has(item):
		return
	var units := result.data.get("units", 0.0) as float
	_ore_sold += units
	print("MP_HOST sold seat=%s item=%s units=%.1f ore_total=%.1f tick=%d" % [seat_id, item, units, _ore_sold, _main.host_tick()])


func _start_game_clock(seat_id: String, _cmd: String, _args: Dictionary, _result: CmdResult, origin: String) -> void:
	if _start_tick < 0 and origin == "seat" and seat_id.begins_with("agent:"):
		_start_tick = _main.host_tick()
		print("MP_HOST game_start tick=%d credits=%d" % [_start_tick, _main.state.credits])


func _watch_game() -> void:
	if _start_tick < 0 or _game_over:
		return
	if _main.state.credits != _credits:
		_credits = _main.state.credits
		print("MP_HOST credits tick=%d credits=%d" % [_main.host_tick(), _credits])
	if _main.host_tick() - _start_tick >= _game_ticks:
		_game_over = true
		print("MP_HOST game_over tick=%d credits=%d" % [_main.host_tick(), _credits])


func _on_wave_cleared(index: int) -> void:
	_waves_cleared += 1
	var wm := Wingmen.of(_main)
	var seats := Seats.of(_main)
	var wingmen := 0
	var wingmen_alive := 0
	if wm != null and seats != null:
		for seat in seats.all():
			var s := wm.wingman_ship(seat.id)
			if s != null:
				wingmen += 1
				if RaidDirector.body_alive(s):
					wingmen_alive += 1
	print("MP_HOST wave_cleared index=%d tick=%d player_alive=%s wingmen=%d wingmen_alive=%d" % [
		index, _main.host_tick(), str(RaidDirector.body_alive(_main.player)).to_lower(), wingmen, wingmen_alive])


func _on_physics_frame() -> void:
	if paused:
		_paused_seen = true
	if _kill_wingman_ticks > 0 and _main.host_tick() > 0 and _main.host_tick() % _kill_wingman_ticks == 0:
		_kill_wingmen()
	_watch_game()
	if _log and _main.host_tick() >= _sample_tick:
		_sample_tick = _main.host_tick() + 5 * Engine.physics_ticks_per_second
		_sample()
	if _quit_ticks >= 0 and _main.host_tick() >= _quit_ticks:
		physics_frame.disconnect(_on_physics_frame)
		print("MP_HOST done ticks=%d paused_seen=%s ore_sold=%.1f waves_cleared=%d" % [
			_main.host_tick(), str(_paused_seen).to_lower(), _ore_sold, _waves_cleared])
		current_scene = null
		_main.free()   # now, so the exit does not report the whole world as leaked
		Main.boot_state = null
		quit(0)
