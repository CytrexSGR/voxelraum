class_name LiveBattle
extends Node
## Live resolution of an off-screen fight when the player is in the system (docs/plan-faction-sim.md decisions 7, 8
## and "Reputation from fighting").
##
## `begin` spawns the two sides of a `SimEvent`: attackers come through the gate that faces their staging system
## (groups `sim_stagger_s` apart) or, when the player arrives mid-fight, stand 600-900 m from the target station on
## the line to that gate, already engaged; defenders are the garrison (spawned near the stations) plus the defending
## faction's Traffic patrols, which are handed over from Traffic. Blueprints are built on worker threads, one heavy
## body per frame (like `SystemSpace`). At most `battle_live_max_ships` ships fly at once; the rest wait as reserve
## and enter one per `reinforce_s` through the gate. The fight ends when one side is gone (`finished`) or after
## `battle_live_max_s` (`finished` with "timeout": the leftovers are resolved off-screen from `result["survivors"]`).
## `hand_back` ends it early (the player leaves): it counts the survivors per side and class and despawns the ships.
##
## Teams: with `Teams` installed attackers and defenders carry their faction teams; before F4 installs the relation
## function attackers are team 1 and defenders team 0 (the two-team regime of today), and the station turrets of a
## fighting station take the defender team. Every battle ship fights on `pirate_dmg_scale` for its whole life.

## Result in `RaidSim.battle_result` format ("win" = the defence held) plus "live", "timeout", "survivors",
## "station_hp", "player_present", "player_kills".
signal finished(event_id: int, result: Dictionary)

## A ship below this hull fraction or without guns is lost when counted for the hand-back (decision 7).
const LOST_HULL := 0.65

var main: Main
## Blueprints on worker threads; tests without real time set this false.
var use_worker := true

var _ev: SimEvent = null
var _active := false
var _t := 0.0
var _elapsed0 := 0.0
var _units: Array[Dictionary] = []
var _station: NpcStation = null
var _stations: Array[NpcStation] = []
var _gate: Gate = null
var _att_team := Teams.PIRATES
var _def_team := Teams.PLAYER
var _att_faction := ""
var _def_faction := ""
var _att_total := 0
var _def_total := 0
var _next_enter := 0.0
var _player_kills := 0
var _player_present := false
var _gain: Dictionary = {}     # faction -> reputation gained this battle
var _loss: Dictionary = {}     # faction -> reputation lost to kills this battle
# Kept by `hand_back` so that leaving and returning to the SAME event neither resets the reputation caps nor
# flattens the stations' individual condition.
var _kept_id := 0
var _kept_gain: Dictionary = {}
var _kept_loss: Dictionary = {}
var _kept_hp: Array[float] = []
## Turrets firing when the fight began, the base of the hand-back's "turrets_share".
var _turrets_start := 0
## Shield points of the battle's stations when the fight began, the base of "shield_share".
var _shield_start := 0.0
var _rng := RandomNumberGenerator.new()
var _ended := false
var _adopt_t := 0.0


# --- queries ------------------------------------------------------------------------------

func is_active() -> bool:
	return _active


## -1 when idle.
func event_id() -> int:
	return _ev.id if _active and _ev != null else -1


## {"attacker", "defender", "att_alive", "att_total", "def_alive", "def_total", "reserve"}: alive counts include the
## ships still to enter (reserve and not yet built), `reserve` counts those of both sides.
func sides() -> Dictionary:
	if not _active:
		return {"attacker": "", "defender": "", "att_alive": 0, "att_total": 0, "def_alive": 0, "def_total": 0, "reserve": 0}
	var aa := 0
	var da := 0
	var res := 0
	for u in _units:
		var st := u["state"] as String
		if st == "dead" or st == "gone":
			continue
		if u["side"] == "attacker":
			aa += 1
		else:
			da += 1
		if st == "reserve" or st == "building":
			res += 1
	return {"attacker": _att_faction, "defender": _def_faction, "att_alive": aa, "att_total": _att_total,
		"def_alive": da, "def_total": _def_total, "reserve": res}


