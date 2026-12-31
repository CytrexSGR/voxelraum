class_name StationMatch
extends Duel
## The match, slice 1 "siege" (docs/plan-match.md): two sides, each with a station and a ship. A station with
## `core_lose` or fewer of its 27 core cells left loses; after `round_s` the side that lost fewer ships wins, then the
## one with more core, then the one with more station cells, else it is a draw. A lost ship comes back after `back_s`
## behind its own station. Nothing of this exists unless a host calls `begin`; the latch `begin` puts on `Main` is never
## removed.
## `Duel` gives the seats, the ships, the gate, the events and the winner; one round, no pauses.

signal base_hit(side: int, core_left: int)
signal ship_lost(side: int, back_in_s: float)

## Meta on `Main`: a match has run in this game, so it must never be saved.
const LATCH := &"match_latched"
## On top of `Duel.DEFAULTS`. `standoff_frac`: distance of the attack order to a base, share of the gun range;
## `ahead_m` / `behind_m`: first ship before its base, returning ship behind it and `above_m` higher (straight behind, its
## own station is in the way and the autopilot's obstacle ray does not get it around); `guns`: places for `cannon_m`
## instead of the base file (siege test). `toughness` 1.0: the siege was measured with the game's own ships; with the
## duel's tenth a frigate dies before it has hurt a core.
const MATCH_DEFAULTS := {"rounds": 1, "round_s": 600.0, "back_s": 30.0, "standoff_frac": 0.7, "core_lose": 13,
	"gap_m": 2500.0, "ahead_m": 300.0, "behind_m": 100.0, "above_m": 60.0, "toughness": 1.0}
## What the proof runs changed, over MATCH_DEFAULTS; docs/decisions.md has the numbers behind each change.
const RULES_FILE := "res://data/match/rules.json"
## With the owner as a side nobody waits longer than this for his "ready".
const HUMAN_READY_S := 10.0
const BASE_HIT_EVERY_S := 10.0
## A ship rammed into a base can interlock with its blocks, and then no thrust gets it out (0.1 m in a minute,
## measured). The cause is not proven; like the jump ring's guard this only frees the ship: one inside a base's
## sphere that is ordered away from it and has not moved `WEDGE_MOVE_M` in `WEDGE_S` is put `WEDGE_CLEAR_M` outside.
const WEDGE_S := 3.0
const WEDGE_MOVE_M := 3.0
const WEDGE_CLEAR_M := 20.0
## A push towards the base is no attempt to get away (cosine against the direction from the base to the ship).
const WEDGE_PUSH_COS := -0.3

var _bases: Array[Station] = [null, null]
## The owner's station: out of the tree while the match runs.
var _home: Station
## Seconds until a lost ship returns, below 0 while it flies.
var _back_in: Array[float] = [-1.0, -1.0]
## Ships lost so far, per side; the first thing that counts at the time limit.
var _lost: Array[int] = [0, 0]
## The lost ship of the seat "local": `Main.player` needs a ship until the next one is there.
var _wreck: Array[Ship] = [null, null]
var _behind: Array[bool] = [false, false]
var _cells_seen: Array[int] = [0, 0]
## How each side lost its last ship, `loss_of`.
var _loss: Array[Dictionary] = [{}, {}]
var _hit_quiet: Array[float] = [0.0, 0.0]
var _length := 0.0
var _wedge_at: Array[Vector3] = [Vector3.ZERO, Vector3.ZERO]
var _wedge_t: Array[float] = [0.0, 0.0]


## Runs after the helm and the autopilots have written their commands; the match itself runs before the helm.
class Late extends Node:
	var game: StationMatch

	func _physics_process(delta: float) -> void:
		game.after_helm(delta)


## The rules of a match before its launcher's own options.
static func rules() -> Dictionary:
	var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(RULES_FILE))
	if not d is Dictionary:
		push_error("StationMatch: cannot read " + RULES_FILE)
		return MATCH_DEFAULTS.duplicate()
	var r := MATCH_DEFAULTS.merged(d as Dictionary, true)
	r["core_lose"] = int(r["core_lose"] as float)   # JSON numbers are floats, the reports say whole cells
	return r


