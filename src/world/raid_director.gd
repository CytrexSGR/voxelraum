class_name RaidDirector
extends Node
## Raid rhythm: calm phase, warning, a wave of pirates that attacks the station, calm again.
## The station is any VoxelBody with an anchor (the real Station, or a plain body in tests); it is
## lost when its anchor cell is destroyed or it leaves the tree. Knobs: Tuning group "Raid".
## Main owns the visuals and messages; it listens to the signals.

enum Phase { CALM, WARNING, WAVE, LOST }

signal warning_started(raid_index: int, size: int, seconds: float)
signal wave_spawned(raid_index: int, ships: Array[Ship])
## The wave of `size` ships starts to jump in; `wave_spawned` follows its last ship.
signal wave_began(raid_index: int, size: int)
signal wave_cleared(raid_index: int)
signal raider_spawned(ship: Ship, ai: PirateAI)
signal raider_escaped(ship: Ship)
signal station_lost
## World 1: the wave came while the player is away; `HomeKeeper` resolves it as numbers.
signal wave_resolved(raid_index: int, size: int)
## A raider ripped out `count` blocks of the station (live theft).
signal blocks_stolen(count: int)
## Faction simulation (docs/plan-faction-sim.md decision 6, S0 stubs, F2 implements): a siege's outcome, live and away.
signal attack_resolved(event_id: int, result: Dictionary)
## Away: the siege is due now, `HomeKeeper.resolve_attack` runs it.
signal attack_due(attack: Dictionary)
## A queued siege starts its warning (`seconds` until it arrives or is resolved). F2 addition to the S0 signals: the
## pirate `warning_started` stays for pirate raids only.
signal attack_started(attack: Dictionary, seconds: float)
## A siege arrived live: its ships (they are not in `raiders()`).
signal attack_spawned(attack: Dictionary, ships: Array[Ship])
## One ship of a siege is there; they jump in one after another, `attack_spawned` follows the last.
signal besieger_spawned(ship: Ship)

var station: VoxelBody
var player: Ship
## Where raiders are added (same parent as the station and the player ships).
var world: Node
## The game whose name of the station the report takes; null on a bare director.
var game: GameState
## Optional func(a: Vector3, b: Vector3) -> bool: true when the line from a to b is blocked by rock.
var blocked: Callable
var phase: int = Phase.CALM
## True once a station was set and valid at a physics tick: tells a freed station from one never set.
var _station_seen := false
## Number of the current (or next) raid, counted from 0.
var raid_index := 0
## Seconds left in CALM and WARNING.
var time_left := 0.0
## Nobody attacks on their own (creative mode, Main sets it): the CALM timer stands still and no siege is taken.
## `call_raid` still works.
var peaceful := false
## Main sets it while a new game is left alone (`FirstGrace`): no warning and no siege starts, and the countdown does
## not fall below the first calm. It runs on above that, so a rarer pace keeps its own time.
var held := false
## The lasting world (docs/plan-server.md): the budget follows the base's worth only, not world time, raid count or
## grace, and a raid ends without loot when the home is left.
var world_rule := false
## The raid pace of `Settings` in force; "" where the setting does not rule (creative, matches, the lasting world).
var pace := ""
var first_time := 0.0
var interval := 0.0
var warn_time := 0.0
var spawn_dist := 0.0
var spawn_pos := Vector3.ZERO
## Pirate level of the system the raids come from (World 1): raiders spawn with it, `RaidSim` uses it.
var pirate_level := 0
## P7: strength of the raid in `wave_index` (RaidBudget): its budget and class mix {class id: count}. Planned when the
## warning starts, so the warning, the live wave and the away resolution agree.
var wave_budget := 0.0
var wave_force: Dictionary = {}
var wave_index := -1
## Game time until which raids stay at the grace budget (set after loading a save; a new game has `raid_grace_s`).
var grace_until := -1.0
## Game time of a bare director (tests): `time_base` plus the seconds it has run. Under Main it is `state.world_time`.
var time_base := 0.0
## Raiders alive when `dismiss_raiders` last ran, per class.
var dismissed_force: Dictionary = {}
## World positions of the home gates; live raiders spawn on the line from the station towards the nearest one
## (empty: a random direction as before). Main fills it.
var gate_positions: Array[Vector3] = []
## True while the player is away from home: the station is detached from the tree, the clock keeps running,
## the warning starts `raid_warn_time_away` before the wave and the wave is resolved as numbers (`wave_resolved`).
var away := false:
	set(value):
		away = value
		if not away and _need_spawn_pos and station != null and station.is_inside_tree():
			_need_spawn_pos = false
			spawn_pos = _pick_spawn_pos()
		if not away and phase == Phase.WARNING and station != null:
			_prepare_wave()

