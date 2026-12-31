extends SceneTree
## Match, slice 1 (docs/plan-match.md): two bases, the home station out of the tree, the half-core rule, the time
## limit (fewer ships lost, then core, then station cells), the return of a lost ship, the latch, and the owner as a side
## (seat "local"): a lost frigate is replaced, never by the base shuttle.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_match_rules.gd
## MATCH_ONLY=a,b runs only the named tests (blueprint start core draw time return run human gone arena brake hold
## wedge).

const A := "agent:a"
const B := "agent:b"


class ErrorCount extends Logger:
	var errors: Array[String] = []

	func _log_error(_function: String, file: String, line: int, code: String, rationale: String, _editor_notify: bool,
			error_type: int, _script_backtraces: Array[ScriptBacktrace]) -> void:
		if error_type != ERROR_TYPE_WARNING:
			errors.append("%s:%d %s %s" % [file, line, code, rationale])


var _failed := 0
var _main: Main
var _match: StationMatch
var _scratch := ""
var _over: Array[Dictionary] = []
var _log := ErrorCount.new()


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	OS.add_logger(_log)
	_run.call_deferred()


func _want(name: String) -> bool:
	var only := OS.get_environment("MATCH_ONLY")
	return only == "" or only.split(",").has(name)


func _run() -> void:
	await process_frame
	InputSetup.install()
	_scratch = OS.get_user_data_dir().path_join("match_rules_saves")
	DirAccess.make_dir_recursive_absolute(_scratch)
	if _want("blueprint"):
		_t_blueprint()
	for t: Array in [["start", _t_start], ["core", _t_core], ["draw", _t_draw], ["time", _t_time], ["return", _t_return],
			["run", _t_run], ["cannons", _t_cannons], ["human", _t_human], ["gone", _t_gone], ["arena", _t_arena], ["brake", _t_brake], ["hold", _t_hold],
			["wedge", _t_wedge]]:
		if _want(t[0] as String):
			await (t[1] as Callable).call()
	_check("no script errors in the whole run", _log.errors.is_empty(), "\n".join(_log.errors.slice(0, 5)))
	OS.remove_logger(_log)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers -------------------------------------------------------------------------------------

func _start(o := {}) -> void:
	_main = await MpBoot.boot(self, 1, "home", _scratch)
	for id: String in [A, B]:
		Seats.of(_main).add_seat(id, PlayerSession.Kind.AGENT, id.get_slice(":", 1))
	_over.clear()
	_match = StationMatch.begin(_main, PackedStringArray([A, B]), {"ready_s": 0.0}.merged(o, true))
	_match.match_over.connect(func(info: Dictionary) -> void: _over.append(info))
	await _frames(3)


func _stop() -> void:
	_match = null
	await MpBoot.free_main(_main)


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


## Removes `n` core cells of the base of `side`.
func _cut_core(side: int, n: int) -> void:
	var b := _match.base_of(side)
	var cells: Array[Vector3i] = []
	var i := b.grid.cells.find(Blocks.CORE)
	while i >= 0 and cells.size() < n:
		cells.append(b.grid.coords(i))
		i = b.grid.cells.find(Blocks.CORE, i + 1)
	b.remove_cells(cells)


## Shoots away most of the ship of `side`: lost by the match's rule.
func _wreck_ship(side: int) -> void:
	var s := _match.ships[side]
	var cells: Array[Vector3i] = []
	var g := s.grid
	for i in g.cells.size():
		if g.cells[i] != 0 and g.cells[i] != Blocks.CORE and cells.size() < int(g.count * 0.8):
			cells.append(g.coords(i))
	s.remove_cells(cells)


## Shoots away nearly all of the ship of `side`: below the share at which the ship disables itself, so `disabled` fires
## before the match has looked (the signal the escape shuttle listens to).
func _turret_systems(s: Ship) -> int:
	return s.find_children("*", "TurretSystem", false, false).filter(
		func(n: Node) -> bool: return not n.is_queued_for_deletion()).size()


func _press(action: String) -> void:
	for down: bool in [true, false]:
		var e := InputEventAction.new()
		e.action = action
		e.pressed = down
		Input.parse_input_event(e)
		await process_frame
	await _frames(2)


# --- tests ---------------------------------------------------------------------------------------

