extends SceneTree
## S4 follow-up: the first soak route block (laptop, 2026-12-13) logged 930 `SCRIPT ERROR` lines from three places that all meet a ship
## that was freed behind their back (a jump frees every ship of the old system):
##   `Autopilots.ctx_of` assigned a freed `seat.ship` to a typed property (335x, then `_tick_one` read `.ship` of the null it returned, 335x),
##   `SystemSpace._physics_process` cast a freed `_ambush` entry to Ship (260x, and the loop stopped at that entry).
## Script errors cannot be caught in a test, so each check looks at what the abort left undone: `ctx_of` returns a context, the intent
## ends as "ship lost", and an ambush entry behind a freed one still wakes its pirate.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_mp_freed_ship.gd

var _failed := 0
var _main: Main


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
	var scratch := OS.get_user_data_dir().path_join("mp_freed_ship_saves")
	DirAccess.make_dir_recursive_absolute(scratch)
	_main = await MpBoot.boot(self, 1, "home", scratch)
	await _test_seat_ship_freed()
	await _test_ambush_entry_freed()
	await _test_attacker_freed()
	await _test_index_entry_freed()
	await MpBoot.free_main(_main)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _agent(at: Vector3) -> PlayerSession:
	var seat := _main.seats.add_seat("agent:freed", PlayerSession.Kind.AGENT, "Freed")
	var ship := _main.spawn_ship_here(Blueprints.player(), 0, Transform3D(Basis.IDENTITY, at))
	_main.seats.set_ship("agent:freed", ship)
	return seat


## A seat whose ship is freed while an intent is active (the jump frees the ships of the old system; the seat still holds the stale ref).
func _test_seat_ship_freed() -> void:
	var ap := Autopilots.of(_main)
	var seat := _agent(_main.player.global_position + Vector3(9000.0, 0.0, -9000.0))
	var r := Commands.of(_main).submit(seat.id, "hold", {}, "system")
	_check("freed ship: the intent starts", r.ok, r.code)
	var it := ap.current(seat.id)
	await physics_frame
	seat.ship.free()   # not queue_free: the seat keeps a reference to a freed object, as after a jump
	_check("freed ship: the test holds a stale ship ref", not is_instance_valid(seat.ship))
	var ctx := ap.ctx_of(seat)
	_check("freed ship: ctx_of still returns the context", ctx != null)
	if ctx != null:
		_check("freed ship: the context holds no ship", ctx.ship == null)
	for i in 3:
		await physics_frame
	_check("freed ship: the intent ends as failed", it != null and it.state == Intent.State.FAILED, str(it.state if it != null else -1))
	_check("freed ship: the reason is 'ship lost'", it != null and it.reason == "ship lost", it.reason if it != null else "")
	_check("freed ship: no intent stays active", ap.current(seat.id) == null)
	_main.seats.remove_seat(seat.id)


func _pirate(at: Vector3, team := 1) -> Ship:
	return Fleet.spawn(_main.system, Fleet.blueprint("corvette", "pirates", 1), team, "pirates", Transform3D(Basis.IDENTITY, at))


## The ship that hit last may be gone: the autopilot's flee reads it. A script error shows only in the log (the gate
## fails on it).
func _test_attacker_freed() -> void:
	var seat := _agent(_main.player.global_position + Vector3(9000.0, 0.0, 9000.0))
	var attacker := _pirate(seat.ship.global_position + Vector3(300.0, 0.0, 0.0))
	seat.ship.last_hit_by = attacker
	attacker.free()
	var r := Commands.of(_main).submit(seat.id, "flee", {}, "system")
	_check("freed attacker: nothing to flee from", not r.ok and r.code == "invalid_target", r.code)
	var ship := seat.ship
	_main.seats.remove_seat(seat.id)
	if is_instance_valid(ship):
		ship.queue_free()
	await physics_frame


## A ship freed after the frame's target index was built is still in its list; drones and hangars read on past it.
func _test_index_entry_freed() -> void:
	var at := _main.player.global_position + Vector3(-9000.0, 0.0, 9000.0)
	var carrier := _pirate(at, 0)
	var dead := _pirate(at + Vector3(120.0, 0.0, 0.0))
	var alive := _pirate(at + Vector3(220.0, 0.0, 0.0))
	await physics_frame
	var hangar := HangarSystem.new()
	hangar.body = carrier
	var drone := Drone.new()
	_main.system.add_child(drone)
	drone.global_position = carrier.com_world()
	drone.team = carrier.team
	var pilot := DronePilot.new()
	pilot.drone = drone
	var ti := TargetIndex.of(_main.system)
	_check("freed index entry: both hostiles are listed", ti.ships.has(dead) and ti.ships.has(alive))
	dead.free()
	_check("freed index entry: the hangar still sees the hostile behind it", hangar._hostile_near())
	pilot._pick_target(true)
	_check("freed index entry: the drone still picks the hostile behind it", pilot.target == alive, str(pilot.target))
	pilot.free()
	drone.free()
	hangar.free()
	carrier.queue_free()
	alive.queue_free()


## `_ambush` entries are never pruned: a freed ship in it must not stop the loop that wakes the pirates behind it.
func _test_ambush_entry_freed() -> void:
	var sys := _main.system
	var near := _main.player.global_position + Vector3(0.0, 0.0, -150.0)
	var bp := Fleet.blueprint("corvette", "pirates", 1)
	var dead := Fleet.spawn(sys, bp, 1, "pirates", Transform3D(Basis.IDENTITY, near))
	var alive := Fleet.spawn(sys, bp, 1, "pirates", Transform3D(Basis.IDENTITY, near + Vector3(40.0, 0.0, 0.0)))
	var ai := PirateAI.new()
	sys.add_child(ai)
	ai.ship = alive
	ai.player = _main.player
	ai.aggressive = false
	var amb: Array[Dictionary] = [{"ai": null, "ship": dead}, {"ai": ai, "ship": alive}]
	dead.free()
	sys._ambush = amb
	sys._ambush_t = 0.0
	await physics_frame
	await physics_frame
	_check("freed ambush entry: the next entry still wakes its pirate", ai.aggressive)
	sys._ambush = []
	alive.queue_free()
	ai.queue_free()
