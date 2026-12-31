class_name TurretSystem
extends Node
## Automatic turrets for a VoxelBody: every TURRET anchor cell is one turret (its filler cells are only
## socket, see Modules). Child of the body it guards. With a MountSystem on the body the turret aims its
## real barrel (`set_aim`), fires from `muzzle_world` and only once `aim_error_deg` is within
## `mount_fire_align_deg`; without one it fires from its socket top as before.
## Each turret fires at the nearest hostile Ship in range with a clear line, with the same beam
## and damage path as ship lasers (`BeamCast` + `damage_sphere`).
## `beams` uses the format of `Ship.beams` ("from" in owner-local space, "to" global, "hit",
## "target", "normal") so main draws them with the same code.
## Combat 2 (docs/plan-combat-2.md, decision 6): every weapon of the TURRET family (M and L weapons) and every
## PD_S anchor is one turret, dispatched by its `WeaponDef`: laser = the beam path above, kinetic = lead +
## `Combat.fire_projectile`, missile = salvo at the target, pd/flak = hostile missiles by time to impact first,
## then fighters. `mode` (AUTO, DEFEND, HOLD) limits what may be engaged; on a Ship it follows `Ship.turret_mode`.
## The turrets of the player's side also take a station (`_sites`): a faction station he raids and a pirate nest.

enum Mode { AUTO, DEFEND, HOLD }
## Weapon families as `candidates_gd` and `VoxelCore.turret_candidates` take them; `OTHER` scores by distance only.
enum Family { LASER, KINETIC, MISSILE, PD, OTHER }

signal turret_fired(turret_index: int)

## Never fire a projectile with the barrel further than this off its aim, whatever the def says.
const FIRE_ALIGN_MAX_DEG := 8.0
## Slack (m) on the near-ship cut: ship motion within a tick, barrel length, centre of mass shifts.
const NEAR_SLACK_M := 40.0
const RANGE_REFRESH_S := 2.0
## Sort key resolution of the PD candidates (times to impact closer than this are scanned together, the exact
## comparison decides).
const PD_TIME_Q := 1.0e-4
## A hostile missile closing on the body slower than this (m/s) is no PD candidate.
const PD_MIN_CLOSING := 0.5
## Point defence looks for missiles this often; between the looks a turret keeps aiming at the one it holds.
const PD_SCAN_HZ := 15.0
## Line sweeps at a station's guns per retarget before its middle is tried.
const SITE_TRIES := 3
const _FAMILY := {"laser": Family.LASER, "kinetic": Family.KINETIC, "missile": Family.MISSILE, "pd": Family.PD}

var owner_body: VoxelBody
var team := 0
var beams: Array[Dictionary] = []
## Turret reference positions in owner-local space: the centre of the socket's top face (anchor cell
## centre plus half a cell along the module's up axis). Beams start here without a MountSystem.
var turrets_local := PackedVector3Array()
## Where hostile ships are looked for (children of this node that are Ship). Default: the owner's parent.
var candidate_root: Node
## Damage multiplier (upgrades, tests).
var dmg_scale := 1.0
## Reach of every turret, times this (a warlord's own ship). The shots live as much longer as they fly further.
var range_scale := 1.0:
	set(value):
		if value != range_scale:
			range_scale = value
			rescan()
## What the turrets may engage (AUTO all, DEFEND only attackers of the last `attacker_memory_s` and missiles,
## HOLD only missiles, and only by PD). A Ship owner's `turret_mode` is copied in when it changes.
var mode: int = Mode.AUTO
## Weapon def id per turret ("laser_m", "cannon_m", "pd_s", ...), parallel to `turrets_local`.
var weapon_ids := PackedStringArray()

## Diagnostics: what blocked the line of the last failed search (null: nothing in range).
var last_block: Object

var _anchor_idx := PackedInt32Array()  # per turret: padded grid index of its anchor (MountSystem key)
var _defs: Array[WeaponDef] = []
var _targets: Array[VoxelBody] = []  # per turret: a Ship or an NpcStation, may hold null
var _spot := PackedVector3Array()  # per turret: the point of its station target, in the station's space
var _mtarget := PackedInt32Array()  # per turret: hostile missile id (PD), -1 none
var _cd := PackedFloat32Array()  # per turret: shot cooldown / reload left
var _salvo := PackedInt32Array()  # missiles still to launch in the running salvo
var _gap := PackedFloat32Array()  # time to the next missile of the salvo
var _scan_in := PackedFloat32Array()  # per turret: time to its next retarget (staggered)
var _last_count := -1
var _grid_ref: VoxelGrid
var _clock := 0.0
var _attackers: Dictionary = {}  # Ship -> _clock of its last hit on the owner
var _pruned_at := 0.0
var _combat_ref: Combat
var _guarded_id := 0   # instance id of the body this system is listed under in `_guards`, 0: not listed
static var _guards: Dictionary = {}   # body instance id -> Array of the TurretSystems that guard it
var _ship_mode_seen := 0
var _reach_m := 0.0   # farthest muzzle from the body origin (barrel included), set by rescan
var _max_range := 0.0   # longest weapon range of this system, refreshed once per RANGE_REFRESH_S
var _range_at := -1.0e9
var _m_frame := -1
var _m_ids := PackedInt32Array()
var _m_pos := PackedVector3Array()
var _m_vel := PackedVector3Array()
var _m_time := PackedFloat32Array()
var _m_order := PackedInt32Array()   # indices into the _m_* lists, ascending time to impact (to 1/PD_TIME_Q s)
var _claimed: Dictionary = {}  # missile id -> turrets aiming at it this tick
var _has_pd := false
var _pd_in := 0   # ticks until point defence looks at the hostile missiles again
var _pd_scan := false   # this tick is such a look
var _pd_scanned := false
## Profiling switch for tools (`tools/measure_combat.gd`): when on, the time of target selection (candidate lists, scores,
## sort, PD pick) and of the line sweeps a retarget does is added to these counters (microseconds, main thread).
static var prof_on := false
static var prof_sel_us := 0
static var prof_sweep_us := 0
## `_stretched` defs: "instance id of the def:scale" -> the copy, one for all systems.
static var _stretches: Dictionary = {}
var _sweep_acc := 0
var _exclude_self: Array[RID] = []
var _pd_range := 0.0