func _t_blueprint() -> void:
	var bp := MatchBase.blueprint()
	var g := bp["grid"] as VoxelGrid
	var plain := Blueprints.station()["grid"] as VoxelGrid
	_check("blueprint: 27 core cells", g.count_of(Blocks.CORE) == 27, str(g.count_of(Blocks.CORE)))
	_check("blueprint: cannon_m on top of the starter station", g.count_of(Blocks.CANNON_M) > 0
		and plain.count_of(Blocks.CANNON_M) == 0, str(g.count_of(Blocks.CANNON_M)))
	_check("blueprint: the starter's lasers stay", g.count_of(Blocks.TURRET) == plain.count_of(Blocks.TURRET))


func _t_start() -> void:
	_check("start: no match before begin", StationMatch.of(null) == null)
	await _start()
	var home := _match.get("_home") as Station
	_check("start: of() finds the match", StationMatch.of(_main) == _match)
	_check("start: the latch is on Main", _main.has_meta(StationMatch.LATCH))
	_check("start: the home station is out of the tree", home != null and not home.is_inside_tree())
	_check("start: hud and panel forget it", _main.hud.station == null and _main.station_panel.station == null)
	var a := _match.base_of(0)
	var b := _match.base_of(1)
	_check("start: two bases 2.5 km apart", a != null and b != null
		and absf(a.global_position.distance_to(b.global_position) - 2500.0) < 1.0)
	_check("start: each side on a team of its own", a.team == Teams.FIRST_SIDE and b.team == Teams.FIRST_SIDE + 1,
		"%d %d" % [a.team, b.team])
	_check("start: empty storage", a.storage.values().all(func(v: float) -> bool: return v == 0.0), str(a.storage))
	var ts := a.get_node_or_null("TurretSystem") as TurretSystem
	_check("start: the base has turrets of its own team, the starter's lasers and no cannon (data/match/rules.json)",
		ts != null and ts.team == a.team and not ts.weapon_ids.has("cannon_m") and ts.weapon_ids.has("laser_m"),
		str(ts.weapon_ids if ts != null else []))
	_check("start: the rules file sets the limit", _match.opts["core_lose"] == 16 and typeof(_match.opts["core_lose"]) == TYPE_INT,
		str(_match.opts["core_lose"]))
	_check("start: fight runs", _match.phase == Duel.Phase.FIGHT)
	var f := _match.facts()
	_check("start: facts", f["core"] == [27, 27] and f["ends"] == 600.0 and f["back_in"] == [0.0, 0.0], str(f))
	_check("start: sides", _match.side_of(A) == 0 and _match.side_of(B) == 1 and _match.side_of("local") == -1)
	for side in 2:
		var d := _match.ships[side].global_position.distance_to(_match.base_of(side).global_position)
		var to_enemy := _match.ships[side].global_position.distance_to(_match.base_of(1 - side).global_position)
		_check("start: ship %d 300 m before its base" % side, absf(d - 300.0) < 5.0 and to_enemy < 2500.0 - 200.0,
			"%.0f %.0f" % [d, to_enemy])
	# The siege was measured with ships as tough as the game's own (docs/plan-match.md, step 0); the duel's tenth is its own.
	var plain := Fleet.spawn(_main.system, Fleet.blueprint("frigate", "shipwrights", 1), Teams.FIRST_SIDE, "",
		Transform3D(Basis(), Vector3(0, 3000, 0)))
	_check("start: the match frigates are as tough as the game's frigates",
		is_equal_approx(_match.ships[0].toughness, plain.toughness)
		and is_equal_approx(_match.ships[1].toughness, plain.toughness), "%s %s" % [_match.ships[0].toughness, plain.toughness])
	plain.queue_free()
	_match.queue_free()
	await _frames(3)
	_check("start: the latch stays without the match", _main.has_meta(StationMatch.LATCH))
	_check("start: the home station is freed with the match", not is_instance_valid(home))
	await _stop()


func _t_core() -> void:
	await _start()
	_cut_core(1, 10)
	await _frames(3)
	_check("core: 17 left goes on", _match.phase == Duel.Phase.FIGHT and _match.core_left(1) == 17 and _over.is_empty(),
		str(_match.facts()))
	_cut_core(1, 1)
	await _frames(3)
	_check("core: 16 left is over, side 0 wins", _match.phase == Duel.Phase.DONE and _over.size() == 1
		and _over[0]["winner"] == A and _over[0]["reason"] == "core", str(_over))
	_check("core: seconds in the result", _over.size() == 1 and (_over[0]["seconds"] as float) > 0.0)
	await _stop()


func _t_draw() -> void:
	await _start()
	_cut_core(0, 14)
	_cut_core(1, 14)
	await _frames(3)
	_check("draw: both bases in the same tick", _over.size() == 1 and _over[0]["winner"] == "" and _over[0]["reason"] == "draw",
		str(_over))
	await _stop()