## "attacker" | "defender" | "".
func side_of(ship: Ship) -> String:
	for u in _units:
		if u["ship"] == ship and ship != null:
			return u["side"] as String
	return ""


## The ships of the battle that fly now.
func ships() -> Array[Ship]:
	var out: Array[Ship] = []
	for u in _units:
		var s := _live(u)
		if s != null and s.alive:
			out.append(s)
	return out


func station() -> NpcStation:
	return _station


## Seconds this battle has run on its own clock (0 while idle). `WorldDirector.guard_live` reads it (S3).
func age_s() -> float:
	return _t if _active else 0.0


## The unit dictionary of `ship` (tests), {} when it is not part of the battle.
func unit_of(ship: Ship) -> Dictionary:
	for u in _units:
		if u["ship"] == ship and ship != null:
			return u
	return {}


static func _live(u: Dictionary) -> Ship:
	var v: Variant = u.get("ship")
	if v == null or not is_instance_valid(v):
		return null
	return v as Ship


# --- begin ---------------------------------------------------------------------------------

## Starts the fight of `ev` in the current system. `survivors` is the `FactionSim` hand-over format
## ({"attackers", "defenders", "turrets_left", "shield", "station_hp", "elapsed"}); empty = a fresh fight (the force
## of the event against the garrison of the system). `arriving`: the attackers come through the gate now.
func begin(ev: SimEvent, survivors: Dictionary, arriving: bool) -> void:
	if _active:
		hand_back()
	if main == null or main.system == null or ev == null:
		return
	var space := main.system
	_ev = ev
	_t = 0.0
	_ended = false
	_units.clear()
	if ev.id != 0 and ev.id == _kept_id:
		_gain = _kept_gain.duplicate()
		_loss = _kept_loss.duplicate()
	else:
		_gain.clear()
		_loss.clear()
		_kept_hp.clear()
	_kept_id = 0
	_player_kills = 0
	_next_enter = 0.0
	_elapsed0 = survivors.get("elapsed", 0.0) as float
	_att_faction = ev.attacker
	_def_faction = "" if ev.defender == "player" else ev.defender
	_regime_teams()
	_rng.seed = Galaxy.mix(Galaxy.mix(ev.id, ev.target), 4242)
	_stations.clear()
	for st in space.npc_stations():
		if is_instance_valid(st) and st.kind != NpcStation.Kind.WRECK:
			_stations.append(st)
	_station = _pick_station(ev)
	_gate = _pick_gate(space, ev.from_system)
	var att: Dictionary = {}
	var def: Dictionary = {}
	if survivors.is_empty():
		att = ev.force
		var sim := main.state.sim if main.state != null else null
		if sim != null:
			def = sim.garrison_force(ev.target)
	else:
		att = survivors.get("attackers", {}) as Dictionary
		def = survivors.get("defenders", {}) as Dictionary
	_apply_station_state(survivors)
	var n_att := 0
	var t_group := 0.0
	var classes: Array = att.keys()
	classes.sort()
	for c: Variant in classes:
		var cnt := att[c] as int
		for i in cnt:
			var delay := t_group + float(i) * 0.6 if arriving else 0.0
			var au := _add_unit("attacker", str(c), _att_faction, delay, false)
			au["mid"] = not arriving
			n_att += 1
		t_group += Tuning.g().sim_stagger_s
	var n_def := 0
	# Patrols of the defender join as defenders (not counted into the hand-back: the sim never owned them).
	if main.traffic != null and _def_faction != "" and _def_faction != "pirates":
		for s in main.traffic.release_patrols(_def_faction):
			_adopt_patrol(s)
			n_def += 1
	classes = def.keys()
	classes.sort()
	for c: Variant in classes:
		for i in (def[c] as int):
			_add_unit("defender", str(c), _def_faction, 0.0, false)
			n_def += 1
	_att_total = n_att
	_def_total = n_def
	_player_present = main.player != null and is_instance_valid(main.player)
	_active = true
	_turrets_start = _turrets_online()
	_shield_start = _shields_up()
	for st in _stations:
		if _station_defends(st):
			st.set_defence_active(true, _def_team)
	if main.events != null:
		main.events.battle_started.emit(ev.id, ev.target, true)


