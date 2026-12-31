extends SceneTree
## Match, slice 1, orders and eyes: the attack order on a rival base and a rival ship, the base's guns against the
## attacker, what a side sees of the two bases, the base_hit event, the fire policy of two seats (docs/plan-match.md).
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_match_attack.gd
## MATCH_ONLY=a,b runs only the named tests (orders owner fire standoff backoff unstuck report scan eyes plain base_hit sight).

const A := "agent:a"
const B := "agent:b"


class ErrorCount extends Logger:
	var errors: Array[String] = []

	func _log_error(_function: String, file: String, line: int, code: String, rationale: String, _editor_notify: bool,
			error_type: int, _script_backtraces: Array[ScriptBacktrace]) -> void:
		if error_type != ERROR_TYPE_WARNING:
			errors.append("%s:%d %s %s" % [file, line, code, rationale])


var _failed := 0
var _log := ErrorCount.new()
var _main: Main
var _match: StationMatch
var _cmds: Commands
var _scratch := ""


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
	_scratch = OS.get_user_data_dir().path_join("match_attack_saves")
	DirAccess.make_dir_recursive_absolute(_scratch)
	for t: Array in [["orders", _t_orders], ["owner", _t_owner], ["fire", _t_fire], ["standoff", _t_standoff],
			["backoff", _t_backoff], ["unstuck", _t_unstuck], ["report", _t_report],
			["scan", _t_scan], ["eyes", _t_eyes], ["plain", _t_plain], ["base_hit", _t_base_hit], ["sight", _t_sight]]:
		if _want(t[0] as String):
			await (t[1] as Callable).call()
	_check("no script errors in the whole run", _log.errors.is_empty(), "\n".join(_log.errors.slice(0, 5)))
	OS.remove_logger(_log)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers -------------------------------------------------------------------------------------

func _start(seats: Array[String] = [A, B], o := {}) -> void:
	_main = await MpBoot.boot(self, 1, "home", _scratch)
	for id in seats:
		if id != "local":
			Seats.of(_main).add_seat(id, PlayerSession.Kind.AGENT, id.get_slice(":", 1))
	_cmds = Commands.of(_main)
	_match = StationMatch.begin(_main, PackedStringArray(seats), {"ready_s": 0.0}.merged(o, true))
	await _frames(3)


## The endless game: no match, agent seats without a ship.
func _boot_plain(seats: Array[String]) -> void:
	_main = await MpBoot.boot(self, 1, "home", _scratch)
	_main.raid.peaceful = true
	_cmds = Commands.of(_main)
	for id in seats:
		Seats.of(_main).add_seat(id, PlayerSession.Kind.AGENT, id.get_slice(":", 1))


## A ship of the owner's team for `seat`, at `at`, nose along -z.
func _give_ship(seat: String, at: Vector3) -> Ship:
	var s := _main.spawn_ship_here(Blueprints.player(), 0, Transform3D(Basis.IDENTITY, at))
	Seats.of(_main).set_ship(seat, s)
	return s


func _move(s: Ship, at: Vector3, toward: Vector3) -> void:
	s.global_transform = Transform3D(Basis.looking_at(toward - at, Vector3.UP), at)
	s.linear_velocity = Vector3.ZERO
	s.reset_physics_interpolation()


func _row(rows: Variant, id: int) -> Dictionary:
	for r: Variant in (rows as Array):
		if ((r as Dictionary)["id"] as int) == id:
			return r as Dictionary
	return {}


func _nav_row(seat: String, station: Node) -> Dictionary:
	return _row((Observer.of(_main).observe(seat)["nav"] as Dictionary)["stations"], _id(station))


func _contact(seat: String, body: Node) -> Dictionary:
	return _row(Observer.of(_main).observe(seat)["contacts"], _id(body))


func _events(seat: String, kind: String) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for e in Observer.of(_main).events_since(seat, 0):
		if (e["k"] as String) == kind:
			out.append(e)
	return out


