class_name ShipWeapons
extends Node
## Manual weapon groups of a ship (docs/plan-combat-2.md, decision 6).
## G1 (`cmd_fire`): the S lasers stay in `Ship._fire_lasers`; the S cannons are fired here, with gimbal assist
## towards the soft target's lead point. G2 (`cmd_fire_secondary`): launchers of any size (MISSILE_S, and
## MISSILE_M / TORPEDO_L while `manual_launchers` is set), a salvo each, at the lock or straight.
## Mining mode (and a running mode switch) fires nothing from here.
## Lock builds on `ship.soft_target` while it stays inside `lock_cone_deg` of the aim for the launchers' `lock_s`.

## Reaching the lock cone again within this many seconds keeps the lock progress (mouse jitter).
const LOCK_GRACE_S := 0.3
## Never fire a shot with the barrel further than this off its aim.
const FIRE_ALIGN_MAX_DEG := 8.0

var ship: Ship
## True when a human or the AI fires the ship's M/L launchers by hand (G2); otherwise `TurretSystem` fires them
## automatically. PlayerController sets it; the NPC pilot sets it where it uses `cmd_fire_secondary`.
var manual_launchers := false

var _guns: Array[Slot] = []
var _launchers: Array[Slot] = []
var _dirty := false
var _hooked := false
var _g1_speed := 0.0
var _lock_s := 0.0
var _lock := 0.0
var _lock_target: VoxelBody = null
var _lock_out := 0.0


## One weapon anchor: its def and its timers.
class Slot:
	extends RefCounted
	var idx := 0
	var def: WeaponDef
	var cd := 0.0
	var salvo := 0
	var gap := 0.0
	var reload := 0.0


func _ready() -> void:
	if ship == null:
		ship = get_parent() as Ship


func _mark_dirty() -> void:
	_dirty = true


## Re-reads the cannon and launcher anchors (after edits and damage). Timers of anchors that survive carry over.
func rescan() -> void:
	_dirty = false
	if ship != null and not _hooked:
		_hooked = true
		ship.cells_edited.connect(_mark_dirty)
		ship.voxels_changed.connect(_mark_dirty)
	var old := {}
	for s in _guns:
		old[s.idx] = s
	for s in _launchers:
		old[s.idx] = s
	_guns.clear()
	_launchers.clear()
	_g1_speed = 0.0
	_lock_s = 0.0
	if ship == null or ship.grid == null:
		return
	var g := ship.grid
	for id: int in [Blocks.CANNON_S]:
		for i in Modules.anchors(g, id):
			_guns.append(_slot(old, i, id))
	for id: int in [Blocks.MISSILE_S, Blocks.MISSILE_M, Blocks.TORPEDO_L]:
		if id != Blocks.MISSILE_S and not manual_launchers:
			continue
		for i in Modules.anchors(g, id):
			_launchers.append(_slot(old, i, id))
	var best := 0.0
	for s in _guns:
		var w := Weapons.dps(s.def, ship.faction)
		if w > best:
			best = w
			_g1_speed = s.def.speed
	for s in _launchers:
		_lock_s = maxf(_lock_s, Weapons.stat(s.def, "lock_s", ship.faction))


func _slot(old: Dictionary, i: int, id: int) -> Slot:
	var s := old.get(i, null) as Slot
	var def := Weapons.for_anchor(ship.grid, i)
	if s == null or s.def.id != Weapons.for_block(id).id:
		s = Slot.new()
		s.idx = i
	s.def = def   # an item fitted or taken off keeps the timers
	return s


## Turns on manual M/L launchers (G2) and re-reads the anchors.
func set_manual_launchers(on: bool) -> void:
	if manual_launchers != on:
		manual_launchers = on
		rescan()


# --- queries --------------------------------------------------------------------------------

## [{"group", "name", "count", "ready", "reload_left", "parts"}] for the HUD; group 2 also has "missiles"
## (ready rounds) and "lock" (0..1).
func groups() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if ship == null or ship.grid == null:
		return out
	var parts := {}
	var count := 0
	var ready := 0
	var lasers := ship.lasers_local.size()
	if lasers > 0:
		parts["Laser"] = lasers
		count += lasers
		ready += lasers
	if not _guns.is_empty():
		parts["Cannon"] = _guns.size()
		count += _guns.size()
		for s in _guns:
			if s.cd <= 0.0:
				ready += 1
	if count > 0:
		out.append({"group": 1, "name": "Guns", "count": count, "ready": ready, "reload_left": 0.0, "parts": parts})
	if not _launchers.is_empty():
		var lp := {}
		var rdy := 0
		var rounds := 0
		var rl := 0.0
		for s in _launchers:
			var nm := "Torpedo" if s.def.id == "torpedo_l" else "Missile"
			lp[nm] = (lp.get(nm, 0) as int) + 1
			if s.salvo > 0:
				rounds += s.salvo
			elif s.reload <= 0.0:
				rdy += 1
				rounds += s.def.salvo
			else:
				rl = s.reload if rl <= 0.0 else minf(rl, s.reload)
		out.append({"group": 2, "name": "Missiles", "count": _launchers.size(), "ready": rdy, "reload_left": rl,
				"parts": lp, "missiles": rounds, "lock": _lock})
	return out