func _regime_teams() -> void:
	if Teams.installed():
		_att_team = Teams.of_faction(_att_faction)
		_def_team = Teams.of_faction(_def_faction)
	else:
		_att_team = Teams.PIRATES
		_def_team = Teams.PLAYER


## The station the fight is about: the nest of a nest strike, else the first of OUTPOST, SHIPYARD, TRADE_POST.
func _pick_station(ev: SimEvent) -> NpcStation:
	var want: Array[int] = [NpcStation.Kind.OUTPOST, NpcStation.Kind.SHIPYARD, NpcStation.Kind.TRADE_POST, NpcStation.Kind.NEST]
	if ev.kind == SimEvent.Kind.NEST_STRIKE or ev.defender == "pirates":
		want = [NpcStation.Kind.NEST, NpcStation.Kind.OUTPOST, NpcStation.Kind.SHIPYARD, NpcStation.Kind.TRADE_POST]
	for k in want:
		var best: NpcStation = null
		for st in _stations:
			if st.kind == k and (best == null or st.station_id < best.station_id):
				best = st
		if best != null:
			return best
	return null


## Faction stations defend with their turrets; a nest's own turrets always run.
func _station_defends(st: NpcStation) -> bool:
	return st.kind != NpcStation.Kind.NEST and st.kind != NpcStation.Kind.WRECK and st.faction_id == _def_faction


func _pick_gate(space: SystemSpace, from_system: int) -> Gate:
	var first: Gate = null
	for g in space.gates():
		if not is_instance_valid(g):
			continue
		if first == null:
			first = g
		if g.to_system == from_system:
			return g
	return first


## Station condition and turrets of the hand-over: `station_hp` (the sim sends its standing share of turrets) sets every
## defending station's pool; `turrets_left`, a count of live turrets, caps them by lowering the pools further.
func _apply_station_state(survivors: Dictionary) -> void:
	if survivors.is_empty():
		return
	var hp := survivors.get("station_hp", -1.0) as float
	var defending: Array[NpcStation] = []
	for st in _stations:
		if _station_defends(st):
			defending.append(st)
	var per := _kept_hp.size() == defending.size() and not defending.is_empty()
	if per and hp >= 0.0:
		var mean := 0.0
		for v in _kept_hp:
			mean += v
		per = absf(mean / float(_kept_hp.size()) - hp) < 0.02
	for k in defending.size():
		if per:
			defending[k].set_condition(_kept_hp[k])
		elif hp >= 0.0:
			defending[k].set_condition(hp)
	var left := survivors.get("turrets_left", -1) as int
	if left < 0:
		return
	var total := 0
	for st in defending:
		total += st.turret_total()
	var online := 0
	for st in defending:
		online += st.turrets_online()
	var excess := online - left
	for i in range(defending.size() - 1, -1, -1):
		if excess <= 0:
			break
		var st := defending[i]
		var cut := mini(excess, st.turrets_online())
		st.set_condition(_condition_for(st, st.turrets_online() - cut))
		excess -= cut


## A pool value at which exactly `online` of the station's turrets still fire (see `NpcStation._online_turrets`).
static func _condition_for(st: NpcStation, online: int) -> float:
	var n := st.turret_total()
	if n == 0 or online >= n:
		return st.hp_pool
	if online <= 0:
		return 0.0
	var c := n - online + 1
	return minf(st.hp_pool, 1.0 - (float(c) - 0.5) / float(n))


func _add_unit(side: String, class_id: String, faction: String, delay: float, extra: bool) -> Dictionary:
	var u := {"side": side, "class": class_id, "faction": faction, "ship": null, "pilot": null,
		"state": "reserve", "extra": extra, "due": delay, "waited": false, "hit": false, "counted": false,
		"seed": Galaxy.mix(_ev.id * 977 + _units.size(), 600 + (1 if side == "attacker" else 2))}
	_units.append(u)
	return u


