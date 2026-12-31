extends SceneTree
## "Fly there": the `travel` intent, the hand-over of the player's ship (`Helm`) and "Mine this". Run with
## XDG_DATA_HOME=<scratch>: godot --audio-driver Dummy --headless --fixed-fps 60 --path . -s tests/test_travel_auto.gd
## Optional: -- --only=refuse | route | helm | home | mine | stop | capital

const HZ := 60
## Two gates from home in the seed-1 start: 0 -> 6 -> 1.
const FAR := 1

var _failed := 0
var _m: Main
var _notes: Array[String] = []


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _run() -> void:
	await process_frame
	var only := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--only="):
			only = a.substr(7)
	if only == "" or only == "refuse":
		await _boot()
		await _test_refusals()
	if only == "" or only == "route":
		await _boot()
		await _test_route_and_dock()
	if only == "" or only == "helm":
		await _boot()
		await _test_helm()
	if only == "" or only == "home":
		await _boot()
		await _test_home()
	if only == "" or only == "mine":
		await _boot()
		await _test_mine_this()
	if only == "" or only == "stop":
		await _boot()
		await _test_stops()
	if only == "" or only == "capital":
		await _boot()
		await _test_capital()
	await MpBoot.free_main(_m)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _boot() -> void:
	if _m != null:
		await MpBoot.free_main(_m)
	var scratch := OS.get_user_data_dir().path_join("travel_auto_saves")
	DirAccess.make_dir_recursive_absolute(scratch)
	Tuning.g().gate_charge_s = 0.2
	Tuning.g().jump_tunnel_min_s = 0.3
	_m = await MpBoot.boot(self, 1, "home", scratch)
	_m.raid.process_mode = Node.PROCESS_MODE_DISABLED
	_notes.clear()
	_m.events.notify.connect(func(text: String, _level: int, _action: String) -> void: _notes.append(text))


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


## Flies until `done` holds or `max_s` game seconds passed; returns the seconds.
func _fly(max_s: float, done: Callable) -> float:
	var n := 0
	while not (done.call() as bool) and n < int(max_s * HZ):
		await physics_frame
		n += 1
	return float(n) / HZ


func _station_in(system_id: int) -> Dictionary:
	var def := SystemContent.describe(_m.state.galaxy.get_system(system_id), _m.state.galaxy)
	for e: Dictionary in def.stations:
		if (e["kind"] as int) != NpcStation.Kind.WRECK and Trade.refusal(_m.state, e) == "":
			return e
	return {}


## True when the goal is the command `cmd` (with `value` under `key` in its arguments, when given).
func _goes(g: Dictionary, cmd: String, key := "", value: Variant = null) -> bool:
	if str(g.get("cmd", "")) != cmd:
		return false
	return key == "" or str((g["args"] as Dictionary).get(key, "")) == str(value)


func _submit(seat_id: String, cmd: String, args: Dictionary) -> CmdResult:
	return Commands.of(_m).submit(seat_id, cmd, args, "system")


func _test_refusals() -> void:
	var cmds := Commands.of(_m)
	var st := _m.state
	_check("travel: registered", str(cmds.submit("local", "catalog", {}, "system").data).contains("travel"), "")
	var r := _submit("local", "travel", {"system": FAR})
	_check("travel: the owner has to hand over", not r.ok and r.reason.begins_with("Hand over first"), r.reason)
	_m.ctrl.set_driver("local")
	r = _submit("local", "travel", {"system": st.current_system})
	_check("travel: already there", not r.ok and r.reason == "You are already there.", r.reason)
	r = _submit("local", "travel", {"system": 9999})
	_check("travel: no such system", not r.ok and r.reason == "No such system.", r.reason)
	r = _submit("local", "travel", {"system": FAR, "station": "nowhere"})
	_check("travel: no such station there", not r.ok and r.reason.begins_with("No such station"), r.reason)
	_lock_all_lanes()
	r = _submit("local", "travel", {"system": FAR})
	_check("travel: closed lane refused with the reason",
			not r.ok and r.reason.begins_with("No open route to Casium: Locked lane"), r.reason)
	_m.ctrl.set_driver("")
	var seat := _m.seats.add_seat("agent:t", PlayerSession.Kind.AGENT, "T")
	var ship := _m.spawn_ship_here(Blueprints.player(), 0, Transform3D(Basis.IDENTITY, Vector3(0, 900, 0)))
	_m.seats.set_ship(seat.id, ship)
	await physics_frame
	r = _submit(seat.id, "travel", {"system": FAR})
	_check("travel: an agent's own ship does not jump", not r.ok and r.reason.begins_with("Only the owner jumps"), r.reason)


