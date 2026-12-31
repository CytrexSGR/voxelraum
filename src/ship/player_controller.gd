class_name PlayerController
extends Node
## Turns device input (or the `auto` dictionary) into ship commands. Mouse aim: the mouse moves
## `aim`, an orientation that may lead the ship nose by `max_lead_deg`; flight assist turns the
## ship towards it.

var ship: Ship
var cam: ShipCamera
var aim := Basis.IDENTITY
## Camera offset while free look is held: x yaw (right +), y pitch (up +), radians.
var free_look := Vector2.ZERO
var auto: Dictionary = {}
## The target the player picked (Main sets it, null in bare test scenes): a picked hostile ship is preferred as soft target.
var nav: NavTarget
## True while a UiModal screen is open: no flight input, ship commands zeroed (UiModal sets it).
var locked := false

const AIM_RAY_LENGTH := 2000.0
const FREE_LOOK_MAX := Vector2(2.4, 1.3)

## Seconds between two soft-target searches.
const SOFT_TICK := 0.1

var _mouse := Vector2.ZERO
var _aim_inited := false
var _soft_t := 0.0
## A subsystem chosen on a target that left the reticle is kept for so long.
const SUB_WAIT_S := 10.0
var _sub_body: WeakRef
var _sub_waiting := -1
var _sub_wait_s := 0.0

# --- mp driver (docs/plan-mp-stage1.md 3.8) ---
## The owner touched a flight control while a driver was set (once per press).
signal takeover_requested
## "" = the human drives; else the seat id whose intents drive this ship.
var driver := ""
## While driven by the player's own "Fly there": mouse and stick look around instead of counting as taking over.
var free_cam := false

## Captured mouse motion above this many pixels within `TAKEOVER_WINDOW_S` counts as touching the controls.
const TAKEOVER_PX := 40.0
const TAKEOVER_WINDOW_S := 0.25
const TAKEOVER_ACTIONS: Array[StringName] = [&"thrust_forward", &"thrust_back", &"thrust_up", &"thrust_down",
	&"strafe_left", &"strafe_right", &"roll_left", &"roll_right", &"boost", &"brake"]
const TAKEOVER_FIRE: Array[StringName] = [&"fire", &"fire_secondary"]

var _takeover_latched := false
## After taking back, `aim` follows the ship basis while the ship is still turning (no camera/ship jump), until the
## owner moves the mouse, the turn has died down or `RESYNC_MAX_S` has passed.
const RESYNC_MAX_S := 1.5
const RESYNC_DONE_RAD_S := 0.02
var _resync_t := 0.0
var _motion: Array[Vector2] = []   # (time in seconds, pixels) of recent mouse motion while driven


## Hands the ship to the seat `seat_id`, or back to the human with "". Ignored (with a warning) while `auto` is set.
func set_driver(seat_id: String) -> void:
	if seat_id == driver:
		return
	if seat_id != "" and not auto.is_empty():
		push_warning("PlayerController.set_driver ignored: auto is set")
		return
	driver = seat_id
	free_cam = false
	_resync_t = 0.0
	_motion.clear()
	_mouse = Vector2.ZERO
	free_look = Vector2.ZERO
	if seat_id != "":
		_takeover_latched = _hands_busy()   # keys already down do not count as touching
		return
	if ship != null and is_instance_valid(ship):
		aim = ship.get_global_transform_interpolated().basis.orthonormalized() if ship.is_inside_tree() \
				else ship.basis.orthonormalized()
		_resync_t = RESYNC_MAX_S
		ship.cmd_target = aim   # the ship stops chasing the autopilot's last target at once
		ship.cmd_thrust = Vector3.ZERO
		ship.cmd_boost = false
		ship.cmd_brake = false
		ship.cmd_fire = false
		ship.cmd_fire_secondary = false


func _ready() -> void:
	add_child(PhotoMode.new())   # watch and photo mode; does nothing outside Main


## Where the aim ray is looked from: the camera, unless it is away watching something else.
func _eye() -> Vector3:
	if cam != null and is_instance_valid(cam) and cam.is_inside_tree() and cam.orbit_target == null:
		return cam.global_position
	return ship.global_position


