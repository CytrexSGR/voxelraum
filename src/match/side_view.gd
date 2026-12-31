class_name SideView
extends RefCounted
## What one side of a match sees: the command `report` (docs/plan-match.md, lane C). A side sees what its ship and its
## base see; the last sight of the enemy ship stays, with its age, for `KEPT_S`. The enemy base's place is always known.
## Built on request, at most once a second and side.

const REBUILD_TICKS := 60
const LOOK_TICKS := 10
const KEPT_S := 120.0


## Called by `StationMatch.begin`: registers the query command `report`.
static func register(m: Main) -> void:
	var game := StationMatch.of(m)
	var watch := Watch.new()
	watch.name = "SideView"
	watch.game = game
	game.add_child(watch)
	Commands.of(m).register("report", {"level": "query",
		"summary": "Match: the clock, both bases, ships lost, your ship, the enemy as your side sees it.", "args": {}},
		Callable(), watch.x_report)


## False only for a side of a match that does not see the other side's ship `target`: its orders may not home on it.
static func in_sight(m: Main, seat_id: String, target: Ship) -> bool:
	var game := StationMatch.of(m)
	var watch := game.get_node_or_null("SideView") as Watch if game != null else null
	if watch == null:
		return true
	var side := game.side_of(seat_id)
	return side < 0 or target != game.ships[1 - side] or watch.sees(side, target)


