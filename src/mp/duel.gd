class_name Duel
extends Node
## Two player sides in one game (tools/mp_host.gd --duel): each of two seats gets the same ship on a team of its own
## (`Teams.FIRST_SIDE`+), so guns, turrets, sensors and the attack order treat the other as an enemy. A round ends
## before anybody dies: a hull below `hull`, no weapon or no thruster left, or `round_s` over (the better hull wins).
## The guns fall silent at once, both seats get a "duel" event, and after `pause_s` both fly fresh ships from the
## start positions. Best of `rounds`. Orders only run while a round does. Who stays outside `arena_m` for `away_s` loses;
## no order flies a ship out, the duel brakes it first. A side whose seat is removed gives up the match.

signal round_started(info: Dictionary)
signal round_over(info: Dictionary)
signal match_over(info: Dictionary)

enum Phase { WAITING, FIGHT, PAUSE, DONE }

## `class`: ship class of both; `hull`: a hull below this loses; `ready_s`: round 1 starts this long after both seats
## are there even without "ready"; `gap_m`: distance at the start; `swap`: the first seat starts on the other side.
const DEFAULTS := {"class": "frigate", "hull": 1.0 / 3.0, "rounds": 3, "round_s": 240.0, "pause_s": 10.0,
	"ready_s": 90.0, "gap_m": 2500.0, "seed": 1, "swap": false,
	# Share of the game's own toughness: at 1.0 two frigates are still at 0.86 after ten minutes of fire, at 0.1
	# they are at 0.4 to 0.6 after four.
	"toughness": 0.1,
	# A ship that only runs can neither be caught nor hit (both boost alike): a round ran to a draw ten kilometres out.
	"arena_m": 5000.0, "away_s": 15.0}
const CENTRE := Vector3(0, 60, -150)
## What a duelling seat may order in a round, besides asking. The home station stands in the arena, so docking, repair
## or the shuttle would be a way out of the fight.
const FIGHT_COMMANDS: Array[String] = ["attack", "cancel_intent", "clear_rule", "fire_policy", "flee", "fly_to", "follow",
	"hold", "set_mode", "set_rule", "set_turret_mode"]
const PARKED_AT := Vector3(0, 6000, 0)
## Share of `arena_m` a ship is braked to stop at, and share of its braking counted on for that (turns, sideways speed).
const BRAKE_AT := 0.9
const BRAKE_RESERVE := 0.7
## The hit points of the cockpit cells in a duel, times this: one cell carries the whole ship (`VoxelBody.anchor`), and a
## single volley at a nose-on ship ended a round at 98 % hull.
const CORE_ARMOUR := 1000.0

var main: Main
var seat_ids := PackedStringArray()
var opts := {}
var phase := Phase.WAITING
var round_no := 0
var score: Array[int] = [0, 0]
## The ships of the two sides, null until the seat is there.
var ships: Array[Ship] = [null, null]

var _t := 0.0   # seconds in the current phase
var _away: Array[float] = [0.0, 0.0]
var _ready_seats := {}
var _gone := -1   # the side whose seat was removed during the match


## The duel of this game, null outside duel mode.
static func of(m: Main) -> Duel:
	return m.get_node_or_null("Duel") as Duel


static func start(m: Main, seats: PackedStringArray, o := {}) -> Duel:
	var d := Duel.new()
	d.name = "Duel"
	d.main = m
	d.seat_ids = seats
	d.opts = DEFAULTS.merged(o, true)
	d.process_physics_priority = -5   # after the autopilots and their fire policy, before the ships
	m.add_child(d)
	d._prepare()
	return d


## Every block that shoots at ships: without one of these a ship is disarmed (point defence does not count).
static func weapon_blocks() -> Array[int]:
	var ids: Array[int] = []
	for family: int in [Blocks.LASER, Blocks.TURRET, Blocks.CANNON_S, Blocks.MISSILE_S, Blocks.CANNON_M, Blocks.MISSILE_M,
			Blocks.FLAK_M, Blocks.LASER_L, Blocks.RAIL_L, Blocks.TORPEDO_L]:
		ids.append_array(Modules.family_ids(family))
	return ids


static func armed(s: Ship) -> bool:
	for id in weapon_blocks():
		if s.grid.count_of(id) > 0:
			return true
	return false


