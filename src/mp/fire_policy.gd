class_name FirePolicy
extends RefCounted
## The seat's fire policy (docs/plan-mp-stage1.md 3.4/1.6), applied every physics tick to the ships an autopilot owns:
## "hold" never fires; "return" fires at ships that hit this ship in the last 10 s or point their nose at it;
## "free" fires at every hostile within weapon range. A new target is answered after the aim profile's reaction time
## (counted in ticks). Seats whose intent is `attack` or `mine` own their weapons and are skipped: an explicit order to
## shoot beats the policy. Ships that no autopilot owns (the owner's own ship, human seats) are never touched.
## `engage` is the shared aiming and trigger code, also used by the `attack` executor.

const HIT_WINDOW_TICKS := 600
const SCAN_EVERY := 2
## Widest angle (degrees) between the nose and the aim point at which the guns fire.
const FIRE_ANGLE_DEG := 15.0
const LAUNCH_ANGLE_DEG := 25.0
## Hostiles that point their nose at us within this angle count as targeting us (Observer: 12 degrees).
const AIMS_AT_COS := 0.978

var main: Main
var _hits: Dictionary = {}      # seat id -> {Ship -> tick of its last hit on this seat's ship}
var _state: Dictionary = {}     # seat id -> {"target": VoxelBody, "since": tick}
var _ticks: Dictionary = {}     # seat id -> ticks of this policy, for the scan cadence; per seat, or one seat never scans


func setup(m: Main) -> void:
	main = m
	if m.combat != null:
		m.combat.hit_landed.connect(_on_hit_landed)


func forget(seat_id: String) -> void:
	_hits.erase(seat_id)
	_state.erase(seat_id)
	_ticks.erase(seat_id)


## `v` as a body, null when it is null or already freed (a cast of a freed object is an error).
static func live(v: Variant) -> VoxelBody:
	if v == null or not is_instance_valid(v):
		return null
	return v as VoxelBody


## Longest reach of the ship's guns (beams and cannons); the combat beam range when it has no weapon rows.
static func weapon_range(s: Ship) -> float:
	var r := 0.0
	if s.weapons != null:
		r = s.weapons.max_range(1)
	return r if r > 0.0 else Tuning.g().combat_range


## Asks the game for `mode` ("combat" | "mining") through the `set_mode` command, only while the ship is not there.
static func ensure_mode(ctx: AutopilotCtx, mode: String) -> void:
	var s := ctx.ship
	var want := Ship.Mode.COMBAT if mode == "combat" else Ship.Mode.MINING
	if s.mode == want or s.mode_timer > 0.0:
		return
	var cmds := Commands.of(ctx.main)
	if cmds != null:
		cmds.submit(ctx.seat.id, "set_mode", {"mode": mode}, "system")


## True when the ship can fire its weapons now (combat mode, no mode switch under way).
static func combat_ready(s: Ship) -> bool:
	return s.alive and s.mode == Ship.Mode.COMBAT and s.mode_timer <= 0.0


## Aims at `target` (lead of the guns, the profile's error) and sets the triggers: guns inside weapon range and 15
## degrees of the nose, launchers on a finished lock. `may_fire` false aims but holds fire. Returns the aim point
## (the profile's error is advanced once per call, so callers must not ask the profile again in the same tick).
static func engage(ctx: AutopilotCtx, target: VoxelBody, delta: float, may_fire: bool) -> Vector3:
	var s := ctx.ship
	var lead := Vector3.ZERO
	if s.weapons != null and target is Ship:
		lead = s.weapons.lead_point(target)
	if lead == Vector3.ZERO:
		lead = target.com_world()
	var pos := s.global_position
	var aim := ctx.aim.aim_at(pos, lead, delta)
	s.aim_point = aim
	s.soft_target = target
	var to := aim - pos
	var dist := to.length()
	var ang := s.forward().angle_to(to) if dist > 1e-3 else 0.0
	var ready := combat_ready(s)
	s.cmd_fire = may_fire and ready and target.com_world().distance_to(pos) <= weapon_range(s) \
		and ang < deg_to_rad(FIRE_ANGLE_DEG)
	s.cmd_fire_secondary = may_fire and ready and ang < deg_to_rad(LAUNCH_ANGLE_DEG) \
		and s.weapons != null and s.weapons.lock_ready(target)
	return aim


## Silences the triggers (the aim stays where it was).
static func cease(s: Ship) -> void:
	s.cmd_fire = false
	s.cmd_fire_secondary = false


# --- per tick ---------------------------------------------------------------------------

## `seat` is flown by an autopilot or sits idle as an agent seat; `owns_fire` false when an executor shoots for it.
func tick(ctx: AutopilotCtx, delta: float, facing: bool) -> void:
	var s := ctx.ship
	var sid := ctx.seat.id
	var n := (_ticks.get(sid, 0) as int) + 1
	_ticks[sid] = n
	if ctx.fire_policy == "hold":
		cease(s)
		_state.erase(sid)
		return
	var st := _state.get(sid, {}) as Dictionary
	var target := FirePolicy.live(st.get("target", null))
	if target != null and (not is_instance_valid(target) or not target.is_inside_tree() or _dead(target)):
		target = null
	if n % SCAN_EVERY == 0 or target == null and not st.is_empty():
		var found := _pick(ctx)
		if found != target:
			st = {"target": found, "since": main.host_tick()}
			_state[sid] = st
			target = found
	if target == null:
		cease(s)
		return
	FirePolicy.ensure_mode(ctx, "combat")
	var reacted := main.host_tick() - (st["since"] as int) >= ctx.aim.reaction_ticks()
	var aimed := engage(ctx, target, delta, reacted)
	if facing:
		Steer.face(s, aimed)


static func _dead(b: VoxelBody) -> bool:
	var sh := b as Ship
	return b.is_queued_for_deletion() or (sh != null and not sh.alive)


## The target the policy wants now: nearest eligible hostile, null when none.
func _pick(ctx: AutopilotCtx) -> VoxelBody:
	var s := ctx.ship
	var pos := s.global_position
	var rng := weapon_range(s)
	var now := main.host_tick()
	var hit_by := _hits.get(ctx.seat.id, {}) as Dictionary
	var best: VoxelBody = null
	var best_d := INF
	for b in Sensors.contacts(s):
		if not Sensors.is_hostile(s, b) or _dead(b) or b.is_debris:
			continue
		var d := pos.distance_to(Sensors.pos_of(b))
		var ok := false
		if ctx.fire_policy == "free":
			ok = d <= rng
		else:
			var sh := b as Ship
			if sh != null:
				var t: Variant = hit_by.get(sh, null)
				ok = (t != null and now - (t as int) <= HIT_WINDOW_TICKS) \
					or (d <= rng and d > 1.0 and sh.forward().dot((pos - sh.global_position) / d) > AIMS_AT_COS)
		if ok and d < best_d:
			best = b
			best_d = d
	return best


func _on_hit_landed(source: Node, target: VoxelBody, _layer: int, _amount: float, _pos: Vector3) -> void:
	var ship := target as Ship
	var from := source as Ship
	if ship == null or from == null or main.seats == null:
		return
	var seat := main.seats.seat_of_ship(ship)
	if seat == null:
		return
	var per := _hits.get(seat.id, {}) as Dictionary
	for k: Variant in per.keys():
		if not is_instance_valid(k):
			per.erase(k)
	per[from] = main.host_tick()
	_hits[seat.id] = per