func _lock_all_lanes() -> void:
	for l in _m.state.galaxy.links:
		l["state"] = Galaxy.Lane.LOCKED
		l["faction"] = "cranefolk"
		l["rep"] = 999


func _test_route_and_dock() -> void:
	var station := _station_in(FAR)
	_check("route: two gates", _m.state.galaxy.route(0, FAR, _m.state).size() == 3, str(_m.state.galaxy.route(0, FAR, _m.state)))
	_m.ctrl.set_driver("local")
	var r := _submit("local", "travel", {"system": FAR, "station": station["id"]})
	_check("route: accepted", r.ok, r.reason)
	if not r.ok:
		return
	var it := Autopilots.of(_m).current("local")
	var top := [0.0]
	var hulls := [1.0]
	var secs := await _fly(600.0, func() -> bool:
		top[0] = maxf(top[0] as float, _m.player.speed())
		hulls[0] = minf(hulls[0] as float, _m.player.hull_fraction())
		return not it.is_active())
	print("MEASURE route: %.0f s, top %.0f m/s, hull %.3f" % [secs, top[0], hulls[0]])
	_check("route: done", it.state == Intent.State.DONE, "%s %s %s" % [Intent.STATE_NAMES[it.state], it.reason, it.phase])
	_check("route: in the target system", _m.state.current_system == FAR, str(_m.state.current_system))
	_check("route: docked at the station", _m.docked_at == (station["id"] as String), _m.docked_at)
	_check("route: boost on the long legs", (top[0] as float) > 150.0, str(top[0]))
	_check("route: nothing scraped", (hulls[0] as float) > 0.999, str(hulls[0]))
	# Back to the station he is docked at is nothing to do; home again undocks first.
	r = _submit("local", "travel", {"system": _m.state.galaxy.home_id, "station": "home"})
	_check("route: home accepted while docked", r.ok, r.reason)
	if not r.ok:
		return
	it = Autopilots.of(_m).current("local")
	secs = await _fly(600.0, func() -> bool: return not it.is_active())
	print("MEASURE way home: %.0f s" % secs)
	_check("route: home and docked", it.state == Intent.State.DONE and _m.docked_at == "home",
			"%s %s %s" % [Intent.STATE_NAMES[it.state], it.reason, _m.docked_at])