const SPAWN_TRIES := 24
## Warning of a called raid, and what each one adds to the budget over the raid before (power, see `RaidBudget`).
const CALL_WARN_TIME := 10.0
const CALL_STEP := 1.0
## Stream salt of the raid dice (the number the old fixed seed had).
const RNG_SALT := 5150
## A wave or siege jumps in ship by ship: over this long in all, never slower than one ship per `JUMP_GAP_S`.
const JUMP_IN_S := 1.5
const JUMP_GAP_S := 0.25

## Siege state (`attack_phase`): the pirate raid timer is paused in WARNING and WAVE.
enum AttackPhase { NONE, WARNING, WAVE }

# One entry per raider: {"ship": Ship (may be freed), "ai": PirateAI}.
var _entries: Array[Dictionary] = []
var _clock := 0.0
var _end_t := -1.0
var _need_spawn_pos := false
var _rng: RandomNumberGenerator = Galaxy.make_rng(RNG_SALT)
# Faction sieges (decision 6): queue, the running one, its ships.
var attack_phase: int = AttackPhase.NONE
var _queue: Array[Dictionary] = []
var _attack: Dictionary = {}
var _attack_left := 0.0
var _attack_entries: Array[Dictionary] = []
var _attack_n := 0
var _attack_turrets := 0
var _attack_end_t := -1.0
## The warned wave or siege, built on a worker since its warning, and what it was built for.
var _prep: ShipPrep = null
var _prep_key: Array = []
## Ships still to jump in: {"class": String, "bring": Callable that builds it and returns it}. A siege's while
## `_siege_arriving`, else the wave's (one of them runs at a time).
var _arrivals: Array[Dictionary] = []
var _siege_arriving := false
var _arrived: Array = []  # untyped: one may be gone before the last is in
var _all_in: Callable
var _arrive_gap := 0.0
var _arrive_left := 0.0


func _ready() -> void:
	var t := Tuning.g()
	first_time = t.raid_first_time
	interval = t.raid_interval
	warn_time = t.raid_warn_time
	spawn_dist = t.raid_spawn_dist
	time_left = first_time
	# MP5: a world stream. Under Main the galaxy seed is mixed in (same save, same raids); a bare director (tests) keeps 5150.
	var m := get_parent() as Main
	if m != null and m.state != null and m.state.galaxy != null:
		_rng = Galaxy.make_rng(Galaxy.mix(m.state.galaxy.seed, RNG_SALT))
	else:
		_rng = Galaxy.make_rng(RNG_SALT)
	if _pace_rules():
		_apply_pace()


## A campaign under Main: there the player chooses how often the raiders come.
func _pace_rules() -> bool:
	var m := get_parent() as Main
	return m != null and m.state != null and not m.state.creative and m.state.shared.is_empty() and m.autoplay_dir == "" \
			and not m.has_meta(StationMatch.LATCH) and not world_rule


func _apply_pace() -> void:
	var t := Tuning.g()
	pace = Settings.raid_pace
	peaceful = pace == "off" or pace == "call"
	first_time = t.raid_rare_first_time if pace == "rare" else t.raid_first_time
	interval = _next_interval()
	if phase == Phase.CALM:
		time_left = first_time if raid_index == 0 else interval


## The calm after a raid: fixed, or with "rare" a draw of its own per raid (the same in the same game).
func _next_interval() -> float:
	var t := Tuning.g()
	if pace != "rare":
		return t.raid_interval
	var m := get_parent() as Main
	var salt := m.state.galaxy.seed if m != null and m.state != null and m.state.galaxy != null else RNG_SALT
	var r := Galaxy.make_rng(Galaxy.mix(salt, RNG_SALT + 100 + raid_index))
	return r.randf_range(t.raid_rare_interval_min, t.raid_rare_interval_max)


## Wave size of raid `i`: 1 + i * raid_growth, at most raid_max_size.
static func wave_size(i: int) -> int:
	var t := Tuning.g()
	return mini(1 + int(float(i) * t.raid_growth), t.raid_max_size)


## Game time for the raid budget: the world clock under Main, else `time_base` plus the seconds this director ran.
func game_time() -> float:
	var m := get_parent() as Main
	if m != null and m.state != null:
		return m.state.world_time
	return time_base + _clock


## Starts the grace after loading a save: raids stay at the grace budget for `raid_load_grace_s` of game time.
func start_load_grace() -> void:
	grace_until = game_time() + Tuning.g().raid_load_grace_s


## Plans raid `raid_index` (budget and class mix) unless it is planned already; returns the force.
func plan_wave() -> Dictionary:
	if wave_index == raid_index and not wave_force.is_empty():
		return wave_force
	var gt := game_time()
	var worth := RaidBudget.worth(station) if station != null else 0.0
	wave_budget = _world_budget(worth) if world_rule else RaidBudget.budget(gt, worth, grace_until)
	wave_force = RaidBudget.plan(wave_budget)
	wave_index = raid_index
	return wave_force


