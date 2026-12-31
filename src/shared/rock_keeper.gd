class_name RockKeeper
extends Node
## The rocks of the lasting world (docs/plan-server.md, section 5): mined cells stay, an empty rock comes back, a
## drifted one returns, neighbours have a quota. A rock made new or put back is a new body through one function;
## `setup()` never runs again on a living one. It keeps the rocks the home system has when `setup` is called.

## A drifted rock jumped from `from` back to its place: whoever mirrors positions must not glide it there.
signal put_back(rock: VoxelBody, from: Vector3)

const RULES_PATH := "res://data/world/shared_rules.json"
const TICK_S := 1.0
## No rock is made over a hull: no ship within the rock's half size plus this (m).
const HULL_MARGIN_M := 20.0
## After this many times the regrow time a rock comes back although ships are within the clearance: the whole home
## field lies within 400 m of the station, so a player at home would otherwise stop it for good.
const PATIENCE := 2.0

var _main: Main
var _space: SystemSpace
var _rules := {"empty_below": 0.5, "regrow_s": 1200.0, "regrow_clear_m": 400.0, "drift_m": 600.0,
	"quota": 50.0, "quota_window_s": 200.0, "field_floor": 0.333}
var _store_full := 3000.0
## One per rock, at its index in `system.rocks`: {"body" (untyped, may be freed), "place", "fresh" (snapshot),
## "cells", "hp", "ore", "half" (m), "trimesh", "spin", "big", "empty_t" (-1 = not empty)}
var _slots: Array[Dictionary] = []
var _since := 0.0


## After `Main._build_asteroids`. `saved` = the last `to_dict`, `away_s` = real seconds since the save.
func setup(m: Main, saved: Array, away_s: float) -> void:
	_main = m
	_space = m.system
	_read_rules()
	_slots.clear()
	for v: Variant in _space.rocks:
		var b := v as VoxelBody
		_slots.append({"body": b, "place": b.position, "fresh": GridCodec.body_snapshot(b), "cells": b.grid.cells.duplicate(),
			"hp": b.grid.hp.duplicate(), "ore": _ore_in(b), "half": maxi(b.grid.sx, maxi(b.grid.sy, b.grid.sz)) * b.voxel_size * 0.5,
			"trimesh": b.use_trimesh, "spin": b.angular_velocity, "big": b == m.big_asteroid, "empty_t": -1.0})
	for v: Variant in saved:
		_restore(v as Dictionary, maxf(away_s, 0.0))
	# Nobody saw the world sleep: a rock due by now is there on entry; only a hull on its place delays it.
	for i in _slots.size():
		if (_slots[i]["empty_t"] as float) >= (_rules["regrow_s"] as float) and _is_free(i, false):
			_make_new(i)


func ore_left() -> float:
	var n := 0.0
	for i in _slots.size():
		if not _counts_empty(i):
			n += _ore_in(_body(i))
	return n


func ore_full() -> float:
	var n := 0.0
	for s in _slots:
		n += s["ore"] as float
	return n


## "" or why this realm may not mine now. He (a "human" realm) has no limit.
func refusal(r: Realm) -> String:
	if r.kind == "human":
		return ""
	var store: Dictionary = _main.station.storage if _main.station != null else {}
	if (store.get(Economy.STEEL, 0.0) as float) + 0.5 * (store.get(Economy.IRON_ORE, 0.0) as float) >= _store_full:
		return "The store is full: steel and waiting iron ore reach %d." % int(_store_full)
	if ore_left() < ore_full() * (_rules["field_floor"] as float):
		return "The field is below a third of its ore. It has to grow back first."
	if quota_left(r) <= 0.0:
		var wait := (r.quota.get("from", 0.0) as float) + (_rules["quota_window_s"] as float) - _main.state.world_time
		return "%d units mined, the next load in %d min." % [int(_rules["quota"] as float), ceili(wait / 60.0)]
	return ""


## Called by `SharedWorld` with the growth of a seat ship's `ore_taken`.
func note_mined(r: Realm, units: float) -> void:
	if r.kind == "human" or units <= 0.0:
		return
	var used := _used(r)
	if used <= 0.0:
		r.quota = {"from": _main.state.world_time, "units": units}
	else:
		r.quota["units"] = used + units


## What the realm may still mine in this window; -1 = no limit (him).
func quota_left(r: Realm) -> float:
	if r.kind == "human":
		return -1.0
	return maxf((_rules["quota"] as float) - _used(r), 0.0)


## Units mined in the running window; a window that is over, or a clock set back, counts as nothing.
func _used(r: Realm) -> float:
	var since := _main.state.world_time - (r.quota.get("from", -INF) as float)
	return 0.0 if since < 0.0 or since >= (_rules["quota_window_s"] as float) else r.quota.get("units", 0.0) as float


## One of the living rocks that hold ore, `pick` counting round them; null when none does.
func ore_rock(pick: int) -> VoxelBody:
	var rocks: Array[VoxelBody] = []
	for i in _slots.size():
		if not _counts_empty(i) and _ore_in(_body(i)) > 0.0:
			rocks.append(_body(i))
	return null if rocks.is_empty() else rocks[posmod(pick, rocks.size())]


## Advances the empty rocks by `seconds` and makes the due ones new. Nothing is made while home is away.
func tick(seconds: float) -> void:
	if not is_instance_valid(_space):
		return
	var regrow := _rules["regrow_s"] as float
	for i in _slots.size():
		var s := _slots[i]
		if not _counts_empty(i):
			s["empty_t"] = -1.0
			continue
		s["empty_t"] = maxf(s["empty_t"] as float, 0.0) + maxf(seconds, 0.0)
		var waited := s["empty_t"] as float
		if waited < regrow or not _space.is_inside_tree() or not _is_free(i, waited < regrow * PATIENCE):
			continue
		if _drifted(i):
			_put_back(i)
		else:
			_make_new(i)


