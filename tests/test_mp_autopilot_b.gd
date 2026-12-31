extends SceneTree
## Multiplayer stage 1, package 1.6: work and combat executors (mine, go_sell, go_buy, attack, flee), the fire policy and
## the reflex rules (docs/plan-mp-stage1.md, 3.4). Times are game time: physics ticks / 60 (MP4).
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_mp_autopilot_b.gd
## AP_ONLY=a,b runs only the named tests (iteration aid).

const HZ := 60
const SHOOT_M := 440.0

var _failed := 0
var _main: Main
var _ap: Autopilots
var _cmds: Commands
var _n := 0
var _shots: Dictionary = {}   # Ship -> shots fired (Combat.fired)
var _hits: Dictionary = {}    # Ship (target) -> hits landed (Combat.hit_landed)
var _fire_log: Array[Dictionary] = []   # {"tick", "src"} of every shot
var _hit_log: Array[Dictionary] = []    # {"tick", "src", "dst"} of every hit
var _rule_events: Array[Dictionary] = []


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


## Every sub-test starts from its own seed of the shared Rand streams (spread, AI jitter). Unseeded they are drawn from the clock,
## and what fire_policy and mine_50 leave in the world then decides the first fight: AP_ONLY=fire_policy,attack_corvette gave
## seed 1 dead after 31 s (twice), 46 s (once) and 47 s (three times) in six idle runs, and one run under load never killed it
## in 120 s. Seeded, ten runs under load (12 busy loops + 5 parallel copies) print the same numbers.
func _seed(name: String) -> void:
	Rand.seed_all(name.hash())


func _want(name: String) -> bool:
	var only := OS.get_environment("AP_ONLY")
	return only == "" or only.split(",").has(name)


func _run() -> void:
	await process_frame
	var scratch := OS.get_user_data_dir().path_join("mp_autopilot_b_saves")
	DirAccess.make_dir_recursive_absolute(scratch)
	physics_frame.connect(_sample)
	_seed("boot")
	_main = await MpBoot.boot(self, 1, "home", scratch)
	_hook()
	if _want("rule_cap"):
		_seed("rule_cap")
		await _test_rule_cap()
	if _want("go_sell_no_trader"):
		_seed("go_sell_no_trader")
		await _test_go_sell_no_trader()
	if _want("attack_refuses_own"):
		_seed("attack_refuses_own")
		await _test_attack_refuses_own()
	if _want("mine_50"):
		_seed("mine_50")
		await _test_mine_50()
		await _test_mine_beside_station()
	if _want("fire_policy"):
		_seed("fire_policy")
		await _test_fire_policy()
	if _want("rule_flee"):
		_seed("rule_flee")
		await _test_rule_flee()
	if _want("attack_corvette"):
		_seed("attack_corvette")
		await _test_attack_corvette()
	if _want("skilled_vs_perfect"):
		_seed("skilled_vs_perfect")
		await _test_skilled_vs_perfect()
	await MpBoot.free_main(_main)
	for seed_value: int in [1, 7]:
		if _want("mine_and_sell"):
			_seed("mine_and_sell")
			_main = await MpBoot.boot(self, seed_value, "mine_sell", scratch)
			_hook()
			await _test_mine_and_sell(seed_value)
			await MpBoot.free_main(_main)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _hook() -> void:
	_ap = Autopilots.of(_main)
	_cmds = Commands.of(_main)
	_shots.clear()
	_hits.clear()
	_fire_log.clear()
	_hit_log.clear()
	_rule_events.clear()
	_main.combat.fired.connect(func(src: VoxelBody, _def: WeaponDef, _muzzle: Vector3, _dir: Vector3) -> void:
		var s := src as Ship
		if s != null:
			_shots[s] = (_shots.get(s, 0) as int) + 1
			_fire_log.append({"tick": _main.host_tick(), "src": s}))
	_main.combat.hit_landed.connect(func(src: Node, dst: VoxelBody, _layer: int, _amount: float, _pos: Vector3) -> void:
		var d := dst as Ship
		if d != null:
			_hits[d] = (_hits.get(d, 0) as int) + 1
			_hit_log.append({"tick": _main.host_tick(), "src": src, "dst": d}))
	Observer.of(_main).events.added.connect(func(seat_id: String, ev: Dictionary) -> void:
		if ev["k"] == "rule_fired":
			var e := ev.duplicate()
			e["seat"] = seat_id
			_rule_events.append(e))


