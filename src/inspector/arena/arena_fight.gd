class_name ArenaFight
extends Node
## Live mode of the arena (docs/plan-day-inspector.md, decision 8): both sides flown by `NpcPilot` in battle mode, the way
## `LiveBattle` does it (`setup(PATROL, null, seed)`, then `join_battle`), with statistics sampled every physics tick.
##
## NOT bit-identical: NpcPilot jitters its scan and hostility timers by `get_instance_id() % 7` and `% 50`, and instance ids
## depend on earlier allocations. A rerun repeats the SETUP exactly (blueprints, transforms, teams, seed; see
## `setup_signature`), the fight itself varies a little. Nothing here claims identical outcomes.
##
## Driven by `_physics_process` only (pausable), so it follows the inspector's pause, speed and step.

signal built
signal finished(result: Dictionary)

const SPACING_MIN := 60.0
const SPACING_MAX := 120.0
const PLAYER_LABEL := "Your ship"

var setup := {}
var host: ArenaHost
var entries: Array[Dictionary] = []   # per ship, see `_add_entry`
var station: NpcStation
var team_a := 0
var team_b := 1
var tick := 0
var clock_s := 0.0
var limit_s := 300.0
var running := false
var done := false
## Set by `abort()`; a run that is still building then ends without spawning anything.
var cancelled := false
var result := {}
var damage := {"a": 0.0, "b": 0.0, "unknown": 0.0}
var deaths: Array[Dictionary] = []
var _signature := ""
var _by_id := {}   # instance id of a ship or the station -> side "a" / "b"
var _station_hp := 1.0
var _station_blocks := 0.0
var _kills_t := {"a": -1.0, "b": -1.0}   # time one side had killed the whole other side
var _mid := Vector3.ZERO


func _init() -> void:
	process_mode = Node.PROCESS_MODE_PAUSABLE
	process_physics_priority = 100   # after the ships of this tick, so a sample sees its end state
	set_physics_process(false)


## Builds the fight and runs it to the end. Returns the result (also in `result`).
func run(h: ArenaHost, s: Dictionary) -> Dictionary:
	host = h
	setup = s.duplicate(true)
	limit_s = setup.get("limit_s", ArenaSetup.LIMIT_DEFAULT) as float
	await h.fresh(setup.get("seed", 1) as int)
	if cancelled:
		done = true
		result = {"winner": "none", "end_s": 0.0, "end_tick": 0, "reason": "stopped", "deaths": [], "damage": {"a": 0.0, "b": 0.0, "unknown": 0.0},
				"survivors": {"a": 0, "b": 0}, "ttk": {"a": -1.0, "b": -1.0}, "seed": setup.get("seed", 1), "signature": "", "station_down": false}
		return result
	_spawn_all()
	running = true
	set_physics_process(true)
	built.emit.call_deferred()
	if done:
		return result
	return await finished


## Stops the run (the result says "stopped").
func abort() -> void:
	cancelled = true
	if running:
		_finish("stopped")


# --- building ---------------------------------------------------------------------------------------------

func _spawn_all() -> void:
	var seed_n := setup.get("seed", 1) as int
	var dist := clampf(setup.get("distance_m", ArenaSetup.DIST_DEFAULT) as float, ArenaSetup.DIST_MIN, ArenaSetup.DIST_MAX)
	var teams := ArenaSetup.teams(setup)
	team_a = teams.x
	team_b = teams.y
	var at := setup.get("at_station", "") as String
	var idx := 0
	var sig: Array[String] = ["seed=%d" % seed_n, "dist=%.2f" % dist, "at=%s" % at, "teams=%d,%d" % [team_a, team_b]]
	for k: String in ["a", "b"]:
		var sd := setup[k] as Dictionary
		var side_team := team_a if k == "a" else team_b
		var plan := _plan(sd)
		var bps: Array[Dictionary] = []
		for p in plan:
			var bp := Blueprints.player() if (p["player"] as bool) else Fleet.blueprint(p["class"] as String, p["faction"] as String, seed_n * 100 + idx + bps.size())
			bps.append(bp)
		var spacing := _spacing(bps)
		var per_class := {}
		var slot := 0
		for i in plan.size():
			var p := plan[i]
			var is_player := p["player"] as bool
			var xf := _slot_transform(k, slot, dist, spacing)
			var seed_value := seed_n * 100 + idx
			var fac := "" if is_player else (p["faction"] as String)
			var s := host.spawn_ship(bps[i], side_team, fac, xf)
			_arm(s, k, is_player, seed_value, at != "")
			var cls := PLAYER_LABEL if is_player else ArenaSetup.class_name_of(p["class"] as String)
			per_class[cls] = (per_class.get(cls, 0) as int) + 1
			var label := "%s %s" % [k.to_upper(), cls] if is_player else "%s %s %d" % [k.to_upper(), cls, per_class[cls] as int]
			_add_entry(s, k, label, is_player)
			sig.append("%s:%s:cells=%d:team=%d:%s" % [k, label, s.grid.count, side_team, _xf_text(xf)])
			slot += 1
			idx += 1
	if at != "":
		_spawn_station(at, dist, seed_n)
		sig.append("station=%s:%s" % [at, _xf_text(station.global_transform)])
	_signature = "|".join(PackedStringArray(sig))
	_mid = Vector3(0, 0, dist * 0.5)


