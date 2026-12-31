extends SceneTree
## Two player sides in one game (tools/mp_host.gd --duel): hostile teams, the attack order between them, rounds that end
## before anybody dies, and what one seat says reaching the other.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_mp_duel.gd
## DUEL_ONLY=a,b runs only the named tests (sides attack armed cockpit round disarmed time away flee gone match hear watch).

const A := "agent:a"
const B := "agent:b"
const W := "agent:wing"
const V := "agent:wing2"
const NAMES: Array[String] = [A, B, W, V]

var _failed := 0
var _main: Main
var _port: SeatPort
var _cmds: Commands
var _duel: Duel
var _scratch := ""
var _tokens_path := ""
var _clients: Array[MpPortClient] = []


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _want(name: String) -> bool:
	var only := OS.get_environment("DUEL_ONLY")
	return only == "" or only.split(",").has(name)


func _run() -> void:
	await process_frame
	InputSetup.install()
	_scratch = OS.get_user_data_dir().path_join("mp_duel_saves")
	DirAccess.make_dir_recursive_absolute(_scratch)
	_tokens_path = _scratch.path_join("tokens.json")
	var rows: Array = []
	for i in NAMES.size():
		rows.append({"token": _token(NAMES[i]), "seat": NAMES[i], "kind": "agent", "name": ["Ada", "Bo", "Wing", "Wing2"][i],
			"role": "pilot" if i < 2 else "wingman"})
	var f := FileAccess.open(_tokens_path, FileAccess.WRITE)
	f.store_string(JSON.stringify({"seats": rows}))
	f.close()
	for t: Array in [["sides", _t_sides], ["attack", _t_attack], ["armed", _t_armed], ["cockpit", _t_cockpit], ["round", _t_round], ["disarmed", _t_disarmed],
			["time", _t_time], ["away", _t_away], ["flee", _t_flee], ["gone", _t_gone], ["match", _t_match], ["hear", _t_hear], ["watch", _t_watch]]:
		if _want(t[0] as String):
			await _boot()
			await (t[1] as Callable).call()
			await _unboot()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers -------------------------------------------------------------------------------------

static func _token(seat: String) -> String:
	return "duel-test-" + seat.replace(":", "-").rpad(24, "x")


func _boot() -> void:
	_main = await MpBoot.boot(self, 1, "home", _scratch)
	_port = SeatPort.of(_main)
	_cmds = Commands.of(_main)
	_check("setup: the port opens", _port.start(0, false, _tokens_path) == OK)


func _unboot() -> void:
	for c in _clients:
		c.peer.close()
	_clients.clear()
	_duel = null
	_port.stop()
	await MpBoot.free_main(_main)


func _connect(seat: String) -> MpPortClient:
	var c := MpPortClient.new()
	c.connect_to(_port.port())
	_clients.append(c)
	var w := await c.hello(_token(seat))
	if w.get("type", "") != "welcome":
		push_warning("hello failed: %s" % str(w))
	await _frames(3)
	return c


## A duel between A and B with both seats connected and the first round running.
func _start_duel(opts := {}) -> void:
	_duel = Duel.start(_main, PackedStringArray([A, B]), opts)
	await _connect(A)
	await _connect(B)
	_cmds.submit(A, "ready", {})
	_cmds.submit(B, "ready", {})
	await _frames(3)


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _ship(seat: String) -> Ship:
	return _main.seats.get_seat(seat).ship


func _id(b: Node) -> int:
	return NetIds.of(_main).id_of(b)


func _events(seat: String, kind: String) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for e in Observer.of(_main).events.since(seat, 0):
		if e["k"] == kind:
			out.append(e)
	return out


func _phase_events(seat: String, phase: String) -> Array[Dictionary]:
	return _events(seat, "duel").filter(func(e: Dictionary) -> bool: return e["phase"] == phase)


func _attack(seat: String, target: Ship) -> CmdResult:
	return _cmds.submit(seat, "attack", {"body": _id(target)})


## Puts `s` at `at`, at rest.
func _put(s: Ship, at: Vector3) -> void:
	s.global_position = at
	s.linear_velocity = Vector3.ZERO
	s.angular_velocity = Vector3.ZERO
	s.reset_physics_interpolation()


## Takes `s` down to the hull `frac` without cutting blocks off (a cut ship can come apart).
func _wear(s: Ship, frac: float) -> void:
	s.hp_lost = (1.0 - frac) * s.initial_hp