## Beams do not emit Combat.fired: every beam a seat ship has out this tick counts as one shot (cannons and missiles
## come through Combat.fired); a hit is a Combat.hit_landed with that ship as source.
func _sample() -> void:
	if _main == null or not is_instance_valid(_main) or _main.seats == null:
		return
	for s in _main.seats.seat_ships():
		if not is_instance_valid(s):
			continue
		for b: Dictionary in s.beams:
			_shots[s] = (_shots.get(s, 0) as int) + 1
			_fire_log.append({"tick": _main.host_tick(), "src": s})


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _until_done(it: Intent, max_ticks: int) -> int:
	var n := 0
	while it.is_active() and n < max_ticks:
		await physics_frame
		n += 1
	return n


## A clear spot in the home system, far from the station, the rocks and the player.
func _spot(i: int) -> Vector3:
	return _main.player.global_position + Vector3(9000.0 + 1500.0 * float(i), 600.0 * float(i % 3), -9000.0)


func _agent(at: Vector3, basis := Basis.IDENTITY, bp := Dictionary()) -> PlayerSession:
	_n += 1
	var id := "agent:b%d" % _n
	var seat := _main.seats.add_seat(id, PlayerSession.Kind.AGENT, "Test %d" % _n)
	var ship := _main.spawn_ship_here(bp if not bp.is_empty() else Blueprints.player(), 0, Transform3D(basis, at))
	_main.seats.set_ship(id, ship)
	return seat


func _release(seat: PlayerSession) -> void:
	var s := seat.ship
	_main.seats.remove_seat(seat.id)
	if s != null and is_instance_valid(s):
		s.queue_free()


func _submit(seat: PlayerSession, cmd: String, args: Dictionary, origin := "system") -> CmdResult:
	return _cmds.submit(seat.id, cmd, args, origin)


func _cur(seat: PlayerSession) -> Intent:
	return _ap.current(seat.id)


func _id(b: Node) -> int:
	return NetIds.of(_main).id_of(b)


## A pirate of `cls` at `at`, frozen (no AI) unless `ai`; hostile to the seat ships.
func _pirate(cls: String, at: Vector3, seed_n := 1, ai := false) -> Ship:
	var bp := Fleet.blueprint(cls, "pirates", seed_n)
	var look := Vector3.FORWARD
	var s := Fleet.spawn(_main.system, bp, 1, "pirates", Transform3D(Basis.looking_at(look, Vector3.UP), at))
	s.dmg_scale = Tuning.g().pirate_dmg_scale
	s.reset_physics_interpolation()
	_main.system.pirates().append(s)   # the system's pirate list is what Sensors scans
	if ai:
		var a := PirateAI.new()
		_main.system.add_child(a)
		a.ship = s
		a.player = _main.player
		a.home = at
		a.level = 1
		a.aggressive = true
		a.provoked = true
	else:
		s.freeze = true
		s.turret_mode = TurretSystem.Mode.HOLD   # a frozen pirate must not shoot either
	return s


func _kill_ship(v: Variant) -> void:
	if v != null and is_instance_valid(v):
		var s := v as Ship
		_main.system.pirates().erase(s)
		s.queue_free()


# --- tests -------------------------------------------------------------------------------