static func begin(m: Main, seats: PackedStringArray, o := {}) -> StationMatch:
	var d := StationMatch.new()
	d.name = "StationMatch"
	d.main = m
	d.seat_ids = seats
	d.opts = Duel.DEFAULTS.merged(rules(), true)
	if seats.has("local"):
		d.opts["ready_s"] = HUMAN_READY_S
	d.opts.merge(o, true)
	d.process_physics_priority = -5   # as the duel: after the autopilots, before the ships
	m.set_meta(LATCH, true)
	m.add_child(d)
	d._prepare()
	var late := Late.new()
	late.game = d
	late.process_physics_priority = 10   # the helm and the ships are at 0
	d.add_child(late)
	SideView.register(m)
	return d


## The running match, null when there is none.
static func of(m: Main) -> StationMatch:
	return m.get_node_or_null("StationMatch") as StationMatch if m != null else null


## 0 or 1, -1 for a stranger.
func side_of(seat_id: String) -> int:
	return seat_ids.find(seat_id)


func base_of(side: int) -> Station:
	return _bases[side] if side == 0 or side == 1 else null


func bases() -> Array[Station]:
	return _bases.duplicate()


func core_left(side: int) -> int:
	var b := base_of(side)
	return b.grid.count_of(Blocks.CORE) if b != null and is_instance_valid(b) else 0


## {"why": "hull" | "immobile" | "disarmed" | "core", "by": "ship" | "base" | "" (who hit it last, of the other side)}
## of the last ship `side` lost, {} before.
func loss_of(side: int) -> Dictionary:
	return _loss[side]


## {"t", "ends", "core": [a, b], "cells": [a, b], "hull": [a, b], "back_in": [a, b], "lost": [a, b]}
func facts() -> Dictionary:
	var hull := _hulls()
	return {"t": snappedf(_t if phase == Phase.FIGHT else _length, 0.1), "ends": opts["round_s"],
		"core": [core_left(0), core_left(1)], "cells": [_bases[0].grid.count, _bases[1].grid.count],
		"hull": [snappedf(hull[0], 0.001), snappedf(hull[1], 0.001)],
		"back_in": [snappedf(maxf(_back_in[0], 0.0), 0.1), snappedf(maxf(_back_in[1], 0.0), 0.1)],
		"lost": _lost.duplicate()}


func _prepare() -> void:
	super._prepare()
	_lock_ship_keys()
	_put_home_away()
	for side in 2:
		var bp := MatchBase.with_guns(opts["guns"] as Array) if opts.has("guns") else MatchBase.blueprint()
		var toward := _base_point(1 - side) - _base_point(side)
		# The dock side (local +x) faces the enemy on both sides: the two bases are mirror-equal targets.
		_bases[side] = MatchBase.spawn(main, side, bp, Transform3D(Basis(Vector3.UP, atan2(-toward.z, toward.x)),
			_base_point(side)))
		_cells_seen[side] = _bases[side].grid.count


## The keys that act on `Main.player`, which in a match is a match ship or the parked ship: holding the eject key
## launches the base shuttle and submits with origin "ui", which no gate sees, so the shuttle node stands still; there is
## no building in slice 1. Never undone: a match is left by loading or quitting only.
func _lock_ship_keys() -> void:
	if main.escape != null:
		main.escape.process_mode = Node.PROCESS_MODE_DISABLED
	if main.build != null:
		if main.build.active:
			main.build.leave()
		main.build.process_mode = Node.PROCESS_MODE_DISABLED


## The duel's gate, and no `eject` from any seat: a lost ship is replaced by the match.
func _gate(seat: PlayerSession, cmd: String, args: Dictionary, origin: String) -> CmdResult:
	if cmd == "eject":
		return CmdResult.fail("refused", "No base shuttle in a match: a lost ship is replaced.")
	var r := super._gate(seat, cmd, args, origin)
	return r if r == null else CmdResult.fail(r.code, r.reason.replace("in a duel", "in a match"))