# --- tests ---------------------------------------------------------------------------------------

func _t_sides() -> void:
	await _start_duel()
	var a := _ship(A)
	var b := _ship(B)
	_check("sides: both seats have a ship", a != null and b != null and a != b)
	if a == null or b == null:
		return
	_check("sides: same class and blocks", a.class_id == "frigate" and b.class_id == "frigate" and a.grid.count == b.grid.count,
		"%s/%s %d/%d" % [a.class_id, b.class_id, a.grid.count, b.grid.count])
	# At the game's own toughness two frigates are still at 0.86 after ten minutes: no round would ever end on a hull.
	var plain := maxf(Loadouts.class_num("frigate", "toughness"), 0.05)
	_check("sides: a duel ship is a tenth as tough as in the game", is_equal_approx(a.toughness, plain * 0.1)
		and is_equal_approx(b.toughness, a.toughness), "%.3f %.3f of %.3f" % [a.toughness, b.toughness, plain])
	var d := a.global_position.distance_to(b.global_position)
	_check("sides: about 2.5 km apart", d > 2200.0 and d < 2600.0, str(d))
	_check("sides: facing each other", a.forward().dot((b.global_position - a.global_position).normalized()) > 0.99
		and b.forward().dot((a.global_position - b.global_position).normalized()) > 0.99)
	for pair: Array in [[a.team, b.team], [b.team, a.team], [a.team, Teams.PLAYER], [Teams.PLAYER, b.team], [a.team, Teams.PIRATES],
			[a.team, Teams.FIRST_FACTION], [Teams.FIRST_FACTION, b.team]]:
		_check("sides: team %d is hostile to %d" % pair, Teams.hostile(pair[0] as int, pair[1] as int))
	_check("sides: a team is not hostile to itself", not Teams.hostile(a.team, a.team))
	_check("sides: nothing else flies here", _main.system.ships().filter(func(s: Ship) -> bool:
		return s != a and s != b and s != _main.player).is_empty())
	_check("sides: observer marks the other hostile", _contact(A, b).get("hostile", false) == true, str(_contact(A, b)))
	_check("sides: and the other way", _contact(B, a).get("hostile", false) == true, str(_contact(B, a)))
	_check("sides: the HUD marks them hostile", _main.hud._is_hostile_ship(a) and _main.hud._is_hostile_ship(b))
	# Turrets fire on their own, without an order; a missile of one side is a threat to the other's point defence.
	_cmds.submit(A, "fire_policy", {"policy": "hold"})
	_cmds.submit(B, "fire_policy", {"policy": "hold"})
	var missile: WeaponDef = Weapons.get_def("missile_s")
	var mid := _main.combat.launch_missile(missile, a.global_position + Vector3(20, 0, 0), Vector3.RIGHT, Vector3.ZERO, a.team, a, b, 1.0)
	await _frames(2)
	_check("sides: the missile is hostile to the other side", _main.combat.hostile_missiles(b.team, b.global_position, 5000.0).has(mid))
	_check("sides: and not to its own", not _main.combat.hostile_missiles(a.team, a.global_position, 5000.0).has(mid))
	_main.combat.missiles.clear()
	_put(a, Vector3(-150, 200, -150))
	_put(b, Vector3(150, 200, -150))
	var before := [a.hull_fraction() + _shield(a), b.hull_fraction() + _shield(b)]
	await _frames(600)
	_check("sides: the turrets fire on the other side unasked",
		a.hull_fraction() + _shield(a) < (before[0] as float) - 0.001 and b.hull_fraction() + _shield(b) < (before[1] as float) - 0.001,
		"%s %.3f %.3f" % [before, a.hull_fraction() + _shield(a), b.hull_fraction() + _shield(b)])


func _shield(s: Ship) -> float:
	return s.shield.value / maxf(s.shield.capacity, 1.0) if s.shield != null else 0.0


func _contact(seat: String, s: Ship) -> Dictionary:
	for c: Dictionary in Observer.of(_main).observe(seat)["contacts"]:
		if c["id"] == _id(s):
			return c
	return {}