func _test_rule_cap() -> void:
	var seat := _agent(_spot(0))
	var ok_all := true
	var last: CmdResult = null
	for i in 9:
		last = _submit(seat, "set_rule", {"rule": {"id": "r%d" % i, "when": {"hull_below": 0.3}, "do": {"cmd": "hold", "args": {}}}})
		if i < 8 and not last.ok:
			ok_all = false
			print("  rule ", i, " refused: ", last.code, " ", last.reason)
	_check("rule_cap: eight rules accepted", ok_all)
	_check("rule_cap: the 9th is refused", not last.ok and last.code == "refused", "%s %s" % [last.code, last.reason])
	_check("rule_cap: eight stored", seat.rules.size() == 8, str(seat.rules.size()))
	var again := _submit(seat, "set_rule", {"rule": {"id": "r3", "when": {"hull_below": 0.5}, "do": {"cmd": "hold", "args": {}}}})
	_check("rule_cap: replacing an id still works", again.ok, again.code)
	var bad := _submit(seat, "set_rule", {"rule": {"id": "x", "when": {"hull_below": 0.5, "cargo_full": true}, "do": {"cmd": "hold", "args": {}}}})
	_check("rule_cap: two conditions rejected", not bad.ok, bad.code)
	_release(seat)


func _test_go_sell_no_trader() -> void:
	var seat := _agent(_spot(1))
	seat.ship.cargo["ore_iron"] = 5.0   # a placeholder hold; the failure must not depend on it
	var r := _submit(seat, "go_sell", {"item": "ore"})
	var ticks := 0
	var it := _cur(seat)
	if r.ok and it != null:
		ticks = await _until_done(it, 5)
	var reason := it.reason if it != null else r.reason
	var failed := (not r.ok) or (it != null and it.state == Intent.State.FAILED)
	print("MEASURE go_sell_no_trader: result ok=%s code=%s ticks=%d reason=%s" % [r.ok, r.code, ticks, reason])
	_check("go_sell_no_trader: failed within 1 tick", failed and ticks <= 1, "ok=%s ticks=%d" % [r.ok, ticks])
	_check("go_sell_no_trader: text", reason == "No trader for ore in this system.", reason)
	_release(seat)


func _rock_near_player() -> VoxelBody:
	var best: VoxelBody = null
	var best_d := INF
	for r in Sensors.rocks(_main.player):
		if MineExec.ore_cell(r, _main.player.global_position) < 0:
			continue
		var d := Sensors.pos_of(r).distance_to(_main.player.global_position)
		if d < best_d:
			best = r
			best_d = d
	return best


## `attack` takes hostile targets only: not the owner's ship, not another seat's ship.
func _test_attack_refuses_own() -> void:
	var seat := _agent(_spot(3))
	var other := _agent(_spot(4))
	var r1 := _submit(seat, "attack", {"body": _id(_main.player)})
	_check("attack_refuses_own: the owner's ship", not r1.ok and r1.code == "invalid_target", r1.code)
	var r2 := _submit(seat, "attack", {"body": _id(other.ship)})
	_check("attack_refuses_own: another seat's ship", not r2.ok and r2.code == "invalid_target", r2.code)
	var r3 := _submit(seat, "attack", {"body": _id(seat.ship)})
	_check("attack_refuses_own: itself", not r3.ok and r3.code == "invalid_target", r3.code)
	var p := _pirate("corvette", _spot(3) + Vector3(0, 0, -900))
	var r4 := _submit(seat, "attack", {"body": _id(p)})
	_check("attack_refuses_own: a pirate is accepted", r4.ok, r4.code + " " + r4.reason)
	_kill_ship(p)
	# A faction's ship at peace is refused; the captain of a game may (test_mp_wingman, captain).
	var peace := _pirate("corvette", _spot(3) + Vector3(0, 0, -900))
	peace.faction_id = "cranefolk"
	peace.team = Teams.of_faction("cranefolk")
	var r5 := _submit(seat, "attack", {"body": _id(peace)})
	_check("attack_refuses_own: a ship at peace", not r5.ok and r5.code == "invalid_target", r5.code + " " + r5.reason)
	_kill_ship(peace)
	_release(seat)
	_release(other)


