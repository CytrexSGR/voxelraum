extends SceneTree
## Multiplayer stage 1, package 1.5: NPC flight does not change when the flight primitives move into `Steer`
## (docs/plan-mp-stage1.md, 1.5). 200 seeded inputs (no obstacle) and 100 with a sphere field in front: the `cmd_*`
## outputs of NpcPilot's `_fly/_face/_hold/_decel/_look_basis` are compared byte for byte with the table recorded
## before the extraction (tests/fixtures/steer_parity.json, var_to_bytes as hex).
## Run:    tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_steer_parity.gd
## Record: tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_steer_parity.gd -- --record
## (record only after a wanted change of the math; the fixture is committed. Recorded again on 2027-01-01 for
## `Steer._drift`: 38 of the 100 field cases, the thrust of `_fly` only.)

const FIXTURE := "res://tests/fixtures/steer_parity.json"
const N_FREE := 200
const N_FIELD := 100

var _failed := 0
var _holder: Node3D
var _ship: Ship
var _pilot: NpcPilot
var _rng := RandomNumberGenerator.new()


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
	Rand.seed_all(5)
	_rng.seed = 5
	_holder = Node3D.new()
	root.add_child(_holder)
	_ship = Ship.new()
	_holder.add_child(_ship)
	# An NPC hull: the table holds NPC numbers, not those of a 1 m design of the player (docs/plan-block-size.md).
	_ship.setup_ship(Fleet.blueprint("frigate", "", 3).merged({"own_design": false}), 0)
	_pilot = NpcPilot.new()
	_pilot.ship = _ship
	var field := Node3D.new()
	_holder.add_child(field)
	for i in 30:
		var b := StaticBody3D.new()
		var cs := CollisionShape3D.new()
		var sp := SphereShape3D.new()
		sp.radius = 140.0
		cs.shape = sp
		b.add_child(cs)
		field.add_child(b)
		b.global_position = Vector3(_rng.randf_range(-400, 400), _rng.randf_range(-250, 250), _rng.randf_range(-400, 400)) + Vector3(5000, 0, 0)
	await physics_frame
	await physics_frame
	var rows: Array[String] = []
	var hits := 0
	for i in N_FREE:
		hits += _case(rows, Vector3.ZERO)
	for i in N_FIELD:
		hits += _case(rows, Vector3(5000, 0, 0))
	print("cases ", rows.size(), " avoid-changed ", hits)
	var recording := OS.get_cmdline_user_args().has("--record")
	if recording:
		var f := FileAccess.open(FIXTURE, FileAccess.WRITE)
		f.store_string(JSON.stringify({"seed": 5, "n_free": N_FREE, "n_field": N_FIELD, "avoid_changed": hits, "rows": rows}, "\t"))
		f.close()
		print("recorded ", rows.size(), " rows to ", FIXTURE)
	else:
		var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(FIXTURE))
		_check("fixture readable", data is Dictionary)
		if data is Dictionary:
			var d := data as Dictionary
			var want := d["rows"] as Array
			_check("fixture size", want.size() == rows.size(), "%d vs %d" % [want.size(), rows.size()])
			var bad := 0
			var first := -1
			for i in mini(want.size(), rows.size()):
				if want[i] != rows[i]:
					bad += 1
					if first < 0:
						first = i
			_check("outputs byte-identical to the recorded table", bad == 0, "%d rows differ, first %d" % [bad, first])
			_check("field cases exercised avoid", hits >= 15 and hits == (d["avoid_changed"] as int), "%d" % hits)
	root.remove_child(_holder)
	_holder.free()
	_pilot.free()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


## One random input; appends the hex of every output and returns 1 when the obstacle ray bent the heading.
func _case(rows: Array[String], centre: Vector3) -> int:
	var axis := Vector3(_rng.randf_range(-1, 1), _rng.randf_range(-1, 1), _rng.randf_range(-1, 1))
	axis = axis.normalized() if axis.length() > 0.1 else Vector3.UP
	var b := Basis(axis, _rng.randf_range(0.0, TAU))
	var spread := 1.0 if centre == Vector3.ZERO else 0.6
	var pos := centre + Vector3(_rng.randf_range(-700, 700), _rng.randf_range(-300, 300), _rng.randf_range(-700, 700)) * spread
	var vel := Vector3(_rng.randf_range(-1, 1), _rng.randf_range(-1, 1), _rng.randf_range(-1, 1)) * _rng.randf_range(0.0, 90.0)
	var target := centre + Vector3(_rng.randf_range(-3000, 3000), _rng.randf_range(-800, 800), _rng.randf_range(-3000, 3000))
	var limit := _rng.randf_range(8.0, 130.0)
	var stop := _rng.randf() < 0.6
	_ship.global_transform = Transform3D(b, pos)
	_ship.linear_velocity = vel
	_ship.mass = _rng.randf_range(20.0, 400.0)
	var out: Array = []
	_clear()
	_pilot._fly(target, limit, stop)
	out.append(_snap())
	out.append(_pilot._avoid_close)
	var dir := (target - pos).normalized()
	var bent := _pilot._avoid(pos, dir, b.orthonormalized())
	out.append(bent)
	out.append(_pilot._avoid_close)
	_clear()
	_pilot._face(target, 0.016)
	out.append(_snap())
	_clear()
	_pilot._hold()
	out.append(_snap())
	out.append(_pilot._decel())
	out.append(_pilot._look_basis(dir, b.orthonormalized()))
	rows.append(var_to_bytes(out).hex_encode())
	return 1 if not bent.is_equal_approx(dir) else 0


func _clear() -> void:
	_ship.cmd_thrust = Vector3(9, 9, 9)
	_ship.cmd_target = Basis.IDENTITY
	_ship.cmd_has_target = false
	_ship.cmd_brake = false
	_ship.cmd_boost = true


func _snap() -> Array:
	return [_ship.cmd_target, _ship.cmd_has_target, _ship.cmd_thrust, _ship.cmd_brake, _ship.cmd_boost]