## Records captured mouse motion (pixels) for the takeover check.
func _note_mouse(px: float) -> void:
	_motion.append(Vector2(Time.get_ticks_msec() / 1000.0, px))


func _motion_px() -> float:
	var now := Time.get_ticks_msec() / 1000.0
	while not _motion.is_empty() and now - _motion[0].x > TAKEOVER_WINDOW_S:
		_motion.pop_front()
	var sum := 0.0
	for e in _motion:
		sum += e.y
	return sum


func _hands_busy() -> bool:
	for a in TAKEOVER_ACTIONS:
		if Input.is_action_pressed(a):
			return true
	for a in TAKEOVER_FIRE:   # plan 3.8: a press counts whatever the mouse mode (headless tests have none)
		if Input.is_action_pressed(a):
			return true
	return _motion_px() > TAKEOVER_PX


## Driven: no cmd_*, no aim point, no keys; only watches the owner's hands. A modal screen swallows takeover.
func _driven_step() -> void:
	if locked:
		_takeover_latched = true
		return
	var busy := _hands_busy()
	if busy and not _takeover_latched:
		_takeover_latched = true
		takeover_requested.emit()
	elif not busy:
		_takeover_latched = false
# --- end mp driver ---


## Disables or restores flight input; locking zeroes the ship commands at once.
func set_locked(value: bool) -> void:
	locked = value
	_mouse = Vector2.ZERO
	if value and ship != null and is_instance_valid(ship):
		ship.cmd_thrust = Vector3.ZERO
		ship.cmd_boost = false
		ship.cmd_brake = false
		ship.cmd_fire = false
		ship.cmd_fire_secondary = false


func _input(event: InputEvent) -> void:
	if locked:
		return
	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		if driver != "" and not free_cam:
			_note_mouse((event as InputEventMouseMotion).relative.length())   # mp driver
			return
		_mouse += (event as InputEventMouseMotion).relative


func _unhandled_input(event: InputEvent) -> void:
	if not auto.is_empty() or locked:
		return
	if event.is_action_pressed("turret_mode"):
		if driver == "":   # mp driver: the autopilot owns the turrets
			cycle_turret_mode()
	elif event.is_action_pressed("hangar_mode"):
		if driver == "":
			cycle_hangar_mode()
	elif event.is_action_pressed("zoom_in"):
		if cam != null:
			cam.zoom(1)
	elif event.is_action_pressed("zoom_out"):
		if cam != null:
			cam.zoom(-1)
	elif event.is_action_pressed("target_subsystem"):
		if driver == "":   # mp driver: an agent sends the command itself
			cycle_target_subsystem()


## Z / D-pad down: the ship's own auto weapons AUTO -> DEFEND -> HOLD -> AUTO.
func cycle_turret_mode() -> void:
	if ship != null and is_instance_valid(ship):
		var next := (ship.turret_mode + 1) % 3
		var r := _submit_local("set_turret_mode", {"mode": UiCommands.turret_mode_name(next)})
		if r == null:
			ship.turret_mode = next


## G: the hangar drones AUTO -> DEFEND -> DOCK -> AUTO (docs/plan-hangar.md, D2), through the `hangar_mode` command. A ship without a
## hangar does nothing (the key stays silent).
func cycle_hangar_mode() -> void:
	if ship == null or not is_instance_valid(ship) or Modules.anchors(ship.grid, Blocks.HANGAR_S).is_empty():
		return
	var hs := HangarSystem.attach(ship)
	var next := (hs.mode + 1) % UiCommands.HANGAR_MODES.size()
	var r := _submit_local("hangar_mode", {"mode": UiCommands.hangar_mode_name(next)})
	if r == null:
		hs.set_mode(next)


## The next subsystem of the target (`Subsystems.focus`): the ship in the reticle or a picked nest (thrusters, shields, weapons, hangars, jump drive, then none), through the
## `target_subsystem` command (stage 2(a), docs/plan-hangar.md track D).
func cycle_target_subsystem() -> void:
	if Subsystems.focus(ship) == null:
		return
	if _submit_local("target_subsystem", {"idx": "next"}) == null:
		var why: Array[String] = []
		Subsystems.choose(ship, "next", why)