## A salvo under way stops with the rest of the guns.
func cease() -> void:
	for s in _launchers:
		s.salvo = 0


## Lead point of the dominant G1 projectile speed; beams: the target's centre of mass, or the subsystem the player chose on it
## (`Subsystems.aim_point`, stage 2(a) track D).
func lead_point(target: VoxelBody) -> Vector3:
	if target == null or not is_instance_valid(target):
		return Vector3.ZERO
	var at := Subsystems.aim_point(ship, target)
	if ship == null or _g1_speed <= 0.0:
		return at
	return CombatMath.intercept(ship.com_world(), ship.linear_velocity, at, target.linear_velocity, _g1_speed)


## Lock progress 0..1.
func lock_progress() -> float:
	return _lock


## The body a completed lock is on (null while none).
func locked_target() -> VoxelBody:
	return _lock_target if _lock >= 1.0 and _lock_target != null and is_instance_valid(_lock_target) else null


func lock_ready(target: VoxelBody) -> bool:
	var lt := locked_target()
	return lt != null and (target == null or target == lt)


## Longest reach of group 1 (beams and cannons) or 2 (launchers); 0 when the group is empty.
func max_range(group: int) -> float:
	if ship == null:
		return 0.0
	var best := 0.0
	if group == 1:
		if ship.lasers_local.size() > 0:
			for k in ship.lasers_local.size():
				best = maxf(best, Tuning.g().combat_range * ship.laser_mod(k, false).mult("range_m"))
		for s in _guns:
			best = maxf(best, Weapons.stat(s.def, "range_m", ship.faction))
	elif group == 2:
		for s in _launchers:
			best = maxf(best, Weapons.stat(s.def, "range_m", ship.faction))
	return best


# --- tick -----------------------------------------------------------------------------------

func tick(delta: float) -> void:
	if ship == null or not is_instance_valid(ship) or ship.grid == null:
		return
	if _dirty:
		rescan()
	for s in _guns:
		s.cd = maxf(s.cd - delta, -delta)
	for s in _launchers:
		s.gap -= delta
		s.reload = maxf(s.reload - delta, 0.0)
	_update_lock(delta)
	if not ship.is_inside_tree() or _guns.is_empty() and _launchers.is_empty():
		return
	var combat_mode := ship.alive and ship.mode == Ship.Mode.COMBAT and ship.mode_timer <= 0.0
	_tick_guns(combat_mode and ship.cmd_fire)
	_tick_launchers(combat_mode, combat_mode and ship.cmd_fire_secondary)


func _mounts() -> MountSystem:
	var ms := ship.mounts
	return ms if ms != null and is_instance_valid(ms) else null


func _muzzle(s: Slot) -> Vector3:
	var ms := _mounts()
	if ms != null:
		return ms.muzzle_world(s.idx)
	var g := ship.grid
	var c := g.coords(s.idx)
	var centre := ship.origin_offset + (Vector3(c) + Vector3(0.5, 0.5, 0.5)) * ship.voxel_size
	return ship.to_global(centre + Modules.muzzle(g.cells[s.idx], g.rot[s.idx]) * ship.voxel_size)


## Barrel direction error against the aim set on the mount (0 without a MountSystem).
func _align_error(s: Slot) -> float:
	var ms := _mounts()
	return ms.aim_error_deg(s.idx) if ms != null else 0.0


## The point the guns converge on: the reticle point, or the soft target's lead point while the reticle is
## within `gimbal_assist_deg` of the target or its lead pip. With a subsystem chosen the target is `Subsystems.focus` (a nest too)
## and the lead point is on that subsystem.
func _gun_aim_point() -> Vector3:
	var pt := ship.aim_point
	var t := ship.soft_target
	if ship.target_sub >= 0 and Subsystems.focus(ship) != null:
		t = Subsystems.focus(ship)
	if t == null or not is_instance_valid(t) or _g1_speed <= 0.0:
		return pt
	var o := ship.com_world()
	var lp := lead_point(t)
	var r := pt - o
	var assist := deg_to_rad(Tuning.g().gimbal_assist_deg)
	if r.length_squared() > 1e-6 and (r.angle_to(lp - o) <= assist or r.angle_to(t.com_world() - o) <= assist):
		return lp
	return pt