## Ships of a side: the player's starter ship first, then `count` of the class.
func _plan(sd: Dictionary) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if sd.get("player_ship", false) as bool:
		out.append({"player": true, "class": "player", "faction": ""})
	for i in sd.get("count", 1) as int:
		out.append({"player": false, "class": sd["class"], "faction": sd["faction"]})
	return out


func _spacing(bps: Array[Dictionary]) -> float:
	var ext := 0.0
	for bp in bps:
		var g := bp["grid"] as VoxelGrid
		ext = maxf(ext, Vector3(g.sx, g.sy, g.sz).length() * 0.5 * (bp["voxel_size"] as float))
	return clampf(ext * 1.6 + 20.0, SPACING_MIN, SPACING_MAX)


## Small wedge: the leader in front, then pairs behind to both sides. A faces +Z around the origin, B faces A.
static func _slot_transform(side_id: String, slot: int, dist: float, spacing: float) -> Transform3D:
	var row := (slot + 1) / 2
	var sgn := 0.0 if slot == 0 else (1.0 if slot % 2 == 1 else -1.0)
	var x := sgn * float(row) * spacing
	var back := float(row) * spacing * 0.8
	if side_id == "a":
		return Transform3D(Basis(Vector3.UP, PI), Vector3(x, 0, -back))
	return Transform3D(Basis.IDENTITY, Vector3(x, 0, dist + back))


## Flies the ship like LiveBattle: an NpcPilot in PATROL, then join_battle.
func _arm(s: Ship, side_id: String, is_player: bool, seed_value: int, defend: bool) -> void:
	s.mode = Ship.Mode.COMBAT
	s.can_sleep = false
	var pilot := NpcPilot.new()
	pilot.name = "NpcPilot"
	s.add_child(pilot)
	pilot.setup(s, NpcPilot.Mode.PATROL, null, seed_value)
	var st: NpcStation = station if side_id == "b" else null
	if side_id == "b" and defend:
		pilot.join_battle(NpcPilot.Mode.DEFEND, st)
	else:
		pilot.join_battle(NpcPilot.Mode.ASSAULT, st)
	if is_player:
		# What test_balance_combat `_spawn` does for the starter ship: no class rows, no NPC scales. After join_battle,
		# which sets `dmg_scale = pirate_dmg_scale` on every ship.
		s.toughness = 1.0
		s.shield_scale = 1.0
		s.dmg_scale = 1.0
		if s.shield != null:
			s.shield.rescan()
	s.reset_physics_interpolation()


func _spawn_station(at: String, dist: float, seed_n: int) -> void:
	var kind := ArenaSetup.station_kind(at)
	var bfac := (setup["b"] as Dictionary)["faction"] as String
	var size := 0 if kind == NpcStation.Kind.NEST else 1
	var xf := Transform3D(Basis.IDENTITY, Vector3(0, 0, dist + 4000.0))
	station = host.spawn_station(kind, bfac, seed_n, size, xf)
	var ext := InspectorStage.extent(station)
	var pos := Vector3(0, 0, dist + ext + 160.0)
	station.global_transform = Transform3D(Basis.IDENTITY, pos)
	station.reset_physics_interpolation()
	station.team = team_b
	if station.turrets != null:
		station.set_defence_active(true, team_b)
		station.turrets.team = team_b
	_by_id[station.get_instance_id()] = "b"
	_station_hp = station.hp_pool
	_station_blocks = float(station.grid.count) if station.grid != null else 1.0
	# Pilots that joined before the station existed: give the stations to them now.
	for e in entries:
		var p := e["pilot"] as NpcPilot
		p.battle_station = station