func _ready() -> void:
	if owner_body == null:
		owner_body = get_parent() as VoxelBody
	if owner_body != null and owner_body.has_signal("cells_edited"):
		owner_body.connect("cells_edited", rescan)
		owner_body.voxels_changed.connect(_on_damage)
	rescan()


## A damage tick changes the cell count every time: only a lost gun is a reason to read the guns again.
func _on_damage() -> void:
	var ids := Modules.family_ids(Blocks.TURRET)
	ids.append(Blocks.PD_S)
	if owner_body.lost_any(ids):
		rescan()
	else:
		_last_count = owner_body.grid.count


func turret_count() -> int:
	return turrets_local.size()


## Ship target of turret `k` (null: none).
func target_of(k: int) -> Ship:
	return _targets[k] as Ship if k >= 0 and k < _targets.size() and is_instance_valid(_targets[k]) else null


## Station target of turret `k` (null: none).
func site_of(k: int) -> NpcStation:
	return _targets[k] as NpcStation if k >= 0 and k < _targets.size() and is_instance_valid(_targets[k]) else null


## Where turret `k` points at on its target, in world space (zero: no target).
func aim_of(k: int) -> Vector3:
	var t := _targets[k] if k >= 0 and k < _targets.size() else null
	return _aim_on(k, t) if is_instance_valid(t) else Vector3.ZERO


## Padded grid index of the anchor of turret `k` (-1: no such turret). Stable across rescans while the anchor stands, so
## a report can name "the turret at this cell" (docs/plan-builder-1.md P6).
func anchor_index_of(k: int) -> int:
	return _anchor_idx[k] if k >= 0 and k < _anchor_idx.size() else -1


## Hostile missile id turret `k` is shooting at (PD only), -1 none.
func missile_target_of(k: int) -> int:
	return _mtarget[k] if k >= 0 and k < _mtarget.size() else -1


## The def of turret `k`.
func def_of(k: int) -> WeaponDef:
	return _defs[k] if k >= 0 and k < _defs.size() else null


## Re-reads the TURRET family anchors and PD_S of the body (after edits and destruction). Cooldowns, salvos and
## targets of turrets that survive (same anchor cell) carry over.
func rescan() -> void:
	var old := {}
	for k in _anchor_idx.size():
		old[_anchor_idx[k]] = [_targets[k], _mtarget[k], _cd[k], _salvo[k], _gap[k], _scan_in[k], _spot[k]]
	var lp := PackedVector3Array()
	var idx := PackedInt32Array()
	var ids := PackedStringArray()
	var defs: Array[WeaponDef] = []
	if owner_body != null and owner_body.grid != null:
		var g := owner_body.grid
		var vs := owner_body.voxel_size
		var all := Modules.anchors(g, Blocks.TURRET)
		all.append_array(Modules.anchors(g, Blocks.PD_S))
		all.sort()
		for i in all:
			var d := Weapons.for_anchor(g, i)
			if d == null:
				continue
			if range_scale != 1.0 and d.family != "pd":
				d = _stretched(d, range_scale)
			var c := g.coords(i)
			# Reference point on the socket's top face, so the beam leaves the hull instead of its middle.
			var up := Vector3(Modules.rotate(g.rot[i], Vector3i.UP))
			lp.append(owner_body.origin_offset + (Vector3(c) + Vector3(0.5, 0.5, 0.5) + up * 0.5) * vs)
			idx.append(i)
			ids.append(d.id)
			defs.append(d)
		_last_count = g.count
		_grid_ref = g
	turrets_local = lp
	_anchor_idx = idx
	weapon_ids = ids
	_defs = defs
	var n := lp.size()
	_targets.clear()
	_targets.resize(n)
	_spot = PackedVector3Array()
	_spot.resize(n)
	_mtarget = PackedInt32Array()
	_mtarget.resize(n)
	_mtarget.fill(-1)
	_cd = PackedFloat32Array()
	_cd.resize(n)
	_salvo = PackedInt32Array()
	_salvo.resize(n)
	_gap = PackedFloat32Array()
	_gap.resize(n)
	_scan_in = PackedFloat32Array()
	_scan_in.resize(n)
	var interval := Tuning.g().turret_scan_interval
	_reach_m = 0.0
	for lp_i in lp:
		_reach_m = maxf(_reach_m, lp_i.length() + 12.0)
	_range_at = -1.0e9
	_has_pd = false
	_pd_range = 0.0
	for k in n:
		var st: Variant = old.get(idx[k], null)
		if st != null:
			var a := st as Array
			var tv: Variant = a[0]   # may be a freed body: never cast before the validity check
			_targets[k] = (tv as VoxelBody) if is_instance_valid(tv) else null
			_spot[k] = a[6] as Vector3
			_mtarget[k] = a[1] as int
			_cd[k] = a[2] as float
			_salvo[k] = a[3] as int
			_gap[k] = a[4] as float
			_scan_in[k] = a[5] as float
		else:
			_scan_in[k] = interval * float(k) / float(maxi(n, 1))   # stagger the first scans
		if _defs[k].family == "pd":
			_has_pd = true
			_pd_range = maxf(_pd_range, _defs[k].range_m)


