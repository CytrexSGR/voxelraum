class_name Music
extends Node
## Music by what happens (docs/plan-sound.md, S2): three moods, one piece at a time, crossfades at equal power.
## Files `<mood>_<n>.ogg` in `music_dir`; without files nothing plays.

const MOODS: Array[String] = ["calm", "station", "combat"]
## Seconds after a hit or an incoming missile that still count as a fight.
const FIGHT_S := 12.0
## Calm and station have to be wanted this long without a break; combat comes at once.
const CHANGE_S := 4.0
const READ_S := 0.25
const FADE_INTO_COMBAT_S := 1.5
const FADE_OUT_OF_COMBAT_S := 6.0
const FADE_S := 5.0
## A calm or station piece left is taken up again where it stopped, within this time.
const KEEP_S := 180.0
## Metres from a station's hull that count as being there.
const STATION_RANGE := 600.0
const PAUSE_DB := -9.0
const CALM_GAP := Vector2(30.0, 70.0)
const GAP := Vector2(0.0, 3.0)

static var music_dir := "res://assets/music/"
## A scripted run (tests, --headless, autoplay) loads and plays nothing; a test of the music turns it on here.
static var forced := false


## One of the two players and what it holds. `x` is its place in the fade, 0..1; the gain is sin(x * PI / 2), so
## a pair that moves against each other keeps equal power.
class Voice:
	var player: AudioStreamPlayer
	var mood := ""
	var piece := ""
	var pos := 0.0
	var x := 0.0
	var on := false
	var used := false


var _main: Main
var _voices: Array[Voice] = []
## mood -> Array of piece keys (the path), piece key -> stream once it is there.
var _pieces: Dictionary = {}
var _streams: Dictionary = {}
var _loading: Dictionary = {}
var _mood := ""
var _want := ""
var _want_s := 0.0
var _fade := FADE_S
## The voice with the current mood, -1 in a silence or while its piece loads.
var _front := -1
var _next := ""
var _next_pos := 0.0
var _next_fades := false
var _gap := 0.0
var _last: Dictionary = {}
## mood -> {"piece", "pos", "left"}
var _kept: Dictionary = {}
var _clock := 0.0
var _duck := 0.0
var _since_fight := INF
var _read := 0.0
var _values: Dictionary = {}


## The music files of a folder, sorted.
static func files(dir: String) -> Array[String]:
	var out: Array[String] = []
	for file: String in Sfx.list_files(dir):
		var stem := file.get_basename()
		var cut := stem.rfind("_")
		if file.get_extension() == "ogg" and cut > 0 and MOODS.has(stem.substr(0, cut)) and stem.substr(cut + 1).is_valid_int():
			out.append(file)
	return out


## The mood of plain values: "title", "since_fight" (s), "raid", "docked", "building", "station_dist" (m from the hull
## of the nearest station that is not hostile).
static func mood(v: Dictionary) -> String:
	if v["title"] as bool:
		return "calm"
	if (v["since_fight"] as float) < FIGHT_S or v["raid"] as bool:
		return "combat"
	if v["docked"] as bool or v["building"] as bool or (v["station_dist"] as float) <= STATION_RANGE:
		return "station"
	return "calm"


func setup(main: Main) -> void:
	_main = main


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	Settings.ensure_buses()
	for i in 2:
		var v := Voice.new()
		v.player = AudioStreamPlayer.new()
		v.player.bus = Settings.MUSIC
		add_child(v.player)
		_voices.append(v)
	if not _active():
		return
	for file: String in Music.files(music_dir):
		var path := music_dir.path_join(file)
		if ResourceLoader.exists(path):
			_loading[path] = ResourceLoader.load_threaded_request(path) == OK
			add_piece(file.get_slice("_", 0), path)
		else:   # not imported: a test folder, a file dropped in since the last import
			add_piece(file.get_slice("_", 0), path, AudioStreamOggVorbis.load_from_file(path))