func _t_attack() -> void:
	await _start_duel()
	var a := _ship(A)
	var b := _ship(B)
	var r := _attack(A, b)
	_check("attack: a side may attack the other", r.ok, r.reason)
	r = _attack(B, a)
	_check("attack: and the other way", r.ok, r.reason)
	await _connect(W)
	await _connect(V)
	await _frames(10)
	var w := _ship(W)
	var v := _ship(V)
	_check("attack: two wingmen of the owner", w != null and v != null and w.team == 0 and v.team == 0)
	if w == null or v == null:
		return
	for pair: Array in [[W, v], [V, w], [W, _main.player], [A, _main.player], [A, w], [W, a], [V, b]]:
		r = _attack(pair[0] as String, pair[1] as Ship)
		_check("attack: %s may not attack %s" % [pair[0], _main.seats.seat_of_ship(pair[1] as Ship).id],
			not r.ok and r.code == "invalid_target", "%s %s" % [r.code, r.reason])
	_main.seats.set_ship(W, null)
	w.team = a.team
	_main.seats.set_ship(W, w)
	r = _attack(A, w)
	_check("attack: not a seat of the same side", not r.ok and r.code == "invalid_target", "%s %s" % [r.code, r.reason])
	await _frames(120)   # the orders above used up the bucket
	r = _cmds.submit(A, "attack", {"body": 60000})
	_check("attack: a stale body id says that rounds change ids", r.reason.contains("round"), r.reason)
	# The home station stands in the arena: a duel ship must not dock there, repair, or get out of the fight.
	for order: Array in [["dock", {"station": "home"}], ["go_dock", {"station": "home"}], ["repair", {"station": "home"}], ["eject", {}]]:
		r = _cmds.submit(A, order[0] as String, order[1] as Dictionary)
		_check("attack: no %s in a duel" % order[0], not r.ok and r.code == "refused" and r.reason.contains("duel"), "%s %s" % [r.code, r.reason])
	for order: String in ["hold", "cancel_intent"]:
		r = _cmds.submit(A, order, {})
		_check("attack: %s is a duel order" % order, not r.reason.contains("duel"), "%s %s" % [r.code, r.reason])
	# flee runs for a friendly dock when one lies on the way; in a duel there is none to run to.
	_put(a, Vector3(400, 60, -150))
	_put(b, Vector3(1200, 60, -150))
	await _frames(120)
	r = _cmds.submit(A, "flee", {"from": _id(b)})
	await _frames(40)
	var it := Autopilots.of(_main).current(A)
	_check("attack: flee does not run into a dock in a duel", r.ok and it != null and it.name == "flee" and it.phase == "away",
		"%s %s" % [r.reason, "%s %s" % [it.name, it.phase] if it != null else "none"])


func _t_armed() -> void:
	await _start_duel()
	var a := _ship(A)
	_check("armed: a new frigate is armed and flies", Duel.armed(a) and a.n_thrusters > 0)


## One lucky shot at the cockpit (a single cell carries the ship) must not end a round at full hull.
func _t_cockpit() -> void:
	await _start_duel()
	var b := _ship(B)
	var c := b.grid.coords(b.anchor)
	var at := b.to_global(b.origin_offset + (Vector3(c) + Vector3(0.5, 0.5, 0.5)) * b.voxel_size)
	b.damage_sphere(at, 0.5, 3000.0, 1.0, 1.0)
	await _frames(3)
	_check("cockpit: still whole after a heavy hit", b.anchor >= 0 and b.alive and _phase_events(A, "round_over").is_empty(),
		"anchor %d alive %s hull %.2f %s" % [b.anchor, b.alive, b.hull_fraction(), _phase_events(A, "round_over")])
	# Fire that eats the cells around the cockpit cuts a normal ship off it, all of it at once. A duel ship holds together.
	var ring := PackedInt32Array()
	for x in range(-1, 2):
		for y in range(-1, 2):
			for z in range(-1, 2):
				var n := c + Vector3i(x, y, z)
				if not [Blocks.AIR, Blocks.CORE].has(b.grid.get_at(n.x, n.y, n.z)):
					ring.append(b.grid.index(n.x, n.y, n.z))
	b.drop_cells(ring)
	await _frames(3)
	_check("cockpit: a ship shot round its cockpit holds together", not ring.is_empty() and b.hull_fraction() > 0.8
		and b.n_thrusters > 0 and _phase_events(A, "round_over").is_empty(),
		"ring %d hull %.3f thrusters %d %s" % [ring.size(), b.hull_fraction(), b.n_thrusters, _phase_events(A, "round_over")])