## `d` with `factor` times its reach.
static func _stretched(d: WeaponDef, factor: float) -> WeaponDef:
	var key := "%d:%f" % [d.get_instance_id(), factor]
	var hit := _stretches.get(key) as WeaponDef
	if hit == null:
		hit = d.duplicate() as WeaponDef
		# `duplicate` copies the exported fields only.
		hit.amount_mult = d.amount_mult
		hit.range_mult = d.range_mult * factor
		hit.range_m *= factor
		hit.lifetime_s *= factor
		_stretches[key] = hit
	return hit


## Where turret `k` shoots from, in world space: the barrel tip of its mount, else the socket top.
func muzzle_world(k: int) -> Vector3:
	var ms := owner_body.mounts
	if ms != null and is_instance_valid(ms):
		return ms.muzzle_world(_anchor_idx[k])
	return owner_body.to_global(turrets_local[k])


## False when the mount of turret `k` cannot tip or turn far enough to point at `at` (MountSystem.LIMITS).
func _in_arc(at: Vector3, k: int) -> bool:
	var ms := owner_body.mounts
	return ms == null or not is_instance_valid(ms) or ms.in_arc(_anchor_idx[k], at)


## Gives up the target of turret `k` and lets its barrel return to idle.
func _drop(k: int) -> void:
	_targets[k] = null
	_mtarget[k] = -1
	var ms := owner_body.mounts
	if ms != null and is_instance_valid(ms):
		ms.clear_aim(_anchor_idx[k])


func _physics_process(delta: float) -> void:
	var pt := PerfProbe.begin()
	_scan_tick(delta)
	PerfProbe.add(PerfProbe.Slot.TURRET, pt)


func _scan_tick(delta: float) -> void:
	beams.clear()
	if owner_body == null or not is_instance_valid(owner_body) or owner_body.grid == null:
		return
	if not owner_body.is_inside_tree():
		return
	if owner_body.grid != _grid_ref or owner_body.grid.count != _last_count:
		rescan()
	_sync_mode()
	if turrets_local.is_empty():
		return
	_clock += delta
	_watch_hits()
	_prune_attackers()
	_claimed.clear()
	if _has_pd:
		_pd_tick()
	for k in turrets_local.size():
		_step(k, delta)


## Sets `_pd_scan` for this tick. The first look is immediate, the second after a share of the period that differs
## from body to body, so the systems of a battle do not all look in the same tick. Between two looks the missiles
## the turrets hold stay claimed, so that one that has to look early takes another.
func _pd_tick() -> void:
	_pd_in -= 1
	_pd_scan = _pd_in <= 0
	if _pd_scan:
		var every := maxi(1, roundi(float(Engine.physics_ticks_per_second) / PD_SCAN_HZ))
		_pd_in = every if _pd_scanned else 1 + owner_body.get_index() % every
		_pd_scanned = true
		return
	for id in _mtarget:
		if id >= 0:
			_claimed[id] = (_claimed.get(id, 0) as int) + 1


## True when `g` carries anything the TurretSystem fires: TURRET family weapons and PD_S (which is no family member).
static func has_auto_weapons(g: VoxelGrid) -> bool:
	return g != null and (Modules.units(g, Blocks.TURRET) > 0 or Modules.units(g, Blocks.PD_S) > 0)


## One turret for one tick: its family decides what it shoots at and how.
func _step(k: int, delta: float) -> void:
	var def := _defs[k]
	_cd[k] = maxf(_cd[k] - delta, -delta)
	_scan_in[k] -= delta
	if def.family == "missile" and _launchers_are_manual():
		if _targets[k] != null:
			_drop(k)
		return
	if def.family == "pd" and _step_missile(k, def, delta):
		return
	if _scan_in[k] <= 0.0:
		_scan_in[k] = Tuning.g().turret_scan_interval
		if prof_on:
			var t0 := Time.get_ticks_usec()
			_sweep_acc = 0
			_retarget(k, def)
			prof_sel_us += Time.get_ticks_usec() - t0 - _sweep_acc
			prof_sweep_us += _sweep_acc
		else:
			_retarget(k, def)
	var s := _targets[k]
	if s == null or not is_instance_valid(s) or not _holds(k, def, s):
		_drop(k)
		if def.family == "missile" and _salvo[k] > 0:
			_fire_missile(k, def, null, delta)   # a started salvo is finished
		return
	match def.family:
		"laser":
			_fire_laser(k, def, s, delta)
		"missile":
			_fire_missile(k, def, s, delta)
		_:
			_fire_kinetic(k, def, s)


## May turret `k` keep on at `t` this tick?
func _holds(k: int, def: WeaponDef, t: VoxelBody) -> bool:
	var s := t as Ship
	if s != null:
		return s.alive and s.is_inside_tree() and _ship_ok(def, s) and _in_arc(s.com_world(), k)
	var st := t as NpcStation
	var m := _main()
	return st != null and m != null and _site_ok(m, st) and _in_arc(_aim_on(k, st), k)