## Removes `n` core cells of the base of `side`.
func _cut_core(side: int, n: int) -> void:
	var b := _match.base_of(side)
	var cells: Array[Vector3i] = []
	var i := b.grid.cells.find(Blocks.CORE)
	while i >= 0 and cells.size() < n:
		cells.append(b.grid.coords(i))
		i = b.grid.cells.find(Blocks.CORE, i + 1)
	b.remove_cells(cells)


func _stop() -> void:
	_match = null
	await MpBoot.free_main(_main)


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _id(b: Node) -> int:
	return NetIds.of(_main).id_of(b)


## Puts the ship of side 0 `dist` metres from the centre of mass of the base of side 1, on the line of the start.
func _place(dist: float) -> Ship:
	var s := _match.ships[0]
	var at := _match.base_of(1).com_world()
	s.global_transform = Transform3D(Basis.looking_at(Vector3.RIGHT, Vector3.UP), at + Vector3(-dist, 0, 0))
	s.linear_velocity = Vector3.ZERO
	s.reset_physics_interpolation()
	return s


# --- tests ---------------------------------------------------------------------------------------

func _t_orders() -> void:
	await _start()
	var r := _cmds.submit(A, "attack", {"body": _id(_match.base_of(1))})
	_check("orders: the rival base can be attacked", r.ok, r.code + " " + r.reason)
	r = _cmds.submit(A, "attack", {"body": _id(_match.base_of(0))})
	_check("orders: the own base cannot", not r.ok and r.code == "invalid_target", r.code + " " + r.reason)
	r = _cmds.submit(B, "attack", {"body": _id(_match.ships[0])})
	_check("orders: the rival ship can", r.ok, r.code + " " + r.reason)
	await _stop()


func _t_owner() -> void:
	await _start(["local", B])
	_check("owner: his ship is a side of the match", _main.player == _match.ships[0]
		and _main.player.team == Teams.FIRST_SIDE, str(_main.player.team))
	var r := _cmds.submit(B, "attack", {"body": _id(_main.player)})
	_check("owner: the rival seat may attack his ship", r.ok, r.code + " " + r.reason)
	await _stop()


## The starter lasers reach 350 m: the base answers a ship at the attack order's usual distance.
func _t_fire() -> void:
	for dist: float in [315.0]:
		await _start()
		var s := _place(dist)
		var taken: Array = [0.0]
		var count := func(_source: Node, target: VoxelBody, _layer: int, amount: float, _pos: Vector3) -> void:
			if target == s:
				taken[0] += amount
		Combat.current.hit_landed.connect(count)
		await _frames(60 * 10)
		_check("fire: the base damages a ship at %d m" % int(dist), (taken[0] as float) > 0.0, str(taken))
		Combat.current.hit_landed.disconnect(count)
		await _stop()


## Against a base the attack order holds `standoff_frac` of the gun range.
func _t_standoff() -> void:
	for frac: float in [0.7, 1.0]:
		await _start([A, B], {"standoff_frac": frac})
		var s := _place(FirePolicy.weapon_range(_match.ships[0]) * frac)
		s.invulnerable = false
		var r := _cmds.submit(A, "attack", {"body": _id(_match.base_of(1))})
		await _frames(60 * 8)
		var d := s.global_position.distance_to(_match.base_of(1).com_world()) if is_instance_valid(s) else -1.0
		var want := FirePolicy.weapon_range(s) * frac
		_check("standoff: holds %.2f of the reach" % frac, r.ok and absf(d - want) < 40.0, "%.0f want %.0f" % [d, want])
		await _stop()


## At rest well inside the room kept round a station, the ship leaves it: it braked there for good once.
func _t_unstuck() -> void:
	await _start()
	var s := _match.ships[0]
	var foe := _match.ships[1]
	var base := _match.base_of(0)
	var c := base.com_world()
	var clear := AutopilotCtx.radius_of(base) + s.built_m * 0.5
	_move(s, c + Vector3(clear + 8.0, 0, 0), c + Vector3(2000, 0, 0))
	_move(foe, c + Vector3(clear + 170.0, 0, 0), c)
	foe.freeze = true
	foe.invulnerable = true
	s.invulnerable = true
	var r := _cmds.submit(A, "attack", {"body": _id(foe)})
	var from := s.com_world().distance_to(c)
	var nearest := INF
	for i in 60 * 30:
		await physics_frame
		nearest = minf(nearest, s.com_world().distance_to(c))
	var say := "%s from %.0f m to %.0f m, nearest %.0f" % [r.code, from, s.com_world().distance_to(c), nearest]
	print("unstuck: ", say)
	_check("unstuck: leaves the room round the station", r.ok and s.com_world().distance_to(c) >= clear + AttackExec.STATION_CLEAR_M - 8.0, say)
	_check("unstuck: and does not touch it", nearest >= clear, say)
	await _stop()