## The toggle_mode key: asks for the other mode through the `set_mode` command (a switch under way is left alone).
func request_other_mode() -> void:
	var want := "combat" if ship.mode == Ship.Mode.MINING else "mining"
	if _submit_local("set_mode", {"mode": want}) == null and ship.mode_timer <= 0.0:
		ship.toggle_mode()


## Submits `cmd` for the local seat (origin "ui") when this controller drives the local player's ship under a Main with
## Commands; null when there is no such path (a bare controller in a test scene), the caller then acts directly.
func _submit_local(cmd: String, args: Dictionary) -> CmdResult:
	var n: Node = self
	while n != null and not n is Main:
		n = n.get_parent()
	var m := n as Main
	var cmds := Commands.of(m) if m != null else null
	if cmds == null or m.seats == null or ship != m.player:
		return null
	return cmds.submit("local", cmd, args, "ui")


func _process(delta: float) -> void:
	if ship == null or not is_instance_valid(ship):
		return
	var t := Tuning.g()
	var sb := ship.get_global_transform_interpolated().basis.orthonormalized()
	if not _aim_inited:
		_aim_inited = true
		if aim.is_equal_approx(Basis.IDENTITY):
			aim = sb
	if driver != "":
		# mp driver: the camera looks where the autopilot looks; hands and mouse are drained.
		if free_cam:
			_look_around(t, delta, sb)
			return
		_mouse = Vector2.ZERO
		free_look = Vector2.ZERO
		aim = ship.cmd_target.orthonormalized() if ship.cmd_has_target else sb
		return
	if _resync_t > 0.0:
		_resync_t -= delta
		if _mouse.length_squared() > 0.0 or ship.angular_velocity.length() < RESYNC_DONE_RAD_S:
			_resync_t = 0.0
		else:
			aim = sb
			return
	var yaw := 0.0
	var pitch := 0.0
	var roll := 0.0
	var looking := false
	if locked:
		_mouse = Vector2.ZERO
	elif auto.is_empty():
		var m := _mouse * t.mouse_sens * Settings.mouse_scale
		if Settings.invert_y:
			m.y = -m.y
		_mouse = Vector2.ZERO
		var stick := Vector2(
			Input.get_axis("aim_left", "aim_right"),
			Input.get_axis("aim_up", "aim_down"))
		var sr := deg_to_rad(t.stick_rate_deg) * delta
		looking = Input.is_action_pressed("free_look")
		if looking:
			free_look.x += m.x + stick.x * sr
			free_look.y -= m.y + stick.y * sr
		else:
			yaw = m.x + stick.x * sr
			pitch = m.y + stick.y * sr
		roll = Input.get_axis("roll_left", "roll_right") * deg_to_rad(t.max_roll_rate_deg) * delta
	else:
		_mouse = Vector2.ZERO
		var turn: Vector2 = auto.get("turn", Vector2.ZERO)
		yaw = turn.x * delta
		pitch = -turn.y * delta
		roll = (auto.get("roll", 0.0) as float) * delta
		if auto.has("aim_at"):
			# The reticle sits on the camera ray, so aim from the camera, not from the ship origin.
			var from := _eye()
			var d: Vector3 = (auto["aim_at"] as Vector3) - from
			if d.length_squared() > 1e-6:
				aim = _turn_towards(aim, d.normalized(), deg_to_rad(t.stick_rate_deg) * delta)
	if not looking:
		free_look = free_look.lerp(Vector2.ZERO, 1.0 - exp(-8.0 * delta))
	free_look = free_look.clamp(-FREE_LOOK_MAX, FREE_LOOK_MAX)
	# yaw: pitch input is "mouse down = nose down", so the angle is negated against the screen y.
	aim = aim * Basis(Vector3.UP, -yaw) * Basis(Vector3.RIGHT, -pitch)
	if roll != 0.0:
		aim = aim * Basis(Vector3(0, 0, -1), roll)
	aim = aim.orthonormalized()
	_clamp_lead(sb, deg_to_rad(t.max_lead_deg))