func _test_mine_50() -> void:
	var rock := _rock_near_player()
	_check("mine_50: a rock with ore exists", rock != null)
	if rock == null:
		return
	var c := Sensors.pos_of(rock)
	var from := c + Vector3(1, 0.2, 0.3).normalized() * 300.0
	var seat := _agent(from, Basis.looking_at(c - from, Vector3.UP))
	var r := _submit(seat, "mine", {"until_cargo": 50.0})
	_check("mine_50: accepted", r.ok, r.code + " " + r.reason)
	if not r.ok:
		_release(seat)
		return
	var it := _cur(seat)
	var ticks := await _until_done(it, 180 * HZ)
	var got := MineExec.ore_units(seat.ship)
	print("MEASURE mine_50: %.1f units in %.1f s (state %s %s)" % [got, float(ticks) / HZ, Intent.STATE_NAMES[it.state], it.reason])
	_check("mine_50: done", it.state == Intent.State.DONE, "%s %s" % [Intent.STATE_NAMES[it.state], it.reason])
	_check("mine_50: 50 units", got >= 50.0, str(got))
	_check("mine_50: within 180 s", ticks < 180 * HZ, str(ticks))
	_release(seat)


## Beside the home station the hold empties while the beam works: the order counts what was mined, not only what is aboard.
func _test_mine_beside_station() -> void:
	var rock := _rock_near_player()
	if rock == null:
		return
	var c := Sensors.pos_of(rock)
	var from := c + Vector3(1, 0.2, 0.3).normalized() * 200.0
	var seat := _agent(from, Basis.looking_at(c - from, Vector3.UP))
	var r := _submit(seat, "mine", {"until_cargo": 20.0})
	_check("mine_beside_station: accepted", r.ok, r.code + " " + r.reason)
	var it := _cur(seat)
	var empty := func() -> void: seat.ship.cargo.clear()
	physics_frame.connect(empty)
	var ticks := await _until_done(it, 90 * HZ)
	physics_frame.disconnect(empty)
	_check("mine_beside_station: done with an empty hold", it.state == Intent.State.DONE and seat.ship.ore_taken >= 20.0,
		"%s %s, %d ticks, %.0f taken" % [Intent.STATE_NAMES[it.state], it.reason, ticks, seat.ship.ore_taken])
	_release(seat)


func _test_mine_and_sell(seed_value: int) -> void:
	var player := _main.player
	var hold0 := player.cargo.duplicate()
	var pos0 := player.global_position
	var credits0 := _main.state.credits
	var rock := _rock_near_player()
	_check("mine_and_sell[%d]: a rock with ore" % seed_value, rock != null)
	if rock == null:
		return
	var c := Sensors.pos_of(rock)
	var from := c + Vector3(1, 0.2, 0.3).normalized() * 400.0
	var seat := _agent(from, Basis.looking_at(c - from, Vector3.UP))
	var refused := 0
	var t0 := _main.host_tick()
	var m := _submit(seat, "mine", {"until_cargo": 50.0}, "seat")
	_check("mine_and_sell[%d]: mine accepted" % seed_value, m.ok, m.code + " " + m.reason)
	if not m.ok:
		_release(seat)
		return
	var it := _cur(seat)
	await _until_done(it, 300 * HZ)
	_check("mine_and_sell[%d]: mine done" % seed_value, it.state == Intent.State.DONE, "%s %s" % [Intent.STATE_NAMES[it.state], it.reason])
	var mined := MineExec.ore_units(seat.ship)
	var s := _submit(seat, "go_sell", {"item": "ore"}, "seat")
	if not s.ok:
		refused += 1
		print("  go_sell refused: ", s.code, " ", s.reason)
	_check("mine_and_sell[%d]: go_sell accepted" % seed_value, s.ok, s.code + " " + s.reason)
	if s.ok:
		var it2 := _cur(seat)
		await _until_done(it2, 240 * HZ)
		_check("mine_and_sell[%d]: sell done" % seed_value, it2.state == Intent.State.DONE, "%s %s" % [Intent.STATE_NAMES[it2.state], it2.reason])
	var elapsed := float(_main.host_tick() - t0) / HZ
	var left := MineExec.ore_units(seat.ship)
	var credits := _main.state.credits - credits0
	print("MEASURE mine_and_sell[%d]: mined %.1f, left %.1f, %.1f s, refusals %d, credits %s, note %s" % [seed_value, mined, left, elapsed, refused, str(credits), (_cur(seat).reason if _cur(seat) != null else "")])
	# The brief: hold ore 0 after the sale. `mine` prefers the ores the trader buys, so nothing may stay aboard.
	_check("mine_and_sell[%d]: hold ore 0 after the sale" % seed_value, left < 0.5, "left %.1f, hold %s" % [left, str(seat.ship.cargo)])
	_check("mine_and_sell[%d]: within 420 s" % seed_value, elapsed <= 420.0, str(elapsed))
	_check("mine_and_sell[%d]: zero refusals" % seed_value, refused == 0)
	_check("mine_and_sell[%d]: player ship untouched" % seed_value, player.global_position.distance_to(pos0) < 5.0)
	_check("mine_and_sell[%d]: player hold untouched" % seed_value, player.cargo == hold0)
	_check("mine_and_sell[%d]: the sale paid" % seed_value, credits > 0, str(credits))
	_release(seat)