func _t_time() -> void:
	await _start({"round_s": 3.0})
	_cut_core(0, 2)
	await _frames(200)
	_check("time: more core wins", _over.size() == 1 and _over[0]["winner"] == B and _over[0]["reason"] == "time", str(_over))
	await _stop()
	await _start({"round_s": 3.0})
	var b := _match.base_of(0)
	b.remove_cells([b.grid.coords(b.grid.cells.find(Blocks.ARMOR))] as Array[Vector3i])
	await _frames(200)
	_check("time: same core, more station cells win", _over.size() == 1 and _over[0]["winner"] == B
		and _over[0]["reason"] == "time", str(_over))
	await _stop()
	await _start({"round_s": 3.0})
	await _frames(200)
	_check("time: nothing lost is a draw", _over.size() == 1 and _over[0]["winner"] == "" and _over[0]["reason"] == "draw",
		str(_over))
	await _stop()
	# Ships lost come before the core: a guard that held its station wins against an attacker who only scratched it.
	await _start({"round_s": 3.0})
	_cut_core(0, 2)
	_wreck_ship(1)
	await _frames(3)
	_check("time: facts count the lost ships", _match.facts().get("lost", []) == [0, 1], str(_match.facts()))
	await _frames(200)
	_check("time: fewer ships lost wins, before the core", _over.size() == 1 and _over[0]["winner"] == A
		and _over[0]["reason"] == "time" and _over[0].get("lost", []) == [0, 1], str(_over))
	await _stop()
	await _start({"round_s": 3.0})
	_cut_core(0, 2)
	_wreck_ship(0)
	_wreck_ship(1)
	await _frames(200)
	_check("time: as many ships lost, more core wins", _over.size() == 1 and _over[0]["winner"] == B
		and _over[0]["reason"] == "time", str(_over))
	await _stop()


func _t_return() -> void:
	await _start()
	var lost: Array = []
	_match.ship_lost.connect(func(side: int, back: float) -> void: lost.append([side, back]))
	_wreck_ship(1)
	await _frames(3)
	_check("return: the ship is lost", lost == [[1, 30.0]] and _match.ships[1] == null
		and Seats.of(_main).get_seat(B).ship == null, str(lost))
	await _frames(int(29.0 * 60))
	_check("return: not before 30 s", _match.ships[1] == null, str(_match.facts()))
	await _frames(int(1.5 * 60))
	var s := _match.ships[1]
	_check("return: back after 30 s, bound to the seat", s != null and Seats.of(_main).get_seat(B).ship == s)
	if s != null:
		var base := _match.base_of(1).global_position
		var enemy := _match.base_of(0).global_position
		var d := s.global_position.distance_to(base)
		var off := s.global_position - base
		_check("return: 100 m behind its base and 60 m above", absf(Vector2(off.x, off.z).length() - 100.0) < 10.0
			and absf(off.y - 60.0) < 10.0 and s.global_position.distance_to(enemy) > 2550.0, "%s %.0f" % [off, d])
		_check("return: whole and armed", s.hull_fraction() > 0.99 and Duel.armed(s))
		var r := Commands.of(_main).submit(B, "attack", {"body": NetIds.of(_main).id_of(_match.base_of(0))})
		await _frames(60 * 40)
		var gone := s.global_position.distance_to(base) if is_instance_valid(s) else -1.0
		_check("return: the autopilot gets it past its own station", r.ok and gone > 400.0, "%.0f m" % gone)
	await _stop()


## A frigate without its cannons cannot hurt a base; its turrets and missiles must not keep it in the match as a wreck.
func _t_cannons() -> void:
	await _start()
	var s := _match.ships[1]
	var g := s.grid
	var guns: Array[Vector3i] = []
	for i in g.cells.size():
		if g.cells[i] == Blocks.CANNON_S:
			guns.append(g.coords(i))
	_check("cannons: the frigate has two or more, and other weapons", guns.size() >= 2 and Duel.armed(s), str(guns.size()))
	s.remove_cells(guns.slice(1))
	await _frames(3)
	_check("cannons: one left is still in", _match.ships[1] == s, str(_match.facts()))
	s.remove_cells(guns.slice(0, 1))
	await _frames(3)
	_check("cannons: none left is a lost ship", _match.ships[1] == null and _match.facts().get("lost", []) == [0, 1]
		and _match.loss_of(1).get("why", "") == "disarmed", "%s %s" % [_match.facts(), _match.loss_of(1)])
	await _stop()


