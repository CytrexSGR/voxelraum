class_name InspectorCam
extends Camera3D
## Free camera of the inspector. Real time (Time.get_ticks_usec), so it works while the tree is paused and at any time
## scale. FREE: WASD along the view, Q/E turn left/right, inspector_up/inspector_down (Y/X on a German keyboard) straight up
## and down in the world, Shift x4 (turning x2), Ctrl x0.25, hold the right mouse button to look, wheel = speed. ORBIT:
## centre = the target's centre of mass every frame (follows moving ships), Q/E and right drag rotate, wheel zooms.

enum Mode { FREE, ORBIT }

const SPEED_MIN := 2.0
const SPEED_MAX := 5000.0
const DIST_MIN := 2.0
const DIST_MAX := 20000.0
const LOOK_SENS := 0.0025
const ORBIT_SENS := 0.005
## rad/s while Q or E is held.
const TURN_RATE := 1.2
const WHEEL_STEP := 1.25
const FOCUS_FACTOR := 2.2

var mode: int = Mode.FREE
var speed := 40.0
var target: VoxelBody
## Set by the camera button box while a button is held: local direction (x right, y up in the world, z back), applied every frame.
var hold_dir := Vector3.ZERO
## False while a UI text field has the keyboard (the shell sets it).
var keys_enabled := true

var _dist := 100.0
var _yaw := 0.0
var _pitch := 0.0
var _last_us := 0
var _rmb := false
var _start_pose := Transform3D.IDENTITY
var _start_set := false


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	near = 0.1
	far = 40000.0
	_last_us = Time.get_ticks_usec()


## Remembers the current pose as the one "Reset view" returns to.
func remember_start() -> void:
	_start_pose = global_transform
	_start_set = true


func reset_view() -> void:
	if _start_set:
		free_fly()
		global_transform = _start_pose
		_read_angles()


func free_fly() -> void:
	mode = Mode.FREE
	target = null
	_release_mouse()


func look_from(eye: Vector3, at: Vector3) -> void:
	mode = Mode.FREE
	target = null
	global_position = eye
	if eye.distance_to(at) > 0.001:
		var up := Vector3.UP if absf((at - eye).normalized().dot(Vector3.UP)) < 0.999 else Vector3.FORWARD
		look_at(at, up)
	_read_angles()


## ORBIT around `b` at `dist` (default: the current distance, or the framing distance when it is the first orbit).
func orbit(b: VoxelBody, dist := -1.0) -> void:
	if b == null or not is_instance_valid(b):
		return
	if dist <= 0.0:
		dist = _dist if mode == Mode.ORBIT and target == b else InspectorStage.extent(b) * FOCUS_FACTOR
	_dist = clampf(dist, DIST_MIN, DIST_MAX)
	target = b
	mode = Mode.ORBIT
	var centre := b.com_world()
	var off := global_position - centre
	if off.length() < 0.01:
		off = Vector3(0.6, 0.35, 1.0)
	var d := off.normalized()
	_pitch = asin(clampf(d.y, -1.0, 1.0))
	_yaw = atan2(d.x, d.z)
	_apply_orbit()


## Orbit `b` at about extent x 2.2.
func focus(b: VoxelBody) -> void:
	if b == null or not is_instance_valid(b):
		return
	orbit(b, InspectorStage.extent(b) * FOCUS_FACTOR)


## Moves along the view by `dir_local` (x right, y up, z back as in the camera basis; WASD gives (0,0,-1) for W), at
## `speed` m/s for `real_dt` seconds. In ORBIT it switches to FREE keeping the pose.
func fly(dir_local: Vector3, real_dt: float) -> void:
	if dir_local == Vector3.ZERO:
		return
	if mode == Mode.ORBIT:
		free_fly()
	global_position += global_transform.basis * dir_local.normalized() * speed * real_dt


## What a right-mouse drag does in ORBIT.
func orbit_rotate(rel: Vector2) -> void:
	if mode != Mode.ORBIT:
		return
	_yaw -= rel.x * ORBIT_SENS
	_pitch = clampf(_pitch + rel.y * ORBIT_SENS, -1.5, 1.5)
	_apply_orbit()


