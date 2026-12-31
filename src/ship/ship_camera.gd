class_name ShipCamera
extends Camera3D
## First person (cockpit) and third person (chase along the aim) camera. Not a child of the ship.

var ship: Ship
var ctrl: PlayerController
var third := true  ## default view: shoulder / third person
var dist := 26.0

## Build mode: while set, the camera orbits this body instead of following the ship.
var orbit_target: VoxelBody
var orbit_yaw := 0.0
var orbit_pitch := 0.4
var orbit_dist := 40.0
## Turn of the view about the body's long axis (rad): on the screen the body rolls. 0 = the body's own up is up.
var orbit_roll := 0.0
var _level_on := false
var _orbit_anchor := Vector3.ZERO
## Focus shift from the body's centre of mass (world axes of the camera plane), metres.
var orbit_focus := Vector3.ZERO
## Smooth refocus (F / double click): focus and distance glide towards these while `_goal_on`.
var _goal_on := false
var _goal_focus := Vector3.ZERO
var _goal_dist := 0.0
## Watch and photo mode (`orbit_watch`): the centre rides on the interpolated pose of a moving body while the view keeps its
## own upright, so a turning ship does not swing the picture. Limits and field of view of their own; 0 = the build view's.
var orbit_follow := false
var orbit_min := 0.0
var orbit_max := 0.0
var orbit_fov := 0.0
var _follow_basis := Basis.IDENTITY

const ORBIT_DIST_MIN := 4.0
## Start distance per metre of the built longest side: the body fills about half of the picture.
const ORBIT_START := 0.85
const ORBIT_START_MIN := 10.0
const ORBIT_START_MAX := 120.0
const ORBIT_DIST_MAX := 220.0
const ORBIT_PITCH_MAX := 1.5
const ORBIT_BLEND := 0.45
## Chase and orbit distances grow with ships built longer than this (docs/plan-block-size.md, rule 5).
const CHASE_REF_M := 18.0

var _blend_from := Transform3D.IDENTITY
var _blend_t := 1.0
var _shake := 0.0
var _fov_now := 0.0
var _rng := Rand.make()


func _init() -> void:
	# The camera is placed in _process (from the ship's interpolated transform, or the build orbit).
	# Engine interpolation on top would render and pick through a pose up to one tick old, so the
	# ray under the cursor would wobble with the frame's interpolation fraction.
	physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF


func _ready() -> void:
	var t := Tuning.g()
	dist = t.tp_dist
	_fov_now = t.fov
	fov = t.fov
	near = 0.08
	far = 16000.0


func add_shake(amount: float) -> void:
	_shake = minf(_shake + maxf(amount, 0.0), 1.5)


func toggle() -> void:
	third = not third


## Positive step zooms in (closer), negative out. Zooming in past the minimum switches to first
## person; zooming out from first person enters third person at the minimum distance.
func zoom(step: int) -> void:
	var t := Tuning.g()
	if step == 0:
		return
	if not third:
		if step < 0:
			third = true
			dist = t.tp_dist_min * 1.15
		return
	dist *= pow(0.85, float(step))
	if dist < t.tp_dist_min:
		third = false
		dist = t.tp_dist_min * 1.15
	dist = minf(dist, t.tp_dist_max)


## Starts orbiting `body`, looking along the current view so the switch does not jump.
func orbit_begin(body: VoxelBody) -> void:
	# The orbit centre is pinned in the body's frame at the start: building shifts the centre of mass,
	# and a centre that follows it would nudge the view (and the cell under the cursor) on every edit.
	_orbit_anchor = body.global_transform.affine_inverse() * body.com_world()
	_blend_from = global_transform
	_blend_t = 0.0
	orbit_target = body
	orbit_follow = false
	orbit_min = 0.0
	orbit_max = 0.0
	orbit_fov = 0.0
	orbit_focus = Vector3.ZERO
	orbit_roll = 0.0
	_level_on = false
	_goal_on = false
	orbit_dist = clampf(built_extent(body) * ORBIT_START, ORBIT_START_MIN, ORBIT_START_MAX * length_scale(body))
	var from_body := global_position - body.com_world()
	if from_body.length() > 0.1:
		var d := orbit_frame().inverse() * from_body.normalized()
		orbit_yaw = atan2(d.x, d.z)
		orbit_pitch = clampf(asin(clampf(d.y, -1.0, 1.0)), -ORBIT_PITCH_MAX, ORBIT_PITCH_MAX)


## Orbits `body` to look at it: from `near` to `far` metres, starting at `start`.
func orbit_watch(body: VoxelBody, near_m: float, far_m: float, start: float) -> void:
	orbit_begin(body)
	_follow_basis = body.global_transform.basis.orthonormalized()
	orbit_follow = true
	orbit_min = near_m
	orbit_max = far_m
	orbit_dist = clampf(start, near_m, far_m)


## Factor on the camera distances for `body`, 1 for a station and a ship up to `CHASE_REF_M`.
static func length_scale(body: VoxelBody) -> float:
	var s := body as Ship
	return maxf(1.0, s.built_m / CHASE_REF_M) if s != null else 1.0