class Watch:
	extends Node
	var game: StationMatch
	## Longest time one report took to build, in microseconds (the host reports it).
	var build_us_max := 0
	var _seen: Array[Dictionary] = [{}, {}]   # side -> last sight of the other side's ship
	var _core: Array[int] = [0, 0]   # side -> the other base's core as last seen
	var _core_t: Array[float] = [0.0, 0.0]
	var _cells_start: Array[int] = [1, 1]
	var _hit_t: Array[float] = [-1.0, -1.0]
	var _over := {}
	var _made: Array[Dictionary] = [{}, {}]
	var _made_tick: Array[int] = [0, 0]
	var _tick := 0

	func _ready() -> void:
		process_physics_priority = -4   # after the match judged this tick
		for side in 2:
			_cells_start[side] = maxi(game.base_of(side).grid.count, 1)
			_core[side] = game.core_left(1 - side)
		game.base_hit.connect(func(side: int, _left: int) -> void: _hit_t[side] = _now())
		game.match_over.connect(func(info: Dictionary) -> void:
			_over = info
			_made = [{}, {}])

	func _physics_process(_delta: float) -> void:
		_tick += 1
		if _tick % LOOK_TICKS == 0:
			_look()

	func x_report(seat: PlayerSession, _args: Dictionary) -> CmdResult:
		var side := game.side_of(seat.id)
		if side < 0:
			return CmdResult.fail("not_allowed", "You are not one of the two sides.")
		var made := _made[side]
		if made.is_empty() or _tick - _made_tick[side] >= REBUILD_TICKS or made["phase"] != _phase():
			var from := Time.get_ticks_usec()
			_look()
			made = _report(side)
			_made[side] = made
			_made_tick[side] = _tick
			build_us_max = maxi(build_us_max, Time.get_ticks_usec() - from)
		return CmdResult.success(made.duplicate(true))

	func _now() -> float:
		return game.facts()["t"] as float

	func _phase() -> String:
		match game.phase:
			Duel.Phase.FIGHT:
				return "fight"
			Duel.Phase.DONE:
				return "over"
		return "waiting"

	## The other base's core as `side` saw it last.
	func core_seen(side: int) -> int:
		return _core[side]

	## The side's ship, null while it is lost or not there yet.
	func _ship(side: int) -> Ship:
		var s := game.ships[side]
		return s if s != null and is_instance_valid(s) else null

	func sees(side: int, body: VoxelBody) -> bool:
		var s := _ship(side)
		if s != null and Sensors.can_see(s, body):
			return true
		var b := game.base_of(side)
		return Sensors.pos_of(b).distance_to(Sensors.pos_of(body)) <= Sensors.range_of(b)

	func _look() -> void:
		var now := _now()
		for side in 2:
			var foe := _ship(1 - side)
			if foe == null or (not _seen[side].is_empty() and now - (_seen[side]["t"] as float) > KEPT_S):
				_seen[side] = {}
			if foe != null and sees(side, foe):
				_seen[side] = {"id": NetIds.of(game.main).id_of(foe), "hull": snappedf(foe.hull_fraction(), 0.001),
					"at": foe.global_position, "t": now, "guns": _gun_ranges(foe)}
			if sees(side, game.base_of(1 - side)):
				_core[side] = game.core_left(1 - side)
				_core_t[side] = now

	func _report(side: int) -> Dictionary:
		var f := game.facts()
		var other := 1 - side
		var now := f["t"] as float
		var base := game.base_of(side)
		var their := game.base_of(other)
		var ids := NetIds.of(game.main)
		var lost := f["lost"] as Array
		var back := f["back_in"] as Array
		var base_row := {"id": ids.id_of(base), "core": game.core_left(side), "falls_at": game.opts["core_lose"],
			"hull": snappedf(float(base.grid.count) / float(_cells_start[side]), 0.001), "pos": _xyz(Sensors.pos_of(base)),
			"hit_s_ago": null}
		if _hit_t[side] >= 0.0:
			base_row["hit_s_ago"] = snappedf(maxf(now - _hit_t[side], 0.0), 0.1)
		var enemy := {"lost": lost[other], "ship": null}
		var out := {"t": now, "ends": f["ends"], "phase": _phase(), "you": {"side": side, "lost": lost[side]}, "ship": null,
			"base": base_row, "enemy": enemy, "enemy_base": {"id": ids.id_of(their), "core": _core[side],
			"seen_s_ago": snappedf(maxf(now - _core_t[side], 0.0), 0.1), "pos": _xyz(Sensors.pos_of(their))}}
		var s := _ship(side)
		if s != null:
			out["ship"] = _own_ship(side, s)
		elif (back[side] as float) > 0.0:
			out["ship"] = {"back_in_s": back[side]}
		if (back[other] as float) > 0.0:
			enemy["back_in_s"] = back[other]
		if not _seen[side].is_empty():
			var at := _seen[side]["at"] as Vector3
			var row := {"id": _seen[side]["id"], "hull": _seen[side]["hull"], "pos": _xyz(at),
				"age_s": snappedf(now - (_seen[side]["t"] as float), 0.1), "to_base_m": roundi(Sensors.pos_of(base).distance_to(at))}
			if s != null:
				row["dist_m"] = roundi(s.global_position.distance_to(at))
			enemy["ship"] = row
		if not _over.is_empty():
			var winner := _over["winner"] as String
			out["over"] = {"you_won": winner == game.seat_ids[side], "draw": winner == "", "reason": _over["reason"]}
		return out

	func _own_ship(side: int, s: Ship) -> Dictionary:
		var seat_id := game.seat_ids[side]
		var autos := Autopilots.of(game.main)
		var order: Variant = null
		var it := autos.current(seat_id)
		if it != null:
			var row := {"name": it.name, "state": it.phase}
			if it.name == "attack":
				row["target"] = it.args.get("body", 0)
			if it.args.has("pos"):
				row["to"] = _xyz(AutopilotCtx.vec(it.args["pos"]))
			order = row
		var pos := s.global_position
		var home := game.base_of(side)
		var out := {"id": NetIds.of(game.main).id_of(s), "hull": snappedf(s.hull_fraction(), 0.001), "pos": _xyz(pos),
			"order": order, "fire": autos.fire_policy_of(seat_id), "enemy_guns": _enemy_guns(side, pos),
			"own_base_m": roundi(Sensors.pos_of(home).distance_to(pos)), "own_base_guns_here": _base_guns(home, pos)}
		var shield := s.get_node_or_null("ShieldSystem") as ShieldSystem
		if shield != null and shield.capacity > 0.0:
			out["shield"] = snappedf(shield.fraction(), 0.01)
		var goal: Variant = null
		if it != null and it.args.has("pos"):
			goal = AutopilotCtx.vec(it.args["pos"])
		elif it != null:
			goal = it.scratch.get("goal", null)
		if goal != null:
			out["goal"] = {"pos": _xyz(goal as Vector3), "enemy_guns": _enemy_guns(side, goal as Vector3)}
		return out

	## Enemy guns whose range covers `at`: the other base's turrets, and the enemy ship where the side saw it last
	## (null: never seen). Range only, neither aim nor arc.
	func _enemy_guns(side: int, at: Vector3) -> Dictionary:
		var ship: Variant = null
		if game.ships[1 - side] == null:
			ship = 0
		elif not _seen[side].is_empty():
			var d := (_seen[side]["at"] as Vector3).distance_to(at)
			ship = 0
			for r: float in _seen[side]["guns"] as Array[float]:
				if d <= r:
					ship = (ship as int) + 1
		return {"ship": ship, "base": _base_guns(game.base_of(1 - side), at)}

	static func _base_guns(b: Station, at: Vector3) -> int:
		var n := 0
		var ts := b.get_node_or_null("TurretSystem") as TurretSystem
		if ts != null:
			for k in ts.turret_count():
				var def := ts.def_of(k)
				if def != null and ts.muzzle_world(k).distance_to(at) <= Weapons.stat(def, "range_m", b.faction):
					n += 1
		return n

	## One range per gun of `s`: its forward guns and its turrets.
	static func _gun_ranges(s: Ship) -> Array[float]:
		var out: Array[float] = []
		if s.weapons != null:
			for g in s.weapons.groups():
				if (g["group"] as int) == 1:
					for i in g["count"] as int:
						out.append(FirePolicy.weapon_range(s))
		var ts := s.get_node_or_null("TurretSystem") as TurretSystem
		if ts != null:
			for k in ts.turret_count():
				var def := ts.def_of(k)
				if def != null:
					out.append(Weapons.stat(def, "range_m", s.faction))
		return out

	static func _xyz(v: Vector3) -> Array[int]:
		return [roundi(v.x), roundi(v.y), roundi(v.z)]