func _test_helm() -> void:
	var helm := Helm.of(_m)
	_check("helm: there", helm != null, "")
	if helm == null:
		return
	_check("helm: the key has a default", InputMap.has_action(&"fly_there") and not InputMap.action_get_events(&"fly_there").is_empty(), "")
	var listed := KeyHelp.columns()[0].any(func(row: Array) -> bool: return row[1] == "Fly there")
	var box := KeyHelp.box(Vector2(1920, 1080))
	_check("helm: in the F1 list, which still fits", listed and box.end.y <= 1080.0, "%s %s" % [listed, box])
	var g := helm.goal()
	_check("helm: no target means home", _goes(g, "travel", "station", "home"), str(g))
	_m.state.route_target = FAR
	g = helm.goal()
	_check("helm: the set route is the goal", _goes(g, "travel", "system", FAR), str(g))
	var far := Vector3(0.0, 300.0, 3000.0)
	_m.nav.set_point(MapMath.K_FIELD, "field:9", far, "Field", _m.state.current_system)
	g = helm.goal()
	_check("helm: the picked target comes first", _goes(g, "fly_to"), str(g))
	_m.build.enter()
	var r := helm.fly_there()
	_check("helm: not from build mode", not r.ok and r.reason == "Leave build mode first", r.reason)
	_check("helm: a refusal leaves the controls", _m.ctrl.driver == "", _m.ctrl.driver)
	var said := _notes.size()
	var press := InputEventAction.new()
	press.action = &"fly_there"
	press.pressed = true
	helm._unhandled_input(press)
	_check("helm: the key is left to build mode", not helm.active() and _notes.size() == said, str(_notes))
	_m.build.leave()
	await _frames(3)
	r = helm.fly_there()
	_check("helm: flies", r.ok and helm.active() and _m.ctrl.driver == "local" and _m.ctrl.free_cam, r.reason)
	_check("helm: status line", helm.status_line().begins_with("Autopilot: Field") and helm.status_line().ends_with("Any flight key takes over."),
			helm.status_line())
	await _frames(30)
	var move := InputEventMouseMotion.new()
	move.relative = Vector2(300, 0)
	var mode := Input.mouse_mode
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	_m.ctrl._input(move)
	await _frames(3)
	_check("helm: the mouse does not take over", helm.active(), "")
	if Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:   # headless has no mouse to capture
		_check("helm: the mouse looks around", _m.ctrl.free_look.length() > 0.05, str(_m.ctrl.free_look))
	Input.mouse_mode = mode
	var it := helm.intent()
	Input.action_press("thrust_forward")
	await _frames(3)
	Input.action_release("thrust_forward")
	_check("helm: a flight key takes over", not helm.active() and _m.ctrl.driver == "" and not _m.ctrl.free_cam, _m.ctrl.driver)
	_check("helm: the order is cancelled", it.state == Intent.State.CANCELLED, Intent.STATE_NAMES[it.state])
	_check("helm: and it says so", _notes.has("Autopilot off: you have the controls"), str(_notes))
	await _frames(3)
	var key := InputEventAction.new()
	key.action = &"fly_there"
	key.pressed = true
	helm._unhandled_input(key)
	_check("helm: the key starts it", helm.active(), "")
	helm._unhandled_input(key)
	_check("helm: the key again stops it", not helm.active() and _m.ctrl.driver == "", "")
	# A gate as the target: through it. A station: fly and dock.
	var gate := _m.system.gates()[0]
	_m.nav.set_node(MapMath.K_GATE, gate.gate_id, gate, "Gate", _m.state.current_system)
	g = helm.goal()
	_check("helm: a gate means through it", _goes(g, "travel", "system", gate.to_system), str(g))
	_m.nav.set_node(MapMath.K_STATION, "home", _m.station, "Home", _m.state.current_system)
	g = helm.goal()
	_check("helm: a station means dock", _goes(g, "travel", "station", "home"), str(g))
	# Arriving gives the controls back.
	var near := _m.player.global_position + Vector3(0, 250, 0)
	_m.nav.set_point(MapMath.K_FIELD, "field:9", near, "Spot", _m.state.current_system)
	r = helm.fly_there()
	_check("helm: short hop accepted", r.ok, r.reason)
	await _fly(60.0, func() -> bool: return not helm.active())
	_check("helm: hands back on arrival", not helm.active() and _m.ctrl.driver == "", "")
	_check("helm: and says so", (_notes.back() as String).begins_with("Autopilot: "), str(_notes.back()))
	var ship := _m.spawn_ship_here(Blueprints.shuttle(), 0, Transform3D(Basis.IDENTITY, Vector3(0, 900, 0)))
	ship.is_escape = true
	_m.set_player(ship)
	await _frames(2)
	r = helm.fly_there()
	_check("helm: the shuttle has its own", not r.ok and r.reason.begins_with("The shuttle has its own"), r.reason)