func _t_round() -> void:
	await _start_duel({"pause_s": 2.0})
	var a := _ship(A)
	var b := _ship(B)
	_check("round: both ships can be hurt in a round", not a.invulnerable and not b.invulnerable)
	_check("round: both are told the start", _phase_events(A, "round_start").size() == 1 and _phase_events(B, "round_start").size() == 1)
	_put(a, Vector3(-150, 200, -150))
	_put(b, Vector3(150, 200, -150))
	_attack(A, b)
	_attack(B, a)
	await _frames(400)
	var shots := _main.combat.projectile_count() + _main.combat.missile_count() + a.beams.size() + b.beams.size()
	_wear(b, 0.30)
	await _frames(2)
	_check("round: something was in the air", shots > 0)
	var over := _phase_events(A, "round_over")
	_check("round: over when a hull is below a third", over.size() == 1, "%d hull %.2f alive %s" % [over.size(), b.hull_fraction(), b.alive])
	if over.is_empty():
		return
	_check("round: the other one wins", over[0]["you_won"] == true and over[0]["reason"] == "hull" and over[0]["winner"] == "Ada", str(over[0]))
	_check("round: the loser is told", _phase_events(B, "round_over").size() == 1 and _phase_events(B, "round_over")[0]["you_won"] == false)
	_check("round: nobody is dead", b.alive and a.alive, "%s %.2f anchor %d thrusters %d / %s %.2f anchor %d thrusters %d" % [a.alive, a.hull_fraction(), a.anchor, a.n_thrusters, b.alive, b.hull_fraction(), b.anchor, b.n_thrusters])
	_check("round: nothing is left in the air", _main.combat.projectile_count() == 0 and _main.combat.missile_count() == 0)
	var hulls := [a.hull_fraction(), b.hull_fraction()]
	await _frames(60)
	_check("round: the guns are silent", not a.cmd_fire and not b.cmd_fire and not a.cmd_fire_secondary and not b.cmd_fire_secondary
		and _main.combat.projectile_count() == 0 and _main.combat.missile_count() == 0 and a.beams.is_empty() and b.beams.is_empty())
	_check("round: no hull falls after the end", is_equal_approx(a.hull_fraction(), hulls[0] as float) and is_equal_approx(b.hull_fraction(), hulls[1] as float))
	var r := _attack(A, b)
	_check("round: no orders between rounds", not r.ok and r.code == "refused", "%s %s" % [r.code, r.reason])
	await _frames(180)
	var a2 := _ship(A)
	var b2 := _ship(B)
	_check("round: new ships for the next round", a2 != null and b2 != null and a2 != a and b2 != b and b2.hull_fraction() > 0.999 and a2.hull_fraction() > 0.999)
	_check("round: back at the start", a2.global_position.distance_to(b2.global_position) > 2200.0)
	_check("round: the second round runs", _phase_events(B, "round_start").size() == 2)
	r = _attack(A, b2)
	_check("round: orders again", r.ok, r.reason)


func _t_disarmed() -> void:
	for what: String in ["disarmed", "immobile"]:
		if what == "immobile":
			await _unboot()
			await _boot()
		await _start_duel()
		var b := _ship(B)
		var drop := PackedInt32Array()
		var ids := Duel.weapon_blocks() if what == "disarmed" else Modules.family_ids(Blocks.THRUSTER)
		for i in b.grid.cells.size():
			if ids.has(b.grid.cells[i]):
				drop.append(i)
		b.drop_cells(drop)
		await _frames(3)
		var over := _phase_events(A, "round_over")
		_check("%s: the round is over" % what, over.size() == 1 and over[0]["reason"] == what and over[0]["you_won"] == true,
			"%s hull %.2f" % [over, b.hull_fraction()])


func _t_time() -> void:
	await _start_duel({"round_s": 3.0})
	_wear(_ship(A), 0.8)
	await _frames(200)
	var over := _phase_events(B, "round_over")
	_check("time: the better hull wins", over.size() == 1 and over[0]["reason"] == "time" and over[0]["you_won"] == true, str(over))