## A Traffic patrol of the defending faction joins as an `extra` defender.
func _adopt_patrol(s: Ship) -> void:
	var u := _add_unit("defender", s.class_id, s.faction_id, 0.0, true)
	u["ship"] = s
	u["state"] = "alive"
	# Already hit by the player: Traffic charged that hit before the hand-over, the battle must not charge it again.
	var pl: Node = main.player if main != null else null
	if pl != null and s.last_hit_by == pl:
		u["hit"] = true
	var p := s.get_node_or_null("NpcPilot") as NpcPilot
	u["pilot"] = p
	if p != null:
		p.join_battle(NpcPilot.Mode.DEFEND, _station)
	if _def_team != s.team and Teams.installed():
		s.team = _def_team
		var ts := s.get_node_or_null("TurretSystem") as TurretSystem
		if ts != null:
			ts.team = _def_team


## Patrols of the defender that Traffic spawned after the battle began join it too (once a second).
func _adopt_new_patrols(delta: float) -> void:
	_adopt_t -= delta
	if _adopt_t > 0.0:
		return
	_adopt_t = 1.0
	if main == null or main.traffic == null or _def_faction == "" or _def_faction == "pirates":
		return
	for s in main.traffic.release_patrols(_def_faction):
		_adopt_patrol(s)
		_def_total += 1


# --- per frame -----------------------------------------------------------------------------

func _physics_process(delta: float) -> void:
	if not _active:
		return
	var pt := PerfProbe.begin()
	_t += delta
	_adopt_new_patrols(delta)
	_start_builds()
	_spawn_ready()
	_update_units()
	_check_end()
	PerfProbe.add(PerfProbe.Slot.LIVEBATTLE, pt)


func _live_slots() -> int:
	var n := 0
	for u in _units:
		var st := u["state"] as String
		if st == "building" or (st == "alive" and not u["extra"]):
			n += 1
	return n


func _start_builds() -> void:
	var cap := Tuning.g().battle_live_max_ships
	var live := _live_slots()
	for u in _units:
		if u["state"] != "reserve" or (u["due"] as float) > _t:
			continue
		if live >= cap:
			u["waited"] = true
			continue
		if (u["waited"] as bool) and _t < _next_enter:
			continue
		if (u["waited"] as bool):
			_next_enter = _t + Tuning.g().reinforce_s
		_begin_build(u)
		live += 1


func _begin_build(u: Dictionary) -> void:
	u["state"] = "building"
	var cls := u["class"] as String
	var fac := u["faction"] as String
	var seed_value := u["seed"] as int
	if not use_worker:
		u["bp"] = Fleet.blueprint(cls, fac, seed_value)
		return
	Fleet.warm_up()
	var kit := Fleet.kit_of(fac, _att_team if (u["side"] as String) == "attacker" else _def_team)
	var layers := FactionKits.get_kit(kit).role_layer()
	var box := {}
	u["box"] = box
	u["task"] = WorkerThreadPool.add_task(func() -> void:
		var bp := Fleet.blueprint(cls, fac, seed_value)
		ShipPrep.hull(bp, kit, layers)
		box["bp"] = bp)


## Creates the bodies of finished blueprints: one heavy body (cruiser, capital) per frame, up to three light ones.
func _spawn_ready() -> void:
	var made := 0
	for u in _units:
		if u["state"] != "building":
			continue
		if u.has("task"):
			if not WorkerThreadPool.is_task_completed(u["task"] as int):
				continue
			WorkerThreadPool.wait_for_task_completion(u["task"] as int)
			u["bp"] = (u["box"] as Dictionary).get("bp", {}) as Dictionary
			u.erase("task")
			u.erase("box")
		var bp := u.get("bp", {}) as Dictionary
		if not ShipPrep.meshed(bp):
			break  # its meshes are made a few per step
		u.erase("bp")
		var heavy := (u["class"] as String) in SystemSpace.HEAVY_SHIP_CLASSES
		_spawn(u, bp)
		made += 1
		if heavy or made >= 3:
			break