## Without a target the key flies home and says so; a course to a system with a station of his ends docked there.
func _test_home() -> void:
	var helm := Helm.of(_m)
	var home := _m.state.galaxy.home_id
	var next := _m.state.galaxy.route(home, FAR, _m.state)[1]
	var r := helm.fly_there()
	_check("home: no target, the key flies", r.ok and helm.active(), r.reason)
	_check("home: and says so", _notes.has("No target: flying home"), str(_notes))
	await _fly(90.0, func() -> bool: return not helm.active())
	_check("home: ends docked at the station", _m.docked_at == "home" and _m.ctrl.driver == "", _m.docked_at)
	r = helm.fly_there()
	_check("home: docked there, it says so", not r.ok and r.reason.begins_with("No target") and r.reason.contains("at home"), r.reason)
	_check("home: and leaves the controls", not helm.active() and _m.ctrl.driver == "", _m.ctrl.driver)
	# A trade run is kept in the save, the navigation target is not: the key goes on to the buyer, before any route.
	var shop := (SystemContent.describe(_m.state.galaxy.get_system(next), _m.state.galaxy).stations[0] as Dictionary)["id"] as String
	Trade.set_run(_m.state, "steel", "s999_0", shop)
	_m.nav.clear()
	_m.state.route_target = FAR
	_check("run: without a target the key flies to the station of the run", _goes(helm.goal(), "travel", "station", shop), str(helm.goal()))
	_m.state.trade_run = {}
	_m.state.route_target = -1
	var post := ""
	for k in 40:
		var pos := Vector3(0.0, 900.0 + 60.0 * k, 0.0).rotated(Vector3.FORWARD, 0.4 * k)
		var res := _m.outposts.found(next, pos, Basis(Vector3.UP, 0.7), Blueprints.station(), "Post")
		if res[0] != "":
			post = res[0] as String
			break
	_check("home: an outpost founded next door", post != "")
	_m.state.route_target = next
	var g := helm.goal()
	_check("home: a route to a system with his station docks there", _goes(g, "travel", "station", post), str(g))
	r = helm.fly_route(next)
	_check("home: the map's button too", r.ok, r.reason)
	await _fly(600.0, func() -> bool: return not helm.active())
	_check("home: the route is done on arrival, it does not lead back later", _m.state.route_target == -1, str(_m.state.route_target))
	_check("home: docked at the outpost", _m.state.current_system == next and _m.docked_at == post, "%d %s" % [_m.state.current_system, _m.docked_at])
	var gate := _m.system.gates().filter(func(x: Gate) -> bool: return x.to_system == home)[0] as Gate
	_m.nav.set_node(MapMath.K_GATE, gate.gate_id, gate, "Gate", next)
	g = helm.goal()
	_check("home: the gate home means the station", _goes(g, "travel", "station", "home"), str(g))
	_m.nav.clear()
	_m.state.route_target = home
	g = helm.goal()
	_check("home: the route home means the station", _goes(g, "travel", "station", "home"), str(g))
	_m.state.route_target = -1
	_m.home_keeper.lost = true
	g = helm.goal()
	_check("home: with the station lost there is no home to fly to", (g.get("why", "") as String).begins_with("No target"), str(g))
	_m.home_keeper.lost = false
	_notes.clear()
	r = helm.fly_there()
	_check("home: from elsewhere the key takes the way home", r.ok and _notes.has("No target: flying home"), "%s %s" % [r.reason, str(_notes)])
	await _fly(600.0, func() -> bool: return not helm.active())
	_check("home: and ends docked", _m.state.current_system == home and _m.docked_at == "home", "%d %s" % [_m.state.current_system, _m.docked_at])