## The point the ship's lasers converge on in combat: the chosen subsystem while the reticle is within `gimbal_assist_deg` of it or of
## its body's hull, else the reticle point.
func beam_aim_point() -> Vector3:
	var pt := ship.aim_point
	var t := Subsystems.focus(ship) if ship.target_sub >= 0 else null
	if t == null or not Subsystems.is_choice(t, ship.target_sub):
		return pt
	var o := ship.com_world()
	var at := Subsystems.world_point(t, ship.target_sub)
	var r := pt - o
	var assist := deg_to_rad(Tuning.g().gimbal_assist_deg)
	return at if r.length_squared() > 1e-6 and (r.angle_to(at - o) <= assist or r.angle_to(t.com_world() - o) <= assist) else pt


## Direction from `from` towards `point`, limited to the S gimbal cone around the nose.
func _cone_dir(from: Vector3, point: Vector3) -> Vector3:
	var fwd := ship.forward()
	var dir := point - from
	dir = fwd if dir.length_squared() < 1e-6 else dir.normalized()
	var cone := deg_to_rad(Tuning.g().laser_cone_deg)
	var ang := fwd.angle_to(dir)
	if ang > cone:
		dir = fwd.slerp(dir, cone / ang).normalized()
	return dir


func _tick_guns(firing: bool) -> void:
	if _guns.is_empty():
		return
	var combat := Combat.current
	var ms := _mounts()
	var pt := _gun_aim_point()
	for s in _guns:
		var from := _muzzle(s)
		var dir := _cone_dir(from, pt)
		var rng := Weapons.stat(s.def, "range_m", ship.faction)
		if ms != null:
			ms.set_aim(s.idx, from + dir * (rng if firing else 100.0))
		if not firing or s.cd > 0.0 or combat == null or _align_error(s) > minf(s.def.align_deg, FIRE_ALIGN_MAX_DEG):
			continue
		var speed := Weapons.stat(s.def, "speed", ship.faction)
		combat.fire_projectile(s.def, from, dir * speed, ship.team, ship, ship.dmg_scale)
		s.cd = clampf(s.cd, -get_physics_process_delta_time(), 0.0) + 1.0 / maxf(Weapons.stat(s.def, "rate", ship.faction), 0.01)
		ship.weapon_fired.emit(s.def.id)


## S launchers keep to the gimbal cone like the guns; M and L turrets turn freely.
func _launch_dir(s: Slot, from: Vector3, want: Vector3) -> Vector3:
	if s.def.size == "S":
		return _cone_dir(from, want)
	var d := want - from
	return ship.forward() if d.length_squared() < 1e-6 else d.normalized()


func _tick_launchers(combat_mode: bool, firing: bool) -> void:
	if _launchers.is_empty():
		return
	var combat := Combat.current
	var ms := _mounts()
	var target := locked_target()
	var pt := ship.aim_point
	for s in _launchers:
		var from := _muzzle(s)
		var want := Subsystems.aim_point(ship, target) if target != null else pt
		var dir := _launch_dir(s, from, want)
		if ms != null and (s.salvo > 0 or firing or target != null or s.def.size == "S"):
			ms.set_aim(s.idx, from + dir * 100.0)
		if not combat_mode:
			continue
		if s.salvo <= 0:
			if not firing or s.reload > 0.0 or combat == null:
				continue
			s.salvo = s.def.salvo
			s.gap = 0.0
		if s.gap > 0.0 or combat == null or _align_error(s) > s.def.align_deg:
			continue
		var id := combat.launch_missile(s.def, from, dir, ship.linear_velocity, ship.team, ship, target, ship.dmg_scale)
		if id < 0:
			s.gap = 0.1   # caps full: the launcher waits
			continue
		s.salvo -= 1
		s.gap = s.def.salvo_gap_s
		if s.salvo <= 0:
			s.reload = Weapons.stat(s.def, "reload_s", ship.faction)
		ship.weapon_fired.emit(s.def.id)


func _update_lock(delta: float) -> void:
	if _launchers.is_empty() or ship == null:
		_lock = 0.0
		_lock_target = null
		return
	var t := ship.soft_target
	var valid := t != null and is_instance_valid(t) and (not (t is Ship) or ((t as Ship).alive and Teams.hostile((t as Ship).team, ship.team) and Escape.targetable(t)))
	var in_cone := false
	if valid:
		var o := ship.com_world()
		var d := t.com_world() - o
		var aim_dir := -ship.cmd_target.z if ship.cmd_has_target else ship.forward()
		var cone := deg_to_rad(Tuning.g().lock_cone_deg)
		if _lock >= 1.0 and t == _lock_target:
			cone *= 2.0   # a finished lock holds through small slips
		in_cone = d.length() <= max_range(2) and d.length_squared() > 1e-6 and aim_dir.angle_to(d) <= cone
	if in_cone:
		_lock_out = 0.0
		if t != _lock_target:
			_lock_target = t
			_lock = 0.0
		_lock = minf(_lock + delta / maxf(_lock_s, 0.001), 1.0)
	else:
		_lock_out += delta
		if _lock_out >= LOCK_GRACE_S or not valid:
			_lock = 0.0
			_lock_target = null