func _spawn(u: Dictionary, bp: Dictionary) -> void:
	var space := main.system
	if bp.is_empty() or space == null or not is_instance_valid(space):
		u["state"] = "gone"
		return
	var attacker: bool = (u["side"] as String) == "attacker"
	var team := _att_team if attacker else _def_team
	var xf := _spawn_transform(u, attacker)
	var s := Fleet.spawn(space, bp, team, u["faction"] as String, xf)
	Fleet.make_room(s, space.ships())
	s.dmg_scale = Tuning.g().pirate_dmg_scale
	s.died.connect(main._on_ship_died.bind(s))
	s.mode_switch_started.connect(main._on_mode_switch.bind(s))
	main.track_lights(s)
	var pilot := NpcPilot.new()
	pilot.name = "NpcPilot"
	s.add_child(pilot)
	pilot.arrival_gate = _gate
	pilot.setup(s, NpcPilot.Mode.PATROL, space, u["seed"] as int)
	pilot.join_battle(NpcPilot.Mode.ASSAULT if attacker else NpcPilot.Mode.DEFEND, _station)
	pilot.player = main.player
	pilot.state = main.state
	u["ship"] = s
	u["pilot"] = pilot
	u["state"] = "alive"


func _spawn_transform(u: Dictionary, attacker: bool) -> Transform3D:
	var centre := _station.global_position if _station != null else Vector3.ZERO
	if attacker:
		var engaged_start := (u.get("mid", false) as bool) and not (u["waited"] as bool)
		if not engaged_start and _gate != null:
			var xf := _gate.exit_transform()
			xf.origin += xf.basis.x * _rng.randf_range(-30.0, 30.0) + xf.basis.y * _rng.randf_range(-12.0, 12.0)
			return xf
		var dir := Vector3.BACK
		if _gate != null:
			dir = (_gate.global_position - centre)
		dir = dir.normalized() if dir.length_squared() > 1e-6 else Vector3.BACK
		var side := dir.cross(Vector3.UP).normalized() if absf(dir.y) < 0.95 else Vector3.RIGHT
		var pos := centre + dir * _rng.randf_range(600.0, 900.0) + side * _rng.randf_range(-120.0, 120.0) \
			+ Vector3.UP * _rng.randf_range(-40.0, 40.0)
		return Transform3D(Basis.looking_at(centre - pos, Vector3.UP), pos)
	var a := _rng.randf() * TAU
	var r := _rng.randf_range(150.0, 400.0)
	var p := centre + Vector3(cos(a) * r, _rng.randf_range(-30.0, 30.0), sin(a) * r)
	var look := p - centre
	return Transform3D(Basis.looking_at(look if look.length_squared() > 1.0 else Vector3.FORWARD, Vector3.UP), p)


func _update_units() -> void:
	var player := main.player if main != null and is_instance_valid(main.player) else null
	for u in _units:
		var st := u["state"] as String
		if st != "alive":
			continue
		var s := _live(u)
		if s == null or not s.alive:
			_unit_died(u, s)
			continue
		if player != null and not (u["hit"] as bool) and s.last_hit_by == player:
			u["hit"] = true
			_first_hit(u, s)


## The first hit of the player on a ship that is not hostile to him costs `Traffic.REP_HIT` once (decision 8).
func _first_hit(u: Dictionary, s: Ship) -> void:
	var fid := u["faction"] as String
	if fid == "" or fid == "pirates" or main.state == null:
		return
	if Teams.hostile(s.team, main.player.team):
		return
	main.state.add_rep(fid, Traffic.REP_HIT)


