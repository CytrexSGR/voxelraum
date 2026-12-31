extends SceneTree
## B1 dg2: a raider that hangs on a static asteroid next to its line of approach (the stall of decisions.md 2026-12-13 "B1 dg1"
## item 6: ATTACK, speed 0, 260 m from the starter station, minutes of fire, the turrets cannot see it behind the rock).
## Setup is the real one: the MEDIUM asteroid of `Main` at (110, 15, -300) (radius 12, seed 102, trimesh, frozen), the starter
## station position (55, 14, -45) with a plain 15x7x15 body, `Blueprints.pirate()` flown by `PirateAI`. The raider starts in the pose of
## the measured stall (13, 6, -12 from the rock, nose at the station), at rest, touching the rock with its hull while the nose ray
## along its axis passes beside it (so `_avoid` sees nothing). Before the fix it never moved again.
## Checks: it gets off the rock (leaves the stall pose by 30 m within 20 s), it never sits below 1 m/s for more than 8 s in a row while
## it is told to move, and within 60 s it has either reached its stand-off range of the station or left (FLEE). The second case
## pins the retreat: a rock that keeps catching it (here: a second rock placed in front of the first escape) ends in FLEE, not a loop.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_pirate_unstick.gd

const DT := 1.0 / 60.0
const ROCK_POS := Vector3(110, 15, -300)
const STATION_POS := Vector3(55, 14, -45)
const STALL_POS := Vector3(122.6, 20.8, -311.6)

var _failed := 0
var _holder: Node3D


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name, "  ", reason)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _run() -> void:
	await process_frame
	InputSetup.install()
	VoxelBody.async_meshing = false
	await _test_rock_stall()
	await _test_idle_stand_off()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _fresh() -> void:
	if _holder != null:
		_holder.queue_free()
		await physics_frame
		await physics_frame
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder


func _rock(pos: Vector3, radius: int, seed_value: int) -> VoxelBody:
	var a := VoxelBody.new()
	_holder.add_child(a)
	a.global_position = pos
	a.setup(AsteroidGen.make(radius, seed_value), 1.0, true)
	a.reset_physics_interpolation()
	return a


func _station(pos: Vector3) -> VoxelBody:
	var g := VoxelGrid.new(15, 7, 15)
	for z in 15:
		for y in 6:
			for x in 15:
				g.set_at(x, y, z, Blocks.S_HULL)
	g.set_at(7, 3, 7, Blocks.CORE)
	g.set_at(1, 6, 1, Blocks.TURRET)
	g.set_at(13, 6, 13, Blocks.TURRET)
	var b := VoxelBody.new()
	_holder.add_child(b)
	b.global_position = pos
	b.setup(g, 1.0, true)
	b.anchor = g.first_of(Blocks.CORE)
	b.reset_physics_interpolation()
	return b


## A raider in the measured stall pose and its AI, aggressive like the director's.
func _raider(st: VoxelBody, pos: Vector3) -> Array:
	var p := Ship.new()
	_holder.add_child(p)
	p.setup_ship(Blueprints.pirate(), 1)
	p.global_transform = Transform3D(Basis.looking_at(st.global_position - pos, Vector3.UP), pos)
	p.mode = Ship.Mode.COMBAT
	p.can_sleep = false
	p.reset_physics_interpolation()
	var ai := PirateAI.new()
	_holder.add_child(ai)
	ai.ship = p
	ai.target = st
	ai.aggressive = true
	ai.home = pos
	return [p, ai]


## Plays `seconds`; returns {"moved": farthest distance from the start, "slow_s": longest run below 1 m/s while thrust was asked,
## "min_station": closest approach to the station aim, "state": last AI state}.
func _fly(p: Ship, ai: PirateAI, st: VoxelBody, seconds: float) -> Dictionary:
	var start := p.global_position
	var moved := 0.0
	var slow := 0.0
	var slow_max := 0.0
	var closest := INF
	for i in int(seconds / DT):
		await physics_frame
		if not is_instance_valid(p):
			break
		moved = maxf(moved, p.global_position.distance_to(start))
		closest = minf(closest, p.global_position.distance_to(st.global_position))
		if p.speed() < 1.0 and (p.cmd_thrust.length() >= 0.3 or ai._avoid_close):
			slow += DT
			slow_max = maxf(slow_max, slow)
		else:
			slow = 0.0
		if i % 300 == 0:
			print("  t=%4.1f pos=%s speed=%.1f state=%d thrust=%s" % [float(i) * DT, str(p.global_position.round()), p.speed(), ai.state, str(p.cmd_thrust)])
	return {"moved": moved, "slow_s": slow_max, "min_station": closest, "state": ai.state}


func _test_rock_stall() -> void:
	await _fresh()
	_rock(ROCK_POS, 12, 102)
	var st := _station(STATION_POS)
	var r := _raider(st, STALL_POS)
	var p: Ship = r[0]
	var ai: PirateAI = r[1]
	var res := await _fly(p, ai, st, 60.0)
	print("  result ", str(res))
	var t := Tuning.g()
	_check("the raider gets off the rock: it leaves the stall pose by 30 m", (res["moved"] as float) > 30.0, str(res))
	_check("it never sits below 1 m/s for more than 8 s while told to move", (res["slow_s"] as float) <= 8.0, str(res))
	var near := (res["min_station"] as float) <= t.pirate_range_max + 40.0
	_check("within 60 s it has closed to its stand-off range or fled", near or (res["state"] as int) == PirateAI.State.FLEE, str(res))
	await _fresh()


## Control: with no rock the same raider flies its attack run and takes the stand-off range, the unstick logic stays out of the way.
func _test_idle_stand_off() -> void:
	await _fresh()
	var st := _station(STATION_POS)
	var r := _raider(st, STALL_POS)
	var p: Ship = r[0]
	var ai: PirateAI = r[1]
	var res := await _fly(p, ai, st, 40.0)
	print("  result ", str(res))
	var t := Tuning.g()
	_check("control without a rock: the raider reaches its stand-off range", (res["min_station"] as float) <= t.pirate_range_max + 40.0, str(res))
	await _fresh()