func _aim_on(k: int, t: VoxelBody) -> Vector3:
	var o := owner_body as Ship
	if t is Ship or (o != null and o.target_sub >= 0 and Subsystems.focus(o) == t and Subsystems.is_choice(t, o.target_sub)):
		return Subsystems.aim_point(owner_body, t)
	return t.to_global(_spot[k])


# --- stations -----------------------------------------------------------------------------

## The world this system stands in, when its turrets are the player's side's (only they take stations); else null.
func _main() -> Main:
	if team != Teams.PLAYER or not owner_body is Ship:
		return null
	var space := (candidate_root if candidate_root != null else owner_body.get_parent()) as SystemSpace
	return space.main if space != null and is_instance_valid(space.main) else null


## A faction station only while he raids it, a pirate nest any time (`_retarget` says when). DEFEND: once it has hit.
func _site_ok(m: Main, st: NpcStation) -> bool:
	if not st.is_inside_tree() or not Teams.hostile(team, st.team) or (mode == Mode.DEFEND and not attacked_recently(st)):
		return false
	if st.kind == NpcStation.Kind.NEST:
		return st.anchor >= 0
	return m.station_raid != null and m.station_raid.raiding(st)


## The stations turret of `def` may engage now, mostly none.
func _sites(m: Main, def: WeaponDef) -> Array[NpcStation]:
	var out: Array[NpcStation] = []
	if m == null or mode == Mode.HOLD or def.family == "pd" or "ships" not in def.targets:
		return out
	for st in ((candidate_root if candidate_root != null else owner_body.get_parent()) as SystemSpace).npc_stations():
		if is_instance_valid(st) and _site_ok(m, st):
			out.append(st)
	return out


## Turret `k` takes `st` if it can: the nearest of the guns the station still has, else its middle.
func _take_site(k: int, def: WeaponDef, st: NpcStation, from: Vector3, rng: float) -> bool:
	var points: Array[Vector3] = []
	var guns := st.turrets as TurretSystem
	if guns != null:
		for j in mini(st.turrets_online(), guns.turrets_local.size()):
			points.append(st.to_global(guns.turrets_local[j]))
	points.sort_custom(func(a: Vector3, b: Vector3) -> bool: return from.distance_squared_to(a) < from.distance_squared_to(b))
	points.resize(mini(points.size(), SITE_TRIES))
	points.append(st.to_global(st.origin_offset + Vector3(st.grid.sx, st.grid.sy, st.grid.sz) * st.voxel_size * 0.5))
	for point in points:
		if from.distance_to(point) > rng or not _in_arc(point, k):
			continue
		if def.family != "missile":
			var hit := _sweep(owner_body.get_world_3d(), from, from + (point - from).normalized() * rng, _line_radius(def), _self_exclude())
			if hit.is_empty() or not _is_part_of(hit["collider"] as Object, st):
				continue
		_targets[k] = st
		_spot[k] = st.to_local(point)
		return true
	return false


# --- modes, attackers ---------------------------------------------------------------------

## A Ship owner's `turret_mode` (the Z key) is copied in when it changes, so tests can still set `mode` directly.
func _sync_mode() -> void:
	var sh := owner_body as Ship
	if sh != null and sh.turret_mode != _ship_mode_seen:
		_ship_mode_seen = sh.turret_mode
		mode = clampi(sh.turret_mode, Mode.AUTO, Mode.HOLD)


## True when the owner's launchers are fired by hand (RMB) through `ShipWeapons` instead of automatically.
func _launchers_are_manual() -> bool:
	var sh := owner_body as Ship
	return sh != null and sh.weapons != null and sh.weapons.manual_launchers


func _watch_hits() -> void:
	var c := Combat.current
	if c != _combat_ref:
		_combat_ref = c
		if c != null and not c.hit_landed.is_connected(TurretSystem._route_hit):
			c.hit_landed.connect(TurretSystem._route_hit)
	if _guarded_id == 0:
		_guarded_id = owner_body.get_instance_id()
		var list: Array = _guards.get(_guarded_id, [])
		list.append(self)
		_guards[_guarded_id] = list
	# Without Combat events a Ship still remembers who hurt it last.
	var sh := owner_body as Ship
	if sh != null and sh.hit_flash > 0.99 and is_instance_valid(sh.last_hit_by):
		var a := _ship_of(sh.last_hit_by)
		if a != null:
			_attackers[a] = _clock


## `Combat.hit_landed`, connected once for all systems: only those guarding the body that was hit (or the body the
## hit chunk came from) hear of it.
static func _route_hit(source: Node, target: VoxelBody, _layer: int, _amount: float, _pos: Vector3) -> void:
	if target == null or not is_instance_valid(target):
		return
	_tell_guards(target.get_instance_id(), source)
	var whole: Variant = target.source_body   # may be freed: no typed variable before the check
	if is_instance_valid(whole):
		_tell_guards((whole as Object).get_instance_id(), source)


static func _tell_guards(body_id: int, source: Node) -> void:
	var list: Variant = _guards.get(body_id)
	if list == null:
		return
	for ts: TurretSystem in list as Array:
		ts._note_attacker(source)


func _exit_tree() -> void:
	if _guarded_id == 0:
		return
	var list: Array = _guards.get(_guarded_id, [])
	list.erase(self)
	if list.is_empty():
		_guards.erase(_guarded_id)
	_guarded_id = 0
	_combat_ref = null


func _note_attacker(source: Node) -> void:
	var st := source as NpcStation
	if st != null:
		if Teams.hostile(st.team, team):
			_attackers[st] = _clock
		return
	var a := _ship_of(source)
	if a != null and Teams.hostile(a.team, team) and Escape.targetable(a):
		_attackers[a] = _clock