## True while `b` is a usable target: valid, in the tree, a ship that lives or a body whose anchor stands.
static func body_alive(b: Variant) -> bool:
	if b == null or not is_instance_valid(b):
		return false
	var vb := b as VoxelBody
	if vb == null or not vb.is_inside_tree() or vb.grid == null:
		return false
	var s := vb as Ship
	if s != null:
		return s.alive
	return vb.anchor >= 0 and vb.grid.cells[vb.anchor] != 0


## Ships of the running wave or siege that have yet to jump in.
func arriving() -> int:
	return _arrivals.size()


## Raiders of the current wave that are still in play.
func raiders() -> Array[Ship]:
	var out: Array[Ship] = []
	for e in _entries:
		if is_instance_valid(e["ship"]):
			out.append(e["ship"] as Ship)
	return out


func ai_of(s: Ship) -> PirateAI:
	for e in _entries:
		if e["ship"] == s:
			return e["ai"] as PirateAI
	return null


func _physics_process(delta: float) -> void:
	if phase == Phase.LOST:
		return
	if station == null:
		# The body is gone for good (its last cell fell and it freed itself in the frame the core died, so the director
		# never saw a dead anchor): that is a lost station like any other, and the loss signal must fire once.
		if _station_seen and not away:
			_lose()
		return
	_station_seen = true
	if pace != "":
		if not _pace_rules():
			pace = ""   # the match or the world took over after the start: its own rules hold
			interval = Tuning.g().raid_interval
		elif pace != Settings.raid_pace:
			_apply_pace()
	_clock += delta
	if not away and not body_alive(station):
		_lose()
		return
	# A siege pauses the pirate timer: it starts only in CALM with `siege_gap_s` left on it and nothing of the
	# timer changes while it runs (the pirate cadence counted in calm time stays today's exactly).
	if attack_phase != AttackPhase.NONE:
		_update_attack(delta)
		return
	if phase == Phase.CALM and not held and not _queue.is_empty() and time_left >= Tuning.g().siege_gap_s:
		_begin_attack(_queue.pop_front() as Dictionary)
		return
	match phase:
		Phase.CALM:
			if peaceful:
				return
			if held:
				time_left = maxf(time_left - delta, minf(time_left, Tuning.g().raid_first_time))
				return
			time_left -= delta
			if time_left <= _away_lead():
				# Away: same wave time as live, the warning just starts earlier, so the way home is long enough.
				_start_warning(maxf(time_left, 0.0) + warn_time if away else warn_time)
		Phase.WARNING:
			if _prep != null:
				_prep.ready()   # a few of its meshes a tick
			time_left -= delta
			if time_left <= 0.0:
				if away:
					resolve_away()
				else:
					phase = Phase.WAVE
					_end_t = -1.0
					_spawn_wave()
		Phase.WAVE:
			_arrive(delta)
			_update_wave(delta)


func _start_warning(seconds: float) -> void:
	phase = Phase.WARNING
	time_left = seconds
	if away:
		_need_spawn_pos = true
	else:
		spawn_pos = _pick_spawn_pos()
	plan_wave()
	if not away:
		_prepare_wave()
	warning_started.emit(raid_index, RaidBudget.ships(wave_force), time_left)


## True while `call_raid` would start one: calm, no siege, a station standing.
func can_call_raid() -> bool:
	return pace != "off" and phase == Phase.CALM and attack_phase == AttackPhase.NONE and station != null and (away or body_alive(station))


## Starts the warning of the next raid now, `CALL_WARN_TIME` before the wave. Its budget is the one of the timer's raids past the
## starting grace plus `CALL_STEP` for every raid before it. False while a raid or siege runs or without a station.
func call_raid() -> bool:
	if not can_call_raid():
		return false
	var t := Tuning.g()
	var due := RaidBudget.budget(maxf(game_time(), t.raid_grace_s), RaidBudget.worth(station))
	wave_budget = _world_budget(RaidBudget.worth(station)) if world_rule else minf(due + float(raid_index) * CALL_STEP, t.raid_budget_cap)
	wave_force = RaidBudget.plan(wave_budget)
	wave_index = raid_index
	_start_warning(CALL_WARN_TIME)
	return true


## `raid_budget_start` plus the share for the base's worth, up to the cap.
static func _world_budget(worth_cr: float) -> float:
	var t := Tuning.g()
	return minf(t.raid_budget_start + t.raid_budget_per_10k * maxf(worth_cr - t.raid_worth_free, 0.0) / 10000.0, t.raid_budget_cap)


## The creative switch "Attacks on their own": off (the start) means `peaceful`.
func set_own_attacks(on: bool) -> void:
	peaceful = not on


## Creative "Repair everything": ship and station of the `Main` this director belongs to back to their design, for free.
func repair_everything() -> void:
	var m := get_parent() as Main
	if m == null:
		return
	if is_instance_valid(m.station):
		m.station.restore_core()
		if m.station.is_alive():
			RaidRepair.restore(m.station, m.raid_log, m.build)
			m.home_keeper.forgive()
			if phase == Phase.LOST:
				_revive()
				m.station_restored()
	if is_instance_valid(m.player):
		# A lost ship is rebuilt where the shuttle is.
		if m.player.is_escape and m.escape != null:
			m.escape.rescue("home", m.player.global_transform)
		else:
			ShipRepair.apply(m.state, m.player)
	m.events.notify.emit("Everything repaired", WorldEvents.Level.INFO, "")