## The last word on the ships' commands, each tick.
func after_helm(delta: float) -> void:
	var me := side_of("local")
	var mine := ships[me] if me >= 0 else null
	if phase == Phase.WAITING:
		# Agents get no orders before the round; the owner's thrust does nothing either.
		if mine != null and is_instance_valid(mine):
			mine.cmd_brake = true
	elif phase == Phase.FIGHT:
		# Again: the helm has written the owner's brake since the match did.
		_hold_in_arena()
		for side in 2:
			_free_wedged(side, delta)


## See `WEDGE_S`.
func _free_wedged(side: int, delta: float) -> void:
	var s := ships[side]
	if s == null or not is_instance_valid(s) or not s.alive or s.cmd_brake:
		_wedge_t[side] = 0.0
		return
	var c := s.cmd_thrust
	var want := s.global_transform.basis * Vector3(c.x, c.y, -c.z)
	for b in _bases:
		var reach := AutopilotCtx.radius_of(b) + AutopilotCtx.radius_of(s)
		var off := s.com_world() - b.com_world()
		if off.length() > reach or want.length() < 0.5 or want.normalized().dot(off.normalized()) < WEDGE_PUSH_COS:
			continue
		if s.global_position.distance_to(_wedge_at[side]) > WEDGE_MOVE_M:
			_wedge_at[side] = s.global_position
			_wedge_t[side] = 0.0
		_wedge_t[side] += delta
		if _wedge_t[side] >= WEDGE_S:
			_wedge_t[side] = 0.0
			s.global_position += off.normalized() * (reach - off.length() + WEDGE_CLEAR_M)
			s.linear_velocity = Vector3.ZERO
			s.angular_velocity = Vector3.ZERO
			s.reset_physics_interpolation()
			if side == side_of("local"):
				main.events.notify.emit("Freed from the station", WorldEvents.Level.WARN, "")
		return
	_wedge_t[side] = 0.0


## The duel's arena only brakes here (`_hold_in_arena`): no match rule takes a side out for leaving it.
func _watch_arena(_delta: float) -> void:
	pass


## As in a duel, the side of a removed seat gives up; the match ends by its own result, also while a ship is lost.
func _on_seat_removed(id: String) -> void:
	var side := side_of(id)
	if side < 0:
		return
	_ready_seats.erase(id)
	if phase == Phase.FIGHT:
		_over(1 - side, "gone")


## The owner's station leaves the tree (kept in memory, freed with the match).
func _put_home_away() -> void:
	var home := main.station
	if home == null or not is_instance_valid(home) or not home.is_inside_tree():
		return
	for b: Node in [home] + home.find_children("*", "VoxelBody", true, false):
		(b as VoxelBody).flush_meshing()
	if main.turrets != null and is_instance_valid(main.turrets):
		main.turrets.beams.clear()
	home.get_parent().remove_child(home)
	_home = home
	main.hud.station = null
	main.station_panel.station = null
	Seats.of(main).set_docked("local", "")


func _exit_tree() -> void:
	if _home != null and is_instance_valid(_home) and not _home.is_inside_tree():
		_home.queue_free()


func _base_point(side: int) -> Vector3:
	var half := (opts["gap_m"] as float) * 0.5
	return CENTRE + Vector3(-half if side == int(opts["swap"] as bool) else half, 0, 0)


## Before its own base at the start, behind and above it on the return.
func _start_point(side: int) -> Vector3:
	var toward := (_base_point(1 - side) - _base_point(side)).normalized()
	if _behind[side]:
		return _base_point(side) - toward * (opts["behind_m"] as float) + Vector3.UP * (opts["above_m"] as float)
	return _base_point(side) + toward * (opts["ahead_m"] as float)