## Camera under "Fly there": behind the ship, turned by mouse or stick, and it stays where he put it.
func _look_around(t: Tuning, delta: float, sb: Basis) -> void:
	var m := _mouse * t.mouse_sens * Settings.mouse_scale
	if Settings.invert_y:
		m.y = -m.y
	_mouse = Vector2.ZERO
	if not locked:
		var stick := Vector2(Input.get_axis("aim_left", "aim_right"), Input.get_axis("aim_up", "aim_down"))
		var sr := deg_to_rad(t.stick_rate_deg) * delta
		free_look.x += m.x + stick.x * sr
		free_look.y -= m.y + stick.y * sr
		free_look = free_look.clamp(-FREE_LOOK_MAX, FREE_LOOK_MAX)
		if Input.is_action_just_pressed("toggle_view") and cam != null:
			cam.toggle()
	aim = sb


## Rotates `from` so that its forward axis moves towards `dir` by at most `step` radians.
func _turn_towards(from: Basis, dir: Vector3, step: float) -> Basis:
	var fwd := -from.z
	var ang := fwd.angle_to(dir)
	if ang < 1e-5:
		return from
	var axis := fwd.cross(dir)
	if axis.length_squared() < 1e-10:
		axis = from.y
	axis = axis.normalized()
	return (Basis(axis, minf(step, ang)) * from).orthonormalized()


func _clamp_lead(sb: Basis, max_lead: float) -> void:
	var qs := sb.get_rotation_quaternion()
	var qa := aim.get_rotation_quaternion()
	var rel := qs.inverse() * qa
	if rel.w < 0.0:
		rel = Quaternion(-rel.x, -rel.y, -rel.z, -rel.w)
	var w := clampf(rel.w, -1.0, 1.0)
	var ang := 2.0 * acos(w)
	if ang > max_lead and ang > 1e-5:
		var s := sqrt(maxf(1.0 - w * w, 0.0))
		if s < 1e-6:
			return
		var axis := Vector3(rel.x, rel.y, rel.z) / s
		var limited := Quaternion(axis, max_lead)
		aim = Basis(qs * limited).orthonormalized()


func _physics_process(delta: float) -> void:
	var pt := PerfProbe.begin()
	_physics_step(delta)
	PerfProbe.add(PerfProbe.Slot.CTRL, pt)


func _physics_step(_delta: float) -> void:
	if ship == null or not is_instance_valid(ship):
		return
	if driver != "":
		_driven_step()   # mp driver
		return
	var thrust := Vector3.ZERO
	var boost := false
	var brake := false
	var fire := false
	var fire2 := false
	if locked or UiModal.typing(self):
		pass
	elif auto.is_empty():
		thrust = Vector3(
			Input.get_axis("strafe_left", "strafe_right"),
			Input.get_axis("thrust_down", "thrust_up"),
			Input.get_axis("thrust_back", "thrust_forward"))
		boost = Input.is_action_pressed("boost")
		brake = Input.is_action_pressed("brake")
		fire = Input.is_action_pressed("fire") and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED
		fire2 = Input.is_action_pressed("fire_secondary") and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED
		if Input.is_action_just_pressed("toggle_mode"):
			request_other_mode()
		if Input.is_action_just_pressed("toggle_view") and cam != null:
			cam.toggle()
	else:
		thrust = auto.get("thrust", Vector3.ZERO)
		boost = auto.get("boost", false) as bool
		brake = auto.get("brake", false) as bool
		fire = auto.get("fire", false) as bool
		fire2 = auto.get("fire_secondary", false) as bool
	ship.cmd_thrust = thrust
	ship.cmd_boost = boost
	ship.cmd_brake = brake
	ship.cmd_fire = fire
	ship.cmd_fire_secondary = fire2
	if ship.weapons != null and not ship.weapons.manual_launchers:
		ship.weapons.set_manual_launchers(true)   # RMB fires the M/L launchers too
	ship.cmd_target = aim
	ship.cmd_has_target = true
	ship.aim_point = _aim_point()
	_update_soft_target(_delta)