func _t_run() -> void:
	_log.errors.clear()
	await _start()
	await _frames(60 * 60)
	_check("run: 60 s without a script error", _log.errors.is_empty(), "\n".join(_log.errors.slice(0, 5)))
	_check("run: still on", _match.phase == Duel.Phase.FIGHT, str(_match.facts()))
	await _stop()


## The owner flies one side. `Main.set_player` wires his ship to the base shuttle, the eject key and the build key;
## none of that may act on a match frigate.
func _t_human() -> void:
	_log.errors.clear()
	_main = await MpBoot.boot(self, 1, "home", _scratch)
	Seats.of(_main).add_seat(B, PlayerSession.Kind.AGENT, "b")
	var own := _main.player
	_match = StationMatch.begin(_main, PackedStringArray(["local", B]))
	_check("human: ready_s is 10 with the owner as a side", _match.opts["ready_s"] == 10.0, str(_match.opts["ready_s"]))
	_check("human: the latch is on Main", _main.has_meta(StationMatch.LATCH))
	await _frames(3)
	for id: String in ["local", B]:
		Commands.of(_main).submit(id, "ready", {})
	await _frames(3)
	_check("human: fight runs", _match.phase == Duel.Phase.FIGHT)
	_check("human: the owner flies a match frigate", _main.player != own and _main.player == _match.ships[0])
	_check("human: this game has an escape shuttle", _main.escape != null)
	_check("human: one turret system per ship, the same for both sides", _turret_systems(_match.ships[0]) == 1
		and _turret_systems(_match.ships[1]) == 1, "%d %d" % [_turret_systems(_match.ships[0]),
		_turret_systems(_match.ships[1])])
	var ship_record := _main.state.ship.duplicate(true)

	await _press("build_toggle")
	_check("human: no build mode in a match", not _main.build.active)
	if _main.build.active:
		_main.build.leave()

	Input.action_press("eject")
	await _frames(int(2.5 * 60))
	Input.action_release("eject")
	_check("human: holding the eject key launches no shuttle", not _main.escape.active() and _match.ships[0] != null
		and _main.player == _match.ships[0] and _match.phase == Duel.Phase.FIGHT, str(_match.facts()))
	var r := Commands.of(_main).submit("local", "eject", {})
	_check("human: the eject command is refused", not r.ok and not _main.escape.active(), str(r.to_dict()))

	# The screens that read the home station, while it is out of the tree.
	for action: String in ["system_map", "galaxy_map", "mission_log", "raid_report"]:
		await _press(action)
		await _frames(20)
		if action == "system_map":
			_check("human: the system map opens without the home station", _main.system_map.is_open())
		elif action == "galaxy_map":
			_check("human: the galaxy map opens without the home station", _main.galaxy_map.is_open())
		await _press(action)

	for n in 2:
		var old := _match.ships[0]
		# As combat does it: the ship finds itself disabled in its own tick, before the match looks. Anything of `Main`
		# still on the signal would launch the shuttle here.
		old.alive = false
		old.disabled.emit("core")
		await _frames(3)
		_check("human %d: the loss counts" % n, _match.facts()["lost"] == [n + 1, 0], str(_match.facts()))
		_check("human %d: no shuttle" % n, not _main.escape.active() and _main.escape.shuttle == null
			and not _main.player.is_escape)
		await _frames(31 * 60)
		var s := _match.ships[0]
		_check("human %d: a new frigate after 30 s, the owner flies it" % n, s != null and s != old and s.alive
			and _main.player == s and Seats.of(_main).local_seat().ship == s and not s.is_escape)
		_check("human %d: still one turret system" % n, s != null and _turret_systems(s) == 1)
	_check("human: his ship record is untouched", _main.state.ship == ship_record and _main.state.escape.is_empty())
	_check("human: over a minute without a script error", _log.errors.is_empty(), "\n".join(_log.errors.slice(0, 5)))
	await _stop()


## A seat that is removed (gone for longer than the port waits) gives up, also while the other ship is lost.
func _t_gone() -> void:
	_log.errors.clear()
	await _start()
	_wreck_ship(0)
	await _frames(3)
	Seats.of(_main).remove_seat(B)
	await _frames(3)
	_check("gone: the other side wins", _match.phase == Duel.Phase.DONE and _over.size() == 1 and _over[0]["winner"] == A
		and _over[0]["reason"] == "gone" and (_over[0].get("seconds", 0.0) as float) > 0.0
		and _over[0].get("lost", []) == [1, 0], str(_over))
	await _frames(60)
	_check("gone: without a script error, over once", _log.errors.is_empty() and _over.size() == 1,
		"\n".join(_log.errors.slice(0, 5)))
	await _stop()