## The lost station stands again: calm, and the ships that took it are gone.
func _revive() -> void:
	dismiss_raiders()
	_drop_arrivals(true)
	for e in _attack_entries:
		if is_instance_valid(e["ship"]):
			(e["ship"] as Ship).queue_free()
		_free_ai(e["ai"] as PirateAI)
	_attack_entries.clear()
	phase = Phase.CALM
	if pace != "":
		interval = _next_interval()
	time_left = interval
	_end_t = -1.0


## Extra warning time while away: `raid_warn_time_away` minus the live warning (0 live).
func _away_lead() -> float:
	if not away:
		return 0.0
	return maxf(Tuning.g().raid_warn_time_away - warn_time, 0.0)


## The wave of this raid comes while away: nothing spawns, `wave_resolved` tells HomeKeeper to run RaidSim.
func resolve_away() -> void:
	var idx := raid_index
	var n := RaidBudget.ships(plan_wave())
	end_wave()
	if not world_rule:
		wave_resolved.emit(idx, n)


## Ends the current raid without a fight: next raid index, calm phase.
func end_wave() -> void:
	_drop_arrivals(false)
	_drop_prep()
	raid_index += 1
	phase = Phase.CALM
	if pace != "":
		interval = _next_interval()
	time_left = interval
	_end_t = -1.0


## Frees every raider that is still in play and returns how many were alive (the player leaves during a wave).
func dismiss_raiders() -> int:
	var n := 0
	dismissed_force = {}
	for cls in _drop_arrivals(false):
		n += 1
		dismissed_force[cls] = (dismissed_force.get(cls, 0) as int) + 1
	for e in _entries:
		var sv: Variant = e["ship"]
		if is_instance_valid(sv):
			var s := sv as Ship
			if s.alive:
				n += 1
				var cls := str(e.get("class", ClassPower.RAIDER))
				dismissed_force[cls] = (dismissed_force.get(cls, 0) as int) + 1
			s.queue_free()
		_free_ai(e["ai"] as PirateAI)
	_entries.clear()
	if world_rule:
		# The raid ends here: with no survivors `HomeKeeper.leave` has nothing to resolve as numbers.
		dismissed_force = {}
		return 0
	return n


func _lose() -> void:
	phase = Phase.LOST
	if not _attack.is_empty():
		var r := _attack_result(false)
		r["core_lost"] = true
		finish_attack(_i(_attack.get("event")), r)
	_drop_arrivals(false)
	_drop_prep()
	station_lost.emit()


## A point `spawn_dist` from the station, away from rock lines; the direction varies per raid.
func _pick_spawn_pos() -> Vector3:
	var c := station.global_position
	if not gate_positions.is_empty():
		var gate := gate_positions[0]
		for gp in gate_positions:
			if gp.distance_squared_to(c) < gate.distance_squared_to(c):
				gate = gp
		var gd := gate - c
		if gd.length_squared() > 1.0:
			var gp2 := c + gd.normalized() * spawn_dist
			if not blocked.is_valid() or not (blocked.call(c, gp2) as bool):
				return gp2
	var base := _rng.randf() * TAU
	var best := c + Vector3(cos(base), 0.0, sin(base)) * spawn_dist
	for i in SPAWN_TRIES:
		var a := base + float(i) * 0.9
		var d := Vector3(cos(a), _rng.randf_range(-0.3, 0.3), sin(a)).normalized()
		var p := c + d * spawn_dist
		if not blocked.is_valid() or not (blocked.call(c, p) as bool):
			return p
	return best


## Starts building the planned wave on a worker (no-op when it is under way).
func _prepare_wave() -> void:
	var force := plan_wave()
	var key: Array = [raid_index, force.duplicate()]
	if _prep != null and _prep_key == key:
		return
	_drop_prep()
	_prep_key = key
	Fleet.warm_up()
	var counts := force.duplicate()
	var classes: Array = counts.keys()
	classes.sort()
	var team := _raid_team()
	var raider_kit := FactionKits.PIRATE
	var fleet_kit := Fleet.kit_of(RaidBudget.FACTION, team)
	var raider_layers := FactionKits.get_kit(raider_kit).role_layer()
	var fleet_layers := FactionKits.get_kit(fleet_kit).role_layer()
	var index := raid_index
	var carrier_from := Tuning.g().raid_carrier_from
	_prep = ShipPrep.start(func() -> Array[Dictionary]:
		# Blueprints first, so the carrier of D11 can be chosen among the whole wave.
		var plan: Array[Dictionary] = []
		for c: Variant in classes:
			var cls := str(c)
			for _j in counts[c] as int:
				var bp := Blueprints.pirate() if cls == ClassPower.RAIDER else Fleet.blueprint(cls, RaidBudget.FACTION, index * 31 + plan.size())
				plan.append({"class": cls, "bp": bp})
		var carrier := _fit_carrier(plan, index, carrier_from)
		for k in plan.size():
			var e := plan[k]
			var raider := (e["class"] as String) == ClassPower.RAIDER
			e["carrier"] = k == carrier
			ShipPrep.hull(e["bp"] as Dictionary, raider_kit if raider else fleet_kit, raider_layers if raider else fleet_layers)
		return plan)