func _bind_seats() -> void:
	for side in 2:
		if _back_in[side] >= 0.0:
			continue
		var seat := main.seats.get_seat(seat_ids[side])
		if seat == null or (seat.ship != null and seat.ship == ships[side]):
			continue
		var fresh := ships[side] == null
		if fresh:
			ships[side] = _spawn(side)
		_hand_over(side)
		if fresh and phase == Phase.WAITING:
			_tell(side, {"phase": "waiting", "text": "Match: send the command ready; it starts when both sides have."})


func _hand_over(side: int) -> void:
	var s := ships[side]
	main.seats.set_ship(seat_ids[side], s)
	var seat := main.seats.get_seat(seat_ids[side])
	if seat == null or not seat.is_local():
		return
	# `Main.set_player` wires the escape shuttle; in a match the lost ship is replaced by the match.
	for c: Dictionary in s.disabled.get_connections():
		var f := c["callable"] as Callable
		if f.get_method() == &"_on_player_disabled":
			s.disabled.disconnect(f)
	# A fleet ship brings its own turrets; unless `Main` knows them it adds a second set to the player's ship.
	main.player_turrets = s.get_node_or_null("TurretSystem") as TurretSystem


func _begin_round() -> void:
	super._begin_round()
	for side in 2:
		_tell(side, {"phase": "match_start", "base_id": NetIds.of(main).id_of(_bases[side]),
			"enemy_base_id": NetIds.of(main).id_of(_bases[1 - side]), "core_falls_at": opts["core_lose"]})


## Called each tick of the fight, `_t` already counted.
func _judge() -> void:
	var delta := get_physics_process_delta_time()
	for side in 2:
		_watch_base(side, delta)
	var lose := opts["core_lose"] as int
	var down: Array[bool] = [core_left(0) <= lose, core_left(1) <= lose]
	if down[0] and down[1]:
		_over(-1, "draw")
	elif down[0] or down[1]:
		_over(1 if down[0] else 0, "core")
	elif _t >= (opts["round_s"] as float):
		_time_up()
	else:
		for side in 2:
			_watch_ship(side, delta)


func _watch_base(side: int, delta: float) -> void:
	var b := _bases[side]
	# The body's anchor is one core cell; when that one is shot out, another takes over.
	if b.anchor >= 0 and b.grid.cells[b.anchor] == 0:
		b.anchor = b.grid.first_of(Blocks.CORE)
	_hit_quiet[side] = maxf(_hit_quiet[side] - delta, 0.0)
	var n := b.grid.count
	if n < _cells_seen[side]:
		base_hit.emit(side, core_left(side))
		if _hit_quiet[side] <= 0.0:
			_hit_quiet[side] = BASE_HIT_EVERY_S
			var obs := Observer.of(main)
			if obs != null:
				obs.push_event(seat_ids[side], "base_hit", {"core_left": core_left(side), "falls_at": opts["core_lose"]})
	_cells_seen[side] = n


## A frigate with its cannons shot off cannot hurt a base, yet its turrets and missiles kept it "armed": it hung
## there for the rest of the match (measured: 70 matches, all 600 s, no core touched).
func _out(s: Ship) -> String:
	var why := super(s)
	if why != "":
		return why
	for family: int in [Blocks.CANNON_S, Blocks.CANNON_M]:
		for id in Modules.family_ids(family):
			if s.grid.count_of(id) > 0:
				return ""
	return "disarmed"


func _watch_ship(side: int, delta: float) -> void:
	if _back_in[side] >= 0.0:
		_back_in[side] -= delta
		if _back_in[side] <= 0.0:
			_return_ship(side)
		return
	if ships[side] == null:
		return
	var why := _out(ships[side]) if is_instance_valid(ships[side]) else "hull"
	if why != "":
		_lose_ship(side, why)


