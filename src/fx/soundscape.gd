class_name Soundscape
extends Node
## What sounds around him (docs/plan-sound.md, S1): the engines of the nearest ships and the hum of the nearest
## station. The list is read 4 times a second; levels and positions follow every frame.

const SHIP_VOICES := 4
## A ship keeps its player while it is among this many nearest.
const KEEP := 6
const SHIP_RANGE := 500.0
const THRUST_MIN := 0.05
## Metres from the hull within which a station is heard.
const STATION_RANGE := 700.0
const LIST_S := 0.25
const SHIP_DB := -8.0
const STATION_DB := -12.0
## Engine pitch by ship class.
const CLASS_PITCH: Dictionary = {"fighter": 1.25, "corvette": 1.12, "frigate": 1.0, "cruiser": 0.8, "capital": 0.6}

var _sfx: Sfx
var _players: Array[AudioStreamPlayer3D] = []
## Per player the ship it follows, or null.
var _held: Array = []
var _level: Array[float] = []
var _station: AudioStreamPlayer3D
var _station_on := false
var _station_level := 0.0
var _wait := 0.0


func setup(sfx: Sfx) -> void:
	_sfx = sfx
	for i in SHIP_VOICES:
		_players.append(_voice("ship_loop", 30.0, SHIP_RANGE + 100.0))
		_held.append(null)
		_level.append(0.0)
	_station = _voice("station_loop", 80.0, STATION_RANGE)


static func pitch_of(ship: Ship) -> float:
	var def := ShipClasses.classify(ship.length_m())
	return CLASS_PITCH.get(def.id, 1.0) as float if def != null else 1.0


## The radius of a hull for hearing it: `share` of the grid's diagonal (a landmark: half).
static func hull_radius(body: VoxelBody, share: float) -> float:
	if body.grid == null:
		return 0.0
	return Vector3(body.grid.sx, body.grid.sy, body.grid.sz).length() * share * body.voxel_size


## True when the next `update` reads the list (the caller only has to build `stations` then).
func due(delta: float) -> bool:
	return _wait <= delta


## The ships that hold a player now.
func heard() -> Array[Ship]:
	var out: Array[Ship] = []
	for i in _held.size():
		if is_instance_valid(_held[i]):
			out.append(_held[i] as Ship)
	return out


func player_of(ship: Ship) -> AudioStreamPlayer3D:
	var i := _held.find(ship)
	return _players[i] if i >= 0 else null


func station_player() -> AudioStreamPlayer3D:
	return _station


## `stations`: {"pos": Vector3, "radius": float} of every station that is there.
func update(delta: float, ears: Vector3, own: Ship, ships: Array[Ship], stations: Array[Dictionary]) -> void:
	_wait -= delta
	if _wait <= 0.0:
		_wait = LIST_S
		_read_ships(ears, own, ships)
		_read_station(ears, stations)
	for i in _players.size():
		var p := _players[i]
		var target := 0.0
		if is_instance_valid(_held[i]):
			var s := _held[i] as Ship
			if s.alive and s.is_inside_tree():
				p.global_position = s.global_position
				target = 0.35 + 0.65 * clampf(s.thrust_level, 0.0, 1.0)
		_level[i] = move_toward(_level[i], target, delta * 4.0)
		_sound(p, _level[i], SHIP_DB)
	_station_level = move_toward(_station_level, 1.0 if _station_on else 0.0, delta * 0.7)
	_sound(_station, _station_level, STATION_DB)


func _voice(loop_name: String, unit: float, reach: float) -> AudioStreamPlayer3D:
	var p := AudioStreamPlayer3D.new()
	p.stream = _sfx.streams[loop_name]
	p.bus = Settings.EFFECTS
	p.unit_size = unit
	p.max_distance = reach
	add_child(p)
	return p


func _sound(p: AudioStreamPlayer3D, level: float, base_db: float) -> void:
	if level > 0.003:
		p.volume_db = base_db + linear_to_db(level)
		if not p.playing:
			p.play()
	elif p.playing:
		p.stop()


func _read_ships(ears: Vector3, own: Ship, ships: Array[Ship]) -> void:
	var near: Array[Ship] = []
	var dist: Array[float] = []
	for s: Ship in ships:
		if s == own or not is_instance_valid(s) or not s.alive or not s.is_inside_tree() or s.thrust_level <= THRUST_MIN:
			continue
		var d := ears.distance_squared_to(s.global_position)
		if d > SHIP_RANGE * SHIP_RANGE:
			continue
		var at := dist.bsearch(d)
		if at >= KEEP:
			continue
		dist.insert(at, d)
		near.insert(at, s)
		if near.size() > KEEP:
			near.pop_back()
			dist.pop_back()
	for i in _held.size():
		if _held[i] != null and (not is_instance_valid(_held[i]) or not near.has(_held[i] as Ship)):
			_held[i] = null
	for s: Ship in near:
		var free := _held.find(null)
		if free < 0:
			break
		if _held.has(s):
			continue
		_held[free] = s
		_level[free] = 0.0
		_players[free].stop()
		_players[free].pitch_scale = pitch_of(s)


func _read_station(ears: Vector3, stations: Array[Dictionary]) -> void:
	var best: Dictionary = {}
	var best_gap := STATION_RANGE
	for st: Dictionary in stations:
		var gap := maxf(ears.distance_to(st["pos"] as Vector3) - (st["radius"] as float), 0.0)
		if gap <= best_gap:
			best_gap = gap
			best = st
	_station_on = not best.is_empty()
	if _station_on:
		_station.global_position = best["pos"] as Vector3
		_station.max_distance = STATION_RANGE + (best["radius"] as float)