## Forgets attackers that are freed or older than the memory window (the dictionary would grow for ever).
func _prune_attackers() -> void:
	if _attackers.size() <= 8 and _clock - _pruned_at < 5.0:
		return
	_pruned_at = _clock
	var mem := Tuning.g().attacker_memory_s
	for a: Variant in _attackers.keys():
		if not is_instance_valid(a) or _clock - (_attackers[a] as float) > mem:
			_attackers.erase(a)


func _ship_of(o: Object) -> Ship:
	var vb := o as VoxelBody
	var hops := 0
	while vb != null and is_instance_valid(vb) and hops < 8:
		if vb is Ship:
			return vb as Ship
		vb = vb.source_body
		hops += 1
	return null


func attacked_recently(s: VoxelBody) -> bool:
	return _clock - (_attackers.get(s, -1.0e9) as float) <= Tuning.g().attacker_memory_s


## Mode and family filter: may turret of `def` engage ship `s` now?
func _ship_ok(def: WeaponDef, s: Ship) -> bool:
	if def.family == "pd":
		if not (s.class_id == "fighter" or s.length_m() < Tuning.g().pd_fighter_len_m):
			return false
		if "fighters" not in def.targets:
			return false
	elif "ships" not in def.targets:
		return false
	match mode:
		Mode.AUTO:
			return true
		Mode.DEFEND:
			return attacked_recently(s)
	return false


func _range_of(k: int, def: WeaponDef) -> float:
	if def.tuning_key == "turret_dps":
		return Tuning.g().turret_range * def.range_mult
	return Weapons.stat(def, "range_m", owner_body.faction)


# --- targeting -----------------------------------------------------------------------------

## The hostile ships a turret with `def` at `from` may engage within `rng`, best first: distance over range, an attacker
## -0.5, lasers like shields up (-0.3), cannons like them down (-0.3), missiles the largest ship (up to -0.4); equal
## scores in the order of the root's children. They come from the shared `TargetIndex` of the root: of its hostile ones
## only those within the farthest muzzle plus the longest range (plus slack) of the body count.
func _candidates(def: WeaponDef, from: Vector3, rng: float) -> Array[Ship]:
	var out: Array[Ship] = []
	var root := candidate_root if candidate_root != null else owner_body.get_parent()
	if root == null or mode == Mode.HOLD or ("fighters" if def.family == "pd" else "ships") not in def.targets:
		return out
	if _clock - _range_at > RANGE_REFRESH_S:
		_range_at = _clock
		_max_range = 0.0
		for k in _defs.size():
			_max_range = maxf(_max_range, _range_of(k, _defs[k]))
	var ti := TargetIndex.of(root)
	ti.read_traits()
	var attacked := PackedInt32Array()
	for a: Variant in _attackers:
		if is_instance_valid(a) and attacked_recently(a as Ship):
			var at := ti.ships.find(a as Ship)
			if at >= 0:
				attacked.append(at)
	var centre := owner_body.global_position
	var reach := _reach_m + _max_range + NEAR_SLACK_M
	var hostile := ti.hostile_to(team)
	var family: int = _FAMILY.get(def.family, Family.OTHER)
	var defend := mode == Mode.DEFEND
	var order: Variant = null
	if NativeCore.enabled():
		order = NativeCore.turret_candidates(ti.pos, ti.flags, ti.length, hostile, attacked, centre, reach, from, rng, family, defend)
	if order == null:
		order = candidates_gd(ti.pos, ti.flags, ti.length, hostile, attacked, centre, reach, from, rng, family, defend)
	for i: int in order as PackedInt32Array:
		# The list is of the start of the frame: a ship may have died or been freed since.
		var v: Variant = ti.ships[i]
		if is_instance_valid(v):
			var s := v as Ship
			if s.alive and s.is_inside_tree():
				out.append(s)
	return out


## GDScript twin of `VoxelCore.turret_candidates` (reference and fallback): the indices of `hostile` that are usable
## (`flags`), within `reach` of `centre` and `rng` of `from`, small for point defence, attackers when `defend`, ordered
## by score (see `_candidates`), equal scores as listed.
static func candidates_gd(pos: PackedVector3Array, flags: PackedByteArray, length: PackedFloat64Array, hostile: PackedInt32Array, attacked: PackedInt32Array, centre: Vector3, reach: float, from: Vector3, rng: float, family: int, defend: bool) -> PackedInt32Array:
	var out := PackedInt32Array()
	var scores := PackedFloat64Array()
	var reach2 := reach * reach
	for i in hostile:
		var f := flags[i]
		if f & TargetIndex.USABLE == 0 or centre.distance_squared_to(pos[i]) > reach2:
			continue
		var dist := from.distance_to(pos[i])
		if dist > rng or (family == Family.PD and f & TargetIndex.SMALL == 0):
			continue
		var hot := attacked.has(i)
		if defend and not hot:
			continue
		var sc := dist / maxf(rng, 1.0)
		if hot:
			sc -= 0.5
		match family:
			Family.LASER:
				if f & TargetIndex.SHIELDED != 0:
					sc -= 0.3
			Family.KINETIC:
				if f & TargetIndex.SHIELDED == 0:
					sc -= 0.3
			Family.MISSILE:
				sc -= 0.4 * clampf(length[i] / 80.0, 0.0, 1.0)
		var at := out.size()
		while at > 0 and scores[at - 1] > sc:
			at -= 1
		out.insert(at, i)
		scores.insert(at, sc)
	return out