func state_of() -> Dictionary:
	return {"phase": (Phase.keys()[phase] as String).to_lower(), "round": round_no, "score": score.duplicate(), "t": _t}


## For a person looking on: "Round 2 of 3   Ada 87 % (1)   Bo 64 % (0)".
func score_line() -> String:
	var h := _hulls()
	var parts: Array[String] = ["Round %d of %d" % [maxi(round_no, 1), opts["rounds"] as int]]
	for side in 2:
		parts.append("%s %d %% (%d)" % [_name(side), roundi(h[side] * 100.0), score[side]])
	return "   ".join(parts)


## Raids, traffic, the living world and the station guns stay out; the owner's ship is put away.
func _prepare() -> void:
	main.raid.peaceful = true
	for n: Node in [main.raid, main.traffic, main.live, main.home_keeper, main.turrets]:
		if n != null:
			n.process_mode = Node.PROCESS_MODE_DISABLED
	if main.traffic != null:
		main.traffic.clear()
	if main.director != null:
		main.director.enabled = false
	var p := main.player
	p.freeze = true
	p.visible = false
	p.collision_layer = 0
	p.collision_mask = 0
	p.invulnerable = true
	p.global_position = PARKED_AT
	p.reset_physics_interpolation()
	var cmds := Commands.of(main)
	cmds.register("ready", {"level": "meta", "rate": "free", "summary": "Duel: say that you are ready for round 1.",
		"args": {}}, Callable(), _x_ready)
	cmds.add_gate("duel", _gate)
	main.seats.seat_removed.connect(_on_seat_removed)


func _x_ready(seat: PlayerSession, _args: Dictionary) -> CmdResult:
	if not seat_ids.has(seat.id):
		return CmdResult.fail("not_allowed", "You are not one of the two sides.")
	_ready_seats[seat.id] = true
	return CmdResult.success({"round": round_no})


## True while `seat_id` is one of a duel's two seats: its ship has no station to run to.
static func holds(m: Main, seat_id: String) -> bool:
	var d := m.get_node_or_null("Duel") as Duel
	return d != null and d.seat_ids.has(seat_id)


## True for a duel side near the arena's edge and headed further out (`heading`): going on would lose the round.
static func at_edge(m: Main, seat_id: String, pos: Vector3, heading: Vector3) -> bool:
	var d := m.get_node_or_null("Duel") as Duel
	return d != null and d.seat_ids.has(seat_id) and pos.distance_to(CENTRE) > 0.8 * (d.opts["arena_m"] as float) \
		and heading.dot(pos - CENTRE) > 0.0


## Outside a round a side may only look and talk, inside one also fight and fly.
func _gate(seat: PlayerSession, cmd: String, _args: Dictionary, _origin: String) -> CmdResult:
	if not seat_ids.has(seat.id):
		return null
	for row in Commands.of(main).catalog():
		if row["name"] == cmd and (row["level"] == "meta" or row["level"] == "query"):
			return null
	if phase != Phase.FIGHT:
		return CmdResult.fail("refused", "No round is running: wait for the round_start event.")
	if not FIGHT_COMMANDS.has(cmd):
		return CmdResult.fail("refused", "Not in a duel: your ship stays in the fight, only fighting and flying orders.")
	return null


func _physics_process(delta: float) -> void:
	_bind_seats()
	if phase != Phase.FIGHT:
		_silence()
	_t += delta
	match phase:
		Phase.WAITING:
			if not _seated(0) or not _seated(1):
				_t = 0.0
			elif _ready_seats.size() >= 2 or _t >= (opts["ready_s"] as float):
				_begin_round()
		Phase.FIGHT:
			_hold_in_arena()
			_watch_arena(delta)
			_judge()
		Phase.PAUSE:
			if _t >= (opts["pause_s"] as float):
				_respawn()
				_begin_round()


func _seated(side: int) -> bool:
	return ships[side] != null and main.seats.get_seat(seat_ids[side]) != null


## A removed seat (gone for longer than the port waits) gives up: nobody is left to fly the next round.
func _on_seat_removed(id: String) -> void:
	var side := seat_ids.find(id)
	if side < 0:
		return
	_ready_seats.erase(id)
	if phase == Phase.WAITING or phase == Phase.DONE:
		return
	_gone = side
	if phase == Phase.FIGHT:
		_end_round(1 - side, "gone")   # ends the match too
	else:
		_finish()