func _unit_died(u: Dictionary, s: Ship) -> void:
	u["state"] = "dead"
	var killer: Node = s.last_hit_by if s != null and is_instance_valid(s.last_hit_by) else null
	if main != null:
		killer = Wingmen.credited(main, killer, main.player)   # a wingman's kill is the owner's (S14)
	if killer != null and main != null and killer == main.player:
		_player_kills += 1
		_kill_reputation(u["faction"] as String)


## Reputation of a kill by the player (section "Reputation from fighting").
func _kill_reputation(victim: String) -> void:
	var st := main.state
	if st == null or victim == "":
		return
	var t := Tuning.g()
	if victim != "pirates":
		var lost := _loss.get(victim, 0) as int
		var step := mini(-t.rep_kill_enemy, t.rep_battle_loss_cap - lost)
		if step > 0:
			_loss[victim] = lost + step
			st.add_rep(victim, -step)
	var friends: Array[String] = []
	var sim := st.sim
	for f in Factions.builders():
		if f.id == victim:
			continue
		if sim != null and sim.at_war(f.id, victim):
			friends.append(f.id)
	if _def_faction != "" and _def_faction != victim and not friends.has(_def_faction) and Factions.get_def(_def_faction) != null \
			and not Factions.get_def(_def_faction).hostile:
		friends.append(_def_faction)
	friends.sort()
	for f in friends:
		var got := _gain.get(f, 0) as int
		var step2 := mini(t.rep_kill_ally, t.rep_battle_cap - got)
		if step2 > 0:
			_gain[f] = got + step2
			st.add_rep(f, step2)


func _check_end() -> void:
	if _ended:
		return
	var att := 0
	var def := 0
	var att_pending := 0
	for u in _units:
		var st := u["state"] as String
		if st == "dead" or st == "gone":
			continue
		if u["side"] == "attacker":
			att += 1
			if st == "reserve" or st == "building":
				att_pending += 1
		else:
			def += 1
	var timeout := _t >= Tuning.g().battle_live_max_s
	# Standing station turrets are defenders too. Without any defence the attackers win once they are all in.
	var no_defence := def == 0 and _turrets_online() == 0
	if att == 0 or timeout or (no_defence and att_pending == 0 and _t >= 3.0):
		_ended = true
		_finish(timeout)


func _turrets_online() -> int:
	var n := 0
	for st in _stations:
		if not is_instance_valid(st):
			continue
		if _station_defends(st):
			n += st.turrets_online()
		elif st.kind == NpcStation.Kind.NEST and _def_faction == "pirates" and st.turrets != null:
			n += st.turrets.turret_count()
	return n


func _station_hp() -> float:
	var sum := 0.0
	var n := 0
	for st in _stations:
		if is_instance_valid(st) and _station_defends(st):
			sum += st.hp_pool
			n += 1
	return sum / float(n) if n > 0 else 1.0


# --- end -----------------------------------------------------------------------------------

func _count(side: String) -> Dictionary:
	var out: Dictionary = {}
	for u in _units:
		if u["side"] != side or (u["extra"] as bool):
			continue
		var st := u["state"] as String
		if st == "dead" or st == "gone":
			continue
		if st == "alive":
			var s := _live(u)
			if s == null or not s.alive or s.hull_fraction() < LOST_HULL or not Loadouts.can_hit_ships(s):
				continue
		out[u["class"]] = (out.get(u["class"], 0) as int) + 1
	return out


## Shield points the stations of the battle have now (the stations of `_turrets_online`).
func _shields_up() -> float:
	var n := 0.0
	for st in _stations:
		if is_instance_valid(st) and st.shield != null \
				and (_station_defends(st) or (st.kind == NpcStation.Kind.NEST and _def_faction == "pirates")):
			n += st.shield.value
	return n


func _survivors() -> Dictionary:
	var online := _turrets_online()
	var share := minf(float(online) / float(_turrets_start), 1.0) if _turrets_start > 0 else 1.0
	var shield := minf(_shields_up() / _shield_start, 1.0) if _shield_start > 0.0 else 1.0
	return {"attackers": _count("attacker"), "defenders": _count("defender"), "turrets_left": online,
		"turrets_share": share, "shield_share": shield, "station_hp": _station_hp(), "elapsed": _elapsed0 + _t}