func _is_part_of(o: Object, body: VoxelBody) -> bool:
	if o == body:
		return true
	var vb := o as VoxelBody
	return vb != null and vb.source_body == body


## Sweep that looks through the owner's own debris (chunks shot off the station near a turret
## would otherwise block every line and silence the turret).
func _sweep(world: World3D, from: Vector3, to: Vector3, radius: float, exclude: Array[RID]) -> Dictionary:
	var ex := exclude   # copied on the first retry only (the caller's array stays as it was)
	var copied := false
	for attempt in 6:
		var hit: Dictionary
		if Combat.current != null:
			hit = Combat.current.resolve_beam(world, from, to, radius, ex, team)   # stops at hostile bubbles
		else:
			hit = BeamCast.sweep(world, from, to, radius, ex)
		if hit.is_empty():
			return hit
		var vb := hit["collider"] as VoxelBody
		if vb != null and vb.source_body == owner_body:
			if not copied:
				ex = exclude.duplicate()
				copied = true
			ex.append(vb.get_rid())
			continue
		return hit
	return {}


## `[owner rid]`, one array for every sweep of this system (a sweep that has to skip debris copies it first).
func _self_exclude() -> Array[RID]:
	if _exclude_self.is_empty():
		_exclude_self.append(owner_body.get_rid())
	return _exclude_self


func _line_radius(def: WeaponDef) -> float:
	if def.tuning_key == "turret_dps":
		return Tuning.g().turret_beam_radius
	return def.beam_radius if def.speed <= 0.0 else maxf(def.radius, 0.3)


## Ships come first, then a station; a nest he has picked goes before every ship that has not attacked him.
func _retarget(k: int, def: WeaponDef) -> void:
	var rng := _range_of(k, def)
	var from := muzzle_world(k)
	var cand := _candidates(def, from, rng)
	_drop(k)
	var sub_owner := owner_body as Ship
	if sub_owner != null and sub_owner.target_sub >= 0 and not sub_owner.sub_by_pilot and sub_owner.soft_target is Ship:
		# Stage 2(a) track D: the player chose a subsystem on the ship in the reticle, the turrets go for that ship first.
		var chosen := cand.find(sub_owner.soft_target as Ship)
		if chosen > 0:
			cand.insert(0, cand.pop_at(chosen))
	var m := _main()
	var sites := _sites(m, def)
	var picked: NpcStation = null
	if not sites.is_empty() and m.nav != null:
		var node := m.nav.node() as NpcStation
		if node != null and node.kind == NpcStation.Kind.NEST and sites.has(node):
			picked = node
	for s in cand:
		if picked != null and not attacked_recently(s):
			if _take_site(k, def, picked, from, rng):
				return
			picked = null
		if _take_ship(k, def, s, from, rng):
			return
	for st in sites:
		if _take_site(k, def, st, from, rng):
			return


func _take_ship(k: int, def: WeaponDef, s: Ship, from: Vector3, rng: float) -> bool:
	if not _in_arc(s.com_world(), k):
		return false
	if def.family == "missile":
		_targets[k] = s   # missiles fly round obstacles: no line needed
		return true
	# Same sweep as the shot: past the centre of mass (or the chosen subsystem) up to range, so a channel bored to the
	# core does not hide the ship (a sweep that ends at the core would find only air there).
	var dir := (Subsystems.aim_point(owner_body, s) - from).normalized()
	var ts0 := Time.get_ticks_usec() if prof_on else 0
	var hit := _sweep(owner_body.get_world_3d(), from, from + dir * rng, _line_radius(def), _self_exclude())
	if prof_on:
		_sweep_acc += Time.get_ticks_usec() - ts0
	if not hit.is_empty() and _is_part_of(hit["collider"] as Object, s):
		_targets[k] = s
		return true
	last_block = hit.get("collider") as Object if not hit.is_empty() else null
	return false


## Hostile missiles near the owner this tick, with their time to impact on the owner (INF when not closing).
func _refresh_missiles() -> void:
	var fr := Engine.get_physics_frames()
	if fr == _m_frame:
		return
	_m_frame = fr
	_m_ids = PackedInt32Array()
	_m_pos = PackedVector3Array()
	_m_vel = PackedVector3Array()
	_m_time = PackedFloat32Array()
	_m_order = PackedInt32Array()
	var c := Combat.current
	if c == null or not _has_pd:
		return
	var com := owner_body.com_world()
	var ov := owner_body.linear_velocity
	var range_m := _pd_range + 200.0
	var st := c.hostile_missile_state(team, com, range_m)
	var r: Array = []
	if NativeCore.enabled():
		r = NativeCore.pd_candidates(st[0] as PackedInt32Array, st[1] as PackedVector3Array, st[2] as PackedVector3Array, com, ov, range_m, PD_MIN_CLOSING)
	if r.size() != 5:
		r = pd_candidates_gd(st[0] as PackedInt32Array, st[1] as PackedVector3Array, st[2] as PackedVector3Array, com, ov, range_m, PD_MIN_CLOSING)
	_m_ids = r[0] as PackedInt32Array
	_m_pos = r[1] as PackedVector3Array
	_m_vel = r[2] as PackedVector3Array
	_m_time = r[3] as PackedFloat32Array
	_m_order = r[4] as PackedInt32Array