## Test 3: policies. The seat ship sits idle, a pirate in front of it.
func _test_fire_policy() -> void:
	# hold: under attack for 30 s, never a shot.
	var pre := _fire_log.size()
	var from := _spot(2)
	var seat := _agent(from)
	var ship := seat.ship
	_check("fire_policy: the seat ship is armed", FirePolicy.weapon_range(ship) > 0.0, str(FirePolicy.weapon_range(ship)))
	ship.mode = Ship.Mode.COMBAT   # the mode switch takes a second; the policy tests start switched
	_submit(seat, "fire_policy", {"policy": "hold"})
	var p := _pirate("corvette", from + ship.forward() * 600.0, 1, true)
	await _frames(30 * HZ)
	var fired := 0
	for e: Dictionary in _fire_log.slice(pre):
		if e["src"] == ship:
			fired += 1
	var got_hit := (_hits.get(ship, 0) as int) > 0
	print("MEASURE fire_policy hold: %d shots in 30 s, %d hits taken" % [fired, _hits.get(ship, 0) as int])
	_check("fire_policy: hold never fires for 30 s under attack", fired == 0 and ship.alive, "%d shots, alive %s" % [fired, ship.alive])
	_check("fire_policy: the pirate did attack", got_hit, "no hit taken: the test saw no attack")
	_kill_ship(p)
	_release(seat)
	await _frames(5)

	# return: no shot until hit; then shots.
	var from2 := _spot(3)
	var seat2 := _agent(from2)
	var s2 := seat2.ship
	s2.mode = Ship.Mode.COMBAT
	_submit(seat2, "fire_policy", {"policy": "return"})
	# A quiet hostile behind the seat ship: it neither hits nor aims at us.
	var quiet := _pirate("corvette", from2 - s2.forward() * 500.0, 1, false)
	var pre2 := _fire_log.size()
	await _frames(10 * HZ)
	var early := 0
	for e: Dictionary in _fire_log.slice(pre2):
		if e["src"] == s2:
			early += 1
	_check("fire_policy: return stays quiet without a hit", early == 0, str(early))
	# Now a shooter hits it.
	var hit_tick := -1
	var hits_before := _hit_log.size()
	var attacker := _pirate("corvette", from2 + s2.forward() * 350.0, 2, true)
	var pre3 := _fire_log.size()
	var n := 0
	while n < 40 * HZ:
		await physics_frame
		n += 1
		if hit_tick < 0:
			for h: Dictionary in _hit_log.slice(hits_before):
				if h["dst"] == s2:
					hit_tick = h["tick"] as int
					break
		if hit_tick >= 0 and n > 20 * HZ and _fire_log.size() > pre3:
			break
	var first_shot := -1
	for e: Dictionary in _fire_log.slice(pre3):
		if e["src"] == s2:
			first_shot = e["tick"] as int
			break
	print("MEASURE fire_policy return: hit at tick %d, first shot at tick %d" % [hit_tick, first_shot])
	_check("fire_policy: return fires only after being hit", hit_tick >= 0 and first_shot >= hit_tick, "hit %d shot %d" % [hit_tick, first_shot])
	_kill_ship(quiet)
	_kill_ship(attacker)
	_release(seat2)
	await _frames(5)

	# free: a hostile in range and in front, no hit needed: fires within reaction_s + 0.1 s.
	var from3 := _spot(4)
	var seat3 := _agent(from3)
	var s3 := seat3.ship
	s3.mode = Ship.Mode.COMBAT
	var target := _pirate("corvette", from3 + s3.forward() * minf(FirePolicy.weapon_range(s3) * 0.5, 500.0), 1, false)
	await _frames(2)
	var t0 := _main.host_tick()
	_submit(seat3, "fire_policy", {"policy": "free"})
	var first := -1
	var pre4 := _fire_log.size()
	n = 0
	while n < 5 * HZ and first < 0:
		await physics_frame
		n += 1
		for e: Dictionary in _fire_log.slice(pre4):
			if e["src"] == s3:
				first = e["tick"] as int
				break
	var react := AimProfile.skilled_human().reaction_s
	var dt := float(first - t0) / HZ if first >= 0 else -1.0
	print("MEASURE fire_policy free: first shot after %.3f s (reaction_s %.2f)" % [dt, react])
	_check("fire_policy: free fires within reaction_s + 0.1 s", first >= 0 and dt <= react + 0.1, "%.3f s" % dt)
	_check("fire_policy: free not before reaction_s", first >= 0 and dt >= react - 0.05, "%.3f s" % dt)
	_kill_ship(target)
	_release(seat3)