## The duel's arena holds a ship back; a match has no rule that takes a side out for leaving it, so it says none.
func _t_arena() -> void:
	await _start()
	_match.ships[0].global_position = Duel.CENTRE + Vector3(0, 0, (_match.opts["arena_m"] as float) + 300.0)
	_match.ships[0].reset_physics_interpolation()
	await _frames(30)
	var warned := Observer.of(_main).events_since(A, 0).filter(
		func(e: Dictionary) -> bool: return JSON.stringify(e).contains("arena"))
	_check("arena: no threat of a lost round", warned.is_empty(), str(warned))
	await _stop()


## The owner as a side, with the real input actions from here on.
func _start_owner(o := {}) -> void:
	_main = await MpBoot.boot(self, 1, "home", _scratch)
	Seats.of(_main).add_seat(B, PlayerSession.Kind.AGENT, "b")
	_match = StationMatch.begin(_main, PackedStringArray(["local", B]), {"ready_s": 0.0}.merged(o, true))
	await _frames(5)


## The most distance from the arena's centre in `n` ticks.
func _farthest(s: Ship, n: int) -> float:
	var far := 0.0
	for i in n:
		await physics_frame
		far = maxf(far, s.global_position.distance_to(Duel.CENTRE))
	return far


## The owner's helm writes the brake after the match did: the arena must stop him like it stops an agent.
func _t_brake() -> void:
	await _start_owner()
	var s := _match.ships[0]
	var r := _match.opts["arena_m"] as float
	var out := -s.global_transform.basis.z
	s.global_position = Duel.CENTRE + out * (r * 0.6)   # a frigate needs kilometres to stop: from rest
	s.reset_physics_interpolation()
	Input.action_press("thrust_forward")
	Input.action_press("boost")
	var far: float = await _farthest(s, 60 * 200)
	Input.action_release("thrust_forward")
	Input.action_release("boost")
	_check("brake: the owner's thrust ends inside the arena", far < r, "%.0f m of %.0f" % [far, r])
	var edge := s.global_position.distance_to(Duel.CENTRE)
	Input.action_press("thrust_back")
	await _frames(60 * 30)
	Input.action_release("thrust_back")
	_check("brake: and he can still fly back", s.global_position.distance_to(Duel.CENTRE) < edge - 100.0,
		"%.0f m from %.0f" % [s.global_position.distance_to(Duel.CENTRE), edge])
	await _stop()


## Before the round begins nobody moves: the agents get no orders, the owner's thrust does nothing.
func _t_hold() -> void:
	await _start_owner({"ready_s": 10.0})
	var s := _match.ships[0]
	var at := s.global_position
	Input.action_press("thrust_forward")
	Input.action_press("boost")
	await _frames(60 * 6)
	_check("hold: the owner does not fly before the start", _match.phase == Duel.Phase.WAITING
		and s.global_position.distance_to(at) < 3.0, "%.1f m, phase %d" % [s.global_position.distance_to(at), _match.phase])
	await _frames(60 * 8)
	_check("hold: and does once it runs", _match.phase == Duel.Phase.FIGHT and s.global_position.distance_to(at) > 8.0,
		"%.1f m, phase %d" % [s.global_position.distance_to(at), _match.phase])
	Input.action_release("thrust_forward")
	Input.action_release("boost")
	await _stop()


## A ship rammed into a base can interlock with it: what flies away from it gets free.
func _t_wedge() -> void:
	for off: Vector2 in [Vector2(8, 0), Vector2(0, 4)]:
		await _start_owner()
		var s := _match.ships[0]
		var at := _match.base_of(1).com_world()
		s.global_transform = Transform3D(Basis.looking_at(Vector3.RIGHT, Vector3.UP), at + Vector3(-160, off.x, off.y))
		s.linear_velocity = Vector3(87, 0, 0)
		s.reset_physics_interpolation()
		s.invulnerable = true   # the base's guns are not what this is about
		await _frames(2)
		Input.action_press("thrust_forward")
		Input.action_press("boost")
		await _frames(60 * 32)
		Input.action_release("thrust_forward")
		var hit := s.global_position
		_check("wedge %s: control, the ship hangs at the base" % off, hit.distance_to(at) < 80.0, str(hit - at))
		Input.action_press("thrust_back")
		await _frames(60 * 13)
		Input.action_release("thrust_back")
		Input.action_release("boost")
		var away := s.com_world().distance_to(_match.base_of(1).com_world())
		_check("wedge %s: flying away gets it free" % off, away > 85.0 and s.linear_velocity.length() > 2.0,
			"%.1f m from the base at %.1f m/s" % [away, s.linear_velocity.length()])
		await _stop()