## Hostile nearest the reticle within `soft_target_deg` and `soft_target_range`, searched every `SOFT_TICK`.
## The current one stays against a rival unless the rival is clearly nearer the reticle.
func _update_soft_target(delta: float) -> void:
	_soft_t -= delta
	if _soft_t > 0.0:
		return
	_soft_t = SOFT_TICK
	var t := Tuning.g()
	var root := ship.get_parent()
	var best: Ship = null
	if root != null and ship.alive and not locked:
		var origin := _eye()
		var dir := -aim.z
		var best_ang := deg_to_rad(t.soft_target_deg)
		var cone := best_ang
		var picked := nav.node() if nav != null else null
		for n in root.get_children():
			var s := n as Ship
			if s == null or s == ship or not s.alive or not Teams.hostile(s.team, ship.team) or s.grid == null or not Escape.targetable(s):
				continue
			var d := s.com_world() - origin
			var dist := d.length()
			if dist < 1.0 or dist > t.soft_target_range:
				continue
			var ang := dir.angle_to(d)
			if s == picked and ang <= cone:
				ang = 0.0   # what the player picked wins while it is in the cone
			elif s == ship.soft_target:
				ang *= 0.7
			if ang <= best_ang:
				best_ang = ang
				best = s
	var was := Subsystems.focus(ship)
	var had := ship.target_sub
	ship.soft_target = best
	ship.site_target = _picked_nest()
	_sub_wait_s = maxf(_sub_wait_s - SOFT_TICK, 0.0)
	var now := Subsystems.focus(ship)
	if now == was:
		return
	# The chosen subsystem belongs to the old target; it waits for a reticle that slipped off.
	ship.target_sub = -1
	if had >= 0 and was != null:
		_sub_body = weakref(was)
		_sub_waiting = had
		_sub_wait_s = SUB_WAIT_S
	if now != null and _sub_wait_s > 0.0 and _sub_body.get_ref() == now and Subsystems.is_choice(now, _sub_waiting):
		ship.target_sub = _sub_waiting


## The pirate nest the player picked, while it lives, is in range and the reticle is within `soft_target_deg` of its hull.
func _picked_nest() -> VoxelBody:
	var ns := nav.node() as NpcStation if nav != null else null
	if ns == null or ns.kind != NpcStation.Kind.NEST or ns.anchor < 0 or locked or not ship.alive or not Teams.hostile(ns.team, ship.team):
		return null
	var t := Tuning.g()
	var d := ns.com_world() - _eye()
	var dist := d.length()
	if dist < 1.0 or dist > t.soft_target_range:
		return null
	var edge := asin(minf(TargetPick.size_of(ns) / dist, 1.0))
	return ns if (-aim.z).angle_to(d) - edge <= deg_to_rad(t.soft_target_deg) else null


## Ray along the aim direction, starting at its point closest to the ship, own ship excluded.
func _aim_point() -> Vector3:
	var dir := -aim.z
	var origin := _eye()
	var com := ship.com_world()
	var s := maxf((com - origin).dot(dir), 0.0)
	var start := origin + dir * s
	var end := start + dir * AIM_RAY_LENGTH
	if not ship.is_inside_tree():
		return end
	var t := Tuning.g()
	var world := ship.get_world_3d()
	var excl: Array[RID] = [ship.get_rid()]
	var k := tan(deg_to_rad(t.aim_assist_deg))
	# Aim assist: sweep in three stretches with a sphere that grows with the distance, so the point
	# stays on a target the reticle is roughly over instead of jumping through a bored channel.
	var seg := [0.0, 80.0, 300.0, AIM_RAY_LENGTH]
	for i in 3:
		var a: float = seg[i]
		var b: float = seg[i + 1]
		var r := clampf((a + b) * 0.5 * k, 0.05, t.aim_assist_max)
		var hit := BeamCast.sweep(world, start + dir * a, start + dir * b, r, excl)
		if not hit.is_empty():
			return hit["position"]
	return end