# A ship that only runs can neither be caught nor hit: a whole round ran to a draw that way, ten kilometres out.
func _t_away() -> void:
	await _start_duel({"away_s": 1.0})
	var a := _ship(A)
	var far := Duel.CENTRE + Vector3(-5600, 0, 0)
	_put(a, far)
	await _frames(10)
	_check("away: a warning past the arena's edge, for that side only", _phase_events(A, "warning").size() == 1
		and _phase_events(B, "warning").is_empty() and _phase_events(A, "round_over").is_empty(), str(_phase_events(A, "warning")))
	_put(a, Duel.CENTRE + Vector3(-1250, 0, 0))
	await _frames(90)
	_check("away: back in time, the round goes on", _phase_events(A, "round_over").is_empty())
	_put(a, far)
	await _frames(90)
	var over := _phase_events(B, "round_over")
	_check("away: staying out loses the round", over.size() == 1 and over[0].get("reason") == "left" and over[0].get("you_won") == true,
		str(over))


## A flee order flew straight out of the arena and lost the round by itself: one player lost a whole match that way.
## From the start and in motion: a frigate at speed needs kilometres to stop, so an order that ends near the edge, or
## attack after it, is too late to brake.
func _t_flee() -> void:
	await _start_duel({"toughness": 1.0, "round_s": 900.0})
	_attack(A, _ship(B))
	_attack(B, _ship(A))
	await _frames(3600)   # they meet around the middle
	var r := _cmds.submit(A, "flee", {})
	await _frames(7800)
	_stayed_in("flee", r)
	var done: Array = _events(A, "intent_done").filter(func(e: Dictionary) -> bool: return e["intent"] == "flee")
	_check("flee: and says why", done.size() == 1 and "arena" in str((done[0] as Dictionary).get("reason", "")), str(done))
	# Any other order too: a point far outside.
	await _unboot()
	await _boot()
	await _start_duel({"round_s": 900.0})
	r = _cmds.submit(A, "fly_to", {"pos": Duel.CENTRE + Vector3(-9000, 0, 0)})
	await _frames(12000)
	_stayed_in("fly out", r)


func _stayed_in(what: String, r: CmdResult) -> void:
	var d := _ship(A).global_position.distance_to(Duel.CENTRE)
	_check("%s: the ship stays in the arena" % what, r.ok and d < 5000.0 and _phase_events(A, "warning").is_empty()
		and _phase_events(A, "round_over").is_empty(), "%s %.0f m %s %s" % [r.reason, d, _phase_events(A, "warning"),
		_phase_events(A, "round_over")])


## A seat that the port gave up on (a player whose program ended): its ship flew on at full thrust, unsteered, the
## rounds were scored by hull and the next one started against a ship nobody flew.
func _t_gone() -> void:
	var overs: Array[Dictionary] = []
	var matches: Array[Dictionary] = []
	await _start_duel()
	_duel.round_over.connect(func(i: Dictionary) -> void: overs.append(i))
	_duel.match_over.connect(func(i: Dictionary) -> void: matches.append(i))
	var b := _ship(B)
	_attack(B, _ship(A))
	await _frames(600)
	_check("gone: it was under way", b.cmd_thrust != Vector3.ZERO and b.speed() > 5.0, "%s %.1f" % [b.cmd_thrust, b.speed()])
	var v := b.speed()
	_main.seats.remove_seat(B)
	await _frames(3)
	_check("gone: the ship is stopped", b.cmd_thrust == Vector3.ZERO and b.cmd_brake and not b.cmd_fire, "%s %s" % [b.cmd_thrust, b.cmd_brake])
	_check("gone: the round goes to who stayed", overs.size() == 1 and overs[0]["reason"] == "gone" and overs[0]["winner"] == A, str(overs))
	_check("gone: and so does the match, on record", matches.size() == 1 and matches[0]["winner"] == A and matches[0].get("gone") == B,
		str(matches))
	await _frames(900)
	_check("gone: no further round", _phase_events(A, "round_start").size() == 1 and b.speed() < v, "%.1f of %.1f" % [b.speed(), v])
	# Between rounds, and the side that leads: it gave up all the same.
	await _unboot()
	await _boot()
	matches.clear()
	await _start_duel({"pause_s": 1.0})
	_duel.match_over.connect(func(i: Dictionary) -> void: matches.append(i))
	_wear(_ship(B), 0.30)
	await _frames(3)
	_main.seats.remove_seat(A)
	await _frames(120)
	_check("gone: in the pause the match ends for who stayed", matches.size() == 1 and matches[0]["winner"] == B
		and matches[0].get("gone") == A and _phase_events(B, "match_over").size() == 1
		and _phase_events(B, "match_over")[0]["you_won"] == true and _phase_events(B, "round_start").size() == 1, str(matches))
	# Before round 1 nothing is lost, but no round starts against an empty seat.
	await _unboot()
	await _boot()
	_duel = Duel.start(_main, PackedStringArray([A, B]), {"ready_s": 1.0})
	await _connect(A)
	await _connect(B)
	_main.seats.remove_seat(B)
	await _frames(180)
	_check("gone: before the start the game waits", _duel.phase == Duel.Phase.WAITING, str(_duel.state_of()))