## A seat that is there gets its side's ship (spawned on first sight, the same one after a reconnect).
func _bind_seats() -> void:
	for side in 2:
		var seat := main.seats.get_seat(seat_ids[side])
		if seat == null or (seat.ship != null and seat.ship == ships[side]):
			continue
		var fresh := ships[side] == null
		if fresh:
			ships[side] = _spawn(side)
		main.seats.set_ship(seat.id, ships[side])
		if fresh and phase == Phase.WAITING:
			_tell(side, {"phase": "waiting", "text": "Duel, best of %d. Send the command ready; round 1 starts when both sides have."
				% (opts["rounds"] as int)})


func _start_point(side: int) -> Vector3:
	var half := (opts["gap_m"] as float) * 0.5
	return CENTRE + Vector3(-half if side == int(opts["swap"] as bool) else half, 0, 0)


func _spawn(side: int) -> Ship:
	var at := _start_point(side)
	var bp := Fleet.blueprint(opts["class"] as String, "shipwrights", opts["seed"] as int)
	var s := Fleet.spawn(main.system, bp, Teams.FIRST_SIDE + side, "",
		Transform3D(Basis.looking_at(_start_point(1 - side) - at, Vector3.UP), at))
	s.ejects = true   # disabled at the worst, never dead
	s.invulnerable = true
	s.toughness *= opts["toughness"] as float
	s.holds_together = true   # else fire around the cockpit cuts the whole ship off it in one tick
	var g := s.grid
	var i := g.cells.find(Blocks.CORE)
	while i >= 0:
		g.hp[i] *= CORE_ARMOUR
		i = g.cells.find(Blocks.CORE, i + 1)
	BuildMode.apply_style(s, main.state, "ship")
	main.track_lights(s)
	return s


func _respawn() -> void:
	for side in 2:
		var old := ships[side]
		ships[side] = _spawn(side)
		if main.seats.get_seat(seat_ids[side]) != null:
			main.seats.set_ship(seat_ids[side], ships[side])
		if old != null and is_instance_valid(old):
			old.collision_layer = 0
			old.collision_mask = 0
			old.queue_free()


func _begin_round() -> void:
	round_no += 1
	phase = Phase.FIGHT
	_t = 0.0
	_away = [0.0, 0.0]
	for side in 2:
		ships[side].invulnerable = false
		ships[side].turret_mode = TurretSystem.Mode.AUTO
	for side in 2:
		_tell(side, {"phase": "round_start", "round": round_no, "rounds": opts["rounds"], "score_you": score[side],
			"score_other": score[1 - side], "opponent": _name(1 - side), "opponent_id": NetIds.of(main).id_of(ships[1 - side]),
			"ship_class": opts["class"], "lose_below_hull": snappedf(opts["hull"] as float, 0.001), "round_seconds": opts["round_s"]})
	_announce("Round %d" % round_no if (opts["rounds"] as int) > 1 else "The match has started")
	round_started.emit({"round": round_no, "hulls": _hulls()})


## Why `s` is out of the round, "" while it is in.
func _out(s: Ship) -> String:
	if s.hull_fraction() < (opts["hull"] as float):
		return "hull"
	if s.n_thrusters == 0:
		return "immobile"
	if not armed(s):
		return "disarmed"
	return "" if s.alive else "core"


## A ship keeps its speed for kilometres (a frigate at boost speed needs six to stop), and attack or an ended order do
## not take it away: a side that flies out faster than it can stop before the edge brakes, whatever its order says.
## Runs after the autopilots, so this is the last word on the brake.
func _hold_in_arena() -> void:
	for s in ships:
		if s == null or not is_instance_valid(s):
			continue   # a match: the ship is lost and not yet back
		var out := s.global_position - CENTRE
		var d := out.length()
		if d < 1.0:
			continue
		var room := maxf((opts["arena_m"] as float) * BRAKE_AT - d, 0.0)
		if s.linear_velocity.dot(out / d) > sqrt(2.0 * Steer.decel(s) * BRAKE_RESERVE * room) + 1.0:
			s.cmd_brake = true