func _add_entry(s: Ship, side_id: String, label: String, is_player: bool) -> void:
	var pilot := s.get_node("NpcPilot") as NpcPilot
	var cells := float(maxi(s.initial_count, 1))
	var cap := s.shield.capacity if s.shield != null else 0.0
	entries.append({"ship": s, "side": side_id, "label": label, "player": is_player, "pilot": pilot, "cells0": cells,
			"hull": cells * s.hull_fraction(), "shield": s.shield.value if s.shield != null else 0.0, "cap": cap,
			"alive": true, "t_death": -1.0, "by": "", "kills": 0, "dealt": 0.0})
	_by_id[s.get_instance_id()] = side_id


static func _xf_text(xf: Transform3D) -> String:
	var o := xf.origin
	var f := -xf.basis.z
	return "(%.2f,%.2f,%.2f)>(%.2f,%.2f,%.2f)" % [o.x, o.y, o.z, f.x, f.y, f.z]


## Blueprint cell counts, spawn transforms (rounded to 0.01 m), teams and seed of this setup as one string.
func setup_signature() -> String:
	return _signature


# --- sampling -----------------------------------------------------------------------------------------------

func _physics_process(delta: float) -> void:
	if not running:
		return
	tick += 1
	clock_s += delta
	for e in entries:
		_sample(e)
	_sample_station()
	if _check_end():
		return
	if clock_s >= limit_s:
		_finish("time out")


## Which side a damage source belongs to: a ship or the station of the fight, else by its team (split pieces), else "".
## `src` is untyped: a freed object does not pass into a typed parameter.
func _side_of_source(src: Variant) -> String:
	if not is_instance_valid(src):
		return ""
	var obj: Object = src
	var id := obj.get_instance_id()
	if _by_id.has(id):
		return _by_id[id] as String
	var t := Combat.team_of(obj)
	if t == team_a and t != team_b:
		return "a"
	if t == team_b and t != team_a:
		return "b"
	return ""


func _entry_of(src: Variant) -> Dictionary:
	if not is_instance_valid(src):
		return {}
	for e in entries:
		if e["ship"] == src:
			return e
	return {}


func _other(side_id: String) -> String:
	return "b" if side_id == "a" else "a"


func _sample(e: Dictionary) -> void:
	if not (e["alive"] as bool):
		return
	var s := e["ship"] as Ship
	if not is_instance_valid(s):
		e["alive"] = false
		return
	var side_id := e["side"] as String
	var cells := (e["cells0"] as float) * s.hull_fraction()
	var lost := (e["hull"] as float) - cells
	if lost > 0.0:
		var by := _side_of_source(s.last_hit_by)
		var key := by if (by != "" and by != side_id) else "unknown"
		damage[key] = (damage[key] as float) + lost
		var shooter := _entry_of(s.last_hit_by)
		if not shooter.is_empty():
			shooter["dealt"] = (shooter["dealt"] as float) + lost
	e["hull"] = cells
	if s.shield != null:
		var v := s.shield.value
		var drop := (e["shield"] as float) - v
		if drop > 0.0:
			# The bubble does not record who hit it: in a fight of two sides that is the other side.
			var o := _other(side_id)
			damage[o] = (damage[o] as float) + drop
		e["shield"] = v
		e["cap"] = s.shield.capacity
	if not s.alive:
		e["alive"] = false
		e["t_death"] = clock_s
		var killer := _side_of_source(s.last_hit_by)
		e["by"] = killer if killer != "" else "unknown"
		var shooter2 := _entry_of(s.last_hit_by)
		if not shooter2.is_empty() and (shooter2["side"] as String) != side_id:
			shooter2["kills"] = (shooter2["kills"] as int) + 1
		deaths.append({"ship": e["label"], "side": side_id, "t": clock_s, "by": e["by"]})


func _sample_station() -> void:
	if station == null or not is_instance_valid(station):
		return
	var hp := station.hp_pool
	var lost := (_station_hp - hp) * _station_blocks
	if lost > 0.0:
		damage["a"] = (damage["a"] as float) + lost
	_station_hp = hp


func alive_count(side_id: String) -> int:
	var n := 0
	for e in entries:
		if (e["side"] as String) == side_id and (e["alive"] as bool):
			n += 1
	return n


func total_count(side_id: String) -> int:
	var n := 0
	for e in entries:
		if (e["side"] as String) == side_id:
			n += 1
	return n


func station_standing() -> bool:
	return station != null and is_instance_valid(station) and station.hp_pool > 0.0