## Factor on the closest distances of the build view: a player's ship of bigger blocks is looked at from as many blocks
## away as a 0.5 m one.
static func block_scale(body: VoxelBody) -> float:
	var s := body as Ship
	return maxf(1.0, s.voxel_size / 0.5) if s != null and s.faction_id == "" else 1.0


func _orbit_near() -> float:
	if orbit_min > 0.0:
		return orbit_min
	return ORBIT_DIST_MIN * block_scale(orbit_target)


func _orbit_far() -> float:
	if orbit_max > 0.0:
		return orbit_max
	return ORBIT_DIST_MAX * (length_scale(orbit_target) if orbit_target != null else 1.0)


## Longest side in metres of what is built; the grid itself is larger (free cells around the hull). Without the native
## core the grid counts.
static func built_extent(body: VoxelBody) -> float:
	var g := body.grid
	var side := maxi(g.sx, maxi(g.sy, g.sz))
	if NativeCore.enabled():
		var r: Variant = NativeCore.grid_bounds(g)
		if r is PackedInt32Array and (r as PackedInt32Array).size() == 6:
			var b := r as PackedInt32Array
			side = maxi(b[3] - b[0], maxi(b[4] - b[1], b[5] - b[2])) + 1
	return float(side) * body.voxel_size


## World position of the pinned orbit centre (without the focus offset).
func orbit_centre() -> Vector3:
	var xf := orbit_target.get_global_transform_interpolated() if orbit_follow else orbit_target.global_transform
	return xf * _orbit_anchor


func orbit_end() -> void:
	_blend_from = global_transform
	_blend_t = 0.0
	orbit_target = null


## What the orbit counts as upright: the body's own axes, so a ship at rest at any angle in space stands straight in the
## view, turned by `orbit_roll`.
func orbit_frame() -> Basis:
	var upright := _follow_basis if orbit_follow else orbit_target.global_transform.basis.orthonormalized()
	return upright * Basis(Vector3.BACK, orbit_roll)


## Rolls the body on the screen by `angle` (rad), clockwise for a positive angle, whichever end of it faces the camera.
func orbit_turn(angle: float, seen_from_behind := true) -> void:
	_level_on = false
	orbit_roll = wrapf(orbit_roll + (angle if seen_from_behind else -angle), -PI, PI)


## True when the camera looks along the body's nose rather than against it.
func orbit_from_behind() -> bool:
	return global_transform.basis.z.dot(orbit_target.global_transform.basis.z) >= 0.0


## Glides back to upright.
func orbit_level() -> void:
	_level_on = true


## Mouse motion in pixels.
func orbit_rotate(rel: Vector2) -> void:
	var k := Tuning.g().mouse_sens * 1.4
	orbit_yaw = wrapf(orbit_yaw - rel.x * k, -PI, PI)
	orbit_pitch = clampf(orbit_pitch + rel.y * k, -ORBIT_PITCH_MAX, ORBIT_PITCH_MAX)


## Positive step zooms in.
func orbit_zoom(step: int) -> void:
	_goal_on = false
	orbit_dist = clampf(orbit_dist * pow(0.88, float(step)), _orbit_near(), _orbit_far())


## Positive step zooms in, towards the world point under the cursor: the point keeps its screen
## position while the view gets closer (or further away for a negative step).
func orbit_zoom_at(step: int, point: Vector3) -> void:
	_goal_on = false
	var before := orbit_dist
	orbit_dist = clampf(orbit_dist * pow(0.88, float(step)), _orbit_near(), _orbit_far())
	var f := orbit_dist / before
	if is_equal_approx(f, 1.0) or orbit_target == null:
		return
	var centre := orbit_centre() + orbit_focus
	orbit_focus += (point - centre) * (1.0 - f)
	_limit_focus()


## Camera-relative pan of the focus point (x right, y up, z back), `amount` in metres.
func orbit_pan(dir: Vector3, amount: float) -> void:
	_goal_on = false
	orbit_focus += global_transform.basis * dir * amount
	_limit_focus()


## Drag pan in the view plane: the focus follows the mouse so the scene sticks to the cursor.
## `rel` in pixels, `view_h` the viewport height in pixels.
func orbit_pan_screen(rel: Vector2, view_h: float) -> void:
	var per_px := 2.0 * tan(deg_to_rad(fov) * 0.5) * orbit_dist / maxf(view_h, 1.0)
	orbit_pan(Vector3(-rel.x, rel.y, 0.0), per_px)


## Glides the orbit centre to `point` (world) and, when `dist` > 0, the distance to at most `dist`.
func orbit_focus_on(point: Vector3, dist := -1.0) -> void:
	if orbit_target == null:
		return
	_goal_focus = point - orbit_centre()
	_goal_dist = minf(orbit_dist, dist) if dist > 0.0 else orbit_dist
	_goal_dist = clampf(_goal_dist, _orbit_near(), _orbit_far())
	_goal_on = true