func _raid_team() -> int:
	return Teams.of_faction(RaidBudget.FACTION) if Teams.installed() else Teams.PIRATES


## The warned wave jumps in on a line across the way to the station, the first ship now.
func _spawn_wave() -> void:
	_prepare_wave()
	var plan := _prep.take()
	_prep = null
	var t := Tuning.g()
	var dir := (spawn_pos - station.global_position).normalized()
	var side := dir.cross(Vector3.UP)
	side = side.normalized() if side.length_squared() > 1e-6 else Vector3.RIGHT
	var index := raid_index
	for k in plan.size():
		var e := plan[k] as Dictionary
		var p := spawn_pos + side * (float(k) - float(plan.size() - 1) * 0.5) * t.raid_spread
		_arrivals.append({"class": e["class"], "bring": _bring_raider.bind(e, p)})
	wave_began.emit(index, plan.size())
	_start_arriving(false, func(ships: Array[Ship]) -> void: wave_spawned.emit(index, ships))


func _bring_raider(e: Dictionary, p: Vector3) -> Ship:
	var cls := e["class"] as String
	var bp := e["bp"] as Dictionary
	var host: Node = world if world != null else station.get_parent()
	var xf := Transform3D(Basis.looking_at(station.global_position - p, Vector3.UP), p)
	var s: Ship
	if cls == ClassPower.RAIDER:
		s = Ship.new()
		s.setup_ship(bp, 1)   # before the tree, as in Fleet.spawn
		host.add_child(s)
		s.global_transform = xf
		if e["carrier"] as bool:
			HangarSystem.attach(s)
	else:
		s = Fleet.spawn(host, bp, _raid_team(), RaidBudget.FACTION, xf)
		s.dmg_scale = Tuning.g().pirate_dmg_scale
	s.mode = Ship.Mode.COMBAT
	s.reset_physics_interpolation()
	var ai := PirateAI.new()
	add_child(ai)
	ai.ship = s
	ai.target = station
	ai.player = player
	ai.home = p
	ai.aggressive = true
	ai.level = pirate_level
	ai.stole.connect(func(c2: int) -> void: blocks_stolen.emit(c2))
	_entries.append({"ship": s, "ai": ai, "class": cls})
	raider_spawned.emit(s, ai)
	return s


# --- arriving -------------------------------------------------------------------------------------

func _drop_prep() -> void:
	if _prep != null:
		_prep.drop()
		_prep = null

## Sets the pace for the queued `_arrivals` and brings in the first; `all_in` gets the ships when the last is there.
func _start_arriving(siege: bool, all_in: Callable) -> void:
	_siege_arriving = siege
	_all_in = all_in
	_arrived = []
	_arrive_gap = minf(JUMP_GAP_S, JUMP_IN_S / maxi(_arrivals.size(), 1))
	_arrive_left = 0.0
	_arrive(0.0)


## Brings in the next ship when its time has come, one per tick at most.
func _arrive(delta: float) -> void:
	if _arrivals.is_empty():
		return
	_arrive_left -= delta
	if _arrive_left > 0.0:
		return
	_arrive_left += _arrive_gap
	var next: Dictionary = _arrivals.pop_front()
	_arrived.append((next["bring"] as Callable).call())
	if not _arrivals.is_empty():
		return
	var ships: Array[Ship] = []
	for v: Variant in _arrived:
		if is_instance_valid(v):
			ships.append(v as Ship)
	_arrived = []
	_all_in.call(ships)


## Calls off the ships still coming of the wave (`siege` false) or the siege; returns their classes.
func _drop_arrivals(siege: bool) -> Array[String]:
	var out: Array[String] = []
	if siege != _siege_arriving:
		return out
	for a in _arrivals:
		out.append(a["class"] as String)
	_arrivals.clear()
	_arrived = []
	return out


## Stage 2(a), D11: from raid number `raid_carrier_from` on, one ship of the wave carries a HANGAR_S. Slots of `classes` in the
## order a carrier is tried: the non-raider classes, strongest first (`RaidBudget.power_of`), then the raiders; ties keep the
## spawn order. No randomness.
static func carrier_order(classes: Array[String]) -> Array[int]:
	var heavy: Array[int] = []
	var raiders: Array[int] = []
	for i in classes.size():
		if classes[i] == ClassPower.RAIDER:
			raiders.append(i)
		else:
			heavy.append(i)
	heavy.sort_custom(func(a: int, b: int) -> bool:
		var pa := RaidBudget.power_of(classes[a])
		var pb := RaidBudget.power_of(classes[b])
		return pa > pb or (pa == pb and a < b))
	return heavy + raiders