## GDScript twin of `VoxelCore.pd_candidates` (reference and fallback): of the hostile missiles keep those within
## `range_m` of `com` and closing on the owner faster than `min_closing` (m/s), with the time to impact. A missile that
## is not closing is kept out of the lists: no PD turret would take it and the turret loop is the hot part. Returns
## [ids, pos, vel, time, order], `order` as `pd_order`.
static func pd_candidates_gd(ids: PackedInt32Array, ps: PackedVector3Array, vs: PackedVector3Array, com: Vector3, owner_vel: Vector3, range_m: float, min_closing: float) -> Array:
	var o_ids := PackedInt32Array()
	var o_pos := PackedVector3Array()
	var o_vel := PackedVector3Array()
	var o_time := PackedFloat32Array()
	var r2 := range_m * range_m
	for j in ids.size():
		var p := ps[j]
		if com.distance_squared_to(p) > r2:
			continue
		var v := vs[j]
		var d := p - com
		var dist := d.length()
		var closing := -d.dot(v - owner_vel) / maxf(dist, 0.01)
		if closing <= min_closing:
			continue
		o_ids.append(ids[j])
		o_pos.append(p)
		o_vel.append(v)
		o_time.append(dist / closing)
	return [o_ids, o_pos, o_vel, o_time, pd_order(o_time)]


## PD priority: the closing hostile missile nearest to impact within reach, preferring one no other turret
## of this body has taken this tick. Returns true while the turret has a missile (it then ignores ships).
func _step_missile(k: int, def: WeaponDef, _delta: float) -> bool:
	if not _pd_scan:
		var held := _mtarget[k]
		if held < 0:
			return false
		var c := Combat.current
		if c != null and c.missiles.has(held):
			var at := c.missile_pos(held)
			var muzzle := muzzle_world(k)
			if muzzle.distance_to(at) <= _range_of(k, def) and _in_arc(at, k):
				_engage_missile(k, def, muzzle, at, c.missile_vel(held))
				return true
		# The held one is gone, out of reach or out of the arc: look again now.
	var tp := Time.get_ticks_usec() if prof_on else 0
	_refresh_missiles()
	if _m_ids.is_empty():
		_mtarget[k] = -1
		if prof_on:
			prof_sel_us += Time.get_ticks_usec() - tp
		return false
	var from := muzzle_world(k)
	var rng := _range_of(k, def)
	var best := pd_pick(from, rng, _m_pos, _m_time, _m_ids, _m_order, _claimed, _in_arc.bind(k))
	if prof_on:
		prof_sel_us += Time.get_ticks_usec() - tp
	if best < 0:
		_mtarget[k] = -1
		return false
	var id := _m_ids[best]
	_claimed[id] = (_claimed.get(id, 0) as int) + 1
	_mtarget[k] = id
	_engage_missile(k, def, from, _m_pos[best], _m_vel[best])
	return true


func _engage_missile(k: int, def: WeaponDef, from: Vector3, at: Vector3, vel: Vector3) -> void:
	_targets[k] = null
	var speed := Weapons.stat(def, "speed", owner_body.faction)
	var aim := CombatMath.intercept(from, owner_body.linear_velocity, at, vel, speed)
	_shoot(k, def, from, aim, speed)


## Candidate indices by ascending time to impact, to `PD_TIME_Q`: one native sort of packed keys, so every PD
## turret of the body walks the list from its best end and stops early instead of scanning all of it.
static func pd_order(times: PackedFloat32Array) -> PackedInt32Array:
	var n := times.size()
	var out := PackedInt32Array()
	out.resize(n)
	if n < 2:
		if n == 1:
			out[0] = 0
		return out
	var keys: Array[int] = []
	keys.resize(n)
	for j in n:
		keys[j] = (int(times[j] / PD_TIME_Q) << 16) | j
	keys.sort()
	for i in n:
		out[i] = keys[i] & 0xFFFF
	return out


## The PD choice for a turret at `from` with reach `rng`: the candidate with the lowest key time + 1000 s per
## turret that already took it this tick (`claimed`: id -> count); equal keys go to the lower index. Same answer as
## scanning every candidate; `order` (see `pd_order`) lets it stop once no later candidate can win. `can` (position ->
## bool) leaves out what the turret cannot point at; it is asked only about a candidate that would win. -1: none in reach.
static func pd_pick(from: Vector3, rng: float, pos: PackedVector3Array, times: PackedFloat32Array, ids: PackedInt32Array, order: PackedInt32Array, claimed: Dictionary, can := Callable()) -> int:
	var best := -1
	var best_key := INF
	for oi in order.size():
		var j := order[oi]
		var tj := times[j]
		if tj - PD_TIME_Q * 2.0 > best_key:
			break   # sorted: nothing later has a lower time, and the claim penalty only adds
		if tj > best_key or from.distance_to(pos[j]) > rng:
			continue
		var key := tj + float(claimed.get(ids[j], 0) as int) * 1000.0
		if (key < best_key or (key == best_key and j < best)) and (not can.is_valid() or can.call(pos[j]) as bool):
			best_key = key
			best = j
	return best


# --- firing --------------------------------------------------------------------------------

## Barrel aligned enough to fire along the wanted direction (always true without a mount).
func _aligned(k: int, def: WeaponDef) -> bool:
	var ms := owner_body.mounts
	if ms == null or not is_instance_valid(ms):
		return true
	return ms.aim_error_deg(_anchor_idx[k]) <= minf(def.align_deg, FIRE_ALIGN_MAX_DEG)


func _emit_fired(k: int, def: WeaponDef) -> void:
	turret_fired.emit(k)
	var sh := owner_body as Ship
	if sh != null:
		sh.weapon_fired.emit(def.id)