## Mouse look in FREE.
func look_rotate(rel: Vector2) -> void:
	_yaw -= rel.x * LOOK_SENS
	_pitch = clampf(_pitch - rel.y * LOOK_SENS, -1.55, 1.55)
	rotation = Vector3(_pitch, _yaw, 0.0)


## Turns the view to the right by `rad` (negative: left). ORBIT goes round the target and keeps it.
func turn(rad: float) -> void:
	if mode == Mode.ORBIT:
		_yaw -= rad
		_apply_orbit()
	else:
		look_rotate(Vector2(rad / LOOK_SENS, 0.0))


func zoom(steps: float) -> void:
	if mode == Mode.ORBIT:
		_dist = clampf(_dist * pow(WHEEL_STEP, -steps), DIST_MIN, DIST_MAX)
		_apply_orbit()
	else:
		speed = clampf(speed * pow(WHEEL_STEP, steps), SPEED_MIN, SPEED_MAX)


func faster() -> void:
	speed = clampf(speed * WHEEL_STEP, SPEED_MIN, SPEED_MAX)


func slower() -> void:
	speed = clampf(speed / WHEEL_STEP, SPEED_MIN, SPEED_MAX)


func distance() -> float:
	return _dist


func _read_angles() -> void:
	var e := global_transform.basis.get_euler(EULER_ORDER_YXZ)
	_pitch = e.x
	_yaw = e.y


func _apply_orbit() -> void:
	if target == null or not is_instance_valid(target):
		return
	var centre := target.com_world()
	var dir := Vector3(sin(_yaw) * cos(_pitch), sin(_pitch), cos(_yaw) * cos(_pitch))
	global_position = centre + dir * _dist
	look_at(centre, Vector3.UP)


func _process(_dt: float) -> void:
	var now := Time.get_ticks_usec()
	var dt := minf(float(now - _last_us) / 1.0e6, 0.25)
	_last_us = now
	if mode == Mode.ORBIT:
		if target == null or not is_instance_valid(target):
			free_fly()
		else:
			_apply_orbit()
	var dir := Vector3(hold_dir.x, 0.0, hold_dir.z)
	var rise := hold_dir.y
	var spin := 0.0
	if keys_enabled:
		dir.z += Input.get_axis("thrust_forward", "thrust_back")
		dir.x += Input.get_axis("strafe_left", "strafe_right")
		rise += Input.get_axis("inspector_down", "inspector_up")
		spin = Input.get_axis("roll_left", "roll_right")
	var fast := keys_enabled and Input.is_physical_key_pressed(KEY_SHIFT)
	var slow := keys_enabled and not fast and Input.is_physical_key_pressed(KEY_CTRL)
	if spin != 0.0:
		turn(spin * TURN_RATE * (2.0 if fast else 0.25 if slow else 1.0) * dt)
	dir += global_basis.inverse() * Vector3.UP * rise
	if dir != Vector3.ZERO:
		var mult := 4.0 if fast else 0.25 if slow else 1.0
		var keep := speed
		speed = keep * mult
		fly(dir, dt)
		speed = keep


func _unhandled_input(event: InputEvent) -> void:
	var mb := event as InputEventMouseButton
	if mb != null:
		match mb.button_index:
			MOUSE_BUTTON_RIGHT:
				_rmb = mb.pressed
				Input.mouse_mode = Input.MOUSE_MODE_CAPTURED if _rmb else Input.MOUSE_MODE_VISIBLE
				get_viewport().set_input_as_handled()
			MOUSE_BUTTON_WHEEL_UP:
				if mb.pressed:
					zoom(1.0)
					get_viewport().set_input_as_handled()
			MOUSE_BUTTON_WHEEL_DOWN:
				if mb.pressed:
					zoom(-1.0)
					get_viewport().set_input_as_handled()
		return
	var mm := event as InputEventMouseMotion
	if mm != null and _rmb:
		if mode == Mode.ORBIT:
			orbit_rotate(mm.relative)
		else:
			look_rotate(mm.relative)


func _release_mouse() -> void:
	if _rmb:
		_rmb = false
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


func _exit_tree() -> void:
	if _rmb:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