## Backing off from a ship never runs into the own station or a rock behind.
func _t_backoff() -> void:
	for what: String in ["station", "rock"]:
		await _start()
		var s := _match.ships[0]
		var foe := _match.ships[1]
		var body: VoxelBody = _match.base_of(0)
		if what == "rock":
			# The rock with the most room round it, so that nothing else hems the ship in.
			var best := -1.0
			for r: Variant in _main.system.rocks:
				var rock := r as VoxelBody
				var room := INF
				for o: Variant in _main.system.rocks:
					if o != rock:
						room = minf(room, rock.com_world().distance_to((o as VoxelBody).com_world()))
				if room > best:
					best = room
					body = rock
		var c := body.com_world()
		var clear := AutopilotCtx.radius_of(body) + s.built_m * 0.5
		_move(s, c + Vector3(clear + 110.0, 0, 0), c + Vector3(2000, 0, 0))
		_move(foe, c + Vector3(clear + 210.0, 0, 0), c)
		foe.freeze = true
		foe.invulnerable = true
		s.invulnerable = true
		var r := _cmds.submit(A, "attack", {"body": _id(foe)})
		var nearest := INF
		for i in 60 * 45:
			await physics_frame
			nearest = minf(nearest, s.com_world().distance_to(c))
		var say := "%s nearest %.0f m, clear beyond %.0f, ends %.0f from the ship" % [r.code, nearest, clear,
			s.global_position.distance_to(foe.global_position)]
		print("backoff: ", say)
		_check("backoff %s: keeps clear" % what, r.ok and nearest >= clear + 5.0, say)
		_check("backoff %s: and still gets away from the ship" % what,
			s.global_position.distance_to(foe.global_position) > 200.0, say)
		await _stop()


## The report counts the enemy guns in range of the own ship, now and where its order takes it.
func _t_report() -> void:
	await _start()
	var s := _match.ships[0]
	var foe := _match.ships[1]
	var base := _match.base_of(1).com_world()
	_move(foe, base + Vector3(-200, 0, 0), s.global_position)
	foe.freeze = true
	foe.invulnerable = true
	await _frames(90)
	var row := _cmds.submit(A, "report", {}).data["ship"] as Dictionary
	_check("report: no base gun reaches the start", (row.get("enemy_guns", {}) as Dictionary).get("base") == 0, str(row))
	_cmds.submit(A, "attack", {"body": _id(_match.base_of(1))})
	await _frames(90)
	row = _cmds.submit(A, "report", {}).data["ship"] as Dictionary
	var goal := row.get("goal", {}) as Dictionary
	var there := goal.get("enemy_guns", {}) as Dictionary
	print("report: now ", row.get("enemy_guns"), " goal ", goal, " own base ", row.get("own_base_m"))
	_check("report: the goal of an attack on the base is in reach of its guns", there.get("base", 0) as int > 0, str(row))
	_move(s, base + Vector3(-500, 0, 0), base)
	await _frames(90)
	row = _cmds.submit(A, "report", {}).data["ship"] as Dictionary
	there = row.get("enemy_guns", {}) as Dictionary
	_check("report: close to the enemy ship its guns are counted", there.get("ship", 0) as int > 0, str(row))
	_check("report: own base distance", (row.get("own_base_m", 0) as int) > 1500, str(row))
	await _stop()