func _test_mine_this() -> void:
	var helm := Helm.of(_m)
	var rock: VoxelBody = null
	for ro: Variant in _m.system.rocks:
		var b := ro as VoxelBody
		if MineExec.ore_cell(b, _m.player.global_position) >= 0 and (rock == null
				or b.com_world().distance_to(_m.player.global_position) < rock.com_world().distance_to(_m.player.global_position)):
			rock = b
	_check("mine: a rock with ore", rock != null, "")
	_m.nav.set_node(MapMath.K_FIELD, "rock:%d" % rock.get_instance_id(), rock, "Asteroid", _m.state.current_system)
	_m.player.mode = Ship.Mode.COMBAT
	var g := helm.goal()
	_check("mine: in combat mode the key flies there", _goes(g, "fly_to"), str(g))
	_m.player.mode = Ship.Mode.MINING
	g = helm.goal()
	_check("mine: in mining mode it mines", _goes(g, "mine"), str(g))
	_m.player.ore_cap = 4.0   # a small hold fills soon
	var r := helm.fly_there()
	_check("mine: accepted", r.ok, r.reason)
	var secs := await _fly(240.0, func() -> bool: return not helm.active())
	print("MEASURE mine this: %.0f s, %.1f ore" % [secs, MineExec.ore_units(_m.player)])
	_check("mine: stops with a full hold", not helm.active() and _m.ctrl.driver == "" and _notes.any(
			func(t: String) -> bool: return t.begins_with("Autopilot: Hold full")), str(_notes))


func _test_stops() -> void:
	var helm := Helm.of(_m)
	_m.state.route_target = FAR
	var r := helm.fly_there()
	_check("stop: flying", r.ok, r.reason)
	await _frames(120)
	_lock_all_lanes()
	await _fly(5.0, func() -> bool: return not helm.active())
	_check("stop: a lane that closes ends it with the reason", not helm.active()
			and _notes.any(func(t: String) -> bool: return t.begins_with("Autopilot stopped: No open route")), str(_notes))
	for l in _m.state.galaxy.links:
		l["state"] = Galaxy.Lane.OPEN
	await _frames(3)
	r = helm.fly_there()
	_check("stop: flying again", r.ok, r.reason)
	await _frames(60)
	# Hit hard: knock out more than half of the hull's cells behind the autopilot's back.
	var p := _m.player
	var cells := p.grid.cells
	var left := p.hull_fraction()
	for i in cells.size():
		if p.hull_fraction() < 0.45:
			break
		if cells[i] != 0:
			p.damage_sphere(p.cell_world(i), 0.6, 100000.0, 1.0, 1.0)
	print("hull after the hit: %.2f (was %.2f)" % [p.hull_fraction(), left])
	await _fly(2.0, func() -> bool: return not helm.active())
	_check("stop: hit hard ends it", not helm.active() and (not p.alive or _notes.any(
			func(t: String) -> bool: return t.begins_with("Autopilot stopped: Hit hard"))), str(_notes))


func _test_capital() -> void:
	var cap := _m.spawn_ship_here(Fleet.blueprint("capital", "", 7), 0,
			Transform3D(Basis.IDENTITY, _m.player.global_position + Vector3(0, 600, 0)))
	_m.set_player(cap)
	await _frames(3)
	var next := _m.state.galaxy.route(0, FAR, _m.state)[1]
	var helm := Helm.of(_m)
	_m.state.route_target = next
	var r := helm.fly_there()
	_check("capital: accepted", r.ok, r.reason)
	if not r.ok:
		return
	var it := helm.intent()
	var secs := await _fly(600.0, func() -> bool: return not helm.active())
	print("MEASURE capital: %.0f s, hull %.3f" % [secs, cap.hull_fraction()])
	_check("capital: through the gate", it.state == Intent.State.DONE and _m.state.current_system == next,
			"%s %s %s" % [Intent.STATE_NAMES[it.state], it.reason, it.phase])
	_check("capital: the ring was not scraped", cap.hull_fraction() > 0.999, str(cap.hull_fraction()))
