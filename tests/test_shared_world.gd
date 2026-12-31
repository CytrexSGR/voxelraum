extends SceneTree
## Lane B of docs/plan-server.md (section 5): the SharedWorld node. Realms, bring and stow, loss and return, jumping,
## deliveries, errands, news, the board dictionary.
## Run: tools/slot_godot.sh --audio-driver Dummy --headless --fixed-fps 60 --path . --script tests/test_shared_world.gd
## Lanes A, C and D are stubs or their own suites: nothing here proves saving a realm, the gate or the rocks.

const HZ := 60
const ADA := "agent:ada"
const BO := "agent:bo"
const CY := "agent:cy"
const OWN := "agent:own"

var _failed := 0
var _main: Main
var _w: SharedWorld
var _scratch := ""
var _rows: Array[Dictionary] = []


func _check(what: String, ok: Variant, detail := "") -> void:
	var good := ok as bool
	print("PASS " if good else "FAIL ", what, "" if detail == "" else ": " + detail)
	if not good:
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _run() -> void:
	await process_frame
	_scratch = OS.get_user_data_dir().path_join("test_shared_world")
	DirAccess.make_dir_recursive_absolute(_scratch)
	await _campaign()
	await _boot()
	if _w == null:
		print("failed: ", _failed)
		quit(1)
		return
	await _world_is_made()
	await _neighbours_arrive()
	await _delivery()
	await _stow_and_bring()
	await _errands()
	await _loss()
	await _parked()
	await _wedged()
	await _jammed()
	await _quota()
	_mined_out()
	_looking()
	await _jump()
	await _home_gone()
	await _port()
	print("failed: ", _failed)
	await MpBoot.free_main(_main)
	quit(1 if _failed > 0 else 0)


func _campaign() -> void:
	var m: Main = await MpBoot.boot(self, 1, "home", _scratch)
	_check("campaign: no SharedWorld", SharedWorld.of(m) == null and m.get_node_or_null("SharedWorld") == null)
	_check("campaign: no world command", not Commands.of(m).has_command("errand") and not Commands.of(m).has_command("world"))
	_check("campaign: no F8 and no board in the key list", not InputMap.has_action("world_board") and not InputSetup.listed("world_board"))
	await MpBoot.free_main(m)