## The fire policy looks for a target for every seat: with one shared scan counter, the first of two seats never did.
func _t_scan() -> void:
	# The endless game: two seats far apart, each with a pirate in front of it.
	await _boot_plain([A, B])
	var ships: Array[Ship] = []
	var pirates: Array[Ship] = []
	for i in 2:
		var at := Vector3(2000.0 * i, 1500, 0)
		ships.append(_give_ship([A, B][i] as String, at))
		var p := Fleet.spawn(_main.system, Fleet.blueprint("corvette", "pirates", 1), 1, "pirates",
			Transform3D(Basis.IDENTITY, at + Vector3(0, 0, -200)))
		_main.system.pirates().append(p)   # the system's pirate list is what Sensors scans
		pirates.append(p)
		_cmds.submit([A, B][i] as String, "fire_policy", {"policy": "free"})
	await _frames(60)
	for i in 2:
		_check("scan: seat %d of 2 has a target within 1 s, no match" % i, ships[i].soft_target == pirates[i],
			str(ships[i].soft_target))
	await _stop()
	# In a match: the two frigates 300 m apart in the middle, out of reach of both bases.
	await _start()
	var at: Array[Vector3] = [Duel.CENTRE + Vector3(-150, 0, 0), Duel.CENTRE + Vector3(150, 0, 0)]
	for i in 2:
		_move(_match.ships[i], at[i], at[1 - i])
		_cmds.submit([A, B][i] as String, "fire_policy", {"policy": "free"})
	await _frames(60)
	for i in 2:
		_check("scan: seat %d of 2 has a target within 1 s, in a match" % i,
			_match.ships[i].soft_target == _match.ships[1 - i], str(_match.ships[i].soft_target))
	await _stop()


## During a match the two bases are the stations, and each side knows which one is its own.
func _t_eyes() -> void:
	await _start()
	var s := _match.ships[0]
	var own := _match.base_of(0)
	var foe := _match.base_of(1)
	var list := Sensors.stations_in_system(s)
	_check("eyes: both bases are stations, the home station is not", list.has(own) and list.has(foe)
		and not list.has(_match.get("_home")), str(list))
	_check("eyes: the enemy base is hostile", Sensors.is_hostile(s, foe))
	_check("eyes: the own base is not", not Sensors.is_hostile(s, own))
	for want: Array in [[A, own, "Your station", false], [A, foe, "Enemy station", true],
			[B, foe, "Your station", false], [B, own, "Enemy station", true]]:
		var n := _nav_row(want[0] as String, want[1] as Station)
		_check("eyes: %s reads '%s' in nav" % [want[0], want[2]], n.get("name") == want[2] and n.get("hostile") == want[3]
			and n.get("core_left") == 27 and n.get("kind") == "base" and n.get("services") == [], str(n))
	for want: Array in [[own, "Your station", false], [foe, "Enemy station", true]]:
		var c := _contact(A, want[0] as Station)
		_check("eyes: contact '%s'" % want[1], c.get("name") == want[1] and c.get("hostile") == want[2]
			and c.get("core_left") == 27 and c.get("kind") == "station", str(c))
	_cut_core(1, 2)
	_check("eyes: the rows count the core down", _nav_row(A, foe).get("core_left") == 25
		and _contact(A, foe).get("core_left") == 25, str(_contact(A, foe)))
	_check("eyes: a far enemy base is a medium threat", _contact(A, foe).get("threat") == "medium", str(_contact(A, foe)))
	var at := foe.com_world() + Vector3(-500, 0, 0)
	_move(s, at, foe.com_world())
	_check("eyes: inside its guns it is a high one", _contact(A, foe).get("threat") == "high", str(_contact(A, foe)))
	# `flee` picks docks from the same list; a base has none, so the ship just runs.
	var r := _cmds.submit(A, "flee", {"from": _id(foe)})
	var d := 0.0
	var trace := PackedStringArray()   # per second: distance and how far the nose points away
	for i in 20:
		await _frames(60)
		var off := s.global_position - foe.com_world()
		d = off.length()
		trace.append("%.0f/%.1f" % [d, (-s.global_transform.basis.z).dot(off.normalized())])
		if d > 600.0:
			break
	print("flee: ", " ".join(trace))
	_check("eyes: flee runs from the enemy base", r.ok and d > 600.0, "%s %.0f m" % [r.code, d])
	await _stop()