func _test_rule_flee() -> void:
	var from := _spot(5)
	var seat := _agent(from)
	var ship := seat.ship
	var threat := _pirate("corvette", from + Vector3(0, 0, -900), 1, false)
	await _frames(3)
	var r := _submit(seat, "set_rule", {"rule": {"id": "run", "when": {"shield_below": 0.2}, "do": {"cmd": "flee", "args": {}}}})
	_check("rule_flee: rule accepted", r.ok, r.code + " " + r.reason)
	var obs := Observer.of(_main).observe(seat.id)
	var ctxs := (obs.get("contacts", []) as Array).size()
	_check("rule_flee: the observation shows the hostile", ctxs > 0, str(ctxs))
	_check("rule_flee: the ship has a shield", ship.shield != null and ship.shield.capacity > 0.0)
	if ship.shield == null:
		_release(seat)
		return
	_rule_events.clear()
	var t0 := _main.host_tick()
	ship.shield.value = ship.shield.capacity * 0.1
	var fired_at := -1
	var n := 0
	while n < 3 * HZ:
		await physics_frame
		n += 1
		if _rule_events.size() > 0 and fired_at < 0:
			fired_at = _main.host_tick()
	await _frames(2 * HZ)
	var react := AimProfile.skilled_human().reaction_ticks()
	var dt := fired_at - t0
	print("MEASURE rule_flee: fired after %d ticks (reaction %d), events %d" % [dt, react, _rule_events.size()])
	_check("rule_flee: fired once", _rule_events.size() == 1, str(_rule_events.size()))
	_check("rule_flee: not before reaction_s", fired_at >= 0 and dt >= react, "%d < %d" % [dt, react])
	_check("rule_flee: within one evaluation after it", fired_at >= 0 and dt <= react + ReflexRules.EVAL_EVERY + 1, "%d" % dt)
	if _rule_events.size() > 0:
		var e := _rule_events[0]
		_check("rule_flee: event fields", e["rule"] == "run" and e["cmd"] == "flee" and e["ok"] == true, str(e))
	var cur := _cur(seat)
	_check("rule_flee: a flee intent is running", cur != null and cur.name == "flee", str(cur.name if cur != null else "none"))
	_ap.cancel(seat.id)
	_submit(seat, "clear_rule", {"id": "*"})

	# A burst of four other intents empties the bucket: the rule's order is rate limited.
	ship.shield.value = ship.shield.capacity
	await _frames(HZ)
	_submit(seat, "set_rule", {"rule": {"id": "run2", "when": {"shield_below": 0.2}, "do": {"cmd": "flee", "args": {}}}})
	await _frames(HZ)
	_rule_events.clear()
	ship.shield.value = ship.shield.capacity * 0.1
	var burst_ok := 0
	for i in 4:
		var b := _submit(seat, "hold", {}, "seat")
		if b.ok:
			burst_ok += 1
	_check("rule_flee: the burst of 4 passes", burst_ok == 4, str(burst_ok))
	await _frames(2 * HZ)
	_check("rule_flee: rule fired after the burst", _rule_events.size() >= 1, str(_rule_events.size()))
	if _rule_events.size() >= 1:
		var e2 := _rule_events[0]
		_check("rule_flee: result is rate_limited", e2["ok"] == false and e2["code"] == "rate_limited", str(e2))
	_submit(seat, "clear_rule", {"id": "*"})
	_kill_ship(threat)
	_release(seat)