func _boot() -> void:
	StartScreen.shown = true
	Main.boot_state = SharedWorld.new_state(1)
	_check("new_state has shared v1", Main.boot_state != null and Main.boot_state.shared.get("v") == 1)
	if Main.boot_state == null:
		return
	SaveGame.dir_override = _scratch
	_main = (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(_main)
	current_scene = _main
	await _frames(10)
	_w = SharedWorld.of(_main)
	_check("world: SharedWorld is there", _w != null)
	if _w != null:
		_w.happened.connect(func(row: Dictionary) -> void: _rows.append(row))


func _world_is_made() -> void:
	var local := _w.realm("local")
	_check("local is a realm", local != null and local.kind == "human" and _w.realms()[0] == local)
	_check("a stranger has no realm", _w.realm("agent:nobody") == null)
	_check("the new world keeps its design", _main.station.design.size() > 100, str(_main.station.design.size()))
	_check("raids come only when called", _main.raid.peaceful and _main.raid.world_rule)
	var cmds := Commands.of(_main)
	_check("errand, deputy and world are registered",
		cmds.has_command("errand") and cmds.has_command("deputy") and cmds.has_command("world"))
	var v := _w.board_view()
	for k: String in ["realms", "ore_left", "ore_full", "raid_can_call", "deputy_rights", "home_back_in_s", "news"]:
		_check("board_view has " + k, v.has(k))
	_check("board_view is JSON-safe", JSON.parse_string(JSON.stringify(v)) is Dictionary and _json_safe(v))


func _neighbours_arrive() -> void:
	for pair: Array in [[ADA, "Ada", "resident"], [BO, "Bo", "resident"], [CY, "Cy", "resident"], [OWN, "Cypher", "deputy"]]:
		var seat := _main.seats.add_seat(pair[0] as String, PlayerSession.Kind.AGENT, pair[1] as String)
		seat.role = pair[2] as String
		seat.connected = true
	await _frames(HZ)
	for id: String in [ADA, BO, CY, OWN]:
		var s := _ship(id)
		_check(id + ": a ship appears", s != null and s.is_inside_tree() and s.alive)
		if s == null:
			continue
		var seat := _main.seats.get_seat(id)
		_check(id + ": docked at home", _main.station.is_docked(s) and seat.docked_at == "home", seat.docked_at)
		_check(id + ": can mine", s.lasers_local.size() >= 1, str(s.lasers_local.size()))
		_check(id + ": no escape shuttle, team 0", not s.ejects and s.team == 0)
		var room := not Main.hull_near(_main.station, s.centre_world(), s.built_m * 0.5)
		_check(id + ": clear of the station", room)
	_check("two miners and a guard frigate", _class(ADA) == "miner" and _class(BO) == "miner" and _class(CY) == "frigate",
		"%s %s %s" % [_class(ADA), _class(BO), _class(CY)])
	_check("the deputy flies a frigate", _class(OWN) == "frigate", _class(OWN))
	_check("the deputy's patron is him", _w.realm(OWN).patron == "local" and _w.realm(ADA).patron == "")
	_check("names and kinds", _w.realm(ADA).display_name == "Ada" and _w.realm(ADA).kind == "agent")
	_check("bring is safe to repeat", _w.bring(ADA) and _ship(ADA) != null)
	_check("bring knows no stranger", not _w.bring("agent:nobody"))
	var here := 0
	for r: Dictionary in _w.board_view()["realms"] as Array:
		if r["here"] as bool:
			here += 1
			_check("%s: a position when here" % r["id"], (r.get("pos", []) as Array).size() == 3)
	_check("board_view: all five are here", here == 5, str(here))
	var wm := Wingmen.of(_main)
	var h := wm.toggle_handover()
	_check("F6 never picks a neighbour or the deputy", not h.ok and h.code == "no_seat", h.code)


func _delivery() -> void:
	var s := _ship(ADA)
	if s == null:
		return
	s.load_hold({Blocks.IRON: 20.0}, {})
	var before := _main.station.storage.get(Economy.IRON_ORE, 0.0) as float
	_rows.clear()
	var cmds := Commands.of(_main)
	var r := cmds.submit(ADA, "move_cargo", {"item": Economy.IRON_ORE, "units": 0.0, "to": "station"}, "seat")
	_check("delivery accepted", r.ok, r.code + " " + r.reason)
	var moved := (_main.station.storage.get(Economy.IRON_ORE, 0.0) as float) - before
	_check("a delivery counts once", absf((_w.realm(ADA).tally.get(Economy.IRON_ORE, 0.0) as float) - moved) < 0.01
		and moved > 0.0 and _rows.size() == 1, "moved %.1f tally %s rows %d" % [moved, str(_w.realm(ADA).tally), _rows.size()])
	cmds.submit(ADA, "move_cargo", {"item": Economy.IRON_ORE, "units": 0.0, "to": "station"}, "seat")
	_check("an empty hold counts nothing", absf((_w.realm(ADA).tally[Economy.IRON_ORE] as float) - moved) < 0.01 and _rows.size() == 1)
	s.load_hold({Blocks.IRON: 5.0}, {})
	cmds.submit(ADA, "move_cargo", {"item": Economy.IRON_ORE, "units": 0.0, "to": "station"}, "seat")
	var sum := _w.realm(ADA).tally[Economy.IRON_ORE] as float
	var mine: Array[Dictionary] = []
	for row in _w.news(0.0):
		if row["who"] == ADA and row["k"] == "delivery":
			mine.append(row)
	_check("news merges deliveries", mine.size() == 1 and absf((mine[0]["n"] as float) - sum) < 0.01, str(mine))
	_check("news has at most 5 rows", _w.news(0.0).size() <= 5 and not _w.news(0.0).is_empty(), str(_w.news(0.0).size()))
	_check("news since the future is empty", _w.news(Time.get_unix_time_from_system() + 60.0).is_empty())


func _stow_and_bring() -> void:
	var s := _ship(ADA)
	if s == null:
		return
	await _damage(s)
	s.load_hold({Blocks.IRON: 7.0}, {Economy.STEEL: 2.0})
	var blocks := s.grid.count
	var hull := s.hull_fraction()
	_check("the test damaged the ship", hull < 1.0 and s.alive, "%.3f" % hull)
	_w.stow(ADA)
	await _frames(2)
	_check("stow frees the body", _main.seats.get_seat(ADA).ship == null and not is_instance_valid(s))
	var ship := _w.realm(ADA).ship
	_check("the ship is in the realm, damage included", ship.has("body") and ship.get("class") == "miner", str(ship.keys()))
	var loaded := _saved_and_loaded(_w.realm(ADA))
	_check("the realm's ship survives a save as it is", str(loaded.ship.get("cargo")) == str(ship.get("cargo")),
		"%s -> %s" % [str(ship.get("cargo")), str(loaded.ship.get("cargo"))])
	_check("stowed is not here", not (_view(ADA)["here"] as bool))
	_w.realm(ADA).ship = loaded.ship   # as a load hands it back
	_check("bring", _w.bring(ADA))
	await _frames(2)
	s = _ship(ADA)
	_check("damage stays", s != null and s.grid.count == blocks and absf(s.hull_fraction() - hull) < 0.01,
		"-" if s == null else "%d/%d %.3f/%.3f" % [s.grid.count, blocks, s.hull_fraction(), hull])
	_check("cargo stays", s != null and absf(s.hold_units(Economy.IRON_ORE) - 7.0) < 0.01 and absf(s.hold_units(Economy.STEEL) - 2.0) < 0.01,
		"-" if s == null else "%s %s" % [str(s.cargo), str(s.goods)])
	# His own realm: the body stays (Main holds it everywhere), parked out of the world.
	var p := _main.player
	await _damage(p)
	p.load_hold({Blocks.IRON: 3.0}, {})
	var phull := p.hull_fraction()
	_w.stow("local")
	await _frames(2)
	_check("local stowed: parked, unseen", is_instance_valid(p) and not p.visible and not (_view("local")["here"] as bool))
	_check("local stowed: the realm has ship, cargo and damage", _w.realm("local").ship.has("body")
		and (_w.realm("local").ship.get("cargo", {}) as Dictionary).has(Blocks.IRON))
	p.global_position += Vector3(900, 0, 0)
	_check("local brought back", _w.bring("local"))
	# Read before a frame passes: at the dock the hold starts to unload on its own.
	var ore := p.hold_units(Economy.IRON_ORE)
	await _frames(2)
	_check("local: at the dock with cargo and damage", _main.player == p and p.visible and _main.station.is_docked(p)
		and absf(ore - 3.0) < 0.01 and absf(p.hull_fraction() - phull) < 0.01,
		"docked %s hull %.3f/%.3f ore %.2f" % [str(_main.station.is_docked(p)), p.hull_fraction(), phull, ore])


func _errands() -> void:
	var cmds := Commands.of(_main)
	var obs := Observer.of(_main)
	var t0 := _main.state.play_time
	var r := cmds.submit("local", "errand", {"who": ADA, "do": "guard"}, "ui")
	_check("his button gives an errand", r.ok, r.code + " " + r.reason)
	var asked := _w.realm(ADA).asked
	_check("asked holds 20 min", asked.get("do") == "guard" and absf((asked.get("until", 0.0) as float) - t0 - 1200.0) < 5.0,
		str(asked))
	var told := false
	for ev: Dictionary in obs.events_since(ADA, 0):
		if ev.get("k") == "errand" and ev.get("do") == "guard":
			told = true
	_check("the neighbour hears it", told)
	_check("a resident gives no errand", cmds.submit(ADA, "errand", {"who": BO, "do": "rest"}, "seat").code == "not_allowed")
	_check("the deputy gives one", cmds.submit(OWN, "errand", {"who": BO, "do": "rest"}, "seat").ok
		and _w.realm(BO).asked.get("do") == "rest")
	_check("no errand for him", not cmds.submit("local", "errand", {"who": "local", "do": "rest"}, "ui").ok)
	_check("no errand for a stranger", _w.ask("agent:nobody", "mine").code == "invalid_target")
	_check("no unknown errand", _w.ask(ADA, "dance").code == "bad_args")
	var w := cmds.submit(ADA, "world", {}, "seat")
	_check("query world", w.ok, w.code + " " + w.reason)
	for k: String in ["ore_left", "quota_left", "room", "asked", "here", "look"]:
		_check("world has " + k, w.data.has(k))
	_check("world: the caller's errand", (w.data.get("asked", {}) as Dictionary).get("do") == "guard")
	var names: Array = []
	for e: Dictionary in w.data.get("here", []) as Array:
		names.append(e["name"])
	_check("world: who is here", names.has("Ada") and names.has("Bo"), str(names))
	_check("world: room for steel", (w.data.get("room", {}) as Dictionary).has(Economy.STEEL))
	_main.state.play_time += 1201.0
	await _frames(HZ)
	_check("an errand ends after 20 min", _w.realm(ADA).asked.is_empty(), str(_w.realm(ADA).asked))
	_check("a resident cannot take the rights", cmds.submit(OWN, "deputy", {"on": false}, "seat").code == "not_allowed")
	_check("deputy off", cmds.submit("local", "deputy", {"on": false}, "ui").ok and _w.realm(OWN).patron == ""
		and not (_w.board_view()["deputy_rights"] as bool))
	_check("without the rights no errand", cmds.submit(OWN, "errand", {"who": BO, "do": "mine"}, "seat").code == "not_allowed")
	cmds.submit("local", "deputy", {"on": true}, "ui")
	_check("deputy on again", _w.realm(OWN).patron == "local" and (_w.board_view()["deputy_rights"] as bool))
	var saved := _w.to_dict()
	_check("to_dict: version, realms, news, rights", saved.get("v") == 1 and (saved.get("realms", []) as Array).size() == 5
		and not (saved.get("news", []) as Array).is_empty() and saved.get("deputy") == true and saved.has("rocks"))
	_check("to_dict snapshots the ships that fly", (_w.realm(BO).ship.get("pos", []) as Array).size() == 3)


func _loss() -> void:
	_w.rules["ships"]["return_after_s"] = 3
	var s := _ship(BO)
	if s == null:
		return
	s.load_hold({Blocks.IRON: 9.0}, {})
	s.destroy()
	await _frames(2)
	_check("a lost ship is gone", _main.seats.get_seat(BO).ship == null and not (_view(BO)["here"] as bool))
	_check("lost: it says when it returns", (_view(BO)["does"] as String).contains("back in"), _view(BO)["does"] as String)
	_check("lost: news", _has_news(BO, "lost"))
	_check("lost: bring waits", not _w.bring(BO))
	await _frames(4 * HZ)
	var back := _ship(BO)
	_check("it returns after the wait, empty and whole", back != null and back != s and back.cargo_used() == 0.0
		and back.hull_fraction() >= 0.999)
	# A miner whose lasers are shot away counts as lost.
	var a := _ship(ADA)
	if a != null:
		while not a.lasers_local.is_empty():
			var at := a.anchor
			for i in a.grid.cells.size():
				if a.grid.cells[i] == Blocks.LASER or a.grid.cells[i] == Blocks.LASER_M:
					a.damage_sphere(a.cell_world(i), 0.4, 100000.0, 1.0, 1.0, null)
					break
			await _frames(1)
			if not is_instance_valid(a) or a.anchor != at:
				break
		await _frames(4)
		_check("a miner without lasers counts as lost", _main.seats.get_seat(ADA).ship == null)
		await _frames(4 * HZ)
		var again := _ship(ADA)
		_check("and returns with lasers", again != null and again.lasers_local.size() >= 1)


func _parked() -> void:
	_w.rules["ships"]["unpark_after_s"] = 1
	var seat := _main.seats.get_seat(CY)
	for i in 3:
		seat.parked = "stuck"
		await _frames(2 * HZ)
		_check("parked %d: unparked after the wait" % (i + 1), seat.parked == "" and _ship(CY) != null, seat.parked)
	seat.parked = "stuck"
	await _frames(2 * HZ)
	_check("parked a fourth time in an hour: stowed until the next start", _ship(CY) == null and seat.parked != "")
	await _frames(2 * HZ)
	_check("and stays stowed", _ship(CY) == null)


## A spot of seed 1 where the straight way home leads into a rock the look-ahead ray passes by (seen in a 1 h run: a
## miner pressed against it for 40 minutes).
func _wedged() -> void:
	_w.stow(ADA)
	await _frames(2)
	_w.realm(ADA).ship = {"class": "miner", "seed": 21}
	_check("wedged: a miner is there", _w.bring(ADA))
	await _frames(2)
	var s := _ship(ADA)
	var seat := _main.seats.get_seat(ADA)
	if s == null:
		return
	var cmds := Commands.of(_main)
	cmds.submit(ADA, "undock", {}, "system")
	Autopilots.of(_main).cancel(ADA)
	var spot := Vector3(5, -5, -178)
	var mid := s.global_basis.inverse() * (s.centre_world() - s.global_position)
	var b := Steer.look_basis(_main.station.com_world() - spot, Basis.IDENTITY)
	s.global_transform = Transform3D(b, spot - b * mid)
	s.linear_velocity = Vector3.ZERO
	s.angular_velocity = Vector3.ZERO
	s.reset_physics_interpolation()
	await _frames(HZ)
	var r := cmds.submit(ADA, "go_dock", {"station": "home"}, "seat")
	_check("wedged: told to dock", r.ok, r.code + " " + r.reason)
	# Like the neighbour does (agents/residents.py): an order that gave up is given again.
	var orders := 1
	var took := 0
	for i in 120:
		if seat.docked_at != "":
			break
		if Autopilots.of(_main).current(ADA) == null:
			cmds.submit(ADA, "go_dock", {"station": "home"}, "seat")
			orders += 1
		await _frames(HZ)
		took += 1
	var say := "%d s, %d orders, at %s, v %.2f" % [took, orders, str(s.centre_world().round()), s.linear_velocity.length()]
	print("wedged: ", say)
	_check("wedged: a neighbour pressing against a rock gets free and docks", seat.docked_at == "home" and orders <= 2, say)


## Held fast by something the engines cannot turn against (run 3 of the review: 1240 s at one spot): the ship must
## push back without waiting for thrust, and the order must end with a reason when that does not help either.
func _jammed() -> void:
	var s := _ship(ADA)
	var seat := _main.seats.get_seat(ADA)
	if s == null:
		return
	var cmds := Commands.of(_main)
	if seat.docked_at != "":
		cmds.submit(ADA, "undock", {}, "system")
	Autopilots.of(_main).cancel(ADA)
	var mid := s.global_basis.inverse() * (s.centre_world() - s.global_position)
	var spot := Vector3(0, 600, 0)
	var away := Steer.look_basis(spot - _main.station.com_world(), Basis.IDENTITY)
	var held := Transform3D(away, spot - away * mid)
	var r := cmds.submit(ADA, "go_dock", {"station": "home"}, "seat")
	_check("jammed: told to dock", r.ok, r.code + " " + r.reason)
	var it := Autopilots.of(_main).current(ADA)
	var backed := false
	for i in 150 * HZ:
		s.global_transform = held
		s.linear_velocity = Vector3.ZERO
		s.angular_velocity = Vector3.ZERO
		await physics_frame
		backed = backed or s.cmd_thrust.z < -0.5
		if it == null or not it.is_active():
			break
	_check("jammed: it pushes back although it never got to thrust forwards", backed)
	_check("jammed: the order ends with a reason", it != null and it.state == Intent.State.FAILED
		and (it.reason.begins_with("Stuck") or it.reason == FlyToExec.STALL_REASON), "" if it == null else "%s %s" % [it.state, it.reason])
	Autopilots.of(_main).cancel(ADA)


## A rock mined to nothing leaves a freed entry behind: the way round the other rocks must still be found.
func _mined_out() -> void:
	var s := _ship(ADA)
	if s == null:
		return
	var rock := _w.rocks().ore_rock(0)
	var c := rock.com_world()
	var reach := Vector3.RIGHT * (AutopilotCtx.radius_of(rock) + FlyToExec.DETOUR_CLEAR_M + 50.0)
	var ctx := AutopilotCtx.new()
	ctx.main = _main
	ctx.ship = s
	var gone := Node3D.new()
	_main.system.rocks.append(gone)
	gone.free()
	var via := FlyToExec.route(ctx, c - reach, c + reach, Sensors.stations_in_system(s))
	_check("mined out: the way round a rock is still found", via != c + reach, str(via))
	_main.system.rocks.pop_back()


## A neighbour that has flown out to look at a rock and stays there is not "idle" on the board.
func _looking() -> void:
	var seat := _main.seats.get_seat(ADA)
	Autopilots.of(_main).cancel(ADA)
	var before := seat.intent
	var dock := seat.docked_at
	seat.docked_at = ""
	seat.intent = {"name": "fly_to", "state": "done"}
	_check("looking: the board says so", _view(ADA)["does"] == "looking at a rock", str(_view(ADA)["does"]))
	seat.intent = {"name": "mine", "state": "failed"}
	_check("looking: any other end is idle", _view(ADA)["does"] == "idle", str(_view(ADA)["does"]))
	seat.intent = before
	seat.docked_at = dock


## A neighbour that may not mine says why, to whoever asks him to.
func _quota() -> void:
	var r := _w.realm(ADA)
	var before := r.quota.duplicate()
	var asked := r.asked.duplicate()
	r.asked = {}
	r.quota = {"from": _main.state.world_time, "units": 100000.0}
	var why := _w.rocks().refusal(r)
	_check("quota: used up", why != "")
	var got := _w.ask(ADA, "mine")
	_check("quota: his Mine button is refused with the reason", not got.ok and got.code == "refused" and got.reason == why,
		got.code + " " + got.reason)
	_check("quota: and not held as his errand", r.asked.is_empty(), str(r.asked))
	_check("quota: the board has the reason", _view(ADA).get("wait", "") == why, str(_view(ADA).get("wait")))
	var data := Commands.of(_main).submit(ADA, "world", {}, "seat").data
	_check("quota: the neighbour reads it", is_zero_approx(data.get("quota_left", -1.0) as float), str(data.get("quota_left")))
	var look := NetIds.of(_main).body(data.get("look", 0) as int)
	_check("quota: and has a rock to look at", look != null and _main.system.rocks.has(look), str(data.get("look")))
	r.quota = before
	r.asked = asked
	_check("quota: no reason once it is free", _view(ADA).get("wait", "x") == "", str(_view(ADA).get("wait")))


## The port ops that are not commands (say and the reads) ask the gate too: a guest hears and sees nothing.
func _port() -> void:
	var path := _scratch.path_join("seats.json")
	var seats := []
	for row: Array in [["person:gus", "guest", "guest-token-0123456789-abcdef"], [BO, "resident", "resident-token-0123456789-abc"]]:
		seats.append({"token": row[2], "seat": row[0], "kind": "agent", "name": row[0], "role": row[1]})
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(JSON.stringify({"seats": seats}))
	f.close()
	var port := SeatPort.of(_main)
	_check("port: listening", port.start(0, false, path) == OK)
	var guest := MpPortClient.new()
	guest.connect_to(port.port())
	var got := await guest.hello("guest-token-0123456789-abcdef")
	_check("port: a guest gets in", got.get("type") == "welcome", str(got).left(200))
	got = await guest.request("say", {"text": "hello", "loud": true})
	var res := got.get("result", {}) as Dictionary
	_check("port: a guest does not speak", res.get("code") == "not_allowed", str(got).left(200))
	for op: Array in [["observe", {}], ["observe_dense", {}], ["wait_for", {"events": [], "timeout_s": 0.0}], ["map", {}],
			["catalog", {}], ["subscribe", {"hz": 1.0}]]:
		got = await guest.request(op[0] as String, op[1] as Dictionary)
		_check("port: a guest may not %s" % op[0], got.get("type") == "error" and got.get("code") == "not_allowed", str(got).left(200))
	got = await guest.request("ping")
	_check("port: ping stays open", got.get("type") == "pong", str(got).left(200))
	var friend := MpPortClient.new()
	friend.connect_to(port.port())
	await friend.hello("resident-token-0123456789-abc")
	got = await friend.request("observe")
	_check("port: a neighbour observes", got.get("type") == "obs", str(got).left(200))
	got = await friend.request("say", {"text": "hello", "loud": true})
	_check("port: and speaks", (got.get("result", {}) as Dictionary).get("ok") == true, str(got).left(200))
	guest.close()
	friend.close()
	port.stop()
	# A neighbour connects before its realm is there (the next poll brings the ship) and reads at once.
	var early := PlayerSession.new()
	early.id = "agent:early"
	for role: String in ["resident", "deputy", "guest", "pilot"]:
		early.role = role
		var shut := [WorldGate.port_refusal(_main, early, "wait_for"), WorldGate.port_refusal(_main, early, "say")]
		var own := ["resident", "deputy"].has(role)
		_check("port: a %s without a realm yet %s" % [role, "is let in" if own else "stays out"],
			shut.all(func(why: String) -> bool: return (why == "") == own), str(shut))


func _jump() -> void:
	var p := _main.player
	var gal := _main.state.galaxy
	var home := gal.home_id
	var placed := false
	for z in p.grid.sz:
		for y in p.grid.sy:
			for x in p.grid.sx:
				if not placed and p.grid.get_at(x, y, z) == Blocks.AIR:
					p.grid.set_at(x, y, z, Blocks.JUMP_DRIVE)
					placed = true
	var target := gal.other_end(gal.links_of(home)[0], home)
	_main.state.visit(target)
	_main.state.jump_cooldown_until = 0.0
	var a := _ship(ADA)
	if a == null:
		return
	a.load_hold({Blocks.IRON: 4.0}, {})
	_check("jump: possible", _main.jump.start_jump(target), _main.jump.can_jump(target))
	await _travel()
	_check("jump: away", not _main.is_home())
	_check("jump: all neighbours are stowed", _ship(ADA) == null and _ship(BO) == null and _ship(OWN) == null)
	_check("jump: nobody comes while he is away", not _w.bring(ADA))
	_check("jump: the board says so", not (_view(ADA)["here"] as bool))
	_main.state.jump_cooldown_until = 0.0
	_check("jump: the way back", _main.jump.start_jump(home), _main.jump.can_jump(home))
	await _travel()
	await _frames(HZ)
	var back := _ship(ADA)
	_check("jump: neighbours are back with their cargo", back != null and _ship(BO) != null and _ship(OWN) != null
		and absf(back.hold_units(Economy.IRON_ORE) - 4.0) < 0.01)


# --- helpers -------------------------------------------------------------------------------------

func _travel() -> void:
	var done: Array[bool] = [false]
	var f := func(_id: int) -> void: done[0] = true
	_main.jump.travel_finished.connect(f)
	var n := 0
	# `travel_finished` comes while the ship still arrives: the next jump is refused until the controller is idle.
	while (not done[0] or _main.jump.state != JumpController.State.IDLE) and n < 90 * HZ:
		await physics_frame
		n += 1
	_main.jump.travel_finished.disconnect(f)


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _ship(id: String) -> Ship:
	var seat := _main.seats.get_seat(id)
	return seat.ship if seat != null and is_instance_valid(seat.ship) else null


func _class(id: String) -> String:
	return _w.realm(id).ship.get("class", "") as String if _w.realm(id) != null else ""


func _view(id: String) -> Dictionary:
	for r: Dictionary in _w.board_view()["realms"] as Array:
		if r["id"] == id:
			return r
	return {"here": false, "does": ""}


func _has_news(who: String, kind: String) -> bool:
	for row in _w.news(0.0):
		if row["who"] == who and row["k"] == kind:
			return true
	return false


## Shoots the cell farthest from the core: damage, not a build edit.
func _damage(s: Ship) -> void:
	var core := s.grid.coords(s.anchor)
	var far := core
	for i in s.grid.cells.size():
		var id := s.grid.cells[i]
		if id != 0 and id != Blocks.LASER and id != Blocks.LASER_M:
			var c := s.grid.coords(i)
			if Vector3(c - core).length_squared() > Vector3(far - core).length_squared():
				far = c
	s.damage_sphere(s.cell_world(s.grid.index(far.x, far.y, far.z)), 0.4 * s.voxel_size, 100000.0, 1.0, 1.0, null)
	await _frames(4)


## The home body is gone for 120 s after its last cell: the neighbours' queries go on meanwhile.
func _home_gone() -> void:
	var st := _main.station
	st.damage_sphere(st.com_world(), 1000.0, 1.0e9, 1.0, 1.0)
	await _frames(4)
	_check("home gone: the body is freed", not is_instance_valid(st))
	var r := Commands.of(_main).submit(ADA, "world", {}, "seat")
	var room := (r.data.get("room", {}) as Dictionary) if r != null and r.ok else {}
	_check("home gone: the world query answers, with no store room", not room.is_empty()
		and room.values().all(func(v: float) -> bool: return v == 0.0), "-" if r == null else str(r.data))
	_check("home gone: the rock keeper still answers", _w.rocks().refusal(_w.realm(ADA)) is String)


static func _saved_and_loaded(r: Realm) -> Realm:
	return Realm.from_dict(JSON.parse_string(JSON.stringify(r.to_dict())) as Dictionary)


func _json_safe(v: Variant) -> bool:
	match typeof(v):
		TYPE_NIL, TYPE_BOOL, TYPE_INT, TYPE_FLOAT, TYPE_STRING:
			return true
		TYPE_ARRAY:
			return (v as Array).all(_json_safe)
		TYPE_DICTIONARY:
			var d := v as Dictionary
			return d.keys().all(func(k: Variant) -> bool: return k is String) and d.values().all(_json_safe)
	return false