## {"event": int, "survivors": Dictionary}; despawns the battle ships; {} when idle. The fight is not resolved: the
## sim continues it off-screen (`FactionSim.back_offscreen`).
func hand_back() -> Dictionary:
	if not _active:
		return {}
	var out := {"event": _ev.id, "survivors": _survivors()}
	_kept_id = _ev.id
	_kept_gain = _gain.duplicate()
	_kept_loss = _loss.duplicate()
	_kept_hp.clear()
	for st in _stations:
		if is_instance_valid(st) and _station_defends(st):
			_kept_hp.append(st.hp_pool)
	_teardown()
	return out


func _finish(timeout: bool) -> void:
	var surv := _survivors()
	var att_left := 0
	for c: Variant in (surv["attackers"] as Dictionary):
		att_left += (surv["attackers"] as Dictionary)[c] as int
	var def_alive := 0
	for u in _units:
		if u["side"] == "defender" and u["state"] == "alive":
			def_alive += 1
	var held := att_left == 0 if not timeout else _turrets_online() > 0 or def_alive > 0
	var lost_turrets := 0
	for st in _stations:
		if is_instance_valid(st) and _station_defends(st):
			lost_turrets += st.turret_total() - st.turrets_online()
	var res := {"win": held, "turrets_lost": lost_turrets, "pirates_left": att_left, "core_lost": false,
		"shield_left": 0.0, "seconds": _elapsed0 + _t, "loot_frac": 0.0, "blocks_stolen": 0,
		"attackers_left": surv["attackers"], "defenders_left": surv["defenders"],
		"turrets_left": surv["turrets_left"], "live": true, "timeout": timeout, "survivors": surv,
		"station_hp": surv["station_hp"], "player_present": _player_present, "player_kills": _player_kills}
	# Defender win with the player present and at least 10 % of the attackers' losses from him.
	if held and not timeout and _player_present and _def_faction != "" and main.state != null:
		var lost_att := _att_total - att_left
		if lost_att > 0 and float(_player_kills) >= 0.1 * float(lost_att) and Factions.get_def(_def_faction) != null \
				and not Factions.get_def(_def_faction).hostile:
			main.state.add_rep(_def_faction, Tuning.g().rep_defend_win)
	var id := _ev.id
	var tgt := _ev.target
	_teardown()
	if main.events != null:
		main.events.battle_ended.emit(id, tgt, res)
	finished.emit(id, res)


## Despawns the battle ships, gives the patrols back to Traffic and lets the stations rest.
func _teardown() -> void:
	for u in _units:
		var s := _live(u)
		if s == null:
			continue
		if u["extra"] as bool:
			if main.traffic != null:
				main.traffic.reclaim(s, u["hit"] as bool)
		else:
			if u.has("task"):
				WorkerThreadPool.wait_for_task_completion(u["task"] as int)
			s.queue_free()
	for u in _units:
		if u.has("task"):
			WorkerThreadPool.wait_for_task_completion(u["task"] as int)
	for st in _stations:
		if is_instance_valid(st):
			st.set_defence_active(false)
	_units.clear()
	_active = false
	_station = null
	_gate = null


func _exit_tree() -> void:
	for u in _units:
		if u.has("task"):
			WorkerThreadPool.wait_for_task_completion(u["task"] as int)


# --- missions (F4 calls) -------------------------------------------------------------------

## False while `spawn_escort` is a stub: no escort is offered, accepted ones are called off.
func can_escort() -> bool:
	return false


## Escort missions: the convoy and its ambushers. Stub for F4 (spawns nothing yet).
func spawn_escort(_mission: Dictionary) -> Array[Ship]:
	return [] as Array[Ship]


## Strike missions: class -> count kept present in the system (the garrison the sim keeps there plus extras).
func extra_garrison(_system_id: int) -> Dictionary:
	return {}