## Without a match the home station stays what it was, also for a ship of a duel side.
func _t_plain() -> void:
	await _boot_plain([A])
	var home := _main.station
	var s := _give_ship(A, home.global_position + Vector3(0, 200, 300))
	_check("plain: the home station is a station", Sensors.stations_in_system(s).has(home))
	_check("plain: it is not hostile", not Sensors.is_hostile(s, home))
	var n := _nav_row(A, home)
	_check("plain: its row is unchanged", n.get("name") == "Home station" and n.get("sid") == "home"
		and n.get("kind") == "home" and not n.has("core_left") and n.get("services") == ["cargo", "build"], str(n))
	var c := _contact(A, home)
	_check("plain: its contact is unchanged", c.get("name") == "Home station" and c.get("threat") == "none"
		and not c.has("core_left"), str(c))
	s.team = Teams.FIRST_SIDE
	_check("plain: nor is it hostile to a duel side", not Sensors.is_hostile(s, home))
	await _stop()


## A side follows an enemy ship only while its ship or its base sees it: an order then flies to the last sight and fails,
## and no new order homes on an unseen ship (docs/plan-match.md: a lost contact stays as last seen).
func _t_sight() -> void:
	for name: String in ["attack", "follow"]:
		await _start()
		var mine := _match.ships[0]
		var foe := _match.ships[1]
		var last := mine.global_position + Vector3(0, 0, -900)
		_move(foe, last, mine.global_position)
		var r := _cmds.submit(A, name, {"body": _id(foe)})
		_check("sight: %s on a seen ship" % name, r.ok, r.code + " " + r.reason)
		await _frames(30)
		var far := Duel.CENTRE + Vector3(0, 4500, 0)
		_move(foe, far, mine.global_position)
		var before := mine.global_position.distance_to(last)
		var nearest := before
		var seat := Seats.of(_main).get_seat(A)
		for i in 60:
			await _frames(60)
			nearest = minf(nearest, mine.global_position.distance_to(last))
			if seat.intent.get("state", "") != "active":
				break
		_check("sight: %s ends when the contact is lost" % name, seat.intent.get("state", "") == "failed"
			and str(seat.intent.get("reason", "")).to_lower().contains("contact lost"), str(seat.intent))
		_check("sight: %s does not fly after the unseen ship" % name, mine.global_position.y < last.y + 300.0,
			str(mine.global_position))
		if name == "attack":
			_check("sight: attack flies to where the ship was last seen", nearest < 200.0 and before > 700.0,
				"%.0f m, from %.0f m" % [nearest, before])
			_check("sight: and says so to the seat", not _events(A, "intent_failed").is_empty())
		r = _cmds.submit(A, name, {"body": _id(foe)})
		_check("sight: no new %s on an unseen ship" % name, not r.ok and r.reason.contains("sight"), r.code + " " + r.reason)
		r = _cmds.submit(A, "attack", {"body": _id(_match.base_of(1))})
		_check("sight: the enemy base's place is always known", r.ok, r.code + " " + r.reason)
		await _stop()


## The owner of a base hears that it is hit, at most once in 10 s (`StationMatch` sends it).
func _t_base_hit() -> void:
	await _start()
	_cut_core(1, 1)
	await _frames(3)
	var got := _events(B, "base_hit")
	_check("base_hit: its owner hears it", got.size() == 1 and got[0]["core_left"] == 26, str(got))
	_check("base_hit: the other side does not", _events(A, "base_hit").is_empty())
	_cut_core(1, 1)
	await _frames(3)
	_check("base_hit: not twice in 10 s", _events(B, "base_hit").size() == 1, str(_events(B, "base_hit")))
	await _frames(60 * 10)
	_cut_core(1, 1)
	await _frames(3)
	got = _events(B, "base_hit")
	_check("base_hit: again after 10 s", got.size() == 2 and got[1]["core_left"] == 24, str(got))
	await _stop()