## Aims turret `k` at `aim` and, when aligned and ready, fires one projectile of `def` along it.
func _shoot(k: int, def: WeaponDef, from: Vector3, aim: Vector3, speed: float) -> void:
	var ms := owner_body.mounts
	if ms != null and is_instance_valid(ms):
		ms.set_aim(_anchor_idx[k], aim)
	var d := aim - from
	if d.length_squared() < 0.25:
		return
	if _cd[k] > 0.0 or not _aligned(k, def) or Combat.current == null:
		return
	var rate := Weapons.stat(def, "rate", owner_body.faction)
	Combat.turret_firing = true
	Combat.current.fire_projectile(def, from, d.normalized() * speed, team, owner_body, dmg_scale)
	Combat.turret_firing = false
	_cd[k] += 1.0 / maxf(rate, 0.01)   # keeps the remainder (<= 0) of the elapsed tick
	_emit_fired(k, def)


func _fire_kinetic(k: int, def: WeaponDef, s: VoxelBody) -> void:
	var from := muzzle_world(k)
	var speed := Weapons.stat(def, "speed", owner_body.faction)
	var aim := CombatMath.intercept(from, owner_body.linear_velocity, _aim_on(k, s), s.linear_velocity, speed)
	if from.distance_to(aim) > _range_of(k, def) * 1.05:
		_drop(k)
		_scan_in[k] = 0.0
		return
	_shoot(k, def, from, aim, speed)


func _fire_missile(k: int, def: WeaponDef, s: VoxelBody, delta: float) -> void:
	var from := muzzle_world(k)
	var ms := owner_body.mounts
	if s != null:
		var aim := _aim_on(k, s)
		if from.distance_to(aim) > _range_of(k, def):
			_drop(k)
			_scan_in[k] = 0.0
			return
		if ms != null and is_instance_valid(ms):
			ms.set_aim(_anchor_idx[k], aim)
	if _salvo[k] <= 0:
		if _cd[k] > 0.0 or s == null or not _aligned(k, def):
			return
		_salvo[k] = def.salvo
		_gap[k] = 0.0
	_gap[k] -= delta
	if _gap[k] > 0.0 or Combat.current == null:
		return
	var dir := (_aim_on(k, s) - from).normalized() if s != null else (from - owner_body.to_global(turrets_local[k])).normalized()
	Combat.turret_firing = true
	var id := Combat.current.launch_missile(def, from, dir, owner_body.linear_velocity, team, owner_body, s, dmg_scale)
	Combat.turret_firing = false
	if id < 0:
		_gap[k] = 0.1   # caps full: wait
		return
	_salvo[k] -= 1
	_gap[k] = def.salvo_gap_s
	if _salvo[k] <= 0:
		_cd[k] += Weapons.stat(def, "reload_s", owner_body.faction)
	_emit_fired(k, def)


func _fire_laser(k: int, def: WeaponDef, s: VoxelBody, delta: float) -> void:
	var t := Tuning.g()
	var world := owner_body.get_world_3d()
	var exclude := _self_exclude()
	var rng := _range_of(k, def)
	var aim := _aim_on(k, s)
	var ms := owner_body.mounts
	var mounted := ms != null and is_instance_valid(ms)
	if mounted:
		ms.set_aim(_anchor_idx[k], aim)
	var from := muzzle_world(k)
	var from_local := owner_body.to_local(from)
	var d := aim - from
	var dist := d.length()
	if dist > rng or dist < 0.5:
		_drop(k)
		return
	var tuned := def.tuning_key == "turret_dps"
	if mounted and ms.aim_error_deg(_anchor_idx[k]) > (t.mount_fire_align_deg if tuned else def.align_deg):
		return  # the barrel is still turning towards the target
	var to := from + d / dist * rng
	var hit := _sweep(world, from, to, t.turret_beam_radius if tuned else def.beam_radius, exclude)
	if hit.is_empty():
		# The target slipped out of the beam: pick again at the next scan.
		beams.append({"from": from_local, "to": to, "hit": false})
		_drop(k)
		_scan_in[k] = 0.0
		return
	var p: Vector3 = hit["position"]
	var col: Object = hit["collider"]
	beams.append({"from": from_local, "to": p, "hit": true, "target": col, "normal": hit["normal"]})
	var vb := col as VoxelBody
	if vb != null and (_is_hostile_part(vb) or (s is NpcStation and _is_part_of(vb, s))):
		var n: Vector3 = hit["normal"]
		var at := p - n * 0.3 * vb.voxel_size
		var amount := Weapons.stat(def, "amount", owner_body.faction) * delta * dmg_scale
		var radius := t.turret_radius if tuned else def.radius
		if Combat.current != null:
			Combat.current.turret_hit = true
			Combat.current.apply_hit(vb, at, n, Damage.Type.BEAM, amount, radius, owner_body, team, from, t.combat_vs_rock)
			Combat.current.turret_hit = false
		else:
			vb.damage_typed(at, radius, amount, Damage.Type.BEAM, owner_body, t.combat_vs_rock)
		turret_fired.emit(k)
	elif not _is_part_of(col, s):
		# Something else (rock) is in the way: no damage, look for another line.
		_drop(k)
		_scan_in[k] = 0.0


## A hostile Ship or a chunk of one. Rocks and friends are never damaged by turrets.
func _is_hostile_part(vb: VoxelBody) -> bool:
	var sh := vb as Ship
	if sh == null and vb.source_body != null and is_instance_valid(vb.source_body):
		sh = vb.source_body as Ship
	return sh != null and Teams.hostile(sh.team, team) and Escape.targetable(sh)