## Fits the carrier of raid `index` into one blueprint of `plan` ([{"class", "bp"}]); the slot, -1 when this raid has none
## (before raid number `from`, the knob `raid_carrier_from` at 0, or no ship of the wave has a free lane).
static func _fit_carrier(plan: Array[Dictionary], index: int, from: int) -> int:
	if from <= 0 or index + 1 < from:
		return -1
	var classes: Array[String] = []
	for e in plan:
		classes.append(e["class"] as String)
	for slot in carrier_order(classes):
		if ShipFitter.add_hangar(plan[slot]["bp"] as Dictionary, Blocks.HANGAR_S):
			return slot
	return -1


func _update_wave(delta: float) -> void:
	var t := Tuning.g()
	var keep: Array[Dictionary] = []
	for e in _entries:
		var ai := e["ai"] as PirateAI
		var sv: Variant = e["ship"]
		var s: Ship = sv as Ship if is_instance_valid(sv) else null
		if s == null or not s.alive:
			_free_ai(ai)
			continue
		# A disarmed or crippled (no thrusters: it only drifts) raider that got away from the station
		# and from the player is gone for good.
		if ai != null and (ai.state == PirateAI.State.FLEE or s.n_thrusters <= 0):
			var d := s.global_position.distance_to(station.global_position)
			if body_alive(player):
				d = minf(d, s.global_position.distance_to(player.global_position))
			if d > t.pirate_escape_dist:
				raider_escaped.emit(s)
				s.queue_free()
				_free_ai(ai)
				continue
		keep.append(e)
	_entries = keep
	if _entries.is_empty() and (_siege_arriving or _arrivals.is_empty()):
		if _end_t < 0.0:
			_end_t = t.raid_end_delay
			wave_cleared.emit(raid_index)
		_end_t -= delta
		if _end_t <= 0.0:
			raid_index += 1
			phase = Phase.CALM
			time_left = interval


func _free_ai(ai: PirateAI) -> void:
	if ai != null and is_instance_valid(ai):
		ai.queue_free()


# --- faction sieges (docs/plan-faction-sim.md decision 6, "Home attack interface") ---

## Queues a siege (the attack dictionary of "Home attack interface"): it waits for CALM with at least `siege_gap_s`
## left on the pirate timer, then warns with today's leads (live `raid_warn_time`, away `raid_warn_time_away`) and
## pauses the raid timer while it runs. False: refused (simulation off, station lost, no force, event already known).
## The siege warns in CALM only, so the plan's "warning + siege_expected_s above the gap" is not required of the
## timer: with warn 25/150 s and expected 180 s the sum (325 to 450 s) is above `raid_first_time` and
## `raid_interval`, a siege would never start. The pause makes the expected length irrelevant.
func queue_attack(attack: Dictionary) -> bool:
	if not Tuning.g().sim_enabled or peaceful or phase == Phase.LOST or not attack.has("event"):
		return false
	var groups: Variant = attack.get("groups")
	if not (groups is Array) or (groups as Array).is_empty() or not (attack.get("force") is Dictionary):
		return false
	var id := _i(attack["event"])
	if id == _i(_attack.get("event", -1)) and not _attack.is_empty():
		return false
	for q in _queue:
		if _i(q["event"]) == id:
			return false
	_queue.append(attack.duplicate(true))
	return true


## Saved and shown by the HUD (the running one is `current_attack`); [] when none.
func queued_attacks() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for q in _queue:
		out.append(q.duplicate(true))
	return out


## The running siege (warning or ships on the field) with "state" "warning" | "wave"; {} when none.
func current_attack() -> Dictionary:
	if _attack.is_empty():
		return {}
	var d := _attack.duplicate(true)
	d["state"] = "warning" if attack_phase == AttackPhase.WARNING else "wave"
	return d


## The sieges to save: the running one first (it restarts its warning after a load), then the queue, as JSON data.
func attacks_save() -> Array:
	var out: Array = []
	if not _attack.is_empty():
		out.append(attack_to_json(_attack))
	for q in _queue:
		out.append(attack_to_json(q))
	return out


## Counterpart of `attacks_save` (after `_ready`).
func attacks_load(list: Array) -> void:
	_drop_arrivals(true)
	_queue.clear()
	_attack = {}
	attack_phase = AttackPhase.NONE
	for v: Variant in list:
		if v is Dictionary:
			var a := attack_from_json(v as Dictionary)
			if a.has("event"):
				_queue.append(a)