func _frigate_bp() -> Dictionary:
	return Fleet.blueprint("frigate", "shipwrights", 1)


## One attack run: a seat frigate (standoff) against a pirate corvette under PirateAI. Returns {dead_s, shots, hits, hull}.
func _fight(seed_n: int, perfect: bool, limit_s: float) -> Dictionary:
	Rand.seed_all(seed_n)
	var from := _spot(6 + seed_n % 3)
	var seat := _agent(from, Basis.IDENTITY, _frigate_bp())
	var ship := seat.ship
	var seat_ctx := _ap.ctx_of(seat)
	if perfect:
		seat_ctx.aim = AimProfile.perfect()
	var p := _pirate("corvette", from + Vector3(0, 0, -900), seed_n, true)
	await _frames(3)
	var shots0 := _shots.get(ship, 0) as int
	var r := _submit(seat, "attack", {"body": _id(p), "style": "standoff"})
	if not r.ok:
		print("  attack refused: ", r.code, " ", r.reason)
		_release(seat)
		_kill_ship(p)
		return {"dead_s": -1.0, "shots": 0, "hits": 0, "hull": 0.0, "refused": r.code}
	var it := _cur(seat)
	var n := 0
	while it.is_active() and n < int(limit_s * HZ):
		await physics_frame
		n += 1
		if n % 120 == 0 and OS.get_environment("AP_DBG") != "":
			print("DBG s%d t=%d dist=%.0f spd=%.1f fire=%s ang=%.1f hull=%.2f shield=%.2f | tgt hull=%.2f shield=%.2f" % [seed_n, n / HZ, ship.global_position.distance_to(p.global_position), ship.speed(), ship.cmd_fire, rad_to_deg(ship.forward().angle_to(p.global_position - ship.global_position)), ship.hull_fraction(), ship.shield.fraction() if ship.shield != null else -1.0, p.hull_fraction(), p.shield.fraction() if p.shield != null else -1.0])
	var dead := not p.alive or not is_instance_valid(p)
	var shots := (_shots.get(ship, 0) as int) - shots0
	var hits := 0
	for h in _hit_log:
		if h["dst"] == p and h["src"] == ship:
			hits += 1
	var hull := ship.hull_fraction() if is_instance_valid(ship) else 0.0
	var res := {"dead_s": float(n) / HZ if dead else -1.0, "shots": shots, "hits": hits, "hull": hull, "state": Intent.STATE_NAMES[it.state]}
	_kill_ship(p)
	_release(seat)
	await _frames(5)
	return res