func _limit_focus() -> void:
	var ext := 0.0
	if orbit_target != null:
		ext = float(maxi(orbit_target.grid.sx, maxi(orbit_target.grid.sy, orbit_target.grid.sz))) * orbit_target.voxel_size
	var lim := orbit_dist * 1.5 + 30.0 + ext
	if orbit_focus.length() > lim:
		orbit_focus = orbit_focus.normalized() * lim


func orbit_transform() -> Transform3D:
	var bas := orbit_frame() * Basis(Vector3.UP, orbit_yaw) * Basis(Vector3.RIGHT, -orbit_pitch)
	var centre := orbit_centre() + orbit_focus
	return Transform3D(bas, centre + bas * Vector3(0.0, 0.0, orbit_dist))


func _process_orbit(delta: float) -> void:
	if _goal_on:
		var k := 1.0 - exp(-9.0 * delta)
		orbit_focus = orbit_focus.lerp(_goal_focus, k)
		orbit_dist = lerpf(orbit_dist, _goal_dist, k)
		if orbit_focus.distance_to(_goal_focus) < 0.02 and absf(orbit_dist - _goal_dist) < 0.02:
			orbit_focus = _goal_focus
			orbit_dist = _goal_dist
			_goal_on = false
	if _level_on:
		orbit_roll = lerp_angle(orbit_roll, 0.0, 1.0 - exp(-9.0 * delta))
		if absf(orbit_roll) < 0.002:
			orbit_roll = 0.0
			_level_on = false
	_blend_t += delta / ORBIT_BLEND
	var xf := orbit_transform()
	if _blend_t < 1.0:
		var k := smoothstep(0.0, 1.0, _blend_t)
		var q := _blend_from.basis.get_rotation_quaternion().slerp(xf.basis.get_rotation_quaternion(), k)
		xf = Transform3D(Basis(q), _blend_from.origin.lerp(xf.origin, k))
	global_transform = xf
	_fov_now = lerpf(_fov_now, orbit_fov if orbit_fov > 0.0 else Tuning.g().fov, 1.0 - exp(-6.0 * delta))
	fov = _fov_now


func _process(delta: float) -> void:
	if orbit_target != null:
		if is_instance_valid(orbit_target) and orbit_target.is_inside_tree():
			_process_orbit(delta)
			return
		orbit_target = null
	if ship == null or not is_instance_valid(ship) or not ship.is_inside_tree():
		return
	var t := Tuning.g()
	var xf := ship.get_global_transform_interpolated()
	var sb := xf.basis.orthonormalized()
	var ab := sb
	var fl := Vector2.ZERO
	if ctrl != null and is_instance_valid(ctrl):
		ab = ctrl.aim.orthonormalized()
		fl = ctrl.free_look
	var look := ab * Basis(Vector3.UP, -fl.x) * Basis(Vector3.RIGHT, fl.y)
	var pos: Vector3
	var bas: Basis
	if third:
		bas = look
		var d := dist * length_scale(ship)   # `dist` stays the player's zoom step
		pos = xf * ship.center_of_mass + bas * Vector3(0.0, d * t.tp_height, d)
		# Tilt down along the aim: the ship sits in the lower third, the reticle and a target ahead above the hull.
		bas = bas * Basis(Vector3.RIGHT, -deg_to_rad(t.tp_tilt_deg))
	else:
		pos = xf * ship.cockpit_local
		var qs := sb.get_rotation_quaternion()
		var qa := ab.get_rotation_quaternion()
		if qs.dot(qa) < 0.0:
			qa = Quaternion(-qa.x, -qa.y, -qa.z, -qa.w)
		var qf := qs.slerp(qa, t.fp_follow)
		bas = Basis(qf.normalized()) * Basis(Vector3.UP, -fl.x) * Basis(Vector3.RIGHT, fl.y)
	bas = bas.orthonormalized()
	if _shake > 0.001:
		var s := _shake
		pos += Vector3(_rng.randf_range(-1, 1), _rng.randf_range(-1, 1), _rng.randf_range(-1, 1)) * s * 0.12
		bas = bas * Basis.from_euler(Vector3(_rng.randf_range(-1, 1), _rng.randf_range(-1, 1), _rng.randf_range(-1, 1)) * s * 0.012)
		_shake *= exp(-5.0 * delta)
	else:
		_shake = 0.0
	var follow := Transform3D(bas, pos)
	if _blend_t < 1.0:
		_blend_t += delta / ORBIT_BLEND
		var k := smoothstep(0.0, 1.0, _blend_t)
		var q := _blend_from.basis.get_rotation_quaternion().slerp(follow.basis.get_rotation_quaternion(), k)
		follow = Transform3D(Basis(q), _blend_from.origin.lerp(follow.origin, k))
	global_transform = follow
	var sp := clampf(ship.speed() / maxf(t.max_speed, 1.0), 0.0, 2.0)
	var fov_target := t.fov + t.fov_speed_add * sp
	_fov_now = lerpf(_fov_now, fov_target, 1.0 - exp(-3.0 * delta))
	fov = _fov_now