## Seconds each side has been outside the arena without coming back; a warning as it leaves.
func _watch_arena(delta: float) -> void:
	for side in 2:
		var d := ships[side].global_position.distance_to(CENTRE)
		if d <= (opts["arena_m"] as float):
			_away[side] = 0.0
			continue
		if _away[side] == 0.0:
			_tell(side, {"phase": "warning", "round": round_no, "distance_m": roundf(d), "arena_m": opts["arena_m"],
				"seconds_left": opts["away_s"], "text": "You left the arena: turn back or lose the round."})
		_away[side] += delta


func _judge() -> void:
	var why: Array[String] = [_out(ships[0]), _out(ships[1])]
	for side in 2:
		if why[side] == "" and _away[side] >= (opts["away_s"] as float):
			why[side] = "left"
	var h := _hulls()
	var better := -1 if absf(h[0] - h[1]) < 0.001 else (0 if h[0] > h[1] else 1)
	if why[0] != "" and why[1] != "":
		_end_round(better, why[0] if better == 1 else why[1])
	elif why[0] != "":
		_end_round(1, why[0])
	elif why[1] != "":
		_end_round(0, why[1])
	elif _t >= (opts["round_s"] as float):
		_end_round(better, "time")


## `winner`: side 0 or 1, -1 for a draw.
func _end_round(winner: int, reason: String) -> void:
	var seconds := snappedf(_t, 0.1)
	phase = Phase.PAUSE
	_t = 0.0
	var autos := Autopilots.of(main)
	for side in 2:
		ships[side].invulnerable = true
		autos.cancel(seat_ids[side], "The round is over.")
	_silence()
	if winner >= 0:
		score[winner] += 1
	var h := _hulls()
	for side in 2:
		_tell(side, {"phase": "round_over", "round": round_no, "winner": _name(winner), "you_won": winner == side,
			"reason": reason, "hull_you": snappedf(h[side], 0.001), "hull_other": snappedf(h[1 - side], 0.001),
			"score_you": score[side], "score_other": score[1 - side]})
	_announce("Round %d: %s (%s), %d:%d" % [round_no, _name(winner) + " wins" if winner >= 0 else "draw", reason, score[0], score[1]])
	round_over.emit({"round": round_no, "winner": seat_ids[winner] if winner >= 0 else "", "reason": reason, "seconds": seconds,
		"hulls": h, "score": score.duplicate()})
	var rounds := opts["rounds"] as int
	@warning_ignore("integer_division")
	var needed := rounds / 2 + 1
	if _gone >= 0 or maxi(score[0], score[1]) >= needed or round_no >= rounds:
		_finish()


func _finish() -> void:
	phase = Phase.DONE
	var winner := -1 if score[0] == score[1] else (0 if score[0] > score[1] else 1)
	if _gone >= 0:
		winner = 1 - _gone   # whatever the score: the other one gave up
	for side in 2:
		_tell(side, {"phase": "match_over", "winner": _name(winner), "you_won": winner == side, "score_you": score[side],
			"score_other": score[1 - side]})
	_announce("Match over: %s, %d:%d" % [_name(winner) + " wins" if winner >= 0 else "draw", score[0], score[1]])
	var info := {"winner": seat_ids[winner] if winner >= 0 else "", "score": score.duplicate(), "rounds": round_no}
	if _gone >= 0:
		info["gone"] = seat_ids[_gone]
	match_over.emit(info)


## Nothing fires and nothing already fired arrives.
func _silence() -> void:
	for s in ships:
		if s == null or not is_instance_valid(s):
			continue
		s.invulnerable = true
		s.cmd_fire = false
		s.cmd_fire_secondary = false
		s.turret_mode = TurretSystem.Mode.HOLD
		if s.weapons != null:
			s.weapons.cease()
	if Combat.current != null:
		Combat.current.clear_shots()


func _hulls() -> Array[float]:
	var out: Array[float] = []
	for s in ships:
		out.append(s.hull_fraction() if s != null and is_instance_valid(s) else 0.0)
	return out


func _name(side: int) -> String:
	if side < 0:
		return ""
	var seat := main.seats.get_seat(seat_ids[side])
	return Observer.clean(seat.display_name, 40) if seat != null else seat_ids[side]


func _tell(side: int, fields: Dictionary) -> void:
	var obs := Observer.of(main)
	if obs != null and main.seats.get_seat(seat_ids[side]) != null:
		obs.push_event(seat_ids[side], "duel", fields)


func _announce(text: String) -> void:
	if main.events != null:
		main.events.notify.emit(text, WorldEvents.Level.INFO, "")