func _t_match() -> void:
	await _start_duel({"pause_s": 0.5})
	for k in 2:
		_wear(_ship(B), 0.30)
		await _frames(90)
	var done := _phase_events(A, "match_over")
	_check("match: two wins of three end it", done.size() == 1 and done[0]["winner"] == "Ada" and done[0]["score_you"] == 2
		and done[0]["score_other"] == 0, str(done))
	_check("match: the loser is told", _phase_events(B, "match_over").size() == 1)
	await _frames(120)
	_check("match: no third round", _phase_events(A, "round_start").size() == 2 and _ship(A).invulnerable)


func _t_hear() -> void:
	await _start_duel()
	var say := func(seat: String, text: String, loud: bool) -> CmdResult:
		return _cmds.submit(seat, "say", {"text": text, "loud": loud})
	(say.call(A, "quiet thought", false) as CmdResult)
	_check("hear: a quiet thought stays private", _events(B, "heard").is_empty())
	var r := say.call(A, "Come and get me.", true) as CmdResult
	var heard := _events(B, "heard")
	_check("hear: the other hears it", r.ok and heard.size() == 1 and heard[0]["text"] == "Come and get me." and heard[0]["from"] == A
		and heard[0]["name"] == "Ada" and heard[0]["untrusted"] == true, str(heard))
	_check("hear: the speaker does not hear himself", _events(A, "heard").is_empty())
	r = say.call(A, "Again!", true) as CmdResult
	_check("hear: not twice in a row", r.ok and r.data.get("heard", true) == false and _events(B, "heard").size() == 1, str(r.data))
	r = say.call(B, "x".repeat(250), true) as CmdResult
	var back := _events(A, "heard")
	_check("hear: each speaker has its own limit, and it is short",
		back.size() == 1 and (back[0]["text"] as String).length() <= Tuning.g().mp_heard_chars, str(back.size()))
	await _frames(ceili(Tuning.g().mp_heard_gap_s * 60.0) + 2)
	say.call(A, "Later.", true)
	_check("hear: after a while again", _events(B, "heard").size() == 2)


## The inspector looking on (tools/mp_host.gd --watch): both ships in the picture, both agents' words, the score.
func _t_watch() -> void:
	await _start_duel()
	_cmds.submit(A, "say", {"text": "Come and get me.", "loud": true})
	_cmds.submit(B, "say", {"text": "On my way.", "loud": false})
	InspectorBoot.watch(_main)
	await _frames(20)
	var sh := InspectorBoot.shell
	var cam := sh.ctx.cam
	var seen := func() -> bool:
		return cam.current and cam.is_position_in_frustum(_ship(A).com_world()) and cam.is_position_in_frustum(_ship(B).com_world())
	_check("watch: both ships are in the picture", seen.call(), str(cam.global_position))
	_ship(B).global_position += Vector3(0, 200, 1500)
	await _frames(20)
	_check("watch: the camera follows them", seen.call(), str(cam.global_position))
	var cap := sh.get_node("WatchCaption") as WatchCaption
	_check("watch: the words of both", cap._said.text == "Ada: Come and get me.\nBo: On my way.", cap._said.text)
	_check("watch: round, score and hulls", cap._doing.text.begins_with("Round 1 of 3") and cap._doing.text.contains("Ada 100 %")
		and cap._doing.text.contains("Bo 100 %"), cap._doing.text)
	var lines: Array[String] = []
	for l in sh.page_panel.find_children("*", "Label", true, false):
		lines.append((l as Label).text)
	var all := "\n".join(lines)
	_check("watch: the agents page shows both", all.contains("Ada: \"Come and get me.\"") and all.contains("Bo: \"On my way.\""), all)
	cam.fly(Vector3.FORWARD, 1.0)
	var mine := cam.global_position
	await _frames(10)
	_check("watch: whoever takes the camera keeps it", cam.global_position.is_equal_approx(mine), str(cam.global_position - mine))
	InspectorBoot.end_watch(_main)
	await _frames(3)