func _active() -> bool:
	return forced or (DisplayServer.get_name() != "headless" and (_main == null or _main.autoplay_dir == ""))


## A piece of a mood; `stream` null while it is still loading.
func add_piece(of_mood: String, key: String, stream: AudioStream = null) -> void:
	if not _pieces.has(of_mood):
		_pieces[of_mood] = []
	(_pieces[of_mood] as Array).append(key)
	if stream != null:
		_streams[key] = stream


func loaded_any() -> bool:
	return not _streams.is_empty() or not _loading.is_empty()


func mood_now() -> String:
	return _mood


## What the players hold now: {"mood", "piece", "pos", "gain"}.
func playing() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for v in _voices:
		if v.used:
			out.append({"mood": v.mood, "piece": v.piece.get_file().get_basename(), "pos": v.pos, "gain": sin(v.x * PI * 0.5)})
	return out


func volume_of(voice: int) -> float:
	return _voices[voice].player.volume_db if _voices[voice].used else -80.0


func bus_of(voice: int) -> StringName:
	return _voices[voice].player.bus


## He was hit, hit a hull, or a missile is on its way to him.
func note_fight() -> void:
	_since_fight = 0.0


func forget_fight() -> void:
	_since_fight = INF


func on_hit(source: Node, target: VoxelBody, _layer: int, _amount: float, _pos: Vector3) -> void:
	var player := _main.player
	if player == null:
		return
	var station := target as NpcStation
	if target == player or (source == player and (Main.is_hull(target)
			or (station != null and station.kind != NpcStation.Kind.WRECK))):
		note_fight()


## The plain values of the game for `mood`.
func values() -> Dictionary:
	var v := {"title": StartScreen.title_open, "since_fight": _since_fight, "raid": false, "docked": false,
			"building": false, "station_dist": INF}
	var m := _main
	if m == null or not is_instance_valid(m.player):
		return v
	if m.combat.missiles_targeting(m.player) > 0:
		note_fight()
		v["since_fight"] = 0.0
	v["raid"] = (m.raid != null and not m._raid_away() and _alive(m.raid.raiders() + m.raid.attack_ships())) \
			or (m.station_raid != null and _alive(m.station_raid.ships()))
	v["docked"] = m.docked_at != ""
	v["building"] = m.build != null and m.build.active
	var at := m.player.global_position
	for st: Dictionary in m.station_sources():
		var npc := st["body"] as NpcStation
		if npc != null and (npc.faction_id == "pirates" or Sensors.is_hostile(m.player, npc)):
			continue
		v["station_dist"] = minf(v["station_dist"] as float, maxf(at.distance_to(st["pos"] as Vector3) - (st["radius"] as float), 0.0))
	return v


static func _alive(ships: Array[Ship]) -> bool:
	return ships.any(func(s: Ship) -> bool: return is_instance_valid(s) and s.alive)


func _process(delta: float) -> void:
	if _main == null or not _active():
		return
	_read -= delta
	if _read <= 0.0 or _values.is_empty():
		_read = READ_S
		_values = values()
	else:
		_values["since_fight"] = _since_fight
	tick(delta, mood(_values), get_tree().paused and not StartScreen.title_open)


## One step of the director: `want` is the mood of this moment.
func tick(delta: float, want: String, paused: bool) -> void:
	_clock += delta
	if not paused:
		_since_fight += delta
	if _mood == "":
		_change(want)
	elif want == _mood:
		_want_s = 0.0
	else:
		_want_s = _want_s + delta if want == _want else delta
		if want == "combat" or _want_s >= CHANGE_S - 0.001:
			_change(want)
	_want = want
	_duck = move_toward(_duck, PAUSE_DB if paused else 0.0, delta * 30.0)
	if _front < 0 and _next != "":
		_gap -= delta
		if _gap <= 0.0:
			_start()
	for i in _voices.size():
		_move(i, delta)