## Ends the running siege with `result` (HomeKeeper after an away resolution, the director itself live). Emits
## `attack_resolved` once; an unknown or already finished event id does nothing. The pirate timer resumes.
func finish_attack(event_id: int, result: Dictionary) -> void:
	if _attack.is_empty() or _i(_attack.get("event")) != event_id:
		return
	_drop_arrivals(true)
	var a := _attack
	_attack = {}
	attack_phase = AttackPhase.NONE
	_attack_end_t = -1.0
	var r := result.duplicate(true)
	r["event"] = event_id
	r["faction"] = a.get("faction", "")
	if not r.has("text"):
		r["text"] = attack_text(a, r, game.home_title("your station") if game != null else "your station")
	attack_resolved.emit(event_id, r)


## The live siege ships that still count, per class (the player leaves while they fight): frees them and returns
## {class: alive}; {} when no siege is on the field.
func dismiss_attack() -> Dictionary:
	if attack_phase != AttackPhase.WAVE:
		return {}
	var out := {}
	for cls in _drop_arrivals(true):
		out[cls] = (out.get(cls, 0) as int) + 1
	for e in _attack_entries:
		var sv: Variant = e["ship"]
		if is_instance_valid(sv):
			var sh := sv as Ship
			if sh.alive:
				out[sh.class_id] = (out.get(sh.class_id, 0) as int) + 1
			sh.queue_free()
		_free_ai(e["ai"] as PirateAI)
	_attack_entries.clear()
	return out


## The siege ships still in play.
func attack_ships() -> Array[Ship]:
	var out: Array[Ship] = []
	for e in _attack_entries:
		if is_instance_valid(e["ship"]):
			out.append(e["ship"] as Ship)
	return out


func _begin_attack(a: Dictionary) -> void:
	_attack = a
	attack_phase = AttackPhase.WARNING
	_attack_left = Tuning.g().raid_warn_time_away if away else warn_time
	if not away:
		_prepare_siege()
	attack_started.emit(a, _attack_left)


func _update_attack(delta: float) -> void:
	if attack_phase == AttackPhase.WARNING:
		if _prep != null:
			_prep.ready()
		_attack_left -= delta
		if _attack_left > 0.0:
			return
		if away:
			var id := _i(_attack.get("event"))
			attack_due.emit(_attack.duplicate(true))
			# Nobody resolved it (no keeper connected): the siege is over, the timer must not stay paused.
			finish_attack(id, {"win": false, "unhandled": true, "turrets_lost": 0, "core_lost": false})
		else:
			_spawn_siege()
		return
	_arrive(delta)
	_update_siege_wave(delta)


## Starts building the siege's force on a worker (no-op when it is under way).
func _prepare_siege() -> void:
	var key: Array = ["siege", _attack.duplicate(true)]
	if _prep != null and _prep_key == key:
		return
	_drop_prep()
	_prep_key = key
	Fleet.warm_up()
	var faction := str(_attack.get("faction", ""))
	var kit := Fleet.kit_of(faction, _siege_team(faction))
	var layers := FactionKits.get_kit(kit).role_layer()
	var force := (_attack.get("force", {}) as Dictionary).duplicate()
	var classes: Array = force.keys()
	classes.sort()
	var seed_v := _i(_attack.get("seed", 0))
	_prep = ShipPrep.start(func() -> Array[Dictionary]:
		var plan: Array[Dictionary] = []
		for c: Variant in classes:
			for _j in _i(force[c]):
				var bp := Fleet.blueprint(str(c), faction, seed_v + plan.size())
				ShipPrep.hull(bp, kit, layers)
				plan.append({"class": str(c), "bp": bp})
		return plan)


static func _siege_team(faction: String) -> int:
	return Teams.of_faction(faction) if Teams.installed() else Teams.PIRATES


## The siege jumps in like a wave, the first ship now.
func _spawn_siege() -> void:
	_prepare_siege()
	var plan := _prep.take()
	_prep = null
	var t := Tuning.g()
	var from := _vec(_attack.get("spawn_from"))
	var pos := from if from.length_squared() > 1.0 else _pick_spawn_pos()
	var dir := (pos - station.global_position).normalized()
	var side := dir.cross(Vector3.UP)
	side = side.normalized() if side.length_squared() > 1e-6 else Vector3.RIGHT
	for k in plan.size():
		var e := plan[k] as Dictionary
		var p := pos + side * (float(k) - float(plan.size() - 1) * 0.5) * t.raid_spread
		_arrivals.append({"class": e["class"], "bring": _bring_besieger.bind(e["bp"] as Dictionary, str(_attack.get("faction", "")), p)})
	_attack_n = plan.size()
	_attack_turrets = _turret_count()
	attack_phase = AttackPhase.WAVE
	_attack_end_t = -1.0
	_start_arriving(true, func(ships: Array[Ship]) -> void: attack_spawned.emit(_attack.duplicate(true), ships))