func _lose_ship(side: int, why: String) -> void:
	var s := ships[side]
	var back := opts["back_s"] as float
	_back_in[side] = back
	_lost[side] += 1
	ships[side] = null
	Autopilots.of(main).cancel(seat_ids[side], "Your ship is lost.")
	_loss[side] = {"why": why, "by": ""}
	if is_instance_valid(s):
		if is_instance_valid(s.last_hit_by):
			_loss[side]["by"] = "base" if s.last_hit_by == _bases[1 - side] else ("ship" if s.last_hit_by is Ship else "")
		s.invulnerable = true
		s.cmd_fire = false
		s.cmd_fire_secondary = false
		s.turret_mode = TurretSystem.Mode.HOLD
		if s.weapons != null:
			s.weapons.cease()
		s.alive = false
		s.freeze = true
		s.visible = false
		s.collision_layer = 0
		s.collision_mask = 0
		var seat := main.seats.get_seat(seat_ids[side])
		if seat != null and seat.is_local():
			s.global_position = PARKED_AT
			s.reset_physics_interpolation()
			_wreck[side] = s
		else:
			main.seats.set_ship(seat_ids[side], null)
			s.queue_free()
	for to in 2:
		_tell(to, {"phase": "ship_lost", "yours": to == side, "reason": why, "back_in_s": back})
	_announce("%s lost the ship (%s)" % [_name(side), why])
	ship_lost.emit(side, back)


## The duel's frigate, ready to fight: in mining mode its cannons are silent and LMB does nothing.
func _spawn(side: int) -> Ship:
	var s := super._spawn(side)
	s.mode = Ship.Mode.COMBAT
	return s


func _return_ship(side: int) -> void:
	_back_in[side] = -1.0
	_behind[side] = true
	var s := _spawn(side)
	_behind[side] = false
	s.invulnerable = false
	s.turret_mode = TurretSystem.Mode.AUTO
	ships[side] = s
	if main.seats.get_seat(seat_ids[side]) != null:
		_hand_over(side)
	if _wreck[side] != null and is_instance_valid(_wreck[side]):
		_wreck[side].queue_free()
	_wreck[side] = null
	_tell(side, {"phase": "ship_returned", "ship_id": NetIds.of(main).id_of(s)})


## A siege that did not break the core: whoever paid more ships for it loses. Without this a defender who never leaves
## home loses to one scratch on his core (docs/plan-match.md, step 0).
func _time_up() -> void:
	var winner := -1
	# Pairs [side 0, side 1], higher is better, the first that differs decides.
	for score_of: Array in [[-_lost[0], -_lost[1]], [core_left(0), core_left(1)],
			[_bases[0].grid.count, _bases[1].grid.count]]:
		if score_of[0] != score_of[1]:
			winner = 0 if (score_of[0] as int) > (score_of[1] as int) else 1
			break
	_over(winner, "time" if winner >= 0 else "draw")


## `winner`: side 0 or 1, -1 for a draw. `reason`: "core" | "time" | "draw" | "gone".
func _over(winner: int, reason: String) -> void:
	_length = _t
	phase = Phase.DONE
	_t = 0.0
	var autos := Autopilots.of(main)
	for side in 2:
		autos.cancel(seat_ids[side], "The match is over.")
		var ts := _bases[side].get_node_or_null("TurretSystem") as TurretSystem
		if ts != null:
			ts.mode = TurretSystem.Mode.HOLD
	_silence()
	if winner >= 0:
		score[winner] += 1
	for side in 2:
		_tell(side, {"phase": "match_over", "winner": _name(winner), "you_won": winner == side, "reason": reason,
			"core_you": core_left(side), "core_other": core_left(1 - side), "lost_you": _lost[side],
			"lost_other": _lost[1 - side]})
	var who := "draw"
	if winner >= 0:
		var seat := main.seats.get_seat(seat_ids[winner])
		who = "you win" if seat != null and seat.is_local() else _name(winner) + " wins"
	_announce("Match over: %s (%s)" % [who, reason])
	match_over.emit({"winner": seat_ids[winner] if winner >= 0 else "", "score": score.duplicate(), "rounds": 1,
		"reason": reason, "seconds": snappedf(_length, 0.1), "lost": _lost.duplicate()})