func _change(to: String) -> void:
	_fade = FADE_INTO_COMBAT_S if to == "combat" else (FADE_OUT_OF_COMBAT_S if _mood == "combat" else FADE_S)
	if _front >= 0:
		var old := _voices[_front]
		old.on = false
		_keep(old)
	_front = -1
	_mood = to
	_want_s = 0.0
	_next = ""
	_gap = 0.0
	# Still fading out: turn it round. A fight always starts its piece anew.
	for i in _voices.size():
		if _voices[i].used and _voices[i].mood == to and to != "combat":
			_voices[i].on = true
			_front = i
			return
	_next_fades = true
	var kept: Dictionary = _kept.get(to, {})
	if to != "combat" and not kept.is_empty() and _clock - (kept["left"] as float) <= KEEP_S:
		_next = kept["piece"]
		_next_pos = kept["pos"]
	else:
		_next = _another(to)
		_next_pos = 0.0


func _keep(v: Voice) -> void:
	_kept[v.mood] = {"piece": v.piece, "pos": v.pos, "left": _clock}


## A piece of the mood, never the one before while there is another; "" without pieces.
func _another(of_mood: String) -> String:
	var all: Array = (_pieces.get(of_mood, []) as Array).duplicate()
	if all.size() > 1:
		all.erase(_last.get(of_mood, ""))
	return "" if all.is_empty() else all[Rand.cosmetic().randi_range(0, all.size() - 1)] as String


## The stream of a piece, null while it loads. A file that cannot be loaded leaves the list.
func _stream(key: String) -> AudioStream:
	if not _streams.has(key):
		var status := ResourceLoader.load_threaded_get_status(key)
		if status == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
			return null
		var got: AudioStream = ResourceLoader.load_threaded_get(key) as AudioStream \
				if status == ResourceLoader.THREAD_LOAD_LOADED else null
		_loading.erase(key)
		if got == null:
			(_pieces[_mood] as Array).erase(key)
			_next = _another(_mood)
			_next_pos = 0.0
			return null
		_streams[key] = got
	var stream := _streams[key] as AudioStream
	if stream is AudioStreamOggVorbis:
		(stream as AudioStreamOggVorbis).loop = false
	return stream


func _start() -> void:
	var stream := _stream(_next)
	if stream == null:
		return
	# A free player, else the fainter one gives way.
	var i := 0 if not _voices[0].used or (_voices[1].used and _voices[0].x <= _voices[1].x) else 1
	var v := _voices[i]
	if v.used:
		_keep(v)
		v.player.stop()
	v.mood = _mood
	v.piece = _next
	v.pos = _next_pos if _next_pos < stream.get_length() - 1.0 else 0.0
	v.x = 0.0 if _next_fades else 1.0
	v.on = true
	v.used = true
	v.player.stream = stream
	v.player.volume_db = -80.0
	v.player.play(v.pos)
	_front = i
	_last[_mood] = _next
	_next = ""


func _move(i: int, delta: float) -> void:
	var v := _voices[i]
	if not v.used:
		return
	v.x = move_toward(v.x, 1.0 if v.on else 0.0, delta / _fade)
	v.pos += delta
	v.player.volume_db = linear_to_db(maxf(sin(v.x * PI * 0.5), 0.0001)) + _duck
	var ended := v.pos >= v.player.stream.get_length()
	if not ended and (v.on or v.x > 0.0):
		return
	v.used = false
	v.player.stop()
	if ended:
		if (_kept.get(v.mood, {}) as Dictionary).get("piece", "") == v.piece:
			_kept.erase(v.mood)
		if i == _front:   # the next piece of the mood after a silence
			_front = -1
			var span := CALM_GAP if _mood == "calm" else GAP
			_gap = Rand.cosmetic().randf_range(span.x, span.y)
			_next = _another(_mood)
			_next_pos = 0.0
			_next_fades = false
	elif (_kept.get(v.mood, {}) as Dictionary).get("piece", "") == v.piece:
		(_kept[v.mood] as Dictionary)["pos"] = v.pos   # where it fell silent