func _bring_besieger(bp: Dictionary, faction: String, p: Vector3) -> Ship:
	var host: Node = world if world != null else station.get_parent()
	var xf := Transform3D(Basis.looking_at(station.global_position - p, Vector3.UP), p)
	var s := Fleet.spawn(host, bp, _siege_team(faction), faction, xf)
	s.mode = Ship.Mode.COMBAT
	s.dmg_scale = Tuning.g().pirate_dmg_scale
	var ai := PirateAI.new()
	add_child(ai)
	ai.ship = s
	ai.target = station
	ai.player = player
	ai.home = p
	ai.aggressive = true
	ai.can_steal = false
	_attack_entries.append({"ship": s, "ai": ai})
	besieger_spawned.emit(s)
	return s


func _turret_count() -> int:
	if station == null or not is_instance_valid(station) or station.grid == null:
		return 0
	return Modules.anchors(station.grid, Blocks.TURRET).size()


func _update_siege_wave(delta: float) -> void:
	var t := Tuning.g()
	var keep: Array[Dictionary] = []
	for e in _attack_entries:
		var ai := e["ai"] as PirateAI
		var sv: Variant = e["ship"]
		var s: Ship = sv as Ship if is_instance_valid(sv) else null
		if s == null or not s.alive:
			_free_ai(ai)
			continue
		# Same as raiders: a disarmed or crippled ship that got away is gone for good.
		if ai != null and (ai.state == PirateAI.State.FLEE or s.n_thrusters <= 0):
			var d := s.global_position.distance_to(station.global_position)
			if body_alive(player):
				d = minf(d, s.global_position.distance_to(player.global_position))
			if d > t.pirate_escape_dist:
				s.queue_free()
				_free_ai(ai)
				continue
		keep.append(e)
	_attack_entries = keep
	if _attack_entries.is_empty() and not (_siege_arriving and not _arrivals.is_empty()):
		if _attack_end_t < 0.0:
			_attack_end_t = t.raid_end_delay
		_attack_end_t -= delta
		if _attack_end_t <= 0.0:
			finish_attack(_i(_attack.get("event")), _attack_result(true))


## Result of a live siege: {"win", "live", "ships", "turrets_lost", "core_lost", "loot_frac", "blocks_stolen"}.
func _attack_result(win: bool) -> Dictionary:
	var alive := _arrivals.size() if _siege_arriving else 0
	for e in _attack_entries:
		var sv: Variant = e["ship"]
		if is_instance_valid(sv) and (sv as Ship).alive:
			alive += 1
	return {"win": win, "live": true, "ships": _attack_n, "ships_left": alive,
		"turrets_lost": maxi(_attack_turrets - _turret_count(), 0), "core_lost": false, "loot_frac": 0.0, "blocks_stolen": 0}


## "Cranefolk siege repelled: 1 turret lost" / "Cranefolk sieged your station: 2 turrets lost, 20 % of the storage taken".
static func attack_text(attack: Dictionary, result: Dictionary, station := "your station") -> String:
	var fid := str(attack.get("faction", ""))
	var def := Factions.get_def(fid)
	var who := def.display_name if def != null and def.display_name != "" else fid.capitalize()
	if result.get("core_lost", false) as bool:
		return "%s destroyed %s" % [who, station]
	var n := _i(result.get("turrets_lost", 0))
	var lost := "%d turret%s lost" % [n, "" if n == 1 else "s"]
	if result.get("win", false) as bool:
		return "%s siege repelled: %s" % [who, lost]
	var loot := int(roundf((result.get("loot_frac", 0.0) as float) * 100.0))
	return "%s sieged %s: %s, %d %% of the storage taken" % [who, station, lost, loot]


## An attack dictionary as JSON data (`spawn_from` as [x, y, z]).
static func attack_to_json(a: Dictionary) -> Dictionary:
	var d := a.duplicate(true)
	var v := _vec(a.get("spawn_from"))
	d["spawn_from"] = [v.x, v.y, v.z]
	return d


## Counterpart of `attack_to_json`: JSON numbers come back as floats, so every int is rebuilt.
static func attack_from_json(d: Dictionary) -> Dictionary:
	if not d.has("event") or not (d.get("groups") is Array) or not (d.get("force") is Dictionary):
		return {}
	var a := d.duplicate(true)
	a["event"] = _i(d["event"])
	a["level"] = _i(d.get("level", 0))
	a["seed"] = _i(d.get("seed", 0))
	a["spawn_from"] = _vec(d.get("spawn_from"))
	var force := {}
	for k: Variant in d["force"] as Dictionary:
		force[str(k)] = _i((d["force"] as Dictionary)[k])
	a["force"] = force
	var groups: Array[Dictionary] = []
	for g: Variant in d["groups"] as Array:
		var gd := (g as Dictionary).duplicate()
		gd["count"] = _i(gd.get("count", 0))
		groups.append(gd)
	a["groups"] = groups
	return a


static func _i(v: Variant) -> int:
	if v is float:
		return int(v as float)
	return v as int if v is int else 0


static func _vec(v: Variant) -> Vector3:
	if v is Vector3:
		return v as Vector3
	if v is Array and (v as Array).size() == 3:
		var a := v as Array
		return Vector3(float(a[0] as float), float(a[1] as float), float(a[2] as float))
	return Vector3.ZERO