func _check_end() -> bool:
	var a_dead := alive_count("a") == 0
	var b_dead := alive_count("b") == 0 and not station_standing()
	if not a_dead and not b_dead:
		return false
	if a_dead and b_dead:
		_finish("wiped out", "draw")
	else:
		_finish("wiped out", "b" if a_dead else "a")
	return true


func _finish(reason: String, winner := "") -> void:
	if done:
		return
	done = true
	running = false
	set_physics_process(false)
	if winner == "":
		winner = "none"
	_kills_t = {"a": _wipe_time("b"), "b": _wipe_time("a")}
	result = {"winner": winner, "end_s": clock_s, "end_tick": tick, "reason": reason, "deaths": deaths.duplicate(true),
			"damage": {"a": damage["a"], "b": damage["b"], "unknown": damage["unknown"]},
			"survivors": {"a": alive_count("a"), "b": alive_count("b")},
			"ttk": {"a": _kills_t["a"], "b": _kills_t["b"]}, "seed": setup.get("seed", 1), "signature": _signature,
			"station_down": station != null and not station_standing()}
	finished.emit(result)


## Time the last ship of `side_id` died (the other side's time to kill it), -1 when one of them still lives.
func _wipe_time(side_id: String) -> float:
	var t := -1.0
	for e in entries:
		if (e["side"] as String) != side_id:
			continue
		if (e["alive"] as bool):
			return -1.0
		t = maxf(t, e["t_death"] as float)
	if station != null and side_id == "b" and station_standing():
		return -1.0
	return t


# --- readout -----------------------------------------------------------------------------------------------

## Numbers per side for the panel: {"a": {...}, "b": {...}, "clock"}.
func snapshot() -> Dictionary:
	var out := {"clock": clock_s, "tick": tick}
	for k: String in ["a", "b"]:
		var n := 0
		var alive := 0
		var hull_now := 0.0
		var hull0 := 0.0
		var sh := 0.0
		var cap := 0.0
		var kills := 0
		for e in entries:
			if (e["side"] as String) != k:
				continue
			n += 1
			kills += e["kills"] as int
			hull_now += e["hull"] as float
			hull0 += e["cells0"] as float
			if e["alive"] as bool:
				alive += 1
				sh += e["shield"] as float
				cap += e["cap"] as float
		var d := {"total": n, "alive": alive, "hull": hull_now / maxf(hull0, 1.0), "shield": sh / cap if cap > 0.0 else -1.0,
				"damage": damage[k], "kills": kills}
		if k == "b" and station != null:
			d["station"] = _station_hp if is_instance_valid(station) else 0.0
		out[k] = d
	return out


## Lines "A Corvette 2 -> B Frigate 1, 420 m" for every living ship with a target.
func target_lines() -> Array[String]:
	var out: Array[String] = []
	for e in entries:
		if not (e["alive"] as bool):
			continue
		var s := e["ship"] as Ship
		var p := e["pilot"] as NpcPilot
		if not is_instance_valid(s) or not is_instance_valid(p):
			continue
		var t := p.battle_target
		if t == null or not is_instance_valid(t):
			out.append("%s -> no target" % e["label"])
			continue
		out.append("%s -> %s, %d m" % [e["label"], _label_of(t), int(s.global_position.distance_to(t.global_position))])
	return out


func _label_of(b: VoxelBody) -> String:
	for e in entries:
		if e["ship"] == b:
			return e["label"] as String
	if b == station:
		return "B " + InspectorInfo.name_of(b)
	return InspectorInfo.name_of(b)


func entry_of_body(b: VoxelBody) -> Dictionary:
	return _entry_of(b)


func ships() -> Array[Ship]:
	var out: Array[Ship] = []
	for e in entries:
		var s := e["ship"] as Ship
		if is_instance_valid(s):
			out.append(s)
	return out


## Where the camera should look: the centroid of the living ships and the spread around it.
func focus_point() -> Dictionary:
	var sum := Vector3.ZERO
	var n := 0
	var pts: Array[Vector3] = []
	for e in entries:
		if not (e["alive"] as bool):
			continue
		var s := e["ship"] as Ship
		if is_instance_valid(s):
			pts.append(s.global_position)
			sum += s.global_position
			n += 1
	if n == 0:
		return {"at": _mid, "radius": 200.0}
	var c := sum / float(n)
	var r := 0.0
	for p in pts:
		r = maxf(r, p.distance_to(c))
	return {"at": c, "radius": r}