## AP_SEEDS=1,3 limits the attack runs to those seeds (debug aid).
func _fight_seeds(n: int) -> Array[int]:
	var out: Array[int] = []
	var env := OS.get_environment("AP_SEEDS")
	if env != "":
		for t in env.split(","):
			out.append(t.to_int())
		return out
	for i in n:
		out.append(i + 1)
	return out


func _test_attack_corvette() -> void:
	var won := 0
	var shots := 0
	var hits := 0
	for seed_n in _fight_seeds(5):
		var res := await _fight(seed_n, false, 120.0)
		print("MEASURE attack_corvette seed %d: %s" % [seed_n, str(res)])
		if (res["dead_s"] as float) >= 0.0:
			won += 1
		shots += res["shots"] as int
		hits += res["hits"] as int
	var rate := float(hits) / float(maxi(shots, 1))
	print("MEASURE attack_corvette: %d/5 dead within 120 s, hit rate %.3f (%d/%d)" % [won, rate, hits, shots])
	_check("attack_corvette: dead within 120 s in >= 4 of 5 seeds", won >= 4, "%d of 5" % won)


## Same shootout twice: a frozen target 400 m ahead, the seat's guns on "free" for 20 s. Hit rate = beams that hit the
## target / shots (a beam out each tick counts one, a projectile one).
func _shootout(perfect: bool, seed_n: int) -> Dictionary:
	Rand.seed_all(seed_n)
	var from := _spot(7 + seed_n)
	var seat := _agent(from, Basis.IDENTITY, _frigate_bp())
	var ship := seat.ship
	var ctx := _ap.ctx_of(seat)
	if perfect:
		ctx.aim = AimProfile.perfect()
	ship.mode = Ship.Mode.COMBAT
	var target := _pirate("fighter", from + ship.forward() * SHOOT_M, seed_n, false)
	target.toughness = 10000.0   # the target must outlast the 20 s: the rate is about the aim, not the kill
	if target.shield != null:
		target.shield.value = target.shield.capacity
	await _frames(2)
	var shots0 := _shots.get(ship, 0) as int
	var hits0 := _hit_log.size()
	_submit(seat, "fire_policy", {"policy": "free"})
	await _frames(20 * HZ)
	var shots := (_shots.get(ship, 0) as int) - shots0
	var hits := 0
	for h: Dictionary in _hit_log.slice(hits0):
		if h["dst"] == target and h["src"] == ship:
			hits += 1
	_kill_ship(target)
	_release(seat)
	await _frames(3)
	return {"shots": shots, "hits": hits}


func _test_skilled_vs_perfect() -> void:
	var rates: Dictionary = {}
	# 6 degrees instead of the shipped 1.2: the beam rate then differs by far more than the run-to-run noise of the
	# turning ship (with 1.2 the two rates were 0.80 and 0.79 in one run, order flipped). The knob is the one the profile reads.
	var err0 := Tuning.g().mp_aim_error_deg
	Tuning.g().mp_aim_error_deg = 6.0
	for perfect: bool in [false, true]:
		var shots := 0
		var hits := 0
		for seed_n in range(1, 7):
			var res := await _shootout(perfect, seed_n)
			shots += res["shots"] as int
			hits += res["hits"] as int
		rates[perfect] = float(hits) / float(maxi(shots, 1))
		print("MEASURE skilled_vs_perfect %s: hit rate %.3f (%d/%d shots)" % ["perfect" if perfect else "skilled", rates[perfect], hits, shots])
	Tuning.g().mp_aim_error_deg = err0
	_check("skilled_vs_perfect: skilled hit rate is lower", (rates[false] as float) < (rates[true] as float), "%s vs %s" % [rates[false], rates[true]])
