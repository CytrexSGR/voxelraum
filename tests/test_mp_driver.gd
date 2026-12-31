extends SceneTree
## Multiplayer stage 1, package 1.3a: the PlayerController driver seam (docs/plan-mp-stage1.md, 3.8).
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_mp_driver.gd

var _failed := 0
var _main: Main
var _takeovers := 0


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
	var scratch := OS.get_user_data_dir().path_join("mp_driver_saves")
	DirAccess.make_dir_recursive_absolute(scratch)
	_main = await MpBoot.boot(self, 1, "home", scratch)
	var ctrl := _main.ctrl
	var ship := _main.player
	ctrl.takeover_requested.connect(func() -> void: _takeovers += 1)
	_check("driver: default is empty", ctrl.driver == "")
	await _test_human_path(ctrl, ship)
	await _test_driven(ctrl, ship)
	await _test_takeover(ctrl)
	await _test_snap_back(ctrl, ship)
	await _test_snap_back_turning(ctrl, ship)
	await _test_auto_ignored(ctrl)
	await _test_locked(ctrl, ship)
	await MpBoot.free_main(_main)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


## A node that writes the ship's commands before the controller runs (priority -10 < 0).
func _script_node(ship: Ship, thrust: Vector3, target: Basis) -> Node:
	var n := DriverScript.new()
	n.ship = ship
	n.thrust = thrust
	n.target = target
	n.process_physics_priority = -10
	_main.add_child(n)
	return n


func _angle(a: Basis, b: Basis) -> float:
	return rad_to_deg(a.orthonormalized().get_rotation_quaternion().angle_to(b.orthonormalized().get_rotation_quaternion()))


func _test_human_path(ctrl: PlayerController, ship: Ship) -> void:
	ship.cmd_thrust = Vector3(1, 1, 1)
	ship.cmd_fire = true
	await _frames(2)
	_check("human: driver '' writes cmd_* every tick", ship.cmd_thrust == Vector3.ZERO and not ship.cmd_fire, str(ship.cmd_thrust))
	_check("human: cmd_has_target set", ship.cmd_has_target)


func _test_driven(ctrl: PlayerController, ship: Ship) -> void:
	var target := (ship.global_basis * Basis(Vector3.UP, deg_to_rad(35.0))).orthonormalized()
	var n := _script_node(ship, Vector3(0, 0, 1), target)
	ctrl.set_driver("agent:x")
	_check("driven: driver set", ctrl.driver == "agent:x")
	await _frames(60)
	await process_frame
	_check("driven: cmd_thrust is the script's", ship.cmd_thrust == Vector3(0, 0, 1), str(ship.cmd_thrust))
	_check("driven: cmd_target is the script's", _angle(ship.cmd_target, target) < 0.01, str(_angle(ship.cmd_target, target)))
	_check("driven: aim follows cmd_target within 1 degree", _angle(ctrl.aim, target) < 1.0, str(_angle(ctrl.aim, target)))
	_check("driven: controller wrote no soft target / aim point", ship.soft_target == null)
	var ax := ship.cmd_has_target
	n.free()
	await _frames(3)
	_check("driven: without the script nothing resets cmd_thrust", ship.cmd_thrust == Vector3(0, 0, 1) and ax)
	# No cmd_has_target: aim falls back to the ship basis.
	ship.cmd_has_target = false
	await process_frame
	var sb := ship.get_global_transform_interpolated().basis
	_check("driven: no cmd_target -> aim is the ship basis", _angle(ctrl.aim, sb) < 0.5, str(_angle(ctrl.aim, sb)))
	ship.cmd_has_target = true
	# Mouse and free look are drained.
	ctrl.free_look = Vector2(1, 1)
	ctrl._mouse = Vector2(50, 50)
	await process_frame
	_check("driven: free_look and _mouse drained", ctrl.free_look == Vector2.ZERO and ctrl._mouse == Vector2.ZERO)
	ctrl.set_driver("")
	ship.cmd_thrust = Vector3.ZERO


func _test_takeover(ctrl: PlayerController) -> void:
	ctrl.set_driver("agent:x")
	_takeovers = 0
	await _frames(3)
	_check("takeover: nothing pressed -> none", _takeovers == 0)
	Input.action_press("thrust_forward")
	await _frames(5)
	_check("takeover: thrust_forward press emits exactly once", _takeovers == 1, str(_takeovers))
	await _frames(20)
	_check("takeover: held key does not repeat", _takeovers == 1, str(_takeovers))
	Input.action_press("boost")
	await _frames(3)
	_check("takeover: a second key while held does not repeat", _takeovers == 1, str(_takeovers))
	Input.action_release("thrust_forward")
	Input.action_release("boost")
	await _frames(3)
	Input.action_press("roll_left")
	await _frames(3)
	_check("takeover: new press after release emits again", _takeovers == 2, str(_takeovers))
	Input.action_release("roll_left")
	await _frames(3)
	Input.action_press("fire")
	await _frames(3)
	_check("takeover: fire press counts without a captured mouse", _takeovers == 3, str(_takeovers))
	Input.action_release("fire")
	await _frames(3)
	Input.action_press("fire_secondary")
	await _frames(3)
	_check("takeover: fire_secondary press counts without a captured mouse", _takeovers == 4, str(_takeovers))
	Input.action_release("fire_secondary")
	await _frames(3)
	_takeovers -= 2   # the two fire presses are accounted for; the numbers below count from 2 again
	# Mouse motion: 30 px is below the 40 px threshold, 50 px within 0.25 s is above.
	ctrl._note_mouse(30.0)
	await _frames(2)
	_check("takeover: 30 px of mouse motion does not trigger", _takeovers == 2, str(_takeovers))
	ctrl._note_mouse(25.0)
	await _frames(2)
	_check("takeover: 55 px within 0.25 s triggers", _takeovers == 3, str(_takeovers))
	ctrl._motion.clear()
	await _frames(3)
	ctrl._motion.append(Vector2(Time.get_ticks_msec() / 1000.0 - 1.0, 100.0))   # 100 px, a second ago
	await _frames(3)
	_check("takeover: old motion ages out of the window", _takeovers == 3, str(_takeovers))
	# Keys already held when the driver is set do not count as touching.
	ctrl.set_driver("")
	Input.action_press("thrust_up")
	ctrl.set_driver("agent:y")
	await _frames(5)
	_check("takeover: key held at set_driver time does not fire", _takeovers == 3, str(_takeovers))
	Input.action_release("thrust_up")
	ctrl.set_driver("")