## Changed rocks only: {"i", "empty_t", "body": GridCodec snapshot}; a rock mined to nothing has no "body".
func to_dict() -> Array:
	var out := []
	for i in _slots.size():
		var s := _slots[i]
		var b := _body(i)
		var empty_t := maxf(s["empty_t"] as float, 0.0) if _counts_empty(i) else -1.0
		if b == null:
			out.append({"i": i, "empty_t": empty_t})
		elif b.grid.cells != (s["cells"] as PackedByteArray) or b.grid.hp != (s["hp"] as PackedFloat32Array):
			out.append({"i": i, "empty_t": empty_t, "body": GridCodec.body_snapshot(b)})
	return out


func _physics_process(delta: float) -> void:
	_since += delta
	if _since >= TICK_S:
		tick(_since)
		_since = 0.0


func _read_rules() -> void:
	var v: Variant = JSON.parse_string(FileAccess.get_file_as_string(RULES_PATH))
	if not (v is Dictionary):
		push_warning("RockKeeper: %s not readable, built-in rules" % RULES_PATH)
		return
	var rocks: Dictionary = (v as Dictionary).get("rocks", {})
	for key: String in _rules:
		_rules[key] = float(rocks.get(key, _rules[key]) as float)
	var store: Dictionary = (v as Dictionary).get("store", {})
	_store_full = float(store.get("rest_at_steel", _store_full) as float)


## One saved row onto the freshly built field.
func _restore(row: Dictionary, away_s: float) -> void:
	var i := int(row.get("i", -1) as float)
	if i < 0 or i >= _slots.size():
		return
	var empty_t := float(row.get("empty_t", -1.0) as float)
	if row.has("body"):
		if not _new_body(i, row["body"] as Dictionary):
			push_warning("RockKeeper: saved rock %d is damaged, it starts new" % i)
			return
	else:
		var b := _body(i)
		if b != null:
			b.queue_free()
	_slots[i]["empty_t"] = empty_t + away_s if empty_t >= 0.0 else -1.0


## The one way a rock gets another body: a new node from a snapshot, in the old one's place in `system.rocks`.
func _new_body(i: int, snap: Dictionary) -> bool:
	var s := _slots[i]
	var fresh := VoxelBody.new()
	_space.add_child(fresh)
	if not GridCodec.apply_body(fresh, snap, s["trimesh"] as bool):
		fresh.queue_free()
		return false
	var old: Variant = s["body"]
	if is_instance_valid(old):
		(old as VoxelBody).queue_free()
	s["body"] = fresh
	_space.rocks[i] = fresh
	if s["big"] as bool:
		_main.big_asteroid = fresh
	return true


## Whole again from its seed, at its place.
func _make_new(i: int) -> void:
	var s := _slots[i]
	if not _new_body(i, s["fresh"] as Dictionary):
		return
	s["empty_t"] = -1.0
	var b := _body(i)
	if not (s["trimesh"] as bool):   # a loose rock stays put from now on, it keeps its slow turn
		b.linear_velocity = Vector3.ZERO
		b.angular_velocity = s["spin"] as Vector3


## A rock that drifted off returns: the only place where a rock jumps.
func _put_back(i: int) -> void:
	var from := _body(i).position
	_make_new(i)
	put_back.emit(_body(i), from)


## The living rock of slot `i`, null when it is gone.
func _body(i: int) -> VoxelBody:
	var v: Variant = _slots[i]["body"]
	if not is_instance_valid(v):
		return null
	var b := v as VoxelBody
	return null if b.is_queued_for_deletion() or b.grid == null or b.grid.count == 0 else b


static func _ore_in(b: VoxelBody) -> float:
	var n := 0
	if b != null:
		for id: int in Economy.ORE_ITEM:
			n += b.grid.count_of(id)
	return float(n)


func _drifted(i: int) -> bool:
	var b := _body(i)
	return b != null and b.position.distance_to(_slots[i]["place"] as Vector3) > (_rules["drift_m"] as float)


## Gone, mined below half of its ore, or drifted out of the field. The share must not be under `field_floor`: the
## neighbours stop at that floor, and with every rock half mined and none "empty" the field would never grow back.
func _counts_empty(i: int) -> bool:
	var b := _body(i)
	return b == null or _ore_in(b) < (_rules["empty_below"] as float) * (_slots[i]["ore"] as float) or _drifted(i)


## No hull on the rock's place (or where it drifted to); with `clear`, also none of the players' ships near.
func _is_free(i: int, clear: bool) -> bool:
	var spots: Array[Vector3] = [_slots[i]["place"] as Vector3]
	var b := _body(i)
	if b != null:
		spots.append(b.position)
	var near := (_slots[i]["half"] as float) + HULL_MARGIN_M
	var seen := _seat_ships()
	for ship: Ship in _space.ships() + seen:
		var at := _space.to_local(ship.global_position)
		var keep := maxf(near, _rules["regrow_clear_m"] as float) if clear and seen.has(ship) else near
		for spot in spots:
			if at.distance_to(spot) < keep:
				return false
	return true


## His ship and the seat ships in this system: the ones somebody looks out of.
func _seat_ships() -> Array[Ship]:
	var all: Array[Ship] = [_main.player]
	if _main.seats != null:
		all.append_array(_main.seats.seat_ships())
	var out: Array[Ship] = []
	for s in all:
		if is_instance_valid(s) and s.is_inside_tree() and _space.is_ancestor_of(s):
			out.append(s)
	return out
