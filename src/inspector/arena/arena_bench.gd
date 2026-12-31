class_name ArenaBench
extends Node
## Balance-cell mode: EXACTLY the fight of tests/test_balance_combat.gd `_fight` / `_spawn` (reference ships
## `Fleet.blueprint(class, faction, 1)`, attacker team 0 at the origin, target team 1 at (0, 0, -300) turned by PI, both frozen,
## mode COMBAT, target turrets on HOLD, guns held on the target's centre of mass, `Rand.seed_all(seed)` before spawning).
## No NpcPilot: the run is bit-deterministic per seed, which is what the gate relies on. Driven by `_physics_process`
## (priority -100, so the commands are set before the ships run, as the test sets them before `await physics_frame`),
## which makes it follow the inspector's pause, speed and step.

signal finished(result: Dictionary)

const DIST := 300.0
const BLUEPRINT_SEED := 1

var att: Ship
var tgt: Ship
var host: ArenaHost
var seed_n := 1
var limit_s := 300.0
var ticks := 0
var result := {}
var running := false
var cancelled := false
## True when `Engine.time_scale` was not 1 during a tick: the engine then hands the ships a scaled delta and the ttk no longer
## matches the gate's 1/60 s steps.
var scaled := false
var _dt := 1.0 / 60.0
var _limit_ticks := 0


func _init() -> void:
	process_mode = Node.PROCESS_MODE_PAUSABLE
	process_physics_priority = -100
	set_physics_process(false)


## The gate's limit for a cell (test_balance_combat `_ttk`, `_pirate_rows`, `_player_rows`): from the window when there is one.
static func limit_for(setup: Dictionary) -> float:
	var l := setup.get("limit_s", 0.0) as float
	return l if l > 0.0 else ArenaPresets.gate_limit(setup)


## Spawns one reference ship like the test's `_spawn`.
static func spawn_ref(h: ArenaHost, cls: String, fac: String, team: int, at: Vector3) -> Ship:
	var is_player := cls == "player"
	var bp := Blueprints.player() if is_player else Fleet.blueprint(cls, fac, BLUEPRINT_SEED)
	var basis := Basis(Vector3.UP, PI) if team == 1 else Basis.IDENTITY
	var s := h.spawn_ship(bp, team, fac, Transform3D(basis, at))
	if is_player:
		# Main spawns the player ship without class rows: full toughness 1, no scales.
		s.toughness = 1.0
		s.shield_scale = 1.0
		s.dmg_scale = 1.0
		if s.shield != null:
			s.shield.rescan()
	elif fac == "pirates" and team == 0:
		s.dmg_scale = Tuning.g().pirate_dmg_scale
	s.mode = Ship.Mode.COMBAT
	s.freeze = true
	s.can_sleep = false
	if team == 1:
		s.turret_mode = TurretSystem.Mode.HOLD
	s.reset_physics_interpolation()
	return s


## Builds the cell for `seed_n` and runs it to the target's death or the limit. Returns {"ttk" (-1 = not broken), "hull",
## "core", "ticks", "seed", "limit_s", "aborted"}. The caller keeps `self` in the tree.
func run(h: ArenaHost, setup: Dictionary, seed_value: int) -> Dictionary:
	host = h
	seed_n = seed_value
	limit_s = limit_for(setup)
	var a := setup["a"] as Dictionary
	var b := setup["b"] as Dictionary
	await h.fresh(seed_value)
	if cancelled:
		result = {"ttk": -1.0, "hull": 1.0, "core": false, "ticks": 0, "seed": seed_value, "limit_s": limit_s, "aborted": true, "scaled": false}
		return result
	att = spawn_ref(h, a["class"] as String, a["faction"] as String, 0, Vector3.ZERO)
	tgt = spawn_ref(h, b["class"] as String, b["faction"] as String, 1, Vector3(0, 0, -DIST))
	_dt = 1.0 / float(Engine.physics_ticks_per_second)
	_limit_ticks = int(limit_s / _dt)
	ticks = 0
	scaled = false
	result = {}
	running = true
	# One idle tick like the test's `await physics_frame` after spawning, then the commands start.
	await (Engine.get_main_loop() as SceneTree).physics_frame
	if not running:
		return result
	set_physics_process(true)
	return await finished


func abort() -> void:
	cancelled = true
	if not running:
		return
	_end(-1.0, true)


func _physics_process(_delta: float) -> void:
	if not running:
		return
	if not is_instance_valid(tgt) or not is_instance_valid(att):
		_end(-1.0, true)
		return
	if absf(Engine.time_scale - 1.0) > 0.001:
		scaled = true
	if ticks >= _limit_ticks:
		_end(-1.0, false)
		return
	if not tgt.alive:
		_end(float(ticks) * _dt, false)
		return
	att.aim_point = tgt.com_world()
	att.soft_target = tgt
	att.cmd_fire = true
	att.cmd_fire_secondary = true
	ticks += 1


func _end(ttk: float, aborted: bool) -> void:
	running = false
	set_physics_process(false)
	result = {"ttk": ttk, "hull": tgt.hull_fraction() if is_instance_valid(tgt) else 0.0, "core": is_instance_valid(tgt) and tgt.anchor < 0,
			"ticks": ticks, "seed": seed_n, "limit_s": limit_s, "aborted": aborted, "scaled": scaled}
	finished.emit(result)


## Seconds simulated so far (for the clock).
func clock() -> float:
	return float(ticks) * _dt


## Median of the ttks of `results` the way the test's `_median` does: a miss counts as ten times the limit.
static func median(results: Array[Dictionary], limit_s: float) -> float:
	var ts: Array[float] = []
	for r in results:
		var t := r["ttk"] as float
		ts.append(t if t >= 0.0 else limit_s * 10.0)
	ts.sort()
	var m := ts[ts.size() / 2]
	return m if m < limit_s * 10.0 else -1.0