func _test_snap_back(ctrl: PlayerController, ship: Ship) -> void:
	var n := _script_node(ship, Vector3.ZERO, ship.global_basis)
	ctrl.set_driver("agent:x")
	await _frames(20)
	await process_frame
	# The camera lags the ship while driven (here by force): taking back puts it on the ship at once.
	ctrl.aim = (ctrl.aim * Basis(Vector3.UP, deg_to_rad(40.0))).orthonormalized()
	_check("snap: aim is off the ship basis while driven", _angle(ctrl.aim, ship.global_basis) > 20.0, str(_angle(ctrl.aim, ship.global_basis)))
	n.free()
	ctrl._mouse = Vector2(10, 10)
	ctrl.free_look = Vector2(0.5, 0.5)
	ship.cmd_thrust = Vector3(1, 0, 0)
	ship.cmd_fire = true
	ctrl.set_driver("")
	_check("snap: cmd_* zeroed at once", ship.cmd_thrust == Vector3.ZERO and not ship.cmd_fire and not ship.cmd_boost and not ship.cmd_brake)
	_check("snap: _mouse and free_look reset", ctrl._mouse == Vector2.ZERO and ctrl.free_look == Vector2.ZERO)
	await process_frame
	var sb := ship.get_global_transform_interpolated().basis
	_check("snap: aim equals the ship basis within 0.5 degrees on the next frame", _angle(ctrl.aim, sb) < 0.5, str(_angle(ctrl.aim, sb)))
	ship.cmd_thrust = Vector3(1, 1, 1)
	await _frames(2)
	_check("snap: human path resumed", ship.cmd_thrust == Vector3.ZERO)


class Spin:
	extends Node
	var ship: Ship
	var t: Basis
	func _physics_process(d: float) -> void:
		t = (Basis(Vector3.UP, deg_to_rad(100.0) * d) * t).orthonormalized()
		ship.cmd_target = t
		ship.cmd_has_target = true


## Reads the aim error after the controller's own _process of the same frame.
class Probe:
	extends Node
	var ctrl: PlayerController
	var ship: Ship
	var err: Array[float] = []
	func _process(_d: float) -> void:
		var a := ctrl.aim.orthonormalized().get_rotation_quaternion()
		err.append(rad_to_deg(a.angle_to(ship.get_global_transform_interpolated().basis.orthonormalized().get_rotation_quaternion())))


## Owner takeover mid-manoeuvre: the ship still turns at about 100 deg/s, aim must keep on the ship basis.
func _test_snap_back_turning(ctrl: PlayerController, ship: Ship) -> void:
	var n := Spin.new()
	n.ship = ship
	n.t = ship.global_basis
	n.process_physics_priority = -10
	_main.add_child(n)
	ctrl.set_driver("agent:t")
	await _frames(90)
	await process_frame
	_check("snap turning: ship really turns", ship.angular_velocity.length() > 1.0, str(ship.angular_velocity.length()))
	n.free()
	var pr := Probe.new()
	pr.ctrl = ctrl
	pr.ship = ship
	pr.process_priority = 100
	_main.add_child(pr)
	ctrl.set_driver("")
	await _frames(4)
	var worst := 0.0
	for e in pr.err:
		worst = maxf(worst, e)
	_check("snap turning: aim within 0.5 degrees of the ship for the first frames", pr.err.size() > 0 and worst < 0.5, str(pr.err))
	pr.free()
	await _frames(120)
	await process_frame
	_check("snap turning: resync ends, lead stays bounded", _angle(ctrl.aim, ship.get_global_transform_interpolated().basis) < 5.0)


func _test_auto_ignored(ctrl: PlayerController) -> void:
	ctrl.auto = {"turn": Vector2.ZERO}
	ctrl.set_driver("agent:z")
	_check("auto: set_driver ignored while auto is set", ctrl.driver == "")
	ctrl.auto = {}


func _test_locked(ctrl: PlayerController, ship: Ship) -> void:
	var n := _script_node(ship, Vector3(0, 1, 0), ship.global_basis)
	ctrl.set_driver("agent:l")
	ctrl.set_locked(true)
	await _frames(5)
	_check("locked: with driver and locked the controller writes nothing", ship.cmd_thrust == Vector3(0, 1, 0), str(ship.cmd_thrust))
	_takeovers = 0
	Input.action_press("thrust_forward")
	await _frames(3)
	_check("locked: a modal swallows takeover", _takeovers == 0, str(_takeovers))
	Input.action_release("thrust_forward")
	ctrl.set_locked(false)
	n.free()
	ctrl.set_driver("")


class DriverScript:
	extends Node
	var ship: Ship
	var thrust := Vector3.ZERO
	var target := Basis.IDENTITY

	func _physics_process(_d: float) -> void:
		if ship != null and is_instance_valid(ship):
			ship.cmd_thrust = thrust
			ship.cmd_target = target
			ship.cmd_has_target = true
